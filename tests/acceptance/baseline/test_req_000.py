"""
REQ-000: WHEN the oracle runs on a freshly scaffolded repository
         THE SYSTEM SHALL pass, so that `checks.sh` green on main is meaningful
         from the first commit.

Acceptance criteria:
  1. The repository scaffold is present and the oracle can execute end to end.

This was `assert True`. Gate 11 caught it, correctly: it passed whether or not
the scaffold existed, so a repository missing `checks.sh` entirely would have
been certified sound by the one test whose whole job is to say the scaffold is
there. The criterion names something observable — the scaffold is present — so
the test now looks.
"""

from __future__ import annotations

from pathlib import Path

#: Everything the oracle needs in order to run at all. Gate commands live in
#: factory.conf, so the conf is as load-bearing as the script that reads it.
SCAFFOLD = (
    "checks.sh",
    "factory.conf",
    "scripts/lib.sh",
    "src",
    "tests/unit",
    "tests/acceptance",
)


def test_req_000_baseline_repository_is_sound() -> None:
    root = Path(__file__).resolve().parents[3]
    missing = [p for p in SCAFFOLD if not (root / p).exists()]
    assert not missing, f"the scaffold is incomplete: {missing}"
