#!/usr/bin/env bash
# Fixture proof of the worker -> tech lead -> product routing in step 3 of
# scripts/dispatch-spec.sh. No model is involved: techlead.sh and product.sh are
# stubs that record that they were called and with what.
set -uo pipefail
D="$(cd "$(dirname "$0")/../.." && pwd)"   # the repo root
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
is() {   # A && B || C is not if-then-else (SC2015), and this repo treats
         # a shellcheck finding as a failure.
  if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (got '$2', want '$3')"; fi
}

mkproj() {                    # mkproj <root-dir>  -> prints the project dir
  local R="$1" P="$1/proj"
  mkdir -p "$P"/{review,spec,inbox,requirements,tasks/s,answers}
  # The brief every real task has. dispatch.sh refuses to start a task without
  # one, and tasks/<slug>/<num>-*.md is how an escalation learns which story to
  # ask product about. The old fixture omitted it because the old code passed
  # the card number and never needed to know the story.
  printf -- '---\nstory: s\nclaims: [REQ-001]\ncriteria: [c1a2b3c45678]\n---\nwork\n' \
    > "$P/tasks/s/0007-a.md"
  printf 'MAX_REVIEW_CYCLES=3\n' > "$P/factory.conf"
  cat > "$P/techlead.sh" <<'SH'
#!/usr/bin/env bash
printf 'techlead %s\n' "$*" >> called.log
echo "stub techlead: $*"
SH
  cat > "$P/product.sh" <<'SH'
#!/usr/bin/env bash
# This stub enforces product.sh's REAL interface: $1 is a story slug.
#
# It used to record whatever it was handed and exit 0. That is why a call
# passing a card number where the story goes passed these suites while being
# incapable of doing anything against the real product.sh, which looks up a
# story by that name, finds none, and writes nothing.
case "$1" in
  ''|*[!0-9]*) ;;   # contains a non-digit: a plausible story slug
  *) printf 'product BAD-ARGS %s\n' "$*" >> called.log
     printf 'stub product REFUSED: $1=%s is a card number, not a story slug\n' "$1" >&2
     exit 2 ;;
esac
printf 'product %s\n' "$*" >> called.log
echo "stub product: $*"
SH
  chmod +x "$P/techlead.sh" "$P/product.sh"
  : > "$P/called.log"
  printf '%s\n' "$P"
}

run() {                       # run <root-dir>
  FACTORY_PROJECTS="$1" bash "$D/scripts/dispatch-spec.sh" --once 2>&1
}

echo "step 3 routing · worker -> tech lead -> product"

# --- A. a fresh question goes to the tech lead ----------------------------
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] Which abstraction owns the id?\n[ASSIGN] human cycle=0 :: the worker raised a question\n' \
  > "$P/review/0007.md"
out=$(run "$R")
printf '%s\n' "$out" | sed 's/^/    | /'
is "A1  a fresh [CLARIFY] goes to the tech lead" \
   "$(cat "$P/called.log")" "techlead --answer 0007"

# --- B. an escalation goes to product ------------------------------------
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] Should a delete remove the chunks too?\n[ASSIGN] human cycle=0 :: the worker raised a question\n' \
  > "$P/review/0007.md"
printf '[ASSIGN] techlead cycle=0 :: reading the question\n[ESCALATE:product] Nothing says whether chunks go with the document.\n' \
  > "$P/review/techlead-answer-0007.md"
out=$(run "$R")
printf '%s\n' "$out" | sed 's/^/    | /'
is "B1  an [ESCALATE:product] goes to product" \
   "$(cat "$P/called.log")" "product s --answer 0007"

# --- C. an answer goes to nobody -----------------------------------------
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] Which abstraction owns the id?\n[ASSIGN] human cycle=0 :: the worker raised a question\n' \
  > "$P/review/0007.md"
printf '[ASSIGN] techlead cycle=0 :: reading the question\n[ANSWERED] On the Store in src/rag/store.py — criterion c1a2b3c45678d says so.\n' \
  > "$P/review/techlead-answer-0007.md"
out=$(run "$R")
printf '%s\n' "$out" | sed 's/^/    | /'
is "C1  an [ANSWERED] goes to neither" "$(cat "$P/called.log")" ""

# --- D. a SECOND question on the same task gets a fresh attempt ----------
# The old marker keyed on the task number alone, so the tech lead would have
# looked once in the task's life.
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] First.\n' > "$P/review/0007.md"
printf '[ANSWERED] see src/rag/store.py and REQ-001\n' > "$P/review/techlead-answer-0007.md"
out=$(run "$R")
is "D1  one question already ruled on: nothing to do" "$(cat "$P/called.log")" ""
printf '[CLARIFY:P1:REQ-002] Second, and different.\n' >> "$P/review/0007.md"
out=$(run "$R")
printf '%s\n' "$out" | sed 's/^/    | /'
is "D2  a NEW question gets a new attempt" \
   "$(cat "$P/called.log")" "techlead --answer 0007"

# --- E. one attempt per thing, still ------------------------------------
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] Which abstraction?\n' > "$P/review/0007.md"
run "$R" >/dev/null
run "$R" >/dev/null
run "$R" >/dev/null
is "E1  a question the tech lead has been handed is handed once" \
   "$(grep -c . "$P/called.log")" "1"
find "$P/spec" -maxdepth 1 -type f -printf '    marker: %f\n' 2>/dev/null

# --- F. an answered-and-resumed thread is left alone ---------------------
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] x\n[ANSWER] cycle=0 :: human answered; see answers/CARD-0007.md\n' \
  > "$P/review/0007.md"
run "$R" >/dev/null
is "F1  a thread whose last mark is [ANSWER] is nobody's work" \
   "$(cat "$P/called.log")" ""

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
