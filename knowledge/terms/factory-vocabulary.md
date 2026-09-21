---
type: Term
title: Factory vocabulary
description: Card, oracle, gate, worktree, tier, REQ-ID — one word per idea, used consistently.
tags: [glossary, vocabulary]
timestamp: 2026-09-19T00:00:00Z
---

# Factory vocabulary

Without a fixed glossary, agents invent synonyms and the codebase ends up with `user`, `account`
and `member` all meaning one thing. Use these words and only these words.

**Card** — one unit of work. One branch, one PR, reviewable in 15 minutes. A 900-line diff is two
cards. Never "ticket", "issue", "story" or "task" for this concept.

**Story** — a feature-level requirement set, decomposed into several cards. Lives in `specs/`.

**REQ-ID** — `REQ-###`, one numbered requirement, phrased EARS-style: *WHEN `<trigger>` THE SYSTEM
SHALL `<observable behaviour>`*. The unit of traceability linking spec → test → card → PR.

**Oracle** — `checks.sh`. The single script whose exit code decides mergeable. Never "CI",
"the build", or "the tests" when the oracle is meant.

**Gate** — one numbered check inside the oracle. Gates 1–5 are ordinary CI. Gates 6–10 are what
make this system different.

**Ratchet** — a gate that fails a card only if *that card* made a repo-level number worse,
measured against `BASE_REF`. Pre-existing debt raises `[SCOPE:P2]` and lets the card through, so
one agent's mess does not halt every unrelated card.

**Worktree** — an isolated checkout for one card, sharing the repo's single `.git`. Not a clone.

**Tier** — build-order rank. The poller refuses a tier-N card while any tier-N−1 card is open.
Tier 0 is the walking skeleton: end to end, useless, complete.

**Round** / **iteration** — one pass of the loop: fresh context, read files, act, run the oracle.
Not "attempt" or "retry".

**Handover** — `handover/<NNNN>-<slug>.md`, the permanent per-card record. See
[[decisions/adr-0004-handover-document.md]].

**Base overhead** — fixed token floor before any work starts, measured once per repo with
`/context` on an empty session.

Related: [[terms/signal-tags.md]], [[constraints/invariants.md]]
