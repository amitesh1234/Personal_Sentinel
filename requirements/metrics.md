---
type: Story
title: Measurement reader
description: Phase 2 tooling — measurement reader.
---

# Story: Measurement reader

## Requirements

**REQ-003** — WHEN given the path of `measurements.csv`
THE SYSTEM SHALL return one typed record per task, with the four headline
numbers as integers and the free-text columns as strings.

**REQ-004** — WHEN a required column is absent from the header
THE SYSTEM SHALL raise `MalformedMeasurements` naming every missing column.
