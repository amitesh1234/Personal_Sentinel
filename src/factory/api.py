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
import re
from datetime import datetime, timezone
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

from factory.board import (
    ALIASES,
    ASSIGN_PREFIX,
    DEFAULT_DB_PATH,
    MalformedFrontmatter,
    _live_review,
    board,
)
from factory.floor import floor_state
from factory.intake import add_requirements, create_story, create_task

#: scripts/install-office-app.py leaves this in the bundle for us to fill. The
#: app is a preview build with its own mock snapshot and no network call at
#: all; the installer patches in a seam, and this is the server half of it.
#: Without the substitution the first paint is mock data — plausible, wrong,
#: and indistinguishable from the real thing at a glance.
STATE_PLACEHOLDER = b"/*__FACTORY_STATE__*/null"
from factory.projects import TYPES, projects_root
from factory.projects import create as create_project
from factory.projects import describe as describe_project
from factory.projects import discover as discover_projects

__all__ = ["ANDON", "TASK_BUCKET", "serve", "state"]

#: Status -> andon lamp. Green is not "good", it is "nobody is waiting on you".
#: Red is reserved for a card that has stopped and needs a human; amber for one
#: that is moving but under review. A lamp that goes red for anything less
#: stops being read.
ANDON: dict[str, str] = {
    "draft": "off",
    "queued": "off",
    "working": "green",
    "defect": "amber",
    "review": "amber",
    # Reviewed, sound, and not yet merged. Amber because the work is moving and
    # nothing is wrong with it; red is reserved for a card that has stopped
    # because something IS wrong, and a clean review is not that.
    "approved": "amber",
    "blocked": "red",
    "merged": "off",
}

#: Which department a card sits in at each status, for colour and grouping.
#:
#: Only the three the app knows. This said "delivery" for three statuses, which
#: is a Unix user and not a department at all — floor.py quietly translated it
#: and /api/board served the untranslated word, so the same card was in two
#: departments depending on which endpoint you asked.
DEPARTMENT: dict[str, str] = {
    "draft": "product",
    "queued": "tech",
    "working": "tech",
    "defect": "tech",
    "review": "qa",
    # The tech lead's desk, which is in tech. Left to the fallback this showed
    # up under product, which is neither where the work is nor who last read it.
    "approved": "tech",
    "merged": "product",
}

#: Where a desk sits. Used when the status alone cannot say.
ROLE_DEPARTMENT: dict[str, str] = {"work": "tech", "qa-exec": "qa", "spec": "product"}

#: Status -> which of the four rollup buckets it counts in. The nine statuses
#: partition into exactly four, because the question a rollup answers is "where
#: is the work" and four answers is as many as anyone reads in a chat message:
#: finished, a machine has it, you have it, nobody has it.
#:
#: This is a table and not an `if` chain for the same reason ANDON and DEPARTMENT
#: are: `test_every_status_lands_in_exactly_one_bucket` reads the vocabulary out
#: of board._derive_status's own source and asserts it is covered here, so a
#: tenth status is a failing test rather than a silently miscounted task. That
#: test exists because `approved` was once added to the derivation and to two of
#: its five consumers, and the three it missed drew a fully reviewed task as
#: "nobody has it".
#:
#: The judgement calls, each of which is a real decision and not an obvious one:
#:
#: `landed` is NOT done. It means merged into the story branch and not onto the
#: trunk, so the code is not in the product — a rollup that called it done would
#: answer "how many tasks are done" with a number including work no user can
#: reach, and the first time a story branch was abandoned the number would have
#: to go DOWN. It is `waiting` instead, which is also the truthful thing: the
#: only remaining move is a human taking the story to the trunk.
#:
#: `approved` and `blocked` are both `waiting`, deliberately merged. They wait
#: for different reasons — `blocked` wants a decision, `approved` wants a merge —
#: but the rollup's job is the count of things on your desk, and the reason is
#: already one field away in `stories[].tasks[].status` for any caller that wants
#: to split them. Two keys would mean a formatter that renders one and forgets
#: the other, which is an answer of "nothing is waiting on you" while something
#: is; one key cannot be half-rendered.
#:
#: `approved` counts as waiting even though factory.conf's MERGE_BY=techlead
#: hands that merge to the dispatcher. Reading MERGE_BY here is not enough to be
#: right: dispatch.sh REFUSES to delegate while TRUNK=main (merge-story.sh lands
#: the trunk with a local update-ref the remote's pre-receive hook never sees),
#: so an honest answer would have to replicate that refusal too — a second copy
#: of the dispatcher's gate, in Python, which will disagree with it the first
#: time either is edited alone. floor._owner already made this exact trade and
#: named the cost: an over-report of a card for the minutes before the
#: dispatcher lands it, against an under-report that hides every approved card.
#: Both files now say the same thing, which is worth more than either being
#: marginally more precise.
#:
#: `defect` is in flight, not waiting. All four verdicts that derive it send the
#: task back to an *agent* — [REWORK] to the worker, [WEAK-TEST] to the QA
#: worker, [SPLIT-WRONG] to the split — so nothing is on your desk. It is only
#: `blocked` when the cycle cap turns it into an escalation, and _derive_status
#: ranks the cap above the verdicts for precisely that reason.
#:
#: `queued` is pending, not in flight. A human pressed Start and no agent has
#: picked it up: no branch, no commits, nothing has happened to the code. Owner's
#: question is "how many tasks are done vs pending", and a task whose only
#: evidence is a note in the journal is pending by any reading.
TASK_BUCKET: dict[str, str] = {
    "draft": "pending",
    "queued": "pending",
    "working": "in_flight",
    "defect": "in_flight",
    "review": "in_flight",
    "approved": "waiting",
    "blocked": "waiting",
    "landed": "waiting",
    "merged": "done",
}


def _story_progress(tasks: list[dict[str, Any]]) -> dict[str, int]:
    """One story's task tally: the four buckets, the total, and a percentage.

    The four buckets sum to ``tasks`` by construction — every status is in
    TASK_BUCKET and each status is in one bucket — which is what lets a caller
    render "3 of 7 done, 2 with an agent, 1 with you, 1 not started" and have the
    numbers add up on screen. A rollup whose parts do not sum to its total is
    read as a bug in the factory, not in the rollup.

    An unknown status counts as `pending` rather than raising. A KeyError here
    would come out of state(), which has no per-story recovery, so one status
    nobody has taught this table would blank the board for every project — the
    same failure board._review_state takes errors="replace" to avoid. Pending is
    the fallback that cannot invent an alarm: it under-reports progress, which
    looks like work not yet done, rather than summoning you to a task that needs
    nothing. The loud part is the test, not the runtime.
    """
    counts = dict.fromkeys(("done", "in_flight", "waiting", "pending"), 0)
    for task in tasks:
        bucket = TASK_BUCKET.get(str(task.get("status") or "draft"), "pending")
        counts[bucket] += 1
    total = len(tasks)
    return {
        "tasks": total,
        **counts,
        # Floor, not round: 99% must mean "not finished". A story with 199 of 200
        # tasks merged rounding to 100% is the one number on the screen that
        # would be a lie, and it is the number someone acts on.
        #
        # `or 0` on an empty story rather than a guard above, because a story
        # with no tasks is NORMAL — product writes requirements/<slug>.md before
        # the split exists, so every story is briefly task-less — and the
        # division would raise on the most ordinary state in the factory.
        "percent": (counts["done"] * 100 // total) if total else 0,
    }


def _story_is_ready(tasks: list[dict[str, Any]]) -> bool:
    """Is this story's branch complete and waiting on a human to take it to trunk?

    Every task merged or landed, and at least one landed. The `landed` floor is
    what stops this from being a second, worse spelling of `stories_done`: a story
    whose tasks are all `merged` is already on the trunk and there is nothing left
    to merge, so offering it as ready would put a story on the owner's list every
    time one finished.
    """
    statuses = [str(t.get("status") or "draft") for t in tasks]
    return bool(statuses) and all(s in ("merged", "landed") for s in statuses) and (
        "landed" in statuses
    )


def _project_progress(stories: list[dict[str, Any]]) -> dict[str, int]:
    """The per-project rollup, summed over the stories' own tallies.

    Summed over `stories`, which deliberately excludes `orphan_tasks` — tasks
    whose `story:` names no file in requirements/. Same choice `counts` already
    makes, and it has to be: the invariant a caller can rely on is that the
    project totals equal the sum of the story totals, and an orphan belongs to no
    story. The cost is real and worth stating — a repo with orphans under-reports
    its task count here — but `orphan_tasks` is a non-empty list in the same
    payload, which is where a repo problem should be read, not folded into a
    percentage that then disagrees with the stories above it.

    The three story counters are mutually exclusive and NOT exhaustive. A story
    whose every task has landed is none of done, pending or active: it is a story
    waiting on you, and `stories_ready` is the one that says so.
    """
    tally = [s.get("progress") or _story_progress(s.get("tasks") or []) for s in stories]
    tasks = sum(t["tasks"] for t in tally)
    tasks_done = sum(t["done"] for t in tally)
    return {
        "stories": len(stories),
        # "and at least one task" is the whole subtlety. `done == tasks` is
        # vacuously true of a story nobody has split yet, so without the
        # `t["tasks"]` guard a freshly specced project — six stories, no tasks —
        # reports itself 100% complete, every story done. That is the single most
        # wrong sentence this function could produce.
        "stories_done": sum(1 for t in tally if t["tasks"] and t["done"] == t["tasks"]),
        # A task-less story IS pending, and counted here. It is the most pending
        # thing in the project: the ask is written and nothing has been split out
        # of it. Excluding it would make a project that has only just been
        # specced read 0 done, 0 pending, 0 active — indistinguishable from an
        # empty one, which is the state the owner most needs to tell apart.
        # "No task started" is the same definition the story buckets use, so the
        # two cannot drift: every task in `pending`.
        "stories_pending": sum(1 for t in tally if t["pending"] == t["tasks"]),
        "stories_active": sum(1 for t in tally if t["in_flight"]),
        # Beyond the published contract, and here because the three counters
        # above cannot express it: every task is merged or landed, with at least
        # one landed, so the story branch is complete and the only remaining move
        # is yours. This is the state the owner asked to be able to see, and it
        # is invisible in `stories_done` by design — nothing has reached the
        # trunk.
        #
        # Read off the statuses rather than the tally, because `waiting` is the
        # coarse bucket: `done + waiting == tasks` is also true of a story with
        # one task blocked on a [SCOPE] and the rest merged, which is the
        # opposite of ready to merge — it is ready for nothing until someone
        # answers the question.
        "stories_ready": sum(1 for s in stories if _story_is_ready(s.get("tasks") or [])),
        "tasks": tasks,
        "tasks_done": tasks_done,
        # Exactly the story-level `waiting`, summed: blocked, approved and
        # landed. Named differently because at project level it is the one number
        # that asks for something — "7 tasks waiting on you" — and `waiting`
        # alone reads as the factory waiting, which is the opposite party.
        "waiting_on_you": sum(t["waiting"] for t in tally),
        "percent": (tasks_done * 100 // tasks) if tasks else 0,
    }


def _department(status: str, assignee: str) -> str:
    """Which part of the floor a card is on.

    `blocked` and `landed` mean a human holds it, and the human is not a
    department — the app knows product, tech and qa and nothing else. Mapping
    them both to "product" put a task QA had just reviewed and sent up in
    product's column, which is not where the work is or who last touched it.

    So when the status cannot say, the last desk to hold the card does. That is
    the hand-off a person is actually following: QA raised the question, so the
    card stays QA's until someone moves it.
    """
    known = DEPARTMENT.get(status)
    if known:
        return known
    return ROLE_DEPARTMENT.get(assignee, "product")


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


def _conf_value(repo: Path, key: str) -> str:
    """Read one `KEY="value"` out of factory.conf, or "" if it is not set.

    Deliberately not a shell source: the board must never execute the config it
    is reporting on. A line this cannot parse reads as unset, which shows the
    desk as "default" — the same thing the loop would do with an empty var.
    """
    conf = repo / "factory.conf"
    if not conf.is_file():
        return ""
    for line in conf.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line.startswith(f"{key}="):
            continue
        val = line.split("=", 1)[1].split("#", 1)[0].strip()
        return val.strip('"').strip("'")
    return ""


#: How a model id prints on a desk plate. Falls back to the raw id, so a model
#: added tomorrow shows up as itself rather than vanishing.
MODEL_LABELS: dict[str, str] = {
    "claude-opus-5": "Opus 5",
    "claude-opus-4-8": "Opus 4.8",
    "claude-sonnet-5": "Sonnet 5",
    "claude-haiku-4-5-20251001": "Haiku 4.5",
    "claude-fable-5": "Fable 5",
}


def _desk_model(repo: Path, desk: dict[str, Any]) -> str:
    """What this desk will actually hand to `claude -p`."""
    var = desk.get("model_var")
    if var is None:
        return "Human"
    raw = _conf_value(repo, str(var))
    if not raw:
        return "account default"
    return MODEL_LABELS.get(raw, raw)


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
            # Normalise the desk here, once, at the boundary. The task file
            # stores the Unix user that owns it; everything downstream — the
            # crew, the office, the board's assign dropdown — speaks role ids,
            # and a dropdown comparing "delivery" against "work" never shows
            # anything as selected.
            task["assignee"] = ALIASES.get(str(task.get("assignee")), task.get("assignee"))
            status = str(task.get("status") or "draft")
            task["andon"] = ANDON.get(status, "off")
            task["department"] = _department(status, str(task.get("assignee") or ""))
            task["pressure"] = _pressure(task, max_cycles)
            counts[status] = counts.get(status, 0) + 1

    # Attached to the story rather than served as a parallel list keyed by slug.
    # A second structure the caller has to join is a second structure that can be
    # out of date with the first, and the one consumer that forgets the join
    # renders a story's tasks beside another story's totals.
    #
    # Note the name collides with floor.py's TASK-level `progress`, which is
    # round-of-N for a loop that is running right now. Different level, different
    # question: that one is "how far through this attempt", this one is "how much
    # of this story is done". Neither is a candidate to be the other.
    stories = raw.get("stories", [])
    for story in stories:
        story["progress"] = _story_progress(story.get("tasks") or [])

    result = {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "max_review_cycles": max_cycles,
        "counts": counts,
        "stories": stories,
        "orphan_tasks": raw.get("orphan_tasks", []),
        "project_progress": _project_progress(stories),
        "rooms": ROOMS,
        "corridor": CORRIDOR,
    }
    result["crew"] = crew(result, repo)
    return result


#: Who sits where, and what they are for. The office is a view of the factory,
#: so a desk exists for a role whether or not anyone is at it today — an empty
#: desk is information.
#: The crew, in the supplied design's vocabulary — same ids, labels and
#: phases. `live` is the honest part: a role that has not been built yet
#: gets a desk and says when it arrives, rather than being hidden. A floor
#: that only shows what exists cannot tell you what is missing.
#: `model_var` names the factory.conf knob this desk actually runs on, rather
#: than a model name typed here. A label typed in two places drifts, and this
#: one did: these desks read "Sonnet" and "Codex" for months while every call
#: went to the account default. The board now reports what the loop will pass.
CREW: list[dict[str, Any]] = [
    {"id": "human",     "label": "You",         "role": "decides",
     "department": "exec",    "model_var": None,  "phase": 0, "live": True,
     "room": "ceo",     "gx": 1.7, "gy": 1.7},
    {"id": "spec",      "label": "Product",     "role": "writes requirements",
     "department": "product", "model_var": "LEAD_MODEL",   "phase": 2, "live": True,
     "room": "product", "gx": 9.0, "gy": 1.6},
    {"id": "techlead",  "label": "Tech lead",   "role": "splits into tasks",
     "department": "tech",    "model_var": "LEAD_MODEL",   "phase": 4, "live": True,
     "room": "tech",    "gx": 8.0, "gy": 6.4},
    {"id": "work",      "label": "Tech worker", "role": "implements",
     "department": "tech",    "model_var": "WORKER_MODEL", "phase": 1, "live": True,
     "room": "tech",    "gx": 10.2, "gy": 8.2},
    {"id": "qa-design", "label": "QA lead",     "role": "judges the requirements",
     "department": "qa",      "model_var": "LEAD_MODEL",   "phase": 2, "live": True,
     "room": "qa",      "gx": 1.4, "gy": 7.6},
    {"id": "qa-exec",   "label": "QA worker",   "role": "verifies",
     "department": "qa",      "model_var": "WORKER_MODEL",  "phase": 3, "live": True,
     "room": "qa",      "gx": 3.2, "gy": 9.4},
]

#: Rooms, each with a `door` — the tile a walker leaves and enters by.
#: Movement paths are STATIC: desk -> own door -> corridor -> target door ->
#: target desk. Precomputed rather than pathfound, because a route that can
#: be read off the floor plan is a route you can check by eye, and nothing
#: here moves often enough to justify a solver.
ROOMS: list[dict[str, Any]] = [
    {"id": "ceo",     "name": "CEO",     "x": 0, "y": 0, "w": 4, "h": 4,
     "floor": "#4a4038", "door": [3.5, 2.0]},
    {"id": "product", "name": "Product", "x": 7, "y": 0, "w": 5, "h": 4,
     "floor": "#3e3a4a", "door": [6.6, 2.0]},
    {"id": "tech",    "name": "Tech",    "x": 6, "y": 5, "w": 6, "h": 6,
     "floor": "#3a3f48", "door": [6.0, 5.6]},
    {"id": "qa",      "name": "QA",      "x": 0, "y": 6, "w": 5, "h": 5,
     "floor": "#42463a", "door": [4.6, 7.0]},
]

#: Where the corridor runs. Every between-room walk passes through here, so
#: a figure never cuts across a room it has no business in.
CORRIDOR: list[float] = [5.4, 4.6]

#: Thresholds. Read from factory.conf where it defines them, never hardcoded
#: in the view — a threshold in the browser is a second opinion about what the
#: factory is doing.
COMFORTABLE_QUEUE = 3   #: four on one desk is a queue you should have noticed
ARGUING_CYCLES = 2      #: one defect round is normal; two is an argument
STRUGGLING_ROUNDS = 3   #: over half of MAX_ITER with nothing merged

#: A card's loop leaves its last word here. These are the terminal reasons
#: ralph.sh and qa.sh notify with.
_STOPPED = ("failed", "stalled", "too-big", "timeout")


def _last_notify(repo: Path, task_id: str) -> str | None:
    """The loop's last word on this card, from its own console log.

    A proxy, and an honest one: the log is what the loop actually printed. The
    alternative — reading the worktree's STATUS.md — cannot be done from here,
    because worktrees live in the worker's home by design.
    """
    log = repo / ".ralph" / f"CARD-{task_id}.console"
    if not log.is_file():
        return None
    try:
        text = log.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    hits = re.findall(r"notify failed \((\w[\w-]*)\)|→ (\w[\w-]*):", text)
    reasons = [a or b for a, b in hits if (a or b)]
    return reasons[-1] if reasons else None


def _rounds(repo: Path, task_id: str) -> int:
    """How many rounds the worker has spent on this card."""
    log = repo / ".ralph" / f"CARD-{task_id}.console"
    if not log.is_file():
        return 0
    try:
        nums = re.findall(r"round (\d+)/", log.read_text(encoding="utf-8", errors="replace"))
    except OSError:
        return 0
    return max((int(n) for n in nums), default=0)


def _has_open_question(repo: Path, task_id: str) -> bool:
    """A [CLARIFY] was raised and no answer has been written for it yet.

    Answering writes answers/CARD-NNNN.md — the same file ralph.sh --resume
    reads — so its absence is exactly what 'still waiting on a person' means.
    """
    if (repo / "answers" / f"CARD-{task_id}.md").is_file():
        return False
    if _last_notify(repo, task_id) == "clarify":
        return True
    review = repo / "review" / f"{task_id}.md"
    if review.is_file():
        try:
            verdicts = [
                ln for ln in review.read_text(encoding="utf-8", errors="replace").splitlines()
                if ln.startswith(("[DEFECT", "[READY", "[SCOPE"))
            ]
        except OSError:
            return False
        # [SCOPE] is QA saying the REQUIREMENT is wrong. That terminates at a
        # human and at nobody else.
        return bool(verdicts) and verdicts[-1].startswith("[SCOPE")
    return False


def _desk_state(repo: Path, assigned: list[dict[str, Any]]) -> tuple[str, float, dict[str, int]]:
    """State, load, and the counted inputs behind them.

    STRICT PRECEDENCE, not a score. A desk with one broken task and four
    healthy ones is a desk with a broken task, and any average hides exactly
    that.

    The distinction that matters most is `waiting` vs `broken`. A worker that
    stopped to ask a question is doing the one thing this system exists to
    make it do. Rendering that as anger would teach you to dread the correct
    behaviour — so `broken` demands you and `waiting` invites you.
    """
    ids = [str(t.get("id")) for t in assigned]
    m = {
        "queue": len(assigned),
        "cycles": max((int(t.get("review_cycles") or 0) for t in assigned), default=0),
        "rounds": max((_rounds(repo, i) for i in ids), default=0),
        "questions": sum(1 for i in ids if _has_open_question(repo, i)),
        "errors": sum(
            1
            for i, t in zip(ids, assigned, strict=True)
            if t.get("status") == "blocked" or _last_notify(repo, i) in _STOPPED
        ),
    }

    if m["errors"]:
        return "broken", 1.0, m
    if m["questions"]:
        return "waiting", 0.75, m
    if (
        m["cycles"] >= ARGUING_CYCLES
        or m["rounds"] >= STRUGGLING_ROUNDS
        or m["queue"] > COMFORTABLE_QUEUE
    ):
        return "stressed", min(1.0, 0.5 + m["queue"] / 10), m
    if m["queue"]:
        return "working", min(0.5, m["queue"] / 10), m
    return "ready", 0.0, m


def _open_story_questions(repo: Path, slug: str) -> int:
    """How many of product's questions on this story nobody has answered.

    COUNTS rather than reading the last mark. Product raises everything it
    needs in one round, so several questions are open at once and one [ANSWER]
    settles exactly one of them — reading the last mark meant the first answer
    cleared the whole story.
    """
    journal = repo / "review" / f"product-{slug}.md"
    if not journal.is_file():
        return 0
    lines = [ln.strip() for ln in
             journal.read_text(encoding="utf-8", errors="replace").splitlines()]
    asked = sum(1 for ln in lines if ln.startswith("[CLARIFY"))
    answered = sum(1 for ln in lines if ln.startswith("[ANSWER"))
    return max(0, asked - answered)


def _story_desk_work(repo: Path, board_state: dict[str, Any]) -> dict[str, list[dict[str, Any]]]:
    """What product and the QA lead have on their desks.

    Every other role owns TASKS, and the desk machinery counts tasks. These two
    own STORIES — product turns an ask into requirements, the QA lead judges
    whether those requirements can be tested — so counting tasks showed both of
    them permanently idle while they were working.

    Derived from the filesystem, like everything else here: an ask that has not
    become a story yet, a story the QA lead has not passed yet, a question the
    floor sent up. Nothing is stored, so nothing can disagree with what is
    actually on disk.
    """
    out: dict[str, list[dict[str, Any]]] = {"spec": [], "qa-design": [], "techlead": []}

    # product: asks waiting to become stories
    for ask in sorted((repo / "inbox").glob("*.md")) if (repo / "inbox").is_dir() else []:
        slug = ask.stem
        if (repo / "requirements" / f"{slug}.md").is_file():
            continue
        # An ask with questions open is not product's work, it is yours — and
        # the question entry below already says so with a count. Listing both
        # put the same ask on the desk twice and made the desk's load wrong.
        if _open_story_questions(repo, slug):
            continue
        out["spec"].append({"id": slug, "title": slug.replace("-", " "),
                            "status": "draft", "story": slug, "review_cycles": 0})

    # qa-design: stories written but not yet judged ready
    for req in sorted((repo / "requirements").glob("*.md")) if (repo / "requirements").is_dir() else []:
        slug = req.stem
        verdict = repo / "review" / f"design-{slug}.md"
        if verdict.is_file() and "[READY]" in verdict.read_text(encoding="utf-8", errors="replace"):
            continue
        out["qa-design"].append({"id": slug, "title": slug.replace("-", " "),
                                 "status": "review", "story": slug, "review_cycles": 0})

    # product again: questions the floor sent up that nobody has answered
    for thread in sorted((repo / "review").glob("[0-9]*.md")) if (repo / "review").is_dir() else []:
        body = thread.read_text(encoding="utf-8", errors="replace")
        marks = [ln for ln in body.splitlines()
                 if ln.startswith(("[CLARIFY", "[SCOPE", "[ANSWER"))]
        if marks and not marks[-1].startswith("[ANSWER"):
            # "review", not "blocked". _desk_state counts a blocked item as an
            # ERROR and paints the desk red — and docs/OFFICE-STATES.md is
            # explicit that a question waiting on someone is `waiting`, blue,
            # because rendering the correct behaviour as anger teaches you to
            # dread it. The id is the real card number, so _has_open_question
            # finds the question and lights the desk the right colour by itself.
            out["spec"].append({"id": thread.stem, "title": f"question on {thread.stem}",
                                "status": "review", "story": "", "review_cycles": 0})

    # techlead: a story the QA lead passed, with criteria, that nobody has split
    # into tasks yet. Counted like the other two story roles — this desk owns a
    # STORY, and the task machinery would show it idle while it was working.
    for crit in sorted((repo / "review").glob("criteria-*.md")) if (repo / "review").is_dir() else []:
        slug = crit.stem[len("criteria-"):]
        verdict = repo / "review" / f"design-{slug}.md"
        if not verdict.is_file() or "[READY]" not in verdict.read_text(
                encoding="utf-8", errors="replace"):
            continue
        if (repo / "tasks" / slug).is_dir() and any((repo / "tasks" / slug).glob("*.md")):
            continue          # already split; the arithmetic is checks.sh's to judge
        out["techlead"].append({"id": slug, "title": f"split {slug.replace('-', ' ')}",
                                "status": "queued", "story": slug, "review_cycles": 0})

    # product's OWN questions, raised while hardening an ask before any task
    # exists. These live in review/product-<slug>.md, which the glob above
    # cannot match — it is deliberately numeric, because a task thread is
    # numbered. So product could raise ten questions and the office showed it
    # idle with an empty desk, which is the oldest failure in this codebase:
    # the right output produced and the harness unable to receive it.
    for thread in sorted((repo / "review").glob("product-*.md")) if (repo / "review").is_dir() else []:
        slug = thread.stem[len("product-"):]
        open_n = _open_story_questions(repo, slug)
        if not open_n:
            continue
        out["spec"].append({"id": slug, "status": "review", "story": slug,
                            "review_cycles": 0,
                            "title": f"{open_n} question{'s' if open_n != 1 else ''}"
                                     f" on {slug.replace('-', ' ')}"})
    return out


def crew(board_state: dict[str, Any], repo: Path) -> list[dict[str, Any]]:
    """Every desk, with what is on it."""
    by_agent: dict[str, list[dict[str, Any]]] = {str(c["id"]): [] for c in CREW}
    for story in board_state.get("stories", []):
        for task in story.get("tasks", []):
            if task.get("status") == "merged":
                continue  # merged work is not on anyone's desk
            who = str(task.get("assignee") or "work")
            by_agent.setdefault(ALIASES.get(who, who), []).append(task)
    for role, items in _story_desk_work(repo, board_state).items():
        by_agent.setdefault(role, []).extend(items)

    out: list[dict[str, Any]] = []
    for desk in CREW:
        mine = by_agent.get(desk["id"], [])
        state_, load, metrics = _desk_state(repo, mine)
        # A role that is not built yet cannot be busy. Saying "ready" of a desk
        # nobody sits at would be the board inventing capacity.
        if not desk["live"]:
            state_, load, metrics = "unstaffed", 0.0, dict.fromkeys(
                ("queue", "cycles", "rounds", "questions", "errors"), 0)
        out.append({
            **desk,
            "name": desk["label"],
            "model": _desk_model(repo, desk),
            "state": state_,
            "load": load,
            "count": len(mine),
            "metrics": metrics,
            "blocked": metrics["errors"],
            "tasks": [
                {k: t.get(k) for k in ("id", "title", "status", "story", "andon", "review_cycles")}
                for t in mine
            ],
        })
    return out


def crew_everywhere(projects: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """One office for the whole factory.

    A desk belongs to a person, not to a board. If the tech worker has one
    task here and four next door, they are carrying five — and the office
    should say so on every page, because the thing you look at the office to
    learn is *how the people are doing*, which does not change when you switch
    which board you are reading.

    The metrics are merged the way the state machine treats them, not summed
    blindly: `queue` adds up because work adds up, but `cycles` and `rounds`
    take the worst across projects — a desk with one task arguing for the
    third time is a desk in trouble, however calm its other four are. That is
    the same precedence-not-average rule `_desk_state` applies within a
    project, carried one level up.
    """
    merged: dict[str, dict[str, Any]] = {}
    for proj in projects:
        repo = Path(proj["path"])
        try:
            desks = crew(state(repo, repo / DEFAULT_DB_PATH), repo)
        except (OSError, ValueError, MalformedFrontmatter):
            continue  # one unreadable project must not empty the whole office
        for desk in desks:
            seen = merged.get(desk["id"])
            if seen is None:
                merged[desk["id"]] = {
                    **desk,
                    "tasks": [dict(t, project=proj["id"]) for t in desk["tasks"]],
                }
                continue
            m, n = seen["metrics"], desk["metrics"]
            seen["metrics"] = {
                "queue": m["queue"] + n["queue"],
                "cycles": max(m["cycles"], n["cycles"]),
                "rounds": max(m["rounds"], n["rounds"]),
                "questions": m["questions"] + n["questions"],
                "errors": m["errors"] + n["errors"],
            }
            seen["tasks"] += [dict(t, project=proj["id"]) for t in desk["tasks"]]
            seen["count"] = len(seen["tasks"])
            seen["blocked"] = seen["metrics"]["errors"]

    for desk in merged.values():
        if not desk.get("live"):
            continue
        desk["state"], desk["load"] = _state_from(desk["metrics"])
    return [merged[c["id"]] for c in CREW if c["id"] in merged]


def _state_from(m: dict[str, int]) -> tuple[str, float]:
    """The precedence in docs/OFFICE-STATES.md, applied to merged numbers."""
    if m["errors"]:
        return "broken", 1.0
    if m["questions"]:
        return "waiting", 0.75
    if (
        m["cycles"] >= ARGUING_CYCLES
        or m["rounds"] >= STRUGGLING_ROUNDS
        or m["queue"] > COMFORTABLE_QUEUE
    ):
        return "stressed", min(1.0, 0.5 + m["queue"] / 10)
    if m["queue"]:
        return "working", min(0.5, m["queue"] / 10)
    return "ready", 0.0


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

    def _json(self, code: int, obj: dict[str, Any], extra: list[tuple[str, str]] | None = None) -> None:
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in extra or []:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _project(self) -> tuple[Path, dict[str, Any], list[dict[str, Any]]]:
        """Which project this request is about.

        Read from ``?project=<id>`` and looked up in the discovered list, so an
        id that names nothing falls back to the factory rather than reaching
        for a path. Returns the repo, that project, and the full list — the
        list is wanted by the switcher on almost every call anyway.
        """
        qs = parse_qs(urlparse(self.path).query)
        wanted = (qs.get("project") or [""])[0]
        found = discover_projects(self.repo)
        for proj in found:
            if proj["id"] == wanted:
                return Path(proj["path"]), proj, found
        me = next((p for p in found if p["self"]), None) or describe_project(self.repo, is_self=True)
        return self.repo, me, found

    def _body(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length") or 0)
        if length > 64_000:  # a requirement is prose, not an upload
            raise ValueError("body too large")
        return json.loads(self.rfile.read(length) or b"{}")

    def do_POST(self) -> None:
        """Nine routes. There is no tenth, deliberately — merge is not one."""
        path = self.path.split("?", 1)[0]
        who = self.client_address[0]

        if path == "/api/login":
            try:
                pw = str(self._body().get("password", ""))
            except (ValueError, json.JSONDecodeError):
                self._json(400, {"error": "bad request"})
                return
            sid = login(pw, who)
            if sid is None:
                # One message for wrong password, missing token file and rate
                # limit alike. Distinguishing them tells an attacker which
                # wall they are standing at.
                self._json(401, {"error": "not authorised"})
                return
            self._json(
                200,
                {"ok": True},
                [(
                    "Set-Cookie",
                    f"factory_session={sid}; HttpOnly; SameSite=Strict; Path=/; Max-Age={SESSION_TTL}",
                )],
            )
            return

        if not authed(self.headers.get("Cookie")):
            self._json(401, {"error": "sign in first"})
            return

        try:
            body = self._body()
            # Resolve the project ONCE, and write to it. Four routes used to
            # pass self.repo — the factory — whatever ?project= said, so
            # answering a question or assigning a task while looking at
            # another project wrote into this one. Nothing on screen would
            # have shown it; the write simply landed somewhere else.
            repo, _, _ = self._project()

            if path == "/api/answer":
                target = write_answer(
                    repo,
                    str(body.get("card", "")),
                    str(body.get("text", "")),
                    str(body.get("question", "")),
                )
            elif path == "/api/assign":
                target = reassign(
                    repo,
                    repo / DEFAULT_DB_PATH,
                    str(body.get("card", "")),
                    str(body.get("agent", "")),
                )
            elif path == "/api/projects":
                # `remote` is optional on purpose. A project with no GitHub repo
                # yet must still be creatable — it commits and merges on disk,
                # which is all the factory needs. Refusing to start until a URL
                # exists would block work for a reason unrelated to the work.
                proj = create_project(
                    str(body.get("name", "")),
                    self_repo=self.repo,          # a project is created BESIDE us
                    kind=str(body.get("type", "python") or "python"),
                    remote=str(body.get("remote", "") or "") or None,
                )
                self._json(200, {"ok": True, "project": proj})
                return
            elif path == "/api/intake":
                self._json(200, {"ok": True, **write_spec(repo, body)})
                return
            elif path == "/api/brief":
                target = write_brief(repo, str(body.get("text", "")))
            elif path == "/api/comment":
                target = add_comment(
                    repo, str(body.get("card", "")), "you", str(body.get("text", "")))
            elif path == "/api/start":
                target = request_start(repo, str(body.get("card", "")))
            elif path == "/api/ask":
                target = write_ask(
                    repo, str(body.get("story", "")), str(body.get("text", "")))
            elif path == "/api/requirement":
                target = append_requirement(
                    repo,
                    str(body.get("story", "")),
                    str(body.get("req_id", "")),
                    str(body.get("text", "")),
                )
            else:
                self._json(404, {"error": "no such endpoint"})
                return
        except (ValueError, OSError, json.JSONDecodeError) as exc:
            self._json(400, {"error": str(exc)})
            return

        # Relative to the repo actually written, not to ours. Reporting a path
        # against the wrong root raised ValueError after the write had already
        # happened, so the file landed and the caller saw a dead connection.
        try:
            wrote = str(target.relative_to(repo))
        except ValueError:
            wrote = str(target)
        self._json(200, {"ok": True, "wrote": wrote})

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0]
        if path == "/api/stream":
            # Server-Sent Events, not a webhook: a browser cannot receive a
            # webhook — that is a server calling a server. SSE is one-way
            # push, which matches a read-only view exactly, reconnects on its
            # own, and needs nothing that is not already here.
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "keep-alive")
            self.end_headers()
            last = ""
            stream_repo, _, _ = self._project()
            try:
                while True:
                    payload = json.dumps(state(stream_repo))
                    if payload != last:
                        self.wfile.write(b"event: state\ndata: " + payload.encode() + b"\n\n")
                        last = payload
                    else:
                        # A heartbeat, so the browser can tell "nothing has
                        # changed" from "this connection is dead". Without it
                        # a frozen office looks exactly like a quiet one.
                        self.wfile.write(b": heartbeat\n\n")
                    self.wfile.flush()
                    time.sleep(2)
            except (BrokenPipeError, ConnectionResetError, OSError):
                return

        if path == "/api/projects":
            # Listing is open, because UI phase 1 is "everyone can see
            # everything". Creating one is not — that is a POST, and every
            # POST is behind the session cookie.
            found = discover_projects(self.repo)
            self._send(200, json.dumps({
                "projects": found,
                "root": str(projects_root()),
                "types": list(TYPES),
            }).encode(), "application/json")
            return
        if path == "/api/brief":
            repo, _, _ = self._project()
            self._send(200, json.dumps({"text": read_brief(repo)}).encode(),
                       "application/json")
            return
        if path.startswith("/api/thread"):
            qs = parse_qs(urlparse(self.path).query)
            repo, _, _ = self._project()
            card = (qs.get("card") or [""])[0]
            entries = thread(repo, card)
            self._send(
                200,
                json.dumps({"entries": entries, "hops": hops(entries)}).encode(),
                "application/json",
            )
            return
        if path == "/api/session":
            self._send(200, json.dumps({"authed": authed(self.headers.get("Cookie"))}).encode(),
                       "application/json")
            return
        if path == "/api/state":
            try:
                repo, proj, found = self._project()
                floor: dict[str, Any] = state(repo)
                # The BOARD is this project. The OFFICE is everyone, everywhere
                # — now floor_state's own doing, from `found`, so every caller
                # of it gets one office instead of each endpoint having to
                # remember to merge the crew first.
                body = json.dumps(
                    floor_state(repo, floor, proj, found), indent=2).encode()
            except Exception as exc:  # noqa: BLE001
                self._send(500, json.dumps({"error": str(exc)}).encode(), "application/json")
                return
            self._send(200, body, "application/json")
            return
        if path in ("/api/board", "/api/floor"):
            # The factory's own shape, for the canvas office and the board.
            # Kept separate rather than merged: the app's vocabulary is richer
            # in places and poorer in others, and one endpoint pretending to
            # be both would end up lying to whichever view it fits worse.
            try:
                repo, proj, found = self._project()
                board_state = state(repo)
                board_state["project"] = proj
                board_state["projects"] = found
                body = json.dumps(board_state, indent=2).encode()
            except Exception as exc:  # noqa: BLE001
                # Say what broke. A board that renders empty on an error looks
                # exactly like a factory with nothing in it.
                body = json.dumps({"error": str(exc)}).encode()
                self._send(500, body, "application/json")
                return
            self._send(200, body, "application/json")
            return

        # The office IS the home page. The board is a place you go from it.
        # The REAL office is home. The supplied app is a design reference
        # until its model is met — a board showing another factory's data is
        # worse than no board, because it looks fine.
        # The app IS the office. It is built and passing; what it needed was
        # /api/state in its own vocabulary, which /api/floor now serves.
        if path in ("/", ""):
            # board.html is the default because it is the one that tells the
            # truth. office-app.html derives "needs you" from whether a status
            # has a button a human COULD press, so 26 untouched drafts assigned
            # to the worker read as 26 tasks on the owner's desk, and the three
            # questions genuinely waiting on them appear nowhere.
            #
            # Shipping the honest board at a second URL and leaving the old one
            # at the root meant the owner kept landing on the broken count and
            # seeing nothing change. A fix nobody is routed to is not a fix.
            rel = "board.html"
        elif path in ("/floor", "/floor/"):
            # The whole-factory view, grouped by agent rather than by project.
            # Routed by name like every other page: links reading /floor.html
            # advertise an implementation detail and break the moment the file
            # is renamed.
            rel = "floor.html"
        elif path in ("/office", "/office/"):
            # The compiled app. It lost its address when board.html took the
            # root, which left no way back to it from anywhere -- a one-way
            # door is worse than either page on its own.
            rel = "office-app.html"
        elif path in ("/canvas", "/canvas/"):
            rel = "office.html"
        elif path in ("/gaps", "/gaps/"):
            rel = "gaps.html"
        elif path in ("/board", "/board/"):
            # One board. /board was a second view of the same data, from
            # before the app's own Board tab could act on anything — two
            # boards is two places to look and two things to keep in step.
            # Redirected rather than deleted: links to it exist in the wild.
            query = urlparse(self.path).query
            self.send_response(302)
            self.send_header(
                "Location", "/?view=board" + ("&" + query if query else ""))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        elif path in ("/new", "/new/"):
            rel = "new.html"
        else:
            rel = path.lstrip("/")
        target = (self.ui_dir / rel).resolve()
        if not target.is_file() or self.ui_dir.resolve() not in target.parents:
            self._send(404, b"not found", "text/plain")
            return
        ctype = {
            ".html": "text/html; charset=utf-8",
            ".js": "text/javascript",
            ".css": "text/css",
        }.get(target.suffix, "application/octet-stream")
        body = target.read_bytes()
        if STATE_PLACEHOLDER in body:
            try:
                repo, proj, found = self._project()
                # The same office as every poll that follows, or the first
                # paint shows a per-project floor and corrects itself a
                # second later.
                first: dict[str, Any] = state(repo)
                snapshot = json.dumps(floor_state(repo, first, proj, found))
            except Exception as exc:  # noqa: BLE001
                # Hand the page an explicit error rather than the placeholder.
                # `null` would make the app fall back to its own mock, which is
                # the one outcome worse than a visible failure.
                snapshot = json.dumps({"error": str(exc)})
            body = body.replace(STATE_PLACEHOLDER, snapshot.encode())
        self._send(200, body, ctype)


class _Server(ThreadingHTTPServer):
    """``SO_REUSEADDR``.

    Without it a restart inside the TIME_WAIT window fails with "address
    already in use" — which, while you are iterating on the board, is every
    restart.
    """

    allow_reuse_address = True


def serve(repo: Path, ui_dir: Path, port: int = 8080) -> None:
    """Serve the board on localhost. Bound to 127.0.0.1, never 0.0.0.0."""
    _load_sessions()
    handler = partial(_Handler)
    _Handler.repo = repo
    _Handler.ui_dir = ui_dir
    httpd = _Server(("127.0.0.1", port), handler)
    print(f"  board on http://127.0.0.1:{port}  (read-only, ctrl-c to stop)")
    httpd.serve_forever()


# ---------------------------------------------------------------------------
# UI phase 2 — the write surface
#
# Phase 1 has no write verb at all. This adds exactly two, and no more:
#
#   POST /api/answer       answer a [CLARIFY] on a card
#   POST /api/requirement  add a requirement to a story
#
# Both are things only a human may do. Invariant 4 says a requirement question
# is never answered by a model — so the UI is where the human answers it, and
# the file it writes is the same one `ralph.sh --resume` already reads.
#
# What is deliberately ABSENT:
#   - merge. Only the human merges, and that happens in git after reading a
#     diff. A merge button turns the most consequential act in the system into
#     the easiest one to click.
#   - status or assignment changes. Those are the machine's to derive and the
#     orchestrator's to decide. A UI that could set them would be a second
#     opinion about what the factory is doing.
#   - anything touching src/, tests/ or checks.sh.
# ---------------------------------------------------------------------------

import hashlib
import hmac
import secrets
import time
from http.cookies import SimpleCookie

TOKEN_PATH = Path.home() / ".config" / "factory" / "ui-token"

#: session id -> expiry. Persisted beside the token, 0600: a restart used to
#: sign everyone out, and because buttons are drawn only for a session the
#: symptom was a missing Answer button, not a prompt to log in again.
_SESSIONS: dict[str, float] = {}
SESSION_TTL = 12 * 3600

#: Failed logins per source, for rate limiting. A tunnel is a public URL, and
#: an unthrottled password field on a public URL is a brute-force target.
_FAILURES: dict[str, list[float]] = {}
MAX_FAILURES = 5
FAILURE_WINDOW = 300


def _read_token() -> str | None:
    """The shared secret. Absent file means writes are simply unavailable."""
    try:
        if TOKEN_PATH.stat().st_mode & 0o077:
            return None  # group- or world-readable: refuse rather than warn
        return TOKEN_PATH.read_text(encoding="utf-8").strip() or None
    except OSError:
        return None


def _rate_limited(who: str) -> bool:
    now = time.time()
    hits = [t for t in _FAILURES.get(who, []) if now - t < FAILURE_WINDOW]
    _FAILURES[who] = hits
    return len(hits) >= MAX_FAILURES


def _note_failure(who: str) -> None:
    _FAILURES.setdefault(who, []).append(time.time())


def _session_file() -> Path:
    """Beside the token, and only ever readable by the account that serves."""
    return TOKEN_PATH.with_name("sessions.json")


def _save_sessions() -> None:
    """Keep sessions across a restart.

    They lived in a dict, so every restart of this server signed everyone out —
    and a card's buttons are drawn only for a session, so the effect was not
    "please log in again" but an Answer button silently missing from a task
    that was waiting for an answer. Nothing said why.

    Written 0600 via a temp file and a rename, so a crash mid-write cannot
    leave a half-parsed file that locks everyone out instead.
    """
    path = _session_file()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(_SESSIONS), encoding="utf-8")
        tmp.chmod(0o600)
        tmp.replace(path)
    except OSError:
        pass          # a session that does not outlive a restart is the old behaviour


def _load_sessions() -> None:
    """Read them back, dropping any that expired while we were down."""
    try:
        raw = json.loads(_session_file().read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return
    if not isinstance(raw, dict):
        return
    now = time.time()
    for sid, expires in raw.items():
        if isinstance(sid, str) and isinstance(expires, (int, float)) and expires > now:
            _SESSIONS[sid] = float(expires)


def login(password: str, who: str) -> str | None:
    """Exchange the shared secret for a session id, or None."""
    if _rate_limited(who):
        return None
    token = _read_token()
    # compare_digest, not ==: a plain comparison leaks the secret's prefix
    # through timing, and this endpoint is reachable from the internet.
    if token is None or not hmac.compare_digest(password, token):
        _note_failure(who)
        return None
    sid = secrets.token_urlsafe(32)
    _SESSIONS[sid] = time.time() + SESSION_TTL
    _save_sessions()
    return sid


def authed(cookie_header: str | None) -> bool:
    if not cookie_header:
        return False
    jar = SimpleCookie()
    jar.load(cookie_header)
    morsel = jar.get("factory_session")
    if morsel is None:
        return False
    expiry = _SESSIONS.get(morsel.value)
    if expiry is None:
        return False
    if expiry < time.time():
        _SESSIONS.pop(morsel.value, None)
        return False
    return True


#: Who a human may hand a card to. Not arbitrary: a card can only sit with a
#: role that exists, and "human" is on the list because pulling a card to
#: yourself is a real decision — the one this system reserves for you.
ASSIGNABLE = ("human", "work", "qa-exec")  # only live desks can hold a card


def reassign(repo: Path, db_path: Path, card: str, agent: str) -> Path:
    """Hand a card to someone, by hand.

    This is the one place a person overrides the queue, and it is deliberately
    narrow. The orchestrator decides who acts next WHILE a card is running; a
    human pulling a card to themselves — or pushing it back — is a decision
    with no observable source, which is exactly the kind of thing that has to
    be recorded rather than derived.

    It is journaled to review/<NNNN>.md like every other assignment, so the
    thread still reads as one argument in order, and a rebuilt index replays
    it rather than inventing it.

    Honest limitation: if `run.sh` is mid-cycle on this card it will assign
    again on its next pass. Manual assignment is authoritative when a card is
    stopped and advisory when it is moving — and the journal shows both, so
    you can see which happened.
    """
    from factory.board import assign as _assign

    num = "".join(ch for ch in card if ch.isdigit())
    if not num:
        raise ValueError(f"not a card id: {card!r}")
    if agent not in ASSIGNABLE:
        raise ValueError(f"cannot assign to {agent!r} — no such desk")
    _assign(repo, db_path, num, agent, "assigned by hand from the board")
    return repo / "review" / f"{num}.md"


def write_spec(repo: Path, spec: dict[str, Any]) -> dict[str, Any]:
    """Write a whole story — requirements, criteria, tasks — in one call.

    Validated fully **before** anything is written. A form that created the
    story, then failed on the third task, would leave half a spec on disk and
    a REQ-ID counter that has moved; the next attempt would then collide on
    the story name and allocate different ids. Either all of it lands or none
    of it does.
    """
    title = str(spec.get("title", "")).strip()
    if not title:
        raise ValueError("a story needs a title")

    reqs: list[dict[str, Any]] = [
        {
            "text": str(r.get("text", "")).strip(),
            "criteria": [str(c).strip() for c in (r.get("criteria") or []) if str(c).strip()],
        }
        for r in (spec.get("requirements") or [])
        if str(r.get("text", "")).strip()
    ]
    tasks: list[dict[str, Any]] = [
        {
            "title": str(t.get("title", "")).strip(),
            "files": [str(f).strip() for f in (t.get("files") or []) if str(f).strip()],
            "claims": [str(c).strip().upper() for c in (t.get("claims") or []) if str(c).strip()],
            "criteria": [str(c).strip() for c in (t.get("criteria") or []) if str(c).strip()],
        }
        for t in (spec.get("tasks") or [])
        if str(t.get("title", "")).strip()
    ]

    # Claims are checked against the requirements in THIS submission, by
    # position, because the ids do not exist until the story is written.
    for n, task in enumerate(tasks, 1):
        for claim in task["claims"]:
            if not claim.startswith("R") or not claim[1:].lstrip("EQ-").isdigit():
                raise ValueError(f"task {n}: {claim!r} is not a requirement number")

    story = create_story(repo, title, str(spec.get("description", "")))
    slug = story.stem
    ids = add_requirements(repo, slug, reqs) if reqs else []

    # The form numbers requirements 1..n as typed; map those onto the ids the
    # repo actually allocated, which continue from whatever exists already.
    by_position = {f"REQ-{i + 1:03d}": rid for i, rid in enumerate(ids)}
    written = []
    for task in tasks:
        claims = [by_position.get(c, c) for c in task["claims"]]
        path = create_task(
            repo, slug, str(task["title"]),
            claims=list(claims), files=list(task["files"]),
            criteria=list(task["criteria"]),
        )
        written.append(str(path.relative_to(repo)))

    return {
        "story": str(story.relative_to(repo)),
        "slug": slug,
        "requirements": ids,
        "tasks": written,
    }


#: A line the humans add. Deliberately inert: the status ladder reads
#: [DEFECT], [READY], [SCOPE] and [ASSIGN], and a note must never move a task
#: by accident. It is a comment, not an instruction.
NOTE_PREFIX = "[NOTE]"

_SIGNAL = re.compile(
    r"^\[(?P<kind>ASSIGN|ANSWER|DEFECT|READY|SCOPE|CLARIFY|ASSUME|NOTE|ASK"
    r"|APPROVE|PREFERENCE|WEAK-TEST|REWORK|SPLIT-WRONG)(?::(?P<meta>[^\]]*))?\]"
    r"\s*(?P<body>.*)$"
)


#: Kinds that stop and wait for a person. Nothing else in a thread does.
#
#: ASK belongs here even though it reads like a softer word than CLARIFY.
#: Product writes [CLARIFY] while interrogating an ask and [ASK] once it has
#: revised all it can and the rest needs a decision -- the SAME event, one rung
#: later. With ASK missing, the notifier said "product has questions for you"
#: and /questions said "nothing waiting", because `id`, `ask` and the
#: settled-tracking below are all keyed off this set. Seen on llm-cost-tracker:
#: 12 intake CLARIFYs listed and answered normally, then two escalated ASKs
#: that arrived by Telegram and could be neither seen nor answered.
_DECIDES = frozenset({"SCOPE", "CLARIFY", "ASK"})

#: A sentence that hands the choice over. Matched to find where the evidence
#: stops and the question starts — not to understand it.
_HANDOVER = re.compile(
    r"a human must|human has to|must decide|a human may|needs? a (?:human|decision)"
    r"|please (?:decide|choose)|who (?:owns|decides)|\?\s*$",
    re.IGNORECASE,
)

_SENTENCE = re.compile(r"(?<=[.?!])\s+")


def _ask(text: str) -> str:
    """The question inside a verdict, in the words it was asked in.

    A [SCOPE] is written evidence-first: six hundred characters of file paths,
    line numbers and character counts, and then, last, the actual choice. On
    screen that put the one thing a person has to answer at the bottom of the
    one thing they could not read.

    So this finds where the argument ends and the question begins, and returns
    it VERBATIM. It never paraphrases: a summary of a requirement question that
    is subtly wrong is worse than no summary, because it is the wrong question
    answered confidently. If nothing here matches, the caller shows the whole
    thing rather than guessing.
    """
    parts = [s.strip() for s in _SENTENCE.split(text.strip()) if s.strip()]
    if not parts:
        return ""
    for i in range(len(parts) - 1, -1, -1):
        if not _HANDOVER.search(parts[i]):
            continue
        ask = parts[i:]
        # Reach back ONLY for a bare hand-over. "A human must decide which."
        # names no options and needs the sentence that listed them; a sentence
        # that is itself a question is already the whole question, and padding
        # it with the finding in front turns the readable line back into prose.
        bare = not parts[i].rstrip().endswith("?")
        if bare and i and len(" ".join(ask)) < 90:
            ask = parts[i - 1:]
        return " ".join(ask)
    return ""


def _settle(entries: list[dict[str, Any]]) -> None:
    """Only the newest unanswered question is still a question.

    A journal keeps every decision ever taken, so a task on its second review
    carried two [SCOPE]s — and both rendered as "Needs your decision", with the
    settled one first, because it was written first. The screen asked for a
    ruling on something already ruled on and hid the live question below it.

    A decision is settled by an [ANSWER] after it, or by a later decision
    superseding it. Settled ones keep their text and lose their ask: they are
    the record of what was decided, which is worth reading and is not a
    question.
    """
    answered: set[str] = set()
    bare = False
    for e in entries:
        if e["kind"] != "ANSWER":
            continue
        # `who` too. The line is `[ANSWER] q=qXXX cycle=0 :: answered`, and the
        # parser partitions on "::" — so the id lands in `who`, and looking only
        # at text and meta never found it. Per-question settling silently fell
        # back to the bare branch, which settles everything.
        hay = " ".join(str(e.get(k) or "") for k in ("who", "text", "meta"))
        m = re.search(r"\bq=(q[0-9a-f]+)", hay)
        if m:
            answered.add(m.group(1))
        else:
            # An [ANSWER] with no id predates question ids. It can only mean
            # "whatever was open at the time", so it settles everything before
            # it — the old behaviour, kept so old threads still read right.
            bare = True

    # Open unless answered. Every one of them.
    #
    # This kept only the NEWEST unanswered question and called the rest
    # settled, on the theory that a later question supersedes an earlier. That
    # is a guess, and it is wrong whenever QA raises two distinct findings in
    # one review: the first silently disappears from the screen while still
    # being unanswered, and nothing ever asks about it again.
    #
    # Being answered is the only thing that settles a question. If two are
    # genuinely open, two are shown.
    # A bare [ANSWER] settles what came BEFORE it and nothing after — it can
    # only have meant "whatever was open at the time".
    last_bare = -1
    if bare:
        for i, e in enumerate(entries):
            if e["kind"] == "ANSWER" and not re.search(
                r"\bq=(q[0-9a-f]+)",
                " ".join(str(e.get(k) or "") for k in ("who", "text", "meta")),
            ):
                last_bare = i
    for i, e in enumerate(entries):
        if e["kind"] not in _DECIDES:
            continue
        if e.get("id") in answered or i < last_bare or not e.get("ask"):
            e["ask"] = ""
            e["settled"] = True


def thread(repo: Path, card: str) -> list[dict[str, Any]]:
    """The review thread for one task, as entries a person can read.

    `review/<NNNN>.md` is already the whole argument in order — QA's prose,
    its verdict, every hand-off, every question. None of it was ever on
    screen, so the one place the factory records what was done and what was
    found was also the one place nobody looked.

    Prose between signal lines belongs to the signal above it: QA writes its
    findings and *then* its verdict, so the text preceding a [DEFECT] is the
    reasoning for it.
    """
    digits = "".join(ch for ch in str(card) if ch.isdigit())
    if digits:
        # The live copy, which is in the worker's worktree while the task is in
        # flight. Reading the repo's copy showed one hand-off for a task that
        # had already been through a full review and a defect — the same blind
        # spot the board had, in a third place.
        path = _live_review(repo, digits.zfill(4))
    else:
        # A story slug: product's own questions, raised before any task exists.
        # There is no worktree to consult — the spec stage runs in the project
        # checkout, not in a feature branch.
        slug = str(card).strip().strip("/")
        if not slug or "/" in slug or slug.startswith("."):
            return []
        path = repo / "review" / f"product-{slug}.md"
    if not path.is_file():
        return []

    entries: list[dict[str, Any]] = []
    pending: list[str] = []
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.rstrip()
        m = _SIGNAL.match(line.strip())
        if not m:
            # An INDENTED line straight after a signal continues that signal.
            #
            # The rule below — prose belongs to the signal that follows — was
            # written for QA, which states its findings and then its verdict.
            # A [CLARIFY] is the other shape: one bullet wrapped over a dozen
            # lines. Treating its continuations as prose for the NEXT entry
            # left the question one truncated line long, with the actual
            # question attached to the [ASSIGN] underneath it.
            if entries and not pending and line[:1] in " \t" and line.strip():
                entries[-1]["text"] = (entries[-1]["text"] + " " + line.strip()).strip()
                if entries[-1]["kind"] in _DECIDES:
                    entries[-1]["ask"] = _ask(entries[-1]["text"])
                continue
            if line.strip():
                pending.append(line)
            continue
        kind = m.group("kind")
        body = (m.group("body") or "").strip()
        who, _, said = body.partition("::")
        said_text = said.strip() or body.strip()
        # QA is asked to close a human-facing verdict with a plain-language
        # [ASK]. When it does, that IS the question and nothing has to be
        # inferred from prose written for an engineer. It attaches to the
        # verdict above it rather than standing alone as an entry — on its own
        # it reads as a second, unexplained thing to answer.
        if kind == "ASK":
            # An ASK phrases a verdict that is STILL OPEN. Scanning back:
            # an ANSWER means everything before it is settled, so this is a
            # NEW question; another ASK is never a target, or a second
            # standalone question binds to the first and disappears.
            #
            # Written with an explicit target rather than for/else, because
            # `break` SKIPS the else clause -- breaking on ANSWER skipped the
            # orphan branch and discarded the question, which is the exact
            # failure this block exists to prevent.
            target = None
            for prev in reversed(entries):
                if prev["kind"] == "ANSWER":
                    break
                if prev["kind"] in _DECIDES and prev["kind"] != "ASK":
                    target = prev
                    break
            if target is not None:
                target["ask"] = said_text
            else:
                # Nothing open to phrase, so the ASK IS the question.
                entries.append({
                    "kind": kind,
                    "meta": (m.group("meta") or "").strip(),
                    "who": who.strip() or None,
                    "text": said_text,
                    "detail": "\n".join(pending).strip(),
                    "ask": said_text,
                    "id": question_id(said_text),
                })
                pending = []
            continue
        entries.append({
            "kind": kind,
            "meta": (m.group("meta") or "").strip(),
            "who": who.strip() or None,
            "text": said_text,
            "detail": "\n".join(pending).strip(),
            # Only where someone is actually waiting on an answer. QA's own
            # [ASK] overwrites this when it follows; extraction is the fallback
            # for a verdict written before that was asked for, and for a worker
            # [CLARIFY], which has no such convention.
            "ask": _ask(said_text) if kind in _DECIDES else "",
            # What an answer attaches to. Derived from the question's own text,
            # so it needs no counter and no store to stay in step.
            "id": question_id(said_text) if kind in _DECIDES else "",
        })
        pending = []
    _settle(entries)
    if pending and entries:
        # Trailing prose with no verdict yet: QA mid-write, or a worker's
        # notes. Attach it to the end rather than dropping it.
        entries.append({"kind": "TEXT", "meta": "", "who": None,
                        "text": "", "detail": "\n".join(pending).strip()})
    return entries


#: How a hop ended. The verdict a hop closes on is the only thing that says
#: what happened while it held the task.
#:
#: The tech lead's five verdicts belong here, and without them a hop that ended
#: in a [REWORK] kept `holding`/"still holding it" — so the office summarised a
#: task sent back three times as "4 hand-offs · passed review", with 0 defects,
#: reading the [READY] above the send-backs. The reviewer did its job and the
#: screen reported the opposite.
#:
#: The first element is NOT free text. It is written out as a CSS class
#: (`.fx-hop.defect`, `.fx-step-out.ready`) and counted by name in the installed
#: app — `hops.filter(h => h.outcome === "defect").length` is the defect count,
#: `hops.some(h => h.outcome === "ready")` is what makes the summary say
#: "passed review" — and that app lives under scripts/, which is the machine and
#: not ours to extend. A sixth id would render grey and count as nothing. So the
#: five reuse the two existing ids and carry the distinction in the LABEL, which
#: is the same trade board._derive_status makes when all three send-backs derive
#: `defect`: one colour, three sentences.
_OUTCOME = {
    "DEFECT": ("defect", "sent back"),
    "READY": ("ready", "passed review"),
    "CLARIFY": ("asked", "asked a question"),
    "SCOPE": ("scope", "out of scope"),
    # Named ends, because the three go to three different desks and a hop list
    # whose whole purpose is to be readable unread must say which.
    "REWORK": ("defect", "sent back to the worker"),
    "WEAK-TEST": ("defect", "sent back to QA"),
    "SPLIT-WRONG": ("defect", "sent back to the split"),
    # Approved, and the hop really did pass review — the lead read the diff.
    # PREFERENCE is an approval with a note the lead could not tie to a file, a
    # line and a consequence: recorded, and explicitly not a blocker. Flattening
    # it to plain "approved" would lose the one thing it exists to say.
    "APPROVE": ("ready", "approved"),
    "PREFERENCE": ("ready", "approved, with a preference noted"),
}

#: Desk id -> what to call it on screen. Same names as the office.
_DESK_LABEL = {"work": "Tech worker", "qa-exec": "QA worker", "human": "You",
               "spec": "Product", "techlead": "Tech lead", "qa-design": "QA lead"}


def hops(entries: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The thread as a chain of hand-offs: who held it, and how it ended.

    A flat log answers "what happened" only if you read all of it. The shape
    answers it at a glance — three round trips between the worker and QA is a
    different story from one, and you can see which without reading a line.

    A hop opens at an [ASSIGN] and runs until the next one. Everything in
    between belongs to whoever was holding the task, including the verdict
    that ended their turn — which is exactly how a person would narrate it.
    """
    out: list[dict[str, Any]] = []
    current: dict[str, Any] | None = None
    for entry in entries:
        if entry["kind"] == "ASSIGN":
            who = (entry["who"] or "").split()[0] if entry["who"] else ""
            cycle = ""
            for part in (entry["who"] or "").split():
                if part.startswith("cycle="):
                    cycle = part.split("=", 1)[1]
            current = {
                "who": who,
                "label": _DESK_LABEL.get(who, who or "unassigned"),
                "cycle": cycle,
                "reason": entry["text"],
                "outcome": "holding",
                "outcomeLabel": "still holding it",
                "entries": [],
            }
            out.append(current)
            continue
        if current is None:
            # A thread that starts mid-conversation — a review file written
            # before anyone was assigned. Attribute it to nobody rather than
            # to whoever happens to come first.
            current = {"who": "", "label": "before assignment", "cycle": "",
                       "reason": "", "outcome": "holding",
                       "outcomeLabel": "", "entries": []}
            out.append(current)
        current["entries"].append(entry)
        if entry["kind"] in _OUTCOME:
            current["outcome"], current["outcomeLabel"] = _OUTCOME[entry["kind"]]
    return out


def write_brief(repo: Path, text: str) -> Path:
    """The project's brief — what it is for, and what must never happen.

    `docs/` is product-owned and the agents read it but never write it, so
    this is the one place a human states intent that is not a requirement.
    Kept out of `knowledge/`, which has a token budget a gate enforces and is
    written for agents rather than by you.
    """
    body = str(text).strip()
    if not body:
        raise ValueError("an empty brief says nothing")
    if len(body) > 20_000:
        raise ValueError("a brief is a page, not a book")
    docs = repo / "docs"
    docs.mkdir(parents=True, exist_ok=True)
    path = docs / "project-brief.md"
    path.write_text(body if body.startswith("#") else f"# Project brief\n\n{body}\n",
                    encoding="utf-8")
    return path


def read_brief(repo: Path) -> str:
    path = repo / "docs" / "project-brief.md"
    return path.read_text(encoding="utf-8", errors="replace") if path.is_file() else ""


def add_comment(repo: Path, card: str, who: str, text: str) -> Path:
    """Append a human note to the same thread the agents write to.

    One thread, not a comments table beside it. The argument a person reads at
    escalation has to be in order, and two stores interleaved by timestamp is
    two stores that will eventually disagree about the order.
    """
    num = "".join(ch for ch in str(card) if ch.isdigit())
    if not num:
        raise ValueError(f"not a task id: {card!r}")
    body = " ".join(str(text).split())
    if not body:
        raise ValueError("an empty note says nothing")
    if len(body) > 4000:
        raise ValueError("a note is a note; put a long one in the task file")
    path = repo / "review" / f"{num.zfill(4)}.md"
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as fh:
        fh.write(f"{NOTE_PREFIX} {who} :: {body}\n")
    return path


def _shared(path: Path) -> None:
    """Let the agents append to a journal this process created.

    One task's journal has three writers: this server (as `product`) records a
    start request, and the worker and QA loops (as `delivery`) record their
    hand-offs. A file created here is product-owned and 0644, so QA opened the
    journal, could not append its verdict, and died on `Permission denied`
    mid-review — with the review itself already done.

    The directory is already 0777, which is the deliberate decision that this
    is a shared drop; anyone who can create a file here can already replace
    one. Matching the file to the directory it lives in grants nothing new.

    Best-effort: a journal that exists and cannot be relaxed is still better
    than no journal, and the caller has already written the line.
    """
    try:
        path.chmod(0o666)
    except OSError:
        pass


def request_start(repo: Path, card: str) -> Path:
    """Record that a task should be started. It does **not** start it.

    The API runs as ``product``; only ``root-exp`` may run a worker as
    ``delivery``. So this writes the intent into the journal the orchestrator
    already reads, and ``run.sh`` acts on it. A button that spawned the
    process itself would need the web server to hold the power to run code as
    another user, which is the one thing the permission boundary exists to
    deny.

    Idempotent: a second press adds nothing, so double-clicking cannot queue
    a task twice.
    """
    num = "".join(ch for ch in card if ch.isdigit())
    if not num:
        raise ValueError(f"not a task id: {card!r}")
    num = num.zfill(4)
    review = repo / "review" / f"{num}.md"
    review.parent.mkdir(parents=True, exist_ok=True)
    line = f"{ASSIGN_PREFIX} work cycle=0 :: start requested from the board"
    existing = review.read_text(encoding="utf-8", errors="replace") if review.is_file() else ""
    if line not in existing:
        with review.open("a", encoding="utf-8") as fh:
            fh.write(line + "\n")
    _shared(review)
    return review


#: The journal line that settles a question. Written here and by ralph.sh, and
#: read by board.py to tell an answered verdict from an open one.
ANSWER_PREFIX = "[ANSWER]"


def question_id(verdict: str) -> str:
    """A stable id for one question, derived from the question itself.

    There is no database here and no counter, so an id has to come from the
    thing it names. Content-addressed: the same question is the same id in
    every process, on every machine, and after any rewrite of the file — and
    two questions that differ by a character are different questions, which is
    the conservative way round. A counter would need somewhere to live and
    something to keep it in step; this needs neither.

    Seven hex is 268 million values against a handful of questions per task.
    """
    body = verdict.split("]", 1)[-1].strip() or verdict.strip()
    return "q" + hashlib.sha256(body.encode("utf-8")).hexdigest()[:7]


def write_answer(repo: Path, card: str, text: str, question: str = "") -> Path:
    """Answer one question. Appends; never replaces a previous answer.

    This used `write_text`, so a task's second answer destroyed its first —
    and the file is the only record of what a human decided. A task can be
    asked more than once: QA raised a scope question, it was answered, and the
    next review raised a different one about the same requirement. Both are
    part of the history and the worker may need either.

    `question` is the id of the question being answered, from question_id().
    It is what makes an answer belong to a question rather than to a task,
    which is the whole difference between two open questions being answerable
    and being confusable.
    """
    if not text.strip():
        raise ValueError("an empty answer is not an answer")

    # A story-slug target, for the questions product raises while hardening an
    # ask. Those come before any task exists, so there is no number to key them
    # by — this used to raise "not a card id" and there was no way at all to
    # answer product. A slug is anything with no digits in it; a card is
    # "CARD-0007" or "7". Both land in answers/, which is the one place every
    # loop already looks.
    num = "".join(ch for ch in card if ch.isdigit())
    if num:
        label, target = f"CARD-{num}", repo / "answers" / f"CARD-{num}.md"
    else:
        slug = card.strip().strip("/")
        if not slug or "/" in slug or slug.startswith("."):
            raise ValueError(f"not a card id or story slug: {card!r}")
        label, target = slug, repo / "answers" / f"{slug}.md"
    target.parent.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).isoformat(timespec="seconds")

    head = f"# Answers — {label}\n"
    body = target.read_text(encoding="utf-8", errors="replace") if target.is_file() else head
    if not body.startswith("# Answers"):
        # An older single-answer file. Keep it; it is somebody's decision.
        body = head + "\n## Answered earlier\n\n" + body.strip() + "\n"
    tag = f" · {question}" if question else ""
    body = (body.rstrip("\n") + f"\n\n## {stamp}{tag}\n\n{text.strip()}\n")
    target.write_text(body, encoding="utf-8")

    # Journal it, or nothing downstream can tell the question was settled.
    #
    # ralph.sh writes this when it clears a worker's [CLARIFY]. A QA [SCOPE] has
    # no such moment: it is answered here and nowhere else. Without a line in
    # the journal the board kept deriving `blocked` from a verdict that was
    # already answered, so the card went on offering an Answer button for a
    # question the human had just answered, and the dispatcher never picked it
    # up because it, too, saw an open question.
    #
    # A story answer goes to the journal product is actually reading —
    # review/product-<slug>.md. Keyed off `num` alone this was "".zfill(4) ==
    # "0000", so every answer to product landed in card 0000's thread: lost to
    # the story that asked, and appended to a task that never asked anything.
    journal = (repo / "review" / f"{num.zfill(4)}.md" if num
               else repo / "review" / f"product-{label}.md")
    try:
        journal.parent.mkdir(parents=True, exist_ok=True)
        with journal.open("a", encoding="utf-8") as fh:
            qid = f" q={question}" if question else ""
            fh.write(f"{ANSWER_PREFIX}{qid} cycle=0 :: human answered; see {target.name}\n")
        _shared(journal)
    except OSError:
        pass          # the answer is on disk; a missing hop is not worth losing it
    return target


def write_ask(repo: Path, story: str, text: str) -> Path:
    """Say what you want, in your own words. Product turns it into requirements.

    Appends to inbox/<slug>.md. Appends, because a conversation is not one
    message: you say what you want, product asks something back, you answer,
    and all of it is the ask. Overwriting would throw away the half that
    explains the other half.

    This writes nothing a machine acts on directly — it is the raw material.
    Product reads it, asks what it still needs, and only then writes a
    requirement. That is the boundary: you are not writing the spec, you are
    telling someone what you want.
    """
    slug = "".join(c for c in story.lower().replace(" ", "-") if c.isalnum() or c == "-")
    if not slug:
        raise ValueError(f"not a story name: {story!r}")
    if not text.strip():
        raise ValueError("an empty ask says nothing")
    target = repo / "inbox" / f"{slug}.md"
    target.parent.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).isoformat(timespec="seconds")
    head = f"# Ask — {story}\n" if not target.is_file() else ""
    with target.open("a", encoding="utf-8") as fh:
        fh.write(f"{head}\n## {stamp}\n\n{text.strip()}\n")
    _shared(target)
    return target


def append_requirement(repo: Path, story: str, req_id: str, text: str) -> Path:
    """Append a requirement to a story. Never edits one that exists.

    Amending a requirement after work has started renegotiates the target
    mid-flight, which is the thing acceptance tests exist to prevent. Adding
    is safe; editing is a conversation.
    """
    slug = "".join(c for c in story.lower().replace(" ", "-") if c.isalnum() or c == "-")
    if not slug:
        raise ValueError(f"not a story slug: {story!r}")
    if not req_id.startswith("REQ-"):
        raise ValueError("a requirement id looks like REQ-007")
    target = repo / "requirements" / f"{slug}.md"
    if target.is_file() and req_id in target.read_text(encoding="utf-8", errors="replace"):
        raise ValueError(f"{req_id} already exists in {target.name} — editing is a conversation")
    target.parent.mkdir(parents=True, exist_ok=True)
    if not target.is_file():
        target.write_text(
            f"---\ntype: Story\ntitle: {story}\n---\n\n# Story: {story}\n\n## Requirements\n\n",
            encoding="utf-8",
        )
    with target.open("a", encoding="utf-8") as fh:
        fh.write(f"\n**{req_id}** — {text.strip()}\n")
    return target
