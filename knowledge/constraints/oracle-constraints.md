---
type: Constraint
title: Oracle constraints
description: What checks.sh may never do, never contain, and never exceed.
tags: [oracle, checks, non-negotiable]
timestamp: 2026-09-19T00:00:00Z
---

# Oracle constraints

`checks.sh` is one per repo, identical for every card, **human-owned as sole writer.** Its contract
is one line: **exit 0 means mergeable.**

## Never

- **No LLM call, ever.** A model-judged gate reintroduces the correlated judge at the one place the
  system is required to be deterministic.
- **No network, no secrets.** It must run in any fresh worktree.
- **Nothing non-deterministic.** Flaky tests go in `scripts/quarantine.txt`, skipped visibly —
  never into the gate. One flaky test turns the oracle into a coin flip, and the whole architecture
  rests on it.
- **Nothing card-specific.** Per-card behaviour comes only from inputs it *reads*:
  `.card-reqs`, the `tests/acceptance/` glob, and the quarantine list.
- **No skip mechanism.** There is deliberately no way to bypass a gate. Adding one gives every card
  a route around the oracle. If a gate is wrong, fix the gate in its own tier-0 card.

## Limits

| Limit | Value | Why |
|---|---|---|
| Wall-clock | **under 5 minutes** | Paid on every iteration of every card. Drifting from 90s to 6min quietly multiplies cost and wall-clock by four |
| `checks.sh` length | **~80 lines** | If it grows past this, **say so rather than continuing** — the source docs' rule, verbatim. `ralph.sh` likewise ~60 |
| File size | **no token limit** | It is executed, never injected into a context window |

## Why global rather than per-card

A per-card script means each card defines its own bar, and the agent working the card is closest to
that definition. **Done-ness must be decided somewhere the worker cannot reach.** It also makes
"does this pass" comparable across cards.

Consequence: **every card runs the full suite**, not only its own tests. That is how a card breaking
something it does not own gets caught — and why the five-minute ceiling matters.

## Who may influence it

Only the human writes it. `qa-design` influences it by **adding files** to `tests/acceptance/`
(globbed, so registering a test is adding a file — a permission removed beats a permission
enforced). `work` influences it by adding files to `tests/unit/`. Nobody else.

Related: [[constraints/invariants.md]], [[constraints/context-budgets.md]]
