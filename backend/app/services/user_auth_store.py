import hashlib
import hmac
import json
import logging
import secrets
import sqlite3
import threading
import time
import uuid
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from argon2 import PasswordHasher
from argon2.exceptions import InvalidHashError, VerificationError, VerifyMismatchError

from ..config import settings

logger = logging.getLogger("siribot.auth.store")

DEFAULT_REFRESH_TTL_SECONDS = 30 * 24 * 3600
OTP_TTL_SECONDS = 10 * 60
OTP_MAX_ATTEMPTS = 5
OTP_RESEND_COOLDOWN_SECONDS = 60
OTP_MAX_RESENDS_PER_HOUR = 5


class DuplicateEmailError(Exception):
    """Raised when attempting to register an already-registered email address."""


class OtpInvalidError(Exception):
    """Raised when an OTP code does not match."""


class OtpExpiredError(Exception):
    """Raised when an OTP code is expired or missing."""


class OtpMaxAttemptsError(Exception):
    """Raised when an OTP challenge exceeds maximum verification attempts."""


class ResendCooldownError(Exception):
    def __init__(self, retry_after_seconds: int):
        super().__init__(f"Please wait {retry_after_seconds} seconds before requesting another code.")
        self.retry_after_seconds = retry_after_seconds


class ResendLimitError(Exception):
    """Raised when hourly resend quota is exceeded."""


class AccountLinkRequiredError(Exception):
    """Raised when an existing password account matches the Google email but is not yet linked."""


class GoogleIdentityConflictError(Exception):
    """Raised when a Google subject is already linked to a different CALIO user."""


class AccountNotFoundError(Exception):
    """Raised when Google sign-in is attempted for a non-existent account."""


def hash_email_otp(user_id: str, otp_code: str) -> str:
    msg = f"{user_id}:{(otp_code or '').strip()}".encode("utf-8")
    return hmac.new(settings.EMAIL_OTP_PEPPER.encode("utf-8"), msg, hashlib.sha256).hexdigest()


@dataclass(frozen=True)
class UserRecord:
    id: str
    name: str
    email: str
    is_active: bool
    created_at: int
    email_verified_at: Optional[int] = None

    @property
    def is_email_verified(self) -> bool:
        return self.email_verified_at is not None


@dataclass(frozen=True)
class SessionRotationResult:
    session_id: str
    user: UserRecord
    refresh_token: str
    expires_at: int


@dataclass(frozen=True)
class GoogleAuthOutcome:
    user: UserRecord
    is_new_user: bool
    needs_otp: bool


@dataclass(frozen=True)
class AdminRecord:
    id: str
    name: str
    email: str
    role: str
    is_active: bool
    mfa_enabled: bool
    created_at: int
    updated_at: int
    last_login_at: Optional[int]


@dataclass(frozen=True)
class AdminSessionRecord:
    session_id: str
    admin: AdminRecord
    expires_at: int
    created_at: int
    last_used_at: int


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
                    cols = {
                        row["name"]
                        for row in conn.execute("PRAGMA table_info(users)").fetchall()
                    }
                    if "last_login_at" not in cols:
                        conn.execute("ALTER TABLE users ADD COLUMN last_login_at INTEGER")
                    if "email_verified_at" not in cols:
                        conn.execute("ALTER TABLE users ADD COLUMN email_verified_at INTEGER")

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS email_verification_challenges (
                            id TEXT PRIMARY KEY,
                            user_id TEXT NOT NULL,
                            otp_hash TEXT NOT NULL,
                            expires_at INTEGER NOT NULL,
                            attempts INTEGER NOT NULL DEFAULT 0,
                            consumed_at INTEGER,
                            created_at INTEGER NOT NULL,
                            last_sent_at INTEGER NOT NULL,
                            FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
                        )
                        """
                    )
                    conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_otp_user_created ON email_verification_challenges(user_id, created_at)"
                    )
                    conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_otp_expires ON email_verification_challenges(expires_at)"
                    )

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS admin_accounts (
                            id TEXT PRIMARY KEY,
                            name TEXT NOT NULL,
                            email TEXT NOT NULL UNIQUE,
                            password_hash TEXT NOT NULL,
                            role TEXT NOT NULL DEFAULT 'admin',
                            is_active INTEGER NOT NULL DEFAULT 1,
                            mfa_enabled INTEGER NOT NULL DEFAULT 0,
                            mfa_secret TEXT,
                            recovery_codes_json TEXT,
                            created_at INTEGER NOT NULL,
                            updated_at INTEGER NOT NULL,
                            last_login_at INTEGER
                        )
                        """
                    )
                    conn.execute(
                        "CREATE UNIQUE INDEX IF NOT EXISTS idx_admin_email ON admin_accounts(email)"
                    )
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS admin_sessions (
                            id TEXT PRIMARY KEY,
                            admin_id TEXT NOT NULL,
                            session_token_hash TEXT NOT NULL UNIQUE,
                            csrf_token_hash TEXT NOT NULL,
                            ip_address TEXT,
                            user_agent TEXT,
                            expires_at INTEGER NOT NULL,
                            revoked_at INTEGER,
                            created_at INTEGER NOT NULL,
                            last_used_at INTEGER NOT NULL,
                            FOREIGN KEY (admin_id) REFERENCES admin_accounts(id) ON DELETE CASCADE
                        )
                        """
                    )
                    conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_admin_sess_admin ON admin_sessions(admin_id)"
                    )
                    conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_admin_sess_exp ON admin_sessions(expires_at)"
                    )
                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS user_identities (
                            id TEXT PRIMARY KEY,
                            user_id TEXT NOT NULL,
                            provider TEXT NOT NULL,
                            provider_subject TEXT NOT NULL,
                            provider_email TEXT NOT NULL,
                            created_at INTEGER NOT NULL,
                            FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
                            UNIQUE(provider, provider_subject)
                        )
                        """
                    )
                    conn.execute(
                        "CREATE INDEX IF NOT EXISTS idx_user_identities_user ON user_identities(user_id)"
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

    def authenticate_with_google(
        self,
        *,
        subject: str,
        email: str,
        name: str,
        email_verified: bool,
        hosted_domain: Optional[str] = None,
        allow_create: bool = True,
    ) -> GoogleAuthOutcome:
        clean_sub = (subject or "").strip()
        clean_email = normalize_email(email)
        clean_name = (name or "").strip() or (clean_email.split("@", 1)[0] if "@" in clean_email else "CALIO User")
        if not clean_sub or not clean_email or "@" not in clean_email or not email_verified:
            raise ValueError("Verified Google email and subject are required.")

        domain = clean_email.split("@", 1)[1]
        clean_hd = (hosted_domain or "").strip().lower()
        is_google_native = domain in ("gmail.com", "googlemail.com") or (
            bool(clean_hd) and clean_hd == domain
        )
        now = int(time.time())

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    ident = conn.execute(
                        """
                        SELECT u.id, u.name, u.email, u.is_active, u.created_at, u.email_verified_at
                        FROM user_identities i
                        JOIN users u ON u.id = i.user_id
                        WHERE i.provider = 'google' AND i.provider_subject = ?
                        """,
                        (clean_sub,),
                    ).fetchone()
                    if ident is not None:
                        if not bool(ident["is_active"]):
                            conn.execute("ROLLBACK")
                            raise PermissionError("Account is deactivated.")
                        conn.execute(
                            "UPDATE users SET last_login_at = ?, updated_at = ? WHERE id = ?",
                            (now, now, ident["id"]),
                        )
                        conn.execute("COMMIT")
                        user = UserRecord(
                            id=ident["id"],
                            name=ident["name"],
                            email=ident["email"],
                            is_active=True,
                            created_at=int(ident["created_at"]),
                            email_verified_at=(
                                int(ident["email_verified_at"])
                                if ident["email_verified_at"] is not None
                                else None
                            ),
                        )
                        return GoogleAuthOutcome(
                            user=user,
                            is_new_user=False,
                            needs_otp=user.email_verified_at is None,
                        )

                    existing_email = conn.execute(
                        "SELECT id, name, email, is_active, created_at, email_verified_at FROM users WHERE email = ?",
                        (clean_email,),
                    ).fetchone()
                    if existing_email is not None:
                        if not bool(existing_email["is_active"]):
                            conn.execute("ROLLBACK")
                            raise PermissionError("Account is deactivated.")
                        existing_verified = (
                            int(existing_email["email_verified_at"])
                            if existing_email["email_verified_at"] is not None
                            else None
                        )
                        if existing_verified is None or not is_google_native:
                            conn.execute("ROLLBACK")
                            raise AccountLinkRequiredError(
                                "An account with this email already exists. Sign in with your password to link Google."
                            )
                        conn.execute(
                            """
                            INSERT INTO user_identities (
                                id, user_id, provider, provider_subject, provider_email, created_at
                            )
                            VALUES (?, ?, 'google', ?, ?, ?)
                            """,
                            (
                                f"ident_{uuid.uuid4().hex[:16]}",
                                existing_email["id"],
                                clean_sub,
                                clean_email,
                                now,
                            ),
                        )
                        conn.execute(
                            "UPDATE users SET last_login_at = ?, updated_at = ? WHERE id = ?",
                            (now, now, existing_email["id"]),
                        )
                        conn.execute("COMMIT")
                        return GoogleAuthOutcome(
                            user=UserRecord(
                                id=existing_email["id"],
                                name=existing_email["name"],
                                email=existing_email["email"],
                                is_active=True,
                                created_at=int(existing_email["created_at"]),
                                email_verified_at=existing_verified,
                            ),
                            is_new_user=False,
                            needs_otp=False,
                        )

                    if not allow_create:
                        conn.execute("ROLLBACK")
                        raise AccountNotFoundError(
                            "Your account does not exist. Please create an account first."
                        )

                    user_id = f"acct_{uuid.uuid4().hex[:16]}"
                    ident_id = f"ident_{uuid.uuid4().hex[:16]}"
                    # Non-loginable sentinel hash; password login always rejects it cleanly.
                    sentinel_hash = f"!google_oauth_only:{secrets.token_hex(16)}"
                    verified_at = now if is_google_native else None
                    conn.execute(
                        """
                        INSERT INTO users (
                            id, name, email, password_hash, is_active,
                            created_at, updated_at, last_login_at, email_verified_at
                        )
                        VALUES (?, ?, ?, ?, 1, ?, ?, ?, ?)
                        """,
                        (user_id, clean_name, clean_email, sentinel_hash, now, now, now, verified_at),
                    )
                    conn.execute(
                        """
                        INSERT INTO user_identities (
                            id, user_id, provider, provider_subject, provider_email, created_at
                        )
                        VALUES (?, ?, 'google', ?, ?, ?)
                        """,
                        (ident_id, user_id, clean_sub, clean_email, now),
                    )
                    conn.execute("COMMIT")
                    return GoogleAuthOutcome(
                        user=UserRecord(
                            id=user_id,
                            name=clean_name,
                            email=clean_email,
                            is_active=True,
                            created_at=now,
                            email_verified_at=verified_at,
                        ),
                        is_new_user=True,
                        needs_otp=verified_at is None,
                    )
                except (AccountLinkRequiredError, AccountNotFoundError, PermissionError, ValueError):
                    raise
                except sqlite3.IntegrityError as exc:
                    conn.execute("ROLLBACK")
                    raise AccountLinkRequiredError(
                        "An account with this email or Google identity already exists."
                    ) from exc
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def link_google_identity(
        self,
        *,
        user_id: str,
        subject: str,
        email: str,
        email_verified: bool,
    ) -> UserRecord:
        clean_sub = (subject or "").strip()
        clean_email = normalize_email(email)
        if not clean_sub or not clean_email or not email_verified:
            raise ValueError("Verified Google email and subject are required.")

        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    user_row = conn.execute(
                        "SELECT id, name, email, is_active, created_at, email_verified_at FROM users WHERE id = ?",
                        (user_id,),
                    ).fetchone()
                    if user_row is None or not bool(user_row["is_active"]):
                        conn.execute("ROLLBACK")
                        raise PermissionError("User account not found or inactive.")

                    existing = conn.execute(
                        "SELECT user_id FROM user_identities WHERE provider = 'google' AND provider_subject = ?",
                        (clean_sub,),
                    ).fetchone()
                    if existing is not None:
                        if existing["user_id"] != user_id:
                            conn.execute("ROLLBACK")
                            raise GoogleIdentityConflictError(
                                "This Google account is already linked to another CALIO account."
                            )

                    if normalize_email(user_row["email"]) != clean_email:
                        conn.execute("ROLLBACK")
                        raise ValueError("Google account email does not match your CALIO account email.")

                    if existing is not None:
                        conn.execute("COMMIT")
                    else:
                        conn.execute(
                            """
                            INSERT INTO user_identities (
                                id, user_id, provider, provider_subject, provider_email, created_at
                            )
                            VALUES (?, ?, 'google', ?, ?, ?)
                            """,
                            (f"ident_{uuid.uuid4().hex[:16]}", user_id, clean_sub, clean_email, now),
                        )
                        conn.execute("COMMIT")

                    return UserRecord(
                        id=user_row["id"],
                        name=user_row["name"],
                        email=user_row["email"],
                        is_active=True,
                        created_at=int(user_row["created_at"]),
                        email_verified_at=(
                            int(user_row["email_verified_at"])
                            if user_row["email_verified_at"] is not None
                            else None
                        ),
                    )
                except (GoogleIdentityConflictError, PermissionError, ValueError):
                    raise
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def unlink_google_identity(self, *, user_id: str) -> bool:
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    user_row = conn.execute(
                        "SELECT id, password_hash, is_active FROM users WHERE id = ?",
                        (user_id,),
                    ).fetchone()
                    if user_row is None or not bool(user_row["is_active"]):
                        conn.execute("ROLLBACK")
                        raise PermissionError("User account not found or inactive.")

                    if str(user_row["password_hash"] or "").startswith("!google_oauth_only:"):
                        conn.execute("ROLLBACK")
                        raise ValueError(
                            "Cannot unlink Google because no password is set on this account."
                        )

                    cur = conn.execute(
                        "DELETE FROM user_identities WHERE user_id = ? AND provider = 'google'",
                        (user_id,),
                    )
                    conn.execute("COMMIT")
                    return cur.rowcount > 0
                except (PermissionError, ValueError):
                    raise
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def authenticate_user(self, email: str, password: str) -> Optional[UserRecord]:
        clean_email = normalize_email(email)
        if not clean_email or not password:
            return None

        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    """
                    SELECT id, name, email, password_hash, is_active, created_at, email_verified_at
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

                now = int(time.time())
                needs_rehash = self._hasher.check_needs_rehash(row["password_hash"])
                conn.execute("BEGIN IMMEDIATE")
                try:
                    if needs_rehash:
                        new_hash = self._hasher.hash(password)
                        conn.execute(
                            "UPDATE users SET password_hash = ?, updated_at = ?, last_login_at = ? WHERE id = ?",
                            (new_hash, now, now, row["id"]),
                        )
                    else:
                        conn.execute(
                            "UPDATE users SET last_login_at = ? WHERE id = ?",
                            (now, row["id"]),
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
                    email_verified_at=int(row["email_verified_at"]) if row["email_verified_at"] is not None else None,
                )

    def get_user_by_id(self, user_id: str) -> Optional[UserRecord]:
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    "SELECT id, name, email, is_active, created_at, email_verified_at FROM users WHERE id = ?",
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
                    email_verified_at=int(row["email_verified_at"]) if row["email_verified_at"] is not None else None,
                )

    def get_user_by_email(self, email: str) -> Optional[UserRecord]:
        clean_email = normalize_email(email)
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    "SELECT id, name, email, is_active, created_at, email_verified_at FROM users WHERE email = ?",
                    (clean_email,),
                ).fetchone()
                if row is None:
                    return None
                return UserRecord(
                    id=row["id"],
                    name=row["name"],
                    email=row["email"],
                    is_active=bool(row["is_active"]),
                    created_at=int(row["created_at"]),
                    email_verified_at=int(row["email_verified_at"]) if row["email_verified_at"] is not None else None,
                )

    def issue_email_otp(self, user_id: str, *, enforce_cooldown: bool = True) -> Tuple[str, str]:
        now = int(time.time())
        hour_ago = now - 3600
        otp_code = f"{secrets.randbelow(1_000_000):06d}"
        otp_hash = hash_email_otp(user_id, otp_code)
        challenge_id = f"otp_{uuid.uuid4().hex[:16]}"

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    sent_last_hour = conn.execute(
                        "SELECT COUNT(*) FROM email_verification_challenges WHERE user_id = ? AND created_at >= ?",
                        (user_id, hour_ago),
                    ).fetchone()[0]
                    if sent_last_hour >= OTP_MAX_RESENDS_PER_HOUR:
                        conn.execute("ROLLBACK")
                        raise ResendLimitError("Maximum verification code requests per hour exceeded.")

                    if enforce_cooldown:
                        latest = conn.execute(
                            "SELECT last_sent_at FROM email_verification_challenges WHERE user_id = ? ORDER BY created_at DESC LIMIT 1",
                            (user_id,),
                        ).fetchone()
                        if latest is not None:
                            elapsed = now - int(latest["last_sent_at"])
                            if elapsed < OTP_RESEND_COOLDOWN_SECONDS:
                                conn.execute("ROLLBACK")
                                raise ResendCooldownError(OTP_RESEND_COOLDOWN_SECONDS - elapsed)

                    conn.execute(
                        "UPDATE email_verification_challenges SET consumed_at = COALESCE(consumed_at, ?) WHERE user_id = ? AND consumed_at IS NULL",
                        (now, user_id),
                    )
                    conn.execute(
                        """
                        INSERT INTO email_verification_challenges
                        (id, user_id, otp_hash, expires_at, attempts, consumed_at, created_at, last_sent_at)
                        VALUES (?, ?, ?, ?, 0, NULL, ?, ?)
                        """,
                        (challenge_id, user_id, otp_hash, now + OTP_TTL_SECONDS, now, now),
                    )
                    conn.execute("COMMIT")
                    return challenge_id, otp_code
                except (ResendCooldownError, ResendLimitError):
                    raise
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def verify_email_otp(self, email: str, otp_code: str) -> UserRecord:
        clean_email = normalize_email(email)
        clean_otp = (otp_code or "").strip()
        now = int(time.time())

        if not clean_otp.isdigit() or len(clean_otp) != 6:
            raise OtpInvalidError("Invalid verification code.")

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    user_row = conn.execute(
                        "SELECT id, name, email, is_active, created_at, email_verified_at FROM users WHERE email = ?",
                        (clean_email,),
                    ).fetchone()
                    if user_row is None or not bool(user_row["is_active"]):
                        conn.execute("ROLLBACK")
                        raise OtpInvalidError("Invalid verification code or email.")

                    chal = conn.execute(
                        """
                        SELECT id, otp_hash, expires_at, attempts, consumed_at
                        FROM email_verification_challenges
                        WHERE user_id = ? AND consumed_at IS NULL
                        ORDER BY created_at DESC
                        LIMIT 1
                        """,
                        (user_row["id"],),
                    ).fetchone()

                    if chal is None:
                        conn.execute("ROLLBACK")
                        raise OtpExpiredError("No active verification code found. Please request a new code.")

                    if int(chal["expires_at"]) <= now:
                        conn.execute(
                            "UPDATE email_verification_challenges SET consumed_at = ? WHERE id = ?",
                            (now, chal["id"]),
                        )
                        conn.execute("COMMIT")
                        raise OtpExpiredError("Verification code has expired. Please request a new code.")

                    if int(chal["attempts"]) >= OTP_MAX_ATTEMPTS:
                        conn.execute(
                            "UPDATE email_verification_challenges SET consumed_at = ? WHERE id = ?",
                            (now, chal["id"]),
                        )
                        conn.execute("COMMIT")
                        raise OtpMaxAttemptsError("Maximum verification attempts exceeded. Please request a new code.")

                    expected_hash = hash_email_otp(user_row["id"], clean_otp)
                    if not hmac.compare_digest(chal["otp_hash"], expected_hash):
                        new_attempts = int(chal["attempts"]) + 1
                        if new_attempts >= OTP_MAX_ATTEMPTS:
                            conn.execute(
                                "UPDATE email_verification_challenges SET attempts = ?, consumed_at = ? WHERE id = ?",
                                (new_attempts, now, chal["id"]),
                            )
                            conn.execute("COMMIT")
                            raise OtpMaxAttemptsError("Maximum verification attempts exceeded. Please request a new code.")
                        conn.execute(
                            "UPDATE email_verification_challenges SET attempts = ? WHERE id = ?",
                            (new_attempts, chal["id"]),
                        )
                        conn.execute("COMMIT")
                        raise OtpInvalidError("Invalid verification code.")

                    conn.execute(
                        "UPDATE email_verification_challenges SET consumed_at = ? WHERE id = ?",
                        (now, chal["id"]),
                    )
                    verified_at = (
                        int(user_row["email_verified_at"])
                        if user_row["email_verified_at"] is not None
                        else now
                    )
                    conn.execute(
                        "UPDATE users SET email_verified_at = COALESCE(email_verified_at, ?), updated_at = ? WHERE id = ?",
                        (now, now, user_row["id"]),
                    )
                    conn.execute("COMMIT")
                    return UserRecord(
                        id=user_row["id"],
                        name=user_row["name"],
                        email=user_row["email"],
                        is_active=bool(user_row["is_active"]),
                        created_at=int(user_row["created_at"]),
                        email_verified_at=verified_at,
                    )
                except (OtpInvalidError, OtpExpiredError, OtpMaxAttemptsError):
                    raise
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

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
                            u.created_at AS created_at,
                            u.email_verified_at AS email_verified_at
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
                    if not bool(row["is_active"]) or row["email_verified_at"] is None:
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
                      AND u.email_verified_at IS NOT NULL
                    """,
                    (session_id, now),
                ).fetchone()
                return row is not None

    # ------------------------------------------------------------------
    # Administrator accounts, MFA, and sessions
    # ------------------------------------------------------------------
    @staticmethod
    def _row_to_admin(row: sqlite3.Row) -> AdminRecord:
        return AdminRecord(
            id=row["id"],
            name=row["name"],
            email=row["email"],
            role=row["role"],
            is_active=bool(row["is_active"]),
            mfa_enabled=bool(row["mfa_enabled"]),
            created_at=int(row["created_at"]),
            updated_at=int(row["updated_at"]),
            last_login_at=int(row["last_login_at"]) if row["last_login_at"] is not None else None,
        )

    def create_admin(
        self,
        *,
        name: str,
        email: str,
        password: str,
        role: str = "super_admin",
    ) -> AdminRecord:
        clean_name = (name or "").strip()
        clean_email = normalize_email(email)
        if not clean_name:
            raise ValueError("Admin name is required.")
        if not clean_email or "@" not in clean_email:
            raise ValueError("A valid admin email address is required.")
        if len(password or "") < 10:
            raise ValueError("Admin password must be at least 10 characters.")
        if role not in ("super_admin", "admin", "support"):
            raise ValueError("Invalid admin role.")

        pw_hash = self._hasher.hash(password)
        now = int(time.time())
        admin_id = f"adm_{uuid.uuid4().hex[:16]}"

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    existing = conn.execute(
                        "SELECT id FROM admin_accounts WHERE email = ?",
                        (clean_email,),
                    ).fetchone()
                    if existing is not None:
                        conn.execute("ROLLBACK")
                        raise DuplicateEmailError("An administrator with this email already exists.")
                    conn.execute(
                        """
                        INSERT INTO admin_accounts
                        (id, name, email, password_hash, role, is_active, mfa_enabled, created_at, updated_at)
                        VALUES (?, ?, ?, ?, ?, 1, 0, ?, ?)
                        """,
                        (admin_id, clean_name, clean_email, pw_hash, role, now, now),
                    )
                    conn.execute("COMMIT")
                except DuplicateEmailError:
                    raise
                except sqlite3.IntegrityError as exc:
                    conn.execute("ROLLBACK")
                    raise DuplicateEmailError("An administrator with this email already exists.") from exc
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

        return AdminRecord(
            id=admin_id,
            name=clean_name,
            email=clean_email,
            role=role,
            is_active=True,
            mfa_enabled=False,
            created_at=now,
            updated_at=now,
            last_login_at=None,
        )

    def authenticate_admin(self, email: str, password: str) -> Optional[AdminRecord]:
        clean_email = normalize_email(email)
        if not clean_email or not password:
            return None
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    "SELECT * FROM admin_accounts WHERE email = ?",
                    (clean_email,),
                ).fetchone()
                if row is None or not bool(row["is_active"]):
                    return None
                try:
                    self._hasher.verify(row["password_hash"], password)
                except (VerifyMismatchError, VerificationError, InvalidHashError):
                    return None
                now = int(time.time())
                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        "UPDATE admin_accounts SET last_login_at = ? WHERE id = ?",
                        (now, row["id"]),
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                updated = conn.execute(
                    "SELECT * FROM admin_accounts WHERE id = ?",
                    (row["id"],),
                ).fetchone()
                return self._row_to_admin(updated)

    def get_admin_mfa_material(self, admin_id: str) -> Tuple[bool, Optional[str], List[str]]:
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    "SELECT mfa_enabled, mfa_secret, recovery_codes_json FROM admin_accounts WHERE id = ?",
                    (admin_id,),
                ).fetchone()
                if row is None:
                    return False, None, []
                codes: List[str] = []
                if row["recovery_codes_json"]:
                    try:
                        codes = json.loads(row["recovery_codes_json"])
                    except Exception:
                        codes = []
                return bool(row["mfa_enabled"]), row["mfa_secret"], codes

    def set_admin_mfa(
        self,
        admin_id: str,
        *,
        secret: str,
        recovery_code_hashes: List[str],
        enabled: bool,
    ) -> None:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        """
                        UPDATE admin_accounts
                        SET mfa_secret = ?, recovery_codes_json = ?, mfa_enabled = ?, updated_at = ?
                        WHERE id = ?
                        """,
                        (secret, json.dumps(recovery_code_hashes), 1 if enabled else 0, now, admin_id),
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def consume_admin_recovery_code(self, admin_id: str, code_hash: str) -> bool:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    row = conn.execute(
                        "SELECT recovery_codes_json FROM admin_accounts WHERE id = ?",
                        (admin_id,),
                    ).fetchone()
                    if row is None or not row["recovery_codes_json"]:
                        conn.execute("ROLLBACK")
                        return False
                    hashes = json.loads(row["recovery_codes_json"])
                    if code_hash not in hashes:
                        conn.execute("ROLLBACK")
                        return False
                    hashes.remove(code_hash)
                    conn.execute(
                        "UPDATE admin_accounts SET recovery_codes_json = ?, updated_at = ? WHERE id = ?",
                        (json.dumps(hashes), now, admin_id),
                    )
                    conn.execute("COMMIT")
                    return True
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def reset_admin_mfa(self, admin_id: str) -> None:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        """
                        UPDATE admin_accounts
                        SET mfa_enabled = 0, mfa_secret = NULL, recovery_codes_json = NULL, updated_at = ?
                        WHERE id = ?
                        """,
                        (now, admin_id),
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def create_admin_session(
        self,
        *,
        admin_id: str,
        ttl_seconds: int = 8 * 3600,
        ip_address: Optional[str] = None,
        user_agent: Optional[str] = None,
    ) -> Tuple[str, str, str, int]:
        now = int(time.time())
        expires_at = now + ttl_seconds
        session_id = f"adms_{uuid.uuid4().hex[:16]}"
        session_token = secrets.token_urlsafe(32)
        csrf_token = secrets.token_urlsafe(24)

        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        """
                        INSERT INTO admin_sessions
                        (id, admin_id, session_token_hash, csrf_token_hash, ip_address, user_agent, expires_at, revoked_at, created_at, last_used_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?, ?)
                        """,
                        (
                            session_id,
                            admin_id,
                            hash_refresh_token(session_token),
                            hash_refresh_token(csrf_token),
                            ip_address,
                            (user_agent or "")[:200],
                            expires_at,
                            now,
                            now,
                        ),
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

        return session_id, session_token, csrf_token, expires_at

    def validate_admin_session(
        self,
        session_token: str,
        csrf_token: Optional[str] = None,
        require_csrf: bool = False,
    ) -> Optional[AdminSessionRecord]:
        if not session_token:
            return None
        now = int(time.time())
        token_hash = hash_refresh_token(session_token)
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    """
                    SELECT
                        s.id AS sid, s.csrf_token_hash, s.expires_at, s.revoked_at,
                        s.created_at AS s_created, s.last_used_at,
                        a.*
                    FROM admin_sessions s
                    JOIN admin_accounts a ON a.id = s.admin_id
                    WHERE s.session_token_hash = ?
                    """,
                    (token_hash,),
                ).fetchone()
                if row is None:
                    return None
                if row["revoked_at"] is not None or int(row["expires_at"]) <= now:
                    return None
                if not bool(row["is_active"]):
                    return None
                if require_csrf:
                    if not csrf_token or hash_refresh_token(csrf_token) != row["csrf_token_hash"]:
                        return None

                conn.execute("BEGIN IMMEDIATE")
                try:
                    conn.execute(
                        "UPDATE admin_sessions SET last_used_at = ? WHERE id = ?",
                        (now, row["sid"]),
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")

                return AdminSessionRecord(
                    session_id=row["sid"],
                    admin=self._row_to_admin(row),
                    expires_at=int(row["expires_at"]),
                    created_at=int(row["s_created"]),
                    last_used_at=now,
                )

    def revoke_admin_session(
        self,
        *,
        session_token: Optional[str] = None,
        session_id: Optional[str] = None,
    ) -> bool:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    if session_id:
                        cur = conn.execute(
                            "UPDATE admin_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE id = ?",
                            (now, session_id),
                        )
                    elif session_token:
                        cur = conn.execute(
                            "UPDATE admin_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE session_token_hash = ?",
                            (now, hash_refresh_token(session_token)),
                        )
                    else:
                        conn.execute("ROLLBACK")
                        return False
                    conn.execute("COMMIT")
                    return cur.rowcount > 0
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def revoke_all_admin_sessions(self, admin_id: Optional[str] = None) -> int:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    if admin_id:
                        cur = conn.execute(
                            "UPDATE admin_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE admin_id = ? AND revoked_at IS NULL",
                            (now, admin_id),
                        )
                    else:
                        cur = conn.execute(
                            "UPDATE admin_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE revoked_at IS NULL",
                            (now,),
                        )
                    conn.execute("COMMIT")
                    return cur.rowcount
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def list_admins(self) -> List[AdminRecord]:
        with self._lock:
            with closing(self._connect()) as conn:
                rows = conn.execute(
                    "SELECT * FROM admin_accounts ORDER BY created_at DESC"
                ).fetchall()
                return [self._row_to_admin(r) for r in rows]

    def set_admin_status(self, admin_id: str, *, is_active: Optional[bool] = None, role: Optional[str] = None) -> bool:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute("SELECT id FROM admin_accounts WHERE id = ?", (admin_id,)).fetchone()
                if row is None:
                    return False
                conn.execute("BEGIN IMMEDIATE")
                try:
                    if is_active is not None:
                        conn.execute(
                            "UPDATE admin_accounts SET is_active = ?, updated_at = ? WHERE id = ?",
                            (1 if is_active else 0, now, admin_id),
                        )
                        if not is_active:
                            conn.execute(
                                "UPDATE admin_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE admin_id = ?",
                                (now, admin_id),
                            )
                    if role is not None and role in ("super_admin", "admin", "support"):
                        conn.execute(
                            "UPDATE admin_accounts SET role = ?, updated_at = ? WHERE id = ?",
                            (role, now, admin_id),
                        )
                    conn.execute("COMMIT")
                    return True
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    # ------------------------------------------------------------------
    # Admin read/manage operations on CALIO end-user accounts & sessions
    # ------------------------------------------------------------------
    def list_users_admin(
        self,
        *,
        search: str = "",
        status_filter: str = "all",
        page: int = 1,
        page_size: int = 20,
    ) -> Tuple[List[Dict[str, Any]], int]:
        where_clauses: List[str] = []
        params: List[Any] = []
        if search.strip():
            like = f"%{search.strip().lower()}%"
            where_clauses.append("(LOWER(u.id) LIKE ? OR LOWER(u.name) LIKE ? OR LOWER(u.email) LIKE ?)")
            params.extend([like, like, like])
        if status_filter == "active":
            where_clauses.append("u.is_active = 1")
        elif status_filter == "inactive":
            where_clauses.append("u.is_active = 0")
        elif status_filter == "verified":
            where_clauses.append("u.email_verified_at IS NOT NULL")
        elif status_filter == "unverified":
            where_clauses.append("u.email_verified_at IS NULL")

        where_sql = ("WHERE " + " AND ".join(where_clauses)) if where_clauses else ""
        now = int(time.time())
        offset = max(0, (page - 1) * page_size)

        with self._lock:
            with closing(self._connect()) as conn:
                total = conn.execute(
                    f"SELECT COUNT(*) FROM users u {where_sql}",
                    tuple(params),
                ).fetchone()[0]
                rows = conn.execute(
                    f"""
                    SELECT
                        u.id, u.name, u.email, u.is_active, u.created_at, u.updated_at, u.last_login_at, u.email_verified_at,
                        (
                            SELECT COUNT(*) FROM refresh_sessions s
                            WHERE s.user_id = u.id AND s.revoked_at IS NULL AND s.expires_at > ?
                        ) AS active_sessions
                    FROM users u
                    {where_sql}
                    ORDER BY u.created_at DESC
                    LIMIT ? OFFSET ?
                    """,
                    tuple([now] + params + [page_size, offset]),
                ).fetchall()
                return [dict(r) for r in rows], int(total)

    def get_user_admin_detail(self, user_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            with closing(self._connect()) as conn:
                row = conn.execute(
                    "SELECT id, name, email, is_active, created_at, updated_at, last_login_at, email_verified_at FROM users WHERE id = ?",
                    (user_id,),
                ).fetchone()
                return dict(row) if row is not None else None

    def set_user_active_status(self, user_id: str, is_active: bool) -> bool:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    cur = conn.execute(
                        "UPDATE users SET is_active = ?, updated_at = ? WHERE id = ?",
                        (1 if is_active else 0, now, user_id),
                    )
                    if cur.rowcount == 0:
                        conn.execute("ROLLBACK")
                        return False
                    if not is_active:
                        conn.execute(
                            "UPDATE refresh_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE user_id = ? AND revoked_at IS NULL",
                            (now, user_id),
                        )
                    conn.execute("COMMIT")
                    return True
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def revoke_all_user_sessions(self, user_id: str) -> int:
        now = int(time.time())
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    cur = conn.execute(
                        "UPDATE refresh_sessions SET revoked_at = COALESCE(revoked_at, ?) WHERE user_id = ? AND revoked_at IS NULL",
                        (now, user_id),
                    )
                    conn.execute("COMMIT")
                    return cur.rowcount
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def delete_user_account(self, user_id: str) -> bool:
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    cur = conn.execute("DELETE FROM users WHERE id = ?", (user_id,))
                    conn.execute("COMMIT")
                    return cur.rowcount > 0
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def list_all_sessions_admin(self, user_id: Optional[str] = None, limit: int = 100) -> Dict[str, List[Dict[str, Any]]]:
        with self._lock:
            with closing(self._connect()) as conn:
                if user_id:
                    user_rows = conn.execute(
                        """
                        SELECT s.id, s.user_id, u.email, u.name, s.device_id, s.expires_at, s.revoked_at, s.created_at, s.last_used_at
                        FROM refresh_sessions s
                        JOIN users u ON u.id = s.user_id
                        WHERE s.user_id = ?
                        ORDER BY s.created_at DESC
                        LIMIT ?
                        """,
                        (user_id, limit),
                    ).fetchall()
                else:
                    user_rows = conn.execute(
                        """
                        SELECT s.id, s.user_id, u.email, u.name, s.device_id, s.expires_at, s.revoked_at, s.created_at, s.last_used_at
                        FROM refresh_sessions s
                        JOIN users u ON u.id = s.user_id
                        ORDER BY s.created_at DESC
                        LIMIT ?
                        """,
                        (limit,),
                    ).fetchall()
                admin_rows = conn.execute(
                    """
                    SELECT s.id, s.admin_id, a.email, a.name, a.role, s.ip_address, s.user_agent, s.expires_at, s.revoked_at, s.created_at, s.last_used_at
                    FROM admin_sessions s
                    JOIN admin_accounts a ON a.id = s.admin_id
                    ORDER BY s.created_at DESC
                    LIMIT ?
                    """,
                    (limit,),
                ).fetchall()
                return {
                    "user_sessions": [dict(r) for r in user_rows],
                    "admin_sessions": [dict(r) for r in admin_rows],
                }

    def query_user_stats(self) -> Dict[str, int]:
        now = int(time.time())
        day_ago = now - 86400
        month_ago = now - 30 * 86400
        with self._lock:
            with closing(self._connect()) as conn:
                total_users = conn.execute("SELECT COUNT(*) FROM users").fetchone()[0]
                active_users = conn.execute("SELECT COUNT(*) FROM users WHERE is_active = 1").fetchone()[0]
                new_today = conn.execute("SELECT COUNT(*) FROM users WHERE created_at >= ?", (day_ago,)).fetchone()[0]
                new_month = conn.execute("SELECT COUNT(*) FROM users WHERE created_at >= ?", (month_ago,)).fetchone()[0]
                active_sessions = conn.execute(
                    "SELECT COUNT(*) FROM refresh_sessions WHERE revoked_at IS NULL AND expires_at > ?",
                    (now,),
                ).fetchone()[0]
                return {
                    "total_users": int(total_users),
                    "active_users": int(active_users),
                    "new_today": int(new_today),
                    "new_month": int(new_month),
                    "active_sessions": int(active_sessions),
                }


user_auth_store = UserAuthStore()
