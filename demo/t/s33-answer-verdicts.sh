#!/usr/bin/env bash
# Fixture proof of what techlead.sh --answer does with each verdict. `claude` is
# a stub that echoes a canned reply in the real wire shape; no model is called.
set -uo pipefail
D="$(cd "$(dirname "$0")/../.." && pwd)"   # the repo root
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
is() {   # A && B || C is not if-then-else (SC2015), and this repo treats
         # a shellcheck finding as a failure.
  if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (got '$2', want '$3')"; fi
}
has() { case "$2" in *"$3"*) ok "$1";; *) no "$1 (missing '$3' in '$2')";; esac; }
lacks() { case "$2" in *"$3"*) no "$1 (found '$3')";; *) ok "$1";; esac; }

BIN=$(mktemp -d)
# The real CLI puts the agent's text in .result; the verdict is its last line.
cat > "$BIN/claude" <<'SH'
#!/usr/bin/env bash
python3 -c '
import json, os, sys
print(json.dumps({"result": os.environ["STUB_REPLY"]}))'
SH
chmod +x "$BIN/claude"

mkproj() {
  local P; P=$(mktemp -d)
  mkdir -p "$P"/{review,spec,tasks/s,answers,lib}
  cp "$D/factory.conf" "$P/factory.conf"
  cp "$D/techlead.sh" "$P/techlead.sh"; chmod +x "$P/techlead.sh"
  mkdir -p "$P/.agents/roles"
  cp "$D/.agents/roles/techlead-answer.md" "$P/.agents/roles/"
  # A quoted heredoc, so $1/$2 reach the stub file unexpanded and it reads its
  # OWN arguments at run time. printf with single quotes does the same thing but
  # trips SC2016, and suppressing that needs a directive — which s22's own
  # comment warns is easy to malform. A heredoc needs no suppression at all.
  cat > "$P/lib/notify.sh" <<'STUB'
#!/usr/bin/env bash
printf "%s|%s|%s\n" "$1" "$2" "${3:-}" >> notify.log
STUB
  chmod +x "$P/lib/notify.sh"
  printf -- '---\nstory: s\nclaims: [REQ-001]\ncriteria: [c1a2b3c45678]\n---\nwork\n' \
    > "$P/tasks/s/0007-a.md"
  printf '[CLARIFY:P1:REQ-001] Where should the id live?\n' > "$P/review/0007.md"
  ( cd "$P" && git init -q . && git config user.email f@t && git config user.name f \
      && git commit -q --allow-empty -m init ) >/dev/null 2>&1
  printf '%s\n' "$P"
}
answer() {                    # answer <proj> <reply>
  local P="$1" R="$2"
  ( cd "$P" && STUB_REPLY="$R" PATH="$BIN:$PATH" ./techlead.sh --answer 0007 2>&1 ) >/dev/null
  RC=$?
}

echo "techlead.sh --answer · the verdicts"

# --- an answer that cites something -------------------------------------
P=$(mkproj)
answer "$P" 'I read the criteria and the store.
[ANSWERED] Put it on the Store in src/rag/store.py — criterion c1a2b3c45678 says the id survives reopening.'
is   "V1  an [ANSWERED] exits 0"               "$RC" "0"
has  "V1b ...is journalled whole"              "$(cat "$P/review/techlead-answer-0007.md")" \
     "[ANSWERED] Put it on the Store in src/rag/store.py — criterion c1a2b3c45678 says the id survives reopening."
has  "V1c ...reaches answers/CARD-0007.md"     "$(cat "$P/answers/CARD-0007.md")" \
     "criterion c1a2b3c45678 says the id survives reopening."
has  "V1d ...which records the question it answers" "$(cat "$P/answers/CARD-0007.md")" \
     "Asked: [CLARIFY:P1:REQ-001] Where should the id live?"
has  "V1e ...and leaves an inert mark on the thread" "$(cat "$P/review/0007.md")" \
     "[NOTE] techlead ::"
lacks "V1f ...and NOT the tech lead's verdict word, which api.py reads as answered" \
     "$(cat "$P/review/0007.md")" "[ANSWER"
has  "V1g ...and tells somebody"               "$(cat "$P/notify.log")" "pr|"

# --- the answers file is appended to, never replaced ---------------------
printf 'PRODUCT WROTE THIS EARLIER\n' >> "$P/answers/CARD-0007.md"
printf '[CLARIFY:P1:REQ-001] And a second question?\n' >> "$P/review/0007.md"
answer "$P" '[ANSWERED] Also on the Store, per REQ-001.'
has  "V2  a second answer keeps the first"     "$(cat "$P/answers/CARD-0007.md")" \
     "criterion c1a2b3c45678 says the id survives reopening."
has  "V2b ...and keeps what product wrote"     "$(cat "$P/answers/CARD-0007.md")" \
     "PRODUCT WROTE THIS EARLIER"
has  "V2c ...and adds its own"                 "$(cat "$P/answers/CARD-0007.md")" \
     "Also on the Store, per REQ-001."
is   "V2d ...two rulings in the journal"       \
     "$(grep -c '^\[ANSWERED\]' "$P/review/techlead-answer-0007.md")" "2"

# --- an answer that cites nothing is not an answer ----------------------
P=$(mkproj)
answer "$P" 'Thought about it.
[ANSWERED] Just put it wherever feels cleanest, probably a new module.'
is   "V3  an uncited [ANSWERED] does not stand" "$RC" "3"
has  "V3b ...it is rewritten as an escalation" "$(cat "$P/review/techlead-answer-0007.md")" \
     "[ESCALATE:product] Just put it wherever feels cleanest, probably a new module."
has  "V3c ...saying which part was missing"    "$(cat "$P/review/techlead-answer-0007.md")" \
     "downgraded from [ANSWERED]"
is   "V3d ...and nothing is written to answers/" \
     "$([ -f "$P/answers/CARD-0007.md" ] && echo exists || echo absent)" "absent"

# --- an honest escalation ------------------------------------------------
P=$(mkproj)
answer "$P" '[ESCALATE:product] Should deleting a document delete its chunks, or orphan them? Neither REQ-001 nor its criteria say.'
is   "V4  an [ESCALATE:product] exits 3, back to an agent" "$RC" "3"
has  "V4b ...and is journalled"                "$(cat "$P/review/techlead-answer-0007.md")" \
     "[ESCALATE:product] Should deleting a document delete its chunks"
is   "V4c ...and writes no answer"             \
     "$([ -f "$P/answers/CARD-0007.md" ] && echo exists || echo absent)" "absent"

# --- a verdict carrying quotes and backslashes survives the JSON --------
P=$(mkproj)
answer "$P" '[ANSWERED] Raise KeyError from src/x.py — the criterion says "a fetch after delete raises KeyError", not a \backslash.'
has  "V5  a verdict with quotes and backslashes is not truncated" \
     "$(cat "$P/answers/CARD-0007.md")" 'not a \backslash.'

# --- no verdict at all ---------------------------------------------------
P=$(mkproj)
answer "$P" 'I had a think about this and never committed to anything.'
is   "V6  no verdict line fails"               "$RC" "1"
has  "V6b ...and says so in the journal"       "$(cat "$P/review/techlead-answer-0007.md")" \
     "[STOP] the tech lead read the question on 0007 and gave no verdict line"
is   "V6c ...and writes no answer"             \
     "$([ -f "$P/answers/CARD-0007.md" ] && echo exists || echo absent)" "absent"

# --- the agent cannot write anything itself ----------------------------
P=$(mkproj)
answer "$P" '[ANSWERED] see REQ-001'
has  "V7  the grant it runs under denies every write" \
     "$(cat "$P/spec/techlead-answer-settings.json")" '"Edit", "Write", "MultiEdit", "NotebookEdit"'
lacks "V7b ...including answers/, which this script appends to instead" \
     "$(cat "$P/spec/techlead-answer-settings.json")" 'Write(answers'

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
