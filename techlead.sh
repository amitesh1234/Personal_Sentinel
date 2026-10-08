#!/usr/bin/env bash
# ============================================================================
#  techlead.sh — deal the QA lead's criteria out into tasks.
#
#  Usage: techlead.sh <story-slug>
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
#  Exit codes: 0 ready · 1 failure · 4 a human must decide
# ============================================================================
set -uo pipefail

STORY="${1:?usage: techlead.sh <story-slug> | techlead.sh --review <task-num>}"
MODE="${1}"; TASK="${2:-}"
ROOT="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=factory.conf
. ./factory.conf

# The model this role runs on, from factory.conf.
MODEL_ARGS=(); [ -n "${LEAD_MODEL:-}" ] && MODEL_ARGS=(--model "$LEAD_MODEL")

mkdir -p spec tasks review
LOG="spec/techlead-$STORY.log"
JOURNAL="review/techlead-$STORY.md"
CRITFILE="review/criteria-$STORY.md"

notify() { ./lib/notify.sh "techlead-$STORY" "$1" "${2:-}" 2>/dev/null ||
           echo "warn: notify failed ($1)" >&2; }
record() { printf '%s\n' "$1" >> "$JOURNAL"; chmod 0666 "$JOURNAL" 2>/dev/null || true; }

if [ "${1}" = "--review" ]; then echo "── tech lead review: ${2:-?} ──"
else echo "── tech lead: $STORY ──"; fi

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
  RLOG="spec/techlead-review-$NUM.log"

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

  RSET="spec/techlead-review-settings.json"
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
$(cat "$RJOURNAL")

End with exactly one verdict line, as the last line you write." \
    --output-format json < /dev/null 2>>"$RLOG")
  rrc=$?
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

out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
  "$(cat .agents/roles/techlead.md)

Story: $STORY
Requirements: requirements/$STORY.md

$(cat "requirements/$STORY.md")

The criteria the QA lead wrote. These are the contract — deal them out, add
nothing, drop nothing. Each is shown with the id you must claim it by:

$(python3 scripts/list-criteria.py "$STORY")

Numbers already used under tasks/, so you keep counting rather than colliding:
$(find tasks -name '[0-9][0-9][0-9][0-9]-*.md' -printf '  %f\n' 2>/dev/null | sort | tail -12)

No task may claim more than $CAP criteria.

Write the task files, then run:
  python3 scripts/check-decomp.py $STORY $CAP
and fix what it refuses. It is arithmetic — if it refuses, you dropped,
duplicated or invented something, and it will say which." \
  --output-format json < /dev/null 2>>"$LOG")
rc=$?
if [ "$rc" -ne 0 ]; then
  { printf '\n--- techlead exited %s ---\n' "$rc"; printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
  record "[STOP] techlead exited $rc — see $LOG"
  notify failed "$STORY: the tech lead exited $rc"; exit 1
fi
printf '%s\n' "$out" | head -c 4000 >> "$LOG"

# It may say a story cannot be split. That is a real answer, not a failure.
if printf '%s' "$out" | grep -q '\[BLOCKED\]'; then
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
