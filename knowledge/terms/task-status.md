---
type: Term
title: Task status — the nine words
description: The nine task statuses and the verdict or file state that derives each one.
tags: [vocabulary, status, board]
timestamp: 2026-10-08T15:17:06+00:00
---

# Task status

Minted in **one** place — `board._derive_status()` — and read in ten others, listed below.
Never stored: derived from the journal, the branch list and the task log on every rebuild.

| Status | Means | Derived from |
|---|---|---|
| `draft` | nobody has touched it | no branch, no Start |
| `queued` | a human pressed Start | `START_NOTE` in the journal |
| `working` | an agent has it | `feature/CARD-<n>` exists |
| `defect` | sent back with findings | `[DEFECT]`, `[REWORK]`, `[WEAK-TEST]`, `[SPLIT-WRONG]` |
| `review` | QA is looking | `[READY]` |
| `approved` | QA passed it, tech lead approved the code | `[APPROVE]`, `[PREFERENCE]` |
| `blocked` | stopped, waiting on a person | `[SCOPE]`, `[CLARIFY]`, or the cycle cap |
| `landed` | on its story branch | `[MERGED]` in the journal |
| `merged` | on the trunk | `status: merged` in the task log |

Four verdicts derive `defect`, two derive `approved`, so **no sentence about a status may name a
desk**: `[WEAK-TEST]` goes to the QA worker, `[REWORK]` to the worker, `[SPLIT-WRONG]` back to the
split. The verdict is not carried past `_derive_status` — the index's `tasks` table has no verdict
column — so nothing downstream can tell them apart.

Who reads these, and what a missing entry costs you:
[[terms/task-status-consumers.md]]
