import asyncio
import pytest
import httpx
from fastapi.testclient import TestClient

from app.main import app
from app.config import settings
from app.services.assemblyai_token_service import AssemblyAiTokenService

client = TestClient(app)


def test_root_endpoint():
    response = client.get("/")
    assert response.status_code == 200
    data = response.json()
    assert data["app"] == "SiriBot Online Backend"
    assert data["status"] == "healthy"


def test_health_endpoint():
    response = client.get("/health")
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "ok"
    assert "api_key_configured" in data


def test_asr_status():
    response = client.get("/api/v1/asr/status")
    assert response.status_code == 200
    data = response.json()
    assert data["sample_rate"] == 16000
    assert data["format"] == "pcm_s16le"
    assert data["model"] == "universal-3-6-pro"


def test_create_token_success(monkeypatch):
    monkeypatch.setattr(settings, "_ASSEMBLYAI_API_KEY", "test_mock_api_key_12345")

    async def run():
        async def mock_handler(request: httpx.Request):
            assert request.headers.get("Authorization") == "test_mock_api_key_12345"
            assert "expires_in_seconds=60" in str(request.url)
            return httpx.Response(200, json={"token": "temp_mock_token_abc_xyz"})

        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            service = AssemblyAiTokenService(http_client=mock_http)
            result = await service.create_temporary_token(expires_in_seconds=60)

            assert result["token"] == "temp_mock_token_abc_xyz"
            assert result["expires_in"] == 60
            assert result["websocket_url"] == settings.ASSEMBLYAI_WEBSOCKET_URL
            assert result["sample_rate"] == 16000
            # Critical security check: API key must NOT be in result
            assert "test_mock_api_key_12345" not in str(result)

    asyncio.run(run())


def test_create_token_missing_api_key(monkeypatch):
    monkeypatch.setattr(settings, "_ASSEMBLYAI_API_KEY", "")

    async def run():
        service = AssemblyAiTokenService()
        with pytest.raises(Exception) as exc_info:
            await service.create_temporary_token()
        assert "AssemblyAI API key is not configured" in str(exc_info.value)

    asyncio.run(run())


def test_create_token_quota_exhausted_402(monkeypatch):
    monkeypatch.setattr(settings, "_ASSEMBLYAI_API_KEY", "test_mock_api_key")

    async def run():
        async def mock_handler(request: httpx.Request):
            return httpx.Response(402, json={"error": "Payment required / free credits exhausted"})

        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            service = AssemblyAiTokenService(http_client=mock_http)
            with pytest.raises(Exception) as exc_info:
                await service.create_temporary_token()
            assert "quota or rate limit exceeded" in str(exc_info.value)

    asyncio.run(run())


def test_create_token_rate_limited_429(monkeypatch):
    monkeypatch.setattr(settings, "_ASSEMBLYAI_API_KEY", "test_mock_api_key")

    async def run():
        async def mock_handler(request: httpx.Request):
            return httpx.Response(429, json={"error": "Too many requests"})

        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            service = AssemblyAiTokenService(http_client=mock_http)
            with pytest.raises(Exception) as exc_info:
                await service.create_temporary_token()
            assert "quota or rate limit exceeded" in str(exc_info.value)

    asyncio.run(run())


def test_create_token_unauthorized_401(monkeypatch):
    monkeypatch.setattr(settings, "_ASSEMBLYAI_API_KEY", "bad_key")

    async def run():
        async def mock_handler(request: httpx.Request):
            return httpx.Response(401, json={"error": "Invalid API key"})

        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            service = AssemblyAiTokenService(http_client=mock_http)
            with pytest.raises(Exception) as exc_info:
                await service.create_temporary_token()
            assert "Invalid AssemblyAI credentials" in str(exc_info.value)

    asyncio.run(run())
