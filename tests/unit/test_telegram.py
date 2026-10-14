"""The Telegram bot, against a fake transport. Nothing here touches a network."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from factory import projects
from factory.api import question_id
from factory.telegram import (
    ARCHIVED_PREFIX,
    CONF_PATH,
    DISPATCHERS,
    ICON_COLOURS,
    LEDGER_PATH,
    MAX_MESSAGE,
    MENU_MARKUP,
    NAME_PROMPT,
    Bot,
    project_tally,
    read_conf,
    story_tally,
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
            reply = self.replies[method]
            # A reply can be an exception, for the paths where what matters is
            # that the bot survives one — a dropped connection, or a way out of
            # `run()`'s otherwise endless loop.
            if isinstance(reply, BaseException):
                raise reply
            return reply
        if method == "createForumTopic":
            self.next_thread += 1
            return {"ok": True, "result": {"message_thread_id": self.next_thread}}
        return {"ok": True, "result": {}}

    def sent(self) -> list[str]:
        return [p["text"] for m, p in self.calls if m == "sendMessage"]

    def last(self) -> str:
        return self.sent()[-1]


def _bot(tmp_path: Path, transport: Fake, **conf: str) -> Bot:
    base = {
        "TELEGRAM_CHAT_ID": "-100999",
        "TELEGRAM_ALLOWED_USERS": "42",
        # Inside the tmp tree, always. `Bot` keeps no ledger unless its config
        # names one precisely so that a test cannot write the operator's.
        "TELEGRAM_TOPIC_LEDGER": str(Path(tmp_path) / ".topics.json"),
    }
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


# --- reconciliation --------------------------------------------------------
def _created(fake: Fake) -> list[dict[str, Any]]:
    return [p for m, p in fake.calls if m == "createForumTopic"]


def _ledger(bot: Bot) -> dict[str, Any]:
    assert bot.ledger is not None
    return dict(json.loads(bot.ledger.read_text(encoding="utf-8"))["topics"])


def test_the_sweep_gives_every_project_a_topic(repo: Path) -> None:
    """Neither of these was created from chat, and both must end up with one."""
    fake = Fake()
    bot = _bot(repo, fake)

    lines = bot.reconcile_topics()

    assert len(_created(fake)) == len(bot.projects()) == 2
    assert all("new topic" in line for line in lines)
    for proj in bot.projects():
        assert bot.stored_topic(proj) is not None
    assert set(_ledger(bot)) == {p["id"] for p in bot.projects()}


def test_a_project_made_behind_the_bots_back_gets_a_topic(repo: Path) -> None:
    """The web board creates projects and knows nothing about Telegram.

    `factory.projects.create` is what the API calls — no bot involved — so this
    is the UI's project exactly, and the sweep is the only thing that can notice.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    bot.reconcile_topics()
    before = len(_created(fake))

    projects.create("Payments Service", self_repo=repo, root=projects.projects_root())
    lines = bot.reconcile_topics()

    assert len(_created(fake)) == before + 1, "the new project got no topic"
    assert _created(fake)[-1]["name"] == "PAY · Payments Service"
    thread = _ledger(bot)["payments-service"]["topic"]
    assert lines == [f"PAY → new topic {thread}"]
    greeting = fake.sent()[-1]
    assert "Payments Service" in greeting, "the new topic was never introduced"


def test_a_second_sweep_changes_nothing(repo: Path) -> None:
    """Idempotence. A topic per project per restart would be a new topic a day."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.reconcile_topics()
    first = _ledger(bot)
    made = len(_created(fake))

    assert bot.reconcile_topics() == []
    assert len(_created(fake)) == made, "a second sweep created another topic"
    assert _ledger(bot) == first


def test_a_topic_is_written_to_both_places(repo: Path) -> None:
    """The conf alone is deleted with the project, and the topic outlives it."""
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]

    thread = bot.topic_for(proj)

    conf = (Path(proj["path"]) / "factory.conf").read_text(encoding="utf-8")
    assert f'TELEGRAM_TOPIC_ID="{thread}"' in conf
    assert _ledger(bot)[proj["id"]] == {
        "topic": thread,
        "name": bot.topic_name(proj),
        "archived": False,
    }


def test_the_ledger_remembers_the_name_so_an_orphan_can_be_named(repo: Path) -> None:
    """Once the directory is gone, nothing else can say what the topic was for."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.reconcile_topics()
    acme = next(p for p in bot.projects() if p["id"] == "acme-web")
    assert _ledger(bot)["acme-web"]["name"] == acme["key"] + " · Acme Web"


def test_an_orphaned_topic_is_renamed_and_closed(repo: Path) -> None:
    """getForumTopicList does not exist, so the ledger is the only way to find it."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.write_ledger({"gone-away": {"topic": 777, "name": "GON · Gone Away",
                                    "archived": False}})

    lines = bot.reconcile_topics()

    assert [p for m, p in fake.calls if m == "editForumTopic"] == [
        {"chat_id": "-100999", "message_thread_id": 777,
         "name": f"{ARCHIVED_PREFIX}GON · Gone Away"},
    ]
    assert [p for m, p in fake.calls if m == "closeForumTopic"] == [
        {"chat_id": "-100999", "message_thread_id": 777},
    ]
    assert "gone-away is gone → topic 777 archived" in lines
    assert not any(m == "deleteForumTopic" for m, _ in fake.calls), (
        "a closed topic keeps the history; a deleted one destroys it"
    )


def test_an_archived_topic_is_left_alone_afterwards(repo: Path) -> None:
    """The entry is kept, marked. Dropping it would re-archive it every sweep."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.write_ledger({"gone-away": {"topic": 777, "name": "GON · Gone Away",
                                    "archived": False}})
    bot.reconcile_topics()
    assert _ledger(bot)["gone-away"]["archived"] is True

    calls = len(fake.calls)
    assert bot.reconcile_topics() == []
    assert len(fake.calls) == calls, "the same topic was archived twice"


def test_a_topic_a_live_project_still_claims_is_not_archived(repo: Path) -> None:
    """Copy a project directory and the copy inherits its TELEGRAM_TOPIC_ID.

    Both of this box's real projects are in that state. Archiving the dead one
    by project id alone would close the topic the live one is talking in.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    bot.reconcile_topics()
    shared = bot.stored_topic(bot.projects()[0])
    ledger = bot.read_ledger() or {}
    ledger["an-old-copy"] = {"topic": shared, "name": "OLD · An Old Copy",
                             "archived": False}
    bot.write_ledger(ledger)

    assert bot.reconcile_topics() == []
    assert not any(m == "closeForumTopic" for m, _ in fake.calls)
    assert _ledger(bot)["an-old-copy"]["archived"] is False, (
        "marking it would skip the topic once nothing live claims it"
    )


def test_a_topic_deleted_by_hand_is_not_chased_forever(repo: Path) -> None:
    """One wasted call per startup per project, forever, is the thing to avoid."""
    fake = Fake(editForumTopic={"ok": False,
                                "description": "Bad Request: message thread not found"})
    bot = _bot(repo, fake)
    bot.write_ledger({"gone-away": {"topic": 777, "name": "GON · Gone Away"}})

    bot.reconcile_topics()

    assert _ledger(bot)["gone-away"]["archived"] is True
    assert not any(m == "closeForumTopic" for m, _ in fake.calls)


def test_a_failed_close_is_retried_without_stacking_the_prefix(repo: Path) -> None:
    fake = Fake(closeForumTopic={"ok": False, "description": "Bad Gateway"})
    bot = _bot(repo, fake)
    bot.write_ledger({"gone-away": {"topic": 777, "name": "GON · Gone Away",
                                    "archived": False}})

    bot.reconcile_topics()
    assert _ledger(bot)["gone-away"].get("archived") is not True, "close failed"

    fake.replies.pop("closeForumTopic")
    bot.reconcile_topics()
    names = [p["name"] for m, p in fake.calls if m == "editForumTopic"]
    assert names == [f"{ARCHIVED_PREFIX}GON · Gone Away"] * 2
    assert _ledger(bot)["gone-away"]["archived"] is True


def test_nothing_is_archived_when_no_project_can_be_found(
    repo: Path, tmp_path: Path
) -> None:
    """Every project vanishing at once is a broken root, not eleven deletions."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.write_ledger({"acme-web": {"topic": 101, "name": "ACM · Acme Web",
                                   "archived": False}})
    # The root itself is unchanged — so the ledger still applies — but there is
    # nothing in it any more, which is what an unmounted disk looks like.
    (tmp_path / "root" / "acme-web" / "factory.conf").unlink()
    bot.repo = tmp_path / "not-a-project"

    lines = bot.reconcile_topics()

    assert bot.projects() == []
    assert not any(m == "editForumTopic" for m, _ in fake.calls)
    assert "nothing archived" in " ".join(lines).lower()


def test_a_ledger_from_another_projects_root_is_not_acted_on(
    repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Pointing the bot elsewhere would otherwise read as: archive everything."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.reconcile_topics()
    monkeypatch.setenv(projects.ENV_ROOT, str(tmp_path / "elsewhere"))

    assert bot.read_ledger() is None
    assert bot.reconcile_topics() == ["No usable topic ledger — see the log."]
    assert not any(m == "editForumTopic" for m, _ in fake.calls)


def test_an_unreadable_ledger_is_moved_aside_not_overwritten(repo: Path) -> None:
    """Its unparseable entries are the only record of the already-orphaned."""
    fake = Fake()
    bot = _bot(repo, fake)
    assert bot.ledger is not None
    bot.ledger.write_text("{not json at all", encoding="utf-8")

    assert bot.read_ledger() == {}
    aside = bot.ledger.with_name(bot.ledger.name + ".broken")
    assert aside.read_text(encoding="utf-8") == "{not json at all"


def test_a_ledger_that_cannot_be_written_still_leaves_a_usable_topic(
    repo: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    """The topic exists either way; refusing the conf too would duplicate it.

    So the conf is written, the gap is printed, and the next sweep backfills the
    entry from the conf.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    assert bot.ledger is not None
    bot.ledger.mkdir()  # a directory where the file goes: every write fails
    proj = bot.projects()[0]

    thread = bot.topic_for(proj)

    assert thread is not None
    assert f'TELEGRAM_TOPIC_ID="{thread}"' in (
        Path(proj["path"]) / "factory.conf").read_text(encoding="utf-8")
    assert "not in the ledger" in capsys.readouterr().out
    assert bot.topic_for(proj) == thread
    assert len(_created(fake)) == 1


def test_a_conf_that_cannot_be_written_does_not_make_a_second_topic(
    repo: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    """A split history is the one outcome worse than a missing conf line."""
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    conf = Path(proj["path"]) / "factory.conf"
    conf.chmod(0o444)

    first = bot.topic_for(proj)
    assert "could not store topic" in capsys.readouterr().out
    assert "TELEGRAM_TOPIC_ID" not in conf.read_text(encoding="utf-8")

    assert bot.topic_for(proj) == first, "the ledger did not cover for the conf"
    assert len(_created(fake)) == 1
    conf.chmod(0o644)
    assert bot.topic_for(proj) == first
    assert f'TELEGRAM_TOPIC_ID="{first}"' in conf.read_text(encoding="utf-8"), (
        "the conf was never retried"
    )


def test_a_refused_topic_does_not_stop_the_bot_starting(repo: Path) -> None:
    """A missing topic is survivable. A bot that will not boot is not."""
    fake = Fake(
        createForumTopic={"ok": False, "description": "Bad Request: not enough rights"},
        getUpdates=KeyboardInterrupt(),  # the only way out of run()'s loop
    )
    bot = _bot(repo, fake)

    with pytest.raises(KeyboardInterrupt):
        bot.run()

    assert any(m == "getUpdates" for m, _ in fake.calls), "run() never got to polling"
    assert [m for m, _ in fake.calls].count("createForumTopic") == 2


def test_newproject_says_so_when_the_agents_cannot_write_to_it(
    repo: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A project that looks created and cannot be worked in is the worst outcome.

    Scaffolding runs as whoever serves the request; the ownership matrix needs
    root. `create` reports whether that succeeded, and this reported the
    directory listing instead — so the failure surfaced much later, as a worker
    that could not write `src/`.
    """
    import factory.telegram as tg

    def unadopted(name: str, **kw: object) -> dict[str, object]:
        return {
            "id": "rag-api", "key": "RAG", "name": name,
            "path": str(repo), "stories": 0, "tasks": 0, "requirements": 0,
            "adopted": {"ok": False, "why": "not-installed",
                        "detail": "Agents cannot write here yet.",
                        "fix": "sudo install -o root -g root -m 0755 ..."},
        }

    monkeypatch.setattr(tg, "create_project", unadopted)
    fake = Fake()
    bot = _bot(repo, fake)
    bot.new_project("Rag Api", 99)

    said = " ".join(fake.sent())
    assert "Not staffed yet" in said, f"the failure was not reported: {said[:300]}"
    assert "Agents cannot write here yet." in said, "the reason was dropped"
    assert "sudo install" in said, "the one-time fix was not carried"


def test_a_project_made_after_startup_gets_its_topic_without_a_restart(
    repo: Path, tmp_path: Path
) -> None:
    """The sweep runs on a cadence, because startup is a moment and the board keeps running.

    Reconciling only at boot made the UI's create path right in principle and
    wrong in practice: the remedy was "restart the bot", which is an operator
    doing by hand the one thing the sweep exists to do.
    """
    polls = 0

    class Looping(Fake):
        def __call__(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
            nonlocal polls
            if method == "getUpdates":
                polls += 1
                if polls == 1:
                    # Between one poll and the next, someone uses the web
                    # board. Nothing tells the bot — that is the point.
                    projects.create("Late Arrival", self_repo=repo, root=tmp_path / "root")
                elif polls > 2:
                    raise KeyboardInterrupt  # the only way out of run()'s loop
                return {"ok": True, "result": []}
            return super().__call__(method, params)

    fake = Looping()
    bot = _bot(repo, fake)
    # A minute of waiting, without waiting a minute.
    bot.clock = lambda: 1000.0 * polls

    with pytest.raises(KeyboardInterrupt):
        bot.run()

    names = [p["name"] for p in _created(fake)]
    assert any("Late Arrival" in n for n in names), (
        f"the project created after startup never got a topic: {names}"
    )
    late = [pid for pid in _ledger(bot) if pid.startswith("late")]
    assert late, f"...or it got one off the books: {sorted(_ledger(bot))}"


def test_the_cadence_sweeps_once_per_window_and_survives_a_failure(
    repo: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    """Two properties of the loop, both load-bearing.

    The cadence is a *rate*: once the due date passes, `due` must move, or
    every subsequent poll sweeps and a once-a-minute directory read becomes a
    hot loop. And an error from the sweep must cost the sweep, not the bot —
    `reconcile_topics` handles every failure it anticipates, so one that
    escapes is unanticipated, and boot is where it would do the most damage.
    """
    polls = 0

    class Looping(Fake):
        def __call__(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
            nonlocal polls
            if method == "getUpdates":
                polls += 1
                if polls > 4:
                    raise KeyboardInterrupt
                return {"ok": True, "result": []}
            return super().__call__(method, params)

    fake = Looping()
    bot = _bot(repo, fake)
    # Time crosses `due` once and then stops. One sweep is owed; the question
    # the test asks is whether a *failing* one stays owed.
    reads = 0

    def clock() -> float:
        nonlocal reads
        reads += 1
        return 0.0 if reads == 1 else 1000.0

    bot.clock = clock
    sweeps = 0

    def counting() -> list[str]:
        nonlocal sweeps
        sweeps += 1
        raise OSError("the projects root went away")

    bot.reconcile_topics = counting  # type: ignore[method-assign]

    with pytest.raises(KeyboardInterrupt):
        bot.run()

    assert polls == 5, f"a failing sweep stopped the bot: only {polls} polls"
    # 1 at startup + 1 when the cadence came due. Never advancing `due` would
    # sweep on every pass after the first: 1 + 4 = 5.
    assert sweeps == 2, f"the sweep is not rate-limited: {sweeps} sweeps in 5 polls"
    assert "could not reconcile the topics" in capsys.readouterr().out, (
        "the sweep failed silently"
    )


def test_a_bot_with_no_ledger_configured_still_works(repo: Path) -> None:
    """`test_intake` builds one this way, and it must not touch the real file."""
    fake = Fake()
    bot = Bot(repo, {"TELEGRAM_CHAT_ID": "-100999", "TELEGRAM_ALLOWED_USERS": "42"}, fake)

    assert bot.ledger is None
    assert bot.read_ledger() is None
    assert bot.topic_for(bot.projects()[0]) is not None, "no ledger, no topic"
    assert bot.reconcile_topics() == ["No usable topic ledger — see the log."]


def test_the_default_ledger_sits_beside_the_bots_own_config() -> None:
    """Outside every project, because its job is to outlive one."""
    assert LEDGER_PATH.parent == CONF_PATH.parent
    assert LEDGER_PATH.suffix == ".json"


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
    """Outside a topic, silence — and deliberately, not by omission.

    With Telegram privacy mode off the bot sees every message in the group. A
    helpful "did you mean /newstory?" here would answer people's conversations
    with each other.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("morning"))
    assert fake.sent() == []


def test_free_text_in_a_projects_topic_is_a_brief_for_that_project(repo: Path) -> None:
    """The topic is the colleague you brief, so plain sentences have to land.

    Privacy mode used to stop these messages reaching the bot at all, so
    returning early cost nothing. With privacy off they arrive — and dropping
    them silently is the worst of the three behaviours available.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    topic = bot.topic_for(proj)
    assert topic, "fixture gave the project no topic"

    long_brief = (
        "We need a retrieval service that answers questions over our own "
        "documents, because support keeps re-answering the same thing by hand "
        "and nobody can tell which answer was right."
    )
    bot.handle(_msg(long_brief, thread=topic))

    inbox = sorted((Path(proj["path"]) / "inbox").glob("*.md"))
    assert inbox, f"nothing was filed: {fake.sent()}"
    assert long_brief in inbox[0].read_text(encoding="utf-8")
    # The derived name is a guess, so it must be visible and correctable.
    assert f"inbox/{inbox[0].name}" in fake.last()


def test_a_short_sentence_in_a_topic_is_filed_without_a_second_question(repo: Path) -> None:
    """Short or long, it is the ask — the topic is a conversation, not a form.

    Treating a short sentence as "a name" and asking for the detail separately
    is the same form-filling in a different order: product is the one who
    decides what this is called, and it decides after reading it.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    topic = bot.topic_for(proj)

    bot.handle(_msg("a search box for the docs", thread=topic))

    filed = list((Path(proj["path"]) / "inbox").glob("*.md"))
    assert filed, f"a short brief was not filed: {fake.sent()}"
    assert "a search box for the docs" in filed[0].read_text()
    assert "Filed" in fake.last(), "it asked something back instead of filing"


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


def test_an_unknown_task_is_not_invented(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/task 0099"))
    assert "No task 0099" in fake.last()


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


# --- one vocabulary --------------------------------------------------------
#: The only four words this factory uses for work, anywhere a person reads.
VOCABULARY = ("story", "task", "requirement", "acceptance criteria")

#: Words that mean the same thing and must not appear beside them.
FOREIGN = ("issue", "ticket", "backlog item", "user story point")


def test_no_foreign_word_for_work_reaches_a_person() -> None:
    """One name per thing. Two names is two things, to a reader."""
    import ast

    from factory import telegram

    tree = ast.parse(Path(telegram.__file__).read_text(encoding="utf-8"))
    # Docstrings out: they explain the code to whoever edits it, and may name
    # a word precisely to say it is banned. Comments are not in the AST at all.
    docs = {
        id(node.body[0].value)
        for node in ast.walk(tree)
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef))
        and node.body
        and isinstance(node.body[0], ast.Expr)
        and isinstance(node.body[0].value, ast.Constant)
        and isinstance(node.body[0].value.value, str)
    }
    for node in ast.walk(tree):
        if not isinstance(node, ast.Constant) or not isinstance(node.value, str):
            continue
        if id(node) in docs:
            continue
        low = node.value.lower()
        for word in FOREIGN:
            assert word not in low, f"{word!r} in user-facing text: {node.value[:60]!r}"


def test_help_teaches_the_four_words() -> None:
    from factory.telegram import HELP
    for word in VOCABULARY:
        assert word in HELP.lower(), f"{word} is not in /help"


def test_the_menu_uses_the_vocabulary() -> None:
    labels = " ".join(
        b["text"].lower() for row in MENU_MARKUP["inline_keyboard"] for b in row
    )
    for word in ("stories", "tasks", "requirements"):
        assert word in labels, f"{word} is not a button"


def test_a_task_shows_its_requirements_and_criteria(repo: Path) -> None:
    """The four words are a hierarchy, so the detail view must show it."""
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]

    (Path(proj["path"]) / "requirements").mkdir(exist_ok=True)
    (Path(proj["path"]) / "requirements" / "login.md").write_text(
        "---\ntype: Story\ntitle: Login\ndescription: Signing in.\n---\n\n"
        "# Story: Login\n\n## Requirements\n\n"
        "**REQ-007** — WHEN a reset token is used THE SYSTEM SHALL refuse it a second time\n",
        encoding="utf-8",
    )
    (Path(proj["path"]) / "tasks" / "login").mkdir(parents=True, exist_ok=True)
    (Path(proj["path"]) / "tasks" / "login" / "0007-reset-token.md").write_text(
        "---\ntask: \"0007\"\nstory: login\ntitle: Reset token\n"
        "claims: [REQ-007]\nfiles: [src/x.py]\ntier: 1\ndepends_on: []\n---\n",
        encoding="utf-8",
    )
    acc = Path(proj["path"]) / "tests" / "acceptance" / "login"
    acc.mkdir(parents=True, exist_ok=True)
    (acc / "test_req_007.py").write_text(
        '"""REQ-007."""\n\n\ndef test_req_007_an_expired_token_is_refused() -> None:\n'
        "    assert True\n\n\ndef test_req_007_a_used_token_cannot_be_replayed() -> None:\n"
        "    assert True\n",
        encoding="utf-8",
    )
    out = bot.cmd_task(proj, "0007")
    assert "REQ-007" in out
    assert "acceptance criteria" in out
    assert "An expired token is refused" in out
    assert "A used token cannot be replayed" in out


def test_criteria_are_not_ticked_off(repo: Path) -> None:
    """The factory records that a test exists, not that a criterion passed.

    A tick beside each line would be the most convincing kind of invented.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    acc = Path(proj["path"]) / "tests" / "acceptance" / "baseline"
    crits = bot.criteria_for(proj, "REQ-000")
    assert acc.is_dir() and crits, "no baseline criteria to check"
    assert not any(c.startswith(("✓", "✗")) for c in crits)


def test_a_requirement_without_a_test_says_so(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    assert bot.criteria_for(bot.projects()[0], "REQ-999") == []


def test_stories_and_requirements_have_their_own_views(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("/stories"))
    assert "stories" in fake.last().lower()
    bot.handle(_msg("/requirements"))
    assert "requirements" in fake.last().lower()


def test_a_task_with_no_story_is_shown_not_hidden(repo: Path) -> None:
    """A task naming a story with no requirements file is an orphan.

    The board drops it out of every story. Leaving it out of the listing too
    would make a real, broken task simply invisible.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    d = Path(proj["path"]) / "tasks" / "nowhere"
    d.mkdir(parents=True, exist_ok=True)
    (d / "0042-lost.md").write_text(
        '---\ntask: "0042"\nstory: nowhere\ntitle: Lost task\n'
        "claims: []\nfiles: []\ntier: 1\ndepends_on: []\n---\n",
        encoding="utf-8",
    )
    listing = bot.cmd_tasks(proj)
    assert "0042" in listing, "an orphan task vanished from the listing"
    assert "No story" in listing

    detail = bot.cmd_task(proj, "0042")
    assert "Lost task" in detail
    assert "no requirements file" in detail


# --- product's questions ---------------------------------------------------
def _asks(project: Path, slug: str,
          pairs: list[tuple[str, str, str]]) -> list[str]:
    """Write a product journal the way product.sh writes one; return the ids.

    Three lines per question, in product's own shape: the technical scope as
    prose, the `[CLARIFY]` for the record, the `[ASK]` a person reads.
    """
    body = ["[ASSIGN] spec round=1 :: product is hardening the ask"]
    ids = []
    for scope, clarify, ask in pairs:
        body += [scope, f"[CLARIFY] product :: {clarify}", f"[ASK] {ask}"]
        ids.append(question_id(clarify))
    out = project / "review"
    out.mkdir(parents=True, exist_ok=True)
    (out / f"product-{slug}.md").write_text("\n".join(body) + "\n", encoding="utf-8")
    return ids


#: One question's three lines, as product writes them about a real file.
CACHE = [
    (
        ("The cache key is undecided. `search.py:49` does not strip, so a "
         "padded term is a different search."),
        "Is the cache key the case-folded term or the term exactly as given?",
        ("If someone searches cat and then CAT, should the second one come back "
         "from the cache? I'd assume yes for capitalisation only."),
    ),
    (
        ("No size is named. An unbounded cache grows with every distinct term "
         "ever searched, which on a long-running process is a leak."),
        "How many distinct queries may the cache hold, and which is discarded?",
        ("Is there a limit on how many past queries we remember? I'd assume a "
         "configurable one, dropping the least recently used."),
    ),
]


def _ask_project(bot: Bot, slug: str = "cache-search-results") -> tuple[Path, list[str]]:
    proj = bot.projects()[0]
    (Path(proj["path"]) / "inbox").mkdir(exist_ok=True)
    (Path(proj["path"]) / "inbox" / f"{slug}.md").write_text(
        f"# Ask — {slug}\n\nMake repeated searches fast.\n", encoding="utf-8"
    )
    return Path(proj["path"]), _asks(Path(proj["path"]), slug, CACHE)


def test_a_story_question_reaches_the_owner_in_plain_language(repo: Path) -> None:
    """The [ASK] line, not the prose above it.

    The prose names files and REQ-IDs and is written for whoever edits the code.
    On a phone it is the wall of text that makes a question go unanswered.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    _, ids = _ask_project(bot)

    bot.handle(_msg("/questions"))
    body = "\n".join(fake.sent())
    assert "If someone searches cat and then CAT" in body
    assert "search.py:49" not in body, "the technical scope reached the chat"
    for qid in ids:
        assert qid in body, "a question with no id cannot be answered"


def test_the_detail_is_one_command_away(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    _, ids = _ask_project(bot)

    bot.handle(_msg(f"/why {ids[0]}"))
    assert "search.py:49" in fake.last(), "the detail is nowhere at all"
    assert "case-folded term" in fake.last(), "product's own words are lost"


def test_answering_a_story_question_settles_only_that_one(repo: Path) -> None:
    """Product raises a whole round at once, so an answer must name one of them."""
    fake = Fake()
    bot = _bot(repo, fake)
    path, ids = _ask_project(bot)

    bot.handle(_msg(f"/answer {ids[0]} fold the case, nothing else"))
    answers = (path / "answers" / "cache-search-results.md").read_text()
    assert "fold the case" in answers
    assert ids[0] in answers, "the answer is not tied to a question"
    journal = (path / "review" / "product-cache-search-results.md").read_text()
    assert f"[ANSWER] q={ids[0]}" in journal, "nothing downstream can tell"

    fake2 = Fake()
    Bot(repo, bot.conf, fake2).handle(_msg("/questions"))
    body = "\n".join(fake2.sent())
    assert ids[0] not in body, "an answered question is still being asked"
    assert ids[1] in body, "the other question vanished with it"


def test_the_confirmation_says_which_question_was_settled(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    _, ids = _ask_project(bot)
    bot.handle(_msg(f"/answer {ids[1]} a configurable limit, LRU"))
    assert "how many past queries" in fake.last(), "which one? unanswerable"


def test_a_stranger_cannot_answer_a_question(repo: Path) -> None:
    """A write behind the whitelist. A bot is reachable by anyone who finds it."""
    fake = Fake()
    bot = _bot(repo, fake)
    path, ids = _ask_project(bot)
    bot.handle(_msg(f"/answer {ids[0]} whatever I like", user="7"))
    assert "Not authorised" in fake.last()
    assert not (path / "answers" / "cache-search-results.md").exists()


def test_a_reply_to_one_question_answers_it(repo: Path) -> None:
    """The id is read back out of the quoted text, so nothing is remembered."""
    fake = Fake()
    bot = _bot(repo, fake)
    path, ids = _ask_project(bot)
    bot.handle(_msg(f"/why {ids[0]}"))
    bot.handle(_msg("yes, capitalisation only", reply=fake.sent()[-1]))
    assert "fold" not in fake.last()
    answers = (path / "answers" / "cache-search-results.md").read_text()
    assert "capitalisation only" in answers and ids[0] in answers


def test_a_reply_to_the_whole_list_refuses_to_guess(repo: Path) -> None:
    """Replying to a message holding nine questions cannot say which one.

    Taking the first would file the answer under the wrong question in silence,
    which is worse than no answer: the worker then builds to it.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    path, _ = _ask_project(bot)
    bot.handle(_msg("/questions"))
    bot.handle(_msg("yes to all of them", reply=fake.sent()[0]))
    assert "cannot say which one" in fake.last()
    assert not (path / "answers" / "cache-search-results.md").exists()


def test_an_unknown_question_id_is_not_invented(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/answer q0000000 sure"))
    assert "No open question" in fake.last()


def test_a_question_id_is_never_read_as_a_task_number(repo: Path) -> None:
    """`/answer q1234abc` must not land in answers/CARD-1234.md."""
    fake = Fake()
    bot = _bot(repo, fake)
    path, ids = _ask_project(bot)
    bot.handle(_msg(f"/answer {ids[0]} yes"))
    assert not list((path / "answers").glob("CARD-*.md"))


def test_a_long_round_of_questions_is_split_not_truncated(repo: Path) -> None:
    """Truncation would drop the last questions — silently, at MAX_MESSAGE."""
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    many = [
        (f"Scope {n}: src/x.py:{n}",
         f"Question number {n} about the thing it does",
         f"Question {n} in plain words. " + "Padding that makes it long. " * 6)
        for n in range(40)
    ]
    ids = _asks(Path(proj["path"]), "big-story", many)

    bot.handle(_msg("/questions"))
    assert len(fake.sent()) > 1, "forty questions in one message means truncation"
    body = "\n".join(fake.sent())
    assert all(len(m) <= MAX_MESSAGE for m in fake.sent())
    for qid in ids:
        assert qid in body, "a question was lost between messages"


def test_a_numbered_product_journal_is_not_read_as_a_story(repo: Path) -> None:
    """`review/product-0005.md` is product's journal on a TASK, not a story.

    `api.thread` keys on digits, so asking it for "0005" returns the WORKER's
    thread out of review/0005.md — somebody else's question, filed under
    product, with the wrong answer target.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = Path(bot.projects()[0]["path"])
    review = proj / "review"
    review.mkdir(parents=True, exist_ok=True)
    (review / "product-0005.md").write_text(
        "[ASSIGN] spec cycle=0 :: product is looking at the question\n"
        "[CLARIFY] product :: a question product never actually asked\n",
        encoding="utf-8",
    )
    (review / "0005.md").write_text(
        "[ASSIGN] work cycle=0 :: implementing\n"
        "[CLARIFY] worker :: should the token be refused twice or once\n"
        "[ASK] Should a used reset token be refused the second time?\n",
        encoding="utf-8",
    )
    found = bot.questions(bot.projects()[0])
    assert [q["where"] for q in found] == ["task 0005"]
    assert found[0]["target"] == "0005", "an answer would go to the wrong file"
    assert "never actually asked" not in "\n".join(q["ask"] for q in found)


# --- progress --------------------------------------------------------------
def test_progress_uses_the_boards_own_figures(repo: Path) -> None:
    """One opinion about how far along a story is, and it is the board's."""
    story = {
        "slug": "login",
        "tasks": [{"id": "0001", "status": "merged"}],
        "progress": {"tasks": 7, "done": 3, "in_flight": 2, "waiting": 1,
                     "pending": 1, "percent": 42},
    }
    assert story_tally(story)["percent"] == 42
    assert story_tally(story)["tasks"] == 7


def test_progress_is_counted_when_the_board_does_not_publish_it() -> None:
    """A board that does not count yet must not take the message down with it."""
    story = {
        "slug": "login",
        "tasks": [
            {"id": "0001", "status": "merged"},
            {"id": "0002", "status": "working"},
            {"id": "0003", "status": "blocked"},
            {"id": "0004", "status": "draft"},
        ],
    }
    tally = story_tally(story)
    assert tally == {"tasks": 4, "done": 1, "in_flight": 1, "waiting": 1,
                     "pending": 1, "percent": 25}


def test_a_status_nobody_taught_the_table_is_pending_not_a_crash() -> None:
    """Pending under-reports progress; it cannot invent an alarm."""
    tally = story_tally({"slug": "x", "tasks": [{"id": "1", "status": "sideways"}]})
    assert tally["pending"] == 1


def test_a_rollup_missing_a_key_reads_as_zero() -> None:
    """Half a contract still renders. A KeyError answers nothing at all."""
    roll = project_tally({"project_progress": {"tasks": 4, "tasks_done": 1}})
    assert roll["tasks_done"] == 1
    assert roll["stories_ready"] == 0


def test_a_rollup_is_summed_from_the_stories_when_absent() -> None:
    data = {"stories": [
        {"slug": "a", "tasks": [{"id": "1", "status": "merged"}]},
        {"slug": "b", "tasks": [{"id": "2", "status": "draft"},
                                {"id": "3", "status": "working"}]},
    ]}
    roll = project_tally(data)
    assert roll["stories"] == 2
    assert roll["stories_done"] == 1
    assert roll["stories_active"] == 1
    assert roll["tasks"] == 3 and roll["tasks_done"] == 1
    assert roll["percent"] == 33


def test_an_empty_story_is_not_a_finished_one() -> None:
    """`done == tasks` is vacuously true of a story nobody has split yet."""
    roll = project_tally({"stories": [{"slug": "a", "tasks": []}]})
    assert roll["stories_done"] == 0
    assert roll["percent"] == 0


def test_progress_shows_a_project_and_then_one_story(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    base = Path(proj["path"])
    (base / "requirements").mkdir(exist_ok=True)
    (base / "requirements" / "login.md").write_text(
        "---\ntype: Story\ntitle: Login\n---\n\n# Story: Login\n\n"
        "## Requirements\n\n**REQ-007** — WHEN a token is reused THE SYSTEM "
        "SHALL refuse it\n",
        encoding="utf-8",
    )
    (base / "tasks" / "login").mkdir(parents=True, exist_ok=True)
    (base / "tasks" / "login" / "0007-reset-token.md").write_text(
        '---\ntask: "0007"\nstory: login\ntitle: Reset token\n'
        "claims: [REQ-007]\nfiles: [src/x.py]\ntier: 1\ndepends_on: []\n---\n",
        encoding="utf-8",
    )
    bot.handle(_msg(f"/progress {proj['key']}"))
    assert "login" in fake.last()
    assert "0 of 1 task" in fake.last()

    bot.handle(_msg("/progress login"))
    assert "0007" in fake.last(), "the story's own tasks are not listed"
    assert "not started" in fake.last()


def test_an_ask_with_no_story_yet_is_still_reported(repo: Path) -> None:
    """A project in its first days has no stories and is not empty."""
    fake = Fake()
    bot = _bot(repo, fake)
    _ask_project(bot)
    bot.handle(_msg(f"/progress {bot.projects()[0]['key']}"))
    assert "Not a story yet" in fake.last()
    assert "cache-search-results" in fake.last()
    assert "2 questions for you" in fake.last()


def test_a_story_slug_finds_its_own_project(repo: Path) -> None:
    """The owner types a slug, not a project. Demanding both is friction."""
    fake = Fake()
    bot = _bot(repo, fake)
    other = bot.projects()[1]
    (Path(other["path"]) / "requirements" / "payments.md").write_text(
        "---\ntype: Story\ntitle: Payments\n---\n\n# Story: Payments\n", encoding="utf-8"
    )
    bot.handle(_msg("/progress payments"))
    assert other["key"] in fake.last()


def test_a_path_is_not_a_story_slug(repo: Path) -> None:
    """This string is joined onto a path. `../../` must reach nothing."""
    fake = Fake()
    _bot(repo, fake).handle(_msg("/progress ../../etc/passwd"))
    assert "Usage:" in fake.last()


# --- filing an ask ---------------------------------------------------------
def _reply_chain(bot: Bot, fake: Fake, *answers: str, thread: int | None = None) -> None:
    """Walk a force-reply flow by replying to whatever the bot last sent."""
    for answer in answers:
        bot.handle(_msg(answer, thread=thread, reply=fake.sent()[-1]))


def test_newstory_files_an_ask_at_the_inbox(repo: Path) -> None:
    """An ask enters at inbox/ or product never hardens it.

    /newstory used to write requirements/<slug>.md directly, which skipped the
    whole spec stage: nothing interrogated the ask, no [CLARIFY] was ever
    raised, and the first thing to read the requirement was the tech lead
    splitting it into tasks.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    before = sorted(p.name for p in (Path(proj["path"]) / "requirements").glob("*.md"))

    bot.handle(_msg("/newstory"))
    _reply_chain(bot, fake, "Long questions come back in the wrong order.")

    ask = Path(proj["path"]) / "inbox" / "long-questions-come-back-in-the-wrong-order.md"
    assert ask.is_file(), "the ask never reached the inbox"
    assert "wrong order" in ask.read_text()
    after = sorted(p.name for p in (Path(proj["path"]) / "requirements").glob("*.md"))
    assert after == before, "/newstory wrote a requirement and skipped product"
    assert "inbox/" in fake.last() and "Product reads it next" in fake.last()


def test_an_ask_is_never_filed_without_its_body(repo: Path) -> None:
    """dispatch-spec.sh watches inbox/ — a file with no ask under it gets hardened empty.

    The two-step flow protected this by writing nothing until the second
    answer. One step makes it structural: the message IS the body, so there is
    no window in which a named file exists with nothing in it. An empty
    message files nothing at all.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    inbox = Path(proj["path"]) / "inbox"

    bot.handle(_msg("/newstory"))
    _reply_chain(bot, fake, "   ")
    assert not inbox.is_dir() or not list(inbox.glob("*.md")), \
        "whitespace was filed as an ask"

    _reply_chain(bot, fake, "Long questions come back in the wrong order.")
    filed = list(inbox.glob("*.md"))
    assert len(filed) == 1
    assert "wrong order" in filed[0].read_text(), "the file was created without the ask"


def test_the_whole_ask_is_the_message_and_is_never_refused_for_length(repo: Path) -> None:
    """Naming it first was a form field, not information.

    The old flow asked for a short name and refused anything over 80
    characters — so describing what you wanted got you "that is the whole ask,
    not a name for it", and the way forward was to retype it smaller. Nobody
    can name the thing before product has read it, and nothing downstream
    reads meaning from the slug.
    """
    fake = Fake()
    bot = _bot(repo, fake)
    proj = bot.projects()[0]
    brief = ("Ingesting documents with chunking, vector embedding and making "
             "it ready for usage")
    assert len(brief) > 80, "this test is pointless if the brief is short"

    bot.handle(_msg("/newstory"))
    _reply_chain(bot, fake, brief)

    filed = list((Path(proj["path"]) / "inbox").glob("*.md"))
    assert filed, f"the ask was refused instead of filed: {fake.sent()}"
    assert brief in filed[0].read_text()
    assert "Refused" not in " ".join(fake.sent())
    # The name it chose is visible, so a bad guess is correctable.
    assert f"inbox/{filed[0].name}" in fake.last()


def test_an_ask_product_has_already_read_says_so(repo: Path) -> None:
    """Appending to a hardened ask does nothing: dispatch-spec.sh skips it."""
    fake = Fake()
    bot = _bot(repo, fake)
    _ask_project(bot)
    bot.handle(_msg("/newstory"))
    _reply_chain(bot, fake, "Cache search results", "and make it survive a restart")
    assert "already been through" in fake.last()


def test_a_stranger_cannot_file_an_ask(repo: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("/newstory", user="7"))
    assert "Not authorised" in fake.last()
    inbox = Path(bot.projects()[0]["path"]) / "inbox"
    assert not inbox.is_dir() or not list(inbox.glob("*.md"))


def test_draftstory_still_writes_the_story_by_hand(repo: Path) -> None:
    """The old path is kept, renamed, and labelled as skipping product."""
    fake = Fake()
    bot = _bot(repo, fake)
    bot.handle(_msg("/draftstory"))
    assert "product will not harden" in fake.sent()[-2]
    _reply_chain(bot, fake, "Password reset")
    assert (Path(bot.projects()[0]["path"]) / "requirements" / "password-reset.md"
            ).is_file()


# --- where are we ----------------------------------------------------------
def _proc(tmp_path: Path, *cmdlines: str) -> Path:
    """A fake /proc. The real one is read, never shelled out to."""
    root = tmp_path / "proc"
    root.mkdir(exist_ok=True)
    for n, cmd in enumerate(cmdlines, 100):
        (root / str(n)).mkdir()
        (root / str(n) / "cmdline").write_bytes(cmd.replace(" ", "\0").encode())
    (root / "self").mkdir()  # a non-numeric entry, which /proc is full of
    return root


def test_a_dead_dispatcher_is_named(repo: Path, tmp_path: Path) -> None:
    """With dispatch-spec.sh down, an ask sits in inbox/ and nobody is told."""
    fake = Fake()
    bot = _bot(repo, fake)
    proc = _proc(tmp_path, "bash ./scripts/dispatch.sh")
    out = bot.cmd_whoami("42", proc)
    assert "✅ <code>dispatch.sh</code>" in out
    assert "❌ <code>dispatch-spec.sh</code>" in out
    assert "nothing will move" in out


def test_a_launcher_is_not_mistaken_for_the_dispatcher(repo: Path,
                                                       tmp_path: Path) -> None:
    """`bash -c '… nohup ./scripts/dispatch.sh &'` outlives nothing."""
    fake = Fake()
    bot = _bot(repo, fake)
    proc = _proc(tmp_path, "bash -c cd /x && nohup ./scripts/dispatch.sh > /tmp/l &")
    assert bot.dispatchers(proc) == dict.fromkeys(DISPATCHERS, False)


def test_a_missing_process_table_is_not_reported_as_dead(repo: Path,
                                                        tmp_path: Path) -> None:
    """"Cannot tell" and "nothing is running" are different answers."""
    fake = Fake()
    bot = _bot(repo, fake)
    assert bot.dispatchers(tmp_path / "nowhere") is None
    assert "cannot tell" in bot.cmd_whoami("42", tmp_path / "nowhere")


def test_whoami_counts_what_is_waiting_on_you(repo: Path, tmp_path: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    _ask_project(bot)
    out = bot.cmd_whoami("42", _proc(tmp_path, "bash ./scripts/dispatch.sh"))
    assert "2 questions on" in out
    assert "cache search results" in out
    assert "/questions" in out


def test_whoami_says_when_nothing_is_waiting(repo: Path, tmp_path: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    out = bot.cmd_whoami("42", _proc(tmp_path))
    assert "Nothing." in out


def test_whoami_names_every_project(repo: Path, tmp_path: Path) -> None:
    fake = Fake()
    bot = _bot(repo, fake)
    out = bot.cmd_whoami("42", _proc(tmp_path))
    for proj in bot.projects():
        assert proj["key"] in out


def test_where_is_one_message(repo: Path) -> None:
    """The owner asks in one message and the answer must be one too."""
    fake = Fake()
    _bot(repo, fake).handle(_msg("/where"))
    assert len(fake.sent()) == 1
    assert len(fake.last()) <= MAX_MESSAGE


def test_a_stranger_gets_no_diagnostic(repo: Path) -> None:
    """It names every project, every desk and everything in flight."""
    fake = Fake()
    _bot(repo, fake).handle(_msg("/whoami", user="7"))
    assert "Not authorised" in fake.last()
    assert "Dispatchers" not in fake.last()


# --- the way in ------------------------------------------------------------
def test_help_names_the_new_commands(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/help"))
    for command in ("/questions", "/why", "/progress", "/whoami", "/draftstory"):
        assert command in fake.last(), f"{command} is not in /help"


def test_nothing_open_says_so_rather_than_nothing(repo: Path) -> None:
    fake = Fake()
    _bot(repo, fake).handle(_msg("/questions"))
    assert "No open questions" in fake.last()


def test_main_refuses_to_start_without_a_whitelist(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Anyone can find a bot. Without the whitelist, anyone who does drives it."""
    from factory import telegram

    monkeypatch.setattr(telegram, "read_conf", lambda *a, **k: {"TELEGRAM_TOKEN": "x"})
    with pytest.raises(SystemExit, match="TELEGRAM_ALLOWED_USERS"):
        telegram.main()


def test_main_refuses_to_start_without_a_token(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from factory import telegram

    monkeypatch.setattr(telegram, "read_conf", lambda *a, **k: {})
    with pytest.raises(SystemExit, match="TELEGRAM_TOKEN"):
        telegram.main()
