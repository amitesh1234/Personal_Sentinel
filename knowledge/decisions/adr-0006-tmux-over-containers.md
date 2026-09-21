---
type: Decision
title: tmux now, Docker at Phase 3
description: Sessions run in per-user tmux servers; containers are deferred until concurrency exceeds one.
tags: [adr, tmux, docker, isolation]
status: accepted
date: 2026-09-19
timestamp: 2026-09-19T00:00:00Z
---

# ADR-0006 · tmux now, Docker at Phase 3

## Context

Agent sessions need somewhere to run, detached, surviving disconnection. Options: per-user tmux
servers, or a container spawned per card running Claude Code under OAuth.

## Decision

**tmux for Phase 1.** Revisit containers at Phase 3, when the poller runs cards concurrently.

## Status

**Accepted, with a named trigger to revisit** — see below.

## Consequences

- Each Unix user gets its own tmux server via a per-user socket, so sessions are isolated by
  default and `delivery` cannot see `product`'s windows. This reinforces the permission model
  already chosen in [[decisions/adr-0001-repo-layout.md]] rather than cutting across it.
- `tmux attach` tiled shows every live session at once — observability for free, today.
- Crash recovery is a dead-window check, which the janitor already needs.
- No resource limits per card. Acceptable at concurrency 1; not at concurrency 4.

## Why not containers yet

**Auth is the blocker.** Claude Code uses subscription OAuth stored in the user's home directory. A
fresh container has none, so the credential would have to be mounted into every container — meaning
every container holds the token. That is arguably *worse* isolation than separate Unix users, and
it breaks the janitor's per-user auth health check. A silently logged-out user is indistinguishable
from a stalled poller.

Secondary: worktrees sharing one `.git` across mounted volumes adds ownership friction for no gain
at concurrency 1, and the problems containers solve — resource contention, environment drift
between parallel workers, blast radius — all appear above concurrency 1.

## They compose, they do not compete

At Phase 3 the poller opens a tmux window that runs `docker run`. tmux is process supervision and
the live view; the container is the sandbox.

## Revisit immediately if

This box holds anything an unattended agent should not touch, or is reachable beyond Tailscale.
Card and PR text is **untrusted input** — an agent reading a card is not the same as the human
giving it an instruction.

Related: [[constraints/invariants.md]]
