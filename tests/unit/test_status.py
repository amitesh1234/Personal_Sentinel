"""Unit coverage for :mod:`factory.status`.

The acceptance tests pin the requirement. These pin the edges the requirement
does not talk about: comment spans that wrap lines, headings that repeat, text
above the first heading, and the shape of the ``MissingSection`` that consumers
will catch.
"""

from pathlib import Path

import pytest

from factory.status import REQUIRED_SECTIONS, MissingSection, parse_status


def write_status(tmp_path: Path, body: str) -> Path:
    f = tmp_path / "STATUS.md"
    f.write_text(body, encoding="utf-8")
    return f


def complete(**overrides: str) -> str:
    """A minimal valid STATUS.md, with named sections replaced."""
    bodies = dict.fromkeys(REQUIRED_SECTIONS, "- none")
    bodies.update(overrides)
    return "".join(f"### {name}\n{bodies[name]}\n\n" for name in REQUIRED_SECTIONS)


def test_all_seven_sections_are_keys(tmp_path: Path) -> None:
    got = parse_status(write_status(tmp_path, complete()))
    assert list(got) == list(REQUIRED_SECTIONS)


def test_extra_section_is_kept(tmp_path: Path) -> None:
    got = parse_status(write_status(tmp_path, complete() + "### Notes\n- extra\n"))
    assert got["Notes"] == ["- extra"]


def test_text_above_the_first_heading_is_dropped(tmp_path: Path) -> None:
    got = parse_status(write_status(tmp_path, "# STATUS.md\n\npreamble\n\n" + complete()))
    assert "preamble" not in [line for lines in got.values() for line in lines]


def test_single_line_comment_is_stripped(tmp_path: Path) -> None:
    got = parse_status(write_status(tmp_path, complete(Done="<!-- prompt -->\n- [x] a1b2c3d")))
    assert got["Done"] == ["- [x] a1b2c3d"]


def test_multi_line_comment_is_stripped(tmp_path: Path) -> None:
    body = "<!-- one\ntwo\nthree -->\n- [x] a1b2c3d"
    got = parse_status(write_status(tmp_path, complete(Done=body)))
    assert got["Done"] == ["- [x] a1b2c3d"]


def test_heading_inside_a_comment_does_not_open_a_section(tmp_path: Path) -> None:
    body = "<!-- the template shows\n### Not a section\nhere -->\n- none"
    got = parse_status(write_status(tmp_path, complete(Blocked=body)))
    assert "Not a section" not in got
    assert got["Blocked"] == ["- none"]


def test_trailing_whitespace_is_trimmed(tmp_path: Path) -> None:
    got = parse_status(write_status(tmp_path, complete(Remaining="- [ ] ship it   ")))
    assert got["Remaining"] == ["- [ ] ship it"]


def test_whitespace_only_line_counts_as_blank(tmp_path: Path) -> None:
    got = parse_status(write_status(tmp_path, complete(Remaining="- [ ] ship it\n   \n- [ ] then rest")))
    assert got["Remaining"] == ["- [ ] ship it", "- [ ] then rest"]


def test_repeated_heading_extends_the_same_section(tmp_path: Path) -> None:
    doubled = complete() + "### Done\n- [x] later a1b2c3d\n"
    got = parse_status(write_status(tmp_path, doubled))
    assert got["Done"] == ["- none", "- [x] later a1b2c3d"]


def test_section_with_no_body_is_an_empty_list(tmp_path: Path) -> None:
    got = parse_status(write_status(tmp_path, complete(Blocked="")))
    assert got["Blocked"] == []


def test_missing_section_names_only_what_is_absent(tmp_path: Path) -> None:
    text = complete().replace("### Blocked\n- none\n\n", "")
    with pytest.raises(MissingSection) as excinfo:
        parse_status(write_status(tmp_path, text))
    assert excinfo.value.sections == ["Blocked"]
    assert "Blocked" in str(excinfo.value)
    assert "Assumptions" not in str(excinfo.value)


def test_missing_sections_are_reported_in_template_order(tmp_path: Path) -> None:
    with pytest.raises(MissingSection) as excinfo:
        parse_status(write_status(tmp_path, "### Remaining\n- none\n"))
    assert excinfo.value.sections == [s for s in REQUIRED_SECTIONS if s != "Remaining"]


def test_error_names_the_file(tmp_path: Path) -> None:
    f = write_status(tmp_path, "### Card\nCARD-0001\n")
    with pytest.raises(MissingSection) as excinfo:
        parse_status(f)
    assert str(f) in str(excinfo.value)
    assert excinfo.value.path == str(f)


def test_commented_out_heading_does_not_satisfy_the_requirement(tmp_path: Path) -> None:
    text = complete().replace("### Blocked\n", "<!-- ### Blocked -->\n")
    with pytest.raises(MissingSection) as excinfo:
        parse_status(write_status(tmp_path, text))
    assert excinfo.value.sections == ["Blocked"]


def test_the_repo_status_file_parses(tmp_path: Path) -> None:
    """The real STATUS.md is the one input this parser must never choke on."""
    got = parse_status(Path(__file__).resolve().parents[2] / "STATUS.md")
    # NOT a specific card id: STATUS.md is transient working state and names
    # whichever card is in flight, so asserting one couples this unit test to
    # the repo's current moment. Assert the shape instead.
    assert got["Card"], "Card section should name the card in flight"


def test_missing_file_raises_oserror(tmp_path: Path) -> None:
    with pytest.raises(FileNotFoundError):
        parse_status(tmp_path / "nope.md")
