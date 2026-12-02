"""Pure spend arithmetic. All money is integer micro-USD; nothing here does I/O."""

from __future__ import annotations

import math
from collections.abc import Iterable
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta

from .models import Denial, Limits, Usage

MICRO = 1_000_000

# Reservation heuristics. BPE tokenizers spend roughly one token (or more) per Hangul syllable,
# so non-ASCII text is reserved at 2 tokens/char and ASCII at 1 token per 2 chars. The estimate
# only sizes the hold; settlement uses the provider's reported usage.
ASCII_CHARS_PER_TOKEN = 2
TOKENS_PER_WIDE_CHAR = 2
TOKENS_PER_MESSAGE_OVERHEAD = 8
TOKENS_REQUEST_OVERHEAD = 32


@dataclass(frozen=True, slots=True)
class Price:
    """Micro-USD per 1M tokens (i.e. USD-per-1M-tokens times 1e6), kept integral."""

    input_micro_per_mtok: int
    output_micro_per_mtok: int

    @classmethod
    def from_usd(cls, input_usd_per_mtok: float, output_usd_per_mtok: float) -> Price:
        return cls(usd_to_micro(input_usd_per_mtok), usd_to_micro(output_usd_per_mtok))

    def cost_micro(self, input_tokens: int, output_tokens: int) -> int:
        total = (
            input_tokens * self.input_micro_per_mtok + output_tokens * self.output_micro_per_mtok
        )
        return -(-total // MICRO)  # ceil: never round spend down


def usd_to_micro(usd: float) -> int:
    return round(usd * MICRO)


def micro_to_usd(micro: int) -> float:
    return round(micro / MICRO, 6)


def estimate_input_tokens(texts: Iterable[str]) -> int:
    """Conservative token estimate for a system prompt plus messages."""
    tokens = TOKENS_REQUEST_OVERHEAD
    for text in texts:
        ascii_chars = sum(1 for ch in text if ch < "\x80")
        wide_chars = len(text) - ascii_chars
        tokens += (
            math.ceil(ascii_chars / ASCII_CHARS_PER_TOKEN)
            + wide_chars * TOKENS_PER_WIDE_CHAR
            + TOKENS_PER_MESSAGE_OVERHEAD
        )
    return tokens


def check(micro: int, usage: Usage, limits: Limits, *, paused: bool) -> Denial | None:
    """Decide whether `micro` more spend fits under every cap. Both stores call this inside
    their reservation transaction, so the policy lives in exactly one place."""
    if paused:
        return Denial.PAUSED
    if usage.global_micro + micro > limits.global_micro:
        return Denial.GLOBAL
    if usage.monthly_micro + micro > limits.monthly_micro:
        return Denial.MONTHLY
    if usage.daily_micro + micro > limits.daily_micro:
        return Denial.DAILY
    return None


def remaining(limit_micro: int, used_micro: int) -> int:
    return max(0, limit_micro - used_micro)


# --- periods (UTC calendar day / month) -------------------------------------


def utcnow() -> datetime:
    return datetime.now(UTC)


def day_key(now: datetime) -> str:
    return now.astimezone(UTC).strftime("%Y-%m-%d")


def month_key(now: datetime) -> str:
    return now.astimezone(UTC).strftime("%Y-%m")


def next_day(now: datetime) -> datetime:
    start = now.astimezone(UTC).replace(hour=0, minute=0, second=0, microsecond=0)
    return start + timedelta(days=1)


def next_month(now: datetime) -> datetime:
    start = now.astimezone(UTC).replace(day=1, hour=0, minute=0, second=0, microsecond=0)
    return (start + timedelta(days=32)).replace(day=1)
