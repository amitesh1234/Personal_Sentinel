"""Adapt the factory's own state to the shape the Factory-floor app expects.

The app is built and passing; its scene is not something to reproduce from a
spec. What it needs is `/api/state` in its own vocabulary — which is richer
than the factory's in several places, and this module is where that gap is made
explicit rather than papered over.

Everything here is a mapping. Nothing is invented: where the factory does not
know something the field is null or plainly empty, because a UI filling in a
plausible value is exactly how a board starts lying. Two numbers the app shows
prominently — `pr` and `waitingMinutes` — are null and 0 for that reason, and
will stay so until something in the factory actually records them.
"""

from __future__ import annotations

import re
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from factory.board import ALIASES
from factory.intake import parse_requirements

__all__ = ["acceptance_file", "criteria", "floor_state"]

#: The factory viewing itself. Any other project overrides this from its own
#: factory.conf; see factory.projects, where a project is a directory rather
#: than a row someone has to remember to write.
PROJECT = {"id": "factory", "key": "FAC", "name": "Factory"}

#: The factory's status vocabulary -> the app's displayState.
#:
#: Every value here must be a key of the app's sprite table
#: (idle / working / verifying / blocked / stopping / failed). It indexes that
#: table directly, so a value outside the set is not a cosmetic mismatch — it
#: is `undefined.lamp` and a blank office.
DISPLAY = {
    "draft": "idle",
    "queued": "idle",
    "working": "working",
    "defect": "working",
    "review": "verifying",
    "blocked": "blocked",
    "merged": "idle",
}

#: -> the app's issue status vocabulary.
ISSUE_STATUS = {
    "draft": "draft",
    "queued": "submitted",
    "working": "working",
    "defect": "working",
    "review": "review",
    "blocked": "stopped",
    "merged": "completed",
}

#: The factory's department names -> the app's three.
#:
#: The app groups by product/tech/qa and nothing else, so `delivery` — which
#: the status map produces for a card in flight — matches no department, no
#: filter and no pressure bar. Same class of bug as a displayState outside the
#: sprite table: not a wrong label, a value nothing can look up.
DEPARTMENTS = {"product": "product", "delivery": "tech", "tech": "tech", "qa": "qa"}

#: Desk state -> face and colour. Straight from docs/OFFICE-STATES.md, which
#: fixed these before anything was built, in that order: metric, then face.
#:
#: Computed here, on the server, because that document is explicit that the
#: view renders and never decides. And `waiting` is deliberately not `broken`:
#: a worker that stopped to ask a question is doing the one thing this system
#: was built to make it do. Rendering that as anger teaches you to dread the
#: correct behaviour.
#: Five faces were five yellow circles at 15px on a laptop — the shapes only
#: differ in the eyebrows, which is the first detail lost when a glyph is
#: small. These differ in SILHOUETTE and in hue, so the state survives being
#: tiny and survives a greyscale screenshot, which is what
#: OFFICE-STATES.md's "colour is never the only channel" is protecting.
FACE = {
    "ready": "☕", "working": "⚙️", "stressed": "🔥",
    "waiting": "❓", "broken": "⛔",
}
MOOD_COLOUR = {
    "ready": "green", "working": "neutral", "stressed": "orange",
    "waiting": "blue", "broken": "red",
}

#: What a human may do next, by task status. One legal move, not a free
#: choice: the hand-offs belong to run.sh, which is the only thing that
#: decides who acts next. A dropdown offering QA a task the worker has not
#: started is offering a move the factory will not honour.
NEXT_ACTION = {
    "draft": ("start", "Start", "Nothing has begun. This queues it for the worker."),
    "submitted": (None, None, "Queued. The orchestrator picks it up; nothing for you until it does."),
    "working": (None, None, "The worker has it. Nothing for you until it stops or asks."),
    "review": (None, None, "With QA. It comes back to you as [READY] or [DEFECT]."),
    "stopped": ("answer", "Answer", "Stopped and waiting on you."),
    "failed": ("answer", "Answer", "It stopped. Read the thread, then answer."),
    "completed": (None, None, "Merged."),
}

#: assignee id -> how the app names the desk.
ASSIGNEE = {
    "work": {"kind": "agent", "label": "Tech worker", "role": "work"},
    "qa-exec": {"kind": "agent", "label": "QA worker", "role": "qa-exec"},
    "human": {"kind": "human", "label": "You", "role": None},
}

#: What each desk may and may not do.
#:
#: A transcription of `.agents/roles/*.md` and `scripts/product-owned.txt`,
#: which are the enforcement. Nothing here grants or denies anything — the
#: Unix permissions and gate 8 do that, and chmod does not negotiate. This is
#: the caption under the picture. **If a role's powers change, both move
#: together**; the same duplication `factory.status` carries for
#: REQUIRED_SECTIONS, and for the same reason: the authority is not importable
#: from Python.
CAPABILITIES: dict[str, dict[str, list[str]]] = {
    "human": {
        "can": ["Approves task lists", "Answers blocked cards", "Owns checks.sh",
                "Merges to main"],
        "cannot": [],
    },
    "work": {
        "can": ["Writes src/ and tests/unit", "Runs checks.sh until it exits 0",
                "Opens a pull request", "Posts [CLARIFY] and stops"],
        "cannot": ["Edit specs, acceptance tests or checks.sh", "Mark a card done",
                   "Merge"],
    },
    "qa-exec": {
        "can": ["Writes the acceptance tests", "Runs the branch and tries to break it",
                "Comments [DEFECT] or [READY]", "Closes a card"],
        "cannot": ["Write src/", "Fix what it finds", "Merge"],
    },
    "spec": {
        "can": ["Writes requirements/ and tasks/", "Writes acceptance tests",
                "Answers [CLARIFY]"],
        "cannot": ["Write src/", "Run the loop", "Merge"],
    },
    "techlead": {
        "can": ["Breaks a story into tasks",
                "Defines each task's requirements and criteria",
                "Merges a task into its story branch"],
        "cannot": ["Write src/", "Do a worker's task", "Merge to main"],
    },
    "qa-design": {
        "can": ["Defines story acceptance criteria", "Checks nothing is untested",
                "Sets the review bar"],
        "cannot": ["Write code", "Do a worker's task", "Advance any card"],
    },
}

_REQ = re.compile(r"\*\*(REQ-[\w.-]+)\*\*\s*[—-]\s*(.+?)(?=\n\*\*REQ-|\Z)", re.DOTALL)
_TEST_FN = re.compile(r"^def (test_\w+)", re.MULTILINE)


def _desk(task: dict[str, Any]) -> str:
    """The task's assignee as a desk id.

    A task stores the Unix user that owns it — `delivery`, `qa` — while every
    desk is keyed by role id. Without this the office reported `assignee: null`
    on every card while the board beside it showed four tasks at that desk.
    """
    who = str(task.get("assignee") or "")
    return ALIASES.get(who, who)


def _num(task_id: str) -> int:
    digits = "".join(ch for ch in str(task_id) if ch.isdigit())
    return int(digits) if digits else 0


def _age_minutes(path: str | None) -> int:
    """Minutes since this card's file last changed.

    Not "age of the card" — the factory does not stamp a card when it opens.
    This is the mtime of the markdown, which is a real number with a narrower
    meaning than the app's label implies. Better a true small number than an
    invented plausible one.
    """
    if not path:
        return 0
    try:
        return max(0, int((time.time() - Path(path).stat().st_mtime) / 60))
    except OSError:
        return 0


def acceptance_file(repo: Path, rid: str) -> Path | None:
    """`tests/acceptance/<story>/test_req_<nnn>.py` — one file per REQ-ID."""
    tail = rid.split("-")[-1].lower()
    for cand in sorted((repo / "tests" / "acceptance").rglob(f"test_req_{tail}.py")):
        return cand
    return None


def criteria(test: Path | None) -> list[str]:
    """One test function per acceptance criterion — so the functions are the list.

    Read from the acceptance test rather than from prose in the task file.
    The handbook requires exactly this correspondence, which makes the test
    file the only place the criteria are enumerated rather than described.
    """
    if test is None or not test.is_file():
        return []
    body = test.read_text(encoding="utf-8", errors="replace")
    out = []
    for fn in _TEST_FN.findall(body):
        name = re.sub(r"^test_req_\d+_", "", fn).replace("_", " ").strip()
        if name:
            out.append(name[0].upper() + name[1:])
    return out


def _requirements(repo: Path, cards: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Every REQ-ID, with the cards that claim it and the test that covers it.

    `testStatus` is coarse on purpose. The factory knows whether an acceptance
    test file exists for a REQ-ID and whether the cards claiming it have
    merged. It does not record a per-run result per requirement, so:

      missing  no `test_req_<nnn>.py` exists
      passing  the test exists and every claiming card has merged
      failing  the test exists and something is still open against it

    Reporting a per-criterion pass/fail the factory never measured would be
    the most convincing kind of wrong.
    """
    stories = {c["title"]: c for c in cards if c["type"] == "story"}
    out: list[dict[str, Any]] = []
    for md in sorted((repo / "requirements").glob("*.md")):
        story_card = next(
            (c for c in stories.values() if c.get("slug") == md.stem), None)
        for req in parse_requirements(md):
            rid, text = req["id"], req["text"]
            claimed = [c for c in cards if rid in (c.get("reqIds") or [])]
            test = acceptance_file(repo, rid)
            # Only the subtasks decide. A story card lists its children's
            # REQ-IDs and carries no status of its own, so counting it would
            # hold every requirement at `failing` for as long as the story is
            # open — which is to say, always.
            doing = [c for c in claimed if c["type"] != "story"]
            done = bool(doing) and all(c["status"] == "completed" for c in doing)
            trigger, _, response = text.strip().partition("THE SYSTEM SHALL")
            out.append({
                "id": rid,
                "story": ({"id": story_card["id"], "title": story_card["title"]}
                          if story_card else None),
                "trigger": trigger.replace("WHEN", "", 1).strip(" \n*—-"),
                "response": (response or text).strip(" \n*—-"),
                # What you SAID correct means, from the story file. The test
                # function names are evidence of what is actually checked —
                # reported beside it, never instead of it, so a spec with four
                # criteria and a test with two is visible rather than averaged.
                "criteria": req["criteria"] or criteria(test),
                "criteriaSpecified": req["criteria"],
                "criteriaTested": criteria(test),
                "test": str(test.relative_to(repo)) if test else None,
                "testStatus": "missing" if test is None else "passing" if done else "failing",
                "source": md.name,
                "cards": [c["id"] for c in claimed],
            })
    return out


def _card_acceptance(card: dict[str, Any], reqs_tested: dict[str, bool]) -> list[dict[str, Any]]:
    """One line per claimed REQ-ID: does its acceptance test pass?

    `pending` rather than `failing` while a card is still draft or submitted —
    a test that has not been run yet has not failed.
    """
    started = card["status"] not in ("draft", "submitted")
    out = []
    for rid in card.get("reqIds") or []:
        if not reqs_tested.get(rid):
            status = "missing"
        elif not started:
            status = "pending"
        else:
            status = "passing" if card["status"] == "completed" else "failing"
        out.append({"text": f"{rid} acceptance test passes", "req": rid, "status": status})
    return out


def _cards(state: dict[str, Any], project: dict[str, Any]) -> list[dict[str, Any]]:
    """Stories and tasks as the app's flat issue list."""
    out: list[dict[str, Any]] = []
    for story in state.get("stories", []):
        sid = abs(hash(story["slug"])) % 900 + 100
        out.append({
            "id": sid, "key": f"{project['key']}-{sid}", "projectId": project["id"],
            "type": "story", "parent": None, "title": story.get("title") or story["slug"],
            "slug": story["slug"],
            "description": story.get("description", ""), "status": "working",
            "department": "product", "tier": 0,
            "reqIds": [r["id"] for r in story.get("requirements", [])],
            "dependsOn": [],
            "assignee": ASSIGNEE["human"],
            "acceptance": [], "claimedBy": None, "branch": None, "pr": None,
            "lastSignal": None, "ageMinutes": 0, "iterations": 0,
            "url": f"#{project['key']}-{sid}",
        })
        for t in story.get("tasks", []):
            n = _num(t.get("id"))
            status = ISSUE_STATUS.get(str(t.get("status")), "draft")
            out.append({
                "id": n, "key": f"{project['key']}-{n}", "projectId": project["id"],
                "type": "subtask", "parent": sid, "title": t.get("title", ""),
                "slug": t.get("slug", ""),
                "description": "", "status": status,
                "department": DEPARTMENTS.get(
                    str(t.get("department")),
                    {"work": "tech", "qa-exec": "qa"}.get(_desk(t), "tech")),
                "tier": t.get("tier") or 1, "reqIds": t.get("claims") or [],
                "dependsOn": t.get("depends_on") or [],
                "assignee": ASSIGNEE.get(_desk(t)),
                "displayState": DISPLAY.get(str(t.get("status")), "idle"),
                "reviewCycles": t.get("review_cycles") or 0,
                "iterations": t.get("review_cycles") or 0,
                "acceptance": [],
                # A host claims a card only while a session is on it. Assigned
                # is not claimed; the agents list is what proves a session.
                "claimedBy": None,
                "branch": t.get("branch") or (None if status == "draft" else f"feature/CARD-{t.get('id')}"),
                # No pull request exists until something opens one, and nothing
                # has. A number here would be a link to nowhere.
                "pr": None,
                "lastSignal": None,
                "ageMinutes": _age_minutes(t.get("path")),
                "url": f"#{project['key']}-{n}",
                # The single legal move from here, decided on the server.
                "nextAction": NEXT_ACTION.get(status, (None, None, ""))[0],
                "nextLabel": NEXT_ACTION.get(status, (None, None, ""))[1],
                "nextWhy": NEXT_ACTION.get(status, (None, None, ""))[2],
            })
    return out


def _attention(state: dict[str, Any], cards: list[dict[str, Any]],
               project: dict[str, Any]) -> list[dict[str, Any]]:
    """What is actually waiting on a person. Nothing else belongs here.

    An attention list that includes anything less than "a human must act"
    stops being read, and then the one entry that mattered scrolls past.

    Two kinds qualify, and a task assigned to you is the second:

    P1  a desk is broken or blocked — the factory has stopped
    P2  a task sits with a human — nobody else will move it

    Leaving out the second was a real hole. The human's desk read "1 waiting
    on you" while the header counted 0, because the note and the list were
    computed from different things. They now come from this one function.
    """
    out = []
    for task in cards:
        if task["type"] == "story" or task["status"] == "completed":
            continue
        who = task.get("assignee") or {}
        if who.get("kind") != "human":
            continue
        out.append({
            "card": task["id"], "key": task["key"],
            # Not "input-required": that is a question waiting on an answer.
            # This task is simply on a human's desk, which the app has no word
            # for — the installer teaches it one.
            "reason": "assigned",
            "severity": "P2",
            "tag": None,
            "excerpt": task.get("title", ""),
            "waitingMinutes": 0,     # the factory does not clock this yet
            "url": task["url"],
        })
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
            started = datetime.fromtimestamp(log.stat().st_mtime, tz=timezone.utc)
            out.append({
                "window": f"card-{n}", "role": c["id"], "model": c.get("model", ""),
                "department": c.get("department", "tech"), "host": "local",
                "card": n, "displayState": DISPLAY.get(str(t.get("status")), "working"),
                "iteration": int(rounds[-1]) if rounds else 0,
                "tokens": int(peaks[-1]) if peaks else 0,
                "tokenCap": 400000,
                "startedAt": started.isoformat(timespec="seconds"),
                "activity": t.get("title", ""),
                "lastLine": (text.strip().splitlines() or [""])[-1][:200],
            })
    return out


def _viewed_first(
    projects: list[dict[str, Any]] | None, project: dict[str, Any]
) -> list[dict[str, Any]]:
    """Order the list so the project being served leads it."""
    if not projects:
        return [project]
    lead = [p for p in projects if p["id"] == project["id"]]
    rest = [p for p in projects if p["id"] != project["id"]]
    return (lead or [project]) + rest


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
    requirements = _requirements(repo, cards)

    tested = {r["id"]: r["testStatus"] != "missing" for r in requirements}
    for card in cards:
        card["acceptance"] = _card_acceptance(card, tested)

    attention = _attention(state, cards, project)
    waiting = len(attention)
    agents = _agents(repo, state)
    claimed = {a["card"]: a["host"] for a in agents}
    for card in cards:
        card["claimedBy"] = claimed.get(card["id"])

    crew = state.get("crew", [])
    by_dept: dict[str, float] = {}
    for c in crew:
        dept = c.get("department", "tech")
        by_dept[dept] = max(by_dept.get(dept, 0.0), float(c.get("load") or 0))

    return {
        "generatedAt": state.get("generated_at"),
        # The project being VIEWED must come first. The app never reads
        # state.project — it selects `projects[0].id` and then filters cards
        # by `projectId`, so a list led by the factory showed the factory's
        # header and none of the chosen project's tasks, whatever ?project=
        # said.
        "projects": _viewed_first(projects, project),
        "project": project["id"],
        "hosts": [{
            "id": "local",
            "slots": sum(1 for c in crew if c.get("live")),
            "slotsUsed": len(agents),
            "authOk": True,
        }],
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
                "running": sum(1 for a in agents if a["role"] == c["id"]),
                # Work on the desk, whether or not a session is on it. The
                # office uses this to decide who stays at their chair: having
                # work and doing it are different, but neither is wandering.
                "assigned": len(c.get("tasks", [])),
                # The desk's own mood, from the metric in OFFICE-STATES.md.
                "deskState": c.get("state", "ready"),
                "face": FACE.get(str(c.get("state")), "🙂"),
                "mood": MOOD_COLOUR.get(str(c.get("state")), "neutral"),
                **CAPABILITIES.get(c["id"], {"can": [], "cannot": []}),
                # Read off the attention list rather than counted again, so
                # the desk and the header cannot say different numbers.
                **({"note": f"{waiting} waiting on you" if waiting else "All clear"}
                   if c["id"] == "human" else {}),
            }
            for c in crew
        ],
        "requirements": requirements,
        "agents": agents,
        "cards": cards,
        "attention": attention,
    }
