#!/usr/bin/env bash
# ============================================================================
#  status-lint.sh — schema lint for STATUS.md. Runs before every round.
#
#  STATUS.md is the only thing that crosses between fresh sessions, so its
#  schema is load-bearing: a round that starts from a file missing a section
#  starts blind. This script is deterministic, offline, and contains no model
#  call — it sources lib.sh and nothing else, inheriting that guarantee.
#
#  IT LINTS STRUCTURE, NEVER QUALITY. A missing section is detectable; a vague
#  bullet is not. Every check here is a yes/no question about the shape of the
#  file. Judging the prose would need a model, which would put one inside a
#  gate — so the rule is: fix the schema, not the style.
#
#  Usage: status-lint.sh <file>     exit 0 = mergeable shape, 1 = problems
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$HERE/lib.sh"

# The seven sections. Order here is the order they are reported in.
SECTIONS=(
  "Card"
  "Done"
  "Remaining"
  "Rejected approaches"
  "Assumptions"
  "Blocked"
  "Next single action"
)

# A commit SHA: 7+ hex chars, bounded so a 6-char stub cannot pass by sitting
# inside a longer run. git's own abbreviation floor is 7; below that the SHA
# is not reliably unique and cannot be resolved by the handover check.
SHA_RE='(^|[^0-9a-fA-F])[0-9a-fA-F]{7,40}([^0-9a-fA-F]|$)'

# An observable failure: a backticked test name, a path:line, or a quoted
# error string. Single quotes are deliberately NOT accepted — "didn't work,
# wasn't clean" would pair its own apostrophes and pass as a quoted string.
ANCHOR_RE="\`[^\`]+\`|\"[^\"]+\"|[[:alnum:]_./-]+:[0-9]+"

# The iteration segment is OPTIONAL, so a tag written before it existed
# still passes. P<n> stays required: an ungraded assumption is the one
# nobody can route.
ASSUME_RE='\[ASSUME:P[0-9]+(:i[0-9]+)?:REQ-[0-9]+\]'

ERRS=0
err() { ERRS=$((ERRS + 1)); echo "  status-lint: $*" >&2; }

# --- section extraction -----------------------------------------------
# Body of one section: every line after its `### ` header, up to the next one.
sec_body() {      # sec_body <file> <section>
  awk -v h="### $2" '
    /^### / { p = (h == $0); next }
    p       { print }
  ' "$1"
}

# Blank lines and HTML comments are scaffolding, not content: the template
# ships with both and must still pass.
strip_noise() {   # strip_noise  < body
  awk '
    /<!--/                  { inc = 1 }
    inc                     { if (/-->/) inc = 0; next }
    { sub(/[[:space:]]+$/, "") }
    /^[[:space:]]*$/        { next }
    { print }
  '
}

# --- entry checks -----------------------------------------------------
entry_ok() {      # entry_ok <section> <entry> <regex> <what-is-missing>
  if printf '%s' "$2" | grep -Eq -- "$3"; then
    return 0
  fi
  err "$1: $4 — '$2'"
}

# Walks a section's bullets, folding continuation lines into the bullet above
# them so a wrapped entry is judged as one entry rather than two.
check_entries() { # check_entries <section> <body> <regex> <what-is-missing>
  local sec="$1" body="$2" re="$3" what="$4" line entry=""
  if [ -z "$body" ]; then
    err "$sec: section is empty — write '- none' when there is nothing to record"
    return
  fi
  if [ "$body" = "- none" ]; then
    return
  fi
  while IFS= read -r line; do
    case "$line" in
      "- "*|"* "*)
        if [ -n "$entry" ]; then
          entry_ok "$sec" "$entry" "$re" "$what"
        fi
        entry="$line"
        ;;
      *)
        if [ -z "$entry" ]; then
          err "$sec: every entry must start with '- ' — '$line'"
        else
          entry="$entry $line"
        fi
        ;;
    esac
  done <<< "$body"
  if [ -n "$entry" ]; then
    entry_ok "$sec" "$entry" "$re" "$what"
  fi
}

# --- main -------------------------------------------------------------
main() {
  local file="${1:-}" s body line n
  if [ -z "$file" ]; then
    fail "usage: status-lint.sh <file>"
  fi
  if [ ! -f "$file" ]; then
    fail "status-lint: no file at '$file'"
  fi

  # 1 — all seven sections present.
  local missing=0
  for s in "${SECTIONS[@]}"; do
    if ! grep -Eq "^### ${s}[[:space:]]*$" "$file"; then
      err "missing section: ### $s"
      missing=1
    fi
  done
  if [ "$missing" -eq 1 ]; then
    fail "$file: $ERRS schema problem(s) — the file is not a STATUS.md yet"
  fi

  # 2 — every completed item names the commit that carries it.
  body=$(sec_body "$file" "Done" | strip_noise)
  while IFS= read -r line; do
    case "$line" in
      "- [x] "*|"- [X] "*)
        if ! printf '%s' "$line" | grep -Eq -- "$SHA_RE"; then
          err "Done: no commit SHA of 7+ hex chars — '$line'"
        fi
        ;;
    esac
  done <<< "$body"

  # 3 — every dead end names an observable failure. This is the section the
  #     next round pays for twice if it is vague, so it is the strictest.
  body=$(sec_body "$file" "Rejected approaches" | strip_noise)
  check_entries "Rejected approaches" "$body" "$ANCHOR_RE" \
    "no observable failure named (want a \`test name\`, a path:line, or a \"quoted error\")"

  # 3b — and the anchor has to be REAL.
  #
  # The rule above asks for an observable failure and then accepts any
  # backticked token as proof of one. A worker cited
  # `test_matching_ignores_case_outside_ascii` as a test it had watched fail;
  # that test has never existed in this repository. Its conclusion happened to
  # be right, which is worse, not better — the next round reads a dead end as
  # settled fact on evidence nobody can check.
  #
  # Only names that CLAIM to be checkable are checked: a `test_*` must exist in
  # the tree, a path:line must resolve to a file with that many lines. Quoted
  # error strings are left alone — an error message is not a locator and
  # demanding it still be reproducible would make the section unwritable.
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    tick='`'
    for name in $(printf '%s' "$line" | grep -oE "${tick}test_[A-Za-z0-9_]+${tick}" | tr -d "$tick"); do
      if ! grep -rqs --include='*.py' "def $name" . ; then
        err "Rejected approaches" \
            "names \`$name\` as an observed failure, but no such test exists here"
      fi
    done
    for loc in $(printf '%s' "$line" | grep -oE '[[:alnum:]_./-]+\.[a-z]+:[0-9]+'); do
      f="${loc%%:*}"; n="${loc##*:}"
      [ -f "$f" ] || { err "Rejected approaches" "cites $loc but $f does not exist"; continue; }
      [ "$(wc -l < "$f")" -ge "$n" ] 2>/dev/null || \
        err "Rejected approaches" "cites $loc but $f has fewer lines than that"
    done
  done <<< "$body"

  # 4 — every gap filled is tagged, or it cannot be tracked as a blocker.
  body=$(sec_body "$file" "Assumptions" | strip_noise)
  check_entries "Assumptions" "$body" "$ASSUME_RE" \
    "no [ASSUME:P<n>:REQ-###] tag"

  # 5 — exactly one next action. Two is a plan, and a plan does not survive
  #     a fresh context the way a single concrete step does.
  body=$(sec_body "$file" "Next single action" | strip_noise)
  if [ -z "$body" ]; then
    n=0
  else
    n=0
    while IFS= read -r line; do
      n=$((n + 1))
    done <<< "$body"
  fi
  if [ "$n" -ne 1 ]; then
    err "Next single action: must be exactly one line, found $n"
  fi

  if [ "$ERRS" -gt 0 ]; then
    fail "$file: $ERRS schema problem(s) — see above"
  fi
  echo "  ok   status schema: $file"
}

main "$@"
