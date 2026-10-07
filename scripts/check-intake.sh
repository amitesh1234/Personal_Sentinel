#!/usr/bin/env bash
# ============================================================================
#  check-intake.sh — the gate on a story, before any agent runs.
#
#  Usage: check-intake.sh <story-slug> [--branch <ref>]
#
#  WHY THIS EXISTS
#  Every expensive failure this factory has had was an ambiguous or unreachable
#  REQUIREMENT, not bad code:
#
#    CARD-0002  REQ-002 never settled what happens to indentation at a chunk
#               boundary. Four attempts, two human answers.
#    CARD-0003  the requirements were written but never committed, so the
#               worker got two REQ-IDs and no text.
#    CARD-0005  REQ-010's criterion named a `search()` that did not exist on
#               the branch. Two rounds, two escalations.
#
#  Each was detectable before a worker started, by reading files. None of it
#  needs a model, which is the point: a check that costs nothing runs every
#  time, and the ones that cost an agent-hour get skipped.
#
#  It reads the story and the tasks. It does not judge whether a requirement is
#  a GOOD idea — that is the human's, and the qa-lead's. It judges whether the
#  thing is answerable at all.
# ============================================================================
set -uo pipefail

STORY="${1:?usage: check-intake.sh <story-slug> [--branch <ref>]}"
BRANCH=""
[ "${2:-}" = "--branch" ] && BRANCH="${3:-}"

# Where finished work lands. From the project conf, defaulting to main so a
# project that never set TRUNK behaves exactly as it did before.
TRUNK="$(sed -n 's/^TRUNK=//p' ./factory.conf 2>/dev/null | head -1 | tr -d "\"'")"
TRUNK="${TRUNK:-main}"

ROOT="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
cd "$ROOT" || exit 1

REQFILE="requirements/$STORY.md"
TASKDIR="tasks/$STORY"
ERRS=0
err() { ERRS=$((ERRS + 1)); echo "  FAIL  $*" >&2; }
ok()  { echo "  ok    $*"; }

echo "── intake: $STORY ──"

[ -f "$REQFILE" ] || { echo "FAIL: no $REQFILE" >&2; exit 1; }
[ -d "$TASKDIR" ] || { echo "FAIL: no $TASKDIR/" >&2; exit 1; }

# --- 1. every requirement is EARS-shaped ----------------------------------
# "WHEN <trigger> THE SYSTEM SHALL <observable>". Not style: a requirement with
# no trigger cannot be turned into a test that runs at a moment in time, and a
# requirement with no observable cannot be failed.
REQS=$(grep -oE '^\*\*REQ-[0-9]+\*\*' "$REQFILE" | tr -d '*' | sort -u)
[ -n "$REQS" ] || err "$REQFILE defines no requirements"
for r in $REQS; do
  line=$(grep -F "**$r**" "$REQFILE" | head -1)
  case "$line" in
    *"WHEN "*"THE SYSTEM SHALL "*) ;;
    *) err "$r is not EARS-shaped (want: WHEN <trigger> THE SYSTEM SHALL <behaviour>)" ;;
  esac
  case "$line" in
    *"<trigger>"*) err "$r still carries the placeholder <trigger> — nobody filled the half that was missing" ;;
  esac
done

# --- 4. every requirement is claimed by exactly one task ------------------
# Claimed twice and two tasks both own it, so neither is the one that failed.
# Claimed never and gate 6 never asks for it: the requirement ships untested.
for r in $REQS; do
  n=$(grep -lE "^claims:.*\b$r\b" "$TASKDIR"/*.md 2>/dev/null | wc -l)
  case "$n" in
    0) err "$r is claimed by no task — it would ship with no acceptance test" ;;
    1) ok "$r claimed once" ;;
    *) err "$r is claimed by $n tasks — neither owns it when it fails" ;;
  esac
done

# --- 5. no task claims a requirement that does not exist ------------------
for f in "$TASKDIR"/*.md; do
  [ -f "$f" ] || continue
  claims=$(sed -n 's/^claims: *\[\(.*\)\]/\1/p' "$f" | head -1 | tr -d ',')
  [ -n "$claims" ] || { err "$(basename "$f") claims no requirement"; continue; }
  for c in $claims; do
    grep -qF "**$c**" "$REQFILE" || err "$(basename "$f") claims $c, which $REQFILE does not define"
  done
done


echo
if [ "$ERRS" -gt 0 ]; then
  echo "FAIL: $STORY is not ready for work — $ERRS problem(s)" >&2
  exit 1
fi
echo "PASS — $STORY is well-formed. Criteria are checked after the QA lead
       writes them: scripts/check-criteria.sh"
