#!/usr/bin/env bash
# ============================================================================
#  archive-project.sh — take a project out of the factory, keeping a copy.
#
#  Usage: scripts/archive-project.sh <project-id> [--force]
#
#  WHY THIS IS A SCRIPT AND NOT A BUTTON
#  The board is read-only on purpose (api.py: "There is no POST, PUT or DELETE,
#  deliberately") and it is served through a public tunnel. A one-click wipe of
#  a project's whole history does not belong behind a password on a URL anyone
#  who learns it can reach.
#
#  WHY IT NEEDS TWO USERS
#  No single user can remove a project, and that is the ownership model working
#  rather than an obstacle: `requirements/`, `tasks/`, `logs/` and the root are
#  product's; `src/`, `tests/unit/`, `knowledge/`, `.git` and the tool caches
#  are delivery's. Removing it by hand means deleting as each owner in turn, and
#  forgetting one leaves a half-project the dispatchers still sweep. This does
#  both, in the right order.
#
#  IT ARCHIVES FIRST, ALWAYS. A project is a git history, a passing test suite
#  and every decision anyone recorded about it. `rm -rf` on that is not a thing
#  to offer without a copy, and the copy is cheap: 11M of real project came to
#  2.1M gzipped.
# ============================================================================
set -uo pipefail

ID="${1:?usage: archive-project.sh <project-id> [--force]}"
FORCE="${2:-}"
ROOT="${FACTORY_PROJECTS:-/home/product/.factory/projects}"
P="$ROOT/$ID"
ARCHIVE="${FACTORY_ARCHIVE:-/home/product/.factory/archive}"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -d "$P" ] || fail "no project '$ID' under $ROOT"
[ -f "$P/factory.conf" ] || fail "$P has no factory.conf — refusing to treat it as a project"

NAME="$(sed -n 's/^PROJECT_NAME=//p' "$P/factory.conf" | tr -d '"' | head -1)"
KEY="$(sed -n 's/^PROJECT_KEY=//p' "$P/factory.conf" | tr -d '"' | head -1)"

# What is about to be lost, said before anything is touched. A confirmation
# that does not tell you the size of the thing is a confirmation you learn to
# click through.
TASKS=$(find "$P/tasks" -name '*.md' 2>/dev/null | wc -l)
STORIES=$(find "$P/requirements" -maxdepth 1 -name '*.md' 2>/dev/null | wc -l)
MERGED=$(grep -rl '^status: merged' "$P/logs/tasks" 2>/dev/null | wc -l)
COMMITS=$(git -C "$P" rev-list --count HEAD 2>/dev/null || echo 0)
echo "  $ID  —  $KEY · $NAME"
echo "    $STORIES story/ies · $TASKS task(s) · $MERGED merged · $COMMITS commit(s)"

# A running agent mid-write would be archived half-done, and the dispatchers
# would keep sweeping a directory being deleted underneath them.
# Scoped to THIS project. pgrep is system-wide, so the bare form refused to
# archive a dead throwaway because a different project's worker was mid-build —
# and would refuse for as long as the factory had any work at all. An agent
# stands either in the project or in its worktree, so both are checked by
# resolving each candidate's cwd.
BUSY=""
for _pid in $(pgrep -f "ralph\.sh|qa\.sh|product\.sh|qa-lead\.sh|techlead\.sh" 2>/dev/null); do
  _cwd="$(readlink -f "/proc/$_pid/cwd" 2>/dev/null)" || continue
  case "$_cwd/" in
    "$P"/*|"${WORKTREE_ROOT:-/home/delivery/worktrees}/$ID"/*)
      BUSY="$BUSY$(ps -o pid=,args= -p "$_pid" 2>/dev/null)
" ;;
  esac
done
BUSY="${BUSY%$'\n'}"
if [ -n "$BUSY" ]; then
  echo "  an agent is running:" >&2
  printf '    %s\n' "$BUSY" >&2
  [ "$FORCE" = "--force" ] || fail "wait for it, or pass --force"
fi

if [ "$FORCE" != "--force" ]; then
  printf '  type the project id to confirm: '
  # Plain stdin. When you run this yourself stdin IS the terminal, so this
  # prompts; piped, it reads the pipe. The first version read /dev/tty to
  # survive a pipe feeding other data — which nothing here does — and
  # `[ -r /dev/tty ]` passed while opening it still failed, so the guard died
  # on an unbound variable rather than refusing. It refused anyway, by
  # accident; a guard that works by accident is one line from not working.
  TYPED=""
  IFS= read -r TYPED || true
  TYPED="${TYPED:-}"
  [ "$TYPED" = "$ID" ] || fail "that was '$TYPED', not '$ID' — nothing touched"
fi

mkdir -p "$ARCHIVE" 2>/dev/null
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
TAR="$ARCHIVE/$ID-$STAMP.tar.gz"
echo "── archiving ──"
tar -czf "$TAR" -C "$ROOT" "$ID" 2>/dev/null || fail "could not write $TAR"
# Verified before anything is deleted, not after. An archive nobody read is a
# backup nobody has.
tar -tzf "$TAR" >/dev/null 2>&1 || fail "$TAR is not readable — refusing to delete"
FILES=$(tar -tzf "$TAR" 2>/dev/null | wc -l)
echo "  $TAR  ($(du -h "$TAR" | cut -f1), $FILES files)"
grep -q "$ID/\.git/" <<<"$(tar -tzf "$TAR" 2>/dev/null | head -4000)" \
  && echo "  git history included" || echo "  NOTE: no .git in the archive"

echo "── removing ──"
# delivery's first: its paths sit INSIDE product's directories, so product
# cannot unlink them and its own rm -rf would stop at the first one.
sudo -n -u delivery rm -rf \
  "$P/src" "$P/tests" "$P/knowledge" "$P/logs" "$P/STATUS.md" "$P/.git" \
  "$P/.ralph" "$P/.board" "$P/.pytest_cache" "$P/.mypy_cache" "$P/.ruff_cache" \
  2>/dev/null
sudo -n -u product rm -rf "$P" 2>/dev/null
# And as whoever is running this, for a project the ownership split never
# reached. A project created before setup/10-ownership.sh has run is owned
# entirely by one user — acme-web is product:product throughout — and a
# scaffold made by hand belongs to whoever made it. Deleting only as product
# and delivery left those untouched, and the script then correctly reported
# failure for a project it simply had no claim on.
rm -rf "$P" 2>/dev/null

if [ -e "$P" ]; then
  echo "  what is left, and who owns it:" >&2
  find "$P" -printf '    %u %p\n' 2>/dev/null | head -10 >&2
  fail "could not remove all of $P — the archive is intact at $TAR"
fi
echo "  $ID removed"
echo
echo "  The Telegram topic is archived by the bot's next reconcile — it closes"
echo "  and renames any topic whose project is gone. Restart it or send /topics"
echo "  if you want that now rather than at the next start."
echo "  To restore:  tar -xzf $TAR -C $ROOT"
