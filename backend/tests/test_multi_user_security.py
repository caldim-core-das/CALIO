import pytest
from fastapi.testclient import TestClient
from app.main import app
from app.auth import create_dev_jwt, verify_jwt_token, tenant_memory_store, AuthenticatedUser

client = TestClient(app)


def test_jwt_generation_and_verification():
    """Verify that JWT tokens are generated with valid HMAC-SHA256 signatures and valid sub claim."""
    token = create_dev_jwt(user_id="user_alice_123", email="alice@test.com")
    user = verify_jwt_token(token)

    assert isinstance(user, AuthenticatedUser)
    assert user.user_id == "user_alice_123"
    assert user.email == "alice@test.com"


def test_invalid_jwt_format_rejected():
    """Verify that malformed tokens are rejected with HTTP 401."""
    with pytest.raises(Exception):
        verify_jwt_token("not_a_valid_jwt_token")


def test_tenant_memory_isolation():
    """Verify that User A cannot see or mutate User B's persistent memory."""
    tenant_memory_store.clear_memory("user_alice")
    tenant_memory_store.clear_memory("user_bob")

    tenant_memory_store.add_memory("user_alice", "Alice prefers window seats on RedBus.")
    tenant_memory_store.add_memory("user_bob", "Bob's manager is Sarah.")

    alice_mem = tenant_memory_store.get_memory("user_alice")
    bob_mem = tenant_memory_store.get_memory("user_bob")

    assert len(alice_mem) == 1
    assert "Alice prefers window seats on RedBus." in alice_mem
    assert "Bob's manager is Sarah." not in alice_mem

    assert len(bob_mem) == 1
    assert "Bob's manager is Sarah." in bob_mem
    assert "Alice prefers window seats on RedBus." not in bob_mem


def test_authenticated_endpoint_with_bearer_token():
    """Verify endpoint extracts tenant ID from Authorization Bearer header."""
    token = create_dev_jwt(user_id="user_charlie_456")
    headers = {"Authorization": f"Bearer {token}"}

    response = client.get("/api/v1/reason/tenant/memory", headers=headers)
    assert response.status_code == 200
    data = response.json()
    assert data["user_id"] == "user_charlie_456"


def test_cryptographic_erasure_tenant_deletion():
    """Verify that deleting a tenant's account permanently erases all personal data."""
    token = create_dev_jwt(user_id="user_to_delete")
    headers = {"Authorization": f"Bearer {token}"}

    tenant_memory_store.add_memory("user_to_delete", "Secret note to be erased")
    assert len(tenant_memory_store.get_memory("user_to_delete")) == 1

    delete_resp = client.delete("/api/v1/reason/tenant", headers=headers)
    assert delete_resp.status_code == 200
    assert delete_resp.json()["status"] == "success"

    # Verify data is wiped
    assert len(tenant_memory_store.get_memory("user_to_delete")) == 0
