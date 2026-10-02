#!/usr/bin/env bash
# ============================================================================
#  20-claude-config.sh — Claude Code configuration for the `delivery` user.
#
#  Two failures this file exists to prevent:
#
#  1. A HANGING PROMPT. A headless session that asks for permission and waits
#     holds the loop open forever — the exact never-terminating session the
#     whole design is built to avoid. `dontAsk` auto-denies anything that
#     would otherwise prompt, so an unmatched tool call fails fast and the
#     model reads the denial and moves on.
#  2. COMPACTION. Invariant 5: a summarized continuation is a lossy copy of
#     STATUS.md. The PreCompact hook refuses it.
#
#  The deny list is GENERATED from scripts/product-owned.txt — the same file
#  setup/10-ownership.sh chowns from and gate 8 diffs against. One list, three
#  consumers, so none of them can drift (audit B3). These rules are
#  defence-in-depth and nothing more: the boundary that actually holds is the
#  filesystem (setup/10-ownership.sh), because a prompt-level rule is only as
#  good as the process that reads it.
#
#  Usage:
#    setup/20-claude-config.sh              install (needs root)
#    setup/20-claude-config.sh --print      print the settings JSON, touch nothing
#    setup/20-claude-config.sh --managed    also install /etc/claude-code/managed-settings.json
# ============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
DELIVERY=delivery
PRODUCT=product
PRINT_ONLY=0
MANAGED=0

for a in "$@"; do
  case "$a" in
    --print)   PRINT_ONLY=1 ;;
    --managed) MANAGED=1 ;;
    -*)        echo "unknown option: $a" >&2; exit 1 ;;
    *)         ROOT="$(cd "$a" && pwd)" ;;
  esac
done

# Path-based deny rules are NOT generated. Claude Code matches a bare
# relative rule like Write(tasks/**) against the `tasks/` SEGMENT anywhere in
# a path, so it also denied logs/tasks/ — the worker's own output directory —
# and deny beats allow, so no allow rule could win. Verified empirically:
# knowledge/modules/ (no `tasks` segment) wrote fine; logs/tasks/ and
# records/tasks/ were both refused.
#
# Nothing is lost. The filesystem already refuses these writes (invariant 3,
# demonstrated: `touch tests/acceptance/x` as delivery -> Permission denied)
# and gate 8 catches the git-plumbing route the filesystem cannot. This was
# always the weakest of the three layers and it was the only one misfiring.
# Tool denies (sudo, chmod, rm, git push, curl, WebFetch) are still emitted.
OWNED="$ROOT/scripts/product-owned.txt"
[ -f "$OWNED" ] || { echo "FAIL: no $OWNED — this is the source of the deny rules" >&2; exit 1; }
QA_OWNED="$ROOT/scripts/qa-owned.txt"

# --- the rules ---------------------------------------------------------
# Patterns are CWD-relative on purpose. The session runs in a worktree whose
# path is not known when this file is written, and a settings-relative
# pattern (`/src/**`) would resolve against ~delivery, matching nothing.
lines_to_json() { jq -R -s 'split("\n") | map(select(length > 0))'; }

allow_rules() {
  # Reads are free. Writes are confined to the four delivery-owned trees plus
  # the two files the worker is expected to keep current.
  printf '%s\n' Read Glob Grep TodoWrite
  for t in Edit Write MultiEdit; do
    for p in 'src/**' 'tests/unit/**' 'knowledge/**' 'logs/tasks/**' 'STATUS.md' 'CLAUDE.md'; do
      printf '%s(%s)\n' "$t" "$p"
    done
  done
  # The oracle, and the commands it is made of. Listed individually because an
  # allowlist whose entry is `Bash` is not an allowlist.
  printf '%s\n' \
    'Bash(./checks.sh)' 'Bash(./scripts/status-lint.sh:*)' \
    'Bash(pytest:*)' 'Bash(python3:*)' 'Bash(python:*)' 'Bash(ruff:*)' 'Bash(mypy:*)' \
    'Bash(git status:*)' 'Bash(git diff:*)' 'Bash(git log:*)' 'Bash(git show:*)' \
    'Bash(git add:*)' 'Bash(git commit:*)' 'Bash(git rev-parse:*)' 'Bash(git branch:*)' \
    'Bash(ls:*)' 'Bash(cat:*)' 'Bash(head:*)' 'Bash(tail:*)' 'Bash(wc:*)' \
    'Bash(grep:*)' 'Bash(rg:*)' 'Bash(find:*)' 'Bash(mkdir:*)' 'Bash(diff:*)' 'Bash(sort:*)'
}

deny_rules() {
  # Every product-owned path, in every shape that writes a file.
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in \#*) continue ;; esac
    case "$p" in */) pat="${p}**" ;; *) pat="$p" ;; esac
    for t in Edit Write MultiEdit NotebookEdit; do printf '%s(%s)\n' "$t" "$pat"; done
  done < "$OWNED"
    # And every QA-owned path, for the same reason. The worker may write
    # neither, but only product-owned paths were generated here — so
    # tests/acceptance/ was denied to the worker by nothing but the absence of
    # an allow rule. That holds while the mode stays dontAsk and stops holding
    # the moment it does not, which is exactly the kind of guard that must not
    # depend on a mode.
    if [ -f "$QA_OWNED" ]; then
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        case "$p" in \#*) continue ;; esac
        case "$p" in */) pat="${p}**" ;; *) pat="$p" ;; esac
        for t in Edit Write MultiEdit NotebookEdit; do printf '%s(%s)\n' "$t" "$pat"; done
      done < "$QA_OWNED"
    fi
  # Shell routes around the above, and the two network tools. `git push` is
  # denied because invariant 2 says only the human merges: ralph.sh pushes the
  # feature branch, the session never does. The remote's pre-receive hook is
  # what enforces it; this only keeps the model from trying.
  printf '%s\n' \
    'Bash(sudo:*)' 'Bash(chmod:*)' 'Bash(chown:*)' 'Bash(mv:*)' 'Bash(rm:*)' \
    'Bash(git push:*)' 'Bash(git checkout:*)' 'Bash(git reset:*)' 'Bash(git rebase:*)' \
    'Bash(curl:*)' 'Bash(wget:*)' 'WebFetch' 'WebSearch'
}

settings_json() {
  jq -n \
    --argjson allow "$(allow_rules | lines_to_json)" \
    --argjson deny  "$(deny_rules  | lines_to_json)" \
    --arg hook "$ROOT/hooks/pre-compact.sh" \
    '{
      # permissionMode is the spelling the Phase 1 plan names; permissions.defaultMode
      # is the one Claude Code reads. Both are set to the same value so neither a
      # reader nor the tool can be surprised.
      permissionMode: "dontAsk",
      permissions: {
        defaultMode: "dontAsk",
        allow: $allow,
        deny: $deny
      },
      env: {
        CLAUDE_CODE_AUTO_COMPACT_WINDOW: "400000",
        DISABLE_AUTOUPDATER: "1"
      },
      # Both triggers. Registering only "auto" would leave /compact open to the
      # model, and a hook that never fires is indistinguishable from no hook.
      hooks: {
        PreCompact: [
          { matcher: "auto",   hooks: [ { type: "command", command: $hook } ] },
          { matcher: "manual", hooks: [ { type: "command", command: $hook } ] }
        ]
      }
    }'
}

if [ "$PRINT_ONLY" -eq 1 ]; then settings_json; exit 0; fi

# --- install -----------------------------------------------------------
[ "$(id -u)" -eq 0 ] || {
  echo "FAIL: run this as root (sudo setup/20-claude-config.sh) — it writes into ~$DELIVERY" >&2
  exit 1
}
id -u "$DELIVERY" >/dev/null 2>&1 || { echo "FAIL: user $DELIVERY does not exist — run setup/00-users.sh first" >&2; exit 1; }
id -u "$PRODUCT"  >/dev/null 2>&1 || { echo "FAIL: user $PRODUCT does not exist — run setup/00-users.sh first" >&2; exit 1; }
[ -x "$ROOT/hooks/pre-compact.sh" ] || { echo "FAIL: $ROOT/hooks/pre-compact.sh is missing or not executable" >&2; exit 1; }

HOME_D="$(getent passwd "$DELIVERY" | cut -d: -f6)"
if [ -z "$HOME_D" ] || [ ! -d "$HOME_D" ]; then
  echo "FAIL: $DELIVERY has no home directory" >&2; exit 1
fi

# ~/.claude must stay delivery-writable — Claude Code keeps session state,
# history and project data in it. The sticky bit is what protects the one file
# in there that delivery must not touch: write on a directory otherwise grants
# unlink and rename of any file in it, whatever that file's own mode says.
install -d -o "$DELIVERY" -g "$DELIVERY" -m 1755 "$HOME_D/.claude"
settings_json > "$HOME_D/.claude/settings.json.new"
install -o "$PRODUCT" -g "$PRODUCT" -m 0644 "$HOME_D/.claude/settings.json.new" "$HOME_D/.claude/settings.json"
rm -f "$HOME_D/.claude/settings.json.new"
echo "  ok   $HOME_D/.claude/settings.json  ($PRODUCT:$PRODUCT 0644, in a sticky dir)"

# The env var again, this time in the shell environment, for anything that
# reads it outside a Claude session.
ENVF="$HOME_D/.factory-env"
cat > "$ENVF" <<'ENV'
# Written by setup/20-claude-config.sh. Do not edit by hand.
export CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000
ENV
chown "$PRODUCT:$PRODUCT" "$ENVF"; chmod 0644 "$ENVF"
MARK='# factory: delivery environment'
for rc in "$HOME_D/.bashrc" "$HOME_D/.profile"; do
  [ -f "$rc" ] || { : > "$rc"; chown "$DELIVERY:$DELIVERY" "$rc"; }
  grep -qF "$MARK" "$rc" || printf '\n%s\n[ -f ~/.factory-env ] && . ~/.factory-env\n' "$MARK" >> "$rc"
done
echo "  ok   CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000 in $ENVF, sourced from .bashrc and .profile"

if [ "$MANAGED" -eq 1 ]; then
  # The tamper-proof copy. delivery owns its home directory, so it can always
  # rename ~/.claude aside and start clean; managed settings sit outside every
  # home directory and cannot be overridden by any lower level.
  install -d -o root -g root -m 0755 /etc/claude-code
  settings_json > /etc/claude-code/managed-settings.json.new
  install -o root -g root -m 0644 /etc/claude-code/managed-settings.json.new /etc/claude-code/managed-settings.json
  rm -f /etc/claude-code/managed-settings.json.new
  echo "  ok   /etc/claude-code/managed-settings.json (root:root 0644, not overridable)"
fi

echo "  run  setup/verify-ownership.sh to confirm"
