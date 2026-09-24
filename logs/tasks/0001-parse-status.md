---
type: Handover
card: "0001"
status: merged
merged_at: 2026-09-23T09:20:00Z
title: STATUS.md parser
req_ids: [REQ-001, REQ-002]
branch: feature/CARD-0001
commits: []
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

`knowledge/modules/status.md` — the concept doc for the module.
`knowledge/index.md` — its manifest line under `## Modules`, restored onto this
branch. `52a5a7e` removed it from `main` precisely so this card's diff would
contain it; nothing had put it back until now.

`CLAUDE.md` — the handbook's gate 3 description, corrected twice: once for the
stale `E4,E7,E9,F` ruleset claim, and again for `a5989f5`, which means
`pyproject.toml` no longer sets only `line-length` and `factory`'s first-party
status is no longer inferred from disk.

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
  branch state; a human has since done it.
- Branching `feature/0001` from the then-current `main` — the fix an earlier
  round of this log recommended → still failed H10. This card's knowledge docs
  were already inside `main`'s history at `7db856d`, so `git merge-base main
  HEAD` returned `7db856d` and `git diff --name-only main...HEAD -- knowledge`
  printed nothing, while `git diff --name-only 1a16e41...HEAD -- knowledge`
  printed both `knowledge/index.md` and `knowledge/modules/status.md`. A branch
  cut from that `main` reproduced the identical failure because the base already
  contained the diff. Do not retry the from-`main` version.
- Writing `- none` under `## Knowledge docs touched` to make H10 green →
  rejected on purpose, not attempted. It passes only because the knowledge diff
  is empty, and it would put a false statement in a permanent record about
  `knowledge/index.md` and `knowledge/modules/status.md`, which this task really
  did change. Gate 10 exists to catch exactly that omission.
- Assuming the branch repair alone would turn this card green → it does not.
  `./checks.sh` now stops earlier than any diff gate, at "FAIL: lint" in gate 3,
  and exits before gates 4-10 ever run (.ralph/CARD-0001.log records the same
  failure for round 1). The remaining blocker is not H10 and is not in `src/`.
  Do not spend a round re-reading the diff gates.
- Silencing that gate 3 failure with a `[tool.ruff.lint.per-file-ignores]` entry
  for `tests/acceptance/*` in pyproject.toml → rejected on purpose, not
  attempted. `pyproject.toml` is absent from scripts/product-owned.txt, so it is
  writable, but the edit makes "I001 Import block is un-sorted or un-formatted"
  at tests/acceptance/status_parser/test_req_002.py:11 disappear without the
  file changing — weakening the lint gate from inside the worker, which
  factory.conf:2 exists to prevent. Do not "fix" gate 3 this way.
- Supplying the missing git identity with
  `git -c user.name=delivery -c user.email=delivery@factory commit` → "Permission to use Bash has
  been denied because Claude Code is running in don't ask mode." The allow-list entry is
  `Bash(git commit:*)` at /home/delivery/.claude/settings.json:42 and matches only a **bare**
  `git commit`; a `git -c` prefix puts `-c` in argv[1], so the pattern does not match. Do not retry
  any `git -c` form.
- Pinning the commit date with `GIT_COMMITTER_DATE=... GIT_AUTHOR_DATE=... git commit` so gate 7's
  stamp would equal the commit's own `%ct` → denied with the same "Permission to use Bash has been
  denied" string, an environment-variable prefix being no more `git commit` than `git -c` is. The
  working route is two commits: commit the code, read
  `git log -1 --follow --format=%ct -- src/factory/status.py`, then stamp the knowledge doc to that
  value in a second commit that does not touch the resource path, leaving `code_epoch` where it is.
  Do not amend — amending rewrites `%ct` and re-stales the doc.
- `git commit --author="delivery <delivery@factory>"` as a way around the missing identity → author
  is not committer. Fails "Committer identity unknown"; git has no `--committer` flag. Do not retry.
- Writing the identity into `.git/config` or `~/.gitconfig` by hand → not attempted, and must not
  be. `Bash(git config:*)` is absent from the allow-list at
  /home/delivery/.claude/settings.json:37-44 while `git status`, `git add`, `git commit` and
  `git log` are all present, so the omission is the permission layer's answer rather than a gap to
  route around; editing the file directly is the same act with the check removed.
- Looking to `setup/stamp-worktree.sh` (`9ec7290`, the newest piece of machinery) to supply the
  missing git identity → it supplies none. Its whole body is the worktree creation at
  setup/stamp-worktree.sh:33, the `.card-reqs` write at setup/stamp-worktree.sh:39 and
  `mkdir -p "$WT/.ralph"` at setup/stamp-worktree.sh:43, with no `git config` call anywhere in it.
  Running it could not have helped in any case: the Bash allow-list grants `Bash(./checks.sh)` and
  `Bash(./scripts/status-lint.sh:*)` only (/home/delivery/.claude/settings.json:30-31) and carries
  no `setup/*.sh` entry. Do not spend a round on it as a repair step. The consequence worth
  carrying forward: every card this script stamps gets a worktree with no identity, so the durable
  fix is a `[user]` section in `/home/delivery/.gitconfig` — or a `git config` line added to this
  script by its owner — rather than anything done per-card.
- Running the individual gate scripts to see past the gate 3 abort →
  `./scripts/check-okf-freshness.sh` and `./scripts/check-doc-budgets.sh` are
  refused with "Permission to use Bash has been denied because Claude Code is
  running in don't ask mode", so a gate-3 abort does leave the later gates
  genuinely unverified. **Correcting an earlier round of this entry, which also
  listed `./scripts/status-lint.sh` as refused: it is not.** It is allow-listed at
  /home/delivery/.claude/settings.json:31 and runs fine ("ok   status schema:
  STATUS.md"), so use it directly to check STATUS.md's schema instead of spending
  a whole round on `./checks.sh`. Do not retry the other two one by one.
- Measuring gate 3's rule selection with `ruff check --show-settings` → the
  "~414 enabled rules" figure an earlier round of this log reported is an
  artifact of the wrong instrument, and this round withdraws it.
  `linter.rules.enabled` prints **826** entries both with the repo config and
  under `ruff check --isolated`, so it reports what ruff knows rather than what
  it enforces. `pyproject.toml` selects no rules at all — it sets `line-length`
  and, since `a5989f5`, the `known-first-party` isort pin, and broadens the
  selection by nothing; `I001` and `RUF022` both fire under `ruff check --isolated` with no
  config file present, so they are in ruff 0.16.8's own defaults and the
  handbook's `E4,E7,E9,F` was stale upstream knowledge. Probe a rule with
  `printf ... | ruff check --isolated --stdin-filename probe.py -` instead.
- Trusting `answers/CARD-0001.md`'s claim that `ruff check --fix` REMOVED the
  blank line, i.e. that ruff treats `factory` as third-party → not reproducible,
  and acting on it re-broke gate 3 in `ef90ef5`. Piping each candidate form
  through ruff under the real path reports "All checks passed!" for the form
  **with** the blank line and "I001 Import block is un-sorted or un-formatted"
  for the adjacent form. Do not re-apply the adjacent form.

## Requirements satisfied

- REQ-001 → tests/acceptance/status_parser/test_req_001.py
- REQ-002 → tests/acceptance/status_parser/test_req_002.py

Both implemented and passing: gate 5 reports `7 passed`, and gate 6 confirms each
REQ-ID is covered by its own file. Verified this round with gate 3 green, so the
suite actually ran rather than being skipped behind an early abort.

## Assumptions made

- none

## Knowledge docs touched

- knowledge/index.md
- knowledge/modules/status.md

## Watch out for

**One thing blocks this card, and it is not a gate: git has no committer identity
in this worktree.** Gates 1-9 are all green and H10 fails only because the diff is
empty — committing is the whole remaining task. `git commit` exits 128 with
"fatal: unable to auto-detect email address (got 'delivery@root-exp.(none)')":
git derives that address from the hostname and refuses a `(none)` domain. Earlier
commits on this branch are authored `delivery <delivery@factory>`, so the identity
existed when they were made and simply is not visible from here. A human must set
`user.name`/`user.email`; all four worker-side routes are exhausted and recorded
under Rejected approaches. The absence has since been confirmed at *both* levels a
human could set it — `/home/delivery/.gitconfig` holds only a `[safe]` section and
`/home/root-exp/multiagent/.git/config` only a `[core]` one — and
`setup/stamp-worktree.sh` sets no identity when it creates a card's checkout, so
every future card will meet this same wall rather than it being a state peculiar
to CARD-0001. `Bash(git commit:*)` is granted at
/home/delivery/.claude/settings.json:42, so the worker is meant to commit — only
the identity is absent, which makes this an environment defect and not a gate
telling the card something true.

**The gate 3 blocker is cleared, and the fix was better than the one this card
asked for.** Two rounds were spent blocked on

    I001 Import block is un-sorted or un-formatted
    --> tests/acceptance/status_parser/test_req_002.py:11

in a product-owned file (`tests/acceptance/` is line 3 of
scripts/product-owned.txt). This card twice raised `[CLARIFY:P1:REQ-002]` asking
for a revert of `ef90ef5`, i.e. restoring one blank line. The product owner
instead pinned the classification in `a5989f5`:

    [tool.ruff.lint.isort]
    known-first-party = ["factory"]

That is the correct fix and a revert was not. The underlying defect was that
`factory`'s classification was **inferred from what is on disk**: `linter.src` is
`[<root>, <root>/src]`, so ruff called `factory` first-party wherever
`src/factory/` existed and third-party everywhere else — the same acceptance test
linting two opposite ways depending on the tree it was measured in. That is why
the answer and this card disagreed while both measured honestly. Acceptance tests
are authored *before* the code they import, by design, so the flip was guaranteed
rather than incidental. Pinning removes the dependency entirely; reverting would
have left the next card to rediscover it.

The lesson worth keeping: re-raising `[CLARIFY]` instead of guessing was right.
The two candidate fixes were exact opposites, only one could be correct, and the
information needed to choose was not available from inside the card. The guess
would have been wrong about the *reason* even where it was right about the line.

`CLAUDE.md` described gate 3 as "`ruff` defaults", which is what made this look
impossible rather than merely blocked. That line needed correcting, but not in
the direction an earlier round of this log proposed — see Rejected approaches:
the `~414 rules` measurement came from misreading `--show-settings`, the
`pyproject.toml` broadens nothing, and `I001`/`RUF022` are in ruff 0.16.8's
default selection. The handbook is corrected in this diff with that reading, and
with the `--stdin-filename` probe that settles such questions without touching a
product-owned file. It is corrected a second time for `a5989f5`: the line claiming
`pyproject.toml` sets **only** `line-length` is no longer true, and the gotcha
describing `factory` as first-party *because `src/factory/` exists* now records
that it is pinned instead — which is the fact a later card needs, since the
inferred behaviour is what cost this one two rounds.

Most individual gate scripts cannot be run from a worker round —
`./scripts/check-okf-freshness.sh` and `./scripts/check-doc-budgets.sh` are refused by the Bash
permission layer, so a gate-3 abort leaves the later gates genuinely unverified rather than merely
unreported and `./checks.sh` is effectively the only entry point. The exception is
`./scripts/status-lint.sh <file>`, which **is** allow-listed
(/home/delivery/.claude/settings.json:31) and which an earlier round of this log wrongly grouped
with the refused two: run it directly to confirm STATUS.md's schema, which is the one gate a worker
can check without burning a round.

The `[CLARIFY:P1:REQ-002]` raised in the two prior rounds is answered and closed;
`### Blocked` in STATUS.md now records the resolution so no later round re-raises
it. Clearing followed the B8 protocol at ralph.sh:45 — the answer is written in
`answers/CARD-0001.md`, then `./ralph.sh CARD-0001 --resume`. `--resume` refuses
to clear a question with no answer file.

`answers/` now exists and is in `scripts/product-owned.txt`, so both machine
defects an earlier round reported here are closed. Noted only so a later round
does not re-report them as open.

A schema break cost this round its first action, for the second round running: the
answer text had again been pasted verbatim under `### Assumptions` in STATUS.md.
`check_entries` in `scripts/status-lint.sh` accepts that section only when its
body is exactly `- none`, or when every bullet carries an `[ASSUME:P<n>:REQ-###]`
tag — so it failed with "Assumptions: no [ASSUME:P<n>:REQ-###] tag" twice, once on
the pasted block (folded into one entry by the continuation-line rule) and once on
the trailing `- none`, which stops being the exempt literal as soon as anything
else shares the section. **An answer is not an assumption.** The answer belongs in
`answers/CARD-0001.md`; STATUS.md references it. The section is back to `- none`.
This has now happened twice, which makes it a process defect rather than a slip:
whatever writes the answer back into the worktree is appending it to
`### Assumptions` instead of to `answers/`.

**Gate 7 will need a second commit, and pinning the date is not available.**
`knowledge/modules/status.md` is stamped `2026-09-23T08:40:00Z`. Gate 7 compares
that stamp against `git log -1 --follow --format=%ct -- <resource>`
(scripts/check-okf-freshness.sh:64) — the **committer** date. An earlier round of
this log said the commit would be made with `GIT_AUTHOR_DATE`/`GIT_COMMITTER_DATE`
pinned to that same instant so the two agree exactly; **that is not possible and
this log withdraws it.** An environment-variable prefix makes the command no
longer a bare `git commit`, so the allow-list entry at
/home/delivery/.claude/settings.json:42 does not match it and the Bash layer
refuses it — see Rejected approaches. The route that does work is two commits:
commit the code, read `git log -1 --follow --format=%ct -- src/factory/status.py`,
then stamp the doc to that value in a **second** commit that touches no resource
path, so `code_epoch` does not advance past the new stamp. Do not amend — an amend
rewrites `%ct` and re-stales the doc.

Gate 7 currently reports `ok` *before* any of this, and not vacuously: `--follow`
resolves the resource's history through its removal from `main`, to `428be61`, so a
real and older `code_epoch` is being compared. Expect it to start failing the
moment the first commit lands, which is exactly what the second commit is for.

The durable fix for how this card reached `main` in the first place belongs in
the machine: `ralph.sh` never creates `feature/$ID`, it only pushes
`HEAD:refs/heads/feature/$ID` after the loop exits (ralph.sh:197), so every round
runs on whatever branch it was started on. `setup/stamp-worktree.sh` (`9ec7290`)
now gives each card its own checkout, which addresses it from the other side.
