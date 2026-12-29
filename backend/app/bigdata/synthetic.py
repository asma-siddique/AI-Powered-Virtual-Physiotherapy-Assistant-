"""Synthetic patients and sessions at volume, for demonstrating the big-data
stores and the PySpark job (development only).

    python -m app.bigdata.synthetic                          40 patients, 90 days
    python -m app.bigdata.synthetic --patients 200 --days 180 --seed 7
    python -m app.bigdata.sync                               then copy them out

Each patient is assigned to the demo physiotherapist (SEED_PHYSIO_EMAIL),
gets a plan of two to four exercises from the library and exercises on some
days and not others. Every patient has a skill level per check, one or two
checks they keep getting wrong, and improves at their own rate, so the
analytics have real trends, mistakes and peers to find.

Measurements go through the same severity rules (app.severity) and form
score (app.scoring) as a real session, and the first repetitions of each
session keep a joint-angle series encoded exactly like app.personal stores
it. The patients' emails are synthetic-<tag>-<n>@physioai.test, with the
password SEED_TEST_PATIENT_PASSWORD.

Nothing here runs when ENVIRONMENT=production.
"""

import argparse
import math
import random
import secrets
import uuid
from datetime import UTC, datetime, timedelta
from typing import Any

import numpy as np
from sqlalchemy import insert, select
from sqlalchemy.orm import Session

from app import clock, personal, rls, scoring, severity
from app.config import get_settings
from app.db import get_engine
from app.models import (
    Account,
    Difficulty,
    ExercisePlan,
    ExerciseSession,
    ExerciseTemplate,
    PatientAssignment,
    PlanExercise,
    Role,
    SessionRepetition,
)
from app.security import hash_password

FRAMES = 24
# Rough resting angle of each joint, in degrees, and how far it moves when
# the exercise works it.
RESTING = {"shoulder": 20.0, "elbow": 170.0, "hip": 175.0, "knee": 175.0, "ankle": 90.0}
WORKED = {"shoulder": 70.0, "elbow": 60.0, "hip": 70.0, "knee": 80.0, "ankle": 20.0}


class Patient:
    """How one synthetic patient tends to do."""

    def __init__(self, rng: random.Random, checks: set[str]) -> None:
        self.adherence = rng.uniform(0.35, 0.95)
        self.improvement = rng.uniform(0.0, 0.5)
        weak = rng.sample(sorted(checks), k=min(len(checks), rng.choice((1, 2)))) if checks else []
        # Worst value of each check as a share of its AMBER threshold.
        self.level = {check: rng.uniform(0.25, 0.8) for check in checks}
        for check in weak:
            self.level[check] = rng.uniform(0.85, 1.45)
        self.pain = rng.choice((None, 2, 3, 4, 5, 6))


def _measure(rng: random.Random, patient: Patient, check: dict[str, Any], progress: float, fatigue: float):
    if rng.random() < 0.03:
        return None  # not in view
    typical = patient.level[check["key"]] * check["amber"] * (1 - patient.improvement * progress)
    value = rng.gauss(typical * (1 + fatigue), 0.15 * check["amber"])
    return round(max(0.0, value), 1)


def _frames(rng: random.Random, template: ExerciseTemplate, measures: dict[str, float | None]) -> list:
    """A repetition's frames: each joint angle on both sides, then each check."""
    frames = []
    for i in range(FRAMES):
        phase = math.sin(math.pi * i / (FRAMES - 1))
        frame: list[float | None] = []
        for joint in personal.JOINTS:
            worked = joint in template.target_joints
            for _side in ("left", "right"):
                movement = (WORKED[joint] if worked else 5.0) * phase
                frame.append(round(RESTING[joint] - movement + rng.gauss(0, 2.0), 1))
        for check in personal.CHECKS:
            value = measures.get(check)
            frame.append(None if value is None else round(value * phase + rng.gauss(0, 0.5), 1))
        frames.append(frame)
    return frames


def _series(rng: random.Random, template: ExerciseTemplate, measures: dict[str, float | None]) -> list:
    values, mask = personal.series_of(_frames(rng, template, measures))
    return personal.encode(values, mask)


def _session_rows(
    rng: random.Random,
    patient_id: uuid.UUID,
    physio_id: uuid.UUID,
    plan: ExercisePlan,
    item: PlanExercise,
    template: ExerciseTemplate,
    profile: Patient,
    started_at: datetime,
    progress: float,
    now: datetime,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    session_id = uuid.uuid4()
    repetitions: list[dict[str, Any]] = []
    clock_ms = 2000
    for set_number in range(1, item.sets + 1):
        # Some sets are cut short.
        reps = item.reps if rng.random() > 0.1 else rng.randint(1, item.reps)
        for rep_number in range(1, reps + 1):
            fatigue = 0.03 * (rep_number - 1) / max(1, item.reps)
            measures = {
                check["key"]: _measure(rng, profile, check, progress, fatigue) for check in template.checks
            }
            tier, feedback, _ = severity.classify(measures, template.checks)
            duration = rng.randint(2200, 4200)
            row = {
                "id": uuid.uuid4(),
                "session_id": session_id,
                "client_key": uuid.uuid4(),
                "set_number": set_number,
                "rep_number": rep_number,
                "started_ms": clock_ms,
                "ended_ms": clock_ms + duration,
                "measures": measures,
                "tier": tier,
                "feedback": feedback,
                "created_at": started_at + timedelta(milliseconds=clock_ms + duration),
                "correct_probability": None,
                "model_version": None,
                "series": (
                    _series(rng, template, measures) if len(repetitions) < personal.STORED_SERIES else None
                ),
                "reference_distance": None,
            }
            repetitions.append(row)
            clock_ms += duration + rng.randint(300, 900)
        clock_ms += item.rest_seconds * 1000
    ended_at = started_at + timedelta(milliseconds=clock_ms)
    tiers = [r["tier"] for r in repetitions]
    form_score, scored = scoring.form_score((r["tier"], r["measures"]) for r in repetitions)
    threshold = get_settings().flag_score_below
    reasons = []
    if severity.RED in tiers:
        reasons.append("red")
    if form_score is not None and form_score < threshold:
        reasons.append("low_score")
    flagged = bool(reasons)
    # Older flags have been looked at; the last few days' are still waiting.
    reviewed = flagged and now - ended_at > timedelta(days=3)
    pain_before = (
        None
        if profile.pain is None
        else max(0, min(10, profile.pain - round(4 * progress) + rng.randint(-1, 1)))
    )
    session = {
        "id": session_id,
        "patient_id": patient_id,
        "plan_id": plan.id,
        "plan_exercise_id": item.id,
        "exercise_template_id": template.id,
        "template_version": template.version,
        "checks": template.checks,
        "prescription_revision": item.revision,
        "sets": item.sets,
        "reps": item.reps,
        "rest_seconds": item.rest_seconds,
        "difficulty": item.difficulty.value,
        "status": "completed" if rng.random() > 0.05 else "abandoned",
        "started_at": started_at,
        "ended_at": ended_at,
        "precheck": {"synthetic": True, "camera_view": template.camera_view},
        "totals": {"repetitions": len(tiers), **{t: tiers.count(t) for t in severity.TIERS}},
        "form_score": form_score,
        "scored_repetitions": scored,
        "scoring_version": scoring.VERSION,
        "flagged_at": ended_at if flagged else None,
        "flag_reasons": reasons or None,
        "flag_threshold": threshold if "low_score" in reasons else None,
        "reviewed_at": ended_at + timedelta(days=1) if reviewed else None,
        "reviewed_by": physio_id if reviewed else None,
        "pain_before": pain_before,
        "pain_after": None if pain_before is None else max(0, pain_before + rng.randint(-2, 1)),
    }
    return session, repetitions


def generate(db: Session, *, patients: int, days: int, seed: int, tag: str, echo=print) -> dict[str, int]:
    settings = get_settings()
    if settings.is_production:
        raise RuntimeError("Synthetic data is never made in production.")
    rng = random.Random(seed)
    np.random.seed(seed)
    now = clock.utcnow()

    physio = db.execute(
        select(Account).where(
            Account.email == settings.seed_physio_email, Account.role == Role.physiotherapist
        )
    ).scalar_one_or_none()
    if physio is None:
        raise RuntimeError("Run `python -m app.seed` first: the synthetic patients need its physiotherapist.")
    library = list(
        db.execute(select(ExerciseTemplate).where(ExerciseTemplate.is_active).order_by(ExerciseTemplate.slug))
        .scalars()
        .all()
    )
    if not library:
        raise RuntimeError("The exercise library is empty.")
    password = hash_password(settings.seed_test_patient_password or secrets.token_urlsafe(24))

    totals = {"patients": 0, "sessions": 0, "repetitions": 0}
    for number in range(1, patients + 1):
        email = f"synthetic-{tag}-{number:03d}@physioai.test"
        if db.execute(select(Account.id).where(Account.email == email)).first():
            continue
        patient = Account(
            id=uuid.uuid4(),
            full_name=f"Synthetic Patient {tag.upper()}-{number:03d}",
            email=email,
            password_hash=password,
            role=Role.patient,
            created_at=now - timedelta(days=days + 1),
        )
        db.add(patient)
        db.add(
            PatientAssignment(
                patient_id=patient.id, physiotherapist_id=physio.id, assigned_at=patient.created_at
            )
        )
        plan = ExercisePlan(
            id=uuid.uuid4(),
            patient_id=patient.id,
            physiotherapist_id=physio.id,
            name="Synthetic programme",
            created_at=patient.created_at,
        )
        db.add(plan)
        chosen = rng.sample(library, k=min(len(library), rng.randint(2, 4)))
        items = []
        for position, template in enumerate(chosen):
            item = PlanExercise(
                id=uuid.uuid4(),
                plan_id=plan.id,
                exercise_template_id=template.id,
                position=position,
                sets=rng.choice((2, 3)),
                reps=rng.choice((8, 10, 12)),
                rest_seconds=rng.choice((30, 45, 60)),
                difficulty=rng.choice(list(Difficulty)),
                revision=1,
            )
            db.add(item)
            items.append((item, template))
        db.flush()

        profile = Patient(rng, {check["key"] for _, t in items for check in t.checks})
        sessions, repetitions = [], []
        for day in range(days, 0, -1):
            progress = 1 - day / days
            for item, template in items:
                if rng.random() > profile.adherence:
                    continue
                started_at = (now - timedelta(days=day)).replace(
                    hour=rng.randint(7, 20), minute=rng.randint(0, 59), second=0, microsecond=0, tzinfo=UTC
                )
                session, reps = _session_rows(
                    rng, patient.id, physio.id, plan, item, template, profile, started_at, progress, now
                )
                sessions.append(session)
                repetitions.extend(reps)
        if sessions:
            db.execute(insert(ExerciseSession), sessions)
            db.execute(insert(SessionRepetition), repetitions)
        db.commit()
        totals["patients"] += 1
        totals["sessions"] += len(sessions)
        totals["repetitions"] += len(repetitions)
        echo(f"{patient.full_name}: {len(sessions)} sessions, {len(repetitions)} repetitions")
    return totals


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        prog="python -m app.bigdata.synthetic", description=__doc__.split("\n")[0]
    )
    parser.add_argument("--patients", type=int, default=40)
    parser.add_argument("--days", type=int, default=90)
    parser.add_argument("--seed", type=int, default=2026)
    parser.add_argument("--tag", default="a", help="part of each email, so another run adds new patients")
    args = parser.parse_args(argv)
    with rls.as_system(Session(get_engine(), expire_on_commit=False)) as db:
        totals = generate(db, patients=args.patients, days=args.days, seed=args.seed, tag=args.tag)
    print(
        f"Made {totals['patients']} patients, {totals['sessions']} sessions and "
        f"{totals['repetitions']} repetitions. Now run: python -m app.bigdata.sync"
    )


if __name__ == "__main__":
    main()
