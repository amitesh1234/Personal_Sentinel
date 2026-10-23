"""API behaviour."""

from __future__ import annotations

import time
from pathlib import Path


# --- the question, not the evidence ---------------------------------------
def test_the_ask_is_the_question_not_the_file_paths() -> None:
    """A [SCOPE] is written evidence-first and the choice comes last, so the
    one thing a person must answer sat under everything they could not read."""
    from factory.api import _ask
    got = _ask(
        '`rag.chunk` meets every criterion in isolation, but nothing wires it to '
        'the store: `DocumentStore(path)` defaults to `_one_chunk` '
        '(`src/rag/store.py:92`). REQ-002 says "the configured size" but the story '
        "defines no configuration surface and no card owns the wiring \u2014 widen "
        "CARD-0002's file list, add a card, or reword the requirement. "
        "A human must decide which."
    )
    assert got.startswith("REQ-002 says"), got
    assert "src/rag/store.py:92" not in got, "the evidence leaked into the question"
    assert got.endswith("A human must decide which.")


def test_the_ask_reaches_back_for_the_options() -> None:
    """'A human must decide which.' alone names no options."""
    from factory.api import _ask
    got = _ask("Wire it or do not. A human must decide which.")
    assert got.startswith("Wire it or do not."), got


def test_a_direct_question_is_taken_whole() -> None:
    from factory.api import _ask
    got = _ask("Gate 8 refuses. Who commits QA's review, and should gate 8 relent?")
    assert got.endswith("should gate 8 relent?"), got


def test_nothing_is_invented_when_there_is_no_question() -> None:
    """A wrong summary is worse than none: it is the wrong question answered
    confidently. The caller shows the whole verdict instead."""
    from factory.api import _ask
    assert _ask("The chunker is fine and nothing else was found.") == ""
    assert _ask("") == ""


def test_only_the_kinds_that_wait_carry_an_ask() -> None:
    from factory.api import _DECIDES

    # The invariant is which kinds WAIT FOR A PERSON, not a snapshot of the
    # set. ASK joined them: product writes [CLARIFY] while interrogating an ask
    # and [ASK] once it has revised all it can and the rest needs a decision --
    # the same event, one rung later. While ASK was absent the notifier said
    # "product has questions for you" and /questions said "nothing waiting",
    # because `id`, `ask` and settled-tracking are all keyed off this set.
    for waits in ("SCOPE", "CLARIFY", "ASK"):
        assert waits in _DECIDES, f"{waits} stops and waits for a person"

    # The half that actually guards something: a hand-off, a verdict or a note
    # must never summon the owner.
    for noise in ("ASSIGN", "DEFECT", "READY", "ASSUME", "NOTE", "APPROVE"):
        assert noise not in _DECIDES


def test_an_orphan_ask_is_its_own_question(tmp_path: Path) -> None:
    """QA writes [ASK] after a verdict, so it phrases that verdict. Product
    writes one with no verdict above it, when it has revised all it can and the
    rest needs a decision. That ASK IS the question: with nothing to attach to
    it used to be discarded, so the owner was told by Telegram that product had
    questions and the board answered that nothing was waiting."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "product-a-story.md").write_text(
        "[ASSIGN] spec cycle=0 :: product is writing the story\n"
        "[ASK] Should the receiving half be built first?\n"
        "[ASSIGN] human cycle=0 :: the rest needs you\n",
        encoding="utf-8",
    )
    rows = [r for r in thread(tmp_path, "a-story") if r["kind"] == "ASK"]
    assert len(rows) == 1, "an ASK with no verdict above it stands alone"
    assert rows[0]["id"], "and carries an id, so it can be answered"
    assert "receiving half" in rows[0]["ask"]


def test_two_orphan_asks_stay_two_questions(tmp_path: Path) -> None:
    """With ASK in _DECIDES, a second standalone question attached itself to
    the first and vanished -- two raised, one visible. An ASK phrases a
    verdict, never another ASK."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "product-a-story.md").write_text(
        "[ASK] First question?\n"
        "[ASSIGN] spec cycle=1 :: product revised again\n"
        "[ASK] Second, different question?\n",
        encoding="utf-8",
    )
    rows = [r for r in thread(tmp_path, "a-story") if r["kind"] == "ASK"]
    assert len(rows) == 2, "both questions are answerable"
    assert rows[0]["id"] != rows[1]["id"], "and each has its own id"


def test_an_ask_after_an_answer_is_a_new_question(tmp_path: Path) -> None:
    """An ASK phrases a verdict that is still OPEN. Once a question has been
    answered, a later ASK is a NEW question, not a restatement of the settled
    one. Product's fresh escalation bound itself to a CLARIFY answered twelve
    answers earlier and disappeared: the thread showed twelve settled questions
    and the new one nowhere, while Telegram said "some of it needs you"."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "product-a-story.md").write_text(
        "[CLARIFY] product :: An old question?\n"
        "[ANSWER] q=qold cycle=0 :: human answered; see a-story.md\n"
        "[ASK] A brand new question nobody has answered?\n",
        encoding="utf-8",
    )
    asks = [r for r in thread(tmp_path, "a-story") if r["kind"] == "ASK"]
    assert len(asks) == 1, "the new ASK must not bind to the answered CLARIFY"
    assert asks[0]["id"], "and must be answerable"
    assert "brand new" in asks[0]["ask"]


def test_qas_own_plain_question_beats_the_extraction(tmp_path: Path) -> None:
    """Extraction reads prose written for an engineer. When QA states the
    choice plainly itself, that is the question and nothing is inferred."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "0002.md").write_text(
        "[SCOPE:P1:REQ-002] `DocumentStore(path)` defaults to `_one_chunk` "
        "(`src/rag/store.py:92`). A human must decide which.\n"
        "[ASK] Should storing a document split it automatically, "
        "or only when the caller asks?\n",
        encoding="utf-8",
    )
    rows = thread(tmp_path, "0002")
    assert len(rows) == 1, "the [ASK] stands as a second thing to answer"
    assert rows[0]["kind"] == "SCOPE"
    assert rows[0]["ask"] == (
        "Should storing a document split it automatically, "
        "or only when the caller asks?"
    )
    assert "store.py:92" in rows[0]["text"], "the technical finding is still kept"


def test_extraction_still_covers_a_verdict_with_no_ask(tmp_path: Path) -> None:
    """Worker [CLARIFY]s have no such convention, and older reviews predate it."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "0003.md").write_text(
        "[SCOPE:P1:REQ-009] Wire it or do not. A human must decide which.\n",
        encoding="utf-8",
    )
    rows = thread(tmp_path, "0003")
    assert rows[0]["ask"].startswith("Wire it or do not."), rows[0]["ask"]


# --- which part of the floor a card is on ---------------------------------
def test_a_department_is_one_the_app_knows() -> None:
    """This said 'delivery' for three statuses, which is a Unix user. floor.py
    translated it and /api/board served it raw, so the same card was in two
    departments depending which endpoint you asked."""
    from factory.api import DEPARTMENT, ROLE_DEPARTMENT
    known = {"product", "tech", "qa"}
    assert set(DEPARTMENT.values()) <= known, DEPARTMENT
    assert set(ROLE_DEPARTMENT.values()) <= known, ROLE_DEPARTMENT


def test_a_card_waiting_on_a_human_stays_with_the_desk_that_sent_it_up() -> None:
    """blocked and landed mean a human holds it, and the human is not a
    department. Mapping both to product put a task QA had just reviewed in
    product's column — not where the work is, nor who last touched it."""
    from factory.api import _department
    assert _department("blocked", "qa-exec") == "qa"
    assert _department("landed", "work") == "tech"


def test_an_unknown_desk_falls_back_rather_than_inventing_a_department() -> None:
    from factory.api import _department
    assert _department("blocked", "") == "product"
    assert _department("landed", "human") == "product"


def test_a_status_that_knows_its_department_still_wins() -> None:
    from factory.api import _department
    assert _department("review", "work") == "qa", "status beats the stale assignee"
    assert _department("working", "qa-exec") == "tech"


def test_only_the_newest_unanswered_question_is_still_a_question(tmp_path: Path) -> None:
    """A journal keeps every decision ever taken, so a task on its second
    review carried two [SCOPE]s — both rendered as 'Needs your decision', with
    the settled one first because it was written first. The screen asked for a
    ruling on something already ruled on and hid the live question below it."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "0002.md").write_text(
        "[SCOPE:P1:REQ-002] Who owns the wiring? A human must decide which.\n"
        "[ANSWER] cycle=0 :: human answered; see answers/CARD-0002.md\n"
        "[SCOPE:P1:REQ-002] Indentation. A human must decide which.\n"
        "[ASK] Should an indented paragraph keep its indentation?\n",
        encoding="utf-8",
    )
    rows = thread(tmp_path, "0002")
    scopes = [e for e in rows if e["kind"] == "SCOPE"]
    assert len(scopes) == 2
    assert not scopes[0]["ask"] and scopes[0]["settled"], "an answered question is history"
    assert scopes[0]["text"], "settled, but still worth reading"
    assert scopes[1]["ask"] == "Should an indented paragraph keep its indentation?"


def test_an_unanswered_question_is_not_superseded_by_a_later_one(tmp_path: Path) -> None:
    """This used to assert the opposite, and the opposite was a guess. QA can
    raise two distinct findings in one review; calling the first settled
    because a second arrived loses a question nobody ever answers."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "0003.md").write_text(
        "[SCOPE:P1:REQ-001] First. A human must decide which.\n"
        "[SCOPE:P1:REQ-001] Second, a different thing. A human must decide which.\n",
        encoding="utf-8",
    )
    rows = [e for e in thread(tmp_path, "0003") if e["kind"] == "SCOPE"]
    assert len(rows) == 2
    assert rows[0]["ask"] and rows[1]["ask"], "both are unanswered, so both stand"


# --- sessions -------------------------------------------------------------
def test_a_session_survives_a_restart(tmp_path: Path, monkeypatch) -> None:
    """They lived in a dict, so every restart signed everyone out — and a
    card's buttons are drawn only for a session, so the effect was not 'please
    log in again' but an Answer button silently missing from a task that was
    waiting for an answer."""
    from factory import api
    monkeypatch.setattr(api, "TOKEN_PATH", tmp_path / "ui-token")
    monkeypatch.setattr(api, "_SESSIONS", {"abc": time.time() + 3600})
    api._save_sessions()
    monkeypatch.setattr(api, "_SESSIONS", {})
    api._load_sessions()
    assert "abc" in api._SESSIONS


def test_an_expired_session_is_not_restored(tmp_path: Path, monkeypatch) -> None:
    from factory import api
    monkeypatch.setattr(api, "TOKEN_PATH", tmp_path / "ui-token")
    monkeypatch.setattr(api, "_SESSIONS", {"stale": time.time() - 1,
                                           "live": time.time() + 3600})
    api._save_sessions()
    monkeypatch.setattr(api, "_SESSIONS", {})
    api._load_sessions()
    assert "stale" not in api._SESSIONS
    assert "live" in api._SESSIONS


def test_the_session_file_is_not_readable_by_anyone_else(tmp_path: Path, monkeypatch) -> None:
    from factory import api
    monkeypatch.setattr(api, "TOKEN_PATH", tmp_path / "ui-token")
    monkeypatch.setattr(api, "_SESSIONS", {"abc": time.time() + 3600})
    api._save_sessions()
    assert api._session_file().stat().st_mode & 0o077 == 0, "a session id is a credential"


def test_a_corrupt_session_file_does_not_lock_everyone_out(tmp_path: Path, monkeypatch) -> None:
    """A half-written file must cost a re-login, not the whole board."""
    from factory import api
    monkeypatch.setattr(api, "TOKEN_PATH", tmp_path / "ui-token")
    (tmp_path / "sessions.json").write_text("{not json", encoding="utf-8")
    monkeypatch.setattr(api, "_SESSIONS", {})
    api._load_sessions()
    assert api._SESSIONS == {}


def test_two_unanswered_questions_both_stay_open(tmp_path: Path) -> None:
    """Keeping only the newest called the rest settled, on the theory that a
    later question supersedes an earlier. That is a guess, and it is wrong when
    QA raises two distinct findings in one review: the first vanishes from the
    screen while still unanswered and nothing asks about it again."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "0007.md").write_text(
        "[SCOPE:P1:REQ-001] First thing. A human must decide which.\n"
        "[ASK] Should A or B?\n"
        "[SCOPE:P1:REQ-002] Second thing. A human must decide which.\n"
        "[ASK] Should C or D?\n",
        encoding="utf-8",
    )
    opens = [e for e in thread(tmp_path, "0007") if e.get("ask")]
    assert len(opens) == 2, [e.get("ask") for e in opens]
    assert opens[0]["ask"] == "Should A or B?"
    assert opens[1]["ask"] == "Should C or D?"
    assert opens[0]["id"] != opens[1]["id"], "two questions need two ids"


def test_answering_one_of_two_leaves_the_other_on_screen(tmp_path: Path) -> None:
    from factory.api import question_id, thread
    first = "[SCOPE:P1:REQ-001] First thing. A human must decide which."
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "0008.md").write_text(
        first + "\n[ASK] Should A or B?\n"
        "[SCOPE:P1:REQ-002] Second thing. A human must decide which.\n"
        "[ASK] Should C or D?\n"
        f"[ANSWER] q={question_id(first.split(']', 1)[1])} cycle=0 :: answered\n",
        encoding="utf-8",
    )
    opens = [e for e in thread(tmp_path, "0008") if e.get("ask")]
    assert len(opens) == 1 and opens[0]["ask"] == "Should C or D?"


def test_a_wrapped_question_is_read_whole(tmp_path: Path) -> None:
    """A [CLARIFY] is one bullet wrapped over a dozen lines. The parser's rule
    — prose belongs to the signal that FOLLOWS — was written for QA, which
    states findings then a verdict. Applied here it left the question one
    truncated line long with the actual question attached to the [ASSIGN]
    underneath, so the board had nothing to show and the answer was recorded
    against no question at all."""
    from factory.api import thread
    (tmp_path / "review").mkdir()
    (tmp_path / "review" / "0011.md").write_text(
        "[CLARIFY:P1:REQ-010] REQ-010 names a search entry point\n"
        "  that does not exist and no requirement defines.\n"
        "  Does this task owe a search method, and what does it return?\n"
        "[ASSIGN] human cycle=0 :: the worker raised a question\n",
        encoding="utf-8",
    )
    q = next(e for e in thread(tmp_path, "0011") if e["kind"] == "CLARIFY")
    assert q["meta"] == "P1:REQ-010", "the severity and REQ-ID were lost"
    assert "does not exist" in q["text"], "the question was truncated at line one"
    assert q["ask"].startswith("Does this task owe"), q["ask"]


# --- product's own questions, raised before any task exists ----------------
#
# These three guard the spec stage's new first half: product asks before it
# writes. Every one of them is a harness failure that actually happened to a
# worker question and would have happened again here, in a journal nothing was
# globbing and under a card id that does not exist yet.
def _product_journal(repo: Path, slug: str, questions: int) -> Path:
    (repo / "review").mkdir(parents=True, exist_ok=True)
    (repo / "inbox").mkdir(exist_ok=True)
    (repo / "requirements").mkdir(exist_ok=True)
    body = ["[ASSIGN] spec round=1 :: product is hardening the ask"]
    for n in range(1, questions + 1):
        body += [f"technical scope for {n}: src/thing.py:{n}0",
                 f"[CLARIFY] product :: question {n}?",
                 f"[ASK] plain language {n}?"]
    path = repo / "review" / f"product-{slug}.md"
    path.write_text("\n".join(body) + "\n", encoding="utf-8")
    return path


def test_product_questions_reach_the_desk_at_all(tmp_path: Path) -> None:
    """review/ was globbed as `[0-9]*.md` — task threads only. Product's own
    journal is review/product-<slug>.md, so it raised questions into a file
    nothing read and the office showed product idle with an empty desk."""
    from factory.api import _story_desk_work
    _product_journal(tmp_path, "add-reranking", 2)
    spec = _story_desk_work(tmp_path, {"stories": []})["spec"]
    assert [i["id"] for i in spec] == ["add-reranking"], spec
    assert "2 questions" in spec[0]["title"], spec[0]["title"]


def test_answering_one_story_question_does_not_clear_the_others(tmp_path: Path) -> None:
    """Product raises everything in one round, so several questions are open at
    once. Deciding open/closed from the LAST mark meant the first answer
    appended an [ANSWER], made the last mark an answer, and cleared the desk
    with the rest still unanswered."""
    from factory.api import _story_desk_work, write_answer
    _product_journal(tmp_path, "s", 3)

    def open_count() -> int:
        spec = _story_desk_work(tmp_path, {"stories": []})["spec"]
        return int(spec[0]["title"].split()[0]) if spec else 0

    assert open_count() == 3
    write_answer(tmp_path, "s", "first", question="q1")
    assert open_count() == 2, "one answer settles one question, not all of them"
    write_answer(tmp_path, "s", "second", question="q2")
    assert open_count() == 1
    write_answer(tmp_path, "s", "third", question="q3")
    assert open_count() == 0


def test_a_story_answer_is_journalled_where_product_will_look(tmp_path: Path) -> None:
    """write_answer keyed the journal off the digits in the card id. A story
    slug has none, so "".zfill(4) sent every answer to review/0000.md: lost to
    the story that asked, and appended to a task that asked nothing."""
    from factory.api import thread, write_answer
    _product_journal(tmp_path, "add-reranking", 1)
    target = write_answer(tmp_path, "add-reranking", "the same top_k", question="qx")
    assert target.name == "add-reranking.md", target
    assert not (tmp_path / "review" / "0000.md").exists(), "answer went to card 0000"
    journal = (tmp_path / "review" / "product-add-reranking.md").read_text(encoding="utf-8")
    assert "[ANSWER]" in journal and "add-reranking.md" in journal

    # Settled, so it keeps its text and loses its ask — it is the record of a
    # decision now, not a question. That is _settle's existing contract and the
    # reason the screen stops offering an answer box for it.
    entries = [e for e in thread(tmp_path, "add-reranking") if e["kind"] == "CLARIFY"]
    assert len(entries) == 1
    assert entries[0]["ask"] == "", "an answered question still asked to be answered"


def test_a_story_question_reads_as_plain_line_plus_technical_detail(tmp_path: Path) -> None:
    """The shape asked for: one line anyone can read, with the file paths and
    REQ-IDs behind it rather than in front of it."""
    from factory.api import thread
    _product_journal(tmp_path, "add-reranking", 1)
    entries = [e for e in thread(tmp_path, "add-reranking") if e["kind"] == "CLARIFY"]
    assert len(entries) == 1
    assert entries[0]["ask"] == "plain language 1?"
    assert "src/thing.py:10" not in entries[0]["ask"], "technical scope leaked into the line"
    assert "src/thing.py:10" in entries[0]["detail"]
    assert entries[0]["id"], "a question with no id cannot be answered individually"


# --- progress rollups ------------------------------------------------------
#
# The owner's two questions: how many stories are pending, and how far through is
# each one. The data was always there — board() nests tasks under stories and
# each carries a status — and nothing added it up, so the answer was "read the
# nine rows yourself", which is not an answer you can get in a chat message.
def _tasks(*statuses: str) -> list[dict[str, object]]:
    """Task rows with nothing in them but what the rollup reads."""
    return [{"id": f"{n:04d}", "status": s} for n, s in enumerate(statuses, 1)]


def test_a_third_of_a_story_reads_as_a_third() -> None:
    """Floor, not round, and no float leaking into the payload: `percent` is what
    a sentence is built from, and "33.33333333333333% done" is not a sentence."""
    from factory.api import _story_progress
    got = _story_progress(_tasks("merged", "working", "draft"))
    assert got["done"] == 1
    assert got["percent"] == 33, got
    assert isinstance(got["percent"], int)


def test_a_nearly_finished_story_is_not_reported_finished() -> None:
    """The one number someone acts on. Rounding 199/200 up to 100 says the story
    is done while a task is still open, and nothing downstream can tell."""
    from factory.api import _story_progress
    assert _story_progress(_tasks(*(["merged"] * 199), "working"))["percent"] == 99


def test_a_story_with_no_tasks_divides_by_nothing() -> None:
    """Product writes requirements/<slug>.md before the split runs, so EVERY
    story is briefly task-less. A ZeroDivisionError here comes out of state(),
    which has no per-story recovery, and blanks the whole board."""
    from factory.api import _story_progress
    got = _story_progress([])
    assert got == {"tasks": 0, "done": 0, "in_flight": 0, "waiting": 0,
                   "pending": 0, "percent": 0}, got


def test_an_unsplit_story_is_not_a_finished_story() -> None:
    """`done == tasks` is vacuously true of a story with no tasks. Without the
    guard a freshly specced project — six stories, nothing split yet — reports
    itself complete, which is the single most wrong sentence this can produce."""
    from factory.api import _project_progress
    got = _project_progress([{"slug": "unsplit", "tasks": []}])
    assert got["stories"] == 1
    assert got["stories_done"] == 0, "a story nobody has split is not done"
    assert got["percent"] == 0
    # And it is pending, not nothing: the ask is written and nothing has come out
    # of it. Counted as neither, a just-specced project is indistinguishable from
    # an empty one, which is the pair the owner most needs to tell apart.
    assert got["stories_pending"] == 1


def test_every_status_lands_in_exactly_one_bucket() -> None:
    """The vocabulary is read out of board._derive_status's own source, the way
    test_floor.py reads it, so adding a tenth status fails HERE rather than being
    silently counted as "not started" — which is how `approved` reached two of its
    five consumers and drew a fully reviewed task as nobody's."""
    import inspect
    import re

    from factory import board
    from factory.api import TASK_BUCKET, _story_progress
    statuses = set(re.findall(r'return "(\w+)"', inspect.getsource(board._derive_status)))
    assert {"approved", "landed", "merged"} <= statuses, "read the wrong function"

    missing = sorted(statuses - set(TASK_BUCKET))
    assert not missing, f"TASK_BUCKET has no bucket for {missing}"
    assert set(TASK_BUCKET.values()) == {"done", "in_flight", "waiting", "pending"}
    assert not set(TASK_BUCKET) - statuses, "TASK_BUCKET buckets a word nothing derives"

    # And the buckets partition: one story holding one task of every status must
    # add up to the total, or a caller rendering all four lines shows numbers
    # that do not sum to the figure beside them.
    got = _story_progress(_tasks(*sorted(statuses)))
    assert got["tasks"] == len(statuses)
    assert got["done"] + got["in_flight"] + got["waiting"] + got["pending"] == len(statuses)


def test_an_unknown_status_is_counted_somewhere_rather_than_crashing() -> None:
    """Belt and braces behind the test above. A KeyError out of here reaches
    state(), which has no recovery, and a blank board looks exactly like a project
    with nothing in it — the difference that matters most on the screen."""
    from factory.api import _story_progress
    got = _story_progress(_tasks("merged", "sideways"))
    assert got["tasks"] == 2
    assert got["done"] + got["in_flight"] + got["waiting"] + got["pending"] == 2
    assert got["pending"] == 1, "the fallback must not invent an alarm"


def test_landed_is_not_done_because_it_is_not_on_the_trunk() -> None:
    """`landed` is merged into the story branch only. Calling it done answers
    "how many tasks are done" with work no user can reach — and the number would
    have to go DOWN the first time a story branch was abandoned."""
    from factory.api import TASK_BUCKET, _story_progress
    assert TASK_BUCKET["landed"] == "waiting"
    got = _story_progress(_tasks("landed", "landed"))
    assert got["done"] == 0 and got["percent"] == 0
    assert got["waiting"] == 2, "the only move left is yours, so it is on your desk"


def test_waiting_on_you_is_blocked_approved_and_landed_and_nothing_else() -> None:
    """Named explicitly, because the three wait for three different reasons and
    merging them was a decision: `blocked` wants a decision, `approved` wants a
    merge, `landed` wants the story taken to trunk. All three are your move, and
    the per-task status is one field away for a caller that wants them apart."""
    from factory.api import TASK_BUCKET, _project_progress, _story_progress
    assert {s for s, b in TASK_BUCKET.items() if b == "waiting"} == {
        "blocked", "approved", "landed"}
    story = {"slug": "s", "tasks": _tasks("blocked", "approved", "landed", "working",
                                         "defect", "review", "draft", "queued", "merged")}
    story["progress"] = _story_progress(story["tasks"])
    assert story["progress"]["waiting"] == 3
    assert _project_progress([story])["waiting_on_you"] == 3


def test_a_task_an_agent_is_fixing_is_not_waiting_on_you() -> None:
    """All four verdicts that derive `defect` send it back to an AGENT — [REWORK]
    to the worker, [WEAK-TEST] to the QA worker, [SPLIT-WRONG] to the split. It
    becomes yours only at the cycle cap, which _derive_status derives as
    `blocked`. Bucketing defect as waiting would put every send-back on your desk
    and make the one number that asks for something unreadable."""
    from factory.api import _story_progress
    got = _story_progress(_tasks("defect", "review", "working"))
    assert got["in_flight"] == 3 and got["waiting"] == 0


def test_a_queued_task_has_not_started() -> None:
    """Start was pressed and no agent has it: no branch, no commits, nothing has
    happened to the code. In flight would claim an agent is working on it."""
    from factory.api import _story_progress
    got = _story_progress(_tasks("draft", "queued"))
    assert got["pending"] == 2 and got["in_flight"] == 0


def test_the_project_totals_are_the_sum_over_the_stories() -> None:
    """The invariant a caller leans on: the figure at the top and the figures in
    the list are the same arithmetic. Two separate derivations disagree the first
    time one is edited alone, which is this module's whole thesis."""
    from factory.api import _project_progress, _story_progress
    stories = [
        {"slug": "a", "tasks": _tasks("merged", "merged", "working")},
        {"slug": "b", "tasks": _tasks("blocked", "draft")},
        {"slug": "c", "tasks": []},
        {"slug": "d", "tasks": _tasks("landed", "merged", "review", "queued")},
    ]
    for s in stories:
        s["progress"] = _story_progress(s["tasks"])
    got = _project_progress(stories)

    assert got["tasks"] == sum(s["progress"]["tasks"] for s in stories) == 9
    assert got["tasks_done"] == sum(s["progress"]["done"] for s in stories) == 3
    assert got["waiting_on_you"] == sum(s["progress"]["waiting"] for s in stories) == 2
    assert got["stories"] == 4
    assert got["percent"] == 33, "3 of 9, floored"


def test_the_story_counters_say_which_stories_need_you() -> None:
    from factory.api import _project_progress, _story_progress
    stories = [
        {"slug": "done", "tasks": _tasks("merged", "merged")},
        {"slug": "untouched", "tasks": _tasks("draft", "queued")},
        {"slug": "busy", "tasks": _tasks("working", "merged")},
        {"slug": "unsplit", "tasks": []},
    ]
    for s in stories:
        s["progress"] = _story_progress(s["tasks"])
    got = _project_progress(stories)
    assert got["stories_done"] == 1
    assert got["stories_pending"] == 2, "the unsplit story is pending too"
    assert got["stories_active"] == 1


def test_a_story_whose_branch_is_complete_is_ready_for_you_not_done() -> None:
    """The gap the three contract counters cannot express: all tasks landed means
    the story branch is finished and nothing has reached the trunk, so it is
    neither done, nor pending, nor active — and it is the one thing on the
    owner's list that they can act on in one move."""
    from factory.api import _project_progress, _story_progress
    story = {"slug": "ready", "tasks": _tasks("landed", "merged", "landed")}
    story["progress"] = _story_progress(story["tasks"])
    got = _project_progress([story])
    assert got["stories_ready"] == 1
    assert got["stories_done"] == 0 and got["stories_active"] == 0
    assert got["stories_pending"] == 0


def test_a_finished_story_is_not_offered_for_merging_again() -> None:
    """Without the `landed` floor this is a second, worse spelling of
    stories_done: every story that finished would land on the owner's to-merge
    list and stay there."""
    from factory.api import _project_progress
    assert _project_progress([{"slug": "s", "tasks": _tasks("merged", "merged")}])[
        "stories_ready"] == 0


def test_one_blocked_task_stops_a_story_being_ready_to_merge() -> None:
    """`done + waiting == tasks` is also true with one task blocked on a [SCOPE],
    which is ready for nothing until someone answers the question — so readiness
    reads the statuses, not the coarse bucket."""
    from factory.api import _project_progress
    got = _project_progress([{"slug": "s", "tasks": _tasks("merged", "landed", "blocked")}])
    assert got["stories_ready"] == 0
    assert got["waiting_on_you"] == 2


def test_the_rollup_only_adds_keys(tmp_path: Path) -> None:
    """floor.py and the UI read counts, stories, orphan_tasks, crew, rooms and
    corridor. Progress is additive or it is a rewrite of the board."""
    from factory.api import state
    for sub in ("requirements", "tasks", "logs/tasks", "review"):
        (tmp_path / sub).mkdir(parents=True)
    (tmp_path / "requirements" / "thing.md").write_text(
        "---\ntitle: A thing\n---\n\n- REQ-001 WHEN asked THE SYSTEM SHALL answer.\n",
        encoding="utf-8",
    )
    (tmp_path / "tasks" / "thing").mkdir()
    # `task: "0001"`, quoted, the way intake writes it — board._card_number only
    # zero-pads a string of digits, so "CARD-0001" here is passed through whole
    # and every journal lookup goes to review/CARD-0001.md, which never exists.
    # The task then reads `draft` whatever its journal says, and the fixture
    # quietly stops testing anything but the draft path.
    (tmp_path / "tasks" / "thing" / "0001-do-it.md").write_text(
        '---\ntask: "0001"\nstory: thing\ntitle: Do it\n---\n', encoding="utf-8")
    (tmp_path / "review" / "0001.md").write_text(
        "[APPROVE] the lead read it\n", encoding="utf-8")

    got = state(tmp_path, tmp_path / "index.db")
    for key in ("counts", "stories", "orphan_tasks", "crew", "rooms", "corridor"):
        assert key in got, f"{key} went missing"
    assert got["counts"] == {"approved": 1}, "the flat tally is untouched"
    assert got["stories"][0]["progress"] == {
        "tasks": 1, "done": 0, "in_flight": 0, "waiting": 1, "pending": 0, "percent": 0}
    assert got["project_progress"]["stories"] == 1
    assert got["project_progress"]["tasks"] == 1
    assert got["project_progress"]["waiting_on_you"] == 1
