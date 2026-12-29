import secrets
from functools import lru_cache
from pathlib import Path

from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

LOCAL_STATE_DIR = Path.home() / ".physioai"
# backend/.env, wherever the process was started from.
ENV_FILE = Path(__file__).resolve().parent.parent / ".env"


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=ENV_FILE, env_file_encoding="utf-8", extra="ignore")

    environment: str = "development"  # development | test | production

    # Supabase/Postgres connection string. Left empty in development, the app
    # starts an embedded local Postgres instead (see app/devdb.py).
    database_url: str | None = None

    jwt_secret: str | None = None
    # Applying to join as a physiotherapist is open to anyone and each
    # application notifies every admin, so it is limited: per address, and
    # across the whole site, in any hour (app.throttle).
    apply_limit_per_ip_per_hour: int = Field(default=3, ge=1)
    apply_limit_per_hour: int = Field(default=30, ge=1)

    @field_validator("database_url", "jwt_secret", mode="before")
    @classmethod
    def _blank_means_unset(cls, value: object) -> object:
        # .env.example ships these as "NAME=" with nothing after the equals sign,
        # which arrives here as an empty string rather than as missing.
        return None if isinstance(value, str) and not value.strip() else value

    jwt_algorithm: str = "HS256"
    access_token_minutes: int = 15
    refresh_token_days: int = 7
    idle_timeout_minutes: int = 30

    lockout_threshold: int = 5
    lockout_window_minutes: int = 15
    lockout_duration_minutes: int = 15

    invite_code_ttl_days: int = 7

    # How often the API looks for session reminders that have fallen due.
    # 0 switches the scheduler off (the tests drive it by hand).
    reminder_interval_seconds: int = Field(default=30, ge=0, le=3600)

    # A session whose form score is below this is put in its physiotherapist's
    # flagged queue (US 5.2). A session with a RED repetition always is.
    flag_score_below: int = Field(default=60, ge=0, le=100)

    # How far the clinics' clocks are ahead of UTC: Pakistan, which has no
    # summer time. Clinic hours and appointments are read on this clock.
    clinic_utc_offset_minutes: int = Field(default=300, ge=-720, le=840)

    cors_origin_regex: str = r"^https?://(localhost|127\.0\.0\.1)(:\d+)?$"

    argon2_time_cost: int = 3
    argon2_memory_kib: int = 65536

    # The first admin of a hosted database, created once by
    # `python -m app.first_admin`; everyone else is added from inside the app.
    first_admin_name: str = "Administrator"
    first_admin_email: str | None = None
    first_admin_password: str | None = None

    # Local demo accounts created by `python -m app.seed` (never in production).
    seed_admin_name: str = "Alex Morgan"
    seed_admin_email: str | None = None
    seed_admin_password: str | None = None
    seed_physio_name: str = "Dr. Sarah Malik"
    seed_physio_email: str | None = None
    seed_physio_password: str | None = None
    seed_patient_name: str = "Jane Cooper"
    seed_patient_email: str | None = None
    seed_patient_password: str | None = None
    # The team's own admin accounts (`python -m app.seed --team`): one
    # "Full Name <email>" per person, separated by commas, with one password.
    seed_team_admins: str = ""
    seed_team_password: str | None = None
    # The test patients' password (`--test-patients`); the demo patient's
    # when not set.
    seed_test_patient_password: str | None = None

    # The big-data stores (app/bigdata, docker-compose.bigdata.yml). PostgreSQL
    # stays the system of record; with this off nothing is sent anywhere else.
    bigdata_enabled: bool = False
    # Run the fan-out in the request's own thread instead of the background
    # worker. Only the tests want this, so they can look at the result at once.
    bigdata_inline: bool = False
    # Seconds a store is left alone after it failed, so a store that is down
    # costs one failed attempt every so often, not one per request.
    bigdata_retry_after_seconds: int = Field(default=30, ge=0, le=3600)

    # Object store (MinIO locally; any S3-compatible service works).
    s3_endpoint_url: str | None = "http://localhost:9000"
    s3_access_key: str = "physioai"
    s3_secret_key: str = "physioai-minio-secret"
    s3_region: str = "us-east-1"
    s3_lake_bucket: str = "physioai-lake"
    s3_reports_bucket: str = "physioai-reports"
    s3_models_bucket: str = "physioai-models"

    # Key-value store.
    redis_url: str = "redis://localhost:6379/0"
    # Column-family store.
    cassandra_hosts: str = "localhost"
    cassandra_port: int = 9042
    cassandra_keyspace: str = "physioai"
    # Graph store.
    neo4j_url: str = "bolt://localhost:7687"
    neo4j_user: str = "neo4j"
    neo4j_password: str = "physioai-graph"
    # Document store.
    mongo_url: str = "mongodb://localhost:27017"
    mongo_database: str = "physioai"
    # Vector store.
    qdrant_url: str = "http://localhost:6333"

    @property
    def is_production(self) -> bool:
        return self.environment == "production"

    def resolved_jwt_secret(self) -> str:
        if self.jwt_secret:
            if self.is_production and len(self.jwt_secret) < 32:
                raise RuntimeError("JWT_SECRET must be at least 32 characters in production")
            return self.jwt_secret
        if self.is_production:
            raise RuntimeError("JWT_SECRET must be set in production")
        # Development convenience: one random secret per machine, kept outside the
        # repository so sessions survive server reloads.
        path = LOCAL_STATE_DIR / "dev_jwt_secret"
        if not path.exists():
            LOCAL_STATE_DIR.mkdir(parents=True, exist_ok=True)
            path.write_text(secrets.token_urlsafe(48), encoding="utf-8")
        return path.read_text(encoding="utf-8").strip()


@lru_cache
def get_settings() -> Settings:
    return Settings()
