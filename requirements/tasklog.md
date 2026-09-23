---
type: Story
title: Task log index
description: Phase 2 tooling — task log index.
---

# Story: Task log index

## Requirements

**REQ-005** — WHEN given a directory of task logs
THE SYSTEM SHALL return one entry per log — task number, title and REQ-IDs —
sorted by task number ascending.

**REQ-006** — WHEN a log's frontmatter cannot be parsed
THE SYSTEM SHALL raise `MalformedLog` naming the offending file.
