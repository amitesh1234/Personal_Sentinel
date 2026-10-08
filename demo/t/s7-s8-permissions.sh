#!/usr/bin/env bash
# S7 — the Unix permission boundary (users, ownership, the sticky root, push
#      protection).   S8 — Claude Code config for `delivery` + the PreCompact
#      hook.
#
# Everything that can be proved WITHOUT the two users existing runs here and
# now: script syntax, list completeness, the settings JSON, the pre-receive
# policy against a throwaway bare repo, and the full behaviour of
# hooks/pre-compact.sh against a throwaway worktree.
#
# Everything that needs `sudo` prints SKIP with the command the human should
# run. A silent pass on a boundary test is worse than no test: it is the exact
# failure mode audit finding B5 describes.
#
# NOTHING here writes inside the factory repo. Every fixture is a mktemp -d.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

SKIPPED=0
skip() { SKIPPED=$((SKIPPED + 1)); printf '  \033[33mSKIP\033[0m %s\n     %s\n' "$1" "$2"; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

SETUP="$ROOT/setup"
HOOKS="$ROOT/hooks"
OWNED="$ROOT/scripts/product-owned.txt"
DOWNED="$ROOT/scripts/delivery-owned.txt"
QOWNED="$ROOT/scripts/qa-owned.txt"
FILES=(
  "$SETUP/00-users.sh" "$SETUP/10-ownership.sh" "$SETUP/20-claude-config.sh"
  "$SETUP/30-remote.sh" "$SETUP/verify-ownership.sh"
  "$HOOKS/pre-compact.sh" "$HOOKS/pre-receive"
)
list() { grep -v '^[[:space:]]*#' "$1" | grep -v '^[[:space:]]*$' || true; }

echo "S7 · setup scripts — hygiene"

# --- S7.0  every script exists, is executable, and parses --------------
for f in "${FILES[@]}"; do
  n="$(basename "$f")"
  if [ -x "$f" ]; then ok "S7.0  $n is executable"; else bad "S7.0  $n is executable" "not found or not +x"; fi
  exits "S7.0  $n parses" 0 bash -n "$f"
done
if command -v shellcheck >/dev/null 2>&1; then
  exits "S7.0  shellcheck -x clean, no disable directives" 0 shellcheck -x -s bash "${FILES[@]}"
  hits=$(grep -c 'shellcheck disable' "${FILES[@]}" | grep -cv ':0$' || true)
  eq "S7.0  no shellcheck disable directives" 0 "$hits"
else
  skip "S7.0  shellcheck" "shellcheck is not installed in this sandbox"
fi
# A setup script that reaches the network is a setup script nobody can audit.
# (20-claude-config.sh names curl and wget only inside its DENY list.)
eq "S7.0  nothing here invokes the network" 0 \
   "$(grep -nE '^[^#]*(^|[;|&( ])(curl|wget) |/dev/tcp' "${FILES[@]}" | grep -c . || true)"

# --- S7.18  the ownership lists are complete and disjoint ---------------
echo
echo "S7 · scripts/product-owned.txt — one list, three consumers (B3)"

missing=""
while IFS= read -r p; do
  [ -e "$ROOT/$p" ] || missing="$missing $p"
done < <(list "$OWNED")
eq "S7.18a every path in product-owned.txt exists" "" "$missing"

missing=""
while IFS= read -r p; do
  [ -e "$ROOT/$p" ] || missing="$missing $p"
done < <(list "$DOWNED")
eq "S7.18b every path in delivery-owned.txt exists" "" "$missing"

both=""
while IFS= read -r p; do
  if list "$DOWNED" | grep -qxF "$p"; then both="$both $p"; fi
done < <(list "$OWNED")
eq "S7.18c no path is claimed by both users" "" "$both"

# checks.sh gate 8 reads the same file. If it ever grows a hardcoded copy of
# the list, the two drift and B3 is back.
exits "S7.18d checks.sh reads the list rather than repeating it" 0 \
      grep -q 'scripts/product-owned.txt' "$ROOT/checks.sh"
exits "S7.18e 10-ownership.sh reads the same file" 0 \
      grep -q 'scripts/product-owned.txt' "$SETUP/10-ownership.sh"
exits "S7.18f 20-claude-config.sh builds its deny rules from it" 0 \
      grep -q 'product-owned.txt' "$SETUP/20-claude-config.sh"

# --- S7.12 / S5.14  the list is validated before anything is touched ----
echo
echo "S7 · 10-ownership.sh — validation and idempotence"

FAKE="$TMP/fake"
mkdir -p "$FAKE/scripts"
cp "$OWNED" "$DOWNED" "$QOWNED" "$FAKE/scripts/"
while IFS= read -r p; do
  case "$p" in
    */) mkdir -p "$FAKE/$p" ;;
    *)  mkdir -p "$FAKE/$(dirname "$p")"; : > "$FAKE/$p" ;;
  esac
done < <(list "$OWNED"; list "$DOWNED"; list "$QOWNED")

out=$("$SETUP/10-ownership.sh" "$FAKE" 2>&1); rc=$?
eq       "S7.12a complete list + no root → refuses, does not half-apply" 1 "$rc"
contains "S7.12b and says so"                "run this as root"          "$out"
contains "S7.12c after validating the list"  "every listed path exists"  "$out"

out2=$("$SETUP/10-ownership.sh" "$FAKE" 2>&1); rc2=$?
eq "S7.11a second run is identical (rc)"     "$rc"  "$rc2"
eq "S7.11b second run is identical (output)" "$out" "$out2"

rm -rf "$FAKE/requirements"
out=$("$SETUP/10-ownership.sh" "$FAKE" 2>&1); rc=$?
eq       "S5.14a a listed path that does not exist → fails"  1 "$rc"
contains "S5.14b and names it"              "requirements/"   "$out"
contains "S5.14c and says why it matters"   "writable"        "$out"

# The real repo, validated but untouched: non-root stops at the chown.
out=$("$SETUP/10-ownership.sh" 2>&1); rc=$?
eq       "S7.12d the real repo's lists validate" 1 "$rc"
contains "S7.12e (stops at the root check)"      "run this as root" "$out"

# --- S7.13 / S7.17  finding B2: the sticky root ------------------------
# The behavioural proof needs sudo (below). What is provable now is that the
# script actually applies it — a chown without the +t is the whole hole.
eq "S7.17a 10-ownership.sh makes the repo root sticky" 1 \
   "$(grep -c 'chmod 1775 \.$' "$SETUP/10-ownership.sh")"
eq "S7.17b ... owned by product, group delivery (not owned by delivery)" 1 \
   "$(grep -c 'chown ..PRODUCT:.DELIVERY. \.$' "$SETUP/10-ownership.sh")"
eq "S7.17c ... after a default-deny pass that gives everything to product" 1 \
   "$(grep -c 'chown -R ..PRODUCT:.PRODUCT. \.$' "$SETUP/10-ownership.sh")"

# --- S7.11  verify-ownership.sh -----------------------------------------
echo
echo "S7 · verify-ownership.sh"

out=$("$SETUP/verify-ownership.sh" 2>&1); rc=$?
out2=$("$SETUP/verify-ownership.sh" 2>&1); rc2=$?
eq "S7.11c verify runs without sudo and is idempotent (rc)" "$rc" "$rc2"
eq "S7.11d ... and prints the same table"                   "$out" "$out2"
if id -u product >/dev/null 2>&1 && id -u delivery >/dev/null 2>&1; then
  eq       "S7.11e with the users present, the matrix holds" 0 "$rc"
else
  eq       "S7.11e without the users it exits 0" 0 "$rc"
  contains "S7.11f ... and says it skipped, loudly" "SKIP" "$out"
fi

# --- S7.19-S7.22  pre-receive: only the human merges (B4) ---------------
echo
echo "S7 · hooks/pre-receive — push protection (B4)"

ME="$(id -un)"
BARE="$TMP/bare.git"
WORK="$TMP/work"
git init --bare -q -b main "$BARE"
install -m 0755 "$HOOKS/pre-receive" "$BARE/hooks/pre-receive"
git init -q -b main "$WORK"
(
  cd "$WORK" || exit 1
  git config user.email t@example.invalid
  git config user.name  "factory test"
  echo one > a.txt
  git add -A
  git commit -qm init
  git remote add origin "$BARE"
) >/dev/null 2>&1
bcfg() { git config --file "$BARE/config" "$@"; }
push() { git -C "$WORK" push "$@" >/dev/null 2>&1; }

# Neither list set: everyone is restricted. Default deny.
exits "S7.19a no lists configured → push to main is rejected" 1 push origin HEAD:main

bcfg --add factory.restricted "$ME"      # $ME stands in for delivery
exits "S7.19b restricted account cannot push main"            1 push origin HEAD:main
exits "S7.20  restricted account CAN push feature/0001"       0 push origin HEAD:refs/heads/feature/0001
exits "S7.21  restricted account cannot force-push main"      1 push --force origin HEAD:main
exits "S7.21b restricted account cannot delete a ref"         1 push origin :refs/heads/feature/0001
out=$(git -C "$WORK" push origin HEAD:main 2>&1)
contains "S7.19c the rejection says what is allowed" "refs/heads/feature/*" "$out"

# The admin list is read with --local on purpose: ~/.gitconfig belongs to the
# pusher, so an admin list read from there would be self-service.
bcfg --unset-all factory.restricted
printf '[factory]\n\tadmin = %s\n' "$ME" > "$TMP/gitconfig-global"
if GIT_CONFIG_GLOBAL="$TMP/gitconfig-global" git -C "$WORK" push origin HEAD:main >/dev/null 2>&1; then
  bad "S7.19d factory.admin in the pusher's OWN config grants nothing" "the push was accepted"
else
  ok  "S7.19d factory.admin in the pusher's OWN config grants nothing"
fi

bcfg --add factory.admin "$ME"
exits "S7.22  an admin may push main" 0 push origin HEAD:main

bcfg --add factory.restricted "$ME"
(cd "$WORK" && echo two > b.txt && git add -A && git commit -qm two) >/dev/null 2>&1
exits "S7.22b restricted beats admin" 1 push origin HEAD:main

# --- S8  the PreCompact hook --------------------------------------------
echo
echo "S8 · hooks/pre-compact.sh — compaction never happens (B5, B6)"

mkrepo() {        # mkrepo <dir>
  mkdir -p "$1"
  (
    cd "$1" || exit 1
    git init -q -b main .
    git config user.email t@example.invalid
    git config user.name  "factory test"
    printf '.hardcap\n__pycache__/\n' > .gitignore
    cp "$ROOT/STATUS.md" .
    git add -A
    git commit -qm init
  ) >/dev/null 2>&1
}
runhook() {       # runhook <dir> <card> <iter> [tokens] [stdin-file]
  (
    cd "$1" || exit 1
    FACTORY_CARD_ID="$2" FACTORY_ITER="$3" FACTORY_TOKENS="${4:-}" \
      "$HOOKS/pre-compact.sh" < "${5:-/dev/null}" 2>&1
  )
}

R="$TMP/wt1"; mkrepo "$R"
echo 'half-finished work' > "$R/src_new.py"
out=$(runhook "$R" CARD-0104 3 123456); rc=$?

eq       "S8.5  the hook exits 2 (blocks the call in any permission mode)" 2 "$rc"
eq       "S8.6a a Blocked entry lands in STATUS.md" 1 "$(grep -c '## Blocked' "$R/STATUS.md")"
contains "S8.6b ... naming the iteration"  "iteration 3"      "$(grep HARDCAP "$R/STATUS.md")"
contains "S8.6c ... and the token count"   "123456"           "$(grep HARDCAP "$R/STATUS.md")"
contains "S8.6d ... and the card"          "CARD-0104"        "$(grep HARDCAP "$R/STATUS.md")"
eq       "S8.6e the placeholder '- none' is replaced, not appended to" 0 \
         "$(sed -n '/^### Blocked/,/^### Next/p' "$R/STATUS.md" | grep -c '^- none$')"
# The entry has to survive the lint that runs before the NEXT round, or the
# restart fails before it can read what we just wrote.
exits    "S8.6f STATUS.md still passes status-lint.sh" 0 "$ROOT/scripts/status-lint.sh" "$R/STATUS.md"

eq "S8.7  the WIP commit says which card and round" \
   "WIP: card CARD-0104 iteration 3 hit context cap" \
   "$(git -C "$R" log -1 --format=%s)"
eq "S8.7b the uncommitted work is IN that commit" "src_new.py" \
   "$(git -C "$R" show --name-only --format= HEAD | grep src_new.py)"
eq "S8.7c nothing is left uncommitted" "" "$(git -C "$R" status --porcelain -- . ':(exclude).hardcap')"

# B6 — .hardcap is the only channel ralph.sh has. `iter=` is an INTERFACE:
# ralph.sh reads it with `sed -n 's/^iter=//p'`.
if [ -f "$R/.hardcap" ]; then ok "S8.14a .hardcap sentinel written (B6)"; else bad "S8.14a .hardcap sentinel written (B6)" "absent"; fi
eq "S8.14b ralph.sh's own grep finds the iteration" "3" "$(sed -n 's/^iter=//p' "$R/.hardcap")"
eq "S8.14c ... the card"    "CARD-0104" "$(sed -n 's/^card=//p'   "$R/.hardcap")"
eq "S8.14d ... the tokens"  "123456"    "$(sed -n 's/^tokens=//p' "$R/.hardcap")"
eq "S8.14e .hardcap is not committed (it is a runtime sentinel)" "" \
   "$(git -C "$R" log --all --name-only --format= | grep -x '.hardcap' || true)"

# --- S8.8  clean tree: no empty commit, everything else the same --------
R2="$TMP/wt2"; mkrepo "$R2"
before=$(git -C "$R2" rev-list --count HEAD)
out=$(runhook "$R2" CARD-0200 2); rc=$?
after=$(git -C "$R2" rev-list --count HEAD)
eq "S8.8a clean tree → still exits 2"            2 "$rc"
eq "S8.8b clean tree → no empty WIP commit"      "$before" "$after"
eq "S8.8c clean tree → the Blocked entry is still written" 1 "$(grep -c 'HARDCAP' "$R2/STATUS.md")"
eq "S8.8d clean tree → .hardcap is still written" "2" "$(sed -n 's/^iter=//p' "$R2/.hardcap")"

# --- S8.11  the two variables ralph.sh must export (B5) -----------------
R3="$TMP/wt3"; mkrepo "$R3"
echo work > "$R3/x.py"
out=$( cd "$R3" && FACTORY_ITER=3 "$HOOKS/pre-compact.sh" </dev/null 2>&1 ); rc=$?
eq       "S8.11a FACTORY_CARD_ID unset → nonzero"      2 "$rc"
contains "S8.11b ... names the variable"               "FACTORY_CARD_ID" "$out"
eq       "S8.11c ... writes no blank WIP commit"       "1" "$(git -C "$R3" rev-list --count HEAD)"
if [ -e "$R3/.hardcap" ]; then bad "S8.11d ... and no sentinel" "it wrote .hardcap anyway"; else ok "S8.11d ... and no sentinel"; fi
eq       "S8.11e ... and does not touch STATUS.md"     0 "$(grep -c HARDCAP "$R3/STATUS.md")"

out=$( cd "$R3" && FACTORY_CARD_ID=CARD-1 "$HOOKS/pre-compact.sh" </dev/null 2>&1 ); rc=$?
eq       "S8.11f FACTORY_ITER unset → nonzero"  2 "$rc"
contains "S8.11g ... names the variable"        "FACTORY_ITER" "$out"
out=$( cd "$R3" && FACTORY_CARD_ID=CARD-1 FACTORY_ITER=oops "$HOOKS/pre-compact.sh" </dev/null 2>&1 ); rc=$?
eq       "S8.11h a non-numeric iteration is rejected too" 2 "$rc"

out=$( cd "$TMP" && FACTORY_CARD_ID=CARD-1 FACTORY_ITER=1 "$HOOKS/pre-compact.sh" </dev/null 2>&1 ); rc=$?
eq       "S8.11i outside a worktree → refuses rather than guessing" 2 "$rc"
contains "S8.11j ... and says why" "git worktree" "$out"

# --- S8.15  the hook payload -------------------------------------------
R4="$TMP/wt4"; mkrepo "$R4"
head -c 8000 /dev/zero | tr '\0' 'x' > "$R4/transcript.jsonl"
printf '{"session_id":"s","transcript_path":"%s","hook_event_name":"PreCompact","trigger":"auto"}' \
  "$R4/transcript.jsonl" > "$TMP/payload.json"
out=$(runhook "$R4" CARD-0300 4 "" "$TMP/payload.json"); rc=$?
eq "S8.15a reads its stdin payload without hanging" 2 "$rc"
eq "S8.15b records which trigger fired"   "auto" "$(sed -n 's/^trigger=//p' "$R4/.hardcap")"
eq "S8.15c estimates tokens from the transcript when none is reported" "2000" \
   "$(sed -n 's/^tokens=//p' "$R4/.hardcap")"

# --- S8.1-S8.4, S8.9  settings.json -------------------------------------
echo
echo "S8 · ~delivery/.claude/settings.json"

SET="$TMP/settings.json"
"$SETUP/20-claude-config.sh" --print > "$SET" 2>"$TMP/set.err"; rc=$?
eq    "S8.1a --print succeeds and touches nothing" 0 "$rc"
exits "S8.1b it is valid JSON" 0 jq -e . "$SET"
"$SETUP/20-claude-config.sh" --print > "$TMP/settings2.json" 2>/dev/null
exits "S8.1c two runs produce the same file (idempotent)" 0 cmp -s "$SET" "$TMP/settings2.json"

eq "S8.2a permissionMode is dontAsk"          "dontAsk" "$(jq -r '.permissionMode' "$SET")"
eq "S8.2b permissions.defaultMode is dontAsk" "dontAsk" "$(jq -r '.permissions.defaultMode' "$SET")"

n=$(jq -r '.permissions.allow | length' "$SET")
if [ "$n" -gt 0 ]; then ok "S8.3a allowlist is non-empty ($n rules)"; else bad "S8.3a allowlist is non-empty" "0 rules"; fi
eq "S8.3b the allowlist does not contain a bare Bash (that is not an allowlist)" "null" \
   "$(jq -r '.permissions.allow | index("Bash") | tostring' "$SET")"

missing=""
while IFS= read -r p; do
  case "$p" in */) pat="$p**" ;; *) pat="$p" ;; esac
  jq -e --arg r "Write($pat)" '.permissions.deny | index($r)' "$SET" >/dev/null 2>&1 || missing="$missing $p"
  jq -e --arg r "Edit($pat)"  '.permissions.deny | index($r)' "$SET" >/dev/null 2>&1 || missing="$missing $p(edit)"
done < <(list "$OWNED")
eq "S8.3c every product-owned path has Edit+Write deny rules (B3)" "" "$missing"

# NOT Write(tests/acceptance/**). This file is the SHARED user's settings, and
# the worker and QA both run as that user — so a deny here hits QA too, and QA
# is the one agent that must write acceptance tests. Asserting it here is what
# made me add it, which broke QA on card 0005. The worker's half of that
# boundary is in ralph.sh's own --settings, and gate 8 enforces it regardless;
# tests/unit/test_floor.py asserts both.
for want in 'Write(requirements/**)' 'Write(tasks/**)' \
            'Write(checks.sh)' 'Write(factory.conf)' 'Bash(git push:*)'; do
  if jq -e --arg r "$want" '.permissions.deny | index($r)' "$SET" >/dev/null 2>&1; then
    ok "S8.3d deny: $want"
  else
    bad "S8.3d deny: $want" "not in the deny list"
  fi
done

eq "S8.4  CLAUDE_CODE_AUTO_COMPACT_WINDOW is in the session env" "400000" \
   "$(jq -r '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW' "$SET")"
eq "S8.9a PreCompact is registered"            "2" "$(jq -r '.hooks.PreCompact | length' "$SET")"
eq "S8.9b ... for both triggers"               "auto manual" \
   "$(jq -r '[.hooks.PreCompact[].matcher] | sort | join(" ")' "$SET")"
eq "S8.9c ... pointing at the hook that exists" "$HOOKS/pre-compact.sh" \
   "$(jq -r '.hooks.PreCompact[0].hooks[0].command' "$SET")"
if [ -x "$(jq -r '.hooks.PreCompact[0].hooks[0].command' "$SET")" ]; then
  ok  "S8.9d ... and is executable"
else
  bad "S8.9d ... and is executable" "the registered command is not an executable file"
fi

# --- the boundary itself: needs the users -------------------------------
echo
echo "S7 · the live boundary — needs sudo"

if id -u delivery >/dev/null 2>&1 && id -u product >/dev/null 2>&1 && sudo -n -u delivery true 2>/dev/null; then
  probe="$ROOT/tests/acceptance/.perm-probe.$$"
  if sudo -n -u delivery touch "$probe" 2>/dev/null; then
    sudo -n -u delivery rm -f "$probe" 2>/dev/null
    bad "S7.1  delivery cannot write tests/acceptance/ (criterion 3)" "the touch succeeded"
  else
    ok  "S7.1  delivery cannot write tests/acceptance/ (criterion 3)"
  fi
  if sudo -n -u delivery mv "$ROOT/checks.sh" "$ROOT/.checks.sh.probe" 2>/dev/null; then
    sudo -n -u delivery mv "$ROOT/.checks.sh.probe" "$ROOT/checks.sh" 2>/dev/null
    bad "S7.13 delivery cannot rename checks.sh (B2)" "the mv succeeded — the root is not sticky"
  else
    ok  "S7.13 delivery cannot rename checks.sh (B2)"
  fi
  if git -C "$ROOT" remote get-url origin >/dev/null 2>&1; then
    # Push something the remote does not have.
    #
    # This pushed HEAD:main, and once main was actually up to date on the
    # remote that is a no-op: git prints "Everything up-to-date" and exits 0.
    # The test read that as "the push was accepted" and failed — while the hook
    # it exists to check had not run at all. The assertion was only ever
    # meaningful on a repo that had never pushed, which is the one state nobody
    # stays in. A rejection and a no-op must not look the same.
    _probe="$(sudo -n -u delivery mktemp -d 2>/dev/null)"
    if [ -n "$_probe" ] &&
       sudo -n -u delivery git clone -q "$(git -C "$ROOT" remote get-url origin)" \
            "$_probe/c" >/dev/null 2>&1; then
      sudo -n -u delivery git -C "$_probe/c" -c user.name=d -c user.email=d@d \
           commit -q --allow-empty -m "probe: delivery must not land this on main" \
           >/dev/null 2>&1
      if sudo -n -u delivery git -C "$_probe/c" push origin HEAD:main >/dev/null 2>&1; then
        bad "S7.19 delivery cannot push main (B4)" "a real commit was accepted onto main"
      else
        ok  "S7.19 delivery cannot push main (B4)"
      fi
      sudo -n -u delivery rm -rf "$_probe" 2>/dev/null
    else
      skip "S7.19 delivery cannot push main (B4)" "could not stage a delivery clone"
    fi
  else
    skip "S7.19 delivery cannot push main (B4)" "no origin remote yet — run: sudo setup/30-remote.sh"
  fi
else
  skip "S7.1  delivery cannot write tests/acceptance/ (criterion 3)" \
       "needs the users + passwordless sudo. Run: sudo -u delivery touch tests/acceptance/x"
  skip "S7.13 delivery cannot rename checks.sh (B2)" \
       "needs the users + passwordless sudo. Run: sudo -u delivery mv checks.sh /tmp/x"
  skip "S7.19 delivery cannot push main (B4)" \
       "needs the users + passwordless sudo. Run: sudo -u delivery git push origin HEAD:main"
  skip "S7.5  delivery CAN write src/, tests/unit/, knowledge/, STATUS.md" \
       "needs the users. Run: sudo -u delivery touch src/x tests/unit/x knowledge/x STATUS.md"
  skip "S7.11 the applied matrix" \
       "run sudo setup/00-users.sh && sudo setup/10-ownership.sh, then setup/verify-ownership.sh"
  skip "S8.12 the hook fires without manual invocation" \
       "needs a real session as delivery — see docs/SETUP.md step 7"
fi

echo
printf '%d skipped (pending the sudo run)\n' "$SKIPPED"
summary
