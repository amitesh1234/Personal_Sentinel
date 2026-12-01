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
#  IT MERGES ONLY WHEN factory.conf SAYS SO, AND NOT ONTO main.
#  `MERGE_BY=human` is the default and the behaviour this loop has always had:
#  run.sh hands a finished task to the human and nothing here goes further.
#  `MERGE_BY=techlead` delegates task->story and story->TRUNK to the tech
#  lead — and is still refused while TRUNK is main. See merge_ready().
# ============================================================================
set -uo pipefail

ROOT="${FACTORY_PROJECTS:-/home/product/.factory/projects}"
# ---- lane cooldown ------------------------------------------------------
#
# When an account is out of quota NOTHING in its lane can run, so the lane waits
# instead of asking once per sweep. The stamp is written by the role scripts via
# lib/retry.sh (maybe_park_retry -> exit 75) and by this loop when it sees a 75.
#
# Read, never sourced: this file is product's and this loop may be delivery.
# A missing or malformed stamp reads as CLEAR, because a lane that cannot parse
# its own stamp must keep working rather than stop forever.
lane_cooling() {                    # lane_cooling <repo> -> secs left on stdout
  local f="$1/spec/.lane-retry-after" at now
  [ -f "$f" ] || return 1
  at="$(cut -d" " -f1 "$f" 2>/dev/null)"
  case "$at" in ""|*[!0-9]*) return 1 ;; esac
  now="$(date -u +%s)"
  if [ "$now" -ge "$at" ]; then rm -f "$f" 2>/dev/null; return 1; fi
  printf "%s" $(( at - now ))
}
lane_cool() {                       # lane_cool <repo> <secs> <reason>
  mkdir -p "$1/spec" 2>/dev/null || true
  printf '%s %s\n' "$(( $(date -u +%s) + $2 ))" "${3:-exhausted}" \
    > "$1/spec/.lane-retry-after" 2>/dev/null || true
  chmod 0666 "$1/spec/.lane-retry-after" 2>/dev/null || true
}

FACTORY="${FACTORY_REPO:-/home/root-exp/multiagent}"
EVERY="${DISPATCH_INTERVAL:-15}"
ONCE=0
[ "${1:-}" = "--once" ] && ONCE=1

log() { printf '%s  %s\n' "$(date -u +%H:%M:%S)" "$*"; }

# Every line prefix that is a decision in review/<NNNN>.md, and the subset the
# tech lead writes. Named once because "the last verdict" is read by two of the
# steps below, and a set that drifted between them would give one step a task
# the other had already dealt with.
VERDICTS='READY|DEFECT|CLARIFY|SCOPE|APPROVE|PREFERENCE|WEAK-TEST|REWORK|SPLIT-WRONG|ASK|STOP'
LEAD_VERDICTS='APPROVE|PREFERENCE|WEAK-TEST|REWORK|SPLIT-WRONG'

# The last decision in a task's journal, as a bare tag like `[READY`.
#
# Leading whitespace is tolerated because techlead.sh's own gate is
# `^[[:space:]]*\[READY\]`. Reading it more strictly here would park a task for
# ever that the reviewer it feeds would have accepted without complaint.
#
# The result is captured and then matched, never piped into `grep -q`: with
# pipefail on, `grep -q` exits the moment it matches and the SIGPIPE it sends
# upstream comes back as 141 — the pipeline reports failure exactly when the
# match succeeded.
last_verdict() {                    # last_verdict <journal> <alternation>
  grep -oE "^[[:space:]]*\[($2)" "$1" 2>/dev/null | tr -d '[:blank:]' | tail -1
}

# Read one key out of factory.conf WITHOUT sourcing it.
#
# factory.conf is product's, and this loop is delivery. Sourcing it would run
# product's config as delivery on every sweep, which hands a config file the
# dispatcher's privileges — and product-owned config exists here precisely so
# that delivery cannot reach it.
#
# The LAST assignment wins, not the first. merge-story.sh *does* source the
# conf, so a key written twice resolves there to the last one; reading the
# first here would let this script and the script it delegates to disagree
# about which branch is the trunk, and the safety refusal below turns entirely
# on the two of them agreeing. Trailing comments and quotes are stripped for
# the same reason: `TRUNK=main  # for now` must not read as a branch named
# "main  # for now", because that is not equal to main and would wave the
# refusal through.
conf_val() {                        # conf_val <project-dir> <key>
  sed -n "s/^[[:space:]]*$2=//p" "$1/factory.conf" 2>/dev/null \
    | sed -e 's/[[:space:]]*#.*$//' -e 's/^["'\'']//' -e 's/["'\'']$//' \
          -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
    | tail -1
}

# Something already tried is not tried again until a human has looked, the same
# discipline scripts/dispatch-spec.sh uses. The marker is a file, so it
# survives a restart, and deleting it is how a human says "try again".
#
# It lives in .board/ and not in the spec/ the other dispatcher uses. That one
# runs as `product`, which owns the project root; this one runs as `delivery`,
# which cannot mkdir there — so `mkdir -p "$repo/spec"` fails, the marker is
# never written, and a review that failed is re-run on every single sweep.
# .board/ is delivery's own directory in every project.
#
# A marker that cannot be written at all means "already tried". Not acting is
# recoverable and the line below says so out loud; a review loop spending a
# lead-model call every ${DISPATCH_INTERVAL}s is neither.
tried() {                           # tried <project-dir> <tag>
  local m="$1/.board/.tried-$2"
  [ -f "$m" ] && return 0
  mkdir -p "$1/.board" 2>/dev/null
  # 2>/dev/null BEFORE the truncation, not after. Redirections are applied left
  # to right, so with the usual `: > "$m" 2>/dev/null` the open fails while
  # stderr is still the terminal and bash prints its own "Not a directory" on
  # top of the line below — the same failure reported twice, once in this
  # script's voice and once in bash's.
  if ! : 2>/dev/null > "$m"; then
    log "cannot write $m — skipping rather than retrying it for ever"
    return 0
  fi
  return 1
}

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
  #
  # Scoped to THIS dispatcher's root, for the same reason dispatch-spec's
  # busy() is: pgrep is system-wide, so an agent running under another
  # FACTORY_PROJECTS root reported this desk busy and the sweep was sat out
  # for work that had nothing to do with it.
  # Scoped to work THIS dispatcher owns — but a delivery agent does not stand
  # in the project. It stands in its WORKTREE, under $WORKTREE_ROOT (delivery's
  # home), so matching only $ROOT reported "not busy" with a task plainly
  # running. Harmless today because start_task runs the pair loop in the
  # foreground and the sweep is parked for its whole duration, which is the
  # real reason two started tasks run one after the other. The moment anyone
  # backgrounds that call, every sweep would start another task and true
  # parallelism would arrive unannounced, through a guard that reads as though
  # it were preventing exactly that.
  local pid cwd
  for pid in $(pgrep -f '^(/usr/bin/)?(ba)?sh \./(ralph|qa|run|product|qa-lead)\.sh ' 2>/dev/null); do
    cwd="$(readlink -f "/proc/$pid/cwd" 2>/dev/null)" || continue
    case "$cwd/" in
      "$ROOT"/*) return 0 ;;
      "${WORKTREE_ROOT:-$HOME/worktrees}"/*) return 0 ;;
    esac
  done
  return 1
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

    # A parked task is not ready until its window elapses, and IS ready after.
    #
    # Both halves matter. Without the first, the dispatcher retries an
    # exhausted account every fifteen seconds and burns the next quota the
    # moment it arrives. Without the second, nothing ever picks the task up
    # again: it has a branch, no new answer and no send-back, so the loop below
    # skips it forever -- which is exactly how an expired token became a
    # four-week outage. The elapsed window is a third reason to run, alongside
    # an answer and a send-back.
    _rw="$(retry_window "$repo" "$num")"
    _retry_due=no
    if [ -n "$_rw" ]; then
      if [ "$(date -u +%s)" -lt "$_rw" ]; then
        continue
      fi
      _retry_due=yes
    fi

    if [ "$_retry_due" = yes ]; then
      printf '%s\n' "$num"
      continue
    fi

    if git -C "$repo" rev-parse --verify -q "feature/CARD-$num" >/dev/null 2>&1; then
      # It has a branch, so it started. The only reason to pick it up again is
      # that it stopped to ask something and a human has since answered.
      #
      # Without this, answering was a dead end: the board wrote the answer, the
      # branch already existed, and this loop skipped the task forever. Nothing
      # in the factory ever read what the human said.
      # ...or the tech lead sent it back. A send-back is a reason to run again
      # exactly as an answer is, and it was not one: the task has a branch and
      # no new answer, so this skipped it forever. The review named a real
      # defect in QA's own acceptance test, assigned it back to the QA worker
      # in the journal, and nothing ever picked it up — the verdict sat in
      # review/<num>.md while the board showed the task in review with no
      # process alive.
      answered_since "$repo" "$num" || sent_back "$repo" "$num" || continue
    fi
    printf '%s\n' "$num"
  done
}

# Which of this task's declared dependencies have NOT landed on its story
# branch yet? Empty output means it is free to start.
#
# "Landed" means merged into story/<slug> — not merely finished. A task whose
# work sits on an unmerged feature branch is work the next task cannot see, so
# starting on it would build against code that is not there. That is the exact
# failure the brief's `depends_on` line exists to prevent, and nothing read it.
unlanded_deps() {                   # unlanded_deps <project-dir> <num>
  local repo="$1" num="$2" brief story deps d out=""
  brief="$(find "$repo/tasks" -name "$num-*.md" -print -quit 2>/dev/null)"
  [ -n "$brief" ] || return 0
  story="$(sed -n 's/^story: *//p' "$brief" | head -1)"
  [ -n "$story" ] || return 0
  # Brackets and quotes go; commas BECOME separators. Deleting the spaces too
  # fused "[0003, 0021]" into the single token 00030021, which matches no
  # branch and so looked like one unlanded dependency — the right answer for
  # the wrong reason, which is the kind that stops being right later.
  deps="$(sed -n 's/^depends_on: *//p' "$brief" | head -1 | tr -d '[]"' | tr ',' ' ')"
  for d in $deps; do
    d="$(printf '%s' "$d" | tr -cd '0-9')"
    [ -n "$d" ] || continue
    # An ancestor of the story branch is landed. A branch that never existed
    # counts as not landed, which is the safe way round.
    if ! git -C "$repo" merge-base --is-ancestor \
         "feature/CARD-$d" "story/$story" >/dev/null 2>&1; then
      out="$out $d"
    fi
  done
  printf '%s' "${out# }"
}

deps_landed() {                     # deps_landed <project-dir> <num>
  [ -z "$(unlanded_deps "$1" "$2")" ]
}

# Did the tech lead send this back, with nobody having acted since?
#
# The LAST verdict decides. While a send-back is the most recent word the pair
# owes another cycle; once QA writes [READY] again the review step owns it
# instead, so this stops firing without a flag that could drift. Bounded by
# MAX_REVIEW_CYCLES, which review_one already counts.
sent_back() {                       # sent_back <project-dir> <num>
  local repo="$1" num="$2" last
  [ -f "$repo/review/$num.md" ] || return 1
  last="$(grep -oE '^\[(WEAK-TEST|REWORK|SPLIT-WRONG|READY|DEFECT|APPROVE)' \
          "$repo/review/$num.md" | tail -1)"
  case "$last" in
    '[WEAK-TEST'|'[REWORK'|'[SPLIT-WRONG') return 0 ;;
    *) return 1 ;;
  esac
}

# Is there an answer this task has not consumed yet?
#
# By mtime against the journal, not by a flag: a flag is a second copy of the
# truth and drifts. ralph.sh folds the answer into STATUS.md and drops the
# [CLARIFY], so the question being gone is what makes this stop firing — the
# answer file can sit there forever afterwards and never restart anything.
# retry_window — the epoch a parked task may be tried again, or empty.
#
# ralph.sh writes "[RETRY-AFTER] <epoch> :: ..." when a session did not run --
# an expired token, a usage limit, a 429, a 5xx. None of those is a decision
# anybody owes, so the task is not assigned to a person; it is parked with a
# time on it, and this is what reads that time.
#
# The marker must be the CURRENT state, not merely present. The journal is
# append-only, so a RETRY-AFTER from an attempt that later succeeded is still
# in the file, and treating presence as current would make the task eligible
# on every sweep forever. Only the last state-bearing line counts -- the same
# test waiting_on_owner() uses in the spec lane, for the same reason.
retry_window() {                    # retry_window <project-dir> <num>
  local j="$1/review/$2.md" last
  [ -f "$j" ] || return 0
  last="$(grep -oE '^\[(RETRY-AFTER [0-9]+|ASSIGN|ANSWER|READY|STOP|DEFECT|APPROVE)' "$j" 2>/dev/null | tail -1)"
  case "$last" in
    "[RETRY-AFTER "*) printf '%s' "${last##* }" ;;
    *) : ;;
  esac
}

answered_since() {                  # answered_since <project-dir> <num>
  local repo="$1" num="$2" a wt last
  for a in "$repo/answers/CARD-$num.md" "$repo/answers/$num.md"; do
    [ -f "$a" ] || continue

    # A worker's question lives in STATUS.md.
    for wt in "$HOME/worktrees/$(basename "$repo")/$num" "$repo"; do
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
  trunk="$(conf_val "$repo" TRUNK)"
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

  # How many times may one task be started over? Every other cap here bounds
  # what happens INSIDE a task -- rounds per loop, review cycles, questions
  # per tech lead -- and nothing bounded this. Task 0015 ran the pair loop
  # 1319 times: a task that could not progress spun at about a cycle a minute,
  # indefinitely, burning quota while looking exactly like work in progress.
  #
  # Kept on disk beside the project rather than in memory, so bouncing the
  # dispatcher does not silently reset it. A cap the operator resets by
  # accident is not a cap.
  local _starts_f _starts
  # .board/, not the project root. This lane runs as DELIVERY and the project
  # root is product-owned mode 1775, so every write here failed with
  # "Permission denied" on stderr and the `|| true` swallowed it: the counter
  # never incremented, the cap it feeds could never fire, and the only trace was
  # a line in the dispatcher log nobody reads. A cap that cannot count is not a
  # cap. .board/ is delivery-owned, which is why the board's own markers live
  # there.
  _bd="$repo/.board"; mkdir -p "$_bd" 2>/dev/null
  _starts_f="$_bd/.dispatch-starts-$num"
  _starts=$(cat "$_starts_f" 2>/dev/null || echo 0)
  case "$_starts" in ''|*[!0-9]*) _starts=0 ;; esac
  if [ "$_starts" -ge "${MAX_TASK_STARTS:-25}" ]; then
    if [ ! -f "$_bd/.dispatch-parked-$num" ]; then
      : > "$_bd/.dispatch-parked-$num" 2>/dev/null || true
      log "$num: parked after $_starts starts with no verdict — it cannot progress unaided"
      ( cd "$repo" && ./lib/notify.sh "$num" too-big \
          "$num has been restarted $_starts times without reaching a verdict. It is stuck, not working." ) \
        >/dev/null 2>&1 || true
    fi
    return 1
  fi
  printf '%s\n' "$((_starts + 1))" > "$_starts_f" 2>/dev/null || true
  log "$num: stamping a worktree (claims $reqs)"
  ( cd "$repo" && FACTORY_REPO="$repo" ./setup/stamp-worktree.sh "$num" "$reqs" ) >/dev/null || {
    log "$num: stamp failed"; return 1; }

  # Must match setup/stamp-worktree.sh exactly: per project, because a task
  # number is only unique within one.
  wt="$HOME/worktrees/$(basename "$repo")/$num"
  [ -d "$wt" ] || { log "$num: no worktree at $wt"; return 1; }

  log "$num: running the pair loop"
  ( cd "$wt" && ./run.sh "$num" ) 2>&1 | sed "s/^/  [$num] /"
  _rc=${PIPESTATUS[0]}
  log "$num: loop finished (rc $_rc)"
  # 75 is EX_TEMPFAIL from ralph.sh: the session could not run -- an expired
  # token, a spent quota, a 429, a 5xx. The task is fine and the clock is the
  # problem, so the task keeps its own [RETRY-AFTER] and the LANE pauses too,
  # because quota is per account and every other task would fail identically.
  if [ "$_rc" = 75 ]; then
    lane_cool "$repo" "${LANE_COOLDOWN_SECONDS:-3600}" exhausted
    log "$num: the account is exhausted — pausing this lane for ${LANE_COOLDOWN_SECONDS:-3600}s; no work is lost and nobody is needed"
  fi
}

# A task QA has passed that the tech lead has not looked at.
#
# This is the step that was missing, not a refinement of one. QA writing
# [READY] was the end of the line: techlead.sh --review existed, merge-task.sh
# and merge-story.sh existed, and no dispatcher called any of them, so a task
# that passed QA sat in review/ until a human happened to look.
#
# QA cannot be the last word on its own work. QA writes the acceptance test AND
# its passing is the signal, so nothing checked that the test was a test — gate
# 11 catches a test that asserts nothing, never one that asserts the wrong
# thing. That is what this review is for; see techlead.sh's header.
review_one() {                      # review_one <project-dir> -> 0 if it ran one
  local repo="$1" j num last n rc
  [ -d "$repo/review" ] || return 1
  for j in "$repo"/review/[0-9]*.md; do
    [ -f "$j" ] || continue
    num="$(basename "$j" .md)"
    busy_task "$num" && continue

    # The last decision of ANY kind has to be QA's [READY]. Matching [READY]
    # anywhere in the file instead would re-review a task QA passed, the tech
    # lead sent back, and the worker has since broken again — and would do it
    # against a journal whose newest entry says so.
    #
    # [ASK] and [STOP] count as decisions here deliberately. Both mean the task
    # is parked on a human, and reviewing something a human has been asked
    # about is how this factory would end up answering its own questions.
    last="$(last_verdict "$j" "$VERDICTS")"
    [ "$last" = "[READY" ] || continue

    # Keyed on how many times QA has passed it, not on the task number. The
    # task goes back, the worker fixes it, QA passes it again — and that is a
    # new thing to review. A marker keyed on the number alone would review each
    # task once in its life and ignore every later cycle in silence.
    n=$(grep -cE '^[[:space:]]*\[READY\]' "$j" | head -1); n="${n:-0}"
    tried "$repo" "review-$num-ready$n" && continue

    log "$num: QA passed it — the tech lead is reviewing it"
    ( cd "$repo" && ./techlead.sh --review "$num" ) 2>&1 | sed "s/^/  [review $num] /"
    rc=${PIPESTATUS[0]}
    case "$rc" in
      0) log "$num: the tech lead approves it" ;;
      3) log "$num: sent back — its verdict is in review/$num.md" ;;
      4) log "$num: the tech lead cannot settle this — it is a human's now" ;;
      *) log "$num: the review exited $rc — see spec/techlead-review-$num.log" ;;
    esac
    return 0
  done
  return 1
}

# Land what the tech lead has approved — but only if factory.conf delegates it.
#
# WHY THIS REFUSES WHILE TRUNK IS main
# The bare remote has a pre-receive hook forbidding `delivery` from pushing
# refs/heads/main, and this loop runs as delivery. The hook is not enough on
# its own: merge-story.sh finishes with a local `git update-ref
# refs/heads/$TRUNK`, and a ref written in the repository is never offered to a
# pre-receive hook, which only ever sees a push. So with TRUNK unset or set to
# main, delegating the merge would have delivery write main directly — delivery
# landing and accepting its own work, which is constitution.md invariant 2, and
# it would do it past a guard that looks like it is covering exactly this.
#
# TRUNK pointing at an integration branch is the configuration this was built
# for: a green story becomes visible to every later story at once, and main
# stays whatever a human blessed. Anything else waits for the human.
#
# merge-story.sh refuses the same pair itself, and that is not redundant: this
# one keeps the combination out of the log and out of the `tried` markers, that
# one holds even when a human runs the script by hand with no dispatcher
# anywhere. Neither is the other's backstop.
merge_ready() {                     # merge_ready <project-dir> -> 0 if it ran one
  local repo="$1" by raw trunk why j num last slug brief d t tnum n pending rc

  by="$(conf_val "$repo" MERGE_BY)"
  case "$by" in
    ''|human)  return 1 ;;          # the default, and what this loop did before
    techlead)  ;;
    # product is a delegated merge, but NOT from this lane. merge-story.sh
    # checks `id -un` and refuses anyone but product, and this dispatcher runs
    # as delivery with no sudo path to product -- that separation is the point,
    # not an obstacle. The spec lane runs as product and owns this step.
    #
    # Silently, because this lane previously logged the unrecognised key once
    # every fifteen seconds: 722 identical lines, which is how a real message
    # here would be missed.
    product)   return 1 ;;
    *) log "$repo: MERGE_BY is '$by', which is not human, techlead or product" \
           "— reading it as human and merging nothing"
       return 1 ;;
  esac

  raw="$(conf_val "$repo" TRUNK)"
  trunk="${raw:-main}"
  # ...for the TECH LEAD only. The hazard named below is delivery -- the account
  # that wrote the code -- landing on main through a local update-ref that the
  # remote's pre-receive hook never sees. Product runs as `product`, writes no
  # code and reviews none, so the refusal does not apply to it; merge-story.sh
  # makes the same distinction and enforces the account with `id -un`.
  if [ "$trunk" = main ] && [ "$by" = techlead ]; then
    why="TRUNK=main"; [ -n "$raw" ] || why="no TRUNK set, which means main"
    log "$repo: REFUSING TO MERGE — MERGE_BY=techlead with $why." \
        "merge-story.sh lands the trunk with a local 'git update-ref', which the" \
        "remote's pre-receive hook never sees, so the hook that stops delivery" \
        "pushing refs/heads/main cannot stop delivery writing it. Delegating the" \
        "merge here would have delivery land and accept its own work on main." \
        "Point TRUNK at an integration branch, or leave MERGE_BY=human."
    return 1
  fi

  # A task the tech lead approved that is not on its story branch yet.
  for j in "$repo"/review/[0-9]*.md; do
    [ -f "$j" ] || continue
    num="$(basename "$j" .md)"
    busy_task "$num" && continue

    # "Already merged" is read from the journal and from git below, never from
    # logs/tasks/ in this checkout. A task's log is committed on the task's own
    # branch and this checkout sits on the trunk, so the file is not there to
    # read — merge-task.sh found that out by silently skipping its own stamp,
    # and appends [MERGED] to the project's journal for exactly this reason.
    grep -qE '^[[:space:]]*\[MERGED\]' "$j" 2>/dev/null && continue

    # [APPROVE] or [PREFERENCE], and only as the newest thing the tech lead said.
    #
    # [PREFERENCE] MUST land. It reads like a reviewer asking for a change it
    # could not justify, and treating that as a soft block is the intuitive
    # call — but it breaks the mechanism one level down. grade-review.py
    # rewrites a [REWORK] that cannot name a file, a line and a consequence
    # INTO a [PREFERENCE]. If a preference stops the merge then that rewrite
    # takes nothing away: the tech lead still blocks on taste, by one extra
    # step, and the downgrade is decoration.
    #
    # So a preference is recorded, reaches nobody's queue, and does not hold
    # the work. board.py and merge-task.sh already read the two as one green;
    # this is the third place agreeing rather than the odd one out.
    last="$(last_verdict "$j" "$LEAD_VERDICTS")"
    case "$last" in
      '[APPROVE'|'[PREFERENCE') ;;
      *) continue ;;
    esac

    brief="$(find "$repo/tasks" -name "$num-*.md" -print -quit 2>/dev/null)"
    [ -n "$brief" ] || continue
    slug="$(sed -n 's/^story: *//p' "$brief" | head -1)"
    [ -n "$slug" ] || continue
    git -C "$repo" merge-base --is-ancestor \
        "feature/CARD-$num" "story/$slug" 2>/dev/null && continue

    tried "$repo" "merge-task-$num" && continue
    log "$num: approved — the tech lead is landing it on story/$slug"
    ( cd "$repo" && ./merge-task.sh "$num" ) 2>&1 | sed "s/^/  [merge $num] /"
    rc=${PIPESTATUS[0]}
    [ "$rc" -eq 0 ] || log "$num: merge-task.sh exited $rc — nothing landed"
    return 0
  done

  # A story every one of whose tasks has landed on it.
  for d in "$repo"/tasks/*/; do
    [ -d "$d" ] || continue
    slug="$(basename "$d")"
    git -C "$repo" rev-parse --verify -q "story/$slug" >/dev/null 2>&1 || continue

    # Already on the trunk? Then merge-story.sh would fail with "not ahead of
    # $trunk — nothing to merge" on this and every later sweep, and the marker
    # would be spent on a story that had in fact shipped.
    git -C "$repo" merge-base --is-ancestor "story/$slug" "$trunk" 2>/dev/null && continue

    # EVERY task, not any: merge-story.sh refuses a story with an unfinished
    # task, and it is right to. Counting here keeps that refusal out of the log
    # on every sweep of a story that is simply still being worked on.
    n=0; pending=0
    for t in "$d"*.md; do
      [ -f "$t" ] || continue
      tnum="$(basename "$t" | cut -d- -f1)"
      n=$((n + 1))
      grep -qE '^[[:space:]]*\[MERGED\]' "$repo/review/$tnum.md" 2>/dev/null ||
        pending=$((pending + 1))
    done
    if [ "$n" -eq 0 ] || [ "$pending" -gt 0 ]; then continue; fi

    tried "$repo" "merge-story-$slug" && continue
    log "$slug: all $n task(s) landed — the tech lead is taking the story to $trunk"
    ( cd "$repo" && ./merge-story.sh "$slug" ) 2>&1 | sed "s/^/  [merge $slug] /"
    rc=${PIPESTATUS[0]}
    [ "$rc" -eq 0 ] || log "$slug: merge-story.sh exited $rc — $trunk is unchanged"
    return 0
  done
  return 1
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
    # Paused for exhaustion: say so at most once a minute. A pause that
    # announces itself every fifteen seconds recreates the log noise it exists
    # to stop -- this lane logged one unchanged line 13,330 times.
    if _left="$(lane_cooling "$repo")"; then
      _now=$(date -u +%s)
      if [ $(( _now - ${_said:-0} )) -ge 60 ]; then
        log "$(basename "$repo"): account exhausted — ${_left}s before the next attempt"
        _said=$_now
      fi
      continue
    fi

    # Finish what is in flight before starting anything new. A task QA has
    # passed is the one thing here nobody else will move — the same reason
    # dispatch-spec.sh puts the story stuck between product and qa-lead ahead
    # of judging anything fresh. Starting first instead grows a pile of
    # QA-passed tasks nothing reviews while the queue drains.
    review_one "$repo" && return 0
    merge_ready "$repo" && return 0

    while read -r num; do
      [ -n "$num" ] || continue
      busy_task "$num" && continue
      if ! story_ready "$repo" "$num"; then
        # Once per task, not once per sweep. This is a WAITING state — the
        # story is still with the QA lead — so it is true for as long as the
        # spec stage takes, and at one sweep every 15s it wrote four identical
        # lines a minute for hours. The log is what someone reads to find out
        # what happened overnight, and a real event two thousand lines back is
        # an event nobody finds. The marker clears when the task starts.
        if [ ! -f "$repo/.board/.waiting-story-$num" ]; then
          mkdir -p "$repo/.board" 2>/dev/null
          : > "$repo/.board/.waiting-story-$num"
          log "$num: its story has not passed the QA lead — waiting"
        fi
        continue
      fi
      rm -f "$repo/.board/.waiting-story-$num"
      # A task may name tasks it needs. Until now `depends_on` was recorded in
      # the brief, stored in the board and drawn on the canvas, and read by
      # NOTHING — the tech lead could declare that 0005 needs 0003 and the
      # dispatcher would start 0005 first regardless. Order was whatever a
      # human pressed Start in, which is fine for one task at a time and is
      # exactly wrong the moment two run at once.
      if ! deps_landed "$repo" "$num"; then
        if [ ! -f "$repo/.board/.waiting-deps-$num" ]; then
          mkdir -p "$repo/.board" 2>/dev/null
          : > "$repo/.board/.waiting-deps-$num"
          log "$num: waiting on $(unlanded_deps "$repo" "$num")"
        fi
        continue
      fi
      rm -f "$repo/.board/.waiting-deps-$num"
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
