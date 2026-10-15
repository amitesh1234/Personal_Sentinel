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
import zlib
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from factory.board import ALIASES, _git_common_dir
from factory.intake import parse_requirements

__all__ = ["acceptance_file", "criteria", "floor_state"]

#: The factory viewing itself. Any other project overrides this from its own
#: factory.conf; see factory.projects, where a project is a directory rather
#: than a row someone has to remember to write.
PROJECT = {"id": "factory", "key": "FAC", "name": "Factory"}

#: The factory's status vocabulary -> the app's displayState.
#:
#: Four of this module's tables are keyed on that vocabulary and none of them
#: defines it; board._derive_status does. When `approved` was minted there it
#: was added to api.ANDON and api.DEPARTMENT and to nothing else — so every
#: table here still called a fully reviewed task "not started, nobody has it".
#: The vocabulary and the full list of things that read it live in
#: knowledge/terms/task-status.md. Add a status, walk that list.
#:
#: Every value here must be a key of the app's sprite table
#: (idle / working / verifying / blocked / stopping / failed). It indexes that
#: table directly, so a value outside the set is not a cosmetic mismatch — it
#: is `undefined.lamp` and a blank office.
DISPLAY = {
    "draft": "idle",
    "queued": "idle",
    "landed": "idle",
    "working": "working",
    "defect": "working",
    "review": "verifying",
    # Nobody is at a keyboard on an approved task: QA has finished, the tech
    # lead has read the diff, and the only move left is a merge. Same answer as
    # `landed` and `merged`, because this sprite says whether work is HAPPENING,
    # not whether the card is done. `verifying` would light QA's desk as though
    # the review were still running, which is the confusion the tech lead was
    # added to end.
    #
    # Spelled out even though `_cards` already defaults to "idle": the default
    # is a guess that happened to be right, and the next status added will not
    # be so lucky. A decision in the table is checkable; a decision in a
    # `.get()` fallback is invisible.
    "approved": "idle",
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
    "landed": "review",
    # The app has no word between `review` and `completed`, so `approved` lands
    # on the same one `landed` does: past the work, not yet off your plate.
    #
    # NOT `completed`. That word is load-bearing in three places — `_attention`
    # skips completed cards, `_card_acceptance` calls their requirements
    # `passing`, and the app greys them out — so an approved task would have
    # dropped off the attention list and claimed its acceptance tests passed
    # while nothing had been merged anywhere.
    #
    # Missing from here, `_cards`' `.get(..., "draft")` called a fully reviewed
    # task a draft: no branch (`_cards` nulls it for drafts), `pending`
    # acceptance, and "not started" on the chip. That is the whole of the
    # "nobody has it" bug.
    "approved": "review",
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
#: Keyed on the FACTORY's status, not the app's. The app has no word for
#: `defect`, so it renders one as `working` — and a task on its second
#: argument with QA then looks identical to one nobody has reviewed. The
#: distinction matters because three cycles is when it escalates to you, so
#: the explanation is written from the status that still knows the difference.
NEXT_ACTION = {
    "draft": ("start", "Start", "Nothing has begun. This queues it for the worker."),
    "queued": (None, None, "Queued. The orchestrator picks it up; nothing for you until it does."),
    "working": (None, None, "The worker has it. Nothing for you until it stops or asks."),
    # Four verdicts derive `defect` and they do NOT share a desk: [DEFECT] is
    # QA sending it to the worker, [REWORK] is the tech lead sending it to the
    # worker, [WEAK-TEST] is the tech lead sending it to the QA worker, and
    # [SPLIT-WRONG] sends the split itself back. This sentence used to read
    # "QA sent it back. Back with the worker.", which is a false statement of
    # fact on three of the four — it names the wrong desk on both ends of a
    # [WEAK-TEST]. Sharing a colour with `defect` is defensible; sharing a
    # sentence that points at the wrong person is not, so the sentence now says
    # only what is true of all four. Which desk it actually is cannot be said
    # from here: see _next_step.
    "defect": (None, None, "Sent back with findings. An agent has it, not you."),
    "review": (None, None, "With QA. It comes back to you as [READY] or [DEFECT]."),
    "landed": (None, None,
               "Merged into its story branch. Waiting on you to take the story to main."),
    # No button, and that is not an oversight: the app wires exactly two verbs,
    # `start` and `answer`, and DISABLES the button for anything else
    # (install-office-app.py: `if (c.nextAction !== "answer") go.disabled`). A
    # "merge" action here would render a dead control on the one card whose
    # whole point is that it is ready to move.
    #
    # Who merges depends on factory.conf: MERGE_BY=techlead lets the dispatcher
    # land it on the story branch, otherwise you do. The sentence names both
    # rather than picking one, because this module cannot see that setting and
    # guessing it is how a board starts lying.
    "approved": (None, None,
                 ("QA passed it and the tech lead approved the code. Next it lands on its "
                  "story branch — the dispatcher if factory.conf delegates merges, else you.")),
    "blocked": ("answer", "Answer", "Stopped and waiting on you."),
    "merged": (None, None, "Merged."),
}

#: assignee id -> how the app names the desk.
#:
#: Every desk in api.CREW needs a row here, not just the three that were built
#: first. `board.assign()` validates nothing — it appends `[ASSIGN] <whatever>`
#: to the journal and writes it to the index — and techlead.sh already journals
#: `[ASSIGN] techlead`. A desk missing from this table makes `_owner` return
#: None, which the app renders as `assignee: null`: the card shows nobody
#: holding it while the journal beside it names the tech lead on the line above.
#: Exactly the bug `_desk`'s docstring describes, one desk further along.
#:
#: Labels are api._DESK_LABEL's, letter for letter. The two cannot be imported
#: from one another — api imports floor — so this is the same deliberate
#: duplication CAPABILITIES carries, and the same obligation: change one, change
#: both, or the hop list and the card call the same desk two names.
ASSIGNEE: dict[str, dict[str, Any]] = {
    "work": {"kind": "agent", "label": "Tech worker", "role": "work"},
    "qa-exec": {"kind": "agent", "label": "QA worker", "role": "qa-exec"},
    "techlead": {"kind": "agent", "label": "Tech lead", "role": "techlead"},
    "spec": {"kind": "agent", "label": "Product", "role": "spec"},
    "qa-design": {"kind": "agent", "label": "QA lead", "role": "qa-design"},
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


def _story_id(slug: str) -> int:
    """A stable number for a story, from its slug.

    The app keys every card on a numeric id and every subtask on its parent's,
    so this number IS the link between them. It used `hash()` — which Python
    randomises per process — so every restart of the server renamed every
    story and repointed every child. RAG-922 became RAG-644 between two
    restarts of this one.

    crc32 is deterministic across processes and machines. The range stays
    100-999 so a story id can never collide with a four-digit task number.
    """
    return zlib.crc32(slug.encode()) % 900 + 100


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


def _next_step(status: str, cycles: int, cap: int) -> dict[str, Any]:
    """The one legal move, and why — with the escalation clock made visible.

    A task sent back by QA is still `working` to the app. Saying which cycle
    it is on is the only place the count of arguments-so-far appears at all,
    and it is the number that decides when this lands on a human.

    It cannot name the desk the task went back to, and does not try. Four
    verdicts derive `defect` and they point at three different desks, but the
    only inputs here are the status and the cycle count: the task rows come out
    of the SQLite index, whose `tasks` table has no verdict column —
    `board._review_state` reads the verdict, derives the status from it and
    drops it. So "QA sent it back", which this said on every one of them, was
    wrong on three. See the module docstring's rule: where the factory does not
    know something, say less.
    """
    action, label, why = NEXT_ACTION.get(status, (None, None, ""))
    if status == "defect" and cycles:
        # `cycles` is QA's clock specifically — board._review_state counts
        # `[DEFECT` lines and nothing else, while techlead.sh counts its own
        # sends-back separately and greps for REWORK/WEAK-TEST/SPLIT-WRONG. A
        # task with one QA defect and one [REWORK] reads "cycle 1 of 3" here,
        # which is true of the number shown and would be a lie if this
        # sentence claimed it covered every send-back. Hence "QA defect
        # cycle": the count is named for the thing that is actually counted.
        why = f"Sent back — QA defect cycle {cycles} of {cap}. At {cap} it comes to you."
    return {"nextAction": action, "nextLabel": label, "nextWhy": why}


def _owner(status: str, desk: str) -> dict[str, Any] | None:
    """Who a task is waiting on — derived from the next move, not stored.

    The task file carries an `assignee:` naming the desk that does the work,
    and that is the wrong answer whenever the next move is yours. A merged
    task read "Tech worker · working" while the only thing left to do was
    your merge, and a task nobody has started reads the same way while the
    only button on it is your Start.

    So: if the one legal action belongs to a human, the task is the human's.
    NEXT_ACTION is already the list of human actions — nothing else has a
    button — so this asks it rather than keeping a second list in step.
    """
    action, _, _ = NEXT_ACTION.get(status, (None, None, ""))
    # `approved` joins landed and merged: the three statuses with no button
    # whose next move is still a person's. An approved task has nobody working
    # on it — QA is done, the tech lead is done — so leaving it on the worker's
    # desk reproduces the exact complaint in this docstring: "Tech worker ·
    # idle" on a card whose only remaining move is a merge, and merging is the
    # human's by constitution (invariant 2). Where factory.conf sets
    # MERGE_BY=techlead the dispatcher lands it instead, and this will have said
    # "You" for the minutes in between — an over-report of one card, against an
    # under-report that hid every approved card from the attention list.
    if action or status in ("landed", "merged", "approved"):
        return ASSIGNEE["human"]
    return ASSIGNEE.get(desk)


def _card_acceptance(card: dict[str, Any], reqs_tested: dict[str, bool]) -> list[dict[str, Any]]:
    """One line per claimed REQ-ID: does its acceptance test pass?

    `pending` rather than `failing` while a card is still draft or submitted —
    a test that has not been run yet has not failed.

    The statuses here are the APP's, not the factory's, which is why `approved`
    does not appear in the tuple and must not be added to it: ISSUE_STATUS maps
    approved -> `review`, so an approved card is already on the started side of
    this line, which is the right answer — the oracle has run on it, repeatedly.
    While approved was missing from ISSUE_STATUS it fell to `draft` and every
    requirement on a fully reviewed card read `pending`, i.e. "not run yet".

    It therefore reads `failing` until the card merges, the same as `review`.
    That is this module's existing coarseness, not a new claim: `_requirements`
    defines passing as "the test exists and every claiming card has merged",
    and nothing short of a merge is allowed to assert a requirement is met.
    Naming the right desk is this card's job; redefining passing is not.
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


def _task_progress(project: dict[str, Any], task: dict[str, Any]) -> dict[str, Any] | None:
    """Round progress for one task, or None when there is nothing honest to say.

    `path` is absent whenever a project dict is built from something other than
    a real checkout, so it is asked for rather than assumed — a KeyError here
    would take down the whole board to decorate one card.
    """
    if str(task.get("status")) not in IN_FLIGHT:
        return None
    where = project.get("path")
    if not where:
        return None
    repo = Path(where)
    return _progress(repo, str(task.get("id")), _max_iter(repo))


def _card_project(item: dict[str, Any], project: dict[str, Any],
                  keys: dict[str, str]) -> tuple[str, str]:
    """Which project this story or task came from, as (id, key).

    Read off the item when it says so, and only then falling back to the
    project being viewed. Taking the key from the viewed project
    unconditionally is what made every card on a five-project factory claim
    the same three letters, which is worse than no label: a wrong owner reads
    as a fact.

    An id nobody recognises is reported as itself rather than given the
    viewed project's key — an unknown project is a thing to notice, not a
    thing to paper over.
    """
    mine = str(project.get("id") or "")
    pid = str(item.get("project") or mine)
    if pid == mine:
        return pid, str(project.get("key") or "")
    return pid, keys.get(pid) or pid


def _cards(state: dict[str, Any], project: dict[str, Any],
           projects: list[dict[str, Any]] | None = None) -> list[dict[str, Any]]:
    """Stories and tasks as the app's flat issue list.

    ``projects`` is the full discovered list, used only to turn a task's
    project id into that project's issue key.
    """
    keys = {str(p["id"]): str(p.get("key") or "") for p in (projects or []) if p.get("id")}
    out: list[dict[str, Any]] = []
    for story in state.get("stories", []):
        sid = _story_id(story["slug"])
        spid, skey = _card_project(story, project, keys)
        out.append({
            "id": sid, "key": f"{skey}-{sid}", "projectId": spid,
            # The project, as its own field. `key` embeds it, but a prefix is
            # a string to parse, not a value to read — the office renders this
            # one as a chip and nothing has to split an id to draw it.
            "projectKey": skey,
            "type": "story", "parent": None, "title": story.get("title") or story["slug"],
            "slug": story["slug"],
            "description": story.get("description", ""), "status": "working",
            "department": "product", "tier": 0,
            "reqIds": [r["id"] for r in story.get("requirements", [])],
            "dependsOn": [],
            "assignee": ASSIGNEE["human"],
            "acceptance": [], "claimedBy": None, "branch": None, "pr": None,
            "lastSignal": None, "ageMinutes": 0, "iterations": 0,
            "url": f"#{skey}-{sid}",
        })
        for t in story.get("tasks", []):
            n = _num(t.get("id"))
            status = ISSUE_STATUS.get(str(t.get("status")), "draft")
            tpid, tkey = _card_project(t, project, keys)
            out.append({
                "id": n, "key": f"{tkey}-{n}", "projectId": tpid,
                "projectKey": tkey,
                "type": "subtask", "parent": sid, "title": t.get("title", ""),
                "slug": t.get("slug", ""),
                "description": "", "status": status,
                "department": DEPARTMENTS.get(
                    str(t.get("department")),
                    {"work": "tech", "qa-exec": "qa"}.get(_desk(t), "tech")),
                "tier": t.get("tier") or 1, "reqIds": t.get("claims") or [],
                "dependsOn": t.get("depends_on") or [],
                "assignee": _owner(str(t.get("status")), _desk(t)),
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
                "url": f"#{tkey}-{n}",
                # Coarse by nature: the loop writes at round boundaries, so
                # this says which round rather than pretending to a live feed.
                "progress": _task_progress(project, t),
                # The single legal move from here, decided on the server.
                **_next_step(str(t.get("status")), int(t.get("review_cycles") or 0),
                             int(state.get("max_review_cycles") or 3)),
            })
    return out


def _attention(state: dict[str, Any], cards: list[dict[str, Any]],
               project: dict[str, Any],
               projects: list[dict[str, Any]] | None = None) -> list[dict[str, Any]]:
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
    keys = {str(p["id"]): str(p.get("key") or "") for p in (projects or []) if p.get("id")}
    out = []
    for task in cards:
        if task["type"] == "story" or task["status"] == "completed":
            continue
        who = task.get("assignee") or {}
        if who.get("kind") != "human":
            continue
        out.append({
            "card": task["id"], "key": task["key"],
            "projectKey": task.get("projectKey"),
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
            # A desk is the whole factory's (api.crew_everywhere), so a stalled
            # one can be stalled on somebody else's project. Keyed off the
            # viewed project this said RAG-2 was SLU-2 — a link to a task that
            # exists, in the wrong factory.
            _, akey = _card_project(t, project, keys)
            out.append({
                "card": n, "key": f"{akey}-{n}",
                "projectKey": akey,
                "reason": "input-required" if c["state"] == "waiting" else "failed",
                "severity": "P1",
                "tag": "CLARIFY" if c["state"] == "waiting" else None,
                "excerpt": t.get("title", ""),
                "waitingMinutes": 0,     # the factory does not clock this yet
                "url": f"#{akey}-{n}",
            })

    # One entry per task. The two loops above ask different questions — is it
    # on a human's desk, and is a desk stalled — and a task that stopped with a
    # question answers both, so RAG-2 was listed twice. A list that repeats
    # itself is one people stop counting.
    #
    # P1 wins: "the factory has stopped" outranks "this is yours", and it is the
    # entry that says WHY.
    best: dict[Any, dict[str, Any]] = {}
    by_card = {c["id"]: c for c in cards}
    for item in out:
        # `failed` is the desk's word for a stalled session, and it is wrong for
        # a task that stopped on purpose to ask something. The task's own status
        # knows the difference; the desk does not.
        card = by_card.get(item["card"])
        if item["reason"] == "failed" and card and card.get("status") == "stopped":
            item = {**item, "reason": "input-required", "tag": "CLARIFY"}
        keep = best.get(item["card"])
        if keep is None or (keep["severity"], keep["reason"]) > (item["severity"], item["reason"]):
            best[item["card"]] = item
    return list(best.values())


#: Which script means which desk. A session belongs to whoever is RUNNING it,
#: not to whoever the task is assigned to — while QA reviews, the task is
#: still assigned to the worker, and lighting the worker's desk would be the
#: office naming the wrong person.
RUNNER_ROLE = {
    "ralph.sh": "work",
    "qa.sh": "qa-exec",
    "product.sh": "spec",
    "qa-lead.sh": "qa-design",
}


def _worktrees(repo: Path) -> list[Path]:
    """Every checkout sharing this repo's history.

    The loop does not run in the repo — it runs in a worktree under the
    worker's own home, because neither user can `git checkout` in the shared
    tree. So the logs are there, not here.

    Read from the ref store rather than by running `git worktree list`:
    `<git-dir>/worktrees/<name>/gitdir` holds the path of that checkout's
    `.git`, and its parent is the checkout. No subprocess, same answer.
    """
    out = [repo]
    git_dir = _git_common_dir(repo)
    if git_dir is None:
        return out
    base = git_dir / "worktrees"
    if not base.is_dir():
        return out
    for entry in sorted(base.iterdir()):
        pointer = entry / "gitdir"
        try:
            path = Path(pointer.read_text(encoding="utf-8").strip()).parent
            # The worktree lives in the worker's home, which the server may
            # not be allowed to read. That is a reason to see no session, not
            # a reason to fail the whole board — a page that dies on a
            # permission error is worse than one that says nothing is running.
            if path.is_dir():
                out.append(path)
        except OSError:
            continue
    return out


def _running_sessions() -> list[tuple[str, str]]:
    """``(role, task-id)`` for every loop actually executing right now.

    Read from /proc rather than inferred from a log's mtime. The first
    version called a session live if its log had been touched in the last two
    minutes — but the loop writes at round boundaries, not continuously, so a
    review three hundred seconds into real work looked stopped. A process
    either exists or it does not; there is nothing to tune.
    """
    out: list[tuple[str, str]] = []
    proc = Path("/proc")
    if not proc.is_dir():
        return out
    for entry in proc.iterdir():
        if not entry.name.isdigit():
            continue
        try:
            argv = (entry / "cmdline").read_bytes().split(b"\0")
        except OSError:
            continue
        parts = [a.decode("utf-8", "replace") for a in argv if a]
        if not parts:
            continue
        # The task id is the argument AFTER the script, not any four-digit
        # token on the line: `timeout 1800 ./qa.sh 0001` also contains 1800.
        for i, part in enumerate(parts):
            name = next((n for n in RUNNER_ROLE if part.endswith(n)), None)
            if name is None:
                continue
            task = next(
                (a for a in parts[i + 1:] if a.strip("CARD-").isdigit()), None
            )
            if task:
                out.append((RUNNER_ROLE[name], task.replace("CARD-", "").zfill(4)))
            break
    # sudo, the wrapping shell and the script itself all carry the same
    # command line, so one session matches three times.
    return sorted(set(out))


def _session_log(repo: Path, task_id: str) -> Path | None:
    """The live log for a task, wherever the loop happens to be running.

    Both halves of this were wrong and neither could ever have matched: it
    looked for `CARD-<id>.console` when ralph.sh writes `<id>.log`, and it
    looked in the repo when the loop runs in a worktree. `agents` was
    therefore always empty, which read as "nothing is running" and was
    reported as such — including by me, as a truthful empty. It was not.
    """
    num = str(task_id)
    names = (f"{num}.log", f"qa-{num}.log", f"CARD-{num}.console", f"CARD-{num}.log")
    newest: Path | None = None
    for tree in _worktrees(repo):
        for name in names:
            candidate = tree / ".ralph" / name
            try:
                if not candidate.is_file():
                    continue
                if newest is None or candidate.stat().st_mtime > newest.stat().st_mtime:
                    newest = candidate
            except OSError:
                continue
    return newest


_ROUND = re.compile(r"round (\d+)(?:\s*/\s*(\d+))?")
_GATE = re.compile(r"\u2500\u2500\s*(\d+[a-z]?)\s+(.+?)\s*\u2500\u2500")
_PEAK = re.compile(r"peak context (\d+) tokens \(soft cap (\d+)\)")
_FAILING = re.compile(r"^FAIL: (.+)$", re.MULTILINE)
#: The first gate's banner. Every round starts here, so it delimits passes.
_GATE1 = re.compile(r"\u2500\u2500\s*1\s+build\s*\u2500\u2500")


def _max_iter(repo: Path) -> int | None:
    """``MAX_ITER`` from factory.conf — the loop's round cap.

    Read rather than carried, for the reason board.py reads MAX_REVIEW_CYCLES
    the same way: the cap is product-owned, and a second copy here would draw
    "round 3 of 5" while the loop was working to a different number.
    """
    conf = repo / "factory.conf"
    if not conf.is_file():
        return None
    for raw in conf.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if line.startswith("MAX_ITER="):
            value = line.split("=", 1)[1].split("#", 1)[0].strip().strip("\"'")
            if value.isdigit():
                return int(value)
    return None


#: Statuses where a round log describes what is happening rather than what
#: happened. The log is append-only and outlives the work, so a merged task
#: went on reporting the gate it failed on three rounds before it went green.
#:
#: `approved` is deliberately absent, which is a decision and not the oversight
#: that put it out of the other four tables. The loop has stopped by the time a
#: tech lead approves anything, so "round 4 of 5, gate 5 acceptance tests"
#: beside an approved card describes work that finished before the review
#: started — the same stale read `merged` and `landed` are kept out for.
IN_FLIGHT = frozenset({"queued", "working", "defect", "review"})


def _progress(repo: Path, task_id: str, max_rounds: int | None = None) -> dict[str, Any] | None:
    """How far into the loop a task has got, from the round log.

    The loop writes at round boundaries, not continuously — a nine-minute
    round produces nothing for eight of those minutes and then everything at
    once. So this is honestly coarse, and says which round rather than
    pretending to a live feed. It is still the difference between "the worker
    has it" and "round 2 of 5, acceptance tests red".

    Derived, never stored: the log is the loop's own output, so this cannot
    disagree with what actually ran.
    """
    log = _session_log(repo, task_id)
    if log is None:
        return None
    try:
        text = log.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    if not text.strip():
        return None

    rounds = _ROUND.findall(text)
    peaks = _PEAK.findall(text)
    gates = _GATE.findall(text)
    fails = _FAILING.findall(text)

    # Only failures from the CURRENT pass count. checks.sh restarts at gate 1
    # every round, so splitting on the last gate-1 banner gives exactly the
    # most recent run of the oracle. Using the last FAIL anywhere in the file
    # would have shown a card as failing on a gate it had since fixed — the
    # log is append-only, so yesterday's red never goes away on its own.
    last_pass = _GATE1.split(text)[-1]
    current_fail = _FAILING.findall(last_pass)

    cap = next((int(m) for _, m in reversed(rounds) if m), None)
    out: dict[str, Any] = {
        "round": int(rounds[-1][0]) if rounds else None,
        "maxRounds": cap or max_rounds,
        "gate": gates[-1][1].strip() if gates else None,
        "failing": current_fail[-1].strip() if current_fail else None,
        "lastFailure": fails[-1].strip() if fails else None,
        "peakTokens": int(peaks[-1][0]) if peaks else None,
        "softCap": int(peaks[-1][1]) if peaks else None,
        "at": int(log.stat().st_mtime),
    }
    return out if any(v is not None for k, v in out.items() if k != "at") else None


def _agents(repo: Path, state: dict[str, Any]) -> list[dict[str, Any]]:
    """Sessions actually executing, one entry each.

    Built from the running processes rather than from the board. A task
    assigned to the worker is being reviewed by QA for part of its life, and
    lighting the worker's desk through that would name the wrong person — the
    office should show who is at the keyboard, not who owns the ticket.
    """
    tasks = {
        str(t.get("id")): (t, c)
        for c in state.get("crew", [])
        for t in c.get("tasks", [])
    }
    out = []
    for role, task_id in _running_sessions():
        entry = tasks.get(task_id)
        task = entry[0] if entry else {}
        desk = next(
            (c for c in state.get("crew", []) if c.get("id") == role),
            entry[1] if entry else {},
        )
        log = _session_log(repo, task_id)
        text = ""
        if log is not None:
            try:
                text = log.read_text(encoding="utf-8", errors="replace")
            except OSError:
                text = ""
        rounds = re.findall(r"round (\d+)/", text)
        peaks = re.findall(r"peak context (\d+)", text)
        started = (
            datetime.fromtimestamp(log.stat().st_mtime, tz=timezone.utc)
            if log is not None
            else datetime.now(timezone.utc)
        )
        out.append({
            "window": f"{role}-{task_id}",
            "role": role,
            "model": desk.get("model", ""),
            "department": desk.get("department", "tech"),
            "host": "local",
            "card": _num(task_id),
            "displayState": "verifying" if role == "qa-exec" else "working",
            "iteration": int(rounds[-1]) if rounds else 1,
            "tokens": int(peaks[-1]) if peaks else 0,
            "tokenCap": 400000,
            "startedAt": started.isoformat(timespec="seconds"),
            "activity": task.get("title", "") or f"task {task_id}",
            "lastLine": (text.strip().splitlines() or [""])[-1][:200],
        })
    return out


def _viewed_first(
    projects: list[dict[str, Any]] | None, project: dict[str, Any]
) -> list[dict[str, Any]]:
    """Order the list so the project being served leads it.

    The app selects `projects[0].id` and filters cards by it; it never reads
    `state.project`. A list led by the factory therefore showed the factory
    whatever ?project= said.
    """
    if not projects:
        return [project]
    lead = [p for p in projects if p["id"] == project["id"]]
    rest = [p for p in projects if p["id"] != project["id"]]
    return (lead or [project]) + rest


def _crew_everywhere(projects: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Every desk in the factory, merged. See api.crew_everywhere.

    Imported inside the function on purpose: ``factory.api`` imports this
    module, so naming it at module scope would close an import cycle.

    Only projects with a `path` are offered: desks are read off disk, and a
    project described without one (a stub, a test's stand-in) has none to
    merge. `crew_everywhere` already survives an unreadable path, but a
    missing key is a KeyError and would empty the whole office.
    """
    from factory.api import crew_everywhere

    return crew_everywhere([p for p in projects if p.get("path")])


def floor_state(repo: Path, state: dict[str, Any],
                project: dict[str, Any] | None = None,
                projects: list[dict[str, Any]] | None = None) -> dict[str, Any]:
    """The whole envelope, in the app's shape.

    ``project`` is the one being viewed and supplies the board; ``projects``
    is the full list, so the switcher can offer the others without a second
    request — and so the office can be the whole factory rather than one
    board, which is what `state["crew"]` is replaced with below.
    """
    project = project or PROJECT
    # THE OFFICE IS THE FACTORY. `state` is ONE project's, so every desk in
    # it carries one project's work and the department pressures read off it
    # describe only the board you happen to have open — switch project and
    # the same office reports a different mood for the same people. Done here
    # rather than in the caller (where it used to live, as
    # `floor["crew"] = crew_everywhere(found)`) so the guarantee belongs to
    # this function and not to each endpoint remembering it.
    if projects:
        state = {**state, "crew": _crew_everywhere(projects)}
    cards = _cards(state, project, projects)
    requirements = _requirements(repo, cards)

    tested = {r["id"]: r["testStatus"] != "missing" for r in requirements}
    for card in cards:
        card["acceptance"] = _card_acceptance(card, tested)

    attention = _attention(state, cards, project, projects)
    waiting = len(attention)
    agents = _agents(repo, state)
    claimed = {a["card"]: a["host"] for a in agents}
    for card in cards:
        card["claimedBy"] = claimed.get(card["id"])

    # Factory-wide, because `crew` is: each desk's `load` was recomputed by
    # crew_everywhere from its metrics merged across every project.
    #
    # MAX, NOT MEAN — at both levels, and for the same reason. A department's
    # pressure is the worst desk in it, and a desk's load is the worst of its
    # projects (queue sums; cycles and rounds take the worst). What you look
    # at an office to learn is whether anyone is drowning, and a mean cannot
    # answer that: one desk on fire behind four calm ones averages to "fine",
    # and the louder the factory the better it hides. A mean would also make
    # this word mean two things at once, since `_desk_state` already resolves
    # a desk's own several tasks by precedence and not by average. "How
    # loaded is the factory on average" is a capacity question for a report,
    # not for a glance.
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
