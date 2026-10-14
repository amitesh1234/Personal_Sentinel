---
type: Runbook
title: Bring the stack up after a reboot
description: The five long-running processes, one command, and why each runs as the user it does.
tags: [runbook, howto, operations]
timestamp: 2026-10-14T04:30:00Z
---

# Runbook · Bring the stack up after a reboot

```bash
./setup/up.sh            # start whatever is down
./setup/up.sh --status    # just look
```

Idempotent, so run it when you are unsure what is up — which is the state a reboot leaves you in.
Nothing in it kills anything.

## What is running, and as whom

| Service | User | Why that user |
|---|---|---|
| web board, port 8137 | `product` | serves `requirements/`, `tasks/`, `answers/` — product's files |
| work dispatcher | `delivery` | starts workers, which write `src/` and `tests/unit/` |
| spec dispatcher | `product` | runs `product.sh` and `qa-lead.sh` |
| Telegram bot | `product` | writes stories and answers |
| cloudflared tunnel | the operator | owns no project files and needs none |

Config survives a reboot (`~product/.config/factory/`). `/tmp` does not, so every log starts empty
and **the tunnel hostname is new** — trycloudflare mints one per run, so the previous URL is dead.
`up.sh` reads the new one back out of the log rather than remembering it.

## Two traps this script exists to avoid

**The redirect belongs to the target user.** `sudo -u product cmd > /tmp/ui.log` opens the log as
the *caller*, and that file is product's from the last run: permission denied, nothing starts, and
the stale log still holds the previous run's success line. So it reads as up when it is not.

**A matcher finds the launcher as well as the service.** `pgrep -f` matches the
`sudo … bash -c "…"` wrapper too, and that wrapper exits moments later — so `kill $(pgrep …)`
reports success against a pid that was going to die anyway while the service keeps running. The
distinction is not "is it a shell": the dispatchers really are bash. It is whether the shell was
given an inline `-c` string (launcher) or a script file (service).

Related: [[runbooks/run-a-card-by-hand.md]]
