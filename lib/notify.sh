#!/usr/bin/env bash
# ============================================================================
#  lib/notify.sh — one-way Telegram notifier.
#
#  Usage: notify.sh <card-id> <reason> [excerpt-file-or-string]
#  Reasons: clarify · stalled · failed · timeout · too-big · pr · waiting · ready
#
#  ralph.sh calls this on EVERY exit path, always as `notify ... || true`.
#  A broken notifier must never swallow a card failure, so: it is a child
#  process (never sourced), every diagnostic goes to stderr, the network call
#  is time-boxed, and the exit status is the caller's to discard.
#
#  The payload carries the card ID, the reason and the excerpt INLINE — the
#  clarification question, or the tail of the failing output. The point is
#  triage from a phone without opening anything.
#
#  DRY_RUN=1        print the exact payload, make no network call.
#  NOTIFY_ENV_FILE  override the secret's path (tests only).
# ============================================================================
set -uo pipefail

# shellcheck source-path=SCRIPTDIR
# shellcheck source=../scripts/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../scripts/lib.sh"

MAX_LINES=30

# Read one KEY=value out of the secret file WITHOUT sourcing it: a config file
# that gets executed is a config file that can run anything.
conf() {          # conf <file> <key>
  sed -nE "s/^[[:space:]]*(export[[:space:]]+)?$2=[\"']?([^\"']*)[\"']?[[:space:]]*$/\2/p" "$1" | tail -n 1
}

# Telegram MarkdownV2 reserves 18 characters plus the backslash. One pass, so
# the backslashes this inserts are not themselves re-escaped.
esc() { sed -e 's/[]\[_*()~`>#+=|{}.!-]/\\&/g'; }

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  fail "notify: usage: notify.sh <card-id> <reason> [excerpt-file-or-string]"
fi
card="$1"; reason="$2"; src="${3:-}"

case "$reason" in
  clarify) subject="CLARIFY — a question is blocking the card" ;;
  stalled) subject="STALLED — two rounds with no progress" ;;
  failed)  subject="FAILED — checks still red at the iteration cap" ;;
  timeout) subject="TIMEOUT — the wall clock cap was reached" ;;
  too-big) subject="TOO BIG — split this card" ;;
  pr)      subject="PR OPEN — ready for review" ;;
    # The spec stage speaks the office's own vocabulary — docs/OFFICE-STATES.md
    # has `waiting` and `ready` as first-class states — and product.sh used both
    # before they existed here. notify failed closed and printed a warning that
    # nobody reads, so product raised nine questions and sent no message at all.
    waiting) subject="WAITING — product has questions for you" ;;
    ready)   subject="READY — nothing to ask, the ask is clear" ;;
  *) fail "notify: unknown reason '$reason' (clarify stalled failed timeout too-big pr waiting ready)" ;;
esac

# ---------------------------------------------------------------------------
#  Who is the assignee?
#
#  Every reason above is a true statement about the factory, and for a while
#  every one of them was sent. The owner got 46 messages in a night, of which
#  the number that genuinely needed a person was small enough to count on one
#  hand -- and those were indistinguishable from the rest. A channel that
#  reports everything reports nothing.
#
#  The gate is not "is this important". Importance is a judgement and it
#  drifts. It is the question the board already asks: AFTER this event, whose
#  desk is the work on? A person: send. An agent -- a tech lead who will rule
#  on it, product who will answer it, a worker who will fix the red checks --
#  the factory has somewhere to route it and the owner is not interrupted.
#
#  The chain is worker -> tech lead -> product -> human. Only the last rung
#  terminates here:
#    waiting  product asked and could not settle it. Nobody sits above product.
#    too-big  a split that no agent is permitted to decide.
#  Not sent: clarify / stalled / failed / timeout, each some agent's next move,
#  and pr, because the tech lead merges it (MERGE_BY in factory.conf).
#
#  SUPPRESSED IS NOT LOST -- all of it still lands in the journal and on the
#  board. FACTORY_NOTIFY_ALL=1 restores the firehose for debugging this script.
#
#  This decides ONLY whether the network call happens. The payload is composed
#  for every reason regardless: the subject map, the excerpt truncation and the
#  refusal of an unknown reason are separate invariants, each with its own case
#  in demo/t/s9-notify.sh, and gating before them silently voided all three.
# ---------------------------------------------------------------------------
case "${FACTORY_NOTIFY_ALL:-0}:$reason" in
  1:*)                 human_bound=yes ;;  # caller asked for everything
  *:waiting|*:too-big) human_bound=yes ;;  # the chain ran out of agents
  *)                   human_bound=no  ;;
esac

# The path override is honoured ONLY in dry-run. ralph.sh runs as `delivery`
# and invokes this script, so on a real send an env var would let the agent
# redirect the notifier at a config it controls. Same reasoning as the oracle
# refusing BASE_REF (audit finding B1): anything the caller can set, the
# caller can weaponise.
if [ "${DRY_RUN:-0}" = "1" ]; then
  env_file="${NOTIFY_ENV_FILE:-$HOME/.config/factory/telegram.env}"
else
  env_file="$HOME/.config/factory/telegram.env"
fi

# A world-readable secret is a leaked secret. Refuse rather than warn: the
# error is visible in the card's log, a warning would scroll past.
if [ -r "$env_file" ] && [ "${DRY_RUN:-0}" != "1" ]; then
  mode=$(stat -c '%a' "$env_file" 2>/dev/null || echo '')
  case "$mode" in
    600|400) ;;
    '') ;;
    *) fail "notify: '$env_file' is mode $mode — must be 600. chmod 600 it." ;;
  esac
fi
if [ ! -r "$env_file" ]; then
  fail "notify: cannot read the Telegram secret at '$env_file' — expected mode 0600 holding TELEGRAM_TOKEN and TELEGRAM_CHAT_ID"
fi
token=$(conf "$env_file" TELEGRAM_TOKEN)
chat=$(conf "$env_file" TELEGRAM_CHAT_ID)
# Never print $token, not even a prefix of it, on any path.
if [ -z "$token" ]; then fail "notify: no TELEGRAM_TOKEN in '$env_file'"; fi
if [ -z "$chat" ];  then fail "notify: no TELEGRAM_CHAT_ID in '$env_file'"; fi

# Locked to one chat. An inherited TELEGRAM_CHAT_ID may confirm the configured
# destination; it may never redirect to another one.
if [ "${TELEGRAM_CHAT_ID:-$chat}" != "$chat" ]; then
  fail "notify: refusing to send — requested chat ID '${TELEGRAM_CHAT_ID:-}' is not the configured one"
fi

tmp=$(mktemp -d) || fail "notify: cannot create a temp dir"
trap 'rm -rf "$tmp"' EXIT

if [ -f "$src" ] && [ -r "$src" ]; then
  cat -- "$src" > "$tmp/raw"
else
  printf '%s\n' "$src" > "$tmp/raw"
fi
# grep -c '' counts a final unterminated line too, and exits 1 on an empty
# file — harmless here, the substitution still yields 0.
total=$(grep -c '' "$tmp/raw")
note=""
if [ "$total" -gt "$MAX_LINES" ]; then
  note="truncated: showing the last $MAX_LINES lines of $total"
fi

{
  printf '*%s*\n' "$subject"
  printf 'card: %s\n' "$(printf '%s' "$card" | esc)"
  printf 'reason: %s\n\n' "$(printf '%s' "$reason" | esc)"
  if [ -n "$note" ]; then printf '%s\n' "$note"; fi
  tail -n "$MAX_LINES" "$tmp/raw" | esc
} > "$tmp/text"

if [ "${DRY_RUN:-0}" = "1" ]; then
  step "notify · DRY_RUN · no network call"
  if [ "$human_bound" = yes ]; then
    step "would send: yes — $reason stops on a human"
  else
    step "would send: no — $reason stays on the board"
  fi
  printf 'chat_id=%s\nparse_mode=MarkdownV2\ntext:\n' "$chat"
  cat "$tmp/text"
  exit 0
fi

# The token goes in the URL path, so it is fed through a 0600 curl config file
# rather than argv — otherwise every `ps` on the box reads the secret.
printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$token" > "$tmp/rc"
if [ "$human_bound" != yes ]; then
  printf 'notify: %s for %s stays on the board — no human decision pending\n' \
    "$reason" "$card" >&2
  exit 0
fi

if ! curl -sS --connect-timeout 5 --max-time 15 --config "$tmp/rc" \
     --data-urlencode "chat_id=$chat" \
     --data-urlencode "parse_mode=MarkdownV2" \
     --data-urlencode "text@$tmp/text" -o /dev/null; then
  fail "notify: Telegram send failed for card '$card' (reason '$reason')"
fi
