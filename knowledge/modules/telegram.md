---
type: Module
title: Telegram bot
description: Two-way chat over the board; one forum topic per project, id stored in factory.conf.
tags: [telegram, bot, projects, phase-2]
resource: src/factory/telegram.py
timestamp: 2026-09-25T04:15:00+00:00
---

# Telegram bot

`lib/notify.sh` pushes one way — a card stops, your phone buzzes. `factory.telegram` is the way
back: read the board, answer a `[CLARIFY]`, assign a card, from the chat that raised it.

## One topic per project

In a supergroup with Topics on, each project gets a forum topic, so two projects do not interleave
in one scrolling wall. **Two requirements, neither optional:**

- the group is a **supergroup with Topics enabled** — a basic group cannot hold topics and Telegram
  will not convert one for us;
- the bot is an **administrator with `can_manage_topics`**.

Both failures are reported by name. "Could not create topic" would send you to the wrong setting.

The topic id is **stored** in that project's `factory.conf`, not derived: Telegram assigns the
number, so nothing can recompute it, and losing it means a second topic and a split history. This
is the same rule the board follows — observations derived, decisions stored.

## One vocabulary

A **story** holds **tasks**. A task claims **requirements**. A requirement is proved by its
**acceptance criteria**. Those four words are the only ones used for work anywhere a person reads —
no cards, issues or tickets. A test walks the module's string constants (docstrings excluded, so a
comment may name a banned word in order to ban it) and fails on a synonym.

Criteria are read from the acceptance test, **one criterion per test function**, because the
handbook requires exactly that correspondence: prose in the task file describes them, the test file
enumerates them, and only one of the two can be counted. They are listed with bullets, never ticks
— the factory records that a test exists and that a task merged, not a per-criterion result.

A task whose `story:` names no `requirements/<slug>.md` is an **orphan**: the board drops it from
every story, so the listing shows it under "No story" rather than not at all.

## General is the control channel

The menu lives in **General**, the topic every forum already has. An `Admin` topic would have to be
created, its id stored, and that id kept in step with a group anyone can reorganise — a third thing
to lose. General cannot be deleted and needs no id: a message with no `message_thread_id` lands
there.

`/menu` posts an inline keyboard. **New project** opens a force-reply prompt; your reply is the
name, and the bot scaffolds the directory tree, opens the project's topic, and reports the
directories that now exist rather than claiming success. A rejected name reopens the prompt instead
of dead-ending. Prompts are matched by their own text when the answer returns, so a half-finished
flow survives a restart and there is no per-user state to expire.

## Long polling, not a webhook

`getUpdates` needs no public URL. A webhook would mean exposing the factory to the internet and
keeping an endpoint alive; this box's only public face is a tunnel serving a read-only board.

## Authorisation

A bot is reachable by anyone who learns its name. `TELEGRAM_ALLOWED_USERS` is the door — numeric
ids, comma separated. `main()` refuses to start without it rather than defaulting to open, and
updates from any chat but the configured one are dropped before they are parsed.

The config is **parsed, never sourced**: a config file that gets executed is a config file that can
run anything. Mode 0600 is enforced on read, as in `lib/notify.sh`.

## Answering by reply

The bot posts a `[CLARIFY]`; you reply to that message; the reply is written as the answer. The
card id is read back out of the quoted text, so there is **no message table** to go stale, grow, or
be lost on restart.

Writes go through `write_answer`, `reassign` and `append_requirement` — the same functions the
HTTP API calls. One path in, one set of rules.

Related: [[modules/projects.md]], [[modules/status.md]]
