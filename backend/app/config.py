import os
import logging
from pathlib import Path
from typing import List
from dotenv import load_dotenv

# Load .env file from backend root if present
_env_path = Path(__file__).resolve().parent.parent / ".env"
load_dotenv(dotenv_path=_env_path)

logger = logging.getLogger("siribot.config")

DEFAULT_DEV_JWT_SECRET = "siribot_dev_secret_change_in_production"
DEFAULT_DEV_EMAIL_OTP_PEPPER = "calio_dev_otp_pepper_change_in_production"


class Settings:
    """Backend application configuration."""

    ENV: str = os.getenv("ENV", os.getenv("APP_ENV", "development")).strip().lower()
    HOST: str = os.getenv("HOST", "0.0.0.0")
    PORT: int = int(os.getenv("PORT", "8000"))

    # Authentication & Security Configuration
    JWT_SECRET: str = os.getenv("JWT_SECRET", DEFAULT_DEV_JWT_SECRET).strip()
    JWT_ALGORITHM: str = os.getenv("JWT_ALGORITHM", "HS256").strip()
    JWT_ISSUER: str = os.getenv("JWT_ISSUER", "").strip()
    JWT_AUDIENCE: str = os.getenv("JWT_AUDIENCE", "").strip()
    REQUIRE_AUTH: bool = os.getenv("REQUIRE_AUTH", "false").strip().lower() in ("true", "1", "yes")
    ALLOW_DEVICE_AUTH: bool = os.getenv("ALLOW_DEVICE_AUTH", "false").strip().lower() in ("true", "1", "yes")
    EMAIL_OTP_PEPPER: str = os.getenv("EMAIL_OTP_PEPPER", DEFAULT_DEV_EMAIL_OTP_PEPPER).strip()
    GOOGLE_OAUTH_CLIENT_ID: str = os.getenv("GOOGLE_OAUTH_CLIENT_ID", "").strip()

    # Email / SMTP Delivery Configuration
    CALIO_EMAIL_MODE: str = os.getenv("CALIO_EMAIL_MODE", "dev_file").strip().lower()
    SMTP_HOST: str = os.getenv("SMTP_HOST", "").strip()
    SMTP_PORT: int = int(os.getenv("SMTP_PORT", "587"))
    SMTP_USERNAME: str = os.getenv("SMTP_USERNAME", "").strip()
    SMTP_PASSWORD: str = os.getenv("SMTP_PASSWORD", "").strip()
    SMTP_FROM_EMAIL: str = os.getenv("SMTP_FROM_EMAIL", "").strip()
    SMTP_USE_TLS: bool = os.getenv("SMTP_USE_TLS", "true").strip().lower() in ("true", "1", "yes")

    # CORS & Rate Limiting
    CORS_ORIGINS: str = os.getenv(
        "CORS_ORIGINS",
        "http://localhost,http://127.0.0.1,http://localhost:8000,http://127.0.0.1:8000",
    ).strip()
    RATE_LIMIT_ASR_PER_MINUTE: int = int(os.getenv("RATE_LIMIT_ASR_PER_MINUTE", "30"))
    RATE_LIMIT_REASON_PER_MINUTE: int = int(os.getenv("RATE_LIMIT_REASON_PER_MINUTE", "60"))
    RATE_LIMIT_LIVE_PER_MINUTE: int = int(os.getenv("RATE_LIMIT_LIVE_PER_MINUTE", "20"))

    # AssemblyAI Configuration
    _ASSEMBLYAI_API_KEY: str = os.getenv("ASSEMBLYAI_API_KEY", "").strip()

    # Token expiration in seconds (default: 60)
    TOKEN_EXPIRES_IN_SECONDS: int = int(os.getenv("TOKEN_EXPIRES_IN_SECONDS", "60"))

    # AssemblyAI Streaming API endpoints
    ASSEMBLYAI_TOKEN_URL: str = "https://streaming.assemblyai.com/v3/token"
    ASSEMBLYAI_WEBSOCKET_URL: str = "wss://streaming.assemblyai.com/v3/ws"

    # Groq LLM Configuration
    _GROQ_API_KEY: str = os.getenv("GROQ_API_KEY", "").strip()
    GROQ_MODEL: str = os.getenv("GROQ_MODEL", "openai/gpt-oss-20b").strip()
    GROQ_API_URL: str = "https://api.groq.com/openai/v1/chat/completions"

    # Gemini Live API Configuration
    _GEMINI_API_KEY: str = os.getenv("GEMINI_API_KEY", "").strip()
    GEMINI_LIVE_MODEL: str = os.getenv("GEMINI_LIVE_MODEL", "gemini-3.8-live").strip()
    # Speech-recognition hints for Indian accents (comma separated BCP-47 codes; empty = auto-detect)
    GEMINI_TRANSCRIPTION_LANGUAGES: str = os.getenv("GEMINI_TRANSCRIPTION_LANGUAGES", "en-IN,hi-IN,ta-IN").strip()
    # Words the recogniser should favour (names, brands, jargon). Comma separated.
    GEMINI_CUSTOM_VOCABULARY: str = os.getenv(
        "GEMINI_CUSTOM_VOCABULARY", "Hosur,Erode,Coimbatore,Tanglish,Hinglish"
    ).strip()
    # Voice activity detection tuning. Set GEMINI_TUNE_VAD=false to use Google defaults.
    GEMINI_TUNE_VAD: bool = os.getenv("GEMINI_TUNE_VAD", "true").strip().lower() in ("true", "1", "yes")
    GEMINI_VAD_SILENCE_MS: int = int(os.getenv("GEMINI_VAD_SILENCE_MS", "700"))
    GEMINI_VAD_PREFIX_PADDING_MS: int = int(os.getenv("GEMINI_VAD_PREFIX_PADDING_MS", "100"))
    GEMINI_AUTH_TOKENS_URL: str = "https://generativelanguage.googleapis.com/v1beta/auth_tokens"
    GEMINI_LIVE_WS_URL: str = (
        "wss://generativelanguage.googleapis.com/ws/"
        "google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained"
    )

    @property
    def assemblyai_api_key(self) -> str:
        return self._ASSEMBLYAI_API_KEY

    @property
    def groq_api_key(self) -> str:
        return self._GROQ_API_KEY

    @property
    def groq_model(self) -> str:
        return self.GROQ_MODEL

    @property
    def gemini_api_key(self) -> str:
        return self._GEMINI_API_KEY

    @property
    def gemini_live_model(self) -> str:
        return self.GEMINI_LIVE_MODEL

    @property
    def gemini_transcription_languages(self) -> List[str]:
        return [c.strip() for c in self.GEMINI_TRANSCRIPTION_LANGUAGES.split(",") if c.strip()]

    @property
    def gemini_custom_vocabulary(self) -> List[str]:
        return [w.strip() for w in self.GEMINI_CUSTOM_VOCABULARY.split(",") if w.strip()]

    def is_gemini_configured(self) -> bool:
        return (
            bool(self._GEMINI_API_KEY)
            and self._GEMINI_API_KEY != "your_gemini_api_key_here"
        )

    def is_api_key_configured(self) -> bool:
        return (
            bool(self._ASSEMBLYAI_API_KEY)
            and self._ASSEMBLYAI_API_KEY != "your_assemblyai_api_key_here"
        )

    def is_groq_configured(self) -> bool:
        return (
            bool(self._GROQ_API_KEY)
            and self._GROQ_API_KEY != "your_groq_api_key_here"
        )

    @property
    def is_production(self) -> bool:
        return self.ENV in ("production", "prod")

    @property
    def cors_origins_list(self) -> List[str]:
        origins = [o.strip() for o in self.CORS_ORIGINS.split(",") if o.strip()]
        return origins

    def validate_startup_security(self) -> None:
        """Validates critical security settings at application startup."""
        if self.JWT_ALGORITHM != "HS256":
            raise RuntimeError(f"Unsupported JWT_ALGORITHM '{self.JWT_ALGORITHM}'. Only HS256 is permitted.")

        if self.is_production:
            if not self.REQUIRE_AUTH:
                raise RuntimeError("Unsafe configuration: REQUIRE_AUTH=false is forbidden in production.")
            if not self.JWT_SECRET or self.JWT_SECRET == DEFAULT_DEV_JWT_SECRET or len(self.JWT_SECRET) < 32:
                raise RuntimeError(
                    "Unsafe configuration: JWT_SECRET must be set to a strong (>=32 char) secret in production."
                )
            if (
                not self.EMAIL_OTP_PEPPER
                or self.EMAIL_OTP_PEPPER == DEFAULT_DEV_EMAIL_OTP_PEPPER
                or len(self.EMAIL_OTP_PEPPER) < 32
            ):
                raise RuntimeError(
                    "Unsafe configuration: EMAIL_OTP_PEPPER must be set to a strong (>=32 char) secret in production."
                )
            if self.CALIO_EMAIL_MODE != "smtp":
                raise RuntimeError(
                    "Unsafe configuration: CALIO_EMAIL_MODE must be 'smtp' in production."
                )
            if "*" in self.cors_origins_list:
                raise RuntimeError("Unsafe configuration: Wildcard '*' CORS origin is forbidden in production.")
        else:
            if self.REQUIRE_AUTH and not self.JWT_SECRET:
                raise RuntimeError("JWT_SECRET must not be empty when REQUIRE_AUTH=true.")
            if self.JWT_SECRET == DEFAULT_DEV_JWT_SECRET:
                logger.warning("[Security] Using default development JWT_SECRET. Set a strong JWT_SECRET before production.")


settings = Settings()
