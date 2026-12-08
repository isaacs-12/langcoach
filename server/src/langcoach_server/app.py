import json
import logging
import sys
import time
from collections.abc import AsyncIterator, Callable
from contextlib import asynccontextmanager
from datetime import UTC, datetime
from typing import Annotated, Any

import httpx
from fastapi import Depends, FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response
from starlette.exceptions import HTTPException
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from . import budget, security
from .config import Settings
from .models import (
    ChatBudget,
    ChatRequest,
    ChatResponse,
    ChatUsage,
    Denial,
    Invite,
    Limits,
    MeResponse,
    Models,
    PeriodUsage,
    Principal,
    RedeemRequest,
    RedeemResponse,
    RedeemStatus,
    RegisterRequest,
    Reservation,
)
from .providers import Provider, UpstreamError, UpstreamTimeout, build_provider
from .store import Store, build_store

log = logging.getLogger("langcoach")

Clock = Callable[[], datetime]


class ApiError(Exception):
    def __init__(
        self,
        status: int,
        code: str,
        message: str,
        *,
        headers: dict[str, str] | None = None,
        **extra: Any,
    ) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message
        self.headers = headers
        self.extra = extra


def _error(
    status: int, code: str, message: str, headers: dict[str, str] | None = None, **extra: Any
) -> JSONResponse:
    return JSONResponse(
        {"error": {"code": code, "message": message, **extra}}, status_code=status, headers=headers
    )


_HTTP_CODES = {404: "not_found", 405: "method_not_allowed", 413: "request_too_large"}
_HTTP_MESSAGES = {413: "That request is too large."}

_REDEEM_ERRORS = {
    RedeemStatus.INVALID: (404, "That invite code isn't valid."),
    RedeemStatus.REVOKED: (403, "That invite code has been revoked."),
    RedeemStatus.DEVICE_LIMIT: (409, "That invite code is already in use on too many devices."),
}

_PAUSED = "Lang Coach Cloud is paused right now. Please try again later."
_SIGNUP_CLOSED = "Lang Coach Cloud isn't taking new sign-ups right now."
_SIGNUPS_FULL = "Lang Coach Cloud has had a lot of sign-ups today. Please try again tomorrow."
_TOO_MANY_ATTEMPTS = "Too many attempts. Please try again later."


class BodyLimit:
    """Rejects oversized request bodies before they are buffered or parsed."""

    def __init__(self, app: ASGIApp, max_bytes: int) -> None:
        self.app = app
        self.max_bytes = max_bytes

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        declared = dict(scope["headers"]).get(b"content-length", b"")
        if declared.isdigit() and int(declared) > self.max_bytes:
            await _error(413, "request_too_large", _HTTP_MESSAGES[413])(scope, receive, send)
            return
        seen = 0

        async def limited() -> Message:
            nonlocal seen
            message = await receive()
            if message["type"] == "http.request":
                seen += len(message.get("body", b""))
                if seen > self.max_bytes:
                    raise HTTPException(413)
            return message

        await self.app(scope, limited, send)


class _JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "severity": record.levelname,
            "time": datetime.fromtimestamp(record.created, UTC).isoformat(),
            "message": record.getMessage(),
            **getattr(record, "fields", {}),
        }
        if record.exc_info:
            payload["exception"] = self.formatException(record.exc_info)
        return json.dumps(payload, ensure_ascii=False)


def configure_logging() -> None:
    if log.handlers:
        return
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(_JsonFormatter())
    log.addHandler(handler)
    log.setLevel(logging.INFO)
    log.propagate = False


def _iso(moment: datetime) -> str:
    return moment.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _budget_error(denial: Denial, now: datetime) -> ApiError:
    match denial:
        case Denial.DAILY:
            resets = budget.next_day(now)
            return ApiError(
                429,
                "budget_exceeded",
                f"You've used today's AI allowance. It resets at {resets:%H:%M} UTC.",
                resets_at=_iso(resets),
            )
        case Denial.MONTHLY:
            resets = budget.next_month(now)
            return ApiError(
                429,
                "budget_exceeded",
                f"You've used this month's AI allowance. It resets on {resets:%B} {resets.day}.",
                resets_at=_iso(resets),
            )
        case Denial.GLOBAL:
            return ApiError(503, "service_paused", _PAUSED, resets_at=_iso(budget.next_month(now)))
        case Denial.PAUSED:
            return ApiError(503, "service_paused", _PAUSED)


def create_app(
    settings: Settings | None = None,
    *,
    store: Store | None = None,
    transport: httpx.AsyncBaseTransport | None = None,
    clock: Clock = budget.utcnow,
) -> FastAPI:
    """Build the app. `store`, `transport` and `clock` are injection points for tests; a
    caller-supplied store is neither initialised nor closed here."""
    cfg = settings or Settings()
    configure_logging()
    owns_store = store is None
    db: Store = store if store is not None else build_store(cfg)
    http = httpx.AsyncClient(
        transport=transport,
        timeout=httpx.Timeout(cfg.request_timeout_seconds, connect=10.0),
        follow_redirects=False,
    )
    provider: Provider = build_provider(cfg, http)

    @asynccontextmanager
    async def lifespan(_: FastAPI) -> AsyncIterator[None]:
        if owns_store:
            await db.init()
        try:
            yield
        finally:
            await http.aclose()
            if owns_store:
                await db.close()

    app = FastAPI(
        title="Lang Coach Cloud", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None
    )
    app.add_middleware(BodyLimit, max_bytes=cfg.max_body_bytes)

    @app.exception_handler(ApiError)
    async def _api_error(_: Request, exc: ApiError) -> JSONResponse:
        return _error(exc.status, exc.code, exc.message, exc.headers, **exc.extra)

    @app.exception_handler(RequestValidationError)
    async def _validation_error(_: Request, exc: RequestValidationError) -> JSONResponse:
        first = exc.errors()[0] if exc.errors() else {}
        where = ".".join(str(part) for part in first.get("loc", ()) if part != "body")
        detail = f"{where}: {first.get('msg', 'invalid')}" if where else "Malformed request."
        return _error(422, "invalid_request", detail)

    @app.exception_handler(HTTPException)
    async def _http_error(_: Request, exc: HTTPException) -> JSONResponse:
        code = _HTTP_CODES.get(exc.status_code, "http_error")
        message = _HTTP_MESSAGES.get(exc.status_code, str(exc.detail))
        return _error(exc.status_code, code, message)

    @app.exception_handler(Exception)
    async def _unhandled(_: Request, exc: Exception) -> JSONResponse:
        log.error("unhandled error", exc_info=exc)
        return _error(500, "internal_error", "Something went wrong. Please try again.")

    def token_hash(request: Request) -> str | None:
        scheme, _, token = request.headers.get("authorization", "").partition(" ")
        token = token.strip()
        if scheme.lower() == "bearer" and token.startswith(security.TOKEN_PREFIX):
            return security.sha256(token)
        return None

    async def authenticate(request: Request) -> Principal:
        hashed = token_hash(request)
        principal = await db.authenticate(hashed) if hashed else None
        if principal is None:
            raise ApiError(
                401,
                "invalid_token",
                "This device isn't signed in to Lang Coach Cloud. Turn it on again in Settings.",
                headers={"WWW-Authenticate": "Bearer"},
            )
        return principal

    Auth = Annotated[Principal, Depends(authenticate)]

    # Cloud Run's front end reserves paths ending in "z", so /healthz never reaches us there.
    @app.get("/healthz")
    @app.get("/health")
    async def healthz() -> dict[str, bool]:
        return {"ok": True}

    async def limit(key: str, limit: int, window: int, now: datetime, message: str) -> None:
        retry_after = await db.hit_rate_limit(key, limit, window, now)
        if retry_after:
            raise ApiError(429, "rate_limited", message, headers={"Retry-After": str(retry_after)})

    def ip_key(request: Request) -> str:
        return security.sha256(security.client_ip(request, cfg.trusted_proxy_hops))[:32]

    @app.post("/v1/auth/redeem")
    async def redeem(body: RedeemRequest, request: Request) -> RedeemResponse:
        now = clock()
        await limit(f"redeem:{ip_key(request)}", cfg.redeem_per_hour, 3600, now, _TOO_MANY_ATTEMPTS)
        token = security.new_token()
        result = await db.redeem(
            security.hash_invite_code(body.invite_code),
            security.sha256(token),
            body.device_name.strip(),
            now,
        )
        log.info(
            "redeem",
            extra={"fields": {"event": "redeem", "status": result.status, "user": result.label}},
        )
        if result.status is not RedeemStatus.OK:
            status, message = _REDEEM_ERRORS[result.status]
            raise ApiError(status, result.status.value, message)
        return RedeemResponse(token=token, label=result.label)

    @app.post("/v1/auth/register")
    async def register(body: RegisterRequest, request: Request) -> RedeemResponse:
        """Open sign-up: a free, capped allowance for this device, no invite needed.

        Each sign-up is a one-device invite whose code is never shown to anyone. Its caps
        are left unset so it follows `open_daily_usd` / `open_monthly_usd` (see
        `Settings.limits_for`), which makes a change to those apply to everyone."""
        if not cfg.open_signup:
            raise ApiError(403, "signup_closed", _SIGNUP_CLOSED)
        now = clock()
        await limit(f"signup:{ip_key(request)}", cfg.signup_per_hour, 3600, now, _TOO_MANY_ATTEMPTS)
        await limit("signup:all", cfg.signups_per_day, 86400, now, _SIGNUPS_FULL)
        invite = Invite(
            id=security.new_signup_id(),
            label=security.SIGNUP_LABEL,
            code_hash=security.hash_invite_code(security.new_invite_code()),
            max_devices=1,
            created_at=now,
        )
        await db.create_invite(invite)
        token = security.new_token()
        result = await db.redeem(
            invite.code_hash, security.sha256(token), body.device_name.strip(), now
        )
        if result.status is not RedeemStatus.OK:  # a fresh one-device invite always redeems
            raise ApiError(500, "internal_error", "Something went wrong. Please try again.")
        log.info("register", extra={"fields": {"event": "register", "user_id": invite.id}})
        return RedeemResponse(token=token, label=result.label)

    @app.get("/v1/me")
    async def me(principal: Auth) -> MeResponse:
        now = clock()
        limits = cfg.limits_for(principal)
        usage = await db.get_usage(principal.invite_id, now)
        return MeResponse(
            label=principal.label,
            daily=PeriodUsage(
                used_usd=budget.micro_to_usd(usage.daily_micro),
                limit_usd=budget.micro_to_usd(limits.daily_micro),
                resets_at=budget.next_day(now),
            ),
            monthly=PeriodUsage(
                used_usd=budget.micro_to_usd(usage.monthly_micro),
                limit_usd=budget.micro_to_usd(limits.monthly_micro),
                resets_at=budget.next_month(now),
            ),
            models=Models(chat=cfg.chat_model, quick=cfg.quick_model),
        )

    @app.delete("/v1/me", status_code=204)
    async def forget_me(request: Request, principal: Auth) -> Response:
        """Turning Lang Coach Cloud off: delete this device's token and device name."""
        hashed = token_hash(request)
        if hashed:
            await db.forget_device(hashed)
        log.info("forget", extra={"fields": {"event": "forget", "user_id": principal.invite_id}})
        return Response(status_code=204)

    @app.post("/v1/chat")
    async def chat(body: ChatRequest, principal: Auth) -> ChatResponse:
        started = time.monotonic()
        model = cfg.model_for(body.tier)
        fields: dict[str, Any] = {
            "event": "chat",
            "user": principal.label,
            "user_id": principal.invite_id,
            "tier": body.tier,
            "model": model,
            "status": 500,
        }
        try:
            response = await _chat(body, principal, model, fields)
            fields["status"] = 200
            return response
        except ApiError as exc:
            fields["status"], fields["error"] = exc.status, exc.code
            raise
        finally:
            fields["latency_ms"] = round((time.monotonic() - started) * 1000)
            log.info("chat", extra={"fields": fields})

    async def _chat(
        body: ChatRequest, principal: Principal, model: str, fields: dict[str, Any]
    ) -> ChatResponse:
        now = clock()
        retry_after = await db.hit_rate_limit(
            f"user:{principal.invite_id}", cfg.requests_per_minute, 60, now
        )
        if retry_after:
            raise ApiError(
                429,
                "rate_limited",
                "You're sending requests too quickly. Please wait a moment.",
                headers={"Retry-After": str(retry_after)},
            )
        texts = [body.system, *(m.content for m in body.messages)]
        if len(body.messages) > cfg.max_messages or sum(map(len, texts)) > cfg.max_input_chars:
            raise ApiError(
                413, "request_too_large", "That conversation is too long. Start a new one."
            )
        if cfg.kill_switch:
            raise ApiError(503, "service_paused", _PAUSED)

        price = cfg.price_for(model)
        max_output = cfg.max_output_tokens(body.tier)
        estimated_input = budget.estimate_input_tokens(texts)
        worst_case = price.cost_micro(estimated_input, max_output)
        limits = cfg.limits_for(principal)

        held = await db.reserve(principal.invite_id, worst_case, limits, now)
        if isinstance(held, Denial):
            raise _budget_error(held, now)

        async def settle(input_tokens: int | None, output_tokens: int | None) -> ChatResponse:
            # No usage from the provider -> keep the conservative estimate.
            if input_tokens is None or output_tokens is None:
                input_tokens, output_tokens, cost = estimated_input, max_output, worst_case
            else:
                cost = price.cost_micro(input_tokens, output_tokens)
            usage = await db.settle(held, cost, input_tokens, output_tokens)
            fields.update(input_tokens=input_tokens, output_tokens=output_tokens, cost_micro=cost)
            return ChatResponse(
                text="",
                usage=ChatUsage(
                    input_tokens=input_tokens,
                    output_tokens=output_tokens,
                    cost_usd=budget.micro_to_usd(cost),
                ),
                budget=_remaining(limits, usage.daily_micro, usage.monthly_micro),
            )

        # Any other failure (including cancellation) leaves the hold in place: the ledger may
        # over-count, never under-count.
        try:
            result = await provider.generate(
                model=model,
                system=body.system,
                messages=body.messages,
                temperature=body.temperature,
                max_output_tokens=max_output,
            )
        except UpstreamError as exc:
            await _settle_failure(exc, held, settle)
            fields["upstream"] = exc.detail
            if isinstance(exc, UpstreamTimeout):
                raise ApiError(504, "upstream_timeout", exc.detail) from None
            raise ApiError(502, "upstream_error", exc.detail) from None
        response = await settle(result.input_tokens, result.output_tokens)
        response.text = result.text
        return response

    async def _settle_failure(
        exc: UpstreamError, held: Reservation, settle: Callable[[int | None, int | None], Any]
    ) -> None:
        if exc.input_tokens is not None:
            await settle(exc.input_tokens, exc.output_tokens or 0)
        elif exc.maybe_billed and cfg.charge_unknown_outcomes:
            await settle(None, None)
        else:
            await db.release(held)

    return app


def _remaining(limits: Limits, daily_used: int, monthly_used: int) -> ChatBudget:
    return ChatBudget(
        daily_remaining_usd=budget.micro_to_usd(budget.remaining(limits.daily_micro, daily_used)),
        monthly_remaining_usd=budget.micro_to_usd(
            budget.remaining(limits.monthly_micro, monthly_used)
        ),
    )
