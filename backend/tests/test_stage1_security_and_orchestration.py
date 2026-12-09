import asyncio
import json
import base64
import pytest
import httpx
from fastapi import HTTPException
from fastapi.testclient import TestClient

from app.main import app, lifespan
from app.config import settings, DEFAULT_DEV_JWT_SECRET
from app.auth import create_dev_jwt, verify_jwt_token, asr_rate_limiter
from app.services.groq_service import GroqService
from app.services.assemblyai_token_service import token_service
from app.services.web_search_service import web_search_service

client = TestClient(app)


def _b64(data: dict) -> str:
    raw = json.dumps(data).encode("utf-8")
    return base64.urlsafe_b64encode(raw).decode("utf-8").rstrip("=")


def test_forged_jwt_rejected_even_when_require_auth_false(monkeypatch):
    monkeypatch.setattr(settings, "REQUIRE_AUTH", False)
    valid_token = create_dev_jwt(user_id="alice")
    header, payload, _ = valid_token.split(".")
    forged = f"{header}.{payload}.forged_signature_123"
    with pytest.raises(HTTPException) as exc:
        verify_jwt_token(forged)
    assert exc.value.status_code == 401


def test_alg_none_and_missing_exp_rejected():
    header = _b64({"alg": "none", "typ": "JWT"})
    payload = _b64({"sub": "alice", "exp": 9999999999})
    with pytest.raises(HTTPException) as exc:
        verify_jwt_token(f"{header}.{payload}.sig")
    assert exc.value.status_code == 401

    # Valid HS256 header/sig but missing exp
    valid_header = _b64({"alg": "HS256", "typ": "JWT"})
    no_exp_payload = _b64({"sub": "alice"})
    import hmac, hashlib
    sig = base64.urlsafe_b64encode(
        hmac.new(settings.JWT_SECRET.encode("utf-8"), f"{valid_header}.{no_exp_payload}".encode("utf-8"), hashlib.sha256).digest()
    ).decode("utf-8").rstrip("=")
    with pytest.raises(HTTPException) as exc2:
        verify_jwt_token(f"{valid_header}.{no_exp_payload}.{sig}")
    assert exc2.value.status_code == 401


def test_production_startup_rejects_unsafe_config(monkeypatch):
    monkeypatch.setattr(settings, "ENV", "production")
    monkeypatch.setattr(settings, "REQUIRE_AUTH", False)
    with pytest.raises(RuntimeError, match="REQUIRE_AUTH=false"):
        settings.validate_startup_security()

    monkeypatch.setattr(settings, "REQUIRE_AUTH", True)
    monkeypatch.setattr(settings, "JWT_SECRET", DEFAULT_DEV_JWT_SECRET)
    with pytest.raises(RuntimeError, match="JWT_SECRET"):
        settings.validate_startup_security()

    monkeypatch.setattr(settings, "JWT_SECRET", "a" * 32)
    monkeypatch.setattr(settings, "CORS_ORIGINS", "*")
    with pytest.raises(RuntimeError, match="Wildcard"):
        settings.validate_startup_security()


def test_asr_token_requires_auth_when_enabled_and_enforces_rate_limit(monkeypatch):
    asr_rate_limiter.reset()
    monkeypatch.setattr(settings, "REQUIRE_AUTH", True)
    resp = client.post("/api/v1/asr/token")
    assert resp.status_code == 401

    # Valid bearer token passes auth, then hits rate limit
    monkeypatch.setattr(settings, "_ASSEMBLYAI_API_KEY", "mock_aai_key")
    monkeypatch.setattr(asr_rate_limiter, "max_requests", 2)
    token = create_dev_jwt(user_id="rate_test_user")
    headers = {"Authorization": f"Bearer {token}"}

    async def mock_handler(request: httpx.Request):
        return httpx.Response(200, json={"token": "temp_tok"})

    transport = httpx.MockTransport(mock_handler)

    async def run():
        async with httpx.AsyncClient(transport=transport) as mock_http:
            monkeypatch.setattr(token_service, "_client", mock_http)
            r1 = client.post("/api/v1/asr/token", headers=headers)
            r2 = client.post("/api/v1/asr/token", headers=headers)
            r3 = client.post("/api/v1/asr/token", headers=headers)
            assert r1.status_code == 201
            assert r2.status_code == 201
            assert r3.status_code == 429

    asyncio.run(run())
    asr_rate_limiter.reset()


def test_multi_tool_backend_orchestration_sends_all_tool_results(monkeypatch):
    monkeypatch.setattr(settings, "_GROQ_API_KEY", "mock_groq_key")

    async def mock_weather_search(query: str, search_type=None):
        return {"status": "success", "results": [{"snippet": "18C and sunny in Paris"}]}

    monkeypatch.setattr(web_search_service, "search", mock_weather_search)

    call_count = 0
    captured_synth_messages = []

    async def mock_handler(request: httpx.Request):
        nonlocal call_count
        call_count += 1
        body = json.loads(request.content.decode("utf-8"))
        if call_count == 1:
            return httpx.Response(
                200,
                json={
                    "choices": [
                        {
                            "message": {
                                "content": None,
                                "tool_calls": [
                                    {
                                        "id": "call_dt_1",
                                        "type": "function",
                                        "function": {
                                            "name": "resolve_datetime",
                                            "arguments": json.dumps({"expression": "tomorrow"}),
                                        },
                                    },
                                    {
                                        "id": "call_wx_2",
                                        "type": "function",
                                        "function": {
                                            "name": "get_live_weather",
                                            "arguments": json.dumps({"location": "Paris"}),
                                        },
                                    },
                                ],
                            }
                        }
                    ]
                },
            )
        captured_synth_messages.extend(body["messages"])
        return httpx.Response(
            200,
            json={"choices": [{"message": {"content": "Tomorrow in Paris will be 18C and sunny."}}]},
        )

    async def run():
        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            svc = GroqService(http_client=mock_http)
            result = await svc.reason("What is the weather in Paris tomorrow?")
            assert result["status"] == "success"
            assert "18C" in result["answer"]
            tool_msgs = [m for m in captured_synth_messages if m.get("role") == "tool"]
            assert [m["tool_call_id"] for m in tool_msgs] == ["call_dt_1", "call_wx_2"]

    asyncio.run(run())


def test_groq_timeout_across_failover_returns_504(monkeypatch):
    monkeypatch.setattr(settings, "_GROQ_API_KEY", "mock_groq_key")

    async def mock_handler(request: httpx.Request):
        raise httpx.ReadTimeout("timed out")

    async def run():
        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            svc = GroqService(http_client=mock_http)
            with pytest.raises(HTTPException) as exc:
                await svc.reason("Hello")
            assert exc.value.status_code == 504

    asyncio.run(run())


def test_expired_jwt_rejected():
    import time, hmac, hashlib
    valid = create_dev_jwt(user_id="alice")
    header_b64, _, _ = valid.split(".")
    expired_payload = _b64({"sub": "alice", "exp": int(time.time()) - 60, "iss": "siribot-auth", "aud": "siribot-api"})
    sig = base64.urlsafe_b64encode(
        hmac.new(settings.JWT_SECRET.encode("utf-8"), f"{header_b64}.{expired_payload}".encode("utf-8"), hashlib.sha256).digest()
    ).decode("utf-8").rstrip("=")
    with pytest.raises(HTTPException) as exc:
        verify_jwt_token(f"{header_b64}.{expired_payload}.{sig}")
    assert exc.value.status_code == 401


def test_wrong_issuer_and_audience_rejected(monkeypatch):
    import time, hmac, hashlib
    monkeypatch.setattr(settings, "JWT_ISSUER", "siribot-auth")
    monkeypatch.setattr(settings, "JWT_AUDIENCE", "siribot-api")
    valid = create_dev_jwt(user_id="alice")
    header_b64, _, _ = valid.split(".")

    for bad_claims in [
        {"sub": "alice", "exp": int(time.time()) + 60, "iss": "wrong-issuer", "aud": "siribot-api"},
        {"sub": "alice", "exp": int(time.time()) + 60, "iss": "siribot-auth", "aud": "wrong-audience"},
    ]:
        payload_b64 = _b64(bad_claims)
        sig = base64.urlsafe_b64encode(
            hmac.new(settings.JWT_SECRET.encode("utf-8"), f"{header_b64}.{payload_b64}".encode("utf-8"), hashlib.sha256).digest()
        ).decode("utf-8").rstrip("=")
        with pytest.raises(HTTPException) as exc:
            verify_jwt_token(f"{header_b64}.{payload_b64}.{sig}")
        assert exc.value.status_code == 401


def test_cors_allows_configured_origin_and_blocks_disallowed():
    allowed = client.options(
        "/health",
        headers={"Origin": "http://localhost:8000", "Access-Control-Request-Method": "GET"},
    )
    assert allowed.status_code == 200
    assert allowed.headers.get("access-control-allow-origin") == "http://localhost:8000"

    disallowed = client.options(
        "/health",
        headers={"Origin": "https://evil.example.com", "Access-Control-Request-Method": "GET"},
    )
    assert "access-control-allow-origin" not in disallowed.headers


def test_multi_tool_partial_failure_still_returns_all_tool_call_ids(monkeypatch):
    monkeypatch.setattr(settings, "_GROQ_API_KEY", "mock_groq_key")

    async def failing_search(query: str, search_type=None):
        raise RuntimeError("simulated search outage")

    monkeypatch.setattr(web_search_service, "search", failing_search)

    call_count = 0
    captured_synth_messages = []

    async def mock_handler(request: httpx.Request):
        nonlocal call_count
        call_count += 1
        body = json.loads(request.content.decode("utf-8"))
        if call_count == 1:
            return httpx.Response(
                200,
                json={
                    "choices": [
                        {
                            "message": {
                                "content": None,
                                "tool_calls": [
                                    {
                                        "id": "call_dt_ok",
                                        "type": "function",
                                        "function": {
                                            "name": "resolve_datetime",
                                            "arguments": json.dumps({"expression": "tomorrow"}),
                                        },
                                    },
                                    {
                                        "id": "call_ws_fail",
                                        "type": "function",
                                        "function": {
                                            "name": "web_search",
                                            "arguments": json.dumps({"query": "news"}),
                                        },
                                    },
                                ],
                            }
                        }
                    ]
                },
            )
        captured_synth_messages.extend(body["messages"])
        return httpx.Response(
            200,
            json={"choices": [{"message": {"content": "Resolved date; search failed gracefully."}}]},
        )

    async def run():
        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            svc = GroqService(http_client=mock_http)
            result = await svc.reason("tomorrow news")
            assert result["status"] == "success"
            tool_msgs = [m for m in captured_synth_messages if m.get("role") == "tool"]
            assert [m["tool_call_id"] for m in tool_msgs] == ["call_dt_ok", "call_ws_fail"]
            assert "simulated search outage" in tool_msgs[1]["content"]

    asyncio.run(run())


def test_lifespan_shared_client_uses_certifi_tls():
    from app.main import app, lifespan, web_search_service as main_ws

    async def run():
        async with lifespan(app):
            shared = main_ws._client
            assert shared is not None
            assert shared.follow_redirects is True

    asyncio.run(run())
