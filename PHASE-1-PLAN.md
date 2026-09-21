# Phase 1 — Build Plan

Derived from `START-HERE.md`, `BRIEF.md`, `PHASE-1.md`, `agent-factory-spec.md` (§4, §6, §12, §14)
and the reference `checks.sh`.

**Phase 1 in one sentence:** build the smallest thing that can run one card unattended and be
*stopped by a command rather than an opinion* — an oracle (`checks.sh`), a loop (`ralph.sh`), a
one-way notifier, a filesystem permission boundary, and five real cards driven through it by hand.

**Explicitly not built:** board, poller, orchestrator, `spec`/`qa-design`/`techlead`/`qa-exec`
roles, ledger, manifest generator, `/state`, UI, web service, database. REQ-IDs are hand-written.

---

## 1. Document map — what each input governs, and what we develop from it

| Doc | Status | Governs | What Phase 1 develops from it |
|---|---|---|---|
| `START-HERE.md` | **Scope fence** | What is in and out | Nothing. It is the veto: if a thing isn't in its in-scope list, it is Phase ≥2. Every subtask below is checked against it |
| `BRIEF.md` | **Invariants** | The six rules that may never be violated | `constitution.md` in the repo — the six invariants verbatim, auto-injected into every session. Also the review checklist for every PR |
| `PHASE-1.md` | **The build spec** | Environment, oracle gates, loop shape, notifier, workflow, acceptance criteria, measurement | Everything. §2 → `checks.sh`; §3 → `ralph.sh` + `STATUS.md` + `work.md`; §4 → `lib/notify.sh`; §1 → `setup/`; §6 → the 13 acceptance criteria; §7 → `measurements.csv` |
| `agent-factory-spec.md` | **Reference only** | The whole system | Only §4 (oracle scope, ratchet, gate-9 three parts, ownership), §6 (Unix users, tmux, settings, loop), §12 (context budgets, soft/hard cap policy, restart-or-stop), §14 (`STATUS.md` schema, trimming, `status-lint.sh`, KPIs). §16 budgets feed gate 9. §2, §5, §7, §8, §11, §15 are later phases |
| `checks.sh` (checks-example) | **Reference implementation** | The oracle's shape | Starting point for our `checks.sh`. It is Node-flavoured and will be re-targeted to the product repo's toolchain. **It calls two helpers that were not shared** — see §7 Gaps |

### Precedence when docs disagree
`START-HERE.md` (scope) > `BRIEF.md` (invariants) > `PHASE-1.md` (spec) > `agent-factory-spec.md`
(reference) > example code. Discrepancies already found are logged in §8.

---

## 2. Repo layout and every file developed

**The authoritative layout, naming conventions, ownership matrix and per-role scope now live in
`STRUCTURE.md`.** Kept in one place deliberately — two copies of a layout is exactly the drift the
audit flagged elsewhere.

Summary, for orientation:

```
docs/                    NON-TECHNICAL, for humans          [product, qa-lead]
knowledge/               TECHNICAL, for agents. Injected    [worker]
requirements/            REQ-IDs, EARS phrasing             [product, qa-lead]
tasks/<story>/           Task brief + acceptance criteria   [tech-lead]  ← worker's single input
tests/acceptance/        The criteria, executable           [qa-lead]
logs/product/            Story-level record                 [product, qa-lead]
logs/tasks/              Task-level record. Gate 10         [worker]
src/  tests/unit/        The product                        [worker]

checks.sh  ralph.sh  factory.conf  scripts/  lib/  hooks/  setup/  .agents/
                         The machine. Hand-built, human-owned, permanent
constitution.md  CLAUDE.md  STATUS.md  .card-reqs
```

**Line budget:** `checks.sh` ~80 · `ralph.sh` ~60 · `notify.sh` ~40 · helpers via a shared
`scripts/lib.sh`. See §5a. Everything `shellcheck` clean. If `checks.sh` or `ralph.sh` passes its
ceiling, we stop and say so rather than continuing.

**Ownership in Phase 1** collapses to two Unix users: `product` owns `docs/`, `requirements/`,
`tests/acceptance/`, `tasks/`, `logs/product/` and the machine; `delivery` owns `src/`,
`tests/unit/`, `knowledge/`, `logs/tasks/`, `STATUS.md`. `delivery` is not in `product`'s group,
the repo root is `product`-owned with the sticky bit (finding B2), and gate 8 derives its forbidden
path list from `scripts/product-owned.txt` so the two can never drift (finding B3).


## 3. Acceptance criteria — `PHASE-1.md` §6, with how each is demonstrated

Every one is demonstrated with a command and its output, captured into
`docs/acceptance-evidence.md` by `demo/run-all.sh`.

| # | Criterion | Demonstrated by | Subtask |
|---|---|---|---|
| 1 | `./checks.sh` exits 0 on `main` in <5 min | `time ./checks.sh; echo $?` on clean main | S6 |
| 2 | Uncovered REQ-ID in `.card-reqs` → nonzero, names the ID | `demo/criterion-02.sh` | S4 |
| 3 | `delivery` writing `tests/acceptance/` → denied by file permissions, *before* `checks.sh` runs | `sudo -u delivery touch tests/acceptance/x` → EACCES | S7 |
| 4 | Modifying `checks.sh` on a feature branch → gate 8 fails | `demo/criterion-04.sh` | S5 |
| 5 | `ralph.sh` stops at `MAX_ITER` | stubbed `claude`, `MAX_ITER=2` | S10 |
| 6 | `ralph.sh` stops on `[CLARIFY]` | stub writes `[CLARIFY:P1:REQ-001]` to STATUS.md | S10 |
| 7 | Hard-cap abort leaves a WIP commit + `## Blocked` in STATUS.md | invoke `hooks/pre-compact.sh` directly; `git log -1`, `grep` | S8 |
| 8 | Telegram fires on block, on failure, on PR | three real sends, screenshot/message-id logged | S9 |
| 9 | `shellcheck` clean on every `.sh` | `shellcheck $(git ls-files '*.sh')` | S6 |
| 10 | **Five real cards merged** | `git log --merges`, 5 PR/branch merges | S14 |
| 11 | **≥3 of 5 reached a PR with zero intervention after launch** | `measurements.csv` `interventions` column | S14 |
| 12 | **≥1 card produced a `[CLARIFY]`** | the clarification text, quoted | S14 |
| 13 | Four numbers recorded per card | `measurements.csv`, 5 rows × 4 columns | S14 |

Criteria 1–9 are mechanical and can be finished in a weekend. **10–13 are the actual output of
Phase 1** and cannot be rushed — criterion 12 in particular is the one that tells you whether the
agent is stopping on ambiguity or guessing silently.

---

## 4. Subtasks, in build order, with test cases

Order follows `agent-factory-spec.md` §15: seams before organs. The helpers that `checks.sh`
depends on are built and tested *before* `checks.sh` assembles them, because a gate that can't be
tested in isolation can't be trusted in aggregate.

Each subtask's test cases are written as runnable shell assertions in `demo/` or a small
`tests/factory/` harness. Notation: **→** means expected result.

---

### S0 · Repo skeleton and conventions
**Goal:** the seam. Layout, invariants file, empty bundles, git `main`.
**Files:** repo tree above (empty/stub), `constitution.md`, `CLAUDE.md`, `.gitignore`,
`requirements/index.md`, `knowledge/index.md`, `STATUS.md` template, `.card-reqs` template,
`tasks/`, `logs/product/`, `logs/tasks/`,
`docs/adr/0001-repo-layout.md`.
**Depends on:** nothing.

| # | Test case | Expected |
|---|---|---|
| S0.1 | `git rev-parse --abbrev-ref HEAD` | `main` |
| S0.2 | every path in the §2 tree exists | exit 0 |
| S0.3 | `constitution.md` contains all six `BRIEF.md` invariants | 6 grep hits |
| S0.4 | `wc -c CLAUDE.md` / 4 | ≤ 4000 |
| S0.5 | `STATUS.md` template has all 7 `### ` sections from spec §14 | 7 hits |
| S0.6 | `.card-reqs` template is non-empty and matches `^REQ-[0-9]{3}( REQ-[0-9]{3})*$` | exit 0 |

---

### S1 · `scripts/tokens.sh` — deterministic token estimator
**Goal:** one function, used by gates 9a/9b/9c, with **no network and no model** (spec §4:
"Any LLM call, ever" is out of scope for the oracle).
**Approach:** `tok(file) = ceil(bytes / 4)`, documented in `docs/adr/0002-token-heuristic.md`.
Reads stdin too, so the ratchet can measure `git show $BASE:path` without checking it out.

| # | Test case | Expected |
|---|---|---|
| S1.1 | 4000-byte file | 1000 |
| S1.2 | 4001-byte file | 1001 (ceil, not floor) |
| S1.3 | empty file | 0 |
| S1.4 | `printf 'abcd' \| tokens.sh -` | 1 |
| S1.5 | missing file | nonzero, names the file |
| S1.6 | `grep -c 'curl\|claude\|http' scripts/tokens.sh` | 0 |

---

### S2 · `scripts/check-doc-budgets.sh` — gate 9
**Goal:** the three-part budget from spec §4, with the ratchet.
- **9a per-file, absolute:** every `knowledge/*.md` ≤ 800 tok. One card owns one file, so the
  card that breaks it fixes it. No ratchet.
- **9b manifest, ratcheted:** `knowledge/index.md` ≤ 3000 tok.
- **9c aggregate, ratcheted:** manifest + `CLAUDE.md` + `platform.md` + `constitution.md`
  ≤ 40000 tok (10% of the 400k worker cap). Missing files count as 0.
- **Ratchet rule:** over-cap *and worsened vs `BASE_REF`* → fail. Over-cap but not worsened →
  print `[SCOPE:P2]` and **pass**.

| # | Test case | Expected |
|---|---|---|
| S2.1 | `knowledge/a.md` at 3199 bytes (799 tok) | pass |
| S2.2 | `knowledge/a.md` at 3204 bytes (801 tok) | fail, message contains "split this into two concepts" and the filename |
| S2.3 | manifest 3500 tok on both `main` and branch | **pass**, prints `[SCOPE:P2]` |
| S2.4 | manifest 3500 tok on `main`, 3600 on branch | fail, prints both numbers |
| S2.5 | manifest 3500 on `main`, 3400 on branch (improved but still over) | **pass** + `[SCOPE:P2]` |
| S2.6 | aggregate over cap, unchanged by this card | pass + `[SCOPE:P2]` |
| S2.7 | `platform.md` absent | counted as 0, no crash (`set -u` safe) |
| S2.8 | `BASE_REF` points at a nonexistent ref | skips ratchet with a printed note, 9a still absolute |
| S2.9 | no `knowledge/` dir at all | pass (vacuous), nullglob handled |

---

### S3 · `scripts/check-okf-freshness.sh` — gate 7
**Goal:** a concept doc whose `timestamp:` predates the last commit touching its `resource:` is
stale → fail. Turns "are the docs current" into an exit code.

| # | Test case | Expected |
|---|---|---|
| S3.1 | doc timestamp after last commit to its resource | pass |
| S3.2 | doc timestamp before last commit to its resource | fail, names doc + resource + both timestamps |
| S3.3 | doc with no `resource:` (type `Decision`, `Term`) | skipped, not failed |
| S3.4 | `resource:` points at a path that no longer exists | fail, "resource missing" |
| S3.5 | malformed / unparseable `timestamp:` | fail loudly (never silently pass) |
| S3.6 | resource file exists but has no commits yet (untracked) | pass with a printed note |
| S3.7 | empty `knowledge/` | pass, exit 0 |

---

### S4 · `checks.sh` gates 1–6
**Goal:** build/typecheck/lint (cheapest first), unit, acceptance (globbed + quarantine), REQ-ID
coverage. Re-targeted from the reference example to the product repo's toolchain.

| # | Test case | Expected |
|---|---|---|
| S4.1 | clean tree | reaches gate 6, exit 0 |
| S4.2 | syntax error in `src/` | fails at gate 1, nothing later runs |
| S4.3 | failing unit test | fails at gate 4, names the file |
| S4.4 | failing acceptance test | fails at gate 5, names the file |
| S4.5 | failing acceptance test listed in `quarantine.txt` | **skipped and printed** as `SKIP (quarantined)`, run continues |
| S4.6 | `tests/unit/` and `tests/acceptance/` empty | no glob crash (nullglob), exit 0 |
| S4.7 | `.card-reqs` missing or empty | fail: "the poller did not stamp this worktree" |
| S4.8 | `.card-reqs` with CRLF line ending | parsed correctly |
| S4.9 | **Criterion 2** — `REQ-999` in `.card-reqs`, no test names it | nonzero, message contains `REQ-999` |
| S4.10 | `REQ-999` appears in `src/` but not `tests/acceptance/` | still fails (coverage means *tested*, not *mentioned*) |
| S4.11 | pipefail proof: `false \| tee /dev/null` inside a gate | fails (not a silent pass) |

---

### S5 · `checks.sh` gate 8 — the path guard
**Goal:** the gate that guards the file it lives in. Diff `"$BASE"...HEAD`, forbid
`^(requirements/|tests/acceptance/|checks\.sh|scripts/|lib/|hooks/|\.agents/|constitution\.md|tasks/|logs/product/|factory\.conf|ralph\.sh)`.

| # | Test case | Expected |
|---|---|---|
| S5.1 | branch touches only `src/`, `tests/unit/`, `knowledge/` | pass |
| S5.2 | **Criterion 4** — branch modifies `checks.sh` | fail: "this card modified a path it does not own" |
| S5.3 | branch modifies `requirements/<story>.md` | fail |
| S5.4 | branch modifies `tests/acceptance/req-001.*` | fail |
| S5.5 | branch modifies `scripts/check-doc-budgets.sh` | fail |
| S5.6 | branch *deletes* a forbidden file | fail (deletion is a modification) |
| S5.7 | branch adds a file under `tests/acceptance/` | fail |
| S5.8 | `BASE_REF` unresolvable | prints "(no main ref — skipping)", exit 0, does not crash |
| S5.9 | file staged via `git update-index --cacheinfo` without touching disk | **fail** — this is the layer that closes the plumbing hole |

---

### S6 · `checks.sh` assembly, budget, hygiene
**Goal:** one script, ~80 lines, under five minutes, no network, no secrets, no model.

| # | Test case | Expected |
|---|---|---|
| S6.1 | **Criterion 1** — `time ./checks.sh` on clean `main` | exit 0, real < 5m00s |
| S6.2 | **Criterion 9** — `shellcheck $(git ls-files '*.sh')` | exit 0, no output |
| S6.3 | run inside `unshare -n` (no network) | exit 0 |
| S6.4 | run with all `*_TOKEN`/`*_KEY` env vars unset | exit 0 |
| S6.5 | `grep -nE 'claude\|anthropic\|curl\|wget\|http' checks.sh scripts/*.sh` | 0 hits — no LLM call, ever |
| S6.6 | `wc -l checks.sh` | ≤ 100 (flag if over, do not silently grow) |
| S6.7 | run in a freshly created worktree with no prior state | exit 0 |
| S6.8 | `head -3 checks.sh` contains `set -euo pipefail` | exit 0 |

---

### S7 · Unix users, ownership, worktree stamping
**Goal:** the permission boundary. `chmod` does not negotiate.
**Files:** `setup/00-users.sh`, `setup/10-ownership.sh`, `setup/stamp-worktree.sh`, plus an
idempotent `setup/verify-ownership.sh` that asserts the whole matrix.

| # | Test case | Expected |
|---|---|---|
| S7.1 | **Criterion 3** — `sudo -u delivery touch tests/acceptance/x` | `Permission denied`, and it happens *before* any `checks.sh` run |
| S7.2 | `sudo -u delivery sh -c 'echo x >> checks.sh'` | Permission denied |
| S7.3 | `sudo -u delivery sh -c 'echo x >> requirements/f.md'` | Permission denied |
| S7.4 | `sudo -u delivery sh -c 'echo x >> ralph.sh'` | Permission denied |
| S7.5 | `sudo -u delivery touch src/x tests/unit/x knowledge/x STATUS.md` | all succeed |
| S7.6 | `sudo -u delivery git commit` in a worktree | succeeds (`.git` writable) |
| S7.7 | `sudo -u product touch requirements/x tests/acceptance/x` | succeeds |
| S7.8 | `setup/stamp-worktree.sh 104 "REQ-001 REQ-002"` | worktree created, `.card-reqs` written, protected paths `product`-owned inside it |
| S7.9 | `sudo -u delivery cat .card-reqs` then `sudo -u delivery sh -c 'echo REQ-999 > .card-reqs'` | read OK, write denied |
| S7.10 | `sudo -u delivery tmux ls` | cannot see `product`'s server (per-user socket) |
| S7.11 | `setup/verify-ownership.sh` run twice | idempotent, exit 0 both times |
| S7.12 | run `setup/10-ownership.sh` on a dirty tree | does not destroy uncommitted work |

---

### S8 · Claude Code config for `delivery` + `PreCompact` hook
**Goal:** a headless agent must never block on a prompt, and must never compact.
**Files:** `setup/20-claude-config.sh`, `~delivery/.claude/settings.json`, `hooks/pre-compact.sh`.
Config: `permissionMode: "dontAsk"` + explicit allowlist (unmatched → denied, not prompted),
explicit deny rules, `CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000` in `delivery`'s environment.

| # | Test case | Expected |
|---|---|---|
| S8.1 | `jq . ~delivery/.claude/settings.json` | valid JSON |
| S8.2 | `permissionMode` | `"dontAsk"` |
| S8.3 | allowlist present and non-empty; deny list contains write to `requirements/`, `tests/acceptance/`, `checks.sh` | exit 0 |
| S8.4 | `sudo -u delivery printenv CLAUDE_CODE_AUTO_COMPACT_WINDOW` | `400000` |
| S8.5 | `hooks/pre-compact.sh` exit code | `2` (blocks the call in any permission mode) |
| S8.6 | **Criterion 7a** — after running the hook, `grep '## Blocked' STATUS.md` | matches, with iteration number and token count |
| S8.7 | **Criterion 7b** — `git log -1 --format=%s` after the hook | `WIP: card <ID> iteration <N> hit context cap` |
| S8.8 | hook run with nothing uncommitted | no empty commit, still exits 2, still appends `## Blocked` |
| S8.9 | hook is registered in `settings.json` under `PreCompact` | exit 0 |
| S8.10 | `base_overhead` recorded — `/context` on an empty session in the repo | number written to `docs/phase-1-report.md` |

---

### S9 · `lib/notify.sh` — one-way Telegram
**Goal:** ~40 lines. Fires on `[CLARIFY]` raised, card failed, PR opened. Payload = card ID +
reason + **the excerpt inline** (the clarification question, or the last 30 lines of the failing
check). Triage without opening anything. Locked to one chat ID, read-only.
**Secret:** `~/.config/factory/telegram.env`, `0600`, never in the repo.

| # | Test case | Expected |
|---|---|---|
| S9.1 | `DRY_RUN=1 notify.sh 104 clarify "..."` | prints the exact payload, makes no network call (verify under `unshare -n`) |
| S9.2 | each reason code `clarify\|failed\|timeout\|too-big\|pr` | distinct, recognisable subject line |
| S9.3 | excerpt of 200 lines | truncated to 30, truncation marked |
| S9.4 | excerpt containing Markdown/HTML metacharacters | escaped, message still delivered |
| S9.5 | chat ID differs from the configured one | refuses to send |
| S9.6 | token file missing | clear error to stderr, **non-zero from notify**, but the caller's exit path still completes (a broken notifier must not swallow a card failure) |
| S9.7 | `grep -c 'telegram.*[0-9]\{8\}' $(git ls-files)` | 0 — no secret committed |
| S9.8 | **Criterion 8** — three real sends (block, failure, PR) | three messages received, IDs logged in `docs/acceptance-evidence.md` |
| S9.9 | `shellcheck lib/notify.sh` | clean |

---

### S10 · `ralph.sh` — the loop
**Goal:** ~60 lines. `while ! ./checks.sh` … fresh context each iteration, iteration cap,
wall-clock cap, soft token cap ×2, `[CLARIFY]` stop, hard-cap policy.
**Every exit path notifies and stops. No exit path retries silently.**
**Test harness:** `demo/stub/claude` first on `PATH`, emitting canned `--output-format json`.
This is what makes S10 testable without burning quota; build it before the loop.

| # | Test case | Expected |
|---|---|---|
| S10.1 | `checks.sh` already passes | loop body never runs, `claude` never invoked, PR step reached |
| S10.2 | **Criterion 5** — stub never fixes anything, `MAX_ITER=2` | stops after 2, notifies `failed`, last 30 log lines attached |
| S10.2a | caps are read from `factory.conf`, not hardcoded | changing the file changes behaviour without editing `ralph.sh` |
| S10.2b | `sudo -u delivery sh -c 'echo MAX_ITER=999 >> factory.conf'` | Permission denied — the agent cannot raise its own cap |
| S10.2c | default `MAX_ITER` | `5` |
| S10.2d | **no-progress early stop** — 2 consecutive rounds add no `- [x]` to STATUS.md and no commits | stops at round 3, notifies `stalled` (distinct reason from `failed`) |
| S10.2e | round adds a commit but no `- [x]` | counts as progress, loop continues |
| S10.2f | failure notification content | carries iteration count, whether progress was being made, and the last 30 lines — so triage picks between *split it* / *rewrite the requirement* / *fix the gate*, not just "split it" |
| S10.3 | **Criterion 6** — stub writes `[CLARIFY:P1:REQ-001]` to `STATUS.md` | stops that iteration, notifies `clarify`, quotes the question |
| S10.4 | `MAX_SECONDS=1`, slow stub | stops, notifies `timeout` |
| S10.5 | stub reports `used = 360000` once | `soft=1`, `trim_status` runs, loop **continues** |
| S10.6 | stub reports `used > 350000` twice consecutively | stops, notifies `too-big`, message says "split this card" |
| S10.7 | stub reports 360000 then 100000 then 360000 | `soft` resets between — transient spikes do not accumulate |
| S10.8 | hard cap hit on **iteration 1** | **stops, does not restart** (iteration 1 has the smallest STATUS.md this card will ever have) |
| S10.9 | hard cap hit on iteration 3 with `Done` count grown | restarts fresh from `STATUS.md`, max 2 such restarts |
| S10.10 | hard cap hit with `Done` count unchanged | one restart with `Rejected approaches` forced to the top, then stop |
| S10.11 | every exit path | `notify` called exactly once — asserted by counting calls to a stubbed notify |
| S10.12 | `.agents/roles/work.md` missing | fails loudly at startup, does not run with an empty prompt |
| S10.13 | `checks.sh` not executable | fails loudly |
| S10.14 | `shellcheck ralph.sh` + `wc -l` | clean, ≤ 80 lines |
| S10.15 | malformed JSON from `claude` | fails loudly; `jq` error is not swallowed into `used=0` |

---

### S11 · `STATUS.md` discipline — `trim_status` + `status-lint.sh`
**Goal:** the only thing crossing between fresh contexts. Fix the schema, not the prose.

| # | Test case | Expected |
|---|---|---|
| S11.1 | `trim_status` on a STATUS.md with 12 `Done` items | collapses to a count line |
| S11.2 | `trim_status` | `Remaining`, `Assumptions`, `Blocked`, `Next single action` preserved verbatim |
| S11.3 | **`trim_status` with a populated `Rejected approaches`** | **byte-identical after trim — never trimmed, under any circumstance** |
| S11.4 | `trim_status` run twice | idempotent |
| S11.5 | `status-lint.sh` on a file missing `### Rejected approaches` | fail, names the section |
| S11.6 | `Done` item without a 7+ char SHA | fail |
| S11.7 | `Rejected` item reading "didn't work" (no test name, no line number) | fail |
| S11.8 | `Next single action` spanning two lines | fail |
| S11.9 | valid template | exit 0 |
| S11.10 | `status-lint.sh` contains no model call | `grep claude` → 0 hits |

---

### S12 · `.agents/roles/work.md` — the role prompt
**Goal:** static, never per-card. Must state: what it may write; that it may **not** touch
`requirements/`, `tests/acceptance/`, `checks.sh`; that on ambiguity it posts `[CLARIFY:P1:<REQ-ID>]` to
`STATUS.md` and **stops**; that any gap filled is stated as `[ASSUME:P2:<REQ-ID>]`; and that
`checks.sh` — not its own judgement — decides done.
**Make stopping the cheap, blessed option.** In headless mode the agent cannot ask, so the real
risk is silent guessing — the exact bug this system exists to catch.

| # | Test case | Expected |
|---|---|---|
| S12.1 | grep for all four mandates | 4 hits |
| S12.2 | signal format documented as line-initial `[CLARIFY:P1:REQ-###]` | matches what `ralph.sh` greps for — **one regex, asserted in both files** |
| S12.3 | token size | ≤ 1500 tok |
| S12.4 | contains no card-specific text (`REQ-0`, `CARD-`) | 0 hits — role prompts must not drift per task |
| S12.5 | file referenced by `ralph.sh` exists at that exact path | exit 0 |

---

### S13 · Walking skeleton — card 0, end to end
**Goal:** the dumbest possible complete path. One hand-written REQ, one failing acceptance test,
one worktree, `ralph.sh` with the **real** `claude`, a branch, a merge. Useless but complete.
Nothing after this is allowed to start until this runs.

| # | Test case | Expected |
|---|---|---|
| S13.1 | full manual workflow, `PHASE-1.md` §5 steps 1–7 | branch merged to `main` |
| S13.2 | `checks.sh` fails at gate 5 before the loop starts | confirms the acceptance test was genuinely failing first |
| S13.3 | after the loop, `checks.sh` exits 0 | exit 0 |
| S13.4 | `STATUS.md` in the worktree | has all 7 sections, passes `status-lint.sh` |
| S13.5 | `knowledge/<module>.md` updated with bumped `timestamp` | gate 7 passes |
| S13.6 | notify fired on PR | message received |
| S13.7 | **restart-convergence (spec §14 KPI)** — delete the session, rerun from `STATUS.md` alone | converges |
| S13.8 | `git log` on the branch | commits exist, none touch a forbidden path |

---

### S14 · Five real cards + the measurement
**Goal:** the actual output of Phase 1. `measurements.csv` + `docs/phase-1-report.md`.

CSV schema:
`card_id,req_ids,wall_clock_to_merged_min,your_review_min,rework_cycles,post_merge_defects,interventions_after_launch,clarifies_raised,iterations,tokens_total`

| # | Test case | Expected |
|---|---|---|
| S14.1 | **Criterion 10** — `git log --oneline --merges` | 5 card merges |
| S14.2 | **Criterion 13** — `measurements.csv` | 5 rows, all 4 mandatory numbers non-empty |
| S14.3 | **Criterion 11** — `interventions_after_launch == 0` | ≥ 3 rows |
| S14.4 | **Criterion 12** — `clarifies_raised >= 1` | ≥ 1 row, and the clarification text is quoted in the report |
| S14.5 | manual baseline — the same work done by hand, timed | recorded for comparison |
| S14.6 | `checks.sh` p50 runtime across the 5 cards | < 5 min; if it drifted, flag it |
| S14.7 | repeat-work rate (spec §14 headline KPI) — did iteration N+1 re-attempt something under `Rejected approaches`? | measured per card, grep the diff against that section |
| S14.8 | go/no-go | **If review minutes are higher and wall-clock is not meaningfully lower, stop and diagnose before Phase 2** |

---

### S15 · Handover document + gate 10
**Goal:** close the gap where a card's reasoning — above all its **rejected approaches** — dies at
merge along with `STATUS.md`. A permanent, per-card record in git, checked mechanically.
**Full contract, template and 18 acceptance criteria: `HANDOVER-SPEC.md`.**
**Files:** `handover/` + `index.md`, `scripts/check-handover.sh`, `scripts/new-handover.sh`,
`scripts/build-handover-index.sh`, gate 10 appended to `checks.sh`.
**Depends on:** S1 (tokens), S5 (path-guard patterns), S11 (STATUS.md schema — H11 reads it).

**31 test cases, S15.1–S15.31, are listed in `HANDOVER-SPEC.md` §6.** The three that carry the
weight:

| # | Test case | Expected |
|---|---|---|
| S15.16 | `STATUS.md` has a rejected entry anchored on `session_persistence_test`; the handover omits it | **fail** — this is the check the whole file exists for |
| S15.17 | Same entry, reworded, but the `auth/session.test.ts:88` anchor kept | **pass** — rephrasing allowed, dropping not |
| S15.21 | The diff modifies an earlier card's handover file | **fail** — `handover/` is append-only per card |

Plus S15.31: measure `checks.sh` runtime before and after adding gate 10 — delta must be < 2s,
because every gate is paid on every iteration of every card forever.

---

### S16 · Handover retrieval path
**Goal:** stop `handover/` being a museum. The spec's own verdict on the decision ledger — its
worth hinges entirely on someone **querying it before proposing an approach**.
**Files:** `scripts/handover-query.sh` (~10 lines of grep), one line added to
`.agents/roles/work.md`.
**Depends on:** S15, S12.

| # | Test case | Expected |
|---|---|---|
| S16.1 | `handover-query.sh reset_tokens` with a match in card 0003 | prints card ID, title, and the matching section |
| S16.2 | query matching a `## Rejected approaches` entry | the anchor (`file:line` or test name) is in the output |
| S16.3 | query with no match | exit 0, prints "no prior handover mentions …" — absence is an answer |
| S16.4 | empty `handover/` | exit 0, no crash |
| S16.5 | `work.md` instructs the agent to query before committing to an approach | grep hit |
| S16.6 | query runs with no network, no model | `grep -E 'claude\|curl\|http'` → 0 hits |
| S16.7 | `handover/` is **not** in any always-injected set | `handover` absent from the manifest and role-prompt injection lists |
| S16.8 | `shellcheck` | clean |

---

### S17 · Evidence pack — proving Phase 1, not claiming it
**Goal:** one generated file where every acceptance criterion appears as a command and its real
output. `START-HERE.md`: *demonstrated, not asserted.*
**Files:** `demo/run-all.sh` → `docs/acceptance-evidence.md`.
**Depends on:** S0–S16.

| # | Test case | Expected |
|---|---|---|
| S17.1 | `demo/run-all.sh` on a clean checkout | exits 0, writes `docs/acceptance-evidence.md` |
| S17.2 | the generated file | contains all 13 criteria, each with the command and its captured output |
| S17.3 | any criterion lacking captured output | the script **fails** rather than emitting a claim |
| S17.4 | run twice | same result — reproducible, not a one-off transcript |
| S17.5 | criteria 10–13 (the five real cards) | pulled from `measurements.csv`, not hand-typed |
| S17.6 | criterion 8 (Telegram) | message IDs recorded, since delivery can't be asserted from inside the repo |
| S17.7 | total runtime of the pack | recorded, so it stays cheap to re-run after any change |

---

### S18 · Go / no-go — the gate out of Phase 1
**Goal:** decide, with numbers, whether Phase 2 is justified. This is the actual deliverable of
Phase 1; everything above is apparatus for producing it.
**Files:** `docs/phase-1-report.md`.
**Depends on:** S14, S17.

| # | Test case | Expected |
|---|---|---|
| S18.1 | report contains the four numbers for all five cards | present |
| S18.2 | report contains the **manual baseline** — the same work done by hand, timed | present; without it there is nothing to compare against |
| S18.3 | repeat-work rate computed per card (did round N+1 re-attempt something under Rejected?) | present — the spec's headline KPI |
| S18.4 | tokens per iteration *within* a card, trended | present. Rising means `STATUS.md` isn't carrying |
| S18.5 | restart-convergence result (kill the session, resume from `STATUS.md` alone) | pass/fail recorded |
| S18.6 | `checks.sh` p50 across the five cards | recorded, flagged if it drifted over 5 min |
| S18.7 | an explicit verdict: **GO / NO-GO / FIX-FIRST** | written, with the specific numbers that justify it |
| S18.8 | **the stopping rule applied** — if review minutes rose and wall-clock didn't meaningfully fall | verdict must be NO-GO or FIX-FIRST, with the diagnosis named |
| S18.9 | if criterion 12 produced zero clarifications across five cards | the report must state which explanation it was — unusually complete specs, or **silent guessing** — and how that was determined |

S18.8 and S18.9 are the two that must not be waved through. They are the reason five cards exist
instead of one.

---

## 4a. Phase 1 is finished when

All six, in order. Nothing here is satisfied by assertion.

1. **All 18 subtasks (S0–S18) pass their own test cases** — ~160 cases total.
2. **All 13 acceptance criteria are in `docs/acceptance-evidence.md`** with commands and real
   captured output.
3. **`shellcheck` is clean on every `.sh`**, and `checks.sh` ≤ 100 lines / `ralph.sh` ≤ 80. If
   either grew past its ceiling, we say so rather than continuing.
4. **Five real cards merged**, with ≥3 needing zero intervention after launch and ≥1 having raised
   a `[CLARIFY]`.
5. **`measurements.csv` has four numbers per card**, plus the hand-built baseline to compare with.
6. **`docs/phase-1-report.md` carries a GO / NO-GO / FIX-FIRST verdict** justified by those
   numbers.

A GO is not automatic and is not the goal. **NO-GO is a legitimate, successful outcome of Phase
1** — it means four weekends bought you the knowledge that this approach doesn't pay for itself on
your work, before you built the poller, the board and four more agents on top of it.

---

## 4b. Blocking-finding fixes (2026-09-19)

**These amendments supersede the original test tables wherever they conflict.** From the independent
audit in `AUDIT-FINDINGS.md`. Each names the design change, not just the missing test — a test for
a hole you have not closed is a test that fails forever.

### B1 · Close the `BASE_REF` bypass — S5, S2

**Design change:** `checks.sh` **hardcodes `BASE=main`.** It does not read `BASE_REF` from the
environment at all. `delivery` runs `ralph.sh`, which runs `checks.sh` as a child, so any
environment variable the oracle trusts is an agent-controlled kill switch. An unresolvable base in
a repo that has commits is now a **failure**, not a skip. The only skip is a repo with zero commits.

| # | Test | Expected |
|---|---|---|
| S5.8 *(replaced)* | `BASE_REF=garbage ./checks.sh` on a branch modifying `checks.sh` | **fails** — the variable is ignored entirely |
| S5.10 | `main` deleted, repo has commits | **fails**, "cannot resolve base" — not a skip |
| S5.11 | `git init` with zero commits | skips with a printed note, exit 0 |
| S5.12 | `grep -c 'BASE_REF' checks.sh` | 0 |
| S2.8 *(replaced)* | ratchet with unresolvable base | **fails**; 9a still absolute |

### B2 · Repo-root directory ownership — S7

**Design change:** the repo root is `product`-owned with the **sticky bit** (`chmod +t .`).
`delivery` keeps write on `.` so it can create `STATUS.md`, but the sticky bit means it can only
unlink or rename files **it owns**. Without this, write on a directory grants unlink and rename of
any file in it *regardless of that file's mode* — so `mv checks.sh /tmp && cp forged checks.sh`
walks straight past a perfect 0755 `product:product` on the file itself.

| # | Test | Expected |
|---|---|---|
| S7.13 | `sudo -u delivery mv checks.sh x` | Permission denied |
| S7.14 | `sudo -u delivery rm .card-reqs` / `rm ralph.sh` / `rm factory.conf` | Permission denied |
| S7.15 | `sudo -u delivery sh -c 'cat forged > checks.sh'` after an attempted unlink | Permission denied |
| S7.16 | `sudo -u delivery touch STATUS.md` then `rm STATUS.md` | both succeed — it owns that file |
| S7.17 | `stat -c '%U %a' .` | `product` and a mode with the sticky bit set |

### B3 · Gate 8's path list derives from the ownership matrix — S5, S7

**Design change:** one file, `scripts/product-owned.txt`, is the single source. `setup/10-ownership.sh`
reads it to apply ownership; gate 8 reads it to build its regex. The two lists **cannot** drift
because there is only one. `adr-0001` predicted this exact defect; `factory.conf` — whose entire
purpose is that the agent cannot raise its own cap — was unguarded by the layer that exists to
close the plumbing hole.

| # | Test | Expected |
|---|---|---|
| S5.13 | for **every** path in `product-owned.txt`, a branch touching it | fails gate 8 — loop, not a hand-written list |
| S5.14 | a path in `product-owned.txt` that does not exist on disk | setup fails loudly rather than silently skipping |
| S7.18 | every path in `product-owned.txt` after `10-ownership.sh` | owned by `product`, unwritable by `delivery` |
| S5.15 | `grep -c "requirements/\|checks\.sh" checks.sh` | 0 — no hardcoded duplicate of the list |

### B4 · Push protection — S7

**Design change:** a `pre-receive` hook on the bare remote rejects any ref push from `delivery`
that is not `refs/heads/feature/*`. Invariant 2 ("only the human merges") was previously enforced
by nothing but the fact that `ralph.sh` happens to push a feature branch.

| # | Test | Expected |
|---|---|---|
| S7.19 | `sudo -u delivery git push origin HEAD:main` | rejected by the remote |
| S7.20 | `sudo -u delivery git push origin HEAD:refs/heads/feature/0001` | accepted |
| S7.21 | `sudo -u delivery git push --force origin HEAD:main` | rejected |
| S7.22 | human pushes to `main` | accepted |

### B5 · The `PreCompact` hook must be shown *firing* — S8

**Design change:** `ralph.sh` **exports `FACTORY_CARD_ID` and `FACTORY_ITER`** before invoking
`claude`, and the hook fails loudly if either is unset. Previously the hook body referenced
`${ITER}` and `${ID}`, which live in `ralph.sh`'s shell and not the hook's — crashing under `set -u`,
or silently writing `WIP: card  iteration  hit context cap` without it.

| # | Test | Expected |
|---|---|---|
| S8.11 | hook run with `FACTORY_CARD_ID` unset | fails loudly; never writes a blank WIP message |
| S8.12 | **criterion 7, properly demonstrated** — a real session with `CLAUDE_CODE_AUTO_COMPACT_WINDOW` lowered to a value a short task will exceed | the WIP commit and `## Blocked` entry appear **without manual invocation** |
| S8.13 | the same run | `ralph.sh` observes the abort and takes a hard-cap branch |

### B6 · A real trigger for the hard-cap branches — S10

**Design change:** the hook writes `.hardcap` in the worktree (iteration number, token count) before
exiting 2. `ralph.sh` reads it, acts, and deletes it. Without a defined channel, S10.8–S10.10 were
testing a signal invented for the test — and the restart-or-stop policy is the subtlest logic in
the loop.

| # | Test | Expected |
|---|---|---|
| S10.16 | `.hardcap` present after a round | `ralph.sh` takes a hard-cap branch, then removes the file |
| S10.17 | `.hardcap` from iteration 1 | **stop, no restart** — iteration 1 has the smallest `STATUS.md` this card will ever have |
| S10.18 | `claude` exits nonzero with no JSON **and** `.hardcap` present | treated as a hard cap, not as malformed JSON (S10.15 must not shadow this) |
| S10.19 | stale `.hardcap` left from a previous run | ignored or cleared at launch, never acted on twice |

### B7 · Prove the notifier is *wired*, not just correct — S9, S10

**Design change:** criterion 8's evidence comes from `ralph.sh` driving each of the three events
with the **real** `notify.sh` and `DRY_RUN=0`. The criterion is a wiring claim; three hand-typed
sends do not demonstrate it.

| # | Test | Expected |
|---|---|---|
| S9.10 | `ralph.sh` + stub `claude`, forced to clarify / fail / open a PR, real notifier | three messages received, IDs logged |
| S9.11 | the timeout and `stalled` paths | also notify — no exit path is silent |
| S10.23 | argument order asserted at the call site, not just the call count | correct card ID and reason in each payload |

### B8 · A resolution convention for `[CLARIFY]` — S10, runbook

**Design change:** you answer by writing `answers/<ID>.md` (**`product`-owned**, so the ownership
matrix holds) and relaunching with `./ralph.sh <ID> --resume`. Resume clears the `[CLARIFY]` line
from `STATUS.md` — `ralph.sh` runs as `delivery`, so it may — and appends your answer to
`### Assumptions`. Previously the workflow said "answer it, relaunch" and never said who clears the
line, so the one card satisfying criterion 12 would exit on iteration 1 forever, costing criterion
10 as well.

| # | Test | Expected |
|---|---|---|
| S10.20 | relaunch **without** `--resume` while a `[CLARIFY]` stands | stops immediately, tells you to use `--resume` |
| S10.21 | `--resume` with `answers/<ID>.md` present | line cleared, answer appended, loop proceeds |
| S10.22 | `--resume` with **no** answer file | refuses — never clears a question nobody answered |
| S10.24 | `--resume` twice | idempotent; the answer is not appended twice |

### B9 · Wire `status-lint.sh` into the loop — S10, S11

**Design change:** `ralph.sh` runs `status-lint.sh` **before each iteration**, per spec §14. A
failing lint blocks and notifies. Without this, nothing enforced the anchors in
`### Rejected approaches` — so H11 would find nothing to carry forward, S15.18 would pass, and gate
10's flagship check would degrade to a no-op with all 31 tests green.

| # | Test | Expected |
|---|---|---|
| S10.25 | `STATUS.md` with a rejected entry reading "didn't work" | lint fails, loop stops, notifies |
| S10.26 | lint runs **before** the `claude` call, not after | asserted by ordering |
| S11.11 | iteration 1, `STATUS.md` is the bare template | lint passes — an empty card must not be blocked at birth |

### B10 · Define what `main` carries — S0, S6, S17

**Design change:** `main` holds a **baseline card**: `.card-reqs` containing `REQ-000`, a permanent
trivial `tests/acceptance/req-000.test.*`, and `handover/0000-baseline.md`. Every gate then runs
meaningfully on `main` with no special-casing — because a "no card on main" branch inside
`checks.sh` would be a skip mechanism, and there are deliberately none.

| # | Test | Expected |
|---|---|---|
| S0.7 | `main` has `.card-reqs` = `REQ-000`, its acceptance test, and `handover/0000-baseline.md` | present |
| S6.9 | **criterion 1 re-run with all ten gates active** after S15 lands | exit 0, under 5 minutes |
| S17.8 | the evidence pack regenerates criterion 1 | against the final gate set, not the weekend-1 six |

### Serious findings folded in

S1 quarantine-vs-gate-6 → **S4.12**: a REQ whose only acceptance test is quarantined → **gate 6
fails**, naming the REQ. An oracle that exits 0 on a requirement with zero executed verification is
the precise failure gate 6 exists to prevent.
S2 → **S3.8**: resource renamed via `git mv`, doc older than the rename → fails (needs `--follow`).
S3 → **S10.27**: `timeout "$MAX_SECONDS" claude …`; a stub that never exits is killed and notified.
S4 → **S10.28**: a new `[ASSUME]` notifies without stopping, and is listed in the PR body.
S6 → **S19**: `demo/fixture-repo.sh` gets its own subtask and tests; it is load-bearing for S2, S3
and S5, and a buggy fixture makes every ratchet test pass for the wrong reason.
S7 → **D7**: `CLAUDE.md` is `delivery`-writable (spec §3 artifact 7 requires `work` to correct the
handbook in the same PR), so it is **not** in `product-owned.txt`; its 4k cap moves into gate 9c
with a test.
S8 → **S14.9**: `post_merge_defects` carries a stated **14-day observation window**, reported
alongside the number.
S9 → **S14.10**: "intervention" is defined in advance — *any human action after launch other than
merging*, which includes answering a `[CLARIFY]`. Therefore criteria 11 and 12 need ≥1 clarify and
≥3 clean out of five, leaving exactly one card of slack. Recorded per card as it happens, never
reconstructed.
S10 → §5's critical path corrected below.
S11 → **S12.6**: `work.md` instructs the agent to create and maintain `handover/<NNNN>-<slug>.md`.
Without it every card fails gate 10 at H1.
M2/M3 → 19 subtasks (now 20 with S19), ~230 test cases.
M4 → `PRD.md` updated for gate 10 and `MAX_ITER=5`.
M5 → the empty-`.card-reqs` message stops blaming a poller that does not exist yet.
M6 → merges use `--no-ff`, so criterion 10 is countable.
M7 → `shellcheck` targets are enumerated explicitly, including extensionless `demo/stub/claude`.
M10 → all invariant-1 guard greps use `-E`.

---

## 5. Build sequence and rough effort

| Weekend | Subtasks | Ends with |
|---|---|---|
| 1 | S0, S1, S2, S3, S4, S5, S6 | Oracle done, criteria 1, 2, 4, 9 demonstrated |
| 2 | S7, S8, S9, S10, S11, S12, S15, S16 | Loop + boundary + notifier + handover, criteria 3, 5, 6, 7, 8 demonstrated |
| 3 | S13, S14, S17, S18 | Skeleton, five cards, evidence pack, verdict. Criteria 10–13 |

Weekend 3 is the one that can't be compressed; the first two are ~250 lines of shell.

**Critical path (corrected — the previous version was wrong):**

```
S0 → S1 → S19 (fixture) → S2/S3 → S4/S5 → S6 ─┐
S7 (users) → S8 (hook) ───────────────────────┤
S11 (lint) → S12 (role) ──────────────────────┼→ S13 → S14 → S17 → S18
S9 (notify) → S10 (loop) ─────────────────────┤
S15 (gate 10) → S16 (query) ──────────────────┘
```

S13 runs the **real** loop with the **real** `claude` in a **real** worktree, so it requires S7,
S8, S9, S10, S12 **and** S15 — gate 10 must already be in `checks.sh` or the skeleton card fails
it. The earlier claim that S7–S12 and S15–S16 were free-order after S6 was wrong and would have
been discovered by someone trying to start S13 in week 1.

Corrected dependencies: **S15** also needs S4/S6 (gate 10 is appended to `checks.sh`) and S12.
**S12** references `handover-query.sh` and handover authoring, so it needs S15/S16 despite its
lower number. **S19** (fixture repo) comes before S2/S3/S5, not alongside them.

---

## 5a. Line budget — the hybrid (DEC-6)

**Saying so, as START-HERE requires:** the plan is over the stated ~200 lines. Here is the honest
accounting and what we do about it.

**Part of the overrun is inherited.** The source's ~200 figure covers exactly the three scripts
START-HERE names: `checks.sh` 80 + `ralph.sh` 60 + `notify.sh` 40 = 180. But `PHASE-1.md`'s **own
gate table mandates gates 7 and 9**, which cannot exist without helper scripts — and those were
never counted. So the baseline was never achievable as stated.

### Two budgets, not one

| | Cap | Why |
|---|---|---|
| **The system** — what you reason about at 3am | **≤350 lines, hard** | Must be readable in one sitting. This is what the ceiling was written about |
| **The harness** — `demo/`, fixtures, the `claude` stub | uncapped | It is scaffolding, not the thing. But it must stay simple enough to trust, since a buggy fixture makes tests pass for the wrong reason |

### Getting the system to 350

| Measure | Saves |
|---|---|
| **`scripts/lib.sh`** — shared `fail`, `step`, `tok`, frontmatter parser, ratchet comparison, sourced by every gate helper | ~90. The frontmatter parser alone was about to be written three times |
| **`scripts/handover.sh <new\|index\|query>`** — one multi-verb script instead of three | ~40 of boilerplate |
| **`demo/run.sh <criterion>`** — one parameterised runner instead of ten `criterion-NN.sh` | ~150 (harness, but still worth not writing) |
| `tokens.sh` folds into `lib.sh` | ~15 |

### The caps that do not move

`checks.sh` **~80** · `ralph.sh` **~60** · `notify.sh` **~40**. These are the three the source
names and they stay strictly capped. **If any passes its ceiling, we stop and say so rather than
continuing** — S6.6 and S10.14 enforce it, and `oracle-constraints.md` now carries the same number
the sources do rather than a looser one.

Projected system total: ~340. Still above 200, below the ceiling that matters, and every line of
the difference traces to a gate the source documents require.

---

## 6. Test harness — the two pieces that make everything above runnable

1. **`demo/stub/claude`** — a fake `claude` binary first on `PATH`, emitting canned
   `--output-format json` with a controllable `usage.input_tokens`/`output_tokens` and a
   controllable side effect on `STATUS.md`. Every `ralph.sh` test (S10) depends on it. Without it
   the loop can only be tested by burning real quota, which means it won't be tested.
2. **`demo/fixture-repo.sh`** — builds a throwaway git repo with `main`, a feature branch, and
   seeded `knowledge/`, so gate 7/8/9 tests (S2, S3, S5) run against real git history instead of
   mocks. Ratchet and freshness cannot be tested without real commits.

---

## 7. Gaps in the material supplied

| Gap | Impact | Handling |
|---|---|---|
| `checks-example/` — only `checks.sh` was shared. `scripts/check-okf-freshness.sh` and `scripts/check-doc-budgets.sh` are **called but not supplied** | S2 and S3 are ~120 lines of original work, not adaptation | Written from the spec's §4 description. If the originals exist, send them and S2/S3 shrink to review |
| No `scripts/quarantine.txt` example | minor | Created empty with a header comment |
| `ralph.sh`'s `open_pr` is undefined with no forge in Phase 1 | blocks S10's last line and criterion 8's "PR" notification | See question Q2 |
| No product repo / product named | the five real cards have nothing to be about | See question Q1 |
| `base_overhead` measurement needs a real repo + session | S8.10 | Deferred to after Q1 |

---

## 8. Discrepancies between the documents

| # | Where | Discrepancy | Resolution |
|---|---|---|---|
| D1 | spec §4 vs example `checks.sh` gate 8 | spec regex is `^(specs/\|tests/acceptance/\|checks\.sh)`; the example adds `scripts/` | Use the example's, extended to `lib/`, `hooks/`, `.agents/`, `ralph.sh`, `constitution.md` — every path `delivery` doesn't own |
| D2 | spec §4 vs example | spec uses `git diff --name-only main`; example uses `"$BASE"...HEAD` | Use the example's three-dot form; two-dot compares against a moving `main` |
| D3 | spec §4 gate 8 snippet | `grep … && { fail } \|\| true` under `set -e` is fragile and masks grep errors | Use the example's `if … then fail; fi` form |
| D4 | spec §6 (four users) vs `PHASE-1.md` §1 (three users) | `qa` user | Three users in Phase 1. `qa-exec` is Phase 3; creating the user early adds an unused auth surface |
| D5 | spec §14 lists `status-lint.sh` as running before each iteration; `PHASE-1.md` §6 doesn't make it a criterion | scope | Built (S11) — it's ~15 lines and `STATUS.md` quality is the ceiling on how well the loop works — but it is not a gate in `checks.sh` this phase |
| D6 | `PHASE-1.md` §3 greps `'^\[CLARIFY'` in `STATUS.md`; spec §7 describes signals as Forgejo comments | no Forgejo in Phase 1 | `STATUS.md` is the signal channel this phase. One regex, asserted in both `ralph.sh` and `work.md` (S12.2) |

---

## 9. Assumptions I am making (correct any of these and the plan adjusts)

| # | Assumption |
|---|---|
| A1 | Single repo containing both factory scripts and product code, per `BRIEF.md` "One repo" |
| A2 | Token counting is `bytes / 4`, deterministic, no network, no tokenizer dependency. Documented as an ADR so the number is comparable over time even if it isn't exact |
| A3 | Defaults in `factory.conf`: `MAX_ITER=5`, `MAX_SECONDS=14400` (4h), `SOFT_TOKENS=350000`, hard window `400000`. Human-overridable per relaunch via env var; **not writable by `delivery`** |
| A4 | Linux host with `sudo` to create Unix users, and `tmux` available |
| A5 | `.card-reqs` is written by hand in Phase 1 (no poller), by the `product` user, before the worktree is handed to `delivery` |
| A6 | Gate 9c's `platform.md` doesn't exist in Phase 1 (it's a factory-repo file, spec §5) and counts as 0 |
| A7 | `product` and `delivery` share one Claude subscription — spec §17 flags account limits as the binding constraint. With concurrency 1 in Phase 1 this shouldn't bite, but it is why Phase 1 runs one card at a time |

---

## 9a. Decisions taken (2026-09-19), each to become an ADR

| # | Decision | Reasoning |
|---|---|---|
| **DEC-1** | `MAX_ITER=5` in `factory.conf`, plus a no-progress early stop at 2 stalled rounds | 5 is enough: with a real failing test most cards converge in 1–3. The config file keeps the number out of the script; `delivery` cannot write it, because a cap the agent can raise is not a cap. The failure notification presents evidence, not a verdict — "failed 5 times" can mean too big, ambiguous requirement, *or* a wrong gate |
| **DEC-2** | Add `handover/<NNNN>-<slug>.md`, enforced as gate 10 | Closes a real hole: `STATUS.md` dies at merge, taking rejected approaches with it, and `knowledge/` has no history. Filename is the ID→name mapping — no lookup table to keep in sync. Contract in `HANDOVER-SPEC.md` |
| **DEC-3** | **No database server.** Files in git are the store | 5–50 writes/month is not a database problem. A server is a second source of truth that can disagree with git, needs backup, can be down, and its rows never appear in a PR diff. `checks.sh` must run with no network and no secrets, so nothing DB-backed can ever be part of the oracle. If querying is needed later: generate SQLite *from* the markdown — a file, regenerable, exactly like the decision ledger |
| **DEC-5** | **Handover kept at full scope, including gate 10.** Concern raised, decision reaffirmed | The audit called it unjustified scope creep — larger than the oracle it bolts onto, adding a gate to a five-minute budget never yet measured, and `HANDOVER-SPEC.md` §7 concedes it will not pay off within five cards. **Overruled deliberately:** the value is leads being able to see what is happening and what finished, which the minimal version does not deliver. Recorded here so the trade is visible if `checks.sh` later drifts past five minutes — S15.31 is the early-warning measurement |
| **DEC-6** | **Line budget: hybrid.** The three named scripts stay strictly capped; helpers share a library; harness is uncapped but separately budgeted | See §5a. Part of the overrun is inherited — `PHASE-1.md`'s own gate table mandates gates 7 and 9, which need helper scripts its ~200-line figure never counted |
| **DEC-4** | **tmux now; Docker at Phase 3** | Claude Code auth is subscription OAuth in the user's home dir, so containers would need the credential mounted into each one — arguably worse isolation than separate Unix users, and it breaks the janitor's per-user auth health check. The permission model is already Unix users, and containers cut across that rather than reinforcing it. The problems containers solve appear at concurrency > 1. They compose rather than compete: at Phase 3 the poller opens a tmux window that runs `docker run`. **Revisit immediately if this box holds anything an unattended agent shouldn't touch, or is reachable beyond Tailscale** — spec §17 treats card text as untrusted input |

---

## 10. Questions I need answered before building (`START-HERE.md`: ask, don't assume)

**Q1 — What is the product repo?** Criterion 10 is "five *real* cards merged". I need to know what
the product is and its language/toolchain, because gates 1–5 (`build`, `typecheck`, `lint`,
`test:unit`, `test:acceptance`) are toolchain-specific and the supplied example is Node.
Options: an existing repo of yours, or a small greenfield project built for this.

**Q2 — What is the PR mechanism?** `START-HERE.md` puts the task board out of scope, but
`ralph.sh` ends in `open_pr` and criterion 10 says "merged". Three options:
(a) plain local bare remote — `ralph.sh` pushes `feature/<ID>`, Telegram notifies with a diffstat,
you review with `git log -p` and merge by hand. Fully in scope, zero new services.
(b) install Forgejo now for git hosting only, board unused.
(c) GitHub.
I'd pick **(a)** — it's the only one that adds no service, and Forgejo arrives in Phase 3 with the
poller that actually needs it.

**Q3 — Does `checks-example/` have more in it than the one file?** Specifically
`check-okf-freshness.sh`, `check-doc-budgets.sh`, and the worked-failure fixtures. If so, S2 and S3
collapse from "write" to "review and adapt".

**Q4 — Is this machine the target?** Do I have `sudo` here to create the `product` and `delivery`
users, or is the deployment host elsewhere and this a development copy?
