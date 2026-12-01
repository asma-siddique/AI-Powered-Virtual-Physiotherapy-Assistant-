"""Validating the app on its own patients (migration 0026): physiotherapists'
labels of repetitions they watched, the feedback times the app measured, and
the admin's export of both, without names."""

import json
import uuid

import pytest
from sqlalchemy import select

from app.models import ExerciseSession, RepetitionLabel, Role
from tests.conftest import bearer, sign_in
from tests.test_personal import end, frames, make_reference, send
from tests.test_repetitions import Arm, audited
from tests.test_sessions import SESSIONS

ADMIN = "/api/v1/admin/validation"


def label_url(repetition_id: str) -> str:
    return f"/api/v1/physio/repetitions/{repetition_id}/label"


def label(arm: Arm, repetition_id: str, headers=None, **body):
    sent = {"correct": False, "tier": "amber", "wrong_checks": ["trunk_lean"], **body}
    return arm.client.put(label_url(repetition_id), json=sent, headers=headers or arm.physio_headers)


def staff_detail(arm: Arm) -> dict:
    response = arm.client.get(f"/api/v1/physio/sessions/{arm.session_id}", headers=arm.physio_headers)
    assert response.status_code == 200, response.text
    return response.json()


@pytest.fixture
def arm(client, make) -> Arm:
    return Arm(client, make)


@pytest.fixture
def admin(client, make):
    return bearer(sign_in(client, make.account(Role.admin)))


# --- Labels ------------------------------------------------------------------------


def test_a_physiotherapist_labels_a_repetition_they_watched(arm, db):
    rep = send(arm, 1, None, trunk_lean=7.0)["id"]

    response = label(arm, rep, note="Leaned away from the raised arm.")

    assert response.status_code == 200, response.text
    body = response.json()
    assert (body["correct"], body["tier"], body["wrong_checks"]) == (False, "amber", ["trunk_lean"])
    assert body["labelled_by"]["full_name"] == "Sarah Malik"
    shown = staff_detail(arm)["repetitions"][0]
    assert shown["label"]["note"] == "Leaned away from the raised arm."
    # What the system said is untouched by it.
    assert shown["tier"] == "info"
    entry = audited(db, "repetition.labelled")[0]
    assert (entry.detail["system_tier"], entry.detail["replaced"]) == ("info", None)


def test_the_patient_never_sees_the_label(arm):
    rep = send(arm, 1, None)["id"]
    label(arm, rep)
    end(arm)

    own = arm.client.get(f"{SESSIONS}/{arm.session_id}/detail", headers=arm.headers).json()

    assert own["repetitions"][0]["label"] is None


def test_labelling_again_replaces_the_label_and_both_are_audited(arm, db):
    rep = send(arm, 1, None)["id"]
    label(arm, rep)

    again = label(arm, rep, correct=True, tier="ok", wrong_checks=[])

    assert again.status_code == 200, again.text
    assert db.execute(select(RepetitionLabel)).scalars().one().correct is True
    entries = audited(db, "repetition.labelled")
    assert len(entries) == 2
    assert entries[1].detail["replaced"]["correct"] is False


@pytest.mark.parametrize(
    ("body", "code"),
    [
        ({"wrong_checks": ["wing_flap"]}, "unknown_check"),
        ({"correct": True, "wrong_checks": ["trunk_lean"]}, "label_contradicts"),
    ],
)
def test_a_label_that_makes_no_sense_is_refused(arm, db, body, code):
    rep = send(arm, 1, None)["id"]

    response = label(arm, rep, **body)

    assert (response.status_code, response.json()["detail"]["code"]) == (422, code)
    assert db.execute(select(RepetitionLabel)).scalars().all() == []


def test_a_tier_that_does_not_exist_is_refused(arm):
    rep = send(arm, 1, None)["id"]
    assert label(arm, rep, tier="purple").status_code == 422


def test_only_the_patients_own_physiotherapist_can_label(arm, client, make):
    rep = send(arm, 1, None)["id"]
    colleague = bearer(sign_in(client, make.account(Role.physiotherapist)))

    assert label(arm, rep, headers=colleague).status_code == 404
    assert label(arm, rep, headers=arm.headers).status_code == 403
    assert label(arm, str(uuid.uuid4())).status_code == 404


def test_a_label_can_be_taken_back(arm, db):
    rep = send(arm, 1, None)["id"]
    label(arm, rep)

    removed = arm.client.delete(label_url(rep), headers=arm.physio_headers)

    assert removed.status_code == 204
    assert db.execute(select(RepetitionLabel)).scalars().all() == []
    assert arm.client.delete(label_url(rep), headers=arm.physio_headers).status_code == 404
    assert len(audited(db, "repetition.label_removed")) == 1


# --- Feedback times ----------------------------------------------------------------


def test_the_feedback_times_the_app_measured_are_kept_with_the_session(arm, db):
    send(arm, 1, None)

    ended = arm.client.post(
        f"{SESSIONS}/{arm.session_id}/end", json={"feedback_ms": [120, 180, 240, 410]}, headers=arm.headers
    )

    assert ended.status_code == 200, ended.text
    session = db.get(ExerciseSession, uuid.UUID(arm.session_id))
    db.refresh(session)
    assert session.feedback_ms == [120, 180, 240, 410]
    latency = staff_detail(arm)["feedback_latency"]
    assert (latency["count"], latency["median_ms"], latency["max_ms"]) == (4, 210, 410)
    assert (latency["within_target"], latency["target_ms"]) == (0.75, 300)


def test_an_impossible_feedback_time_is_refused(arm):
    send(arm, 1, None)

    response = arm.client.post(
        f"{SESSIONS}/{arm.session_id}/end", json={"feedback_ms": [-5]}, headers=arm.headers
    )

    assert response.status_code == 422


def test_an_app_that_sends_no_times_ends_the_session_as_before(arm):
    send(arm, 1, None)

    assert end(arm)["status"] == "completed"
    assert staff_detail(arm)["feedback_latency"] is None


# --- The admin's export ------------------------------------------------------------


def test_the_export_holds_each_label_beside_what_the_system_said_without_names(arm, admin, client, db):
    ids = [send(arm, n, frames(90.0))["id"] for n in (1, 2)]
    end(arm)
    assert make_reference(arm, ids).status_code == 201
    arm.session_id = arm.begin()
    judged = send(arm, 1, frames(120.0), trunk_lean=7.0)["id"]
    arm.client.post(f"{SESSIONS}/{arm.session_id}/end", json={"feedback_ms": [150, 250]}, headers=arm.headers)
    assert label(arm, judged).status_code == 200

    summary = client.get(ADMIN, headers=admin).json()
    response = client.get(f"{ADMIN}/export", headers=admin)

    assert (summary["labelled_repetitions"], summary["labelled_patients"], summary["timed_sessions"]) == (
        1,
        1,
        1,
    )
    assert summary["feedback"]["p95_ms"] == 245
    assert response.status_code == 200, response.text
    export = response.json()
    rep = export["repetitions"][0]
    assert (rep["exercise"], rep["system_tier"], rep["scoring_version"]) == (
        "arm-abduction",
        "info",
        "personal-2",
    )
    assert rep["label"]["wrong_checks"] == ["trunk_lean"]
    assert rep["reference_distance"] > 0
    # The reference came from an earlier session: what REHAB24-6 cannot test.
    assert arm.session_id not in rep["reference"]["from_sessions"]
    assert export["sessions"][0]["feedback_ms"] == [150, 250]
    text = json.dumps(export)
    assert arm.patient.email not in text and arm.patient.full_name not in text
    assert str(arm.patient.id) not in text
    assert len(rep["patient"]) == 16
    assert len(audited(db, "validation.exported")) == 1


def test_only_an_admin_exports(arm, client):
    assert client.get(f"{ADMIN}/export", headers=arm.physio_headers).status_code == 403
    assert client.get(ADMIN, headers=arm.headers).status_code == 403
