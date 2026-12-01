"""`langcoach-admin`: operate directly on the configured store."""

from __future__ import annotations

import argparse
import asyncio
import sys
from collections import defaultdict
from collections.abc import Awaitable, Callable, Sequence

from . import budget, security
from .config import Settings
from .models import Invite
from .store import Store, build_store


class AdminError(Exception):
    pass


def _usd(micro: int | None, default: float | None = None) -> str:
    if micro is None:
        return f"{default:.2f} (default)" if default is not None else "default"
    return f"{budget.micro_to_usd(micro):.4f}".rstrip("0").rstrip(".") or "0"


def _micro(usd: float | None) -> int | None:
    return None if usd is None else budget.usd_to_micro(usd)


async def _resolve(store: Store, ref: str) -> Invite:
    invites = await store.list_invites()
    matches = [i for i in invites if i.id == ref] or [i for i in invites if i.label == ref]
    if not matches:
        raise AdminError(f"no invite with id or label {ref!r}")
    if len(matches) > 1:
        ids = ", ".join(i.id for i in matches)
        raise AdminError(f"label {ref!r} is ambiguous; use an id ({ids})")
    return matches[0]


async def create_invite(store: Store, settings: Settings, args: argparse.Namespace) -> None:
    if any(i.label == args.label for i in await store.list_invites()):
        raise AdminError(f"an invite labelled {args.label!r} already exists")
    code = security.new_invite_code()
    invite = Invite(
        id=security.new_invite_id(),
        label=args.label,
        code_hash=security.hash_invite_code(code),
        max_devices=args.max_devices or settings.max_devices,
        created_at=budget.utcnow(),
        daily_micro=_micro(args.daily_usd),
        monthly_micro=_micro(args.monthly_usd),
    )
    await store.create_invite(invite)
    print(f"Invite {invite.id} for {invite.label!r} (max {invite.max_devices} devices)")
    print(f"Code (shown once): {code}")


async def list_invites(store: Store, settings: Settings, _: argparse.Namespace) -> None:
    print(f"{'ID':<10}{'LABEL':<20}{'DEVICES':<9}{'DAILY $':<17}{'MONTHLY $':<17}STATUS")
    for i in await store.list_invites():
        print(
            f"{i.id:<10}{i.label:<20}{f'{i.device_count}/{i.max_devices}':<9}"
            f"{_usd(i.daily_micro, settings.daily_usd):<17}"
            f"{_usd(i.monthly_micro, settings.monthly_usd):<17}"
            f"{'revoked' if i.revoked else 'active'}"
        )


async def revoke_invite(store: Store, _: Settings, args: argparse.Namespace) -> None:
    invite = await _resolve(store, args.invite)
    tokens = await store.revoke_invite(invite.id)
    print(f"Revoked {invite.id} ({invite.label}); {tokens} device token(s) invalidated")


async def reset_devices(store: Store, _: Settings, args: argparse.Namespace) -> None:
    invite = await _resolve(store, args.invite)
    tokens = await store.reset_devices(invite.id)
    print(f"Reset {invite.id} ({invite.label}); {tokens} device token(s) invalidated")


async def set_caps(store: Store, _: Settings, args: argparse.Namespace) -> None:
    if args.daily_usd is None and args.monthly_usd is None:
        raise AdminError("give --daily-usd and/or --monthly-usd")
    invite = await _resolve(store, args.invite)
    await store.set_caps(
        invite.id, daily_micro=_micro(args.daily_usd), monthly_micro=_micro(args.monthly_usd)
    )
    updated = await _resolve(store, invite.id)
    print(
        f"{updated.id} ({updated.label}): daily ${_usd(updated.daily_micro)}, "
        f"monthly ${_usd(updated.monthly_micro)}"
    )


async def usage(store: Store, settings: Settings, args: argparse.Namespace) -> None:
    month = args.month or budget.month_key(budget.utcnow())
    labels = {i.id: i.label for i in await store.list_invites()}
    totals: dict[str, list[int]] = defaultdict(lambda: [0, 0, 0, 0])
    for row in await store.usage_report(month):
        for idx, value in enumerate(
            (row.requests, row.input_tokens, row.output_tokens, row.micro_usd)
        ):
            totals[row.invite_id][idx] += value
    print(f"Usage for {month} (UTC)")
    print(f"{'ID':<10}{'LABEL':<20}{'REQUESTS':>9}{'IN TOK':>11}{'OUT TOK':>11}{'USD':>10}")
    for invite_id, (requests, tokens_in, tokens_out, micro) in sorted(
        totals.items(), key=lambda kv: -kv[1][3]
    ):
        print(
            f"{invite_id:<10}{labels.get(invite_id, '?'):<20}{requests:>9}{tokens_in:>11}"
            f"{tokens_out:>11}{budget.micro_to_usd(micro):>10.4f}"
        )
    spent = budget.micro_to_usd(await store.global_usage(month))
    state = "PAUSED" if settings.kill_switch or await store.is_paused() else "serving"
    print(f"Global: ${spent:.4f} of ${settings.global_monthly_usd:.2f} cap ({state})")
    print("Spend includes in-flight reservations; token counts cover settled requests.")


async def pause(store: Store, _: Settings, __: argparse.Namespace) -> None:
    await store.set_paused(True)
    print("Paused: /v1/chat now returns 503 service_paused")


async def resume(store: Store, _: Settings, __: argparse.Namespace) -> None:
    await store.set_paused(False)
    print("Resumed")


Command = Callable[[Store, Settings, argparse.Namespace], Awaitable[None]]


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="langcoach-admin", description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    def add(name: str, fn: Command, help_: str) -> argparse.ArgumentParser:
        p = sub.add_parser(name, help=help_)
        p.set_defaults(fn=fn)
        return p

    def caps(p: argparse.ArgumentParser) -> None:
        p.add_argument("--daily-usd", type=_non_negative, help="per-user daily cap override")
        p.add_argument("--monthly-usd", type=_non_negative, help="per-user monthly cap override")

    p = add("create-invite", create_invite, "create an invite and print its code once")
    p.add_argument("--label", required=True)
    p.add_argument("--max-devices", type=int)
    caps(p)
    add("list-invites", list_invites, "list invites")
    p = add("revoke-invite", revoke_invite, "revoke an invite and all of its device tokens")
    p.add_argument("invite", metavar="id-or-label")
    p = add(
        "reset-devices", reset_devices, "invalidate an invite's tokens so it can be re-redeemed"
    )
    p.add_argument("invite", metavar="id-or-label")
    p = add("set-caps", set_caps, "override an invite's caps")
    p.add_argument("invite", metavar="id-or-label")
    caps(p)
    p = add("usage", usage, "per-user and global spend for a month")
    p.add_argument("--month", metavar="YYYY-MM")
    add("pause", pause, "emergency kill switch: stop serving /v1/chat")
    add("resume", resume, "undo pause")
    return parser


def _non_negative(value: str) -> float:
    number = float(value)
    if number < 0:
        raise argparse.ArgumentTypeError("must be >= 0")
    return number


async def _run(args: argparse.Namespace) -> None:
    settings = Settings()
    store = build_store(settings)
    await store.init()
    try:
        await args.fn(store, settings, args)
    finally:
        await store.close()


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        asyncio.run(_run(args))
    except AdminError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
