#!/usr/bin/env bash
# ============================================================================
#  dispatch-spec.sh — the story roles, run as the user that owns their output.
#
#  Usage: dispatch-spec.sh [--once]
#
#  WHY A SECOND DISPATCHER
#  scripts/dispatch.sh runs as `delivery`, because the worker and QA write
#  src/ and tests/, which delivery owns. product and qa-lead write
#  requirements/ and tasks/, which belong to `product` — and delivery cannot
#  write there, cannot sudo to product, and is not in its group. The first time
#  product was run from the worker's dispatcher it wrote nothing at all, three
#  times in a row, because every Write was refused by the filesystem and
#  check-intake.sh then correctly reported a story that did not exist.
#
#  So each role runs as the user that owns what it produces. That is the same
#  rule the rest of the factory already follows; it just had no second runner.
#
#  ONE ATTEMPT PER THING. A role that fails is not retried in a loop — the
#  first version had no limit and product was re-run every five minutes
#  producing nothing. A failure is recorded and left for a human.
# ============================================================================
set -uo pipefail

ROOT="${FACTORY_PROJECTS:-/home/product/.factory/projects}"
# ---- lane cooldown ------------------------------------------------------
#
# When an account is out of quota NOTHING in its lane can run, so the lane waits
# instead of asking once per sweep. The stamp is written by the role scripts via
# lib/retry.sh (maybe_park_retry -> exit 75) and by this loop when it sees a 75.
#
# Read, never sourced: this file is product's and this loop may be delivery.
# A missing or malformed stamp reads as CLEAR, because a lane that cannot parse
# its own stamp must keep working rather than stop forever.
lane_cooling() {                    # lane_cooling <repo> -> secs left on stdout
  local f="$1/spec/.lane-retry-after" at now
  [ -f "$f" ] || return 1
  at="$(cut -d" " -f1 "$f" 2>/dev/null)"
  case "$at" in ""|*[!0-9]*) return 1 ;; esac
  now="$(date -u +%s)"
  if [ "$now" -ge "$at" ]; then rm -f "$f" 2>/dev/null; return 1; fi
  printf "%s" $(( at - now ))
}
lane_cool() {                       # lane_cool <repo> <secs> <reason>
  mkdir -p "$1/spec" 2>/dev/null || true
  printf '%s %s\n' "$(( $(date -u +%s) + $2 ))" "${3:-exhausted}" \
    > "$1/spec/.lane-retry-after" 2>/dev/null || true
  chmod 0666 "$1/spec/.lane-retry-after" 2>/dev/null || true
}

EVERY="${DISPATCH_INTERVAL:-20}"
ONCE=0
[ "${1:-}" = "--once" ] && ONCE=1

log() { printf '%s  %s\n' "$(date -u +%H:%M:%S)" "$*"; }

# Is a role running in a project THIS dispatcher owns? `pgrep` is system-wide,
# so the bare form reported "busy" because an agent was running under some
# OTHER projects root — which is every machine-test fixture's root while the
# real factory is working. The suites then watched a dispatcher that never
# swept, and failed on the one thing they could not see it do. Flaky by the
# clock: green whenever nothing real was running, red whenever something was.
#
# The guard's actual intent is one agent per role per checkout, because they
# share a worktree. A role under a different root shares nothing with us.
busy() {
  local pid cwd
  for pid in $(pgrep -f '^(/usr/bin/)?(ba)?sh \./(product|qa-lead)\.sh ' 2>/dev/null); do
    cwd="$(readlink -f "/proc/$pid/cwd" 2>/dev/null)" || continue
    case "$cwd/" in "$ROOT"/*) return 0 ;; esac
  done
  return 1
}

# Something already tried and failed is not tried again until a human has
# looked. The marker is a file, so it survives a restart and a human can clear
# it by deleting it — which is also how they say "try again".
#: Has this story been handed to a person who has not answered yet?
#:
#: The work lane has answered_since() for exactly this and the spec lane had
#: nothing, so a story could be revised and escalated repeatedly while the
#: owner's answer to the FIRST escalation was still outstanding -- two
#: identical questions reached them for one unanswered decision.
#:
#: The journal is append-only, so the last of the two marks wins: an
#: [ASSIGN] human after the last [ANSWER] means it is still theirs.
waiting_on_owner() {                # waiting_on_owner <repo> <story-slug>
  local j="$1/review/product-$2.md" last
  [ -f "$j" ] || return 1
  last="$(grep -oE '^\[(ANSWER|ASSIGN\] human)' "$j" 2>/dev/null | tail -1)"
  [ "$last" = "[ASSIGN] human" ]
}
#: The marker must carry the STATE it was tried against, not just the step and
#: the story. Keyed on kind+slug alone it says "this step has happened once,
#: ever" -- so the first revise retires the story from revising and the first
#: judgement retires it from being judged. All three stories on llm-cost-tracker
#: carried both markers and the spec lane had quietly finished with every one of
#: them: it swept every twenty seconds for two hours and did nothing, because
#: there was nothing left it considered eligible. Nothing was broken and nothing
#: was logged, which is why it went unnoticed.
#:
#: Hashing the inputs makes the marker mean what the comment above always
#: claimed: do not repeat a step against state that has not changed. A failure
#: still does not retry -- a failed run leaves its inputs untouched, so the hash
#: matches and the marker holds. But when qa-lead writes new findings, revising
#: becomes eligible again; when product rewrites the requirements, judging does.
#: That is a loop that advances on its own, bounded by MAX_SPEC_ROUNDS, instead
#: of one that stops dead and waits to be noticed.
#:
#: The work lane's merge marker is keyed to the branch tip for exactly this
#: reason. This one was left stateless.
state_key() {                       # state_key <file>... -> short hash
  # A missing file hashes as its absence, which is itself a state worth keying
  # on: a story with no findings yet is not the same state as one whose findings
  # have just been rewritten.
  local f
  { for f in "$@"; do
      if [ -f "$f" ]; then cat "$f"; else printf 'ABSENT:%s' "$f"; fi
      printf '\0'
    done; } | sha1sum | cut -c1-12
}
#: Clearing a marker by name stopped working when the name gained a state hash.
#: Three places delete a marker deliberately, to say "this step may run again" --
#: and after the keying change they were deleting a filename that no longer
#: exists, silently. A step re-enabled by a delete that matches nothing is not
#: re-enabled; it is the stall this change was made to fix, one level down.
untried() {                         # untried <repo> <kind> <slug>
  rm -f "$1/spec/.tried-$2-$3" 2>/dev/null
  find "$1/spec" -maxdepth 1 -name ".tried-$2-$3-*" -delete 2>/dev/null
}
tried() {                           # tried <repo> <kind> <slug> [state-file...]
  local repo="$1" kind="$2" slug="$3"; shift 3
  local key="" m
  [ "$#" -gt 0 ] && key="-$(state_key "$@")"
  m="$repo/spec/.tried-$kind-$slug$key"
  [ -f "$m" ] && return 0
  mkdir -p "$repo/spec" 2>/dev/null
  # Drop this step's markers for OTHER states. Without this the directory grows
  # one file per round forever, and a step oscillating between two states would
  # find both already marked and stall exactly as before.
  if [ -n "$key" ]; then
    find "$repo/spec" -maxdepth 1 -name ".tried-$kind-$slug-*" -delete 2>/dev/null
  fi
  : > "$m"
  return 1
}

sweep_one() {                       # sweep_one <repo> -> 0 if it ran something
  local repo="$1" f slug num last

  # 1. an ask nobody has interrogated yet — question BEFORE writing
  #
  # This runs ahead of drafting on purpose. Product used to write the story in
  # one shot and append an [ASK] if the ask had been thin, which meant the
  # guess was already on disk by the time anyone was asked about it.
  for f in "$repo"/inbox/*.md; do
    [ -f "$f" ] || continue
    slug="$(basename "$f" .md)"
    [ -f "$repo/requirements/$slug.md" ] && continue
    # "Already asked" has to mean questions were ASKED, not that a process ran.
    # A journal carrying neither a [CLARIFY] nor a [READY] is the wreckage of a
    # run that died, and the one that killed this lane was an API 429 — "you
    # have hit your session limit". product exited 1 a second after starting,
    # having written its [ASSIGN] and a [STOP] and nothing else. From then on
    # step 1 read that journal as "already asked" and step 2 read it as
    # "unreadable", so the ask was stuck between the two. The limit lifted
    # forty minutes later and nothing moved for the rest of the night.
    if [ -f "$repo/review/product-$slug.md" ]; then
      grep -qE '^[[:space:]]*\[(CLARIFY|READY)' "$repo/review/product-$slug.md" && continue
      log "$slug: the last interrogation left no questions — asking again"
      rm -f "$repo/review/product-$slug.md" "$repo/spec/.tried-harden-$slug"
    fi
    tried "$repo" harden "$slug" && continue
    log "$slug: product is hardening the ask"
    ( cd "$repo" && ./product.sh "$slug" --interrogate ) 2>&1 | sed "s/^/  [harden $slug] /"
    rc=${PIPESTATUS[0]}
    # Exhaustion pauses the lane. See lane_cool above: the role has already
    # recorded its own [RETRY-AFTER], and nothing else in this lane can run on
    # an account with no quota left.
    if [ "$rc" = 75 ]; then
      lane_cool "$repo" "${LANE_COOLDOWN_SECONDS:-3600}" exhausted
      log "account exhausted — pausing this lane for ${LANE_COOLDOWN_SECONDS:-3600}s; nothing is lost and nobody is needed"
      return 0
    fi
    # A run that failed did not happen. Keeping the marker means a rate limit,
    # a dropped connection or a restart stops that ask for good — silently,
    # because nothing is running and nothing is written down.
    # Exit 4 is NOT a failure: product asked its questions and is waiting on a
    # person. Clearing the marker on 4 re-runs the interrogation on the next
    # sweep, which re-asks and re-notifies -- the owner gets the same twelve
    # questions every few minutes until they answer. Observed live on
    # llm-cost-tracker the first time this path ever ran.
    #
    # The comment below is still right for a genuine failure, and that is the
    # distinction that was missing: a crash did not happen and must be retried;
    # a question DID happen and must not be asked twice.
    if [ "$rc" -eq 4 ]; then
      log "$slug: product is waiting on a human — the marker stays, so it will not re-ask"
    elif [ "$rc" -ne 0 ]; then
      # A run that failed did not happen. Keeping the marker means a rate limit,
      # a dropped connection or a restart stops that ask for good — silently,
      # because nothing is running and nothing is written down.
      log "$slug: interrogation exited $rc — it will be retried"
      rm -f "$repo/spec/.tried-harden-$slug"
    fi
    return 0
  done

  # 2. an ask that has been interrogated and settled — now write the story
  for f in "$repo"/inbox/*.md; do
    [ -f "$f" ] || continue
    slug="$(basename "$f" .md)"
    [ -f "$repo/requirements/$slug.md" ] && continue
    # Hardened? Either product had nothing to ask, or every question it raised
    # has been answered. An unanswered question means it is the human's turn,
    # not product's, so drafting must not start.
    if [ -f "$repo/review/product-$slug.md" ]; then
      j="$repo/review/product-$slug.md"
      # Count asked against answered. Several questions are open at once by
      # design, and one answer settles one question.
      a=$(grep -cE '^[[:space:]]*\[CLARIFY' "$j" | head -1); a="${a:-0}"
      b=$(grep -cE '^[[:space:]]*\[ANSWER'  "$j" | head -1); b="${b:-0}"
      [ "$a" -gt "$b" ] && continue                   # waiting on a human
      # An escalation, NOT any [ASK]. Every question product writes is the
      # documented block — [CLARIFY] for the technical scope and [ASK] for the
      # same question in plain language — so they pair one to one, and a bare
      # grep for [ASK] matched all of them and read the ask's own questions as
      # "escalated; a human decides". No story could leave hardening.
      #
      # An escalation ("asked N rounds and is still not clear", "sent it back N
      # times") is an [ASK] with no [CLARIFY] of its own, so it shows up as an
      # unpaired one. Counting says that; adjacency does not — product writes
      # the detail prose AFTER the pair as often as before it, and an earlier
      # fix here tested "is there a [CLARIFY] directly above" and wedged a
      # fully answered ask that was correctly paired 4 and 4.
      _asked=$(grep -cE '^[[:space:]]*\[CLARIFY' "$j"); _asked="${_asked:-0}"
      _plain=$(grep -cE '^[[:space:]]*\[ASK' "$j");     _plain="${_plain:-0}"
      if [ "$_plain" -gt "$_asked" ]; then
        continue                                      # escalated; a human decides
      fi
      grep -qE '^[[:space:]]*\[(CLARIFY|READY)' "$j" || continue  # unreadable
    else
      continue                           # not interrogated yet; step 1 owns it
    fi
    tried "$repo" ask "$slug" && continue
    log "$slug: product is writing the story"
    ( cd "$repo" && ./product.sh "$slug" ) 2>&1 | sed "s/^/  [product $slug] /"
    return 0
  done

  # 3. a question the floor raised that nobody has answered
  #
  # worker -> TECH LEAD -> product -> human, and the tech lead is the hop that
  # was missing. A worker's question is usually technical — which abstraction,
  # where does this belong, is this the right seam — and the tech lead can settle
  # those from the code and the criteria without spending product's context or a
  # human's attention. Only a question about what the product should DO goes up,
  # and only a business question reaches a person.
  #
  # Whose turn it is comes from arithmetic, not from a flag: how many questions
  # the thread carries, against how many the tech lead has ruled on. Reading the
  # last mark instead would give the tech lead one look per TASK rather than one
  # per question, so a worker that asked twice would be ignored the second
  # time — the same bug step 2 documents on its own counter.
  for f in "$repo"/review/[0-9]*.md; do
    [ -f "$f" ] || continue
    last="$(grep -oE '^\[(CLARIFY|SCOPE|ANSWER)' "$f" | tail -1)"
    case "$last" in "[CLARIFY"|"[SCOPE") ;; *) continue ;; esac
    num="$(basename "$f" .md)"

    asked=$(grep -cE '^[[:space:]]*\[(CLARIFY|SCOPE)' "$f" | head -1); asked="${asked:-0}"
    # The tech lead's verdicts live in their own journal and not in the task
    # thread: `[ANSWERED]` begins with `[ANSWER`, which is the prefix api.py
    # reads as "answered", so writing it into the thread would close the
    # question on the board on the tech lead's say-so.
    tl="$repo/review/techlead-answer-$num.md"
    ruled=0; verdict=""
    if [ -f "$tl" ]; then
      ruled=$(grep -cE '^[[:space:]]*\[(ANSWERED|ESCALATE:product)\]' "$tl" | head -1)
      ruled="${ruled:-0}"
      verdict="$(grep -oE '^[[:space:]]*\[(ANSWERED|ESCALATE:product)\]' "$tl" \
                 | tr -d '[:blank:]' | tail -1)"
    fi

    # How many times has the tech lead sent this up? The marker below is
    # keyed to THIS count, not to the question count, so each new escalation
    # buys exactly one product run and a re-ask does not buy another.
    esc=0
    if [ -f "$tl" ]; then
      esc=$(grep -cE '^[[:space:]]*\[ESCALATE:product\]' "$tl" | head -1)
      esc="${esc:-0}"
    fi

    # An escalation already issued outranks a backlog of unanswered questions,
    # and this ordering is the whole reason the product rung had never run.
    #
    # `ruled < asked` used to be tested first. The worker asks faster than the
    # tech lead rules -- 0015 reached asked=157, ruled=126 -- so that was
    # permanently true, this always went to the tech lead, and once the marker
    # for the current count was spent it `continue`d instead. The case below,
    # the only route to product, was unreachable. 123 [ESCALATE:product]
    # verdicts were recorded for one task and product was never once asked.
    #
    # Once the tech lead has said "this is product's to decide", asking the
    # tech lead again is exactly the loop that produced those 123 verdicts.
    if [ "$verdict" = '[ESCALATE:product]' ]; then
      tried "$repo" q "$num-esc$esc" && continue
      log "$num: the tech lead sent it up — product is looking at the question"
      # product.sh takes a STORY SLUG, not a task number. This call passed
      # "$num", so product was handed "0015" as the story it owns, found no
      # such story, wrote a zero-byte log, produced no answer and printed
      # nothing -- while the line above logged that product was looking at it.
      # Every other product.sh call here passes "$slug"; only this one did not,
      # and this is the path that had never once executed.
      #
      # tasks/<slug>/<num>-*.md is the authoritative mapping. If it cannot be
      # resolved, say so and stop rather than inventing a story name: product
      # being asked about a story that does not exist is exactly how this
      # failed without a sound.
      _pslug=""
      for _b in "$repo"/tasks/*/"$num"-*.md; do
        [ -f "$_b" ] || continue
        _pslug="$(basename "$(dirname "$_b")")"
        break
      done
      if [ -z "$_pslug" ]; then
        log "$num: no task brief under tasks/*/ — cannot tell which story it belongs to, so product cannot be asked"
        continue
      fi
      ( cd "$repo" && ./product.sh "$_pslug" --answer "$num" ) 2>&1 | sed "s/^/  [product $num] /"
      return 0
    fi

    if [ "$ruled" -lt "$asked" ]; then
      tried "$repo" q "$num-ask$asked" && continue
      log "$num: the tech lead is looking at the question"
      ( cd "$repo" && ./techlead.sh --answer "$num" ) 2>&1 | sed "s/^/  [techlead $num] /"
      return 0
    fi

    # [ANSWERED]: the worker has its answer in answers/CARD-<num>.md and
    # nothing is owed here. The thread still reads [CLARIFY] until the worker
    # resumes and clears it, which is the worker's job and not this loop's.
    continue
  done

  # 4. a story the QA lead refused, which product has not yet answered
  #
  # Before judging anything new: a story stuck between the two is the one
  # thing here that nobody else will move. qa-lead ends with "back to product"
  # and nothing took it back until this existed.
  for f in "$repo"/review/design-*.md; do
    [ -f "$f" ] || continue
    grep -qE '^[[:space:]]*\[READY\]' "$f" 2>/dev/null && continue
    grep -qE '^[[:space:]]*\[(AMBIGUOUS|INCOMPLETE|UNREACHABLE)' "$f" 2>/dev/null || continue
    slug="$(basename "$f" .md)"; slug="${slug#design-}"
    # Keyed to the findings being revised against: new findings from qa-lead
    # are a new state and earn another revise, within the round cap.
    tried "$repo" revise "$slug" "$repo/review/design-$slug.md" && continue
    # Already theirs. Revising again cannot change what only they can
    # decide, and each round sends the same question a second time.
    if waiting_on_owner "$repo" "$slug"; then continue; fi
    log "$slug: product is answering the QA lead"
    ( cd "$repo" && ./product.sh "$slug" --revise ) 2>&1 | sed "s/^/  [product $slug] /"
    # The verdict is stale the moment the requirement changes, so it goes —
    # and with it the marker that stopped qa-lead looking again.
    #
    # ...and this step's OWN marker, which is the asymmetry that stalled the
    # lane. It cleared qa-lead's and kept its own, so product got exactly one
    # revision ever: refuse, revise, refuse again, and then nothing — no log
    # line, no process, a story sitting dead on the board looking like a story
    # in progress. Two rounds is an ordinary spec conversation, not an error.
    #
    # This cannot spin: step 4 needs a design verdict carrying a refusal, and
    # the line below just deleted it, so nothing runs until qa-lead writes a
    # new one. The bound is product's own — it escalates to a human at
    # MAX_SPEC_ROUNDS rather than arguing with the QA lead forever.
    rm -f "$f"
    untried "$repo" design "$slug"; untried "$repo" revise "$slug"
    return 0
  done

  # 5. a story the QA lead passed, with criteria, that nobody has split
  #
  # After qa-lead and before any worker. One pass, no judge: the criteria make
  # the check arithmetic, so there is nothing here for a second model to argue
  # about. See techlead.sh's header for the measured reason.
  for f in "$repo"/review/criteria-*.md; do
    [ -f "$f" ] || continue
    slug="$(basename "$f" .md)"; slug="${slug#criteria-}"
    grep -qE '^[[:space:]]*\[READY\]' "$repo/review/design-$slug.md" 2>/dev/null || continue
    cap="$(sed -n 's/^MAX_CRITERIA_PER_TASK=//p' "$repo/factory.conf" 2>/dev/null | head -1)"
    ( cd "$repo" && python3 scripts/check-decomp.py "$slug" "${cap:-}" ) >/dev/null 2>&1 && continue
    tried "$repo" split "$slug" && continue
    # A split REPLACES the decomposition; it does not add to one. Product
    # drafts task files when it writes the story, the tech lead then writes its
    # own, and the drafts stayed behind carrying no criteria — so check-decomp
    # refused the result: "claims no criterion — a task needs a stated reason
    # to exist". The tech lead cannot clear them: it is granted Edit and Write
    # on tasks/ and no way to delete, by design, so it could only add to the
    # pile it was being refused for. The same is true on a re-split, where the
    # stale files are its own earlier attempt.
    # Set the old briefs ASIDE, do not delete them.
    #
    # The delete is necessary -- a split replaces a decomposition and the tech
    # lead has no delete permission, as the comment above explains -- but doing
    # it before the split succeeds means a failed split destroys the story's
    # decomposition. That happened: the tech lead could not even spawn (its
    # prompt exceeded MAX_ARG_STRLEN), and the twelve briefs were already gone.
    # The gate then reported twelve failures, "REQ-001 is claimed by no task --
    # it would ship with no acceptance test" and eleven more, every one of them
    # describing this delete rather than the actual fault. The real cause sat in
    # a log, one line, unread.
    #
    # A destructive step before a fallible one is a step that must be reversible.
    # They go to a stash, the stash is dropped only once the split is accepted,
    # and a failure puts them back exactly as they were -- so a refusal costs a
    # round and nothing else.
    _stash="$repo/spec/.split-stash-$slug"
    rm -rf "$_stash" 2>/dev/null; mkdir -p "$_stash" 2>/dev/null
    for _b in "$repo/tasks/$slug"/*.md; do
      [ -e "$_b" ] || continue
      mv -f "$_b" "$_stash/" 2>/dev/null
    done
    _stashed=$(find "$_stash" -maxdepth 1 -name '*.md' 2>/dev/null | wc -l)
    [ "${_stashed:-0}" -gt 0 ] && log "$slug: set $_stashed task brief(s) aside while the split runs"

    log "$slug: the tech lead is splitting the story"
    ( cd "$repo" && ./techlead.sh "$slug" ) 2>&1 | sed "s/^/  [techlead $slug] /"
    rc=${PIPESTATUS[0]}

    # Put them back ONLY IF THE SPLIT PRODUCED NOTHING.
    #
    # A split REPLACES a decomposition, so restoring the old drafts next to a new
    # one mixes two of them. That happened: the tech lead wrote a complete
    # 52-task decomposition for usage-analytics-api and then emitted [BLOCKED] to
    # flag two questions a human must settle — a non-zero exit that is a real
    # answer, not a crash. My restore dropped the seven old drafts back on top,
    # and the next gate reported "REQ-101 is claimed by 8 tasks — neither owns it
    # when it fails" for every requirement in the story.
    #
    # So the test is not "did it exit non-zero" but "is there a decomposition
    # now". An empty directory means the split genuinely produced nothing — it
    # could not spawn, it timed out, it was killed — and that is the case the
    # stash exists for. A directory with briefs in it is the tech lead's work,
    # whatever its exit code, and the old drafts must stay gone.
    _new=$(find "$repo/tasks/$slug" -maxdepth 1 -name '*.md' 2>/dev/null | wc -l)
    if [ "$rc" -ne 0 ] && [ "${_new:-0}" -eq 0 ]; then
      _back=0
      for _b in "$_stash"/*.md; do
        [ -e "$_b" ] || continue
        mv -f "$_b" "$repo/tasks/$slug/" 2>/dev/null && _back=$((_back + 1))
      done
      [ "$_back" -gt 0 ] && log "$slug: the split produced nothing — restored $_back task brief(s)"
    elif [ "$rc" -ne 0 ]; then
      log "$slug: the split was refused but wrote $_new brief(s) — keeping them; the old drafts are not restored, because a split replaces a decomposition"
    fi
    rm -rf "$_stash" 2>/dev/null

    # Exhaustion, before the split-blocked counter below can spend a retry on
    # it. The briefs have just been restored, so the story is exactly as it was
    # -- the account ran out, the tech lead did not refuse anything, and
    # counting this as a refusal would burn one of only two attempts and then
    # escalate a story nobody has actually judged. The role recorded its own
    # [RETRY-AFTER]; the lane pauses because quota is per account.
    if [ "$rc" = 75 ]; then
      untried "$repo" split "$slug"
      lane_cool "$repo" "${LANE_COOLDOWN_SECONDS:-3600}" exhausted
      log "$slug: account exhausted during the split — pausing this lane for ${LANE_COOLDOWN_SECONDS:-3600}s; the briefs are back and nobody is needed"
      return 0
    fi

    # A refused split is a question, and it climbs the same ladder everything
    # else does: the agent who can fix it, then the one with more context, then
    # a person. It must not jump straight to a person, and when it does reach
    # one it must arrive as a sentence — the raw assertion the tech lead prints
    # is a thing you would have to read the code to act on.
    if [ "$rc" -ne 0 ]; then
      n=$(cat "$repo/spec/.split-blocked-$slug" 2>/dev/null); n="${n:-0}"
      n=$((n + 1)); echo "$n" > "$repo/spec/.split-blocked-$slug"
      why="$(grep -hoE '\[BLOCKED\].*|FAIL .*' "$repo/review/techlead-$slug.md" 2>/dev/null | tail -1)"
      if [ "$n" -le "${SPLIT_RETRIES:-2}" ]; then
        log "$slug: the split was refused — back to the QA lead (attempt $n)"
        rm -f "$repo/review/design-$slug.md"
        untried "$repo" design "$slug"; untried "$repo" split "$slug"
      elif [ "$n" -eq $(( ${SPLIT_RETRIES:-2} + 1 )) ]; then
        # Product owns the requirements and can rule on which one a disputed
        # criterion belongs to — the question the QA lead keeps answering the
        # same way. Hand it over where product already looks.
        log "$slug: the QA lead could not clear it — up to product"
        {
          printf '[INCOMPLETE:split] the tech lead cannot split this story.\n'
          printf 'It reports: %s\n' "${why:-the criteria do not account for the story}"
          printf 'The QA lead has reworded the criteria %s times and it is still refused.\n' "$n"
          printf 'Decide which requirement each disputed criterion belongs to and say so in\n'
          printf 'the requirement itself, so the QA lead can write criteria from that.\n'
        } > "$repo/review/design-$slug.md"
        untried "$repo" revise "$slug"; untried "$repo" split "$slug"
      else
        log "$slug: nobody could clear the split — it needs you"
        {
          printf '\n[ASK] This story cannot be broken into tasks, and neither the QA lead nor\n'
          printf 'product could resolve it after %s attempts. The tech lead objects to:\n' "$n"
          printf '  %s\n' "${why:-the criteria do not account for the story}"
          printf 'In plain terms: every task must name at least one acceptance criterion as\n'
          printf 'its reason to exist, and no criterion may belong to two requirements at\n'
          printf 'once — otherwise a failing test cannot say which requirement broke. Reword\n'
          printf 'review/criteria-%s.md so each criterion proves exactly one\n' "$slug"
          printf 'requirement, and this carries on by itself.\n'
        } >> "$repo/review/techlead-$slug.md"
      fi
    fi
    return 0
  done

  # 7. a finished story that product is allowed to land
  #
  # merge-story.sh with MERGE_BY=product refuses any caller that is not
  # product, and the work lane runs as delivery with no way to become product.
  # This lane IS product, so the step belongs here. What product accepts is
  # that the story it specified is complete; every task in it was approved by
  # the tech lead, which is neither its author nor its specifier.
  #
  # No preconditions are re-implemented: merge-story.sh already refuses a story
  # with an unfinished task, one not ahead of the trunk, and a caller without
  # the right account. The marker is keyed to the story branch TIP so a refusal
  # is recorded once per state, not once per sweep.
  _by="$(sed -n 's/^MERGE_BY=//p' "$repo/factory.conf" 2>/dev/null | head -1 | tr -d "\"'")"
  if [ "$_by" = product ]; then
    for _r in "$repo"/requirements/*.md; do
      [ -f "$_r" ] || continue
      _slug="$(basename "$_r" .md)"
      _tip="$(git -C "$repo" rev-parse --short "story/$_slug" 2>/dev/null)" || continue
      [ -n "$_tip" ] || continue
      tried "$repo" merge "$_slug-$_tip" && continue
      log "$_slug: product is trying to land the story on the trunk"
      ( cd "$repo" && ./merge-story.sh "$_slug" ) 2>&1 | sed "s/^/  [merge $_slug] /"
      return 0
    done
  fi

  # 8. keep the task queue draining, without a person pressing Start
  #
  # A task only runs once its journal carries the board's start note, so sixty
  # accepted task briefs sat still: the split was done, the criteria were
  # written, and the next move was a human clicking sixty times. The owner asked
  # for a concurrency limit with automatic pick-up of whatever is still pending.
  #
  # It lives in THIS lane because review/<num>.md is product-owned and the work
  # lane runs as delivery, which cannot create a file there. Same reason the
  # product merge is here rather than in the work lane -- and the same reason
  # that one sat broken for 722 log lines: a step placed in a lane whose account
  # cannot perform it.
  #
  # IN FLIGHT means started and not yet merged, read from disk: a journal with
  # the start note whose task log does not record `status: merged`. No separate
  # counter, so nothing to drift.
  #
  # Only stories that PASSED the QA lead are eligible -- criteria on disk is the
  # proof -- so this cannot start work on a story still being hardened.
  # Dependency order is not re-implemented here: dispatch.sh already refuses a
  # task whose dependencies have not landed, and duplicating that would give two
  # answers to one question.
  # Read PER REPO from its factory.conf, the way MERGE_BY and
  # MAX_CRITERIA_PER_TASK are read a few steps up. This lane does not source
  # factory.conf at all -- it pulls individual keys with sed -- so the first
  # version of this step read the switch from its own environment, where this
  # lane never puts it. The default therefore applied on every sweep, the guard
  # was always false, and the whole step was dead code. The switch sat enabled
  # in two config files with nothing reading it: the same defect I spent today
  # removing from four other places, written fresh.
  #
  # S36.9e3 fails the build if the environment form comes back, which is why
  # this comment describes it rather than quoting it.
  #
  # Per repo is also the right scope. One project wanting its queue drained
  # should not switch it on for every project the lane watches.
  _as="$(sed -n 's/^AUTOSTART=//p' "$repo/factory.conf" 2>/dev/null | head -1 | tr -d "\"'")"
  if [ "${_as:-0}" = 1 ]; then
    _limit="$(sed -n 's/^MAX_CONCURRENT_TASKS=//p' "$repo/factory.conf" 2>/dev/null | head -1 | tr -d "\"'")"
    _limit="${_limit:-1}"
    _inflight=0
    for _j in "$repo"/review/[0-9][0-9][0-9][0-9].md; do
      [ -f "$_j" ] || continue
      [ "$(grep -c 'start requested' "$_j")" -gt 0 ] || continue
      _n="$(basename "$_j" .md)"
      _done=0
      for _lg in "$repo"/logs/tasks/"$_n"-*.md; do
        [ -f "$_lg" ] || continue
        [ "$(grep -cE '^status: merged' "$_lg")" -gt 0 ] && _done=1
      done
      [ "$_done" -eq 1 ] && continue
      _inflight=$((_inflight + 1))
    done

    if [ "$_inflight" -lt "$_limit" ]; then
      for _tb in "$repo"/tasks/*/[0-9][0-9][0-9][0-9]-*.md; do
        [ -f "$_tb" ] || continue
        _story="$(basename "$(dirname "$_tb")")"
        # The story must have cleared the QA lead.
        [ -f "$repo/review/criteria-$_story.md" ] || continue
        _num="$(basename "$_tb")"; _num="${_num%%-*}"
        _jr="$repo/review/$_num.md"
        [ -f "$_jr" ] && [ "$(grep -c 'start requested' "$_jr")" -gt 0 ] && continue
        # The literal below is duplicated from api.request_start, because
        # importing factory across a PYTHONPATH from a shell loop is a
        # dependency this lane does not otherwise have. S36.9 asserts the two
        # strings stay identical; if they ever drift, the work lane stops seeing
        # autostarted tasks and nothing says so.
        mkdir -p "$repo/review" 2>/dev/null
        printf '%s\n' "[ASSIGN] work cycle=0 :: start requested from the board" >> "$_jr"
        printf '%s\n' "[NOTE] started by autostart, not by a person — $_inflight of $_limit slot(s) were in use" >> "$_jr"
        chmod 0666 "$_jr" 2>/dev/null || true
        log "$_num: autostart ($_story) — $_inflight of $_limit slot(s) in use"
        return 0
      done
    fi
  fi

  # 6. a story written but not yet judged answerable
  for f in "$repo"/requirements/*.md; do
    [ -f "$f" ] || continue
    slug="$(basename "$f" .md)"

    # Scope what it depends on FIRST.
    #
    # This loop reads requirements/*.md in glob order, so which story gets
    # judged is decided by the alphabet. On llm-cost-tracker that scoped the
    # dependent story into seven ready-to-build tasks while the collector it
    # checks itself against stayed at twelve requirements and no tasks --
    # dispatching those would have produced workers inventing collector
    # endpoints that passed their own acceptance tests.
    #
    # A dependency counts as scoped once it HAS task briefs: that is what a
    # dependent story needs to be written against something real. The work
    # lane still gates building on the dependency actually landing.
    _deps="$(sed -n 's/^depends: *//p' "$f" | head -1 | tr -d '[]"' | tr ',' ' ')"
    _wait=""
    for _d in $_deps; do
      [ -n "$_d" ] || continue
      [ -f "$repo/requirements/$_d.md" ] || continue   # names nothing here
      [ -n "$(ls -A "$repo/tasks/$_d" 2>/dev/null)" ] && continue
      _wait="$_wait $_d"
    done
    if [ -n "$_wait" ]; then
      tried "$repo" depwait "$slug" || log "$slug: waiting on$_wait to be scoped first"
      continue
    fi
    if [ -f "$repo/review/design-$slug.md" ] &&
       grep -qE '^[[:space:]]*\[READY\]' "$repo/review/design-$slug.md" 2>/dev/null; then
      continue
    fi
    # A step is keyed to the OTHER role's output, never to its own.
    #
    # This was keyed to review/design-<slug>.md -- the file qa-lead writes. So
    # every judgement changed its own key and immediately became eligible
    # again: qa-lead judged the telemetry story three times in seven minutes,
    # unbounded, because the round cap counts PRODUCT's cycles and product was
    # never getting a turn. A self-referential key is a spin, and it starves
    # every other story in the sweep.
    #
    # Keyed to product's journal instead, which is the thing that means "there
    # is something new to judge". Only product appends to it, so:
    #   product revises        -> journal grows -> key changes -> judge
    #   qa-lead writes verdict -> journal same   -> key same    -> do not re-judge
    # and the requirements are still in the key because an edited requirement is
    # also new work to judge. The mirror of this holds for step 4: revise is
    # keyed to the design verdict, which only qa-lead writes, so product cannot
    # retrigger itself either.
    tried "$repo" design "$slug" \
          "$repo/requirements/$slug.md" "$repo/review/product-$slug.md" && continue
    log "$slug: qa-lead is judging the requirements"
    ( cd "$repo" && ./qa-lead.sh "$slug" ) 2>&1 | sed "s/^/  [qa-lead $slug] /"
    return 0
  done
  return 1
}

# A marker for an in-progress step, found at startup, is left over from a run
# that did not finish: nothing can be in flight when the lane has just begun.
# It is written before the work and deleted after, so a kill between the two
# freezes that story for good -- the lane swept for four and a half hours
# dispatching nothing because four of these survived a restart.
#
# `harden` and the question markers are NOT cleared. Those record that the
# owner was asked something, which stays true across a restart; clearing them
# would ask again.
for _repo in "$ROOT"/*/; do
  [ -f "$_repo/factory.conf" ] || continue
  for _m in "$_repo"/spec/.tried-revise-* "$_repo"/spec/.tried-design-*; do
    [ -e "$_m" ] || continue
    rm -f "$_m"
    log "cleared stale $(basename "$_m") — a previous run did not finish"
  done
done

log "spec dispatcher up — watching $ROOT every ${EVERY}s"
while :; do
  if ! busy; then
    for repo in "$ROOT"/*/; do
      [ -f "$repo/factory.conf" ] || continue
      if _left="$(lane_cooling "$repo")"; then
        _now=$(date -u +%s)
        if [ $(( _now - ${_said:-0} )) -ge 60 ]; then
          log "$(basename "$repo"): account exhausted — ${_left}s before the next attempt"
          _said=$_now
        fi
        continue
      fi
      sweep_one "$repo" && break
    done
  fi
  [ "$ONCE" -eq 1 ] && break
  sleep "$EVERY"
done
