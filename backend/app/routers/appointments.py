"""Meeting a physiotherapist in person (app.appointment_service)."""

import uuid

from fastapi import APIRouter, Request, status

from app import appointment_service
from app.appointment_schemas import (
    AppointmentIn,
    AppointmentOut,
    ClinicIn,
    ClinicOut,
    ClinicSearch,
    LocalityIn,
    LocalityOut,
    NoteIn,
    SlotDay,
)
from app.deps import DbSession, PatientUser, PhysioUser, client_ip

patient_router = APIRouter(prefix="/patient", tags=["patient: appointments"])
physio_router = APIRouter(prefix="/physio", tags=["physiotherapist: appointments"])


# --- The patient's side ----------------------------------------------------------


@patient_router.get("/locality", response_model=LocalityOut)
def get_locality(patient: PatientUser, db: DbSession) -> LocalityOut:
    """The city and area the patient searches in, and the cities to choose from."""
    return appointment_service.locality_of(db, patient)


@patient_router.put("/locality", response_model=LocalityOut)
def save_locality(body: LocalityIn, patient: PatientUser, db: DbSession) -> LocalityOut:
    return appointment_service.save_locality(db, patient, body)


@patient_router.get("/clinics", response_model=ClinicSearch)
def find_clinics(patient: PatientUser, db: DbSession) -> ClinicSearch:
    """The patient's own physiotherapist, and the others in their city who
    meet patients in person, those in their area first."""
    return appointment_service.search(db, patient)


@patient_router.get("/clinics/{physiotherapist_id}/slots", response_model=list[SlotDay])
def free_times(physiotherapist_id: uuid.UUID, patient: PatientUser, db: DbSession) -> list[SlotDay]:
    """The free times of the next four weeks, by day. 409 `clinic_unavailable`
    for a physiotherapist who does not take visits."""
    return appointment_service.free_times(db, patient, physiotherapist_id)


@patient_router.get("/appointments", response_model=list[AppointmentOut])
def my_appointments(patient: PatientUser, db: DbSession) -> list[AppointmentOut]:
    return appointment_service.listing(db, patient)


@patient_router.post("/appointments", response_model=AppointmentOut, status_code=status.HTTP_201_CREATED)
def request_appointment(
    body: AppointmentIn, patient: PatientUser, request: Request, db: DbSession
) -> AppointmentOut:
    """Asks for a free time. It stays pending until the physiotherapist answers."""
    return appointment_service.request(db, patient, body, client_ip(request))


@patient_router.post("/appointments/{appointment_id}/cancel", response_model=AppointmentOut)
def patient_cancel(
    appointment_id: uuid.UUID, body: NoteIn, patient: PatientUser, request: Request, db: DbSession
) -> AppointmentOut:
    return appointment_service.cancel(db, patient, appointment_id, body.note, client_ip(request))


# --- The physiotherapist's side --------------------------------------------------


@physio_router.get("/clinic", response_model=ClinicOut)
def get_clinic(physio: PhysioUser, db: DbSession) -> ClinicOut:
    """Whether they meet patients in person, where and when."""
    return appointment_service.clinic_of(db, physio)


@physio_router.put("/clinic", response_model=ClinicOut)
def save_clinic(body: ClinicIn, physio: PhysioUser, request: Request, db: DbSession) -> ClinicOut:
    return appointment_service.save_clinic(db, physio, body, client_ip(request))


@physio_router.get("/appointments", response_model=list[AppointmentOut])
def physio_appointments(physio: PhysioUser, db: DbSession) -> list[AppointmentOut]:
    return appointment_service.listing(db, physio)


@physio_router.post("/appointments/{appointment_id}/accept", response_model=AppointmentOut)
def accept(
    appointment_id: uuid.UUID, body: NoteIn, physio: PhysioUser, request: Request, db: DbSession
) -> AppointmentOut:
    return appointment_service.answer(db, physio, appointment_id, True, body.note, client_ip(request))


@physio_router.post("/appointments/{appointment_id}/reject", response_model=AppointmentOut)
def reject(
    appointment_id: uuid.UUID, body: NoteIn, physio: PhysioUser, request: Request, db: DbSession
) -> AppointmentOut:
    return appointment_service.answer(db, physio, appointment_id, False, body.note, client_ip(request))


@physio_router.post("/appointments/{appointment_id}/cancel", response_model=AppointmentOut)
def physio_cancel(
    appointment_id: uuid.UUID, body: NoteIn, physio: PhysioUser, request: Request, db: DbSession
) -> AppointmentOut:
    return appointment_service.cancel(db, physio, appointment_id, body.note, client_ip(request))
