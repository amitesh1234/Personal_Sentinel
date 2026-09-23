"""
REQ-003: WHEN given the path of `measurements.csv`
         THE SYSTEM SHALL return one typed record per task, with the four headline
         numbers as integers and the free-text columns as strings.

Acceptance criteria:
  1. Every data row becomes one record, header excluded
  2. wall_clock_to_merged_min, your_review_min, rework_cycles and interventions_after_launch parse as int
  3. A column holding `pending-14d` is kept as a string, not coerced
"""

import pytest

from factory.metrics import *  # noqa: F403


def test_req_003_placeholder() -> None:
    pytest.fail("REQ-003 has no implementation yet — this test must fail before the code exists")
