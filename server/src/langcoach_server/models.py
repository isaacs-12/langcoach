from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from enum import StrEnum
from typing import Literal

from pydantic import BaseModel, Field

Tier = Literal["chat", "quick"]

# --- domain -----------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Invite:
    id: str
    label: str
    code_hash: str
    max_devices: int
    created_at: datetime
    daily_micro: int | None = None  # None -> server default
    monthly_micro: int | None = None
    revoked: bool = False
    device_count: int = 0


@dataclass(frozen=True, slots=True)
class Principal:
    """The invited person a device token belongs to. Budgets are per invite, not per device."""

    invite_id: str
    label: str
    daily_micro: int | None
    monthly_micro: int | None


class RedeemStatus(StrEnum):
    OK = "ok"
    INVALID = "invalid_invite"
    REVOKED = "invite_revoked"
    DEVICE_LIMIT = "device_limit"


@dataclass(frozen=True, slots=True)
class RedeemResult:
    status: RedeemStatus
    label: str = ""


@dataclass(frozen=True, slots=True)
class Limits:
    daily_micro: int
    monthly_micro: int
    global_micro: int


@dataclass(frozen=True, slots=True)
class Usage:
    """Spend in micro-USD, including reservations that have not settled yet."""

    daily_micro: int = 0
    monthly_micro: int = 0
    global_micro: int = 0


class Denial(StrEnum):
    PAUSED = "paused"
    GLOBAL = "global"
    MONTHLY = "monthly"
    DAILY = "daily"


@dataclass(frozen=True, slots=True)
class Reservation:
    """A hold on budget. Carries its own period keys so settlement after a UTC day or month
    rollover adjusts the counters the hold was taken from."""

    invite_id: str
    day: str  # YYYY-MM-DD
    month: str  # YYYY-MM
    micro: int


@dataclass(frozen=True, slots=True)
class UsageRow:
    invite_id: str
    day: str
    requests: int
    input_tokens: int
    output_tokens: int
    micro_usd: int


# --- HTTP contract ----------------------------------------------------------


class RedeemRequest(BaseModel):
    invite_code: str = Field(min_length=1, max_length=64)
    device_name: str = Field(min_length=1, max_length=100)


class RegisterRequest(BaseModel):
    device_name: str = Field(min_length=1, max_length=100)


class RedeemResponse(BaseModel):
    token: str
    label: str


class ChatMessage(BaseModel):
    role: Literal["user", "assistant"]
    content: str


class ChatRequest(BaseModel):
    # Unknown fields (notably "model") are ignored: the client never chooses the model.
    tier: Tier
    system: str = ""
    messages: list[ChatMessage] = Field(min_length=1)
    temperature: float | None = Field(default=None, ge=0, le=2)


class ChatUsage(BaseModel):
    input_tokens: int
    output_tokens: int
    cost_usd: float


class ChatBudget(BaseModel):
    daily_remaining_usd: float
    monthly_remaining_usd: float


class ChatResponse(BaseModel):
    text: str
    usage: ChatUsage
    budget: ChatBudget


class PeriodUsage(BaseModel):
    used_usd: float
    limit_usd: float
    resets_at: datetime


class Models(BaseModel):
    chat: str
    quick: str


class MeResponse(BaseModel):
    label: str
    daily: PeriodUsage
    monthly: PeriodUsage
    models: Models
