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

TOKEN="${1:?usage: 40-telegram.sh <bot-token> <chat-id> <your-user-id>}"
CHAT="${2:?need the group chat id, e.g. -1001234567890}"
USERS="${3:?need your numeric Telegram user id}"

case "$TOKEN" in
  *:*) ;;
  *) echo "that does not look like a bot token (expected <digits>:<letters>)" >&2; exit 1 ;;
esac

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
