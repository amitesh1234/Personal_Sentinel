"""Writing the files a story needs, one answer at a time.

A story arrives as a conversation — a title, a description, some requirements,
then tasks under it — and every answer is written to disk the moment it is
given. **The draft on disk is the state.** Nothing is held in memory between
messages, so an intake survives a bot restart, a dropped connection, and you
going to lunch halfway through.

What gets written, in the repo's own conventions:

    requirements/<story-slug>.md              the story, and its REQ-### lines
    tasks/<story-slug>/<NNNN>-<task-slug>.md  one per task, criteria included

What does **not** get written: `tests/acceptance/`. An acceptance test that
exists and passes trivially is worse than one that is missing, because gate 6
counts the file as coverage and the oracle goes quiet about a requirement
nobody has checked. The criteria are recorded as prose here; turning each into
a test function is deliberate work, done with the product owner.

Ids are global and never reused, so both counters are derived by scanning the
whole repo rather than stored — a stored counter and a deleted file disagree
the first time anyone tidies up.
"""

from __future__ import annotations

import re
import subprocess
from pathlib import Path
from typing import Any

__all__ = [
    "add_requirements",
    "create_story",
    "create_task",
    "next_req_id",
    "next_task_id",
    "slugify",
    "story_state",
]

TITLE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._'&/-]{1,79}$")
_REQ_LINE = re.compile(r"\*\*(REQ-\d+)\*\*")
_TASK_FILE = re.compile(r"^(\d{4})-")

#: EARS. The requirement the worker reads must say when, and what is then
#: observably true; anything else is a wish.
EARS = "WHEN {trigger} THE SYSTEM SHALL {behaviour}"


def slugify(text: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", text.strip().lower()).strip("-")
    if not slug:
        raise ValueError(f"cannot make a slug from {text!r}")
    return slug[:48]


def _check_title(title: str, what: str) -> str:
    title = " ".join((title or "").split())
    if not TITLE_RE.match(title):
        raise ValueError(f"a {what} is 2-80 characters of letters, digits and simple punctuation")
    return title


def next_req_id(repo: Path) -> str:
    """The next REQ-###, scanned across every story.

    Globally unique and never reused — including across stories, so a
    requirement can be quoted in a commit message years later and still mean
    one thing.
    """
    highest = 0
    reqs = Path(repo) / "requirements"
    if reqs.is_dir():
        for md in reqs.glob("*.md"):
            for rid in _REQ_LINE.findall(md.read_text(encoding="utf-8", errors="replace")):
                highest = max(highest, int(rid.split("-")[1]))
    return f"REQ-{highest + 1:03d}"


def next_task_id(repo: Path) -> str:
    """The next NNNN, scanned across every story's task directory."""
    highest = 0
    tasks = Path(repo) / "tasks"
    if tasks.is_dir():
        for md in tasks.glob("*/*.md"):
            m = _TASK_FILE.match(md.name)
            if m:
                highest = max(highest, int(m.group(1)))
    logs = Path(repo) / "logs" / "tasks"
    if logs.is_dir():
        # A merged task's file may be gone while its log remains. Counting only
        # live files would hand out an id that has already been used.
        for md in logs.glob("*.md"):
            m = _TASK_FILE.match(md.name)
            if m:
                highest = max(highest, int(m.group(1)))
    return f"{max(highest, _highest_in_history(repo)) + 1:04d}"


def _highest_in_history(repo: Path) -> int:
    """The highest task number git has ever seen under ``tasks/``.

    Ids are global and never reused, and the working tree cannot promise that:
    delete every task and its log, and the counter restarts at 0001. The new
    0001 then inherits the old one's `.ralph/` console log, and a desk with two
    fresh draft tasks reports itself broken because a task that no longer
    exists once stopped. That is not hypothetical — it is how this function
    came to exist.

    git is the one record a clear-out does not erase. Additions only, so a
    rename costs nothing, and the answer is bounded by how many tasks have ever
    been written.
    """
    try:
        out = subprocess.run(
            ["git", "-C", str(repo), "log", "--all", "--diff-filter=A",
             "--name-only", "--pretty=format:", "--", "tasks/"],
            capture_output=True, text=True, timeout=20, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return 0
    highest = 0
    for line in out.stdout.splitlines():
        name = line.strip().rsplit("/", 1)[-1]
        m = _TASK_FILE.match(name)
        if m:
            highest = max(highest, int(m.group(1)))
    return highest


def create_story(repo: Path, title: str, description: str = "") -> Path:
    """`requirements/<slug>.md` — the file **is** the story."""
    title = _check_title(title, "story title")
    slug = slugify(title)
    path = Path(repo) / "requirements" / f"{slug}.md"
    if path.exists():
        raise ValueError(f"a story called {slug} already exists")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        "---\n"
        "type: Story\n"
        f"title: {title}\n"
        f"description: {description.strip() or title}\n"
        "---\n\n"
        f"# Story: {title}\n\n"
        + (f"{description.strip()}\n\n" if description.strip() else "")
        + "## Requirements\n\n",
        encoding="utf-8",
    )
    return path


def set_description(repo: Path, slug: str, description: str) -> Path:
    path = Path(repo) / "requirements" / f"{slug}.md"
    if not path.is_file():
        raise ValueError(f"no story called {slug}")
    text = path.read_text(encoding="utf-8")
    desc = " ".join(description.split())
    text = re.sub(r"^description: .*$", f"description: {desc}", text, count=1, flags=re.MULTILINE)
    head, sep, tail = text.partition("## Requirements")
    head = head.rstrip() + f"\n\n{desc}\n\n"
    path.write_text(head + sep + tail, encoding="utf-8")
    return path


#: A requirement's criteria live under it, behind this heading. The parser
#: splits on it, so the EARS sentence stays one line and the criteria stay a
#: list — rather than the whole block becoming one long "behaviour".
CRITERIA_HEADING = "Acceptance criteria:"


def add_requirements(
    repo: Path, slug: str, lines: list[str] | list[dict[str, Any]]
) -> list[str]:
    """Append one `**REQ-###** — …` per item, with its criteria beneath it.

    Accepts a plain string per requirement, or ``{"text": ..., "criteria":
    [...]}``. Returns the ids allocated, in order.
    """
    path = Path(repo) / "requirements" / f"{slug}.md"
    if not path.is_file():
        raise ValueError(f"no story called {slug}")

    items: list[dict[str, Any]] = []
    for line in lines:
        if isinstance(line, dict):
            text = " ".join(str(line.get("text", "")).split())
            crits = [" ".join(str(c).split()) for c in (line.get("criteria") or []) if str(c).strip()]
        else:
            text, crits = " ".join(str(line).split()), []
        if text:
            items.append({"text": text, "criteria": crits})
    if not items:
        raise ValueError("no requirements given")

    body = path.read_text(encoding="utf-8")
    allocated: list[str] = []
    for item in items:
        rid = next_req_id(repo)
        text = item["text"]
        if "THE SYSTEM SHALL" not in text.upper():
            # Phrase it rather than refuse it: a requirement typed as a wish is
            # still the thing the person meant, and an unphrased one in the file
            # is a gap the worker will fill silently.
            text = EARS.format(trigger="<trigger>", behaviour=text)
        block = f"\n\n**{rid}** — {text}\n"
        if item["criteria"]:
            block += f"\n{CRITERIA_HEADING}\n"
            block += "".join(f"- {c}\n" for c in item["criteria"])
        body = body.rstrip() + block
        path.write_text(body, encoding="utf-8")
        allocated.append(rid)
    return allocated


def parse_requirements(path: Path) -> list[dict[str, Any]]:
    """Every requirement in a story file, with its text and its criteria.

    One reader for the file, used by the board and the office alike. Two
    parsers for the same bytes is two answers waiting to disagree.
    """
    if not Path(path).is_file():
        return []
    body = Path(path).read_text(encoding="utf-8", errors="replace")
    out: list[dict[str, Any]] = []
    for rid, chunk in re.findall(
        r"\*\*(REQ-[\w.-]+)\*\*\s*[—-]\s*(.+?)(?=\n\*\*REQ-|\Z)", body, re.DOTALL
    ):
        head, _, tail = chunk.partition(CRITERIA_HEADING)
        crits = [
            ln.strip().lstrip("-").strip()
            for ln in tail.splitlines()
            if ln.strip().startswith("-")
        ]
        out.append({
            "id": rid,
            "text": " ".join(head.split()),
            "criteria": [c for c in crits if c],
        })
    return out


def create_task(
    repo: Path,
    story_slug: str,
    title: str,
    *,
    claims: list[str] | None = None,
    files: list[str] | None = None,
    criteria: list[str] | None = None,
    tier: int = 1,
) -> Path:
    """`tasks/<story>/<NNNN>-<slug>.md`, with its acceptance criteria inside it.

    The criteria live in the task file because that is where the worker reads
    them. They are prose, not a checklist the oracle reads — `checks.sh` never
    parses this file.
    """
    title = _check_title(title, "task title")
    if not (Path(repo) / "requirements" / f"{story_slug}.md").is_file():
        raise ValueError(f"no story called {story_slug} — make the story first")
    task_id = next_task_id(repo)
    slug = slugify(title)
    path = Path(repo) / "tasks" / story_slug / f"{task_id}-{slug}.md"
    path.parent.mkdir(parents=True, exist_ok=True)

    claims = claims or []
    known = set(_REQ_LINE.findall(
        (Path(repo) / "requirements" / f"{story_slug}.md").read_text(encoding="utf-8")
    ))
    unknown = [c for c in claims if c not in known]
    if unknown:
        raise ValueError(f"{', '.join(unknown)} is not a requirement of {story_slug}")

    crit = criteria or []
    path.write_text(
        "---\n"
        f'task: "{task_id}"\n'
        f"story: {story_slug}\n"
        f"title: {title}\n"
        f"claims: [{', '.join(claims)}]\n"
        f"files: [{', '.join(files or [])}]\n"
        f"tier: {tier}\n"
        "depends_on: []\n"
        "---\n\n"
        "## What this task does\n\n"
        f"{title}.\n\n"
        "## Acceptance criteria\n\n"
        + ("".join(f"- {c}\n" for c in crit) if crit else "- none recorded yet\n")
        + "\n## Files this task may touch\n\n"
        + ("".join(f"- `{f}`\n" for f in (files or [])) if files else "- not yet decided\n"),
        encoding="utf-8",
    )
    return path


def story_state(repo: Path, slug: str) -> dict[str, Any]:
    """What exists so far, read from disk — never from a remembered step."""
    path = Path(repo) / "requirements" / f"{slug}.md"
    if not path.is_file():
        return {"exists": False, "slug": slug, "requirements": [], "tasks": []}
    text = path.read_text(encoding="utf-8")
    title = next(
        (ln.split(":", 1)[1].strip() for ln in text.splitlines() if ln.startswith("title:")),
        slug,
    )
    tasks = []
    tdir = Path(repo) / "tasks" / slug
    if tdir.is_dir():
        for md in sorted(tdir.glob("*.md")):
            m = _TASK_FILE.match(md.name)
            if m:
                tasks.append({"id": m.group(1), "path": str(md)})
    return {
        "exists": True,
        "slug": slug,
        "title": title,
        "requirements": _REQ_LINE.findall(text),
        "tasks": tasks,
    }
