---
type: Term
title: Task status — everyone who reads it
description: Every consumer of the task-status vocabulary, and what a missing entry gives you.
tags: [vocabulary, status, board]
timestamp: 2026-10-08T15:17:06+00:00
---

# Who reads a task status

The vocabulary itself is [[terms/task-status.md]]. This is the list to walk when
you add a word to it — the reason the two are separate documents is that the
vocabulary is nine lines and this is a dozen call sites, and gate 9a refused them
in one file at 792 of 800 tokens the first time anyone tried to add a row.

Nothing here validates. A status no consumer knows does not raise; it falls
through a `.get()` to whatever that caller treats as "normal", which is how a
fully reviewed task came to render as "not started, nobody has it".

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
| `api.TASK_BUCKET` | which rollup bucket it counts in | counted as `pending`, so a reviewed task reads as untouched in the per-story progress |
