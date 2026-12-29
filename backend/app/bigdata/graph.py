"""The graph store (Neo4j): how people, exercises, joints and mistakes connect.

    (:Physiotherapist)-[:TREATS]->(:Patient)
    (:Patient)-[:PRESCRIBED {sets, reps}]->(:Exercise)
    (:Patient)-[:PERFORMED {sessions, avg_score, best_score, last_at}]->(:Exercise)
    (:Patient)-[:STRUGGLES_WITH {repetitions, red}]->(:Check)
    (:Exercise)-[:TARGETS]->(:Joint)
    (:Exercise)-[:CHECKS]->(:Check)

Questions that would be chains of self-joins in SQL are a short path here:
"which exercises did patients who make the same mistakes as this one do
well at?" walks patient -> check <- peer -> exercise.

A patient node holds the patient's id only. Names stay in PostgreSQL, so the
graph can be explored (for example in the Neo4j browser) without showing
who anyone is.

A patient's relationships are rebuilt in full every time they are written,
from what PostgreSQL holds, so writing the same patient twice gives the
same graph.
"""

import uuid
from typing import Any

from app.bigdata.payloads import Exercise, PatientGraph

CONSTRAINTS = (
    "CREATE CONSTRAINT patient_id IF NOT EXISTS FOR (n:Patient) REQUIRE n.id IS UNIQUE",
    "CREATE CONSTRAINT physio_id IF NOT EXISTS FOR (n:Physiotherapist) REQUIRE n.id IS UNIQUE",
    "CREATE CONSTRAINT exercise_slug IF NOT EXISTS FOR (n:Exercise) REQUIRE n.slug IS UNIQUE",
    "CREATE CONSTRAINT joint_name IF NOT EXISTS FOR (n:Joint) REQUIRE n.name IS UNIQUE",
    "CREATE CONSTRAINT check_key IF NOT EXISTS FOR (n:Check) REQUIRE n.key IS UNIQUE",
)

WRITE_EXERCISE = """
MERGE (e:Exercise {slug: $slug})
SET e.name = $name, e.domain = $domain, e.body_area = $body_area, e.is_active = $is_active
WITH e
OPTIONAL MATCH (e)-[old:TARGETS|CHECKS]->()
DELETE old
WITH DISTINCT e
FOREACH (joint IN $joints |
    MERGE (j:Joint {name: joint})
    MERGE (e)-[:TARGETS]->(j))
FOREACH (check IN $checks |
    MERGE (c:Check {key: check.key})
    SET c.label = check.label
    MERGE (e)-[:CHECKS]->(c))
"""

CLEAR_PATIENT = """
MERGE (p:Patient {id: $patient_id})
WITH p
OPTIONAL MATCH (p)-[out:PRESCRIBED|PERFORMED|STRUGGLES_WITH]->()
DELETE out
WITH DISTINCT p
OPTIONAL MATCH (p)<-[treats:TREATS]-()
DELETE treats
"""

WRITE_PHYSIO = """
MATCH (p:Patient {id: $patient_id})
MERGE (d:Physiotherapist {id: $physio_id})
SET d.name = $physio_name
MERGE (d)-[:TREATS]->(p)
"""

WRITE_PRESCRIBED = """
MATCH (p:Patient {id: $patient_id})
UNWIND $prescribed AS rx
MERGE (e:Exercise {slug: rx.exercise_slug})
MERGE (p)-[r:PRESCRIBED]->(e)
SET r.sets = rx.sets, r.reps = rx.reps
"""

WRITE_PERFORMED = """
MATCH (p:Patient {id: $patient_id})
UNWIND $performance AS perf
MERGE (e:Exercise {slug: perf.exercise_slug})
MERGE (p)-[r:PERFORMED]->(e)
SET r.sessions = perf.sessions, r.scored_sessions = perf.scored_sessions,
    r.avg_score = perf.avg_score, r.best_score = perf.best_score, r.last_at = perf.last_at
"""

WRITE_STRUGGLES = """
MATCH (p:Patient {id: $patient_id})
UNWIND $struggles AS s
MERGE (c:Check {key: s.check})
ON CREATE SET c.label = s.label
MERGE (p)-[r:STRUGGLES_WITH]->(c)
SET r.repetitions = s.repetitions, r.red = s.red
"""

# Collaborative: what peers who struggle with the same checks did well at.
RECOMMEND_FROM_PEERS = """
MATCH (me:Patient {id: $patient_id})-[:STRUGGLES_WITH]->(c:Check)<-[:STRUGGLES_WITH]-(peer:Patient)
WHERE peer <> me
WITH me, peer, collect(DISTINCT c.key) AS shared
MATCH (peer)-[perf:PERFORMED]->(e:Exercise)
WHERE perf.avg_score IS NOT NULL AND perf.avg_score >= $good_score
  AND coalesce(e.is_active, true)
  AND NOT (me)-[:PRESCRIBED]->(e)
WITH e, count(DISTINCT peer) AS peers, avg(perf.avg_score) AS peer_avg, sum(size(shared)) AS support,
     reduce(acc = [], keys IN collect(shared) | acc + [k IN keys WHERE NOT k IN acc]) AS checks
RETURN e.slug AS slug, e.name AS name, peers, round(peer_avg, 1) AS peer_avg_score, support, checks
ORDER BY support DESC, peer_avg_score DESC, slug
LIMIT $limit
"""

# Content-based: exercises that practise the very checks the patient gets wrong.
RECOMMEND_BY_CHECKS = """
MATCH (me:Patient {id: $patient_id})-[s:STRUGGLES_WITH]->(c:Check)<-[:CHECKS]-(e:Exercise)
WHERE coalesce(e.is_active, true) AND NOT (me)-[:PRESCRIBED]->(e)
WITH e, collect(c.key) AS checks, sum(s.repetitions) AS weight
RETURN e.slug AS slug, e.name AS name, checks, weight
ORDER BY weight DESC, slug
LIMIT $limit
"""

CASELOAD = """
MATCH (:Physiotherapist {id: $physio_id})-[:TREATS]->(p:Patient)-[s:STRUGGLES_WITH]->(c:Check)
RETURN c.key AS check, c.label AS label, count(DISTINCT p) AS patients,
       sum(s.repetitions) AS repetitions, sum(s.red) AS red
ORDER BY patients DESC, repetitions DESC, check
"""

COUNTS = """
CALL () { MATCH (n) RETURN count(n) AS nodes }
CALL () { MATCH ()-[r]->() RETURN count(r) AS relationships }
RETURN nodes, relationships
"""

# A peer has to average at least this for their exercise to be suggested.
GOOD_SCORE = 70


def _graph_params(graph: PatientGraph) -> dict[str, Any]:
    return {
        "patient_id": str(graph.patient_id),
        "physio_id": str(graph.physiotherapist_id) if graph.physiotherapist_id else None,
        "physio_name": graph.physiotherapist_name,
        "prescribed": [
            {"exercise_slug": rx.exercise_slug, "sets": rx.sets, "reps": rx.reps} for rx in graph.prescribed
        ],
        "performance": [
            {
                "exercise_slug": perf.exercise_slug,
                "sessions": perf.sessions,
                "scored_sessions": perf.scored_sessions,
                "avg_score": perf.avg_score,
                "best_score": perf.best_score,
                "last_at": perf.last_at,
            }
            for perf in graph.performance
        ],
        "struggles": [
            {"check": s.check, "label": s.label, "repetitions": s.repetitions, "red": s.red}
            for s in graph.struggles
        ],
    }


class GraphStore:
    def __init__(self, driver: Any, database: str = "neo4j") -> None:
        self.driver = driver
        self.database = database

    @classmethod
    def from_settings(cls, settings: Any) -> "GraphStore":
        from neo4j import GraphDatabase

        driver = GraphDatabase.driver(
            settings.neo4j_url,
            auth=(settings.neo4j_user, settings.neo4j_password),
            connection_timeout=3,
            max_transaction_retry_time=5,
        )
        store = cls(driver)
        store.ensure_schema()
        return store

    def _run(self, cypher: str, **params: Any) -> list[dict[str, Any]]:
        records, _, _ = self.driver.execute_query(cypher, params, database_=self.database)
        return [record.data() for record in records]

    def ensure_schema(self) -> None:
        for statement in CONSTRAINTS:
            self._run(statement)

    def ping(self) -> dict[str, Any]:
        return self._run(COUNTS)[0]

    def write_exercise(self, exercise: Exercise) -> None:
        self._run(
            WRITE_EXERCISE,
            slug=exercise.slug,
            name=exercise.name,
            domain=exercise.domain,
            body_area=exercise.body_area,
            is_active=exercise.is_active,
            joints=list(exercise.target_joints),
            checks=[{"key": key, "label": label} for key, label in exercise.checks],
        )

    def write_patient(self, graph: PatientGraph) -> None:
        params = _graph_params(graph)

        def work(tx: Any) -> None:
            tx.run(CLEAR_PATIENT, params).consume()
            if params["physio_id"]:
                tx.run(WRITE_PHYSIO, params).consume()
            tx.run(WRITE_PRESCRIBED, params).consume()
            tx.run(WRITE_PERFORMED, params).consume()
            tx.run(WRITE_STRUGGLES, params).consume()

        # One transaction: nobody ever reads a patient half rewritten.
        with self.driver.session(database=self.database) as session:
            session.execute_write(work)

    def recommendations(self, patient_id: uuid.UUID, *, limit: int = 5) -> dict[str, list[dict[str, Any]]]:
        return {
            "from_similar_patients": self._run(
                RECOMMEND_FROM_PEERS, patient_id=str(patient_id), good_score=GOOD_SCORE, limit=limit
            ),
            "practise_your_checks": self._run(RECOMMEND_BY_CHECKS, patient_id=str(patient_id), limit=limit),
        }

    def caseload(self, physio_id: uuid.UUID) -> list[dict[str, Any]]:
        return self._run(CASELOAD, physio_id=str(physio_id))
