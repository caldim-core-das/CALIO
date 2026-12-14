from pathlib import Path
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
from app.services import user_auth_store as user_auth_store_module
from app.services.user_auth_store import UserAuthStore


@pytest.fixture
def isolated_auth_env(tmp_path: Path, monkeypatch):
    users_db = tmp_path / "calio_users.db"
    memories_db = tmp_path / "tenant_memories.db"

    test_user_store = UserAuthStore(db_path=users_db)
    test_memory_store = TenantMemoryStore(storage_path=memories_db)

    monkeypatch.setattr(user_auth_store_module, "user_auth_store", test_user_store)
    monkeypatch.setattr(auth_router_module, "user_auth_store", test_user_store)

    from app import auth as auth_module
    from app.routers import live as live_router_module
    from app.routers import reasoning as reasoning_router_module

    monkeypatch.setattr(auth_module, "tenant_memory_store", test_memory_store)
    monkeypatch.setattr(live_router_module, "tenant_memory_store", test_memory_store)
    monkeypatch.setattr(reasoning_router_module, "tenant_memory_store", test_memory_store)

    user_auth_rate_limiter.reset()
    device_auth_rate_limiter.reset()
    live_rate_limiter.reset()

    with TestClient(app) as client:
        yield client, test_user_store, test_memory_store, users_db


def test_register_login_me_and_argon2_storage(isolated_auth_env):
    client, _, _, users_db = isolated_auth_env

    reg = client.post(
        "/api/v1/auth/register",
        json={
            "name": "Ravi Kumar",
            "email": "  Ravi.Kumar@Example.COM ",
            "password": "StrongPassword!123",
        },
    )
    assert reg.status_code == 201
    data = reg.json()
    assert data["token_type"] == "bearer"
    assert data["expires_in"] == 900
    assert data["user"]["name"] == "Ravi Kumar"
    assert data["user"]["email"] == "ravi.kumar@example.com"
    assert "password" not in str(data).lower()

    # Verify Argon2id hash stored in SQLite (never plain-text)
    conn = sqlite3.connect(str(users_db))
    row = conn.execute(
        "SELECT email, password_hash FROM users WHERE id = ?",
        (data["user"]["user_id"],),
    ).fetchone()
    conn.close()
    assert row is not None
    assert row[0] == "ravi.kumar@example.com"
    assert row[1].startswith("$argon2id$")
    assert "StrongPassword!123" not in row[1]

    me = client.get(
        "/api/v1/auth/me",
        headers={"Authorization": f"Bearer {data['access_token']}"},
    )
    assert me.status_code == 200
    assert me.json()["email"] == "ravi.kumar@example.com"

    # Login with mixed-case email succeeds
    login = client.post(
        "/api/v1/auth/login",
        json={"email": "RAVI.KUMAR@example.com", "password": "StrongPassword!123"},
    )
    assert login.status_code == 200
    assert login.json()["user"]["user_id"] == data["user"]["user_id"]


def test_duplicate_email_and_generic_login_failure(isolated_auth_env):
    client, _, _, _ = isolated_auth_env

    first = client.post(
        "/api/v1/auth/register",
        json={
            "name": "Priya",
            "email": "priya@example.com",
            "password": "Password1234",
        },
    )
    assert first.status_code == 201

    dup = client.post(
        "/api/v1/auth/register",
        json={
            "name": "Priya Duplicate",
            "email": "PRIYA@example.com",
            "password": "AnotherPassword123",
        },
    )
    assert dup.status_code == 409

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
    client, _, _, _ = isolated_auth_env

    reg = client.post(
        "/api/v1/auth/register",
        json={
            "name": "Karthik",
            "email": "karthik@example.com",
            "password": "Password1234",
        },
    )
    assert reg.status_code == 201
    session1 = reg.json()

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


def test_expired_session_rejected(isolated_auth_env):
    client, store, _, _ = isolated_auth_env
    user = store.create_user("Expired User", "expired@example.com", "Password1234")
    session_id, refresh_token, _ = store.create_session(user.id, ttl_seconds=-10)
    access_jwt = create_user_jwt(user.id, user.email, user.name, session_id, expires_in=900)

    assert client.post("/api/v1/auth/refresh", json={"refresh_token": refresh_token}).status_code == 401
    assert (
        client.get("/api/v1/auth/me", headers={"Authorization": f"Bearer {access_jwt}"}).status_code
        == 401
    )


def test_user_data_isolation_in_memories(isolated_auth_env):
    client, _, _, _ = isolated_auth_env

    u1 = client.post(
        "/api/v1/auth/register",
        json={"name": "User One", "email": "u1@example.com", "password": "Password1234"},
    ).json()
    u2 = client.post(
        "/api/v1/auth/register",
        json={"name": "User Two", "email": "u2@example.com", "password": "Password1234"},
    ).json()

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


def test_device_auth_backward_compatibility(isolated_auth_env):
    client, _, _, _ = isolated_auth_env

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
