from typing import List, Optional
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    SUPABASE_URL: str = "http://localhost:54321"
    SUPABASE_SERVICE_ROLE_KEY: str = "placeholder-service-key"
    SUPABASE_ANON_KEY: Optional[str] = "placeholder-anon-key"
    SUPABASE_JWT_SECRET: Optional[str] = None
    SUPABASE_JWKS_URL: Optional[str] = None
    SUPABASE_JWT_ISSUER: Optional[str] = None
    SUPABASE_JWT_AUDIENCE: str = "authenticated"
    WEBHOOK_SECRET: Optional[str] = None

    # Comma-separated CORS origin allowlist (empty = deny cross-origin browsers)
    CORS_ORIGINS: str = ""

    # Force recompute rate limiting (seconds per session_id)
    FORCE_REANALYZE_COOLDOWN_SECONDS: int = 30

    # AI & Prediction Configuration (SDD 3.2.9 & 3.2.10)
    MIN_SESSIONS_FOR_PREDICTION: int = 5
    TARGET_ACCURACY: float = 90.0
    MIN_TEMPO_MS: int = 600
    MAX_TEMPO_MS: int = 5000

    # Service Configuration
    HOST: str = "0.0.0.0"
    PORT: int = 8000
    DEBUG: bool = False
    APP_NAME: str = "Stepping Grid Trainer AI & Analytics Service"
    APP_VERSION: str = "1.0.0"

    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    @property
    def cors_origins_list(self) -> List[str]:
        return [origin.strip() for origin in self.CORS_ORIGINS.split(",") if origin.strip() and origin.strip() != "*"]

    @property
    def resolved_jwt_issuer(self) -> str:
        if self.SUPABASE_JWT_ISSUER:
            return self.SUPABASE_JWT_ISSUER.rstrip("/")
        return f"{self.SUPABASE_URL.rstrip('/')}/auth/v1"

    @property
    def resolved_jwks_url(self) -> str:
        if self.SUPABASE_JWKS_URL:
            return self.SUPABASE_JWKS_URL
        return f"{self.SUPABASE_URL.rstrip('/')}/auth/v1/.well-known/jwks.json"


settings = Settings()
