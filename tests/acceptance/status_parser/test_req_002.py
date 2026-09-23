"""
REQ-002: WHEN the file is missing any of the seven required sections
         THE SYSTEM SHALL raise MissingSection naming every absent section.

Acceptance criteria:
  1. A file missing one section raises MissingSection
  2. The error names every missing section, not just the first
  3. A complete file does not raise
"""

from pathlib import Path

import pytest

from factory.status import MissingSection, parse_status

COMPLETE = """### Card
CARD-0001

### Done
- none

### Remaining
- none

### Rejected approaches
- none

### Assumptions
- none

### Blocked
- none

### Next single action
Nothing.
"""


def test_req_002_missing_section_raises(tmp_path: Path) -> None:
    f = tmp_path / "STATUS.md"
    f.write_text(COMPLETE.replace("### Blocked\n- none\n\n", ""))
    with pytest.raises(MissingSection):
        parse_status(f)


def test_req_002_error_names_every_missing_section(tmp_path: Path) -> None:
    f = tmp_path / "STATUS.md"
    f.write_text("### Card\nCARD-0001\n")
    with pytest.raises(MissingSection) as excinfo:
        parse_status(f)
    message = str(excinfo.value)
    for section in ("Done", "Remaining", "Rejected approaches",
                    "Assumptions", "Blocked", "Next single action"):
        assert section in message


def test_req_002_complete_file_does_not_raise(tmp_path: Path) -> None:
    f = tmp_path / "STATUS.md"
    f.write_text(COMPLETE)
    parse_status(f)
