---
type: Manifest
title: Knowledge manifest
description: Always-injected index of every concept in this bundle.
tags: [okf, manifest]
timestamp: 2026-09-19T00:00:00Z
---

# Knowledge manifest

**Hand-maintained in Phase 1.** A generator is out of scope — START-HERE lists "knowledge manifest"
among the things not to build — so this file is updated in the same diff as any concept added or
removed. The generator arrives in Phase 2, and with it an H15-style check that the file matches
what regeneration produces.

*(A generator was written and removed: it stamped `timestamp` from `git log -1`, i.e. the
**previous** commit, which made the manifest permanently older than the commit containing it and
failed gate 7 on every card touching the bundle.)*

Only this file is injected. Concept bodies are read on demand — that is what stops context cost
scaling with corpus size. Budget: **3,000 tokens (gate 9b)**, ratcheted against `BASE_REF`.

**No `resource:` field on this or any Constraint/Term/Runbook doc.** Gate 7 fails a doc whose
resource is missing or stale, and these concepts are not tied to one file's freshness. `resource:`
belongs to `Module` docs only.

## Terms

- `terms/factory-vocabulary.md` · Term · Card, oracle, gate, worktree, tier, REQ-ID — one word per idea, used consistently. · —
- `terms/signal-tags.md` · Term · The six routing tags and three severities. Routed by regex, never by a model. · —
- `modules/telegram-topics.md` · Module · One forum topic per project: how it is created, why a ledger exists, how an orphan is archived. · src/factory/telegram.py
- `modules/projects.md` · Module · A project is a directory with a factory.conf; discovery reads the disk, never a registry. · src/factory/projects.py
- `modules/project-handover.md` · Module · What create() does after scaffold.sh, why adopt is last, and why a new project must arrive committed. · src/factory/projects.py
- `terms/task-status.md` · Term · The nine task statuses and what derives each one. · —
- `terms/task-status-consumers.md` · Term · Every consumer of the status vocabulary, and what a missing entry costs. · —

## Constraints

- `constraints/context-budgets.md` · Constraint · Token caps per store and per role, and what happens when each is breached. · scripts/check-doc-budgets.sh
- `constraints/invariants.md` · Constraint · Non-negotiable rules. A change violating any of these is rejected regardless of merit. · BRIEF.md
- `constraints/oracle-constraints.md` · Constraint · What checks.sh may never do, never contain, and never exceed. · checks.sh

## Modules

- `modules/status.md` · Module · `parse_status()` reads STATUS.md into sections; `MissingSection` names every absent one. · src/factory/status.py

## Decisions

- `decisions/adr-0001-repo-layout.md` · Decision · Factory scripts and product code share one repo, separated by Unix ownership not repo walls. · accepted
- `decisions/adr-0002-token-heuristic.md` · Decision · Gates 9 and 10 estimate tokens deterministically with no library, network or model. · accepted
- `decisions/adr-0003-iteration-cap.md` · Decision · Caps live in a config file the agent cannot write, and a stalled card stops before burning all five rounds. · accepted
- `decisions/adr-0004-handover-document.md` · Decision · A permanent record of what each card did and why, so rejected approaches survive merge. · accepted
- `decisions/adr-0005-no-database.md` · Decision · Card history, handovers and any future index live as markdown in git, never in a service. · accepted
- `decisions/adr-0007-sqlite-index.md` · Decision · A derived SQLite read index; markdown stays the source of truth · accepted
- `decisions/adr-0006-tmux-over-containers.md` · Decision · Sessions run in per-user tmux servers; containers are deferred until concurrency exceeds one. · accepted

## Runbooks

- `runbooks/run-a-card-by-hand.md` · Runbook · The seven-step Phase 1 manual workflow, from requirement to merge. · ralph.sh
- `runbooks/bring-the-stack-up.md` · Runbook · The five long-running processes, one command, and why each runs as the user it does. · setup/up.sh
