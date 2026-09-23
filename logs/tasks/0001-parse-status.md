---
type: Handover
card: "0001"
title: STATUS.md parser
req_ids: [REQ-001, REQ-002]
branch: main
commits: [7db856d]
status: blocked
---

## What changed

`src/factory/status.py` — a structural reader for `STATUS.md`, the one file that
crosses between fresh agent sessions. Public surface is `parse_status(path) ->
dict[str, list[str]]`, the `MissingSection` exception, and `REQUIRED_SECTIONS`.
`parse_status` maps every `### ` heading, prefix removed, to its body lines with
blank lines and HTML comments stripped; `MissingSection` names every absent
required section rather than the first.

`tests/unit/test_status.py` — 17 unit tests covering comment spans that open and
close on one line, spans that wrap, a `### ` heading *inside* a comment (must not
count as present), repeated headings extending rather than replacing a section,
lines above the first heading, and the multi-section error message.

## Why this approach

The noise rules are transcribed from `strip_noise()` in `scripts/status-lint.sh`
rather than invented. The lint decides what counts as empty on the way *into* the
file; a reader with its own definition would accept files the lint rejects, or
drop lines the lint counted. `REQUIRED_SECTIONS` is likewise a copy of `SECTIONS`
in that script — it is product-owned and not importable from Python, so the
duplication stands and both move together.

Validation is deferred to one pass at the end: REQ-002 requires the error to name
*every* missing section, and a check raising on the first absent heading could
only ever name one, costing the loop a round per section.

## Rejected approaches

- Declaring `__all__` in readable order (`MissingSection` first) → gate 3 fails
  with "RUF022 `__all__` is not sorted" at src/factory/status.py:20. Ruff wants
  isort order: constants, then classes, then functions. Do not reorder it back.
- Repairing the git environment from inside the session with
  `git config --global --add safe.directory /home/root-exp/multiagent` → refused
  by the Bash permission layer: "Permission to use Bash has been denied because
  Claude Code is running in don't ask mode." Only the human can set this; it has
  since been set. Do not retry from a worker round.
- Creating the task's own branch so the oracle has something to diff against →
  "Permission to use Bash with command git checkout -b feature/0001 has been
  denied." `Bash(git checkout:*)` is a deliberate deny rule
  (setup/20-claude-config.sh:100), not an oversight. The worker cannot fix the
  branch state; see `## Watch out for`.
- Branching `feature/0001` from the current `main` — the fix an earlier round of
  this log recommended → still fails H10. This card's knowledge docs are already
  inside `main`'s history at `7db856d`, so `git merge-base main HEAD` returns
  `7db856d` and `git diff --name-only main...HEAD -- knowledge` prints nothing,
  while `git diff --name-only 1a16e41...HEAD -- knowledge` prints both
  `knowledge/index.md` and `knowledge/modules/status.md`. A branch cut from
  `main` reproduces the identical failure because the base already contains the
  diff. The branch has to be based at `1a16e41`. Do not retry the from-`main`
  version.

## Requirements satisfied

- REQ-001 → tests/acceptance/status_parser/test_req_001.py
- REQ-002 → tests/acceptance/status_parser/test_req_002.py

## Assumptions made

- none

## Knowledge docs touched

- knowledge/index.md
- knowledge/modules/status.md

## Watch out for

**This worktree is checked out on `main`, and the oracle's diff-based gates are
vacuous because of it.** `base_ref()` hardcodes `main`, so with HEAD on `main`
every `git diff main...HEAD` is empty and gate 8 (path guard), H10, H14 and the
H17 index ratchet all pass against a repository that has commits. `ralph.sh`
never creates `feature/0001` — it only pushes `HEAD:refs/heads/feature/$ID`
after the loop exits (ralph.sh:197), so nothing in the loop ever moves off
`main`.

The concrete bite is H10: it compares `## Knowledge docs touched` against
`git diff main...HEAD -- knowledge`, which is empty here. Listing the two
knowledge docs this task really changed fails the gate; writing `- none` passes
it by putting a falsehood in a permanent record. This log lists them truthfully
and the gate is red. Nothing the worker can commit changes that, either: on
`main`, the base *is* `HEAD`, so no commit makes `main...HEAD` non-empty.

**This card's product work reached `main` without that gate ever passing.**
`7db856d` carries `src/factory/status.py`, `tests/unit/test_status.py`,
`knowledge/index.md` and `knowledge/modules/status.md` bundled with machine
files (checks.sh, ralph.sh, scripts/lib.sh, setup/, demo/). Two things follow.
The card's output is in the trunk while its own merge gate is red — the thing
the oracle exists to prevent. And the repair is now narrower than simply cutting
a branch, because the diff H10 wants to see sits *behind* the base: a branch cut
from today's `main` has `7db856d` as its merge-base and shows an empty knowledge
diff. It must be based at `1a16e41`, the commit before, with this card's four
product files re-applied as the card's own commit and the machine changes left
on `main`.

The durable fix belongs in the machine rather than in this card: `ralph.sh`
never creates `feature/$ID`, it only pushes `HEAD:refs/heads/feature/$ID` after
the loop exits (ralph.sh:197), so every round runs on whatever branch it was
started on. That is what let product work land on `main`. `ralph.sh`,
`scripts/` and `checks.sh` are all outside a worker's write permission, so this
is a human change by design, not an omission from this task.

`knowledge/modules/status.md` carries `timestamp: 2026-09-23T08:00:00Z`, which is
ahead of both the wall clock and `7db856d`'s own commit time
(2026-09-23T07:37:01Z). Gate 7 passes on that, but it passes because the stamp is
in the future rather than because it was bumped. It is deliberately left alone
here — the edit cannot be committed while gate 10 is red, and the branch repair
above rewrites that file's commit anyway. Bump it to the real commit time on the
round that commits.
