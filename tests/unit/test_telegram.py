"""The Telegram bot, against a fake transport. Nothing here touches a network."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from factory import projects
from factory.telegram import (
    ICON_COLOURS,
    MAX_MESSAGE,
    MENU_MARKUP,
    NAME_PROMPT,
    Bot,
    read_conf,
)

REPO = Path(__file__).resolve().parents[2]


class Fake:
    """Records every call and replies the way Telegram would."""

    def __init__(self, **replies: Any) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []
        self.replies = replies
        self.next_thread = 100

    def __call__(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        self.calls.append((method, params))
        if method in self.replies:
            return self.replies[method]
        if method == "createForumTopic":
            self.next_thread += 1
            return {"ok": True, "result": {"message_thread_id": self.next_thread}}
        return {"ok": True, "result": {}}

    def sent(self) -> list[str]:
        return [p["text"] for m, p in self.calls if m == "sendMessage"]

    def last(self) -> str:
        return self.sent()[-1]


def _bot(tmp_path: Path, transport: Fake, **conf: str) -> Bot:
    base = {"TELEGRAM_CHAT_ID": "-100999", "TELEGRAM_ALLOWED_USERS": "42"}
    base.update(conf)
    return Bot(tmp_path, base, transport)


@pytest.fixture
def repo(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """The bot's own repo, plus one other project to switch to.

    The bot scaffolds with `setup/scaffold.sh` from its own repo, so its home
    needs that script — a bare project directory does not have one. Copied
    rather than pointed at the real tree: a test that can scaffold into the
    working repo is a test that will, eventually.
    """
    monkeypatch.setenv(projects.ENV_ROOT, str(tmp_path / "root"))
    home = projects.create("Factory", self_repo=REPO, root=tmp_path)
    (Path(home["path"]) / "setup").mkdir(exist_ok=True)
    (Path(home["path"]) / "setup" / "scaffold.sh").write_bytes(
        (REPO / "setup" / "scaffold.sh").read_bytes()
    )
    projects.create("Acme Web", self_repo=Path(home["path"]), root=tmp_path / "root")
    return Path(home["path"])


def _msg(text: str, *, user: str = "42", thread: int | None = None,
         reply: str | None = None) -> dict[str, Any]:
    m: dict[str, Any] = {
        "from": {"id": int(user)},
        "chat": {"id": -100999},
        "text": text,
    }
    if thread is not None:
        m["message_thread_id"] = thread
    if reply is not None:
        m["reply_to_message"] = {"text": reply}
    return m


# --- config ----------------------------------------------------------------
def test_config_is_parsed_not_executed(tmp_path: Path) -> None:
    p = tmp_path / "telegram.env"
    p.write_text('TELEGRAM_TOKEN="abc"\n$(touch /tmp/pwned)\nexport TELEGRAM_CHAT_ID=-1\n')
    p.chmod(0o600)
    conf = read_conf(p)
    assert conf["TELEGRAM_TOKEN"] == "abc"
    assert conf["TELEGRAM_CHAT_ID"] == "-1"
    assert not Path("/tmp/pwned").exists()


def test_a_readable_secret_is_refused(tmp_path: Path) -> None:
    p = tmp_path / "telegram.env"
    p.write_text("TELEGRAM_TOKEN=abc\n")
    p.chmod(0o644)
    with pytest.raises(ValueError, match="chmod 600"):
        read_conf(p)


# --- authorisation ---------------------------------------------------------
def test_a_stranger_cannot_drive_the_factory(repo: Path) -> None:
    """A bot is reachable by anyone who knows its name. The whitelist is the door."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("/projects", user="7"))
    assert "Not authorised" in fake.last()
    assert not any(m == "createForumTopic" for m, _ in fake.calls)


def test_a_stranger_is_told_their_own_id(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/tasks", user="7"))
    assert "7" in fake.last()


def test_messages_from_another_chat_are_ignored(repo: Path) -> None:
    fake = Fake(getUpdates={"ok": True, "result": [{
        "update_id": 1,
        "message": {"from": {"id": 42}, "chat": {"id": -5}, "text": "/projects"},
    }]})
    bot = _bot(repo, fake)
    assert bot.poll_once() == 0
    assert fake.sent() == []


def test_the_offset_advances_so_an_update_is_handled_once(repo: Path) -> None:
    fake = Fake(getUpdates={"ok": True, "result": [{
        "update_id": 77,
        "message": _msg("/projects"),
    }]})
    bot = _bot(repo, fake)
    bot.poll_once()
    assert bot.offset == 78


# --- topics ----------------------------------------------------------------
def test_a_topic_is_created_once_and_remembered(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]

    first = bot.topic_for(proj)
    second = bot.topic_for(proj)

    assert first == second
    created = [c for c in fake.calls if c[0] == "createForumTopic"]
    assert len(created) == 1, "a second topic would split the project's history"
    assert f'TELEGRAM_TOPIC_ID="{first}"' in (Path(proj["path"]) / "factory.conf").read_text()


def test_a_topic_icon_is_one_telegram_accepts(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.topic_for(bot.projects()[0])
    colour = next(p["icon_color"] for m, p in fake.calls if m == "createForumTopic")
    assert colour in ICON_COLOURS


def test_a_plain_group_is_named_as_the_problem(repo: Path) -> None:
    """The failure must say which of the two requirements is missing."""
    fake = Fake(createForumTopic={"ok": False, "description": "Bad Request: the chat is not a forum"})
    bot = _bot(repo, fake)
    assert bot.topic_for(bot.projects()[0]) is None
    assert "Topics" in fake.last()


def test_missing_admin_rights_are_named_as_the_problem(repo: Path) -> None:
    fake = Fake(createForumTopic={"ok": False, "description": "not enough rights to manage topics"})
    bot = _bot(repo, fake)
    assert bot.topic_for(bot.projects()[0]) is None
    assert "administrator" in fake.last()


def test_a_message_in_a_topic_resolves_to_that_project(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    thread = bot.topic_for(proj)
    assert bot._project_for_thread(thread)["id"] == proj["id"]
    assert bot._project_for_thread(9999) is None


# --- answering -------------------------------------------------------------
def test_replying_to_a_clarify_answers_that_card(repo: Path) -> None:
    """The card is read out of the quoted text, so the bot keeps no message table."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("count per IP address", reply="[CLARIFY:P1:REQ-008] CARD-0002 — per IP or per address?"))
    written = (repo / "answers" / "CARD-0002.md")
    assert written.is_file()
    assert "count per IP address" in written.read_text()


def test_a_plain_message_that_is_not_a_reply_does_nothing(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("morning"))
    assert fake.sent() == []


def test_an_answer_command_writes_the_answer(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("/answer 0002 use the IP"))
    assert "use the IP" in (repo / "answers" / "CARD-0002.md").read_text()


def test_a_malformed_command_explains_itself(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/answer"))
    assert "Usage:" in fake.last()


def test_a_refused_write_is_reported_not_crashed(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/req story NOT-A-REQ text"))
    assert "Refused:" in fake.last()


# --- reading ---------------------------------------------------------------
def test_projects_lists_every_project(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/projects"))
    assert "ACM" in fake.last()


def test_tasks_on_an_empty_project_says_so(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/tasks"))
    assert "No tasks yet" in fake.last()


def test_an_unknown_card_is_not_invented(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/card 0099"))
    assert "No card 0099" in fake.last()


def test_help_lists_the_commands(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/help"))
    assert "/tasks" in fake.last() and "/newproject" in fake.last()


def test_a_command_addressed_to_the_bot_still_works(repo: Path) -> None:
    """In a group, Telegram appends @botname to commands."""
    fake = Fake()
    _bot(repo, fake).handle(_msg("/projects@factorybot"))
    assert "ACM" in fake.last()


def test_a_long_message_is_truncated_not_rejected(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.send("x" * 9000)
    assert len(fake.last()) <= MAX_MESSAGE + 20
    assert fake.last().endswith("truncated")


# --- the control menu ------------------------------------------------------
def _cb(data: str, *, user: str = "42", thread: int | None = None) -> dict[str, Any]:
    msg: dict[str, Any] = {"chat": {"id": -100999}}
    if thread is not None:
        msg["message_thread_id"] = thread
    return {"id": "cb1", "from": {"id": int(user)}, "data": data, "message": msg}


def test_menu_posts_buttons(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/menu"))
    markup = [p for m, p in fake.calls if m == "sendMessage"][-1]["reply_markup"]
    assert markup, "the menu has no keyboard"
    assert "New project" in markup


def test_every_callback_payload_fits_telegrams_limit() -> None:
    """callback_data is capped at 64 bytes; over it, the button silently dies."""
    for row in MENU_MARKUP["inline_keyboard"]:
        for button in row:
            assert len(button["callback_data"].encode()) <= 64


def test_every_button_is_handled(repo: Path) -> None:
    """A button with no branch answers the tap and then does nothing at all."""
    for row in MENU_MARKUP["inline_keyboard"]:
        for button in row:
            fake = Fake()
            _bot(repo, fake).on_button(_cb(button["callback_data"]))
            assert fake.sent(), f"{button['callback_data']} does nothing"


def test_a_tap_is_acknowledged_before_the_work(repo: Path) -> None:
    """Unanswered, the button spins on the user's phone until it times out."""
    fake = Fake()
    _bot(repo, fake).on_button(_cb("projects"))
    assert fake.calls[0][0] == "answerCallbackQuery"


def test_a_stranger_cannot_press_the_buttons(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).on_button(_cb("new", user="7"))
    assert "Not authorised" in fake.last()


def test_new_project_button_asks_for_a_name(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).on_button(_cb("new"))
    sent = [p for m, p in fake.calls if m == "sendMessage"][-1]
    assert NAME_PROMPT in sent["text"]
    assert "force_reply" in (sent["reply_markup"] or "")


def test_replying_with_a_name_scaffolds_the_project(repo: Path) -> None:
    """The whole flow: tap, name it, and the directories exist."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.on_button(_cb("new"))
    prompt = [p for m, p in fake.calls if m == "sendMessage"][-1]["text"]
    bot.handle(_msg("Payments Service", reply=prompt))

    import os
    root = Path(os.environ["FACTORY_PROJECTS"]) / "payments-service"
    for d in ("requirements", "tasks", "logs", "docs", "knowledge", "src", "tests"):
        assert (root / d).is_dir(), f"{d} was not created"
    assert (root / "factory.conf").is_file()
    assert "Payments Service" in fake.sent()[-2] or "Payments Service" in fake.last()


def test_the_confirmation_lists_what_was_actually_made(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.new_project("Payments Service")
    body = "\n".join(fake.sent())
    for d in ("requirements", "tasks", "src", "tests"):
        assert d in body, f"{d} not reported"


def test_a_bad_name_is_refused_and_the_prompt_reopened(repo: Path) -> None:
    """A rejected name must not dead-end the flow."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("../escape", reply=f"{NAME_PROMPT} — reply to this message with it."))
    assert "Refused:" in fake.sent()[-2]
    assert NAME_PROMPT in fake.last(), "the flow dead-ends on a bad name"


def test_a_created_project_gets_its_own_topic(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.new_project("Payments Service")
    created = [p for m, p in fake.calls if m == "createForumTopic"]
    assert len(created) == 1
    assert "Payments Service" in created[0]["name"]


def test_a_callback_from_another_chat_is_ignored(repo: Path) -> None:
    q = _cb("new")
    q["message"]["chat"]["id"] = -5
    fake = Fake(getUpdates={"ok": True, "result": [{"update_id": 1, "callback_query": q}]})
    bot = _bot(repo, fake)
    assert bot.poll_once() == 0
    assert fake.sent() == []


def test_the_admin_channel_needs_no_stored_id() -> None:
    """General always exists. An Admin topic would be a third id to lose."""
    from factory.telegram import ADMIN
    assert ADMIN is None
