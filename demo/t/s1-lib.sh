#!/usr/bin/env bash
# S1 — scripts/lib.sh: token estimator, frontmatter reader, base-ref guard.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "S1 · scripts/lib.sh"

# --- tok ---------------------------------------------------------------
head -c 4000 /dev/zero | tr '\0' 'a' > "$TMP/a"; eq "S1.1  4000 bytes → 1000 tok" 1000 "$(tok "$TMP/a")"
head -c 4001 /dev/zero | tr '\0' 'a' > "$TMP/b"; eq "S1.2  4001 bytes → 1001 (ceil, not floor)" 1001 "$(tok "$TMP/b")"
: > "$TMP/empty";                                 eq "S1.3  empty file → 0" 0 "$(tok "$TMP/empty")"
eq "S1.4  stdin form works" 1 "$(printf 'abcd' | tok_stdin)"
eq "S1.5  missing file → 0, no crash under set -u" 0 "$(tok "$TMP/nope")"

# S1.6 — invariant 1 guard. Uses -E: the BRE version of this pattern silently
# matches the literal string 'curl|claude|http' and always reports 0.
hits=$(grep -cE 'claude|anthropic|curl|wget|http' "$ROOT/scripts/lib.sh" || true)
eq "S1.6  no network or model reachable from lib.sh" 0 "$hits"

# --- fm ----------------------------------------------------------------
cat > "$TMP/doc.md" <<'MD'
---
type: Module
title: Reset token store
description: Issues, validates and expires reset tokens.
resource: src/auth/reset_tokens.py
timestamp: 2026-09-21T10:00:00Z
---
body
MD
eq "S1.7  fm reads a scalar"            "Module"                     "$(fm "$TMP/doc.md" type)"
eq "S1.8  fm reads a value with colons" "2026-09-21T10:00:00Z"       "$(fm "$TMP/doc.md" timestamp)"
eq "S1.9  fm on an absent key → empty"  ""                           "$(fm "$TMP/doc.md" nosuchkey)"
printf 'no frontmatter here\n' > "$TMP/plain.md"
eq "S1.10 fm on a file with no frontmatter → empty" "" "$(fm "$TMP/plain.md" type)"
eq "S1.11 fm on a missing file → empty, no crash"   "" "$(fm "$TMP/gone.md" type)"

# S1.12 — a key that is a prefix of another must not match it
cat > "$TMP/pfx.md" <<'MD'
---
title_extra: wrong
title: right
---
MD
eq "S1.13 fm does not match a longer key with the same prefix" "right" "$(fm "$TMP/pfx.md" title)"

# --- S1.14  stamp_log_merged: the record that a task landed -------------
# merge-task.sh has no suite of its own, and the stamp it writes is what
# merge-story.sh reads to decide whether a story's tasks finished. The old
# implementation was `sed 's/^status: .*/status: merged/'`, which only
# rewrites a line that already exists -- so on every worker-written log,
# which has no `status:` key at all, it matched nothing, changed nothing,
# and the caller printed success. Thirteen tasks landed in slugify's story
# branch reading unmerged and the story could never be merged.
S9T="$TMP/s19"; mkdir -p "$S9T"

# (a) the key is present: it is replaced, whatever it said before.
printf -- '---\ntype: Handover\ncard: "0001"\nstatus: in-progress\n---\n\nbody\n' \
  > "$S9T/a.md"
stamp_log_merged "$S9T/a.md"
eq "S1.14a an existing status: is replaced" 1 \
   "$(grep -c '^status: merged$' "$S9T/a.md")"
eq "S1.14a2 and the old value is gone"      0 \
   "$(grep -c '^status: in-progress$' "$S9T/a.md" || true)"

# (b) THE CASE THAT WAS BROKEN: no key at all, as every worker log has.
printf -- '---\ntype: Handover\ncard: "0002"\ncommits: []\n---\n\n## What changed\nbody\n' \
  > "$S9T/b.md"
stamp_log_merged "$S9T/b.md"
eq "S1.14b a missing status: is inserted" 1 \
   "$(grep -c '^status: merged$' "$S9T/b.md")"
# In the FRONT MATTER, not appended to the body where no parser would look.
eq "S1.14b2 and it lands inside the front matter" 1 \
   "$(awk 'BEGIN{d=0} /^---$/{d++; next} d==1 && /^status: merged$/{n++} END{print n+0}' "$S9T/b.md")"
eq "S1.14b3 the body survives" 1 "$(grep -c '^## What changed$' "$S9T/b.md")"

# (c) it refuses rather than reporting a stamp it did not write.
stamp_log_merged "$S9T/does-not-exist.md" 2>/dev/null \
  && no "S1.14c a missing log is refused" \
  || ok "S1.14c a missing log is refused"

# (d) idempotent: stamping twice leaves exactly one key.
stamp_log_merged "$S9T/b.md"
eq "S1.14d stamping twice leaves one status: line" 1 \
   "$(grep -c '^status: ' "$S9T/b.md")"

summary
