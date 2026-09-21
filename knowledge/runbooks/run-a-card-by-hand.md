---
type: Runbook
title: Run a card by hand
description: The seven-step Phase 1 manual workflow, from requirement to merge.
tags: [runbook, howto, phase-1]
timestamp: 2026-09-19T00:00:00Z
---

# Runbook · Run a card by hand

Phase 1 has no poller. You launch every card yourself.

## Steps

1. **Write 3–5 requirements** in `specs/<feature>.md`, EARS phrasing:
   *WHEN `<trigger>` THE SYSTEM SHALL `<observable behaviour>`*. Number them `REQ-###`. ~15 min.
2. **Write one acceptance test per REQ-ID** in `tests/acceptance/req-###.*`. **It must fail now.**
   A test that passes before the code exists is testing nothing. No `checks.sh` edit is needed —
   the script globs the directory, so registering a test is adding a file.
3. `echo "REQ-001 REQ-002" > .card-reqs` — which REQ-IDs this card claims.
4. `setup/stamp-worktree.sh <ID> "REQ-001 REQ-002"` — creates the worktree and chowns the
   protected paths inside it.
5. `./ralph.sh <ID>` — **then walk away.**
6. Answer any `[CLARIFY]` that arrives by Telegram, then relaunch.
7. Review the PR — code **and** handover — and merge.

## Card sizing

One branch, one PR, **reviewable in 15 minutes**. A 900-line diff is two cards. Sizing is yours;
never the agent's.

## Before choosing an approach

Run `./scripts/handover-query.sh <module-or-symbol>` and read any **Rejected approaches** it
returns. Without this query the handover bundle is a museum. See
[[decisions/adr-0004-handover-document.md]].

## What the three alerts mean

| Alert | What happened | What to do |
|---|---|---|
| `clarify` | The spec was ambiguous and the agent stopped | Answer it, relaunch. **This is the system working** |
| `stalled` | Two rounds with no progress | Read the excerpt — usually a wrong gate or an ambiguous requirement |
| `failed` | Hit `MAX_ITER=5` | Decide between *split the card*, *rewrite the requirement*, *fix the gate*. Not automatically the first |
| `too-big` | Two rounds over the soft token cap | Split it. This one really does mean too big |
| `pr` | Ready for review | Review and merge |

## Record four numbers per card

Wall-clock to merged · **your review minutes** · rework cycles · post-merge defects.
Review minutes is the bottleneck: everything here makes the agent faster, nothing makes you faster
at reviewing. **If it rises, stop adding components.**

Related: [[terms/signal-tags.md]], [[decisions/adr-0003-iteration-cap.md]]
