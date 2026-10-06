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
    assert _DECIDES == {"SCOPE", "CLARIFY"}
    for noise in ("ASSIGN", "DEFECT", "READY", "ASSUME", "NOTE"):
        assert noise not in _DECIDES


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
