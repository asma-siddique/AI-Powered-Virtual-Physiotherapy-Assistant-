"""US 3.3 and 3.4 - storing repetitions, severity tiers and the safety pause."""

import json
import uuid

import pytest
from sqlalchemy import select

from app import disclaimer, pose, severity
from app.models import AuditLog, ExerciseSession, ExerciseTemplate, SessionRepetition
from tests.conftest import _load_migration, bearer, sign_in
from tests.test_sessions import NOBODY, SESSIONS, Case

TRUNK = {
    "key": "trunk_lean",
    "label": "Trunk lean",
    "measure": "Sideways lean of the trunk away from vertical",
    "unit": "degrees",
    "info": 5,
    "amber": 10,
    "red": 20,
    "corrective_message": "Keep your body upright. Do not lean away as you lift your arm.",
}
# Never a safety matter, so it has no RED threshold.
ELBOW = {
    "key": "elbow_bend",
    "label": "Elbow straightness",
    "measure": "Elbow flexion during the lift",
    "unit": "degrees",
    "info": 10,
    "amber": 20,
    "red": None,
    "corrective_message": "Keep your elbow straight as you raise your arm.",
}
ARM_JOINTS = ["shoulder", "elbow", "hip"]


class Arm(Case):
    """A patient in the middle of an Arm Abduction session (3 sets of 12)."""

    def __init__(self, client, make) -> None:
        super().__init__(client, make)
        self.exercise = make.exercise("Arm Abduction", target_joints=ARM_JOINTS, checks=[TRUNK, ELBOW])
        self.plan = self.assign("Shoulder plan", self.exercise)
        self.session_id = self.begin()

    def begin(self) -> str:
        # Shows the camera exactly what the API asks for this exercise, as the
        # app does: what that is depends on the exercise (app.pose).
        requirements = self.requirements()
        assert requirements.status_code == 200, requirements.text
        landmarks = requirements.json()["required_landmarks"]
        response = self.start(
            {
                "brightness": 0.55,
                "held_ms": 1800,
                "visibility": dict.fromkeys(landmarks, 0.93),
                "shoulder_ratio": 0.7,
            }
        )
        assert response.status_code == 201, response.text
        return response.json()["id"]

    def rep(self, number: int = 1, *, set_number: int = 1, key: str | None = None, headers=None, **measures):
        """Sends one repetition. Measures not named are perfectly clean."""
        body = {
            "client_key": key or str(uuid.uuid4()),
            "set_number": set_number,
            "rep_number": number,
            "started_ms": number * 3000,
            "ended_ms": number * 3000 + 2400,
            "measures": {"trunk_lean": 1.0, "elbow_bend": 2.0, **measures},
        }
        return self.client.post(
            f"{SESSIONS}/{self.session_id}/repetitions", json=body, headers=headers or self.headers
        )

    def session(self) -> dict:
        response = self.client.get(f"{SESSIONS}/{self.session_id}", headers=self.headers)
        assert response.status_code == 200, response.text
        return response.json()

    def acknowledge(self, repetition_id: str | None = None):
        if repetition_id is None:  # the advisory, during set-up
            return super().acknowledge()
        return self.client.post(
            f"{SESSIONS}/{self.session_id}/acknowledge",
            json={"repetition_id": repetition_id},
            headers=self.headers,
        )


@pytest.fixture
def arm(client, make) -> Arm:
    return Arm(client, make)


def stored(db) -> list[SessionRepetition]:
    db.expire_all()
    return list(db.execute(select(SessionRepetition).order_by(SessionRepetition.created_at)).scalars())


def audited(db, action: str) -> list[AuditLog]:
    db.expire_all()
    return list(db.execute(select(AuditLog).where(AuditLog.action == action)).scalars())


# --- The tier rule itself -----------------------------------------------------


@pytest.mark.parametrize(
    ("value", "tier"),
    [
        (0, "ok"),
        (4.99, "ok"),
        (5, "info"),
        (9.99, "info"),
        (10, "amber"),
        (19.99, "amber"),
        (20, "red"),
        (75, "red"),
    ],
)
def test_a_threshold_is_reached_at_its_own_value(value, tier):
    assert severity.tier_of(value, TRUNK) == tier


def test_a_check_without_a_red_threshold_can_never_be_red():
    assert severity.tier_of(10_000, ELBOW) == "amber"


def test_the_repetition_takes_its_worst_check_and_lists_feedback_worst_first():
    tier, feedback, unmeasured = severity.classify({"trunk_lean": 6, "elbow_bend": 25}, [TRUNK, ELBOW])

    assert tier == "amber"
    assert [(item["check"], item["tier"]) for item in feedback] == [
        ("elbow_bend", "amber"),
        ("trunk_lean", "info"),
    ]
    assert feedback[0]["message"] == ELBOW["corrective_message"]
    assert unmeasured == []


def test_a_check_that_could_not_be_measured_is_reported_not_guessed():
    tier, feedback, unmeasured = severity.classify({"trunk_lean": None, "elbow_bend": 12}, [TRUNK, ELBOW])

    assert (tier, [item["check"] for item in feedback], unmeasured) == (
        "info",
        ["elbow_bend"],
        ["trunk_lean"],
    )


# --- Storing a repetition -----------------------------------------------------


def test_a_session_carries_its_own_thresholds_and_starts_with_nothing_counted(arm):
    session = arm.session()

    assert [check["key"] for check in session["checks"]] == ["trunk_lean", "elbow_bend"]
    assert session["checks"][0]["red"] == 20 and session["checks"][1]["red"] is None
    assert session["exercise"]["slug"] == "arm-abduction"
    assert session["totals"] == {"repetitions": 0, "ok": 0, "info": 0, "amber": 0, "red": 0}
    assert session["pause"] is None
    # The elbow check needs the wrists, so the camera check asked for them.
    assert "left_wrist" in session["required_landmarks"]


def test_a_clean_repetition_is_stored_with_no_feedback(arm, db):
    response = arm.rep(1)

    assert response.status_code == 201, response.text
    body = response.json()
    assert (body["set_number"], body["rep_number"], body["started_ms"], body["ended_ms"]) == (
        1,
        1,
        3000,
        5400,
    )
    assert (body["tier"], body["feedback"], body["unmeasured"]) == ("ok", [], [])
    assert (body["session_status"], body["pause"]) == ("active", None)
    [row] = stored(db)
    assert str(row.id) == body["id"] and row.measures == {"trunk_lean": 1.0, "elbow_bend": 2.0}
    assert arm.session()["totals"] == {"repetitions": 1, "ok": 1, "info": 0, "amber": 0, "red": 0}


def test_info_and_amber_are_stored_as_feedback_and_never_pause(arm, db):
    info = arm.rep(1, trunk_lean=6).json()
    amber = arm.rep(2, trunk_lean=12, elbow_bend=11).json()

    assert (info["tier"], info["session_status"], info["pause"]) == ("info", "active", None)
    assert info["feedback"] == [
        {
            "check": "trunk_lean",
            "label": "Trunk lean",
            "tier": "info",
            "value": 6,
            "unit": "degrees",
            "message": TRUNK["corrective_message"],
        }
    ]
    assert (amber["tier"], amber["session_status"]) == ("amber", "active")
    assert [(item["check"], item["tier"]) for item in amber["feedback"]] == [
        ("trunk_lean", "amber"),
        ("elbow_bend", "info"),
    ]
    # What the patient was shown is exactly what is stored behind it.
    assert [row.feedback for row in stored(db)] == [info["feedback"], amber["feedback"]]
    assert arm.rep(3).status_code == 201
    assert audited(db, "session.paused") == []


def test_the_app_cannot_send_a_verdict_of_its_own(arm, db):
    body = {
        "client_key": str(uuid.uuid4()),
        "set_number": 1,
        "rep_number": 1,
        "started_ms": 0,
        "ended_ms": 2000,
        "measures": {"trunk_lean": 30, "elbow_bend": 0},
        # Refused: the server decides, and a device sends measurements only.
        "tier": "ok",
        "session_status": "active",
    }
    response = arm.client.post(f"{SESSIONS}/{arm.session_id}/repetitions", json=body, headers=arm.headers)

    assert response.status_code == 422
    assert {"tier", "session_status"} <= {error["loc"][-1] for error in response.json()["detail"]}
    assert stored(db) == []

    # Without them, the same measurements get the server's own verdict.
    del body["tier"], body["session_status"]
    response = arm.client.post(f"{SESSIONS}/{arm.session_id}/repetitions", json=body, headers=arm.headers)
    assert response.status_code == 201
    assert (response.json()["tier"], response.json()["session_status"]) == ("red", "paused")


def test_a_check_that_was_not_in_view_is_stored_as_unmeasured(arm, db):
    body = arm.rep(1, trunk_lean=None, elbow_bend=25).json()

    assert (body["tier"], body["unmeasured"]) == ("amber", ["trunk_lean"])
    assert stored(db)[0].measures == {"trunk_lean": None, "elbow_bend": 25}


# --- The safety pause ---------------------------------------------------------


def test_a_red_repetition_pauses_the_session_in_the_same_step(arm, db):
    response = arm.rep(1, trunk_lean=24)

    assert response.status_code == 201
    body = response.json()
    assert (body["tier"], body["session_status"]) == ("red", "paused")
    assert body["pause"] == {
        "reason": "red",
        "repetition_id": body["id"],
        "check": "trunk_lean",
        "pause_id": None,
        "message": TRUNK["corrective_message"],
    }
    session = arm.session()
    assert (session["status"], session["pause"]) == ("paused", body["pause"])
    [entry] = audited(db, "session.paused")
    assert entry.detail == {
        "repetition_id": body["id"],
        "set_number": 1,
        "rep_number": 1,
        "check": "trunk_lean",
    }
    assert entry.actor_id == arm.patient.id


def test_nothing_is_counted_while_the_session_is_paused(arm, db):
    red = arm.rep(1, trunk_lean=24).json()

    refused = arm.rep(2)

    assert refused.status_code == 409
    detail = refused.json()["detail"]
    assert detail["code"] == "session_paused" and detail["pause"] == red["pause"]
    assert len(stored(db)) == 1


def test_acknowledging_the_message_lets_the_session_carry_on(arm, db, time):
    red = arm.rep(1, trunk_lean=24).json()
    time.advance(seconds=20)

    response = arm.acknowledge(red["id"])

    assert response.status_code == 200, response.text
    assert (response.json()["status"], response.json()["pause"]) == ("active", None)
    assert stored(db)[0].acknowledged_at is not None
    [entry] = audited(db, "session.pause_acknowledged")
    assert entry.detail == {"repetition_id": red["id"], "check": "trunk_lean"}
    assert arm.rep(2).status_code == 201
    assert arm.session()["totals"] == {"repetitions": 2, "ok": 1, "info": 0, "amber": 0, "red": 1}

    # Acknowledging again (a double tap, a retry) changes nothing and records nothing.
    again = arm.acknowledge(red["id"])
    assert again.status_code == 200 and again.json()["status"] == "active"
    assert len(audited(db, "session.pause_acknowledged")) == 1


def test_only_the_repetition_that_paused_the_session_can_be_acknowledged(arm, db):
    amber = arm.rep(1, trunk_lean=12).json()
    red = arm.rep(2, trunk_lean=24).json()

    for wrong in (amber["id"], NOBODY):
        response = arm.acknowledge(wrong)
        assert response.status_code == 409 and response.json()["detail"]["code"] == "wrong_repetition"
    assert arm.session()["status"] == "paused"
    assert arm.acknowledge(red["id"]).status_code == 200


def test_a_second_red_pauses_again_and_needs_its_own_acknowledgment(arm, db):
    first = arm.rep(1, trunk_lean=24).json()
    arm.acknowledge(first["id"])

    second = arm.rep(2, trunk_lean=31).json()

    assert second["pause"]["repetition_id"] == second["id"]
    assert arm.session()["pause"]["repetition_id"] == second["id"]
    # The first one, already acknowledged, is answered without resuming anything.
    assert arm.acknowledge(first["id"]).json()["status"] == "paused"
    assert arm.acknowledge(second["id"]).json()["status"] == "active"
    assert len(audited(db, "session.paused")) == 2


def test_a_patient_may_end_the_session_while_it_is_paused(arm, db):
    red = arm.rep(1, trunk_lean=24).json()

    ended = arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)

    assert ended.status_code == 200
    assert (ended.json()["status"], ended.json()["pause"]) == ("completed", None)
    assert ended.json()["totals"] == {"repetitions": 1, "ok": 0, "info": 0, "amber": 0, "red": 1}
    [entry] = audited(db, "session.ended")
    assert entry.detail["ended_while_paused"] is True and entry.detail["red"] == 1
    # There is nothing left to resume, and no more repetitions are taken.
    late = arm.acknowledge(red["id"])
    assert late.status_code == 409 and late.json()["detail"]["code"] == "session_not_paused"
    refused = arm.rep(2)
    assert refused.status_code == 409 and refused.json()["detail"]["code"] == "session_not_active"


def test_starting_again_closes_a_session_that_was_left_paused(arm, db):
    arm.rep(1, trunk_lean=24)

    second = arm.begin()

    db.expire_all()
    first = db.get(ExerciseSession, uuid.UUID(arm.session_id))
    assert (first.status, first.ended_at is not None) == ("abandoned", True)
    assert db.get(ExerciseSession, uuid.UUID(second)).status == "active"


# --- Retries and duplicates ---------------------------------------------------


def test_sending_the_same_repetition_again_stores_it_once(arm, db):
    key = str(uuid.uuid4())
    first = arm.rep(1, key=key, trunk_lean=12)

    again = arm.rep(1, key=key, trunk_lean=12)

    assert (first.status_code, again.status_code) == (201, 200)
    assert again.json() == first.json()
    assert len(stored(db)) == 1


def test_a_retried_red_repetition_gets_its_pause_back_not_a_refusal(arm, db):
    key = str(uuid.uuid4())
    first = arm.rep(1, key=key, trunk_lean=24)

    # The reply was lost; the app sends it again while the session is paused.
    again = arm.rep(1, key=key, trunk_lean=24)

    assert again.status_code == 200 and again.json() == first.json()
    assert again.json()["pause"]["repetition_id"] == first.json()["id"]
    assert len(stored(db)) == 1 and len(audited(db, "session.paused")) == 1


def test_a_key_cannot_be_reused_for_a_different_repetition(arm, db):
    key = str(uuid.uuid4())
    arm.rep(1, key=key)

    response = arm.rep(2, key=key)

    assert response.status_code == 409 and response.json()["detail"]["code"] == "client_key_reused"
    assert len(stored(db)) == 1


def test_the_same_place_in_a_set_cannot_be_counted_twice(arm, db):
    arm.rep(3)

    response = arm.rep(3)

    assert response.status_code == 409 and response.json()["detail"]["code"] == "repetition_exists"
    assert len(stored(db)) == 1
    # The same number in another set is a different repetition.
    assert arm.rep(3, set_number=2).status_code == 201


# --- What is refused ----------------------------------------------------------


def test_every_check_must_be_accounted_for(arm, db):
    body = {
        "client_key": str(uuid.uuid4()),
        "set_number": 1,
        "rep_number": 1,
        "started_ms": 0,
        "ended_ms": 2000,
        # The safety check is left out altogether.
        "measures": {"elbow_bend": 2},
    }
    response = arm.client.post(f"{SESSIONS}/{arm.session_id}/repetitions", json=body, headers=arm.headers)

    assert response.status_code == 422
    assert response.json()["detail"]["code"] == "measures_incomplete"
    assert response.json()["detail"]["missing"] == ["trunk_lean"]
    assert stored(db) == []


def test_a_measure_for_a_check_the_session_does_not_have_is_refused(arm, db):
    response = arm.rep(1, knee_valgus=3)

    assert response.status_code == 422 and response.json()["detail"]["code"] == "unknown_check"
    assert stored(db) == []


@pytest.mark.parametrize(
    "changes",
    [
        {"set_number": 0},
        {"rep_number": 0},
        {"rep_number": 201},
        {"started_ms": -1},
        {"started_ms": 5000, "ended_ms": 4000},
        {"measures": {"trunk_lean": 1e9, "elbow_bend": 0}},
        {"measures": {"trunk_lean": "a lot", "elbow_bend": 0}},
        {"client_key": "not-a-key"},
    ],
)
def test_a_repetition_that_makes_no_sense_is_refused(arm, db, changes):
    body = {
        "client_key": str(uuid.uuid4()),
        "set_number": 1,
        "rep_number": 1,
        "started_ms": 0,
        "ended_ms": 2000,
        "measures": {"trunk_lean": 1, "elbow_bend": 1},
        **changes,
    }
    response = arm.client.post(f"{SESSIONS}/{arm.session_id}/repetitions", json=body, headers=arm.headers)

    assert response.status_code == 422, response.text
    assert stored(db) == []


def test_a_set_beyond_the_prescription_is_refused(arm, db):
    response = arm.rep(1, set_number=4)

    assert response.status_code == 422 and response.json()["detail"]["code"] == "set_out_of_range"
    assert arm.rep(1, set_number=3).status_code == 201


def test_a_repetition_beyond_the_prescription_is_refused(arm, db):
    # The app moves to the next set after the prescribed repetitions, so only a
    # faulty client sends more. Refusing them also keeps a session within the
    # 500 KB of US 8.2 (see test_data_minimization.py).
    response = arm.rep(13)

    assert response.status_code == 422 and response.json()["detail"]["code"] == "rep_out_of_range"
    assert stored(db) == []
    assert arm.rep(12).status_code == 201


def test_another_patient_cannot_write_to_or_resume_the_session(arm, db, make):
    red = arm.rep(1, trunk_lean=24).json()
    stranger = bearer(sign_in(arm.client, make.patient_of(arm.physio)))
    arm.client.post(
        "/api/v1/patient/consent",
        json={"version": disclaimer.CURRENT_VERSION, "acknowledged": True},
        headers=stranger,
    )

    write = arm.rep(2, headers=stranger)
    resume = arm.client.post(
        f"{SESSIONS}/{arm.session_id}/acknowledge", json={"repetition_id": red["id"]}, headers=stranger
    )

    assert (write.status_code, resume.status_code) == (404, 404)
    assert len(stored(db)) == 1 and arm.session()["status"] == "paused"


def test_a_patient_who_has_not_accepted_the_advisory_cannot_store_repetitions(client, make, db):
    case = Case(client, make, consent=False)

    response = client.post(
        f"{SESSIONS}/{NOBODY}/repetitions",
        json={
            "client_key": str(uuid.uuid4()),
            "set_number": 1,
            "rep_number": 1,
            "started_ms": 0,
            "ended_ms": 1,
            "measures": {},
        },
        headers=case.headers,
    )

    assert response.status_code == 403 and response.json()["detail"]["code"] == "consent_required"


# --- Later edits never reach a session that has started ----------------------


def test_changing_the_thresholds_afterwards_does_not_change_this_session(arm, db):
    template = db.get(ExerciseTemplate, arm.exercise.id)
    template.checks = [{**TRUNK, "info": 1, "amber": 2, "red": 3}, ELBOW]
    template.version += 1
    db.commit()

    # 12 degrees is RED by the new thresholds but AMBER by the session's own.
    body = arm.rep(1, trunk_lean=12).json()

    assert (body["tier"], body["session_status"]) == ("amber", "active")
    assert arm.session()["checks"][0]["red"] == 20


# --- Review-only checks (migration 0022) ------------------------------------------


def _review_only(arm: Arm, db, check: dict) -> None:
    """Marks one of the exercise's checks as not validated yet, then starts again."""
    template = db.get(ExerciseTemplate, arm.exercise.id)
    template.checks = [
        {**c, "validated": False, "validation_note": None} if c["key"] == check["key"] else c
        for c in template.checks
    ]
    db.commit()
    arm.session_id = arm.begin()


def test_a_check_that_is_not_validated_never_speaks_to_the_patient_or_pauses(arm, db):
    _review_only(arm, db, TRUNK)

    response = arm.rep(trunk_lean=25.0, elbow_bend=12.0)

    assert response.status_code == 201, response.text
    body = response.json()
    # Only the validated check decides: elbow AMBER at 12 is INFO here (10..20).
    assert body["tier"] == "info"
    assert [item["check"] for item in body["feedback"]] == ["elbow_bend"]
    assert body["session_status"] == "active" and body["pause"] is None
    # What it would have said is kept for the physiotherapist.
    assert stored(db)[-1].review == [
        {"check": "trunk_lean", "label": "Trunk lean", "would_be": "red", "value": 25.0, "unit": "degrees"}
    ]


def test_what_review_only_checks_would_have_said_is_for_staff_only(arm, db):
    _review_only(arm, db, TRUNK)
    arm.rep(trunk_lean=12.0)
    arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)

    staff = arm.client.get(f"/api/v1/physio/sessions/{arm.session_id}", headers=arm.physio_headers).json()
    own = arm.session()

    assert staff["repetitions"][0]["review"] == [
        {"check": "trunk_lean", "label": "Trunk lean", "would_be": "amber", "value": 12.0, "unit": "degrees"}
    ]
    assert staff["checks"][0]["validated"] is False
    detail = arm.client.get(f"{SESSIONS}/{arm.session_id}/detail", headers=arm.headers)
    assert detail.status_code == 200, detail.text
    assert detail.json()["repetitions"][0]["review"] == []
    assert "would_be" not in json.dumps(own)


def test_the_migration_validates_only_checks_the_data_supports():
    module = _load_migration("0022_review_only_checks")
    learned_trunk = {**TRUNK, "info": 17.0, "amber": 19.0, "red": 21.0}

    assert module._marked("leg-abduction", learned_trunk)["validated"] is True
    assert "AUC 0.787" in module._marked("leg-abduction", learned_trunk)["validation_note"]
    # An admin's own numbers are not what the evidence is about.
    assert module._marked("leg-abduction", {**learned_trunk, "amber": 18.0})["validated"] is False
    # No signal in REHAB24-6 for any arm abduction check.
    assert (
        module._marked("arm-abduction", {**TRUNK, "info": 2.5, "amber": 4.0, "red": None})["validated"]
        is False
    )
    assert module._marked("wall-sit", TRUNK) == {**TRUNK, "validated": False, "validation_note": None}
    assert sum(len(v) for v in module.VALIDATED.values()) == 4
    # The team's advisory squat valgus (migration 0020) keeps its evidence.
    squat = {**TRUNK, "key": "knee_valgus", "info": 3.0, "amber": 5.0, "red": None}
    marked = module._marked("squats", squat)
    assert marked["validated"] is True and "Advisory only" in marked["validation_note"]
    assert module._marked("squats", {**squat, "red": 10.0})["validated"] is True
    # Every note fits where the API keeps it.
    for slug, checks in module.VALIDATED.items():
        for key, (levels, _, _) in checks.items():
            check = {**TRUNK, "key": key, "info": levels[0], "amber": levels[1], "red": levels[2]}
            assert len(module._marked(slug, check)["validation_note"]) <= 200
    assert len(marked["validation_note"]) <= 200


# --- Tracking too slow to trust (SCRUM-345) -------------------------------------


def tracked(arm: Arm, number: int, frame_rate: float | None, **measures):
    body = {
        "client_key": str(uuid.uuid4()),
        "set_number": 1,
        "rep_number": number,
        "started_ms": number * 3000,
        "ended_ms": number * 3000 + 2400,
        "measures": {"trunk_lean": 1.0, "elbow_bend": 2.0, **measures},
    }
    if frame_rate is not None:
        body["frame_rate"] = frame_rate
    return arm.client.post(f"{SESSIONS}/{arm.session_id}/repetitions", json=body, headers=arm.headers)


def test_a_repetition_tracked_too_slowly_is_not_judged_and_the_session_says_so(arm, db):
    # Even a RED-level reading: from 4 frames a second it cannot be trusted
    # either way, so it neither scores nor pauses.
    response = tracked(arm, 1, 4.0, trunk_lean=30.0)

    assert response.status_code == 422
    detail = response.json()["detail"]
    assert detail["code"] == "tracking_too_slow"
    assert (detail["frame_rate"], detail["min_frame_rate"]) == (4.0, pose.MIN_FRAME_RATE)
    assert "faster device" in detail["message"]
    assert stored(db) == []
    session = arm.session()
    assert (session["status"], session["slow_tracking_repetitions"]) == ("active", 1)

    # Tracked fast enough again, the same repetition number is judged as usual.
    again = tracked(arm, 1, 24.0)
    assert again.status_code == 201, again.text
    assert arm.session()["slow_tracking_repetitions"] == 1


@pytest.mark.parametrize("frame_rate", [pose.MIN_FRAME_RATE, 30.0, None])
def test_a_repetition_tracked_fast_enough_or_by_an_older_app_is_judged(arm, db, frame_rate):
    response = tracked(arm, 1, frame_rate)

    assert response.status_code == 201, response.text
    assert len(stored(db)) == 1
    assert arm.session()["slow_tracking_repetitions"] == 0


def test_the_mark_stays_with_the_session_in_its_history(arm, db):
    assert tracked(arm, 1, 3.0).status_code == 422
    assert tracked(arm, 1, 25.0).status_code == 201
    assert arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers).status_code == 200

    (brief,) = arm.client.get(SESSIONS, headers=arm.headers).json()
    assert brief["slow_tracking_repetitions"] == 1
    # The score covers only what was judged: the one repetition tracked well.
    assert (brief["totals"]["repetitions"], brief["form_score"]) == (1, 100)


def test_the_app_is_told_the_minimum_frame_rate(arm):
    item = arm.plan["items"][0]["id"]
    required = arm.client.get(f"/api/v1/patient/plan/items/{item}/precheck", headers=arm.headers).json()
    assert required["min_frame_rate"] == pose.MIN_FRAME_RATE


def test_the_minimum_frame_rate_keeps_peaks_within_the_cameras_own_noise():
    """The study behind MIN_FRAME_RATE (docs/slow-tracking.md): at the
    minimum, a peak is under-read by no more than the camera's own tracking
    noise (5 to 7 degrees, docs/camera-setup-study.md); at 4 frames a second,
    by over 10."""
    from app import camera_study

    at_minimum = camera_study.frame_rate_study(pose.MIN_FRAME_RATE)
    too_slow = camera_study.frame_rate_study(4)
    assert max(at_minimum) < 7.0
    assert max(too_slow) > 10.0
