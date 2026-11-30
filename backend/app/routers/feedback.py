"""Patient feedback and the staff's answers (app.feedback_service)."""

import uuid
from typing import Literal

from fastapi import APIRouter, Request, status

from app import feedback_service
from app.chat_schemas import Category, FeedbackIn, FeedbackOut, FeedbackResponseIn
from app.deps import AdminUser, DbSession, PatientUser, PhysioUser, client_ip

patient_router = APIRouter(prefix="/patient/feedback", tags=["patient: feedback"])
physio_router = APIRouter(prefix="/physio/feedback", tags=["physiotherapist: feedback"])
admin_router = APIRouter(prefix="/admin/feedback", tags=["admin: feedback"])

State = Literal["open", "resolved", "all"]


@patient_router.get("", response_model=list[FeedbackOut])
def my_feedback(patient: PatientUser, db: DbSession) -> list[FeedbackOut]:
    """Everything the patient has sent, newest first, with any answer."""
    return feedback_service.of_patient(db, patient)


@patient_router.post("", response_model=FeedbackOut, status_code=status.HTTP_201_CREATED)
def give_feedback(body: FeedbackIn, patient: PatientUser, request: Request, db: DbSession) -> FeedbackOut:
    """Read by the patient's physiotherapist and by the PhysioAI team."""
    return feedback_service.submit(db, patient, body, client_ip(request))


@physio_router.get("", response_model=list[FeedbackOut])
def physio_feedback(
    physio: PhysioUser, db: DbSession, state: State = "open", category: Category | None = None
) -> list[FeedbackOut]:
    """Feedback from the physiotherapist's own patients."""
    return feedback_service.listing(db, physio, state, category)


@physio_router.post("/{feedback_id}/respond", response_model=FeedbackOut)
def physio_respond(
    feedback_id: uuid.UUID, body: FeedbackResponseIn, physio: PhysioUser, request: Request, db: DbSession
) -> FeedbackOut:
    return feedback_service.respond(db, physio, feedback_id, body.response, body.resolve, client_ip(request))


@admin_router.get("", response_model=list[FeedbackOut])
def all_feedback(
    admin: AdminUser, db: DbSession, state: State = "open", category: Category | None = None
) -> list[FeedbackOut]:
    """Feedback from every patient."""
    return feedback_service.listing(db, admin, state, category)


@admin_router.post("/{feedback_id}/respond", response_model=FeedbackOut)
def admin_respond(
    feedback_id: uuid.UUID, body: FeedbackResponseIn, admin: AdminUser, request: Request, db: DbSession
) -> FeedbackOut:
    return feedback_service.respond(db, admin, feedback_id, body.response, body.resolve, client_ip(request))
