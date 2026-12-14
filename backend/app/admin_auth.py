from typing import Optional, Sequence, Tuple
import uuid
from fastapi import Cookie, Depends, Header, HTTPException, Request, status

from .auth import SlidingWindowRateLimiter
from .services.analytics_store import analytics_store
from .services.user_auth_store import AdminSessionRecord, user_auth_store

ADMIN_SESSION_COOKIE = "calio_admin_session"
ADMIN_CSRF_COOKIE = "calio_admin_csrf"
ADMIN_SESSION_TTL_SECONDS = 8 * 3600

admin_login_rate_limiter = SlidingWindowRateLimiter(max_requests=10, window_seconds=60)


def get_correlation_id(request: Request) -> str:
    return request.headers.get("X-Request-ID") or f"req_{uuid.uuid4().hex[:12]}"


def require_admin(allowed_roles: Optional[Sequence[str]] = None):
    """FastAPI dependency enforcing HttpOnly admin session cookie + CSRF on mutations + RBAC."""

    async def _dependency(
        request: Request,
        session_cookie: Optional[str] = Cookie(default=None, alias=ADMIN_SESSION_COOKIE),
        csrf_header: Optional[str] = Header(default=None, alias="X-CSRF-Token"),
        authorization: Optional[str] = Header(default=None, alias="Authorization"),
    ) -> AdminSessionRecord:
        if not session_cookie:
            if authorization:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Administrator privileges are required.",
                )
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Administrator authentication required.",
            )

        is_mutation = request.method.upper() not in ("GET", "HEAD", "OPTIONS")
        session = user_auth_store.validate_admin_session(
            session_cookie,
            csrf_token=csrf_header,
            require_csrf=is_mutation,
        )
        if session is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid, expired, or CSRF-unverified administrator session.",
            )

        if allowed_roles is not None and session.admin.role not in allowed_roles:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Insufficient administrator permissions.",
            )

        return session

    return _dependency


def audit_admin_action(
    request: Request,
    session: Optional[AdminSessionRecord],
    *,
    action: str,
    target_entity: Optional[str] = None,
    summary: Optional[str] = None,
    success: bool = True,
) -> None:
    analytics_store.record_audit_log(
        admin_id=session.admin.id if session else None,
        action=action,
        target_entity=target_entity,
        correlation_id=get_correlation_id(request),
        source_ip=request.client.host if request.client else None,
        user_agent=request.headers.get("User-Agent"),
        summary=summary,
        success=success,
    )
