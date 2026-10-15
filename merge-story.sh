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
#  WHO MAY RUN IT
#  MERGE_BY delegates the merge: `techlead` lets the tech lead land a green
#  story, `human` — the default — keeps it. Delegating it onto main is refused,
#  and the guard below says why at length, because the reason is not local.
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

# Who merges comes from the same file, and is READ THE SAME WAY — the source
# above has already defined it. merge-task.sh has never sourced factory.conf
# and parses the key with sed instead; the note there explains why. What must
# not happen is one script reading one key two ways.
MERGE_BY="${MERGE_BY:-human}"

# A DELEGATED MERGE MAY NOT LAND ON MAIN.
#
# The merge at the end of this script is a local `git update-ref`.
# hooks/pre-receive is the thing that stops `delivery` writing refs/heads/main,
# and it runs only on a push to the bare remote — an update-ref in the project
# checkout never goes near it. So with MERGE_BY=techlead and TRUNK=main the one
# guard that encodes "only the human merges to main" is not in this path at
# all, and the tech lead, which runs as delivery, would review the work and
# then land it: invariant 2, the agent that writes an artifact never accepts
# it, broken by a config key rather than by code.
#
# TRUNK exists precisely so this is not a trade-off. Point it at `integration`
# and the tech lead's merge does the job it is for — later stories can see the
# work at once — while main stays what a human blessed.
# MERGE_BY=product is a DIFFERENT case from techlead, and the difference is
# which account runs it. The refusal below exists because the tech lead runs as
# `delivery` — the account that wrote the code — so landing its own review on
# main is invariant 2 broken by a config key. Product runs as `product`, writes
# no code and reviews none; what it accepts is whether the story it specified
# is complete, and every task in it was already approved by an agent that is
# neither its author nor its specifier.
#
# That is still a real trade and worth naming: the constitution says only the
# human merges, and with this key set, a story reaches the trunk without one.
# What remains in front of it is every task's twelve gates, QA's acceptance
# test, and the tech lead's review of each.
if [ "$MERGE_BY" = "product" ]; then
  who="$(id -un)"
  if [ "$who" != product ] && [ "$who" != root ]; then
    fail "MERGE_BY=product, but this is running as '$who'. Only product may take that path."
  fi
  # The merge needs a worktree, which means writing .git — and setup/factory-adopt
  # hands .git to delivery outright rather than leaving product as its owner with
  # delivery in the group, which is what setup/10-ownership.sh does. So product
  # owns the project, owns this decision, and cannot write the one directory the
  # decision needs. git's own message for it is "could not create directory of
  # '.git/worktrees/...': Permission denied", which names neither the cause nor
  # the cure.
  if [ ! -w .git ]; then
    {
      echo "FAIL: MERGE_BY=product, but product cannot write .git."
      echo
      echo "  .git is $(stat -c '%U:%G %a' .git 2>/dev/null) — handed to delivery outright by"
      echo "  setup/factory-adopt. A merge needs a worktree, so it needs to write there."
      echo
      echo "  One command, as root, fixes it for this project:"
      echo "    sudo chown -R product:delivery '$(pwd)/.git' && sudo chmod -R g+w '$(pwd)/.git'"
      echo
      echo "  That is what setup/10-ownership.sh already does and factory-adopt does"
      echo "  not: product owns it, delivery writes it through the group, and both"
      echo "  halves of the factory can do their job."
    } >&2
    exit 1
  fi
fi

if [ "$MERGE_BY" = "techlead" ] && [ "$TRUNK" = "main" ]; then
  {
    echo "FAIL: factory.conf sets MERGE_BY=techlead and TRUNK=main. Refusing."
    echo
    echo "  This script merges with a local 'git update-ref'. The pre-receive"
    echo "  hook that forbids delivery from writing refs/heads/main only sees"
    echo "  pushes to the bare remote, so it would never see this one — and the"
    echo "  tech lead runs as delivery. It would be accepting its own work."
    echo
    echo "  Change one of the two keys in factory.conf:"
    echo "    TRUNK=integration   the tech lead lands there; main stays yours"
    echo "    MERGE_BY=human      you keep the merge; main stays the trunk"
  } >&2
  exit 1
fi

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
  # An array, so the glob expands at the assignment. Held as a string it is
  # literal there and only worked by being left unquoted at both use sites,
  # which cost the only two shellcheck suppressions in this file. A number with
  # no log leaves the pattern itself in logs[0], which is not a file, so the
  # FAIL below still fires — the same answer `ls` gave.
  logs=( "$WT/logs/tasks/$num"-*.md )
  if [ ! -f "${logs[0]}" ]; then
    echo "  FAIL  task $num has no log on this branch — it did not finish here" >&2
    MISSING=1; continue
  fi
  st=$(sed -n 's/^status: *//p' "${logs[0]}" | head -1)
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
