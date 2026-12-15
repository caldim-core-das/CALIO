import asyncio
import logging
import uuid
from typing import Literal, Optional
from fastapi import APIRouter, Body, Depends, Header, HTTPException, Request, status
from fastapi.responses import JSONResponse
from google.auth.transport import requests as google_requests
from google.oauth2 import id_token as google_id_token
from pydantic import BaseModel, EmailStr, Field

from ..auth import (
    AuthenticatedUser,
    create_device_jwt,
    create_user_jwt,
    device_auth_rate_limiter,
    get_current_user,
    user_auth_rate_limiter,
    verify_jwt_token,
)
from ..config import settings
from ..services.analytics_store import analytics_store
from ..services.email_service import EmailDeliveryError, email_service
from ..services.user_auth_store import (
    DEFAULT_REFRESH_TTL_SECONDS,
    OTP_RESEND_COOLDOWN_SECONDS,
    OTP_TTL_SECONDS,
    AccountLinkRequiredError,
    AccountNotFoundError,
    DuplicateEmailError,
    GoogleIdentityConflictError,
    OtpExpiredError,
    OtpInvalidError,
    OtpMaxAttemptsError,
    ResendCooldownError,
    ResendLimitError,
    UserRecord,
    normalize_email,
    user_auth_store,
)

logger = logging.getLogger("siribot.auth.router")

DEVICE_TOKEN_TTL_SECONDS = 30 * 24 * 3600
ACCESS_TOKEN_TTL_SECONDS = 15 * 60

router = APIRouter(
    prefix="/api/v1/auth",
    tags=["Auth"],
)


class DeviceTokenResponse(BaseModel):
    device_id: str
    access_token: str
    token_type: str = "bearer"
    expires_in: int = DEVICE_TOKEN_TTL_SECONDS


class RegisterRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)
    email: EmailStr
    password: str = Field(..., min_length=8, max_length=128)


class LoginRequest(BaseModel):
    email: EmailStr
    password: str = Field(..., min_length=1, max_length=128)


class RefreshRequest(BaseModel):
    refresh_token: str = Field(..., min_length=16, max_length=512)


class LogoutRequest(BaseModel):
    refresh_token: Optional[str] = Field(default=None, max_length=512)


class GoogleAuthRequest(BaseModel):
    id_token: str = Field(..., min_length=16, max_length=8192)
    mode: Literal["login", "register", "auto"] = "auto"


def _verify_google_id_token(raw_id_token: str) -> dict:
    audience = settings.GOOGLE_OAUTH_CLIENT_ID.strip()
    if not audience:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Google authentication is not configured on the server.",
        )

    try:
        claims = google_id_token.verify_oauth2_token(
            raw_id_token.strip(),
            google_requests.Request(),
            audience,
        )
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired Google ID token.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if claims.get("aud") != audience:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Google ID token audience mismatch.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    if claims.get("iss") not in ("accounts.google.com", "https://accounts.google.com"):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Google ID token issuer.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    if not claims.get("sub") or not claims.get("email") or claims.get("email_verified") is not True:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Google account must have a verified email address.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return claims


class UserProfileResponse(BaseModel):
    user_id: str
    name: str
    email: str
    role: str = "user"


class AuthSessionResponse(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    expires_in: int = ACCESS_TOKEN_TTL_SECONDS
    refresh_expires_in: int = DEFAULT_REFRESH_TTL_SECONDS
    user: UserProfileResponse


class VerifyEmailRequest(BaseModel):
    email: EmailStr
    otp: str = Field(..., min_length=6, max_length=6)


class ResendVerificationRequest(BaseModel):
    email: EmailStr


class VerificationChallengeResponse(BaseModel):
    verification_required: bool = True
    email_masked: str
    expires_in: int = OTP_TTL_SECONDS
    cooldown_seconds: int = OTP_RESEND_COOLDOWN_SECONDS
    message: str


def _mask_email(email: str) -> str:
    clean = normalize_email(email)
    if "@" not in clean:
        return "***"
    local, domain = clean.split("@", 1)
    if len(local) <= 1:
        masked_local = "*"
    elif len(local) == 2:
        masked_local = f"{local[0]}*"
    else:
        masked_local = f"{local[0]}{'*' * min(4, len(local) - 2)}{local[-1]}"
    return f"{masked_local}@{domain}"


def _build_auth_session_response(
    user: UserRecord,
    session_id: str,
    refresh_token: str,
) -> AuthSessionResponse:
    access_token = create_user_jwt(
        user_id=user.id,
        email=user.email,
        name=user.name,
        session_id=session_id,
        expires_in=ACCESS_TOKEN_TTL_SECONDS,
    )
    return AuthSessionResponse(
        access_token=access_token,
        refresh_token=refresh_token,
        expires_in=ACCESS_TOKEN_TTL_SECONDS,
        refresh_expires_in=DEFAULT_REFRESH_TTL_SECONDS,
        user=UserProfileResponse(
            user_id=user.id,
            name=user.name,
            email=user.email,
            role="user",
        ),
    )


@router.post("/register", response_model=VerificationChallengeResponse, status_code=status.HTTP_201_CREATED)
async def register_user(payload: RegisterRequest, request: Request):
    """Registers an unverified CALIO user account and dispatches a 6-digit email OTP."""
    client_ip = request.client.host if request.client else "unknown"
    clean_email = normalize_email(str(payload.email))
    user_auth_rate_limiter.check(f"register:ip:{client_ip}")
    user_auth_rate_limiter.check(f"register:email:{clean_email}")

    clean_name = payload.name.strip()
    if not clean_name:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Name cannot be empty.",
        )

    generic_message = (
        "If this email address requires verification, a 6-digit verification code has been sent."
    )
    masked = _mask_email(clean_email)

    try:
        user = user_auth_store.create_user(
            name=clean_name,
            email=clean_email,
            password=payload.password,
        )
    except DuplicateEmailError:
        existing = user_auth_store.get_user_by_email(clean_email)
        if existing is not None and existing.is_active and existing.email_verified_at is None:
            try:
                _, otp_code = user_auth_store.issue_email_otp(existing.id, enforce_cooldown=True)
                await email_service.send_verification_otp(
                    to_email=existing.email,
                    recipient_name=existing.name,
                    otp_code=otp_code,
                    expires_minutes=OTP_TTL_SECONDS // 60,
                )
                analytics_store.record_audit_log(
                    action="user.email_verification_sent",
                    target_entity=existing.id,
                    source_ip=client_ip,
                    summary="Re-dispatched verification OTP for unverified registration",
                    success=True,
                )
            except (ResendCooldownError, ResendLimitError):
                pass
            except EmailDeliveryError:
                analytics_store.record_audit_log(
                    action="user.email_verification_failed",
                    target_entity=existing.id,
                    source_ip=client_ip,
                    summary="Verification email delivery failed on duplicate unverified registration",
                    success=False,
                )
                raise HTTPException(
                    status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                    detail="Unable to send verification email right now. Please try again shortly.",
                )
        return VerificationChallengeResponse(
            verification_required=True,
            email_masked=masked,
            expires_in=OTP_TTL_SECONDS,
            cooldown_seconds=OTP_RESEND_COOLDOWN_SECONDS,
            message=generic_message,
        )
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail=str(exc),
        )

    _, otp_code = user_auth_store.issue_email_otp(user.id, enforce_cooldown=False)
    try:
        await email_service.send_verification_otp(
            to_email=user.email,
            recipient_name=user.name,
            otp_code=otp_code,
            expires_minutes=OTP_TTL_SECONDS // 60,
        )
    except EmailDeliveryError:
        analytics_store.record_audit_log(
            action="user.email_verification_failed",
            target_entity=user.id,
            source_ip=client_ip,
            summary="Verification email delivery failed during registration",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Account created, but verification email could not be sent. Please use resend verification.",
        )

    analytics_store.record_audit_log(
        action="user.email_verification_sent",
        target_entity=user.id,
        source_ip=client_ip,
        summary="Initial email verification OTP dispatched",
        success=True,
    )
    logger.info("[Auth] Registered unverified user account %s", user.id)
    return VerificationChallengeResponse(
        verification_required=True,
        email_masked=masked,
        expires_in=OTP_TTL_SECONDS,
        cooldown_seconds=OTP_RESEND_COOLDOWN_SECONDS,
        message=generic_message,
    )


@router.post("/verify-email", response_model=AuthSessionResponse)
async def verify_email_otp(payload: VerifyEmailRequest, request: Request):
    """Verifies a 6-digit email OTP, marks the user verified, and issues auth tokens."""
    client_ip = request.client.host if request.client else "unknown"
    clean_email = normalize_email(str(payload.email))
    user_auth_rate_limiter.check(f"verify:ip:{client_ip}")
    user_auth_rate_limiter.check(f"verify:email:{clean_email}")

    clean_otp = payload.otp.strip()
    if len(clean_otp) != 6 or not clean_otp.isdigit():
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Verification code must be a 6-digit number.",
        )

    try:
        user = user_auth_store.verify_email_otp(clean_email, clean_otp)
    except OtpExpiredError:
        analytics_store.record_audit_log(
            action="user.email_verification_failed",
            target_entity=_mask_email(clean_email),
            source_ip=client_ip,
            summary="Email OTP verification failed: code expired",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Verification code has expired. Please request a new code.",
        )
    except OtpMaxAttemptsError:
        analytics_store.record_audit_log(
            action="user.email_verification_failed",
            target_entity=_mask_email(clean_email),
            source_ip=client_ip,
            summary="Email OTP verification failed: maximum attempts exceeded",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many invalid verification attempts. Please request a new code.",
        )
    except OtpInvalidError:
        analytics_store.record_audit_log(
            action="user.email_verification_failed",
            target_entity=_mask_email(clean_email),
            source_ip=client_ip,
            summary="Email OTP verification failed: invalid code",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid verification code.",
        )

    session_id, refresh_token, _ = user_auth_store.create_session(user_id=user.id)
    analytics_store.record_audit_log(
        action="user.email_verified",
        target_entity=user.id,
        source_ip=client_ip,
        summary="User email verified via 6-digit OTP",
        success=True,
    )
    logger.info("[Auth] Verified email and started session for user %s", user.id)
    return _build_auth_session_response(user, session_id, refresh_token)


@router.post("/resend-verification", response_model=VerificationChallengeResponse)
async def resend_verification_otp(payload: ResendVerificationRequest, request: Request):
    """Issues a replacement 6-digit email OTP with cooldown and hourly rate limiting."""
    client_ip = request.client.host if request.client else "unknown"
    clean_email = normalize_email(str(payload.email))
    user_auth_rate_limiter.check(f"resend:ip:{client_ip}")
    user_auth_rate_limiter.check(f"resend:email:{clean_email}")

    user = user_auth_store.get_user_by_email(clean_email)
    if user is not None and user.is_active and user.email_verified_at is None:
        try:
            _, otp_code = user_auth_store.issue_email_otp(user.id, enforce_cooldown=True)
        except ResendCooldownError as exc:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=str(exc),
                headers={"Retry-After": str(getattr(exc, "retry_after", OTP_RESEND_COOLDOWN_SECONDS))},
            )
        except ResendLimitError as exc:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=str(exc),
            )

        try:
            await email_service.send_verification_otp(
                to_email=user.email,
                recipient_name=user.name,
                otp_code=otp_code,
                expires_minutes=OTP_TTL_SECONDS // 60,
            )
        except EmailDeliveryError:
            analytics_store.record_audit_log(
                action="user.email_verification_failed",
                target_entity=user.id,
                source_ip=client_ip,
                summary="Verification email delivery failed on resend",
                success=False,
            )
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Unable to send verification email right now. Please try again shortly.",
            )

        analytics_store.record_audit_log(
            action="user.email_verification_sent",
            target_entity=user.id,
            source_ip=client_ip,
            summary="Resent email verification OTP",
            success=True,
        )

    return VerificationChallengeResponse(
        verification_required=True,
        email_masked=_mask_email(clean_email),
        expires_in=OTP_TTL_SECONDS,
        cooldown_seconds=OTP_RESEND_COOLDOWN_SECONDS,
        message="If an unverified account exists for this email, a new 6-digit verification code has been sent.",
    )


@router.post("/login", response_model=AuthSessionResponse)
async def login_user(payload: LoginRequest, request: Request):
    """Authenticates a verified user with email + password and creates a revocable session."""
    client_ip = request.client.host if request.client else "unknown"
    clean_email = normalize_email(str(payload.email))
    user_auth_rate_limiter.check(f"login:ip:{client_ip}")
    user_auth_rate_limiter.check(f"login:email:{clean_email}")

    user = user_auth_store.authenticate_user(clean_email, payload.password)
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid email or password.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if user.email_verified_at is None:
        return JSONResponse(
            status_code=status.HTTP_403_FORBIDDEN,
            content={
                "detail": "Please verify your email address before signing in.",
                "verification_required": True,
                "email_masked": _mask_email(user.email),
            },
        )

    session_id, refresh_token, _ = user_auth_store.create_session(user_id=user.id)
    logger.info("[Auth] User login succeeded for %s", user.id)
    return _build_auth_session_response(user, session_id, refresh_token)


@router.post("/refresh", response_model=AuthSessionResponse)
async def refresh_user_session(payload: RefreshRequest, request: Request):
    """Rotates a valid refresh token and issues a fresh short-lived access JWT."""
    client_ip = request.client.host if request.client else "unknown"
    user_auth_rate_limiter.check(f"refresh:ip:{client_ip}")

    rotated = user_auth_store.rotate_session(payload.refresh_token)
    if rotated is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Refresh session is invalid, expired, or revoked.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    return _build_auth_session_response(
        rotated.user,
        rotated.session_id,
        rotated.refresh_token,
    )


@router.post("/logout")
async def logout_user(
    payload: Optional[LogoutRequest] = Body(default=None),
    authorization: Optional[str] = Header(default=None, alias="Authorization"),
):
    """Revokes the current user session via refresh_token and/or Bearer access token."""
    revoked = False

    if payload and payload.refresh_token:
        revoked = user_auth_store.revoke_session(refresh_token=payload.refresh_token) or revoked

    if authorization and authorization.startswith("Bearer "):
        token = authorization[7:].strip()
        try:
            current = verify_jwt_token(token)
            if current.session_id:
                revoked = user_auth_store.revoke_session(session_id=current.session_id) or revoked
        except HTTPException:
            pass

    return {"status": "logged_out", "revoked": revoked}


@router.get("/me", response_model=UserProfileResponse)
async def get_authenticated_me(
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Returns the currently authenticated user account profile."""
    if current_user.role != "user":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Account login is required.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    user = user_auth_store.get_user_by_id(current_user.user_id)
    if user is None or not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User account not found or inactive.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    return UserProfileResponse(
        user_id=user.id,
        name=user.name,
        email=user.email,
        role="user",
    )


@router.post("/google")
async def authenticate_with_google(payload: GoogleAuthRequest, request: Request):
    """Authenticates or registers a CALIO user using a verified Google ID token."""
    client_ip = request.client.host if request.client else "unknown"
    user_auth_rate_limiter.check(f"google:ip:{client_ip}")

    claims = await asyncio.to_thread(_verify_google_id_token, payload.id_token)
    subject = str(claims["sub"])
    email = str(claims["email"])
    name = str(claims.get("name") or "")
    hosted_domain = claims.get("hd")

    try:
        outcome = user_auth_store.authenticate_with_google(
            subject=subject,
            email=email,
            name=name,
            email_verified=bool(claims.get("email_verified")),
            hosted_domain=str(hosted_domain) if hosted_domain else None,
            allow_create=(payload.mode != "login"),
        )
    except AccountNotFoundError as exc:
        analytics_store.record_audit_log(
            action="user.google_login_not_found",
            target_entity=_mask_email(email),
            source_ip=client_ip,
            summary="Google sign-in rejected: account does not exist",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=str(exc),
        )
    except AccountLinkRequiredError as exc:
        analytics_store.record_audit_log(
            action="user.google_auth_link_required",
            target_entity=_mask_email(email),
            source_ip=client_ip,
            summary="Google sign-in blocked pending authenticated account linking",
            success=False,
        )
        return JSONResponse(
            status_code=status.HTTP_409_CONFLICT,
            content={
                "detail": str(exc),
                "account_link_required": True,
                "email_masked": _mask_email(email),
            },
        )
    except PermissionError:
        analytics_store.record_audit_log(
            action="user.google_auth_deactivated",
            target_entity=_mask_email(email),
            source_ip=client_ip,
            summary="Google sign-in rejected: account deactivated",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="This CALIO account has been deactivated.",
        )
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=str(exc),
        )

    if outcome.needs_otp:
        _, otp_code = user_auth_store.issue_email_otp(outcome.user.id, enforce_cooldown=False)
        try:
            await email_service.send_verification_otp(
                to_email=outcome.user.email,
                recipient_name=outcome.user.name,
                otp_code=otp_code,
                expires_minutes=OTP_TTL_SECONDS // 60,
            )
        except EmailDeliveryError:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="Unable to send verification email right now. Please try resending in a moment.",
            )
        analytics_store.record_audit_log(
            action="user.email_verification_sent",
            target_entity=outcome.user.id,
            source_ip=client_ip,
            summary="Dispatched OTP for non-Gmail Google sign-in",
            success=True,
        )
        return VerificationChallengeResponse(
            verification_required=True,
            email_masked=_mask_email(outcome.user.email),
            expires_in=OTP_TTL_SECONDS,
            cooldown_seconds=OTP_RESEND_COOLDOWN_SECONDS,
            message="Please verify your email address with the 6-digit code sent to your inbox.",
        )

    session_id, refresh_token, _ = user_auth_store.create_session(user_id=outcome.user.id)
    analytics_store.record_audit_log(
        action="user.google_register" if outcome.is_new_user else "user.google_login",
        target_entity=outcome.user.id,
        source_ip=client_ip,
        summary="Authenticated via Google ID token",
        success=True,
    )
    logger.info("[Auth] Google auth succeeded for user %s (new=%s)", outcome.user.id, outcome.is_new_user)
    return _build_auth_session_response(outcome.user, session_id, refresh_token)


@router.post("/google/link", response_model=UserProfileResponse)
async def link_google_to_current_user(
    payload: GoogleAuthRequest,
    request: Request,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Links a verified Google identity to the currently authenticated CALIO account."""
    if current_user.role != "user":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Account login is required.",
        )

    client_ip = request.client.host if request.client else "unknown"
    claims = await asyncio.to_thread(_verify_google_id_token, payload.id_token)
    try:
        user = user_auth_store.link_google_identity(
            user_id=current_user.user_id,
            subject=str(claims["sub"]),
            email=str(claims["email"]),
            email_verified=bool(claims.get("email_verified")),
        )
    except GoogleIdentityConflictError as exc:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(exc))
    except PermissionError as exc:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))

    analytics_store.record_audit_log(
        action="user.google_linked",
        target_entity=user.id,
        source_ip=client_ip,
        summary="Linked Google identity to existing CALIO account",
        success=True,
    )
    return UserProfileResponse(
        user_id=user.id,
        name=user.name,
        email=user.email,
        role="user",
    )


@router.post("/google/unlink")
async def unlink_google_from_current_user(
    request: Request,
    current_user: AuthenticatedUser = Depends(get_current_user),
):
    """Unlinks Google from the current user only when a password login method remains."""
    if current_user.role != "user":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Account login is required.",
        )

    client_ip = request.client.host if request.client else "unknown"
    user_auth_rate_limiter.check(f"google:unlink:{current_user.user_id}")
    try:
        unlinked = user_auth_store.unlink_google_identity(user_id=current_user.user_id)
    except PermissionError as exc:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))

    analytics_store.record_audit_log(
        action="user.google_unlinked",
        target_entity=current_user.user_id,
        source_ip=client_ip,
        summary="Unlinked Google identity from CALIO account",
        success=True,
    )
    return {"status": "unlinked", "unlinked": unlinked}


@router.post("/device", response_model=DeviceTokenResponse)
async def register_device(request: Request):
    """Silently provisions an anonymous per-device ID and signed JWT token."""
    if not settings.ALLOW_DEVICE_AUTH:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Device sign-in is disabled.",
        )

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
    if not settings.ALLOW_DEVICE_AUTH:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Device sign-in is disabled.",
        )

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
