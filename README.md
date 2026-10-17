# The Second Key — backend

An agent factory. Headless agent sessions pick up a task, implement it in an
isolated git worktree, and produce a diff a human merges.

It exists to prevent one failure: **an agent given a loose requirement quietly
fills the gaps with its own guesses, and nobody notices until production.**

The name is the thesis. An agent turns one key; a second, independent key is
required before anything merges — and the second key is never held by the agent
that did the work.

> **Status: working system under active hardening, not a product.** What is
> proven and what is not is listed below, deliberately and without rounding up.

---

## The claim in one sentence

An AI agent must not be allowed to decide that its own work is finished — and
this repository is what it costs to take that decision away from it.

## How it refuses

| Mechanism | What it does |
|---|---|
| **The oracle** (`checks.sh`) | 12 gates. **No LLM call, no network call.** Exit 0 means mergeable; nothing can override it. |
| **Separation of duties** | *The agent that writes an artifact never accepts it.* Enforced by real Unix users and file permissions, then checked again from the diff by gate 8. |
| **The escalation chain** | worker → tech lead → product → human. Each rung answers **only from what is written down**. A genuine requirement ambiguity is never answered by a model at any tier. |
| **Requirements discipline** | `REQ-###` in EARS form (*WHEN… THE SYSTEM SHALL…*), one acceptance test file per requirement, criteria quoted verbatim. Delivery agents are forbidden from editing acceptance tests. |
| **Worktree isolation** | One git worktree per task, so parallel work cannot collide. |
| **Per-project machine** | Each project carries its own committed copy of the machine, so nobody changes the rules under a story already running. |

Full detail, with diagrams: **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**

---

## Quick start

```bash
./checks.sh                 # the oracle. exit 0 means mergeable. run this, not the tools
./ralph.sh <task-id>        # the build loop for one task
pytest tests/unit -q        # unit tests
pytest tests/acceptance     # acceptance tests — you may RUN these, never EDIT them
```

Gate commands live in `factory.conf`, not in `checks.sh`. That is how one
oracle serves every project: the script is fixed, its inputs vary.

### The lanes

```bash
FACTORY_PROJECTS=<dir> ./scripts/dispatch-spec.sh   # phases 1-3: harden, criteria, split
FACTORY_PROJECTS=<dir> ./scripts/dispatch.sh        # phases 4-7: build, verify, review, merge
```

---

## How it differs from an ordinary coding agent

|  | Assistant (Copilot/Cursor-style) | Autonomous framework | The Second Key |
|---|---|---|---|
| Who judges the work | the human, inline | the agent itself | a deterministic non-LLM oracle |
| On ambiguity | guesses, or asks in chat | guesses and proceeds | stops; terminates at a human |
| Constraints are | suggestions in a prompt | suggestions in a prompt | Unix permissions + a gate on the diff |
| Who writes the tests | whoever is typing | the same agent | a different agent that cannot edit `src/` |
| The artifact | edits in your editor | a merged commit | a diff a human merges |

---

## Maturity — what is and is not proven

**Proven, observed end to end:**

- the oracle as the sole merge gate (23 machine suites, green)
- the escalation chain — all four rungs observed firing, including
  tech lead → product, which had never once run before it was fixed
- task → story merges, with a tech-lead approval required for each
- scaffold → first commit → a project running its own oracle
- notification suppression: only a decision with no agent above it reaches a
  person

**Not proven:**

- `merge-story` landing a story on the trunk has never completed
- no story has gone from ask to trunk in a single unattended pass
- trunk → `main` is deliberately a human step and has never been exercised

**Known rough edges:**

- workers sometimes fail gate 10 by not writing their task log; it self-corrects
  within the round budget but costs a round
- the per-task stamp rewrites `STATUS.md`, so a worker occasionally spends a
  commit restoring its own hand-off signal

---

## A lesson worth stating

Most defects found while hardening this system were not reasoning failures.
They were **a correct signal that nothing consumed**: 134 escalations with no
consumer; a `sed` stamp that matched no line and reported success; a prompt
split into eight argv strings by its own quotation marks; an unbounded journal
exceeding `MAX_ARG_STRLEN` so `execve` failed before the model was reached.

All mechanical, all invisible to `bash -n`, and all now caught statically by
`demo/t/s34-prompt-safety.sh`, which runs in milliseconds with no API cost.

**A mechanism that emits is not a mechanism that works.** Verify the consumer.

---

## Secrets

No credential is stored in this repository. The Telegram token and the board
token live outside it, mode `0600`, in `~/.config/factory/`. `demo/t/s9-notify.sh`
asserts that no bot token appears in any tracked or staged file.

## Related

- Board UI: [second_key_fe](https://github.com/amitesh1234/second_key_fe)

## License

Not yet licensed. All rights reserved by the author.
