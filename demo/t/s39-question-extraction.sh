#!/usr/bin/env bash
# S39 — every question reaches the owner, separately and readably.
#
# WHY THIS EXISTS
# The owner's longest-standing complaint about this factory was, verbatim: "It
# raised a question to me which is a single line I don't understand it." That
# has now been caused three separate ways by the SAME function:
#
#   1. a character class that stopped at the first quotation mark, so a question
#      quoting anything was cut there;
#   2. taking only the first LINE of a paragraph, so a question was cut at its
#      word wrap;
#   3. and this one -- seven distinct questions folded into a single journal
#      entry with JSON envelope text trailing off the end
#      (`","ttft_ms":1867,...}`), observed live on the telemetry story.
#
# The third had four causes at once: `[ASK]` was only recognised at the start of
# a line while the model writes `**[ASK]` in bold, so later questions were
# neither new questions nor stop-tags; the loop broke after the first match; the
# grep fallback ran to end of line, which on a one-line JSON reply is the whole
# envelope; and a reply that would not parse fell through to treating raw JSON
# as prose.
#
# One entry per line is what makes questions separately answerable, so that is
# what this asserts -- on the real shapes, not on the function's source.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/demo/t/_assert.sh"

echo "S39 · question extraction"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# Only the function, so this tests what ships without running the whole role.
sed -n '/^ask_line()/,/^}/p' "$ROOT/product.sh" > "$TMP/fn.sh"
if ! grep -q '^ask_line()' "$TMP/fn.sh"; then
  bad "S39.0 ask_line extractable" "not found in product.sh"; summary; exit 1
fi
# shellcheck disable=SC1090
. "$TMP/fn.sh"
ok "S39.0 ask_line extracted"

# The shape the model really produces: bold markers, blank-line separated,
# inside a result field, with envelope keys after it.
python3 - > "$TMP/multi.json" <<'PY'
import json
r = ("I revised what the ask settles.\n\n"
     "**[ASK] Should the password be saved in the settings file?** Saved: on disk. "
     "Not saved: typed every start. *I would save it.*\n\n"
     "**[ASK] Personal settings or the project folder's?** Personal keeps it out of "
     "any repository. *I would write personal.*\n\n"
     "**[ASK] What name should this machine report?** Short, full, or typed. "
     "*I would default to short.*\n")
print(json.dumps({"type":"result","result":r,"ttft_ms":1867,"uuid":"abc","duration_ms":573438}))
PY

got=$(ask_line < "$TMP/multi.json")
eq "S39.1a every question is extracted"        3 "$(printf '%s' "$got" | grep -c '^\[ASK\]')"
# grep -c '', not wc -l: wc counts NEWLINES, so a three-line string with no
# trailing newline reports 2. The extraction was right and the check was wrong.
eq "S39.1b one question per LINE"              3 "$(printf '%s\n' "$got" | grep -c '')"
lacks "S39.1c no JSON envelope leaks through"  'ttft_ms' "$got"
lacks "S39.1d nor the uuid"                    'uuid'    "$got"
lacks "S39.1e nor the duration"                'duration_ms' "$got"
# These are read in a journal and in Telegram, neither of which renders
# markdown, so emphasis markers are literal noise mid-sentence.
lacks "S39.1f markdown emphasis is stripped"   '**' "$got"
contains "S39.1g the question text survives intact" 'saved in the settings file?' "$got"

# --- S39.2  a question containing quotation marks ------------------------
# Cause 1, which cut "The check needs to ask the receiver" at its first quote.
python3 - > "$TMP/quoted.json" <<'PY'
import json
print(json.dumps({"result":'[ASK] Should the header be "Authorization" or "X-Token"? The collector reads one.\n'}))
PY
q=$(ask_line < "$TMP/quoted.json")
contains "S39.2a a quoted question is not cut at the quote" 'X-Token' "$q"
eq       "S39.2b and is still one entry" 1 "$(printf '%s' "$q" | grep -c '^\[ASK\]')"

# --- S39.3  a question that wraps across lines ---------------------------
# Cause 2: taking the first line only cut one at "It decides the".
python3 - > "$TMP/wrapped.json" <<'PY'
import json
print(json.dumps({"result":"[ASK] Should a repeated report replace the running\ntotal, or add to it? It decides the\nnumber on the screen.\n"}))
PY
w=$(ask_line < "$TMP/wrapped.json")
contains "S39.3a a wrapped question keeps its tail" 'number on the screen' "$w"
eq       "S39.3b folded onto one line"              1 "$(printf '%s\n' "$w" | grep -c '')"

# --- S39.4  a truncated reply still yields its questions ----------------
# This is what happened live: the envelope would not parse, and the old code
# treated the raw JSON as prose. A half-written reply must still hand over the
# questions it managed to write.
head -c 360 "$TMP/multi.json" > "$TMP/cut.json"
n=$(ask_line < "$TMP/cut.json" | grep -c '^\[ASK\]')
if [ "${n:-0}" -ge 1 ]; then
  ok "S39.4a a truncated reply still yields $n question(s)"
else
  bad "S39.4a a truncated reply still yields its questions" \
      "got none — the regex fallback is not matching an unterminated result field"
fi
lacks "S39.4b and leaks no envelope" 'ttft_ms' "$(ask_line < "$TMP/cut.json")"

# --- S39.5  nothing asked means nothing recorded ------------------------
# An empty extraction must stay empty: a stray marker is not a question, and
# inventing one would park a story on a person for no reason.
python3 - > "$TMP/none.json" <<'PY'
import json
print(json.dumps({"result":"I fixed everything the ask settles. No questions.\n"}))
PY
eq "S39.5a a reply with no question yields nothing" "" "$(ask_line < "$TMP/none.json")"
python3 - > "$TMP/bare.json" <<'PY'
import json
print(json.dumps({"result":"[ASK]\n\nnothing follows\n"}))
PY
eq "S39.5b a bare marker is not a question" 0 "$(ask_line < "$TMP/bare.json" | grep -c '^\[ASK\]')"

# --- S39.6  the caller records EVERY line -------------------------------
# The extraction being right is worthless if the caller still records one.
ps="$(cat "$ROOT/product.sh")"
contains "S39.6a the caller reads all the lines" 'ASKLINES' "$ps"
contains "S39.6b and records each one"           'while IFS= read -r _q' "$ps"
contains "S39.6c and counts them for the owner"  'ASKCOUNT' "$ps"

# --- S39.7  product can see the questions it has already asked ----------
# Observed on the analytics story: the same gap was put to the owner on three
# separate rounds. The journal held all three, the answers were in the prompt --
# and product's own PRIOR QUESTIONS were not, so it had no way to know it was
# repeating itself. The owner's words for this are "we stuck again at same spot
# ... why does this keep happening".
#
# A re-ask can be legitimate. The owner's answer there capped history at 72
# hours, which says how far back to read and not how to attribute a session that
# straddles the window -- a different question wearing the same words. What is
# not legitimate is asking it again with no acknowledgement, because the person
# cannot tell a new question from a repeat.
ps2="$(cat "$ROOT/product.sh")"
contains "S39.7a the revise prompt carries product's prior questions" \
         "grep '^\\[ASK\\]' \"\$JOURNAL\"" "$ps2"
contains "S39.7b and tells it to name the answer it expected to settle one" \
         'why it does not' "$ps2"
contains "S39.7c and to drop a question an answer did settle" \
         'do not ask it again' "$ps2"

# The block must only appear when there IS a prior question, or every first
# round carries an empty heading telling the model to check nothing.
if grep -q 'grep -c .\^\\\[ASK' "$ROOT/product.sh"; then
  ok "S39.7d the block is conditional on a prior question existing"
else
  bad "S39.7d the block is conditional on a prior question existing" \
      "no count guard — a first round would carry an empty prior-questions section"
fi

summary
