---
type: Constraint
title: Context budgets
description: Token caps per store and per role, and what happens when each is breached.
tags: [context, budgets, tokens]
timestamp: 2026-09-19T00:00:00Z
---

# Context budgets

**Memory is a tax, not a free good.** Every injected token is paid on every iteration of every
card, forever. A `CLAUDE.md` that drifts to 20k costs 20k × iterations × cards — and it literally
shrinks the size of card you can build.

## Caps

| Store | Cap | Gate | Absolute or ratcheted |
|---|---|---|---|
| `knowledge/<module>.md` | 800 tok each | 9a | **absolute** — one card owns one file |
| `knowledge/index.md` | 3,000 tok | 9b | ratcheted |
| manifest + `CLAUDE.md` + `platform.md` + `constitution.md` | 40,000 tok | 9c | ratcheted |
| `handover/index.md` | 2,000 tok | 10 (H17) | ratcheted |
| `CLAUDE.md` | 4,000 tok | 9c input | — |
| Worker context window | 400,000 (40% of 1M) | `ralph.sh` | — |
| Soft cap per round | 350,000 | `ralph.sh` | twice consecutively → stop |

**Ratcheted** means: a card fails only if *it* made the number worse vs `BASE_REF`. Pre-existing
debt emits `[SCOPE:P2]` and lets the card through — otherwise every unrelated card fails for debt
nobody on that card created, and the whole line halts until someone does a cleanup.

## Why 9b and 9c exist separately

Per-file caps say nothing about the sum. Observed in testing: **401 concepts, every file passing
9a, produced a 9,871-token manifest** — ~10k paid on every iteration of every card, invisible until
9b caught it. 9c is the number that actually matters: 400 files each under 800 tok pass 9a and blow
the ceiling in aggregate.

## Why 40% of the window, not 100%

Effective recall across a 1M window ranges from roughly 76% down to 18.5% depending on model.
Staying in the first half is where retrieval still works. This is not leaving capacity on the table.

## Four things never to do

- **Never auto-compress to get under budget.** Removal only. Compression loses the *why* while
  keeping the *what* — and 37% of one production corpus came out *larger* after compression.
- **Never auto-raise a cap.** That is the gate negotiating with the thing it gates.
- **Never let an agent split its own card.** An agent resizing its own scope is an agent choosing
  what it is accountable for.
- **Never retry a hard-cap failure unchanged.** Structural failures are not transient.

## Admission rule

An entry may be added only if you can **name the `[CLARIFY]`, `[ASSUME]` or `[DEFECT]` it would
have prevented.** If you cannot name the incident, it is not knowledge — it is note-taking.

Related: [[constraints/oracle-constraints.md]], [[decisions/adr-0002-token-heuristic.md]]
