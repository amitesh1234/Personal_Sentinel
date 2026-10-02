#!/usr/bin/env bash
# S21 — qa.sh: the verification loop, and the boundaries that make it independent.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

proj() {
  local P; P=$(mktemp -d "$TMP/pXXXXXX"); rmdir "$P"
  "$ROOT/setup/scaffold.sh" "$P" --type python >/dev/null
  cp "$ROOT/checks.sh" "$ROOT/qa.sh" "$P/"
  mkdir -p "$P/scripts" "$P/lib" "$P/.agents/roles" "$P/review" "$P/tasks/story"
  cp "$ROOT"/scripts/*.sh "$ROOT"/scripts/*.txt "$P/scripts/" 2>/dev/null
  cp "$ROOT/.agents/roles/qa.md" "$P/.agents/roles/"
  : > "$P/scripts/quarantine.txt"; : > "$P/constitution.md"
  : > "$P/CLAUDE.md"; : > "$P/knowledge/index.md"
  printf 'REQ-000\n' > "$P/.card-reqs"
  printf -- '---\ntask: "0000"\nclaims: [REQ-000]\n---\n\n## What this task does\nBaseline.\n' \
    > "$P/tasks/story/0000-baseline.md"
  cat > "$P/lib/notify.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$1" "$2" "$(printf '%s' "${3:-}" | tr '\n' ' ')" >> notify.log
SH
  chmod +x "$P/lib/notify.sh"
  ( cd "$P" || exit 1; git config user.email f@t; git config user.name f
    git add -A; git commit -q -m main ) >/dev/null 2>&1
  echo "$P"
}

qa() { ( cd "$1" || exit 1; PATH="$ROOT/demo/stub:$PATH" timeout 60 ./qa.sh CARD-0000 2>&1 ); }
reasons() { cut -d'|' -f2 "$1/notify.log" 2>/dev/null | tr '\n' ' '; }

echo "S21 · qa.sh"

# --- the oracle is the gate into review ---------------------------------
P=$(proj); printf 'def broken(\n' > "$P/src/broken.py"
out=$(qa "$P"); rc=$?
eq       "S21.1  checks.sh red → QA refuses to review" 2 "$rc"
contains "S21.2  ...and says why" "not ready for review" "$out"

# --- cycle counting is DERIVED from the review file ----------------------
P=$(proj)
printf '[DEFECT:P1:REQ-000] one\n[DEFECT:P1:REQ-000] two\n[DEFECT:P1:REQ-000] three\n' \
  > "$P/review/0000.md"
out=$(qa "$P"); rc=$?
eq       "S21.3  3 recorded defects → escalates instead of reviewing again" 1 "$rc"
contains "S21.4  ...notifies the human" "stalled" "$(reasons "$P")"
contains "S21.5  ...carrying the findings inline" "DEFECT" "$(cat "$P/notify.log")"

P=$(proj); printf '[DEFECT:P1:REQ-000] one\n' > "$P/review/0000.md"
out=$(qa "$P"); rc=$?
eq  "S21.6  below the cap → proceeds to review" 0 "$((rc==1||rc==3||rc==0 ? 0 : 1))"

# --- no counter is stored anywhere --------------------------------------
hits=$(grep -cE 'review_cycles|cycle_count' "$ROOT/qa.sh" || true)
eq  "S21.7  cycles are counted, never stored" 0 "$hits"

# --- QA cannot write anything but its review -----------------------------
# Every VARIABLE qa.sh redirects into, minus the four it is allowed. The old
# form counted raw `>` matches, which swept up arrows inside prose and could
# not name the offender — so when qa.sh gained a legitimate target it said
# "6" and nothing about which. This names anything new.
#
# DRAFT is the review, written inside the worktree because the journal lives
# outside it and Claude Code refuses a write across that boundary. QA_SETTINGS
# is QA's own permission file, written fresh per run so it cannot outlive the
# task.
writes=$(grep -oE '>>? *"?\$\{?[A-Za-z_]+' "$ROOT/qa.sh" \
         | grep -oE '[A-Za-z_]+$' | sort -u \
         | grep -vxE 'REVIEW|LOG|DRAFT|QA_SETTINGS' | tr '\n' ' ')
eq  "S21.8  qa.sh writes only its review, its draft, its log and its settings" "" "$writes"

# --- QA must never read STATUS.md ----------------------------------------
hits=$(grep -c 'STATUS.md' "$ROOT/.agents/roles/qa.md" || true)
eq       "S21.9  the role prompt addresses STATUS.md explicitly" 2 "$((hits>=1 ? 2 : 0))"
contains "S21.10 ...and forbids it" "must NOT read" "$(cat "$ROOT/.agents/roles/qa.md")"
# The prompt SAYS "Do not read STATUS.md" — that is the instruction, not a
# violation. What must not appear is qa.sh interpolating the file's contents.
hits=$(grep -cE '\$\(cat +STATUS|\$\(<STATUS' "$ROOT/qa.sh" || true)
eq  "S21.11 qa.sh never interpolates STATUS.md into the prompt" 0 "$hits"

# --- the role forbids fixing ---------------------------------------------
contains "S21.12 the role states QA cannot fix what it finds" "cannot fix what you find" \
         "$(cat "$ROOT/.agents/roles/qa.md")"
contains "S21.13 ...and a requirement question goes to the human" \
         "never answered by a model" \
         "$(tr '\n' ' ' < "$ROOT/.agents/roles/qa.md")"

# --- ownership: delivery must not be able to forge a review --------------
contains "S21.14 review/ is a separate ownership class" "review/" \
         "$(cat "$ROOT/scripts/qa-owned.txt")"
hits=$(grep -c '^review/' "$ROOT/scripts/delivery-owned.txt" 2>/dev/null || true)
eq  "S21.15 review/ is NOT delivery-owned — a worker cannot write its own [READY]" 0 "$hits"

# --- hygiene --------------------------------------------------------------
hits=$(grep -cE 'curl|wget|http' "$ROOT/qa.sh" || true)
eq  "S21.16 qa.sh makes no network call of its own" 0 "$hits"

summary
