# Patches to Re-apply After Upstream Sync

**Created:** 2026-06-02 (pre-sync reference) · **Rewritten:** 2026-12-03 (post-sync, measured) · **Updated:** 2026-12-29 (post-sync, measured, upstream v1.0.6)
**Purpose:** the exact residual delta of our fork against upstream, for re-application after each merge.

**Authority:** the numbers below are the measured output of
`git diff a789234d31 HEAD -- Dockerfile docker/main-wrapper.sh .gitattributes`
(upstream head `a789234d31`, upstream `v0.23.6` / `canary.20261203T070141Z-v0.23.6`),
measured on 2026-12-03 after the `sync/2026-12-03` merge. **29 insertions, 2 deletions
across 3 shared files.** Everything else of ours is a file upstream does not ship
(§ 4), so it survives a merge untouched.

> **Re-measured 2026-12-29** after the `sync/2026-12-29` merge (upstream `a892beb8c6c`, v1.0.6):
> `git diff --numstat upstream/main...HEAD` on the branch = **169 files, 40 310 insertions,
> 4 deletions**; **seven** of those files are genuine patches on files upstream still ships
> (§ 0 below), **111** are stale copies of files upstream deleted, **50** are fork-owned.
> The §1-§3 diffs are unchanged (they are the same lines, re-measured); **two new members
> joined the patched set** (`.gitignore`, and the previously undocumented
> `agent/subdirectory_hints.py` patch).

## 0. The patched set after the 2026-12-29 sync (v1.0.6) — measured

| file | delta | section | what |
| --- | --- | --- | --- |
| `Dockerfile` | +8 | § 1 | CRLF strips + the two `cont-init.d` COPY lines |
| `docker/main-wrapper.sh` | +17/−2 | § 2 | `.env` load, venv activation, cwd guard |
| `.gitattributes` | +4 | § 3 | a 3-line comment + `.env.example text eol=lf` |
| `.gitignore` | **+11** | § 0.1 | the seat's secret and scratch rules |
| `agent/subdirectory_hints.py` | **+32/−1** | § 0.3 | **`_resolve_working_dir`** — the deleted-cwd guard |
| `scripts/check_no_tmp_literals.py` | +5 | § 5a | three seat `_BASELINE` entries (PR #26) |
| `pyproject.toml` | +1/−1 | § 0.4 | the stamp (`1.0.6+seat.20261229`) |

`.gitmodules` (the tinker-atropos declaration) is **not** a patch on an upstream file: upstream
ships none today, and ours is byte-identical to its last version ⇒ it is a **stale copy**
(§ 0.5), carried with the `tinker-atropos` submodule. The pointer measured at the 29/12 merge:
`65f084ee8054a5d02aeac76e24ed60388511c82b`. **Commit inside the submodule first, push, then bump
the pointer** (global git rule).

### 0.1 `.gitignore` (+11)

`roosync-cluster/config/.env.secrets`, `.playwright-mcp/`, `.env.secrets`, `.tmp/`,
`scratchpad_*`, `C:Users*` — the seat's **secret** and **scratch** rules. **Re-apply at each
sync**: upstream may re-add a pattern that shadows ours (a re-added `.tmp/` rule would silently
swallow the lane's scratch directories; an un-ignored `.env.secrets` would put a token in the
image context — the `.dockerignore` also excludes it).

### 0.3 `agent/subdirectory_hints.py` (+32/−1) — **previously undocumented**

`_resolve_working_dir(working_dir)`: a long-running gateway whose process cwd was deleted (cron
review workdirs under a tmp prefix) used to raise `FileNotFoundError` **at tracker construction**,
killing every cron job; on Windows even the explicit-working-dir branch needs the guard
(`Path.resolve()` consults `os.getcwd()` via `ntpath.realpath`). Fallback = the persistent
Hermes home. The regression test is the fork's class `TestDeletedProcessCwd` in
`tests/agent/test_subdirectory_hints.py` (+32 lines) — upstream rewrote that test file on 28/12
(3 commits), so the merge kept **both** (upstream's file + the fork's class appended).

**This patch was missing from this document until 2026-12-29** — it had been carried across
merges by luck, not by the file. Any future upstream change to that file is a **conflict of
content** (upstream touched it 3× on 28/12) — resolve by keeping both sides and re-running the
fork's test class.

### 0.4 The stamp (`pyproject.toml`)

`version = "1.0.6+seat.20261229"` — applied in its own commit after the merges, never as part of
a merge resolution (a merge must not carry a version bump).

### 0.5 The 111 stale paths and the 50 fork-owned ones

Stale = upstream deleted the file, the fork keeps the last upstream version, **byte-identical**
(`environments/` 43, `roosync-cluster/` 35, `tools/` 6, `tests/` 5, `.claude/` 9,
`optional-skills/` 4, `contributors/` 4, `docker/` 2, `rl_cli.py`, `.gitmodules`,
`tinker-atropos`). Fork-owned = the `roosync-cluster/` tree, the prompts, the cron guard, the
docs. **No deletion without a preservation proof** — the 03/12 sync kept them too.

### 0.6 Hotfixes: the rule that the 29/12 sync had to apply

A hotfix on an image file is **void** the moment upstream changes that file: the restore script
applies it only while the image file still carries its pre-hotfix sha256. On v1.0.6 this bit the
`gateway/run_runtime.py` patch (the seat's `state.db` link would be refused at every boot) ⇒
**rebase before the recreate**, in a new `roosync-cluster/hotfixes/<date>/` directory **and** a new
section in `hermes-restore-config.sh` (§ 8d-ter), the old section kept for the old image.
Procedure in the seat's rules fiche, section 11.


**Corrections vs the 2026-06-02 version of this file (measured 2026-12-03):**

| Stale claim | Measured truth |
| --- | --- |
| `012-roosync-backup` | the file is **`014-roosync-backup`** (the set is `013-roosync-restore`, `014-roosync-backup`, `015-supervise-perms`, `02-reconcile-profiles`) |
| main-wrapper.sh "full patched file content" + shebang `#!/command/with-contenv sh` | upstream now ships **its own** rehydration: shebang `#!/bin/sh` plus a self re-exec `exec /command/with-contenv sh "$0" "$@"` (line 27) and `export HOME=/opt/data` (line 65). **Our shebang and HOME patches are obsolete** — nothing to re-apply for them. |
| "our 4 fork patches" | 3 shared files + our own files (§ 4) |

---

## 1. Dockerfile — 8 insertions (measured)

```diff
 COPY docker/s6-rc.d/ /etc/s6-overlay/s6-rc.d/
+# Strip CRLF from s6-overlay files (Windows git checkout may introduce \r)
+RUN find /etc/s6-overlay/s6-rc.d -type f -exec sed -i 's/\r$//' {} +

 COPY --chmod=0755 docker/cont-init.d/015-supervise-perms /etc/cont-init.d/015-supervise-perms
 COPY --chmod=0755 docker/cont-init.d/02-reconcile-profiles /etc/cont-init.d/02-reconcile-profiles
+# RooSync: auto-backup critical files before restore
+COPY --chmod=0755 docker/cont-init.d/014-roosync-backup /etc/cont-init.d/014-roosync-backup
+# RooSync: restore custom deployment config from persistent volume
+COPY --chmod=0755 docker/cont-init.d/013-roosync-restore /etc/cont-init.d/013-roosync-restore
+# Strip CRLF from cont-init.d scripts (Windows git checkout may introduce \r)
+RUN find /etc/cont-init.d -type f -exec sed -i 's/\r$//' {} +
```

**Why each line exists (all measured on the ai-01 seat):**

- the two CRLF strips: `s6-rc-compile` fails with "invalid type" on CRLF, and `/init`
  execs the cont-init.d scripts directly;
- the two COPY lines install our own scripts (the shim and the auto-backup).

**Verification in the built image (2026-12-03):** `/etc/cont-init.d/` contains `013` and
`014`; **zero CRLF** in any shipped script of the image.

---

## 2. docker/main-wrapper.sh — 19 insertions (measured)

Our residual delta is now only the `.env` load, the venv activation, and a cwd guard:

```diff
 cd /opt/data
+
+# Load persistent .env (tokens, API keys) so they're available to the gateway
+# and its child processes (cron terminal tool, gh CLI calls).
+if [ -f /opt/data/.env ]; then
+    set -a
+    # shellcheck disable=SC1091
+    . /opt/data/.env
+    set +a
+fi
+
+# shellcheck disable=SC1091
+. /opt/hermes/.venv/bin/activate
+
 # Restore the original working directory before handing off to
 # the user's command so `hermes chat` starts in the Docker -w
-# directory, not /opt/data.
-cd "$_hermes_orig_cwd"
+# directory, not /opt/data.  Skip if the target is /root or
+# inaccessible to the hermes user (s6 starts with PWD=/root).
+if [ "$_hermes_orig_cwd" != "/root" ] && [ -d "$_hermes_orig_cwd" ]; then
+    cd "$_hermes_orig_cwd"
+fi
```

**Why:**

- `.env` load — the tokens live in the volume (`/opt/data/.env`), not in the image;
  the gateway and its cron children need them;
- venv activation — the image's `hermes` entry point needs the venv on PATH;
- cwd guard — upstream restores `$HERMES_ORIG_CWD` verbatim, but s6 starts with
  `PWD=/root`, which the hermes user (UID 10000) cannot enter ⇒ the wrapper would
  die on a permission error.

**No shebang / HOME patch to re-apply** — upstream owns them now (§ table above).

---

## 3. .gitattributes — 4 insertions (measured)

```diff
 docker/entrypoint.sh text eol=lf
+# Copied into the volume as the default .env on first boot, then SOURCED by
+# docker/main-wrapper.sh under `set -e`: a CRLF blank line is the command "\r"
+# -> "not found" -> gateway crash loop (Windows checkout, ai-01 seat 2026-10-14).
+.env.example text eol=lf
```

**Why:** a CRLF blank line in a `set -a`-sourced `.env` is the command `\r`
⇒ "not found" ⇒ gateway crash loop. Measured on the ai-01 seat 2026-10-14.

---

## 4. Files upstream does not ship — they survive a merge untouched

- `docker/cont-init.d/013-roosync-restore` — shim that invokes `/opt/data/restore-config.sh`
- `docker/cont-init.d/014-roosync-backup` — auto-backup of critical files on boot (before restore)
- `roosync-cluster/scripts/hermes-restore-config.sh` — boot-time restore of the seat's
  deployment config (providers, tokens, MCP servers, cron format, gh auth, kanban patch)
- `roosync-cluster/scripts/hermes-backup-essentials.ps1` — host-side preservation backup

**Re-apply = nothing.** But they must be *checked*: `hermes-restore-config.sh` patches
paths in upstream code, and upstream moves paths.

---

## 5a. `scripts/check_no_tmp_literals.py` — fork `_BASELINE` block (2026-12-22, PR #29)

Upstream ships the whole-tree literal `/tmp` gate with a one-file baseline
(`website/docs/getting-started/nix-setup.md`). On a clean `git archive` of `main`
(`16e747a898`, 17 863 files) the script itself exits **1 with 43 flagged lines**
(44 hits on `--all`, including that one upstream baseline entry). **29 of the 43
are in files this fork owns or edits**, not upstream: `hermes-restore-config.sh`
23, `CLAUDE.md` 4, `hermes-lifecycle-test.sh` 2. Only 14 belong to the synced
upstream snapshot. The earlier "40 upstream, 3 in `roosync-cluster/`" figure was
wrong.

**Fork drift:** an exact-count `_BASELINE` entry per file, added as a separate
block between the upstream entry and the closing brace (`# --- jsboige/hermes-agent
fork (2026-12-22, PR #29) ---`). No `no-tmp: ok` marker on those 43 lines: the
restore script writes part of its config through heredocs, where an inline
marker would end up in the generated file, and the upstream lines are not ours
to vouch for. The gate still covers the whole tree — a new literal, or one more
in a listed file, fails; `--strict-baseline` fails on an overstated count too.

**Re-apply at each upstream sync:** re-scan on a clean export (see below) and
prune every entry reported stale, or add counts upstream has introduced. Keep
the entry as long as the line exists. `--print-baseline` prints the current
counts for that refresh.

**`seat/ai-01` extra entries (PR #26):** six lines in three harness documents
that only that branch carries — `.claude/cron-surveillance-prompt.md` 3,
`roosync-cluster/docs/SEAT-AI-01.md` 2,
`roosync-cluster/prompts/hermes-notebook-audit.prompt.md` 1. They sit **before**
the upstream entry, away from PR #29's appended block, so the two branches
merge cleanly (`git merge-tree --write-tree` rc=0, measured 2026-12-22).

**Measured on exports, running the script itself, not the host module:**
PR head `3956154fed1` = rc 1 / 43 lines; with the baseline block = rc 0, no
advisory, `--strict-baseline` rc 0, `--all` still 44; negative control (one new
`/tmp` in a clean file) = rc 1 in all three modes; 24 unit tests pass.

**Instrument gotcha (measured 2026-12-22):** `_git_ignored(root)` calls
`git ls-files --others --ignored --exclude-standard`. Exporting the tree inside
the repo's ignored `.tmp/` makes **every** file read as ignored ⇒ a fake 0-hit
"clean" result. Measure under `%TEMP%`, assert `git rev-parse
--is-inside-work-tree` fails there and that >10 000 files were extracted.

---

## 5b. Windows `core.filemode=false` — shebang edits silently drop `+x`

Measured 2026-12-22 on PR #29: changing `#!/bin/bash` to `#!/usr/bin/env bash`
through a Windows index turned the three upstream `environments/benchmarks/
{tblite,terminalbench_2,yc_bench}/run_eval.sh` from **100755 into 100644**, while
the PR text claimed "line 1 only". Their documented invocations all use
`bash <script>`, so no observed outage — but upstream's direct-execution
interface was dropped. Restored with a mode-only commit (three modes, identical
blobs).

After any script edit done on this seat, check `git diff-tree -r origin/main
HEAD` for mode deltas before pushing; `git diff` from a checkout with
`core.filemode=false` shows them, but only if you look at the header lines.

---

## 5. Known gaps in `hermes-restore-config.sh` (measured 2026-12-03, NOT regressions)

| Site | Fact (measured 2026-12-03) | Effect |
| --- | --- | --- |
| lines 65-69 | `yq` is **absent from the image** ⇒ the `sed` fallback (line 68) applies; that fallback only *replaces* an existing `api_max_retries:` line, it never inserts one. The key is **ABSENT from every config backup** (10 snapshots, 12-02 09:33Z → 12-03 17:04Z) | the intended `agent.api_max_retries = 7` has **never landed**; the code default applies (`agent/agent_init.py:1252` → `int(_agent_section.get("api_max_retries", 3))` ⇒ **3**). **Pre-existing** — absent from the pre-sync backups too, not a sync regression |
| lines 73-92 | the patched call site moved upstream to `agent/turn_recovery.py:1513`; the script greps `/opt/hermes/agent/conversation_loop.py` for the literal `jittered_backoff(retry_count, base_delay=2.0, max_delay=60.0)` — that literal is in `turn_recovery.py` and **absent from `conversation_loop.py` in BOTH images** (measured in the stopped old container `hermes-pre-sync-20261203`, image `hermes-agent:sync-20261118`) | the 429 backoff tuning (base 5 s, cap 120 s) is **inert**. **Pre-existing** — identical in the 11-18 image, not a sync regression |
| line 254 | comment references `tools/mcp_tool_server_run.py`; upstream moved it to `tools/mcp/server_run.py` (measured: old path absent, new path present) | stale reference only; fix the comment |

**These are gaps in our own script, not in the merge.** They belong to a separate
chantier (retune the call site + make the retry key land); they are listed here so
the next sync does not re-discover them as new.

---

## 6. Upstream behaviours that changed under us (v0.23.6, 2026-12-03)

- **Gateway log moved**: `~/.hermes/logs/gateway.log` → **`~/.hermes/logs/gateways/default/current`**
  (s6-log directory). The old file is frozen at its last write. Any watcher that greps
  the old path will read a **stale** file and may report a false "gateway up" — a
  false positive measured on 2026-12-03.
- **Config schema migration 0 → 56** (the 2026-11-18 image migrated 0 → 54). The restore
  script rewrites `config.yaml` at each boot, so this migration runs on **every** boot
  and keeps a `config.yaml.pre-docker-migrate.<ts>` backup — a rotation, not a one-way
  mutation (rollback to the old image re-runs 0 → 54).
- **Default plugins install in the background** at boot (`qqbot`, `weixin`), ~6 s, logged
  in `logs/default-plugins.log`; the gateway serves each platform as it lands.
- **`tools/environments/*` → `terminal_backends/`** — the old paths survive as generated
  shims (`# Generated by scripts/move/generate_shims.py; do not edit.`). Do not edit them.
- **The in-tree MCP catalog was deleted upstream** (`refactor!: delete the in-tree MCP
  catalog (#148223)`) — the seat's MCP servers are written into `config.yaml` by
  `hermes-restore-config.sh` (`mcp_servers:` at lines 266 and 333), not read from the
  deleted catalog.

---

## 7. Not a v0.23.6 change — where the gateway log really is (measured 2026-12-03)

The gateway's platform / MCP / cron lines are in **`docker logs hermes`** (WARNING-level
loggers on stderr). The s6 log file `~/.hermes/logs/gateways/default/current` carries only
the banner and the compression warnings; that directory **already existed under the
2026-11-18 image** (files there since at least 27/11). `~/.hermes/logs/gateway.log` is no
longer written at all.

A watcher that greps `gateway.log` reads a **frozen** file and can report a false "gateway
up" (measured on 2026-12-03). The instrument for "is the gateway connected" is
`docker logs hermes`.
