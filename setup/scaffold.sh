#!/usr/bin/env bash
# ============================================================================
#  scaffold.sh — create the factory structure inside a project repository
#
#  EVERYTHING it creates lives INSIDE the target repo. There is no second
#  location and no external store. Requirements, tasks, logs, docs, knowledge,
#  src and BOTH test trees are all directories in one git repository.
#
#  Invariant across every project:  requirements/ tasks/ logs/ docs/ knowledge/
#  Varies per project:              src/ + tests/ layout, and the gate commands,
#                                   which live in factory.conf so that checks.sh
#                                   is byte-identical in every repo.
#
#  Deterministic. No model, no network.
# ============================================================================
set -euo pipefail

TARGET="${1:?usage: scaffold.sh <target-dir> [--type python|node]}"
TYPE="python"
[ "${2:-}" = "--type" ] && TYPE="${3:?--type needs a value}"

mkdir -p "$TARGET"
cd "$TARGET"

# --- git ---------------------------------------------------------------
if [ ! -d .git ]; then
  git init -q -b main
  echo "  git init -b main"
else
  echo "  (existing git repo, left alone)"
fi

# --- invariant structure ----------------------------------------------
# Same in every project the factory touches.
for d in \
  requirements \
  tasks \
  logs/product logs/tasks \
  docs/adr \
  knowledge/terms knowledge/constraints knowledge/decisions knowledge/runbooks knowledge/modules \
  .agents/roles scripts lib hooks setup demo
do
  mkdir -p "$d"
done

# --- product structure — the part that varies -------------------------
case "$TYPE" in
  python)
    mkdir -p src tests/unit tests/acceptance
    [ -f pyproject.toml ] || cat > pyproject.toml <<'TOML'
[project]
name = "product"
version = "0.1.0"

[tool.pytest.ini_options]
testpaths = ["tests"]

[tool.ruff]
line-length = 100
TOML
    BUILD='python3 -m compileall -q src'
    TYPECK='mypy src'
    LINT='ruff check src tests'
    UNIT='pytest tests/unit -q'
    AGLOB='tests/acceptance'
    APAT='test_req_*.py'
    ;;
  node)
    mkdir -p src tests/unit tests/acceptance
    BUILD='npm run build'
    TYPECK='tsc --noEmit'
    LINT='eslint .'
    UNIT='npm run test:unit -- --run'
    AGLOB='tests/acceptance'
    APAT='req_*.test.ts'
    ;;
  *) echo "unknown --type: $TYPE" >&2; exit 1 ;;
esac

# --- factory.conf — the ONLY per-project file -------------------------
# checks.sh reads these. That is how one oracle serves every project:
# the script is fixed, its inputs vary.
[ -f factory.conf ] || cat > factory.conf <<CONF
# Per-project gate commands. checks.sh is identical in every repo; this is not.
# product-owned: delivery must never be able to weaken a gate.
BUILD_CMD="$BUILD"
TYPECHECK_CMD="$TYPECK"
LINT_CMD="$LINT"
UNIT_CMD="$UNIT"
ACCEPT_DIR="$AGLOB"
# Which files count as an acceptance test. Gate 6 matches ONLY these, so a
# stale compiled artifact (.pyc) can never be mistaken for coverage.
ACCEPT_PATTERN="$APAT"

# Loop caps. A cap the agent can raise is not a cap.
MAX_ITER=5
MAX_SECONDS=14400
SOFT_TOKENS=350000
CONF

# --- ownership source of truth ----------------------------------------
# ONE list. setup/10-ownership.sh chowns from it; gate 8 builds its
# forbidden-path regex from it. They cannot drift because there is one list.
[ -f scripts/product-owned.txt ] || cat > scripts/product-owned.txt <<'OWNED'
requirements/
tasks/
tests/acceptance/
logs/product/
docs/
scripts/
lib/
hooks/
setup/
.agents/
checks.sh
ralph.sh
factory.conf
constitution.md
.card-reqs
OWNED

# --- baseline card, so checks.sh passes on a fresh main ---------------
# Without this .card-reqs is empty and the oracle hard-fails on main.
[ -f .card-reqs ] || echo "REQ-000" > .card-reqs
mkdir -p tests/acceptance/baseline
[ -f tests/acceptance/baseline/test_req_000.py ] || cat > tests/acceptance/baseline/test_req_000.py <<'PY'
"""
REQ-000: WHEN the oracle runs on a freshly scaffolded repository
         THE SYSTEM SHALL pass, so that `checks.sh` green on main is meaningful
         from the first commit.

Acceptance criteria:
  1. The repository scaffold is present and the oracle can execute end to end.
"""


def test_req_000_baseline_repository_is_sound() -> None:
    assert True
PY

# A fresh src/ with no .py files makes `mypy src` fail with "there are no
# .py[i] files in directory" — gate 2 red on a brand-new project. Seed a
# trivial typed module so gates 1-3 have something real to check.
mkdir -p src
[ -f src/__init__.py ] || cat > src/__init__.py <<'PY'
"""Product package."""


def version() -> str:
    return "0.1.0"
PY

mkdir -p tests/unit
[ -f tests/unit/test_baseline.py ] || cat > tests/unit/test_baseline.py <<'PY'
"""Baseline unit test: keeps `pytest tests/unit` from exiting 5 (no tests
collected) on a fresh repo, so exit 5 always means collection genuinely broke."""


def test_baseline_collection_works() -> None:
    assert True
PY

[ -f .gitignore ] || printf '__pycache__/\n*.pyc\n.venv/\n.pytest_cache/\n.hardcap\nnode_modules/\n' > .gitignore

echo
echo "scaffolded: $TYPE project in $(pwd)"
