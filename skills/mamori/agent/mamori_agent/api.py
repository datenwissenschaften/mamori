"""The agent's HTTP API on a Unix socket only root can open. Timers, the admin and the skill all use it.

GET  /v1/health                  {"ok": true, "version"}
GET  /v1/status                  name, mount, lock, running and paused jobs, the last run of each job
GET  /v1/runs?limit=N            the journal's last runs
POST /v1/jobs/<job>[?wait=true]  202 and the run in the background, or with wait the run's end:
                                 200 ok, 500 failed, 409 refused (busy), 503 refused (volume not mounted), 404
"""

import json
import os
import socketserver
import threading
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlsplit

from . import VERSION
from .runner import Refused, Runner

ANSWER = {"ok": 200, "failed": 500, "refused": 409}


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    runner: Runner


class Handler(BaseHTTPRequestHandler):
    server: Server
    server_version = f"mamori-agent/{VERSION}"

    def address_string(self) -> str:
        return "local"

    def answer(self, status: int, body: dict[str, Any]) -> None:
        data = json.dumps(body, indent=1).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:
        url = urlsplit(self.path)
        runner = self.server.runner
        if url.path == "/v1/health":
            self.answer(200, {"ok": True, "version": VERSION})
        elif url.path == "/v1/status":
            self.answer(200, {"version": VERSION, **runner.status()})
        elif url.path == "/v1/runs":
            limit = parse_qs(url.query).get("limit", ["50"])[0]
            self.answer(200, {"runs": runner.runs(int(limit) if limit.isdigit() else 50)})
        else:
            self.answer(404, {"error": f"no such path {url.path}"})

    def do_POST(self) -> None:
        url = urlsplit(self.path)
        runner = self.server.runner
        if not url.path.startswith("/v1/jobs/"):
            self.answer(404, {"error": f"no such path {url.path}"})
            return
        name = url.path.removeprefix("/v1/jobs/")
        try:
            job = runner.claim(name)
        except Refused as error:
            self.answer(error.status, {"result": "refused", "job": name, "message": str(error)})
            return
        if parse_qs(url.query).get("wait") == ["true"]:
            run = runner.run(name, job)
            self.answer(ANSWER[run["result"]], run)
        else:
            threading.Thread(target=runner.run, args=(name, job), daemon=True).start()
            self.answer(202, {"result": "started", "job": name})


def serve(runner: Runner, path: Path) -> Server:
    """Binds the socket with mode 600 from the start, so no other user can ever connect."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.unlink(missing_ok=True)
    umask = os.umask(0o177)
    try:
        server = Server(str(path), Handler)
    finally:
        os.umask(umask)
    server.runner = runner
    return server
