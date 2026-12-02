#!/usr/bin/env bash
# ============================================================================
#  lib/spend.sh — write down what a model call cost, where it survives.
#
#  WHY THIS EXISTS
#  The owner's first reported problem was "the loop between product and QA is
#  taking too many tokens per single task". The factory could not answer that
#  question about itself. Every role writes its transcript to spec/<role>.log
#  with `> "$LOG"`, truncating on each run, so only the LAST call's cost was on
#  disk — and the journals, which ARE append-only, carried no cost at all.
#
#  So a story that had been judged fourteen times showed the cost of judgement
#  fourteen. There was no way to tell whether a fix helped, which is the same as
#  having no fix: you cannot manage what you cannot measure, and this factory's
#  own product is a cost tracker.
#
#  One line per call, in the journal, because the journal is append-only and is
#  what a person already reads.
# ============================================================================

# record_spend — one [SPEND] line, from the result JSON.
#
#   record_spend <journal> <role> <<< "$out"
#
# Deliberately tolerant: a missing field becomes 0 rather than an error. This is
# accounting, and accounting that can break a build is accounting that gets
# removed. It never exits non-zero and never writes a partial line.
record_spend() {                    # record_spend <journal> <role> <<< "$json"
  local journal="$1" role="$2" out line
  out="$(cat)"
  line="$(printf '%s' "$out" | python3 -c '
import json, sys
raw = sys.stdin.read()
d = None
try:
    d = json.loads(raw)
except Exception:
    # JSONL, or a trailing object: take the last line that parses.
    for ln in reversed(raw.splitlines()):
        ln = ln.strip()
        if ln.startswith("{"):
            try:
                d = json.loads(ln); break
            except Exception:
                continue
if not isinstance(d, dict):
    raise SystemExit(1)

cost = d.get("total_cost_usd") or 0
turns = d.get("num_turns") or 0
ms    = d.get("duration_ms") or 0
u     = d.get("usage") or {}
# The context arrives as cache fields, not input_tokens -- input alone reads as
# single digits on a 30k-token prompt, which is how an accounting bug once hid
# three orders of magnitude.
def g(k): 
    v = u.get(k)
    return v if isinstance(v, int) else 0
inp, outp = g("input_tokens"), g("output_tokens")
cre, red  = g("cache_creation_input_tokens"), g("cache_read_input_tokens")
print(f"cost={cost:.4f} turns={turns} secs={int(ms)//1000} "
      f"in={inp} out={outp} cache_write={cre} cache_read={red} "
      f"context={cre + red + inp}")
' 2>/dev/null)" || return 0
  [ -n "$line" ] || return 0
  printf '[SPEND] %s :: %s\n' "$role" "$line" >> "$journal" 2>/dev/null || true
  chmod 0666 "$journal" 2>/dev/null || true
  return 0
}
