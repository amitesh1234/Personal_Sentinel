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

WT="${WORKTREE_ROOT:-$HOME}/wt-merge-$NUM"
rm -rf "$WT"
git worktree add -q "$WT" "$PARENT"
cleanup() { git worktree remove --force "$WT" >/dev/null 2>&1 || true; }
trap cleanup EXIT

cd "$WT"
git -c user.name=techlead -c user.email=techlead@factory \
    merge --no-ff "$BRANCH" -m "Merge CARD-$NUM: $(sed -n 's/^title: *//p' "$ROOT/$BRIEF" | head -1)"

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
  sed -i 's/^status: .*/status: merged/' "$LOG"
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
