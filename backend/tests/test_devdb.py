"""The local database starts after the laptop was restarted mid-session: a
lock file left by a Postgres that is no longer running is cleared, and one
that is in use or still starting is not."""

import socket

from app import devdb


def lock(data_dir, port: int, status: str) -> None:
    lines = ["99999", str(data_dir), "1797349433", str(port), "", "127.0.0.1", "", status.ljust(8)]
    (data_dir / "postmaster.pid").write_text("\n".join(lines) + "\n", encoding="utf-8")


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def test_a_ready_lock_whose_port_does_not_answer_is_moved_aside(tmp_path):
    lock(tmp_path, free_port(), "ready")
    assert devdb.clear_stale_lock(tmp_path)
    assert not (tmp_path / "postmaster.pid").exists()
    assert (tmp_path / "postmaster.pid.stale").exists()


def test_a_lock_in_use_is_left_alone(tmp_path):
    with socket.socket() as server:
        server.bind(("127.0.0.1", 0))
        server.listen()
        lock(tmp_path, server.getsockname()[1], "ready")
        assert not devdb.clear_stale_lock(tmp_path)
    assert (tmp_path / "postmaster.pid").exists()


def test_a_server_still_starting_is_left_alone(tmp_path):
    lock(tmp_path, free_port(), "starting")
    assert not devdb.clear_stale_lock(tmp_path)
    assert (tmp_path / "postmaster.pid").exists()


def test_no_lock_is_nothing_to_do(tmp_path):
    assert not devdb.clear_stale_lock(tmp_path)
