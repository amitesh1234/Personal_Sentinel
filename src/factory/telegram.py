"""A two-way Telegram bot: ask the factory things, answer its questions.

`lib/notify.sh` already pushes one way — a card stops, your phone buzzes. This
is the way back: read the board, answer a [CLARIFY], assign a card, all from
the chat that already told you something was wrong.

**One topic per project.** In a supergroup with Topics turned on, the bot
creates a forum topic per project and keeps that project's traffic inside it,
so FAC and ACM do not interleave in one scrolling wall. The topic id is stored
in that project's own `factory.conf`, beside its key and name, because it is a
decision — Telegram assigns the number and nothing can re-derive it.

**Topics are reconciled, not wired in.** A project can be created from three
places — this bot, the web board (`factory.api`) and `setup/scaffold.sh` by
hand — and only one of them has ever heard of Telegram. Teaching the other two
would make the board depend on a chat service, which is the wrong direction for
that dependency, so instead `reconcile_topics()` compares the projects on disk
against a ledger of the topics we have created, at startup and on `/topics`:
a project with no topic gets one, a topic whose project is gone is archived.
Nothing that creates a project has to cooperate, or even know.

**The ledger is not a cache of `TELEGRAM_TOPIC_ID`.** `getForumTopicList` does
not exist — a bot cannot ask Telegram what topics a forum holds; the method is
a 404 — so a topic we did not write down is a topic nothing can ever find
again. The project's `factory.conf` goes with the project directory, taking the
id with it, which is exactly the moment the orphan appears: the id is gone and
the topic is not. So the ledger lives outside every project, beside this bot's
own config, and is the only reason an orphan can be named at all. Do not
"simplify" it away.

Two requirements that are not negotiable, and fail loudly rather than quietly
degrading to a flat chat:

* The group must be a **supergroup with Topics enabled**. A basic group cannot
  hold topics at all, and Telegram will not convert one for us.
* The bot must be an **administrator with `can_manage_topics`**. Without it
  `createForumTopic` is refused.

**The spec stage talks through here.** Product hardens an ask by asking, and
every one of those questions terminates at a person — so the chat is where they
arrive. What the owner sees is the `[ASK]` line, which is the question in plain
language; the technical scope behind it is one `/why` away rather than in front
of every question. The round trip is: `/newstory` files an ask at `inbox/`,
product raises its questions into `review/product-<slug>.md`, `/questions`
lists them, `/answer <id>` settles one by its content-addressed id. Nothing
about which question is which is remembered between messages: the id is read
back out of the text, so a restart loses nothing.

Long polling, not a webhook. A webhook needs the factory to be publicly
routable and to keep a URL alive; `getUpdates` needs neither, and this box's
only public face is a tunnel serving a read-only board. Fewer doors.

Authorisation is a whitelist of numeric Telegram user ids. Anyone can find a
bot; `TELEGRAM_ALLOWED_USERS` decides who can drive the factory with it.
"""

from __future__ import annotations

import json
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable
from pathlib import Path
from typing import Any

# The module as well as the names: `api.thread` is a function and `thread` is a
# Telegram topic id in nearly every signature in this file, so importing the
# name would shadow it exactly where it is called. Reading it off the module
# also means `TASK_BUCKET` can be absent without this import failing.
from factory import api
from factory.api import (
    DEFAULT_DB_PATH,
    append_requirement,
    reassign,
    state,
    write_answer,
    write_ask,
)
from factory.floor import acceptance_file, criteria
from factory.intake import (
    add_requirements,
    create_story,
    create_task,
    set_description,
    story_state,
)
from factory.projects import create as create_project
from factory.projects import discover as discover_projects
from factory.projects import projects_root

__all__ = ["CONF_PATH", "LEDGER_PATH", "Bot", "read_conf"]

CONF_PATH = Path.home() / ".config" / "factory" / "telegram.env"

#: The topic ledger, beside the bot's config — not inside any project, because
#: its whole job is to outlive one. See the module docstring: Telegram cannot
#: list a forum's topics, so this file is the only record that a topic exists.
#:
#: `main()` is what puts this default into the config, not `Bot.__init__`. A Bot
#: built from a dict — every unit test — therefore has no ledger and cannot
#: write the operator's real one, and the only process that runs for real is the
#: one that reads the real config anyway.
LEDGER_PATH = CONF_PATH.parent / "topics.json"
CONF_LEDGER = "TELEGRAM_TOPIC_LEDGER"

API = "https://api.telegram.org/bot{token}/{method}"

#: Telegram accepts only these six for a topic icon. Any other integer is an
#: error, not a rounded-to-nearest colour.
ICON_COLOURS = [7322096, 16766590, 13338331, 9367192, 16749490, 16478047]

#: Telegram rejects a topic name over 128 characters, on create and on edit.
#: The archive prefix has to fit inside that budget, so renaming truncates.
TOPIC_NAME_MAX = 128

#: What a dead project's topic is renamed to before it is closed.
#:
#: Telegram has no topic nesting: there is no archive folder a topic can be
#: moved into, so "archived" can only be *said*, in the name. Closing it is
#: what actually files it away — the client groups closed topics apart from the
#: live ones and greys them — and closing is also why this is a rename rather
#: than a `deleteForumTopic`: a closed topic keeps its history, and that history
#: is everything the project's agents ever said about it.
ARCHIVED_PREFIX = "🗃 archived · "

#: How long `getUpdates` may hold the connection open. The HTTP timeout must
#: exceed it or every poll ends in a spurious read timeout.
POLL_SECONDS = 25
HTTP_TIMEOUT = POLL_SECONDS + 10

#: How often `run()` re-reads the disk to give a new project its topic and
#: archive a deleted one's. A poll holds the connection for POLL_SECONDS, so
#: the true cadence is the next poll boundary after this — roughly a minute.
#: The floor on how long a UI-created project waits for its topic is therefore
#: this; the ceiling is this plus one poll.
RECONCILE_SECONDS = 60

#: Telegram rejects a message over 4096 characters outright.
MAX_MESSAGE = 3800

_CARD_RE = re.compile(r"\b(?:CARD-)?(\d{4})\b")

#: A question id, as `api.question_id` writes it: `q` plus seven hex digits.
#: Matched in a command argument AND in the text of the message being replied
#: to, which is how an answer finds its question without the bot keeping a
#: message table that a restart would lose.
#:
#: It cannot collide with _CARD_RE: `\b(\d{4})\b` needs a non-word character
#: before the digits, and in `q89efc54` the `q` is a word character.
_QID_RE = re.compile(r"\bq[0-9a-f]{7}\b")

#: The two dispatchers, and what each one moves.
#:
#: Both are named because the failure that matters is one of them being dead:
#: with dispatch-spec.sh down, an ask sits in `inbox/` forever and product never
#: asks the questions this chat exists to deliver — and nothing anywhere says
#: so. "The factory is up" is not an answer when only half of it is.
DISPATCHERS: dict[str, str] = {
    "dispatch.sh": "runs the worker, QA and the merges",
    "dispatch-spec.sh": "runs product, the QA lead and the tech lead",
}

#: Where to read the process table. A directory rather than `pgrep`, so the
#: diagnostic runs no subprocess, and so a test can point it at a fake one.
PROC = Path("/proc")

#: Status -> which rollup bucket it counts in. `api.TASK_BUCKET` is the real
#: table and is used when it exists; this copy is the fallback for a checkout
#: where the board does not count yet, because a KeyError inside the one command
#: the owner uses to ask "where are we?" answers nothing at all.
_FALLBACK_BUCKET: dict[str, str] = {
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

BUCKET: dict[str, str] = getattr(api, "TASK_BUCKET", _FALLBACK_BUCKET)

#: The keys of the project rollup, in the order they are read. Listed so a
#: payload missing one reads as a zero instead of raising.
_PROJECT_KEYS = (
    "stories", "stories_done", "stories_pending", "stories_active",
    "stories_ready", "tasks", "tasks_done", "waiting_on_you", "percent",
)

_STORY_KEYS = ("tasks", "done", "in_flight", "waiting", "pending", "percent")

#: A bucket -> the mark a story in it carries. Four marks, because the rollup
#: has four buckets and a fifth symbol would be a judgement the board has not
#: made.
MARKS = {"done": "✅", "in_flight": "⚙", "waiting": "⏳", "pending": "◻"}

#: The control channel is **General**, the topic every forum already has.
#:
#: An "Admin" topic would have to be created, its id stored, and that id kept
#: in step with a group anyone can reorganise — a third thing to lose. General
#: cannot be deleted and needs no id: a message with no `message_thread_id`
#: lands there. The one thing it costs is that General is where the bot posts
#: when it does not know which project you mean, which is exactly what a
#: control channel is for.
ADMIN = None

#: Force-reply prompts are matched by their own text when the answer comes
#: back, so a half-finished flow survives a restart and there is no per-user
#: state to expire. Same trick the [CLARIFY] reply path uses.
NAME_PROMPT = "Name the new project"
DESC_PROMPT = "Describe the project"

#: Every intake prompt carries this tag, and the tag carries the whole context:
#: which project, which story, which step. The reply quotes the prompt, so the
#: bot recovers all of it from the message Telegram already hands back.
#:
#: The alternative is a per-user state machine in memory, which loses a
#: half-finished story to any restart and needs expiring. Here the **draft on
#: disk is the state** — the same rule the worker loop follows, where progress
#: lives in files and never in context.
#: `\S+` would swallow the closing `</code>` of the tag's own markup, and
#: would break on the first task title containing a space. Neither `<` nor a
#: space can appear in a field, so both are excluded and spaces are packed.
STEP_TAG = re.compile(
    r"#intake (?P<project>[^\s<]+) (?P<step>[^\s<]+)(?: (?P<arg>[^\s<]*))?"
)


def _pack(*parts: str) -> str:
    """Carry several fields through a tag that may contain no whitespace."""
    return "|".join(str(x).replace("|", "/").replace(" ", "+") for x in parts)


def _unpack(arg: str, count: int) -> list[str]:
    out = [x.replace("+", " ") for x in (arg or "").split("|")]
    return (out + [""] * count)[:count]

STEPS = {
    "title": (
        "New story — what is it called?",
        "One line. Example: <i>Password reset</i>",
    ),
    "description": (
        "What is this story for?",
        "A sentence or two. What breaks if it does not exist?",
    ),
    "requirements": (
        "Requirements — one per line.",
        ("Phrase each as <i>WHEN &lt;trigger&gt; THE SYSTEM SHALL "
         "&lt;observable behaviour&gt;</i>. I will number them."),
    ),
    "task": (
        "A task under this story — what is it called?",
        "One line, or send <b>done</b> if the story is complete.",
    ),
    "files": (
        "Which files may that task touch?",
        ("Comma separated. Example: <code>src/auth/reset.py, "
         "tests/unit/test_reset.py</code>\nSend <b>skip</b> to decide later."),
    ),
    "claims": (
        "Which requirements does that task satisfy?",
        "Comma separated, e.g. <code>REQ-011, REQ-012</code>. Send <b>none</b> if it is groundwork.",
    ),
    "criteria": (
        "Acceptance criteria for that task — one per line.",
        "Each one observable. These go in the task file the worker reads.",
    ),
    # The two steps of filing an ask. This is what /newstory does now: an ask
    # lands in inbox/ and product hardens it, which is the whole spec stage. The
    # six steps above write requirements/ and tasks/ directly and so skip it —
    # they are still reachable, under /draftstory, for when you mean to.
    "ask": (
        "What do you want?",
        ("In your own words, as much or as little as you like. Product reads "
         "this, comes back with questions, and writes the requirements from "
         "your answers — you are not writing the spec here, and it does not "
         "need a name: product names it once it knows what it is."),
    ),
}

#: Inline-keyboard payloads. Telegram caps callback_data at 64 bytes.
#:
#: The four words on these buttons are the only four this factory uses for
#: work: a **story** holds **tasks**, a task claims **requirements**, and a
#: requirement is proved by its **acceptance criteria**. Nothing is a "card",
#: an "issue" or a "ticket" anywhere a person reads.
MENU_MARKUP = {
    "inline_keyboard": [
        # Questions first. It is the only button where somebody is waiting on
        # you, and a menu whose top row is reading material teaches you to
        # scroll past the row that was not.
        [{"text": "❓ Questions", "callback_data": "questions"},
         {"text": "🧭 Where are we?", "callback_data": "where"}],
        [{"text": "➕ New project", "callback_data": "new"},
         {"text": "📁 Projects", "callback_data": "projects"}],
        [{"text": "📝 New story", "callback_data": "newstory"},
         {"text": "📖 Stories", "callback_data": "stories"}],
        [{"text": "📊 Progress", "callback_data": "progress"},
         {"text": "📋 Tasks", "callback_data": "tasks"}],
        [{"text": "✅ Requirements", "callback_data": "requirements"},
         {"text": "🧵 Topics", "callback_data": "topics"}],
        [{"text": "❔ Help", "callback_data": "help"}],
    ]
}

Transport = Callable[[str, dict[str, Any]], dict[str, Any]]


def read_conf(path: Path | None = None) -> dict[str, str]:
    """Parse `KEY=value` without executing it.

    A config file that gets sourced is a config file that can run anything —
    the same rule `lib/notify.sh` follows for the same secret.
    """
    p = path or CONF_PATH
    if not p.is_file():
        raise ValueError(f"no Telegram config at {p}")
    if p.stat().st_mode & 0o077:
        raise ValueError(f"{p} is group- or world-readable; chmod 600 it")
    out: dict[str, str] = {}
    for line in p.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        out[key.strip().removeprefix("export ").strip()] = value.strip().strip("\"'")
    return out


def https(token: str) -> Transport:
    """The real transport. Separated so every test runs without a network."""

    def call(method: str, params: dict[str, Any]) -> dict[str, Any]:
        data = urllib.parse.urlencode(
            {k: v for k, v in params.items() if v is not None}
        ).encode()
        req = urllib.request.Request(API.format(token=token, method=method), data=data)
        try:
            with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as exc:
            # Telegram puts the useful part in the body of a 4xx, not the status.
            try:
                return json.loads(exc.read())
            except Exception:  # noqa: BLE001
                return {"ok": False, "description": f"HTTP {exc.code}"}

    return call


def _num(raw: str) -> str | None:
    m = _CARD_RE.search(raw or "")
    return m.group(1) if m else None


#: A story slug, as `intake.slugify` writes one. Validated rather than trusted,
#: because the string is joined onto a path: `/progress ../../etc/shadow` must
#: find no file at all, not one outside the project.
_SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")


def _slug(raw: str) -> str | None:
    cleaned = (raw or "").strip().lower()
    return cleaned if _SLUG_RE.match(cleaned) else None


def _qid(raw: str) -> str | None:
    m = _QID_RE.search(raw or "")
    return m.group(0) if m else None


def _pack_messages(blocks: list[str], limit: int = MAX_MESSAGE) -> list[str]:
    """Pack blocks into as few messages as fit, never splitting one in half.

    `send` truncates at MAX_MESSAGE, and for a list of open questions that means
    the last ones silently vanish — the one failure a list of things waiting on
    you must not have. Packing on block boundaries loses nothing: a block is one
    question, and a question is either in a message or in the next one.
    """
    out: list[str] = []
    current = ""
    for block in blocks:
        if current and len(current) + len(block) + 2 > limit:
            out.append(current)
            current = block
        else:
            current = f"{current}\n\n{block}" if current else block
    if current:
        out.append(current)
    return out


def _short(text: str, limit: int) -> str:
    """Trim to a word, and say that it was trimmed.

    A confirmation quotes the question back so you can see which of nine was
    settled; cut mid-word with no mark it reads as a question the bot garbled.
    """
    text = " ".join(text.split())
    if len(text) <= limit:
        return text
    return text[:limit].rsplit(" ", 1)[0] + " …"


def _bar(percent: int) -> str:
    """Ten cells. A phone shows this in one glance and a number in two."""
    full = max(0, min(10, percent // 10))
    return "█" * full + "░" * (10 - full)


def _tally(tasks: list[dict[str, Any]]) -> dict[str, int]:
    """Count a story's tasks into the four buckets. The fallback path only.

    Used when a story carries no `progress` of its own — an older board, or a
    checkout mid-upgrade. Counting here is right where raising is not: the owner
    asked where the work is, and "not available" from a payload that contains
    every task and its status would be this file refusing to add up.
    """
    counts = dict.fromkeys(("done", "in_flight", "waiting", "pending"), 0)
    for task in tasks:
        counts[BUCKET.get(str(task.get("status") or "draft"), "pending")] += 1
    total = len(tasks)
    return {
        "tasks": total,
        **counts,
        # Floor, not round: 99% must mean "not finished". Same choice the board
        # makes, and the two must agree or the same story reads two ways.
        "percent": (counts["done"] * 100 // total) if total else 0,
    }


def story_tally(story: dict[str, Any]) -> dict[str, int]:
    """One story's progress: the board's own figure if it has one, else counted."""
    given = story.get("progress")
    if isinstance(given, dict) and "tasks" in given:
        return {k: int(given.get(k) or 0) for k in _STORY_KEYS}
    return _tally(story.get("tasks") or [])


def project_tally(data: dict[str, Any]) -> dict[str, int]:
    """The project rollup: `state()`'s own if it has one, else summed from stories.

    Every key is read with a default, so a payload from a board that publishes
    four of the nine still renders — and the missing ones read as zero rather
    than taking the whole message down with a KeyError.
    """
    given = data.get("project_progress")
    if isinstance(given, dict) and "tasks" in given:
        return {k: int(given.get(k) or 0) for k in _PROJECT_KEYS}

    stories = data.get("stories") or []
    tallies = [story_tally(s) for s in stories]
    tasks = sum(t["tasks"] for t in tallies)
    done = sum(t["done"] for t in tallies)
    return {
        "stories": len(stories),
        # "and at least one task" is the subtlety: `done == tasks` is vacuously
        # true of a story nobody has split yet, so without it a freshly specced
        # project reports every story done.
        "stories_done": sum(1 for t in tallies if t["tasks"] and t["done"] == t["tasks"]),
        "stories_pending": sum(1 for t in tallies if t["pending"] == t["tasks"]),
        "stories_active": sum(1 for t in tallies if t["in_flight"]),
        # Not derivable from the four buckets — `waiting` cannot tell a story
        # whose branch is complete from one with a blocked task. The board
        # publishes it; this fallback says nothing rather than guessing.
        "stories_ready": 0,
        "tasks": tasks,
        "tasks_done": done,
        "waiting_on_you": sum(t["waiting"] for t in tallies),
        "percent": (done * 100 // tasks) if tasks else 0,
    }


def _processes(proc: Path | None = None) -> list[str] | None:
    """Every process's argv, one string each. Reads /proc; starts nothing.

    A read rather than `pgrep`, because this is the one command the owner uses
    when the factory looks stuck, and a diagnostic that needs a subprocess is a
    diagnostic that can fail for a second reason.
    """
    root = Path(proc) if proc is not None else PROC
    if not root.is_dir():
        # None, not an empty list. "No process table here" and "nothing is
        # running" are different answers, and reporting the second for the first
        # would tell the owner the factory is dead whenever this box is not Linux.
        return None
    out: list[str] = []
    for entry in sorted(root.iterdir()):
        if not entry.name.isdigit():
            continue
        try:
            raw = (entry / "cmdline").read_bytes()
        except OSError:
            continue  # it exited between the listing and the read, or is not ours
        out.append(raw.replace(b"\0", b" ").decode("utf-8", "replace").strip())
    return out


def _is_running(cmdlines: list[str], script: str) -> bool:
    """Is a dispatcher itself running — not merely its launcher?

    `nohup ./scripts/dispatch.sh &` is started by a `bash -c …` whose argv names
    the script too, and that shell can be a leftover of a run that died. So a
    hit must be a process whose argv names the script as a word, with no `-c`:
    that is the dispatcher, and the launcher is not mistaken for it.
    """
    for cmd in cmdlines:
        parts = cmd.split()
        if "-c" in parts:
            continue
        if any(part.rsplit("/", 1)[-1] == script for part in parts):
            return True
    return False


class Bot:
    """Stateless apart from the update offset. Every fact is read from disk."""

    def __init__(self, repo: Path, conf: dict[str, str], transport: Transport) -> None:
        self.repo = Path(repo)
        self.conf = conf
        self.call = transport
        self.chat = conf.get("TELEGRAM_CHAT_ID", "")
        self.allowed = {
            u.strip() for u in conf.get("TELEGRAM_ALLOWED_USERS", "").split(",") if u.strip()
        }
        #: Where the topic ledger lives, or None for "do not keep one". Taken
        #: from the config rather than defaulted here so that a test — which
        #: builds its conf as a dict — cannot write the real file by omission.
        self.ledger: Path | None = Path(conf[CONF_LEDGER]) if conf.get(CONF_LEDGER) else None
        self.offset = 0
        #: Monotonic, so the reconcile cadence survives a clock step. Injected
        #: so a test can advance it instead of sleeping a minute.
        self.clock: Callable[[], float] = time.monotonic

    # --- plumbing ---------------------------------------------------------
    def send(self, text: str, thread: int | str | None = None,
             markup: dict[str, Any] | None = None) -> dict[str, Any]:
        if len(text) > MAX_MESSAGE:
            text = text[:MAX_MESSAGE] + "\n…truncated"
        return self.call(
            "sendMessage",
            {
                "chat_id": self.chat,
                "text": text,
                "message_thread_id": thread,
                "parse_mode": "HTML",
                "disable_web_page_preview": True,
                # Telegram takes reply_markup as a JSON string, not as form
                # fields — urlencoding the dict would send "[object Object]".
                "reply_markup": json.dumps(markup) if markup else None,
            },
        )

    def step(self, project: dict[str, Any], name: str, arg: str = "",
             note: str = "") -> None:
        """Ask the next question, tagged so the answer knows where it belongs."""
        title, hint = STEPS[name]
        tag = f"#intake {project['key']} {name}" + (f" {arg}" if arg else "")
        self.send(
            (f"{note}\n\n" if note else "")
            + f"<b>{title}</b>\n{hint}\n\n<code>{tag}</code>",
            self.topic_for(project),
            {"force_reply": True, "selective": True},
        )

    #: How many words of the ask become the filename it lands under.
    #: A derived name is a guess, so the confirmation always says which file it
    #: landed in — a guess you can see is correctable; a silent one is not.
    ASK_TITLE_WORDS = 8

    def ask_title(self, detail: str) -> str:
        """A filename for an ask, from the ask itself.

        Asking a person to name the thing before they have described it is a
        form field, not information: at that point the only one who knows what
        it should be called is product, and product has not read it yet. The
        inbox slug is a filename and nothing downstream reads meaning from it —
        product names the story when it writes the requirements.
        """
        words = " ".join(detail.split()).split()
        return " ".join(words[: self.ASK_TITLE_WORDS]) or "ask"

    def file_ask(self, project: dict[str, Any], detail: str) -> None:
        """Write an ask to `inbox/` and say where it went.

        The one place that does this, because there are two ways in — the
        `/newstory` prompt and free text in a project's topic — and the
        warning below is the kind of thing that gets fixed on one path only.
        """
        repo = Path(project["path"])
        path = write_ask(repo, self.ask_title(detail), detail)
        note = ""
        if (repo / "review" / f"product-{path.stem}.md").is_file():
            # Appending to an ask product has already read does nothing on its
            # own: dispatch-spec.sh skips an ask whose product-<slug> journal
            # exists, so it would sit there unread forever.
            note = ("\n\n⚠ Product has already been through this ask, so it "
                    "will not re-read it by itself. Answer its open "
                    "questions instead — /questions.")
        self.send(
            f"Filed <code>inbox/{path.name}</code>.{note}\n\n"
            "Product reads it next and comes back with questions before "
            "anything is written as a requirement. /questions shows them "
            "when they land.",
            self.topic_for(project),
        )

    def intake(self, message: dict[str, Any], quoted: str, text: str) -> bool:
        """Advance a story intake. Returns True if this message was one."""
        tag = STEP_TAG.search(quoted)
        if not tag:
            return False
        project = self._project(tag["project"])
        if not project:
            self.send(f"No project {tag['project']}.")
            return True
        repo = Path(project["path"])
        step, arg = tag["step"], tag["arg"] or ""
        lines = [ln.strip() for ln in text.splitlines() if ln.strip()]

        try:
            if step == "ask":
                # One step, not two. Asking for a short name first refused the
                # ask itself when it ran past 80 characters — "that is the whole
                # ask, not a name for it" — which turns saying what you want
                # into filling in a form. The name is the one piece of this
                # nobody needs from you: product names the story when it writes
                # the requirements, and until then the slug is a filename.
                self.file_ask(project, text)
            elif step == "title":
                path = create_story(repo, text)
                self.step(project, "description", path.stem,
                          f"Started <code>requirements/{path.name}</code>.")
            elif step == "description":
                set_description(repo, arg, text)
                self.step(project, "requirements", arg, "Noted.")
            elif step == "requirements":
                ids = add_requirements(repo, arg, lines)
                self.step(project, "task", arg, f"Added {', '.join(ids)}.")
            elif step == "task":
                arg = _unpack(arg, 1)[0]
                if text.strip().lower() in ("done", "/done"):
                    self.send(self.story_summary(project, arg), self.topic_for(project))
                else:
                    # The task file is created at the END, once its files,
                    # requirements and criteria are known — so a half-answered
                    # task never lands on disk as a task with no criteria.
                    self.step(project, "files", _pack(arg, text.strip()),
                              "Right. Two more questions about it.")
            elif step == "files":
                slug, title = _unpack(arg, 2)
                files = "" if text.strip().lower() == "skip" else text
                self.step(project, "claims", _pack(slug, title, files))
            elif step == "claims":
                slug, title, files = _unpack(arg, 3)
                claims = "" if text.strip().lower() == "none" else text
                # Checked here rather than at write time, so an unknown REQ is
                # refused at the question that was wrong instead of two
                # questions later, after you have typed the criteria.
                known = set(story_state(repo, slug)["requirements"])
                wanted = [c.strip().upper() for c in claims.split(",") if c.strip()]
                unknown = [c for c in wanted if c not in known]
                if unknown:
                    raise ValueError(
                        f"{', '.join(unknown)} is not a requirement of {slug}. "
                        f"It has: {', '.join(sorted(known)) or 'none yet'}"
                    )
                self.step(project, "criteria", _pack(slug, title, files, claims))
            elif step == "criteria":
                slug, title, files, claims = _unpack(arg, 4)
                path = create_task(
                    repo, slug, title,
                    claims=[c.strip().upper() for c in claims.split(",") if c.strip()],
                    files=[f.strip() for f in files.split(",") if f.strip()],
                    criteria=lines,
                )
                self.step(project, "task", slug,
                          f"Wrote <code>{path.relative_to(repo)}</code> "
                          f"with {len(lines)} acceptance criteria.")
            else:
                return False
        except (ValueError, OSError) as exc:
            # Re-ask rather than drop the intake. A refusal that ends the
            # conversation makes you start the whole story again.
            self.send(f"Refused: {exc}", self.topic_for(project))
            self.step(project, step, arg)
        return True

    def story_summary(self, project: dict[str, Any], slug: str) -> str:
        st = story_state(Path(project["path"]), slug)
        if not st["exists"]:
            return f"No story {slug}."
        missing = [
            r for r in st["requirements"]
            if not acceptance_file(Path(project["path"]), r)
        ]
        out = [
            f"<b>{st['title']}</b> — done.",
            f"<code>requirements/{slug}.md</code> · {len(st['requirements'])} requirement(s)",
            f"{len(st['tasks'])} task(s) under <code>tasks/{slug}/</code>",
        ]
        for task in st["tasks"]:
            out.append(f"  <code>{task['id']}</code> {Path(task['path']).stem[5:]}")
        if missing:
            out.append(
                f"\n⚠ No acceptance test yet for: {', '.join(missing)}\n"
                "<i>Until one exists the oracle cannot check that requirement. "
                "A stub that passes would be worse — gate 6 would count it as "
                "coverage.</i>"
            )
        return "\n".join(out)

    def ask_name(self) -> None:
        """Open the new-project flow in General, with the keyboard focused."""
        self.send(
            f"{NAME_PROMPT} — reply to this message with it.\n"
            "<i>Letters, digits, spaces, dots and dashes. Add the language and a git"
            " remote after the name if you want them:</i>\n"
            "<code>Acme Web</code>\n"
            "<code>Acme Web node</code>\n"
            "<code>Acme Web node https://github.com/you/acme</code>\n"
            "<i>Both optional — no remote keeps it local, which is all the factory"
            " needs.</i>",
            ADMIN,
            {"force_reply": True, "selective": True, "input_field_placeholder": "Acme Web"},
        )

    def new_project(self, name: str, thread: int | str | None = None) -> None:
        """Scaffold it, give it a topic, and say what actually exists now.

        `name` may carry the two optional extras, space separated, because a
        chat line is the only input surface here and a four-step conversation to
        set a language nobody changes is worse than a convention:

            Acme Web
            Acme Web node
            Acme Web node https://github.com/you/acme

        This passed neither, so a project created from chat was always python
        with no remote — the same gap the web dialog had, where the POST
        hardcoded type:"python". Two of the three arguments create() accepts
        were unreachable from either surface.
        """
        parts = name.split()
        kind, remote = "python", None
        # Taken from the END, so a project named "node" is still a name. Only a
        # trailing token that IS a known language counts as the language.
        if len(parts) > 1 and parts[-1].startswith(("https://", "git@")):
            remote = parts.pop()
        if len(parts) > 1 and parts[-1] in ("python", "node"):
            kind = parts.pop()
        name = " ".join(parts)
        proj = create_project(name, self_repo=self.repo, kind=kind, remote=remote)
        topic = self.topic_for(proj)
        made = sorted(
            d.name for d in Path(proj["path"]).iterdir()
            if d.is_dir() and not d.name.startswith(".")
        )
        # Scaffolding creates the tree as whoever runs this; the agents cannot
        # write to it until root applies the ownership matrix. `create` reports
        # whether that happened and this said nothing about it, so a project
        # the agents could not touch announced itself as ready and the failure
        # surfaced later as a worker that could not write src/. _adopt's own
        # docstring is the rule being broken: a project that looks created but
        # cannot be worked in is worse than one that says so.
        adopted = proj.get("adopted") or {}
        trouble = ""
        if not adopted.get("ok", False):
            trouble = f"\n\n⚠️ <b>Not staffed yet</b> — {adopted.get('detail') or 'see the log'}"
            if adopted.get("fix"):
                trouble += f"\nRun once, as a user with sudo:\n<code>{adopted['fix']}</code>"
            trouble += "\nThe scaffold is fine. Agents cannot write to it until this is done."
        if proj.get("warning"):
            trouble += f"\n\n⚠️ {proj['warning']}"
        self.send(
            f"Created <b>{proj['key']} · {proj['name']}</b>\n"
            f"<code>{proj['path']}</code>\n\n"
            f"Directories: {', '.join(made)}\n"
            f"Plus <code>factory.conf</code>, a baseline REQ-000 acceptance test and a "
            f"git repo on <code>main</code>.\n\n"
            + ("Its topic is open — talk to it there." if topic else
               "No topic yet; see the message above.")
            + trouble,
            thread,
        )
        if topic:
            self.send(
                f"<b>{proj['key']} · {proj['name']}</b>\n"
                f"This topic tracks {proj['name']}.",
                topic,
            )
            self.send(
                f"<b>{DESC_PROMPT}</b>\nA sentence or two: what is it for, and what "
                f"breaks if it does not exist? This becomes its brief.\n\n"
                f"<code>#project {proj['id']}</code>",
                topic,
                {"force_reply": True, "selective": True},
            )

    # --- topics -----------------------------------------------------------
    def topic_name(self, project: dict[str, Any]) -> str:
        """What the topic is called. Also what the ledger stores, see below."""
        return f"{project['key']} · {project['name']}"[:TOPIC_NAME_MAX]

    def _parse_ledger(self, text: str) -> tuple[str, dict[str, dict[str, Any]]]:
        """`(projects root, project id -> entry)`; `("", {})` if it is not a ledger.

        The root is stored and checked because the ids in here are *directory
        names under one projects root*. Point the bot at a different root and
        every project in the ledger looks deleted at once — which would archive
        every topic in the group on the next sweep. A changed root is a config
        change, not eleven deletions, so it stops the sweep instead.

        A wrong shape is returned, not raised: `json.loads` already raises for a
        truncated file and the caller does the same thing with both answers —
        the file cannot be used — so a second exception type would buy a second
        branch that behaves identically.
        """
        raw = json.loads(text)
        root = raw.get("root") if isinstance(raw, dict) else None
        topics = raw.get("topics") if isinstance(raw, dict) else None
        if not isinstance(root, str) or not root or not isinstance(topics, dict):
            return "", {}
        out: dict[str, dict[str, Any]] = {}
        for pid, entry in topics.items():
            # An entry with no usable topic id is not an entry. Dropped rather
            # than raised on: one bad line must not cost every other record.
            if isinstance(entry, dict) and isinstance(entry.get("topic"), int):
                out[str(pid)] = dict(entry)
        return root, out

    def read_ledger(self) -> dict[str, dict[str, Any]] | None:
        """Every topic we have made. `{}` for none yet, None for *do not touch*.

        The two empty answers are different and must not be merged: `{}` means
        there are no topics on record and a sweep may proceed, None means this
        file cannot be trusted and a sweep would be acting on no information —
        in which case it would read every project as deleted.
        """
        if self.ledger is None:
            return None
        try:
            text = self.ledger.read_text(encoding="utf-8")
        except FileNotFoundError:
            return {}
        except OSError as exc:
            print(f"cannot read the topic ledger at {self.ledger}: {exc}", flush=True)
            return None
        try:
            root, topics = self._parse_ledger(text)
        except ValueError as exc:  # truncated, or not JSON at all
            root, topics, why = "", {}, str(exc)
        else:
            why = "" if root else "it is not a topic ledger"
        if why:
            # Not overwritten in place. The entries we cannot parse are the only
            # record of the topics whose projects are already gone; writing a
            # fresh ledger on top of them orphans those topics permanently.
            # Moved aside so a person can still read it, and so the next write
            # starts clean rather than failing forever.
            aside = self.ledger.with_name(self.ledger.name + ".broken")
            print(f"topic ledger at {self.ledger} is unusable ({why}); "
                  f"moving it to {aside.name}", flush=True)
            try:
                self.ledger.replace(aside)
            except OSError as move:
                print(f"  and it could not be moved: {move}", flush=True)
                return None
            return {}
        if root != str(projects_root()):
            print(f"topic ledger at {self.ledger} was written for projects under {root}, "
                  f"but this process reads {projects_root()}; leaving it alone", flush=True)
            return None
        return topics

    def write_ledger(self, topics: dict[str, dict[str, Any]]) -> bool:
        """Replace the ledger atomically. False means it is not on disk."""
        if self.ledger is None:
            return False
        payload = {"root": str(projects_root()), "topics": topics}
        tmp = self.ledger.with_name(self.ledger.name + ".tmp")
        try:
            self.ledger.parent.mkdir(parents=True, exist_ok=True)
            tmp.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n",
                           encoding="utf-8")
            # Not a secret — no token in here — but it names every project, and
            # it shares a directory with the token, so it matches that mode.
            tmp.chmod(0o600)
            # Rename rather than write in place: a crash halfway through an
            # in-place write truncates the one record of every orphan.
            tmp.replace(self.ledger)
        except OSError as exc:
            print(f"could not write the topic ledger at {self.ledger}: {exc}", flush=True)
            return False
        return True

    def record_topic(self, project: dict[str, Any], thread: int) -> bool:
        """Note that this project owns this topic. False means it is not written.

        The name is stored beside the id because once the project directory is
        deleted there is nothing left to derive it from, and an archived topic
        called `None` tells the owner nothing about what it used to be.
        """
        ledger = self.read_ledger()
        if ledger is None:
            return False
        # Overwrites any archived entry for the same id: a project recreated
        # under an old slug gets a new topic, and the old one is already renamed
        # and closed, so there is nothing further to do about it.
        ledger[project["id"]] = {
            "topic": thread,
            "name": self.topic_name(project),
            "archived": False,
        }
        return self.write_ledger(ledger)

    def _conf_topic(self, conf_path: Path) -> int | None:
        """The id in the project's own conf, which is where everything else looks."""
        try:
            lines = conf_path.read_text(encoding="utf-8").splitlines()
        except OSError as exc:
            print(f"cannot read {conf_path}: {exc}", flush=True)
            return None
        for line in lines:
            if line.startswith("TELEGRAM_TOPIC_ID="):
                value = line.split("=", 1)[1].strip().strip("\"'")
                if value.isdigit():
                    return int(value)
        return None

    def _ledger_topic(self, project: dict[str, Any]) -> int | None:
        """The id in the ledger, ignoring archived entries.

        The fallback for one specific failure: the topic was created and
        ledgered, but the conf write did not land. Reading it here is what stops
        that from becoming a *second* topic for the same project with the
        history split across the two. Archived entries are skipped — that topic
        is closed and renamed, and a project with that id again is a new one.
        """
        entry = (self.read_ledger() or {}).get(project["id"])
        if entry and not entry.get("archived") and isinstance(entry.get("topic"), int):
            return int(entry["topic"])
        return None

    def stored_topic(self, project: dict[str, Any]) -> int | None:
        """The project's topic if anything already knows it — no call to Telegram."""
        conf = self._conf_topic(Path(project["path"]) / "factory.conf")
        return conf if conf is not None else self._ledger_topic(project)

    def _remember_topic(self, conf_path: Path, thread: int) -> bool:
        """Write the id into the project's conf. False means it did not land."""
        try:
            with conf_path.open("a", encoding="utf-8") as fh:
                fh.write(
                    "\n# The Telegram forum topic this project reports into. Assigned by\n"
                    "# Telegram, so it is stored rather than derived.\n"
                    f'TELEGRAM_TOPIC_ID="{thread}"\n'
                )
        except OSError as exc:
            # Not fatal, and not silent. The topic exists and is ledgered, so
            # `stored_topic` will find it again and this will be retried; a
            # raise here would take the whole sweep (and `run()`) down over a
            # permission on one project.
            print(f"could not store topic {thread} in {conf_path}: {exc}", flush=True)
            return False
        return True

    def topic_for(self, project: dict[str, Any]) -> int | None:
        """The project's forum topic, created on first use and then remembered.

        Stored in the project's `factory.conf` rather than derived: Telegram
        assigns the id, so there is nothing to re-derive it from. Losing it
        would mean a second topic with the same name and a split history.
        """
        conf_path = Path(project["path"]) / "factory.conf"
        known = self._conf_topic(conf_path)
        if known is not None:
            return known
        known = self._ledger_topic(project)
        if known is not None:
            # The ledger knows it and the conf does not, so the earlier conf
            # write failed. Retried here, because everything else in the factory
            # reads the conf and never the ledger.
            self._remember_topic(conf_path, known)
            return known

        colour = ICON_COLOURS[sum(map(ord, project["id"])) % len(ICON_COLOURS)]
        res = self.call(
            "createForumTopic",
            {
                "chat_id": self.chat,
                "name": self.topic_name(project),
                "icon_color": colour,
            },
        )
        if not res.get("ok"):
            # Say which of the two requirements is missing rather than "failed".
            why = str(res.get("description", "")).lower()
            # Rights first: "not enough rights to manage topics" contains both
            # words, and testing for the forum first would misreport it.
            if "rights" in why or "administrator" in why or "forbidden" in why:
                self.send(
                    "I need to be an administrator with the 'Manage topics' right "
                    "before I can make one."
                )
            elif "not a forum" in why or "topic" in why:
                self.send(
                    "This group is not a forum. Turn on Topics in the group settings "
                    "(Manage group → Topics), then say /topics again."
                )
            else:
                self.send(f"Could not create the topic: {res.get('description')}")
            return None

        thread = int(res["result"]["message_thread_id"])
        # Both, and the ledger first, because of what each failure costs. The
        # topic exists from here on whatever happens next; the only question is
        # what remembers it.
        #
        # * Ledger written, conf write fails: `_ledger_topic` finds it on the
        #   next call and retries the conf. Self-healing, and no second topic.
        # * Conf written, ledger write fails: the conf is written anyway. Not
        #   writing it would guarantee a duplicate topic on the very next call —
        #   a split history, which is worse than an unledgered topic — and
        #   `reconcile_topics` backfills the entry from the conf on the next
        #   sweep. The one case that is then unrecoverable is the project being
        #   deleted between now and that sweep: its topic becomes an orphan
        #   nothing can name, which is the hole the ledger exists to close. So
        #   it is said out loud rather than returned quietly.
        if self.ledger is not None and not self.record_topic(project, thread):
            print(f"topic {thread} is not in the ledger; if {project['id']} is deleted "
                  "before the next sweep, its topic cannot be found again", flush=True)
        self._remember_topic(conf_path, thread)
        return thread

    def archive_topic(self, project_id: str, entry: dict[str, Any]) -> bool:
        """Rename a dead project's topic so it reads as archived, then close it.

        Deliberately not `deleteForumTopic`, which does exist and would be one
        call: a closed topic keeps its messages, and those messages are the only
        surviving record of what that project's agents said once the directory
        is gone. "Removed or moved to archived" has a recoverable reading and an
        unrecoverable one; this takes the recoverable one.

        Returns whether the entry may be marked archived — i.e. whether there is
        nothing left to do on the next sweep.
        """
        topic = int(entry["topic"])
        name = str(entry.get("name") or project_id)
        # Checked rather than assumed: a rename that landed and a close that did
        # not brings us back here, and the prefix must not stack up.
        if not name.startswith(ARCHIVED_PREFIX):
            name = f"{ARCHIVED_PREFIX}{name}"
        res = self.call("editForumTopic", {
            "chat_id": self.chat,
            "message_thread_id": topic,
            "name": name[:TOPIC_NAME_MAX],
        })
        if not res.get("ok"):
            why = str(res.get("description", ""))
            print(f"could not rename topic {topic} ({project_id}): {why}", flush=True)
            # "message thread not found" is terminal, not transient: someone
            # deleted the topic in the client, so there is nothing left to
            # archive. Marked done, or this retries on every startup forever —
            # the per-project-per-restart wasted call this flag exists to avoid.
            return "not found" in why.lower()
        res = self.call("closeForumTopic", {
            "chat_id": self.chat,
            "message_thread_id": topic,
        })
        if not res.get("ok"):
            # Renamed but still open: left unmarked on purpose, so the next
            # sweep retries the close. The rename above is idempotent.
            print(f"renamed topic {topic} ({project_id}) but could not close it: "
                  f"{res.get('description')}", flush=True)
            return False
        return True

    def reconcile_topics(self) -> list[str]:
        """Make the forum match the disk: a topic per project, and no more.

        Run at startup and from `/topics`, and not from whatever creates a
        project, because the web board creates projects too and must not grow a
        dependency on a chat service to do it. Reconciliation needs no
        cooperation from any creator: a project *is* a directory with a
        `factory.conf`, so the difference between the disk and the ledger is the
        whole of the work, whoever made it.

        Best-effort in every branch and never fatal. A bot that refuses to start
        because `createForumTopic` was refused once is worse than a bot with a
        missing topic — but every skipped step says why, out loud, because a
        silent sweep that did nothing looks exactly like a sweep with nothing
        to do.
        """
        lines: list[str] = []
        ledger = self.read_ledger()
        if ledger is None:
            # No record, so no orphan can be identified and every project would
            # look new. Creating topics from here would duplicate the lot.
            where = self.ledger or "nowhere"
            print(f"no usable topic ledger ({where}); not reconciling topics", flush=True)
            return ["No usable topic ledger — see the log."]

        try:
            found = self.projects()
        except OSError as exc:
            # Cannot read the projects root. Distinct from reading it and
            # finding nothing, which is handled below; here we know nothing at
            # all, so nothing may be archived on the strength of it.
            print(f"cannot list the projects: {exc}", flush=True)
            return ["Cannot list the projects — see the log."]
        dirty = False
        for project in found:
            pid = project["id"]
            try:
                thread = self.stored_topic(project)
                if thread is None:
                    thread = self.topic_for(project)
                    if thread is None:
                        # topic_for has already said which of the two
                        # requirements is missing, in the chat.
                        lines.append(f"{project['key']} — no topic yet")
                        continue
                    lines.append(f"{project['key']} → new topic {thread}")
                    self.send(f"<b>{self.topic_name(project)}</b>\nThis topic tracks "
                              f"{project['name']}. Try /tasks.", thread)
            except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
                # One project's bad conf or one refused call must not cost the
                # other projects their topics, nor stop the bot booting.
                print(f"could not give {pid} a topic: {exc}", flush=True)
                lines.append(f"{project['key']} — failed, see the log")
                continue
            entry = {"topic": thread, "name": self.topic_name(project), "archived": False}
            if ledger.get(pid) != entry:
                # Covers the backfill: a topic created before this ledger
                # existed, or one whose ledger write failed, is on record from
                # here — which is what makes it detectable once it is orphaned.
                ledger[pid] = entry
                dirty = True

        if not found:
            # Every project vanishing at once is a discovery failure — an
            # unmounted disk, a wrong root — not N deletions, and archiving on
            # that reading would close every topic in the group.
            print("no projects discovered; archiving nothing", flush=True)
            lines.append("No projects discovered — nothing archived.")
        else:
            live = {p["id"] for p in found}
            # Two projects CAN point at one topic — copy a project directory and
            # the copy inherits its `TELEGRAM_TOPIC_ID`; both of this box's
            # projects are in exactly that state (topic 78). Deleting one of
            # them would otherwise close the topic the other is still talking
            # in, so the id is checked and not just the project.
            claimed = {t for t in (self.stored_topic(p) for p in found) if t is not None}
            for pid, entry in sorted(ledger.items()):
                if pid in live or entry.get("archived"):
                    continue
                if entry["topic"] in claimed:
                    # Not marked archived, because it is not: the entry is left
                    # to be swept once nothing live claims the topic. The check
                    # costs no API call, so repeating it every sweep is free.
                    print(f"topic {entry['topic']} is still claimed by a live project; "
                          f"not archiving it for {pid}", flush=True)
                    continue
                try:
                    done = self.archive_topic(pid, entry)
                except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
                    print(f"could not archive the topic for {pid}: {exc}", flush=True)
                    continue
                if done:
                    # Kept, not deleted: dropping the entry would make the same
                    # topic look orphaned again on the next sweep, and it would
                    # be renamed and closed once per startup forever.
                    entry["archived"] = True
                    dirty = True
                    lines.append(f"{pid} is gone → topic {entry['topic']} archived")

        if dirty:
            self.write_ledger(ledger)
        return lines

    def projects(self) -> list[dict[str, Any]]:
        return discover_projects(self.repo)

    def _project(self, key_or_id: str | None) -> dict[str, Any] | None:
        found = self.projects()
        if not key_or_id:
            return next((p for p in found if p["self"]), found[0] if found else None)
        want = key_or_id.strip().lower()
        return next(
            (p for p in found if want in (p["id"].lower(), p["key"].lower())), None
        )

    def _project_for_thread(self, thread: int | None) -> dict[str, Any] | None:
        """Which project a message in this topic belongs to."""
        if thread is None:
            return None
        for proj in self.projects():
            conf = Path(proj["path"]) / "factory.conf"
            if conf.is_file() and f'TELEGRAM_TOPIC_ID="{thread}"' in conf.read_text(
                encoding="utf-8"
            ):
                return proj
        return None

    # --- reading the board ------------------------------------------------
    def _board(self, project: dict[str, Any]) -> dict[str, Any]:
        path = Path(project["path"])
        return state(path, path / DEFAULT_DB_PATH)

    def cmd_tasks(self, project: dict[str, Any]) -> str:
        data = self._board(project)
        lines = [f"<b>{project['key']} · {project['name']}</b>"]
        total = 0
        for story in data.get("stories", []):
            tasks = story.get("tasks", [])
            if not tasks:
                continue
            lines.append(f"\n<b>{story.get('title') or story['slug']}</b>")
            for t in tasks:
                total += 1
                lines.append(
                    f"  <code>{t['id']}</code> {t.get('title', '')} — "
                    f"{t.get('status')} · {t.get('assignee') or 'unassigned'}"
                )
        orphans = data.get("orphan_tasks", [])
        if orphans:
            lines.append("\n<b>⚠ No story</b> <i>(no requirements file)</i>")
            for t in orphans:
                total += 1
                lines.append(
                    f"  <code>{t['id']}</code> {t.get('title', '')} — "
                    f"wants story <code>{t.get('story', '?')}</code>"
                )
        if not total:
            lines.append("\nNo tasks yet.")
        return "\n".join(lines)

    def criteria_for(self, project: dict[str, Any], req_id: str) -> list[str]:
        """The acceptance criteria for one requirement.

        Read from that requirement's acceptance test, one criterion per test
        function, because the handbook requires exactly that correspondence.
        Prose in the task file describes them; the test file enumerates them,
        and only one of the two can be counted.
        """
        return criteria(acceptance_file(Path(project["path"]), req_id))

    def cmd_stories(self, project: dict[str, Any]) -> str:
        data = self._board(project)
        lines = [f"<b>{project['key']} · {project['name']}</b> — stories"]
        for story in data.get("stories", []):
            tasks = story.get("tasks", [])
            reqs = story.get("requirements", [])
            lines.append(
                f"\n<b>{story.get('title') or story['slug']}</b>"
                f"\n  <code>{story['slug']}</code>"
                f"\n  {len(tasks)} task(s), {len(reqs)} requirement(s)"
            )
        if len(lines) == 1:
            lines.append("\nNo stories yet.")
        return "\n".join(lines)

    def cmd_requirements(self, project: dict[str, Any]) -> str:
        data = self._board(project)
        lines = [f"<b>{project['key']} · {project['name']}</b> — requirements"]
        for story in data.get("stories", []):
            for req in story.get("requirements", []):
                rid = req["id"] if isinstance(req, dict) else str(req)
                crits = self.criteria_for(project, rid)
                lines.append(f"\n<b>{rid}</b> — {story.get('title') or story['slug']}")
                if crits:
                    lines.extend(f"  ✓ {c}" for c in crits)
                else:
                    lines.append("  <i>no acceptance test yet</i>")
        if len(lines) == 1:
            lines.append("\nNo requirements yet.")
        return "\n".join(lines)

    def _all_tasks(self, data: dict[str, Any]) -> list[tuple[dict[str, Any], dict[str, Any]]]:
        """Every task with the story it belongs to, orphans included.

        A task whose `story:` names no `requirements/<slug>.md` is an orphan.
        Leaving those out of the listing makes a real, broken task invisible —
        so they are shown, and labelled as having no story.
        """
        pairs = [
            (story, task)
            for story in data.get("stories", [])
            for task in story.get("tasks", [])
        ]
        pairs += [({"slug": t.get("story", "?"), "title": None, "orphan": True}, t)
                  for t in data.get("orphan_tasks", [])]
        return pairs

    def cmd_task(self, project: dict[str, Any], task: str) -> str:
        data = self._board(project)
        for story, t in self._all_tasks(data):
            if str(t.get("id")) == task:
                reqs = t.get("claims") or []
                where = (story.get("title") or story["slug"]) + (
                    " ⚠ no requirements file — this task has no story"
                    if story.get("orphan") else ""
                )
                out = [
                    f"<b>{project['key']}-{task}</b> {t.get('title', '')}",
                    f"story: {where}",
                    f"status: {t.get('status')}",
                    f"assignee: {t.get('assignee') or 'unassigned'}",
                    f"requirements: {', '.join(reqs) or '—'}",
                    f"review cycles: {t.get('review_cycles') or 0}",
                    f"branch: {t.get('branch') or '—'}",
                ]
                for rid in reqs:
                    crits = self.criteria_for(project, rid)
                    out.append(f"\n<b>{rid}</b> acceptance criteria")
                    if crits:
                        # No tick or cross: the factory records whether the
                        # test exists and whether the task merged, not a
                        # per-criterion result. A tick here would be invented.
                        out.extend(f"  • {c}" for c in crits)
                    else:
                        out.append("  <i>no acceptance test yet</i>")
                return "\n".join(out)
        return f"No task {task} in {project['key']}."

    def cmd_projects(self) -> str:
        lines = ["<b>Projects</b>"]
        for p in self.projects():
            mark = " (this factory)" if p["self"] else ""
            lines.append(
                f"  <code>{p['key']}</code> {p['name']}{mark} — "
                f"{p['tasks']} tasks, {p['requirements']} requirements"
            )
        return "\n".join(lines)

    # --- questions --------------------------------------------------------
    def _label(self, project: dict[str, Any]) -> str:
        return f"{project['key']} · {project['name']}"

    def _questions_in(self, repo: Path, target: str, *, where: str,
                      kind: str) -> list[dict[str, Any]]:
        """The unanswered questions in one journal, read by `api.thread`.

        That parser, and not a second one: it is what the board and the office
        already read these files with, it knows that an indented line continues
        the question above it, and it is where an `[ASK]` line becomes the
        question's plain-language form. A private copy here would be a second
        answer about the same bytes, and the one nobody tested against a real
        `review/product-<slug>.md`.

        A question `api.thread` reports as settled is left out — being answered
        is what settles a question, and that judgement belongs in one place.
        """
        found: list[dict[str, Any]] = []
        for entry in api.thread(repo, target):
            # api._DECIDES is the one definition of "waits for a person".
            # This used to repeat it as a literal tuple and the two drifted:
            # api gained ASK and this did not, so an escalated question existed,
            # notified, and never appeared in /questions.
            if entry["kind"] not in api._DECIDES or entry.get("settled"):
                continue
            qid = str(entry.get("id") or "")
            if not qid:
                continue
            found.append({
                "id": qid,
                "target": target,
                "kind": kind,
                "where": where,
                # The [ASK] line — the question in plain language. The technical
                # text is the fallback and never the first choice: that one is
                # written for whoever edits the code, and a wall of file paths is
                # how a question goes unanswered for a week.
                "ask": entry.get("ask") or entry.get("text") or "",
                "asked": entry.get("text") or "",
                "detail": entry.get("detail") or "",
            })
        return found

    def questions(self, project: dict[str, Any]) -> list[dict[str, Any]]:
        """Every unanswered question in one project. Product's stories first."""
        repo = Path(project["path"])
        review = repo / "review"
        if not review.is_dir():
            return []
        out: list[dict[str, Any]] = []

        for path in sorted(review.glob("product-*.md")):
            slug = path.stem[len("product-"):]
            # `review/product-0005.md` is product's hand-off journal on a TASK,
            # not a story — and `api.thread` keys on digits, so asking it for
            # "0005" would silently return the WORKER's thread out of
            # review/0005.md: somebody else's question, filed under product.
            # The numbered journals are read below, under their own number.
            if slug.isdigit():
                continue
            kind = "story" if (repo / "requirements" / f"{slug}.md").is_file() else "ask"
            out += self._questions_in(repo, slug, where=slug.replace("-", " "), kind=kind)

        for path in sorted(review.glob("[0-9]*.md")):
            out += self._questions_in(repo, path.stem, where=f"task {path.stem}",
                                      kind="task")
        return out

    def find_question(self, qid: str) -> tuple[dict[str, Any], dict[str, Any]] | None:
        """Which project and which question an id names. Searched, never stored."""
        for project in self.projects():
            for question in self.questions(project):
                if question["id"] == qid:
                    return project, question
        return None

    def cmd_questions(self, only: dict[str, Any] | None = None) -> list[str]:
        """Open questions, as few messages as they fit in.

        Grouped by what they are about, because product raises a whole round at
        once: nine questions under one heading reads as one piece of work, and
        nine headings reads as nine.
        """
        projects = [only] if only else self.projects()
        groups: list[tuple[dict[str, Any], str, list[dict[str, Any]]]] = []
        total = 0
        for project in projects:
            by_target: dict[str, list[dict[str, Any]]] = {}
            for question in self.questions(project):
                by_target.setdefault(question["target"], []).append(question)
                total += 1
            groups += [(project, t, qs) for t, qs in by_target.items()]

        if not total:
            where = f" in {only['key']}" if only else ""
            return [f"No open questions{where}. Nothing is waiting on you."]

        blocks = [f"<b>{total} question{'s' if total != 1 else ''} waiting on you</b>"]
        for project, _target, qs in groups:
            first = qs[0]
            if first["kind"] == "task":
                head = f"<b>A question on {first['where']}</b>"
            else:
                head = f"<b>Product is asking about “{first['where']}”</b>"
            note = {
                "ask": "an ask, not a story yet",
                "story": "a story",
                "task": "raised on the floor",
            }[first["kind"]]
            blocks.append(
                f"{head}\n{self._label(project)} · {note} · "
                f"{len(qs)} question{'s' if len(qs) != 1 else ''}"
            )
            for n, q in enumerate(qs, 1):
                blocks.append(f"{n}. <code>{q['id']}</code>\n{q['ask']}")

        blocks.append(
            "<i>To settle one:</i>\n"
            f"<code>/answer {groups[0][2][0]['id']} your answer here</code>\n"
            f"<code>/why {groups[0][2][0]['id']}</code> — the detail behind it, "
            "files and all"
        )
        return _pack_messages(blocks)

    def cmd_why(self, qid: str) -> str:
        """One question in full: the plain words, product's words, the evidence.

        The detail is here and not in the listing on purpose. The technical scope
        is the part that makes a question unanswerable on a phone, and it is also
        the part you occasionally need — so it is one command away rather than in
        front of every question you did not ask about.
        """
        found = self.find_question(qid)
        if not found:
            return (f"No open question <code>{qid}</code>. /questions lists the ones "
                    "that are open.")
        project, q = found
        out = [
            f"<b>{qid}</b> — {q['where']}\n{self._label(project)}",
            f"<b>The question</b>\n{q['ask']}",
        ]
        if q["asked"] and q["asked"] != q["ask"]:
            out.append(f"<b>As product put it</b>\n{q['asked']}")
        if q["detail"]:
            out.append(f"<b>Why it came up</b>\n{q['detail']}")
        out.append(f"<i>Answer it:</i> <code>/answer {qid} …</code>")
        return "\n\n".join(out)

    def answer_question(self, qid: str, text: str) -> str:
        """Settle one question by its id, wherever it was raised.

        The id carries the project and the story with it, so this works from
        General as well as from a project's own topic — and the confirmation
        quotes the question back, because an answer that lands on the wrong one
        of nine is worse than no answer and must not be silent.
        """
        found = self.find_question(qid)
        if not found:
            return (f"No open question <code>{qid}</code>. /questions lists the ones "
                    "that are open.")
        project, q = found
        write_answer(Path(project["path"]), q["target"], text, question=qid)
        return (f"Answered, on {self._label(project)} · {q['where']}:\n"
                f"<i>{_short(q['ask'], 300)}</i>")

    # --- progress ---------------------------------------------------------
    def _mark(self, tally: dict[str, int]) -> str:
        """One mark per story, so a list of twelve reads without being read.

        Strict precedence, not a score: a story with one task in flight is a
        story that is moving, whatever the other eleven are doing.
        """
        if tally["tasks"] and tally["done"] == tally["tasks"]:
            return MARKS["done"]
        if tally["in_flight"]:
            return MARKS["in_flight"]
        if tally["waiting"]:
            return MARKS["waiting"]
        return MARKS["pending"]

    def _asks_not_yet_stories(self, project: dict[str, Any]) -> list[str]:
        """Asks in `inbox/` with no story written for them yet.

        Shown, because the spec stage is where a project spends its first days
        and a progress message that counts only stories reports a project nobody
        has specced yet as empty — which is exactly the state the owner most
        needs to tell apart from nothing happening.
        """
        repo = Path(project["path"])
        inbox = repo / "inbox"
        if not inbox.is_dir():
            return []
        open_now: dict[str, int] = {}
        for question in self.questions(project):
            open_now[question["target"]] = open_now.get(question["target"], 0) + 1
        out = []
        for path in sorted(inbox.glob("*.md")):
            slug = path.stem
            if (repo / "requirements" / f"{slug}.md").is_file():
                continue
            waiting = open_now.get(slug, 0)
            tail = (f"{waiting} question{'s' if waiting != 1 else ''} for you"
                    if waiting else "with product")
            out.append(f"  ✍ <code>{slug}</code> — {tail}")
        return out

    def projects_with_story(self, slug: str) -> list[dict[str, Any]]:
        """Which projects hold a story or an ask by this name.

        A slug is typed without a project — "/progress cache-search-results" is
        what the owner actually sends — so the project is found rather than
        demanded. Asked across every project because the answer "no such story"
        from the wrong project is the one reply that teaches you not to ask.
        """
        out = []
        for project in self.projects():
            base = Path(project["path"])
            if ((base / "requirements" / f"{slug}.md").is_file()
                    or (base / "inbox" / f"{slug}.md").is_file()):
                out.append(project)
        return out

    def cmd_progress(self, project: dict[str, Any]) -> str:
        data = self._board(project)
        roll = project_tally(data)
        waiting = len(self.questions(project))
        lines = [
            f"<b>{self._label(project)}</b>",
            (f"{_bar(roll['percent'])} {roll['percent']}% — "
             f"{roll['tasks_done']} of {roll['tasks']} task(s) done"),
            (f"Stories: {roll['stories_done']} done · {roll['stories_active']} running"
             f" · {roll['stories_pending']} not started"),
        ]
        if roll["stories_ready"]:
            lines.append(f"✅ {roll['stories_ready']} story branch(es) finished, "
                         "waiting for you to merge")
        if roll["waiting_on_you"]:
            lines.append(f"⏳ {roll['waiting_on_you']} task(s) waiting on you")
        if waiting:
            # ABOVE the percentage, not below it. This line already existed but
            # sat under the progress bar and the story counts, so a project
            # reading "0% - 0 of 26 done" looked merely slow rather than
            # blocked on a decision. The owner asked how they were supposed to
            # know a question was waiting; it was on screen, in fourth place.
            lines.insert(1, f"❓ <b>{waiting} question"
                            f"{'s' if waiting != 1 else ''} waiting on you</b>"
                            " — /questions")

        stories = data.get("stories") or []
        if stories:
            lines.append("")
            for story in stories:
                tally = story_tally(story)
                lines.append(
                    f"  {self._mark(tally)} <code>{story['slug']}</code> — "
                    f"{tally['done']}/{tally['tasks']} task(s)"
                )
        asks = self._asks_not_yet_stories(project)
        if asks:
            lines.append("\n<b>Not a story yet</b>")
            lines += asks
        if not stories and not asks:
            lines.append("\nNothing here yet. /newstory starts one.")
        lines.append("\n<i>One story: /progress &lt;story-slug&gt;</i>")
        return "\n".join(lines)

    def cmd_story_progress(self, project: dict[str, Any], slug: str) -> str:
        data = self._board(project)
        for story in data.get("stories") or []:
            if story.get("slug") != slug:
                continue
            tally = story_tally(story)
            out = [
                f"<b>{story.get('title') or slug}</b> — {self._label(project)}",
                (f"{_bar(tally['percent'])} {tally['percent']}% — "
                 f"{tally['done']} of {tally['tasks']} task(s) done"),
                (f"{tally['in_flight']} with an agent · {tally['waiting']} with you"
                 f" · {tally['pending']} not started"),
            ]
            for task in story.get("tasks") or []:
                out.append(
                    f"  <code>{task['id']}</code> {task.get('title', '')} — "
                    f"{task.get('status')} · {task.get('assignee') or 'unassigned'}"
                )
            if not story.get("tasks"):
                out.append("\n<i>No tasks yet — the tech lead splits the story "
                           "once the QA lead has passed it.</i>")
            return "\n".join(out)

        # An ask is not a story and has no tasks, but it is the thing most likely
        # to be asked about by name while the spec stage is running — so say
        # where it actually is rather than "no such story".
        if (Path(project["path"]) / "inbox" / f"{slug}.md").is_file():
            waiting = [q for q in self.questions(project) if q["target"] == slug]
            tail = (f"{len(waiting)} question(s) waiting on you — /questions"
                    if waiting else "product has it")
            return (f"<b>{slug.replace('-', ' ')}</b> — {self._label(project)}\n"
                    f"An ask, not a story yet: {tail}")
        return f"No story <code>{slug}</code> in {project['key']}."

    # --- where are we -----------------------------------------------------
    def dispatchers(self, proc: Path | None = None) -> dict[str, bool] | None:
        """Which dispatchers are up. None when there is no process table to read."""
        cmdlines = _processes(proc)
        if cmdlines is None:
            return None
        return {name: _is_running(cmdlines, name) for name in DISPATCHERS}

    def cmd_whoami(self, user: str = "", proc: Path | None = None) -> str:
        """One message that answers "where are we?".

        Every project, both dispatchers, every open question and everything else
        waiting on the owner. One message rather than four commands, because the
        question is always asked in one.
        """
        lines = [f"<b>Where we are</b>\nYou are <code>{user or 'unknown'}</code>"
                 + (" — authorised." if not self.allowed or user in self.allowed
                    else " — <b>not</b> authorised.")]

        questions: list[tuple[dict[str, Any], dict[str, Any]]] = []
        # One board build per project, reused below. Two would be two scans of
        # the same git repo for one message.
        tasks_waiting = 0
        lines.append("\n<b>Projects</b>")
        for project in self.projects():
            roll = project_tally(self._board(project))
            tasks_waiting += roll["waiting_on_you"]
            questions += [(project, q) for q in self.questions(project)]
            lines.append(
                f"  <code>{project['key']}</code> {project['name']} — "
                f"{roll['percent']}% · {roll['tasks_done']}/{roll['tasks']} task(s) · "
                f"{roll['stories']} stor{'y' if roll['stories'] == 1 else 'ies'}"
            )

        lines.append("\n<b>Dispatchers</b>")
        running = self.dispatchers(proc)
        if running is None:
            lines.append("  <i>cannot tell from here — no process table to read</i>")
        else:
            for name, what in DISPATCHERS.items():
                lines.append(
                    f"  {'✅' if running[name] else '❌'} <code>{name}</code> — {what}"
                    + ("" if running[name] else "\n     <i>nothing will move on "
                                                "its own until this is started</i>")
                )

        lines.append("\n<b>Waiting on you</b>")
        if questions:
            by_where: dict[str, int] = {}
            for project, question in questions:
                key = f"{project['key']} · {question['where']}"
                by_where[key] = by_where.get(key, 0) + 1
            for where, count in by_where.items():
                lines.append(f"  ❓ {count} question{'s' if count != 1 else ''}"
                             f" on {where}")
            lines.append("  <i>/questions shows them, /answer settles one</i>")
        if tasks_waiting:
            lines.append(f"  ⏳ {tasks_waiting} task(s) reviewed or blocked — /tasks")
        if not questions and not tasks_waiting:
            lines.append("  Nothing. The factory has everything it needs.")
        return "\n".join(lines)

    # --- the loop ---------------------------------------------------------
    def handle(self, message: dict[str, Any]) -> None:
        user = str((message.get("from") or {}).get("id", ""))
        thread = message.get("message_thread_id")
        text = (message.get("text") or "").strip()
        if not text:
            return

        if self.allowed and user not in self.allowed:
            # Named, so an authorised person can add the id if it is theirs.
            self.send(f"Not authorised (your id is {user}).", thread)
            return

        here = self._project_for_thread(thread)

        # A reply to one of the bot's own [CLARIFY] posts is the answer to it.
        # The card is read back out of the quoted text, so the bot keeps no
        # message table that could go stale or be lost on restart.
        reply = message.get("reply_to_message") or {}
        quoted = reply.get("text") or ""

        if self.intake(message, quoted, text):
            return

        if DESC_PROMPT in quoted and not text.startswith("/"):
            slug = quoted.rsplit("#project ", 1)[-1].split()[0] if "#project " in quoted else ""
            proj = self._project(slug)
            if proj:
                conf = Path(proj["path"]) / "factory.conf"
                desc = " ".join(text.split())
                with conf.open("a", encoding="utf-8") as fh:
                    fh.write(f'PROJECT_DESCRIPTION="{desc}"\n')
                (Path(proj["path"]) / "docs").mkdir(exist_ok=True)
                (Path(proj["path"]) / "docs" / "project-brief.md").write_text(
                    f"# {proj['name']}\n\n{desc}\n", encoding="utf-8"
                )
                self.send(
                    "Noted, and written to <code>docs/project-brief.md</code>.\n"
                    "Start a story with /newstory.",
                    self.topic_for(proj),
                )
            return

        # A reply to the name prompt finishes the new-project flow.
        if NAME_PROMPT in quoted and not text.startswith("/"):
            try:
                self.new_project(text, thread)
            except (ValueError, OSError) as exc:
                self.send(f"Refused: {exc}", thread)
                self.ask_name()
            return

        # A reply to a question the bot posted settles that question. The id is
        # read back out of the quoted text, so nothing is remembered between
        # messages — and only when the quoted message holds exactly ONE id,
        # because a reply to the whole /questions list cannot say which of nine
        # it answers, and guessing the first would file the answer under the
        # wrong question silently.
        if not text.startswith("/") and _QID_RE.search(quoted):
            ids = sorted(set(_QID_RE.findall(quoted)))
            if len(ids) == 1:
                # Guarded here because this branch runs BEFORE the command
                # dispatch's try: a refused write would otherwise leave the poll
                # loop, and a ValueError would end the process entirely.
                try:
                    self.send(self.answer_question(ids[0], text), thread)
                except (ValueError, OSError) as exc:
                    self.send(f"Refused: {exc}", thread)
            else:
                self.send(
                    f"That message holds {len(ids)} questions, so a reply cannot "
                    "say which one this answers. Send "
                    "<code>/answer &lt;id&gt; your answer</code> instead.",
                    thread,
                )
            return

        if not text.startswith("/") and "CLARIFY" in quoted:
            task = _num(quoted)
            proj = here or self._project(None)
            if task and proj:
                write_answer(Path(proj["path"]), task, text)
                self.send(f"Answered task {proj['key']}-{task}.", thread)
                return

        if not text.startswith("/"):
            # Free text inside a project's topic is a brief for that project.
            #
            # While the bot ran with Telegram privacy mode on, these messages
            # never arrived, so returning here cost nothing. Turn privacy off
            # to talk to product in plain sentences — which is the whole point
            # of the per-project topic — and the message now arrives and this
            # drops it without a word. Received and discarded is the worst of
            # the three options; the other two are "never delivered" and
            # "acted on".
            #
            # Outside a topic, silence — deliberately. There is no project to
            # attach the text to, and with privacy off the bot now sees every
            # message in the group, so a helpful "did you mean /newstory?"
            # would answer people's conversations with each other. General is
            # where humans talk; /newstory is how you address the factory from
            # there. Silence in a chat room is not a dropped message.
            if here:
                self.file_ask(here, text)
            return

        parts = text.split()
        cmd = parts[0].split("@")[0].lower()
        args = parts[1:]

        try:
            if cmd in ("/start", "/menu"):
                self.send(
                    "<b>Factory</b>\nWhat would you like to do?",
                    thread if here else ADMIN,
                    MENU_MARKUP,
                )
            elif cmd == "/help":
                self.send(HELP, thread)
            elif cmd == "/projects":
                self.send(self.cmd_projects(), thread)
            elif cmd == "/topics":
                # The same sweep `run()` does at startup, on demand. It reports
                # only what it changed: this used to greet every project in its
                # own topic on every call, which was one message per project per
                # sweep — and the sweep now also happens on every restart.
                self.send("\n".join(self.reconcile_topics()) or "Nothing to do.", thread)
            elif cmd == "/tasks":
                proj = self._project(args[0] if args else None) or here
                if not proj:
                    self.send("No such project.", thread)
                else:
                    self.send(self.cmd_tasks(proj), self.topic_for(proj) or thread)
            elif cmd in ("/task", "/card"):
                proj = here or self._project(None)
                task = _num(args[0]) if args else None
                if not task or not proj:
                    self.send("Usage: /task 0002", thread)
                else:
                    self.send(self.cmd_task(proj, task), thread)
            elif cmd == "/stories":
                proj = self._project(args[0] if args else None) or here
                self.send(self.cmd_stories(proj) if proj else "No such project.", thread)
            elif cmd in ("/requirements", "/reqs"):
                proj = self._project(args[0] if args else None) or here
                self.send(self.cmd_requirements(proj) if proj else "No such project.", thread)
            elif cmd in ("/questions", "/q"):
                # In a project's topic, that project. In General, everything —
                # the owner's question is "what is waiting on me", and a count
                # that silently covered one project would answer it wrongly.
                proj = self._project(args[0]) if args else here
                for part in self.cmd_questions(proj):
                    self.send(part, thread)
            elif cmd in ("/why", "/detail"):
                qid = _qid(args[0]) if args else None
                self.send(
                    self.cmd_why(qid) if qid
                    else "Usage: /why q1234abc — the id from /questions",
                    thread,
                )
            elif cmd == "/progress":
                # One argument, two meanings, resolved in the order that cannot
                # surprise: a project key names a project, anything else is a
                # story in the project you are talking to.
                proj = self._project(args[0]) if args else None
                if proj:
                    self.send(self.cmd_progress(proj), thread)
                elif args:
                    slug = _slug(args[0])
                    hits = self.projects_with_story(slug) if slug else []
                    # The topic you are in wins; otherwise the one project that
                    # has a story by that name. Two of them is a question, not a
                    # guess — the answer would be about the wrong project.
                    target = here or (hits[0] if len(hits) == 1 else None)
                    if not slug:
                        self.send("Usage: /progress RAG — or /progress "
                                  "&lt;story-slug&gt;", thread)
                    elif target:
                        self.send(self.cmd_story_progress(target, slug), thread)
                    elif len(hits) > 1:
                        self.send(
                            f"<code>{slug}</code> is in "
                            + ", ".join(p["key"] for p in hits)
                            + ". Say it in that project's topic, or /progress "
                            "&lt;KEY&gt; for the whole project.",
                            thread,
                        )
                    else:
                        self.send(f"No story or ask called <code>{slug}</code> in "
                                  "any project. /stories lists them.", thread)
                else:
                    target = here or self._project(None)
                    self.send(
                        self.cmd_progress(target) if target else "No such project.",
                        thread,
                    )
            elif cmd in ("/whoami", "/where"):
                self.send(self.cmd_whoami(user), thread)
            elif cmd == "/answer":
                # A question id first: it names the project and the story itself,
                # so answering product works from General. A four-digit number is
                # the older form and still means a task in this project.
                qid = _qid(args[0]) if args else None
                proj = here or self._project(None)
                task = None if qid else (_num(args[0]) if args else None)
                body = " ".join(args[1:])
                if qid and body:
                    self.send(self.answer_question(qid, body), thread)
                elif not (task and body and proj):
                    self.send(
                        "Usage: /answer 0002 your answer here\n"
                        "   or: /answer q1234abc your answer here "
                        "<i>(the id from /questions)</i>",
                        thread,
                    )
                else:
                    write_answer(Path(proj["path"]), task, body)
                    self.send(f"Answered task {proj['key']}-{task}.", thread)
            elif cmd == "/assign":
                proj = here or self._project(None)
                task = _num(args[0]) if args else None
                who = args[1] if len(args) > 1 else ""
                if not (task and who and proj):
                    self.send("Usage: /assign 0002 work|qa-exec|human", thread)
                else:
                    path = Path(proj["path"])
                    reassign(path, path / DEFAULT_DB_PATH, task, who)
                    self.send(f"Task {proj['key']}-{task} → {who}.", thread)
            elif cmd in ("/requirement", "/req"):
                proj = here or self._project(None)
                if len(args) < 3 or not proj:
                    self.send(
                        "Usage: /requirement &lt;story&gt; REQ-011 WHEN … THE SYSTEM SHALL …",
                        thread,
                    )
                else:
                    append_requirement(Path(proj["path"]), args[0], args[1], " ".join(args[2:]))
                    self.send(f"Added {args[1]} to {args[0]}.", thread)
            elif cmd in ("/newstory", "/story"):
                # The ask flow, NOT the six-step one below it. /newstory used to
                # write requirements/<slug>.md directly, which skipped product
                # entirely: nothing ever hardened the ask, nobody asked the
                # questions, and the first thing to read the requirement was the
                # tech lead splitting it into tasks. An ask enters at inbox/.
                proj = here or self._project(args[0] if args else None)
                if not proj:
                    self.send("Say that inside a project's topic.", thread)
                else:
                    self.step(proj, "ask")
            elif cmd == "/draftstory":
                # The old path, kept and renamed: you write the requirements and
                # the acceptance criteria yourself, and product never sees it.
                # That is occasionally what you want and never the default.
                proj = here or self._project(args[0] if args else None)
                if not proj:
                    self.send("Say that inside a project's topic.", thread)
                else:
                    self.send(
                        "<i>Writing the story by hand — product will not harden "
                        "this one. /newstory is the usual way.</i>",
                        self.topic_for(proj),
                    )
                    self.step(proj, "title")
            elif cmd == "/newproject":
                if not args:
                    self.ask_name()
                else:
                    self.new_project(" ".join(args), thread)
            else:
                self.send("Unknown command. /help", thread)
        except (ValueError, OSError) as exc:
            self.send(f"Refused: {exc}", thread)

    def on_button(self, query: dict[str, Any]) -> None:
        """An inline-keyboard tap. Answer it first, or the button spins forever."""
        user = str((query.get("from") or {}).get("id", ""))
        data = str(query.get("data") or "")
        msg = query.get("message") or {}
        thread = msg.get("message_thread_id")
        self.call("answerCallbackQuery", {"callback_query_id": query.get("id")})

        if self.allowed and user not in self.allowed:
            self.send(f"Not authorised (your id is {user}).", thread)
            return

        if data == "new":
            self.ask_name()
        elif data == "newstory":
            proj = self._project_for_thread(thread) or self._project(None)
            if proj:
                self.step(proj, "ask")
        elif data == "questions":
            for part in self.cmd_questions(self._project_for_thread(thread)):
                self.send(part, thread)
        elif data == "where":
            self.send(self.cmd_whoami(user), thread)
        elif data == "progress":
            proj = self._project_for_thread(thread) or self._project(None)
            self.send(
                self.cmd_progress(proj) if proj else "No projects yet.", thread
            )
        elif data == "projects":
            self.send(self.cmd_projects(), thread)
        elif data == "help":
            self.send(HELP, thread)
        elif data == "topics":
            self.handle({"from": {"id": int(user)}, "chat": {"id": self.chat},
                         "text": "/topics", "message_thread_id": thread})
        elif data in ("tasks", "stories", "requirements"):
            proj = self._project_for_thread(thread) or self._project(None)
            if proj:
                body = {
                    "tasks": self.cmd_tasks,
                    "stories": self.cmd_stories,
                    "requirements": self.cmd_requirements,
                }[data](proj)
                self.send(body, thread)

    def poll_once(self) -> int:
        res = self.call("getUpdates", {"offset": self.offset, "timeout": POLL_SECONDS})
        if not res.get("ok"):
            return 0
        seen = 0
        for update in res.get("result", []):
            self.offset = max(self.offset, int(update["update_id"]) + 1)
            query = update.get("callback_query")
            if query:
                chat = str((query.get("message") or {}).get("chat", {}).get("id"))
                if self.chat and chat != str(self.chat):
                    continue
                seen += 1
                self.on_button(query)
                continue
            msg = update.get("message") or update.get("channel_post")
            if not msg:
                continue
            if self.chat and str(msg.get("chat", {}).get("id")) != str(self.chat):
                continue  # a bot is reachable from anywhere; this chat is not
            seen += 1
            self.handle(msg)
        return seen

    #: What Telegram shows in the blue "Menu" button beside the text box, and in
    #: the autocomplete list as you type "/".
    #:
    #: /menu already existed and sends an inline keyboard, but you have to KNOW
    #: to send /menu — which is the thing a menu is supposed to spare you. These
    #: are registered with the Telegram server once at startup, so the button is
    #: there before you type anything and the list is never a thing to remember.
    #:
    #: Ordered by who is waiting. Questions first, because it is the only entry
    #: where somebody is blocked on you; help last, because by the time you want
    #: it you are already looking.
    COMMANDS: tuple[tuple[str, str], ...] = (
        ("questions", "Questions waiting on you"),
        ("where", "Where are we — projects, agents, what is blocked"),
        ("progress", "How far a project or a story has got"),
        ("answer", "Answer a question: /answer <id> your answer"),
        ("why", "The detail behind a question: /why <id>"),
        ("newstory", "Ask for something — product will harden it"),
        ("newproject", "New project — name [language] [git remote]"),
        ("projects", "Every project"),
        ("stories", "Stories in a project"),
        ("tasks", "Tasks in a project"),
        ("requirements", "Requirements and their acceptance criteria"),
        ("topics", "A topic per project; archive the ones whose project is gone"),
        ("draftstory", "Write requirements yourself — not hardened"),
        ("menu", "The buttons, if you prefer tapping"),
        ("help", "What the words mean"),
    )

    def register_commands(self) -> None:
        """Publish the command list and point the Menu button at it.

        Best-effort on purpose: a bot that refuses to start because it could not
        decorate its own menu is worse than one with no menu. Both calls are
        idempotent, so running at every startup costs one round trip and keeps
        the list honest when a command is added.
        """
        try:
            self.call("setMyCommands", {"commands": json.dumps(
                [{"command": c, "description": d} for c, d in self.COMMANDS])})
            self.call("setChatMenuButton",
                      {"menu_button": json.dumps({"type": "commands"})})
        except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
            # Narrow, and said out loud. A bare `except Exception: pass` here
            # would also swallow a typo in COMMANDS, so the menu would be
            # quietly absent with nothing to read — and the reason this is
            # best-effort is the network, not the data.
            print(f"could not publish the command menu: {exc}", flush=True)

    def sweep(self) -> None:
        """`reconcile_topics`, with its best-effort contract enforced in code.

        The contract was written as a comment and nothing held it: every branch
        inside `reconcile_topics` handles its own failure, so an escaping error
        is by definition one nobody anticipated — and the startup call sat
        outside every guard, where an unanticipated error means the bot does
        not boot. A missing topic is survivable; a bot that will not start is
        not, and that trade is the whole reason the sweep is best-effort.
        """
        try:
            self.reconcile_topics()
        except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
            print(f"could not reconcile the topics: {exc}", flush=True)

    def run(self) -> None:
        self.register_commands()
        # Startup is the one moment the bot is guaranteed to look at the disk,
        # and a project created from the web board while it was down has no
        # topic until something notices.
        self.sweep()
        # ...and then on a cadence, because startup is a moment and the board
        # keeps running. Reconciling only at boot made "create a project in the
        # UI and get a topic" true in principle and false in practice: the
        # answer was restart the bot, which is an operator doing by hand the
        # one thing the sweep exists to do. A clean sweep makes no API calls,
        # so the idle cost is a directory read a minute.
        due = self.clock() + RECONCILE_SECONDS
        while True:
            try:
                self.poll_once()
                if self.clock() >= due:
                    # Advanced whatever the sweep does. Leave this out and a
                    # due date in the past never moves: every poll sweeps, and
                    # a once-a-minute directory read becomes a hot loop.
                    due = self.clock() + RECONCILE_SECONDS
                    self.sweep()
            except (urllib.error.URLError, TimeoutError, OSError):
                time.sleep(5)  # a dropped network is not a reason to exit


HELP = """<b>Factory</b>
A <b>story</b> holds <b>tasks</b>. A task claims <b>requirements</b>.
A requirement is proved by its <b>acceptance criteria</b>.

<b>Where are we</b>
/whoami — projects, dispatchers, and everything waiting on you
/progress [KEY] — a project's stories and tasks
/progress &lt;story-slug&gt; — one story, task by task

<b>Questions</b>
/questions — every open question, in plain language
/why q1234abc — the detail behind one: files, REQ-IDs, why it came up
/answer q1234abc … — settle that question
/answer 0002 … — answer a blocked task

<b>Asking for something</b>
/newstory — say what you want; product hardens it and asks you questions
/newproject Acme Web
/menu — buttons, in General

<b>Reading the board</b>
/projects — every project
/stories — stories in this project
/tasks [KEY] — tasks, under their stories
/task 0002 — one task and its acceptance criteria
/requirements — every requirement and its criteria
/topics — give each project its own topic, and archive the topics of projects
that no longer exist

<b>Writing it yourself</b> <i>(skips product)</i>
/draftstory — requirements and criteria, typed by you
/requirement &lt;story&gt; REQ-011 WHEN … THE SYSTEM SHALL …
/assign 0002 work|qa-exec|human

Reply to a question to answer it. Reply to a [CLARIFY] to answer that task."""


def main() -> int:
    conf = read_conf()
    token = conf.get("TELEGRAM_TOKEN")
    if not token:
        raise SystemExit(f"no TELEGRAM_TOKEN in {CONF_PATH}")
    if not conf.get("TELEGRAM_ALLOWED_USERS"):
        raise SystemExit(
            f"no TELEGRAM_ALLOWED_USERS in {CONF_PATH}. Anyone can find a bot; "
            "without a whitelist anyone who finds it can drive the factory."
        )
    # The real ledger, named here and nowhere else. `Bot` keeps none unless its
    # config gives it one, so the only process that can write this file is the
    # one that read the real config — never a test, which builds its conf as a
    # dict and would otherwise archive this box's topics from a tmp directory.
    conf.setdefault(CONF_LEDGER, str(LEDGER_PATH))
    bot = Bot(Path.cwd(), conf, https(token))
    print(f"  telegram bot polling; chat {bot.chat}, {len(bot.allowed)} allowed user(s)")
    bot.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
