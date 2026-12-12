# SPDX-License-Identifier: MIT
"""Tiny local HTTP server for the openai manual-listing test (127.0.0.1 only).

Usage: models_server.py <port-file> <requests-file>
Binds an ephemeral port, writes it to the port file, and appends every
request as a JSON line {"path": ..., "headers": {...}}.

Routes:
  /api/v1/models   -> {"data": [{"id": "gpt-x"}, {"id": "embed-x"},
                                {"id": "vendor/custom-1"}]}
  /bare/v1/models  -> bare list [{"id": "plain-x"}, "str-id"]
  /badjson/...     -> 200 with non-JSON body
  Authorization: Bearer bad-token -> 401 (any path)
  anything else    -> 404
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_FILE = sys.argv[1]
REQUESTS_FILE = sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        with open(REQUESTS_FILE, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"path": self.path, "headers": dict(self.headers)}) + "\n")
        path = self.path.split("?")[0]
        if self.headers.get("Authorization") == "Bearer bad-token":
            self._send(401, {"error": "unauthorized"})
        elif path.startswith("/badjson/"):
            self._send(200, b"not json at all", "text/plain")
        elif path == "/bare/v1/models":
            self._send(200, [{"id": "plain-x"}, "str-id"])
        elif path == "/api/v1/models":
            self._send(
                200,
                {"data": [{"id": "gpt-x"}, {"id": "embed-x"}, {"id": "vendor/custom-1"}]},
            )
        else:
            self._send(404, {"error": f"not found: {path}"})

    def _send(self, code, payload, content_type="application/json"):
        body = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w", encoding="utf-8") as fh:
    fh.write(str(server.server_address[1]))
server.serve_forever()
