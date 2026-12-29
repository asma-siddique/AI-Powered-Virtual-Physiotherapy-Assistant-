"""The object store (MinIO locally, any S3-compatible service elsewhere).

Three buckets, each for what an object store is good at: large, write-once
files addressed by a key, read whole.

- physioai-lake: the data lake. Every ended session lands in the raw
  ("bronze") layer as one JSON document, partitioned by day:
  ``bronze/sessions/day=YYYY-MM-DD/<session id>.json``. The PySpark job in
  analytics/ reads that layer and writes Parquet tables into ``gold/``.
- physioai-reports: every PDF report a physiotherapist exports, kept as it
  was handed out: ``<patient id>/<exported at>.pdf``.
- physioai-models: the weights of every registered model, addressed by
  their checksum, so a file can never be swapped under a version:
  ``<version>/<sha256>.npz``.
"""

import json
import uuid
from dataclasses import dataclass
from datetime import date, datetime
from typing import Any

from app.bigdata.payloads import SessionRecord

BRONZE_SESSIONS = "bronze/sessions"
GOLD = "gold"


def _json_default(value: Any) -> Any:
    if isinstance(value, datetime | date):
        return value.isoformat()
    if isinstance(value, uuid.UUID):
        return str(value)
    raise TypeError(f"{type(value).__name__} is not JSON serialisable")


def session_key(record: SessionRecord) -> str:
    return f"{BRONZE_SESSIONS}/day={record.day}/{record.id}.json"


def report_key(patient_id: uuid.UUID, exported_at: datetime) -> str:
    return f"{patient_id}/{exported_at.strftime('%Y%m%dT%H%M%SZ')}.pdf"


def model_key(version: str, sha256: str) -> str:
    return f"{version}/{sha256}.npz"


@dataclass(frozen=True)
class StoredObject:
    key: str
    size: int
    modified: datetime


class ObjectStore:
    def __init__(self, client: Any, *, lake: str, reports: str, models: str) -> None:
        # A boto3 S3 client (or anything with the same methods).
        self.client = client
        self.lake, self.reports, self.models = lake, reports, models

    @classmethod
    def from_settings(cls, settings: Any) -> "ObjectStore":
        import boto3
        from botocore.config import Config

        client = boto3.client(
            "s3",
            endpoint_url=settings.s3_endpoint_url,
            aws_access_key_id=settings.s3_access_key,
            aws_secret_access_key=settings.s3_secret_key,
            region_name=settings.s3_region,
            # Path-style addressing is what MinIO expects; short timeouts so a
            # store that is down fails fast.
            config=Config(
                s3={"addressing_style": "path"},
                connect_timeout=2,
                read_timeout=10,
                retries={"max_attempts": 2},
            ),
        )
        return cls(
            client,
            lake=settings.s3_lake_bucket,
            reports=settings.s3_reports_bucket,
            models=settings.s3_models_bucket,
        )

    def ensure_buckets(self) -> None:
        existing = {bucket["Name"] for bucket in self.client.list_buckets().get("Buckets", [])}
        for bucket in (self.lake, self.reports, self.models):
            if bucket not in existing:
                self.client.create_bucket(Bucket=bucket)

    def ping(self) -> dict[str, Any]:
        self.client.head_bucket(Bucket=self.lake)
        return {"bronze_sessions": self.count(self.lake, BRONZE_SESSIONS + "/")}

    # --- The data lake -------------------------------------------------------

    def put_session(self, record: SessionRecord) -> str:
        key = session_key(record)
        body = json.dumps(record.to_document(), default=_json_default, separators=(",", ":"))
        self.client.put_object(
            Bucket=self.lake,
            Key=key,
            Body=body.encode("utf-8"),
            ContentType="application/json",
            Metadata={"patient-id": str(record.patient_id), "exercise": record.exercise.slug},
        )
        return key

    def get_json(self, bucket: str, key: str) -> Any:
        return json.loads(self.client.get_object(Bucket=bucket, Key=key)["Body"].read())

    def put_json(self, bucket: str, key: str, value: Any) -> None:
        body = json.dumps(value, default=_json_default, separators=(",", ":")).encode("utf-8")
        self.client.put_object(Bucket=bucket, Key=key, Body=body, ContentType="application/json")

    # --- Reports -------------------------------------------------------------

    def put_report(
        self, patient_id: uuid.UUID, exported_at: datetime, pdf: bytes, meta: dict[str, str]
    ) -> str:
        key = report_key(patient_id, exported_at)
        self.client.put_object(
            Bucket=self.reports, Key=key, Body=pdf, ContentType="application/pdf", Metadata=meta
        )
        return key

    def reports_of(self, patient_id: uuid.UUID) -> list[StoredObject]:
        return sorted(self.list(self.reports, f"{patient_id}/"), key=lambda o: o.key, reverse=True)

    def report_link(self, key: str, *, seconds: int = 300) -> str:
        """A link that downloads the report for a few minutes, so the PDF goes
        straight from the store to the browser and is never kept anywhere."""
        return self.client.generate_presigned_url(
            "get_object", Params={"Bucket": self.reports, "Key": key}, ExpiresIn=seconds
        )

    # --- Model weights -------------------------------------------------------

    def put_model(self, version: str, sha256: str, weights: bytes) -> str:
        key = model_key(version, sha256)
        self.client.put_object(
            Bucket=self.models,
            Key=key,
            Body=weights,
            ContentType="application/octet-stream",
            Metadata={"sha256": sha256},
        )
        return key

    def get_model(self, version: str, sha256: str) -> bytes:
        return self.client.get_object(Bucket=self.models, Key=model_key(version, sha256))["Body"].read()

    # --- Listing -------------------------------------------------------------

    def list(self, bucket: str, prefix: str) -> list[StoredObject]:
        found: list[StoredObject] = []
        for page in self.client.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix=prefix):
            for item in page.get("Contents", []):
                found.append(StoredObject(key=item["Key"], size=item["Size"], modified=item["LastModified"]))
        return found

    def count(self, bucket: str, prefix: str) -> int:
        return len(self.list(bucket, prefix))
