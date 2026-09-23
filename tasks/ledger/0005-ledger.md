---
task: "0005"
story: ledger
title: Decision ledger rows
claims: [REQ-009, REQ-010]
files: [src/factory/ledger.py]
tier: 1
depends_on: []
---

## What this task does

Add `src/factory/ledger.py`. Phase 2 tooling needs it; see `requirements/ledger.md`.

**You choose the public API.** Replace the placeholder acceptance tests with real
ones that assert the criteria below — `tests/acceptance/` is product-owned, so
post a `[CLARIFY]` with the exact test bodies you need and they will be written
for you. Do not guess at an interface and leave the tests failing.

## Requirements claimed

### REQ-009
WHEN given a directory of task logs
THE SYSTEM SHALL emit one ledger row per task carrying id, req_ids and status.

**Acceptance criteria**
- One row per log, id taken from frontmatter not the filename
- status defaults to 'unknown' when the frontmatter omits it
- Rows are returned sorted by id

**Test:** `tests/acceptance/ledger/test_req_009.py`

### REQ-010
WHEN two logs claim the same task id
THE SYSTEM SHALL raise `DuplicateTask` naming the id and both files.

**Acceptance criteria**
- Two logs with the same id raise DuplicateTask
- The message names the id and both filenames
- Distinct ids do not raise

**Test:** `tests/acceptance/ledger/test_req_010.py`

## Done when

`./checks.sh` exits 0.
