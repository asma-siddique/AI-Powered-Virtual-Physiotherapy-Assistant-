"""US 7.1 exercise templates, 7.2 active exercise control, 2.3 library selection."""

import uuid

import pytest
from sqlalchemy import select

from app import pose_features
from app.models import AuditLog, ExerciseTemplate, Role
from tests.conftest import (
    CHECK,
    SEEDED_CHECKS,
    SEEDED_EXERCISES,
    SEEDED_TEMPLATES,
    SEEDED_VIEWS,
    bearer,
    sign_in,
)
from tests.test_sessions import SESSIONS, Case, good_setup

ADMIN = "/api/v1/admin/exercises"
PICKER = "/api/v1/physio/exercises"


def template(**overrides) -> dict:
    return {
        "name": "Wall Sit",
        "domain": "Knee rehabilitation",
        "body_area": "knee",
        "primary_targets": "Quadriceps",
        "target_joints": ["Hip", " knee ", "ankle"],
        "movement_pattern": "Back against a wall, slide down until the knees are at a right angle and hold.",
        "instructions": "Lean against a wall and slide down until your knees are bent, then hold.",
        "checks": [CHECK],
        **overrides,
    }


@pytest.fixture
def admin(client, make):
    return bearer(sign_in(client, make.account(Role.admin)))


@pytest.fixture
def physio(client, make):
    return bearer(sign_in(client, make.account(Role.physiotherapist)))


def test_migrations_add_the_five_supported_exercises():
    assert SEEDED_EXERCISES == ["Arm Abduction", "Leg Abduction", "Leg Lunge", "Push-ups", "Squats"]


def test_squat_knee_valgus_warns_but_never_pauses(client, make, db):
    """Migration 0020: from the front, a squat turned a little reads as knee
    valgus that is not there (docs/camera-setup-study.md), so the check keeps
    its warnings but has no RED level."""
    squats = next(t for t in SEEDED_TEMPLATES if t["slug"] == "squats")
    valgus = next(c for c in squats["checks"] if c["key"] == "knee_valgus")
    assert (valgus["info"], valgus["amber"], valgus["red"]) == (3.0, 5.0, None)
    # A new version, so sessions judged before keep their own thresholds.
    assert squats["version"] >= 3

    # Far past the old RED level, a squat repetition is AMBER and goes on.
    db.add(ExerciseTemplate(**squats))
    db.commit()
    case = Case(client, make, exercise="Squats-placeholder")
    case.plan = case.assign("Real squats", db.get(ExerciseTemplate, squats["id"]))
    landmarks = dict.fromkeys(case.requirements().json()["required_landmarks"], 0.93)
    started = case.start(good_setup(visibility=landmarks))
    assert started.status_code == 201, started.text
    measures = {c["key"]: 0.0 for c in squats["checks"]} | {"knee_valgus": 25.0}
    rep = client.post(
        f"{SESSIONS}/{started.json()['id']}/repetitions",
        json={
            "client_key": str(uuid.uuid4()),
            "set_number": 1,
            "rep_number": 1,
            "started_ms": 1000,
            "ended_ms": 3000,
            "measures": measures,
        },
        headers=case.headers,
    )
    assert rep.status_code == 201, rep.text
    assert (rep.json()["tier"], rep.json()["pause"]) == ("amber", None)


def test_admin_creates_a_template_with_its_profile_and_thresholds(client, db, admin):
    response = client.post(ADMIN, json=template(), headers=admin)

    assert response.status_code == 201, response.text
    body = response.json()
    assert body["slug"] == "wall-sit" and body["version"] == 1
    assert body["target_joints"] == ["hip", "knee", "ankle"]
    assert body["checks"][0]["red"] == 15
    entry = db.execute(select(AuditLog).where(AuditLog.action == "exercise_template.created")).scalar_one()
    assert entry.target_id == body["id"]


def test_a_new_exercise_starts_switched_off_until_an_admin_turns_it_on(client, admin, physio):
    created = client.post(ADMIN, json=template(), headers=admin).json()

    assert created["is_active"] is False
    assert client.get(PICKER, headers=physio).json() == []

    client.post(f"{ADMIN}/{created['id']}/activate", headers=admin)
    assert [e["name"] for e in client.get(PICKER, headers=physio).json()] == ["Wall Sit"]


@pytest.mark.parametrize(
    "overrides",
    [
        {"checks": []},
        {"checks": [{**CHECK, "amber": 4}]},  # AMBER below INFO
        {"checks": [{**CHECK, "red": 10}]},  # RED not above AMBER
        {"checks": [CHECK, CHECK]},  # same key twice
        {"checks": [{**CHECK, "corrective_message": ""}]},
        {"target_joints": []},
        {"target_joints": ["  "]},
        {"movement_pattern": "short"},
        {"camera_view": "above"},
    ],
)
def test_incomplete_or_inconsistent_templates_are_rejected(client, db, admin, overrides):
    response = client.post(ADMIN, json=template(**overrides), headers=admin)

    assert response.status_code == 422
    assert db.execute(select(ExerciseTemplate)).first() is None


def test_a_check_may_leave_red_empty_so_it_never_pauses_a_session(client, admin):
    # Never a safety matter, and seen from either side of the camera.
    bend = {**CHECK, "key": "knee_bend", "label": "Leg straightness", "red": None}

    response = client.post(ADMIN, json=template(checks=[CHECK, bend]), headers=admin)

    assert response.status_code == 201
    assert [c["red"] for c in response.json()["checks"]] == [15, None]


def test_two_exercises_cannot_share_a_name(client, admin):
    assert client.post(ADMIN, json=template(), headers=admin).status_code == 201

    duplicate = client.post(ADMIN, json=template(name="wall  sit"), headers=admin)

    assert duplicate.status_code == 409
    assert duplicate.json()["detail"]["code"] == "exercise_exists"


def test_editing_thresholds_makes_a_new_version_and_records_the_old_values(client, db, make, admin):
    squats = make.exercise("Squats")
    stricter = {**CHECK, "amber": 8, "red": 12}

    response = client.patch(f"{ADMIN}/{squats.id}", json={"checks": [stricter]}, headers=admin)

    assert response.status_code == 200, response.text
    assert response.json()["version"] == 2
    assert response.json()["checks"][0]["red"] == 12
    assert response.json()["name"] == "Squats"  # fields that were not sent are untouched
    entry = db.execute(select(AuditLog).where(AuditLog.action == "exercise_template.updated")).scalar_one()
    assert entry.detail["version"] == 2
    assert entry.detail["changed"]["checks"]["from"][0]["red"] == 15
    assert entry.detail["changed"]["checks"]["to"][0]["red"] == 12


def test_an_exercise_faces_the_camera_unless_the_admin_says_side_on(client, db, make, admin):
    # A trunk lean is seen from either side, so the exercise can be turned.
    lean = {**CHECK, "key": "trunk_lean", "label": "Back posture"}
    created = client.post(ADMIN, json=template(checks=[lean]), headers=admin).json()
    assert created["camera_view"] == "front"

    response = client.patch(f"{ADMIN}/{created['id']}", json={"camera_view": "side"}, headers=admin)

    assert response.status_code == 200, response.text
    assert (response.json()["camera_view"], response.json()["version"]) == ("side", 2)
    entry = db.execute(select(AuditLog).where(AuditLog.action == "exercise_template.updated")).scalar_one()
    assert entry.detail["changed"]["camera_view"] == {"from": "front", "to": "side"}


def test_saving_without_changes_does_not_create_a_version(client, db, make, admin):
    squats = make.exercise("Squats")

    response = client.patch(f"{ADMIN}/{squats.id}", json={"name": "Squats"}, headers=admin)

    assert response.json()["version"] == 1
    assert db.execute(select(AuditLog).where(AuditLog.action == "exercise_template.updated")).first() is None


def test_an_edit_with_bad_thresholds_changes_nothing(client, db, make, admin):
    squats = make.exercise("Squats")

    response = client.patch(f"{ADMIN}/{squats.id}", json={"checks": [{**CHECK, "info": 20}]}, headers=admin)

    assert response.status_code == 422
    db.expire_all()
    assert db.get(ExerciseTemplate, squats.id).version == 1


def test_picker_lists_only_active_exercises_with_what_a_physiotherapist_needs(client, make, physio):
    make.exercise("Squats")
    make.exercise("Leg Lunge", primary_targets="Quadriceps, hip stabilisers")
    make.exercise("Wall Sit", active=False)

    listed = client.get(PICKER, headers=physio).json()

    assert [e["name"] for e in listed] == ["Leg Lunge", "Squats"]
    assert listed[0]["primary_targets"] == "Quadriceps, hip stabilisers"
    assert listed[0]["target_joints"] == ["hip", "knee", "ankle"]
    assert "checks" not in listed[0]  # thresholds are for admins


def test_deactivating_removes_an_exercise_from_the_picker_at_once(client, db, make, admin, physio):
    squats = make.exercise("Squats")

    response = client.post(f"{ADMIN}/{squats.id}/deactivate", headers=admin)

    assert response.status_code == 200 and response.json()["is_active"] is False
    assert client.get(PICKER, headers=physio).json() == []
    # Still in the library for admins, and nothing was deleted.
    assert [e["name"] for e in client.get(ADMIN, headers=admin).json()] == ["Squats"]
    assert db.execute(select(AuditLog).where(AuditLog.action == "exercise_template.deactivated")).scalar_one()

    client.post(f"{ADMIN}/{squats.id}/activate", headers=admin)
    assert [e["name"] for e in client.get(PICKER, headers=physio).json()] == ["Squats"]


def test_repeating_a_deactivation_is_harmless_and_logged_once(client, db, make, admin):
    squats = make.exercise("Squats")

    client.post(f"{ADMIN}/{squats.id}/deactivate", headers=admin)
    again = client.post(f"{ADMIN}/{squats.id}/deactivate", headers=admin)

    assert again.status_code == 200
    logged = db.execute(select(AuditLog).where(AuditLog.action == "exercise_template.deactivated")).all()
    assert len(logged) == 1


def test_unknown_exercise_is_not_found(client, admin):
    missing = "00000000-0000-0000-0000-000000000000"

    assert client.patch(f"{ADMIN}/{missing}", json={"name": "Anything"}, headers=admin).status_code == 404
    assert client.post(f"{ADMIN}/{missing}/deactivate", headers=admin).status_code == 404


# --- Review-only checks (migration 0022) ------------------------------------------


def test_a_check_an_admin_adds_is_review_only_until_validated(client, admin):
    created = client.post(ADMIN, json=template(), headers=admin).json()

    assert created["checks"][0]["validated"] is False
    assert created["checks"][0]["validation_note"] is None


def test_a_check_is_only_validated_with_a_note_saying_what_validated_it(client, admin):
    refused = client.post(ADMIN, json=template(checks=[{**CHECK, "validated": True}]), headers=admin)
    blank = client.post(
        ADMIN, json=template(checks=[{**CHECK, "validated": True, "validation_note": "   "}]), headers=admin
    )
    note = "Reviewed by Dr. Sarah Malik on 2 Dec 2026 against her own clinical cases."
    accepted = client.post(
        ADMIN, json=template(checks=[{**CHECK, "validated": True, "validation_note": note}]), headers=admin
    )

    assert refused.status_code == blank.status_code == 422
    assert accepted.status_code == 201, accepted.text
    assert accepted.json()["checks"][0]["validated"] is True
    assert accepted.json()["checks"][0]["validation_note"] == note


def test_validating_a_check_makes_a_new_version_and_is_audited(client, db, admin):
    created = client.post(ADMIN, json=template(), headers=admin).json()
    note = "Reviewed by Dr. Sarah Malik on 2 Dec 2026."

    changed = client.patch(
        f"{ADMIN}/{created['id']}",
        json={"checks": [{**CHECK, "validated": True, "validation_note": note}]},
        headers=admin,
    )

    assert changed.status_code == 200, changed.text
    assert changed.json()["version"] == 2
    entry = (
        db.execute(select(AuditLog).where(AuditLog.action == "exercise_template.updated")).scalars().all()[-1]
    )
    assert "checks" in entry.detail["changed"]


# --- Checks the camera can see (migration 0025) -----------------------------------


def test_a_check_the_camera_cannot_see_from_its_side_is_refused(client, admin):
    # Knee valgus is a sideways movement of the knee: only seen from the front.
    response = client.post(ADMIN, json=template(camera_view="side"), headers=admin)

    assert response.status_code == 422
    assert "only be measured with the patient filmed from the front" in response.text


def test_turning_an_exercise_to_a_side_its_checks_cannot_be_seen_from_is_refused(client, admin):
    created = client.post(ADMIN, json=template(), headers=admin).json()

    response = client.patch(f"{ADMIN}/{created['id']}", json={"camera_view": "side"}, headers=admin)

    assert (response.status_code, response.json()["detail"]["code"]) == (422, "check_not_in_view")


def test_the_migration_removes_only_checks_their_camera_cannot_see():
    from tests.conftest import _load_migration  # noqa: PLC0415

    module = _load_migration("0025_checks_seen_from_their_view")
    lunge_valgus, squat_back, squat_depth = (
        module.REMOVED["leg-lunge"][0],
        *module.REMOVED["squats"],
    )

    assert not module.seen(lunge_valgus, "side")
    assert not module.seen(squat_back, "front") and not module.seen(squat_depth, "front")
    # What each one claims can be seen from the other side.
    assert module.seen(lunge_valgus, "front") and module.seen(squat_depth, "side")
    assert module.seen({**squat_back, "measure": "Forward lean of the trunk"}, "side")
    assert module.seen({"key": "trunk_lean", "measure": "Sideways lean of the trunk"}, "front")
    assert module.seen({"key": "knee_valgus", "measure": "Inward deviation"}, "front")
    assert module.CHECK_VIEW == pose_features.CHECK_VIEW


def test_the_shipped_exercises_keep_only_checks_their_camera_can_see():
    for slug, (view, _) in SEEDED_VIEWS.items():
        for key in SEEDED_CHECKS[slug]:
            assert pose_features.measurable_from(key, view), (slug, key)
    assert SEEDED_CHECKS["leg-lunge"] == ["knee_forward", "trunk_lean"]
    assert SEEDED_CHECKS["squats"] == ["knee_valgus"]
