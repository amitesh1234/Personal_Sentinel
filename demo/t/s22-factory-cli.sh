#!/usr/bin/env bash
# S22 — factory: the operator CLI, and `factory doctor`, which answers whether
#       a fresh clone of this repository can be brought up and run at all.
#
# Every fixture is built under mktemp -d and thrown away. Nothing here writes
# to the repository it is testing, and nothing here runs a git command that
# writes — including inside the fixtures, which have no .git at all unless a
# test needs one.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

# Strip the SGR codes so a row can be matched by its verdict word. Without
# this every assertion below has to embed escape sequences, and a test that is
# unreadable is a test nobody maintains.
plain() { printf '%s\n' "$1" | sed 's/\x1b\[[0-9;]*m//g'; }

# rowof <output> <needle> — the verdict of the doctor row mentioning <needle>,
# or the empty string when no row mentions it. Distinguishing "FAIL" from
# "absent" matters: a check that silently stopped running looks like a pass.
rowof() {
  plain "$1" | grep -F -- "$2" | grep -oE '(PASS|FAIL|SKIP)' | head -1
}

# A repository skeleton with nothing in it but the CLI and the library it
# sources. Verbs are exercised against THIS, never against $ROOT, so a bug in
# `factory` cannot damage the repo under test.
skel() {
  local P; P=$(mktemp -d "$TMP/pXXXXXX")
  mkdir -p "$P/scripts"
  cp "$ROOT/factory" "$P/factory"
  cp "$ROOT/scripts/lib.sh" "$P/scripts/lib.sh"
  echo "$P"
}

run() { ( cd "$1" || exit 1; shift; ./factory "$@" 2>&1 ); }
rc_of() { ( cd "$1" || exit 1; shift; ./factory "$@" >/dev/null 2>&1 ); echo $?; }

# A `source=` directive resolves against the working directory, so the lint has
# to run from the repo root or it reports SC1091 on files that are plainly
# there — a finding about this test's cwd dressed up as one about the script.
# (The comment above deliberately does not open with the linter's own name:
#  a line starting "# shellcheck ..." is read as a malformed directive.)
sc() { ( cd "$ROOT" || exit 1; shellcheck -x "$@" ); }

echo "S22 · factory"

# --- usage ---------------------------------------------------------------
# NOTE which verbs are tested here. `board`, `rebuild` and `doctor` genuinely
# take no arguments, so calling them with none is correct usage, not an error;
# demanding usage from them would make the CLI unusable. The verbs that NEED
# an argument are `card` and `query`, and those are the ones asserted.
P=$(skel)
out=$(run "$P")
contains "S22.1  no verb prints usage"                 "usage: factory" "$out"
eq       "S22.2  ...and exits nonzero"                 2 "$(rc_of "$P")"
out=$(run "$P" card)
contains "S22.3  'card' with no id prints usage"       "usage: factory" "$out"
eq       "S22.4  ...and exits nonzero"                 2 "$(rc_of "$P" card)"
out=$(run "$P" query)
contains "S22.5  'query' with no terms prints usage"   "usage: factory" "$out"
eq       "S22.6  ...and exits nonzero"                 2 "$(rc_of "$P" query)"
eq       "S22.7  every verb is named in the usage text" 5 \
         "$(printf '%s\n' "$out" | grep -cE '^ *(usage: factory|factory) (board|rebuild|doctor|card|query)')"

# --- an unknown verb is refused, by name ---------------------------------
out=$(run "$P" frobnicate)
contains "S22.8  unknown verb is refused"              "unknown verb 'frobnicate'" "$out"
contains "S22.9  ...with the usage text alongside it"  "usage: factory" "$out"
eq       "S22.10 ...and exits nonzero"                 2 "$(rc_of "$P" frobnicate)"
# An unknown OPTION is a different mistake and gets its own sentence.
contains "S22.11 unknown option to board is refused"   "unknown option" "$(run "$P" board --xml)"

# --- board with src/factory/board.py absent ------------------------------
# The module is written by a different card. Until it lands, every board verb
# has to say what is missing. A traceback here would send the reader into
# Python to find out that a file they could have checked with `ls` is absent.
out=$(run "$P" board)
contains "S22.12 board names the missing module"       "src/factory/board.py" "$out"
contains "S22.13 ...says it is not in this clone"      "not in this clone" "$out"
contains "S22.14 ...and says what to do next"          "./factory rebuild" "$out"
eq       "S22.15 ...no Python traceback" 0 \
         "$(printf '%s\n' "$out" | grep -cE 'Traceback|ModuleNotFoundError|File \"<string>\"')"
eq       "S22.16 ...exits nonzero"                     1 "$(rc_of "$P" board)"
eq       "S22.17 board --json fails the same way"      1 "$(rc_of "$P" board --json)"
eq       "S22.18 rebuild fails the same way"           1 "$(rc_of "$P" rebuild)"
# A rebuild that could not run leaves no trace of having been attempted.
eq       "S22.19 ...and creates no .board/ to wonder about later" \
         "absent" "$([ -e "$P/.board" ] && echo present || echo absent)"

# --- board with the module present ---------------------------------------
# A stand-in implementing the agreed contract — build_index(repo, db_path),
# board(repo, db_path), tasks(db_path, *, story, status) — so the bridge from
# bash into Python is tested against the signatures, not against a mock of
# `factory` itself.
B=$(skel)
mkdir -p "$B/src/factory" "$B/tasks/password-reset" "$B/tasks/ledger"
: > "$B/src/factory/__init__.py"
cat > "$B/src/factory/board.py" <<'PY'
"""Stand-in for the real src/factory/board.py: same three signatures."""
from __future__ import annotations

import json
import sqlite3
from pathlib import Path


def _rows(repo: Path) -> list[dict]:
    out = []
    for f in sorted((repo / "tasks").rglob("*.md")):
        fm: dict[str, str] = {}
        lines = f.read_text().splitlines()
        if lines and lines[0] == "---":
            for line in lines[1:]:
                if line == "---":
                    break
                k, _, v = line.partition(":")
                fm[k.strip()] = v.strip().strip('"')
        out.append({
            "id": fm.get("task", f.name[:4]),
            "story": fm.get("story", "(no story)"),
            "title": fm.get("title", ""),
            "status": fm.get("status", "open"),
            "priority": int(fm.get("tier", "1") or 1),
            "review_cycles": int(fm.get("cycles", "0") or 0),
        })
    return out


def build_index(repo: Path, db_path: Path) -> None:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(db_path)
    con.execute("create table if not exists task (id text primary key, row text)")
    con.execute("delete from task")
    con.executemany(
        "insert into task values (?, ?)",
        [(r["id"], json.dumps(r)) for r in _rows(repo)],
    )
    con.commit()
    con.close()


def tasks(db_path: Path, *, story=None, status=None) -> list[dict]:
    con = sqlite3.connect(db_path)
    rows = [json.loads(r[0]) for r in con.execute("select row from task order by id")]
    con.close()
    if story is not None:
        rows = [r for r in rows if r["story"] == story]
    if status is not None:
        rows = [r for r in rows if r["status"] == status]
    return rows


def board(repo: Path, db_path: Path) -> dict:
    t = tasks(db_path)
    return {"repo": str(repo), "count": len(t), "tasks": t}
PY
cat > "$B/tasks/password-reset/0003-token-expiry.md" <<'MD'
---
task: "0003"
story: password-reset
title: Token expiry validation
tier: 1
cycles: 2
status: in-review
---
MD
cat > "$B/tasks/ledger/0005-ledger.md" <<'MD'
---
task: "0005"
story: ledger
title: Decision ledger rows
tier: 2
status: open
---
MD

out=$(run "$B" board)
eq       "S22.20 board on a real index exits 0"        0 "$(rc_of "$B" board)"
contains "S22.21 ...builds the index it did not find"  "building it" "$out"
contains "S22.22 ...groups by story"                   "password-reset" "$out"
contains "S22.23 ...shows the task id"                 "0003" "$out"
contains "S22.24 ...shows the title"                   "Token expiry validation" "$out"
contains "S22.25 ...shows the status"                  "in-review" "$out"
contains "S22.26 ...shows the priority"                "pri 1" "$out"
contains "S22.27 ...shows the review cycles"           "2 review cycle(s)" "$out"
contains "S22.28 ...and the second story too"          "ledger" "$out"
eq       "S22.29 the index landed where ADR-0007 put it" \
         "present" "$([ -f "$B/.board/board.db" ] && echo present || echo absent)"

# --json is the raw index, and it has to be parseable by something other than
# a human. If it is not valid JSON the flag is a lie.
js=$(run "$B" board --json)
eq       "S22.30 --json emits valid JSON"              0 \
         "$(printf '%s' "$js" | jq -e . >/dev/null 2>&1; echo $?)"
eq       "S22.31 ...carrying both tasks"               2 "$(printf '%s' "$js" | jq -r '.count')"
eq       "S22.32 rebuild is idempotent"                0 "$(rc_of "$B" rebuild)"

# --- doctor on a deliberately broken clone -------------------------------
# One knob removed from factory.conf, one owned path that does not exist, and
# no oracle at all. All three are ways a fresh clone dies on its first run, and
# doctor has to name each of them rather than reporting a single "unhealthy".
K=$(skel)
mkdir -p "$K/scripts" "$K/src" "$K/review"
printf 'requirements/\nscripts/\n' > "$K/scripts/product-owned.txt"
printf 'src/\n'                    > "$K/scripts/delivery-owned.txt"
printf 'review/\n'                 > "$K/scripts/qa-owned.txt"
# MAX_REVIEW_CYCLES is deliberately absent. qa.sh dereferences it under set -u.
cat > "$K/factory.conf" <<'CONF'
BUILD_CMD="true"
TYPECHECK_CMD="true"
LINT_CMD="true"
UNIT_CMD="true"
ACCEPT_DIR="tests/acceptance"
ACCEPT_PATTERN="test_req_*.py"
MAX_ITER=5
MAX_SECONDS=14400
SOFT_TOKENS=350000
CONF

out=$(run "$K" doctor)
eq       "S22.33 a broken clone is NOT READY"          1 "$(rc_of "$K" doctor)"
contains "S22.34 ...and says so in one line"           "VERDICT" "$out"
contains "S22.35 ...NOT READY, not a number to decode" "NOT READY" "$out"
# the missing owned path, by name
eq       "S22.36 the absent owned path is a FAIL"      "FAIL" "$(rowof "$out" 'requirements/')"
contains "S22.37 ...and says the clone is incomplete"  "does not exist" "$out"
eq       "S22.38 a present owned path is a PASS"       "PASS" "$(rowof "$out" 'qa: review/')"
# the missing factory.conf knob, by name
eq       "S22.39 the absent knob is a FAIL"            "FAIL" "$(rowof "$out" 'MAX_REVIEW_CYCLES')"
contains "S22.40 ...and names the failure mode"        "set -u aborts" "$out"
eq       "S22.41 a knob that IS defined passes"        "PASS" "$(rowof "$out" 'SOFT_TOKENS')"
# the missing oracle
eq       "S22.42 a missing checks.sh is a FAIL"        "FAIL" "$(rowof "$out" 'checks.sh')"
eq       "S22.43 a missing ralph.sh is a FAIL"         "FAIL" "$(rowof "$out" 'ralph.sh')"
# git, in a directory that is not a repository at all
eq       "S22.44 git unusable is a FAIL"               "FAIL" "$(rowof "$out" 'git is usable here')"
contains "S22.45 ...said loudly, naming what goes vacuous" "ratchets" "$out"
# doctor takes no arguments, so calling it with none is not a usage error
eq       "S22.46 'doctor' with no args is not a usage error" 0 \
         "$(printf '%s\n' "$out" | grep -c 'usage: factory')"

# An empty knob is as dead as an absent one and must not pass.
E=$(skel); cp "$K/scripts"/*-owned.txt "$E/scripts/"
sed 's/^MAX_ITER=5$/MAX_ITER=/' "$K/factory.conf" > "$E/factory.conf"
printf 'MAX_REVIEW_CYCLES=3\n' >> "$E/factory.conf"
eq       "S22.47 a knob defined empty is a FAIL" "FAIL" \
         "$(rowof "$(run "$E" doctor)" 'MAX_ITER')"

# --- SKIP, not FAIL, for a check this account cannot perform -------------
# verify-ownership.sh's rule, and the reason for it: a false negative sends
# someone to re-run a setup step that already succeeded, and the second run is
# the one that breaks something.
S=$(skel)
mkdir -p "$S/locked"
printf 'locked/secret.txt\n' > "$S/scripts/product-owned.txt"
printf 'src/\n'              > "$S/scripts/delivery-owned.txt"
printf 'review/\n'           > "$S/scripts/qa-owned.txt"
chmod 000 "$S/locked"
if [ "$(id -u)" -eq 0 ]; then
  chmod 755 "$S/locked"
  ok "S22.48 (running as root — no path is unreadable, so SKIP cannot be provoked)"
  ok "S22.49 (same)"
else
  sout=$(run "$S" doctor)
  chmod 755 "$S/locked"
  eq     "S22.48 an unstattable path is SKIP, not FAIL" "SKIP" "$(rowof "$sout" 'locked/secret.txt')"
  contains "S22.49 ...and says whose account could not see it" "cannot stat from" "$sout"
fi
# The sourced-but-not-executable case is the same rule applied to a file mode:
# scripts/lib.sh is 644 BY DESIGN ("Sourced, never executed"), so demanding +x
# on it would be a fabricated failure, and chmod +x to silence it a real
# regression. Asserted against the real repo, where that file lives.
rout=$(run "$ROOT" doctor)
eq       "S22.50 a sourced 644 library is a PASS, not a FAIL" \
         "PASS" "$(rowof "$rout" 'scripts/lib.sh')"
contains "S22.51 ...and says why +x is not required" "+x is not required" "$rout"

# --- doctor on the real repository ---------------------------------------
# This asserted "the real repo has no remote, and doctor FAILs it", which locked
# a temporary condition in as the expected one: it failed the moment somebody
# ran setup/30-remote.sh and pushed, which is the correct end state. What doctor
# owes us is that it reports whichever state is TRUE, so that is what is checked.
rrow="$(rowof "$rout" 'a remote is configured')"
if git -C "$ROOT" remote get-url origin >/dev/null 2>&1; then
  eq       "S22.52 with a remote configured, doctor PASSes it" "PASS" "$rrow"
  nrem=$(git -C "$ROOT" ls-remote --heads origin 2>/dev/null | wc -l)
  if [ "$nrem" -gt 0 ]; then
    ok "S22.53 ...and the remote actually has refs"
  else
    no "S22.53 ...and the remote actually has refs (none)"
  fi
else
  eq       "S22.52 with no remote, doctor FAILs it" "FAIL" "$rrow"
  contains "S22.53 ...and says nothing has left this box" "HAS EVER LEFT THIS BOX" "$rout"
  contains "S22.54 ...and that there is no backup"        "no backup" "$rout"
  contains "S22.55 ...and how to fix it"                  "setup/30-remote.sh" "$rout"
fi
contains "S22.56 the oracle is one of the checks"       "./checks.sh exits 0" "$rout"
contains "S22.57 doctor points at verify-ownership rather than repeating it" \
         "setup/verify-ownership.sh" "$rout"
contains "S22.58 every required tool is checked"        "tool: shellcheck" "$rout"
eq       "S22.59 ...all eight of them" 8 \
         "$(plain "$rout" | grep -cE '(PASS|FAIL|SKIP)  tool: ')"
contains "S22.60 doctor ends with a one-line verdict"   "VERDICT" "$rout"

# --- card ----------------------------------------------------------------
# Against a FIXTURE, not against this repo.
#
# These six assertions ran `factory card 0001` in $ROOT and expected
# tasks/status-parser/0001-parse-status.md — a demo task that was cleared from
# this repo long ago, so they had been failing on the repo's contents rather
# than on the CLI's behaviour. A test that breaks when unrelated files are
# deleted is testing the wrong thing.
CARDP=$(mktemp -d "$TMP/cardXXXXXX"); rmdir "$CARDP"
"$ROOT/setup/scaffold.sh" "$CARDP" --type python >/dev/null 2>&1
cp "$ROOT/factory" "$CARDP/" 2>/dev/null || true
mkdir -p "$CARDP/tasks/status-parser" "$CARDP/logs/tasks"
cat > "$CARDP/tasks/status-parser/0001-parse-status.md" <<'MD'
---
task: "0001"
story: status-parser
title: Parse status
claims: [REQ-001]
files: [src/parse.py]
tier: 1
depends_on: []
---

## What this task does

Parse status.
MD
printf -- '- 0001 · Parse status · REQ-001 · merged
' > "$CARDP/logs/tasks/index.md"
cat > "$CARDP/logs/tasks/0001-parse-status.md" <<'MD'
---
card: "0001"
req_ids: [REQ-001]
status: merged
---
MD
cout=$(run "$CARDP" card 0001)
contains "S22.61 card finds the brief"      "tasks/status-parser/0001-parse-status.md" "$cout"
contains "S22.62 card finds the task log"   "logs/tasks/0001-parse-status.md" "$cout"
contains "S22.63 card shows the story"      "status-parser" "$cout"
contains "S22.64 card shows the REQs claimed" "REQ-001" "$cout"
contains "S22.65 card prints the brief itself" "## What this task does" "$cout"
contains "S22.66 card reports its indexed row, or why there is none" "indexed" "$cout"
eq       "S22.67 CARD-0001, 0001 and 1 are the same card" \
         "$(run "$ROOT" card CARD-0001)" "$(run "$ROOT" card 1)"
contains "S22.68 a card id that is not a number is refused" "not a card id" \
         "$(run "$ROOT" card wibble)"
contains "S22.69 a card that does not exist says so"  "no card 9999" \
         "$(run "$ROOT" card 9999)"

# --- query ---------------------------------------------------------------
# A thin front for scripts/handover.sh, deliberately: the bundle's search
# semantics are decided in one place. No match exits 0 — absence is an answer.
eq       "S22.70 query with no match still exits 0" 0 "$(rc_of "$ROOT" query zzqqxx-no-such-term)"
contains "S22.71 ...and says nothing has been tried" "nothing has been tried here" \
         "$(run "$ROOT" query zzqqxx-no-such-term)"
contains "S22.72 query without handover.sh says what it needs" "scripts/handover.sh" \
         "$(run "$P" query anything)"

# --- invariants ----------------------------------------------------------
# Uses -E: the BRE version of this pattern matches the literal string
# 'curl|wget|http' and always reports 0. Same trap as S1.6.
eq "S22.73 no network reachable from factory" 0 "$(grep -cE 'curl|wget|http' "$ROOT/factory" || true)"
eq "S22.74 no model call either" 0 "$(grep -cE 'claude|anthropic' "$ROOT/factory" || true)"
# doctor asks git questions and never tells it anything. A write here would be
# the harness leaking commits into the repo it is supposed to be inspecting.
eq "S22.75 factory runs no git command that writes" 0 \
   "$(grep -cE 'git (add|commit|push|reset|checkout|rm|mv|tag|merge|rebase|stash|clean|fetch|pull)' \
      "$ROOT/factory" || true)"
exits "S22.76 shellcheck -x is clean" 0 sc factory
eq "S22.77 ...without a single suppression directive" 0 \
   "$(grep -c 'shellcheck disable' "$ROOT/factory" || true)"
exits "S22.78 this test file is shellcheck -x clean too" 0 sc demo/t/s22-factory-cli.sh

summary
