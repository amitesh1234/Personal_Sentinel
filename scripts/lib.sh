#!/usr/bin/env bash
# ============================================================================
#  lib.sh — helpers shared by every gate script.
#
#  Sourced, never executed. Exists so the frontmatter parser and the token
#  counter are written once instead of three times.
#
#  NOTHING here may touch the network or call a model. Gate scripts inherit
#  that guarantee by sourcing this file and nothing else.
# ============================================================================

fail() { echo "FAIL: $*" >&2; exit 1; }
warn() { echo "  [SCOPE:P2] $*" >&2; }
step() { echo; echo "── $* ────────────────────────────"; }

# --- tokens -----------------------------------------------------------
# ceil(bytes / 4). Deterministic, offline, zero dependencies. Not the true
# token count — consistently wrong in the same direction, which is what a
# budget needs: comparability across files and over time. See ADR-0002.
# Caps are tuned against THIS metric; changing it means re-baselining them all.
tok() {           # tok <file>  — absent counts as 0 (gate 9c sums optional files)
  [ -f "$1" ] || { echo 0; return; }
  local b; b=$(wc -c < "$1")
  echo $(( (b + 3) / 4 ))
}

# Use this wherever the file MUST exist. tok() returning 0 for a missing path
# is right for optional inputs and dangerous everywhere else: a typo'd path
# would count as 0 and sail through its budget.
tok_required() {  # tok_required <file>
  [ -f "$1" ] || fail "expected a file at '$1' and found none"
  tok "$1"
}

tok_stdin() {     # tok_stdin  < data      — lets the ratchet measure git show
  local b; b=$(wc -c)
  echo $(( (b + 3) / 4 ))
}

# --- frontmatter ------------------------------------------------------
# Read one YAML frontmatter value. Empty if the key or the block is absent.
# Deliberately not a YAML parser: the only shapes we accept are `key: value`
# and `key: [a, b]`, and anything else should be visible as missing rather
# than silently half-parsed.
fm() {            # fm <file> <key>
  [ -f "$1" ] || return 0
  awk -v k="$2" '
    NR==1 && $0!="---" { exit }
    NR>1 && $0=="---"  { exit }
    NR>1 {
      if (index($0, k ": ")==1 || $0 == k ":") {
        sub("^" k ": *", "")
        gsub(/^["'\'']|["'\'']$/, "")
        print; exit
      }
    }
  ' "$1"
}

# --- ratchet ----------------------------------------------------------
# A repo-level budget that fails a card ONLY if that card made it worse.
# Pre-existing debt raises [SCOPE:P2] and lets the card through — otherwise
# one agent's mess halts every unrelated card until someone does a cleanup.
#
# Returns 0 (pass) or 1 (fail); prints its reasoning either way.
ratchet() {       # ratchet <label> <path> <cap> <base-ref>
  local label="$1" path="$2" cap="$3" base="$4" cur prev
  cur=$(tok "$path")
  if [ "$cur" -le "$cap" ]; then
    echo "  ok   $label: $cur/$cap tok"
    return 0
  fi
  if ! git rev-parse --verify -q "$base" >/dev/null 2>&1; then
    echo "FAIL: $label is $cur/$cap tok and base ref '$base' cannot be resolved" >&2
    return 1
  fi
  prev=$(git show "$base:$path" 2>/dev/null | tok_stdin)
  if [ "$cur" -gt "$prev" ]; then
    echo "FAIL: $label $prev → $cur tok, cap $cap. This card made it worse." >&2
    return 1
  fi
  warn "$label is $cur/$cap tok (pre-existing, not worsened by this card)"
  return 0
}

# --- base ref ---------------------------------------------------------
# BASE IS HARDCODED AND NEVER READ FROM THE ENVIRONMENT.
# ralph.sh runs as `delivery` and invokes checks.sh as a child, so any env var
# the oracle trusts is an agent-controlled kill switch: BASE_REF=nope would
# disable the path guard and both ratchets. Audit finding B1.
#
# The only legitimate skip is a repo with no commits at all.
base_ref() {
  local base err story brief branch num
  # NOTE the exit codes. `fail` cannot be used here: base_ref runs inside
  # $( ), so `exit 1` kills only the subshell and the caller's `|| BASE=""`
  # swallows it — a guard that cannot reach the process it guards.
  #   0 = usable base on stdout
  #   1 = repository has no commits yet  (legitimate skip)
  #   2 = git is broken                  (MUST abort)
  if ! err=$(git rev-parse --git-dir 2>&1); then
    echo "git is not usable here: ${err%%$'\n'*}" >&2
    return 2
  fi

  # A task branch is cut from its STORY branch, so that is what its diff must
  # be measured against — otherwise gate 8 reports every sibling task's work
  # as "paths this card does not own".
  #
  # The story is read from the task brief's frontmatter, which is a
  # product-owned FILE. Never from the environment: ralph.sh runs as delivery
  # and spawns the oracle, so an env-var base would be an agent-controlled
  # kill switch for gate 8 and both ratchets (finding B1).
  base=main
  # Which card is this? The branch says so: feature/CARD-0007 -> 0007. Its
  # brief names the story. Reading ANY brief would pick an unrelated story and
  # measure the diff against the wrong branch.
  branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
  case "$branch" in
    feature/CARD-*)
      num="${branch#feature/CARD-}"
      brief="$(find tasks -name "$num-*.md" -print -quit 2>/dev/null)"
      if [ -n "$brief" ]; then
        story="$(sed -n 's/^story: *//p' "$brief" | head -1)"
        if [ -n "$story" ] && git rev-parse --verify -q "story/$story" >/dev/null 2>&1; then
          base="story/$story"
        fi
      fi
      ;;
  esac

  if git rev-parse --verify -q "$base" >/dev/null 2>&1; then
    echo "$base"; return 0
  fi
  # A repository with zero commits is the ONLY legitimate skip.
  if ! git rev-parse --verify -q HEAD >/dev/null 2>&1; then
    return 1
  fi
  echo "cannot resolve base ref '$base' in a repository that has commits" >&2
  return 2
}

# --- STATUS.md trimming -----------------------------------------------
# Called when the soft token cap is breached. Collapses `### Done` to a single
# count line and leaves every other section exactly as it was.
#
# `### Rejected approaches` IS NEVER TRIMMED, UNDER ANY CIRCUMSTANCE.
# Done items are cheap to lose: the commits are still in git. A dead end is
# not — nothing else records it, and the next round would pay the full token
# cost of walking into it again. Trimming the wrong section here is the most
# expensive mistake this file can make.
#
# Idempotent: the count line it writes is recognised on the next run and its
# count carried forward, so trimming twice gives the same file as trimming
# once (and a later trim adds new items to the existing count).
trim_status() {   # trim_status <file>
  local file="$1" tmp
  [ -f "$file" ] || fail "trim_status: no file at '$file'"
  tmp=$(mktemp) || fail "trim_status: cannot create a temp file"

  # Two passes over one buffer: the count is only known at the end, but the
  # count line replaces the FIRST collapsed item so it keeps its position.
  awk '
    {
      line[NR] = $0
      if ($0 ~ /^### /) { sec = $0; sub(/[[:space:]]+$/, "", sec); sec = substr(sec, 5) }
      if (sec == "Done") {
        if ($0 ~ /^- \[[xX]\] /) {
          drop[NR] = 1; n++
        } else if ($0 ~ /^- [0-9]+ items? completed \(trimmed\)$/) {
          drop[NR] = 1
          m = $0; sub(/^- /, "", m); sub(/ .*$/, "", m); n += m + 0
        }
        if (drop[NR] && !first) first = NR
      }
    }
    END {
      for (i = 1; i <= NR; i++) {
        if (i == first) { printf "- %d items completed (trimmed)\n", n; continue }
        if (drop[i]) continue
        print line[i]
      }
    }
  ' "$file" > "$tmp" || { rm -f "$tmp"; fail "trim_status: could not rewrite '$file'"; }

  # Copy back rather than mv: keeps the original inode, mode and owner, which
  # matters when the loop runs as one user and the repo is owned by another.
  cat "$tmp" > "$file" || { rm -f "$tmp"; fail "trim_status: could not write '$file'"; }
  rm -f "$tmp"
}

# --- signal regexes ---------------------------------------------------
# Defined ONCE, here, because ralph.sh greps for these and status-lint.sh
# validates them. When the two files carried their own patterns they
# disagreed on whether a signal is a bullet — the loop matched a bare line
# start, the lint expected "- [ASSUME...]" — so a correctly-formatted
# assumption blocked the round it was supposed to merely annotate.
# Both spellings are accepted; the bullet form is what the template shows.
# stamp_log_merged <task-log> — record that a task's log has landed.
#
# Replaces the `status:` key when the log has one, inserts it into the YAML
# front matter when it does not, and FAILS when neither worked.
#
# merge-task.sh used to do this with `sed 's/^status: .*/status: merged/'`,
# which only rewrites a line that already exists. The worker's handover front
# matter does not emit `status:` -- only the scaffolded baseline log does -- so
# on every real task the substitution matched nothing, changed nothing, and the
# caller printed "stamped ... status: merged" regardless. merge-story.sh reads
# that key, found none, and refused a story whose every task had landed.
#
# Hence the final grep: a stamp that can silently do nothing is the defect, so
# this one reports failure instead of success.
stamp_log_merged() {
  local log="${1:-}"
  [ -n "$log" ] || { echo "stamp_log_merged: no log given" >&2; return 2; }
  [ -f "$log" ] || { echo "stamp_log_merged: no such log: $log" >&2; return 2; }

  if grep -q '^status: ' "$log"; then
    sed -i 's/^status: .*/status: merged/' "$log"
  else
    # Before the CLOSING `---` of the first block, so the key lands in the
    # front matter and not in the body where no parser would look for it.
    awk 'BEGIN{d=0} /^---$/{d++; if(d==2){print "status: merged"}} {print}' \
      "$log" > "$log.stamp" && mv "$log.stamp" "$log"
  fi

  grep -q '^status: merged$' "$log" || {
    echo "stamp_log_merged: could not stamp status: merged into $log" >&2
    return 1
  }
}

export SIGNAL_CLARIFY_RE='^-?[[:space:]]*\[CLARIFY:'
export SIGNAL_ASSUME_RE='^-?[[:space:]]*\[ASSUME:'
