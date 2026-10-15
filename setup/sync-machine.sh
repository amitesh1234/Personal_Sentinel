#!/usr/bin/env bash
# ============================================================================
#  sync-machine.sh — carry the factory's machine into a project that already
#  exists.
#
#  Usage: setup/sync-machine.sh <project-dir>...
#         setup/sync-machine.sh --all
#
#  WHY THIS EXISTS
#  scaffold.sh copies the machine into a project AT CREATION, deliberately: a
#  project owns its oracle, so nobody can change the rules under a story that
#  is already running. The cost is that a fix made in the factory reaches new
#  projects only. There was no way at all to carry one into a project that
#  already existed.
#
#  That cost three separate confusions in one night. A worktree kept being
#  stamped at the old global path because the project's own stamp-worktree.sh
#  predated the fix. A project's checks.sh still had the bug that made the
#  oracle exit printing nothing. And a guard added to merge-story.sh was
#  tested against the project's older copy and appeared not to work — the
#  edit was fine; the file being run was not the file being edited.
#
#  WHAT IT DOES NOT DO
#  It does not touch factory.conf. That file is the one thing a project is
#  entitled to disagree about: its gate commands, its identity, its trunk and
#  its merge policy. Copying it between projects is the bug this repo has
#  already hit twice.
#
#  It does not touch requirements/, tasks/, src/, tests/, knowledge/ or logs/.
#  Those are the work. This only replaces the machine that acts on them.
# ============================================================================
set -euo pipefail

FACTORY="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${FACTORY_PROJECTS:-/home/product/.factory/projects}"

#: Everything a project needs to run a phase, and nothing that encodes what
#: the project IS. factory.conf is excluded on purpose — see the header.
ROOT_FILES="checks.sh ralph.sh qa.sh run.sh product.sh qa-lead.sh techlead.sh
            merge-story.sh merge-task.sh constitution.md"

targets=()
if [ "${1:-}" = "--all" ]; then
  for d in "$ROOT"/*/; do [ -f "$d/factory.conf" ] && targets+=("${d%/}"); done
else
  [ "$#" -gt 0 ] || { echo "usage: sync-machine.sh <project-dir>... | --all" >&2; exit 2; }
  targets=("$@")
fi

for target in "${targets[@]}"; do
  [ -d "$target" ] || { echo "FAIL: no such project: $target" >&2; exit 1; }
  [ -f "$target/factory.conf" ] || { echo "FAIL: not a project (no factory.conf): $target" >&2; exit 1; }
  [ "$(cd "$target" && pwd)" != "$FACTORY" ] || { echo "  skip $target — that is the factory itself"; continue; }

  echo "── $(basename "$target") ──"
  changed=0

  for f in $ROOT_FILES; do
    [ -f "$FACTORY/$f" ] || continue
    if ! cmp -s "$FACTORY/$f" "$target/$f" 2>/dev/null; then
      case "$f" in *.md) m=0644 ;; *) m=0755 ;; esac
      install -m "$m" "$FACTORY/$f" "$target/$f"
      echo "    $f"
      changed=$((changed + 1))
    fi
  done

  for src in "$FACTORY"/scripts/*.sh "$FACTORY"/scripts/*.py "$FACTORY"/scripts/*.txt \
             "$FACTORY"/lib/*.sh "$FACTORY"/hooks/* "$FACTORY"/.agents/roles/*.md \
             "$FACTORY"/setup/stamp-worktree.sh; do
    [ -f "$src" ] || continue
    rel="${src#"$FACTORY"/}"
    if ! cmp -s "$src" "$target/$rel" 2>/dev/null; then
      mkdir -p "$(dirname "$target/$rel")"
      case "$rel" in *.sh|hooks/*) m=0755 ;; *) m=0644 ;; esac
      install -m "$m" "$src" "$target/$rel"
      echo "    $rel"
      changed=$((changed + 1))
    fi
  done

  if [ "$changed" -eq 0 ]; then
    echo "    already current"
  else
    echo "    $changed file(s) updated — commit them in the project"
  fi
done
