from __future__ import annotations

from datetime import datetime
from typing import Protocol

from ..models import Denial, Invite, Limits, Principal, RedeemResult, Reservation, Usage, UsageRow


class Store(Protocol):
    """Persistence for invites, device tokens, budgets, and rate limits.

    `reserve` is the only gate on spend and must be atomic: read usage, apply
    `budget.check`, and write the hold in one transaction. Counters always include
    outstanding holds, so a crash between `reserve` and `settle` errs towards over-counting.
    """

    async def init(self) -> None: ...
    async def close(self) -> None: ...

    # invites and tokens
    async def create_invite(self, invite: Invite) -> None: ...
    async def list_invites(self) -> list[Invite]: ...
    async def set_caps(
        self, invite_id: str, *, daily_micro: int | None, monthly_micro: int | None
    ) -> None:
        """Override caps for an invite; a None argument leaves that cap unchanged."""
        ...

    async def revoke_invite(self, invite_id: str) -> int:
        """Revoke the invite and its tokens; returns the number of tokens invalidated."""
        ...

    async def reset_devices(self, invite_id: str) -> int:
        """Invalidate the invite's tokens and free its device slots, keeping the invite."""
        ...

    async def forget_device(self, token_hash: str) -> bool:
        """Delete one device's token and device name, freeing its slot (the user turned
        Lang Coach Cloud off). Spend totals stay, so the caps still count what was used.
        Returns False if there was no such token."""
        ...

    async def redeem(
        self, code_hash: str, token_hash: str, device_name: str, now: datetime
    ) -> RedeemResult: ...
    async def authenticate(self, token_hash: str) -> Principal | None: ...

    # rate limiting
    async def hit_rate_limit(self, key: str, limit: int, window_seconds: int, now: datetime) -> int:
        """Count one hit in the current fixed window. Returns 0 if allowed, otherwise the
        number of seconds until the window resets."""
        ...

    # budget
    async def reserve(
        self, invite_id: str, micro: int, limits: Limits, now: datetime
    ) -> Reservation | Denial: ...
    async def settle(
        self, reservation: Reservation, actual_micro: int, input_tokens: int, output_tokens: int
    ) -> Usage:
        """Replace the hold with the actual cost and record the request in the ledger."""
        ...

    async def release(self, reservation: Reservation) -> None: ...
    async def get_usage(self, invite_id: str, now: datetime) -> Usage: ...

    # reporting and control
    async def usage_report(self, month: str) -> list[UsageRow]: ...
    async def global_usage(self, month: str) -> int: ...
    async def is_paused(self) -> bool: ...
    async def set_paused(self, paused: bool) -> None: ...
