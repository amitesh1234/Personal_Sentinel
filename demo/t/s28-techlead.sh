#!/usr/bin/env bash
# ============================================================================
#  s28 — the tech lead: the split is arithmetic, the review is falsifiable.
#
#  Two separate claims, both mechanical:
#    · check-decomp.py refuses any difference between the criteria the QA lead
#      wrote and the criteria the tasks claim — and does NOT catch a monolith,
#      which is why the cap exists and why that is pinned here too.
#    · a [REWORK] that cannot name a file, a line and a consequence is recorded
#      as a [PREFERENCE] and does not block. That rule has to be enforced, not
#      requested: a rule the reviewer can decline is not a rule.
# ============================================================================
set -uo pipefail
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
is() { [ "$2" = "$3" ] && ok "$1" || no "$1 (got '$2', want '$3')"; }
has() { case "$2" in *"$3"*) ok "$1";; *) no "$1 (missing '$3' in '$2')";; esac; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
cd "$D" || exit 1
mkdir -p review tasks/s scripts
cp "$ROOT"/scripts/check-decomp.py "$ROOT"/scripts/grade-review.py "$ROOT"/scripts/list-criteria.py scripts/

cat > review/criteria-s.md <<'EOF'
# Acceptance criteria — s

**REQ-001** WHEN a doc is stored THE SYSTEM SHALL return an id
- storing a document returns a non-empty string
- storing the same text twice returns two different ids
- the id survives closing and reopening the store

**REQ-002** WHEN a doc is deleted THE SYSTEM SHALL remove it
- a fetch after delete raises KeyError
- deleting an unknown id raises KeyError
EOF

ids=( $(python3 scripts/list-criteria.py s | awk '{print $1}') )
is "S28.0  five criteria get five stable ids" "${#ids[@]}" "5"

mk() { printf -- '---\nstory: s\nclaims: [REQ-001]\ncriteria: [%s]\n---\nwork\n' "$2" > "tasks/s/$1"; }
dc() { python3 scripts/check-decomp.py s "${1:-}" >/dev/null 2>&1; }

rm -f tasks/s/*.md
mk 0001-a.md "${ids[0]}, ${ids[1]}, ${ids[2]}"; mk 0002-b.md "${ids[3]}, ${ids[4]}"
dc 3; is "S28.1  a correct partition passes" "$?" "0"

rm -f tasks/s/*.md; mk 0001-a.md "${ids[0]}, ${ids[1]}"; mk 0002-b.md "${ids[3]}, ${ids[4]}"
dc 3; is "S28.2  a dropped criterion fails" "$?" "1"

rm -f tasks/s/*.md; mk 0001-a.md "${ids[0]}, ${ids[1]}, ${ids[2]}"; mk 0002-b.md "${ids[2]}, ${ids[3]}, ${ids[4]}"
dc 3; is "S28.3  a criterion claimed twice fails" "$?" "1"

rm -f tasks/s/*.md; mk 0001-a.md "${ids[0]}, ${ids[1]}, ${ids[2]}"; mk 0002-b.md "${ids[3]}, ${ids[4]}, cDEADBEE"
dc 3; is "S28.4  an invented criterion fails" "$?" "1"

rm -f tasks/s/*.md; mk 0001-a.md "${ids[0]}, ${ids[1]}, ${ids[2]}, ${ids[3]}, ${ids[4]}"; mk 0002-b.md ""
dc 9; is "S28.5  a task claiming nothing fails" "$?" "1"

rm -f tasks/s/*.md; mk 0001-a.md "${ids[0]}, ${ids[1]}, ${ids[2]}, ${ids[3]}, ${ids[4]}"
dc ""; is "S28.6  a MONOLITH passes the arithmetic — it must, or the cap is pointless" "$?" "0"
dc 4;  is "S28.7  ...and is caught by the cap" "$?" "1"

# reordering the criteria file must not renumber anything
python3 - <<'PY'
from pathlib import Path
p = Path("review/criteria-s.md"); lines = p.read_text().splitlines()
head = lines[:3]; rest = lines[3:]
p.write_text("\n".join(head + list(reversed(rest))) + "\n")
PY
ids2=( $(python3 scripts/list-criteria.py s | awk '{print $1}') )
same=$(printf '%s\n' "${ids[@]}" | sort | md5sum | cut -d' ' -f1)
now=$(printf '%s\n' "${ids2[@]}" | sort | md5sum | cut -d' ' -f1)
is "S28.8  reordering the criteria file renumbers nothing" "$same" "$now"

# --- the review verdict format --------------------------------------------
g() { printf '%s\n' "$1" | python3 scripts/grade-review.py 2>/dev/null; }
# A send-back is graded on STRUCTURE now, not on keywords: <locus> — <trigger>
# → <observable>. This assertion used to pin the keyword rule, and that rule
# could not work — `wrong`, `lost` and `broken` are ordinary adjectives, so
# "the variable name is wrong" blocked a merge while naming no defect. Same
# finding, in the shape the grader can actually check.
out=$(g '[REWORK:0010] src/rag/search.py:49 — the term has a trailing space → returns [] instead of the chunk')
has "S28.9  a REWORK naming locus, trigger and observable stands" "$out" "[REWORK:0010]"
out=$(g '[REWORK:0010] src/rag/search.py:49 — breaks when the term has a trailing space')
has "S28.9b ...and prose with no arrow does not" "$out" "[PREFERENCE]"
out=$(g '[REWORK:0010] this breaks when the term is blank')
has "S28.10 a REWORK with no file:line is downgraded" "$out" "[PREFERENCE]"
out=$(g '[REWORK:0010] src/rag/search.py:49 is not very tidy')
has "S28.11 a REWORK with no consequence is downgraded" "$out" "[PREFERENCE]"
out=$(g '[REWORK:0010] src/rag/search.py:49 is not very tidy')
has "S28.12 ...and says which part was missing" "$out" "no consequence"
out=$(g '[APPROVE] checked all three criteria against their assertions')
has "S28.13 APPROVE passes through untouched" "$out" "[APPROVE]"
# WEAK-TEST and SPLIT-WRONG used to bypass grade() entirely, so the rule was
# one word away from bypassable: identical taste blocked as two verdicts and was
# downgraded as the third. All three are graded now.
out=$(g '[WEAK-TEST:REQ-007] tests/acceptance/s/test_req_007.py — asserts the result is not None → must compare the chunk found by "ALPHA" with the one stored as "Alpha"')
has "S28.14 a WEAK-TEST naming a test file and both halves stands" "$out" "[WEAK-TEST:REQ-007]"
out=$(g '[WEAK-TEST:REQ-007] asserts not-None, never asserts case')
has "S28.14b ...and one naming no test file does not" "$out" "[PREFERENCE]"
out=$(g '[REWORK:0010] src/x.py:1 — breaks when "quoted" and \back\slashed')
has "S28.15 a verdict carrying quotes and backslashes survives" "$out" 'back\slashed'

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
