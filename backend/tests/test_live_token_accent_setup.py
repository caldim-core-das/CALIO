import asyncio
import json

import httpx

from app.config import settings
from app.services.gemini_live_token_service import GeminiLiveTokenService
from app.services.live_prompt import LIVE_SYSTEM_INSTRUCTION


def _run_with_handler(monkeypatch, handler):
    monkeypatch.setattr(settings, "_GEMINI_API_KEY", "mock_key")

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            return await GeminiLiveTokenService(http_client=http).create_ephemeral_token()

    return asyncio.run(run())


def test_token_contains_system_prompt_language_hints_and_vad(monkeypatch):
    seen = {}

    def handler(request: httpx.Request):
        seen["body"] = json.loads(request.content.decode("utf-8"))
        return httpx.Response(200, json={"name": "auth_tokens/ok"})

    result = _run_with_handler(monkeypatch, handler)
    assert result["token"] == "auth_tokens/ok"
    setup = seen["body"]["bidi_generate_content_setup"]
    assert setup["system_instruction"]["parts"][0]["text"] == LIVE_SYSTEM_INSTRUCTION
    assert "I don't know" in LIVE_SYSTEM_INSTRUCTION  # present only inside the "never say" rule
    assert "SEARCH FIRST, NEVER REFUSE" in LIVE_SYSTEM_INSTRUCTION
    assert "hi-IN" in setup["input_audio_transcription"]["language_codes"]
    assert "Hosur" in setup["input_audio_transcription"]["custom_vocabulary"]
    assert "Caldim" not in setup["input_audio_transcription"]["custom_vocabulary"]
    assert "automatic_activity_detection" in setup["realtime_input_config"]
    # Function tools must still be present
    assert any(d["name"] == "web_search" for d in setup["tools"][0]["function_declarations"])


def test_token_retries_without_tuning_on_400(monkeypatch):
    bodies = []

    def handler(request: httpx.Request):
        body = json.loads(request.content.decode("utf-8"))
        bodies.append(body)
        if len(bodies) == 1:
            return httpx.Response(400, json={"error": {"message": "Unknown field"}})
        return httpx.Response(200, json={"name": "auth_tokens/retry_ok"})

    result = _run_with_handler(monkeypatch, handler)
    assert result["token"] == "auth_tokens/retry_ok"
    assert len(bodies) == 2
    retry_setup = bodies[1]["bidi_generate_content_setup"]
    assert "realtime_input_config" not in retry_setup
    assert retry_setup["input_audio_transcription"] == {}
    # Core setup must survive the retry
    assert retry_setup["system_instruction"]["parts"][0]["text"] == LIVE_SYSTEM_INSTRUCTION
    assert retry_setup["tools"]
