from __future__ import annotations

import asyncio
import json
import logging
from typing import Any

import httpx
import pytest

from langcoach_server import security
from langcoach_server.models import Usage

from .conftest import API_KEY, Clock, Harness, bearer, chat_body, gemini_reply

WORST = 149_000  # chat_body("hi"): (49 estimated input + 100 max output) tokens x 1000 micro-USD
ACTUAL = 30_000  # default upstream reply: (10 + 20) tokens x 1000 micro-USD


def error(response: httpx.Response) -> dict[str, Any]:
    body = response.json()
    assert set(body) == {"error"}
    assert {"code", "message"} <= set(body["error"])
    return body["error"]


async def test_healthz(harness: Harness) -> None:
    async with harness.client() as client:
        response = await client.get("/healthz")
    assert (response.status_code, response.json()) == (200, {"ok": True})


# --- redeem -------------------------------------------------------------------


async def test_redeem_returns_a_token_once_and_stores_only_its_hash(harness: Harness) -> None:
    code = await harness.invite("mina")
    async with harness.client() as client:
        response = await client.post(
            "/v1/auth/redeem",
            json={"invite_code": code.lower().replace("-", " "), "device_name": "Mina's iPhone"},
        )
        assert response.status_code == 200
        body = response.json()
        assert set(body) == {"token", "label"}
        assert body["label"] == "mina"
        assert body["token"].startswith("lc_") and len(body["token"]) >= 46

        me = await client.get("/v1/me", headers=bearer(body["token"]))
        assert me.status_code == 200

    assert await harness.store.authenticate(body["token"]) is None  # not stored in the clear
    assert await harness.store.authenticate(security.sha256(body["token"])) is not None


async def test_redeem_errors(harness: Harness) -> None:
    code = await harness.invite("mina", max_devices=1)
    revoked = await harness.invite("jun")
    await harness.store.revoke_invite(await harness.invite_id("jun"))

    async def redeem(client: httpx.AsyncClient, invite_code: str) -> httpx.Response:
        return await client.post(
            "/v1/auth/redeem", json={"invite_code": invite_code, "device_name": "d"}
        )

    async with harness.client() as client:
        unknown = await redeem(client, "AAAA-BBBB-CCCC-DDDD")
        assert (unknown.status_code, error(unknown)["code"]) == (404, "invalid_invite")
        gone = await redeem(client, revoked)
        assert (gone.status_code, error(gone)["code"]) == (403, "invite_revoked")
        assert (await redeem(client, code)).status_code == 200
        full = await redeem(client, code)
        assert (full.status_code, error(full)["code"]) == (409, "device_limit")
        invalid = await client.post("/v1/auth/redeem", json={"invite_code": code})
        assert (invalid.status_code, error(invalid)["code"]) == (422, "invalid_request")


async def test_redeem_is_rate_limited_per_client_ip(harness: Harness) -> None:
    def attempt(client: httpx.AsyncClient, forwarded: str) -> Any:
        return client.post(
            "/v1/auth/redeem",
            json={"invite_code": "AAAA-BBBB-CCCC-DDDD", "device_name": "d"},
            headers={"X-Forwarded-For": forwarded},
        )

    async with harness.client(redeem_per_hour=3) as client:
        # The left-most entries are client-supplied and must not let a caller dodge the limit.
        statuses = [
            (await attempt(client, f"9.9.9.{i}, 203.0.113.7")).status_code for i in range(4)
        ]
        assert statuses == [404, 404, 404, 429]
        limited = await attempt(client, "203.0.113.7")
        assert error(limited)["code"] == "rate_limited"
        assert 0 < int(limited.headers["Retry-After"]) <= 3600

        assert (await attempt(client, "203.0.113.8")).status_code == 404
        harness.clock.advance(hours=1)
        assert (await attempt(client, "203.0.113.7")).status_code == 404


@pytest.mark.parametrize(
    ("hops", "forwarded", "expected"),
    [
        (1, "1.1.1.1, 203.0.113.7", "203.0.113.7"),
        (2, "1.1.1.1, 203.0.113.7, 35.191.0.1", "203.0.113.7"),
        (2, "203.0.113.7", "10.0.0.9"),  # too few hops: fall back to the socket peer
        (0, "203.0.113.7", "10.0.0.9"),
        (1, None, "10.0.0.9"),
        (1, "2001:db8:1:2:aaaa:bbbb:cccc:dddd", "2001:db8:1:2::"),  # bucketed by /64
        (1, "not-an-ip", "unknown"),
    ],
)
def test_client_ip(hops: int, forwarded: str | None, expected: str) -> None:
    from starlette.requests import Request

    headers = [(b"x-forwarded-for", forwarded.encode())] if forwarded else []
    request = Request({"type": "http", "headers": headers, "client": ("10.0.0.9", 1)})
    assert security.client_ip(request, hops) == expected


# --- auth ---------------------------------------------------------------------


@pytest.mark.parametrize(
    "headers",
    [
        {},
        {"Authorization": "Bearer lc_definitely-not-a-real-token"},
        {"Authorization": "Bearer "},
        {"Authorization": "Basic abc"},
        {"Authorization": "lc_abc"},
    ],
)
async def test_bad_tokens_are_rejected(harness: Harness, headers: dict[str, str]) -> None:
    async with harness.client() as client:
        for response in (
            await client.get("/v1/me", headers=headers),
            await client.post("/v1/chat", json=chat_body(), headers=headers),
            await client.post("/v1/chat", json={"nonsense": True}, headers=headers),
        ):
            assert (response.status_code, error(response)["code"]) == (401, "invalid_token")
    assert harness.upstream.requests == []


async def test_revoked_invite_tokens_stop_working(harness: Harness) -> None:
    token = await harness.token()
    async with harness.client() as client:
        assert (await client.get("/v1/me", headers=bearer(token))).status_code == 200
        await harness.store.revoke_invite(await harness.invite_id())
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    assert (response.status_code, error(response)["code"]) == (401, "invalid_token")
    assert harness.upstream.requests == []


async def test_unknown_routes_use_the_error_envelope(harness: Harness) -> None:
    async with harness.client() as client:
        missing = await client.get("/nope")
        wrong_method = await client.get("/v1/chat")
    assert (missing.status_code, error(missing)["code"]) == (404, "not_found")
    assert (wrong_method.status_code, error(wrong_method)["code"]) == (405, "method_not_allowed")


# --- /v1/me -------------------------------------------------------------------


async def test_me_reports_usage_limits_and_models(harness: Harness) -> None:
    token = await harness.token("mina", daily_micro=250_000)
    async with harness.client() as client:
        await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        response = await client.get("/v1/me", headers=bearer(token))
    assert response.json() == {
        "label": "mina",
        "daily": {"used_usd": 0.03, "limit_usd": 0.25, "resets_at": "2026-03-15T00:00:00Z"},
        "monthly": {"used_usd": 0.03, "limit_usd": 5.0, "resets_at": "2026-04-01T00:00:00Z"},
        "models": {"chat": "test-chat", "quick": "test-quick"},
    }


# --- /v1/chat -----------------------------------------------------------------


async def test_chat_happy_path(harness: Harness) -> None:
    token = await harness.token()
    async with harness.client() as client:
        response = await client.post(
            "/v1/chat",
            json={
                "tier": "chat",
                "system": "You are a Korean tutor.",
                "messages": [
                    {"role": "user", "content": "안녕"},
                    {"role": "assistant", "content": "안녕하세요!"},
                    {"role": "user", "content": "뭐 해요?"},
                ],
                "temperature": 0.4,
            },
            headers=bearer(token),
        )
    assert response.status_code == 200
    assert response.json() == {
        "text": "안녕하세요",
        "usage": {"input_tokens": 10, "output_tokens": 20, "cost_usd": 0.03},
        "budget": {"daily_remaining_usd": 0.47, "monthly_remaining_usd": 4.97},
    }

    (sent,) = harness.upstream.requests
    assert sent.url.path.endswith("/models/test-chat:generateContent")
    assert sent.headers["x-goog-api-key"] == API_KEY
    assert API_KEY not in str(sent.url)
    payload = json.loads(sent.content)
    assert payload["system_instruction"] == {"parts": [{"text": "You are a Korean tutor."}]}
    assert [c["role"] for c in payload["contents"]] == ["user", "model", "user"]
    assert payload["generationConfig"]["maxOutputTokens"] == 100
    assert payload["generationConfig"]["temperature"] == 0.4


async def test_tier_selects_the_model_and_the_client_cannot(harness: Harness) -> None:
    token = await harness.token()
    async with harness.client() as client:
        quick = await client.post(
            "/v1/chat",
            json=chat_body(tier="quick", model="gemini-4-carbon", max_output_tokens=999_999),
            headers=bearer(token),
        )
        unknown = await client.post("/v1/chat", json=chat_body(tier="pro"), headers=bearer(token))
        no_tier = await client.post(
            "/v1/chat", json={"messages": [{"role": "user", "content": "x"}]}, headers=bearer(token)
        )
        bad_role = await client.post(
            "/v1/chat",
            json={"tier": "chat", "messages": [{"role": "system", "content": "x"}]},
            headers=bearer(token),
        )
    assert quick.status_code == 200
    assert quick.json()["usage"]["cost_usd"] == 0.003  # quick-tier price, not chat
    for response in (unknown, no_tier, bad_role):
        assert (response.status_code, error(response)["code"]) == (422, "invalid_request")

    (sent,) = harness.upstream.requests
    assert sent.url.path.endswith("/models/test-quick:generateContent")
    assert json.loads(sent.content)["generationConfig"]["maxOutputTokens"] == 200
    assert b"gemini-4-carbon" not in sent.content and b"999999" not in sent.content


async def test_daily_budget_exceeded(harness: Harness) -> None:
    token = await harness.token()
    # Room for one worst-case hold; after it settles at 30k, a second 149k hold does not fit.
    async with harness.client(daily_usd=0.17) as client:
        first = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        second = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        assert first.status_code == 200
        assert second.status_code == 429
        err = error(second)
        assert err["code"] == "budget_exceeded"
        assert err["resets_at"] == "2026-03-15T00:00:00Z"
        assert "today's AI allowance" in err["message"]
        assert len(harness.upstream.requests) == 1

        harness.clock.advance(days=1)
        again = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        assert again.status_code == 200


async def test_monthly_budget_exceeded(harness: Harness) -> None:
    token = await harness.token()
    async with harness.client(monthly_usd=0.17) as client:
        await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        harness.clock.advance(days=1)  # a new day does not help
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    err = error(response)
    assert (response.status_code, err["code"]) == (429, "budget_exceeded")
    assert err["resets_at"] == "2026-04-01T00:00:00Z"
    assert "this month's AI allowance" in err["message"]


async def test_per_invite_caps_override_defaults(harness: Harness) -> None:
    generous = await harness.token("mina", daily_micro=1_000_000)
    tight = await harness.token("jun", daily_micro=100_000)
    async with harness.client(daily_usd=0.17) as client:
        statuses = [
            (await client.post("/v1/chat", json=chat_body(), headers=bearer(generous))).status_code
            for _ in range(3)
        ]
        refused = await client.post("/v1/chat", json=chat_body(), headers=bearer(tight))
    assert statuses == [200, 200, 200]
    assert (refused.status_code, error(refused)["code"]) == (429, "budget_exceeded")


async def test_global_cap_pauses_the_service_for_everyone(harness: Harness) -> None:
    mina, jun = await harness.token("mina"), await harness.token("jun")
    async with harness.client(global_monthly_usd=0.17) as client:
        first = await client.post("/v1/chat", json=chat_body(), headers=bearer(mina))
        second = await client.post("/v1/chat", json=chat_body(), headers=bearer(jun))
    assert first.status_code == 200
    assert (second.status_code, error(second)["code"]) == (503, "service_paused")
    assert len(harness.upstream.requests) == 1


async def test_kill_switch(harness: Harness) -> None:
    token = await harness.token()
    async with harness.client(kill_switch=True) as client:
        env_switch = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        assert (await client.get("/healthz")).status_code == 200
    await harness.store.set_paused(True)
    async with harness.client() as client:
        store_switch = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        await harness.store.set_paused(False)
        resumed = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    for response in (env_switch, store_switch):
        assert (response.status_code, error(response)["code"]) == (503, "service_paused")
    assert resumed.status_code == 200
    assert len(harness.upstream.requests) == 1


async def test_user_rate_limit(harness: Harness) -> None:
    mina, jun = await harness.token("mina"), await harness.token("jun")
    async with harness.client(requests_per_minute=2) as client:
        statuses = [
            (await client.post("/v1/chat", json=chat_body(), headers=bearer(mina))).status_code
            for _ in range(2)
        ]
        limited = await client.post("/v1/chat", json=chat_body(), headers=bearer(mina))
        other = await client.post("/v1/chat", json=chat_body(), headers=bearer(jun))
        assert statuses == [200, 200]
        assert (limited.status_code, error(limited)["code"]) == (429, "rate_limited")
        assert limited.headers["Retry-After"] == "30"  # the clock starts at hh:mm:30
        assert other.status_code == 200

        harness.clock.advance(seconds=30)
        assert (
            await client.post("/v1/chat", json=chat_body(), headers=bearer(mina))
        ).status_code == 200
    assert len(harness.upstream.requests) == 4


async def test_oversize_requests_are_rejected_before_any_spend(harness: Harness) -> None:
    token = await harness.token()
    turn = {"role": "user", "content": "x"}
    async with harness.client(max_input_chars=50, max_messages=3, max_body_bytes=2_000) as client:
        fits = await client.post("/v1/chat", json=chat_body("가" * 50), headers=bearer(token))
        too_many_chars = await client.post(
            "/v1/chat", json=chat_body("가" * 40, system="s" * 11), headers=bearer(token)
        )
        too_many_messages = await client.post(
            "/v1/chat", json={"tier": "chat", "messages": [turn] * 4}, headers=bearer(token)
        )
        huge_body = await client.post(
            "/v1/chat", json=chat_body("x" * 5_000), headers=bearer(token)
        )

        async def chunks() -> Any:
            for _ in range(50):
                yield b"x" * 100

        streamed = await client.post("/v1/chat", content=chunks(), headers=bearer(token))
    assert fits.status_code == 200
    for response in (too_many_chars, too_many_messages, huge_body, streamed):
        assert (response.status_code, error(response)["code"]) == (413, "request_too_large")
    assert len(harness.upstream.requests) == 1
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage.daily_micro == ACTUAL


async def test_missing_usage_keeps_the_conservative_estimate(harness: Harness) -> None:
    token = await harness.token()
    harness.upstream.handler = lambda _: httpx.Response(
        200, json={"candidates": [{"content": {"parts": [{"text": "네"}]}}]}
    )
    async with harness.client() as client:
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    assert response.json()["usage"] == {"input_tokens": 49, "output_tokens": 100, "cost_usd": 0.149}
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage == Usage(WORST, WORST, WORST)


async def test_thinking_tokens_are_billed_as_output(harness: Harness) -> None:
    token = await harness.token()
    reply = gemini_reply()
    reply["usageMetadata"]["thoughtsTokenCount"] = 30
    harness.upstream.handler = lambda _: httpx.Response(200, json=reply)
    async with harness.client() as client:
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    assert response.json()["usage"] == {"input_tokens": 10, "output_tokens": 50, "cost_usd": 0.06}


async def test_concurrent_requests_cannot_overshoot_the_cap(harness: Harness) -> None:
    token = await harness.token()
    in_flight = 0
    peak = 0

    async def slow(_: httpx.Request) -> httpx.Response:
        nonlocal in_flight, peak
        in_flight += 1
        peak = max(peak, in_flight)
        await asyncio.sleep(0.05)
        in_flight -= 1
        return httpx.Response(200, json=gemini_reply())

    harness.upstream.handler = slow
    # 0.50 USD allows three simultaneous 0.149 USD holds and not a fourth.
    async with harness.client(daily_usd=0.50, requests_per_minute=1000) as client:
        responses = await asyncio.gather(
            *(client.post("/v1/chat", json=chat_body(), headers=bearer(token)) for _ in range(25))
        )
    statuses = sorted(r.status_code for r in responses)
    assert statuses == [200] * 3 + [429] * 22
    assert len(harness.upstream.requests) == 3
    assert peak == 3
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage == Usage(3 * ACTUAL, 3 * ACTUAL, 3 * ACTUAL)


# --- upstream failures --------------------------------------------------------


async def test_upstream_error_is_sanitised_and_releases_the_hold(harness: Harness) -> None:
    token = await harness.token()
    harness.upstream.handler = lambda request: httpx.Response(
        400,
        json={
            "error": {
                "code": 400,
                "message": f"API key {request.headers['x-goog-api-key']} is invalid",
                "status": "INVALID_ARGUMENT",
            }
        },
    )
    async with harness.client() as client:
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    err = error(response)
    assert (response.status_code, err["code"]) == (502, "upstream_error")
    assert err["message"] == "The AI provider returned HTTP 400 (INVALID_ARGUMENT)."
    assert API_KEY not in response.text and "SECRET" not in response.text
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage == Usage(0, 0, 0)


async def test_hostile_upstream_error_fields_are_dropped(harness: Harness) -> None:
    token = await harness.token()
    harness.upstream.handler = lambda _: httpx.Response(
        500, json={"error": {"status": f"key={API_KEY} leaked", "type": ["x"]}}
    )
    async with harness.client() as client:
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    assert error(response)["message"] == "The AI provider returned HTTP 500."
    assert API_KEY not in response.text


async def test_upstream_read_timeout_maps_to_504_and_keeps_the_hold(harness: Harness) -> None:
    token = await harness.token()

    def timeout(request: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("slow", request=request)

    harness.upstream.handler = timeout
    async with harness.client() as client:
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    assert (response.status_code, error(response)["code"]) == (504, "upstream_timeout")
    # The provider may have billed the call, so it is charged at the worst-case estimate.
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage == Usage(WORST, WORST, WORST)


async def test_timeout_charging_can_be_disabled(harness: Harness) -> None:
    token = await harness.token()

    def timeout(request: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("slow", request=request)

    harness.upstream.handler = timeout
    async with harness.client(charge_unknown_outcomes=False) as client:
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    assert response.status_code == 504
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage == Usage(0, 0, 0)


async def test_connection_failures_release_the_hold(harness: Harness) -> None:
    token = await harness.token()
    errors = iter([httpx.ConnectTimeout("no route"), httpx.ConnectError("refused")])

    def fail(_: httpx.Request) -> httpx.Response:
        raise next(errors)

    harness.upstream.handler = fail
    async with harness.client() as client:
        timed_out = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        refused = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    assert (timed_out.status_code, error(timed_out)["code"]) == (504, "upstream_timeout")
    assert (refused.status_code, error(refused)["code"]) == (502, "upstream_error")
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage == Usage(0, 0, 0)


async def test_blocked_reply_is_an_error_but_still_charged_at_actual_usage(
    harness: Harness,
) -> None:
    token = await harness.token()
    harness.upstream.handler = lambda _: httpx.Response(
        200,
        json={
            "promptFeedback": {"blockReason": "SAFETY"},
            "usageMetadata": {"promptTokenCount": 12},
        },
    )
    async with harness.client() as client:
        response = await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
    err = error(response)
    assert (response.status_code, err["code"]) == (502, "upstream_error")
    assert err["message"] == "The AI provider returned no text (SAFETY)."
    usage = await harness.store.get_usage(await harness.invite_id(), harness.clock())
    assert usage.daily_micro == 12_000


# --- logging ------------------------------------------------------------------


async def test_request_log_has_metrics_but_no_prompts_or_secrets(harness: Harness) -> None:
    records: list[logging.LogRecord] = []

    class Capture(logging.Handler):
        def emit(self, record: logging.LogRecord) -> None:
            records.append(record)

    token = await harness.token()
    handler = Capture()
    logger = logging.getLogger("langcoach")
    async with harness.client(requests_per_minute=1) as client:
        logger.addHandler(handler)
        try:
            await client.post(
                "/v1/chat", json=chat_body("비밀 프롬프트", system="tutor"), headers=bearer(token)
            )
            await client.post("/v1/chat", json=chat_body(), headers=bearer(token))
        finally:
            logger.removeHandler(handler)

    formatter = logger.handlers[0].formatter
    assert formatter is not None
    lines = [json.loads(formatter.format(r)) for r in records]
    ok, limited = lines
    assert ok["severity"] == "INFO"
    assert {k: ok[k] for k in ("event", "user", "tier", "model", "status")} == {
        "event": "chat",
        "user": "mina",
        "tier": "chat",
        "model": "test-chat",
        "status": 200,
    }
    assert (ok["input_tokens"], ok["output_tokens"], ok["cost_micro"]) == (10, 20, ACTUAL)
    assert ok["user_id"] == await harness.invite_id()
    assert isinstance(ok["latency_ms"], int)
    assert (limited["status"], limited["error"]) == (429, "rate_limited")
    dump = json.dumps(lines, ensure_ascii=False)
    for secret in ("비밀", "tutor", token, API_KEY, "안녕하세요"):
        assert secret not in dump


# --- open sign-up -------------------------------------------------------------


def register(client: httpx.AsyncClient, ip: str = "203.0.113.7") -> Any:
    return client.post(
        "/v1/auth/register", json={"device_name": "Ana's iPhone"}, headers={"X-Forwarded-For": ip}
    )


async def test_register_is_off_unless_open_signup_is_set(harness: Harness) -> None:
    async with harness.client() as client:
        closed = await register(client)
        assert (closed.status_code, error(closed)["code"]) == (403, "signup_closed")
    assert await harness.store.list_invites() == []


async def test_register_issues_a_free_capped_token(harness: Harness) -> None:
    settings = {"open_signup": True, "open_daily_usd": 0.2, "open_monthly_usd": 1.5}
    async with harness.client(**settings) as client:
        response = await register(client)
        assert response.status_code == 200
        body = response.json()
        assert body["label"] == "Free" and body["token"].startswith("lc_")

        me = (await client.get("/v1/me", headers=bearer(body["token"]))).json()
        assert (me["daily"]["limit_usd"], me["monthly"]["limit_usd"]) == (0.2, 1.5)
        chat = await client.post("/v1/chat", headers=bearer(body["token"]), json=chat_body())
        assert chat.status_code == 200

        # Each sign-up is its own person with its own allowance.
        other = (await register(client, "198.51.100.4")).json()
        assert other["token"] != body["token"]

    invites = await harness.store.list_invites()
    assert len(invites) == 2
    assert all(i.id.startswith("o") and i.max_devices == 1 for i in invites)
    assert all(i.daily_micro is None and i.monthly_micro is None for i in invites)

    # Caps follow the server settings, so lowering them applies to existing sign-ups.
    async with harness.client(open_signup=True, open_daily_usd=0.05) as client:
        me = (await client.get("/v1/me", headers=bearer(body["token"]))).json()
        assert me["daily"]["limit_usd"] == 0.05


async def test_invited_people_keep_the_invite_defaults(harness: Harness) -> None:
    token = await harness.token("mina")
    async with harness.client(open_signup=True, open_daily_usd=0.05, daily_usd=0.5) as client:
        me = (await client.get("/v1/me", headers=bearer(token))).json()
        assert me["daily"]["limit_usd"] == 0.5


async def test_register_is_rate_limited_per_ip_and_per_day(harness: Harness, clock: Clock) -> None:
    async with harness.client(open_signup=True, signup_per_hour=2, signups_per_day=3) as client:
        same_ip = [(await register(client)).status_code for _ in range(3)]
        assert same_ip == [200, 200, 429]

        assert (await register(client, "198.51.100.4")).status_code == 200
        full = await register(client, "192.0.2.10")
        assert (full.status_code, error(full)["code"]) == (429, "rate_limited")
        assert "tomorrow" in error(full)["message"]

        clock.advance(days=1)
        assert (await register(client, "192.0.2.10")).status_code == 200


async def test_turning_cloud_off_forgets_the_device(harness: Harness) -> None:
    async with harness.client(open_signup=True) as client:
        token = (await register(client)).json()["token"]
        assert (await client.post("/v1/chat", headers=bearer(token), json=chat_body())).is_success

        gone = await client.delete("/v1/me", headers=bearer(token))
        assert gone.status_code == 204
        me = await client.get("/v1/me", headers=bearer(token))
        assert (me.status_code, error(me)["code"]) == (401, "invalid_token")
        again = await client.delete("/v1/me", headers=bearer(token))
        assert again.status_code == 401
