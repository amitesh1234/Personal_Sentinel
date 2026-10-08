#!/usr/bin/env python3
"""Gate on a story's split into tasks — set arithmetic, no model.

The QA lead writes the story's acceptance criteria. The tech lead's job is to
PARTITION them across tasks: every criterion goes to exactly one task, and no
task carries a criterion the QA lead did not write. That turns "is this a good
split?" from a judgement into arithmetic, which is why the split needs no
reviewing agent and costs nothing to check.

What this catches, and what it does not:

  * a dropped criterion       — a requirement that would ship untested
  * a criterion claimed twice — neither task owns the failure
  * an invented criterion     — the tech lead adding scope, one level down from
                                the disease product is held to
  * a task claiming nothing   — a task that exists for no stated reason
  * a monolith                — one task claiming the whole story. NOT caught by
                                the arithmetic: a single task claiming every
                                criterion satisfies "exactly once" as cleanly as
                                nine tasks do. It needs an explicit cap, and a
                                count is a crude bound — it has no idea whether
                                three criteria belong together. Phase 6 is what
                                catches a split that is wrong rather than large.

Criterion ids are content-addressed: `c` + sha256(text)[:7]. Reordering the
criteria file does not renumber anything, and editing a criterion changes its id,
which is correct — an edited criterion is a different criterion, and the task
claiming the old one should have to say so.
"""

from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

REQ_RE = re.compile(r"^\*\*(REQ-\d+)\*\*")
BULLET_RE = re.compile(r"^-\s+(.*\S)\s*$")


def criterion_id(text: str) -> str:
    """Stable across reordering, changes when the words change."""
    norm = " ".join(text.split())
    return "c" + hashlib.sha256(norm.encode("utf-8")).hexdigest()[:7]


class CollidingCriteria(ValueError):
    """The same criterion text appears under two requirements."""


def read_criteria(path: Path) -> dict[str, tuple[str, str]]:
    """id -> (REQ-ID, text). The contract, as written by the QA lead.

    Refuses a collision rather than overwriting one. Ids are content-addressed,
    so one sentence written under two `**REQ-###**` headers is ONE id — and a
    plain dict assignment kept whichever header came last. Three bullets became
    two criteria, the first requirement's copy vanished from the contract, and
    the partition arithmetic then balanced perfectly against a contract that
    had quietly got shorter: "every criterion claimed exactly once, nothing
    invented", exit 0, while a requirement held a criterion no task owned and
    nothing would ever test.

    That is precisely the failure this module exists to catch, and it was
    invisible because the drop happened upstream of the sums. It is an error,
    not a merge: two requirements cannot share a criterion, because a criterion
    is how you tell which requirement failed.
    """
    out: dict[str, tuple[str, str]] = {}
    req = ""
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        m = REQ_RE.match(line)
        if m:
            req = m.group(1)
            continue
        b = BULLET_RE.match(line)
        if b and req:
            text = b.group(1)
            cid = criterion_id(text)
            prior = out.get(cid)
            if prior is not None and prior[0] != req:
                raise CollidingCriteria(
                    f"{cid}: the criterion {text!r} appears under both "
                    f"{prior[0]} and {req}. Two requirements cannot share a "
                    f"criterion — it is how you tell which one failed. Reword "
                    f"one of them so each says what its own requirement needs."
                )
            out[cid] = (req, text)
    return out


def read_task_claims(task_dir: Path) -> dict[str, list[str]]:
    """task file -> the criterion ids it claims, from `criteria:` frontmatter."""
    out: dict[str, list[str]] = {}
    for f in sorted(task_dir.glob("*.md")):
        ids: list[str] = []
        for line in f.read_text(encoding="utf-8", errors="replace").splitlines():
            if line.startswith("criteria:"):
                body = line.split(":", 1)[1].strip().strip("[]")
                ids = [c.strip() for c in body.split(",") if c.strip()]
                break
        out[f.name] = ids
    return out


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: check-decomp.py <story-slug> [max-criteria-per-task]", file=sys.stderr)
        return 2
    story = argv[1]
    cap = int(argv[2]) if len(argv) > 2 and argv[2] else 0

    critfile = Path("review") / f"criteria-{story}.md"
    if not critfile.is_file():
        print(f"FAIL: no {critfile} — the QA lead has not written the criteria yet", file=sys.stderr)
        return 1
    taskdir = Path("tasks") / story
    if not taskdir.is_dir():
        print(f"FAIL: no {taskdir} — the story has not been split", file=sys.stderr)
        return 1

    try:
        contract = read_criteria(critfile)
    except CollidingCriteria as exc:
        print(f"  FAIL {exc}")
        print(f"\nFAIL: {critfile} cannot be read as a contract", file=sys.stderr)
        return 1
    if not contract:
        print(f"FAIL: {critfile} defines no criteria", file=sys.stderr)
        return 1
    claims = read_task_claims(taskdir)

    errs: list[str] = []
    seen: dict[str, list[str]] = {}
    for task, ids in claims.items():
        if not ids:
            errs.append(f"{task} claims no criterion — a task needs a stated reason to exist")
        if cap and len(ids) > cap:
            errs.append(
                f"{task} claims {len(ids)} criteria, cap {cap} — one task carrying the whole "
                f"story passes the partition arithmetic, which is why this cap exists"
            )
        for cid in ids:
            if cid not in contract:
                errs.append(f"{task} claims {cid}, which the QA lead did not write")
            seen.setdefault(cid, []).append(task)

    for cid, (req, text) in sorted(contract.items()):
        owners = seen.get(cid, [])
        short = text if len(text) <= 60 else text[:57] + "..."
        if not owners:
            errs.append(f"{cid} ({req}) is claimed by no task — it would ship untested: {short}")
        elif len(owners) > 1:
            errs.append(f"{cid} ({req}) is claimed by {len(owners)} tasks "
                        f"({', '.join(owners)}) — neither owns it when it fails")

    print(f"  ..   {len(contract)} criteria in {critfile}, {len(claims)} task(s)")
    for e in errs:
        print(f"  FAIL {e}")
    if errs:
        print(f"\nFAIL: the split of {story} does not account for its criteria "
              f"— {len(errs)} problem(s)", file=sys.stderr)
        return 1
    for task, ids in sorted(claims.items()):
        print(f"  ok   {task}: {len(ids)} criteria")
    print(f"  ok   every criterion claimed exactly once, nothing invented")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
