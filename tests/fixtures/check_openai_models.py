# SPDX-License-Identifier: MIT
"""Pure-function checks for the sidecar's manual openai listing.

Loads python/slopcode_litellm.py (with the fake litellm from this fixtures
dir on sys.path, so no real litellm/httpx is needed), calls
openai_model_ids with an injected fake getter, and prints one JSON object
describing urls/headers used and ids/errors returned. Run by
tests/test_models.lua with the system python3.
"""

import importlib.util
import json
import sys
from pathlib import Path
from types import SimpleNamespace

FIXTURES = Path(__file__).resolve().parent
sys.path.insert(0, str(FIXTURES))

SIDECAR = FIXTURES.parents[1] / "python" / "slopcode_litellm.py"
spec = importlib.util.spec_from_file_location("slopcode_litellm", SIDECAR)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def getter_factory(status, text, seen):
    def get(url, headers=None, timeout=None):
        seen.append({"url": url, "headers": headers, "timeout": timeout})
        return SimpleNamespace(status_code=status, text=text)

    return get


def run(label, api_base, api_key, headers, status, text):
    seen = []
    out = {"seen": seen}
    try:
        out["ids"] = mod.openai_model_ids(
            api_base, api_key, headers, http_get=getter_factory(status, text, seen)
        )
    except Exception as exc:
        out["error"] = str(exc)
    return {label: out}


result = {}
# data shape, path-prefixed api_base, api_key wins over a stale Authorization header
result.update(
    run(
        "data_case",
        "https://openrouter.ai/api/v1/",
        "sekrit",
        {"X-Custom": "1", "authorization": "Bearer old"},
        200,
        json.dumps({"data": [{"id": "gpt-x"}, {"id": 7}, "plain-x"]}),
    )
)
# bare list shape, no api_key: existing headers pass through untouched
result.update(
    run("bare_case", "http://127.0.0.1:9/v1", None, {"Authorization": "Basic zz"}, 200, '[{"id": "a"}, "b"]')
)
result.update(run("unauthorized", "https://x.test/api/v1", "bad-token", {}, 401, '{"error":"unauthorized"}'))
result.update(run("bad_json", "https://x.test/v1", None, {}, 200, "not json at all"))
result.update(run("bad_shape", "https://x.test/v1", None, {}, 200, '{"nope": 1}'))
result.update(run("no_base", None, None, {}, 200, "[]"))
result.update(run("empty_base", "  ", None, {}, 200, "[]"))

print(json.dumps(result))
