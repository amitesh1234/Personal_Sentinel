"""``/api/state`` — the one endpoint the UI reads.

The UI never changes factory state and never computes a threshold. Both rules
live here rather than in the browser, because a threshold computed in the UI is
a second opinion about what the factory is doing, and the two will disagree the
first time one of them is edited alone.

Serving is stdlib only. The factory already refuses a service it would have to
run, back up and patch; an API that needed a framework would be one more thing
between you and a board that is, underneath, some markdown in a git repo.
"""

from __future__ import annotations

import json
from datetime import datetime, timezone
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

from factory.board import DEFAULT_DB_PATH, board

__all__ = ["ANDON", "serve", "state"]

#: Status -> andon lamp. Green is not "good", it is "nobody is waiting on you".
#: Red is reserved for a card that has stopped and needs a human; amber for one
#: that is moving but under review. A lamp that goes red for anything less
#: stops being read.
ANDON: dict[str, str] = {
    "draft": "off",
    "working": "green",
    "defect": "amber",
    "review": "amber",
    "blocked": "red",
    "merged": "off",
}

#: Which department owns a card at each status, for colour and grouping.
DEPARTMENT: dict[str, str] = {
    "draft": "product",
    "working": "delivery",
    "defect": "delivery",
    "review": "qa",
    "blocked": "product",
    "merged": "product",
}


def _pressure(task: dict[str, Any], max_cycles: int) -> float:
    """0.0 to 1.0 — how close this card is to needing a human.

    Computed here, never in the UI. It is a judgement about the factory's
    state, and a judgement made in two places is two judgements.
    """
    cycles = int(task.get("review_cycles") or 0)
    if task.get("status") == "blocked":
        return 1.0
    if max_cycles <= 0:
        return 0.0
    return min(1.0, cycles / max_cycles)


def state(repo: Path | None = None, db_path: Path | None = None) -> dict[str, Any]:
    """The whole board as the UI wants it: stories, tasks, lamps, pressure."""
    repo = Path(repo or ".")
    db_path = Path(db_path or repo / DEFAULT_DB_PATH)
    raw = board(repo, db_path)

    max_cycles = 3
    conf = repo / "factory.conf"
    if conf.is_file():
        for line in conf.read_text(encoding="utf-8").splitlines():
            if line.startswith("MAX_REVIEW_CYCLES="):
                try:
                    max_cycles = int(line.split("=", 1)[1].strip().strip('"'))
                except ValueError:
                    pass

    counts: dict[str, int] = {}
    for story in raw.get("stories", []):
        for task in story.get("tasks", []):
            status = str(task.get("status") or "draft")
            task["andon"] = ANDON.get(status, "off")
            task["department"] = DEPARTMENT.get(status, "product")
            task["pressure"] = _pressure(task, max_cycles)
            counts[status] = counts.get(status, 0) + 1

    return {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "max_review_cycles": max_cycles,
        "counts": counts,
        "stories": raw.get("stories", []),
        "orphan_tasks": raw.get("orphan_tasks", []),
    }


class _Handler(BaseHTTPRequestHandler):
    """Read-only. There is no POST, PUT or DELETE, deliberately."""

    repo: Path
    ui_dir: Path

    def log_message(self, fmt: str, *args: Any) -> None:
        return  # a request log per poll would bury anything worth reading

    def _send(self, code: int, body: bytes, ctype: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0]
        if path == "/api/state":
            try:
                body = json.dumps(state(self.repo), indent=2).encode()
            except Exception as exc:  # noqa: BLE001
                # Say what broke. A board that renders empty on an error looks
                # exactly like a factory with nothing in it.
                body = json.dumps({"error": str(exc)}).encode()
                self._send(500, body, "application/json")
                return
            self._send(200, body, "application/json")
            return

        rel = "index.html" if path in ("/", "") else path.lstrip("/")
        target = (self.ui_dir / rel).resolve()
        if not target.is_file() or self.ui_dir.resolve() not in target.parents:
            self._send(404, b"not found", "text/plain")
            return
        ctype = {
            ".html": "text/html; charset=utf-8",
            ".js": "text/javascript",
            ".css": "text/css",
        }.get(target.suffix, "application/octet-stream")
        self._send(200, target.read_bytes(), ctype)


class _Server(ThreadingHTTPServer):
    """``SO_REUSEADDR``.

    Without it a restart inside the TIME_WAIT window fails with "address
    already in use" — which, while you are iterating on the board, is every
    restart.
    """

    allow_reuse_address = True


def serve(repo: Path, ui_dir: Path, port: int = 8080) -> None:
    """Serve the board on localhost. Bound to 127.0.0.1, never 0.0.0.0."""
    handler = partial(_Handler)
    _Handler.repo = repo
    _Handler.ui_dir = ui_dir
    httpd = _Server(("127.0.0.1", port), handler)
    print(f"  board on http://127.0.0.1:{port}  (read-only, ctrl-c to stop)")
    httpd.serve_forever()
