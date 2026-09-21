# CLAUDE.md — repo handbook

Agent factory. Python. Read `constitution.md` first — it is binding.

## What this repo is

The factory itself (shell, hand-built, human-owned) plus the Python tooling it builds for its own
later phases. `src/factory/` is the product.

## Commands

```bash
./checks.sh              # the oracle. Exit 0 means mergeable. Run this, not the tools directly
./ralph.sh <card-id>     # the loop for one card
ruff check src tests     # lint
mypy src                 # typecheck
pytest tests/unit -q     # unit
pytest tests/acceptance  # acceptance — you may RUN these, never EDIT them
```

Gate commands live in `factory.conf`, not in `checks.sh`. That is how one oracle serves every
project: the script is fixed, its inputs vary.

## Layout

| Path | Holds | You may write? |
|---|---|---|
| `src/`, `tests/unit/` | the product | **yes** |
| `knowledge/` | technical docs, for agents. ≤800 tok/file | **yes** |
| `logs/tasks/` | per-task record: what happened, what was rejected | **yes** |
| `STATUS.md` | this card's memory between rounds | **yes** |
| `requirements/`, `tasks/`, `tests/acceptance/` | the ask and the criteria | **no** |
| `checks.sh`, `ralph.sh`, `factory.conf`, `scripts/`, `lib/`, `hooks/` | the machine | **no** |
| `docs/`, `logs/product/` | product-facing, for humans | **no** |

`scripts/product-owned.txt` is the authoritative list. Gate 8 derives its guard from it.

## Conventions

- **Requirements** are `REQ-###`, globally unique, never reused, EARS-phrased:
  *WHEN `<trigger>` THE SYSTEM SHALL `<observable behaviour>`*.
- **Tasks** are `tasks/<story-slug>/<NNNN>-<task-slug>.md`. `NNNN` is a global 4-digit counter.
- **Task logs** mirror the task: `logs/tasks/<NNNN>-<task-slug>.md`.
- **Acceptance tests** are `tests/acceptance/<story_slug>/test_req_<nnn>.py` — one file per REQ-ID,
  one test function per acceptance criterion, the requirement quoted verbatim in the docstring.
- **Unit tests** are `tests/unit/test_<module>.py`. Yours, freely editable.
- Python ≥3.12, type hints on public functions, `ruff` defaults, line length 100.

## Gotchas

- `checks.sh` runs the **full** acceptance suite every round, not just your card's requirements.
  A failure in a requirement you do not own means you broke it.
- `.card-reqs` lists the REQ-IDs your card claims. It is stamped for you; do not edit it.
- Gate 7 fails any `knowledge/` doc whose `timestamp:` predates the last commit touching its
  `resource:` path. Bump the timestamp when you change the code it describes.
- Gate 9a fails any `knowledge/` file over 800 tokens with *split this into two concepts*.
- A `Module` doc needs a real `resource:` path. `Term`, `Constraint`, `Decision` and `Runbook`
  docs must not have one — gate 7 would fail on a resource that does not exist.
