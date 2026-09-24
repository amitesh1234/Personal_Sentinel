---
type: Decision
title: SQLite as the board index, from the start
description: A derived read index in SQLite; markdown in git remains the only source of truth.
tags: [adr, storage, board]
status: accepted
date: 2026-09-24
timestamp: 2026-09-24T00:00:00Z
---

# ADR-0007 · SQLite as the board index

## Context

[[decisions/adr-0005-no-database.md]] refused a database outright. That was right
about the *source of truth* and wrong to stop there, because it never separated
writing from reading.

Measured on this repo: ~20 KB per card, and a frontmatter scan of 2.3 ms per file.
Disk is a non-issue — a thousand cards is 20 MB. **Scan time is the constraint:**
a thousand cards is a 2.3-second scan, too slow for a UI to redo on every view.

## Decision

**Writes go to markdown. Reads come from a SQLite index at `.board/board.db`.**

The index is **derived**: delete it and `factory rebuild` reconstructs it from the
files identically. Nothing is written to it that does not already exist in a file.
`.board/` is gitignored — committing it would create the second source of truth
this design exists to avoid.

## Status

**Accepted**, superseding ADR-0005 on the *indexing* question only. ADR-0005's
core is unchanged: **markdown in git is the only source of truth.**

## Consequences

- The board renders from one query at any corpus size.
- `checks.sh` still never touches it. The oracle must run offline in any fresh
  worktree, so a DB dependency there would break that guarantee — the index
  serves the UI, never the gate.
- Board state stays in the diff: `git log` still shows *"task 7 moved to blocked,
  this commit, this reason."* You cannot review a database row.
- Drift is not a failure mode: the index cannot disagree with the files for
  longer than one rebuild. If it does, delete it.
- `status` and `assignee` are **computed** from observable state — branch exists,
  review verdict, defect count — never stored. Nothing to update, nothing to go
  stale.

## Rejected alternatives

**Postgres.** A server to run, back up, and be down at 3am, for tens of rows
written a few times a day. SQLite is a file, which keeps the migration story
intact: clone the repo, run the setup scripts.

**JSON index only.** Fine to ~50 MB, but no real search without loading all of
it. Rejected because search across stories was an explicit requirement.

**Storing status in the markdown.** Two places to update, and the one that gets
forgotten becomes a lie the board reports confidently.

Related: [[decisions/adr-0005-no-database.md]], [[constraints/context-budgets.md]]
