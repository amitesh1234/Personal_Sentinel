#!/usr/bin/env bash
# ============================================================================
#  lib/retry.sh — tell a session that RAN OUT from one that was WRONG.
#
#  WHY THIS EXISTS
#  Every role script treated a non-zero `claude -p` the same way: record [STOP],
#  assign the task to a human, exit. That is right for a model that produced a
#  bad diff. It is wrong for a model that never ran.
#
#  Two causes of "never ran" account for every stall observed in this factory:
#
#    OAuth session expired and could not be refreshed
#    Claude usage limit reached
#
#  Both are TIME problems. Neither is a defect in the task, neither has
#  anything a person can decide, and both resolve on their own. Treated as
#  failures they park the task on a human who has nothing to do, and the
#  factory sits still until somebody notices. Tasks 0027 and 0028 died this way
#  and the lanes then swept every fifteen seconds for four weeks, accomplishing
#  nothing, with no signal that the cause was a clock rather than the code.
#
#  So: classify, and when the cause is time, say WHEN to come back.
#
#  Exit-code contract for callers:
#    0  retryable — a wake-up epoch is on stdout
#    1  not retryable — this is a real failure, handle it as before
# ============================================================================

# How long to wait when the limit does not say. The owner asked for "an hour or
# two"; an hour is the shorter guess and costs one wasted sweep if wrong, where
# guessing too long costs real idle time.
: "${RETRY_AFTER_SECONDS:=3600}"
# A floor, so a server that says "retry in 2s" cannot turn into a hot loop, and
# a ceiling, so a malformed date cannot park a task until next year.
: "${RETRY_MIN_SECONDS:=60}"
: "${RETRY_MAX_SECONDS:=21600}"      # 6h

# retry_reason — the retryable cause in <result-json>, or empty.
#
# Matching on the MESSAGE, not the exit code. `claude -p` exits 1 for an expired
# OAuth session and 1 for a model that wrote nonsense; the exit code cannot tell
# them apart, and the message can.
retry_reason() {                    # retry_reason <<< "$result_json"
  local t
  t="$(cat)"
  # A here-string, never a pipe.
  #
  # `printf '%s' "$x" | grep -q PAT` under `set -o pipefail` returns 141 --
  # SIGPIPE -- whenever the text is big enough that the writer is still writing
  # when grep -q exits on its first match. The condition then reads as NO MATCH
  # on text that plainly matches. Demonstrated at rc=141 on a 34 KB input.
  #
  # Here that failure mode is the worst one available: a spurious no-match
  # classifies an exhausted account as a broken story, which is precisely the
  # stall this file exists to end. A here-string has no writer process, so
  # there is nothing for SIGPIPE to kill.
  if grep -qiE 'oauth session expired|failed to authenticate|not logged in|invalid api key' <<< "$t"; then
    printf 'auth'; return 0
  fi
  if grep -qiE 'usage limit|quota|credit balance|billing' <<< "$t"; then
    printf 'usage'; return 0
  fi
  if grep -qiE 'rate.?limit|\b429\b|too many requests' <<< "$t"; then
    printf 'rate'; return 0
  fi
  if grep -qiE 'overloaded|\b5[0-9]{2}\b error|internal server error|service unavailable|upstream connect' <<< "$t"; then
    printf 'transient'; return 0
  fi
  return 1
}

# retry_at — the epoch to come back at, read from the message when it says.
#
# Claude states its reset in several shapes and the point of parsing them is
# that an exact time beats a guess: "resets at 3am" means 3am, not "an hour
# from whenever this failed". When nothing is stated, fall back to the default.
#
# Every result is clamped to [RETRY_MIN, RETRY_MAX] from now, because this
# parses text written for a person and a wrong parse must not be able to park
# a task for a week or spin it every second.
retry_at() {                        # retry_at <now-epoch> <<< "$result_json"
  local now="$1" t secs="" iso epoch hh ampm mins
  t="$(cat)"

  # "retry-after: 120", "retry after 120 seconds", "wait 5 minutes"
  secs="$(printf '%s' "$t" | grep -oiE 'retry[-_ ]?after[": ]+[0-9]+' | grep -oE '[0-9]+' | head -1)"
  if [ -z "$secs" ]; then
    mins="$(printf '%s' "$t" | grep -oiE '(wait|try again in|retry in) +[0-9]+ *(minute|min)' | grep -oE '[0-9]+' | head -1)"
    [ -n "$mins" ] && secs=$((mins * 60))
  fi

  # An ISO instant: "resets at 2026-12-01T15:00:00Z"
  if [ -z "$secs" ]; then
    iso="$(printf '%s' "$t" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?Z?' | head -1)"
    if [ -n "$iso" ]; then
      epoch="$(date -u -d "$iso" +%s 2>/dev/null)" || epoch=""
      [ -n "$epoch" ] && secs=$((epoch - now))
    fi
  fi

  # A wall-clock hour: "Your limit will reset at 3am". Interpreted as the NEXT
  # occurrence of that hour, because a reset is always in the future -- "3am"
  # at 11pm means tomorrow, and reading it as today would make the wait
  # negative and the clamp would turn it into the minimum, retrying instantly
  # against a limit that has not lifted.
  if [ -z "$secs" ]; then
    hh="$(printf '%s' "$t" | grep -oiE 'reset[s]?( at|$| )[^0-9]{0,8}[0-9]{1,2} ?(am|pm)' | grep -oE '[0-9]{1,2}' | head -1)"
    ampm="$(printf '%s' "$t" | grep -oiE '[0-9]{1,2} ?(am|pm)' | grep -oiE 'am|pm' | head -1 | tr 'A-Z' 'a-z')"
    if [ -n "$hh" ] && [ -n "$ampm" ]; then
      [ "$ampm" = pm ] && [ "$hh" -lt 12 ] && hh=$((hh + 12))
      [ "$ampm" = am ] && [ "$hh" -eq 12 ] && hh=0
      epoch="$(date -u -d "today ${hh}:00" +%s 2>/dev/null)" || epoch=""
      if [ -n "$epoch" ]; then
        [ "$epoch" -le "$now" ] && epoch=$((epoch + 86400))
        secs=$((epoch - now))
      fi
    fi
  fi

  [ -n "$secs" ] || secs="$RETRY_AFTER_SECONDS"
  [ "$secs" -lt "$RETRY_MIN_SECONDS" ] && secs="$RETRY_MIN_SECONDS"
  [ "$secs" -gt "$RETRY_MAX_SECONDS" ] && secs="$RETRY_MAX_SECONDS"
  printf '%s' $((now + secs))
}

# classify_failure — the whole decision, for callers that want one call.
#
#   out="$(classify_failure "$now" <<< "$json")" && echo "retry at ${out#* }"
#
# stdout on success: "<reason> <epoch>"
classify_failure() {                # classify_failure <now-epoch> <<< "$json"
  local now="$1" t reason at
  t="$(cat)"
  reason="$(printf '%s' "$t" | retry_reason)" || return 1
  at="$(printf '%s' "$t" | retry_at "$now")"
  printf '%s %s' "$reason" "$at"
}

# maybe_park_retry — the shared role-side half of the contract.
#
# Every role script has the same shape: `claude -p` returns non-zero, record a
# [STOP], notify `failed`, exit 1. That is right for a model that produced bad
# work and wrong for one that never ran, and each role had its own copy of the
# wrong behaviour. Four copies of a decision is four places to fix it, which is
# how the work lane got this right and the spec lane did not.
#
# Called BEFORE the existing failure handling, it either exits 75 or returns and
# lets the role fail exactly as it did.
#
# Exit 75 is EX_TEMPFAIL, and the dispatchers read it as "this account cannot
# run right now" rather than "this story is broken".
# park_retry_now — journal a retry window, tell the board, and exit 75.
#
# TAKES THE CLASSIFICATION AS ARGUMENTS, and must be called DIRECTLY — never on
# the right-hand side of a pipe.
#
# The first version of this read the result JSON from stdin, which meant every
# caller wrote `printf '%s' "$out" | maybe_park_retry ... || true`. The right
# side of a pipe runs in a subshell, so `exit 75` exited the SUBSHELL and the
# `|| true` swallowed it; the script then fell through to `exit 1` and filed the
# exhaustion as a defect. The guard was present at six sites and inert at all
# six. scripts/lib.sh documents this exact trap about base_ref -- "a guard that
# cannot reach the process it guards" -- and I built another one.
#
# Classification is the part that is safe in a subshell, because it only prints.
# So the contract is: classify in `$( )`, park in the main shell.
#
#   if cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
#     park_retry_now "$JOURNAL" "$ID" "${cls%% *}" "${cls##* }"
#   fi
park_retry_now() {        # park_retry_now <journal> <id> <reason> <epoch>
  local journal="$1" id="$2" reason="$3" at="$4"
  mkdir -p "$(dirname "$journal")" 2>/dev/null || true
  printf '[RETRY-AFTER] %s :: %s — the session did not run, so there is nothing to decide\n' \
    "$at" "$reason" >> "$journal" 2>/dev/null || true
  chmod 0666 "$journal" 2>/dev/null || true
  # Board only: notify.sh reaches Telegram for `waiting` and `too-big` alone,
  # and a quota refilling is neither.
  ./lib/notify.sh "$id" retry \
    "$reason — retrying at $(date -u -d "@$at" +%H:%M) UTC, nothing needed from anyone" \
    >/dev/null 2>&1 || true
  printf '%s: %s — not a failure, retrying at %s UTC\n' \
    "$id" "$reason" "$(date -u -d "@$at" +%H:%M)" >&2
  exit 75                 # EX_TEMPFAIL — reaches the real shell, not a subshell
}

# ---- the lane half -------------------------------------------------------
#
# When an account is out of quota, NOTHING in its lane can run. Retrying story
# by story means the dispatcher hammers a refusing API every sweep: the spec
# lane did exactly that for forty minutes once, and the only reason it was
# survivable is that a refused request is cheap. It is still the wrong shape --
# it fills the log with noise that hides real messages, and it spends the new
# quota the instant it lands rather than on the oldest work.
#
# So a lane-wide stamp. One file, one epoch, checked before sweeping.
lane_cooldown_set() {     # lane_cooldown_set <repo> <epoch> <reason>
  mkdir -p "$1/spec" 2>/dev/null || true
  printf '%s %s\n' "$2" "${3:-exhausted}" > "$1/spec/.lane-retry-after" 2>/dev/null || true
  chmod 0666 "$1/spec/.lane-retry-after" 2>/dev/null || true
}

# Prints the remaining seconds while the lane is cooling, nothing when it is
# clear. A malformed or missing file reads as clear, because a lane that cannot
# parse its own stamp must keep working rather than stop forever.
lane_cooldown_left() {    # lane_cooldown_left <repo>
  local f="$1/spec/.lane-retry-after" at now
  [ -f "$f" ] || return 1
  at="$(cut -d' ' -f1 "$f" 2>/dev/null)"
  case "$at" in ''|*[!0-9]*) return 1 ;; esac
  now="$(date -u +%s)"
  [ "$now" -ge "$at" ] && { rm -f "$f" 2>/dev/null; return 1; }
  printf '%s' $((at - now))
}
