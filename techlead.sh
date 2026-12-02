#!/usr/bin/env bash
# ============================================================================
#  techlead.sh — deal the QA lead's criteria out into tasks.
#
#  Usage: techlead.sh <story-slug>          deal the criteria out into tasks
#         techlead.sh --review <task-num>  the last read before a human
#         techlead.sh --answer <task-num>  a worker asked something; settle it
#                                          from what is written down, or send it
#                                          up to product
#
#  ONE PASS, NO JUDGE. Measured on this machine, a qa-lead judging pass costs
#  ~61k output tokens and 1.2M cache-read — three times a drafting pass and the
#  most expensive role in the spec stage. A judging loop on every split would
#  have been the costliest thing here.
#
#  It is not needed, because the QA lead's criteria make the check arithmetic:
#  every criterion claimed exactly once, nothing invented, nothing dropped. That
#  is check-decomp.py, it costs nothing, and it cannot be argued with.
#
#  What arithmetic cannot catch is a split that is *wrong* rather than
#  mis-counted — two tasks that each pass alone with a gap between them. That is
#  phase 6's [SPLIT-WRONG], and that review was happening anyway.
#
#  Exit codes: 0 ready · 1 failure · 3 back to an agent · 4 a human must decide
# ============================================================================
set -uo pipefail

STORY="${1:?usage: techlead.sh <story-slug> | --review <task-num> | --answer <task-num>}"
MODE="${1}"; TASK="${2:-}"
ROOT="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=factory.conf
. ./factory.conf
# Tells a session that ran OUT from one that was WRONG, so exhaustion parks with
# a time on it instead of landing on a person's desk. See lib/retry.sh.
# Sourced defensively: a fixture repo and an older project copy do not carry
# lib/retry.sh, and an unconditional source turned "no such file" into a hard
# failure of every role in those repos. The fallback keeps the OLD behaviour --
# nothing is classified, so exhaustion fails as it used to -- which is worse
# than the fix and far better than a role that cannot start.
# Writes down what each model call cost, in the append-only journal.
# The role logs are truncated every run, so without this the factory
# cannot answer what it spent -- the owner's first reported problem.
if [ -f ./lib/spend.sh ]; then . ./lib/spend.sh; else record_spend() { return 0; }; fi
if [ -f ./lib/retry.sh ]; then
  . ./lib/retry.sh
else
  park_retry_now() { return 1; }
  classify_failure() { return 1; }
fi

# The model this role runs on, from factory.conf.
# How much of a journal or thread goes into a prompt.
#
# These used to be inlined whole. Linux caps a SINGLE argv string at
# MAX_ARG_STRLEN -- 128 KiB -- however large ARG_MAX is, and slugify's
# review/0015.md reached 1,117,993 bytes. Both `--review` and `--answer` then
# died with "Argument list too long" (exit 126) before reaching the model, so
# the tech lead could neither review nor answer that task. Same defect as the
# one fixed in qa.sh; this is the rest of its class.
PROMPT_TAIL_LINES="${PROMPT_TAIL_LINES:-200}"
MODEL_ARGS=(); [ -n "${LEAD_MODEL:-}" ] && MODEL_ARGS=(--model "$LEAD_MODEL")

mkdir -p spec tasks review answers
LOG="spec/techlead-$STORY.log"
JOURNAL="review/techlead-$STORY.md"
CRITFILE="review/criteria-$STORY.md"

notify() { ./lib/notify.sh "techlead-$STORY" "$1" "${2:-}" 2>/dev/null ||
           echo "warn: notify failed ($1)" >&2; }
record() { printf '%s\n' "$1" >> "$JOURNAL"; chmod 0666 "$JOURNAL" 2>/dev/null || true; }

case "$MODE" in
  --review) echo "── tech lead review: ${TASK:-?} ──" ;;
  --answer) echo "── tech lead answering: ${TASK:-?} ──" ;;
  *)        echo "── tech lead: $STORY ──" ;;
esac

# --- reviewing a finished task --------------------------------------------
# After QA has passed it and before a human sees it. The hole this plugs: QA
# writes the acceptance test AND its passing is the signal, so nothing checks
# that the test is a test. Gate 11 catches a test that asserts nothing; it
# cannot catch one that asserts something irrelevant.
if [ "$MODE" = "--review" ]; then
  [ -n "$TASK" ] || { echo "FAIL: --review needs a task number" >&2; exit 1; }
  NUM="$(printf '%04d' "$((10#${TASK#CARD-}))")"
  BRIEF="$(find tasks -name "$NUM-*.md" -print -quit 2>/dev/null)"
  [ -n "$BRIEF" ] || { echo "FAIL: no task brief for $NUM" >&2; exit 1; }
  ST="$(sed -n 's/^story: *//p' "$BRIEF" | head -1)"
  RJOURNAL="review/$NUM.md"
  # .board/ and not spec/: --review is dispatched from the WORK lane, which
  # runs as delivery, and spec/ is product:product 775 — delivery is `other`
  # there. The `2>>"$RLOG"` redirection failed before claude was ever executed,
  # so the review exited non-zero having done nothing, and dispatch.sh had
  # already burnt its .tried-review marker and never retried. .board/ is
  # delivery's own. The other three roles write spec/ as product and are fine.
  mkdir -p .board
  RLOG=".board/techlead-review-$NUM.log"

  # A task's work is its feature branch measured against its STORY branch, not
  # against the trunk.
  #
  # This said `git diff ${TRUNK:-main}...HEAD`, and the review runs in the
  # project checkout, which sits on the trunk — so HEAD *was* the trunk and the
  # diff was empty. The reviewer was handed no code whatsoever. It still found a
  # real missing assertion on task 0004, because the criteria and the test file
  # are readable on their own, but [REWORK] names a defect in the
  # implementation and could therefore never honestly fire. Half the role was
  # theatre.
  #
  # Three dots against the story branch is what the branch ADDED, which is the
  # question a reviewer is answering. It is non-empty exactly while the task is
  # between QA and its merge, which is where this review belongs.
  DIFF_REF="story/$ST...feature/CARD-$NUM"
  if ! git rev-parse --verify -q "feature/CARD-$NUM" >/dev/null 2>&1; then
    echo "FAIL: no feature/CARD-$NUM — nothing to review" >&2; exit 1
  fi
  DIFF_STAT="$(git diff --stat "$DIFF_REF" 2>/dev/null)"
  if [ -z "$DIFF_STAT" ]; then
    # Nothing to review. Which of the two reasons it is decides whether this is
    # a failure, and the first version called both a failure — so every
    # already-merged task logged a review failure on every restart, and four of
    # them did on the first sweep after this shipped. An expected state
    # reported as an error is how a log stops being read.
    if grep -qE '^[[:space:]]*\[MERGED\]' "$RJOURNAL" 2>/dev/null ||
       grep -qE '^status: *merged' logs/tasks/"$NUM"-*.md 2>/dev/null; then
      echo "$NUM: already merged — nothing left to review"
      exit 0
    fi
    # Not merged and still empty: the branch exists but adds nothing to its
    # story, so the work has not actually started. Dispatching a review for it
    # was wrong, and that IS worth a failure.
    echo "FAIL: $DIFF_REF is empty and $NUM has not merged — feature/CARD-$NUM" >&2
    echo "      adds nothing to story/$ST, so there is no work to review yet." >&2
    exit 1
  fi

  grep -qE '^[[:space:]]*\[READY\]' "$RJOURNAL" 2>/dev/null || {
    echo "FAIL: $NUM has no [READY] from QA — not ready for review" >&2; exit 1; }

  # Bounded like every other review here. Counted from the journal, so it
  # cannot drift from what actually happened.
  CYC=$(grep -cE '^\[(REWORK|WEAK-TEST|SPLIT-WRONG)' "$RJOURNAL" 2>/dev/null | head -1)
  CYC="${CYC:-0}"
  if [ "$CYC" -ge "${MAX_REVIEW_CYCLES:-3}" ]; then
    printf '[ASK] the tech lead has sent %s back %s times and it is still not right — decide this one\n' \
      "$NUM" "$CYC" >> "$RJOURNAL"
    ./lib/notify.sh "techlead-$NUM" waiting "$NUM: $CYC tech lead cycles — needs you" 2>/dev/null || true
    echo "$NUM: review cap reached"; exit 4
  fi

  RSET=".board/techlead-review-settings.json"   # delivery-writable, see RLOG above
  cat > "$RSET" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Bash(git log:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git grep:*)",
      "Bash(ls:*)", "Bash(find:*)"
    ],
    "deny": [
      "Edit", "Write", "MultiEdit", "NotebookEdit",
      "Bash(git commit:*)", "Bash(git push:*)"
    ]
  }
}
JSON

  rout=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$RSET" \
    "$(cat .agents/roles/techlead-review.md)

Task: $NUM
Story: $ST
Brief:
$(cat "$BRIEF")

The criteria this task claims are the contract. These are the ones it owns:
$(python3 scripts/list-criteria.py "$ST" 2>/dev/null)

The brief above lists the ids THIS task claims. Review only those; the rest
belong to sibling tasks.

The diff to read — this is what this task ADDED to its story, and it is the
only code you are judging:

  git diff $DIFF_REF

$DIFF_STAT

QA's review of it:
$( { printf '(the most recent %s lines of %s; the whole file is on disk at that path)\n' "${PROMPT_TAIL_LINES:-200}" "$RJOURNAL"; tail -n "${PROMPT_TAIL_LINES:-200}" "$RJOURNAL"; } )

End with exactly one verdict line, as the last line you write." \
    --output-format json < /dev/null 2>>"$RLOG")
  rrc=$?
  printf '%s' "$rout" | record_spend "$JOURNAL" techlead-review || true
  if [ "$rrc" -ne 0 ]; then
    { printf '\n--- techlead --review exited %s ---\n' "$rrc"; printf '%s\n' "$rout" | head -c 2000; } >> "$RLOG"
    printf '[STOP] the tech lead exited %s reviewing %s\n' "$rrc" "$NUM" >> "$RJOURNAL"
    exit 1
  fi
  printf '%s\n' "$rout" | head -c 4000 >> "$RLOG"

  # Parse the JSON, THEN match whole lines. A `grep -oE ... [^"]*` over the raw
  # JSON truncated the first real verdict this produced at the first quote
  # character in the reviewer's own prose — it read
  #   [WEAK-TEST:REQ-007] ... never asserts criterion `cf30dc08` (\
  # and lost the half that said what was missing. The finding was correct and
  # the harness could not carry it, which is the oldest bug in this codebase.
  VLINE="$(printf '%s' "$rout" | python3 -c '
import json, re, sys
raw = sys.stdin.read()
try:
    text = json.loads(raw).get("result") or ""
except Exception:
    text = raw
pat = re.compile(r"^\s*\[(APPROVE|REWORK|WEAK-TEST|SPLIT-WRONG|PREFERENCE)")
hits = [ln.strip() for ln in text.splitlines() if pat.match(ln)]
print(hits[-1] if hits else "")
')"
  if [ -z "$VLINE" ]; then
    printf '[STOP] the tech lead reviewed %s and gave no verdict line\n' "$NUM" >> "$RJOURNAL"
    echo "$NUM: no verdict"; exit 1
  fi

  # A REWORK that does not name a file, a line and a consequence is a
  # preference, and a preference does not block a merge. Enforced here, not
  # asked for in the prompt — a rule the reviewer can decline is not a rule.
  GRADED="$(printf '%s\n' "$VLINE" | python3 scripts/grade-review.py 2>/dev/null)"
  printf '%s\n' "$GRADED" >> "$RJOURNAL"
  chmod 0666 "$RJOURNAL" 2>/dev/null || true

  case "$GRADED" in
    \[APPROVE\]*|\[PREFERENCE\]*)
      ./lib/notify.sh "techlead-$NUM" pr "$NUM: the tech lead approves it" 2>/dev/null || true
      echo "$NUM: $GRADED"; exit 0 ;;
    \[WEAK-TEST*)
      echo "$NUM: back to the QA worker"; exit 3 ;;
    \[REWORK*)
      echo "$NUM: back to the tech worker"; exit 3 ;;
    \[SPLIT-WRONG\]*)
      echo "$NUM: back to the split"; exit 3 ;;
  esac
  exit 0
fi

# --- answering a question from the floor -----------------------------------
# A worker that cannot proceed writes [CLARIFY] on its task and stops. That
# question used to go straight to product, and product either answered it or
# asked a human: two hops for "which abstraction", "where does this belong",
# "is this the right seam" — questions the criteria and the code already answer.
# The tech lead is the cheapest reader that can settle those, and the only one
# that can settle them WITHOUT spending product's context or a human's
# attention.
#
# WHAT IT MAY ANSWER, AND WHY THE LINE IS THERE
# Only what is already written down: the criteria, the requirements, the brief,
# the code. Constitution invariant 4 says a requirement question is never
# answered by a model at any tier, and that is not weakened here — quoting a
# criterion back at a worker that missed it is reporting, not deciding. The
# moment an answer would require guessing what the person who asked for the
# feature wanted, it is an escalation. That rule cannot be left to the prompt,
# so the harness downgrades an uncited [ANSWERED] below.
if [ "$MODE" = "--answer" ]; then
  [ -n "$TASK" ] || { echo "FAIL: --answer needs a task number" >&2; exit 1; }
  NUM="$(printf '%04d' "$((10#${TASK#CARD-}))")"
  THREAD="review/$NUM.md"
  AJOURNAL="review/techlead-answer-$NUM.md"
  ALOG="spec/techlead-answer-$NUM.log"
  ANSWERFILE="answers/CARD-$NUM.md"
  # Its own journal, and NOT the task thread. The dispatcher reads this file to
  # decide whose turn it is, so the two verdicts have to be greppable — and
  # `[ANSWERED]` begins with `[ANSWER`, the prefix api.py matches in the thread
  # to mean "answered". Written there, the tech lead's verdict word would close
  # the question on the board on the tech lead's own say-so.
  arecord() { printf '%s\n' "$1" >> "$AJOURNAL"; chmod 0666 "$AJOURNAL" 2>/dev/null || true; }

  [ -f "$THREAD" ] || { echo "FAIL: no $THREAD — no question to answer" >&2; exit 1; }

  # The LAST decision on the thread decides, not whether a [CLARIFY] appears
  # anywhere: a task normally carries every question it has ever asked, and
  # matching them all would re-answer a question the worker resumed from weeks
  # ago. Captured and then matched with `case` — piping into `grep -q` SIGPIPEs
  # the upstream and pipefail reports 141 exactly when the match succeeded.
  #
  # [ANSWERED] is not in this alternation and must not be: it is the tech lead's
  # own verdict and it lives in $AJOURNAL, not here. `[ANSWER` would match its
  # prefix and the mode would decide it had already been answered by the worker.
  LASTQ="$(grep -oE '^[[:space:]]*\[(CLARIFY|SCOPE|ANSWER\]|ASK)' "$THREAD" \
           2>/dev/null | tr -d '[:blank:]' | tail -1)"
  case "$LASTQ" in
    \[CLARIFY|\[SCOPE) ;;
    \[ASK) echo "$NUM: a human has already been asked about this one"; exit 0 ;;
    *)     echo "$NUM: no open question"; exit 0 ;;
  esac

  # Product escalating to a human ends the chain. The tech lead answering after
  # that would be the factory answering its own question, which is the one thing
  # invariant 4 forbids outright.
  if grep -qE '^[[:space:]]*\[ASK' "review/product-$NUM.md" 2>/dev/null; then
    echo "$NUM: product has already sent this to a human"; exit 0
  fi

  BRIEF="$(find tasks -name "$NUM-*.md" -print -quit 2>/dev/null)"
  [ -n "$BRIEF" ] || { echo "FAIL: no task brief for $NUM" >&2; exit 1; }
  ST="$(sed -n 's/^story: *//p' "$BRIEF" | head -1)"

  # The whole question, and the thread it sits in. A [CLARIFY] wraps over
  # several lines — RAG-5's ran to twelve — so the thread goes in whole and the
  # last question line is pointed at rather than extracted.
  Q="$(grep -E '^[[:space:]]*\[(CLARIFY|SCOPE)' "$THREAD" | tail -1)"

  # Counted from the journal like every other cycle here, so it cannot drift
  # from what happened. Both verdicts count: a task whose worker has asked three
  # questions is churning whether they were answered or sent up, and at that
  # point the thing that needs a human is the task, not the question.
  CYC=$(grep -cE '^[[:space:]]*\[(ANSWERED|ESCALATE:product)\]' "$AJOURNAL" 2>/dev/null | head -1)
  CYC="${CYC:-0}"
  if [ "$CYC" -ge "${MAX_REVIEW_CYCLES:-3}" ]; then
    # UP, not out. The chain is worker -> tech lead -> product -> human, and
    # this wrote [ASK], which ends at a person — so the one hop with more
    # context than the tech lead was skipped at exactly the moment the tech
    # lead admitted it could not settle the thing. Product hardened the ask
    # with the owner and holds the reasoning behind every requirement; if the
    # answer exists anywhere short of asking, it is there.
    #
    # Product escalates to a human itself when it cannot settle it either, so
    # nothing is trapped: this lengthens the chain by one rung, it does not
    # close the exit.
    arecord "$(printf '[ESCALATE:product] %s has raised %s question(s) the tech lead has ruled on and it is still asking — product owns the requirement' \
      "$NUM" "$CYC")"
    ./lib/notify.sh "techlead-$NUM" waiting "$NUM: $CYC questions ruled on — up to product" \
      2>/dev/null || true
    echo "$NUM: question cap reached — up to product"; exit 4
  fi

  # The diff so far, which may not exist: a worker often asks before it has
  # committed anything, and --review's hard refusal on a missing branch would be
  # wrong here. "Nothing yet" is an answerable state.
  DIFF_REF=""
  if git rev-parse --verify -q "feature/CARD-$NUM" >/dev/null 2>&1 &&
     git rev-parse --verify -q "story/$ST" >/dev/null 2>&1; then
    DIFF_REF="story/$ST...feature/CARD-$NUM"
  fi
  if [ -n "$DIFF_REF" ]; then
    DIFF_STAT="$(git diff --stat "$DIFF_REF" 2>/dev/null)"
    DIFF_HINT="  git diff $DIFF_REF"
  else
    DIFF_STAT="(no feature/CARD-$NUM yet — the worker has committed nothing)"
    DIFF_HINT="  (nothing committed yet; read the files in the brief)"
  fi

  # READ-ONLY, including answers/. The answer is appended by this script from
  # the verdict line, not written by the agent: $ANSWERFILE is the only record
  # of what was decided on this task, product writes to it too, and an agent
  # with Write there can replace that record with one round's opinion. Append is
  # a property of the harness here, not a request in the prompt.
  ASET="spec/techlead-answer-settings.json"
  cat > "$ASET" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Bash(git log:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git grep:*)",
      "Bash(ls:*)", "Bash(find:*)"
    ],
    "deny": [
      "Edit", "Write", "MultiEdit", "NotebookEdit",
      "Bash(git commit:*)", "Bash(git push:*)"
    ]
  }
}
JSON

  PRIOR="(nothing has been decided on this task yet)"
  # Bounded: this file gains an entry per ruling and ends up in argv.
  [ -f "$ANSWERFILE" ] && PRIOR="$(tail -n "${PROMPT_TAIL_LINES:-200}" "$ANSWERFILE")"

  arecord "[ASSIGN] techlead cycle=$CYC :: the tech lead is reading the question on $NUM"

  aout=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$ASET" \
    "$(cat .agents/roles/techlead-answer.md)

Task: $NUM
Story: $ST

The question, as the worker wrote it:
$Q

The whole thread, for what has already been said about it — $THREAD:
$( { printf '(the most recent %s lines of %s; the whole file is on disk at that path)\n' "${PROMPT_TAIL_LINES:-200}" "$THREAD"; tail -n "${PROMPT_TAIL_LINES:-200}" "$THREAD"; } )

The task brief:
$(cat "$BRIEF")

The criteria this story is held to. These are written down, so they are yours to
quote:
$(python3 scripts/list-criteria.py "$ST" 2>/dev/null)

The requirements are in requirements/$ST.md.

Already decided on this task, in $ANSWERFILE — do not contradict it and do not
re-decide it:
$PRIOR

The work so far:
$DIFF_HINT

$DIFF_STAT

End with exactly one verdict line, as the last line you write." \
    --output-format json < /dev/null 2>>"$ALOG")
  arc=$?
  printf '%s' "$aout" | record_spend "$JOURNAL" techlead-answer || true
  if [ "$arc" -ne 0 ]; then
    { printf '\n--- techlead --answer exited %s ---\n' "$arc"; printf '%s\n' "$aout" | head -c 2000; } >> "$ALOG"
    arecord "[STOP] the tech lead exited $arc on the question on $NUM"
    exit 1
  fi
  printf '%s\n' "$aout" | head -c 4000 >> "$ALOG"

  # Parse the JSON, then match whole lines — the same bug --review paid for:
  # a grep over the raw JSON truncates the verdict at the first quote in the
  # agent's own prose and loses the half that says what was decided.
  #
  # AND GRADE IT. An [ANSWERED] that cites no REQ-ID, no criterion id and no
  # file path is not a report of what is written down — it is this role's one
  # forbidden move, stated with authority — so it is rewritten as an escalation
  # with every word kept, exactly as grade-review.py downgrades a [REWORK] that
  # names no locus. A rule the agent can decline is not a rule.
  AVERDICT="$(printf '%s' "$aout" | python3 -c '
import json, re, sys
raw = sys.stdin.read()
try:
    text = json.loads(raw).get("result") or ""
except Exception:
    text = raw
pat = re.compile(r"^\s*\[(ANSWERED|ESCALATE:product)\]\s*(.*)$")
hits = [m for m in (pat.match(ln) for ln in text.splitlines()) if m]
if not hits:
    sys.exit(0)
kind, body = hits[-1].group(1), hits[-1].group(2).strip()
cite = re.compile(r"REQ-\d{3}|\bc[0-9a-f]{7,}\b|[\w./-]+\.(?:py|md|sh|toml|json|txt|cfg|ini|sql|ya?ml)\b")
if kind == "ANSWERED" and not (body and cite.search(body)):
    print("[ESCALATE:product] " + (body or "(the tech lead wrote no answer)")
          + " -- downgraded from [ANSWERED]: it cites no REQ-ID, no criterion id"
          + " and no file, so it is a decision and not a reading")
    print("no citation in the answer", file=sys.stderr)
else:
    print("[" + kind + "] " + body)
')"
  if [ -z "$AVERDICT" ]; then
    arecord "[STOP] the tech lead read the question on $NUM and gave no verdict line"
    echo "$NUM: no verdict"; exit 1
  fi

  case "$AVERDICT" in
    \[ANSWERED\]*)
      # THE ANSWER LANDS BEFORE THE VERDICT IS RECORDED. The journal line is a
      # claim that the worker has an answer, and the dispatcher routes on it; a
      # claim that outlives the thing it claims is how this loop comes to believe
      # a question was settled while the answer went nowhere. So: write, check,
      # then record.
      #
      # Appended, never overwritten. This file is the whole record of what was
      # decided on this task and the worker reads it verbatim on its next round,
      # so only the verdict goes in — the reasoning stays in $ALOG. Loose prose
      # here is how an aside becomes a requirement nobody asked for.
      #
      # The write is checked because this runs as `product` while the answer
      # lands beside files `delivery` created, and every recurring bug in this
      # factory is an agent producing the right output into a file the harness
      # could not write.
      #
      # The status is captured on its own line and NOT tested with `if ! {…} >>`.
      # Bash gives a compound command whose redirection failed a status of 1, but
      # negated — `if ! { printf a; } >> unwritable` — the branch does not fire,
      # so the obvious spelling of this guard reports success on exactly the
      # failure it exists to catch. Measured, on this bash.
      { printf '\n## %s — the tech lead, on the question in %s\n\n' \
          "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$THREAD"
        printf '%s\n' "${AVERDICT#\[ANSWERED\] }"
        printf '\nAsked: %s\nReasoning: %s\n' "$Q" "$ALOG"
      } >> "$ANSWERFILE"
      wrc=$?
      if [ "$wrc" -ne 0 ] || [ ! -s "$ANSWERFILE" ]; then
        arecord "[STOP] the tech lead answered $NUM and $ANSWERFILE could not be written"
        echo "FAIL: cannot write $ANSWERFILE — the answer would be lost" >&2
        exit 1
      fi
      chmod 0666 "$ANSWERFILE" 2>/dev/null || true
      arecord "$AVERDICT"
      # One inert breadcrumb on the thread a human reads, best-effort: it is a
      # pointer, and the answer above is the record. [NOTE] and not [ANSWERED]
      # because api.py matches the thread's marks by the prefix "[ANSWER", so
      # the tech lead's own verdict word would read there as the human having
      # answered — and [NOTE] is documented as moving nothing by accident.
      printf '[NOTE] techlead :: answered the question from the criteria and the code; see %s\n' \
        "$ANSWERFILE" >> "$THREAD" 2>/dev/null || true
      chmod 0666 "$THREAD" 2>/dev/null || true
      ./lib/notify.sh "techlead-$NUM" pr "$NUM: the tech lead answered the question" 2>/dev/null || true
      echo "$NUM: answered by the tech lead"; exit 0 ;;
    \[ESCALATE:product\]*)
      arecord "$AVERDICT"
      printf '[NOTE] techlead :: this one belongs to product — see %s\n' \
        "$AJOURNAL" >> "$THREAD" 2>/dev/null || true
      chmod 0666 "$THREAD" 2>/dev/null || true
      echo "$NUM: up to product"; exit 3 ;;
  esac
  # Unreachable: the parser above emits one of those two or nothing at all. If a
  # third verdict is ever added and this is forgotten, it says so rather than
  # exiting 0 on a verdict nothing acted on.
  arecord "[STOP] the tech lead gave a verdict this script does not route: $AVERDICT"
  echo "$NUM: unroutable verdict"; exit 1
fi


[ -f "$CRITFILE" ] || {
  echo "FAIL: no $CRITFILE — the QA lead has not written the criteria yet" >&2; exit 1; }
grep -qE '^[[:space:]]*\[READY\]' "review/design-$STORY.md" 2>/dev/null || {
  echo "FAIL: $STORY has no [READY] verdict — the QA lead has not passed it" >&2; exit 1; }

# A SHIPPED STORY IS NOT SPLIT AGAIN.
#
# This is the one that bit. keyword-search was built, reviewed and merged before
# the tech lead existed, so its tasks carry no `criteria:` line and
# check-decomp.py therefore refuses the split — which read, to the loop below,
# as "needs splitting". The dispatcher duly ran this, and it rewrote the brief
# of a task whose log says merged and invented nine more beside it. Rewriting
# the record of work that has already shipped is worse than refusing to touch
# it, and gate 8 caught it only because the file happened to be product-owned.
#
# A merged task log is the evidence, because it is what merge-task.sh stamps and
# what gate 10 reads.
for _lg in logs/tasks/*.md; do
  [ -f "$_lg" ] || continue
  _n="$(basename "$_lg" | cut -d- -f1)"
  # A glob inside [ -f ] does not expand — shellcheck SC2144, and it would have
  # tested the literal pattern and silently never matched, so the guard would
  # have let every shipped story straight through.
  _briefs=( "tasks/$STORY/$_n-"*.md )
  [ -f "${_briefs[0]}" ] || continue
  if grep -qE '^status: *merged' "$_lg" 2>/dev/null; then
    echo "$STORY: task $_n has already merged — a shipped story is not re-split." >&2
    echo "  Its tasks predate the criteria format, which is why check-decomp" >&2
    echo "  refuses them. That is history, not work to do." >&2
    exit 0
  fi
done

# Already split and balanced? Then there is nothing to do, and re-running must
# not deal the same criteria out a second time.
if [ -d "tasks/$STORY" ] && [ -n "$(ls -A "tasks/$STORY" 2>/dev/null)" ]; then
  if python3 scripts/check-decomp.py "$STORY" "${MAX_CRITERIA_PER_TASK:-}" >/dev/null 2>&1; then
    echo "$STORY: already split and the arithmetic balances"; exit 0
  fi
fi

# It may write tasks and nothing else. requirements/ is product's and the
# criteria are the QA lead's: a tech lead that could edit either could make its
# own split balance by changing the contract instead of the dealing.
SETTINGS="spec/techlead-settings.json"
cat > "$SETTINGS" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Edit(tasks/**)", "Write(tasks/**)", "MultiEdit(tasks/**)",
      "Bash(git log:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git grep:*)",
      "Bash(ls:*)", "Bash(find:*)",
      "Bash(python3 scripts/check-decomp.py:*)"
    ],
    "deny": [
      "Edit(requirements/**)", "Write(requirements/**)", "MultiEdit(requirements/**)",
      "Edit(review/**)", "Write(review/**)", "MultiEdit(review/**)",
      "Edit(src/**)", "Write(src/**)", "Edit(tests/**)", "Write(tests/**)",
      "Edit(checks.sh)", "Write(checks.sh)", "Edit(scripts/**)", "Write(scripts/**)",
      "Bash(git commit:*)", "Bash(git push:*)"
    ]
  }
}
JSON

CAP="${MAX_CRITERIA_PER_TASK:-4}"
record "[ASSIGN] techlead cycle=0 :: splitting $STORY"

# The requirements go by REFERENCE, not inlined.
#
# This prompt was one argv string containing the whole requirements file. After
# three hardening rounds that file reached 112 KB, the prompt passed 151 KB, and
# the kernel refused it: MAX_ARG_STRLEN caps a SINGLE argv string at 128 KiB
# however large ARG_MAX is. techlead exited 126 with "Argument list too long" on
# the line below.
#
# What made that expensive is how it surfaced. Step 5 of the spec lane deletes
# tasks/<story>/*.md before splitting, because a split REPLACES a decomposition
# and the tech lead has no delete permission by design. So the sequence was:
# delete twelve task briefs, fail to spawn, and report twelve failures reading
# "REQ-001 is claimed by no task — it would ship with no acceptance test". Every
# one of those describes the dispatcher's own delete. The actual cause -- a
# prompt too long to hand to execve -- appeared only in a log nobody was reading.
#
# This is the fourth site in this class. I fixed three in qa.sh and techlead.sh
# and wrote at the time that fixing an instance is not fixing a class; the class
# is still open at five sites that inline a growing file, and the structural fix
# is to pipe prompts on stdin, which `claude -p` supports. Until that lands,
# every such site needs a bound and an assertion.
#
# The criteria stay inline: they are the contract being dealt out, the arithmetic
# must balance over all of them, and a truncated list would silently drop work.
# The requirements are reference material the tech lead can Read -- it is granted
# Read, Glob and Grep -- so it gets the head of the file for immediate context
# and the path for the rest.
REQ_HEAD_LINES="${REQ_HEAD_LINES:-120}"

PROMPT="$(cat .agents/roles/techlead.md)

Story: $STORY
Requirements: requirements/$STORY.md

$( { printf 'The first %s lines are below. THE FILE IS LONGER THAN THIS -- read\n' "$REQ_HEAD_LINES"
     printf 'requirements/%s.md from disk before you split anything, or you will deal out\n' "$STORY"
     printf 'criteria against requirements you have not seen.\n\n'
     head -n "$REQ_HEAD_LINES" "requirements/$STORY.md"; } )

The criteria the QA lead wrote. These are the contract — deal them out, add
nothing, drop nothing. Each is shown with the id you must claim it by:

$(python3 scripts/list-criteria.py "$STORY")

Numbers already used under tasks/, so you keep counting rather than colliding:
$(find tasks -name '[0-9][0-9][0-9][0-9]-*.md' -printf '  %f\n' 2>/dev/null | sort | tail -12)

No task may claim more than $CAP criteria.

Write the task files, then run:
  python3 scripts/check-decomp.py $STORY $CAP
and fix what it refuses. It is arithmetic — if it refuses, you dropped,
duplicated or invented something, and it will say which."

# Assert the bound rather than discovering it as exit 126. MAX_ARG_STRLEN is
# 128 KiB; 100 KB leaves room for the settings path and the model arguments that
# share the same argv. A prompt over the bound is a defect in whatever this
# inlines, and saying so here costs one clear line in the journal instead of a
# deleted decomposition and twelve misleading failures.
PBYTES=$(printf '%s' "$PROMPT" | wc -c)
if [ "$PBYTES" -gt "${MAX_PROMPT_BYTES:-100000}" ]; then
  { printf '\n--- techlead split prompt is %s bytes, over the %s byte bound ---\n' \
      "$PBYTES" "${MAX_PROMPT_BYTES:-100000}"
    printf 'MAX_ARG_STRLEN caps one argv string at 131072 bytes regardless of ARG_MAX.\n'
    printf 'Something this prompt inlines has grown. Pass it by reference instead.\n'; } >> "$LOG"
  record "[STOP] techlead cannot split $STORY — the prompt is $PBYTES bytes, over the ${MAX_PROMPT_BYTES:-100000} byte argv bound (see $LOG)"
  notify failed "$STORY: the split prompt is $PBYTES bytes and cannot be spawned — a file it inlines has grown"
  exit 1
fi

out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
  "$PROMPT" --output-format json < /dev/null 2>>"$LOG")
rc=$?
printf '%s' "$out" | record_spend "$JOURNAL" techlead || true
if [ "$rc" -ne 0 ]; then
  { printf '\n--- techlead exited %s ---\n' "$rc"; printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    # The guard runs BEFORE the [STOP] is written.
    #
    # Recorded first, the journal said both "the round stopped" and "retrying at
    # 09:12" about the same run -- contradictory state on a board that reads
    # these markers to decide whether anything is wrong. A [STOP] means a
    # failure somebody may need to look at; an exhausted quota is not one.
    if _cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
      park_retry_now "$JOURNAL" "techlead-$STORY" "${_cls%% *}" "${_cls##* }"
    fi
  record "[STOP] techlead exited $rc — see $LOG"
    notify failed "$STORY: the tech lead exited $rc"; exit 1
fi
printf '%s\n' "$out" | head -c 4000 >> "$LOG"

# It may say a story cannot be split. That is a real answer, not a failure.
# A here-string, not a pipe. `printf | grep -q` under pipefail returns 141
# once the text is large enough to still be writing when grep -q exits on
# its first match, so the condition reads as NO MATCH on matching text --
# demonstrated at rc=141 on a 34 KB input. Here that would discard a
# [BLOCKED] the model really did write.
if grep -q '\[BLOCKED\]' <<< "$out"; then
  BL="$(printf '%s' "$out" | grep -oE '\[BLOCKED\][^"]*' | head -1)"
  record "$BL"
  notify waiting "$STORY: the tech lead cannot split this cleanly — needs you"
  echo "$STORY: [BLOCKED]"; exit 4
fi

# The arithmetic is the gate. Run it ourselves — a split that passed only in the
# agent's own transcript is a split nothing checked.
if ! python3 scripts/check-decomp.py "$STORY" "$CAP" >> "$LOG" 2>&1; then
  record "[STOP] the split does not account for the criteria — see $LOG"
  notify failed "$STORY: check-decomp refuses the split — see $LOG"
  python3 scripts/check-decomp.py "$STORY" "$CAP" 2>&1 | grep FAIL | head -5
  echo "$STORY: split refused"; exit 1
fi

N=$(find "tasks/$STORY" -name '*.md' -type f 2>/dev/null | wc -l)
record "[READY] techlead :: $STORY split into $N task(s), every criterion claimed once"
notify pr "$STORY: split into $N task(s) — ready for work"
echo "$STORY: split into $N task(s)"
