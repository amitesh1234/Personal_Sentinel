# Phase 1 — report and verdict

**Status: IN PROGRESS.** This file is the deliverable of Phase 1; everything
else is apparatus for producing it. It is written before the data exists so
the questions cannot be chosen to fit the answers.

---

## The verdict

> _GO / NO-GO / FIX-FIRST — not yet written. Requires S14 (five real tasks)._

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
