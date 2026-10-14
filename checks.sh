#!/usr/bin/env bash
# ============================================================================
#  checks.sh — THE ORACLE
#
#  One per repo. IDENTICAL for every task. Edited only by a human.
#  Exit 0 means "mergeable". Nothing else in this system decides that.
#
#  It is EXECUTED, never read into a context window, so it has no size limit.
#  It behaves differently per task only because it READS per-task inputs:
#     .card-reqs             the REQ-IDs this task claims
#     tests/acceptance/**    globbed, never listed here
#     factory.conf           the per-project gate commands
#     scripts/product-owned.txt  the paths a worker may not touch
#
#  NO LLM CALL, EVER. No network. No secrets. An agent-judged gate would
#  reintroduce the correlated judge at the one place this must be deterministic.
# ============================================================================

# -e  stop at the first failure — a gate that keeps going is not a gate
# -u  an unset variable is a bug, not an empty string
# -o pipefail  without it `failing_test | tee log` reports success and the
#              oracle passes forever
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"

# Per-project gate commands. checks.sh is byte-identical in every repo;
# this file is not. Same principle as .card-reqs: the script is fixed, its
# inputs vary. factory.conf is product-owned, so a worker cannot weaken a gate.
[ -f factory.conf ] || fail "factory.conf is missing — run setup/scaffold.sh"
# shellcheck source=factory.conf
. ./factory.conf

# BASE is hardcoded inside base_ref(). It is NEVER read from the environment:
# ralph.sh runs as `delivery` and spawns this script, so a trusted env var
# would be an agent-controlled kill switch for gates 8 and 9. Finding B1.
# base_ref returns 2 when git itself is broken, and that must ABORT rather
# than skip: a broken git is indistinguishable from "fresh repo" unless the
# two are given different exit codes, and the skip path silently disables
# gate 8 and all three ratchets while printing a reassuring note.
# `BASE="$(base_ref)"; base_rc=$?` looks like it captures the status and does
# not: under `set -e` an assignment whose command substitution fails takes the
# script down on that line, so `base_rc=$?` never runs and neither does the
# case below. The oracle exited 1 having printed nothing — every gate on a
# fresh project, with no output to read. `|| base_rc=$?` is what makes the
# failure survivable, because a command in a `||` list is exempt from set -e.
base_rc=0
BASE="$(base_ref)" || base_rc=$?
case "$base_rc" in
  0) ;;
  1) BASE="" ;;                      # genuinely no commits yet
  *) fail "the oracle cannot verify gate 8 or the ratchets — see above" ;;
esac

# The REQ-IDs this task claims. Stamped into the worktree; the worker cannot
# edit it (product-owned, and gate 8 guards it).
[ -f .card-reqs ] || fail ".card-reqs is missing — this worktree was never stamped"
CARD_REQS="$(tr -d '\r' < .card-reqs | tr '\n' ' ')"
[ -n "${CARD_REQS// /}" ] || fail ".card-reqs is empty — no task claims any requirement"

# ---------------------------------------------------------------------------
# 1-3. BUILD / TYPECHECK / LINT
#      Cheapest first, so a broken build fails in seconds rather than after a
#      five-minute test run.
# ---------------------------------------------------------------------------
step "1  build"      ; eval "$BUILD_CMD"     || fail "build"
step "2  typecheck"  ; eval "$TYPECHECK_CMD" || fail "typecheck"
step "3  lint"       ; eval "$LINT_CMD"      || fail "lint"

# ---------------------------------------------------------------------------
# 4. UNIT TESTS — owned by the worker. Fast, narrow, freely editable.
# ---------------------------------------------------------------------------
step "4  unit tests" ; eval "$UNIT_CMD"      || fail "unit tests"

# ---------------------------------------------------------------------------
# 5. ACCEPTANCE TESTS — owned by QA, written BEFORE the code.
#
#    GLOBBED, not listed. That is why QA needs no write access to this file:
#    registering a test is adding a file. A permission removed beats a
#    permission enforced.
#
#    THE FULL SUITE RUNS, not just this task's requirements. That is how a
#    task breaking something it does not own gets caught.
#
#    Quarantined tests are skipped explicitly and visibly. One flaky test in
#    the gate turns the oracle into a coin flip, and everything rests on it.
# ---------------------------------------------------------------------------
step "5  acceptance tests"
QUAR=scripts/quarantine.txt
DESELECT=()
if [ -s "$QUAR" ]; then
  while IFS= read -r q; do
    [ -n "$q" ] || continue
    case "$q" in \#*) continue;; esac
    echo "  SKIP (quarantined): $q"
    DESELECT+=(--deselect "$q")
  done < "$QUAR"
fi
pytest "$ACCEPT_DIR" -q "${DESELECT[@]+"${DESELECT[@]}"}" || fail "acceptance tests"

# ---------------------------------------------------------------------------
# 6. REQ-ID COVERAGE  <- the gate that makes this different from normal CI
#
#    Every requirement the task claims must have an acceptance test naming it.
#    Without this an agent can implement two of three requirements, watch
#    every existing test pass, and open a green PR. That is precisely the
#    failure that gets discovered in production.
#
#    A quarantined test does NOT count as coverage: gate 5 skipped it, so the
#    requirement has zero executed verification and "covered" would be a lie.
# ---------------------------------------------------------------------------
# FACTORY_PHASE=worker skips this gate, and ONLY this gate.
#
# The tech worker cannot write tests/acceptance/ — QA does, during the pair's
# loop. If coverage were checked inside `while ! ./checks.sh`, the worker
# would burn every iteration failing a gate it is forbidden to satisfy.
#
# This changes when the WORKER stops looping. It never changes what counts as
# mergeable: run.sh runs this script with no phase at task exit, and that run
# is the one that decides.
step "6  REQ-ID coverage"
if [ "${FACTORY_PHASE:-}" = worker ]; then
  echo "  skip worker phase — QA writes the acceptance tests; checked at task exit"
  CARD_REQS=""
fi
for r in $CARD_REQS; do
  # --include restricts the search to real test sources. Without it a stale
  # __pycache__/*.pyc from a since-deleted test satisfies the gate, and a
  # requirement with no live test reports as covered.
  hit=$(grep -rlsI --include="$ACCEPT_PATTERN" -- "$r" "$ACCEPT_DIR" 2>/dev/null || true)
  [ -n "$hit" ] || fail "$r is claimed by this task but no acceptance test names it"
  live=""
  for f in $hit; do
    grep -qF -- "$f" "$QUAR" 2>/dev/null || live="$f"
  done
  [ -n "$live" ] || fail "$r is claimed by this task but its only acceptance test is quarantined"
  echo "  ok   $r covered by $live"
done

# ---------------------------------------------------------------------------
# 7. DOC FRESHNESS
# ---------------------------------------------------------------------------
step "7  knowledge doc freshness"
./scripts/check-okf-freshness.sh || fail "a knowledge doc is older than the code it describes"

# ---------------------------------------------------------------------------
# 8. PATH GUARD  <- this file guards itself
#
#    A worker may not touch requirements/, tests/acceptance/, tasks/ or this
#    script. If it could, the cheapest route to a green build is deleting the
#    failing assertion. Because only a human can edit this file, the guarantee
#    holds.
#
#    The forbidden list is READ FROM scripts/product-owned.txt — the same file
#    setup/10-ownership.sh chowns from. One list, two consumers, so the
#    filesystem boundary and this gate cannot drift apart. Finding B3.
# ---------------------------------------------------------------------------
step "8  path guard"
# FACTORY_SKIP_GATE8 exists for ONE caller: merge-story.sh.
#
# This gate guards a TASK's diff. A story branch legitimately carries the
# product-owned files the stamper committed onto it — the requirement, the
# brief, .card-reqs — so running it against a story reports violations that are
# product's own commits, and the oracle could not be run on a story at all.
# Without the skip the story merge was done by hand on `pytest` alone.
#
# It is loud on purpose, and merge-story.sh re-establishes what this gate would
# have said by checking that every task on the branch passed its own gate 8
# against its own diff base — a stronger claim than re-running it here.
#
# An agent setting this is lying to itself and nothing else: ralph.sh and
# qa.sh invoke ./checks.sh with no such variable, and demo/t/s25 asserts they
# never will.
if [ "${FACTORY_SKIP_GATE8:-}" = 1 ]; then
  echo "  SKIP — gate 8 guards a task's diff; this is a story branch."
  echo "         merge-story.sh checks each task passed it before landing here."
  # Same for gate 10 further down. Both reason about ONE task: gate 8 about
  # the paths one task touched, gate 10 about one task's log against one
  # task's diff. A story branch holds several tasks and, after catching up
  # with main, a diff that spans all of them — so gate 10 reports a log
  # "listing knowledge docs this task's diff does not touch" and another task's
  # log being modified, both of which are just what a story looks like.
  export FACTORY_SKIP_GATE10=1
elif [ -z "$BASE" ]; then
  echo "  (no commits yet — nothing to diff against)"
else
  [ -f scripts/product-owned.txt ] || fail "scripts/product-owned.txt is missing"
  # Union of the working tree and the index. The working tree alone misses
  # content staged via `git update-index --cacheinfo` without touching the
  # file (the plumbing bypass); the index alone misses plain edits. Committed
  # changes show in both. BASE...HEAD would miss everything uncommitted, and
  # the agent only commits once the oracle passes — which it cannot do until
  # the gate sees the work.
  changed="$( { git diff --name-only "$BASE"; git diff --name-only --cached "$BASE"; } | sort -u )"
  # Two lists, because the answer depends on who is asking.
  #
  # The WORKER may touch neither product's paths nor QA's: tests/acceptance/
  # and review/ are the test it is graded by and the verdict on it, and the
  # cheapest route to green is editing one of them. This is the only window in
  # which the worker could do that, so it is the only phase where QA's paths
  # are forbidden.
  #
  # At TASK EXIT the diff legitimately contains QA's work — it wrote the
  # acceptance tests and its own review — so only product's paths are
  # forbidden. Nothing here ever lets the worker write them; it changes which
  # of the two lists applies to the diff being judged.
  forbidden="$(cat scripts/product-owned.txt)"
  if [ "${FACTORY_PHASE:-}" = worker ] && [ -f scripts/qa-owned.txt ]; then
    forbidden="$forbidden
$(cat scripts/qa-owned.txt)"
  fi
  # A QA-owned path in the worker's diff is only a violation if the WORKER
  # put it there. Once QA has reviewed, its tests and its verdict are in the
  # diff for good — so a flat ban made the worker phase unsatisfiable from
  # cycle two onward, with the only routes to green being to delete QA's
  # review or edit this gate. The first real run found that in one round.
  #
  # Authorship answers it exactly: QA commits as `qa`, the worker as
  # `delivery`. A QA path last touched by QA and clean in the working tree is
  # QA's work sitting where it belongs. Anything else is the worker reaching
  # into it, which is what this gate exists to stop.
  qa_paths=""
  [ "${FACTORY_PHASE:-}" = worker ] && [ -f scripts/qa-owned.txt ] &&
    qa_paths="$(cat scripts/qa-owned.txt)"

  is_qa_work() {   # is_qa_work <path>
    local p="$1" own
    while IFS= read -r own; do
      [ -n "$own" ] || continue
      case "$p" in "$own"*) ;; *) continue;; esac
      # Touched in the working tree? Then it is not a committed QA artefact.
      git diff --quiet -- "$p" 2>/dev/null || return 1
      git diff --quiet --cached -- "$p" 2>/dev/null || return 1
      [ "$(git log -1 --format=%an -- "$p" 2>/dev/null)" = qa ] && return 0
      return 1
    done <<< "$qa_paths"
    return 1
  }

  viol=""
  while IFS= read -r owned; do
    [ -n "$owned" ] || continue
    case "$owned" in \#*) continue;; esac
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      case "$f" in
        "$owned"*)
          is_qa_work "$f" && continue
          viol="$viol  $f (owned: $owned)"$'\n' ;;
      esac
    done <<< "$changed"
  done <<< "$forbidden"
  if [ -n "$viol" ]; then
    echo "FAIL: this task modified paths it does not own:" >&2
    printf '%s' "$viol" >&2
    exit 1
  fi
  echo "  ok   no forbidden path modified"
fi

# ---------------------------------------------------------------------------
# 9. CONTEXT BUDGETS
# ---------------------------------------------------------------------------
step "9  context budgets"
./scripts/check-doc-budgets.sh || fail "a doc is over its token budget"

# ---------------------------------------------------------------------------
# 10. THE TASK LOG
#
#     STATUS.md dies at merge and knowledge/ keeps no history, so without this
#     gate nothing records what a task TRIED and rejected. That is the most
#     expensive thing this system can lose: a dead end costs the next task the
#     full token price of walking into it again, and the data cannot be
#     backfilled — the anchor tests/unit/test_session.py:88 exists in the
#     agent's head for about four minutes.
#
#     Deterministic: greps, parses and git queries. NO MODEL SCORES THIS FILE.
#     A summary's failure mode is not verbosity, it is plausibility — it reads
#     well and omits the dead end — so a judge here would be the correlated
#     judge all over again, at the one place it would be hardest to notice.
#
#     Paid on every round of every task forever, so its cost is measured
#     (S15.31) rather than assumed: file parsing and a handful of git queries.
# ---------------------------------------------------------------------------
step "10 task log"
if [ "${FACTORY_SKIP_GATE10:-}" = 1 ]; then
  echo "  SKIP — gate 10 checks one task's log against one task's diff."
  echo "         A story branch carries several. merge-story.sh has already"
  echo "         checked every task's log says merged before landing here."
else
./scripts/check-handover.sh || fail "this task's log in logs/tasks/ is missing, incomplete, or drops something STATUS.md recorded"
fi

# ---------------------------------------------------------------------------
# 11. an acceptance test must be able to fail
#
# Gate 6 asks whether a test names the requirement; gate 5 asks whether it
# passes. Neither asks whether it asserts anything, so `assert True` under a
# REQ-ID docstring satisfied both — and that is exactly how this repo's own
# REQ-000 baseline was written. A requirement certified by a test that cannot
# fail is worse than one with no test, because the board reports it as covered.
#
# The command lives in factory.conf like every other gate command, so the one
# oracle still serves every project.
step "11 acceptance tests can fail"
if [ -n "${WEAK_TEST_CMD:-}" ]; then
  eval "$WEAK_TEST_CMD" || fail "an acceptance test cannot fail — it does not cover its requirement"
else
  echo "  skip no WEAK_TEST_CMD in factory.conf"
fi

# ---------------------------------------------------------------------------
# 12. the machine's own tests
#
# These existed and nothing ran them. demo/run.sh executes three of nineteen
# suites and checks.sh mentioned demo/ only in a comment, so sixteen suites —
# including every one written this session to hold the spec stage — ran only
# when somebody remembered to type the command. Three defects reached committed
# code with their tests sitting green and unexecuted on disk, which is the most
# expensive kind of test there is: it costs the writing and buys nothing.
#
# Measured at 114s for the full set against a 300s budget, with the other
# eleven gates taking 21s. It fits, and if it stops fitting that is worth
# knowing rather than worth hiding behind a subset.
step "12 the machine's own tests"
if [ -n "${MACHINE_TEST_CMD:-}" ]; then
  eval "$MACHINE_TEST_CMD" || fail "a demo/t suite failed — the machine's own rules are broken"
else
  echo "  skip no MACHINE_TEST_CMD in factory.conf"
fi

echo; echo "PASS — mergeable"
