"""
REQ-001: WHEN given the path of a STATUS.md file
         THE SYSTEM SHALL return a mapping of each "### " section name to the
         list of its body lines, with blank lines and HTML comments removed.

Acceptance criteria:
  1. Every "### " heading becomes a key, without the "### " prefix
  2. Body lines belong to the heading above them
  3. Blank lines and <!-- --> comments are stripped from bodies
"""

from pathlib import Path

from factory.status import parse_status

SAMPLE = """# STATUS.md

### Card
CARD-0001 - REQ-001

### Done
<!-- a comment that must be stripped -->
- [x] something - commit abc1234

### Remaining

- [ ] the rest

### Rejected approaches
- none

### Assumptions
- none

### Blocked
- none

### Next single action
Ship it.
"""


def test_req_001_sections_become_keys(tmp_path: Path) -> None:
    f = tmp_path / "STATUS.md"
    f.write_text(SAMPLE)
    got = parse_status(f)
    assert set(got) == {
        "Card", "Done", "Remaining", "Rejected approaches",
        "Assumptions", "Blocked", "Next single action",
    }


def test_req_001_body_lines_attach_to_their_heading(tmp_path: Path) -> None:
    f = tmp_path / "STATUS.md"
    f.write_text(SAMPLE)
    got = parse_status(f)
    assert got["Card"] == ["CARD-0001 - REQ-001"]
    assert got["Next single action"] == ["Ship it."]


def test_req_001_blank_lines_and_comments_are_stripped(tmp_path: Path) -> None:
    f = tmp_path / "STATUS.md"
    f.write_text(SAMPLE)
    got = parse_status(f)
    assert got["Done"] == ["- [x] something - commit abc1234"]
    assert got["Remaining"] == ["- [ ] the rest"]
