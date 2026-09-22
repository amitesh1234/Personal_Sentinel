# SETUP — the permission boundary, step by step

The commands to run, in order, on the machine that will run the factory. Everything below is
idempotent: re-running a step is a no-op, not an error.

You need **root** for steps 2–5. The scripts refuse rather than half-applying, so a step run
without `sudo` changes nothing.

Run everything from the repo root:

```bash
cd /home/root-exp/multiagent
```

---

## What this builds, and why

| Invariant | Enforced by | File |
|---|---|---|
| 3 — permissions are filesystem, not prompts | two Unix users, ownership, **the sticky repo root** | `setup/00-users.sh`, `setup/10-ownership.sh` |
| 2 — only the human merges | a `pre-receive` hook on the bare remote | `hooks/pre-receive`, `setup/30-remote.sh` |
| 5 — state lives in files, compaction is blocked | the `PreCompact` hook | `hooks/pre-compact.sh`, `setup/20-claude-config.sh` |

The one that is easy to get wrong is the **repo root**. Write permission on a *directory* grants
unlink and rename of any file in it, whatever that file's own mode says. `STATUS.md` is
`delivery`-owned and lives at the repo root, so `delivery` must be able to write `.` — and could
therefore `mv checks.sh /tmp && cp forged checks.sh`, walking straight past a perfect
`0755 product:product` on `checks.sh` itself. The fix is the **sticky bit** (`chmod 1775 .`):
`delivery` may create and delete files *it owns* and nothing else. Audit finding B2.

---

## 1 · Check what is provable before any of this

```bash
./demo/t/s7-s8-permissions.sh
```

Everything that does not need the users runs now — script syntax, list completeness, the settings
JSON, the whole `pre-receive` policy against a throwaway bare repo, the whole `pre-compact.sh`
behaviour against a throwaway worktree. The handful of live-boundary tests print **SKIP** with the
command to run by hand. They never silently pass.

## 2 · Create the users

```bash
sudo setup/00-users.sh
```

Creates `product` and `delivery`, each with a private group, and **removes `delivery` from
`product`'s group** if it is somehow in it. Also sets a git identity for `delivery`, because the
WIP commit in step 5 cannot be made without one.

Verify:

```bash
id delivery      # must NOT list 'product' among its groups
```

## 3 · Apply the ownership matrix

```bash
sudo setup/10-ownership.sh
```

Reads `scripts/product-owned.txt` and `scripts/delivery-owned.txt` — the same two lists gate 8 and
`setup/20-claude-config.sh` read, so none of the three can drift (finding B3). **Every path in
both lists must exist**; a missing path is a loud failure, not a silent skip.

What it does, in order:

1. `chown -R product:product .` — default deny. A path nobody thought about ends up closed.
2. hands `src/`, `tests/unit/`, `knowledge/`, `logs/tasks/`, `STATUS.md`, `CLAUDE.md` to `delivery`
3. re-asserts `product` ownership and `go-w` on every product-owned path
4. **`chown product:delivery . && chmod 1775 .`** — the sticky root (B2)
5. gives `.git` to group `delivery`, group-writable and setgid, so `delivery` can commit

It also hands the tool caches (`.pytest_cache`, `.mypy_cache`, `.ruff_cache`) to `delivery`, which
runs the oracle and has to write them.

Content is never touched, so running it on a dirty tree cannot destroy work in progress.

**After this step you are no longer the owner of your own repo.** The machine files belong to
`product`, so you edit `checks.sh`, `ralph.sh`, `factory.conf`, `requirements/`, `tasks/` and
`tests/acceptance/` as root (`sudo -e checks.sh`) or as `product` (`sudo -u product …`). That is
the point — invariant 3 says only a human edits the oracle — but it is a surprise the first time.
If you would rather edit them as yourself, join `product`'s group and make its paths
group-writable:

```bash
sudo usermod -aG product "$USER"          # log out and back in
sudo chmod -R g+w requirements tasks tests/acceptance docs scripts lib hooks setup \
                  checks.sh ralph.sh factory.conf
```

That stays safe **only** while `delivery` is not in group `product` — which `setup/00-users.sh`
enforces and `setup/verify-ownership.sh` checks on every run. Re-running `10-ownership.sh` reverts
the `g+w` above, so re-apply it afterwards.

Verify:

```bash
stat -c '%U %G %a' .                          # product delivery 1775
setup/verify-ownership.sh                      # the whole table
sudo -u delivery touch tests/acceptance/x      # MUST fail: Permission denied
sudo -u delivery mv checks.sh /tmp/x           # MUST fail: Permission denied  (B2)
sudo -u delivery rm .card-reqs                 # MUST fail: Permission denied
sudo -u delivery touch src/x tests/unit/x knowledge/x STATUS.md   # all succeed
sudo -u delivery rm    src/x tests/unit/x knowledge/x             # all succeed
```

## 4 · Configure Claude Code for `delivery`

```bash
sudo setup/20-claude-config.sh
# or, recommended once you have confirmed the file is accepted:
sudo setup/20-claude-config.sh --managed
```

Writes `~delivery/.claude/settings.json`:

- `permissionMode` / `permissions.defaultMode` = **`dontAsk`** — a call that matches no allow rule
  is **denied outright, never prompted**. A headless session that waits on a prompt holds the loop
  open forever, which is the failure this whole design exists to avoid.
- an explicit **allowlist** — reads, writes confined to the delivery-owned trees, and the specific
  commands the oracle is made of. There is deliberately no bare `Bash` entry.
- an explicit **deny list**, generated from `scripts/product-owned.txt`, plus `Bash(git push:*)`,
  `Bash(sudo:*)`, `WebFetch` and `WebSearch`.
- `CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000` in the session env, and again in `~delivery/.factory-env`
  which `.bashrc` and `.profile` source.
- the **`PreCompact`** hook, registered for both the `auto` and `manual` triggers.

`~delivery/.claude` stays `delivery`-owned (Claude Code keeps session state there) but is **sticky**,
and `settings.json` inside it is `product`-owned `0644` — so the agent can read its own rules and
cannot rewrite or unlink them.

**`--managed` also writes `/etc/claude-code/managed-settings.json`.** That is the only copy
`delivery` genuinely cannot get around: it owns its own home directory, so it can always rename
`~/.claude` aside and start clean. Install the managed copy once you have confirmed a session
starts correctly with the user-level file — a bad managed file affects every session on the box.

Verify:

```bash
jq . ~delivery/.claude/settings.json                      # valid JSON
sudo -iu delivery printenv CLAUDE_CODE_AUTO_COMPACT_WINDOW   # 400000  (-i: login shell)
sudo -iu delivery claude --version                        # the binary is on delivery's PATH
```

## 5 · Create the bare remote and install push protection

```bash
sudo setup/30-remote.sh                     # default: /srv/factory/multiagent.git
sudo setup/30-remote.sh /path/to/remote.git # or somewhere else
```

Creates the bare repo, installs `hooks/pre-receive`, and records two lists **in the bare repo's own
config** (read with `--local`, because `~/.gitconfig` belongs to whoever is pushing):

- `factory.admin` — `root`, `product`, and you. May push anything.
- `factory.restricted` — `delivery`. May push `refs/heads/feature/*` and nothing else, and may
  delete nothing. **Restricted beats admin**, and an account in neither list is restricted.

Then it makes the gate unbypassable: `hooks/` is `product`-owned and not group-writable, every
other directory is sticky so `delivery` cannot unlink `refs/heads/main` even by running its own
`receive-pack`, `config` is `product`-owned `0644`, and auto-gc is off so a push never tries to
rewrite `packed-refs`.

Push `main` once, as yourself:

```bash
git push origin main
```

Verify:

```bash
sudo -u delivery git push origin HEAD:main                      # MUST be rejected
sudo -u delivery git push origin HEAD:refs/heads/feature/0001   # accepted
```

## 6 · Verify the whole matrix

```bash
setup/verify-ownership.sh        # no sudo needed; prints a PASS/FAIL table, exit 1 on any FAIL
./demo/t/s7-s8-permissions.sh    # the SKIPs from step 1 now run for real
```

## 7 · Demonstrate the `PreCompact` hook actually fires

Everything above proves the hook is *correct*. It does not prove Claude Code *calls* it — a wrong
hook name, a wrong settings schema or an env var that does not reach the child all pass every test
we can write by hand. That is audit finding B5, and it is closed only by observation:

```bash
sudo -iu delivery bash -lc '
  cd /home/root-exp/multiagent &&
  CLAUDE_CODE_AUTO_COMPACT_WINDOW=20000 FACTORY_CARD_ID=CARD-0001 FACTORY_ITER=2 \
  claude -p "read every file under knowledge/ and summarise each one"'
```

The window is lowered so a short task exceeds it. What must appear **without any manual
invocation**:

```bash
git log -1 --format=%s     # WIP: card CARD-0001 iteration 2 hit context cap
grep HARDCAP STATUS.md     # the Blocked entry, with the iteration and the token count
cat .hardcap               # card= iter= tokens= trigger= commit= at=
```

`.hardcap` is the only channel `ralph.sh` has for learning the cap was hit — the hook exits 2
*inside* the `claude` subprocess, so the loop sees an exit code and possibly no JSON at all
(finding B6). `ralph.sh` reads `iter=`, acts on it, and deletes the file. If `.hardcap` is present
after this run, the loop's hard-cap branches have a real trigger.

Then clean up:

```bash
rm -f .hardcap && git reset --hard HEAD~1     # only if the WIP commit was a test artefact
```

---

## If something is wrong

| Symptom | Cause | Fix |
|---|---|---|
| `10-ownership.sh` says a path does not exist | the list and the tree disagree | create the path, or fix `scripts/product-owned.txt` — do not delete the line to make it quiet |
| `verify-ownership.sh` prints SKIP | the users do not exist | step 2 |
| `delivery` can rename `checks.sh` | the root is not sticky | re-run step 3; check `stat -c '%a' .` is `1775` |
| `delivery` can push `main` | the hook is not installed, or `factory.restricted` is unset | re-run step 5; check `git config --file <remote>/config --get-all factory.restricted` |
| a session hangs with no output | a permission prompt with nobody to answer it | check `permissions.defaultMode` is `dontAsk` in the settings file Claude Code actually loaded (`claude` → `/doctor`) |
| `WIP: card  iteration  hit context cap` | `FACTORY_CARD_ID` / `FACTORY_ITER` did not reach the hook | `ralph.sh` must export both onto the `claude` process — the hook now refuses rather than committing a blank message |
