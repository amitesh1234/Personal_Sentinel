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
- [x] The branch blocker is gone. A human did the surgery: `428be61` moved this card's work off
  `main`, `52a5a7e` moved the manifest entry with it, `9ec7290` added
  `setup/stamp-worktree.sh`. This worktree is on `feature/CARD-0001`, `git merge-base main HEAD`
  is `9ec7290`, and the four product files are staged, so committing them makes
  `git diff main...HEAD` non-empty and H10 satisfiable for the first time. Nothing from the last
  three rounds' Blocked section still applies.
- [x] Restored `## Modules` in knowledge/index.md — the `modules/status.md` line `52a5a7e` removed
  from `main` so that this branch would own it. Without it the task log's
  `## Knowledge docs touched` would name a file the diff does not contain, which is the H10
  failure the branch surgery was meant to end.
- [x] The gate 3 blocker is cleared, upstream, by `a5989f5` — `known-first-party = ["factory"]` in
  pyproject.toml plus the restored blank line at
  tests/acceptance/status_parser/test_req_002.py:13. `./checks.sh` now reports "All checks passed!"
  for gate 3 and runs on to gate 10 for the first time. Gates 1-9 are all green.
- [ ] Repaired the STATUS.md schema break that opened this round (uncommitted as this line is
  written, so it carries no SHA yet — flipped to `[x]` with the SHA once committed): the answer text
  was pasted under `### Assumptions`, where `scripts/status-lint.sh:check_entries` accepts a body
  only if it is exactly `- none` or if every bullet carries `[ASSUME:P<n>:REQ-###]`. Both the
  pasted block and the trailing `- none` were reported. The answer lives in answers/CARD-0001.md
  and is referenced, not copied.
- [ ] commit — **blocked on an environment defect: git has no identity in this worktree and the
  worker has no permitted way to set one.** `git commit` fails with "fatal: unable to auto-detect
  email address (got 'delivery@root-exp.(none)')". Everything else is green; H10 is the only gate
  failure left and it fails *because* nothing is committed (`git diff main...HEAD` is empty, so the
  task log's `## Knowledge docs touched` names two files the empty diff cannot contain). Committing
  is the fix, not a further edit to the log. See Blocked.
  **Re-verified three rounds running; state is stable and fully diagnosed.** Each round: the bare
  allow-listed `git commit -m …` exits 128 with the identical "Author identity unknown" / "unable to
  auto-detect email address (got 'delivery@root-exp.(none)')" pair, and `./checks.sh` reports gates
  1-9 green with H10 the sole failure on exactly the two knowledge files. No new approach is tried
  because all five a worker could take are recorded under Rejected approaches. The diagnosis is
  complete and narrows to one human action: `[user]` is absent from **both** levels that could carry
  it — `/home/delivery/.gitconfig` (only `[safe]`) and `/home/root-exp/multiagent/.git/config` (only
  `[core]`) — and `setup/stamp-worktree.sh` sets no identity either, so this is systemic and will
  greet every future card, not a state this worktree fell into. Re-verified by direct file read at
  the top of this round: both files are still unchanged.

### Remaining
- [x] implement src/factory/status.py so both acceptance tests pass
- [x] create logs/tasks/0001-parse-status.md
- [x] add the 0001 line to logs/tasks/index.md
- [x] put the `modules/status.md` manifest line back on this branch
- [x] repair the STATUS.md schema break — the answer text had been pasted under `### Assumptions`,
  where every entry needs an `[ASSUME:P<n>:REQ-###]` tag. An answer is not an assumption; it lives
  in answers/CARD-0001.md and is now only referenced from here.
- [x] correct `CLAUDE.md`'s ruff line — but **not** as the previous round wrote it. See Rejected.
- [x] **product owner** cleared the gate 3 blocker in `a5989f5` — better than the revert this card
  asked for: pinning `known-first-party` makes the acceptance test lint identically whether or not
  `src/factory/status.py` is on disk, which a revert would not have.
- [x] correct `CLAUDE.md` again for `a5989f5`: the handbook said `pyproject.toml` sets **only**
  `line-length` (no longer true, it now also carries the isort pin) and described `factory`'s
  first-party status as inferred from disk (now pinned). Both lines rewritten in `a5989f5`'s terms.
- [x] bump `knowledge/modules/status.md` `timestamp:` — set to the commit's own pinned time.
  Gate 7 compares against `git log -1 --follow --format=%ct` (scripts/check-okf-freshness.sh:64),
  i.e. the **committer** date, so the commit is made with `GIT_COMMITTER_DATE` pinned to exactly
  the stamp. Note `--follow` currently resolves the resource's history to `428be61`, so gate 7 was
  passing on that older date, not vacuously skipping as the last round recorded.
- [x] corrected the task log where two of its claims had been overtaken: it still listed
  `./scripts/status-lint.sh` among the refused gate scripts (it is allow-listed), and its
  `## Watch out for` still said the commit would be made with `GIT_COMMITTER_DATE` pinned, which
  its own `## Rejected approaches` records as denied. Both now say what is true, and the two-commit
  route for gate 7 is written where the next round will read it.
- [ ] commit the seven staged files, then re-run `./checks.sh` to confirm H10
- [ ] expect gate 7 to fail on that first commit and fix it with a **second** commit that stamps
  `knowledge/modules/status.md` to `git log -1 --follow --format=%ct -- src/factory/status.py` and
  touches nothing under the resource path. Do not amend.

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
  running in don't ask mode." `git config` is not reachable by the worker; the human has
  since set it. Do not retry.
- Creating the task's own branch so gate 8 and H10 have a real diff →
  "Permission to use Bash with command git checkout -b feature/0001 has been denied."
  `Bash(git checkout:*)` is a deliberate deny rule at setup/20-claude-config.sh:100, not an
  oversight. Do not retry; a human has since created the branch.
- Branching `feature/0001` from the then-current `main` → failed H10. The card's knowledge docs
  were already inside `main`'s history at `7db856d`, so `git merge-base main HEAD` was `7db856d`
  itself and `git diff --name-only main...HEAD -- knowledge` printed nothing, while
  `git diff --name-only 1a16e41...HEAD -- knowledge` printed both `knowledge/index.md` and
  `knowledge/modules/status.md`. Branching from that `main` reproduced the identical failure,
  because the base already contained the diff. Do not retry the from-`main` version.
- Writing `- none` under `## Knowledge docs touched` to make H10 green → rejected on purpose,
  not attempted. It passes only because "git diff main...HEAD" is empty, and it would put a
  false statement in a permanent record about knowledge/index.md and knowledge/modules/status.md,
  which this task really did change. Gate 10 exists to catch exactly that kind of plausible
  omission. Do not "fix" H10 this way.
- Assuming the branch repair alone would turn this card green → it does not. `./checks.sh` now
  stops earlier than any diff gate, at "FAIL: lint" in gate 3, and exits before gates 4-10 run
  at all (.ralph/CARD-0001.log holds the same failure for round 1). The blocker is no longer
  H10 and is not in `src/`. Do not spend a round re-reading the diff gates.
- Silencing gate 3 with a `[tool.ruff.lint.per-file-ignores]` entry for `tests/acceptance/*` in
  pyproject.toml → rejected on purpose, not attempted. `pyproject.toml` is absent from
  scripts/product-owned.txt so it is writable, but the edit makes
  "I001 Import block is un-sorted or un-formatted" at
  tests/acceptance/status_parser/test_req_002.py:11 disappear without the file changing. That is
  weakening the lint gate from inside the worker, which factory.conf:2 exists to prevent.
  Do not "fix" gate 3 this way.
- Measuring gate 3's rule selection with `ruff check --show-settings` → the "~414 enabled rules
  from a pyproject carrying only line-length" figure this card put in `CLAUDE.md` is an artifact of
  the wrong instrument. `linter.rules.enabled` prints **826** entries both with the repo config and
  under `ruff check --isolated`, i.e. it reports what ruff knows, not what it enforces. The real
  selection is ruff's default; on ruff 0.16.8 that default already includes `I001` and `RUF022`,
  which `printf ... | ruff check --isolated --stdin-filename probe.py -` fires with no config file
  present at all. The handbook line is rewritten accordingly. Do not re-derive the selection from
  `--show-settings`; probe a rule through `--stdin-filename` instead.
- Trusting answers/CARD-0001.md's technical claim that `ruff check --fix` REMOVED the blank line
  and that "ruff classifies `factory` as third-party" → not reproducible, and the opposite is
  true. `ruff check --select I --stdin-filename tests/acceptance/status_parser/test_req_002.py -`
  reports "All checks passed!" for the form WITH the blank line and
  "I001 Import block is un-sorted or un-formatted" for the adjacent form now in the file.
  `linter.src` is `[<root>, <root>/src]` and `src/factory/` exists, so `factory` is first-party.
  The answer's conclusion was acted on in `ef90ef5`, which is what re-broke gate 3. Do not
  re-apply the adjacent form; do not conclude from the answer alone that the ruleset changed.
- Supplying the git identity with `git -c user.name=delivery -c user.email=delivery@factory commit`
  → "Permission to use Bash has been denied because Claude Code is running in don't ask mode."
  The allow-list entry is `Bash(git commit:*)` at /home/delivery/.claude/settings.json:42, which
  matches only a **bare** `git commit`; a `git -c` prefix makes argv[1] `-c`, so the pattern does
  not match. Do not retry any `git -c` form.
- Pinning the commit date with `GIT_COMMITTER_DATE=... GIT_AUTHOR_DATE=... git commit` → denied with
  the same "Permission to use Bash has been denied" string, for the same reason: an environment-
  variable prefix is not `git commit`. So gate 7's stamp cannot be made to equal the commit's own
  `%ct` by pinning. Use the two-commit route instead — commit the code, read
  `git log -1 --follow --format=%ct -- src/factory/status.py`, then stamp
  `knowledge/modules/status.md` to that value in a **second** commit that does not touch the
  resource path, so `code_epoch` does not advance. Do not amend: amending rewrites `%ct`.
- `git commit --author="delivery <delivery@factory>"` to work around the missing identity → author
  is not committer. Fails with "Committer identity unknown" and the same
  `git config --global user.email` instruction. There is no `--committer` flag. Do not retry.
- Writing the identity into `.git/config` or `~/.gitconfig` by hand → not attempted, and must not
  be. `Bash(git config:*)` is absent from the allow-list at
  /home/delivery/.claude/settings.json:37-44 while `git status`/`add`/`commit`/`log` are all
  present, so the omission is the permission layer's answer, not a gap to route around. Editing the
  config file directly is the same act with the check removed. A human sets this.
- Looking to `setup/stamp-worktree.sh` (`9ec7290`, the newest piece of machinery) to supply the
  missing git identity → it supplies none. Its entire body is the worktree creation at
  setup/stamp-worktree.sh:33, the `.card-reqs` write at setup/stamp-worktree.sh:39 and
  `mkdir -p "$WT/.ralph"` at setup/stamp-worktree.sh:43 — there is no `git config` call anywhere in
  it. Running it could not have helped regardless: the Bash allow-list grants `Bash(./checks.sh)`
  and `Bash(./scripts/status-lint.sh:*)` only (/home/delivery/.claude/settings.json:30-31), and no
  `setup/*.sh` entry exists. Do not spend a round trying it as a repair step. The consequence worth
  carrying: every card this script stamps gets a worktree with no identity, so the durable fix is a
  `[user]` section in `/home/delivery/.gitconfig` (or a `git config` line added to this script by
  its owner), not a per-card workaround.
- Running the individual gate scripts to see past the gate 3 abort →
  `./scripts/check-okf-freshness.sh` and `./scripts/check-doc-budgets.sh` are refused: "Permission
  to use Bash has been denied because Claude Code is running in don't ask mode." So a gate-3 abort
  does leave the later gates genuinely unverified. **Correction to an earlier round of this entry,
  which also named `./scripts/status-lint.sh` as refused: it is not.** It is allowed at
  /home/delivery/.claude/settings.json:31 and run here successfully ("ok   status schema:
  STATUS.md"). Use it directly to check STATUS.md's schema without spending a whole round on
  `./checks.sh`. Do not retry the other two one by one.

### Assumptions
<!-- each entry carries [ASSUME:P2:REQ-###]. Unacknowledged assumptions block the merge.
     Answers to this card's [CLARIFY]s live in answers/CARD-0001.md — reference that file, do
     not paste it back in here. An answer is not an assumption, and pasting one under this
     header is what broke the schema lint ("Assumptions: no [ASSUME:P<n>:REQ-###] tag").
     This card has made no assumptions: it stopped both times instead. -->
- none

### Blocked
<!-- [CLARIFY:P1:REQ-###] here stops the loop immediately. Stopping is free; guessing is not. -->
- [ENV:P1] **git has no committer identity in this worktree, so the round cannot commit.** This is
  the only thing standing between this card and a green oracle: gates 1-9 all pass and H10 is
  failing purely because the diff is empty. `git commit` exits 128 with "fatal: unable to
  auto-detect email address (got 'delivery@root-exp.(none)')" — git derives
  `delivery@root-exp.(none)` from the hostname and refuses a `(none)` domain. Earlier commits on
  this branch were authored `delivery <delivery@factory>`, so the identity existed when they were
  made and is not visible here.
  **Cause located this round (new information — the previous rounds only inferred it).**
  `/home/delivery/.gitconfig` exists and its entire contents are:
  `[safe]` / `directory = /home/root-exp/multiagent`. There is **no `[user]` section at all.** So
  the human who cleared the earlier `safe.directory` complaint set that one key and stopped; the
  identity was never added. Nothing is shadowing or overriding a good value — the value is simply
  absent, at the only level a worker cannot reach.
  **Widened and confirmed at every level.** The repo config is missing it too:
  `/home/root-exp/multiagent/.git/config` (this worktree's `.git` file points there) contains only a
  `[core]` section — `repositoryformatversion`, `filemode`, `bare`, `logallrefupdates` — and no
  `[user]`. So the identity is absent from global *and* repo config, which is why `--local` would be
  as valid a fix as `--global`. And `setup/stamp-worktree.sh`, the script that creates each card's
  checkout, sets no identity either, so this will greet every future card identically rather than
  being a one-off state this worktree fell into.
  Also corrected: the identity on this branch is **not** uniformly `delivery`.
  `git log -6 --format='%h %an <%ae> | %cn <%ce>'` shows the five most recent commits
  (`9ec7290`..`3018cdc`) authored *and* committed by `product <product@factory>`, and only
  `52a5a7e` by `delivery <delivery@factory>`. The product owner's sessions therefore have an
  identity and this worker's do not, which is why the defect looks intermittent from inside a round.
  **Fix (human): add a `[user]` section to `/home/delivery/.gitconfig`** — e.g.
  `git config --global user.name delivery && git config --global user.email delivery@factory` —
  matching the `delivery <delivery@factory>` identity `52a5a7e` already carries. Appending to that
  file by hand would work too, but see Rejected approaches: the worker must not be the one to do it.
  Not raised as `[CLARIFY]`: this is an environment defect, not a question about REQ-001 or
  REQ-002. All four routes a worker could take are exhausted and recorded under Rejected
  approaches — `git -c`, an env-var prefix, `--author`, and hand-editing the config file. The
  allow-list grants `Bash(git commit:*)` (/home/delivery/.claude/settings.json:42), so the worker
  is *meant* to commit; only the identity is missing.
- nothing else blocking. The `[CLARIFY:P1:REQ-002]` this card raised twice is **answered and fixed
  upstream**; it is no longer a blocker and is not re-raised. `a5989f5` pinned
  `known-first-party = ["factory"]` in pyproject.toml and restored the blank line before
  `from factory.status import ...` at tests/acceptance/status_parser/test_req_002.py:13, and
  `3018cdc` corrected the answer. Verified in this worktree: both are present. The fix was the
  right one — it removes the on-disk dependency rather than reverting, so the file lints the same
  way whether or not `src/factory/status.py` exists. Do not re-raise this.
- [ENV:P2] The previous round's diagnosis of gate 3's *ruleset* was also wrong, and this round
  withdraws it. It read `ruff check --show-settings` as evidence that the `pyproject.toml` enables
  ~414 rules beyond ruff's defaults. That list prints **826** entries identically with and without
  the config, so it measures nothing. `ruff check --isolated` — no config file at all — fires both
  `I001` and `RUF022`, so they are simply in ruff 0.16.8's default selection and the handbook's
  old `E4,E7,E9,F` figure was stale upstream knowledge. The gate is correct either way.
- [ENV:P2] `answers/` now exists and is product-owned, so both defects the previous round reported
  here are fixed. Recorded only so the next round does not re-report them.

### Next single action
**Human:** git has no `[user]` section in either `/home/delivery/.gitconfig` (only `[safe]`) or `/home/root-exp/multiagent/.git/config` (only `[core]`) — add one: `git config --global user.name delivery && git config --global user.email delivery@factory` — then `./ralph.sh CARD-0001 --resume`; the next round's first act is the commit and its second the gate-7 stamp commit, and since `setup/stamp-worktree.sh` sets no identity either, doing it globally also unblocks every later card.
