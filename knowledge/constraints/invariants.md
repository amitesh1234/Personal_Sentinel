---
type: Constraint
title: The six invariants
description: Non-negotiable rules. A change violating any of these is rejected regardless of merit.
tags: [invariants, non-negotiable]
timestamp: 2026-09-19T00:00:00Z
---

# The six invariants

These are **constraints, not preferences.** A proposal that violates one is rejected on that basis
alone, without weighing its benefits.

**1. The oracle is a command, not an opinion.** `checks.sh` exits 0 or the work does not merge.
No LLM call ever appears inside it.

**2. The agent that writes an artifact never accepts it.** `work` can reach `review`, never
`completed`. `qa-exec` can close a card but cannot write a file. Only the human merges.

**3. Permissions are enforced by the filesystem, not by prompts.** Separate Unix users, correct
ownership. `work` cannot write `specs/`, `tests/acceptance/` or `checks.sh` — and the guard
enforcing this lives *inside* `checks.sh`, which only the human can edit.

**4. A requirement question is never answered by a model, at any tier.** `[CLARIFY]` and `[SCOPE]`
terminate at the human. Technical questions never reach them.

**5. State lives in files.** `STATUS.md`, git, Forgejo. Never in a context window. Compaction is
blocked; a fresh iteration reading `STATUS.md` always beats a summarized continuation.

**6. No model in the scheduling loop.** Dependency resolution and card claiming are bash.

## Two rules that outweigh every role name combined

Invariants 1 and 2 restated, because they are the ones under constant pressure: **the agent that
writes an artifact never accepts it**, and **a requirement question is never answered by a model.**

## Why invariant 3 needs the filesystem

Prompts, allowlists and hooks are all in-process — a confused agent negotiates with them. `chmod`
does not negotiate. There is one gap: `delivery` needs `.git` write access to commit, and git
plumbing can stage content without touching a file on disk. That is why the path guard
(gate 8) exists as a second layer. The filesystem stops the obvious route; gate 8 catches the
clever one.

## Why invariant 1 is load-bearing

If "done" is not a command that exits nonzero, nothing in this system catches the miss. An agent
able to edit the definition of done can pass by redefining it, and the cheapest route to a green
build becomes deleting the failing assertion.

Related: [[constraints/oracle-constraints.md]], [[terms/signal-tags.md]]
