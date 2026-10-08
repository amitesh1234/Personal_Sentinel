#!/usr/bin/env python3
"""Print a story's criteria with the ids a task must claim them by.

A script rather than a heredoc inside techlead.sh: the id has to be computed by
the same code that later checks the claim, and a second copy of criterion_id()
in a shell heredoc is exactly the drift that would let a task claim an id
check-decomp.py does not recognise.

STDOUT IS THE CONTRACT, AND NOTHING ELSE MAY APPEAR ON IT. techlead.sh does

    $(python3 scripts/list-criteria.py "$STORY")

under the heading "The criteria the QA lead wrote. These are the contract — deal
them out, add nothing, drop nothing", and techlead.sh --review does the same
under "The criteria this task claims are the contract". Both discard stderr and
neither checks the exit code. So every refusal this script printed to stdout was
pasted into an agent's prompt in the position where the contract belongs: the
tech lead was handed `  (no review/criteria-x.md)` or a FAIL sentence about a
collision and told those were the criteria to deal out. There is no way for the
agent to tell that apart from a story with one oddly-named criterion. Refusals
go to stderr; stdout carries criteria or nothing.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("decomp", HERE / "check-decomp.py")
assert _spec and _spec.loader
decomp = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(decomp)


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: list-criteria.py <story-slug>", file=sys.stderr)
        return 2
    f = Path("review") / f"criteria-{argv[1]}.md"
    if not f.is_file():
        print(f"FAIL: no {f} — the QA lead has not written the criteria yet", file=sys.stderr)
        return 1
    try:
        criteria = decomp.read_criteria(f)
    except decomp.CriteriaError as exc:
        # The tech lead runs this FIRST, so it is the first place a criteria
        # file that cannot be read as a contract can be caught — before any task
        # claims an id that is about to stop existing. Catching the base class
        # rather than CollidingCriteria: there are now three causes, they need
        # three different messages, and this caller wants none of that
        # distinction — it wants "stop".
        print(f"FAIL {exc}", file=sys.stderr)
        return 1
    if not criteria:
        # ONE ANSWER FOR ONE SITUATION. A file that exists and yields nothing
        # used to exit 0 with empty stdout, while a missing file and a collision
        # both exited 1 — three spellings of "there is no contract here", two of
        # them refusals and one of them a silent success. The caller cannot
        # check an exit code it has been taught is unreliable, and an empty
        # contract reads downstream as a story with nothing to do.
        #
        # It is a likelier state than it looks: the parser takes `- ` bullets
        # under a `**REQ-###**` header, so a criteria file written with `*`
        # bullets, or with the bullets above the first header, parses to nothing
        # while looking entirely correct in an editor.
        print(f"FAIL: {f} defines no criteria — no `- ` bullets under a `**REQ-###**` header",
              file=sys.stderr)
        return 1
    for cid, (req, text) in criteria.items():
        print(f"  {cid}  [{req}]  {text}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
