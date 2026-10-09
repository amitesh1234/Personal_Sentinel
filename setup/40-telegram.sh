#!/usr/bin/env bash
# ============================================================================
#  setup/40-telegram.sh — install the bot token and start the poller.
#
#  Usage: 40-telegram.sh <bot-token> <chat-id> <your-telegram-user-id>
#
#  Deterministic. Writes ONE file, mode 0600, owned by the user that runs the
#  bot. No network call here: the token is not validated by spending it, so a
#  typo surfaces on the first poll rather than in a log nobody reads.
# ============================================================================
set -euo pipefail

# A TOKEN ON A COMMAND LINE LEAKS THREE WAYS.
#
# It lands in shell history, it is visible in `ps` to every user on the box for
# as long as this runs, and — the one that actually bit — it ends up in the
# transcript of any session where someone runs this so an assistant can read the
# error. A bot token is a bearer credential for a bot that can drive this
# factory, so none of those are acceptable.
#
# So: pass `-` as the token and it is read from the terminal with no echo, or
# piped in. The three-argument form still works, because an existing runbook
# that uses it should not break, but it now says what it costs.
#
#   interactive:  sudo setup/40-telegram.sh - <chat-id> <your-user-id>
#   piped:        printf %s "$TOKEN" | sudo setup/40-telegram.sh - <chat> <user>
#
if [ "${1:-}" = "-" ]; then
  shift
  CHAT="${1:?need the group chat id, e.g. -1001234567890}"
  USERS="${2:?need your numeric Telegram user id}"
  if [ -t 0 ]; then
    printf 'bot token (not echoed): ' >&2
    IFS= read -rs TOKEN < /dev/tty || true
    printf '\n' >&2
  else
    # `|| true` because a token piped without a trailing newline — which is the
    # correct way to pipe a secret, since printf %s adds nothing — makes `read`
    # hit EOF, set the variable, AND return 1. Under `set -e` that killed the
    # script after it had already read the token successfully: no output, no
    # file, no error. The emptiness check below is the real guard.
    IFS= read -r TOKEN || true
  fi
  [ -n "${TOKEN:-}" ] || { echo "no token on stdin" >&2; exit 1; }
else
  TOKEN="${1:?usage: 40-telegram.sh <bot-token>|- <chat-id> <your-user-id>
       pass - for the token to be read without echo, keeping it out of
       shell history, out of ps, and out of any session transcript}"
  CHAT="${2:?need the group chat id, e.g. -1001234567890}"
  USERS="${3:?need your numeric Telegram user id}"
  echo "  note: the token was passed on the command line, so it is in your" >&2
  echo "        shell history. 'sudo setup/40-telegram.sh - <chat> <user>'" >&2
  echo "        reads it without echo instead." >&2
fi

case "$TOKEN" in
  *:*) ;;
  *) echo "that does not look like a bot token (expected <digits>:<letters>)" >&2; exit 1 ;;
esac

# WHOSE HOME, AND WHY IT MATTERS.
#
# The bot reads Path.home()/.config/factory/telegram.env, so this file must land
# in the home of the user that RUNS the bot — and that user is `product`,
# because /answer writes answers/ and /newstory writes inbox/, both
# product-owned.
#
# Run under plain `sudo` and $HOME is /root, so the config lands somewhere the
# bot will never look and somewhere nobody but root can even read to find out.
# That happened; it cost a round of "the file is not there" when it was.
#
#   sudo -u product setup/40-telegram.sh - <chat-id> <your-user-id>
#
if [ "$(id -un)" = "root" ] && [ "${HOME:-}" = "/root" ]; then
  echo "refusing to write the bot config into /root." >&2
  echo "  The bot runs as 'product' and reads \$HOME/.config/factory/telegram.env," >&2
  echo "  so a config in /root is one the bot never reads. Run instead:" >&2
  echo "    sudo -u product setup/40-telegram.sh - <chat-id> <your-user-id>" >&2
  echo "  Pass FACTORY_ALLOW_ROOT_CONF=1 if you really mean root." >&2
  [ -n "${FACTORY_ALLOW_ROOT_CONF:-}" ] || exit 1
fi

DIR="$HOME/.config/factory"
mkdir -p "$DIR"; chmod 700 "$DIR"
umask 077
cat > "$DIR/telegram.env" <<CONF
# Telegram. Mode 0600 — lib/notify.sh and factory.telegram both refuse to read
# this file if it is group- or world-readable.
TELEGRAM_TOKEN="$TOKEN"
TELEGRAM_CHAT_ID="$CHAT"
# Who may drive the factory from chat. A bot is reachable by anyone who learns
# its name; this list is the door. Comma-separated numeric user ids.
TELEGRAM_ALLOWED_USERS="$USERS"
CONF
chmod 600 "$DIR/telegram.env"
echo "  wrote $DIR/telegram.env (0600)"
echo "  start the bot with:  PYTHONPATH=src python3 -m factory.telegram"
