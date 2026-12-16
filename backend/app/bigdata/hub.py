"""Sends what PostgreSQL just committed on to the big-data stores.

PostgreSQL stays the system of record: every rule (who may see what, the
safety pause, scoring) is decided and committed there first. Only then is
the result copied out, each store getting the shape it is good at:

    session started    -> key-value (live view, daily counters)
    repetition stored  -> key-value (live counts)
    session ended      -> object store (data lake), documents, column families,
                          vectors, graph, key-value (live view cleared)
    model registered   -> object store (weights)
    report exported    -> object store (the PDF as handed out)

The payload is read from PostgreSQL in the request's thread; the writes run
in one background worker, in order. A store that is slow or down never
slows or fails a patient's request: its failure is logged and shown on the
status page, and `python -m app.bigdata.sync` copies everything again from
PostgreSQL whenever needed, since every write is an idempotent upsert.

With BIGDATA_ENABLED off (the default) every function here returns at once
and reads nothing.
"""

import logging
import uuid
from collections.abc import Callable
from concurrent.futures import Future, ThreadPoolExecutor
from datetime import datetime
from typing import Any

from sqlalchemy.orm import Session

from app.bigdata import payloads, stores
from app.config import get_settings
from app.models import ExerciseSession, SessionRepetition

log = logging.getLogger("physioai.bigdata")

_executor: ThreadPoolExecutor | None = None


def enabled() -> bool:
    return get_settings().bigdata_enabled


def _worker() -> ThreadPoolExecutor:
    global _executor
    if _executor is None:
        # One worker: the writes for one session happen in the order sent.
        _executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="bigdata")
    return _executor


def write(name: str, action: Callable[[Any], Any]) -> bool:
    """Runs one write against one store. Never raises: a failure is recorded."""
    try:
        store = stores.get(name)
    except stores.StoreUnavailable:
        return False
    try:
        action(store)
    except Exception as exc:
        stores.failed(name, exc)
        return False
    stores.succeeded(name)
    return True


def _send(writes: list[tuple[str, Callable[[Any], Any]]]) -> Future | None:
    def run() -> None:
        for name, action in writes:
            write(name, action)

    if get_settings().bigdata_inline:
        run()
        return None
    return _worker().submit(run)


def flush(timeout: float = 30) -> None:
    """Waits for everything already sent (the sync command, a clean shutdown)."""
    if _executor is not None:
        _executor.submit(lambda: None).result(timeout=timeout)


def _guard(event: str, build: Callable[[], list[tuple[str, Callable[[Any], Any]]]]) -> None:
    """Builds the writes for one event and sends them. Reading the payload
    can fail too (a lost connection); that never reaches the request."""
    if not enabled():
        return
    try:
        writes = build()
    except Exception:
        log.exception("Could not read %s for the big-data stores", event)
        return
    _send(writes)


# --- Events --------------------------------------------------------------------


def session_started(db: Session, session: ExerciseSession) -> None:
    def build() -> list:
        live = payloads.live_session(db, session)
        return [(stores.KV, lambda kv: kv.session_started(live))]

    _guard("a started session", build)


def repetition_recorded(session_id: uuid.UUID, row: SessionRepetition, *, paused: bool) -> None:
    def build() -> list:
        repetition = payloads.repetition(row)
        return [(stores.KV, lambda kv: kv.repetition_recorded(session_id, repetition, paused=paused))]

    _guard("a repetition", build)


def session_writes(record: payloads.SessionRecord, graph: payloads.PatientGraph) -> list:
    """Every write an ended session makes, in the order they are made."""
    return [
        (stores.OBJECTS, lambda objects: objects.put_session(record)),
        (stores.DOCUMENTS, lambda documents: documents.write_session(record)),
        (stores.COLUMNS, lambda columns: columns.write_session(record)),
        (stores.VECTORS, lambda vectors: vectors.write_session(record)),
        (stores.GRAPH, lambda g: (g.write_exercise(record.exercise), g.write_patient(graph))),
        (stores.KV, lambda kv: kv.session_ended(record)),
    ]


def session_ended(db: Session, session_id: uuid.UUID) -> None:
    def build() -> list:
        record = payloads.session_record(db, session_id)
        if record is None:
            return []
        return session_writes(record, payloads.patient_graph(db, record.patient_id))

    _guard("an ended session", build)


def model_registered(version: str, sha256: str, weights: bytes) -> None:
    _guard(
        "a registered model",
        lambda: [(stores.OBJECTS, lambda objects: objects.put_model(version, sha256, weights))],
    )


def report_exported(
    patient_id: uuid.UUID,
    exported_at: datetime,
    pdf: bytes,
    *,
    physio_id: uuid.UUID,
    since: datetime,
    until: datetime,
) -> None:
    meta = {"physiotherapist-id": str(physio_id), "since": since.isoformat(), "until": until.isoformat()}
    _guard(
        "an exported report",
        lambda: [(stores.OBJECTS, lambda objects: objects.put_report(patient_id, exported_at, pdf, meta))],
    )
