# Repository structure, ownership and scope

**Authoritative.** Where every artifact lives, who may write it, and what each role can see.
Supersedes the layout sections in `PHASE-1-PLAN.md` and `PRD.md`.

---

## 1. The team model this mirrors

| Role | Works at | Sees | Never sees |
|---|---|---|---|
| **Product** | requirement (story) level | `docs/`, `requirements/`, `logs/product/` | **tasks** |
| **QA lead** | requirement level | same, plus writes the acceptance tests | tasks |
| **Tech lead** | requirement → task | requirements, `src/`, writes `tasks/` | — |
| **Worker (tech)** | **one task** | **one file in `tasks/`**, its REQs, `knowledge/` | other tasks, other REQs |
| **Worker (QA)** | **one task** | same file, plus the diff | other tasks, `STATUS.md` |
| **You** | everything | everything | — **only you merge** |

Product works at story level and watches it get ready. Tech lead and QA lead make sure the
requirement is thoroughly tested before it is called ready. Workers care about one task and what
makes that task complete.

---

## 2. The folders

```
docs/                    NON-TECHNICAL. For humans.            [product, qa-lead]
knowledge/               TECHNICAL. For agents.                [worker]
requirements/            REQ-IDs, EARS phrasing.               [product, qa-lead]
tasks/<story>/           Task briefs + acceptance criteria.    [tech-lead]
tests/acceptance/        The criteria, executable.             [qa-lead]
logs/product/            What happened at story level.         [product, qa-lead]
logs/tasks/              What happened at task level.          [worker]
src/  tests/unit/        The product.                          [worker]
```

Plus the machine — `checks.sh`, `ralph.sh`, `factory.conf`, `scripts/`, `lib/`, `hooks/`,
`setup/`, `.agents/` — hand-built, human-owned, permanent.

### `docs/` vs `knowledge/` — the split you asked for

| | `docs/` | `knowledge/` |
|---|---|---|
| Audience | **humans** | **agents** |
| Written by | product, QA lead | workers, as they build |
| Holds | what is changing, why, product context | how a module actually works now |
| Injected into sessions | **no** | **yes** — `index.md`, always |
| Size cap | none | **800 tok/file**, 3,000 for the index |
| Staleness gate | none | **yes** — a doc older than the code it describes fails |

They stay apart because the caps and the staleness gate must apply to the agent-facing docs and
must **not** apply to product's writing. Folding them together would make product's docs fail the
build.

---

## 3. Naming conventions

| Artifact | Path | Example |
|---|---|---|
| Story requirements | `requirements/<story-slug>.md` | `requirements/password-reset.md` |
| Story index | `requirements/index.md` | — |
| Requirement ID | `REQ-###`, **globally unique**, never reused | `REQ-014` |
| Task brief | `tasks/<story-slug>/<NNNN>-<task-slug>.md` | `tasks/password-reset/0003-token-expiry.md` |
| Acceptance test | `tests/acceptance/req_<nnn>.py` | `tests/acceptance/req_014.py` |
| Task log | `logs/tasks/<NNNN>-<task-slug>.md` | `logs/tasks/0003-token-expiry.md` |
| Story log | `logs/product/<story-slug>.md` | `logs/product/password-reset.md` |
| Concept doc | `knowledge/<area>/<concept>.md` | `knowledge/auth/reset-tokens.md` |

**`NNNN` is a global 4-digit task counter**, not per-story — so a task number identifies a task
uniquely across the whole repo, and `tasks/…/0003-*.md` pairs with `logs/tasks/0003-*.md` by
inspection.

**REQ-IDs are global too**, so gate 6 can grep for `REQ-014` across `tests/acceptance/` without
knowing which story it belongs to.

---

## 4. The task file — the worker's single input

One file. The worker opens it and has everything; it never reads `requirements/`, never sees
another task.

```markdown
---
task: "0003"
story: password-reset
title: Token expiry validation
claims: [REQ-006, REQ-007]
files: [src/auth/reset_tokens.py, src/auth/validator.py]
tier: 1
depends_on: ["0002"]
---

## What this task does
Plain description. Enough context to work without reading the rest of the story.

## Requirements claimed

### REQ-006
WHEN a reset token is older than 30 minutes
THE SYSTEM SHALL reject it with 401.

**Acceptance criteria**
- An expired token returns 401, not 500 and not a silent re-send
- The expiry boundary is inclusive at exactly 30:00
- Clock skew within 60s is tolerated

**Test:** `tests/acceptance/req_006.py`

### REQ-007
...

## Out of scope
Things a reader might assume belong here and do not. Name them.

## Done when
`./checks.sh` exits 0.
```

**Acceptance criteria live here, in prose** — that is what tells the worker what to satisfy.
**The test decides whether it did.** Both, always: prose alone cannot exit nonzero, and a test
alone does not explain intent. The `Test:` line ties them together, and gate 6 enforces that every
claimed REQ-ID has one.

**`tasks/` is product-owned. The worker reads it and cannot write it** — an agent that can edit its
own task definition can redefine what it is accountable for.

---

## 5. `logs/` — the audit trail

Immutable after merge. **Not injected into any session** — zero token cost unless something greps
them. This is what makes fifty tasks of history free on task fifty-one.

### `logs/tasks/<NNNN>-<slug>.md` — written by the worker

Pairs 1:1 with the task brief. Full contract in `HANDOVER-SPEC.md`. Sections: what changed · why
this approach · **rejected approaches** · requirements satisfied (REQ → test) · assumptions made ·
knowledge docs touched · watch out for.

**`Rejected approaches` is the section that earns this folder.** *"Moved the expiry check into
middleware → broke `test_session_persistence` (tests/unit/test_session.py:88)"* is true for about
four minutes inside one agent's head. Captured here, it stops a different task re-walking the same
dead end six months later. It cannot be backfilled.

### `logs/product/<story-slug>.md` — written by product / QA lead

One file per story, a section per REQ-ID. Records which tasks satisfied it, decisions taken and
rejected at requirement level, `[CLARIFY]` questions and their answers, when it was called done.

In Phase 1 this is written by hand at story close. It is not gated — there is no story-completion
event in the machine yet.

### The pairing

```
tasks/password-reset/0003-token-expiry.md   ← what we ASKED FOR
logs/tasks/0003-token-expiry.md             ← what HAPPENED
```

Same number, same slug, side by side, both immutable. That is one task's full audit trail without
opening git.

---

## 6. Ownership matrix

| | `docs/` | `requirements/` | `tests/acceptance/` | `tasks/` | `src/` `tests/unit/` | `knowledge/` | `logs/product/` | `logs/tasks/` |
|---|---|---|---|---|---|---|---|---|
| Product | **W** | **W** | — | — | — | r | **W** | r |
| QA lead | **W** | **W** | **W** | — | — | r | **W** | r |
| Tech lead | r | propose only | — | **W** | r | r | r | r |
| Worker (tech) | r | r *(own REQs)* | r | r | **W** | **W** | — | **W** |
| Worker (QA) | r | r *(own REQs)* | r | r | — | r | — | r |
| You | W | W | W | W | W | W | W | W |

**Product never appears in `tasks/`.** **No role writes what accepts its own work.**

Unix ownership in Phase 1 collapses this to two users: `product` owns `docs/`, `requirements/`,
`tests/acceptance/`, `tasks/`, `logs/product/` and the machine; `delivery` owns `src/`,
`tests/unit/`, `knowledge/`, `logs/tasks/`, `STATUS.md`.

---

## 7. What is injected into an agent session

| Always | On demand | Never |
|---|---|---|
| `knowledge/index.md` · `CLAUDE.md` · `constitution.md` · the role prompt | this task's file · the REQ text it claims · `knowledge/<module>.md` for touched modules · `STATUS.md` | other tasks · other REQs · `docs/` · `logs/` unless grepped · other workers' `STATUS.md` |

Every injected token is paid on **every round of every task, forever.** That is why `logs/` and
`docs/` are out of the always-loaded set, and why `knowledge/` carries a hard cap.

---

## 8. Flow

```
1  Product + QA lead   requirements/<story>.md          REQ-IDs, EARS
2  QA lead             tests/acceptance/req_###.py      one per REQ, FAILING, without reading src/
3  Tech lead           tasks/<story>/<NNNN>-*.md        allocates REQs to tasks; splits via [SCOPE]
4  You                 approve                          draft → submitted
5  Worker tech + QA    loop on ONE task                 until checks.sh exits 0
6  Worker              logs/tasks/<NNNN>-*.md           what happened, what was rejected
7  You                 review diff + task log           merge
8  repeat 5–7 per task
9  Product + QA lead   logs/product/<story>.md          story called done
```

**Step 2 before step 3 is not negotiable.** A test written after the implementation exists tests
the code that is there rather than the requirement that is not — the original production bug,
reproduced inside QA.

**Story-level verification is continuous, not a step.** Every task runs the **full** acceptance
suite on every round, so by the time the last task merges, every REQ-ID in the repo has passed on
it. Step 9 is you judging whether the requirement *set* was complete — judgement, not a gate.
