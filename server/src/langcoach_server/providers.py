"""Thin async adapters over the provider HTTP APIs.

Adapters never surface raw provider response bodies: errors carry only the HTTP status and
a short machine token (e.g. RESOURCE_EXHAUSTED) that is pattern-checked before use.
"""

from __future__ import annotations

import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from typing import Any, Protocol

import httpx

from .config import Settings
from .models import ChatMessage

_SAFE_TOKEN = re.compile(r"^[A-Za-z0-9_.\-]{1,48}$")
_NOT_SENT = (httpx.ConnectError, httpx.ConnectTimeout, httpx.PoolTimeout)


@dataclass(frozen=True, slots=True)
class ProviderResult:
    text: str
    input_tokens: int | None  # None when the provider reported no usage
    output_tokens: int | None


class UpstreamError(Exception):
    """An upstream failure, with a `detail` that is safe to show to end users.

    `input_tokens`/`output_tokens` are set when the provider billed the call anyway (for
    example a blocked or empty completion). `maybe_billed` marks failures where the request
    reached the provider but the outcome is unknown.
    """

    def __init__(
        self,
        detail: str,
        *,
        input_tokens: int | None = None,
        output_tokens: int | None = None,
        maybe_billed: bool = False,
    ) -> None:
        super().__init__(detail)
        self.detail = detail
        self.input_tokens = input_tokens
        self.output_tokens = output_tokens
        self.maybe_billed = maybe_billed


class UpstreamTimeout(UpstreamError):
    pass


class Provider(Protocol):
    async def generate(
        self,
        *,
        model: str,
        system: str,
        messages: Sequence[ChatMessage],
        temperature: float | None,
        max_output_tokens: int,
    ) -> ProviderResult: ...


def _safe(value: object) -> str | None:
    return value if isinstance(value, str) and _SAFE_TOKEN.match(value) else None


def _int(value: object) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) else None


class _HttpProvider:
    def __init__(self, client: httpx.AsyncClient, api_key: str) -> None:
        self._client = client
        self._api_key = api_key

    async def _post(
        self, url: str, headers: Mapping[str, str], body: Mapping[str, Any]
    ) -> dict[str, Any]:
        try:
            response = await self._client.post(url, headers=dict(headers), json=dict(body))
        except httpx.TimeoutException as exc:
            sent = not isinstance(exc, _NOT_SENT)
            raise UpstreamTimeout("The AI provider timed out.", maybe_billed=sent) from None
        except httpx.HTTPError as exc:
            sent = not isinstance(exc, _NOT_SENT)
            raise UpstreamError("Could not reach the AI provider.", maybe_billed=sent) from None
        if response.status_code >= 400:
            raise UpstreamError(_status_detail(response))
        try:
            data = response.json()
        except ValueError:
            data = None
        if not isinstance(data, dict):
            raise UpstreamError("The AI provider sent an unreadable response.", maybe_billed=True)
        return data


def _status_detail(response: httpx.Response) -> str:
    detail = f"The AI provider returned HTTP {response.status_code}"
    try:
        error = response.json().get("error")
    except (ValueError, AttributeError):
        error = None
    if isinstance(error, dict):
        kind = next(
            (
                k
                for k in map(_safe, (error.get("status"), error.get("type"), error.get("code")))
                if k
            ),
            None,
        )
        if kind:
            detail += f" ({kind})"
    return detail + "."


def _empty(reason: object, input_tokens: int | None, output_tokens: int | None) -> UpstreamError:
    suffix = f" ({kind})" if (kind := _safe(reason)) else ""
    return UpstreamError(
        f"The AI provider returned no text{suffix}.",
        input_tokens=input_tokens,
        output_tokens=output_tokens,
        maybe_billed=True,
    )


class GeminiProvider(_HttpProvider):
    BASE_URL = "https://generativelanguage.googleapis.com/v1beta/models"

    def __init__(
        self,
        client: httpx.AsyncClient,
        api_key: str,
        *,
        thinking_budget: int | None = 0,
        thinking_budgets: Mapping[str, int | None] | None = None,
    ) -> None:
        """`thinking_budgets` overrides `thinking_budget` per model; None omits the field."""
        super().__init__(client, api_key)
        self._thinking_budget = thinking_budget
        self._thinking_budgets = dict(thinking_budgets or {})

    async def generate(
        self,
        *,
        model: str,
        system: str,
        messages: Sequence[ChatMessage],
        temperature: float | None,
        max_output_tokens: int,
    ) -> ProviderResult:
        config: dict[str, Any] = {"maxOutputTokens": max_output_tokens}
        if temperature is not None:
            config["temperature"] = temperature
        budget = self._thinking_budgets.get(model, self._thinking_budget)
        if budget is not None:
            config["thinkingConfig"] = {"thinkingBudget": budget}
        body: dict[str, Any] = {
            "contents": [
                {
                    "role": "model" if m.role == "assistant" else "user",
                    "parts": [{"text": m.content}],
                }
                for m in messages
            ],
            "generationConfig": config,
        }
        if system:
            body["system_instruction"] = {"parts": [{"text": system}]}
        data = await self._post(
            f"{self.BASE_URL}/{model}:generateContent", {"x-goog-api-key": self._api_key}, body
        )

        usage = data.get("usageMetadata")
        input_tokens = output_tokens = None
        if isinstance(usage, dict) and _int(usage.get("promptTokenCount")) is not None:
            input_tokens = usage["promptTokenCount"]
            output_tokens = (_int(usage.get("candidatesTokenCount")) or 0) + (
                _int(usage.get("thoughtsTokenCount")) or 0
            )

        candidates = data.get("candidates")
        candidate = candidates[0] if isinstance(candidates, list) and candidates else {}
        try:
            parts = candidate["content"]["parts"]
            text = "".join(p["text"] for p in parts if "text" in p and not p.get("thought"))
        except (KeyError, TypeError):
            text = ""
        if not text:
            feedback = data.get("promptFeedback")
            reason = (feedback.get("blockReason") if isinstance(feedback, dict) else None) or (
                candidate.get("finishReason") if isinstance(candidate, dict) else None
            )
            raise _empty(reason, input_tokens, output_tokens)
        return ProviderResult(text, input_tokens, output_tokens)


class AnthropicProvider(_HttpProvider):
    URL = "https://api.anthropic.com/v1/messages"

    def __init__(
        self, client: httpx.AsyncClient, api_key: str, *, effort: str | None = "low"
    ) -> None:
        super().__init__(client, api_key)
        self._effort = effort

    async def generate(
        self,
        *,
        model: str,
        system: str,
        messages: Sequence[ChatMessage],
        temperature: float | None,
        max_output_tokens: int,
    ) -> ProviderResult:
        # `temperature` is deliberately not forwarded: current Claude models reject
        # non-default sampling parameters with a 400.
        body: dict[str, Any] = {
            "model": model,
            "max_tokens": max_output_tokens,
            "messages": [{"role": m.role, "content": m.content} for m in messages],
        }
        if system:
            body["system"] = system
        if self._effort:
            body["output_config"] = {"effort": self._effort}
        data = await self._post(
            self.URL, {"x-api-key": self._api_key, "anthropic-version": "2023-06-01"}, body
        )

        usage = data.get("usage")
        input_tokens = output_tokens = None
        if isinstance(usage, dict) and _int(usage.get("input_tokens")) is not None:
            input_tokens = usage["input_tokens"]
            output_tokens = _int(usage.get("output_tokens")) or 0

        blocks = data.get("content")
        text = "".join(
            b["text"]
            for b in (blocks if isinstance(blocks, list) else [])
            if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str)
        )
        if not text or data.get("stop_reason") == "refusal":
            raise _empty(data.get("stop_reason"), input_tokens, output_tokens)
        return ProviderResult(text, input_tokens, output_tokens)


class OpenAIProvider(_HttpProvider):
    URL = "https://api.openai.com/v1/chat/completions"

    async def generate(
        self,
        *,
        model: str,
        system: str,
        messages: Sequence[ChatMessage],
        temperature: float | None,
        max_output_tokens: int,
    ) -> ProviderResult:
        chat = [{"role": m.role, "content": m.content} for m in messages]
        if system:
            chat.insert(0, {"role": "system", "content": system})
        body: dict[str, Any] = {
            "model": model,
            "messages": chat,
            "max_completion_tokens": max_output_tokens,
        }
        # `temperature` is deliberately not forwarded: OpenAI's reasoning-era models
        # (gpt-5 onward) reject anything but the default.
        data = await self._post(self.URL, {"Authorization": f"Bearer {self._api_key}"}, body)

        usage = data.get("usage")
        input_tokens = output_tokens = None
        if isinstance(usage, dict) and _int(usage.get("prompt_tokens")) is not None:
            input_tokens = usage["prompt_tokens"]
            output_tokens = _int(usage.get("completion_tokens")) or 0

        try:
            choice = data["choices"][0]
            text = choice["message"]["content"]
        except (KeyError, IndexError, TypeError):
            choice, text = {}, None
        if not isinstance(text, str) or not text:
            reason = choice.get("finish_reason") if isinstance(choice, dict) else None
            raise _empty(reason, input_tokens, output_tokens)
        return ProviderResult(text, input_tokens, output_tokens)


def build_provider(settings: Settings, client: httpx.AsyncClient) -> Provider:
    if settings.api_key is None or not settings.api_key.get_secret_value():
        raise RuntimeError("LANGCOACH_API_KEY is required to serve requests")
    key = settings.api_key.get_secret_value()
    match settings.provider:
        case "gemini":
            return GeminiProvider(
                client,
                key,
                thinking_budget=settings.gemini_thinking_budget,
                thinking_budgets=settings.gemini_thinking_table,
            )
        case "anthropic":
            return AnthropicProvider(client, key, effort=settings.anthropic_effort)
        case "openai":
            return OpenAIProvider(client, key)
