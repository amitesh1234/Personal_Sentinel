#!/usr/bin/env bash
# ============================================================================
#  up.sh — bring the factory's long-running processes back after a reboot.
#
#  Usage: ./setup/up.sh [--status]
#
#  Run as the operator (the account with NOPASSWD sudo to product and
#  delivery). Each service starts as the user that owns its files, which is
#  the whole reason this is a script and not a line in a crontab.
#
#  IDEMPOTENT. Every start is guarded by a check for the process already
#  running, so this is safe to run when you are not sure what is up — which is
#  the state you are in after a reboot.
#
#  WHY THE REDIRECT IS INSIDE THE sudo
#  `sudo -u product cmd > /tmp/ui.log` opens the log as the CALLER, and
#  /tmp/ui.log is product's from the last run: "Permission denied", nothing
#  starts, and the stale log still holds the previous run's success line. That
#  cost a round of "it says it is up and it is not". The redirect belongs to
#  the shell that runs as product, so it is inside the quoted command.
#
#  WHY NOT pkill
#  `pkill -f factory.telegram` matches the sudo wrapper invoking it, so it
#  reports "Operation not permitted" against its own process while the real
#  one keeps running. Nothing here kills anything; use --status, then a
#  targeted `kill <pid>` as the owning user.
# ============================================================================
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
PROJECTS="${FACTORY_PROJECTS:-/home/product/.factory/projects}"
PORT="${FACTORY_UI_PORT:-8137}"
CF="${CLOUDFLARED:-$HOME/.local/bin/cloudflared}"

#: One matcher per service. Deliberately specific: 'python3' would match the
#: board and the bot alike and report one of them as both.
match_ui="factory.api import serve"
match_bot="python3 -u -m factory.telegram"
match_work="bash ./scripts/dispatch.sh"
match_spec="bash ./scripts/dispatch-spec.sh"
match_tunnel="cloudflared tunnel --url http://localhost:$PORT"

# The matchers appear in the command line of the `sudo ... bash -c "..."`
# wrapper that STARTS a service as well as in the service itself, and the
# wrapper exits moments later. A bare `pgrep -f | head -1` therefore returns,
# roughly half the time, a pid that is about to stop existing — which is how
# `kill $(pgrep ...)` came to report success while the bot kept running. Skip
# anything whose own executable is a shell or sudo: those are never the
# service, only the thing that launched it.
pid_of() {
  local pid comm
  for pid in $(pgrep -f -- "$1" 2>/dev/null); do
    comm="$(cat "/proc/$pid/comm" 2>/dev/null || true)"
    # NUL-separated, so a literal '-c' argument is unambiguous — unlike a
    # substring search on the joined line, which would also match a '-c'
    # inside the command string being passed.
    args="$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null || true)"
    case "$comm" in sudo|pgrep|'') continue ;; esac
    # A shell running an inline -c string is the wrapper that launched the
    # service. A shell running a script FILE is the service: the dispatchers
    # really are bash, so excluding every bash hid them instead.
    case "$comm" in
      bash|sh) printf '%s\n' "$args" | grep -qx -- '-c' && continue ;;
    esac
    echo "$pid"; return 0
  done
  return 1
}

report() { printf '  %-12s %s\n' "$1" "$2"; }

url() {
  # The hostname is minted per run, so the old one is dead after a restart.
  # Read it back from the log rather than remembering it.
  local u
  u="$(grep -ao 'https://[a-z0-9-]*\.trycloudflare\.com' "/tmp/cf-$PORT.log" 2>/dev/null | head -1 || true)"
  if [ -n "$u" ]; then report "url" "$u"; else report "url" "(none yet)"; fi
}

status() {
  local name matcher pid
  for name in ui bot work spec tunnel; do
    matcher="match_$name"
    pid="$(pid_of "${!matcher}" || true)"
    if [ -n "$pid" ]; then report "$name" "up (pid $pid)"; else report "$name" "DOWN"; fi
  done
  url
}

# $1 user, $2 name, $3 command. The command is run by $1's own shell, with its
# own redirect — see the header.
start_as() {
  local user="$1" name="$2" cmd="$3" matcher pid
  matcher="match_$name"
  pid="$(pid_of "${!matcher}" || true)"
  if [ -n "$pid" ]; then report "$name" "already up (pid $pid)"; return 0; fi
  sudo -n -u "$user" bash -c "$cmd" >/dev/null 2>&1 || true
  sleep 2
  pid="$(pid_of "${!matcher}" || true)"
  # Checked, not assumed. A start that failed silently is the failure mode
  # this whole script exists to stop repeating.
  if [ -n "$pid" ]; then report "$name" "started (pid $pid)"; else report "$name" "FAILED to start"; fi
}

if [ "${1:-}" = "--status" ]; then status; exit 0; fi

echo "factory up — repo $REPO, projects $PROJECTS"

start_as product ui "cd $REPO && PYTHONPATH=$REPO/src FACTORY_PROJECTS=$PROJECTS \
  setsid nohup python3 -c \"
from pathlib import Path
from factory.api import serve
serve(Path('$REPO'), Path('$REPO/ui'), $PORT)\" > /tmp/ui.log 2>&1 < /dev/null &"

start_as delivery work "cd $REPO && FACTORY_PROJECTS=$PROJECTS \
  setsid nohup ./scripts/dispatch.sh > /tmp/dispatch.log 2>&1 < /dev/null &"

start_as product spec "cd $REPO && FACTORY_PROJECTS=$PROJECTS \
  setsid nohup ./scripts/dispatch-spec.sh > /tmp/dispatch-spec.log 2>&1 < /dev/null &"

start_as product bot "cd $REPO && PYTHONPATH=$REPO/src FACTORY_PROJECTS=$PROJECTS \
  setsid nohup python3 -u -m factory.telegram > /tmp/tgbot.log 2>&1 < /dev/null &"

# The tunnel runs as the operator: it owns no project files and needs none.
if [ -n "$(pid_of "$match_tunnel" || true)" ]; then
  report tunnel "already up (pid $(pid_of "$match_tunnel"))"
elif [ -x "$CF" ]; then
  setsid nohup "$CF" tunnel --url "http://localhost:$PORT" --no-autoupdate \
    > "/tmp/cf-$PORT.log" 2>&1 < /dev/null &
  # The URL appears a second or two after the connection registers.
  for _ in $(seq 1 15); do
    grep -qa 'trycloudflare\.com' "/tmp/cf-$PORT.log" 2>/dev/null && break
    sleep 2
  done
  report tunnel "started (pid $(pid_of "$match_tunnel" || echo '?'))"
else
  report tunnel "skipped — no cloudflared at $CF"
fi

echo
echo "local check:"
report "http" "$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://localhost:$PORT/" || echo 000)"
url
