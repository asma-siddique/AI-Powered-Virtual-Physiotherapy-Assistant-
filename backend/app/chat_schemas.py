import uuid
from datetime import datetime
from typing import Annotated, Literal

from pydantic import BaseModel, Field, StringConstraints

from app.schemas import PersonRef

# Also enforced by the database (migrations 0018).
MAX_TEXT = 2000

Text = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=MAX_TEXT)]


# --- Chat ------------------------------------------------------------------------


class MessageIn(BaseModel):
    body: Text


class MessageOut(BaseModel):
    id: uuid.UUID
    sender: PersonRef
    # Whether the person asking wrote it.
    mine: bool
    body: str
    created_at: datetime
    # When the other person opened the conversation after it arrived.
    read_at: datetime | None


class ChatThread(BaseModel):
    """One conversation, oldest message first."""

    # The other person: a patient's physiotherapist, or the patient a
    # physiotherapist is talking to. None for a patient with no physiotherapist.
    with_person: PersonRef | None
    messages: list[MessageOut]
    # Messages from the other person not read yet.
    unread: int
    can_send: bool


class ConversationOut(BaseModel):
    """A physiotherapist's conversation with one of their patients."""

    patient: PersonRef
    last_message: MessageOut | None
    unread: int


# --- Feedback --------------------------------------------------------------------

Category = Literal["app", "exercises", "session", "other"]
FeedbackStatus = Literal["open", "resolved"]


class FeedbackIn(BaseModel):
    category: Category
    message: Text
    rating: int | None = Field(default=None, ge=1, le=5)
    # One of the patient's own sessions, for category "session".
    session_id: uuid.UUID | None = None


class FeedbackResponseIn(BaseModel):
    response: Text
    # Resolved unless said otherwise; False leaves it open (or reopens it).
    resolve: bool = True


class FeedbackSession(BaseModel):
    id: uuid.UUID
    exercise_name: str
    started_at: datetime


class FeedbackOut(BaseModel):
    id: uuid.UUID
    patient: PersonRef
    physiotherapist: PersonRef | None
    category: Category
    rating: int | None
    message: str
    session: FeedbackSession | None
    created_at: datetime
    status: FeedbackStatus
    response: str | None
    responded_by: PersonRef | None
    responded_at: datetime | None
