"""US 3.1 - Camera pre-check and session initialization."""

import uuid

import pytest
from sqlalchemy import select

from app import disclaimer, pose
from app.models import AuditLog, ExerciseSession, Role
from tests.conftest import CHECK, bearer, sign_in

NOBODY = "00000000-0000-0000-0000-000000000000"
SESSIONS = "/api/v1/patient/sessions"
# What Squats needs: the hip, knee and ankle of its counted knee angle (and of
# its knee alignment check). Not the shoulders (app.pose.required_landmarks).
LEGS = [
    "left_hip",
    "right_hip",
    "left_knee",
    "right_knee",
    "left_ankle",
    "right_ankle",
]


def good_setup(**changes) -> dict:
    """A camera check that passes for a hip, knee and ankle exercise."""
    evidence = {
        "brightness": 0.55,
        "held_ms": 1800,
        "visibility": dict.fromkeys(LEGS, 0.93),
        # Facing the camera: shoulders wide against the trunk.
        "shoulder_ratio": 0.7,
    }
    evidence.update(changes)
    return evidence


class Case:
    """A patient who has acknowledged the advisory and has Squats in their plan."""

    def __init__(self, client, make, *, consent: bool = True, exercise: str = "Squats") -> None:
        self.client = client
        self.make = make
        self.physio = make.account(Role.physiotherapist, full_name="Sarah Malik")
        self.physio_headers = bearer(sign_in(client, self.physio))
        self.patient = make.patient_of(self.physio)
        self.headers = bearer(sign_in(client, self.patient))
        self.squats = make.exercise(exercise)  # hip, knee, ankle
        self.plan = self.assign("Week 1")
        if consent:
            self.acknowledge()

    def acknowledge(self) -> None:
        response = self.client.post(
            "/api/v1/patient/consent",
            json={"version": disclaimer.CURRENT_VERSION, "acknowledged": True},
            headers=self.headers,
        )
        assert response.status_code == 201, response.text

    def assign(self, name: str, exercise=None) -> dict:
        response = self.client.post(
            f"/api/v1/physio/patients/{self.patient.id}/plans",
            json={
                "name": name,
                "items": [{"exercise_id": str((exercise or self.squats).id), "sets": 3, "reps": 12}],
            },
            headers=self.physio_headers,
        )
        assert response.status_code == 201, response.text
        return response.json()

    @property
    def item_id(self) -> str:
        return self.plan["items"][0]["id"]

    def requirements(self, item: str | None = None, headers: dict | None = None):
        return self.client.get(
            f"/api/v1/patient/plan/items/{item or self.item_id}/precheck", headers=headers or self.headers
        )

    def start(self, evidence: dict | None = None, item: str | None = None, headers: dict | None = None):
        return self.client.post(
            SESSIONS,
            json={"plan_exercise_id": item or self.item_id, "precheck": evidence or good_setup()},
            headers=headers or self.headers,
        )


@pytest.fixture
def case(client, make) -> Case:
    return Case(client, make)


def sessions(db) -> list[ExerciseSession]:
    db.expire_all()
    return list(db.execute(select(ExerciseSession).order_by(ExerciseSession.started_at)).scalars())


# --- What the camera has to show ---------------------------------------------


def test_requirements_follow_the_exercises_own_target_joints(client, make, case):
    legs = case.requirements().json()

    assert legs["exercise"]["name"] == "Squats"
    assert legs["required_landmarks"] == LEGS
    assert (legs["sets"], legs["reps"], legs["difficulty"]) == (3, 12, "medium")
    assert legs["min_visibility"] == pose.MIN_VISIBILITY
    assert legs["min_brightness"] == pose.MIN_BRIGHTNESS
    assert legs["hold_ms"] == pose.HOLD_MS

    # An arm exercise asks for arms, not legs: nothing generic about the set.
    arms = make.exercise(
        "Arm Raise", target_joints=["shoulder", "elbow", "wrist"], checks=[{**CHECK, "key": "elbow_bend"}]
    )
    case.plan = case.assign("Week 2", arms)
    # (An exercise the app cannot count needs its own target joints and its
    # checks: no trunk added on top.)
    assert case.requirements().json()["required_landmarks"] == [
        "left_shoulder",
        "right_shoulder",
        "left_elbow",
        "right_elbow",
        "left_wrist",
        "right_wrist",
    ]


def test_every_tracked_landmark_has_a_place_in_the_pose_models_33():
    assert len(pose.LANDMARKS) == 33 and len(set(pose.LANDMARKS)) == 33
    for names in pose.JOINT_LANDMARKS.values():
        assert set(names) <= set(pose.LANDMARKS)
    # A joint name from an older template adds nothing, but the trunk stays.
    assert pose.required_landmarks(["spine"]) == ["left_shoulder", "right_shoulder", "left_hip", "right_hip"]


def test_a_check_asks_for_the_landmarks_it_cannot_be_measured_without():
    # Arm Abduction names shoulder, elbow and hip, but its elbow check needs the
    # wrists as well: without them it could never give feedback.
    assert pose.required_landmarks(["shoulder", "elbow", "hip"], ["trunk_lean", "elbow_bend"]) == [
        "left_shoulder",
        "right_shoulder",
        "left_elbow",
        "right_elbow",
        "left_wrist",
        "right_wrist",
        "left_hip",
        "right_hip",
    ]
    # A leg check on an arm exercise brings the legs into the camera check.
    assert "left_knee" in pose.required_landmarks(["shoulder"], ["knee_valgus"])
    # A check this version cannot measure adds nothing.
    assert pose.required_landmarks(["hip"], ["something_new"]) == pose.required_landmarks(["hip"])


def test_admin_can_only_name_joints_the_camera_check_understands(client, make):
    headers = bearer(sign_in(client, make.account(Role.admin)))
    exercise = make.exercise("Squats")

    response = client.patch(
        f"/api/v1/admin/exercises/{exercise.id}",
        json={"target_joints": ["Knee", "spine"]},
        headers=headers,
    )
    accepted = client.patch(
        f"/api/v1/admin/exercises/{exercise.id}",
        json={"target_joints": [" Knee ", "ankle", "knee"]},
        headers=headers,
    )

    assert response.status_code == 422
    assert "shoulder, elbow, wrist, hip, knee, ankle" in response.text
    assert accepted.status_code == 200 and accepted.json()["target_joints"] == ["knee", "ankle"]


# --- Starting a session -------------------------------------------------------


def test_a_session_starts_once_the_camera_check_passes(client, db, case):
    response = case.start()

    assert response.status_code == 201, response.text
    body = response.json()
    assert body["status"] == "active" and body["ended_at"] is None
    assert body["exercise"]["name"] == "Squats"
    assert (body["sets"], body["reps"], body["rest_seconds"], body["difficulty"]) == (3, 12, 60, "medium")
    assert (body["prescription_revision"], body["template_version"]) == (1, 1)
    assert body["required_landmarks"] == LEGS
    stored = sessions(db)[0]
    assert stored.patient_id == case.patient.id and str(stored.plan_exercise_id) == case.item_id
    # The evidence and the thresholds it was judged against are kept with it.
    assert stored.precheck["brightness"] == 0.55 and stored.precheck["held_ms"] == 1800
    assert stored.precheck["visibility"] == dict.fromkeys(LEGS, 0.93)
    assert stored.precheck["min_visibility"] == pose.MIN_VISIBILITY
    entry = db.execute(select(AuditLog).where(AuditLog.action == "session.started")).scalar_one()
    assert entry.actor_id == case.patient.id and entry.target_id == body["id"]
    assert client.get(f"{SESSIONS}/{body['id']}", headers=case.headers).json() == body


@pytest.mark.parametrize(
    ("changes", "problems"),
    [
        ({"brightness": 0.1}, ["lighting"]),
        ({"held_ms": 400}, ["steady"]),
        (
            {"visibility": dict.fromkeys(LEGS, 0.93) | {"left_ankle": 0.2, "right_ankle": 0.59}},
            ["landmark:left_ankle", "landmark:right_ankle"],
        ),
        (
            {"visibility": {name: 0.93 for name in LEGS if "knee" not in name}},
            ["landmark:left_knee", "landmark:right_knee"],
        ),
        ({"visibility": {}}, [f"landmark:{name}" for name in LEGS]),
        (
            {"brightness": 0.0, "held_ms": 0, "visibility": dict.fromkeys(LEGS, 0.93) | {"left_hip": 0.0}},
            ["lighting", "landmark:left_hip", "steady"],
        ),
    ],
)
def test_no_session_exists_until_the_check_really_passes(client, db, case, changes, problems):
    response = case.start(good_setup(**changes))

    assert response.status_code == 422
    assert response.json()["detail"]["code"] == "precheck_failed"
    assert response.json()["detail"]["problems"] == problems
    # Nothing was created, so nothing can be scored from this setup.
    assert sessions(db) == []
    assert db.execute(select(AuditLog).where(AuditLog.action == "session.started")).first() is None


def test_a_client_cannot_simply_declare_the_check_passed(client, db, case):
    response = client.post(
        SESSIONS,
        json={"plan_exercise_id": case.item_id, "precheck": {"passed": True}},
        headers=case.headers,
    )
    declared = case.start(good_setup(visibility={}) | {"passed": True})

    assert response.status_code == 422 and declared.status_code == 422
    assert sessions(db) == []


@pytest.mark.parametrize(
    "evidence",
    [
        good_setup(brightness=1.4),
        good_setup(brightness=-0.1),
        good_setup(held_ms=-5),
        good_setup(visibility={"left_knee": 3}),
        good_setup(visibility={"tail": 0.9}),
        {"brightness": 0.5},
    ],
)
def test_impossible_measurements_are_refused(client, db, case, evidence):
    assert case.start(evidence).status_code == 422
    assert sessions(db) == []


def test_only_landmarks_the_exercise_needs_are_judged(client, case):
    # Arms out of view do not matter for a leg exercise.
    extra = dict.fromkeys(LEGS, 0.9) | {"left_wrist": 0.0, "right_elbow": 0.05, "nose": 0.1}

    assert case.start(good_setup(visibility=extra)).status_code == 201


def test_the_advisory_must_be_acknowledged_first(client, make, db):
    case = Case(client, make, consent=False)

    for response in (case.requirements(), case.start()):
        assert response.status_code == 403
        assert response.json()["detail"]["code"] == "consent_required"
    assert sessions(db) == []
    case.acknowledge()
    assert case.start().status_code == 201


def test_a_session_is_only_for_an_exercise_in_the_patients_own_current_plan(client, make, db, case):
    other = Case(client, make, exercise="Leg Lunge")
    week_one_item = case.item_id
    case.plan = case.assign("Week 2")  # archives Week 1

    someone_elses = case.start(item=other.item_id)
    archived = case.start(item=week_one_item)
    unknown = case.start(item=NOBODY)

    for response in (someone_elses, archived, unknown):
        assert response.status_code == 404
    assert someone_elses.json() == unknown.json()
    assert case.requirements(item=other.item_id).status_code == 404
    assert sessions(db) == []


def test_an_exercise_that_was_switched_off_cannot_be_started(client, make, db, case):
    admin = bearer(sign_in(client, make.account(Role.admin)))
    client.post(f"/api/v1/admin/exercises/{case.squats.id}/deactivate", headers=admin)

    for response in (case.requirements(), case.start()):
        assert response.status_code == 409
        assert response.json()["detail"]["code"] == "exercise_unavailable"
    assert sessions(db) == []


def test_starting_again_closes_a_session_that_was_left_open(client, db, case):
    first = case.start().json()
    second = case.start().json()

    stored = {str(s.id): s for s in sessions(db)}
    assert stored[first["id"]].status == "abandoned" and stored[first["id"]].ended_at is not None
    assert stored[second["id"]].status == "active"
    assert client.get(f"{SESSIONS}/{first['id']}", headers=case.headers).json()["status"] == "abandoned"


# --- The session keeps what it was started with ------------------------------


def test_editing_the_prescription_does_not_change_a_session_already_started(client, db, case):
    session = case.start().json()

    edited = client.patch(
        f"/api/v1/physio/patients/{case.patient.id}/plans/{case.plan['id']}/items/{case.item_id}",
        json={"sets": 5, "reps": 8, "difficulty": "hard"},
        headers=case.physio_headers,
    )

    assert edited.status_code == 200
    kept = client.get(f"{SESSIONS}/{session['id']}", headers=case.headers).json()
    assert (kept["sets"], kept["reps"], kept["difficulty"], kept["prescription_revision"]) == (
        3,
        12,
        "medium",
        1,
    )
    # A session started after the edit gets the new prescription.
    client.post(f"{SESSIONS}/{session['id']}/end", headers=case.headers)
    later = case.start().json()
    assert (later["sets"], later["reps"], later["difficulty"], later["prescription_revision"]) == (
        5,
        8,
        "hard",
        2,
    )


def test_editing_thresholds_does_not_change_a_session_already_started(client, make, db, case):
    session = case.start().json()
    admin = bearer(sign_in(client, make.account(Role.admin)))
    stricter = [dict(check, amber=7, red=9) for check in sessions(db)[0].checks]

    updated = client.patch(
        f"/api/v1/admin/exercises/{case.squats.id}", json={"checks": stricter}, headers=admin
    )

    assert updated.status_code == 200 and updated.json()["version"] == 2
    stored = next(s for s in sessions(db) if str(s.id) == session["id"])
    assert stored.template_version == 1
    assert [(c["amber"], c["red"]) for c in stored.checks] == [(10, 15)]


# --- Ending a session ---------------------------------------------------------


def test_ending_a_session_records_when_it_finished(client, db, case, time):
    session = case.start().json()
    time.advance(minutes=4)

    response = client.post(f"{SESSIONS}/{session['id']}/end", headers=case.headers)

    assert response.status_code == 200
    assert response.json()["status"] == "completed" and response.json()["ended_at"] is not None
    entry = db.execute(select(AuditLog).where(AuditLog.action == "session.ended")).scalar_one()
    assert entry.detail == {
        "seconds": 240,
        "ended_while_paused": False,
        "repetitions": 0,
        "ok": 0,
        "info": 0,
        "amber": 0,
        "red": 0,
        # Nothing was performed, so there is no score; it is not 0.
        "form_score": None,
        "scoring_version": "rules-1",
        "flag_reasons": [],
    }
    # Ending it again (a double tap, a retry) changes nothing and records nothing.
    again = client.post(f"{SESSIONS}/{session['id']}/end", headers=case.headers)
    assert again.json() == response.json()
    assert len(db.execute(select(AuditLog).where(AuditLog.action == "session.ended")).all()) == 1


def test_a_patient_cannot_read_or_end_someone_elses_session(client, make, case):
    other = Case(client, make, exercise="Leg Lunge")
    theirs = other.start().json()

    read = client.get(f"{SESSIONS}/{theirs['id']}", headers=case.headers)
    ended = client.post(f"{SESSIONS}/{theirs['id']}/end", headers=case.headers)
    missing = client.get(f"{SESSIONS}/{uuid.uuid4()}", headers=case.headers)

    assert read.status_code == ended.status_code == 404
    assert read.json() == missing.json()
    assert client.get(f"{SESSIONS}/{theirs['id']}", headers=other.headers).json()["status"] == "active"


@pytest.mark.parametrize("role", [Role.physiotherapist, Role.admin])
def test_only_patients_start_sessions(client, make, case, role):
    headers = bearer(sign_in(client, make.account(role)))

    assert case.start(headers=headers).status_code == 403
    assert case.requirements(headers=headers).status_code == 403


# --- Which way the patient faces (camera view) ----------------------------------


@pytest.mark.parametrize(
    ("ratio", "problems"),
    [
        (0.7, []),
        (pose.FRONT_MIN_RATIO, []),
        (0.5, ["facing"]),  # turned partly away
        (0.05, ["facing"]),  # side-on to the camera
        # Not measurable (shoulders or hips out of shot): not held against the
        # patient; what is out of view is reported by the landmark check.
        (None, []),
    ],
)
def test_an_exercise_done_facing_the_camera_is_refused_side_on(client, db, case, ratio, problems):
    response = case.start(good_setup(shoulder_ratio=ratio))

    if problems:
        assert response.status_code == 422
        assert response.json()["detail"]["problems"] == problems
        assert sessions(db) == []
    else:
        assert response.status_code == 201, response.text


# --- How big and how central the body is (SCRUM-310) ----------------------------


@pytest.mark.parametrize(
    ("trunk", "problems"),
    [
        (0.23, []),  # about 3 m from a laptop camera
        (pose.MIN_TRUNK_SIZE, []),
        (0.14, ["too_far"]),  # about 5 m: angles too noisy to trust
        (None, []),  # an app that does not send it is not refused for that
    ],
)
def test_a_patient_too_far_from_the_camera_is_asked_to_come_closer(db, case, trunk, problems):
    response = case.start(good_setup(trunk_size=trunk))

    if problems:
        assert response.status_code == 422
        assert response.json()["detail"]["problems"] == problems
        assert sessions(db) == []
    else:
        assert response.status_code == 201, response.text


@pytest.mark.parametrize(("exercise", "offset"), [("Squats", 0.10), ("Arm Abduction", 0.30)])
def test_standing_off_the_middle_is_recorded_but_never_refused(client, make, db, exercise, offset):
    """Team decision, 3 Dec 2026: off-centre no longer holds a session back
    (app.pose), it is only recorded."""
    case = Case(client, make, exercise=exercise)
    required = case.requirements().json()
    landmarks = dict.fromkeys(required["required_landmarks"], 0.93)

    response = case.start(good_setup(visibility=landmarks, centre_offset=offset))

    assert response.status_code == 201, response.text
    [session] = sessions(db)
    assert session.precheck["centre_offset"] == offset


def test_the_unreliable_setups_of_the_camera_study_do_not_pass():
    """The setups docs/camera-setup-study.md found unreliable are the ones
    the check refuses."""
    from app import camera_study as study

    # The check is made standing, before the first repetition.
    standing = next(e for e in study.EXERCISES if e.slug == "arm-abduction")

    def at(setup):
        return study.study(standing, setup)[0]

    assert at(study.Setup(distance=3.0)).trunk >= pose.MIN_TRUNK_SIZE  # a usual setup passes
    assert at(study.Setup(distance=4.0)).trunk < pose.MIN_TRUNK_SIZE  # 4 m: too far
    assert at(study.Setup(distance=5.0)).trunk < pose.MIN_TRUNK_SIZE
    # 0.5 m aside at 3 m: fine for an arm, refused for a squat.
    aside = at(study.Setup(off_centre=0.5)).centre_offset
    assert pose.max_centre_offset("squats") < aside <= pose.max_centre_offset("arm-abduction")
    assert at(study.Setup(off_centre=1.0)).centre_offset > pose.max_centre_offset("arm-abduction")


def side_on(case, make):
    """The patient's plan holds one exercise done side-on to the camera."""
    lunge = make.exercise("Leg Lunge", camera_view="side")
    case.plan = case.assign("Lunge plan", lunge)
    return lunge


def test_a_side_on_exercise_needs_the_near_side_of_each_joint_only(client, db, case, make):
    side_on(case, make)
    requirements = client.get(
        f"/api/v1/patient/plan/items/{case.item_id}/precheck", headers=case.headers
    ).json()
    assert requirements["camera_view"] == "side"
    assert (requirements["front_min_ratio"], requirements["side_max_ratio"]) == (
        pose.FRONT_MIN_RATIO,
        pose.SIDE_MAX_RATIO,
    )
    # The far leg is hidden behind the near one.
    near_only = {name: (0.95 if name.startswith("left_") else 0.2) for name in LEGS}

    response = case.start(good_setup(visibility=near_only, shoulder_ratio=0.05))

    assert response.status_code == 201, response.text
    stored = sessions(db)[0]
    assert (stored.precheck["camera_view"], stored.precheck["shoulder_ratio"]) == ("side", 0.05)


def test_a_side_on_exercise_still_needs_every_joint_on_one_side(client, db, case, make):
    side_on(case, make)
    # Neither knee is clearly in view.
    hidden_knees = {name: (0.2 if "knee" in name else 0.95) for name in LEGS}

    response = case.start(good_setup(visibility=hidden_knees, shoulder_ratio=0.05))

    assert response.status_code == 422
    assert response.json()["detail"]["problems"] == ["landmark:left_knee", "landmark:right_knee"]


def test_a_side_on_exercise_is_refused_when_the_patient_faces_the_camera(client, db, case, make):
    side_on(case, make)

    response = case.start(good_setup(shoulder_ratio=0.7))

    assert response.status_code == 422
    assert response.json()["detail"]["problems"] == ["facing"]


def test_the_shipped_exercises_say_which_way_to_face():
    from tests.conftest import SEEDED_VIEWS

    assert {slug: view for slug, (view, _) in SEEDED_VIEWS.items()} == {
        "arm-abduction": "front",
        "leg-abduction": "front",
        "leg-lunge": "side",
        "push-ups": "side",
        "squats": "front",
    }
    instructions = {slug: words for slug, (_, words) in SEEDED_VIEWS.items()}
    assert "facing the camera" in instructions["arm-abduction"]
    assert instructions["leg-lunge"].startswith("Stand side-on to the camera.")
    assert instructions["push-ups"].startswith("Set up side-on to the camera.")
    # The same as the exercise guide says (frontend/assets/guide/push-ups.json).
    assert "hands a little wider than your shoulders" in instructions["push-ups"]
    assert instructions["squats"].startswith("Face the camera.")
