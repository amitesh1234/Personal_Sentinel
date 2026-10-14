"""The project layer.

A project **is a directory containing a ``factory.conf``**. Registration is the
directory's existence — there is no registry file listing which projects are
real, because a registry is a second source of truth and the only thing it can
add is a disagreement with the disk. Delete the directory and the project is
gone; that is the whole deregistration procedure.

Two consequences worth stating plainly:

* A project scaffolded by hand with ``setup/scaffold.sh`` appears on the board
  without anyone telling the board about it.
* The board cannot show a project that is not there. Nothing to reconcile.

``PROJECT_KEY`` and ``PROJECT_NAME`` live in ``factory.conf`` beside the gate
commands, because that file is already the one per-project file and already
product-owned. Where they are absent — every repo scaffolded before this
module existed — both are derived from the directory name, so an old project
is not invisible, merely unnamed by its author.
"""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path
from typing import Any

#: Where projects live. One directory per project, each its own git repo.
#: Overridable so that a test never has to touch a real home directory.
ENV_ROOT = "FACTORY_PROJECTS"
DEFAULT_ROOT = Path.home() / ".factory" / "projects"

#: What a person may type. Deliberately narrower than what a filesystem
#: accepts: this string becomes a directory name and an argument to a shell
#: script, and the set of characters safe in both is small.
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,59}$")
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,59}$")

TYPES = ("python", "node")


def projects_root() -> Path:
    """The directory that holds every project except the factory itself."""
    raw = os.environ.get(ENV_ROOT)
    return Path(raw).expanduser() if raw else DEFAULT_ROOT


def slugify(name: str) -> str:
    """``"Acme Web 2"`` -> ``"acme-web-2"``."""
    slug = re.sub(r"[^a-z0-9]+", "-", name.strip().lower()).strip("-")
    if not SLUG_RE.match(slug):
        raise ValueError(f"cannot make a directory name from {name!r}")
    return slug


def derive_key(name: str, taken: set[str]) -> str:
    """A short uppercase key, unique among ``taken``.

    Issue keys are what a person types and says out loud, so they are short and
    stable. Uniqueness is resolved by counting up rather than by lengthening the
    key, because ``ACM2`` is still sayable and ``ACMEWEB`` is not.
    """
    letters = re.sub(r"[^A-Za-z0-9]", "", name).upper()
    stem = (letters[:3] or "PRJ").ljust(3, "X")
    if stem not in taken:
        return stem
    for n in range(2, 100):
        candidate = f"{stem}{n}"
        if candidate not in taken:
            return candidate
    raise ValueError("cannot find a free project key")


def read_conf(path: Path) -> dict[str, str]:
    """Parse ``factory.conf``'s ``KEY="value"`` lines. Not a shell."""
    out: dict[str, str] = {}
    conf = path / "factory.conf"
    if not conf.is_file():
        return out
    for line in conf.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        out[key.strip()] = value.strip().strip('"').strip("'")
    return out


def _counts(path: Path) -> dict[str, int]:
    """Cheap per-project totals, counted from disk rather than from an index.

    A project's own SQLite index is built lazily when someone opens that
    project. These numbers are wanted for every project at once on every load
    of the switcher, so they are counted by glob rather than by opening ten
    databases.
    """
    tasks_dir = path / "tasks"
    tasks = len(list(tasks_dir.glob("*/[0-9]*.md"))) if tasks_dir.is_dir() else 0
    stories = len([p for p in tasks_dir.iterdir() if p.is_dir()]) if tasks_dir.is_dir() else 0
    reqs_dir = path / "requirements"
    reqs = len(list(reqs_dir.glob("*.md"))) if reqs_dir.is_dir() else 0
    return {"tasks": tasks, "stories": stories, "requirements": reqs}


def describe(path: Path, *, is_self: bool = False) -> dict[str, Any]:
    """One project, as the board wants it."""
    conf = read_conf(path)
    slug = path.name
    fallback = re.sub(r"[^A-Za-z0-9]", "", slug).upper()[:3].ljust(3, "X")
    return {
        "id": slug,
        "key": conf.get("PROJECT_KEY") or fallback,
        "name": conf.get("PROJECT_NAME") or slug.replace("-", " ").title(),
        "path": str(path),
        "self": is_self,
        "git": (path / ".git").exists(),
        **_counts(path),
    }


def discover(self_repo: Path | None = None, root: Path | None = None) -> list[dict[str, Any]]:
    """Every project: the factory itself first, then the projects root.

    The factory repo is listed explicitly rather than found by scanning,
    because it is not under the projects root — it is the thing doing the
    scanning. Listing it is the honest way to say so; symlinking it into its
    own projects directory would be a cleverness with a loop in it.
    """
    out: list[dict[str, Any]] = []
    seen: set[Path] = set()
    if self_repo is not None:
        resolved = Path(self_repo).resolve()
        if (resolved / "factory.conf").is_file():
            out.append(describe(resolved, is_self=True))
            seen.add(resolved)

    base = Path(root) if root is not None else projects_root()
    if base.is_dir():
        for child in sorted(base.iterdir()):
            if not child.is_dir():
                continue
            resolved = child.resolve()
            if resolved in seen or not (child / "factory.conf").is_file():
                continue
            out.append(describe(child))
            seen.add(resolved)

    # TWO PROJECTS MUST NOT SHARE AN IDENTITY.
    #
    # PROJECT_KEY prefixes every issue and PROJECT_NAME is what the board and
    # the chat topic are called, so two projects claiming one key is two
    # projects wearing one face. It happens exactly one way: somebody copies
    # factory.conf from one project to another to pick up a new setting. I did
    # it to rag-api, wrote "never sync factory.conf between projects" into the
    # operator notes, and then did it to acme-web — which spent a day
    # identifying itself as the factory, and carrying the factory's
    # TELEGRAM_TOPIC_ID, so deleting either would have closed the topic the
    # other was still talking in.
    #
    # A note in a document did not stop me. This is the same rule where it
    # cannot be skipped: the collision is reported on the project rows
    # themselves, so every surface that lists projects shows it without having
    # to know to look.
    for field in ("key", "name"):
        counts: dict[str, int] = {}
        for pr in out:
            val = str(pr.get(field) or "")
            if val:
                counts[val] = counts.get(val, 0) + 1
        for pr in out:
            val = str(pr.get(field) or "")
            if counts.get(val, 0) > 1:
                others = [o["id"] for o in out
                          if str(o.get(field) or "") == val and o["id"] != pr["id"]]
                pr["conflict"] = (
                    f"PROJECT_{field.upper()} {val!r} is also claimed by "
                    f"{', '.join(others)} — factory.conf was copied between "
                    f"projects. Give this one its own identity."
                )
    return out


def resolve(project_id: str, self_repo: Path, root: Path | None = None) -> Path:
    """Map a project id from a URL onto a directory on disk.

    Looked up in the discovered list rather than joined onto the root, so a
    ``project`` query parameter can only ever name a project that exists. No
    amount of ``../`` reaches anything, because the string is never used to
    build a path.
    """
    if not project_id:
        return Path(self_repo)
    for proj in discover(self_repo, root):
        if proj["id"] == project_id:
            return Path(proj["path"])
    raise ValueError(f"no such project: {project_id}")


#: A git remote we are willing to write into a config. Deliberately narrow:
#: this string ends up in `git remote add`, and a value starting with `-` or
#: containing a shell metacharacter has no business there. ssh and https only.
REMOTE_RE = re.compile(r"^(https://[\w.-]+/[\w./~-]+?|git@[\w.-]+:[\w./~-]+?)(\.git)?$")


def create(
    name: str,
    *,
    self_repo: Path,
    root: Path | None = None,
    kind: str = "python",
    scaffold: Path | None = None,
    remote: str | None = None,
) -> dict[str, Any]:
    """Scaffold a new project and return it.

    The directory tree comes from ``setup/scaffold.sh`` — the same script a
    human runs by hand — rather than from a Python copy of it. Two
    implementations of one structure drift, and the one that drifts is always
    the one with no test watching it.
    """
    if not NAME_RE.match(name or ""):
        raise ValueError(
            "a project name is 1-60 characters of letters, digits, space, dot, dash or underscore"
        )
    if kind not in TYPES:
        raise ValueError(f"project type must be one of: {', '.join(TYPES)}")

    # A remote is optional and must never be a blocker. Someone starting a
    # project has usually not made the GitHub repo yet, and refusing to create
    # the project until they do would stop work for a reason that has nothing to
    # do with the work. No remote means the project commits and merges on disk,
    # which is the whole of what the factory needs.
    remote = (remote or "").strip() or None
    if remote and not REMOTE_RE.match(remote):
        raise ValueError(
            "a remote must be an https:// or git@ URL — got something this "
            "refuses to hand to `git remote add`"
        )

    slug = slugify(name)
    base = Path(root) if root is not None else projects_root()
    base.mkdir(parents=True, exist_ok=True)

    target = (base / slug).resolve()
    # The slug is already known to be [a-z0-9-], so this cannot fail — which is
    # exactly why it is worth asserting. A future edit to SLUG_RE that let a
    # dot through would otherwise turn this into a path-traversal bug in silence.
    if base.resolve() not in target.parents:
        raise ValueError("refusing to create a project outside the projects root")
    if target.exists():
        raise ValueError(f"a project directory already exists: {slug}")

    existing = {p["key"] for p in discover(self_repo, base)}
    key = derive_key(name, existing)

    script = Path(scaffold) if scaffold else Path(self_repo) / "setup" / "scaffold.sh"
    if not script.is_file():
        raise ValueError(f"scaffold script not found: {script}")

    proc = subprocess.run(
        ["bash", str(script), str(target), "--type", kind],
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    if proc.returncode != 0:
        raise ValueError(f"scaffold failed: {(proc.stderr or proc.stdout).strip()[:400]}")

    # Identity is appended after the fact rather than passed into the script.
    # scaffold.sh is product-owned and byte-identical in every repo by design;
    # teaching it a --name flag to serve one caller is a worse trade than two
    # lines of append here.
    with (target / "factory.conf").open("a", encoding="utf-8") as fh:
        fh.write(
            "\n# Identity. Shown on the board; the key prefixes every issue.\n"
            f'PROJECT_KEY="{key}"\n'
            f'PROJECT_NAME="{name}"\n'
        )

    # The remote, if there is one. `git remote add` is a local config write and
    # makes no network call, so an unreachable or not-yet-created URL does not
    # fail here — which is the point. PUSH_ON_MERGE is what later decides
    # whether anything is sent, and it is off unless a remote exists.
    remote_set = False
    if remote:
        rc = subprocess.run(
            ["git", "-C", str(target), "remote", "add", "origin", remote],
            capture_output=True, text=True, timeout=30, check=False,
        )
        remote_set = rc.returncode == 0
        if not remote_set:
            # Not fatal. The project exists and works locally; say so and let
            # the person fix the URL rather than losing the scaffold.
            _commit_scaffold(target)
            made = describe(target)
            made["adopted"] = _adopt(slug)
            made["warning"] = (
                f"the project was created, but `git remote add` refused: "
                f"{(rc.stderr or rc.stdout).strip()[:200]}"
            )
            return made

    with (target / "factory.conf").open("a", encoding="utf-8") as fh:
        fh.write(
            "\n# Where a finished story lands so later stories can see it. main\n"
            "# means merging also means shipping; a separate trunk splits the two.\n"
            'TRUNK="main"\n'
            "\n# Push to origin when a story merges. Off without a remote, because a\n"
            "# missing remote must never be able to block a merge.\n"
            f'PUSH_ON_MERGE={1 if remote_set else 0}\n'
            "\n# Where a finished card is delivered. ralph.sh refuses to finish a\n"
            "# card with nowhere to deliver it — and read `${DELIVERY:-remote}`,\n"
            "# so a conf that never mentions it means *remote*, and the first\n"
            "# card to pass all twelve gates on a project with no origin exited 1\n"
            "# with 'passed every gate but there is nowhere to deliver'.\n"
            f'DELIVERY="{"remote" if remote_set else "local"}"\n'
        )

    _commit_scaffold(target)
    # LAST, because it is the handover. It chowns .git to delivery, and the API
    # runs as product — so anything product still had to write or commit after
    # this point could not be done at all. It was called before the identity
    # append, which left factory.conf dirty in a repo product could no longer
    # commit to, and gate 8 then failed the first task of every new project for
    # a line the scaffolder wrote. Hand over once there is nothing left to hand.
    adopted = _adopt(slug)

    made = describe(target)
    made["adopted"] = adopted
    made["remote"] = remote if remote_set else None
    return made


#: The one root command the web server may run. Installed outside the repo,
#: root-owned, and it takes a slug rather than a path — see its own header.
ADOPTER = "/usr/local/sbin/factory-adopt"

#: Run once, ever. Shown in the UI so it is a copy rather than a search.
#:
#: Deliberately NOT collected through the web form. That password is root on
#: this box, the UI is served through a public tunnel, and typing it per
#: project would repeat the exposure every time — where this grants one
#: slug-validated command, once, and never again.
INSTALL_COMMAND = (
    "sudo install -o root -g root -m 0755 setup/factory-adopt "
    "/usr/local/sbin/factory-adopt && "
    "echo 'product ALL=(root) NOPASSWD: /usr/local/sbin/factory-adopt' | "
    "sudo tee /etc/sudoers.d/factory-adopt && "
    "sudo chmod 0440 /etc/sudoers.d/factory-adopt"
)


def _commit_scaffold(target: Path) -> None:
    """Commit everything `create` added after scaffold.sh made its own commit.

    The identity lines, the trunk policy, and whatever `git remote add` wrote
    into .git/config. Left uncommitted, gate 8 fails the first task of the new
    project and names factory.conf — a file the worker never touched.

    Raises on failure rather than reporting a clean project it did not make:
    this ran with `check=False` and its output discarded, so when .git had
    already been handed to delivery the commit simply did not happen and
    nothing said so.
    """
    for args in (["add", "-A"],
                 ["-c", "user.name=factory scaffold",
                  "-c", "user.email=scaffold@factory.local",
                  "commit", "-q", "-m",
                  ("Scaffold: identity, trunk and push policy\n\n"
                   "Decided when the project is created rather than when it is "
                   "scaffolded, because only creation knows its name and whether "
                   "a remote was given.")]):
        rc = subprocess.run(
            ["git", "-C", str(target), *args],
            capture_output=True, text=True, timeout=30, check=False,
        )
        # "nothing to commit" is success: scaffold.sh may already have taken it.
        if rc.returncode != 0 and "nothing to commit" not in (rc.stdout + rc.stderr):
            raise ValueError(
                f"the project was scaffolded but could not be committed, so its "
                f"first task would fail gate 8: {(rc.stderr or rc.stdout).strip()[:200]}"
            )


def _adopt(slug: str) -> dict[str, Any]:
    """Hand a scaffolded project to the agents, if we are allowed to.

    Scaffolding creates the tree as whoever runs the API; the agents cannot
    write to it until the ownership matrix is applied, and that needs root.
    So this asks for exactly one thing and reports honestly when it is not
    available — a project that looks created but cannot be worked in is worse
    than one that says so.
    """
    if not Path(ADOPTER).is_file():
        # Carry the exact command rather than a pointer to it. "See the
        # handbook" is how a one-time step becomes a permanent chore.
        return {
            "ok": False,
            "why": "not-installed",
            "detail": "Agents cannot write here yet — this is a one-time setup.",
            "fix": INSTALL_COMMAND,
        }
    try:
        proc = subprocess.run(
            ["sudo", "-n", ADOPTER, slug],
            capture_output=True, text=True, timeout=120, check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "why": "failed", "detail": str(exc)[:200]}
    if proc.returncode != 0:
        return {
            "ok": False,
            "why": "refused",
            "detail": (proc.stderr or proc.stdout).strip()[:200],
        }
    return {"ok": True, "why": "", "detail": proc.stdout.strip()[:200]}
