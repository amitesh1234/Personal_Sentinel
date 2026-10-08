#!/usr/bin/env bash
# ============================================================================
#  run-machine-tests.sh — gate 12: every suite under demo/t.
#
#  A runner rather than a glob in factory.conf, so the gate can say WHICH suite
#  failed and how long the set took. `for f in demo/t/*.sh; do $f; done` inside
#  an eval reports only the last exit code, which is how a failing suite in the
#  middle would have passed the gate.
#
#  _assert.sh is a library, not a suite — it is sourced, and running it asserts
#  nothing.
# ============================================================================
set -uo pipefail

DIR="${1:-demo/t}"
[ -d "$DIR" ] || { echo "  skip no $DIR/"; exit 0; }

# RECURSION GUARD.
#
# Eight of these suites invoke checks.sh — s4-s5 copies the real one into a
# fixture, and several run it to assert what the oracle does. checks.sh now has
# a gate that runs these suites. So without this, gate 12 runs a suite that runs
# checks.sh that runs gate 12, and the only thing bounding it is the per-suite
# timeout. The set went from 114s standalone to 279s inside the oracle, and s22
# alone went from 25s to over 110s, before this existed.
#
# The guard is an exported variable rather than a lock file: a lock would
# survive a killed run and then disable the gate silently, which is the worse
# failure of the two.
if [ -n "${FACTORY_IN_MACHINE_TESTS:-}" ]; then
  echo "  skip already inside the machine tests — not recursing"
  exit 0
fi
export FACTORY_IN_MACHINE_TESTS=1

PASS=0; FAIL=0; START=$(date +%s)
FAILED=""

for t in "$DIR"/*.sh; do
  [ -f "$t" ] || continue
  case "$(basename "$t")" in _*) continue ;; esac
  if timeout 180 "$t" >/tmp/mt-$$.log 2>&1; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); FAILED="$FAILED $(basename "$t")"
    echo "  FAIL $(basename "$t")"
    # The suites print their own failures; show only those, so the gate's
    # output stays readable when one of nineteen breaks.
    sed 's/\x1b\[[0-9;]*m//g' /tmp/mt-$$.log | grep -E '^\s+FAIL' | head -6 | sed 's/^/      /'
  fi
done
rm -f /tmp/mt-$$.log

ELAPSED=$(( $(date +%s) - START ))
if [ "$FAIL" -gt 0 ]; then
  echo "  $PASS suite(s) passed, $FAIL failed in ${ELAPSED}s —$FAILED" >&2
  exit 1
fi
echo "  ok   $PASS suite(s) passed in ${ELAPSED}s"
