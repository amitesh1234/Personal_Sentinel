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
# Accept 0003 or CARD-0003 and cut ONE spelling either way. board.py builds
# the name it looks for as "feature/CARD-<number>"; gate 8 diffs against that
# branch. Taking $ID verbatim let `stamp-worktree.sh 0003` create
# feature/0003, which the board never found — the task stayed `draft` and the
# only action ever offered was Start, however far the worker got.
NUM="${ID#CARD-}"
BRANCH="feature/CARD-$NUM"
REQS="${2:?needs the REQ-IDs this card claims}"
# The repo under management is the CURRENT directory, not wherever this
# script happens to live. Deriving it from $0 means a copy of the factory
# scaffolds branches in its OWN repo while you stand in another one — the
# same mistake the gates made when they cd'd to their own root.
REPO="${FACTORY_REPO:-$(pwd)}"
git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || {
  echo "FAIL: $REPO is not a git repository" >&2; exit 1; }
# Default to the INVOKING USER'S home. The repo's parent is the human's home
# directory, which delivery can traverse but not write — the worker's
# workspace belongs in the worker's own home.
# ...and under the PROJECT, because a task number is unique within a project
# and nowhere else. Every project numbers its first task 0001, so a global
# $HOME/worktrees/0001 is claimed by whichever project got there first — and
# the second one inherits a .git pointer into a repository that may since have
# been archived: "fatal: not a git repository .../rag-api/.git/worktrees/0001",
# every fifteen seconds, forever, on a task that had done nothing wrong.
WT="${WORKTREE_ROOT:-$HOME/worktrees}/$(basename "$REPO")/$ID"

[ "$(id -un)" = delivery ] || echo "  warn: not running as delivery — the worktree will be owned by $(id -un)" >&2

mkdir -p "$(dirname "$WT")"
# Three levels, and each merge upward is a different person's job:
#
#   main                    <- ONLY the human merges here, after PR review
#    └── story/<slug>       <- tech lead merges task branches here
#         └── feature/CARD-NNNN   <- the worker's branch
#
# A task is cut from its STORY branch, not from main, so sibling tasks in the
# same story see each other's landed work and gate 8 measures each diff
# against the right parent.
# Resolve the brief FIRST and say so if it is missing. Folding the find into
# the sed means an empty result hands sed an empty filename, and `set -e`
# kills the script before it can tell you which of the two things went wrong.
BRIEF="$(find "$REPO/tasks" -name "${ID#CARD-}-*.md" -print -quit 2>/dev/null || true)"
if [ -z "$BRIEF" ]; then
  echo "FAIL: no task brief for $ID under $REPO/tasks/ — expected ${ID#CARD-}-<slug>.md" >&2
  exit 1
fi
STORY="$(sed -n 's/^story: *//p' "$BRIEF" | head -1)"
if [ -z "$STORY" ]; then
  echo "FAIL: cannot read 'story:' from $BRIEF — a task must name the story it belongs to" >&2
  exit 1
fi
PARENT="story/$STORY"

# The story tip as it stands BEFORE this stamp touches anything. Read here
# and nowhere else: the stamper makes TWO commits — the brief, then the
# claim — so a reading taken between them makes the fast-forward test
# below structurally unsatisfiable, which is how it came to leave the
# story branch behind on every task and hand the worker a gate 8 it was
# forbidden to fix.
STORY_WAS="$(git -C "$REPO" rev-parse "$PARENT" 2>/dev/null || echo none)"

if ! git -C "$REPO" rev-parse --verify -q "$PARENT" >/dev/null 2>&1; then
  git -C "$REPO" branch "$PARENT" main
  echo "  new  story branch $PARENT (from main)"
else
  echo "  ok   story branch $PARENT exists"
fi

if [ -d "$WT" ]; then
  echo "  ok   worktree already at $WT"
  # Then catch the branch up with the story, not just its machine.
  #
  # Gate 8's base is the story TIP (scripts/lib.sh), so a branch cut at an
  # older commit goes red the moment siblings land: every file the story
  # gained since reads as a path this task "modified but does not own".
  # 0008 is 41 commits behind and fails gate 8 listing acceptance tests and
  # task briefs it never went near.
  #
  # The human ruled on this in answers/CARD-0008.md -- catching the branch
  # up is the merge step's job, not the worker's, so leave the flagged paths
  # alone and hand the card on. The worker obeyed and stopped; nothing then
  # caught the branch up, so it stalled and was never handed on. This is the
  # half of that decision nobody implemented.
  #
  # A MERGE, never a reset: the task's own commits have to survive. On a
  # conflict the branch is left exactly as it was -- a conflict is a real
  # decision and not one to take unattended -- and the machine refresh below
  # still runs so at least the routing is current.
  if [ "$STORY_WAS" != none ] \
     && ! git -C "$WT" merge-base --is-ancestor "$PARENT" HEAD 2>/dev/null; then
    _behind=$(git -C "$WT" rev-list --count "HEAD..$PARENT" 2>/dev/null || echo 0)
    if git -C "$WT" merge --no-edit --no-ff \
         -m "$ID: catch up with $PARENT ($_behind commit(s))" "$PARENT" >/dev/null 2>&1; then
      echo "  ok   caught $BRANCH up with $PARENT ($_behind commit(s))"
    else
      git -C "$WT" merge --abort >/dev/null 2>&1 || true
      echo "  warn $BRANCH is $_behind behind $PARENT and the catch-up conflicts — left alone"
    fi
  fi
  # A worktree is a checkout, so the machine a task RUNS is the machine that
  # was committed when its branch was cut -- dispatch.sh invokes
  # `( cd "$wt" && ./run.sh )`. An in-flight task therefore keeps executing
  # the oracle, the loop and the routing it was born with, and every later
  # fix is invisible to it.
  #
  # That is why 0015 asked one question 25 times. Its worktree held a run.sh
  # predating the route that hands a disputed acceptance test to QA, so the
  # route was not failing to fire -- it was not in the file at all. Three
  # tech-lead rulings said "hand it back to QA" and nothing was able to.
  #
  # Taken FROM $PARENT, so the content matches the story branch exactly and
  # the task's diff against its own base still shows nothing product-owned.
  # Gate 8 stays as strict as it was.
  _mach=()
  for _f in checks.sh ralph.sh qa.sh run.sh product.sh qa-lead.sh techlead.sh \
            merge-story.sh merge-task.sh constitution.md; do
    if git -C "$WT" cat-file -e "$PARENT:$_f" 2>/dev/null; then
      _mach+=("$_f")
    fi
  done
  for _d in scripts lib hooks .agents/roles setup; do
    while IFS= read -r _line; do
      [ -n "$_line" ] && _mach+=("$_line")
    done < <(git -C "$WT" ls-tree -r --name-only "$PARENT" -- "$_d" 2>/dev/null || true)
  done
  if [ "${#_mach[@]}" -gt 0 ]; then
    git -C "$WT" checkout "$PARENT" -- "${_mach[@]}" 2>/dev/null || true
    if git -C "$WT" diff --cached --quiet -- "${_mach[@]}" 2>/dev/null; then
      echo "  ok   machine already current with $PARENT"
    elif git -C "$WT" -c user.name=product -c user.email=product@factory \
           commit -q -m "$ID: refresh the machine from $PARENT" -- "${_mach[@]}" 2>/dev/null; then
      echo "  ok   machine refreshed from $PARENT"
    else
      echo "  warn could not refresh the machine from $PARENT"
    fi
  fi
else
  git -C "$REPO" worktree add -q -B "$BRANCH" "$WT" "$PARENT"
  echo "  new  worktree $WT on $BRANCH (from $PARENT)"
fi

# .card-reqs is the ONE per-card input. The worker cannot edit it: gate 8
# guards it, and the oracle hard-fails when it is empty or missing.
#
# It has to be COMMITTED, not merely written. Gate 8 diffs the worktree
# against the story branch, and .card-reqs is product-owned — so a stamp that
# leaves it as a pending modification hands the worker a repo where gate 8 can
# never go green and which the worker is forbidden to fix. The first real
# agent run stopped on exactly that and asked, which is the correct behaviour
# and also the reason this comment exists.
#
# Committed on the STORY branch, before the diff base is taken: putting it on
# the feature branch would still show as a change against the story.
# One journal, reachable by both names.
#
# It lives in the project so a worktree and its repo cannot keep two accounts
# of one task. But QA runs IN the worktree and writes `review/<n>.md` the
# obvious way, so its cycle-2 [READY] landed in the checkout while run.sh read
# the project copy, found cycle 1's [SCOPE] still last, and escalated a
# question that had already been answered.
#
# A symlink makes both spellings the same file, which is cheaper than teaching
# every writer which one is real and then relying on it. review/ is gitignored,
# so nothing in the branch sees it.
rm -rf "$WT/review"
ln -s "$REPO/review" "$WT/review"

# answers/ for the same reason, and it bit harder: a human's answer written
# after the worktree was stamped never reached the worker at all, so the loop
# ran to green on a decision the human had overruled.
rm -rf "$WT/answers"
ln -s "$REPO/answers" "$WT/answers"

# The story and the brief, onto the branch.
#
# Intake writes requirements/<story>.md and tasks/<story>/<NNNN>-*.md into the
# project WORKING TREE and cannot commit them: the web server runs as product
# and .git belongs to delivery, so product has no way to make a commit at all.
# A worktree materialises only committed content, so the first story added
# through the UI reached the worker as a task claiming REQ-005 and REQ-006 with
# no requirement text and no brief — and the worker, correctly, refused to
# invent them and stopped.
#
# So the stamp carries them across. This runs as delivery in a worktree it
# owns, which is the only actor here that can commit at all. Committed as
# product, alongside .card-reqs and for the same reason: product-owned files
# left pending are a gate-8 violation the worker is forbidden to fix.
for src in "$REPO/requirements/$STORY.md" "$REPO/tasks/$STORY"/"$NUM"-*.md; do
  [ -f "$src" ] || continue
  rel="${src#"$REPO"/}"
  mkdir -p "$WT/$(dirname "$rel")"
  cp "$src" "$WT/$rel"
  git -C "$WT" add -- "$rel"
done
if ! git -C "$WT" diff --cached --quiet -- requirements tasks 2>/dev/null; then
  git -C "$WT" -c user.name=product -c user.email=product@factory \
      commit -q -m "$ID: the story and the brief" -- requirements tasks
  echo "  ok   carried requirements/$STORY.md and the brief onto $BRANCH"
fi

printf '%s\n' "$REQS" > "$WT/.card-reqs"
git -C "$WT" add .card-reqs

# STATUS.md is this task's memory between rounds, and a worktree cut from the
# story branch inherits the LAST task's memory instead of starting with none.
#
# That is not cosmetic. `card_id()` reads STATUS.md first, so gate 10 bound
# itself to the previous task: it looked up that task's log, compared THIS
# task's .card-reqs against that task's req_ids, and failed four ways on a
# worktree where nobody had done anything yet. The worker would also have
# opened on a Done list of work it never did and a Remaining list telling it
# to finish the previous task's loose ends.
#
# The CARD- prefix is load-bearing: card_id() greps STATUS.md for CARD-NNNN,
# and its fallbacks do not save you. A bare `0002` there sends it to the branch
# name, where `CARD-0002` does not start with a digit and matches nothing, and
# then to logs/tasks/ — which at that moment holds exactly one file, the
# PREVIOUS task's log. It reads 0001 and everything downstream is wrong.
#
# So the stamp resets it. Same shape scaffold.sh writes, with this task's id
# and requirements filled in, committed in the same commit as .card-reqs and
# for the same reason: a pending modification is one the worker inherits as
# its own uncommitted mess.
cat > "$WT/STATUS.md" <<MD
# STATUS.md

### Card
CARD-$NUM · $REQS

### Done

### Remaining
- [ ] nothing yet

### Rejected approaches
<!-- NEVER trimmed. Every entry must name an OBSERVABLE failure: a test name,
     a file:line, or an error string. "didn't work" fails the lint. -->
- none

### Assumptions
- none

### Blocked
- none

### Next single action
Nothing in progress.
MD
git -C "$WT" add STATUS.md

if ! git -C "$WT" diff --cached --quiet -- .card-reqs STATUS.md; then
  git -C "$WT" -c user.name=product -c user.email=product@factory \
      commit -q -m "$ID: claims $REQS; STATUS.md reset for this task" \
      -- .card-reqs STATUS.md
    # Move the story branch by EXACTLY this stamp and nothing else.
    #
    # It used to move to the task branch's TIP, which on a first stamp is the
    # same thing and on a re-stamp is not: the tip then carries the task's own
    # commits. The next task cut from the story branch therefore inherited work
    # that had been neither merged nor approved — observed directly, 0005 was
    # cut from 0004 mid-review and carried the very acceptance test the tech
    # lead had just rejected, while 0004's correction for it was absent. Gate 6
    # then credited 0005's requirement to that inherited file, so a task passed
    # REQ coverage on a sibling's stale test.
    #
    # Worse in principle: the dependency gate defines "landed" as merged into
    # the story branch, and this made work landed with no merge at all.
    #
    # Fast-forward only, and only when this commit sits directly on the story
    # tip read a moment ago. A diverged task branch leaves the story branch
    # alone — merge-task.sh is the only thing that may advance it with a
    # task's work, and only after the tech lead has approved it.
    # The story branch may absorb this stamp's SCAFFOLDING and must never
    # absorb a task's WORK. Authorship is what tells them apart: everything
    # the stamper writes is product's, everything the pair writes is
    # delivery's or qa's. So fast-forward exactly when every commit added
    # since STORY_WAS is product's — true on a first stamp, false the moment
    # the branch carries a round of work, which is the re-stamp case that
    # dragged task 0004's unapproved commits onto the story branch and left
    # task 0005 building on a rejected test.
    #
    # Testing "is this commit directly on the story tip" instead was wrong in
    # the other direction: never true, so the branch never moved, so gate 8
    # charged the worker for product's own two commits.
    if [ -z "$(git -C "$WT" log --format='%an' "$STORY_WAS..HEAD" 2>/dev/null \
               | grep -v '^product$' || true)" ]; then
      git -C "$REPO" branch -f "$PARENT" "$(git -C "$WT" rev-parse HEAD)"
      echo "  ok   .card-reqs = $REQS, STATUS.md reset (committed, $PARENT moved to it)"
    else
      echo "  ok   .card-reqs = $REQS, STATUS.md reset (committed; $PARENT left alone —"
      echo "       this branch carries work, which only a merge may land)"
    fi
else
  echo "  ok   .card-reqs = $REQS, STATUS.md already current"
fi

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
