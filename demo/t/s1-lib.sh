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

summary
