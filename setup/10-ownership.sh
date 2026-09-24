#!/usr/bin/env bash
# ============================================================================
#  10-ownership.sh — apply the ownership matrix (STRUCTURE.md §6).
#
#  THE ROOT DIRECTORY IS THE WHOLE PROBLEM. Write permission on a *directory*
#  grants unlink and rename of any file in it regardless of that file's own
#  mode. STATUS.md is delivery-owned and sits at the repo root, so delivery
#  needs write on `.` — and could therefore
#
#        mv checks.sh /tmp && cp forged checks.sh
#
#  walking straight past a perfect 0755 product:product on the file itself.
#  The fix is the sticky bit: with `chmod +t .`, delivery can create and
#  delete files IT OWNS and nothing else. Audit finding B2.
#
#  The product list is read from scripts/product-owned.txt — the same file
#  gate 8 diffs against and setup/20-claude-config.sh builds its deny rules
#  from. One list, three consumers, no drift (audit B3). Every path in it must
#  exist: a typo that silently skipped a path would leave that path writable
#  while every test still passed.
#
#  Idempotent: chown and chmod are assignments, not increments. Content is
#  never touched, so running it on a dirty tree cannot destroy work.
#
#  Usage: sudo setup/10-ownership.sh [repo-root]
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${1:-$HERE/..}" && pwd)"
PRODUCT=product
DELIVERY=delivery

OWNED="$ROOT/scripts/product-owned.txt"
DOWNED="$ROOT/scripts/delivery-owned.txt"
QOWNED="$ROOT/scripts/qa-owned.txt"

# Runtime artefacts delivery creates itself, chowned only if present — the
# hook writes .hardcap mid-round, and a setup script must not care whether a
# round happens to be in flight.
#
# The tool caches are here because `delivery` runs the oracle: pytest, mypy
# and ruff all write into them, and a product-owned cache directory turns
# every gate into a warning storm at best and a failure at worst.
# .board is the DERIVED index (ADR-0007) and .ralph the loop's own logs.
# Both are gitignored build artefacts, not part of the permission boundary:
# any identity that can rebuild the index must be able to write it, and
# nothing in them is authoritative — delete either and it regenerates.
RUNTIME=(.hardcap .pytest_cache .mypy_cache .ruff_cache .board .ralph)

# read_list <file> — non-empty, non-comment lines.
read_list() { grep -v '^[[:space:]]*#' "$1" | grep -v '^[[:space:]]*$' || true; }

# --- 1. validate both lists BEFORE touching anything -------------------
# Before the root check too, so `10-ownership.sh` names a broken list even
# when it is run without sudo.
for f in "$OWNED" "$DOWNED" "$QOWNED"; do
  [ -f "$f" ] || { echo "FAIL: $f is missing — it is the source of truth for ownership" >&2; exit 1; }
done

missing=""
while IFS= read -r p; do
  [ -e "$ROOT/$p" ] || missing="$missing  $p"$'\n'
done < <(read_list "$OWNED"; read_list "$DOWNED"; read_list "$QOWNED")
if [ -n "$missing" ]; then
  echo "FAIL: paths listed for ownership do not exist in $ROOT:" >&2
  printf '%s' "$missing" >&2
  echo "Fix the list or create the path. Skipping it silently would leave it writable." >&2
  exit 1
fi
echo "  ok   every listed path exists"

# --- 2. root --------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || {
  echo "FAIL: run this as root (sudo setup/10-ownership.sh) — chown needs it" >&2
  exit 1
}
for u in "$PRODUCT" "$DELIVERY"; do
  id -u "$u" >/dev/null 2>&1 || { echo "FAIL: user $u does not exist — run setup/00-users.sh first" >&2; exit 1; }
done

cd "$ROOT" || exit 1

# --- 3. default deny ---------------------------------------------------
# Everything becomes product's, then the delivery list is handed back. A path
# nobody thought about (a new top-level file, a stray artefact) therefore ends
# up unwritable by delivery rather than writable by accident.
chown -R "$PRODUCT:$PRODUCT" .
chmod -R o-w .
echo "  ok   default: everything product:product, world-unwritable"

# --- 4. delivery's trees -----------------------------------------------
while IFS= read -r p; do
  chown -R "$DELIVERY:$DELIVERY" "$p"
  # GROUP-WRITABLE, deliberately. Merging touches both product-owned and
  # delivery-owned paths, so no single identity can do it — and only the human
  # may merge (invariant 2). The human is in both groups; delivery is in
  # neither of product's. Without g+w here, nobody on the box can merge a card.
  chmod -R u+rwX,g+rwX,o+rX,o-w "$p"
  find "$p" -type d -exec chmod g+s {} + 2>/dev/null || true
  echo "  ok   $p → $DELIVERY:$DELIVERY"
done < <(read_list "$DOWNED")
for p in "${RUNTIME[@]}"; do
  [ -e "$p" ] || continue
  chown -R "$DELIVERY:$DELIVERY" "$p"
  echo "  ok   $p → $DELIVERY:$DELIVERY (runtime artefact)"
done

# --- 5. product's paths ------------------------------------------------
# go-w is the point: delivery is "other" here and must not have write on any
# of it. go+rX keeps it readable and keeps the scripts runnable — delivery
# executes checks.sh on every round.
# review/ is qa's. delivery gets read only: a worker that could write its own
# review could write its own [READY].
while IFS= read -r p; do
  chown -R "qa:qa" "$p"
  chmod -R u+rwX,g+rX,o+rX,go-w "$p"
  echo "  ok   $p → qa:qa (delivery read-only)"
done < <(read_list "$QOWNED")

while IFS= read -r p; do
  chown -R "$PRODUCT:$PRODUCT" "$p"
  chmod -R u+rwX,go+rX,go-w "$p"
  echo "  ok   $p → $PRODUCT:$PRODUCT, go-w"
done < <(read_list "$OWNED")

# --- 6. THE ROOT DIRECTORY — finding B2 --------------------------------
# product owns it, group delivery can write it, sticky stops delivery
# touching anything it does not own. Without the +t this entire script is
# theatre.
chown "$PRODUCT:$DELIVERY" .
chmod 1775 .
echo "  ok   .  → $PRODUCT:$DELIVERY 1775 (sticky — delivery may only unlink its own files)"

# --- 7. .git ------------------------------------------------------------
# delivery commits, so it needs to write objects, refs and the index. Ownership
# stays with product and the group carries the access; setgid keeps new
# directories in group delivery. Push protection is NOT here — it is the
# pre-receive hook on the bare remote (setup/30-remote.sh), because anything
# inside a repo delivery can write is advice, not enforcement.
if [ -d .git ]; then
  chgrp -R "$DELIVERY" .git
  chmod -R g+w .git
  find .git -type d -exec chmod g+s {} +
  echo "  ok   .git → group $DELIVERY, group-writable, setgid"
elif [ -e .git ]; then
  echo "  warn .git is a file (linked worktree) — run this in the main checkout too" >&2
fi

echo
echo "ownership applied. Verify with: setup/verify-ownership.sh"
