import importlib.util
import json
import os
import shutil
import tempfile
import uuid
from collections.abc import Iterator
from datetime import datetime, timedelta
from pathlib import Path

import pytest

# Settings are read once at import time, so the test environment is fixed before
# anything from `app` is imported.
os.environ["ENVIRONMENT"] = "test"
os.environ["JWT_SECRET"] = "test-secret-not-used-anywhere-else-0123456789"
os.environ["ARGON2_TIME_COST"] = "1"
os.environ["ARGON2_MEMORY_KIB"] = "64"
# Reminders are sent by calling the scheduler's pass directly, at chosen times.
os.environ["REMINDER_INTERVAL_SECONDS"] = "0"

_embedded_dir: Path | None = None
if os.environ.get("TEST_DATABASE_URL"):
    # The suite drops and rebuilds the whole schema, so it must never be pointed
    # at a database that holds real data.
    if "test" not in os.environ["TEST_DATABASE_URL"].rsplit("/", 1)[-1]:
        raise RuntimeError("TEST_DATABASE_URL must name a database containing 'test'")
    os.environ["DATABASE_URL"] = os.environ["TEST_DATABASE_URL"]
else:
    from app.devdb import start_embedded_postgres

    _embedded_dir = Path(tempfile.mkdtemp(prefix="physioai-test-pg-"))
    os.environ["DATABASE_URL"] = start_embedded_postgres(_embedded_dir, "physioai_test")

from alembic import command  # noqa: E402
from alembic.config import Config  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import text  # noqa: E402
from sqlalchemy.orm import Session  # noqa: E402

from app import clock, rls  # noqa: E402
from app.db import Base, get_engine  # noqa: E402
from app.main import app  # noqa: E402
from app.models import (  # noqa: E402
    Account,
    ExerciseTemplate,
    InviteCode,
    PatientAssignment,
    PhysiotherapistProfile,
    Role,
)
from app.security import hash_password  # noqa: E402

BACKEND_DIR = Path(__file__).resolve().parent.parent


def _load_migration(name: str):
    spec = importlib.util.spec_from_file_location(
        name, BACKEND_DIR / "migrations" / "versions" / f"{name}.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# What migration 0024 registered: the production reference model.
REFERENCE_MIGRATION = _load_migration("0024_reference_model_registry")
PASSWORD = "Correct-Horse-9"
# Names of the exercises the migrations insert, read before the first test
# empties the tables.
SEEDED_EXERCISES: list[str] = []
# Slug -> (camera view, instructions) of those exercises.
SEEDED_VIEWS: dict[str, tuple[str, str]] = {}
SEEDED_CHECKS: dict[str, list[str]] = {}
# Every column of those exercises as the migrations left them, so a test can
# put the real five back after the tables are emptied between tests.
SEEDED_TEMPLATES: list[dict] = []


@pytest.fixture(scope="session", autouse=True)
def _schema() -> Iterator[None]:
    """Builds the schema with the real migrations, so they are tested too."""
    engine = get_engine()
    with engine.begin() as conn:
        conn.execute(text("DROP SCHEMA public CASCADE"))
        conn.execute(text("CREATE SCHEMA public"))
    config = Config(str(BACKEND_DIR / "alembic.ini"))
    config.set_main_option("script_location", str(BACKEND_DIR / "migrations"))
    command.upgrade(config, "head")
    with engine.connect() as conn:
        rows = conn.execute(text("SELECT name FROM exercise_templates ORDER BY name"))
        SEEDED_EXERCISES.extend(row[0] for row in rows)
        rows = conn.execute(text("SELECT slug, camera_view, instructions FROM exercise_templates"))
        SEEDED_VIEWS.update({row[0]: (row[1], row[2]) for row in rows})
        rows = conn.execute(text("SELECT slug, checks FROM exercise_templates"))
        SEEDED_CHECKS.update({row[0]: [c["key"] for c in row[1]] for row in rows})
        SEEDED_TEMPLATES.extend(
            dict(row) for row in conn.execute(text("SELECT * FROM exercise_templates")).mappings()
        )
    yield
    engine.dispose()
    if _embedded_dir is not None:
        from app import devdb

        for server in devdb._servers.values():
            server.cleanup()
        shutil.rmtree(_embedded_dir, ignore_errors=True)


@pytest.fixture(autouse=True)
def _clean_tables() -> None:
    tables = ", ".join(f'"{t.name}"' for t in Base.metadata.sorted_tables)
    with get_engine().begin() as conn:
        conn.execute(text(f"TRUNCATE {tables} RESTART IDENTITY CASCADE"))
        # What migration 0013 leaves behind: the rule is the production model.
        conn.execute(
            text(
                "INSERT INTO scoring_models (version, kind, status, record, registered_at) "
                "VALUES ('rules-1', 'rule', 'production', '{}', now())"
            )
        )
        # And what migration 0024 adds: personal-2 is the production reference
        # model, with its held-out evaluation.
        record = REFERENCE_MIGRATION.RECORD
        conn.execute(
            text(
                "INSERT INTO scoring_models (version, kind, status, record, registered_at) "
                "VALUES (:version, 'reference', 'production', CAST(:record AS json), now())"
            ),
            {"version": REFERENCE_MIGRATION.VERSION, "record": json.dumps(record)},
        )
        conn.execute(
            text(
                "INSERT INTO model_evaluations (id, model_version, eval_set, agreement, balanced_accuracy, "
                "repetitions, metrics, source, created_at) VALUES (gen_random_uuid(), :version, :eval_set, "
                ":agreement, :balanced, :repetitions, CAST(:metrics AS json), 'training_record', now())"
            ),
            {
                "version": REFERENCE_MIGRATION.VERSION,
                "eval_set": REFERENCE_MIGRATION.EVAL_SET,
                "agreement": record["test"]["agreement"],
                "balanced": record["test"]["balanced_accuracy"],
                "repetitions": record["test"]["repetitions"],
                "metrics": json.dumps(record["test"]),
            },
        )


@pytest.fixture
def db() -> Iterator[Session]:
    # The tests' own view of the database is the system's: they set things
    # up and look at what was stored, for every patient at once.
    with rls.as_system(Session(get_engine(), expire_on_commit=False)) as session:
        yield session


@pytest.fixture
def client() -> Iterator[TestClient]:
    with TestClient(app) as test_client:
        yield test_client


class Clock:
    def __init__(self, monkeypatch: pytest.MonkeyPatch) -> None:
        self._now = clock.utcnow()
        monkeypatch.setattr(clock, "utcnow", lambda: self._now)

    def now(self) -> datetime:
        return self._now

    def advance(self, **delta: float) -> None:
        self._now += timedelta(**delta)


@pytest.fixture
def time(monkeypatch: pytest.MonkeyPatch) -> Clock:
    return Clock(monkeypatch)


CHECK = {
    "key": "knee_valgus",
    "label": "Knee alignment",
    "measure": "Inward deviation of the knees",
    "unit": "degrees",
    "info": 5,
    "amber": 10,
    "red": 15,
    "corrective_message": "Keep your knees in line with your toes.",
}


class Factory:
    def __init__(self, db: Session) -> None:
        self.db = db

    def account(
        self, role: Role, email: str | None = None, *, active: bool = True, verified: bool = True, **extra
    ) -> Account:
        """[verified]: a physiotherapist comes with a checked registration, as
        every working one has; False leaves them without a profile, for the
        onboarding tests to give them one."""
        account = Account(
            id=uuid.uuid4(),
            full_name=extra.pop("full_name", f"Test {role.value.title()}"),
            email=email or f"{role.value}-{uuid.uuid4().hex[:8]}@example.test",
            password_hash=hash_password(PASSWORD),
            role=role,
            is_active=active,
            created_at=clock.utcnow(),
            **extra,
        )
        self.db.add(account)
        if role == Role.physiotherapist and verified:
            self.db.flush()
            self.db.add(
                PhysiotherapistProfile(
                    account_id=account.id,
                    submitted_at=account.created_at,
                    status="verified",
                    review_method="existing_account",
                    reviewed_at=account.created_at,
                )
            )
        self.db.commit()
        return account

    def invite(
        self, physio: Account, *, code: str = "PHY-TEST-CODE", expires_in_days: float = 7
    ) -> InviteCode:
        now = clock.utcnow()
        invite = InviteCode(
            code=code,
            physiotherapist_id=physio.id,
            created_at=now,
            expires_at=now + timedelta(days=expires_in_days),
        )
        self.db.add(invite)
        self.db.commit()
        return invite

    def exercise(self, name: str = "Squats", *, active: bool = True, **extra) -> ExerciseTemplate:
        now = clock.utcnow()
        template = ExerciseTemplate(
            slug=name.lower().replace(" ", "-"),
            name=name,
            domain=extra.pop("domain", "Functional rehabilitation"),
            body_area=extra.pop("body_area", "whole_body"),
            primary_targets=extra.pop("primary_targets", "Quadriceps, glutes"),
            target_joints=extra.pop("target_joints", ["hip", "knee", "ankle"]),
            movement_pattern=extra.pop("movement_pattern", "Bend the hips and knees, then stand."),
            instructions=extra.pop("instructions", "Stand tall, bend your knees, then stand back up."),
            checks=extra.pop("checks", [CHECK]),
            is_active=active,
            version=1,
            created_at=now,
            updated_at=now,
            **extra,
        )
        self.db.add(template)
        self.db.commit()
        return template

    def patient_of(self, physio: Account, email: str | None = None) -> Account:
        patient = self.account(Role.patient, email)
        self.db.add(
            PatientAssignment(patient_id=patient.id, physiotherapist_id=physio.id, assigned_at=clock.utcnow())
        )
        self.db.commit()
        return patient


@pytest.fixture
def make(db: Session) -> Factory:
    return Factory(db)


def sign_in(client: TestClient, account: Account, password: str = PASSWORD, **extra) -> dict:
    response = client.post(
        "/api/v1/auth/login", json={"identifier": account.email, "password": password, **extra}
    )
    assert response.status_code == 200, response.text
    return response.json()


def bearer(tokens: dict) -> dict[str, str]:
    return {"Authorization": f"Bearer {tokens['tokens']['access_token']}"}
