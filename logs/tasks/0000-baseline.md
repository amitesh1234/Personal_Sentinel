---
type: Handover
card: "0000"
title: Baseline scaffold
req_ids: [REQ-000]
branch: main
commits: []
files_changed: 0
status: scaffolded
---

## What changed
setup/scaffold.sh created the invariant factory structure inside this
repository: requirements/, tasks/, logs/, docs/, knowledge/, src/ and both test
trees, plus factory.conf and the baseline REQ-000 acceptance test that makes
`checks.sh` green on a fresh main meaningful from the first commit.

## Why this approach
Everything lives in one git repository because a second location is a second
source of truth that can disagree with git, needs backing up, can be down, and
produces rows that never appear in a PR diff. The per-project variation is
confined to factory.conf so that checks.sh stays byte-identical everywhere.

## Rejected approaches
- none

## Requirements satisfied
- REQ-000 → tests/acceptance/baseline/test_req_000.py

## Assumptions made
- none

## Knowledge docs touched
- knowledge/modules/projects.md
- knowledge/modules/telegram-topics.md
- knowledge/modules/telegram.md
- knowledge/modules/telegram-progress.md
- knowledge/modules/telegram-spec-stage.md

## Watch out for
This log describes the scaffold itself, not a piece of product work. It exists
so that task 0000 satisfies gate 10 exactly as every later task must, rather
than gate 10 carrying a special case for the first commit — a gate with an
exemption is a gate with a route around it.
