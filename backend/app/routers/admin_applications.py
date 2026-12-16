"""An admin reviews physiotherapists' registrations (onboarding). The admin
checks each number on the council's own website; the app only records the
decision, who made it and when."""

import uuid
from typing import Literal

from fastapi import APIRouter, Request

from app import profile_service
from app.admin_schemas import ApplicationOut, Rejection
from app.deps import AdminUser, DbSession, client_ip

router = APIRouter(prefix="/admin/physiotherapist-applications", tags=["admin: physiotherapist applications"])


@router.get("", response_model=list[ApplicationOut])
def list_applications(
    _: AdminUser,
    db: DbSession,
    status: Literal["pending", "verified", "rejected", "all"] = "pending",
) -> list[ApplicationOut]:
    """Waiting applications by default, oldest first."""
    return profile_service.applications(db, None if status == "all" else status)


@router.post("/{account_id}/verify", response_model=ApplicationOut)
def verify(account_id: uuid.UUID, admin: AdminUser, request: Request, db: DbSession) -> ApplicationOut:
    """The registration is on the council's website and belongs to this person."""
    decided = profile_service.verify(db, admin, account_id, client_ip(request))
    db.commit()
    return decided


@router.post("/{account_id}/reject", response_model=ApplicationOut)
def reject(
    account_id: uuid.UUID, body: Rejection, admin: AdminUser, request: Request, db: DbSession
) -> ApplicationOut:
    """The registration could not be matched to this person. The reason is
    shown to them."""
    decided = profile_service.reject(db, admin, account_id, body.reason, client_ip(request))
    db.commit()
    return decided
