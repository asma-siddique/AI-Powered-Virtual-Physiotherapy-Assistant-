"""The analytics job on a small lake in a temporary folder, in Spark's local
mode. Needs Java (any of 8, 11, 17); skipped without it."""

import json
import os
import shutil
from datetime import date, datetime, timedelta

import pytest

pyspark = pytest.importorskip("pyspark")
if not (shutil.which("java") or os.environ.get("JAVA_HOME")):
    pytest.skip("Spark needs Java", allow_module_level=True)

from physio_analytics import session_analytics as job  # noqa: E402

AS_OF = date(2026, 11, 29)
ALICE, BOB = "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"


def rep(n: int, tier: str, **measures):
    feedback = [{"check": key, "tier": tier} for key in measures if tier != "ok"]
    return {
        "repetition_id": f"rep-{n}",
        "set": 1,
        "rep": n,
        "started_ms": n * 3000,
        "ended_ms": n * 3000 + 2500,
        "duration_ms": 2500,
        "tier": tier,
        "measures": measures,
        "feedback": feedback,
        "correct_probability": None,
        "model_version": None,
        "reference_distance": None,
        "created_at": "2026-11-01T10:00:00+00:00",
        "has_series": n == 1,
    }


def session(sid: str, patient: str, days_ago: int, score: int | None, reps: list, exercise: str = "squats"):
    started = datetime(2026, 11, 29, 9, 0) - timedelta(days=days_ago)
    tiers = [r["tier"] for r in reps]
    return {
        "_id": sid,
        "patient_id": patient,
        "physiotherapist_id": "physio-1",
        "exercise": {
            "slug": exercise,
            "name": exercise.title(),
            "body_area": "lower_body",
            "target_joints": [],
        },
        "status": "completed",
        "started_at": started.isoformat() + "+00:00",
        "ended_at": (started + timedelta(minutes=6)).isoformat() + "+00:00",
        "day": started.date().isoformat(),
        "seconds": 360,
        "prescription": {"sets": 1, "reps": len(reps), "difficulty": "medium"},
        "totals": {"repetitions": len(reps), **{t: tiers.count(t) for t in job.TIERS}},
        "form_score": score,
        "scored_repetitions": len(reps),
        "scoring_version": "rules-1",
        "flag_reasons": [],
        "pain": {"before": 4, "after": 3},
        "repetitions": reps,
    }


@pytest.fixture(scope="module")
def spark():
    session_ = (
        job.SparkSession.builder.master("local[2]")
        .appName("physioai-test")
        .config("spark.sql.session.timeZone", "UTC")
        .config("spark.sql.shuffle.partitions", "2")
        .config("spark.ui.enabled", "false")
        .getOrCreate()
    )
    yield session_
    session_.stop()


@pytest.fixture
def lake(tmp_path):
    documents = [
        # Alice: improving squats, struggles with her knees.
        session("a1", ALICE, 50, 40, [rep(1, "amber", knee_valgus=11.0), rep(2, "red", knee_valgus=16.0)]),
        session("a2", ALICE, 20, 70, [rep(1, "amber", knee_valgus=10.5), rep(2, "ok", knee_valgus=2.0)]),
        session("a3", ALICE, 5, 90, [rep(1, "ok", knee_valgus=1.0), rep(2, "info", knee_valgus=6.0)]),
        session("a4", ALICE, 1, 100, [rep(1, "ok", knee_valgus=1.0)], exercise="lunges"),
        # Bob: one session, nothing scored.
        session("b1", BOB, 2, None, []),
    ]
    for document in documents:
        folder = tmp_path / "bronze" / "sessions" / f"day={document['day']}"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / f"{document['_id']}.json").write_text(json.dumps(document), encoding="utf-8")
    # The same session written twice (a re-sync) is counted once.
    (tmp_path / "bronze" / "sessions" / f"day={documents[0]['day']}" / "a1-copy.json").write_text(
        json.dumps(documents[0]), encoding="utf-8"
    )
    return str(tmp_path)


def gold(spark, lake, name):
    return {tuple(row) for row in spark.read.parquet(f"{lake}/gold/{name}").collect()}


def test_sessions_are_read_once_with_real_timestamps(spark, lake):
    sessions = job.read_sessions(spark, lake)
    assert sessions.count() == 5
    a1 = sessions.where("session_id = 'a1'").first()
    assert a1.started_at.year == 2026 and str(a1.day) == "2026-10-10"
    assert (a1.amber, a1.red, a1.repetitions) == (1, 1, 2)


def test_the_job_writes_every_gold_table(spark, lake):
    job.run(spark, lake, as_of=AS_OF)
    for name in (
        "patient_exercise_daily",
        "check_failure_rates",
        "session_scores_rolling",
        "patient_summary",
    ):
        assert spark.read.parquet(f"{lake}/gold/{name}").count() > 0, name


def test_check_failure_rates_count_amber_and_red_over_what_was_measured(spark, lake):
    tables = job.run(spark, lake, as_of=AS_OF)
    rows = {(r.exercise_slug, r.check_key): r for r in tables["check_failure_rates"].collect()}
    squats = rows[("squats", "knee_valgus")]
    # Six squat repetitions measured the knees; two AMBER and one RED.
    assert (squats.measured, squats.info, squats.amber, squats.red) == (6, 1, 2, 1)
    assert squats.failure_rate == 0.5
    assert rows[("lunges", "knee_valgus")].failure_rate == 0.0


def test_rolling_scores_number_each_patients_sessions_of_an_exercise(spark, lake):
    tables = job.run(spark, lake, as_of=AS_OF)
    alice = [
        (r.session_id, r.session_number, r.rolling_avg_5, r.change_from_previous)
        for r in tables["session_scores_rolling"]
        .where(f"patient_id = '{ALICE}' AND exercise_slug = 'squats'")
        .orderBy("session_number")
        .collect()
    ]
    assert alice == [("a1", 1, 40.0, None), ("a2", 2, 55.0, 30), ("a3", 3, 66.7, 20)]


def test_the_summary_compares_the_last_30_days_with_the_30_before(spark, lake):
    tables = job.run(spark, lake, as_of=AS_OF)
    alice = tables["patient_summary"].where(f"patient_id = '{ALICE}'").first()
    assert (alice.sessions_total, alice.sessions_30d, alice.active_days_30d) == (4, 3, 3)
    assert alice.avg_score_30d == 86.7  # 70, 90, 100
    assert alice.avg_score_prev_30d == 40.0
    assert alice.score_change == 46.7
    assert alice.adherence_30d == 0.1
    assert alice.score_trend_per_week > 0
    assert (alice.weakest_check.check_key, alice.weakest_check.repetitions) == ("knee_valgus", 3)
    assert [e.exercise_slug for e in alice.exercises] == ["lunges", "squats"]

    bob = tables["patient_summary"].where(f"patient_id = '{BOB}'").first()
    assert (bob.sessions_total, bob.avg_score_30d, bob.score_trend_per_week, bob.weakest_check) == (
        1,
        None,
        None,
        None,
    )


def test_daily_totals_are_partitioned_by_exercise(spark, lake):
    job.run(spark, lake, as_of=AS_OF)
    assert {p.name for p in (os.scandir(f"{lake}/gold/patient_exercise_daily")) if p.is_dir()} == {
        "exercise_slug=squats",
        "exercise_slug=lunges",
    }
