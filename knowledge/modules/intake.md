---
type: Module
title: Story intake
description: A guided conversation writes requirements/<slug>.md and tasks/<slug>/<NNNN>-*.md; the draft on disk is the state.
tags: [intake, requirements, tasks, telegram]
resource: src/factory/intake.py
timestamp: 2026-09-29T05:59:30+00:00
---

# Story intake

A story arrives as a conversation — title, description, requirements, then tasks under it — and
**every answer is written to disk the moment it is given**.

```
requirements/<story-slug>.md              the story, and its REQ-### lines
tasks/<story-slug>/<NNNN>-<slug>.md       one per task, criteria and files inside
```

## The draft on disk is the state

Nothing is held between messages. Each prompt carries a `#intake <PROJECT> <step> <arg>` tag; the
reply quotes the prompt, so Telegram hands the context back. A half-finished story therefore
survives a restart, a dropped connection, and lunch — the same rule the worker loop follows, where
progress lives in files and never in context.

The tag admits **no whitespace and no `<`**: a greedy `\S+` swallows the closing `</code>` of the
tag's own markup, and a task title with a space truncates the field. Fields are packed, not
trimmed.

## What is never written

`tests/acceptance/`. An acceptance test that exists and passes trivially is **worse than a missing
one** — gate 6 counts the file as coverage and the oracle goes quiet about a requirement nobody has
checked. The criteria are recorded as prose in the task file; turning each into a test function is
deliberate work. The closing summary names every requirement still without a test.

## Ids are derived, never stored

`REQ-###` and the 4-digit task number are global and never reused, so both are found by scanning
the repo. A stored counter and a deleted file disagree the first time anyone tidies up. Task ids
also scan `logs/tasks/`, because a merged task leaves a log behind after its file is gone and
counting live files alone would reissue its number.

## Refusals re-ask

A rejected answer repeats that question rather than ending the intake — a dead end means typing the
whole story again. A task's claimed requirements are checked at the question that asks for them,
not at write time, so the error lands where the mistake was.

Related: [[terms/work-vocabulary.md]], [[modules/telegram.md]]
