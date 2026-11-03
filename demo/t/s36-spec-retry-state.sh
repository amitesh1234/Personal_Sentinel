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
sed -n '/^state_key()/,/^}/p;/^untried()/,/^}/p;/^tried()/,/^}/p' "$DS" > "$TMP/fns.sh"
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
# The design call wraps across two lines, so match the call and let S36.8
# assert what it is keyed to. A one-line literal here failed the moment the
# second state file was added -- a check coupled to formatting, not behaviour.
# Match the call itself, with no line-continuation character in the needle --
# escaping one through two layers of quoting produced a doubled backslash that
# matched nothing. S36.8 asserts what the call is keyed to.
contains "S36.5b design passes state" 'tried "$repo" design "$slug"' "$(cat "$DS")"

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

# --- S36.7  untried() clears a marker whatever state it is keyed to ------
# Three places delete a marker deliberately, to mean "this step may run again".
# They did it by filename, and the filename gained a state hash -- so after the
# keying change they deleted nothing, silently, and the step stayed retired.
# A re-enable that matches no file is the original stall one level down.
printf 'some state\n' > "$F"
tried "$R" revise s3 "$F" >/dev/null
tried "$R" revise s3 "$F" >/dev/null; eq "S36.7a keyed marker blocks" 0 "$?"
untried "$R" revise s3
tried "$R" revise s3 "$F" >/dev/null; eq "S36.7b untried re-enables a keyed step" 1 "$?"
tried "$R" harden s3 >/dev/null
untried "$R" harden s3
tried "$R" harden s3 >/dev/null; eq "S36.7c untried also clears an unkeyed marker" 1 "$?"

# No caller may still delete a marker by its bare name, except for the steps
# that are genuinely unkeyed (harden) and untried()'s own implementation.
stale=$(grep -n 'rm -f .*spec/\.tried-' "$DS" | grep -v 'tried-\$2-\$3' | grep -vc 'tried-harden')
eq "S36.7d no caller deletes a keyed marker by bare name" 0 "$stale"

# --- S36.8  no step is keyed to its OWN output ---------------------------
# design was keyed to review/design-<slug>.md -- the file qa-lead writes. Every
# judgement therefore changed its own key and became eligible again at once:
# qa-lead judged the telemetry story three times in seven minutes, unbounded,
# because the round cap counts PRODUCT's cycles and product never got a turn. A
# self-referential key is a spin, and it starves every other story in the sweep.
#
# The rule is that a step is keyed to the OTHER role's output. Product appends
# to review/product-<slug>.md; qa-lead appends to review/design-<slug>.md.
DSC="$(cat "$DS")"
contains "S36.8a design is keyed to product's journal" \
         '"$repo/requirements/$slug.md" "$repo/review/product-$slug.md"' "$DSC"
lacks    "S36.8b design is NOT keyed to its own verdict" \
         'design "$slug" \
          "$repo/requirements/$slug.md" "$repo/review/design-$slug.md"' "$DSC"
contains "S36.8c revise is keyed to qa-lead's verdict" \
         'tried "$repo" revise "$slug" "$repo/review/design-$slug.md"' "$DSC"

# The property, driven rather than asserted: writing the file a step is keyed
# AGAINST must make it eligible; writing its own output must not.
RQ="$R/requirements/s4.md"; PJ="$R/review/product-s4.md"; DV="$R/review/design-s4.md"
mkdir -p "$R/requirements"
printf 'reqs\n' > "$RQ"; printf 'journal\n' > "$PJ"; printf 'verdict\n' > "$DV"

tried "$R" design s4 "$RQ" "$PJ" >/dev/null; eq "S36.8d first judgement runs" 1 "$?"
printf 'verdict round 2\n' >> "$DV"          # qa-lead writing its OWN output
tried "$R" design s4 "$RQ" "$PJ" >/dev/null
eq "S36.8e qa-lead's own verdict does not retrigger judging" 0 "$?"
printf 'spec cycle=2\n' >> "$PJ"             # product taking a turn
tried "$R" design s4 "$RQ" "$PJ" >/dev/null
eq "S36.8f a product round earns another judgement" 1 "$?"
printf 'reqs edited\n' >> "$RQ"              # an edited requirement is new work too
tried "$R" design s4 "$RQ" "$PJ" >/dev/null
eq "S36.8g an edited requirement earns another judgement" 1 "$?"

# And the mirror: product cannot retrigger itself either.
tried "$R" revise s5 "$DV" >/dev/null; eq "S36.8h first revise runs" 1 "$?"
printf 'spec cycle=3\n' >> "$PJ"             # product writing its OWN output
tried "$R" revise s5 "$DV" >/dev/null
eq "S36.8i product's own journal does not retrigger revising" 0 "$?"

# --- S36.9  autostart's start note matches the one everything reads --------
# A task runs only once its journal carries the board's start note, so sixty
# accepted task briefs sat still waiting for sixty clicks. Autostart writes that
# note itself, bounded by MAX_CONCURRENT_TASKS.
#
# The literal is duplicated -- api.request_start writes it in Python, the spec
# lane writes it in shell -- because importing factory across a PYTHONPATH from
# a shell loop is a dependency that lane does not otherwise have. Duplication is
# fine; SILENT duplication is not. If the strings drift, dispatch.sh stops
# recognising autostarted tasks, the queue stops draining, and nothing says so:
# the exact shape of every outage in this build.
NOTE_SH=$(grep -ohE 'start requested from the board' "$DS" | head -1)
NOTE_PY=$(grep -ohE 'start requested from the board' "$ROOT/src/factory/api.py" | head -1)
NOTE_DISP=$(grep -ohE 'start requested from the board' "$ROOT/scripts/dispatch.sh" | head -1)
eq "S36.9a the spec lane writes the note the board writes" "$NOTE_PY" "$NOTE_SH"
eq "S36.9b and the note the work lane reads"               "$NOTE_PY" "$NOTE_DISP"

# It must be bounded, and bounded by something read from disk rather than a
# counter that can drift.
DSC2="$(cat "$DS")"
contains "S36.9c autostart is bounded"        'MAX_CONCURRENT_TASKS' "$DSC2"
contains "S36.9d in-flight is read from disk" 'status: merged'       "$DSC2"
# Not `contains AUTOSTART` -- that passed while the step was DEAD CODE. This
# lane never sources factory.conf; it pulls individual keys with sed. So
# ${AUTOSTART:-0} tested an environment that never had the variable, was always
# 0, and the whole step never ran. The word was present in three files and
# nothing read it, which is the defect this suite exists to catch and which the
# check itself failed to catch.
#
# So: the switch must be READ FROM THE REPO, like every other per-project key.
contains "S36.9e autostart is read from the repo's factory.conf" \
         "sed -n 's/^AUTOSTART=//p' \"\$repo/factory.conf\"" "$DSC2"
contains "S36.9e2 so is the concurrency limit" \
         "sed -n 's/^MAX_CONCURRENT_TASKS=//p' \"\$repo/factory.conf\"" "$DSC2"
lacks    "S36.9e3 and not from an environment this lane never sets" \
         '${AUTOSTART:-0}' "$DSC2"

# Drive it: the guard must be false for a repo whose conf omits the key, and
# true for one that sets it. A switch that cannot be off is not a switch.
AS_T="$TMP/conf-on"; AS_F="$TMP/conf-off"; mkdir -p "$AS_T" "$AS_F"
printf 'AUTOSTART=1\nMAX_CONCURRENT_TASKS=3\n' > "$AS_T/factory.conf"
printf 'TRUNK=main\n'                           > "$AS_F/factory.conf"
read_as() { sed -n 's/^AUTOSTART=//p' "$1/factory.conf" 2>/dev/null | head -1 | tr -d "\"'"; }
read_lim() { sed -n 's/^MAX_CONCURRENT_TASKS=//p' "$1/factory.conf" 2>/dev/null | head -1 | tr -d "\"'"; }
eq "S36.9e4 a repo that sets it reads 1"        "1" "$(read_as "$AS_T")"
eq "S36.9e5 a repo that omits it reads empty"   ""  "$(read_as "$AS_F")"
eq "S36.9e6 the limit is read too"              "3" "$(read_lim "$AS_T")"

# It must not start work on a story the QA lead has not passed.
contains "S36.9f only stories with criteria are eligible" 'review/criteria-$_story.md' "$DSC2"

# Autostart records that it was NOT a person, or the journal claims a human
# pressed Start when none did.
contains "S36.9g autostart records its own provenance" 'not by a person' "$DSC2"

# And it must not re-start a task that already has the note, or every sweep
# appends another line to the same journal forever.
contains "S36.9h a task already started is skipped" "grep -c 'start requested'" "$DSC2"

summary
