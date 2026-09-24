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
