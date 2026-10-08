---
type: Term
title: Task status, and everyone who reads it
description: The nine task statuses, the verdicts that derive them, and every consumer of a new one.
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

## Add a status, visit all of these

| Where | Reads it for | Missing entry gives you |
|---|---|---|
| `board._derive_status` | minting the word | the status never exists |
| `board._derive_assignee` | which Unix user owns it | `delivery` — the worker, wrongly |
| `api.ANDON` | the lamp | `off` — green-ish silence |
| `api.DEPARTMENT` | product/tech/qa column | falls back to the desk's department |
| `api._OUTCOME` | how a hop ended (keyed on the **verdict**) | `still holding it`, 0 defects |
| `floor.DISPLAY` | the office sprite | `idle`; a wrong value blanks the office |
| `floor.ISSUE_STATUS` | the app's issue status | `draft` — "not started" |
| `floor.NEXT_ACTION` | the one legal move, and why | no button, no explanation |
| `floor.IN_FLIGHT` | is the round log live | stale rounds, or no progress box |
| `floor._owner` | whose desk it is on | the worker's, or `null` |
| `ui/index.html` `ORDER`/`LABEL` | card sort, tally chips | dropped from the chips; `indexOf` -1 sorts it above `blocked` |

`test_floor.py` asserts the four `floor` rows and the `ui` row against `_derive_status`'s own
source, and every verdict against `_OUTCOME`. The rest are judgement calls (`landed` is
deliberately absent from both `api` tables), so they are listed, not asserted.

`floor._card_acceptance` is keyed on the **app's** statuses, not these. The *values* in `DISPLAY`,
`ISSUE_STATUS` and `_OUTCOME` are the app's vocabularies too: one outside its set is not a typo, it
is a lookup that returns nothing. Reuse the app's words — `approved` reuses `amber`, `idle`,
`review` and `ready` — rather than teaching it a new one.

Related: [[terms/signal-tags.md]], [[terms/work-vocabulary.md]]
