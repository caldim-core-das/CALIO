import logging
import uuid
from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel

from ..auth import (
    AuthenticatedUser,
    create_device_jwt,
    device_auth_rate_limiter,
    get_current_user,
)

logger = logging.getLogger("siribot.auth.router")

DEVICE_TOKEN_TTL_SECONDS = 30 * 24 * 3600

router = APIRouter(
    prefix="/api/v1/auth",
    tags=["Auth"],
)


class DeviceTokenResponse(BaseModel):
    device_id: str
    access_token: str
    token_type: str = "bearer"
    expires_in: int = DEVICE_TOKEN_TTL_SECONDS


@router.post("/device", response_model=DeviceTokenResponse)
async def register_device(request: Request):
    """Silently provisions an anonymous per-device ID and signed JWT token."""
    client_ip = request.client.host if request.client else "unknown"
    device_auth_rate_limiter.check(f"device_register:{client_ip}")

    device_id = f"user_{uuid.uuid4().hex[:16]}"
    token = create_device_jwt(device_id, expires_in=DEVICE_TOKEN_TTL_SECONDS)
    logger.info("[Auth] Provisioned anonymous device token for %s", device_id)
    return DeviceTokenResponse(
        device_id=device_id,
        access_token=token,
        expires_in=DEVICE_TOKEN_TTL_SECONDS,
    )


@router.post("/device/refresh", response_model=DeviceTokenResponse)
async def refresh_device_token(
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Issues a fresh JWT for an already-authenticated device without changing its ID."""
    if current_user.user_id == "default_local_user":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="A valid device token is required to refresh.",
        )
    token = create_device_jwt(
        current_user.user_id,
        expires_in=DEVICE_TOKEN_TTL_SECONDS,
    )
    return DeviceTokenResponse(
        device_id=current_user.user_id,
        access_token=token,
        expires_in=DEVICE_TOKEN_TTL_SECONDS,
    )
