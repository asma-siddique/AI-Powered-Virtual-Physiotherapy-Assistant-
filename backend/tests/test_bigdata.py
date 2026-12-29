"""The big-data stores: what a session sends to each of them, what each one
answers, who may ask, and that a store being down never touches a patient's
request."""

import json
import uuid
from datetime import UTC, datetime
from types import SimpleNamespace

import pytest
from sqlalchemy import func, select

from app import personal
from app.bigdata import hub, payloads, stores, sync, synthetic
from app.bigdata.documents import DocumentStore
from app.bigdata.kv import KeyValueStore
from app.bigdata.objects import BRONZE_SESSIONS, ObjectStore
from app.bigdata.vectors import MEASURES, SHAPE, SHAPE_SIZE, VectorStore
from app.config import get_settings
from app.models import ExerciseSession, Role, SessionRepetition
from tests.bigdata_fakes import BrokenStore, FakeColumns, FakeGraph
from tests.bigdata_fakes import record as make_record
from tests.conftest import bearer, sign_in
from tests.test_repetitions import Arm
from tests.test_sessions import SESSIONS

LAKE, REPORTS, MODELS = "test-lake", "test-reports", "test-models"


@pytest.fixture
def bigdata(monkeypatch):
    import boto3
    import fakeredis
    import mongomock
    from moto import mock_aws
    from qdrant_client import QdrantClient

    settings = get_settings()
    monkeypatch.setattr(settings, "bigdata_enabled", True)
    monkeypatch.setattr(settings, "bigdata_inline", True)
    with mock_aws():
        objects = ObjectStore(
            boto3.client("s3", region_name="us-east-1"), lake=LAKE, reports=REPORTS, models=MODELS
        )
        objects.ensure_buckets()
        vectors = VectorStore(QdrantClient(":memory:"))
        vectors.ensure_collection()
        found = SimpleNamespace(
            objects=objects,
            kv=KeyValueStore(fakeredis.FakeRedis(decode_responses=True)),
            columns=FakeColumns(),
            graph=FakeGraph(),
            documents=DocumentStore(mongomock.MongoClient(tz_aware=True)["physioai"]),
            vectors=vectors,
        )
        for name in stores.NAMES:
            stores.override(name, getattr(found, name))
        yield found
    stores.reset()


@pytest.fixture
def arm(bigdata, client, make) -> Arm:
    # After `bigdata`, so the session's start is sent to the stores too.
    return Arm(client, make)


def end(arm: Arm) -> dict:
    response = arm.client.post(f"{SESSIONS}/{arm.session_id}/end", headers=arm.headers)
    assert response.status_code == 200, response.text
    return response.json()


def lake_keys(objects: ObjectStore) -> list[str]:
    return [item.key for item in objects.list(LAKE, BRONZE_SESSIONS + "/")]


def today() -> str:
    return datetime.now(UTC).date().isoformat()


# --- A session, from start to end ------------------------------------------------


def test_a_session_under_way_is_live_for_its_physiotherapist(bigdata, arm):
    live = arm.client.get("/api/v1/physio/live-sessions", headers=arm.physio_headers).json()
    assert [(e["session_id"], e["counted"], e["status"]) for e in live] == [(arm.session_id, 0, "active")]
    assert live[0]["patient_name"] == arm.patient.full_name
    assert live[0]["exercise_slug"] == "arm-abduction"

    arm.rep(1)
    arm.rep(2, trunk_lean=12.0)  # AMBER
    live = arm.client.get("/api/v1/physio/live-sessions", headers=arm.physio_headers).json()
    assert (live[0]["counted"], live[0]["ok"], live[0]["amber"], live[0]["last_tier"]) == (2, 1, 1, "amber")


def test_a_red_repetition_shows_the_session_as_paused(bigdata, arm):
    arm.rep(1, trunk_lean=25.0)
    live = bigdata.kv.live_for(arm.physio.id)
    assert (live[0]["status"], live[0]["red"]) == ("paused", 1)


def test_another_physiotherapist_does_not_see_the_session(bigdata, arm, make, client):
    colleague = make.account(Role.physiotherapist)
    live = client.get("/api/v1/physio/live-sessions", headers=bearer(sign_in(client, colleague)))
    assert live.json() == []


def test_an_ended_session_reaches_every_store(bigdata, arm, db):
    arm.rep(1)
    arm.rep(2, trunk_lean=12.0)  # AMBER: trunk lean
    arm.rep(3, elbow_bend=25.0)  # AMBER: elbow
    end(arm)
    stored = db.get(ExerciseSession, uuid.UUID(arm.session_id))

    # Object store: one raw JSON document in the lake, partitioned by day.
    (key,) = lake_keys(bigdata.objects)
    assert key == f"{BRONZE_SESSIONS}/day={today()}/{arm.session_id}.json"
    raw = bigdata.objects.get_json(LAKE, key)
    assert [r["tier"] for r in raw["repetitions"]] == ["ok", "amber", "amber"]
    assert raw["form_score"] == stored.form_score is not None

    # Document store: the same session, repetitions nested.
    document = bigdata.documents.session(uuid.UUID(arm.session_id))
    assert document["exercise"]["slug"] == "arm-abduction"
    assert document["totals"] == {"repetitions": 3, "ok": 1, "info": 0, "amber": 2, "red": 0}
    assert document["repetitions"][1]["feedback"] == [{"check": "trunk_lean", "tier": "amber"}]

    # Column family: a row per repetition in the (patient, exercise) partition.
    rows = [r for r in bigdata.columns.repetitions.values() if r["session_id"] == uuid.UUID(arm.session_id)]
    assert sorted((r["set_number"], r["rep_number"], r["tier"]) for r in rows) == [
        (1, 1, "ok"),
        (1, 2, "amber"),
        (1, 3, "amber"),
    ]
    assert {r["patient_id"] for r in rows} == {arm.patient.id}

    # Vector store: a point per repetition.
    assert bigdata.vectors.ping() == {"repetitions": 3}

    # Graph: the patient, their physiotherapist and what they struggle with.
    graph = bigdata.graph.patients[arm.patient.id]
    assert graph.physiotherapist_id == arm.physio.id
    assert {(s.check, s.repetitions) for s in graph.struggles} == {("trunk_lean", 1), ("elbow_bend", 1)}
    assert [p.exercise_slug for p in graph.performance] == ["arm-abduction"]
    assert "arm-abduction" in bigdata.graph.exercises

    # Key-value: no longer live; the day's counters went up.
    assert bigdata.kv.live_for(arm.physio.id) == []
    counters = bigdata.kv.day_metrics(today())
    assert counters["sessions_started"] == 1
    assert counters["sessions_completed"] == 1
    assert counters["repetitions"] == 3
    assert counters["active_patients"] == 1


def test_ending_twice_sends_the_session_once(bigdata, arm):
    arm.rep(1)
    end(arm)
    end(arm)
    assert len(lake_keys(bigdata.objects)) == 1
    assert bigdata.kv.day_metrics(today())["sessions_completed"] == 1


def test_a_session_left_open_is_sent_as_abandoned_when_the_next_one_starts(bigdata, arm):
    first = arm.session_id
    arm.rep(1)
    arm.session_id = arm.begin()
    assert bigdata.documents.session(uuid.UUID(first))["status"] == "abandoned"
    assert [e["session_id"] for e in bigdata.kv.live_for(arm.physio.id)] == [arm.session_id]


# --- What each store answers ---------------------------------------------------


def finished(arm: Arm) -> Arm:
    arm.rep(1)
    arm.rep(2, trunk_lean=12.0)
    end(arm)
    return arm


def test_the_session_document_is_served_to_its_physiotherapist(bigdata, arm):
    finished(arm)
    response = arm.client.get(
        f"/api/v1/physio/sessions/{arm.session_id}/document", headers=arm.physio_headers
    )
    assert response.status_code == 200, response.text
    assert response.json()["_id"] == arm.session_id
    assert len(response.json()["repetitions"]) == 2


def test_the_breakdown_counts_mistakes_across_nested_repetitions(bigdata, arm):
    finished(arm)
    response = arm.client.get(
        f"/api/v1/physio/patients/{arm.patient.id}/insights/breakdown", headers=arm.physio_headers
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert [(e["exercise_slug"], e["sessions"], e["repetitions"], e["amber"]) for e in body["exercises"]] == [
        ("arm-abduction", 1, 2, 1)
    ]
    assert body["mistakes"] == [
        {"exercise": "arm-abduction", "check": "trunk_lean", "tier": "amber", "repetitions": 1}
    ]


def test_the_trend_is_one_entry_per_session_oldest_first(bigdata, arm):
    finished(arm)
    arm.session_id = arm.begin()
    arm.rep(1, trunk_lean=4.0)
    end(arm)
    response = arm.client.get(
        f"/api/v1/physio/patients/{arm.patient.id}/insights/trend",
        params={"exercise": "arm-abduction"},
        headers=arm.physio_headers,
    )
    assert response.status_code == 200, response.text
    sessions = response.json()["sessions"]
    assert [s["repetitions"] for s in sessions] == [2, 1]
    assert sessions[0]["tiers"]["amber"] == 1
    assert sessions[1]["mean_measures"] == {"elbow_bend": 2.0, "trunk_lean": 4.0}


def test_similar_repetitions_never_name_another_patient(bigdata, arm):
    finished(arm)
    # Someone else's repetition of the same exercise, measured exactly alike.
    stranger = make_record(
        "arm-abduction", 0.0, tier="amber", measures={"trunk_lean": 12.0, "elbow_bend": 2.0}, series=False
    )
    bigdata.vectors.write_session(stranger)
    amber = next(
        r for r in bigdata.documents.session(uuid.UUID(arm.session_id))["repetitions"] if r["tier"] == "amber"
    )
    response = arm.client.get(
        f"/api/v1/physio/repetitions/{amber['repetition_id']}/similar", headers=arm.physio_headers
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["compared_by"] == MEASURES
    first, second = body["neighbours"]
    assert (first["same_patient"], first["session_id"], first["distance_degrees"]) == (False, None, 0.0)
    assert (second["same_patient"], second["session_id"], second["tier"]) == (True, arm.session_id, "ok")
    assert body["neighbours_judged_good"] == 0.5


def test_recommendations_suggest_exercises_that_practise_the_checks_gone_wrong(bigdata, arm, make):
    finished(arm)
    posture = make.exercise("Wall Posture", checks=[{**_trunk(), "key": "trunk_lean"}])
    bigdata.graph.write_exercise(payloads.exercise_of(posture))
    response = arm.client.get(
        f"/api/v1/physio/patients/{arm.patient.id}/insights/recommendations", headers=arm.physio_headers
    )
    assert response.status_code == 200, response.text
    assert [e["slug"] for e in response.json()["practise_your_checks"]] == ["wall-posture"]


def _trunk() -> dict:
    from tests.test_repetitions import TRUNK

    return TRUNK


def test_the_caseload_counts_patients_per_check(bigdata, arm):
    finished(arm)
    response = arm.client.get("/api/v1/physio/insights/caseload", headers=arm.physio_headers)
    assert response.json() == [
        {"check": "trunk_lean", "label": "Trunk lean", "patients": 1, "repetitions": 1, "red": 0}
    ]


def test_an_exported_report_is_archived_and_can_be_downloaded(bigdata, arm):
    finished(arm)
    exported = arm.client.get(f"/api/v1/physio/patients/{arm.patient.id}/report", headers=arm.physio_headers)
    assert exported.status_code == 200, exported.text
    archive = arm.client.get(
        f"/api/v1/physio/patients/{arm.patient.id}/reports/archive", headers=arm.physio_headers
    ).json()
    assert len(archive) == 1
    assert archive[0]["key"].startswith(f"{arm.patient.id}/")
    assert archive[0]["size"] == len(exported.content)
    assert REPORTS in archive[0]["download_url"]
    stored = bigdata.objects.client.get_object(Bucket=REPORTS, Key=archive[0]["key"])["Body"].read()
    assert stored == exported.content


def test_a_registered_models_weights_go_to_the_object_store(bigdata):
    hub.model_registered("rehab-cnn-test", "ab" * 32, b"weights")
    assert bigdata.objects.get_model("rehab-cnn-test", "ab" * 32) == b"weights"


def test_analytics_are_served_once_the_spark_job_has_written_them(bigdata, arm):
    path = f"/api/v1/physio/patients/{arm.patient.id}/insights/analytics"
    assert arm.client.get(path, headers=arm.physio_headers).status_code == 404
    bigdata.kv.put_analytics(str(arm.patient.id), {"sessions_30d": 4, "avg_score_30d": 81.5})
    assert arm.client.get(path, headers=arm.physio_headers).json() == {
        "sessions_30d": 4,
        "avg_score_30d": 81.5,
    }


# --- Who may ask ---------------------------------------------------------------


def test_nothing_about_another_physiotherapists_patient_is_found(bigdata, arm, client, make):
    finished(arm)
    colleague = bearer(sign_in(client, make.account(Role.physiotherapist)))
    repetition = bigdata.documents.session(uuid.UUID(arm.session_id))["repetitions"][0]["repetition_id"]
    for path in (
        f"/api/v1/physio/sessions/{arm.session_id}/document",
        f"/api/v1/physio/repetitions/{repetition}/similar",
        f"/api/v1/physio/repetitions/{repetition}/angles",
        f"/api/v1/physio/patients/{arm.patient.id}/insights/trend?exercise=arm-abduction",
        f"/api/v1/physio/patients/{arm.patient.id}/insights/breakdown",
        f"/api/v1/physio/patients/{arm.patient.id}/insights/recommendations",
        f"/api/v1/physio/patients/{arm.patient.id}/insights/analytics",
        f"/api/v1/physio/patients/{arm.patient.id}/reports/archive",
    ):
        assert client.get(path, headers=colleague).status_code == 404, path


def test_patients_cannot_use_the_insights(bigdata, arm):
    finished(arm)
    response = arm.client.get(f"/api/v1/physio/sessions/{arm.session_id}/document", headers=arm.headers)
    assert response.status_code == 403


def test_only_admins_see_the_status_of_the_stores(bigdata, arm, client, make):
    assert client.get("/api/v1/admin/bigdata/status", headers=arm.physio_headers).status_code == 403
    admin = bearer(sign_in(client, make.account(Role.admin)))
    body = client.get("/api/v1/admin/bigdata/status", headers=admin).json()
    assert body["enabled"] is True
    assert [(s["store"], s["ok"]) for s in body["stores"]] == [(name, True) for name in stores.NAMES]
    assert body["today"]["sessions_started"] == 1


# --- When the stores are off or down -------------------------------------------


def test_with_the_stores_switched_off_nothing_is_sent(bigdata, arm, monkeypatch):
    monkeypatch.setattr(get_settings(), "bigdata_enabled", False)
    arm.rep(1)
    end(arm)
    assert lake_keys(bigdata.objects) == []
    assert bigdata.documents.ping()["sessions"] == 0
    response = arm.client.get(
        f"/api/v1/physio/sessions/{arm.session_id}/document", headers=arm.physio_headers
    )
    assert (response.status_code, response.json()["detail"]["code"]) == (503, "bigdata_disabled")


def test_a_store_that_is_down_never_fails_the_patients_request(bigdata, arm, client, make):
    stores.override(stores.COLUMNS, BrokenStore())
    stores.override(stores.KV, BrokenStore())
    arm.rep(1)
    ended = end(arm)
    assert ended["status"] == "completed"
    # The other stores still got the session.
    assert len(lake_keys(bigdata.objects)) == 1
    assert bigdata.documents.session(uuid.UUID(arm.session_id)) is not None
    # And the failure is on the status page.
    admin = bearer(sign_in(client, make.account(Role.admin)))
    status = {
        s["store"]: s for s in client.get("/api/v1/admin/bigdata/status", headers=admin).json()["stores"]
    }
    assert status["columns"]["ok"] is False
    assert "connection refused" in status["columns"]["last_error"]
    assert status["documents"]["ok"] is True
    # Asking the store that is down is a clear 503, not a crash.
    response = client.get(
        f"/api/v1/physio/patients/{arm.patient.id}/insights/trend?exercise=arm-abduction",
        headers=arm.physio_headers,
    )
    assert (response.status_code, response.json()["detail"]["code"]) == (503, "store_unavailable")


def test_a_store_that_failed_is_left_alone_until_the_retry_time(monkeypatch):
    calls = []

    def connect(settings):
        calls.append(1)
        raise ConnectionError("down")

    monkeypatch.setattr(stores, "_factories", lambda: dict.fromkeys(stores.NAMES, connect))
    monkeypatch.setattr(get_settings(), "bigdata_retry_after_seconds", 3600)
    stores.reset()
    try:
        for _ in range(3):
            with pytest.raises(stores.StoreUnavailable):
                stores.get(stores.GRAPH)
        assert len(calls) == 1
    finally:
        stores.reset()


# --- Vectors by movement, synthetic data and the full copy ---------------------


def test_repetitions_with_a_movement_are_compared_by_their_whole_shape(bigdata):
    near = make_record("squats", 90.0)
    nearer = make_record("squats", 91.0, tier="amber")
    far = make_record("squats", 150.0)
    elsewhere = make_record("lunges", 90.0)
    for each in (near, nearer, far, elsewhere):
        bigdata.vectors.write_session(each)
    found = bigdata.vectors.similar(near.repetitions[0].id, patient_id=near.patient_id, limit=2)
    assert found["compared_by"] == SHAPE
    assert [n["repetition_id"] for n in found["neighbours"]] == [
        str(nearer.repetitions[0].id),
        str(far.repetitions[0].id),
    ]
    assert found["neighbours"][0]["distance_degrees"] < found["neighbours"][1]["distance_degrees"]
    assert found["neighbours_judged_good"] == 0.5
    point = bigdata.vectors.client.retrieve(
        "repetitions", ids=[str(near.repetitions[0].id)], with_vectors=True
    )
    assert len(point[0].vector[SHAPE]) == SHAPE_SIZE


def test_the_wide_row_holds_each_measured_angle(bigdata):
    record = make_record("squats", 90.0)
    bigdata.columns.write_session(record)
    angles = bigdata.columns.angles(record.repetitions[0].id)
    assert set(angles) == set(personal.CHANNELS)
    assert angles["left_knee"] == [90.0] * personal.STEPS


def test_synthetic_data_then_a_full_copy_fills_every_store(bigdata, make, db, monkeypatch):
    physio = make.account(Role.physiotherapist)
    make.exercise("Squats")
    monkeypatch.setattr(get_settings(), "seed_physio_email", physio.email)
    made = synthetic.generate(db, patients=3, days=6, seed=1, tag="t", echo=lambda _: None)
    assert made["patients"] == 3
    sessions = db.execute(select(func.count()).select_from(ExerciseSession)).scalar_one()
    repetitions = db.execute(select(func.count()).select_from(SessionRepetition)).scalar_one()
    assert (made["sessions"], made["repetitions"]) == (sessions, repetitions)
    assert sessions > 0
    with_series = db.execute(
        select(func.count()).select_from(SessionRepetition).where(SessionRepetition.series.is_not(None))
    ).scalar_one()
    assert 0 < with_series <= sessions * personal.STORED_SERIES

    outcome = sync.run(db, echo=lambda _: None)
    assert outcome[("objects", "failed")] == outcome[("documents", "failed")] == 0
    assert len(lake_keys(bigdata.objects)) == sessions
    assert bigdata.documents.ping()["sessions"] == sessions
    assert bigdata.vectors.ping()["repetitions"] == repetitions
    assert len(bigdata.graph.patients) == 3
    # Running it again changes nothing.
    sync.run(db, echo=lambda _: None)
    assert bigdata.documents.ping()["sessions"] == sessions
    assert len(bigdata.columns.repetitions) == repetitions

    # A second run with the same tag adds nobody.
    again = synthetic.generate(db, patients=3, days=6, seed=1, tag="t", echo=lambda _: None)
    assert again["patients"] == 0


def test_the_lake_document_is_plain_json(bigdata):
    record = make_record("squats", 90.0)
    key = bigdata.objects.put_session(record)
    body = bigdata.objects.client.get_object(Bucket=LAKE, Key=key)["Body"].read()
    parsed = json.loads(body)
    assert parsed["started_at"] == record.started_at.isoformat()
    assert parsed["repetitions"][0]["has_series"] is True
