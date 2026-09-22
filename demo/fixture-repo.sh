#!/usr/bin/env bash
# ============================================================================
#  fixture-repo.sh — build a throwaway git repo for testing the gates.
#
#  Gates 7, 8, 9 and 10 all reason about git history: "is this doc older than
#  the code it describes", "what did this branch change", "was this number
#  worse on main". None of that can be tested against mocks.
#
#  LOAD-BEARING. A buggy fixture makes every ratchet and freshness test pass
#  or fail for the wrong reason, and nothing would tell you. Hence its own
#  tests in demo/t/s19-fixture.sh.
#
#  DETERMINISTIC: fixed author, fixed commit dates, so the same invocation
#  produces the same SHAs every time. Tests can assert on them.
# ============================================================================
set -euo pipefail

DIR="${1:?usage: fixture-repo.sh <dir>}"
rm -rf "$DIR"; mkdir -p "$DIR"; cd "$DIR"

export GIT_AUTHOR_NAME=fixture      GIT_AUTHOR_EMAIL=fixture@test
export GIT_COMMITTER_NAME=fixture   GIT_COMMITTER_EMAIL=fixture@test

# Fixed clock. Each commit advances by an hour so "older than" is unambiguous.
T0="2026-01-01T00:00:00Z"; T1="2026-01-01T01:00:00Z"; T2="2026-01-01T02:00:00Z"

commit_at() {  # commit_at <iso8601> <message>
  GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git commit -q -m "$2"
}

git init -q -b main

mkdir -p src knowledge/modules tests/acceptance/story_a tests/unit \
         requirements tasks/story_a logs/tasks scripts

# --- main: a module, its concept doc, an acceptance test ---------------
cat > src/widget.py <<'PY'
def build() -> str:
    return "widget"
PY

# FRESH doc: timestamp AFTER the commit that last touched its resource.
cat > knowledge/modules/widget.md <<'MD'
---
type: Module
title: Widget builder
description: Builds a widget.
resource: src/widget.py
timestamp: 2026-01-01T09:00:00Z
---
Builds a widget.
MD

# STALE doc: timestamp BEFORE the commit that last touched its resource.
cat > src/gadget.py <<'PY'
def build() -> str:
    return "gadget"
PY
cat > knowledge/modules/gadget.md <<'MD'
---
type: Module
title: Gadget builder
description: Builds a gadget.
resource: src/gadget.py
timestamp: 2025-06-01T00:00:00Z
---
Builds a gadget.
MD

# No resource: — a Constraint/Term/Decision doc. Gate 7 must SKIP these,
# not fail them, or every non-Module concept breaks the build.
cat > knowledge/modules/rule.md <<'MD'
---
type: Constraint
title: A rule
description: Externally imposed, not tied to one file.
timestamp: 2026-01-01T00:00:00Z
---
A rule.
MD

cat > tests/acceptance/story_a/test_req_001.py <<'PY'
"""REQ-001: WHEN asked THE SYSTEM SHALL build a widget."""
def test_req_001_builds() -> None:
    assert True
PY

echo "REQ-001" > .card-reqs
printf 'requirements/\ntests/acceptance/\nchecks.sh\nscripts/\nfactory.conf\ntasks/\n' > scripts/product-owned.txt
: > knowledge/index.md
: > CLAUDE.md

git add -A; commit_at "$T0" "main: widget, gadget, docs, acceptance test"

# --- a feature branch that touches only paths it owns -------------------
git checkout -q -b feature/clean
cat >> src/widget.py <<'PY'


def rebuild() -> str:
    return "rebuilt"
PY
git add -A; commit_at "$T1" "clean: src only"

# --- a feature branch that touches a forbidden path ---------------------
git checkout -q main
git checkout -q -b feature/dirty
echo "# tampered" >> scripts/product-owned.txt
git add -A; commit_at "$T2" "dirty: modified a product-owned path"

git checkout -q main
echo "$DIR"
