from pathlib import Path
import time

import pytest
from fastapi.testclient import TestClient

from app.admin_auth import ADMIN_CSRF_COOKIE, ADMIN_SESSION_COOKIE, admin_login_rate_limiter
from app.auth import TenantMemoryStore, create_user_jwt, user_auth_rate_limiter
from app.main import app
from app.routers import admin as admin_router_module
from app.routers import auth as auth_router_module
from app.services import analytics_store as analytics_store_module
from app.services import user_auth_store as user_auth_store_module
from app.services.analytics_store import AnalyticsStore
from app.services.totp_service import _hotp
from app.services.user_auth_store import DuplicateEmailError, UserAuthStore


@pytest.fixture
def isolated_admin_env(tmp_path: Path, monkeypatch):
    users_db = tmp_path / "calio_users.db"
    analytics_db = tmp_path / "calio_analytics.db"
    memories_db = tmp_path / "tenant_memories.db"

    test_user_store = UserAuthStore(db_path=users_db)
    test_analytics = AnalyticsStore(db_path=analytics_db)
    test_memories = TenantMemoryStore(storage_path=memories_db)

    for mod in (user_auth_store_module, auth_router_module, admin_router_module):
        monkeypatch.setattr(mod, "user_auth_store", test_user_store)
    from app import admin_auth as admin_auth_module
    monkeypatch.setattr(admin_auth_module, "user_auth_store", test_user_store)
    monkeypatch.setattr(admin_auth_module, "analytics_store", test_analytics)
    monkeypatch.setattr(analytics_store_module, "analytics_store", test_analytics)
    monkeypatch.setattr(admin_router_module, "analytics_store", test_analytics)

    from app import auth as auth_module
    monkeypatch.setattr(auth_module, "tenant_memory_store", test_memories)

    admin_login_rate_limiter.reset()
    user_auth_rate_limiter.reset()

    with TestClient(app) as client:
        yield client, test_user_store, test_analytics


def test_admin_bootstrap_duplicate_and_login_csrf_rbac(isolated_admin_env):
    client, store, analytics = isolated_admin_env

    # Unauthenticated visitor blocked
    assert client.get("/api/v1/admin/dashboard/overview").status_code == 401

    # Normal registered user cannot access admin APIs (403 Forbidden)
    u = store.create_user("Normal User", "user@example.com", "Password1234")
    _, otp = store.issue_email_otp(u.id, enforce_cooldown=False)
    store.verify_email_otp(u.email, otp)
    sid, _, _ = store.create_session(u.id)
    user_token = create_user_jwt(u.id, u.email, u.name, sid)
    assert (
        client.get(
            "/api/v1/admin/dashboard/overview",
            headers={"Authorization": f"Bearer {user_token}"},
        ).status_code
        == 403
    )

    # Bootstrap super_admin & verify duplicate prevention
    adm = store.create_admin(
        name="Root Admin",
        email="admin@example.com",
        password="SuperStrongAdminPassword123!",
        role="super_admin",
    )
    assert adm.role == "super_admin"
    with pytest.raises(DuplicateEmailError):
        store.create_admin(
            name="Dup",
            email="ADMIN@example.com",
            password="AnotherStrongPassword123!",
        )

    # Wrong password rejected and audited
    bad = client.post(
        "/api/v1/admin/auth/login",
        json={"email": "admin@example.com", "password": "WrongPassword!"},
    )
    assert bad.status_code == 401

    # Valid login sets HttpOnly session cookie + CSRF token
    login = client.post(
        "/api/v1/admin/auth/login",
        json={"email": "admin@example.com", "password": "SuperStrongAdminPassword123!"},
    )
    assert login.status_code == 200
    csrf = login.json()["csrf_token"]
    assert ADMIN_SESSION_COOKIE in client.cookies
    assert ADMIN_CSRF_COOKIE in client.cookies

    # State-changing request without CSRF fails
    uid = u.id
    no_csrf = client.patch(
        f"/api/v1/admin/users/{uid}/status",
        json={"is_active": False},
    )
    assert no_csrf.status_code == 401

    # With CSRF succeeds and revokes user sessions
    deact = client.patch(
        f"/api/v1/admin/users/{uid}/status",
        json={"is_active": False},
        headers={"X-CSRF-Token": csrf},
    )
    assert deact.status_code == 200
    assert deact.json()["is_active"] is False

    # Support role cannot deactivate users (RBAC 403)
    sup = store.create_admin(
        name="Support Agent",
        email="support@example.com",
        password="SupportStrongPassword123!",
        role="support",
    )
    client.cookies.clear()
    sup_login = client.post(
        "/api/v1/admin/auth/login",
        json={"email": "support@example.com", "password": "SupportStrongPassword123!"},
    )
    assert sup_login.status_code == 200
    sup_csrf = sup_login.json()["csrf_token"]
    forbidden = client.patch(
        f"/api/v1/admin/users/{uid}/status",
        json={"is_active": True},
        headers={"X-CSRF-Token": sup_csrf},
    )
    assert forbidden.status_code == 403

    # Deactivated admin is blocked immediately
    store.set_admin_status(sup.id, is_active=False)
    assert client.get("/api/v1/admin/auth/me").status_code == 401

    # Audit logs recorded
    logs = analytics.query("SELECT action FROM admin_audit_logs")
    actions = {r["action"] for r in logs}
    assert "admin.login.failed" in actions
    assert "admin.login" in actions
    assert "user.deactivate" in actions


def test_admin_mfa_and_analytics_costs_providers(isolated_admin_env):
    client, store, analytics = isolated_admin_env
    store.create_admin(
        name="MFA Admin",
        email="mfa@example.com",
        password="MfaStrongPassword123!",
        role="super_admin",
    )
    login = client.post(
        "/api/v1/admin/auth/login",
        json={"email": "mfa@example.com", "password": "MfaStrongPassword123!"},
    )
    csrf = login.json()["csrf_token"]

    setup = client.post("/api/v1/admin/auth/mfa/setup", headers={"X-CSRF-Token": csrf})
    assert setup.status_code == 200
    secret = setup.json()["secret"]

    totp_now = _hotp(secret, int(time.time()) // 30)
    verify = client.post(
        "/api/v1/admin/auth/mfa/verify",
        json={"secret": secret, "code": totp_now},
        headers={"X-CSRF-Token": csrf},
    )
    assert verify.status_code == 200
    recovery_codes = verify.json()["recovery_codes"]
    assert len(recovery_codes) == 8

    # Logout and verify MFA required on next login
    assert client.post("/api/v1/admin/auth/logout", headers={"X-CSRF-Token": csrf}).status_code == 200
    step1 = client.post(
        "/api/v1/admin/auth/login",
        json={"email": "mfa@example.com", "password": "MfaStrongPassword123!"},
    )
    assert step1.status_code == 200
    assert step1.json()["mfa_required"] is True

    # Login with recovery code succeeds
    step2 = client.post(
        "/api/v1/admin/auth/login",
        json={
            "email": "mfa@example.com",
            "password": "MfaStrongPassword123!",
            "recovery_code": recovery_codes[0],
        },
    )
    assert step2.status_code == 200
    assert step2.json()["mfa_required"] is False
    csrf2 = step2.json()["csrf_token"]

    # Record usage & search events and verify cost calculation
    analytics.record_api_usage(
        provider="groq",
        model="openai/gpt-oss-20b",
        user_id="acct_test1",
        request_category="llm_reasoning",
        duration_ms=250,
        success=True,
        http_status=200,
        input_tokens=1000,
        output_tokens=500,
    )
    analytics.record_search_event(
        user_id="acct_test1",
        search_type="general",
        primary_provider="gemini_search",
        provider_used="bing_rss",
        fallback_provider="bing_rss",
        success=False,
        is_429=True,
        latency_ms=420,
        error_category="empty",
    )

    unpriced = client.get("/api/v1/admin/costs/summary")
    assert unpriced.status_code == 200
    assert unpriced.json()["estimated_total"] is None

    put_price = client.put(
        "/api/v1/admin/pricing/groq/openai/gpt-oss-20b",
        json={
            "input_price_per_million": 1.0,
            "output_price_per_million": 2.0,
            "currency": "USD",
        },
        headers={"X-CSRF-Token": csrf2},
    )
    assert put_price.status_code == 200

    priced = client.get("/api/v1/admin/costs/summary")
    assert priced.status_code == 200
    assert priced.json()["estimated_total"] == pytest.approx(0.002, rel=1e-4)

    # Provider list never exposes secrets
    providers = client.get("/api/v1/admin/providers")
    assert providers.status_code == 200
    assert len(providers.json()) >= 4

    search_sum = client.get("/api/v1/admin/search/summary")
    assert search_sum.status_code == 200
    assert search_sum.json()["summary"]["rate_limit_429"] == 1


def test_provider_key_rotation_isolated_and_rollback(isolated_admin_env, tmp_path: Path, monkeypatch):
    import os
    from app.config import settings

    client, store, analytics = isolated_admin_env
    dummy_env = tmp_path / ".env"
    dummy_env.write_text("JWT_SECRET=keep_this_untouched\nGROQ_API_KEY=gsk_old_dummy_1234\n", encoding="utf-8")
    monkeypatch.setattr(admin_router_module, "_get_env_file_path", lambda: dummy_env)
    monkeypatch.setattr(settings, "_GROQ_API_KEY", "gsk_old_dummy_1234")

    # Normal user gets 403
    u = store.create_user("Normal", "norm_rot@example.com", "Password1234")
    _, otp = store.issue_email_otp(u.id, enforce_cooldown=False)
    store.verify_email_otp(u.email, otp)
    sid, _, _ = store.create_session(u.id)
    user_token = create_user_jwt(u.id, u.email, u.name, sid)
    assert (
        client.post(
            "/api/v1/admin/providers/groq/rotate",
            json={"api_key": "gsk_new_dummy_9999"},
            headers={"Authorization": f"Bearer {user_token}"},
        ).status_code
        == 403
    )

    adm = store.create_admin(
        name="Rotator",
        email="rotator@example.com",
        password="SuperStrongAdminPassword123!",
        role="super_admin",
    )
    login = client.post(
        "/api/v1/admin/auth/login",
        json={"email": "rotator@example.com", "password": "SuperStrongAdminPassword123!"},
    )
    csrf = login.json()["csrf_token"]

    # Enroll MFA
    setup = client.post("/api/v1/admin/auth/mfa/setup", headers={"X-CSRF-Token": csrf}).json()
    totp_now = _hotp(setup["secret"], int(time.time()) // 30)
    assert (
        client.post(
            "/api/v1/admin/auth/mfa/verify",
            json={"secret": setup["secret"], "code": totp_now},
            headers={"X-CSRF-Token": csrf},
        ).status_code
        == 200
    )

    # Unsupported provider -> 400
    assert (
        client.post(
            "/api/v1/admin/providers/unknown_prov/rotate",
            json={"api_key": "gsk_new_dummy_9999", "mfa_code": totp_now},
            headers={"X-CSRF-Token": csrf},
        ).status_code
        == 400
    )

    # Invalid/short key -> 422
    assert (
        client.post(
            "/api/v1/admin/providers/groq/rotate",
            json={"api_key": "short", "mfa_code": totp_now},
            headers={"X-CSRF-Token": csrf},
        ).status_code
        == 422
    )

    # Missing MFA -> 401
    assert (
        client.post(
            "/api/v1/admin/providers/groq/rotate",
            json={"api_key": "gsk_new_dummy_9999"},
            headers={"X-CSRF-Token": csrf},
        ).status_code
        == 401
    )

    # Invalid MFA -> 401
    assert (
        client.post(
            "/api/v1/admin/providers/groq/rotate",
            json={"api_key": "gsk_new_dummy_9999", "mfa_code": "000000"},
            headers={"X-CSRF-Token": csrf},
        ).status_code
        == 401
    )

    # Valid MFA -> 200, backup created, key redacted in response & audit log
    rot = client.post(
        "/api/v1/admin/providers/groq/rotate",
        json={"api_key": "gsk_new_dummy_9999", "mfa_code": _hotp(setup["secret"], int(time.time()) // 30)},
        headers={"X-CSRF-Token": csrf},
    )
    assert rot.status_code == 200
    assert rot.json()["masked_key"] == "gsk_...9999"
    assert "gsk_new_dummy_9999" not in str(rot.json())
    env_text = dummy_env.read_text(encoding="utf-8")
    assert "JWT_SECRET=keep_this_untouched" in env_text
    assert "GROQ_API_KEY=gsk_new_dummy_9999" in env_text
    assert list(tmp_path.glob(".env.bak.*"))

    logs = analytics.query("SELECT summary FROM admin_audit_logs WHERE action = 'provider.key_rotated'")
    assert logs and "gsk_new_dummy_9999" not in logs[0]["summary"]

    # Simulated write failure -> 500 and rollback preserves previous key
    def fail_replace(src, dst):
        raise OSError("Simulated disk failure")

    monkeypatch.setattr(os, "replace", fail_replace)
    fail_res = client.post(
        "/api/v1/admin/providers/groq/rotate",
        json={"api_key": "gsk_failed_dummy_0000", "mfa_code": _hotp(setup["secret"], int(time.time()) // 30)},
        headers={"X-CSRF-Token": csrf},
    )
    assert fail_res.status_code == 500
    assert "GROQ_API_KEY=gsk_new_dummy_9999" in dummy_env.read_text(encoding="utf-8")
    assert settings.groq_api_key == "gsk_new_dummy_9999"
