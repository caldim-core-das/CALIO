import asyncio
import pytest
import httpx
from fastapi.testclient import TestClient

from app.main import app
from app.config import settings
from app.services.groq_service import GroqService

client = TestClient(app)


def test_reasoning_status():
    response = client.get("/api/v1/reason/status")
    assert response.status_code == 200
    data = response.json()
    assert "configured" in data
    assert "model" in data
    assert data["provider"] == "Groq Cloud LLM"


def test_reasoning_missing_api_key(monkeypatch):
    monkeypatch.setattr(settings, "_GROQ_API_KEY", "")

    async def run():
        service = GroqService()
        with pytest.raises(Exception) as exc_info:
            await service.reason(prompt="What is 2 plus 2?")
        assert "Groq LLM API key is not configured" in str(exc_info.value)

    asyncio.run(run())


def test_reasoning_mock_success(monkeypatch):
    monkeypatch.setattr(settings, "_GROQ_API_KEY", "gsk_test_mock_groq_key_12345")

    async def run():
        async def mock_handler(request: httpx.Request):
            assert request.headers.get("Authorization") == "Bearer gsk_test_mock_groq_key_12345"
            content = request.content.decode("utf-8")
            assert "What is 2 plus 2?" in content
            return httpx.Response(
                200,
                json={
                    "choices": [
                        {
                            "message": {
                                "role": "assistant",
                                "content": "2 plus 2 equals 4.",
                            }
                        }
                    ]
                },
            )

        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            service = GroqService(http_client=mock_http)
            result = await service.reason(prompt="What is 2 plus 2?")

            assert result["answer"] == "2 plus 2 equals 4."
            assert result["model"] == settings.groq_model
            # Critical security check: API key must NOT be in result
            assert "gsk_test_mock_groq_key_12345" not in str(result)

    asyncio.run(run())


def test_reasoning_empty_prompt():
    response = client.post("/api/v1/reason", json={"prompt": "   "})
    assert response.status_code == 400


def test_reasoning_live_groq_if_configured():
    if not settings.is_groq_configured():
        pytest.skip("GROQ_API_KEY not configured in backend/.env")

    response = client.post(
        "/api/v1/reason",
        json={"prompt": "What is 2 plus 2? Answer in one short sentence."},
    )
    if response.status_code == 429:
        pytest.skip("Upstream Groq API free-tier rate limit (HTTP 429) reached; skipping live test.")
    assert response.status_code == 200
    data = response.json()
    assert "answer" in data
    assert "4" in data["answer"].lower() or "four" in data["answer"].lower()
    assert data["status"] == "success"
