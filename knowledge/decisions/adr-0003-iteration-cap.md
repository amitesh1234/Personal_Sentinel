---
type: Decision
title: MAX_ITER=5 in factory.conf, plus a no-progress early stop
description: Caps live in a config file the agent cannot write, and a stalled card stops before burning all five rounds.
tags: [adr, ralph, caps]
status: accepted
date: 2026-09-19
timestamp: 2026-09-19T00:00:00Z
---

# ADR-0003 · Iteration cap and the stall detector

## Context

`ralph.sh` needs a round limit or it burns quota on an unsatisfiable check. The reference spec
requires a cap but names no number.

## Decision

**`MAX_ITER=5`**, in `factory.conf`, owned by `product` and **not writable by `delivery`**.
Also `MAX_SECONDS=14400`, `SOFT_TOKENS=350000`.

Plus a **no-progress early stop**: if two consecutive rounds add no `- [x]` items to `STATUS.md`
and no commits, stop at round 3 with reason `stalled` — a distinct signal from `failed`.

The human may override per relaunch via environment variable.

## Status

**Accepted.** Re-tune from the Phase 1 measurement: if cards routinely need 5, the number or the
card sizing is wrong.

## Consequences

- With a real failing test and a clear requirement, most cards should converge in 1–3 rounds.
  Reaching 5 is itself the signal.
- The cap being in a file the agent cannot edit matters: **a cap the agent can raise is not a cap.**
  This is the "never auto-raise a cap" rule made physical.
- The stall detector makes the diagnosis sharper. "Stuck" and "slow" need different responses, and
  distinguishing them costs four lines reusing the `Done`-count test already specified for the
  context-cap case.
- **The notification presents evidence, not a verdict.** "Failed 5 times" can mean the card is too
  big, the requirement is ambiguous, *or* a gate is wrong. Only one of those is "split it", so the
  alert carries iteration count, progress state and the last 30 lines, and the human decides.

## Rejected alternatives

**A higher cap (10–12).** Rejected: rounds 6–12 rarely produce better information than the
diagnosis does, and each one costs real tokens and wall-clock.

**Auto-splitting the card on failure.** Rejected: an agent resizing its own scope is an agent
choosing what it is accountable for.

Related: [[constraints/context-budgets.md]], [[terms/signal-tags.md]]
