"""The document store (MongoDB): a session as one self-contained document.

In PostgreSQL a session is a row in exercise_sessions, a row per repetition in
session_repetitions, and its exercise in exercise_templates: three tables
joined every time a session is shown. Here it is one document holding its
exercise, prescription, totals, pain and every repetition with its measures
and feedback nested inside, exactly the shape the app reads, fetched by its
id in one read. Aggregation pipelines ($match, $unwind, $group) then answer
questions across those nested arrays directly.

- sessions: one document per ended session (``_id`` = session id).
- exercises: the exercise library, one document per exercise (``_id`` = slug),
  its checks nested inside.
"""

import uuid
from datetime import datetime
from typing import Any

from app.bigdata.payloads import Exercise, SessionRecord


class DocumentStore:
    def __init__(self, database: Any) -> None:
        # A pymongo Database (or mongomock's in the tests).
        self.db = database
        self.sessions = database["sessions"]
        self.exercises = database["exercises"]

    @classmethod
    def from_settings(cls, settings: Any) -> "DocumentStore":
        from pymongo import MongoClient

        client = MongoClient(
            settings.mongo_url, serverSelectionTimeoutMS=2000, connectTimeoutMS=2000, tz_aware=True
        )
        store = cls(client[settings.mongo_database])
        store.ensure_indexes()
        return store

    def ensure_indexes(self) -> None:
        self.sessions.create_index([("patient_id", 1), ("started_at", -1)])
        self.sessions.create_index([("exercise.slug", 1), ("day", 1)])
        self.sessions.create_index("repetitions.tier")
        self.exercises.create_index("body_area")

    def ping(self) -> dict[str, Any]:
        self.db.command("ping")
        return {
            "sessions": self.sessions.estimated_document_count(),
            "exercises": self.exercises.estimated_document_count(),
        }

    def write_session(self, record: SessionRecord) -> None:
        document = record.to_document()
        # The joint-angle series live in the column store; the document only
        # says whether a repetition has one.
        self.sessions.replace_one({"_id": document["_id"]}, document, upsert=True)

    def write_exercise(self, exercise: Exercise) -> None:
        document = exercise.to_document()
        self.exercises.replace_one({"_id": document["_id"]}, document, upsert=True)

    def session(self, session_id: uuid.UUID) -> dict[str, Any] | None:
        return self.sessions.find_one({"_id": str(session_id)})

    def breakdown(self, patient_id: uuid.UUID, since: datetime) -> dict[str, Any]:
        """Per exercise: sessions, repetitions, tier totals and mean score; and
        which checks went wrong how often, counted from the nested feedback."""
        match = {"$match": {"patient_id": str(patient_id), "started_at": {"$gte": since}}}
        exercises = list(
            self.sessions.aggregate(
                [
                    match,
                    {
                        "$group": {
                            "_id": "$exercise.slug",
                            "name": {"$first": "$exercise.name"},
                            "sessions": {"$sum": 1},
                            "avg_score": {"$avg": "$form_score"},
                            "repetitions": {"$sum": "$totals.repetitions"},
                            "amber": {"$sum": "$totals.amber"},
                            "red": {"$sum": "$totals.red"},
                        }
                    },
                    {"$sort": {"sessions": -1, "_id": 1}},
                ]
            )
        )
        mistakes = list(
            self.sessions.aggregate(
                [
                    match,
                    {"$unwind": "$repetitions"},
                    {"$unwind": "$repetitions.feedback"},
                    {
                        "$group": {
                            "_id": {
                                "exercise": "$exercise.slug",
                                "check": "$repetitions.feedback.check",
                                "tier": "$repetitions.feedback.tier",
                            },
                            "repetitions": {"$sum": 1},
                        }
                    },
                    {"$sort": {"repetitions": -1}},
                ]
            )
        )
        return {
            "exercises": [
                {
                    "exercise_slug": row["_id"],
                    "name": row["name"],
                    "sessions": row["sessions"],
                    "avg_score": round(row["avg_score"], 1) if row.get("avg_score") is not None else None,
                    "repetitions": row["repetitions"],
                    "amber": row["amber"],
                    "red": row["red"],
                }
                for row in exercises
            ],
            "mistakes": [{**row["_id"], "repetitions": row["repetitions"]} for row in mistakes],
        }
