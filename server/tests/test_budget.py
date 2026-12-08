from __future__ import annotations

from datetime import UTC, datetime, timedelta, timezone

import pytest
from pydantic import ValidationError

from langcoach_server import budget, security
from langcoach_server.budget import Price
from langcoach_server.config import DEFAULT_MODELS, Settings
from langcoach_server.models import Denial, Limits, Usage

from .conftest import make_settings


def test_cost_is_integer_micro_usd_and_rounds_up() -> None:
    price = Price.from_usd(0.30, 2.50)
    assert price.cost_micro(1_000_000, 0) == 300_000
    assert price.cost_micro(100, 50) == 155
    assert price.cost_micro(1, 0) == 1  # 0.3 micro-USD is never rounded down to free
    assert price.cost_micro(0, 0) == 0


def test_estimate_is_conservative_for_korean() -> None:
    korean, english = "안녕하세요" * 100, "hello" * 100
    assert budget.estimate_input_tokens([korean]) >= 2 * len(korean)
    assert budget.estimate_input_tokens([english]) >= len(english) // 2
    assert budget.estimate_input_tokens(["", "hi"]) == 49


@pytest.mark.parametrize(
    ("usage", "paused", "expected"),
    [
        (Usage(0, 0, 0), False, None),
        (Usage(90, 0, 0), False, None),  # exactly reaching a cap is allowed
        (Usage(91, 91, 91), False, Denial.DAILY),
        (Usage(0, 991, 991), False, Denial.MONTHLY),
        (Usage(91, 991, 991), False, Denial.MONTHLY),  # report the longer wait
        (Usage(0, 0, 9_991), False, Denial.GLOBAL),
        (Usage(91, 991, 9_991), False, Denial.GLOBAL),
        (Usage(0, 0, 0), True, Denial.PAUSED),
    ],
)
def test_check(usage: Usage, paused: bool, expected: Denial | None) -> None:
    limits = Limits(daily_micro=100, monthly_micro=1_000, global_micro=10_000)
    assert budget.check(10, usage, limits, paused=paused) is expected


def test_periods_are_utc_calendar_days_and_months() -> None:
    late = datetime(2026, 12, 31, 23, 59, 59, tzinfo=UTC)
    assert (budget.day_key(late), budget.month_key(late)) == ("2026-12-31", "2026-12")
    assert budget.next_day(late) == datetime(2027, 1, 1, tzinfo=UTC)
    assert budget.next_month(late) == datetime(2027, 1, 1, tzinfo=UTC)
    assert budget.next_month(datetime(2028, 2, 10, tzinfo=UTC)) == datetime(2028, 3, 1, tzinfo=UTC)
    # 08:30 on Jan 1 in Seoul is still Dec 31 in UTC.
    seoul = datetime(2027, 1, 1, 8, 30, tzinfo=timezone(timedelta(hours=9)))
    assert budget.day_key(seoul) == "2026-12-31"


# --- config -------------------------------------------------------------------


def test_defaults_per_provider_all_have_prices() -> None:
    for provider, models in DEFAULT_MODELS.items():
        settings = Settings(_env_file=None, provider=provider)
        assert (settings.chat_model, settings.quick_model) == (models["chat"], models["quick"])
    default = Settings(_env_file=None)
    assert default.provider == "gemini"
    assert default.model_for("chat") == "gemini-3.8-flash"
    assert default.model_for("quick") == "gemini-3.5-flash-lite"
    assert (default.max_output_tokens("chat"), default.max_output_tokens("quick")) == (1024, 2048)
    assert default.price_for("gemini-3.8-flash") == Price(1_500_000, 7_500_000)


def test_unknown_model_without_price_refuses_to_start() -> None:
    with pytest.raises(ValidationError, match="no price configured"):
        Settings(_env_file=None, chat_model="gemini-9-ultra")


def test_settings_from_environment(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("LANGCOACH_CHAT_MODEL", "gemini-9-ultra")
    monkeypatch.setenv("LANGCOACH_PRICES", '{"gemini-9-ultra": {"input": 1.5, "output": 6}}')
    monkeypatch.setenv("LANGCOACH_DAILY_USD", "0.25")
    monkeypatch.setenv("LANGCOACH_KILL_SWITCH", "true")
    monkeypatch.setenv("LANGCOACH_GEMINI_THINKING_BUDGET", "none")
    monkeypatch.setenv("LANGCOACH_GEMINI_THINKING_BUDGETS", '{"gemini-9-ultra": 256}')
    settings = Settings(_env_file=None)
    assert settings.gemini_thinking_table == {"gemini-3.5-flash-lite": None, "gemini-9-ultra": 256}
    assert settings.price_for("gemini-9-ultra") == Price(1_500_000, 6_000_000)
    assert settings.price_for("gemini-3.5-flash-lite") == Price(300_000, 2_500_000)
    assert settings.daily_usd == 0.25
    assert settings.kill_switch is True
    assert settings.gemini_thinking_budget is None


def test_api_key_is_not_in_settings_repr() -> None:
    assert "SECRET" not in repr(make_settings())


# --- invite codes and tokens --------------------------------------------------


def test_invite_code_shape_and_normalisation() -> None:
    code = security.new_invite_code()
    groups = code.split("-")
    assert [len(g) for g in groups] == [4, 4, 4, 4]
    assert set("".join(groups)) <= set(security.CROCKFORD)  # 16 symbols x 5 bits = 80 bits
    messy = f"  {code.lower().replace('-', ' ')} "
    assert security.hash_invite_code(messy) == security.hash_invite_code(code)
    assert security.normalize_invite_code("oil0-1") == "01101"
    assert security.new_invite_code() != code


def test_token_shape() -> None:
    token = security.new_token()
    assert token.startswith("lc_")
    assert len(token) >= 3 + 43  # 32 random bytes, urlsafe base64
    assert security.new_token() != token
