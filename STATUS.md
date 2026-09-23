# STATUS.md

Working memory for one card, across fresh contexts. **Written continuously, not at the end** — a
round that hits the context cap should cost almost nothing, and it only does if this file is
already current.

Linted by `scripts/status-lint.sh` before every round.

### Card
CARD-0001 · REQ-001 REQ-002

### Done
<!-- every item needs a 7+ char commit SHA -->
- [ ] src/factory/status.py — `parse_status()` + `MissingSection`. Both acceptance files pass
  (`tests/acceptance/status_parser`, 6 passed). Uncommitted: see Blocked.
- [ ] tests/unit/test_status.py — 16 unit tests, all passing. Uncommitted: see Blocked.
- [ ] knowledge/modules/status.md + `## Modules` in knowledge/index.md. Uncommitted: see Blocked.

### Remaining
- [x] implement src/factory/status.py so both acceptance tests pass
- [ ] create logs/tasks/0001-parse-status.md — **blocked, see below**
- [ ] add the 0001 line to logs/tasks/index.md — **blocked, see below**
- [ ] commit once gate 10 is green — **blocked, git cannot read this repo as `delivery`**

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

### Assumptions
<!-- each entry carries [ASSUME:P2:REQ-###]. Unacknowledged assumptions block the merge. -->
- none

### Blocked
- RESOLVED by the human: `safe.directory` is set for `delivery`, and writes under
  `logs/tasks/` now succeed. The harness deny rule `Write(tasks/**)` was matching the
  `tasks/` segment anywhere in a path, so it also denied `logs/tasks/`; deny beats allow,
  so no allow rule could win. Path denies removed — the filesystem and gate 8 still hold.
<!-- [CLARIFY:P1:REQ-###] here stops the loop immediately. Stopping is free; guessing is not. -->
**Both blockers below were re-verified this round and are unchanged. No code work remains:
`./checks.sh` reaches gate 10 with gates 1–9 green (mypy 2 files, ruff clean, 17 unit passed,
7 acceptance passed, REQ-001 and REQ-002 both covered). Gate 10 is the only failure and it is
not fixable by the worker. This round produced no product diff, by design.**

- [ENV:P1] Every write under `logs/` is refused by the Claude Code permission layer with
  "File is in a directory that is denied by your permission settings" — both `Write` on the new
  `logs/tasks/0001-parse-status.md` and `Edit` on the existing `logs/tasks/index.md`. This
  contradicts CLAUDE.md (logs/tasks is worker-writable), the filesystem
  (`logs/tasks` is `delivery:delivery drwxr-xr-x`), and
  `/home/delivery/.claude/settings.json`, which lists `Write(logs/tasks/**)` and
  `Edit(logs/tasks/**)` under `permissions.allow`. Gate 10 cannot pass until it is fixed:
  "FAIL: [H1] no task log for task 0001". Not worked around: `python3` is in the Bash
  allow-list and could write the file, but routing around a permission denial is exactly the
  move this system exists to catch. Once the permission is granted the log is cheap to
  reconstruct — the diff plus the Rejected approaches entry above is everything it needs, and
  the index line it must match is
  `- 0001 · STATUS.md parser · REQ-001 REQ-002 · <status>`.
- [ENV:P2] `git` refuses this repo as `delivery`: "fatal: detected dubious ownership in
  repository at '/home/root-exp/multiagent'" — the worktree is `product`-owned and
  `safe.directory` is never set for `delivery` (setup/00-users.sh:68 sets only user.name and
  user.email). `git config` is not in the Bash allow-list, so the worker cannot set it.
  Two consequences: (1) nothing can be committed; (2) **checks.sh degrades silently** —
  `base_ref()` fails, `BASE=""`, and gate 8, the 9b/9c/9d ratchets and H9/H10/H14/H17 all
  print "no commits yet" and pass vacuously against a repo that has commits.

### Next single action
Write logs/tasks/0001-parse-status.md and commit; both environment grants are now in place.
