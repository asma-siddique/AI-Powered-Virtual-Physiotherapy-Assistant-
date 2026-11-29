"""Chat between a patient and their physiotherapist (app.chat_service)."""

import uuid

from fastapi import APIRouter, Response, status

from app import chat_service
from app.chat_schemas import ChatThread, ConversationOut, MessageIn, MessageOut
from app.deps import DbSession, PatientUser, PhysioUser

patient_router = APIRouter(prefix="/patient/messages", tags=["patient: chat"])
physio_router = APIRouter(prefix="/physio", tags=["physiotherapist: chat"])


@patient_router.get("", response_model=ChatThread)
def patient_thread(patient: PatientUser, db: DbSession) -> ChatThread:
    """The conversation with the patient's physiotherapist, oldest message first."""
    return chat_service.patient_thread(db, patient)


@patient_router.post("", response_model=MessageOut, status_code=status.HTTP_201_CREATED)
def patient_send(body: MessageIn, patient: PatientUser, db: DbSession) -> MessageOut:
    return chat_service.patient_send(db, patient, body.body)


@patient_router.post("/read", status_code=status.HTTP_204_NO_CONTENT)
def patient_mark_read(patient: PatientUser, db: DbSession) -> Response:
    chat_service.patient_mark_read(db, patient)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@physio_router.get("/conversations", response_model=list[ConversationOut])
def conversations(physio: PhysioUser, db: DbSession) -> list[ConversationOut]:
    """Every patient assigned now, with the latest message and how many are
    unread; the most recent conversation first."""
    return chat_service.conversations(db, physio)


@physio_router.get("/patients/{patient_id}/messages", response_model=ChatThread)
def physio_thread(patient_id: uuid.UUID, physio: PhysioUser, db: DbSession) -> ChatThread:
    return chat_service.physio_thread(db, physio, patient_id)


@physio_router.post(
    "/patients/{patient_id}/messages", response_model=MessageOut, status_code=status.HTTP_201_CREATED
)
def physio_send(patient_id: uuid.UUID, body: MessageIn, physio: PhysioUser, db: DbSession) -> MessageOut:
    return chat_service.physio_send(db, physio, patient_id, body.body)


@physio_router.post("/patients/{patient_id}/messages/read", status_code=status.HTTP_204_NO_CONTENT)
def physio_mark_read(patient_id: uuid.UUID, physio: PhysioUser, db: DbSession) -> Response:
    chat_service.physio_mark_read(db, physio, patient_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)
