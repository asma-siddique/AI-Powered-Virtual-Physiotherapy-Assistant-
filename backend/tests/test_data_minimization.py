"""US 8.2 - Data minimization: what one session leaves in the database.

A session stores the camera check's measurements, its own copy of the
prescription and thresholds, and for each repetition the angles measured
during it, its tier and its feedback. Never a picture. These tests measure
what that comes to and guard the story's two promises: less than 500 KB per
session, and no column that could hold video.

Sizes are the bytes PostgreSQL stores for each row (`pg_column_size`), so
indexes are not counted. Run with `pytest -s tests/test_data_minimization.py`
to see the measured numbers.
"""

import uuid

import numpy as np
from sqlalchemy import select, text

from app import disclaimer, personal, pose, severity
from app.exercise_schemas import PlanItemIn
from app.models import ExerciseSession, ExerciseTemplate, Role, SessionRepetition
from tests.conftest import SEEDED_TEMPLATES, bearer, sign_in
from tests.test_repetitions import Arm
from tests.test_sessions import SESSIONS

# The success criterion of US 8.2.
LIMIT_BYTES = 500_000

# Binary columns that are allowed, each with its reason. Any other column
# that could hold a picture or a video fails the guard at the bottom.
BINARY_ALLOWED = {
    ("scoring_models", "weights"): "the trained classifier's weights, not patient data",
}


def upper_limit(model, field: str) -> int:
    """The largest value a request schema accepts for a field (its `le=`)."""
    return next(m.le for m in model.model_fields[field].metadata if getattr(m, "le", None) is not None)


def stored_bytes(db, session_id: str) -> tuple[int, list[int]]:
    """Bytes stored for one session's own row and for each of its repetitions,
    in the order they were done (without ORDER BY, PostgreSQL may return them
    in any order, and "the first ten" would not be)."""
    key = {"id": uuid.UUID(session_id)}
    session = db.execute(
        text("SELECT pg_column_size(s.*) FROM exercise_sessions s WHERE s.id = :id"), key
    ).scalar_one()
    repetitions = list(
        db.execute(
            text(
                "SELECT pg_column_size(r.*) FROM session_repetitions r WHERE r.session_id = :id "
                "ORDER BY r.set_number, r.rep_number"
            ),
            key,
        ).scalars()
    )
    return session, repetitions


def test_a_typical_session_is_stored_in_far_less_than_500_kb(client, make, db):
    arm = Arm(client, make)  # Arm Abduction, 3 sets of 12
    # Every third repetition with a bent elbow (AMBER), as a real session might go.
    for set_number in (1, 2, 3):
        for number in range(1, 13):
            elbow = 25.0 if number % 3 == 0 else 2.0
            response = arm.rep(number, set_number=set_number, elbow_bend=elbow)
            assert response.status_code == 201, response.text
    ended = client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)
    assert ended.status_code == 200, ended.text

    session, repetitions = stored_bytes(db, arm.session_id)
    total = session + sum(repetitions)
    print(
        f"\nTypical session, 36 repetitions: {total:,} bytes "
        f"(session row {session:,}, largest repetition {max(repetitions):,})"
    )

    assert len(repetitions) == 36
    assert total < LIMIT_BYTES


def test_the_largest_prescription_a_plan_allows_fits_under_500_kb(client, make, db):
    max_sets = upper_limit(PlanItemIn, "sets")
    max_reps = upper_limit(PlanItemIn, "reps")
    arm = Arm(client, make)
    plan = client.post(
        f"/api/v1/physio/patients/{arm.patient.id}/plans",
        json={
            "name": "Largest plan",
            "items": [{"exercise_id": str(arm.exercise.id), "sets": max_sets, "reps": max_reps}],
        },
        headers=arm.physio_headers,
    )
    assert plan.status_code == 201, plan.text
    arm.plan = plan.json()
    arm.session_id = arm.begin()

    # A sample of the heaviest repetition there can be without a pause: both
    # checks at AMBER, so each carries two feedback entries.
    for number in range(1, 7):
        response = arm.rep(number, trunk_lean=15.0, elbow_bend=25.0)
        assert response.status_code == 201, response.text
        assert response.json()["tier"] == "amber"

    session, repetitions = stored_bytes(db, arm.session_id)
    heaviest = max(repetitions)
    # The API refuses a set or a repetition beyond the prescription
    # (test_repetitions.py), so the largest plan is the largest session there can be.
    projected = session + max_sets * max_reps * heaviest
    print(
        f"\nHeaviest repetition: {heaviest:,} bytes. "
        f"{max_sets} sets of {max_reps}, every repetition that heavy: {projected:,} bytes."
    )

    assert projected < LIMIT_BYTES


def test_no_column_can_hold_a_picture_or_a_video(db):
    rows = db.execute(
        text(
            "SELECT table_name, column_name FROM information_schema.columns "
            "WHERE table_schema = 'public' AND data_type = 'bytea'"
        )
    ).all()

    # Equal, not just a subset: an allowed column that disappears is noticed too.
    assert {(table, column) for table, column in rows} == set(BINARY_ALLOWED)


def test_the_largest_session_with_its_kept_angles_still_fits_under_500_kb(client, make, db):
    max_sets = upper_limit(PlanItemIn, "sets")
    max_reps = upper_limit(PlanItemIn, "reps")
    arm = Arm(client, make)
    plan = client.post(
        f"/api/v1/physio/patients/{arm.patient.id}/plans",
        json={
            "name": "Largest plan",
            "items": [{"exercise_id": str(arm.exercise.id), "sets": max_sets, "reps": max_reps}],
        },
        headers=arm.physio_headers,
    )
    assert plan.status_code == 201, plan.text
    arm.plan = plan.json()
    arm.session_id = arm.begin()
    # The first repetitions keep their resampled angles (app.personal), every
    # value measured, so a reference can be made from them; later ones do not.
    # Values that vary as real angles do, so compression does not flatter the size.
    noise = np.random.default_rng(8).uniform(0, 180, size=(personal.STEPS * 3, len(personal.CHANNELS)))
    frames = noise.round(1).tolist()
    for number in range(1, personal.STORED_SERIES + 3):
        body = {
            "client_key": str(uuid.uuid4()),
            "set_number": 1,
            "rep_number": number,
            "started_ms": number * 3000,
            "ended_ms": number * 3000 + 2400,
            "measures": {"trunk_lean": 15.0, "elbow_bend": 25.0},
            "frames": frames,
        }
        response = client.post(f"{SESSIONS}/{arm.session_id}/repetitions", json=body, headers=arm.headers)
        assert response.status_code == 201, response.text

    session, repetitions = stored_bytes(db, arm.session_id)
    with_angles, without = (
        max(repetitions[: personal.STORED_SERIES]),
        max(repetitions[personal.STORED_SERIES :]),
    )
    projected = (
        session
        + personal.STORED_SERIES * with_angles
        + (max_sets * max_reps - personal.STORED_SERIES) * without
    )
    print(
        f"\nRepetition with its angles kept: {with_angles:,} bytes; without: {without:,}. "
        f"Largest session: {projected:,}."
    )

    assert with_angles > without  # the angles really are kept
    assert projected < LIMIT_BYTES


# --- Nothing but measurements is accepted (SCRUM-303) ---------------------------

PICTURE = "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHR"


def test_a_picture_sent_with_a_repetition_is_refused(client, make, db):
    arm = Arm(client, make)
    body = {
        "client_key": str(uuid.uuid4()),
        "set_number": 1,
        "rep_number": 1,
        "started_ms": 3000,
        "ended_ms": 5400,
        "measures": {"trunk_lean": 1.0, "elbow_bend": 2.0},
        "snapshot": PICTURE,
    }
    response = client.post(f"{SESSIONS}/{arm.session_id}/repetitions", json=body, headers=arm.headers)

    assert response.status_code == 422
    assert "snapshot" in response.text
    assert db.execute(text("SELECT count(*) FROM session_repetitions")).scalar_one() == 0


def test_a_picture_sent_with_the_camera_check_or_a_pain_rating_is_refused(client, make):
    arm = Arm(client, make)
    started = client.post(
        SESSIONS,
        json={
            "plan_exercise_id": arm.plan["items"][0]["id"],
            "precheck": {"brightness": 0.5, "held_ms": 1800, "visibility": {}, "frame": PICTURE},
        },
        headers=arm.headers,
    )
    assert started.status_code == 422
    assert "frame" in started.text

    pain = client.put(
        f"{SESSIONS}/{arm.session_id}/pain",
        json={"moment": "before", "score": 3, "photo": PICTURE},
        headers=arm.headers,
    )
    assert pain.status_code == 422


# --- What is kept is enough to explain a score later (SCRUM-304) ----------------


def test_every_stored_repetition_reproduces_its_recorded_tier(client, make, db):
    arm = Arm(client, make)
    # One of each: clean, INFO, AMBER, and one check not measured.
    sent = [
        {"trunk_lean": 1.0, "elbow_bend": 2.0},
        {"trunk_lean": 6.0, "elbow_bend": 2.0},
        {"trunk_lean": 1.0, "elbow_bend": 40.0},
        {"trunk_lean": None, "elbow_bend": 30.0},
    ]
    for number, measures in enumerate(sent, start=1):
        response = arm.rep(number, **measures)
        assert response.status_code == 201, response.text

    session = db.get(ExerciseSession, uuid.UUID(arm.session_id))
    rows = (
        db.execute(select(SessionRepetition).where(SessionRepetition.session_id == session.id))
        .scalars()
        .all()
    )
    assert len(rows) == len(sent)
    # Only what was stored: the repetition's measures and the session's own
    # copy of the thresholds. Editing the exercise afterwards changes neither.
    for row in rows:
        tier, feedback, _ = severity.classify(row.measures, session.checks)
        assert (tier, feedback) == (row.tier, row.feedback)
    assert {row.tier for row in rows} >= {"ok", "info", "amber"}


# --- Every exercise, typical and largest prescription (SCRUM-305) ---------------

TYPICAL = (3, 10)


def projected(sizes: tuple[int, int, int], sets: int, reps: int) -> int:
    """Bytes of a whole session of sets x reps: its own row, the first
    repetitions with their angles kept, the rest without."""
    session, with_angles, without = sizes
    count = sets * reps
    kept = min(count, personal.STORED_SERIES)
    return session + kept * with_angles + (count - kept) * without


def heavy_measures(checks: list[dict]) -> dict[str, float]:
    """Every check at AMBER, below any RED, so no repetition pauses the
    session and each carries the most feedback it can without one."""
    values = {}
    for check in checks:
        red = check.get("red")
        values[check["key"]] = (check["amber"] + red) / 2 if red is not None else check["amber"] + 1
    return values


def test_every_exercise_fits_under_500_kb_at_typical_and_largest_prescriptions(client, make, db):
    max_sets = upper_limit(PlanItemIn, "sets")
    max_reps = upper_limit(PlanItemIn, "reps")
    physio = make.account(Role.physiotherapist)
    physio_headers = bearer(sign_in(client, physio))
    # The five exercises exactly as the migrations ship them, with their
    # real checks and thresholds.
    templates = [ExerciseTemplate(**row) for row in SEEDED_TEMPLATES]
    db.add_all(templates)
    db.commit()
    assert len(templates) == 5
    noise = np.random.default_rng(5).uniform(0, 180, size=(personal.STEPS * 3, len(personal.CHANNELS)))
    frames = noise.round(1).tolist()
    table = []
    for template in sorted(templates, key=lambda t: t.slug):
        patient = make.patient_of(physio)
        headers = bearer(sign_in(client, patient))
        consent = client.post(
            "/api/v1/patient/consent",
            json={"version": disclaimer.CURRENT_VERSION, "acknowledged": True},
            headers=headers,
        )
        assert consent.status_code == 201, consent.text
        plan = client.post(
            f"/api/v1/physio/patients/{patient.id}/plans",
            json={"name": "Size", "items": [{"exercise_id": str(template.id), "sets": 3, "reps": 10}]},
            headers=physio_headers,
        )
        assert plan.status_code == 201, plan.text
        landmarks = pose.required_landmarks(
            template.target_joints, [c["key"] for c in template.checks], template.slug
        )
        started = client.post(
            SESSIONS,
            json={
                "plan_exercise_id": plan.json()["items"][0]["id"],
                "precheck": {
                    "brightness": 0.6,
                    "held_ms": 1800,
                    "visibility": dict.fromkeys(landmarks, 0.93),
                    "shoulder_ratio": 0.7 if template.camera_view == "front" else 0.2,
                },
            },
            headers=headers,
        )
        assert started.status_code == 201, (template.slug, started.text)
        session_id = started.json()["id"]
        measures = heavy_measures(template.checks)
        # The first repetitions keep their angles (app.personal); two more show
        # what a repetition without them costs.
        for index in range(personal.STORED_SERIES + 2):
            set_number, rep_number = divmod(index, 10)
            body = {
                "client_key": str(uuid.uuid4()),
                "set_number": set_number + 1,
                "rep_number": rep_number + 1,
                "started_ms": (index + 1) * 3000,
                "ended_ms": (index + 1) * 3000 + 2400,
                "measures": measures,
                "frames": frames,
            }
            response = client.post(f"{SESSIONS}/{session_id}/repetitions", json=body, headers=headers)
            assert response.status_code == 201, (template.slug, response.text)
            assert response.json()["pause"] is None, template.slug

        session, repetitions = stored_bytes(db, session_id)
        with_angles = max(repetitions[: personal.STORED_SERIES])
        without = max(repetitions[personal.STORED_SERIES :])

        sizes = (session, with_angles, without)
        typical, largest = projected(sizes, *TYPICAL), projected(sizes, max_sets, max_reps)
        table.append((template.slug, len(template.checks), with_angles, without, typical, largest))
        assert largest < LIMIT_BYTES, template.slug

    print(
        f"\n{'exercise':<16}{'checks':>7}{'rep+angles':>12}{'rep':>7}"
        f"{'3x10 (B)':>11}{f'{max_sets}x{max_reps} (B)':>13}"
    )
    for slug, checks, kept, plain, typical, largest in table:
        print(f"{slug:<16}{checks:>7}{kept:>12,}{plain:>7,}{typical:>11,}{largest:>13,}")
