# The Second Key — architecture

The system exists to prevent one failure: **an agent given a loose requirement
quietly fills the gaps with its own guesses, and nobody notices until
production.** Every structure below follows from refusing to let that happen.

The name is the thesis. An agent turns one key; a second, independent key is
required before anything merges — and the second key is never held by the agent
that did the work.

---

## 1. The whole loop

```mermaid
flowchart TD
    H([Human]) -->|describes an ask, in prose| P[Product]
    P -->|questions it cannot answer from the ask| H
    P -->|REQ-### in EARS form| QL[QA lead]
    QL -->|acceptance criteria, one per requirement| TL[Tech lead]
    TL -->|splits into tasks, may create several stories| W[Worker]

    W -->|implements in its own git worktree| O{{"The oracle<br/>./checks.sh<br/>no LLM, no network"}}
    O -->|exit non-zero| W
    O -->|exit 0| QA[QA]
    QA -->|writes and runs the acceptance tests| TLR[Tech lead review]
    TLR -->|DEFECT / WEAK-TEST| QA
    TLR -->|APPROVE| MT[merge-task]
    MT -->|lands on story/&lt;slug&gt;| ST{All tasks merged?}
    ST -->|no| W
    ST -->|yes| MS[merge-story]
    MS -->|lands on trunk| SHIP([Human merges trunk to main])

    classDef human fill:#1f6feb,stroke:#0b3c82,color:#fff
    classDef gate fill:#8250df,stroke:#4c1d95,color:#fff
    class H,SHIP human
    class O gate
```

Two steps are reserved for a person by design: **answering a requirement
question**, and **the final merge to `main`**. Nothing else waits on a human.

---

## 2. The oracle — a non-LLM judge of LLM work

`./checks.sh` is the only thing that decides whether work may merge. It makes
**no model call and no network call**. Exit 0 means mergeable; anything else
means it is not, and no agent may override it.

```mermaid
flowchart LR
    subgraph O["./checks.sh — 12 gates"]
      direction TB
      G1[1 build] --> G2[2 types] --> G3[3 lint] --> G4[4 unit tests]
      G4 --> G5[5 acceptance tests] --> G6[6 REQ-ID coverage]
      G6 --> G7[7 knowledge freshness] --> G8[8 path guard / ownership]
      G8 --> G9[9 doc budgets] --> G10[10 task log]
      G10 --> G11[11 every acceptance test can fail]
      G11 --> G12[12 the machine's own suites]
    end
    O --> V{exit code}
    V -->|0| M[mergeable]
    V -->|non-zero| R[not mergeable]
```

The gates that carry the most weight:

| Gate | What it refuses |
|---|---|
| **6** | a requirement with no acceptance test naming it |
| **8** | a diff touching a path its author does not own |
| **10** | a task log that dropped something `STATUS.md` recorded |
| **11** | an acceptance test that cannot fail — it must discriminate |
| **12** | the machine's own suites, so the rules cannot rot silently |

Gate commands live in `factory.conf`, not in `checks.sh`. That is how one
oracle serves every project: the script is fixed, its inputs vary.

---

## 3. Separation of duties

The binding rule, from `constitution.md`:

> **The agent that writes an artifact never accepts it.**

```mermaid
flowchart LR
    subgraph writes["writes"]
      W2[Worker] --> SRC["src/<br/>tests/unit/<br/>knowledge/"]
      QA2[QA] --> ACC["tests/acceptance/"]
      P2[Product] --> REQ["requirements/<br/>tasks/"]
    end
    subgraph accepts["accepts"]
      QA3[QA] -->|verifies| SRC
      TL3[Tech lead] -->|reviews| ACC
      HU[Human] -->|merges| TRUNK[trunk → main]
    end
```

This is enforced by **real Unix users and filesystem permissions**, not by a
line in a prompt. The worker runs as `delivery` and cannot write
`tests/acceptance/`; QA cannot write `src/`. Gate 8 then checks the same thing
a second time from the diff. "The prompt said not to" is a request;
`chmod` is not.

---

## 4. Escalation — where a question goes

```mermaid
flowchart LR
    W[Worker] -->|CLARIFY| TL[Tech lead]
    TL -->|answers from what is written down| W
    TL -->|ESCALATE:product| PR[Product]
    PR -->|answers from the hardened ask| W
    PR -->|still not decidable| HU([Human])
    HU -->|answers/CARD-NNNN.md| W

    classDef human fill:#1f6feb,stroke:#0b3c82,color:#fff
    class HU human
```

Each rung may answer **only from what is already written down**. A genuine
requirement ambiguity is never answered by a model at any tier — it terminates
with a person. That is the expensive part of the design and the point of it.

A notification reaches the human only when no agent remains above the
question. Everything else stays on the board.

---

## 5. Branch and merge model

```mermaid
gitGraph
    commit id: "trunk"
    branch story/turn-a-title-into-a-slug
    commit id: "story + criteria"
    branch feature/CARD-0001
    commit id: "worker"
    commit id: "QA tests"
    checkout story/turn-a-title-into-a-slug
    merge feature/CARD-0001 id: "Merge CARD-0001"
    branch feature/CARD-0002
    commit id: "worker"
    checkout story/turn-a-title-into-a-slug
    merge feature/CARD-0002 id: "Merge CARD-0002"
    checkout main
    merge story/turn-a-title-into-a-slug id: "merge-story"
```

- `story/<slug>` is cut from the trunk.
- `feature/CARD-NNNN` is cut from the story branch; a task's diff is measured
  against `story/<slug>`, so a task is judged only on its own work.
- `merge-task` lands a task on the story branch, and only after a tech-lead
  `APPROVE`.
- `merge-story` lands the story on the trunk, and refuses until **every** task
  on the branch records `status: merged`.
- Each task runs in its own **git worktree**, so parallel tasks cannot see or
  corrupt each other's working tree.

---

## 6. Processes

```mermaid
flowchart TB
    TG[Telegram bot<br/>user: product] -->|/newproject, /answer| FS[(Project repos)]
    SPEC[dispatch-spec.sh<br/>spec lane] --> FS
    WORK[dispatch.sh<br/>work lane] --> FS
    API[board API<br/>read-only] --> FS
    API --> UI[Web board]
    FS --> NOTIFY[lib/notify.sh] --> TG

    classDef ro fill:#0d9488,stroke:#115e59,color:#fff
    class API ro
```

- **spec lane** drives phases 1–3: harden the ask, write criteria, split tasks.
- **work lane** drives phases 4–7: build, verify, review, merge.
- **board API is read-only by design** — there is no POST, PUT or DELETE. A
  one-click wipe of a project's history does not belong behind a URL.
- **Each project carries its own copy of the machine**, committed. Nobody can
  change the rules under a story that is already running; the cost is that a
  fix reaches existing projects only via an explicit sync.

---

## 7. Why a prompt is not a constraint

Three of this system's longest outages were not reasoning failures — they were
a prompt that never arrived:

- four lines of prose carrying unescaped `"` split a role prompt into **eight**
  argv strings, so the model received a fragment and the shell executed the
  rest as commands;
- an unbounded journal inlined into one argv string exceeded
  `MAX_ARG_STRLEN` (128 KiB), so `execve` failed with `E2BIG` before the model
  was reached.

Both are mechanical, both are invisible to `bash -n`, and both are now caught
statically by a suite that runs in milliseconds with no API call. The general
lesson is recorded here because it shaped the design: **a mechanism that emits
is not a mechanism that works.** Verify the consumer, not the emitter.

---

## 8. Repository layout

| Path | Holds | Owner |
|---|---|---|
| `src/`, `tests/unit/` | the product under construction | delivery |
| `tests/acceptance/` | one file per REQ-ID, criteria verbatim | qa |
| `requirements/`, `tasks/` | the ask and the criteria | product |
| `knowledge/` | technical docs for agents, ≤800 tokens each | delivery |
| `logs/tasks/` | per-task record of what happened | delivery |
| `checks.sh`, `scripts/`, `lib/`, `hooks/` | the machine | product |
| `ui/` | the board (separate repo: `second_key_fe`) | product |

`scripts/product-owned.txt` is the authoritative ownership list; gate 8 derives
its guard from it.
