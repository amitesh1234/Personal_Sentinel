# How the four numbers are recorded

Definitions fixed **in advance**, so they cannot be renegotiated once the
numbers turn out inconvenient. That is the entire point of writing them now.

| Column | Definition |
|---|---|
| `wall_clock_to_merged_min` | From `ralph.sh` launch to the merge commit. Includes time blocked waiting on you |
| `your_review_min` | Minutes spent reading the diff and the task log. **The bottleneck — if this rises, stop adding components** |
| `rework_cycles` | Times the task went back after reaching a PR |
| `post_merge_defects_14d` | Defects found in merged code within **14 days**. Recording 0 an hour after merge means nothing, which is why the window is stated |
| `interventions_after_launch` | **Any human action after launch other than merging.** Answering a `[CLARIFY]` counts |

## The tension between criteria 11 and 12, stated now

Criterion 11 wants **≥3 of 5 with zero intervention**. Criterion 12 wants
**≥1 task to raise a `[CLARIFY]`**. Answering a clarification *is* an
intervention — so the clarifying task cannot be one of the three clean ones.

Five tasks therefore need ≥1 clarify and ≥3 clean, leaving **exactly one task
of slack**. Noted here rather than discovered at the end.

## The baseline

The same five tasks done by hand, timed. Without it there is nothing to
compare against and the four numbers are decoration.

## The stopping rule

**If review minutes rose and wall-clock did not meaningfully fall, the verdict
cannot be GO.** Agreed before the data exists.
