"""The key-value store (Redis): small, hot, short-lived data read by key.

- ``live:session:<id>`` (hash): a session while it is under way, its counts
  going up with every repetition. Gone a few hours after it was last touched.
- ``live:physio:<id>`` (sorted set): the sessions of one physiotherapist's
  patients under way now, scored by when they last moved, so "who is
  exercising right now" is one read.
- ``metrics:day:<YYYY-MM-DD>`` (hash): counters for the day.
- ``hll:patients:<YYYY-MM-DD>`` (HyperLogLog): how many different patients
  exercised that day, in 12 KB however many there are.
- ``analytics:patient:<id>`` (string, JSON): what the PySpark job worked out
  for a patient, ready to be served without running anything.
"""

import json
import uuid
from datetime import UTC, datetime
from typing import Any

from app.bigdata.payloads import LiveSession, Repetition, SessionRecord

LIVE_SECONDS = 3 * 3600
DAY_SECONDS = 90 * 24 * 3600


def live_key(session_id: uuid.UUID | str) -> str:
    return f"live:session:{session_id}"


def physio_key(physio_id: uuid.UUID | str) -> str:
    return f"live:physio:{physio_id}"


def day_key(day: str) -> str:
    return f"metrics:day:{day}"


def patients_key(day: str) -> str:
    return f"hll:patients:{day}"


def analytics_key(patient_id: uuid.UUID | str) -> str:
    return f"analytics:patient:{patient_id}"


def _epoch(moment: datetime) -> float:
    return moment.timestamp()


class KeyValueStore:
    def __init__(self, client: Any) -> None:
        # A redis.Redis with decode_responses=True (or fakeredis in the tests).
        self.client = client

    @classmethod
    def from_settings(cls, settings: Any) -> "KeyValueStore":
        import redis

        return cls(
            redis.Redis.from_url(
                settings.redis_url, decode_responses=True, socket_connect_timeout=2, socket_timeout=5
            )
        )

    def ping(self) -> dict[str, Any]:
        self.client.ping()
        return {"keys": self.client.dbsize()}

    # --- Live sessions -------------------------------------------------------

    def session_started(self, live: LiveSession) -> None:
        now = datetime.now(UTC)
        key = live_key(live.session_id)
        pipe = self.client.pipeline()
        pipe.hset(
            key,
            mapping={
                "session_id": str(live.session_id),
                "patient_id": str(live.patient_id),
                "physiotherapist_id": str(live.physiotherapist_id or ""),
                "exercise_slug": live.exercise_slug,
                "exercise_name": live.exercise_name,
                "started_at": live.started_at.isoformat(),
                "sets": live.sets,
                "reps": live.reps,
                "counted": 0,
                "ok": 0,
                "info": 0,
                "amber": 0,
                "red": 0,
                "status": "active",
                "last_seen_at": now.isoformat(),
            },
        )
        pipe.expire(key, LIVE_SECONDS)
        if live.physiotherapist_id:
            pipe.zadd(physio_key(live.physiotherapist_id), {str(live.session_id): _epoch(now)})
            pipe.expire(physio_key(live.physiotherapist_id), LIVE_SECONDS)
        day = live.started_at.date().isoformat()
        pipe.hincrby(day_key(day), "sessions_started", 1)
        pipe.expire(day_key(day), DAY_SECONDS)
        pipe.pfadd(patients_key(day), str(live.patient_id))
        pipe.expire(patients_key(day), DAY_SECONDS)
        pipe.execute()

    def repetition_recorded(self, session_id: uuid.UUID, repetition: Repetition, *, paused: bool) -> None:
        key = live_key(session_id)
        if not self.client.exists(key):
            # Started before the stores were switched on, or already expired.
            return
        now = datetime.now(UTC)
        physio = self.client.hget(key, "physiotherapist_id")
        pipe = self.client.pipeline()
        pipe.hincrby(key, "counted", 1)
        pipe.hincrby(key, repetition.tier, 1)
        pipe.hset(
            key,
            mapping={
                "last_tier": repetition.tier,
                "last_set": repetition.set_number,
                "last_rep": repetition.rep_number,
                "status": "paused" if paused else "active",
                "last_seen_at": now.isoformat(),
            },
        )
        pipe.expire(key, LIVE_SECONDS)
        if physio:
            pipe.zadd(physio_key(physio), {str(session_id): _epoch(now)})
        day = now.date().isoformat()
        pipe.hincrby(day_key(day), "repetitions", 1)
        if repetition.tier == "red":
            pipe.hincrby(day_key(day), "red_repetitions", 1)
        pipe.expire(day_key(day), DAY_SECONDS)
        pipe.execute()

    def session_ended(self, record: SessionRecord) -> None:
        pipe = self.client.pipeline()
        pipe.delete(live_key(record.id))
        if record.physiotherapist_id:
            pipe.zrem(physio_key(record.physiotherapist_id), str(record.id))
        pipe.hincrby(day_key(record.day), f"sessions_{record.status}", 1)
        pipe.expire(day_key(record.day), DAY_SECONDS)
        pipe.execute()

    def live_for(self, physio_id: uuid.UUID) -> list[dict[str, Any]]:
        """The sessions of this physiotherapist's patients under way now, the
        most recently active first. Sessions that expired are tidied away."""
        key = physio_key(physio_id)
        since = datetime.now(UTC).timestamp() - LIVE_SECONDS
        self.client.zremrangebyscore(key, "-inf", since)
        live: list[dict[str, Any]] = []
        for session_id in self.client.zrevrange(key, 0, 99):
            state = self.client.hgetall(live_key(session_id))
            if not state:
                self.client.zrem(key, session_id)
                continue
            for name in ("sets", "reps", "counted", "ok", "info", "amber", "red"):
                state[name] = int(state.get(name, 0))
            live.append(state)
        return live

    # --- Counters ------------------------------------------------------------

    def day_metrics(self, day: str) -> dict[str, Any]:
        counters = {name: int(value) for name, value in self.client.hgetall(day_key(day)).items()}
        return {"day": day, **counters, "active_patients": self.client.pfcount(patients_key(day))}

    # --- What the analytics job worked out -----------------------------------

    def put_analytics(self, patient_id: str, value: dict[str, Any], *, seconds: int = 7 * 24 * 3600) -> None:
        self.client.set(analytics_key(patient_id), json.dumps(value, default=str), ex=seconds)

    def analytics_of(self, patient_id: uuid.UUID) -> dict[str, Any] | None:
        stored = self.client.get(analytics_key(patient_id))
        return json.loads(stored) if stored else None
