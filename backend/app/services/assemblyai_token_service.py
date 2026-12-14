# pyrefly: ignore-errors
import logging
import ssl
import time
import uuid
from typing import Dict, Any, Optional
import httpx  # type: ignore
from fastapi import HTTPException, status  # type: ignore


from ..config import settings
from .analytics_store import analytics_store

logger = logging.getLogger("siribot.asr")


class AssemblyAiTokenService:
    """Service for securely generating short-lived AssemblyAI streaming tokens.

    Strict Cost Policy:
    - Only runs with valid free-tier credits.
    - Fails immediately on quota exhaustion (HTTP 402/429) without fallback.
    - Never logs or exposes the underlying API key or temporary tokens.
    """

    def __init__(self, http_client: Optional[httpx.AsyncClient] = None):
        self._client = http_client

    async def _get_client(self) -> httpx.AsyncClient:
        if self._client is not None:
            return self._client

        ssl_context = ssl.create_default_context()
        ssl_context.minimum_version = ssl.TLSVersion.TLSv1_2
        ssl_context.maximum_version = ssl.TLSVersion.TLSv1_2

        return httpx.AsyncClient(
            timeout=10.0,
            verify=ssl_context,
        )

    async def create_temporary_token(
        self, expires_in_seconds: Optional[int] = None, user_id: Optional[str] = None
    ) -> Dict[str, Any]:
        """Requests a temporary WebSocket streaming token from AssemblyAI v3."""
        if not settings.is_api_key_configured():
            logger.error("[ASR Token] AssemblyAI API key is missing or placeholder in backend environment.")
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail="AssemblyAI API key is not configured on the backend server. Please set ASSEMBLYAI_API_KEY in .env.",
            )

        duration = expires_in_seconds or settings.TOKEN_EXPIRES_IN_SECONDS
        # Constrain duration to valid range (10 to 600 seconds)
        duration = max(10, min(duration, 600))

        url = f"{settings.ASSEMBLYAI_TOKEN_URL}?expires_in_seconds={duration}"
        # AssemblyAI token endpoint requires raw API key in Authorization header (no Bearer prefix)
        headers = {
            "Authorization": settings.assemblyai_api_key,
        }

        should_close_client = self._client is None
        client = await self._get_client()
        started_mono = time.monotonic()

        try:
            logger.info("[ASR Token] Requesting temporary token from AssemblyAI v3 (expires_in=%ds)", duration)
            response = await client.get(url, headers=headers)
            duration_ms = int((time.monotonic() - started_mono) * 1000)

            if response.status_code == 200:
                data = response.json()
                token = data.get("token")
                if not token:
                    analytics_store.record_api_usage(
                        provider="assemblyai",
                        model="universal-3-6-pro",
                        user_id=user_id,
                        request_category="asr_token",
                        duration_ms=duration_ms,
                        success=False,
                        http_status=200,
                        error_category="missing_token",
                    )
                    logger.error("[ASR Token] AssemblyAI response missing 'token' attribute.")
                    raise HTTPException(
                        status_code=status.HTTP_502_BAD_GATEWAY,
                        detail="Upstream response from AssemblyAI did not contain a valid session token.",
                    )

                analytics_store.record_api_usage(
                    provider="assemblyai",
                    model="universal-3-6-pro",
                    user_id=user_id,
                    request_category="asr_token",
                    duration_ms=duration_ms,
                    success=True,
                    http_status=200,
                    audio_seconds=float(duration),
                )
                analytics_store.record_voice_session(
                    session_id=f"asr_{uuid.uuid4().hex[:12]}",
                    provider="assemblyai",
                    model="universal-3-6-pro",
                    user_id=user_id,
                    connected_ok=True,
                    asr_used=True,
                )
                logger.info("[ASR Token] Successfully obtained temporary token (length: %d chars)", len(token))
                return {
                    "token": token,
                    "expires_in": duration,
                    "websocket_url": settings.ASSEMBLYAI_WEBSOCKET_URL,
                    "sample_rate": 16000,
                    "speech_model": "universal-3-6-pro",
                }

            analytics_store.record_api_usage(
                provider="assemblyai",
                model="universal-3-6-pro",
                user_id=user_id,
                request_category="asr_token",
                duration_ms=duration_ms,
                success=False,
                http_status=response.status_code,
                is_429=(response.status_code == 429),
                is_403=(response.status_code == 403),
                error_category="rate_limit" if response.status_code in (402, 429) else "http_error",
            )

            if response.status_code == 401:
                logger.error("[ASR Token] Upstream returned 401 Unauthorized.")
                raise HTTPException(
                    status_code=status.HTTP_401_UNAUTHORIZED,
                    detail="Invalid AssemblyAI credentials provided to upstream service.",
                )

            elif response.status_code in (402, 429):
                # Quota or rate limit exceeded
                logger.warning(
                    "[ASR Token] Quota or rate limit reached (HTTP %d). Free credits may be exhausted.",
                    response.status_code,
                )
                raise HTTPException(
                    status_code=status.HTTP_402_PAYMENT_REQUIRED
                    if response.status_code == 402
                    else status.HTTP_429_TOO_MANY_REQUESTS,
                    detail="AssemblyAI streaming quota or rate limit exceeded. Strictly no paid fallback.",
                )

            else:
                logger.error("[ASR Token] Upstream error HTTP %d: %s", response.status_code, response.text[:200])
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail=f"AssemblyAI token endpoint error (HTTP {response.status_code}).",
                )

        except httpx.RequestError as exc:
            logger.error("[ASR Token] Network error connecting to AssemblyAI token endpoint: %s", type(exc).__name__)
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Unable to reach AssemblyAI token service: {type(exc).__name__}",
            )
        finally:
            if should_close_client:
                await client.aclose()


token_service = AssemblyAiTokenService()
