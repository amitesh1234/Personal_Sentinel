#!/usr/bin/env bash
# ============================================================================
#  product.sh — the agent that turns an ask into requirements.
#
#  Usage: product.sh <story-slug> [--answer <card-num>]
#
#    (no flag)          read inbox/<story>.md, write the story and its tasks
#    --answer <num>     a worker or QA asked something; answer it if you can
#
#  Exit codes:
#     0  wrote the story, and check-intake.sh accepts it
#     4  a question only the person who wants this can settle
#     1  it broke
#
#  WHY IT READS A FILE AND NOT A CHAT
#  The conversation happens in the UI and in Telegram, and both write what was
#  said to inbox/<story>.md. This script is the part that turns that into
#  files — so it restarts cleanly, leaves a record, and can be re-run against
#  the same input without re-asking anything. The same reason STATUS.md exists.
# ============================================================================
set -uo pipefail

# ask_line — the whole [ASK], not the part before the first quote.
#
# The reply is JSON, so a quotation mark inside an [ASK] is written \" and a
# character class stopping at " or backslash cuts the question there. The owner
# was sent "The check needs to ask the receiver" and said, correctly, that they
# could not understand a single line: the rest of the sentence was discarded
# between the model and Telegram.
#
# The grep remains as a fallback for a reply that is not valid JSON, reading to
# end of line now rather than to the first quote. A truncated question still
# beats no question; it is simply no longer the usual path.
# ask_line — every question the reply contains, ONE PER LINE.
#
# Observed live on the telemetry story: seven distinct questions arrived as a
# single journal entry, with JSON envelope text trailing off the end
# (`","ttft_ms":1867,...}`). The owner's standing complaint about this factory
# was "it raised a question to me which is a single line I don't understand" --
# this was that, built back in by the extraction.
#
# Four separate defects, all in the matching:
#
#   1. It looked for `[ASK]` only at the start of a line. The model writes
#      `**[ASK]` in bold, so later questions were neither recognised as new
#      questions NOR as the stop-tag that ends the previous one -- they were
#      swallowed into whichever question came first.
#   2. It `break`s after the first match, so only one question could ever be
#      emitted however many were asked.
#   3. The fallback `grep -oE '\[ASK\].*'` runs to end of line, and when the
#      reply is one long JSON line that is the entire envelope.
#   4. A reply that is not a single JSON object fell through to treating the raw
#      JSON as prose, which is how 1-3 all fired at once.
#
# So: parse defensively, split on every [ASK] however it is decorated, and emit
# each as its own line. The caller records one journal entry per line, which is
# what makes them separately answerable.
ask_line() {                        # ask_line <<< "$out"   -> 0+ lines
  printf '%s' "$(cat)" | python3 -c '
import json, re, sys
raw = sys.stdin.read()

def payload(t):
    """The model text, from whatever shape the CLI emitted."""
    # A single JSON object, the normal case.
    try:
        d = json.loads(t)
        if isinstance(d, dict):
            v = d.get("result") or d.get("text") or ""
            if isinstance(v, str) and v:
                return v
    except Exception:
        pass
    # JSONL: several events, the last complete one wins.
    for ln in reversed(t.splitlines()):
        ln = ln.strip()
        if not ln.startswith("{"):
            continue
        try:
            d = json.loads(ln)
        except Exception:
            continue
        if isinstance(d, dict):
            v = d.get("result") or d.get("text") or ""
            if isinstance(v, str) and v:
                return v
    # Truncated or otherwise unparseable: pull the result field out by hand and
    # undo the JSON escaping, so a broken envelope still yields real prose
    # rather than prose with \\n littered through it.
    # Closing quote OPTIONAL: a truncated reply has none, and that is exactly
    # the case that produced the seven-questions-in-one-line journal entry.
    # Without the optional terminator this fallback matched nothing and the raw
    # JSON was treated as prose.
    m = re.search(r"\"result\"\s*:\s*\"((?:[^\"\\]|\\.)*)", t, re.S)
    if m:
        try:
            return json.loads("\"" + m.group(1) + "\"")
        except Exception:
            return m.group(1).replace("\\n", "\n").replace("\\\"", "\"")
    return t

text = payload(raw)
# Escaped newlines survive some of those paths; make them real before splitting.
if "\\n" in text and "\n" not in text:
    text = text.replace("\\n", "\n")

# Split on [ASK] wherever it appears, however decorated: "[ASK]", "**[ASK]",
# "- [ASK]". Everything up to the next such marker belongs to this question.
# [ \t]* after the marker, not \s*: \s includes newlines, so the split itself
# consumed the blank line that is supposed to END the question. A lone "[ASK]"
# then absorbed the paragraph after the blank line and reported it as the
# question -- the terminator was present and unreachable.
parts = re.split(r"(?:^|\n)[ \t>*_-]*\[ASK\][ \t]*", text)
for part in parts[1:]:
    # A question ends at the next tag line, a horizontal rule, or the end.
    # A blank line ends a question, as well as a tag line or a rule. The
    # original line-walking code had this and the regex rewrite dropped it, so
    # a lone "[ASK]" marker swallowed whatever prose followed the blank line
    # after it and reported it as the question. Questions in a real reply are
    # blank-line separated, and none observed has ever spanned one.
    stop = re.search(r"\n[\s>*_-]*\[[A-Z]{3,}[\]:]|\n---+\s*\n|\n\s*\n", part)
    if stop:
        part = part[: stop.start()]
    # Never let JSON envelope through, whatever path produced this.
    part = re.split(r"\"\s*,\s*\"(?:ttft_ms|type|uuid|duration_ms|usage|result)\"", part)[0]
    one = " ".join(part.split())          # fold to one line: one entry, one line
    # Strip the markdown the model writes for emphasis. These lines are read by
    # a person in a journal and in Telegram, neither of which renders markdown,
    # so ** and __ are literal noise in the middle of a sentence.
    one = re.sub(r"\*\*|__", "", one)
    one = re.sub(r"\s+([?.!,;:])", r"\1", one)
    one = one.rstrip("\\").strip()
    if len(one) > 12:                     # a bare marker is not a question
        print("[ASK] " + one)
' 2>/dev/null
}


# readcap — inline a file into a prompt, bounded, and SAY SO when it truncates.
#
# MAX_ARG_STRLEN caps a single argv string at 128 KiB however large ARG_MAX is,
# and every prompt here is one argv string. Four sites inline answers/<story>.md
# and the requirements file reached 112 KB on llm-cost-tracker, which is what
# killed the tech lead's split: exit 126, "Argument list too long", reported to
# the owner as twelve requirements "claimed by no task".
#
# The files that do this are the ones agents append to -- requirements, reviews,
# journals, answers. They have no natural size, so a prompt that inlines one has
# no natural size either, and the failure arrives late and disguised.
#
# Truncating rather than failing, because the alternative is a role that stops
# working once a story gets long. But never silently: the marker goes into the
# prompt so the model knows to read the rest from disk, and a line goes to
# stderr so it lands in the log. A silent truncation would be worse than the
# crash it replaces -- the model would reason confidently from half a file.
PROMPT_FILE_CAP="${PROMPT_FILE_CAP:-40000}"
readcap() {                         # readcap <file>
  local f="$1" n
  [ -f "$f" ] || return 0
  n=$(wc -c < "$f" 2>/dev/null); n="${n:-0}"
  if [ "$n" -le "$PROMPT_FILE_CAP" ]; then cat "$f"; return 0; fi
  head -c "$PROMPT_FILE_CAP" "$f"
  printf '\n\n[TRUNCATED HERE. %s is %s bytes and the prompt cap is %s. The WHOLE file\n' \
    "$f" "$n" "$PROMPT_FILE_CAP"
  printf 'is on disk at that path — read it before you rely on anything below the cut.]\n'
  printf 'warn: %s truncated into a prompt at %s of %s bytes\n' "$f" "$PROMPT_FILE_CAP" "$n" >&2
}

STORY="${1:?usage: product.sh <story-slug> [--answer <card-num>]}"
MODE="${2:-}"
CARD="${3:-}"
ROOT="$(cd "$(dirname "$(git rev-parse --git-common-dir 2>/dev/null || echo .git)")" && pwd)"
cd "$ROOT" || exit 1
# shellcheck source=factory.conf
. ./factory.conf
# Tells a session that ran OUT from one that was WRONG, so exhaustion parks with
# a time on it instead of landing on a person's desk. See lib/retry.sh.
# Sourced defensively: a fixture repo and an older project copy do not carry
# lib/retry.sh, and an unconditional source turned "no such file" into a hard
# failure of every role in those repos. The fallback keeps the OLD behaviour --
# nothing is classified, so exhaustion fails as it used to -- which is worse
# than the fix and far better than a role that cannot start.
# Writes down what each model call cost, in the append-only journal.
# The role logs are truncated every run, so without this the factory
# cannot answer what it spent -- the owner's first reported problem.
if [ -f ./lib/spend.sh ]; then . ./lib/spend.sh; else record_spend() { return 0; }; fi
if [ -f ./lib/retry.sh ]; then
  . ./lib/retry.sh
else
  park_retry_now() { return 1; }
  classify_failure() { return 1; }
fi

# The model this role runs on, from factory.conf. Empty -> omit --model and let
# the account default stand, so a repo that never set it behaves as before.
MODEL_ARGS=(); [ -n "${LEAD_MODEL:-}" ] && MODEL_ARGS=(--model "$LEAD_MODEL")

mkdir -p spec inbox requirements answers review
LOG="spec/product-$STORY.log"
JOURNAL="review/product-$STORY.md"

notify() { ./lib/notify.sh "product-$STORY" "$1" "${2:-}" 2>/dev/null ||
           echo "warn: notify failed ($1)" >&2; }
record() { printf '%s\n' "$1" >> "$JOURNAL"; chmod 0666 "$JOURNAL" 2>/dev/null || true; }

SETTINGS="$(dirname "$LOG")/product-settings.json"
cat > "$SETTINGS" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Edit(requirements/**)", "Write(requirements/**)", "MultiEdit(requirements/**)",
      "Edit(tasks/**)", "Write(tasks/**)", "MultiEdit(tasks/**)",
      "Edit(answers/**)", "Write(answers/**)",
      "Edit(spec/**)", "Write(spec/**)",
      "Bash(./scripts/check-intake.sh:*)",
      "Bash(git log:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git grep:*)"
    ],
    "deny": [
      "Edit(src/**)", "Write(src/**)", "MultiEdit(src/**)",
      "Edit(tests/**)", "Write(tests/**)", "MultiEdit(tests/**)",
      "Edit(checks.sh)", "Write(checks.sh)",
      "Edit(scripts/**)", "Write(scripts/**)",
      "Bash(git commit:*)", "Bash(git push:*)"
    ]
  }
}
JSON

# --- hardening the ask: question first, write later -----------------------
#
# Product used to write the whole story in one shot and append an [ASK] line if
# the ask had been thin. By then the story was already on disk, so anything the
# person would have clarified had already been written down — and, worse, the
# role was forbidden to read src/ at all, so it could not see that the thing
# being asked for half-exists or contradicts REQ-012.
#
# This round reads the built system and asks. It writes no requirements; the
# settings below make that a permission error rather than a matter of trust.
if [ "$MODE" = "--interrogate" ]; then
  INBOX="inbox/$STORY.md"
  [ -f "$INBOX" ] || { echo "FAIL: no $INBOX — nothing has been asked for" >&2; exit 1; }
  if [ -f "requirements/$STORY.md" ]; then
    echo "$STORY: already written — nothing to harden"; exit 0
  fi

  # Rounds, not questions, are what is bounded. "Ask everything at once" is in
  # the role prompt; this is what stops a second thought becoming a third and a
  # fourth. ROUND is derived by counting, so it cannot drift from the journal.
  ROUND=$(grep -c '^\[ASSIGN\] spec round=' "$JOURNAL" 2>/dev/null | head -1)
  ROUND="${ROUND:-0}"
  # Product is the role that actually converses with a human, so it gets more
  # room than the two rounds it had. Still a BOUND: bounding ROUNDS rather
  # than questions is what stops dribbled batches, and an unbounded
  # conversation is how a story never reaches anybody.
  MAX_ROUNDS="${MAX_SPEC_ROUNDS:-4}"
  if [ "$ROUND" -ge "$MAX_ROUNDS" ]; then
    record "[ASK] product has asked $ROUND rounds of questions and is still not clear — decide this one by hand"
    notify waiting "$STORY: $ROUND rounds of questions and still not clear — needs you"
    echo "$STORY: round cap ($MAX_ROUNDS) reached"; exit 4
  fi

  # Everything already settled, so round 2 can see what round 1 was told and
  # must justify any new question against it.
  PRIOR=""
  if [ -f "answers/$STORY.md" ]; then
    PRIOR="You already asked, and were told this. A new question is allowed ONLY if
one of these answers opened it, and you must say which. Do not re-ask what is
settled here.

$(readcap "answers/$STORY.md")"
  fi

  # A narrower grant than the drafting round: it may read anything and write
  # NOTHING. The questions reach the journal through this script, not through
  # the model's own file writes, so there is no path by which this round can
  # leave a requirement behind.
  # THE WEB IS GRANTED HERE AND NOWHERE ELSE.
  #
  # This round writes nothing — every Edit and Write is denied below — and its
  # only output is questions. That is the one place reading the web is safe: a
  # page can tell product that caches usually carry a TTL, which is a reason to
  # ASK what the TTL should be. It cannot tell product what THIS person wants,
  # and a requirement sourced from a web page is invented exactly as surely as
  # one sourced from a guess. The drafting round below therefore has no web
  # access and must never get any: by then product is writing requirements.
  #
  # curl/wget/nc stay denied even here. WebSearch and WebFetch show up in the
  # transcript and the role prompt demands a citation; a shell fetch is neither,
  # and would be a way to read the web without saying so.
  ISETTINGS="spec/product-intake-settings.json"
  cat > "$ISETTINGS" <<JSON
{
  "permissions": {
    "allow": [
      "Read", "Glob", "Grep", "TodoWrite",
      "Bash(git log:*)", "Bash(git show:*)", "Bash(git diff:*)", "Bash(git grep:*)",
      "Bash(ls:*)", "Bash(find:*)",
        "WebSearch", "WebFetch"
    ],
    "deny": [
      "Edit", "Write", "MultiEdit", "NotebookEdit",
      "Bash(git commit:*)", "Bash(git push:*)",
        "Bash(curl:*)", "Bash(wget:*)", "Bash(nc:*)"
    ]
  }
}
JSON

  record "[ASSIGN] spec round=$((ROUND + 1)) :: product is hardening the ask"
  out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$ISETTINGS" \
    "$(cat .agents/roles/product-intake.md)

Story slug: $STORY
This is round $((ROUND + 1)) of at most $MAX_ROUNDS.

What was asked for, in the person's own words:

$(cat "$INBOX")

$PRIOR

Requirements that already exist, in full — so you can spot a contradiction or a
duplicate. Do not renumber or restate them:

$(for f in requirements/*.md; do [ -f "$f" ] && printf '\n===== %s =====\n%s\n' "$f" "$(cat "$f")"; done)

What is already built, for finding questions and NEVER for answering them:

$(ls -1 src/**/*.py src/*.py 2>/dev/null | head -40)
$(ls -1 knowledge/**/*.md 2>/dev/null | head -20)

Output ONLY question blocks in the documented three-line shape, or the single
[READY] line if there is genuinely nothing to ask. Write no files." \
    --output-format json < /dev/null 2>>"$LOG")
  rc=$?
  printf '%s' "$out" | record_spend "$JOURNAL" product || true
  if [ "$rc" -ne 0 ]; then
    { printf '\n--- product --interrogate exited %s ---\n' "$rc"
      printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    # The guard runs BEFORE the [STOP] is written.
    #
    # Recorded first, the journal said both "the round stopped" and "retrying at
    # 09:12" about the same run -- contradictory state on a board that reads
    # these markers to decide whether anything is wrong. A [STOP] means a
    # failure somebody may need to look at; an exhausted quota is not one.
    if _cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
      park_retry_now "$JOURNAL" "product-$STORY" "${_cls%% *}" "${_cls##* }"
    fi
    record "[STOP] product exited $rc during interrogation — see $LOG"
    notify failed "$STORY: product exited $rc while hardening the ask"; exit 1
  fi

  # The model's reply is the questions. Lift the signal lines out of it and
  # into the journal ourselves: a question that reached only stdout is a
  # question nobody sees, which is the single failure this factory keeps
  # re-learning.
  TEXT="$(printf '%s' "$out" | python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    d = json.loads(raw)
except Exception:
    print(raw); raise SystemExit
print(d.get("result") or d.get("text") or raw)
')"
  printf '%s\n' "$TEXT" >> "$LOG"

  ASKED=$(printf '%s\n' "$TEXT" | grep -cE '^[[:space:]]*\[CLARIFY\]' | head -1)
  ASKED="${ASKED:-0}"
  if [ "$ASKED" -eq 0 ]; then
    # A here-string, not a pipe. `printf | grep -q` under pipefail returns 141
    # once the text is large enough to still be writing when grep -q exits on
    # its first match, so the condition reads as NO MATCH on matching text --
    # demonstrated at rc=141 on a 34 KB input. Here that would discard a
    # [READY] the model really did write.
    if grep -qE '^[[:space:]]*\[READY\]' <<< "$TEXT"; then
      record "[READY] product :: nothing to ask — the ask is decidable as written"
      notify ready "$STORY: no questions — the ask is clear"
      echo "$STORY: no questions"; exit 0
    fi
    record "[STOP] product asked nothing and did not say the ask was clear — see $LOG"
    notify failed "$STORY: interrogation produced no verdict"; exit 1
  fi

  # Keep the blocks whole: prose, then [CLARIFY], then [ASK]. The board reads
  # the prose above a signal as its detail and the [ASK] below it as the
  # human-facing line, so the order is load-bearing, not cosmetic.
  printf '%s\n' "$TEXT" \
    | sed -n '/^[[:space:]]*\[CLARIFY\]/,$p' \
    | grep -vE '^[[:space:]]*$' >> "$JOURNAL" || true
  if ! grep -qE '^[[:space:]]*\[CLARIFY\]' "$JOURNAL"; then
    printf '%s\n' "$TEXT" >> "$JOURNAL"
  fi
  chmod 0666 "$JOURNAL" 2>/dev/null || true

  notify waiting "$STORY: product has $ASKED question(s) for you"
  echo "$STORY: $ASKED question(s) raised — waiting on a human"
  exit 4
fi


# --- answering a question from the floor ----------------------------------
if [ "$MODE" = "--answer" ]; then
  [ -n "$CARD" ] || { echo "FAIL: --answer needs a card number" >&2; exit 1; }
  NUM="${CARD#CARD-}"; NUM="$(printf '%04d' "$((10#$NUM))")"
  THREAD="review/$NUM.md"
  [ -f "$THREAD" ] || { echo "FAIL: no $THREAD" >&2; exit 1; }
  Q="$(grep -E '^\[(CLARIFY|SCOPE)' "$THREAD" | tail -1)"
  [ -n "$Q" ] || { echo "no open question on $NUM"; exit 0; }

  # The hardening answers — product's whole reason for being in this chain.
  # Without them it reasoned from requirements/ alone, which is the same artefact
  # the tech lead already has, so it had nothing extra to decide with and
  # escalated. Task 0005's question reached a human asking whether to wait for a
  # dependency or ship a narrower check: exactly what the hardening conversation
  # settles, and product was never shown it.
  #
  # The story comes from the task brief, because a task knows its story and a
  # question does not.
  _brief="$(find tasks -name "$NUM-*.md" -print -quit 2>/dev/null)"
  _story="$(sed -n 's/^story: *//p' "$_brief" 2>/dev/null | head -1)"
  HARDENING="(this story was never hardened — no answers were recorded)"
  if [ -n "$_story" ] && [ -f "answers/$_story.md" ]; then
    HARDENING="$(readcap "answers/$_story.md")"
  elif [ -n "$_story" ] && [ -f "review/product-$_story.md" ]; then
    # Raised and unanswered. Say so rather than showing nothing: "nobody
    # answered these" is itself information about whether escalating is fair.
    HARDENING="This story's questions were raised and NOT answered:
$(grep -E '^\[ASK\]' "review/product-$_story.md" 2>/dev/null | head -12)"
  fi

  record "[ASSIGN] spec cycle=0 :: product is looking at the question"
  out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
    "$(cat .agents/roles/product.md)

A question was raised on card $NUM. Answer it if you can; escalate if you
cannot. Answering means writing answers/CARD-$NUM.md.

The question:
$Q

The whole thread: $THREAD
The story's requirements are in requirements/.

WHAT YOU WERE TOLD WHEN THIS STORY WAS HARDENED, in the person's own words.
This is the thing you have that nobody below you has. The tech lead can read
the code and the criteria, and did, and still could not settle this. If the
answer exists anywhere short of asking again, it is here. Read it before
deciding you must escalate.

$HARDENING

Decide which of these it is, and say which in your reply:
  ANSWERED   — you wrote answers/CARD-$NUM.md and the work can continue
  UNMERGED   — the code it needs exists but is not on that branch; a human
               must merge it. You cannot fix this and must not pretend to.
  ESCALATE   — only the person who wants this feature can settle it. End with
               one [ASK] line stating the choice in plain language." \
    --output-format json < /dev/null 2>>"$LOG")
  rc=$?
  printf '%s' "$out" | record_spend "$JOURNAL" product || true
  if [ "$rc" -ne 0 ]; then
    # Log $out before dying. RAG-4 took a forensic read of the CLI's own
    # session files to establish why a round ended, because the result JSON was
    # captured into a variable and thrown away.
    { printf '\n--- product exited %s on card %s ---\n' "$rc" "$NUM"
      printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    # The guard runs BEFORE the [STOP] is written.
    #
    # Recorded first, the journal said both "the round stopped" and "retrying at
    # 09:12" about the same run -- contradictory state on a board that reads
    # these markers to decide whether anything is wrong. A [STOP] means a
    # failure somebody may need to look at; an exhausted quota is not one.
    if _cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
      park_retry_now "$JOURNAL" "product-$STORY" "${_cls%% *}" "${_cls##* }"
    fi
    record "[STOP] product exited $rc on card $NUM — see $LOG"
    notify failed "product could not answer $NUM"; exit 1
  fi

  if [ -f "answers/CARD-$NUM.md" ]; then
    record "[ANSWER] cycle=0 :: product answered; see answers/CARD-$NUM.md"
    notify pr "product answered card $NUM"
    echo "$NUM: answered by product"; exit 0
  fi
  record "[ASSIGN] human cycle=0 :: product could not answer this one"
  notify waiting "card $NUM needs you — product could not settle it"
  echo "$NUM: escalated to the human"; exit 4
fi

# --- answering the QA lead ------------------------------------------------
# The loop's missing link. qa-lead ends with "back to product" and, until this
# existed, nothing took it back: the story sat judged-and-not-ready while both
# dispatchers considered it attempted.
#
# ONE revision. Product fixes what the original ask already settles and
# escalates the rest. A second round would be two agents negotiating over a
# requirement, which is the loop this design refuses to build.
if [ "$MODE" = "--revise" ]; then
  FINDINGS="review/design-$STORY.md"
  [ -f "$FINDINGS" ] || { echo "FAIL: no $FINDINGS to revise against" >&2; exit 1; }

  # Answer THIS round's findings, not every round's.
  #
  # review/design-<story>.md is a journal: qa-lead appends its whole draft each
  # round and never rewrites. Reading all of it meant product was handed every
  # finding ever raised on the story, including the ones it had already settled,
  # and it spent rounds re-answering them. On the telemetry story that was 229
  # findings and 65 KB of prompt, which is most of the reason the loop felt like
  # it was going in circles.
  #
  # Worse, the P1 gate counted the same history. Telemetry's CURRENT round has 9
  # P1 findings; the accumulated file has 50, because a P1 that qa-lead later
  # lowered to P3 is still sitting there as a P1 line. So "a grade only ever
  # falls" was being undone at the point of reading: the lowered grades were
  # invisible and product escalated against the original ones.
  #
  # spec/design-<story>.md is the draft qa-lead truncates at the start of every
  # run, so between runs it holds exactly the latest round. That is the right
  # input for both the prompt and the counts. The accumulated journal stays on
  # disk and is still what a person reads for the history.
  CURFIND="spec/design-$STORY.md"
  if [ ! -s "$CURFIND" ]; then CURFIND="$FINDINGS"; fi

  # The round cap the owner asked for lives HERE, not only in --interrogate.
  # This is the loop that actually spins: qa-lead refuses, product revises,
  # qa-lead refuses again. The cap above bounds the opening conversation with
  # the owner; it reads a marker that only the interrogate path writes, so it
  # never saw this loop at all. The stamp here was the constant `cycle=1`, so
  # there was nothing to count even if something had looked. Two stories reached
  # sixteen verdicts without the bound once firing.
  #
  # Counted SINCE the last [ANSWER], because that is the bound that was asked
  # for: exhaust it between yourselves within three rounds, then come to me.
  # An answer from the owner is new information and earns a fresh three —
  # otherwise the first answer would arrive into an already-spent budget and be
  # re-escalated unread.
  CYCLE=$(awk '/^\[ANSWER/{n=0} /^\[ASSIGN\] spec cycle=/{n++} END{print n+0}' \
          "$JOURNAL" 2>/dev/null); CYCLE="${CYCLE:-0}"
  MAX_ROUNDS="${MAX_SPEC_ROUNDS:-3}"

  # Already spent, and qa-lead is still refusing. Escalate without spawning a
  # model: a fourth round has nothing new to work from and would only restate
  # round three.
  if [ "$CYCLE" -ge "$MAX_ROUNDS" ]; then
    _open=$(grep -cE '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE)' "$CURFIND" 2>/dev/null)
    _p1=$(grep -cE '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):P1:' "$CURFIND" 2>/dev/null)
    _p1="${_p1:-0}"
    # The same rule the escalation gate below applies, applied here too. The cap
    # used to escalate whatever was left regardless of grade, which is how a
    # story could reach the owner carrying eighteen findings and not one of them
    # answerable by a person. Spending the rounds does not turn a P3 into a
    # decision somebody else can make.
    #
    # qa-lead passes a story at the cap when nothing is P1, so reaching here
    # with no P1 means the two halves disagree. Record what is open and hand it
    # back; the next judgement is the one that resolves it.
    if [ "$_p1" -eq 0 ]; then
      record "[NOTE] $STORY :: $CYCLE rounds spent and ${_open:-0} finding(s) open, none graded P1 — not escalating; nothing here is a person's to decide"
      record "[READY] $STORY :: round cap reached with no P1 open"
      notify pr "$STORY: round cap reached, nothing graded P1 — decided rather than escalated"
      echo "$STORY: round cap reached, no P1 open"; exit 0
    fi
    record "[ASK] product and the QA lead spent $CYCLE rounds on $STORY and $_p1 finding(s) are graded P1 — these need you (${_open:-?} open in total)"
    notify waiting "$STORY: $MAX_ROUNDS rounds between product and QA lead, $_p1 P1 finding(s) still open — needs you"
    echo "$STORY: spec round cap ($MAX_ROUNDS) reached with $_p1 P1 open"; exit 4
  fi

  ROUND_NO=$((CYCLE + 1))
  LAST_ROUND=no
  [ "$ROUND_NO" -ge "$MAX_ROUNDS" ] && LAST_ROUND=yes

  # Counted BEFORE the model runs, to shape the prompt, and again after it
  # replies, to gate the escalation. Two reads of the same file rather than one
  # carried in a variable: the model may not edit $FINDINGS (the deny list stops
  # it) but qa-lead can rewrite it between the two points, and the gate must
  # judge what is open when it fires.
  P1_NOW=$(grep -cE '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):P1:' "$CURFIND" 2>/dev/null)
  P1_NOW="${P1_NOW:-0}"

  # What the round is told about its own position. On the last round the
  # instruction changes from "answer what you can" to "settle it or name it":
  # a finding carried forward unsettled on round three becomes the owner's, and
  # everything else must be decided and recorded as an assumption.
  if [ "$LAST_ROUND" = yes ]; then
    ROUND_NOTE="This is round $ROUND_NO of $MAX_ROUNDS — the LAST one. There is no round
$((ROUND_NO + 1)). Every finding still open after this reply either became a recorded
assumption or goes to the person, and anything you leave vague goes to the
person by default.

So: settle every P2 and P3 finding yourself, as an assumption, tagged
[ASSUME:P<n>:REQ-###] in STATUS.md. Carry forward as [ASK] ONLY the findings a
person genuinely has to answer — the ones where two different answers would
look different to whoever uses this product. Put all of them in this one reply.
Do not save one for later; there is no later."
  else
    ROUND_NOTE="This is round $ROUND_NO of $MAX_ROUNDS. Answer EVERY finding below in this
reply — the ones you fix and the ones you decide. A finding you neither fix nor
decide comes straight back next round, and you will have one fewer round to
spend on it."
  fi

  # Say the mechanical rule out loud. The gate below enforces it either way,
  # but a round spent writing an escalation that is then refused is a round
  # gone, and rounds are the scarce thing.
  if [ "$P1_NOW" -eq 0 ]; then
    ROUND_NOTE="$ROUND_NOTE

The QA lead raised NO P1 finding on this story. P1 is the only grade that means
a person has to decide, and it assigns the grades. So there is nothing here to
escalate: every finding below is yours to settle, and an [ASK] in your reply
will be refused and recorded as a decision you failed to make. Decide them."
  fi

  record "[ASSIGN] spec cycle=$ROUND_NO :: product is answering the QA lead (round $ROUND_NO/$MAX_ROUNDS)"

  out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
    "$(cat .agents/roles/product.md)

$ROUND_NOTE

The QA lead judged requirements/$STORY.md and refused it. Its findings:

$(grep -E '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE|ASK)' "$CURFIND" | sed 's/^[[:space:]]*//')

What the person actually asked for, in their own words:

$(cat "inbox/$STORY.md" 2>/dev/null || echo '(no inbox file — this story was written by hand)')

$(if [ -s "answers/$STORY.md" ]; then printf '%s\n\n%s\n' \
    'The person has ALREADY answered these. They are settled — treat them as part
of the ask, do not ask any of them again, and if a finding below is answered
here then say so and fix the requirement to match:' \
    "$(readcap "answers/$STORY.md")"; fi)

$(if [ -f "$JOURNAL" ] && [ "$(grep -c '^\[ASK\]' "$JOURNAL")" -gt 0 ]; then
    printf '%s\n\n%s\n' \
    'QUESTIONS YOU HAVE ALREADY PUT TO THIS PERSON. You could not see these
before, which is why one gap was put to them three times across three rounds
while they experienced it as the story being stuck in the same place.

If anything you are about to ask is one of these again, you must say so in that
exact question: name the answer above that you expected to settle it, and say
in one sentence why it does not. For example -- you capped the history at 72
hours, which tells me how far back to read but not how to attribute a session
that was already running when the window opened -- is a question a person can
answer. The same sentence a third time with no acknowledgement is not.

(No quotation marks in that example, deliberately. This whole prompt is one
single-quoted shell string and a stray quote closes it early: unescaped prose
quotes once split the QA prompt into eight separate arguments and bash executed
the rest of the role description as commands. demo/t/s34 fails the build on it,
and it just caught this very block.)

And if one of these IS in fact settled by an answer above, do not ask it again
at all — fix the requirement and say which answer settled it.' \
    "$(grep '^\[ASK\]' "$JOURNAL" | tail -12 | cut -c1-400)"; fi)

Fix ONLY what the ask already settles. A criterion the ask implies and the
requirement forgot — say, the breakdown surviving a reopen when the totals
already have that criterion — is yours to add.

A finding that turns on something the person never said is NOT yours. Do not
pick the likely reading. Leave the requirement as it is and carry that finding
forward as an [ASK] line at the end of your reply, in plain language.

You may edit requirements/$STORY.md and the tasks. You may not edit
$FINDINGS — that is the QA lead's." \
    --output-format json < /dev/null 2>>"$LOG")
  rc=$?
  printf '%s' "$out" | record_spend "$JOURNAL" product || true
  if [ "$rc" -ne 0 ]; then
    { printf '\n--- product exited %s revising ---\n' "$rc"
      printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    # The guard runs BEFORE the [STOP] is written.
    #
    # Recorded first, the journal said both "the round stopped" and "retrying at
    # 09:12" about the same run -- contradictory state on a board that reads
    # these markers to decide whether anything is wrong. A [STOP] means a
    # failure somebody may need to look at; an exhausted quota is not one.
    if _cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
      park_retry_now "$JOURNAL" "product-$STORY" "${_cls%% *}" "${_cls##* }"
    fi
    record "[STOP] product exited $rc revising — see $LOG"
    notify failed "$STORY: product could not revise"; exit 1
  fi

  if ! ./scripts/check-intake.sh "$STORY" >> "$LOG" 2>&1; then
    record "[INCOMPLETE:$STORY] the revision is not well-formed"
    notify failed "$STORY: product's revision fails check-intake"; exit 1
  fi

  # Every question, each its own journal entry. One entry per line is what makes
  # them answerable one at a time; a single entry holding seven questions is the
  # thing the owner could not read.
  ASKLINES="$(ask_line <<< "$out")"
  ASKLINE="$(printf '%s' "$ASKLINES" | head -1)"
  ASKCOUNT="$(printf '%s' "$ASKLINES" | grep -c '^\[ASK\]')"

  # An escalation needs a P1 finding to escalate.
  #
  # This is the middle ground. Grading alone did not stop the loop ending on a
  # person's desk: the receiver story carried NINETEEN requirements, ZERO P1
  # findings, and still parked on [ASSIGN] human — its own [ASK] text saying the
  # question "was already settled by your own answer". Forty-four of this
  # project's fifty requirements had no human-grade question and all fifty were
  # waiting. A bound that ends in "ask the owner" is still a loop that only the
  # owner can end.
  #
  # The grades are what make this safe rather than a shortcut past invariant 4.
  # P2 means the ask already implies the answer and it merely is not written
  # down; P3 means both readings are indistinguishable from outside the product.
  # Neither is a requirement question a person must settle — that is what P1
  # MEANS, and qa-lead assigns it. So if qa-lead raised no P1, there is nothing
  # here for a person, and product deciding it and recording an assumption is
  # the job rather than an evasion of it. The owner overturns any assumption on
  # the board; an unrecorded guess is what invariant 4 exists to prevent, and
  # an [ASSUME] line is the opposite of unrecorded.
  P1_OPEN=$(grep -cE '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):P1:' "$CURFIND" 2>/dev/null)
  P1_OPEN="${P1_OPEN:-0}"
  if [ -n "$ASKLINE" ] && [ "$P1_OPEN" -eq 0 ]; then
    # One tagged assumption per REQUIREMENT, not one per story. The REQ-ID is
    # the whole point of the tag: check-handover's H13 refuses an untagged
    # assumption because it "cannot be tracked as a merge blocker", and an
    # assumption keyed to a story slug is untrackable in exactly that way —
    # nothing can later ask which requirement this decision was about.
    #
    # The grade is carried over from qa-lead's own finding rather than assumed
    # to be P2. qa-lead graded it; product recording a different number would
    # be re-grading its own work, which is what invariant 2 is about.
    grep -oE '\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE):P[0-9]+:i[0-9]+:REQ-[0-9]+\]' "$CURFIND" 2>/dev/null |
      sed -E 's/^\[[A-Z]+:(P[0-9]+):i[0-9]+:(REQ-[0-9]+)\]/\1 \2/' | sort -u |
      while read -r _p _req; do
        [ -n "${_req:-}" ] || continue
        record "[ASSUME:$_p:$_req] product decided this rather than asking — the QA lead graded it $_p, which is not a question for a person"
      done
    # Keep the refused question itself. It is product's reasoning, and if the
    # owner later disagrees with an assumption this is the text that explains
    # what product thought it needed. Recorded as a NOTE, which is not a kind
    # that waits for anybody.
    record "[NOTE] $STORY :: escalation refused, no P1 open. Product had written: $ASKLINE"
    record "[READY] $STORY revised (escalation refused: nothing here is P1)"
    notify pr "$STORY: product decided it rather than asking — no P1 was open"
    echo "$STORY: revised; escalation refused, no P1 open"; exit 0
  fi

  if [ -n "$ASKLINE" ]; then
    while IFS= read -r _q; do
      [ -n "$_q" ] && record "$_q"
    done <<< "$ASKLINES"
    record "[ASSIGN] human cycle=0 :: product revised what it could; the rest needs you"
    notify waiting "$STORY: ${ASKCOUNT:-1} question(s) need you. First: $ASKLINE"
    echo "$STORY: revised, and some of it needs you"; exit 4
  fi
  record "[READY] $STORY revised"
  notify pr "$STORY: product answered the QA lead"
  echo "$STORY: revised"; exit 0
fi

# --- writing the story ----------------------------------------------------
INBOX="inbox/$STORY.md"
[ -f "$INBOX" ] || { echo "FAIL: no $INBOX — nothing has been asked for" >&2; exit 1; }

# Drafting is the SECOND half of the spec stage. The first half asked the
# questions; refusing to draft while one is open is what makes the order mean
# anything. Without this the dispatcher's ordering is the only guard, and a
# hand-run ./product.sh would walk straight past it.
if [ -f "$JOURNAL" ]; then
  # Count, do not read the last line. Product raises everything in one round,
  # so several questions are normally open at once and one [ANSWER] settles
  # exactly one of them. Reading the last mark let the first answer unblock
  # drafting while the rest were still unanswered.
  _asked=$(grep -cE '^[[:space:]]*\[CLARIFY' "$JOURNAL" | head -1); _asked="${_asked:-0}"
  _ansd=$(grep -cE '^[[:space:]]*\[ANSWER'  "$JOURNAL" | head -1); _ansd="${_ansd:-0}"
  if [ "$_asked" -gt "$_ansd" ]; then
    echo "$STORY: $((_asked - _ansd)) open question(s) — answer them before drafting" >&2
    exit 4
  fi
fi

# What the person decided, so the draft is built on answers and not on the
# guesses the questions existed to prevent.
ANSWERS="(no questions were raised)"
[ -f "answers/$STORY.md" ] && ANSWERS="$(readcap "answers/$STORY.md")"

record "[ASSIGN] spec cycle=0 :: writing the story"
out=$(timeout "${MAX_SECONDS:-3600}" claude -p "${MODEL_ARGS[@]}" --settings "$SETTINGS" \
  "$(cat .agents/roles/product.md)

Story slug: $STORY
What was asked for, in the person's own words:

$(cat "$INBOX")

You already asked about this ask, and were told the following. These are
DECISIONS: build on them, and do not re-open or re-decide them. Anything they
do not cover is still a gap you must [ASK] about rather than fill.

$ANSWERS

Existing requirements, in full, so you do not renumber or contradict them:

$(for f in requirements/*.md; do [ -f "$f" ] && printf '\n===== %s =====\n%s\n' "$f" "$(cat "$f")"; done)

Write requirements/$STORY.md and the tasks under tasks/$STORY/.
Then run ./scripts/check-intake.sh $STORY and fix what it refuses.

ONE ASK MAY BE MORE THAN ONE STORY, and splitting it is yours to decide.
Write requirements/<other-slug>.md alongside this one, with its own tasks
under tasks/<other-slug>/, and run check-intake.sh on each. Split when a part
could ship on its own and be useful, or could be built by someone who never
read the rest — not merely because the ask is long. Four requirements that
must all land together are one story; a command and the web API that comes
later are two.

Where one story needs another, say so in the dependent one's frontmatter:

    depends: [the-other-story-slug]

That line is enforced, not decoration — a story cannot land on the trunk until
every story it names is already there. Point it at what it genuinely needs to
build against, never at what merely came first. A cycle will deadlock both.

$STORY is the slug the person asked under, so it is the one that must exist;
anything you split off is additional, never a replacement.

If the ask is incomplete, do NOT fill the gap. Write what you were told, and
end your reply with one [ASK] line naming the choice in plain language." \
  --output-format json < /dev/null 2>>"$LOG")
rc=$?
printf '%s' "$out" | record_spend "$JOURNAL" product || true
if [ "$rc" -ne 0 ]; then
  { printf '\n--- product exited %s ---\n' "$rc"
    printf '%s\n' "$out" | head -c 2000; } >> "$LOG"
    # The guard runs BEFORE the [STOP] is written.
    #
    # Recorded first, the journal said both "the round stopped" and "retrying at
    # 09:12" about the same run -- contradictory state on a board that reads
    # these markers to decide whether anything is wrong. A [STOP] means a
    # failure somebody may need to look at; an exhausted quota is not one.
    if _cls="$(printf '%s' "$out" | classify_failure "$(date -u +%s)")"; then
      park_retry_now "$JOURNAL" "product-$STORY" "${_cls%% *}" "${_cls##* }"
    fi
  record "[STOP] product exited $rc — see $LOG"
    notify failed "$STORY: product exited $rc"; exit 1
fi

if ! ./scripts/check-intake.sh "$STORY" >> "$LOG" 2>&1; then
  record "[INCOMPLETE:$STORY] product wrote a story check-intake.sh refuses"
  notify failed "$STORY: the story product wrote is not well-formed — see $LOG"
  echo "$STORY: check-intake.sh refuses what product wrote"; exit 1
fi

# An escalation reaching no further than the story text is an escalation
# nobody sees. product wrote "that is the escalation at the end of this file"
# and the journal said [READY] — so the board showed a story ready for work
# while product was waiting on a human nobody had told.
#
# The agent's own reply is the source: it was told to end with [ASK] when the
# ask is incomplete, so that is what is looked for.
ASKLINE="$(ask_line <<< "$out")"
if [ -z "$ASKLINE" ]; then
  ASKLINE="$(grep -hoE '^\[ASK\].*' "requirements/$STORY.md" 2>/dev/null | head -1)"
fi
if [ -n "$ASKLINE" ]; then
  record "$ASKLINE"
  record "[ASSIGN] human cycle=0 :: product needs a decision before this is ready"
  notify waiting "$STORY: $ASKLINE"
  echo "$STORY: written, but product needs a decision"
  echo "$ASKLINE"
  exit 4
fi

record "[READY] $STORY written and well-formed"
notify pr "$STORY: product has written the story"
echo "$STORY: written"
