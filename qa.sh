#!/usr/bin/env bash
# ============================================================================
#  qa.sh — independent verification of one card
#
#  The mirror of ralph.sh, with one asymmetry that is the entire point:
#  QA WRITES NOTHING BUT ITS REVIEW. It cannot fix what it finds. An agent able
#  to patch its own findings patches instead of reporting, and the human loses
#  the signal that told them the spec was wrong.
#
#  Runs as the `qa` user: read-only everywhere except review/, which delivery
#  cannot write. So a worker cannot forge its own review.
#
#  Review cycles are COUNTED from [DEFECT] entries in the review file —
#  derived, never stored. Nothing to update, nothing that can drift from what
#  actually happened.
#
#  Human-owned. Neither worker nor QA can edit this file.
# ============================================================================
set -uo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
# shellcheck source=factory.conf
. ./factory.conf

# The model this role runs on, from factory.conf. Empty -> omit --model and let
# the account default stand, so a repo that never set it behaves as before.
# How much of the review journal goes into the prompt.
#
# This used to be the whole file. Linux caps a SINGLE argv string at
# MAX_ARG_STRLEN -- 128 KiB -- however large ARG_MAX is, and slugify's
# review/0015.md reached 1,089,182 bytes during a restart loop. Every QA
# invocation on that task died with "Argument list too long" before the model
# was ever reached, and the broken quoting then spilled prompt prose into the
# shell as commands. QA had never once run on that task.
#
# A bound, not a fix for the growth: the journal is still appended to, and the
# full file is named in the prompt so a reviewer can read the rest.
REVIEW_TAIL_LINES="${REVIEW_TAIL_LINES:-200}"
MODEL_ARGS=(); [ -n "${WORKER_MODEL:-}" ] && MODEL_ARGS=(--model "$WORKER_MODEL")

ID="${1:?usage: qa.sh <card-id>}"
NUM="${ID#CARD-}"
# The journal belongs to the PROJECT, not to the branch.
#
# A worktree is a separate checkout, so `review/$NUM.md` there is a different
# file from the project's. Writing QA's review into the worktree while the
# merge note went to the project left two divergent journals for one task, and
# the board — which reads the project — showed a thread with QA's entire
# review missing.
#
# It is a conversation about the work, not part of the deliverable: the
# durable record that travels with the branch is logs/tasks/. So it lives in
# one place, found via the shared git dir, which is the main repo whichever
# checkout we are standing in.
COMMON="$(git rev-parse --git-common-dir 2>/dev/null || echo .git)"
PROJECT_ROOT="$(cd "$(dirname "$COMMON")" && pwd)"
REVIEW="$PROJECT_ROOT/review/$NUM.md"

mkdir -p "$PROJECT_ROOT/review"
LOG=".ralph/qa-$NUM.log"
mkdir -p review .ralph

# Where QA is told to WRITE. Inside the worktree, deliberately.
#
# $REVIEW resolves outside the working directory — review/ is a symlink into
# the project — and Claude Code refuses a write outside its working directory
# whatever the allowlist says. QA verified a card, wrote both acceptance test
# files, reached [READY], and then could not record it: Write, Edit and two
# Bash routes were all denied. The harness read the journal, found no verdict,
# and reported "QA stopped without a verdict" — a clean pass turned into rc 1,
# with the conclusion sitting in a transcript nobody reads.
#
# So the agent writes where it is allowed and the shell moves it where it
# belongs. The shell is delivery and has no permission layer over it.
DRAFT="$(dirname "$LOG")/review-$NUM.md"
: > "$DRAFT"

notify() { ./lib/notify.sh "$ID" "$1" "${2:-}" || echo "warn: notify failed ($1)" >&2; }

BRIEF="$(find tasks -name "$NUM-*.md" -print -quit 2>/dev/null)"
[ -n "$BRIEF" ] || fail "no task brief for $ID under tasks/"
REQS="$(tr -d '\r' < .card-reqs | tr '\n' ' ')"

# Cycle count is the number of defect rounds already recorded. Deriving it
# means there is no counter to increment, no file to write, and no way for it
# to disagree with the review thread a human can read.
# Count QA's own passes, not defects.
#
# Counting [DEFECT] lines meant a task QA had reviewed three times with no
# defect found still reported "cycle 1" every time — RAG-4 has two commits both
# titled "cycle 1". The cap is about how many times the two agents have been
# round, which is how many times QA has looked, whatever it concluded.
defects=$(grep -c '^\[DEFECT' "$REVIEW" 2>/dev/null || true); defects=${defects:-0}
cycles=$(grep -c '^\[QA\]' "$REVIEW" 2>/dev/null || true); cycles=${cycles:-0}
[ "$defects" -gt "$cycles" ] && cycles="$defects"

if [ "$cycles" -ge "$MAX_REVIEW_CYCLES" ]; then
  notify stalled "$ID has been through $cycles review cycles — assigning to you.
$(grep '^\[DEFECT' "$REVIEW" | tail -3)"
  echo "$ID: $cycles review cycles, escalating to the human" >&2
  exit 1
fi

# The oracle first, as a baseline. If it is red there is nothing to verify —
# the worker is not finished, and QA reviewing unfinished work wastes a round
# and teaches the worker that review is a place to get free debugging.
#
# The WORKER's gates, not the full set. Gate 6 and H8 demand acceptance tests
# that QA has not written yet, because writing them is the first thing QA does.
# Checking them here asks the worker to have done QA's job before QA starts,
# and the loop deadlocks: QA will not review until the oracle is green, and
# the oracle cannot go green until QA reviews. The first real run hit exactly
# this, one round after the worker predicted it.
#
# The full oracle still runs, in run.sh, after the verdict — which is the
# point at which every gate can actually be satisfied.
# ...with one exception, and the CALLER states it rather than this
# function guessing. run.sh routes a [CLARIFY] naming a tests/acceptance/
# file to QA, because that directory is qa-owned and the worker may not
# touch it. When the red gate IS that file, this baseline turns away the
# only party allowed to fix it -- the same deadlock described above,
# entered from the other side. 0015 hit it exactly: route fired, QA
# summoned, QA refused, rc=1, worker sent back to ask a 26th time.
#
# Nothing is weakened. This baseline only decides whether work is worth
# reviewing. The FULL oracle still runs in run.sh after the verdict and
# is still the only thing that decides whether anything merges.
if ! FACTORY_PHASE=worker ./checks.sh >>"$LOG" 2>&1; then
  if [ "${QA_DISPUTED_TEST:-0}" = "1" ]; then
    printf '[ASSIGN] qa-exec cycle=%s :: the red gate is in a qa-owned file - reviewing anyway\n' \
      "$cycles" >> "$REVIEW"
    echo "$ID: gates are red inside a qa-owned file - QA owns it, proceeding"
  else
    echo "$ID: the worker's own gates are red — not ready for review" >&2
    exit 2
  fi
fi

echo "── review cycle $((cycles + 1))/$MAX_REVIEW_CYCLES for $ID ──"

# QA records its own arrival. run.sh journals the hand-off when it drives the
# loop, but the chain a person reads should be right however the phase was
# started — and one missing [ASSIGN] files QA's findings under the worker,
# which names the wrong desk for every defect it raises.
printf '[ASSIGN] qa-exec cycle=%s :: reviewing the branch\n' "$cycles" >> "$REVIEW"
# Three users write this journal -- this loop and QA as delivery, the web
# server as product -- and whoever creates it first otherwise locks the rest
# out. QA died on Permission denied here with its review already written.
chmod 0666 "$REVIEW" 2>/dev/null || true

# QA's own permissions. The worker's settings allow Write(src/**),
# tests/unit/, knowledge/, logs/tasks/ and STATUS.md — and nothing else, which
# is correct for the worker and fatal for QA: its two outputs are review/ and
# tests/acceptance/, both absent from that list. The first real review spent
# 101k tokens analysing the branch and had nowhere to put a single line of it.
#
# Written beside the log rather than into the role's home, so it is obvious
# which run it belongs to and it cannot outlive the task.
#
# The review path must be allowed ABSOLUTELY as well as relatively. The journal
# lives in the project, not the worktree, so the prompt hands QA
# /home/.../projects/<slug>/review/<n>.md — and "Write(review/**)" is relative
# to the worktree, which that path is not under. QA would have been denied its
# one output at the moment it had the verdict in hand. The heredoc is unquoted
# for this line only, so $PROJECT_ROOT expands.
QA_SETTINGS="$(dirname "$LOG")/qa-settings.json"
cat > "$QA_SETTINGS" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Edit(review/**)", "Write(review/**)", "MultiEdit(review/**)",
      "Edit(.ralph/**)", "Write(.ralph/**)", "MultiEdit(.ralph/**)",
      "Edit($PROJECT_ROOT/review/**)", "Write($PROJECT_ROOT/review/**)",
      "MultiEdit($PROJECT_ROOT/review/**)",
      "Edit(tests/acceptance/**)", "Write(tests/acceptance/**)",
      "MultiEdit(tests/acceptance/**)",
      "Bash(./checks.sh)", "Bash(pytest:*)", "Bash(python3:*)", "Bash(python:*)",
      "Bash(git status:*)", "Bash(git diff:*)", "Bash(git log:*)", "Bash(git show:*)"
    ],
    "deny": [
      "Edit(src/**)", "Write(src/**)", "MultiEdit(src/**)",
      "Edit(tests/unit/**)", "Write(tests/unit/**)", "MultiEdit(tests/unit/**)"
    ]
  }
}
JSON

out=$(timeout "$MAX_SECONDS" claude -p "${MODEL_ARGS[@]}" --settings "$QA_SETTINGS" "$(cat .agents/roles/qa.md)

Card: $ID
Requirements claimed: $REQS
Brief: $BRIEF
Diff to review: git diff main...HEAD

YOU WRITE THE ACCEPTANCE TESTS. For every requirement in \"$REQS\" there must be
a file tests/acceptance/<story>/test_req_<nnn>.py with ONE test function per
acceptance criterion listed in the task file, the requirement quoted verbatim
in the module docstring. Write any that are missing. The worker cannot write
them and gate 6 fails the task without them.

Then attack the branch. A defect you cannot express as a failing test is a
comment, not a defect — put the test in tests/acceptance/ if it is a
requirement the code does not meet, and say so in your review.

DECISIONS THE HUMAN HAS ALREADY MADE ON THIS TASK:
$( [ -s "$PROJECT_ROOT/answers/CARD-$NUM.md" ] && cat "$PROJECT_ROOT/answers/CARD-$NUM.md" \
   || echo "(none)" )

These outrank your own reading of the requirement and they outrank YOUR OWN
EARLIER TESTS. An acceptance test you wrote before a decision was made can now
assert the opposite of it; that test is wrong and it is yours to fix. If one is
listed in scripts/quarantine.txt, it was quarantined precisely because it
contradicts a decision above — rewrite it to assert the decision, and say in
your review that the quarantine line can be removed.

The thread so far, which you cannot read from disk — it lives outside this
worktree:
$( [ -s "$REVIEW" ] && { printf '(the most recent %s lines of %s; the whole journal is on disk at that path)\n' "${REVIEW_TAIL_LINES:-200}" "$REVIEW"; tail -n "${REVIEW_TAIL_LINES:-200}" "$REVIEW"; } || echo "(this is the first review)" )

Write your review to $DRAFT. That file, not the journal: the journal is outside
this worktree and a write there will be refused. The loop appends your draft to
the journal when you finish. End with exactly one [DEFECT:...], [SCOPE:...] or
[READY] line. Do not read STATUS.md.

BEFORE you raise a [SCOPE], read the requirement again and quote the sentence
that fails to decide it. A [SCOPE] costs a person their attention, and it is
the one escalation no other agent may answer for them — the constitution ends
requirement questions at a human, at every tier — so raising one the
requirement already settles spends the single most expensive thing here on a
question that had an answer.

The test is not \"is this ambiguous to me\". It is \"does the requirement decide
it\". If the requirement says the thing and you merely had to read further, that
is not a [SCOPE]; implement what it says. If the requirement names a choice and
then does not make it, quote the words that stop short, and raise it.

One of these has already gone the wrong way: a card asked whether an accented
letter should transliterate or be dropped, when its own REQ said \"delete that
character without emitting a separator, so that the characters on either side
of it join\" — and the person who wrote it had struck transliteration by name,
in the same file. The answer was two lines above the question.

A [SCOPE] or a [DEFECT] that needs a human goes on a screen the person reading
it did not write the code for. So end that line with one more line:

  [ASK] <the choice, in one sentence, no file paths, no line numbers, no
        identifiers a non-engineer would have to look up>

State the options as things a person can choose between, not as the technical
condition that produced them. \"Should storing a document split it
automatically, or only when the caller asks for it?\" is an [ASK]. \"REQ-002
says the configured size but the story defines no configuration surface\" is
the finding above it, not the question. Everything technical stays in the
review, which is one click away and still read.

Write no [ASK] after [READY] — nobody is being asked anything." \
      --output-format json 2>>"$LOG")
rc=$?

[ "$rc" -eq 124 ] && { notify timeout "QA did not respond within ${MAX_SECONDS}s"; exit 1; }
[ "$rc" -ne 0 ]   && { notify failed "QA run failed — see $LOG"; exit 1; }

used=$(jq -e '[ (.usage.iterations // [ .usage ])[]
                | (.input_tokens // 0) + (.cache_read_input_tokens // 0)
                + (.cache_creation_input_tokens // 0) + (.output_tokens // 0) ]
              | max' <<<"$out" 2>/dev/null) || used=0
echo "  review $((cycles + 1)): peak context ${used} tokens"

[ -s "$REVIEW" ] || { notify failed "QA produced no review for $ID"; exit 1; }

# QA commits its own work, as itself. Two reasons, and the second is the one
# that bit: the acceptance tests were written to the working tree and never
# committed, so the oracle passed by reading files the branch did not carry —
# a merge would have dropped all thirteen of them silently. And the authorship
# is what lets gate 8 tell a test QA wrote from one the worker wrote, which is
# the whole point of the worker not being allowed to write them.
# The acceptance tests ARE part of the branch and must be committed, as QA —
# gate 8 tells QA's work from the worker's by that authorship. The review is
# not: it lives in the project, outside any branch.
if ! git diff --quiet -- tests/acceptance 2>/dev/null ||
   [ -n "$(git ls-files --others --exclude-standard -- tests/acceptance)" ]; then
  # Stage what an acceptance test IS, and nothing else.
  #
  # A blanket `git add -- tests/acceptance` swept a scratch file onto the
  # branch. QA had created it to run a probe, disclosed it in its review, and
  # said plainly that it should be deleted — and could not: `rm` is denied to
  # this session, and Write cannot unlink. So the agent knew the right action,
  # the permission layer refused it, and the shell had no compensating step.
  # That is the same shape as QA being unable to write its verdict.
  #
  # Anything else QA leaves behind simply stays untracked, which never reaches
  # the branch. It is reported rather than deleted: a file this loop did not
  # expect is worth a human seeing, not silently removing.
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$(basename "$f")" in
      test_*.py|conftest.py) git add -- "$f" ;;
      *) echo "  left uncommitted, not an acceptance test: $f" >&2 ;;
    esac
  done <<EOF
$(git ls-files --modified --others --exclude-standard -- tests/acceptance)
EOF
  git -c user.name=qa -c user.email=qa@factory \
      commit -q -m "$ID: acceptance tests (cycle $((cycles + 1)))" -- tests/acceptance || true
  echo "  committed QA's acceptance tests"
fi
# The draft into the journal, before anything reads a verdict from it.
if [ -s "$DRAFT" ]; then
  # A leading AND trailing newline. QA's draft ends without one, so the next
  # append landed mid-line and split a box-drawing character across two
  # writes — which made the journal invalid UTF-8 and blanked the whole board,
  # because board.py read it with no error handling.
  { printf '\n'; cat "$DRAFT"; printf '\n'; } >> "$REVIEW"
  chmod 0666 "$REVIEW" 2>/dev/null || true
  echo "  folded QA's review into $REVIEW"
else
  echo "  warn: QA wrote no review draft at $DRAFT" >&2
fi

verdict="$(grep -E '^\[(DEFECT|SCOPE|READY)' "$REVIEW" | tail -1)"

case "$verdict" in
  \[READY\]*)
    notify pr "$ID verified by QA — assigned to you for review and merge.
$verdict"
    echo "$ID: [READY] — assigned to the human"; exit 0 ;;
  \[SCOPE*)
    # A requirement question. Terminates at the human, never at the worker.
    notify clarify "$ID: QA found a requirement problem, not a code problem.
$verdict"
    # 4, not 1. One is what this script returns when QA produced no verdict at
    # all, and run.sh has no branch for it — so a requirement question QA raised
    # correctly came out as "QA stopped without a verdict", reporting the
    # system working as the system broken.
    echo "$ID: [SCOPE] — assigned to the human"; exit 4 ;;
  \[DEFECT*)
    echo "$ID: defect found, back to the worker"
    echo "$verdict"
    exit 3 ;;                       # 3 = the worker should run again
  *)
    notify failed "$ID: QA ended without a verdict line — see $REVIEW"
    exit 1 ;;
esac
