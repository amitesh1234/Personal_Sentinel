---
type: Module
title: STATUS.md parser
description: parse_status() reads STATUS.md into sections; MissingSection names every absent one.
tags: [status, parser, phase-2]
resource: src/factory/status.py
timestamp: 2026-09-23T09:18:33+00:00
---

# STATUS.md parser

`factory.status` is the shared structural reader for `STATUS.md`. Phase 2 tooling — metrics, the
ledger, the task-log generator — all need the file section by section, and without one parser each
would re-implement it in shell.

## Surface

```python
from factory.status import MissingSection, REQUIRED_SECTIONS, parse_status

sections = parse_status("STATUS.md")   # dict[str, list[str]]
sections["Rejected approaches"]        # ['- Moved the check into middleware → broke …']
```

- `parse_status(path)` maps every `### ` heading — prefix removed — to its body lines.
- `REQUIRED_SECTIONS` is the seven, in template order.
- `MissingSection` carries `.sections` (the absent names, in template order) and `.path`.

## What counts as a body line

Blank lines and HTML comments are dropped; trailing whitespace is trimmed from what survives. A
comment span opens at `<!--` and closes at the first `-->`, so both `<!-- one line -->` and a
wrapped block disappear — **including any `### ` heading inside one.** The template ships commented
prompts under several sections, so a commented heading must not count as present: gate 7 of the
STATUS.md schema would otherwise pass on a file `status-lint.sh` rejects.

Lines above the first heading belong to no section and are dropped. A section with no surviving
lines is an empty list, not an absent key. A repeated heading **extends** the section it names
rather than replacing it.

## Why the rules are copied, not invented

`strip_noise()` in `scripts/status-lint.sh` already defines "blank lines and HTML comments" for
this file. This module transcribes it. A second, independently written definition would let the
reader and the lint disagree about the same bytes — the reader dropping a line the lint counted, or
accepting a file the lint rejects.

`REQUIRED_SECTIONS` is likewise a copy of `SECTIONS` in `scripts/status-lint.sh`. That file is
product-owned and not importable from Python, so the duplication stands: **if the schema changes,
both move together.** Do not confuse either with the seven `SECTIONS` in
`scripts/check-handover.sh` — those are the task-log headings, a different list.

## Validation is deferred, deliberately

The whole file is parsed first, then the missing sections are collected in one pass. REQ-002
requires the error to name *every* absent section, and a check that raised on the first missing
heading could only ever name one — costing the loop a round per section.

Out of scope: this module never validates section *contents* (SHAs in Done, anchors in Rejected
approaches) and never writes. Those stay in `scripts/status-lint.sh`, in shell.

Related: [[terms/factory-vocabulary.md]], [[constraints/context-budgets.md]]
