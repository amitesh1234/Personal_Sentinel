---
task: "0004"
story: ralphlog
title: Loop log reader
claims: [REQ-007, REQ-008]
files: [src/factory/ralphlog.py]
tier: 1
depends_on: []
---

## What this task does

Add `src/factory/ralphlog.py`. Phase 2 tooling needs it; see `requirements/ralphlog.md`.

**You choose the public API.** Replace the placeholder acceptance tests with real
ones that assert the criteria below — `tests/acceptance/` is product-owned, so
post a `[CLARIFY]` with the exact test bodies you need and they will be written
for you. Do not guess at an interface and leave the tests failing.

## Requirements claimed

### REQ-007
WHEN given a `ralph.sh` console log
THE SYSTEM SHALL return the peak context tokens for each round, in round order.

**Acceptance criteria**
- Each `round N: peak context X tokens` line yields one (round, tokens) pair
- Rounds come back in ascending round order
- Lines that are not round markers are ignored

**Test:** `tests/acceptance/ralphlog/test_req_007.py`

### REQ-008
WHEN the log contains no rounds
THE SYSTEM SHALL return an empty list rather than raising.

**Acceptance criteria**
- An empty file returns []
- A file of unrelated text returns []
- No exception is raised in either case

**Test:** `tests/acceptance/ralphlog/test_req_008.py`

## Done when

`./checks.sh` exits 0.
