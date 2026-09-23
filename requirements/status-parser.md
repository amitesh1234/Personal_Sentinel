---
type: Story
title: STATUS.md parser
description: A Python reader for STATUS.md, so Phase 2 tooling can work with it structurally.
---

# Story: STATUS.md parser

`STATUS.md` is the only thing crossing between fresh agent sessions, and every
piece of Phase 2 tooling needs to read it: the metrics tool counts Done items,
the ledger extracts rejected approaches, the handover generator copies sections
across. Today each would re-implement the parsing in shell.

## Requirements

**REQ-001** — WHEN given the path of a `STATUS.md` file
THE SYSTEM SHALL return a mapping of each `### ` section name to the list of its
body lines, with blank lines and HTML comments removed.

**REQ-002** — WHEN the file is missing any of the seven required sections
THE SYSTEM SHALL raise `MissingSection` naming every absent section.
