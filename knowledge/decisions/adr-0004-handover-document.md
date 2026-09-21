---
type: Decision
title: Per-card handover document, enforced as gate 10
description: A permanent record of what each card did and why, so rejected approaches survive merge.
tags: [adr, handover, memory]
status: accepted
date: 2026-09-19
timestamp: 2026-09-19T00:00:00Z
---

# ADR-0004 · The handover document

## Context

`STATUS.md` dies at merge. `knowledge/` holds how the system works *now*, updated in place, with no
history. Between them nothing records **what a specific card did and why** — and the most valuable
thing lost is **rejected approaches**. An anchor like *"broke `session_persistence_test`
(auth/session.test.ts:88)"* survives exactly one card today. Months later a different card walks
into the same dead end at full token cost.

The card-memory tier the full spec defines is the Forgejo issue thread, which does not exist until
Phase 3.

## Decision

`handover/<NNNN>-<slug>.md`, one per card, committed in the same PR as the code, **immutable after
merge**, enforced as **gate 10** by `scripts/check-handover.sh`. Full contract, template and 18
criteria in `HANDOVER-SPEC.md`.

**The filename is the card-number → name mapping.** No lookup table to keep in sync.

## Status

**Accepted.** Adds a tenth gate to the spec's nine; S15.31 measures the cost (<2s).

## Consequences

- **H11 (carry-forward) and H12 (observable anchor) are the reasons this exists.** Everything else
  is bookkeeping. H12 in particular cannot be satisfied with plausible prose — it demands a test
  name, a `file:line` or an error string.
- Most fields are **generated from git**, so no agent gets to be creative about them. It is created
  at the start of the card and updated throughout, not composed in the final minutes when the agent
  most wants to be finished.
- Not injected into context — only its index line is. Fifty cards of history cost nothing on card
  51 unless card 51 asks. Because it is not injected, it has **no 800-token cap**.
- **It is a museum unless something queries it.** See [[runbooks/run-a-card-by-hand.md]] and the
  `handover-query.sh` requirement.
- In Phase 1 with five cards this will not pay off. Built now because **the data cannot be
  backfilled** — the anchor exists in the agent's head for about four minutes.

Related: [[decisions/adr-0005-no-database.md]], [[constraints/context-budgets.md]]
