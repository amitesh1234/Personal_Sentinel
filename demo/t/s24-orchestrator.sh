#!/usr/bin/env bash
# S24 — run.sh: the work<->QA cycle, and the assignment queue behind it.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "S24 · run.sh + the assignment queue"

# --- the hand-off cannot be edited by either agent -----------------------
contains "S24.1  run.sh is product-owned, so no agent can skip the hand-off" \
         "run.sh" "$(cat "$ROOT/scripts/product-owned.txt")"
hits=$(grep -c '^run\.sh$' "$ROOT/scripts/delivery-owned.txt" 2>/dev/null || true)
eq  "S24.2  ...and is not delivery-owned" 0 "$hits"
hits=$(grep -c '^run\.sh$' "$ROOT/scripts/qa-owned.txt" 2>/dev/null || true)
eq  "S24.3  ...nor qa-owned" 0 "$hits"

# --- cycles are counted from the thread, not tracked in a variable -------
# The PROPERTY is "counted from the thread", not the spelling of the grep.
# Pinning the literal `grep -c '^\[DEFECT'` meant this failed the moment the
# count was widened to include the tech lead's send-backs — a real fix, caught
# by a test that was describing the implementation rather than the rule.
contains "S24.4  the cycle count is read from the review thread" \
         'cycle=$(grep -c' "$(cat "$ROOT/run.sh")"
contains "S24.4a ...counting QA's rejections" "DEFECT" "$(cat "$ROOT/run.sh")"
contains "S24.4b ...and the tech lead's, which cost just as much to repeat" \
         "WEAK-TEST" "$(cat "$ROOT/run.sh")"
contains "S24.5  ...and the reason is stated" "not tracked in a variable" "$(cat "$ROOT/run.sh")"

# --- every exit path is accounted for ------------------------------------
for verdict in "escalated after" "ready for your review" "returning to the worker" "oracle red"; do
  contains "S24.6  run.sh handles: $verdict" "$verdict" "$(cat "$ROOT/run.sh")"
done
contains "S24.7  it does not double-notify what ralph.sh already reported" \
         "Re-notifying here would double" "$(cat "$ROOT/run.sh")"

# --- the queue: journal first, then index --------------------------------
B="$ROOT/src/factory/board.py"
contains "S24.8  assignment is journaled to the review thread" "ASSIGN_PREFIX" "$(cat "$B")"
contains "S24.9  ...journal BEFORE the table" "Journal FIRST" "$(cat "$B")"
contains "S24.10 ...and the reason is stated" "no record behind it" "$(cat "$B")"

# --- an agent asks one question ------------------------------------------
cd "$TMP" || exit 1
mkdir -p repo/review repo/src && cp -r "$ROOT/src/factory" repo/src/
( cd repo || exit 1
  PYTHONPATH=src python3 - <<'PY'
from pathlib import Path
import sqlite3, sys
sys.path.insert(0, "src")
from factory.board import assign, claim
db = Path("board.db")
con = sqlite3.connect(db)
con.execute("CREATE TABLE tasks (id TEXT PRIMARY KEY, assignee TEXT, status TEXT, priority TEXT, story TEXT, title TEXT)")
con.execute("INSERT INTO tasks VALUES ('0007','delivery','working','P1','s','T')")
con.execute("INSERT INTO tasks VALUES ('0008','qa','review','P1','s','U')")
con.execute("INSERT INTO tasks VALUES ('0009','delivery','merged','P1','s','V')")
con.commit(); con.close()
assign(Path('.'), db, '0007', 'qa', 'verifying', cycle=1)
mine = [t['id'] for t in claim(db, 'qa')]
print("QA_SEES", ",".join(sorted(mine)))
print("JOURNAL", Path('review/0007.md').read_text().strip())
PY
) > out.txt 2>&1
contains "S24.11 claim() returns what is assigned to that agent" "QA_SEES 0007,0008" "$(cat out.txt)"
contains "S24.12 the assignment is journaled with agent, cycle and reason" \
         "[ASSIGN] qa cycle=1 :: verifying" "$(cat out.txt)"
out=$(grep QA_SEES out.txt)
eq  "S24.13 a merged task is never handed to anyone" 0 "$(grep -c '0009' <<<"$out")"

summary
