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

summary
