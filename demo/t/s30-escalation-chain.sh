#!/usr/bin/env bash
# End to end, with no model: the REAL techlead.sh --answer and the REAL
# dispatch-spec.sh, a stub `claude` that returns a canned verdict, and a stub
# product.sh that records being called. Two sweeps of the dispatcher carry a
# worker's question up exactly as far as it has to go.
set -uo pipefail
D="$(cd "$(dirname "$0")/../.." && pwd)"   # the repo root
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; }
is() {   # A && B || C is not if-then-else (SC2015), and this repo treats
         # a shellcheck finding as a failure.
  if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (got '$2', want '$3')"; fi
}
has() { case "$2" in *"$3"*) ok "$1";; *) no "$1 (missing '$3' in '$2')";; esac; }

BIN=$(mktemp -d)
cat > "$BIN/claude" <<'SH'
#!/usr/bin/env bash
python3 -c 'import json,os;print(json.dumps({"result": os.environ["STUB_REPLY"]}))'
SH
chmod +x "$BIN/claude"

mkproj() {
  local R="$1" P="$1/proj"
  mkdir -p "$P"/{review,spec,tasks/s,answers,lib,inbox,requirements,.agents/roles}
  cp "$D/factory.conf" "$P/factory.conf"
  cp "$D/techlead.sh" "$P/techlead.sh"; chmod +x "$P/techlead.sh"
  cp "$D/.agents/roles/techlead-answer.md" "$P/.agents/roles/"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$P/lib/notify.sh"; chmod +x "$P/lib/notify.sh"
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
  chmod +x "$P/product.sh"
  : > "$P/called.log"
  printf -- '---\nstory: s\nclaims: [REQ-001]\ncriteria: [c1a2b3c45678]\n---\nwork\n' \
    > "$P/tasks/s/0007-a.md"
  ( cd "$P" && git init -q . && git config user.email f@t && git config user.name f \
      && git commit -q --allow-empty -m init ) >/dev/null 2>&1
  printf '%s\n' "$P"
}
sweep() { FACTORY_PROJECTS="$1" STUB_REPLY="$2" PATH="$BIN:$PATH" \
            bash "$D/scripts/dispatch-spec.sh" --once 2>&1; }

echo "the chain · worker -> tech lead -> product, two dispatcher sweeps"

# --- the tech lead settles it: the chain stops at one hop ----------------
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] Which class owns the id?\n' > "$P/review/0007.md"
out=$(sweep "$R" '[ANSWERED] The Store in src/rag/store.py owns it — criterion c1a2b3c45678 says the id survives reopening.')
printf '%s\n' "$out" | sed 's/^/    | /'
has "C1  sweep 1 goes to the tech lead"   "$out" "the tech lead is looking at the question"
has "C1b ...which answers it"             "$out" "0007: answered by the tech lead"
has "C1c ...into answers/CARD-0007.md"    "$(cat "$P/answers/CARD-0007.md")" \
    "The Store in src/rag/store.py owns it"
rm -f "$P"/spec/.tried-*                  # a human saying "sweep again"
out=$(sweep "$R" 'unused')
is  "C2  sweep 2 has nothing to do — product is never called" "$(cat "$P/called.log")" ""

# --- the tech lead cannot: the chain goes one hop further ----------------
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] Should a delete remove the chunks too?\n' > "$P/review/0007.md"
out=$(sweep "$R" '[ESCALATE:product] Should deleting a document also delete its chunks, or orphan them? Neither REQ-001 nor its criteria say.')
printf '%s\n' "$out" | sed 's/^/    | /'
has "C3  sweep 1 goes to the tech lead"   "$out" "the tech lead is looking at the question"
has "C3b ...which sends it up"            "$out" "0007: up to product"
is  "C3c ...and product is not called in the same sweep" "$(cat "$P/called.log")" ""
out=$(sweep "$R" 'unused')
printf '%s\n' "$out" | sed 's/^/    | /'
has "C4  sweep 2 goes to product"         "$out" "the tech lead sent it up"
is  "C4b ...with the arguments product.sh expects" "$(cat "$P/called.log")" \
    "product s --answer 0007"
out=$(sweep "$R" 'unused')
is  "C5  sweep 3 does not call product twice" \
    "$(grep -c . "$P/called.log")" "1"

# --- an invented answer is not allowed to stop the chain ----------------
# The tech lead's one forbidden move: answering what nothing written down
# settles. The harness turns it into the escalation it actually was, so the
# question still reaches product.
R=$(mktemp -d); P=$(mkproj "$R")
printf '[CLARIFY:P1:REQ-001] Should a delete remove the chunks too?\n' > "$P/review/0007.md"
out=$(sweep "$R" '[ANSWERED] Delete the chunks too, that is obviously what they meant.')
has "C6  an uncited answer is recorded as an escalation" \
    "$(cat "$P/review/techlead-answer-0007.md")" "[ESCALATE:product] Delete the chunks too"
is  "C6b ...and writes no answer for the worker" \
    "$([ -f "$P/answers/CARD-0007.md" ] && echo exists || echo absent)" "absent"
out=$(sweep "$R" 'unused')
is  "C6c ...so the next sweep takes it to product" "$(cat "$P/called.log")" \
    "product s --answer 0007"

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
