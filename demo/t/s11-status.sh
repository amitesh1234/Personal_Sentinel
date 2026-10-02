#!/usr/bin/env bash
# S11 — STATUS.md discipline: scripts/status-lint.sh + trim_status.
# The file is the only thing that crosses between fresh sessions, so these
# tests are about its SHAPE. Nothing here judges prose, on purpose.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"

LINT="$ROOT/scripts/status-lint.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# mkstatus <file> <done> <rejected> <assumptions> <next>
# printf, not a heredoc: an unquoted heredoc would run the backticks in the
# `rejected` argument as commands, and backticks are exactly what it tests.
mkstatus() {
  printf '%s\n' \
    '### Card'                'CARD-0007 · REQ-042'  '' \
    '### Done'                "$2"                   '' \
    '### Remaining'           '- [ ] wire the loop'  '' \
    '### Rejected approaches' "$3"                   '' \
    '### Assumptions'         "$4"                   '' \
    '### Blocked'             '- none'               '' \
    '### Next single action'  "$5"                   > "$1"
}

# body <file> <section> — the raw lines of one section, verbatim.
body() {
  awk -v h="### $2" '
    /^### / { p = (h == $0); next }
    p       { print }
  ' "$1"
}

echo "S11 · STATUS.md discipline"

# --- trim_status -------------------------------------------------------
# A card mid-flight: twelve things done, a live dead-end list, real tags.
{
  printf '%s\n' '### Card' 'CARD-0007 · REQ-042' '' '### Done'
  printf -- '<!-- every item needs a 7+ char commit SHA -->\n'
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    printf -- "- [x] step %d landed \`a1b2c3d%02d\`\n" "$i" "$i"
  done
  printf '%s\n' '' '### Remaining' '- [ ] wire the loop' '- [ ] write the runbook' ''
  printf '%s\n' '### Rejected approaches'
  printf -- "- in-memory session map — \`tests/unit/test_session.py::test_restart\` fails after restart\n"
  printf -- "- lock per request — \`tests/unit/test_lock.py:12\` deadlocks under two workers\n"
  printf -- '- [x] retry on 5xx — "RemoteDisconnected" every third call, shaped like a Done item on purpose\n'
  printf '%s\n' '' '### Assumptions' '- tokens expire after 24h [ASSUME:P2:REQ-042]' ''
  printf '%s\n' '### Blocked' '- none' ''
  printf '%s\n' '### Next single action' 'Wire the store into the loop.'
} > "$TMP/big.md"

body "$TMP/big.md" "Rejected approaches"  > "$TMP/rej.before"
body "$TMP/big.md" "Remaining"            > "$TMP/rem.before"
body "$TMP/big.md" "Assumptions"          > "$TMP/asm.before"
body "$TMP/big.md" "Blocked"              > "$TMP/blk.before"
body "$TMP/big.md" "Next single action"   > "$TMP/nxt.before"

trim_status "$TMP/big.md"

eq "S11.1  12 Done items collapse to one count line" \
   "- 12 items completed (trimmed)" "$(body "$TMP/big.md" Done | grep '(trimmed)')"
eq "S11.1b no '- [x]' item survives in Done" 0 \
   "$(body "$TMP/big.md" Done | grep -c '^- \[x\] ' || true)"

body "$TMP/big.md" "Rejected approaches"  > "$TMP/rej.after"
body "$TMP/big.md" "Remaining"            > "$TMP/rem.after"
body "$TMP/big.md" "Assumptions"          > "$TMP/asm.after"
body "$TMP/big.md" "Blocked"              > "$TMP/blk.after"
body "$TMP/big.md" "Next single action"   > "$TMP/nxt.after"

exits "S11.2a Remaining preserved verbatim"          0 cmp -s "$TMP/rem.before" "$TMP/rem.after"
exits "S11.2b Assumptions preserved verbatim"        0 cmp -s "$TMP/asm.before" "$TMP/asm.after"
exits "S11.2c Blocked preserved verbatim"            0 cmp -s "$TMP/blk.before" "$TMP/blk.after"
exits "S11.2d Next single action preserved verbatim" 0 cmp -s "$TMP/nxt.before" "$TMP/nxt.after"

# S11.3 — the one that matters. A dead end that dies here costs the next
# round the full price of walking into it again.
exits "S11.3  Rejected approaches BYTE-IDENTICAL after trim" 0 \
  cmp -s "$TMP/rej.before" "$TMP/rej.after"

# S11.4 — trimming twice is trimming once.
cp "$TMP/big.md" "$TMP/once.md"
trim_status "$TMP/big.md"
exits "S11.4  trim_status is idempotent" 0 cmp -s "$TMP/once.md" "$TMP/big.md"

# --- status-lint.sh ----------------------------------------------------
GOOD_DONE="- [x] add the session store \`a1b2c3d\`"
GOOD_REJ="- in-memory map — \`tests/unit/test_session.py::test_restart\` fails after restart"
GOOD_ASM='- tokens expire after 24h [ASSUME:P2:REQ-042]'
GOOD_NXT='Wire the store into the loop.'

mkstatus "$TMP/good.md" "$GOOD_DONE" "$GOOD_REJ" "$GOOD_ASM" "$GOOD_NXT"
exits "S11.0  a well-formed file passes" 0 "$LINT" "$TMP/good.md"

# S11.5 — a missing section is named, not merely counted.
grep -v '^### Rejected approaches$' "$TMP/good.md" | grep -v '^- in-memory map' > "$TMP/norej.md"
out=$("$LINT" "$TMP/norej.md" 2>&1)
exits    "S11.5a missing '### Rejected approaches' fails the lint" 1 "$LINT" "$TMP/norej.md"
contains "S11.5b the failure names the section" "Rejected approaches" "$out"

# S11.6 — a Done item with no SHA at all.
mkstatus "$TMP/nosha.md" '- [x] add the session store' "$GOOD_REJ" "$GOOD_ASM" "$GOOD_NXT"
exits "S11.6  Done item with no commit SHA fails" 1 "$LINT" "$TMP/nosha.md"

# S11.7 — git's abbreviation floor. Six is not a SHA.
mkstatus "$TMP/sha6.md" "- [x] add the session store \`a1b2c3\`"  "$GOOD_REJ" "$GOOD_ASM" "$GOOD_NXT"
mkstatus "$TMP/sha7.md" "- [x] add the session store \`a1b2c3d\`" "$GOOD_REJ" "$GOOD_ASM" "$GOOD_NXT"
exits "S11.7a Done item with a 6-char SHA fails" 1 "$LINT" "$TMP/sha6.md"
exits "S11.7b Done item with a 7-char SHA passes" 0 "$LINT" "$TMP/sha7.md"

# S11.8 — prose with no anchor. The apostrophes must not read as quoting.
mkstatus "$TMP/prose.md" "$GOOD_DONE" "- tried the queue, it didn't work and wasn't clean" \
  "$GOOD_ASM" "$GOOD_NXT"
exits "S11.8  Rejected bullet reading \"didn't work\" fails" 1 "$LINT" "$TMP/prose.md"

# S11.9 / S11.10 — the two anchor shapes the next round can act on.
#
# They have to RESOLVE now, not merely look right. A worker cited
# `test_matching_ignores_case_outside_ascii` as a failure it had watched; that
# test has never existed in this repository, and the lint waved it through
# because any backticked token satisfied the shape. So the fixture creates the
# things it cites — which is the whole point of the rule.
mkdir -p "$TMP/tests/unit"
{ echo "def test_session_x():"; echo "    pass"
  i=0; while [ $i -lt 100 ]; do echo "# pad"; i=$((i+1)); done
} > "$TMP/tests/unit/test_session.py"
printf 'def test_token_refresh_is_lazy():\n    pass\n' > "$TMP/tests/unit/test_token.py"
mkstatus "$TMP/pathline.md" "$GOOD_DONE" \
  '- per-request lock — tests/unit/test_session.py:88 deadlocks with two workers' \
  "$GOOD_ASM" "$GOOD_NXT"
# No subshell: PASS/FAIL live in this shell, and a failure inside ( ) would
# print and not count — summary would then say everything passed.
HERE=$PWD; cd "$TMP" || exit 1
exits "S11.9  Rejected bullet naming a path:line passes" 0 "$LINT" "$TMP/pathline.md"

mkstatus "$TMP/backtick.md" "$GOOD_DONE" \
  "- eager refresh — \`test_token_refresh_is_lazy\` fails on the second call" \
  "$GOOD_ASM" "$GOOD_NXT"
exits "S11.10 Rejected bullet naming a backticked test passes" 0 "$LINT" "$TMP/backtick.md"
cd "$HERE" || exit 1

# S11.11 — two next actions is a plan, and a plan does not survive a restart.
mkstatus "$TMP/two.md" "$GOOD_DONE" "$GOOD_REJ" "$GOOD_ASM" \
  "$(printf 'Wire the store into the loop.\nThen write the runbook.')"
exits "S11.11 Next single action spanning two lines fails" 1 "$LINT" "$TMP/two.md"

# S11.12 — round 1 must not be blocked at birth.
exits "S11.12 the bare template STATUS.md passes" 0 "$LINT" "$ROOT/STATUS.md"

# S11.13 — an untagged assumption cannot be tracked as a merge blocker.
mkstatus "$TMP/untagged.md" "$GOOD_DONE" "$GOOD_REJ" '- tokens expire after 24h' "$GOOD_NXT"
exits "S11.13 Assumption with no [ASSUME:...] tag fails" 1 "$LINT" "$TMP/untagged.md"

# S11.14 — invariant 1. -E matters: the BRE form of this pattern matches the
# literal string and silently reports 0 for every file.
hits=$(grep -cE 'claude|anthropic|curl|http' "$LINT" || true)
eq "S11.14 no model or network reachable from status-lint.sh" 0 "$hits"

# S11.15 — -x because these scripts source a helper; SC1091 fires on any
# sourcing script otherwise (demo/t/s1-lib.sh included). It is a resolution
# flag, not a mute — and the next assertion proves nothing is muted.
if command -v shellcheck >/dev/null 2>&1; then
  exits "S11.15a shellcheck clean" 0 shellcheck -x "$LINT" "$ROOT/scripts/lib.sh" "$0"
else
  ok "S11.15a shellcheck not installed — skipped"
fi
eq "S11.15b no suppression directives" 0 \
   "$(cat "$LINT" "$ROOT/scripts/lib.sh" "$0" | grep -cE 'shellcheck[[:space:]]+disable' || true)"

summary
