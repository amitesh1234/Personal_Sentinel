"""Story intake: the files it writes, and the ones it refuses to."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any

import pytest

from factory import intake, projects
from factory.telegram import Bot

REPO = Path(__file__).resolve().parents[2]


@pytest.fixture
def repo(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setenv(projects.ENV_ROOT, str(tmp_path / "root"))
    home = projects.create("Demo", self_repo=REPO, root=tmp_path)
    return Path(home["path"])


# --- ids -------------------------------------------------------------------
def test_req_ids_are_global_and_never_reused(repo: Path) -> None:
    intake.create_story(repo, "Login")
    intake.create_story(repo, "Billing")
    a = intake.add_requirements(repo, "login", ["WHEN x THE SYSTEM SHALL y"])
    b = intake.add_requirements(repo, "billing", ["WHEN p THE SYSTEM SHALL q"])
    assert a == ["REQ-001"] and b == ["REQ-002"], "ids restart per story"


def test_a_task_id_is_not_reused_after_its_file_is_gone(repo: Path) -> None:
    """A merged task leaves a log behind. Counting live files alone reissues its id."""
    (repo / "logs" / "tasks").mkdir(parents=True, exist_ok=True)
    (repo / "logs" / "tasks" / "0042-done.md").write_text("x", encoding="utf-8")
    assert intake.next_task_id(repo) == "0043"


def test_task_ids_are_global_across_stories(repo: Path) -> None:
    intake.create_story(repo, "Login")
    intake.create_story(repo, "Billing")
    a = intake.create_task(repo, "login", "First")
    b = intake.create_task(repo, "billing", "Second")
    assert a.name.startswith("0001-") and b.name.startswith("0002-")


# --- what gets written -----------------------------------------------------
def test_a_story_is_its_requirements_file(repo: Path) -> None:
    path = intake.create_story(repo, "Password reset", "Forgotten passwords.")
    assert path == repo / "requirements" / "password-reset.md"
    body = path.read_text(encoding="utf-8")
    assert "type: Story" in body
    assert "description: Forgotten passwords." in body


def test_a_second_story_with_the_same_name_is_refused(repo: Path) -> None:
    intake.create_story(repo, "Login")
    with pytest.raises(ValueError, match="already exists"):
        intake.create_story(repo, "Login")


def test_a_requirement_not_phrased_as_ears_is_phrased_not_dropped(repo: Path) -> None:
    """A wish typed in a hurry is still what the person meant.

    Left unphrased it is a gap the worker fills silently — the exact failure
    this factory exists to stop.
    """
    intake.create_story(repo, "Login")
    intake.add_requirements(repo, "login", ["tokens expire after an hour"])
    body = (repo / "requirements" / "login.md").read_text(encoding="utf-8")
    assert "THE SYSTEM SHALL tokens expire after an hour" in body
    assert "<trigger>" in body, "the missing half must be visible, not invented"


def test_a_task_carries_its_criteria_and_its_files(repo: Path) -> None:
    intake.create_story(repo, "Login")
    intake.add_requirements(repo, "login", ["WHEN a THE SYSTEM SHALL b"])
    path = intake.create_task(
        repo, "login", "Token issuer",
        claims=["REQ-001"], files=["src/a.py"], criteria=["One token per request"],
    )
    body = path.read_text(encoding="utf-8")
    assert 'task: "0001"' in body
    assert "claims: [REQ-001]" in body
    assert "files: [src/a.py]" in body
    assert "- One token per request" in body


def test_a_task_cannot_claim_a_requirement_that_does_not_exist(repo: Path) -> None:
    """Otherwise gate 6 hunts for an acceptance test for a REQ nobody wrote."""
    intake.create_story(repo, "Login")
    with pytest.raises(ValueError, match="REQ-999"):
        intake.create_task(repo, "login", "Ghost", claims=["REQ-999"])


def test_a_task_needs_its_story_first(repo: Path) -> None:
    with pytest.raises(ValueError, match="make the story first"):
        intake.create_task(repo, "nowhere", "Orphan")


def test_no_acceptance_test_is_written(repo: Path) -> None:
    """A stub that passes is worse than a missing file: gate 6 counts it."""
    intake.create_story(repo, "Login")
    intake.add_requirements(repo, "login", ["WHEN a THE SYSTEM SHALL b"])
    intake.create_task(repo, "login", "Work", claims=["REQ-001"])
    written = list((repo / "tests" / "acceptance").rglob("test_req_001*.py"))
    assert written == [], "the intake invented an acceptance test"


# --- the conversation ------------------------------------------------------
class Fake:
    def __init__(self) -> None:
        self.last = ""
        self.texts: list[str] = []
        self.n = 300

    def __call__(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        if method == "sendMessage":
            self.last = params["text"]
            self.texts.append(params["text"])
        if method == "createForumTopic":
            self.n += 1
            return {"ok": True, "result": {"message_thread_id": self.n}}
        return {"ok": True, "result": {}}


#: The command that opens this conversation.
#:
#: `/draftstory`, not `/newstory`. These six steps write requirements/ and
#: tasks/ directly, which skips product and so skips the whole spec stage —
#: nothing hardens the ask, no [CLARIFY] is ever raised. `/newstory` now files
#: an ask at inbox/ for product to interrogate; this path is the deliberate one,
#: for when you mean to write the requirements yourself.
BY_HAND = "/draftstory"


def _run(repo: Path, answers: list[str]) -> Fake:
    fake = Fake()
    bot = Bot(repo, {"TELEGRAM_CHAT_ID": "-1", "TELEGRAM_ALLOWED_USERS": "42"}, fake)
    bot.handle({"from": {"id": 42}, "chat": {"id": -1}, "text": BY_HAND})
    for answer in answers:
        bot.handle({
            "from": {"id": 42}, "chat": {"id": -1}, "text": answer,
            "reply_to_message": {"text": fake.last},
        })
    return fake


FULL = [
    "Password reset",
    "Forgotten passwords, by emailed link.",
    "WHEN a link is requested THE SYSTEM SHALL email a single-use token",
    "Token issuer",
    "src/auth/token.py, tests/unit/test_token.py",
    "REQ-001",
    "One token per request\nThe token is 32 bytes",
    "done",
]


def test_the_whole_conversation_writes_the_files(repo: Path) -> None:
    _run(repo, FULL)
    story = repo / "requirements" / "password-reset.md"
    task = repo / "tasks" / "password-reset" / "0001-token-issuer.md"
    assert story.is_file() and task.is_file()
    assert "REQ-001" in story.read_text(encoding="utf-8")
    body = task.read_text(encoding="utf-8")
    assert "- One token per request" in body
    assert "tests/unit/test_token.py" in body


def test_a_task_title_with_spaces_survives_the_tag(repo: Path) -> None:
    """The step tag admits no whitespace; fields are packed, not truncated."""
    _run(repo, FULL)
    assert (repo / "tasks" / "password-reset" / "0001-token-issuer.md").is_file()


def test_the_tag_is_not_broken_by_its_own_markup(repo: Path) -> None:
    """The tag is wrapped in <code>; a greedy \\S+ swallows the closing tag."""
    fake = _run(repo, [])
    from factory.telegram import STEP_TAG
    m = STEP_TAG.search(fake.last)
    assert m and m["step"] == "title", f"parsed step was {m and m['step']!r}"


def test_the_summary_names_every_requirement_with_no_test(repo: Path) -> None:
    fake = _run(repo, FULL)
    assert "No acceptance test yet" in fake.last
    assert "REQ-001" in fake.last


def test_a_refusal_re_asks_instead_of_ending_the_intake(repo: Path) -> None:
    """A dead end means starting the whole story again."""
    fake = _run(repo, ["Password reset", "Fine.", "WHEN a THE SYSTEM SHALL b",
                       "Token issuer", "skip", "REQ-404"])
    assert "Refused:" in "\n".join(fake.texts)
    assert "#intake" in fake.last, "the intake stopped on a bad answer"


def test_nothing_is_remembered_between_messages(repo: Path) -> None:
    """A fresh Bot resumes a half-finished intake: the draft on disk is the state."""
    fake = Fake()
    first = Bot(repo, {"TELEGRAM_CHAT_ID": "-1", "TELEGRAM_ALLOWED_USERS": "42"}, fake)
    first.handle({"from": {"id": 42}, "chat": {"id": -1}, "text": BY_HAND})
    for answer in FULL[:3]:
        first.handle({"from": {"id": 42}, "chat": {"id": -1}, "text": answer,
                      "reply_to_message": {"text": fake.last}})

    resumed = Bot(repo, {"TELEGRAM_CHAT_ID": "-1", "TELEGRAM_ALLOWED_USERS": "42"}, fake)
    for answer in FULL[3:]:
        resumed.handle({"from": {"id": 42}, "chat": {"id": -1}, "text": answer,
                        "reply_to_message": {"text": fake.last}})
    assert (repo / "tasks" / "password-reset" / "0001-token-issuer.md").is_file()


def test_every_prompt_carries_a_parseable_tag(repo: Path) -> None:
    """A prompt with no tag is a dead end that looks like a question."""
    from factory.telegram import STEP_TAG
    fake = _run(repo, FULL[:-1])
    prompts = [t for t in fake.texts if "force" not in t and "#intake" in t]
    assert prompts
    for text in prompts:
        assert STEP_TAG.search(re.sub(r"<[^>]+>", " ", text)), text[:80]
