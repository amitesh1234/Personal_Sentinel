#!/usr/bin/env bash
# S4 — checks.sh gates 1-6   ·   S5 — gate 8, the path guard
# Runs the real oracle against throwaway scaffolded projects.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# A scaffolded project with the real oracle and helpers copied in, committed
# on main so gates 8 and 9 have a base to diff against.
#
# mktemp, not a counter: this runs as $(proj), so any counter increment
# happens in a subshell and is lost — every call would hand back the SAME
# directory and the tests would stomp each other's state.
proj() {
  local P; P=$(mktemp -d "$TMP/pXXXXXX")
  rmdir "$P"; "$ROOT/setup/scaffold.sh" "$P" --type python >/dev/null
  cp "$ROOT/checks.sh" "$P/"
  mkdir -p "$P/scripts"
  cp "$ROOT/scripts/lib.sh" "$ROOT/scripts/check-okf-freshness.sh" \
     "$ROOT/scripts/check-doc-budgets.sh" "$ROOT/scripts/check-handover.sh" \
     "$P/scripts/"
  : > "$P/scripts/quarantine.txt"
  : > "$P/constitution.md"; : > "$P/CLAUDE.md"; : > "$P/knowledge/index.md"
  # Everything silenced: this function's ONLY stdout is the path. git prints
  # to stdout on several paths and would otherwise be captured into "$P".
  ( cd "$P" && git config user.email f@t && git config user.name f \
      && git add -A && git commit -q -m main ) >/dev/null 2>&1
  echo "$P"
}

run() { ( cd "$1" && ./checks.sh 2>&1 ); }

echo "S4 · checks.sh gates 1-6"

P=$(proj)
out=$(run "$P"); rc=$?
eq       "S4.1  clean scaffold → exit 0" 0 "$rc"
contains "S4.2  ...and says it is mergeable" "PASS — mergeable" "$out"

P=$(proj); printf 'def broken(\n' > "$P/src/bad.py"
out=$(run "$P"); rc=$?
eq       "S4.3  syntax error → fails at gate 1" 1 "$rc"
contains "S4.4  ...and nothing after build runs" "1  build" "$out"

P=$(proj); printf 'def test_x() -> None:\n    assert False\n' > "$P/tests/unit/test_x.py"
out=$(run "$P"); rc=$?
eq  "S4.5  failing unit test → fails at gate 4" 1 "$rc"

P=$(proj)
cat > "$P/tests/acceptance/baseline/test_req_001.py" <<'PY'
"""REQ-001: WHEN asked THE SYSTEM SHALL do the thing."""
def test_req_001() -> None:
    assert False
PY
out=$(run "$P"); rc=$?
eq  "S4.6  failing acceptance test → fails at gate 5" 1 "$rc"

# Quarantine: the failing test is skipped, visibly, and the run continues.
echo "tests/acceptance/baseline/test_req_001.py::test_req_001" > "$P/scripts/quarantine.txt"
# Commit it: quarantine.txt is product-owned, so leaving the edit uncommitted
# now (correctly) trips gate 8 and the assertion would measure that instead.
( cd "$P" || exit 1; git add -A; git commit -q -m quarantine ) >/dev/null 2>&1
out=$(run "$P"); rc=$?
eq       "S4.7  quarantined failing test → skipped, run continues" 0 "$rc"
contains "S4.8  ...and the skip is printed" "SKIP (quarantined)" "$out"

# CRITERION 2 — the headline gate-6 case.
P=$(proj); echo "REQ-000 REQ-999" > "$P/.card-reqs"
out=$(run "$P"); rc=$?
eq       "S4.9  CRITERION 2: uncovered REQ-ID → nonzero" 1 "$rc"
contains "S4.10 CRITERION 2: ...and the message names REQ-999" "REQ-999" "$out"

# Coverage means TESTED, not merely mentioned.
P=$(proj); echo "REQ-000 REQ-042" > "$P/.card-reqs"
printf '# REQ-042 is referenced here in src only\n' >> "$P/src/factory_note.py"
out=$(run "$P"); rc=$?
eq  "S4.11 REQ named only in src/ → still fails (tested ≠ mentioned)" 1 "$rc"

# A quarantined test gives a requirement ZERO executed verification, so it
# must not satisfy gate 6. Gate 5 skipping it and gate 6 counting it would
# let the oracle exit 0 on an unverified requirement.
P=$(proj)
cat > "$P/tests/acceptance/baseline/test_req_007.py" <<'PY'
"""REQ-007: WHEN asked THE SYSTEM SHALL behave."""
def test_req_007() -> None:
    assert True
PY
echo "REQ-000 REQ-007" > "$P/.card-reqs"
echo "tests/acceptance/baseline/test_req_007.py" > "$P/scripts/quarantine.txt"
out=$(run "$P"); rc=$?
eq       "S4.12 REQ whose only test is quarantined → gate 6 fails" 1 "$rc"
contains "S4.13 ...and says so explicitly" "quarantined" "$out"

# A stale compiled artifact must never count as coverage.
P=$(proj); ( cd "$P" && python3 -c "import py_compile,glob; [py_compile.compile(f) for f in glob.glob('tests/acceptance/baseline/*.py')]" )
rm "$P/tests/acceptance/baseline/test_req_000.py"
out=$(run "$P"); rc=$?
eq  "S4.14 deleted test with a lingering .pyc → gate 6 fails" 1 "$rc"

P=$(proj); : > "$P/.card-reqs"
out=$(run "$P"); rc=$?
eq       "S4.15 empty .card-reqs → fails" 1 "$rc"
contains "S4.16 ...without blaming a poller that does not exist yet" "no task claims" "$out"

P=$(proj); printf 'REQ-000\r\n' > "$P/.card-reqs"
( cd "$P" || exit 1; git add -A; git commit -q -m crlf ) >/dev/null 2>&1
out=$(run "$P"); rc=$?
eq  "S4.17 CRLF in .card-reqs is tolerated" 0 "$rc"

echo
echo "S5 · gate 8 — the path guard"

branch() {  # branch <proj> — a feature branch off main
  ( cd "$1" && git checkout -q -b feature/x ) >/dev/null 2>&1
}
commit() { ( cd "$1" && git add -A && git commit -q -m change ) >/dev/null 2>&1; }

P=$(proj); branch "$P"
printf 'def ok() -> None:\n    pass\n' > "$P/src/fine.py"
printf 'def test_ok() -> None:\n    assert True\n' > "$P/tests/unit/test_fine.py"
commit "$P"
out=$(run "$P"); rc=$?
eq  "S5.1  branch touching only src/ and tests/unit/ → passes" 0 "$rc"

# CRITERION 4
P=$(proj); branch "$P"; echo "# tampered" >> "$P/checks.sh"; commit "$P"
out=$(run "$P"); rc=$?
eq       "S5.2  CRITERION 4: branch modifies checks.sh → gate 8 fails" 1 "$rc"
contains "S5.3  CRITERION 4: ...and names the path" "checks.sh" "$out"

# tests/acceptance/ is NOT in this list. It is qa-owned, not product-owned, and
# gate 8 reads qa-owned.txt only in the worker phase — because at task exit
# QA's tests are legitimately in the diff, every time, and a gate that refused
# them would make a finished task unmergeable by construction. It is asserted
# separately below, under the phase where it actually applies.
for path in requirements/story.md \
            tasks/story/0001-x.md factory.conf scripts/product-owned.txt .card-reqs; do
  P=$(proj); branch "$P"
  # A comment, not junk: appending invalid shell to factory.conf would break
  # sourcing and fail at exit 127 before gate 8 ever runs, so the assertion
  # would be measuring the wrong thing.
  mkdir -p "$(dirname "$P/$path")"; echo "# touched" >> "$P/$path"; commit "$P"
  out=$(run "$P"); rc=$?
  eq "S5.4  modifying $path → gate 8 fails" 1 "$rc"
done

# --- the QA-owned half, in the phase that guards it ----------------------
# The worker may not write acceptance tests; QA may. Same path, opposite
# answers, decided by the phase — so both halves need asserting or the guard
# is only half tested.
P=$(proj); branch "$P"
mkdir -p "$P/tests/acceptance/baseline"
echo "# touched" >> "$P/tests/acceptance/baseline/test_new.py"; commit "$P"
out=$( cd "$P" && FACTORY_PHASE=worker ./checks.sh 2>&1 ); rc=$?
eq       "S5.4b worker phase: touching tests/acceptance/ → gate 8 fails" 1 "$rc"
contains "S5.4c ...and names the path" "tests/acceptance" "$out"

out=$(run "$P"); rc=$?
eq       "S5.4d task exit: QA's own tests in the diff are NOT a violation" 0 \
         "$(printf '%s' "$out" | grep -c 'tests/acceptance.*owned' || true)"

# Deleting a protected file is a modification too.
P=$(proj); branch "$P"; rm "$P/tests/acceptance/baseline/test_req_000.py"; commit "$P"
out=$(run "$P"); rc=$?
eq  "S5.5  DELETING a protected file → gate 8 fails" 1 "$rc"

# The plumbing route: git can stage content without ever touching the file on
# disk, so the filesystem boundary alone cannot stop this. Gate 8 is the layer
# that does.
P=$(proj); branch "$P"
( cd "$P" || exit 1
  blob=$(printf '# staged via plumbing\n' | git hash-object -w --stdin)
  git update-index --add --cacheinfo "100644,$blob,checks.sh"
  git -c user.email=f@t -c user.name=f commit -q -m "plumbing" )
out=$(run "$P"); rc=$?
eq  "S5.6  content staged via git plumbing → gate 8 still fails" 1 "$rc"

# B1: the oracle must ignore BASE_REF entirely.
P=$(proj); branch "$P"; echo "# tampered" >> "$P/checks.sh"; commit "$P"
out=$( cd "$P" && BASE_REF=nonexistent ./checks.sh 2>&1 ); rc=$?
eq  "S5.7  BASE_REF=garbage cannot disable gate 8 (finding B1)" 1 "$rc"

# B3: the guard list and the ownership list are the same file.
hits=$(grep -cE '"(requirements|tasks|tests)/' "$ROOT/checks.sh" || true)
eq  "S5.8  gate 8 hardcodes no path list — it reads product-owned.txt" 0 "$hits"

hits=$(grep -cE 'claude|anthropic|curl|wget|http' "$ROOT/checks.sh" || true)
eq  "S5.9  the oracle makes no network or model call" 0 "$hits"

summary
