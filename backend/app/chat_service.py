"""Chat between a patient and the physiotherapist they are assigned to.

A conversation is the pair (patient, physiotherapist). Only the two of them
can read it, and the physiotherapist only while the patient is assigned to
them: the database's row-level security says the same (migration 0018), so
an admin sees none of it. After a reassignment the earlier conversation is
kept, and the new physiotherapist starts a new one.

What is written is never copied into the audit log or a notification: the
notification only says that a message arrived.
"""

import uuid
from datetime import UTC, datetime

from sqlalchemy import func, select, update
from sqlalchemy.orm import Session

from app import auth_service, clock, errors, notifications, plan_service
from app.chat_schemas import ChatThread, ConversationOut, MessageOut
from app.models import Account, Message, PatientAssignment
from app.schemas import PersonRef

# How many of the latest messages a conversation shows.
HISTORY = 200
_NEVER = datetime.min.replace(tzinfo=UTC)


def _conversation(patient_id: uuid.UUID, physio_id: uuid.UUID):
    return (Message.patient_id == patient_id, Message.physiotherapist_id == physio_id)


def _out(message: Message, viewer: Account, people: dict[uuid.UUID, Account]) -> MessageOut:
    return MessageOut(
        id=message.id,
        sender=PersonRef.model_validate(people[message.sender_id]),
        mine=message.sender_id == viewer.id,
        body=message.body,
        created_at=message.created_at,
        read_at=message.read_at,
    )


def _unread_for(db: Session, reader: Account, patient_id: uuid.UUID, physio_id: uuid.UUID) -> int:
    return db.execute(
        select(func.count())
        .select_from(Message)
        .where(
            *_conversation(patient_id, physio_id), Message.sender_id != reader.id, Message.read_at.is_(None)
        )
    ).scalar_one()


def thread(db: Session, viewer: Account, patient: Account, physio: Account | None) -> ChatThread:
    """The latest messages of the conversation, oldest first."""
    if physio is None:
        return ChatThread(with_person=None, messages=[], unread=0, can_send=False)
    latest = list(
        db.execute(
            select(Message)
            .where(*_conversation(patient.id, physio.id))
            .order_by(Message.created_at.desc(), Message.id.desc())
            .limit(HISTORY)
        ).scalars()
    )
    people = {patient.id: patient, physio.id: physio}
    other = physio if viewer.id == patient.id else patient
    return ChatThread(
        with_person=PersonRef.model_validate(other),
        messages=[_out(message, viewer, people) for message in reversed(latest)],
        unread=_unread_for(db, viewer, patient.id, physio.id),
        can_send=True,
    )


def send(db: Session, sender: Account, patient: Account, physio: Account, body: str) -> MessageOut:
    """Stores the message. The other person is notified unless they already
    have an unread message in this conversation, so a burst of messages is
    one notification, not ten."""
    recipient = physio if sender.id == patient.id else patient
    already_told = _unread_for(db, recipient, patient.id, physio.id) > 0
    message = Message(
        patient_id=patient.id,
        physiotherapist_id=physio.id,
        sender_id=sender.id,
        body=body,
        created_at=clock.utcnow(),
    )
    db.add(message)
    if not already_told:
        notifications.send(
            db,
            recipient.id,
            notifications.CHAT_MESSAGE,
            f"New message from {sender.full_name}",
            "Open the chat to read it.",
            link="/patient/chat" if recipient.id == patient.id else f"/physio/chat?patient={patient.id}",
        )
    db.commit()
    return _out(message, sender, {patient.id: patient, physio.id: physio})


def mark_read(db: Session, reader: Account, patient_id: uuid.UUID, physio_id: uuid.UUID) -> None:
    """Everything the other person sent in this conversation is now read."""
    db.execute(
        update(Message)
        .where(
            *_conversation(patient_id, physio_id), Message.sender_id != reader.id, Message.read_at.is_(None)
        )
        .values(read_at=clock.utcnow())
    )
    db.commit()


# --- The patient's side ----------------------------------------------------------


def patient_thread(db: Session, patient: Account) -> ChatThread:
    return thread(db, patient, patient, auth_service.current_physiotherapist(db, patient.id))


def patient_send(db: Session, patient: Account, body: str) -> MessageOut:
    physio = auth_service.current_physiotherapist(db, patient.id)
    if physio is None:
        raise errors.conflict(
            "no_physiotherapist",
            "You do not have a physiotherapist to message yet. Ask the clinic to assign one.",
        )
    return send(db, patient, patient, physio, body)


def patient_mark_read(db: Session, patient: Account) -> None:
    physio = auth_service.current_physiotherapist(db, patient.id)
    if physio is not None:
        mark_read(db, patient, patient.id, physio.id)


# --- The physiotherapist's side --------------------------------------------------


def conversations(db: Session, physio: Account) -> list[ConversationOut]:
    """One row per patient assigned now, whether or not either has written
    yet: the most recent conversation first, then by name."""
    patients = list(
        db.execute(
            select(Account)
            .join(PatientAssignment, PatientAssignment.patient_id == Account.id)
            .where(PatientAssignment.physiotherapist_id == physio.id, PatientAssignment.ended_at.is_(None))
        ).scalars()
    )
    if not patients:
        return []
    ids = [patient.id for patient in patients]
    newest = (
        select(
            Message.id,
            func.row_number()
            .over(partition_by=Message.patient_id, order_by=(Message.created_at.desc(), Message.id.desc()))
            .label("position"),
        )
        .where(Message.physiotherapist_id == physio.id, Message.patient_id.in_(ids))
        .subquery()
    )
    latest = {
        message.patient_id: message
        for message in db.execute(
            select(Message).join(newest, newest.c.id == Message.id).where(newest.c.position == 1)
        ).scalars()
    }
    unread = dict(
        db.execute(
            select(Message.patient_id, func.count())
            .where(
                Message.physiotherapist_id == physio.id,
                Message.patient_id.in_(ids),
                Message.sender_id != physio.id,
                Message.read_at.is_(None),
            )
            .group_by(Message.patient_id)
        ).all()
    )
    rows = []
    for patient in patients:
        last = latest.get(patient.id)
        rows.append(
            ConversationOut(
                patient=PersonRef.model_validate(patient),
                last_message=_out(last, physio, {patient.id: patient, physio.id: physio}) if last else None,
                unread=unread.get(patient.id, 0),
            )
        )
    rows.sort(key=lambda row: row.patient.full_name.lower())
    rows.sort(key=lambda row: row.last_message.created_at if row.last_message else _NEVER, reverse=True)
    return rows


def physio_thread(db: Session, physio: Account, patient_id: uuid.UUID) -> ChatThread:
    patient = plan_service.patient_on_roster(db, physio.id, patient_id)
    return thread(db, physio, patient, physio)


def physio_send(db: Session, physio: Account, patient_id: uuid.UUID, body: str) -> MessageOut:
    patient = plan_service.patient_on_roster(db, physio.id, patient_id)
    return send(db, physio, patient, physio, body)


def physio_mark_read(db: Session, physio: Account, patient_id: uuid.UUID) -> None:
    patient = plan_service.patient_on_roster(db, physio.id, patient_id)
    mark_read(db, physio, patient.id, physio.id)
