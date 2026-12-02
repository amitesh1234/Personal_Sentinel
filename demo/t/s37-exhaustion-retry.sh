#!/usr/bin/env bash
# S37 — a session that RAN OUT is not a session that was WRONG.
#
# WHY THIS EXISTS
# Tasks 0027 and 0028 were the first two tasks this factory ever started. Both
# died four seconds in:
#
#   Failed to authenticate: OAuth session expired and could not be refreshed
#
# Zero API calls, zero tokens. Every role script treated that exactly as it
# treats a model that wrote a failing test: record [STOP], write
# "[ASSIGN] human cycle=0 :: the round stopped; nobody is working on this",
# exit. So a clock problem with no decision in it was filed as a defect needing
# a person, and both lanes then swept every fifteen seconds for FOUR WEEKS,
# accomplishing nothing, with no signal that the cause was a token and not the
# code.
#
# The owner's words: "if the Claude session tokens finish in between, it stalls
# ... even if it is stalled, it tries in let's say an hour or 2 hours, or if
# Claude says when it's gonna try, then do it that way."
#
# These checks are FUNCTIONAL where they can be. The classifier is pure text in,
# decision out, so it is driven with the real failure JSON that caused the
# outage and with every other shape the API returns.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/demo/t/_assert.sh"

echo "S37 · exhaustion retries, it does not stall"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# shellcheck disable=SC1091
. "$ROOT/lib/retry.sh"
NOW=1800000000        # a fixed epoch: Date.now() in a test is a flaky test

# --- S37.1  the failure that actually caused the outage ------------------
REAL='{"is_error":true,"result":"Failed to authenticate: OAuth session expired and could not be refreshed","terminal_reason":"api_error"}'
if cls="$(printf '%s' "$REAL" | classify_failure "$NOW")"; then
  eq "S37.1a the real 0027 failure is classified retryable" "auth" "${cls%% *}"
  at="${cls##* }"
  if [ "$at" -gt "$NOW" ]; then
    ok "S37.1b it comes with a future wake-up time ($(( at - NOW ))s)"
  else
    bad "S37.1b it comes with a future wake-up time" "got $at, now is $NOW"
  fi
else
  bad "S37.1a the real 0027 failure is classified retryable" \
      "classify_failure refused it — this is the exact JSON that stalled the factory for four weeks"
fi

# --- S37.2  a real defect is NOT retryable ------------------------------
# The whole value is in the distinction. If everything retries, a genuinely
# broken task loops forever and never reaches a person.
for j in \
  '{"is_error":true,"result":"the worker could not make the acceptance test pass"}' \
  '{"is_error":false,"result":"done"}' \
  '{"is_error":true,"result":"check-decomp refuses the split: REQ-004 claimed twice"}'
do
  if printf '%s' "$j" | classify_failure "$NOW" >/dev/null 2>&1; then
    bad "S37.2 a real defect is not retryable" "retried: $(printf '%s' "$j" | head -c 70)"
  else
    ok "S37.2 not retryable: $(printf '%s' "$j" | grep -oE '"result":"[^"]{0,38}')"
  fi
done

# --- S37.3  every exhaustion shape the API returns ----------------------
while IFS='|' read -r want_reason want_secs json; do
  if cls="$(printf '%s' "$json" | classify_failure "$NOW")"; then
    got_r="${cls%% *}"; got_s=$(( ${cls##* } - NOW ))
    eq "S37.3 reason for '${want_reason}'" "$want_reason" "$got_r"
    if [ "$want_secs" != "any" ]; then
      eq "S37.3 wait for '${want_reason}'" "$want_secs" "$got_s"
    fi
  else
    bad "S37.3 '$want_reason' should be retryable" "not classified: $json"
  fi
done <<'CASES'
usage|3600|{"result":"Claude usage limit reached"}
rate|120|{"result":"rate_limit","retry_after":120}
rate|300|{"result":"Rate limited, try again in 5 minutes"}
transient|3600|{"result":"API Error: 529 overloaded_error"}
auth|3600|{"result":"Invalid API key"}
CASES

# --- S37.4  the wait is always bounded ----------------------------------
# This parses prose written for a person. A wrong parse must not be able to
# park a task until next year, nor spin it every second.
for j in \
  '{"result":"usage limit; resets at 2099-01-01T00:00:00Z"}' \
  '{"result":"rate limited, retry-after: 1"}' \
  '{"result":"usage limit; resets at 1999-01-01T00:00:00Z"}'
do
  cls="$(printf '%s' "$j" | classify_failure "$NOW")" || { bad "S37.4 bounded" "not classified"; continue; }
  s=$(( ${cls##* } - NOW ))
  if [ "$s" -ge 60 ] && [ "$s" -le 21600 ]; then
    ok "S37.4 wait clamped into [60s, 6h]: ${s}s"
  else
    bad "S37.4 wait clamped into [60s, 6h]" "got ${s}s from $j"
  fi
done

# --- S37.5  a parked task is NOT assigned to a human --------------------
# This is the behaviour that cost four weeks. park_retry must write a time, and
# must not write the line that puts the task on somebody's desk.
rsh="$ROOT/ralph.sh"
pr=$(awk '/^park_retry\(\)/{inb=1} inb{print} inb && /^}/{exit}' "$rsh")
if [ -n "$pr" ]; then
  ok "S37.5a ralph.sh has park_retry"
  contains "S37.5b it records a retry time"        'RETRY-AFTER'  "$pr"
  lacks    "S37.5c it does NOT assign to a human"  'ASSIGN] human' "$pr"
  contains "S37.5d it exits EX_TEMPFAIL (75)"      'exit 75'      "$pr"
else
  bad "S37.5a ralph.sh has park_retry" "no park_retry — exhaustion still files as a defect"
fi
# And the failure path must consult the classifier BEFORE stopping.
fp=$(grep -n 'classify_failure' "$rsh" | head -1 | cut -d: -f1)
sp=$(grep -n 'stop failed 1 "round' "$rsh" | head -1 | cut -d: -f1)
if [ -n "$fp" ] && [ -n "$sp" ] && [ "$fp" -lt "$sp" ]; then
  ok "S37.5e the classifier runs before the round is called a failure"
else
  bad "S37.5e the classifier runs before the round is called a failure" \
      "classify at ${fp:-none}, stop at ${sp:-none}"
fi

# --- S37.6  every role classifies, not just the worker ------------------
# The work lane got this right and the spec lane did not, because each role has
# its own copy of the same failure handling. Four copies of a decision is four
# places for it to be wrong.
for r in product.sh qa-lead.sh techlead.sh; do
  # park_retry_now, not maybe_park_retry: renamed when it stopped reading stdin,
  # because the stdin version forced every caller into a pipe and a pipe made
  # its exit unreachable. See S38.
  if [ "$(grep -c 'park_retry_now' "$ROOT/$r")" -gt 0 ]; then
    ok "S37.6 $r classifies before failing"
  else
    bad "S37.6 $r classifies before failing" \
        "a spent quota still reads as a broken story in $r"
  fi
done

# --- S37.7  the dispatcher honours the window, both ways ----------------
# Without the "not yet" half it hammers a refusing API every sweep. Without the
# "now due" half nothing ever picks the task up: it has a branch, no new answer
# and no send-back, so the queue skips it forever. That second half is the
# four-week outage.
dsp="$ROOT/scripts/dispatch.sh"
dc="$(cat "$dsp")"
contains "S37.7a the work lane reads the window"      'retry_window' "$dc"
contains "S37.7b it waits while the window is open"   'continue'     "$dc"
contains "S37.7c an elapsed window re-queues the task" '_retry_due'  "$dc"

# The marker must be the CURRENT state, not merely present: the journal is
# append-only, so presence would re-queue a long-finished task every sweep.
rw=$(awk '/^retry_window\(\)/{inb=1} inb{print} inb && /^}/{exit}' "$dsp")
contains "S37.7d only the last state-bearing line counts" 'tail -1' "$rw"

# --- S37.8  exhaustion pauses the whole LANE ----------------------------
# Quota is per account, so when one role cannot run none can. Retrying story by
# story means hammering: the spec lane did that for forty minutes once, and the
# only reason it was survivable is that a refused request is cheap.
for f in scripts/dispatch.sh scripts/dispatch-spec.sh; do
  c="$(cat "$ROOT/$f")"
  n="$(basename "$f")"
  # grep -c on the FILE, not `printf | grep -q`: that form returns 141 under
  # pipefail once the input is large enough to still be writing when grep -q
  # exits, so this check called dispatch-spec.sh (36 KB) unguarded while calling
  # dispatch.sh (34 KB) fine. The code was identical; only the size differed.
  # That is also the confirmed cause of the S35.10e failure I had recorded as
  # unknown -- see the note there.
  if [ "$(grep -c 'lane_cool "' "$ROOT/$f")" -gt 0 ] \
  && [ "$(grep -c 'lane_cooling "' "$ROOT/$f")" -gt 0 ]; then
    ok "S37.8 $n both sets and honours the lane cooldown"
  else
    bad "S37.8 $n both sets and honours the lane cooldown" \
        "set=$(grep -c 'lane_cool "' "$ROOT/$f") honour=$(grep -c 'lane_cooling "' "$ROOT/$f")"
  fi
done

# Drive the cooldown reader: cooling, elapsed, and malformed.
R="$TMP/repo"; mkdir -p "$R/spec"
printf '%s cooling\n' "$(( NOW + 600 ))" > "$R/spec/.lane-retry-after"
RETRY_NOW=$NOW
# lane_cooldown_left uses the real clock, so drive it with real offsets.
printf '%s cooling\n' "$(( $(date -u +%s) + 600 ))" > "$R/spec/.lane-retry-after"
if left="$(lane_cooldown_left "$R")"; then
  ok "S37.9a a future stamp reports time remaining (${left}s)"
else
  bad "S37.9a a future stamp reports time remaining" "reported clear"
fi
printf '%s done\n' "$(( $(date -u +%s) - 10 ))" > "$R/spec/.lane-retry-after"
if lane_cooldown_left "$R" >/dev/null; then
  bad "S37.9b an elapsed stamp reports clear" "still reported cooling"
else
  ok "S37.9b an elapsed stamp reports clear"
fi
if [ -f "$R/spec/.lane-retry-after" ]; then
  bad "S37.9c an elapsed stamp is removed" "the file survived"
else
  ok "S37.9c an elapsed stamp is removed"
fi
printf 'not-a-number oops\n' > "$R/spec/.lane-retry-after"
if lane_cooldown_left "$R" >/dev/null; then
  bad "S37.9d a malformed stamp reads as CLEAR" \
      "it reported cooling — a lane that cannot parse its own stamp must keep working, not stop forever"
else
  ok "S37.9d a malformed stamp reads as CLEAR, not as a permanent pause"
fi

# --- S37.10  a retry does not wake anybody ------------------------------
# notify.sh reaches Telegram for `waiting` and `too-big` alone. A quota
# refilling is neither, and the owner asked specifically not to be pinged for
# things nobody has to decide.
ng="$(cat "$ROOT/lib/notify.sh")"
if grep -qE '\*:waiting\|\*:too-big\) +human_bound=yes' "$ROOT/lib/notify.sh"; then
  ok "S37.10a only waiting/too-big reach a person"
else
  bad "S37.10a only waiting/too-big reach a person" "the notify gate changed shape; re-check what a retry sends"
fi
lacks "S37.10b a retry is not sent as 'waiting'" 'notify waiting' \
      "$(awk '/^park_retry\(\)/{inb=1} inb{print} inb && /^}/{exit}' "$rsh")"

# --- S37.11  what a model call cost is written down --------------------
# The owner's first reported problem was "the loop between product and QA is
# taking too many tokens per single task", and the factory could not answer that
# about itself. Every role writes its transcript with `> "$LOG"`, truncating on
# each run, so only the LAST call's cost existed on disk — and the journals,
# which ARE append-only, carried no cost at all. A story judged fourteen times
# showed the cost of judgement fourteen.
#
# You cannot manage what you cannot measure, and this factory's own product is a
# cost tracker.
if [ -f "$ROOT/lib/spend.sh" ]; then
  ok "S37.11a lib/spend.sh exists"
  # EVERY model call records, not just the convenient ones. A fixed lookback
  # window first instrumented 3 of 9, because a prompt is long enough that the
  # claude call sits fifty lines above its own rc capture.
  for f in product.sh qa-lead.sh techlead.sh; do
    calls=$(grep -n 'claude -p' "$ROOT/$f" | grep -vcE '^[0-9]+:[[:space:]]*#')
    recs=$(grep -c 'record_spend "' "$ROOT/$f")
    if [ "$recs" -ge "$calls" ]; then
      ok "S37.11b $f records all $calls model call(s)"
    else
      bad "S37.11b $f records all its model calls" \
          "$calls call(s), $recs record(s) — an unrecorded call is spend nobody can see"
    fi
  done
  # Accounting must never be able to break a build. A role that dies because a
  # cost line would not parse is strictly worse than not knowing the cost.
  # shellcheck disable=SC1091
  . "$ROOT/lib/spend.sh"
  J="$TMP/spend.md"; : > "$J"
  if printf 'not json at all' | record_spend "$J" test; then
    ok "S37.11c malformed output does not fail the caller"
  else
    bad "S37.11c malformed output does not fail the caller" \
        "record_spend returned non-zero — accounting that breaks a build gets deleted"
  fi
  eq "S37.11d and writes no partial line" 0 "$(grep -c '^\[SPEND\]' "$J")"
  # The context size must come from the CACHE fields. input_tokens alone reads
  # as single digits on a 30k prompt, which is how an accounting bug once hid
  # three orders of magnitude.
  printf '%s' '{"total_cost_usd":1.5,"num_turns":9,"duration_ms":1000,"usage":{"input_tokens":2,"output_tokens":8,"cache_creation_input_tokens":44865,"cache_read_input_tokens":1000}}' \
    | record_spend "$J" test
  contains "S37.11e the context includes the cache fields" 'context=45867' "$(cat "$J")"
  contains "S37.11f and the cost is recorded"              'cost=1.5000'  "$(cat "$J")"
else
  bad "S37.11a lib/spend.sh exists" "no spend accounting — the token question cannot be answered"
fi

summary
