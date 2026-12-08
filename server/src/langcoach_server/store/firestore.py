"""Firestore (native mode) store.

Layout:
    invites/{invite_id}              invite fields + device_count
    tokens/{sha256(token)}           invite_id, device_name, revoked
    usage_daily/{invite_id}_{day}    per-user per-day ledger (spend includes open holds)
    usage_monthly/{invite_id}_{month} per-user monthly spend
    usage_global/{month}             global monthly spend
    rate_limits/{key}:{window}       fixed-window counters (TTL field: expires_at)
    meta/control                     {"paused": bool}

All lookups on the request path are by document id, so no composite indexes are needed.
"""

from __future__ import annotations

from datetime import UTC, datetime
from typing import Any

from google.cloud import firestore
from google.cloud.firestore_v1.base_query import FieldFilter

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

_BATCH = 400  # Firestore allows 500 writes per batch


def _spend(snapshot: Any) -> int:
    return int((snapshot.to_dict() or {}).get("micro_usd", 0)) if snapshot.exists else 0


class FirestoreStore:
    def __init__(
        self,
        project: str | None = None,
        database: str | None = None,
        *,
        client: firestore.AsyncClient | None = None,
    ) -> None:
        self._db = client or firestore.AsyncClient(project=project, database=database)
        self._invites = self._db.collection("invites")
        self._tokens = self._db.collection("tokens")
        self._daily = self._db.collection("usage_daily")
        self._monthly = self._db.collection("usage_monthly")
        self._global = self._db.collection("usage_global")
        self._rates = self._db.collection("rate_limits")
        self._control = self._db.collection("meta").document("control")

    async def init(self) -> None:
        return None

    async def close(self) -> None:
        self._db.close()  # type: ignore[no-untyped-call]

    def _refs(self, invite_id: str, day: str, month: str) -> tuple[Any, Any, Any]:
        return (
            self._daily.document(f"{invite_id}_{day}"),
            self._monthly.document(f"{invite_id}_{month}"),
            self._global.document(month),
        )

    # --- invites and tokens -------------------------------------------------

    async def create_invite(self, invite: Invite) -> None:
        await self._invites.document(invite.id).create(
            {
                "label": invite.label,
                "code_hash": invite.code_hash,
                "max_devices": invite.max_devices,
                "daily_micro": invite.daily_micro,
                "monthly_micro": invite.monthly_micro,
                "revoked": invite.revoked,
                "created_at": invite.created_at,
                "device_count": 0,
            }
        )

    async def list_invites(self) -> list[Invite]:
        invites = []
        async for snap in self._invites.stream():
            d = snap.to_dict() or {}
            invites.append(
                Invite(
                    id=snap.id,
                    label=d["label"],
                    code_hash=d["code_hash"],
                    max_devices=d["max_devices"],
                    created_at=d["created_at"].astimezone(UTC),
                    daily_micro=d.get("daily_micro"),
                    monthly_micro=d.get("monthly_micro"),
                    revoked=bool(d.get("revoked")),
                    device_count=int(d.get("device_count", 0)),
                )
            )
        return sorted(invites, key=lambda i: (i.created_at, i.id))

    async def set_caps(
        self, invite_id: str, *, daily_micro: int | None, monthly_micro: int | None
    ) -> None:
        changes = {
            k: v
            for k, v in (("daily_micro", daily_micro), ("monthly_micro", monthly_micro))
            if v is not None
        }
        if changes:
            await self._invites.document(invite_id).update(changes)

    async def revoke_invite(self, invite_id: str) -> int:
        # The invite flag is what `authenticate` enforces, so revocation is effective as
        # soon as this first write lands; marking the tokens is bookkeeping.
        await self._invites.document(invite_id).update({"revoked": True})
        return await self._revoke_tokens(invite_id)

    async def reset_devices(self, invite_id: str) -> int:
        count = await self._revoke_tokens(invite_id)
        await self._invites.document(invite_id).update({"device_count": 0})
        return count

    async def forget_device(self, token_hash: str) -> bool:
        token_ref = self._tokens.document(token_hash)

        @firestore.async_transactional
        async def run(tx: Any) -> bool:
            token = await token_ref.get(transaction=tx)
            if not token.exists:
                return False
            t = token.to_dict() or {}
            invite_ref = self._invites.document(t["invite_id"])
            invite = await invite_ref.get(transaction=tx)
            tx.delete(token_ref)
            # A revoked token's slot was already freed (reset_devices zeroes the count).
            if invite.exists and not t.get("revoked"):
                devices = int((invite.to_dict() or {}).get("device_count", 0))
                tx.update(invite_ref, {"device_count": max(0, devices - 1)})
            return True

        forgotten: bool = await run(self._db.transaction())
        return forgotten

    async def _revoke_tokens(self, invite_id: str) -> int:
        query = self._tokens.where(filter=FieldFilter("invite_id", "==", invite_id))
        refs = [snap.reference async for snap in query.stream() if not snap.get("revoked")]
        for start in range(0, len(refs), _BATCH):
            batch = self._db.batch()
            for ref in refs[start : start + _BATCH]:
                batch.update(ref, {"revoked": True})
            await batch.commit()
        return len(refs)

    async def redeem(
        self, code_hash: str, token_hash: str, device_name: str, now: datetime
    ) -> RedeemResult:
        # code_hash is immutable, so resolving the invite id outside the transaction is safe;
        # the device-count check and token insert happen atomically inside it.
        query = self._invites.where(filter=FieldFilter("code_hash", "==", code_hash)).limit(1)
        matches = [snap async for snap in query.stream()]
        if not matches:
            return RedeemResult(RedeemStatus.INVALID)
        invite_ref = matches[0].reference
        token_ref = self._tokens.document(token_hash)

        @firestore.async_transactional
        async def run(tx: Any) -> RedeemResult:
            snap = await invite_ref.get(transaction=tx)
            d = snap.to_dict() or {}
            if not snap.exists:
                return RedeemResult(RedeemStatus.INVALID)
            if d.get("revoked"):
                return RedeemResult(RedeemStatus.REVOKED)
            devices = int(d.get("device_count", 0))
            if devices >= int(d["max_devices"]):
                return RedeemResult(RedeemStatus.DEVICE_LIMIT)
            tx.update(invite_ref, {"device_count": devices + 1})
            tx.set(
                token_ref,
                {
                    "invite_id": invite_ref.id,
                    "device_name": device_name,
                    "created_at": now,
                    "revoked": False,
                },
            )
            return RedeemResult(RedeemStatus.OK, d["label"])

        result: RedeemResult = await run(self._db.transaction())
        return result

    async def authenticate(self, token_hash: str) -> Principal | None:
        token = await self._tokens.document(token_hash).get()
        t = token.to_dict() or {}
        if not token.exists or t.get("revoked"):
            return None
        invite = await self._invites.document(t["invite_id"]).get()
        d = invite.to_dict() or {}
        if not invite.exists or d.get("revoked"):
            return None
        return Principal(invite.id, d["label"], d.get("daily_micro"), d.get("monthly_micro"))

    # --- rate limiting ------------------------------------------------------

    async def hit_rate_limit(self, key: str, limit: int, window_seconds: int, now: datetime) -> int:
        ts = int(now.timestamp())
        window = ts // window_seconds
        expires_at = (window + 1) * window_seconds
        ref = self._rates.document(f"{key}:{window_seconds}:{window}")

        @firestore.async_transactional
        async def run(tx: Any) -> int:
            snap = await ref.get(transaction=tx)
            count = int((snap.to_dict() or {}).get("count", 0)) if snap.exists else 0
            if count >= limit:
                return max(1, expires_at - ts)
            tx.set(
                ref,
                {"count": count + 1, "expires_at": datetime.fromtimestamp(expires_at, UTC)},
            )
            return 0

        retry_after: int = await run(self._db.transaction())
        return retry_after

    # --- budget -------------------------------------------------------------

    async def reserve(
        self, invite_id: str, micro: int, limits: Limits, now: datetime
    ) -> Reservation | Denial:
        day, month = budget.day_key(now), budget.month_key(now)
        daily_ref, monthly_ref, global_ref = self._refs(invite_id, day, month)

        @firestore.async_transactional
        async def run(tx: Any) -> Reservation | Denial:
            control = await self._control.get(transaction=tx)
            usage = Usage(
                _spend(await daily_ref.get(transaction=tx)),
                _spend(await monthly_ref.get(transaction=tx)),
                _spend(await global_ref.get(transaction=tx)),
            )
            paused = bool((control.to_dict() or {}).get("paused")) if control.exists else False
            denial = budget.check(micro, usage, limits, paused=paused)
            if denial is not None:
                return denial
            tx.set(
                daily_ref,
                {
                    "invite_id": invite_id,
                    "day": day,
                    "month": month,
                    "micro_usd": usage.daily_micro + micro,
                },
                merge=True,
            )
            tx.set(monthly_ref, {"micro_usd": usage.monthly_micro + micro}, merge=True)
            tx.set(global_ref, {"micro_usd": usage.global_micro + micro}, merge=True)
            return Reservation(invite_id, day, month, micro)

        result: Reservation | Denial = await run(self._db.transaction(max_attempts=10))
        return result

    async def settle(
        self, reservation: Reservation, actual_micro: int, input_tokens: int, output_tokens: int
    ) -> Usage:
        r = reservation
        delta = actual_micro - r.micro
        daily_ref, monthly_ref, global_ref = self._refs(r.invite_id, r.day, r.month)

        @firestore.async_transactional
        async def run(tx: Any) -> Usage:
            usage = Usage(
                _spend(await daily_ref.get(transaction=tx)) + delta,
                _spend(await monthly_ref.get(transaction=tx)) + delta,
                _spend(await global_ref.get(transaction=tx)) + delta,
            )
            tx.set(
                daily_ref,
                {
                    "invite_id": r.invite_id,
                    "day": r.day,
                    "month": r.month,
                    "micro_usd": usage.daily_micro,
                    "requests": firestore.Increment(1),
                    "input_tokens": firestore.Increment(input_tokens),
                    "output_tokens": firestore.Increment(output_tokens),
                },
                merge=True,
            )
            tx.set(monthly_ref, {"micro_usd": usage.monthly_micro}, merge=True)
            tx.set(global_ref, {"micro_usd": usage.global_micro}, merge=True)
            return usage

        result: Usage = await run(self._db.transaction(max_attempts=10))
        return result

    async def release(self, reservation: Reservation) -> None:
        r = reservation
        batch = self._db.batch()
        for ref in self._refs(r.invite_id, r.day, r.month):
            batch.set(ref, {"micro_usd": firestore.Increment(-r.micro)}, merge=True)
        await batch.commit()

    async def get_usage(self, invite_id: str, now: datetime) -> Usage:
        day, month = budget.day_key(now), budget.month_key(now)
        daily_ref, monthly_ref, global_ref = self._refs(invite_id, day, month)
        return Usage(
            _spend(await daily_ref.get()),
            _spend(await monthly_ref.get()),
            _spend(await global_ref.get()),
        )

    # --- reporting and control ----------------------------------------------

    async def usage_report(self, month: str) -> list[UsageRow]:
        query = self._daily.where(filter=FieldFilter("month", "==", month))
        rows = []
        async for snap in query.stream():
            d = snap.to_dict() or {}
            rows.append(
                UsageRow(
                    d["invite_id"],
                    d["day"],
                    int(d.get("requests", 0)),
                    int(d.get("input_tokens", 0)),
                    int(d.get("output_tokens", 0)),
                    int(d.get("micro_usd", 0)),
                )
            )
        return sorted(rows, key=lambda row: (row.day, row.invite_id))

    async def global_usage(self, month: str) -> int:
        return _spend(await self._global.document(month).get())

    async def is_paused(self) -> bool:
        snap = await self._control.get()
        return bool((snap.to_dict() or {}).get("paused")) if snap.exists else False

    async def set_paused(self, paused: bool) -> None:
        await self._control.set({"paused": paused}, merge=True)
