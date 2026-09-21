# Audit findings — independent review of the Phase 1 plan

Reviewed 2026-09-19 by an independent agent against the five source documents. I wrote the plan, so
I did not audit it — the same rule the system itself enforces.

**Verdict: not ready to start building.** Four of the thirteen acceptance criteria (3, 4, 7, 8)
would currently be signed off by evidence that does not demonstrate what the criterion claims.
Invariant 3 has three separate open routes around it. Invariant 2 has no test at all.

Status key: **FIXED** · **ACCEPTED** (real, needs a plan edit) · **DECISION** (needs your call)

---

## Blocking — would let Phase 1 be declared complete while broken

| # | Finding | Status |
|---|---|---|
| **B1** | **`BASE_REF` is an agent-controlled kill switch.** `delivery` runs `ralph.sh`, which runs `checks.sh` as a child, so `delivery` owns that environment. `BASE_REF=nope ./checks.sh` makes gates 8, 9b and 9c skip themselves. Criterion 4 gets demonstrated once by hand, and every card afterwards can edit `checks.sh` and pass. Directly contradicts our own `oracle-constraints.md`: *"no skip mechanism… adding one gives every card a route around the oracle."* | ACCEPTED |
| **B2** | **Repo-root directory ownership defeats criterion 3.** Write on a directory grants unlink and rename of any file in it *regardless of that file's mode*. `STATUS.md` sits at the repo root and is `delivery`-owned, so `delivery` needs write on `.` — and can therefore `mv checks.sh /tmp && cp forged checks.sh`. `ralph.sh`, `factory.conf` and `.card-reqs` are all root-level too. S7.2 passes and the boundary is open by the most obvious route. Fix: sticky bit on the root, or move every delivery-writable file out of it. | ACCEPTED |
| **B3** | **Gate 8's regex omits `factory.conf`, `setup/`, `CLAUDE.md`, `.card-reqs`, `demo/`, `docs/`** — all product-owned in our own §2 matrix. `factory.conf` holds `MAX_ITER`; the stated reason for that file is *"a cap the agent can raise is not a cap"*, and it is unguarded by the layer that exists to close the plumbing hole. `adr-0001` predicted this defect verbatim. Fix: derive the regex from the ownership matrix in a loop so the two lists cannot drift. | ACCEPTED |
| **B4** | **Nothing tests that `delivery` cannot push to `main`.** Invariant 2 is enforced by nothing but the fact that `ralph.sh` happens to push `feature/<ID>`. A plain bare remote (proposed Q2 answer) has no branch protection without a `pre-receive` hook. | ACCEPTED |
| **B5** | **Criterion 7 is asserted, not demonstrated.** We invoke the hook by hand. A correct, registered hook that Claude Code never actually fires — wrong hook name, wrong settings schema, env var not inherited into the headless child — passes every test we wrote. Compounding: the hook body uses `${ITER}` and `${ID}`, which live in `ralph.sh`'s shell, not the hook's. Under `set -u` it crashes; without it, it writes `WIP: card  iteration  hit context cap`. | ACCEPTED |
| **B6** | **The hard-cap branches (S10.8–S10.10) have no trigger.** Nothing says how `ralph.sh` learns the cap was hit. The hook exits 2 *inside* the `claude` subprocess; the loop sees an exit code and possibly no valid JSON. The restart-or-stop policy — the subtlest logic in the loop — has no harness, so those three cases would go green against a signal invented for the test. Needs a defined channel, e.g. the hook writes a sentinel file the loop reads. | ACCEPTED |
| **B7** | **Criterion 8 tests the sender, not the firing.** The criterion is "Telegram **fires on** block, on failure, on PR" — a wiring claim. We test `notify.sh` standalone and count calls against a *stubbed* notify. Wrong argument order, or a missing call on the timeout path, passes. | ACCEPTED |
| **B8** | **A stale `[CLARIFY]` makes relaunch a permanent no-op.** `ralph.sh` greps `^\[CLARIFY` at the top of every iteration. The workflow says "answer it, relaunch" and never says who clears the line — and `STATUS.md` is `delivery`-owned, so the human editing it is outside the ownership matrix. The one card satisfying criterion 12 would then never merge, costing criterion 10 as well. Needs an explicit resolution convention. | ACCEPTED |
| **B9** | **`status-lint.sh` is built but never invoked, making H11 vacuous.** H11 matches on the anchor *"that `status-lint.sh` already requires"* — but nothing runs it. So `Rejected approaches` can hold "didn't work" or stay empty, H11 finds no anchors, S15.18 passes, and gate 10's flagship check degrades to a no-op with all 31 tests green. | ACCEPTED |
| **B10** | **Nothing defines what `main` holds to make criterion 1 pass.** `checks.sh` hard-fails on empty `.card-reqs`; gate 6 then demands a test per ID; gate 10/H1 demands a handover for "this card". On `main` there is no card. Also: criterion 1 is demonstrated in weekend 1 with six gates and never re-run after gate 10 lands. | ACCEPTED |

---

## Serious

| # | Finding | Status |
|---|---|---|
| **S1** | **A quarantined test satisfies gate 6.** Gate 5 skips quarantined tests; gate 6 only greps for the ID. If `req-007.test.mjs` is quarantined, gate 5 prints SKIP, gate 6 prints "covered", and the oracle exits 0 on a requirement with **zero executed verification**. We test both behaviours separately and never together. | ACCEPTED |
| **S2** | **`git mv` produces a silent false pass in gate 7.** A renamed file has no commits at its new path, so a stale doc takes the untracked-pass branch — in the refactor case, which is when staleness matters most. Needs `--follow`. | ACCEPTED |
| **S3** | **No timeout on the `claude` call.** The wall-clock check sits *after* it, so one hung process holds the loop open indefinitely — the exact failure the design exists to avoid. | ACCEPTED |
| **S4** | **`[ASSUME]` is specified everywhere and enforced nowhere.** Spec calls it a merge blocker if unacknowledged; `ralph.sh` greps only `CLARIFY`, `checks.sh` has no gate. For a system whose purpose is catching silently-filled gaps. | ACCEPTED |
| **S5** | **The line budget is ~3× over and the plan never said so.** §2 already totals 380 against a stated ~200; realistic total with all helpers and demos is 600–800. START-HERE: *"If either grows past that, say so rather than continuing."* We continued. | **DECISION** |
| **S6** | **`demo/fixture-repo.sh` is load-bearing and has no subtask.** S2, S3 and S5 cannot be tested without real git history. A buggy fixture makes every ratchet and freshness test pass for the wrong reason. | ACCEPTED |
| **S7** | **`CLAUDE.md`'s 4k cap is enforced by no gate, and its ownership contradicts the spec.** Spec §3 artifact 7 requires `work` to fix `CLAUDE.md` *in the same PR* when the handbook is wrong; we assigned it to `product`. Not logged in D1–D6. | ACCEPTED |
| **S8** | **`post_merge_defects` has no observation window.** *The number that motivated the whole project.* Recording `0` an hour after merge satisfies every test we wrote. | ACCEPTED |
| **S9** | **"Intervention" is undefined, and criteria 11 and 12 are in unacknowledged tension.** Answering a `[CLARIFY]` is plainly an intervention — so the criterion-12 card cannot be one of the three criterion-11 cards. That leaves exactly one card of slack out of five. Define it in advance or the numbers become negotiable after the fact. | ACCEPTED |
| **S10** | **The critical path is wrong.** S13 runs the real loop in a real worktree, so it needs S7, S8, S9, S10, S12 and S15 — not "S7–S12 can be built in any order once S6 lands". S15's stated dependencies also omit S4/S6/S12. | ACCEPTED |
| **S11** | **`work.md` is never told to write the handover**, so gate 10 fails every card at H1. | ACCEPTED |
| **S12** | **The manifest generator was out of scope and broken.** START-HERE lists "knowledge manifest" as not-to-build; the plan disclaimed it twice; it was built anyway. It stamped `timestamp` from the *previous* commit, making the manifest permanently older than the commit containing it → gate 7 fails on every card touching the bundle. | **FIXED** — removed; `index.md` is hand-maintained in Phase 1 |
| **S13** | **The knowledge bundle fails gate 7 on day one.** `resource: BRIEF.md` points outside the repo tree; three other docs point at files that do not exist yet; all carry midnight timestamps while their resources would be committed later the same day. | **FIXED** — `resource:` dropped from all Constraint/Term/Runbook docs; it belongs to `Module` docs only |

---

## Minor

| # | Finding | Status |
|---|---|---|
| **M1** | Line ceilings disagreed across four places, and **the injected copy carried the wrong number** (`oracle-constraints.md` said ≤100 where sources say ~80) | **FIXED** |
| **M2** | §4a says "18 subtasks (S0–S18)" — that is 19 | ACCEPTED |
| **M3** | §4a says "~160 test cases" — actual count ~194 | ACCEPTED |
| **M4** | **`PRD.md` is stale against DEC-2.** Describes nine checks with no handover or gate 10, and its example alert says "failed after 12 rounds" against `MAX_ITER=5` | ACCEPTED |
| **M5** | `checks.sh`'s empty-`.card-reqs` message blames "the poller", which does not exist in Phase 1 | ACCEPTED |
| **M6** | S14.1 uses `git log --merges`; a fast-forward merge leaves no merge commit, so criterion 10 reads 0 of 5 | ACCEPTED |
| **M7** | Criterion 9 scheduled for weekend 1 before most `.sh` exist; `git ls-files '*.sh'` misses `demo/stub/claude`, which must be extensionless to shadow the real binary | ACCEPTED |
| **M8** | Weekend 1 schedules gates 1–5 while Q1 (product repo/toolchain) is still open | ACCEPTED |
| **M9** | No H15-equivalent forcing `knowledge/index.md` to match its generator | ACCEPTED (moot while hand-maintained) |
| **M10** | S1.6's grep is BRE and always returns 0 — one of the invariant-1 guards | ACCEPTED |

---

## Judged sound

- **Gate 9 / the ratchet (S2).** Nine cases covering absolute-vs-ratcheted, improved-but-still-over,
  missing `platform.md`, `set -u` safety, empty directory. Nothing missing but the `CLAUDE.md` cap.
- **Invariant 1 inside the oracle.** No LLM call is reachable from `checks.sh` on any path;
  `unshare -n` covers the acceptance tests too, which was the route most likely to be missed.
- **The discrepancy table D1–D6.** Real discrepancies, right resolutions.
- **Knowledge bundle token budgets.** Largest file 688 of 800; manifest 554 of 3,000.

---

## The two scope questions START-HERE required be asked, not decided

**1. The handover bundle.** The audit calls it *unjustified scope creep*: START-HERE's in-scope
list is `checks.sh`, `ralph.sh`, notifier, Unix users, Claude config — and nothing else. It is now
the largest component in the plan, larger than the oracle it bolts onto, and it adds a gate to a
five-minute budget that has never been measured. `HANDOVER-SPEC.md` §7 concedes it will not pay off
in Phase 1.

The audit grants the *reasoning* is sound and the "data cannot be backfilled" argument is correct,
and proposes keeping the zero-cost half: **one line in `work.md`** telling the agent to copy
`### Rejected approaches` into `handover/<ID>.md`, deferring `check-handover.sh`, the index
generator, `handover-query.sh`, the H17 ratchet and gate 10 to Phase 2.

You asked for a handover file. I turned it into a tenth oracle gate with 18 criteria and four
scripts, and recorded it under **Decisions** rather than raising it as a scope **Question**. That
was mine to ask, not to decide.

**2. The line budget.** START-HERE's instruction on passing the ceiling is to *say so rather than
continue*. Saying so now: we are at roughly 3× and the plan did not flag it.
