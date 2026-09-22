#!/usr/bin/env bash
# S2 — gate 9: per-file cap, manifest/aggregate/handbook ratchets.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
G="$ROOT/scripts/check-doc-budgets.sh"

echo "S2 · gate 9 — doc budgets"

# bytes(n) -> a file of exactly n bytes, so tok() is ceil(n/4) exactly.
bytes() { head -c "$1" /dev/zero | tr '\0' 'x' > "$2"; }

setup() {  # a fresh fixture repo with a committed main to ratchet against
  local d="$1"
  rm -rf "$d"; mkdir -p "$d/knowledge"; cd "$d" || exit 1
  git init -q -b main
  git config user.email f@t; git config user.name f
  : > knowledge/index.md; : > CLAUDE.md; : > constitution.md
  git add -A; git commit -q -m init
}

# --- 9a: absolute, no ratchet ------------------------------------------
setup "$TMP/a"
bytes 3199 knowledge/small.md                     # 800 tok exactly
exits "S2.1  799/800 tok file → passes" 0 "$G"

bytes 3204 knowledge/big.md                       # 801 tok
out=$("$G" 2>&1); rc=$?
eq       "S2.2  801 tok file → fails" 1 "$rc"
contains "S2.3  failure says to split the concept" "split this into two concepts" "$out"
contains "S2.4  failure names the file" "big.md" "$out"

# --- 9b: the manifest is ratcheted, not absolute ------------------------
setup "$TMP/b"
bytes 14000 knowledge/index.md                    # 3500 tok, over the 3000 cap
git add -A; git commit -q -m "manifest already over on main"
out=$("$G" 2>&1); rc=$?
eq       "S2.5  manifest over cap but UNCHANGED → passes" 0 "$rc"
contains "S2.6  ...and raises [SCOPE:P2]" "[SCOPE:P2]" "$out"

bytes 14400 knowledge/index.md                    # 3600 tok — this task made it worse
out=$("$G" 2>&1); rc=$?
eq       "S2.7  manifest over cap and WORSENED → fails" 1 "$rc"
contains "S2.8  failure shows both numbers" "3500 → 3600" "$out"

bytes 13600 knowledge/index.md                    # 3400 — improved, still over
out=$("$G" 2>&1); rc=$?
eq       "S2.9  improved but still over → passes" 0 "$rc"
contains "S2.10 ...and still raises [SCOPE:P2]" "[SCOPE:P2]" "$out"

# --- 9c/9d ---------------------------------------------------------------
setup "$TMP/c"
bytes 20000 CLAUDE.md                             # 5000 tok, over the 4000 cap
out=$("$G" 2>&1); rc=$?
eq       "S2.11 CLAUDE.md over its 4k cap and worsened → fails" 1 "$rc"
contains "S2.12 failure names CLAUDE.md" "9d CLAUDE.md" "$out"

setup "$TMP/d"
out=$("$G" 2>&1); rc=$?
eq       "S2.13 absent platform.md counts as 0, no crash under set -u" 0 "$rc"
contains "S2.14 aggregate is reported" "9c aggregate" "$out"

# --- edges ---------------------------------------------------------------
setup "$TMP/e"; rm -rf knowledge
exits "S2.15 no knowledge/ at all → passes, nullglob handled" 0 "$G"

# A repo with no commits has nothing to ratchet against. 9a must still apply.
rm -rf "$TMP/f"; mkdir -p "$TMP/f/knowledge"; cd "$TMP/f" || exit 1; git init -q -b main
bytes 3204 knowledge/big.md
out=$("$G" 2>&1); rc=$?
eq       "S2.16 no commits yet → 9a still enforced" 1 "$rc"
contains "S2.17 ...and the ratchets are skipped with a note" "ratchets skipped" "$out"

# B1: the oracle must ignore BASE_REF entirely. delivery runs ralph.sh which
# spawns checks.sh, so a trusted env var would be an agent-controlled bypass.
setup "$TMP/g"
bytes 14000 knowledge/index.md
git add -A; git commit -q -m over
bytes 14400 knowledge/index.md
out=$(BASE_REF=nonexistent-ref "$G" 2>&1); rc=$?
eq  "S2.18 BASE_REF=garbage cannot disable the ratchet (finding B1)" 1 "$rc"

cd "$ROOT" || exit 1
hits=$(grep -cE 'claude|anthropic|curl|wget|http' "$G" || true)
eq  "S2.19 gate 9 makes no network or model call" 0 "$hits"

summary
