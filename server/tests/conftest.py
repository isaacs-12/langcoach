from __future__ import annotations

import os
import uuid
from collections.abc import AsyncIterator, Awaitable, Callable
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from typing import Any

import httpx
import pytest
from google.cloud import firestore

from langcoach_server import security
from langcoach_server.app import create_app
from langcoach_server.config import Settings
from langcoach_server.models import Invite
from langcoach_server.store import SQLiteStore, Store
from langcoach_server.store.firestore import FirestoreStore

from .fake_firestore import FakeClient, fake_async_transactional

API_KEY = "sk-test-SECRET-PROVIDER-KEY"
T0 = datetime(2026, 3, 14, 12, 0, 30, tzinfo=UTC)

# 1 USD per 1k tokens for chat, a tenth of that for quick: 1 token = 1000 / 100 micro-USD.
PRICES = {"test-chat": {"input": 1000, "output": 1000}, "test-quick": {"input": 100, "output": 100}}


def make_settings(**overrides: Any) -> Settings:
    values: dict[str, Any] = {
        "api_key": API_KEY,
        "chat_model": "test-chat",
        "quick_model": "test-quick",
        "prices": PRICES,
        "max_output_tokens_chat": 100,
        "max_output_tokens_quick": 200,
        "trusted_proxy_hops": 1,
    }
    return Settings(_env_file=None, **(values | overrides))


@pytest.fixture(autouse=True)
def _clean_env(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in list(os.environ):
        if name.startswith("LANGCOACH_"):
            monkeypatch.delenv(name)


# The emulator variant only runs when one is available:
#   gcloud emulators firestore start --host-port=127.0.0.1:8791
#   FIRESTORE_EMULATOR_HOST=127.0.0.1:8791 uv run pytest
STORES = ["sqlite", "firestore-fake"] + (
    ["firestore-emulator"] if os.environ.get("FIRESTORE_EMULATOR_HOST") else []
)


@pytest.fixture(params=STORES)
async def store(
    request: pytest.FixtureRequest, tmp_path: Any, monkeypatch: pytest.MonkeyPatch
) -> AsyncIterator[Store]:
    s: Store
    if request.param == "sqlite":
        s = SQLiteStore(tmp_path / "test.db")
    elif request.param == "firestore-fake":
        monkeypatch.setattr(firestore, "async_transactional", fake_async_transactional)
        s = FirestoreStore(client=FakeClient())  # type: ignore[arg-type]
    else:
        s = FirestoreStore(project=f"demo-{uuid.uuid4().hex[:12]}")
    await s.init()
    yield s
    await s.close()


class Clock:
    def __init__(self, now: datetime = T0) -> None:
        self.now = now

    def __call__(self) -> datetime:
        return self.now

    def advance(self, **kwargs: float) -> None:
        self.now += timedelta(**kwargs)


@pytest.fixture
def clock() -> Clock:
    return Clock()


def gemini_reply(text: str = "안녕하세요", input_tokens: int = 10, output_tokens: int = 20) -> Any:
    return {
        "candidates": [{"content": {"parts": [{"text": text}]}, "finishReason": "STOP"}],
        "usageMetadata": {"promptTokenCount": input_tokens, "candidatesTokenCount": output_tokens},
    }


Handler = Callable[[httpx.Request], Awaitable[httpx.Response] | httpx.Response]


@dataclass
class Upstream:
    """Scriptable stand-in for the provider API; records every request it receives."""

    handler: Handler | None = None
    requests: list[httpx.Request] = field(default_factory=list)

    async def __call__(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        if self.handler is None:
            return httpx.Response(200, json=gemini_reply())
        result = self.handler(request)
        return result if isinstance(result, httpx.Response) else await result


@pytest.fixture
def upstream() -> Upstream:
    return Upstream()


@dataclass
class Harness:
    store: Store
    upstream: Upstream
    clock: Clock

    def client(self, **settings: Any) -> httpx.AsyncClient:
        app = create_app(
            make_settings(**settings),
            store=self.store,
            transport=httpx.MockTransport(self.upstream),
            clock=self.clock,
        )
        return httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app, client=("10.0.0.9", 1234)),
            base_url="http://test",
        )

    async def invite(self, label: str = "mina", **fields: Any) -> str:
        code = security.new_invite_code()
        await self.store.create_invite(
            Invite(
                id=security.new_invite_id(),
                label=label,
                code_hash=security.hash_invite_code(code),
                max_devices=fields.pop("max_devices", 4),
                created_at=self.clock(),
                **fields,
            )
        )
        return code

    async def token(self, label: str = "mina", **fields: Any) -> str:
        code = await self.invite(label, **fields)
        token = security.new_token()
        result = await self.store.redeem(
            security.hash_invite_code(code), security.sha256(token), "test device", self.clock()
        )
        assert result.status == "ok"
        return token

    async def invite_id(self, label: str = "mina") -> str:
        return next(i.id for i in await self.store.list_invites() if i.label == label)


@pytest.fixture
def harness(store: Store, upstream: Upstream, clock: Clock) -> Harness:
    return Harness(store, upstream, clock)


def bearer(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def chat_body(text: str = "hi", tier: str = "chat", **extra: Any) -> dict[str, Any]:
    return {"tier": tier, "system": "", "messages": [{"role": "user", "content": text}], **extra}
