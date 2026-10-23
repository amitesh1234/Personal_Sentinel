"""Derived SQLite index over the board's markdown.

The markdown in git is the source of truth. This module builds a *derived*
read index from it and nothing else: every value written here already exists in
a file, so the index can never hold a fact the diff cannot show. Delete
``.board/board.db`` and :func:`build_index` reconstructs it with identical
contents — which is why drift is not a failure mode worth reconciling. You
regenerate rather than repair. See ``knowledge/decisions/adr-0007-sqlite-index.md``.

Two consequences shape the code.

**The oracle never reads it.** ``checks.sh`` has to run offline in any fresh
worktree, so the index serves the UI and never a gate. This module reaches no
further than the filesystem: it reads files and writes one SQLite file, over no
network and in no child process. Branch existence is read out of ``.git/refs``
directly for that reason.

**``status`` and ``assignee`` are computed, never stored.** They are derived on
every build from observable state: the task log's frontmatter, the verdict
lines in ``review/<NNNN>.md``, and whether ``feature/CARD-<NNNN>`` exists. There
is no second place to update, so there is nothing to go stale. A ``status:``
field in the task markdown would be the lie ADR-0007 refuses.

Frontmatter is read by the small parser below rather than by a YAML library:
the repo declares no third-party dependency, and ``fm()`` in
``scripts/lib.sh`` — the parser every gate already shares — accepts only
``key: value``, ``key: [a, b]`` and block sequences. Anything outside that set
raises :class:`MalformedFrontmatter` naming the file. A file skipped for being
unparseable is a task silently missing from the board, which is strictly worse
than a loud failure.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

#: Old journal entries and existing scripts say delivery/qa/product. The
#: design says work/qa-exec/spec. Mapping rather than rewriting history: an
#: [ASSIGN] line written last week still has to resolve, or the rebuild that
#: replays the journal would quietly drop every assignment made before today.
#:
#: It lives here rather than in api.py because two readers need it — the crew
#: builder and the office adapter — and when only one of them had it, every
#: card on the office view reported an assignee of null while the board beside
#: it showed four tasks on that same desk.
ALIASES: dict[str, str] = {
    "delivery": "work",
    "qa": "qa-exec",
    "product": "spec",
}


ASSIGN_PREFIX = "[ASSIGN]"

#: What the Start button appends after the assignment, and the only way to
#: tell "somebody asked for this" from "nobody has touched it". Without it a
#: queued task is indistinguishable from a draft, so the board offers Start
#: again and pressing it a second time appears to do nothing.
START_NOTE = "start requested from the board"

#: Written by merge-task.sh when a task lands on its story branch. The board
#: reads the repo's checked-out branch — `main` — so it cannot see a merge
#: into `story/…` by looking at files: every file on main is unchanged and the
#: feature branch still exists. Journaling it is how a decision with no
#: observable trace becomes visible, the same argument the assignment journal
#: makes.
MERGED_PREFIX = "[MERGED]"

__all__ = [
    "ASSIGN_PREFIX",
    "DEFAULT_DB_PATH",
    "MalformedFrontmatter",
    "board",
    "build_index",
    "tasks",
]

#: Where the index lives, relative to the repo root: ``repo / DEFAULT_DB_PATH``.
#:
#: ``.board/`` is gitignored. Committing it would create the second source of
#: truth this design exists to refuse — and a second store that can disagree
#: with git leaves nothing to say which one is right.
DEFAULT_DB_PATH = Path(".board") / "board.db"

#: Used when ``factory.conf`` cannot be read. It matches the value shipped by
#: ``setup/scaffold.sh``; the file is authoritative whenever it is present.
DEFAULT_MAX_REVIEW_CYCLES = 3

_FENCE = "---"
_INDEX = "index.md"

# `**REQ-###** — text`, the shape requirements/<story>.md uses for a
# requirement line. The dash is optional and may be any of the three the repo's
# prose mixes; the text runs on until a blank line.
_REQ_LINE = re.compile(r"^\*\*(REQ-\d+)\*\*\s*[—–-]?\s*(.*)$")

# A frontmatter key. Deliberately narrow: `key: value` and `key:` only, so a
# nested mapping is a parse error rather than a half-read value.
_FM_KEY = re.compile(r"^([A-Za-z_][A-Za-z0-9_.-]*):(?:\s+(.*))?$")

# `<NNNN>-<slug>.md`. The number is the global card counter, so it is what
# pairs a task brief with logs/tasks/ and review/.
_TASK_FILENAME = re.compile(r"^(\d+)-(.+)$")

# The three verdicts qa.sh recognises, anchored at column 0 exactly as its own
# `grep -E '^\[(DEFECT|SCOPE|READY)'` anchors them. One definition read by two
# consumers would be better; until lib.sh is importable, this comment is the
# link, and a disagreement shows up as a card whose board status contradicts
# the exit code qa.sh gave it.
# [CLARIFY] belongs here. It is a worker's question, and a question waits on a
# human exactly as QA's [SCOPE] does — but the board only knew QA's three
# words, so a task that had stopped to ask read as `working` with no Answer
# button, and the one person who could unblock it was shown nothing.
# The tech lead's five verdicts belong here too. Without them the board's
# last-verdict scan skipped straight past a [REWORK] to the [READY] above
# it, so a task the tech lead had sent back still read as awaiting merge —
# the right output produced and the harness unable to receive it, which is
# the failure this codebase keeps re-learning.
_VERDICT = re.compile(
    r"^\[(DEFECT|SCOPE|READY|CLARIFY"
    r"|APPROVE|PREFERENCE|WEAK-TEST|REWORK|SPLIT-WRONG)"
)
_CLARIFY_PREFIX = "[CLARIFY"

_DEFECT_PREFIX = "[DEFECT"

#: The tech lead sends work back three ways and all three mean one thing to the
#: board: an agent has it, not a human. They stay distinct in the journal
#: because they go to different agents — WEAK-TEST to QA, REWORK to the worker,
#: SPLIT-WRONG back to the split — but a board showing three new colours for
#: "someone is fixing it" would be three ways of saying amber.
_SENT_BACK_PREFIXES = ("[WEAK-TEST", "[REWORK", "[SPLIT-WRONG")

#: Reviewed and sound. PREFERENCE sits here rather than with the rejections on
#: purpose: a finding the tech lead could not tie to a file, a line and a
#: consequence is recorded and does NOT block the merge.
_APPROVED_PREFIXES = ("[APPROVE", "[PREFERENCE")
#: A human's answer, written by the board and by ralph.sh. It settles whatever
#: question stands above it.
_ANSWER_PREFIX = "[ANSWER]"


def _question_id(verdict: str) -> str:
    """The same derivation api.question_id() uses, and it must stay the same.

    Not imported from api.py: board.py is read by the loop scripts and must not
    depend on the web server. Duplicated deliberately, with a test asserting the
    two agree — the same trade CAPABILITIES makes against the role prompts.
    """
    body = verdict.split("]", 1)[-1].strip() or verdict.strip()
    return "q" + hashlib.sha256(body.encode("utf-8")).hexdigest()[:7]
_READY_PREFIX = "[READY"
_SCOPE_PREFIX = "[SCOPE"

# Columns holding a JSON list. Stored encoded because SQLite has no list type
# and a delimiter-joined string would need an escaping rule of its own.
_JSON_COLUMNS = ("claims", "files", "depends_on", "requirements")

_SCHEMA = """
DROP TABLE IF EXISTS tasks;
DROP TABLE IF EXISTS stories;
DROP TABLE IF EXISTS meta;

CREATE TABLE stories (
    slug         TEXT PRIMARY KEY,
    title        TEXT NOT NULL,
    description  TEXT NOT NULL DEFAULT '',
    requirements TEXT NOT NULL DEFAULT '[]',
    path         TEXT NOT NULL
);

CREATE TABLE tasks (
    id            TEXT PRIMARY KEY,
    slug          TEXT NOT NULL,
    story         TEXT NOT NULL,
    title         TEXT NOT NULL,
    claims        TEXT NOT NULL DEFAULT '[]',
    files         TEXT NOT NULL DEFAULT '[]',
    depends_on    TEXT NOT NULL DEFAULT '[]',
    tier          INTEGER,
    priority      TEXT,
    status        TEXT NOT NULL,
    assignee      TEXT NOT NULL,
    review_cycles INTEGER NOT NULL DEFAULT 0,
    branch        TEXT,
    path          TEXT NOT NULL
);

CREATE TABLE meta (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE INDEX tasks_by_story    ON tasks(story);
CREATE INDEX tasks_by_status   ON tasks(status);
CREATE INDEX tasks_by_priority ON tasks(priority);
"""

# tasks.story carries NO foreign key to stories.slug on purpose. A task
# naming a story that does not exist is a real condition the board has to
# SHOW — board() returns it under "orphan_tasks" — and a constraint here would
# turn that into a failed rebuild, which reports the problem by hiding the
# whole index.

# Priority first so P0 leads the board, then the card number. NULLs sort last
# rather than first: an unprioritised task is not more urgent than a P0.
_TASK_ORDER = (
    "ORDER BY CASE WHEN priority IS NULL OR priority = '' THEN 1 ELSE 0 END, priority, id"
)


class MalformedFrontmatter(Exception):
    """Raised when a scanned file's frontmatter cannot be read.

    Carries the path because the alternative — skipping the file — makes a task
    vanish from the board with nothing to grep for.
    """

    def __init__(self, path: str | Path, reason: str) -> None:
        self.path = str(path)
        self.reason = reason
        super().__init__(f"{self.path}: {reason}")


def _make_shared(db_path: Path) -> None:
    """Ensure this process can write the index, whoever last built it.

    The server runs as one user and the loop as another; an index only one of
    them can refresh goes stale for the other. chmod is not enough because
    only the OWNER may chmod — so if the file is there and unwritable, DELETE
    it. That is always safe: the index is derived, and the next few lines
    rebuild it from the files in full.
    """
    if db_path.exists() and not os.access(db_path, os.W_OK):
        try:
            db_path.unlink()
        except OSError:
            pass
    if not db_path.exists():
        try:
            db_path.touch()
            db_path.chmod(0o666)
        except OSError:
            pass


def build_index(repo: Path, db_path: Path) -> None:
    """Rebuild the whole index from the markdown under ``repo``.

    A full rebuild, every time: the tables are dropped and recreated inside one
    transaction. Incremental update would need to know what changed, and the
    only honest answer to that is another scan.

    Args:
        repo: The repo root — the directory holding ``requirements/``,
            ``tasks/``, ``logs/tasks/``, ``review/`` and ``factory.conf``.
        db_path: Where to write the index. Parent directories are created.
            Conventionally ``repo / DEFAULT_DB_PATH``.

    Raises:
        MalformedFrontmatter: If any scanned file's frontmatter cannot be read
            or is missing a key the board needs. The message names the file.
        OSError: If the repo or the database cannot be read or written.
    """
    db_path.parent.mkdir(parents=True, exist_ok=True)
    _make_shared(db_path)
    repo = Path(repo)
    story_rows = _scan_stories(repo)
    task_rows = _scan_tasks(repo)

    db_path = Path(db_path)
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(db_path)
    try:
        _write_rows(conn, repo, story_rows, task_rows)
    finally:
        conn.close()


def _build_into(conn: sqlite3.Connection, repo: Path) -> None:
    """Build the index into an already-open connection.

    Shared by the on-disk build and the in-memory fallback, so the two cannot
    drift into producing different boards from the same files.
    """
    repo = Path(repo)
    _write_rows(conn, repo, _scan_stories(repo), _scan_tasks(repo))


def _write_rows(
    conn: sqlite3.Connection,
    repo: Path,
    story_rows: list[dict[str, Any]],
    task_rows: list[dict[str, Any]],
) -> None:
    with conn:
        conn.executescript(_SCHEMA)
        conn.executemany(
            "INSERT INTO stories (slug, title, description, requirements, path)"
            " VALUES (:slug, :title, :description, :requirements, :path)",
            story_rows,
        )
        # A task number is documented as a GLOBAL counter, unique across the
        # project. When product scoped three stories it numbered each from
        # 0001, so ids collided and this INSERT raised IntegrityError out of
        # board() -- /api/board 500, a blank web board, and the Telegram bot
        # dying on /progress. A view must not be the thing that fails when the
        # data it reads is malformed, and "UNIQUE constraint failed" does not
        # name the files that collide.
        #
        # Keep the first row for an id, drop the rest, and record the collision
        # so it is visible. Silently replacing would show a tidier project than
        # exists, which is the failure this system is built to prevent.
        seen: dict[str, str] = {}
        unique_rows: list[dict[str, Any]] = []
        collisions: list[str] = []
        for row in task_rows:
            tid = str(row.get("id"))
            if tid in seen:
                # REPORTED, never dropped -- the same rule this module already
                # states for orphan tasks: "a board that silently omitted it
                # would be the reason nobody noticed." Dropping the 14 colliding
                # tasks showed 12 of 26 and looked like a smaller project, which
                # is worse than the crash it replaced.
                #
                # The row keeps its real `slug`, `story` and `title`; only the
                # primary key is disambiguated so every task survives and the
                # duplicate number is visible in the id itself.
                collisions.append(
                    f"{tid}: {seen[tid]} and {row.get('story')}/{row.get('slug')}"
                )
                row = dict(row, id=f"{tid}#{row.get('story')}")
            seen[tid] = f"{row.get('story')}/{row.get('slug')}"
            unique_rows.append(row)
        conn.executemany(
            "INSERT INTO tasks (id, slug, story, title, claims, files, depends_on,"
            " tier, priority, status, assignee, review_cycles, branch, path)"
            " VALUES (:id, :slug, :story, :title, :claims, :files, :depends_on,"
            " :tier, :priority, :status, :assignee, :review_cycles, :branch, :path)",
            unique_rows,
        )
        conn.executemany(
            "INSERT INTO meta (key, value) VALUES (?, ?)",
            [("generated_at", _now()), ("repo", str(repo))]
            + ([("duplicate_task_ids", "; ".join(collisions))] if collisions else []),
        )


def _stale(repo: Path, db_path: Path) -> bool:
    """Has anything the index is derived from changed since it was built?

    ADR-0007 says the index is derived, so its absence is not an error — it is
    one scan away from current. The same argument makes staleness not an error
    either, but only if someone checks: rebuilding solely when the file is
    MISSING means a change made outside the API is invisible. A branch cut by
    `stamp-worktree.sh`, a commit by `ralph.sh`, a merge by a human — the
    board stays wrong until something happens to delete the database, which is
    exactly the window in which you most want to be watching.

    mtime, not a hash. It is one stat per input rather than a read, the inputs
    are a handful of small files, and a clock going backwards costs one extra
    rebuild — not a wrong answer.
    """
    try:
        built = db_path.stat().st_mtime
    except OSError:
        return True

    git_dir = _git_common_dir(repo)
    candidates: list[Path] = [
        *(repo / "tasks").glob("*/*.md"),
        *(repo / "requirements").glob("*.md"),
        *(repo / "logs" / "tasks").glob("*.md"),
    ]
    # Reviews from EVERY checkout, not just this one. A task in flight has its
    # review written in the worker's worktree, so watching only the repo's copy
    # left the index certain it was current while the verdict it reports had
    # already changed — a board stuck at `working` through an entire review.
    for tree in worktrees(repo):
        candidates.extend((tree / "review").glob("*.md"))
    if git_dir is not None:
        # Branch existence decides a task's status, so the ref store is an
        # input like any other.
        candidates.append(git_dir / "packed-refs")
        heads = git_dir / "refs" / "heads"
        if heads.is_dir():
            candidates.extend(ref for ref in heads.rglob("*") if ref.is_file())

    for path in candidates:
        try:
            if path.stat().st_mtime > built:
                return True
        except OSError:
            continue
    return False


def board(repo: Path, db_path: Path) -> dict[str, Any]:
    """Return the whole board: stories, each with its tasks nested.

    Builds the index first if ``db_path`` does not exist. That is the property
    ADR-0007 rests on — the index is derived, so its absence is not an error
    state, it is one scan away from being current.

    Args:
        repo: The repo root, used only if the index has to be built.
        db_path: The index to read.

    Returns:
        ``{"stories": [...], "orphan_tasks": [...], "generated_at": str}``.

        Each story is ``{"slug", "title", "description", "requirements",
        "tasks"}``, where ``requirements`` is a list of ``{"id", "text"}`` read
        from the story body and ``tasks`` is the list of task rows naming that
        story, ordered by priority then card number. The UI segregates on both
        levels, so the nesting is the shape it draws.

        ``orphan_tasks`` holds tasks whose ``story:`` matches no file in
        ``requirements/``. They are reported rather than dropped: a task
        pointing at a story that does not exist is a repo problem, and a board
        that silently omitted it would be the reason nobody noticed.

        ``generated_at`` is when the index was built, not when it was read — the
        age of the data is the thing a reader needs.

    Raises:
        MalformedFrontmatter: If the index has to be built and a file is
            unreadable. The message names the file.
        OSError: If the index cannot be read.
    """
    db_path = Path(db_path)
    try:
        if not db_path.exists() or _stale(repo, db_path):
            build_index(repo, db_path)
        conn = _connect(db_path)
    except (sqlite3.Error, OSError):
        # The index is DERIVED. If it cannot be written — a directory this
        # process does not own, a full disk, a read-only mount — the honest
        # degradation is to compute it in memory and be slower, not to fail.
        #
        # A blank board is the worst possible answer here: it looks exactly
        # like a project with nothing in it, and the difference matters more
        # than anything else on the screen.
        conn = sqlite3.connect(":memory:")
        conn.row_factory = sqlite3.Row
        _build_into(conn, repo)
    try:
        stories = [dict(row) for row in conn.execute("SELECT * FROM stories ORDER BY slug")]
        task_rows = [_task_dict(row) for row in conn.execute(f"SELECT * FROM tasks {_TASK_ORDER}")]
        generated_at = _meta(conn, "generated_at")
    finally:
        conn.close()

    by_story: dict[str, list[dict[str, Any]]] = {story["slug"]: [] for story in stories}
    orphans: list[dict[str, Any]] = []
    for task in task_rows:
        by_story.get(task["story"], orphans).append(task)

    return {
        "stories": [
            {
                "slug": story["slug"],
                "title": story["title"],
                "description": story["description"],
                "requirements": json.loads(story["requirements"]),
                "tasks": by_story[story["slug"]],
            }
            for story in stories
        ],
        "orphan_tasks": orphans,
        "generated_at": generated_at,
    }


def tasks(
    db_path: Path,
    *,
    story: str | None = None,
    status: str | None = None,
) -> list[dict[str, Any]]:
    """Query task rows, optionally filtered.

    Takes no ``repo``: this is the read path the UI calls per keystroke, and it
    must not be able to trigger a scan. A missing index is a caller error, not
    something to paper over.

    Args:
        db_path: The index to read.
        story: Keep only tasks whose ``story`` equals this slug.
        status: Keep only tasks with this derived status — one of ``merged``,
            ``blocked``, ``review``, ``defect``, ``working``, ``draft``.

    Returns:
        Task rows ordered by priority then card number, each a dict with
        ``claims``, ``files`` and ``depends_on`` decoded back into lists. An
        unmatched filter yields an empty list.

    Raises:
        FileNotFoundError: If ``db_path`` does not exist. Run
            :func:`build_index` — the index is derived and cheap to rebuild.
        OSError: If the index cannot be read.
    """
    db_path = Path(db_path)
    if not db_path.exists():
        raise FileNotFoundError(f"{db_path}: no index here — run build_index() to create it")

    clauses: list[str] = []
    params: list[str] = []
    if story is not None:
        clauses.append("story = ?")
        params.append(story)
    if status is not None:
        clauses.append("status = ?")
        params.append(status)
    where = f"WHERE {' AND '.join(clauses)} " if clauses else ""

    conn = _connect(db_path)
    try:
        cursor = conn.execute(f"SELECT * FROM tasks {where}{_TASK_ORDER}", params)
        return [_task_dict(row) for row in cursor]
    finally:
        conn.close()


# --- scanning ---------------------------------------------------------------


def _story_front(path: Path) -> tuple[dict[str, Any], list[str]]:
    """Frontmatter for a requirements file, in either shape it is written in.

    Task briefs carry a `---` block because a machine writes and reads them.
    A requirements file is read by PEOPLE first, and product writes it the way
    a person would: an `# H1` for the title, then bare `story:` / `depends:`
    lines, then prose. Nothing ever told product otherwise — product.sh's
    prompt and .agents/roles/product.md both say which files to write and
    never what shape the front of one takes.

    So the first story product ever wrote 500'd the whole board:
    "no `---` frontmatter block on the first line". Not one requirement, not
    one story — `/api/state` raises, so every project with such a file showed
    the owner an error instead of their work.

    Fenced frontmatter still wins where it exists. Where it does not, the H1 is
    the title and any `key: value` line above the first `##` section is read
    the same way. A file with neither is still an error: `_require` will say
    the title is missing, which is the honest complaint.
    """
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    if lines and lines[0].strip() == _FENCE:
        return _read_frontmatter(path)

    data: dict[str, Any] = {}
    for raw in lines:
        stripped = raw.strip()
        if stripped.startswith("## "):
            break                       # prose begins; the front matter is over
        if stripped.startswith("# ") and "title" not in data:
            data["title"] = stripped[2:].strip()
            continue
        key, sep, value = stripped.partition(":")
        if sep and key and " " not in key.strip() and not key.startswith("#"):
            data.setdefault(key.strip(), value.strip())
    return data, lines


def _scan_stories(repo: Path) -> list[dict[str, Any]]:
    """Read every ``requirements/<story>.md`` into a story row.

    ``index.md`` is skipped by name: STRUCTURE.md reserves it for the generated
    story index, which carries no frontmatter and is not a story.
    """
    rows: list[dict[str, Any]] = []
    for path in sorted((repo / "requirements").glob("*.md")):
        if path.name == _INDEX:
            continue
        frontmatter, body = _story_front(path)
        _require(frontmatter, ("title",), path)
        rows.append(
            {
                "slug": path.stem,
                "title": _text(frontmatter["title"]),
                "description": _text(frontmatter.get("description", "")),
                "requirements": json.dumps(_requirements(body)),
                "path": _relative(path, repo),
            }
        )
    return rows


def _scan_tasks(repo: Path) -> list[dict[str, Any]]:
    """Read every ``tasks/<story>/<NNNN>-<slug>.md`` into a task row.

    The per-task derived fields are computed here, from the review thread, the
    task log and the ref directory — the three places that observe what has
    actually happened to the card.
    """
    max_cycles = _max_review_cycles(repo)
    branches = _branch_names(repo)

    rows: list[dict[str, Any]] = []
    for path in sorted((repo / "tasks").glob("*/*.md")):
        if path.name == _INDEX:
            continue
        frontmatter, _ = _read_frontmatter(path)
        # The NAME is the identity. `tasks/<story>/<NNNN>-<slug>.md` is the
        # convention the whole machine already reads a task by: base_ref takes
        # the number off the branch, check-decomp globs [0-9][0-9][0-9][0-9]-*,
        # and the stamper is handed the number directly. Product and the tech
        # lead write the frontmatter that carries DECISIONS — story, claims,
        # files, criteria — and leave identity to the filename, because nobody
        # ever told them to repeat it inside the file.
        #
        # The board alone demanded `task:` and `title:` keys, and raised
        # without them. /api/state raises as a whole, so one such file replaced
        # the owner's entire board with a parse error.
        frontmatter.setdefault("task", path.name.split("-", 1)[0])
        frontmatter.setdefault(
            "title", path.stem.split("-", 1)[-1].replace("-", " ").strip() or path.stem)
        _require(frontmatter, ("task", "story", "title"), path)

        number = _card_number(frontmatter["task"])
        review_path = _live_review(repo, number)
        cycles, verdict = _review_state(review_path)
        requested = _start_requested(review_path)
        landed = _has_landed(review_path)
        log = _task_log(repo, number)
        branch = f"feature/CARD-{number}"
        on_a_branch = branch in branches

        status = _derive_status(
            log_status=_text(log.get("status", "")),
            review_cycles=cycles,
            verdict=verdict,
            on_a_branch=on_a_branch,
            max_cycles=max_cycles,
            requested=requested,
            landed=landed,
        )
        rows.append(
            {
                "id": number,
                "slug": _task_slug(path),
                "story": _text(frontmatter["story"]),
                "title": _text(frontmatter["title"]),
                "claims": json.dumps(_as_list(frontmatter.get("claims", []))),
                "files": json.dumps(_as_list(frontmatter.get("files", []))),
                "depends_on": json.dumps(_as_list(frontmatter.get("depends_on", []))),
                "tier": _as_int(frontmatter.get("tier")),
                "priority": _text(frontmatter.get("priority", "")) or None,
                "status": status,
                # The journal wins. Assignment is a DECISION with no
                # observable source, so a rebuild must REPLAY it — deriving
                # afresh would silently undo every hand-made assignment the
                # moment anything rebuilt the index, which is the one way a
                # derived store can lie about a stored fact.
                "assignee": _journaled_assignee(repo, number)
                or _derive_assignee(
                    status=status,
                    verdict=verdict,
                    on_a_branch=on_a_branch,
                    commits=_as_list(log.get("commits", [])),
                ),
                "review_cycles": cycles,
                "branch": branch if on_a_branch else None,
                "path": _relative(path, repo),
            }
        )
    return rows


def _task_log(repo: Path, number: str) -> dict[str, Any]:
    """Return the frontmatter of ``logs/tasks/<number>-*.md``, or ``{}``."""
    for path in sorted((repo / "logs" / "tasks").glob(f"{number}-*.md")):
        frontmatter, _ = _read_frontmatter(path)
        return frontmatter
    return {}


def _review_state(path: Path) -> tuple[int, str | None]:
    """Return ``(review_cycles, last verdict line)`` for one review thread.

    ``review_cycles`` is the number of ``[DEFECT`` lines — the count *is* the
    thread, so there is no counter to increment and nothing that can disagree
    with what a human reads in the file. An absent thread is zero cycles, not
    an error: every card starts without one.
    """
    if not path.is_file():
        return 0, None

    cycles = 0
    verdict: str | None = None
    # errors="replace". The journal is appended to by two shell scripts and two
    # agents, and one invalid byte in it used to raise straight out of here and
    # blank the ENTIRE board — every project, every card — because state() has
    # no per-file recovery. A corrupt byte should cost one unreadable line, not
    # the thing you look at to find out what is wrong.
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.rstrip()
        if line.startswith(_DEFECT_PREFIX):
            cycles += 1
        if _VERDICT.match(line):
            verdict = line
        elif line.startswith(_ANSWER_PREFIX):
            # An answer names the question it settles. Without the id every
            # answer cleared every open question, so answering one of two would
            # have sent the task back to work with the other still unanswered.
            m = re.search(r"\bq=(q[0-9a-f]+)", line)
            if m and verdict is not None and _question_id(verdict) != m.group(1):
                continue          # a different question; this one still stands
            # A question with an answer under it is settled. Clearing the
            # verdict here is what lets the card move: a [SCOPE] is answered by
            # a human and by nobody else, so without this the board derived
            # `blocked` forever from a verdict that had already been answered,
            # went on offering an Answer button for a question just answered,
            # and the dispatcher never picked the task up because it saw an
            # open question too.
            #
            # Only the verdict clears. `cycles` counts the whole argument and
            # is what escalates at the cap; answering one round does not
            # forgive the rounds before it.
            verdict = None
    return cycles, verdict


# --- derivation -------------------------------------------------------------


def worktrees(repo: Path) -> list[Path]:
    """Every checkout sharing this repo's history, the repo itself first.

    The loop runs in a worktree under the worker's own home, so a task in
    flight writes its review THERE. Reading only the repo's copy meant the
    board never saw a verdict until the branch merged — a task sat at
    `working` through its entire review, including after QA had failed it.

    Read from the ref store rather than by running `git worktree list`:
    `<git-dir>/worktrees/<name>/gitdir` holds each checkout's `.git` path.
    """
    out = [repo]
    git_dir = _git_common_dir(repo)
    if git_dir is None:
        return out
    base = git_dir / "worktrees"
    try:
        entries = sorted(base.iterdir()) if base.is_dir() else []
    except OSError:
        return out
    for entry in entries:
        try:
            path = Path((entry / "gitdir").read_text(encoding="utf-8").strip()).parent
            if path.is_dir():
                out.append(path)
        except OSError:
            continue
    return out


def _live_review(repo: Path, number: str) -> Path:
    """The newest copy of a task's review thread, wherever it is being written.

    The worktree's copy wins while the task is in flight; the repo's is what
    remains once it merges.
    """
    # The project's copy wins outright. The journal lives there now — qa.sh
    # and run.sh resolve it through the shared git dir — so a copy inside a
    # worktree is a historical artefact of the days when it did not, and
    # picking whichever was touched most recently is how the board came to
    # show a thread with QA's entire review missing.
    here = repo / "review" / f"{number}.md"
    if here.is_file():
        return here
    for tree in worktrees(repo):
        candidate = tree / "review" / f"{number}.md"
        if candidate.is_file():
            return candidate
    return here


def _has_landed(review: Path) -> bool:
    """Has this task been merged into its story branch?"""
    try:
        return any(
            line.startswith(MERGED_PREFIX)
            for line in review.read_text(encoding="utf-8", errors="replace").splitlines()
        )
    except OSError:
        return False


def _start_requested(review: Path) -> bool:
    """Has a human asked for this task to start?

    Derived like everything else here: the Start button appends the note to
    the journal, and its presence IS the queue. A separate queue file would be
    a second place to look and a second thing to go stale.
    """
    try:
        return START_NOTE in review.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False


def _derive_status(
    *,
    log_status: str,
    review_cycles: int,
    verdict: str | None,
    on_a_branch: bool,
    max_cycles: int,
    requested: bool = False,
    landed: bool = False,
) -> str:
    """Derive a task's status from observable state, in strict precedence.

    ``merged`` beats everything: a merged card's review history is history.
    ``blocked`` comes next because the cap is an escalation — a card at the cap
    belongs to a human whatever its last verdict said, which is exactly the
    branch qa.sh takes before it reads the thread at all.
    """
    if log_status == "merged":
        return "merged"
    # Landed on its story branch, waiting on the human to take the story to
    # main. Ranked above the cycle cap and the verdicts because it is later
    # than all of them: the argument is over.
    if landed:
        return "landed"
    if review_cycles >= max_cycles:
        return "blocked"
    if verdict is not None:
        if verdict.startswith(_READY_PREFIX):
            return "review"
        # A scope finding is a question about the requirement, and qa.sh routes
        # it to a human rather than back to the worker — there is nothing for
        # the worker to do with "no card owns this wiring". Without this the
        # card fell through to `working` and the board said the worker had it
        # while the attention list, reading the same journal, called it P1
        # input-required. Two answers from one file is worse than either.
        if verdict.startswith((_SCOPE_PREFIX, _CLARIFY_PREFIX)):
            return "blocked"
        if verdict.startswith(_DEFECT_PREFIX):
            return "defect"
        # Sent back by the tech lead. "defect" is already the board's word for
        # "an agent is fixing it", which is exactly true of all three — so this
        # reuses it rather than inventing colours the office must learn.
        if verdict.startswith(_SENT_BACK_PREFIXES):
            return "defect"
        # Past every review and not yet merged. This needs its own status:
        # while it read as "review" it was indistinguishable from a task QA was
        # still looking at, and the reason the tech lead exists is that a human
        # should not be the first to read the code — so the board has to be able
        # to show that reading has happened.
        if verdict.startswith(_APPROVED_PREFIXES):
            return "approved"
    if on_a_branch:
        return "working"
    # Asked for, but nothing has started it. Distinct from draft, because
    # offering Start on a task already queued is how a button looks broken.
    if requested:
        return "queued"
    return "draft"


def _journaled_assignee(repo: Path, number: str) -> str | None:
    """The last [ASSIGN] recorded for this task, or None.

    Last one wins: the orchestrator and a person write to the same thread, so
    whoever moved the card most recently is who it sits with. That is also
    what the thread reads like to a human, which is the point of journaling
    it rather than keeping a field somewhere.
    """
    # Same as the status: the live copy is in the worktree while the task is
    # in flight, so an assignment QA or the orchestrator made mid-task would
    # otherwise be invisible until merge.
    review = _live_review(repo, number)
    if not review.is_file():
        return None
    try:
        lines = review.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None
    for line in reversed(lines):
        if line.startswith(ASSIGN_PREFIX):
            parts = line[len(ASSIGN_PREFIX):].strip().split()
            if parts:
                return parts[0]
    return None


def _derive_assignee(
    *,
    status: str,
    verdict: str | None,
    on_a_branch: bool,
    commits: list[str],
) -> str:
    """Derive who owns a task next.

    ``human`` for anything only a human can answer — work waiting to be merged,
    a card at the escalation cap, or a ``[SCOPE`` verdict, which is a
    requirement question and terminates at the human by constitution.

    ``qa`` needs a branch and green checks. Green is not directly observable
    from the files, and running the oracle here is not an option — it must stay
    the thing a gate runs, offline, and this module starts no child process. The
    proxy is the task log's ``commits:``, because a worker only commits once
    ``checks.sh`` exits 0; a card with a recorded commit reached green at least
    once. A ``[DEFECT`` verdict withdraws that claim — independent verification
    has since said the code is wrong — and a merged card has nothing left to
    verify, so neither is offered to QA.

    Everything else is ``delivery``: the work is not finished.
    """
    # `approved` belongs here, and leaving it out was a straight regression.
    # Before the tech lead existed, [APPROVE] was not a verdict this module
    # recognised, so the last verdict was the [READY] above it, the status was
    # `review`, and this returned "human" — the card sat in the board's "On
    # your desk". Teaching _VERDICT the new words moved it to `approved`,
    # which this had never heard of, so it fell through to the qa branch: the
    # desk that had just passed it got it back, and claim() would re-dispatch
    # it to QA. A status strictly LATER in the pipeline than `review` cannot
    # be assigned earlier than `review` is.
    if status in ("review", "approved", "blocked") or (verdict or "").startswith(
            _SCOPE_PREFIX):
        return "human"
    checks_are_green = bool(commits) and status not in ("defect", "merged")
    if on_a_branch and checks_are_green:
        return "qa"
    return "delivery"


def _requirements(body: list[str]) -> list[dict[str, str]]:
    """Extract ``**REQ-###** — ...`` requirements from a story body.

    A requirement's text runs to the next blank line, so the EARS phrasing —
    which the repo wraps across three lines — survives as one string rather
    than as its first line.
    """
    found: list[dict[str, str]] = []
    current: dict[str, str] | None = None
    for raw in body:
        line = raw.strip()
        match = _REQ_LINE.match(line)
        if match:
            current = {"id": match.group(1), "text": match.group(2).strip()}
            found.append(current)
            continue
        if current is None:
            continue
        if not line or line.startswith(("#", "**", "-", "|")):
            current = None
            continue
        current["text"] = f"{current['text']} {line}".strip()
    return found


def _max_review_cycles(repo: Path) -> int:
    """Read ``MAX_REVIEW_CYCLES`` from ``factory.conf``.

    Read, never hardcoded: the cap is product-owned, and a board that carried
    its own copy would draw a card as blocked while qa.sh kept reviewing it.
    """
    conf = repo / "factory.conf"
    if not conf.is_file():
        return DEFAULT_MAX_REVIEW_CYCLES
    for raw in conf.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line.startswith("MAX_REVIEW_CYCLES="):
            continue
        value = line.split("=", 1)[1].split("#", 1)[0].strip().strip("\"'")
        if value.isdigit():
            return int(value)
    return DEFAULT_MAX_REVIEW_CYCLES


def _branch_names(repo: Path) -> frozenset[str]:
    """Return every local branch name, read straight out of the ref store.

    Loose refs under ``refs/heads`` plus ``packed-refs``, because git keeps
    branches in either and a branch that has been packed is no less real. Read
    rather than asked for: this module starts no child process, so that the
    index has no dependency the offline gates do not already have.
    """
    git_dir = _git_common_dir(repo)
    if git_dir is None:
        return frozenset()

    names: set[str] = set()
    heads = git_dir / "refs" / "heads"
    if heads.is_dir():
        names.update(
            ref.relative_to(heads).as_posix() for ref in heads.rglob("*") if ref.is_file()
        )

    packed = git_dir / "packed-refs"
    if packed.is_file():
        for raw in packed.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            # `^<sha>` is the peeled target of the tag above it, never a branch.
            if not line or line.startswith(("#", "^")):
                continue
            _, _, ref = line.partition(" ")
            if ref.startswith("refs/heads/"):
                names.add(ref[len("refs/heads/") :])
    return frozenset(names)


def _git_common_dir(repo: Path) -> Path | None:
    """Locate the git directory holding ``refs/heads`` for ``repo``.

    In a linked worktree — which is how the factory runs a card — ``.git`` is a
    file pointing at ``…/.git/worktrees/<name>``, and that directory's
    ``commondir`` points on to the shared store where branches actually live.
    Stopping at the first hop would report every branch as absent, and every
    card as a draft.
    """
    dot_git = repo / ".git"
    if dot_git.is_dir():
        git_dir = dot_git
    elif dot_git.is_file():
        pointer = dot_git.read_text(encoding="utf-8").strip()
        prefix = "gitdir:"
        if not pointer.startswith(prefix):
            return None
        git_dir = _resolve(repo, pointer[len(prefix) :].strip())
    else:
        return None

    common = git_dir / "commondir"
    if common.is_file():
        git_dir = _resolve(git_dir, common.read_text(encoding="utf-8").strip())
    return git_dir


def _resolve(base: Path, target: str) -> Path:
    """Resolve ``target``, which git writes as either absolute or relative."""
    path = Path(target)
    return path if path.is_absolute() else (base / path).resolve()


# --- frontmatter ------------------------------------------------------------


def _read_frontmatter(path: Path) -> tuple[dict[str, Any], list[str]]:
    """Split a markdown file into its frontmatter and its body lines.

    Accepts the shapes ``scripts/lib.sh`` accepts and no more: ``key: value``,
    ``key: [a, b]``, and a block sequence of ``- item`` lines under a bare
    ``key:``. Anything else raises rather than parsing half of it — a value
    read as empty would show on the board as a task with no title.

    Args:
        path: The markdown file to read.

    Returns:
        The frontmatter mapping, and the body lines that follow the closing
        fence.

    Raises:
        MalformedFrontmatter: If the block is absent, unterminated, or holds a
            line outside the accepted shapes. The message names the file and
            the line number.
        OSError: If the file cannot be read.
    """
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    if not lines or lines[0].strip() != _FENCE:
        raise MalformedFrontmatter(path, "no `---` frontmatter block on the first line")

    data: dict[str, Any] = {}
    pending: str | None = None  # the key a block sequence would attach to

    for number, raw in enumerate(lines[1:], start=2):
        line = raw.rstrip()
        stripped = line.strip()
        if stripped == _FENCE:
            return data, lines[number:]
        if not stripped:
            continue

        if stripped.startswith("- "):
            if pending is None:
                raise MalformedFrontmatter(
                    path, f"line {number}: list item under no key: {stripped!r}"
                )
            if not isinstance(data[pending], list):
                data[pending] = []
            data[pending].append(_unquote(stripped[2:]))
            continue

        match = _FM_KEY.match(line)
        if match is None:
            raise MalformedFrontmatter(path, f"line {number}: not `key: value`: {stripped!r}")
        key, value = match.group(1), match.group(2)
        if value is None or not value.strip():
            # Either an empty value or the head of a block sequence. Which one
            # it is only becomes knowable on the next line.
            data[key] = ""
            pending = key
        else:
            data[key] = _scalar(value)
            pending = None

    raise MalformedFrontmatter(path, "frontmatter block is never closed by `---`")


def _scalar(raw: str) -> Any:
    """Read one frontmatter value: an inline list, or a string."""
    text = raw.strip()
    if text.startswith("[") and text.endswith("]"):
        inner = text[1:-1].strip()
        return [_unquote(item) for item in inner.split(",") if item.strip()] if inner else []
    return _unquote(text)


def _unquote(raw: str) -> str:
    """Strip one matching pair of surrounding quotes, as ``fm()`` does."""
    text = raw.strip()
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        return text[1:-1]
    return text


def _require(frontmatter: dict[str, Any], keys: tuple[str, ...], path: Path) -> None:
    """Raise unless every key in ``keys`` carries a value.

    Missing keys are reported together. A board built from files with holes in
    them is worse than one that will not build: the holes are invisible.
    """
    missing = [key for key in keys if not frontmatter.get(key)]
    if missing:
        plural = "key" if len(missing) == 1 else "keys"
        raise MalformedFrontmatter(path, f"missing required {plural}: {', '.join(missing)}")


# --- small conversions ------------------------------------------------------


def _text(value: Any) -> str:
    """Flatten a frontmatter value to a string; a list joins with commas."""
    if isinstance(value, list):
        return ", ".join(str(item) for item in value)
    return str(value).strip()


def _as_list(value: Any) -> list[str]:
    """Flatten a frontmatter value to a list of strings."""
    if isinstance(value, list):
        return [str(item).strip() for item in value]
    text = str(value).strip()
    return [text] if text else []


def _as_int(value: Any) -> int | None:
    """Read an integer frontmatter value, or ``None`` when it is not one."""
    text = _text(value) if value is not None else ""
    return int(text) if text.lstrip("-").isdigit() else None


def _card_number(value: Any) -> str:
    """Normalise a card number to the 4-digit form the filenames use.

    ``task: "0003"`` and ``task: 3`` have to land on the same string, because
    the number is what pairs a brief with ``logs/tasks/`` and ``review/``.
    """
    text = _text(value)
    return text.zfill(4) if text.isdigit() else text


def _task_slug(path: Path) -> str:
    """The ``<slug>`` half of a ``<NNNN>-<slug>.md`` task filename."""
    match = _TASK_FILENAME.match(path.stem)
    return match.group(2) if match else path.stem


def _relative(path: Path, repo: Path) -> str:
    """The path as written in the repo, so a row can be traced to its file."""
    try:
        return path.relative_to(repo).as_posix()
    except ValueError:
        return path.as_posix()


def _now() -> str:
    """The build time, in UTC, to the second."""
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


# --- database ---------------------------------------------------------------


def _connect(db_path: Path) -> sqlite3.Connection:
    """Open the index with rows that behave like mappings."""
    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    return conn


def _meta(conn: sqlite3.Connection, key: str) -> str:
    """Read one ``meta`` value, or ``""`` when it is absent."""
    row = conn.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
    return str(row["value"]) if row is not None else ""


def _task_dict(row: sqlite3.Row) -> dict[str, Any]:
    """Turn a task row into a dict, decoding the JSON list columns."""
    task = dict(row)
    for column in _JSON_COLUMNS:
        if column in task:
            task[column] = json.loads(task[column])
    return task


# ---------------------------------------------------------------------------
# Assignment — the work queue
#
# review_cycles and status are OBSERVATIONS: count the [DEFECT] lines, look for
# a branch. They stay derived because they cannot then drift.
#
# Assignment is a DECISION. It has no observable source, and deriving it only
# works while there is exactly one worker and one QA — the moment there are
# two workers, "who acts next" is genuinely state. So it is stored.
#
# But it is ALSO journaled into review/<NNNN>.md, so a rebuild replays it and
# the database stays reconstructable from the files. The queue is fast; the
# files remain the record. Neither is a second source of truth for the other:
# the journal is authoritative and the table is its index.
# ---------------------------------------------------------------------------



def _assign_line(agent: str, cycle: int, reason: str) -> str:
    """One journal line. Parsed back on rebuild, so the format is a contract."""
    return f"{ASSIGN_PREFIX} {agent} cycle={cycle} :: {reason}\n"


def assign(
    repo: Path, db_path: Path, task_id: str, agent: str, reason: str, *, cycle: int = 0
) -> None:
    """Hand a task to an agent: journal it, then index it.

    Journal FIRST. If the write to markdown fails there must be no row saying
    the task moved — a queue entry with no record behind it is exactly the
    drift this design refuses.
    """
    task_id = task_id.removeprefix("CARD-")
    review = repo / "review" / f"{task_id}.md"
    review.parent.mkdir(parents=True, exist_ok=True)
    with review.open("a", encoding="utf-8") as fh:
        fh.write(_assign_line(agent, cycle, reason))

    con = sqlite3.connect(db_path)
    try:
        con.execute(
            "UPDATE tasks SET assignee = ? WHERE id = ?", (agent, task_id)
        )
        con.commit()
    finally:
        con.close()


def claim(db_path: Path, agent: str) -> list[dict]:
    """Every task currently assigned to this agent, highest priority first.

    This is the whole interface an agent needs. A new role added later asks
    the same question and needs no change anywhere else — which is the reason
    assignment is a queue rather than a branch of if-statements in a loop.
    """
    return [
        t
        for t in tasks(db_path)
        if t.get("assignee") == agent and t.get("status") != "merged"
    ]
