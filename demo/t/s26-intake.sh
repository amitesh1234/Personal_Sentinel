#!/usr/bin/env bash
# S26 — the two intake gates: a story must be answerable before anyone works
#       on it. check-intake.sh judges the requirement and the task claims;
#       check-criteria.sh judges the criteria, which the QA lead writes later.
#
# Every expensive failure this factory has had was an ambiguous or unreachable
# requirement, not bad code — and each was detectable by reading files.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

proj() {               # a repo with one story, one task, one module
  local P; P=$(mktemp -d "$TMP/pXXXXXX")
  mkdir -p "$P/requirements" "$P/tasks/demo" "$P/scripts" "$P/src"
  cp "$ROOT/scripts/check-intake.sh" "$ROOT/scripts/check-criteria.sh" "$P/scripts/"
  cat > "$P/src/thing.py" <<'PY'
def existing_call():
    return 1
PY
  ( cd "$P" && git init -q && git config user.email f@t && git config user.name f \
    && git add -A && git commit -qm base && git branch -M main ) >/dev/null 2>&1
  echo "$P"
}
story() {              # story <dir> <requirement-line> <criteria...>
  local P="$1" req="$2"; shift 2
  { echo "## Requirements"; echo; echo "$req"; echo
    echo "Acceptance criteria:"; for c in "$@"; do echo "- $c"; done
  } > "$P/requirements/demo.md"
}
task() {               # task <dir> <claims>
  local P="$1"
  printf -- '---\ntask: "0001"\nstory: demo\ntitle: T\nclaims: [%s]\nfiles: [src/thing.py]\n---\n' \
    "$2" > "$P/tasks/demo/0001-t.md"
}
run()  { ( cd "$1" && ./scripts/check-intake.sh demo 2>&1 ); }
# The criteria checks moved out of check-intake when the QA lead took
# ownership of the criteria. Same assertions, second script.
crit() { ( cd "$1" && ./scripts/check-criteria.sh demo 2>&1 ); }

echo "S26 · check-intake.sh"

GOOD='**REQ-001** — WHEN a thing happens THE SYSTEM SHALL record it'

# --- the happy path -------------------------------------------------------
P=$(proj); story "$P" "$GOOD" "it records exactly one row"; task "$P" REQ-001
out=$(run "$P"); rc=$?
eq       "S26.1  a well-formed story passes" 0 "$rc"
contains "S26.2  ...and says so" "well-formed" "$out"

# --- EARS ------------------------------------------------------------------
# A requirement with no trigger cannot become a test that runs at a moment in
# time; one with no observable cannot be failed.
P=$(proj); story "$P" '**REQ-001** — the system should be nice' "it is nice"; task "$P" REQ-001
out=$(run "$P"); rc=$?
eq       "S26.3  a requirement that is not EARS-shaped fails" 1 "$rc"
contains "S26.4  ...and says what shape it wants" "EARS" "$out"

P=$(proj); story "$P" '**REQ-001** — WHEN <trigger> THE SYSTEM SHALL do it' "it is done"; task "$P" REQ-001
out=$(run "$P")
contains "S26.5  an unfilled <trigger> placeholder is caught" "placeholder" "$out"

# --- criteria, now check-criteria.sh's business ----------------------------
P=$(proj); story "$P" "$GOOD"; task "$P" REQ-001
out=$(run "$P"); rc=$?
eq       "S26.6a a requirement with no criteria PASSES intake" 0 "$rc"
out=$(crit "$P"); rc=$?
eq       "S26.6  a requirement with no criteria fails check-criteria" 1 "$rc"
contains "S26.7  ...because QA would have to invent them" "invent" "$out"

P=$(proj); story "$P" "$GOOD" "it is fast"; task "$P" REQ-001
out=$(crit "$P"); rc=$?
eq       "S26.8  a criterion naming no observable fails" 1 "$rc"

# --- claims ----------------------------------------------------------------
P=$(proj); story "$P" "$GOOD" "one row"; task "$P" REQ-002
out=$(run "$P"); rc=$?
eq       "S26.9  a task claiming a requirement that does not exist fails" 1 "$rc"

P=$(proj); story "$P" "$GOOD" "one row"; task "$P" REQ-001
cp "$P/tasks/demo/0001-t.md" "$P/tasks/demo/0002-u.md"
out=$(run "$P"); rc=$?
eq       "S26.10 a requirement claimed by two tasks fails" 1 "$rc"
contains "S26.11 ...because neither owns it when it fails" "owns it" "$out"

P=$(proj); story "$P" "$GOOD" "one row"
printf -- '---\ntask: "0001"\nstory: demo\nclaims: []\nfiles: []\n---\n' > "$P/tasks/demo/0001-t.md"
out=$(run "$P"); rc=$?
eq       "S26.12 a requirement claimed by nobody fails" 1 "$rc"

# --- THE ONE THAT COST TWO ESCALATIONS ------------------------------------
# CARD-0005's criterion named `search`, which existed on main and not on the
# branch the work ran on. Neither agent could test it; both escalated. In prose,
# not backticks — a check that only read `identifier()` sailed past it.
P=$(proj)
( cd "$P" && git checkout -q -b old && git checkout -q main \
  && printf 'def search(x):\n    return x\n' > src/search.py \
  && git add -A && git commit -qm "add search" ) >/dev/null 2>&1
story "$P" "$GOOD" "search no longer returns a deleted row"; task "$P" REQ-001
out=$( cd "$P" && ./scripts/check-criteria.sh demo --branch old 2>&1 ); rc=$?
eq       "S26.13 a criterion naming code absent from the branch fails" 1 "$rc"
contains "S26.14 ...and names the symbol" "search" "$out"
contains "S26.15 ...and says the branch may simply be behind" "unmerged" "$out"

out=$( cd "$P" && ./scripts/check-criteria.sh demo --branch main 2>&1 ); rc=$?
eq       "S26.16 ...and passes on the branch where the code IS" 0 "$rc"

# An ordinary English word that this repo does not define is not a symbol.
P=$(proj); story "$P" "$GOOD" "the document is gone and nothing is returned"; task "$P" REQ-001
out=$(run "$P"); rc=$?
eq       "S26.17 plain English in a criterion is not mistaken for code" 0 "$rc"

# --- S26.X  rule 4 knows which grain the story has reached ---------------
# check-intake requires every requirement to be claimed by exactly ONE task,
# which is right while product's coarse drafts are the decomposition. After the
# tech lead splits, the decomposition is per CRITERION -- a requirement with
# sixteen criteria is deliberately spread over sixteen tasks -- and
# check-decomp.py enforces uniqueness at that grain.
#
# So the two gates became incompatible the moment a story was split, and both
# split stories on llm-cost-tracker failed here for that reason alone:
# "REQ-012 is claimed by 11 tasks" on a decomposition check-decomp had just
# called correct. The analytics story then bounced between the split and the QA
# lead, each refusing for the other's reason, which is a deadlock neither gate
# can see.
#
# review/criteria-<story>.md exists only once the QA lead has passed, so its
# presence IS "the split now governs". This drives both sides of that.
grain() {                           # grain <with-criteria: yes|no> -> rc
  local withc="$1" P
  P=$(mktemp -d)
  mkdir -p "$P"/{requirements,tasks/s,review,scripts}
  cp "$ROOT/scripts/check-intake.sh" "$P/scripts/"; chmod +x "$P/scripts/check-intake.sh"
  cp "$ROOT/scripts/lib.sh" "$P/scripts/" 2>/dev/null || true
  printf -- '---\nstory: s\n---\n\n**REQ-001** WHEN a thing happens THE SYSTEM SHALL record it.\n' \
    > "$P/requirements/s.md"
  # TWO tasks claiming the same requirement: illegal before a split, normal after.
  printf -- '---\nstory: s\nclaims: [REQ-001]\n---\n\n# one\n\nx\n' > "$P/tasks/s/0001-one.md"
  printf -- '---\nstory: s\nclaims: [REQ-001]\n---\n\n# two\n\nx\n' > "$P/tasks/s/0002-two.md"
  [ "$withc" = yes ] && printf -- '- REQ-001 a criterion\n' > "$P/review/criteria-s.md"
  ( cd "$P" && ./scripts/check-intake.sh s >/dev/null 2>&1 ); local rc=$?
  rm -rf "$P"; return $rc
}
if grain no; then
  bad "S26.X1 two tasks per requirement is refused BEFORE the split" \
      "accepted — at draft grain two claims mean neither task owns the failure"
else
  ok "S26.X1 two tasks per requirement is refused before the split"
fi
if grain yes; then
  ok "S26.X2 and accepted after it, where check-decomp owns uniqueness"
else
  bad "S26.X2 two tasks per requirement is accepted AFTER the split" \
      "still refused — this is the deadlock: the split is correct and this gate calls it broken"
fi
# A requirement claimed by NOBODY stays an error at either grain: that half is
# about shipping something untested, which no amount of splitting makes safe.
nobody() {
  local P; P=$(mktemp -d)
  mkdir -p "$P"/{requirements,tasks/s,review,scripts}
  cp "$ROOT/scripts/check-intake.sh" "$P/scripts/"; chmod +x "$P/scripts/check-intake.sh"
  cp "$ROOT/scripts/lib.sh" "$P/scripts/" 2>/dev/null || true
  printf -- '---\nstory: s\n---\n\n**REQ-001** WHEN a thing happens THE SYSTEM SHALL record it.\n' \
    > "$P/requirements/s.md"
  printf -- '---\nstory: s\nclaims: [REQ-999]\n---\n\n# one\n\nx\n' > "$P/tasks/s/0001-one.md"
  printf -- '- REQ-001 a criterion\n' > "$P/review/criteria-s.md"
  ( cd "$P" && ./scripts/check-intake.sh s >/dev/null 2>&1 ); local rc=$?
  rm -rf "$P"; return $rc
}
if nobody; then
  bad "S26.X3 an unclaimed requirement is still refused after the split" \
      "accepted — it would ship with no acceptance test"
else
  ok "S26.X3 an unclaimed requirement is still refused after the split"
fi

summary
