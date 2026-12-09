import asyncio
import pytest
from app.services.web_search_service import WebSearchService

def test_weather_clean_location_extraction():
    service = WebSearchService()
    cases = [
        ("What is the current weather in Hosur? Tell me temperature and humidity.", "Hosur"),
        ("weather in Bengaluru", "Bengaluru"),
        ("current temperature of Tokyo right now please", "Tokyo"),
        ("how hot is it in New York today", "New York"),
        ("tell me weather for San Francisco", "San Francisco"),
        ("what is the humidity in Paris and temperature", "Paris"),
        ("Hosur", "Hosur"),
    ]
    for raw_query, expected_loc in cases:
        extracted = service._extract_clean_location(raw_query)
        assert extracted.lower() == expected_loc.lower(), f"Failed for '{raw_query}': got '{extracted}'"

def test_weather_search_live_hosur():
    async def run():
        service = WebSearchService()
        res = await service.search("What is the current weather in Hosur? Tell me temperature and humidity.")
        assert res["status"] == "success"
        assert "Open-Meteo" in res["source"]
        assert len(res["results"]) > 0
        result_item = res["results"][0]
        assert "Hosūr" in result_item["title"] or "Hosur" in result_item["title"]
        assert "temperature_c" in result_item
        assert "humidity" in result_item
        assert isinstance(result_item["temperature_c"], (int, float))
        assert isinstance(result_item["humidity"], (int, float))
        # Must NOT mention Wikipedia or Bengaluru historical extremes
        snippet = result_item["snippet"].lower()
        assert "kengeri" not in snippet
        assert "41.8" not in snippet
    asyncio.run(run())
