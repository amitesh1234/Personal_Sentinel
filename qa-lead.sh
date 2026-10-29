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
    cout=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
      "$(cat .agents/roles/qa-design.md)

You have already judged requirements/$STORY.md [READY]. Now write the acceptance
criteria, which is the only thing you write that others must obey.

$(cat "$REQFILE")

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
 to it. If the story does not cover something, that is product's to fix." \
      --output-format json < /dev/null 2>>"$LOG")
    crc=$?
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
  _ROUND_NOTE="This is round $_ROUND of $_MAXR — the LAST round. Anything you refuse now is
decided by product or handed to a person; there is no round $((_MAXR + 1)) in which to
raise something you held back. Raise everything you have, and lower any grade
you can now justify lowering."
else
  _ROUND_NOTE="This is round $_ROUND of $_MAXR. Raise EVERYTHING now — a finding saved for
round $((_ROUND + 1)) costs a whole round out of $_MAXR."
fi

out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
  "$(cat .agents/roles/qa-design.md)

Story: $STORY
Requirements: $REQFILE
Branch the work will run on: $(git rev-parse --abbrev-ref HEAD)

$_ROUND_NOTE
Tag findings with i$_ROUND unless you are carrying one forward, in which case keep
its original number and do not raise its P grade.

$(cat "$REQFILE")

Write your findings to $DRAFT. That file and nothing else — you may not edit
the requirements you are judging, and the deny list will stop you if you try.
End with one verdict line per problem, or a single [READY] line." \
  --output-format json < /dev/null 2>>"$LOG")
rc=$?

if [ "$rc" -eq 124 ]; then
  record "[STOP] qa-lead did not respond within ${MAX_SECONDS:-3600}s"
  notify failed "$STORY: qa-lead timed out"; exit 1
fi
if [ "$rc" -ne 0 ]; then
  { printf '\n--- qa-lead exited %s ---\n' "$rc"; printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
  record "[STOP] qa-lead exited $rc — see $LOG"
  notify failed "$STORY: qa-lead exited $rc"; exit 1
fi

if [ ! -s "$DRAFT" ]; then
  record "[STOP] qa-lead produced no findings"
  notify failed "$STORY: qa-lead wrote nothing"; exit 1
fi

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
    # Not a failure. A requirement that cannot be tested is the single most
    # expensive thing this factory can let through, and catching it here costs
    # one review instead of a worker, a QA pass and two human decisions.
    notify clarify "$STORY: the requirements are not yet answerable.
$verdict"
    echo "$STORY: $verdict"
    echo "$STORY: back to product"; exit 4 ;;
esac
