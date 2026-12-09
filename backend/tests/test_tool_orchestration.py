import asyncio
import pytest
import httpx
from fastapi.testclient import TestClient

from app.main import app
from app.config import settings
from app.services.web_search_service import WebSearchService
from app.models.tool_schemas import get_standard_tools

client = TestClient(app)


def test_standard_tools_schema():
    tools = get_standard_tools()
    assert len(tools) >= 10
    names = [t["function"]["name"] for t in tools]
    assert "web_search" in names
    assert "open_app" in names
    assert "control_device_setting" in names
    assert "manage_alarm" in names
    assert "manage_timer" in names
    assert "manage_calendar" in names
    assert "manage_tasks_notes" in names
    assert "place_phone_call" in names
    assert "send_message" in names


def test_web_search_service_weather_mock():
    async def run():
        async def mock_handler(request: httpx.Request):
            assert "wttr.in" in str(request.url)
            return httpx.Response(
                200,
                json={
                    "current_condition": [
                        {
                            "temp_C": "24",
                            "temp_F": "75",
                            "weatherDesc": [{"value": "Sunny"}],
                            "humidity": "45",
                            "windspeedKmph": "12",
                        }
                    ],
                    "nearest_area": [
                        {
                            "areaName": [{"value": "Tokyo"}],
                            "country": [{"value": "Japan"}],
                        }
                    ],
                },
            )

        transport = httpx.MockTransport(mock_handler)
        async with httpx.AsyncClient(transport=transport) as mock_http:
            service = WebSearchService(http_client=mock_http)
            result = await service.search("weather in Tokyo")
            assert result["status"] == "success"
            assert "Tokyo" in result["results"][0]["snippet"]
            assert "24°C" in result["results"][0]["snippet"]
            assert result["results"][0]["condition"] == "Sunny"

    asyncio.run(run())


def test_web_search_endpoint():
    response = client.post("/api/v1/reason/search", json={"query": "weather in London"})
    assert response.status_code == 200
    data = response.json()
    assert data["status"] in ("success", "empty")
    assert "query" in data


def test_orchestrate_live_device_action_tool_selection():
    if not settings.is_groq_configured():
        pytest.skip("GROQ_API_KEY not configured in backend/.env")

    # Asking to open an app should select the open_app tool
    response = client.post(
        "/api/v1/reason/orchestrate",
        json={"prompt": "Open WhatsApp for me."},
    )
    if response.status_code == 429:
        pytest.skip("Upstream Groq API free-tier rate limit (HTTP 429) reached; skipping live test.")
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "success"
    # Either returns tool_call with open_app or executed response
    assert data.get("tool_calls") is not None or "whatsapp" in data.get("answer", "").lower()
    if data.get("tool_calls"):
        tool_names = [tc["name"] for tc in data["tool_calls"]]
        assert "open_app" in tool_names
        app_arg = data["tool_calls"][0]["arguments"]["app_name"]
        assert "whatsapp" in app_arg.lower()


def test_orchestrate_live_weather_search_and_synthesis():
    if not settings.is_groq_configured():
        pytest.skip("GROQ_API_KEY not configured in backend/.env")

    # Asking for current weather should trigger search and synthesize accurate answer
    response = client.post(
        "/api/v1/reason/orchestrate",
        json={"prompt": "What is the weather in Paris right now?"},
    )
    if response.status_code == 429:
        pytest.skip("Upstream Groq API free-tier rate limit (HTTP 429) reached; skipping live test.")
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "success"
    answer = data.get("answer", "")
    assert len(answer) > 0
    # Search data should be retrieved or referenced in the response
    assert "paris" in answer.lower() or data.get("search_data") is not None


def test_orchestrate_with_tool_results_react_turn():
    if not settings.is_groq_configured():
        pytest.skip("GROQ_API_KEY not configured in backend/.env")

    # Feed a tool result back to the orchestrator to simulate ReAct second turn
    response = client.post(
        "/api/v1/reason/orchestrate",
        json={
            "prompt": "Find Rahul's number and tell me.",
            "tool_results": [
                {
                    "tool_call_id": "call_search_101",
                    "name": "search_contacts",
                    "arguments": {"name_query": "Rahul"},
                    "result": {"found": True, "name": "Rahul Sharma", "phone": "+919876543210"},
                }
            ],
        },
    )
    if response.status_code == 429:
        pytest.skip("Upstream Groq API free-tier rate limit (HTTP 429) reached; skipping live test.")
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "success"
    answer = data.get("answer", "") or data.get("content", "")
    assert len(answer) > 0 or data.get("tool_calls") is not None
