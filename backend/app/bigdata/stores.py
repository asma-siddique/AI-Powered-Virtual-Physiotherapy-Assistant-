"""The six stores, connected on first use and kept for the life of the process.

A store that cannot be reached is left alone for BIGDATA_RETRY_AFTER_SECONDS
before it is tried again, so a store that is down costs one failed attempt
every so often, never one per request. What happened last to each store is
kept for the status page.
"""

import logging
import threading
import time
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any

from app.config import get_settings

log = logging.getLogger("physioai.bigdata")

OBJECTS, KV, COLUMNS, GRAPH, DOCUMENTS, VECTORS = "objects", "kv", "columns", "graph", "documents", "vectors"
NAMES = (OBJECTS, KV, COLUMNS, GRAPH, DOCUMENTS, VECTORS)

# What each store is, for the status page.
KINDS = {
    OBJECTS: ("Object store", "MinIO (S3 API)"),
    KV: ("Key-value store", "Redis"),
    COLUMNS: ("Column-family store", "Apache Cassandra"),
    GRAPH: ("Graph database", "Neo4j"),
    DOCUMENTS: ("Document store", "MongoDB"),
    VECTORS: ("Vector database", "Qdrant"),
}


class StoreUnavailable(Exception):
    def __init__(self, name: str, reason: str) -> None:
        super().__init__(f"The {KINDS[name][1]} store is unavailable: {reason}")
        self.name = name
        self.reason = reason


@dataclass
class _State:
    store: Any = None
    failed_at: float | None = None
    last_error: str | None = None
    last_ok_at: datetime | None = None
    writes: int = 0


def _factories() -> dict[str, Callable[[Any], Any]]:
    # Imported here so the API starts, and the tests run, without loading any
    # store's client library until that store is used.
    from app.bigdata.columns import ColumnStore
    from app.bigdata.documents import DocumentStore
    from app.bigdata.graph import GraphStore
    from app.bigdata.kv import KeyValueStore
    from app.bigdata.objects import ObjectStore
    from app.bigdata.vectors import VectorStore

    return {
        OBJECTS: ObjectStore.from_settings,
        KV: KeyValueStore.from_settings,
        COLUMNS: ColumnStore.from_settings,
        GRAPH: GraphStore.from_settings,
        DOCUMENTS: DocumentStore.from_settings,
        VECTORS: VectorStore.from_settings,
    }


_states: dict[str, _State] = {name: _State() for name in NAMES}
_lock = threading.Lock()


def get(name: str) -> Any:
    """The connected store, connecting it if need be. Raises StoreUnavailable
    while it is down, without trying again until the retry time is up."""
    state = _states[name]
    if state.store is not None:
        return state.store
    with _lock:
        if state.store is not None:
            return state.store
        retry_after = get_settings().bigdata_retry_after_seconds
        if state.failed_at is not None and time.monotonic() - state.failed_at < retry_after:
            raise StoreUnavailable(name, state.last_error or "it failed recently")
        try:
            state.store = _factories()[name](get_settings())
        except Exception as exc:
            failed(name, exc)
            raise StoreUnavailable(name, str(exc) or type(exc).__name__) from exc
        state.failed_at = None
        return state.store


def succeeded(name: str) -> None:
    state = _states[name]
    state.last_ok_at = datetime.now(UTC)
    state.last_error = None
    state.writes += 1


def failed(name: str, exc: BaseException) -> None:
    """Records a failure and drops the connection, so the next attempt after
    the retry time connects afresh."""
    state = _states[name]
    state.failed_at = time.monotonic()
    state.last_error = f"{type(exc).__name__}: {exc}"[:500]
    state.store = None
    log.warning("The %s store failed: %s", KINDS[name][1], state.last_error)


def override(name: str, store: Any) -> None:
    """Puts a ready-made store in place (the tests' in-memory ones)."""
    _states[name] = _State(store=store)


def reset() -> None:
    for name in NAMES:
        _states[name] = _State()


def health() -> list[dict[str, Any]]:
    """Each store: what it is, whether it answers now, and what it holds."""
    report = []
    for name in NAMES:
        kind, product = KINDS[name]
        state = _states[name]
        entry: dict[str, Any] = {"store": name, "kind": kind, "product": product}
        try:
            entry["detail"] = get(name).ping()
            entry["ok"] = True
        except Exception as exc:
            if not isinstance(exc, StoreUnavailable):
                failed(name, exc)
            entry["ok"] = False
            entry["detail"] = None
        entry["last_error"] = state.last_error if not entry["ok"] else None
        entry["last_write_at"] = state.last_ok_at
        entry["writes"] = state.writes
        report.append(entry)
    return report
