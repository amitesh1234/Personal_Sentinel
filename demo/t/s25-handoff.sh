#!/usr/bin/env bash
# S25 — the hand-off contract: what reaches the journal, and with which code.
#
# Every recurring bug in this factory had one shape: an agent produced the
# right output and the harness could not receive it. QA's [READY] lost because
# it could not write outside its worktree. A worker's [CLARIFY] that reached
# only Telegram. The hand-off journal lost in every real project. A round that
# died leaving the board reading "implementing" for ever. A [STOP] that fired
# on every round because its guard guarded the notify and not the journal line.
#
# Each was found by burning a real agent run and reading the wreckage. This
# file finds them in seconds, against demo/stub/claude, with no model involved.
#
# The contract under test:
#   a question  -> exit 4, [CLARIFY] and [ASSIGN] human in the journal
#   a death     -> exit 1, [STOP] and [ASSIGN] human, and WHY in the log
#   a good round-> no [STOP] anywhere (a false stop is worse than none)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

proj() {
  local P; P=$(mktemp -d "$TMP/pXXXXXX"); rmdir "$P"
  "$ROOT/setup/scaffold.sh" "$P" --type python >/dev/null
  cp "$ROOT/checks.sh" "$ROOT/ralph.sh" "$P/"
  mkdir -p "$P/scripts" "$P/lib" "$P/.agents/roles" "$P/answers" "$P/review"
  cp "$ROOT"/scripts/lib.sh "$ROOT"/scripts/check-okf-freshness.sh \
     "$ROOT"/scripts/check-doc-budgets.sh "$ROOT"/scripts/status-lint.sh \
     "$ROOT"/scripts/check-handover.sh "$ROOT"/scripts/handover.sh "$P/scripts/"
  cp "$ROOT/.agents/roles/work.md" "$P/.agents/roles/"
  : > "$P/scripts/quarantine.txt"; : > "$P/constitution.md"
  : > "$P/CLAUDE.md"; : > "$P/knowledge/index.md"
  cat > "$P/lib/notify.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$1" "$2" "$(printf '%s' "${3:-}" | tr '\n' ' ')" >> notify.log
SH
  chmod +x "$P/lib/notify.sh"
  ( cd "$P" || exit 1
    git config user.email f@t; git config user.name f
    git add -A; git commit -q -m main
    git init -q --bare "$P.git"; git remote add origin "$P.git" ) >/dev/null 2>&1
  echo "$P"
}

break_it() { printf 'def broken(\n' > "$1/src/broken.py"; }

ralph() {  # ralph <proj> [args...]
  local P="$1"; shift
  ( cd "$P" || exit 1
    PATH="$ROOT/demo/stub:$PATH" timeout 90 ./ralph.sh CARD-0001 "$@" 2>&1 )
}

journal() { cat "$1/review/0001.md" 2>/dev/null; }
# ralph.sh names its log for whatever id it was invoked with — CARD-0001 here,
# a bare 0002 in production. Glob rather than guess.
roundlog() { cat "$1"/.ralph/*.log 2>/dev/null; }

echo "S25 · the hand-off contract"

# --- a question reaches a person -----------------------------------------
# This is the path that reached only Telegram. With no token configured the
# question existed nowhere but STATUS.md inside a worktree: the board showed
# nothing and the attention list stayed empty while the loop waited on a human
# nobody had told.
P=$(proj); break_it "$P"
out=$(STUB_ACTION=clarify ralph "$P"); rc=$?
eq       "S25.1  a [CLARIFY] exits 4, not 1 — a question is not a malfunction" 4 "$rc"
contains "S25.2  ...and the question itself is journalled" "[CLARIFY]" "$(journal "$P")"
contains "S25.3  ...and the task is handed to a human" "[ASSIGN] human" "$(journal "$P")"

# --- a death says so ------------------------------------------------------
# RAG-4 died to a dropped API response. Establishing that took a forensic read
# of the CLI's own session files, because $out was captured into a variable and
# discarded and $rc was never logged.
P=$(proj); break_it "$P"
out=$(STUB_ACTION=progress STUB_EXIT=1 ralph "$P"); rc=$?
eq       "S25.4  a dead session exits 1" 1 "$rc"
contains "S25.5  ...and leaves a [STOP] in the journal" "[STOP]" "$(journal "$P")"
contains "S25.6  ...and hands the task back, so the board stops saying 'working'" \
         "[ASSIGN] human" "$(journal "$P")"
contains "S25.7  ...and records the exit status, not just that it failed" \
         "exited 1" "$(roundlog "$P")"

# --- a hang says so -------------------------------------------------------
P=$(proj); break_it "$P"
sed -i 's/^MAX_SECONDS=.*/MAX_SECONDS=2/' "$P/factory.conf"
out=$(STUB_ACTION=hang ralph "$P"); rc=$?
eq       "S25.8  a timeout exits 1" 1 "$rc"
contains "S25.9  ...and journals why" "no response within" "$(journal "$P")"

# --- an unreadable answer says so ----------------------------------------
P=$(proj); break_it "$P"
out=$(STUB_ACTION=garbage ralph "$P"); rc=$?
contains "S25.10 unparseable output is journalled, not swallowed" \
         "[STOP]" "$(journal "$P")"

# --- THE REGRESSION: a good round must not claim it stopped ---------------
# RAG-4 passed every gate and handed to a human with "[STOP] no response within
# 14400s" and "nobody is working on this" sitting two lines above QA's verdict.
# A _journal_stop call sat above a one-liner `if`, so the guard guarded the
# notify and not the journal line. A false stop is worse than a missing one:
# the record says the opposite of what happened and a reader cannot tell it
# from a real one.
P=$(proj); break_it "$P"
out=$(STUB_ACTION=fix ralph "$P"); rc=$?
eq       "S25.11 a round that fixes the oracle exits 0" 0 "$rc"
lacks    "S25.12 ...and journals NO stop, because nothing stopped" \
         "[STOP]" "$(journal "$P")"
lacks    "S25.13 ...and does not tell a human nobody is working on it" \
         "the round stopped" "$(journal "$P")"

summary
