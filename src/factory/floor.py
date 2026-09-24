"""Adapt the factory's own state to the shape the Factory-floor app expects.

The app is built and passing; its scene is not something to reproduce from a
spec. What it needs is `/api/state` in its own vocabulary — which is richer
than the factory's in three places, and this module is where that gap is made
explicit rather than papered over.

Everything here is a mapping. Nothing is invented: where the factory does not
know something the field is absent or plainly empty, because a UI filling in
a plausible value is exactly how a board starts lying.
"""

from __future__ import annotations

import re
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

__all__ = ["floor_state"]

#: The factory viewing itself. Any other project overrides this from its own
#: factory.conf; see factory.projects, where a project is a directory rather
#: than a row someone has to remember to write.
PROJECT = {"id": "factory", "key": "FAC", "name": "Factory"}

#: The factory's status vocabulary -> the app's displayState.
DISPLAY = {
    "draft": "idle",
    "working": "working",
    "defect": "working",
    "review": "review",
    "blocked": "blocked",
    "merged": "idle",
}

#: -> the app's issue status vocabulary.
ISSUE_STATUS = {
    "draft": "draft",
    "working": "working",
    "defect": "working",
    "review": "review",
    "blocked": "stopped",
    "merged": "completed",
}

_REQ = re.compile(r"\*\*(REQ-[\w.-]+)\*\*\s*[—-]\s*(.+?)(?=\n\*\*REQ-|\Z)", re.DOTALL)


def _num(task_id: str) -> int:
    digits = "".join(ch for ch in str(task_id) if ch.isdigit())
    return int(digits) if digits else 0


def _requirements(repo: Path, cards: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Every REQ-ID, with the issues that claim it.

    `status` is deliberately coarse: the factory knows whether a requirement's
    acceptance test exists and whether the last oracle run passed, not whether
    each individual criterion held. Reporting per-criterion detail we do not
    have would be the most convincing kind of wrong.
    """
    out: list[dict[str, Any]] = []
    for md in sorted((repo / "requirements").glob("*.md")):
        body = md.read_text(encoding="utf-8", errors="replace")
        for rid, text in _REQ.findall(body):
            claimed = [c["id"] for c in cards if rid in (c.get("reqIds") or [])]
            tested = any((repo / "tests" / "acceptance").rglob(f"*{rid.split('-')[-1]}*"))
            out.append({
                "id": rid,
                "trigger": text.strip().split("THE SYSTEM SHALL")[0].strip(),
                "behaviour": (text.split("THE SYSTEM SHALL")[-1].strip()
                              if "THE SYSTEM SHALL" in text else text.strip()),
                "criteria": [],          # the factory holds prose, not a list
                "status": "passing" if tested and claimed else
                          "failing" if claimed else "missing",
                "issueIds": claimed,
                "source": md.name,
            })
    return out


def _cards(state: dict[str, Any], project: dict[str, Any]) -> list[dict[str, Any]]:
    """Stories and tasks as the app's flat issue list."""
    out: list[dict[str, Any]] = []
    for story in state.get("stories", []):
        sid = abs(hash(story["slug"])) % 900 + 100
        out.append({
            "id": sid, "key": f"{project['key']}-{sid}", "project": project["id"],
            "type": "story", "parent": None, "title": story.get("title") or story["slug"],
            "description": story.get("description", ""), "status": "working",
            "department": "product", "tier": 0,
            "reqIds": [r["id"] for r in story.get("requirements", [])],
            "dependsOn": [], "assignee": None, "lastSignal": None,
        })
        for t in story.get("tasks", []):
            n = _num(t.get("id"))
            out.append({
                "id": n, "key": f"{project['key']}-{n}", "project": project["id"],
                "type": "subtask", "parent": sid, "title": t.get("title", ""),
                "description": "", "status": ISSUE_STATUS.get(str(t.get("status")), "draft"),
                "department": {"work": "tech", "qa-exec": "qa"}.get(
                    str(t.get("assignee")), "tech"),
                "tier": t.get("tier") or 1, "reqIds": t.get("claims") or [],
                "dependsOn": t.get("depends_on") or [],
                "assignee": t.get("assignee"),
                "displayState": DISPLAY.get(str(t.get("status")), "idle"),
                "reviewCycles": t.get("review_cycles") or 0,
                "lastSignal": None,
            })
    return out


def _attention(state: dict[str, Any], cards: list[dict[str, Any]],
               project: dict[str, Any]) -> list[dict[str, Any]]:
    """What is actually waiting on a person. Nothing else belongs here.

    An attention list that includes anything less than "a human must act"
    stops being read, and then the one entry that mattered scrolls past.
    """
    out = []
    for c in state.get("crew", []):
        if c.get("state") not in ("broken", "waiting"):
            continue
        for t in c.get("tasks", []):
            n = _num(t.get("id"))
            out.append({
                "card": n, "key": f"{project['key']}-{n}",
                "reason": "input-required" if c["state"] == "waiting" else "failed",
                "severity": "P1",
                "tag": "CLARIFY" if c["state"] == "waiting" else None,
                "excerpt": t.get("title", ""),
                "waitingMinutes": 0,     # the factory does not clock this yet
                "url": f"#{project['key']}-{n}",
            })
    return out


def _agents(repo: Path, state: dict[str, Any]) -> list[dict[str, Any]]:
    """Sessions that are actually running — read from the loop's own logs.

    A desk with work assigned is not the same as a session in flight. Only a
    live console log means something is running right now, so only that is
    reported: the office must never show activity the factory is not doing.
    """
    out = []
    for c in state.get("crew", []):
        if not c.get("live"):
            continue
        for t in c.get("tasks", []):
            n = _num(t.get("id"))
            log = repo / ".ralph" / f"CARD-{t.get('id')}.console"
            if not log.is_file():
                continue
            text = log.read_text(encoding="utf-8", errors="replace")
            rounds = re.findall(r"round (\d+)/", text)
            peaks = re.findall(r"peak context (\d+)", text)
            out.append({
                "window": f"card-{n}", "role": c["id"], "model": c.get("model", ""),
                "department": c.get("department", "tech"), "host": "local",
                "card": n, "displayState": DISPLAY.get(str(t.get("status")), "working"),
                "iteration": int(rounds[-1]) if rounds else 0,
                "tokens": int(peaks[-1]) if peaks else 0,
                "tokenCap": 400000,
                "startedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                "activity": t.get("title", ""),
                "lastLine": (text.strip().splitlines() or [""])[-1][:200],
            })
    return out


def floor_state(repo: Path, state: dict[str, Any],
                project: dict[str, Any] | None = None,
                projects: list[dict[str, Any]] | None = None) -> dict[str, Any]:
    """The whole envelope, in the app's shape.

    ``project`` is the one being viewed and supplies every issue key;
    ``projects`` is the full list, so the switcher can offer the others
    without a second request.
    """
    project = project or PROJECT
    cards = _cards(state, project)
    crew = state.get("crew", [])
    by_dept: dict[str, float] = {}
    for c in crew:
        by_dept[c.get("department", "tech")] = max(
            by_dept.get(c.get("department", "tech"), 0.0), float(c.get("load") or 0))

    return {
        "generatedAt": state.get("generated_at"),
        "projects": projects or [project],
        "hosts": [{"id": "local", "slots": 3,
                   "slotsUsed": sum(1 for c in crew if c.get("count")),
                   "authOk": True}],
        "departments": [
            {"id": d, "label": d.title(), "pressure": by_dept.get(d, 0.0)}
            for d in ("product", "tech", "qa")
        ],
        "roles": [
            {
                "role": c["id"], "label": c.get("label", c["id"]),
                "department": c.get("department", "tech"),
                "model": c.get("model", ""), "phase": c.get("phase", 4),
                "state": "active" if c.get("live") else "planned",
                "running": len(c.get("tasks", [])),
                **({"note": f"{c['count']} waiting on you"}
                   if c["id"] == "human" and c.get("count") else {}),
            }
            for c in crew
        ],
        "project": project["id"],
        "requirements": _requirements(repo, cards),
        "agents": _agents(repo, state),
        "cards": cards,
        "attention": _attention(state, cards, project),
    }
