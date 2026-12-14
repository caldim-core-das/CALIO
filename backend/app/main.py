import logging
import ssl
from contextlib import asynccontextmanager
import httpx
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .config import settings
from .routers import admin, asr, auth, live, reasoning
from .services.assemblyai_token_service import token_service
from .services.gemini_live_token_service import live_token_service
from .services.groq_service import groq_service
from .services.web_search_service import web_search_service

# Configure structured logging without sensitive credentials
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)

logger = logging.getLogger("siribot.main")


@asynccontextmanager
async def lifespan(app: FastAPI):
    settings.validate_startup_security()
    try:
        import certifi
        ssl_context = ssl.create_default_context(cafile=certifi.where())
    except ImportError:
        ssl_context = ssl.create_default_context()
    shared_client = httpx.AsyncClient(
        timeout=15.0,
        verify=ssl_context,
        follow_redirects=True,
        limits=httpx.Limits(max_connections=100, max_keepalive_connections=20),
    )
    token_service._client = shared_client
    live_token_service._client = shared_client
    groq_service._client = shared_client
    web_search_service._client = shared_client
    try:
        yield
    finally:
        token_service._client = None
        live_token_service._client = None
        groq_service._client = None
        web_search_service._client = None
        await shared_client.aclose()


app = FastAPI(
    title="SiriBot Online — ASR Intelligence Backend",
    description="Backend microservice for managing secure AssemblyAI streaming tokens and ASR configurations.",
    version="1.0.0",
    lifespan=lifespan,
)

# Enable CORS with explicit configurable origins (never wildcard with credentials)
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins_list,
    allow_credentials=True,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type", "X-CSRF-Token", "X-Request-ID"],
)

app.include_router(auth.router)
app.include_router(admin.router)
app.include_router(asr.router)
app.include_router(live.router)
app.include_router(reasoning.router)


@app.get("/")
async def root():
    return {
        "app": "SiriBot Online Backend",
        "primary_voice_provider": "Google Gemini Live API",
        "gemini_live_model": settings.gemini_live_model,
        "asr_provider": "AssemblyAI v3 Streaming (Fallback)",
        "llm_provider": "Groq Cloud LLM (Fallback)",
        "llm_model": settings.groq_model,
        "status": "healthy",
    }


@app.get("/health")
async def health():
    return {
        "status": "ok",
        "api_key_configured": settings.is_api_key_configured(),
        "asr_configured": settings.is_api_key_configured(),
        "groq_configured": settings.is_groq_configured(),
    }


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("app.main:app", host=settings.HOST, port=settings.PORT, reload=True)
