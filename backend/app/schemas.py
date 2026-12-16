import re
import uuid
from datetime import datetime
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

from app.models import Role
from app.security import password_problem


def checked_password(value: str) -> str:
    problem = password_problem(value)
    if problem:
        raise ValueError(problem)
    return value


class _NewAccount(BaseModel):
    """What anyone creating their own account gives."""

    full_name: str = Field(min_length=2, max_length=120)
    identifier: str = Field(min_length=3, max_length=254, description="Email address or mobile number")
    password: str = Field(min_length=8, max_length=128)

    @field_validator("full_name")
    @classmethod
    def _tidy_name(cls, value: str) -> str:
        value = " ".join(value.split())
        if len(value) < 2:
            raise ValueError("Enter your full name.")
        return value

    @field_validator("password")
    @classmethod
    def _password_policy(cls, value: str) -> str:
        return checked_password(value)


class RegisterRequest(_NewAccount):
    invite_code: str = Field(min_length=4, max_length=32)


# Councils that register physiotherapists, by the short name stored with a
# profile. One fixed name per council, so the same registration cannot be
# claimed twice under two spellings.
COUNCILS = {"AHPC": "Allied Health Professionals Council (Pakistan)"}
Council = Literal["AHPC"]


def tidy_registration_number(value: str) -> str:
    """Written as on the certificate, but "ahpc 12" and "AHPC  12" are one number."""
    value = " ".join(value.split()).upper()
    if not re.fullmatch(r"[A-Z0-9][A-Z0-9 /-]{1,39}", value):
        raise ValueError("Enter the registration number as it is on the certificate.")
    return value


class PhysiotherapistApplication(_NewAccount):
    """A physiotherapist applying to join. An admin checks the registration
    on the council's own website before they can work with patients."""

    licence_number: str = Field(min_length=2, max_length=40, description="Registration number")
    council: Council = "AHPC"

    _tidy_number = field_validator("licence_number")(tidy_registration_number)


class LoginRequest(BaseModel):
    identifier: str = Field(min_length=1, max_length=254)
    password: str = Field(min_length=1, max_length=128)
    # The role the user picked on the sign-in screen. When sent, it must match
    # the account's real role or sign-in fails like any other wrong detail.
    role: Role | None = None


class RefreshRequest(BaseModel):
    refresh_token: str = Field(min_length=10, max_length=512)


class ChangePasswordRequest(BaseModel):
    current_password: str = Field(min_length=1, max_length=128)
    new_password: str = Field(min_length=8, max_length=128)

    @field_validator("new_password")
    @classmethod
    def _password_policy(cls, value: str) -> str:
        return checked_password(value)


class AccountOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    full_name: str
    email: str | None
    mobile: str | None
    role: Role
    is_active: bool
    created_at: datetime


class PersonRef(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    full_name: str


class TokenPair(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    expires_in: int


class RegistrationOut(BaseModel):
    """A physiotherapist's own registration and where its review stands."""

    # pending | verified | rejected
    status: str
    licence_number: str | None
    council: str | None
    council_name: str | None
    # Why it was rejected, from the admin.
    review_note: str | None


class MeResponse(BaseModel):
    account: AccountOut
    # Set for patients only: the physiotherapist currently responsible for them.
    physiotherapist: PersonRef | None = None
    # Physiotherapists only: their registration. The app shows nothing but a
    # waiting page until its status is "verified"; the API refuses the rest.
    registration: RegistrationOut | None = None
    # Patients only: whether the current advisory has been acknowledged. The app
    # sends a patient to the advisory screen while this is false.
    advisory_acknowledged: bool | None = None
    # True while the password is a temporary one issued by an admin. The app
    # then shows nothing but the screen for choosing a new password.
    password_change_required: bool = False


class AuthResponse(MeResponse):
    tokens: TokenPair


class SessionOut(BaseModel):
    id: uuid.UUID
    # For example "Chrome on Windows".
    device: str
    created_at: datetime
    last_seen_at: datetime
    ip: str | None
    current: bool


class SignedOutCount(BaseModel):
    signed_out: int


class InviteCodeOut(BaseModel):
    id: uuid.UUID
    code: str
    created_at: datetime
    expires_at: datetime
    status: str  # active | redeemed | expired
    redeemed_by: PersonRef | None = None


class PatientSummary(BaseModel):
    id: uuid.UUID
    full_name: str
    email: str | None
    mobile: str | None
    is_active: bool
    assigned_at: datetime


class AuditEntryOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: int
    actor_id: uuid.UUID | None
    action: str
    target_type: str | None
    target_id: str | None
    detail: dict[str, Any]
    created_at: datetime


class DisclaimerPoint(BaseModel):
    heading: str
    body: str


class DisclaimerOut(BaseModel):
    version: str
    title: str
    intro: str
    points: list[DisclaimerPoint]
    caution: str
    acknowledgment: str


class ConsentStatusOut(BaseModel):
    disclaimer: DisclaimerOut
    acknowledged: bool
    acknowledged_at: datetime | None = None


class ConsentRequest(BaseModel):
    # The version the patient actually read, so an acknowledgment can never be
    # recorded against wording they did not see.
    version: str = Field(min_length=1, max_length=20)
    # Must be sent as true: consent is never assumed from a missing field.
    acknowledged: Literal[True]


class ConsentRecordOut(BaseModel):
    id: uuid.UUID
    account: PersonRef
    disclaimer_version: str
    acknowledged_at: datetime


class NotificationOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: uuid.UUID
    kind: str
    title: str
    body: str
    link: str | None
    created_at: datetime
    read_at: datetime | None


class NotificationList(BaseModel):
    unread_count: int
    items: list[NotificationOut]


class ReminderOut(BaseModel):
    """When a patient is reminded that their exercises are due (US 6.1)."""

    enabled: bool
    # On the patient's own clock, "18:00".
    time: str
    # How far the patient's clock is ahead of UTC; None until their app has
    # reported it, and until then no reminder can be sent.
    utc_offset_minutes: int | None
    # The days their plan prescribes, Monday 0 to Sunday 6; empty without a plan.
    days: list[int]


class ReminderIn(BaseModel):
    enabled: bool | None = None
    time: str | None = Field(default=None, pattern=r"^([01]\d|2[0-3]):[0-5]\d$")
    utc_offset_minutes: int | None = Field(default=None, ge=-720, le=840)
