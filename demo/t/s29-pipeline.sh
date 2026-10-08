#!/usr/bin/env bash
# ============================================================================
#  s29 — the criterion id is the contract, so the PARSER is the contract.
#
#  s28 proves the arithmetic: given a set of criteria and a set of claims,
#  check-decomp.py refuses any difference. It takes the left-hand set for
#  granted. But that set is produced by read_criteria() reading a markdown file
#  a human typed, and every criterion the parser silently fails to see is a
#  requirement that ships untested with a green gate above it. The arithmetic
#  cannot catch that: it balances perfectly against a contract that is short.
#
#  So this file attacks the inputs rather than the sums:
#    · the shapes a hand-typed criteria file actually takes — a bullet above
#      the first header, trailing whitespace, a header nobody wrote bullets
#      under, CRLF from an editor on another machine
#    · the id itself: identical words must hash identically whatever the
#      spacing, or a task's claim stops matching the criterion it quoted
#    · the two ways the gate is invoked before the files exist, which must
#      refuse rather than traceback — a traceback is an operator reading a
#      stack trace instead of a sentence
#    · grade-review.py's edges: nothing on stdin, a line that is not a verdict
#      at all, and a consequence word that is only part of a path
#
#  Two assertions that would have fitted here are deliberately ABSENT because
#  the behaviour they would describe is wrong; both are named in comments below
#  so the next reader does not "fix" the gap by blessing the bug.
# ============================================================================
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
cd "$D" || exit 1
mkdir -p review tasks scripts
cp "$ROOT"/scripts/check-decomp.py "$ROOT"/scripts/grade-review.py \
   "$ROOT"/scripts/list-criteria.py scripts/

ids_of() { # ids_of <story> -> the criterion ids, in file order, one per line
  python3 scripts/list-criteria.py "$1" 2>/dev/null | awk '{print $1}'
}

# --- the criteria file a human actually types -------------------------------
# Every oddity in this one file is here because it changes what the parser
# sees, and the parser's output is the whole left-hand side of s28's sums:
#   · a bullet ABOVE the first **REQ-###** — a stray note, or the tail of a
#     file someone edited top-down. `req` is still "" there, so it must be
#     dropped. Attributing it to a phantom requirement would put a criterion
#     in the contract that no task can ever be told to claim, and the story
#     would fail the partition for a line that is not a criterion.
#   · trailing whitespace on a bullet — invisible in an editor, and if it
#     reached the hash the id printed by list-criteria.py would be an id
#     check-decomp.py could still recognise, but one that silently changes
#     the day someone trims the line.
#   · **REQ-002** with nothing under it — the QA lead wrote the header and
#     stopped. The criteria the tasks must claim come only from bullets.
{ printf -- '# Acceptance criteria — s\n\n'
  printf -- '- a note written above the first header, not a criterion\n\n'
  printf -- '**REQ-001** WHEN a doc is stored THE SYSTEM SHALL return an id\n'
  printf -- '- storing a document returns a non-empty string\t  \n'
  printf -- '- storing the same text twice returns two different ids\n\n'
  printf -- '**REQ-002** WHEN a doc is listed THE SYSTEM SHALL order it\n\n'
  printf -- '**REQ-003** WHEN a doc is deleted THE SYSTEM SHALL remove it\n'
  printf -- '- a fetch after delete raises KeyError\n'; } > review/criteria-s.md

mapfile -t S_IDS < <(ids_of s)
eq    "S29.1  a bullet above the first header is not a criterion" 3 "${#S_IDS[@]}"

S_OUT="$(python3 scripts/list-criteria.py s 2>&1)"
# The count alone would also pass if the orphan were kept and a real criterion
# lost, so name the failure directly: a criterion owned by no requirement.
lacks "S29.2  ...and nothing is attributed to a phantom requirement" "[]" "$S_OUT"
lacks "S29.3  a REQ header with no bullets under it contributes nothing" \
      "REQ-002" "$S_OUT"

# --- the id, which is the thing a task writes down --------------------------
# criterion_id normalises with " ".join(text.split()) before hashing. That is
# not cosmetic: the tech lead copies an id out of list-criteria.py into a task
# file, and anyone may later reflow the criteria file. If spacing reached the
# hash, reflowing a line would silently invalidate a claim that was correct
# when it was written, and the story would fail with "claims <id>, which the
# QA lead did not write" — pointing at the task rather than at the reflow.
printf -- '**REQ-001** H\n- storing a document returns a non-empty string\n' \
  > review/criteria-norm.md
printf -- '**REQ-001** H\n- storing   a  document returns  a non-empty    string\n' \
  > review/criteria-reflowed.md
printf -- '**REQ-001** H\n- storing a document returns a non-empty String\n' \
  > review/criteria-edited.md

NORM="$(ids_of norm)"; REFLOWED="$(ids_of reflowed)"; EDITED="$(ids_of edited)"
eq "S29.4  trailing whitespace on a bullet never reaches the hash" "$NORM" "${S_IDS[0]}"
eq "S29.5  the same words reflowed hash to the same id" "$NORM" "$REFLOWED"
# The converse has to hold too, or the id would be a loose match and an edited
# criterion could keep the claim of the task that was written against the old
# wording. One letter of case is the smallest edit there is.
if [ "$NORM" != "$EDITED" ]; then
  ok "S29.6  ...and genuinely different words do not"
else
  bad "S29.6  ...and genuinely different words do not" "both hashed to $NORM"
fi

# CRLF arrives whenever the criteria file is edited on Windows or pasted
# through a tool that rewrites line endings. If \r reached the hash, every id
# in the file would change at once and every task in the story would be
# rejected for claiming criteria the QA lead "did not write" — a whole-story
# failure caused by an invisible byte.
sed 's/$/\r/' review/criteria-s.md > review/criteria-crlf.md
eq "S29.7  a CRLF criteria file yields byte-identical ids" \
   "$(ids_of s)" "$(ids_of crlf)"

# --- invoked before the files exist -----------------------------------------
# Both of these happen in the ordinary course of a story: the tech lead runs
# the gate before the QA lead has written the criteria, or before the split
# exists. The gate must answer in a sentence that says whose turn it is. A
# traceback says only that the gate is broken, and the next move after reading
# one is to stop trusting the gate.
exits "S29.8  a missing criteria file is refused, not crashed" 1 \
      python3 scripts/check-decomp.py gone
OUT="$(python3 scripts/check-decomp.py gone 2>&1)"
contains "S29.9  ...naming the file it wanted" "review/criteria-gone.md" "$OUT"
lacks    "S29.10 ...and not as a stack trace" "Traceback" "$OUT"

exits "S29.11 a story with no tasks/ directory is refused, not crashed" 1 \
      python3 scripts/check-decomp.py s
OUT="$(python3 scripts/check-decomp.py s 2>&1)"
contains "S29.12 ...saying the story has not been split" "has not been split" "$OUT"
lacks    "S29.13 ...and not as a stack trace" "Traceback" "$OUT"

# list-criteria.py is what the tech lead runs FIRST, so it is the first thing
# to be run too early. It must say what is missing on stdout and exit non-zero.
exits "S29.14 list-criteria.py on a story with no criteria file exits 1" 1 \
      python3 scripts/list-criteria.py gone
OUT="$(python3 scripts/list-criteria.py gone 2>&1)"
lacks "S29.15 ...with a message, not a stack trace" "Traceback" "$OUT"

# --- a task that claims nothing, two different ways -------------------------
# s28 covers `criteria: []`. The likelier mistake is the line never being
# written at all — a task drafted from a template that predates the claim
# format, or by hand. read_task_claims() leaves ids as the empty list in both
# cases, so both must land on "claims no criterion". If the absent line were
# instead treated as "claims everything" or skipped, a task with no stated
# reason to exist would pass, and some criterion would be left unowned with no
# error naming the task that should have owned it.
mkdir -p tasks/s
printf -- '---\nstory: s\nclaims: [REQ-001]\n---\nwork\n' > tasks/s/0001-a.md
exits "S29.16 a task with no criteria: line at all is refused" 1 \
      python3 scripts/check-decomp.py s
ABSENT="$(python3 scripts/check-decomp.py s 2>&1)"
contains "S29.17 ...and is reported as claiming nothing" "claims no criterion" "$ABSENT"
lacks    "S29.18 ...not as a stack trace" "Traceback" "$ABSENT"

printf -- '---\nstory: s\nclaims: [REQ-001]\ncriteria: []\n---\nwork\n' > tasks/s/0001-a.md
EMPTY="$(python3 scripts/check-decomp.py s 2>&1)"
# Identical output, not merely both failing: the two spellings of "nothing"
# must be one code path, or a later change can fix the reported one and leave
# the unreported one passing.
eq "S29.19 an absent criteria: line and an empty one read identically" \
   "$ABSENT" "$EMPTY"
rm -f tasks/s/0001-a.md

# --- grade-review.py at its edges -------------------------------------------
# grade-review.py sits in a pipe, so it is handed whatever the reviewing agent
# emitted, including nothing at all. A crash here loses the entire review.
GR_OUT="$(python3 scripts/grade-review.py </dev/null 2>&1)"; GR_RC=$?
eq "S29.20 empty stdin produces no output" "" "$GR_OUT"
eq "S29.21 ...and still exits 0, because grading is a classification" 0 "$GR_RC"

g() { printf '%s\n' "$1" | python3 scripts/grade-review.py 2>/dev/null; }

# A review is prose with verdicts in it. grade() only inspects lines starting
# "[REWORK"; everything else is returned stripped and printed. Pinning
# PASS-THROUGH rather than drop is the point: a grader that silently ate the
# reviewer's reasoning would leave a bare verdict with no argument attached to
# it, and the worker could not tell a considered REWORK from a reflex.
OUT="$(g 'I read all three criteria against their assertions before anything else.')"
eq "S29.22 a line that is not a verdict passes through verbatim" \
   "I read all three criteria against their assertions before anything else." "$OUT"

# The one thing that IS dropped, and the only thing: a line with no content.
# `if not graded: continue` is what keeps the blank lines of a prose review out
# of the graded output.
OUT="$(g '   ')"
eq "S29.23 a whitespace-only line is the one thing dropped" "" "$OUT"

# THE CONSEQUENCE REGEX, read as a path. "when " in CONSEQUENCE carries a
# trailing space precisely so a directory called `when` cannot satisfy it. A
# REWORK is allowed to block the merge only because it named a consequence; if
# a path component could supply that word, every REWORK that quoted a file in
# such a directory would block on nothing, and the rule would be unenforceable
# in exactly the cases where the reviewer was being laziest.
OUT="$(g '[REWORK:0010] src/when/x.py:3 is untidy')"
contains "S29.24 'when' as a directory name is not a consequence" "[PREFERENCE]" "$OUT"
contains "S29.25 ...and the downgrade says which part was missing" "no consequence" "$OUT"
# Same claim from the other direction: a \b word boundary is what stops
# `test_fails.py` reading as "fails", because the underscore is a word char.
OUT="$(g '[REWORK:0010] tests/test_fails.py:3 is untidy')"
contains "S29.26 a filename containing a consequence word is not one" \
         "[PREFERENCE]" "$OUT"
#
# ABSENT ON PURPOSE (1): the same test with a directory named `broken`, `wrong`
# or `incorrect` FAILS. Those alternatives carry no trailing space, and `/` is
# a word boundary, so `[REWORK:0010] src/broken/x.py:3 is untidy` stands as a
# blocking REWORK having named no consequence at all. Reported to product; not
# asserted here, because the only assertion that would pass is one that says
# the false positive is correct.
#
# ABSENT ON PURPOSE (2): `[REWORK src/a.py:1 breaks when blank` — a verdict
# whose closing bracket was never typed. `body` is "" when there is no "]", so
# it is downgraded for missing both parts AND the reviewer's entire sentence is
# discarded, against this module's own stated contract ("Keep every word the
# reviewer wrote"). Reported to product.

# The two cases that were ABSENT ON PURPOSE above, now that both are fixed.
#
# A path component used to supply the consequence word by itself: `/` is a word
# boundary and most CONSEQUENCE alternatives carry no trailing space, so
# `src/broken/x.py:3 is untidy` stood as a blocking REWORK having named no
# consequence at all. "when " was safe only because of its trailing space,
# which was luck. The fix strips the file:line spans out before looking for a
# consequence, so the word has to appear in the reviewer's own prose.
for d in broken wrong incorrect silently; do
  OUT="$(g "[REWORK:0010] src/$d/x.py:3 is untidy")"
  case "$OUT" in
    *"[PREFERENCE]"*) ok "S29.32 a directory named '$d' is not a consequence" ;;
    *) bad "S29.32 a directory named '$d' is not a consequence" "$OUT" ;;
  esac
done

# ...and a real consequence in the prose must still stand, or the fix would
# have made the verdict unreachable rather than honest.
OUT="$(g '[REWORK:0010] src/broken/x.py:3 — a blank term → returns every chunk')"
contains "S29.33 a real finding beside such a path still stands" \
         "[REWORK:0010]" "$OUT"

# An unclosed bracket used to discard the reviewer's entire sentence: body was
# "" whenever there was no "]", so both parts were reported missing without
# anything having looked at them, and every word was dropped from stdout —
# against this module's own promise to keep them. A typo in one character
# deleted a finding.
OUT="$(g '[REWORK src/a.py:1 — breaks when the term is blank')"
contains "S29.34 an unclosed verdict bracket keeps the reviewer's words" \
         "breaks when the term is blank" "$OUT"
contains "S29.35 ...and is judged on what it actually said" "src/a.py:1" "$OUT"

# --- two requirements, one identical criterion line -------------------------
# Ids are content-addressed, so one sentence written under two **REQ-###**
# headers is ONE id. read_criteria() used a plain dict assignment, so the last
# header won: three bullets became two criteria, REQ-001's copy vanished, and
# the arithmetic then balanced perfectly against a contract that had quietly
# got shorter — "every criterion claimed exactly once, nothing invented", exit
# 0, while a requirement held a criterion no task owned and nothing would test.
# The drop happened upstream of the sums, so the gate could not see it.
#
# These two were written as a TRIPWIRE pinning the broken behaviour, on the
# understanding that fixing it would break them. It did. They now pin the
# refusal, which is the behaviour worth keeping.
{ printf -- '**REQ-001** WHEN a doc is stored THE SYSTEM SHALL return an id\n'
  printf -- '- storing returns a non-empty string\n'
  printf -- '- the operation is idempotent\n'
  printf -- '**REQ-002** WHEN a doc is deleted THE SYSTEM SHALL remove it\n'
  printf -- '- the operation is idempotent\n'; } > review/criteria-dup.md

exits "S29.27 a criterion shared by two requirements is refused, not merged" 1 \
      python3 scripts/list-criteria.py dup
DUP_OUT="$(python3 scripts/list-criteria.py dup 2>&1)"
contains "S29.28 ...naming both requirements that claim it" \
         "appears under both REQ-001 and REQ-002" "$DUP_OUT"
lacks    "S29.29 ...and not as a stack trace" "Traceback" "$DUP_OUT"

# The gate itself must refuse too, not just the lister — otherwise a split
# could be checked against a contract the lister had already rejected.
mkdir -p tasks/dup
printf -- '---\nstory: dup\nclaims: [REQ-001]\ncriteria: [cb41e3c3]\n---\nw\n' \
  > tasks/dup/0002-b.md
exits "S29.30 check-decomp refuses a colliding contract outright" 1 \
      python3 scripts/check-decomp.py dup
GATE_OUT="$(python3 scripts/check-decomp.py dup 2>&1)"
contains "S29.31 ...saying the file cannot be read as a contract" \
         "cannot be read as a contract" "$GATE_OUT"

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
