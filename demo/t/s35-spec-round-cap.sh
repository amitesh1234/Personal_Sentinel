#!/usr/bin/env bash
# S35 — the spec hardening loop is actually bounded.
#
# WHY THIS EXISTS
# The owner asked for the qa-lead <-> product hardening loop to be capped at
# three rounds: "setup the rotation for requirement hardening loop to 3 and tell
# it to both agents so they exhaust everything by then."
#
# It was set, and it did nothing. MAX_SPEC_ROUNDS was read in product.sh's
# --interrogate branch, which bounds the OPENING conversation with the owner. The
# --revise branch -- the loop that actually spins -- read no cap and stamped the
# constant `cycle=1`, so there was nothing to count even if something had looked.
# Two stories reached SIXTEEN verdicts each without the bound once firing, and
# the `i<N>` round numbers in qa-lead's findings were the model counting out loud
# with nothing reading them.
#
# That is this factory's recurring defect in its purest form: a correct signal
# with nothing consuming it. These checks are static -- they assert the wiring
# exists, because the wiring is what was missing, not the logic.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/demo/t/_assert.sh"

echo "S35 · spec round cap"

PS="$ROOT/product.sh"
QL="$ROOT/qa-lead.sh"

# --- S35.1  the revise path reads the cap ---------------------------------
# Not merely "the file mentions MAX_SPEC_ROUNDS" -- it did, in the other branch.
# The reference must be below the `--revise` guard.
rev_line=$(grep -n 'MODE" = "--revise"' "$PS" | head -1 | cut -d: -f1)
if [ -z "$rev_line" ]; then
  bad "S35.1 --revise branch" "no '--revise' guard found in product.sh"
else
  cap_after=$(awk -v s="$rev_line" 'NR>s && /MAX_SPEC_ROUNDS/ {print NR; exit}' "$PS")
  if [ -n "$cap_after" ]; then
    ok "S35.1 --revise reads MAX_SPEC_ROUNDS (line $cap_after)"
  else
    bad "S35.1 --revise reads MAX_SPEC_ROUNDS" \
        "the cap is referenced nowhere after the --revise guard at line $rev_line"
  fi
fi

# --- S35.2  the counter is not a constant ---------------------------------
# The whole defect: `record "[ASSIGN] spec cycle=1 ..."`. A literal 1 means the
# marker is written forever and counts to one forever.
if grep -q 'spec cycle=1 ' "$PS"; then
  bad "S35.2 cycle stamp is derived" \
      "product.sh still stamps the literal 'spec cycle=1' -- nothing can count it"
else
  ok "S35.2 cycle stamp is derived, not the literal 1"
fi

# --- S35.3  what writes the marker is what reads it ----------------------
# A cap that counts a marker nothing writes is the same outage wearing a hat.
# Both scripts must agree on the exact string.
# Match the bare substring. The first version of this check used
# '\[ASSIGN\] spec cycle=', which in a BRE is LITERAL brackets -- and both awk
# programs write them backslash-escaped, so the pattern missed exactly the lines
# that do the counting and the check failed on correct code. A probe that is
# wrong in the same direction as the bug is worse than no probe.
MARK='spec cycle='
w=$(grep -c 'record "\[ASSIGN\] spec cycle=' "$PS")
r_ps=$(grep -c "$MARK" "$PS")
r_ql=$(grep -c "$MARK" "$QL")
if [ "$w" -ge 1 ] && [ "$r_ps" -ge 2 ] && [ "$r_ql" -ge 1 ]; then
  ok "S35.3 the 'spec cycle=' marker is written once and read by both roles"
else
  bad "S35.3 marker is written and read" \
      "written in product.sh=$w, read in product.sh=$r_ps (want >=2: write+count), read in qa-lead.sh=$r_ql"
fi

# --- S35.4  qa-lead counts from a file that exists -----------------------
# The first draft of this fix read "$JOURNAL" inside qa-lead.sh, where JOURNAL
# is never set. awk would fail on the empty filename, 2>/dev/null would swallow
# it, and every round would call itself round one -- the identical defect, one
# commit later. The cycle markers live in PRODUCT's journal.
if grep -q 'review/product-\$STORY.md' "$QL"; then
  ok "S35.4 qa-lead counts rounds from product's journal"
else
  bad "S35.4 qa-lead counts rounds from product's journal" \
      "qa-lead.sh does not reference review/product-\$STORY.md; it cannot see the cycle stamps"
fi
if grep -qE 'awk .*spec cycle=.*"\$JOURNAL"' "$QL"; then
  bad "S35.4b qa-lead does not read an unset JOURNAL" \
      "qa-lead.sh reads \$JOURNAL, which it never sets -- the count silently reads 0"
else
  ok "S35.4b qa-lead does not read an unset JOURNAL"
fi

# --- S35.5  an owner's answer resets the budget --------------------------
# Counting rounds since the beginning of time means the owner's first answer
# arrives into an already-spent budget and is re-escalated unread. The bound the
# owner asked for is "exhaust it between yourselves, THEN come to me", so an
# [ANSWER] must earn a fresh three.
for f in "$PS" "$QL"; do
  n="$(basename "$f")"
  if grep -q 'ANSWER/{n=0}' "$f"; then
    ok "S35.5 $n resets the round count on an owner's answer"
  else
    bad "S35.5 $n resets the round count on an owner's answer" \
        "no ANSWER reset -- answers land in a spent budget"
  fi
done

# --- S35.6  the cap escalates instead of looping -------------------------
# Reaching the cap must put the story on a person's desk. Exiting 0, or
# recording without notifying, is how a bounded loop becomes a silent stall.
blk=$(awk -v s="$rev_line" 'NR>s' "$PS" | grep -A6 'CYCLE" -ge "\$MAX_ROUNDS')
contains "S35.6a cap records an [ASK]"      '[ASK]'          "$blk"
contains "S35.6b cap notifies the owner"    'notify waiting' "$blk"
contains "S35.6c cap exits non-zero"        'exit 4'         "$blk"

# --- S35.7  both role prompts state the bound ----------------------------
# "tell it to both agents" was explicit. A cap the agents do not know about is
# enforced as a surprise: they spend three rounds as if there were ten.
contains "S35.7a qa-design states the round bound" 'THREE rounds' \
         "$(cat "$ROOT/.agents/roles/qa-design.md")"
pcount=$(grep -ic 'three round' "$ROOT/.agents/roles/product.md")
if [ "${pcount:-0}" -ge 1 ]; then
  ok "S35.7b product states the round bound"
else
  bad "S35.7b product states the round bound" \
      "product.md never says 'three round' -- the agent does not know the budget"
fi

# --- S35.8  a grade may fall but never rise ------------------------------
# Re-grading upward is how a bounded loop manufactures unbounded human work:
# three rounds of P3 become a P1 on the last round and the owner is woken by a
# question already judged unanswerable by them. Observed on REQ-206/207.
contains "S35.8 qa-design forbids raising a grade" 'never raise' \
         "$(cat "$ROOT/.agents/roles/qa-design.md")"

# --- S35.9  the revise round can see the owner's answers -----------------
# It could not. --interrogate built a PRIOR block from answers/<story>.md and
# --revise ignored the file entirely, so every answer the owner gave was
# invisible to the loop that kept re-asking the same gaps.
if awk -v s="$rev_line" 'NR>s && NR<s+120' "$PS" | grep -q 'answers/\$STORY.md'; then
  ok "S35.9 the revise prompt carries the owner's answers"
else
  bad "S35.9 the revise prompt carries the owner's answers" \
      "answers/\$STORY.md is not read in the --revise branch -- answers stay invisible"
fi

summary
