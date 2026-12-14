import copy
import datetime
import logging
import ssl
import time
import uuid
from typing import Any, Dict, Optional

import httpx
from fastapi import HTTPException, status

from ..config import settings
from ..models.tool_schemas import get_gemini_function_declarations
from .analytics_store import analytics_store
from .live_prompt import LIVE_SYSTEM_INSTRUCTION

logger = logging.getLogger("siribot.live")


class GeminiLiveTokenService:
    """Service for minting short-lived Gemini Live API ephemeral tokens.

    Strict Security Rules:
    - Never expose GEMINI_API_KEY in logs, exceptions, or API responses.
    - Lock ephemeral tokens to the configured GEMINI_LIVE_MODEL and AUDIO modality.
    """

    def __init__(self, http_client: Optional[httpx.AsyncClient] = None):
        self._client = http_client

    async def _get_client(self) -> httpx.AsyncClient:
        if self._client is not None:
            return self._client
        ssl_context = ssl.create_default_context()
        return httpx.AsyncClient(timeout=10.0, verify=ssl_context)

    @staticmethod
    def _apply_accent_tuning(cfg: Dict[str, Any]) -> None:
        """Adds Indian-accent recognition hints and turn-taking tuning (all optional)."""
        transcription: Dict[str, Any] = {}
        languages = settings.gemini_transcription_languages
        if languages:
            transcription["language_codes"] = languages
        vocabulary = settings.gemini_custom_vocabulary
        if vocabulary:
            transcription["custom_vocabulary"] = vocabulary
        if transcription:
            cfg["input_audio_transcription"] = transcription

        if settings.GEMINI_TUNE_VAD:
            cfg["realtime_input_config"] = {
                "automatic_activity_detection": {
                    "start_of_speech_sensitivity": "START_SENSITIVITY_LOW",
                    "end_of_speech_sensitivity": "END_SENSITIVITY_LOW",
                    "prefix_padding_ms": settings.GEMINI_VAD_PREFIX_PADDING_MS,
                    "silence_duration_ms": settings.GEMINI_VAD_SILENCE_MS,
                }
            }

    async def create_ephemeral_token(
        self,
        uses: int = 3,
        user_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Requests a short-lived ephemeral token from Gemini v1beta auth_tokens."""
        if not settings.is_gemini_configured():
            logger.error("[GeminiLiveTokenService] GEMINI_API_KEY is not configured.")
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail="Gemini API key is not configured on the backend server.",
            )

        now_utc = datetime.datetime.now(datetime.timezone.utc)
        new_session_expire_time = (now_utc + datetime.timedelta(minutes=5)).isoformat().replace("+00:00", "Z")
        expire_time = (now_utc + datetime.timedelta(minutes=30)).isoformat().replace("+00:00", "Z")

        model_name = settings.gemini_live_model
        full_model = model_name if model_name.startswith("models/") else f"models/{model_name}"

        setup: Dict[str, Any] = {
            "model": full_model,
            "generation_config": {
                "response_modalities": ["AUDIO"],
                "speech_config": {
                    "voice_config": {
                        "prebuilt_voice_config": {
                            "voice_name": "Leda"
                        }
                    }
                },
            },
            # Locked tokens keep configuration server-side, so the system prompt must live here.
            "system_instruction": {"parts": [{"text": LIVE_SYSTEM_INSTRUCTION}]},
            "input_audio_transcription": {},
            "output_audio_transcription": {},
            "session_resumption": {},
            "tools": [
                {
                    "function_declarations": get_gemini_function_declarations(),
                }
            ],
        }

        def build_payload(include_tuning: bool) -> Dict[str, Any]:
            cfg = copy.deepcopy(setup)
            if include_tuning:
                self._apply_accent_tuning(cfg)
            return {
                "uses": max(1, min(uses, 5)),
                "expire_time": expire_time,
                "new_session_expire_time": new_session_expire_time,
                "bidi_generate_content_setup": cfg,
            }

        payload = build_payload(include_tuning=True)

        headers = {
            "x-goog-api-key": settings.gemini_api_key,
            "Content-Type": "application/json",
        }

        should_close_client = self._client is None
        client = await self._get_client()
        started_mono = time.monotonic()
        retry_count = 0

        try:
            response = await client.post(
                settings.GEMINI_AUTH_TOKENS_URL,
                headers=headers,
                json=payload,
                timeout=10.0,
            )
            if response.status_code == 400:
                retry_count = 1
                # An optional tuning field may be unsupported by this model/API version.
                # Retry once with only the core setup (system prompt + tools) so voice still works.
                logger.warning(
                    "[GeminiLiveTokenService] HTTP 400 with accent/VAD tuning; retrying with core setup only. Detail: %s",
                    response.text[:300],
                )
                response = await client.post(
                    settings.GEMINI_AUTH_TOKENS_URL,
                    headers=headers,
                    json=build_payload(include_tuning=False),
                    timeout=10.0,
                )

            duration_ms = int((time.monotonic() - started_mono) * 1000)

            if response.status_code in (200, 201):
                data = response.json()
                token_value = data.get("name") or data.get("token")
                if not token_value:
                    analytics_store.record_api_usage(
                        provider="gemini_live",
                        model=full_model,
                        user_id=user_id,
                        request_category="live_token",
                        duration_ms=duration_ms,
                        success=False,
                        http_status=response.status_code,
                        retry_count=retry_count,
                        error_category="missing_token",
                    )
                    logger.error("[GeminiLiveTokenService] Upstream response missing ephemeral token name.")
                    raise HTTPException(
                        status_code=status.HTTP_502_BAD_GATEWAY,
                        detail="Upstream Gemini auth_tokens response missing token.",
                    )
                analytics_store.record_api_usage(
                    provider="gemini_live",
                    model=full_model,
                    user_id=user_id,
                    request_category="live_token",
                    duration_ms=duration_ms,
                    success=True,
                    http_status=response.status_code,
                    retry_count=retry_count,
                )
                analytics_store.record_voice_session(
                    session_id=f"live_{uuid.uuid4().hex[:12]}",
                    provider="gemini_live",
                    model=full_model,
                    user_id=user_id,
                    connected_ok=True,
                    tts_used=True,
                )
                return {
                    "token": token_value,
                    "expires_at": expire_time,
                    # A token can only START a new session until this time (shorter than expires_at).
                    "new_session_expires_at": new_session_expire_time,
                    "websocket_url": settings.GEMINI_LIVE_WS_URL,
                    "model": full_model,
                    "input_sample_rate": 16000,
                    "output_sample_rate": 24000,
                }

            analytics_store.record_api_usage(
                provider="gemini_live",
                model=full_model,
                user_id=user_id,
                request_category="live_token",
                duration_ms=duration_ms,
                success=False,
                http_status=response.status_code,
                is_429=(response.status_code == 429),
                is_403=(response.status_code == 403),
                retry_count=retry_count,
                error_category="rate_limit" if response.status_code in (402, 429) else "http_error",
            )
            analytics_store.record_voice_session(
                session_id=f"live_{uuid.uuid4().hex[:12]}",
                provider="gemini_live",
                model=full_model,
                user_id=user_id,
                connected_ok=False,
                error_category=f"http_{response.status_code}",
            )

            if response.status_code == 401 or response.status_code == 403:
                logger.error("[GeminiLiveTokenService] Upstream Gemini returned HTTP %d.", response.status_code)
                raise HTTPException(
                    status_code=status.HTTP_502_BAD_GATEWAY,
                    detail="Invalid Gemini API credentials configured upstream.",
                )

            if response.status_code in (402, 429):
                logger.warning("[GeminiLiveTokenService] Gemini quota/rate limit (HTTP %d).", response.status_code)
                raise HTTPException(
                    status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                    detail="Gemini Live API quota or rate limit exceeded.",
                )

            logger.error("[GeminiLiveTokenService] Upstream error HTTP %d", response.status_code)
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail=f"Upstream Gemini auth_tokens error (HTTP {response.status_code}).",
            )
        except httpx.TimeoutException:
            analytics_store.record_api_usage(
                provider="gemini_live",
                model=full_model,
                user_id=user_id,
                request_category="live_token",
                duration_ms=int((time.monotonic() - started_mono) * 1000),
                success=False,
                is_timeout=True,
                retry_count=retry_count,
                error_category="timeout",
            )
            logger.error("[GeminiLiveTokenService] Request to Gemini auth_tokens timed out.")
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail="Gemini ephemeral token request timed out.",
            )
        except httpx.RequestError as exc:
            analytics_store.record_api_usage(
                provider="gemini_live",
                model=full_model,
                user_id=user_id,
                request_category="live_token",
                duration_ms=int((time.monotonic() - started_mono) * 1000),
                success=False,
                retry_count=retry_count,
                error_category=type(exc).__name__,
            )
            logger.error("[GeminiLiveTokenService] Network error: %s", type(exc).__name__)
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Unable to reach Gemini auth service: {type(exc).__name__}",
            )
        finally:
            if should_close_client:
                await client.aclose()


live_token_service = GeminiLiveTokenService()
