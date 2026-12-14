from typing import Optional
from fastapi import APIRouter, Depends, Query, Request, status
from pydantic import BaseModel, Field

from ..auth import AuthenticatedUser, asr_rate_limiter, get_current_user
from ..config import settings
from ..services.assemblyai_token_service import token_service

router = APIRouter(prefix="/api/v1/asr", tags=["ASR Streaming"])


class TokenResponse(BaseModel):
    token: str = Field(..., description="Short-lived temporary token for WebSocket authentication.")
    expires_in: int = Field(..., description="Lifetime of the temporary token in seconds.")
    websocket_url: str = Field(..., description="AssemblyAI WebSocket streaming endpoint URL.")
    sample_rate: int = Field(default=16000, description="Expected PCM audio sample rate in Hz.")
    speech_model: str = Field(default="universal-3-6-pro", description="Real-time speech model name.")


class AsrStatusResponse(BaseModel):
    provider: str = "AssemblyAI Real-Time Streaming (v3)"
    configured: bool
    sample_rate: int = 16000
    channels: int = 1
    format: str = "pcm_s16le"
    model: str = "universal-3-6-pro"


@router.get("/status", response_model=AsrStatusResponse)
async def get_asr_status():
    """Returns the backend ASR configuration and service readiness status."""
    return AsrStatusResponse(configured=settings.is_api_key_configured())


@router.post("/token", response_model=TokenResponse, status_code=status.HTTP_201_CREATED)
async def create_token_post(
    request: Request,
    expires_in_seconds: Optional[int] = Query(
        default=None,
        description="Desired token validity in seconds (10-600, default: 60).",
        ge=10,
        le=600,
    ),
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Generates a temporary session token for Flutter client to connect directly to AssemblyAI WebSocket."""
    client_host = request.client.host if request.client else "unknown"
    asr_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    return await token_service.create_temporary_token(
        expires_in_seconds=expires_in_seconds,
        user_id=current_user.user_id,
    )


@router.get("/token", response_model=TokenResponse)
async def create_token_get(
    request: Request,
    expires_in_seconds: Optional[int] = Query(
        default=None,
        description="Desired token validity in seconds (10-600, default: 60).",
        ge=10,
        le=600,
    ),
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """GET variant for generating a temporary streaming session token."""
    client_host = request.client.host if request.client else "unknown"
    asr_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    return await token_service.create_temporary_token(
        expires_in_seconds=expires_in_seconds,
        user_id=current_user.user_id,
    )
