"""What the big-data stores are sent: plain, immutable data read from
PostgreSQL in the request's own thread. The background worker that writes
to the stores (app.bigdata.hub) never touches the database or an ORM object,
so a slow or failed store can never hold a database connection or see a
half-finished transaction.

Everything here is read as the system (app.rls.system): the payload is
built by the server for its own stores, after the request has already been
checked for who may do what.
"""

import uuid
from collections import Counter
from dataclasses import asdict, dataclass, field
from datetime import datetime
from typing import Any

from sqlalchemy import func, select
from sqlalchemy.orm import Session, undefer

from app import rls, severity
from app.models import (
    Account,
    ExercisePlan,
    ExerciseSession,
    ExerciseTemplate,
    PatientAssignment,
    PlanExercise,
    SessionRepetition,
)

ENDED = ("completed", "abandoned")
# A check counts as something a patient struggles with from AMBER up.
STRUGGLE_TIERS = (severity.AMBER, severity.RED)


@dataclass(frozen=True)
class Exercise:
    id: uuid.UUID
    slug: str
    name: str
    domain: str
    body_area: str
    target_joints: tuple[str, ...]
    # (key, label) of each check, in the template's order.
    checks: tuple[tuple[str, str], ...]
    camera_view: str
    is_active: bool

    def to_document(self) -> dict[str, Any]:
        return {
            "_id": self.slug,
            "exercise_id": str(self.id),
            "name": self.name,
            "domain": self.domain,
            "body_area": self.body_area,
            "target_joints": list(self.target_joints),
            "checks": [{"key": key, "label": label} for key, label in self.checks],
            "camera_view": self.camera_view,
            "is_active": self.is_active,
        }


@dataclass(frozen=True)
class Repetition:
    id: uuid.UUID
    set_number: int
    rep_number: int
    started_ms: int
    ended_ms: int
    tier: str
    # Check key -> worst value, None where it could not be measured.
    measures: dict[str, float | None]
    # The checks at INFO or above, worst first: (check key, tier).
    feedback: tuple[tuple[str, str], ...]
    correct_probability: float | None
    model_version: str | None
    reference_distance: float | None
    created_at: datetime
    # app.personal.encode's channels x steps, for the first repetitions of a
    # session only; None for the rest.
    series: tuple[tuple[float | None, ...], ...] | None = None

    def to_document(self) -> dict[str, Any]:
        return {
            "repetition_id": str(self.id),
            "set": self.set_number,
            "rep": self.rep_number,
            "started_ms": self.started_ms,
            "ended_ms": self.ended_ms,
            "duration_ms": self.ended_ms - self.started_ms,
            "tier": self.tier,
            "measures": dict(self.measures),
            "feedback": [{"check": check, "tier": tier} for check, tier in self.feedback],
            "correct_probability": self.correct_probability,
            "model_version": self.model_version,
            "reference_distance": self.reference_distance,
            "created_at": self.created_at,
            "has_series": self.series is not None,
        }


@dataclass(frozen=True)
class SessionRecord:
    """One ended session, with all of its repetitions."""

    id: uuid.UUID
    patient_id: uuid.UUID
    physiotherapist_id: uuid.UUID | None
    exercise: Exercise
    status: str
    started_at: datetime
    ended_at: datetime | None
    sets: int
    reps: int
    difficulty: str
    totals: dict[str, Any]
    form_score: int | None
    scored_repetitions: int | None
    scoring_version: str | None
    flag_reasons: tuple[str, ...]
    pain_before: int | None
    pain_after: int | None
    repetitions: tuple[Repetition, ...] = field(default_factory=tuple)

    @property
    def day(self) -> str:
        return self.started_at.date().isoformat()

    def to_document(self) -> dict[str, Any]:
        """The session as one self-contained document: the shape MongoDB keeps
        and the raw layer of the data lake holds (as JSON)."""
        return {
            "_id": str(self.id),
            "patient_id": str(self.patient_id),
            "physiotherapist_id": str(self.physiotherapist_id) if self.physiotherapist_id else None,
            "exercise": {
                "slug": self.exercise.slug,
                "name": self.exercise.name,
                "body_area": self.exercise.body_area,
                "target_joints": list(self.exercise.target_joints),
            },
            "status": self.status,
            "started_at": self.started_at,
            "ended_at": self.ended_at,
            "day": self.day,
            "seconds": int((self.ended_at - self.started_at).total_seconds()) if self.ended_at else None,
            "prescription": {"sets": self.sets, "reps": self.reps, "difficulty": self.difficulty},
            "totals": dict(self.totals),
            "form_score": self.form_score,
            "scored_repetitions": self.scored_repetitions,
            "scoring_version": self.scoring_version,
            "flag_reasons": list(self.flag_reasons),
            "pain": {"before": self.pain_before, "after": self.pain_after},
            "repetitions": [repetition.to_document() for repetition in self.repetitions],
        }


@dataclass(frozen=True)
class Performance:
    """How one patient has done at one exercise, over every ended session."""

    exercise_slug: str
    sessions: int
    scored_sessions: int
    avg_score: float | None
    best_score: int | None
    last_at: datetime | None


@dataclass(frozen=True)
class Struggle:
    """A check one patient keeps getting wrong: repetitions at AMBER or RED."""

    check: str
    label: str
    repetitions: int
    red: int


@dataclass(frozen=True)
class Prescription:
    exercise_slug: str
    sets: int
    reps: int


@dataclass(frozen=True)
class PatientGraph:
    """Everything the graph holds about one patient, rebuilt in full each
    time, so writing it twice gives the same graph."""

    patient_id: uuid.UUID
    physiotherapist_id: uuid.UUID | None
    physiotherapist_name: str | None
    prescribed: tuple[Prescription, ...]
    performance: tuple[Performance, ...]
    struggles: tuple[Struggle, ...]

    def as_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass(frozen=True)
class LiveSession:
    """What the key-value store keeps about a session while it is under way."""

    session_id: uuid.UUID
    patient_id: uuid.UUID
    physiotherapist_id: uuid.UUID | None
    exercise_slug: str
    exercise_name: str
    started_at: datetime
    sets: int
    reps: int


def exercise_of(template: ExerciseTemplate) -> Exercise:
    return Exercise(
        id=template.id,
        slug=template.slug,
        name=template.name,
        domain=template.domain,
        body_area=template.body_area,
        target_joints=tuple(template.target_joints),
        checks=tuple((check["key"], check.get("label", check["key"])) for check in template.checks),
        camera_view=template.camera_view,
        is_active=template.is_active,
    )


def _physio_of(db: Session, patient_id: uuid.UUID) -> Account | None:
    return db.execute(
        select(Account)
        .join(PatientAssignment, PatientAssignment.physiotherapist_id == Account.id)
        .where(PatientAssignment.patient_id == patient_id, PatientAssignment.ended_at.is_(None))
    ).scalar_one_or_none()


def _repetition_of(row: SessionRepetition, *, with_series: bool) -> Repetition:
    series = row.series if with_series else None
    return Repetition(
        id=row.id,
        set_number=row.set_number,
        rep_number=row.rep_number,
        started_ms=row.started_ms,
        ended_ms=row.ended_ms,
        tier=row.tier,
        measures=dict(row.measures),
        feedback=tuple((item["check"], item["tier"]) for item in row.feedback),
        correct_probability=row.correct_probability,
        model_version=row.model_version,
        reference_distance=row.reference_distance,
        created_at=row.created_at,
        series=tuple(tuple(channel) for channel in series) if series is not None else None,
    )


def session_record(db: Session, session_id: uuid.UUID) -> SessionRecord | None:
    """The session with all of its repetitions (and their joint-angle series),
    or None when it does not exist."""
    with rls.system(db):
        session = db.get(ExerciseSession, session_id)
        if session is None:
            return None
        template = db.get(ExerciseTemplate, session.exercise_template_id)
        physio = _physio_of(db, session.patient_id)
        rows = db.execute(
            select(SessionRepetition)
            .options(undefer(SessionRepetition.series))
            .where(SessionRepetition.session_id == session.id)
            .order_by(SessionRepetition.set_number, SessionRepetition.rep_number)
        ).scalars()
        repetitions = tuple(_repetition_of(row, with_series=True) for row in rows)
        assert template is not None
        return SessionRecord(
            id=session.id,
            patient_id=session.patient_id,
            physiotherapist_id=physio.id if physio else None,
            exercise=exercise_of(template),
            status=session.status,
            started_at=session.started_at,
            ended_at=session.ended_at,
            sets=session.sets,
            reps=session.reps,
            difficulty=session.difficulty,
            totals=dict(session.totals or {}),
            form_score=session.form_score,
            scored_repetitions=session.scored_repetitions,
            scoring_version=session.scoring_version,
            flag_reasons=tuple(session.flag_reasons or ()),
            pain_before=session.pain_before,
            pain_after=session.pain_after,
            repetitions=repetitions,
        )


def live_session(db: Session, session: ExerciseSession) -> LiveSession:
    with rls.system(db):
        template = db.get(ExerciseTemplate, session.exercise_template_id)
        physio = _physio_of(db, session.patient_id)
        assert template is not None
        return LiveSession(
            session_id=session.id,
            patient_id=session.patient_id,
            physiotherapist_id=physio.id if physio else None,
            exercise_slug=template.slug,
            exercise_name=template.name,
            started_at=session.started_at,
            sets=session.sets,
            reps=session.reps,
        )


def repetition(row: SessionRepetition) -> Repetition:
    """A repetition just stored, without its series (the live view needs
    only its tier)."""
    return _repetition_of(row, with_series=False)


def patient_graph(db: Session, patient_id: uuid.UUID) -> PatientGraph:
    """The patient's physiotherapist, current prescriptions, how they have done
    at each exercise and the checks they struggle with."""
    with rls.system(db):
        physio = _physio_of(db, patient_id)
        prescribed = tuple(
            Prescription(exercise_slug=slug, sets=sets, reps=reps)
            for slug, sets, reps in db.execute(
                select(ExerciseTemplate.slug, PlanExercise.sets, PlanExercise.reps)
                .join(PlanExercise, PlanExercise.exercise_template_id == ExerciseTemplate.id)
                .join(ExercisePlan, ExercisePlan.id == PlanExercise.plan_id)
                .where(ExercisePlan.patient_id == patient_id, ExercisePlan.archived_at.is_(None))
                .order_by(PlanExercise.position)
            )
        )
        performance = tuple(
            Performance(
                exercise_slug=slug,
                sessions=sessions,
                scored_sessions=scored,
                avg_score=round(float(average), 1) if average is not None else None,
                best_score=best,
                last_at=last,
            )
            for slug, sessions, scored, average, best, last in db.execute(
                select(
                    ExerciseTemplate.slug,
                    func.count(ExerciseSession.id),
                    func.count(ExerciseSession.form_score),
                    func.avg(ExerciseSession.form_score),
                    func.max(ExerciseSession.form_score),
                    func.max(ExerciseSession.started_at),
                )
                .join(ExerciseTemplate, ExerciseTemplate.id == ExerciseSession.exercise_template_id)
                .where(ExerciseSession.patient_id == patient_id, ExerciseSession.status.in_(ENDED))
                .group_by(ExerciseTemplate.slug)
                .order_by(ExerciseTemplate.slug)
            )
        )
        # The feedback list says which checks were at which tier; counted in
        # Python because it is a JSON list, not a table.
        struggled: Counter[str] = Counter()
        red: Counter[str] = Counter()
        labels: dict[str, str] = {}
        for (feedback,) in db.execute(
            select(SessionRepetition.feedback)
            .join(ExerciseSession, ExerciseSession.id == SessionRepetition.session_id)
            .where(
                ExerciseSession.patient_id == patient_id,
                SessionRepetition.tier.in_(STRUGGLE_TIERS),
            )
        ):
            for item in feedback:
                if item["tier"] in STRUGGLE_TIERS:
                    struggled[item["check"]] += 1
                    labels[item["check"]] = item.get("label", item["check"])
                    if item["tier"] == severity.RED:
                        red[item["check"]] += 1
        struggles = tuple(
            Struggle(check=check, label=labels[check], repetitions=count, red=red[check])
            for check, count in sorted(struggled.items())
        )
        return PatientGraph(
            patient_id=patient_id,
            physiotherapist_id=physio.id if physio else None,
            physiotherapist_name=physio.full_name if physio else None,
            prescribed=prescribed,
            performance=performance,
            struggles=struggles,
        )


def catalog(db: Session) -> list[Exercise]:
    return [
        exercise_of(template)
        for template in db.execute(select(ExerciseTemplate).order_by(ExerciseTemplate.slug)).scalars()
    ]
