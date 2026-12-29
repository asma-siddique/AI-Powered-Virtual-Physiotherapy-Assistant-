import enum
import uuid
from datetime import date, datetime
from typing import Any

from sqlalchemy import (
    JSON,
    BigInteger,
    Boolean,
    CheckConstraint,
    Date,
    DateTime,
    Enum,
    Float,
    ForeignKey,
    Identity,
    Index,
    Integer,
    LargeBinary,
    SmallInteger,
    String,
    Text,
    UniqueConstraint,
    false,
    text,
    true,
)
from sqlalchemy.orm import Mapped, deferred, mapped_column

from app.db import Base


class Role(enum.StrEnum):
    patient = "patient"
    physiotherapist = "physiotherapist"
    admin = "admin"


class Account(Base):
    __tablename__ = "accounts"
    __table_args__ = (
        CheckConstraint("email IS NOT NULL OR mobile IS NOT NULL", name="ck_accounts_has_identifier"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    full_name: Mapped[str] = mapped_column(String(120))
    email: Mapped[str | None] = mapped_column(String(254), unique=True)
    mobile: Mapped[str | None] = mapped_column(String(20), unique=True)
    password_hash: Mapped[str] = mapped_column(String(255))
    # Exactly one role per account: a single NOT NULL column, never a join table.
    role: Mapped[Role] = mapped_column(
        Enum(Role, name="account_role", values_callable=lambda e: [m.value for m in e])
    )
    is_active: Mapped[bool] = mapped_column(Boolean, default=True, server_default=true())
    # Set while the password is one an admin issued: nothing but choosing a new
    # password is allowed until the holder replaces it.
    must_change_password: Mapped[bool] = mapped_column(Boolean, default=False, server_default=false())
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class PatientAssignment(Base):
    """Which physiotherapist is responsible for a patient. Rows are closed with
    ended_at instead of being overwritten, so reassignment keeps its history."""

    __tablename__ = "patient_assignments"
    __table_args__ = (
        Index(
            "uq_patient_assignments_active",
            "patient_id",
            unique=True,
            postgresql_where=text("ended_at IS NULL"),
        ),
        Index("ix_patient_assignments_physiotherapist", "physiotherapist_id"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    physiotherapist_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    assigned_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    ended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class InviteCode(Base):
    __tablename__ = "invite_codes"
    __table_args__ = (Index("ix_invite_codes_physiotherapist", "physiotherapist_id"),)

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    code: Mapped[str] = mapped_column(String(16), unique=True)
    physiotherapist_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    redeemed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    redeemed_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))


class PhysiotherapistProfile(Base):
    """A physiotherapist's professional registration, and whether an admin
    has checked it. One row per physiotherapist account.

    The app never checks a registration by itself: an admin looks the number
    up on the council's own website and records the decision here, with who
    made it, when, how, and why when it is rejected (migration 0019)."""

    __tablename__ = "physiotherapist_profiles"
    __table_args__ = (
        CheckConstraint(
            "status IN ('pending', 'verified', 'rejected')", name="ck_physiotherapist_profiles_status"
        ),
        CheckConstraint(
            "review_method IN ('existing_account', 'seeded', 'manual')",
            name="ck_physiotherapist_profiles_review_method",
        ),
        # A decision always says when and how it was made; a pending one has neither.
        CheckConstraint(
            "(status = 'pending') = (reviewed_at IS NULL AND review_method IS NULL)",
            name="ck_physiotherapist_profiles_review_recorded",
        ),
        # Only accounts that existed before onboarding may have no registration.
        CheckConstraint(
            "(licence_number IS NOT NULL AND council IS NOT NULL) "
            "OR COALESCE(review_method, '') IN ('existing_account', 'seeded')",
            name="ck_physiotherapist_profiles_registration",
        ),
        CheckConstraint(
            "review_note IS NULL OR char_length(review_note) BETWEEN 1 AND 500",
            name="ck_physiotherapist_profiles_review_note_length",
        ),
        # One registration cannot be claimed by two accounts. A rejected claim
        # does not count, so a false one cannot keep the real holder out.
        Index(
            "uq_physiotherapist_profiles_registration",
            "council",
            "licence_number",
            unique=True,
            postgresql_where=text("licence_number IS NOT NULL AND status <> 'rejected'"),
        ),
        # The admin's queue: oldest applications first.
        Index("ix_physiotherapist_profiles_status", "status", "submitted_at"),
    )

    account_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"), primary_key=True)
    # The registration number as given by the physiotherapist, and the council
    # that issued it by its short name in app/schemas.py COUNCILS ("AHPC").
    licence_number: Mapped[str | None] = mapped_column(String(40))
    council: Mapped[str | None] = mapped_column(String(120))
    status: Mapped[str] = mapped_column(String(10), default="pending", server_default="pending")
    submitted_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    # How the decision was made: "manual" when an admin checked the council's
    # website, "existing_account" for accounts made before onboarding existed,
    # "seeded" for the demo physiotherapist that app/seed.py creates.
    # A new way to verify gets a new value here, not a new table.
    review_method: Mapped[str | None] = mapped_column(String(20))
    reviewed_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))
    reviewed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # Why it was rejected, shown to the physiotherapist.
    review_note: Mapped[str | None] = mapped_column(Text)


class ConsentRecord(Base):
    """A patient's explicit acknowledgment of one version of the advisory.
    Rows are only ever added: a new version of the wording gets a new row."""

    __tablename__ = "consents"
    __table_args__ = (
        UniqueConstraint("account_id", "disclaimer_version", name="uq_consents_account_version"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    account_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    disclaimer_version: Mapped[str] = mapped_column(String(20))
    acknowledged_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    ip: Mapped[str | None] = mapped_column(String(45))
    user_agent: Mapped[str | None] = mapped_column(String(255))


class AuthSession(Base):
    """One signed-in device. Holds the hash of the current refresh token and the
    one it replaced, so a replayed old token can be detected."""

    __tablename__ = "auth_sessions"
    __table_args__ = (
        Index("ix_auth_sessions_account", "account_id"),
        Index("ix_auth_sessions_previous_hash", "previous_refresh_token_hash"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    account_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    refresh_token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    previous_refresh_token_hash: Mapped[str | None] = mapped_column(String(64))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    last_seen_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    user_agent: Mapped[str | None] = mapped_column(String(255))
    ip: Mapped[str | None] = mapped_column(String(45))


class LoginAttempt(Base):
    __tablename__ = "login_attempts"
    __table_args__ = (Index("ix_login_attempts_subject_time", "subject_key", "created_at"),)

    id: Mapped[int] = mapped_column(BigInteger, Identity(), primary_key=True)
    # "acct:<uuid>" for a real account, "ident:<sha256>" otherwise, so lockout
    # follows the account (not the IP) and behaves the same for unknown identifiers.
    subject_key: Mapped[str] = mapped_column(String(80))
    succeeded: Mapped[bool] = mapped_column(Boolean)
    ip: Mapped[str | None] = mapped_column(String(45))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class AuditLog(Base):
    __tablename__ = "audit_log"
    __table_args__ = (Index("ix_audit_log_created", "created_at"),)

    id: Mapped[int] = mapped_column(BigInteger, Identity(), primary_key=True)
    actor_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))
    action: Mapped[str] = mapped_column(String(80), index=True)
    target_type: Mapped[str | None] = mapped_column(String(40))
    target_id: Mapped[str | None] = mapped_column(String(64))
    detail: Mapped[dict[str, Any]] = mapped_column(JSON, default=dict)
    ip: Mapped[str | None] = mapped_column(String(45))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Difficulty(enum.StrEnum):
    easy = "easy"
    medium = "medium"
    hard = "hard"


class ExerciseTemplate(Base):
    """One exercise the system can score: its clinical profile and the checks
    that decide RED / AMBER / INFO feedback. `version` goes up on every edit, so
    a session can record which version of the thresholds it was scored with and
    is never rescored when they change."""

    __tablename__ = "exercise_templates"

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    slug: Mapped[str] = mapped_column(String(60), unique=True)
    name: Mapped[str] = mapped_column(String(80))
    domain: Mapped[str] = mapped_column(String(80))
    body_area: Mapped[str] = mapped_column(String(30))
    primary_targets: Mapped[str] = mapped_column(String(160))
    target_joints: Mapped[list[str]] = mapped_column(JSON)
    movement_pattern: Mapped[str] = mapped_column(Text)
    instructions: Mapped[str] = mapped_column(Text)
    checks: Mapped[list[dict[str, Any]]] = mapped_column(JSON)
    # "front" or "side": which way the patient faces the camera. Some checks
    # only measure what they claim from one side (migration 0015).
    camera_view: Mapped[str] = mapped_column(String(5), default="front", server_default="front")
    is_active: Mapped[bool] = mapped_column(Boolean, default=True, server_default=true())
    version: Mapped[int] = mapped_column(Integer, default=1, server_default="1")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class ExercisePlan(Base):
    """A plan assigned to one patient. Assigning a new plan archives the old one
    (archived_at) instead of changing it, so the plan in force on any past date
    can be reconstructed."""

    __tablename__ = "exercise_plans"
    __table_args__ = (
        Index(
            "uq_exercise_plans_active",
            "patient_id",
            unique=True,
            postgresql_where=text("archived_at IS NULL"),
        ),
        Index("ix_exercise_plans_patient", "patient_id", "created_at"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    physiotherapist_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    name: Mapped[str] = mapped_column(String(80))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    archived_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # The prescribed frequency: the days of the week to exercise on, Monday 0
    # to Sunday 6.
    frequency_days: Mapped[list[int]] = mapped_column(JSON, server_default="[0, 1, 2, 3, 4, 5, 6]")


class ReminderSettings(Base):
    """When a patient wants to be reminded of their exercises. A patient with
    no row has the defaults: reminders on, at six in the evening."""

    __tablename__ = "reminder_settings"
    __table_args__ = (
        CheckConstraint("time_minutes BETWEEN 0 AND 1439", name="ck_reminder_settings_time"),
        CheckConstraint(
            "utc_offset_minutes IS NULL OR utc_offset_minutes BETWEEN -720 AND 840",
            name="ck_reminder_settings_offset",
        ),
    )

    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"), primary_key=True)
    enabled: Mapped[bool] = mapped_column(Boolean)
    # Minutes after midnight, on the patient's own clock.
    time_minutes: Mapped[int] = mapped_column(Integer)
    # How far the patient's clock is ahead of UTC, as their app last reported
    # it. Empty until it has: no reminder can be timed without it.
    utc_offset_minutes: Mapped[int | None] = mapped_column(Integer)
    updated_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class SessionReminder(Base):
    """A reminder that was sent: one for a plan on a day of the patient's
    calendar, which is what stops a second one going out."""

    __tablename__ = "session_reminders"
    __table_args__ = (UniqueConstraint("plan_id", "local_date", name="uq_session_reminders_plan_day"),)

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    plan_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_plans.id"))
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    local_date: Mapped[date] = mapped_column(Date)
    sent_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class PlanExercise(Base):
    __tablename__ = "plan_exercises"
    __table_args__ = (UniqueConstraint("plan_id", "position", name="uq_plan_exercises_position"),)

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    plan_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_plans.id"))
    exercise_template_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_templates.id"))
    position: Mapped[int] = mapped_column(Integer)
    sets: Mapped[int] = mapped_column(Integer)
    reps: Mapped[int] = mapped_column(Integer)
    rest_seconds: Mapped[int] = mapped_column(Integer)
    difficulty: Mapped[Difficulty] = mapped_column(
        Enum(Difficulty, name="plan_difficulty", values_callable=lambda e: [m.value for m in e])
    )
    note: Mapped[str | None] = mapped_column(String(200))
    # Goes up with every edit. A session records the revision it was performed
    # against together with its own copy of the numbers, so a later edit can
    # never change what an already completed session was scored on.
    revision: Mapped[int] = mapped_column(Integer, default=1, server_default="1")
    updated_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class PrescriptionEdit(Base):
    """One saved change to a prescription: for each edited field, the value
    before and after. Rows are only ever added, so the full history of a
    prescription can always be read back in order."""

    __tablename__ = "prescription_edits"
    __table_args__ = (Index("ix_prescription_edits_plan", "plan_id", "edited_at"),)

    id: Mapped[int] = mapped_column(BigInteger, Identity(), primary_key=True)
    plan_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_plans.id"))
    plan_exercise_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("plan_exercises.id"))
    edited_by: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    edited_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    # The revision of the prescription this edit produced.
    revision: Mapped[int] = mapped_column(Integer)
    # {"sets": {"from": 3, "to": 4}, ...}
    changes: Mapped[dict[str, Any]] = mapped_column(JSON)


class ExerciseSession(Base):
    """One time a patient performed an exercise in front of the camera. A row
    only exists once the camera pre-check has passed. The prescription, the
    template version and the thresholds are copied in at the start, so editing
    the plan or the exercise afterwards never changes this session."""

    __tablename__ = "exercise_sessions"
    __table_args__ = (
        CheckConstraint(
            "status IN ('active', 'paused', 'completed', 'abandoned')", name="ck_exercise_sessions_status"
        ),
        # A paused session is still the patient's one session under way.
        Index(
            "uq_exercise_sessions_active",
            "patient_id",
            unique=True,
            postgresql_where=text("status IN ('active', 'paused')"),
        ),
        Index("ix_exercise_sessions_patient", "patient_id", "started_at"),
        CheckConstraint(
            "form_score IS NULL OR form_score BETWEEN 0 AND 100", name="ck_exercise_sessions_form_score"
        ),
        Index(
            "ix_exercise_sessions_flagged",
            "flagged_at",
            postgresql_where=text("flagged_at IS NOT NULL"),
        ),
        Index("ix_exercise_sessions_history", "patient_id", "exercise_template_id", "ended_at"),
        CheckConstraint(
            "(pain_before IS NULL OR pain_before BETWEEN 0 AND 10) "
            "AND (pain_after IS NULL OR pain_after BETWEEN 0 AND 10)",
            name="ck_exercise_sessions_pain",
        ),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    plan_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_plans.id"))
    plan_exercise_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("plan_exercises.id"))
    exercise_template_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_templates.id"))
    template_version: Mapped[int] = mapped_column(Integer)
    checks: Mapped[list[dict[str, Any]]] = mapped_column(JSON)
    prescription_revision: Mapped[int] = mapped_column(Integer)
    sets: Mapped[int] = mapped_column(Integer)
    reps: Mapped[int] = mapped_column(Integer)
    rest_seconds: Mapped[int] = mapped_column(Integer)
    difficulty: Mapped[str] = mapped_column(String(10))
    status: Mapped[str] = mapped_column(String(12))
    started_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    ended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # What the camera check measured and the thresholds it was judged against.
    precheck: Mapped[dict[str, Any]] = mapped_column(JSON)
    # Written once, when the session ends: how many repetitions of each tier
    # it holds, its form score and the version of the rule that produced it.
    # The score stays empty when there was nothing to score; it is never 0 by
    # default.
    totals: Mapped[dict[str, Any] | None] = mapped_column(JSON)
    form_score: Mapped[int | None] = mapped_column(Integer)
    scored_repetitions: Mapped[int | None] = mapped_column(Integer)
    # From the start of the session: the model that is to score it. A session
    # keeps the model it started with, whatever is promoted meanwhile.
    scoring_version: Mapped[str | None] = mapped_column(String(80))
    # The patient's reference the session is judged against, when it is
    # scored by app.personal (migration 0016).
    reference_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("exercise_references.id"))
    # The production classifier when the session started, which judges every
    # repetition whatever scores the session: beside the patient's reference
    # its verdict is kept as a second opinion (migration 0023). Empty when
    # the rule was in production.
    classifier_version: Mapped[str | None] = mapped_column(ForeignKey("scoring_models.version"))
    # Set when the session needs a physiotherapist's attention: a RED
    # repetition ("red") or a score below the threshold in force ("low_score").
    flagged_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    flag_reasons: Mapped[list[str] | None] = mapped_column(JSON)
    flag_threshold: Mapped[int | None] = mapped_column(Integer)
    reviewed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    reviewed_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))
    # How much pain the patient reported before and after, 0 to 10. Always
    # optional: empty means they chose not to answer, never 0.
    pain_before: Mapped[int | None] = mapped_column(SmallInteger)
    pain_after: Mapped[int | None] = mapped_column(SmallInteger)
    # Repetitions the app counted but the API did not judge, because the
    # camera was tracked too slowly to trust them (SCRUM-345).
    slow_tracking_repetitions: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    patient_note: Mapped[str | None] = mapped_column(String(500))
    # The physiotherapist's own note on the session.
    clinician_note: Mapped[str | None] = mapped_column(String(2000))
    clinician_note_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))
    clinician_note_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # How long each repetition's feedback took to appear on the patient's
    # screen after the movement ended, in milliseconds, as the app measured
    # it (US 3.4: within 300 ms). Empty when the app sent none (migration 0026).
    feedback_ms: Mapped[list[int] | None] = mapped_column(JSON(none_as_null=True))


class SessionRepetition(Base):
    """One counted repetition of a session, with what was measured during it
    and how the server classified it against the session's own thresholds.
    This row is the stored event behind any feedback the patient is shown."""

    __tablename__ = "session_repetitions"
    __table_args__ = (
        # The app makes the key once per repetition, so a retry stores nothing new.
        UniqueConstraint("session_id", "client_key", name="uq_session_repetitions_key"),
        UniqueConstraint("session_id", "set_number", "rep_number", name="uq_session_repetitions_place"),
        CheckConstraint("tier IN ('ok', 'info', 'amber', 'red')", name="ck_session_repetitions_tier"),
        Index("ix_session_repetitions_session", "session_id", "created_at"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    session_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_sessions.id"))
    client_key: Mapped[uuid.UUID] = mapped_column()
    set_number: Mapped[int] = mapped_column(Integer)
    rep_number: Mapped[int] = mapped_column(Integer)
    # Milliseconds since the session started, on the device's clock.
    started_ms: Mapped[int] = mapped_column(Integer)
    ended_ms: Mapped[int] = mapped_column(Integer)
    # Check key -> worst value seen during the repetition, or null when the
    # body parts it needs were not clearly in view.
    measures: Mapped[dict[str, Any]] = mapped_column(JSON)
    tier: Mapped[str] = mapped_column(String(8))
    feedback: Mapped[list[dict[str, Any]]] = mapped_column(JSON)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    # Set when the patient acknowledges the corrective message of a RED repetition.
    acknowledged_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # How likely the session's classifier thought this repetition correct, 0
    # to 1, and which model said so. Empty when no classifier judged it.
    correct_probability: Mapped[float | None] = mapped_column(Float)
    model_version: Mapped[str | None] = mapped_column(String(80))
    # The repetition's joint angles, resampled (app.personal.encode), kept for
    # the first repetitions of a session so a physiotherapist can make the
    # patient's reference from them. Angles only, never a picture.
    series: Mapped[list[list[float | None]] | None] = deferred(mapped_column(JSON(none_as_null=True)))
    # How far it was from the patient's reference, in degrees, when the
    # session was judged against one.
    reference_distance: Mapped[float | None] = mapped_column(Float)
    # What the session's classifier (classifier_version) made of it, 0 to 1,
    # whether or not it is what scores the session (migration 0023).
    classifier_probability: Mapped[float | None] = mapped_column(Float)
    # What the checks that are not validated yet would have said, for the
    # physiotherapist only (app.severity.review, migration 0022).
    review: Mapped[list[dict[str, Any]] | None] = mapped_column(JSON(none_as_null=True))


class SessionPause(Base):
    """A time a session was paused for a reason other than a RED repetition,
    kept so the physiotherapist can see it in the session's review (migration
    0027). For now the only reason is that the patient stayed out of the
    camera's view. A RED pause stays with its repetition (acknowledged_at)."""

    __tablename__ = "session_pauses"
    __table_args__ = (
        CheckConstraint("reason IN ('out_of_view')", name="ck_session_pauses_reason"),
        CheckConstraint("outcome IN ('resumed', 'session_ended')", name="ck_session_pauses_outcome"),
        # A pause has an outcome exactly when it has ended.
        CheckConstraint("(ended_at IS NULL) = (outcome IS NULL)", name="ck_session_pauses_ended"),
        CheckConstraint("ended_at IS NULL OR ended_at >= started_at", name="ck_session_pauses_order"),
        # At most one open pause per session: it is never waiting on two.
        Index(
            "uq_session_pauses_open",
            "session_id",
            unique=True,
            postgresql_where=text("ended_at IS NULL"),
        ),
        Index("ix_session_pauses_session", "session_id", "started_at"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    session_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_sessions.id"))
    # Why it paused: out_of_view.
    reason: Mapped[str] = mapped_column(String(16))
    # On the server's clock.
    started_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    # How long the app had not seen the patient when it asked for the pause,
    # in milliseconds. Empty for a reason that is not about the camera.
    out_of_view_ms: Mapped[int | None] = mapped_column(Integer)
    # Empty while the session is still waiting on it.
    ended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # resumed | session_ended; empty while it is open.
    outcome: Mapped[str | None] = mapped_column(String(16))


class ExerciseReference(Base):
    """A patient's own correct way of doing one exercise: two repetitions a
    physiotherapist saw done correctly, averaged (app.personal). Later
    sessions of that exercise are judged against it. Setting a new one
    retires the old one, which is kept, so every session can still be traced
    to the reference that judged it."""

    __tablename__ = "exercise_references"
    __table_args__ = (
        Index(
            "uq_exercise_references_current",
            "patient_id",
            "exercise_template_id",
            unique=True,
            postgresql_where=text("retired_at IS NULL"),
        ),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    exercise_template_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("exercise_templates.id"))
    # The repetitions it was made from.
    repetition_ids: Mapped[list[str]] = mapped_column(JSON)
    # Their mean, as app.personal.encode stores a repetition.
    series: Mapped[list[list[float | None]]] = deferred(mapped_column(JSON))
    created_by: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    retired_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    retired_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))


class RepetitionLabel(Base):
    """A physiotherapist's own judgment of one repetition they watched: done
    correctly or not, how serious they would call it, and which checks were
    wrong. These are the expert labels the app is validated against on its
    own patients (migration 0026): the severity agreement of US 3.4, the
    accuracy of US 4.1 across sessions, and the evidence a review-only check
    needs before it is validated. One per repetition; the latest replaces the
    earlier one, and every change is in the audit log."""

    __tablename__ = "repetition_labels"
    __table_args__ = (
        UniqueConstraint("repetition_id", name="uq_repetition_labels_repetition"),
        CheckConstraint(
            "tier IS NULL OR tier IN ('ok', 'info', 'amber', 'red')", name="ck_repetition_labels_tier"
        ),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    repetition_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("session_repetitions.id"))
    # Whose repetition, so the row is protected like the repetition itself.
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    correct: Mapped[bool] = mapped_column(Boolean)
    # The tier the physiotherapist would give it; empty when they did not say.
    tier: Mapped[str | None] = mapped_column(String(8))
    # The checks the physiotherapist saw go wrong, by key.
    wrong_checks: Mapped[list[str]] = mapped_column(JSON)
    note: Mapped[str | None] = mapped_column(String(300))
    labelled_by: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Notification(Base):
    """Something a person should know about, shown in the app's notification
    list. Unread while read_at is empty."""

    __tablename__ = "notifications"
    __table_args__ = (Index("ix_notifications_recipient", "recipient_id", "created_at"),)

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    recipient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    kind: Mapped[str] = mapped_column(String(40))
    title: Mapped[str] = mapped_column(String(120))
    body: Mapped[str] = mapped_column(String(400))
    # Where in the app this notification leads, e.g. "/patient/plan".
    link: Mapped[str | None] = mapped_column(String(200))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class ScoringModel(Base):
    """Something that can score a session: the transparent rule or a trained
    classifier (US 4.1), with the record of how it was made. Exactly one is
    the production model at any moment (US 4.3)."""

    __tablename__ = "scoring_models"
    __table_args__ = (
        CheckConstraint("kind IN ('rule', 'classifier')", name="ck_scoring_models_kind"),
        CheckConstraint("status IN ('candidate', 'production', 'retired')", name="ck_scoring_models_status"),
        CheckConstraint(
            "kind = 'rule' OR (weights IS NOT NULL AND weights_sha256 IS NOT NULL)",
            name="ck_scoring_models_weights",
        ),
        Index(
            "uq_scoring_models_production",
            "status",
            unique=True,
            postgresql_where=text("status = 'production'"),
        ),
    )

    version: Mapped[str] = mapped_column(String(80), primary_key=True)
    kind: Mapped[str] = mapped_column(String(12))
    status: Mapped[str] = mapped_column(String(12))
    # The training record as ml/ wrote it: data checksums, settings, results.
    record: Mapped[dict[str, Any]] = mapped_column(JSON)
    # Kept in the database, so going back to an earlier model needs no
    # deployment. Loaded only when the model is run.
    weights: Mapped[bytes | None] = deferred(mapped_column(LargeBinary))
    weights_sha256: Mapped[str | None] = mapped_column(String(64))
    registered_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    registered_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))


class ModelEvaluation(Base):
    """One model scored against one held-out set. Never changed or deleted:
    the database refuses (migration 0013)."""

    __tablename__ = "model_evaluations"
    __table_args__ = (
        CheckConstraint("agreement BETWEEN 0 AND 1", name="ck_model_evaluations_agreement"),
        Index("ix_model_evaluations_model", "model_version", "created_at"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    model_version: Mapped[str] = mapped_column(ForeignKey("scoring_models.version"))
    # Names the held-out set, so two models can be compared on the same one.
    eval_set: Mapped[str] = mapped_column(String(160))
    # Share of repetitions where the model agreed with the expert label.
    agreement: Mapped[float] = mapped_column(Float)
    balanced_accuracy: Mapped[float | None] = mapped_column(Float)
    repetitions: Mapped[int] = mapped_column(Integer)
    metrics: Mapped[dict[str, Any]] = mapped_column(JSON)
    # training_record | uploaded
    source: Mapped[str] = mapped_column(String(20))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    recorded_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))


class ModelPromotion(Base):
    """A decision to make a model the production one, or to go back to an
    earlier one, with who decided and on what evidence. Never changed or
    deleted."""

    __tablename__ = "model_promotions"
    __table_args__ = (
        CheckConstraint("action IN ('promote', 'rollback')", name="ck_model_promotions_action"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    action: Mapped[str] = mapped_column(String(10))
    model_version: Mapped[str] = mapped_column(ForeignKey("scoring_models.version"))
    previous_version: Mapped[str | None] = mapped_column(ForeignKey("scoring_models.version"))
    # Both models on the same held-out set; empty for a rollback.
    evaluation_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("model_evaluations.id"))
    incumbent_evaluation_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("model_evaluations.id"))
    reason: Mapped[str] = mapped_column(String(300))
    decided_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Message(Base):
    """One chat message between a patient and the physiotherapist they are
    assigned to. A conversation is the pair (patient, physiotherapist): after
    a reassignment the patient keeps their earlier conversation, and the new
    physiotherapist starts a new one rather than reading the old one."""

    __tablename__ = "messages"
    __table_args__ = (
        CheckConstraint("char_length(body) BETWEEN 1 AND 2000", name="ck_messages_body_length"),
        Index("ix_messages_conversation", "patient_id", "physiotherapist_id", "created_at"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    physiotherapist_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    # Either of the two above.
    sender_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    body: Mapped[str] = mapped_column(Text)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    # When the other person opened the conversation after it arrived.
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class Feedback(Base):
    """Something a patient wants to say about the app, their exercises or one
    of their sessions. Read by the physiotherapist the patient had when they
    wrote it and by admins, who can reply and mark it resolved. Kept for
    good: there is no way to delete it."""

    __tablename__ = "feedback"
    __table_args__ = (
        CheckConstraint("category IN ('app', 'exercises', 'session', 'other')", name="ck_feedback_category"),
        CheckConstraint("status IN ('open', 'resolved')", name="ck_feedback_status"),
        CheckConstraint("rating IS NULL OR rating BETWEEN 1 AND 5", name="ck_feedback_rating"),
        CheckConstraint("char_length(message) BETWEEN 1 AND 2000", name="ck_feedback_message_length"),
        Index("ix_feedback_patient", "patient_id", "created_at"),
        Index("ix_feedback_physiotherapist", "physiotherapist_id", "status"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    # The patient's physiotherapist when it was written, if they had one.
    physiotherapist_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))
    category: Mapped[str] = mapped_column(String(20))
    rating: Mapped[int | None] = mapped_column(SmallInteger)
    message: Mapped[str] = mapped_column(Text)
    # The session it is about, when the category is "session".
    session_id: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("exercise_sessions.id"))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    status: Mapped[str] = mapped_column(String(20), default="open", server_default="open")
    response: Mapped[str | None] = mapped_column(Text)
    responded_by: Mapped[uuid.UUID | None] = mapped_column(ForeignKey("accounts.id"))
    responded_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class ClinicProfile(Base):
    """Whether a physiotherapist meets patients in person, and where
    (migration 0028). Off until they switch it on; switching it off keeps the
    details for next time."""

    __tablename__ = "clinic_profiles"
    __table_args__ = (
        # Nobody can be offered a visit to an unknown place.
        CheckConstraint(
            "NOT offers_in_person OR (clinic_name IS NOT NULL AND address IS NOT NULL "
            "AND city IS NOT NULL AND locality IS NOT NULL)",
            name="ck_clinic_profiles_location",
        ),
        CheckConstraint("visit_minutes BETWEEN 15 AND 120", name="ck_clinic_profiles_visit_minutes"),
        Index("ix_clinic_profiles_city", "city", postgresql_where=text("offers_in_person")),
    )

    physiotherapist_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"), primary_key=True)
    offers_in_person: Mapped[bool] = mapped_column(Boolean, default=False, server_default=false())
    specialization: Mapped[str | None] = mapped_column(String(120))
    clinic_name: Mapped[str | None] = mapped_column(String(120))
    address: Mapped[str | None] = mapped_column(String(300))
    # One of app.appointment_schemas.CITIES, so a search never misses a spelling.
    city: Mapped[str | None] = mapped_column(String(60))
    locality: Mapped[str | None] = mapped_column(String(80))
    # The clinic's number, shown to patients.
    phone: Mapped[str | None] = mapped_column(String(20))
    visit_minutes: Mapped[int] = mapped_column(Integer, default=30, server_default="30")
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class ClinicHours(Base):
    """A stretch of a weekday when a physiotherapist sees patients at their
    clinic, in minutes since midnight on the clinic's own clock."""

    __tablename__ = "clinic_hours"
    __table_args__ = (
        CheckConstraint("weekday BETWEEN 0 AND 6", name="ck_clinic_hours_weekday"),
        CheckConstraint(
            "start_minutes >= 0 AND end_minutes <= 1440 AND start_minutes < end_minutes",
            name="ck_clinic_hours_order",
        ),
        Index("ix_clinic_hours_physiotherapist", "physiotherapist_id", "weekday", "start_minutes"),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    physiotherapist_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("clinic_profiles.physiotherapist_id"))
    # Monday 0 to Sunday 6.
    weekday: Mapped[int] = mapped_column(SmallInteger)
    start_minutes: Mapped[int] = mapped_column(Integer)
    end_minutes: Mapped[int] = mapped_column(Integer)


class PatientLocality(Base):
    """The city and area a patient looks for a physiotherapist in. They say it
    themselves; it is never read from their device."""

    __tablename__ = "patient_localities"

    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"), primary_key=True)
    city: Mapped[str] = mapped_column(String(60))
    locality: Mapped[str | None] = mapped_column(String(80))
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Appointment(Base):
    """One visit in person. A patient asks for a time; the physiotherapist
    accepts or rejects it; either can cancel. While it is pending or accepted
    nobody else can be given that time.

    It shows the physiotherapist this visit and nothing more: seeing a
    patient in person does not open their sessions, which stay with the
    physiotherapist they are assigned to."""

    __tablename__ = "appointments"
    __table_args__ = (
        CheckConstraint(
            "status IN ('pending', 'accepted', 'rejected', 'cancelled')", name="ck_appointments_status"
        ),
        CheckConstraint("ends_at > starts_at", name="ck_appointments_order"),
        CheckConstraint(
            "cancelled_by IN ('patient', 'physiotherapist', 'system')", name="ck_appointments_cancelled_by"
        ),
        CheckConstraint(
            "(status = 'cancelled') = (cancelled_at IS NOT NULL AND cancelled_by IS NOT NULL)",
            name="ck_appointments_cancelled",
        ),
        CheckConstraint(
            "status NOT IN ('accepted', 'rejected') OR answered_at IS NOT NULL",
            name="ck_appointments_answered",
        ),
        Index(
            "uq_appointments_physiotherapist_time",
            "physiotherapist_id",
            "starts_at",
            unique=True,
            postgresql_where=text("status IN ('pending', 'accepted')"),
        ),
        Index(
            "uq_appointments_patient_time",
            "patient_id",
            "starts_at",
            unique=True,
            postgresql_where=text("status IN ('pending', 'accepted')"),
        ),
    )

    id: Mapped[uuid.UUID] = mapped_column(primary_key=True, default=uuid.uuid4)
    patient_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    physiotherapist_id: Mapped[uuid.UUID] = mapped_column(ForeignKey("accounts.id"))
    starts_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    ends_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    # pending | accepted | rejected | cancelled
    status: Mapped[str] = mapped_column(String(10), default="pending", server_default="pending")
    # Why the patient wants the visit, in their own words.
    reason: Mapped[str | None] = mapped_column(String(500))
    # The clinic as it was when the patient asked.
    clinic_name: Mapped[str] = mapped_column(String(120))
    address: Mapped[str] = mapped_column(String(300))
    city: Mapped[str] = mapped_column(String(60))
    locality: Mapped[str] = mapped_column(String(80))
    phone: Mapped[str | None] = mapped_column(String(20))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    answered_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    answer_note: Mapped[str | None] = mapped_column(String(500))
    cancelled_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    # patient | physiotherapist | system (one of the two accounts was closed)
    cancelled_by: Mapped[str | None] = mapped_column(String(16))
    cancel_note: Mapped[str | None] = mapped_column(String(500))
