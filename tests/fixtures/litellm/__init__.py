# SPDX-License-Identifier: MIT
"""Fake litellm for tests: completion(**kwargs) streams fixed chunks;
get_valid_models/get_model_info serve fixed model metadata.

Records the kwargs of every call as JSON lines appended to the file named
by SLOPECODE_FAKE_LITELLM_RECORD. Set SLOPECODE_FAKE_LITELLM_DELAY (seconds)
to sleep before each chunk, for the cancel test.
SLOPECODE_FAKE_LITELLM_STALL makes completion() return an iterator that
never yields, for the stalled-provider cancel/EOF tests.
"""

import json
import os
import threading
import time
from types import SimpleNamespace

__version__ = "0.0.0-fake"


def _chunk(delta=None, finish_reason=None, usage=None):
    return SimpleNamespace(
        id="chatcmpl-fake",
        choices=[
            SimpleNamespace(
                delta=delta or SimpleNamespace(content=None, reasoning_content=None, tool_calls=None),
                finish_reason=finish_reason,
            )
        ],
        usage=usage,
    )


def _tool_call(index, call_id, name, arguments):
    return SimpleNamespace(
        index=index,
        id=call_id,
        type="function",
        function=SimpleNamespace(name=name, arguments=arguments),
    )


def _record(obj):
    record = os.environ.get("SLOPECODE_FAKE_LITELLM_RECORD")
    if record:
        with open(record, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(obj, default=str) + "\n")


_MODEL_INFO = {
    "gpt-x": {
        "key": "gpt-x", "litellm_provider": "openai", "mode": "chat",
        "max_input_tokens": 128000, "max_output_tokens": 16384, "max_tokens": 999999,
        "supports_function_calling": True, "supports_reasoning": True,
    },
    "plain-x": {"key": "plain-x", "max_output_tokens": 2048},
    "embed-x": {"key": "embed-x", "max_input_tokens": 1000, "supports_function_calling": False},
}


def get_valid_models(check_provider_endpoint=None, custom_llm_provider=None, api_base=None,
                     api_key=None, extra_headers=None, litellm_params=None, **kwargs):
    if extra_headers is None and litellm_params is not None:
        extra_headers = getattr(litellm_params, "extra_headers", None)
    _record({"_op": "models", "check_provider_endpoint": check_provider_endpoint,
             "custom_llm_provider": custom_llm_provider, "api_base": api_base,
             "api_key": api_key, "extra_headers": extra_headers})
    if os.environ.get("SLOPECODE_FAKE_LITELLM_MODELS_ERROR") or (api_base and "bad" in api_base):
        raise RuntimeError("fake get_valid_models failure")
    return ["gpt-x", "embed-x", "plain-x", "vendor/custom-1"]


def get_model_info(model, custom_llm_provider=None, api_base=None, api_key=None, **kwargs):
    candidates = [model]
    if isinstance(model, str) and "/" in model:
        candidates.append(model.split("/", 1)[1])
    for candidate in candidates:
        if candidate in _MODEL_INFO:
            return dict(_MODEL_INFO[candidate])
    raise Exception(f"model not mapped yet: {model!r}")


class _Usage:
    def model_dump(self):
        return {
            "prompt_tokens": 11,
            "completion_tokens": 7,
            "total_tokens": 18,
            "prompt_tokens_details": {"cached_tokens": 3, "cache_write_tokens": 2},
        }


def stream_chunk_builder(chunks, messages=None, **kwargs):
    if not chunks:
        return None
    content = ""
    reasoning = ""
    finish_reason = None
    usage = None
    tool_calls = {}
    thinking_blocks = []
    for chunk in chunks:
        if getattr(chunk, "usage", None) is not None:
            usage = chunk.usage
        for choice in getattr(chunk, "choices", None) or []:
            if choice.finish_reason:
                finish_reason = choice.finish_reason
            delta = choice.delta
            if delta is None:
                continue
            for block in getattr(delta, "thinking_blocks", None) or []:
                thinking_blocks.append(dict(block))
            if delta.reasoning_content:
                reasoning += delta.reasoning_content
            if delta.content:
                content += delta.content
            for pos, tc in enumerate(delta.tool_calls or []):
                idx = tc.index if tc.index is not None else pos
                entry = tool_calls.setdefault(idx, {"id": "", "type": "function", "function": {"name": "", "arguments": ""}})
                if tc.id:
                    entry["id"] = tc.id
                if tc.type:
                    entry["type"] = tc.type
                if tc.function.name:
                    entry["function"]["name"] += tc.function.name
                if tc.function.arguments:
                    entry["function"]["arguments"] += tc.function.arguments
    message = SimpleNamespace(content=content, reasoning_content=reasoning, thinking_blocks=thinking_blocks or None, tool_calls=[tool_calls[k] for k in sorted(tool_calls)])
    return SimpleNamespace(choices=[SimpleNamespace(message=message, finish_reason=finish_reason)], usage=usage)


def completion(**kwargs):
    _record(kwargs)

    delay = float(os.environ.get("SLOPECODE_FAKE_LITELLM_DELAY") or 0)
    if os.environ.get("SLOPECODE_FAKE_LITELLM_STALL"):
        def stall():
            threading.Event().wait()
            yield  # unreachable: makes this a generator

        return stall()
    if os.environ.get("SLOPECODE_FAKE_LITELLM_EMPTY"):
        return iter(())
    chunks = [
        _chunk(SimpleNamespace(content=None, reasoning_content="thinking ", tool_calls=None, thinking_blocks=[{"type": "thinking", "thinking": "thinking ", "signature": "sig-fake"}])),
        _chunk(SimpleNamespace(content="Hello ", reasoning_content=None, tool_calls=None)),
        _chunk(SimpleNamespace(content="world", reasoning_content=None, tool_calls=None)),
        _chunk(
            SimpleNamespace(
                content=None,
                reasoning_content=None,
                tool_calls=[_tool_call(0, "call_1", "read", '{"path":')],
            )
        ),
        _chunk(
            SimpleNamespace(
                content=None,
                reasoning_content=None,
                tool_calls=[_tool_call(0, None, "", '"a.txt"}')],
            )
        ),
        _chunk(
            SimpleNamespace(
                content=None,
                reasoning_content=None,
                tool_calls=[_tool_call(1, "call_2", "bash", '{"command":"ls"}')],
            )
        ),
        _chunk(
            finish_reason="tool_calls",
            usage=_Usage(),
        ),
    ]

    def gen():
        for chunk in chunks:
            if delay:
                time.sleep(delay)
            yield chunk

    return gen()
