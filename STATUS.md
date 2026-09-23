# STATUS.md

Working memory for one card, across fresh contexts. **Written continuously, not at the end** — a
round that hits the context cap should cost almost nothing, and it only does if this file is
already current.

Linted by `scripts/status-lint.sh` before every round.

### Card
CARD-0001 · REQ-001 REQ-002

### Done
<!-- every item needs a 7+ char commit SHA -->

### Remaining
- [ ] implement src/factory/status.py so both acceptance tests pass

### Rejected approaches
<!-- NEVER trimmed, under any circumstance. Every entry must name an OBSERVABLE failure:
     a test name, a file:line, or an error string. "didn't work" fails the lint.
     Losing this section costs the next round the same tokens all over again. -->
- none

### Assumptions
<!-- each entry carries [ASSUME:P2:REQ-###]. Unacknowledged assumptions block the merge. -->
- none

### Blocked
<!-- [CLARIFY:P1:REQ-###] here stops the loop immediately. Stopping is free; guessing is not. -->
- none

### Next single action
Read tasks/status-parser/0001-parse-status.md, then write src/factory/status.py.
