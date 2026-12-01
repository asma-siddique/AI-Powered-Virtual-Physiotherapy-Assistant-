"""Validating the app on its own patients (migration 0026).

REHAB24-6 says whether a repetition was correct. It cannot say how serious a
mistake was (US 3.4 asks the tiers to agree with expert labels at least 85%
of the time), whether a reference made in one session judges the next one
well (in the dataset both come from the same recording), or how quickly
feedback appears on a real device (US 3.4: within 300 ms). The app's own
sessions can:

- a physiotherapist labels repetitions they watched: correct or not, the
  tier they would give, and which checks went wrong;
- the app reports how long each repetition's feedback took to appear;
- an admin exports both, without names, and ml/rehab/app_validation.py turns
  them into the numbers.

Nothing here changes how anything is scored: the labels are kept beside what
the system said, never instead of it.
"""

import hashlib
import uuid
from collections.abc import Iterator
from contextlib import contextmanager
from datetime import datetime
from typing import Any

import numpy as np
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app import audit, clock, errors, review_service, rls
from app.config import get_settings
from app.db import get_engine
from app.models import (
    Account,
    ExerciseReference,
    ExerciseSession,
    ExerciseTemplate,
    RepetitionLabel,
    SessionRepetition,
)
from app.schemas import PersonRef
from app.session_schemas import FeedbackLatency, RepetitionLabelIn, RepetitionLabelOut, ValidationSummary

# US 3.4: feedback within 300 ms of the triggering movement.
FEEDBACK_TARGET_MS = 300
EXPORT_VERSION = 1


def latency_of(values: list[int] | None) -> FeedbackLatency | None:
    """How quickly feedback appeared, from the times the app measured."""
    if not values:
        return None
    ms = np.asarray(values, dtype=float)
    return FeedbackLatency(
        count=len(values),
        median_ms=int(round(float(np.median(ms)))),
        p95_ms=int(round(float(np.percentile(ms, 95)))),
        max_ms=int(ms.max()),
        within_target=round(float((ms <= FEEDBACK_TARGET_MS).mean()), 4),
        target_ms=FEEDBACK_TARGET_MS,
    )


def label_out(db: Session, label: RepetitionLabel | None) -> RepetitionLabelOut | None:
    if label is None:
        return None
    return RepetitionLabelOut(
        correct=label.correct,
        tier=label.tier,
        wrong_checks=label.wrong_checks,
        note=label.note,
        labelled_by=PersonRef.model_validate(db.get(Account, label.labelled_by)),
        updated_at=label.updated_at,
    )


def _repetition_of_patient(
    db: Session, physio: Account, repetition_id: uuid.UUID
) -> tuple[SessionRepetition, ExerciseSession]:
    repetition = db.get(SessionRepetition, repetition_id)
    if repetition is None:
        raise errors.not_found("Repetition not found.")
    # Another physiotherapist's patient is not found, the same as nothing.
    session = review_service.session_of_patient(db, physio, repetition.session_id)
    return repetition, session


def set_label(
    db: Session, physio: Account, repetition_id: uuid.UUID, sent: RepetitionLabelIn, ip: str | None
) -> RepetitionLabelOut:
    """Labels a repetition of one of the physiotherapist's own patients, or
    replaces their earlier label of it."""
    repetition, session = _repetition_of_patient(db, physio, repetition_id)
    known = {check["key"] for check in session.checks}
    unknown = sorted(set(sent.wrong_checks) - known)
    if unknown:
        raise errors.ApiError(
            422, "unknown_check", "This session has no check called " + ", ".join(unknown) + "."
        )
    if sent.correct and sent.wrong_checks:
        raise errors.ApiError(
            422, "label_contradicts", "A repetition done correctly has no check that went wrong."
        )
    now = clock.utcnow()
    label = db.execute(
        select(RepetitionLabel).where(RepetitionLabel.repetition_id == repetition.id).with_for_update()
    ).scalar_one_or_none()
    before = None
    if label is None:
        label = RepetitionLabel(
            id=uuid.uuid4(), repetition_id=repetition.id, patient_id=session.patient_id, created_at=now
        )
        db.add(label)
    else:
        before = {"correct": label.correct, "tier": label.tier, "wrong_checks": label.wrong_checks}
    label.correct = sent.correct
    label.tier = sent.tier
    label.wrong_checks = sorted(set(sent.wrong_checks))
    label.note = (sent.note or "").strip() or None
    label.labelled_by = physio.id
    label.updated_at = now
    audit.record(
        db,
        "repetition.labelled",
        actor_id=physio.id,
        target_type="session_repetition",
        target_id=repetition.id,
        detail={
            "session_id": str(session.id),
            "correct": sent.correct,
            "tier": sent.tier,
            "wrong_checks": label.wrong_checks,
            "system_tier": repetition.tier,
            "replaced": before,
        },
        ip=ip,
    )
    db.commit()
    return label_out(db, label)


def remove_label(db: Session, physio: Account, repetition_id: uuid.UUID, ip: str | None) -> None:
    repetition, session = _repetition_of_patient(db, physio, repetition_id)
    label = db.execute(
        select(RepetitionLabel).where(RepetitionLabel.repetition_id == repetition.id)
    ).scalar_one_or_none()
    if label is None:
        raise errors.not_found("This repetition has no label.")
    db.delete(label)
    audit.record(
        db,
        "repetition.label_removed",
        actor_id=physio.id,
        target_type="session_repetition",
        target_id=repetition.id,
        detail={"session_id": str(session.id)},
        ip=ip,
    )
    db.commit()


def labels_of(db: Session, session_id: uuid.UUID) -> dict[uuid.UUID, RepetitionLabel]:
    rows = db.execute(
        select(RepetitionLabel)
        .join(SessionRepetition, SessionRepetition.id == RepetitionLabel.repetition_id)
        .where(SessionRepetition.session_id == session_id)
    ).scalars()
    return {label.repetition_id: label for label in rows}


@contextmanager
def _reading_for_validation() -> Iterator[Session]:
    """A read-only look across every patient, for the export and its counts
    only. An admin cannot open any patient's records (row-level security,
    migration 0012); what leaves here has no names and every export is
    audited, as the copies to the analytics stores are (app.bigdata.sync)."""
    with rls.as_system(Session(get_engine(), expire_on_commit=False)) as system:
        try:
            yield system
        finally:
            system.rollback()


def _pseudonym(patient_id: uuid.UUID) -> str:
    """The same patient gets the same key in every export of this
    installation, and nobody can turn it back into an account."""
    secret = get_settings().jwt_secret or "physioai"
    return hashlib.sha256(f"{secret}:{patient_id}".encode()).hexdigest()[:16]


def _timings(db: Session) -> list[list[int]]:
    return [
        list(ms)
        for ms in db.execute(
            select(ExerciseSession.feedback_ms).where(ExerciseSession.feedback_ms.is_not(None))
        ).scalars()
    ]


def summary(db: Session) -> ValidationSummary:
    with _reading_for_validation() as system:
        labels = system.execute(select(func.count()).select_from(RepetitionLabel)).scalar_one()
        patients = system.execute(select(func.count(func.distinct(RepetitionLabel.patient_id)))).scalar_one()
        timings = _timings(system)
    return ValidationSummary(
        labelled_repetitions=labels,
        labelled_patients=patients,
        timed_sessions=len(timings),
        feedback=latency_of([ms for session in timings for ms in session]),
    )


def _iso(moment: datetime | None) -> str | None:
    return moment.isoformat() if moment is not None else None


def export(db: Session, admin: Account, ip: str | None) -> dict[str, Any]:
    """Every labelled repetition beside what the system said about it, and
    every session's feedback times, without names: the input of
    ml/rehab/app_validation.py."""
    with _reading_for_validation() as system:
        out = _collect(system)
    audit.record(
        db,
        "validation.exported",
        actor_id=admin.id,
        target_type="validation_export",
        target_id=None,
        detail={"repetitions": len(out["repetitions"]), "timed_sessions": len(out["sessions"])},
        ip=ip,
    )
    db.commit()
    return out


def _collect(db: Session) -> dict[str, Any]:
    rows = db.execute(
        select(RepetitionLabel, SessionRepetition, ExerciseSession, ExerciseTemplate)
        .join(SessionRepetition, SessionRepetition.id == RepetitionLabel.repetition_id)
        .join(ExerciseSession, ExerciseSession.id == SessionRepetition.session_id)
        .join(ExerciseTemplate, ExerciseTemplate.id == ExerciseSession.exercise_template_id)
        .order_by(ExerciseSession.started_at, SessionRepetition.set_number, SessionRepetition.rep_number)
    ).all()
    references: dict[uuid.UUID, dict[str, Any]] = {}

    def reference(reference_id: uuid.UUID | None) -> dict[str, Any] | None:
        if reference_id is None:
            return None
        if reference_id not in references:
            made = db.get(ExerciseReference, reference_id)
            sessions = db.execute(
                select(SessionRepetition.session_id).where(
                    SessionRepetition.id.in_([uuid.UUID(i) for i in made.repetition_ids])
                )
            ).scalars()
            references[reference_id] = {
                "id": str(made.id),
                "created_at": _iso(made.created_at),
                "from_sessions": sorted({str(s) for s in sessions}),
            }
        return references[reference_id]

    repetitions = [
        {
            "patient": _pseudonym(session.patient_id),
            "exercise": template.slug,
            "camera_view": session.precheck.get("camera_view") if session.precheck else None,
            "session_id": str(session.id),
            "session_started_at": _iso(session.started_at),
            "set_number": repetition.set_number,
            "rep_number": repetition.rep_number,
            "checks": [
                {
                    "key": c["key"],
                    "info": c["info"],
                    "amber": c["amber"],
                    "red": c.get("red"),
                    "validated": bool(c.get("validated", True)),
                }
                for c in session.checks
            ],
            "measures": repetition.measures,
            "system_tier": repetition.tier,
            "feedback_checks": [item["check"] for item in repetition.feedback],
            "review": repetition.review or [],
            "scoring_version": session.scoring_version,
            "classifier_version": session.classifier_version,
            "reference": reference(session.reference_id),
            "correct_probability": repetition.correct_probability,
            "classifier_probability": repetition.classifier_probability,
            "reference_distance": repetition.reference_distance,
            "label": {
                "correct": label.correct,
                "tier": label.tier,
                "wrong_checks": label.wrong_checks,
                "labelled_at": _iso(label.updated_at),
            },
        }
        for label, repetition, session, template in rows
    ]
    timings = db.execute(
        select(ExerciseSession, ExerciseTemplate.slug)
        .join(ExerciseTemplate, ExerciseTemplate.id == ExerciseSession.exercise_template_id)
        .where(ExerciseSession.feedback_ms.is_not(None))
        .order_by(ExerciseSession.started_at)
    ).all()
    out = {
        "format": EXPORT_VERSION,
        "exported_at": _iso(clock.utcnow()),
        "feedback_target_ms": FEEDBACK_TARGET_MS,
        "repetitions": repetitions,
        "sessions": [
            {
                "session_id": str(session.id),
                "patient": _pseudonym(session.patient_id),
                "exercise": slug,
                "feedback_ms": session.feedback_ms,
            }
            for session, slug in timings
        ],
    }
    return out
