---
type: Term
title: The words for work
description: Story holds tasks; a task claims requirements; a requirement is proved by acceptance criteria.
tags: [vocabulary, requirements, tasks]
timestamp: 2026-09-25T04:15:19+00:00
---

# The words for work

Four words, and only these four, anywhere a person reads:

- a **story** holds **tasks**
- a **task** claims **requirements**
- a **requirement** is proved by its **acceptance criteria**

No cards, issues, tickets or backlog items. One name per thing — two names read as two things.
`tests/unit/test_telegram.py` walks the bot's string constants and fails on a synonym. Docstrings
are excluded, so a comment may name a banned word in order to ban it.

## Where each one lives

| Word | On disk |
|---|---|
| Story | `requirements/<slug>.md` — the file **is** the story |
| Requirement | a `**REQ-###**` line inside that file, EARS-phrased |
| Task | `tasks/<slug>/<NNNN>-<task-slug>.md` |
| Acceptance criterion | one test function in `tests/acceptance/<slug>/test_req_<nnn>.py` |

Criteria are **read from the test, not from prose**. The handbook requires one test function per
criterion, so the test file enumerates them while the task file only describes them — and only one
of the two can be counted. They are listed with bullets, never ticks: the factory records that a
test exists and that a task merged, not a per-criterion result.

## Orphans

A task whose `story:` names no `requirements/<slug>.md` is an **orphan**. The board drops it from
every story, so any listing must show it under *No story* rather than not at all. A broken task
that is merely absent is worse than one shown as broken.

## What is not renamed

The filesystem. `answers/CARD-0002.md`, `.card-reqs` and the gate scripts that read them are
product-owned and named in `checks.sh`. Renaming those is a change to the machine, not to wording.

Related: [[modules/telegram.md]], [[modules/projects.md]]
