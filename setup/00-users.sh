#!/usr/bin/env bash
# ============================================================================
#  00-users.sh — the two Unix users the boundary is made of.
#
#  Invariant 3: permissions are enforced by the filesystem, not by prompts.
#  That needs two real users, and it needs them to be strangers:
#
#    product   owns the ask and the machine — requirements, tasks, the
#              acceptance tests, checks.sh, ralph.sh, factory.conf.
#    delivery  owns the work — src/, tests/unit/, knowledge/, logs/tasks/,
#              STATUS.md. Runs ralph.sh. Runs every Claude session.
#
#  `delivery` MUST NOT be in `product`'s group. Group membership would hand it
#  write access to every product-owned path whose mode is group-writable, and
#  one such mode anywhere in the tree is the whole boundary gone.
#
#  Idempotent: re-running when both users already exist prints what it found
#  and exits 0. A setup script that errors on its second run does not get run.
# ============================================================================
set -euo pipefail

PRODUCT=product
DELIVERY=delivery
QA=qa
CREATED=0

need_root() {
  if [ "$(id -u)" -eq 0 ]; then return 0; fi
  echo "FAIL: run this as root (sudo setup/00-users.sh) — $1" >&2
  exit 1
}

ensure_user() {          # ensure_user <name>
  if id -u "$1" >/dev/null 2>&1; then
    echo "  ok   user $1 already exists (uid $(id -u "$1"), group $(id -gn "$1"))"
    return 0
  fi
  need_root "user $1 does not exist yet"
  # --user-group: a private group per user. A shared group would be exactly
  # the membership this file exists to prevent.
  useradd --create-home --user-group --shell /bin/bash --comment "factory $1" "$1"
  CREATED=$((CREATED + 1))
  echo "  new  user $1 created (uid $(id -u "$1"), group $(id -gn "$1"))"
}

ensure_user "$PRODUCT"
ensure_user "$DELIVERY"
ensure_user "$QA"

# --- the membership that must not exist --------------------------------
# qa must be in neither of the other groups: it reads everywhere and writes
# only review/, and group membership would quietly widen that.
for g in "$PRODUCT" "$DELIVERY"; do
  if id -nG "$QA" | tr ' ' '\n' | grep -qx "$g"; then
    need_root "$QA is in $g's group and must not be"
    gpasswd -d "$QA" "$g"
    echo "  fix  removed $QA from group $g"
  fi
done

if id -nG "$DELIVERY" | tr ' ' '\n' | grep -qx "$PRODUCT"; then
  need_root "$DELIVERY is in $PRODUCT's group and must not be"
  gpasswd -d "$DELIVERY" "$PRODUCT"
  echo "  fix  removed $DELIVERY from group $PRODUCT"
else
  echo "  ok   $DELIVERY is not in group $PRODUCT"
fi

# Not a boundary requirement — product never writes as itself in Phase 1, the
# human does — but a surprise either way, so it is reported rather than fixed.
if id -nG "$PRODUCT" | tr ' ' '\n' | grep -qx "$DELIVERY"; then
  echo "  warn $PRODUCT is in group $DELIVERY — unexpected; remove it with: gpasswd -d $PRODUCT $DELIVERY" >&2
fi

# A commit made by the hook or by ralph.sh needs an identity, and git refuses
# to guess one in a non-interactive session.
if [ "$(id -u)" -eq 0 ]; then
  DHOME="$(getent passwd "$DELIVERY" | cut -d: -f6)"
  if [ -n "$DHOME" ] && [ -d "$DHOME" ]; then
    su -s /bin/sh -c "git config --global user.name  'factory delivery'" "$DELIVERY"
    su -s /bin/sh -c "git config --global user.email 'delivery@factory.local'" "$DELIVERY"
    echo "  ok   git identity set for $DELIVERY"
  fi
fi

echo
if [ "$CREATED" -eq 0 ]; then
  echo "nothing to do — both users already existed"
else
  echo "$CREATED user(s) created. Next: sudo setup/10-ownership.sh"
fi
