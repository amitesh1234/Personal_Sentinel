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

# Work<->QA review cycles before the card escalates to a human. Counted from
# [DEFECT] entries in review/<ID>.md — derived, never stored.
MAX_REVIEW_CYCLES=3

# Which model each role runs on. Empty means "omit --model" and let the account
# default stand, so an older project that lacks these keeps working. Workers do
# bounded work against a spec someone else already judged; the leads write that
# spec and everything downstream is measured against it, so they stay on the
# best model. The office reads these off disk, so the desk plates cannot claim
# a model the loop will not pass.
WORKER_MODEL="claude-opus-4-8"   # ralph.sh (tech worker), qa.sh (QA worker)
LEAD_MODEL="claude-opus-5"       # product.sh, qa-lead.sh
CONF

# --- the machine ------------------------------------------------------
# checks.sh is byte-identical in every repo and factory.conf is not; that is
# the whole design, and until now nothing actually copied it. A scaffolded
# project had the directories and none of the scripts, so the first thing
# run.sh did in a new project was fail to exist.
#
# Copied from THIS factory — the one the script was invoked from — because a
# project must carry its own machine. A project that reached back into
# another repo to find checks.sh would break the moment that repo moved, and
# would make "the oracle ran" mean "some oracle, somewhere, ran".
FACTORY="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$FACTORY" != "$(pwd)" ]; then
  # Every phase's entry point, not just the worker's. A project that got
  # checks.sh and ralph.sh but no product.sh/qa-lead.sh/techlead.sh could
  # accept a requirement and then had nothing to run it with: five of the
  # seven phases were missing their executable, and the failure surfaced as
  # "command not found" halfway through a story rather than at creation.
  for f in checks.sh ralph.sh qa.sh run.sh \
           product.sh qa-lead.sh techlead.sh merge-story.sh merge-task.sh; do
    [ -f "$FACTORY/$f" ] && install -m 0755 "$FACTORY/$f" "./$f"
  done
  # The binding rules, which .agents/roles/work.md tells every worker to read
  # as step 3. Generic by construction — the six invariants are about any
  # project, not this one — and 0644 because it is read, never run.
  [ -f "$FACTORY/constitution.md" ] && install -m 0644 "$FACTORY/constitution.md" ./constitution.md
  # *.py as well as *.sh: four gates are Python. Without them techlead.sh
  # cannot split a story (check-decomp.py, list-criteria.py), and — worse —
  # its review FAILS OPEN: grade-review.py is piped with 2>/dev/null, so a
  # missing file yields an empty verdict, the case matches nothing, and the
  # script exits 0, which the dispatcher reports as "the tech lead approves it"
  # with no verdict on record.
  for f in "$FACTORY"/scripts/*.sh "$FACTORY"/scripts/*.py "$FACTORY"/scripts/*.txt; do
    [ -f "$f" ] || continue
    case "$f" in *.sh) install -m 0755 "$f" "scripts/$(basename "$f")" ;;
                 *)    install -m 0644 "$f" "scripts/$(basename "$f")" ;;
    esac
  done
  for f in "$FACTORY"/lib/*.sh "$FACTORY"/hooks/* "$FACTORY"/.agents/roles/*.md; do
    [ -f "$f" ] || continue
    d="${f#"$FACTORY"/}"
    mkdir -p "$(dirname "$d")"
    install -m 0755 "$f" "$d"
  done
  install -m 0755 "$FACTORY/setup/stamp-worktree.sh" setup/stamp-worktree.sh
  echo "  installed the machine from $FACTORY"
fi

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
demo/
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

This was `assert True`, which passed whether or not the scaffold existed — so
the one test whose job is to say the scaffold is there certified a repository
missing checks.sh entirely. Gate 11 refuses that now. The criterion names
something observable, so the test looks.
"""

from pathlib import Path

SCAFFOLD = (
    "checks.sh",
    "factory.conf",
    "scripts/lib.sh",
    "src",
    "tests/unit",
    "tests/acceptance",
)


def test_req_000_baseline_repository_is_sound() -> None:
    root = Path(__file__).resolve().parents[3]
    missing = [p for p in SCAFFOLD if not (root / p).exists()]
    assert not missing, f"the scaffold is incomplete: {missing}"
PY

# --- baseline task log, so gate 10 passes on a fresh main -------------
# Gate 10 demands a logs/tasks/<NNNN>-<slug>.md for the task named in
# .card-reqs. The baseline task REQ-000 is a real task by that gate's reckoning,
# so it gets a real record — written out in full rather than generated, because
# scripts/handover.sh new derives commits and files_changed from git and there
# is no history yet at scaffold time.
#
# index.md is the ONLY hand-written index that will ever exist here: every later
# regeneration comes from scripts/handover.sh index, and gate 10's H15 fails the
# moment this line and that regeneration disagree.
[ -f logs/tasks/0000-baseline.md ] || cat > logs/tasks/0000-baseline.md <<'LOG'
---
type: Handover
card: "0000"
title: Baseline scaffold
req_ids: [REQ-000]
branch: main
commits: []
files_changed: 0
status: scaffolded
---

## What changed
setup/scaffold.sh created the invariant factory structure inside this
repository: requirements/, tasks/, logs/, docs/, knowledge/, src/ and both test
trees, plus factory.conf and the baseline REQ-000 acceptance test that makes
`checks.sh` green on a fresh main meaningful from the first commit.

## Why this approach
Everything lives in one git repository because a second location is a second
source of truth that can disagree with git, needs backing up, can be down, and
produces rows that never appear in a PR diff. The per-project variation is
confined to factory.conf so that checks.sh stays byte-identical everywhere.

## Rejected approaches
- none

## Requirements satisfied
- REQ-000 → tests/acceptance/baseline/test_req_000.py

## Assumptions made
- none

## Knowledge docs touched
- none

## Watch out for
This log describes the scaffold itself, not a piece of product work. It exists
so that task 0000 satisfies gate 10 exactly as every later task must, rather
than gate 10 carrying a special case for the first commit — a gate with an
exemption is a gate with a route around it.
LOG
[ -f logs/tasks/index.md ] || \
  printf -- '- 0000 · Baseline scaffold · REQ-000 · scaffolded\n' > logs/tasks/index.md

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

# STATUS.md must exist from the first commit. Gate 10's H11 compares the task
# log against STATUS.md's rejected approaches — and cannot fire at all when the
# file is absent, which would be a route around the gate's most important check
# for anyone willing to delete it.
[ -f STATUS.md ] || cat > STATUS.md <<'MD'
# STATUS.md

### Card
CARD-0000 · REQ-000

### Done

### Remaining
- [ ] nothing yet

### Rejected approaches
<!-- NEVER trimmed. Every entry must name an OBSERVABLE failure: a test name,
     a file:line, or an error string. "didn't work" fails the lint. -->
- none

### Assumptions
- none

### Blocked
- none

### Next single action
Nothing in progress.
MD

# review/ is deliberately NOT tracked. A task's review is a conversation about
# the work, not part of it — the record that travels with the branch is
# logs/tasks/. Tracked, it put QA's verdict in the worker's diff as a dirty
# QA-owned path, and worker-phase gate 8 refuses those: QA cannot commit from
# the worker's phase and the worker may not touch review/, so the task could
# not go green by any route either agent had. The first two real runs both
# stopped there.
[ -f .gitignore ] || printf '__pycache__/\n*.pyc\n.venv/\n.pytest_cache/\n.hardcap\nnode_modules/\nreview/\n.dispatch-starts-*\n.dispatch-parked-*\n' > .gitignore

# --- the first commit ---------------------------------------------------
# `git init -b main` does NOT create main — a branch with no commits on it is
# a name git will use when you first commit, and nothing more. Until then
# `rev-parse --abbrev-ref HEAD` says "HEAD", `rev-parse main` fails, and
# base_ref gives up. checks.sh HAS a branch for that ("genuinely no commits
# yet"), but `BASE="$(base_ref)"` fails under `set -e` before `base_rc=$?` can
# read it, so the oracle exited 1 having printed nothing at all. Every gate on
# a brand-new project, silently, with no output to read.
#
# So: commit. A project is "a git repo on main" only once main exists, and the
# scaffold is exactly the content that first commit should hold.
#
# -c rather than `git config`: a fresh repo inherits no identity here, and
# writing one into the project's .git/config would make every later commit
# claim to be the scaffolder.
if [ -z "$(git log --oneline -1 2>/dev/null)" ]; then
  git add -A
  git -c user.name="factory scaffold" -c user.email="scaffold@factory.local" \
      commit -q -m "Scaffold: $TYPE project, the machine, and the baseline card

Everything checks.sh needs to pass on an empty project: the gate commands in
factory.conf, the REQ-000 acceptance test, and the baseline task log."
  echo "  first commit on main"
fi

echo
echo "scaffolded: $TYPE project in $(pwd)"
