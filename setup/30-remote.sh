#!/usr/bin/env bash
# ============================================================================
#  30-remote.sh — the bare remote, and the push protection on it.
#
#  Phase 1 has no forge. The remote is a bare repository on this machine, and
#  a bare repository has no branch protection of its own — so `delivery` could
#  push straight to main and merge its own work, which invariant 2 forbids.
#  hooks/pre-receive is the gate; this script installs it and then makes the
#  gate unbypassable:
#
#    · hooks/ is product-owned and NOT group-writable  → delivery cannot edit
#      or replace the hook
#    · every other directory is sticky                 → delivery cannot
#      unlink or rename product's files, including refs/heads/main, even by
#      running its own receive-pack against the directory
#    · config is product-owned 0644                    → delivery cannot add
#      itself to factory.admin
#    · receive.autogc is off                           → a push never tries to
#      rewrite packed-refs, which sticky would (correctly) refuse
#
#  Idempotent: re-running re-installs the same hook and re-asserts the same
#  config and modes.
#
#  Usage: sudo setup/30-remote.sh [remote-path] [repo-root]
#         default remote-path: /srv/factory/<repo-name>.git
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${2:-$HERE/..}" && pwd)"
REMOTE="${1:-/srv/factory/$(basename "$REPO").git}"
PRODUCT=product
DELIVERY=delivery

HOOK_SRC="$REPO/hooks/pre-receive"
[ -f "$HOOK_SRC" ] || { echo "FAIL: $HOOK_SRC is missing" >&2; exit 1; }

# --- 1. the bare repository --------------------------------------------
if [ -d "$REMOTE" ] && [ -f "$REMOTE/HEAD" ]; then
  echo "  ok   bare repo already at $REMOTE"
else
  mkdir -p "$(dirname "$REMOTE")"
  git init --bare -q -b main "$REMOTE"
  echo "  new  bare repo created at $REMOTE"
fi

# --- 2. the hook --------------------------------------------------------
if cmp -s "$HOOK_SRC" "$REMOTE/hooks/pre-receive"; then
  echo "  ok   pre-receive already current"
else
  install -m 0755 "$HOOK_SRC" "$REMOTE/hooks/pre-receive"
  echo "  new  pre-receive installed"
fi

# --- 3. the two lists the hook reads, in the bare repo's own config -----
# restricted beats admin, so even a fat-fingered admin list cannot hand
# delivery a merge. The human is whoever invoked sudo.
HUMAN="${SUDO_USER:-$(id -un)}"
cfg() { git config --file "$REMOTE/config" "$@"; }
cfg --unset-all factory.admin 2>/dev/null || true
for a in root "$PRODUCT" "$HUMAN"; do
  if [ "$a" = "$DELIVERY" ]; then continue; fi
  cfg --add factory.admin "$a"
done
cfg --unset-all factory.restricted 2>/dev/null || true
cfg --add factory.restricted "$DELIVERY"
cfg receive.denyDeletes true
cfg receive.denyNonFastForwards false
cfg receive.autogc false
cfg gc.auto 0
echo "  ok   admins: root $PRODUCT $HUMAN   ·   restricted: $DELIVERY"

# --- 4. ownership -------------------------------------------------------
if [ "$(id -u)" -ne 0 ]; then
  echo >&2
  echo "FAIL: the remote exists but is NOT secured — chown needs root." >&2
  echo "      Re-run: sudo setup/30-remote.sh $REMOTE" >&2
  exit 1
fi
for u in "$PRODUCT" "$DELIVERY"; do
  id -u "$u" >/dev/null 2>&1 || { echo "FAIL: user $u does not exist — run setup/00-users.sh first" >&2; exit 1; }
done

chown -R "$PRODUCT:$DELIVERY" "$REMOTE"
# 3775 = setgid (new objects stay in group delivery) + sticky (delivery can
# only remove what it created). Applied to every directory except hooks/.
find "$REMOTE" -type d -not -path "$REMOTE/hooks" -not -path "$REMOTE/hooks/*" \
  -exec chmod 3775 {} +
chown -R "$PRODUCT:$PRODUCT" "$REMOTE/hooks"
chmod 0755 "$REMOTE/hooks"
find "$REMOTE/hooks" -type f -exec chmod 0755 {} +
chmod 0644 "$REMOTE/config" "$REMOTE/HEAD"
if [ -f "$REMOTE/packed-refs" ]; then chmod 0644 "$REMOTE/packed-refs"; fi
echo "  ok   $REMOTE secured (hooks/ $PRODUCT:$PRODUCT 0755, everything else sticky)"

# --- 5. wire the working repo to it -------------------------------------
if git -C "$REPO" remote get-url origin >/dev/null 2>&1; then
  git -C "$REPO" remote set-url origin "$REMOTE"
  echo "  ok   origin → $REMOTE"
else
  git -C "$REPO" remote add origin "$REMOTE"
  echo "  new  origin → $REMOTE"
fi

echo
echo "remote ready. Push main once, as yourself:  git -C $REPO push origin main"
