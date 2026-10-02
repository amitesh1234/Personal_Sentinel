#!/usr/bin/env bash
# S10 — ralph.sh: caps, stop conditions, and the rule that no exit path is silent.
# Drives the real loop against demo/stub/claude.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# A scaffolded project with the real loop, the real oracle, a stub claude on
# PATH, and a notifier captured to a file instead of Telegram.
proj() {
  local P; P=$(mktemp -d "$TMP/pXXXXXX"); rmdir "$P"
  "$ROOT/setup/scaffold.sh" "$P" --type python >/dev/null
  cp "$ROOT/checks.sh" "$ROOT/ralph.sh" "$P/"
  mkdir -p "$P/scripts" "$P/lib" "$P/.agents/roles" "$P/answers"
  cp "$ROOT"/scripts/lib.sh "$ROOT"/scripts/check-okf-freshness.sh \
     "$ROOT"/scripts/check-doc-budgets.sh "$ROOT"/scripts/status-lint.sh \
     "$ROOT"/scripts/check-handover.sh "$ROOT"/scripts/handover.sh "$P/scripts/"
  cp "$ROOT/.agents/roles/work.md" "$P/.agents/roles/"
  # Do NOT copy the repo's STATUS.md: it is stamped for whatever card is live
  # here, and the fixture would inherit a card that does not exist in it.
  # scaffold.sh seeds a neutral one.
  : > "$P/scripts/quarantine.txt"; : > "$P/constitution.md"
  : > "$P/CLAUDE.md"; : > "$P/knowledge/index.md"
  # Record every notify call instead of sending one.
  cat > "$P/lib/notify.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$1" "$2" "$(printf '%s' "${3:-}" | tr '\n' ' ')" >> notify.log
SH
  chmod +x "$P/lib/notify.sh"
  ( cd "$P" || exit 1
    git config user.email f@t; git config user.name f
    git add -A; git commit -q -m main
    # A real card has somewhere to push. Without a remote the loop now fails
    # loudly rather than reporting a green card it never delivered — so the
    # fixture needs one or it tests the wrong thing.
    git init -q --bare "$P.git"; git remote add origin "$P.git" ) >/dev/null 2>&1
  echo "$P"
}

# Make checks.sh fail, so the loop actually enters its body.
break_it() { printf 'def broken(\n' > "$1/src/broken.py"; }

ralph() {  # ralph <proj> [args...] — stub on PATH, short caps
  local P="$1"; shift
  ( cd "$P" || exit 1
    PATH="$ROOT/demo/stub:$PATH" \
    timeout 60 ./ralph.sh CARD-0001 "$@" 2>&1 )
}

reasons() { cut -d'|' -f2 "$1/notify.log" 2>/dev/null | tr '\n' ' '; }

echo "S10 · ralph.sh"

# --- the loop does not run when there is nothing to do -------------------
P=$(proj)
out=$(ralph "$P"); rc=$?
eq       "S10.1  checks already pass → loop body never runs" 0 "$rc"
eq       "S10.2  ...and claude is never invoked" "" "$(grep -c 'round 1' <<<"$out" | grep -v '^0$')"
contains "S10.3  ...and a PR notification fires" "pr" "$(reasons "$P")"

# --- CRITERION 5: MAX_ITER ------------------------------------------------
P=$(proj); break_it "$P"
sed -i 's/^MAX_ITER=.*/MAX_ITER=3/' "$P/factory.conf"
out=$(STUB_ACTION=progress ralph "$P"); rc=$?
eq       "S10.4  CRITERION 5: stops at MAX_ITER rather than looping" 1 "$rc"
contains "S10.5  CRITERION 5: ...reaching exactly round 3" "round 3/3" "$out"
contains "S10.6  CRITERION 5: ...and notifies 'failed'" "failed" "$(reasons "$P")"

# --- CRITERION 6: [CLARIFY] ----------------------------------------------
P=$(proj); break_it "$P"
out=$(STUB_ACTION=clarify ralph "$P"); rc=$?
# 4, not 1. qa.sh already returned 4 for a [SCOPE]; this path returned 1, the
# same code as a crash, and run.sh had no branch for it — so a question the
# worker raised correctly came out as "the worker stopped". A question is not
# a malfunction and the two must be distinguishable.
eq       "S10.7  CRITERION 6: a [CLARIFY] exits 4, distinct from a failure" 4 "$rc"
contains "S10.8  CRITERION 6: ...notifies 'clarify'" "clarify" "$(reasons "$P")"
contains "S10.9  CRITERION 6: ...and the question itself is in the payload" \
         "Stub needs a decision" "$(cat "$P/notify.log")"

# --- B8: relaunch after a [CLARIFY] --------------------------------------
out=$(ralph "$P"); rc=$?
eq       "S10.10 relaunch WITHOUT --resume while a [CLARIFY] stands → refuses" 1 "$rc"
contains "S10.11 ...and says how to resume" "--resume" "$out"

out=$(ralph "$P" --resume); rc=$?
contains "S10.12 --resume with no answer file → refuses to clear it" "Refusing" "$out"

echo "Silently re-send." > "$P/answers/CARD-0001.md"
out=$(STUB_ACTION=progress ralph "$P" --resume); rc=$?
eq  "S10.13 B8: --resume with an answer → clears the line and proceeds" 0 \
    "$(grep -cE '^-?[[:space:]]*\[CLARIFY:' "$P/STATUS.md")"
# NOT folded into Assumptions any more. CLAUDE.md: an answer is not an
# assumption — it belongs in answers/<card>.md and is REFERENCED from
# STATUS.md, never pasted into it. Pasting produced an untagged Assumptions
# bullet that failed status-lint, so the machine handed the worker a STATUS.md
# it then had to repair.
contains "S10.14 ...and STATUS.md references the answer rather than pasting it" "answers/" \
         "$(cat "$P/STATUS.md")"

# --- soft token cap -------------------------------------------------------
P=$(proj); break_it "$P"
out=$(STUB_ACTION=progress STUB_TOKENS=400000 ralph "$P"); rc=$?
eq       "S10.15 two rounds over the soft cap → stops" 1 "$rc"
contains "S10.16 ...notifies 'too-big'" "too-big" "$(reasons "$P")"
contains "S10.17 ...and says to split the task" "split this task" "$(cat "$P/notify.log")"

# --- B6: the hard-cap sentinel -------------------------------------------
P=$(proj); break_it "$P"
out=$(STUB_ACTION=hardcap ralph "$P"); rc=$?
eq       "S10.18 B6: .hardcap on round 1 → stops, no restart" 1 "$rc"
contains "S10.19 ...and says the task was too big from the start" "round 1" "$(cat "$P/notify.log")"
eq       "S10.20 ...and the sentinel is consumed, never acted on twice" 0 \
         "$(find "$P" -maxdepth 1 -name .hardcap 2>/dev/null | wc -l)"

# --- S3: a hung model ------------------------------------------------------
P=$(proj); break_it "$P"
sed -i 's/^MAX_SECONDS=.*/MAX_SECONDS=2/' "$P/factory.conf"
out=$(STUB_ACTION=hang ralph "$P"); rc=$?
eq       "S10.21 S3: a model that never returns is killed" 1 "$rc"
contains "S10.22 ...and notifies 'timeout'" "timeout" "$(reasons "$P")"

# --- malformed output is never swallowed ----------------------------------
P=$(proj); break_it "$P"
out=$(STUB_ACTION=garbage ralph "$P"); rc=$?
eq       "S10.23 unparseable JSON → fails loudly, not used=0" 1 "$rc"
contains "S10.24 ...and says so" "no parseable usage" "$(cat "$P/notify.log")"

# --- B9: status-lint gates the round --------------------------------------
P=$(proj); break_it "$P"
awk '/^### Rejected approaches/ { print; print "- didn'"'"'t work"; next } { print }' \
    "$P/STATUS.md" > "$P/.s" && mv "$P/.s" "$P/STATUS.md"
out=$(STUB_ACTION=progress ralph "$P"); rc=$?
contains "S10.25 B9: a bad STATUS.md is reported, not silently tolerated" "lint" \
         "$(cat "$P/.ralph/CARD-0001.log" 2>/dev/null)$out"

# The lint gates the round, but only a round can fix STATUS.md — refusing to
# start deadlocks the task and costs a human intervention. The failure is
# handed to the agent instead, and the loop still runs.
contains "S10.34 a failing lint does NOT deadlock the loop — rounds still run" "round 1/" "$out"

# It must not tolerate it forever either.
P=$(proj); break_it "$P"
awk '/^### Next single action/ { print; print "one"; print "two"; next } { print }' \
    "$P/STATUS.md" > "$P/.s" && mv "$P/.s" "$P/STATUS.md"
out=$(STUB_ACTION=progress ralph "$P"); rc=$?
eq       "S10.35 three rounds of a broken STATUS.md → stops" 1 "$rc"
contains "S10.36 ...and says the schema is the reason" "schema lint" "$(cat "$P/notify.log")"

# --- S4: [ASSUME] surfaces without stopping --------------------------------
P=$(proj); break_it "$P"
sed -i 's/^MAX_ITER=.*/MAX_ITER=2/' "$P/factory.conf"
out=$(STUB_ACTION=assume ralph "$P"); rc=$?
contains "S10.27 S4: an [ASSUME] notifies..." "Stub filled a gap" "$(cat "$P/notify.log")"
contains "S10.28 ...but does not stop the loop (it ran to MAX_ITER)" "round 2/2" "$out"

# --- no exit path is silent ------------------------------------------------
P=$(proj); break_it "$P"
sed -i 's/^MAX_ITER=.*/MAX_ITER=2/' "$P/factory.conf"
STUB_ACTION=progress ralph "$P" >/dev/null 2>&1
eq  "S10.29 every exit path notifies exactly once" 1 "$(wc -l < "$P/notify.log")"

# --- the worker cannot raise its own caps ----------------------------------
hits=$(grep -cE '^(MAX_ITER|MAX_SECONDS|SOFT_TOKENS)=' "$ROOT/ralph.sh" || true)
eq  "S10.30 caps come from factory.conf, never hardcoded in the loop" 0 "$hits"
contains "S10.31 factory.conf is product-owned, so gate 8 guards it" "factory.conf" \
         "$(cat "$ROOT/scripts/product-owned.txt")"

# A live round reports input_tokens=2 / output_tokens=8 with ~21k in the cache
# fields. Summing only input+output undercounts by 3 orders of magnitude and
# the soft cap becomes dead code. The stub now emits the real shape, so this
# reaching 'too-big' proves the cache fields are counted.
P=$(proj); break_it "$P"
out=$(STUB_ACTION=progress STUB_TOKENS=400000 ralph "$P"); rc=$?
contains "S10.33 cached tokens count toward the soft cap" "too-big" "$(reasons "$P")"

# The grep spelling (lib.sh) and the awk spelling (ralph.sh) must agree.
# They are necessarily written differently — awk reads "\[" in a -v variable
# as a plain "[" — so the only way to keep them honest is to test them.
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
agree=1
for line in '- [CLARIFY:P1:REQ-006] x' '[CLARIFY:P1:REQ-006] x' '  - [CLARIFY:P1:REQ-006] x' \
            'no signal here' '<!-- [CLARIFY:P1:REQ-###] guidance -->' '- [ASSUME:P2:REQ-001] y'; do
  g=$(printf '%s\n' "$line" | grep -cE "$SIGNAL_CLARIFY_RE")
  a=$(printf '%s\n' "$line" | awk '/^-?[[:space:]]*\[CLARIFY:/ { n++ } END { print n+0 }')
  [ "$g" = "$a" ] || agree=0
done
eq  "S10.32 the grep and awk signal patterns agree on every fixture" 1 "$agree"

summary
