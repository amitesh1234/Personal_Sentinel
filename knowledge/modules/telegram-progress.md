---
type: Module
title: Telegram — progress and the one-message diagnostic
description: /progress and /whoami — the board's rollups, counted here only when absent.
tags: [telegram, progress, diagnostic, phase-2]
resource: src/factory/telegram.py
timestamp: 2026-10-08T18:02:27+00:00
---

# Telegram — progress and the one-message diagnostic

## Whose arithmetic

`/progress` renders `state()`'s own rollups: `progress` on each story
(`tasks`/`done`/`in_flight`/`waiting`/`pending`/`percent`) and the top-level `project_progress`.
One opinion about how far along a story is, and it is the board's — two would read two ways on two
screens.

Where a rollup is **absent** it is counted here instead, from the task statuses in the same payload,
using a copy of `api.TASK_BUCKET` read through `getattr` so the import cannot fail on a checkout
where that name does not exist yet. Counting is right where raising is wrong: the owner asked where
the work is, and a `KeyError` from a payload holding every task and its status would be this file
refusing to add up. An unknown status counts as `pending` — it under-reports progress rather than
summoning anyone to a task that needs nothing.

Every key is read with a default, so a board publishing four of the nine still renders.
`stories_ready` is not derivable from the four buckets, so the fallback reports 0 rather than
guessing.

## Shape

Phone-readable, not a dashboard: a ten-cell bar, a percentage, one line per story with a single mark
(done, with an agent, with you, not started) and the slug you would type to drill in. Asks with no
story yet are listed too — a project in its first days has no stories and is not empty, and that is
the state most worth telling apart from nothing happening.

A slug typed with no project is looked up across every project, because that is what the owner
actually sends. Two projects with the same slug is a question, not a guess. The slug is validated
against `[a-z0-9-]` before it is joined onto a path.

## "Where are we?"

`/whoami` answers in one message, because the question is always asked in one: every project with
its percentage, both dispatchers, every open question, and anything else waiting on you.

Dispatcher state is read out of `/proc` rather than shelled out to — this is the command used when
the factory looks stuck, and a diagnostic needing a subprocess can fail for a second reason. A
`bash -c … nohup ./scripts/dispatch.sh &` launcher is **not** counted as the dispatcher: that shell
can outlive a run that died. No process table at all reports "cannot tell", which is not the same
answer as "nothing is running" — reporting the second for the first would call the factory dead on
any box without `/proc`.

Both dispatchers are named, because the failure that matters is one of them being dead: with
`dispatch-spec.sh` down an ask sits in `inbox/` forever and product never asks the questions the
chat exists to deliver.

Related: [[modules/telegram.md]], [[modules/telegram-spec-stage.md]], [[terms/task-status.md]]
