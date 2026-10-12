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
- Python ≥3.12, type hints on public functions, line length 100. Gate 3 runs `ruff` with the
  repo `pyproject.toml`, which sets `line-length` and an isort `known-first-party` pin and nothing
  else — the rule *selection* is therefore ruff's own default, but on ruff 0.16.8 that default is
  wider than the `E4,E7,E9,F` this handbook used to
  claim: `ruff check --isolated` (no config at all) still fires `I001` and `RUF022`. Expect isort
  and `RUF` rules. Do **not** measure the selection with `ruff check --show-settings` — its
  `linter.rules.enabled` list prints 826 entries with and without the `pyproject.toml`, so it
  reports what ruff knows, not what it enforces. Probe a rule instead:
  `printf '<snippet>' | ruff check --isolated --stdin-filename f.py -`.

## Gotchas

- `checks.sh` runs the **full** acceptance suite every round, not just your card's requirements.
  A failure in a requirement you do not own means you broke it.
- `.card-reqs` lists the REQ-IDs your card claims. It is stamped for you; do not edit it.
- Gate 7 fails any `knowledge/` doc whose `timestamp:` predates the last commit touching its
  `resource:` path. Bump the timestamp when you change the code it describes. The trap: it reads
  **committed** history, so a doc and its code in one commit means the doc is stamped seconds
  before the commit that contains it, and it is stale the moment it lands — the gate passes before
  you commit and fails after. A future stamp is refused too (it would exempt the doc for as long as
  it stands). Pin the commit to the stamp instead, and re-run the gate *after* committing:
  `S=$(date -u +%Y-%m-%dT%H:%M:%SZ)`, write `timestamp: $S`, then `GIT_AUTHOR_DATE=$S
  GIT_COMMITTER_DATE=$S git commit`. Equal timestamps pass. Bump **every** doc whose `resource:` is
  the file you touched, not only the one you edited — the others go stale on the same commit.
- Gate 9a fails any `knowledge/` file over 800 tokens with *split this into two concepts*.
- A `Module` doc needs a real `resource:` path. `Term`, `Constraint`, `Decision` and `Runbook`
  docs must not have one — gate 7 would fail on a resource that does not exist.
- Gate 3 lints `tests/acceptance/` too, which you may not edit. `factory` is **first-party**, so
  isort wants it in its own block below the third-party one. That is now pinned by
  `known-first-party = ["factory"]` in `pyproject.toml` (`a5989f5`) and no longer inferred. It used
  to be inferred from disk — `linter.src` is `[<root>, <root>/src]`, so ruff called `factory`
  first-party only where `src/factory/` existed and third-party everywhere else, which made the
  *same* acceptance test lint two opposite ways. Acceptance tests are written before the code they
  import, so that flip was guaranteed. Verify before believing either way:
  `ruff check --select I --stdin-filename <the-real-path> -` reads the path, so piping
  a candidate import block through it tells you the answer for that file without editing it.
  A non-conformant acceptance test can only be fixed by the product owner — report it and stop;
  editing pyproject.toml to silence the rule is weakening a gate.
- Most gate scripts under `scripts/` are refused by the Bash permission layer, so an early gate
  failure leaves every later gate genuinely unverified — `./checks.sh` is the entry point. The
  exception is `./scripts/status-lint.sh <file>`, which **is** allowed: run it directly to confirm
  STATUS.md's schema rather than spending a round discovering the break.
- `### Assumptions` in STATUS.md passes only if its body is exactly `- none` or **every** bullet
  carries an `[ASSUME:P<n>:REQ-###]` tag. A `- none` sharing the section with anything else stops
  being the exempt literal and fails too. An answer to a `[CLARIFY]` is not an assumption: it
  belongs in `answers/<card>.md` and is referenced from STATUS.md, never pasted into it.
