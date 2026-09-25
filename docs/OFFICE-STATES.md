# The office: metric → face → movement

Three phases, defined before any of them is built. The order matters: a face
chosen before the metric is decoration, and decoration on a status board is
worse than nothing because people learn to ignore it.

---

## Phase 1 — the metric

### Inputs, all observable

Nothing here is a judgement. Each is counted from a file or a log.

| Signal | Source | What it means |
|---|---|---|
| `queue` | non-merged tasks assigned to this desk | how much is in hand |
| `cycles` | max `review_cycles` across them | is work going in circles |
| `rounds` | max `ralph.sh` rounds on the active task, from `.ralph/<ID>.log` | is one task struggling |
| `questions` | tasks with an unanswered `[CLARIFY]` | waiting on a person |
| `errors` | tasks that stopped — `failed`, `stalled`, `too-big` | something broke |

### State, in strict precedence

The first match wins. Precedence, not a score, because a desk with one broken
task and four healthy ones is a desk with a broken task.

| # | State | When | Meaning |
|---|---|---|---|
| 1 | `broken` | `errors ≥ 1` | a task stopped. Needs a person, now |
| 2 | `waiting` | `questions ≥ 1` | asked a question, cannot proceed |
| 3 | `stressed` | `cycles ≥ 2` or `rounds ≥ 3` or `queue > 3` | going in circles, or buried |
| 4 | `working` | `queue ≥ 1` | in hand, progressing |
| 5 | `ready` | `queue = 0` | capacity |

### The distinction that matters most

**`waiting` is not `broken`.** A worker that stopped to ask a question is doing
the single thing this whole system was built to make it do. If that rendered as
anger, you would learn to dread the correct behaviour and the agent would learn
nothing — but you would stop reading the board.

`broken` is red and demands you. `waiting` is blue and *invites* you. They are
different feelings on purpose.

### Thresholds

`cycles ≥ 2` — one defect round is normal; two is an argument.
`rounds ≥ 3` — over half of `MAX_ITER`, with nothing merged yet.
`queue > 3` — four things on one desk is already a queue you should have seen.

All read from `factory.conf`, never hardcoded in the view.

---

## Phase 2 — face and colour

Computed on the server with the state. The view renders; it never decides.

| State | Badge | Colour | Lamp | Pose |
|---|---|---|---|---|
| `ready` | ☕ | green | steady green | upright, hands away, mug |
| `working` | ⚙️ | neutral | steady green | upright, hands at keyboard |
| `stressed` | 🔥 | **orange** | steady amber | hunched, head down, paper stacked |
| `waiting` | ❓ | **blue** | slow blue pulse | turned out, looking at you |
| `broken` | ⛔ | **red** | fast red pulse | leaning back, hands off |

**Not faces.** The first version used 🙂 😐 😣 🤔 😠, which at the size the office
actually renders on a laptop are five yellow circles differing only in the
eyebrows — the first detail a small glyph loses. These differ in silhouette
first and hue second, so the state reads at a glance and still reads in a
greyscale screenshot.

Three rules:

- **The face is DOM, never painted.** A glyph drawn into the canvas blurs under
  `image-rendering: pixelated` and no screen reader can reach it.
- **The pose carries the state too.** A state you can only read from a caption
  is a state nobody reads — the silhouette must differ from across the room,
  because that is the distance you will actually look from.
- **Colour is never the only channel.** Face, pose and caption all say it, so
  the board still works for a colour-blind reader and in a screenshot.

---

## Phase 3 — movement

**One movement, and it fires on a real event.** When a task is reassigned, the
figure walks from the old desk to the new one, then sits.

- It animates a **transition that happened**, not ambience. `SCENE.md` is right
  that invented motion is a lie told in pixels: a floor where people wander
  looks busy whether or not anything moved.
- The walk is triggered by an `[ASSIGN]` line appearing in `review/<NNNN>.md` —
  the journal the queue already writes. No new state.
- It is the **only** animation besides the andon pulse. No idle fidgeting, no
  typing loops, no head bobbing.

---

## Liveness — the stale office

The office is only worth trusting if you can tell when it has stopped being
true. A board frozen on old data is more dangerous than a blank one, because it
looks fine.

**Transport: Server-Sent Events, not webhooks.** A webhook is a server calling a
server; a browser cannot receive one. SSE is one-way push — which matches a
read-only view exactly — it reconnects on its own, and it needs no dependency
beyond what is already here.

**When the stream drops:**

1. The whole scene goes **greyscale**, instantly. Not a banner you can miss —
   the entire picture stops looking live, which is the point.
2. A caption says when the data is from: *"last updated 3 minutes ago"*.
3. A **Reconnect** button appears, centred.
4. The faces keep their last state but the lamps stop pulsing — a pulsing lamp
   on stale data claims something is happening right now.

Greyscale rather than a toast because a toast is a thing you dismiss, and a
dismissed warning on a stale board is how you end up acting on yesterday.
