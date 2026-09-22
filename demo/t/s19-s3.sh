#!/usr/bin/env bash
# S19 — demo/fixture-repo.sh   ·   S3 — gate 7, knowledge doc freshness
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=demo/t/_assert.sh
. "$ROOT/demo/t/_assert.sh"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
FIX="$TMP/fix"

echo "S19 · demo/fixture-repo.sh"

"$ROOT/demo/fixture-repo.sh" "$FIX" >/dev/null
eq  "S19.1 fixture is a git repo on main" "main" "$(git -C "$FIX" rev-parse --abbrev-ref HEAD)"
eq  "S19.2 both feature branches exist"   "2" \
    "$(git -C "$FIX" branch --list 'feature/*' | wc -l | tr -d ' ')"

# Determinism matters: if SHAs move between runs, every test that asserts on
# history becomes flaky, and a flaky oracle is a coin flip.
A=$(git -C "$FIX" rev-parse main)
"$ROOT/demo/fixture-repo.sh" "$TMP/fix2" >/dev/null
B=$(git -C "$TMP/fix2" rev-parse main)
eq  "S19.3 rebuilding produces identical SHAs (deterministic)" "$A" "$B"

eq  "S19.4 clean branch touches only src/" "src/widget.py" \
    "$(git -C "$FIX" diff --name-only main...feature/clean)"
contains "S19.5 dirty branch touches a product-owned path" "scripts/product-owned.txt" \
    "$(git -C "$FIX" diff --name-only main...feature/dirty)"

hits=$(grep -cE 'claude|anthropic|curl|wget|http' "$ROOT/demo/fixture-repo.sh" || true)
eq  "S19.6 fixture makes no network or model call" 0 "$hits"

echo
echo "S3 · gate 7 — doc freshness"

G="$ROOT/scripts/check-okf-freshness.sh"

# Whole-bundle run must FAIL: the fixture deliberately seeds one stale doc.
out=$(cd "$FIX" && "$G" knowledge 2>&1); rc=$?
eq       "S3.1  stale doc in the bundle → gate fails" 1 "$rc"
contains "S3.2  failure names the stale doc"   "gadget.md" "$out"
contains "S3.3  failure shows both timestamps" "code committed" "$out"

# Isolate the fresh doc.
mkdir -p "$FIX/k1"; cp "$FIX/knowledge/modules/widget.md" "$FIX/k1/"
out=$(cd "$FIX" && "$G" k1 2>&1); rc=$?
eq  "S3.4  doc newer than its code → passes" 0 "$rc"

# A Constraint doc has no resource:. It must be SKIPPED, not failed —
# otherwise every non-Module concept breaks the build.
mkdir -p "$FIX/k2"; cp "$FIX/knowledge/modules/rule.md" "$FIX/k2/"
out=$(cd "$FIX" && "$G" k2 2>&1); rc=$?
eq       "S3.5  doc with no resource: → skipped, not failed" 0 "$rc"
contains "S3.6  reports there was nothing to check" "nothing to check" "$out"

# resource: pointing at a path that no longer exists.
mkdir -p "$FIX/k3"
sed 's|resource: src/widget.py|resource: src/vanished.py|' \
    "$FIX/knowledge/modules/widget.md" > "$FIX/k3/gone.md"
out=$(cd "$FIX" && "$G" k3 2>&1); rc=$?
eq       "S3.7  missing resource → fails" 1 "$rc"
contains "S3.8  failure says the resource is absent" "does not exist" "$out"

# An unparseable timestamp must fail loudly. Passing it silently is how a
# doc exempts itself from the gate.
mkdir -p "$FIX/k4"
sed 's|timestamp: .*|timestamp: not-a-date|' \
    "$FIX/knowledge/modules/widget.md" > "$FIX/k4/bad.md"
out=$(cd "$FIX" && "$G" k4 2>&1); rc=$?
eq       "S3.9  unparseable timestamp → fails loudly" 1 "$rc"
contains "S3.10 failure says the timestamp is unparseable" "unparseable" "$out"

# git mv: the resource is renamed on this branch and the doc predates it.
# Without --follow the renamed path reports no history and silently passes.
(
  cd "$FIX" || exit 1
  git checkout -q -b feature/rename
  git mv src/gadget.py src/gizmo.py
  sed -i 's|resource: src/gadget.py|resource: src/gizmo.py|' knowledge/modules/gadget.md
  GIT_AUTHOR_DATE=2026-02-01T00:00:00Z GIT_COMMITTER_DATE=2026-02-01T00:00:00Z \
    git -c user.name=f -c user.email=f@t commit -q -am "rename gadget to gizmo"
)
mkdir -p "$FIX/k5"; cp "$FIX/knowledge/modules/gadget.md" "$FIX/k5/"
out=$(cd "$FIX" && "$G" k5 2>&1); rc=$?
eq  "S3.11 stale doc survives a git mv → still fails (--follow)" 1 "$rc"

mkdir -p "$FIX/k6"
out=$(cd "$FIX" && "$G" k6 2>&1); rc=$?
eq  "S3.12 empty bundle → passes, no crash" 0 "$rc"

hits=$(grep -cE 'claude|anthropic|curl|wget|http' "$G" || true)
eq  "S3.13 gate 7 makes no network or model call" 0 "$hits"

summary
