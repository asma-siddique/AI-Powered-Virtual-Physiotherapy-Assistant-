"""The vector store (Qdrant): every repetition as a point in space, so "which
repetitions moved like this one?" is a nearest-neighbour search.

Each repetition gets up to two named vectors:

- ``measures`` (one dimension per check, app.personal.CHECKS): the worst value
  of each check during the repetition, in degrees divided by 180. Every
  repetition has one.
- ``shape`` (channels x steps = 17 x 32 = 544 dimensions): the whole
  movement, the joint angles resampled exactly as app.personal does, divided
  by 180. Only the first repetitions of a session keep their series, so
  only they have one.

Distances are Euclidean: two repetitions are close when their angles are
close, degree for degree. A search is always limited to one exercise,
because a squat and an arm raise are not comparable movements.

What comes back to a physiotherapist about the neighbours is how they were
judged, never whose they were: another patient's repetition is only ever
"another patient".
"""

import uuid
from typing import Any

from app import personal
from app.bigdata.payloads import Repetition, SessionRecord

COLLECTION = "repetitions"
MEASURES, SHAPE = "measures", "shape"
MEASURES_SIZE = len(personal.CHECKS)
SHAPE_SIZE = len(personal.CHANNELS) * personal.STEPS
GOOD_TIERS = ("ok", "info")


def measures_vector(measures: dict[str, float | None]) -> list[float]:
    return [
        float(measures[check]) / 180.0 if measures.get(check) is not None else 0.0
        for check in personal.CHECKS
    ]


def shape_vector(series: tuple[tuple[float | None, ...], ...]) -> list[float]:
    vector: list[float] = []
    for channel in range(len(personal.CHANNELS)):
        values = series[channel] if channel < len(series) else ()
        for step in range(personal.STEPS):
            value = values[step] if step < len(values) else None
            vector.append(float(value) / 180.0 if value is not None else 0.0)
    return vector


def vectors_of(rep: Repetition) -> dict[str, list[float]]:
    vectors = {MEASURES: measures_vector(rep.measures)}
    if rep.series is not None:
        vectors[SHAPE] = shape_vector(rep.series)
    return vectors


class VectorStore:
    def __init__(self, client: Any, collection: str = COLLECTION) -> None:
        # A qdrant_client.QdrantClient (":memory:" in the tests).
        self.client = client
        self.collection = collection

    @classmethod
    def from_settings(cls, settings: Any) -> "VectorStore":
        from qdrant_client import QdrantClient

        store = cls(QdrantClient(url=settings.qdrant_url, timeout=5))
        store.ensure_collection()
        return store

    def ensure_collection(self) -> None:
        from qdrant_client import models

        if self.client.collection_exists(self.collection):
            return
        self.client.create_collection(
            self.collection,
            vectors_config={
                MEASURES: models.VectorParams(size=MEASURES_SIZE, distance=models.Distance.EUCLID),
                SHAPE: models.VectorParams(size=SHAPE_SIZE, distance=models.Distance.EUCLID),
            },
        )
        for field in ("exercise_slug", "patient_id", "tier"):
            self.client.create_payload_index(
                self.collection, field_name=field, field_schema=models.PayloadSchemaType.KEYWORD
            )

    def ping(self) -> dict[str, Any]:
        return {"repetitions": self.client.count(self.collection, exact=True).count}

    def write_session(self, record: SessionRecord) -> int:
        from qdrant_client import models

        points = [
            models.PointStruct(
                id=str(rep.id),
                vector=vectors_of(rep),
                payload={
                    "session_id": str(record.id),
                    "patient_id": str(record.patient_id),
                    "exercise_slug": record.exercise.slug,
                    "tier": rep.tier,
                    "correct_probability": rep.correct_probability,
                    "set": rep.set_number,
                    "rep": rep.rep_number,
                    "started_at": record.started_at.isoformat(),
                },
            )
            for rep in record.repetitions
        ]
        if points:
            self.client.upsert(self.collection, points=points, wait=True)
        return len(points)

    def similar(
        self, repetition_id: uuid.UUID, *, patient_id: uuid.UUID, limit: int = 10
    ) -> dict[str, Any] | None:
        """The repetitions of the same exercise closest to this one, by its
        whole movement when it has one, else by its measures. None when the
        repetition is not in the store."""
        from qdrant_client import models

        found = self.client.retrieve(
            self.collection, ids=[str(repetition_id)], with_vectors=True, with_payload=True
        )
        if not found:
            return None
        point = found[0]
        vectors = point.vector if isinstance(point.vector, dict) else {MEASURES: point.vector}
        using = SHAPE if vectors.get(SHAPE) else MEASURES
        exercise = point.payload["exercise_slug"]
        neighbours = self.client.query_points(
            self.collection,
            query=vectors[using],
            using=using,
            query_filter=models.Filter(
                must=[models.FieldCondition(key="exercise_slug", match=models.MatchValue(value=exercise))],
                must_not=[models.HasIdCondition(has_id=[str(repetition_id)])],
            ),
            limit=limit,
            with_payload=True,
        ).points
        results = [
            {
                "repetition_id": str(n.id),
                "distance_degrees": round(n.score * 180.0, 2),
                "tier": n.payload["tier"],
                "correct_probability": n.payload.get("correct_probability"),
                # Whose it was is only ever said for the patient's own.
                "same_patient": n.payload["patient_id"] == str(patient_id),
                "session_id": n.payload["session_id"] if n.payload["patient_id"] == str(patient_id) else None,
            }
            for n in neighbours
        ]
        good = sum(1 for n in results if n["tier"] in GOOD_TIERS)
        return {
            "repetition_id": str(repetition_id),
            "exercise_slug": exercise,
            "tier": point.payload["tier"],
            "compared_by": using,
            "neighbours": results,
            # A k-nearest-neighbour vote: how the closest movements were judged.
            "neighbours_judged_good": round(good / len(results), 3) if results else None,
        }
