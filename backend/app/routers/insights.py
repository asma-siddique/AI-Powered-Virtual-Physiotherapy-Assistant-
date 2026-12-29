"""Reading from the big-data stores: what each one answers best.

Who may see what is still decided by PostgreSQL first: a physiotherapist
only ever gets answers about patients assigned to them, and anyone else's
patient, session or repetition is "not found", exactly as everywhere else.
Only then is the store asked.
"""

import uuid
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from typing import Any, TypeVar

from fastapi import APIRouter, Query, status
from sqlalchemy import select

from app import clock, errors, plan_service
from app.bigdata import hub, stores
from app.deps import AdminUser, DbSession, PhysioUser
from app.models import Account, ExerciseSession, PatientAssignment, SessionRepetition

physio_router = APIRouter(prefix="/physio", tags=["physiotherapist: insights"])
admin_router = APIRouter(prefix="/admin/bigdata", tags=["admin: big data"])

T = TypeVar("T")


def _ask(name: str, question: Callable[[Any], T]) -> T:
    if not hub.enabled():
        raise errors.ApiError(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "bigdata_disabled",
            "The big-data stores are switched off (BIGDATA_ENABLED).",
        )
    try:
        store = stores.get(name)
    except stores.StoreUnavailable as exc:
        raise errors.ApiError(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "store_unavailable",
            f"The {stores.KINDS[name][1]} store cannot be reached right now.",
            store=name,
        ) from exc
    try:
        answer = question(store)
    except Exception as exc:
        stores.failed(name, exc)
        raise errors.ApiError(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "store_unavailable",
            f"The {stores.KINDS[name][1]} store did not answer.",
            store=name,
        ) from exc
    stores.succeeded(name)
    return answer


def _session_on_roster(db: DbSession, physio: Account, session_id: uuid.UUID) -> ExerciseSession:
    session = db.get(ExerciseSession, session_id)
    if session is None:
        raise errors.not_found("Session not found.")
    try:
        plan_service.patient_on_roster(db, physio.id, session.patient_id)
    except errors.ApiError as exc:
        raise errors.not_found("Session not found.") from exc
    return session


def _repetition_on_roster(
    db: DbSession, physio: Account, repetition_id: uuid.UUID
) -> tuple[SessionRepetition, ExerciseSession]:
    repetition = db.get(SessionRepetition, repetition_id)
    if repetition is None:
        raise errors.not_found("Repetition not found.")
    try:
        session = _session_on_roster(db, physio, repetition.session_id)
    except errors.ApiError as exc:
        raise errors.not_found("Repetition not found.") from exc
    return repetition, session


# --- Key-value store -----------------------------------------------------------


@physio_router.get("/live-sessions")
def live_sessions(physio: PhysioUser, db: DbSession) -> list[dict[str, Any]]:
    """The physiotherapist's patients exercising right now, with their counts
    so far, the most recently active first (Redis)."""
    live = _ask(stores.KV, lambda kv: kv.live_for(physio.id))
    names = dict(
        db.execute(
            select(Account.id, Account.full_name)
            .join(PatientAssignment, PatientAssignment.patient_id == Account.id)
            .where(PatientAssignment.physiotherapist_id == physio.id, PatientAssignment.ended_at.is_(None))
        ).all()
    )
    on_roster = []
    for entry in live:
        patient_id = uuid.UUID(entry["patient_id"])
        if patient_id in names:
            on_roster.append({**entry, "patient_name": names[patient_id]})
    return on_roster


@physio_router.get("/patients/{patient_id}/insights/analytics")
def patient_analytics(patient_id: uuid.UUID, physio: PhysioUser, db: DbSession) -> dict[str, Any]:
    """What the PySpark job last worked out for this patient (adherence,
    score trend, per-exercise totals), served from Redis without running
    anything."""
    plan_service.patient_on_roster(db, physio.id, patient_id)
    found = _ask(stores.KV, lambda kv: kv.analytics_of(patient_id))
    if found is None:
        raise errors.not_found("No analytics yet: run the PySpark job (analytics/README.md).")
    return found


# --- Column-family store -------------------------------------------------------


@physio_router.get("/patients/{patient_id}/insights/trend")
def exercise_trend(
    patient_id: uuid.UUID,
    physio: PhysioUser,
    db: DbSession,
    exercise: str = Query(min_length=1, max_length=60),
    sessions: int = Query(default=20, ge=1, le=200),
) -> dict[str, Any]:
    """The patient's last sessions of one exercise, oldest first: tier counts,
    mean measures and mean duration per session (Cassandra, one partition)."""
    plan_service.patient_on_roster(db, physio.id, patient_id)
    trend = _ask(stores.COLUMNS, lambda columns: columns.trend(patient_id, exercise, sessions=sessions))
    return {"patient_id": str(patient_id), "exercise_slug": exercise, "sessions": trend}


@physio_router.get("/patients/{patient_id}/insights/month")
def month_sessions(
    patient_id: uuid.UUID,
    physio: PhysioUser,
    db: DbSession,
    month: str = Query(pattern=r"^\d{4}-(0[1-9]|1[0-2])$", description="YYYY-MM"),
) -> list[dict[str, Any]]:
    """Every session of the patient in one month, newest first (Cassandra)."""
    plan_service.patient_on_roster(db, physio.id, patient_id)
    return _ask(stores.COLUMNS, lambda columns: columns.month(patient_id, month))


@physio_router.get("/repetitions/{repetition_id}/angles")
def repetition_angles(repetition_id: uuid.UUID, physio: PhysioUser, db: DbSession) -> dict[str, Any]:
    """The joint angles of one repetition, channel by channel and step by step
    (Cassandra wide row)."""
    _repetition_on_roster(db, physio, repetition_id)
    angles = _ask(stores.COLUMNS, lambda columns: columns.angles(repetition_id))
    if not angles:
        raise errors.not_found("This repetition has no stored movement.")
    return {"repetition_id": str(repetition_id), "channels": angles}


# --- Document store ------------------------------------------------------------


@physio_router.get("/sessions/{session_id}/document")
def session_document(session_id: uuid.UUID, physio: PhysioUser, db: DbSession) -> dict[str, Any]:
    """The whole session as one document, repetitions nested (MongoDB)."""
    _session_on_roster(db, physio, session_id)
    document = _ask(stores.DOCUMENTS, lambda documents: documents.session(session_id))
    if document is None:
        raise errors.not_found("This session is not in the document store yet.")
    return document


@physio_router.get("/patients/{patient_id}/insights/breakdown")
def exercise_breakdown(
    patient_id: uuid.UUID,
    physio: PhysioUser,
    db: DbSession,
    days: int = Query(default=90, ge=1, le=366),
) -> dict[str, Any]:
    """Per exercise: sessions, repetitions, tiers and mean score; and which
    checks went wrong how often (MongoDB aggregation pipelines)."""
    plan_service.patient_on_roster(db, physio.id, patient_id)
    since = clock.utcnow() - timedelta(days=days)
    return _ask(stores.DOCUMENTS, lambda documents: documents.breakdown(patient_id, since))


# --- Graph store ---------------------------------------------------------------


@physio_router.get("/patients/{patient_id}/insights/recommendations")
def recommendations(patient_id: uuid.UUID, physio: PhysioUser, db: DbSession) -> dict[str, Any]:
    """Exercises to consider adding: ones patients with the same mistakes did
    well at, and ones that practise the checks this patient gets wrong
    (Neo4j). Suggestions only; the physiotherapist decides."""
    plan_service.patient_on_roster(db, physio.id, patient_id)
    return _ask(stores.GRAPH, lambda graph: graph.recommendations(patient_id))


@physio_router.get("/insights/caseload")
def caseload(physio: PhysioUser) -> list[dict[str, Any]]:
    """Across all of the physiotherapist's patients: which checks how many of
    them struggle with (Neo4j)."""
    return _ask(stores.GRAPH, lambda graph: graph.caseload(physio.id))


# --- Vector store --------------------------------------------------------------


@physio_router.get("/repetitions/{repetition_id}/similar")
def similar_repetitions(
    repetition_id: uuid.UUID,
    physio: PhysioUser,
    db: DbSession,
    limit: int = Query(default=10, ge=1, le=50),
) -> dict[str, Any]:
    """The closest repetitions of the same exercise, by movement, and how they
    were judged (Qdrant). Another patient's repetition is never named."""
    _, session = _repetition_on_roster(db, physio, repetition_id)
    found = _ask(
        stores.VECTORS,
        lambda vectors: vectors.similar(repetition_id, patient_id=session.patient_id, limit=limit),
    )
    if found is None:
        raise errors.not_found("This repetition is not in the vector store yet.")
    return found


# --- Object store --------------------------------------------------------------


@physio_router.get("/patients/{patient_id}/reports/archive")
def report_archive(patient_id: uuid.UUID, physio: PhysioUser, db: DbSession) -> list[dict[str, Any]]:
    """Every report exported for this patient, newest first, each with a link
    that downloads it for five minutes (MinIO)."""
    plan_service.patient_on_roster(db, physio.id, patient_id)

    def listing(objects: Any) -> list[dict[str, Any]]:
        return [
            {
                "key": item.key,
                "size": item.size,
                "archived_at": item.modified,
                "download_url": objects.report_link(item.key),
            }
            for item in objects.reports_of(patient_id)
        ]

    return _ask(stores.OBJECTS, listing)


# --- Status --------------------------------------------------------------------


@admin_router.get("/status")
def status_of_stores(_: AdminUser) -> dict[str, Any]:
    """Whether each store answers, what it holds and when it was last written
    to; today's counters from Redis."""
    if not hub.enabled():
        return {"enabled": False, "stores": [], "today": None}
    report = stores.health()
    today = datetime.now(UTC).date().isoformat()
    try:
        counters = stores.get(stores.KV).day_metrics(today)
    except Exception:
        counters = None
    return {"enabled": True, "stores": report, "today": counters}
