from typing import Any, Dict, List, Literal, Optional
from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from pydantic import BaseModel, Field

from ..auth import AuthenticatedUser, get_current_user, live_rate_limiter, tenant_memory_store
from ..config import settings
from ..services.gemini_live_token_service import live_token_service
from ..services.time_service import time_service

router = APIRouter(prefix="/api/v1/live", tags=["Gemini Live"])


class LiveTokenResponse(BaseModel):
    token: str = Field(..., description="Short-lived ephemeral token for Gemini Live WebSocket.")
    expires_at: str = Field(..., description="UTC ISO-8601 expiration timestamp.")
    new_session_expires_at: Optional[str] = Field(
        default=None,
        description="UTC ISO-8601 time after which this token can no longer START a new Live session.",
    )
    websocket_url: str = Field(..., description="Gemini Live BidiGenerateContentConstrained WebSocket URL.")
    model: str = Field(..., description="Target Gemini Live model identifier.")
    input_sample_rate: int = Field(default=16000)
    output_sample_rate: int = Field(default=24000)


class LiveStatusResponse(BaseModel):
    provider: str = "Google Gemini Live API"
    configured: bool
    model: str
    input_sample_rate: int = 16000
    output_sample_rate: int = 24000


@router.get("/status", response_model=LiveStatusResponse)
async def get_live_status():
    """Returns Gemini Live backend configuration readiness."""
    return LiveStatusResponse(
        configured=settings.is_gemini_configured(),
        model=settings.gemini_live_model,
    )


@router.post("/token", response_model=LiveTokenResponse, status_code=status.HTTP_201_CREATED)
async def create_live_token(
    request: Request,
    uses: int = Query(default=3, ge=1, le=5, description="Allowed session starts (1-5)."),
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Mints a short-lived ephemeral token for direct Flutter-to-Gemini Live WebSocket connection."""
    client_host = request.client.host if request.client else "unknown"
    live_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    return await live_token_service.create_ephemeral_token(
        uses=uses,
        user_id=current_user.user_id,
    )


class DateTimeToolRequest(BaseModel):
    expression: str = Field(..., max_length=200, description="Date/time expression to resolve.")
    operation: Literal["resolve", "days_between", "convert_timezone"] = Field(
        default="resolve",
        description="resolve, days_between, or convert_timezone.",
    )
    target_timezone: Optional[str] = Field(default=None, max_length=64)
    current_device_time: Optional[str] = Field(default=None, max_length=64)


@router.post("/tools/datetime")
async def resolve_datetime_tool(
    request: Request,
    payload: DateTimeToolRequest,
    current_user: AuthenticatedUser = Depends(get_current_user),
) -> Dict[str, Any]:
    """Deterministically resolves relative date/time expressions for Gemini Live tool calls."""
    client_host = request.client.host if request.client else "unknown"
    live_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    return time_service.resolve_datetime(
        expression=payload.expression,
        operation=payload.operation,
        target_timezone=payload.target_timezone,
        current_device_time=payload.current_device_time,
    )


class MemorySyncRequest(BaseModel):
    memories: List[str] = Field(default_factory=list, max_length=100, description="Sanitized user memory facts.")


@router.get("/memory")
async def get_user_memories(
    request: Request,
    current_user: AuthenticatedUser = Depends(get_current_user),
) -> Dict[str, Any]:
    """Returns tenant-isolated persistent memories for the authenticated user."""
    client_host = request.client.host if request.client else "unknown"
    live_rate_limiter.check(f"{current_user.user_id}:{client_host}")
    return {
        "user_id": current_user.user_id,
        "memories": tenant_memory_store.get_memory(current_user.user_id),
    }


@router.post("/memory")
async def sync_user_memories(
    request: Request,
    payload: MemorySyncRequest,
    current_user: AuthenticatedUser = Depends(get_current_user),
) -> Dict[str, Any]:
    """Synchronizes sanitized user memories into the tenant-isolated store."""
    client_host = request.client.host if request.client else "unknown"
    live_rate_limiter.check(f"{current_user.user_id}:{client_host}")

    rejected = 0
    valid_items = []
    for item in payload.memories:
        cleaned = item.strip()
        if not cleaned:
            continue
        if tenant_memory_store.is_sensitive_secret(cleaned):
            rejected += 1
        else:
            valid_items.append(cleaned)
    if rejected > 0 and not valid_items:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Memory entries cannot contain credentials, tokens, or secrets.",
        )

    tenant_memory_store.clear_memory(current_user.user_id)
    for cleaned in valid_items:
        tenant_memory_store.add_memory(current_user.user_id, cleaned)
    return {
        "user_id": current_user.user_id,
        "memories": tenant_memory_store.get_memory(current_user.user_id),
        "rejected_secrets": rejected,
    }
