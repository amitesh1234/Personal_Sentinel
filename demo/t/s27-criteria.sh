#!/usr/bin/env bash
# ============================================================================
#  s27 — the criteria belong to the QA lead, not to product.
#
#  check-intake.sh used to refuse a story with no criteria. It must not any
#  more: product writes the requirement's SHAPE, the QA lead writes the
#  criteria, and the criteria are checked after the QA lead has written them.
#  The two scripts have to disagree about whose job it is, in exactly one way.
# ============================================================================
set -uo pipefail
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
is() { [ "$2" = "$3" ] && ok "$1" || no "$1 (got '$2', want '$3')"; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
D="$(mktemp -d)"; trap 'rm -rf "$D"' EXIT
cd "$D" || exit 1
mkdir -p requirements tasks/s review scripts src
cp "$ROOT"/scripts/check-intake.sh "$ROOT"/scripts/check-criteria.sh "$ROOT"/scripts/lib.sh scripts/
git init -q -b main . ; git config user.email t@t ; git config user.name t

printf '# Story: s\n\n**REQ-001** WHEN a document is stored THE SYSTEM SHALL return an id\n' > requirements/s.md
printf -- '---\nstory: s\nclaims: [REQ-001]\nfiles: [src/store.py]\n---\nStore it.\n' > tasks/s/0001-store.md
git add -A && git commit -qm seed

./scripts/check-intake.sh s >/dev/null 2>&1
is "intake passes a story whose criteria are not written yet" "$?" "0"
./scripts/check-criteria.sh s >/dev/null 2>&1
is "check-criteria refuses that same story" "$?" "1"

{ printf '# Acceptance criteria — s\n\n'
  printf '**REQ-001** WHEN a document is stored THE SYSTEM SHALL return an id\n'
  printf -- '- storing a document returns a non-empty string\n'
  printf -- '- storing the same text twice returns two different ids\n'; } > review/criteria-s.md
./scripts/check-criteria.sh s >/dev/null 2>&1
is "check-criteria passes once the QA lead has written them" "$?" "0"
# Capture, then grep. Piping into `grep -q` closes the pipe as soon as it
# matches, the script upstream dies of SIGPIPE, and pipefail reports 141 — so
# the assertion failed on a behaviour that was working.
OUT="$(./scripts/check-criteria.sh s 2>&1)"
case "$OUT" in *"criteria from review/criteria-s.md"*) is "it says which file it read" "0" "0";;
                *) is "it says which file it read" "1" "0";; esac

{ printf '# Acceptance criteria — s\n\n'
  printf '**REQ-001** WHEN a document is stored THE SYSTEM SHALL return an id\n'
  printf -- '- is fast\n'; } > review/criteria-s.md
./scripts/check-criteria.sh s >/dev/null 2>&1
is "a criterion naming no observable is refused in the new file too" "$?" "1"

rm -f review/criteria-s.md
{ printf '# Story: s\n\n'
  printf '**REQ-001** WHEN a document is stored THE SYSTEM SHALL return an id\n'
  printf -- '- storing a document returns a non-empty string\n'; } > requirements/s.md
./scripts/check-criteria.sh s >/dev/null 2>&1
is "a story written before the split still passes" "$?" "0"
OUT="$(./scripts/check-criteria.sh s 2>&1)"
case "$OUT" in *"pre-split story"*) is "and is labelled pre-split, not silently accepted" "0" "0";;
                *) is "and is labelled pre-split, not silently accepted" "1" "0";; esac

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
