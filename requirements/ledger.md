---
type: Story
title: Decision ledger rows
description: Phase 2 tooling — decision ledger rows.
---

# Story: Decision ledger rows

## Requirements

**REQ-009** — WHEN given a directory of task logs
THE SYSTEM SHALL emit one ledger row per task carrying id, req_ids and status.

**REQ-010** — WHEN two logs claim the same task id
THE SYSTEM SHALL raise `DuplicateTask` naming the id and both files.
