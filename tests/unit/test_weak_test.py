"""Gate 11 — an acceptance test must be able to fail."""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

_spec = importlib.util.spec_from_file_location(
    "check_weak_test", Path(__file__).resolve().parents[2] / "scripts" / "check-weak-test.py"
)
assert _spec and _spec.loader
_mod = importlib.util.module_from_spec(_spec)
sys.modules["check_weak_test"] = _mod
_spec.loader.exec_module(_mod)

weak_tests = _mod.weak_tests
read_exemptions = _mod.read_exemptions
main = _mod.main


def _w(tmp_path: Path, body: str) -> list[tuple[str, str]]:
    f = tmp_path / "test_req_001.py"
    f.write_text(body, encoding="utf-8")
    return weak_tests(f)


def test_assert_true_is_weak(tmp_path: Path) -> None:
    """The shape that certified REQ-000 for the whole of phase 1."""
    got = _w(tmp_path, "def test_a() -> None:\n    assert True\n")
    assert len(got) == 1 and "literal" in got[0][1], got


def test_assert_not_false_is_also_weak(tmp_path: Path) -> None:
    """Negation does not make a tautology falsifiable."""
    got = _w(tmp_path, "def test_a() -> None:\n    assert not False\n")
    assert len(got) == 1, got


def test_no_assert_and_no_call_is_weak(tmp_path: Path) -> None:
    got = _w(tmp_path, "def test_a() -> None:\n    x = 1\n    del x\n")
    assert len(got) == 1 and "calls nothing" in got[0][1], got


def test_a_real_assertion_is_not_weak(tmp_path: Path) -> None:
    got = _w(tmp_path, "def test_a() -> None:\n    assert len('ab') == 2\n")
    assert got == [], got


def test_a_call_that_can_raise_is_not_weak(tmp_path: Path) -> None:
    """A test whose point is "this must not explode" is a real test."""
    got = _w(tmp_path, "import json\n\n\ndef test_a() -> None:\n    json.loads('{}')\n")
    assert got == [], got


def test_non_test_functions_are_ignored(tmp_path: Path) -> None:
    got = _w(tmp_path, "def helper() -> None:\n    assert True\n")
    assert got == [], got


def test_a_file_that_does_not_parse_is_reported(tmp_path: Path) -> None:
    got = _w(tmp_path, "def test_a(:\n")
    assert got and "does not parse" in got[0][1], got


def test_an_exemption_needs_a_reason(tmp_path: Path) -> None:
    """The whole value of the exemption is the sentence explaining it, so one
    without a reason is a failure rather than a pass."""
    (tmp_path / ".assert-exempt").write_text("a.py::test_a\n", encoding="utf-8")
    exempt, bad = read_exemptions(tmp_path)
    assert exempt == {} and bad and "no reason" in bad[0], (exempt, bad)


def test_a_reasoned_exemption_is_honoured(tmp_path: Path) -> None:
    (tmp_path / ".assert-exempt").write_text(
        "a.py::test_a  running the suite IS the evidence here\n", encoding="utf-8")
    exempt, bad = read_exemptions(tmp_path)
    assert bad == [] and exempt["a.py::test_a"].startswith("running"), (exempt, bad)


def test_main_fails_on_a_weak_test_then_passes_when_exempted(tmp_path: Path) -> None:
    """End to end, the way checks.sh calls it."""
    (tmp_path / "s").mkdir()
    (tmp_path / "s" / "test_req_001.py").write_text(
        "def test_a() -> None:\n    assert True\n", encoding="utf-8")
    assert main(["x", str(tmp_path), "test_req_*.py"]) == 1
    (tmp_path / ".assert-exempt").write_text(
        "s/test_req_001.py::test_a  because the criterion is the run itself\n", encoding="utf-8")
    assert main(["x", str(tmp_path), "test_req_*.py"]) == 0


def test_a_missing_directory_is_a_skip_not_a_failure(tmp_path: Path) -> None:
    assert main(["x", str(tmp_path / "nope"), "test_req_*.py"]) == 0
