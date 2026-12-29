"""Patient feedback: what a patient wants to say about the app, their
exercises or one of their sessions, and the answer they get.

Read by the patient who wrote it, by the physiotherapist they had when they
wrote it (while the patient is still assigned to them) and by admins. Staff
reply and mark it resolved; nobody can delete it. Row-level security says the
same in the database (migration 0018). The audit log records that feedback
was given or answered, never what was written.
"""

import uuid

from sqlalchemy import select
from sqlalchemy.orm import Session

from app import audit, auth_service, clock, errors, notifications
from app.chat_schemas import FeedbackIn, FeedbackOut, FeedbackSession
from app.models import Account, ExerciseSession, ExerciseTemplate, Feedback, Role
from app.schemas import PersonRef

OPEN, RESOLVED, ALL = "open", "resolved", "all"
# The most a list returns.
LIMIT = 500


def _people(db: Session, items: list[Feedback]) -> dict[uuid.UUID, Account]:
    ids = {item.patient_id for item in items}
    ids |= {item.physiotherapist_id for item in items if item.physiotherapist_id}
    ids |= {item.responded_by for item in items if item.responded_by}
    if not ids:
        return {}
    return {
        account.id: account for account in db.execute(select(Account).where(Account.id.in_(ids))).scalars()
    }


def _sessions(db: Session, items: list[Feedback]) -> dict[uuid.UUID, FeedbackSession]:
    ids = {item.session_id for item in items if item.session_id}
    if not ids:
        return {}
    rows = db.execute(
        select(ExerciseSession.id, ExerciseTemplate.name, ExerciseSession.started_at)
        .join(ExerciseTemplate, ExerciseTemplate.id == ExerciseSession.exercise_template_id)
        .where(ExerciseSession.id.in_(ids))
    ).all()
    return {
        row.id: FeedbackSession(id=row.id, exercise_name=row.name, started_at=row.started_at) for row in rows
    }


def to_out(db: Session, items: list[Feedback]) -> list[FeedbackOut]:
    people = _people(db, items)
    sessions = _sessions(db, items)

    def person(account_id: uuid.UUID | None) -> PersonRef | None:
        return PersonRef.model_validate(people[account_id]) if account_id in people else None

    return [
        FeedbackOut(
            id=item.id,
            patient=person(item.patient_id),
            physiotherapist=person(item.physiotherapist_id),
            category=item.category,
            rating=item.rating,
            message=item.message,
            # A session the reader may no longer see is left out, not guessed.
            session=sessions.get(item.session_id) if item.session_id else None,
            created_at=item.created_at,
            status=item.status,
            response=item.response,
            responded_by=person(item.responded_by),
            responded_at=item.responded_at,
        )
        for item in items
    ]


def submit(db: Session, patient: Account, body: FeedbackIn, ip: str | None) -> FeedbackOut:
    if body.category == "session" and body.session_id is None:
        raise errors.ApiError(422, "session_required", "Choose the session this feedback is about.")
    if body.session_id is not None:
        session = db.get(ExerciseSession, body.session_id)
        if session is None or session.patient_id != patient.id:
            raise errors.not_found("Session not found.")
    physio = auth_service.current_physiotherapist(db, patient.id)
    item = Feedback(
        patient_id=patient.id,
        physiotherapist_id=physio.id if physio else None,
        category=body.category,
        rating=body.rating,
        message=body.message,
        session_id=body.session_id,
        created_at=clock.utcnow(),
        status=OPEN,
    )
    db.add(item)
    db.flush()
    audit.record(
        db,
        "feedback.submitted",
        actor_id=patient.id,
        target_type="feedback",
        target_id=item.id,
        detail={"category": body.category, "rating": body.rating},
        ip=ip,
    )
    if physio is not None:
        notifications.send(
            db,
            physio.id,
            notifications.FEEDBACK_RECEIVED,
            "New feedback from a patient",
            f"{patient.full_name} left feedback.",
            link="/physio/feedback",
        )
    db.commit()
    return to_out(db, [item])[0]


def of_patient(db: Session, patient: Account) -> list[FeedbackOut]:
    items = list(
        db.execute(
            select(Feedback)
            .where(Feedback.patient_id == patient.id)
            .order_by(Feedback.created_at.desc())
            .limit(LIMIT)
        ).scalars()
    )
    return to_out(db, items)


def listing(db: Session, staff: Account, state: str = OPEN, category: str | None = None) -> list[FeedbackOut]:
    """Open feedback first, each group newest first. A physiotherapist gets
    only what their own patients wrote while assigned to them; an admin
    gets everything."""
    query = select(Feedback)
    if staff.role == Role.physiotherapist:
        query = query.where(Feedback.physiotherapist_id == staff.id)
    if state in (OPEN, RESOLVED):
        query = query.where(Feedback.status == state)
    if category is not None:
        query = query.where(Feedback.category == category)
    items = list(
        db.execute(query.order_by(Feedback.status, Feedback.created_at.desc()).limit(LIMIT)).scalars()
    )
    return to_out(db, items)


def respond(
    db: Session, staff: Account, feedback_id: uuid.UUID, response: str, resolve: bool, ip: str | None
) -> FeedbackOut:
    """Writes or replaces the answer. The patient is told."""
    # Row-level security already hides feedback the person may not answer;
    # the role check keeps the rule readable here too.
    item = db.get(Feedback, feedback_id, with_for_update=True)
    if item is None or (staff.role == Role.physiotherapist and item.physiotherapist_id != staff.id):
        raise errors.not_found("Feedback not found.")
    item.response = response
    item.responded_by = staff.id
    item.responded_at = clock.utcnow()
    item.status = RESOLVED if resolve else OPEN
    audit.record(
        db,
        "feedback.responded",
        actor_id=staff.id,
        target_type="feedback",
        target_id=item.id,
        detail={"patient_id": str(item.patient_id), "status": item.status},
        ip=ip,
    )
    notifications.send(
        db,
        item.patient_id,
        notifications.FEEDBACK_ANSWERED,
        "Your feedback was answered",
        f"{staff.full_name} replied to your feedback.",
        link="/patient/feedback",
    )
    db.commit()
    return to_out(db, [item])[0]
