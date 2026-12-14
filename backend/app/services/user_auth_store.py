import hashlib
import logging
import secrets
import sqlite3
import threading
import time
import uuid
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Tuple

from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerificationError, VerifyMismatchError

logger = logging.getLogger("siribot.auth.store")

DEFAULT_REFRESH_TTL_SECONDS = 30 * 24 * 3600


class DuplicateEmailError(Exception):
    """Raised when attempting to register an already-registered email address."""


@dataclass(frozen=True)
class UserRecord:
    id: str
    name: str
    email: str
    is_active: bool
    created_at: int


@dataclass(frozen=True)
class SessionRotationResult:
    session_id: str
    user: UserRecord
    refresh_token: str
    expires_at: int


def normalize_email(email: str) -> str:
    return (email or "").strip().lower()


def hash_refresh_token(refresh_token: str) -> str:
    return hashlib.sha256(refresh_token.encode("utf-8")).hexdigest()


class UserAuthStore:
    """SQLite WAL-backed user account and revocable refresh-session store."""

    def __init__(self, db_path: Optional[Path] = None):
        default_dir = Path(__file__).resolve().parent.parent.parent / "data"
        self._db_path = db_path or (default_dir / "calio_users.db")
        self._lock = threading.Lock()
        self._hasher = PasswordHasher()
        self._init_db()

    def _connect(self) -> sqlite3.Connection:
        self._db_path.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(str(self._db_path), timeout=5.0, isolation_level=None)
        conn.row_factory = sqlite3.Row
        try:
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA synchronous=NORMAL;")
            conn.execute("PRAGMA busy_timeout=5000;")
            conn.execute("PRAGMA foreign_keys=ON;")
            return conn
        except Exception:
            conn.close()
            raise

    def _init_db(self) -> None:
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS users (
                            id TEXT PRIMARY KEY,
                            name TEXT NOT NULL,
                            email TEXT NOT NULL UNIQUE,
                            password_hash TEXT NOT NULL,
                            is_active INTEGER NOT NULL DEFAULT 1,
                            created_at INTEGER NOT NULL,
                            updated_at INTEGER NOT NULL
                        )
                        """
                    )
                    conn.execute(
                        "CREATE UNIQUE INDEX IF NOT EXISTS idx_users_email ON users(email)"
                    )
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS refresh_sessions (
                            id TEXT PRIMARY KEY,
                            user_id TEXT NOT NULL,
                            token_hash TEXT NOT NULL UNIQUE,
                            device_id TEXT,
                            expires_at INTEGER NOT NULL,
                            revoked_at INTEGER,
                            created_at INTEGER NOT NULL,
                            last_used_at INTEGER NOT NULL,
                            FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
                        )
                        """
                    )
                    conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_sessions_user_id ON refresh_sessions(user_id)"
                    )
                    conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_sessions_expires_at ON refresh_sessions(expires_at)"
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def create_user(self, name: str, email: str, password: str) -> UserRecord:
        clean_name = (name or "").strip()
        clean_email = normalize_email(email)
        if not clean_name:
            raise ValueError("Name is required.")
        if not clean_email or "@" not in clean_email:
            raise ValueError("A valid email address is required.")

        password_hash = self._hasher.hash(password)
        now = int(time.time())
        user_id = f"acct_{uuid.uuid4().hex[:16]}"

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    existing = conn.execute(
                        "SELECT id FROM users WHERE email = ?",
                        (clean_email,),
                    ).fetchone()
                    if existing is not None:
                        conn.execute("ROLLBACK")
                        raise DuplicateEmailError("An account with this email already exists.")

                    conn.execute(
                        """
                        INSERT INTO users (id, name, email, password_hash, is_active, created_at, updated_at)
                        VALUES (?, ?, ?, ?, 1, ?, ?)
                        """,
                        (user_id, clean_name, clean_email, password_hash, now, now),
                    )
                    conn.execute("COMMIT")
                except DuplicateEmailError:
                    raise
                except sqlite3.IntegrityError as exc:
                    conn.execute("ROLLBACK")
                    raise DuplicateEmailError("An account with this email already exists.") from exc
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

        return UserRecord(
            id=user_id,
            name=clean_name,
            email=clean_email,
            is_active=True,
            created_at=now,
        )

    def authenticate_user(self, email: str, password: str) -> Optional[UserRecord]:
        clean_email = normalize_email(email)
        if not clean_email or not password:
            return None

        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    """
                    SELECT id, name, email, password_hash, is_active, created_at
                    FROM users
                    WHERE email = ?
                    """,
                    (clean_email,),
                ).fetchone()

                if row is None or not bool(row["is_active"]):
                    return None

                try:
                    self._hasher.verify(row["password_hash"], password)
                except (VerifyMismatchError, VerificationError, InvalidHashError):
                    return None

                if self._hasher.check_needs_rehash(row["password_hash"]):
                    new_hash = self._hasher.hash(password)
                    now = int(time.time())
                    conn.execute("BEGIN IMMEDIATE")
                    try:
                        conn.execute(
                            "UPDATE users SET password_hash = ?, updated_at = ? WHERE id = ?",
                            (new_hash, now, row["id"]),
                        )
                        conn.execute("COMMIT")
                    except Exception:
                        conn.execute("ROLLBACK")

                return UserRecord(
                    id=row["id"],
                    name=row["name"],
                    email=row["email"],
                    is_active=bool(row["is_active"]),
                    created_at=int(row["created_at"]),
                )

    def get_user_by_id(self, user_id: str) -> Optional[UserRecord]:
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    "SELECT id, name, email, is_active, created_at FROM users WHERE id = ?",
                    (user_id,),
                ).fetchone()
                if row is None:
                    return None
                return UserRecord(
                    id=row["id"],
                    name=row["name"],
                    email=row["email"],
                    is_active=bool(row["is_active"]),
                    created_at=int(row["created_at"]),
                )

    def create_session(
        self,
        user_id: str,
        ttl_seconds: int = DEFAULT_REFRESH_TTL_SECONDS,
        device_id: Optional[str] = None,
    ) -> Tuple[str, str, int]:
        now = int(time.time())
        expires_at = now + ttl_seconds
        session_id = f"sess_{uuid.uuid4().hex[:16]}"
        refresh_token = secrets.token_urlsafe(32)
        token_hash = hash_refresh_token(refresh_token)

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        """
                        INSERT INTO refresh_sessions
                        (id, user_id, token_hash, device_id, expires_at, revoked_at, created_at, last_used_at)
                        VALUES (?, ?, ?, ?, ?, NULL, ?, ?)
                        """,
                        (session_id, user_id, token_hash, device_id, expires_at, now, now),
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

        return session_id, refresh_token, expires_at

    def rotate_session(
        self,
        refresh_token: str,
        ttl_seconds: int = DEFAULT_REFRESH_TTL_SECONDS,
    ) -> Optional[SessionRotationResult]:
        if not refresh_token or not refresh_token.strip():
            return None

        now = int(time.time())
        token_hash = hash_refresh_token(refresh_token.strip())
        new_refresh_token = secrets.token_urlsafe(32)
        new_token_hash = hash_refresh_token(new_refresh_token)
        new_expires_at = now + ttl_seconds

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    row = conn.execute(
                        """
                        SELECT
                            s.id AS session_id,
                            s.expires_at AS expires_at,
                            s.revoked_at AS revoked_at,
                            u.id AS user_id,
                            u.name AS name,
                            u.email AS email,
                            u.is_active AS is_active,
                            u.created_at AS created_at
                        FROM refresh_sessions s
                        JOIN users u ON u.id = s.user_id
                        WHERE s.token_hash = ?
                        """,
                        (token_hash,),
                    ).fetchone()

                    if row is None:
                        conn.execute("ROLLBACK")
                        return None
                    if row["revoked_at"] is not None or int(row["expires_at"]) <= now:
                        conn.execute("ROLLBACK")
                        return None
                    if not bool(row["is_active"]):
                        conn.execute("ROLLBACK")
                        return None

                    conn.execute(
                        """
                        UPDATE refresh_sessions
                        SET token_hash = ?, expires_at = ?, last_used_at = ?
                        WHERE id = ? AND revoked_at IS NULL
                        """,
                        (new_token_hash, new_expires_at, now, row["session_id"]),
                    )
                    conn.execute("COMMIT")
                    return SessionRotationResult(
                        session_id=row["session_id"],
                        user=UserRecord(
                            id=row["user_id"],
                            name=row["name"],
                            email=row["email"],
                            is_active=bool(row["is_active"]),
                            created_at=int(row["created_at"]),
                        ),
                        refresh_token=new_refresh_token,
                        expires_at=new_expires_at,
                    )
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def revoke_session(
        self,
        refresh_token: Optional[str] = None,
        session_id: Optional[str] = None,
    ) -> bool:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    if session_id:
                        cur = conn.execute(
                            """
                            UPDATE refresh_sessions
                            SET revoked_at = COALESCE(revoked_at, ?)
                            WHERE id = ?
                            """,
                            (now, session_id),
                        )
                    elif refresh_token:
                        cur = conn.execute(
                            """
                            UPDATE refresh_sessions
                            SET revoked_at = COALESCE(revoked_at, ?)
                            WHERE token_hash = ?
                            """,
                            (now, hash_refresh_token(refresh_token.strip())),
                        )
                    else:
                        conn.execute("ROLLBACK")
                        return False
                    conn.execute("COMMIT")
                    return cur.rowcount > 0
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def is_session_active(self, session_id: str) -> bool:
        if not session_id:
            return False
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    """
                    SELECT 1
                    FROM refresh_sessions s
                    JOIN users u ON u.id = s.user_id
                    WHERE s.id = ?
                      AND s.revoked_at IS NULL
                      AND s.expires_at > ?
                      AND u.is_active = 1
                    """,
                    (session_id, now),
                ).fetchone()
                return row is not None


user_auth_store = UserAuthStore()
