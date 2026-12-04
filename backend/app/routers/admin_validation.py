from typing import Any

from fastapi import APIRouter, Request

from app import validation_service
from app.deps import AdminUser, DbSession, client_ip
from app.session_schemas import ValidationSummary

router = APIRouter(prefix="/admin/validation", tags=["admin: validation data"])


@router.get("", response_model=ValidationSummary)
def validation_summary(_: AdminUser, db: DbSession) -> ValidationSummary:
    """How many repetitions physiotherapists have labelled, and how quickly
    feedback appeared on patients' screens."""
    return validation_service.summary(db)


@router.get("/export")
def export_validation(admin: AdminUser, request: Request, db: DbSession) -> dict[str, Any]:
    """Every labelled repetition beside what the system said, and every
    session's feedback times, without names, for
    `python -m rehab.app_validation`. Each export is audited."""
    return validation_service.export(db, admin, client_ip(request))
