#!/usr/bin/env bash
# ============================================================================
#  product.sh — the agent that turns an ask into requirements.
#
#  Usage: product.sh <story-slug> [--answer <card-num>]
#
#    (no flag)          read inbox/<story>.md, write the story and its tasks
#    --answer <num>     a worker or QA asked something; answer it if you can
#
#  Exit codes:
#     0  wrote the story, and check-intake.sh accepts it
#     4  a question only the person who wants this can settle
#     1  it broke
#
#  WHY IT READS A FILE AND NOT A CHAT
#  The conversation happens in the UI and in Telegram, and both write what was
#  said to inbox/<story>.md. This script is the part that turns that into
#  files — so it restarts cleanly, leaves a record, and can be re-run against
#  the same input without re-asking anything. The same reason STATUS.md exists.
# ============================================================================
set -uo pipefail

STORY="${1:?usage: product.sh <story-slug> [--answer <card-num>]}"
MODE="${2:-}"
CARD="${3:-}"
ROOT="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=factory.conf
. ./factory.conf

# The model this role runs on, from factory.conf. Empty -> omit --model and let
# the account default stand, so a repo that never set it behaves as before.
MODEL_ARGS=(); [ -n "${LEAD_MODEL:-}" ] && MODEL_ARGS=(--model "$LEAD_MODEL")

mkdir -p spec inbox requirements answers review
LOG="spec/product-$STORY.log"
JOURNAL="review/product-$STORY.md"

notify() { ./lib/notify.sh "product-$STORY" "$1" "${2:-}" 2>/dev/null ||
           echo "warn: notify failed ($1)" >&2; }
record() { printf '%s\n' "$1" >> "$JOURNAL"; chmod 0666 "$JOURNAL" 2>/dev/null || true; }

SETTINGS="$(dirname "$LOG")/product-settings.json"
cat > "$SETTINGS" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Edit(requirements/**)", "Write(requirements/**)", "MultiEdit(requirements/**)",
      "Edit(tasks/**)", "Write(tasks/**)", "MultiEdit(tasks/**)",
      "Edit(answers/**)", "Write(answers/**)",
      "Edit(spec/**)", "Write(spec/**)",
      "Bash(./scripts/check-intake.sh:*)",
      "Bash(git log:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git grep:*)"
    ],
    "deny": [
      "Edit(src/**)", "Write(src/**)", "MultiEdit(src/**)",
      "Edit(tests/**)", "Write(tests/**)", "MultiEdit(tests/**)",
      "Edit(checks.sh)", "Write(checks.sh)",
      "Edit(scripts/**)", "Write(scripts/**)",
      "Bash(git commit:*)", "Bash(git push:*)"
    ]
  }
}
JSON

# --- answering a question from the floor ----------------------------------
if [ "$MODE" = "--answer" ]; then
  [ -n "$CARD" ] || { echo "FAIL: --answer needs a card number" >&2; exit 1; }
  NUM="${CARD#CARD-}"; NUM="$(printf '%04d' "$((10#$NUM))")"
  THREAD="review/$NUM.md"
  [ -f "$THREAD" ] || { echo "FAIL: no $THREAD" >&2; exit 1; }
  Q="$(grep -E '^\[(CLARIFY|SCOPE)' "$THREAD" | tail -1)"
  [ -n "$Q" ] || { echo "no open question on $NUM"; exit 0; }

  record "[ASSIGN] spec cycle=0 :: product is looking at the question"
  out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
    "$(cat .agents/roles/product.md)

A question was raised on card $NUM. Answer it if you can; escalate if you
cannot. Answering means writing answers/CARD-$NUM.md.

The question:
$Q

The whole thread: $THREAD
The story's requirements are in requirements/.

Decide which of these it is, and say which in your reply:
  ANSWERED   — you wrote answers/CARD-$NUM.md and the work can continue
  UNMERGED   — the code it needs exists but is not on that branch; a human
               must merge it. You cannot fix this and must not pretend to.
  ESCALATE   — only the person who wants this feature can settle it. End with
               one [ASK] line stating the choice in plain language." \
    --output-format json < /dev/null 2>>"$LOG")
  rc=$?
  if [ "$rc" -ne 0 ]; then
    # Log $out before dying. RAG-4 took a forensic read of the CLI's own
    # session files to establish why a round ended, because the result JSON was
    # captured into a variable and thrown away.
    { printf '\n--- product exited %s on card %s ---\n' "$rc" "$NUM"
      printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    record "[STOP] product exited $rc on card $NUM — see $LOG"
    notify failed "product could not answer $NUM"; exit 1
  fi

  if [ -f "answers/CARD-$NUM.md" ]; then
    record "[ANSWER] cycle=0 :: product answered; see answers/CARD-$NUM.md"
    notify pr "product answered card $NUM"
    echo "$NUM: answered by product"; exit 0
  fi
  record "[ASSIGN] human cycle=0 :: product could not answer this one"
  notify clarify "card $NUM needs you — product could not settle it"
  echo "$NUM: escalated to the human"; exit 4
fi

# --- answering the QA lead ------------------------------------------------
# The loop's missing link. qa-lead ends with "back to product" and, until this
# existed, nothing took it back: the story sat judged-and-not-ready while both
# dispatchers considered it attempted.
#
# ONE revision. Product fixes what the original ask already settles and
# escalates the rest. A second round would be two agents negotiating over a
# requirement, which is the loop this design refuses to build.
if [ "$MODE" = "--revise" ]; then
  FINDINGS="review/design-$STORY.md"
  [ -f "$FINDINGS" ] || { echo "FAIL: no $FINDINGS to revise against" >&2; exit 1; }
  record "[ASSIGN] spec cycle=1 :: product is answering the QA lead"

  out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
    "$(cat .agents/roles/product.md)

The QA lead judged requirements/$STORY.md and refused it. Its findings:

$(grep -E '^\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE|ASK)' "$FINDINGS")

What the person actually asked for, in their own words:

$(cat "inbox/$STORY.md" 2>/dev/null || echo '(no inbox file — this story was written by hand)')

Fix ONLY what the ask already settles. A criterion the ask implies and the
requirement forgot — say, the breakdown surviving a reopen when the totals
already have that criterion — is yours to add.

A finding that turns on something the person never said is NOT yours. Do not
pick the likely reading. Leave the requirement as it is and carry that finding
forward as an [ASK] line at the end of your reply, in plain language.

You may edit requirements/$STORY.md and the tasks. You may not edit
$FINDINGS — that is the QA lead's." \
    --output-format json < /dev/null 2>>"$LOG")
  rc=$?
  if [ "$rc" -ne 0 ]; then
    { printf '\n--- product exited %s revising ---\n' "$rc"
      printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    record "[STOP] product exited $rc revising — see $LOG"
    notify failed "$STORY: product could not revise"; exit 1
  fi

  if ! ./scripts/check-intake.sh "$STORY" >> "$LOG" 2>&1; then
    record "[INCOMPLETE:$STORY] the revision is not well-formed"
    notify failed "$STORY: product's revision fails check-intake"; exit 1
  fi

  ASKLINE="$(printf '%s' "$out" | grep -oE '\[ASK\][^"\\]*' | head -1)"
  if [ -n "$ASKLINE" ]; then
    record "$ASKLINE"
    record "[ASSIGN] human cycle=0 :: product revised what it could; the rest needs you"
    notify clarify "$STORY: $ASKLINE"
    echo "$STORY: revised, and some of it needs you"; exit 4
  fi
  record "[READY] $STORY revised"
  notify pr "$STORY: product answered the QA lead"
  echo "$STORY: revised"; exit 0
fi

# --- writing the story ----------------------------------------------------
INBOX="inbox/$STORY.md"
[ -f "$INBOX" ] || { echo "FAIL: no $INBOX — nothing has been asked for" >&2; exit 1; }

record "[ASSIGN] spec cycle=0 :: writing the story"
out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
  "$(cat .agents/roles/product.md)

Story slug: $STORY
What was asked for, in the person's own words:

$(cat "$INBOX")

Existing requirements, so you do not renumber or contradict them:
$(find requirements -maxdepth 1 -name '*.md' -printf '  - %f\n' 2>/dev/null)

Write requirements/$STORY.md and the tasks under tasks/$STORY/.
Then run ./scripts/check-intake.sh $STORY and fix what it refuses.

If the ask is incomplete, do NOT fill the gap. Write what you were told, and
end your reply with one [ASK] line naming the choice in plain language." \
  --output-format json < /dev/null 2>>"$LOG")
rc=$?
if [ "$rc" -ne 0 ]; then
  { printf '\n--- product exited %s ---\n' "$rc"
    printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
  record "[STOP] product exited $rc — see $LOG"
  notify failed "$STORY: product exited $rc"; exit 1
fi

if ! ./scripts/check-intake.sh "$STORY" >> "$LOG" 2>&1; then
  record "[INCOMPLETE:$STORY] product wrote a story check-intake.sh refuses"
  notify failed "$STORY: the story product wrote is not well-formed — see $LOG"
  echo "$STORY: check-intake.sh refuses what product wrote"; exit 1
fi

# An escalation reaching no further than the story text is an escalation
# nobody sees. product wrote "that is the escalation at the end of this file"
# and the journal said [READY] — so the board showed a story ready for work
# while product was waiting on a human nobody had told.
#
# The agent's own reply is the source: it was told to end with [ASK] when the
# ask is incomplete, so that is what is looked for.
ASKLINE="$(printf '%s' "$out" | grep -oE '\[ASK\][^"\\]*' | head -1)"
if [ -z "$ASKLINE" ]; then
  ASKLINE="$(grep -hoE '^\[ASK\].*' "requirements/$STORY.md" 2>/dev/null | head -1)"
fi
if [ -n "$ASKLINE" ]; then
  record "$ASKLINE"
  record "[ASSIGN] human cycle=0 :: product needs a decision before this is ready"
  notify clarify "$STORY: $ASKLINE"
  echo "$STORY: written, but product needs a decision"
  echo "$ASKLINE"
  exit 4
fi

record "[READY] $STORY written and well-formed"
notify pr "$STORY: product has written the story"
echo "$STORY: written"
