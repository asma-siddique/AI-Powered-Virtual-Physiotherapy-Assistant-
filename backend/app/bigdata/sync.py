"""Copies everything from PostgreSQL to the big-data stores again.

    python -m app.bigdata.sync                  every ended session and patient
    python -m app.bigdata.sync --since 2026-11-01
    python -m app.bigdata.sync --only documents,vectors

For a store that was down, a store that was just started for the first
time, or after `python -m app.bigdata.synthetic`. Every write is an upsert
keyed by an id from PostgreSQL, so running it twice changes nothing.

The live view and the daily counters in Redis are not rebuilt: they are
about what is happening now, not history.
"""

import argparse
import sys
import uuid
from collections import Counter
from collections.abc import Sequence
from datetime import UTC, datetime

from sqlalchemy import select
from sqlalchemy.orm import Session

from app import rls
from app.bigdata import hub, payloads, stores
from app.db import get_engine
from app.models import Account, ExerciseSession, Role

SESSION_STORES = (stores.OBJECTS, stores.DOCUMENTS, stores.COLUMNS, stores.VECTORS)
BATCH = 200


def _session_writes(record: payloads.SessionRecord) -> list:
    return [
        (stores.OBJECTS, lambda objects: objects.put_session(record)),
        (stores.DOCUMENTS, lambda documents: documents.write_session(record)),
        (stores.COLUMNS, lambda columns: columns.write_session(record)),
        (stores.VECTORS, lambda vectors: vectors.write_session(record)),
    ]


def run(
    db: Session, *, since: datetime | None = None, only: Sequence[str] = stores.NAMES, echo=print
) -> Counter:
    """Copies the catalog, every ended session and every patient's graph.
    Returns how many writes succeeded and failed per store."""
    outcome: Counter = Counter()

    def write(name: str, action) -> None:
        if name not in only:
            return
        outcome[(name, "ok" if hub.write(name, action) else "failed")] += 1

    write(stores.OBJECTS, lambda objects: objects.ensure_buckets())

    catalog = payloads.catalog(db)
    for exercise in catalog:
        write(stores.DOCUMENTS, lambda documents, e=exercise: documents.write_exercise(e))
        write(stores.GRAPH, lambda graph, e=exercise: graph.write_exercise(e))
    echo(f"exercise library: {len(catalog)} exercises")

    query = select(ExerciseSession.id).where(ExerciseSession.status.in_(payloads.ENDED))
    if since is not None:
        query = query.where(ExerciseSession.started_at >= since)
    session_ids: list[uuid.UUID] = list(db.execute(query.order_by(ExerciseSession.started_at)).scalars())
    if any(name in only for name in SESSION_STORES):
        for done, session_id in enumerate(session_ids, start=1):
            record = payloads.session_record(db, session_id)
            if record is not None:
                for name, action in _session_writes(record):
                    write(name, action)
            if done % BATCH == 0:
                # Nothing read so far is needed again: keep memory flat.
                db.expunge_all()
                echo(f"sessions: {done} of {len(session_ids)}")
    echo(f"sessions: {len(session_ids)} copied")

    if stores.GRAPH in only:
        patients = list(db.execute(select(Account.id).where(Account.role == Role.patient)).scalars())
        for patient_id in patients:
            graph = payloads.patient_graph(db, patient_id)
            write(stores.GRAPH, lambda g, graph=graph: g.write_patient(graph))
        echo(f"graph: {len(patients)} patients")
    return outcome


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m app.bigdata.sync", description=__doc__.split("\n")[0])
    parser.add_argument("--since", type=lambda s: datetime.fromisoformat(s).replace(tzinfo=UTC))
    parser.add_argument(
        "--only",
        type=lambda s: [name.strip() for name in s.split(",") if name.strip()],
        default=list(stores.NAMES),
        help="comma-separated: " + ",".join(stores.NAMES),
    )
    args = parser.parse_args(argv)
    unknown = sorted(set(args.only) - set(stores.NAMES))
    if unknown:
        parser.error("unknown store: " + ", ".join(unknown))

    with rls.as_system(Session(get_engine(), expire_on_commit=False)) as db:
        outcome = run(db, since=args.since, only=args.only)
    failed = False
    for name in stores.NAMES:
        ok, bad = outcome[(name, "ok")], outcome[(name, "failed")]
        if ok or bad:
            print(f"{stores.KINDS[name][1]:<20} {ok:>7} written  {bad:>5} failed")
        failed = failed or bad > 0
    for entry in stores.health():
        if not entry["ok"] and entry["store"] in args.only:
            print(f"  {entry['product']}: {entry['last_error']}", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
