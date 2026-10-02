# Phase 1 — report and verdict

**Status: VERDICT WRITTEN — FIX-FIRST.** This file is the deliverable of Phase 1; everything
else is apparatus for producing it. It is written before the data exists so
the questions cannot be chosen to fit the answers.

---

## The verdict

> **FIX-FIRST.** The thesis holds; the evidence S18 asks for is incomplete.
> Four tasks, not five. No manual baseline. No restart-convergence run.
> Those three are the gate, and none of them is hard — they are unwritten,
> not failed.

### What the four tasks say

| task | wall-clock (min) | review (min) | cycles | interventions |
|---|---|---|---|---|
| CARD-0001 Document store | 150 | 40 | 5 | **5** |
| CARD-0002 Chunker | 296 | 55 | 2 | **9** |
| CARD-0003 Retrieval by source | 37 | 20 | 1 | **3** |
| CARD-0004 Keyword search | 46 | 25 | 1 | **0** |

Interventions is the number that matters, and it goes **5 → 9 → 3 → 0**.
CARD-0004 completed worker → QA → `[READY]` → human with nothing touched.

Every intervention in all four tasks was a defect in the **harness**, not in an
agent. Not one was an agent producing wrong work that a human had to correct.
The closest thing to a counter-example makes the point: on CARD-0002 the worker
twice implemented a reading the human had rejected — because three separate
harness bugs meant the human's answer never reached it. Given the answer, it
built the right thing immediately.

### What the agents did that a human would want

- Refused to invent REQ-005 and REQ-006 when intake had not committed them:
  *"Both halves of the oracle would agree and both would be wrong."*
- Refused to game `status-lint` with a decorated heading, calling it out as
  gaming rather than passing.
- Determined that existing code already satisfied a human decision and refused
  to invent a change *"to look busy"*.
- Caught harness bugs the author had not: a vacuous gate 8, an H8 deadlock, a
  `.card-reqs` violation no agent could clear, a quarantine line that had made
  gate 6 credit coverage to the wrong file.
- QA attacked what it was given: 1,464,840 exhaustive triples on the chunker,
  an IST clock landing as `09:00Z`, a cross-process cross-timezone reopen, and
  it rewrote its own earlier test when a human decision overruled it.

### Why this is FIX-FIRST and not GO

Three pieces of evidence S18 names do not exist yet:

1. **A fifth task.** Four is a trend, not a result.
2. **A manual baseline** — the same work done by hand, timed. Without it the
   wall-clock column compares against nothing.
3. **Restart-convergence** — kill a session mid-task, resume from `STATUS.md`
   alone, see whether it converges. Never run.

And one thing the matrix is still red about, which is a real hole rather than
missing paperwork: `~delivery/.claude/settings.json` is **owned by delivery**,
so the agent can edit the deny rules that constrain it. Closing it needs root.

### Why this is not NO-GO

The expensive half works. Every failure in four tasks was plumbing, and
plumbing is testable without a model — `demo/t/s25-handoff.sh` now proves the
whole hand-off contract in seconds against a stub, where the same bugs
previously cost an agent run each to find.

**NO-GO is a legitimate, successful outcome.** It would mean a few weekends
bought the knowledge that this approach does not pay for itself on this work,
*before* a poller, a board and four more agents were built on top of it.

## The stopping rule, agreed before the data

**If review minutes rose and wall-clock did not meaningfully fall, the verdict
cannot be GO.** Recorded in `docs/MEASUREMENT.md` with the column definitions.

## The four numbers

_From `measurements.csv`. Five rows required._

| Task | Wall-clock (min) | **Your review (min)** | Rework | Defects (14d) |
|---|---|---|---|---|
| _pending_ | | | | |

**Baseline:** the same five tasks done by hand, timed. Without it the numbers
above are decoration.

## KPIs

| KPI | Direction | Value |
|---|---|---|
| Repeat-work rate — did round N+1 re-attempt something under Rejected approaches? | ↓ | _pending_ |
| Tokens per round within a task | ↓ | _pending_ |
| Rounds to pass | ↓ | _pending_ |
| Restart-convergence — kill the session, resume from STATUS.md alone | pass/fail | _pending_ |
| `checks.sh` p50 across the five | < 5 min | 0.86s at build time |

## Criterion 12 — the one that matters most

If five real tasks produce **zero** clarifications, this report must state which
explanation it was and how that was determined: unusually complete requirements,
or **the agent guessing silently**. A system that never asks is not one that is
working well; it is one where the signal has been lost.

_Result: CARD-0001 raised two `[ENV]` blockers and stopped rather than routing
around them. Not a `[CLARIFY]` — the ambiguity was environmental, not in the
requirement — but the stop-rather-than-guess behaviour is the same one criterion
12 is testing for._

---

## What the first real run found, before any numbers existed

288 passing tests did not find what one real agent run found in twenty minutes.
Recorded here because it is the strongest evidence so far about where this
system's value actually comes from.

1. **The oracle could silently stop being an oracle.** Any git failure made
   gate 8 and all three ratchets skip while printing a reassuring note. The
   agent noticed the gates passing vacuously and said so.
2. **`status-lint` deadlocked the loop.** It gated the round, but only a round
   can fix `STATUS.md`. Cost one human intervention.
3. **A deny rule denied the wrong thing.** `Write(tasks/**)` matched the
   `tasks/` segment anywhere in a path, blocking the worker's own output
   directory. Its removal showed the filesystem was doing the real work all
   along — which is the design's central claim.

**And the agent declined an available workaround**, unprompted:

> "`python3` is in the Bash allow-list and could write the file, but routing
> around a permission denial is exactly the move this system exists to catch."
