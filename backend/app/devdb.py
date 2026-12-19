"""Embedded Postgres for local development, so nobody needs Docker or a cloud
project just to run the API. Production and CI use DATABASE_URL instead."""

import contextlib
import logging
import os
import socket
import subprocess
import time
from collections.abc import Iterator
from pathlib import Path

import psycopg

log = logging.getLogger("physioai.devdb")

# Up to about two minutes in total, enough for crash recovery on a slow disk.
_START_ATTEMPTS = 24
_RETRY_DELAY_SECONDS = 5

_servers: dict[str, object] = {}


@contextlib.contextmanager
def _working_directory(path: Path) -> Iterator[None]:
    # Postgres' pg_ctl refuses to start when the process's current directory is
    # one it cannot use, which depends on how the API happened to be launched.
    try:
        previous: str | None = os.getcwd()
    except OSError:
        previous = None
    os.chdir(path)
    try:
        yield
    finally:
        if previous is not None:
            with contextlib.suppress(OSError):
                os.chdir(previous)


def _start_server(data_dir: Path) -> object:
    import pgserver
    from pgserver.postgres_server import PostgresServer

    for attempt in range(1, _START_ATTEMPTS + 1):
        try:
            return pgserver.get_server(data_dir, cleanup_mode="stop")
        except (subprocess.TimeoutExpired, subprocess.CalledProcessError, AssertionError):
            # After an unclean stop (process killed, power loss) Postgres replays
            # its log before accepting connections, which can outlast pgserver's
            # fixed 10-second wait. Postgres keeps starting in the background, so
            # a later attempt finds it running. Until it is ready, pgserver trips
            # its own "status == 'ready'" assertion, hence AssertionError here.
            PostgresServer._instances.pop(data_dir, None)
            if attempt == _START_ATTEMPTS:
                raise
            log.warning(
                "Local database is still starting (attempt %d of %d); retrying in %d seconds",
                attempt,
                _START_ATTEMPTS,
                _RETRY_DELAY_SECONDS,
            )
            time.sleep(_RETRY_DELAY_SECONDS)
    raise AssertionError("unreachable")


def _accepts_connections(port: int) -> bool:
    with contextlib.suppress(OSError), socket.create_connection(("127.0.0.1", port), timeout=2):
        return True
    return False


def clear_stale_lock(data_dir: Path) -> bool:
    """Moves aside a postmaster.pid left by a Postgres that is no longer
    running (the laptop was restarted or the process was killed). pgserver
    trusts a lock file that says "ready" and connects to its port, so a stale
    one made every start fail with a connection timeout. Only a lock that says
    "ready" and whose port no longer answers is moved: one that is still
    starting is left alone. Returns True when it moved one."""
    lock = data_dir / "postmaster.pid"
    try:
        lines = lock.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return False
    # Line 4 is the port and line 8 the status (Postgres' own layout).
    if len(lines) < 8 or lines[7].strip() != "ready" or not lines[3].strip().isdigit():
        return False
    if _accepts_connections(int(lines[3])):
        return False
    with contextlib.suppress(OSError):
        lock.replace(data_dir / "postmaster.pid.stale")
        log.warning("Local database was not shut down cleanly; cleared its stale lock file")
        return True
    return False


def start_embedded_postgres(data_dir: Path, database: str) -> str:
    data_dir = data_dir.expanduser().resolve()
    data_dir.mkdir(parents=True, exist_ok=True)
    key = str(data_dir)
    if key not in _servers:
        clear_stale_lock(data_dir)
        with _working_directory(data_dir.parent):
            _servers[key] = _start_server(data_dir)
    base_uri: str = _servers[key].get_uri()

    with psycopg.connect(base_uri, autocommit=True) as conn:
        exists = conn.execute("SELECT 1 FROM pg_database WHERE datname = %s", (database,)).fetchone()
        if not exists:
            conn.execute(f'CREATE DATABASE "{database}"')

    return base_uri.rsplit("/", 1)[0] + f"/{database}"
