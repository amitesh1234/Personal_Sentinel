#!/usr/bin/env bash
# ============================================================================
#  dispatch.sh — pick up queued tasks and run them.
#
#  Usage: dispatch.sh [--once]
#
#  The Start button writes an intent into the journal; it cannot run anything,
#  because the web server is `product` and only `delivery` may run a worker.
#  This is the other half: a loop that reads the same journal and acts on it.
#
#  WHY IT POLLS RATHER THAN BEING CALLED
#  Being called means the caller holds the power to start work. The queue is
#  the journal — a file the UI can already append to and the board already
#  reads — so nothing new has to be trusted, and a start request survives this
#  process dying, being restarted, or never having run at all.
#
#  ONE TASK AT A TIME, PER DESK
#  A second worker on the same desk would be two agents editing one worktree.
#  The check is a live process, not a flag: a flag left behind by a crash
#  blocks the queue forever, and a process either exists or it does not.
#
#  IT NEVER MERGES. `run.sh` hands a finished task to the human and stops.
# ============================================================================
set -uo pipefail

ROOT="${FACTORY_PROJECTS:-/home/product/.factory/projects}"
FACTORY="${FACTORY_REPO:-/home/root-exp/multiagent}"
EVERY="${DISPATCH_INTERVAL:-15}"
ONCE=0
[ "${1:-}" = "--once" ] && ONCE=1

log() { printf '%s  %s\n' "$(date -u +%H:%M:%S)" "$*"; }

# Is a loop already running for this task, anywhere?
busy_task() {                       # busy_task <num>
  pgrep -f "ralph\.sh $1|qa\.sh $1|run\.sh $1" >/dev/null 2>&1
}

# Is this desk already occupied? One agent per role at a time — they share a
# checkout, and two sessions in one worktree is a lost round at best.
busy_desk() {
  # Match the SCRIPT being executed, not any command line that mentions it.
  # The bare pattern matched a shell grepping for those names — including the
  # operator checking whether anything was running — so the dispatcher reported
  # "desk is busy" with nothing alive and sat out a sweep for no reason.
  pgrep -f '^(/usr/bin/)?(ba)?sh \./(ralph|qa|run|product|qa-lead)\.sh ' >/dev/null 2>&1
}

# A task is queued when its journal carries the start note and its branch does
# not exist yet. Both are read from disk; there is no separate queue to drift.
queued_in() {                       # queued_in <project-dir>
  local repo="$1" f num
  [ -d "$repo/review" ] || return 0
  for f in "$repo"/review/*.md; do
    [ -f "$f" ] || continue
    grep -q 'start requested from the board' "$f" || continue
    num="$(basename "$f" .md)"
    if git -C "$repo" rev-parse --verify -q "feature/CARD-$num" >/dev/null 2>&1; then
      # It has a branch, so it started. The only reason to pick it up again is
      # that it stopped to ask something and a human has since answered.
      #
      # Without this, answering was a dead end: the board wrote the answer, the
      # branch already existed, and this loop skipped the task forever. Nothing
      # in the factory ever read what the human said.
      answered_since "$repo" "$num" || continue
    fi
    printf '%s\n' "$num"
  done
}

# Is there an answer this task has not consumed yet?
#
# By mtime against the journal, not by a flag: a flag is a second copy of the
# truth and drifts. ralph.sh folds the answer into STATUS.md and drops the
# [CLARIFY], so the question being gone is what makes this stop firing — the
# answer file can sit there forever afterwards and never restart anything.
answered_since() {                  # answered_since <project-dir> <num>
  local repo="$1" num="$2" a wt last
  for a in "$repo/answers/CARD-$num.md" "$repo/answers/$num.md"; do
    [ -f "$a" ] || continue

    # A worker's question lives in STATUS.md.
    for wt in "$HOME/worktrees/$num" "$repo"; do
      [ -f "$wt/STATUS.md" ] || continue
      grep -qE '^-?[[:space:]]*\[CLARIFY:' "$wt/STATUS.md" 2>/dev/null && return 0
    done

    # QA's lives in the journal, and this only looked for the worker's — so an
    # answered [SCOPE] sat forever: the human answered, and the one loop that
    # could act on it was watching the wrong file.
    #
    # The last decision line in the journal decides. [ANSWER] under it means a
    # human has ruled and the task should move; a verdict under that means the
    # agents have moved since and this answer is spent. Self-limiting: the next
    # round writes a new verdict and this stops firing.
    [ -f "$repo/review/$num.md" ] || continue
    last="$(grep -oE '^\[(SCOPE|CLARIFY|DEFECT|READY|ANSWER)' "$repo/review/$num.md" | tail -1)"
    [ "$last" = "[ANSWER" ] && return 0
  done
  return 1
}

reqs_for() {                        # reqs_for <project-dir> <num>
  local brief
  brief="$(find "$1/tasks" -name "$2-*.md" -print -quit 2>/dev/null)"
  [ -n "$brief" ] || return 1
  sed -n 's/^claims: *\[\(.*\)\]/\1/p' "$brief" | head -1 | tr -d ','
}

# Has the QA lead passed the story this task belongs to?
#
# The whole point of the spec stage is that work does not start on a
# requirement nobody could write a test for. Without this check it was decor:
# document-counts was recorded as having no verdict at all, and the board
# cheerfully offered Start on both its tasks.
#
# A story with no verdict file is NOT ready. Absence of judgement is not
# approval — that is the direction this factory errs in everywhere else.
story_ready() {                     # story_ready <project-dir> <num>
  local repo="$1" num="$2" brief story trunk dep
  brief="$(find "$repo/tasks" -name "$num-*.md" -print -quit 2>/dev/null)"
  [ -n "$brief" ] || return 1
  story="$(sed -n 's/^story: *//p' "$brief" | head -1)"
  [ -n "$story" ] || return 1
  grep -qE '^[[:space:]]*\[READY\]' "$repo/review/design-$story.md" 2>/dev/null || return 1

  # A story may name another it needs. Starting work on it before that one has
  # landed is how a worker ends up building against code it cannot see — the
  # failure arrives as check-intake refusing a criterion, three steps from the
  # cause. Saying it out loud lets the dispatcher wait instead.
  trunk="$(sed -n 's/^TRUNK=//p' "$repo/factory.conf" 2>/dev/null | tr -d '"'"'"'' | head -1)"
  trunk="${trunk:-main}"
  for dep in $(sed -n 's/^depends: *//p' "$repo/requirements/$story.md" 2>/dev/null \
               | tr -d '[],'); do
    [ -n "$dep" ] || continue
    if ! git -C "$repo" merge-base --is-ancestor "story/$dep" "$trunk" 2>/dev/null; then
      log "$num: its story depends on '$dep', which is not on $trunk yet"
      return 1
    fi
  done
  return 0
}

start_task() {                      # start_task <project-dir> <num>
  local repo="$1" num="$2" reqs wt
  reqs="$(reqs_for "$repo" "$num")" || { log "$num: no task brief — skipping"; return 1; }
  [ -n "$reqs" ] || { log "$num: claims no requirement — skipping"; return 1; }

  log "$num: stamping a worktree (claims $reqs)"
  ( cd "$repo" && FACTORY_REPO="$repo" ./setup/stamp-worktree.sh "$num" "$reqs" ) >/dev/null || {
    log "$num: stamp failed"; return 1; }

  wt="$HOME/worktrees/$num"
  [ -d "$wt" ] || { log "$num: no worktree at $wt"; return 1; }

  log "$num: running the pair loop"
  ( cd "$wt" && ./run.sh "$num" ) 2>&1 | sed "s/^/  [$num] /"
  log "$num: loop finished (rc ${PIPESTATUS[0]})"
}

# The story roles are NOT run from here. This dispatcher is `delivery`, and
# product and qa-lead write requirements/ and tasks/, which belong to
# `product` — delivery cannot write there, cannot sudo to product, and is not
# in its group. Run from here, product produced nothing three times in a row
# while check-intake.sh correctly reported a story that did not exist.
#
# scripts/dispatch-spec.sh runs them, as product. Each role runs as the user
# that owns what it writes, which is the rule the rest of this factory already
# follows.

sweep() {
  local repo num
  for repo in "$ROOT"/*/ "$FACTORY"; do
    [ -f "$repo/factory.conf" ] || continue
    while read -r num; do
      [ -n "$num" ] || continue
      busy_task "$num" && continue
      if ! story_ready "$repo" "$num"; then
        log "$num: its story has not passed the QA lead — not starting"
        continue
      fi
      if busy_desk; then
        log "$num: queued, but the desk is busy — waiting"
        return 0
      fi
      start_task "$repo" "$num"
      return 0          # one at a time; the next sweep picks up the next
    done < <(queued_in "$repo")
  done
}

log "dispatcher up — watching $ROOT every ${EVERY}s"
while :; do
  sweep
  [ "$ONCE" -eq 1 ] && break
  sleep "$EVERY"
done
