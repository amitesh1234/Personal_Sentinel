---
type: Module
title: Creating a project, and handing it to the agents
description: What create() does after scaffold.sh, why adopt is last, and why a new project must arrive committed.
tags: [projects, ownership, scaffold, phase-2]
resource: src/factory/projects.py
timestamp: 2026-10-14T19:26:32Z
---

# Creating a project, and handing it to the agents

Scaffolding builds the tree. Creation adds what only it knows — the name, the trunk, whether there
is a remote — and then hands the result to the agents. The order is the whole of the design.

## A project must arrive committed

`git init -b main` does **not** create `main`. A branch with no commits is a name git will use when
you first commit and nothing more: `rev-parse main` fails, `rev-parse --abbrev-ref HEAD` says
`HEAD`, and `base_ref` returns "no commits yet".

That is survivable by design — `checks.sh` has a branch for it — but it was not survived: the
oracle exited 1 having printed nothing at all, because `BASE="$(base_ref)"` takes the script down
under `set -e` before the status can be read. Every gate on every new project, silently.

So `scaffold.sh` commits what it writes, and `create` commits what *it* adds — and raises if it
cannot, rather than returning a project it did not finish.

## Adopt is the handover, so it goes last

`_adopt` chowns `.git` to delivery. The API runs as **product**. So anything product still has to
write or commit after that point cannot be done at all.

It used to run before the identity append. The result: `factory.conf` left dirty in a repo product
could no longer commit to, and gate 8 failing the first task of every new project with *"this task
modified paths it does not own: factory.conf"* — blaming the worker for a line the scaffolder
wrote. Hand over once there is nothing left to hand.

## What creation decides, and scaffolding cannot

- `PROJECT_KEY` / `PROJECT_NAME` — the directory does not know its own display name.
- `TRUNK`, and `PUSH_ON_MERGE` from whether `git remote add` succeeded. A remote is optional and
  cannot block: it is a local write, so a wrong URL warns and keeps the scaffold.
- `DELIVERY` — `remote` or `local`. `ralph.sh` reads `${DELIVERY:-remote}` and refuses to finish a
  card with nowhere to deliver it, so a conf that never mentions it means *remote*: the first card
  to pass all twelve gates on a project with no origin exited 1 having done everything right.

Related: [[modules/projects.md]]
