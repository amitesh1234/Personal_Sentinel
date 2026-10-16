#!/usr/bin/env bash
# Fixture proof that techlead.sh --answer refuses before it spends a model call.
# `claude` on PATH is a tripwire: if it is ever executed it leaves CALLED behind
# and exits 99, so "no model call" is observed and not assumed.
set -uo pipefail
D="$(cd "$(dirname "$0")/../.." && pwd)"   # the repo root
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
is() {   # A && B || C is not if-then-else (SC2015), and this repo treats
         # a shellcheck finding as a failure.
  if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (got '$2', want '$3')"; fi
}

BIN=$(mktemp -d)
cat > "$BIN/claude" <<'SH'
#!/usr/bin/env bash
: > "$TRIPWIRE"
exit 99
SH
chmod +x "$BIN/claude"

mkproj() {
  local P; P=$(mktemp -d)
  mkdir -p "$P"/{review,spec,tasks/s,answers,lib,scripts}
  cp "$D/factory.conf" "$P/factory.conf"
  cp "$D/techlead.sh" "$P/techlead.sh"; chmod +x "$P/techlead.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$P/lib/notify.sh"; chmod +x "$P/lib/notify.sh"
  ( cd "$P" && git init -q . && git config user.email f@t && git config user.name f \
      && git commit -q --allow-empty -m init ) >/dev/null 2>&1
  printf '%s\n' "$P"
}
brief() { printf -- '---\nstory: s\nclaims: [REQ-001]\ncriteria: [c1a2b3c45678]\n---\nwork\n' > "$1/tasks/s/0007-a.md"; }

answer() {                    # answer <proj> [args...] -> prints output, sets RC
  local P="$1"; shift
  OUT=$( cd "$P" && TRIPWIRE="$P/CALLED" PATH="$BIN:$PATH" ./techlead.sh --answer "$@" 2>&1 )
  RC=$?
}
tripped() { [ -f "$1/CALLED" ] && echo yes || echo no; }

echo "techlead.sh --answer · refusing before spending a call"

# --- no task number ------------------------------------------------------
P=$(mkproj); answer "$P"
is "R1  --answer with no task number fails"      "$RC" "1"
is "R1b ...and says so"                          "$OUT" "── tech lead answering: ? ──
FAIL: --answer needs a task number"
is "R1c ...with no model call"                   "$(tripped "$P")" "no"

# --- no thread -----------------------------------------------------------
P=$(mkproj); brief "$P"; answer "$P" 0007
is "R2  no review/0007.md fails"                 "$RC" "1"
is "R2b ...naming the file it wanted"            "$(printf '%s' "$OUT" | tail -1)" \
   "FAIL: no review/0007.md — no question to answer"
is "R2c ...with no model call"                   "$(tripped "$P")" "no"

# --- no open question ----------------------------------------------------
P=$(mkproj); brief "$P"
printf '[CLARIFY:P1:REQ-001] x\n[ANSWER] cycle=0 :: human answered\n' > "$P/review/0007.md"
answer "$P" 0007
is "R3  an already-answered thread is a no-op"   "$RC" "0"
is "R3b ...and says which"                       "$(printf '%s' "$OUT" | tail -1)" \
   "0007: no open question"
is "R3c ...with no model call"                   "$(tripped "$P")" "no"

# --- an empty-but-present thread ----------------------------------------
P=$(mkproj); brief "$P"; : > "$P/review/0007.md"
answer "$P" 0007
is "R4  a thread with no question at all is a no-op" "$RC" "0"
is "R4b ...with no model call"                   "$(tripped "$P")" "no"

# --- no brief ------------------------------------------------------------
P=$(mkproj)
printf '[CLARIFY:P1:REQ-001] Which abstraction owns the id?\n' > "$P/review/0007.md"
answer "$P" 0007
is "R5  an open question with no task brief fails" "$RC" "1"
is "R5b ...naming what is missing"               "$(printf '%s' "$OUT" | tail -1)" \
   "FAIL: no task brief for 0007"
is "R5c ...with no model call"                   "$(tripped "$P")" "no"

# --- a human already has it ---------------------------------------------
P=$(mkproj); brief "$P"
printf '[CLARIFY:P1:REQ-001] x\n[ASK] only you can settle this\n' > "$P/review/0007.md"
answer "$P" 0007
is "R6  a question a human has been asked is left alone" "$RC" "0"
is "R6b ...and says so"                          "$(printf '%s' "$OUT" | tail -1)" \
   "0007: a human has already been asked about this one"
is "R6c ...with no model call"                   "$(tripped "$P")" "no"

P=$(mkproj); brief "$P"
printf '[CLARIFY:P1:REQ-001] x\n' > "$P/review/0007.md"
printf '[ASK] product could not settle this\n' > "$P/review/product-0007.md"
answer "$P" 0007
is "R7  a question product already sent up is left alone" "$RC" "0"
is "R7b ...and says so"                          "$(printf '%s' "$OUT" | tail -1)" \
   "0007: product has already sent this to a human"
is "R7c ...with no model call"                   "$(tripped "$P")" "no"

# --- the cap ------------------------------------------------------------
P=$(mkproj); brief "$P"
printf '[CLARIFY:P1:REQ-001] x\n' > "$P/review/0007.md"
printf '[ANSWERED] a\n[ESCALATE:product] b\n[ANSWERED] c\n' > "$P/review/techlead-answer-0007.md"
answer "$P" 0007
# Up, not out. The owner's rule: worker -> tech lead -> product -> human, and
# a tech lead that has ruled three times and is still being asked has not
# earned the right to end the chain — it has earned the right to hand it to
# the one party with more context than itself. Product escalates to a person
# on its own cap, so the exit is reached last rather than closed.
is "R8  three rulings on one task escalate off the tech lead" "$RC" "4"
is "R8b ...to product, which holds the reasoning behind the requirement" \
   "$(grep -c '^\[ESCALATE:product\]' "$P/review/techlead-answer-0007.md")" "2"
is "R8b2 ...and not straight to a person" \
   "$(grep -c '^\[ASK\]' "$P/review/techlead-answer-0007.md")" "0"
is "R8c ...with no model call"                   "$(tripped "$P")" "no"

# --- and the path that DOES spend a call -------------------------------
# The counterpart assertion: with every guard satisfied the tripwire fires, so
# the guards above are what refused and not a broken PATH.
P=$(mkproj); brief "$P"
printf '[CLARIFY:P1:REQ-001] Which abstraction owns the id?\n' > "$P/review/0007.md"
answer "$P" 0007
is "R9  a real open question DOES reach the model" "$(tripped "$P")" "yes"
is "R9b ...and a dead call is journalled, not swallowed" \
   "$(grep -c '^\[STOP\]' "$P/review/techlead-answer-0007.md")" "1"
is "R9c ...and exits 1"                          "$RC" "1"

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
