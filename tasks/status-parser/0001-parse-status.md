---
task: "0001"
story: status-parser
title: STATUS.md parser
claims: [REQ-001, REQ-002]
files: [src/factory/status.py]
tier: 1
depends_on: []
---

## What this task does

Add `src/factory/status.py`, a reader for `STATUS.md`. Phase 2 tooling — the
metrics tool, the ledger, the task-log generator — all need to read this file
structurally, and without a shared parser each would re-implement it in shell.

Public surface: `parse_status(path) -> dict[str, list[str]]` and a
`MissingSection` exception.

## Requirements claimed

### REQ-001
WHEN given the path of a `STATUS.md` file
THE SYSTEM SHALL return a mapping of each `### ` section name to the list of
its body lines, with blank lines and HTML comments removed.

**Acceptance criteria**
- Every `### ` heading becomes a key, without the `### ` prefix
- Body lines attach to the heading above them
- Blank lines and `<!-- -->` comments are stripped from bodies

**Test:** `tests/acceptance/status_parser/test_req_001.py`

### REQ-002
WHEN the file is missing any of the seven required sections
THE SYSTEM SHALL raise `MissingSection` naming every absent section.

**Acceptance criteria**
- A file missing one section raises `MissingSection`
- The message names **every** missing section, not just the first
- A complete file does not raise

**Test:** `tests/acceptance/status_parser/test_req_002.py`

## Out of scope

Validating section *contents* — SHAs in Done, anchors in Rejected approaches.
That is `scripts/status-lint.sh`'s job and it stays in shell.
Writing or modifying `STATUS.md`. This task only reads.

## Done when

`./checks.sh` exits 0.
