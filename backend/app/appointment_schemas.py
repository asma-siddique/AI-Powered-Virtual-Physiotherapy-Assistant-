"""What the app sends and gets for in-person visits (app.appointment_service)."""

import re
import uuid
from datetime import date, datetime
from typing import Annotated, Literal

from pydantic import (
    AfterValidator,
    AwareDatetime,
    BaseModel,
    BeforeValidator,
    Field,
    StringConstraints,
    field_validator,
    model_validator,
)

from app.schemas import PersonRef

# The cities a clinic or a patient can be in. Chosen from a list, so that
# "Lahore" and "lahore city" cannot miss each other.
CITIES = (
    "Abbottabad",
    "Bahawalpur",
    "Faisalabad",
    "Gujranwala",
    "Gujrat",
    "Hyderabad",
    "Islamabad",
    "Jhelum",
    "Karachi",
    "Lahore",
    "Mardan",
    "Mirpur",
    "Multan",
    "Murree",
    "Muzaffarabad",
    "Okara",
    "Peshawar",
    "Quetta",
    "Rahim Yar Khan",
    "Rawalpindi",
    "Sahiwal",
    "Sargodha",
    "Sheikhupura",
    "Sialkot",
    "Sukkur",
    "Swat",
    "Wah Cantt",
)

VISIT_LENGTHS = (20, 30, 45, 60)
CLOCK_TIME = r"^([01]\d|2[0-3]):[0-5]\d$"
Status = Literal["pending", "accepted", "rejected", "cancelled"]


def _tidy(value: object) -> object:
    """Spaces tidied up; nothing but spaces is the same as not given."""
    return (" ".join(value.split()) or None) if isinstance(value, str) else value


def _known_city(value: str | None) -> str | None:
    if value is not None and value not in CITIES:
        raise ValueError("Choose a city from the list.")
    return value


def _phone(value: str | None) -> str | None:
    if value is None:
        return None
    if not re.fullmatch(r"\+?[\d\s()-]+", value) or not 7 <= sum(c.isdigit() for c in value) <= 15:
        raise ValueError("Enter a valid phone number for the clinic.")
    return value


def _optional(length: int):
    # The limit is on the text itself, so it is not applied to None.
    text = Annotated[str, StringConstraints(max_length=length)]
    return Annotated[text | None, BeforeValidator(_tidy)]


OptionalCity = Annotated[str | None, BeforeValidator(_tidy), AfterValidator(_known_city)]
City = Annotated[str, BeforeValidator(_tidy), AfterValidator(_known_city)]
OptionalNote = _optional(500)


def minutes_of(clock_time: str) -> int:
    hours, minutes = clock_time.split(":")
    return int(hours) * 60 + int(minutes)


def clock_time_of(minutes: int) -> str:
    return f"{minutes // 60:02d}:{minutes % 60:02d}"


# --- The physiotherapist's clinic ---------------------------------------------


class HoursWindow(BaseModel):
    """A stretch of one weekday, on the clinic's own clock."""

    # Monday 0 to Sunday 6.
    weekday: int = Field(ge=0, le=6)
    start: str = Field(pattern=CLOCK_TIME)
    end: str = Field(pattern=CLOCK_TIME)

    @model_validator(mode="after")
    def _in_order(self) -> "HoursWindow":
        if self.start >= self.end:
            raise ValueError("Clinic hours must end after they start.")
        return self


class ClinicIn(BaseModel):
    """Everything on the clinic form. Saving replaces what was there."""

    offers_in_person: bool
    specialization: _optional(120) = None
    clinic_name: _optional(120) = None
    address: _optional(300) = None
    city: OptionalCity = None
    locality: _optional(80) = None
    phone: Annotated[_optional(20), AfterValidator(_phone)] = None
    visit_minutes: int = 30
    hours: list[HoursWindow] = Field(default_factory=list, max_length=21)

    @field_validator("visit_minutes")
    @classmethod
    def _offered_length(cls, value: int) -> int:
        if value not in VISIT_LENGTHS:
            raise ValueError("Choose a visit length from the list.")
        return value

    @model_validator(mode="after")
    def _complete(self) -> "ClinicIn":
        ordered = sorted(self.hours, key=lambda w: (w.weekday, w.start))
        for before, after in zip(ordered, ordered[1:], strict=False):
            if before.weekday == after.weekday and after.start < before.end:
                raise ValueError("Two of the clinic hours on the same day overlap.")
        self.hours = ordered
        if self.offers_in_person:
            if not (self.clinic_name and self.address and self.city and self.locality):
                raise ValueError(
                    "Add the clinic's name, address, city and area before offering in-person appointments."
                )
            if not self.hours:
                raise ValueError("Add the hours you see patients before offering in-person appointments.")
            for window in self.hours:
                if minutes_of(window.end) - minutes_of(window.start) < self.visit_minutes:
                    raise ValueError("Each stretch of clinic hours must be long enough for one visit.")
        return self


class ClinicOut(BaseModel):
    offers_in_person: bool
    specialization: str | None
    clinic_name: str | None
    address: str | None
    city: str | None
    locality: str | None
    phone: str | None
    visit_minutes: int
    hours: list[HoursWindow]
    # What the form offers to choose from.
    cities: list[str] = list(CITIES)
    visit_lengths: list[int] = list(VISIT_LENGTHS)


# --- Finding one --------------------------------------------------------------


class LocalityIn(BaseModel):
    city: City
    locality: _optional(80) = None


class LocalityOut(BaseModel):
    # None until the patient has said where they are.
    city: str | None
    locality: str | None
    cities: list[str] = list(CITIES)


class ClinicCard(BaseModel):
    """A physiotherapist a patient can visit."""

    physiotherapist: PersonRef
    specialization: str | None
    clinic_name: str
    address: str
    city: str
    locality: str
    phone: str | None
    visit_minutes: int
    hours: list[HoursWindow]
    # In the area the patient searched, not only in the same city.
    in_locality: bool
    # The first free time on the clinic's clock, or None when fully booked.
    next_free: datetime | None


class ClinicSearch(BaseModel):
    # The patient's own physiotherapist, if they have one, and their clinic
    # when they meet patients in person (wherever it is).
    assigned: PersonRef | None
    assigned_clinic: ClinicCard | None
    # Everyone else in the city, those in the patient's area first.
    others: list[ClinicCard]


class Slot(BaseModel):
    starts_at: datetime
    # On the clinic's clock, "10:30".
    time: str


class SlotDay(BaseModel):
    day: date
    slots: list[Slot]


# --- Appointments -------------------------------------------------------------


class AppointmentIn(BaseModel):
    physiotherapist_id: uuid.UUID
    # One of the times GET .../slots offered.
    starts_at: AwareDatetime
    reason: OptionalNote = None


class NoteIn(BaseModel):
    note: OptionalNote = None


class AppointmentOut(BaseModel):
    id: uuid.UUID
    patient: PersonRef
    physiotherapist: PersonRef
    status: Status
    starts_at: datetime
    ends_at: datetime
    # The start on the clinic's own clock, without an offset: what to show,
    # wherever the person looking is.
    clinic_time: datetime
    clinic_name: str
    address: str
    city: str
    locality: str
    phone: str | None
    reason: str | None
    created_at: datetime
    answered_at: datetime | None
    answer_note: str | None
    cancelled_at: datetime | None
    cancelled_by: Literal["patient", "physiotherapist", "system"] | None
    cancel_note: str | None
    # Still ahead and still on: pending or accepted, and not started.
    is_open: bool
    # Its time came before it was answered.
    unanswered: bool
    # Whether this patient is one of the physiotherapist's own.
    assigned: bool
