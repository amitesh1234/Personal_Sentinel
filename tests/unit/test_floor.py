"""The office adapter, and the guard that stops us serving the app's own mock.

The bundle ships a complete, convincing mock snapshot and makes no network
call. Served unpatched it renders a factory that does not exist — which has
already happened once here and was caught by a human counting desks in a
screenshot, not by anything in this repo. These tests are that missing check.
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
from typing import Any

import pytest

from factory.api import STATE_PLACEHOLDER, state
from factory.floor import CAPABILITIES, DISPLAY, ISSUE_STATUS, floor_state

REPO = Path(__file__).resolve().parents[2]

#: The app indexes its sprite table by displayState, so a value outside this
#: set is `undefined.lamp` — a thrown error and a blank office, not a wrong
#: colour. Copied from the bundle's own table.
SPRITE_STATES = {"idle", "working", "verifying", "blocked", "stopping", "failed"}
ISSUE_STATES = {"draft", "submitted", "working", "review", "completed", "stopped", "failed"}
TEST_STATES = {"passing", "failing", "missing"}
ACCEPTANCE_STATES = {"passing", "failing", "missing", "pending"}
ROLE_STATES = {"active", "planned", "provisioning"}
#: The app groups by exactly these three. Anything else matches no filter.
DEPARTMENTS = {"product", "tech", "qa"}


def _install_module() -> Any:
    path = REPO / "scripts" / "install-office-app.py"
    spec = importlib.util.spec_from_file_location("install_office_app", path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture(scope="module")
def snapshot() -> dict[str, Any]:
    return floor_state(REPO, state(REPO))


# --- the vocabulary the app indexes by -------------------------------------
def test_every_display_state_is_one_the_app_can_draw(snapshot: dict[str, Any]) -> None:
    for agent in snapshot["agents"]:
        assert agent["displayState"] in SPRITE_STATES
    for card in snapshot["cards"]:
        if card.get("displayState") is not None:
            assert card["displayState"] in SPRITE_STATES


def test_the_display_map_cannot_grow_a_state_the_app_lacks() -> None:
    """Catches the mapping at its source, not only in today's data."""
    assert set(DISPLAY.values()) <= SPRITE_STATES


def test_the_issue_map_cannot_grow_a_status_the_app_lacks() -> None:
    assert set(ISSUE_STATUS.values()) <= ISSUE_STATES


def test_card_statuses_are_in_vocabulary(snapshot: dict[str, Any]) -> None:
    for card in snapshot["cards"]:
        assert card["status"] in ISSUE_STATES


def test_requirement_test_status_is_in_vocabulary(snapshot: dict[str, Any]) -> None:
    for req in snapshot["requirements"]:
        assert req["testStatus"] in TEST_STATES


def test_acceptance_line_status_is_in_vocabulary(snapshot: dict[str, Any]) -> None:
    for card in snapshot["cards"]:
        for line in card["acceptance"]:
            assert line["status"] in ACCEPTANCE_STATES


def test_role_states_are_in_vocabulary(snapshot: dict[str, Any]) -> None:
    for role in snapshot["roles"]:
        assert role["state"] in ROLE_STATES


# --- the envelope ----------------------------------------------------------
def test_the_envelope_has_every_key_the_app_reads(snapshot: dict[str, Any]) -> None:
    assert set(snapshot) >= {
        "generatedAt", "projects", "hosts", "departments", "roles",
        "requirements", "agents", "cards", "attention",
    }


def test_every_role_carries_can_and_cannot(snapshot: dict[str, Any]) -> None:
    """The crew cards render these lists; a role missing them renders empty."""
    for role in snapshot["roles"]:
        assert isinstance(role["can"], list)
        assert isinstance(role["cannot"], list)


def test_every_live_role_has_a_capability_entry(snapshot: dict[str, Any]) -> None:
    """A table keyed on a name nothing uses silently returns empty forever."""
    for role in snapshot["roles"]:
        assert role["role"] in CAPABILITIES, f"{role['role']} has no capabilities"


def test_the_snapshot_is_json(snapshot: dict[str, Any]) -> None:
    json.dumps(snapshot)


# --- honesty ---------------------------------------------------------------
def test_no_card_claims_a_pull_request(snapshot: dict[str, Any]) -> None:
    """Nothing opens one yet, so a number here would link to nowhere."""
    assert all(c["pr"] is None for c in snapshot["cards"])


def test_a_card_is_claimed_only_by_a_running_session(snapshot: dict[str, Any]) -> None:
    """Assigned is not claimed. The agents list is what proves a session."""
    running = {a["card"] for a in snapshot["agents"]}
    for card in snapshot["cards"]:
        if card["claimedBy"] is not None:
            assert card["id"] in running


def test_a_story_does_not_hold_its_requirements_at_failing(snapshot: dict[str, Any]) -> None:
    """A story lists its children's REQ-IDs and has no status of its own.

    Counting it would pin every requirement to `failing` for as long as the
    story is open, which is to say always.
    """
    merged = {
        c["id"] for c in snapshot["cards"]
        if c["type"] != "story" and c["status"] == "completed"
    }
    for req in snapshot["requirements"]:
        covered = [cid for cid in req["cards"] if cid in merged]
        if covered and req["test"]:
            assert req["testStatus"] == "passing", f"{req['id']} is merged and tested"


def test_criteria_come_from_the_acceptance_test(snapshot: dict[str, Any]) -> None:
    """One test function per criterion, so the functions are the list."""
    for req in snapshot["requirements"]:
        if req["test"] is None:
            assert req["criteria"] == []
        else:
            assert req["criteria"], f"{req['id']} has a test but no criteria"


# --- the installed bundle --------------------------------------------------
def test_the_installed_app_is_patched_to_read_real_state() -> None:
    """The regression test for the bug a human caught in a screenshot."""
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "window.__factoryState||" in html, "the data seam is not patched — it serves mock"
    assert STATE_PLACEHOLDER.decode() in html, "no placeholder for the server to fill"


def test_the_installer_refuses_a_bundle_it_does_not_recognise() -> None:
    mod = _install_module()
    with pytest.raises(SystemExit, match="refusing to install"):
        mod.patch("<html><body><script>console.log(1)</script></body></html>")


def test_the_installer_refuses_an_ambiguous_bundle() -> None:
    mod = _install_module()
    seam = "new Yp(e=>nh(e,ad()),2500,oh)"
    with pytest.raises(SystemExit, match="refusing to install"):
        mod.patch(f"<script>{seam};{seam}</script>")


def test_the_installer_patches_the_seam_and_injects_ahead_of_the_bundle() -> None:
    mod = _install_module()
    out = mod.patch("<html><head></head><body><script>x=new Yp(e=>nh(e,ad()),2500,oh)</script></body></html>")
    assert "new Yp(e=>window.__factoryState||nh(e,ad()),2500,oh)" in out
    assert out.index("__factoryState =") < out.index("new Yp(")
    assert mod.PLACEHOLDER in out


def test_every_card_department_is_one_the_app_groups_by(snapshot: dict[str, Any]) -> None:
    for card in snapshot["cards"]:
        assert card["department"] in DEPARTMENTS, card["key"]


def test_the_department_map_cannot_grow_a_name_the_app_lacks() -> None:
    from factory.floor import DEPARTMENTS as MAP
    assert set(MAP.values()) <= DEPARTMENTS


def test_an_agent_assignee_resolves_to_a_desk(snapshot: dict[str, Any]) -> None:
    """A task stores a Unix user; every desk is keyed by role id.

    Without the alias every card reported `assignee: null` while the board
    beside it showed four tasks at that same desk.
    """
    subtasks = [c for c in snapshot["cards"] if c["type"] != "story"]
    assert subtasks, "no subtasks to check"
    assert all(c["assignee"] is not None for c in subtasks)
