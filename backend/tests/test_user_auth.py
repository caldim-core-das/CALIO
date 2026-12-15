from pathlib import Path
import re
import sqlite3
import time

import pytest
from fastapi.testclient import TestClient

from app.auth import (
    TenantMemoryStore,
    create_user_jwt,
    device_auth_rate_limiter,
    live_rate_limiter,
    user_auth_rate_limiter,
)
from app.main import app
from app.routers import auth as auth_router_module
from app.services import email_service as email_service_module
from app.services import user_auth_store as user_auth_store_module
from app.services.email_service import EmailDeliveryError, EmailService
from app.services.user_auth_store import UserAuthStore


def _extract_latest_otp(dev_mail_dir: Path) -> str:
    files = sorted(dev_mail_dir.glob("*.txt"), key=lambda p: p.stat().st_mtime)
    assert files, "Expected at least one dev_mail .txt file"
    content = files[-1].read_text(encoding="utf-8")
    match = re.search(r"Your CALIO verification code is:\s*(\d{6})", content)
    assert match, f"Could not find 6-digit OTP in {files[-1]}"
    return match.group(1)


def _register_and_verify(client: TestClient, dev_mail_dir: Path, *, name: str, email: str, password: str) -> dict:
    reg = client.post(
        "/api/v1/auth/register",
        json={"name": name, "email": email, "password": password},
    )
    assert reg.status_code == 201
    otp = _extract_latest_otp(dev_mail_dir)
    ver = client.post(
        "/api/v1/auth/verify-email",
        json={"email": email, "otp": otp},
    )
    assert ver.status_code == 200
    return ver.json()


@pytest.fixture
def isolated_auth_env(tmp_path: Path, monkeypatch):
    users_db = tmp_path / "calio_users.db"
    memories_db = tmp_path / "tenant_memories.db"
    dev_mail_dir = tmp_path / "dev_mail"

    test_user_store = UserAuthStore(db_path=users_db)
    test_memory_store = TenantMemoryStore(storage_path=memories_db)
    test_email_service = EmailService(dev_mail_dir=dev_mail_dir)

    monkeypatch.setattr(user_auth_store_module, "user_auth_store", test_user_store)
    monkeypatch.setattr(auth_router_module, "user_auth_store", test_user_store)
    monkeypatch.setattr(email_service_module, "email_service", test_email_service)
    monkeypatch.setattr(auth_router_module, "email_service", test_email_service)

    from app import auth as auth_module
    from app.config import settings as app_settings
    from app.routers import live as live_router_module
    from app.routers import reasoning as reasoning_router_module

    monkeypatch.setattr(app_settings, "CALIO_EMAIL_MODE", "dev_file")
    monkeypatch.setattr(auth_module, "tenant_memory_store", test_memory_store)
    monkeypatch.setattr(live_router_module, "tenant_memory_store", test_memory_store)
    monkeypatch.setattr(reasoning_router_module, "tenant_memory_store", test_memory_store)

    user_auth_rate_limiter.reset()
    device_auth_rate_limiter.reset()
    live_rate_limiter.reset()

    with TestClient(app) as client:
        yield client, test_user_store, test_memory_store, users_db, dev_mail_dir, test_email_service


def test_register_unverified_then_verify_otp_and_login(isolated_auth_env):
    client, _, _, users_db, dev_mail_dir, _ = isolated_auth_env

    reg = client.post(
        "/api/v1/auth/register",
        json={
            "name": "Ravi Kumar",
            "email": "  Ravi.Kumar@Example.COM ",
            "password": "StrongPassword!123",
        },
    )
    assert reg.status_code == 201
    reg_data = reg.json()
    assert reg_data["verification_required"] is True
    assert "access_token" not in reg_data
    assert "refresh_token" not in reg_data

    # Unverified login must be blocked
    unverified_login = client.post(
        "/api/v1/auth/login",
        json={"email": "ravi.kumar@example.com", "password": "StrongPassword!123"},
    )
    assert unverified_login.status_code == 403
    assert unverified_login.json()["verification_required"] is True

    # Invalid OTP fails
    bad_otp = client.post(
        "/api/v1/auth/verify-email",
        json={"email": "ravi.kumar@example.com", "otp": "000000"},
    )
    assert bad_otp.status_code == 400

    # Valid OTP verifies email and issues tokens
    otp = _extract_latest_otp(dev_mail_dir)
    ver = client.post(
        "/api/v1/auth/verify-email",
        json={"email": "RAVI.KUMAR@example.com", "otp": otp},
    )
    assert ver.status_code == 200
    data = ver.json()
    assert data["token_type"] == "bearer"
    assert data["expires_in"] == 900
    assert data["user"]["name"] == "Ravi Kumar"
    assert data["user"]["email"] == "ravi.kumar@example.com"
    assert "password" not in str(data).lower()

    # Reused OTP must be rejected
    reused_otp = client.post(
        "/api/v1/auth/verify-email",
        json={"email": "ravi.kumar@example.com", "otp": otp},
    )
    assert reused_otp.status_code == 400

    # Verify Argon2id hash & email_verified_at stored in SQLite (never plain-text)
    conn = sqlite3.connect(str(users_db))
    row = conn.execute(
        "SELECT email, password_hash, email_verified_at FROM users WHERE id = ?",
        (data["user"]["user_id"],),
    ).fetchone()
    conn.close()
    assert row is not None
    assert row[0] == "ravi.kumar@example.com"
    assert row[1].startswith("$argon2id$")
    assert "StrongPassword!123" not in row[1]
    assert row[2] is not None

    me = client.get(
        "/api/v1/auth/me",
        headers={"Authorization": f"Bearer {data['access_token']}"},
    )
    assert me.status_code == 200
    assert me.json()["email"] == "ravi.kumar@example.com"

    # Login with mixed-case email succeeds after verification
    login = client.post(
        "/api/v1/auth/login",
        json={"email": "RAVI.KUMAR@example.com", "password": "StrongPassword!123"},
    )
    assert login.status_code == 200
    assert login.json()["user"]["user_id"] == data["user"]["user_id"]


def test_duplicate_email_generic_response_and_generic_login_failure(isolated_auth_env):
    client, _, _, _, dev_mail_dir, _ = isolated_auth_env

    _register_and_verify(
        client,
        dev_mail_dir,
        name="Priya",
        email="priya@example.com",
        password="Password1234",
    )

    dup = client.post(
        "/api/v1/auth/register",
        json={
            "name": "Priya Duplicate",
            "email": "PRIYA@example.com",
            "password": "AnotherPassword123",
        },
    )
    # Generic response avoids account enumeration and never issues tokens
    assert dup.status_code == 201
    assert "access_token" not in dup.json()
    assert dup.json()["verification_required"] is True

    bad_pw = client.post(
        "/api/v1/auth/login",
        json={"email": "priya@example.com", "password": "WrongPassword"},
    )
    unknown_email = client.post(
        "/api/v1/auth/login",
        json={"email": "nobody@example.com", "password": "WrongPassword"},
    )
    assert bad_pw.status_code == 401
    assert unknown_email.status_code == 401
    assert bad_pw.json()["detail"] == unknown_email.json()["detail"]


def test_refresh_rotation_and_logout_revocation(isolated_auth_env):
    client, _, _, _, dev_mail_dir, _ = isolated_auth_env

    session1 = _register_and_verify(
        client,
        dev_mail_dir,
        name="Karthik",
        email="karthik@example.com",
        password="Password1234",
    )

    # Rotate refresh token
    refreshed = client.post(
        "/api/v1/auth/refresh",
        json={"refresh_token": session1["refresh_token"]},
    )
    assert refreshed.status_code == 200
    session2 = refreshed.json()
    assert session2["refresh_token"] != session1["refresh_token"]

    # Old refresh token must fail after rotation
    reused = client.post(
        "/api/v1/auth/refresh",
        json={"refresh_token": session1["refresh_token"]},
    )
    assert reused.status_code == 401

    # Logout revokes session immediately
    logout = client.post(
        "/api/v1/auth/logout",
        json={"refresh_token": session2["refresh_token"]},
        headers={"Authorization": f"Bearer {session2['access_token']}"},
    )
    assert logout.status_code == 200
    assert logout.json()["revoked"] is True

    # Both refresh and existing access token must now fail
    after_logout_refresh = client.post(
        "/api/v1/auth/refresh",
        json={"refresh_token": session2["refresh_token"]},
    )
    after_logout_me = client.get(
        "/api/v1/auth/me",
        headers={"Authorization": f"Bearer {session2['access_token']}"},
    )
    assert after_logout_refresh.status_code == 401
    assert after_logout_me.status_code == 401


def test_expired_session_and_unverified_migration_rejected(isolated_auth_env):
    client, store, _, _, _, _ = isolated_auth_env
    user = store.create_user("Expired User", "expired@example.com", "Password1234")
    # Even a valid-looking session/JWT created before verification must be rejected
    session_id, refresh_token, _ = store.create_session(user.id, ttl_seconds=3600)
    access_jwt = create_user_jwt(user.id, user.email, user.name, session_id, expires_in=900)

    assert client.post("/api/v1/auth/refresh", json={"refresh_token": refresh_token}).status_code == 401
    assert (
        client.get("/api/v1/auth/me", headers={"Authorization": f"Bearer {access_jwt}"}).status_code
        == 401
    )


def test_otp_expiry_max_attempts_resend_cooldown_and_invalidation(isolated_auth_env):
    client, store, _, users_db, dev_mail_dir, _ = isolated_auth_env

    client.post(
        "/api/v1/auth/register",
        json={"name": "Meera", "email": "meera@example.com", "password": "Password1234"},
    )
    first_otp = _extract_latest_otp(dev_mail_dir)

    # Resend within 60s cooldown must be blocked with 429
    too_soon = client.post(
        "/api/v1/auth/resend-verification",
        json={"email": "meera@example.com"},
    )
    assert too_soon.status_code == 429

    # Backdate last_sent_at to bypass cooldown and issue replacement OTP
    conn = sqlite3.connect(str(users_db))
    conn.execute("UPDATE email_verification_challenges SET last_sent_at = ?", (int(time.time()) - 120,))
    conn.commit()
    conn.close()

    resent = client.post(
        "/api/v1/auth/resend-verification",
        json={"email": "meera@example.com"},
    )
    assert resent.status_code == 200
    second_otp = _extract_latest_otp(dev_mail_dir)

    # Old OTP must be invalidated
    if first_otp != second_otp:
        old_attempt = client.post(
            "/api/v1/auth/verify-email",
            json={"email": "meera@example.com", "otp": first_otp},
        )
        assert old_attempt.status_code == 400

    # Remaining wrong attempts exhaust max attempts (400 for first 4, 429 on 5th)
    user_auth_rate_limiter.reset()
    remaining = 4 if first_otp != second_otp else 5
    wrong_otp = "999999" if second_otp != "999999" else "888888"
    for _ in range(remaining - 1):
        r = client.post(
            "/api/v1/auth/verify-email",
            json={"email": "meera@example.com", "otp": wrong_otp},
        )
        assert r.status_code == 400
    locked = client.post(
        "/api/v1/auth/verify-email",
        json={"email": "meera@example.com", "otp": wrong_otp},
    )
    assert locked.status_code == 429
    # Subsequent attempt with real OTP is also rejected because challenge was consumed
    after_lock = client.post(
        "/api/v1/auth/verify-email",
        json={"email": "meera@example.com", "otp": second_otp},
    )
    assert after_lock.status_code in (400, 429)

    # Expired OTP rejection
    user_auth_rate_limiter.reset()
    conn = sqlite3.connect(str(users_db))
    conn.execute("UPDATE email_verification_challenges SET last_sent_at = ?", (int(time.time()) - 120,))
    conn.commit()
    conn.close()
    client.post("/api/v1/auth/resend-verification", json={"email": "meera@example.com"})
    third_otp = _extract_latest_otp(dev_mail_dir)
    conn = sqlite3.connect(str(users_db))
    conn.execute("UPDATE email_verification_challenges SET expires_at = ?", (int(time.time()) - 10,))
    conn.commit()
    conn.close()
    expired = client.post(
        "/api/v1/auth/verify-email",
        json={"email": "meera@example.com", "otp": third_otp},
    )
    assert expired.status_code == 400
    assert "expired" in expired.json()["detail"].lower()


def test_email_delivery_failure_returns_503(isolated_auth_env, monkeypatch):
    client, _, _, _, _, test_email_service = isolated_auth_env

    async def fail_send(**kwargs):
        raise EmailDeliveryError("SMTP unreachable")

    monkeypatch.setattr(test_email_service, "send_verification_otp", fail_send)
    res = client.post(
        "/api/v1/auth/register",
        json={"name": "Fail Mail", "email": "failmail@example.com", "password": "Password1234"},
    )
    assert res.status_code == 503
    assert "access_token" not in res.json()


def test_user_data_isolation_in_memories(isolated_auth_env):
    client, _, _, _, dev_mail_dir, _ = isolated_auth_env

    u1 = _register_and_verify(
        client, dev_mail_dir, name="User One", email="u1@example.com", password="Password1234"
    )
    u2 = _register_and_verify(
        client, dev_mail_dir, name="User Two", email="u2@example.com", password="Password1234"
    )

    put1 = client.post(
        "/api/v1/live/memory",
        json={"memories": ["User One private note"]},
        headers={"Authorization": f"Bearer {u1['access_token']}"},
    )
    assert put1.status_code == 200

    get1 = client.get(
        "/api/v1/live/memory",
        headers={"Authorization": f"Bearer {u1['access_token']}"},
    )
    get2 = client.get(
        "/api/v1/live/memory",
        headers={"Authorization": f"Bearer {u2['access_token']}"},
    )
    assert get1.status_code == 200
    assert get2.status_code == 200
    assert get1.json()["memories"] == ["User One private note"]
    assert get2.json()["memories"] == []


def test_device_auth_disabled_by_default_and_enabled_when_allowed(isolated_auth_env, monkeypatch):
    from app.auth import create_device_jwt
    from app.config import settings as app_settings

    client, _, _, _, _, _ = isolated_auth_env

    # Default ALLOW_DEVICE_AUTH=false rejects both device endpoints with 403
    monkeypatch.setattr(app_settings, "ALLOW_DEVICE_AUTH", False)
    dev_disabled = client.post("/api/v1/auth/device")
    assert dev_disabled.status_code == 403
    assert dev_disabled.json()["detail"] == "Device sign-in is disabled."

    dummy_device_jwt = create_device_jwt("user_testdevice1234", expires_in=300)
    ref_disabled = client.post(
        "/api/v1/auth/device/refresh",
        headers={"Authorization": f"Bearer {dummy_device_jwt}"},
    )
    assert ref_disabled.status_code == 403
    assert ref_disabled.json()["detail"] == "Device sign-in is disabled."

    # When ALLOW_DEVICE_AUTH=true, both endpoints succeed
    monkeypatch.setattr(app_settings, "ALLOW_DEVICE_AUTH", True)
    dev = client.post("/api/v1/auth/device")
    assert dev.status_code == 200
    dev_json = dev.json()
    assert dev_json["device_id"].startswith("user_")
    assert dev_json["access_token"]

    ref = client.post(
        "/api/v1/auth/device/refresh",
        headers={"Authorization": f"Bearer {dev_json['access_token']}"},
    )
    assert ref.status_code == 200
    assert ref.json()["device_id"] == dev_json["device_id"]


def test_validate_startup_security_production_otp_and_smtp(monkeypatch):
    from app.config import DEFAULT_DEV_EMAIL_OTP_PEPPER, Settings

    s = Settings()
    monkeypatch.setattr(s, "ENV", "production")
    monkeypatch.setattr(s, "REQUIRE_AUTH", True)
    monkeypatch.setattr(s, "JWT_SECRET", "a" * 32)
    monkeypatch.setattr(s, "CORS_ORIGINS", "https://144.24.6.169")

    # Rejects default pepper
    monkeypatch.setattr(s, "EMAIL_OTP_PEPPER", DEFAULT_DEV_EMAIL_OTP_PEPPER)
    monkeypatch.setattr(s, "CALIO_EMAIL_MODE", "smtp")
    with pytest.raises(RuntimeError, match="EMAIL_OTP_PEPPER"):
        s.validate_startup_security()

    # Rejects short pepper
    monkeypatch.setattr(s, "EMAIL_OTP_PEPPER", "short_pepper")
    with pytest.raises(RuntimeError, match="EMAIL_OTP_PEPPER"):
        s.validate_startup_security()

    # Rejects non-smtp email mode
    monkeypatch.setattr(s, "EMAIL_OTP_PEPPER", "b" * 32)
    monkeypatch.setattr(s, "CALIO_EMAIL_MODE", "dev_file")
    with pytest.raises(RuntimeError, match="CALIO_EMAIL_MODE"):
        s.validate_startup_security()

    # Passes when all production requirements are met
    monkeypatch.setattr(s, "CALIO_EMAIL_MODE", "smtp")
    s.validate_startup_security()
