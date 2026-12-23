# Offline prune of a Hermes seat's `state.db`

Tool of the ai-01 seat (harness lane), written for Q17 on 2026-12-23: the seat's session store had
grown to **5.63 GB**, and the user approved a short stop plus a **14-day retention**. The purge and
the VACUUM are done by **Hermes' own code** (`session_retention.run_auto_prune_and_vacuum`, the same
call the gateway's housekeeping makes), not by ad-hoc SQL.

**This tool stops the bot.** It is an operator gesture, not a cron.

| File | Where it runs | What it does |
|---|---|---|
| `apply.py` | host (Windows here, any OS with Docker + PyYAML) | waits for a quiet minute, stops the container, backs up, drives the prune, replaces the base, adds the config block, restarts |
| `prune_apply.py` | inside a throwaway container | the native prune + VACUUM on a **copy** of the base, with `integrity_check` before and after, and the on-disk journal mode put back to `delete` |
| `sandbox_test.py` | host | the whole driver against a scratch volume, with a fake container; also the forced-failure/rollback path |

## Why a throwaway container rather than an in-place VACUUM

The seat's `state.db` lives on a **Docker Desktop host bind mount (9p)**: a VACUUM rewrites every page,
and on that filesystem its duration is not predictable (hours, against a bot that then cannot write).
So the base is copied into a one-off container with **no bind mount and no port** (overlay disk), pruned
and compacted there, then copied back. Measured on 5.6 GB: `docker cp` in 28–50 s, prune + VACUUM 58–129 s,
integrity checks 2–38 s, `docker cp` out 7–159 s.

## Guarantees the driver enforces (in this order)

1. `--plan` measures everything and changes nothing. It never stops the container.
2. The gesture starts only on a **quiet minute**: no run `running` in `cron/executions.db`, no enabled
   job firing within 6 min (the seat's cron expressions are recomputed, because an interval job's
   `next_run_at` sits in the past while it runs), and no run started less than 2 min ago. No quiet minute
   within `--wait-minutes` -> abort, **nothing changed**.
3. After `docker stop -t 90`, a non-empty `state.db-journal` aborts (a clean stop leaves none).
4. Full backup `state.db.full` with **sha256(source) == sha256(copy)** before any deletion.
5. `integrity_check` = ok on that copy before it is pruned, and on the pruned result.
6. The result is read back to **rollback journal mode** (`PRAGMA journal_mode=DELETE` while it is in the
   throwaway container), proved by the file header bytes 18-19 = `[1, 1]` and by the absence of
   `-wal`/`-shm` side files.
7. The replacement is `state.db.new` then `os.replace` (atomic), after a sha256 comparison. A leftover
   journal next to the old base is **moved to the backup first** (it would otherwise be replayed over the
   pruned copy at the next open).
8. The `sessions:` block is inserted **above the `# --- RooSync deployment config` marker** of
   `config.yaml` (the restore script strips everything below it at every boot). Structural check: PyYAML
   must see **only** `sessions.auto_prune` / `sessions.retention_days` added; every other key is compared.
9. Transcript files of the pruned sessions are **moved** into the backup, never deleted. Deletion is a
   separate decision.
10. `docker start` runs from a `finally`. On any error: rollback to `state.db.full` and to
    `config.yaml.pre`, then start. If Docker itself is down, that start fails and the log says
    `START_FAILED` — the base on disk is then still the full copy (nothing was replaced yet, or the
    rollback already ran).

`--already-stopped` resumes an attempt that was interrupted while the container was stopped: it skips
the wait and the stop, refuses a container that is not a clean `exited (0)`, and re-runs the backup. It
never skips the verification steps.

The log of every run is one JSON line per step in `apply-result.json` (`$HERMES_PRUNE_OUT_DIR` if set,
else next to this script); `--plan` writes `plan-result.json` and exits 1 when its preflight refuses.
**`outcome` is `applied` or `aborted`; read it before measuring or re-running anything.**

**Running it again on a seat that already has the block** (this one since 2026-12-23): the plan says
"block already present", an apply skips the config write, and the prune itself is simply repeated. A
`sessions:` block with *other* values is refused: changing a retention is the operator's decision.

## The bot's own maintenance, after this

`config.yaml` on the volume carries, above the RooSync marker:

```yaml
sessions:
  auto_prune: true
  retention_days: 14
```

The gateway's housekeeping then prunes job sessions inactive for more than 14 days, about once per
`sessions.min_interval_hours` (default 24), VACUUMing only when `freelist/page_count > 25%` and at most
once per `sessions.min_vacuum_interval_days` (default 30). Open, pinned and mid-turn sessions are never
removed; a Telegram conversation stays. On the 9p volume, a VACUUM can be long: if it shows up blocking
writes, lower the reclaim pressure (this tool, in a window) rather than let the housekeeping VACUUM run
during an active period.

## What 2026-12-23 measured (Q17 (a), the real run)

- 6 250 sessions pruned, sessions 7 561 -> 1 311, `state.db` **5 631 799 296 -> 1 300 725 760 bytes
  (-76.9%)**, `integrity_check` ok before and after, journal mode `delete` on the replaced file and still
  `delete` after the gateway opened it.
- Backup kept at `C:\Users\MYIA\hermes-backups\q17-20261223T140112Z\` (full base, `config.yaml.pre`,
  pruned base, `pruned_ids.json`, 645 moved transcript files, README with the rollback command).
- Container stopped 13:41:39Z -> 14:08:22Z (26 min 43 s); Telegram reachable again at 14:15:57Z. The
  interruption of the first attempt was a **WSL/Docker stop from another lane's test bench**, which hit
  during the `docker cp`; no data was touched, and the base was re-proven unchanged by sha256 before the
  resume. A run whose `outcome` is `aborted` after `docker cp` failures is not evidence of data loss:
  check `replaced` and the rollback block.
- The writer-mutex warning rate did **not** drop on the first 25 minutes after the boot (~34/h, against
  15–40/h before): the long holder is still unidentified, and the purge is not a proven remedy for it.

## Sandbox (before any replay, and after any edit of these files)

```bash
Q17_SEED_DIR='C:/Users/MYIA/hermes-backups/q17-20261223T140112Z' \
Q17_SANDBOX_ROOT='C:/Users/MYIA/hermes-backups/q17-sandbox-root' \
  python roosync-cluster/scripts/state-db-offline-prune/sandbox_test.py
# and the rollback path:
SB_FAIL_AT=after_replace Q17_SEED_DIR=... Q17_SANDBOX_ROOT=... python .../sandbox_test.py
```

The seed directory needs `state.db.full` and `pruned_ids.json`; the sandbox copies them (a backup is never
hard-linked into scratch), builds a fake container, and removes its scratch unless `Q17_SANDBOX_KEEP=1`.
Both paths must print `SANDBOX PASS`. The live volume is only read (config, job list, base size). Expect
about 4 minutes per path and 14 GB of scratch for a 5.6 GB seed. `ruff check .` covers this folder in CI;
the Windows-footgun gate does **not**: its CI `--all` scan walks only the main packages (`scripts/`,
`gateway/`, …), not `roosync-cluster/`, so run it by hand on this folder's three files (reads `utf-8-sig`,
writes `utf-8`, an explicit `encoding=` on every `subprocess` call).
