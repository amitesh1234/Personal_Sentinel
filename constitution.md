# Constitution

Injected into every session. **These are constraints, not preferences.** A change that violates one
is rejected on that basis alone, without weighing its benefits.

## The six invariants

**1. The oracle is a command, not an opinion.**
`./checks.sh` exits 0 or the work does not merge. No LLM call ever appears inside it.

**2. The agent that writes an artifact never accepts it.**
A worker can reach *ready for review*, never *complete*. QA can close a card but cannot write a
file. **Only the human merges.**

**3. Permissions are enforced by the filesystem, not by prompts.**
Separate Unix users, correct ownership. A worker cannot write `requirements/`,
`tests/acceptance/`, `tasks/` or `checks.sh` — and the guard that enforces this lives *inside*
`checks.sh`, which only the human can edit.

**4. A requirement question is never answered by a model, at any tier.**
`[CLARIFY]` and `[SCOPE]` terminate at the human. Technical questions never reach them.

**5. State lives in files.**
`STATUS.md`, git, the task logs. Never in a context window. Compaction is blocked; a fresh
iteration reading `STATUS.md` always beats a summarized continuation.

**6. No model in the scheduling loop.**
Dependency resolution and card claiming are bash.

## What follows from them

- **Never edit `checks.sh`, `ralph.sh`, `factory.conf`, `requirements/`, `tests/acceptance/` or
  `tasks/`.** If a gate is wrong, say so and stop — do not work around it.
- **If a requirement is ambiguous, post `[CLARIFY:P1:<REQ-ID>]` in `STATUS.md` and stop.**
  Stopping is free. Guessing is what this system exists to catch.
- **If you fill a gap, state it as `[ASSUME:P2:<REQ-ID>]`.** An unacknowledged assumption blocks
  the merge.
- **Write `STATUS.md` continuously, not at the end.** Especially *Rejected approaches* — every
  entry must name an observable failure: a test name, a `file:line`, or an error string. Never
  "didn't work".
- **Update `knowledge/<module>.md` for every module you touch, in the same diff.** Docs that
  become someone else's queue drift immediately.
- **There is no mechanism to skip a gate, by design.** Adding one would give every card a route
  around the oracle.
