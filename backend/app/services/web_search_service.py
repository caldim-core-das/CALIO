import datetime
import html
import logging
import re
import ssl
import urllib.parse
import xml.etree.ElementTree as ET
from typing import Dict, Any, List, Optional
import httpx
try:
    import certifi
    _SSL_CONTEXT: Any = ssl.create_default_context(cafile=certifi.where())
except ImportError:
    _SSL_CONTEXT = ssl.create_default_context()

import time
from ..config import settings
from .analytics_store import analytics_store
from .time_service import time_service

logger = logging.getLogger("siribot.search")


class WebSearchService:
    """Real-time Internet search and current information retrieval service.

    Capabilities:
    - Live weather forecasts across cities worldwide (via wttr.in JSON API).
    - Latest breaking news, current events, and topic search (via Google News RSS).
    - Factual, technical, and encyclopedic search (via Wikipedia search API).
    - Strict source attribution and error resilience with zero client key exposure.
    """

    def __init__(
        self,
        http_client: Optional[httpx.AsyncClient] = None,
        use_gemini_grounding: bool = True,
    ):
        self._client = http_client
        self._use_gemini_grounding = use_gemini_grounding
        self._gemini_cooldown_until: Optional[datetime.datetime] = None

    async def _get_client(self) -> httpx.AsyncClient:
        if self._client is not None:
            return self._client
        return httpx.AsyncClient(
            timeout=8.0,
            verify=_SSL_CONTEXT,
            follow_redirects=True,
            headers={
                "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
            },
        )

    WEATHER_STOP_WORDS = {
        "weather", "temperature", "temp", "humidity", "forecast", "conditions", "climate",
        "tell", "me", "and", "please", "today", "now", "tonight", "tomorrow", "what", "is",
        "the", "in", "for", "at", "of", "right", "currently", "show", "give", "check",
        "how", "hot", "cold", "live", "current", "raining", "rain", "report", "details",
        "a", "an", "degree", "celsius", "fahrenheit"
    }

    def _extract_clean_location(self, query: str) -> str:
        """Extract a clean city or geographical location by removing conversational fillers and weather keywords."""
        cleaned = re.sub(r"[?!.,;:\"']+", " ", query).strip()
        parts = re.split(r"\b(?:in|for|at|of)\b", cleaned, flags=re.IGNORECASE)
        candidate = parts[-1].strip() if len(parts) > 1 else cleaned

        tokens = candidate.split()
        loc_tokens = [t for t in tokens if t.lower() not in self.WEATHER_STOP_WORDS]
        if loc_tokens:
            return " ".join(loc_tokens).strip()

        all_tokens = [t for t in cleaned.split() if t.lower() not in self.WEATHER_STOP_WORDS]
        if all_tokens:
            return " ".join(all_tokens).strip()

        return candidate or cleaned

    def _is_weather_query(self, query: str) -> Optional[str]:
        lower = query.lower().strip()
        non_weather_indicators = [
            "climate change", "global warming", "news", "headline", "article",
            "boiling", "melting", "freezing point", "history of", "definition",
            "convert ", "celsius to fahrenheit", "fahrenheit to celsius",
            "bachelor", "master's degree", "college degree", "cpu temperature", "gpu temperature",
        ]
        if any(nw in lower for nw in non_weather_indicators) and "weather" not in lower and "forecast" not in lower:
            return None
        weather_words = [
            "weather", "temperature", "humidity", "forecast", "raining",
            "how hot", "how cold", "celsius", "fahrenheit"
        ]
        has_rain = bool(re.search(r"\brain\b", lower))
        has_weather_word = any(re.search(rf"\b{re.escape(w)}\b", lower) for w in weather_words)
        if has_rain or has_weather_word:
            loc = self._extract_clean_location(query)
            return loc if loc else "current location"
        return None

    def _is_news_query(self, query: str) -> bool:
        lower = query.lower()
        return bool(
            re.search(
                r"\b(?:news|headline|headlines|breaking news|latest update|current events|what happened in|what is happening)\b",
                lower,
            )
        )

    def _is_current_or_rate_query(self, query: str) -> bool:
        lower = query.lower()
        current_terms = [
            "today", "latest", "current", "rate", "price", "gold", "silver",
            "stock", "market", "score", "result", "match", "winner",
            "company", "ceo", "launch", "2026", "2025", "yesterday", "live",
        ]
        return any(re.search(rf"\b{re.escape(term)}\b", lower) for term in current_terms)

    def classify_search_intent(
        self,
        query: str,
        conversation_history: Optional[List[Dict[str, str]]] = None,
    ) -> Dict[str, Any]:
        """Deterministic search-intent classifier for live vs timeless queries."""
        trimmed = (query or "").strip()
        if not trimmed:
            return {"requires_search": False, "search_type": "general", "category": "empty", "resolved_query": ""}

        lower = trimmed.lower()
        has_live_signal = (
            self._is_weather_query(trimmed) is not None
            or self._is_news_query(trimmed)
            or self._is_current_or_rate_query(trimmed)
            or self._is_rate_or_score_query(trimmed)
            or bool(
                re.search(
                    r"(தங்க|விலை|வானிலை|மழை|செய்தி|கிரிக்கெட்|ஸ்கோர்|அரசு|இன்று|இன்றைய|thanga vilai|vilai enna|rate enna|company pathi|news enna|score enna|inniku|innaiku|ippo)",
                    lower,
                )
            )
        )

        timeless_concepts = (
            "jwt", "json web token", "react", "node.js", "nodejs", "event loop",
            "hash map", "hashmap", "hash table", "binary search", "linked list",
            "rest api", "graphql", "http", "https", "tcp", "dns", "sql", "nosql",
            "docker", "kubernetes", "recursion", "closure", "rag", "machine learning",
            "oauth", "cors",
        )
        is_timeless_starter = bool(
            re.match(r"^(?:what is|what are|explain|define|how does|how do|describe|compare)\b", lower)
        )
        if not has_live_signal and is_timeless_starter:
            if any(re.search(rf"\b{re.escape(c)}\b", lower) for c in timeless_concepts):
                return {
                    "requires_search": False,
                    "search_type": "general",
                    "category": "internal_knowledge",
                    "resolved_query": trimmed,
                }

        resolved_query = trimmed
        follow_up_match = bool(
            re.search(
                r"\b(?:that company|this company|them|their|they|it|its|what about today|tell me more|more details|where is it located|who is the ceo|what do they do|what does it do)\b",
                lower,
            )
        )
        if follow_up_match and conversation_history:
            for turn in reversed(conversation_history):
                if turn.get("role") == "user" and (turn.get("content") or "").strip():
                    prior_tokens = [
                        t
                        for t in re.findall(r"[A-Za-z0-9\u0B80-\u0BFF]+", turn["content"])
                        if len(t) >= 2 and t.lower() not in {"what", "where", "who", "tell", "about", "today", "latest"}
                    ]
                    if prior_tokens:
                        resolved_query = f"{' '.join(prior_tokens[:4])} {trimmed}"
                    break

        if self._is_weather_query(resolved_query) is not None:
            return {"requires_search": True, "search_type": "weather", "category": "weather", "resolved_query": resolved_query}
        if self._is_news_query(resolved_query):
            return {"requires_search": True, "search_type": "news", "category": "news", "resolved_query": resolved_query}
        if has_live_signal:
            return {"requires_search": True, "search_type": "general", "category": "live_information", "resolved_query": resolved_query}

        return {"requires_search": False, "search_type": "general", "category": "internal_knowledge", "resolved_query": resolved_query}

    @staticmethod
    def _normalize_response(
        query: str,
        *,
        status: str,
        source: str,
        grounding_provider: str,
        answer: Optional[str] = None,
        results: Optional[List[Dict[str, Any]]] = None,
        sources: Optional[List[Dict[str, str]]] = None,
        message: Optional[str] = None,
        timestamp: Optional[str] = None,
        search_queries: Optional[List[str]] = None,
    ) -> Dict[str, Any]:
        ts = timestamp or datetime.datetime.now(datetime.timezone.utc).isoformat()
        norm_results: List[Dict[str, Any]] = []
        for r in (results or []):
            if not isinstance(r, dict):
                continue
            item = dict(r)
            item.setdefault("title", "")
            item.setdefault("snippet", "")
            item.setdefault("url", "")
            item.setdefault("source", source)
            if "published_at" not in item:
                item["published_at"] = item.get("published_local") or item.get("published_raw") or ""
            norm_results.append(item)
        return {
            "query": query,
            "status": status,
            "success": status == "success",
            "source": source,
            "grounding_provider": grounding_provider,
            "answer": answer or "",
            "results": norm_results,
            "sources": sources or [],
            "search_queries": search_queries or [],
            "message": message,
            "timestamp": ts,
        }

    async def search(
        self,
        query: str,
        search_type: Optional[str] = None,
        user_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Performs a live structured web search based on user query intent."""
        trimmed = query.strip()
        if not trimmed:
            return self._normalize_response(
                query,
                status="error",
                source="Web Search Gateway",
                grounding_provider="none",
                message="Empty search query provided.",
            )

        client = await self._get_client()
        should_close = self._client is None
        started_mono = time.monotonic()

        def _record(res: Dict[str, Any]) -> Dict[str, Any]:
            latency_ms = int((time.monotonic() - started_mono) * 1000)
            used = str(res.get("grounding_provider") or "none")
            ok = res.get("status") == "success"
            primary = "open_meteo" if (search_type == "weather" or self._is_weather_query(trimmed) is not None) else "gemini_search"
            analytics_store.record_search_event(
                user_id=user_id,
                search_type=search_type or "general",
                primary_provider=primary,
                fallback_provider=used if used != primary else None,
                provider_used=used,
                success=ok,
                result_count=len(res.get("results") or []),
                latency_ms=latency_ms,
                error_category=None if ok else str(res.get("status") or "empty"),
            )
            analytics_store.record_api_usage(
                provider=used if used != "none" else primary,
                model="gemini-3.5-flash-lite" if used == "gemini_search" else None,
                user_id=user_id,
                request_category="web_search",
                duration_ms=latency_ms,
                success=ok,
                search_count=1,
                error_category=None if ok else str(res.get("status") or "empty"),
            )
            return res

        try:
            # 1. Weather Intent (Open-Meteo -> wttr.in specialist)
            is_weather_intent = (search_type == "weather") or (self._is_weather_query(trimmed) is not None)
            if is_weather_intent:
                location = self._extract_clean_location(trimmed) if search_type == "weather" else self._is_weather_query(trimmed)
                location = location or trimmed
                weather_res = await self._fetch_weather(client, location)
                if weather_res:
                    return self._normalize_response(
                        weather_res.get("query", trimmed),
                        status=weather_res.get("status", "success"),
                        source=weather_res.get("source", "Open-Meteo Meteorological Service"),
                        grounding_provider=weather_res.get("grounding_provider", "open_meteo"),
                        answer=weather_res.get("answer"),
                        results=weather_res.get("results"),
                        sources=weather_res.get("sources"),
                        timestamp=weather_res.get("timestamp"),
                    )

                return self._normalize_response(
                    f"weather in {location}",
                    status="not_found",
                    source="Open-Meteo Meteorological Service",
                    grounding_provider="none",
                    message=f"Could not find live weather conditions for '{location}'. Please verify the city or location name.",
                )

            # 2. Gemini Google Search Grounding (Priority 1 for non-weather)
            if self._use_gemini_grounding and settings.is_gemini_configured():
                gemini_res = await self._fetch_gemini_grounding(client, trimmed)
                if gemini_res and gemini_res.get("results"):
                    self._log_search_diag(trimmed, search_type, gemini_res)
                    return _record(gemini_res)

            # 3. Specialist News Queries (Google News RSS)
            is_news = search_type == "news" or self._is_news_query(trimmed)
            is_live_or_rate = self._is_current_or_rate_query(trimmed)
            if is_news:
                news_res = await self._fetch_news(client, trimmed)
                if news_res and news_res.get("results") and self._results_look_relevant(trimmed, news_res["results"], is_news=True):
                    self._log_search_diag(trimmed, search_type, news_res)
                    return news_res

            # 4. Encyclopedic / Technical Lookup (when explicitly factual and not a live rate/company/news query)
            if search_type == "factual" and not is_live_or_rate and not is_news:
                factual_res = await self._fetch_factual(client, trimmed)
                if factual_res and factual_res.get("results") and self._results_look_relevant(trimmed, factual_res["results"]):
                    self._log_search_diag(trimmed, search_type, factual_res)
                    return factual_res

            # 5. Live Web Search Priority: Bing RSS (Priority 2) -> DuckDuckGo Lite (Priority 3)
            bing_res = await self._fetch_bing_rss(client, trimmed)
            if bing_res and bing_res.get("results") and self._results_look_relevant(trimmed, bing_res["results"]):
                self._log_search_diag(trimmed, search_type, bing_res)
                return _record(bing_res)

            ddg_res = await self._fetch_duckduckgo_lite(client, trimmed)
            if ddg_res and ddg_res.get("results") and self._results_look_relevant(trimmed, ddg_res["results"]):
                self._log_search_diag(trimmed, search_type, ddg_res)
                return _record(ddg_res)

            # 6. Specialist fallbacks: Wikipedia and relevance-validated Google News RSS
            factual_res = await self._fetch_factual(client, trimmed)
            if factual_res and factual_res.get("results") and self._results_look_relevant(trimmed, factual_res["results"]):
                self._log_search_diag(trimmed, search_type, factual_res)
                return _record(factual_res)

            if not is_news:
                fallback_news = await self._fetch_news(client, trimmed)
                if (
                    fallback_news
                    and fallback_news.get("results")
                    and self._results_look_relevant(trimmed, fallback_news["results"], is_news=True)
                ):
                    self._log_search_diag(trimmed, search_type, fallback_news)
                    return _record(fallback_news)

            empty_res = self._normalize_response(
                trimmed,
                status="empty",
                source="Web Search Gateway",
                grounding_provider="none",
                message=f"No real-time search results found for '{trimmed}'. Could not verify current information.",
            )
            self._log_search_diag(trimmed, search_type, empty_res)
            return _record(empty_res)

        except Exception as exc:
            logger.error("[WebSearchService] Search failed for query '%s': %s", trimmed, exc)
            return self._normalize_response(
                trimmed,
                status="error",
                source="Web Search Gateway",
                grounding_provider="none",
                message="Search service encountered a temporary error.",
            )
        finally:
            if should_close:
                await client.aclose()

    async def _fetch_weather(self, client: httpx.AsyncClient, location: str) -> Optional[Dict[str, Any]]:
        safe_loc = urllib.parse.quote(location)
        WMO_CODES = {
            0: "Clear sky",
            1: "Mainly clear",
            2: "Partly cloudy",
            3: "Overcast",
            45: "Fog",
            48: "Depositing rime fog",
            51: "Light drizzle",
            53: "Moderate drizzle",
            55: "Dense drizzle",
            61: "Slight rain",
            63: "Moderate rain",
            65: "Heavy rain",
            71: "Slight snowfall",
            73: "Moderate snowfall",
            75: "Heavy snowfall",
            80: "Rain showers",
            81: "Moderate rain showers",
            82: "Violent rain showers",
            95: "Thunderstorm",
            96: "Thunderstorm with slight hail",
            99: "Thunderstorm with heavy hail",
        }

        # Priority 1: Open-Meteo High-Precision API with full 7-day forecast and geocoding
        try:
            geo_url = f"https://geocoding-api.open-meteo.com/v1/search?name={safe_loc}&count=1"
            geo_resp = await client.get(geo_url, timeout=4.0)
            if geo_resp.status_code == 200:
                geo_data = geo_resp.json()
                results = geo_data.get("results", [])
                if not results:
                    # Multi-word fallback: test individual tokens for geocoding
                    parts = [p.strip() for p in location.split() if len(p.strip()) > 2]
                    for p in parts:
                        fb_url = f"https://geocoding-api.open-meteo.com/v1/search?name={urllib.parse.quote(p)}&count=1"
                        fb_resp = await client.get(fb_url, timeout=3.0)
                        if fb_resp.status_code == 200:
                            fb_results = fb_resp.json().get("results", [])
                            if fb_results:
                                results = fb_results
                                break
                if results:
                    best = results[0]
                    lat = best.get("latitude")
                    lon = best.get("longitude")
                    city_name = best.get("name", location.capitalize())
                    admin1 = best.get("admin1", "")
                    country = best.get("country", "")
                    place_str = f"{city_name}, {admin1}, {country}".replace(", ,", ",").strip(", ")

                    forecast_url = (
                        f"https://api.open-meteo.com/v1/forecast?latitude={lat}&longitude={lon}"
                        f"&current=temperature_2m,relative_humidity_2m,apparent_temperature,precipitation,weather_code,wind_speed_10m"
                        f"&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=auto"
                    )
                    f_resp = await client.get(forecast_url, timeout=5.0)
                    if f_resp.status_code == 200:
                        f_data = f_resp.json()
                        current = f_data.get("current", {})
                        temp_c = current.get("temperature_2m", "N/A")
                        feels_like_c = current.get("apparent_temperature", temp_c)
                        humidity = current.get("relative_humidity_2m", "N/A")
                        precip_mm = current.get("precipitation", 0.0)
                        w_code = current.get("weather_code", 0)
                        condition = WMO_CODES.get(w_code, "Clear")
                        wind_kmh = current.get("wind_speed_10m", "N/A")

                        temp_f = round(temp_c * 9 / 5 + 32, 1) if isinstance(temp_c, (int, float)) else "N/A"
                        feels_f = round(feels_like_c * 9 / 5 + 32, 1) if isinstance(feels_like_c, (int, float)) else "N/A"

                        daily = f_data.get("daily", {})
                        daily_times = daily.get("time", [])
                        daily_codes = daily.get("weather_code", [])
                        daily_max = daily.get("temperature_2m_max", [])
                        daily_min = daily.get("temperature_2m_min", [])
                        daily_precip_prob = daily.get("precipitation_probability_max", [])

                        obs_time_raw = current.get("time", "")
                        location_tz = f_data.get("timezone", "")
                        obs_label = f"{obs_time_raw} ({location_tz})".strip() if obs_time_raw else "Live"

                        forecast_summary = ""
                        if len(daily_codes) > 1:
                            t_date = daily_times[1] if len(daily_times) > 1 else "Tomorrow"
                            t_code = daily_codes[1]
                            t_cond = WMO_CODES.get(t_code, "Clear")
                            t_max = daily_max[1] if len(daily_max) > 1 else ""
                            t_min = daily_min[1] if len(daily_min) > 1 else ""
                            t_prob = daily_precip_prob[1] if len(daily_precip_prob) > 1 else 0
                            forecast_summary = f" Forecast for {t_date}: {t_cond}, High {t_max}°C / Low {t_min}°C, {t_prob}% chance of rain."

                        snippet = (
                            f"Live weather for {place_str} (as of {obs_label}): {condition}, {temp_c}°C ({temp_f}°F), "
                            f"feels like {feels_like_c}°C ({feels_f}°F). "
                            f"Humidity: {humidity}%, Wind: {wind_kmh} km/h, Precipitation: {precip_mm} mm.{forecast_summary}"
                        )

                        return {
                            "query": f"weather in {location}",
                            "status": "success",
                            "source": "Open-Meteo Meteorological Service",
                            "observation_time": obs_time_raw,
                            "location_timezone": location_tz,
                            "results": [
                                {
                                    "title": f"Live Weather for {place_str}",
                                    "snippet": snippet,
                                    "source": "Open-Meteo",
                                    "temperature_c": temp_c,
                                    "condition": condition,
                                    "humidity": humidity,
                                    "observation_time": obs_time_raw,
                                }
                            ],
                            "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                        }
        except Exception as exc:
            logger.warning("[WebSearchService] Open-Meteo fetch failed (%s). Trying fallback...", exc)

        # Priority 2: wttr.in Meteorological Fallback
        url = f"https://wttr.in/{safe_loc}?format=j1"
        try:
            resp = await client.get(url, timeout=5.0)
            if resp.status_code == 200:
                data = resp.json()
                current = data.get("current_condition", [{}])[0]
                temp_c = current.get("temp_C", "N/A")
                temp_f = current.get("temp_F", "N/A")
                desc = current.get("weatherDesc", [{}])[0].get("value", "Clear")
                humidity = current.get("humidity", "N/A")
                wind_kmph = current.get("windspeedKmph", "N/A")

                area_info = data.get("nearest_area", [{}])[0]
                resolved_area = area_info.get("areaName", [{}])[0].get("value", location.capitalize())
                country = area_info.get("country", [{}])[0].get("value", "")

                forecast_days = data.get("weather", [])
                forecast_summary = ""
                if len(forecast_days) > 1:
                    tomorrow = forecast_days[1]
                    hourly = tomorrow.get("hourly") or []
                    sample_hour = hourly[4] if len(hourly) > 4 else (hourly[0] if hourly else {})
                    t_desc = (sample_hour.get("weatherDesc") or [{}])[0].get("value", "Clear")
                    max_c = tomorrow.get("maxtempC", "")
                    min_c = tomorrow.get("mintempC", "")
                    forecast_summary = f" Tomorrow: {t_desc}, High {max_c}°C / Low {min_c}°C."

                weather_text = (
                    f"Current weather in {resolved_area}, {country}: {desc}, {temp_c}°C ({temp_f}°F). "
                    f"Humidity: {humidity}%, Wind: {wind_kmph} km/h.{forecast_summary}"
                )

                return {
                    "query": f"weather in {location}",
                    "status": "success",
                    "source": "Live Meteorological Service (wttr.in)",
                    "results": [
                        {
                            "title": f"Live Weather for {resolved_area}",
                            "snippet": weather_text,
                            "source": "wttr.in",
                            "temperature_c": temp_c,
                            "condition": desc,
                            "humidity": humidity,
                        }
                    ],
                    "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                }
        except Exception as exc:
            logger.warning("[WebSearchService] wttr.in weather fetch failed: %s", exc)
        return None

    async def _fetch_news(self, client: httpx.AsyncClient, query: str) -> Optional[Dict[str, Any]]:
        safe_query = urllib.parse.quote(query)
        url = f"https://news.google.com/rss/search?q={safe_query}&hl=en-IN&gl=IN&ceid=IN:en"
        try:
            resp = await client.get(url, timeout=3.5)
            if resp.status_code == 200:
                root = ET.fromstring(resp.text)
                items = root.findall(".//item")
                results: List[Dict[str, str]] = []
                sources: List[Dict[str, str]] = []

                for item in items[:4]:
                    raw_title = item.findtext("title") or ""
                    clean_title = html.unescape(raw_title)
                    pub_date = item.findtext("pubDate") or ""
                    parsed_ts = time_service.validate_and_format_external_timestamp(pub_date)
                    date_label = (
                        f"{parsed_ts['recency']} — {parsed_ts['formatted_local']}"
                        if parsed_ts.get("valid")
                        else (pub_date or "Unknown publication date")
                    )
                    link = (item.findtext("link") or "").strip()
                    source_elem = item.find("source")
                    source_name = source_elem.text if source_elem is not None else "Google News"

                    results.append({
                        "title": clean_title,
                        "snippet": f"Reported by {source_name} [{date_label}]: {clean_title}",
                        "source": source_name,
                        "published_raw": pub_date,
                        "published_local": parsed_ts.get("formatted_local", pub_date),
                        "recency": parsed_ts.get("recency", "Unknown"),
                        "url": link,
                    })
                    if link:
                        sources.append({"title": f"{source_name}: {clean_title}"[:90], "url": link})

                if results:
                    summary = "; ".join(r["snippet"] for r in results[:3])
                    return {
                        "query": query,
                        "status": "success",
                        "success": True,
                        "source": "Google News RSS",
                        "grounding_provider": "google_news_rss",
                        "answer": summary,
                        "results": results,
                        "sources": sources,
                        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                    }
        except Exception as exc:
            logger.warning("[WebSearchService] News fetch failed: %s", exc)
        return None

    async def _fetch_factual(self, client: httpx.AsyncClient, query: str) -> Optional[Dict[str, Any]]:
        safe_query = urllib.parse.quote(query)
        url = f"https://en.wikipedia.org/w/api.php?action=query&list=search&srsearch={safe_query}&format=json&utf8="
        try:
            resp = await client.get(
                url,
                headers={"User-Agent": "SiriBotAssistant/1.0 (contact@siribot.org)"},
                timeout=2.5,
            )
            if resp.status_code == 200:
                data = resp.json()
                search_matches = data.get("query", {}).get("search", [])
                results: List[Dict[str, str]] = []
                sources: List[Dict[str, str]] = []

                for match in search_matches[:3]:
                    title = match.get("title", "")
                    raw_snippet = match.get("snippet", "")
                    # Strip HTML tags from snippet
                    clean_snippet = re.sub(r"<[^>]+>", "", raw_snippet)
                    clean_snippet = html.unescape(clean_snippet).strip()
                    article_url = f"https://en.wikipedia.org/wiki/{urllib.parse.quote(title.replace(' ', '_'))}"

                    results.append({
                        "title": title,
                        "snippet": clean_snippet,
                        "source": "Wikipedia",
                        "url": article_url,
                    })
                    sources.append({"title": f"Wikipedia: {title}", "url": article_url})

                if results:
                    return {
                        "query": query,
                        "status": "success",
                        "success": True,
                        "source": "Wikipedia Encyclopedia",
                        "grounding_provider": "wikipedia",
                        "answer": results[0]["snippet"],
                        "results": results,
                        "sources": sources,
                        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                    }
        except Exception as exc:
            logger.warning("[WebSearchService] Factual search failed (TLS/network): %s", exc)
        return None

    async def _fetch_gemini_grounding(self, client: httpx.AsyncClient, query: str) -> Optional[Dict[str, Any]]:
        """Uses Gemini REST Google Search grounding (`google_search` tool) and extracts verified source URLs."""
        now_utc = datetime.datetime.now(datetime.timezone.utc)
        if self._gemini_cooldown_until is not None and now_utc < self._gemini_cooldown_until:
            return None

        url = "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent"
        headers = {
            "x-goog-api-key": settings.gemini_api_key,
            "Content-Type": "application/json",
        }
        ist_tz = datetime.timezone(datetime.timedelta(hours=5, minutes=30))
        today_str = now_utc.astimezone(ist_tz).strftime("%Y-%m-%d")
        payload = {
            "contents": [
                {
                    "parts": [
                        {
                            "text": (
                                f"Today's local date (IST) is {today_str}. "
                                f"Answer this query concisely using Google Search grounding and cite only verified facts: {query}"
                            )
                        }
                    ]
                }
            ],
            "tools": [{"google_search": {}}],
        }
        for attempt in range(2):
            try:
                resp = await client.post(url, headers=headers, json=payload, timeout=6.5)
                if resp.status_code in (429, 403):
                    retry_after_raw = resp.headers.get("Retry-After", "")
                    cooldown_secs = 60
                    if retry_after_raw.isdigit():
                        cooldown_secs = max(15, min(int(retry_after_raw), 300))
                    self._gemini_cooldown_until = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=cooldown_secs)
                    logger.warning(
                        "[WebSearchService] Gemini Google Search returned HTTP %d; activating %ds cooldown.",
                        resp.status_code,
                        cooldown_secs,
                    )
                    return None
                if resp.status_code >= 500 and attempt == 0:
                    continue
                if resp.status_code != 200:
                    logger.warning("[WebSearchService] Gemini Google Search returned HTTP %d; falling back.", resp.status_code)
                    return None

                data = resp.json()
                candidates = data.get("candidates", [])
                if not candidates:
                    return None

                cand = candidates[0]
                parts = cand.get("content", {}).get("parts", [])
                answer_text = " ".join(
                    p.get("text", "").strip() for p in parts if isinstance(p, dict) and p.get("text")
                ).strip()
                if not answer_text:
                    return None

                grounding_meta = cand.get("groundingMetadata", {})
                chunks = grounding_meta.get("groundingChunks", [])
                search_queries = grounding_meta.get("webSearchQueries", [])
                sources: List[Dict[str, str]] = []
                seen_urls = set()
                for chunk in chunks:
                    if not isinstance(chunk, dict):
                        continue
                    web = chunk.get("web")
                    if not isinstance(web, dict):
                        continue
                    uri = (web.get("uri") or "").strip()
                    title = (web.get("title") or "").strip()
                    if uri and uri not in seen_urls:
                        seen_urls.add(uri)
                        sources.append({"title": title or uri, "url": uri})

                # Never stamp ungrounded parametric answers as Google Search Grounding
                if not sources and not search_queries:
                    logger.warning("[WebSearchService] Gemini response lacked groundingMetadata; rejecting ungrounded answer.")
                    return None

                results: List[Dict[str, str]] = [
                    {
                        "title": sources[0]["title"] if sources else "Google Search Grounded Answer",
                        "snippet": answer_text,
                        "source": "Google Search Grounding (Gemini)",
                        "url": sources[0]["url"] if sources else "",
                    }
                ]
                return {
                    "query": query,
                    "status": "success",
                    "success": True,
                    "source": "Google Search Grounding (Gemini)",
                    "grounding_provider": "gemini_google_search",
                    "answer": answer_text,
                    "results": results,
                    "sources": sources,
                    "search_queries": search_queries,
                    "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                }
            except Exception as exc:
                if attempt == 0:
                    continue
                logger.warning("[WebSearchService] Gemini Google Search failed: %s", exc)
                return None
        return None

    def _log_search_diag(self, query: str, search_type: Optional[str], res: Dict[str, Any]) -> None:
        urls = [
            s.get("url", "")
            for s in (res.get("sources") or [])[:3]
            if isinstance(s, dict) and s.get("url")
        ]
        logger.info(
            "[WebSearchService][DIAG] query=%r search_type=%s provider=%s status=%s count=%d urls=%s",
            query,
            search_type or "auto",
            res.get("grounding_provider") or res.get("source"),
            res.get("status"),
            len(res.get("results") or []),
            urls,
        )

    def _is_rate_or_score_query(self, query: str) -> bool:
        lower = query.lower()
        terms = [
            "gold", "silver", "rate", "price", "stock", "nifty", "sensex",
            "cricket", "football", "score", "match", "winner", "result",
        ]
        return any(re.search(rf"\b{re.escape(term)}\b", lower) for term in terms)

    @staticmethod
    def _is_valid_http_url(url: str) -> bool:
        if not url or not url.strip():
            return False
        parsed = urllib.parse.urlparse(url.strip())
        return parsed.scheme in ("http", "https") and bool(parsed.netloc)

    def _results_look_relevant(self, query: str, results: List[Dict[str, Any]], is_news: bool = False) -> bool:
        """Validates entity/topic match, multi-term coverage, URL validity, and freshness."""
        stop = {
            "what", "where", "when", "who", "how", "why", "is", "are", "was", "were",
            "the", "in", "of", "for", "on", "at", "to", "a", "an", "and", "or", "by",
            "as", "be", "we", "me", "my", "no", "so", "up", "it", "do", "does", "did",
            "today", "todays", "latest", "current", "tell", "about", "explain", "define",
            "definition", "meaning", "overview", "profile", "history", "summary",
            "company", "firm", "location", "located", "address", "services", "details",
            "info", "information", "news", "headlines", "breaking", "update", "updates",
            "rate", "price", "match", "result", "results", "score", "scores",
        }
        keywords = [t.lower() for t in re.findall(r"[A-Za-z0-9]+", query) if len(t) >= 2 and t.lower() not in stop]
        valid_results = [
            r for r in results[:4]
            if isinstance(r, dict)
            and (str(r.get("title", "")).strip() or str(r.get("snippet", "")).strip())
            and (not str(r.get("url", "")).strip() or self._is_valid_http_url(str(r.get("url", ""))))
        ]
        if not valid_results:
            return False

        # Reject historical news items when freshness is expected
        if is_news:
            fresh_results = [
                r for r in valid_results
                if not str(r.get("recency", "")).startswith("Historical")
            ]
            if not fresh_results:
                return False
            valid_results = fresh_results

        if not keywords:
            return True

        combined = " ".join(
            f"{r.get('title', '')} {r.get('snippet', '')} {r.get('url', '')}".lower()
            for r in valid_results[:3]
        )
        tokens = set(re.findall(r"[a-z0-9]+", combined))
        matched_count = sum(1 for k in keywords if k in tokens)
        required_matches = min(2, len(keywords))
        return matched_count >= required_matches

    @staticmethod
    def _extract_ddg_destination_url(raw_href: str) -> str:
        """Extracts and validates the destination URL from DuckDuckGo /l/?uddg= redirect links."""
        href = html.unescape(raw_href).strip()
        if not href:
            return ""
        if href.startswith("//"):
            href = f"https:{href}"
        elif href.startswith("/l/?"):
            href = f"https://duckduckgo.com{href}"

        parsed = urllib.parse.urlparse(href)
        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            return ""

        host = (parsed.hostname or "").lower()
        if host.endswith("duckduckgo.com") and parsed.path.startswith("/l/"):
            qs = urllib.parse.parse_qs(parsed.query)
            uddg_list = qs.get("uddg")
            if not uddg_list:
                return ""
            candidate = urllib.parse.unquote(uddg_list[0]).strip()
            dest = urllib.parse.urlparse(candidate)
            if dest.scheme in ("http", "https") and dest.netloc:
                return candidate
            return ""

        return href

    async def _fetch_duckduckgo_lite(self, client: httpx.AsyncClient, query: str) -> Optional[Dict[str, Any]]:
        """Free live web search via DuckDuckGo Lite GET endpoint (no API key or quota)."""
        safe_query = urllib.parse.quote_plus(query)
        url = f"https://lite.duckduckgo.com/lite/?q={safe_query}"
        try:
            resp = await client.get(
                url,
                headers={
                    "User-Agent": "Lynx/2.8.9rel.1 libwww-FM/2.14 SSL-MM/1.4.1 OpenSSL/1.1.1d",
                },
                timeout=6.0,
            )
            if resp.status_code != 200:
                logger.warning("[WebSearchService] DuckDuckGo Lite returned HTTP %d.", resp.status_code)
                return None

            text = resp.text
            link_matches = list(
                re.finditer(
                    r"<a[^>]*href=['\"]([^'\"]+)['\"][^>]*class=['\"]result-link['\"][^>]*>(.*?)</a>",
                    text,
                    re.S,
                )
            )
            if not link_matches:
                link_matches = list(
                    re.finditer(
                        r"class=['\"]result-link['\"][^>]*href=['\"]([^'\"]+)['\"][^>]*>(.*?)</a>",
                        text,
                        re.S,
                    )
                )

            results: List[Dict[str, str]] = []
            sources: List[Dict[str, str]] = []
            for idx, m in enumerate(link_matches[:4]):
                raw_href = m.group(1)
                raw_title = m.group(2)
                block_start = m.end()
                block_end = link_matches[idx + 1].start() if idx + 1 < len(link_matches) else len(text)
                block = text[block_start:block_end]
                snip_match = re.search(r"<td[^>]*class=['\"]result-snippet['\"][^>]*>(.*?)</td>", block, re.S)
                title = html.unescape(re.sub(r"<[^>]+>", "", raw_title)).strip()
                snippet = (
                    html.unescape(re.sub(r"<[^>]+>", "", snip_match.group(1))).strip()
                    if snip_match is not None
                    else ""
                )
                href = self._extract_ddg_destination_url(raw_href)
                if not title and not snippet:
                    continue
                if href and not self._is_valid_http_url(href):
                    continue
                results.append({
                    "title": title or href,
                    "snippet": snippet or title,
                    "source": "DuckDuckGo Web Search",
                    "url": href,
                    "published_at": "",
                })
                if href and self._is_valid_http_url(href):
                    sources.append({"title": title[:90] or href, "url": href})

            if results:
                summary = " | ".join(
                    f"{r['title']}: {r['snippet']}" if r["snippet"] else r["title"]
                    for r in results[:3]
                )
                return {
                    "query": query,
                    "status": "success",
                    "success": True,
                    "source": "DuckDuckGo Web Search",
                    "grounding_provider": "duckduckgo_lite",
                    "answer": summary,
                    "results": results,
                    "sources": sources,
                    "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                }
        except Exception as exc:
            logger.warning("[WebSearchService] DuckDuckGo Lite fetch failed: %s", exc)
        return None

    async def _fetch_bing_rss(self, client: httpx.AsyncClient, query: str) -> Optional[Dict[str, Any]]:
        """Free live web search via Bing RSS search endpoint (no API key or quota)."""
        safe_query = urllib.parse.quote_plus(query)
        url = f"https://www.bing.com/search?q={safe_query}&format=rss"
        try:
            resp = await client.get(
                url,
                headers={"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"},
                timeout=5.0,
            )
            if resp.status_code != 200:
                logger.warning("[WebSearchService] Bing RSS returned HTTP %d.", resp.status_code)
                return None

            root = ET.fromstring(resp.text)
            items = root.findall(".//item")
            results: List[Dict[str, str]] = []
            sources: List[Dict[str, str]] = []
            for item in items[:4]:
                title = html.unescape((item.findtext("title") or "").strip())
                desc = html.unescape((item.findtext("description") or "").strip())
                link = (item.findtext("link") or "").strip()
                if not title and not desc:
                    continue
                results.append({
                    "title": title or link,
                    "snippet": desc or title,
                    "source": "Bing Web Search",
                    "url": link,
                })
                if link.startswith("http"):
                    sources.append({"title": title[:90] or link, "url": link})

            if results:
                summary = " | ".join(
                    f"{r['title']}: {r['snippet']}" if r["snippet"] else r["title"]
                    for r in results[:3]
                )
                return {
                    "query": query,
                    "status": "success",
                    "success": True,
                    "source": "Bing Web Search",
                    "grounding_provider": "bing_rss",
                    "answer": summary,
                    "results": results,
                    "sources": sources,
                    "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                }
        except Exception as exc:
            logger.warning("[WebSearchService] Bing RSS fetch failed: %s", exc)
        return None


web_search_service = WebSearchService()
