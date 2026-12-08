from __future__ import annotations

import json
from typing import Any

import httpx
import pytest

from langcoach_server.models import ChatMessage
from langcoach_server.providers import (
    AnthropicProvider,
    GeminiProvider,
    OpenAIProvider,
    Provider,
    UpstreamError,
    UpstreamTimeout,
    build_provider,
)

from .conftest import API_KEY, make_settings

MESSAGES = [
    ChatMessage(role="user", content="안녕"),
    ChatMessage(role="assistant", content="안녕하세요"),
    ChatMessage(role="user", content="잘 지내요?"),
]


async def call(
    provider_cls: Any, reply: Any, status: int = 200, system: str = "sys", **kwargs: Any
) -> tuple[Any, httpx.Request]:
    seen: list[httpx.Request] = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        return httpx.Response(status, json=reply)

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
        provider: Provider = provider_cls(client, API_KEY, **kwargs)
        try:
            result: Any = await provider.generate(
                model="m-1", system=system, messages=MESSAGES, temperature=0.7, max_output_tokens=64
            )
        except UpstreamError as exc:
            result = exc
    return result, seen[0]


async def test_gemini_request_and_usage() -> None:
    reply = {
        "candidates": [
            {
                "content": {
                    "parts": [
                        {"text": "hidden", "thought": True},
                        {"text": "네, "},
                        {"text": "잘 지내요"},
                    ]
                }
            }
        ],
        "usageMetadata": {
            "promptTokenCount": 11,
            "candidatesTokenCount": 5,
            "thoughtsTokenCount": 7,
        },
    }
    result, request = await call(GeminiProvider, reply)
    assert (result.text, result.input_tokens, result.output_tokens) == ("네, 잘 지내요", 11, 12)
    assert str(request.url) == (
        "https://generativelanguage.googleapis.com/v1beta/models/m-1:generateContent"
    )
    assert request.headers["x-goog-api-key"] == API_KEY
    assert json.loads(request.content) == {
        "system_instruction": {"parts": [{"text": "sys"}]},
        "contents": [
            {"role": "user", "parts": [{"text": "안녕"}]},
            {"role": "model", "parts": [{"text": "안녕하세요"}]},
            {"role": "user", "parts": [{"text": "잘 지내요?"}]},
        ],
        "generationConfig": {
            "maxOutputTokens": 64,
            "temperature": 0.7,
            "thinkingConfig": {"thinkingBudget": 0},
        },
    }


async def test_gemini_thinking_budget_can_differ_per_model() -> None:
    reply = {"candidates": [{"content": {"parts": [{"text": "ok"}]}}]}
    _, request = await call(GeminiProvider, reply, thinking_budgets={"m-1": None})
    assert "thinkingConfig" not in json.loads(request.content)["generationConfig"]
    _, request = await call(GeminiProvider, reply, thinking_budgets={"m-1": 128})
    assert json.loads(request.content)["generationConfig"]["thinkingConfig"] == {
        "thinkingBudget": 128
    }
    _, request = await call(GeminiProvider, reply, thinking_budgets={"other": None})
    assert json.loads(request.content)["generationConfig"]["thinkingConfig"] == {
        "thinkingBudget": 0
    }


async def test_gemini_optional_fields_are_omitted() -> None:
    reply = {"candidates": [{"content": {"parts": [{"text": "ok"}]}}]}
    result, request = await call(GeminiProvider, reply, system="", thinking_budget=None)
    body = json.loads(request.content)
    assert "system_instruction" not in body
    assert "thinkingConfig" not in body["generationConfig"]
    assert (result.input_tokens, result.output_tokens) == (None, None)


async def test_anthropic_request_and_usage() -> None:
    reply = {
        "content": [{"type": "thinking", "thinking": ""}, {"type": "text", "text": "네"}],
        "stop_reason": "end_turn",
        "usage": {"input_tokens": 21, "output_tokens": 9},
    }
    result, request = await call(AnthropicProvider, reply)
    assert (result.text, result.input_tokens, result.output_tokens) == ("네", 21, 9)
    assert str(request.url) == "https://api.anthropic.com/v1/messages"
    assert request.headers["x-api-key"] == API_KEY
    assert request.headers["anthropic-version"] == "2023-06-01"
    assert json.loads(request.content) == {
        "model": "m-1",
        "max_tokens": 64,
        "system": "sys",
        "messages": [
            {"role": "user", "content": "안녕"},
            {"role": "assistant", "content": "안녕하세요"},
            {"role": "user", "content": "잘 지내요?"},
        ],
        "output_config": {"effort": "low"},
    }


async def test_anthropic_refusal_is_an_error_that_carries_usage() -> None:
    reply = {
        "content": [],
        "stop_reason": "refusal",
        "usage": {"input_tokens": 21, "output_tokens": 0},
    }
    result, _ = await call(AnthropicProvider, reply)
    assert isinstance(result, UpstreamError)
    assert result.detail == "The AI provider returned no text (refusal)."
    assert (result.input_tokens, result.output_tokens) == (21, 0)


async def test_openai_request_and_usage() -> None:
    reply = {
        "choices": [{"message": {"role": "assistant", "content": "네"}, "finish_reason": "stop"}],
        "usage": {"prompt_tokens": 31, "completion_tokens": 4},
    }
    result, request = await call(OpenAIProvider, reply)
    assert (result.text, result.input_tokens, result.output_tokens) == ("네", 31, 4)
    assert str(request.url) == "https://api.openai.com/v1/chat/completions"
    assert request.headers["authorization"] == f"Bearer {API_KEY}"
    body = json.loads(request.content)
    assert body["model"] == "m-1"
    assert body["max_completion_tokens"] == 64
    assert "temperature" not in body
    assert [m["role"] for m in body["messages"]] == ["system", "user", "assistant", "user"]


@pytest.mark.parametrize(
    ("provider_cls", "reply", "expected"),
    [
        (
            GeminiProvider,
            {"error": {"status": "RESOURCE_EXHAUSTED", "message": API_KEY}},
            "RESOURCE_EXHAUSTED",
        ),
        (
            AnthropicProvider,
            {"type": "error", "error": {"type": "overloaded_error"}},
            "overloaded_error",
        ),
        (
            OpenAIProvider,
            {"error": {"type": "insufficient_quota", "message": API_KEY}},
            "insufficient_quota",
        ),
    ],
)
async def test_http_errors_carry_only_status_and_a_safe_token(
    provider_cls: Any, reply: Any, expected: str
) -> None:
    result, _ = await call(provider_cls, reply, status=429)
    assert isinstance(result, UpstreamError) and not isinstance(result, UpstreamTimeout)
    assert result.detail == f"The AI provider returned HTTP 429 ({expected})."
    assert (result.input_tokens, result.maybe_billed) == (None, False)


async def test_non_json_bodies_are_handled() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        status = 502 if b"first" in request.content else 200
        return httpx.Response(status, text=f"<html>{API_KEY}</html>")

    async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
        provider = OpenAIProvider(client, API_KEY)
        details = []
        for content in ("first", "second"):
            with pytest.raises(UpstreamError) as caught:
                await provider.generate(
                    model="m",
                    system="",
                    messages=[ChatMessage(role="user", content=content)],
                    temperature=None,
                    max_output_tokens=1,
                )
            details.append((caught.value.detail, caught.value.maybe_billed))
    assert details == [
        ("The AI provider returned HTTP 502.", False),
        ("The AI provider sent an unreadable response.", True),
    ]


async def test_build_provider_selects_adapter_and_requires_a_key() -> None:
    async with httpx.AsyncClient() as client:
        prices = {"m": {"input": 1, "output": 1}}
        for name, cls in (
            ("gemini", GeminiProvider),
            ("anthropic", AnthropicProvider),
            ("openai", OpenAIProvider),
        ):
            settings = make_settings(provider=name, chat_model="m", quick_model="m", prices=prices)
            assert isinstance(build_provider(settings, client), cls)
        with pytest.raises(RuntimeError, match="LANGCOACH_API_KEY"):
            build_provider(make_settings(api_key=None), client)
