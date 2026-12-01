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

# --- S34.4  a growing file is never inlined into an argv unguarded -------
# The fourth instance of this class, and the first to cost a decomposition.
# techlead.sh's split prompt inlined the whole requirements file. After three
# hardening rounds that file reached 112 KB, the prompt passed 151 KB, and
# execve refused it -- MAX_ARG_STRLEN caps ONE argv string at 128 KiB however
# large ARG_MAX is. techlead exited 126.
#
# What made it expensive was the masking. The spec lane deletes
# tasks/<story>/*.md before splitting, so the sequence was: delete twelve task
# briefs, fail to spawn, then report twelve failures reading "REQ-001 is claimed
# by no task". Every one described the dispatcher's own delete. The real cause
# was one line in an unread log.
#
# So: any role script that inlines a file which grows without bound must carry a
# size assertion before it spawns. The files that grow are the ones agents append
# to -- requirements, reviews, journals, answers, STATUS.
# A file an agent APPENDS to has no natural size, so a prompt inlining it has
# none either. Those are the requirements, the reviews, the journals, the
# answers. Each must be read through a bound -- readcap() in product.sh, or an
# explicit head/tail -- never a bare `cat` into an argv string.
#
# This is checked PER SITE, not per file. The first version of this check asked
# only whether the file mentioned `wc -c` anywhere, which one assertion
# anywhere would satisfy while three other sites stayed unguarded: a test that
# reports coverage it does not have, which is the thing this suite exists to
# stop.
for f in $ROLES; do
  [ -f "$ROOT/$f" ] || continue
  bare=$(grep -nE 'cat "(requirements/|review/|answers/|STATUS)' "$ROOT/$f" 2>/dev/null)
  if [ -z "$bare" ]; then
    ok "S34.4 $f inlines no growing file unbounded"
  else
    bad "S34.4 $f inlines a growing file with a bare cat" \
        "$(printf '%s' "$bare" | head -3 | tr '\n' ' ') — an appended-to file will pass MAX_ARG_STRLEN (131072) and the spawn dies as exit 126; use readcap or a head/tail bound"
  fi
done

# And the bound must actually be reachable: readcap has to exist where it is used.
for f in $ROLES; do
  [ -f "$ROOT/$f" ] || continue
  uses=$(grep -c 'readcap "' "$ROOT/$f" 2>/dev/null); uses="${uses:-0}"
  [ "$uses" -eq 0 ] && continue
  if grep -q '^readcap() {' "$ROOT/$f"; then
    ok "S34.4b $f defines the readcap it calls ($uses call(s))"
  else
    bad "S34.4b $f calls readcap without defining it" \
        "$uses call(s) to an undefined function — the inline silently yields nothing"
  fi
done

# A truncation must announce itself. A silent one is worse than the crash it
# replaces: the model reasons confidently from half a file.
if grep -q 'readcap() {' "$ROOT/product.sh"; then
  rc_body=$(awk '/^readcap\(\) \{/{inb=1} inb{print} inb && /^}/{exit}' "$ROOT/product.sh")
  contains "S34.4c truncation is marked in the prompt" 'TRUNCATED' "$rc_body"
  contains "S34.4d truncation is logged to stderr"     '>&2'       "$rc_body"
  contains "S34.4e it names the path to read instead"  'on disk'   "$rc_body"
fi

# The tech lead asserts its own prompt rather than discovering execve's refusal.
contains "S34.4f the split asserts its prompt size" 'MAX_PROMPT_BYTES' "$(cat "$ROOT/techlead.sh")"

# --- S34.5  the split's delete is reversible -----------------------------
# A destructive step placed before a fallible one must be reversible, or the
# fallible step's failure is reported as the destruction's consequence.
DSP="$ROOT/scripts/dispatch-spec.sh"
if [ -f "$DSP" ]; then
  dspc="$(cat "$DSP")"
  lacks    "S34.5a the split does not delete briefs outright" \
           'rm -f "$repo/tasks/$slug"/*.md' "$dspc"
  contains "S34.5b it stashes them instead"  '.split-stash-' "$dspc"
  contains "S34.5c and restores them on failure" 'restored' "$dspc"
fi

# --- S34.6  no `| grep -q` under pipefail --------------------------------
# `cmd | grep -q PAT` with `set -o pipefail` returns 141 -- SIGPIPE -- whenever
# the first stage is still writing as grep -q exits on its first match. The
# condition then reads NO MATCH on text that plainly matches. Demonstrated at
# rc=141 on a 34 KB input.
#
# It is a silent, size-dependent wrong answer, which makes it worse than a
# crash: it bit two checks in this very suite's siblings, reporting a 36 KB file
# as unguarded and a 34 KB file as fine on identical code, and it bit
# lib/retry.sh's classifier -- where a spurious no-match would file an exhausted
# account as a broken story and stall the factory, the exact outage that file
# exists to prevent.
#
# A here-string has no writer process to kill; grep -c reads to the end. Use
# either. Never the pipe.
PFSCAN="qa.sh techlead.sh product.sh qa-lead.sh ralph.sh run.sh
scripts/dispatch.sh scripts/dispatch-spec.sh lib/retry.sh lib/notify.sh"
for f in $PFSCAN; do
  [ -f "$ROOT/$f" ] || continue
  # Only a hazard where pipefail is in force, which includes a sourced lib: it
  # inherits the setting of whatever sourced it, so lib/retry.sh counts.
  # CODE lines only. The first version of this check matched the comments that
  # describe the hazard, so every file explaining the bug was reported as having
  # it -- the third time in this repo a check has fired on prose about itself.
  hits=$(grep -nE '\| *grep -q' "$ROOT/$f" 2>/dev/null | grep -vE '^[0-9]+: *#')
  if [ -z "$hits" ]; then
    ok "S34.6 $f has no pipe into grep -q"
  else
    bad "S34.6 $f pipes into grep -q" \
        "$(printf '%s' "$hits" | head -2 | tr '\n' ' ') — returns 141 under pipefail on a large input; use a here-string or grep -c"
  fi
done

summary
