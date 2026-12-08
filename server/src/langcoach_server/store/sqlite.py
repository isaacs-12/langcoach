from __future__ import annotations

import asyncio
import sqlite3
import threading
from collections.abc import Callable
from datetime import datetime
from pathlib import Path

from .. import budget
from ..models import (
    Denial,
    Invite,
    Limits,
    Principal,
    RedeemResult,
    RedeemStatus,
    Reservation,
    Usage,
    UsageRow,
)

_SCHEMA = """
CREATE TABLE IF NOT EXISTS invites (
    id TEXT PRIMARY KEY,
    label TEXT NOT NULL,
    code_hash TEXT NOT NULL UNIQUE,
    max_devices INTEGER NOT NULL,
    daily_micro INTEGER,
    monthly_micro INTEGER,
    revoked INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tokens (
    token_hash TEXT PRIMARY KEY,
    invite_id TEXT NOT NULL REFERENCES invites(id),
    device_name TEXT NOT NULL,
    created_at TEXT NOT NULL,
    revoked INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS tokens_by_invite ON tokens(invite_id);
CREATE TABLE IF NOT EXISTS usage_daily (
    invite_id TEXT NOT NULL,
    day TEXT NOT NULL,
    requests INTEGER NOT NULL DEFAULT 0,
    input_tokens INTEGER NOT NULL DEFAULT 0,
    output_tokens INTEGER NOT NULL DEFAULT 0,
    micro_usd INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (invite_id, day)
);
CREATE INDEX IF NOT EXISTS usage_by_day ON usage_daily(day);
CREATE TABLE IF NOT EXISTS rate_limits (
    key TEXT NOT NULL,
    window INTEGER NOT NULL,
    count INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    PRIMARY KEY (key, window)
);
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
"""

_ADD_SPEND = """
INSERT INTO usage_daily (invite_id, day, micro_usd) VALUES (?, ?, ?)
ON CONFLICT (invite_id, day) DO UPDATE SET micro_usd = micro_usd + excluded.micro_usd
"""


class SQLiteStore:
    """Single-connection SQLite store. Every operation is one BEGIN IMMEDIATE transaction
    run on a worker thread; a process-wide lock serializes them, and BEGIN IMMEDIATE
    serializes against other processes (e.g. the admin CLI) sharing the file."""

    def __init__(self, path: Path | str) -> None:
        self._path = str(path)
        self._lock = threading.Lock()
        self._conn: sqlite3.Connection | None = None

    async def init(self) -> None:
        def open_() -> None:
            conn = sqlite3.connect(
                self._path, isolation_level=None, check_same_thread=False, timeout=10
            )
            conn.row_factory = sqlite3.Row
            if self._path != ":memory:":
                conn.execute("PRAGMA journal_mode=WAL")
            conn.executescript(_SCHEMA)
            self._conn = conn

        await asyncio.to_thread(open_)

    async def close(self) -> None:
        if self._conn is not None:
            conn, self._conn = self._conn, None
            await asyncio.to_thread(conn.close)

    async def _tx[T](self, fn: Callable[[sqlite3.Connection], T]) -> T:
        def run() -> T:
            if self._conn is None:
                raise RuntimeError("store is not initialised")
            with self._lock:
                self._conn.execute("BEGIN IMMEDIATE")
                try:
                    result = fn(self._conn)
                except BaseException:
                    self._conn.execute("ROLLBACK")
                    raise
                self._conn.execute("COMMIT")
                return result

        return await asyncio.to_thread(run)

    # --- invites and tokens -------------------------------------------------

    async def create_invite(self, invite: Invite) -> None:
        await self._tx(
            lambda c: c.execute(
                "INSERT INTO invites (id, label, code_hash, max_devices, daily_micro,"
                " monthly_micro, revoked, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (
                    invite.id,
                    invite.label,
                    invite.code_hash,
                    invite.max_devices,
                    invite.daily_micro,
                    invite.monthly_micro,
                    int(invite.revoked),
                    invite.created_at.isoformat(),
                ),
            )
        )

    async def list_invites(self) -> list[Invite]:
        rows = await self._tx(
            lambda c: c.execute(
                "SELECT i.*, (SELECT COUNT(*) FROM tokens t WHERE t.invite_id = i.id"
                " AND t.revoked = 0) AS device_count FROM invites i ORDER BY i.created_at, i.id"
            ).fetchall()
        )
        return [
            Invite(
                id=r["id"],
                label=r["label"],
                code_hash=r["code_hash"],
                max_devices=r["max_devices"],
                created_at=datetime.fromisoformat(r["created_at"]),
                daily_micro=r["daily_micro"],
                monthly_micro=r["monthly_micro"],
                revoked=bool(r["revoked"]),
                device_count=r["device_count"],
            )
            for r in rows
        ]

    async def set_caps(
        self, invite_id: str, *, daily_micro: int | None, monthly_micro: int | None
    ) -> None:
        await self._tx(
            lambda c: c.execute(
                "UPDATE invites SET daily_micro = COALESCE(?, daily_micro),"
                " monthly_micro = COALESCE(?, monthly_micro) WHERE id = ?",
                (daily_micro, monthly_micro, invite_id),
            )
        )

    async def revoke_invite(self, invite_id: str) -> int:
        def run(c: sqlite3.Connection) -> int:
            c.execute("UPDATE invites SET revoked = 1 WHERE id = ?", (invite_id,))
            return _revoke_tokens(c, invite_id)

        return await self._tx(run)

    async def reset_devices(self, invite_id: str) -> int:
        return await self._tx(lambda c: _revoke_tokens(c, invite_id))

    async def forget_device(self, token_hash: str) -> bool:
        return await self._tx(
            lambda c: (
                c.execute("DELETE FROM tokens WHERE token_hash = ?", (token_hash,)).rowcount > 0
            )
        )

    async def redeem(
        self, code_hash: str, token_hash: str, device_name: str, now: datetime
    ) -> RedeemResult:
        def run(c: sqlite3.Connection) -> RedeemResult:
            invite = c.execute(
                "SELECT id, label, max_devices, revoked FROM invites WHERE code_hash = ?",
                (code_hash,),
            ).fetchone()
            if invite is None:
                return RedeemResult(RedeemStatus.INVALID)
            if invite["revoked"]:
                return RedeemResult(RedeemStatus.REVOKED)
            (devices,) = c.execute(
                "SELECT COUNT(*) FROM tokens WHERE invite_id = ? AND revoked = 0", (invite["id"],)
            ).fetchone()
            if devices >= invite["max_devices"]:
                return RedeemResult(RedeemStatus.DEVICE_LIMIT)
            c.execute(
                "INSERT INTO tokens (token_hash, invite_id, device_name, created_at)"
                " VALUES (?, ?, ?, ?)",
                (token_hash, invite["id"], device_name, now.isoformat()),
            )
            return RedeemResult(RedeemStatus.OK, invite["label"])

        return await self._tx(run)

    async def authenticate(self, token_hash: str) -> Principal | None:
        row = await self._tx(
            lambda c: c.execute(
                "SELECT i.id, i.label, i.daily_micro, i.monthly_micro FROM tokens t"
                " JOIN invites i ON i.id = t.invite_id"
                " WHERE t.token_hash = ? AND t.revoked = 0 AND i.revoked = 0",
                (token_hash,),
            ).fetchone()
        )
        if row is None:
            return None
        return Principal(row["id"], row["label"], row["daily_micro"], row["monthly_micro"])

    # --- rate limiting ------------------------------------------------------

    async def hit_rate_limit(self, key: str, limit: int, window_seconds: int, now: datetime) -> int:
        ts = int(now.timestamp())
        window = ts // window_seconds
        expires_at = (window + 1) * window_seconds

        def run(c: sqlite3.Connection) -> int:
            c.execute("DELETE FROM rate_limits WHERE expires_at <= ?", (ts,))
            row = c.execute(
                "SELECT count FROM rate_limits WHERE key = ? AND window = ?", (key, window)
            ).fetchone()
            if row is not None and row["count"] >= limit:
                return max(1, expires_at - ts)
            c.execute(
                "INSERT INTO rate_limits (key, window, count, expires_at) VALUES (?, ?, 1, ?)"
                " ON CONFLICT (key, window) DO UPDATE SET count = count + 1",
                (key, window, expires_at),
            )
            return 0

        return await self._tx(run)

    # --- budget -------------------------------------------------------------

    async def reserve(
        self, invite_id: str, micro: int, limits: Limits, now: datetime
    ) -> Reservation | Denial:
        day, month = budget.day_key(now), budget.month_key(now)

        def run(c: sqlite3.Connection) -> Reservation | Denial:
            denial = budget.check(
                micro, _usage(c, invite_id, day, month), limits, paused=_paused(c)
            )
            if denial is not None:
                return denial
            c.execute(_ADD_SPEND, (invite_id, day, micro))
            return Reservation(invite_id, day, month, micro)

        return await self._tx(run)

    async def settle(
        self, reservation: Reservation, actual_micro: int, input_tokens: int, output_tokens: int
    ) -> Usage:
        r = reservation

        def run(c: sqlite3.Connection) -> Usage:
            c.execute(_ADD_SPEND, (r.invite_id, r.day, actual_micro - r.micro))
            c.execute(
                "UPDATE usage_daily SET requests = requests + 1, input_tokens = input_tokens + ?,"
                " output_tokens = output_tokens + ? WHERE invite_id = ? AND day = ?",
                (input_tokens, output_tokens, r.invite_id, r.day),
            )
            return _usage(c, r.invite_id, r.day, r.month)

        return await self._tx(run)

    async def release(self, reservation: Reservation) -> None:
        r = reservation
        await self._tx(lambda c: c.execute(_ADD_SPEND, (r.invite_id, r.day, -r.micro)))

    async def get_usage(self, invite_id: str, now: datetime) -> Usage:
        day, month = budget.day_key(now), budget.month_key(now)
        return await self._tx(lambda c: _usage(c, invite_id, day, month))

    # --- reporting and control ----------------------------------------------

    async def usage_report(self, month: str) -> list[UsageRow]:
        rows = await self._tx(
            lambda c: c.execute(
                "SELECT * FROM usage_daily WHERE substr(day, 1, 7) = ? ORDER BY day, invite_id",
                (month,),
            ).fetchall()
        )
        return [
            UsageRow(
                r["invite_id"],
                r["day"],
                r["requests"],
                r["input_tokens"],
                r["output_tokens"],
                r["micro_usd"],
            )
            for r in rows
        ]

    async def global_usage(self, month: str) -> int:
        return await self._tx(lambda c: _global(c, month))

    async def is_paused(self) -> bool:
        return await self._tx(_paused)

    async def set_paused(self, paused: bool) -> None:
        await self._tx(
            lambda c: c.execute(
                "INSERT INTO meta (key, value) VALUES ('paused', ?)"
                " ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                ("1" if paused else "0",),
            )
        )


def _revoke_tokens(c: sqlite3.Connection, invite_id: str) -> int:
    return c.execute(
        "UPDATE tokens SET revoked = 1 WHERE invite_id = ? AND revoked = 0", (invite_id,)
    ).rowcount


def _paused(c: sqlite3.Connection) -> bool:
    row = c.execute("SELECT value FROM meta WHERE key = 'paused'").fetchone()
    return row is not None and row["value"] == "1"


def _global(c: sqlite3.Connection, month: str) -> int:
    (total,) = c.execute(
        "SELECT COALESCE(SUM(micro_usd), 0) FROM usage_daily WHERE substr(day, 1, 7) = ?", (month,)
    ).fetchone()
    return int(total)


def _usage(c: sqlite3.Connection, invite_id: str, day: str, month: str) -> Usage:
    daily, monthly = c.execute(
        "SELECT COALESCE(SUM(CASE WHEN day = ? THEN micro_usd END), 0), COALESCE(SUM(micro_usd), 0)"
        " FROM usage_daily WHERE invite_id = ? AND substr(day, 1, 7) = ?",
        (day, invite_id, month),
    ).fetchone()
    return Usage(int(daily), int(monthly), _global(c, month))
