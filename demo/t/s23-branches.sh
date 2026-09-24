#!/usr/bin/env bash
# S23 — the three-level branch hierarchy.
#   main  <-  story/<slug>  <-  feature/CARD-NNNN
# Each merge upward is a different authority, and the guards must say so.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "S23 · branch hierarchy"

# --- stamp-worktree cuts from the story branch, not main -----------------
P="$TMP/repo"
"$ROOT/setup/scaffold.sh" "$P" --type python >/dev/null
mkdir -p "$P/tasks/demo-story"
printf -- '---\ntask: "0042"\nstory: demo-story\ntitle: T\nclaims: [REQ-042]\n---\n' \
  > "$P/tasks/demo-story/0042-thing.md"
( cd "$P" || exit 1; git config user.email f@t; git config user.name f
  git add -A; git commit -q -m main ) >/dev/null 2>&1

out=$(cd "$P" || exit 1; HOME="$TMP" WORKTREE_ROOT="$TMP/wt" "$ROOT/setup/stamp-worktree.sh" CARD-0042 "REQ-042" 2>&1)
contains "S23.1  creates the story branch when absent" "story/demo-story" "$out"
contains "S23.2  cuts the task branch FROM the story branch" "from story/demo-story" "$out"
eq       "S23.3  story branch exists in the repo" "story/demo-story" \
         "$(git -C "$P" branch --list 'story/*' | tr -d ' *+')"
eq       "S23.4  task branch exists" "feature/CARD-0042" \
         "$(git -C "$P" branch --list 'feature/*' | tr -d ' *+')"
eq       "S23.5  the task branch is cut from the story branch" \
         "$(git -C "$P" rev-parse story/demo-story 2>/dev/null)" \
         "$(git -C "$P" rev-parse feature/CARD-0042 2>/dev/null)"

# rerun: the story branch is reused, not recreated
out=$(cd "$P" || exit 1; HOME="$TMP" WORKTREE_ROOT="$TMP/wt" "$ROOT/setup/stamp-worktree.sh" CARD-0042 "REQ-042" 2>&1)
contains "S23.6  a second run reuses the story branch" "story branch story/demo-story exists" "$out"

# --- a brief with no story is refused ------------------------------------
printf -- '---\ntask: "0043"\ntitle: NoStory\n---\n' > "$P/tasks/demo-story/0043-nostory.md"
out=$(cd "$P" || exit 1; HOME="$TMP" WORKTREE_ROOT="$TMP/wt" "$ROOT/setup/stamp-worktree.sh" CARD-0043 "REQ-043" 2>&1); rc=$?
eq       "S23.7  a brief with no 'story:' is refused, not guessed at" 1 "$rc"
contains "S23.8  ...and says which brief" "cannot read 'story:'" "$out"

# --- the push guard knows all three levels -------------------------------
H="$ROOT/hooks/pre-receive"
contains "S23.9  feature/* is open to a worker"        "refs/heads/feature/*" "$(cat "$H")"
contains "S23.10 story/* is refused to a worker"       "tech lead's to merge into" "$(cat "$H")"
contains "S23.11 main is refused to a worker"          "only the human merges to main" "$(cat "$H")"

# --- the oracle measures a task against its STORY branch -----------------
contains "S23.12 base_ref resolves the story branch" "story/\$story" "$(cat "$ROOT/scripts/lib.sh")"
contains "S23.13 ...from the brief, never the environment" "Never from the environment" \
         "$(cat "$ROOT/scripts/lib.sh")"
# BASE_REF is named in a comment explaining why it is refused. What must not
# exist is a read of it.
hits=$(grep -cE '\$\{?BASE_REF' "$ROOT/scripts/lib.sh" || true)
eq  "S23.14 no env var can redirect the base (finding B1 holds)" 0 "$hits"

summary
