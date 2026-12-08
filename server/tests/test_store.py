from __future__ import annotations

import asyncio
from datetime import timedelta

from langcoach_server import security
from langcoach_server.models import Denial, Invite, Limits, RedeemStatus, Reservation, Usage
from langcoach_server.store import Store

from .conftest import T0

LIMITS = Limits(daily_micro=100, monthly_micro=1_000, global_micro=10_000)


async def _invite(store: Store, label: str = "mina", **fields: object) -> tuple[Invite, str]:
    code = security.new_invite_code()
    invite = Invite(
        id=security.new_invite_id(),
        label=label,
        code_hash=security.hash_invite_code(code),
        max_devices=2,
        created_at=T0,
        **fields,  # type: ignore[arg-type]
    )
    await store.create_invite(invite)
    return invite, code


async def _hold(store: Store, micro: int, invite_id: str = "u1") -> Reservation:
    held = await store.reserve(invite_id, micro, LIMITS, T0)
    assert isinstance(held, Reservation)
    return held


async def test_redeem_and_authenticate(store: Store) -> None:
    invite, code = await _invite(store, daily_micro=123)
    code_hash = security.hash_invite_code(code)
    assert (await store.redeem("nope", "t0", "x", T0)).status is RedeemStatus.INVALID

    first = await store.redeem(code_hash, "t1", "iPhone", T0)
    assert (first.status, first.label) == (RedeemStatus.OK, "mina")
    assert (await store.redeem(code_hash, "t2", "Mac", T0)).status is RedeemStatus.OK
    assert (await store.redeem(code_hash, "t3", "iPad", T0)).status is RedeemStatus.DEVICE_LIMIT

    principal = await store.authenticate("t1")
    assert principal is not None
    assert (principal.invite_id, principal.label) == (invite.id, "mina")
    assert (principal.daily_micro, principal.monthly_micro) == (123, None)
    assert await store.authenticate("t3") is None
    assert await store.authenticate("unknown") is None
    assert [i.device_count for i in await store.list_invites()] == [2]


async def test_concurrent_redeems_respect_device_limit(store: Store) -> None:
    _, code = await _invite(store)
    code_hash = security.hash_invite_code(code)
    results = await asyncio.gather(*(store.redeem(code_hash, f"tok{i}", "d", T0) for i in range(8)))
    assert sorted(r.status for r in results).count(RedeemStatus.OK) == 2


async def test_revoke_invalidates_tokens_and_blocks_redeem(store: Store) -> None:
    invite, code = await _invite(store)
    code_hash = security.hash_invite_code(code)
    await store.redeem(code_hash, "t1", "d", T0)
    assert await store.revoke_invite(invite.id) == 1
    assert await store.authenticate("t1") is None
    assert (await store.redeem(code_hash, "t2", "d", T0)).status is RedeemStatus.REVOKED
    assert (await store.list_invites())[0].revoked is True


async def test_reset_devices_frees_slots(store: Store) -> None:
    invite, code = await _invite(store)
    code_hash = security.hash_invite_code(code)
    await store.redeem(code_hash, "t1", "d", T0)
    await store.redeem(code_hash, "t2", "d", T0)
    assert await store.reset_devices(invite.id) == 2
    assert await store.authenticate("t1") is None
    assert (await store.redeem(code_hash, "t3", "d", T0)).status is RedeemStatus.OK
    assert await store.authenticate("t3") is not None


async def test_forget_device_deletes_the_token_and_frees_its_slot(store: Store) -> None:
    _, code = await _invite(store)  # two devices allowed
    code_hash = security.hash_invite_code(code)
    await store.redeem(code_hash, "t1", "d", T0)
    await store.redeem(code_hash, "t2", "d", T0)
    assert await store.forget_device("t1") is True
    assert await store.forget_device("t1") is False
    assert await store.authenticate("t1") is None
    assert await store.authenticate("t2") is not None
    assert (await store.redeem(code_hash, "t3", "d", T0)).status is RedeemStatus.OK


async def test_set_caps_changes_only_what_is_given(store: Store) -> None:
    invite, code = await _invite(store, daily_micro=1, monthly_micro=2)
    await store.set_caps(invite.id, daily_micro=50, monthly_micro=None)
    await store.set_caps(invite.id, daily_micro=None, monthly_micro=None)
    updated = (await store.list_invites())[0]
    assert (updated.daily_micro, updated.monthly_micro) == (50, 2)
    await store.redeem(security.hash_invite_code(code), "t1", "d", T0)
    principal = await store.authenticate("t1")
    assert principal is not None and principal.daily_micro == 50


async def test_reserve_settle_release_math(store: Store) -> None:
    held = await _hold(store, 60)
    assert held == Reservation("u1", "2026-03-14", "2026-03", 60)
    assert await store.get_usage("u1", T0) == Usage(60, 60, 60)

    # A second hold that would overshoot is refused while the first is outstanding.
    assert await store.reserve("u1", 41, LIMITS, T0) is Denial.DAILY
    assert await store.get_usage("u1", T0) == Usage(60, 60, 60)

    assert await store.settle(held, 25, input_tokens=7, output_tokens=9) == Usage(25, 25, 25)
    other = await _hold(store, 75)
    await store.release(other)
    assert await store.get_usage("u1", T0) == Usage(25, 25, 25)

    (row,) = await store.usage_report("2026-03")
    assert (row.invite_id, row.day, row.requests) == ("u1", "2026-03-14", 1)
    assert (row.input_tokens, row.output_tokens, row.micro_usd) == (7, 9, 25)
    assert await store.global_usage("2026-03") == 25
    assert await store.usage_report("2026-04") == []


async def test_settle_can_exceed_the_hold(store: Store) -> None:
    held = await _hold(store, 10)
    assert await store.settle(held, 14, 1, 1) == Usage(14, 14, 14)


async def test_caps_are_scoped_to_day_month_and_user(store: Store) -> None:
    await store.settle(await _hold(store, 100), 100, 1, 1)
    assert await store.reserve("u1", 1, LIMITS, T0) is Denial.DAILY
    assert isinstance(await store.reserve("u2", 1, LIMITS, T0), Reservation)

    tomorrow = T0 + timedelta(days=1)
    assert await store.get_usage("u1", tomorrow) == Usage(0, 100, 101)
    assert isinstance(await store.reserve("u1", 100, LIMITS, tomorrow), Reservation)

    monthly = Limits(daily_micro=10_000, monthly_micro=250, global_micro=10_000)
    assert await store.reserve("u1", 51, monthly, tomorrow) is Denial.MONTHLY
    next_month = T0 + timedelta(days=31)
    assert await store.get_usage("u1", next_month) == Usage(0, 0, 0)
    assert isinstance(await store.reserve("u1", 50, monthly, next_month), Reservation)


async def test_global_cap_spans_users(store: Store) -> None:
    limits = Limits(daily_micro=100, monthly_micro=100, global_micro=150)
    assert isinstance(await store.reserve("u1", 100, limits, T0), Reservation)
    assert await store.reserve("u2", 51, limits, T0) is Denial.GLOBAL
    assert isinstance(await store.reserve("u2", 50, limits, T0), Reservation)
    assert await store.global_usage("2026-03") == 150


async def test_settlement_after_rollover_adjusts_the_original_period(store: Store) -> None:
    last_second = T0.replace(month=3, day=31, hour=23, minute=59, second=59)
    held = await store.reserve("u1", 80, LIMITS, last_second)
    assert isinstance(held, Reservation)
    await store.settle(held, 30, 1, 1)
    assert await store.get_usage("u1", last_second) == Usage(30, 30, 30)
    assert await store.get_usage("u1", last_second + timedelta(seconds=2)) == Usage(0, 0, 0)


async def test_concurrent_reservations_never_overshoot(store: Store) -> None:
    results = await asyncio.gather(*(store.reserve("u1", 10, LIMITS, T0) for _ in range(40)))
    held = [r for r in results if isinstance(r, Reservation)]
    assert len(held) == 10
    assert all(r is Denial.DAILY for r in results if not isinstance(r, Reservation))
    assert await store.get_usage("u1", T0) == Usage(100, 100, 100)

    # Racing settles and releases keep the counters exact.
    await asyncio.gather(
        *(store.settle(r, 3, 1, 2) for r in held[:5]), *(store.release(r) for r in held[5:])
    )
    assert await store.get_usage("u1", T0) == Usage(15, 15, 15)
    (row,) = await store.usage_report("2026-03")
    assert (row.requests, row.input_tokens, row.output_tokens, row.micro_usd) == (5, 5, 10, 15)


async def test_pause_flag_blocks_reservations(store: Store) -> None:
    assert await store.is_paused() is False
    await store.set_paused(True)
    assert await store.is_paused() is True
    assert await store.reserve("u1", 1, LIMITS, T0) is Denial.PAUSED
    await store.set_paused(False)
    assert isinstance(await store.reserve("u1", 1, LIMITS, T0), Reservation)


async def test_fixed_window_rate_limit(store: Store) -> None:
    start = T0.replace(second=0)
    assert [await store.hit_rate_limit("k", 3, 60, start) for _ in range(3)] == [0, 0, 0]
    assert await store.hit_rate_limit("k", 3, 60, start + timedelta(seconds=15)) == 45
    assert await store.hit_rate_limit("other", 3, 60, start) == 0
    assert await store.hit_rate_limit("k", 3, 60, start + timedelta(seconds=60)) == 0


async def test_concurrent_rate_limit_hits_are_counted_exactly(store: Store) -> None:
    results = await asyncio.gather(*(store.hit_rate_limit("k", 5, 60, T0) for _ in range(20)))
    assert results.count(0) == 5
