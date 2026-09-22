#!/usr/bin/env bash
# ============================================================================
#  S15 — gate 10, the task log check   ·   S16 — scripts/handover.sh
#
#  Run against real scaffolded repositories with real git history, because
#  four of these criteria (H9, H10, H14, H17) are git queries and a fixture
#  that fakes git would test the fake.
#
#  Nothing here judges prose. H11 and H12 are the only checks that look past
#  presence, and both of them look for an ANCHOR, never for quality.
# ============================================================================
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"

GATE="$ROOT/scripts/check-handover.sh"
TOOL="$ROOT/scripts/handover.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# ---------------------------------------------------------------------------
#  fixtures
# ---------------------------------------------------------------------------
# mktemp, not a counter: this runs as $(proj), so any counter increment happens
# in a subshell and is lost — every call would hand back the SAME directory and
# the tests would stomp each other's state.
#
# EVERY `cd` is guarded with `|| exit 1` and every path lives under $TMP. A
# harness whose `cd` fails and then runs `git add -A` writes to whatever
# directory it happened to be in, and that is not a theoretical concern.
proj() {
  local P r
  P=$(mktemp -d "$TMP/pXXXXXX"); rmdir "$P"
  "$ROOT/setup/scaffold.sh" "$P" --type python >/dev/null
  mkdir -p "$P/scripts"
  cp "$ROOT/scripts/lib.sh" "$GATE" "$TOOL" "$P/scripts/"
  # Two more acceptance tests so H8 has real files on disk to resolve against.
  for r in 006 007; do
    printf '"""REQ-%s: WHEN asked THE SYSTEM SHALL behave."""\ndef test_req_%s() -> None:\n    assert True\n' \
      "$r" "$r" > "$P/tests/acceptance/baseline/test_req_$r.py"
  done
  # Everything silenced: this function's ONLY stdout is the path.
  ( cd "$P" || exit 1
    git config user.email f@t && git config user.name f \
      && git add -A && git commit -q -m main ) >/dev/null 2>&1
  echo "$P"
}

# The repo as it looks mid-task 0007: a feature branch, a stamped .card-reqs,
# and a STATUS.md that names the task and carries whatever dead ends the test
# wants carried.
setup7() {        # setup7 <proj> [status-rejected-body]
  local P="$1" rej="${2:-- none}"
  ( cd "$P" || exit 1
    git checkout -q -b feature/0007
    echo "REQ-006 REQ-007" > .card-reqs
    printf '%s\n' \
      '### Card'                'CARD-0007 · REQ-006 REQ-007' '' \
      '### Done'                "- [x] scaffolding \`a1b2c3d\`" '' \
      '### Remaining'           '- [ ] ship'                  '' \
      '### Rejected approaches' "$rej"                        '' \
      '### Assumptions'         '- none'                      '' \
      '### Blocked'             '- none'                      '' \
      '### Next single action'  'Ship it.'                    > STATUS.md
    # Commit it. STATUS.md is tracked on main now, so leaving this uncommitted
    # means any `git checkout <other-branch>` in a test silently restores
    # main's CARD-0000 copy — and the gate then resolves the wrong task.
    git add -A && git commit -q -m "stamp STATUS.md for card 0007"
  ) >/dev/null 2>&1
}

# mklog <file> [key=value ...] — a valid task log, with one thing changed.
# Defaults are the passing case, so every test below says exactly what it
# broke and nothing else.
mklog() {
  local file="$1"; shift
  local card='"0007"' type='Handover' title='Reset token expiry validation'
  local reqs='[REQ-006, REQ-007]' branch='feature/0007' commits='[]'
  local rej='- none' asm='- none' kdocs='- none' watch='- none'
  local sat='- REQ-006 → tests/acceptance/baseline/test_req_006.py
- REQ-007 → tests/acceptance/baseline/test_req_007.py'
  local what='Moved the expiry check to the token boundary and widened the clock skew window.'
  local why='The obvious place was middleware. The session test says otherwise.'
  local kv k v
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    case "$k" in
      card)  card="$v";;   type)    type="$v";;     title) title="$v";;
      reqs)  reqs="$v";;   branch)  branch="$v";;   commits) commits="$v";;
      rej)   rej="$v";;    asm)     asm="$v";;      kdocs) kdocs="$v";;
      watch) watch="$v";;  sat)     sat="$v";;      what)  what="$v";;
      why)   why="$v";;
      *) echo "mklog: unknown key '$k'" >&2; return 1;;
    esac
  done
  printf '%s\n' \
    '---' "type: $type" "card: $card" "title: $title" "req_ids: $reqs" \
    "branch: $branch" "commits: $commits" 'files_changed: 3' \
    'status: in-progress' '---' '' \
    '## What changed'            "$what"  '' \
    '## Why this approach'       "$why"   '' \
    '## Rejected approaches'     "$rej"   '' \
    '## Requirements satisfied'  "$sat"   '' \
    '## Assumptions made'        "$asm"   '' \
    '## Knowledge docs touched'  "$kdocs" '' \
    '## Watch out for'           "$watch" > "$file"
}

LOG7="logs/tasks/0007-reset-token-expiry.md"

reindex() { ( cd "$1" || exit 1; ./scripts/handover.sh index ) >/dev/null 2>&1; }
commit()  { ( cd "$1" || exit 1; git add -A && git commit -q -m change ) >/dev/null 2>&1; }
gate()    { ( cd "$1" || exit 1; ./scripts/check-handover.sh 2>&1 ); }

# A commit on the branch BEFORE the log is written, so the log can name a SHA
# that really is reachable from HEAD. H9 has nothing to bite on otherwise.
precommit() {     # precommit <proj>  -> short SHA
  ( cd "$1" || exit 1
    printf 'def feature() -> None:\n    pass\n' > src/feature.py
    git add -A && git commit -q -m feature
    git rev-parse --short=7 HEAD ) 2>/dev/null
}

# A ready-to-run task 0007 that passes. Every failure case starts here.
ready() {         # ready <proj> [status-rejected] [mklog overrides...]
  local P="$1" srej="${2:-- none}"
  shift
  if [ "$#" -gt 0 ]; then shift; fi
  setup7 "$P" "$srej"
  mklog "$P/$LOG7" "$@"
  reindex "$P"
  commit "$P"
}

echo "S15 · gate 10 — the task log check"

# --- S15.1 ------------------------------------------------------------------
P=$(proj); setup7 "$P"
SHA=$(precommit "$P")
mklog "$P/$LOG7" "commits=[$SHA]"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.1  fully valid task log → exit 0" 0 "$rc"
contains "S15.1b ...and H11 reports the carry-forward explicitly" "H11" "$out"

# --- S15.2 ------------------------------------------------------------------
P=$(proj); ready "$P"
rm "$P/$LOG7"; reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.2  no task log for this task → fails" 1 "$rc"
contains "S15.2b ...and names the path it expected" "logs/tasks/0007-" "$out"

# --- S15.3 ------------------------------------------------------------------
P=$(proj); setup7 "$P"
mklog "$P/logs/tasks/0007-a.md"
mklog "$P/logs/tasks/0007-b.md"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.3  two task logs share task number 0007 → fails" 1 "$rc"
contains "S15.3b ...and cites H2" "[H2]" "$out"

# --- S15.4 ------------------------------------------------------------------
P=$(proj); setup7 "$P"; mklog "$P/$LOG7"
grep -v '^req_ids:' "$P/$LOG7" > "$P/x" && mv "$P/x" "$P/$LOG7"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.4  frontmatter missing req_ids → fails" 1 "$rc"
contains "S15.4b ...and names the field" "req_ids" "$out"

# --- S15.5 — malformed frontmatter must fail LOUDLY, never half-parse -------
P=$(proj); setup7 "$P"; mklog "$P/$LOG7" 'reqs=[REQ-006, REQ-007'
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.5a unterminated req_ids list → fails" 1 "$rc"
contains "S15.5b ...loudly, citing H3" "[H3]" "$out"

P=$(proj); setup7 "$P"; mklog "$P/$LOG7"
awk 'NR==2 { print "   not a yaml key at all" } { print }' "$P/$LOG7" > "$P/x"
mv "$P/x" "$P/$LOG7"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.5c a non 'key: value' line in the block → fails" 1 "$rc"
contains "S15.5d ...and shows the offending line" "not a yaml key" "$out"

# --- S15.6 ------------------------------------------------------------------
P=$(proj); setup7 "$P"; mklog "$P/$LOG7"
awk '/^## Watch out for$/ { exit } { print }' "$P/$LOG7" > "$P/x"; mv "$P/x" "$P/$LOG7"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.6  '## Watch out for' absent → fails" 1 "$rc"
contains "S15.6b ...and names the section" "Watch out for" "$out"

# --- S15.7 / S15.8 — emptiness must be a visible choice ---------------------
P=$(proj); ready "$P" '- none' 'asm='
out=$(gate "$P"); rc=$?
eq       "S15.7  '## Assumptions made' present but blank → fails" 1 "$rc"
contains "S15.7b ...and asks for the literal '- none'" "- none" "$out"

P=$(proj); ready "$P" '- none' 'asm=- none'
out=$(gate "$P"); rc=$?
eq  "S15.8  '## Assumptions made' is '- none' → passes" 0 "$rc"

# --- S15.9 / S15.10 — req_ids is EXACTLY .card-reqs -------------------------
P=$(proj); ready "$P" '- none' 'reqs=[REQ-006]'
out=$(gate "$P"); rc=$?
eq       "S15.9  frontmatter drops a claimed REQ → fails" 1 "$rc"
contains "S15.9b ...and names the missing ID" "REQ-007" "$out"

P=$(proj); ready "$P" '- none' 'reqs=[REQ-006, REQ-007, REQ-008]'
out=$(gate "$P"); rc=$?
eq       "S15.10 frontmatter claims a REQ that is not in .card-reqs → fails" 1 "$rc"
contains "S15.10b ...and names the extra ID" "REQ-008" "$out"

# --- S15.11 — a REQ must point at a test that is really there ---------------
P=$(proj); ready "$P" '- none' \
  'sat=- REQ-006 → tests/acceptance/req_006.py
- REQ-007 → tests/acceptance/baseline/test_req_007.py'
out=$(gate "$P"); rc=$?
eq       "S15.11 REQ points at an acceptance test that does not exist → fails" 1 "$rc"
contains "S15.11b ...and cites H8" "[H8]" "$out"

# --- S15.12 / S15.13 — SHAs are real, long enough, and on this branch -------
P=$(proj); ready "$P" '- none' 'commits=[a1b2c3]'
out=$(gate "$P"); rc=$?
eq       "S15.12 a 6-character SHA → fails (git's abbreviation floor is 7)" 1 "$rc"
contains "S15.12b ...and cites H9" "[H9]" "$out"

P=$(proj); setup7 "$P"
( cd "$P" || exit 1
  git checkout -q -b other main
  printf 'def other() -> None:\n    pass\n' > src/other.py
  git add -A && git commit -q -m other
  git checkout -q feature/0007 ) >/dev/null 2>&1
OTHER=$(git -C "$P" rev-parse --short=7 other)
mklog "$P/$LOG7" "commits=[$OTHER]"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.13 a SHA from another branch → fails" 1 "$rc"
contains "S15.13b ...and says it is unreachable from HEAD" "not reachable" "$out"

# --- S15.14 / S15.15 — knowledge docs, both directions ----------------------
P=$(proj); setup7 "$P"; mklog "$P/$LOG7"
printf -- '---\ntype: Module\n---\n\nauth\n' > "$P/knowledge/auth.md"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.14 diff changes knowledge/auth.md, log does not list it → fails" 1 "$rc"
contains "S15.14b ...and names the doc" "knowledge/auth.md" "$out"

P=$(proj); ready "$P" '- none' 'kdocs=- knowledge/auth.md'
out=$(gate "$P"); rc=$?
eq       "S15.15 log lists knowledge/auth.md, diff does not touch it → fails" 1 "$rc"
contains "S15.15b ...and says the diff does not touch it" "does not touch it" "$out"

# --- S15.16 / S15.17 / S15.18 — THE CARRY-FORWARD CHECK ---------------------
# The reason this gate exists. A dead end found during the task must not die
# with STATUS.md. Matched on the anchor, so rewording is free and dropping is
# not.
DEAD="- moved the expiry check into middleware — broke \`test_session_persistence\` (tests/unit/test_session.py:88)"

P=$(proj); ready "$P" "$DEAD" \
  "rej=- cached the token hash in Redis — \`test_cold_start\` timed out at 5s"
out=$(gate "$P"); rc=$?
eq       "S15.16 STATUS.md dead end dropped from the task log → fails" 1 "$rc"
contains "S15.16b ...and cites H11" "[H11]" "$out"
contains "S15.16c ...and quotes the dropped entry" "test_session_persistence" "$out"

P=$(proj); ready "$P" "$DEAD" \
  'rej=- middleware is the wrong layer for this; tests/unit/test_session.py:88 proves it'
out=$(gate "$P"); rc=$?
eq  "S15.17 same dead end REWORDED, anchor kept → passes" 0 "$rc"

P=$(proj); ready "$P" '- none' 'rej=- none'
out=$(gate "$P"); rc=$?
eq  "S15.18 STATUS.md records no dead end, log says '- none' → passes" 0 "$rc"

# --- S15.19 — you cannot satisfy H12 with plausible prose -------------------
P=$(proj); ready "$P" '- none' "rej=- tried the queue, it didn't work and wasn't clean"
out=$(gate "$P"); rc=$?
eq       "S15.19 rejected bullet reading \"didn't work\" → fails" 1 "$rc"
contains "S15.19b ...and cites H12" "[H12]" "$out"

# --- S15.20 -----------------------------------------------------------------
P=$(proj); ready "$P" '- none' 'asm=- an already-expired token is silently re-sent'
out=$(gate "$P"); rc=$?
eq       "S15.20 assumption with no [ASSUME:...] tag → fails" 1 "$rc"
contains "S15.20b ...and cites H13" "[H13]" "$out"

P=$(proj); ready "$P" '- none' \
  'asm=- [ASSUME:P2:REQ-007] an already-expired token is silently re-sent'
out=$(gate "$P"); rc=$?
eq  "S15.20c a tagged assumption → passes" 0 "$rc"

# --- S15.21 / S15.22 — logs/tasks/ is append-only ---------------------------
P=$(proj)
mklog "$P/logs/tasks/0003-session-fixation-fix.md" 'card="0003"' 'title=Session fixation fix'
( cd "$P" || exit 1; ./scripts/handover.sh index >/dev/null 2>&1
  git add -A && git commit -q -m earlier ) >/dev/null 2>&1
setup7 "$P"; mklog "$P/$LOG7"
printf -- '\nrewritten by a later task\n' >> "$P/logs/tasks/0003-session-fixation-fix.md"
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.21 diff modifies an earlier task's log → fails" 1 "$rc"
contains "S15.21b ...and cites H14" "[H14]" "$out"

P=$(proj); ready "$P"
eq  "S15.22 diff adds only this task's log and the index" \
    "logs/tasks/0007-reset-token-expiry.md logs/tasks/index.md" \
    "$(git -C "$P" diff --name-only main...HEAD -- logs/tasks | tr '\n' ' ' | sed 's/ $//')"
out=$(gate "$P"); rc=$?
eq  "S15.22b ...and passes" 0 "$rc"

# --- S15.23 / S15.24 — the index cannot be stale or hand-edited -------------
P=$(proj); ready "$P"
grep -v '^- 0007 ' "$P/logs/tasks/index.md" > "$P/x" && mv "$P/x" "$P/logs/tasks/index.md"
commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.23 index.md has no line for this task → fails" 1 "$rc"
contains "S15.23b ...and cites H15" "[H15]" "$out"

P=$(proj); ready "$P"
printf -- '- 0099 · a task that does not exist · REQ-000 · merged 2026-01-01\n' \
  >> "$P/logs/tasks/index.md"
commit "$P"
out=$(gate "$P"); rc=$?
eq       "S15.24 index.md hand-edited away from its regeneration → fails" 1 "$rc"
contains "S15.24b ...and shows the diff" "0099" "$out"

# --- S15.25 / S15.26 — the H17 ratchet --------------------------------------
# Pre-existing debt raises [SCOPE:P2] and lets the task through; the same
# number made WORSE by this task blocks it. Otherwise one task's mess halts
# every unrelated task until somebody does a cleanup.
LONG=$(head -c 900 /dev/zero | tr '\0' 'x')
fatindex() {      # fatindex <proj> <n>  — n filler task logs with long titles
  local P="$1" n="$2" i
  for i in $(seq 1 "$n"); do
    mklog "$P/logs/tasks/01$(printf '%02d' "$i")-filler.md" \
      "card=\"01$(printf '%02d' "$i")\"" "title=$LONG"
  done
}

P=$(proj); setup7 "$P"
fatindex "$P" 10
mklog "$P/$LOG7"
reindex "$P"
( cd "$P" || exit 1; git add -A && git commit -q -m fat && git checkout -q main \
  && git merge -q --ff-only feature/0007 && git checkout -q feature/0007 ) >/dev/null 2>&1
out=$(gate "$P"); rc=$?
eq       "S15.25 index over cap on BOTH main and the branch → passes" 0 "$rc"
contains "S15.25b ...and flags it as [SCOPE:P2]" "[SCOPE:P2]" "$out"

P=$(proj)
fatindex "$P" 10
( cd "$P" || exit 1; ./scripts/handover.sh index >/dev/null 2>&1
  git add -A && git commit -q -m fat ) >/dev/null 2>&1
PREV=$(git -C "$P" show main:logs/tasks/index.md | tok_stdin)
setup7 "$P"; mklog "$P/$LOG7"; reindex "$P"; commit "$P"
CUR=$(tok "$P/logs/tasks/index.md")
out=$(gate "$P"); rc=$?
eq       "S15.26 index over cap and made WORSE by this task → fails" 1 "$rc"
contains "S15.26b ...and prints both numbers" "$PREV → $CUR" "$out"

# --- S15.27 — this file is permanent, so a secret in it is permanent --------
GH="ghp_$(head -c 36 /dev/zero | tr '\0' 'A')"
P=$(proj); ready "$P" '- none' "what=the token was $GH and it is now rotated"
out=$(gate "$P"); rc=$?
eq       "S15.27 a credential-shaped string in the body → fails" 1 "$rc"
contains "S15.27b ...and cites H18" "[H18]" "$out"

# --- S15.28 — the first task in a fresh repo must not be blocked at birth ---
P=$(proj)
eq  "S15.28a logs/tasks/ holds exactly the baseline task" "1" \
    "$(find "$P/logs/tasks" -name '[0-9][0-9][0-9][0-9]-*.md' | wc -l | tr -d ' ')"
out=$(gate "$P"); rc=$?
eq  "S15.28b fresh scaffold, no other task logs → passes" 0 "$rc"

# --- S15.29 / S15.30 — invariant 1, and the shell itself --------------------
hits=$(grep -cE 'claude|anthropic|curl|wget|http' "$GATE" "$TOOL" \
       | awk -F: '{ s += $2 } END { print s + 0 }')
eq "S15.29 no model and no network reachable from gate 10 or its tooling" 0 "$hits"

if command -v shellcheck >/dev/null 2>&1; then
  exits "S15.30a shellcheck -x clean" 0 shellcheck -x "$GATE" "$TOOL" "$0"
else
  ok "S15.30a shellcheck not installed — skipped"
fi
eq "S15.30b no suppression directives" 0 \
   "$(cat "$GATE" "$TOOL" "$0" | grep -cE 'shellcheck[[:space:]]+disable' || true)"

# The anchor grammar is ONE definition used by two gates: status-lint decides
# what counts as an anchor going into STATUS.md, H11/H12 decide what counts as
# the same anchor coming out. Drift between them is a hole you could drive an
# entire dead end through, so it is a red test rather than a comment.
for re in 'ANCHOR_RE=' 'ASSUME_RE='; do
  eq "S15.30c $re is identical in status-lint.sh and check-handover.sh" \
     "$(grep -F "$re" "$ROOT/scripts/status-lint.sh")" \
     "$(grep -F "$re" "$GATE")"
done

# A gate that relocated to wherever its own copy happens to live would audit
# the factory repo instead of the repo under test, and pass vacuously while the
# real repository goes unchecked. Run THE FACTORY'S OWN COPY from inside a
# fixture that is missing its task log: it must fail, and it must fail on the
# FIXTURE.
P=$(proj); ready "$P"
rm "$P/$LOG7"; reindex "$P"; commit "$P"
out=$( cd "$P" || exit 1; "$GATE" 2>&1 ); rc=$?
eq       "S15.30d the factory's own copy of the gate audits the cwd repo" 1 "$rc"
contains "S15.30e ...and names the FIXTURE's missing path, not its own" \
         "logs/tasks/0007-" "$out"

echo
echo "S15.31 · what gate 10 costs, every round of every task, forever"

# --- S15.31 — measure it, do not assume it ----------------------------------
# A full oracle fixture: checks.sh plus every gate script, green on main.
fullproj() {
  local P
  P=$(mktemp -d "$TMP/fXXXXXX"); rmdir "$P"
  "$ROOT/setup/scaffold.sh" "$P" --type python >/dev/null
  cp "$ROOT/checks.sh" "$P/"
  mkdir -p "$P/scripts"
  cp "$ROOT/scripts/lib.sh" "$ROOT/scripts/check-okf-freshness.sh" \
     "$ROOT/scripts/check-doc-budgets.sh" "$GATE" "$TOOL" "$P/scripts/"
  : > "$P/scripts/quarantine.txt"
  : > "$P/constitution.md"; : > "$P/CLAUDE.md"; : > "$P/knowledge/index.md"
  # The same oracle with gate 10 removed — the "before" measurement.
  awk '!/^step "10 task log"$/ && !/^\.\/scripts\/check-handover\.sh/' \
    "$ROOT/checks.sh" > "$P/checks9.sh"
  chmod +x "$P/checks9.sh"
  ( cd "$P" || exit 1
    git config user.email f@t && git config user.name f \
      && git add -A && git commit -q -m main ) >/dev/null 2>&1
  echo "$P"
}

ms() {            # ms <proj> <script> <runs>  -> total milliseconds
  local P="$1" s="$2" n="$3" i t0 t1
  t0=$(date +%s%N)
  for i in $(seq 1 "$n"); do
    ( cd "$P" || exit 1; "./$s" ) >/dev/null 2>&1
  done
  t1=$(date +%s%N)
  echo $(( (t1 - t0) / 1000000 / n ))
}

F=$(fullproj)
exits "S15.31a the oracle is green on a fresh scaffold, gate 10 included" 0 \
      bash -c "cd '$F' && ./checks.sh"
BEFORE=$(ms "$F" checks9.sh 3)
AFTER=$(ms "$F" checks.sh 3)
DELTA=$(( AFTER - BEFORE ))
echo "     9 gates: ${BEFORE}ms    10 gates: ${AFTER}ms    delta: ${DELTA}ms"
if [ "$DELTA" -lt 2000 ]; then
  ok "S15.31b gate 10 adds ${DELTA}ms to checks.sh — under the 2s budget"
else
  bad "S15.31b gate 10 adds ${DELTA}ms to checks.sh" "budget is 2000ms"
fi

echo
echo "S16 · scripts/handover.sh — new / index / query"

# --- S16.1 / S16.2 — generated, not written ---------------------------------
P=$(proj); setup7 "$P"
SHA=$(precommit "$P")
out=$( cd "$P" || exit 1; ./scripts/handover.sh new 0007-reset-token-expiry 2>&1 )
exits "S16.1  'new' creates logs/tasks/0007-reset-token-expiry.md" 0 \
      test -f "$P/$LOG7"
eq    "S16.2a req_ids come from .card-reqs, not from the agent" \
      "[REQ-006, REQ-007]" "$(fm "$P/$LOG7" req_ids)"
eq    "S16.2b branch comes from git" "feature/0007" "$(fm "$P/$LOG7" branch)"
contains "S16.2c commits come from git" "$SHA" "$(fm "$P/$LOG7" commits)"
contains "S16.2d the acceptance test for each REQ is looked up, not invented" \
      "tests/acceptance/baseline/test_req_006.py" "$(cat "$P/$LOG7")"

# --- S16.3 — a task log is written continuously, never regenerated ----------
exits "S16.3  'new' refuses to overwrite an existing task log" 1 \
      bash -c "cd '$P' && ./scripts/handover.sh new 0007"

# --- S16.4 — the skeleton is not a free pass --------------------------------
reindex "$P"; commit "$P"
out=$(gate "$P"); rc=$?
eq       "S16.4a a freshly generated skeleton FAILS gate 10" 1 "$rc"
contains "S16.4b ...on H6, the three sections git cannot generate" "[H6]" "$out"

# --- S16.5 — index ----------------------------------------------------------
P=$(proj)
mklog "$P/logs/tasks/0003-session-fixation-fix.md" 'card="0003"' \
      'title=Session fixation fix' 'reqs=[REQ-003]'
( cd "$P" || exit 1; git add -A && git commit -q -m earlier ) >/dev/null 2>&1
setup7 "$P"
mklog "$P/$LOG7"
reindex "$P"
eq "S16.5a one line per task, in task order" \
   "0000 0003 0007" \
   "$(awk '{ print $2 }' "$P/logs/tasks/index.md" | tr '\n' ' ' | sed 's/ $//')"
contains "S16.5b the line carries title, REQ-IDs and state" \
   "- 0007 · Reset token expiry validation · REQ-006 REQ-007 · in-progress" \
   "$(cat "$P/logs/tasks/index.md")"
commit "$P"
out=$(gate "$P"); rc=$?
eq "S16.5c a regenerated index satisfies H15" 0 "$rc"

# --- S16.6 / S16.7 / S16.8 — the query, which is what stops this being a
#     museum. Its value is entirely pre-flight: somebody asking BEFORE they
#     commit to an approach.
P=$(proj); ready "$P" "$DEAD" "rej=$DEAD"
out=$( cd "$P" || exit 1; ./scripts/handover.sh query test_session_persistence 2>&1 )
rc=$?
eq       "S16.6a a hit exits 0" 0 "$rc"
contains "S16.6b ...naming the task and its title" "0007 · Reset token expiry validation" "$out"
contains "S16.6c ...and the section the match is in" "## Rejected approaches" "$out"
contains "S16.6d ...and the bullet itself" "test_session_persistence" "$out"

out=$( cd "$P" || exit 1; ./scripts/handover.sh query nothing_has_ever_tried_this 2>&1 )
rc=$?
eq       "S16.7a no match exits 0 — absence is an answer" 0 "$rc"
contains "S16.7b ...and says so" "nothing has been tried here yet" "$out"

# Terms are FIXED strings: the most useful thing to type is a path, and a path
# is nothing but regex metacharacters.
out=$( cd "$P" || exit 1; ./scripts/handover.sh query 'tests/unit/test_session.py:88' 2>&1 )
contains "S16.8a a path:line term matches literally" "test_session.py:88" "$out"
out=$( cd "$P" || exit 1; ./scripts/handover.sh query 'tests/unit/test_sessionXpy:88' 2>&1 )
contains "S16.8b ...and '.' is not a wildcard" "nothing has been tried here yet" "$out"

summary
