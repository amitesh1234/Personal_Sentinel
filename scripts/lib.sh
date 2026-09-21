#!/usr/bin/env bash
# ============================================================================
#  lib.sh — helpers shared by every gate script.
#
#  Sourced, never executed. Exists so the frontmatter parser and the token
#  counter are written once instead of three times.
#
#  NOTHING here may touch the network or call a model. Gate scripts inherit
#  that guarantee by sourcing this file and nothing else.
# ============================================================================

fail() { echo "FAIL: $*" >&2; exit 1; }
warn() { echo "  [SCOPE:P2] $*" >&2; }
step() { echo; echo "── $* ────────────────────────────"; }

# --- tokens -----------------------------------------------------------
# ceil(bytes / 4). Deterministic, offline, zero dependencies. Not the true
# token count — consistently wrong in the same direction, which is what a
# budget needs: comparability across files and over time. See ADR-0002.
# Caps are tuned against THIS metric; changing it means re-baselining them all.
tok() {           # tok <file>  — absent counts as 0 (gate 9c sums optional files)
  [ -f "$1" ] || { echo 0; return; }
  local b; b=$(wc -c < "$1")
  echo $(( (b + 3) / 4 ))
}

# Use this wherever the file MUST exist. tok() returning 0 for a missing path
# is right for optional inputs and dangerous everywhere else: a typo'd path
# would count as 0 and sail through its budget.
tok_required() {  # tok_required <file>
  [ -f "$1" ] || fail "expected a file at '$1' and found none"
  tok "$1"
}

tok_stdin() {     # tok_stdin  < data      — lets the ratchet measure git show
  local b; b=$(wc -c)
  echo $(( (b + 3) / 4 ))
}

# --- frontmatter ------------------------------------------------------
# Read one YAML frontmatter value. Empty if the key or the block is absent.
# Deliberately not a YAML parser: the only shapes we accept are `key: value`
# and `key: [a, b]`, and anything else should be visible as missing rather
# than silently half-parsed.
fm() {            # fm <file> <key>
  [ -f "$1" ] || return 0
  awk -v k="$2" '
    NR==1 && $0!="---" { exit }
    NR>1 && $0=="---"  { exit }
    NR>1 {
      if (index($0, k ": ")==1 || $0 == k ":") {
        sub("^" k ": *", "")
        gsub(/^["'\'']|["'\'']$/, "")
        print; exit
      }
    }
  ' "$1"
}

# --- ratchet ----------------------------------------------------------
# A repo-level budget that fails a card ONLY if that card made it worse.
# Pre-existing debt raises [SCOPE:P2] and lets the card through — otherwise
# one agent's mess halts every unrelated card until someone does a cleanup.
#
# Returns 0 (pass) or 1 (fail); prints its reasoning either way.
ratchet() {       # ratchet <label> <path> <cap> <base-ref>
  local label="$1" path="$2" cap="$3" base="$4" cur prev
  cur=$(tok "$path")
  if [ "$cur" -le "$cap" ]; then
    echo "  ok   $label: $cur/$cap tok"
    return 0
  fi
  if ! git rev-parse --verify -q "$base" >/dev/null 2>&1; then
    echo "FAIL: $label is $cur/$cap tok and base ref '$base' cannot be resolved" >&2
    return 1
  fi
  prev=$(git show "$base:$path" 2>/dev/null | tok_stdin)
  if [ "$cur" -gt "$prev" ]; then
    echo "FAIL: $label $prev → $cur tok, cap $cap. This card made it worse." >&2
    return 1
  fi
  warn "$label is $cur/$cap tok (pre-existing, not worsened by this card)"
  return 0
}

# --- base ref ---------------------------------------------------------
# BASE IS HARDCODED AND NEVER READ FROM THE ENVIRONMENT.
# ralph.sh runs as `delivery` and invokes checks.sh as a child, so any env var
# the oracle trusts is an agent-controlled kill switch: BASE_REF=nope would
# disable the path guard and both ratchets. Audit finding B1.
#
# The only legitimate skip is a repo with no commits at all.
base_ref() {
  local base=main
  if git rev-parse --verify -q "$base" >/dev/null 2>&1; then
    echo "$base"; return 0
  fi
  if ! git rev-parse --verify -q HEAD >/dev/null 2>&1; then
    return 1          # no commits yet — caller skips, prints a note
  fi
  fail "cannot resolve base ref '$base' in a repository that has commits"
}
