#!/usr/bin/env bash
# S9 — lib/notify.sh: one-way Telegram notifier. Payload shape, truncation,
# escaping, the chat-ID lock, and the promise that a broken notifier never
# swallows the caller's exit path.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
NOTIFY="$ROOT/lib/notify.sh"

# The fake secret. Deliberately NOT digit-leading: a real bot token is
# `<digits>:<base64ish>`, which is exactly what S9.7 greps for, and a tracked
# test fixture must not look like one.
ENVF="$TMP/telegram.env"
printf 'TELEGRAM_TOKEN=fake-token-not-a-secret\nTELEGRAM_CHAT_ID=424242\n' > "$ENVF"
chmod 600 "$ENVF"

# n <args...> — notify under DRY_RUN with the fixture secret.
n() { NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 "$NOTIFY" "$@"; }

echo "S9 · lib/notify.sh"

# --- S9.1  DRY_RUN prints the payload and touches no network -----------
out=$(n 104 clarify 'Which of the two token caps wins?')
contains "S9.1a payload names the chat"   "chat_id=424242"                   "$out"
contains "S9.1b payload names the card"   "card: 104"                        "$out"
contains "S9.1c payload names the reason" "reason: clarify"                  "$out"
contains "S9.1d excerpt is inline"        "Which of the two token caps wins?" "$out"
contains "S9.1e says no call was made"    "no network call"                  "$out"

# No network call, asserted two ways.
# (a) PATH shims: if DRY_RUN short-circuits before curl/wget, neither runs.
mkdir -p "$TMP/bin"
for c in curl wget; do
  printf '#!/bin/sh\ntouch "%s/network-was-called"\nexit 0\n' "$TMP" > "$TMP/bin/$c"
  chmod +x "$TMP/bin/$c"
done
PATH="$TMP/bin:$PATH" n 104 failed 'boom' >/dev/null 2>&1
if [ -e "$TMP/network-was-called" ]; then
  bad "S9.1f DRY_RUN invokes no network command" "curl/wget shim was executed"
else
  ok "S9.1f DRY_RUN invokes no network command"
fi
# (b) the real thing, if the sandbox allows an empty net namespace.
if unshare -n true >/dev/null 2>&1; then
  exits "S9.1g DRY_RUN succeeds with no network at all" 0 \
    unshare -n env NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 "$NOTIFY" 104 failed 'boom'
else
  ok "S9.1g unshare -n unavailable in this sandbox — covered by the shims above"
fi

# --- S9.2  six reasons, six distinct subject lines ---------------------
: > "$TMP/subjects"
for r in clarify stalled failed timeout too-big pr; do
  n CARD-0104 "$r" x | grep '^\*' >> "$TMP/subjects"
done
eq "S9.2a every reason emits a subject line" 6 "$(grep -c . "$TMP/subjects")"
eq "S9.2b all six subject lines differ"      6 "$(sort -u "$TMP/subjects" | grep -c .)"
subs=$(cat "$TMP/subjects")
contains "S9.2c clarify is recognisable" "CLARIFY" "$subs"
contains "S9.2d stalled is recognisable" "STALLED" "$subs"
contains "S9.2e failed is recognisable"  "FAILED"  "$subs"
contains "S9.2f timeout is recognisable" "TIMEOUT" "$subs"
contains "S9.2g too-big is recognisable" "TOO BIG" "$subs"
contains "S9.2h pr is recognisable"      "PR OPEN" "$subs"
exits "S9.2i an unknown reason is refused" 1 env NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 "$NOTIFY" 104 nonsense x

# --- S9.3  a 200-line excerpt is truncated to 30, and it says so -------
seq -f 'line%03g' 1 200 > "$TMP/big"
out=$(n 104 failed "$TMP/big")
eq       "S9.3a excerpt cut to 30 lines" 30 "$(printf '%s\n' "$out" | grep -c '^line')"
contains "S9.3b truncation is marked"    "truncated: showing the last 30 lines of 200" "$out"
contains "S9.3c the tail is what survives" "line200" "$out"
eq       "S9.3d the head is dropped"     0 "$(printf '%s\n' "$out" | grep -c '^line170$' || true)"
# A short excerpt is passed through whole, unmarked.
seq -f 'line%03g' 1 5 > "$TMP/small"
out=$(n 104 failed "$TMP/small")
eq "S9.3e a 5-line excerpt is not truncated" 5 "$(printf '%s\n' "$out" | grep -c '^line')"
eq "S9.3f and carries no truncation marker"  0 "$(printf '%s\n' "$out" | grep -c 'truncated' || true)"

# --- S9.4  Markdown metacharacters are escaped -------------------------
out=$(n 104 failed 'a*b_c[d`e')
contains "S9.4a asterisk escaped"  'a\*b'  "$out"
contains "S9.4b underscore escaped" 'b\_c' "$out"
contains "S9.4c bracket escaped"   'c\[d'  "$out"
contains "S9.4d backtick escaped"  'd\`e'  "$out"
# The hyphen in `too-big` and in a card ID is a MarkdownV2 metacharacter too —
# unescaped, Telegram rejects the whole message with a 400.
out=$(n CARD-0104 too-big 'x')
contains "S9.4e card ID hyphen escaped" 'card: CARD\-0104' "$out"
contains "S9.4f reason hyphen escaped"  'reason: too\-big' "$out"

# --- S9.5  the chat ID is locked ---------------------------------------
exits "S9.5a a mismatched chat ID refuses to send" 1 \
  env NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 TELEGRAM_CHAT_ID=999999 "$NOTIFY" 104 pr x
err=$(env NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 TELEGRAM_CHAT_ID=999999 "$NOTIFY" 104 pr x 2>&1 >/dev/null)
contains "S9.5b and says why"                   "refusing to send" "$err"
eq       "S9.5c refusal leaks no configured ID" 0 "$(printf '%s' "$err" | grep -c '424242' || true)"
exits "S9.5d the configured chat ID is accepted" 0 \
  env NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 TELEGRAM_CHAT_ID=424242 "$NOTIFY" 104 pr x

# --- S9.6  a missing secret fails loudly and harmlessly ----------------
exits "S9.6a missing token file → nonzero" 1 \
  env NOTIFY_ENV_FILE="$TMP/absent.env" DRY_RUN=1 "$NOTIFY" 104 failed x
err=$(env NOTIFY_ENV_FILE="$TMP/absent.env" DRY_RUN=1 "$NOTIFY" 104 failed x 2>&1 >/dev/null)
contains "S9.6b clear message on stderr" "cannot read the Telegram secret" "$err"
contains "S9.6c names the path it wanted" "$TMP/absent.env" "$err"
eq "S9.6d nothing on stdout to confuse a caller" "" \
   "$(env NOTIFY_ENV_FILE="$TMP/absent.env" DRY_RUN=1 "$NOTIFY" 104 failed x 2>/dev/null)"
# The token must never appear in output, even when the file IS readable but
# something else goes wrong.
err=$(env NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 TELEGRAM_CHAT_ID=999999 "$NOTIFY" 104 pr x 2>&1)
eq "S9.6e no token value is ever echoed" 0 "$(printf '%s' "$err" | grep -c 'fake-token' || true)"
# An unreadable (as opposed to absent) file is the same failure.
printf 'TELEGRAM_TOKEN=x\n' > "$TMP/locked.env"; chmod 000 "$TMP/locked.env"
if [ "$(id -u)" -eq 0 ]; then
  ok "S9.6f unreadable token file — not assertable as root, skipped"
else
  exits "S9.6f unreadable token file → nonzero" 1 \
    env NOTIFY_ENV_FILE="$TMP/locked.env" DRY_RUN=1 "$NOTIFY" 104 failed x
fi
# The whole point: `notify ... || true` must let the caller finish its own
# exit path. A notifier that kills the card's exit path is worse than none.
out=$( { env NOTIFY_ENV_FILE="$TMP/absent.env" DRY_RUN=1 "$NOTIFY" 104 failed x || true
         echo "caller-completed-its-exit-path"; } 2>/dev/null )
contains "S9.6g caller still completes after a notify failure" "caller-completed-its-exit-path" "$out"

# --- S9.7  no secret committed -----------------------------------------
# --others so the two files this card adds are covered before they are staged;
# grepping only --cached would vacuously pass on exactly the new code.
hits=$(git -C "$ROOT" ls-files -z --cached --others --exclude-standard \
       | xargs -0 grep -clE 'TELEGRAM_TOKEN=[0-9]' 2>/dev/null | grep -c . || true)
eq "S9.7 no bot token in any tracked or staged-to-be file" 0 "$hits"

# --- S9.8  shellcheck -------------------------------------------------
# -x because both files source a helper; SC1091 fires on any sourcing script
# otherwise (demo/t/s1-lib.sh included). It is a resolution flag, not a mute.
if command -v shellcheck >/dev/null 2>&1; then
  exits "S9.8a shellcheck clean" 0 shellcheck -x "$ROOT/lib/notify.sh" "$0"
else
  ok "S9.8a shellcheck not installed — skipped"
fi
# Clean by suppression is not clean. The regex does not match its own source.
eq "S9.8b no suppression directives" 0 \
   "$(cat "$ROOT/lib/notify.sh" "$0" | grep -cE 'shellcheck[[:space:]]+disable' || true)"

# --- S9.9  only a reason with nobody above it reaches a person ---------
# The chain is worker -> tech lead -> product -> human. A message is worth
# a person's attention exactly when no agent is left to route it to. These
# cases pin the two that qualify and a sample of those that do not, so the
# channel cannot quietly become a firehose again -- the state it was in when
# it carried 46 messages in one night and buried the few that mattered.
#
# `would send:` is asserted rather than the absence of output, because the
# payload is still composed for every reason: the subject map (S9.2) and the
# truncation (S9.3) are separate invariants and must keep working whether or
# not this particular reason is routed onward.
for r in waiting too-big; do
  contains "S9.9a $r stops on a human" "would send: yes" "$(n 104 "$r" x)"
done
for r in clarify stalled failed timeout pr; do
  contains "S9.9b $r stays on the board" "would send: no" "$(n 104 "$r" x)"
done
# Suppression skips the SEND, never the payload -- otherwise S9.2/S9.3 would
# be passing on reasons nobody ever composes.
contains "S9.9c a suppressed reason still composes its subject" \
         "FAILED" "$(n 104 failed x)"
contains "S9.9d a suppressed reason still truncates" \
         "truncated: showing the last 30 lines of 200" "$(n 104 failed "$TMP/big")"
# The escape hatch, for debugging the notifier itself.
contains "S9.9e FACTORY_NOTIFY_ALL restores the firehose" "would send: yes" \
  "$(FACTORY_NOTIFY_ALL=1 NOTIFY_ENV_FILE="$ENVF" DRY_RUN=1 "$NOTIFY" 104 failed x)"
# And it is opt-in: unset must not behave as if set.
contains "S9.9f the firehose is off by default" "would send: no" "$(n 104 failed x)"

summary
