"""The project layer: discovery, naming, and the rules that keep it honest."""

from __future__ import annotations

from pathlib import Path

import pytest

from factory import projects

REPO = Path(__file__).resolve().parents[2]


def _fake(root: Path, slug: str, *, key: str = "", name: str = "") -> Path:
    """A project is a directory with a factory.conf. Nothing else required."""
    d = root / slug
    d.mkdir(parents=True)
    body = 'MAX_REVIEW_CYCLES=3\n'
    if key:
        body += f'PROJECT_KEY="{key}"\n'
    if name:
        body += f'PROJECT_NAME="{name}"\n'
    (d / "factory.conf").write_text(body, encoding="utf-8")
    return d


# --- naming ------------------------------------------------------------
@pytest.mark.parametrize(
    ("name", "slug"),
    [("Acme Web", "acme-web"), ("  Spaced  Out  ", "spaced-out"), ("v2.0 Rewrite", "v2-0-rewrite")],
)
def test_slugify(name: str, slug: str) -> None:
    assert projects.slugify(name) == slug


@pytest.mark.parametrize("bad", ["", "   ", "...", "///"])
def test_slugify_refuses_names_with_no_letters(bad: str) -> None:
    with pytest.raises(ValueError):
        projects.slugify(bad)


def test_derive_key_counts_up_rather_than_lengthening() -> None:
    assert projects.derive_key("Acme Web", set()) == "ACM"
    assert projects.derive_key("Acme Web", {"ACM"}) == "ACM2"
    assert projects.derive_key("Acme Web", {"ACM", "ACM2"}) == "ACM3"


def test_derive_key_pads_a_short_name() -> None:
    assert projects.derive_key("Go", set()) == "GOX"


# --- discovery ---------------------------------------------------------
def test_a_directory_without_factory_conf_is_not_a_project(tmp_path: Path) -> None:
    (tmp_path / "not-a-project").mkdir()
    _fake(tmp_path, "real-one")
    found = projects.discover(None, tmp_path)
    assert [p["id"] for p in found] == ["real-one"]


def test_discovery_reads_identity_from_factory_conf(tmp_path: Path) -> None:
    _fake(tmp_path, "acme-web", key="ACM", name="Acme Web")
    (proj,) = projects.discover(None, tmp_path)
    assert (proj["key"], proj["name"]) == ("ACM", "Acme Web")


def test_a_project_scaffolded_before_identity_existed_is_still_visible(tmp_path: Path) -> None:
    """No PROJECT_KEY, no PROJECT_NAME. Unnamed by its author, not invisible."""
    _fake(tmp_path, "old-project")
    (proj,) = projects.discover(None, tmp_path)
    assert proj["key"] == "OLD"
    assert proj["name"] == "Old Project"


def test_the_factory_lists_itself_first(tmp_path: Path) -> None:
    _fake(tmp_path, "aaa-sorts-before-everything")
    found = projects.discover(REPO, tmp_path)
    assert found[0]["self"] is True
    assert found[0]["key"] == "FAC"
    assert [p["self"] for p in found[1:]] == [False]


def test_deleting_the_directory_deregisters_the_project(tmp_path: Path) -> None:
    d = _fake(tmp_path, "temporary")
    assert projects.discover(None, tmp_path)
    (d / "factory.conf").unlink()
    d.rmdir()
    assert projects.discover(None, tmp_path) == []


def test_counts_come_from_the_disk(tmp_path: Path) -> None:
    d = _fake(tmp_path, "counted")
    (d / "tasks" / "login").mkdir(parents=True)
    (d / "tasks" / "login" / "0001-do-a-thing.md").write_text("x", encoding="utf-8")
    (d / "tasks" / "login" / "notes.md").write_text("x", encoding="utf-8")  # not a card
    (d / "requirements").mkdir()
    (d / "requirements" / "login.md").write_text("x", encoding="utf-8")
    (proj,) = projects.discover(None, tmp_path)
    assert (proj["tasks"], proj["stories"], proj["requirements"]) == (1, 1, 1)


# --- resolve: the security-relevant one --------------------------------
def test_resolve_falls_back_to_the_factory_for_an_unknown_id(tmp_path: Path) -> None:
    with pytest.raises(ValueError):
        projects.resolve("nope", REPO, tmp_path)


def test_resolve_ignores_an_empty_id(tmp_path: Path) -> None:
    assert projects.resolve("", REPO, tmp_path) == REPO


@pytest.mark.parametrize("attack", ["../../etc", "..", "/etc", "a/../../b", "%2e%2e"])
def test_resolve_never_builds_a_path_from_the_id(attack: str, tmp_path: Path) -> None:
    """The id is looked up, never joined. Traversal has nothing to traverse."""
    _fake(tmp_path, "real-one")
    with pytest.raises(ValueError):
        projects.resolve(attack, REPO, tmp_path)


# --- create ------------------------------------------------------------
@pytest.mark.parametrize(
    "bad",
    ["", "   ", "../escape", "a/b", "x" * 61, "hello;rm -rf /", "$(whoami)", "back`tick`"],
)
def test_create_refuses_a_name_that_is_not_a_name(bad: str, tmp_path: Path) -> None:
    with pytest.raises(ValueError):
        projects.create(bad, self_repo=REPO, root=tmp_path)


def test_create_refuses_an_unknown_type(tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="project type"):
        projects.create("Fine Name", self_repo=REPO, root=tmp_path, kind="rust")


def test_create_refuses_to_overwrite(tmp_path: Path) -> None:
    _fake(tmp_path, "acme-web")
    with pytest.raises(ValueError, match="already exists"):
        projects.create("Acme Web", self_repo=REPO, root=tmp_path)


def test_create_scaffolds_the_invariant_structure(tmp_path: Path) -> None:
    proj = projects.create("Acme Web", self_repo=REPO, root=tmp_path)
    made = tmp_path / "acme-web"
    for d in ("requirements", "tasks", "logs/product", "logs/tasks", "docs",
              "knowledge", "src", "tests/unit", "tests/acceptance"):
        assert (made / d).is_dir(), f"{d} missing"
    assert (made / "factory.conf").is_file()
    assert (proj["key"], proj["name"], proj["id"]) == ("ACM", "Acme Web", "acme-web")


def test_a_created_project_is_immediately_discoverable(tmp_path: Path) -> None:
    """No registration step, so there is no step that can be skipped."""
    projects.create("Acme Web", self_repo=REPO, root=tmp_path)
    assert [p["id"] for p in projects.discover(None, tmp_path)] == ["acme-web"]


def test_two_projects_with_the_same_initials_get_different_keys(tmp_path: Path) -> None:
    a = projects.create("Acme Web", self_repo=REPO, root=tmp_path)
    b = projects.create("Acme Mobile", self_repo=REPO, root=tmp_path)
    assert a["key"] != b["key"]


def test_a_created_project_is_its_own_git_repo(tmp_path: Path) -> None:
    projects.create("Acme Web", self_repo=REPO, root=tmp_path)
    assert (tmp_path / "acme-web" / ".git").is_dir()


def test_projects_root_is_overridable(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv(projects.ENV_ROOT, str(tmp_path / "elsewhere"))
    assert projects.projects_root() == tmp_path / "elsewhere"


# --- adoption --------------------------------------------------------------
def test_a_new_project_says_whether_agents_can_work_in_it(tmp_path: Path) -> None:
    """Created is not the same as workable.

    Scaffolding runs as whoever runs the API; the agents cannot write until
    the ownership matrix is applied, and that needs root. A project that looks
    created but cannot be worked in is worse than one that says so.
    """
    proj = projects.create("Adoptable", self_repo=REPO, root=tmp_path)
    assert "adopted" in proj
    assert isinstance(proj["adopted"]["ok"], bool)
    if not proj["adopted"]["ok"]:
        assert proj["adopted"]["why"] in {"not-installed", "refused", "failed"}
        assert proj["adopted"]["detail"]


def test_the_adopter_takes_a_slug_not_a_path() -> None:
    """The web server runs as product. If this took a path, product could
    pass /etc and have it chowned to delivery."""
    src = (REPO / "setup" / "factory-adopt").read_text(encoding="utf-8")
    assert "*[!a-z0-9-]* | -* |" in src, "the slug is not constrained"
    assert 'ROOT_DIR=/home/product/.factory/projects' in src
    assert "resolves outside" in src, "no re-check after symlinks are followed"


def test_the_adopter_executes_nothing_product_can_write() -> None:
    """The obvious version calls the project's setup/10-ownership.sh.

    That file lives in a product-owned directory, so product could edit it and
    run arbitrary code as root through the wrapper. The matrix is hardcoded
    instead.
    """
    src = (REPO / "setup" / "factory-adopt").read_text(encoding="utf-8")
    assert "10-ownership.sh" not in src.split("# ===", 2)[-1], (
        "the adopter runs a script from inside the project"
    )
    assert "DELIVERY_PATHS=(src tests/unit knowledge logs/tasks STATUS.md CLAUDE.md)" in src


def test_the_hardcoded_matrix_still_matches_the_repo_lists() -> None:
    """Hardcoding is only safe if a drift fails loudly."""
    src = (REPO / "setup" / "factory-adopt").read_text(encoding="utf-8")
    listed = {
        ln.strip().rstrip("/")
        for ln in (REPO / "scripts" / "delivery-owned.txt").read_text().splitlines()
        if ln.strip()
    }
    import re as _re
    block = _re.search(r"DELIVERY_PATHS=\((.*?)\)", src).group(1).split()
    assert set(block) == listed, f"adopter {set(block)} vs repo {listed}"


def test_the_fix_is_carried_not_pointed_at(tmp_path: Path) -> None:
    """"See the handbook" is how a one-time step becomes a permanent chore."""
    proj = projects.create("Fixable", self_repo=REPO, root=tmp_path)
    ad = proj["adopted"]
    # Only the not-installed case has a one-line fix. A "refused" means the
    # adopter IS installed and declined this path — a different problem with a
    # different answer, and offering the install line there would be noise.
    if ad["why"] == "not-installed":
        assert ad["fix"].startswith("sudo install")
        assert "/usr/local/sbin/factory-adopt" in ad["fix"]
    else:
        assert ad["detail"], "a failure with no explanation"


def test_the_password_is_never_asked_for_over_the_web() -> None:
    """That password is root on this box and the UI is on a public tunnel.

    One slug-validated command granted once is a smaller thing to hold than
    the root password re-entered on every project.
    """
    src = (REPO / "src" / "factory" / "api.py").read_text(encoding="utf-8")
    ui = (REPO / "ui" / "office-app.html").read_text(encoding="utf-8")
    for bad in ("sudo -S", "sudo_password", "sudoPassword"):
        assert bad not in src, f"api.py collects a sudo password ({bad})"
        assert bad not in ui, f"the UI collects a sudo password ({bad})"


def test_the_index_directory_is_writable_by_both_users() -> None:
    """The API builds the index as product; the loop rebuilds it as delivery.

    Owning .board for one of them locks the other out — which is what
    happened: it came out 0755 delivery:delivery and every board for that
    project answered "unable to open database file".
    """
    src = (REPO / "setup" / "factory-adopt").read_text(encoding="utf-8")
    assert "SHARED_RUNTIME=(.board)" in src, ".board is not treated as shared"
    assert 'chmod 0777 "$real/$p"' in src, ".board is not made writable by both"
    assert ".board" not in src.split("DELIVERY_RUNTIME=(")[1].split(")")[0], (
        ".board is still chowned to delivery alone"
    )


def test_a_board_survives_an_unwritable_index(tmp_path: Path) -> None:
    """A derived cache failing must never blank the board.

    A blank board looks exactly like a project with nothing in it, and that
    difference matters more than anything else on the screen.
    """
    import os

    from factory import intake
    from factory.board import DEFAULT_DB_PATH, board

    home = Path(projects.create("Unwritable", self_repo=REPO, root=tmp_path)["path"])
    intake.create_story(home, "Login")
    intake.add_requirements(home, "login", ["WHEN a THE SYSTEM SHALL b"])
    intake.create_task(home, "login", "A task", claims=["REQ-001"])

    db = home / DEFAULT_DB_PATH
    db.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(db.parent, 0o500)
    try:
        got = board(home, db)
        assert got["stories"], "the board went blank instead of degrading"
        assert got["stories"][0]["tasks"], "tasks vanished with the cache"
    finally:
        os.chmod(db.parent, 0o755)


def test_a_scaffolded_project_carries_the_machine(tmp_path: Path) -> None:
    """checks.sh is byte-identical in every repo and factory.conf is not —
    that is the whole design, and nothing actually copied it.

    A scaffolded project had the directories and none of the scripts, so the
    first thing run.sh did in a new project was fail to exist.
    """
    home = Path(projects.create("Machined", self_repo=REPO, root=tmp_path)["path"])
    for f in ("checks.sh", "ralph.sh", "qa.sh", "run.sh"):
        assert (home / f).is_file(), f"{f} did not ship with the project"
        assert (home / f).stat().st_mode & 0o111, f"{f} is not executable"
    for f in ("scripts/lib.sh", "scripts/product-owned.txt", "scripts/qa-owned.txt",
              "lib/notify.sh", ".agents/roles/work.md", ".agents/roles/qa.md",
              "setup/stamp-worktree.sh"):
        assert (home / f).is_file(), f"{f} did not ship with the project"


def test_the_shipped_oracle_is_byte_identical(tmp_path: Path) -> None:
    """One oracle, many projects. A copy that drifts is a second oracle."""
    home = Path(projects.create("Identical", self_repo=REPO, root=tmp_path)["path"])
    assert (home / "checks.sh").read_bytes() == (REPO / "checks.sh").read_bytes()


def test_two_projects_cannot_share_an_identity(tmp_path: Path) -> None:
    """PROJECT_KEY prefixes every issue and PROJECT_NAME names the board row and
    the chat topic, so two projects claiming one key is two projects wearing one
    face. It happens exactly one way — factory.conf copied between projects to
    pick up a new setting — and it happened twice here: once to rag-api, then,
    after I had written "never sync factory.conf" into the operator notes, to
    acme-web, which then carried the factory's key, name AND TELEGRAM_TOPIC_ID.
    Deleting either would have closed the topic the other was talking in."""
    from factory.projects import discover
    for n in ("alpha", "beta"):
        (tmp_path / n).mkdir()
        (tmp_path / n / "factory.conf").write_text(
            'PROJECT_KEY="DUP"\nPROJECT_NAME="Duplicated"\n', encoding="utf-8")
    found = discover(None, tmp_path)
    assert len(found) == 2
    for pr in found:
        assert pr.get("conflict"), f"{pr['id']} shares an identity and says nothing"
        assert "factory.conf was copied" in pr["conflict"]


def test_distinct_projects_report_no_conflict(tmp_path: Path) -> None:
    """The guard must not fire on the normal case, or it becomes noise and the
    one real collision is lost in it."""
    from factory.projects import discover
    for n, k in (("alpha", "ALP"), ("beta", "BET")):
        (tmp_path / n).mkdir()
        (tmp_path / n / "factory.conf").write_text(
            f'PROJECT_KEY="{k}"\nPROJECT_NAME="{n.title()}"\n', encoding="utf-8")
    for pr in discover(None, tmp_path):
        assert not pr.get("conflict"), pr.get("conflict")
