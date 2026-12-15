import json
import os
import platform
import shutil
import sqlite3
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

import httpx
from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response, status
from pydantic import BaseModel, EmailStr, Field

from ..admin_auth import (
    ADMIN_CSRF_COOKIE,
    ADMIN_SESSION_COOKIE,
    ADMIN_SESSION_TTL_SECONDS,
    admin_login_rate_limiter,
    audit_admin_action,
    require_admin,
)
from ..config import settings
from ..services.analytics_store import analytics_store
from ..services.totp_service import (
    build_otpauth_uri,
    generate_recovery_codes,
    generate_totp_secret,
    hash_recovery_code,
    verify_totp_code,
)
from ..services.user_auth_store import (
    AdminSessionRecord,
    DuplicateEmailError,
    normalize_email,
    user_auth_store,
)

router = APIRouter(prefix="/api/v1/admin", tags=["Admin"])

PROVIDER_ENV_ALLOWLIST = {
    "gemini_live": "GEMINI_API_KEY",
    "gemini_search": "GEMINI_API_KEY",
    "gemini": "GEMINI_API_KEY",
    "groq": "GROQ_API_KEY",
    "assemblyai": "ASSEMBLYAI_API_KEY",
}


def _get_env_file_path() -> Path:
    return Path(__file__).resolve().parent.parent.parent / ".env"


def _mask_secret(value: str) -> Optional[str]:
    clean = (value or "").strip()
    if not clean or clean.startswith("your_"):
        return None
    if len(clean) <= 8:
        return "****"
    return f"{clean[:4]}...{clean[-4:]}"


def _set_admin_cookies(
    response: Response,
    request: Request,
    session_token: str,
    csrf_token: str,
) -> None:
    is_secure = request.url.scheme == "https" or settings.is_production
    response.set_cookie(
        key=ADMIN_SESSION_COOKIE,
        value=session_token,
        httponly=True,
        secure=is_secure,
        samesite="lax",
        max_age=ADMIN_SESSION_TTL_SECONDS,
        path="/",
    )
    response.set_cookie(
        key=ADMIN_CSRF_COOKIE,
        value=csrf_token,
        httponly=False,
        secure=is_secure,
        samesite="lax",
        max_age=ADMIN_SESSION_TTL_SECONDS,
        path="/",
    )


def _clear_admin_cookies(response: Response) -> None:
    response.delete_cookie(key=ADMIN_SESSION_COOKIE, path="/")
    response.delete_cookie(key=ADMIN_CSRF_COOKIE, path="/")


# ------------------------------------------------------------------
# Request schemas
# ------------------------------------------------------------------
class AdminLoginRequest(BaseModel):
    email: EmailStr
    password: str = Field(..., min_length=1, max_length=128)
    mfa_code: Optional[str] = Field(default=None, max_length=32)
    recovery_code: Optional[str] = Field(default=None, max_length=32)


class MfaVerifyRequest(BaseModel):
    secret: str = Field(..., min_length=16, max_length=128)
    code: str = Field(..., min_length=6, max_length=12)


class UserStatusPatch(BaseModel):
    is_active: bool


class CreateAdminRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)
    email: EmailStr
    password: str = Field(..., min_length=10, max_length=128)
    role: str = Field(default="admin")


class AdminStatusPatch(BaseModel):
    is_active: Optional[bool] = None
    role: Optional[str] = None


class PricingPutRequest(BaseModel):
    input_price_per_million: Optional[float] = Field(default=None, ge=0)
    output_price_per_million: Optional[float] = Field(default=None, ge=0)
    cached_input_price_per_million: Optional[float] = Field(default=None, ge=0)
    audio_price_per_unit: Optional[float] = Field(default=None, ge=0)
    currency: str = Field(default="USD", pattern="^(USD|INR)$")


class ModelPatchRequest(BaseModel):
    is_active: Optional[bool] = None
    is_default: Optional[bool] = None


class ProviderRotateRequest(BaseModel):
    api_key: str = Field(..., min_length=12, max_length=512)
    mfa_code: Optional[str] = Field(default=None, max_length=16)


class SettingsUpdateRequest(BaseModel):
    display_currency: Optional[str] = Field(default=None, pattern="^(USD|INR)$")
    usd_to_inr_rate: Optional[float] = Field(default=None, gt=0)
    retention_days: Optional[int] = Field(default=None, ge=7, le=3650)


# ------------------------------------------------------------------
# Admin Auth & MFA
# ------------------------------------------------------------------
@router.post("/auth/login")
async def admin_login(payload: AdminLoginRequest, request: Request, response: Response):
    client_ip = request.client.host if request.client else "unknown"
    clean_email = normalize_email(str(payload.email))
    admin_login_rate_limiter.check(f"admin_login:ip:{client_ip}")
    admin_login_rate_limiter.check(f"admin_login:email:{clean_email}")

    admin = user_auth_store.authenticate_admin(clean_email, payload.password)
    if admin is None:
        audit_admin_action(
            request,
            None,
            action="admin.login.failed",
            target_entity=clean_email,
            summary="Invalid administrator credentials",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid administrator email or password.",
        )

    mfa_enabled, mfa_secret, _ = user_auth_store.get_admin_mfa_material(admin.id)
    if mfa_enabled:
        verified = False
        if payload.mfa_code and mfa_secret:
            verified = verify_totp_code(mfa_secret, payload.mfa_code)
        elif payload.recovery_code:
            verified = user_auth_store.consume_admin_recovery_code(
                admin.id, hash_recovery_code(payload.recovery_code)
            )
        else:
            return {"mfa_required": True, "admin": {"email": admin.email, "name": admin.name}}

        if not verified:
            audit_admin_action(
                request,
                None,
                action="admin.login.mfa_failed",
                target_entity=admin.id,
                summary="Failed MFA verification during admin login",
                success=False,
            )
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid MFA or recovery code.",
            )

    _, session_token, csrf_token, expires_at = user_auth_store.create_admin_session(
        admin_id=admin.id,
        ttl_seconds=ADMIN_SESSION_TTL_SECONDS,
        ip_address=client_ip,
        user_agent=request.headers.get("User-Agent"),
    )
    _set_admin_cookies(response, request, session_token, csrf_token)
    analytics_store.record_audit_log(
        admin_id=admin.id,
        action="admin.login",
        target_entity=admin.id,
        source_ip=client_ip,
        user_agent=request.headers.get("User-Agent"),
        summary=f"Administrator {admin.email} signed in",
        success=True,
    )
    return {
        "mfa_required": False,
        "csrf_token": csrf_token,
        "expires_at": expires_at,
        "admin": {
            "id": admin.id,
            "name": admin.name,
            "email": admin.email,
            "role": admin.role,
            "mfa_enabled": admin.mfa_enabled,
        },
    }


@router.post("/auth/logout")
async def admin_logout(
    request: Request,
    response: Response,
    session: AdminSessionRecord = Depends(require_admin()),
):
    token = request.cookies.get(ADMIN_SESSION_COOKIE)
    user_auth_store.revoke_admin_session(session_token=token, session_id=session.session_id)
    _clear_admin_cookies(response)
    audit_admin_action(
        request,
        session,
        action="admin.logout",
        target_entity=session.admin.id,
        summary="Administrator signed out",
    )
    return {"status": "logged_out"}


@router.get("/auth/me")
async def admin_me(session: AdminSessionRecord = Depends(require_admin())):
    a = session.admin
    return {
        "id": a.id,
        "name": a.name,
        "email": a.email,
        "role": a.role,
        "mfa_enabled": a.mfa_enabled,
        "last_login_at": a.last_login_at,
        "session_id": session.session_id,
    }


@router.post("/auth/mfa/setup")
async def admin_mfa_setup(
    request: Request,
    session: AdminSessionRecord = Depends(require_admin()),
):
    secret = generate_totp_secret()
    uri = build_otpauth_uri(secret, session.admin.email)
    audit_admin_action(
        request,
        session,
        action="admin.mfa.setup_initiated",
        target_entity=session.admin.id,
        summary="Generated TOTP enrollment URI",
    )
    return {"secret": secret, "otpauth_uri": uri}


@router.post("/auth/mfa/verify")
async def admin_mfa_verify(
    payload: MfaVerifyRequest,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin()),
):
    if not verify_totp_code(payload.secret, payload.code):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid TOTP code.")

    plain_codes, hashed_codes = generate_recovery_codes()
    user_auth_store.set_admin_mfa(
        session.admin.id,
        secret=payload.secret.strip().upper(),
        recovery_code_hashes=hashed_codes,
        enabled=True,
    )
    audit_admin_action(
        request,
        session,
        action="admin.mfa.enabled",
        target_entity=session.admin.id,
        summary="Enabled TOTP MFA and generated recovery codes",
    )
    return {"mfa_enabled": True, "recovery_codes": plain_codes}


# ------------------------------------------------------------------
# Cost estimation helper
# ------------------------------------------------------------------
def _compute_cost_map() -> Dict[tuple, Dict[str, Any]]:
    rows = analytics_store.query(
        """
        SELECT provider, model, input_price_per_million, output_price_per_million,
               cached_input_price_per_million, audio_price_per_unit, currency, effective_from
        FROM model_pricing
        ORDER BY effective_from DESC
        """
    )
    pricing: Dict[tuple, Dict[str, Any]] = {}
    for r in rows:
        key = (r["provider"], r["model"])
        if key not in pricing:
            pricing[key] = r
    return pricing


def _estimate_event_cost_usd(
    event: Dict[str, Any],
    pricing_map: Dict[tuple, Dict[str, Any]],
    inr_rate: float,
) -> Optional[float]:
    key = (event.get("provider"), event.get("model") or "")
    p = pricing_map.get(key)
    if not p:
        return None
    in_tok = event.get("input_tokens") or 0
    out_tok = event.get("output_tokens") or 0
    cached_tok = event.get("cached_tokens") or 0
    audio_s = event.get("audio_seconds") or 0.0
    cost = 0.0
    if p.get("input_price_per_million"):
        cost += (in_tok / 1_000_000.0) * float(p["input_price_per_million"])
    if p.get("output_price_per_million"):
        cost += (out_tok / 1_000_000.0) * float(p["output_price_per_million"])
    if p.get("cached_input_price_per_million"):
        cost += (cached_tok / 1_000_000.0) * float(p["cached_input_price_per_million"])
    if p.get("audio_price_per_unit"):
        cost += float(audio_s) * float(p["audio_price_per_unit"])
    if p.get("currency") == "INR" and inr_rate > 0:
        cost = cost / inr_rate
    return cost


def _get_currency_settings() -> Dict[str, Any]:
    rows = analytics_store.query("SELECT key, value FROM system_settings")
    kv = {r["key"]: r["value"] for r in rows}
    return {
        "display_currency": kv.get("display_currency", "USD"),
        "usd_to_inr_rate": float(kv.get("usd_to_inr_rate", "84.0")),
        "retention_days": int(kv.get("retention_days", "90")),
    }


# ------------------------------------------------------------------
# Module 1: Command Center
# ------------------------------------------------------------------
@router.get("/dashboard/overview")
async def dashboard_overview(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    now = int(time.time())
    day_ago = now - 86400
    month_ago = now - 30 * 86400
    since = now - days * 86400

    user_stats = user_auth_store.query_user_stats()
    api_today = analytics_store.query(
        """
        SELECT COUNT(*) AS total,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS ok,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS fail,
               SUM(is_429) AS rate_limits
        FROM api_usage_events WHERE request_ts >= ?
        """,
        (day_ago,),
    )[0]
    api_month = analytics_store.query(
        "SELECT COUNT(*) AS total FROM api_usage_events WHERE request_ts >= ?",
        (month_ago,),
    )[0]
    voice_stats = analytics_store.query(
        """
        SELECT COUNT(*) AS live_sessions,
               COALESCE(SUM(duration_seconds), 0) AS total_duration
        FROM voice_session_events WHERE started_at >= ?
        """,
        (since,),
    )[0]
    search_stats = analytics_store.query(
        "SELECT COUNT(*) AS total FROM search_events WHERE created_at >= ?",
        (since,),
    )[0]

    pricing_map = _compute_cost_map()
    cfg = _get_currency_settings()
    events = analytics_store.query(
        "SELECT provider, model, request_ts, input_tokens, output_tokens, cached_tokens, audio_seconds FROM api_usage_events WHERE request_ts >= ?",
        (month_ago,),
    )
    priced_total = 0.0
    has_any_price = False
    for ev in events:
        c = _estimate_event_cost_usd(ev, pricing_map, cfg["usd_to_inr_rate"])
        if c is not None:
            has_any_price = True
            priced_total += c
    if cfg["display_currency"] == "INR":
        priced_total *= cfg["usd_to_inr_rate"]

    api_series = analytics_store.query(
        """
        SELECT date(request_ts, 'unixepoch') AS day,
               COUNT(*) AS requests,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS success,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS failed
        FROM api_usage_events WHERE request_ts >= ?
        GROUP BY day ORDER BY day ASC
        """,
        (since,),
    )
    provider_dist = analytics_store.query(
        "SELECT provider, COUNT(*) AS requests FROM api_usage_events WHERE request_ts >= ? GROUP BY provider ORDER BY requests DESC",
        (since,),
    )
    model_dist = analytics_store.query(
        "SELECT COALESCE(model, 'unspecified') AS model, COUNT(*) AS requests FROM api_usage_events WHERE request_ts >= ? GROUP BY model ORDER BY requests DESC",
        (since,),
    )
    voice_series = analytics_store.query(
        """
        SELECT date(started_at, 'unixepoch') AS day,
               COUNT(*) AS sessions,
               COALESCE(SUM(duration_seconds), 0) AS duration_seconds
        FROM voice_session_events WHERE started_at >= ?
        GROUP BY day ORDER BY day ASC
        """,
        (since,),
    )

    return {
        "kpis": {
            **user_stats,
            "api_requests_today": int(api_today["total"] or 0),
            "api_requests_month": int(api_month["total"] or 0),
            "successful_requests_today": int(api_today["ok"] or 0),
            "failed_requests_today": int(api_today["fail"] or 0),
            "rate_limit_429_today": int(api_today["rate_limits"] or 0),
            "gemini_live_sessions": int(voice_stats["live_sessions"] or 0),
            "total_voice_duration_seconds": float(voice_stats["total_duration"] or 0.0),
            "web_search_requests": int(search_stats["total"] or 0),
            "estimated_expenditure": round(priced_total, 4) if has_any_price else None,
            "currency": cfg["display_currency"],
        },
        "charts": {
            "api_volume": api_series,
            "provider_distribution": provider_dist,
            "model_distribution": model_dist,
            "voice_over_time": voice_series,
        },
    }


# ------------------------------------------------------------------
# Module 2: User Management
# ------------------------------------------------------------------
@router.get("/users")
async def list_users(
    search: str = Query(default=""),
    status_filter: str = Query(default="all"),
    page: int = Query(default=1, ge=1),
    page_size: int = Query(default=20, ge=1, le=100),
    session: AdminSessionRecord = Depends(require_admin()),
):
    users, total = user_auth_store.list_users_admin(
        search=search,
        status_filter=status_filter,
        page=page,
        page_size=page_size,
    )
    usage_rows = analytics_store.query(
        "SELECT user_id, COUNT(*) AS api_requests FROM api_usage_events WHERE user_id IS NOT NULL GROUP BY user_id"
    )
    voice_rows = analytics_store.query(
        "SELECT user_id, COUNT(*) AS voice_sessions, COALESCE(SUM(duration_seconds), 0) AS voice_seconds FROM voice_session_events WHERE user_id IS NOT NULL GROUP BY user_id"
    )
    usage_map = {r["user_id"]: int(r["api_requests"]) for r in usage_rows}
    voice_map = {r["user_id"]: r for r in voice_rows}

    for u in users:
        uid = u["id"]
        u["total_api_requests"] = usage_map.get(uid, 0)
        u["voice_sessions"] = int(voice_map.get(uid, {}).get("voice_sessions", 0))
        u["voice_seconds"] = float(voice_map.get(uid, {}).get("voice_seconds", 0.0))

    return {"items": users, "total": total, "page": page, "page_size": page_size}


@router.get("/users/{user_id}")
async def get_user_detail(user_id: str, session: AdminSessionRecord = Depends(require_admin())):
    user = user_auth_store.get_user_admin_detail(user_id)
    if user is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found.")
    sessions = user_auth_store.list_all_sessions_admin(user_id=user_id, limit=50)["user_sessions"]
    usage = analytics_store.query(
        """
        SELECT provider, COALESCE(model, 'unspecified') AS model,
               COUNT(*) AS requests,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS success,
               COALESCE(SUM(input_tokens), 0) AS input_tokens,
               COALESCE(SUM(output_tokens), 0) AS output_tokens
        FROM api_usage_events WHERE user_id = ?
        GROUP BY provider, model
        """,
        (user_id,),
    )
    voice = analytics_store.query(
        "SELECT COUNT(*) AS sessions, COALESCE(SUM(duration_seconds), 0) AS duration_seconds FROM voice_session_events WHERE user_id = ?",
        (user_id,),
    )[0]
    searches = analytics_store.query(
        "SELECT COUNT(*) AS total, SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS success FROM search_events WHERE user_id = ?",
        (user_id,),
    )[0]
    audit = analytics_store.query(
        "SELECT * FROM admin_audit_logs WHERE target_entity = ? ORDER BY created_at DESC LIMIT 50",
        (user_id,),
    )
    return {
        "user": user,
        "sessions": sessions,
        "usage_by_model": usage,
        "voice": voice,
        "searches": searches,
        "audit_history": audit,
    }


@router.patch("/users/{user_id}/status")
async def patch_user_status(
    user_id: str,
    payload: UserStatusPatch,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"])),
):
    ok = user_auth_store.set_user_active_status(user_id, payload.is_active)
    if not ok:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found.")
    audit_admin_action(
        request,
        session,
        action="user.reactivate" if payload.is_active else "user.deactivate",
        target_entity=user_id,
        summary=f"Set is_active={payload.is_active}",
    )
    return {"user_id": user_id, "is_active": payload.is_active}


@router.get("/users/{user_id}/sessions")
async def get_user_sessions(user_id: str, session: AdminSessionRecord = Depends(require_admin())):
    return user_auth_store.list_all_sessions_admin(user_id=user_id, limit=100)["user_sessions"]


@router.get("/users/{user_id}/usage")
async def get_user_usage(user_id: str, session: AdminSessionRecord = Depends(require_admin())):
    return analytics_store.query(
        "SELECT * FROM api_usage_events WHERE user_id = ? ORDER BY request_ts DESC LIMIT 200",
        (user_id,),
    )


@router.post("/users/{user_id}/revoke-sessions")
async def revoke_all_user_sessions(
    user_id: str,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"])),
):
    count = user_auth_store.revoke_all_user_sessions(user_id)
    audit_admin_action(
        request,
        session,
        action="user.sessions_revoked",
        target_entity=user_id,
        summary=f"Revoked {count} active user refresh sessions",
    )
    return {"user_id": user_id, "revoked_count": count}


@router.delete("/users/{user_id}")
async def delete_user(
    user_id: str,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin"])),
):
    ok = user_auth_store.delete_user_account(user_id)
    if not ok:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found.")
    audit_admin_action(
        request,
        session,
        action="user.delete",
        target_entity=user_id,
        summary="Deleted user account and associated refresh sessions",
    )
    return {"deleted": True, "user_id": user_id}


# ------------------------------------------------------------------
# Module 3: Administrator Management
# ------------------------------------------------------------------
@router.get("/admins")
async def list_admins(session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"]))):
    return [
        {
            "id": a.id,
            "name": a.name,
            "email": a.email,
            "role": a.role,
            "is_active": a.is_active,
            "mfa_enabled": a.mfa_enabled,
            "created_at": a.created_at,
            "last_login_at": a.last_login_at,
        }
        for a in user_auth_store.list_admins()
    ]


@router.post("/admins", status_code=status.HTTP_201_CREATED)
async def create_admin_account(
    payload: CreateAdminRequest,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin"])),
):
    try:
        created = user_auth_store.create_admin(
            name=payload.name,
            email=str(payload.email),
            password=payload.password,
            role=payload.role,
        )
    except DuplicateEmailError:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="Admin email already exists.")
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc))

    audit_admin_action(
        request,
        session,
        action="admin.create",
        target_entity=created.id,
        summary=f"Created {created.role} account ({created.email})",
    )
    return {
        "id": created.id,
        "name": created.name,
        "email": created.email,
        "role": created.role,
        "is_active": created.is_active,
        "mfa_enabled": created.mfa_enabled,
    }


@router.patch("/admins/{admin_id}/status")
async def patch_admin_status(
    admin_id: str,
    payload: AdminStatusPatch,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin"])),
):
    if admin_id == session.admin.id and payload.is_active is False:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Cannot deactivate your own account.")
    ok = user_auth_store.set_admin_status(admin_id, is_active=payload.is_active, role=payload.role)
    if not ok:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Administrator not found.")
    audit_admin_action(
        request,
        session,
        action="admin.update",
        target_entity=admin_id,
        summary=f"Updated admin status/role (is_active={payload.is_active}, role={payload.role})",
    )
    return {"updated": True}


@router.post("/admins/{admin_id}/mfa/reset")
async def reset_admin_mfa(
    admin_id: str,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin"])),
):
    user_auth_store.reset_admin_mfa(admin_id)
    audit_admin_action(
        request,
        session,
        action="admin.mfa.reset",
        target_entity=admin_id,
        summary="Reset administrator MFA enrollment",
    )
    return {"reset": True}


# ------------------------------------------------------------------
# Module 10: Session Management
# ------------------------------------------------------------------
@router.get("/sessions")
async def list_sessions(
    limit: int = Query(default=100, ge=1, le=500),
    session: AdminSessionRecord = Depends(require_admin()),
):
    return user_auth_store.list_all_sessions_admin(limit=limit)


@router.post("/sessions/{session_id}/revoke")
async def revoke_session(
    session_id: str,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"])),
):
    revoked_admin = user_auth_store.revoke_admin_session(session_id=session_id)
    revoked_user = False
    if not revoked_admin:
        with user_auth_store._lock:
            with user_auth_store._connect() as conn:
                conn.execute("BEGIN IMMEDIATE")
                cur = conn.execute(
                    "UPDATE refresh_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE id = ?",
                    (int(time.time()), session_id),
                )
                conn.execute("COMMIT")
                revoked_user = cur.rowcount > 0

    if not (revoked_admin or revoked_user):
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Session not found.")
    audit_admin_action(
        request,
        session,
        action="session.revoke",
        target_entity=session_id,
        summary="Revoked session",
    )
    return {"revoked": True, "session_id": session_id}


@router.post("/sessions/revoke-all-admins")
async def revoke_all_admin_sessions(
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin"])),
):
    count = user_auth_store.revoke_all_admin_sessions()
    audit_admin_action(
        request,
        session,
        action="admin.sessions.revoke_all",
        target_entity="all_admins",
        summary=f"Revoked {count} administrator sessions",
    )
    return {"revoked_count": count}


# ------------------------------------------------------------------
# Module 4: API Providers & Masked Key Management
# ------------------------------------------------------------------
@router.get("/providers")
async def list_providers(session: AdminSessionRecord = Depends(require_admin())):
    catalog = [
        ("gemini_live", "Google Gemini Live", "Voice Live", settings.is_gemini_configured(), settings.gemini_api_key, settings.GEMINI_LIVE_MODEL),
        ("gemini_search", "Google Gemini Search", "Web Search", settings.is_gemini_configured(), settings.gemini_api_key, "gemini-3.5-flash-lite"),
        ("groq", "Groq Cloud LLM", "LLM Reasoning", settings.is_groq_configured(), settings.groq_api_key, settings.GROQ_MODEL),
        ("assemblyai", "AssemblyAI Streaming", "ASR Streaming", settings.is_api_key_configured(), settings.assemblyai_api_key, "universal-3-6-pro"),
        ("open_meteo", "Open-Meteo", "Weather Search", True, "", "forecast-v1"),
        ("bing_rss", "Bing RSS", "Web Search Fallback", True, "", "rss"),
        ("duckduckgo_lite", "DuckDuckGo Lite", "Web Search Fallback", True, "", "lite"),
    ]
    usage_rows = analytics_store.query(
        """
        SELECT provider,
               COUNT(*) AS total,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS ok,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS fail,
               SUM(is_429) AS rate_limits,
               MAX(CASE WHEN success = 1 THEN completion_ts END) AS last_success,
               MAX(CASE WHEN success = 0 THEN completion_ts END) AS last_failure
        FROM api_usage_events GROUP BY provider
        """
    )
    usage_map = {r["provider"]: r for r in usage_rows}
    health_rows = analytics_store.query(
        """
        SELECT provider, healthy, latency_ms, status_code, message, checked_at
        FROM provider_health_events
        ORDER BY checked_at DESC
        """
    )
    health_map: Dict[str, Dict[str, Any]] = {}
    for hr in health_rows:
        health_map.setdefault(hr["provider"], hr)

    out = []
    for pid, name, cat, configured, raw_key, model in catalog:
        u = usage_map.get(pid, {})
        h = health_map.get(pid)
        out.append(
            {
                "id": pid,
                "name": name,
                "category": cat,
                "configured": configured,
                "masked_key": _mask_secret(raw_key),
                "key_source": "backend/.env" if raw_key else ("public_no_key" if pid in ("open_meteo", "bing_rss", "duckduckgo_lite") else "not_set"),
                "current_model": model,
                "total_requests": int(u.get("total") or 0),
                "successful_requests": int(u.get("ok") or 0),
                "failed_requests": int(u.get("fail") or 0),
                "rate_limit_events": int(u.get("rate_limits") or 0),
                "last_success_at": u.get("last_success"),
                "last_failure_at": u.get("last_failure"),
                "last_health": h,
            }
        )
    return out


@router.post("/providers/{provider}/validate")
async def validate_provider(
    provider: str,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"])),
):
    started = time.monotonic()
    healthy = False
    code = None
    msg = "Not configured"
    async with httpx.AsyncClient(timeout=8.0) as client:
        try:
            if provider == "groq":
                if not settings.is_groq_configured():
                    msg = "GROQ_API_KEY not configured"
                else:
                    r = await client.get(
                        "https://api.groq.com/openai/v1/models",
                        headers={"Authorization": f"Bearer {settings.groq_api_key}"},
                    )
                    code = r.status_code
                    healthy = r.status_code == 200
                    msg = "OK" if healthy else f"HTTP {r.status_code}"
            elif provider == "assemblyai":
                if not settings.is_api_key_configured():
                    msg = "ASSEMBLYAI_API_KEY not configured"
                else:
                    r = await client.get(
                        f"{settings.ASSEMBLYAI_TOKEN_URL}?expires_in_seconds=30",
                        headers={"Authorization": settings.assemblyai_api_key},
                    )
                    code = r.status_code
                    healthy = r.status_code == 200
                    msg = "OK" if healthy else f"HTTP {r.status_code}"
            elif provider in ("gemini_live", "gemini_search"):
                if not settings.is_gemini_configured():
                    msg = "GEMINI_API_KEY not configured"
                else:
                    r = await client.get(
                        "https://generativelanguage.googleapis.com/v1beta/models",
                        headers={"x-goog-api-key": settings.gemini_api_key},
                    )
                    code = r.status_code
                    healthy = r.status_code == 200
                    msg = "OK" if healthy else f"HTTP {r.status_code}"
            else:
                msg = "Passive / no validation endpoint"
                healthy = True
        except Exception as exc:
            msg = type(exc).__name__

    latency_ms = int((time.monotonic() - started) * 1000)
    analytics_store.record_provider_health(
        provider=provider,
        healthy=healthy,
        latency_ms=latency_ms,
        status_code=code,
        message=msg,
    )
    audit_admin_action(
        request,
        session,
        action="provider.validate",
        target_entity=provider,
        summary=f"Validated provider health: healthy={healthy} ({msg})",
    )
    return {"provider": provider, "healthy": healthy, "status_code": code, "latency_ms": latency_ms, "message": msg}


@router.post("/providers/{provider}/rotate")
async def rotate_provider_key(
    provider: str,
    payload: ProviderRotateRequest,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin"])),
):
    env_var = PROVIDER_ENV_ALLOWLIST.get(provider)
    if not env_var:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Unsupported provider: not allowlisted for key rotation.",
        )

    clean_key = payload.api_key.strip()
    if len(clean_key) < 12 or any(ch in clean_key for ch in ("\r", "\n", " ", "\t")):
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Invalid API key input: must be at least 12 characters with no whitespace.",
        )

    mfa_enabled, mfa_secret, _ = user_auth_store.get_admin_mfa_material(session.admin.id)
    if mfa_enabled:
        if not payload.mfa_code:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="MFA required: provide your 6-digit authenticator code.",
            )
        if not mfa_secret or not verify_totp_code(mfa_secret, payload.mfa_code):
            audit_admin_action(
                request,
                session,
                action="provider.key_rotate_denied",
                target_entity=provider,
                summary=f"Invalid MFA code while rotating {env_var}",
                success=False,
            )
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid MFA code.",
            )

    env_path = _get_env_file_path()
    bak_path: Optional[Path] = None
    tmp_path = env_path.with_suffix(".env.tmp")
    previous_in_memory = getattr(settings, f"_{env_var}", "")

    try:
        if env_path.exists():
            bak_path = env_path.with_name(f".env.bak.{int(time.time())}")
            shutil.copy2(env_path, bak_path)
            os.chmod(bak_path, 0o600)
            lines = env_path.read_text(encoding="utf-8").splitlines()
        else:
            env_path.parent.mkdir(parents=True, exist_ok=True)
            lines = []

        new_lines = []
        replaced = False
        for line in lines:
            if line.startswith(f"{env_var}="):
                new_lines.append(f"{env_var}={clean_key}")
                replaced = True
            else:
                new_lines.append(line)
        if not replaced:
            new_lines.append(f"{env_var}={clean_key}")

        tmp_path.write_text("\n".join(new_lines) + "\n", encoding="utf-8")
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, env_path)
        setattr(settings, f"_{env_var}", clean_key)
    except Exception as exc:
        setattr(settings, f"_{env_var}", previous_in_memory)
        try:
            if tmp_path.exists():
                tmp_path.unlink(missing_ok=True)
            if bak_path and bak_path.exists():
                shutil.copy2(bak_path, env_path)
                os.chmod(env_path, 0o600)
        except OSError:
            pass
        audit_admin_action(
            request,
            session,
            action="provider.key_rotate_failed",
            target_entity=provider,
            summary=f"Configuration write failure for {env_var}: {type(exc).__name__}",
            success=False,
        )
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Configuration write failure ({type(exc).__name__}); previous configuration preserved.",
        )

    audit_admin_action(
        request,
        session,
        action="provider.key_rotated",
        target_entity=provider,
        summary=f"Rotated {env_var} atomically (masked: {_mask_secret(clean_key)})",
    )
    return {"rotated": True, "provider": provider, "masked_key": _mask_secret(clean_key)}


# ------------------------------------------------------------------
# Module 5 & 6: Usage, Costs & Pricing
# ------------------------------------------------------------------
@router.get("/usage/summary")
async def usage_summary(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    totals = analytics_store.query(
        """
        SELECT COUNT(*) AS total_requests,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS successful,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS failed,
               SUM(is_429) AS rate_limit_429,
               SUM(is_403) AS forbidden_403,
               SUM(is_timeout) AS timeouts,
               COALESCE(AVG(duration_ms), 0) AS avg_latency_ms,
               COALESCE(SUM(input_tokens), 0) AS total_input_tokens,
               COALESCE(SUM(output_tokens), 0) AS total_output_tokens,
               COALESCE(SUM(audio_seconds), 0) AS total_audio_seconds
        FROM api_usage_events WHERE request_ts >= ?
        """,
        (since,),
    )[0]
    return totals


@router.get("/usage/events")
async def usage_events(
    provider: Optional[str] = Query(default=None),
    limit: int = Query(default=100, ge=1, le=500),
    session: AdminSessionRecord = Depends(require_admin()),
):
    if provider:
        return analytics_store.query(
            "SELECT * FROM api_usage_events WHERE provider = ? ORDER BY request_ts DESC LIMIT ?",
            (provider, limit),
        )
    return analytics_store.query(
        "SELECT * FROM api_usage_events ORDER BY request_ts DESC LIMIT ?",
        (limit,),
    )


@router.get("/usage/providers")
async def usage_by_provider(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    return analytics_store.query(
        """
        SELECT provider,
               COUNT(*) AS requests,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS successful,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS failed,
               SUM(is_429) AS rate_limit_429,
               SUM(is_403) AS forbidden_403,
               SUM(is_timeout) AS timeouts,
               COALESCE(AVG(duration_ms), 0) AS avg_latency_ms,
               SUM(input_tokens) AS input_tokens,
               SUM(output_tokens) AS output_tokens
        FROM api_usage_events WHERE request_ts >= ?
        GROUP BY provider ORDER BY requests DESC
        """,
        (since,),
    )


@router.get("/usage/models")
async def usage_by_model(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    return analytics_store.query(
        """
        SELECT provider, COALESCE(model, 'unspecified') AS model,
               COUNT(*) AS requests,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS successful,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS failed,
               COALESCE(AVG(duration_ms), 0) AS avg_latency_ms,
               SUM(input_tokens) AS input_tokens,
               SUM(output_tokens) AS output_tokens
        FROM api_usage_events WHERE request_ts >= ?
        GROUP BY provider, model ORDER BY requests DESC
        """,
        (since,),
    )


@router.get("/usage/users/{user_id}")
async def usage_for_user(user_id: str, session: AdminSessionRecord = Depends(require_admin())):
    return analytics_store.query(
        "SELECT * FROM api_usage_events WHERE user_id = ? ORDER BY request_ts DESC LIMIT 200",
        (user_id,),
    )


@router.get("/costs/summary")
async def costs_summary(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    cfg = _get_currency_settings()
    pricing_map = _compute_cost_map()
    events = analytics_store.query(
        "SELECT provider, model, user_id, request_ts, input_tokens, output_tokens, cached_tokens, audio_seconds FROM api_usage_events WHERE request_ts >= ?",
        (since,),
    )
    total = 0.0
    priced_events = 0
    unpriced_events = 0
    daily: Dict[str, float] = {}
    for ev in events:
        c = _estimate_event_cost_usd(ev, pricing_map, cfg["usd_to_inr_rate"])
        if c is None:
            unpriced_events += 1
        else:
            priced_events += 1
            val = c * cfg["usd_to_inr_rate"] if cfg["display_currency"] == "INR" else c
            total += val
            day = time.strftime("%Y-%m-%d", time.gmtime(ev["request_ts"]))
            daily[day] = daily.get(day, 0.0) + val

    return {
        "currency": cfg["display_currency"],
        "estimated_total": round(total, 6) if priced_events > 0 else None,
        "priced_events": priced_events,
        "unpriced_events": unpriced_events,
        "status_message": None if priced_events > 0 else "Cost unavailable — pricing not configured.",
        "daily": [{"day": k, "estimated_cost": round(v, 6)} for k, v in sorted(daily.items())],
    }


@router.get("/costs/breakdown")
async def costs_breakdown(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    cfg = _get_currency_settings()
    pricing_map = _compute_cost_map()
    events = analytics_store.query(
        "SELECT provider, COALESCE(model, 'unspecified') AS model, user_id, input_tokens, output_tokens, cached_tokens, audio_seconds FROM api_usage_events WHERE request_ts >= ?",
        (since,),
    )
    by_model: Dict[tuple, Dict[str, Any]] = {}
    for ev in events:
        key = (ev["provider"], ev["model"])
        entry = by_model.setdefault(
            key,
            {"provider": ev["provider"], "model": ev["model"], "requests": 0, "estimated_cost": 0.0, "priced": False},
        )
        entry["requests"] += 1
        c = _estimate_event_cost_usd(ev, pricing_map, cfg["usd_to_inr_rate"])
        if c is not None:
            entry["priced"] = True
            entry["estimated_cost"] += c * cfg["usd_to_inr_rate"] if cfg["display_currency"] == "INR" else c
    return {"currency": cfg["display_currency"], "items": list(by_model.values())}


@router.get("/pricing")
async def get_pricing(session: AdminSessionRecord = Depends(require_admin())):
    return analytics_store.query("SELECT * FROM model_pricing ORDER BY provider, model, effective_from DESC")


@router.put("/pricing/{provider}/{model:path}")
async def upsert_pricing(
    provider: str,
    model: str,
    payload: PricingPutRequest,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"])),
):
    now = int(time.time())
    pid = f"prc_{provider}_{model}".replace("/", "_")[:64]
    analytics_store.execute_write(
        """
        INSERT INTO model_pricing (
            id, provider, model, input_price_per_million, output_price_per_million,
            cached_input_price_per_million, audio_price_per_unit, currency, effective_from, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(provider, model, effective_from) DO UPDATE SET
            input_price_per_million = excluded.input_price_per_million,
            output_price_per_million = excluded.output_price_per_million,
            cached_input_price_per_million = excluded.cached_input_price_per_million,
            audio_price_per_unit = excluded.audio_price_per_unit,
            currency = excluded.currency,
            updated_at = excluded.updated_at
        """,
        (
            pid,
            provider,
            model,
            payload.input_price_per_million,
            payload.output_price_per_million,
            payload.cached_input_price_per_million,
            payload.audio_price_per_unit,
            payload.currency,
            now,
            now,
        ),
    )
    audit_admin_action(
        request,
        session,
        action="pricing.upsert",
        target_entity=f"{provider}:{model}",
        summary=f"Updated {payload.currency} pricing for {provider}/{model}",
    )
    return {"updated": True, "provider": provider, "model": model}


# ------------------------------------------------------------------
# Module 7: AI Model Management
# ------------------------------------------------------------------
@router.get("/models")
async def list_models(session: AdminSessionRecord = Depends(require_admin())):
    configs = analytics_store.query("SELECT * FROM model_configs ORDER BY provider, model_id")
    stats = analytics_store.query(
        """
        SELECT provider, model, COUNT(*) AS requests,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS errors,
               MAX(completion_ts) AS last_used_at
        FROM api_usage_events WHERE model IS NOT NULL
        GROUP BY provider, model
        """
    )
    smap = {(r["provider"], r["model"]): r for r in stats}
    for c in configs:
        st = smap.get((c["provider"], c["model_id"]), {})
        c["requests"] = int(st.get("requests") or 0)
        c["errors"] = int(st.get("errors") or 0)
        c["last_used_at"] = st.get("last_used_at")
    return configs


@router.patch("/models/{model_id}")
async def patch_model(
    model_id: str,
    payload: ModelPatchRequest,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"])),
):
    rows = analytics_store.query("SELECT * FROM model_configs WHERE id = ?", (model_id,))
    if not rows:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Model configuration not found.")
    m = rows[0]
    now = int(time.time())
    if payload.is_active is not None:
        analytics_store.execute_write(
            "UPDATE model_configs SET is_active = ?, updated_at = ?, updated_by = ? WHERE id = ?",
            (1 if payload.is_active else 0, now, session.admin.id, model_id),
        )
    if payload.is_default:
        analytics_store.execute_write(
            "UPDATE model_configs SET is_default = 0 WHERE provider = ?",
            (m["provider"],),
        )
        analytics_store.execute_write(
            "UPDATE model_configs SET is_default = 1, updated_at = ?, updated_by = ? WHERE id = ?",
            (now, session.admin.id, model_id),
        )
        if m["provider"] == "groq":
            settings.GROQ_MODEL = m["model_id"]
        elif m["provider"] == "gemini_live":
            settings.GEMINI_LIVE_MODEL = m["model_id"]

    audit_admin_action(
        request,
        session,
        action="model.update",
        target_entity=model_id,
        summary=f"Updated model config (is_active={payload.is_active}, is_default={payload.is_default})",
    )
    return {"updated": True}


# ------------------------------------------------------------------
# Module 8 & 9: Voice Analytics & Web Search Analytics
# ------------------------------------------------------------------
@router.get("/voice/summary")
async def voice_summary(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    summary = analytics_store.query(
        """
        SELECT COUNT(*) AS total_sessions,
               COALESCE(SUM(duration_seconds), 0) AS total_duration_seconds,
               COALESCE(AVG(duration_seconds), 0) AS avg_duration_seconds,
               SUM(CASE WHEN connected_ok = 1 THEN 1 ELSE 0 END) AS connected_success,
               SUM(CASE WHEN connected_ok = 0 THEN 1 ELSE 0 END) AS failures,
               SUM(reconnect_count) AS reconnects,
               SUM(barge_in_count) AS barge_ins,
               SUM(asr_used) AS asr_sessions,
               SUM(tts_used) AS tts_sessions
        FROM voice_session_events WHERE started_at >= ?
        """,
        (since,),
    )[0]
    by_provider = analytics_store.query(
        "SELECT provider, COALESCE(model, 'unspecified') AS model, COUNT(*) AS sessions, SUM(CASE WHEN connected_ok = 1 THEN 1 ELSE 0 END) AS ok FROM voice_session_events WHERE started_at >= ? GROUP BY provider, model",
        (since,),
    )
    return {"summary": summary, "by_provider": by_provider}


@router.get("/voice/sessions")
async def voice_sessions(
    limit: int = Query(default=100, ge=1, le=500),
    session: AdminSessionRecord = Depends(require_admin()),
):
    return analytics_store.query(
        "SELECT * FROM voice_session_events ORDER BY started_at DESC LIMIT ?",
        (limit,),
    )


@router.get("/search/summary")
async def search_summary(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    summary = analytics_store.query(
        """
        SELECT COUNT(*) AS total_requests,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS successful,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS failed,
               SUM(is_429) AS rate_limit_429,
               SUM(is_403) AS forbidden_403,
               SUM(is_timeout) AS timeouts,
               COALESCE(AVG(latency_ms), 0) AS avg_latency_ms
        FROM search_events WHERE created_at >= ?
        """,
        (since,),
    )[0]
    recent = analytics_store.query(
        "SELECT * FROM search_events WHERE created_at >= ? ORDER BY created_at DESC LIMIT 100",
        (since,),
    )
    return {"summary": summary, "recent": recent}


@router.get("/search/providers")
async def search_providers(
    days: int = Query(default=30, ge=1, le=365),
    session: AdminSessionRecord = Depends(require_admin()),
):
    since = int(time.time()) - days * 86400
    return analytics_store.query(
        """
        SELECT provider_used AS provider,
               COUNT(*) AS requests,
               SUM(CASE WHEN success = 1 THEN 1 ELSE 0 END) AS successful,
               SUM(CASE WHEN success = 0 THEN 1 ELSE 0 END) AS failed,
               SUM(is_429) AS rate_limit_429,
               SUM(is_403) AS forbidden_403,
               COALESCE(AVG(latency_ms), 0) AS avg_latency_ms
        FROM search_events WHERE created_at >= ?
        GROUP BY provider_used ORDER BY requests DESC
        """,
        (since,),
    )


# ------------------------------------------------------------------
# Module 11, 12 & Settings: System Monitoring, Audit Logs & Settings
# ------------------------------------------------------------------
@router.get("/system/health")
async def system_health(session: AdminSessionRecord = Depends(require_admin())):
    cert_path = Path("/etc/letsencrypt/live/144.24.6.169/fullchain.pem")
    try:
        tls_cert_present = cert_path.exists()
    except OSError:
        tls_cert_present = False
    return {
        "fastapi": "ok",
        "environment": settings.ENV,
        "tls_cert_present": tls_cert_present,
        "providers": {
            "gemini": settings.is_gemini_configured(),
            "groq": settings.is_groq_configured(),
            "assemblyai": settings.is_api_key_configured(),
        },
    }


@router.get("/system/resources")
async def system_resources(session: AdminSessionRecord = Depends(require_admin())):
    disk = shutil.disk_usage(str(Path(__file__).resolve().parent))
    mem_total_kb = None
    mem_avail_kb = None
    meminfo = Path("/proc/meminfo")
    if meminfo.exists():
        for line in meminfo.read_text().splitlines():
            if line.startswith("MemTotal:"):
                mem_total_kb = int(line.split()[1])
            elif line.startswith("MemAvailable:"):
                mem_avail_kb = int(line.split()[1])
    load_avg = os.getloadavg() if hasattr(os, "getloadavg") else None
    return {
        "platform": platform.platform(),
        "cpu_count": os.cpu_count(),
        "load_avg": load_avg,
        "mem_total_kb": mem_total_kb,
        "mem_available_kb": mem_avail_kb,
        "disk_total_bytes": disk.total,
        "disk_free_bytes": disk.free,
        "disk_used_bytes": disk.used,
    }


@router.get("/system/databases")
async def system_databases(session: AdminSessionRecord = Depends(require_admin())):
    data_dir = Path(__file__).resolve().parent.parent.parent / "data"
    dbs = []
    for name in ("calio_users.db", "tenant_memories.db", "calio_analytics.db"):
        p = data_dir / name
        integrity = "missing"
        size = 0
        if p.exists():
            size = p.stat().st_size
            try:
                with sqlite3.connect(str(p), timeout=3.0) as conn:
                    integrity = conn.execute("PRAGMA integrity_check;").fetchone()[0]
            except Exception as exc:
                integrity = f"error: {type(exc).__name__}"
        dbs.append({"name": name, "exists": p.exists(), "size_bytes": size, "integrity": integrity})
    return {"databases": dbs}


@router.get("/audit-logs")
async def list_audit_logs(
    action: Optional[str] = Query(default=None),
    limit: int = Query(default=100, ge=1, le=500),
    session: AdminSessionRecord = Depends(require_admin()),
):
    if action:
        return analytics_store.query(
            "SELECT * FROM admin_audit_logs WHERE action LIKE ? ORDER BY created_at DESC LIMIT ?",
            (f"%{action}%", limit),
        )
    return analytics_store.query(
        "SELECT * FROM admin_audit_logs ORDER BY created_at DESC LIMIT ?",
        (limit,),
    )


@router.get("/settings")
async def get_admin_settings(session: AdminSessionRecord = Depends(require_admin())):
    return _get_currency_settings()


@router.put("/settings")
async def update_admin_settings(
    payload: SettingsUpdateRequest,
    request: Request,
    session: AdminSessionRecord = Depends(require_admin(["super_admin", "admin"])),
):
    now = int(time.time())
    if payload.display_currency is not None:
        analytics_store.execute_write(
            "INSERT INTO system_settings (key, value, updated_at) VALUES ('display_currency', ?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
            (payload.display_currency, now),
        )
    if payload.usd_to_inr_rate is not None:
        analytics_store.execute_write(
            "INSERT INTO system_settings (key, value, updated_at) VALUES ('usd_to_inr_rate', ?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
            (str(payload.usd_to_inr_rate), now),
        )
    if payload.retention_days is not None:
        analytics_store.execute_write(
            "INSERT INTO system_settings (key, value, updated_at) VALUES ('retention_days', ?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
            (str(payload.retention_days), now),
        )
        analytics_store.prune_expired_events(payload.retention_days)
    audit_admin_action(
        request,
        session,
        action="settings.update",
        target_entity="system_settings",
        summary="Updated system currency/retention settings",
    )
    return _get_currency_settings()
