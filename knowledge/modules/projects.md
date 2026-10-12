---
type: Module
title: The project layer
description: A project is a directory with a factory.conf; discovery reads the disk, never a registry.
tags: [projects, board, api, phase-2]
resource: src/factory/projects.py
timestamp: 2026-10-12T09:11:59Z
---

# The project layer

`factory.projects` answers two questions: *which projects exist* and *make me another one*.

## A project is a directory with a `factory.conf`

There is **no registry file**. Nothing lists which projects are real, because a list is a second
source of truth whose only possible contribution is a disagreement with the disk.

- Scaffold a repo by hand with `setup/scaffold.sh` and it appears on the board. Nobody registers it.
- Delete the directory and the project is gone. That is the whole deregistration procedure.
- The board cannot show a project that is not there, so there is nothing to reconcile.

## Surface

```python
from factory import projects

projects.discover(self_repo, root)   # every project; the factory itself first
projects.resolve("acme-web", repo)   # id -> Path, by lookup
projects.create("Acme Web", self_repo=repo, kind="python")
```

`projects_root()` is `$FACTORY_PROJECTS`, else `~/.factory/projects`. The factory's own repo is
**not** under it — it is the thing doing the scanning — so `discover()` lists it explicitly rather
than finding it. Symlinking it into its own projects directory would be a cleverness with a loop.

## Identity lives in `factory.conf`

`PROJECT_KEY` and `PROJECT_NAME` sit beside the gate commands, because that file is already the one
per-project file and already product-owned. Absent — every repo scaffolded before this module — both
are derived from the directory name, so an old project is unnamed by its author, never invisible.

The factory declares its own `PROJECT_KEY="FAC"` the same way. A special case in the code for "the
factory itself" is a branch that only the factory ever exercises.

## `resolve()` looks up; it never joins

`?project=` is matched against discovered ids and **never used to build a path**, so traversal has
nothing to traverse. The moment it becomes `root / project_id` it is a path-traversal bug wearing a
helpful API.

## `create()` shells out to `setup/scaffold.sh`

The same script a human runs by hand, not a Python copy of it. Two implementations of one structure
drift, and the one that drifts is the one with no test watching it. Consequences:

- `NAME_RE` is narrower than the filesystem allows: the name becomes both a directory and an
  argument. `subprocess.run` gets a fixed argv and no shell.
- The new repo is owned by whoever runs the API — `product`. **An agent cannot work in it until
  `setup/10-ownership.sh` has run there as root.** Creating a project is not the same as staffing
  one.

- `remote` is optional and cannot block: `git remote add` is a local write, so a wrong or
  not-yet-created URL warns and keeps the scaffold. None means `PUSH_ON_MERGE=0` — merge on disk.

- Two projects sharing a key or name means factory.conf was copied between them.
  `discover()` flags every one involved — it happened twice, and a note did not stop the second.

Related: [[terms/factory-vocabulary.md]]
