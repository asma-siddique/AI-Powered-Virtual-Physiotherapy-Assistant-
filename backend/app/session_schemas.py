import math
import uuid
from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from app import pose
from app.exercise_schemas import ExerciseBrief, SeverityCheck
from app.schemas import PersonRef

# What a patient's device sends during a session is measurements only (US 8.2,
# SCRUM-303). A field the API does not know, such as a picture, is refused
# rather than silently dropped, so nothing can ever be sent "just in case".
MEASUREMENTS_ONLY = ConfigDict(extra="forbid")

# Longest session the app will describe a repetition in: six hours.
MAX_SESSION_MS = 6 * 60 * 60 * 1000


class PrecheckRequirements(BaseModel):
    """What the camera has to show before a session with this exercise starts."""

    item_id: uuid.UUID
    exercise: ExerciseBrief
    sets: int
    reps: int
    rest_seconds: int
    difficulty: str
    # Pose landmarks that must be in view, by the pose model's names.
    required_landmarks: list[str]
    min_visibility: float
    min_brightness: float
    hold_ms: int
    # "front" or "side": which way to face the camera, judged by the width of
    # the shoulders against the height of the trunk. From the side a joint
    # needs only its near side in view.
    camera_view: str = "front"
    front_min_ratio: float
    side_max_ratio: float
    # The trunk's least length as a share of the picture's height, and how far
    # the middle of the hips may be from the middle of the picture.
    min_trunk_size: float = 0.0
    max_centre_offset: float = 1.0
    # Below this many frames a second, repetitions are not judged.
    min_frame_rate: float = 0.0
    # Out of the camera's view for this long, the session pauses. 0 never does.
    out_of_view_pause_ms: int = 0


class PrecheckEvidence(BaseModel):
    """What the app measured while the setup held steady. The server judges it
    against the same thresholds; there is no "passed" flag to send."""

    model_config = MEASUREMENTS_ONLY

    # Average brightness of the picture, 0 (black) to 1 (white).
    brightness: float = Field(ge=0, le=1)
    # Landmark name to the lowest visibility seen during the hold, 0 to 1.
    visibility: dict[str, float] = Field(max_length=len(pose.LANDMARKS))
    # How long the setup stayed good, in milliseconds.
    held_ms: int = Field(ge=0, le=600_000)
    # Shoulder width against trunk height during the hold: the least seen
    # when the exercise faces the camera, the most seen when it is side-on.
    shoulder_ratio: float | None = Field(default=None, ge=0, le=10)
    # The shortest the trunk (shoulders to hips) was during the hold, as a
    # share of the picture's height: how close the patient stands.
    trunk_size: float | None = Field(default=None, ge=0, le=5)
    # The furthest the middle of the hips was from the middle of the picture
    # during the hold, as a share of its width.
    centre_offset: float | None = Field(default=None, ge=0, le=1)

    @field_validator("visibility")
    @classmethod
    def _known_landmarks(cls, value: dict[str, float]) -> dict[str, float]:
        for name, score in value.items():
            if name not in pose.LANDMARKS:
                raise ValueError(f"Unknown landmark: {name}")
            if not 0 <= score <= 1:
                raise ValueError("Visibility is a number from 0 to 1.")
        return value


class SessionStart(BaseModel):
    model_config = MEASUREMENTS_ONLY

    plan_exercise_id: uuid.UUID
    precheck: PrecheckEvidence


class FeedbackItem(BaseModel):
    """What one check found in a repetition, at INFO or above."""

    check: str
    label: str
    # info | amber | red
    tier: str
    value: float
    unit: str
    message: str


class PauseIn(BaseModel):
    """The app asks the server to pause a session, with what it measured. The
    server decides whether the pause is due; the app's word is not enough."""

    model_config = MEASUREMENTS_ONLY

    # Only "out_of_view" for now; a pain stop or a manual pause may come later.
    reason: Literal["out_of_view"]
    # How long the camera had not seen the patient, in milliseconds.
    out_of_view_ms: int = Field(ge=0, le=MAX_SESSION_MS)


class PauseOut(BaseModel):
    """Why a session is paused, and what lets it carry on.

    red: a RED repetition; it resumes when that repetition is acknowledged.
    out_of_view: the patient stayed out of the camera's view; it resumes when
    they are back in position."""

    reason: Literal["red", "out_of_view"] = "red"
    # Set for a RED pause: the repetition to acknowledge, and its check.
    repetition_id: uuid.UUID | None = None
    check: str | None = None
    # Set for any other pause: its row in session_pauses.
    pause_id: uuid.UUID | None = None
    message: str


class SessionTotals(BaseModel):
    repetitions: int = 0
    ok: int = 0
    info: int = 0
    amber: int = 0
    red: int = 0


# The most frames of one repetition the server reads: half a minute of video.
MAX_SERIES_FRAMES = 900


class SeriesSpec(BaseModel):
    """What the session needs measured in every frame of a repetition: for
    its classifier (US 4.1), for judging it against the patient's reference,
    or to keep the first repetitions so a reference can be made from them."""

    joints: list[str]
    checks: list[str]
    # The order of one frame's values: both sides of each joint, then each check.
    channels: list[str]
    max_frames: int


class RepetitionIn(BaseModel):
    """One repetition the app counted. It carries measurements only: the
    server decides how serious they are."""

    model_config = MEASUREMENTS_ONLY

    # Made by the app once per repetition, so a retry stores nothing new.
    client_key: uuid.UUID
    set_number: int = Field(ge=1, le=50)
    rep_number: int = Field(ge=1, le=200)
    # Milliseconds since the session started, on the device's clock.
    started_ms: int = Field(ge=0, le=MAX_SESSION_MS)
    ended_ms: int = Field(ge=0, le=MAX_SESSION_MS)
    # Check key -> worst value seen during the repetition, in the check's own
    # unit; null when the body parts it needs were not clearly in view.
    measures: dict[str, float | None] = Field(max_length=20)
    # Only when the session asks for it (its `series`): what was measured in
    # each frame of the repetition, one value per channel, null where it could
    # not be measured. Read by the session's scorer; only the first
    # repetitions of a session keep them, resampled (app.personal).
    frames: list[list[float | None]] | None = Field(default=None, min_length=2, max_length=MAX_SERIES_FRAMES)
    # Frames a second the camera was tracked at during this repetition. Below
    # the minimum the repetition is not judged (SCRUM-345).
    frame_rate: float | None = Field(default=None, ge=0, le=1000)

    @field_validator("frames")
    @classmethod
    def _usable_frames(cls, value: list[list[float | None]] | None) -> list[list[float | None]] | None:
        for frame in value or []:
            if len(frame) > 40:
                raise ValueError("A frame has more values than any model reads.")
            for measured in frame:
                if measured is not None and (not math.isfinite(measured) or abs(measured) > 10_000):
                    raise ValueError("A frame holds a value that is not a usable number.")
        return value

    @field_validator("measures")
    @classmethod
    def _real_numbers(cls, value: dict[str, float | None]) -> dict[str, float | None]:
        for key, measured in value.items():
            if measured is not None and (not math.isfinite(measured) or abs(measured) > 10_000):
                raise ValueError(f"The measure for {key} is not a usable number.")
        return value

    @model_validator(mode="after")
    def _ends_after_it_starts(self) -> "RepetitionIn":
        if self.ended_ms < self.started_ms:
            raise ValueError("A repetition cannot end before it starts.")
        return self


class RepetitionOut(BaseModel):
    id: uuid.UUID
    set_number: int
    rep_number: int
    started_ms: int
    ended_ms: int
    # ok | info | amber | red: the worst of the repetition's checks.
    tier: str
    feedback: list[FeedbackItem]
    # Checks that could not be measured in this repetition.
    unmeasured: list[str]
    # active | paused
    session_status: str
    pause: PauseOut | None
    # What the session's classifier made of it: true for "done correctly".
    # None when no classifier judged this repetition.
    judged_correct: bool | None = None


class ReviewItem(BaseModel):
    """What a check that is not validated yet would have said (app.severity
    .review). Shown to physiotherapists only: it never reaches the patient."""

    check: str
    label: str
    # info | amber | red
    would_be: str
    value: float
    unit: str = "degrees"


class RepetitionLabelIn(BaseModel):
    """A physiotherapist's own judgment of a repetition they watched."""

    correct: bool
    # The tier they would give it; None when they would rather not say.
    tier: Literal["ok", "info", "amber", "red"] | None = None
    # The checks they saw go wrong, by key.
    wrong_checks: list[str] = Field(default=[], max_length=8)
    note: str | None = Field(default=None, max_length=300)


class RepetitionLabelOut(BaseModel):
    correct: bool
    tier: str | None
    wrong_checks: list[str]
    note: str | None
    labelled_by: PersonRef
    updated_at: datetime


class FeedbackLatency(BaseModel):
    """How quickly feedback appeared on the patient's screen after the
    movement ended, as the app measured it (US 3.4: within 300 ms)."""

    count: int
    median_ms: int
    p95_ms: int
    max_ms: int
    # The share of repetitions whose feedback appeared within the target.
    within_target: float
    target_ms: int


class SessionEndIn(BaseModel):
    """What the app measured during the session that only it can: how many
    milliseconds each repetition's feedback took to appear."""

    feedback_ms: list[int] = Field(default=[], max_length=500)

    @field_validator("feedback_ms")
    @classmethod
    def _plausible(cls, value: list[int]) -> list[int]:
        if any(not 0 <= ms <= 60_000 for ms in value):
            raise ValueError("Each time must be between 0 and 60000 milliseconds.")
        return value


class ValidationSummary(BaseModel):
    """How much of the app's own validation data there is so far."""

    labelled_repetitions: int
    labelled_patients: int
    timed_sessions: int
    feedback: FeedbackLatency | None


class Acknowledge(BaseModel):
    repetition_id: uuid.UUID


class PreviousSession(BaseModel):
    """The session of the same exercise before this one, for the comparison."""

    id: uuid.UUID
    ended_at: datetime
    repetitions: int
    # None when that session had nothing to score.
    form_score: int | None
    # What produced its score.
    scoring_version: str | None = None
    # Whether its score can be compared with this one: only when both were
    # produced the same way (same model, same reference).
    comparable: bool = True


class SessionSummary(BaseModel):
    """What a finished session came to (US 4.2). It is built only once the
    session has ended, from repetitions the server has already classified."""

    duration_seconds: int
    totals: SessionTotals
    # 0 to 100. None, never 0, when no repetition could be scored.
    form_score: int | None
    # How many repetitions the score is based on.
    scored_repetitions: int
    # Which rule or model produced the score, and the patient's reference it
    # was judged against, if any.
    scoring_version: str | None
    reference_id: uuid.UUID | None = None
    previous: PreviousSession | None
    # This score minus the previous one; None when either is missing or the
    # two were scored differently (a different model or reference): such a
    # difference would say more about the scorer than about the patient.
    score_change: int | None
    # Why the two are not compared, when they are not.
    comparison_note: str | None = None


class SessionBrief(BaseModel):
    """One finished session in a list: the history (US 5.1) and the
    physiotherapist's views (US 5.2)."""

    id: uuid.UUID
    # completed | abandoned, or active | paused in a physiotherapist's queue
    # when a RED repetition flagged a session the patient is still in.
    status: str
    started_at: datetime
    ended_at: datetime | None
    exercise: ExerciseBrief
    sets: int
    reps: int
    duration_seconds: int
    totals: SessionTotals
    form_score: int | None
    scoring_version: str | None
    # Judged against the patient's own reference (reference_id) rather than
    # by the model that scores everyone else.
    judged_against_reference: bool = False
    reference_id: uuid.UUID | None = None
    # red | low_score; empty when the session was not flagged.
    flag_reasons: list[str]
    reviewed_at: datetime | None
    # 0 to 10, or None when the patient chose not to answer.
    pain_before: int | None = None
    pain_after: int | None = None
    has_notes: bool = False
    # Repetitions not judged because the camera was tracked too slowly.
    slow_tracking_repetitions: int = 0


class PainIn(BaseModel):
    """An optional pain rating around a session (US 5.3). Either part may be
    left out; nothing here is ever required to start or end a session."""

    model_config = MEASUREMENTS_ONLY

    # before | after
    moment: Literal["before", "after"]
    # 0 is no pain, 10 the worst imaginable. None clears an earlier answer.
    score: int | None = Field(default=None, ge=0, le=10)
    # Sent with the "after" rating; None leaves the note as it is.
    note: str | None = Field(default=None, max_length=500)


class ClinicianNoteIn(BaseModel):
    # Empty removes the note.
    note: str = Field(max_length=2000)


class RepetitionDetail(BaseModel):
    id: uuid.UUID
    set_number: int
    rep_number: int
    started_ms: int
    ended_ms: int
    tier: str
    feedback: list[FeedbackItem]
    unmeasured: list[str]
    # Its joint angles were kept, so it can be made part of the patient's
    # reference for this exercise.
    can_be_reference: bool = False
    # It is part of the patient's current reference for this exercise.
    in_reference: bool = False
    # How far it was from the reference it was judged against, in degrees.
    reference_distance: float | None = None
    # Whether the session's scorer judged it done correctly; None when none did.
    judged_correct: bool | None = None
    # What the session's classifier made of it, whatever scored the session:
    # beside a reference, a second opinion. None when no classifier judged it.
    classifier_probability: float | None = None
    classifier_correct: bool | None = None
    # What the checks that are not validated yet would have said. For
    # physiotherapists only: empty for the patient.
    review: list[ReviewItem] = []
    # A physiotherapist's own label of it. For physiotherapists only.
    label: RepetitionLabelOut | None = None


class PauseDetail(BaseModel):
    """A time the session was paused for a reason other than a RED repetition."""

    id: uuid.UUID
    # out_of_view
    reason: str
    started_at: datetime
    # How long the app had not seen the patient when it asked to pause.
    out_of_view_ms: int | None
    # Both None while the session is still paused. resumed: the patient came
    # back into position; session_ended: the session ended first.
    ended_at: datetime | None
    outcome: str | None


class SessionDetail(SessionBrief):
    """Everything about one finished session."""

    difficulty: str
    rest_seconds: int
    checks: list[SeverityCheck]
    scored_repetitions: int | None
    repetitions: list[RepetitionDetail]
    # Its pauses other than RED repetitions, in the order they happened.
    pauses: list[PauseDetail] = []
    # The exercise can be judged against a patient's own reference.
    reference_supported: bool = False
    # The production classifier when the session started, which judged every
    # repetition beside whatever scored the session.
    classifier_version: str | None = None
    # How quickly feedback appeared, when the app measured it.
    feedback_latency: FeedbackLatency | None = None
    patient_note: str | None = None
    clinician_note: str | None = None
    clinician_note_at: datetime | None = None


class FlaggedSession(BaseModel):
    """A session in a physiotherapist's flagged queue (US 5.2)."""

    session: SessionBrief
    patient: PersonRef
    flagged_at: datetime
    # The score threshold in force when it was flagged for a low score.
    flag_threshold: int | None
    reviewed_by: PersonRef | None


class SessionOut(BaseModel):
    id: uuid.UUID
    # active | paused | completed | abandoned
    status: str
    started_at: datetime
    ended_at: datetime | None
    exercise: ExerciseBrief
    # The prescription as it was when the session started.
    sets: int
    reps: int
    rest_seconds: int
    difficulty: str
    prescription_revision: int
    template_version: int
    required_landmarks: list[str]
    # The thresholds this session is judged against: its own copy, taken when
    # it started.
    checks: list[SeverityCheck]
    totals: SessionTotals
    pause: PauseOut | None
    # Set while a classifier is to score this session: send these with every
    # repetition. None when the rule scores it.
    series: SeriesSpec | None = None
    # Set once the session has ended.
    summary: SessionSummary | None = None
    # Repetitions not judged because the camera was tracked too slowly.
    slow_tracking_repetitions: int = 0


class ReferenceIn(BaseModel):
    """Two repetitions of one exercise the physiotherapist saw done correctly."""

    repetition_ids: list[uuid.UUID] = Field(min_length=2, max_length=2)

    @field_validator("repetition_ids")
    @classmethod
    def _different(cls, value: list[uuid.UUID]) -> list[uuid.UUID]:
        if len(set(value)) != len(value):
            raise ValueError("choose two different repetitions")
        return value


class ReferenceRepetition(BaseModel):
    id: uuid.UUID
    session_id: uuid.UUID
    session_started_at: datetime
    set_number: int
    rep_number: int


class ReferenceOut(BaseModel):
    """A patient's current reference for one exercise."""

    id: uuid.UUID
    exercise: ExerciseBrief
    repetitions: list[ReferenceRepetition]
    created_at: datetime
    created_by: PersonRef
    # How many sessions have been judged against it so far.
    sessions_judged: int
