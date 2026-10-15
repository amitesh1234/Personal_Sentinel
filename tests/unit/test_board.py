"""Unit coverage for :mod:`factory.board`.

The acceptance tests pin the requirement. These pin what makes the index safe:
that it is *derived*. A rebuild from nothing and a rebuild over the top agree,
every status is recomputed from the files rather than read from a column
somebody could have edited, and an unreadable file stops the build instead of
quietly leaving a task off the board.

Each test builds its own miniature repo. Status is a function of which files
exist, so a shared fixture would make "no review thread yet" untestable the
moment one test wrote one.
"""

import sqlite3
from pathlib import Path
from textwrap import dedent

import pytest

from factory.board import (
    DEFAULT_DB_PATH,
    MalformedFrontmatter,
    board,
    build_index,
    tasks,
)

REPO = Path(__file__).resolve().parents[2]

STORY = """\
---
type: Story
title: {title}
description: Letting a user reset a forgotten password.
---

# Story: {title}

## Requirements
{body}
"""

TASK = """\
---
task: "{number}"
story: {story}
title: Token expiry validation
claims: [REQ-006, REQ-007]
files: [src/auth/reset_tokens.py]
tier: 1
depends_on: ["0002"]
{extra}
---

## What this task does

Plain description.
"""

TASK_LOG = """\
---
type: Handover
card: "{number}"
title: Token expiry validation
req_ids: [REQ-006, REQ-007]
branch: feature/CARD-{number}
commits: {commits}
{extra}
---

## What changed

Plain description.
"""


def write(path: Path, text: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(dedent(text).lstrip("\n"), encoding="utf-8")
    return path


def make_repo(tmp_path: Path, *, max_review_cycles: int = 3) -> Path:
    """A repo with one story and one task, and nothing else that has happened."""
    repo = tmp_path / "repo"
    write(repo / "factory.conf", f'UNIT_CMD="pytest"\nMAX_REVIEW_CYCLES={max_review_cycles}\n')
    add_story(repo, "password-reset")
    add_task(repo, "0003", "password-reset")
    return repo


def add_story(repo: Path, slug: str, *, title: str = "Password reset", body: str = "") -> Path:
    return write(repo / "requirements" / f"{slug}.md", STORY.format(title=title, body=body))


def add_task(
    repo: Path,
    number: str,
    story: str,
    *,
    slug: str = "token-expiry",
    extra: str = "",
) -> Path:
    return write(
        repo / "tasks" / story / f"{number}-{slug}.md",
        TASK.format(number=number, story=story, extra=extra),
    )


def add_task_log(
    repo: Path,
    number: str,
    *,
    slug: str = "token-expiry",
    commits: str = "[]",
    extra: str = "",
) -> Path:
    return write(
        repo / "logs" / "tasks" / f"{number}-{slug}.md",
        TASK_LOG.format(number=number, commits=commits, extra=extra),
    )


def add_review(repo: Path, number: str, text: str) -> Path:
    return write(repo / "review" / f"{number}.md", text)


def add_branch(repo: Path, number: str) -> Path:
    """Write the loose ref git would write for ``feature/CARD-<NNNN>``."""
    ref = repo / ".git" / "refs" / "heads" / "feature" / f"CARD-{number}"
    ref.parent.mkdir(parents=True, exist_ok=True)
    ref.write_text("a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0\n", encoding="utf-8")
    return ref


def only_task(repo: Path, db: Path) -> dict:
    build_index(repo, db)
    found = tasks(db)
    assert len(found) == 1, found
    return found[0]


def status_of(repo: Path, db: Path) -> str:
    return str(only_task(repo, db)["status"])


def assignee_of(repo: Path, db: Path) -> str:
    return str(only_task(repo, db)["assignee"])


# --- derived, not stored ----------------------------------------------------


def test_rebuild_after_deleting_the_db_reproduces_it(tmp_path: Path) -> None:
    """The property the whole design rests on: delete it, get it back."""
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] wrong boundary\n")
    db = tmp_path / "board.db"

    build_index(repo, db)
    before = board(repo, db)

    db.unlink()
    build_index(repo, db)
    after = board(repo, db)

    assert after["stories"] == before["stories"]
    assert after["orphan_tasks"] == before["orphan_tasks"]


def test_rebuilding_over_an_existing_db_is_idempotent(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    db = tmp_path / "board.db"

    build_index(repo, db)
    first = board(repo, db)
    build_index(repo, db)
    second = board(repo, db)

    assert second["stories"] == first["stories"]
    assert len(tasks(db)) == 1, "a rebuild must replace rows, not append them"


def test_board_builds_the_index_when_it_is_absent(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    db = tmp_path / ".board" / "board.db"

    got = board(repo, db)

    assert db.exists()
    assert [story["slug"] for story in got["stories"]] == ["password-reset"]


def test_generated_at_records_the_build_not_the_read(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    db = tmp_path / "board.db"
    build_index(repo, db)
    assert board(repo, db)["generated_at"] == board(repo, db)["generated_at"]


# --- review_cycles ----------------------------------------------------------


def test_review_cycles_counts_defect_lines(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_review(
        repo,
        "0003",
        "[DEFECT:P1:REQ-006] one\nprose in between\n[DEFECT:P1:REQ-006] two\n",
    )
    assert only_task(repo, tmp_path / "board.db")["review_cycles"] == 2


def test_review_cycles_is_zero_when_there_is_no_thread(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    assert not (repo / "review").exists()
    assert only_task(repo, tmp_path / "board.db")["review_cycles"] == 0


def test_review_cycles_is_zero_for_an_empty_thread(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_review(repo, "0003", "")
    assert only_task(repo, tmp_path / "board.db")["review_cycles"] == 0


def test_a_defect_quoted_mid_line_is_not_a_cycle(tmp_path: Path) -> None:
    """qa.sh anchors its count at column 0; counting elsewhere would inflate it."""
    repo = make_repo(tmp_path)
    add_review(repo, "0003", "the earlier [DEFECT:P1:REQ-006] said otherwise\n[READY]\n")
    assert only_task(repo, tmp_path / "board.db")["review_cycles"] == 0


# --- status precedence ------------------------------------------------------


def test_status_is_draft_when_nothing_has_happened(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    assert status_of(repo, tmp_path / "board.db") == "draft"


def test_status_is_working_when_a_branch_exists(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    assert status_of(repo, tmp_path / "board.db") == "working"


def test_status_is_working_for_a_packed_branch(tmp_path: Path) -> None:
    """A packed ref is no less a branch than a loose one."""
    repo = make_repo(tmp_path)
    write(
        repo / ".git" / "packed-refs",
        "# pack-refs with: peeled fully-peeled sorted\n"
        "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0 refs/heads/feature/CARD-0003\n",
    )
    assert status_of(repo, tmp_path / "board.db") == "working"


def test_a_branch_for_another_card_does_not_count(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0004")
    assert status_of(repo, tmp_path / "board.db") == "draft"


def test_status_is_defect_when_the_last_verdict_is_a_defect(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_review(repo, "0003", "[READY]\n[DEFECT:P1:REQ-006] regressed\n")
    assert status_of(repo, tmp_path / "board.db") == "defect"


def test_status_is_review_when_the_last_verdict_is_ready(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] fixed since\n[READY] verified\n")
    assert status_of(repo, tmp_path / "board.db") == "review"


def test_a_thread_with_no_verdict_yet_falls_through(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_review(repo, "0003", "reading the diff now\n")
    assert status_of(repo, tmp_path / "board.db") == "working"


def test_status_is_blocked_at_the_cap(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] a\n" * 3)
    assert status_of(repo, tmp_path / "board.db") == "blocked"


def test_one_cycle_below_the_cap_is_still_a_defect(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] a\n" * 2)
    assert status_of(repo, tmp_path / "board.db") == "defect"


def test_the_cap_is_read_from_factory_conf(tmp_path: Path) -> None:
    """Two defects block a repo whose cap is 2 — the board cannot hold its own."""
    repo = make_repo(tmp_path, max_review_cycles=2)
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] a\n" * 2)
    assert status_of(repo, tmp_path / "board.db") == "blocked"


def test_status_is_merged_when_the_task_log_says_so(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_task_log(repo, "0003", extra="status: merged\nmerged_at: 2026-09-19T14:00:00Z")
    assert status_of(repo, tmp_path / "board.db") == "merged"


def test_merged_outranks_the_review_cap(tmp_path: Path) -> None:
    """A merged card's review history is history, not a live escalation."""
    repo = make_repo(tmp_path)
    add_task_log(repo, "0003", extra="status: merged")
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] a\n" * 4)
    assert status_of(repo, tmp_path / "board.db") == "merged"


def test_an_unmerged_task_log_does_not_make_a_card_merged(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_task_log(repo, "0003", extra="status: blocked-on-environment")
    assert status_of(repo, tmp_path / "board.db") == "draft"


# --- assignee ---------------------------------------------------------------


def test_review_is_assigned_to_the_human(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_review(repo, "0003", "[READY] verified\n")
    assert assignee_of(repo, tmp_path / "board.db") == "human"


def test_blocked_is_assigned_to_the_human(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] a\n" * 3)
    assert assignee_of(repo, tmp_path / "board.db") == "human"


def test_a_scope_verdict_is_assigned_to_the_human(tmp_path: Path) -> None:
    """A requirement question terminates at the human — constitution, rule 4."""
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_task_log(repo, "0003", commits="[a3f9c21]")
    add_review(repo, "0003", "[SCOPE:P1:REQ-006] the requirement does not say\n")
    assert assignee_of(repo, tmp_path / "board.db") == "human"


def test_a_committed_branch_is_assigned_to_qa(tmp_path: Path) -> None:
    """A worker only commits once checks.sh exits 0 — that is the green signal."""
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_task_log(repo, "0003", commits="[a3f9c21]")
    assert assignee_of(repo, tmp_path / "board.db") == "qa"


def test_a_branch_with_no_commit_yet_stays_with_delivery(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_task_log(repo, "0003")
    assert assignee_of(repo, tmp_path / "board.db") == "delivery"


def test_a_defect_goes_back_to_delivery(tmp_path: Path) -> None:
    """qa.sh exits 3 on a defect: the worker runs again, not QA."""
    repo = make_repo(tmp_path)
    add_branch(repo, "0003")
    add_task_log(repo, "0003", commits="[a3f9c21]")
    add_review(repo, "0003", "[DEFECT:P1:REQ-006] off by one\n")
    assert assignee_of(repo, tmp_path / "board.db") == "delivery"


def test_a_draft_belongs_to_delivery(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    assert assignee_of(repo, tmp_path / "board.db") == "delivery"


# --- board(): story to task nesting -----------------------------------------


def test_tasks_nest_under_their_story(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_task(repo, "0004", "password-reset", slug="token-issue")
    add_story(repo, "audit-log", title="Audit log")
    add_task(repo, "0005", "audit-log", slug="append-only")

    got = board(repo, tmp_path / "board.db")

    nested = {
        story["slug"]: [task["id"] for task in story["tasks"]] for story in got["stories"]
    }
    assert nested == {"audit-log": ["0005"], "password-reset": ["0003", "0004"]}
    assert got["orphan_tasks"] == []


def test_a_story_with_no_tasks_still_appears(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_story(repo, "audit-log", title="Audit log")

    got = board(repo, tmp_path / "board.db")

    empty = [story for story in got["stories"] if story["slug"] == "audit-log"]
    assert empty and empty[0]["tasks"] == []


def test_a_task_with_no_story_is_reported_not_dropped(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_task(repo, "0009", "no-such-story", slug="orphan")

    got = board(repo, tmp_path / "board.db")

    nested = [task["id"] for story in got["stories"] for task in story["tasks"]]
    assert nested == ["0003"], "an orphan must not be nested under a story it does not name"
    assert [task["id"] for task in got["orphan_tasks"]] == ["0009"]
    assert got["orphan_tasks"][0]["story"] == "no-such-story"
    assert len(tasks(tmp_path / "board.db")) == 2, "and it must still be indexed"


def test_story_fields_come_through(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    story = board(repo, tmp_path / "board.db")["stories"][0]
    assert story["title"] == "Password reset"
    assert story["description"] == "Letting a user reset a forgotten password."


def test_requirements_are_read_from_the_story_body(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_story(
        repo,
        "password-reset",
        body=(
            "\n**REQ-006** — WHEN a reset token is older than 30 minutes\n"
            "THE SYSTEM SHALL reject it with 401.\n"
            "\n**REQ-007** — WHEN the token is unknown\n"
            "THE SYSTEM SHALL reject it with 401.\n"
        ),
    )

    requirements = board(repo, tmp_path / "board.db")["stories"][0]["requirements"]

    assert [req["id"] for req in requirements] == ["REQ-006", "REQ-007"]
    assert requirements[0]["text"] == (
        "WHEN a reset token is older than 30 minutes THE SYSTEM SHALL reject it with 401."
    )


def test_task_list_fields_decode_back_into_lists(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    task = only_task(repo, tmp_path / "board.db")
    assert task["claims"] == ["REQ-006", "REQ-007"]
    assert task["files"] == ["src/auth/reset_tokens.py"]
    assert task["depends_on"] == ["0002"]
    assert task["tier"] == 1
    assert task["priority"] is None
    assert task["path"] == "tasks/password-reset/0003-token-expiry.md"


# --- tasks(): filtering -----------------------------------------------------


def test_filtering_by_story(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_story(repo, "audit-log", title="Audit log")
    add_task(repo, "0005", "audit-log", slug="append-only")
    db = tmp_path / "board.db"
    build_index(repo, db)

    assert [task["id"] for task in tasks(db, story="audit-log")] == ["0005"]
    assert [task["id"] for task in tasks(db, story="password-reset")] == ["0003"]
    assert tasks(db, story="nope") == []


def test_filtering_by_status(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_task(repo, "0004", "password-reset", slug="token-issue")
    add_branch(repo, "0004")
    db = tmp_path / "board.db"
    build_index(repo, db)

    assert [task["id"] for task in tasks(db, status="working")] == ["0004"]
    assert [task["id"] for task in tasks(db, status="draft")] == ["0003"]
    assert tasks(db, status="merged") == []


def test_filtering_by_both(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_story(repo, "audit-log", title="Audit log")
    add_task(repo, "0005", "audit-log", slug="append-only")
    db = tmp_path / "board.db"
    build_index(repo, db)

    assert tasks(db, story="audit-log", status="working") == []
    assert [task["id"] for task in tasks(db, story="audit-log", status="draft")] == ["0005"]


def test_priority_orders_the_board_and_blanks_sort_last(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    add_task(repo, "0004", "password-reset", slug="p1", extra="priority: P1")
    add_task(repo, "0005", "password-reset", slug="p0", extra="priority: P0")
    db = tmp_path / "board.db"
    build_index(repo, db)

    assert [task["id"] for task in tasks(db)] == ["0005", "0004", "0003"]


def test_querying_a_missing_index_says_how_to_make_one(tmp_path: Path) -> None:
    with pytest.raises(FileNotFoundError) as excinfo:
        tasks(tmp_path / "nope.db")
    assert "build_index" in str(excinfo.value)


# --- schema -----------------------------------------------------------------


def test_the_schema_has_the_tables_and_indexes_the_board_queries(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    db = tmp_path / "board.db"
    build_index(repo, db)

    conn = sqlite3.connect(db)
    try:
        tables = {
            row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        indexes = {
            row[0]
            for row in conn.execute(
                "SELECT sql FROM sqlite_master WHERE type = 'index' AND tbl_name = 'tasks'"
                " AND sql IS NOT NULL"
            )
        }
    finally:
        conn.close()

    assert {"stories", "tasks"} <= tables
    for column in ("story", "status", "priority"):
        assert any(f"({column})" in sql for sql in indexes), f"no index on tasks.{column}"


def test_the_index_lives_somewhere_gitignored() -> None:
    """Committing it would create the second source of truth ADR-0007 refuses."""
    assert DEFAULT_DB_PATH.parts[0] == ".board"
    ignored = [line.strip() for line in (REPO / ".gitignore").read_text(encoding="utf-8").split()]
    assert ".board/" in ignored


# --- malformed input --------------------------------------------------------


def test_a_file_with_no_frontmatter_raises_with_its_name(tmp_path: Path) -> None:
    """Still no silent half-parse — but the boundary moved, deliberately.

    A requirements file is written by product the way a person writes one: an
    `# H1` and bare `key: value` lines, no `---` fence. Demanding the fence
    500'd the entire board on the first story product ever wrote. So the fence
    is optional and the TITLE is what is required: a file offering neither a
    `title:` key nor a heading still raises, and still names itself.
    """
    repo = make_repo(tmp_path)
    bad = write(repo / "requirements" / "broken.md", "no heading and no frontmatter here\n")

    with pytest.raises(MalformedFrontmatter) as excinfo:
        build_index(repo, tmp_path / "board.db")

    assert str(bad) in str(excinfo.value)
    assert excinfo.value.path == str(bad)


def test_an_unterminated_frontmatter_block_raises(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    bad = write(repo / "requirements" / "broken.md", "---\ntype: Story\ntitle: Broken\n")

    with pytest.raises(MalformedFrontmatter) as excinfo:
        build_index(repo, tmp_path / "board.db")

    assert str(bad) in str(excinfo.value)
    assert "never closed" in str(excinfo.value)


def test_a_line_that_is_not_a_key_raises_with_the_line_number(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    bad = write(repo / "requirements" / "broken.md", "---\ntype: Story\nthis is prose\n---\n")

    with pytest.raises(MalformedFrontmatter) as excinfo:
        build_index(repo, tmp_path / "board.db")

    assert str(bad) in str(excinfo.value)
    assert "line 3" in str(excinfo.value)


def test_a_task_missing_a_required_key_raises_rather_than_skipping(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    bad = write(
        repo / "tasks" / "password-reset" / "0004-nameless.md",
        '---\nclaims: [REQ-001]\n---\n\n## What this task does\n',
    )

    with pytest.raises(MalformedFrontmatter) as excinfo:
        build_index(repo, tmp_path / "board.db")

    assert str(bad) in str(excinfo.value)
    # `task` and `title` are no longer among them: the filename carries both,
    # which is how base_ref, check-decomp and the stamper already identify a
    # task. `story` is the one thing a filename cannot say, and a task that
    # does not say which story it serves cannot be placed on any board.
    assert "story" in str(excinfo.value)


def test_a_malformed_task_log_raises_too(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    bad = write(repo / "logs" / "tasks" / "0003-token-expiry.md", "no frontmatter\n")

    with pytest.raises(MalformedFrontmatter) as excinfo:
        build_index(repo, tmp_path / "board.db")

    assert str(bad) in str(excinfo.value)


def test_an_index_file_is_not_mistaken_for_a_card(tmp_path: Path) -> None:
    """``index.md`` is generated, carries no frontmatter, and is not a story."""
    repo = make_repo(tmp_path)
    write(repo / "requirements" / "index.md", "# Stories\n\n- password-reset\n")
    write(repo / "logs" / "tasks" / "index.md", "# Task logs\n\n- 0003 · Token expiry\n")

    got = board(repo, tmp_path / "board.db")

    assert [story["slug"] for story in got["stories"]] == ["password-reset"]


def test_a_block_sequence_reads_as_a_list(tmp_path: Path) -> None:
    repo = make_repo(tmp_path)
    write(
        repo / "tasks" / "password-reset" / "0003-token-expiry.md",
        """
        ---
        task: "0003"
        story: password-reset
        title: Token expiry validation
        claims:
          - REQ-006
          - REQ-007
        ---

        ## What this task does
        """,
    )
    assert only_task(repo, tmp_path / "board.db")["claims"] == ["REQ-006", "REQ-007"]


# --- the constraints this module is under -----------------------------------


def test_the_module_reaches_no_further_than_the_filesystem() -> None:
    """The index must never become a dependency the offline oracle lacks.

    ``checks.sh`` runs with no network and no secrets in any fresh worktree, so
    a board that fetched anything, or shelled out to git, would be unrunnable
    exactly where it matters most. Pinned here because the failure is invisible
    on a developer machine where the network happens to work.
    """
    import factory.board

    source = Path(factory.board.__file__).read_text(encoding="utf-8")
    forbidden = ("requests", "urllib", "http", "subprocess", "socket", "os.system", "popen")
    hits = [
        f"{number}: {line.strip()}"
        for number, line in enumerate(source.splitlines(), start=1)
        for token in forbidden
        if token in line.lower()
    ]
    assert hits == []


def test_the_real_repo_indexes(tmp_path: Path) -> None:
    """The repo itself is the one input this scanner must never choke on.

    It asserts nothing about WHAT is in the board: an empty factory is a
    legitimate state, and a test that needed work in flight would fail the
    moment the board was cleared — which is exactly what happened to the
    version of this test that asserted `stories` was non-empty.
    """
    got = board(REPO, tmp_path / "board.db")

    assert got["orphan_tasks"] == [], "every task under tasks/ names a story that exists"
    assert got["generated_at"]
    for story in got["stories"]:
        assert story["title"]
    assert all(task["status"] for story in got["stories"] for task in story["tasks"])


# --- the branch-name contract ---------------------------------------------
def test_the_branch_name_is_spelled_the_same_in_both_places() -> None:
    """Three things share this string and nothing checked the spelling.

    stamp-worktree.sh cuts it, board.py reads it to decide a task has started,
    gate 8 diffs against it. A slip produced a worker committing happily to a
    branch the board could not see — the task stayed `draft` and the only
    offered action stayed `Start`, forever.
    """
    board_src = (REPO / "src" / "factory" / "board.py").read_text(encoding="utf-8")
    stamp_src = (REPO / "setup" / "stamp-worktree.sh").read_text(encoding="utf-8")
    assert 'f"feature/CARD-{number}"' in board_src, "board.py changed its spelling"
    assert "feature/CARD-" in stamp_src, "the stamper no longer writes feature/CARD-"


def test_the_stamper_normalises_a_bare_number() -> None:
    """`stamp-worktree.sh 0003` must not cut `feature/0003`."""
    stamp_src = (REPO / "setup" / "stamp-worktree.sh").read_text(encoding="utf-8")
    assert "CARD-${" in stamp_src or 'CARD-$' in stamp_src, (
        "the stamper uses the id verbatim, so a bare number makes a branch "
        "board.py will never find"
    )


def test_a_scope_finding_stops_with_a_human_not_the_worker() -> None:
    """qa.sh routes [SCOPE] to a human: there is nothing for the worker to do
    with "no task owns this wiring". The card fell through to `working`, so
    the board said the worker had it while the attention list — reading the
    same journal — called it P1 input-required."""
    from factory.board import _derive_status
    got = _derive_status(
        log_status="open", review_cycles=1, verdict="[SCOPE:P1:REQ-002] who owns this?",
        on_a_branch=True, max_cycles=3,
    )
    assert got == "blocked", got


def test_a_defect_still_goes_back_to_the_worker() -> None:
    from factory.board import _derive_status
    assert _derive_status(
        log_status="open", review_cycles=1, verdict="[DEFECT:P1:REQ-002] wrong",
        on_a_branch=True, max_cycles=3,
    ) == "defect"


def test_an_answer_settles_the_question_above_it(tmp_path: Path) -> None:
    """A [SCOPE] is answered by a human and by nobody else. Without this the
    board derived `blocked` forever from a verdict already answered, went on
    offering an Answer button for a question just answered, and the dispatcher
    never picked the task up because it saw an open question too."""
    from factory.board import _review_state
    j = tmp_path / "0002.md"
    j.write_text(
        "[SCOPE:P1:REQ-002] Which reading?\n"
        "[ANSWER] cycle=0 :: human answered; see CARD-0002.md\n",
        encoding="utf-8",
    )
    _, verdict = _review_state(j)
    assert verdict is None, "the question is settled"


def test_a_verdict_after_an_answer_stands(tmp_path: Path) -> None:
    """The agents have moved since; that answer is spent."""
    from factory.board import _review_state
    j = tmp_path / "0003.md"
    j.write_text(
        "[SCOPE:P1:REQ-002] Which reading?\n"
        "[ANSWER] cycle=0 :: human answered\n"
        "[SCOPE:P1:REQ-002] A new one, about indentation.\n",
        encoding="utf-8",
    )
    _, verdict = _review_state(j)
    assert verdict is not None and verdict.startswith("[SCOPE")


def test_answering_one_round_does_not_forgive_the_rounds_before_it(tmp_path: Path) -> None:
    """cycles counts the whole argument and is what escalates at the cap."""
    from factory.board import _review_state
    j = tmp_path / "0004.md"
    j.write_text(
        "[DEFECT:P1:REQ-001] one\n[DEFECT:P1:REQ-001] two\n"
        "[SCOPE:P1:REQ-001] which?\n[ANSWER] cycle=0 :: answered\n",
        encoding="utf-8",
    )
    cycles, verdict = _review_state(j)
    assert cycles == 2 and verdict is None


def test_the_two_question_id_derivations_agree() -> None:
    """board.py cannot import api.py — the loop scripts read board and must not
    depend on the web server — so the derivation is duplicated. If these ever
    disagree, an answer stops matching the question it answered."""
    from factory.api import question_id
    from factory.board import _question_id
    for v in ("[SCOPE:P1:REQ-002] Who owns the wiring?",
              "[CLARIFY:P1:REQ-009] Which reading of the spec?",
              "no bracket at all"):
        assert question_id(v) == _question_id(v), v


def test_answering_one_of_two_questions_leaves_the_other_open(tmp_path: Path) -> None:
    """Without the id every answer cleared every open question, so answering
    one would have sent the task back to work with the other unanswered."""
    from factory.board import _question_id, _review_state
    open_q = "[SCOPE:P1:REQ-002] The second question, still open."
    other = "[SCOPE:P1:REQ-002] The first question."
    j = tmp_path / "0002.md"
    j.write_text(
        other + "\n"
        + open_q + "\n"
        + f"[ANSWER] q={_question_id(other)} cycle=0 :: human answered\n",
        encoding="utf-8",
    )
    _, verdict = _review_state(j)
    assert verdict == open_q, "an answer to a different question cleared this one"


def test_answering_the_standing_question_settles_it(tmp_path: Path) -> None:
    from factory.board import _question_id, _review_state
    q = "[SCOPE:P1:REQ-002] The only question."
    j = tmp_path / "0003.md"
    j.write_text(q + "\n" + f"[ANSWER] q={_question_id(q)} cycle=0 :: answered\n",
                 encoding="utf-8")
    _, verdict = _review_state(j)
    assert verdict is None


def test_an_answer_with_no_id_still_settles_an_old_thread(tmp_path: Path) -> None:
    """Threads written before question ids existed must keep reading right."""
    from factory.board import _review_state
    j = tmp_path / "0004.md"
    j.write_text("[SCOPE:P1:REQ-002] Old question.\n[ANSWER] cycle=0 :: answered\n",
                 encoding="utf-8")
    _, verdict = _review_state(j)
    assert verdict is None


def test_a_worker_question_blocks_the_card_like_qas_does(tmp_path: Path) -> None:
    """The board knew QA's three words and not the worker's one, so a task that
    had stopped to ask read as `working` with no Answer button — and the person
    who could unblock it was shown nothing. RAG-5 sat like that."""
    from factory.board import _derive_status, _review_state
    j = tmp_path / "0005.md"
    j.write_text("[CLARIFY] P1:REQ-010] names a search() that does not exist\n",
                 encoding="utf-8")
    _, verdict = _review_state(j)
    assert verdict is not None, "the board cannot see a worker question at all"
    assert _derive_status(log_status="open", review_cycles=0, verdict=verdict,
                          on_a_branch=True, max_cycles=3) == "blocked"


def test_an_answer_clears_a_worker_question_too(tmp_path: Path) -> None:
    from factory.board import _question_id, _review_state
    q = "[CLARIFY] P1:REQ-010] which reading?"
    j = tmp_path / "0006.md"
    j.write_text(q + "\n" + f"[ANSWER] q={_question_id(q)} cycle=0 :: answered\n",
                 encoding="utf-8")
    _, verdict = _review_state(j)
    assert verdict is None


def test_one_bad_byte_in_a_journal_does_not_blank_the_board(tmp_path: Path) -> None:
    """The journal is appended to by two shell scripts and two agents. QA's
    draft ended without a newline, the next append landed mid-line and split a
    box-drawing character in two — and board.py read it with no error handling,
    so one byte raised straight out of _review_state and blanked EVERY project
    and every card. The thing you look at to find out what is wrong is the
    thing that must not break when something is."""
    from factory.board import _review_state
    j = tmp_path / "0001.md"
    j.write_bytes(b"[DEFECT:P1:REQ-001] one\n\xe2\x94[READY] two\n")
    cycles, verdict = _review_state(j)   # must not raise — that is the whole test
    assert cycles == 1, "the readable lines are still read"
    # The corrupted line is NOT a verdict: it no longer starts with '[', so it
    # is ignored rather than half-parsed. Losing one line is the right cost.
    assert verdict == "[DEFECT:P1:REQ-001] one"


def test_qa_folds_its_draft_with_newlines_on_both_sides() -> None:
    """Without the trailing one the NEXT append glues onto the last line."""
    import re
    body = (REPO / "qa.sh").read_text(encoding="utf-8")
    m = re.search(r'\{ printf [^\n]*cat "\$DRAFT"[^\n]*\} >> "\$REVIEW"', body)
    assert m, "the fold changed shape"
    assert m.group(0).count("printf") == 2, f"only one newline guard: {m.group(0)}"


# --- the tech lead's verdicts, as the board sees them -----------------------
#
# All five were unknown to _VERDICT, so the last-verdict scan walked straight
# past a [REWORK] to the [READY] above it, and a task the tech lead had sent
# back still read as awaiting merge. Same shape as every other bug in this
# file's history: the right output produced and nothing able to receive it.
def test_a_rework_is_a_verdict_the_board_can_see() -> None:
    from factory.board import _VERDICT
    for line in ("[APPROVE] checked three criteria",
                 "[PREFERENCE] would have split it differently",
                 "[WEAK-TEST:REQ-007] never asserts the criterion",
                 "[REWORK:0010] src/x.py:3 — breaks on empty input",
                 "[SPLIT-WRONG] 0010 and 0012 leave a gap"):
        assert _VERDICT.match(line), line


def test_everything_the_tech_lead_sends_back_reads_as_defect() -> None:
    """Three verdicts, three different agents, one meaning to the board: an
    agent has it, not a human."""
    from factory.board import _derive_status
    base = {"log_status": "", "review_cycles": 0, "on_a_branch": True, "max_cycles": 3}
    for v in ("[WEAK-TEST:REQ-007] no assertion",
              "[REWORK:0010] src/x.py:3 — breaks when empty",
              "[SPLIT-WRONG] a gap between 0010 and 0012"):
        assert _derive_status(verdict=v, **base) == "defect", v


def test_approved_is_its_own_status_not_review() -> None:
    """While APPROVE read as "review" it was indistinguishable from a task QA
    was still looking at — and the reason the tech lead exists is that a human
    should not be the first to read the code, so the board has to show that the
    reading happened."""
    from factory.board import _derive_status
    base = {"log_status": "", "review_cycles": 0, "on_a_branch": True, "max_cycles": 3}
    assert _derive_status(verdict="[APPROVE] all three checked", **base) == "approved"
    assert _derive_status(verdict="[READY] qa passed it", **base) == "review"


def test_a_preference_does_not_block_the_merge() -> None:
    """A finding the tech lead could not tie to a file, a line and a
    consequence is recorded and carries no authority."""
    from factory.board import _derive_status
    base = {"log_status": "", "review_cycles": 0, "on_a_branch": True, "max_cycles": 3}
    assert _derive_status(verdict="[PREFERENCE] I would have named it x",
                          **base) == "approved"


def test_the_new_status_has_a_lamp_and_a_department_of_its_own() -> None:
    """An unknown status falls back to lamp "off" and department "product",
    which would have put a reviewed task in product's column with no light."""
    from factory.api import ANDON, DEPARTMENT
    assert ANDON["approved"] == "amber"
    assert DEPARTMENT["approved"] == "tech"


def test_the_cycle_cap_still_outranks_an_approval() -> None:
    """A task at the cap belongs to a human whatever the last verdict said."""
    from factory.board import _derive_status
    assert _derive_status(log_status="", review_cycles=3, verdict="[APPROVE] fine",
                          on_a_branch=True, max_cycles=3) == "blocked"


def test_merged_still_beats_everything() -> None:
    from factory.board import _derive_status
    assert _derive_status(log_status="merged", review_cycles=0,
                          verdict="[REWORK:0010] src/x.py:3 breaks",
                          on_a_branch=True, max_cycles=3) == "merged"


def test_a_requirements_file_product_wrote_is_readable(tmp_path: Path) -> None:
    """The first story product ever wrote 500'd the whole board.

    Task briefs carry `---` frontmatter because a machine writes and reads
    them. A requirements file is read by people first, and product writes it
    the way a person would — nothing ever told it otherwise. `/api/state`
    raises on a parse error, so one such file showed the owner an error
    instead of every project they had.
    """
    from factory.board import _story_front

    req = tmp_path / "ingest-documents.md"
    req.write_text(
        "# Ingest documents into a searchable chunk store\n"
        "\n"
        "story: ingest-documents-into-a-searchable-chunk-store\n"
        "depends: []\n"
        "\n"
        "## Why\n"
        "\n"
        "Support re-answers the same questions by hand.\n"
        "\n"
        "**REQ-001** — WHEN a folder is given THE SYSTEM SHALL ingest it.\n",
        encoding="utf-8",
    )
    front, body = _story_front(req)
    assert front["title"] == "Ingest documents into a searchable chunk store"
    assert front["story"] == "ingest-documents-into-a-searchable-chunk-store"
    assert any("REQ-001" in line for line in body), "the body must still carry the requirements"


def test_fenced_frontmatter_still_wins(tmp_path: Path) -> None:
    """Where a file does carry a `---` block, nothing about it changes."""
    from factory.board import _story_front

    req = tmp_path / "fenced.md"
    req.write_text(
        "---\ntitle: The fenced one\ndescription: still parsed\n---\n\nbody\n",
        encoding="utf-8",
    )
    front, body = _story_front(req)
    assert front["title"] == "The fenced one"
    assert front["description"] == "still parsed"
    assert "# " not in "".join(body)
