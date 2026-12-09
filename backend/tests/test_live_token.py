import asyncio
import json
import httpx
import pytest
from fastapi.testclient import TestClient

from app.main import app
from app.config import settings
from app.auth import create_dev_jwt, live_rate_limiter
from app.services.gemini_live_token_service import GeminiLiveTokenService, live_token_service

client = TestClient(app)


def test_live_status_endpoint():
    resp = client.get("/api/v1/live/status")
    assert resp.status_code == 200
    data = resp.json()
    assert data["model"] == settings.gemini_live_model
    assert data["input_sample_rate"] == 16000
    assert data["output_sample_rate"] == 24000


def test_live_token_requires_auth_when_enabled_and_enforces_rate_limit(monkeypatch):
    live_rate_limiter.reset()
    monkeypatch.setattr(settings, "REQUIRE_AUTH", True)
    unauth = client.post("/api/v1/live/token")
    assert unauth.status_code == 401

    monkeypatch.setattr(settings, "_GEMINI_API_KEY", "mock_gemini_secret_xyz")
    monkeypatch.setattr(live_rate_limiter, "max_requests", 2)
    jwt_token = create_dev_jwt(user_id="live_user_1")
    headers = {"Authorization": f"Bearer {jwt_token}"}

    async def mock_handler(request: httpx.Request):
        assert request.headers.get("x-goog-api-key") == "mock_gemini_secret_xyz"
        body = json.loads(request.content.decode("utf-8"))
        assert body["bidi_generate_content_setup"]["model"] == "models/gemini-3.8-live"
        assert body["bidi_generate_content_setup"]["generation_config"]["response_modalities"] == ["AUDIO"]
        decls = body["bidi_generate_content_setup"]["tools"][0]["function_declarations"]
        names = {d["name"] for d in decls}
        assert len(names) == 27
        assert {"web_search", "get_live_weather", "resolve_datetime", "clear_user_memories", "control_active_media"}.issubset(names)
        return httpx.Response(200, json={"name": "auth_tokens/mock_ephemeral_123"})

    async def run():
        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            monkeypatch.setattr(live_token_service, "_client", mock_http)
            r1 = client.post("/api/v1/live/token", headers=headers)
            r2 = client.post("/api/v1/live/token", headers=headers)
            r3 = client.post("/api/v1/live/token", headers=headers)
            assert r1.status_code == 201
            assert r2.status_code == 201
            assert r3.status_code == 429
            payload = r1.json()
            assert payload["token"] == "auth_tokens/mock_ephemeral_123"
            assert payload["new_session_expires_at"]
            assert "BidiGenerateContentConstrained" in payload["websocket_url"]
            assert "mock_gemini_secret_xyz" not in json.dumps(payload)

    asyncio.run(run())
    live_rate_limiter.reset()


def test_live_token_missing_api_key_returns_500(monkeypatch):
    monkeypatch.setattr(settings, "_GEMINI_API_KEY", "")

    async def run():
        svc = GeminiLiveTokenService()
        with pytest.raises(Exception) as exc_info:
            await svc.create_ephemeral_token()
        assert "not configured" in str(exc_info.value)

    asyncio.run(run())


def test_live_token_upstream_401_and_429(monkeypatch):
    monkeypatch.setattr(settings, "_GEMINI_API_KEY", "bad_key")

    async def run_401():
        async def h(req: httpx.Request):
            return httpx.Response(401, json={"error": "unauthorized"})
        async with httpx.AsyncClient(transport=httpx.MockTransport(h)) as mock_http:
            svc = GeminiLiveTokenService(http_client=mock_http)
            with pytest.raises(Exception) as exc:
                await svc.create_ephemeral_token()
            assert getattr(exc.value, "status_code", None) == 502

    async def run_429():
        async def h(req: httpx.Request):
            return httpx.Response(429, json={"error": "rate limit"})
        async with httpx.AsyncClient(transport=httpx.MockTransport(h)) as mock_http:
            svc = GeminiLiveTokenService(http_client=mock_http)
            with pytest.raises(Exception) as exc:
                await svc.create_ephemeral_token()
            assert getattr(exc.value, "status_code", None) == 429

    asyncio.run(run_401())
    asyncio.run(run_429())


def test_live_datetime_tool_and_tenant_memory_isolation(monkeypatch):
    monkeypatch.setattr(settings, "REQUIRE_AUTH", True)
    jwt_a = create_dev_jwt(user_id="tenant_a")
    jwt_b = create_dev_jwt(user_id="tenant_b")

    dt_resp = client.post(
        "/api/v1/live/tools/datetime",
        headers={"Authorization": f"Bearer {jwt_a}"},
        json={"expression": "tomorrow"},
    )
    assert dt_resp.status_code == 200
    assert dt_resp.json()["status"] == "success"

    sync_a = client.post(
        "/api/v1/live/memory",
        headers={"Authorization": f"Bearer {jwt_a}"},
        json={"memories": ["Prefers Tamil"]},
    )
    assert sync_a.status_code == 200
    assert sync_a.json()["memories"] == ["Prefers Tamil"]

    get_b = client.get(
        "/api/v1/live/memory",
        headers={"Authorization": f"Bearer {jwt_b}"},
    )
    assert get_b.status_code == 200
    assert get_b.json()["memories"] == []


def test_web_search_gemini_grounding_with_shared_client_and_response_fields(monkeypatch):
    from app.services.web_search_service import web_search_service

    monkeypatch.setattr(settings, "_GEMINI_API_KEY", "mock_gemini_key")
    monkeypatch.setattr(settings, "REQUIRE_AUTH", False)

    async def mock_handler(request: httpx.Request):
        if "generativelanguage.googleapis.com" in str(request.url):
            return httpx.Response(
                200,
                json={
                    "candidates": [
                        {
                            "content": {"parts": [{"text": "Gemini 3.8 Live is active."}]},
                            "groundingMetadata": {
                                "webSearchQueries": ["Gemini 3.8 Live"],
                                "groundingChunks": [
                                    {"web": {"uri": "https://ai.google.dev/live", "title": "Google AI"}}
                                ],
                            },
                        }
                    ]
                },
            )
        return httpx.Response(404)

    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(mock_handler)) as shared_client:
            monkeypatch.setattr(web_search_service, "_client", shared_client)
            resp = client.post("/api/v1/reason/search", json={"query": "Gemini 3.8 Live"})
            assert resp.status_code == 200
            data = resp.json()
            assert data["grounding_provider"] == "gemini_google_search"
            assert data["sources"][0]["url"] == "https://ai.google.dev/live"
            assert "Gemini 3.8 Live" in data["answer"]

    asyncio.run(run())


def test_tenant_memory_store_persists_across_restarts_and_rejects_secrets(tmp_path):
    from app.auth import TenantMemoryStore

    store_file = tmp_path / "memories.json"
    s1 = TenantMemoryStore(storage_path=store_file)
    assert s1.add_memory("u1", "Prefers concise Tamil answers") is True
    assert s1.add_memory("u1", "api_key=sk-1234567890abcdef") is False

    s2 = TenantMemoryStore(storage_path=store_file)
    assert s2.get_memory("u1") == ["Prefers concise Tamil answers"]


def test_tenant_memory_store_concurrency_corruption_and_json_migration(tmp_path):
    import threading
    from app.auth import TenantMemoryStore

    # 1. Zero-data-loss migration from legacy JSON
    legacy_json = tmp_path / "tenant_memories.json"
    legacy_json.write_text(json.dumps({"u_mig": ["Likes filter coffee"], "u_other": ["Lives in Hosur"]}), encoding="utf-8")
    store = TenantMemoryStore(storage_path=legacy_json)
    assert store.get_memory("u_mig") == ["Likes filter coffee"]
    assert store.get_memory("u_other") == ["Lives in Hosur"]

    # 2. Concurrent multi-thread writes preserve every entry without clobbering
    errors = []

    def worker(idx: int):
        try:
            store.add_memory("u_conc", f"Concurrent memory item {idx}")
        except Exception as exc:
            errors.append(exc)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(12)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert not errors
    items = store.get_memory("u_conc")
    assert len(items) == 12
    assert "u_conc" not in store.get_memory("u_mig")

    # 3. Corrupted SQLite file recovery without crash
    db_file = tmp_path / "corrupt.db"
    db_file.write_bytes(b"not a valid sqlite database bytes!!!")
    recovered = TenantMemoryStore(storage_path=db_file)
    assert recovered.get_memory("u_any") == []
    assert recovered.add_memory("u_any", "Recovered fact") is True
    assert recovered.get_memory("u_any") == ["Recovered fact"]


def test_legacy_json_migration_is_archived_and_erasure_persists_across_restarts(tmp_path):
    from app.auth import TenantMemoryStore

    legacy_json = tmp_path / "tenant_memories.json"
    legacy_json.write_text(json.dumps({"u_del": ["Old fact"]}), encoding="utf-8")
    store = TenantMemoryStore(storage_path=legacy_json)
    assert store.get_memory("u_del") == ["Old fact"]
    assert not legacy_json.exists()
    assert (tmp_path / "tenant_memories.json.migrated").exists()

    store.clear_memory("u_del")
    restarted = TenantMemoryStore(storage_path=tmp_path / "tenant_memories.db")
    assert restarted.get_memory("u_del") == []


def test_tool_schemas_declare_confirmation_and_control_active_media():
    from app.models.tool_schemas import get_gemini_function_declarations, get_standard_tools

    std_names = {t["function"]["name"] for t in get_standard_tools()}
    assert "control_active_media" in std_names

    decls = {d["name"]: d for d in get_gemini_function_declarations()}
    for gated in ("manage_alarm", "place_phone_call", "send_message", "manage_calendar", "manage_email", "manage_user_memory"):
        props = decls[gated]["parameters"]["properties"]
        assert "confirmation" in props, f"{gated} missing confirmation schema property"
        assert props["confirmation"]["type"] == "BOOLEAN"


def test_web_search_429_cooldown_and_ungrounded_rejection(monkeypatch):
    from app.services.web_search_service import WebSearchService

    monkeypatch.setattr(settings, "_GEMINI_API_KEY", "mock_gemini_key")
    gemini_calls = 0

    async def mock_handler(request: httpx.Request):
        nonlocal gemini_calls
        if "generativelanguage.googleapis.com" in str(request.url):
            gemini_calls += 1
            if gemini_calls == 1:
                return httpx.Response(429, json={"error": {"message": "quota exceeded"}})
            return httpx.Response(200, json={"candidates": [{"content": {"parts": [{"text": "Ungrounded"}]}, "groundingMetadata": {}}]})
        if "news.google.com" in str(request.url):
            rss = """<?xml version="1.0" encoding="UTF-8"?><rss><channel><item><title>Gold Rate Today Chennai - Mint</title><link>https://example.com/gold</link><pubDate>Thu, 03 Dec 2026 10:00:00 GMT</pubDate><source>Mint</source></item></channel></rss>"""
            return httpx.Response(200, text=rss)
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(mock_handler)) as c:
            svc = WebSearchService(http_client=c, use_gemini_grounding=True)
            res1 = await svc.search("today gold rate")
            assert res1["status"] == "success"
            assert res1["source"] == "Google News RSS"
            assert res1["sources"][0]["url"] == "https://example.com/gold"
            res2 = await svc.search("today gold rate Chennai")
            assert res2["status"] == "success"
            assert gemini_calls == 1  # Cooldown prevented second Gemini call

    asyncio.run(_run())
