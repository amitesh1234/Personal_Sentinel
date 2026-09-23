---
type: Story
title: Loop log reader
description: Phase 2 tooling — loop log reader.
---

# Story: Loop log reader

## Requirements

**REQ-007** — WHEN given a `ralph.sh` console log
THE SYSTEM SHALL return the peak context tokens for each round, in round order.

**REQ-008** — WHEN the log contains no rounds
THE SYSTEM SHALL return an empty list rather than raising.
