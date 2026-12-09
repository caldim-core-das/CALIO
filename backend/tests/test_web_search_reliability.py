import asyncio
import httpx

from app.services.web_search_service import WebSearchService


def _ddg_html(title: str, url: str, snippet: str) -> str:
    return (
        "<html><body><table>"
        f"<tr><td><a class='result-link' href='{url}'>{title}</a></td></tr>"
        f"<tr><td class='result-snippet'>{snippet}</td></tr>"
        "</table></body></html>"
    )


def _rss_xml(items: list[tuple[str, str, str]]) -> str:
    body = "".join(
        f"<item><title>{t}</title><description>{d}</description><link>{u}</link></item>"
        for t, d, u in items
    )
    return f"<?xml version='1.0' encoding='UTF-8'?><rss><channel>{body}</channel></rss>"


def test_caldim_company_overview_uses_ddg_get_and_returns_urls():
    def handler(request: httpx.Request) -> httpx.Response:
        if "lite.duckduckgo.com" in str(request.url):
            assert request.method == "GET"
            return httpx.Response(
                200,
                text=_ddg_html(
                    "Caldim Engineering Services",
                    "https://caldimengg.com/",
                    "Caldim is a structural steel detailing company in Chennai, India.",
                ),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Caldim company overview")
        assert res["status"] == "success"
        assert res["grounding_provider"] == "duckduckgo_lite"
        assert res["results"][0]["url"] == "https://caldimengg.com/"
        assert res["sources"][0]["url"] == "https://caldimengg.com/"

    asyncio.run(_run())


def test_what_is_jwt_factual_concept_returns_relevant_results():
    def handler(request: httpx.Request) -> httpx.Response:
        if "lite.duckduckgo.com" in str(request.url):
            return httpx.Response(
                200,
                text=_ddg_html(
                    "JSON Web Tokens - jwt.io",
                    "https://jwt.io/introduction",
                    "JSON Web Token (JWT) is an open standard (RFC 7519) for securely transmitting information.",
                ),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("What is JWT?")
        assert res["status"] == "success"
        assert "jwt" in res["answer"].lower()
        assert res["sources"][0]["url"] == "https://jwt.io/introduction"

    asyncio.run(_run())


def test_todays_gold_rate_in_chennai_uses_bing_rss():
    def handler(request: httpx.Request) -> httpx.Response:
        if "bing.com/search" in str(request.url):
            return httpx.Response(
                200,
                text=_rss_xml([
                    (
                        "Today's Gold Rate in Chennai",
                        "Today's 22K gold rate in Chennai is ₹11,900 per gram and 24K gold is ₹12,990.",
                        "https://www.goodreturns.in/gold-rates/chennai.html",
                    )
                ]),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Today's gold rate in Chennai")
        assert res["status"] == "success"
        assert res["grounding_provider"] == "bing_rss"
        assert "11,900" in res["answer"]

    asyncio.run(_run())


def test_latest_ai_news_preserves_google_news_rss():
    def handler(request: httpx.Request) -> httpx.Response:
        if "news.google.com/rss" in str(request.url):
            return httpx.Response(
                200,
                text=_rss_xml([
                    (
                        "New AI Security Standard Announced",
                        "Tech firms adopt new AI safety checks.",
                        "https://news.google.com/rss/articles/example-ai",
                    )
                ]),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Latest AI news", search_type="news")
        assert res["status"] == "success"
        assert res["grounding_provider"] == "google_news_rss"
        assert len(res["results"]) == 1

    asyncio.run(_run())


def test_irrelevant_rss_results_are_rejected_for_company_and_concept_queries():
    def handler(request: httpx.Request) -> httpx.Response:
        if "lite.duckduckgo.com" in str(request.url):
            return httpx.Response(202, text="Bot check")
        if "bing.com/search" in str(request.url):
            return httpx.Response(
                200,
                text=_rss_xml([("Unrelated Careers Page", "Join our team today.", "https://example.com/careers")]),
            )
        if "en.wikipedia.org" in str(request.url):
            return httpx.Response(200, json={"query": {"search": []}})
        if "news.google.com/rss" in str(request.url):
            return httpx.Response(
                200,
                text=_rss_xml([
                    ("Random Market Headline", "Stock market opens higher.", "https://news.google.com/rss/articles/1"),
                    ("City Traffic Update", "Heavy rain slows commute.", "https://news.google.com/rss/articles/2"),
                ]),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            caldin_res = await svc.search("Caldin company")
            jwl_res = await svc.search("what is JWL")
        assert caldin_res["status"] == "empty"
        assert caldin_res["success"] is False
        assert caldin_res["results"] == []
        assert jwl_res["status"] == "empty"
        assert jwl_res["success"] is False
        assert jwl_res["results"] == []

    asyncio.run(_run())


def test_empty_provider_results_and_429_202_timeout_handling(monkeypatch):
    monkeypatch.setattr("app.services.web_search_service.settings._GEMINI_API_KEY", "test-key")

    def handler(request: httpx.Request) -> httpx.Response:
        url = str(request.url)
        if "generativelanguage.googleapis.com" in url:
            return httpx.Response(429, json={"error": {"code": 429}})
        if "lite.duckduckgo.com" in url:
            return httpx.Response(202, text="Accepted")
        if "bing.com/search" in url:
            raise httpx.ReadTimeout("Simulated Bing timeout")
        if "en.wikipedia.org" in url:
            return httpx.Response(200, json={"query": {"search": []}})
        if "news.google.com/rss" in url:
            return httpx.Response(200, text=_rss_xml([]))
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=True)
            res = await svc.search("Unknown niche entity")
        assert res["status"] == "empty"
        assert res["success"] is False
        assert res["results"] == []
        assert svc._gemini_cooldown_until is not None

    asyncio.run(_run())


def test_short_keyword_ai_does_not_match_inside_unrelated_words():
    def handler(request: httpx.Request) -> httpx.Response:
        if "news.google.com/rss" in str(request.url):
            return httpx.Response(
                200,
                text=_rss_xml([
                    (
                        "Experts Said Details Remain Unclear",
                        "Officials wait for train schedule updates.",
                        "https://news.google.com/rss/articles/unrelated-said-wait",
                    )
                ]),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Latest AI news", search_type="news")
        assert res["status"] == "empty"
        assert res["success"] is False
        assert res["results"] == []

    asyncio.run(_run())


def test_ddg_redirect_url_extraction_and_unsafe_scheme_rejection():
    def handler(request: httpx.Request) -> httpx.Response:
        if "lite.duckduckgo.com" in str(request.url):
            return httpx.Response(
                200,
                text=(
                    "<html><body><table>"
                    "<tr><td><a class='result-link' href='//duckduckgo.com/l/?uddg=https%3A%2F%2Fcaldimengineering.com%2Fabout&rut=abc'>Caldim Engineering</a></td></tr>"
                    "<tr><td class='result-snippet'>Caldim steel detailing company in Chennai.</td></tr>"
                    "<tr><td><a class='result-link' href='https://duckduckgo.com/l/?uddg=javascript%3Aalert(1)'>Unsafe Caldim</a></td></tr>"
                    "<tr><td class='result-snippet'>Caldim unsafe test link.</td></tr>"
                    "</table></body></html>"
                ),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Caldim company overview")
        assert res["status"] == "success"
        assert res["results"][0]["url"] == "https://caldimengineering.com/about"
        assert res["sources"] == [{"title": "Caldim Engineering", "url": "https://caldimengineering.com/about"}]
        assert res["results"][1]["url"] == ""

    asyncio.run(_run())


def test_deterministic_search_intent_classifier_live_vs_static_and_tamil():
    svc = WebSearchService(use_gemini_grounding=False)

    # Live queries must trigger search
    assert svc.classify_search_intent("What is today's gold rate in Chennai?")["requires_search"] is True
    news_dec = svc.classify_search_intent("Tell me the latest AI news")
    assert news_dec["requires_search"] is True
    assert news_dec["search_type"] == "news"
    assert svc.classify_search_intent("Caldim company information")["requires_search"] is True
    assert svc.classify_search_intent("Latest cricket match score")["requires_search"] is True

    # Tamil & Tanglish live queries
    assert svc.classify_search_intent("இன்றைய தங்க விலை என்ன")["requires_search"] is True
    assert svc.classify_search_intent("Today gold rate enna Chennai la")["requires_search"] is True
    assert svc.classify_search_intent("Caldim company pathi sollu")["requires_search"] is True

    # Timeless educational queries must NOT trigger search
    assert svc.classify_search_intent("Explain JWT")["requires_search"] is False
    assert svc.classify_search_intent("What is React?")["requires_search"] is False
    assert svc.classify_search_intent("Explain Node.js event loop")["requires_search"] is False
    assert svc.classify_search_intent("What is a hash map?")["requires_search"] is False

    # Follow-up preserves original subject
    follow = svc.classify_search_intent(
        "What does that company do?",
        conversation_history=[{"role": "user", "content": "Tell me about Caldim"}],
    )
    assert follow["requires_search"] is True
    assert "caldim" in follow["resolved_query"].lower()


def test_ddg_missing_snippet_does_not_shift_subsequent_result_snippets():
    def handler(request: httpx.Request) -> httpx.Response:
        if "lite.duckduckgo.com" in str(request.url):
            return httpx.Response(
                200,
                text=(
                    "<html><body><table>"
                    "<tr><td><a class='result-link' href='https://caldim.example/one'>Caldim Page One</a></td></tr>"
                    "<tr><td><a class='result-link' href='https://caldim.example/two'>Caldim Page Two</a></td></tr>"
                    "<tr><td class='result-snippet'>Caldim snippet strictly belonging to page two.</td></tr>"
                    "</table></body></html>"
                ),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Caldim")
        assert res["status"] == "success"
        assert res["results"][0]["snippet"] == "Caldim Page One"
        assert res["results"][1]["snippet"] == "Caldim snippet strictly belonging to page two."

    asyncio.run(_run())


def test_single_short_word_in_multi_term_bing_result_is_rejected():
    def handler(request: httpx.Request) -> httpx.Response:
        if "bing.com/search" in str(request.url):
            return httpx.Response(
                200,
                text=_rss_xml([
                    (
                        "Gold Jewellery Design Ideas",
                        "Explore antique gold necklace collections.",
                        "https://example.com/gold-designs",
                    )
                ]),
            )
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Today's gold rate in Chennai")
        assert res["status"] == "empty"
        assert res["success"] is False

    asyncio.run(_run())


def test_ddg_202_falls_back_and_invalid_urls_are_rejected():
    def handler(request: httpx.Request) -> httpx.Response:
        if "bing.com/search" in str(request.url):
            return httpx.Response(
                200,
                text=_rss_xml([
                    ("Caldim Info", "Caldim engineering firm.", "javascript:alert(1)"),
                ]),
            )
        if "lite.duckduckgo.com" in str(request.url):
            return httpx.Response(202, text="Bot challenge")
        return httpx.Response(404)

    async def _run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            svc = WebSearchService(http_client=client, use_gemini_grounding=False)
            res = await svc.search("Caldim")
        assert res["status"] == "empty"
        assert res["success"] is False
        assert res["results"] == []
        assert "Could not verify current information" in res["message"]

    asyncio.run(_run())
