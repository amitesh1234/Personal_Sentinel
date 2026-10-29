#!/usr/bin/env bash
# S36 — the spec lane's retry marker carries the state it was tried against.
#
# WHY THIS EXISTS
# tried() keyed its marker on step+story and nothing else, so it meant "this
# step has happened once, ever". The first revise retired a story from ever
# being revised; the first judgement retired it from ever being judged. All
# three stories on llm-cost-tracker carried both markers, and the spec lane had
# silently finished with every one of them -- sweeping every twenty seconds for
# two hours, doing nothing, logging nothing, with nothing broken.
#
# That is the worst version of this factory's recurring defect. The others at
# least produced a signal nobody consumed; this one produced no signal at all.
#
# These checks are FUNCTIONAL. The two functions are extracted and exercised,
# because "the code mentions sha1sum" is not the property that matters -- the
# property is that unchanged state skips and changed state runs.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/demo/t/_assert.sh"

echo "S36 · spec retry marker is state-keyed"

DS="$ROOT/scripts/dispatch-spec.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Source ONLY the two functions. dispatch-spec.sh runs its sweep loop at the
# bottom, so sourcing the file would start a dispatcher inside the test suite.
sed -n '/^state_key()/,/^}/p;/^tried()/,/^}/p' "$DS" > "$TMP/fns.sh"
if ! grep -q '^tried()' "$TMP/fns.sh"; then
  bad "S36.0 functions extractable" "could not find tried() in $DS"
  summary; exit 1
fi
# shellcheck disable=SC1090
. "$TMP/fns.sh"
ok "S36.0 state_key() and tried() extracted"

R="$TMP/repo"; mkdir -p "$R/spec" "$R/review"
F="$R/review/design-s.md"

# --- S36.1  unchanged state skips, changed state runs --------------------
printf 'findings round 1\n' > "$F"
tried "$R" revise s "$F"; eq "S36.1a first try runs"              1 "$?"
tried "$R" revise s "$F"; eq "S36.1b unchanged state skips"        0 "$?"
printf 'findings round 2 — rewritten\n' > "$F"
tried "$R" revise s "$F"; eq "S36.1c changed state runs again"     1 "$?"
tried "$R" revise s "$F"; eq "S36.1d and then skips again"         0 "$?"

# --- S36.2  oscillation does not stall ----------------------------------
# A step that returns to an earlier state must still be eligible. Keeping every
# marker forever would make both states permanently "already tried" -- the
# original bug, reintroduced one level down.
printf 'findings round 1\n' > "$F"
tried "$R" revise s "$F"; eq "S36.2a returning to an earlier state runs" 1 "$?"
n=$(find "$R/spec" -maxdepth 1 -name '.tried-revise-s-*' | wc -l)
eq "S36.2b exactly one marker per step+story" 1 "$n"

# --- S36.3  a missing input is a state, not an error --------------------
# A story with no findings yet is not the same state as one whose findings were
# just rewritten. If absence hashed the same as empty, the very first judgement
# would be skipped.
rm -f "$F"
tried "$R" revise s "$F"; eq "S36.3a absent input is its own state" 1 "$?"
tried "$R" revise s "$F"; eq "S36.3b and is stable"                 0 "$?"
: > "$F"
tried "$R" revise s "$F"; eq "S36.3c absent differs from empty"     1 "$?"

# --- S36.4  unkeyed calls keep the old once-ever meaning ----------------
# harden and split are genuinely once-per-story. The change must not turn them
# into something that repeats.
tried "$R" harden s; eq "S36.4a unkeyed first call runs"  1 "$?"
tried "$R" harden s; eq "S36.4b unkeyed second skips"     0 "$?"

# --- S36.5  the two looping steps are actually keyed -------------------
# The functions being right is worthless if the call sites do not pass state.
# These are the two steps that must re-run: revise when qa-lead writes new
# findings, design when product rewrites the requirements.
contains "S36.5a revise is keyed to the findings" 'tried "$repo" revise "$slug" "$repo/review/design-$slug.md"' "$(cat "$DS")"
contains "S36.5b design is keyed to the requirements" 'tried "$repo" design "$slug" "$repo/requirements/$slug.md"' "$(cat "$DS")"

# --- S36.6  a failed run still does not retry --------------------------
# The guard this replaced existed to stop a failing step hammering. A failure
# leaves its inputs untouched, so the hash matches and the marker holds. Assert
# the property directly rather than trusting the reasoning.
printf 'stable\n' > "$F"
tried "$R" revise s2 "$F" >/dev/null; r1=$?
tried "$R" revise s2 "$F" >/dev/null; r2=$?
if [ "$r1" -eq 1 ] && [ "$r2" -eq 0 ]; then
  ok "S36.6 an unchanged input does not retry, however the step exited"
else
  bad "S36.6 an unchanged input does not retry" "first=$r1 second=$r2 (want 1 then 0)"
fi

summary
