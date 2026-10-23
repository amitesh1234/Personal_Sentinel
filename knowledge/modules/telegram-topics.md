---
type: Module
title: Telegram topics — one per project, reconciled
description: How a project gets its forum topic, why there is a ledger, and how an orphan is archived.
tags: [telegram, topics, projects]
resource: src/factory/telegram.py
timestamp: 2026-10-23T09:56:06Z
---
## One topic per project

Each project gets one forum topic in the group, named `<KEY> · <Name>`. Its agents talk there, so
reading one project never means filtering out another.

The topic id is **stored** in that project's `factory.conf`, not derived: Telegram assigns the
number, so nothing can recompute it, and losing it means a second topic and a split history. Same
rule the board follows — observations derived, decisions stored.

## Reconciliation, not coupling

Projects are created from three places — this bot, the web board, and `setup/scaffold.sh` by hand —
and only the bot knows Telegram exists. `reconcile_topics()` compares the projects on disk against a
ledger of the topics we have made: a project with no topic gets one, a topic whose project is gone
is archived. So the board never grows a dependency on a chat service, and no creator has to
cooperate.

It runs at startup, from `/topics`, and **every `RECONCILE_SECONDS` while polling**. The cadence is
the part that makes it true in practice: with a startup-only sweep, a project created in the UI had
no topic until someone restarted the bot — an operator doing by hand the one job the sweep exists
for. A sweep with nothing to do makes no API calls, so idling costs a directory read a minute.

The **ledger** (`~/.config/factory/topics.json`, overridable with `TELEGRAM_TOPIC_LEDGER`) is not a
cache of `TELEGRAM_TOPIC_ID`. `getForumTopicList` does not exist — a bot cannot enumerate a forum's
topics — so a topic nobody wrote down can never be found again, and the project's `factory.conf` is
deleted with the project, which is precisely when the orphan appears. It records the projects root
it was built for, so pointing the bot at another root stops the sweep instead of reading every
project as deleted.

Archiving is `editForumTopic` (rename to "🗃 archived · …") then `closeForumTopic`, never
`deleteForumTopic`: a closed topic keeps its history, which is the record of everything that
project's agents said. The entry stays in the ledger marked `archived`, or the same topic would be
archived again on every sweep. An orphan whose topic id is still claimed by a live project — copy a
project directory and the copy inherits the id — is left alone.

Every step is best-effort and prints why it was skipped, and `sweep()` holds that contract in code
rather than in a comment. A bot that will not start because `createForumTopic` was refused once is
worse than a bot with a missing topic.

Related: [[modules/telegram.md]], [[modules/telegram-progress.md]]
