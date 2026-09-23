---
task: "0002"
story: metrics
title: Measurement reader
claims: [REQ-003, REQ-004]
files: [src/factory/metrics.py]
tier: 1
depends_on: []
---

## What this task does

Add `src/factory/metrics.py`. Phase 2 tooling needs it; see `requirements/metrics.md`.

**You choose the public API.** Replace the placeholder acceptance tests with real
ones that assert the criteria below — `tests/acceptance/` is product-owned, so
post a `[CLARIFY]` with the exact test bodies you need and they will be written
for you. Do not guess at an interface and leave the tests failing.

## Requirements claimed

### REQ-003
WHEN given the path of `measurements.csv`
THE SYSTEM SHALL return one typed record per task, with the four headline
numbers as integers and the free-text columns as strings.

**Acceptance criteria**
- Every data row becomes one record, header excluded
- wall_clock_to_merged_min, your_review_min, rework_cycles and interventions_after_launch parse as int
- A column holding `pending-14d` is kept as a string, not coerced

**Test:** `tests/acceptance/metrics/test_req_003.py`

### REQ-004
WHEN a required column is absent from the header
THE SYSTEM SHALL raise `MalformedMeasurements` naming every missing column.

**Acceptance criteria**
- A header missing one required column raises MalformedMeasurements
- The message names every missing column, not just the first
- A complete header does not raise

**Test:** `tests/acceptance/metrics/test_req_004.py`

## Done when

`./checks.sh` exits 0.
