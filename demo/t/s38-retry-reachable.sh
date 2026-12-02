#!/usr/bin/env bash
# S38 — the retry guard actually reaches the process it guards.
#
# WHY THIS EXISTS
# S37 asserted that exhaustion parks instead of failing, and S37 passed while
# the guard was INERT AT ALL SIX CALL SITES. Every site read:
#
#     printf '%s' "$out" | maybe_park_retry "$JOURNAL" "$ID" || true
#
# The right-hand side of a pipe runs in a subshell, so `exit 75` exited the
# SUBSHELL; the `|| true` swallowed the status; and the script fell through to
# `notify failed ... exit 1`. Exhaustion was still filed as a defect and still
# parked the work on a person — which is the whole outage S37 was written to
# prevent. scripts/lib.sh documents this precise trap about base_ref: "a guard
# that cannot reach the process it guards."
#
# S37 missed it because it grepped the FUNCTION BODY for `exit 75`. The body was
# correct. The call was not. So this suite does the one thing that catches it:
# it RUNS a role script against a stubbed model that returns the real
# authentication error, and looks at the exit code and the journal.
#
# A failure path never executed in a test is a failure path that does not work.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/demo/t/_assert.sh"

echo "S38 · the retry guard is reachable"

# A role fixture: the script under test, the library it needs, and the files it
# reads. Built from the real repo so it cannot drift from what ships.
fixture() {                         # fixture <role.sh> -> prints the dir
  local role="$1" P
  P=$(mktemp -d)
  mkdir -p "$P"/{review,spec,requirements,answers,inbox,tasks/s,lib,scripts,.agents/roles,logs/tasks}
  cp "$ROOT/factory.conf"  "$P/factory.conf"
  cp "$ROOT/lib/retry.sh"  "$P/lib/retry.sh"
  cp "$ROOT/lib/notify.sh" "$P/lib/notify.sh" 2>/dev/null || printf '#!/bin/sh\nexit 0\n' > "$P/lib/notify.sh"
  chmod +x "$P/lib/notify.sh"
  cp "$ROOT/$role" "$P/$role"; chmod +x "$P/$role"
  cp "$ROOT"/.agents/roles/*.md "$P/.agents/roles/" 2>/dev/null || true
  # A story that passes check-intake.sh, because qa-lead runs that gate BEFORE
  # it ever calls a model -- a malformed fixture exits 4 and never reaches the
  # path under test. So: a bold-marked REQ id, EARS phrasing, and exactly one
  # task claiming it.
  cp "$ROOT/scripts/check-intake.sh" "$P/scripts/check-intake.sh" 2>/dev/null || true
  chmod +x "$P/scripts/check-intake.sh" 2>/dev/null || true
  cp "$ROOT/scripts/lib.sh" "$P/scripts/lib.sh" 2>/dev/null || true
  printf -- '---\nstory: s\n---\n\n# s\n\n**REQ-001** WHEN a thing happens THE SYSTEM SHALL record it.\n' \
    > "$P/requirements/s.md"
  printf -- '---\nstory: s\nclaims: [REQ-001]\n---\n\n# do the thing\n\nBuild it.\n' \
    > "$P/tasks/s/0001-do-the-thing.md"
  printf 'the person asked for a thing\n' > "$P/inbox/s.md"
  printf '[INCOMPLETE:P2:i1:REQ-001] something is not covered\n' > "$P/review/design-s.md"
  printf '[INCOMPLETE:P2:i1:REQ-001] something is not covered\n' > "$P/spec/design-s.md"
  git -C "$P" init -q 2>/dev/null; git -C "$P" add -A 2>/dev/null
  git -C "$P" -c user.email=t@t -c user.name=t commit -qm init 2>/dev/null
  printf '%s' "$P"
}

# --- S38.1  product --revise, exhausted -> exit 75, not 1 ----------------
# This is the exact path that failed on llm-cost-tracker: product was revising
# the telemetry story, the account's OAuth had expired, and the journal recorded
# "[STOP] product exited 1 revising" followed by an escalation to a human.
P=$(fixture product.sh)
out=$( cd "$P" && STUB_ACTION=exhausted PATH="$ROOT/demo/stub:$PATH" \
       timeout 60 ./product.sh s --revise 2>&1 ); rc=$?
eq "S38.1a exhaustion exits 75 (EX_TEMPFAIL), not 1" 75 "$rc"
j="$(cat "$P/review/product-s.md" 2>/dev/null)"
contains "S38.1b it journals a retry window"            'RETRY-AFTER' "$j"
lacks    "S38.1c it does NOT assign the story to a human" 'ASSIGN] human' "$j"
lacks    "S38.1d and does not call it a failure"          '[STOP]'        "$j"
# The epoch must be in the future, or the dispatcher retries instantly forever.
at="$(grep -oE '^\[RETRY-AFTER\] [0-9]+' "$P/review/product-s.md" 2>/dev/null | awk '{print $2}' | tail -1)"
if [ -n "$at" ] && [ "$at" -gt "$(date -u +%s)" ]; then
  ok "S38.1e the window is in the future ($(( at - $(date -u +%s) ))s)"
else
  bad "S38.1e the window is in the future" "got '${at:-none}'"
fi
rm -rf "$P"

# --- S38.2  a usage limit with a stated reset is honoured ---------------
P=$(fixture product.sh)
( cd "$P" && STUB_ACTION=usage PATH="$ROOT/demo/stub:$PATH" \
  timeout 60 ./product.sh s --revise >/dev/null 2>&1 ); rc=$?
eq "S38.2a a usage limit also exits 75" 75 "$rc"
contains "S38.2b and names the reason" 'usage' "$(cat "$P/review/product-s.md" 2>/dev/null)"
rm -rf "$P"

# --- S38.3  a REAL failure still fails ---------------------------------
# The guard must not swallow everything. A model that returns garbage is a
# defect and must still stop the round and reach a person.
# STUB_ACTION=none with STUB_EXIT=1: a session that really did run and really
# did fail. Not `garbage`, which exits 0 regardless of STUB_EXIT -- that gave
# this check a pass at exit 0, i.e. it was asserting nothing at all. A test
# passing for the wrong reason is the thing this whole suite exists to catch.
P=$(fixture product.sh)
( cd "$P" && STUB_ACTION=none STUB_EXIT=1 PATH="$ROOT/demo/stub:$PATH" \
  timeout 60 ./product.sh s --revise >/dev/null 2>&1 ); rc=$?
if [ "$rc" = 0 ]; then
  bad "S38.3 a real failure still fails" \
      "exit 0 — the stub did not actually fail, so this asserts nothing"
elif [ "$rc" = 75 ]; then
  bad "S38.3 a real failure is not parked as a retry" \
      "exit 75 on garbage output — everything now looks retryable, so a broken task loops forever"
else
  ok "S38.3 a real failure still fails (exit $rc), it is not parked"
fi
rm -rf "$P"

# --- S38.4  qa-lead, same contract -------------------------------------
P=$(fixture qa-lead.sh)
qout=$( cd "$P" && STUB_ACTION=exhausted PATH="$ROOT/demo/stub:$PATH" \
        timeout 60 ./qa-lead.sh s 2>&1 ); rc=$?
# Exit 4 here means check-intake refused the FIXTURE, not that the guard is
# broken -- qa-lead runs that gate before it calls a model. Say which, rather
# than reporting a fixture problem as a code problem.
if [ "$rc" = 4 ] && printf '%s' "$qout" | grep -q 'check-intake'; then
  bad "S38.4a qa-lead exits 75 on exhaustion" \
      "the fixture story was refused by check-intake, so the model was never called — fix the fixture, this proves nothing either way"
else
  eq "S38.4a qa-lead exits 75 on exhaustion" 75 "$rc"
fi
contains "S38.4b and journals the window" 'RETRY-AFTER' \
         "$(cat "$P/review/design-s.md" 2>/dev/null)"
rm -rf "$P"

# --- S38.5  no caller pipes into a function that must exit -------------
# The structural half, so the specific bug cannot return in a new place. A
# function whose job is to exit the script cannot be on the right of a pipe.
for f in product.sh qa-lead.sh techlead.sh ralph.sh; do
  n=$(grep -cE '\| *(maybe_)?park_retry' "$ROOT/$f" 2>/dev/null); n="${n:-0}"
  if [ "$n" -eq 0 ]; then
    ok "S38.5 $f calls the park directly, never through a pipe"
  else
    bad "S38.5 $f pipes into the park function" \
        "$n site(s): the right side of a pipe is a subshell, so exit 75 cannot reach the script"
  fi
done

# And the park must take its classification as ARGUMENTS -- a stdin-reading
# version forces every caller into a pipe, which is how this happened.
rb=$(awk '/^park_retry_now\(\)/{inb=1} inb{print} inb && /^}/{exit}' "$ROOT/lib/retry.sh")
if [ -n "$rb" ]; then
  lacks "S38.6a park_retry_now does not read stdin" 't="$(cat)"' "$rb"
  contains "S38.6b it exits 75" 'exit 75' "$rb"
else
  bad "S38.6a park_retry_now exists" "not found in lib/retry.sh"
fi

summary
