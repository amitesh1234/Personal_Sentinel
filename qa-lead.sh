#!/usr/bin/env bash
# ============================================================================
#  qa-lead.sh — the gate between a requirement and the work.
#
#  Usage: qa-lead.sh <story-slug>
#
#  Exit codes, matching the rest of the machine:
#     0  [READY]        — the story can be worked
#     4  a question     — a human or product must settle something
#     1  it broke
#
#  WHY A GATE AND NOT A CONVERSATION
#  Two agents negotiating is a second loop, with its own termination condition,
#  its own way of not terminating, and its own silent failures. We spent a long
#  time stabilising ONE agent-to-agent loop. This one asks a single question and
#  answers it: could a failing acceptance test be written from this, today?
#
#  It runs BEFORE check-intake.sh's mechanical siblings have anything to say
#  about meaning. The script checks shape; this checks whether the shape holds
#  something answerable.
# ============================================================================
set -uo pipefail

STORY="${1:?usage: qa-lead.sh <story-slug> [--criteria]}"
MODE="${2:-}"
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

# The model this role runs on, from factory.conf. Empty -> omit --model and let
# the account default stand, so a repo that never set it behaves as before.
MODEL_ARGS=(); [ -n "${LEAD_MODEL:-}" ] && MODEL_ARGS=(--model "$LEAD_MODEL")

REQFILE="requirements/$STORY.md"
[ -f "$REQFILE" ] || { echo "FAIL: no $REQFILE" >&2; exit 1; }

mkdir -p spec review
LOG="spec/qa-lead-$STORY.log"
DRAFT="spec/design-$STORY.md"
VERDICT="review/design-$STORY.md"
: > "$DRAFT"

notify() { ./lib/notify.sh "design-$STORY" "$1" "${2:-}" 2>/dev/null ||
           echo "warn: notify failed ($1)" >&2; }

record() {        # record <why> — one journal, same as every other role
  { printf '%s\n' "$1"; } >> "$VERDICT"
  chmod 0666 "$VERDICT" 2>/dev/null || true
}

# The requirements go by REFERENCE, with a head excerpt.
#
# THIS IS THE TOKEN BILL. Both prompts below inlined the whole requirements
# file, and on llm-cost-tracker that file is 115 KB -- about 29k tokens. It was
# re-sent on every judging round and again when the criteria were written, so a
# three-round story paid for the same document four times before a line of code
# existed. That is the single largest avoidable cost in the spec loop.
#
# It was also about to stop working: 115 KB of requirements plus the role prompt
# is within a few KB of MAX_ARG_STRLEN, the 128 KiB kernel cap on ONE argv
# string. The tech lead already hit that wall and exited 126.
#
# qa-lead is granted Read, Glob and Grep, so the file is available to it. It
# gets the head for immediate context and the path for the rest, and the prompt
# says plainly that what it can see is not the whole thing -- a model that does
# not know it was truncated is the one real hazard here.
REQ_HEAD_LINES="${REQ_HEAD_LINES:-120}"
req_excerpt() {
  { printf 'The first %s lines are below. THE FILE IS LONGER THAN THIS -- read\n' "$REQ_HEAD_LINES"
    printf '%s from disk before you judge or write a single criterion, or you\n' "$REQFILE"
    printf 'will be judging requirements you have not seen.\n\n'
    head -n "$REQ_HEAD_LINES" "$REQFILE"; }
}

# A prompt that cannot be handed to execve fails as exit 126 with "Argument
# list too long", and the only trace is a log line. Assert instead: one clear
# sentence in the journal beats discovering it from the wreckage.
assert_prompt_fits() {              # assert_prompt_fits <prompt> <label>
  local n; n=$(printf '%s' "$1" | wc -c)
  if [ "$n" -gt "${MAX_PROMPT_BYTES:-100000}" ]; then
    { printf '\n--- %s prompt is %s bytes, over the %s byte bound ---\n' \
        "$2" "$n" "${MAX_PROMPT_BYTES:-100000}"
      printf 'MAX_ARG_STRLEN caps one argv string at 131072 bytes whatever ARG_MAX is.\n'
      printf 'Something this prompt inlines has grown. Pass it by reference.\n'; } >> "$LOG"
    record "[STOP] qa-lead cannot $2 $STORY — the prompt is $n bytes, over the argv bound (see $LOG)"
    notify failed "$STORY: the qa-lead $2 prompt is $n bytes and cannot be spawned"
    exit 1
  fi
}

echo "── qa-lead: $STORY ──"

# The shape check first. There is no point asking a model whether a requirement
# is answerable when a script can already prove it is not even well-formed, and
# the script costs nothing.
if ! ./scripts/check-intake.sh "$STORY" > "$LOG" 2>&1; then
  echo "  the story is not well-formed; qa-lead has nothing to judge yet"
  sed 's/^/  /' "$LOG" >&2
  record "[INCOMPLETE:$STORY] check-intake.sh refuses this story — see $LOG"
  notify clarify "$STORY is not well-formed. $(grep -c FAIL "$LOG") problem(s)."
  exit 4
fi

SETTINGS="$(dirname "$LOG")/qa-lead-settings.json"
cat > "$SETTINGS" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Edit(spec/**)", "Write(spec/**)",
      "Bash(git log:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git grep:*)"
    ],
    "deny": [
      "Edit(requirements/**)", "Write(requirements/**)", "MultiEdit(requirements/**)",
      "Edit(tasks/**)", "Write(tasks/**)", "MultiEdit(tasks/**)",
      "Edit(src/**)", "Write(src/**)", "Edit(tests/**)", "Write(tests/**)"
    ]
  }
}
JSON
# Writing the criteria is its own step, reachable without re-judging.
#
# Re-judging a story in order to get at this branch is not free and not safe: a
# second judgement of an already-shipped story came back [AMBIGUOUS] where the
# first said [READY], which is a real finding but also means a verdict is not
# stable enough to re-run casually. The six stories written before the split
# need criteria files without having their verdicts reopened.
write_criteria() {
  # The requirements are testable. Now write the tests-in-prose, because the
  # role that judges whether something can be tested is the role that should
  # say what the test is. Product used to write the criteria its own
  # requirements were measured against, which is marking your own homework.
  #
  # These criteria become a CONTRACT: phase 3 partitions them across tasks and
  # the arithmetic has to balance, so they cannot be quietly reworded later.
  CRITDRAFT="spec/criteria-$STORY.md"
  CRITFILE="review/criteria-$STORY.md"
  if [ -f "$CRITFILE" ]; then
    echo "  criteria already written: $CRITFILE"
  else
    : > "$CRITDRAFT"
    CPROMPT="$(cat .agents/roles/qa-design.md)

You have already judged requirements/$STORY.md [READY]. Now write the acceptance
criteria, which is the only thing you write that others must obey.

$(req_excerpt)

Write to $CRITDRAFT, that file and nothing else, in exactly this shape:

# Acceptance criteria — $STORY

**REQ-###** <the requirement, quoted verbatim from the story>
- <one criterion, one line, phrased as the assertion you would write>
- <another>

RULES, and the first is the one that matters:

1. Every REQ-ID in the story gets at least one criterion. A requirement with
 none cannot be claimed by a task and would ship untested.
2. A criterion is a line you could turn into ONE assert today. If you cannot
 name the right-hand side of the comparison, it is not ready — and you already
 said this story was, so if you cannot write it now, say so with [AMBIGUOUS]
 instead of writing a criterion you know is untestable.
3. Never \"is fast\", \"is correct\", \"works\". Name the observable.
4. Cover the cases the happy path misses: empty input, a duplicate, the
 boundary, the second call, the failure. You counted these when you judged it.
5. Invent no requirement. You are saying how to test what is written, not adding
 to it. If the story does not cover something, that is product's to fix."
    assert_prompt_fits "$CPROMPT" criteria
    cout=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
      "$CPROMPT" --output-format json < /dev/null 2>>"$LOG")
    crc=$?
    printf '%s' "$cout" | record_spend "$VERDICT" qa-lead || true
    if [ "$crc" -ne 0 ] || [ ! -s "$CRITDRAFT" ]; then
      record "[STOP] qa-lead judged $STORY ready but wrote no criteria (exit $crc)"
      notify failed "$STORY: judged ready but the criteria are missing"; exit 1
    fi
    cp "$CRITDRAFT" "$CRITFILE"
    chmod 0666 "$CRITFILE" 2>/dev/null || true
    echo "  criteria written to $CRITFILE"
  fi

  # Mechanical check, no model: every REQ has at least one criterion, each
  # names an observable, and none names code that is not on the branch.
  if ! ./scripts/check-criteria.sh "$STORY" >> "$LOG" 2>&1; then
    record "[INCOMPLETE:$STORY] the criteria qa-lead wrote do not pass check-criteria.sh"
    notify failed "$STORY: criteria written but check-criteria.sh refuses them — see $LOG"
    echo "$STORY: criteria refused"; exit 1
  fi
  return 0
}

# --- criteria only: the verdict already stands -----------------------------
# For a story judged [READY] earlier. It writes the criteria and touches the
# verdict not at all, which is the only safe way to migrate a story that has
# already shipped — see the note on write_criteria().
if [ "$MODE" = "--criteria" ]; then
  if ! grep -qE '^[[:space:]]*\[READY\]' "$VERDICT" 2>/dev/null; then
    echo "FAIL: $STORY has no [READY] verdict in $VERDICT — judge it first" >&2
    exit 1
  fi
  write_criteria || exit $?
  echo "$STORY: criteria written, verdict untouched"
  exit 0
fi


# The round number, from the journal rather than from the model's memory of it.
# qa-design.md asks for `i<N>` on every finding and the model was supplying it
# from its own count of the conversation, which nothing checked and nothing
# agreed with: findings read i1 and i2 while the enforced counter sat at zero
# because the only thing writing it was the unrelated interrogate path. Hand it
# the number the cap is actually measured against, so `i3` and "last round"
# mean the same thing to both agents.
#
# The markers are in PRODUCT's journal, not this role's. qa-lead's `record`
# appends to review/design-<story>.md; the `spec cycle=` stamps are written by
# product.sh into review/product-<story>.md. Reading $JOURNAL here would have
# read an unset variable, awk would have failed on the empty filename, 2>/dev/null
# would have swallowed it and every round would have called itself round one —
# the same defect, one commit later.
_PJ="review/product-$STORY.md"
_CYCLE=$(awk '/^\[ANSWER/{n=0} /^\[ASSIGN\] spec cycle=/{n++} END{print n+0}' \
         "$_PJ" 2>/dev/null); _CYCLE="${_CYCLE:-0}"
_MAXR="${MAX_SPEC_ROUNDS:-3}"
_ROUND=$(( _CYCLE + 1 )); [ "$_ROUND" -gt "$_MAXR" ] && _ROUND="$_MAXR"
if [ "$_ROUND" -ge "$_MAXR" ]; then
  _ROUND_NOTE="This is round $_ROUND of $_MAXR — the LAST round. There is no round
$((_MAXR + 1)) in which to raise something you held back, so raise everything you have
now and lower any grade you can justify lowering.

On this round only a P1 can refuse the story. If you end with findings but none
of them P1, the story PASSES and your findings are recorded as notes the build
will read — that is not an override of your judgement, it is your own grading
applied: you will have said that nothing here needs a person to decide it.

So be exact about P1. A finding is P1 only if two readings produce different
observable behaviour or a different number, and a person has to pick. If
something genuinely is that, grade it P1 now and it will hold the story."
else
  _ROUND_NOTE="This is round $_ROUND of $_MAXR. Raise EVERYTHING now — a finding saved for
round $((_ROUND + 1)) costs a whole round out of $_MAXR."
fi

JPROMPT="$(cat .agents/roles/qa-design.md)

Story: $STORY
Requirements: $REQFILE
Branch the work will run on: $(git rev-parse --abbrev-ref HEAD)

$_ROUND_NOTE
Tag findings with i$_ROUND unless you are carrying one forward, in which case keep
its original number and do not raise its P grade.

$(req_excerpt)

Write your findings to $DRAFT. That file and nothing else — you may not edit
the requirements you are judging, and the deny list will stop you if you try.
End with one verdict line per problem, or a single [READY] line."
assert_prompt_fits "$JPROMPT" judge
out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
  "$JPROMPT" --output-format json < /dev/null 2>>"$LOG")
rc=$?
printf '%s' "$out" | record_spend "$VERDICT" qa-lead || true

if [ "$rc" -eq 124 ]; then
  record "[STOP] qa-lead did not respond within ${MAX_SECONDS:-3600}s"
  notify failed "$STORY: qa-lead timed out"; exit 1
fi
if [ "$rc" -ne 0 ]; then
  { printf '\n--- qa-lead exited %s ---\n' "$rc"; printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    # The guard runs BEFORE the [STOP] is written.
    #
    # Recorded first, the journal said both "the round stopped" and "retrying at
    # 09:12" about the same run -- contradictory state on a board that reads
    # these markers to decide whether anything is wrong. A [STOP] means a
    # failure somebody may need to look at; an exhausted quota is not one.
    if _cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
      park_retry_now "$VERDICT" "design-$STORY" "${_cls%% *}" "${_cls##* }"
    fi
  record "[STOP] qa-lead exited $rc — see $LOG"
    notify failed "$STORY: qa-lead exited $rc"; exit 1
fi

if [ ! -s "$DRAFT" ]; then
  record "[STOP] qa-lead produced no findings"
  notify failed "$STORY: qa-lead wrote nothing"; exit 1
fi

# Stamp the round number instead of trusting the model to carry it.
#
# qa-design.md asks for i<N> and the model supplies it from its own sense of
# the conversation, which disagrees with the journal: the telemetry story was on
# round 3 by the count the cap is measured against, and its findings came back
# labelled i1. Nothing was broken -- every enforcement reads $_ROUND, not the
# tag -- but the tag is what a person reads to see whether a conversation is
# converging, and a tag that says i1 on round 3 says the opposite of the truth.
#
# So i<N> means "the round this verdict was issued in", stamped here. A gap that
# survives three rounds appears three times, as i1, i2 and i3, which is the
# thing worth seeing. Only the round segment is touched; the kind, the grade and
# the REQ-ID are the model's and stay untouched.
sed -i -E "s/^([[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):P[0-9]+):i[0-9]+:(REQ-[0-9]+\])/\1:i$_ROUND:\3/" \
  "$DRAFT" 2>/dev/null || true

{ printf '\n'; cat "$DRAFT"; } >> "$VERDICT"
chmod 0666 "$VERDICT" 2>/dev/null || true
echo "  folded qa-lead's findings into $VERDICT"

# Leading whitespace tolerated. qa-lead wrote a perfectly good set of findings
# indented inside a markdown block, and a grep anchored at column 0 found none
# of them — so a story that had been judged in detail was recorded as "[STOP]
# ended with no verdict line", and the task dispatcher then offered Start on it.
# The agent's formatting is not the contract; the marker is.

verdict="$(grep -E '^[[:space:]]*\[(READY|AMBIGUOUS|INCOMPLETE|UNREACHABLE)' "$VERDICT" \
           | sed 's/^[[:space:]]*//' | tail -1)"
case "$verdict" in
  \[READY\]*)
    write_criteria || exit $?
    record "[READY] qa-lead :: requirements answerable and criteria written"
    notify pr "$STORY: the requirements are answerable and the criteria are written"
    echo "$STORY: [READY] + criteria"; exit 0 ;;
  "")
    record "[STOP] qa-lead ended with no verdict line"
    notify failed "$STORY: qa-lead gave no verdict"; exit 1 ;;
  *)
    # Only a P1 blocks a story, and on the last round that is enforced.
    #
    # The round cap stopped the loop spinning and the P1 gate stopped product
    # escalating what nobody could answer, and the story STILL ended on a
    # person's desk: at the cap, product escalates whatever is left regardless
    # of grade. The receiver story reached round two with eighteen findings and
    # not one P1 -- eighteen things product could decide -- and was on course to
    # reach the owner carrying none of them answerable.
    #
    # So the grades are read for what they mean. P1 is "only a person may
    # choose". P2 is "the ask already implies it and nobody wrote it down". P3
    # is "both readings are indistinguishable from outside the product".
    # A P2 or P3 is an improvement worth recording; it is not a reason a story
    # may never be built. On the final round, refusing with no P1 open is
    # refusing over notes.
    #
    # This does not weaken invariant 2. qa-lead is still the role that accepts
    # -- product does not accept its own story here, and nothing product wrote
    # decides this. What the machine enforces is the meaning of qa-lead's OWN
    # grades: having judged that nothing here needs a person, it does not also
    # get to hold the story until a person arrives. The findings are kept in the
    # verdict, so the next round of work can see every one of them.
    _p1=$(grep -cE '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):P1:' "$DRAFT" 2>/dev/null)
    _p1="${_p1:-0}"
    _n=$(grep -cE '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):' "$DRAFT" 2>/dev/null)
    if [ "$_ROUND" -ge "$_MAXR" ] && [ "$_p1" -eq 0 ]; then
      record "[NOTE] round $_ROUND of $_MAXR reached with ${_n:-0} finding(s) open and none graded P1 — passing the story; every finding stays in this verdict for the build to read"
      write_criteria || exit $?
      record "[READY] qa-lead :: no P1 open at the round cap, criteria written over ${_n:-0} recorded note(s)"
      # Withdraw any question still standing on the owner's desk.
      #
      # The analytics story escalated a question, then passed at the cap without
      # it — so the owner was left holding a question that nothing would consume.
      # Answering it would have changed nothing, which is worse than never being
      # asked: it spends the one resource this whole design exists to protect.
      #
      # A bare [ANSWER] with no q=<id> is how the board closes every question
      # above it (api.py's last_bare rule), and it is the only mechanism that
      # exists. The text says withdrawn rather than answered because nobody
      # answered it, and the [ASK] lines stay in the journal as the record of
      # what was asked. The owner can still overturn any assumption on the
      # board; they are simply no longer blocking.
      _pj="review/product-$STORY.md"
      if [ -f "$_pj" ] && [ "$(grep -c '^\[ASK\]' "$_pj")" -gt 0 ]; then
        _lastmark="$(grep -oE '^\[(ASK|ANSWER)' "$_pj" | tail -1)"
        if [ "$_lastmark" = "[ASK" ]; then
          printf '%s\n' "[ANSWER] withdrawn :: the QA lead passed this story at the round cap, so the question(s) above are no longer blocking anything — they were not answered, and nothing is waiting on them" >> "$_pj"
          chmod 0666 "$_pj" 2>/dev/null || true
          echo "  withdrew the open question(s) — the story passed without them"
        fi
      fi
      notify pr "$STORY: passed at the round cap — ${_n:-0} note(s) recorded, nothing needed a person"
      echo "$STORY: [READY] at the round cap + criteria"; exit 0
    fi

    # Not a failure. A requirement that cannot be tested is the single most
    # expensive thing this factory can let through, and catching it here costs
    # one review instead of a worker, a QA pass and two human decisions.
    notify clarify "$STORY: the requirements are not yet answerable.
$verdict"
    echo "$STORY: $verdict"
    echo "$STORY: back to product"; exit 4 ;;
esac
