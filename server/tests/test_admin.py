from __future__ import annotations

import asyncio
import re
from collections.abc import Awaitable, Callable
from pathlib import Path

import pytest

from langcoach_server import admin, security
from langcoach_server.models import Limits, RedeemResult, Reservation
from langcoach_server.store import SQLiteStore

CODE = re.compile(r"Code \(shown once\): ((?:[0-9A-Z]{4}-){3}[0-9A-Z]{4})")


@pytest.fixture
def db(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    path = tmp_path / "admin.db"
    monkeypatch.setenv("LANGCOACH_STORE", "sqlite")
    monkeypatch.setenv("LANGCOACH_SQLITE_PATH", str(path))
    return path


def run(capsys: pytest.CaptureFixture[str], *argv: str) -> tuple[int, str, str]:
    code = admin.main(argv)
    out, err = capsys.readouterr()
    return code, out, err


def with_store[T](path: Path, fn: Callable[[SQLiteStore], Awaitable[T]]) -> T:
    async def go() -> T:
        store = SQLiteStore(path)
        await store.init()
        try:
            return await fn(store)
        finally:
            await store.close()

    return asyncio.run(go())


def test_invite_lifecycle(db: Path, capsys: pytest.CaptureFixture[str]) -> None:
    code, out, _ = run(
        capsys, "create-invite", "--label", "mina", "--daily-usd", "0.25", "--max-devices", "2"
    )
    assert code == 0
    match = CODE.search(out)
    assert match is not None
    invite_code = match.group(1)

    async def redeem(store: SQLiteStore) -> RedeemResult:
        return await store.redeem(
            security.hash_invite_code(invite_code), "tokhash", "iPhone", admin.budget.utcnow()
        )

    assert with_store(db, redeem).status == "ok"

    _, listing, _ = run(capsys, "list-invites")
    assert invite_code not in listing  # the code is never shown again
    (row,) = [line for line in listing.splitlines() if "mina" in line]
    assert "1/2" in row and "0.25" in row and "5.00 (default)" in row and "active" in row

    code, _, err = run(capsys, "create-invite", "--label", "mina")
    assert code == 1 and "already exists" in err

    assert (
        run(capsys, "set-caps", "mina", "--monthly-usd", "2")[1]
        .strip()
        .endswith("daily $0.25, monthly $2")
    )
    assert run(capsys, "set-caps", "mina")[0] == 1
    assert run(capsys, "set-caps", "nobody", "--daily-usd", "1")[0] == 1

    code, out, _ = run(capsys, "revoke-invite", "mina")
    assert code == 0 and "1 device token(s) invalidated" in out
    assert "revoked" in run(capsys, "list-invites")[1]
    assert with_store(db, lambda s: s.authenticate("tokhash")) is None


def test_reset_devices_by_id(db: Path, capsys: pytest.CaptureFixture[str]) -> None:
    _, out, _ = run(capsys, "create-invite", "--label", "jun")
    invite_id = out.split()[1]
    code, out, _ = run(capsys, "reset-devices", invite_id)
    assert code == 0 and "0 device token(s)" in out


def test_usage_report_and_pause(db: Path, capsys: pytest.CaptureFixture[str]) -> None:
    run(capsys, "create-invite", "--label", "mina")
    now = admin.budget.utcnow()
    limits = Limits(10**9, 10**9, 10**9)

    async def spend(store: SQLiteStore) -> None:
        (invite,) = await store.list_invites()
        for cost in (1_200_000, 300_000):
            held = await store.reserve(invite.id, 2_000_000, limits, now)
            assert isinstance(held, Reservation)
            await store.settle(held, cost, 1_000, 500)

    with_store(db, spend)
    _, out, _ = run(capsys, "usage")
    (row,) = [line for line in out.splitlines() if "mina" in line]
    assert row.split()[2:] == ["2", "2000", "1000", "1.5000"]
    assert "Global: $1.5000 of $25.00 cap (serving)" in out
    assert "mina" not in run(capsys, "usage", "--month", "2001-01")[1]

    assert run(capsys, "pause")[0] == 0
    assert "(PAUSED)" in run(capsys, "usage")[1]
    assert with_store(db, lambda s: s.reserve("x", 1, limits, now)) == "paused"
    run(capsys, "resume")
    assert "(serving)" in run(capsys, "usage")[1]
