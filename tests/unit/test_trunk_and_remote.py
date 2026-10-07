"""Build B — merging stops meaning two things at once, and a remote is optional."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

from factory.projects import REMOTE_RE


# --- the remote is optional and must never block ---------------------------
@pytest.mark.parametrize("url", [
    "https://github.com/me/thing",
    "https://github.com/me/thing.git",
    "git@github.com:me/thing.git",
    "https://gitlab.example.com/team/sub/thing",
])
def test_a_real_remote_is_accepted(url: str) -> None:
    assert REMOTE_RE.match(url), url


@pytest.mark.parametrize("url", [
    "--upload-pack=touch /tmp/x",       # a flag, not a URL
    "file:///etc/passwd",
    "github.com/me/thing",              # no scheme
    "https://github.com/me/thing; rm -rf /",
    "$(whoami)",
    "",
])
def test_a_url_we_will_not_hand_to_git_is_refused(url: str) -> None:
    """This string reaches `git remote add`. A value starting with `-` would be
    read as a flag, which is how an argument becomes a command."""
    assert not REMOTE_RE.match(url), url


# --- depends: gates the dispatcher ----------------------------------------
def _repo(tmp_path: Path, trunk: str = "main") -> Path:
    r = tmp_path / "proj"
    (r / "requirements").mkdir(parents=True)
    (r / "tasks" / "s-two").mkdir(parents=True)
    (r / "review").mkdir()
    (r / "factory.conf").write_text(f'TRUNK="{trunk}"\n', encoding="utf-8")
    git = ["git", "-C", str(r)]
    subprocess.run(["git", "init", "-q", "-b", trunk, str(r)], check=True)
    subprocess.run([*git, "config", "user.email", "t@t"], check=True)
    subprocess.run([*git, "config", "user.name", "t"], check=True)
    (r / "seed").write_text("x", encoding="utf-8")
    subprocess.run([*git, "add", "-A"], check=True)
    subprocess.run([*git, "commit", "-qm", "seed"], check=True)
    return r


def _story_ready(repo: Path, num: str) -> bool:
    """Call the real shell function, so the test cannot drift from the script."""
    script = Path(__file__).resolve().parents[2] / "scripts" / "dispatch.sh"
    body = script.read_text(encoding="utf-8")
    start = body.index("story_ready() {")
    end = body.index("\n}\n", start) + 3
    fn = body[start:end]
    prog = f"log() {{ :; }}\n{fn}\nstory_ready \"$1\" \"$2\""
    out = subprocess.run(["bash", "-c", prog, "--", str(repo), num],
                         capture_output=True, text=True, check=False)
    return out.returncode == 0


def test_a_story_with_no_dependency_is_ready(tmp_path: Path) -> None:
    r = _repo(tmp_path)
    (r / "tasks" / "s-two" / "0009-do-it.md").write_text(
        "---\nstory: s-two\nclaims: [REQ-001]\n---\n", encoding="utf-8")
    (r / "review" / "design-s-two.md").write_text("[READY]\n", encoding="utf-8")
    (r / "requirements" / "s-two.md").write_text("# s-two\n", encoding="utf-8")
    assert _story_ready(r, "0009")


def test_a_story_waits_for_a_dependency_not_yet_on_the_trunk(tmp_path: Path) -> None:
    """The failure this prevents arrived three steps from its cause: a worker
    building against code that exists only on a branch nobody merged, surfacing
    as check-intake refusing a criterion."""
    r = _repo(tmp_path)
    (r / "tasks" / "s-two" / "0009-do-it.md").write_text(
        "---\nstory: s-two\nclaims: [REQ-001]\n---\n", encoding="utf-8")
    (r / "review" / "design-s-two.md").write_text("[READY]\n", encoding="utf-8")
    (r / "requirements" / "s-two.md").write_text(
        "# s-two\ndepends: [s-one]\n", encoding="utf-8")
    assert not _story_ready(r, "0009"), "started work on a story whose dependency is unmerged"


def test_the_same_story_is_ready_once_the_dependency_lands(tmp_path: Path) -> None:
    r = _repo(tmp_path)
    git = ["git", "-C", str(r)]
    subprocess.run([*git, "branch", "story/s-one"], check=True)   # ancestor of main
    (r / "tasks" / "s-two" / "0009-do-it.md").write_text(
        "---\nstory: s-two\nclaims: [REQ-001]\n---\n", encoding="utf-8")
    (r / "review" / "design-s-two.md").write_text("[READY]\n", encoding="utf-8")
    (r / "requirements" / "s-two.md").write_text(
        "# s-two\ndepends: [s-one]\n", encoding="utf-8")
    assert _story_ready(r, "0009")


def test_a_story_the_qa_lead_has_not_passed_is_never_ready(tmp_path: Path) -> None:
    """The dependency check must not become a way around the verdict gate."""
    r = _repo(tmp_path)
    (r / "tasks" / "s-two" / "0009-do-it.md").write_text(
        "---\nstory: s-two\nclaims: [REQ-001]\n---\n", encoding="utf-8")
    (r / "requirements" / "s-two.md").write_text("# s-two\n", encoding="utf-8")
    assert not _story_ready(r, "0009")
