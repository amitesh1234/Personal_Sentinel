---
type: Module
title: Telegram — the spec stage
description: Filing an ask, product's questions reaching a phone, answering one by its id.
tags: [telegram, spec, questions, progress, phase-2]
resource: src/factory/telegram.py
timestamp: 2026-10-08T18:02:27+00:00
---

# Telegram — the spec stage

Every `[CLARIFY]` terminates at a person. The chat is where they arrive.

## Filing an ask

`/newstory` writes `inbox/<slug>.md` and nothing else. It does **not** write `requirements/`:
`inbox/` is what `dispatch-spec.sh` watches, so product hardens the ask and asks what it still
needs. A story written straight into `requirements/` skips every one of those questions — the first
thing to read it would be the tech lead splitting it into tasks.

Two steps, a name then the ask, and the file is written only at the **end**: a title-only file in
`inbox/` would be picked up and hardened empty within the minute. Appending to an ask product has
already read says so, because `dispatch-spec.sh` skips one whose `review/product-<slug>.md` exists.

`/draftstory` is the old six-step path: requirements and criteria typed by you, written straight to
`requirements/` and `tasks/`, product never involved. Occasionally what you want, never the default.

## The questions

They land in `review/product-<slug>.md`, three lines each: the technical scope as prose, the
`[CLARIFY]` for the record, the `[ASK]` in plain language.

`/questions` lists them across every project and shows **the `[ASK]` line**. The prose is written
for whoever edits the code; on a phone it is the wall of text that makes a question go unanswered
for a week. `/why <id>` is the detail, on request.

Read with `api.thread`, never a second parser: it knows an indented line continues the question
above it, that an `[ASK]` belongs to the verdict before it, and — through `api._settle` — which are
still open. One it calls settled is left out; being answered is what settles a question.

`review/product-NNNN.md` is product's journal on a **task**. `api.thread` keys on digits, so asking
it for `0005` returns the worker's thread from `review/0005.md` — a different question with a
different answer target. Numbered journals are read under their own number.

A long round is split across messages on question boundaries: `send` truncates at `MAX_MESSAGE`, and
losing the last of the things waiting on you is the one failure such a list must not have.

## Answering one

`/answer <id> …` calls `write_answer(repo, <slug-or-number>, text, question=<id>)`, which appends to
`answers/` and journals `[ANSWER] q=<id>`. Ids come from `api.question_id` — content-addressed, so
they need no store, and the id is read back out of quoted text: a reply to a single question
settles it and nothing is remembered between messages.

A reply to a message holding several ids is **refused**, not guessed. An answer filed under the
wrong one of nine is worse than none: the worker builds to it.

Related: [[modules/telegram.md]], [[modules/telegram-progress.md]], [[terms/signal-tags.md]]
