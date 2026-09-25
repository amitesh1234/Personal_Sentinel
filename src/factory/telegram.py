"""A two-way Telegram bot: ask the factory things, answer its questions.

`lib/notify.sh` already pushes one way — a card stops, your phone buzzes. This
is the way back: read the board, answer a [CLARIFY], assign a card, all from
the chat that already told you something was wrong.

**One topic per project.** In a supergroup with Topics turned on, the bot
creates a forum topic per project and keeps that project's traffic inside it,
so FAC and ACM do not interleave in one scrolling wall. The topic id is stored
in that project's own `factory.conf`, beside its key and name, because it is a
decision — Telegram assigns the number and nothing can re-derive it.

Two requirements that are not negotiable, and fail loudly rather than quietly
degrading to a flat chat:

* The group must be a **supergroup with Topics enabled**. A basic group cannot
  hold topics at all, and Telegram will not convert one for us.
* The bot must be an **administrator with `can_manage_topics`**. Without it
  `createForumTopic` is refused.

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

from factory.api import DEFAULT_DB_PATH, append_requirement, reassign, state, write_answer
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

__all__ = ["CONF_PATH", "Bot", "read_conf"]

CONF_PATH = Path.home() / ".config" / "factory" / "telegram.env"

API = "https://api.telegram.org/bot{token}/{method}"

#: Telegram accepts only these six for a topic icon. Any other integer is an
#: error, not a rounded-to-nearest colour.
ICON_COLOURS = [7322096, 16766590, 13338331, 9367192, 16749490, 16478047]

#: How long `getUpdates` may hold the connection open. The HTTP timeout must
#: exceed it or every poll ends in a spurious read timeout.
POLL_SECONDS = 25
HTTP_TIMEOUT = POLL_SECONDS + 10

#: Telegram rejects a message over 4096 characters outright.
MAX_MESSAGE = 3800

_CARD_RE = re.compile(r"\b(?:CARD-)?(\d{4})\b")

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
}

#: Inline-keyboard payloads. Telegram caps callback_data at 64 bytes.
#:
#: The four words on these buttons are the only four this factory uses for
#: work: a **story** holds **tasks**, a task claims **requirements**, and a
#: requirement is proved by its **acceptance criteria**. Nothing is a "card",
#: an "issue" or a "ticket" anywhere a person reads.
MENU_MARKUP = {
    "inline_keyboard": [
        [{"text": "➕ New project", "callback_data": "new"},
         {"text": "📁 Projects", "callback_data": "projects"}],
        [{"text": "📝 New story", "callback_data": "newstory"},
         {"text": "📖 Stories", "callback_data": "stories"}],
        [{"text": "📋 Tasks", "callback_data": "tasks"},
         {"text": "🧵 Topics", "callback_data": "topics"}],
        [{"text": "✅ Requirements", "callback_data": "requirements"},
         {"text": "❔ Help", "callback_data": "help"}],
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
        self.offset = 0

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
            if step == "title":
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
            "<i>Letters, digits, spaces, dots and dashes. Example: Acme Web</i>",
            ADMIN,
            {"force_reply": True, "selective": True, "input_field_placeholder": "Acme Web"},
        )

    def new_project(self, name: str, thread: int | str | None = None) -> None:
        """Scaffold it, give it a topic, and say what actually exists now."""
        proj = create_project(name, self_repo=self.repo)
        topic = self.topic_for(proj)
        made = sorted(
            d.name for d in Path(proj["path"]).iterdir()
            if d.is_dir() and not d.name.startswith(".")
        )
        self.send(
            f"Created <b>{proj['key']} · {proj['name']}</b>\n"
            f"<code>{proj['path']}</code>\n\n"
            f"Directories: {', '.join(made)}\n"
            f"Plus <code>factory.conf</code>, a baseline REQ-000 acceptance test and a "
            f"git repo on <code>main</code>.\n\n"
            + ("Its topic is open — talk to it there." if topic else
               "No topic yet; see the message above."),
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
    def topic_for(self, project: dict[str, Any]) -> int | None:
        """The project's forum topic, created on first use and then remembered.

        Stored in the project's `factory.conf` rather than derived: Telegram
        assigns the id, so there is nothing to re-derive it from. Losing it
        would mean a second topic with the same name and a split history.
        """
        conf_path = Path(project["path"]) / "factory.conf"
        for line in conf_path.read_text(encoding="utf-8").splitlines():
            if line.startswith("TELEGRAM_TOPIC_ID="):
                value = line.split("=", 1)[1].strip().strip("\"'")
                if value.isdigit():
                    return int(value)

        colour = ICON_COLOURS[sum(map(ord, project["id"])) % len(ICON_COLOURS)]
        res = self.call(
            "createForumTopic",
            {
                "chat_id": self.chat,
                "name": f"{project['key']} · {project['name']}"[:128],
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
        with conf_path.open("a", encoding="utf-8") as fh:
            fh.write(
                "\n# The Telegram forum topic this project reports into. Assigned by\n"
                "# Telegram, so it is stored rather than derived.\n"
                f'TELEGRAM_TOPIC_ID="{thread}"\n'
            )
        return thread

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

        if not text.startswith("/") and "CLARIFY" in quoted:
            task = _num(quoted)
            proj = here or self._project(None)
            if task and proj:
                write_answer(Path(proj["path"]), task, text)
                self.send(f"Answered task {proj['key']}-{task}.", thread)
                return

        if not text.startswith("/"):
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
                made = []
                for p in self.projects():
                    t = self.topic_for(p)
                    if t:
                        made.append(f"{p['key']} → topic {t}")
                        self.send(f"<b>{p['key']} · {p['name']}</b>\nThis topic tracks "
                                  f"{p['name']}. Try /tasks.", t)
                self.send("\n".join(made) or "Nothing to do.", thread)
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
            elif cmd == "/answer":
                proj = here or self._project(None)
                task = _num(args[0]) if args else None
                body = " ".join(args[1:])
                if not (task and body and proj):
                    self.send("Usage: /answer 0002 your answer here", thread)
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
                proj = here or self._project(args[0] if args else None)
                if not proj:
                    self.send("Say that inside a project's topic.", thread)
                else:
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
                self.step(proj, "title")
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

    def run(self) -> None:
        while True:
            try:
                self.poll_once()
            except (urllib.error.URLError, TimeoutError, OSError):
                time.sleep(5)  # a dropped network is not a reason to exit


HELP = """<b>Factory</b>
A <b>story</b> holds <b>tasks</b>. A task claims <b>requirements</b>.
A requirement is proved by its <b>acceptance criteria</b>.

/menu — buttons, in General
/projects — every project
/topics — give each project its own topic
/newstory — add a story, guided: description, requirements, tasks, criteria
/stories — stories in this project
/tasks [KEY] — tasks, under their stories
/task 0002 — one task and its acceptance criteria
/requirements — every requirement and its criteria
/answer 0002 … — answer a blocked task
/assign 0002 work|qa-exec|human
/requirement &lt;story&gt; REQ-011 WHEN … THE SYSTEM SHALL …
/newproject Acme Web

Reply to a [CLARIFY] message to answer that task."""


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
    bot = Bot(Path.cwd(), conf, https(token))
    print(f"  telegram bot polling; chat {bot.chat}, {len(bot.allowed)} allowed user(s)")
    bot.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
