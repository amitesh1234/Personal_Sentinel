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
# The whole tag, not "[CLARIFY]" — ${1#*:} used to strip to the first colon,
# eating `[CLARIFY:` and leaving a stray bracket, so the severity and REQ-ID
# were lost to every parser downstream.
contains "S25.2  ...and the question is journalled WITH its tag" \
         "[CLARIFY:P1:REQ-000]" "$(journal "$P")"
lacks    "S25.2b ...and no hand-off says cycle= with nothing after it" \
         "cycle= ::" "$(journal "$P")"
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

# --- one way out, so there is one place to get it right -------------------
# Eleven exit sites each journalled and notified on their own, and every bug in
# this factory's history was one of them forgetting half the job. The rule is
# now structural: nothing may notify-and-exit except stop() and ask().
# Within two lines, and not inside stop()/ask() or the notify() wrapper itself.
# An [ASSUME] notify deliberately does NOT exit — the loop carries on — so
# pairing a notify with the next exit anywhere would flag it wrongly.
# park_retry is the THIRD sanctioned exit, added when exhaustion stopped being
# filed as failure. It belongs here for the same reason stop() and ask() do: it
# is the single place that gets ITS kind of exit right -- journal a
# [RETRY-AFTER], notify the board, exit 75 -- so there is still one place per
# exit kind rather than a site inventing its own. The discipline inside it is
# asserted by S37.5b/c/d, which check that it journals a time, does NOT write
# [ASSIGN] human, and exits EX_TEMPFAIL. Exempting it here without that proof
# elsewhere would be weakening the gate.
loose=$(awk '
  /^(stop|ask|notify|park_retry)\(\)/ { fn=1 }
  fn && /^\}/              { fn=0; next }
  fn                      { next }
  /^ *#/                  { next }
  /notify /               { pending=NR; line=$0; next }
  pending && NR-pending<=2 && /exit / { print pending ": " line; pending=0 }
' "$ROOT/ralph.sh" | grep -v 'notify pr' | head -5)
eq  "S25.14 nothing notifies-and-exits except stop() and ask()" "" "$loose"

# Both exits must do the whole job, or the next one added forgets half again.
body=$(sed -n '/^stop() {/,/^}/p' "$ROOT/ralph.sh")
contains "S25.15 stop() journals"      "_journal_stop" "$body"
contains "S25.16 stop() notifies"      "notify"        "$body"
contains "S25.17 stop() exits chosen"  'exit "$2"'     "$body"
abody=$(sed -n '/^ask() {/,/^}/p' "$ROOT/ralph.sh")
contains "S25.18 ask() journals the question" "[CLARIFY]"      "$abody"
contains "S25.19 ask() hands to a human"      "[ASSIGN] human" "$abody"
contains "S25.20 ask() exits 4, not 1"        "exit 4"         "$abody"

# --- the gate-skip knob stays where it belongs ---------------------------
for f in ralph.sh qa.sh run.sh scripts/dispatch.sh; do
  eq "S25.21 $f never skips gate 8" 0 \
     "$(grep -c 'FACTORY_SKIP_GATE8' "$ROOT/$f" 2>/dev/null | head -1)"
done
eq "S25.22 only merge-story.sh sets it" 1 \
   "$(grep -c 'FACTORY_SKIP_GATE8=1' "$ROOT/merge-story.sh")"
# Gate 10 has the SAME task-scoped assumption as gate 8 — one task's log
# against one task's diff — so a story branch trips it the same way. checks.sh
# exports the second skip from inside the first, so there is one switch, not
# two to forget to set together.
for f in ralph.sh qa.sh run.sh scripts/dispatch.sh; do
  eq "S25.23 $f never skips gate 10" 0 \
     "$(grep -c 'FACTORY_SKIP_GATE10' "$ROOT/$f" 2>/dev/null | head -1)"
done
eq "S25.24 the gate-10 skip is derived from the gate-8 one" 1 \
   "$(grep -c 'export FACTORY_SKIP_GATE10=1' "$ROOT/checks.sh")"

summary
