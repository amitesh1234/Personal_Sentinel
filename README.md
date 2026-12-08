<h1 align="center">PERSONAL SENTINEL</h1>

<p align="center">
  <strong>An agent factory that is not allowed to mark its own homework.</strong><br>
  Headless AI agents pick up a task, build it in an isolated git worktree, and
  produce a diff — and a <em>second, independent</em> key is required before any
  of it merges.
</p>

<p align="center">
  <code>12 mechanical gates</code> ·
  <code>7 pipeline phases</code> ·
  <code>8 role prompts</code> ·
  <code>26 test suites / 708 assertions</code> ·
  <code>zero LLM calls in the oracle</code>
</p>

---

## The problem

Give an AI agent a loose requirement and it will quietly fill the gaps with its
own guesses. The code compiles. The tests it wrote for itself pass. Nobody finds
out until production.

The usual answer is "a human reviews the PR" — which fails the moment there are
forty PRs a day, because the reviewer is reading output rather than checking
whether the *question* was ever settled.

## The thesis

> **An AI agent must not be allowed to decide that its own work is finished.**

One agent turns one key. **A second key is always required, and it is never held
by the agent that did the work.** Personal Sentinel is the thing that holds the
second key — and this repository is what it costs to take that decision away
from the model and give it to a mechanism.

---

## What's in this repo

Frontend and backend, one repo, one system.

```
PERSONAL SENTINEL
│
├── ui/                     ← FRONTEND · 7 pages, zero build step, zero deps
│   ├── board.html              Jira-style board: columns, swimlanes, questions panel
│   ├── floor.html              work per AGENT across every project
│   ├── office-app.html         pixel office — agents at desks, live state
│   ├── gaps.html               what the requirements do not cover
│   ├── index.html · new.html · office.html
│
├── src/factory/            ← BACKEND · Python 3.12, stdlib only
│   ├── api.py                  HTTP API + routes + question threading
│   ├── board.py                task state machine → board columns
│   ├── floor.py                per-agent view
│   ├── telegram.py             the only channel that reaches a human
│   ├── intake.py · projects.py
│
├── checks.sh               ← THE ORACLE · 12 gates. No LLM. No network.
├── ralph.sh                ← the build loop for one task
├── product.sh  qa-lead.sh  techlead.sh  qa.sh  run.sh    ← the roles
│
├── .agents/roles/*.md      ← the 8 role prompts (the actual "staff")
├── scripts/                ← dispatchers + gate implementations
├── lib/                    ← notify, retry/backoff
├── demo/t/                 ← 26 suites, 708 assertions, on the machine itself
└── knowledge/              ← 25 docs, ≤800 tokens each, freshness-gated
```

**No framework, no build step, no package manager.** The frontend is seven
hand-written HTML pages. The backend is Python standard library. The orchestration
is bash. That is a deliberate constraint: every layer has to be auditable by a
person at 3am, because the whole point is a system you can trust without trusting
the model.

---

## How a request becomes merged code

```mermaid
flowchart TD
    H([a person writes what they want]) --> P1[product: interrogate]
    P1 -->|questions only a person can answer| H
    P1 --> R[requirements · REQ-### in EARS form]
    R --> QL{QA lead}
    QL -->|refused: ambiguous / incomplete / untestable| P2[product: revise]
    P2 --> QL
    QL -->|READY + acceptance criteria| TL[tech lead: split into tasks]
    TL --> W[worker · isolated git worktree]
    W --> O{{"./checks.sh — 12 gates<br/>no LLM · no network"}}
    O -->|non-zero| W
    O -->|exit 0| QA[QA writes + runs the acceptance tests]
    QA -->|defect| W
    QA -->|ready| TR[tech lead: review]
    TR -->|rework| QA
    TR -->|approve| M[merge to the story branch]
    M --> S([ship])

    classDef human fill:#1f6feb,stroke:#0b3c82,color:#fff
    classDef gate fill:#8250df,stroke:#4c1d95,color:#fff
    class H,S human
    class O gate
```

Seven phases: **harden → specify → split → build → verify → review → ship.**
Two independent dispatch lanes run them, as two different Unix users.

### The four mechanisms that make it refuse

| | |
|---|---|
| **The oracle** — `checks.sh` | 12 gates. **No LLM call, no network call.** Exit 0 means mergeable. Nothing can override it, including the agent that wants to merge. |
| **Separation of duties** | *The agent that writes an artifact never accepts it.* Enforced by real Unix users and filesystem permissions first, then re-checked from the diff by gate 8 — so a compromised prompt still cannot cross the line. |
| **The escalation chain** | worker → tech lead → product → human. Each rung may answer **only from what is already written down**. A genuine requirement ambiguity is never answered by a model, at any tier. |
| **Requirements discipline** | `REQ-###` in EARS form (*WHEN ‹trigger› THE SYSTEM SHALL ‹observable behaviour›*). One acceptance-test file per requirement, criterion quoted verbatim. Delivery agents are **forbidden** from editing acceptance tests — by Unix permission, not by instruction. |

### Severity, so that not everything becomes your problem

Every finding an agent raises is graded, and the grade decides who is woken:

| Grade | Meaning | Who decides |
|---|---|---|
| **P1** | the two readings produce different observable behaviour | **a person** — and only ever a person |
| **P2** | the ask implies the answer; nobody wrote it down | product decides, records an assumption you can overturn |
| **P3** | both readings are indistinguishable from outside the product | product decides quietly |

The hardening loop between product and the QA lead is capped at **three rounds**,
and **only a P1 can refuse a story at the cap** — because spending three rounds
does not turn a P3 into a decision somebody else can make. Measured on a live
project: 44 of 50 requirements had no question a human could usefully answer.
Those 44 no longer wait for one.

---

## The two hard problems, and what was done about them

These are the real failure modes this system hit under sustained load. Both are
fixed; both fixes are tested; neither is hypothetical.

### 1 · The spec loop burned tokens re-reading itself

**Symptom.** The product ↔ QA-lead hardening loop cost far more per task than
the build did.

**Cause.** The QA lead inlined the *entire* requirements file into its prompt, at
both of its prompts, on every round. On a live project that file reached
**115 KB — about 29,000 tokens** — so a three-round story paid for the same
document four times before a single line of code existed. Product was separately
reading the whole accumulated verdict journal: 229 findings, including every one
it had already settled.

**Fix.**

| | before | after |
|---|---|---|
| requirements inlined per prompt | 28,817 tok | **1,888 tok** |
| per story (3 rounds + criteria) | — | **≈108,000 tokens saved** |

Large documents now go **by reference** — the agent is given a head excerpt, told
plainly that it is truncated, and given the path to read the rest. Product reads
only the *current* round's findings. Every prompt asserts its own size before
spawning, because the previous ceiling was discovered the hard way: a 151 KB
prompt exceeded `MAX_ARG_STRLEN` (the kernel's 128 KiB limit on a single `argv`
string) and the tech lead died with `exit 126`, reported as twelve unrelated
requirement failures.

### 2 · A session that ran out of tokens stalled the factory

**Symptom.** Work stopped and waited for a human who had nothing to do.

**Cause.** Every role treated a failed `claude -p` identically — record a `[STOP]`,
write `[ASSIGN] human :: nobody is working on this`, exit. But two of the most
common failures are not defects at all:

```
Failed to authenticate: OAuth session expired and could not be refreshed
Claude usage limit reached
```

Zero API calls, zero tokens, nothing wrong with the task. Both are **clock**
problems that resolve on their own. Filed as defects, they parked the work on a
person — and the lanes then swept every 15 seconds for **four weeks**,
accomplishing nothing, with no signal that the cause was a token and not the code.

**Fix — `lib/retry.sh`.** Exhaustion is now classified apart from failure and
parked with a *time* on it:

```
[RETRY-AFTER] 1764588000 :: usage — the session did not run,
                              so there is nothing to decide
```

- The reset time is **read from the API's own message** when it states one —
  `retry-after`, *"try again in 5 minutes"*, an ISO instant, *"resets at 3am"*
  (interpreted as the next occurrence). Otherwise it falls back to one hour.
- Every wait is clamped to **[60 s, 6 h]**, because this parses prose written for
  a human and a bad parse must not park a task until next year or spin it every
  second.
- Both dispatchers honour the window **in both directions**. Without the *"not
  yet"* half, the lane hammers a refusing API every sweep. Without the *"now
  due"* half, nothing ever picks the task up again — that second half was
  literally the four-week outage.
- Exhaustion pauses the **whole lane**, because quota is per account: when one
  role cannot run, none can.
- A retry **never pages a human**. Only two reasons ever reach Telegram, and a
  quota refilling is not one of them.

The system now runs unattended across token exhaustion, rate limits, 5xx storms
and expired logins, and resumes by itself.

---

## Honest status

A README that overclaims is worthless, so here is the line, unrounded.

**Proven, end to end, observed running:**

- ✅ The oracle: 12 gates, 26 suites, 708 assertions, green
- ✅ Requirement hardening with a bounded loop and graded severity
- ✅ QA lead judging requirements and writing acceptance criteria — **170 criteria across 12 requirements** on a live project
- ✅ Tech lead splitting a story — **60 tasks, every criterion claimed exactly once, nothing invented**
- ✅ Automatic task start with a concurrency limit, draining a queue without a human
- ✅ Worktree isolation, per-task branches, the full gate run inside the worktree
- ✅ Exhaustion → retry → self-resume
- ✅ Board / floor / office UIs over live state

**Not yet proven:**

- ❌ A task has not yet gone worker → QA → review → **merge** end to end
- ❌ `merge-story` → trunk has never executed successfully
- ❌ No product code has shipped out of the factory yet

The engineering here is in the *refusal* machinery, and that is what is finished.
Every defect found while building it is written into the commit that fixed it and
guarded by a test — including the ones that were my own mistakes, which are
labelled as such.

---

## Run it

```bash
git clone https://github.com/amitesh1234/Personal_Sentinel.git
cd Personal_Sentinel

./checks.sh                      # the oracle — exit 0 means mergeable
bash demo/t/s37-exhaustion-retry.sh   # the retry/backoff suite
python3 -m pytest tests/unit -q       # unit tests
```

The oracle is the entry point and it is the only thing that decides. Gate
commands live in `factory.conf`, never in `checks.sh` — that is how one fixed
oracle serves every project: **the script is constant, its inputs vary.**

### The UI

```bash
./setup/up.sh                    # brings the whole stack up: API + both lanes
```

or serve the pages alone — `serve(repo, ui_dir, port)`:

```bash
PYTHONPATH=src python3 -c "from pathlib import Path; from factory.api import serve; \
                           serve(Path('.'), Path('./ui'), 8137)"
```

| route | page |
|---|---|
| `/` | the board — columns, swimlanes, questions |
| `/floor` | work per agent, across every project |
| `/office` | the pixel office — agents at desks, live state |
| `/gaps` | what the requirements do not cover |

---

## Design notes worth stealing

- **Gate commands are configuration, not code.** One oracle, every project.
- **A correct signal with nothing consuming it is the most common defect there
  is.** Most failures in this build were exactly that shape: a severity written
  and never read, a cap that counted a marker nothing wrote, 134 escalations with
  no consumer, a dispatcher logging one unknown key 722 times. Every fix adds the
  *consumer*, and a test that fails if it disappears.
- **A step is keyed to the other role's output, never its own.** A self-referential
  trigger is an infinite loop wearing a hat.
- **A destructive step placed before a fallible one must be reversible** — or the
  fallible step's failure gets reported as the destruction's consequence.
- **Never `cmd | grep -q` under `set -o pipefail`.** It returns 141 (SIGPIPE) once
  the input is large enough that the writer is still writing when `grep -q` exits,
  so the condition reads *no match* on text that plainly matches. Size-dependent,
  silent, and wrong. Use a here-string or `grep -c`. `demo/t/s34` fails the build
  if one comes back.

---

---

## License

[MIT](LICENSE). Use it, fork it, build on it.

---

<p align="center">
  <sub>254 commits · 7,156 lines of Python · 14,505 lines of shell · 25 knowledge docs<br>
  Built with <a href="https://claude.com/claude-code">Claude Code</a></sub>
</p>
