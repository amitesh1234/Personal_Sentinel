#!/usr/bin/env python3
"""Print a story's criteria with the ids a task must claim them by.

A script rather than a heredoc inside techlead.sh: the id has to be computed by
the same code that later checks the claim, and a second copy of criterion_id()
in a shell heredoc is exactly the drift that would let a task claim an id
check-decomp.py does not recognise.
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
        print(f"  (no {f})")
        return 1
    for cid, (req, text) in decomp.read_criteria(f).items():
        print(f"  {cid}  [{req}]  {text}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
