# STATUS.md

Working memory for one card, across fresh contexts. **Written continuously, not at the end** — a
round that hits the context cap should cost almost nothing, and it only does if this file is
already current.

Linted by `scripts/status-lint.sh` before every round.

### Card
CARD-0001 · REQ-001 REQ-002

### Done
<!-- every item needs a 7+ char commit SHA -->
- 3 items completed (trimmed)
- [ ] logs/tasks/0001-parse-status.md + its line in logs/tasks/index.md. Written and kept current;
  still uncommitted, because gate 10 is red — see Blocked.

**Correction to the previous round's reading:** this card's product work is not uncommitted. It
landed on `main` in `7db856d` ("The oracle could silently stop being an oracle"), bundled together
with machine changes (checks.sh, ralph.sh, scripts/lib.sh, setup/, demo/). That single fact is what
invalidates the fix this file prescribed last round — see Rejected approaches.

### Remaining
- [x] implement src/factory/status.py so both acceptance tests pass
- [x] create logs/tasks/0001-parse-status.md
- [x] add the 0001 line to logs/tasks/index.md
- [ ] commit once gate 10 is green — **blocked: H10 cannot pass from `main`, see below**

### Rejected approaches
<!-- NEVER trimmed, under any circumstance. Every entry must name an OBSERVABLE failure:
     a test name, a file:line, or an error string. "didn't work" fails the lint.
     Losing this section costs the next round the same tokens all over again. -->
- Declaring `__all__` in readable order (`MissingSection` first) → gate 3 fails with
  "RUF022 `__all__` is not sorted" at src/factory/status.py:20. Ruff wants isort order:
  constants, then classes, then functions. Do not reorder it back.
- Repairing the git environment myself with
  `git config --global --add safe.directory /home/root-exp/multiagent` → refused by the
  Bash permission layer: "Permission to use Bash has been denied because Claude Code is
  running in don't ask mode." Confirms the [ENV:P2] note below — `git config` is not
  reachable by the worker. Do not retry; only the human can set this.
- Creating the task's own branch so gate 8 and H10 have a real diff →
  "Permission to use Bash with command git checkout -b feature/0001 has been denied."
  `Bash(git checkout:*)` is a deliberate deny rule at setup/20-claude-config.sh:100, not an
  oversight — the session is not allowed to leave the branch it was stamped on. Do not retry;
  the branch must exist before `./ralph.sh 0001` starts.
- Branching `feature/0001` from the *current* `main` — the fix this file prescribed last round →
  still fails H10, and this round verified why. The card's knowledge docs are already inside
  `main`'s history at `7db856d`, so `git merge-base main HEAD` is `7db856d` itself and
  `git diff --name-only main...HEAD -- knowledge` prints nothing, while
  `git diff --name-only 1a16e41...HEAD -- knowledge` prints both
  `knowledge/index.md` and `knowledge/modules/status.md`. Branching from `main` now reproduces the
  identical failure, because the base already contains the diff. The branch must be based at
  `1a16e41`, the commit *before* `7db856d`. Do not retry the from-`main` version.
- Writing `- none` under `## Knowledge docs touched` to make H10 green → rejected on purpose,
  not attempted. It passes only because "git diff main...HEAD" is empty, and it would put a
  false statement in a permanent record about knowledge/index.md and knowledge/modules/status.md,
  which this task really did change. Gate 10 exists to catch exactly that kind of plausible
  omission. Do not "fix" H10 this way.

### Assumptions
<!-- each entry carries [ASSUME:P2:REQ-###]. Unacknowledged assumptions block the merge. -->
- none

### Blocked
- RESOLVED by the human: `safe.directory` is set for `delivery`, writes under `logs/tasks/`
  now succeed, and both are confirmed working this round — the task log and the index line
  were written, and `git log`/`git diff` run fine.
- RESOLVED in the machine: base_ref() now returns 2 when git itself is broken and checks.sh
  aborts on it (scripts/lib.sh:108, checks.sh:42), so a broken git can no longer masquerade
  as "fresh repo, no commits yet". That closes half of the old [ENV:P2].
<!-- [CLARIFY:P1:REQ-###] here stops the loop immediately. Stopping is free; guessing is not. -->
**All product work for this card is done and every gate but one is green:** mypy 2 files,
ruff clean, 17 unit passed, 7 acceptance passed, REQ-001 and REQ-002 covered, gate 7 ok,
gate 9 ok, and gate 10's H1/H3/H5/H6/H7/H8/H11/H12/H13/H15/H17/H18 all ok — including
"H11 2 rejected approach(es) carried forward from STATUS.md". One failure remains, below.
It is not fixable by the worker, and this round deliberately did not commit.

- [ENV:P1] **This worktree is on `main`, so the oracle's diff-based gates are vacuous and
  H10 cannot be satisfied honestly.** `base_ref()` hardcodes `main` (scripts/lib.sh:94), so
  with HEAD on `main` every `git diff main...HEAD` is empty. Two consequences:
  1. Gate 8 prints "ok no forbidden path modified" without checking anything, and H14 and the
     H17/9b/9c/9d ratchets compare against an empty diff. checks.sh:146 is the guard that is
     not guarding.
  2. H10 compares `## Knowledge docs touched` against `git diff main...HEAD -- knowledge`,
     which is empty, and fails:
     "FAIL: [H10] '## Knowledge docs touched' lists knowledge/index.md but this task's diff
     does not touch it" (and the same for knowledge/modules/status.md).
  `ralph.sh` never creates the branch — it only pushes `HEAD:refs/heads/feature/$ID` after the
  loop exits (ralph.sh:197) — and the worker cannot create it either, because
  `Bash(git checkout:*)` is denied at setup/20-claude-config.sh:100. **No commit the worker can
  make changes this**: on `main`, base *is* HEAD, so nothing committed here can make
  `main...HEAD` non-empty. The only lever left inside the worker's reach is the content of
  `## Knowledge docs touched`, and the only value that passes is a false one.
- [ENV:P1] **The card's product work was merged to `main` without gate 10 ever going green.**
  `7db856d` carries src/factory/status.py, tests/unit/test_status.py, knowledge/index.md and
  knowledge/modules/status.md alongside machine files. That is the card's output sitting in the
  trunk while its own merge gate is red, and it is also what makes the fix harder now than it
  was last round: the diff H10 wants to see is already behind the base.
  **Human fix, corrected:** base the branch *before* that commit, not on current `main` —
  `git checkout -b feature/0001 1a16e41`, re-apply this card's four product files as the card's
  own commit (leaving the machine changes on `main`), then `./ralph.sh 0001`. `merge-base` is
  then `1a16e41`, `git diff main...HEAD -- knowledge` lists both docs, and the task log as
  written is already correct. The durable fix is in the machine, not the card: `ralph.sh` should
  create `feature/$ID` at loop start instead of only pushing `HEAD:` at the end (ralph.sh:197),
  which is what let product work land on `main` in the first place. Both are outside
  `scripts/`/`ralph.sh` write permission, so neither is a worker change.
- [ENV:P2] `knowledge/modules/status.md` carries `timestamp: 2026-09-23T08:00:00Z`, which is
  ahead of both the wall clock and `7db856d`'s commit time (2026-09-23T07:37:01Z). Gate 7 passes
  on it, but it passes because the stamp is in the future, not because it was bumped. Left
  unbumped deliberately this round: the edit cannot be committed while gate 10 is red, and the
  branch surgery above will rewrite that file's commit anyway. Bump it to the real commit time
  on the round that finally commits.

### Next single action
Human: `git checkout -b feature/0001 1a16e41`, re-apply this card's four product files from `7db856d` as the card's own commit, then `./ralph.sh 0001` — branching from current `main` does not work, see Rejected approaches.
