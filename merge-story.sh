#!/usr/bin/env bash
# ============================================================================
#  merge-story.sh — take a finished story to main.
#
#  Usage: merge-story.sh <story-slug> [--dry-run]
#
#  WHY THIS IS NOT merge-task.sh
#  A task's diff is guarded by gate 8: the worker may not touch product-owned
#  paths. A STORY branch legitimately contains them — the stamper commits the
#  requirement, the brief and .card-reqs onto it, as product. So gate 8 reports
#  requirements/ and tasks/ against a story and is right to, which means the
#  oracle cannot be run whole here. Without this script the merge was done by
#  hand on `pytest` alone, with nothing checking the rest.
#
#  So: every gate EXCEPT 8, plus the thing gate 8 would have told us — that
#  each task merged into this story passed its own gate 8 before it landed.
#  That is a stronger claim than re-running it here could make, because it was
#  checked against each task's own diff base.
#
#  WHY IT RUNS IN A WORKTREE
#  The project checkout cannot be merged in by anybody: its root is
#  product-owned and sticky so delivery cannot unlink STATUS.md, scripts/ is
#  product-owned so delivery cannot replace quarantine.txt, and .git belongs to
#  delivery so product cannot write objects. No single user can do it there.
#  A worktree under the runner's own home is theirs throughout.
#
#  IT DOES NOT PUSH AND IT DOES NOT DECIDE. The human runs it.
# ============================================================================
set -uo pipefail

STORY="${1:?usage: merge-story.sh <story-slug> [--dry-run]}"
DRY="${2:-}"
BRANCH="story/$STORY"
REPO="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
cd "$REPO" || exit 1

fail() { echo "FAIL: $*" >&2; exit 1; }

# Where a finished story lands. Merging used to mean two different things at
# once — "other agents may now see this" and "this is blessed to ship" — and
# welding them together put a human merge on the critical path of every later
# story: story B cuts from main, story A is done but unmerged, so B cannot see
# A's code and check-intake correctly refuses B's criteria as UNREACHABLE.
#
# TRUNK is the first meaning. It defaults to main, so a project that never sets
# it behaves exactly as before; set it to `integration` and a green story is
# visible to every later story at once while main stays what a human blessed.
[ -f ./factory.conf ] && . ./factory.conf
TRUNK="${TRUNK:-main}"
git rev-parse --verify -q "$TRUNK" >/dev/null 2>&1 ||
  fail "TRUNK is '$TRUNK' and that branch does not exist — create it or unset TRUNK"

git rev-parse --verify -q "$BRANCH" >/dev/null 2>&1 || fail "no branch $BRANCH"
AHEAD=$(git rev-list --count "$TRUNK..$BRANCH")
[ "$AHEAD" -gt 0 ] || fail "$BRANCH is not ahead of $TRUNK — nothing to merge"

# A story may say it needs another. Without this the only signal was a worker
# failing to find code that exists on a branch nobody merged.
BRIEF_REQ="requirements/$STORY.md"
if [ -f "$BRIEF_REQ" ]; then
  for dep in $(sed -n 's/^depends: *//p' "$BRIEF_REQ" | tr -d '[],' ); do
    [ -n "$dep" ] || continue
    if ! git merge-base --is-ancestor "story/$dep" "$TRUNK" 2>/dev/null; then
      fail "$STORY depends on '$dep', which is not on $TRUNK yet — merge that first"
    fi
  done
fi

WT="${WORKTREE_ROOT:-$HOME}/wt-story-$STORY"
cleanup() { git worktree remove --force "$WT" >/dev/null 2>&1 || true; }
trap cleanup EXIT
git worktree add -q "$WT" "$BRANCH" || fail "cannot check out $BRANCH"

echo "── every task that landed here passed its own gate 8 ──"
MISSING=0
while IFS= read -r t; do
  [ -n "$t" ] || continue
  num="$(basename "$t" | cut -d- -f1)"
  log="$WT/logs/tasks/$num"-*.md
  # shellcheck disable=SC2086
  if ! ls $log >/dev/null 2>&1; then
    echo "  FAIL  task $num has no log on this branch — it did not finish here" >&2
    MISSING=1; continue
  fi
  # shellcheck disable=SC2086
  st=$(sed -n 's/^status: *//p' $log | head -1)
  case "$st" in
    merged|landed|completed) echo "  ok    task $num ($st)" ;;
    *) echo "  FAIL  task $num is '$st', not merged" >&2; MISSING=1 ;;
  esac
done < <(ls "$WT/tasks/$STORY" 2>/dev/null)
[ "$MISSING" -eq 0 ] || fail "a task on this story did not finish"

# Catch the branch up with main BEFORE judging it.
#
# A story branch carries the machine as it was when the branch was cut, so the
# oracle that runs here is whatever that branch froze — and on the first real
# use it did not know FACTORY_SKIP_GATE8 and failed on product's own commits.
# More importantly, a story is about to become main: judging it against an
# older oracle than main's answers the wrong question. Standard practice too —
# catch up, then merge up.
#
# A conflict here is the human's to resolve. This script will not guess.
echo "── catching $BRANCH up with $TRUNK ──"
if ! git -C "$WT" -c user.name=product -c user.email=product@factory \
     merge --no-ff -q "$TRUNK" -m "Catch $BRANCH up with $TRUNK before merging it back"; then
  fail "$BRANCH conflicts with $TRUNK — resolve it yourself, this script will not guess"
fi
git update-ref "refs/heads/$BRANCH" "$(git -C "$WT" rev-parse HEAD)"

echo "── the oracle, every gate but 8 ──"
( cd "$WT" && FACTORY_SKIP_GATE8=1 ./checks.sh ) ; rc=$?
[ "$rc" -eq 0 ] || fail "the oracle refuses $BRANCH"

if [ "$DRY" = "--dry-run" ]; then
  echo "dry run: $BRANCH is mergeable ($AHEAD commits). Nothing merged."
  exit 0
fi

MAIN="${WORKTREE_ROOT:-$HOME}/wt-trunk-$STORY"
git worktree add -q --detach "$MAIN" "$TRUNK" || fail "cannot check out $TRUNK"
if ! git -C "$MAIN" -c user.name=product -c user.email=product@factory \
     merge --no-ff -q "$BRANCH" -m "Story: $STORY

$AHEAD commits. Every task on this branch passed its own full oracle before it
landed here, and every gate but 8 passes on the branch itself — 8 guards a
task's diff, not a story's, and a story legitimately carries the product-owned
files the stamper committed onto it."; then
  git worktree remove --force "$MAIN" >/dev/null 2>&1
  fail "merge conflicted — resolve it yourself, this script will not guess"
fi
NEW=$(git -C "$MAIN" rev-parse HEAD)
git worktree remove --force "$MAIN" >/dev/null 2>&1
git update-ref "refs/heads/$TRUNK" "$NEW"
echo "merged $BRANCH into $TRUNK ($NEW)"
if [ "$TRUNK" != "main" ]; then
  echo "NOTE: $TRUNK is not main. Later stories see this now; shipping it is a"
  echo "      separate human step — git merge $TRUNK into main when you choose."
fi
