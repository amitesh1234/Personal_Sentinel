---
type: Decision
title: Token counting is bytes/4, not a real tokenizer
description: Gates 9 and 10 estimate tokens deterministically with no library, network or model.
tags: [adr, tokens, budgets]
status: accepted
date: 2026-09-19
timestamp: 2026-09-19T00:00:00Z
---

# ADR-0002 · Token counting is bytes/4

## Context

Gates 9a/9b/9c and H17 all need a token count. The oracle may make **no network call, no LLM call,
and depend on no secret** — so calling a tokenizer API is impossible. A local tokenizer library is
possible but adds a dependency, and the tokenizers in circulation belong to other model families
anyway.

## Decision

`scripts/tokens.sh` computes **`ceil(bytes / 4)`**. It reads a file path or stdin, so the ratchet
can measure `git show "$BASE:path"` without a checkout.

## Status

**Accepted.** Revisit only if a cap starts firing on files that are obviously fine, or failing to
fire on files that are obviously not.

## Consequences

- The number is **not** the true token count. It is consistently wrong in the same direction, which
  is what a budget needs: comparability over time and across files.
- Zero dependencies. Runs in any fresh worktree, offline, in milliseconds.
- The ratchet works on stdin, so measuring the base revision costs no checkout.
- Caps are tuned against *this* metric. If the heuristic is ever changed, every cap needs
  re-baselining in the same card, or every ratchet silently shifts.

## Rejected alternatives

**A real tokenizer (tiktoken or similar).** Rejected: adds a language runtime and a package to the
oracle's dependency surface, and it tokenizes for a different model family — precision that is
precise about the wrong thing.

**Counting words.** Rejected: worse correlation with tokens than bytes for code and markdown mixed
together, with no compensating simplicity.

**Asking a model to estimate.** Rejected outright — violates invariant 1.

Related: [[constraints/context-budgets.md]], [[constraints/oracle-constraints.md]]
