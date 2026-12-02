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
TMP_S35="$(mktemp -d)"
trap 'rm -rf "$TMP_S35"' EXIT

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
# The cap block, to its closing `fi`. It escalates only when a P1 is open:
# spending three rounds does not turn a P3 into a decision somebody else can
# make, and the cap used to escalate whatever was left regardless of grade --
# which is how a story could reach the owner carrying eighteen findings and not
# one of them answerable by a person.
blk=$(awk -v s="$rev_line" 'NR>s' "$PS" |
      awk '/CYCLE" -ge "\$MAX_ROUNDS/{inb=1} inb{print} inb && /^  fi$/{exit}')
contains "S35.6a cap records an [ASK] when a P1 is open" '[ASK]'          "$blk"
contains "S35.6b cap notifies the owner"                 'notify waiting' "$blk"
contains "S35.6c cap exits non-zero"                     'exit 4'         "$blk"
contains "S35.6d cap reads the P1 count"                 '_p1'            "$blk"
contains "S35.6e cap with no P1 proceeds instead"        'exit 0'         "$blk"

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
# No upper window bound, and grep -c rather than grep -q.
#
# The window is the CONFIRMED cause: it was NR<s+120, and the line it looks for
# moved to s+131 when readcap() and the CURFIND block were added to product.sh.
# A check that fails because the file grew, not because the behaviour changed,
# is a check coupled to formatting. Removing the upper bound fixes it.
#
# CORRECTION. This comment used to say the sibling failure's cause was unknown,
# because I guessed SIGPIPE and then failed to reproduce it. The guess was
# right and the reproduction was wrong: I tested `awk file | grep -q` where the
# match was on line 1 and the output fit the 64 KiB pipe buffer, which is
# precisely the case that does NOT fail.
#
# It is now demonstrated. `printf '%s' "$big" | grep -q PAT` under
# `set -o pipefail` returns 141 -- SIGPIPE -- on a 34 KB input: grep -q exits on
# its first match while printf is still writing, printf dies of SIGPIPE, and
# pipefail reports the pipeline as failed. The condition reads NO MATCH on text
# that plainly matches. S37 hit the same thing and called dispatch-spec.sh
# (36 KB) unguarded while calling dispatch.sh (34 KB) fine, on identical code.
#
# Every such site in the machine and the suites is now a here-string or a
# grep -c, and S34.6 fails the build if one comes back. The lesson stands in
# the opposite direction from the one I recorded: I retracted a correct
# diagnosis on the strength of a test that could not have shown it.
#
# Both are converted to grep -c anyway. It reads to the end, so there is nothing
# to race whether or not that was ever the problem, and it costs nothing here.
if [ "$(awk -v s="$rev_line" 'NR>s' "$PS" | grep -c 'answers/\$STORY.md')" -gt 0 ]; then
  ok "S35.9 the revise prompt carries the owner's answers"
else
  bad "S35.9 the revise prompt carries the owner's answers" \
      "answers/\$STORY.md is not read in the --revise branch -- answers stay invisible"
fi

# --- S35.10  an escalation needs a P1 to escalate ------------------------
# The bound alone did not stop the loop ending on a person's desk. The receiver
# story carried nineteen requirements, ZERO P1 findings, and still parked on
# [ASSIGN] human -- its own [ASK] text saying the question "was already settled
# by your own answer". Forty-four of fifty requirements had no human-grade
# question and all fifty were waiting.
#
# P1 is the only grade that means a person must decide, and qa-lead assigns it.
# No P1 open therefore means nothing here is a person's, so an [ASK] must be
# refused and recorded as a decision product failed to make.
# The window stops at the block's own `fi`. A -A10 window ran past it into the
# NEXT branch -- the real escalation, which notifies correctly -- and failed on
# correct code. Twice now a probe here has been wrong in the same direction as
# the bug it was written to catch.
blk2=$(awk -v s="$rev_line" 'NR>s' "$PS" |
       awk '/P1_OPEN/{inb=1} inb{print} inb && /^  fi$/{exit}')
contains "S35.10a escalation is gated on an open P1" 'P1_OPEN'   "$blk2"
contains "S35.10b a refused escalation records an assumption" '[ASSUME' "$blk2"
contains "S35.10c a refused escalation proceeds, not stalls"  'exit 0' "$blk2"
lacks    "S35.10d a refused escalation does not notify waiting" 'notify waiting' "$blk2"

# The prompt must say so too, or product spends a whole round writing an
# escalation that is then refused -- and rounds are the scarce thing.
if [ "$(awk -v s="$rev_line" 'NR>s' "$PS" | grep -c 'P1_NOW" -eq 0')" -gt 0 ]; then
  ok "S35.10e the prompt tells product when nothing is escalatable"
else
  bad "S35.10e the prompt tells product when nothing is escalatable" \
      "no P1_NOW branch shaping ROUND_NOTE -- product burns a round on a refused [ASK]"
fi

# --- S35.11  only a P1 blocks a story at the cap -------------------------
# The round cap stopped the loop spinning; the P1 gate stopped product
# escalating what nobody could answer; and the story still ended on a person's
# desk, because at the cap BOTH halves escalated whatever was left regardless of
# grade. The receiver story reached round two with eighteen findings and not one
# P1, on course to reach the owner carrying nothing they could decide.
#
# P1 means "only a person may choose". P2 means "the ask implies it and nobody
# wrote it down". P3 means "indistinguishable from outside the product". A P2 or
# P3 is worth recording; it is not a reason a story may never be built.
QLF="$ROOT/qa-lead.sh"
# Anchored on the branch that carries the RULE -- the one that also tests the
# P1 count -- not on the first line mentioning the cap. qa-lead has two: the
# round-note block that tells the model it is the last round, and this one. The
# looser pattern matched the note block and reported the rule missing.
qlblk=$(awk '/_ROUND" -ge "\$_MAXR" \] && \[ "\$_p1"/{inb=1} inb{print} inb && /^    fi$/{exit}' "$QLF")
if [ -n "$qlblk" ]; then
  ok "S35.11a qa-lead has a round-cap branch"
  contains "S35.11b it is conditional on no P1 open" '_p1' "$qlblk"
  contains "S35.11c it writes the criteria"  'write_criteria' "$qlblk"
  contains "S35.11d it records a [READY]"    '[READY]'        "$qlblk"
  lacks    "S35.11e it does not notify waiting" 'notify waiting' "$qlblk"
else
  bad "S35.11a qa-lead has a round-cap branch" \
      "no branch gating on _ROUND >= _MAXR -- a refusal over notes can still hold a story forever"
fi

# qa-lead must still be the role that ACCEPTS. Invariant 2 is not negotiable:
# if product gained a path to pass its own story this check fails.
if grep -qE 'write_criteria' "$PS"; then
  bad "S35.11f product cannot write criteria" \
      "product.sh references write_criteria -- product would be accepting its own story"
else
  ok "S35.11f product cannot write criteria; qa-lead still accepts"
fi

# The final round must be TOLD the rule, or it spends its last round writing a
# refusal the machine is about to override.
contains "S35.11g the last round is told only a P1 can refuse" 'only a P1 can refuse' "$(cat "$QLF")"

# --- S35.12  the round number is stamped, not trusted --------------------
# qa-design.md asked the model to carry i<N> forward and it drifted: the
# telemetry story was on round 3 by the count the cap is measured against and
# its findings came back labelled i1. No bound was affected -- they all read the
# journal -- but the tag is what a person reads to judge whether a conversation
# is converging, and one saying i1 on round 3 says the opposite of the truth.
QLF2="$ROOT/qa-lead.sh"
if grep -q 'sed -i -E .*i\$_ROUND' "$QLF2"; then
  ok "S35.12a qa-lead stamps the round into its findings"
else
  bad "S35.12a qa-lead stamps the round into its findings" \
      "no in-place restamp of :i<N>: -- the tag is whatever the model guessed"
fi
contains "S35.12b the prompt says the number is stamped" 'stamped for you' \
         "$(cat "$ROOT/.agents/roles/qa-design.md")"

# Drive the substitution: the grade and REQ-ID must survive, [READY] and
# non-verdict lines must not be touched.
SAMP="$TMP_S35/sample.md"; mkdir -p "$TMP_S35"
printf '%s\n' \
  '[INCOMPLETE:P3:i1:REQ-201] a thing' \
  '  [AMBIGUOUS:P1:i2:REQ-207] indented, as qa-lead has really written them' \
  '[READY]' \
  'prose mentioning :i1: and REQ-999 in passing' > "$SAMP"
out=$(_ROUND=3 bash -c 'sed -E "s/^([[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):P[0-9]+):i[0-9]+:(REQ-[0-9]+\])/\1:i$_ROUND:\3/" "$1"' _ "$SAMP")
contains "S35.12c restamps a verdict line, keeping grade and REQ" '[INCOMPLETE:P3:i3:REQ-201]' "$out"
contains "S35.12d restamps an indented line"                      '[AMBIGUOUS:P1:i3:REQ-207]'  "$out"
contains "S35.12e leaves [READY] alone"                           '[READY]'                    "$out"
contains "S35.12f leaves prose alone"                             'prose mentioning :i1:'      "$out"

# --- S35.13  passing at the cap withdraws the moot questions -------------
# The analytics story escalated a question to the owner and then passed at the
# round cap WITHOUT it, leaving them holding a question nothing would consume.
# Answering it would have changed nothing — which is worse than never being
# asked, because it spends the one resource this entire design exists to
# protect.
qlc="$(cat "$QLF")"
capblk=$(awk '/no P1 open at the round cap/{inb=1} inb{print} inb && /^    fi$/{exit}' "$QLF")
contains "S35.13a the cap-pass withdraws open questions" 'withdrawn' "$capblk"
contains "S35.13b into the product journal, where the ASK lines live" \
         'review/product-$STORY.md' "$capblk"
# A bare [ANSWER] with no q=<id> is how api.py closes every question above it.
# With an id it would close exactly one and leave the rest standing.
# CODE only. The comment inside that branch explains the bare-[ANSWER] rule and
# therefore contains "q=<id>", so checking the whole block reported the code as
# wrong because of prose describing why it is right. That is the FOURTH check in
# this repo to fire on a comment about itself; strip comments first, always.
capcode=$(printf '%s\n' "$capblk" | grep -vE '^[[:space:]]*#')
if [ "$(printf '%s' "$capcode" | grep -c 'ANSWER\] withdrawn')" -gt 0 ]; then
  lacks "S35.13c the withdrawal is BARE, so it closes all of them" 'q=' "$capcode"
else
  bad "S35.13c the withdrawal is bare" "no [ANSWER] withdrawn line in the cap branch"
fi
# It must not claim somebody answered. Nobody did.
contains "S35.13d and says they were not answered" 'not answered' "$capcode"
# Only when something is actually open, or every cap-pass appends noise.
contains "S35.13e only when a question is open" 'grep -c' "$capblk"

summary
