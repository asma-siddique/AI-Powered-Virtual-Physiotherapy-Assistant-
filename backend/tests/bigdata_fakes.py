"""In-memory stores for the big-data tests.

The object store, key-value store, document store and vector store are the
real classes from app.bigdata around in-memory clients (moto's S3,
fakeredis, mongomock and Qdrant's own local mode), so their code really
runs. Cassandra and Neo4j have no in-memory version: the two stand-ins here
keep what they are sent, built with the real modules' own row and parameter
functions, and tests/test_bigdata_integration.py runs the real CQL and
Cypher against real servers.
"""

import uuid
from collections import defaultdict
from datetime import UTC, datetime, timedelta
from typing import Any

from app import personal
from app.bigdata import columns as columns_module
from app.bigdata import payloads
from app.bigdata.payloads import Exercise, PatientGraph, SessionRecord


def exercise(
    slug: str, checks: tuple[tuple[str, str], ...] = (("knee_valgus", "Knee alignment"),)
) -> Exercise:
    return Exercise(
        id=uuid.uuid4(),
        slug=slug,
        name=slug.replace("-", " ").title(),
        domain="Functional rehabilitation",
        body_area="lower_body",
        target_joints=("hip", "knee"),
        checks=checks,
        camera_view="front",
        is_active=True,
    )


def record(
    slug: str,
    angle: float = 90.0,
    tier: str = "ok",
    *,
    measures: dict | None = None,
    series: bool = True,
    patient_id: uuid.UUID | None = None,
    started_at: datetime | None = None,
    feedback: tuple[tuple[str, str], ...] = (),
    form_score: int | None = 100,
) -> SessionRecord:
    """An ended session of one repetition, built without any database."""
    frames = [[angle] * len(personal.CHANNELS) for _ in range(10)]
    encoded = tuple(tuple(c) for c in personal.encode(*personal.series_of(frames)))
    started_at = started_at or datetime.now(UTC)
    rep = payloads.Repetition(
        id=uuid.uuid4(),
        set_number=1,
        rep_number=1,
        started_ms=0,
        ended_ms=2000,
        tier=tier,
        measures=measures or {"knee_valgus": 3.0},
        feedback=feedback,
        correct_probability=None,
        model_version=None,
        reference_distance=None,
        created_at=started_at,
        series=encoded if series else None,
    )
    return SessionRecord(
        id=uuid.uuid4(),
        patient_id=patient_id or uuid.uuid4(),
        physiotherapist_id=None,
        exercise=exercise(slug),
        status="completed",
        started_at=started_at,
        ended_at=started_at + timedelta(minutes=1),
        sets=1,
        reps=1,
        difficulty="medium",
        totals={"repetitions": 1, "ok": 0, "info": 0, "amber": 0, "red": 0, tier: 1},
        form_score=form_score,
        scored_repetitions=1,
        scoring_version="rules-1",
        flag_reasons=(),
        pain_before=None,
        pain_after=None,
        repetitions=(rep,),
    )


class FakeColumns:
    def __init__(self) -> None:
        self.repetitions: dict[tuple, dict[str, Any]] = {}
        self.sessions: dict[tuple, dict[str, Any]] = {}
        self.cells: dict[uuid.UUID, dict[tuple[str, int], float]] = defaultdict(dict)

    def ping(self) -> dict[str, Any]:
        return {"release_version": "fake", "keyspace": "physioai"}

    def write_session(self, record: SessionRecord) -> int:
        names = (
            "patient_id exercise_slug session_started_at session_id set_number rep_number repetition_id "
            "tier duration_ms measures correct_probability reference_distance"
        ).split()
        for row in columns_module.repetition_rows(record):
            entry = dict(zip(names, row, strict=True))
            # The primary key, as Cassandra would upsert on it.
            self.repetitions[row[:6]] = entry
        session = columns_module.session_row(record)
        self.sessions[session[:4]] = dict(
            zip(
                "patient_id month started_at session_id exercise_slug status form_score repetitions "
                "amber red pain_before pain_after".split(),
                session,
                strict=True,
            )
        )
        for repetition_id, cells in columns_module.angle_rows(record).items():
            for _, channel, step, degrees in cells:
                self.cells[repetition_id][(channel, step)] = degrees
        return len(self.repetitions)

    def trend(self, patient_id: uuid.UUID, exercise_slug: str, *, sessions: int = 20) -> list[dict[str, Any]]:
        rows = [
            row
            for row in self.repetitions.values()
            if row["patient_id"] == patient_id and row["exercise_slug"] == exercise_slug
        ]
        # The table's clustering order: newest session first, then set and rep.
        rows.sort(
            key=lambda r: (
                -r["session_started_at"].timestamp(),
                str(r["session_id"]),
                r["set_number"],
                r["rep_number"],
            )
        )
        return columns_module.summarise(rows, sessions)

    def month(self, patient_id: uuid.UUID, month: str) -> list[dict[str, Any]]:
        found = [s for s in self.sessions.values() if s["patient_id"] == patient_id and s["month"] == month]
        found.sort(key=lambda s: s["started_at"], reverse=True)
        return [{**s, "session_id": str(s["session_id"])} for s in found]

    def angles(self, repetition_id: uuid.UUID) -> dict[str, list[float | None]]:
        by_channel: dict[str, list[float | None]] = {}
        for (channel, step), degrees in sorted(self.cells.get(repetition_id, {}).items()):
            by_channel.setdefault(channel, [None] * 32)[step] = degrees
        return by_channel


class FakeGraph:
    def __init__(self) -> None:
        self.exercises: dict[str, Exercise] = {}
        self.patients: dict[uuid.UUID, PatientGraph] = {}

    def ping(self) -> dict[str, Any]:
        return {"nodes": len(self.exercises) + len(self.patients), "relationships": 0}

    def write_exercise(self, exercise: Exercise) -> None:
        self.exercises[exercise.slug] = exercise

    def write_patient(self, graph: PatientGraph) -> None:
        self.patients[graph.patient_id] = graph

    def recommendations(self, patient_id: uuid.UUID, *, limit: int = 5) -> dict[str, list[dict[str, Any]]]:
        """The content-based half, worked out the same way the Cypher does:
        exercises not prescribed that practise a check the patient struggles with."""
        me = self.patients.get(patient_id)
        if me is None:
            return {"from_similar_patients": [], "practise_your_checks": []}
        prescribed = {rx.exercise_slug for rx in me.prescribed}
        weights = {s.check: s.repetitions for s in me.struggles}
        found = []
        for exercise in self.exercises.values():
            checks = [key for key, _ in exercise.checks if key in weights]
            if checks and exercise.slug not in prescribed and exercise.is_active:
                found.append(
                    {
                        "slug": exercise.slug,
                        "name": exercise.name,
                        "checks": checks,
                        "weight": sum(weights[c] for c in checks),
                    }
                )
        found.sort(key=lambda e: (-e["weight"], e["slug"]))
        return {"from_similar_patients": [], "practise_your_checks": found[:limit]}

    def caseload(self, physio_id: uuid.UUID) -> list[dict[str, Any]]:
        totals: dict[str, dict[str, Any]] = {}
        for graph in self.patients.values():
            if graph.physiotherapist_id != physio_id:
                continue
            for s in graph.struggles:
                entry = totals.setdefault(
                    s.check, {"check": s.check, "label": s.label, "patients": 0, "repetitions": 0, "red": 0}
                )
                entry["patients"] += 1
                entry["repetitions"] += s.repetitions
                entry["red"] += s.red
        return sorted(totals.values(), key=lambda e: (-e["patients"], -e["repetitions"], e["check"]))


class BrokenStore:
    """A store that is down: every call fails."""

    def __getattr__(self, name: str) -> Any:
        def fail(*args: Any, **kwargs: Any) -> Any:
            raise ConnectionError("connection refused")

        return fail
