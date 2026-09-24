#!/usr/bin/env bash
# ============================================================================
#  stamp-worktree.sh — give a card its own checkout
#
#  Why a worktree and not a branch in the main checkout: `git checkout` has to
#  write across the whole tree, but product owns requirements/ and tasks/ while
#  delivery owns src/ and knowledge/ — so NEITHER user can switch branches in
#  the shared checkout. Learned the hard way on CARD-0001.
#
#  The worktree is delivery-owned end to end. The filesystem boundary lives in
#  the main checkout (where criterion 3 is demonstrated); inside the worktree
#  gate 8 is what stops a card touching paths it does not own, and gate 8 reads
#  the diff, so ownership is not what enforces it there.
#
#  Run as delivery. Deterministic, no model.
# ============================================================================
set -euo pipefail

ID="${1:?usage: stamp-worktree.sh <card-id> \"REQ-001 REQ-002\"}"
REQS="${2:?needs the REQ-IDs this card claims}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
# Default to the INVOKING USER'S home. The repo's parent is the human's home
# directory, which delivery can traverse but not write — the worker's
# workspace belongs in the worker's own home.
WT="${WORKTREE_ROOT:-$HOME/worktrees}/$ID"

[ "$(id -un)" = delivery ] || echo "  warn: not running as delivery — the worktree will be owned by $(id -un)" >&2

mkdir -p "$(dirname "$WT")"
if [ -d "$WT" ]; then
  echo "  ok   worktree already at $WT"
else
  git -C "$REPO" worktree add -q -B "feature/$ID" "$WT" main
  echo "  new  worktree $WT on feature/$ID (from main)"
fi

# .card-reqs is the ONE per-card input. The worker cannot edit it: gate 8
# guards it, and the oracle hard-fails when it is empty or missing.
printf '%s\n' "$REQS" > "$WT/.card-reqs"
echo "  ok   .card-reqs = $REQS"

# A card's acceptance tests are written BEFORE its code, so they fail until
# the card lands. Keeping them on main would leave main red for the whole life
# of the card — and "checks.sh green on main" is a hard gate, not a nicety.
# They wait in .pending-tests/ and are dealt into the worktree here.
STORY="$(sed -n 's/^story: *//p' "$(find "$REPO/tasks" -name "$ID-*.md" -o -name "${ID#CARD-}-*.md" 2>/dev/null | head -1)" 2>/dev/null)"
for d in "$REPO"/.pending-tests/*/; do
  [ -d "$d" ] || continue
  name="$(basename "$d")"
  if [ -z "$STORY" ] || [ "$name" = "${STORY//-/_}" ] || [ "$name" = "$STORY" ]; then
    mkdir -p "$WT/tests/acceptance"
    cp -r "$d" "$WT/tests/acceptance/"
    echo "  ok   dealt acceptance tests: $name"
  fi
done

# The card's own loop log lives beside it, not in the product-owned logs/.
mkdir -p "$WT/.ralph"
echo
echo "launch it with:"
echo "  cd $WT && ./ralph.sh $ID"
