"""The column-family store (Apache Cassandra): the time series.

Every repetition ever counted is one row, and the joint angles behind a
repetition are dozens of cells more. That grows without end and is always
read the same few ways, which is what a column family is for: each table is
laid out for exactly one question, rows are grouped into partitions by the
partition key and kept sorted inside a partition by the clustering columns,
so each question is one sequential read of one partition.

- repetitions_by_patient_exercise: "how has this patient done at this
  exercise lately?" Partition (patient, exercise); newest session first.
- sessions_by_patient_month: "what did this patient do this month?"
  Partition (patient, month): a bucket per month keeps partitions bounded
  however long a patient keeps exercising.
- joint_angles_by_repetition: "show me the movement of this repetition."
  A wide row: one partition per repetition, one cell per (channel, step).

Writes are upserts on the full primary key, so sending a session twice
stores it once.
"""

import uuid
from collections import defaultdict
from typing import Any

from app import personal
from app.bigdata.payloads import SessionRecord

KEYSPACE_CQL = (
    "CREATE KEYSPACE IF NOT EXISTS {keyspace} "
    "WITH replication = {{'class': 'SimpleStrategy', 'replication_factor': 1}}"
)

TABLES_CQL = (
    """
    CREATE TABLE IF NOT EXISTS repetitions_by_patient_exercise (
        patient_id uuid,
        exercise_slug text,
        session_started_at timestamp,
        session_id uuid,
        set_number int,
        rep_number int,
        repetition_id uuid,
        tier text,
        duration_ms int,
        measures map<text, double>,
        correct_probability double,
        reference_distance double,
        PRIMARY KEY ((patient_id, exercise_slug), session_started_at, session_id, set_number, rep_number)
    ) WITH CLUSTERING ORDER BY (session_started_at DESC, session_id ASC, set_number ASC, rep_number ASC)
    """,
    """
    CREATE TABLE IF NOT EXISTS sessions_by_patient_month (
        patient_id uuid,
        month text,
        started_at timestamp,
        session_id uuid,
        exercise_slug text,
        status text,
        form_score int,
        repetitions int,
        amber int,
        red int,
        pain_before int,
        pain_after int,
        PRIMARY KEY ((patient_id, month), started_at, session_id)
    ) WITH CLUSTERING ORDER BY (started_at DESC, session_id ASC)
    """,
    """
    CREATE TABLE IF NOT EXISTS joint_angles_by_repetition (
        repetition_id uuid,
        channel text,
        step int,
        degrees double,
        PRIMARY KEY ((repetition_id), channel, step)
    )
    """,
)

INSERT_REPETITION = (
    "INSERT INTO repetitions_by_patient_exercise (patient_id, exercise_slug, session_started_at, "
    "session_id, set_number, rep_number, repetition_id, tier, duration_ms, measures, "
    "correct_probability, reference_distance) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
)
INSERT_SESSION = (
    "INSERT INTO sessions_by_patient_month (patient_id, month, started_at, session_id, exercise_slug, "
    "status, form_score, repetitions, amber, red, pain_before, pain_after) "
    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
)
INSERT_ANGLE = (
    "INSERT INTO joint_angles_by_repetition (repetition_id, channel, step, degrees) VALUES (?, ?, ?, ?)"
)
SELECT_REPETITIONS = (
    "SELECT session_started_at, session_id, set_number, rep_number, tier, duration_ms, measures, "
    "correct_probability FROM repetitions_by_patient_exercise "
    "WHERE patient_id = ? AND exercise_slug = ? LIMIT ?"
)
SELECT_MONTH = (
    "SELECT started_at, session_id, exercise_slug, status, form_score, repetitions, amber, red "
    "FROM sessions_by_patient_month WHERE patient_id = ? AND month = ?"
)
SELECT_ANGLES = "SELECT channel, step, degrees FROM joint_angles_by_repetition WHERE repetition_id = ?"


def month_of(record: SessionRecord) -> str:
    return record.started_at.strftime("%Y-%m")


def repetition_rows(record: SessionRecord) -> list[tuple]:
    return [
        (
            record.patient_id,
            record.exercise.slug,
            record.started_at,
            record.id,
            rep.set_number,
            rep.rep_number,
            rep.id,
            rep.tier,
            rep.ended_ms - rep.started_ms,
            # A map cell cannot hold null: an unmeasured check is left out.
            {key: float(value) for key, value in rep.measures.items() if value is not None},
            rep.correct_probability,
            rep.reference_distance,
        )
        for rep in record.repetitions
    ]


def session_row(record: SessionRecord) -> tuple:
    totals = record.totals
    return (
        record.patient_id,
        month_of(record),
        record.started_at,
        record.id,
        record.exercise.slug,
        record.status,
        record.form_score,
        int(totals.get("repetitions", len(record.repetitions))),
        int(totals.get("amber", 0)),
        int(totals.get("red", 0)),
        record.pain_before,
        record.pain_after,
    )


def angle_rows(record: SessionRecord) -> dict[uuid.UUID, list[tuple]]:
    """The cells of each repetition's wide row, measured values only."""
    rows: dict[uuid.UUID, list[tuple]] = {}
    for rep in record.repetitions:
        if rep.series is None:
            continue
        cells = [
            (rep.id, channel, step, float(value))
            for channel, values in zip(personal.CHANNELS, rep.series, strict=False)
            for step, value in enumerate(values)
            if value is not None
        ]
        if cells:
            rows[rep.id] = cells
    return rows


def summarise(rows: list[dict[str, Any]], sessions: int) -> list[dict[str, Any]]:
    """Repetition rows, newest session first -> one entry per session, oldest
    first: tier counts and the mean of each measure."""
    by_session: dict[Any, dict[str, Any]] = {}
    for row in rows:
        entry = by_session.setdefault(
            row["session_id"],
            {
                "session_id": str(row["session_id"]),
                "started_at": row["session_started_at"],
                "repetitions": 0,
                "tiers": {"ok": 0, "info": 0, "amber": 0, "red": 0},
                "_measures": defaultdict(list),
                "_probabilities": [],
                "_durations": [],
            },
        )
        entry["repetitions"] += 1
        entry["tiers"][row["tier"]] = entry["tiers"].get(row["tier"], 0) + 1
        for key, value in (row.get("measures") or {}).items():
            entry["_measures"][key].append(value)
        if row.get("correct_probability") is not None:
            entry["_probabilities"].append(row["correct_probability"])
        if row.get("duration_ms") is not None:
            entry["_durations"].append(row["duration_ms"])
    trend = []
    for entry in list(by_session.values())[:sessions]:
        measures = entry.pop("_measures")
        probabilities = entry.pop("_probabilities")
        durations = entry.pop("_durations")
        entry["mean_measures"] = {k: round(sum(v) / len(v), 2) for k, v in sorted(measures.items())}
        entry["mean_correct_probability"] = (
            round(sum(probabilities) / len(probabilities), 3) if probabilities else None
        )
        entry["mean_duration_ms"] = round(sum(durations) / len(durations)) if durations else None
        trend.append(entry)
    trend.reverse()
    return trend


class ColumnStore:
    def __init__(self, session: Any, keyspace: str) -> None:
        # A cassandra.cluster.Session already on the keyspace.
        self.session = session
        self.keyspace = keyspace
        self._prepared: dict[str, Any] = {}

    @classmethod
    def from_settings(cls, settings: Any) -> "ColumnStore":
        from cassandra.cluster import Cluster
        from cassandra.policies import DCAwareRoundRobinPolicy

        cluster = Cluster(
            [host.strip() for host in settings.cassandra_hosts.split(",") if host.strip()],
            port=settings.cassandra_port,
            connect_timeout=3,
            # The data centre a single-node Cassandra (and its Docker image) calls itself.
            load_balancing_policy=DCAwareRoundRobinPolicy(local_dc="datacenter1"),
            protocol_version=5,
        )
        session = cluster.connect()
        session.default_timeout = 10
        session.execute(KEYSPACE_CQL.format(keyspace=settings.cassandra_keyspace))
        session.set_keyspace(settings.cassandra_keyspace)
        store = cls(session, settings.cassandra_keyspace)
        store.ensure_schema()
        return store

    def ensure_schema(self) -> None:
        for statement in TABLES_CQL:
            self.session.execute(statement)

    def _statement(self, cql: str) -> Any:
        if cql not in self._prepared:
            self._prepared[cql] = self.session.prepare(cql)
        return self._prepared[cql]

    def ping(self) -> dict[str, Any]:
        row = self.session.execute("SELECT release_version FROM system.local").one()
        return {"release_version": row.release_version, "keyspace": self.keyspace}

    def write_session(self, record: SessionRecord) -> int:
        """Stores the session, its repetitions and their joint angles. Returns
        how many cells were written."""
        from cassandra.query import BatchStatement, BatchType

        futures = [self.session.execute_async(self._statement(INSERT_SESSION), session_row(record))]
        insert_rep = self._statement(INSERT_REPETITION)
        rows = repetition_rows(record)
        futures += [self.session.execute_async(insert_rep, row) for row in rows]
        insert_angle = self._statement(INSERT_ANGLE)
        cells = 0
        for repetition_cells in angle_rows(record).values():
            # One partition per repetition: an unlogged batch to a single
            # partition is applied as one write. Kept to one channel's steps
            # per batch, well under Cassandra's batch size limits.
            for start in range(0, len(repetition_cells), personal.STEPS):
                batch = BatchStatement(batch_type=BatchType.UNLOGGED)
                for cell in repetition_cells[start : start + personal.STEPS]:
                    batch.add(insert_angle, cell)
                futures.append(self.session.execute_async(batch))
            cells += len(repetition_cells)
        for future in futures:
            future.result()
        return 1 + len(rows) + cells

    def trend(self, patient_id: uuid.UUID, exercise_slug: str, *, sessions: int = 20) -> list[dict[str, Any]]:
        """The patient's last [sessions] sessions of one exercise, oldest first."""
        limit = sessions * 200  # at most 50 sets of 200 repetitions would be far more
        result = self.session.execute(self._statement(SELECT_REPETITIONS), (patient_id, exercise_slug, limit))
        return summarise([row._asdict() for row in result], sessions)

    def month(self, patient_id: uuid.UUID, month: str) -> list[dict[str, Any]]:
        result = self.session.execute(self._statement(SELECT_MONTH), (patient_id, month))
        return [{**row._asdict(), "session_id": str(row.session_id)} for row in result]

    def angles(self, repetition_id: uuid.UUID) -> dict[str, list[float | None]]:
        """The repetition's joint angles: channel -> degrees at each step."""
        by_channel: dict[str, list[float | None]] = {}
        for row in self.session.execute(self._statement(SELECT_ANGLES), (repetition_id,)):
            values = by_channel.setdefault(row.channel, [None] * personal.STEPS)
            values[row.step] = row.degrees
        return by_channel
