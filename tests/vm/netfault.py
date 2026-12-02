"""Broken package mirrors on the host's loopback, reached by the guest at 10.0.2.2."""
from __future__ import annotations

import collections
import http.server
import threading
import time
import urllib.error
import urllib.request

GUEST_HOST = "10.0.2.2"
UPSTREAM = "https://fastly.mirror.pkgbuild.com"


class BrokenMirror:
    """One misbehaving mirror. ``mode`` is an HTTP status to answer with, "stall" (headers,
    then silence) or "throttle" (a real Arch mirror, passed through at ``rate`` bytes/s)."""

    def __init__(self, mode: int | str, rate: int = 0):
        self.mode, self.rate = mode, rate
        self.hits: collections.Counter[str] = collections.Counter()
        self._release = threading.Event()
        mirror = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                mirror.hits[self.path] += 1
                try:
                    mirror.answer(self)
                except (BrokenPipeError, ConnectionResetError, TimeoutError):
                    pass

            def log_message(self, *args):
                pass

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.httpd.daemon_threads = True
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    @property
    def server_line(self) -> str:
        return f"Server = http://{GUEST_HOST}:{self.port}/$repo/os/$arch"

    def answer(self, request: http.server.BaseHTTPRequestHandler) -> None:
        if isinstance(self.mode, int):
            request.send_response(self.mode)
            request.send_header("Content-Length", "0")
            request.end_headers()
        elif self.mode == "stall":
            request.send_response(200)
            request.send_header("Content-Length", "1000000")
            request.end_headers()
            request.wfile.flush()
            self._release.wait(120)
        else:
            self._proxy(request)

    def _proxy(self, request: http.server.BaseHTTPRequestHandler) -> None:
        try:
            upstream = urllib.request.urlopen(UPSTREAM + request.path, timeout=30)
        except urllib.error.HTTPError as e:
            request.send_response(e.code)
            request.send_header("Content-Length", "0")
            request.end_headers()
            return
        with upstream:
            request.send_response(200)
            request.send_header("Content-Length", upstream.headers["Content-Length"])
            request.end_headers()
            chunk = max(4096, self.rate // 10)
            while data := upstream.read(chunk):
                request.wfile.write(data)
                if self.rate:
                    time.sleep(len(data) / self.rate)

    def close(self) -> None:
        self._release.set()
        self.httpd.shutdown()
        self.httpd.server_close()
