#!/usr/bin/env bash
# ============================================================================
#  verify-ownership.sh — assert the whole boundary and print the table.
#
#  Read-only. No sudo. Safe to run any number of times; it is the thing you
#  run after every setup step and before believing any of them.
#
#  "delivery can write X" is answered from the inode, not by trying it: the
#  file is writable by delivery if delivery owns it, or if its group is
#  delivery and g+w is set, or if o+w is set. Checked RECURSIVELY for every
#  product-owned path — a boundary that holds at the top of a tree and leaks
#  three directories down is not a boundary.
#
#  Exit 0 = the matrix holds (or the users do not exist yet and everything is
#  skipped, loudly). Exit 1 = at least one FAIL above.
#
#  Usage: setup/verify-ownership.sh [repo-root]
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${1:-$HERE/..}" && pwd)"
PRODUCT=product
DELIVERY=delivery

P=0; F=0
row() {           # row <PASS|FAIL|SKIP> <what> <detail>
  case "$1" in
    PASS) P=$((P + 1)); printf '  \033[32mPASS\033[0m  %-44s %s\n' "$2" "$3" ;;
    # SKIP counts as neither. A check this account cannot perform is not a
    # failure of the thing being checked, and scoring it as one sends you to
    # re-run setup steps that already succeeded.
    SKIP) printf '  \033[33mSKIP\033[0m  %-44s %s\n' "$2" "$3" ;;
    *)    F=$((F + 1)); printf '  \033[31mFAIL\033[0m  %-44s %s\n' "$2" "$3" ;;
  esac
}
check() {         # check <what> <detail> <command...>
  local what="$1" detail="$2"; shift 2
  if "$@" >/dev/null 2>&1; then row PASS "$what" "$detail"; else row FAIL "$what" "$detail"; fi
}
gt0() { case "${1:-}" in ''|*[!0-9]*) return 1 ;; *) [ "$1" -gt 0 ] ;; esac; }

if ! id -u "$PRODUCT" >/dev/null 2>&1 || ! id -u "$DELIVERY" >/dev/null 2>&1; then
  echo
  echo "SKIP: users '$PRODUCT' and/or '$DELIVERY' do not exist yet, so no ownership has"
  echo "      been applied and there is nothing to verify. Run, in order:"
  echo "        sudo setup/00-users.sh"
  echo "        sudo setup/10-ownership.sh"
  echo "        sudo setup/20-claude-config.sh"
  echo "        sudo setup/30-remote.sh"
  echo "      then run this script again. See docs/SETUP.md."
  exit 0
fi

mode_of() { stat -c '%a' "$1" 2>/dev/null || echo 0; }
owner_of() { stat -c '%U' "$1" 2>/dev/null || echo '?'; }
group_of() { stat -c '%G' "$1" 2>/dev/null || echo '?'; }
has_bit() { [ $(( $(( 8#$(mode_of "$1") )) & $2 )) -ne 0 ]; }

# Every path under $1 that delivery could write. Empty output = closed.
writable_by_delivery() {
  find "$1" \( -user "$DELIVERY" -o \( -group "$DELIVERY" -a -perm -g+w \) -o -perm -o+w \) \
    -print 2>/dev/null
}

echo
echo "ownership matrix · $ROOT"
echo

# --- users --------------------------------------------------------------
if id -nG "$DELIVERY" | tr ' ' '\n' | grep -qx "$PRODUCT"; then
  row FAIL "$DELIVERY not in group $PRODUCT" "it IS — every group-writable product path is open"
else
  row PASS "$DELIVERY not in group $PRODUCT" "groups: $(id -nG "$DELIVERY" | tr ' ' ',')"
fi

# --- the repo root — finding B2 -----------------------------------------
cd "$ROOT" || exit 1
rmode="$(mode_of .)"
if [ "$(owner_of .)" = "$PRODUCT" ]; then
  row PASS "repo root owned by $PRODUCT" "mode $rmode"
else
  row FAIL "repo root owned by $PRODUCT" "owned by $(owner_of .) — delivery can replace any file in it"
fi
if has_bit . 01000; then
  row PASS "repo root sticky bit (B2)" "mode $rmode — delivery may only unlink its own files"
else
  row FAIL "repo root sticky bit (B2)" "mode $rmode — 'mv checks.sh /tmp && cp forged checks.sh' works"
fi
if [ "$(group_of .)" = "$DELIVERY" ] && has_bit . 020; then
  row PASS "repo root writable by $DELIVERY" "group $(group_of .), mode $rmode"
else
  row FAIL "repo root writable by $DELIVERY" "group $(group_of .), mode $rmode — it cannot create STATUS.md"
fi

# --- the two lists ------------------------------------------------------
OWNED="$ROOT/scripts/product-owned.txt"
DOWNED="$ROOT/scripts/delivery-owned.txt"
read_list() { grep -v '^[[:space:]]*#' "$1" 2>/dev/null | grep -v '^[[:space:]]*$' || true; }

if [ -f "$OWNED" ]; then
  while IFS= read -r p; do
    if [ ! -e "$p" ]; then row FAIL "product: $p" "does not exist"; continue; fi
    open="$(writable_by_delivery "$p" | head -3 | tr '\n' ' ')"
    if [ -z "$open" ] && [ "$(owner_of "$p")" = "$PRODUCT" ]; then
      row PASS "product: $p" "$(owner_of "$p"):$(group_of "$p") $(mode_of "$p")"
    elif [ -n "$open" ]; then
      row FAIL "product: $p" "$DELIVERY can write: $open"
    else
      row FAIL "product: $p" "owned by $(owner_of "$p"), expected $PRODUCT"
    fi
  done < <(read_list "$OWNED")
else
  row FAIL "scripts/product-owned.txt" "missing — nothing defines the boundary"
fi

if [ -f "$DOWNED" ]; then
  while IFS= read -r p; do
    if [ ! -e "$p" ]; then row FAIL "delivery: $p" "does not exist"; continue; fi
    if [ "$(owner_of "$p")" = "$DELIVERY" ]; then
      row PASS "delivery: $p" "$(owner_of "$p"):$(group_of "$p") $(mode_of "$p")"
    else
      row FAIL "delivery: $p" "owned by $(owner_of "$p"), expected $DELIVERY — the worker cannot write it"
    fi
  done < <(read_list "$DOWNED")
else
  row FAIL "scripts/delivery-owned.txt" "missing"
fi

# --- .git ---------------------------------------------------------------
if [ -d .git ]; then
  if [ "$(group_of .git)" = "$DELIVERY" ] && has_bit .git 020; then
    row PASS ".git writable by $DELIVERY" "group $(group_of .git), mode $(mode_of .git)"
  else
    row FAIL ".git writable by $DELIVERY" "group $(group_of .git), mode $(mode_of .git) — it cannot commit"
  fi
fi

# --- Claude config ------------------------------------------------------
DHOME="$(getent passwd "$DELIVERY" | cut -d: -f6)"
SET="$DHOME/.claude/settings.json"
# $DHOME is mode 750, so an account that is neither root nor delivery cannot
# stat this file and [ -f ] returns false for a file that plainly exists.
# Reporting that as "missing" is a FALSE NEGATIVE, which is worse than no
# check at all — it sends you to re-run a setup step that already ran.
if [ -f "$SET" ]; then
  SET_READABLE=1
elif [ "$(id -u)" -ne 0 ] && [ "$(id -un)" != "$DELIVERY" ] \
     && sudo -n -u "$DELIVERY" test -f "$SET" 2>/dev/null; then
  row SKIP "settings.json" "exists, but $(id -un) cannot read $DHOME (mode 750) — re-run as root or $DELIVERY to verify its contents"
  SET_READABLE=0
else
  SET_READABLE=0
fi
if [ "$SET_READABLE" = 1 ]; then
  check "settings.json is valid JSON" "$SET" jq -e . "$SET"
  m="$(jq -r '.permissions.defaultMode // .permissionMode // ""' "$SET" 2>/dev/null)"
  check "permission mode is dontAsk" "got '$m'" [ "$m" = dontAsk ]
  na="$(jq -r '.permissions.allow | length' "$SET" 2>/dev/null)"
  check "allowlist is non-empty" "${na:-0} rules" gt0 "$na"
  nd="$(jq -r '.permissions.deny | length' "$SET" 2>/dev/null)"
  check "deny list is non-empty" "${nd:-0} rules" gt0 "$nd"
  nh="$(jq -r '.hooks.PreCompact | length' "$SET" 2>/dev/null)"
  check "PreCompact hook registered" "${nh:-0} matcher(s)" gt0 "$nh"
    # The invariant is that DELIVERY cannot write this file, not that product
    # owns it. 20-claude-config.sh installs it as root, which is strictly
    # stronger — and this demanded `product` exactly, so it reported the
    # stronger arrangement as a failure, claiming "the agent can delete its
    # own deny rules" about a file the agent cannot touch.
    if [ "$(owner_of "$SET")" != "$DELIVERY" ] && ! has_bit "$SET" 00020; then
    row PASS "settings.json not $DELIVERY-writable" "$(owner_of "$SET"):$(group_of "$SET") $(mode_of "$SET")"
  else
    row FAIL "settings.json not $DELIVERY-writable" "owned by $(owner_of "$SET") — the agent can delete its own deny rules"
  fi
  if has_bit "$DHOME/.claude" 01000; then
    row PASS "~$DELIVERY/.claude sticky" "mode $(mode_of "$DHOME/.claude")"
  else
    row FAIL "~$DELIVERY/.claude sticky" "mode $(mode_of "$DHOME/.claude") — settings.json can be renamed away"
  fi
else
  if [ "$(id -u)" -ne 0 ] && [ "$(id -un)" != "$DELIVERY" ] && [ ! -r "$DHOME" ]; then
    row SKIP "settings.json present" "cannot read $DHOME from $(id -un) — verify as root or $DELIVERY"
  else
    row FAIL "settings.json present" "$SET is missing — run sudo setup/20-claude-config.sh"
  fi
fi
if grep -qs 'CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000' "$DHOME/.factory-env"; then
  row PASS "CLAUDE_CODE_AUTO_COMPACT_WINDOW" "400000 in $DHOME/.factory-env"
else
  # Same unreadable-home problem as settings.json — see above.
  if [ "$(id -u)" -ne 0 ] && [ "$(id -un)" != "$DELIVERY" ] && [ ! -r "$DHOME/.factory-env" ]; then
    row SKIP "CLAUDE_CODE_AUTO_COMPACT_WINDOW" "cannot read $DHOME from $(id -un)"
  else
    row FAIL "CLAUDE_CODE_AUTO_COMPACT_WINDOW" "not set in $DHOME/.factory-env"
  fi
fi

# --- the remote ---------------------------------------------------------
REMOTE="$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)"
if [ -n "$REMOTE" ] && [ -d "$REMOTE" ]; then
  H="$REMOTE/hooks/pre-receive"
  if [ -x "$H" ]; then
    row PASS "remote pre-receive installed" "$H"
  else
    row FAIL "remote pre-receive installed" "$H is missing or not executable — delivery can push main"
  fi
  open="$(writable_by_delivery "$REMOTE/hooks" | head -3 | tr '\n' ' ')"
  if [ -z "$open" ]; then
    row PASS "remote hooks/ closed to $DELIVERY" "$(owner_of "$REMOTE/hooks"):$(group_of "$REMOTE/hooks") $(mode_of "$REMOTE/hooks")"
  else
    row FAIL "remote hooks/ closed to $DELIVERY" "writable: $open"
  fi
  if has_bit "$REMOTE/refs/heads" 01000; then
    row PASS "remote refs/heads sticky" "mode $(mode_of "$REMOTE/refs/heads")"
  else
    row FAIL "remote refs/heads sticky" "mode $(mode_of "$REMOTE/refs/heads") — main can be replaced without git"
  fi
  if git config --file "$REMOTE/config" --get-all factory.restricted 2>/dev/null | grep -qx "$DELIVERY"; then
    row PASS "remote restricts $DELIVERY" "factory.restricted"
  else
    row FAIL "remote restricts $DELIVERY" "factory.restricted does not list it"
  fi
  if git config --file "$REMOTE/config" --get-all factory.admin 2>/dev/null | grep -qx "$DELIVERY"; then
    row FAIL "$DELIVERY is not a remote admin" "factory.admin lists it — invariant 2 is off"
  else
    row PASS "$DELIVERY is not a remote admin" "factory.admin: $(git config --file "$REMOTE/config" --get-all factory.admin 2>/dev/null | tr '\n' ' ')"
  fi
else
  # A project that has DECLARED it delivers locally is not missing a remote;
  # it has chosen not to have one, and ralph.sh honours that. Reporting it as a
  # failure made the matrix permanently red and taught the reader to skip the
  # line — which is how the genuinely red line above it gets missed too.
  if grep -qs '^DELIVERY="\?local' factory.conf 2>/dev/null; then
    row PASS "origin remote" "none, and factory.conf says DELIVERY=local — deliberate"
  else
    row FAIL "origin remote" "no local bare remote configured — run sudo setup/30-remote.sh"
  fi
fi

echo
if [ "$F" -gt 0 ]; then
  printf '\033[31m%d failed\033[0m, %d passed\n' "$F" "$P"
  exit 1
fi
printf '\033[32mall %d checks passed\033[0m — the matrix holds\n' "$P"
