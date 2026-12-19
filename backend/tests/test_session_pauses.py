"""Pausing a session for a reason other than a RED repetition: the patient
stayed out of the camera's view (migration 0027, session_pauses). And how
that pause ends: the patient is back, or the session ends."""

import uuid
from datetime import timedelta

import pytest
from pydantic import ValidationError
from sqlalchemy import select

from app import session_service
from app.models import ExerciseSession, SessionPause
from app.session_schemas import MAX_SESSION_MS, PauseIn
from tests.test_repetitions import Arm, audited, stored
from tests.test_session_review import PHYSIO_SESSIONS
from tests.test_sessions import SESSIONS, Case

AWAY = session_service.OUT_OF_VIEW_PAUSE_MS + 400


@pytest.fixture
def arm(client, make) -> Arm:
    """A patient in the middle of an Arm Abduction session (3 sets of 12)."""
    return Arm(client, make)


@pytest.fixture
def case(client, make) -> Case:
    return Case(client, make)


def out_of_view(arm: Arm, ms: int = AWAY, headers=None):
    return arm.client.post(
        f"{SESSIONS}/{arm.session_id}/pauses",
        json={"reason": "out_of_view", "out_of_view_ms": ms},
        headers=headers or arm.headers,
    )


def pauses(db) -> list[SessionPause]:
    db.expire_all()
    return list(db.execute(select(SessionPause).order_by(SessionPause.started_at)).scalars())


def back_in_view(arm: Arm, pause_id: str, headers=None):
    return arm.client.post(
        f"{SESSIONS}/{arm.session_id}/pauses/{pause_id}/resume", headers=headers or arm.headers
    )


def finish_set(arm: Arm, set_number: int) -> None:
    reps = arm.session()["reps"]
    for number in range(1, reps + 1):
        assert arm.rep(number, set_number=set_number).status_code == 201


# --- What the app is told, and what it may send -------------------------------


def test_the_app_is_told_how_long_a_patient_may_be_out_of_view(case):
    required = case.requirements().json()

    assert required["out_of_view_pause_ms"] == session_service.OUT_OF_VIEW_PAUSE_MS == 10_000


def test_a_pause_request_carries_its_reason_and_what_the_app_measured():
    sent = PauseIn.model_validate({"reason": "out_of_view", "out_of_view_ms": 10_400})

    assert (sent.reason, sent.out_of_view_ms) == ("out_of_view", 10_400)


@pytest.mark.parametrize(
    "body",
    [
        # A reason the server does not know yet.
        {"reason": "pain", "out_of_view_ms": 10_400},
        # Nothing measured.
        {"reason": "out_of_view"},
        # Impossible times.
        {"reason": "out_of_view", "out_of_view_ms": -1},
        {"reason": "out_of_view", "out_of_view_ms": MAX_SESSION_MS + 1},
        # Anything beyond the measurement, such as a picture, is refused, not dropped.
        {"reason": "out_of_view", "out_of_view_ms": 10_400, "frame": "data:image/png;base64,AAAA"},
    ],
)
def test_a_pause_request_is_refused_unless_it_is_only_a_valid_measurement(body):
    with pytest.raises(ValidationError):
        PauseIn.model_validate(body)


# --- Pausing ------------------------------------------------------------------


def test_out_of_view_long_enough_pauses_the_session_and_keeps_why(arm, db):
    arm.rep(1)

    response = out_of_view(arm)

    assert response.status_code == 200, response.text
    body = response.json()
    [kept] = pauses(db)
    assert body["status"] == "paused"
    assert body["pause"] == {
        "reason": "out_of_view",
        "repetition_id": None,
        "check": None,
        "pause_id": str(kept.id),
        "message": session_service.OUT_OF_VIEW_MESSAGE,
    }
    assert (kept.reason, kept.out_of_view_ms) == ("out_of_view", AWAY)
    # Still open: it ends when the patient is back or the session ends.
    assert (kept.ended_at, kept.outcome) == (None, None)
    # Read back later (a reload of the screen), the session is still waiting on it.
    assert arm.session()["pause"] == body["pause"]
    [entry] = audited(db, "session.paused")
    assert entry.actor_id == arm.patient.id
    assert entry.detail == {"reason": "out_of_view", "pause_id": str(kept.id), "out_of_view_ms": AWAY}


def test_the_server_decides_whether_the_pause_is_due(arm, db):
    response = out_of_view(arm, session_service.OUT_OF_VIEW_PAUSE_MS - 1)

    assert response.status_code == 409
    detail = response.json()["detail"]
    assert (detail["code"], detail["out_of_view_pause_ms"]) == ("pause_not_due", 10_000)
    assert arm.session()["status"] == "active"
    assert pauses(db) == []


def test_nothing_is_counted_while_the_patient_is_out_of_view(arm, db):
    paused = out_of_view(arm).json()

    refused = arm.rep(1)

    assert refused.status_code == 409
    detail = refused.json()["detail"]
    assert detail["code"] == "session_paused" and detail["pause"] == paused["pause"]
    assert stored(db) == []


def test_asking_again_while_paused_opens_no_second_pause(arm, db):
    first = out_of_view(arm).json()

    again = out_of_view(arm, AWAY + 2_000)

    assert again.status_code == 200
    assert again.json()["pause"] == first["pause"]
    assert len(pauses(db)) == 1
    assert len(audited(db, "session.paused")) == 1


def test_a_red_pause_already_in_place_stays_as_it_is(arm, db):
    red = arm.rep(1, trunk_lean=24).json()

    response = out_of_view(arm)

    assert response.status_code == 200
    assert response.json()["pause"] == red["pause"]
    assert response.json()["pause"]["reason"] == "red"
    assert pauses(db) == []


def test_resting_between_sets_does_not_pause_until_the_rest_is_over(arm, db, time):
    finish_set(arm, 1)
    rest = arm.session()["rest_seconds"]

    resting = out_of_view(arm)
    time.advance(seconds=rest + 1)
    after_rest = out_of_view(arm)

    assert resting.status_code == 409
    assert resting.json()["detail"]["code"] == "pause_not_due"
    assert "resting" in resting.json()["detail"]["message"]
    assert after_rest.status_code == 200 and after_rest.json()["status"] == "paused"
    assert len(pauses(db)) == 1


def test_after_the_last_set_stepping_away_never_pauses(arm, db, time):
    for set_number in range(1, arm.session()["sets"] + 1):
        finish_set(arm, set_number)
    # Past any rest, so it is the finished plan that keeps the session going.
    time.advance(seconds=arm.session()["rest_seconds"] + 1)

    response = out_of_view(arm)

    assert response.status_code == 409
    assert "Every set is done" in response.json()["detail"]["message"]
    assert pauses(db) == []


def test_an_ended_session_cannot_be_paused(arm, db):
    arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)

    response = out_of_view(arm)

    assert response.status_code == 409
    assert response.json()["detail"]["code"] == "session_not_active"
    assert pauses(db) == []


def test_nobody_else_can_pause_a_patients_session(client, make, arm, db):
    other = Case(client, make, exercise="Leg Lunge")

    by_another_patient = out_of_view(arm, headers=other.headers)
    by_their_physiotherapist = out_of_view(arm, headers=arm.physio_headers)

    assert by_another_patient.status_code == 404
    assert by_their_physiotherapist.status_code == 403
    assert arm.session()["status"] == "active"
    assert pauses(db) == []


# --- Back in view -------------------------------------------------------------


def test_back_in_view_the_session_carries_on_and_the_pause_is_kept(arm, db, time):
    paused = out_of_view(arm).json()
    time.advance(seconds=5)

    response = back_in_view(arm, paused["pause"]["pause_id"])

    assert response.status_code == 200, response.text
    assert (response.json()["status"], response.json()["pause"]) == ("active", None)
    [kept] = pauses(db)
    assert kept.outcome == "resumed"
    assert kept.ended_at - kept.started_at == timedelta(seconds=5)
    [entry] = audited(db, "session.resumed")
    assert entry.actor_id == arm.patient.id
    assert entry.detail == {"reason": "out_of_view", "pause_id": str(kept.id), "paused_ms": 5_000}
    # Repetitions count again.
    assert arm.rep(1).status_code == 201


def test_resuming_twice_changes_nothing(arm, db):
    pause_id = out_of_view(arm).json()["pause"]["pause_id"]
    first = back_in_view(arm, pause_id)

    again = back_in_view(arm, pause_id)

    assert again.status_code == 200 and again.json() == first.json()
    assert len(audited(db, "session.resumed")) == 1


def test_only_the_sessions_own_pause_can_be_resumed(arm, db):
    out_of_view(arm)

    response = back_in_view(arm, str(uuid.uuid4()))

    assert response.status_code == 409
    assert response.json()["detail"]["code"] == "wrong_pause"
    assert arm.session()["status"] == "paused"


def test_a_session_can_pause_again_after_resuming(arm, db):
    first = out_of_view(arm).json()["pause"]["pause_id"]
    back_in_view(arm, first)

    second = out_of_view(arm).json()["pause"]["pause_id"]

    assert second != first
    assert [p.outcome for p in pauses(db)] == ["resumed", None]


def test_nobody_else_can_resume_a_patients_session(client, make, arm, db):
    pause_id = out_of_view(arm).json()["pause"]["pause_id"]
    other = Case(client, make, exercise="Leg Lunge")

    by_another_patient = back_in_view(arm, pause_id, headers=other.headers)
    by_their_physiotherapist = back_in_view(arm, pause_id, headers=arm.physio_headers)

    assert by_another_patient.status_code == 404
    assert by_their_physiotherapist.status_code == 403
    assert arm.session()["status"] == "paused"


# --- The session ends while paused ----------------------------------------------


def test_ending_the_session_while_out_of_view_closes_the_pause(arm, db):
    pause_id = out_of_view(arm).json()["pause"]["pause_id"]

    ended = arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers).json()
    resumed_late = back_in_view(arm, pause_id)

    [kept] = pauses(db)
    session = db.get(ExerciseSession, uuid.UUID(arm.session_id))
    assert (kept.outcome, kept.ended_at) == ("session_ended", session.ended_at)
    # Coming back into view afterwards does not reopen the session.
    assert resumed_late.status_code == 200
    assert resumed_late.json()["status"] == ended["status"] == "completed"


def test_a_session_left_out_of_view_is_closed_with_its_pause_when_the_next_starts(arm, db):
    out_of_view(arm)

    arm.begin()

    [kept] = pauses(db)
    left = db.get(ExerciseSession, uuid.UUID(arm.session_id))
    assert left.status == "abandoned"
    assert (kept.outcome, kept.ended_at) == ("session_ended", left.ended_at)


def test_a_pause_left_open_on_an_ended_session_never_reopens_it(arm, db):
    # As on a database from before pauses were closed with their session.
    pause_id = out_of_view(arm).json()["pause"]["pause_id"]
    db.get(ExerciseSession, uuid.UUID(arm.session_id)).status = "completed"
    db.commit()

    response = back_in_view(arm, pause_id)

    assert response.status_code == 409
    assert response.json()["detail"]["code"] == "session_not_paused"
    assert arm.session()["status"] == "completed"


# --- In the review ------------------------------------------------------------------


def test_the_physiotherapist_sees_each_pause_and_how_it_ended(arm, db, time):
    first = out_of_view(arm).json()["pause"]["pause_id"]
    time.advance(seconds=5)
    back_in_view(arm, first)
    arm.rep(1)
    second = out_of_view(arm, AWAY + 3_000).json()["pause"]["pause_id"]
    time.advance(seconds=30)
    arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)

    review = arm.client.get(f"{PHYSIO_SESSIONS}/{arm.session_id}", headers=arm.physio_headers)

    assert review.status_code == 200, review.text
    first_kept, second_kept = pauses(db)
    assert review.json()["pauses"] == [
        {
            "id": first,
            "reason": "out_of_view",
            "started_at": first_kept.started_at.isoformat().replace("+00:00", "Z"),
            "out_of_view_ms": AWAY,
            "ended_at": first_kept.ended_at.isoformat().replace("+00:00", "Z"),
            "outcome": "resumed",
        },
        {
            "id": second,
            "reason": "out_of_view",
            "started_at": second_kept.started_at.isoformat().replace("+00:00", "Z"),
            "out_of_view_ms": AWAY + 3_000,
            "ended_at": second_kept.ended_at.isoformat().replace("+00:00", "Z"),
            "outcome": "session_ended",
        },
    ]


def test_the_patient_sees_their_own_pauses_too(arm):
    out_of_view(arm)
    arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)

    detail = arm.client.get(f"{SESSIONS}/{arm.session_id}/detail", headers=arm.headers).json()

    assert [(p["reason"], p["outcome"]) for p in detail["pauses"]] == [("out_of_view", "session_ended")]


def test_a_session_never_out_of_view_has_no_pauses_in_its_review(arm):
    arm.rep(1)
    arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)

    review = arm.client.get(f"{PHYSIO_SESSIONS}/{arm.session_id}", headers=arm.physio_headers)

    assert review.json()["pauses"] == []
