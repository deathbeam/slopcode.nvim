#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""LiteLLM sidecar for slopcode: one persistent process, JSON lines both ways.

stdin  (Lua -> Python): {"id": n, "op": "stream", "request": {...}}
                        {"id": n, "op": "models", "request": {...}}
                        {"id": n, "op": "cancel"}
stdout (Python -> Lua): {"id": n, "type": "content"|"reasoning", "text": "..."}
                        then exactly one terminal line per stream:
                        {"id": n, "type": "done", "content": ..., "reasoning": ...,
                         "thinking_blocks": [...], "tool_calls": [...], "finish_reason": ..., "usage": ...}
                        {"id": n, "type": "error", "message": "..."}
                        {"id": n, "type": "aborted"}
                        {"id": n, "type": "models", "models": [{id, name, contextWindow?,
                        maxTokens?}]}
Logs go to stderr only. Request fields: model, api_base, api_key, headers,
extra_body, messages, tools, temperature, max_tokens, reasoning_effort.
Only those are forwarded to litellm.completion (headers -> extra_headers),
dropping None values.
"""

import json
import os
import sys
import threading

os.environ.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")

try:
    import litellm
except Exception as exc:  # missing/broken litellm: Lua reports this via stderr
    print(f"failed to import litellm: {exc}", file=sys.stderr, flush=True)
    raise SystemExit(1)

_write_lock = threading.Lock()
_requests = {}  # request id -> {cancel: Event, stream, finished: bool, lock: Lock}


def emit(obj):
    line = json.dumps(obj)
    with _write_lock:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()


def get(obj, name, default=None):
    """Attribute or dict access, for litellm chunk objects and plain dicts."""
    if isinstance(obj, dict):
        return obj.get(name, default)
    return getattr(obj, name, default)


def plain(obj):
    """Convert litellm usage-like objects to plain JSON-able values."""
    if obj is None or isinstance(obj, (str, int, float, bool)):
        return obj
    if isinstance(obj, dict):
        return {str(k): plain(v) for k, v in obj.items()}
    if isinstance(obj, (list, tuple)):
        return [plain(v) for v in obj]
    for method in ("model_dump", "dict"):
        fn = getattr(obj, method, None)
        if callable(fn):
            try:
                return plain(fn())
            except Exception:
                pass
    if hasattr(obj, "__dict__"):
        return {str(k): plain(v) for k, v in vars(obj).items() if not k.startswith("_")}
    return str(obj)


def split_auth(headers, api_key):
    """Move a Bearer Authorization header to api_key (sending both would
    send both headers); returns (api_key, remaining headers)."""
    headers = dict(headers or {})
    for key in list(headers):
        if key.lower() == "authorization":
            value = headers[key]
            if not api_key and isinstance(value, str) and value[:7].lower() == "bearer ":
                token = value[7:].strip()
                if token:
                    api_key = token
                del headers[key]
            break
    return api_key, headers


def build_kwargs(request):
    kwargs = {}
    for field in ("model", "api_base", "messages", "temperature", "max_tokens", "reasoning_effort"):
        if request.get(field) is not None:
            kwargs[field] = request[field]
    if request.get("tools"):
        kwargs["tools"] = request["tools"]
    if request.get("extra_body") is not None:
        kwargs["extra_body"] = request["extra_body"]

    api_key, headers = split_auth(request.get("headers"), request.get("api_key"))
    if api_key is not None:
        kwargs["api_key"] = api_key
    if headers:
        kwargs["extra_headers"] = headers

    kwargs["drop_params"] = True
    kwargs["stream"] = True
    kwargs["stream_options"] = {"include_usage": True}
    return kwargs


def first_number(obj, *names):
    for name in names:
        value = get(obj, name)
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            return value
    return None


def openai_models_request(api_base, api_key, headers):
    """(url, headers) for the manual openai listing. litellm's openai
    discovery builds scheme://host/v1/models, dropping any api_base path
    (e.g. OpenRouter /api/v1), so openai listing is done here instead."""
    if not isinstance(api_base, str) or not api_base.strip():
        raise ValueError("openai models: api_base is required")
    hdrs = dict(headers or {})
    if api_key:
        hdrs = {k: v for k, v in hdrs.items() if k.lower() != "authorization"}
        hdrs["Authorization"] = f"Bearer {api_key}"
    return api_base.rstrip("/") + "/models", hdrs


def extract_model_ids(payload):
    if isinstance(payload, list):
        items = payload
    elif isinstance(payload, dict) and isinstance(payload.get("data"), list):
        items = payload["data"]
    else:
        raise ValueError("unexpected models payload shape")
    ids = []
    for item in items:
        mid = item if isinstance(item, str) else get(item, "id")
        if isinstance(mid, str) and mid:
            ids.append(mid)
    return ids


def _httpx_get(url, headers, timeout):
    import httpx

    return httpx.get(url, headers=headers, timeout=timeout)


def openai_model_ids(api_base, api_key, headers, http_get=None):
    url, hdrs = openai_models_request(api_base, api_key, headers)
    resp = (http_get or _httpx_get)(url, headers=hdrs, timeout=15)
    status = resp.status_code
    text = resp.text or ""
    excerpt = " ".join(text.split())[:200]
    if not 200 <= status < 300:
        raise RuntimeError(f"GET {url} failed: HTTP {status}: {excerpt}")
    try:
        payload = json.loads(text)
    except Exception as exc:
        raise RuntimeError(f"GET {url}: bad JSON (HTTP {status}): {excerpt}") from exc
    try:
        return extract_model_ids(payload)
    except ValueError as exc:
        raise RuntimeError(f"GET {url}: {exc} (HTTP {status}): {excerpt}") from exc


def run_models(req_id, request):
    try:
        provider = request.get("provider")
        api_base = request.get("api_base")
        api_key, headers = split_auth(request.get("headers"), request.get("api_key"))
        if provider == "openai":
            ids = openai_model_ids(api_base, api_key, headers)
        else:
            kwargs = {"check_provider_endpoint": True}
            if provider is not None:
                kwargs["custom_llm_provider"] = provider
            if api_base is not None:
                kwargs["api_base"] = api_base
            if api_key is not None:
                kwargs["api_key"] = api_key
            if headers:
                from litellm.types.router import LiteLLM_Params

                kwargs["litellm_params"] = LiteLLM_Params(model="", extra_headers=headers)
            # Real litellm returns provider-API ids verbatim (openai probe), no prefix to strip.
            ids = litellm.get_valid_models(**kwargs) or []
        info_kwargs = {}
        if provider is not None:
            info_kwargs["custom_llm_provider"] = provider
        if api_base is not None:
            info_kwargs["api_base"] = api_base
        if api_key is not None:
            info_kwargs["api_key"] = api_key
        models = []
        for raw in ids:
            if not isinstance(raw, str) or not raw:
                continue
            entry = {"id": raw, "name": raw}
            try:
                info = litellm.get_model_info(raw, **info_kwargs)
            except Exception:
                info = None  # unknown id: keep it, catalog fills defaults
            if info is not None:
                if get(info, "supports_function_calling") is False:
                    continue
                context = first_number(info, "max_input_tokens")
                if context is not None:
                    entry["contextWindow"] = context
                max_tokens = first_number(info, "max_output_tokens", "max_tokens")
                if max_tokens is not None:
                    entry["maxTokens"] = max_tokens
            models.append(entry)
        emit({"id": req_id, "type": "models", "models": models})
    except Exception as exc:
        emit({"id": req_id, "type": "error", "message": str(exc) or repr(exc)})


def _try_close(stream):
    close = getattr(stream, "close", None)
    if callable(close):
        try:
            close()
        except Exception:
            pass


def _abort_request(req_id, state):
    # Reader thread: emit the terminal now; the worker may be blocked in the
    # provider iterator and must never write again afterwards.
    state["cancel"].set()
    with state["lock"]:
        if state["finished"]:
            return
        state["finished"] = True
        emit({"id": req_id, "type": "aborted"})
    if _requests.get(req_id) is state:
        _requests.pop(req_id, None)
    stream = state.get("stream")
    if stream is not None:
        threading.Thread(target=_try_close, args=(stream,), daemon=True).start()


def run_stream(req_id, request, state):
    chunks = []
    cancel = state["cancel"]
    lock = state["lock"]
    stream = None

    def finish(obj):
        with lock:
            if state["finished"]:
                return False
            state["finished"] = True
            emit(obj)
        if _requests.get(req_id) is state:
            _requests.pop(req_id, None)
        return True

    def emit_progress(obj):
        with lock:
            if state["finished"]:
                return False
            emit(obj)
        return True

    def aborted():
        if stream is not None:
            _try_close(stream)
        finish({"id": req_id, "type": "aborted"})

    try:
        stream = litellm.completion(**build_kwargs(request))
        with lock:
            state["stream"] = stream
        if cancel.is_set() or state["finished"]:
            aborted()
            return
        for chunk in stream:
            if cancel.is_set() or state["finished"]:
                aborted()
                return
            chunks.append(chunk)
            choices = get(chunk, "choices") or []
            if not choices:
                continue
            delta = get(choices[0], "delta")
            if delta is None:
                continue
            reasoning = get(delta, "reasoning_content")
            if isinstance(reasoning, str) and reasoning != "":
                if not emit_progress({"id": req_id, "type": "reasoning", "text": reasoning}):
                    return
            content = get(delta, "content")
            if isinstance(content, str) and content != "":
                if not emit_progress({"id": req_id, "type": "content", "text": content}):
                    return
    except Exception as exc:
        if cancel.is_set():
            finish({"id": req_id, "type": "aborted"})
        else:
            finish({"id": req_id, "type": "error", "message": str(exc) or repr(exc)})
        return

    if cancel.is_set() or state["finished"]:
        finish({"id": req_id, "type": "aborted"})
        return
    try:
        built = litellm.stream_chunk_builder(chunks, messages=request.get("messages"))
    except Exception as exc:
        finish({"id": req_id, "type": "error", "message": str(exc) or repr(exc)})
        return
    empty_error = {"id": req_id, "type": "error", "message": "response ended without content or tool calls"}
    if built is None:
        finish(empty_error)
        return
    choices = get(built, "choices") or []
    choice = choices[0] if choices else None
    message = get(choice, "message") if choice is not None else None
    usage_obj = get(built, "usage")
    if usage_obj is None:
        usage = None
    elif callable(getattr(usage_obj, "model_dump", None)):
        usage = plain(usage_obj.model_dump())
    else:
        usage = plain(usage_obj)
    content = get(message, "content") or ""
    thinking_blocks = plain(get(message, "thinking_blocks") or [])
    reasoning = get(message, "reasoning_content") or ""
    if not reasoning and thinking_blocks:
        reasoning = "".join(b.get("thinking", "") for b in thinking_blocks if isinstance(b, dict))
    tool_calls = plain(get(message, "tool_calls") or [])
    if not content and not reasoning and not tool_calls and not thinking_blocks:
        finish(empty_error)
        return
    finish(
        {
            "id": req_id,
            "type": "done",
            "content": content,
            "reasoning": reasoning,
            "thinking_blocks": thinking_blocks,
            "tool_calls": tool_calls,
            "finish_reason": get(choice, "finish_reason") if choice is not None else None,
            "usage": usage,
        }
    )


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except Exception as exc:
            print(f"bad JSON line: {exc}", file=sys.stderr, flush=True)
            continue
        req_id = msg.get("id")
        op = msg.get("op")
        if op == "cancel":
            state = _requests.get(req_id)
            if state is not None:
                _abort_request(req_id, state)
        elif op == "stream":
            state = {"cancel": threading.Event(), "stream": None, "finished": False, "lock": threading.Lock()}
            _requests[req_id] = state
            thread = threading.Thread(
                target=run_stream,
                args=(req_id, msg.get("request") or {}, state),
                daemon=True,
            )
            thread.start()
        elif op == "models":
            thread = threading.Thread(
                target=run_models,
                args=(req_id, msg.get("request") or {}),
                daemon=True,
            )
            thread.start()
        else:
            print(f"unknown op: {op!r}", file=sys.stderr, flush=True)
    # stdin EOF: exit without joining workers (a stalled provider iterator
    # would otherwise keep the sidecar alive forever).
    try:
        sys.stdout.flush()
    except Exception:
        pass
    os._exit(0)


if __name__ == "__main__":
    main()
