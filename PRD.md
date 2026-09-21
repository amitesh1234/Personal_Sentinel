# PRD — Agent Factory, Phase 1

Plain language. No jargon. If a sentence here needs a glossary, it's written wrong.

**Phase 1 only.** Later phases are sketched at the end.

---

## 1. The problem we're solving

You give an AI coding agent a task. The task description has holes in it — things you forgot to
say, things you assumed were obvious. The agent doesn't stop and ask. It fills the holes with
guesses, writes confident-looking code, and tells you it's finished.

You don't find out what it invented until it's in production.

That's the whole problem. It isn't that the agent is bad at coding. It's that **the agent is
allowed to decide when it's done**, and it decides "done" means "I wrote something that looks
right."

## 2. The idea behind the fix

Three rules. Everything we build exists to enforce one of them.

**Rule 1 — "Done" has to be a command, not an opinion.** Instead of the agent saying "I finished,"
a script runs. Exit 0 means mergeable. The script has no AI in it, so it can't be argued with,
charmed, or reasoned around.

**Rule 2 — Whoever writes something isn't allowed to approve it.** The agent that wrote the code
can't mark it complete. It gets to "ready for review." A human merges.

**Rule 3 — When the agent doesn't know, it must stop, not guess.** Ambiguity means it writes down
its question and halts. Stopping has to be the *easy* option, because guessing is the expensive one.

**Rule 4 — Permissions come from the operating system, not from asking nicely.** We don't tell the
agent "please don't edit the tests." We run it as a Unix user that physically cannot. A polite
instruction can be misunderstood; `chmod` can't.

## 3. How the work is organised

Like a normal team. Each role sees only what it needs.

| Role | Works at | Sees | Never sees |
|---|---|---|---|
| **Product** | requirement (story) level | the requirements, the docs | **tasks** |
| **QA lead** | requirement level | same, and writes the tests | tasks |
| **Tech lead** | requirement → task | requirements, the code; writes the task briefs | — |
| **Worker (tech)** | **one task** | **one file** — that task and its criteria | other tasks |
| **Worker (QA)** | **one task** | same file, plus the diff | other tasks |
| **You** | everything | everything | — **only you merge** |

Product works at story level and watches it get ready. Tech lead and QA lead make sure a
requirement is thoroughly tested before it's called ready. Workers care about one task and what
makes that task complete.

**In Phase 1 only the tech worker exists.** You play every other role, by hand. The other agents
arrive in Phases 3 and 4, one at a time, each having to earn its place.

## 4. Where things live

```
docs/            Non-technical. For humans. Product and QA lead write it
knowledge/       Technical. For agents. Workers write it as they build
requirements/    The requirements themselves — numbered, testable
tasks/<story>/   One file per task: description + acceptance criteria
                 ← this is the ONLY file a worker opens
tests/acceptance/  The same criteria, as code that runs
logs/product/    What happened at story level — decisions, questions, answers
logs/tasks/      What happened at task level — including what was tried and failed
src/  tests/unit/  The product itself
```

Two distinctions worth holding onto:

**`docs/` is for people. `knowledge/` is for agents.** They stay apart because `knowledge/` gets
loaded into every AI session and carries a hard size cap and a staleness check. Applying those to
product's writing would make it fail the build, which would be absurd.

**`tasks/` is what we asked for. `logs/tasks/` is what happened.** Same number, same name, side by
side:

```
tasks/password-reset/0003-token-expiry.md   ← the ask
logs/tasks/0003-token-expiry.md             ← the outcome
```

That pair is one task's complete audit trail, readable without touching git.

## 5. What we are actually building

Five things. Around 340 lines of shell — small enough to read in one sitting.

### 5.1 `checks.sh` — the referee

Ten checks, in order, stopping at the first failure:

1–5. **Normal CI** — compiles, types check, lint passes, unit tests pass, acceptance tests pass.

6. **Does every requirement this task claims have a test naming it?**
7. **Are the technical docs newer than the code they describe?**
8. **Did this task edit a file it doesn't own?**
9. **Have the docs outgrown their size budget?**
10. **Is the task log complete — including what was tried and rejected?**

**Checks 6–10 are the point of this project.**

Check 6 catches the original bug. An agent given three requirements can implement two, watch every
existing test go green, and open a clean pull request. Check 6 fails if any claimed requirement has
no test with that ID in it.

Check 8 protects the referee from the players. The cheapest way to a green build is deleting the
failing test — so check 8 fails if the diff touched the requirements, the acceptance tests, the
task brief, or `checks.sh` itself. **The guard lives inside `checks.sh`, and only a human can edit
that file.**

Rules: no AI call ever, no internet, no passwords, finishes in under five minutes — because it runs
on every single round of every single task.

### 5.2 `ralph.sh` — the loop

> Run `checks.sh`. Passes? Done — open the PR. Fails? Start a **fresh** AI session, have it read
> the task file and its notes and fix the next thing. Repeat.

**Fresh context every round.** The AI doesn't keep a growing conversation — it reads `STATUS.md`,
written by the previous round. Progress lives in files and git, so any session can crash and lose
nothing.

**It gives up loudly.** Five rounds maximum, plus caps on wall-clock time and tokens per round, plus
an early stop if two rounds in a row make no progress. Hit any of them and it stops, tells you why,
and attaches the error. **No exit path retries in silence.**

**It stops on ambiguity.** The AI writes `[CLARIFY]`, the loop halts and pings you.

### 5.3 `STATUS.md` — notes between rounds

Seven fixed sections, including **approaches that were tried and failed**. If the notes say *"tried
moving the check into middleware, it broke `test_session_persistence` at line 88, don't retry,"*
round 4 doesn't waste an hour re-walking round 2's dead end. That section is never deleted, and
before the task can pass, it must be copied into the task log — otherwise it dies at merge.

### 5.4 Telegram

One direction. Three events: stuck, failed, ready. The actual question or error is in the message,
so you can triage from your phone without opening anything.

Deliberately not a dashboard. **You need interrupting, not observing.**

### 5.5 Unix users — the real fence

`product` owns the requirements, the tests, the task briefs, the referee. `delivery` — the AI —
owns the source, the unit tests, the technical docs, the task logs. `delivery` has no write access
across the line. You're the only one who merges.

## 6. What we are NOT building

No task board. No scheduler. No orchestrator AI. No separate spec / QA / tech-lead agents. No
database. No web interface. No dashboard. You launch each task by hand with one command.

**That's on purpose.** Every one of those is a hypothesis about improving numbers nobody has
measured yet. We measure first.

## 7. What "acceptance criteria" means here

Something you can **prove by running a command and showing the output.**

Not "the permissions are set up correctly," but: *run `touch` as the delivery user, paste the
"Permission denied."* If you can't turn it into a command with visible output, it isn't a
criterion — it's a hope.

There are two layers, and both are needed:

- **In the task file, as prose** — what the worker must satisfy, in words
- **In `tests/acceptance/`, as code** — what decides whether it did

Prose alone can't exit nonzero. A test alone doesn't explain intent.

## 8. The 13 acceptance criteria, in plain words

**The referee works**

1. `checks.sh` on a clean main branch passes, in under five minutes.
2. Claiming requirement `REQ-999` with no test mentioning it → the script fails and names it.
3. The `delivery` account writing to the acceptance tests → the OS refuses, before any script runs.
4. A task branch modifying `checks.sh` → check 8 fails.

**The loop works**

5. The agent never fixes it → stops at the round limit instead of spinning forever.
6. The agent writes `[CLARIFY]` → stops immediately.
7. A round runs out of context → half-finished work is saved as a WIP commit with a "Blocked" note.

**The plumbing works**

8. Telegram delivers in all three cases: stuck, failed, ready.
9. `shellcheck` reports zero problems on every shell script.

**It works on real work** — the part that matters

10. Five real tasks merged.
11. At least three of five reached a PR with **zero** intervention after launch.
12. At least one made the agent stop and ask.
13. Four numbers recorded for all five.

### Why criterion 12 matters most

Five real tasks and the agent never once asks you something? Two explanations: your requirements
were unusually complete, or **the agent is guessing silently** — the exact bug this project exists
to prevent.

A system that never raises a question isn't working well. It's one where you've lost the signal.

## 9. The four numbers, and the honest test

| Number | Why |
|---|---|
| **Wall-clock to merged** | Is it actually faster? |
| **Your review minutes** | **The real bottleneck.** Everything here makes the AI faster. Nothing makes *you* faster at reviewing |
| **Rework cycles** | How often did it go back? |
| **Bugs found after merge** (14-day window) | The number that started this project |

Then compare against doing the same five by hand.

**The stopping rule, agreed in advance:** if review minutes went *up* and wall-clock didn't come
down meaningfully, we stop and diagnose before building anything else.

## 10. What success looks like

You type one command and walk away. Later your phone buzzes with one of:

- *"Task 0104 ready for review"* — you read the diff and the task log, and merge.
- *"Task 0105 stuck: does an already-expired token re-send silently, or error?"* — you answer,
  relaunch, walk away.
- *"Task 0106 failed after 5 rounds"* — with the error attached.

And critically: **it never tells you something is finished when it isn't.** That's the product.

## 11. How long, and what comes after

Three weekends: the referee · the loop, permissions and notifications · five real tasks and the
measurement. The third can't be compressed — it's the only part producing evidence rather than code.

| Phase | Adds |
|---|---|
| **1 ← here** | One task runs unattended and verified |
| 2 | The factory builds its own Python tooling |
| 3 | Tasks flow without being launched by hand — scheduler, two-way Telegram, QA agent |
| 4 | The remaining roles, one at a time |

**One thing never changes across all four:** the referee, the loop and the permission setup stay
hand-built and human-owned. The factory never builds the parts that constrain it. And **merging
stays human, permanently** — the QA agent in Phase 3 filters what reaches you; it doesn't replace
you.

## 12. What I need from you

1. **The story and its requirements** — numbered, each phrased as *WHEN `<trigger>` THE SYSTEM
   SHALL `<observable behaviour>`*.
2. **Acceptance criteria per requirement** — in words; I turn each into a failing test.
3. **The task split** — which requirements go in which task. One branch, one PR, reviewable in
   15 minutes.

One rule to watch: **a requirement must fit inside one task.** If it spans three, tasks one and two
can never go green — their test still fails — and the loop burns all five rounds reporting failure
on correct work. Split the requirement, not just the task.
