#!/usr/bin/env bash
# ============================================================================
#  pre-compact.sh — the PreCompact hook.  COMPACTION NEVER HAPPENS.
#
#  Invariant 5: state lives in files. A summarized continuation is a lossy
#  copy of STATUS.md that nobody can diff, and the next round reads the copy
#  instead of the file. So this hook does not "improve" compaction — it
#  refuses it, records enough to restart from scratch, and exits 2.
#
#  Exit 2 is the contract: it blocks the call in EVERY permission mode, and
#  its stderr is fed back to the model. Exit 0 would let compaction proceed.
#
#  Four things happen before that exit, in this order:
#    1. a `## Blocked` entry lands in STATUS.md          (so a fresh round knows)
#    2. uncommitted work becomes a WIP commit             (so it is not lost)
#    3. `.hardcap` is written                             (so ralph.sh can see it)
#    4. exit 2                                            (so nothing is summarized)
#
#  FACTORY_CARD_ID and FACTORY_ITER come from ralph.sh's environment, which it
#  exports onto the `claude` process; this hook is a grandchild and inherits
#  them. An earlier draft of this file read ${ID} and ${ITER} — variables that
#  live in ralph.sh's *shell*, not in this process — which crashes under set -u
#  and, without it, commits the message "WIP: card  iteration  hit context cap".
#  So: both are required, and missing either is a loud failure. Audit B5.
#
#  Self-contained on purpose: no `. scripts/lib.sh`. It runs in whatever
#  worktree the session is in, and a hook that fails to run is a hook that
#  silently permits compaction.
# ============================================================================
set -uo pipefail

# Exit 2 = "blocked". Used for the misconfigured case too: a hook that cannot
# tell which card it is protecting must still not let the session compact.
BLOCK=2
say()  { printf 'pre-compact: %s\n' "$*" >&2; }
die()  { say "$*"; say "compaction BLOCKED (hook is misconfigured — fix the caller)"; exit "$BLOCK"; }

# --- 1. the two variables ralph.sh must export -------------------------
CARD="${FACTORY_CARD_ID:-}"
ITER="${FACTORY_ITER:-}"
[ -n "$CARD" ] || die "FACTORY_CARD_ID is unset — ralph.sh must export it onto the claude process"
[ -n "$ITER" ] || die "FACTORY_ITER is unset — ralph.sh must export it onto the claude process"
case "$ITER" in
  ''|*[!0-9]*) die "FACTORY_ITER is '$ITER', which is not an iteration number" ;;
esac

# --- 2. the hook payload ----------------------------------------------
# Claude Code feeds PreCompact a JSON object on stdin (session_id,
# transcript_path, trigger: manual|auto). Read it only when stdin is not a
# terminal, so running this by hand does not hang waiting for input.
PAYLOAD=""
if [ ! -t 0 ]; then PAYLOAD="$(cat || true)"; fi
jqval() {         # jqval <key> — empty when jq is absent or the key is missing
  command -v jq >/dev/null 2>&1 || return 0
  [ -n "$PAYLOAD" ] || return 0
  printf '%s' "$PAYLOAD" | jq -r --arg k "$1" '.[$k] // empty' 2>/dev/null || true
}
TRIGGER="$(jqval trigger)"; TRIGGER="${TRIGGER:-unknown}"
TRANSCRIPT="$(jqval transcript_path)"

# Token count. FACTORY_TOKENS wins when the caller knows the real number;
# otherwise estimate ceil(bytes/4) off the transcript — the same deliberately
# wrong-in-one-direction metric the budgets gate uses (ADR-0002). Recorded as
# an estimate rather than omitted: "how big was it" is the first question
# asked when a card hits the cap.
TOKENS="${FACTORY_TOKENS:-}"
TOKEN_NOTE="reported"
if [ -z "$TOKENS" ]; then
  TOKEN_NOTE="estimated from the transcript"
  if [ -n "$TRANSCRIPT" ] && [ -f "$TRANSCRIPT" ]; then
    TOKENS=$(( ( $(wc -c < "$TRANSCRIPT") + 3 ) / 4 ))
  else
    TOKENS=0
    TOKEN_NOTE="unknown (no transcript)"
  fi
fi

# --- 3. locate the worktree -------------------------------------------
# From the session's cwd, never from this script's path: ralph.sh runs in a
# worktree, and the worktree's STATUS.md is the one that matters.
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$ROOT" ] || die "not inside a git worktree (cwd: $PWD) — cannot record the cap"
cd "$ROOT" || die "cannot enter $ROOT"

STAMP="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
# .hardcap is a runtime sentinel, never a commit. Excluded from both the
# dirty check and the staging below so a second cap does not commit the first.
SPEC=(-- . ':(exclude).hardcap')

DIRTY=""
[ -z "$(git status --porcelain "${SPEC[@]}" 2>/dev/null)" ] || DIRTY=1

# --- 4. STATUS.md — the entry a fresh round actually reads -------------
ENTRY="- [HARDCAP] card $CARD iteration $ITER hit the context cap at ~${TOKENS} tokens"
ENTRY="$ENTRY ($TOKEN_NOTE, trigger: $TRIGGER, $STAMP). Compaction was blocked; restart from this file."

if [ -f STATUS.md ] && grep -q '^### Blocked[[:space:]]*$' STATUS.md; then
  # Insert as the last entry of the existing `### Blocked` section and drop
  # the `- none` placeholder. Appending a new heading at the end of the file
  # instead would land inside `### Next single action`, and status-lint.sh
  # requires that section to be exactly one line — the next round would then
  # fail its lint before it could read the entry we just wrote.
  TMP="$(mktemp)" || die "cannot create a temp file"
  # Written to a temp file and copied back, never mv'd: the copy keeps
  # STATUS.md's inode, mode and owner, which matters when the session runs as
  # delivery inside a tree the root directory's sticky bit is protecting.
  if ! { awk -v entry="$ENTRY" '
    /^### / {
      if (inblk && !ins) { print entry; ins = 1 }
      inblk = ($0 ~ /^### Blocked[[:space:]]*$/)
      print; next
    }
    inblk && /^- none[[:space:]]*$/ { next }
    { print }
    END { if (inblk && !ins) print entry }
  ' STATUS.md > "$TMP" && cat "$TMP" > STATUS.md; }; then
    say "could not update STATUS.md"
  fi
  rm -f "$TMP"
else
  # No STATUS.md, or one without the schema: still leave the record, under a
  # heading of its own.
  { printf '\n## Blocked\n%s\n' "$ENTRY"; } >> STATUS.md || say "could not append to STATUS.md"
fi

# --- 5. the WIP commit -------------------------------------------------
# Only when there was something uncommitted BEFORE we touched STATUS.md.
# An empty WIP commit is noise in the one history a human reads by hand.
SHA="none"
if [ -n "$DIRTY" ]; then
  GITC=(-c commit.gpgsign=false)
  git config user.email >/dev/null 2>&1 || GITC+=(-c user.email=delivery@factory.local)
  git config user.name  >/dev/null 2>&1 || GITC+=(-c user.name=factory-delivery)
  if git add -A "${SPEC[@]}" 2>/dev/null &&
     git "${GITC[@]}" commit -q --no-verify -m "WIP: card $CARD iteration $ITER hit context cap"
  then
    SHA="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
  else
    say "the WIP commit failed — uncommitted work is still in the worktree"
  fi
fi

# --- 6. .hardcap — the only channel ralph.sh has -----------------------
# The hook runs inside the `claude` subprocess; the loop sees an exit code and
# possibly no JSON at all. This file is how it learns a cap was hit rather
# than inferring it. ralph.sh reads `iter=`, acts, and deletes the file.
# Audit B6. KEY NAMES ARE AN INTERFACE — ralph.sh greps `^iter=`.
cat > "$ROOT/.hardcap" <<EOF || say "could not write .hardcap — ralph.sh will not see this cap"
card=$CARD
iter=$ITER
tokens=$TOKENS
token_source=$TOKEN_NOTE
trigger=$TRIGGER
commit=$SHA
at=$STAMP
EOF

say "card $CARD iteration $ITER hit the context cap (~$TOKENS tok); WIP=$SHA; STATUS.md updated"
say "compaction BLOCKED. Do not summarize. Stop this session — the next round reads STATUS.md."
exit "$BLOCK"
