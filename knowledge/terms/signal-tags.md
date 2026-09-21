---
type: Term
title: Signal tags
description: The six routing tags and three severities. Routed by regex, never by a model.
tags: [glossary, signals, routing]
timestamp: 2026-09-19T00:00:00Z
---

# Signal tags

Format: `[TYPE:SEVERITY:REQ-ID] message` at the **start of a line**. Routed by regex — there is no
model in the routing loop.

In Phase 1 the channel is `STATUS.md`; from Phase 3 it is Forgejo comments. The regex is identical
in both `ralph.sh` and `.agents/roles/work.md`, asserted in both files rather than documented once.

| Tag | Means | Goes to | Blocks? |
|---|---|---|---|
| `CLARIFY` | The spec is ambiguous or silent | **the human, always** | yes |
| `SCOPE` | Requirements conflict, or the work exceeds the card | **the human, always** | yes |
| `DESIGN` | Two valid implementations exist | techlead, async (Phase 4) | no |
| `DEFECT` | A check failed or behaviour is wrong | back to the same card | yes |
| `ASSUME` | A gap was filled; the assumption is stated | human, async — **merge blocker if unacknowledged** | no |
| `READY` | Every REQ-ID verified | the review queue | no |

**Severity:** `P0` blocks release · `P1` blocks the card · `P2` informational.

## Why full words, not symbols

`?`, `!`, `#`, `$`, `@` all occur in ordinary prose and in every code snippet, so regex routing
would fire on noise. `[CLARIFY:P1:REQ-007]` is unambiguous *and* carries the REQ-ID, which is what
makes traceability checkable.

## Route by question type, not seniority

A requirement question terminates at the human at every tier — never answered by a model. A
technical question ("where is auth handled?") is not a question at all; read the code. A
worker→lead→product→human chain is a telephone game whose purpose is avoiding asking you, in a
system built because things got missed by not asking.

## Why stopping must be cheap

In headless mode there is no interactive channel, so an agent that cannot ask will often **guess
silently** — the exact bug this system exists to catch. `[CLARIFY]` must cost nothing: the role
prompt makes stopping the blessed option, `[ASSUME]` catches proceed-anyway cases, and review is
the backstop.

Related: [[terms/factory-vocabulary.md]], [[constraints/invariants.md]]
