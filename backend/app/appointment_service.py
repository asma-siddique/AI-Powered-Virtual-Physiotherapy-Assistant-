"""Meeting a physiotherapist in person (migration 0028).

A physiotherapist says whether they meet patients, where, and at what hours.
A patient says which city and area they are in, sees their own
physiotherapist first and the others nearby, and asks for a free time. The
physiotherapist accepts or rejects; either side can cancel until it starts.

- Offering visits does not promise every hour. A time is free only if it is
  in the clinic's hours, far enough ahead, and not asked for by anyone else.
- A visit does not reassign the patient and does not open their sessions: a
  physiotherapist they are not assigned to sees the appointment only.
- "Near" means the same city, the patient's own area first. There are no
  coordinates, so no distances.
- Times are kept in UTC and shown on the clinic's clock.
"""

import uuid
from collections.abc import Iterable
from datetime import UTC, date, datetime, timedelta

from sqlalchemy import delete, or_, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app import audit, auth_service, clock, errors, notifications, rls
from app.appointment_schemas import (
    AppointmentIn,
    AppointmentOut,
    ClinicCard,
    ClinicIn,
    ClinicOut,
    ClinicSearch,
    HoursWindow,
    LocalityIn,
    LocalityOut,
    Slot,
    SlotDay,
    clock_time_of,
    minutes_of,
)
from app.config import get_settings
from app.models import (
    Account,
    Appointment,
    ClinicHours,
    ClinicProfile,
    PatientAssignment,
    PatientLocality,
    PhysiotherapistProfile,
    Role,
)
from app.schemas import PersonRef

# How far ahead a patient can book, and the least notice a clinic gets.
BOOKING_DAYS = 28
MIN_NOTICE = timedelta(hours=2)
# Requests waiting for an answer that one patient may have at a time, so
# nobody can hold a clinic's hours without meaning to come.
MAX_PENDING = 3
# How many appointments a list goes back.
HISTORY = 200
# These hold their time; a rejected or cancelled one gives it back.
HOLDING = ("pending", "accepted")

Span = tuple[datetime, datetime]


# --- The clinic's clock ----------------------------------------------------------


def _offset() -> timedelta:
    return timedelta(minutes=get_settings().clinic_utc_offset_minutes)


def _clinic_time(moment: datetime) -> datetime:
    """A moment as the clinic's own clock shows it, without an offset."""
    return moment.astimezone(UTC).replace(tzinfo=None) + _offset()


def _moment(day: date, minutes: int) -> datetime:
    return datetime(day.year, day.month, day.day, tzinfo=UTC) + timedelta(minutes=minutes) - _offset()


def _words(moment: datetime) -> str:
    local = _clinic_time(moment)
    return f"{local:%A} {local.day} {local:%B} at {local:%H:%M}"


# --- The physiotherapist's clinic ------------------------------------------------


def _windows(db: Session, physio_ids: Iterable[uuid.UUID]) -> dict[uuid.UUID, list[ClinicHours]]:
    rows: dict[uuid.UUID, list[ClinicHours]] = {}
    for row in db.execute(
        select(ClinicHours)
        .where(ClinicHours.physiotherapist_id.in_(list(physio_ids)))
        .order_by(ClinicHours.weekday, ClinicHours.start_minutes)
    ).scalars():
        rows.setdefault(row.physiotherapist_id, []).append(row)
    return rows


def _windows_out(rows: Iterable[ClinicHours]) -> list[HoursWindow]:
    return [
        HoursWindow(
            weekday=row.weekday, start=clock_time_of(row.start_minutes), end=clock_time_of(row.end_minutes)
        )
        for row in rows
    ]


def clinic_of(db: Session, physio: Account) -> ClinicOut:
    clinic = db.get(ClinicProfile, physio.id)
    return ClinicOut(
        offers_in_person=clinic.offers_in_person if clinic else False,
        specialization=clinic.specialization if clinic else None,
        clinic_name=clinic.clinic_name if clinic else None,
        address=clinic.address if clinic else None,
        city=clinic.city if clinic else None,
        locality=clinic.locality if clinic else None,
        phone=clinic.phone if clinic else None,
        visit_minutes=clinic.visit_minutes if clinic else 30,
        hours=_windows_out(_windows(db, [physio.id]).get(physio.id, [])),
    )


def save_clinic(db: Session, physio: Account, body: ClinicIn, ip: str | None) -> ClinicOut:
    """Saves the form as a whole. Appointments already made are not touched:
    they keep their time and place, and the physiotherapist answers or
    cancels them one by one."""
    # Row lock: a patient booking at this moment is handled before or after,
    # never halfway through a change of hours.
    clinic = _locked_clinic(db, physio.id)
    if clinic is None:
        clinic = ClinicProfile(physiotherapist_id=physio.id)
        db.add(clinic)
    for field in (
        "offers_in_person",
        "specialization",
        "clinic_name",
        "address",
        "city",
        "locality",
        "phone",
        "visit_minutes",
    ):
        setattr(clinic, field, getattr(body, field))
    clinic.updated_at = clock.utcnow()
    db.flush()
    db.execute(delete(ClinicHours).where(ClinicHours.physiotherapist_id == physio.id))
    db.add_all(
        ClinicHours(
            physiotherapist_id=physio.id,
            weekday=window.weekday,
            start_minutes=minutes_of(window.start),
            end_minutes=minutes_of(window.end),
        )
        for window in body.hours
    )
    audit.record(
        db,
        "clinic.saved",
        actor_id=physio.id,
        target_type="account",
        target_id=physio.id,
        detail={"offers_in_person": body.offers_in_person, "city": body.city},
        ip=ip,
    )
    db.commit()
    return clinic_of(db, physio)


def _locked_clinic(db: Session, physio_id: uuid.UUID) -> ClinicProfile | None:
    return db.execute(
        select(ClinicProfile)
        .where(ClinicProfile.physiotherapist_id == physio_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    ).scalar_one_or_none()


# --- Free times ------------------------------------------------------------------


def _holding(db: Session, where, now: datetime) -> list[Appointment]:
    return list(
        db.execute(
            select(Appointment).where(where, Appointment.status.in_(HOLDING), Appointment.ends_at > now)
        ).scalars()
    )


def _overlaps(start: datetime, end: datetime, taken: Iterable[Span]) -> bool:
    return any(start < other_end and other_start < end for other_start, other_end in taken)


def _free(
    clinic: ClinicProfile, hours: Iterable[ClinicHours], taken: list[Span], now: datetime
) -> list[datetime]:
    """Every start still on offer, in order."""
    by_weekday: dict[int, list[ClinicHours]] = {}
    for window in hours:
        by_weekday.setdefault(window.weekday, []).append(window)
    length = timedelta(minutes=clinic.visit_minutes)
    today = _clinic_time(now).date()
    starts = []
    for ahead in range(BOOKING_DAYS + 1):
        day = today + timedelta(days=ahead)
        for window in by_weekday.get(day.weekday(), []):
            last = window.end_minutes - clinic.visit_minutes
            for minutes in range(window.start_minutes, last + 1, clinic.visit_minutes):
                start = _moment(day, minutes)
                if start >= now + MIN_NOTICE and not _overlaps(start, start + length, taken):
                    starts.append(start)
    return starts


def _spans(appointments: Iterable[Appointment]) -> list[Span]:
    return [(a.starts_at, a.ends_at) for a in appointments]


def _visitable(*where):
    """Clinics that take visits, of physiotherapists who may see patients."""
    return (
        select(ClinicProfile, Account)
        .join(Account, Account.id == ClinicProfile.physiotherapist_id)
        .join(PhysiotherapistProfile, PhysiotherapistProfile.account_id == Account.id)
        .where(
            ClinicProfile.offers_in_person.is_(True),
            Account.role == Role.physiotherapist,
            Account.is_active.is_(True),
            PhysiotherapistProfile.status == "verified",
            *where,
        )
    )


def _not_visitable() -> errors.ApiError:
    return errors.conflict(
        "clinic_unavailable",
        "This physiotherapist is not taking in-person appointments. Choose another one.",
    )


def free_times(db: Session, patient: Account, physio_id: uuid.UUID) -> list[SlotDay]:
    """The free times of one clinic by day; days with none are left out."""
    now = clock.utcnow()
    # As the system: who else has booked decides what is free, and only the
    # times that are left leave this function.
    with rls.system(db):
        found = db.execute(_visitable(ClinicProfile.physiotherapist_id == physio_id)).one_or_none()
        if found is None:
            raise _not_visitable()
        clinic = found[0]
        taken = _holding(
            db, or_(Appointment.physiotherapist_id == physio_id, Appointment.patient_id == patient.id), now
        )
        starts = _free(clinic, _windows(db, [physio_id]).get(physio_id, []), _spans(taken), now)
    days: dict[date, list[Slot]] = {}
    for start in starts:
        local = _clinic_time(start)
        days.setdefault(local.date(), []).append(Slot(starts_at=start, time=f"{local:%H:%M}"))
    return [SlotDay(day=day, slots=slots) for day, slots in days.items()]


# --- Finding a physiotherapist ---------------------------------------------------


def locality_of(db: Session, patient: Account) -> LocalityOut:
    row = db.get(PatientLocality, patient.id)
    return LocalityOut(city=row.city if row else None, locality=row.locality if row else None)


def save_locality(db: Session, patient: Account, body: LocalityIn) -> LocalityOut:
    row = db.get(PatientLocality, patient.id)
    if row is None:
        row = PatientLocality(patient_id=patient.id)
        db.add(row)
    row.city = body.city
    row.locality = body.locality
    row.updated_at = clock.utcnow()
    db.commit()
    return locality_of(db, patient)


def same_area(one: str | None, other: str | None) -> bool:
    """Whether two areas of a city are the same as people write them:
    "gulberg" and "Gulberg III" are, "Johar Town" and "Model Town" are not."""
    a = "".join(c if c.isalnum() else " " for c in (one or "").casefold()).split()
    b = "".join(c if c.isalnum() else " " for c in (other or "").casefold()).split()
    if not a or not b:
        return False
    short, long = sorted((a, b), key=len)
    return long[: len(short)] == short


def search(db: Session, patient: Account) -> ClinicSearch:
    """The patient's own physiotherapist, and everyone else in their city who
    meets patients in person, those in their area first."""
    now = clock.utcnow()
    where = locality_of(db, patient)
    assigned = auth_service.current_physiotherapist(db, patient.id)
    wanted = [ClinicProfile.city == where.city] if where.city else []
    if assigned is not None:
        wanted.append(ClinicProfile.physiotherapist_id == assigned.id)
    if not wanted:
        return ClinicSearch(assigned=None, assigned_clinic=None, others=[])

    with rls.system(db):
        found = db.execute(_visitable(or_(*wanted))).all()
        ids = [account.id for _, account in found]
        hours = _windows(db, ids)
        taken: dict[uuid.UUID, list[Span]] = {}
        for appointment in _holding(db, Appointment.physiotherapist_id.in_(ids), now):
            taken.setdefault(appointment.physiotherapist_id, []).append(
                (appointment.starts_at, appointment.ends_at)
            )
    cards = []
    for clinic, account in found:
        free = _free(clinic, hours.get(account.id, []), taken.get(account.id, []), now)
        cards.append(
            ClinicCard(
                physiotherapist=PersonRef.model_validate(account),
                specialization=clinic.specialization,
                clinic_name=clinic.clinic_name,
                address=clinic.address,
                city=clinic.city,
                locality=clinic.locality,
                phone=clinic.phone,
                visit_minutes=clinic.visit_minutes,
                hours=_windows_out(hours.get(account.id, [])),
                in_locality=clinic.city == where.city and same_area(clinic.locality, where.locality),
                next_free=_clinic_time(free[0]) if free else None,
            )
        )
    mine = [c for c in cards if assigned is not None and c.physiotherapist.id == assigned.id]
    others = [c for c in cards if c not in mine]
    # The patient's area first; then whoever is free soonest.
    others.sort(
        key=lambda c: (
            not c.in_locality,
            c.next_free is None,
            c.next_free or datetime.max,
            c.physiotherapist.full_name.casefold(),
        )
    )
    return ClinicSearch(
        assigned=PersonRef.model_validate(assigned) if assigned else None,
        assigned_clinic=mine[0] if mine else None,
        others=others,
    )


# --- Appointments ----------------------------------------------------------------


def _is_open(appointment: Appointment, now: datetime) -> bool:
    return appointment.status in HOLDING and appointment.starts_at > now


def _out(db: Session, appointments: list[Appointment]) -> list[AppointmentOut]:
    now = clock.utcnow()
    ids = {a.patient_id for a in appointments} | {a.physiotherapist_id for a in appointments}
    people = {a.id: a for a in db.execute(select(Account).where(Account.id.in_(ids))).scalars()}
    assigned = set(
        tuple(row)
        for row in db.execute(
            select(PatientAssignment.patient_id, PatientAssignment.physiotherapist_id).where(
                PatientAssignment.patient_id.in_({a.patient_id for a in appointments}),
                PatientAssignment.ended_at.is_(None),
            )
        ).all()
    )
    return [
        AppointmentOut(
            id=a.id,
            patient=PersonRef.model_validate(people[a.patient_id]),
            physiotherapist=PersonRef.model_validate(people[a.physiotherapist_id]),
            status=a.status,
            starts_at=a.starts_at,
            ends_at=a.ends_at,
            clinic_time=_clinic_time(a.starts_at),
            clinic_name=a.clinic_name,
            address=a.address,
            city=a.city,
            locality=a.locality,
            phone=a.phone,
            reason=a.reason,
            created_at=a.created_at,
            answered_at=a.answered_at,
            answer_note=a.answer_note,
            cancelled_at=a.cancelled_at,
            cancelled_by=a.cancelled_by,
            cancel_note=a.cancel_note,
            is_open=_is_open(a, now),
            unanswered=a.status == "pending" and a.starts_at <= now,
            assigned=(a.patient_id, a.physiotherapist_id) in assigned,
        )
        for a in appointments
    ]


def listing(db: Session, person: Account) -> list[AppointmentOut]:
    """A patient's or a physiotherapist's own appointments, latest first."""
    mine = Appointment.patient_id if person.role == Role.patient else Appointment.physiotherapist_id
    rows = db.execute(
        select(Appointment)
        .where(mine == person.id)
        .order_by(Appointment.starts_at.desc(), Appointment.created_at.desc())
        .limit(HISTORY)
    ).scalars()
    return _out(db, list(rows))


def _taken() -> errors.ApiError:
    return errors.conflict("time_taken", "That time is no longer free. Choose another one.")


def request(db: Session, patient: Account, body: AppointmentIn, ip: str | None) -> AppointmentOut:
    """Asks for one of the clinic's free times. It is held for this patient
    until the physiotherapist answers."""
    now = clock.utcnow()
    with rls.system(db):
        # Row lock: two patients asking for the same time are handled one
        # after the other, and the second finds it taken.
        clinic = _locked_clinic(db, body.physiotherapist_id)
        found = db.execute(
            _visitable(ClinicProfile.physiotherapist_id == body.physiotherapist_id)
        ).one_or_none()
        if clinic is None or found is None:
            raise _not_visitable()
        physio = found[1]
        taken = _holding(db, Appointment.physiotherapist_id == physio.id, now)
        free = _free(clinic, _windows(db, [physio.id]).get(physio.id, []), _spans(taken), now)
    if body.starts_at not in free:
        raise _taken()

    ends_at = body.starts_at + timedelta(minutes=clinic.visit_minutes)
    own = _holding(db, Appointment.patient_id == patient.id, now)
    waiting = [a for a in own if a.status == "pending" and a.starts_at > now]
    if any(a.physiotherapist_id == physio.id for a in waiting):
        raise errors.conflict(
            "already_requested",
            f"You are already waiting for an answer from {physio.full_name}. "
            "Cancel that request first if you want a different time.",
        )
    if len(waiting) >= MAX_PENDING:
        raise errors.conflict(
            "too_many_requests",
            f"You already have {MAX_PENDING} requests waiting for an answer. Cancel one to ask for another.",
        )
    if _overlaps(body.starts_at, ends_at, _spans(own)):
        raise errors.conflict("own_overlap", "You already have an appointment at that time.")

    appointment = Appointment(
        id=uuid.uuid4(),
        patient_id=patient.id,
        physiotherapist_id=physio.id,
        starts_at=body.starts_at,
        ends_at=ends_at,
        status="pending",
        reason=body.reason,
        clinic_name=clinic.clinic_name,
        address=clinic.address,
        city=clinic.city,
        locality=clinic.locality,
        phone=clinic.phone,
        created_at=now,
    )
    db.add(appointment)
    try:
        db.flush()
    except IntegrityError as exc:
        db.rollback()
        raise _taken() from exc
    _record(db, "appointment.requested", patient, appointment, ip)
    # The reason is not repeated: a notification may show on a locked screen.
    notifications.send(
        db,
        physio.id,
        notifications.APPOINTMENT_REQUESTED,
        "New appointment request",
        f"{patient.full_name} asks to see you on {_words(appointment.starts_at)}.",
        link="/physio/appointments",
    )
    db.commit()
    return _out(db, [appointment])[0]


def _record(db: Session, action: str, actor: Account, appointment: Appointment, ip: str | None) -> None:
    # Never the reason or a note: those are between the two of them.
    audit.record(
        db,
        action,
        actor_id=actor.id,
        target_type="appointment",
        target_id=appointment.id,
        detail={"starts_at": appointment.starts_at.isoformat()},
        ip=ip,
    )


def _own(db: Session, person: Account, appointment_id: uuid.UUID) -> Appointment:
    """The person's own appointment, locked. Anyone else's is "not found"."""
    mine = Appointment.patient_id if person.role == Role.patient else Appointment.physiotherapist_id
    appointment = db.execute(
        select(Appointment).where(Appointment.id == appointment_id, mine == person.id).with_for_update()
    ).scalar_one_or_none()
    if appointment is None:
        raise errors.not_found("Appointment not found.")
    return appointment


def answer(
    db: Session, physio: Account, appointment_id: uuid.UUID, accept: bool, note: str | None, ip: str | None
) -> AppointmentOut:
    """The physiotherapist accepts or rejects a request."""
    appointment = _own(db, physio, appointment_id)
    now = clock.utcnow()
    if appointment.status != "pending":
        raise errors.conflict(
            "appointment_answered", f"This request is already {appointment.status}. Refresh the list."
        )
    if appointment.starts_at <= now:
        raise errors.conflict("appointment_past", "The time of this request has already passed.")
    appointment.status = "accepted" if accept else "rejected"
    appointment.answered_at = now
    appointment.answer_note = note
    _record(db, f"appointment.{appointment.status}", physio, appointment, ip)
    when = _words(appointment.starts_at)
    notifications.send(
        db,
        appointment.patient_id,
        notifications.APPOINTMENT_ANSWERED,
        "Your appointment is confirmed" if accept else "Your appointment request was declined",
        f"{physio.full_name} will see you on {when} at {appointment.clinic_name}."
        if accept
        else f"{physio.full_name} cannot see you on {when}. Choose another time or another physiotherapist.",
        link="/patient/appointments",
    )
    db.commit()
    return _out(db, [appointment])[0]


def cancel(
    db: Session, person: Account, appointment_id: uuid.UUID, note: str | None, ip: str | None
) -> AppointmentOut:
    """Either side calls the visit off. A physiotherapist rejects a request
    rather than cancelling it."""
    appointment = _own(db, person, appointment_id)
    now = clock.utcnow()
    if appointment.status not in HOLDING:
        raise errors.conflict(
            "appointment_closed", f"This appointment is already {appointment.status}. Refresh the list."
        )
    if appointment.starts_at <= now:
        raise errors.conflict("appointment_past", "The time of this appointment has already passed.")
    by_patient = person.role == Role.patient
    if not by_patient and appointment.status == "pending":
        raise errors.conflict("appointment_pending", "Accept or reject this request instead.")
    _close(appointment, person.role.value, note, now)
    _record(db, "appointment.cancelled", person, appointment, ip)
    notifications.send(
        db,
        appointment.physiotherapist_id if by_patient else appointment.patient_id,
        notifications.APPOINTMENT_CANCELLED,
        "An appointment was cancelled",
        f"{person.full_name} cancelled the appointment on {_words(appointment.starts_at)}.",
        link="/physio/appointments" if by_patient else "/patient/appointments",
    )
    db.commit()
    return _out(db, [appointment])[0]


def _close(appointment: Appointment, by: str, note: str | None, now: datetime) -> None:
    appointment.status = "cancelled"
    appointment.cancelled_by = by
    appointment.cancelled_at = now
    appointment.cancel_note = note


def close_account(db: Session, account: Account) -> int:
    """Cancels what is still ahead of someone whose account was switched off,
    or who stopped being a physiotherapist, and tells the other side, so
    nobody travels to a visit that will not happen. Part of the caller's
    transaction; returns how many were cancelled."""
    now = clock.utcnow()
    # An admin does this, and admins cannot see appointments themselves.
    with rls.system(db):
        theirs = or_(Appointment.patient_id == account.id, Appointment.physiotherapist_id == account.id)
        rows = [a for a in _holding(db, theirs, now) if a.starts_at > now]
        for appointment in rows:
            _close(appointment, "system", None, now)
            is_patient = appointment.patient_id == account.id
            notifications.send(
                db,
                appointment.physiotherapist_id if is_patient else appointment.patient_id,
                notifications.APPOINTMENT_CANCELLED,
                "An appointment was cancelled",
                f"{account.full_name} is no longer available, so the appointment on "
                f"{_words(appointment.starts_at)} was cancelled.",
                link="/physio/appointments" if is_patient else "/patient/appointments",
            )
        # Written while still acting as the system.
        db.flush()
    return len(rows)
