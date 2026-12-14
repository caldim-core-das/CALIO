import json
import logging
import sqlite3
import threading
import time
import uuid
from contextlib import closing
from pathlib import Path
from typing import Any, Dict, List, Optional

logger = logging.getLogger("siribot.analytics")


class AnalyticsStore:
    """Lightweight SQLite WAL store for API usage, voice, search, costs, models, and audit logs.

    All recording methods are best-effort and resilient so analytics issues never break
    authentication or voice/AI request execution.
    """

    def __init__(self, db_path: Optional[Path] = None):
        default_dir = Path(__file__).resolve().parent.parent.parent / "data"
        self._db_path = db_path or (default_dir / "calio_analytics.db")
        self._lock = threading.Lock()
        self._init_db()
        self._seed_defaults()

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
                        CREATE TABLE IF NOT EXISTS api_usage_events (
                            id TEXT PRIMARY KEY,
                            provider TEXT NOT NULL,
                            model TEXT,
                            user_id TEXT,
                            request_category TEXT NOT NULL,
                            request_ts INTEGER NOT NULL,
                            completion_ts INTEGER NOT NULL,
                            duration_ms INTEGER NOT NULL,
                            success INTEGER NOT NULL,
                            http_status INTEGER,
                            is_429 INTEGER NOT NULL DEFAULT 0,
                            is_403 INTEGER NOT NULL DEFAULT 0,
                            is_timeout INTEGER NOT NULL DEFAULT 0,
                            retry_count INTEGER NOT NULL DEFAULT 0,
                            input_tokens INTEGER,
                            output_tokens INTEGER,
                            cached_tokens INTEGER,
                            audio_seconds REAL,
                            search_count INTEGER NOT NULL DEFAULT 0,
                            provider_request_id TEXT,
                            error_category TEXT
                        )
                        """
                    )
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_api_usage_ts ON api_usage_events(request_ts)")
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_api_usage_provider ON api_usage_events(provider, request_ts)")
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_api_usage_user ON api_usage_events(user_id, request_ts)")

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS voice_session_events (
                            id TEXT PRIMARY KEY,
                            session_id TEXT NOT NULL,
                            user_id TEXT,
                            provider TEXT NOT NULL,
                            model TEXT,
                            started_at INTEGER NOT NULL,
                            ended_at INTEGER,
                            duration_seconds REAL NOT NULL DEFAULT 0,
                            connected_ok INTEGER NOT NULL DEFAULT 1,
                            reconnect_count INTEGER NOT NULL DEFAULT 0,
                            barge_in_count INTEGER NOT NULL DEFAULT 0,
                            termination_reason TEXT,
                            asr_used INTEGER NOT NULL DEFAULT 0,
                            tts_used INTEGER NOT NULL DEFAULT 0,
                            error_category TEXT
                        )
                        """
                    )
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_voice_started ON voice_session_events(started_at)")
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_voice_user ON voice_session_events(user_id, started_at)")

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS search_events (
                            id TEXT PRIMARY KEY,
                            user_id TEXT,
                            search_type TEXT NOT NULL,
                            primary_provider TEXT NOT NULL,
                            fallback_provider TEXT,
                            provider_used TEXT NOT NULL,
                            success INTEGER NOT NULL,
                            http_status INTEGER,
                            is_429 INTEGER NOT NULL DEFAULT 0,
                            is_403 INTEGER NOT NULL DEFAULT 0,
                            is_timeout INTEGER NOT NULL DEFAULT 0,
                            result_count INTEGER NOT NULL DEFAULT 0,
                            latency_ms INTEGER NOT NULL DEFAULT 0,
                            error_category TEXT,
                            created_at INTEGER NOT NULL
                        )
                        """
                    )
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_search_created ON search_events(created_at)")
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_search_provider ON search_events(provider_used, created_at)")

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS provider_health_events (
                            id TEXT PRIMARY KEY,
                            provider TEXT NOT NULL,
                            healthy INTEGER NOT NULL,
                            latency_ms INTEGER,
                            status_code INTEGER,
                            message TEXT,
                            checked_at INTEGER NOT NULL
                        )
                        """
                    )
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_prov_health_ts ON provider_health_events(provider, checked_at)")

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS model_pricing (
                            id TEXT PRIMARY KEY,
                            provider TEXT NOT NULL,
                            model TEXT NOT NULL,
                            input_price_per_million REAL,
                            output_price_per_million REAL,
                            cached_input_price_per_million REAL,
                            audio_price_per_unit REAL,
                            currency TEXT NOT NULL DEFAULT 'USD',
                            effective_from INTEGER NOT NULL,
                            updated_at INTEGER NOT NULL,
                            UNIQUE(provider, model, effective_from)
                        )
                        """
                    )

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS model_configs (
                            id TEXT PRIMARY KEY,
                            provider TEXT NOT NULL,
                            model_id TEXT NOT NULL,
                            category TEXT NOT NULL,
                            is_active INTEGER NOT NULL DEFAULT 1,
                            is_default INTEGER NOT NULL DEFAULT 0,
                            config_json TEXT NOT NULL DEFAULT '{}',
                            updated_at INTEGER NOT NULL,
                            updated_by TEXT,
                            UNIQUE(provider, model_id)
                        )
                        """
                    )

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS admin_audit_logs (
                            id TEXT PRIMARY KEY,
                            admin_id TEXT,
                            action TEXT NOT NULL,
                            target_entity TEXT,
                            created_at INTEGER NOT NULL,
                            correlation_id TEXT,
                            source_ip TEXT,
                            user_agent TEXT,
                            summary TEXT,
                            success INTEGER NOT NULL DEFAULT 1
                        )
                        """
                    )
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_audit_created ON admin_audit_logs(created_at)")
                    conn.execute("CREATE INDEX IF NOT EXISTS idx_audit_action ON admin_audit_logs(action, created_at)")

                    conn.execute(
                        """
                        CREATE TABLE IF NOT EXISTS system_settings (
                            key TEXT PRIMARY KEY,
                            value TEXT NOT NULL,
                            updated_at INTEGER NOT NULL
                        )
                        """
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def _seed_defaults(self) -> None:
        now = int(time.time())
        from ..config import settings

        defaults = [
            ("gemini_live", settings.GEMINI_LIVE_MODEL, "voice_live", 1, 1, {"vad_silence_ms": settings.GEMINI_VAD_SILENCE_MS}),
            ("groq", settings.GROQ_MODEL, "llm_reasoning", 1, 1, {"timeout_s": 10}),
            ("assemblyai", "universal-3-6-pro", "asr_streaming", 1, 1, {"sample_rate": 16000}),
            ("gemini_search", "gemini-3.5-flash-lite", "web_search", 1, 1, {"cooldown_s": 60}),
        ]
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    for provider, model_id, category, active, is_def, cfg in defaults:
                        conn.execute(
                            """
                            INSERT OR IGNORE INTO model_configs
                            (id, provider, model_id, category, is_active, is_default, config_json, updated_at, updated_by)
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'system')
                            """,
                            (
                                f"mdl_{provider}_{model_id}".replace("/", "_")[:48],
                                provider,
                                model_id,
                                category,
                                active,
                                is_def,
                                json.dumps(cfg),
                                now,
                            ),
                        )
                    conn.execute(
                        "INSERT OR IGNORE INTO system_settings (key, value, updated_at) VALUES ('display_currency', 'USD', ?)",
                        (now,),
                    )
                    conn.execute(
                        "INSERT OR IGNORE INTO system_settings (key, value, updated_at) VALUES ('usd_to_inr_rate', '84.0', ?)",
                        (now,),
                    )
                    conn.execute(
                        "INSERT OR IGNORE INTO system_settings (key, value, updated_at) VALUES ('retention_days', '90', ?)",
                        (now,),
                    )
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def record_api_usage(
        self,
        *,
        provider: str,
        request_category: str,
        duration_ms: int,
        success: bool,
        model: Optional[str] = None,
        user_id: Optional[str] = None,
        http_status: Optional[int] = None,
        is_429: bool = False,
        is_403: bool = False,
        is_timeout: bool = False,
        retry_count: int = 0,
        input_tokens: Optional[int] = None,
        output_tokens: Optional[int] = None,
        cached_tokens: Optional[int] = None,
        audio_seconds: Optional[float] = None,
        search_count: int = 0,
        provider_request_id: Optional[str] = None,
        error_category: Optional[str] = None,
        request_ts: Optional[int] = None,
    ) -> None:
        try:
            now = int(time.time())
            req_ts = request_ts if request_ts is not None else now
            event_id = f"api_{uuid.uuid4().hex[:16]}"
            with self._lock:
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    conn.execute(
                        """
                        INSERT INTO api_usage_events (
                            id, provider, model, user_id, request_category,
                            request_ts, completion_ts, duration_ms, success, http_status,
                            is_429, is_403, is_timeout, retry_count,
                            input_tokens, output_tokens, cached_tokens, audio_seconds,
                            search_count, provider_request_id, error_category
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            event_id,
                            provider,
                            model,
                            user_id,
                            request_category,
                            req_ts,
                            now,
                            max(0, int(duration_ms)),
                            1 if success else 0,
                            http_status,
                            1 if is_429 else 0,
                            1 if is_403 else 0,
                            1 if is_timeout else 0,
                            int(retry_count),
                            input_tokens,
                            output_tokens,
                            cached_tokens,
                            audio_seconds,
                            int(search_count),
                            provider_request_id,
                            error_category,
                        ),
                    )
                    conn.execute("COMMIT")
        except Exception as exc:
            logger.debug("[AnalyticsStore] record_api_usage skipped: %s", exc)

    def record_voice_session(
        self,
        *,
        session_id: str,
        provider: str,
        model: Optional[str],
        user_id: Optional[str] = None,
        started_at: Optional[int] = None,
        ended_at: Optional[int] = None,
        duration_seconds: float = 0.0,
        connected_ok: bool = True,
        reconnect_count: int = 0,
        barge_in_count: int = 0,
        termination_reason: Optional[str] = None,
        asr_used: bool = False,
        tts_used: bool = False,
        error_category: Optional[str] = None,
    ) -> None:
        try:
            now = int(time.time())
            event_id = f"vs_{uuid.uuid4().hex[:16]}"
            with self._lock:
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    conn.execute(
                        """
                        INSERT INTO voice_session_events (
                            id, session_id, user_id, provider, model,
                            started_at, ended_at, duration_seconds, connected_ok,
                            reconnect_count, barge_in_count, termination_reason,
                            asr_used, tts_used, error_category
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            event_id,
                            session_id,
                            user_id,
                            provider,
                            model,
                            started_at or now,
                            ended_at,
                            float(max(0.0, duration_seconds)),
                            1 if connected_ok else 0,
                            int(reconnect_count),
                            int(barge_in_count),
                            termination_reason,
                            1 if asr_used else 0,
                            1 if tts_used else 0,
                            error_category,
                        ),
                    )
                    conn.execute("COMMIT")
        except Exception as exc:
            logger.debug("[AnalyticsStore] record_voice_session skipped: %s", exc)

    def record_search_event(
        self,
        *,
        search_type: str,
        primary_provider: str,
        provider_used: str,
        success: bool,
        latency_ms: int,
        user_id: Optional[str] = None,
        fallback_provider: Optional[str] = None,
        http_status: Optional[int] = None,
        is_429: bool = False,
        is_403: bool = False,
        is_timeout: bool = False,
        result_count: int = 0,
        error_category: Optional[str] = None,
    ) -> None:
        try:
            now = int(time.time())
            event_id = f"sr_{uuid.uuid4().hex[:16]}"
            with self._lock:
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    conn.execute(
                        """
                        INSERT INTO search_events (
                            id, user_id, search_type, primary_provider, fallback_provider,
                            provider_used, success, http_status, is_429, is_403, is_timeout,
                            result_count, latency_ms, error_category, created_at
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            event_id,
                            user_id,
                            search_type,
                            primary_provider,
                            fallback_provider,
                            provider_used,
                            1 if success else 0,
                            http_status,
                            1 if is_429 else 0,
                            1 if is_403 else 0,
                            1 if is_timeout else 0,
                            int(result_count),
                            max(0, int(latency_ms)),
                            error_category,
                            now,
                        ),
                    )
                    conn.execute("COMMIT")
        except Exception as exc:
            logger.debug("[AnalyticsStore] record_search_event skipped: %s", exc)

    def record_provider_health(
        self,
        *,
        provider: str,
        healthy: bool,
        latency_ms: Optional[int] = None,
        status_code: Optional[int] = None,
        message: Optional[str] = None,
    ) -> None:
        try:
            now = int(time.time())
            event_id = f"ph_{uuid.uuid4().hex[:16]}"
            with self._lock:
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    conn.execute(
                        """
                        INSERT INTO provider_health_events
                        (id, provider, healthy, latency_ms, status_code, message, checked_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                        (event_id, provider, 1 if healthy else 0, latency_ms, status_code, message, now),
                    )
                    conn.execute("COMMIT")
        except Exception as exc:
            logger.debug("[AnalyticsStore] record_provider_health skipped: %s", exc)

    def record_audit_log(
        self,
        *,
        action: str,
        admin_id: Optional[str] = None,
        target_entity: Optional[str] = None,
        correlation_id: Optional[str] = None,
        source_ip: Optional[str] = None,
        user_agent: Optional[str] = None,
        summary: Optional[str] = None,
        success: bool = True,
    ) -> None:
        try:
            now = int(time.time())
            event_id = f"aud_{uuid.uuid4().hex[:16]}"
            with self._lock:
                with closing(self._connect()) as conn:
                    conn.execute("BEGIN IMMEDIATE")
                    conn.execute(
                        """
                        INSERT INTO admin_audit_logs (
                            id, admin_id, action, target_entity, created_at,
                            correlation_id, source_ip, user_agent, summary, success
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            event_id,
                            admin_id,
                            action,
                            target_entity,
                            now,
                            correlation_id,
                            source_ip,
                            (user_agent or "")[:200],
                            (summary or "")[:500],
                            1 if success else 0,
                        ),
                    )
                    conn.execute("COMMIT")
        except Exception as exc:
            logger.debug("[AnalyticsStore] record_audit_log skipped: %s", exc)

    def query(self, sql: str, params: tuple = ()) -> List[Dict[str, Any]]:
        with self._lock:
            with closing(self._connect()) as conn:
                rows = conn.execute(sql, params).fetchall()
                return [dict(r) for r in rows]

    def execute_write(self, sql: str, params: tuple = ()) -> int:
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    cur = conn.execute(sql, params)
                    conn.execute("COMMIT")
                    return cur.rowcount
                except Exception:
                    conn.execute("ROLLBACK")
                    raise

    def prune_expired_events(self, retention_days: int) -> int:
        cutoff = int(time.time()) - max(1, int(retention_days)) * 86400
        deleted = 0
        with self._lock:
            with closing(self._connect()) as conn:
                conn.execute("BEGIN IMMEDIATE")
                try:
                    for table, col in (
                        ("api_usage_events", "request_ts"),
                        ("voice_session_events", "started_at"),
                        ("search_events", "created_at"),
                        ("provider_health_events", "checked_at"),
                    ):
                        cur = conn.execute(f"DELETE FROM {table} WHERE {col} < ?", (cutoff,))
                        deleted += cur.rowcount
                    conn.execute("COMMIT")
                except Exception:
                    conn.execute("ROLLBACK")
                    raise
        return deleted


analytics_store = AnalyticsStore()
