from __future__ import annotations

from pathlib import Path
from typing import Literal, Self

from pydantic import BaseModel, Field, SecretStr, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

from .budget import Price, usd_to_micro
from .models import Limits, Principal, Tier

ProviderName = Literal["gemini", "anthropic", "openai"]

# Model ids and prices go stale. Verify both against the provider's pricing page before
# deploying, and override with LANGCOACH_CHAT_MODEL / LANGCOACH_QUICK_MODEL / LANGCOACH_PRICES.
DEFAULT_MODELS: dict[ProviderName, dict[Tier, str]] = {
    "gemini": {"chat": "gemini-3.8-flash", "quick": "gemini-3.5-flash-lite"},
    "anthropic": {"chat": "claude-opus-5-5", "quick": "claude-haiku-5-5"},
    "openai": {"chat": "gpt-6.1-terra", "quick": "gpt-6-luna"},
}


class ModelPrice(BaseModel):
    """USD per 1M tokens."""

    input: float = Field(ge=0)
    output: float = Field(ge=0)


DEFAULT_PRICES: dict[str, ModelPrice] = {
    # gemini-3.8-flash is $0.75 / $3.75 until 2026-12-31; the 2027 list price is used so the
    # caps don't loosen when the introductory rate ends.
    "gemini-3.8-flash": ModelPrice(input=1.50, output=7.50),
    "gemini-3.5-flash-lite": ModelPrice(input=0.30, output=2.50),
    "claude-opus-5-5": ModelPrice(input=4.00, output=20.00),
    "claude-sonnet-5-5": ModelPrice(input=2.00, output=10.00),
    "claude-haiku-5-5": ModelPrice(input=0.10, output=0.50),
    "gpt-6.2-sol": ModelPrice(input=2.00, output=10.00),
    "gpt-6.1-terra": ModelPrice(input=1.00, output=5.00),
    "gpt-6-luna": ModelPrice(input=0.10, output=0.50),
}


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_prefix="LANGCOACH_", env_file=".env", extra="ignore", env_parse_none_str="none"
    )

    provider: ProviderName = "gemini"
    api_key: SecretStr | None = None
    chat_model: str = ""
    quick_model: str = ""
    prices: dict[str, ModelPrice] = Field(default_factory=dict)  # JSON; merged over defaults
    max_output_tokens_chat: int = Field(default=1024, gt=0)
    max_output_tokens_quick: int = Field(default=2048, gt=0)
    request_timeout_seconds: float = Field(default=60.0, gt=0)
    # Gemini thinking tokens are billed as output and count against maxOutputTokens; 0
    # disables thinking so replies are not truncated. "none" omits the field (required for
    # models that cannot disable thinking, e.g. Pro-class models).
    gemini_thinking_budget: int | None = 0
    anthropic_effort: Literal["low", "medium", "high", "xhigh", "max"] | None = "low"

    max_input_chars: int = Field(default=60_000, gt=0)
    max_messages: int = Field(default=80, gt=0)
    max_body_bytes: int = Field(default=1_000_000, gt=0)

    daily_usd: float = Field(default=0.50, ge=0)
    monthly_usd: float = Field(default=5.00, ge=0)
    global_monthly_usd: float = Field(default=25.00, ge=0)
    requests_per_minute: int = Field(default=20, gt=0)
    kill_switch: bool = False
    # A timed-out or half-read upstream call may still be billed by the provider, so by
    # default its reservation is kept (charged at the worst-case estimate), not released.
    charge_unknown_outcomes: bool = True

    max_devices: int = Field(default=4, gt=0)
    redeem_per_hour: int = Field(default=10, gt=0)
    # Number of proxies that append to X-Forwarded-For before the request reaches us.
    # 1 = Cloud Run's front end (run.app URL). 2 = external HTTPS load balancer + Cloud Run.
    # 0 = ignore the header and use the socket peer.
    trusted_proxy_hops: int = Field(default=1, ge=0)

    store: Literal["sqlite", "firestore"] = "sqlite"
    sqlite_path: Path = Path("langcoach.db")
    firestore_project: str | None = None
    firestore_database: str = "(default)"

    @model_validator(mode="after")
    def _resolve_models(self) -> Self:
        defaults = DEFAULT_MODELS[self.provider]
        self.chat_model = self.chat_model or defaults["chat"]
        self.quick_model = self.quick_model or defaults["quick"]
        table = self.price_table
        missing = sorted({self.chat_model, self.quick_model} - table.keys())
        if missing:
            raise ValueError(
                f"no price configured for model(s) {missing}; set LANGCOACH_PRICES, e.g. "
                '{"<model>": {"input": 0.30, "output": 2.50}} (USD per 1M tokens)'
            )
        return self

    @property
    def price_table(self) -> dict[str, ModelPrice]:
        return DEFAULT_PRICES | self.prices

    def model_for(self, tier: Tier) -> str:
        return self.chat_model if tier == "chat" else self.quick_model

    def price_for(self, model: str) -> Price:
        price = self.price_table[model]
        return Price.from_usd(price.input, price.output)

    def max_output_tokens(self, tier: Tier) -> int:
        return self.max_output_tokens_chat if tier == "chat" else self.max_output_tokens_quick

    def limits_for(self, principal: Principal) -> Limits:
        return Limits(
            daily_micro=_or(principal.daily_micro, usd_to_micro(self.daily_usd)),
            monthly_micro=_or(principal.monthly_micro, usd_to_micro(self.monthly_usd)),
            global_micro=usd_to_micro(self.global_monthly_usd),
        )


def _or(value: int | None, default: int) -> int:
    return default if value is None else value
