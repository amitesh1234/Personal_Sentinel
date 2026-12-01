#!/usr/bin/env bash
# ============================================================================
#  ralph.sh — the per-task loop
#
#  while ! ./checks.sh; do  <fresh claude session>  done
#
#  Fresh context every round. Progress lives in STATUS.md and git, NEVER in a
#  context window — so a session can die at any moment and lose nothing.
#
#  EVERY EXIT PATH NOTIFIES AND STOPS. No exit path retries in silence: a loop
#  that quietly tries again is a loop that burns quota on an unsatisfiable
#  check while you assume it is working.
#
#  Human-owned. The worker cannot edit this file (product-owned, gate 8).
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
# Tells a session that ran OUT from one that was WRONG. See lib/retry.sh.
# Guarded: a fixture repo carries no lib/, and a role that cannot start is
# worse than one that cannot classify.
if [ -f "$ROOT/lib/retry.sh" ]; then
  . "$ROOT/lib/retry.sh"
else
  classify_failure() { return 1; }
fi
# shellcheck source=factory.conf
. ./factory.conf

# The model this role runs on, from factory.conf. Empty -> omit --model and let
# the account default stand, so a repo that never set it behaves as before.
MODEL_ARGS=(); [ -n "${WORKER_MODEL:-}" ] && MODEL_ARGS=(--model "$WORKER_MODEL")

# An unset signal regex would make `grep -E ""` match EVERY line, so the loop
# would see a [CLARIFY] on any STATUS.md and refuse to start. Fail loudly.
if [ -z "${SIGNAL_CLARIFY_RE:-}" ] || [ -z "${SIGNAL_ASSUME_RE:-}" ]; then
  fail "signal regexes missing from scripts/lib.sh"
fi

ID="${1:?usage: ralph.sh <task-id> [--resume]}"
RESUME="${2:-}"
# logs/ is product-owned (logs/product/ lives there). The loop writes to
# .ralph/, which delivery creates for itself in the sticky repo root —
# no chown, no loosening of a product-owned directory.
LOG=".ralph/$ID.log"
SENTINEL=".hardcap"
mkdir -p .ralph

notify() {  # never let a broken notifier swallow a task's exit path
  ./lib/notify.sh "$ID" "$1" "${2:-}" || echo "warn: notify failed ($1)" >&2
}

# ---------------------------------------------------------------------------
# [CLARIFY] resolution — finding B8
#
# The loop halts whenever STATUS.md carries a [CLARIFY]. Nothing in the
# original design said who CLEARS it, and STATUS.md is delivery-owned so the
# human editing it falls outside the ownership matrix. Result: the one task
# that raises a clarification would exit on round 1 forever, costing both the
# "agent asked a question" criterion and the "task merged" one.
#
# So: the human answers in answers/<ID>.md (product-owned) and relaunches with
# --resume. Only --resume clears the line, and only when an answer exists.
# ---------------------------------------------------------------------------
# Resolved here, not eighty lines below: the [ANSWER] entry written when a
# question is cleared needs this path, and an unset one made it append to
# "" — which `|| true` then swallowed, losing the one record that the human
# had decided anything.
_COMMON="$(git rev-parse --git-common-dir 2>/dev/null || echo .git)"
_JOURNAL="$(cd "$(dirname "$_COMMON")" && pwd)/review/${ID#CARD-}.md"
mkdir -p "$(dirname "$_JOURNAL")"

clarify_line() { grep -nE "$SIGNAL_CLARIFY_RE" STATUS.md 2>/dev/null | head -1; }

# The WHOLE bullet, not its first line.
#
# A [CLARIFY] is a paragraph — RAG-5's wrapped over twelve lines, and only the
# first reached the journal: `REQ-010's criterion "search no longer returns
# chunks`, cut mid-sentence, with the actual question three lines further down.
# The board then had no question to show, _ask() had no sentence to find, the
# UI sent no question id, and the answer was recorded against nothing in
# particular. One truncation, four consequences.
#
# A continuation is an indented or blank line under the bullet; it ends at the
# next top-level bullet or heading. Same shape the answered-question fold uses.
clarify_body() {
  awk '
    /^-?[[:space:]]*\[CLARIFY:/ { on = 1; print; next }
    on && /^[[:space:]]*$/       { next }
    on && /^[[:space:]]+[^[:space:]]/ { print; next }
    on                          { exit }
  ' STATUS.md 2>/dev/null
}

# The board writes answers/CARD-NNNN.md; this script is invoked as `ralph.sh
# 0002`, so "answers/$ID.md" was answers/0002.md and never matched. The answer
# was saved and the loop refused to resume with "nobody answered" — pressing
# Answer was a dead end that reported success.
#
# Both spellings are accepted rather than one declared correct: the file is
# written by a web server and read by a shell script started three different
# ways, and a convention that has drifted once will drift again.
# Resolved against the PROJECT, the way the journal is — never against cwd.
#
# These paths were relative, and every loop runs with cwd inside the worktree.
# answers/ had been committed once, so it travelled with the branch: a freshly
# stamped worktree restored a two-hour-old answer while the board wrote the
# real one to the project. The worker read the stale file, was told to widen a
# file list when the human had said to remove indentation, and committed the
# exact reading the human had rejected — with every gate green, because the
# gates cannot check which question was answered.
#
# The project copy is authoritative and is listed first. The worktree spellings
# stay as a fallback for a checkout that predates the symlink.
# A stop, in the journal a person reads.
#
# Every failure exit here was Telegram-only, and Telegram is unconfigured by
# design — so a round that died left the board reading "implementing (cycle 1)"
# for ever and nothing anywhere durable saying otherwise. The [CLARIFY] path
# was fixed for exactly this; the failure paths were not.
# ONE way out, so there is one place to get it right.
#
# Eleven exit sites each journalled and notified on their own, and every bug in
# this factory's history was one of them forgetting half the job: a question
# that reached only Telegram, a death that reached nothing, a [STOP] that fired
# on a healthy round because its guard guarded the notify and not the journal.
# Patching each one individually is how it kept coming back. stop() does the
# whole job — journal, hand off, notify, exit — and the call sites say only
# WHY and WITH WHAT CODE.
# The other way out: a question. Deliberately not stop(), because a question is
# not a stop — it journals [CLARIFY] rather than [STOP], hands over with a
# different reason, and exits 4 so run.sh can tell it from a crash. Two exits,
# both one function, and nothing else in this file may call `exit` after a
# notify.
ask() {           # ask <question-line>
  mkdir -p "$(dirname "$_JOURNAL")" 2>/dev/null || true
  {
    # The tag kept whole. `${1#*:}` strips to the first colon, which ate
    # `[CLARIFY:` and left a stray `]` — so the line read `[CLARIFY] P1:REQ-010]
    # ...` and the severity and REQ-ID were lost to every parser downstream.
    printf '%s\n' "$1" | sed 's/^-[[:space:]]*//'

    printf '[ASSIGN] human cycle=0 :: the worker raised a question\n'
  } >> "$_JOURNAL" 2>/dev/null || true
  chmod 0666 "$_JOURNAL" 2>/dev/null || true
  notify clarify "$1"
  exit 4
}

stop() {          # stop <reason-tag> <code> <why> [detail]
  _journal_stop "$3" "${4:-}"
  notify "$1" "$3${4:+
$4}"
  exit "$2"
}

# park_retry — the session never ran, so nobody owes a decision.
#
# stop() ends with "[ASSIGN] human cycle=0 :: the round stopped; nobody is
# working on this", which is the correct thing to say about a model that
# produced a bad diff and the wrong thing to say about one that could not
# authenticate. The task is not stuck; the clock is. Writing [ASSIGN] human
# here is what put tasks 0027 and 0028 on a person's desk over an expired OAuth
# token and left them there for four weeks.
#
# [RETRY-AFTER] <epoch> is the whole contract. The dispatcher skips the task
# until that epoch and picks it up afterwards with nothing else required, so
# recovery needs no person and no restart.
park_retry() {            # park_retry <reason> <epoch> <detail>
  mkdir -p "$(dirname "$_JOURNAL")" 2>/dev/null || true
  {
    printf '[RETRY-AFTER] %s :: %s — the session did not run, so there is nothing to decide\n' "$2" "$1"
    printf '%s\n' "${3:-}" | head -c 400
  } >> "$_JOURNAL" 2>/dev/null || true
  chmod 0666 "$_JOURNAL" 2>/dev/null || true
  # Board only. notify.sh sends to Telegram for `waiting` and `too-big`
  # exclusively, and a clock running down is neither -- waking someone for it
  # is the noise the owner asked to be rid of.
  notify retry "$ID: $1 — retrying at $(date -u -d "@$2" +%H:%M) UTC, nothing needed from anyone" || true
  exit 75                 # EX_TEMPFAIL: tried, could not, will again
}

_journal_stop() {         # _journal_stop <why> [detail]
  mkdir -p "$(dirname "$_JOURNAL")" 2>/dev/null || true
  {
    printf '[STOP] %s\n' "$1"
    [ -n "${2:-}" ] && printf '%s\n' "$2" | head -c 600
    printf '[ASSIGN] human cycle=0 :: the round stopped; nobody is working on this\n'
  } >> "$_JOURNAL" 2>/dev/null || true
  chmod 0666 "$_JOURNAL" 2>/dev/null || true
}

answer_file() {
  local n="${ID#CARD-}" c root
  root="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
  for c in "$root/answers/CARD-$n.md" "$root/answers/$n.md" "$root/answers/$ID.md" \
           "answers/$ID.md" "answers/CARD-$n.md" "answers/$n.md"; do
    [ -f "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

if [ -n "$(clarify_line)" ]; then
  if [ "$RESUME" != "--resume" ]; then
    echo "A [CLARIFY] is open on this task:" >&2
    clarify_line >&2
    echo "Answer it in answers/CARD-${ID#CARD-}.md, then: ./ralph.sh $ID --resume" >&2
    exit 1
  fi
    ANSWER="$(answer_file)" || {
      echo "--resume needs answers/CARD-${ID#CARD-}.md. Refusing to clear a question nobody answered." >&2
      exit 1; }
    # Clear the question. The ANSWER is referenced, never pasted: CLAUDE.md is
    # explicit that an answer is not an assumption, and pasting it produced an
    # untagged Assumptions bullet that failed status-lint — the machine handing
    # the worker a STATUS.md it then had to repair.
    #
    # The old rule was `/\[CLARIFY:/ { next }`, which deleted ONE physical line
    # of a bullet that wraps over twelve: the question vanished and its
    # reasoning stayed behind as loose prose under ### Blocked, still describing
    # a problem that had been settled. A continuation is an indented or blank
    # line; the bullet ends at the next top-level bullet or heading.
    #
    # Blocked gets `- none` when its last question goes, because an empty
    # section fails the schema. And "Next single action" is rewritten, because
    # "Wait for a human on the [CLARIFY] above" is false the moment there is no
    # [CLARIFY] above.
    #
    # Idempotent: after the first run there is no [CLARIFY] to match, so a
    # second --resume changes nothing.
    awk -v ANS="$ANSWER" '
      /^### / {
        if (sec == "Blocked" && !bullet) { print "- none"; print "" }
        sec = substr($0, 5); skip = 0; bullet = 0; print; next
      }
      /^-?[[:space:]]*\[CLARIFY:/ { skip = 1; next }
      skip == 1 {
        if ($0 ~ /^[[:space:]]*$/) next
        if ($0 ~ /^[[:space:]]+[^[:space:]]/) next
        skip = 0
      }
      sec == "Next single action" {
        if (!nsa) { print "Resume the task: the question is answered in " ANS "."; nsa = 1 }
        next
      }
      { if (sec == "Blocked" && $0 ~ /^-[[:space:]]/) bullet = 1; print }
      END {
        if (sec == "Blocked" && !bullet) print "- none"
        if (sec == "Next single action" && !nsa) print "Resume the task: the question is answered in " ANS "."
      }' STATUS.md > STATUS.md.tmp && mv STATUS.md.tmp STATUS.md
    # The decision belongs in the thread a person reads, not only in a file.
    printf '[ANSWER] cycle=0 :: human answered; see %s\n' "$ANSWER" >> "$_JOURNAL" 2>/dev/null || true
    chmod 0666 "$_JOURNAL" 2>/dev/null || true
  echo "cleared the [CLARIFY]; resuming task $ID"
fi

rm -f "$SENTINEL"      # a sentinel left by a previous run must never be acted on twice

i=0; soft=0; restarts=0; stalled=0; lint_fails=0
# grep -c prints 0 AND returns 1 on no match, so `|| echo 0` would yield
# "0\n0" and every arithmetic comparison below would fail.
done_count() { local n; n=$(grep -c '^- \[[xX]\]' STATUS.md 2>/dev/null); echo "${n:-0}"; }
prev_done=$(done_count)
prev_head=$(git rev-parse HEAD 2>/dev/null || echo none)

# The worker's own gates. Gate 6 wants acceptance tests, which only QA may
# write — see the note on it in checks.sh. The full oracle runs at task exit.
export FACTORY_PHASE=worker

# Record that the worker has the task, in the project's journal. run.sh writes
# this when it drives the loop, but the chain a person reads has to be right
# however the phase was started — and without it a task that came BACK from a
# defect shows no return hop at all, so the board reads as though QA sent it
# back to nobody.
# Nor here, for the same reason: the last line already saying it is the one
# case where saying it again tells a reader something that did not happen.
_last="$(tail -n 1 "$_JOURNAL" 2>/dev/null || true)"
case "$_last" in
  '[ASSIGN] work'*|'[ASSIGN] delivery'*) _repeat=1 ;;
  *) _repeat=0 ;;
esac
if [ "$_repeat" -eq 0 ] &&
   { [ "$(grep -c '^\[ASSIGN\] work' "$_JOURNAL" 2>/dev/null | head -1)" -eq 0 ] ||
     [ "$(tail -n 20 "$_JOURNAL" 2>/dev/null | grep -c '^\[ASSIGN\] work')" -eq 0 ]; }; then
  # Counted into a variable with a default. `grep -c | head -1` on a file that
  # does not exist yet prints NOTHING, so the line came out "cycle= ::" — the
  # same hole as `|| echo 0` giving "0\n0", from the other side.
  _defects="$(grep -c '^\[DEFECT' "$_JOURNAL" 2>/dev/null | head -1)"
  printf '[ASSIGN] work cycle=%s :: implementing\n' \
         "${_defects:-0}" >> "$_JOURNAL"
# Three users write this journal -- this loop and QA as delivery, the web
# server as product -- and whoever creates it first otherwise locks the rest
# out. QA died on Permission denied here with its review already written.
chmod 0666 "$_JOURNAL" 2>/dev/null || true
fi

while ! ./checks.sh >>"$LOG" 2>&1; do

  # B9 — status-lint runs BEFORE the round, not after. Without it nothing
  # enforces the anchors in Rejected approaches, gate 10's carry-forward check
  # finds nothing to carry, and the whole task-log discipline degrades to a
  # no-op with every test still green.
  # The lint gates the round, but ONLY a round can fix STATUS.md — refusing to
  # start therefore deadlocks the task permanently, and costs a human
  # intervention to break. So: hand the failure TO the agent as its first
  # instruction instead of locking it out. The file still cannot stay broken,
  # because the gate keeps failing until it is fixed.
  LINT_FIX=""
  if ! lint_out=$(./scripts/status-lint.sh STATUS.md 2>&1); then
    printf '%s\n' "$lint_out" >>"$LOG"
    lint_fails=$((lint_fails + 1))
    if [ "$lint_fails" -ge 3 ]; then
      stop failed 1 "STATUS.md failed its schema lint three rounds running" "$(tail -30 "$LOG")"
    fi
    LINT_FIX="BEFORE ANYTHING ELSE, repair STATUS.md. It fails its schema lint:
$lint_out
Fix exactly that, then continue with the task.

"
  fi

  i=$((i + 1))
  echo "── round $i/$MAX_ITER ──"

  # S3 — bound the call itself. The wall-clock check below runs AFTER the
  # model returns, so without this one hung session holds the loop open
  # indefinitely: precisely the never-terminating session this design exists
  # to avoid.
      # The human's decisions, in the round prompt.
      #
      # answers/ was only ever read by the [CLARIFY] resume path, and a re-stamp
      # resets STATUS.md, so the question was gone and the block never ran. The
      # answer sat one symlink away, readable and unread, and the worker built
      # the reading the human had rejected — twice — because the live acceptance
      # test asserted it and nothing else spoke for the human.
      #
      # A decision the human has made outranks a test that contradicts it, and
      # the worker may not edit tests/acceptance/ — so the only correct move
      # there is to stop and say so. That is spelled out rather than implied.
      ANSWERS=""
      _ANSWER_FILE="$(answer_file 2>/dev/null || true)"
      if [ -n "$_ANSWER_FILE" ] && [ -s "$_ANSWER_FILE" ]; then
        ANSWERS="
      DECISIONS THE HUMAN HAS ALREADY MADE ON THIS TASK ($_ANSWER_FILE):
      $(tail -n "${PROMPT_TAIL_LINES:-200}" "$_ANSWER_FILE")
      
      These outrank your own reading of the requirement. If an acceptance test
      asserts the opposite of one of them, do NOT implement the test and do NOT
      edit it — you may not touch tests/acceptance/. Stop with a [CLARIFY] in
      STATUS.md naming the test and the decision it contradicts, so QA can
      change it. Implementing a test you know contradicts the human is the one
      failure this factory exists to prevent.
      "
      fi


  # The worker's own permissions, the mirror of qa.sh's.
  #
  # The worker and QA are the same Unix user and differ only here, so this is
  # the only layer that can tell them apart. It used to live in delivery's
  # user-level settings — where denying tests/acceptance/ to stop the worker
  # also stopped QA, which is the one agent that must write them.
  #
  # Gate 8 is still the enforcement; this only keeps the model from trying.
  WORK_SETTINGS="$(dirname "$LOG")/work-settings.json"
  cat > "$WORK_SETTINGS" <<JSON
{
  "permissions": {
    "deny": [
      "Edit(tests/acceptance/**)", "Write(tests/acceptance/**)",
      "MultiEdit(tests/acceptance/**)", "NotebookEdit(tests/acceptance/**)",
      "Edit(review/**)", "Write(review/**)", "MultiEdit(review/**)"
    ]
  }
}
JSON

  out=$(FACTORY_CARD_ID="$ID" FACTORY_ITER="$i" \
        timeout "$MAX_SECONDS" claude -p "${MODEL_ARGS[@]}" --settings "$WORK_SETTINGS" "${LINT_FIX}$(cat .agents/roles/work.md)

Task: $ID
Requirements claimed: $(cat .card-reqs)
Your brief: $(find tasks -name "$ID-*.md" -print -quit 2>/dev/null)

  Your brief also: $ANSWERS

Read STATUS.md first. Run ./checks.sh. Commit when it passes." \
        --output-format json 2>>"$LOG")
  rc=$?

  # B6 — the hook writes .hardcap before exiting 2, which is the only way this
  # loop can learn the context cap was hit: the hook runs inside the claude
  # subprocess and we see nothing but an exit code and possibly no JSON.
  if [ -f "$SENTINEL" ]; then
    hc_iter=$(sed -n 's/^iter=//p' "$SENTINEL" | head -1)
    rm -f "$SENTINEL"
    if [ "${hc_iter:-1}" = "1" ]; then
      # Round 1 has the smallest STATUS.md this task will ever have. If that
      # does not fit, nothing downstream gets cheaper — retrying is paying
      # twice for the same answer.
      stop too-big 1 "hard cap on round 1 — this task should have been three tasks"
    fi
    now_done=$(done_count)
    if [ "$now_done" -gt "$prev_done" ] && [ "$restarts" -lt 2 ]; then
      restarts=$((restarts + 1)); prev_done=$now_done
      echo "hard cap, but Done grew — restarting fresh from STATUS.md ($restarts/2)"
      continue
    fi
    stop too-big 1 "hard cap with no progress, restart budget spent"
  fi

  # Inside the conditional, not before it. Placed above a one-liner `if` this
  # ran on EVERY round: RAG-4 succeeded with a [STOP] no response within 14400s
  # and "nobody is working on this" sitting in the middle of its journal, two
  # lines before QA picked it up and passed it. A false stop is worse than no
  # stop — it is the record saying the opposite of what happened.
  if [ "$rc" -eq 124 ]; then
    stop timeout 1 "no response within ${MAX_SECONDS}s"
  fi
  # Record WHY before dying.
  #
  # $out is the claude result JSON — the only artefact that says how the
  # session ended — and it was captured into a variable and thrown away. $rc
  # was never logged at all. So the loop's account of its own death was
  # `tail -30 $LOG`, which held nothing but a green oracle run, and the real
  # cause (a dropped HTTPS response mid-stream) was recoverable only from
  # ~/.claude/projects/**/*.jsonl, which the factory does not know exists.
  if [ "$rc" -ne 0 ]; then
    {
      printf '\n--- round %s: claude exited %s ---\n' "$i" "$rc"
      printf '%s\n' "$out" | head -c 4000
    } >> "$LOG"
    # Ran out, or was wrong? The exit code cannot tell -- `claude -p` exits 1
    # for an expired token and 1 for a model that wrote nonsense -- so the
    # message decides. Exhaustion is a clock problem with no human decision in
    # it; a defect is everything else and still stops the round.
    if _cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
      park_retry "${_cls%% *}" "${_cls##* }" "round $i exited $rc"
    fi
    stop failed 1 "round $i: the session exited $rc" "$out"
  fi

  # The soft cap asks "is this task too big for ONE context?", so the measure
  # is the LARGEST SINGLE TURN, not the round's total.
  #
  # Summing is wrong twice over. input_tokens alone is ~2 because the context
  # arrives as cache_read/cache_creation — that undercounts by three orders of
  # magnitude. But summing cache_read across turns OVER-counts just as badly:
  # one `claude -p` makes many internal turns and each re-reads the same cached
  # prefix, so a 20k context reported across 30 turns looks like 600k.
  #
  # .usage.iterations[] carries per-turn figures. Take the max.
  used=$(jq -e '[ (.usage.iterations // [ .usage ])[]
                  | (.input_tokens // 0) + (.cache_read_input_tokens // 0)
                  + (.cache_creation_input_tokens // 0) + (.output_tokens // 0) ]
                | max' <<<"$out" 2>/dev/null) || {
    { printf '\n--- round %s: unparseable result ---\n' "$i"
      printf '%s\n' "$out" | head -c 4000; } >> "$LOG"
    stop failed 1 "round $i: the session returned nothing parseable" "$out"; }
  echo "  round $i: peak context ${used} tokens (soft cap ${SOFT_TOKENS})" | tee -a "$LOG"

  # [CLARIFY] — stop immediately and put the question itself on the phone.
  q="$(grep -E "$SIGNAL_CLARIFY_RE" STATUS.md 2>/dev/null | head -1)"
  if [ -n "$q" ]; then
    # Journal it. notify was the ONLY channel here, and notify is Telegram —
    # so with no token configured a worker's question existed nowhere but
    # STATUS.md inside a worktree. It never reached the journal, so the board
    # had nothing to show and the attention list stayed empty while the loop
    # sat waiting on a human who was never told. Every QA path journals
    # through hand_to; this one did not.
    ask "$(clarify_body)"
  fi

  # S4 — an [ASSUME] is a merge blocker, not a stop. Surface it and continue.
  a="$(grep -E "$SIGNAL_ASSUME_RE" STATUS.md 2>/dev/null | head -1)"
  [ -n "$a" ] && notify clarify "assumption recorded, acknowledge before merge: $a"

  # Soft token cap: one spike is fine, two consecutively means the task is
  # too big for one context and no amount of retrying changes that.
  if [ "$used" -gt "$SOFT_TOKENS" ]; then
    soft=$((soft + 1)); trim_status STATUS.md
    if [ "$soft" -ge 2 ]; then
      stop too-big 1 "two rounds over ${SOFT_TOKENS} tokens — split this task"
    fi
  else
    soft=0
  fi

  # DEC-1 — stop early when nothing is moving. "Stuck" and "slow" need
  # different responses from you, and telling them apart costs four lines.
  now_done=$(done_count)
  now_head=$(git rev-parse HEAD 2>/dev/null || echo none)
  if [ "$now_done" -le "$prev_done" ] && [ "$now_head" = "$prev_head" ]; then
    stalled=$((stalled + 1))
    if [ "$stalled" -ge 2 ]; then
      # "Nothing changed" and "nothing LEFT to change" look identical from
      # here, and they are opposite outcomes. The loop condition is
      # `while ! ./checks.sh`, so it would have told them apart one line
      # later — but this stop fires first, and it killed a task whose work was
      # complete and whose oracle was green. The worker had committed
      # everything in an earlier round; there was nothing to do, and it was
      # stopped for not doing it. Ask the oracle before calling it a stall.
      if ./checks.sh >>"$LOG" 2>&1; then
        echo "  nothing left to change and the oracle is green — done" | tee -a "$LOG"
        break
      fi
      stop stalled 1 "no progress for two rounds" "$(tail -30 "$LOG")"
    fi
  else
    stalled=0
  fi
  prev_done=$now_done; prev_head=$now_head

  if [ "$i" -ge "$MAX_ITER" ]; then
    # Same question as the stall above: the last round may well have been
    # the one that finished it.
    if ./checks.sh >>"$LOG" 2>&1; then
      echo "  the last round closed it and the oracle is green — done" | tee -a "$LOG"
      break
    fi
    stop failed 1 "round $i: reached the round cap" "$(tail -30 "$LOG")"
  fi
done

# NOT `|| true`. A card that passed every gate but could not be delivered is
# not ready for review — it is a card that shipped nothing while reporting
# success. That is the one thing this loop must never do: every exit path
# notifies and stops, and a silent push failure is a silent exit.
#
# A repo with no remote at all is a different case from a push that failed, and
# conflating them stopped the factory dead: the first task to go green on a
# local-only project reported failure and never reached QA, with the work sitting
# complete on its branch. "Delivered" means "on a branch a reviewer can reach",
# and where there is no remote that branch is the local one — which is exactly
# what merge-task.sh already merges from.
#
# It has to be DECLARED, not inferred, or a project whose remote silently
# disappears quietly downgrades to local delivery and nobody is told. So an
# absent remote is still a hard failure unless factory.conf says local.
if ! git remote get-url origin >/dev/null 2>&1; then
  if [ "${DELIVERY:-remote}" != local ]; then
    stop failed 1 "passed every gate but there is nowhere to deliver"
  fi
  notify pr "task $ID passed ./checks.sh — branch feature/$ID is ready for review (local delivery, no remote)"
  echo "PASS — task $ID is ready for review on local branch feature/$ID"
  exit 0
fi
if ! git push origin "HEAD:refs/heads/feature/$ID" >>"$LOG" 2>&1; then
  stop failed 1 "passed every gate but the push failed"
fi
notify pr "task $ID passed ./checks.sh — branch feature/$ID is ready for review"
echo "PASS — task $ID is ready for review"
