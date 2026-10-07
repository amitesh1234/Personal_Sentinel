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

# --- 2. every requirement has acceptance criteria -------------------------
# Gate 6 demands an acceptance test per claimed REQ. A requirement with no
# criteria gives QA nothing to write one FROM, so it either guesses or stops.
for r in $REQS; do
  n=$(awk -v req="**$r**" '
    index($0, req) { on = 1; next }
    on && /^\*\*REQ-/ { exit }
    on && /^- / { c++ }
    END { print c + 0 }' "$REQFILE")
  if [ "$n" -eq 0 ]; then
    err "$r has no acceptance criteria — QA would have to invent them"
  else
    ok "$r: $n criteria"
  fi
done

# --- 3. a criterion must name something observable ------------------------
# "is fast", "is robust", "works well" cannot be failed, so a test written from
# them passes by construction and gate 6 then counts it as coverage.
VAGUE='^- *(it )?(is |should be |must be )?(fast|robust|correct|good|clean|reliable|efficient|performant|intuitive|simple)\.?$'
while IFS= read -r c; do
  [ -n "$c" ] || continue
  printf '%s\n' "$c" | grep -qiE "$VAGUE" &&
    err "criterion names no observable: ${c# - }"
done <<< "$(grep -E '^- ' "$REQFILE")"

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

# --- 6. a criterion must not name code that is not there yet --------------
# CARD-0005 shipped a criterion about `search()` onto a branch cut before
# search.py existed. Neither agent could test it and both escalated — the
# worker twice. Backticked identifiers are checked against the branch the work
# will actually run on, which is the only place it matters.
REF="${BRANCH:-HEAD}"
MISSING=""

# Candidates: every word in a criterion that could name code. Backticked or
# bare — RAG-5's criterion said "search no longer returns chunks" in plain
# prose, with no backticks, and a check that only read `identifier()` sailed
# past it.
#
# A word counts as a code reference ONLY if this repository defines it
# somewhere — on any branch — and not on the branch the work will run on. That
# is what makes it precise: "search", "document" and "chunks" are ordinary
# English until the repo turns one of them into a `def`, and then the absence
# of it HERE is exactly the RAG-5 failure. No wordlist, no guessing.
# git grep has no -s. It was there out of habit from grep(1), and it made every
# symbol check exit 129 straight into /dev/null and answer "not found" — so the
# whole check silently always passed. Found by testing it against the branch
# point of a run it should have caught.
CANDS=$(grep -E '^- ' "$REQFILE" \
        | tr -c 'A-Za-z0-9_' '\n' \
        | grep -E '^[a-z][a-z0-9_]{3,}$' | sort -u)
for sym in $CANDS; do
  git grep -qE "^[[:space:]]*(def|class) +${sym}\b" "$REF" -- 'src/*.py' 2>/dev/null && continue
  # Against the TRUNK, not "any ref": the trunk is where finished work
  # lands, so a symbol on it and not here means a branch simply behind.
    # This said `main`, hardcoded. Once TRUNK exists that is no longer true:
    # a story merged to the trunk and not shipped is finished work this check
    # could not see. TRUNK defaults to main, so older projects are unchanged.
    # `git grep --all`
  # is not that — it means --all-match — and was failing silently into 2>/dev/null.
  if git grep -qE "^[[:space:]]*(def|class) +${sym}\b" "$TRUNK" -- 'src/*.py' 2>/dev/null; then
    MISSING="$MISSING $sym"
  fi
  # NOTE: a name that exists on NO branch is not flagged here, deliberately.
  # Most words in a criterion are English, and demanding that every one resolve
  # to code would refuse every story that describes something not built yet —
  # which is most of them. The product agent found this hole itself and said so
  # plainly: "this is NOT the usual unmerged case; the code exists on no branch
  # at all, so check-intake will pass this story while the work is unbuildable."
  # That judgement is qa-lead's, and it made exactly that call: four
  # [UNREACHABLE] findings on a story this script had passed.
done
if [ -n "$MISSING" ]; then
  err "criteria name code this repo HAS, but not on $REF:$MISSING"
  echo "        Either the story defining it is unmerged — catch this branch up" >&2
  echo "        with $TRUNK — or this requirement is ahead of the code." >&2
else
  ok "every code name in a criterion exists on $REF"
fi

echo
if [ "$ERRS" -gt 0 ]; then
  echo "FAIL: $STORY is not ready for work — $ERRS problem(s)" >&2
  exit 1
fi
echo "PASS — $STORY is answerable"
