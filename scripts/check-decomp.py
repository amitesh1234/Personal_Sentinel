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

Criterion ids are content-addressed: `c` + sha256(text)[:12]. Reordering the
criteria file does not renumber anything, and editing a criterion changes its id,
which is correct — an edited criterion is a different criterion, and the task
claiming the old one should have to say so.

THE ARITHMETIC IS ONLY AS GOOD AS THE LEFT-HAND SET. Every failure this module
has actually had was upstream of the sums: the parser saw fewer criteria than
the QA lead wrote, the partition then balanced perfectly against a contract that
had quietly got shorter, and the gate printed "every criterion claimed exactly
once, nothing invented" over a requirement nothing would ever test. So the
reading of the file is defended harder than the counting, and `main()` prints
the bullet count beside the contract count so a future divergence is visible
rather than silent.
"""

from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

REQ_RE = re.compile(r"^\*\*(REQ-\d+)\*\*")
BULLET_RE = re.compile(r"^-\s+(.*\S)\s*$")

#: Hex characters of the sha256 kept in a criterion id.
#:
#: This was 7 (28 bits), which is a 1% chance of a collision somewhere around
#: 2,300 criteria — not urgent, and not the reason it moved. It moved because
#: the FAILURE MODE of a collision is indistinguishable from the duplicate-text
#: case to anyone reading the message, and these two really do collide at 7:
#:
#:   the search returns chunk 5905 before chunk 5906     -> c2b334b7
#:   the search returns chunk 17650 before chunk 17651   -> c2b334b7
#:
#: Those are the ordering criteria a QA lead writes by the dozen for one
#: requirement, differing only in a number, which is the worst possible shape to
#: be feeding a truncated hash. 12 hex is 48 bits: ~20 million criteria for the
#: same 1%, which is past the point where anything else about this repo survives.
#:
#: Widening is safe here because nothing durable stores an id. The only places
#: an id is ever written down are `review/criteria-*.md` (where it is derived,
#: never stored) and the `criteria:` frontmatter of `tasks/*/*.md` — and the one
#: real story on disk, rag-api's `keyword-search`, has no `criteria:` line at all
#: because task 0004 predates the format. A longer id costs a re-list, which is
#: a script the tech lead runs anyway before writing a claim.
ID_HEX = 12


def criterion_id(text: str) -> str:
    """Stable across reordering, changes when the words change."""
    norm = " ".join(text.split())
    return "c" + hashlib.sha256(norm.encode("utf-8")).hexdigest()[:ID_HEX]


class CriteriaError(ValueError):
    """The criteria file cannot be read as a contract.

    One base class because every caller wants the same answer — stop, the
    left-hand set of the arithmetic is not trustworthy — while the message has
    to differ, because the three causes need three different things done to
    them. Callers catch this; they do not enumerate the subclasses.
    """


class DuplicateCriterion(CriteriaError):
    """The same criterion text appears twice."""


class CollidingCriteria(CriteriaError):
    """Two DIFFERENT criterion texts hash to the same id.

    Kept under its old name so an importer still resolves it, but its meaning
    narrowed: it used to be raised for duplicated TEXT, which is now
    DuplicateCriterion. The distinction is the whole point — see read_criteria.
    """


def read_criteria_counted(path: Path) -> tuple[dict[str, tuple[str, str]], int]:
    """(id -> (REQ-ID, text), bullets read). The contract, as the QA lead wrote it.

    Returns the raw bullet count alongside the contract so `main()` can show
    both. They can only ever be equal, because every way of making them differ
    is refused below — which is exactly why printing them is worth the line. The
    class of bug this module keeps having is "the parser saw fewer criteria than
    the file contains", and the next edit to this function can reintroduce it in
    a way none of these three refusals anticipate. Two numbers side by side is a
    tripwire that costs nothing and does not depend on guessing the next bug.

    Three ways one id can be reached twice, and they are not the same event:

    1. SAME TEXT, TWO REQUIREMENTS. One sentence written under two
       `**REQ-###**` headers is ONE id, and a plain dict assignment kept
       whichever header came last. Three bullets became two criteria, the first
       requirement's copy vanished from the contract, and the partition
       arithmetic then balanced perfectly against a contract that had quietly
       got shorter: "every criterion claimed exactly once, nothing invented",
       exit 0, while a requirement held a criterion no task owned and nothing
       would ever test. It is an error, not a merge: two requirements cannot
       share a criterion, because a criterion is how you tell which requirement
       failed.

    2. SAME TEXT, ONE REQUIREMENT. The identical drop, and for a long time the
       guard read `prior[0] != req` and so let it through in silence:

           **REQ-001** WHEN a doc is stored THE SYSTEM SHALL return an id
           - storing returns a non-empty string
           - the operation is idempotent
           - the operation is idempotent

       Three bullets in, two criteria out, exit 0, "nothing invented". REFUSED,
       and the call is deliberate rather than conservative. A bullet typed twice
       under one header is almost never a QA lead restating one criterion; it is
       a QA lead meaning two different things and reaching for the same
       sentence — "the operation is idempotent" for `add` and again for
       `delete`. Permitting it would silently merge those into one criterion,
       one id, and one task's claim, and the half that was dropped is the half
       nobody can name afterwards. Refusing costs the QA lead one edit and the
       edit is the useful part: the reworded bullet says which operation it
       meant, which is what the acceptance test needed in order to be written.

    3. DIFFERENT TEXT, ONE ID. A genuine sha256 collision. This has to be a
       separate message because the old one lied: it said "the criterion X
       appears under both REQ-001 and REQ-002 ... reword one of them so each
       says what its own requirement needs", which is false and unactionable —
       the two bullets are already differently worded, and the QA lead reading
       that would stare at two sentences that plainly differ. Under one
       requirement it was worse: one simply vanished and the gate exited 0. See
       ID_HEX for the pair that reached this at 7 hex.
    """
    out: dict[str, tuple[str, str]] = {}
    bullets = 0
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
            bullets += 1
            cid = criterion_id(text)
            prior = out.get(cid)
            if prior is not None:
                prior_req, prior_text = prior
                # Compare the TEXT, not only the requirement. Without this the
                # two unrelated causes were handled by one branch and reported
                # with one sentence, and the sentence was right for only one of
                # them.
                if " ".join(prior_text.split()) != " ".join(text.split()):
                    raise CollidingCriteria(
                        f"{cid}: two DIFFERENT criteria hash to the same id — "
                        f"{prior_text!r} ({prior_req}) and {text!r} ({req}). This is "
                        f"not a wording clash: the ids are {ID_HEX} hex characters of a "
                        f"sha256, and these two texts happen to agree on all of "
                        f"them. Nothing you can reword fixes it correctly — add a "
                        f"distinguishing word to one bullet to move it off the "
                        f"collision, and tell the factory, because the id width is "
                        f"the thing at fault."
                    )
                if prior_req != req:
                    raise DuplicateCriterion(
                        f"{cid}: the criterion {text!r} appears under both "
                        f"{prior_req} and {req}. Two requirements cannot share a "
                        f"criterion — it is how you tell which one failed. Reword "
                        f"one of them so each says what its own requirement needs."
                    )
                raise DuplicateCriterion(
                    f"{cid}: the criterion {text!r} is written twice under {req}. "
                    f"Content-addressed ids make those one criterion, so the second "
                    f"bullet would vanish from the contract and the split would "
                    f"balance against a story one criterion short. If the two "
                    f"bullets mean the same thing, delete one. If they mean "
                    f"different things — the same property of two operations is the "
                    f"usual case — say which in each, because the acceptance test "
                    f"needs to know anyway."
                )
            out[cid] = (req, text)
    return out, bullets


def read_criteria(path: Path) -> dict[str, tuple[str, str]]:
    """id -> (REQ-ID, text). The counting-free view, for callers that only list."""
    contract, _ = read_criteria_counted(path)
    return contract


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
        print(f"FAIL: no {critfile} — the QA lead has not written the criteria yet",
              file=sys.stderr)
        return 1
    taskdir = Path("tasks") / story
    if not taskdir.is_dir():
        print(f"FAIL: no {taskdir} — the story has not been split", file=sys.stderr)
        return 1

    # ONE FAILURE, ONE STREAM. This used to put the detail on stdout and the
    # summary on stderr, so reading either stream alone gave you half a refusal:
    # the stream that named the colliding criterion did not say the file was
    # unusable, and the stream that said so did not say why. Everything that is
    # a refusal now goes to stderr and everything that is progress goes to
    # stdout, which is also the only arrangement under which a caller can paste
    # stdout somewhere without pasting an error message into it.
    try:
        contract, bullets = read_criteria_counted(critfile)
    except CriteriaError as exc:
        print(f"  FAIL {exc}", file=sys.stderr)
        print(f"FAIL: {critfile} cannot be read as a contract", file=sys.stderr)
        return 1
    if not contract:
        print(f"FAIL: {critfile} defines no criteria", file=sys.stderr)
        return 1
    claims = read_task_claims(taskdir)

    errs: list[str] = []
    # Unreachable while the three refusals in read_criteria_counted hold, and
    # that is the point of asserting it here rather than trusting it: this is
    # the exact shape of every bug this gate has had, and it is cheaper to
    # re-check the invariant than to hope the next parser change preserves it.
    if bullets != len(contract):
        errs.append(
            f"{critfile} has {bullets} bullet(s) but yields {len(contract)} criteria — "
            f"the parser is dropping something, so the sums below mean nothing"
        )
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

    print(f"  ..   {len(contract)} criteria from {bullets} bullet(s) in {critfile}, "
          f"{len(claims)} task(s)")
    for e in errs:
        print(f"  FAIL {e}", file=sys.stderr)
    if errs:
        print(f"FAIL: the split of {story} does not account for its criteria "
              f"— {len(errs)} problem(s)", file=sys.stderr)
        return 1
    for task, ids in sorted(claims.items()):
        print(f"  ok   {task}: {len(ids)} criteria")
    print("  ok   every criterion claimed exactly once, nothing invented")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
