#!/usr/bin/env bash
# ============================================================================
#  run.sh — the work <-> QA cycle for one card
#
#  The ONLY place that decides who acts next. Neither agent can read this file
#  into a decision and neither can edit it: if the worker could choose when QA
#  runs, or QA could choose when it is finished, the hand-off would be theirs
#  to skip.
#
#      ralph.sh  -> green? -> qa.sh -> [DEFECT] -> ralph.sh -> ...
#                                   -> [READY]  -> the human
#                   3 cycles        -> the human
#
#  Assignment is written to the queue AND journaled into review/<NNNN>.md, so
#  the thread a human reads at escalation is the whole argument in order, and
#  a rebuilt database replays it rather than inventing it.
#
#  Human-owned. Product-owned on disk, guarded by gate 8.
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
# shellcheck source=factory.conf
. ./factory.conf

ID="${1:?usage: run.sh <card-id>}"
NUM="${ID#CARD-}"
COMMON="$(git rev-parse --git-common-dir 2>/dev/null || echo .git)"
REVIEW="$(cd "$(dirname "$COMMON")" && pwd)/review/$NUM.md"
DB="${FACTORY_DB:-.board/board.db}"

# Written in shell, against $REVIEW, deliberately.
#
# This imported factory.board with PYTHONPATH=src. In the factory's own repo
# that resolves; in a product repo `src/` is the PRODUCT's source -- src/rag
# here -- so `factory` is not importable, the import died, and the
# `2>/dev/null || warn` swallowed it. Every hand-off in every real project was
# lost, which is exactly the chain the board draws: the task moved from worker
# to QA and back with nothing recording that it had.
#
# The format is a contract with board.py's parser, not a log line. It matches
# _assign_line(): [ASSIGN] <agent> cycle=<n> :: <reason>
#
# 0666 because the journal has three writers -- this loop and QA run as
# delivery, the web server as product -- and whoever creates the file first
# otherwise locks the others out. The directory is already 0777, so a file
# matching it grants nothing the directory did not.
# The task log, where a reviewer can reach it.
#
# The log is written in the worktree and only arrives in the project when the
# branch merges — so for the whole life of a task, the one document saying what
# was done, what was rejected and why was invisible to the board, to
# `factory card`, and to anyone reviewing before deciding to merge. Task 0003's
# log sat on its branch while the project checkout had no record of it at all.
#
# Copied on every hand-off, because a hand-off is exactly when someone else
# needs to read it. Best-effort: a missing mirror is worth less than the
# hand-off it would have blocked.
mirror_log() {
  local root src dst
  root="$(cd "$(dirname "$COMMON")" && pwd)" || return 0
  [ "$root" = "$PWD" ] && return 0        # already the project; nothing to do
  mkdir -p "$root/logs/tasks" 2>/dev/null || return 0
  for src in logs/tasks/"$NUM"-*.md; do
    [ -f "$src" ] || continue
    dst="$root/$src"
    cp "$src" "$dst" 2>/dev/null && chmod 0664 "$dst" 2>/dev/null
  done
  [ -f logs/tasks/index.md ] && cp logs/tasks/index.md "$root/logs/tasks/" 2>/dev/null
  return 0
}

hand_to() {       # hand_to <agent> <cycle> <reason>
  mirror_log
  mkdir -p "$(dirname "$REVIEW")"
  # Not if it is already the last thing said. A re-run against the same journal
  # wrote the same hand-off again, so a reader saw the task assigned to QA
  # twice with nothing between — which reads as two reviews, not one restart.
  if [ "$(tail -n 1 "$REVIEW" 2>/dev/null)" = "[ASSIGN] $1 cycle=$2 :: $3" ]; then
    echo "  → $1: $3 (already recorded)"
    return 0
  fi
  # Start on a line of our own. Everything that reads this journal matches at
  # a line start — run.sh's own verdict grep, the dispatcher's last-verdict
  # test, the board — and the raw gate output folded in alongside does not
  # always end in a newline. One [ASSIGN] has already landed spliced onto the
  # tail of a gate header, where `grep '^\['` cannot see it. A verdict lost
  # that way is the failure this factory keeps finding: the right answer
  # written down somewhere nothing reads.
  if [ -s "$REVIEW" ] && [ "$(tail -c 1 "$REVIEW" | od -An -c | tr -d ' ')" != '\n' ]; then
    printf '\n' >> "$REVIEW"
  fi
  if printf '[ASSIGN] %s cycle=%s :: %s\n' "$1" "$2" "$3" >> "$REVIEW"; then
    chmod 0666 "$REVIEW" 2>/dev/null || true
  else
    echo "warn: could not record assignment to $1 in $REVIEW" >&2
  fi
  echo "  → $1: $3"
}

notify() { ./lib/notify.sh "$ID" "$1" "${2:-}" || echo "warn: notify failed ($1)" >&2; }

cycle=0
while :; do
  # Cycles are COUNTED from the thread, not tracked in a variable this loop
  # could get wrong after a crash and a restart.
  # Every send-back counts, not only QA's. [DEFECT] is QA rejecting the code;
  # [WEAK-TEST], [REWORK] and [SPLIT-WRONG] are the tech lead rejecting the
  # work for reasons just as expensive to repeat — and they did not count at
  # all. A task could cycle tech-lead-rejected forever with the counter
  # reading 0, and MAX_REVIEW_CYCLES could never trip on it; the only bound
  # was a dispatcher marker, which is not where anyone would look for it.
  # Observed on 0004: two cycles, both logged as "cycle 1".
  cycle=$(grep -cE '^\[(DEFECT|WEAK-TEST|REWORK|SPLIT-WRONG)' "$REVIEW" 2>/dev/null || true)
  cycle=${cycle:-0}

  if [ "$cycle" -ge "$MAX_REVIEW_CYCLES" ]; then
    hand_to human "$cycle" "escalated after $cycle review cycles"
    notify stalled "$ID: $cycle review cycles without agreement. The whole thread is in $REVIEW.
$(grep -E '^\[(DEFECT|READY|SCOPE)' "$REVIEW" | tail -4)"
    echo "$ID: escalated to you after $cycle cycles"; exit 1
  fi

  hand_to delivery "$cycle" "implementing (cycle $((cycle + 1)))"
  # An answered question has to be handed back, or answering is a dead end.
  #
  # ralph.sh refuses to clear a [CLARIFY] without --resume, and refuses
  # --resume without an answer on disk — both correct, and between them they
  # meant a task that stopped to ask could never restart. The board wrote the
  # answer and nothing read it.
  #
  # --resume only when there is something to resume INTO: passing it
  # unconditionally would hand it to every ordinary round, where it is a no-op
  # today and a licence to clear an unanswered question the day that changes.
  RESUME_ARG=""
  if grep -qE '^-?[[:space:]]*\[CLARIFY:' STATUS.md 2>/dev/null; then
    # The project copy first, for the reason spelled out in ralph.sh: a
    # relative path here read an answer that had been committed onto the branch
    # and was two hours out of date.
    _root="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
    for a in "$_root/answers/CARD-${ID#CARD-}.md" "$_root/answers/${ID#CARD-}.md" \
             "answers/$ID.md" "answers/CARD-${ID#CARD-}.md" "answers/${ID#CARD-}.md"; do
      [ -f "$a" ] || continue
      RESUME_ARG="--resume"
      echo "  answer found in $a — resuming"
      break
    done
  fi
  ./ralph.sh "$ID" $RESUME_ARG; _rc=$?
  if [ "$_rc" -eq 4 ]; then
    # The worker raised a [CLARIFY]. Not a failure — it is the one thing
    # this factory exists to make an agent do. It goes on the board the way
    # QA's [SCOPE] does, rather than dying in a log nobody opens.
    # But not every [CLARIFY] is a question for a person. ralph.sh tells the
    # worker, in as many words, that when an acceptance test contradicts a
    # decision the human already made it must "stop with a [CLARIFY] in
    # STATUS.md naming the test and the decision it contradicts, SO QA CAN
    # CHANGE IT". QA is the only party allowed to — tests/acceptance/ is
    # qa-owned and the worker may not touch it. Yet nothing routed that
    # anywhere near QA; it went to a person, who can only relay it. One task
    # asked the same thing thirteen times because what it needed was an edit
    # nobody with the rights was ever asked to make.
    #
    # So a [CLARIFY] naming a qa-owned path goes to QA. Anything else is a
    # real question and still ends where the constitution puts it.
    # Resolve the worker's STATUS.md explicitly rather than by position.
    #
    # dispatch.sh invokes `( cd "$wt" && ./run.sh )`, so this script already
    # stands in the worktree and the bare name is already the right file. The
    # resolution is kept anyway: it makes this correct when run from the project
    # root too, and the cost is one git call.
    #
    # It is NOT the reason this route once never fired. I recorded that cause
    # here and it was wrong. A worktree is a checkout, so a task runs the
    # machine committed when its branch was cut -- 0015's copy of this file
    # predated the route entirely, so there was nothing to fire. The fix is in
    # setup/stamp-worktree.sh, which now refreshes a worktree's machine from the
    # story branch. Left uncorrected, the wrong cause reads as evidence to
    # whoever debugs this next.
    _wst=$(git worktree list --porcelain 2>/dev/null |
           awk -v b="branch refs/heads/feature/CARD-$ID" \
               '/^worktree /{w=$2} $0==b{print w; exit}')
    [ -n "$_wst" ] || _wst="${WORKTREE_ROOT:-/home/delivery/worktrees}/$(basename "$PWD")/$ID"
    if [ -r "$_wst/STATUS.md" ]; then _wst="$_wst/STATUS.md"; else _wst=STATUS.md; fi
    # grep -c on the inner stage, because `... | grep -q` under pipefail
    # returns 141 when the first stage is still writing as grep -q exits -- the
    # condition then reads false on text that matches. This one decides whether
    # a worker's question is about an acceptance test, so a false read sends it
    # up the wrong chain.
    if [ "$(grep -A 6 -E "$SIGNAL_CLARIFY_RE" "$_wst" 2>/dev/null | grep -c 'tests/acceptance/')" -gt 0 ]; then
      hand_to qa "$cycle" "the worker says an acceptance test contradicts a decision"
      echo "$ID: an acceptance test is disputed — QA owns that file"
      # Say why QA is being called. The red gate is in QA's own file, so the
      # baseline in qa.sh must not turn away the one party allowed to fix it.
      # Stated by the caller; never inferred inside qa.sh.
      QA_DISPUTED_TEST=1 ./qa.sh "$ID"; rc=$?
      [ "$rc" -eq 0 ] || { echo "$ID: QA did not settle it"; exit 1; }
      exit 0
    fi
    # To the TECH LEAD, not straight to a person. The chain is worker -> tech
    # lead -> product -> human, and this handed to the human the instant the
    # worker stopped — then the spec lane asked the tech lead anyway. So every
    # question reached a person in parallel with reaching the agent whose job
    # it was. Measured across one story: 46 questions raised, all 46 on the
    # human's board, every one of them also sent to the tech lead. The hop
    # existed and was never allowed to do its work first.
    #
    # A person still gets it, by the route the constitution defines: the tech
    # lead escalates to product, product escalates to a human, and a
    # requirement question terminates there. What changes is that it arrives
    # after the two agents with more context have tried, not before.
    hand_to techlead "$cycle" "the worker raised a question"
    echo "$ID: the worker raised a question — the tech lead has it"; exit 0
  fi
  if [ "$_rc" -ne 0 ]; then
    # ralph.sh has already notified on whichever path it took, and every one
    # of them is a stop. Re-notifying here would double every alert.
    echo "$ID: the worker stopped — see its output above"; exit 1
  fi

  hand_to qa "$cycle" "verifying (cycle $((cycle + 1)))"
  ./qa.sh "$ID"; rc=$?
  case "$rc" in
    0)
       # The task exit gate: the FULL oracle, with no phase set, so gate 6
       # checks the acceptance tests QA has just written. The pair decides it
       # is done; this decides whether it is mergeable, and the two are not
       # the same question.
       if ! ./checks.sh; then
         notify failed "$ID: QA said [READY] but the oracle refuses the task"
         echo "$ID: [READY] from QA, but checks.sh fails — not mergeable"; exit 1
       fi
       hand_to human "$cycle" "verified by QA, ready for your review and merge"
       echo "$ID: [READY] — yours"; exit 0 ;;
    3) echo "$ID: defect found, returning to the worker"; continue ;;
    4) # A requirement question. Not a failure — the loop did exactly what
       # it exists to do, and the answer is not the worker's to invent. It
       # shared exit 1 with 'QA produced no verdict', which this case does
       # not match, so a question QA raised correctly came out as 'QA
       # stopped without a verdict': the system working, reported as broken.
       hand_to human "$cycle" "QA raised a requirement question"
       echo "$ID: QA raised a requirement question — yours to answer"; exit 0 ;;
    2) echo "$ID: QA found the oracle red — the worker is not finished"; exit 1 ;;
    *) echo "$ID: QA stopped without a verdict"; exit 1 ;;
  esac
done
