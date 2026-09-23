#!/usr/bin/env bash
# ============================================================================
#  GATE 7 — knowledge doc freshness
#
#  A concept doc whose `timestamp:` predates the last commit touching its
#  `resource:` is stale. Stale docs fail CONFIDENTLY, which is worse than
#  absent ones: an agent reads them and proceeds on something untrue.
#
#  This turns "are the docs current" from a judgement call into an exit code.
#
#  Only `Module` docs carry a `resource:`. Term / Constraint / Decision /
#  Runbook docs describe ideas, not files, and are skipped — not failed.
# ============================================================================
set -uo pipefail

# Source the library from beside this script, but operate on the CURRENT
# working directory. Never cd to the script's own root: checks.sh already
# cds to the repo under test, and a gate that relocates to wherever its own
# copy happens to live would silently audit the wrong repository.
LIB="$(cd "$(dirname "$0")" && pwd)/lib.sh"
# shellcheck source=scripts/lib.sh
. "$LIB"

KDIR="${1:-knowledge}"
rc=0
checked=0

shopt -s nullglob globstar
for doc in "$KDIR"/**/*.md; do
  [ -f "$doc" ] || continue
  res="$(fm "$doc" resource)"

  # No resource — not tied to a file. Skip, do not fail.
  [ -n "$res" ] || continue
  # A directory-valued resource has no "last commit touching it" in any
  # useful sense; treat like no resource rather than inventing an answer.
  case "$res" in */) continue;; esac

  checked=$((checked + 1))

  if [ ! -e "$res" ]; then
    echo "FAIL: $doc names resource '$res' which does not exist" >&2
    rc=1; continue
  fi

  ts="$(fm "$doc" timestamp)"
  if [ -z "$ts" ]; then
    echo "FAIL: $doc has a resource but no timestamp" >&2
    rc=1; continue
  fi

  doc_epoch=$(date -u -d "$ts" +%s 2>/dev/null)
  if [ -z "$doc_epoch" ]; then
    # Never silently pass an unparseable timestamp — that is how a doc
    # exempts itself from the gate.
    echo "FAIL: $doc has an unparseable timestamp '$ts'" >&2
    rc=1; continue
  fi

  # --follow so a `git mv` of the resource does not look like "no history".
  # Without it a just-renamed file reports no commits and takes the pass
  # branch below — exactly the refactor case where staleness matters most.
  # --no-merges: a merge commit does not change content, but it IS the last
  # commit touching the file afterwards — so without this every knowledge doc
  # goes stale the moment its card is merged, having been fresh one second
  # earlier on the branch. Found merging CARD-0001.
  code_epoch=$(git log -1 --no-merges --follow --format=%ct -- "$res" 2>/dev/null)

  if [ -z "$code_epoch" ]; then
    echo "  skip $doc — '$res' has no commits yet"
    continue
  fi

  if [ "$doc_epoch" -lt "$code_epoch" ]; then
    echo "FAIL: $doc is stale" >&2
    echo "      doc  timestamp: $ts" >&2
    echo "      code committed: $(date -u -d "@$code_epoch" +%Y-%m-%dT%H:%M:%SZ) ($res)" >&2
    rc=1; continue
  fi

  echo "  ok   $doc"
done

[ "$checked" -gt 0 ] || echo "  (no Module docs with a resource — nothing to check)"
exit "$rc"
