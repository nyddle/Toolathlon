#!/usr/bin/env python3
"""Tiny local proxy that forwards OpenAI-compatible requests to an upstream
endpoint authenticated with an ``X-Token`` header (e.g. GigaChat checkpoints
served behind tuna.am tunnels).

Toolathlon's agent scaffold and WS client authenticate with
``Authorization: Bearer <key>``, which such endpoints reject. This proxy
listens on localhost, strips the client's Authorization header and injects
``X-Token: $GIGACHAT_TOKEN`` instead.

Usage:
    GIGACHAT_TOKEN=... python scripts/xtoken_proxy.py \
        --upstream https://krestnikov-10b-reasoning.ru.tuna.am --port 8090

Extra defaults can be injected into every chat-completion request body when
the client did not set them (matching how the endpoint is meant to be
called), e.g. --inject '{"skip_special_tokens": false}'.
"""

import argparse
import json
import os
import ssl
import sys
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UPSTREAM = ""
TOKEN = ""
INJECT = {}
READ_TIMEOUT = 1800

HOP_BY_HOP = {
    "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
    "te", "trailers", "transfer-encoding", "upgrade", "host", "authorization",
    "content-length", "accept-encoding",
}


class ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("[xtoken-proxy] %s\n" % (fmt % args))

    def _forward(self, body=None):
        url = UPSTREAM.rstrip("/") + self.path
        headers = {k: v for k, v in self.headers.items()
                   if k.lower() not in HOP_BY_HOP}
        headers["X-Token"] = TOKEN

        if body and INJECT and self.path.rstrip("/").endswith("/chat/completions"):
            try:
                payload = json.loads(body)
                for key, value in INJECT.items():
                    payload.setdefault(key, value)
                body = json.dumps(payload).encode()
            except (ValueError, AttributeError):
                pass  # not JSON — forward untouched

        req = urllib.request.Request(url, data=body, headers=headers,
                                     method=self.command)
        try:
            resp = urllib.request.urlopen(req, timeout=READ_TIMEOUT,
                                          context=ssl.create_default_context())
            status, resp_headers, data = resp.status, resp.headers, resp.read()
        except urllib.error.HTTPError as e:
            status, resp_headers, data = e.code, e.headers, e.read()
        except Exception as e:  # network/timeout — surface as 502
            data = json.dumps({"error": {"message": f"xtoken-proxy upstream error: {e}",
                                         "type": "upstream_error"}}).encode()
            self.send_response(502)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        self.send_response(status)
        for k, v in resp_headers.items():
            if k.lower() not in HOP_BY_HOP and k.lower() != "content-encoding":
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path in ("/health", "/ping"):
            body = b"ok"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self._forward()

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        self._forward(self.rfile.read(length) if length else None)


def main():
    global UPSTREAM, TOKEN, INJECT, READ_TIMEOUT
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True,
                        help="Upstream base URL, e.g. https://host.example (without /v1)")
    parser.add_argument("--port", type=int, default=8090)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--inject", default='{"skip_special_tokens": false}',
                        help="JSON object merged into chat-completion bodies as defaults; '{}' to disable")
    parser.add_argument("--timeout", type=int, default=1800,
                        help="Upstream read timeout in seconds")
    args = parser.parse_args()

    UPSTREAM = args.upstream
    TOKEN = os.environ.get("GIGACHAT_TOKEN", "")
    if not TOKEN:
        sys.exit("ERROR: GIGACHAT_TOKEN environment variable is not set")
    INJECT = json.loads(args.inject)
    READ_TIMEOUT = args.timeout

    server = ThreadingHTTPServer((args.host, args.port), ProxyHandler)
    print(f"[xtoken-proxy] listening on http://{args.host}:{args.port} -> {UPSTREAM}",
          flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
