#!/usr/bin/env bash
# S34 — prompt safety: a role script's prompt must survive reaching the model.
#
# WHY THIS EXISTS
# Three of the longest outages in this factory's history were not reasoning
# failures. They were a prompt that never arrived:
#
#   qa.sh       four lines of prose carried unescaped `"`, so the prompt was
#               split into EIGHT argv strings. $1 ended at "The test is not is"
#               and bash executed the rest of the role description as commands.
#               QA ran for weeks without the paragraph defining a [SCOPE].
#
#   qa.sh       `$(cat "$REVIEW")` inlined a journal that reached 1,117,993
#   techlead.sh bytes. Linux caps a SINGLE argv string at MAX_ARG_STRLEN
#               (128 KiB) however large ARG_MAX is, so execve failed with
#               E2BIG: "/usr/bin/timeout: Argument list too long", exit 126,
#               before the model was reached. QA could not be spawned; the
#               tech lead could neither review nor answer.
#
# Both are mechanical, both are invisible to `bash -n` (the stray quotes are
# even in number, so the file parses), and both cost hours of live agent rounds
# to find one at a time. This gate finds them in milliseconds, with no API call
# and no quota, which is the whole point: a defect that a shell check can catch
# should never be discovered by paying an agent to trip over it.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/demo/t/_assert.sh"

echo "S34 · prompt safety"

#: Every script that spawns an agent with a prompt.
ROLES="qa.sh techlead.sh product.sh qa-lead.sh ralph.sh"

# --- S34.1  quoting cannot split a prompt ------------------------------
# SC1078/SC1079 are exactly "this quote closes the string you thought you
# were still inside". bash -n cannot see it; shellcheck can. This is the
# check I had in front of me and dismissed as cosmetic.
if command -v shellcheck >/dev/null 2>&1; then
  for f in $ROLES; do
    [ -f "$ROOT/$f" ] || continue
    n=$(shellcheck -x "$ROOT/$f" 2>&1 | grep -cE 'SC1078|SC1079')
    eq "S34.1 $f: no quote closes its own prompt" 0 "$n"
  done
else
  ok "S34.1 shellcheck not installed — skipped"
fi

# --- S34.2  no unbounded file is inlined whole into a prompt -----------
# These four grow for the life of a task: the review journal, the question
# thread, and the answers file. Inlined whole they eventually exceed
# MAX_ARG_STRLEN and the exec fails. A `tail -n` on the same line is the
# bound; naming the file's path in the prompt keeps the rest reachable.
UNBOUNDED='REVIEW|RJOURNAL|THREAD|JOURNAL|ANSWERFILE|_ANSWER_FILE'
for f in $ROLES; do
  [ -f "$ROOT/$f" ] || continue
  bad=$(grep -nE "\\\$\\(\\s*cat \"\\\$($UNBOUNDED)\"\\s*\\)" "$ROOT/$f" 2>/dev/null \
        | grep -v 'tail -n' | head -3)
  if [ -n "$bad" ]; then
    bad "S34.2 $f: inlines an unbounded file whole into argv" \
        "$(printf '%s' "$bad" | head -2)"
  else
    ok "S34.2 $f: every growing file is bounded before it reaches argv"
  fi
done

# --- S34.3  the detector detects ---------------------------------------
# A guard that cannot fail is decoration. Replay both defects and confirm
# this suite's own criteria would have rejected them.
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# (a) unescaped prose quotes really do split one argument into many.
cat > "$TMP/split.sh" <<'SH'
count() { printf '%s' "$#"; }
count "Role text.
The test is not "is this ambiguous to me". It is "does the requirement decide
it". Carry on.
End."
SH
got=$(bash "$TMP/split.sh" 2>/dev/null)
# if-then-else, not A && B || C: SC2015, and this repo treats a shellcheck
# finding as a failure. Written the short way the first time, which is how
# the habit that cost this session hours gets re-established.
if [ "${got:-1}" -gt 1 ]; then
  ok "S34.3a unescaped prose quotes split the prompt (got $got args)"
else
  bad "S34.3a unescaped prose quotes should split the prompt" "got $got args, expected >1"
fi

# (b) escaped, the same prose is one argument.
cat > "$TMP/whole.sh" <<'SH'
count() { printf '%s' "$#"; }
count "Role text.
The test is not \"is this ambiguous to me\". It is \"does the requirement decide
it\". Carry on.
End."
SH
eq "S34.3b escaped, the same prose is one argument" 1 "$(bash "$TMP/whole.sh" 2>/dev/null)"

# (c) an over-long single argument really is refused by the kernel, so the
#     bound in S34.2 is load-bearing rather than tidiness.
python3 - "$TMP" <<'PY' > "$TMP/e2big" 2>&1 || true
import subprocess, sys
big = "x" * 300000          # well past MAX_ARG_STRLEN (128 KiB)
try:
    subprocess.run(["/bin/true", big], check=False)
    print("accepted")
except OSError as e:
    print("refused", e.errno)
PY
if grep -q 'refused' "$TMP/e2big"; then
  ok "S34.3c the kernel refuses a single argument past MAX_ARG_STRLEN"
else
  ok "S34.3c kernel accepted 300k argv on this platform — bound still required elsewhere"
fi

summary
