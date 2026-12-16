"""The camera check asks only for what the selected exercise needs.

Each exercise needs the three points of the angle its repetitions are counted
by, and what its validated checks measure (app.pose.required_landmarks).
Nothing else stops anyone starting: not the face, not the hands, not the legs
of an arm exercise, not a whole body in the picture. These run against the
five exercises exactly as the migrations leave them."""

import re
from pathlib import Path

import pytest
from sqlalchemy import select

from app import disclaimer, pose, pose_features
from app.models import ExerciseSession, ExerciseTemplate, Role, SessionRepetition
from tests.conftest import SEEDED_TEMPLATES, bearer, sign_in

SESSIONS = "/api/v1/patient/sessions"
UPPER_BODY = ["left_shoulder", "right_shoulder", "left_elbow", "right_elbow", "left_hip", "right_hip"]
FACE = [name for name in pose.LANDMARKS if not name.startswith(("left_", "right_"))] + [
    name for name in pose.LANDMARKS if any(part in name for part in ("eye", "ear", "mouth"))
]
HANDS = [
    name for name in pose.LANDMARKS if any(part in name for part in ("pinky", "index", "thumb", "wrist"))
]
LEGS = [name for name in pose.LANDMARKS if any(part in name for part in ("knee", "ankle", "heel", "foot"))]


def seen(names, *, visibility: float = 0.93) -> dict[str, float]:
    """Every landmark: the named ones clearly in view, all others not at all."""
    chosen = set(names)
    return {name: (visibility if name in chosen else 0.02) for name in pose.LANDMARKS}


class Patient:
    """A consented patient whose plan holds one of the shipped exercises."""

    def __init__(self, client, make, db, slug: str) -> None:
        self.client = client
        row = next(t for t in SEEDED_TEMPLATES if t["slug"] == slug)
        self.exercise = ExerciseTemplate(**row)
        db.add(self.exercise)
        db.commit()
        physio = make.account(Role.physiotherapist)
        self.patient = make.patient_of(physio)
        self.headers = bearer(sign_in(client, self.patient))
        plan = client.post(
            f"/api/v1/physio/patients/{self.patient.id}/plans",
            json={"name": "Plan", "items": [{"exercise_id": str(self.exercise.id), "sets": 2, "reps": 10}]},
            headers=bearer(sign_in(client, physio)),
        )
        assert plan.status_code == 201, plan.text
        self.item_id = plan.json()["items"][0]["id"]
        consent = client.post(
            "/api/v1/patient/consent",
            json={"version": disclaimer.CURRENT_VERSION, "acknowledged": True},
            headers=self.headers,
        )
        assert consent.status_code == 201, consent.text

    def required(self) -> list[str]:
        response = self.client.get(
            f"/api/v1/patient/plan/items/{self.item_id}/precheck", headers=self.headers
        )
        assert response.status_code == 200, response.text
        return response.json()["required_landmarks"]

    def start(self, visible, *, brightness: float = 0.55, **extra):
        evidence = {"brightness": brightness, "held_ms": 1800, "visibility": seen(visible), **extra}
        return self.client.post(
            SESSIONS, json={"plan_exercise_id": self.item_id, "precheck": evidence}, headers=self.headers
        )


def problems(response) -> list[str]:
    assert response.status_code == 422, response.text
    return response.json()["detail"]["problems"]


# --- What each exercise needs -------------------------------------------------------


@pytest.mark.parametrize(
    ("slug", "needed"),
    [
        # Counted by the shoulder angle (hip, shoulder, elbow); its checks are
        # review-only, so its wrists, hands, face and legs are never asked for.
        ("arm-abduction", UPPER_BODY),
        # Counted by the hip angle; trunk lean and knee bend are validated.
        (
            "leg-abduction",
            [
                "left_shoulder",
                "right_shoulder",
                "left_hip",
                "right_hip",
                "left_knee",
                "right_knee",
                "left_ankle",
                "right_ankle",
            ],
        ),
        # Counted by the knee angle; no validated check: no shoulders.
        ("leg-lunge", ["left_hip", "right_hip", "left_knee", "right_knee", "left_ankle", "right_ankle"]),
        # Counted by the elbow angle (needs the wrist); hip sag is validated.
        (
            "push-ups",
            [
                "left_shoulder",
                "right_shoulder",
                "left_elbow",
                "right_elbow",
                "left_wrist",
                "right_wrist",
                "left_hip",
                "right_hip",
                "left_ankle",
                "right_ankle",
            ],
        ),
        # Counted by the knee angle; knee valgus is validated: no shoulders.
        ("squats", ["left_hip", "right_hip", "left_knee", "right_knee", "left_ankle", "right_ankle"]),
    ],
)
def test_each_exercise_asks_only_for_what_its_counting_and_validated_checks_use(
    client, make, db, slug, needed
):
    required = Patient(client, make, db, slug).required()

    assert required == needed
    assert not set(required) & set(FACE)
    assert not set(required) & {n for n in HANDS if "wrist" not in n}


def test_the_counted_joints_are_the_apps():
    """COUNTING_JOINT holds the joint of every exercise the app can count
    (frontend rep_counter.dart, repProfiles)."""
    dart = Path(__file__).resolve().parents[2] / "frontend/lib/features/session/rep_counter.dart"
    text = dart.read_text(encoding="utf-8")
    thighs = re.search(r"const thighsJoint = '([a-z]+)'", text).group(1)
    found = {
        slug: joint or thighs
        for slug, joint in re.findall(r"'([a-z-]+)': RepProfile\(joint: (?:'([a-z]+)'|thighsJoint)", text)
    }
    assert found == pose.COUNTING_JOINT
    assert pose.ANGLE_PARTS == pose_features.JOINT_TRIPLETS


# --- Realistic framings --------------------------------------------------------------


def test_arm_abduction_from_the_neck_to_the_thighs_starts(client, make, db):
    # No face, no wrists or hands, no knees, ankles or feet.
    response = Patient(client, make, db, "arm-abduction").start(UPPER_BODY, shoulder_ratio=0.7)

    assert response.status_code == 201, response.text


@pytest.mark.parametrize(
    "hidden",
    [FACE, HANDS, LEGS, FACE + HANDS + LEGS],
    ids=["no face", "no palms or wrists", "no legs", "none of them"],
)
def test_arm_abduction_starts_whatever_else_is_out_of_view(client, make, db, hidden):
    visible = [name for name in pose.LANDMARKS if name not in hidden]

    response = Patient(client, make, db, "arm-abduction").start(visible, shoulder_ratio=0.7)

    assert response.status_code == 201, response.text


def test_arm_abduction_with_the_whole_body_in_view_starts_too(client, make, db):
    response = Patient(client, make, db, "arm-abduction").start(pose.LANDMARKS, shoulder_ratio=0.7)

    assert response.status_code == 201, response.text


def test_squats_with_the_legs_in_view_and_the_face_and_shoulders_out_of_shot_start(client, make, db):
    legs = ["left_hip", "right_hip", "left_knee", "right_knee", "left_ankle", "right_ankle"]

    # The shoulders are out of shot, so which way the patient faces cannot be
    # told: that is not held against them.
    response = Patient(client, make, db, "squats").start(legs)

    assert response.status_code == 201, response.text


def test_a_required_joint_genuinely_out_of_view_is_refused_by_name(client, make, db):
    visible = [name for name in UPPER_BODY if name != "right_elbow"]

    response = Patient(client, make, db, "arm-abduction").start(visible, shoulder_ratio=0.7)

    assert problems(response) == ["landmark:right_elbow"]
    assert db.execute(select(ExerciseSession)).first() is None


def test_too_dark_is_refused(client, make, db):
    response = Patient(client, make, db, "arm-abduction").start(
        UPPER_BODY, brightness=0.1, shoulder_ratio=0.7
    )

    assert problems(response) == ["lighting"]


def test_a_patient_clearly_turned_away_from_a_front_exercise_is_still_told(client, make, db):
    # Measured and wrong: an arm raised sideways, filmed side-on, barely
    # changes its counted angle, so this one is kept.
    response = Patient(client, make, db, "arm-abduction").start(UPPER_BODY, shoulder_ratio=0.2)

    assert problems(response) == ["facing"]


# --- The rest of the pipeline with part of the body in view --------------------------


def test_a_repetition_with_only_the_upper_body_in_view_is_judged_without_guessing(client, make, db):
    patient = Patient(client, make, db, "arm-abduction")
    session_id = patient.start(UPPER_BODY, shoulder_ratio=0.7).json()["id"]
    width = len(pose_features_channels())
    # The wrists, knees and ankles were out of shot: every channel that needs
    # them is None, never a guess.
    frame = [None if needs_hidden(name) else 90.0 for name in pose_features_channels()]
    assert len(frame) == width

    response = patient.client.post(
        f"{SESSIONS}/{session_id}/repetitions",
        json={
            "client_key": "3f0c2b1e-0000-4000-8000-000000000001",
            "set_number": 1,
            "rep_number": 1,
            "started_ms": 1000,
            "ended_ms": 3500,
            # Trunk lean was measured; elbow straightness needs the wrists.
            "measures": {"trunk_lean": 3.0, "elbow_bend": None},
            "frames": [frame] * 6,
        },
        headers=patient.headers,
    )

    assert response.status_code == 201, response.text
    body = response.json()
    assert body["unmeasured"] == ["elbow_bend"]
    # Both arm checks are review-only, so nothing is said to the patient.
    assert (body["tier"], body["feedback"]) == ("ok", [])
    stored = db.execute(select(SessionRepetition)).scalar_one()
    assert stored.measures == {"trunk_lean": 3.0, "elbow_bend": None}
    kept = [row for row in stored.series if any(v is not None for v in row)]
    assert 0 < len(kept) < len(stored.series)


def pose_features_channels() -> tuple[str, ...]:
    from app import personal  # noqa: PLC0415

    return personal.CHANNELS


def needs_hidden(channel: str) -> bool:
    """Whether a channel needs a landmark that was out of shot (the wrists,
    knees or ankles)."""
    return any(part in channel for part in ("elbow", "knee", "ankle")) or channel in (
        "left_hip",
        "right_hip",
        "knee_bend",
        "knee_valgus",
        "knee_forward",
        "hip_sag",
        "depth",
    )
