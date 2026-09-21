---
type: Decision
title: One repo; ownership is the boundary
description: Factory scripts and product code share one repo, separated by Unix ownership not repo walls.
tags: [adr, layout, permissions]
status: accepted
date: 2026-09-19
timestamp: 2026-09-19T00:00:00Z
---

# ADR-0001 · One repo; ownership is the boundary

## Context

`checks.sh` is specified as one per repo, and `ralph.sh` runs inside a worktree of that repo. The
brief says "One repo". But the factory scripts must be unwritable by the agent they govern, which
looks like it wants a separate repo.

## Decision

**One repo.** Factory scripts (`checks.sh`, `ralph.sh`, `scripts/`, `lib/`, `hooks/`, `.agents/`,
`factory.conf`) and product code (`src/`, `tests/unit/`, `knowledge/`, `handover/`) live together.
The separation is **Unix ownership**, not repository boundaries:

- `product` owns the specs, acceptance tests, oracle and factory scripts
- `delivery` owns the source, unit tests, knowledge and handover bundles
- `delivery` is **not** in `product`'s group

## Status

**Accepted.** Phase 1.

## Consequences

- The oracle sits beside the code it gates, so a fresh worktree has everything it needs — no
  network, no second checkout, which invariant 1 requires.
- A refactor invalidating a doc touches it in the same PR.
- Gate 8's forbidden-path regex must list every `product`-owned path, not just the three the
  reference spec names. Missing one silently opens a hole.
- Cross-repo knowledge (`platform.md`) has nowhere to live until Phase 3. Accepted; it is a
  factory-repo file and there is no factory repo yet.

## Rejected alternatives

**Separate factory repo.** Rejected: the worktree would need two checkouts kept in sync, and
`checks.sh` would need a path outside the repo it is gating — breaking "runs in any fresh worktree".

**Git-hook enforcement instead of ownership.** Rejected: hooks are in-process and bypassable with
`--no-verify`. Invariant 3 requires the filesystem.

Related: [[constraints/invariants.md]], [[decisions/adr-0006-tmux-over-containers.md]]
