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

STORY="${1:?usage: techlead.sh <story-slug>}"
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

echo "── tech lead: $STORY ──"

[ -f "$CRITFILE" ] || {
  echo "FAIL: no $CRITFILE — the QA lead has not written the criteria yet" >&2; exit 1; }
grep -qE '^[[:space:]]*\[READY\]' "review/design-$STORY.md" 2>/dev/null || {
  echo "FAIL: $STORY has no [READY] verdict — the QA lead has not passed it" >&2; exit 1; }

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

N=$(ls -1 "tasks/$STORY"/*.md 2>/dev/null | wc -l)
record "[READY] techlead :: $STORY split into $N task(s), every criterion claimed once"
notify pr "$STORY: split into $N task(s) — ready for work"
echo "$STORY: split into $N task(s)"
