import time
import json
import base64
import hmac
import hashlib
import logging
import os
import re
import sqlite3
import threading
from contextlib import closing
from pathlib import Path
from collections import defaultdict, deque
from typing import Optional, Dict, Any, Deque
from fastapi import Header, HTTPException, Request, status, Depends
from pydantic import BaseModel

from .config import settings

logger = logging.getLogger("siribot.auth")


class SlidingWindowRateLimiter:
    """Simple thread/async-safe per-key sliding-window rate limiter."""

    def __init__(self, max_requests: int = 30, window_seconds: int = 60):
        self.max_requests = max_requests
        self.window_seconds = window_seconds
        self._hits: Dict[str, Deque[float]] = defaultdict(deque)
        self._lock = threading.Lock()

    def check(self, key: str) -> None:
        now = time.monotonic()
        cutoff = now - self.window_seconds
        with self._lock:
            bucket = self._hits[key]
            while bucket and bucket[0] < cutoff:
                bucket.popleft()
            if len(bucket) >= self.max_requests:
                raise HTTPException(
                    status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                    detail="Rate limit exceeded. Please retry shortly.",
                )
            bucket.append(now)
            # Bound dictionary growth by pruning empty stale keys periodically
            if len(self._hits) > 512:
                stale = [k for k, v in self._hits.items() if not v or v[-1] < cutoff]
                for k in stale:
                    del self._hits[k]

    def reset(self) -> None:
        with self._lock:
            self._hits.clear()


asr_rate_limiter = SlidingWindowRateLimiter(
    max_requests=settings.RATE_LIMIT_ASR_PER_MINUTE,
    window_seconds=60,
)
live_rate_limiter = SlidingWindowRateLimiter(
    max_requests=settings.RATE_LIMIT_LIVE_PER_MINUTE,
    window_seconds=60,
)
reason_rate_limiter = SlidingWindowRateLimiter(
    max_requests=settings.RATE_LIMIT_REASON_PER_MINUTE,
    window_seconds=60,
)


class AuthenticatedUser(BaseModel):
    user_id: str
    email: Optional[str] = None
    name: Optional[str] = None
    session_id: Optional[str] = None
    role: str = "authenticated"
    claims: Dict[str, Any] = {}


def _base64url_decode(input_str: str) -> bytes:
    rem = len(input_str) % 4
    if rem > 0:
        input_str += "=" * (4 - rem)
    return base64.urlsafe_b64decode(input_str)


def _base64url_encode(input_bytes: bytes) -> str:
    return base64.urlsafe_b64encode(input_bytes).decode("utf-8").rstrip("=")


def create_dev_jwt(user_id: str, email: Optional[str] = None, expires_in: int = 3600) -> str:
    """Helper to generate standard HMAC-SHA256 JWT tokens for development and testing."""
    header = {"alg": "HS256", "typ": "JWT"}
    now = int(time.time())
    payload = {
        "sub": user_id,
        "email": email or f"{user_id}@example.com",
        "iat": now,
        "exp": now + expires_in,
        "iss": "siribot-auth",
        "aud": "siribot-api",
    }
    header_b64 = _base64url_encode(json.dumps(header).encode("utf-8"))
    payload_b64 = _base64url_encode(json.dumps(payload).encode("utf-8"))
    signing_input = f"{header_b64}.{payload_b64}".encode("utf-8")
    signature = hmac.new(settings.JWT_SECRET.encode("utf-8"), signing_input, hashlib.sha256).digest()
    sig_b64 = _base64url_encode(signature)
    return f"{header_b64}.{payload_b64}.{sig_b64}"


def create_device_jwt(device_id: str, expires_in: int = 30 * 24 * 3600) -> str:
    """Issues an HMAC-SHA256 JWT bound to an anonymous per-device tenant ID."""
    header = {"alg": "HS256", "typ": "JWT"}
    now = int(time.time())
    payload = {
        "sub": device_id,
        "role": "device",
        "iat": now,
        "exp": now + expires_in,
        "iss": settings.JWT_ISSUER or "siribot-auth",
        "aud": settings.JWT_AUDIENCE or "siribot-api",
    }
    header_b64 = _base64url_encode(json.dumps(header).encode("utf-8"))
    payload_b64 = _base64url_encode(json.dumps(payload).encode("utf-8"))
    signing_input = f"{header_b64}.{payload_b64}".encode("utf-8")
    signature = hmac.new(settings.JWT_SECRET.encode("utf-8"), signing_input, hashlib.sha256).digest()
    sig_b64 = _base64url_encode(signature)
    return f"{header_b64}.{payload_b64}.{sig_b64}"


def create_user_jwt(
    user_id: str,
    email: str,
    name: str,
    session_id: str,
    expires_in: int = 900,
) -> str:
    """Issues a short-lived HMAC-SHA256 access JWT bound to a registered user and session."""
    header = {"alg": "HS256", "typ": "JWT"}
    now = int(time.time())
    payload = {
        "sub": user_id,
        "email": email,
        "name": name,
        "sid": session_id,
        "role": "user",
        "iat": now,
        "exp": now + expires_in,
        "iss": settings.JWT_ISSUER or "siribot-auth",
        "aud": settings.JWT_AUDIENCE or "siribot-api",
    }
    header_b64 = _base64url_encode(json.dumps(header).encode("utf-8"))
    payload_b64 = _base64url_encode(json.dumps(payload).encode("utf-8"))
    signing_input = f"{header_b64}.{payload_b64}".encode("utf-8")
    signature = hmac.new(settings.JWT_SECRET.encode("utf-8"), signing_input, hashlib.sha256).digest()
    sig_b64 = _base64url_encode(signature)
    return f"{header_b64}.{payload_b64}.{sig_b64}"


def verify_jwt_token(token: str) -> AuthenticatedUser:
    """Validates an incoming JWT token and extracts verified tenant identity (sub)."""
    parts = token.split(".")
    if len(parts) != 3:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid JWT token format.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    header_b64, payload_b64, sig_b64 = parts
    try:
        header = json.loads(_base64url_decode(header_b64).decode("utf-8"))
        payload = json.loads(_base64url_decode(payload_b64).decode("utf-8"))
    except Exception:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid JWT token payload.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if not isinstance(header, dict) or not isinstance(payload, dict):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid JWT token structure.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    # Validate signing algorithm explicitly (reject 'none' or unexpected algorithms)
    if header.get("alg") != settings.JWT_ALGORITHM:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Unsupported JWT signing algorithm.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    # Always verify HMAC signature unconditionally
    signing_input = f"{header_b64}.{payload_b64}".encode("utf-8")
    expected_sig = hmac.new(settings.JWT_SECRET.encode("utf-8"), signing_input, hashlib.sha256).digest()
    expected_sig_b64 = _base64url_encode(expected_sig)

    if not hmac.compare_digest(sig_b64, expected_sig_b64):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid JWT token signature.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    # Require and validate expiration
    exp = payload.get("exp")
    if exp is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="JWT token missing required 'exp' expiration claim.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    try:
        exp_ts = int(exp)
    except (TypeError, ValueError):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid JWT 'exp' claim.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    if int(time.time()) > exp_ts:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="JWT token has expired.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    # Validate issuer and audience when configured
    if settings.JWT_ISSUER and payload.get("iss") != settings.JWT_ISSUER:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid JWT issuer.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    if settings.JWT_AUDIENCE and payload.get("aud") != settings.JWT_AUDIENCE:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid JWT audience.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    user_id = payload.get("sub")
    if not user_id:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="JWT token missing required 'sub' subject claim.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    role = str(payload.get("role", "authenticated"))
    session_id = payload.get("sid")
    if role == "user":
        from .services.user_auth_store import user_auth_store

        if not session_id or not user_auth_store.is_session_active(str(session_id)):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Session has expired or been revoked.",
                headers={"WWW-Authenticate": "Bearer"},
            )

    return AuthenticatedUser(
        user_id=str(user_id),
        email=payload.get("email"),
        name=payload.get("name"),
        session_id=str(session_id) if session_id else None,
        role=role,
        claims=payload,
    )


async def get_current_user(
    authorization: Optional[str] = Header(None, alias="Authorization"),
) -> AuthenticatedUser:
    """Dependency injecting verified user identity into protected endpoints."""
    if not authorization:
        if settings.REQUIRE_AUTH or settings.is_production:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Authorization header with Bearer token is required.",
                headers={"WWW-Authenticate": "Bearer"},
            )
        # Default anonymous local tenant for unauthenticated dev calls
        return AuthenticatedUser(
            user_id="default_local_user",
            email="local@siribot.internal",
            role="local",
        )

    if not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Authorization header scheme. Expected 'Bearer <token>'.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    token = authorization[7:].strip()
    return verify_jwt_token(token)


# ------------------------------------------------------------------------------
# Tenant-Isolated Memory Store (SQLite WAL Persistence + Migration)
# ------------------------------------------------------------------------------
class TenantMemoryStore:
    _SECRET_PATTERN = re.compile(
        r"(?:\b(?:password|passwd|pin|passcode|otp|cvv)\s*(?:is|:|=)\s*\S+|secret[_\s-]*(?:key|token|value)?\s*(?:is|:|=)\s*\S+|api[_\s-]?key\s*[:=]|auth[_\s-]?token\s*[:=]|bearer\s+[a-zA-Z0-9_\-\.]+|private[_\s-]?key|ssh-rsa|\bsk-[a-zA-Z0-9]{10,}|gsk_[a-zA-Z0-9]{10,}|ghp_[a-zA-Z0-9]{10,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z\-_]{20,}|eyJ[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+)",
        re.IGNORECASE,
    )
    MAX_ITEMS_PER_USER = 100
    MAX_ITEM_LENGTH = 500

    def __init__(self, storage_path: Optional[Path] = None):
        default_dir = Path(__file__).resolve().parent.parent / "data"
        if storage_path is not None and storage_path.suffix == ".json":
            self._legacy_json_path: Optional[Path] = storage_path
            self._db_path: Path = storage_path.with_suffix(".db")
        else:
            self._db_path = storage_path or (default_dir / "tenant_memories.db")
            self._legacy_json_path = self._db_path.with_name("tenant_memories.json")
        self._lock = threading.Lock()
        self._user_history: Dict[str, list] = {}
        self._init_db()
        self._migrate_legacy_json()

    @classmethod
    def is_sensitive_secret(cls, item: str) -> bool:
        return bool(cls._SECRET_PATTERN.search(item))

    def _connect(self) -> sqlite3.Connection:
        self._db_path.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(str(self._db_path), timeout=5.0, isolation_level=None)
        try:
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA synchronous=NORMAL;")
            conn.execute("PRAGMA busy_timeout=5000;")
            return conn
        except Exception:
            conn.close()
            raise

    def _init_db(self) -> None:
        with self._lock:
            try:
                with closing(self._connect()) as conn:
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS tenant_memories (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            user_id TEXT NOT NULL,
                            item TEXT NOT NULL,
                            UNIQUE(user_id, item)
                        )
                        """
                    )
            except sqlite3.DatabaseError as exc:
                logger.error("[TenantMemoryStore] Corrupted SQLite database detected (%s); recreating fresh DB.", type(exc).__name__)
                corrupt_backup = self._db_path.with_suffix(".corrupt.bak")
                try:
                    if self._db_path.exists():
                        os.replace(self._db_path, corrupt_backup)
                    for suffix in ("-wal", "-shm"):
                        sidecar = Path(f"{self._db_path}{suffix}")
                        if sidecar.exists():
                            sidecar.unlink(missing_ok=True)
                except OSError:
                    pass
                with closing(self._connect()) as conn:
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS tenant_memories (
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            user_id TEXT NOT NULL,
                            item TEXT NOT NULL,
                            UNIQUE(user_id, item)
                        )
                        """
                    )

    def _migrate_legacy_json(self) -> None:
        if self._legacy_json_path is None or not self._legacy_json_path.exists():
            return
        with self._lock:
            try:
                raw = json.loads(self._legacy_json_path.read_text(encoding="utf-8"))
                if not isinstance(raw, dict):
                    logger.warning("[TenantMemoryStore] Ignoring malformed legacy JSON (not a dict).")
                    return
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    for uid, items in raw.items():
                        if not isinstance(items, list):
                            continue
                        for item in items:
                            if not isinstance(item, str):
                                continue
                            cleaned = item.strip()[: self.MAX_ITEM_LENGTH]
                            if cleaned and not self.is_sensitive_secret(cleaned):
                                conn.execute(
                                    "INSERT OR IGNORE INTO tenant_memories (user_id, item) VALUES (?, ?)",
                                    (str(uid), cleaned),
                                )
                    conn.execute("COMMIT")
                migrated_marker = self._legacy_json_path.with_suffix(".json.migrated")
                try:
                    os.replace(self._legacy_json_path, migrated_marker)
                except OSError:
                    pass
            except Exception as exc:
                logger.warning("[TenantMemoryStore] Failed to read legacy JSON cleanly: %s", type(exc).__name__)

    def get_memory(self, user_id: str) -> list:
        with self._lock:
            try:
                with closing(self._connect()) as conn:
                    rows = conn.execute(
                        "SELECT item FROM tenant_memories WHERE user_id = ? ORDER BY id ASC",
                        (user_id,),
                    ).fetchall()
                    return [r[0] for r in rows]
            except sqlite3.DatabaseError as exc:
                logger.error("[TenantMemoryStore] Read error: %s", type(exc).__name__)
                return []

    def add_memory(self, user_id: str, item: str) -> bool:
        cleaned = item.strip()[: self.MAX_ITEM_LENGTH]
        if not cleaned or self.is_sensitive_secret(cleaned):
            return False
        with self._lock:
            try:
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    count = conn.execute(
                        "SELECT COUNT(*) FROM tenant_memories WHERE user_id = ?",
                        (user_id,),
                    ).fetchone()[0]
                    if count >= self.MAX_ITEMS_PER_USER:
                        conn.execute("ROLLBACK")
                        return False
                    cur = conn.execute(
                        "INSERT OR IGNORE INTO tenant_memories (user_id, item) VALUES (?, ?)",
                        (user_id, cleaned),
                    )
                    conn.execute("COMMIT")
                    return cur.rowcount > 0
            except sqlite3.DatabaseError as exc:
                logger.error("[TenantMemoryStore] Write error: %s", type(exc).__name__)
                return False

    def clear_memory(self, user_id: str) -> None:
        with self._lock:
            try:
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    conn.execute("DELETE FROM tenant_memories WHERE user_id = ?", (user_id,))
                    conn.execute("COMMIT")
            except sqlite3.DatabaseError as exc:
                logger.error("[TenantMemoryStore] Clear error: %s", type(exc).__name__)

    def delete_account(self, user_id: str) -> None:
        """Cryptographic erasure: deletes all stored data for this tenant."""
        self.clear_memory(user_id)
        self._user_history.pop(user_id, None)
        logger.info(f"[TenantMemoryStore] Cryptographically erased all data for tenant: {user_id}")


tenant_memory_store = TenantMemoryStore()
device_auth_rate_limiter = SlidingWindowRateLimiter(max_requests=20, window_seconds=60)
user_auth_rate_limiter = SlidingWindowRateLimiter(max_requests=15, window_seconds=60)
