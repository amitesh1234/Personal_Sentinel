#!/usr/bin/env bash
# ============================================================================
#  spec-metric.sh — did the specification stage earn its keep?
#
#  Usage: spec-metric.sh <story-slug>
#
#  THE NUMBER THIS FACTORY IS TRYING TO MOVE
#  Every expensive failure here was an ambiguous or unreachable requirement.
#  product and qa-lead exist to catch those BEFORE a worker runs. So the metric
#  is not "did product write a story" — it is:
#
#      how many questions reached a human AFTER work started?
#
#  A question caught at the specification stage costs one review. The same
#  question caught during work costs a worker round, a QA round, a human
#  decision, and usually a branch that has to be caught up — CARD-0002 cost
#  four attempts and two human answers; CARD-0005 cost five worker rounds.
#
#  Lower is better, and zero is the target. A story that raises three questions
#  at spec time and none afterwards is a SUCCESS, not a failure: that is the
#  machine working.
# ============================================================================
set -uo pipefail

STORY="${1:?usage: spec-metric.sh <story-slug>}"
ROOT="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
cd "$ROOT" || exit 1

DESIGN="review/design-$STORY.md"
PRODUCT="review/product-$STORY.md"

count() { grep -cE "$1" "$2" 2>/dev/null | head -1; }
n() { local v="$1"; echo "${v:-0}"; }

# --- caught before any work ------------------------------------------------
spec_q=0
[ -f "$DESIGN" ] && spec_q=$(n "$(count '^\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE)' "$DESIGN")")
prod_esc=$(n "$(count '^\[ASSIGN\] human' "$PRODUCT")")

# --- raised after work started ---------------------------------------------
# Only the cards belonging to this story, and only questions that reached a
# HUMAN — product answering one itself is the system working, not a cost.
work_q=0; human_q=0; cards=0
for brief in tasks/"$STORY"/*.md; do
  [ -f "$brief" ] || continue
  num="$(basename "$brief" | cut -d- -f1)"
  thread="review/$num.md"
  [ -f "$thread" ] || continue
  cards=$((cards + 1))
  work_q=$((work_q + $(n "$(count '^\[(CLARIFY|SCOPE)' "$thread")")))
  human_q=$((human_q + $(n "$(count '^\[ASSIGN\] human cycle=0 :: (the worker raised|QA raised)' "$thread")")))
done

echo "── spec metric: $STORY ──"
printf '  caught at spec time      %s  (qa-lead findings)\n' "$spec_q"
printf '  product escalated        %s  (needed you before work)\n' "$prod_esc"
printf '  raised during work       %s  across %s card(s)\n' "$work_q" "$cards"
printf '  of those, reached you    %s\n' "$human_q"
echo
# The ratio is the whole point: of every question this story raised, what
# fraction was caught before a worker was spending time on it?
total=$((spec_q + work_q))
if [ "$total" -eq 0 ]; then
  echo "  no questions at all — either the ask was unusually clear, or nobody looked"
else
  pct=$(( spec_q * 100 / total ))
  printf '  caught before work:      %s%% (%s of %s)\n' "$pct" "$spec_q" "$total"
fi
printf '  cost after work started: %s human decision(s)\n' "$human_q"
