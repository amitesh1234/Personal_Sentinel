---
task: "0003"
story: tasklog
title: Task log index
claims: [REQ-005, REQ-006]
files: [src/factory/tasklog.py]
tier: 1
depends_on: []
---

## What this task does

Add `src/factory/tasklog.py`. Phase 2 tooling needs it; see `requirements/tasklog.md`.

**You choose the public API.** Replace the placeholder acceptance tests with real
ones that assert the criteria below — `tests/acceptance/` is product-owned, so
post a `[CLARIFY]` with the exact test bodies you need and they will be written
for you. Do not guess at an interface and leave the tests failing.

## Requirements claimed

### REQ-005
WHEN given a directory of task logs
THE SYSTEM SHALL return one entry per log — task number, title and REQ-IDs —
sorted by task number ascending.

**Acceptance criteria**
- One entry per *.md file, index.md excluded
- Entries are sorted by task number, not filename
- req_ids comes back as a list of strings

**Test:** `tests/acceptance/tasklog/test_req_005.py`

### REQ-006
WHEN a log's frontmatter cannot be parsed
THE SYSTEM SHALL raise `MalformedLog` naming the offending file.

**Acceptance criteria**
- A file with no frontmatter raises MalformedLog
- The error names the file
- A directory of valid logs does not raise

**Test:** `tests/acceptance/tasklog/test_req_006.py`

## Done when

`./checks.sh` exits 0.
