"""Structural reader for ``STATUS.md``.

``STATUS.md`` is the only artefact that crosses between fresh agent sessions, so
every piece of Phase 2 tooling has to read it: the metrics tool counts Done
items, the ledger extracts rejected approaches, the handover generator copies
sections across. This module is the one parser they share, so that "what counts
as a section" is defined once rather than re-derived in each consumer.

The noise rules are transcribed from ``strip_noise()`` in
``scripts/status-lint.sh``. That awk function decides what the lint considers
empty on the way *into* the file; a reader that disagreed with it would accept
files the lint rejects, or drop lines the lint counted.
"""

from __future__ import annotations

import os
from pathlib import Path

__all__ = ["REQUIRED_SECTIONS", "MissingSection", "parse_status"]

#: The seven sections a ``STATUS.md`` must carry, in template order.
#:
#: A second copy of ``SECTIONS`` in ``scripts/status-lint.sh``. That file is
#: product-owned and not importable from Python, so the duplication stands: if
#: the schema changes, both move together.
REQUIRED_SECTIONS: tuple[str, ...] = (
    "Card",
    "Done",
    "Remaining",
    "Rejected approaches",
    "Assumptions",
    "Blocked",
    "Next single action",
)

_HEADING = "### "
_COMMENT_OPEN = "<!--"
_COMMENT_CLOSE = "-->"


class MissingSection(Exception):
    """Raised when a ``STATUS.md`` lacks one or more required sections.

    The message names *every* absent section rather than the first, so that one
    round of the loop is enough to fix the file.
    """

    def __init__(self, sections: list[str], path: str | None = None) -> None:
        self.sections = sections
        self.path = path
        where = f"{path}: " if path else ""
        plural = "section" if len(sections) == 1 else "sections"
        super().__init__(
            f"{where}missing required {plural}: {', '.join(sections)}"
        )


def parse_status(path: str | os.PathLike[str]) -> dict[str, list[str]]:
    """Read ``STATUS.md`` and return its sections.

    Args:
        path: The ``STATUS.md`` to read.

    Returns:
        A mapping of each ``### `` heading — without the prefix — to the list of
        body lines beneath it. Blank lines and HTML comments are stripped, and
        trailing whitespace is trimmed from every line that survives. Lines
        before the first heading belong to no section and are dropped.

    Raises:
        MissingSection: If any of :data:`REQUIRED_SECTIONS` is absent. The
            message names all of them.
        OSError: If the file cannot be read.
    """
    text = Path(path).read_text(encoding="utf-8")
    sections = _split_sections(text)

    missing = [s for s in REQUIRED_SECTIONS if s not in sections]
    if missing:
        raise MissingSection(missing, str(path))

    return sections


def _split_sections(text: str) -> dict[str, list[str]]:
    """Split ``text`` into ``### `` sections with the noise already removed."""
    sections: dict[str, list[str]] = {}
    body: list[str] | None = None
    in_comment = False

    for raw in text.splitlines():
        line = raw.rstrip()

        # A comment span opens at `<!--` and closes at the first `-->`, which
        # may be on the same line. Headings inside one are comment, not schema.
        if in_comment:
            if _COMMENT_CLOSE in line:
                in_comment = False
            continue
        if _COMMENT_OPEN in line:
            in_comment = _COMMENT_CLOSE not in line
            continue

        if line.startswith(_HEADING):
            name = line[len(_HEADING) :].strip()
            # A repeated heading extends the section it names rather than
            # replacing it: "its body lines" means all of them.
            body = sections.setdefault(name, [])
            continue

        if body is None or not line.strip():
            continue
        body.append(line)

    return sections
