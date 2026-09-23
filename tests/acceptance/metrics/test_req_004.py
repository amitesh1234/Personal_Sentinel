"""
REQ-004: WHEN a required column is absent from the header
         THE SYSTEM SHALL raise `MalformedMeasurements` naming every missing column.

Acceptance criteria:
  1. A header missing one required column raises MalformedMeasurements
  2. The message names every missing column, not just the first
  3. A complete header does not raise
"""

import pytest

from factory.metrics import *  # noqa: F403


def test_req_004_placeholder() -> None:
    pytest.fail("REQ-004 has no implementation yet — this test must fail before the code exists")
