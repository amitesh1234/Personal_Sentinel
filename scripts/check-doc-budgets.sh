#!/usr/bin/env bash
# ============================================================================
#  GATE 9 — context budgets
#
#  Every injected token is paid on EVERY round of EVERY task, forever. A
#  CLAUDE.md that drifts to 20k costs 20k x rounds x tasks — and it literally
#  shrinks the size of task you can build.
#
#  Three parts, bounding three different things:
#    9a  per-file   800 tok   ABSOLUTE   the retrieval unit must stay cheap
#    9b  manifest  3000 tok   ratcheted  it is injected every single round
#    9c  aggregate 40000 tok  ratcheted  400 files each under 800 still blow it
#    9d  CLAUDE.md  4000 tok  ratcheted  the handbook, injected every round
#
#  9a is absolute because one task owns one file: the task that breaks it
#  fixes it. 9b/9c/9d are RATCHETED — a task fails only if IT made the number
#  worse. Pre-existing debt raises [SCOPE:P2] and lets the task through,
#  because otherwise one agent's mess halts every unrelated task until
#  somebody does a cleanup.
# ============================================================================
set -uo pipefail

LIB="$(cd "$(dirname "$0")" && pwd)/lib.sh"
# shellcheck source=scripts/lib.sh
. "$LIB"
# Operate on the current working directory — see the note in
# check-okf-freshness.sh. A gate must never relocate to its own repo.

PER_FILE_CAP=${PER_FILE_CAP:-800}
MANIFEST_CAP=${MANIFEST_CAP:-3000}
AGGREGATE_CAP=${AGGREGATE_CAP:-40000}
HANDBOOK_CAP=${HANDBOOK_CAP:-4000}

KDIR="${1:-knowledge}"
MANIFEST="$KDIR/index.md"
rc=0

# --- 9a: per-file, absolute --------------------------------------------
shopt -s nullglob globstar
for f in "$KDIR"/**/*.md; do
  [ -f "$f" ] || continue
  [ "$f" = "$MANIFEST" ] && continue        # the manifest has its own cap, 9b
  n=$(tok "$f")
  if [ "$n" -gt "$PER_FILE_CAP" ]; then
    echo "FAIL: $f is $n tok, cap $PER_FILE_CAP — split this into two concepts" >&2
    rc=1
  fi
done
[ "$rc" -eq 0 ] && echo "  ok   9a per-file ≤ ${PER_FILE_CAP} tok"

# --- base ref for the ratchets -----------------------------------------
# base_ref() hardcodes main and fails loudly if it cannot be resolved in a
# repo that has commits. A repo with no commits yet has nothing to ratchet
# against, so 9b/9c/9d are skipped there — 9a above still applied.
if ! BASE=$(base_ref); then
  echo "  (no commits yet — 9b/9c/9d ratchets skipped; 9a still enforced)"
  exit "$rc"
fi

# --- 9b: the manifest, ratcheted ---------------------------------------
# Per-file caps say nothing about the sum of the manifest's lines. Observed
# in testing elsewhere: 401 concepts, every file inside 9a, produced a
# 9,871-token manifest — ~10k paid every round, invisible until 9b caught it.
ratchet "9b manifest" "$MANIFEST" "$MANIFEST_CAP" "$BASE" || rc=1

# --- 9d: the handbook, ratcheted ---------------------------------------
ratchet "9d CLAUDE.md" "CLAUDE.md" "$HANDBOOK_CAP" "$BASE" || rc=1

# --- 9c: the aggregate, ratcheted --------------------------------------
# The number that actually matters: everything injected before any work
# starts. Absent files count as 0 — platform.md is a factory-repo file and
# legitimately does not exist in a product repo.
agg=0
for f in "$MANIFEST" CLAUDE.md platform.md constitution.md; do
  agg=$(( agg + $(tok "$f") ))
done

if [ "$agg" -le "$AGGREGATE_CAP" ]; then
  echo "  ok   9c aggregate: $agg/$AGGREGATE_CAP tok"
else
  prev=0
  for f in "$MANIFEST" CLAUDE.md platform.md constitution.md; do
    prev=$(( prev + $(git show "$BASE:$f" 2>/dev/null | tok_stdin) ))
  done
  if [ "$agg" -gt "$prev" ]; then
    echo "FAIL: 9c aggregate $prev → $agg tok, cap $AGGREGATE_CAP. This task made it worse." >&2
    rc=1
  else
    warn "9c aggregate is $agg/$AGGREGATE_CAP tok (pre-existing, not worsened by this task)"
  fi
fi

exit "$rc"
