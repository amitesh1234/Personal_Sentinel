---
type: Module
title: Telegram topics — one per project, reconciled
description: How a project gets its forum topic, why there is a ledger, and how an orphan is archived.
tags: [telegram, topics, projects]
resource: src/factory/telegram.py
timestamp: 2026-10-12T09:11:59Z
---
NOT APPLIED. My brief scoped me to src/factory/telegram.py and
tests/unit/test_telegram.py, so I did not touch knowledge/. But the
constitution says "update knowledge/<module>.md for every module you touch, in
the same diff", and gate 7 fails any doc whose `timestamp:` predates the last
commit touching its `resource:` path. knowledge/modules/telegram.md has
`resource: src/factory/telegram.py` and `timestamp: 2026-10-12T08:45:48Z`, so
whoever commits this change must bump that timestamp and should add the section
below. Suggested text, in the doc's voice:

--- replace the last paragraph of "## One topic per project" with: -----------

The topic id is **stored** in that project's `factory.conf`, not derived: Telegram assigns the
number, so nothing can recompute it, and losing it means a second topic and a split history. This
is the same rule the board follows — observations derived, decisions stored.

## Reconciliation, not coupling

Projects are created from three places — this bot, the web board, and `setup/scaffold.sh` by hand —
and only the bot knows Telegram exists. `reconcile_topics()` runs at startup and on `/topics` and
compares the projects on disk against a ledger of the topics we have made: a project with no topic
gets one, a topic whose project is gone is archived. So the board never grows a dependency on a
chat service, and no creator has to cooperate.

The **ledger** (`~/.config/factory/topics.json`, overridable with `TELEGRAM_TOPIC_LEDGER`) is not a
cache of `TELEGRAM_TOPIC_ID`. `getForumTopicList` does not exist — a bot cannot enumerate a forum's
topics — so a topic nobody wrote down can never be found again, and the project's `factory.conf` is
deleted with the project, which is precisely when the orphan appears. It records the projects root
it was built for, so pointing the bot at another root stops the sweep instead of reading every
project as deleted.

Archiving is `editForumTopic` (rename to "🗃 archived · …") then `closeForumTopic`, never
`deleteForumTopic`: a closed topic keeps its history, which is the record of everything that
project's agents said. The entry stays in the ledger marked `archived`, or the same topic would be
archived again on every startup. An orphan whose topic id is still claimed by a live project — copy
a project directory and the copy inherits the id — is left alone.

Every step is best-effort and prints why it was skipped. A bot that will not start because
`createForumTopic` was refused once is worse than a bot with a missing topic.

Related: [[modules/telegram.md]], [[modules/telegram-progress.md]]
