"""API behaviour."""

from __future__ import annotations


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
