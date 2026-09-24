---
type: Decision
title: Files in git are the store; no database server
description: Card history, handovers and any future index live as markdown in git, never in a service.
tags: [adr, storage, memory]
status: accepted
date: 2026-09-19
timestamp: 2026-09-19T00:00:00Z
---

# ADR-0005 · No database server

> **Amended by [[decisions/adr-0007-sqlite-index.md]].** The source-of-truth ruling
> below stands. The indexing ruling does not: a derived SQLite read index was
> adopted once measurement showed scan time, not disk, was the constraint.

## Context

Per-card handover records need a permanent home, keyed by card number, queryable later. A
dockerized database was proposed.

## Decision

**Markdown files in git.** `handover/<NNNN>-<slug>.md` plus a generated `index.md`. No server, no
container, no schema migration.

If querying ever genuinely outgrows grep: **generate SQLite from the markdown** — a file, not a
service, deletable and regenerable. Never authoritative.

## Status

**Accepted.**

## Consequences

- One source of truth. A second store can disagree with git, and then nothing tells you which is
  right.
- **`checks.sh` must run with no network and no secrets**, so nothing DB-backed could ever be part
  of the oracle. Gate 10 reading files is only possible because the store is files.
- Records appear in the PR diff and get reviewed. Database rows do not.
- Nothing to back up beyond the repo, nothing to be down at 3am, no garbage collection.
- Retrieval is `grep` plus the index. Over a few hundred cross-linked markdown files this beats a
  vector store, which would buy fuzzy matching we do not need and add an index that goes stale
  between merges. Revisit north of a thousand cards.
- Write volume is 5–50 records a month. That was never a database problem.

## Rejected alternatives

**Dockerized Postgres/SQLite server.** Rejected for all of the above, plus: it makes the agent
query through a tool surface, and a single MCP server can consume ~20% of a context window before
any work starts.

**A derived index as source of truth.** Rejected: the decision-ledger pattern is explicit that a
derived index must be **rebuildable by re-scanning git** — that property is exactly what makes it
safe to delete and regenerate rather than reconcile.

Related: [[decisions/adr-0004-handover-document.md]], [[constraints/oracle-constraints.md]]
