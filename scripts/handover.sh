#!/usr/bin/env bash
# ============================================================================
#  handover.sh — create, index and QUERY the task log bundle in logs/tasks/
#
#  Three verbs, one script, because they share one definition of where a task
#  log lives and what its frontmatter means. Three scripts would be three
#  chances for that definition to drift.
#
#    new <task-id>    generate the skeleton from git and .card-reqs
#    index            regenerate logs/tasks/index.md from frontmatter
#    query <terms>    grep the bundle; print task ID, title, matching section
#
#  MOST OF A TASK LOG IS GENERATED, NOT WRITTEN. Task number, title, REQ-IDs,
#  branch, commits, files changed and the knowledge docs the diff touched are
#  all mechanically extractable, so no agent gets to be creative about them.
#  What is left for the agent is exactly what git cannot show: what changed,
#  why this approach, what to watch out for — plus the two sections carried
#  across from STATUS.md, which `new` copies rather than re-derives.
#
#  `new` is run at the START of a task, not the end. A log written freehand in
#  the final minutes is the agent summarising its own work at the moment it
#  most wants to be finished, which is the pattern this system exists to break.
#  The three prose sections ship as HTML comments, which gate 10's H6 reads as
#  EMPTY — so the oracle stays red until they are genuinely answered.
#
#  `query` is the verb that decides whether any of this was worth building.
#  A log bundle nobody reads before choosing an approach is a museum. Ten lines
#  of grep is the whole retrieval path: over a few hundred structured,
#  cross-linked markdown files a vector store buys fuzzy matching you do not
#  need, adds an index that goes stale between merges, and replaces a
#  deterministic lookup with a probabilistic one.
#
#  Deterministic. No model, no network.
# ============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$HERE/lib.sh"
# Operate on the CURRENT working directory, never on this script's own repo.

LOGDIR="logs/tasks"
INDEX="$LOGDIR/index.md"
GATE="$HERE/check-handover.sh"

usage() {
  cat >&2 <<'USAGE'
usage: handover.sh new <task-id>      generate logs/tasks/<NNNN>-<slug>.md
       handover.sh index              regenerate logs/tasks/index.md
       handover.sh query <terms...>   search the bundle before you commit to
                                      an approach; prints task, title, section
USAGE
  exit 2
}

# --- index ------------------------------------------------------------------
# The FORMAT lives in check-handover.sh, because gate 10's H15 compares the
# committed index against a regeneration — two implementations of one format is
# precisely the drift H15 exists to catch, so there is only ever one.
cmd_index() {
  [ -d "$LOGDIR" ] || fail "$LOGDIR/ is missing — run setup/scaffold.sh"
  [ -x "$GATE" ] || fail "cannot find $GATE, which owns the index format"
  local tmp
  tmp="$(mktemp)" || fail "cannot create a temp file"
  if ! "$GATE" --emit-index > "$tmp"; then
    rm -f "$tmp"
    fail "could not regenerate the index"
  fi
  cat "$tmp" > "$INDEX" || { rm -f "$tmp"; fail "cannot write $INDEX"; }
  rm -f "$tmp"
  echo "  wrote $INDEX ($(wc -l < "$INDEX" | tr -d ' ') task(s), $(tok "$INDEX") tok)"
}

# --- query ------------------------------------------------------------------
# Terms are FIXED strings, OR-ed, case-insensitive. Fixed and not regex on
# purpose: the most useful term you can type is a symbol or a path like
# tests/unit/test_session.py, and every one of those is full of regex
# metacharacters.
#
# No match exits 0. Absence is an answer — "nothing has been tried here" is
# exactly what the caller asked, and a nonzero exit would make the pre-flight
# query look like a failure and train people out of running it.
cmd_query() {
  [ "$#" -ge 1 ] || usage
  if [ ! -d "$LOGDIR" ]; then
    echo "no $LOGDIR/ in this repository — nothing recorded yet"
    return 0
  fi
  local terms f out title card hits=0
  terms="$(printf '%s\n' "$@")"
  shopt -s nullglob
  for f in "$LOGDIR"/[0-9][0-9][0-9][0-9]-*.md; do
    [ -f "$f" ] || continue
    out="$(awk -v terms="$terms" '
      BEGIN { n = split(terms, t, "\n"); sec = "(frontmatter)" }
      /^## / { sec = $0 }
      {
        low = tolower($0)
        for (i = 1; i <= n; i++) {
          if (t[i] == "") continue
          if (index(low, tolower(t[i])) > 0) {
            if (sec != shown) { print "  " sec; shown = sec }
            print "    " $0
            break
          }
        }
      }
    ' "$f")"
    [ -n "$out" ] || continue
    hits=$((hits + 1))
    card="$(fm "$f" card)"
    title="$(fm "$f" title)"
    [ "$hits" -eq 1 ] || echo
    echo "$card · $title · $f"
    printf '%s\n' "$out"
  done
  if [ "$hits" -eq 0 ]; then
    echo "no task log mentions $*  —  nothing has been tried here yet"
  fi
  return 0
}

# --- new --------------------------------------------------------------------
# Everything below this line that git or .card-reqs can answer is answered by
# git or .card-reqs.
task_slug() {     # task_slug <nnnn> <raw-arg>
  local nnnn="$1" raw="$2" s b
  s="${raw#"$nnnn"}"
  s="${s#-}"
  if [ -n "$s" ]; then
    printf '%s\n' "$s"
    return 0
  fi
  # The task BRIEF is product-owned and already carries the agreed slug.
  # Reusing it is what keeps the brief and the log talking about one task.
  shopt -s nullglob globstar
  for b in tasks/**/"$nnnn"-*.md; do
    [ -f "$b" ] || continue
    s="$(basename "$b" .md)"
    printf '%s\n' "${s#"$nnnn"-}"
    return 0
  done
  printf 'task\n'
}

task_title() {    # task_title <nnnn> <slug>
  local nnnn="$1" slug="$2" b t
  shopt -s nullglob globstar
  for b in tasks/**/"$nnnn"-*.md; do
    [ -f "$b" ] || continue
    t="$(fm "$b" title)"
    if [ -z "$t" ]; then
      t="$(grep -m 1 -E '^# ' "$b" | sed 's/^# *//')"
    fi
    if [ -n "$t" ]; then
      printf '%s\n' "$t"
      return 0
    fi
  done
  printf '%s\n' "$slug" | tr '-' ' '
}

# The acceptance test that names a REQ, found the same way gate 6 finds it:
# restricted to real test sources, so a stale compiled artifact can never be
# mistaken for coverage.
req_test() {      # req_test <req-id>
  local r="$1" dir="tests/acceptance" pat="test_req_*.py"
  if [ -f factory.conf ]; then
    # shellcheck source=factory.conf
    . ./factory.conf
    dir="${ACCEPT_DIR:-$dir}"
    pat="${ACCEPT_PATTERN:-$pat}"
  fi
  grep -rlsI --include="$pat" -- "$r" "$dir" 2>/dev/null | head -n 1
}

# Copy a STATUS.md section across verbatim. VERBATIM MATTERS: gate 10's H11
# matches on the anchors these lines carry, and the cheapest way to satisfy it
# is to not paraphrase in the first place.
carry() {         # carry <section>
  local body=""
  if [ -f STATUS.md ]; then
    body="$(awk -v h="### $1" '
      /^### / { p = (h == $0); next }
      p       { print }
    ' STATUS.md | awk '
      /<!--/           { inc = 1 }
      inc              { if (/-->/) inc = 0; next }
      { sub(/[[:space:]]+$/, "") }
      /^[[:space:]]*$/ { next }
      { print }
    ')"
  fi
  if [ -z "$body" ]; then
    printf -- '- none\n'
  else
    printf '%s\n' "$body"
  fi
}

cmd_new() {
  [ "$#" -eq 1 ] || usage
  local raw="$1" digits nnnn slug title branch base out
  digits="$(printf '%s' "$raw" | grep -oE '^[0-9]{1,6}')"
  [ -n "$digits" ] || fail "task id must start with digits, e.g. 0007 or 0007-reset-token-expiry"
  nnnn="$(printf '%04d' "$((10#$digits))")"

  [ -d "$LOGDIR" ] || fail "$LOGDIR/ is missing — run setup/scaffold.sh"
  [ -f .card-reqs ] || fail ".card-reqs is missing — this worktree was never stamped"

  slug="$(task_slug "$nnnn" "$raw")"
  title="$(task_title "$nnnn" "$slug")"
  out="$LOGDIR/$nnnn-$slug.md"

  shopt -s nullglob
  local existing
  for existing in "$LOGDIR/$nnnn"-*.md; do
    [ -f "$existing" ] || continue
    fail "$existing already exists — a task log is written continuously, not regenerated (that is what throws the record away)"
  done

  branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
  [ -n "$branch" ] || branch="(no branch)"

  local reqs commits nfiles kdocs
  reqs="$(tr -d '\r' < .card-reqs | tr '\n' ' ' | tr -s ' ' | awk '{ $1 = $1; print }')"
  [ -n "$reqs" ] || fail ".card-reqs is empty — no task claims any requirement"

  commits=""
  nfiles=0
  kdocs=""
  if base="$(base_ref)"; then
    commits="$(git rev-list --abbrev-commit --abbrev=7 "$base"..HEAD 2>/dev/null \
               | tr '\n' ' ' | tr -s ' ' | awk '{ $1 = $1; print }' | tr ' ' ',' \
               | sed 's/,/, /g')"
    nfiles="$(git diff --name-only "$base"...HEAD 2>/dev/null | grep -c . )" || nfiles=0
    kdocs="$(git diff --name-only "$base"...HEAD -- knowledge 2>/dev/null | grep -E '\.md$')"
  fi

  {
    printf -- '---\n'
    printf -- 'type: Handover\n'
    printf -- 'card: "%s"\n' "$nnnn"
    printf -- 'title: %s\n' "$title"
    printf -- 'req_ids: [%s]\n' "$(printf '%s' "$reqs" | tr ' ' ',' | sed 's/,/, /g')"
    printf -- 'branch: %s\n' "$branch"
    printf -- 'commits: [%s]\n' "$commits"
    printf -- 'files_changed: %s\n' "$nfiles"
    printf -- 'status: in-progress\n'
    printf -- '---\n\n'

    printf -- '## What changed\n'
    printf -- '<!-- Two or three paragraphs in plain language: what a reader needs to\n'
    printf -- '     understand the diff without reading it line by line.\n'
    printf -- '     This comment reads as EMPTY to gate 10 (H6). Replace it. -->\n\n'

    printf -- '## Why this approach\n'
    printf -- '<!-- The reasoning git cannot show. Constraints, trade-offs, what made the\n'
    printf -- '     obvious option wrong. Replace this comment. -->\n\n'

    printf -- '## Rejected approaches\n'
    printf -- '%s\n\n' "$(carry "Rejected approaches")"

    printf -- '## Requirements satisfied\n'
    local r t
    for r in $reqs; do
      t="$(req_test "$r")"
      if [ -n "$t" ]; then
        printf -- '- %s → %s\n' "$r" "$t"
      else
        printf -- '- %s → NO ACCEPTANCE TEST FOUND (gate 10 H8 fails until one exists)\n' "$r"
      fi
    done
    printf -- '\n'

    printf -- '## Assumptions made\n'
    printf -- '%s\n\n' "$(carry "Assumptions")"

    printf -- '## Knowledge docs touched\n'
    if [ -z "$kdocs" ]; then
      printf -- '- none\n\n'
    else
      printf -- '%s\n' "$kdocs" | sed 's/^/- /'
      printf -- '\n'
    fi

    printf -- '## Watch out for\n'
    printf -- '<!-- Anything that will bite the next person. Replace this comment with\n'
    printf -- "     the literal '- none' if there is genuinely nothing. -->\n"
  } > "$out" || fail "cannot write $out"

  echo "  wrote $out"
  echo "  next: fill '## What changed', '## Why this approach', '## Watch out for',"
  echo "        then run ./scripts/handover.sh index"
}

# --- dispatch ---------------------------------------------------------------
[ "$#" -ge 1 ] || usage
verb="$1"; shift
case "$verb" in
  new)   cmd_new   "$@";;
  index) [ "$#" -eq 0 ] || usage; cmd_index;;
  query) cmd_query "$@";;
  *)     usage;;
esac
