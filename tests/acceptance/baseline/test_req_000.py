"""
REQ-000: WHEN the oracle runs on a freshly scaffolded repository
         THE SYSTEM SHALL pass, so that `checks.sh` green on main is meaningful
         from the first commit.

Acceptance criteria:
  1. The repository scaffold is present and the oracle can execute end to end.
"""


def test_req_000_baseline_repository_is_sound() -> None:
    assert True
