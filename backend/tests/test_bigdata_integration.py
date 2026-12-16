"""The big-data stores against the real servers of docker-compose.bigdata.yml:
the real CQL, Cypher, aggregation pipelines, S3 calls and vector search.

Skipped unless BIGDATA_INTEGRATION=1, since they need the servers running:

    docker compose -f docker-compose.bigdata.yml up -d
    BIGDATA_INTEGRATION=1 pytest tests/test_bigdata_integration.py     (Git Bash)

Everything is written to test-only names (a keyspace, a database, buckets
and a collection ending in _test, Redis database 15) and cleaned up, so the
development data in the same servers is never touched.
"""

import os
import urllib.request
import uuid
from datetime import UTC, datetime, timedelta

import pytest

from app.bigdata.columns import ColumnStore
from app.bigdata.documents import DocumentStore
from app.bigdata.graph import GraphStore
from app.bigdata.kv import KeyValueStore
from app.bigdata.objects import ObjectStore
from app.bigdata.payloads import LiveSession, PatientGraph, Performance, Prescription, Struggle
from app.bigdata.vectors import SHAPE, VectorStore
from app.config import get_settings
from tests.bigdata_fakes import exercise, record

pytestmark = pytest.mark.skipif(
    not os.environ.get("BIGDATA_INTEGRATION"), reason="needs the servers of docker-compose.bigdata.yml"
)


@pytest.fixture(scope="module")
def settings():
    return get_settings().model_copy(
        update={
            "s3_lake_bucket": "physioai-lake-test",
            "s3_reports_bucket": "physioai-reports-test",
            "s3_models_bucket": "physioai-models-test",
            "redis_url": get_settings().redis_url.rsplit("/", 1)[0] + "/15",
            "cassandra_keyspace": "physioai_test",
            "mongo_database": "physioai_test",
        }
    )


def test_object_store(settings):
    objects = ObjectStore.from_settings(settings)
    objects.ensure_buckets()
    session = record("squats")
    key = objects.put_session(session)
    assert objects.get_json(settings.s3_lake_bucket, key)["_id"] == str(session.id)
    report = objects.put_report(session.patient_id, datetime.now(UTC), b"%PDF-1.4 test", {"since": "x"})
    with urllib.request.urlopen(objects.report_link(report)) as response:
        assert response.read() == b"%PDF-1.4 test"
    objects.put_model("v-test", "ab" * 32, b"weights")
    assert objects.get_model("v-test", "ab" * 32) == b"weights"
    assert objects.ping()["bronze_sessions"] >= 1


def test_key_value_store(settings):
    kv = KeyValueStore.from_settings(settings)
    kv.client.flushdb()
    physio, patient, session_id = uuid.uuid4(), uuid.uuid4(), uuid.uuid4()
    kv.session_started(
        LiveSession(session_id, patient, physio, "squats", "Squats", datetime.now(UTC), sets=3, reps=10)
    )
    rep = record("squats", tier="amber").repetitions[0]
    kv.repetition_recorded(session_id, rep, paused=False)
    (live,) = kv.live_for(physio)
    assert (live["counted"], live["amber"], live["last_tier"]) == (1, 1, "amber")
    day = kv.day_metrics(datetime.now(UTC).date().isoformat())
    assert (day["sessions_started"], day["repetitions"], day["active_patients"]) == (1, 1, 1)
    kv.put_analytics(str(patient), {"sessions_30d": 3})
    assert kv.analytics_of(patient) == {"sessions_30d": 3}
    kv.client.flushdb()


def test_column_family_store(settings):
    columns = ColumnStore.from_settings(settings)
    patient = uuid.uuid4()
    older = record("squats", patient_id=patient, started_at=datetime.now(UTC) - timedelta(days=1))
    newer = record("squats", patient_id=patient, tier="amber", measures={"knee_valgus": 11.0})
    for session in (newer, older):
        columns.write_session(session)
    columns.write_session(newer)  # an upsert: stored once
    trend = columns.trend(patient, "squats")
    assert [s["session_id"] for s in trend] == [str(older.id), str(newer.id)]
    assert trend[1]["tiers"]["amber"] == 1
    assert trend[1]["mean_measures"] == {"knee_valgus": 11.0}
    month = columns.month(patient, newer.started_at.strftime("%Y-%m"))
    assert str(newer.id) in {s["session_id"] for s in month}
    angles = columns.angles(newer.repetitions[0].id)
    assert angles["left_knee"] == [90.0] * 32
    assert columns.ping()["keyspace"] == "physioai_test"


def test_graph_store(settings):
    graph = GraphStore.from_settings(settings)
    me, peer, physio = uuid.uuid4(), uuid.uuid4(), uuid.uuid4()
    tag = uuid.uuid4().hex[:8]
    squats, wall, steps = f"squats-{tag}", f"wall-sit-{tag}", f"step-ups-{tag}"
    try:
        for slug in (squats, wall, steps):
            graph.write_exercise(exercise(slug, checks=((f"valgus-{tag}", "Knee alignment"),)))
        struggle = (Struggle(f"valgus-{tag}", "Knee alignment", repetitions=7, red=1),)
        graph.write_patient(PatientGraph(me, physio, "Dr Test", (Prescription(squats, 3, 10),), (), struggle))
        graph.write_patient(
            PatientGraph(
                peer,
                physio,
                "Dr Test",
                (Prescription(wall, 3, 10),),
                (Performance(wall, 5, 5, 88.0, 95, datetime.now(UTC)),),
                struggle,
            )
        )
        found = graph.recommendations(me)
        assert [(e["slug"], e["peers"], e["checks"]) for e in found["from_similar_patients"]] == [
            (wall, 1, [f"valgus-{tag}"])
        ]
        # Not squats: it is already prescribed.
        assert {e["slug"] for e in found["practise_your_checks"]} == {wall, steps}
        (load,) = graph.caseload(physio)
        assert (load["check"], load["patients"], load["repetitions"], load["red"]) == (
            f"valgus-{tag}",
            2,
            14,
            2,
        )
        # Writing a patient again replaces their relationships, not adds to them.
        graph.write_patient(PatientGraph(me, physio, "Dr Test", (Prescription(squats, 3, 10),), (), ()))
        assert graph.caseload(physio)[0]["patients"] == 1
    finally:
        graph._run(
            "MATCH (n) WHERE n.id IN $ids OR n.slug IN $slugs OR n.key = $check DETACH DELETE n",
            ids=[str(me), str(peer), str(physio)],
            slugs=[squats, wall, steps],
            check=f"valgus-{tag}",
        )


def test_document_store(settings):
    documents = DocumentStore.from_settings(settings)
    documents.sessions.delete_many({})
    patient = uuid.uuid4()
    for tier in ("ok", "amber"):
        documents.write_session(
            record(
                "squats",
                tier=tier,
                patient_id=patient,
                feedback=((("knee_valgus", "amber"),) if tier == "amber" else ()),
                form_score=100 if tier == "ok" else 50,
            )
        )
    found = documents.breakdown(patient, datetime.now(UTC) - timedelta(days=1))
    assert [(e["exercise_slug"], e["sessions"], e["avg_score"]) for e in found["exercises"]] == [
        ("squats", 2, 75.0)
    ]
    assert found["mistakes"] == [
        {"exercise": "squats", "check": "knee_valgus", "tier": "amber", "repetitions": 1}
    ]
    documents.db.client.drop_database(settings.mongo_database)


def test_vector_store(settings):
    from qdrant_client import QdrantClient

    client = QdrantClient(url=settings.qdrant_url)
    vectors = VectorStore(client, collection="repetitions_test")
    if client.collection_exists("repetitions_test"):
        client.delete_collection("repetitions_test")
    vectors.ensure_collection()
    try:
        near, nearer, far = record("squats", 90.0), record("squats", 92.0), record("squats", 160.0)
        for session in (near, nearer, far, record("lunges", 90.0)):
            vectors.write_session(session)
        found = vectors.similar(near.repetitions[0].id, patient_id=near.patient_id, limit=5)
        assert found["compared_by"] == SHAPE
        assert [n["repetition_id"] for n in found["neighbours"]] == [
            str(nearer.repetitions[0].id),
            str(far.repetitions[0].id),
        ]
    finally:
        client.delete_collection("repetitions_test")
