"""The office adapter, and the guard that stops us serving the app's own mock.

The bundle ships a complete, convincing mock snapshot and makes no network
call. Served unpatched it renders a factory that does not exist — which has
already happened once here and was caught by a human counting desks in a
screenshot, not by anything in this repo. These tests are that missing check.
"""

from __future__ import annotations

import importlib.util
import json
import re
import tempfile
from pathlib import Path
from typing import Any

import pytest

from factory.api import STATE_PLACEHOLDER, state
from factory.floor import (
    CAPABILITIES,
    DISPLAY,
    ISSUE_STATUS,
    PROJECT,
    _attention,
    floor_state,
)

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


def test_criteria_are_what_you_specified(snapshot: dict[str, Any]) -> None:
    """Intent first, evidence beside it.

    The criteria a person reads are the ones written in the story file. The
    acceptance test's function names are reported separately — a spec with
    four criteria and a test asserting two is a fact worth seeing, and
    collapsing them into one list hides exactly that.
    """
    for req in snapshot["requirements"]:
        assert req["criteria"] == (req["criteriaSpecified"] or req["criteriaTested"])
        if req["test"] is None:
            assert req["criteriaTested"] == []


def test_a_requirement_with_no_test_still_shows_its_criteria(tmp_path: Path) -> None:
    """The old rule returned [] until someone wrote a test.

    That reads as "nothing was asked for" when it means "nothing is checked
    yet" — the more dangerous of the two by a distance.
    """
    from factory import intake, projects

    home = Path(projects.create("CritFixture", self_repo=REPO, root=tmp_path)["path"])
    intake.create_story(home, "Login")
    intake.add_requirements(home, "login", [
        {"text": "WHEN a THE SYSTEM SHALL b", "criteria": ["First thing", "Second thing"]},
    ])
    snap = floor_state(home, state(home))
    req = next(r for r in snap["requirements"] if r["id"] == "REQ-001")
    assert req["test"] is None
    assert req["criteria"] == ["First thing", "Second thing"]
    assert req["criteriaTested"] == []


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


def _minimal_bundle(mod: Any) -> str:
    """Every site the installer requires, and nothing else."""
    sites = ";".join(before for _, before, _ in mod.SEATING + mod.ROAMING)
    return ("<html><head></head><body><script>"
            f"x=new Yp(e=>nh(e,ad()),2500,oh);{sites}"
            "</script></body></html>")


def test_the_installer_patches_the_seam_and_injects_ahead_of_the_bundle() -> None:
    mod = _install_module()
    out = mod.patch(_minimal_bundle(mod))
    assert "new Yp(e=>window.__factoryState||nh(e,ad()),2500,oh)" in out
    assert out.index("__factoryState =") < out.index("new Yp(")
    assert mod.PLACEHOLDER in out


def test_every_card_department_is_one_the_app_groups_by(snapshot: dict[str, Any]) -> None:
    for card in snapshot["cards"]:
        assert card["department"] in DEPARTMENTS, card["key"]


def test_the_department_map_cannot_grow_a_name_the_app_lacks() -> None:
    from factory.floor import DEPARTMENTS as MAP
    assert set(MAP.values()) <= DEPARTMENTS


def test_an_agent_assignee_resolves_to_a_desk(tmp_path: Path) -> None:
    """A task stores a Unix user; every desk is keyed by role id.

    Without the alias every card reported `assignee: null` while the board
    beside it showed four tasks at that same desk.

    Built on its own fixture rather than read from the live repo: the first
    version asserted the repo had tasks, and died the day the board was
    cleared. A test that needs the factory to be busy is a test that fails
    for the wrong reason.
    """
    from factory import intake, projects

    home = Path(projects.create("Fixture", self_repo=REPO, root=tmp_path)["path"])
    intake.create_story(home, "Login", "Signing in.")
    intake.add_requirements(home, "login", ["WHEN a THE SYSTEM SHALL b"])
    intake.create_task(home, "login", "Token issuer", claims=["REQ-001"])

    snap = floor_state(home, state(home))
    subtasks = [c for c in snap["cards"] if c["type"] != "story"]
    assert subtasks, "the fixture built no task"
    assert all(c["assignee"] is not None for c in subtasks)
    assert all(c["assignee"]["role"] in {"work", "qa-exec", None} or
               c["assignee"]["kind"] == "human" for c in subtasks)


# --- seating ---------------------------------------------------------------
def test_the_installed_app_seats_a_staffed_but_idle_desk() -> None:
    """A live role with no session must read as "hired, nothing to do".

    Unpatched the app draws a chair and no person, which is the same picture
    it draws for a role that does not exist yet.
    """
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert 'g.state)==="active"' in html, "a live role is not counted as seated"
    assert 'occupied&&t.displayState!=="idle"' not in html, "idle sitters are not drawn"
    assert 's.displayState==="idle")&&' in html, "an idle desk loses its nameplate"


def test_the_installer_refuses_when_a_seating_site_is_missing() -> None:
    mod = _install_module()
    seam = "new Yp(e=>nh(e,ad()),2500,oh)"
    with pytest.raises(SystemExit, match="scene patch"):
        mod.patch(f"<script>{seam}</script>")


def test_the_installer_refuses_an_ambiguous_seating_site() -> None:
    mod = _install_module()
    seam = "new Yp(e=>nh(e,ad()),2500,oh)"
    doubled = "".join(before + ";" for _, before, _ in mod.SEATING) * 2
    with pytest.raises(SystemExit, match="scene patch"):
        mod.patch(f"<script>{seam};{doubled}</script>")
    assert seam  # the data seam itself is single; only the seating sites doubled


def test_no_seating_patch_introduces_motion() -> None:
    """Seating itself animates nothing.

    Walking is now deliberate and lives in ROAMING; this keeps the two
    separate, so a sitter cannot start twitching by accident.
    """
    mod = _install_module()
    for name, _, after in mod.SEATING:
        assert "frame" not in after, name
        assert "ANIMATES" not in after and "qa.has" not in after, name


# --- attention -------------------------------------------------------------
def test_a_task_assigned_to_you_is_waiting_on_you(snapshot: dict[str, Any]) -> None:
    """Nobody else will move it, so it belongs on the attention list.

    Leaving it off was a real hole: the desk read "1 waiting on you" while the
    header counted 0, because the note and the list were computed separately.
    """
    mine = [
        c for c in snapshot["cards"]
        if c["type"] != "story"
        and (c.get("assignee") or {}).get("kind") == "human"
        and c["status"] != "completed"
    ]
    listed = {a["card"] for a in snapshot["attention"]}
    for card in mine:
        assert card["id"] in listed, f"{card['key']} sits with you but is not listed"


def test_the_desk_note_and_the_header_cannot_disagree(snapshot: dict[str, Any]) -> None:
    """Both are read off the one list, so there is nothing to keep in step."""
    note = next(r.get("note") for r in snapshot["roles"] if r["role"] == "human")
    count = len(snapshot["attention"])
    assert note == (f"{count} waiting on you" if count else "All clear")


def test_a_finished_task_stops_asking_for_you(snapshot: dict[str, Any]) -> None:
    done = {c["id"] for c in snapshot["cards"] if c["status"] == "completed"}
    assert not (done & {a["card"] for a in snapshot["attention"]})


def test_attention_severities_are_ones_the_app_knows(snapshot: dict[str, Any]) -> None:
    for a in snapshot["attention"]:
        assert a["severity"] in {"P1", "P2"}


def test_every_attention_reason_has_a_label_in_the_app() -> None:
    """The app's label chain ends in "Blocked" for anything it does not know.

    A task merely sitting on your desk was therefore announced as blocked,
    which is a different and much worse fact.
    """
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert '"assigned"?"On your desk"' in html, "the app was not taught the case"

    # The app reads the TAG first, then the reason. An entry is labelled
    # correctly if either half is one it knows; checking reasons alone would
    # flag input-required, which is fine because it always carries CLARIFY.
    tags = {"CLARIFY", "SCOPE"}
    reasons = {"failed", "unacknowledged-assume", "assigned"}
    for entry in _attention(state(REPO), floor_state(REPO, state(REPO))["cards"], PROJECT):
        assert entry["tag"] in tags or entry["reason"] in reasons, entry


def test_the_attention_strip_counts_tasks_not_cards() -> None:
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert '"1 task needs you"' in html
    assert '"1 card needs you"' not in html


# --- who stays at their desk ----------------------------------------------
def test_every_role_reports_what_is_assigned_to_it(snapshot: dict[str, Any]) -> None:
    """The office keys roaming on this, so a missing field means wandering."""
    for role in snapshot["roles"]:
        assert isinstance(role.get("assigned"), int), role["role"]


def test_assigned_counts_the_desk_not_the_session(snapshot: dict[str, Any]) -> None:
    """Having work and doing it are different numbers."""
    for role in snapshot["roles"]:
        held = [
            c for c in snapshot["cards"]
            if c["type"] != "story"
            and (c.get("assignee") or {}).get("role") == role["role"]
            and c["status"] != "completed"
        ]
        if role["role"] == "human":
            held = [
                c for c in snapshot["cards"]
                if c["type"] != "story"
                and (c.get("assignee") or {}).get("kind") == "human"
                and c["status"] != "completed"
            ]
        assert role["assigned"] == len(held), role["role"]


def test_the_office_roams_on_assignment_not_on_sessions() -> None:
    """A desk with work queued sits still, even with nothing running."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    assert "assignedTo(e.role) === 0" in src, "roaming is not keyed on assigned work"
    assert 'e.displayState === "idle"' not in src, "still keyed on the old session test"


def test_the_office_offers_a_way_to_sign_in() -> None:
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "fx-auth" in html, "no sign-in control on the office"
    assert "/api/login" in html


def test_the_office_never_stores_the_secret() -> None:
    """The cookie is HttpOnly; nothing here may keep a copy."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    auth = src[src.index("AUTH_JS ="):]
    for sink in ("localStorage", "sessionStorage", "document.cookie"):
        assert sink not in auth, f"the sign-in pill touches {sink}"


# --- clicking a figure -----------------------------------------------------
def test_every_staffed_desk_is_clickable() -> None:
    """The app only makes a desk clickable when a session runs on it.

    With nothing running nothing was clickable, so a figure with four tasks
    queued answered no questions at all.
    """
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "fx-desk" in html, "no hit areas over the desks"
    assert "fx-panel" in html, "nothing opens when one is clicked"


def test_the_panel_knows_every_desk_on_the_floor(snapshot: dict[str, Any]) -> None:
    """A role with no anchor silently has no hit area."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r"var DESKS = \{(.*?)\};", src, re.DOTALL)
    assert block
    anchored = set(re.findall(r'"([a-z-]+)":', block.group(1)))
    for role in snapshot["roles"]:
        assert role["role"] in anchored, f"{role['role']} has no desk anchor"


def test_the_panel_reads_the_same_snapshot_as_the_scene() -> None:
    """Two sources would let the panel and the office disagree."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'PANEL_JS = """(.*?)"""', src, re.DOTALL)
    assert block, "PANEL_JS not found"
    panel = block.group(1)
    assert "window.__factoryState" in panel
    assert "fetch(" not in panel, "the panel fetches its own copy of the truth"


# --- acting from the app's own board --------------------------------------
def test_the_drawer_can_act_when_signed_in() -> None:
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "fx-act" in html, "no action block in the drawer"
    assert "/api/answer" in html and "/api/start" in html


def test_the_drawer_asks_the_server_whether_you_are_signed_in() -> None:
    """Never a flag the page sets itself — that is a lock you can pick by hand."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'ACTIONS_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "/api/session" in block
    assert "authed = true" not in block


def test_the_actions_decide_nothing() -> None:
    """The app's rule: thresholds and statuses are computed on the server."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'ACTIONS_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "pressure" not in block, "the drawer computes pressure"
    assert "localStorage" not in block, "the drawer stores state of its own"
    # Assignment, not comparison: `t.status === "stopped"` is a read and fine.
    for name in ("status", "displayState", "andon"):
        assert not re.search(rf"\b{name}\s*=[^=]", block), f"the drawer sets {name}"


def test_a_task_id_is_sent_zero_padded() -> None:
    """The board writes review/0003.md; an unpadded 3 makes review/3.md."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'ACTIONS_JS = """(.*?)"""', src, re.DOTALL).group(1)
    # Every call that names a task must pad: start, answer, comment, and the
    # thread read. review/0003.md and review/3.md would both be created and
    # nothing would ever reconcile them.
    assert block.count('padStart(4, "0")') >= 3, "a call that names a task does not pad"


# --- faces and the one legal move -----------------------------------------
def test_every_desk_state_has_a_face(snapshot: dict[str, Any]) -> None:
    """OFFICE-STATES.md fixed these before anything was built."""
    from factory.floor import FACE, MOOD_COLOUR
    states = {"ready", "working", "stressed", "waiting", "broken"}
    assert set(FACE) == states
    assert set(MOOD_COLOUR) == states
    for role in snapshot["roles"]:
        assert role["face"], role["role"]
        assert role["mood"] in {"green", "neutral", "orange", "blue", "red"}


def test_waiting_is_not_broken() -> None:
    """A worker that stopped to ask a question is behaving correctly.

    Rendering that as anger teaches you to dread the one thing this system was
    built to produce.
    """
    from factory.floor import FACE, MOOD_COLOUR
    assert FACE["waiting"] != FACE["broken"]
    assert MOOD_COLOUR["waiting"] == "blue"
    assert MOOD_COLOUR["broken"] == "red"


def test_the_face_is_dom_never_painted() -> None:
    """A glyph in the canvas blurs under image-rendering: pixelated."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    panel = re.search(r'PANEL_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "fx-face" in panel
    assert "fillText" not in panel


def test_every_status_says_what_may_happen_next(snapshot: dict[str, Any]) -> None:
    """A status with no entry silently offers nothing and explains nothing."""
    from factory.floor import ISSUE_STATUS, NEXT_ACTION
    # Keyed on the FACTORY's statuses now, not the app's. The app has no word
    # for `defect` and renders one as `working`, which made a task on its
    # second argument with QA indistinguishable from one nobody had reviewed.
    for status in set(ISSUE_STATUS):
        assert status in NEXT_ACTION, f"no next action defined for {status!r}"
    for card in snapshot["cards"]:
        if card["type"] == "story":
            continue
        assert card["nextWhy"], card["key"]


def test_a_task_the_worker_has_not_started_cannot_be_sent_to_qa(
    snapshot: dict[str, Any],
) -> None:
    """The hand-offs belong to run.sh. Offering one it will not honour is a lie."""
    from factory.floor import NEXT_ACTION
    assert NEXT_ACTION["draft"][0] == "start"
    assert NEXT_ACTION["working"][0] is None
    assert NEXT_ACTION["review"][0] is None
    allowed = {a for a, _, _ in NEXT_ACTION.values() if a}
    assert allowed == {"start", "answer"}, f"unexpected actions: {allowed}"


def test_the_start_button_does_not_run_code() -> None:
    """The API runs as product; only root-exp may run a worker as delivery.

    A button that spawned the process would need the web server to hold the
    power to run code as another user — the one thing the boundary denies.
    """
    from factory.api import request_start
    src = Path(request_start.__code__.co_filename).read_text(encoding="utf-8")
    body = src[src.index("def request_start"):src.index("def write_answer")]
    for spawn in ("subprocess", "Popen", "os.system", "os.exec"):
        assert spawn not in body, f"request_start reaches for {spawn}"


# --- the activity thread ---------------------------------------------------
def _thread_fixture(tmp_path: Path) -> Path:
    from factory import projects

    home = Path(projects.create("ThreadFixture", self_repo=REPO, root=tmp_path)["path"])
    (home / "review").mkdir(exist_ok=True)
    (home / "review" / "0007.md").write_text(
        "[ASSIGN] work cycle=0 :: start requested\n"
        "The token length is not stated anywhere.\n"
        "[CLARIFY:P1:REQ-001] how long should the token be?\n"
        "Replay path is not covered.\n"
        "[DEFECT:P1] token replay is accepted\n",
        encoding="utf-8",
    )
    return home


def test_the_thread_reads_back_in_order(tmp_path: Path) -> None:
    from factory.api import thread

    home = _thread_fixture(tmp_path)
    kinds = [e["kind"] for e in thread(home, "0007")]
    assert kinds == ["ASSIGN", "CLARIFY", "DEFECT"]


def test_prose_attaches_to_the_signal_it_argues_for(tmp_path: Path) -> None:
    """QA writes its findings and THEN its verdict.

    Attaching the text to the line above would file the reasoning under the
    previous hand-off, which is the wrong entry and a confusing read.
    """
    from factory.api import thread

    entries = thread(_thread_fixture(tmp_path), "0007")
    clarify = next(e for e in entries if e["kind"] == "CLARIFY")
    defect = next(e for e in entries if e["kind"] == "DEFECT")
    assert "token length is not stated" in clarify["detail"]
    assert "Replay path is not covered" in defect["detail"]


def test_a_note_cannot_move_a_task(tmp_path: Path) -> None:
    """A comment is a comment. Only DEFECT, READY, SCOPE and ASSIGN move work."""
    from factory.api import add_comment, state

    home = _thread_fixture(tmp_path)
    before = state(home)
    add_comment(home, "0007", "you", "looks right to me")
    after = state(home)
    assert [t["status"] for s in before["stories"] for t in s["tasks"]] == \
           [t["status"] for s in after["stories"] for t in s["tasks"]]


def test_an_empty_note_is_refused(tmp_path: Path) -> None:
    from factory.api import add_comment

    home = _thread_fixture(tmp_path)
    with pytest.raises(ValueError, match="says nothing"):
        add_comment(home, "0007", "you", "   ")


def test_a_missing_thread_is_empty_not_an_error(tmp_path: Path) -> None:
    from factory.api import thread

    assert thread(_thread_fixture(tmp_path), "0099") == []


def test_the_drawer_shows_the_thread() -> None:
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "fx-thread" in html and "/api/thread" in html
    assert "/api/comment" in html


# --- the hand-off chain ----------------------------------------------------
FULL_THREAD = (
    "[ASSIGN] work cycle=0 :: start requested\n"
    "Token length is not stated in REQ-001.\n"
    "[CLARIFY:P1:REQ-001] how long should the token be?\n"
    "[ASSIGN] human cycle=0 :: question raised\n"
    "[NOTE] you :: 32 bytes, base64url.\n"
    "[ASSIGN] work cycle=0 :: answered\n"
    "[ASSIGN] qa-exec cycle=0 :: work reports green\n"
    "Replay path is not covered.\n"
    "[DEFECT:P1] token replay is accepted\n"
    "[ASSIGN] work cycle=1 :: defect returned\n"
    "[ASSIGN] qa-exec cycle=1 :: work reports green\n"
    "[READY]\n"
)


def _hops_from(tmp_path: Path, text: str = FULL_THREAD) -> list[dict[str, Any]]:
    from factory import projects
    from factory.api import hops, thread

    home = Path(projects.create("HopFixture", self_repo=REPO, root=tmp_path)["path"])
    (home / "review").mkdir(exist_ok=True)
    (home / "review" / "0007.md").write_text(text, encoding="utf-8")
    return hops(thread(home, "0007"))


def test_the_chain_is_who_held_it_in_order(tmp_path: Path) -> None:
    chain = _hops_from(tmp_path)
    assert [h["who"] for h in chain] == [
        "work", "human", "work", "qa-exec", "work", "qa-exec",
    ]


def test_each_hop_ends_with_what_happened(tmp_path: Path) -> None:
    """The outcome is the whole point: the shape must be readable unread."""
    chain = _hops_from(tmp_path)
    assert [h["outcome"] for h in chain] == [
        "asked", "holding", "holding", "defect", "holding", "ready",
    ]


def test_a_verdict_belongs_to_whoever_was_holding_it(tmp_path: Path) -> None:
    chain = _hops_from(tmp_path)
    defect = next(h for h in chain if h["outcome"] == "defect")
    assert defect["who"] == "qa-exec", "the defect was filed under the wrong desk"
    assert any("replay" in e["text"] for e in defect["entries"])


def test_the_cycle_count_travels_with_the_hop(tmp_path: Path) -> None:
    """Two round trips read as cycle 0 then cycle 1, which is the escalation clock."""
    chain = _hops_from(tmp_path)
    assert [h["cycle"] for h in chain] == ["0", "0", "0", "0", "1", "1"]


def test_a_thread_with_no_assign_still_reads(tmp_path: Path) -> None:
    """A review written before anyone was assigned must not vanish."""
    chain = _hops_from(tmp_path, "Some prose.\n[READY]\n")
    assert len(chain) == 1
    assert chain[0]["who"] == ""
    assert chain[0]["outcome"] == "ready"


def test_every_hop_entry_also_appears_in_the_flat_thread(tmp_path: Path) -> None:
    """The chain is a view of the thread, never a second copy of it."""
    from factory import projects
    from factory.api import hops, thread

    home = Path(projects.create("HopFixture2", self_repo=REPO, root=tmp_path)["path"])
    (home / "review").mkdir(exist_ok=True)
    (home / "review" / "0007.md").write_text(FULL_THREAD, encoding="utf-8")
    flat = thread(home, "0007")
    grouped = [e for h in hops(flat) for e in h["entries"]]
    non_assign = [e for e in flat if e["kind"] != "ASSIGN"]
    assert grouped == non_assign


def test_the_drawer_draws_the_chain() -> None:
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "fx-flow" in html and "fx-hop" in html


# --- the project sidebar ---------------------------------------------------
def test_the_board_lists_projects_down_the_side() -> None:
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "fx-side" in html, "no project sidebar"
    assert "+ New project" in html, "no way to create one from the board"


def test_switching_project_is_only_the_url() -> None:
    """One source of "which project am I looking at".

    The bootstrap poller already appends window.location.search to /api/state,
    so the URL is the whole mechanism. A second store of the selection is a
    second thing to keep in step with the data on screen.
    """
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'SIDEBAR_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "searchParams.set" in block
    for sink in ("localStorage", "sessionStorage"):
        assert sink not in block, f"the sidebar remembers the project in {sink}"


def test_the_sidebar_is_reachable_from_every_view() -> None:
    """The office is the page you land on.

    Hiding the switcher there meant arriving at whichever project is the
    default — the factory, usually empty — with three idle desks and no way
    to reach the project doing the work except by editing the URL.
    """
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'SIDEBAR_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "function office() { return false; }" in block, (
        "the sidebar hides itself on some view"
    )


def test_each_project_serves_its_own_board(tmp_path: Path, monkeypatch) -> None:
    """Two projects, two boards, no leakage between them."""
    from factory import intake, projects

    monkeypatch.setenv(projects.ENV_ROOT, str(tmp_path / "root"))
    a = Path(projects.create("Alpha", self_repo=REPO, root=tmp_path / "root")["path"])
    b = Path(projects.create("Bravo", self_repo=REPO, root=tmp_path / "root")["path"])
    intake.create_story(a, "Login")
    intake.add_requirements(a, "login", ["WHEN x THE SYSTEM SHALL y"])
    intake.create_task(a, "login", "Only in Alpha", claims=["REQ-001"])

    sa = floor_state(a, state(a))
    sb = floor_state(b, state(b))
    assert [c["title"] for c in sa["cards"] if c["type"] != "story"] == ["Only in Alpha"]
    assert [c for c in sb["cards"] if c["type"] != "story"] == []
    assert sa["requirements"] and not sb["requirements"]


# --- which project the app actually shows -----------------------------------
def test_the_viewed_project_leads_the_list(tmp_path: Path) -> None:
    """The app never reads state.project.

    It selects `projects[0].id` and then filters cards by `projectId`. A list
    led by the factory therefore showed the factory's header and none of the
    chosen project's tasks, whatever ?project= said — which is exactly what a
    click on a project in the sidebar did.
    """
    from factory import intake, projects

    home = Path(projects.create("Viewed", self_repo=REPO, root=tmp_path)["path"])
    intake.create_story(home, "Login")
    intake.add_requirements(home, "login", ["WHEN a THE SYSTEM SHALL b"])
    intake.create_task(home, "login", "A task", claims=["REQ-001"])

    me = projects.describe(home)
    other = {"id": "elsewhere", "key": "ELS", "name": "Elsewhere"}
    snap = floor_state(home, state(home), me, [other, me])

    assert snap["projects"][0]["id"] == me["id"], "the app would show the wrong project"
    assert {c["projectId"] for c in snap["cards"]} == {me["id"]}, (
        "cards carry an id the app will filter out"
    )


def test_every_card_belongs_to_the_leading_project(snapshot: dict[str, Any]) -> None:
    """The invariant behind it: filtering on projects[0] must lose nothing."""
    lead = snapshot["projects"][0]["id"]
    for card in snapshot["cards"]:
        assert card["projectId"] == lead, f"{card['key']} would vanish from the board"


def test_the_tab_survives_a_project_switch() -> None:
    """Switching reloads the page. Booting back to the office cost a click
    every single time."""
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert 'defaultView:(new URLSearchParams(location.search).get("view")||"office")' in html
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'SIDEBAR_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert 'searchParams.set("view"' in block, "the switch drops the tab"


# --- the sidebar's page lifecycle ------------------------------------------
def test_the_sidebar_survives_the_page_lifecycle() -> None:
    """Driven through the sequence that actually broke it.

    The script is injected in <head>, so the MutationObserver fires while the
    head is still parsing and `document.body` is null. The first version
    assigned the node and then appended it; the append threw, the variable
    stayed truthy, and `if (bar) return` wedged the sidebar shut for the rest
    of the page's life. It only ever showed when the first paint was the
    office — which returned early — so ?view=board is what exposed it.

    A DOM stub is enough: every step here is `document.body` being absent,
    present, or replaced, and none of it needs layout.
    """
    import shutil
    import subprocess

    node = shutil.which("node")
    if node is None:
        pytest.skip("node is not installed")

    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    start = html.index("function office() { return")
    js = html[html.rindex("(function () {", 0, start):html.index("</script>", start)]

    with tempfile.TemporaryDirectory() as tmp:
        side = Path(tmp) / "side.js"
        side.write_text(js, encoding="utf-8")
        harness = (REPO / "demo" / "sidebar-harness.js").read_text(encoding="utf-8")
        run = Path(tmp) / "run.js"
        run.write_text(harness.replace("/tmp/side.js", str(side)), encoding="utf-8")
        proc = subprocess.run(
            [node, str(run)], capture_output=True, text=True, timeout=60, check=False
        )
    assert proc.returncode == 0, proc.stdout + proc.stderr


# --- writes land in the project you are looking at --------------------------
def _serve(repo: Path, projects_root: Path, monkeypatch) -> Any:
    """A handler wired to a repo, with the HTTP plumbing stubbed out."""
    from factory import api, projects

    monkeypatch.setenv(projects.ENV_ROOT, str(projects_root))

    class Stub(api._Handler):
        def __init__(self) -> None:
            # No socket and no parent init: this exercises routing, not HTTP.
            self.replies: list[tuple[int, dict[str, Any]]] = []

        def _json(self, code, obj, extra=None):  # type: ignore[override]
            self.replies.append((code, obj))

        def _body(self):                      # type: ignore[override]
            return self.payload

    Stub.repo = repo
    return Stub()


def test_every_write_lands_in_the_selected_project(tmp_path: Path, monkeypatch) -> None:
    """Four routes passed self.repo — the factory — whatever ?project= said.

    Answering a question or assigning a task while looking at another project
    wrote into this one. Nothing on screen would have shown it: the write
    simply landed somewhere else.
    """
    from factory import intake, projects

    root = tmp_path / "root"
    factory = Path(projects.create("Factoryish", self_repo=REPO, root=tmp_path)["path"])
    other = Path(projects.create("Other", self_repo=REPO, root=root)["path"])
    intake.create_story(other, "Login")
    intake.add_requirements(other, "login", ["WHEN a THE SYSTEM SHALL b"])
    intake.create_task(other, "login", "A task", claims=["REQ-001"])

    h = _serve(factory, root, monkeypatch)
    monkeypatch.setattr("factory.api.authed", lambda _c: True)

    cases = [
        ("/api/brief", {"text": "a brief"}, other / "docs" / "project-brief.md"),
        ("/api/comment", {"card": "0001", "text": "a note"}, other / "review" / "0001.md"),
        ("/api/answer", {"card": "0001", "text": "an answer"},
         other / "answers" / "CARD-0001.md"),
        ("/api/start", {"card": "0001"}, other / "review" / "0001.md"),
    ]
    for route, payload, expected in cases:
        h.path = f"{route}?project={other.name}"
        h.payload = payload
        h.headers = {"Cookie": ""}
        h.client_address = ("127.0.0.1", 0)
        h.replies = []
        h.do_POST()
        code, reply = h.replies[-1]
        assert code == 200, f"{route}: {reply}"
        assert expected.is_file(), f"{route} did not write {expected}"
        rel = Path(reply["wrote"])
        assert not rel.is_absolute(), f"{route} reported {rel} against the wrong root"

    # And nothing leaked into the factory.
    assert not (factory / "docs" / "project-brief.md").is_file()
    assert not list((factory / "review").glob("*.md"))
    assert not list((factory / "answers").glob("*.md"))


def test_the_new_story_link_carries_the_project() -> None:
    """Without it, /new writes to whichever project is the default.

    A story typed while looking at one project then lands in another and
    reads as though it vanished — which is what happened to the first real
    spec written through this UI.
    """
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'AUTH_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "href=\"/new' + location.search" in block, "the link drops the project"


def test_the_authoring_page_says_where_it_writes() -> None:
    page = (REPO / "ui" / "new.html").read_text(encoding="utf-8")
    assert "writing into" in page, "the page does not name its target project"


# --- pressing Start twice -------------------------------------------------
def test_a_queued_task_stops_offering_start(tmp_path: Path) -> None:
    """Status derived from "is there a branch?" alone read `draft` after the
    press, so the board offered Start again and the button looked broken."""
    from factory import intake, projects
    from factory.api import request_start

    home = Path(projects.create("Queued", self_repo=REPO, root=tmp_path)["path"])
    intake.create_story(home, "Login")
    intake.add_requirements(home, "login", ["WHEN a THE SYSTEM SHALL b"])
    intake.create_task(home, "login", "A task", claims=["REQ-001"])

    before = floor_state(home, state(home))
    card = next(c for c in before["cards"] if c["type"] != "story")
    assert card["status"] == "draft" and card["nextAction"] == "start"

    request_start(home, "0001")
    after = floor_state(home, state(home))
    card = next(c for c in after["cards"] if c["type"] != "story")
    assert card["status"] == "submitted", "queued still reads as draft"
    assert card["nextAction"] is None, "Start is offered on a task already queued"
    assert "Queued" in card["nextWhy"]


def test_every_write_from_the_drawer_carries_the_project() -> None:
    """One call site that forgets is invisible: the write succeeds, lands in
    the default project, and the board you are looking at never changes."""
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'ACTIONS_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "var q = location.search;" in block, "post() drops the project"
    assert 'url += q' in block


def test_a_returned_task_says_which_cycle_it_is_on(tmp_path: Path) -> None:
    """Three cycles is when it escalates to a human, and the app cannot show it.

    `defect` maps to `working` in the app's vocabulary, so the count of
    arguments so far appears nowhere else on the screen.
    """
    from factory.floor import _next_step

    step = _next_step("defect", 2, 3)
    assert step["nextAction"] is None
    assert "cycle 2 of 3" in step["nextWhy"]
    assert "comes to you" in step["nextWhy"]

    first = _next_step("working", 0, 3)
    assert "cycle" not in first["nextWhy"], "a first pass must not claim an argument"


# --- one office, many boards ----------------------------------------------
def test_the_office_is_the_same_from_every_board(tmp_path: Path, monkeypatch) -> None:
    """A desk belongs to a person, not to a board.

    If the tech worker has one task here and four next door, they are carrying
    five — and the office must say so on every page, because what you look at
    the office to learn is how the people are doing, and that does not change
    when you switch which board you are reading.
    """
    from factory import intake, projects
    from factory.api import crew_everywhere

    root = tmp_path / "root"
    a = Path(projects.create("Alpha", self_repo=REPO, root=root)["path"])
    b = Path(projects.create("Bravo", self_repo=REPO, root=root)["path"])
    for repo, n in ((a, 2), (b, 3)):
        intake.create_story(repo, "Login")
        intake.add_requirements(repo, "login", ["WHEN a THE SYSTEM SHALL b"])
        for i in range(n):
            intake.create_task(repo, "login", f"Task {i}", claims=["REQ-001"])

    found = projects.discover(None, root)
    desks = crew_everywhere(found)
    work = next(d for d in desks if d["id"] == "work")
    assert work["count"] == 5, "the office counted one board instead of the person"
    assert work["metrics"]["queue"] == 5


def test_a_worst_case_travels_across_projects(tmp_path: Path, monkeypatch) -> None:
    """Precedence, not average — one level up.

    A desk with one task arguing for the third time is a desk in trouble,
    however calm its other four are. queue adds up; cycles and rounds take the
    worst.
    """
    from factory.api import _state_from

    calm = {"queue": 1, "cycles": 0, "rounds": 0, "questions": 0, "errors": 0}
    assert _state_from(calm)[0] == "working"
    arguing = {**calm, "cycles": 2}
    assert _state_from(arguing)[0] == "stressed"
    asked = {**calm, "questions": 1}
    assert _state_from(asked)[0] == "waiting"
    broken = {**calm, "questions": 1, "errors": 1}
    assert _state_from(broken)[0] == "broken", "errors must outrank a question"


def test_one_unreadable_project_does_not_empty_the_office(tmp_path: Path) -> None:
    from factory.api import crew_everywhere

    ghost = [{"id": "gone", "key": "GON", "name": "Gone", "path": str(tmp_path / "nope")}]
    assert crew_everywhere(ghost) == [] or all(
        d["count"] == 0 for d in crew_everywhere(ghost)
    )


def test_a_task_waiting_on_you_sits_on_your_desk(tmp_path: Path) -> None:
    """Merged into its story, it is yours — not the worker's.

    A merge into `story/…` leaves no observable trace on the checked-out
    branch: every file on main is unchanged and the feature branch still
    exists. So the task kept reading `working` on the worker's desk while the
    worker had nothing left to do with it.
    """
    from factory import intake, projects
    from factory.board import MERGED_PREFIX

    home = Path(projects.create("Landed", self_repo=REPO, root=tmp_path)["path"])
    intake.create_story(home, "Login")
    intake.add_requirements(home, "login", ["WHEN a THE SYSTEM SHALL b"])
    intake.create_task(home, "login", "A task", claims=["REQ-001"])

    (home / "review").mkdir(exist_ok=True)
    (home / "review" / "0001.md").write_text(
        "[ASSIGN] work cycle=0 :: start requested from the board\n"
        "[ASSIGN] human :: merged by the tech lead; awaiting the human merge to main\n"
        f"{MERGED_PREFIX} story/login\n",
        encoding="utf-8",
    )
    snap = floor_state(home, state(home))
    card = next(c for c in snap["cards"] if c["type"] != "story")
    assert card["status"] == "review"
    assert card["assignee"]["kind"] == "human", "still on the worker's desk"
    assert "Waiting on you" in card["nextWhy"]
    assert card["id"] in {a["card"] for a in snap["attention"]}


def test_landed_outranks_an_open_argument(tmp_path: Path) -> None:
    """The merge is later than any verdict — the argument is over."""
    from factory.board import _derive_status

    assert _derive_status(
        log_status="", review_cycles=2, verdict="[DEFECT:P1] x",
        on_a_branch=True, max_cycles=3, landed=True,
    ) == "landed"


def test_a_story_keeps_its_id_between_processes() -> None:
    """The app keys every card on a number and every subtask on its parent's.

    It used `hash()`, which Python randomises per process — so every restart
    of the server renamed every story and repointed every child. RAG-922
    became RAG-644 between two restarts of the same server.
    """
    import subprocess
    import sys

    code = (
        "import sys; sys.path.insert(0, 'src');"
        "from factory.floor import _story_id; print(_story_id('document-store'))"
    )
    seen = {
        subprocess.run([sys.executable, "-c", code], cwd=REPO,
                       capture_output=True, text=True, check=True).stdout.strip()
        for _ in range(3)
    }
    assert len(seen) == 1, f"a story's id moved between processes: {seen}"


def test_a_story_id_cannot_collide_with_a_task_number() -> None:
    """Task numbers are four digits; story ids must stay out of that range."""
    from factory.floor import _story_id

    for slug in ("a", "document-store", "z" * 60, "chunker", "login"):
        assert 100 <= _story_id(slug) <= 999


def test_the_drawer_offers_a_way_up_to_the_story() -> None:
    """A subtask is a piece of something; the drawer showed no way back."""
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "fx-up" in html, "no breadcrumb from a subtask to its story"


def test_the_activity_chain_is_readable_without_a_session() -> None:
    """UI phase 1: everyone can see everything; only writing needs a session.

    The signed-out branch returned before rendering the thread, so the one
    thing most worth looking at — who held the task and what they found — was
    the one thing hidden from anyone not logged in.
    """
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'ACTIONS_JS = """(.*?)"""', src, re.DOTALL).group(1)
    signed_out = block[block.index("if (!authed) {"):]
    signed_out = signed_out[:signed_out.index("\n    }")]
    assert "thread(drawer, t)" in signed_out, "the chain is hidden when signed out"


def test_reading_endpoints_need_no_session() -> None:
    """The GET side of the API must not be behind the cookie."""
    src = (REPO / "src" / "factory" / "api.py").read_text(encoding="utf-8")
    # The handler's do_GET only — the slice must stop before authed()'s own
    # definition further down the file, which is not a check on anything.
    body = src[src.index("    def do_GET"):src.index("class _Server")]
    # /api/session reports the session; it does not gate on it.
    body = body.replace('{"authed": authed(self.headers.get("Cookie"))}', "")
    assert "authed(" not in body, "a read endpoint checks the session"


# --- one board ------------------------------------------------------------
def test_nothing_links_to_the_old_board() -> None:
    """Two boards is two places to look and two things to keep in step."""
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert 'href="/board' not in html, "something still sends you to the second board"


def test_the_old_board_redirects_rather_than_serving() -> None:
    src = (REPO / "src" / "factory" / "api.py").read_text(encoding="utf-8")
    start = src.index('elif path in ("/board", "/board/")')
    # +1 so the marker this slice STARTS with is not the one it stops at.
    board_route = src[start:src.index("elif path in", start + 1)]
    assert "302" in board_route and "/?view=board" in board_route
    assert "index.html" not in board_route, "the old board is still being served"


def test_retiring_the_board_did_not_delete_a_capability() -> None:
    """/board could append a requirement to an existing story and the app
    could not. Retiring it without moving that would have quietly removed it."""
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "/api/requirement" in html, "add-requirement was lost with the old board"
    src = (REPO / "scripts" / "install-office-app.py").read_text(encoding="utf-8")
    block = re.search(r'ACTIONS_JS = """(.*?)"""', src, re.DOTALL).group(1)
    assert "function addRequirement" in block
    assert "if (!authed) return;" in block, "add-requirement is offered without a session"


# --- who is it waiting on -------------------------------------------------
def test_a_task_waits_on_whoever_owns_its_next_move() -> None:
    """The stored assignee names the desk that does the work. That is the
    wrong answer whenever the next move is the human's."""
    from factory.floor import ASSIGNEE, _owner
    for status in ("draft", "blocked", "landed", "merged"):
        assert _owner(status, "work") == ASSIGNEE["human"], status
    for status, desk in (("working", "work"), ("review", "qa-exec"), ("defect", "work")):
        assert _owner(status, desk) == ASSIGNEE[desk], status


def test_a_queued_task_is_not_parked_on_the_human() -> None:
    """Queued waits on the dispatcher, which needs nothing from you. Putting
    it on your list makes the list stop being read."""
    from factory.floor import ASSIGNEE, _owner
    assert _owner("queued", "work") == ASSIGNEE["work"]
    assert _owner("queued", "work") != ASSIGNEE["human"]


def test_every_human_action_lands_the_task_on_the_human() -> None:
    """The two lists cannot drift: a button only a human has, on a card
    assigned to an agent, is a card nobody believes they own."""
    from factory.floor import ASSIGNEE, NEXT_ACTION, _owner
    acted = [s for s, (a, _, _) in NEXT_ACTION.items() if a]
    assert acted, "no human action left to check"
    for status in acted:
        assert _owner(status, "work") == ASSIGNEE["human"], status


# --- progress -------------------------------------------------------------
def test_progress_reports_only_the_current_pass(tmp_path: Path) -> None:
    """The round log is append-only, so a gate fixed two rounds ago is
    history. Reading the last FAIL anywhere showed a green card as failing."""
    from factory.floor import _progress
    log = tmp_path / ".ralph" / "0007.log"
    log.parent.mkdir(parents=True)
    log.write_text(
        "\u2500\u2500 1  build \u2500\u2500\n"
        "\u2500\u2500 5  acceptance tests \u2500\u2500\nFAIL: acceptance tests\n"
        "  round 1: peak context 1000 tokens (soft cap 350000)\n"
        "\u2500\u2500 1  build \u2500\u2500\n"
        "\u2500\u2500 8  path guard \u2500\u2500\n"
        "  round 2: peak context 2000 tokens (soft cap 350000)\n",
        encoding="utf-8",
    )
    got = _progress(tmp_path, "0007", 5)
    assert got is not None
    assert got["failing"] is None, "a failure from an earlier round is not state"
    assert got["lastFailure"] == "acceptance tests", "the history is still available"
    assert got["round"] == 2 and got["maxRounds"] == 5
    assert got["peakTokens"] == 2000


def test_progress_is_absent_when_there_is_no_log(tmp_path: Path) -> None:
    from factory.floor import _progress
    assert _progress(tmp_path, "0009") is None


def test_a_finished_task_reports_no_progress() -> None:
    """The log outlives the work. A merged task went on naming the gate it
    failed on three rounds before it went green."""
    from factory.floor import IN_FLIGHT
    for done in ("landed", "merged", "draft", "blocked"):
        assert done not in IN_FLIGHT, done
    for live in ("queued", "working", "defect", "review"):
        assert live in IN_FLIGHT, live


def test_the_round_cap_is_read_from_the_conf_not_carried(tmp_path: Path) -> None:
    """A second copy would draw 'round 3 of 5' while the loop worked to 8."""
    from factory.floor import _max_iter
    assert _max_iter(tmp_path) is None
    (tmp_path / "factory.conf").write_text("MAX_ITER=8  # a cap\n", encoding="utf-8")
    assert _max_iter(tmp_path) == 8


def test_a_task_appears_once_in_the_attention_list() -> None:
    """Two loops ask different questions — is it on a human's desk, and is a
    desk stalled — and a task that stopped with a question answers both. A
    list that repeats itself is one people stop counting."""
    from factory.floor import _attention
    cards = [{"id": 2, "key": "RAG-2", "type": "subtask", "status": "stopped",
              "title": "Chunker", "url": "#RAG-2",
              "assignee": {"kind": "human", "label": "You", "role": None}}]
    state = {"crew": [{"state": "broken", "tasks": [{"id": "0002", "title": "Chunker"}]}]}
    got = _attention(state, cards, {"key": "RAG"})
    assert len(got) == 1, got
    assert got[0]["severity"] == "P1", "the entry that says WHY must win"


def test_a_task_that_stopped_to_ask_is_not_reported_as_failed() -> None:
    """`failed` is the desk's word for a stalled session. A task that stopped
    on purpose to ask something did not fail."""
    from factory.floor import _attention
    cards = [{"id": 2, "key": "RAG-2", "type": "subtask", "status": "stopped",
              "title": "Chunker", "url": "#RAG-2", "assignee": {"kind": "human"}}]
    state = {"crew": [{"state": "broken", "tasks": [{"id": "0002", "title": "Chunker"}]}]}
    got = _attention(state, cards, {"key": "RAG"})
    assert got[0]["reason"] == "input-required", got[0]
    assert got[0]["tag"] == "CLARIFY"


def test_a_genuinely_failed_desk_is_still_reported_as_failed() -> None:
    from factory.floor import _attention
    cards = [{"id": 3, "key": "RAG-3", "type": "subtask", "status": "working",
              "title": "X", "url": "#RAG-3", "assignee": {"kind": "agent"}}]
    state = {"crew": [{"state": "broken", "tasks": [{"id": "0003", "title": "X"}]}]}
    got = _attention(state, cards, {"key": "RAG"})
    assert got[0]["reason"] == "failed", got[0]


# --- a human's answer must reach the worker -------------------------------
def test_the_loop_resolves_an_answer_against_the_project_not_the_cwd() -> None:
    """answers/ had been committed, so it travelled with the branch: a freshly
    stamped worktree restored a two-hour-old answer while the board wrote the
    real one to the project. The worker read the stale file and committed the
    exact reading the human had rejected — with every gate green, because no
    gate can check WHICH question was answered."""
    for name in ("ralph.sh", "run.sh"):
        body = (REPO / name).read_text(encoding="utf-8")
        # The candidate list itself, not the comment above it explaining why.
        loop = re.search(r"for [ca] in ([^\n]*answers/[^\n]*(?:\\\n[^\n]*)*); do", body)
        assert loop, f"{name}: no answer-candidate loop found"
        candidates = [c for c in loop.group(1).replace("\\\n", " ").split() if "answers/" in c]
        assert candidates, name
        assert "git rev-parse --git-common-dir" in body, name
        assert candidates[0].startswith(("\"$root/", "\"$_root/")), (
            f"{name} tries a cwd-relative answer first: {candidates[0]}"
        )


def test_the_stamper_links_both_conversations_into_the_worktree() -> None:
    """review/ and answers/ are conversations about the work, not part of it.
    One file each, reachable by both names."""
    body = (REPO / "setup" / "stamp-worktree.sh").read_text(encoding="utf-8")
    for d in ("review", "answers"):
        assert f'ln -s "$REPO/{d}" "$WT/{d}"' in body, d


def test_neither_conversation_is_tracked_by_a_new_project() -> None:
    """Tracked, they ride the branch and a stamp restores a stale one."""
    body = (REPO / "setup" / "scaffold.sh").read_text(encoding="utf-8")
    ignore = body[body.index(".gitignore"):]
    assert "review" in ignore[:400]


# --- what the worker is actually handed ------------------------------------
def test_the_stamp_carries_the_story_and_the_brief_onto_the_branch() -> None:
    """Intake writes them to the project WORKING TREE and cannot commit: the
    web server runs as product and .git belongs to delivery, so product cannot
    make a commit at all. A worktree materialises only committed content, so
    the first story added through the UI reached the worker as a task claiming
    two requirements with no requirement text and no brief."""
    body = (REPO / "setup" / "stamp-worktree.sh").read_text(encoding="utf-8")
    block = body[body.index("# The story and the brief, onto the branch."):]
    # to the NEXT statement, not to the first mention of it in a comment
    block = block[: block.index('printf \'%s\\n\' "$REQS"')]
    assert '"$REPO/requirements/$STORY.md"' in block, "the requirement is not carried"
    assert '"$REPO/tasks/$STORY"' in block, "the brief is not carried"
    assert "commit -q -m" in block, "carried but left uncommitted — a gate-8 violation"
    assert "user.name=product" in block, "committed as the wrong author"


def test_the_brief_is_resolved_before_the_story_branch_is_cut() -> None:
    """STORY comes from the brief's frontmatter, and the branch is named for
    it. Reading them the other way round names the branch after nothing."""
    body = (REPO / "setup" / "stamp-worktree.sh").read_text(encoding="utf-8")
    assert body.index("BRIEF=") < body.index("STORY=") < body.index('PARENT="story/$STORY"')


# --- a question has to reach a person --------------------------------------
def test_a_worker_question_is_journalled_not_only_notified() -> None:
    """notify was the ONLY channel here, and notify is Telegram — so with no
    token the worker's question existed nowhere but STATUS.md inside a
    worktree. The board had nothing to show and the attention list stayed
    empty while the loop waited on a human who was never told."""
    body = (REPO / "ralph.sh").read_text(encoding="utf-8")
    # The call site delegates; ask() does the work. Eleven exit sites each
    # doing it themselves is how half the job kept getting forgotten.
    call = body[body.index('q="$(grep -E "$SIGNAL_CLARIFY_RE"'):]
    call = call[: call.index("SIGNAL_ASSUME_RE")]
    assert "ask " in call, "the clarify path does not go through ask()"
    assert "clarify_body" in call, (
        "ask() is handed one grepped line; a [CLARIFY] is a wrapped bullet and "
        "the question is usually not on its first line"
    )

    fn = body[body.index("ask() {"):]
    fn = fn[: fn.index("\n}")]
    assert "_JOURNAL" in fn, "a worker [CLARIFY] still only reaches Telegram"
    assert "[ASSIGN] human" in fn, "nothing hands the task to a human"
    assert "exit 4" in fn, "a question exits like a failure"


def test_run_sh_treats_a_worker_question_as_a_handoff_not_a_failure() -> None:
    """And routes it to whoever can actually settle it.

    The slice used to end at the first `hand_to qa`, which assumed the only one
    was QA's verify hand-off further down. There are two now: a [CLARIFY] that
    names a qa-owned acceptance test goes to QA, because ralph.sh tells the
    worker to raise one precisely so QA can change a test the worker may not
    touch. Everything else still ends at a person.
    """
    from_ = (REPO / "run.sh").read_text(encoding="utf-8")
    block = from_[from_.index('./ralph.sh "$ID" $RESUME_ARG; _rc=$?'):]
    block = block[: block.index("hand_to qa \"$cycle\" \"verifying")]
    assert '[ "$_rc" -eq 4 ]' in block, "run.sh cannot tell a question from a crash"
    assert "hand_to techlead" in block, (
        "a worker question must reach the tech lead before it reaches a person — "
        "the chain is worker -> tech lead -> product -> human, and handing "
        "straight to the human put all 46 questions of one story on the owner's "
        "board while the tech lead was answering them anyway"
    )
    assert "tests/acceptance/" in block, (
        "a disputed acceptance test is sent to a person, who may not edit it either"
    )


def test_a_question_exit_code_means_the_same_thing_in_both_loops() -> None:
    """qa.sh returns 4 for [SCOPE] and ralph.sh returns 4 for [CLARIFY]. If
    they ever disagree, run.sh routes one of them as a crash."""
    for name in ("ralph.sh", "qa.sh"):
        body = (REPO / name).read_text(encoding="utf-8")
        assert "exit 4" in body, f"{name} has no question exit"


# --- an agent can only write where it is standing --------------------------
def test_qa_is_told_to_write_inside_its_own_worktree() -> None:
    """The journal lives in the project and review/ is a symlink out of the
    worktree. Claude Code refuses a write outside its working directory
    whatever the allowlist says — so QA verified a card, wrote both acceptance
    files, reached [READY], and could not record it. Write, Edit and two Bash
    routes were all denied, the harness found no verdict, and a clean pass came
    out as 'QA stopped without a verdict'."""
    body = (REPO / "qa.sh").read_text(encoding="utf-8")
    prompt = body[body.index("Write your review to"):]
    prompt = prompt[: prompt.index("[READY] line")]
    assert "$DRAFT" in prompt, "QA is still pointed at a path outside its worktree"
    assert "$REVIEW" not in prompt, "the prompt still names the journal as the write target"


def test_the_draft_is_folded_into_the_journal_before_the_verdict_is_read() -> None:
    """Otherwise the agent writes somewhere real and the harness still reads an
    empty journal."""
    body = (REPO / "qa.sh").read_text(encoding="utf-8")
    fold = body.index('cat "$DRAFT"')
    read = body.index("""verdict="$(grep -E '^\\[(DEFECT|SCOPE|READY)'""")
    assert fold < read, "the verdict is read before the draft is folded in"


def test_qa_may_write_the_draft_it_is_asked_for() -> None:
    """The allowlist covered review/ and tests/acceptance/ and not the place
    the draft actually goes."""
    body = (REPO / "qa.sh").read_text(encoding="utf-8")
    block = body[body.index('cat > "$QA_SETTINGS"'):]
    # to the heredoc TERMINATOR, not to the JSON in its opener
    block = block[: block.index("\nJSON\n")]
    assert '"Write(.ralph/**)"' in block, "QA cannot write its own draft"


def test_qa_is_handed_the_thread_it_can_no_longer_read() -> None:
    """Reading the journal is the same cross-boundary problem as writing it."""
    body = (REPO / "qa.sh").read_text(encoding="utf-8")
    assert "The thread so far, which you cannot read from disk" in body


# --- a round that dies has to say so ---------------------------------------
def test_the_env_prefix_is_not_severed_by_a_comment() -> None:
    """A backslash continuation followed by a comment line turns an env prefix
    into two plain assignments in a subshell: never exported, and `claude` ran
    27 lines later with neither set. I did that when I added the answers block.
    It made ralph.sh's whole hard-cap branch dead code, because the PreCompact
    hook dies without FACTORY_CARD_ID before it can WIP-commit."""
    body = (REPO / "ralph.sh").read_text(encoding="utf-8")
    i = body.index('out=$(FACTORY_CARD_ID=')
    after = body[i:].split("\n")
    assert after[0].rstrip().endswith("\\"), "the prefix line no longer continues"
    nxt = after[1].strip()
    assert nxt and not nxt.startswith("#"), (
        f"a comment follows the continuation, severing the env prefix: {nxt[:60]}"
    )
    assert "claude" in nxt or "timeout" in nxt, f"unexpected continuation: {nxt[:60]}"


def test_every_failure_exit_reaches_the_journal() -> None:
    """notify is Telegram and Telegram is unconfigured by design, so a round
    that died left the board reading 'implementing (cycle 1)' for ever with
    nothing durable saying otherwise. The [CLARIFY] path was fixed for exactly
    this; the failure paths were not, and it cost a forensic to find out why a
    run stopped."""
    lines = (REPO / "ralph.sh").read_text(encoding="utf-8").split("\n")
    bad = []
    for n, line in enumerate(lines):
        if not re.search(r"notify (failed|stalled|timeout|too-big) ", line):
            continue
        if line.strip().startswith("#") or "notify()" in line or "./lib/notify.sh" in line:
            continue
        window = "\n".join(lines[max(0, n - 6):n + 1])
        if "_journal_stop" not in window:
            bad.append((n + 1, line.strip()[:60]))
    assert not bad, f"failure exits that leave no journal entry: {bad}"


def test_a_stop_hands_the_task_back_to_a_human() -> None:
    """Otherwise the board shows an agent working on something nobody is."""
    body = (REPO / "ralph.sh").read_text(encoding="utf-8")
    fn = body[body.index("_journal_stop() {"):]
    fn = fn[: fn.index("\n}")]
    assert "[STOP]" in fn
    assert "[ASSIGN] human" in fn, "a dead round still reads as assigned to an agent"


def test_the_result_is_logged_before_the_loop_dies_on_it() -> None:
    """$out is the only artefact that says how a session ended, and it was
    captured into a variable and discarded."""
    body = (REPO / "ralph.sh").read_text(encoding="utf-8")
    block = body[body.index('if [ "$rc" -ne 0 ]; then'):]
    block = block[: block.index("\n  fi")]
    assert '"$out"' in block, "the claude result is still thrown away on failure"
    assert '"$rc"' in block, "the exit status is still not recorded"
    assert "stop failed" in block, "it no longer goes through the single exit"


def test_no_stop_is_journalled_unconditionally() -> None:
    """Placed above a one-liner `if`, _journal_stop runs every round. RAG-4
    succeeded with '[STOP] no response within 14400s' and 'nobody is working on
    this' in the middle of its journal, two lines before QA passed it. A false
    stop is worse than none: it is the record saying the opposite of what
    happened."""
    lines = (REPO / "ralph.sh").read_text(encoding="utf-8").split("\n")
    bad = []
    for n, line in enumerate(lines):
        if "_journal_stop " not in line or line.strip().startswith("#"):
            continue
        nxt = lines[n + 1] if n + 1 < len(lines) else ""
        # A guard that opens AND closes on the next line never guarded this call.
        if re.match(r"\s*if .*;\s*then .*;\s*(exit|fi)", nxt):
            bad.append((n + 1, nxt.strip()[:60]))
    assert not bad, f"_journal_stop runs before its guard, so it always fires: {bad}"


def test_no_grep_c_is_paired_with_echo_zero() -> None:
    """`grep -c` prints 0 AND returns 1 on no match, so `|| echo 0` yields
    "0\\n0". ralph.sh's own comment warns about this and ralph.sh then did it
    twice: one wrote a two-line journal entry reading "cycle=0" / "0 ::
    implementing", the other fed two words to an integer test. I reproduced it
    in two new tests the same afternoon, which is the argument for a test
    rather than a comment."""
    for name in ("ralph.sh", "qa.sh", "run.sh", "checks.sh", "merge-task.sh",
                 "merge-story.sh", "scripts/dispatch.sh", "scripts/status-lint.sh"):
        path = REPO / name
        if not path.is_file():
            continue
        for n, line in enumerate(path.read_text(encoding="utf-8").split("\n"), 1):
            if line.lstrip().startswith("#"):
                continue
            assert not re.search(r"grep -c.*\|\|\s*echo 0", line), f"{name}:{n}: {line.strip()[:70]}"


def test_the_worker_and_qa_are_separated_by_settings_not_by_user() -> None:
    """They are the SAME Unix user and differ only in the --settings each is
    handed. A deny in delivery's user-level settings cannot tell them apart: I
    put tests/acceptance/ there to stop the worker and stopped QA, which is the
    one agent whose job is writing those files. It wrote both test files for
    card 0005, could not save them, and asked whether a human should place them
    by hand."""
    ralph = (REPO / "ralph.sh").read_text(encoding="utf-8")
    qa = (REPO / "qa.sh").read_text(encoding="utf-8")
    assert "--settings" in ralph, "the worker has no settings of its own"
    assert "--settings" in qa, "QA has no settings of its own"

    work = ralph[ralph.index('cat > "$WORK_SETTINGS"'):]
    work = work[: work.index("\nJSON\n")]
    assert "Write(tests/acceptance/**)" in work, "the worker is not denied QA's tests"

    qablock = qa[qa.index('cat > "$QA_SETTINGS"'):]
    qablock = qablock[: qablock.index("\nJSON\n")]
    assert '"Write(tests/acceptance/**)"' in qablock, "QA cannot write its own tests"
    allow = qablock[qablock.index('"allow"'):qablock.index('"deny"')]
    assert "tests/acceptance" in allow, "QA's access to its own tests is not an allow"


def test_the_shared_user_does_not_deny_what_only_one_role_may_do() -> None:
    """A user-level deny applies to both roles. It may only carry boundaries
    that are true for BOTH."""
    gen = (REPO / "setup" / "20-claude-config.sh").read_text(encoding="utf-8")
    block = gen[gen.index("deny_rules()"):]
    block = block[: block.index("lines_to_json")] if "lines_to_json" in block else block
    assert "QA_OWNED" not in block.split("printf '%s\\n' \\")[0], (
        "QA-owned paths are being denied to a user QA runs as"
    )


def test_no_counted_value_can_come_out_empty() -> None:
    """`grep -c | head -1` on a file that does not exist prints NOTHING, so a
    hand-off came out as "cycle= ::" — the same hole as `|| echo 0` giving
    "0\\n0", from the other side. A counted value needs a default, not just a
    guard against the wrong guard."""
    body = (REPO / "ralph.sh").read_text(encoding="utf-8")
    for line in body.split("\n"):
        if "printf '[ASSIGN]" not in line and "cycle=%s" not in line:
            continue
        if "grep -c" in line:
            assert ":-0}" in line or "_defects" in line, f"uncounted default: {line.strip()[:70]}"


# --- the status vocabulary, and everything that reads it ------------------
#: The outcome ids the installed app styles and counts. `scripts/` is the
#: machine and not ours to extend, so a sixth id renders grey and is counted by
#: nothing — the whole reason the tech lead's five verdicts reuse these.
HOP_OUTCOMES = {"defect", "ready", "asked", "scope", "holding"}


def _derived_statuses() -> set[str]:
    """Every status board._derive_status can return, read from its own source.

    Read rather than listed, because a list here would be one more place to
    forget. `approved` was added to the derivation and to two of its consumers,
    and the ones it missed drew a fully reviewed task as "not started, nobody
    has it" — the tech lead's whole output, invisible.
    """
    import inspect

    from factory import board
    return set(re.findall(r'return "(\w+)"', inspect.getsource(board._derive_status)))


def test_every_derivable_status_is_known_to_every_consumer() -> None:
    """One vocabulary, five tables, no single definition — so adding the sixth
    word reached two of them. This is the check that was missing."""
    statuses = _derived_statuses()
    assert "approved" in statuses, "read the wrong function"
    from factory.floor import IN_FLIGHT, NEXT_ACTION

    for name, table in (("DISPLAY", DISPLAY), ("ISSUE_STATUS", ISSUE_STATUS),
                        ("NEXT_ACTION", NEXT_ACTION)):
        assert statuses <= set(table), f"{name} is missing {sorted(statuses - set(table))}"
    # IN_FLIGHT is a subset by design — a status may legitimately not be a
    # status where the loop is running. It may not contain a word nothing
    # derives, which would be a silent typo.
    assert IN_FLIGHT <= statuses, f"IN_FLIGHT holds {sorted(IN_FLIGHT - statuses)}"

    # The board's own list, which both sorts the cards and filters the tally
    # chips. A status missing from it is counted by the server and shown by
    # neither — and indexOf() returns -1, which sorts it above `blocked`.
    html = (REPO / "ui" / "index.html").read_text(encoding="utf-8")
    order = set(re.findall(
        r'"([a-z]+)"', re.search(r"const ORDER = \[(.*?)\]", html, re.DOTALL).group(1)))
    body = re.search(r"const LABEL = \{(.*?)\n\};", html, re.DOTALL).group(1)
    # Comments stripped first: the prose in there names statuses too, and a
    # test that counts a word in a comment as a label passes on documentation.
    body = re.sub(r"//[^\n]*", "", body)
    labels = set(re.findall(r"(\w+):", body))
    assert statuses <= order, f"ui ORDER is missing {sorted(statuses - order)}"
    assert statuses <= labels, f"ui LABEL is missing {sorted(statuses - labels)}"


def test_every_verdict_ends_a_hop() -> None:
    """A verdict the hop list does not know leaves the hop `still holding it`:
    a task sent back three times summarised as "passed review", 0 defects."""
    from factory.api import _OUTCOME
    from factory.board import _VERDICT

    kinds = set(re.findall(r"[A-Z][A-Z-]+", _VERDICT.pattern))
    assert {"REWORK", "WEAK-TEST", "SPLIT-WRONG", "APPROVE", "PREFERENCE"} <= kinds
    assert kinds <= set(_OUTCOME), f"_OUTCOME is missing {sorted(kinds - set(_OUTCOME))}"
    for kind, (outcome, label) in _OUTCOME.items():
        assert outcome in HOP_OUTCOMES, f"{kind} renders as an unstyled, uncounted {outcome}"
        assert label, kind


def test_every_desk_has_a_name_on_a_card() -> None:
    """`board.assign()` validates nothing, so any desk id can reach _owner. A
    desk missing from ASSIGNEE serves `assignee: null` — a card the journal
    says the tech lead holds, shown as held by nobody."""
    from factory.api import _DESK_LABEL, CREW
    from factory.floor import ASSIGNEE

    for desk in CREW:
        assert desk["id"] in ASSIGNEE, f"no desk entry for {desk['id']}"
        assert ASSIGNEE[desk["id"]]["label"] == _DESK_LABEL[desk["id"]], (
            f"{desk['id']} is called two things in two files"
        )


# --- the office's stress is the factory's, not one board's -----------------
def _two_boards(root: Path) -> tuple[Path, Path, list[dict[str, Any]]]:
    """A loud project and a quiet one, side by side.

    Four tasks on one desk is past COMFORTABLE_QUEUE and one is not, so the
    two boards disagree about the tech department as loudly as they can.
    """
    from factory import intake, projects

    busy = Path(projects.create("Busy", self_repo=REPO, root=root)["path"])
    quiet = Path(projects.create("Quiet", self_repo=REPO, root=root)["path"])
    for repo, n in ((busy, 4), (quiet, 1)):
        intake.create_story(repo, "Login")
        intake.add_requirements(repo, "login", ["WHEN a THE SYSTEM SHALL b"])
        for i in range(n):
            intake.create_task(repo, "login", f"Task {i}", claims=["REQ-001"])
    return busy, quiet, projects.discover(None, root)


def _pressure(departments: list[dict[str, Any]], dept: str) -> float:
    return next(d["pressure"] for d in departments if d["id"] == dept)


def test_the_department_pressures_are_the_whole_factory(tmp_path: Path) -> None:
    """The office is the factory, not one project's board.

    `state` is ONE project's, so pressures read off its crew described only
    the board you happened to have open: the same five people were calm on
    one page and drowning on the next, a second apart.
    """
    from factory import projects

    busy, quiet, found = _two_boards(tmp_path / "root")
    from_busy = floor_state(busy, state(busy), projects.describe(busy), found)
    from_quiet = floor_state(quiet, state(quiet), projects.describe(quiet), found)

    assert from_busy["departments"] == from_quiet["departments"], (
        "the office reports a different mood for the same people per board"
    )


def test_a_department_reports_its_worst_desk_not_its_average(tmp_path: Path) -> None:
    """MAX, not mean. A glance at an office asks whether anyone is drowning.

    A mean hides one desk on fire behind four calm ones, and hides it better
    the bigger the factory gets.
    """
    from factory import projects

    busy, quiet, found = _two_boards(tmp_path / "root")
    alone_busy = _pressure(floor_state(busy, state(busy))["departments"], "tech")
    alone_quiet = _pressure(floor_state(quiet, state(quiet))["departments"], "tech")
    assert alone_quiet < alone_busy, "the fixture no longer has a loud and a quiet board"

    everywhere = _pressure(
        floor_state(quiet, state(quiet), projects.describe(quiet), found)["departments"],
        "tech",
    )
    assert everywhere > alone_quiet, "the quiet board reported only itself"
    assert everywhere >= alone_busy, "the loud board's desk was averaged away"
    assert everywhere > (alone_busy + alone_quiet) / 2, "this is a mean, not a worst case"


# --- whose task is whose --------------------------------------------------
def test_every_card_says_which_project_it_belongs_to(tmp_path: Path) -> None:
    """With several projects live, a card with no project is unattributable."""
    from factory import projects

    busy, _, found = _two_boards(tmp_path / "root")
    me = projects.describe(busy)
    snap = floor_state(busy, state(busy), me, found)

    assert snap["cards"], "no cards to attribute"
    for card in snap["cards"]:
        assert card["projectKey"] == me["key"], card
        assert card["projectId"] == me["id"], card
        assert card["key"].startswith(card["projectKey"] + "-"), card


def test_a_task_from_another_project_keeps_its_own_key() -> None:
    """Keyed off the VIEWED project, every card on a five-project factory
    claimed the same three letters — and a link to SLU-2 when the task was
    RAG-2 points at a task that exists, in the wrong factory."""
    from factory.floor import _cards

    board = {"stories": [{
        "slug": "login", "title": "Login", "requirements": [],
        "tasks": [
            {"id": "0001", "title": "Mine", "status": "queued"},
            {"id": "0002", "title": "Theirs", "status": "queued", "project": "rag-api"},
        ],
    }]}
    me = {"id": "slugify", "key": "SLU", "name": "Slugify"}
    them = {"id": "rag-api", "key": "RAG", "name": "RAG"}
    by_title = {c["title"]: c for c in _cards(board, me, [me, them])}

    assert by_title["Mine"]["projectKey"] == "SLU"
    assert by_title["Theirs"]["projectKey"] == "RAG"
    assert by_title["Theirs"]["key"] == "RAG-2"
    assert by_title["Theirs"]["url"] == "#RAG-2"
    assert by_title["Theirs"]["projectId"] == "rag-api"


def test_an_unknown_project_is_not_given_the_viewed_project_s_key() -> None:
    """An id nobody recognises is a thing to notice, not to paper over."""
    from factory.floor import _cards

    board = {"stories": [{
        "slug": "login", "title": "Login", "requirements": [],
        "tasks": [{"id": "0001", "title": "Orphan", "status": "queued", "project": "gone"}],
    }]}
    me = {"id": "slugify", "key": "SLU", "name": "Slugify"}
    card = _cards(board, me, [me])[1]
    assert card["projectKey"] == "gone"
    assert not card["key"].startswith("SLU-"), "borrowed the viewed project's key"


def test_a_stalled_desk_on_another_project_is_named_correctly() -> None:
    """A desk is the whole factory's, so a broken one can be broken on
    somebody else's project."""
    from factory.floor import _attention

    board = {"crew": [{
        "id": "work", "state": "broken", "department": "tech",
        "tasks": [{"id": "0002", "title": "Chunker", "project": "rag-api"}],
    }]}
    me = {"id": "slugify", "key": "SLU"}
    them = {"id": "rag-api", "key": "RAG"}
    got = _attention(board, [], me, [me, them])

    assert len(got) == 1, got
    assert got[0]["key"] == "RAG-2", "the attention list renamed another project's task"
    assert got[0]["url"] == "#RAG-2"
    assert got[0]["projectKey"] == "RAG"


def test_the_canvas_tags_a_bubble_with_its_project() -> None:
    """The office draws one bubble per working desk; with several projects
    live it has to say whose task it is showing."""
    html = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    assert "cardProject:(p.card&&p.card.projectKey)||null" in html, (
        "the scene entity does not carry its card's project"
    )
    assert 'className:"px-bubble-card mono"' in html, "no project chip on the bubble"
    assert "s.cardProject" in html
