#!/usr/bin/env bash
# ============================================================================
#  merge-task.sh — land a finished task on its story branch.
#
#  Usage: merge-task.sh <task-id>
#
#  The tech lead's step: task -> story. Only a human merges story -> main.
#
#  It does three things, and the third is the one that kept being forgotten:
#  verify the full oracle, merge --no-ff so the merge is countable, and STAMP
#  THE TASK LOG `status: merged`. That field is what board.py reads first when
#  deriving status — without it a merged task keeps reporting `working`,
#  because its feature branch still exists and nothing else observable has
#  changed. Merging by hand left exactly that: a card that had shipped and
#  still said in progress.
# ============================================================================
set -euo pipefail

ID="${1:?usage: merge-task.sh <task-id>}"
NUM="${ID#CARD-}"
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

BRIEF="$(find tasks -name "${NUM}-*.md" -print -quit)"
[ -n "$BRIEF" ] || { echo "FAIL: no task brief for $NUM" >&2; exit 1; }
STORY="$(sed -n 's/^story: *//p' "$BRIEF" | head -1)"
BRANCH="feature/CARD-$NUM"
PARENT="story/$STORY"
LOG="logs/tasks/${NUM}-$(basename "$BRIEF" .md | cut -d- -f2-).md"
[ -f "$LOG" ] || LOG="$(find logs/tasks -name "${NUM}-*.md" -print -quit)"

git rev-parse --verify -q "$BRANCH" >/dev/null || { echo "FAIL: no $BRANCH" >&2; exit 1; }

# The tech lead's verdict — required only where the tech lead is the merger.
#
# techlead.sh --review writes exactly one of [APPROVE] [PREFERENCE]
# [WEAK-TEST:REQ-###] [REWORK:<task>] [SPLIT-WRONG] into review/<NNNN>.md once
# QA has passed the task. The first two let it proceed; the other three send it
# back. Nothing stopped a sent-back task being merged anyway, which makes the
# whole review advice rather than a gate — the same defect grade-review.py
# exists to close one level down, where a REWORK that named nothing used to
# block a merge on taste.
#
# WHY IT IS CONDITIONAL AND NOT SIMPLY ON
# Tasks 0001-0005 in the live projects landed before the tech lead existed.
# They have no verdict and never will, so an unconditional requirement refuses
# every one of them the next time anyone re-runs this. And invariant 2 holds
# either way: under MERGE_BY=human the acceptance is the human's own, made
# outside this script, and a script that starts answering "no" to the human
# holding the keyboard gets worked around, which costs more than the check
# buys. So — under `techlead` the verdict is the only acceptance there is and
# is required; under `human` it is reported and never fatal.
#
# MERGE_BY is PARSED here, not sourced. This file has never read factory.conf,
# and sourcing it under `set -e` would pull ~15 unrelated names (TRUNK,
# MAX_SECONDS, WORKER_MODEL, ...) into a script half-way through computing
# BRANCH/PARENT/LOG, and would turn a typo in the conf into a failed merge.
# merge-story.sh already sources it, so its guard reads the sourced value
# instead. One convention per file, each the one the file already had.
MERGE_BY="$(sed -n 's/^[[:space:]]*MERGE_BY=//p' ./factory.conf 2>/dev/null | tail -1 || true)"
MERGE_BY="${MERGE_BY%%#*}"                               # a trailing comment
MERGE_BY="${MERGE_BY%"${MERGE_BY##*[![:space:]]}"}"      # and the space before it
MERGE_BY="${MERGE_BY//\"/}"                              # the quotes a source would have eaten
MERGE_BY="${MERGE_BY//\'/}"
MERGE_BY="${MERGE_BY:-human}"

# Captured, then matched. Piping this into `grep -q` SIGPIPEs the upstream
# grep, pipefail reports 141, and under `set -e` a sound task would die here
# with no message at all. `tail -1` because the LAST verdict is the live one:
# a task sent back and re-reviewed carries both.
RJOURNAL="review/$NUM.md"
VERDICT="$(grep -E '^[[:space:]]*\[(APPROVE|PREFERENCE|WEAK-TEST|REWORK|SPLIT-WRONG)[]:]' \
             "$RJOURNAL" 2>/dev/null | tail -1 || true)"
VERDICT="${VERDICT#"${VERDICT%%[![:space:]]*}"}"   # ltrim — QA indents, grade-review.py does not
# Just the bracketed tag, for the one-line messages below. Meaningless when
# VERDICT is empty, and the branch that handles that never reads it. An
# assignment and not `[ -n ... ] && TAG=...`: that form returns 1 on an empty
# verdict and `set -e` would end the run there, silently, on the one path that
# is supposed to be the quiet legacy case.
TAG="${VERDICT%%]*}]"

case "$VERDICT" in
  \[APPROVE\]*|\[PREFERENCE\]*)
    echo "  tech lead: $TAG" ;;
  "")
    if [ "$MERGE_BY" = "techlead" ]; then
      echo "FAIL: $NUM has no tech lead verdict in $RJOURNAL, and factory.conf" >&2
      echo "      says MERGE_BY=techlead — here that review IS the acceptance." >&2
      echo "      Run ./techlead.sh --review $NUM first." >&2
      exit 1
    fi ;;
  *)
    if [ "$MERGE_BY" = "techlead" ]; then
      echo "FAIL: the tech lead sent $NUM back — $TAG" >&2
      echo "      $VERDICT" >&2
      echo "      MERGE_BY=techlead, so that is the last word. Fix what it names," >&2
      echo "      then re-run ./techlead.sh --review $NUM." >&2
      exit 1
    fi
    echo "  note: the tech lead sent $NUM back ($TAG) and MERGE_BY=human, so" >&2
    echo "        overruling it is yours to do. Merging." >&2 ;;
esac

WT="${WORKTREE_ROOT:-$HOME}/wt-merge-$NUM"
rm -rf "$WT"
git worktree add -q "$WT" "$PARENT"
cleanup() { git worktree remove --force "$WT" >/dev/null 2>&1 || true; }
trap cleanup EXIT

cd "$WT"
if ! git -c user.name=techlead -c user.email=techlead@factory \
     merge --no-ff "$BRANCH" -m "Merge CARD-$NUM: $(sed -n 's/^title: *//p' "$ROOT/$BRIEF" | head -1)"; then
  # logs/tasks/index.md is DERIVED — check-handover.sh --emit-index rebuilds it
  # from the task logs, and gate 10's H15 checks it against exactly that
  # regeneration. Every task appends its own line, so any two tasks that run
  # before either merges conflict there, every time. A derived file must never
  # be able to block a merge: there is nothing to decide, only something to
  # recompute. The first pair of tasks landed in the same hour hit it.
  #
  # Anything else conflicting IS a real disagreement about the work, and stays
  # a refusal.
  conflicts="$(git diff --name-only --diff-filter=U)"
  if [ "$conflicts" = "logs/tasks/index.md" ]; then
    echo "  the only conflict is the derived task index — regenerating it"
    "$ROOT/scripts/check-handover.sh" --emit-index > logs/tasks/index.md
    git add logs/tasks/index.md
    git -c user.name=techlead -c user.email=techlead@factory \
        commit -q --no-edit
  else
    echo "FAIL: CARD-$NUM does not merge cleanly into $PARENT:" >&2
    printf '  %s\n' $conflicts >&2
    git merge --abort 2>/dev/null || true
    exit 1
  fi
fi

# The stamp. Derived state cannot see a merge — the branch still exists and
# every file is unchanged — so this is a DECISION and is stored, like the
# assignment journal.
# Resolved HERE, inside the worktree. It was computed back in $ROOT, where a
# task's log does not exist — it is written on the branch — so LOG came back
# empty and the guard skipped the stamp without a word. Every task merged so
# far still read `status: in-progress`, and merge-story.sh found it on its
# first run by refusing to merge a story whose tasks had not finished.
LOG="$(find logs/tasks -name "${NUM}-*.md" -print -quit 2>/dev/null)"
if [ -z "${LOG:-}" ]; then
  echo "FAIL: no task log for $NUM on $BRANCH — the task did not finish here" >&2
  exit 1
fi
if [ -f "$LOG" ]; then
  # Replace the key, or insert it when the log never had one. sed's s///
  # only rewrites a line that exists, and the worker's handover front matter
  # does not emit `status:` -- only the scaffolded baseline log does. So this
  # matched nothing, changed nothing, and printed its success line regardless.
  # Fourteen tasks landed in slugify's story branch still reading unmerged,
  # which made merge-story.sh refuse the story forever: that step was not
  # untried, it was unreachable.
  #
  # The key belongs in the YAML front matter, so an insert goes before the
  # CLOSING `---` of the first block -- never appended to the body, where no
  # parser would think to look for it.
  if grep -q '^status: ' "$LOG"; then
    sed -i 's/^status: .*/status: merged/' "$LOG"
  else
    awk 'BEGIN{d=0} /^---$/{d++; if(d==2){print "status: merged"}} {print}' \
      "$LOG" > "$LOG.stamp" && mv "$LOG.stamp" "$LOG"
  fi
  # Assert it rather than trust it. A stamp that silently does nothing is the
  # precise failure being fixed here, and it cost a story branch.
  if ! grep -q '^status: merged$' "$LOG"; then
    echo "FAIL: could not stamp status: merged into $LOG" >&2
    exit 1
  fi
  git add "$LOG"
  git -c user.name=techlead -c user.email=techlead@factory \
      commit -q -m "CARD-$NUM: mark the task log merged"
  echo "  stamped $LOG status: merged"
fi

# Journal it in the PROJECT's review thread, not the story branch's copy.
# The board reads the checked-out branch — main — so a note that exists only
# on story/ is a note it cannot see. And hand the task to the human while we
# are here: it is waiting on them now, and leaving it on the worker's desk
# shows the worker busy with work that is finished.
cd "$ROOT"
mkdir -p review
{
  printf '%s %s :: merged by the tech lead; awaiting the human merge to main\n' \
         "[ASSIGN]" "human"
  printf '%s %s\n' "[MERGED]" "$PARENT"
} >> "review/$NUM.md"
echo "  journalled: task $NUM is now with the human"

echo "  $BRANCH merged into $PARENT"
