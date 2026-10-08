#!/usr/bin/env python3
"""Hold a tech lead's REWORK to its own format, mechanically.

"Is the code sound?" cannot be answered, so a review built on it returns REWORK
on taste, the worker churns, and nobody can tell whether the review was right.
The fix is not a better adjective — it is that a finding must name a FILE, a
LINE and a CONSEQUENCE, which is the same discipline QA's [DEFECT] already obeys.

A [REWORK] that names all three stands. One that does not is rewritten as
[PREFERENCE], which is recorded and does NOT block the merge. The tech lead does
not get to insist, and this is the thing that enforces it — not the prompt,
which is advice.

Reads a verdict on stdin, writes the graded verdict on stdout.
Exit 0 always: grading is not a failure, it is a classification.
"""

from __future__ import annotations

import re
import sys

# <file>:<line> — a path with an extension, then a colon, then digits.
LOCATION = re.compile(r"\b[\w./-]+\.[A-Za-z0-9]+:\d+")

#: Words that introduce a consequence. A finding has to say when it breaks, not
#: merely that something is wrong. Deliberately a small list: it is a prompt for
#: the reviewer, not natural-language understanding, and a long list would start
#: matching prose that says nothing.
CONSEQUENCE = re.compile(
    r"\b(break|breaks|broken|fails?|failing|raises?|returns? the wrong|"
    r"corrupts?|loses?|lost|silently|crash(es)?|hangs?|leaks?|wrong|incorrect|"
    r"when |if |given |on a |for a |after )",
    re.IGNORECASE,
)


def grade(line: str) -> tuple[str, str]:
    """(graded line, why). Non-REWORK verdicts pass through untouched."""
    stripped = line.strip()
    if not stripped.startswith("[REWORK"):
        return stripped, ""
    # An unclosed bracket must not delete the finding. This was
    # `split("]", 1)[1] if "]" in stripped else ""`, so a reviewer who typed
    # `[REWORK src/a.py:1 — breaks when blank` and never closed the bracket got
    # "downgraded — no file:line, no consequence" and lost every word they
    # wrote. Both parts were there; nothing had looked at them. A typo in one
    # character silently discarded a real defect, against this module's own
    # promise to keep every word.
    body = stripped.split("]", 1)[1] if "]" in stripped else stripped[len("[REWORK"):]

    missing = []
    if not LOCATION.search(body):
        missing.append("no file:line")
    # Look for the consequence in what is LEFT once the file:line spans are
    # removed. `/` is a word boundary and most of the CONSEQUENCE alternatives
    # carry no trailing space, so a path supplied the word by itself:
    # `[REWORK] src/broken/x.py:3 is untidy` stood as a blocking REWORK having
    # named no consequence at all — and the laziest reviews are exactly the
    # ones that would have slipped through. "when " and friends were safe only
    # because of their trailing space, which was luck rather than design.
    prose = LOCATION.sub(" ", body)
    if not CONSEQUENCE.search(prose):
        missing.append("no consequence")
    if not missing:
        return stripped, ""
    # Keep every word the reviewer wrote. The claim is preserved; only its
    # authority is withdrawn, and the reason is on the line so it can be argued
    # with rather than guessed at.
    note = ", ".join(missing)
    return (f"[PREFERENCE] (downgraded from REWORK — {note}) {body.strip()}",
            note)


def main() -> int:
    for raw in sys.stdin.read().splitlines():
        graded, why = grade(raw)
        if not graded:
            continue
        print(graded)
        if why:
            print(f"  note: a REWORK must name a file, a line and a consequence ({why}).",
                  file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
