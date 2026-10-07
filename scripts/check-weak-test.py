#!/usr/bin/env python3
"""Gate 11 — an acceptance test must be able to fail.

Gate 6 asks whether a test *file* names the requirement. Gate 5 asks whether it
passes. Neither asks whether it asserts anything, so this certifies REQ-007:

    def test_search_returns_matching_chunks() -> None:
        \"\"\"REQ-007 — a criterion.\"\"\"
        assert True

It passes both gates and proves nothing. That is not a hypothetical — it is how
this repository's own REQ-000 baseline was written, and the same shape is how a
worker's guess once got certified by the test meant to catch it.

A test is WEAK when:
  * it has no `assert` and makes no call that could raise, or
  * every `assert` is on a literal, so the assertion cannot be false.

`pytest.raises`, `pytest.fail` and bare calls count as assertions — a test whose
whole point is "this must not explode" is a real test. The rule is about
tautology, not about the word `assert`.

Exemptions live in tests/acceptance/.assert-exempt, one `path::function reason`
per line. An exemption with no reason is itself a failure: the point is to make
someone write down why, the same way quarantine.txt does.
"""

from __future__ import annotations

import ast
import sys
from pathlib import Path

EXEMPT_FILE = ".assert-exempt"


def _is_literal(node: ast.expr) -> bool:
    """True if this expression cannot vary at run time."""
    if isinstance(node, ast.Constant):
        return True
    # `assert not False`, `assert 1 and 2` — still a tautology.
    if isinstance(node, ast.UnaryOp):
        return _is_literal(node.operand)
    if isinstance(node, ast.BoolOp):
        return all(_is_literal(v) for v in node.values)
    if isinstance(node, (ast.Tuple, ast.List, ast.Set)):
        return all(_is_literal(e) for e in node.elts)
    return False


def _calls_anything(fn: ast.FunctionDef) -> bool:
    """Does the body call something? A call can raise, which is a real check."""
    return any(isinstance(n, ast.Call) for n in ast.walk(fn))


def weak_tests(path: Path) -> list[tuple[str, str]]:
    """Every weak test function in one file, as (name, why)."""
    try:
        tree = ast.parse(path.read_text(encoding="utf-8", errors="replace"))
    except SyntaxError as exc:                       # a test that cannot parse
        return [("<file>", f"does not parse: {exc.msg}")]
    found: list[tuple[str, str]] = []
    for fn in ast.walk(tree):
        if not isinstance(fn, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        if not fn.name.startswith("test"):
            continue
        asserts = [n for n in ast.walk(fn) if isinstance(n, ast.Assert)]
        if not asserts:
            if not _calls_anything(fn):
                found.append((fn.name, "no assert and calls nothing — it cannot fail"))
            continue
        if all(_is_literal(a.test) for a in asserts):
            found.append((fn.name, "every assert is on a literal — it cannot be false"))
    return found


def read_exemptions(root: Path) -> tuple[dict[str, str], list[str]]:
    """`path::function reason` lines. Returns (exempt, complaints)."""
    exempt: dict[str, str] = {}
    bad: list[str] = []
    f = root / EXEMPT_FILE
    if not f.is_file():
        return exempt, bad
    for raw in f.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        key, _, reason = line.partition(" ")
        if "::" not in key:
            bad.append(f"{line!r} is not `path::function reason`")
            continue
        if not reason.strip():
            # The whole value of an exemption is the sentence explaining it.
            bad.append(f"{key} is exempt with no reason given")
            continue
        exempt[key] = reason.strip()
    return exempt, bad


def main(argv: list[str]) -> int:
    root = Path(argv[1] if len(argv) > 1 else "tests/acceptance")
    pattern = argv[2] if len(argv) > 2 else "test_req_*.py"
    if not root.is_dir():
        print(f"  skip no {root}/")
        return 0

    exempt, complaints = read_exemptions(root)
    failures = list(complaints)
    checked = 0

    for path in sorted(root.rglob(pattern)):
        rel = path.relative_to(root).as_posix()
        for name, why in weak_tests(path):
            checked += 1
            key = f"{rel}::{name}"
            if key in exempt:
                print(f"  ok   {key} weak but exempt — {exempt[key]}")
                continue
            failures.append(f"{key} — {why}")

    for f in failures:
        print(f"  FAIL {f}")
    if failures:
        print("\n  An acceptance test that cannot fail does not cover its requirement.")
        print(f"  Fix the test, or record why in {root}/{EXEMPT_FILE} with a reason.")
        return 1
    print(f"  ok   every acceptance test can fail ({checked} exempt or none weak)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
