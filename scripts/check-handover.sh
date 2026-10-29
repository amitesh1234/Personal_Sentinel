#!/usr/bin/env bash
# ============================================================================
#  GATE 10 — the task log check
#
#  `STATUS.md` dies at merge. `knowledge/` records how the system works NOW and
#  keeps no history. Between them sits the one thing nothing else stores: what
#  task NNNN did, and — far more expensively — what it TRIED and rejected.
#  `logs/tasks/<NNNN>-<slug>.md` is where that lands permanently, and this gate
#  is what stops it being written the way a summary is written: plausibly.
#
#  DETERMINISTIC ONLY. No model scores this file, ever. Scoring doc quality
#  with a model reintroduces the correlated judge at exactly the place the
#  system is supposed to be objective — and the failure mode of a summary is
#  not verbosity, it is plausibility: it reads beautifully and omits the dead
#  end. Every check below is a grep, a parse, or a git query.
#
#  Following the same rule as status-lint.sh: FIX THE SCHEMA, NOT THE PROSE
#  STYLE. A missing section is detectable. A vague paragraph is not, so we do
#  not pretend to check it. Two criteria do more than presence, and they are
#  the reason this file exists at all:
#
#    H11  nothing recorded in STATUS.md's `### Rejected approaches` may be
#         dropped on the way into the task log — matched on the ANCHOR, so the
#         agent may reword freely and may not drop.
#    H12  every rejected bullet names an observable failure. "didn't work"
#         fails. You cannot satisfy H12 with plausible prose.
#
#  Everything else here is bookkeeping, and bookkeeping is cheap.
#
#  Usage:  check-handover.sh                 run the gate over the cwd
#          check-handover.sh --emit-index    print the regenerated index
# ============================================================================
set -uo pipefail

# Source the library from beside this script, but operate on the CURRENT
# working directory. Never cd to the script's own root: checks.sh already cds
# to the repo under test, and a gate that relocates to wherever its own copy
# happens to live would silently audit the wrong repository — passing
# vacuously while the repo it was pointed at goes unchecked.
LIB="$(cd "$(dirname "$0")" && pwd)/lib.sh"
# shellcheck source=scripts/lib.sh
. "$LIB"

LOGDIR="logs/tasks"
INDEX="$LOGDIR/index.md"
INDEX_CAP=${INDEX_CAP:-2000}

# The seven mandatory `## ` sections, in the order the template defines them.
SECTIONS=(
  "What changed"
  "Why this approach"
  "Rejected approaches"
  "Requirements satisfied"
  "Assumptions made"
  "Knowledge docs touched"
  "Watch out for"
)

# The frontmatter keys H3 requires. status/merged_at/files_changed are optional:
# a task log is created at the START of the task, so it cannot know them yet.
REQUIRED_FM=(type card title req_ids branch commits)

# --- shared vocabulary with status-lint.sh ---------------------------------
# These two regexes are COPIED VERBATIM from scripts/status-lint.sh. They are
# one definition used by two gates: status-lint decides what counts as an
# anchor on the way INTO STATUS.md, and H11/H12 below decide what counts as the
# same anchor on the way OUT. If they ever disagree, an entry that satisfies
# one gate is unrecordable under the other. lib.sh is where they would ideally
# live; until they do, demo/t/s15-handover.sh asserts the two files hold these
# lines byte-for-byte identically, so drift is a red test rather than a silent
# hole.
#
# An observable failure: a backticked test name, a path:line, or a quoted
# error string. Single quotes are deliberately NOT accepted — "didn't work,
# wasn't clean" would pair its own apostrophes and pass as a quoted string.
ANCHOR_RE="\`[^\`]+\`|\"[^\"]+\"|[[:alnum:]_./-]+:[0-9]+"

# The iteration segment is OPTIONAL, so a tag written before it existed
# still passes. P<n> stays required: an ungraded assumption is the one
# nobody can route.
ASSUME_RE='\[ASSUME:P[0-9]+(:i[0-9]+)?:REQ-[0-9]+\]'

# A commit SHA. git's own abbreviation floor is 7; below that the SHA is not
# reliably unique, so a 6-char stub is a fail rather than a lookup.
SHA_RE='^[0-9a-fA-F]{7,40}$'

# Credential shapes. Thresholds sit deliberately above a 40-char git SHA: a
# task log legitimately quotes full SHAs, and a gate that cries wolf on those
# gets worked around within a day.
SECRET_RES=(
  'sk-[A-Za-z0-9_-]{16,}'
  'gh[pousr]_[A-Za-z0-9]{20,}'
  'xox[abprs]-[A-Za-z0-9-]{20,}'
  'AKIA[0-9A-Z]{16}'
  '-----BEGIN[ A-Z]*PRIVATE KEY-----'
  '[0-9a-fA-F]{48,}'
  '[A-Za-z0-9+/]{64,}={0,2}'
)

rc=0
err() {           # err <criterion> <message...>
  local h="$1"; shift
  echo "FAIL: [$h] $*" >&2
  rc=1
}

# --- text helpers ----------------------------------------------------------
# Body of one `## ` section: every line after its header, up to the next one.
sec_body() {      # sec_body <file> <section>
  awk -v h="## $2" '
    /^## / { p = (h == $0); next }
    p      { print }
  ' "$1"
}

# Body of one `### ` section — the shape STATUS.md uses.
sec_body3() {     # sec_body3 <file> <section>
  awk -v h="### $2" '
    /^### / { p = (h == $0); next }
    p       { print }
  ' "$1"
}

# Blank lines and HTML comments are scaffolding, not content: `handover.sh new`
# ships comment prompts in the three sections git cannot generate, and those
# must read as EMPTY so the gate stays red until a human-shaped answer replaces
# them.
strip_noise() {   # strip_noise  < body
  awk '
    /<!--/                  { inc = 1 }
    inc                     { if (/-->/) inc = 0; next }
    { sub(/[[:space:]]+$/, "") }
    /^[[:space:]]*$/        { next }
    { print }
  '
}

# One entry per line, continuation lines folded into the bullet above them, so
# a wrapped entry is judged as one entry rather than two.
fold_entries() {  # fold_entries  < body
  awk '
    /^[-*] /  { if (n) print e; e = $0; n = 1; next }
    n         { e = e " " $0; next }
    { print }
    END       { if (n) print e }
  '
}

# `[a, b]` -> `a b`. Deliberately not a YAML parser; the bracket form is
# checked separately so anything else is loud rather than half-read.
vals() {          # vals <raw-frontmatter-value>
  printf '%s' "$1" | tr -d '[]"' | tr ',' ' ' | tr -s '[:space:]' ' ' \
    | awk '{ $1 = $1; print }'
}

# Anchors compare on their content, not their punctuation: STATUS.md may carry
# `test_x` and the task log may carry "test_x" and they are the same anchor.
unquote() {       # unquote  < text
  tr -d '`"'
}

# --- index -----------------------------------------------------------------
# THE GATE OWNS THE INDEX FORMAT. `handover.sh index` asks this script to
# render it rather than holding a second copy of the format, because H15
# compares the committed index against a regeneration — two implementations of
# one format is exactly the drift H15 exists to catch.
index_line() {    # index_line <file>
  local f="$1" card title reqs when st state
  card="$(fm "$f" card)"
  title="$(fm "$f" title)"
  reqs="$(vals "$(fm "$f" req_ids)")"
  when="$(fm "$f" merged_at)"
  st="$(fm "$f" status)"
  if [ -n "$when" ]; then
    state="merged ${when%%T*}"
  elif [ -n "$st" ]; then
    state="$st"
  else
    state="unmerged"
  fi
  printf -- '- %s · %s · %s · %s\n' "$card" "$title" "$reqs" "$state"
}

emit_index() {
  local f
  shopt -s nullglob
  for f in "$LOGDIR"/[0-9][0-9][0-9][0-9]-*.md; do
    [ -f "$f" ] || continue
    index_line "$f"
  done
}

if [ "${1:-}" = "--emit-index" ]; then
  emit_index
  exit 0
fi

[ "$#" -eq 0 ] || fail "usage: check-handover.sh [--emit-index]"

# --- which task is this? ---------------------------------------------------
# Three sources, most specific first. STATUS.md names the task explicitly and
# is linted into existence before every round; a branch named for its task is
# the next best thing; and a repository holding exactly one task log has an
# unambiguous answer, which is what a freshly scaffolded repo looks like before
# anyone has written a STATUS.md.
#
# Nothing is read from the environment. ralph.sh spawns this as a child, so a
# trusted env var would be an agent-controlled kill switch for the whole gate.
# Audit finding B1.
card_id() {
  local id="" b base n f
  if [ -f STATUS.md ]; then
    id="$(sec_body3 STATUS.md "Card" | grep -oE 'CARD-[0-9]+' | head -n 1 \
          | cut -d- -f2)"
  fi
  if [ -z "$id" ]; then
    b="$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
    base="${b##*/}"
    id="$(printf '%s' "$base" | grep -oE '^[0-9]{1,6}')"
  fi
  if [ -z "$id" ]; then
    n=0
    shopt -s nullglob
    for f in "$LOGDIR"/[0-9][0-9][0-9][0-9]-*.md; do
      [ -f "$f" ] || continue
      n=$((n + 1))
      id="$(basename "$f")"
      id="${id%%-*}"
    done
    if [ "$n" -ne 1 ]; then
      id=""
    fi
  fi
  [ -n "$id" ] || return 1
  printf '%04d\n' "$((10#$id))"
}

[ -d "$LOGDIR" ] || fail "$LOGDIR/ is missing — run setup/scaffold.sh"
[ -f .card-reqs ] || fail ".card-reqs is missing — this worktree was never stamped"
CARD_REQS="$(tr -d '\r' < .card-reqs | tr '\n' ' ' | tr -s ' ')"

CARD="$(card_id)" || fail "cannot tell which task this is — STATUS.md names no CARD-NNNN, the branch name carries no task number, and $LOGDIR/ does not hold exactly one task log"

# --- H1 / H2: exactly one task log, and it is this task's ------------------
shopt -s nullglob
DOCS=( "$LOGDIR/$CARD"-*.md )
if [ "${#DOCS[@]}" -eq 0 ]; then
  fail "[H1] no task log for task $CARD — expected a file at $LOGDIR/$CARD-<slug>.md"
fi
if [ "${#DOCS[@]}" -gt 1 ]; then
  echo "FAIL: [H2] task $CARD has more than one task log:" >&2
  printf '        %s\n' "${DOCS[@]}" >&2
  exit 1
fi
DOC="${DOCS[0]}"
echo "  ok   H1  task log: $DOC"

# --- H3 / H4: frontmatter parses, and carries what the index needs ---------
# S15.5: malformed frontmatter must fail LOUDLY. fm() returns empty for a key
# it cannot see, which on its own is indistinguishable from an absent key — so
# the block is shape-checked first and the parse never silently half-succeeds.
fm_ok=1
if [ "$(head -n 1 "$DOC")" != "---" ]; then
  err H3 "$DOC does not open with a '---' frontmatter fence"
  fm_ok=0
else
  CLOSE="$(awk 'NR > 1 && $0 == "---" { print NR; exit }' "$DOC")"
  if [ -z "$CLOSE" ]; then
    err H3 "$DOC has an unterminated frontmatter block (no closing '---')"
    fm_ok=0
  else
    BADFM="$(awk -v c="$CLOSE" '
      NR > 1 && NR < c && $0 !~ /^[[:space:]]*$/ &&
      $0 !~ /^[A-Za-z_][A-Za-z0-9_]*:([[:space:]].*)?$/ { print NR ": " $0 }
    ' "$DOC")"
    if [ -n "$BADFM" ]; then
      err H3 "$DOC has unparseable frontmatter — every line must be 'key: value':"
      printf '        %s\n' "$BADFM" >&2
      fm_ok=0
    fi
  fi
fi

if [ "$fm_ok" -eq 1 ]; then
  for k in "${REQUIRED_FM[@]}"; do
    if ! awk -v c="$CLOSE" -v k="$k" '
          NR > 1 && NR < c && index($0, k ": ") == 1 { f = 1 }
          NR > 1 && NR < c && $0 == k ":"           { f = 1 }
          END { exit !f }
        ' "$DOC"; then
      err H3 "$DOC frontmatter is missing the '$k' field"
      fm_ok=0
    fi
  done
fi

RAW_REQS=""; RAW_COMMITS=""
if [ "$fm_ok" -eq 1 ]; then
  [ "$(fm "$DOC" type)" = "Handover" ] || \
    err H4 "$DOC has type '$(fm "$DOC" type)' — the only accepted type is 'Handover'"

  [ "$(fm "$DOC" card)" = "$CARD" ] || \
    err H1 "$DOC is named for task $CARD but its frontmatter says card '$(fm "$DOC" card)'"

  [ -n "$(fm "$DOC" title)" ]  || err H3 "$DOC has an empty 'title'"
  [ -n "$(fm "$DOC" branch)" ] || err H3 "$DOC has an empty 'branch'"

  RAW_REQS="$(fm "$DOC" req_ids)"
  RAW_COMMITS="$(fm "$DOC" commits)"
  case "$RAW_REQS" in
    \[*\]) ;;
    *) err H3 "$DOC req_ids must be a '[A, B]' list, found '$RAW_REQS'"; fm_ok=0;;
  esac
  case "$RAW_COMMITS" in
    \[*\]) ;;
    *) err H3 "$DOC commits must be a '[a3f9c21, ...]' list, found '$RAW_COMMITS'"; fm_ok=0;;
  esac
fi
if [ "$fm_ok" -eq 1 ]; then
  echo "  ok   H3  frontmatter parses and is complete"
fi

# --- H5 / H6: the seven sections, in order, none of them blank -------------
FOUND="$(grep -E '^## ' "$DOC" | sed 's/^## //; s/[[:space:]]*$//')"
WANT="$(printf '%s\n' "${SECTIONS[@]}")"
# Only the seven are compared, so a task that adds an eighth section of its own
# is not punished for it — but the seven must still appear in the given order.
SEEN="$(printf '%s\n' "$FOUND" | grep -Fx -f <(printf '%s\n' "${SECTIONS[@]}"))"
missing=0
for s in "${SECTIONS[@]}"; do
  if ! printf '%s\n' "$FOUND" | grep -qFx "$s"; then
    err H5 "$DOC is missing the '## $s' section"
    missing=1
  fi
done
if [ "$missing" -eq 0 ] && [ "$SEEN" != "$WANT" ]; then
  err H5 "$DOC has all seven sections but not in the required order — expected:"
  printf '        ## %s\n' "${SECTIONS[@]}" >&2
fi
if [ "$missing" -eq 0 ]; then
  for s in "${SECTIONS[@]}"; do
    if [ -z "$(sec_body "$DOC" "$s" | strip_noise)" ]; then
      err H6 "$DOC section '## $s' is empty — write the literal '- none' when there is genuinely nothing, so emptiness is a visible choice"
    fi
  done
fi

# --- H7: req_ids is EXACTLY .card-reqs -------------------------------------
FM_REQS="$(vals "$RAW_REQS")"
for r in $CARD_REQS; do
  case " $FM_REQS " in
    *" $r "*) ;;
    *) err H7 "$r is in .card-reqs but not in $DOC req_ids";;
  esac
done
for r in $FM_REQS; do
  case " $CARD_REQS " in
    *" $r "*) ;;
    *) err H7 "$r is in $DOC req_ids but this task does not claim it in .card-reqs";;
  esac
done

# --- H8: every REQ names an acceptance test that is actually on disk -------
#
# Skipped in the worker phase, for the same reason gate 6 is: QA writes the
# acceptance tests and the worker is forbidden to. Leaving it on made
# `while ! ./checks.sh` unsatisfiable for the first task of any story — the
# worker could not pass, so run.sh never reached qa.sh, so the tests were
# never written. The first agent run found that deadlock and asked about it.
REQSAT="$(sec_body "$DOC" "Requirements satisfied" | strip_noise | fold_entries)"
H8_REQS="$CARD_REQS"
if [ "${FACTORY_PHASE:-}" = worker ]; then
  echo "  skip H8  worker phase — QA writes the acceptance tests"
  H8_REQS=""
fi
for r in $H8_REQS; do
  line="$(printf '%s\n' "$REQSAT" | grep -F -- "$r" | head -n 1)"
  if [ -z "$line" ]; then
    err H8 "'## Requirements satisfied' has no line for $r"
    continue
  fi
  hit=""
  for p in $(printf '%s' "$line" | unquote | grep -oE '[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)+'); do
    if [ -f "$p" ]; then
      hit="$p"
      break
    fi
  done
  if [ -z "$hit" ]; then
    err H8 "$r points at no acceptance test file that exists on disk — '$line'"
  fi
done

# --- H12: every rejected bullet names an observable failure ----------------
# The bullet the next task pays for twice if it is vague, so it is the
# strictest check in the gate.
REJ="$(sec_body "$DOC" "Rejected approaches" | strip_noise)"
REJ_ENTRIES="$(printf '%s\n' "$REJ" | fold_entries)"
if [ "$REJ" = "- none" ]; then
  echo "  ok   H12 rejected approaches: none recorded"
else
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in
      "- "*|"* "*) ;;
      *) err H12 "'## Rejected approaches' entries must start with '- ' — '$line'"; continue;;
    esac
    printf '%s' "$line" | grep -Eq -- "$ANCHOR_RE" || \
      err H12 "rejected approach names no observable failure (want a \`test name\`, a path:line, or a \"quoted error\") — '$line'"
  done <<< "$REJ_ENTRIES"
fi

# --- H13: every assumption is tagged, or the section is `- none` -----------
ASM="$(sec_body "$DOC" "Assumptions made" | strip_noise)"
if [ "$ASM" != "- none" ]; then
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf '%s' "$line" | grep -Eq -- "$ASSUME_RE" || \
      err H13 "assumption carries no [ASSUME:P<n>:REQ-###] tag and cannot be tracked as a merge blocker — '$line'"
  done <<< "$(printf '%s\n' "$ASM" | fold_entries)"
fi

# --- H11: nothing dropped between STATUS.md and here -----------------------
# THE CHECK THAT EARNS THIS FILE. Matched on the ANCHOR, not the wording: the
# agent may rewrite the sentence however it likes, it may not lose the one
# token the next task needs — `test_session_persistence`, or
# tests/unit/test_session.py:88. An entry survives if ANY of its anchors
# survives, because rephrasing legitimately drops one of two.
if [ -f STATUS.md ]; then
  SREJ="$(sec_body3 STATUS.md "Rejected approaches" | strip_noise | fold_entries)"
  if [ -z "$SREJ" ] || [ "$SREJ" = "- none" ]; then
    echo "  ok   H11 STATUS.md records no rejected approach — nothing to carry forward"
  else
    HAYSTACK="$(printf '%s\n' "$REJ_ENTRIES" | unquote)"
    carried=0
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      anchors="$(printf '%s' "$entry" | grep -oE -- "$ANCHOR_RE" | unquote)"
      if [ -z "$anchors" ]; then
        # status-lint.sh is what stops this reaching here; if it did, the entry
        # has nothing to match on and the drop cannot be detected either way.
        err H11 "STATUS.md rejected entry names no anchor, so it cannot be carried forward — '$entry'"
        continue
      fi
      kept=0
      while IFS= read -r a; do
        [ -n "$a" ] || continue
        case "$HAYSTACK" in *"$a"*) kept=1; break;; esac
      done <<< "$anchors"
      if [ "$kept" -eq 0 ]; then
        err H11 "a dead end recorded in STATUS.md is about to die with it — it is not in $DOC:"
        echo "        $entry" >&2
        echo "        (keep any one of its anchors: $(printf '%s' "$anchors" | tr '\n' ' '))" >&2
      else
        carried=$((carried + 1))
      fi
    done <<< "$SREJ"
    [ "$carried" -eq 0 ] || echo "  ok   H11 $carried rejected approach(es) carried forward from STATUS.md"
  fi
else
  # Not a skip route anyone can take deliberately: gate 5's acceptance suite
  # and status-lint.sh both run against a repo that has a STATUS.md, and a task
  # that deleted it has bigger problems than this gate.
  echo "  ok   H11 no STATUS.md in this repo — nothing to carry forward"
fi

# --- H18: no credential-shaped strings, ever, in a permanent file ----------
for re in "${SECRET_RES[@]}"; do
  if grep -Eq -- "$re" "$DOC"; then
    err H18 "$DOC contains a credential-shaped string matching /$re/ — this file is permanent"
  fi
done

# --- H15 / H16 / H17: the index --------------------------------------------
if [ ! -f "$INDEX" ]; then
  err H15 "$INDEX is missing — regenerate it with ./scripts/handover.sh index"
else
  n="$(grep -c "^- $CARD " "$INDEX")" || n=0
  if [ "$n" -eq 0 ]; then
    err H15 "$INDEX has no line for task $CARD — regenerate it with ./scripts/handover.sh index"
  elif [ "$n" -ne 1 ]; then
    err H16 "$INDEX has $n lines for task $CARD — one line per task is what makes the index flat-cost"
  fi
  TMPIDX="$(mktemp)" || fail "cannot create a temp file"
  emit_index > "$TMPIDX"
  if ! diff -u "$INDEX" "$TMPIDX" > /dev/null 2>&1; then
    err H15 "$INDEX does not match what it regenerates to — it is hand-edited or stale:"
    diff -u "$INDEX" "$TMPIDX" | sed 's/^/        /' >&2
  fi
  rm -f "$TMPIDX"
fi

# --- git-backed criteria ----------------------------------------------------
# base_ref() hardcodes main and fails loudly if it cannot be resolved in a repo
# that has commits. A repo with no commits has no diff and no reachability, so
# H9/H10/H14/H17 are skipped there — everything above still applied.
if ! BASE="$(base_ref)"; then
  echo "  (no commits yet — H9/H10/H14/H17 skipped; H1-H8 and H11-H16 still enforced)"
  exit "$rc"
fi

# --- H9: every SHA is real, long enough, and on this branch ----------------
FM_COMMITS="$(vals "$RAW_COMMITS")"
for c in $FM_COMMITS; do
  if ! printf '%s' "$c" | grep -Eq -- "$SHA_RE"; then
    err H9 "commit '$c' is not a 7+ character hex SHA — git's own abbreviation floor is 7, and below it a SHA is not reliably unique"
    continue
  fi
  if ! git rev-parse -q --verify "$c^{commit}" > /dev/null 2>&1; then
    err H9 "commit '$c' does not resolve to a commit in this repository"
    continue
  fi
  if ! git merge-base --is-ancestor "$c" HEAD > /dev/null 2>&1; then
    err H9 "commit '$c' is not reachable from HEAD — it belongs to another branch"
  fi
done

# --- H10: knowledge docs listed are exactly the knowledge docs changed -----
CHANGED_K="$(git diff --name-only "$BASE" -- knowledge 2>/dev/null; git diff --name-only --cached "$BASE" -- knowledge 2>/dev/null \
             | grep -E '\.md$' | LC_ALL=C sort)"
LISTED_K="$(sec_body "$DOC" "Knowledge docs touched" | strip_noise | fold_entries \
            | grep -E '^[-*] ' | sed 's/^[-*][[:space:]]*//' | unquote \
            | sed 's/[[:space:]]*$//' | grep -v '^none$' | LC_ALL=C sort)"
if [ "$CHANGED_K" != "$LISTED_K" ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '%s\n' "$LISTED_K" | grep -qFx "$f" || \
      err H10 "this task changed $f but '## Knowledge docs touched' does not list it"
  done <<< "$CHANGED_K"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '%s\n' "$CHANGED_K" | grep -qFx "$f" || \
      err H10 "'## Knowledge docs touched' lists $f but this task's diff does not touch it"
  done <<< "$LISTED_K"
fi

# --- H14: logs/tasks/ is append-only from any one task's point of view -----
# A path guard, same shape as gate 8: a task may write its own log and the
# regenerated index, and nothing else under logs/tasks/. Rewriting an earlier
# task's record is rewriting history this task does not own — and it is the one
# edit that would make the whole bundle untrustworthy.
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if [ "$f" = "$DOC" ] || [ "$f" = "$INDEX" ]; then
    continue
  fi
  err H14 "this task modifies $f, which belongs to another task — $LOGDIR/ is append-only"
done <<< "$( { git diff --name-only "$BASE" -- "$LOGDIR"; git diff --name-only --cached "$BASE" -- "$LOGDIR"; } 2>/dev/null | sort -u)"

# --- H17: the index budget, ratcheted --------------------------------------
# Same ratchet as the knowledge manifest. Pre-existing debt raises [SCOPE:P2]
# and lets the task through, because otherwise one task's mess halts every
# unrelated task until somebody does a cleanup.
ratchet "H17 task index" "$INDEX" "$INDEX_CAP" "$BASE" || rc=1

exit "$rc"
