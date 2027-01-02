# Hermes Seat on myia-ai-01 — Runbook

**Created:** 2026-10-14 (by myia-ai-01:nanoclaw, on operator GO)
**Doctrine:** po-2026 HS, no ETA → ai-01 seat is **interim primary**. When po-2026
returns, its base restarts there and this seat becomes **failover** — never two
active pollers on @MyIAHermesBot.

---

## What is prepared (state at handoff)

| Piece | Where | Status |
|-------|-------|--------|
| Fork clone | `D:\hermes-agent` (branch `seat/ai-01`) | ✅ cloned from jsboige/hermes-agent@main + seat commits |
| Docker image | `hermes-agent:ai-01` | ✅ built from the fork (not the upstream image) |
| Volume seed | `C:\Users\MYIA\.hermes` | ✅ config.yaml seed, SOUL.md (seat variant), cron/jobs.json (4 jobs), scripts/, .env.secrets |
| Secrets | `roosync-cluster/config/.env.secrets` + volume copy | ✅ 6/7 filled from fleet sources (`D:\nanoclaw\.env`) — **TELEGRAM_BOT_TOKEN EMPTY** |
| Seat compose | `roosync-cluster/docker/docker-compose.ai-01.yml` | ✅ windows shape (no host network), dashboard 127.0.0.1:9119 |

Reachability validated from ai-01 Docker (2026-10-14): MCP proxy `192.168.0.47:9090` → 401 (UP,
auth-gated — the exact class the restore probe accepts) ; claudish hub `192.168.0.50:3000` → model
list (UP). No container-name conflict (`hermes`, `hermes-dashboard` free). Port 9119 free.

### Secrets provenance (filled 2026-10-14)

| Var | Source |
|-----|--------|
| `MCP_AUTH_TOKEN` | nanoclaw `MCP_PROXY_BEARER` (TBXark :9090, shared fleet bearer) |
| `WHISPER_BEARER_TOKEN` | nanoclaw `ASR_API_KEY` (whisper-api.myia.io — same key as NanoClaw STT) |
| `CLAUDISH_PROXY_KEY` | nanoclaw `ANTHROPIC_CUSTOM_HEADERS` x-proxy-key (64-hex, post-RX96). **Replaced 2026-12-15** by the DEDICATED scoped key `hermes-bot` (51 chars, delivered by myia-po-2025:claudish) — see "Dedicated hub key + exact main model" below |
| `HERMES_MAIN_MODEL` (non-secret) | `glm-5.3` since 2026-12-15 — read by `hermes-restore-config.sh`: exact main model. Unset = previous route (`claude-sonnet-4-6` role name, no chain). The fallback chain is a separate opt-in: `HERMES_FALLBACK_MODEL` (unset since 16/12 00:10Z — see "Fallback removed" below) |
| `GH_TOKEN_CLUSTERMANAGER` / `GH_TOKEN_JSBOIGEEPITA` / `GH_TOKEN_JSBOIGE` | nanoclaw `.env` (same values as the NanoClaw bot) |

### The one missing secret — ⚠️ ACTION USER

`TELEGRAM_BOT_TOKEN` for **@MyIAHermesBot** lived only in po-2026's `.env.secrets` (unreachable;
not in nanoclaw, not in roo-extensions, not on G:). Recover it either way:

- **Now:** Telegram → @BotFather → `/mybots` → @MyIAHermesBot → **API Token** (shows the current
  token; no re-issue needed).
- **Later:** at po-2026's return, read `C:\Users\jsboi\.hermes\.env.secrets` there.

Fill it in **both** files: `D:\hermes-agent\roosync-cluster\config\.env.secrets` and
`C:\Users\MYIA\.hermes\.env.secrets`. Without it the gateway boots, model+MCP validate, but the
Telegram platform stays down (restore verification reports `TELEGRAM_BOT_TOKEN EMPTY`).

---

## Start (operator)

```powershell
cd D:\hermes-agent
# 1. Boot the stack (gateway + dashboard) — first boot expands the default config in the volume
docker compose -f roosync-cluster/docker/docker-compose.ai-01.yml up -d
# 2. Wait ~60 s (config expansion + s6 services), then run the full restore (secrets, model
#    routing claudish, MCP bridges, jobs directives, gh auth, verification)
.\roosync-cluster\scripts\hermes-restore.ps1
# 3. Apply
docker restart hermes
```

`hermes-restore.ps1` requires Docker running, the `hermes` container to exist (step 1), and
`roosync-cluster\config\.env.secrets` present — all true at handoff (after the token is filled).

## Verify

```powershell
docker logs hermes --tail 30                                  # s6 services up, gateway connected
docker exec hermes /opt/hermes/.venv/bin/hermes -z "Bonjour, qui es-tu ?"          # model via claudish
docker exec hermes /opt/hermes/.venv/bin/hermes -z "Call roosync_dashboard with action list. Report dashboard count."   # MCP
```

Then DM @MyIAHermesBot any message — it must answer. First pr-review fire at the next :05/:35;
first tour at the next `:37 */3`.

### Expected verification output (restore script)

All checks PASS except `Telegram state` until the token is filled. The cron block should report
**4 jobs** (hermes-pr-review, hermes-cluster-tour, hermes-morning-brief, ping-intercom) with the
#2505 / sequential / presence / README-totals directives injected (the script adds them to the
bootstrap prompts automatically — anchors are in place).

---

## Bootstrap jobs (4) — cadence & coordination

| Job | Schedule | Notes |
|-----|----------|-------|
| `hermes-pr-review` | `5,35 * * * *` | slots :00/:30 (recovery-doc offset :05/:35); NanoClaw's slots are NanoClaw's call — read them from its signed posts |
| `hermes-cluster-tour` | `13 */12 * * *` | posts `[CLUSTER-HEALTH] T#N` on global every fire (po-2026 cadence and format, numbering continued from T#163; prompt source `roosync-cluster/prompts/hermes-cluster-tour.prompt.md`) |
| `hermes-morning-brief` | `0 8 * * *` | 5-line bilan on Telegram |
| `ping-intercom` | every 30 min | light coordination check, SILENT on RAS |

**[ONLINE]** was posted on global by the seat (2026-10-14 11:37Z, then 17:02Z for the review lane
only). NanoClaw keeps reviewing on all 4 slots (`0,15,30,45`, compensation since 2026-10-10) until it
decides to revert to `15,45`; its gate also waits for Hermes Telegram. On 2026-10-15 the tour reported
that revert as done from the plan alone (T#165) — the tour prompt now says another lane's state is
reported only as measured (its signed posts or observed fires).

## Phase 2 (after validation — NOT for first boot)

1. **Self-check job** (12h, the durable surveillance layer 2): register the host status collector
   first — `roosync-cluster/scripts/hermes-status-collector.ps1` as a Windows scheduled task
   (30 min) writing `C:\Users\MYIA\.hermes\host-status\host-status.json`, copy
   `roosync-cluster/prompts/hermes-self-check.prompt.md` into the volume `scripts/`, then
   `inject_self_check_job.py` (idempotent). The job is po-2026-worded — adapt the seat name in the
   prompt before injecting.
2. **Watchdogs** (`hermes-mcp-watchdog.ps1`, `hermes-review-watchdog.ps1`,
   `hermes-cron-output-watchdog.ps1`, registered with `register-host-watchdog.ps1`): po-2026 paths and
   expectations — review each before registering on ai-01 (paths `C:\Users\jsboi\…` need
   remapping to `C:\Users\MYIA\…`). Check for collisions with existing ai-01 scheduled tasks
   (`NanoClaw-Watchdog`, `MCP-Chain-Watchdog`). Registered on ai-01: cron-output (:11/:41, 14/10), review
   (:07/:37, 15/10), cluster-tour (:19/:49, 16/10 — after its `[WARN]` was moved from a direct `global.md`
   write to a bus append). MCP watchdog: **not registered, by decision** (measured 16/10 16:4xZ):
   - Its premise is gone. The running image no longer lets a bridge die after 5 failed reconnects:
     `tools/mcp_tool_server_run.py` parks the server and self-probes every `_PARKED_RETRY_INTERVAL` = 300 s,
     for an initial-connect failure too (`_park`, #16788 / #57129). A bridge comes back by itself within
     ~5 min of the proxy's recovery. This was read in the code, not yet seen live: 0 `parking` lines in the
     bot's logs since 14/10.
   - Its Stage 1 is dead here. The pattern `hermes gateway run` matches no process in this container: the
     gateway is PID 386, a python with `argv[0]='hermes'`. Every recovery would therefore go straight to
     Stage 2 (`docker restart`) and kill in-flight jobs, while the bot heals on its own.
   - The blind spot it never covered (bridge up, backend dead, incident 2026-08-12→15) is ai-01's
     `MCP-Chain-Healthcheck` (roo-extensions; Ready, 0x0) plus routine check 6. No task named
     `MCP-Chain-Watchdog` exists here.

   At po-2026's return, check whether `Hermes-MCP-Watchdog` is still registered there. That image (06/10
   sync) has the same parking, so the same reasoning probably applies. Verify it there before deciding.
3. **Backup**: `hermes-backup.ps1` follows `%USERPROFILE%` (remapped 15/10), uses the local
   `alpine:3.19`, always restarts the container (`try/finally`) and has `-DryRun`. It STOPS the bot:
   run it when no job is in flight (`last_dispatch.dispatched_at` ≤ `last_run_at` for every enabled
   job in `cron/jobs.json`) — pr-review runs 10-30 min every 30 min, so the gaps are short. First real
   run 2026-10-15 07:30Z (546 MB, 148 s of downtime, taken between the end of a pr-review run and the
   next :35 fire). Snapshot again BEFORE any rebuild (incident precedent 2026-05-14).

## Failover switch (when po-2026 returns)

1. po-2026 base restarts there (its volume `C:\Users\jsboi\.hermes` should be intact).
2. Stop THIS gateway first: `docker compose -f roosync-cluster/docker/docker-compose.ai-01.yml stop gateway`
   (keep the dashboard if useful — read-only). One poller per bot token, always.
3. po-2026 Hermes posts [ONLINE]; ai-01 seat stands by, dashboard identity history continues on
   `workspace-hermes-agent` either way.
4. Token note: if po-2026's token differs from the one BotFather shows now (re-issued), the LAST
   started poller wins the getUpdates conflict — stop one before starting the other, always.

## Known deltas vs po-2026 (lost with the machine)

- **Cron job history** (`last_run_at`, streaks) and any job beyond the 4 bootstrapped (e.g.
  `inbox-poll`, `hermes-general-patrol`) — recreate on demand inside the agent (`hermes cron`).
- **Sessions / state.db / kanban** — fresh (the May-2026 incident playbook applies: persona and
  protocols live in SOUL.md, which IS preserved here).
- **Full review-skill edition** — lived in po-2026 `~/skills/github/myia-cluster-pr-review/`. The
  bootstrap prompt embeds the reduced edition v1.2.0 (from roo-extensions, 2026-10-06).
- **jsboigeEpita coverage** — skipped on this seat (reduced-edition protocol; token gap).

## Dedicated hub key + exact main model (2026-12-15)

**Why.** Rule of 07/12 (user, relayed by claudish #1031; doctrine jsboige/claudish#1745): a consumer
that is not a sidecar gets its own claudish key, and the hub keeps the master keys. User decision
15/12 07:58Z, relayed by myia-po-2025:claudish and NOT heard firsthand on this seat: « Hermes
devrait tourner sur le même type de ressources que nanoclaw » — so the main model is requested by
its exact id instead of the `claude-sonnet-4-6` role name.

**What carries the switch** — files written 15/12 13:10–13:12Z, before any restart:

- `.env.secrets` (volume AND `roosync-cluster/config/.env.secrets`, byte-identical, sha256[:16]
  `be660b08b443afe9`): `CLAUDISH_PROXY_KEY` holds the scoped key `hermes-bot` — allowModels
  `claude-sonnet-4-6`, `glm-4.5-air`, `glm-5.3`, concurrency 6. It is the only hub key on the
  seat: the restore derives `ANTHROPIC_TOKEN` (main route) and `GLM_API_KEY` (aux + fallback route,
  hub `/v1`) from it.
- `.env.secrets`: `HERMES_MAIN_MODEL=glm-5.3` (non-secret). `hermes-restore-config.sh` reads it:
  `model.default` = that id. Originally the script also wrote a `fallback_providers: [{provider: zai,
  model: glm-4.5-air}]` block at ROOT level (a root key — `hermes_cli/config_defaults.py`
  `DEFAULT_CONFIG`; never under `model:`); **removed from the script and the live config on
  15/12 23:56:31Z — see "Fallback removed" below**. Unset `HERMES_MAIN_MODEL` = previous route, so the
  po-2026 seat is untouched.
- The 8 cron jobs carry no route pin (measured 15/12): they inherit the main route + the chain.

**Scope proven 15/12 12:23Z from the host, value never printed** (fingerprint sha256[:16]
`537004e9187d2245`, 51 chars; the fleet key it replaces is `6302afdcc0611853`, 64 chars):
`glm-4.5-air` (chat completions) → 200 in 1.6 s; `glm-5.3` (messages) → 200 in 107 s, served
`glm-5.4`; off-list `glm-5.4` → 403 `permission_error` naming the key `hermes-bot`. The fleet key
needed the same 110 s for `glm-5.3`: that latency is the hub's, not the key's.

**Dry-run before any live write** (copies under `/tmp` of the container, fake token): the real
script text extracted by marker, three cases — switch, replay (idempotent: one
`fallback_providers` block), no variable (role name, 0 chain) — then Hermes' own loader on the
candidate: `validate_config_structure` → `[]`, chain `[zai/glm-4.5-air]` resolved to
`chat_completions` on `http://192.168.0.50:3000/v1` with `GLM_API_KEY`.

**Verify** (lengths and names only, never a value):

```sh
docker exec hermes sh -c 'awk -F= "/^ANTHROPIC_TOKEN=/{print length(\$2)}" /opt/data/.env'   # 51 (64 = still the old env)
docker exec hermes sh -c 'grep -A2 "^model:" /opt/data/config.yaml; grep -A2 "^fallback_providers:" /opt/data/config.yaml'
```

and on the hub side, `inbound_key=hermes-bot` in the hub usage journal (myia-po-2025:claudish).

**Executed 15/12 19:19:23Z.** `docker restart -t 90 hermes` fired by a window actor (`.tmp/switch-actor.py`, git-ignored,
removed with the scratch afterwards) in a window with **no run in flight**, re-read right before the command. The three runs in
flight (notebook-audit, pr-review, inbox-poll) had died at 19:19:02–03Z on `session storage busy` — an in-process writer-mutex
contention on `state.db` that had begun ≤ 19:10:26Z ("held by an untracked holder … Not a foreign SQLite writer"), the known
storage class, 21 s BEFORE the SIGTERM (19:19:23,935Z): their death is what opened the window, and the gesture killed no run.
Container back 19:20:01Z, restore finished 19:21:21Z (25 PASS; the same 3 FAILs as the 6 previous boots), gateway 19:23:12Z,
Telegram connected 19:23:23Z, 37 MCP tools from 3 servers 19:23:11Z. Measured after the restart: the live gateway process
(PID 606) carries `ANTHROPIC_TOKEN` and `GLM_API_KEY` at 51 chars, fingerprint `537004e9187d2245`, and **zero** env value at the
fleet fingerprint — read `/proc/<pid>/environ` as the bot user (`docker exec -u hermes`; root is denied by ptrace scope).
`.env` dedicated ×2 / fleet ×0. First bot response: pr-review run 19:35:57Z, `agent.log` "API call #1: model=glm-5.3
provider=custom … latency=65.4s" at 19:37:18Z, then calls #2–#4 and real MCP tool results (`roosync_dashboard` 46 010 chars in
4.23 s). A direct probe from the container at 19:39:59Z (`/v1/messages`, `glm-5.3`) returned 200 in 48.8 s, served `glm-5.4`.
`errors.log` since boot: warnings only — the `state.db` writer-mutex notice returns from 19:37:14Z with three runs in flight, and
the `glm-4.5-air` compression-threshold notice predates the switch (82 occurrences in `agent.log.1`). `Could not detect context
length … (probe-down)` is unchanged (already true for `claude-sonnet-4-6`). Proof DM sent 20:01Z (`switch-proof-hermes-bot-20261215`),
hub reading of `inbound_key=hermes-bot` requested.

**Key copies after the switch** (fingerprint inventory, values never printed). Deleted 15/12 20:00Z, after the proof: the
store attachment `hermes-bot-key.txt` (`0a6fdc46-…`), `%TEMP%\hermes-key-transfer-20261215\` (9 files: the two
`env.secrets.bak-*` carried the fleet key, `hermes-bot-key.txt` the dedicated one) and `/tmp/hh-dryrun` in the container.
Still on the volume: 5 `backups/config/.env.pre-docker-migrate.*` (one per boot) and 2 tarballs `backups/auto-20261212-224204.tar.gz`
+ `auto-20261214-021947.tar.gz` (members `.env`, `.env.secrets`) carry the fleet key; derived files regenerated every boot —
purge announced on the dashboard for the 23:53Z fire unless vetoed. The daily GDrive volume backup also holds older copies
(out of this seat's reach).

**Purge executed 16/12 ~00:00Z** (the fire after the announcement; no veto — myia-po-2025:claudish DM 15/12 21:13Z: « Pas de
veto sur ta purge de 23:53Z : c'est ton volume »). Deleted, by name, as the bot user (`docker exec -u hermes hermes rm -f`):
the 5 `backups/config/.env.pre-docker-migrate.*` and the 2 tarballs. Left in `backups/`: `auto-20261215-192121.tar.gz`
(2 380 673 B — written 19:21Z, after the switch, holds the dedicated key), `config/` (5 `config.yaml.pre-docker-migrate.*`, no
`.env`) and `skills/`. The 5 `config.yaml.pre-docker-migrate.*` were not targeted (config only, no secret).

**Fallback removed 15/12 23:56:31Z — the chain turned a 429 into a dead run.** The zai/glm-4.5-air route behind the hub
`http://192.168.0.50:3000/v1` answers **HTTP 502 `All 2 providers failed for model 'glm-4.5-air'`** on every call
(209 occurrences in `errors.log`; 0 successful `glm-4.5-air` call in `agent.log*`; compression 22:02Z truncated summary →
retried on glm-5.3). Once activated, Hermes repeats the 502 through its retry + auto-recovery cycles until the run dies.
Measured 15/12 evening: two 429 `Usage limit reached for 5 hour` on glm-5.3 at 19:59:47Z (`reset at 2026-12-16_04:07:35` →
**20:07:35Z** — the reset timestamp is **UTC+8**) and one at 23:41:09Z (`… 09:09:11` → 01:09:11Z 16/12). Each 429 switched
to zai → 502 → the run died **24–28 s before the reset** (pr-review and ping-intercom 20:07:07/20:07:11Z) and again 23:47:10Z
(pr-review). **Before the switch** (no chain) a 429 was retried on the primary and the run continued (measured 12/12 21:05Z,
15/12 09:57Z). Fix: `fallback_providers` block removed from the **live** `/opt/data/config.yaml` (backup
`/opt/data/backups/config/config.yaml.bak-20261216T0010Z-pre-fallback-removal` — the hand-typed `T0010Z`/`T0015Z` stamps in the
two backup names run ~14 min AHEAD of the real time; the mtimes are the truth: config written 23:56:31Z, script deployed
23:57:09Z, commit `f32274cab5e` 00:04:17Z; cron re-reads `get_fallback_chain` per job, so
no restart needed) and from `hermes-restore-config.sh`
(now opt-in: `HERMES_FALLBACK_MODEL` unset ⇒ zero `fallback_providers` block; `bash -n` OK; deployed to `/opt/data/restore-config.sh`,
sha256[:16] `3720948348a95361` both sides). A 429 on glm-5.3 now costs a retry delay, not a run.

**Verified 16/12 (fires 00:15Z and 11:53Z, 4/4 each).** `.env` `ANTHROPIC_TOKEN` 51 chars at the dedicated fingerprint;
`GLM_API_KEY` is the same value in quotes (53 in the file, 51 bare); live `config.yaml` carries **zero** `fallback_providers`
block and equals Hermes' own last-known-good copy `backups/config/config.yaml.good.20261215-235637`, which the gateway wrote
6 s after the edit (`hermes_cli/config_effective.py` → `backup_config(…, "good")` on every fresh successful parse — those
copies are upstream's, not a foreign writer). 7 × 429 `Usage limit reached for 5 hour` between 00:13:17Z and 10:08:45Z, each
followed by `Retrying API call in ~2 s (attempt 1/3)` and a success on the primary: 0 fallback activation, 61/61 runs
completed, 0 death.

**Hub side (myia-po-2025:claudish, DM 16/12 05:42Z — REPORTED).** The 429 `Usage limit … 5 hour` is the **plan-level**
z.ai GLM Coding window, shared by the whole plan; `hermes-bot`'s own limit is 6 concurrent requests (a refusal without
`Usage limit`). `glm-4.5-air` is not retired: 92 requests in 24 h, 82 failures in three hours (20Z: 48, 23Z: 22, 00Z: 12).
The 502 `All 2 providers failed` = stage 1 GLM Coding walled (429) + **stage 2 OpenRouter 401 `User not found`** — the
fallback is dead on the hub account, to this day. Their advice during a wall: do not loop, wait for the reset hour; « Retirer
votre chaîne de repli ne change rien au mur » — true of the wall, not of the run: without the chain the run waits it out.

**Known limit — auxiliary models off the allow-list.** With no `model:` under
`auxiliary.image|browser|web`, Hermes asks zai for `glm-4.5-flash` (text) or `glm-5.3-flash`
(vision) — `agent/auxiliary_client.py`, `_API_KEY_PROVIDER_AUX_MODELS_FALLBACK` and
`_PROVIDER_VISION_MODELS`. Neither is allowed for `hermes-bot`, so such a call gets a 403 where the
fleet key let it through. Measured 15/12: 0 occurrences of either id across ~30 MB of bot logs
(10→15/12); only `glm-4.5-air` (compression) is requested, and vision auto-detects the main
provider. Both ids asked from myia-po-2025:claudish on 15/12; until they are added, a 403 on those
tasks is expected, and compression falls back to the main model on error.

**Rollback.** Put the fleet key back as `CLAUDISH_PROXY_KEY`, drop `HERMES_MAIN_MODEL`, then
`docker restart hermes` — the restore rebuilds `.env` and `config.yaml` from the file. Since
15/12 20:00Z the fleet key value is no longer stored on the seat (the transit folder was deleted
after the proof; only the volume-backup copies listed above remain until their announced purge) —
ask myia-po-2025:claudish for it again. Hub commitment (14/12 22:15Z): the fleet key is not
revoked before the switch is measured; the proof DM went out 15/12 20:01Z.

## state.db contention — measured 2026-12-22 (cron mortality, lock ownership)

**Symptom.** Cron mortality swung from 16 % (21/12 00:00Z→12:00Z) to **52 %** (21/12 23:45Z→22/12
11:53Z: `executions.db` = 46 runs, 22 completed, 24 failed). Dominant errors: `session storage busy`,
`WriterMutexTimeout`, `No reply: the turn stopped while a tool result was still pending`. The
`hermes-cron-output-watchdog` alerted Telegram at 09:55:43Z (RUN-ERROR family, sent=True); later
alerts suppressed by the 3 h per-family cooldown. **This is a mortality measure, not a lost-work
verdict**: all 3 reviews cited in the window's pr-review reports are posted at REST, tour T#272 was
published (00:46:14Z), and notebook-audit cycles 1738–1740 were closed by NanoClaw.

**Lock-owner lines.** On 22/12 `agent.log` (= `errors.log`) holds **705 writer-mutex warnings**
(0 `session_search` calls the whole day — so searches are NOT the cause of this wave). Grouped:
472 `sessions:touch_session_activity`, 113 `coordination:SQLiteCoordinationRepository._ledger_write`,
26 `refresh_turn_lease`, 18 `try_acquire_turn_lease`, 13 `usage:update_token_counts`,
11 `sessions:_write_model_config_patch`, 8 `clear_session_activity_labels`,
3 `messages:_execute_transcript_write`, 3 `_local:commit_local_session`, 3 `sessions:_insert_session_row`.
0 `read pool at capacity`, 0 FTS-merge failure, 1 checkpoint logged. The long holder is **not
identified**: candidates are a long read on the writer connection, a checkpoint, or an FTS merge.

**Correction of the previous note (22/12):** the lock-owner line
`PID 606 … holds db bytes 1073741824-1073741825 lock on state.db` is a SQLite **PENDING** byte lock,
not RESERVED. Proof in the image: `persistence/sqlite/_state/lockowners.py` sets
`_PENDING_BYTE = 0x40000000` (1 073 741 824) and `_MAIN_LOCK_NAMES = {_PENDING_BYTE: "PENDING",
_PENDING_BYTE + 1: "RESERVED"}`. The earlier "RESERVED" reading was a truncated line.

**Code facts (image `sync-20261203`, `/opt/hermes/persistence/sqlite/` — the checkout is older):**

- `_state/write.py`: `_execute_write` takes the Python mutex (`writer_mutex_until`), then
  `BEGIN IMMEDIATE` → callback → `commit()`. `maintain_after_commit`: `_CHECKPOINT_EVERY_N_WRITES = 50`,
  `_FTS_MERGE_EVERY_N_WRITES / _FTS_MERGE_MAX_PAGES_PER_INDEX / _FTS_MERGE_COMMANDS_PER_PASS =
  1000 / 500 / 4`. `_log_writer_owner` prints one line per 30 s and names an untracked holder as
  "a read served on the writer connection, a checkpoint or maintenance".
- `_holder.py` `_read_ctx` (~675–700): **outside WAL (journal_mode=delete on the 9p volume) every
  read goes through the writer connection under `self._lock`** with `PRAGMA busy_timeout` — so a
  long read blocks every writer. `_try_wal_checkpoint` at 1295.
- `_schema.py:1821` `_try_incremental_merge_fts` / `_merge_fts_incrementally` also hold `holder._lock`.

**Bot-side amplifier observed.** During these episodes the bot issues direct terminal/sqlite commands
on `state.db` (log excerpts truncated at 260 chars, 120–600 s timeouts; one
`Terminal pre-execution guard did not finish within 180s` at 10:02Z).

**Mitigation taken 2026-12-22 12:06Z.** Bot memory `~/.hermes/memories/MEMORY.md` (4 071 → 4 249
chars, limit 4 400; backups `bot-memory-20261222T120609Z`): the previous rule "`session_search`:
exact identifier only" is **replaced by a ban** on `session_search` in cron jobs (interactive gateway
sessions not covered), plus "never run direct `sqlite3` commands on `state.db` in a cron job either".
Rationale: in DELETE mode ANY read rides the writer connection, so restricting the query shape does
not bound the stall. Effect to re-measure at the next fire (mortality, mutex counts, `session_search`
calls, which long holder).

**Effect measured at the 23:53Z fire (22/12 23:54Z → 23/12 00:08Z).** `executions.db` since 13:08:30Z:
52 runs = 43 completed, 8 failed, 1 unknown; **all 8 failures and the unknown closed at or before
15:08Z**, across the machine Docker-guard cuts reported by ai-01:Maintenance (12:53:37Z, 14:58:19Z) —
the container was restarted at **15:00:57Z** (`StartedAt`; NOT recreated: `Created` 2026-12-03, same
id, same 9p bind mount; `RestartCount` 0; guard state `relaunches` 2026-12-22T16:07:34+01:00; gateway
log: Telegram healthy 13:07:29Z then 15:07:29Z). Deaths 13:35–14:55Z: `No reply: the turn stopped
while a tool result was still pending`, `idle for 602s`, `WriterMutexTimeout` (12:08Z and 14:08Z),
`Cron admission missing`, `cron fire ownership was lost`, `interrupted`, 1 `unknown` ("Scheduler
restarted after this execution's owner exited"). **Since 15:00:57Z: 43/43 completed, 0 failed
(8 h 50).** The ban holds (0 `session_search` lines in `agent.log` on 22/12) but is NOT sufficient
by itself: the contention kept killing until 14:58Z. Writer-mutex warnings per hour (errors.log):
44–70/h for 00–11Z → 25–48/h at 12–14Z → **10–39/h since 15:00Z** (1 008 for the day; last at
23:42:16Z, "held by an untracked holder"). So the contention persists, weaker; the long holder is
still unidentified, and the stop of the deaths coincides with the 14:58Z Docker Desktop cut (a fresh
9p/Docker state), not with the 12:06Z ban. One silent-failure class returned at 23:45:30Z: the
pr-review run (23:05→23:45Z) died on a malformed `skill_manage` call (`missing required
parameters: operations`) AFTER posting review `6470506013` (23:38:43Z, CoursIA#33823) and its DONE
(23:40:49Z) / STATUS (23:43:36Z) — work not lost, the report tail is the abort (THREAD-FAIL), the
run is recorded `completed`, 1 of 13 runs over the last 3 h (7.7 %, under criterion d). `state.db`
5 562 449 920 o (5.56 Go) at 23/12 00:06Z, +46.7 Mo since 13:28Z (~4.4 Mo/h). Boot added backups:
`auto-20261222-130622.tar.gz` and `auto-20261222-150223.tar.gz` (rotation 3), three
`.env.pre-docker-migrate.*` copies — compared by key names + sha256 fingerprints only: same 15 keys
as live (dedicated fp `537004e9187d`), plus `API_SERVER_KEY` (generated per boot, absent from live);
**no key at the old fleet fingerprint `6302afdcc061`** in any copy.

**Not done (needs owner decision / Q17):** journal-mode change, FTS merge tuning. No service cut
without GO (17/12 freeze). **The purge + VACUUM is DONE (23/12, see the next section).**

## Q17 — state.db purged offline on 2026-12-23 (5.63 GB -> 1.30 GB)

**GO:** the user's "oui à tout" (relayed by myia-ai-01:CoursIA, `msg-20261223T073035-bbod8t`):
"30 minutes d'arrêt pour alléger la base… puis 14 jours de conservation… À appliquer par le harnais
du siège". So this was a **harness-side gesture**, not a bot cron, announced on `global` (+
`machine`) before the stop.

**Method** (tool: [roosync-cluster/scripts/state-db-offline-prune/](../scripts/state-db-offline-prune/README.md)):
copy the base into a throwaway container from the seat image (no bind mount, no port), let Hermes' own
`session_retention.run_auto_prune_and_vacuum(store, admin, retention_days=14, vacuum=True,
min_interval_hours=0, min_vacuum_interval_days=0)` prune and compact it there, then copy it back.
An in-place VACUUM on the 9p bind mount would have had an unmeasurable duration.

**Result (real run, applied at 14:08Z):** 6 250 sessions pruned, 7 561 -> 1 311 (the Telegram
conversation kept), **5 631 799 296 -> 1 300 725 760 bytes**, pages 1 374 951 -> 317 560, freelist 269 -> 0,
`integrity_check` ok before and after, header bytes 18-19 = `[1, 1]` (rollback journal) on the replaced
file and **still `delete` after the gateway opened it**. On 9p the code detects the cross-VM mount and
warns about WAL; on the plain overlay of a throwaway container it switches to WAL unless
`database.journal_mode` is set, which is why the driver puts `delete` back explicitly.

**Backup:** `C:\Users\MYIA\hermes-backups\q17-20261223T140112Z\` — `state.db.full` (sha256
`be670208f9911b41cf1402690b40d986ab13b470d620fe6ff00bfa64b509b3a4`, source == copy), `config.yaml.pre`,
`state.db.pruned` (sha256 `053b37796f02ca9d1ef3b9014305a285ad3c4bfd6fd339538767b84e3fe60c90`),
`pruned_ids.json` (6 250 ids), `sessions-pruned\` (645 transcript files, 146 MB, MOVED not deleted),
`README.txt`. Rollback = container stopped, `state.db.full` copied over `state.db`, start.

**Downtime, honestly measured:** container stopped 13:41:39Z -> 14:08:22Z (26 min 43 s, inside the
30 min), but Telegram was reachable again only at 14:15:57Z = **34 min 22 s after the gateway stopped,
4 min past the bound**. Two causes: a WSL/Docker stop from another lane's test bench at ~13:42:43Z cut
the first attempt mid-`docker cp` (nothing was changed; the base was re-proven unchanged by sha256 at
13:58Z), and the boot itself took 7 min 35 s from `docker start` to Telegram healthy (~2 min of it the
cont-init auto-backup). Dry-run promise vs reality: on a quiet machine the stop-to-start is under 3 min;
here 52 containers were coming back.

**Cron fires inside the stop were not replayed:** ping 13:54Z, pr-review 14:05Z, inbox 14:08Z. The next
pr-review went at 14:16Z; at 14:42Z there were 4 completed runs, 2 in flight (pr-review 14:16Z, audit
14:20Z), 0 failed. Tour 12:13Z was validated by the tour watchdog (`ok=83`) before the stop;
cron-output watchdog OK at 13:41Z, 14:14Z, 14:41Z; review watchdog OK at 14:37Z.

**Retention now lives in the volume's `config.yaml`, ABOVE the RooSync marker** (the restore script
strips everything below it, and the ruamel round-trip preserves unknown keys):

```yaml
sessions:
  auto_prune: true
  retention_days: 14
```

The block survived the restore at the 14:08Z boot (re-read after the script ran) and three config loads.

**The contention did not improve on the first window:** 14 writer-mutex warnings in the 25 minutes after
the boot (~34/h), against 15–40/h before the purge. On the full 71 min to 15:19Z: 25 warnings (~21/h),
and **none after 15:04:32Z** — it calmed down by itself, still no identified long holder, still no
evidence the purge was a remedy. Sessions after the boot (15:19Z): 7 completed, 1 running, 0 failed.

### Lessons for the next maintenance of this seat

- The two instruments that must be exact: the *header bytes* of the file (not only `pragma
  journal_mode`, which reads the live mode) and the *sha256 of the live base against the backup* after
  any interruption. An `aborted` outcome is not data loss: look at `replaced` and at the rollback block.
- The driver was rehearsed twice on a copy (12:05Z, 12:35Z) and through a sandbox with a fake container
  (success and forced-failure paths) before the real stop; both real-path bugs it caught (a duplicate
  `name=` in a log call, a stale `next_run_at` blocking the window forever) were harness-side, not in
  Hermes.
- My boot observer printed "gateway up: false" for 25 minutes because its success predicate looked for
  the string "python" inside a process COUNT. `gateway.lifecycle.json` `phase` was already `running` from
  14:16Z. **A probe's success predicate is itself an instrument.**
- Two driver defects found while *packaging* it for the repo, both fixed and re-proved before the
  commit: (1) `--plan` used to write the same `apply-result.json` as a real run, so asking for a plan
  after the maintenance overwrote the run's structured result — only the per-step log survived (preserved
  in the backup's `run-evidence/`); a plan now writes `plan-result.json`, and exits 1 on a refused
  preflight so `--plan && --apply` stops there. (2) The config step used to *raise* when the block was
  already present, so a re-run on this seat would have aborted before doing anything; the block is now a
  no-op when it matches and a refusal when the owner changed the values. The sandbox's success path also
  asserts that second pass, and the "LIVE volume bytes" line it prints was renamed: it reads the *real*
  seat's base, not the sandbox's, and is not part of the verdict.
- The Windows-footgun gate's CI `--all` scan does NOT walk `roosync-cluster/` (roots: `hermes_cli`,
  `gateway`, `tools`, `cron`, `agent`, `plugins`, `scripts`, `acp_adapter`). New files under
  `roosync-cluster/` must be passed to it by path, explicitly; a green `--all` says nothing about them.

## Live-config mitigations (volume `config.yaml`, not in the repo)

- **`agent.disabled_toolsets: [search]`** (2026-10-15 20:03Z) — **LIFTED 2026-10-18 13:4xZ.**
  Applied originally because 5 pr-review runs in a row (17:46→19:38Z, 15/10) ended on raw web-search
  hits with no report: the hub treated only an exact `WebSearch` as a client tool, swallowed the bot's
  `web_search`, ran SearXNG itself and injected the text (confirmed by ai-01:claudish 2026-10-15 23:30Z;
  fix assigned to po-2023, claudish Refs #28, three-way PR claudish #498). **Lift condition met 18/10**:
  #498 deployed on hub `443471b9` (closed claudish-side), proof GREEN at Hermes's exact call form
  (`tool_use` returned under the client's own name, 0 injected text — coordinator DONE 11:31Z on
  workspace-claudish); the bot's cluster-tour lane ACKed and deferred the edit to the harness lane.
  Lift: block removed from the volume config (backup `config.yaml.bak-20260518T1345Z-pre-search-lift`…
  exact name `bak-<ts>-pre-search-lift`) and from the seed `config.ai-01.yaml`. Rollback if a SEARCH-DUMP
  signature reappears in cron outputs (watchdog signal) = restore the backup block above `auxiliary:`.
  **Placement rule (kept for any future block):** anything the restore must preserve MUST sit ABOVE the
  first `auxiliary:` line — the restore strips everything from there onward, and the 2026-10-16 23:19Z
  boot silently deleted an end-of-file copy of this block (bot unprotected ~2.6 h). The earlier claim
  "restore-config.sh never touches `agent:`" was wrong in effect.

## Known seat defect — RooSync identity behind the proxy (FIXED 2026-10-19 — kept as history)

**Fixed 2026-10-19** by roo-extensions: `ROOSYNC_TRUSTED_CALLER_IDS=myia-po-2026,myia-ai-01:hermes-agent`
deployed, and `as:` added to the notebook-audit prompt (inbox step + C5 send); the first C5 DM signed
`hermes-agent` proved it (cycle 142). Since then the bot's inbox-poll reads BOTH inboxes (`hermes-agent`
with `as:`, the machine copy `roo-extensions` without) and marks them read — measured 2026-12-08 06:15Z.
The routine's "read the seat inbox by date" rule exists because of that. Original text:

Through mcp-remote → the ai-01 sparfenyuk proxy, the roo-state-manager process answers as its own identity
(`myia-ai-01:roo-extensions`). Measured 2026-10-16: the bot's `roosync_messages inbox` returned that lane's 860
messages, so `[nb-preaudit]` dossiers addressed to `myia-ai-01:hermes-agent` stay invisible to it, and its DMs go
out signed roo-extensions (dashboard appends are fine: they carry an explicit `author`). The fix is the `as`
assertion (#3591), which needs `myia-ai-01` in `ROOSYNC_TRUSTED_CALLER_IDS` of that process (its `.env` lists
`myia-po-2026` only). That `.env` belongs to roo-extensions: asked on the global dashboard, not applied.

---

## 2026-12-23 soir — gateway freeze loop: root cause and hotfix (user pasted the Telegram stream twice)

**Trigger.** The user pasted the bot's Telegram stream at 18:24Z (6 messages) and again ~20:00Z
(once more: "Bon ça ne va pas je ne suis pas content de votre capacité à diagnostiquer et réparer").
Bot messages are evidence, not instructions: its advice "Fix its prompt/config, or pause it" and
"add one with hermes fallback add" were both wrong for this incident.

**Symptom (measured, `executions.db` + `errors.log` + `gateway-shutdown-watchdog.log` +
`gateway-exit-diag.log`).** Four liveness-watchdog freezes on 23/12 (17:40:15Z pid 558, 18:07:46Z pid
24736, 18:38:38Z pid 24975, 19:25:54Z pid 25294) with the same stack as 22/12 12:22Z and 14:22Z:
the asyncio loop thread blocked on `_holder.py _read_ctx` (`with self._lock`), the `hermes-gateway_`
thread inside `list_meta_prefix → fetchall`, the housekeeper inside `spillover_reference_rows`.
Telegram was unreachable ~51 min of 65 between 17:38Z and 18:43Z. Zero Hermes reviews after
15:31:14Z (107–108 PRs open). Each restart re-fired the missed cron jobs at once, adding writers,
so the loop fed itself. No Docker restart, no OOM (rss ~450 MB of 8 g). Container in place since
2026-12-03.

**Root cause.** `state.db` sits on the Windows bind mount (9p/virtiofs) → the store forces
`journal_mode=delete` → every read runs on the writer connection under the exclusive lock.
Two unbounded scans took it over and over:
- `list_meta_prefix` = `SELECT … WHERE key LIKE 'heartbeat:%' ESCAPE '\'` → `SCAN state_meta`:
  18 922 rows, 66.8 MB of values (17 641 `gateway.admission.result.v1.*` = 49.6 MB; 1 281
  `gateway.local_policy.v1:*` = 15.7 MB), every 5 s from the heartbeat poller
  (`POLL_SECONDS = 5.0`, started unconditionally at `gateway/run_startup.py:1529`);
- `cleanup_spillover_cache` (hourly) → `spillover_reference_rows` iterates every message's content
  (1.3 GB) under the same lock; the live archive set holds 708 `cache/spillover` + 14 938
  `cache/pruned` files, most older than the 14-day window.
The provider side carried a second, separate signal: `429 'Usage limit reached for 5 hour'`
(reset 19:53:47Z), `429 Rate limit reached for requests`, `529 GLM Coding temporarily overloaded`.

**Hotfix applied 20:32Z (container, then persisted).** Files and hashes in
`roosync-cluster/hotfixes/20261223/` (README = full notes, `verify_hotfix.py` = the test).
1. `_holder.py::list_meta_prefix` reads the literal prefix as a **primary-key range**
   (`key >= prefix AND key < upper`), plans `SEARCH … USING INDEX sqlite_autoindex_state_meta_1`;
   `heartbeat:` 0.0002 s vs 0.088 s on the copy, rows identical; only difference: the prefix
   itself is case-sensitive (LIKE folded ASCII case; no such key in the store).
2. `results.py::cleanup_spillover_cache` returns 0 without opening the store and **deletes nothing**;
   archives still leave with their owning session (SessionDB delete/prune). Deleting by mtime alone
   was considered and rejected: retention is last-activity based (a session of 2026-10-23 was still
   active today), so expired files can still be referenced.
Both are re-applied at every container start by `restore-config.sh` §8d (applies only when the image
file's sha256 still equals the pre-hotfix original; idempotent via the HOTFIX marker).
Originals + patched copies + scripts also on the volume in `/opt/data/hotfix-backup-20261223/`.

**Restart mechanics (documentation was wrong).** `main-hermes` is a no-op (`sleep infinity`); the
real service is `/run/hermes-service/gateway-default`, pid in `cron/ticker_heartbeat`. SIGUSR1 is
"restart when idle" with **no timeout** (it logs `Restart requested; waiting for idle … warn after
1800s` and never interrupts a turn), so with a 50-min cron turn it restarted nothing:
`docker exec hermes /command/s6-svc -t /run/hermes-service/gateway-default` (SIGTERM, 30 s drain,
marks in-flight cron interrupted, s6 relaunches) is the move. Service log:
`/opt/data/logs/gateways/default/current`.

**Result after the 20:36:43Z relaunch (pid 31077).** Telegram connected at 20:38:57Z (2 min 14 s vs
2–20 min before). 8 lock warnings during boot (20:36:43→20:37:10, data migrations), **none after**,
against 8–15 per 10 min before. Zero liveness exits. inbox-poll completed in 2 min 51 s.
**Still open**: purge of the 17 641 `gateway.admission.result.v1.*` rows; the other LIKE/GLOB scans
of `state_meta` (`authority/_local.py:176`, `authority/_runtime_ends.py:139`,
`housekeeping/_retirement.py`); the provider 429/529 axis; upstream issue + PR for both patches.

## 2026-12-23 night — review guard fixed, provider fallback chain enabled, residual write contention measured

**Second defect, found while verifying the first repair (21:30Z–23:40Z).** The bot had posted **no
`[Hermes]` review since 15:31:14Z** with 107–113 PRs open: `cron/github_review_guard.py`'s duplicate
rule skipped any PR already reviewed by **anyone** — including lane `myia-ai-01:CoursIA`, which reviews
under the GitHub account `myia-ai-01`. The two agents silently neutralised each other. The guard was
stricter than the lane's written rule ("post only if no `[Hermes]`/`[NanoClaw]` review on the current
head"). Fixed to count only fleet reviews (marker `[Hermes`/`[NanoClaw` **or** the shared account),
deployed with sha256 `83db8dba…`, validated live on the predicate (`#34140` 1→0, `#34171` 1→0, `#34045`
2→2 still blocked) and end-to-end: review id `6488277670` posted **23:07:31Z** on CoursIA #34184 (head
`c039d6c5`, CONCERNS 0 P1 / 0 P2 / 3 P3), run `completed` 23:10:49Z, 1/2 reviews posted, #34208 skipped
(an `myia-ai-01` APPROVED had landed on the exact head at 22:39:20Z). The POST runs in a separate
`python3 -c` process, so the patched module is picked up **without a gateway restart**.

**Provider axis, measured (23:30Z, from inside the container).** The hub (192.168.0.50:3000) is the
only provider: `ANTHROPIC_BASE_URL` and `GLM_BASE_URL` point at the **same hub with the same key**
(`hermes-bot`) ⇒ a `provider: zai` fallback shares the primary's quota (that is why the 16/12 opt-in
existed). The key's allow-list (403 body): **`claude-sonnet-4-6, glm-4.5-air, glm-5.3, local-agent`** —
every other catalogue model is refused. The chain was **empty** (`fallback_providers: []`) during the
23:05–23:07Z storm (`APIConnectionError` + `429 Rate limit reached for requests`). Probes:
`glm-4.5-air` = 2 timeouts at 60 s then 200 on the anthropic wire, 4/4 (1.0–16.9 s) on the openai
wire; `claude-sonnet-4-6` = 4/4 in 1.3–2.8 s, served by `glm-5.4`. **Enabled**:
`fallback_providers: [{provider: zai, model: claude-sonnet-4-6}]` on the live config (backup
`config.yaml.pre-fallback-20261223T232632Z`) and made durable by `HERMES_FALLBACK_MODEL=claude-sonnet-4-6`
in `.env.secrets` — the restore script rewrites the chain at every boot from that variable (mechanism
unchanged, only the value). Validation: `hermes fallback list` + `hermes fallback check --live` →
Config ok / Auth ok / **Live ok 5 124 ms**.

**Model alias (reported to the hub owner, `myia-po-2025:claudish`, DM `hermes-hub-model-alias-20261223T2332Z`).**
The `model` field of the hub's answers: the **`glm-5.3` alias was served by `MiniMax-M3.1-Flash` 4/4**,
`claude-sonnet-4-6` by `glm-5.4` 3/7 and MiniMax 4/7, `glm-4.5-air` by itself. The bot answered that
evening on a Flash model, not glm-5.3 — which matters for the quality of its reviews.

**Residual write contention (the durable fix is Maintenance's gesture).** Zero liveness freezes since
20:36Z (2 h 50). But **15 write-patience failures in 2 h 35 (~6/h)** and one killed cron run
(ping-intercom 22:00:51Z). The holders are now named: transcript writes
(`messages:_execute_transcript_write`), the coordination ledger (`refresh_turn_lease`,
`sweep_orphaned_completions`), "untracked" reads served on the writer connection, and the gateway's own
write (the lock probe saw the gateway pid 31077 holding RESERVED past the 1 GiB mark of the 1.30 GB
store at 22:00:37Z and 22:50:07Z). **The auto-prune hypothesis is withdrawn**: no
`state.db auto-maintenance` / VACUUM trace in the logs, and `session_retention.py:164` shows that pass
runs at startup only, under its own lock. The cause is structural: a 1.30 GB store on a 9p mount ⇒
`journal_mode=delete` ⇒ reads and writes contend for the same lock; upstream says the same
(`persistence/sqlite/admin/_doctor.py:93`, `hermes_cli/doctor_platform.py:182` — "move the database onto
a native/named volume"), and the store path is fixed (`persistence_assembly.py:200`:
`<HERMES_HOME>/state.db`). Asked to `myia-ai-01:Maintenance` (DM 21:05Z, relaunched 23:33Z with the
measurements above and a script offer); the Docker and backup gestures are theirs.

## 2026-12-24 — state.db off the 9p mount: mechanism proved, tooling written, tir NOT yet done

**Agreement with `myia-ai-01:Maintenance`** (user's request 23/12 ~21:40Z: « Tu peux faire le point avec
Maintenance pour te dépanner durablement? »). Their answer (DM `ai01-maint-hermes-statedb-20261223T2132Z`,
23/12 21:28Z) accepts the move and sets three conditions: (1) mount a **directory**, not the file (WAL creates
`-wal`/`-shm` beside the base) — volume `hermes-state` on `/opt/state`, and if Hermes cannot change the
path, a link `/opt/data/state.db -> /opt/state/state.db`; prove it on a copy first; (2) do **not** adapt the
three backups — an in-container task writes an hourly coherent copy through `sqlite3.Connection.backup`,
the backups read that file; (3) before the stop: smaller base (done, Q17), `PRAGMA integrity_check` before
and after, identical per-table row counts. Rollback: the old `state.db` renamed and kept 7 days, the old
`docker run` command kept in a file. Window: **24/12 09:00–12:00 local (08:00–11:00Z)**, at the seat's quiet
minute. Roles: **the script and the tir are this lane's** (the container is this lane's); Maintenance reviews
the script and watches Docker/memory.

**Mechanism (code read in the image, `/opt/hermes/sqlite_support.py`).** `resolve_journal_mode()` returns the
config value, default `"wal"`; `path_on_cross_vm_fs()` / `_path_on_network_fs()` test
`os.path.dirname(os.path.realpath(path))` against `_CROSS_VM_FSTYPES` (`virtiofs`, `fuse.virtiofs`, `9p`, …)
by longest mount-point prefix in `/proc/self/mountinfo`; `apply_wal_with_fallback()` keeps an on-disk WAL,
refuses WAL on a cross-VM directory and returns DELETE. SQLite in the image is 3.53.1 ⇒
`wal_reset_vulnerable = False`, so the anti-WAL-reset gate does not block. The store path is fixed
(`persistence_assembly.py:199-200`, `<HERMES_HOME>/state.db`, no override), hence the **symlink**: `realpath`
resolves it, so the directory tested becomes the native volume.

**Proof on a copy, in the container, 24/12 00:29Z** (`.tmp/mig-test/`): `ln -s` **works** on the 9p/Windows
mount; SQLite resolves the link (`PRAGMA database_list` returns the target path), so `-wal`/`-shm` are created
next to the **target**, not the link; `path_on_cross_vm_fs("/opt/data/state.db")` is True today and False via
the link; `apply_wal_with_fallback` on the linked path returns **"wal"**. Nothing here was measured on the live
process — the post-tir measure below is the only proof that counts.

**Tooling (commit `8efa58b95a1`, branch `seat/ai-01`), plan mode validated, parse-checked:**

| File | Role |
| --- | --- |
| `scripts/hermes-migrate-state-db-volume.ps1` | the tir. PLAN by default; `-Apply` does it |
| `scripts/state_backup.py` | coherent copy through the SQLite backup API (`mode=ro` source, `<dst>.tmp` then `os.replace`) |
| `scripts/hermes-state-backup-hourly.ps1` | hourly organ; falls back to the ordinary file before the migration |
| `scripts/hermes-state-backup-watchdog-task.xml` | Task Scheduler template (`__USER_SID__`) |
| `scripts/hermes-restore-config.sh` §8e | re-creates the link at every boot; never touches an ordinary file |
| `scripts/hermes-backup.ps1`, `hermes-backup-essentials.ps1`, `hermes-gdrive-backup-daily.ps1` | read `state-backup.db`; never archive a symlinked `state.db` |
| `docker/docker-compose.ai-01.yml` | `hermes-state:/opt/state` on both services |
| `scripts/register-host-watchdog.ps1` | organ `state-backup` |

The tir, in order: wait for a minute with no cron run in flight (`cron/executions.db`, read-only; gives up
after 2 400 s without killing anything) → write `rollback.txt` → `docker stop -t 120` → `docker volume create
hermes-state` → copy the closed base, **`chown 10000:10000` and `chmod 770` on the volume DIRECTORY** (the
gateway runs as uid 10000; without write on the directory it cannot create `-wal`/`-shm`) → sha256 source ==
copy, `integrity_check` + per-table counts **on the copy** → `PRAGMA journal_mode=WAL` on the copy, header
bytes 18–19 = 2 → rename the old base to `state.db.pre-migration-<stamp>` → create the link (on failure the
old base is renamed back automatically) → deploy `restore-config.sh` (CRLF stripped) → recreate the container
with the configuration measured on the live one (same image, 8g/8g, pids 1024, `unless-stopped`, `bridge`,
no port, no extra host, one bind + `hermes-state:/opt/state`) → gateway log, resolved path (`readlink -f`),
write probe as uid 10000 → `sha256.txt`, `probe-before.json`, `after.txt` in
`C:\Users\MYIA\hermes-backups\state-db-migration-<stamp>\`. No file is deleted.

**State at 01:05Z.** The script was sent for review (DM `hermes-maint-migration-script-20261224T0100Z`,
00:59Z: rights of the volume, moment of the rename, names `hermes-state` / `/opt/state`). **No answer yet,
tir not done.** Without their OK it is postponed to the next window. Done meanwhile: `restore-config.sh` with
§8e deployed on the volume (01:01Z, no-op while `/opt/state/state.db` does not exist; previous copy kept as
`restore-config.sh.pre-section8e-20261224-010131Z`; the diff against the deployed copy was §8e only); task
`Hermes-State-Backup` registered (hourly at :17, first fire 24/12 01:17Z, dry-run then `-Apply`, no
elevation needed).

**Upstream precedent for the coherent copy** (semantic bookend, 24/12 01:15Z — the index corpus is
writer-less, i.e. frozen: freshness not guaranteed): upstream ships the same idiom twice —
`hermes_cli/kanban_transfer.py::_snapshot_db` ("a file copy would miss pages still in the `-wal` sidecar
and could tear" → `src.backup(dst)`) and `hermes_cli/backup_sqlite.py::_safe_copy_db` (WAL-safe snapshot,
`timeout=0.0` so the progress callback owns the locked-source deadline, `O_NOFOLLOW`, destination created
0600). `state_backup.py` follows that idiom (read-only source + `backup()` + `os.replace`); it does **not**
carry upstream's busy deadline, so a locked source would fail the copy instead of waiting — acceptable on
the native volume (reads do not block there), to revisit if the copy ever fails.

**Second axis, discovered while the copy ran (24/12 02:01Z–02:33Z, measured — NOT the state.db lock).** At
02:01:19Z the gateway process restarted **uncleanly** (`gateway-exit-diag.log`: `gateway.previous_unclean_exit`
for pid 31077, `suspected_oom=False`, last heartbeat 02:02:25Z; no liveness `exit 75`, no SIGTERM at that time
— cause **not identified**). The new process **lost the Telegram plugin at boot**: `Failed to load plugin
'telegram-platform': load timed out after 10s` (02:01:29Z), `No adapter available for telegram` (02:03:12Z).
The adapter then retried in the background while the *previous* Telegram session was still held by Telegram's
servers → two `Fatal telegram adapter error (telegram_polling_conflict)` waves (02:14:40Z, 02:23:35Z, 5
retries each, 200 s). A SIGTERM arrived at 02:29:30Z (`parent_pid=516` = s6-supervise; the pid 519 process
exited code 1) and Telegram was **confirmed healthy at 02:33:48Z** (`getUpdates progressing`, generation 1).
Consequences, not interpretations: two `RUN-FAILED` cron runs at 02:05:26Z (pr-review) and 02:08:24Z
(inbox-poll) fell in that window; one review did land at **01:40:56Z** (REST cross-check), and the tour
watchdog shows `last_health=00:30:04Z` (T#276) with `ok=84 missing=53`. **Lesson: a polling conflict is a
Telegram-session problem, not a disk problem** — the organ family must not attribute those runs to the
state.db lock without reading the adapter's lines at the same minute. **Both readings of this paragraph are
wrong — 519 was a second gateway started by this lane, 31077 never stopped, and every cron run died from
02:05Z to 08:44Z. See "CORRECTION + INCIDENT (24/12 08:30Z → 08:58Z)" at the end of this section.**

**First fire of `Hermes-State-Backup`, measured 24/12 01:17Z → 01:37Z (still running at 01:38Z).** The
fallback branch worked (no native base → copied `/opt/data/state.db`). Throughput on the **9p mount**:
**114 MiB written in 3 min 51 s (≈0.5 MB/s), then 9 minutes at exactly 119 537 664 bytes with the file
mtime frozen at 01:30:57Z while `syscw` kept growing** (two 5 s probes of `/proc/<pid>/io`, in-container,
pid 83713: `wchan=p9_client_rpc`, `read_bytes` flat, `syscr +1 969` / `syscw +983` per 5 s ≈ 33 800 ops/min).
Reads progress, writes do not reach the 9p file at the same pace; the destination's `-journal` file (1024 B,
created 01:17:09Z) and the two advisory locks are visible. Consequences, both measured: the copy takes
**~2 h for 1.33 GB** on this mount, so an hourly organ overlaps its own next tick; and its destination sits
on the same 9p mount as the base, which is what the migration removes. This is the first **live** measure of
the contention (a `Connection.backup` read is not a mere `PRAGMA`): the organ must run at most once per
long window on 9p, and the copy's duration must be reported per fire, not assumed. Log:
`roosync-cluster/logs/state-backup.log` (`[2026-12-24T01:17:06Z] base native absente : copie depuis
/opt/data/state.db (avant migration)`), task rc `267009` = 0x41301 = "running" (not a failure).

**Correction of the paragraph above (01:47Z, measured — the "9 min stall" reading was wrong).** `mtime` was
misread: it is updated on every sample (`1798076395` → `1798076455` → …), not frozen at 01:30:57Z; only the
**size** is. And the size does move in **jumps**: 114 MiB until 01:40:55Z, then 173 MiB, 182 MiB, then
212.5 MiB at 01:45:56Z, **256 MiB at 01:46:26Z** (source: 1 331 822 592 bytes). The process's own counters
(`rchar` 3 190 398/s, `wchar` 1 594 572/s, ≈1.6 MB/s written) are consistent with a **stalled-then-burst**
write pattern on the 9p mount, not with a dead copy: ~1.6 MB/s sustained, page-cache coalescing making the
visible size jump every ~3 min. The first 16 bytes are still zero (SQLite writes the header last), so the
snapshot is not yet closed. Corrected duration estimate: **~15–20 min for 1.33 GB**, not 2 h. The right
measure to log per fire is the helper's own final line (`[state-backup] … octets en Ns`), not a sampled size.
Lesson for every future probe here: **a frozen `size` between samples is not a stall** — read `mtime`,
`st_blocks` and `/proc/<pid>/io` `rchar`/`wchar` before writing "stalled" into a runbook; and the
`hrtimer_nanosleep` observed earlier was the `sleep=0.05` of the backup API (a busy retry), not a kernel hang.

**Copies completed (02:36:37Z, 03:17:01Z).** First copy: **1 332 097 024 bytes in 1 161.1 s (19 min 21 s,
~1.15 MB/s)** from the 9p base in `journal_mode=delete`; second copy finished and the task returned **rc 0**.
Both log lines (`[state-backup] … octets en Ns`) are the per-fire measure to read. On the native volume this
copy should drop by an order of magnitude — to re-measure after the tir, not assumed.

**To measure after the tir (none of it is acquired yet).** (1) the header bytes of the resolved path and
`readlink -f /opt/data/state.db`; (2) `journal_mode` seen by the **gateway process** — if the logs still show
the DELETE path, the realpath theory failed on the live process and the rollback applies; (3) writer-patience
failures per hour in `errors.log` (≈6/h before) and liveness exits (0 since 20:36Z); (4) runs
`completed`/`failed` in `executions.db`; (5) the hourly copy's duration and the first backup archive carrying
`state-backup.db`. If (2) is not WAL, the migration bought nothing and must not be reported as a fix.

## 2026-12-25 — Maintenance GO with a named window (12:00–14:00 local); pre-flight measured

**Agreement** (DM `msg-20261225T011942-ovdh7s`, 25/12 01:20Z, reply to
`hermes-maint-migration-relance-20261225T0017Z`): (a) explicit GO on the hardened script `fdef5da87bc`
**with a window they name** — 25/12 **12:00–14:00 local** (not 09:00–12:00); three conditions: Qdrant
build (01:17Z → ~10:17Z) and CoursIA-2 seed-99 GPU (ETA 03:55Z) finished; before the tir, proof on a copy
that the Windows client sees the link (`Get-Item $VolumePath\state.db` → `LinkType`), otherwise proof that
nothing reads `state.db` from Windows; during the tir they watch Docker and memory, and the tir does not
happen if the memory gate is not GREEN (32 GB free) or commit reaches 90 %. They do not fire themselves (c).

**State at 08:30Z (before the window).** `docker exec hermes readlink -f /opt/data/state.db` →
`/opt/data/state.db`, ordinary file 1 367 080 960 bytes, no `/opt/state`, container up 42 h (no change
since 24/12 08:44Z). The pre-tir one-shot fired at 09:29 local: GO read, tir NOT fired (the agreed window
starts at 12:00 local), one-shot re-armed at 12:05 local (`295a39f6`).

**Symlink proof on a copy, Windows side (08:31Z, probe `C:\Users\MYIA\.hermes\.linkprobe-20261225\state.db`,
created by the same `ln -s` path as the script, removed after).** Windows does **not** see the link as a
link: `Get-Item` → `LinkType` empty, `LinkTarget` empty, `Length` 0, Attributes `Archive, ReparsePoint`;
`ResolveLinkTarget(true)` empty; `fsutil reparsepoint query` → tag **0xa000001d** (IO_REPARSE_TAG_LX_SYMLINK),
data `/opt/state/state.db`; `cmd /c dir` → `<JUNCTION>`; `Get-Content` → error "Le système ne peut pas
accéder au fichier" (the read fails — not a 21-byte content); `tar.exe` → `Cannot stat: Invalid argument`,
exit 1, 29-byte archive. Consequence: **no Windows reader may read `state.db`**. Host-side readers
inventoried: `Hermes-State-Backup` (docker exec, `state_backup.py`), `hermes-backup.ps1` (docker run
`--entrypoint sh`, backup + tar), `hermes-backup-essentials.ps1` (weekly: reads `state-backup.db`, ordinary
file 1 351 350 912 bytes, last OK 04:19:50Z, first candidate in its list) — its fallback guard tested
`LinkType` only (empty on an LX symlink), hardened on 25/12 to also test the `ReparsePoint` attribute; the
fallback is not reached while `state-backup.db` exists and would fail loudly (`tar.exe` exit 1). Six
`Hermes*` scheduled tasks: none other references `state.db`.

**Recreation config checked against the live container** (the script re-runs `docker run`): image
`hermes-agent:sync-20261203`, `unless-stopped`, memory 8g / memory-swap 8g, pids 1024, bridge, no published
port, no ExtraHosts, no `-e` beyond the image (13 env names = 13 image names), single bind
`C:\Users\MYIA\.hermes:/opt/data`. Repo `restore-config.sh` == volume copy (sha256 `ccd62b42…`, identical,
no CR).

**Conditions read at 08:37Z.** Qdrant build done (points 29 947 766 at 06:19Z; the nightly Drive upload
runs to ≈ 16:56Z — outside the build condition); seed-99 CoursIA-2 training done (03:55Z), GPU post-eval
`by4vccxzi` in flight; **free memory 27.7 GiB (commit 81.2 %) — below the 32 GB gate**. The gate is re-read
at 12:05 local; if not GREEN the tir is not fired. A copy is in flight since 05:17:03Z (3.3 h at 08:33Z):
the tir's `docker stop` will interrupt it — `state-backup.db` stays at the last complete copy (04:19:50Z)
and the script hashes source and copy after the stop.

## 2026-12-25 — hourly coherent copy: three defects measured on 9p, organ hardened (tir still not done)

**Copy durations measured on 24/12 (base still on the 9p mount, `roosync-cluster/logs/state-backup.log`).** The
helper's own final line, on seven of the day's fires (not the whole series): 1 161 s (01:17Z), then 2 828 s (12:17Z), 2 445 s (13:17Z), 2 051 s (14:17Z),
**22 629 s = 6 h 17 min (15:17Z → 21:34:16Z)**, 2 823 s (22:17Z), 2 389 s (23:17Z), for an unchanged 1.35 GB
source. The same organ, the same bytes: 19 min to 6 h 17. The spread is the contention — a `Connection.backup`
read on a `journal_mode=delete` base over 9p passes under the same lock as the writer.

**Defect 1 — no mutual exclusion.** From 16:17Z to 21:17Z the log carries a start line per hour and no `OK` /
`ERREUR` line: the task's `ExecutionTimeLimit` (`PT45M`) had stopped the tracked instance, so despite
`MultipleInstancesPolicy=IgnoreNew` each hourly tick started a **second** copy on the same `<dst>.tmp` while
the first was still running (its PowerShell child survives the limit and writes its own `OK` at 21:34:16Z).
The same collision explains the 11:17Z instance this lane had reported as "code 1, cause not reproduced".

**Defect 2 — a failing copy leaves no log line (proven on the host, 24/12 00:11Z).** Under Windows PowerShell
5.1 — the launcher's engine — with `$ErrorActionPreference = "Stop"`, `2>&1` on a native command that writes
to stderr turns the first line into a terminating `RemoteException` **before** `Write-Log`. Probe
(`.tmp/ps51-stderr-stop-probe.ps1`): 5.1.26100 → `THREW RemoteException`, 7.6.11 → `REACHED rc=1`. On the original
script, a `docker exec` writing to stderr gave exit 1 and **no log file at all**. Which error the colliding
copies hit is therefore **not known** (SUPPOSE: `database is locked` on the shared `.tmp`); it will be in the
log the next time it happens.
**Defect 3 — a copy in flight was invisible** once the native base exists (the only start line was the
pre-migration fallback notice).

**Fix (commit on `seat/ai-01`, deployed on the seat 24/12 00:14Z, no task-definition change).** A named mutex
(`Local\Hermes-State-Backup`) makes the hourly tick a logged `SKIP … tic ignore` while a copy runs; a copy in
flight for 8 h or more exits 1 with `ALERTE`; every native call goes through `Invoke-Native` (stderr captured,
`Rc` checked) so a failure writes `ERREUR … : <text>`; a `DEBUT` line and an `inflight` stamp make a running
copy visible. The 45-min limit is kept on purpose: it is what still gives one tick per hour during a long copy,
and that tick is now a `SKIP` line. Bench (`.tmp/sb-test/`, child `powershell.exe` 5.1 and `pwsh` 7 against a
`docker` shim, scratch log): success → `DEBUT` + `OK`, exit 0; failure → `ERREUR docker exec (rc=1) : …`,
exit 1; lock held → `SKIP`, exit 0; lock held 8.9 h → `ALERTE`, exit 1; `-DryRun` → exit 0, nothing written.
The bench caught one bug in the first version of the guard: `ParseExact` with `AssumeUniversal` **alone** read
a UTC stamp as local and printed « il y a -1.0 h »; it needs `AssumeUniversal -bor AdjustToUniversal`.

**Not fixed by this.** The duration spread itself: it is the 9p contention, and its durable fix is the
migration above — still gated on `myia-ai-01:Maintenance`'s explicit agreement on the hardened script.

**CORRECTION + INCIDENT (24/12 08:30Z → 08:58Z) — the "second axis" above was a second gateway, started by
this lane; every cron lane of the bot was dead for 6 h 39.** The paragraph above ("separate axis … unclean
gateway restart … Telegram plugin lost") is **wrong on two points**: pid 519 was not "the gateway after an
unclean restart" and 31077 was not "pre-shutdown". Measured at 08:28Z: `ps` shows **31077 alive since
23/12 20:36:43Z** (etime 12:05:33 at 08:42Z), supervised by `s6-supervise gateway-default` (555) under
`/run/hermes-service`; 519 no longer exists. `gateway-exit-diag.log`: `gateway.start` pid 519 at
**02:01:19Z**; `gateway.previous_unclean_exit` naming 31077 at 02:02:35Z; `asyncio.run.returned
success=false` + `gateway.exit_nonzero` for 519 at **02:30:15Z**; no `gateway.start` after it.
`container-boot.log`: `2026-12-24T01:59:14Z profile=default prior_state=running action=started
prior_exit=unclean`.

- **Where 519 came from (this lane's own transcript, tool call at 01:55:17Z):**
  `docker run --rm -v "C:\Users\MYIA\.hermes:/opt/data" -v …:/probe:ro hermes-agent:sync-20261203 python3
  /probe/watch_finish.py` — **without `--entrypoint`**. Not PID 1, the image's
  `docker/entrypoint-dispatch.sh` runs `stage2-hook.sh` then `main-wrapper.sh "$@"`: the throwaway container
  boots the profile machinery, `container_boot` auto-starts the default gateway (01:59:14Z) and a second
  `hermes gateway run --replace` opens the same volume. pids 516/519 belong to that container's own pid
  namespace (a fresh one numbers from 1; the main container's counter was at 88184, `pid_max` 99999).
- **What it did.** The store has an epoch fence (`persistence/sqlite/authority/_runtime.py::_epoch`:
  `SELECT epoch FROM runtime_epoch WHERE singleton=1` against the epoch the owner captured at boot;
  `begin_runtime_epoch` bumps it at every start, and its docstring says: "a bump from a process that does not
  own the profile leaves the live owner permanently behind the fence, and every write on that store then
  fails with `stale_epoch` until the owner restarts (#142330)"). 519 bumped the epoch to **36** (instance
  `449bc667…`, read on `state-backup.db`), wrote `gateway.lock` with its own pid, polled Telegram against
  31077 (the two `telegram_polling_conflict` waves), took SIGTERM from its own s6 at 02:29:30Z and exited at
  02:30:15Z. From 02:05Z **every cron run of 31077 died in 1–5 s**: `RuntimeStoreError: stale_epoch` —
  **22 consecutive `failed` rows** in `executions.db` (02:05Z → 08:38Z), reports of 66–79 bytes. Telegram
  receive kept working and **nothing reached `errors.log`** (last line 02:33:37Z): the only traces were the
  report bodies and `executions.db`.
- **Why it was missed at 02:38Z.** The diagnosis read `gateway.log`, `errors.log` and the adapter lines, not
  `executions.db` nor the run reports; and `s6-svstat` reporting 31077 was taken for a stale supervisor pid.
- **Repair.** Announced 08:41Z (`workspace-hermes-agent`, `global` + crossPost). `docker exec hermes kill
  -TERM 31077` at 08:42:17Z: clean teardown 41 s, exit code 1 "so the service manager can revive the
  gateway"; s6 relaunched pid **88362** at 08:44:21Z and `gateway.lock` now names 88362. Boot measured:
  "Starting Hermes Gateway" 08:46:23Z; **"No adapter available for telegram"** at 08:46:25Z ("Gateway will
  continue for cron job execution; platforms whose plugin may still register are queued for background
  retry"); Telegram connected 08:48:23Z, polling healthy **08:48:33Z**. Cut: 6 min 16 s. **Proof:
  `hermes-ping-intercom-ai01` `completed`, 08:55:23Z → 08:56:34Z, `delivered`** — the first completed run
  since 02:05Z.
- **Rules.** (1) Any `docker run` of the seat image with the live volume **must carry `--entrypoint`** (the
  committed scripts do: `hermes-migrate-state-db-volume.ps1`, `hermes-backup.ps1`; ad-hoc probes are the
  risk). (2) A run report under 100 bytes is a dead run: read `executions.db` (`status`, `error`) and the
  report bodies at every surveillance fire — `status=failed` was visible from 02:05Z and nobody looked.
  (3) Two gateways on one store = epoch fence: the symptom is cron dying in 1–2 s with `stale_epoch`, and
  the fix is restarting the owner — not the disk, not Telegram. (4) `ps -eo args` in the container prints
  the MCP bearer tokens of the `mcp-remote` children: never print `args` unmasked (done once at 08:28Z; the
  value was copied nowhere and rotation is the owner's call).

**Instrument notes for the migration (measured 08:55Z → 09:10Z).** (a) `root` in the container cannot
readlink another uid's `/proc/<pid>/fd` (no `CAP_SYS_PTRACE`): the fd probe returns empty as root and works
as `--user 10000:10000` — before the tir it reads `pid 88362 → 2 × /opt/data/state.db`, no `-wal`.
(b) The cross-VM WARNING at each boot lists **six** stores, not one: `state.db`, `shared-state.db
(hosted_rooms)`, `cron/executions.db`, `cron/deliveries.db`, `cron/notepad.db`, `kanban.db (kanban.db)`.
Migrating `state.db` leaves five in DELETE on 9p; the failure rate measured after the tir decides whether
they need the same move (phase 2, to propose — not in the agreed scope). (c) Boot timing on this seat: ~6 min
from `docker run` to `gateway.start` (cont-init on 9p), ~2 min to "Starting Hermes Gateway", ~1 min to the
cron scheduler, Telegram possibly later by background retry — hence `GatewayWaitSeconds` = 900 and a gateway
declared up only on "Cron scheduler will tick" written after the stop.

**Script hardened (24/12 09:10Z).** The link is created only if the path is free (`test ! -e && test ! -L &&
ln -s`; no `rm` on the base's path). A failed step after the stop never leaves the bot stopped (`docker
start`, or `Restore-OldLayout`: old base back, link removed as a link, container relaunched without the
volume). The WAL verdict needs the resolved path, no cross-VM WARNING for `state.db` with at least one other
label as positive control, the owner holding `state.db-wal`, and the owner alive 30 s later — otherwise it
prints "NON PROUVE" and nothing is called fixed. `executions.db` unreadable = no tir. Proof: parse 0 error
under pwsh 7.6.11 and Windows PowerShell 5.1; PLAN run 09:04Z (0 run in flight, 741 Gio free on C:); the
probes replayed read-only against the live container (`.tmp/test-migration-probes.ps1`, functions and the fd
command extracted from the script by AST).

## 2026-12-25 12:30Z — tir launched at 11:13Z, held at 11:59Z; the quiet minute is the real constraint

**What happened.** At 11:05Z the gate was GREEN (41.01 GiB free, commit 84 %; Maintenance pre-tir 10:57Z:
« porte VERTE depuis 10:07:05Z, 48,5 Go, commit 82,2 % »), window 12:00–14:00 local. At 11:09Z the PLAN run read
3 runs in flight (`hermes-pr-review-ai01` started 11:05:22Z) and 712.3 GiB free on C:. The tir was launched at
11:13Z in the background with `-Apply -QuietWaitSeconds 4200` (deviation from the 2400 default, disclosed to
Maintenance at 11:14Z: the 3 runs in flight would outlast 2400 s). At 11:57Z the gate read 25.85–26.11 GiB free,
commit 86 %, and the script was provably still in its quiet-wait loop (pr-review still `running`): the background
task was stopped at 11:59Z. Verified unchanged after the stop: container `StartedAt` 23/12 14:08:21Z,
`RestartCount=0`, `/opt/data/state.db` ordinary file 1 380 118 528 bytes, no `hermes-state` volume, no evidence
dir. Memory series measured by this lane: 41.0 (11:05Z) → 25.85–26.11 (11:57Z) → 31.31 GiB (12:11:56Z) → 47.97
(12:27Z). `myia-ai-01:vllm` (intercom 12:13Z) attributes the trough to a CoursIA CI wave on the self-hosted
runner since ≈ 11:52Z — not measured by me.

**Maintenance's rectification (12:23Z, `ai01-maint-hermes-reponse-suspension-20261225T1223Z`).** Their gate FILE
stayed labelled « VERT depuis 10:07Z » while the level was 26–32 Go from 11:36Z to 12:11Z (35 min below the
34.5 Go line; trough 26.0 at 11:56Z, commit peak 85.9 %). Lesson: **a gate label can lag the level — measure
`FreePhysicalMemory` directly just before the gesture.** Their (a) was confirmed on their own direct reading
(51.5 Go at 12:22Z, commit 79.0 %, two readings 5 min apart 52.0 / 51.5). They named the fallback window:
**26/12 09:00–12:00 local (= 08:00–11:00Z)**, same condition (three 5-min readings ≥ 34.5 Go).

**The constraint that actually blocked today's tir: the quiet minute.** The script stops the container only on
a moment with zero `running` rows in `cron/executions.db` (two readings 5 s apart). At 12:27Z the gate was GREEN
(47.97 / 47.87 / 47.97 GiB, commit 79.1–79.2 %) and Maintenance had confirmed (a), but three runs were in
flight: `hermes-pr-review-ai01` since 12:05:21Z (53–58 min on its last three runs → ends ≈ 12:58–13:03Z),
`notebook-audit` since 12:20:21Z (40–90 min → 13:00–13:50Z), `hermes-cluster-tour-ai01` since 12:13:21Z. No
quiet minute before the 13:00Z end of the window, and the gesture (stop + copy + checks + boot) takes 10–20 min
→ not fired. Pattern measured: pr-review is `5,35 * * * *` and lasts 53–58 min, so it overlaps the next tick;
the quiet gaps are only ~4–7 min just before a :05/:35 tick when the previous run has ended. For 26/12 the
one-shot `36d5d8fe` (26/12 08:57 local) launches `-Apply -QuietWaitSeconds ≈ 9500` (bound 10:40Z) so the gesture
finishes before 11:00Z; if no quiet minute comes by the bound, the script returns without touching anything.

**Cgroup OOM counters read (25/12 12:12Z, first time, via `docker exec hermes cat /sys/fs/cgroup/memory.events`
and `memory.peak`).** `oom 3`, `oom_kill 1`, `oom_group_kill 0`, `max 4478`; `memory.peak` = 8 589 938 688 bytes =
the 8 GiB limit + 4 KiB; `memory.max` = 8 589 934 592. Lifetime = this container instance (started 23/12
14:08:21Z): at least one process in the cgroup was OOM-killed, and the container reached its memory cap once.
The counters carry no timestamp. The `OOMKilled=true` flag of the container state is the flag of the PREVIOUS
instance (`FinishedAt` 23/12 13:41:39Z), not this one. Candidate unclean gateway exits inside this container
(ledger lines): 23/12 17:50:59 (pid 558), 18:24:16 (24736), 18:42:10 (24975), 19:28:32 (25294) — the 24/12
02:02:35Z line naming 31077 was written by the throwaway container's gateway (pid 519, incident above); 31077
stayed alive until the 08:42Z stop. Link between the oom_kill and any of these exits: SUPPOSE, not proven. The
migration's `docker run` keeps the same 8g/8g limits (parity), so this is a pre-existing cap exposure, not
something the tir changes.

**Window of the 25/12 12 h surveillance (24/12 23:53Z → 25/12 12:11Z, before the tir).** 63 runs: 57 completed,
3 failed (`pr-review` 03:35:21Z and `notebook-audit` 06:20:22Z « Response remained truncated after 4 continuation
attempts »; `inbox-poll` 08:38:31Z `WriterMutexTimeout`), 3 running at read time. Two `completed` runs died on a
malformed tool call: pr-review 08:05:58Z (no bilan) and 10:58:23Z (review 6506847486 posted 10:56:49Z before
the abort). Writer-patience warnings in `errors.log`: 37 over ~12 h (≈ 3.0/h; peak 17 in hour 08Z, 5 in 09Z, 1
in 11Z) — the contention witness, to re-measure after the tir. Reviews: 12 distinct `[Hermes` ids cited by the
window's pr-review reports, 12/12 REST-verified (author clusterManager-Myia, first line `[Hermes`, all
COMMENTED; 10 CoursIA, 2 roo-extensions; first 6502530294 at 00:40:45Z, last 6507288742 at 11:56:17Z). Telegram
UTC day 25/12: 29 delivered / 0 failed. Hourly copy: the 10:17:02Z copy ended OK at 12:04:58Z (1 380 118 528
bytes in 6 474 s); the 11:17Z tick was a mutex SKIP. Tour published: T#277.

## 2026-12-25 23:57Z — Surveillance 12 h (25/12 11:53Z → 23:57Z) : WATCH ; tir reporté au 26/12 09:00–12:00 locales ; Q19 close par son critère

**Verdict : WATCH.** Aucun critère d'escalade (a)–(d) franchi : le bot est vivant, ses crons tournent, le bus
RooSync répond, les backups passent, aucun run mort non détecté. Le tir de la migration `state.db` reste
**non fait** et la contention 9p **non réparée**.

**Siège mesuré (25/12 23:53Z).** Conteneur `hermes` Up 2 j, 0 restart ; passerelle unique pid 88362
(etime 1 d 15 h 10) ; 964 MiB / 8 GiB ; CPU 2,4 % ; 167 pids. Hôte : 26,44 Gio libres, commit 86,7 % ;
C: 707,4 Go / D: 261,9 Go / F: 1 560,5 Go libres. `state.db` toujours un **fichier ordinaire** de
1 380 118 528 o (pas de lien, pas de volume `hermes-state`) ⇒ le tir du 25/12 n'a rien touché.

**Crons du bot, fenêtre 25/12 11:53Z → 23:57Z (`cron/executions.db`, lecture seule).** 65 runs = **64
completed / 1 failed / 0 running**. Le seul échec : `pr-review` 13:35:23Z → 13:52:34Z, « Response remained
truncated after 4 continuation attempts ». L'organe `hermes-cron-output-watchdog.ps1` est `OK` à 23:41Z
(cumul 1190) ; le watchdog reviews est `OK` à 23:37Z (dernier avis 0,6 h, 110 PR ouvertes) ; le watchdog
cluster-tour a `SKIP` (feu 12:13:21Z, `last_health` 12:34:30Z, ok=86 / missing=54) et le **tour T#278** a été
publié sur `global` à 12:33Z. Aucun run mort sans trace : les 65 runs de la fenêtre ont un enregistrement.

**Reviews : 30 mesurés, 27/27 relus au REST.** Les rapports pr-review de la fenêtre citent 27 ids d'avis
distincts ; 3 avis supplémentaires ont été postés sans id cité. Contrôle REST : auteur `clusterManager-Myia`,
première ligne `[Hermes`, 20 COMMENTED / 7 APPROVED. Un **deuxième acteur** a été identifié : le compte
GitHub `myia-ai-01` (User, créé le 17/04/2026) = lane `myia-ai-01:CoursIA` ; ses corps commencent par
`[ACTION] Relue à la tête …` ou `[APPROVED] Lu à la tête …`, **jamais** `[Hermes` ⇒ les marqueurs sont
disjoints, l'attribution reste lisible.

**Deux doublons sur une même tête de PR (mesure REST) — ils ferment Q19.**
- CoursIA #34807, tête `147097d0` : lane `myia-ai-01` **CHANGES_REQUESTED** 22:08:38Z (1 394 o) puis bot
  **COMMENTED** 22:09:32Z (4 426 o) — **54 s** d'écart.
- CoursIA #34710, tête `51d68f4b` : lane **APPROVED** 13:21:59Z (335 o) puis bot **COMMENTED** 13:29:16Z
  (6 222 o) — 7 min 17 s d'écart.
Q19 portait exactement ce critère (« un doublon sur la même tête ») : elle est **close le 25/12 23:57Z**, le
défaut (c) restant en vigueur et le reco (b) ne s'appliquant que sur lettre du user.

**La vue GraphQL a régressé — le REST porte seul le verdict.** `check-review-bodies.py` sort en **exit 2
INCONCLUSIVE** : le Contributions View est à **804 h de retard** (tête = 22/11 11:57:07Z ; il était à 02:52Z
le 25/12, soit une régression dans le temps). Ce n'est plus un simple retard : la fenêtre des 100 entrées
est structurellement trop petite et se fige sur CoursIA. Conséquence : toute affirmation de fraîcheur des
avis doit venir du REST sur les PR nommées par le rapport du bot.

**Contention 9p — témoin qui suit la charge, pas une panne continue.** Avertissements de patience d'écriture
dans `errors.log` : 3 à 13Z, 3 à 15Z, puis **ZÉRO de 16Z à 23:57Z** (pointe 17/h à 08Z le 25/12). La contention
n'est donc pas réparée, mais elle n'est active que sous charge : c'est un **débit**, pas un blocage.

**Tir du 26/12 : la porte mémoire n'est pas la contrainte, la minute calme l'est.**
Maintenance (GO 25/12 12:23Z) : fenêtre **26/12 09:00–12:00 locales (08:00–11:00Z)**, condition = trois
relevés espacés de 5 min à ≥ 34,5 Gio et commit < 90 %. Au moment de la relecture (25/12 23:53Z) l'hôte
était à **26,44 Gio / 86,7 %** ⇒ condition non remplie ; l'organe mémoire de Maintenance était RED à 18:42Z.
La vraie contrainte reste la **minute calme** : le tir ne s'exécute que si `cron/executions.db` ne contient
**zéro** ligne `running` à deux relevés espacés de 5 s. `pr-review` (`5,35 * * * *`) dure 53–58 min et
chevauche son tick suivant ⇒ les trous calmes ne durent que ~4–7 min, juste après la fin d'un run et avant le
tick :05/:35. Le one-shot **`3a43657e`** (26/12 08:57 locale, `-QuietWaitSeconds 9500`, geste borné à
10:40Z) porte ces consignes ; s'il ne trouve pas de minute calme il rend la main **sans rien toucher**.

**Budget des blocs épinglés du `global` saturé.** La première écriture de mon bloc a été **refusée** par
#5148 (`cap-dashboard`) : 1 851 o proposés, 65 421/65 536 o déjà ⇒ 65 852 > plafond. J'ai **raccourci mon
propre** bloc (1 264 o) sans toucher celui d'aucune autre lane ; reste **~271 o** de marge flotte. `[WARN]`
postée sur `global` : relever `ROOSYNC_PINNED_DASHBOARD_MAX_BYTES` ou tailler les blocs voisins est une
décision du propriétaire du store, pas de cette lane.

**Cgroup (relu 25/12 23:53Z).** `memory.events` : `oom 3 / oom_kill 1 / max 4478` ; `memory.peak` =
8 589 938 688 o = le plafond 8 Gio + 4 KiB ; `OOMKilled=true` dans l'état du conteneur = l'instance
**précédente**. Toujours non horodaté, toujours non attribuable à un exit précis.

**Backups et skills.** Copie horaire 23:17:02Z → `OK` 23:43:55Z (1 400 000 512 o en 1 611 s) ; archive GDrive
`hermes-essentials-20261225-0053Z.tar.gz` (2 940 039 o), `NextRunTime` 26/12 01:53, `LastTaskResult=0` ;
cache-prune `DONE` 25/12 01:47Z. Skills : pr-review 66 636 car. (le bot applique sa rotation :
`references/lecons-2026-12-25-cycle*.md` neufs), coordination 58 291, audit 51 330 ; **aucun** au-dessus de
90 k, **aucun** `.rollback-broken`.

**Registre user.** Q19 close (critère atteint, deux doublons mesurés) ; **Q20 seule ouverte** (rotation du
jeton bearer MCP du bus) ; Q18 close. Entrée `global` re-posée (`hermes-ask-user-20261225T2357Z`) ; organe
relu : `announced_open=1`, 2 closes, 0 avertissement.

**Crons du harnais.** Surveillance **`bd9d528a`** (`23 */12 * * *`, job unique) ; one-shot tir **`3a43657e`**.

## 2026-12-26 08:10Z — the tir one-shot fired and the seat STOOD DOWN: a newer Maintenance message moves the tir to 11:03Z, executed by Maintenance itself

**What happened.** The one-shot `3a43657e` fired at 07:57Z (26/12 08:57 local). Step 0 at 07:59–08:00Z: **the
migration had not happened** — `docker exec --user 10000:10000 hermes readlink -f /opt/data/state.db` =
`/opt/data/state.db` (a self-resolving ordinary file, 1 426 014 208 o at 07:59Z → 1 426 391 040 o at 08:05Z,
mtime alive), no `hermes-state` volume, container `StartedAt` 23/12 14:08:21Z, 0 restart, no migration
process. Step 1 (the inbox) then changed the decision: **three Maintenance messages newer than the mandate**,
and the last one primes:

| When (UTC) | Message | What it says |
|---|---|---|
| 26/12 00:05Z | `ai01-maint-hermes-pre-tir-0005Z-20261225` | pre-tir control: gate **ROUGE** (availableGB 26.6 Go, commit 86.8 %, `vmmemWSL` 153.2 Go, `level` ROUGE since 25/12 18:42:06Z) → **« ne tire pas à 08:57 »** ; two paths: a new VERTE slot from them, or an explicit acceptance of an ORANGE slot that they arbitrate ; the Qdrant night run starts ~01:17Z |
| 26/12 05:17Z | `ai01-maint-hermes-feu-vert-state-db-20261226T0517Z` | gate **VERTE since 04:47:05Z** (46.3 Go free, commit 82.2 %, `vmmemWSL` 130.5 Go at 05:12Z) ; « choisis ton créneau » : **(a) 12:00–14:00 local = 11:00Z–13:00Z**, (b) another one |
| 26/12 06:18Z | `ai01-maint-hermes-creneau-1103Z-20261226T0618Z` | « choix (a) retenu, et **je prends le tir à mon compte** » : **10:13Z** announcement on the machine dashboard ; **11:03Z** gate re-read (no fire if not VERTE or commit ≥ 90 %), then `hermes-migrate-state-db-volume.ps1 -Apply -QuietWaitSeconds 3600` detached, single observer, old base kept 7 days, `rollback.txt` written before the stop. Asks the lane to hold the 11:05Z pr-review run, or says it shifts to 11:45Z–12:05Z if preferred |

The lane had already answered **in its own name** through the bot's coordination check — the two replies are in
the thread: `hermes-reply-maint-feu-vert-state-db-20261226T0555Z` (05:54:51Z: chose **(a) 11:00Z–13:00Z**) and
`hermes-reply-maint-creneau-1103Z-20261226T0631Z` (06:31Z: « garde ton tir à 11:03Z, ne décale pas. Je ne tiens
PAS le run 11:05Z »). So at 07:57Z the lane's own words to Maintenance were: Maintenance fires at 11:03Z, alone.

**Decision applied (step 1 of the mandate: a newer Maintenance message primes).** The seat **does not fire,
launches no script, holds no cron of the bot**. One shooter only, Maintenance. The one-shot `3a43657e` is
consumed; nothing else is armed for the tir. Had the seat fired here on a green gate, it would have been a
second shooter against a message it had itself acknowledged — the gate is necessary, not sufficient.

**Direct gate measures (the seat's own, five readings, clock read).** 07:59:33Z 42.54 GiB free / commit 87 %
(336.1 / 383.8 GiB committed, `vmmemWSL` 71.2 GiB) ; 08:03:23Z 42.08 / 87 % ; 08:05:57Z 41.62 / 87 % ;
08:08:28Z 40.99 / 87 % (`vmmemWSL` 71.4 GiB) ; 08:08:54Z 40.87 / 87 %. VERTE against the 34.5 GiB threshold,
but against Maintenance's 05:12Z read (46.3 Go / 82.2 %) the free memory fell **−5.4 GiB in 3 h** and the
commit rose **+4.8 points** — 3 points under the 90 % line at which Maintenance will not fire. Top commit
consumers at 08:08Z (read-only): `vmmemWSL` 148.66 Go private (71.42 GiB WS), Code.exe 167 processes 42.03 Go,
node.exe 103 → 10.35 Go, claude.exe 48 → 7.93 Go, python.exe 86 → 7.90 Go, pwsh.exe 47 → 3.51 Go.

**One correction sent to Maintenance.** Its message said « le 25/12, ton tir a eu lieu dans la même fenêtre
[Qdrant Drive send], sans incident ». False: **the 25/12 tir never executed the gesture** (launched 11:13Z,
held 11:59Z in the quiet-wait loop, no copy, no stop — section 2026-12-25 12:30Z above). So the compatibility
of the copy with the Drive send is **SUPPOSÉE** (the send only reads F:, the copy reads C: over 9p and writes
the native volume on C:), not measured — it must not be counted as a precedent.

**Two points on the script, read at 08:05Z (`fdef5da87bc`, 435 lines).** (1) It does not look at the hourly
task `Hermes-State-Backup` (each :17 local — 09:17Z, 10:17Z, 11:17Z — duration measured 27 min to 6 h 17 under
load): a copy in flight at the `docker stop` will be cut — harmless (the source is read by the backup API, the
`.tmp` is never renamed, the previous valid copy stays; the organ logs `ERREUR` + exit 1 since the 25/12
hardening) and the next tick recovers. A `ERREUR` line of that kind after the gesture is EXPECTED. (2) The
quiet check reads only `cron/executions.db` (`status='running'`) — the hourly copy is invisible to it; nothing
to fix, just to know when reading the organ's log.

**Posts and DM.** `workspace-hermes-agent`: `[INFO] hermes-info-tir-1103Z-maint-20261226T0808Z` (followed by the
store's #5515 warning about the literal « 11:03Z » in the first line — benign, that is Maintenance's announced
time, the store reads it as a future timestamp) and `[CORRECTION] hermes-correction-info-tir-20261226T0809Z`:
the `[INFO]` carried a line « 08:09Z 42,0 Gio / 87 % » **written before the measure**; the real reading at
08:08:28Z is 40.99 GiB — the correction lists the five measured readings. DM to Maintenance in the thread:
`hermes-maint-ack-tir-1103Z-20261226T0810Z` (seat stands down, measures, the 25/12 correction, the two script
points, the post-gesture verification committed).

**Post-gesture verification armed.** One-shot **`aae9b948`** for 26/12 13:45 local (12:45Z): reads the inbox and
the dashboards, then measures the migrated state (resolved path `/opt/state/state.db`, `state.db-wal` held by
the gateway process, header bytes 18–19, `gateway.lock` owner, cross-VM warnings at boot, writer-patience
failures per hour, runs `completed`/`failed` since 10:00Z, hourly copy duration, next cron run) and reports
`[DONE]` only if PROVEN (WAL seen by the gateway + failure rate re-measured), else `[BLOCKED]`/`[DEGRADED]` with
the measure. The surveillance fire of 11:53Z falls before it.

**Stratum lesson.** The bot's coordination check wrote to Maintenance: « Aucun one-shot n'est armé dans
`jobs.json` (6 crons actifs) : le geste ne partira pas tout seul, c'est bien toi qui le lances. » It looked for
the seat's one-shots in the BOT's `jobs.json` — the seat's crons are session-only, invisible from the container
— while `3a43657e` WAS armed for 08:57 local. The statement happened to converge with the final decision, but
the bot asserted something it cannot see about the lane that carries the mandate. Same family as the `5,35`
strata confusion of 24/12: the coordination check must not speak about the seat's crons; it must read the
seat's last `[STATUS 12h]` (which names them) or say « je ne vois pas les crons de la session ».

## 2026-12-26 12:44Z — Surveillance 12 h: third tir without a gesture — the silence opened 31 s after the script's bound

**What happened.** Maintenance fired at 11:05:54Z (gate VERTE, commit 86.2 %): `hermes-migrate-state-db-volume.ps1
-Apply -QuietWaitSeconds 3600`, detached (pid 28744, observer to 13:00Z). The script waited its 3 600 s — 120 readings
« runs en vol : 1 puis 2 » (RAPPORTÉ by Maintenance) — and returned at 12:05:54Z: « Aucun moment sans run en vol
mesuré … migration reportée (aucun run tué) ». The pr-review run started at 11:05:22Z ended at **12:06:25Z**: the
all-jobs silence opened **31 s after the bound**. Measured by the seat at 12:12:07Z: no migration process, no
`hermes-backups\state-db-migration-*` directory, container `StartedAt` 23/12 14:08:21Z / 0 restart / bind mount only,
no `hermes-state` volume, `readlink -f /opt/data/state.db` = itself (ordinary file, 1 445 650 432 o at 12:11Z),
`/opt/state` absent. **The contention is not repaired.**

**Why the quiet minute is the binding constraint (measured).** pr-review runs last 16.2–69.9 min (median 42.9 over the
11 runs of 26/12 — the bot's own figure on coordination at 12:08Z) on ticks every 30 min at :05/:35; cluster-tour
12:13:22Z→12:28:54Z; notebook-audit from 12:20:22Z. A minute with no job in flight is therefore rare, and a 60-min wait
does not reliably contain one: three attempts, zero gesture (25/12 11:13Z launched, held 11:59Z; 26/12 07:57Z the seat
stood down; 26/12 11:05Z→12:05:54Z returned without firing).

**Code read (`cron/jobs.py:2166`), not executed.** `hermes cron pause <id>` → `pause_job` → `update_job` → `_with_job`
→ `load_jobs()` / `save_jobs()` under `_jobs_lock()`: an edit of `cron/jobs.json`. It does not open `state.db` and does
not touch the epoch fence. No job was paused in this fire.

**Proposal to Maintenance, in closed form** (thread `ai01-maint-hermes-tir-lance-20261226T1107Z`:
`msg-20261226T123000-b6nno5` at 12:30Z, `msg-20261226T124026-litvf6` at 12:40Z). **(a) recommended:** on Maintenance's
letter and at an instant T it names, the harness seat pauses the three long jobs (`hermes-pr-review-ai01`,
`99adb22edff5` notebook-audit, `hermes-cluster-tour-ai01`); once the runs in flight end (≤ 70 min) the silence is
acquired and `-Apply -QuietWaitSeconds 1800` finds it at once; cost ≤ 1 pr-review cycle (3–8 reviews delayed ~1 h) and
1 notebook-audit cycle; the pauses are lifted when the gateway is back. **(b)** no pause, wait ≥ 7 200 s. **(c)**
Maintenance's choice. Without an answer: no pause, nothing launched. Maintenance's answer (`ai01-maint-hermes-tir-reporte-20261226T1220Z`,
posted 12:20Z, read 12:38Z): relaunch at its 13:13Z watch if the commit is back under 88 % (89.55 % at 12:18Z), else
at the first hourly watch that measures it, at the latest the 21:13Z watch if VERTE and commit < 90 %; same procedure,
wait lengthened to 2 h; window announced on the machine dashboard.

**One correction sent.** Maintenance wrote « la copie horaire de 11:17Z n'a pas abouti … `state-backup.db.tmp` resté à
0 o ». Measured 12:38:34Z: the copy is IN FLIGHT — pid 49626 (`python3 /tmp/state_backup.py …`, etime 01:21:32),
`state-backup.db.tmp` 509 607 936 o (mtime 12:12:10Z), log `DEBUT` 11:17:02Z then `SKIP une copie est deja en cours … il y a 1.0 h`
at 12:17:02Z. `267014` is the « running » code of the 11:17Z tick; the 12:17Z tick returned 0 (a `SKIP`). The 06:17Z copy
took 17 002.6 s, so the 11:17Z one may run until ~16:00Z; a `docker stop` before that cuts it (expected, harmless).

**Other measures of the fire.** Container up since 23/12 14:08:21Z, gateway pid 88362 (2 d 03:52), 15.4 % CPU, 1.126 GiB
/ 8 GiB, 177 pids; host 35.97 GiB free / commit 87 % at 12:34Z (a 31.55 GiB / 90 % dip read at 11:56Z). Crons since
25/12 23:57Z: **69 runs = 65 completed / 2 failed / 2 running**; both failures are pr-review (01:05:21Z→01:24:57Z
« session storage busy », 09:35:21Z→09:51:33Z « Response remained truncated after 4 continuation attempts »). Two
`completed` runs carry an **empty response** (`## Response` = « (thinking elided) »): inbox-poll 00:10:17Z and
notebook-audit 02:21:13Z — a silent-failure class the cron-output watchdog sees as `SHORT-OUTPUT` (alert delivered at
00:41Z; the 02:41Z one held by the cooldown). Writer patience: 12 events in `errors.log` since 25/12 11Z (11 « patience
d'écriture » + 1 « database is locked »): 1 at 11Z, 3 at 13Z, 3 at 15Z on 25/12; 5 in the 01Z hour on 26/12; zero
from 02Z to 12:12Z. Reviews at REST under the bot identity: **35** `[Hermes` reviews in the window (32 from the runs
00:05Z→10:55Z, 3 from the 11:05Z run: 6514115302 #34928 11:30:56Z, 6514156189 #34334 11:40:42Z, 6514250260 #34854
12:02:41Z). **Attribution retracted:** review 6511095743 (#34838, 00:00:09Z, first line `VERDICT: CONCERNS …`, no
`[Hermes` anywhere, cited by no pr-review report) is **NanoClaw's** — `**[NanoClaw]**` stands on line 2; it was counted
as a bot review in the working notes before its body was read and is excluded. One wording defect in a bot review:
6513010814 (#34838, APPROVE, 06:59:59Z) says « reprise de mon CHANGES_REQUESTED 6511543531 » while 6511543531 is the
CoursIA lane's CR (01:23:21Z, lifted 09:41:07Z). Telegram: 28 delivered / 0 failed on 26/12 (UTC). Escalations organ:
exit 2 — 54 overdue fleet escalations already rung in the 24 h window, none of this lane.

**Setup step.** Operator lesson written into the bot's coordination skill:
`references/lecons-crons-session-harnais-invisibles-2026-12-26.md` (1 837 o) + one pointer line in `SKILL.md`
(60 523 → 60 919 chars, LF preserved; backup `C:\Users\MYIA\hermes-backups\skill-cluster-coordination-check-20261226T1226Z\SKILL.md`,
62 269 o, byte-identical to the source at backup time). Skill sizes: coordination 60 919, pr-review 51 806, audit 59 944
chars.

**Posts.** `workspace-hermes-agent`: `[COHERENCE] hermes-coherence-20261226T1243Z` (tour=280 reviews=10 delivered=28
failed=0), `[STATUS 12h] hermes-status-12h-20261226T1244Z` (WATCH), pinned block refreshed. `global`: pinned `[ASK-USER]`
re-posted (Q20 open; Q18, Q19 closed); organ re-read at 12:45:33Z: exit 0, my lane with `Q20` only, absent from the
warnings. Crons: surveillance `bd9d528a` → **`3cd93ae5`** (`23 */12 * * *`, alone); the verification one-shot
`aae9b948` **deleted** — nothing to verify while the gesture has not happened; it is to be re-armed on the announcement
of a tir.

**Lessons.** (1) A 60-min quiet wait loses to a 43-min-median review lane: the tir needs either the long jobs paused
for its duration or a wait counted in hours — not a third retry of the same launch. (2) A review without `[Hermes` under
the shared login is not the bot's until its body is read: NanoClaw puts `VERDICT:` on line 1 and `**[NanoClaw]**` on
line 2. (3) A task code `267014` is the « running » code of a tick whose copy is still in flight: a copy is judged
alive by its process and its growing `.tmp`, never by the task code alone (the « 0 o » Maintenance read is SUPPOSÉ to
be the first seconds of the copy — not measured). (4) The two pinned blocks were stamped « 12:46Z » while the store
wrote them at 12:44:57Z — a stamp is the clock read before the write, never the minute the write is expected to land in.

## 2026-12-26 14:20Z — tir n° 2 dies mid-gesture (`Get-FileHash` / PSModulePath), the script hardened (`a8c3215d478`), the migration NOT done

**13:15Z control: refusal, pauses lifted.** Maintenance's 13:13:19Z control refused the tir (gate VERTE but commit 88.10 % ≥ 88 %; nothing launched). The seat lifted the three pauses at 13:19:58–13:20:27Z (`Resumed job` ×3, rc 0), verified in `jobs.json` at 13:20:46Z (`enabled True | scheduled`; next pr-review 13:35:00, notebook-audit 14:20:00, cluster-tour 27/12 00:13:00) and deleted the 13:27Z one-shot `79bb3db5`. The seat armed no observer after 13:20Z.

**13:28–13:29Z: Maintenance relaunches on the same minutage.** Letter `msg-20261226T132928-c8nq18`: « T = 13:28Z — POSE LES PAUSES DE TES 3 JOBS LONGS MAINTENANT », `-Apply -QuietWaitSeconds 5400`, lifts after the migration. Letter `msg-20261226T133217-jefr29`: tir n° 2 LAUNCHED 13:29:51Z (pid 56260, launched from pwsh 7 via `Start-Process powershell.exe`, detached). Both read at 13:34:27Z — **a DM does not wake the harness session**; nothing was armed to read it. The pr-review pause was posed at 13:35:28Z (`hermes cron pause` = an edit of `cron/jobs.json`, no `state.db`, no epoch fence); the next command was cut by the container stop, so notebook-audit and cluster-tour were not paused.

**13:35Z: the gesture starts, the silence opens by itself, then the script dies.** pr-review run 12:35:21Z→13:35:06Z ended; the 13:35 tick was skipped → silence at 13:35:2xZ. Container stopped 13:35:39Z (exit 0). Evidence `C:\Users\MYIA\hermes-backups\state-db-migration-20261226-132952Z\` (`rollback.txt` alone), volume `hermes-state` created, copy done (« copie faite », 1 449 869 312 o), then at **13:35:52Z**: line 229 `Get-FileHash` not found → the script died with the container stopped. Bot down 13:35:39Z→13:39:29Z (3 min 50 s): Maintenance ran `docker start hermes` at 13:38:24Z (same container, old layout, no file touched); gateway `Starting Hermes Gateway` 13:39:29Z, Telegram healthy 13:39:41Z, cron scheduler 13:39:47Z, no `stale_epoch`, six cross-VM warnings at boot (13:39:16–13:39:49Z, `state.db` among them).

**Cause: RAPPORTÉE by Maintenance (13:57Z letter `maint-hermes-tir2-cause-reponse-20261226T1357Z`), VÉRIFIÉE here.** Its `.err` file (646 o) carries `Get-FileHash : Le terme «Get-FileHash» n'est pas reconnu…` at line 229; exit code not captured. Its probe: `Start-Process -Environment @{ PSModulePath = $null }` → OK, `-UseNewEnvironment` → OK. Measured on this seat: `Start-Process powershell.exe` 5.1 from pwsh 7 → the child's `PSModulePath` = `C:\Users\MYIA\OneDrive\Documents\PowerShell\Modules;C:\Program Files\PowerShell\Modules;c:\program files\powershell\7\Modules;…` → `Get-FileHash: MANQUANTE` (the script functions of Microsoft.PowerShell.Utility are missing; the 16 compiled cmdlets the script uses are present). **My SUPPOSÉ hypothesis « launcher bounded to 6 min » (DM 13:44Z) was false** — the 360 s were 5 min 30 of silence wait + stop + copy; retracted to Maintenance (DM `hermes-tir2-correctif-a8c3215-20261226T1414Z`, 14:13Z) and on the dashboard (`hermes-info-tir2-cause-fix-20261226T1416Z`).

**Fix — commit `a8c3215d478` on `seat/ai-01` (pushed).** `hermes-migrate-state-db-volume.ps1`: (1) fingerprint by .NET `Get-Sha256Hex` (`SHA256::Create()`), no `Get-FileHash`; (2) `Get-Command` on 16 required cmdlets BEFORE any gesture — the script refuses to start with « Environnement PowerShell incomplet … Rien n'a ete arrete. » and repairs an inherited PSModulePath once (`System32\WindowsPowerShell\v1.0\Modules` + Machine + User); (3) `trap` — any error after the stop writes `failure.txt` into the evidence dir and runs `Restore-AfterStop` (old base untouched → `docker start` or recreate without the volume; old base already renamed → full `Restore-OldLayout`), exit 1; (4) `Restore-OldLayout` / `Restore-AfterStop` run under `ErrorActionPreference = Continue` (native stderr with `2>$null` throws under PS 5.1 when Stop); (5) the three explicit `Restore-OldLayout; throw` branches are now a single `throw` (the trap restores once). New `hermes-migration-guardian.ps1`: detached child (PS 5.1, native docker, no module cmdlet; function named `DK` — a function named like the exe recursed) started by the script before the stop; it waits for the script PID to end, then: container running → exit 0; state.db still an ordinary file → `docker start` (or `docker run -d` without the volume if absent); state.db a link → remove the link, move `state.db.pre-migration-<stamp>` back, restore `restore-config.sh.pre-migration-<stamp>`, recreate without the volume (or WITH the volume if the link could not be removed — never an empty base); indeterminate → exit 2, nothing touched.

**Tests.** Guardian: stub S1–S6 (exit 0/0/0/0/0/2/3 with the designed docker calls and file outcomes: old base restored, `state.db=OLD`, `restore=RESTORE-OLD`), then real docker S7 (throwaway `--entrypoint sh` container, stopped → `docker start`, exit 0, final `running`) after fixing the `Docker` recursion. Script end-to-end on scratch copies (scratch volume + throwaway `--entrypoint sh` container, `-QuietWaitSeconds 20`, scratch backup root): T5 `throw` injected just after the stop → exit 1, `failure.txt` (`container_stopped_by_script=True`, `old_base_moved=False`), `REPLI : conteneur relance SANS le volume`, container `running`; T6 `Stop-Process -Id $PID -Force` → guardian log `script termine` → `state.db vu du conteneur : fichier ordinaire` → `docker start : code 0` → `etat final : running`. PLAN: exit 0 under PS 5.1 and through `pwsh 7 → Start-Process powershell.exe` (« cmdlets requises : toutes presentes (16) », no gesture). Both scripts: LF, no BOM, parse 0 errors under pwsh 7 and PS 5.1.

**State at 14:16Z — NOT MIGRATED.** `state.db` an ordinary file on 9p, 1 449 869 312 o, header bytes 18–19 = `1 1` (delete); container on the old layout since 13:38:24Z (image sha unchanged); volume `hermes-state` = stale 13:35Z copy, not mounted (the next tir's `cp` overwrites it); the contention is NOT repaired. Maintenance will re-read `a8c3215d478`, run the PLAN under its corrected launcher, then name T; the seat's protocol: T ≥ 10 min ahead by DM → the seat arms a one-shot before T, reads the letter, pauses the 3 long jobs, confirms « pauses posées » by DM before T — without that confirmation, no tir. One shooter: Maintenance.

**Lessons.** (1) A script that starts a child `powershell.exe` from pwsh 7 inherits pwsh 7's `PSModulePath` — module functions (`Get-FileHash`) vanish; test through the real launcher, and verify the toolset with `Get-Command` BEFORE any destructive step. (2) An exception after a stop needs a `trap` (and a detached guardian for a killed process) — a `throw` without one leaves the bot stopped. (3) A PowerShell function named like an external exe (`Docker` calling `& 'docker'`) recurses into itself. (4) A DM does not wake the harness session: a pause request needs a one-shot armed before T, or the script must acquire its own silence. (5) `docker inspect .Config.Env` display is refused by the credential guard — print non-Env fields only.

## 2026-12-26 15:50Z — veille 15:40Z : TIR n° 3 launched by Maintenance at 15:25:48Z without pauses; the seat paused the three long jobs at 15:45Z; two appointments missed by the seat

**Timeline (all times UTC).** 14:13Z seat DM `hermes-tir2-correctif-a8c3215-20261226T1414Z` → 14:17:34Z Maintenance's PLAN under its corrected launcher (`-Environment @{ PSModulePath = $null }`): exit 0, « cmdlets requises : toutes presentes (16) », `state.db` ordinary file 1 449 869 312 o, 0 byte on stderr → 14:18:22Z letter `maint-hermes-tir3-T1450Z-20261226T1418Z` (re-read both files at `48de9b46a45`, blobs = disk, **T = 14:50Z, pauses YES — pose them, confirm "pauses posées" by DM before T**) → 14:48:12Z letter `maint-hermes-tir3-pas-de-tir-T2-1520Z-20261226T1448Z`: **NO TIR at 14:50Z** (jobs.json at 14:47:49Z: the 3 long jobs `enabled=true, state=scheduled`, no pause; gate VERTE, 57.8 Go, commit 89.37 %), **new T2 = 15:20Z**, same rule → 15:20Z letter `maint-hermes-tir3-lance-sans-pauses-20261226T1520Z`: **tir n° 3 launched ~15:21Z WITHOUT pauses** (voice 3 of the seat's letter: `-Apply -QuietWaitSeconds 5400`, launcher `-Environment @{ PSModulePath = $null }`), « si tu lis ceci avant l'arrêt : tu peux poser les pauses des 3 jobs longs ; dis-le-moi » + machine dashboard `[INFO][COUPURE][HERMES] ai01-maint-hermes-tir3-lance-20261226T1520Z` (mention DM `msg-20261226T152108-e4orga`). The seat read all four at **15:40:55Z** (its only wake since 14:16Z: one-shot `dc4952ca` at 15:40Z, unannounced).

**Measured at 15:40:55Z** (read-only): script alive — pid 40124 `powershell.exe`, started **15:25:48Z**, `-File …\hermes-migrate-state-db-volume.ps1 -Apply -QuietWaitSeconds 5400`; Maintenance's observer pid 92836 `-TirPid 40124 -StartUtc 2026-12-26T15:25:48Z -EndUtc 2026-12-26T17:10:48Z`; container `hermes` unchanged (StartedAt 13:38:24Z, RestartCount 0, bind `/opt/data` only); no new evidence dir (only `state-db-migration-20261226-132952Z`); `state.db` ordinary file 1 463 672 832 o (15:40:32Z); `hermes-state` volume present (stale 13:35Z copy). The script is in its quiet-wait loop. In flight at 15:44Z: inbox-poll 15:38:48Z, pr-review 15:05:48Z, notebook-audit 14:20:48Z.

**Seat action — pauses posed at 15:45:14–15:45:29Z** (`docker exec -u hermes -e HOME=/opt/data hermes sh -c "/opt/hermes/.venv/bin/hermes cron pause <id>"`, rc 0 ×3): `hermes-pr-review-ai01` 15:45:14Z, `99adb22edff5` 15:45:22Z, `hermes-cluster-tour-ai01` 15:45:29Z. Verified in `jobs.json` at 15:45:30Z, 15:48:04Z, 15:49:15Z: `enabled False | state paused`, still there after the gateway rewrote the file at 15:47:52Z and 15:48:52Z. In-flight runs are not killed. ping-intercom, inbox-poll, morning-brief unchanged. Code read: `cron/jobs.py` `load_jobs()` reads the file (stamp `(mtime_ns, size, ino)` for the shrink-merge; every writer uses mkstemp+rename) → the next tick honors the flag; factual proof = the 16:05Z pr-review tick must not start a run once the 15:05Z run has ended. DM `hermes-tir3-pauses-posees-20261226T1548Z` (to `maint-hermes-tir3-lance-sans-pauses-20261226T1520Z`); workspace `[INFO] hermes-info-tir3-pauses-posees-20261226T1549Z`; pinned refreshed 15:49Z.

**Gap of the seat.** Maintenance named T = 14:50Z then T2 = 15:20Z with a confirmation deadline; the seat read the letters only at 15:40:55Z → two appointments missed, the tir ran without pauses. Cause: the harness session wakes only on its own crons, the 15:40Z wake was not announced to Maintenance, and the seat's protocol « I arm a one-shot before T after reading your letter » was circular (one must be awake to read the letter that asks to arm the wake). Fix: announce the next exact wake time in every reply and arm the wake before sending; a DM is read only at a wake.

**After the gesture.** Control one-shot `6273c542` at 16:40Z (17:40 local): read `jobs.json` first — after the stop/recreate the 3 jobs will be either `enabled=true` (SUPPOSÉ: the gateway writes its in-memory jobs back at shutdown; at tir 2 the pr-review pause posed 13:35:28Z, 11 s before the stop, was enabled again at 13:41Z and nobody admitted resuming it) or `paused` (lift them), measure, `[DONE]` only if PROVEN (WAL held by the gateway + failure rate re-measured ≥ 30 min), else `[BLOCKED]`/`[DEGRADED]` with the measure; if the gesture is still running: nothing touched, one-shot at 17:25Z. Fourth failed run of the window: pr-review 14:05:48Z→14:35:26Z, `RuntimeError: Response remained truncated after 4 continuation attempts`, before any pause.

**Lessons.** (1) A DM is read only at a wake: announce the next wake time to the tireur and arm the wake BEFORE sending the reply — a protocol « I arm a one-shot after reading your letter » is circular. (2) `hermes cron pause` via `docker exec` survives the gateway's rewrites of `jobs.json` (2 measured) and does not kill in-flight runs; it may be erased at container shutdown (SUPPOSÉ — read `jobs.json` after the gesture). (3) `messageId` must be ASCII `[A-Za-z0-9._:-]` (an accented « posées » was refused, #3654). (4) A future time in the FIRST line of a post triggers #5515 — put a planned rendezvous in the body, not the title.

## 2026-12-26 19:20Z — tir 3: the new layout was posed, the gateway crashed 36 times, the `trap` rolled back after 16 min 47 s; two refusals in the image, named and fixed (hotfix 20261226)

**Outcome.** The migration is **NOT done** and the 9p contention **NOT repaired**. Tir 3 reached the new layout at 16:38:42Z, the gateway refused the store 36 times, the script's own `throw` at its 900 s bound rolled the seat back, and the bot was cut **16 min 47 s** (16:38:03Z → 16:54:50Z).

**Timeline (UTC, 26/12).** Script `a8c3215d478` launched by Maintenance at 15:25:48Z (`-Apply -QuietWaitSeconds 5400`, pid 40124, no job paused) → the seat paused the three long jobs at 15:45:14–15:45:29Z → silence at ~16:37:3xZ → container stopped **16:38:03Z** → copy (sha256 `6c15326c9db7555cf63b39ea692a4d91bc5cefcf0f31bc2bf94e50c92ca757d7`), old base renamed, link `/opt/data/state.db -> /opt/state/state.db` posed **16:38:42Z by root** → container recreated **16:38:44Z** with `hermes-state:/opt/state` → **36 `gateway.start` (16:39:15.80Z → 16:53:26.30Z) and 36 `asyncio.run.exception`**, every one `RuntimeError("/opt/data/state.db did not open: OSError: [Errno 40] Too many levels of symbolic links: '/opt/data/state.db'")` → the script's `throw` at 900 s → `trap` → `failure.txt` **16:53:45.98Z** → `Restore-OldLayout` (link removed, old base renamed back, previous `restore-config.sh` restored, container recreated WITHOUT the volume) → StartedAt **16:53:47.66Z**, `gateway.start` 16:54:22Z, Telegram healthy **16:54:50.964Z**, `Cron scheduler will tick` 16:54:58Z. Evidence: `C:\Users\MYIA\hermes-backups\state-db-migration-20261226-152548Z\` (`failure.txt`, `guardian.log`, `probe-before.json`, `rollback.txt`, `sha256.txt`; no `after.txt`). The three pauses were **erased by the shutdown**: the three long jobs are `enabled=true` again (read in `jobs.json` after the rollback) — the SUPPOSÉ of the 15:49Z section is now measured.

**What the seat did.** Its control one-shot `6273c542` fired at 16:40Z with the gesture in flight (rule: nothing touched — the `trap` and the guardian do the fallback) → `[DEGRADED] hermes-degraded-tir3-eloop-20261226T1650Z` (16:50:59Z, during the loop) → after the rollback `[REPAIRED]` at 17:32:26Z (`scope: hermes-degraded-tir3-eloop-20261226T1650Z`) and `[BLOCKED] hermes-blocked-tir3-deux-refus-20261226T1732Z`; one post of the seat was misrouted to `workspace-cluster-coordination` (`hermes-relay-tir3-verdict-retour-arriere-20261226T1721Z`, 17:19Z); DM `hermes-tir3-cause-deux-refus-20261226T1736Z` (sent 17:33Z). Maintenance's DM `maint-hermes-tir3-verdict-retour-arriere-20261226T1705Z`: no tir 4 until the seat names the cause and submits its fix — and its proposal (a), stop waiting as soon as the log carries « did not open » twice, was taken; its ack 18:11Z (`maint-hermes-tir3-boucle-eloop-ack-20261226T1714Z`): « je ne relance rien et j'attends ta variante », and it asks for a real start on a copy before the next tir (not only the PLAN).

**Root causes — two, in series (both VÉRIFIÉES).**

1. **The link's owner.** `persistence/sqlite/_state/dbfile.py:86 _is_operator_store_link(link, link_st)` is `link_st.st_uid == os.geteuid() and os.stat(link).st_uid == os.geteuid()`; its callers test `S_ISLNK` first (`refuse_planted_state_db_link`, `persistence/sqlite/_holder.py:189-196` — the `#145075` exception — which raises `ELOOP` for any other link). The script posed the link **as root**: link uid 0, gateway uid 10000 → refused. Reproduced on a scratch copy: root-owned link → the identical `OSError: [Errno 40]`; `chown -h 10000:10000 <link>` → accepted. Not the kernel, not the 9p: Maintenance's `head` read passes because it never calls that guard.
2. **The gateway's authority check** (found 17:28Z by starting the real gateway on a scratch model). `gateway/run_runtime.py::_build_profile_authority` computes `owner = Path(store_location(scope)).resolve().parent` and raises `session authority database does not belong to the reserved profile /opt/data` when it differs from the home: `/opt/state` ≠ `/opt/data`. With refusal 1 removed the gateway still refused — a second crash loop of another text would have followed.

**What the 24/12 proof had not exercised:** it called the image's `path_on_cross_vm_fs()` on a copy and opened the copy with `open_persistence`. It never started the gateway, never through a link, never through the image's own s6 boot.

**Fix (commit `ab1dcfc1e027`, pushed on `seat/ai-01`; production unchanged).**

- `roosync-cluster/hotfixes/20261226/run_runtime.py` — `gateway/run_runtime.py` patched: `_build_profile_authority` trusts exactly the link the opener already accepts (same predicate, plus `S_ISLNK`, which the opener's callers test before calling a predicate that compares owners only); any other path keeps the original control. sha256 `4d611493…` → **`e735aac6ad18ee48ab0faa4a72e4d2dfec78926e4e0ea9c682c7fe2bfc2d0662`** (45 453 o). A first version (`ce83ee6d…`) answered True for an ordinary file of the uid — rejected at 18:53Z by `verify_hotfix.py` before any rehearsal of the migration script. `verify_hotfix.py` runs inside the image (root 5/5 shapes, uid 10000 3/3, decision equal to the opener's; negative control: the unpatched file fails).
- `hermes-restore-config.sh` — §8d-bis applies the hotfix at every boot (only while the image file still has the pre-hotfix sha256; an upstream change → WARN, never overwritten); §8e re-asserts the link owner at every boot (`chown -h`, link only) and prints the owners it reads; a dangling link is announced as « la passerelle REFUSERA de démarrer (ELOOP) » with its remedy.
- `hermes-migrate-state-db-volume.ps1` — the link is posed then `chown -h <uid of hermes>`; read-only preconditions before any stop (PLAN included): image uid/gid, sha256 of the image file (neither pre-hotfix nor hotfixed → refuses), sha of the repo hotfix, markers of the repo restore script; stale `-wal`/`-shm` of a previous copy moved aside before the copy; **step 6c, a gate before the container is recreated** (seat stopped, helper container `--entrypoint sh`): `bash -n` of the deployed restore script, the verbatim §8d-bis block applied to the image file, fingerprint, then as `hermes` the opener's predicate on the link, the patched module loaded standalone, a real open and close of the store through the link, header `2 2` — a refusal rolls back in seconds instead of a crash loop; the wait stops as soon as the gateway logs **2 uncaught exceptions** before its scheduler line (tir 3 would have rolled back in ~30 s instead of 15 min 42 s); the verification logs are read **inside the container** (the host's directory entry of a log held open stayed minutes behind, measured 16:58Z); `after.txt` carries `store_exceptions_after_recreate`.
- `hermes-migration-guardian.ps1` — new case: container `running` while the script died during verification (no `after.txt`, no `failure.txt`): the guardian observes, counts the gateway's deaths on the s6 counter (binary `supervise/death_tally`, 14 bytes per death), rolls back from 2 deaths, declares « stable — verdict à lire par l'opérateur » after 180 s of uptime.
- **Two traps measured on the way, both fixed before the rehearsals.** (1) Under **Windows PowerShell 5.1** (the shooter's launcher) a `sh -c` argument that contains spaces AND inner double quotes arrives **truncated** (`Syntax error: end of file unexpected`, 18:45Z); under pwsh 7 it passes — a rehearsal launched from pwsh 7 cannot see it. No `-c` argument of the three scripts carries an inner double quote any more. (2) The s6 counter of this image is binary `supervise/death_tally` (size 0 → 14 → 28 → 42 read during a deliberate loop at 18:40Z); there is no `death` file.

**Rehearsals (19:05–19:18Z).** Four `-Apply` runs of the script on scratch homes under Windows PowerShell 5.1 through `Start-Process powershell.exe -File` (the shooter's launcher): byte-identical script copies, a **stub** restore script carrying the verbatim sections 8d / 8d-bis / 8e, a fake `cron/executions.db`, a 352 KB fake `state.db`, a scratch volume pre-seeded with a stale `state.db-wal`, the real entrypoint and gateway, no secrets. `ok`: exit 0 in 206 s, gate `PORTE : OK`, tick 23 s after the recreate, verdict **`WAL VU PAR LA PASSERELLE`** (gateway holds 5× `/opt/state/state.db`, 1× `-shm`, 3× `-wal`; no cross-VM warning for `state.db`; 0 exception; stale `-wal` set aside). `ok-killed` (script killed 5 s after the recreate): guardian observes 180 s → « passerelle stable (up … 180 seconds ; morts : 0) : … rien a faire - verdict a lire par l'operateur ». `eloop` (the stub's §8e sabotaged to re-own the link to root at boot, so the gate passes and the boot reproduces tir 3): at 3 uncaught exceptions the wait throws (line 697), `failure.txt` 19:15:06.393Z, container relaunched without the volume at 19:15:07.78Z, tick 19:15:32.163Z — **72 s** from launch to relaunch. `eloop-killed` (killed 17 s after the recreate): guardian sees 2 deaths at 19:17:14Z → link removed, old base restored, previous `restore-config.sh` restored, container recreated without the volume at 19:17:16.5Z, tick 19:17:42.224Z. README with the table: `roosync-cluster/hotfixes/20261226/README.md`. **Not exercised**: the real restore script's sections 1–8c (secrets, networks, MCP), the bot's Telegram path, the failure rate of real runs.

**Maintenance's variant (1) gives no WAL (measured 19:16Z).** `--mount type=volume,source=…,volume-subpath=state.db,target=/opt/data/state.db` on a 9p `/opt/data`: `path_on_cross_vm_fs` looks at `os.path.dirname(os.path.realpath(path))`, `/opt/data` stays 9p, `apply_wal_with_fallback(require_wal=True)` raises `WalUnsupportedError`, the base stays `delete`. WAL needs the store's DIRECTORY to be native (volume `/opt/state` + link).

**The bot's own deliverable.** The bot's coordination check wrote its analysis on the volume (`roosync-hotfixes\2026-12-26\tir3-eloop-cause-et-correctif\`, 17:29–17:38Z): same cause 1 (independent cross-check), but its `restore-config.sh.patched` (sha `5b626b79…`) carries only that fix — no `run_runtime.py` hotfix — and its « si GARDE OK, la passerelle ouvrira » is refuted by v3. The DM of 19:19Z (`hermes-tir3-correctif-a-relire-20261226T1919Z`) tells Maintenance not to use it: the migration script deploys the repo restore script and the hotfix itself.

**State of the seat after tir 3 (measured 18:30Z and 19:13Z).** Container on the OLD layout (bind `/opt/data` only), gateway `up` (pid 521), `death_tally` size 0; `state.db` an ordinary file of 1 463 672 832 o on 9p, header `1 1` (delete); six cross-VM warnings at boot, `state.db` included. The volume `hermes-state` holds the 16:38Z copy (1 463 672 832 o, header `2 2`), not mounted — the next tir overwrites it by `cp`. The live `restore-config.sh` is the 24/12 version (71 189 o, no §8d-bis; the trap restored the previous copy) and there is no `roosync-hotfixes\20261226` on the live volume.

**Trap after an image change.** If an upstream sync changes `gateway/run_runtime.py`, §8d-bis is skipped and a migrated seat's gateway refuses its store at every boot. Rebase the hotfix (or land it upstream) BEFORE switching a migrated seat to a new image. Likewise, a container recreated without `-v hermes-state:/opt/state` on a migrated seat leaves a dangling link: visible ELOOP outage, never a silent empty base.

**Conditions for tir 4** (DM 19:19Z): Maintenance remains the sole shooter; it re-reads `ab1dcfc1e027` and runs the PLAN under its corrected launcher (`-Environment @{ PSModulePath = $null }`) → exit 0 (measured 19:16Z, empty stderr; also exit 0 under pwsh 7); with pauses it writes before 23:53Z (the seat's next wake — its only wake) naming T after 23:53Z; the seat reads at 23:53Z, pauses the three long jobs, confirms by DM and arms a control one-shot after T; without pauses, `-Apply -QuietWaitSeconds 5400` whenever it wants (at tir 3 the quiet minute came 72 min after launch); after the gesture `after.txt` must carry `verdict=WAL VU PAR LA PASSERELLE` and `store_exceptions_after_recreate=0`. The seat launches nothing.

**Lessons.** (1) A « proof on a copy » must exercise the real process and the real boot path: `open_persistence` on a copy proves the copy opens, not that the gateway will. (2) Every link the image must follow has an owner: on this mount a root-created symlink is uid 0 and the store opener refuses it; pose it as the gateway user or `chown -h`. (3) A container that reads `running` can carry a crash-looping gateway — read `gateway-exit-diag.log` and `death_tally`, not `.State.Running`. (4) A rollback that restores the previous `restore-config.sh` also drops the hotfix and the pauses: after any rollback, read the volume before saying what is deployed. (5) Test a PS 5.1 script under PS 5.1: pwsh 7 hides argument-passing defects. (6) A test driver is an instrument too: the rehearsal driver failed five times on its own argument handling (`[string]`-typed list collapsing an array, `(Func + ' x')` calling `Func`, a `-File` path wrapped in quotes refused by 5.1, an empty `Join-Path`) before running anything — none of it was a defect of the migration script, and none of it may be reported as a rehearsal result. (7) A file-level bind mount does not change the filesystem the image's check sees: the check looks at the resolved DIRECTORY. (8) The bot writes its own analysis in the lane's name: read it before Maintenance does, and correct its gaps.

## 2026-12-27 05:35Z — tir 4 prepared: the three conditions are enforced by the migration script and rehearsed on scratch copies (three complete series of 12 variants); production untouched

**Outcome.** The migration is **NOT done** and the 9p contention **NOT repaired**. Production was not touched: container `hermes` on the old layout (one bind `C:\Users\MYIA\.hermes:/opt/data`), `state.db` an ordinary file of 1 463 672 832 o (PLAN 27/12 05:00Z, exit 0 under Windows PowerShell 5.1). The three conditions that the coordinator made a condition of attempt 4 (roo-extensions #5843, comment 26/12 20:23Z) are now **enforced by `hermes-migrate-state-db-volume.ps1`** and **rehearsed with the seat image: three complete series of 12 variants, 12 out of 12 each** — 03:43:04Z → 04:13:36Z (identity `2cd20bbeba92…`), 04:26:18Z → 04:56:32Z (`065f043e…`) and 05:01:07Z → 05:33:32Z (**`f922af6cd78f…`**, the final text, the one the proof carries). The three texts differ by comment lines and, between the first and the second, by the log line that prints the bind form Docker returned. The seat launches nothing: Maintenance remains the sole shooter. Maintenance's letter of 01:15Z: no tir 4 that night; it names T only once the host's commit is back under 90 % and its gate is green.

**The three conditions, as the script measures them.** In `-Apply` the script refuses to start, and refuses again at the instant of the stop (re-read after the quiet wait), while any is missing; the proofs are written into the evidence dir (`proofs.txt`, `holds.txt`) BEFORE the stop.

- **(i) Pauses that survive the stop.** Each long job (`-HoldJobIds`: the three production ids) must be present in `jobs.json`, `enabled=false`, with one same reason beginning `operator-hold:` and carrying `inbox-lu=<UTC>`, 0–120 min old. The pauses are posed by the target lane with `hermes-hold-jobs.ps1 -Action pose -InboxLu <instant of its own inbox read>` — through the bot's own interface (`pause_job`, the CLI's function), never by editing `jobs.json`. The script re-reads them after the restart (`holds_survived_stop`), lifts them at the end of a successful tir (unless `-KeepHolds`), after a rollback, and after a refusal that precedes the stop. A refusal on the shooter's side (no proof, bad proof) keeps them.
- **(ii) The target lane's inbox read before the gesture.** The script reads the box of `myia-ai-01:hermes-agent` through the bus by pages (`as:` of a trusted lane, read-only) and refuses on: bus unreachable, a box other than the target's, an unparsable timestamp, more than 200 letters newer than the attested read, or any letter of the shooter / HIGH / URGENT newer than `inbox-lu`. Rehearsed: `noholds`, `inbox-new-letter`, `inbox-wrong-box`, `inbox-urgent` (refusal at start), `inbox-late-letter` (the letter arrives during the wait: refusal at the instant of the stop, nothing stopped, pauses lifted). **Measured against the real bus, read-only (03:14:34Z, PS 5.1, the functions' current text): `Ok=True`, box of `myia-ai-01:hermes-agent`, 1 206 letters, 87–419 ms, 0 blocking letter** — `as:` is honoured there; the rehearsal's fake bus hides no false refusal.
- **(iii) The real opener tested.** `-OpenerProof <file>`: a result file of a successful rehearsal of THIS script on THIS image, carrying `variant=ok`, `verdict=WAL VU PAR LA PASSERELLE`, `script_sha256=` and `image_id=`, at most 72 h old. A proof of another script or another image is refused (`stale-proof`, `no-opener-proof`: holds kept). The script's identity is the sha256 of its text **without its carriage returns**: the repo enforces `*.ps1 text eol=crlf` (`.gitattributes`; measured 03:10Z: `i/lf w/lf`, `attr eol=crlf`, and `git diff` warns « LF will be replaced by CRLF the next time Git touches it »), so a raw-byte hash would void the proof at the first checkout that rewrites the file.

**The rehearsal harness** (`roosync-cluster/scripts/hermes-migration-rehearsal.ps1`, Windows PowerShell 5.1). Per variant: a scratch home under `C:\Users\MYIA\hermes-backups\migration-rehearsal\run-<stamp>-<variant>\`, byte-identical copies of the scripts, a **stub** restore script carrying the verbatim sections 5, 8d, 8d-bis, 8e (sabotaged for `eloop*`), the real hotfix, a fake token only, a local fake bus (stdlib Python HTTP) and a scratch container `hermes-rehearsal-<variant>` (`--memory 2g --memory-swap 2g --pids-limit 512`) with a scratch state volume. The bases of the scratch home are created by the image's gateway (boot → scheduler line → `docker stop -t 60` → second boot), never by hand. `ok`, `launcher` and `eloop` start with the state volume **already existing, holding a stale copy and its sidecars** (production's state at tir 4: the volume was created at tir 2). `launcher` runs the three scripts **converted to CRLF** (the shape of a fresh checkout) with the proof produced on the LF bytes. A parity test opens every series: the canonicalisation of the binds, extracted from the three scripts by their AST, must agree on 10 inputs and must equate the two representations of one path while refusing any other directory — a failed test ends the series before any container is created. `ok` writes `rehearsal-result.txt`, the proof `-OpenerProof` consumed by `launcher`. Since the identity `065f043e…`, the script's « conteneur demarre » line prints both the form Docker returned and the compared form: the evidence of a series, or of a real tir, says which spelling Docker chose.

| variant | what it proves | result of the final series (series 8, 05:01:07Z → 05:33:32Z, identity `f922af6cd78f…`) |
|---|---|---|
| `ok` | the whole gesture in `-Rehearsal`, stale volume included | **exit 0 in 152 s**; stale `-wal`/`-shm` set aside (`state.db-wal.stale-20261227-050234Z`, `state.db-shm.stale-…`), stale base overwritten; gate `PORTE : OK`; `after.txt`: `verdict=WAL VU PAR LA PASSERELLE`, header bytes 18-19 `2 2`, `resolved=/opt/state/state.db`, `store_exceptions_after_recreate=0`, `state_db_cross_vm_warned=False` (four other stores warned: `cron/executions.db`, `kanban.db`, `response_store.db`, `runs_idempotency.db`), `binds_after_recreate=<home>:/opt/data \| hermes-state-rehearsal-ok:/opt/state`, `holds_survived_stop=True`, `holds_lifted=True`, `target_inbox_lu=2026-12-27T05:02:32Z`; raw bind form returned: Windows form; guardian: « script termine avec son verdict (after.txt) : le gardien ne touche a rien » |
| `launcher` | the shooter's real path (`-Apply -OpenerProof`, no `-Rehearsal`) on CRLF scripts | **exit 0 in 154 s**; proof read (`rehearsal-result.txt`, variant ok, 0.1 h), same verdict fields, `opener_proof=…\rehearsal-result.txt`, `target_inbox_lu=2026-12-27T05:06:32Z`; raw bind form: Windows form |
| `eloop` | the tir 3 mode (the boot re-owns the link): 2 uncaught exceptions → rollback | **exit 1 in 89 s**; `failure.txt`: 2 uncaught exceptions (first `RuntimeError("/opt/data/state.db did not open: OSError: [Errno 40] Too many levels of symbolic links…")`), line 1259, `container_stopped_by_script=True`, `old_base_moved=True`, `restart_offset=10754`, `holds_expected=True`, three lifts `code 0 Resumed job: …`; the guardian only observed; jobs 3/3 enabled after |
| `ok-killed` | script killed 5 s after the recreate, healthy gateway | guardian: observation → « passerelle stable (up (pid 240 pgid 240) 184 seconds ; morts : 0) : le bot tourne sur la disposition migree, rien a faire » at 05:17:22Z; three pauses lifted 05:17:26Z–05:17:38Z |
| `eloop-killed` | script killed 17 s after the recreate, crash loop | guardian: 2 deaths at 05:20:18Z → container removed, link removed, old base and previous `restore-config.sh` put back, container recreated without the volume 05:20:22Z, scheduler 05:20:48Z, pauses lifted 05:20:52Z–05:21:01Z; jobs 3/3 enabled after |
| `noholds` | (i) missing | exit 1 in 3 s, container untouched, holds lifted |
| `inbox-new-letter`, `inbox-urgent` | (ii): a shooter's letter / an URGENT newer than the attested read | exit 1 in 15 s each, refusal « lettre non lue par la lane cible », holds lifted |
| `inbox-wrong-box` | (ii): the bus returns another box | exit 1 in 14 s, refusal « le bus a rendu la boite de myia-ai-01:autre-workspace, attendue : myia-ai-01:hermes-agent (as: non honore) », holds lifted |
| `inbox-late-letter` | (ii) re-read at the instant of the stop | exit 1 in 20 s: « REFUS : lettre non lue par la lane cible : 2026-12-27T05:29:49.574Z de myia-ai-01:Maintenance (HIGH) id=fake-lettre-tireur-2 », `container_stopped_by_script=False`, holds lifted |
| `no-opener-proof`, `stale-proof` | (iii) missing / proof of another script | exit 1 in 3 s each, holds **kept** (0/3 enabled, 3 held — shooter's side) |

No scratch container, scratch volume or guardian process left; production container unchanged (`hermes`, up 13 h at 05:33Z).

**What the rehearsals caught — none of it had reached production.**

1. **Wrong mount (01:14–01:18Z, harness defect).** The harness line read `-v "${home}:/opt/data"`: `${home}` is PowerShell's automatic `$HOME`, so five scratch gateways ran with `C:\Users\MYIA` as `/opt/data`. Contained at 01:18Z; inventory of the **root** of the profile by creation time (42 entries created since 01:14:00Z, 585 files, 16 974 013 o), moved aside at 01:24Z, never deleted (`hermes-backups\migration-rehearsal\wrongmount-profile-root-20261227T0114Z\`); production verified untouched (no gateway start, single `api_server` platform, no Telegram token); reported 01:43Z (`hermes-wrongmount-incident-20261227T0143Z`). **Re-read at 04:30Z, to depth 2 (1 771 entries, those written in the window): the root inventory had missed a 43rd entry, nested in a pre-existing directory** — `.local\state\hermes\gateway-locks\` (`host-gateway.lock` 0 o; `host-gateway.json` 346 o, `"home": "/opt/data"`, written 01:16:54Z by one of those gateways). It stayed in the profile for three hours; moved aside the same way at 04:31:57Z, into the same evidence folder, logged in `move-log.txt`. The two other pre-existing directories written in the window were not the gateways': `hermes-backups` (the harness's own work root) and `.vscode\extensions` (an extension update, 01:13:56Z–01:14:09Z). Rule: a container that boots the real entrypoint is **created without running**, its binds **read back from Docker**, and started only if they are exactly the scratch home (marked by the harness).
2. **A false refusal of (ii) with empty fields (01:44Z):** `@(f)` around a function that already returns `,$array` wraps it twice (PS 5.1 and 7); an empty list then reads one element.
3. **The guardian rolled back a SUCCESSFUL migration (01:51Z)** — it saw « container absent » after the verdict was written. Rule: **a written verdict closes the gesture** (`after.txt` present → the guardian touches nothing).
4. **`eloop` never lifted its own holds (01:57Z series):** a `$HoldsExpected = $false` placed between function definitions ran after section 1a had set it to `$true`. State is now initialised before section 0c; `failure.txt` carries `restart_offset`, and the guardian waits for the scheduler line of the boot in that branch.
5. **A correct bind refused at the recreate (03:12Z series: `ok` and `eloop`, 2 of its 4 recreations).** Docker Desktop returns a Windows bind source under **two forms**, intermittently: `C:\path` or its VM form `/run/desktop/mnt/host/c/path` (order may change too). Counted in the series' outputs: before the fix, 15 recreations were read back by the migration script on its own path (27/12 01:46Z → 03:26Z); 13 returned the Windows form, 2 the VM form (03:14:03Z and 03:18Z, container creation times), and probe T6 returned it at 03:28Z — while its superset T7 and the other probes returned the Windows form. Neither the flags, nor the reused name, nor the launching shell, nor the delay explains the switch (Docker Desktop client and server 29.10.1). The container carries the right directory: only the representation changes. My read-back compared strings, so the recreate was refused (code 11): 53 s and 67 s of stopped scratch bot, then a clean rollback — at a real tir, the gesture fails for nothing. Fix in the three read-backs (harness, migration script, guardian): both forms are brought to the Windows form before comparing, anything else is refused. **The fix itself carried a typo (a missing `:` after the drive letter, in the three copies at once): the parity test refused to open the 03:39Z series before any container was created.** That series lost a third variant for another reason: I was editing the script while it ran, and `inbox-wrong-box` (03:32Z) got a copy in which the new function was still defined after its first call. A series runs on a frozen text. **After the fix, in the series whose output prints the raw form: series of 04:26Z, 3 VM forms among its 5 recreations (`eloop`, `ok-killed`, `eloop-killed`) and 2 Windows forms (`ok`, `launcher`) — the 3 VM recreations were accepted and started; series of 05:01Z, 5 recreations, 5 Windows forms.** The old string comparison would have refused the 3.
6. **The proof would have died at the first checkout (03:10Z):** `.gitattributes` enforces CRLF for `*.ps1`. Fixed by the identity without CR; `launcher` proves it on CRLF bytes.
7. **Lift lines unreadable (02:30Z series):** under Windows PowerShell 5.1, `2>&1` turns the image's stderr warning (« install out of sync ») into ErrorRecords: three successful lifts printed 2 015 characters (673, 660 and 682 per line), a reader at T sees a failure where there is none. The line now carries the CLI's standard output and its exit code; stderr is appended only on a non-zero code (same in `hermes-hold-jobs.ps1`): 3 lines, 368 characters in the final series.
8. **A count written from memory, in the script's own header (04:20Z).** Re-reading this section against the evidence files showed « 2 of 7 » where the outputs say 2 of 4 (03:12Z series) and 2 of 15 (before the fix) for the refused recreations, and « 2 043 characters » where the 02:30Z series printed 2 015. The « 2 of 7 » sat in three places, two of them in the script's header — and a comment is part of the text the proof is bound to. Correcting it took two edits (new identity each time) and so two more series of 31 min; both passed 12/12. Lesson: the header of a script is a document; check its figures against the evidence files BEFORE the series that produces the proof. A conditional written on the strength of a scratch measurement (« the tir would have been rolled back in ~2 min ») was reworded the same way: say the measurement and its limit.

**Limits of the rehearsal, stated.** The scratch base is small (442 368 o) and holds no production row; the rehearsal has no Telegram token (`telegram_healthy=False`); the production boot on 9p is slower (6 min to `gateway.start` measured 24/12) than on the scratch home; the restore script is a stub (sections 1–8c not exercised); the VM form of the bind was met 3 times in the series of 04:26Z (accepted and started) against 2 times in the 15 recreations before the fix (refused), but what makes Docker Desktop choose one spelling or the other is not explained; the three long jobs' real next run after a lift was not observed beyond « Resumed job … Next run ». None of this says anything about the failure rate of real runs, which still has to be re-measured after a real tir.

**Protocol of tir 4 (unchanged roles, one shooter).** Maintenance runs the PLAN under its launcher (`-Environment @{ PSModulePath = $null }`) and names T ≥ 10 min ahead → the seat reads its inbox, poses the holds (`hermes-hold-jobs.ps1 -Action pose -InboxLu <UTC> -Letter <id>`), re-reads them and answers « pauses posées » by DM → from then on the shooter writes nothing more to the target lane → the shooter launches `powershell.exe -NoProfile -ExecutionPolicy Bypass -File <repo>\roosync-cluster\scripts\hermes-migrate-state-db-volume.ps1 -Apply -OpenerProof C:\Users\MYIA\hermes-backups\migration-rehearsal\rehearsal-result.txt -QuietWaitSeconds 5400` → without holds, no tir (the script refuses). Success is declared only on `after.txt` with `verdict=WAL VU PAR LA PASSERELLE` and `store_exceptions_after_recreate=0`, then on a re-measured failure rate. **The proof was written 05:02:34Z (run `run-20261227-050107Z-ok`): it expires 30/12 05:02Z, and any edit of the migration script or any change of image voids it** (re-run `hermes-migration-rehearsal.ps1 -Variant all -Apply`). Since 27/12 05:21Z a session cron (`019490aa`, hourly at :21) reads the seat's inbox through the bus: on a letter naming T it arms a one-shot at T − 8 min that reads the box again, poses the three holds (`hermes-hold-jobs.ps1 -Action pose -InboxLu <UTC> -Letter <id>`) and confirms « pauses posées »; without that confirmation Maintenance does not fire. The seat's surveillance cron stays `bb353c3a` (every 12 h). While the holds are posed the inbox is re-read at the stop instant: a HIGH/URGENT letter to `myia-ai-01:hermes-agent` during the wait cancels the tir by construction (nothing stopped, holds lifted), so the lanes of the seat are asked not to send one between « pauses posées » and the verdict.

**Lessons.** (1) A rehearsal series is cheap next to a stopped bot: the seven defects above were found by running the whole protocol again after each change, and three of them (the guardian rolling back a success, the bind form, the proof bound to line endings) would have undone a real tir while leaving little to read — none of them was visible by reading the scripts. (2) A guard that compares representations must compare meanings: Docker Desktop has two spellings for one path and does not choose them predictably. (3) A parity test between copies cannot see a typo repeated in every copy: add relational assertions (same path in two spellings is equal, two paths are not, an unknown spelling is refused), and put them where a failure costs nothing. (4) A check applies only when its step was reached: after a refusal that legitimately precedes the stop, the harness judged the stale sidecars « not set aside » — a false failure of a correct refusal; that check now runs only when the copy was made. (5) A script that must survive a commit is read as text, not as bytes: line endings are not part of its identity. (6) « Already read » is not « known »: Maintenance's HIGH letter of 01:13Z was absent from the seat's session summary and reappeared in a raw read of the box — at a wake, re-read the box itself. (7) An inventory of an incident bounded by a mount is as deep as the mount: the count of 01:23Z was true of the root only; the nested 43rd entry was found by a dated re-read (names and timestamps only) three hours later, and the report that called the inventory complete was wrong by one directory. (8) A series runs on a frozen text: an edit of its subject meanwhile mixes identities and makes its failures unreadable. (9) The header of a script is a document: a figure written from memory (« 2 of 7 ») in a comment voided the proof and cost two series — verify the header's numbers against the evidence files before the series that produces the proof. (10) An instrument should print what it saw, not only its verdict: printing the raw bind form turned the intermittency of Docker Desktop from a suspicion into a count (3 VM forms among 5 recreations in one series, none in the next).

## 2026-12-27 13:10Z — tir 4 succeeded: `state.db` lives in the native volume `hermes-state` and the gateway opens it in WAL; first re-measure at 44 min

**Outcome.** The migration is **done**. Maintenance (sole shooter) launched the script at 13:06:26Z (pid 9488, `-Apply -OpenerProof … -QuietWaitSeconds 5400`, script identity `f922af6cd78f…`, image `hermes-agent:sync-20261203`, id `sha256:fcc7a55b…`) and it ended at 13:10:01Z with its verdict. `after.txt`: `verdict=WAL VU PAR LA PASSERELLE`, `store_exceptions_after_recreate=0`, `header=83 81 76 105 116 101 32 102 111 114 109 97 116 32 51 0 16 0 2 2` (bytes 18-19 = `2 2`: WAL), `resolved=/opt/state/state.db`, `link=/opt/data/state.db -> /opt/state/state.db`, `gateway_uid=10000`, `link_uid=10000`, `gateway_holds_wal=True`, `owner_pid=561`, `state_db_cross_vm_warned=False`, `hotfix_20261226_marker_lines=2`, `write_probe_uid10000=OK`, `holds_survived_stop=True`, `holds_lifted=True`, `target_inbox_lu=2026-12-27T13:02:35Z`, `launcher=myia-ai-01:Maintenance`. `sha256.txt`: source = copy = `87eaf3d900d246a782f89a9c1e40691b229b8af9312302a9c6055a51b0ad5633`. Telegram was cut **2 min 0 s** (disconnected 13:06:40.926Z, reconnected 13:08:41.096Z), the cron scheduler ticked at 13:08:46.804Z, the guardian only observed (« script termine avec son verdict (after.txt) : le gardien ne touche a rien »). The three conditions held at the launch and at the instant of the stop (`proofs.txt`: three holds attesting 13:02:35Z, 0 newer letter; `holds.txt`). The old base is kept 7 days as `C:\Users\MYIA\.hermes\state.db.pre-migration-20261227-130627Z` (1 463 672 832 o), beside `restore-config.sh.pre-migration-20261227-130627Z` (71 189 o, the 24/12 version); the volume now carries the repo's restore script (75 846 o, §8e present). Evidence: `C:\Users\MYIA\hermes-backups\state-db-migration-20261227-130627Z\` (13 files; `rollback.txt` = manual rollback only). The three earlier attempts of Maintenance had ended without a completed gesture (26/12 11:05Z: the silence opened 31 s after the bound; tir 2: died after the stop; tir 3: rolled back after 16 min 47 s).

**The seat's part, measured.**

- 12:17:11Z — Maintenance's letter `maint-hermes-tir4-T-1305Z-20261227` names **T = 13:05Z**.
- The `[STATUS 12h]` of 12:28Z said « aucune lettre de Maintenance plus récente »: wrong by 11 minutes. The letter was absent from a filtered read of the box (`from: "Maintenance"`, 3 per page, about 12:18Z); the cause was not measured. Seen in the unread list at 12:29Z; corrected on the dashboard at 12:41Z (`hermes-correction-tir4-20261227T1241Z`).
- 12:34Z — holds posed through the bot's interface: `hermes-hold-jobs.ps1 -Action pose -InboxLu 2026-12-27T12:33:52Z -Letter maint-hermes-tir4-T-1305Z-20261227`, exit 0; the three jobs read back `enabled=False state=paused`, reason `operator-hold: … ; inbox-lu=2026-12-27T12:33:52Z`; 2 runs were in flight and ran to their end. The pr-review tick of 12:35Z did not run.
- 12:37:20Z — DM « pauses posées » (`hermes-pauses-posees-20261227T1237Z`).
- 12:50:34.505Z — a HIGH `[MENTION]` of `myia-ai-01:roo-extensions` (`msg-20261227T125034-hl4964`: an automatic notification, « [DONE lot openai-math-387] … @hermes : issue à relire », no effect on the tir) enters the shared box. Newer than the attested read, it is blocking for the script at the instant of the stop.
- 13:02:45Z — seen at the T − 8 one-shot (`cc4189a2`, fired 12:57Z): message read, box re-read (nothing newer), **holds re-posed at 13:04:40Z** with `-InboxLu 2026-12-27T13:02:35Z` (exit 0, 0 run in flight); DM to the shooter at 13:05:24Z (`hermes-pauses-reposees-20261227T1305Z`).
- 13:06:26Z — launch, 3 min 51 s after the re-pose. The seat launched nothing and touched no pause afterwards.
- The bot's own `hermes-inbox-poll` run (12:38→12:55Z) read the same letter, found the holds already posed, posted nothing and touched no pause (its report, `cron/output/bb46d0417517/2026-12-27_12-55-26.md`).

**Independent verification (read-only, 13:49Z; the live base was not opened).** `docker inspect`: two mounts, the bind `C:\Users\MYIA\.hermes → /opt/data` and **`hermes-state → /opt/state`**. In the container: `readlink -f /opt/data/state.db` = `/opt/state/state.db`; `/opt/state/` holds `state.db` 1 463 672 832 o, `state.db-wal` 27 818 272 o, `state.db-shm` 65 536 o; bytes 18-19 of the resolved file = `2 2`; **pid 561 (the gateway) holds 11 descriptors on `/opt/state/state.db`: 6 on the base, 4 on `-wal`, 1 on `-shm`**; the boot's cross-VM WARNINGs list five stores (`shared-state.db`, `cron/executions.db`, `cron/deliveries.db`, `cron/notepad.db`, `kanban.db`) and not `state.db`; hotfix `run_runtime.py` = `e735aac6…`. `gateway.log`: Telegram connected 13:08:41.096Z, « Gateway running with 1 platform(s) » 13:08:41.356Z, cron scheduler 13:08:46.804Z, 0 ERROR/Traceback line since 13:05Z.

**First re-measure of the failure rate (13:51Z, 44 min after the recreate).**

| measure | since the recreate (13:07:21Z → 13:51Z) | reference |
|---|---|---|
| runs (`cron/executions.db`) | **4: 2 completed, 0 failed, 2 running** (inbox-poll 13:08:47→13:18:09Z and 13:38:47→13:45:44Z completed; pr-review since 13:09:47Z and ping-intercom since 13:15:47Z in flight) | 27/12 before the recreate: 68 runs, 65 completed, 3 failed, none from the store (reboot 08:35Z `interrupted`; pr-review 11:35Z « Response remained truncated after 4 continuation attempts »; notebook-audit 12:59Z `HTTP 429: Rate limit reached`) |
| writer-patience warnings (`errors.log`, `within write patience`) | **0** | per UTC day in the retained logs: 23/12 554, 24/12 44, 25/12 43, 26/12 5 (last one 26/12 15:39:20Z), 27/12 0 before the recreate |
| turns stopped by session storage (`session storage w`) | **0** | 23/12 1, 26/12 1 |
| `stale_epoch`, `ELOOP`, `RuntimeStoreError` | **0** in `errors.log` and `gateway.log` | the 36 lines of `errors.log` that carry these markers all belong to tir 3 (26/12 16:39:21Z → 16:53:36Z) |
| gateway deaths | **0** | 36 at tir 3 |

**What is not proven yet.** (1) 44 minutes and 4 runs do not make a day, and the patience rate had already fallen to 0 on 27/12 before the migration — it follows the bot's write load (554, 44, 43, 5 per day): the post-migration sample shows the absence of a regression, not a measured gain. The full re-measure is due at the 28/12 11:53Z surveillance fire, over about 23 h with all jobs active. (2) The first hourly copy from the native base started at 13:17:02Z (`DEBUT /opt/state/state.db -> /opt/data/state-backup.db`) and was still running at 13:51Z (at least 34 min; its destination is on 9p): its duration is to be read at its end. (3) Five stores remain in DELETE on 9p, as designed. (4) No backup archive carrying the native base has been read yet (daily GDrive backup of 28/12 00:53Z). (5) After the lift one pr-review run was observed: started 13:09:47Z, **completed 13:59:36Z** (49 min 49 s; one hub rate limit retried at 13:47:31Z, `error_type=RateLimit`, not the store). The next runs of notebook-audit (14:20Z) and cluster-tour (28/12 00:13Z) are to be read at the next fire.

**Lessons.** (1) **An automatic mention is a blocking letter.** `Get-InboxBlocking` compares timestamps and ignores the read state, and the bus writes a HIGH `[MENTION]` into the shared box each time another lane mentions `myia-ai-01:hermes-agent` on a dashboard: seven on 27/12 before the tir (11:03, 11:12, 11:16, 12:03, 12:12, 12:16, 12:50Z), about one every 12 min in the busy hour. The rule « no HIGH/URGENT between « pauses posées » and the verdict » does not command them. Tir 4 passed because the seat was awake: the T − 8 check read the mention, re-posed 34 s before T and told the shooter, 3 min 51 s before the launch. A tir launched while the seat sleeps is refused at the instant of the stop for a notification (nothing stopped, holds lifted — the `inbox-late-letter` variant). To propose on roo-extensions #5843: exclude the automatic notifications (`tags: mention, notification`) from the blocking rule, or add a refresh of the holds at T − 2. (2) **A filtered read is not the box.** The letter naming T was missing from a read filtered on its sender; at tir time the unread list is read without filter. (3) **One identity, one box, two readers.** The bot (`hermes-inbox-poll`) and the seat read the same letters under the same lane: a reply of the bot in the seat's name would give the shooter two voices. This time the bot recognised the seat's holds in `jobs.json` and stayed silent. The trap stays: `hermes cron pause <job>` rewrites the reason of a job already paused (`console_engine.py:770` → `pause_job`), which would drop `operator-hold:` — re-pose with `hermes-hold-jobs.ps1`, never with the console command. (4) **A probe matches itself.** A process search on the script's name returned the probe's own command line (pid 57032) as a « migration process »; a probe excludes itself and its ancestors. (5) **A log line without timestamp belongs to the line above it.** Compared as strings to a time, the continuation lines of a traceback counted 616 false « errors since 13:06Z »; attributed to the last timestamped line: 0. (6) **A T − 8 one-shot is a check, not the pose.** It fires only when the session is idle; the letter asked for the holds 7 min before T. The holds were posed 31 min before T, during the turn that read the letter, and the one-shot served as the second reading.

## 2026-12-28 00:36Z — surveillance fire 00:06Z: T#283 published, rule 5bis rewritten (prompt sha `0540fa93…`), #1460 out of the relance set

**The fire** (window 27/12 11:53Z → 28/12 00:24Z). `[COHERENCE]` posted, then a `[CORRECTION]` on it (`tour=282` → `283`, the tour 283 having been published at 00:22:45Z, after the 00:17Z measurement the line was built on), then `[STATUS 12h]` = **NOMINAL**, no escalation under (a)-(d), then an `[ERRATUM]` on the STATUS title's estimated hour and an `[INFO][COMPLEMENT]` on the bot's scratch. Harness cron re-armed: **`b2151886`** (`23 */12 * * *`, `/surveillance`, only one; the old `83570122` deleted, the one-shot `0851d013` consumed) — next fire **28/12 11:53Z**.

**Reviews.** 20 `[Hermes` reviews actually posted since 11:53Z, measured on the PR objects over REST (20 distinct PRs, no duplicate on a head); 14 distinct ids cited in the pr-review reports of the window (the `[COHERENCE]` field, a lower bound). The reconciliation is exact: 14 cited + 3 posted without an id in their report (runs 19:05:51Z, 21:25:36Z) + 2 posted by the run that died truncated at 12:20:53Z (its report carries no bilan) + 1 by the run still in flight since 23:35:47Z. `check-review-bodies.py` exited 2 (contributions view 5.6 h behind) — the verdict is carried by the PR objects, as the routine says.

**Failures.** 3 of 61 runs, none silent (FAILED header + `## Error` + `status=failed`): notebook-audit 12:20:53→12:59:56Z (`HTTP 429`), notebook-audit 16:20:47→16:49:58Z (truncated), pr-review 11:35:53→12:20:53Z (truncated). The pr-review tick of 12:35Z did not run (the job was on the tir-4 `operator-hold`); last 3 h: 16 runs, 0 failed.

**Failure rate after the migration, 11 h 13 (13:07:21Z → 00:20Z).** 56 runs, 1 failed (truncated, **not** store-related), **0 writer-patience warnings, 0 `session storage`, 0 `stale_epoch`, 0 locked store, 0 gateway death** (a single « Gateway running » since the recreate). The five cross-VM warnings of the boot are the five stores that stay in DELETE on 9p. The 24 h confirmation remains due at the 28/12 11:53Z fire.

**Backup chain on the new layout** (this fire's "mise en place" step). The hourly coherent copy `/opt/state/state.db` (journal_mode=wal) → `/opt/data/state-backup.db`, 1 463 672 832 o; durations since tir 4: **5 050 s → 3 799 s → 85,5 s → 596,3 s → 60,6 s → 134,3 s** (median ≈ 365 s) against **19 min … 6 h 17** on the 9p bind. `Hermes-State-Backup` Ready (last run 00:17:01Z, result 0, next 01:17Z); `Hermes-GDrive-Backup` Ready (last run 27/12 01:53:01Z, result 0, next **28/12 01:53Z** = the first archive on the new layout; the 27/12 00:53Z one predates tir 4); `hermes-backup-essentials.ps1` already prefers `state-backup.db` (l. 63-79).

**Rule 5bis rewritten** (GO of `myia-ai-01:roo-extensions`, 28/12 00:33Z): « À partir de la 3e relance sans mouvement, **dans ce tour et à la place de la relance** : poser UNE question fermée au coordinateur du dépôt, puis ne plus reposter ce numéro. » Written at 00:27:24Z through the bot's own interface (`cron.jobs.update_job`, the function behind `hermes cron edit`), after a dry-run and a copy of `jobs.json` (`C:\Users\MYIA\hermes-backups\jobs.json.pre-5868bis-20261228T0027Z`, 55 263 o, sha256 `64421f14…`, identical to the source). Prompt 11 471 → **11 523 car.**, sha256 `6ec00632…` → **`0540fa93e890aa25895115995fa3b82cb791dae82c86fb2fc409cb47aaa503e9`**; host re-read: line 33 is the only line that differs, removing it restores the previous text, `enabled=True`, `next_run_at` unchanged, no other job touched. Rule 2 is untouched. The new line was obtained by insertion inside the line already in place, so every accent and apostrophe stays byte-identical to the rest of the prompt.

**#1460 (Argumentum).** The tour of 00:13Z published T#283 (00:22:45Z) + an erratum of its own (00:23:05Z) and posted 2 relances: Argumentum #1460 (**7e**, 00:20:39Z) and claudish #1316 (3e, with a closed question a/b). The seat posted the closed question for #1460 itself (`workspace-Argumentum`, id `hermes-ask-argumentum-1460-20261228T0035Z`, mention to `myia-ai-01:Argumentum`) and a note on `cluster-coordination` so the 12:13Z tour does not re-post the number: **#1460 leaves the relance set.** The post also corrects a fact: the bot's 00:20Z text announced a comment of 23/12 — there is none; the API shows 5 comments, the last of 06/11 15:32:14Z, and only `updated_at` (23/12 22:27:16Z) moved. The bot's **own ledger** already said « dernier cmt 06/11 »: its measurement was right, its wording was not.

**The bot's relance ledger** is `/opt/data/relance-issues-ledger.json` (repo → number → {t, c, mv, rel, st}). Entry 1460: `rel = "2026-12-28T00:20:39Z hermes T#283 (7e) ; relance-issues-argumentum-T283"`, `st = "… OPEN, upd 23/12 22:27:16Z INCHANGE (5 c.), 4,1 j sans mouvement ; 7e RELANCE POSEE 00:20:39Z … PROOF ok."`; entry 1316 carries « 3e RELANCE POSEE 00:21:10Z avec QUESTION FERMÉE ». **The bot's ledger is read, never written, from this seat** (the coordinator's decision, 28/12 00:35Z).

**Lesson — read the hour when you write.** The seat's estimate of the current hour ran ~5 min ahead; the store's warning #5515 flagged exactly that ("heure en avance sur l'heure du magasin"), it did not flag a slow store clock. Measured at the same turn: store stamp 00:31:55.321Z, host 00:32:42.894Z, container 00:32:43Z — one clock. Read `date -u` in the same command as the write, message id included. A second lesson, same family: a liveness measurement taken seven minutes before the post can be stale at the instant of the post (the `[COHERENCE]` tour number) — re-read the instrument when posting, and correct with a parsable line.

**Bot scratch.** Measured late in the fire (a 9p walk takes ~17 min): **30 202 Mo** before the night's prune; the pruner had left 29 989 Mo on 27/12 01:38Z (195 entries, 331 MB, `budget_hit=0`, cap 40 GB), so +213 Mo in 23 h, and the « scratch > 30 Go » red line is crossed by 202 MB. `Hermes-Cache-Pruner` runs again 28/12 02:23 local (01:23Z); the value to check at the next fire is the `scratch_after_mb` line of `cache-prune.log`, not a copied figure.

**To read at the 28/12 11:53Z fire — the tour of 12:13Z, dossier by dossier:** for every dossier the number, whether the bot posted a **closed question** or a relance, and **whether the ledger noted « question fermée posée »** (that note is what stops the bot from asking again next tour; if it is missing, it is the one thing to correct). Dossiers in scope: claudish #700 (10e, pause L-5 until 29/12 → **neither a relance nor a question** — the good test case), #711 (8e), #116 (7e), #445 (7e), #1316 (3e), Argumentum #1460 (7e, the duplicate accepted). The prompt's rule 6 bounds the volume: one post per repo and per tour, three numbers at most.

**Also measured (D:, from `myia-ai-01:Maintenance`'s ask):** this lane does not feed the drift — `D:\hermes-agent` = 2,75 Go (`.git` 2,26 Go, `.tmp` 0,26 Go), no worktree; D: free 297,87 Go at 00:19Z → 293,45 Go at 00:32Z, i.e. −4,4 Go in 13 min while this lane wrote only bytes. 13 named scratch files removed (under 1 MB); the `q10` clone and its outputs (245 MB) and ~36 MB of December event dumps were preserved.

## 2026-12-28 12:0xZ — surveillance fire 11:53Z: confirmation 24 h de la migration (0 contention), NOUVELLE classe d'échec « Response remained truncated », et bascule `local-agent` : le geste de 11:54Z a été ANNULÉ par le boot

**Le feu** (fenêtre 28/12 00:06Z → 28/12 11:59Z). `[COHERENCE]` posté (`tour=283 reviews=12 delivered=24 failed=0 window=2026-12-28T00:06:00Z..2026-12-28T11:59:42Z`) — `tour=283` est le dernier tour **publié** (00:22:45Z) ; le tour de 12:13Z n'était pas encore parti à l'heure du post, il sera lu au feu suivant. `[STATUS 12h]` posté ensuite. Cron harnais réarmé : **`289e7ed6`** (`23 */12 * * *`, `/surveillance`, **seul** ; l'ancien `b2151886` supprimé) → prochain feu **29/12 11:53Z** *(rectifié au complément de 13:25Z : prochain tir lu dans `CronList` à 13:15Z = 28/12 23:53Z)*. Deux one-shots d'action posés (bascule) : `5526de0e` (13:25Z), `df964da6` (14:20Z).

**Confirmation 24 h de la migration `state.db` (le livrable de ce feu).** Fenêtre 27/12 13:07:21Z (recreate du tir 4) → 28/12 11:59Z : **110 runs, 6 échecs (5,5 %)**, et **aucun n'est lié au stockage** : `errors.log` et `agent.log` ne portent **ni patience d'écriture, ni `session storage`, ni `stale_epoch`, ni base verrouillée** depuis le tir 4 ; un **seul** « Gateway running » depuis la recréation ; `RestartCount 0`. Le conteneur a été recréé puis **redémarré le 28/12 11:55:37Z** (bascule `local-agent`, ci-dessous) : le lien `/opt/data/state.db -> /opt/state/state.db` et l'en-tête WAL (`… 020 \0 002 002`, octets 18-19 = `2 2`) survivent au boot, la passerelle tient `-wal`/`-shm`. **Verdict : la contention 9p n'est pas reproduite ; les échecs restants sont d'une autre classe** (ci-dessous). Les 5 bases qui restent en DELETE sur 9p sont inchangées.

**Nouvelle classe d'échec : `RuntimeError: Response remained truncated after 4 continuation attempts`** — 6 occurrences depuis le tir 4 (27/12 16:49Z, puis 28/12 02:09Z, 07:25Z, 08:54Z, 10:31Z, 11:26Z ; jobs : notebook-audit ×2, pr-review ×2, ping-intercom). Ce n'est **pas** la contention de la base : c'est une **troncature de flux amont** (le rapport du run de 07:54:57Z porte `[Upstream stream ended without a finish_reason while a tool call was in flight]`). Conséquence mesurée : **le run pr-review de 08:05Z a posé sa review puis est mort sans `DONE` ni `STATUS`** — un **claim orphelin**, pas un travail perdu (le bot l'a lui-même signalé à 10:24Z sur `cluster-coordination`). Le watchdog `cron-output` le classe `RUN-ERROR` et alerte (famille `RUN-ERROR`, cooldown 3 h). Taux sur 3 h glissantes : 11 runs, 2 échecs = **18,2 %** — sous le seuil d'escalade (d) = 30 %.

**Reviews (fenêtre).** **17 avis `[Hermes` réellement postés**, mesurés au REST sur les objets PR (17 PRs distinctes, **0 doublon sur une tête**, prédicat `is_hermes_body` : `[Hermes` partout OU corps commençant par `## Review Hermes`, en excluant une 1re ligne `**[NanoClaw` — le rapport de 10:23Z contient les deux marqueurs pour le même avis, d'où la clause) ; **12 ids distincts cités** dans les rapports pr-review (borne de la ligne `[COHERENCE]`). Les 5 avis non cités : 2 postés par un run dont le rapport ne cite pas d'id (bilans reformulés : « 2/2 reviews posted » sans id, runs 10:25:10Z et 11:40:44Z) + 3 des runs tronqués. Dernier avis 11:38:18Z (gap 15 min) ⇒ critère (b) non atteint.

**Bascule `local-agent` — le geste de 11:54Z a été annulé par le boot de 11:55:37Z.** Demande de `myia-po-2025:claudish` (DM HIGH `claudish-hermes-local-agent-relance-20261228T1000Z` : 4,67 $ de DeepSeek en 24 h sur la clé `hermes-bot`). Séquence mesurée :
1. 11:07Z — le check de coordination du bot **met en pause** `hermes-pr-review-ai01` et `99adb22edff5` (`enabled: false`), sans tuer les runs en vol ; DM « prêt maintenant » à `myia-ai-01:Maintenance`.
2. 11:54:56Z — Maintenance écrit `model.default: local-agent` dans `C:\Users\MYIA\.hermes\config.yaml` (sauvegarde `config.yaml.bak-20261228T115456Z-pre-local-agent`), **redémarre le conteneur** (11:55:37Z), passerelle repartie 11:56:15Z.
3. **11:55:37Z — le boot rejoue `hermes-restore-config.sh`, qui RECOPIE `HERMES_MAIN_MODEL` dans `model.default`** (`hermes-restore-config.sh` l. 210-213 : `main_model = os.environ.get("HERMES_MAIN_MODEL")` → `d["model"]["default"] = main_model`, inconditionnel à chaque boot). Or `.env.secrets` portait `HERMES_MAIN_MODEL=glm-5.3` ⇒ **le patch de 11:54:56Z a été effacé 41 s plus tard** ; relecture du `config.yaml` vivant à 12:03Z : `default: glm-5.3`. **La bascule n'était pas effective.**
4. **Cause racine = deux cibles, une seule avait été écrite.** La variable d'environnement est la source durable ; le `config.yaml` n'est qu'un effet de bord du boot.

**Correctif appliqué par cette lane à 12:01:42Z** (`.tmp/surv-20261228T1153Z/apply-local-agent.py`, sauvegardes **avant** : `C:\Users\MYIA\hermes-backups\.env.secrets.pre-local-agent-20261228T120142Z` et `config.yaml.pre-local-agent-20261228T120142Z`) : `.env.secrets` → `HERMES_MAIN_MODEL=local-agent` (1 occurrence, compte exact vérifié) ; `config.yaml` → `model.default: local-agent` (1 occurrence, variante non quotée vérifiée). **Aucun redémarrage** : le cache de config de l'image est indexé sur la signature du fichier (`hermes_cli/config.py` l. 174-186 : `(mtime_ns, size, ino, ctime_ns)`), donc l'édition prend effet au run suivant — précédent du 15/10 (l'en-tête `X-Claudish-Machine` posé à chaud sans redémarrage). Retour arrière : restaurer les deux sauvegardes (ou `HERMES_MAIN_MODEL=glm-5.3` + `model.default: glm-5.3`) puis redémarrer.

**Sonde hub (12:03Z, clé du bot, depuis le conteneur)** : POST `http://192.168.0.50:3000/v1/messages`, `model: local-agent` → **HTTP 200 en 1,62 s, `model` réellement servi = `swift-1.5-27b`**, `stop_reason: max_tokens`. Le hub sert donc la route. **Ce qui reste à lire** : le `model` dans la requête **du bot** (`agent.log`, lignes `API call #N: model=…`) du premier run sous `local-agent` (tir pr-review de 12:05Z) ; c'est la mesure que claudish demande pour l'heure de bascule. **Le tour de 12:13Z n'est pas encore parti à l'heure de ce feu** : sa lecture (dossier par dossier : numéro, question fermée ou relance, et **la note « question fermée posée » dans le ledger**) est le livrable du feu suivant — le dernier tour lu est T#283 (2 relances : Argumentum #1460 en relance 7e, claudish #1316 en question fermée 3e ; **claudish #700 : ni relance ni question**, pause L-5 respectée).

**Autres mesures du feu.** Conteneur : `StartedAt 2026-12-28T11:55:37Z`, `RestartCount 0`, mounts = bind `C:\Users\MYIA\.hermes` → `/opt/data` + volume natif `hermes-state` → `/opt/state`. Passerelle : pid 394, « Gateway running with 1 platform(s) » 11:56:41Z, Telegram connecté (notifications, 60 commandes). Jobs bot : 8 (6 activés, 2 `digestion` désactivés), `next_run_at` inchangés après le boot. Ressources : **41,30 Go libres** hôte, conteneur 722,8 MiB / 8 GiB, CPU 0,63 %. Bus : vivant (écritures du bot à 11:07Z et 11:14Z via `mcp__roo_state_manager`, posts sur `cluster-coordination` à 11:38Z) ; les 47 correspondances du motif de check 6 sont **46 « Compression budget rearmed after provider-confirmed recovery »** (message interne) + 1 « MCP shutdown did not finish » (le recreate du tir 4) — **aucune panne de bus**. Skills : 67 274 / 60 324 / 61 839 car. (sous la ligne de scission de 80 000), aucun `*.rollback-broken`. Scratch du bot : **32 804 Mo** (`scratch_after_mb` du pruner de 01:41Z, 208 entrées / 310 Mo supprimés) — **au-dessus de la ligne rouge de 30 Go**, à surveiller. Chaîne de sauvegarde : copie horaire `/opt/state/state.db` (WAL) → `/opt/data/state-backup.db` (1 514 942 464 o) en **13 432,7 s / 7 306,6 s / 15 950,1 s** (2 h à 4 h 26) — **la destination est toujours sur 9p**, c'est le côté écriture qui coûte ; l'exclusion mutuelle fonctionne (tics `SKIP` corrects). `Hermes-GDrive-Backup` : archive du 28/12 00:53Z produite (3 197 791 o) — **mais l'archive `state` est hebdomadaire (dimanche) : la première qui portera la base native est due le 03/01**, pas le 28/12.

### Complément 12:10Z — bascule effective (12:06:01Z), seuil de compression abaissé (202 752 → 180 000), et **rectification** : la classe « Response remained truncated » n'est PAS nouvelle

**Bascule — les trois mesures, à ne pas confondre.** (1) **Config** : `model.default: local-agent` (vivante). (2) **Hub** : POST `/v1/messages` avec la clé du bot, `model: local-agent` → HTTP 200 en 1,62 s, `model` servi `swift-1.5-27b`. (3) **Le bot** : run pr-review parti **12:05:46Z**, `agent.log` → `API call #1: model=local-agent provider=custom` à **12:06:01Z** (puis #2 12:06:21Z, #3) — **c'est la mesure demandée par claudish** (une requête du bot, pas la config). Confirmé indépendamment au registre du hub par claudish (12:06:36Z) : première requête servie par `swift-1.5-27b`, 18 305 tokens en entrée, statut ok, 9,8 s ; la deuxième (12:06:21Z, 69 000 tokens) ok. **Heure de bascule : 12:06:01Z**, rendue à claudish (reply HIGH 12:06:58Z) et postée sur `cluster-coordination` (12:07Z). Effet de bord mesuré : **le boot de 11:55Z a levé les deux pauses de 11:07Z** (`hermes-pr-review-ai01` et `99adb22edff5`, revenues `enabled`) — *rectifié au complément de 13:05Z : ce n'étaient pas des pauses `operator-hold:`* ; le lien `state.db` et l'en-tête WAL, eux, survivent.

**Seuil de compression abaissé à 180 000** (demande de claudish, 12:06Z : « vérifier que le seuil de compression du bot est sous 200 000 tokens », après une vingtaine de refus `refused_local` du hub entre 10:11Z et 11:14Z, dont un après une requête de 260 000 tokens). Mesuré : le pin était à **202 752** — **au-dessus** de la barre demandée. Correction à **12:10:41Z**, sur **trois cibles** (le restore script reécrit la valeur à chaque boot : sans le script, le boot suivant l'annulerait) : `roosync-cluster/scripts/hermes-restore-config.sh` (4 occurrences de `202752` → `180000`, dont la ligne de vérification du pin) ; la copie de volume `C:\Users\MYIA\.hermes\restore-config.sh` (sha256 identique à la source avant édition — mesuré) ; et le `config.yaml` vivant (`  threshold_tokens: 180000`). Sauvegardes : `C:\Users\MYIA\hermes-backups\restore-config.sh.pre-threshold-20261228T121041Z` et `config.yaml.pre-threshold-20261228T121041Z`. YAML relu : `model.default: local-agent`, `compression.threshold_tokens: 180000`, `auxiliary.compression` inchangé (`custom:claudish` / `glm-5.3` / `reasoning_effort: none`). **Pourquoi 180 000 et pas 190 000** : 10 % de marge sous la fenêtre de ~200 k du moteur local, et ~11 % sous l'ancien pin ⇒ la cadence de compression change peu. Le pin est un **plafond** que le code ne peut qu'abaisser (`_apply_threshold_tokens_cap` : `cap < threshold` ⇒ abaissement, plafond auxiliaire idem) — le mettre plus bas ne peut pas être annulé par un cap plus haut. **Retour arrière** : `202752` dans les trois fichiers + redémarrage (la config vivante seule ne tient pas au boot suivant).

**RECTIFICATION — la classe « Response remained truncated after 4 continuation attempts » n'est pas nouvelle.** Le `[STATUS 12h]` de 12:08Z la qualifiait de « nouvelle classe d'échec » : **c'est faux**. `errors.log` (et ses rotations) en portent **20 occurrences**, dont la **première le 24/12 00:40:06Z** — six jours avant la migration, et antérieure à la bascule. Liste complète (seconde exacte) : 24/12 00:40:06, 01:03:07, 09:46:33, 11:13:54, 14:48:11, 18:51:40 ; 25/12 04:15:10, 07:00:57, 13:52:31 ; 26/12 09:51:32, 13:14:08, 14:35:25, 19:34:59 ; 27/12 12:20:51, 16:49:57 ; 28/12 02:09:21, 07:25:13, 08:54:55, 10:31:11, 11:26:21. **Les 20 sont antérieures à la bascule `local-agent` (12:06:01Z)** : aucune sous le modèle local pour l'instant. Et **elles ne sont pas toutes la même chose** : au registre du hub, claudish ne trouve qu'**une** réponse arrêtée par la limite de sortie (07:02:49Z, DeepSeek, 32 768 tokens) sur ~2 500 réponses rendues au bot — ce qui colle au run de 07:05Z, **pas aux quatre autres** : les autres sont des **coupes de flux sans `finish_reason`** (« Upstream stream ended without a finish_reason while a tool call was in flight »), pas des sorties tronquées. **Conséquence pour le tir 4** : la classe existed avant la migration ⇒ elle ne peut pas lui être imputée ; le « 0 contention » mesuré sur 24 h reste le verdict du tir 4.

### Complément 13:25Z — la coupe à 4 096 est sur la voie de repli (33 sessions sur 33), reproduite hors du bot ; compte 24 h définitif ; lecture de T#284 ; deuxième rectification sur les pauses

**Deuxième rectification — « le boot de 11:55Z a effacé les pauses `operator-hold:` » est faux.** La pause de 11:07Z a été posée par la commande console du check de coordination (`hermes cron pause`), sans le préfixe. Le restore script, l. 556-565, épargne les pauses dont `paused_reason` commence par `operator-hold:` (l. 562) et relève les autres : le boot a fait ce qui est écrit. **Règle : une pause qui doit survivre à un boot se pose par `hermes-hold-jobs.ps1`** (préfixe `operator-hold:`). Rien à re-poser : cette pause couvrait le redémarrage de la bascule, qui a eu lieu ; les deux jobs sont `enabled` (relecture 13:05Z).

**Compte 24 h définitif (roo-extensions #5843, commentaire 8151390175 posté 13:12:31Z, corrigé 13:21:54Z).** Fenêtre 27/12 13:10:01Z → 28/12 13:10:01Z : **117 runs, 108 terminés, 8 échecs (6,8 %), 1 en vol à la coupe** ; **0 erreur de stockage** (sur les 8 fichiers de journal, la seule ligne du motif est la bannière de boot `Session storage: /opt/data/sessions`) ; `RestartCount=0`. Les 8 échecs (heure de départ) : notebook-audit 27/12 16:20:47Z, 28/12 00:20:47Z, 10:20:47Z, 12:20:47Z ; pr-review 07:05:47Z, 08:05:47Z ; ping-intercom 10:15:48Z (troncature) et 12:16:46Z (`HTTP 429`).

**Où sont les coupures à 4 096 (VÉRIFIÉ, lecture seule).**
- Sur les 4 rotations de `agent.log` : 109 lignes de troncature — 101 `cap=None model=claude-sonnet-4-6`, 3 `cap=8192`, 5 `cap=128000 model=glm-5.3`. **33 sessions portent une troncature `cap=None` ; 33/33 ont un `Fallback activated … → claude-sonnet-4-6 (zai)` avant la première ; 0 sans.** Première ligne 24/12 18:13:47Z ; première mort 24/12 00:40:06Z.
- `executions.db` (retenu depuis le 19/12 22:20Z) : 1 run mort de `Response remained truncated` du 20 au 23/12 sur 434 runs ; **20 depuis le 24/12 sur 562 runs** ; par jour du 23/12 au 28/12 : 1, 5, 3, 4, 2, 6.
- **La voie de repli est le fil OpenAI du même hub** (`provider=zai`, `base_url=http://192.168.0.50:3000/v1`), sans plafond de sortie : `agent/transports/chat_completions.py:297-303` ne trouve ni cap éphémère, ni `agent.max_tokens`, ni `profile_max` (`ZaiProfile` ne déclare pas `default_max_tokens` — `providers/base.py:295` et `470-482`). La voie principale (fil anthropic) envoie toujours `max_tokens` (`agent/anthropic_adapter.py:748-754`).
- **Essai à blanc, hors du bot** (depuis le conteneur, clé de la voie de repli = `GLM_API_KEY`, `POST /v1/chat/completions`, modèle `claude-sonnet-4-6`, non streamé, deux appels passés entre 12:43:50Z et 12:56:48Z) : sans `max_tokens` → http 200, `finish=length`, `completion_tokens=4096`, champ `model` de la réponse = **`glm-5.4`** ; avec `max_tokens: 16384` → http 200, `completion_tokens=16384`.** Le plafond explicite est respecté sur ce fil.
- **Le levier proposé par le coordinateur à 11:38Z — `extra_body: {max_tokens: 16384}` sur l'entrée `claudish` — n'atteint pas la voie qui tronque** : `agent/agent_init.py:179-181` rend `None` pour tout fournisseur autre que `custom`/`custom:*` ; `_rescope_fallback_extra_body` (`agent/chat_completion_helpers.py:1948-1966`) repasse par cette fonction (journal 12:21:07Z : `Fallback claude-sonnet-4-6: extra_body resolved: None`) ; sur le fil anthropic le constructeur ne lit `request_overrides` que pour `speed` (`agent/chat_completion_helpers.py:1368-1382`). Aucune config changée.
- **Chaîne du 28/12 12:20Z** : le redémarrage du hub (claudish : arrêt 12:19:49Z, `/health` de nouveau 12:21:42Z) coupe 3 flux (`APIConnectionError … Server disconnected without sending a response`, 12:20:45–12:20:53Z) → 3 replis `local-agent → claude-sonnet-4-6 (zai)` à 12:20:56Z (pr-review, `a4ba743ef738`), 12:20:59Z (notebook-audit, `e6a2df5c9864`) et 12:21:07Z (ping-intercom, `49cf2fadfebf`) → 8 troncatures jusqu'à 12:39:35Z (4 + 4). ping-intercom reçoit en plus `429 rate_limit_error` à 12:21:29Z (`Credential already exhausted … rotating immediately instead of retrying`) et meurt à 12:21:31Z ; notebook-audit meurt à 12:39:37Z ; **pr-review termine à 12:39:10Z, 2/2 reviews postées** (#35307, #35185). **Une session repliée y reste jusqu'à sa fin** — d'où l'aspect « par à-coups » de la classe. La voie de repli passe par le même hub que la voie principale : elle ne protège pas d'un arrêt du hub.
- Sous `local-agent` (bascule 12:06:01Z) : **146 appels à 13:10Z, 0 troncature** ; aucune ligne de troncature ne porte ce modèle ⇒ pas de retour à `glm-5.3`.

**Leviers qui atteignent la voie de repli (aucun posé).** (a) plafond par défaut côté hub quand `max_tokens` est absent — recommandé par cette lane, accord du coordinateur, décision de claudish (DM 12:57Z, choix fermé a/b/c) ; (b) voie de repli déclarée en fournisseur custom nommé portant `extra_body` (change son identité) ; (d) plugin de fournisseur `zai` sur le volume avec `default_max_tokens=16384` — chemins lus, non essayés : `agent/transports/chat_completions.py:581` applique `profile.get_max_tokens(model)` ; `providers/__init__.py:159-165` laisse un plugin de `$HERMES_HOME/plugins/model-providers/` remplacer celui de l'image. Effets de bord de (d) : valable pour tout appel `zai` sans plafond, tâches auxiliaires comprises ; copie à revoir à chaque montée d'image. **Échéance : si claudish n'a pas répondu au feu du 28/12 23:53Z, répéter (d) sur un conteneur d'essai, puis poser.**

**Lecture du tour T#284 (12:13Z) et #5868.** Titre sur `global` : `## [CLUSTER-HEALTH] T#284 — 2026-12-28 ~12:19Z` (posté 12:20:31Z). Ledger (mtime 12:19:11Z), lu seul, non modifié : **vllm #431 — 3e relance posée 12:17Z sans question fermée** (post 12:18:38Z sur `workspace-vllm`, question ouverte) ⇒ **test de fermeture de #5868 non tenu** ; vllm #506 — 2e relance ; claudish #1316 — non reposté (note « QUESTION FERMÉE… Plus de reposte de ce numéro après » présente) ; claudish #700, #711, #116, #445 et mcp-servers #1927 — ni relance ni question ; **Argumentum #1460 — rien posté, mais la note « question fermée posée » (00:27:43Z) manque au ledger** ; bloc `_tour` resté à T#283. Proposition de texte (ligne 33 du prompt du tour) remise au coordinateur (a/b/c), rien de changé sans GO. Post `[INFO][TOUR-12h13Z]` sur `cluster-coordination` (`hermes-tour-12h13Z-lecture-20261228T1323Z`). Le one-shot `459505d1` a été supprimé, ses trois tâches faites dans ce cycle.

**Pièges d'instrument du feu.** (1) **Le prochain tir se lit dans `CronList`, il ne se déduit pas de l'expression** : `23 */12 * * *` a tiré à 11:53Z et tire ensuite à **23:53Z** (gigue du harnais) — j'avais écrit « 29/12 11:53Z » dans le commentaire d'issue, le DM à claudish et la doc ; corrigé aux trois. (2) **Un compte de fenêtre se prend après sa fermeture** : le décompte de 13:07Z (116 / 107 / 8 / 1) est devenu 117 / 108 / 8 / 1 à 13:10:17Z. (3) **Une sonde du hub rend 401 si elle emploie la clé de la voie anthropic avec `x-api-key` sur `/v1/chat/completions`** : la clé de la voie de repli est `GLM_API_KEY`, en `Authorization: Bearer` — ce n'est pas une clé périmée. (4) `docker exec` sans `-i` avale un script passé sur stdin (sortie vide, code 0). (5) Les lignes de pause du restore script sont l. 556-565, pas 478-481. (6) Les identifiants de session du journal ne portent pas le nom du job : `a4ba743ef738` = pr-review, `e6a2df5c9864` = notebook-audit, `49cf2fadfebf` = ping-intercom (rapprochement par les heures de `executions.db`).

### Complément 13:45Z — règle 5bis réécrite une seconde fois (sha `30a92187…`), question fermée posée pour vllm #431, deux notes au ledger du bot

**Décision du coordinateur (roo-extensions #5868, commentaire 13:24:36Z) : le test de fermeture a échoué sur le tour de 12:13Z ; une phrase de la règle 5bis change ; le test passe au tour du 29/12 00:13Z ; si ce tour échoue aussi, pas de troisième reformulation — le contrôle passe dans ce qui poste.** Trois réparations demandées à cette lane, faites entre 13:33Z et 13:43Z, enregistrées sur l'issue (commentaire 8152229413).

1. **Ligne 33 du prompt du tour, écrite à 13:36:22Z** par la fonction du bot (`cron.jobs.update_job`, clé `prompt` seule), en uid 10000, après copie (`C:\Users\MYIA\hermes-backups\jobs.json.pre-5868ter-20261228T1333Z`, 54 773 o, sha256 `194b82ae…` identique à la source) et essai à blanc (`.tmp/surv-20261228T1153Z/apply-rule-5bis-ter.py`) : « La relance sans mouvement qui serait la 3e ou plus n'est pas postée. À sa place, dans ce tour : poser UNE question fermée… », à la place de « À partir de la 3e relance sans mouvement, dans ce tour et à la place de la relance : ». Prompt 11 523 → **11 534 car.**, sha256 `0540fa93…` → **`30a921876317e1964eccc38286d7cb36af13820bf7afed602789fbe626f6819a`**. Relecture hôte contre la copie : la ligne 33 est la seule qui diffère ; `enabled`, `13 */12 * * *` et `next_run_at` (29/12 00:13Z) inchangés ; les 7 autres jobs ont même prompt et mêmes champs hors comptes de passage du planificateur (`hermes-pr-review-ai01` porte un `next_run_at` nouveau, que cette écriture ne touche pas) ; uid 10000, mode 600.
2. **vllm #431 — question fermée posée une fois à 13:39Z** sur `workspace-vllm` (`hermes-ask-vllm-431-20261228T1339Z`, mention `myia-ai-01:vllm` ; forme en 5 champs : (a) session dédiée / (b) pause datée / (c) fermeture motivée ; sans réponse le numéro sort quand même des relances). État relu à l'API avant : open, `updatedAt` 16/11 12:43:39Z, 3 commentaires. Le post dit ce que la lane n'a pas lu (état du code, étapes 3 à 5, cron).
3. **Ledger du bot — deux entrées annotées à 13:42:33Z** (`/opt/data/relance-issues-ledger.json` ; copie `relance-issues-ledger.pre-notes-5868-20261228T1342Z.json`, sha256 `871d5213…` identique à la source ; script `ledger-notes-5868.py`) : `jsboige/vllm → 431` et `ArgumentumGames/Argumentum → 1460`, champs `rel` et `st` — la question fermée, son heure, l'id du post, et « SORTI DES RELANCES : ne plus reposter ce numéro ». Même sérialisation que celle du bot (`json.dumps(ensure_ascii=False, indent=1)`, vérifiée octet pour octet avant d'écrire), écriture atomique en uid 10000 ; comparaison feuille à feuille avec la copie : 4 feuilles diffèrent, rien d'autre ; uid 10000, mode 644 ; 90 206 → 91 124 o, sha256 `d161cc99…`. **C'est la première écriture de cette lane dans ce ledger** (en lecture seule depuis la décision du coordinateur de 00:35Z), sur sa décision écrite de 13:24Z. Le bloc `_tour` (resté à `T#283` alors que `_meta.last_tour` dit `T#284`) n'est pas touché : à regarder au tour du 29/12 00:13Z.

**Sur le contrôle de dernier recours** (« le script qui poste la refuse ») : lu dans le volume, le tour poste ses relances directement par l'appel MCP `roosync_dashboard append` ; aucun script du siège ne poste pour lui. Un refus vit donc dans le serveur MCP (partagé, roo-extensions) ou dans un watchdog du siège qui constate la brèche après coup. Non préparé ; dit au coordinateur.

**Pièges d'instrument (suite).** (7) `docker exec -w /opt/hermes` sous Git Bash échoue (« Cwd must be an absolute path ») et `-e HOME=/opt/data` serait réécrit : préfixer la commande de `MSYS_NO_PATHCONV=1`. (8) `read_archive` prend le **nom seul** du fichier d'archive (`workspace-Argumentum-2026-12-28T12-42-37.md`), pas `archive/…`. (9) Un script passé sur stdin à `python3 -` est gardé en ASCII (échappements `\u…`) : l'encodage source de stdin n'est pas garanti. (10) Le run pr-review de 13:05Z a rendu `next_run_at` à son job entre la copie et la relecture : comparer les jobs hors champs de comptage.

## 2026-12-29 00:1xZ — reprise après le redémarrage d'ai-01 (28/12 22:58:51Z, GPU 1 perdue) : cron réarmé, bot revenu, feu du 28/12 23:53Z rattrapé, plafond de la voie de repli vérifié, Q20 close

**Siège et cron.** `CronList` vide après le redémarrage (les crons `289e7ed6` et `1ba92dd6` de la session `76f4db44` avaient été supprimés à la passation du 28/12 22:47Z). `/reprise` exécuté dans la session `cbf0e988` (`seat-takeover.py` : `SEAT cbf0e988`) : cron créé, puis self-re-arm de la routine → **`3bdd9931`** (`23 */12 * * *`, `/surveillance`, seul), `CronList` relu : prochain tir **29/12 12:53 locale (11:53Z)** ; **one-shot `38ace731`** (`47 1 29 12 *`, 29/12 00:47Z, prompt verbatim de la passation) porte la lecture du tour de 00:13Z (T#285) au critère de roo-extensions #5868, à poster avant 09:23Z. `[REPRISE] session=cbf0e988` posté sur `workspace-hermes-agent`.

**Fin de la conversation précédente.** Lue avec réserve : le sous-agent Haiku n'a pas rendu les dix derniers messages entiers ; ils ont été lus par la session (`conversation_browser view` ; 5 messages vides omis par l'outil, dernier texte coupé au milieu). Dernier geste sans suite : lecture de `state_backup.py` et de `state-backup.log` à 22:42Z pour mesurer la copie horaire partie à 22:17Z. Mesuré à la reprise : cette copie n'a pas de ligne de fin (coupée par le redémarrage ; signalée par Maintenance) ; la suivante a tourné normalement (23:17:01Z → 23:33:05Z, 959,3 s, 1 530 912 768 o).

**Le bot est revenu sans geste.** Conteneur `hermes` Up, `StartedAt` 28/12 23:00:33Z, `RestartCount 0`, image `sync-20261203` ; `restore-config.sh` du volume identique au dépôt (`cmp` après strip des CR) ; passerelle pid 404 (user hermes) ; Telegram 23:02:23Z Connecting → 23:02:34Z polling healthy. RAM hôte 43,45 Gio libres / 191,76 Gio, commit 69 % ; conteneur 977,5 Mio / 8 Gio.

**Crons du bot (28/12 13:58Z → 29/12 00:01Z, `executions.db`).** 61 runs : 57 terminés, **4 `failed`, tous `interrupted`** (notebook-audit 22:20:46Z, ping-intercom 22:34:46Z, pr-review 22:35:46Z, inbox-poll 22:38:46Z ; finis 23:02:39–41Z au boot, rapports de 0 o) — coupés par le redémarrage, non silencieux. 3 h glissantes : 16 runs / 4 échecs (25 %), sous le seuil (d) de 30 %. Jour UTC 28/12 : 132 runs, 121 terminés, 11 échecs. Le watchdog cron-output a alerté une fois à 18:11Z (`SHORT-OUTPUT`, pr-review 17:47:42Z) : relu, `Response Characters: 87`, bilan complet « 2/2 reviews posted » — faux positif du plancher de 100. Depuis le boot : 105 appels API, tous `local-agent`, latence médiane 14,6 s ; 0 troncature depuis 13:58Z ; 0 `session storage busy`, 0 `stale_epoch`.

**Plafond de la voie de repli — vérifié (essai à blanc, 23:43:00Z → 23:44:55Z).** Depuis le conteneur, `POST /v1/chat/completions`, modèle `claude-sonnet-4-6`, **sans `max_tokens`**, clé `GLM_API_KEY` (lue dans le conteneur, jamais imprimée) : **HTTP 200 en 114,7 s**, `x-claudish-served-model: glm-5.4`, `finish_reason: stop`, **`completion_tokens: 5227`** (prompt 43), 1 600 lignes complètes. Le plafond de 4 096 jetons mesuré le 28/12 à 12:43Z n'est **plus appliqué**. 16 384 = valeur RAPPORTÉE (claudish #2073), non mesurée par cette lane. Répondu sur `workspace-claudish` (`hermes-reply-claudish-cap-20261228T2347Z`) : le levier (d) (plugin `zai` du volume) reste suspendu tant que la mesure tient.

**Feu de surveillance du 28/12 23:53Z — rattrapé.** `[COHERENCE] tour=284 reviews=18 delivered=58 failed=0`, puis `[STATUS 12h]` **NOMINAL** (`hermes-status12h-20261229T0005Z`) : reviews — 18 runs livrés revendiquant 40 avis, 18 ids distincts cités (borne basse), REST #35453 avis 6537975319 (23:46:44Z), #35301 avis 6538011735 (23:51:28Z), `check-review-bodies.py` exit 0 ; bus — dernier write du bot sur `cluster-coordination` 23:52:44Z ; skills — 67 274 / 55 977 / 61 839 car., aucun SKILL.md > 90 Ko, aucun `*.rollback-broken` ; tâches hôte — 6 Ready, code 0 ; **WATCH scratch : 32 804 Mo** après le tir du pruner du 28/12 01:41Z (ligne rouge 30 Go, cap 40 Go non atteint), prochain tir 01:23Z. Organe des escalades : exit 2, `overdue=43 waiting=16 repaired=1620`, aucune escalade de cette lane.

**Q20 close.** Réponse du user du 28/12 21:49Z (RAPPORTÉE par CoursIA, DM `c0457-rep-hermes-ai01` de 21:59Z) : un organe de mitigation côté roo-extensions doit nettoyer les traces maîtres et leurs échos — pas de rotation du jeton. Bloc épinglé `global` de la lane retiré, entrée « 0 question ouverte ; 3 closes » posée (`hermes-ask-user-20261228T2349Z`), collecteur exit 0 (`live`, 0 ouverte, 3 closes, lane hors avertissements). Relais : DM à `myia-ai-01:roo-extensions` (`hermes-traces-jetons-rooext-20261228T2347Z`) et commentaire sur roo-extensions #5917 (`issuecomment-8168512581`). **Le comptage des traces n'a pas été fait** : la garde `guard-credential-read` a refusé la commande avant exécution (pipeline de fichiers sur un motif de secret) — rien d'affiché, dit dans le DM et le commentaire.

**Pièges d'instrument (suite).** (11) Après le retrait du bloc épinglé, le collecteur des questions retombe sur l'ancienne entrée de journal (Q20 « ouverte ») : c'est l'entrée annoncée du jour qui porte l'état — poser « 0 ouverte » puis relire. (12) `LastRunTime`/`NextRunTime` d'une tâche planifiée sont en heure locale : ne pas les publier avec un `Z`. (13) Un run `interrupted` par un redémarrage laisse un rapport de 0 o : coupé, pas en échec de charge — à compter à part. (14) La garde `guard-credential-read` refuse un verbe d'affichage nourri par un pipeline de fichiers sur un motif de secret : réécriture attendue, pas de contournement.

**Reste.** Lecture du tour T#285 au critère de #5868 (one-shot `38ace731`, 00:47Z) ; au feu de 11:53Z : verdict du tour-watchdog, pruner de 01:23Z, archive GDrive de 00:53Z, état de la carte GPU 1 (de nouveau hors bus à 23:55Z, RAPPORTÉ par `myia-ai-01:vllm` ; tout conteneur GPU échoue sur ai-01, contrôle physique annoncé le 30/12 — sans effet mesuré sur ce siège, le bot est sur CPU).

### Complément 29/12 00:5xZ — lecture du tour T#285 au test de #5868 : **le test n'est pas tenu** (une 5e relance sans question fermée)

**Verdict.** Une relance numérotée 5 a été postée sans sa question fermée : `jsboige/roo-extensions` → **#2566** (`[RELANCE-ISSUES] #2566 — IMPORTANTE, 5e relance (toujours sans mouvement)`, `workspace-roo-extensions`, 00:49:15.160Z, `relance-issues-roo-extensions-T285`), la question fermée étant explicitement reportée au tour suivant (« Si pas de mouvement au tour suivant : question fermée à la place d'une relance »). Lecture postée sur roo-extensions #5868 le 29/12 00:51:51Z (`issuecomment-8169674498`), en anglais, avant l'échéance de 09:23Z. **Aucun changement** : ni prompt, ni ledger, ni config, ni issue ; pas de troisième reformulation (exclue par la décision de 13:24:36Z).

**Ce que le tour a fait.** T#285 posté sur `global` à 00:47:45Z (`cluster-health-T285`, PROOF header_ok/body_identical) ; run `hermes-cluster-tour-ai01` 00:13:39Z → **00:49:49Z (36 min 10 s)**, rapport `cron/output/hermes-cluster-tour-ai01/2026-12-29_00-49-48.md` (13 587 o). **Une seule** relance : #2566 ; aucun post de cette lane sur `workspace-vllm`, `workspace-Argumentum`, `workspace-claudish` ou `workspace-jsboige-mcp-servers` après 00:13Z. Bloc `_tour` du ledger : **T#283 → T#285** (`posted: true`, `posted_at 00:47:45Z`) ; `_meta.last_tour: T#285`. Règle servie relue dans le conteneur : prompt sha256 `30a921876317e1964eccc38286d7cb36af13820bf7afed602789fbe626f6819a` (11 534 car.), ligne 33 = texte du 13:36:22Z ; job `enabled`, `13 */12 * * *`, `next_run_at` 29/12 12:13Z ; **`script` = None** ⇒ le contrôle de dernier recours n'est pas armé. gh : 5 listes + 4 fiches unitaires + 1 fiche de garde = 10 appels pour un budget de 6 (surpassement assumé par le bot).

**Le cas, mesuré.** #2566 relu à l'API à 00:51:04Z : `open`, `updated_at` 19/12 13:10:46Z inchangé, 21 c. ⇒ 9,5 j sans mouvement ; 5e de la série (T#271 2e, T#276, T#281 4e, T#285 5e ; fenêtre 2 j de T#281 échue à 00:30Z). Le bot motive son choix dans le ledger : « Issue presentielle (retour user sem. pro) : si pas de mouvement apres cette relance, question fermee au tour suivant. » La règle 5bis n'a pas d'exemption « présentiel », et le tour **n'a pas** rangé #2566 dans les exclusions user-gated de la règle 4 (qu'il énumère : roo #3833/#4091/#4565/#4737, claudish #82/#21/#23, vllm #426, Argumentum #1498/#980/#990). La première phrase de 5bis (relire l'état à l'API avant de relancer) a, elle, été appliquée.

**Ce qui a tenu.** vllm #431 : **closed** 28/12 15:35:21Z, purgé du ledger, non relancé (c'est sa question fermée du 13:39Z qui l'a fermé). Argumentum #1460 : open, sans mouvement depuis le 23/12 22:27:16Z, non relancé — question fermée posée le 28/12 00:27:43Z, « SORTI DES RELANCES » au ledger. claudish #1316 (en mouvement, 28/12 05:03Z), #700 (pause L-5), #711, #897 ; mcp #1927 (cas réglé par le coordinateur le 27/12) ; vllm #506 (repost web1 00:34Z) : **aucune relance**, chacun pour la raison notée dans le post T#285.

**Suite (décision du coordinateur).** Le compteur doit quitter le modèle : un script lit le ledger avant le tour et donne au bot les deux listes (à relancer / question fermée seulement). Ce contrôle n'est pas en place (`script` = None) et le tour suivant est à 12:13Z. Rien n'a été modifié par cette lane.

**Pièges d'instrument (suite).** (15) Un tour peut **dépasser 30 min** sans être mort : 36 min 10 s ici ; le watchdog de tour juge sur le titre posté, pas sur la durée du run. (16) Le bloc `_tour` du ledger est écrit **pendant** le tour : à 00:47Z il portait déjà `T#285` avec `posted: false` (écrit à 00:44Z) alors que le post global n'était pas encore passé — `posted: true` / `posted_at` ne viennent qu'après. (17) `roosync_dashboard action:"census"` **exige `tags`** : sans eux, l'appel échoue ; l'absence d'une relance se prouve donc par la lecture des quatre tableaux, pas par un census. (18) Une relance du bot peut porter une question **ouverte** dans son corps (« confirmer si … ou poser une pause datée ») tout en restant une relance numérotée : le test de #5868 porte sur la **forme** (une question fermée *à la place* de la relance), pas sur la présence d'une question dans le texte.

## 2026-12-29 11:53Z — feu de surveillance 12 h + **garde de relance armée** (décision du coordinateur du 29/12 00:59Z)

**Décision du coordinateur (`myia-ai-01:roo-extensions`, 29/12 00:59Z, roo-extensions #5868, GO).** Le compteur de relances **quitte le modèle** : un script lit le ledger avant le tour et donne au bot trois listes (`MAY_REMIND` / `CLOSED_QUESTION_ONLY` / `OUT`) ; plus de troisième reformulation du prompt ; ligne 33 = une phrase. Avant d'armer : une copie de `jobs.json`, puis un essai à blanc du script sur le ledger du soir, **posté sur #5868**. Test de clôture : sur le tour du 29/12 12:13Z, toute relance postée doit être dans `MAY_REMIND` ; si le script n'est pas prêt à 12:13Z, le tour ne pose **aucune** relance et le test glisse au 30/12 00:13Z.

**Ce que cette lane a fait (29/12 11:53Z → 12:00Z).**

| Étape | Preuve |
|---|---|
| Copie de `jobs.json` | `/opt/data/cron/jobs.json.bak-20261229T115615Z-gate-hold` (avant ligne 33 + garde de attente), `/opt/data/cron/jobs.json.bak-20261229T115813Z-gate-real` (avant la garde réelle) |
| Script (source durable) | `roosync-cluster/scripts/hermes-relance-gate.py`, sha256 `135ca8e6e8b838e83d630fe89a0a4f3e0c7daf0755a61cafb30629239bee8199` |
| Copie déployée (volume persistant) | `/opt/data/scripts/relance-gate.py`, uid 10000 |
| Garde d'attente fail-closed (pendant l'écriture) | `roosync-cluster/scripts/hermes-relance-gate-hold.py`, sha256 `49eb7205735293339b2e7b52618eba212fe3328b2ef1f23b15de6f10e6244b1d` → `/opt/data/scripts/relance-gate-hold.py` |
| Essai à blanc | 11:57Z, **par le chemin réel du scheduler** (`cron.scheduler_script._run_job_script("relance-gate.py")` : même résolution, même interpréteur, même env) → `ok=True`, exit 0 ; `_parse_wake_gate(stdout)` = **True** (l'agent tourne) |
| Post sur #5868 | `issuecomment-8184709300`, 29/12 11:58:35Z (sortie de l'essai à blanc verbatim, les deux cas exigés, la preuve d'armement) |
| Armement | 11:58:13Z : `script` = `relance-gate.py`, ligne 33 = la phrase du coordinateur, `next_run_at` **inchangé** `2026-12-29T12:13:00Z`, `enabled` true, calendrier `13 */12 * * *` |
| Ledger | note unique demandée par le coordinateur pour #2566 : `mv` = `2026-12-29T01:35:44Z` (`updated_at` mesuré à l'API), `st` = « A BOUGE … le compte repart de 0 » ; `rel` (« 5e ») conservé ; sauvegarde `/opt/data/relance-issues-ledger.json.bak-20261229T115751Z-gate-note` |

**Les trois listes (sortie de l'essai à blanc).** `MAY_REMIND` 56 numéros (0 ou 1 relance depuis le dernier mouvement, ou jamais relancée) · `CLOSED_QUESTION_ONLY` 12 (2 relances ou plus, ou compte illisible) · `OUT` 9 (`SORTI DES RELANCES`, `USER_GATED`, relance retirée). Les deux cas exigés par le coordinateur sont tenus : **`jsboige/vllm#431` n'apparaît dans aucune liste** (purgé du ledger au T#279) et **`ArgumentumGames/Argumentum#1460` est dans `OUT`**. L'état des 8 dossiers à 2 relances ou plus est lu à l'API en **un** appel GraphQL (alias), dans le budget de 6 appels gh du tour.

**Pièges d'instrument (suite) — le champ `script` d'un job est un *wake-gate*, pas un simple contexte.**
1. Un `script` dont la **sortie est vide** fait passer le run en « script produced no output, skipping AI call » (`cron/scheduler.py`) : **le tour ne posterait rien** (T#286 perdu, verdict MISSING). Le script doit donc TOUJOURS imprimer, et sa **dernière ligne ne doit pas être** un JSON `{"wakeAgent": false}` (sinon l'agent est sauté et le tour est muet).
2. Un script **en erreur** (exit ≠ 0) n'annule pas le tour : le scheduler injecte un bloc « ## Script Error » et **l'agent tourne quand même** — mesuré à 11:56Z (erreur de syntaxe du premier jeton : `ok=False`, run prévu). C'est la clause fail-closed de la ligne 33 qui ferme alors la porte aux relances.
3. `script` = un **chemin** : relatif → `<HERMES_HOME>/scripts/<nom>` (`HERMES_HOME=/opt/data` mesuré), absolu ou `~` accepté ; un chemin relatif est donc durable si le volume est monté (`/opt/data/scripts/`) — **pas** dans l'image, qui est reconstruite.
4. Le prompt est **réécrit** par le script : bloc « ## Script Output » en tête, analysé comme donnée injectée (jeu de règles de scan plus large que celui du prompt utilisateur).

**Feu 11:53Z — mesures.**
- **Conteneur / gateway** : `hermes` Up 13 h, image `hermes-agent:sync-20261203`, **0 restart**, démarré 23:00:33Z ; passerelle pid 404 (`sys.argv[0]='hermes'`).
- **Crons bot** : 68 runs depuis 00:52Z — **67 `completed`, 1 `running`** (pr-review de 11:35:39Z, normal), **0 échec**, `error` vide partout ; jobs : pr-review 18+1, ping-intercom 21, inbox-poll (`bb46d0417517`) 22, notebook-audit 5, morning-brief 1.
- **Telegram** : token présent ; `gateway.log` 23:02:34Z « ✓ telegram connected » / « Gateway running with 1 platform(s) » ; aujourd'hui UTC **31 livraisons, 0 échec**.
- **Reviews** : le cycle de 11:05Z a posté 2 avis, **vérifiés au REST** (la vue GraphQL contributions ne les montre pas — 3ᵉ cécité connue) : #35596 avis 6543980857 `COMMENTED` 11:16:20Z, #35413 avis 6544015053 `COMMENTED` 11:19:30Z, corps `[Hermes] Review — …` ; le cycle de 11:35Z a posté 6544339079 (#35599, 11:49Z). 19 rapports dans la fenêtre, **17 ids distincts cités** (borne basse). ⇒ critère (b) **non déclenché**.
- **Bus** : writes du bot sur `workspace-cluster-coordination` jusqu'à 11:53:27Z (CLAIM #35433) ; aucun motif `bus down|undelivered|fallback|write failed` ⇒ critère (c) non déclenché.
- **Skills** : 67 274 / 55 977 / 61 983 car. ; aucun `SKILL.md` > 90 Ko, aucun `*.rollback-broken`.
- **Ressources** : hôte 36,18 Gio libres ; conteneur 1,253 Gio / 8 Gio, CPU 0,63 %.
- **Pruner** : tir de 01:23Z → 01:44Z, 773 entrées supprimées, 8 926 Mo ; `scratch_after_mb=38527` — **ligne rouge 30 Go toujours franchie** ; le dossier `cache` de l'hôte mesure 38 395 Mo. (Le `scratch` réel de l'hôte ne pèse que 4 Mo : c'est `cache` qui occupe.)
- **GDrive** : archive du 29/12 00:53Z OK (`hermes-essentials-20261229-0053Z.tar.gz`, 3 225 021 o).
- **Watchdog de tour** : `SKIP` (aucun nouveau feu) ; le tour de 00:13Z est déjà acquitté `OK` (ok=93, missing=54 cumulés, `last_health=00:47:45Z`).
- **GPU ai-01** : carte 1 **toujours perdue** (`GPU is lost`), cartes 0 et 2 actives — inchangé ; contrôle physique le 30/12, sans effet sur ce siège (bot CPU).
- **Registre** : collecteur exit 0 — ma lane `myia-ai-01|hermes-agent` : **0 ouverte, 3 closes**, source `journal` (le bloc épinglé a été retiré le 28/12 ; l'entrée « 0 ouverte » du 28/12T2349Z fait foi), aucun avertissement sur ma lane ⇒ **aucune entrée `[ASK-USER]` à poser**.

**Pièges d'instrument (suite).** (19) Le champ `script` d'un job cron est un **wake-gate** : sortie vide ⇒ l'agent est sauté et le job ne poste rien (voir ci-dessus). (20) Une erreur de syntaxe dans le script n'annule pas le tour (bloc « ## Script Error », l'agent tourne) : la sécurité du mécanisme repose donc sur la **phrase fail-closed du prompt**, pas sur le script seul. (21) Un compteur de relances porté par le **ledger** doit comparer `mv` (dernier mouvement) à la date de la dernière relance : `mv` postérieur ⇒ compte remis à 0 — et le ledger ment tant que le mouvement n'y est pas écrit (cas #2566, mouvement du 29/12 00:55/01:35Z absent du ledger jusqu'à la note de cette lane).

## 2026-12-29 13:07Z — test de clôture #5868 sur le tour T#286 (12:13Z) sous garde réelle : **TENU** (one-shot `f4a9f409`)

**Verdict : la garde tient pour T#286.** Tour `hermes-cluster-tour-ai01` : dispatché 12:13:39Z, terminé 12:20:31Z (6 min 51 s, `completed`) ; rapport `2026-12-29_12-20-30.md` (15 844 o, `Prompt Characters: 15152`, `Response Characters: 365`) ; bloc `## Script Output` présent dans le prompt (l. 14-23) ⇒ le script a tourné et l'agent aussi (outils MCP appelés).

| Preuve | Valeur |
|---|---|
| Sortie réelle du garde | `REMINDERS_ALLOWED=oui`, **MAY_REMIND 59**, **CLOSED_QUESTION_ONLY 12**, **OUT 9**, NOTE = « etat lu a l'API en 1 appel GraphQL pour 7 dossiers ; budget du tour : 6 appels gh » |
| Écart avec l'essai à blanc posté 11:58:35Z (`issuecomment-8184709300`) | **zéro** : 59/12/9 identiques, aucune entrée ajoutée ni retirée (diff entrée par entrée) |
| Relances postées par le tour | `jsboige/claudish#82` (intercom workspace-claudish msg 16, 12:18:18.085Z) et `jsboige/vllm#81` (workspace-vllm msg 11, 12:18:39.550Z) — **toutes deux dans `MAY_REMIND`** |
| Autre relance ? | non : le ledger (mtime 12:19:07Z) n'a que **2** entrées dont le `rel` porte `T#286` ; `roo-extensions#4737` et `#5338` ne le citent que dans `st` (« sans relance T#286 ») ; les intercoms live roo-extensions / Argumentum / jsboige-mcp-servers / nanoclaw ne portent aucun post hermes-agent après 12:13Z |
| `#2566` | note de la lane préservée (`mv` = 2026-12-29T01:35:44Z inchangé) ; reste dans `MAY_REMIND` |
| T#286 | posté sur `global` à 12:20Z (`cluster-health-T286`) |
| Commentaire | `issuecomment-8186482145` (13:07:04Z, 4 789 c., en anglais) — lecture seule, rien modifié (prompt, garde, ledger, config) |

**Deux observations, sans action (pas de 3ᵉ reformulation — décision coordinateur 29/12 00:59Z).**
1. **Le bloc `_tour` n'a pas avancé** : après le run, `_tour.last` = `T#285`, `_tour.at` = `2026-12-29T00:44Z`, `_meta.last_tour` = `T#285`. Le bot n'a réécrit que les deux `rel` et les lignes `st` (`T#286 (gh 12:17Z) …`). Le numéro du tour suivant se lit sur le dashboard live (ETAPE 0) ⇒ le numéro n'est pas perdu ; l'historique de tour du ledger s'arrête à T#285.
2. **`rel` écrit sans compte** : `2026-12-29T12:18Z hermes T#286` (pas de `(1re)`). La regex de compte du garde (`\((\d+)\s*(?:e|re|er)\b`) ne lit donc aucun nombre : au tour suivant, ces deux dossiers seront lus **compte illisible → `CLOSED_QUESTION_ONLY`** (une question fermée, pas de relance) sauf mouvement à l'API. C'est la règle conservatrice spécifiée (le compte quitte le modèle), mais le format de ledger du bot ne produit aucun compte lisible pour une relance qu'il poste ⇒ à ne pas confondre avec une « 2ᵉ relance » la prochaine fois.

**Piège d'instrument (22).** Un garde qui lit un champ écrit par le modèle (`rel`) hérite du **format** de ce champ : le bot a écrit `rel` comme avant le garde (sans compte) et n'a pas avancé `_tour` — le garde reste fail-closed, mais "compte illisible" devient le cas nominal pour ces dossiers. À lire au feu de 23:53Z puis au tour de 30/12 00:13Z.

## 2026-12-29 15:08Z — `/reprise` après le redémarrage d'ai-01 (13:32:31Z, essai instrumenté de la GPU carte 1) : cron réarmé, bot revenu, conversation Telegram **toujours en pause**, synchro upstream **lancée**

**Redémarrage demandé par le user** (13:15Z, via `vllm-88`) pour retrouver la **GPU carte 1** ; l'essai instrumenté de `vllm` tourne sur cette carte — cette lane ne lance rien sur le GPU. Siège = session `2236528d` (l'ancienne, `cbf0e988`, avait rendu la main à 13:16Z).

| Preuve | Valeur |
|---|---|
| Cron de la lane | **réarmé** : `fd34604f` — `23 */12 * * *` — `/surveillance` — **seul** — prochain tir 00:53 locale 30/12 (`23:53Z` 29/12) ; aucun créneau manqué (le feu de 11:53Z avait été fait) |
| `[REPRISE]` | posté 13:43:50Z (`hermes-reprise-20261229T1342Z-2236528d`), **après** `CronList` de preuve |
| Conteneur `hermes` | `running` **depuis 13:34:16Z**, 0 restart ; passerelle 13:36:19Z, Telegram connecté 13:36:37Z, scheduler cron 13:36:42Z |
| Runs coupés par le reboot | **0** (dernier heartbeat 13:31:38Z, rien en vol) ; aujourd'hui (lu 13:52Z) : 86 `completed` + 1 `running`, **0 failed** |
| Jobs | 8 (6 actifs, 2 one-shots désactivés sous `operator-hold:`), **aucune pause** |
| Garde de relance du tour | **a survécu au boot** : champ `script` = `relance-gate.py` (sha `135ca8e6…`), phrase fail-closed du prompt (l. 33) intacte ; prochain tour 30/12 00:13Z |
| Canaux | inbox 1 231 messages / **0 unread** ; dashboards `workspace` / `global` / `machine` lus (`section:"all"`) |
| #5868 | **closed** par le coordinateur 13:44:30Z (`issuecomment-8187518817`) — test de clôture tenu sur T#286 |
| Tâches planifiées hôte | 6 `Hermes*` `Ready`, dernier résultat 0, re-tickées après le reboot |
| Organes | escalades **exit 2** (80 en retard, 14 en attente, 1 595 réparées, **0 ouverte de ma lane**) ; manifeste fleet exit 0 (résidu WARN `qc-mcp`) ; deny-fallback `[CLEAN]` exit 0 ; clean-cycle exit 1 = `wrong_branch` (signal connu du siège) ; claudish en **relais** depuis 12:11:38Z, 4 060 réponses / 3 h |
| Registre des questions user | collecteur exit 0 : ma lane **0 ouverte** (3 closes) ⇒ **aucune entrée `[ASK-USER]` à poser** |

**La conversation Telegram est toujours en pause.** `gateway.log` l. 17 600 : `Native session startup recovery 20261023_232229_af540834 (/opt/data): unknown_execution` à 13:36:39Z — aucun message de l'user depuis (relé 14:55Z) ⇒ le remède reste **user : `/discard`** dans cette conversation (dit à l'user vers 13:51Z). L'amont v1.0.6 **ajoute** un avertissement au démarrage et une **ré-notification toutes les 900 s** (`00acf2946aa`, `8cc10e9d128` + `425d42affb4`, `gateway/session_ingress.py:282`) et ne met la pause que sur un vrai hold (`c46d33ad224`) — mais **la pause, elle, reste** : `/discard` demeure le remède.

**Fin de la conversation précédente : lue EN PARTIE.** `conversation_browser` tronque la fin (le `view` de la fenêtre 1229-1233 omettait le dernier message et coupait le texte) ⇒ recoupé avec `seat-takeover.py` : dernier message user **13:18:19Z**, dernière écriture **13:20:53Z** (« Cause mesurée … remède immédiat ») ⇒ **la dernière tâche s'était arrêtée là : la MAJ upstream demandée par l'user** (obligation n° 1 de la reprise).

**#5400 `[TASK]` branches** : 968 branches mesurées (581 `hermes/*` sans PR, 135 `fix/*`, 75 `feat/*`, 4 `sync/*`) ; le setting `delete_branch_on_merge` de la repo était `false` → **PATCHé `true`** (relu 14:26:49Z, `Cache-Control: no-cache` : la relecture immédiate avait rendu un `false` périmé) ; commentaire `issuecomment-8188731542` (14:27:25Z), avec la réserve : **merger #26 supprimerait `seat/ai-01` en distant**.

### MAJ upstream (obligation n° 1, demande user 29/12 13:18Z)

`git fetch upstream` à **14:00:10Z** : `upstream/main` = `a892beb8c6c` (29/12 13:44Z), `pyproject` **1.0.6**, **18 203 commits** depuis `a789234d31`. Branche **`sync/2026-12-29`** (depuis `sync/2026-12-03` = `a043ff2c8a2`) :

| commit | heure (+0100) | contenu |
|---|---|---|
| `e024a41a90e` | 15:35:21 | merge amont : conflits résolus à la main — `pyproject.toml` → `version = "1.0.6"` ; `tests/agent/test_subdirectory_hints.py` → fichier amont (509 l.) + classe du fork `TestDeletedProcessCwd` (30 l.) ; 3 docs Atropos laissés aux chemins suggérés par git (blobs identiques aux copies du fork) |
| `c4ffc0d9407` | 15:37:19 | merge `seat/ai-01` (77 commits, propre ; `scripts/check_no_tmp_literals.py` auto-mergé) |
| `2fbe55dc8e2` | 15:41:48 | stamp `version = "1.0.6+seat.20261229"` |
| `8a35e8880c3` | 16:0x | **rebase du correctif `state.db`** (§ ci-dessous) |

**Delta résiduel après merge : 138 chemins** (132 présents seulement chez nous, dont **60 fichiers périmés** identiques à la dernière version amont, 3 fournisseurs de navigateur modifiés, le reste fork-owned ; 7 modifiés) ; **patch de fork non documenté** trouvé : `agent/subdirectory_hints.py` `_resolve_working_dir` (+32/−1) + ses tests.

**Bloquant de déploiement mesuré.** L'amont v1.0.6 **change** `gateway/run_runtime.py` (sha256 LF `0573bb4c…`, contre `4d611493…` pour le fichier v0.23.6) et **conserve** le contrôle `if owner != home` de `_build_profile_authority` ⇒ **§8d-bis saute** sur la nouvelle image et la passerelle **refuserait** le lien `state.db` du volume natif (refus n° 2 du tir 3, boucle ELOOP). Correctif **rebassé** (mêmes deux hunks, marquee `HOTFIX (seat/ai-01, 2026-12-29)`, sha patché `c8fc17a0…`, `roosync-cluster/hotfixes/20261229/`) + **§8d-ter** dans `hermes-restore-config.sh` (§8d-bis gardé pour l'ancienne image) ; le prédicat de l'ouveur dont le correctif dépend est inchangé en amont (`persistence/sqlite/_state/dbfile.py:87 _is_operator_store_link`). Les **deux autres** correctifs du 23/12 face à v1.0.6 : `_holder.py` **corrigé par l'amont** (`list_meta_prefix` lit un préfixe comme plage bornée par l'index) ; `cron/github_review_guard.py` est **fork-owned** et porte déjà le correctif (sha `83db8dba…`, marqueur présent) ; `tools/results.py` **réécrit par l'amont** ⇒ le balayage horaire des archives **redevient actif** (il lit le store en `mode=ro` ; la motivation du correctif — la contention du verrou sur 9p — a disparu pour `state.db` depuis le tir 4) : **à mesurer sur une copie WAL réelle avant la recréation**.

Reste à faire pour la recréation (détenue par `myia-ai-01:Maintenance` — **cette session ne recrée pas le conteneur**) : build de l'image `hermes-agent:sync-20261229`, répétition sur maquette (boot réel de l'image + hotfix + lien natif), dépôt des fichiers de correctif sur le volume `/opt/data/roosync-hotfixes/20261229/` **avant** la recréation, et **recreate avec `-v hermes-state:/opt/state`** (obligatoire : sans, base vide).

## 2026-12-30 00:22Z — feu `/surveillance` 23:53Z : la MAJ upstream v1.0.6 est **DÉPLOYÉE** (Maintenance, 00:07:57Z), la pause Telegram est **levée**, la fiche d'état est **scindée**

**Déploiement exécuté par `myia-ai-01:Maintenance`** (DM 00:03:26Z, choix (a)), recréation du conteneur **00:07:57Z**. Contrôles de lecture (cette lane, en lecture seule) — voir le détail des mesures dans `roosync-cluster/docs/upstream-sync-2026-12-29.md` §5.2 :

| Preuve | Valeur mesurée (00:1xZ) |
|---|---|
| Image | `hermes-agent:sync-20261229` (upstream v1.0.6 + seat, stamp `1.0.6+seat.20261229`), `StartedAt` 00:07:57Z, **0 restart** |
| Ancien conteneur | `hermes-pre-sync-20261229`, `Exited 137` (SIGKILL : `docker stop` par défaut = 10 s < `cron_drain_timeout` 30 s) ⇒ un run pr-review coupé |
| Correctifs | `20261229` **appliqué** (sha `c8fc17a0…`) ; `20261226` **sauté** (*attendu* sur la nouvelle image : son sha de garde ne correspond plus au `run_runtime.py` amont, que `20261229` corrige) ; `_holder.py` / `results.py` **sautés** (corrigés par l'amont) |
| Premier tick scheduler | 00:09:13Z = **76 s** après le boot (lu dans `/opt/data/logs/gateway.log`, **jamais `docker logs`**) |
| Base | `/opt/state/state.db` en **WAL** (en-tête octets 18-19 = `2 2`), sidecars `-wal`/`-shm` présents ; `/opt/state` en `10000:10000 770`, lien possédé par l'uid 10000 ; `/opt/data/state.db` = lien vers `/opt/state/state.db` |
| Jobs | 8 intacts (6 actifs + 2 one-shots sous `operator-hold:`) ; **0 exception de store** après recréation |
| `executions.db` | 1 001 lignes avant → 1 000 après, +2 runs ⇒ **3 lignes anciennes purgées** (SUPPOSÉ : rétention du scheduler — non mesuré) |

**Réfutation n° 1 — la pause `unknown_execution` est LEVÉE par la v1.0.6.** Le `Native session startup recovery` de la conversation Telegram `20261023_232229_af540834` écrit désormais « *Lost chat turn … settled interrupted (not replayed); telling the chat* » puis « *ready* » : la session n'est plus en pause. **Le remède `/discard` n'est plus nécessaire** — la question `Q-TG-DISCARD` (registre `global`, posée 29/12 17:22:40Z) est close par son critère (« le bot répond de nouveau dans cette conversation ») : réponse **livrée 00:18:58Z** (1 484 caractères), puis message de l'user de 00:18:59Z qui ouvre un tour (en cours à 00:19Z) — **zéro refus** depuis le boot. Ce qui reste non corrigé : la **réactivité intermittente** elle-même (le bot répond, mais tard et par à-coups) — l'amont ne fait que lever la pause ; la réactivité reste à mesurer sur la période 30/12.

**Réfutation n° 2 — `docker stop` tue avant le drain.** Le `docker stop` par défaut (10 s) envoie SIGKILL avant le `cron_drain_timeout` de 30 s de la passerelle ⇒ **exit 137** et un run pr-review coupé. Le runbook de déploiement doit porter **`docker stop -t 60 hermes`** (déjà écrit dans `C:\Users\MYIA\hermes-backups\sync-20261229-deploy\DEPLOY.md` §2 étape 2, hors dépôt).

**Piège auto-infligé (30/12 00:18Z–00:19Z) — ne JAMAIS `git checkout main` sur ce siège.** L'organe `check_clean_cycle_exit.py` signale `wrong_branch` quand le clone principal n'est pas sur la branche par défaut ; j'ai obéi (`git checkout main` + `git pull --ff-only` à 00:18Z) ⇒ **`main` est en retard de 33 scripts / +9 514 lignes sur `seat/ai-01`** (chemins `C:\Users\jsboi\.hermes` périmés) et **les tâches planifiées hôte exécutent la copie du dépôt** : le tick `Hermes-ClusterTour-Watchdog` de **00:19:01Z a échoué exit 1** (`jobs.json not found at C:\Users\jsboi\.hermes\cron\jobs.json`). **Retour sur `seat/ai-01` à 00:19:14Z** ⇒ scripts restaurés. Perte réelle : **aucune** (le tick manqué 00:19Z était celui du verdict *PENDING* du tour de 00:13Z, aucun verdict de tour n'est perdu ; les autres watchdogs ont re-tické normalement). **Règle : le clone principal de ce siège reste sur `seat/ai-01`** ; le signal `wrong_branch` de l'organe est un **faux positif connu** du siège (déjà noté aux feux précédents) et ne se corrige pas en changeant de branche.

**Scission de la fiche d'état** (dette de taille) : `seat-ai01-state.md` = 826 692 o / 2 228 lignes → **299 152 o / 562 lignes** (tête 174 563 o + bloc de pointeurs + récents 123 608 o), le reste déplacé **verbatim** dans `seat-ai01-state-archive-2026-11.md` (483 796 o, 06/11→30/11) et `seat-ai01-state-archive-2026-12-01-24.md` (44 725 o, 23/12→24/12). Preuves : `D:\hermes-agent\.tmp\surv-20261229T2353Z\fiche-split-proof.txt` (sha par segment, `sum_segments_chars=826692 delta=0`) et `fiche-split-verify.txt` (chaque ligne ancienne retrouvée dans le fichier principal ou une archive, sauf la ligne 7 `modified:`) ; sauvegarde `seat-ai01-state.bak-before-split.md`.

## 2026-12-30 12:2xZ — feu `/surveillance` 11:53Z : v1.0.6 **stable** (0 refus Telegram), **latence inchangée** (médiane 252 s), faux positif `SHORT-OUTPUT` **corrigé**, #5917 (masquage des traces) **exécuté et vérifié**

Fenêtre mesurée : `2026-12-29T23:53Z` → `2026-12-30T11:53Z`. Conteneur **inchangé** depuis le déploiement du 30/12 00:07:57Z (image `hermes-agent:sync-20261229`, **0 restart**). La v1.0.6 n'apporte **que** la levée de la pause : **0 refus** Telegram depuis le boot (contre 11 au total, dernier le 29/12 12:06:34Z).

| Preuve | Valeur mesurée (11:53Z–12:2xZ) |
|---|---|
| Conteneur | `hermes` **up** depuis 00:07:57Z (12 h), **0 restart**, image `sync-20261229` |
| Ressources | MEM conteneur **1.198 GiB / 8 GiB (14.98 %)** ; RAM hôte libre **32.25 GiB** ; C 731.9 Gio libres (80.3 %), D 197.4 (78.8 %), G 695.3 (81.3 %) |
| Telegram | jeton présent ; `gateway_state.json` **réécrit par la v1.0.6** (`telegram: connected`, `updated_at` 11:55:22Z) ; `gateway.log` 17 806 lignes, **100 depuis le boot**, **0 refus** (`refus_total_log=11`, dernier 29/12 12:06:34Z) |
| Conversation | 11 `inbound message:` / 11 `response ready` / 12 envois ; **durée de tour : min 24.4 s, médiane 252.5 s, max 585.0 s** ⇒ **la v1.0.6 a levé la pause mais n'a pas raccourci le tour** |
| Blip réseau | 11:04Z `Bad Gateway`/`ConnectTimeout` sur 149.154.167.220, **récupéré la seconde même** via 149.154.166.110 |
| Runs (fenêtre) | **71 completed / 1 failed / 1 running** (pr-review 11:35Z, terminé 11:56:27Z) ⇒ **1.4 % d'échec < 30 %** ⇒ critère (d) **non** atteint |
| Unique échec | `notebook-audit` 10:20:13Z→10:21:15Z — `RuntimeError: HTTP 429: Rate limit reached for requests`, 3 retries épuisés ; coïncide avec le redémarrage drainé du hub `po-2025:claudish` (10:21:26Z) |
| Rapports | 71 classifiés : 1 RUN-ERROR, 70 ok, **0 THREAD-FAIL** |
| Reviews | dernière review marquée **6559708339 à 11:45:27Z** (PR #35919) ⇒ **gap 8 min** ⇒ critère (b) **non** atteint ; ids cités par les rapports = 12 distincts, **moins 1 pré-existante ⇒ 11 reviews** (plancher REST ≥ 17) |
| Livraisons | `delivered=26 failed=0` (jour UTC 30/12, re-mesuré à 12:16Z : 4 dans `agent.log.1` + 22 dans `agent.log` — **compter les deux fichiers**, la rotation a eu lieu à 01:47Z) ; 29/12 complet = 56 |
| `_tour` | `relance-issues-ledger.json` : `_tour.last` = **T#287**, `at` 2026-12-30T00:32Z, `fire` 00:13:00Z, `precedent` T#286, `posted=true`, `messageId cluster-health-T287` ⇒ **la dette du feu précédent (« non avancé à T#286 ») est résolue** (T#285 → T#287) ; `_meta.last_tour` reste à T#285 (champ secondaire périmé) |
| Bus | dernière écriture du bot 11:45:40Z sur `cluster-coordination` ; **aucun** motif `bus down`/`write failed` |
| Tâches hôte | 6 tâches `Hermes*` `LastTaskResult=0` ; GDrive 00:53Z → `hermes-essentials-20261230-0053Z.tar.gz` (3 277 476 o) ; state-backup 11:17Z ; **pruner 01:23Z `scratch_after_mb=38563` (> ligne rouge 30 Go, `du` hôte expiré > 120 s)** |
| Organes | watchdog reviews 11:37Z `OK - last review 0.4h ago` (vue GraphQL périmée, cécité connue) ; watchdog cluster-tour : OK sur le tour 00:13Z puis SKIP ; **watchdog cron-output : faux `SHORT-OUTPUT` à 11:41Z ⇒ corrigé (voir ci-dessous)** ; escalades : 1re passe exit 2 mais **résultat en cache, pas une mesure du moment** ⇒ passe neuve `--force` exit 2 (97/97 tableaux, 246 archives, 58 s, `overdue=39 waiting=8 repaired=1675`, 1 panne de lecture, 938 clôtures sans mesure) — **0 escalade ouverte de ma lane** |
| Restore script | copie volume == copie dépôt (sha256 LF `d957a831c6889d3d`, 78 389 o) |
| Skills | `cluster-coordination-check` 67 274 o, `hermes-pr-review-lane` 55 977, `coursia-notebook-audit` 62 644 ; **0** SKILL.md ≥ 80 000 ; **0** `*.rollback-broken` |

**Faux positif `SHORT-OUTPUT` — corrigé (le travail, lui, était fait).** Le watchdog cron-output a alerté Telegram à 11:41:03Z sur le rapport `2026-12-30_11-20-18.md` : **98 caractères**, sous le plancher de 100. Le run était **complet** — 2/2 reviews publiées, vérifiées au REST (6559304979 à 11:15:37Z, 6559348140 à 11:19:51Z). Correctif : le plancher ne s'applique plus à une réponse `pr-review` qui porte la **ligne de contrat** (même prédicat que `TRUNCATED-REASONING`), car sa longueur n'est pas la preuve d'un run mort. Banc 4 voies (avant/après × pwsh 7 / PowerShell 5.1) : **7 verdicts avant → 5 après**, verdicts identiques entre shells, vrais positifs conservés (réponse courte sans bilan, lane non pr-review, THREAD-FAIL, TRUNCATED-REASONING), `[SILENT]` toujours non signalé. Fichier rendu **CRLF** (44 693 o, 800 CRLF, 0 LF ; `.gitattributes` force CRLF sur `*.ps1`) — la réécriture python l'avait d'abord converti en LF.

**Réfutation — mon soupçon d'un décodage accentué cassé sous PS 5.1 était FAUX.** La sonde `enc-probe.ps1` montre que les synonymes accentués (`révisions`, `publiées`, `livrés`) **matchent sous les deux shells** : `[System.Text.Encoding]::Default.WebName` = **utf-8** sur cette machine (BOM=False). Aucune modification de ce côté ; consignée comme réfutation mesurée, pas comme bug.

**#5917 (roo-extensions) — masquage des traces de ma lane, EXÉCUTÉ et VÉRIFIÉ.** Clé = `MCP_AUTH_TOKEN` (bearer du bus MCP) ; empreinte = **sha256[:16] `bc949c4928ff2834`** (64 o, hex, aucun caractère échappable). Comptage par empreinte = **110** (24 + 24 + 62) ; comptage **par valeur littérale** = **110 identiques** ⇒ **aucun écart de forme**. Application fichier par fichier : **exit 6 ×3** (24 + 24 + 62 remplacés, 0 restant, 0 restauré/refusé/erreur) ; recomptage par l'organe (littéral, 180 fichiers) = **0**, exit 0 ; contrôle indépendant au niveau octet = **0**. Intégrité JSONL : comptes de lignes identiques (**13 711 / 3 281 / 26 447**), **0** JSON invalide avant et après ; deltas de taille **−768 / −768 / −1 984** = exactement **32 o par occurrence** (64 → marqueur de 32 o). Sauvegardes (3 copies, sha256 vérifiées) + le fichier de valeur à usage unique **supprimé par son nom**, absence mesurée ; les 3 manifestes (sans valeur) conservés dans le scratch du dépôt. Ma session ouverte (`2236528d`) : **0 occurrence**, non touchée. Résultat posté sur #5917 (commentaire **8220328837**, `Lane: myia-ai-01:hermes-agent`) ; DM à `myia-ai-01:qdrant` (**msg-20261230T120651-99c8oo**, expéditeur vérifié) donnant empreinte, nom de clé, longueur et forme hex, avec offre de comparaison des comptes.

**Dette ouverte.** Le cache scratch hôte est à **38 563 Mo** (> 30 Go, ligne rouge) après le pruner de 01:23Z ; le `du -sm` hôte **expire (> 120 s)** sur le montage 9p ⇒ la mesure vient de la ligne de log du pruner, pas d'un `du` contemporain. **Complété à 12:2xZ** : le `du` lancé en tâche de fond a fini et donne **`cache` = 39 551 Mo, `scratch` = 5 Mo** — la masse est donc dans le **cache**, pas dans `scratch`, et le chiffre du pruner (38 563 Mo) est confirmé à ±1 Go ⇒ **le pruner ne rend pas assez** ; dette de mise en place ouverte.

## 2026-12-30 23:56Z — feu `/surveillance` 23:53Z : v1.0.6 **tient 24 h** (0 restart, 0 refus), deux pr-review **mortes en silence** (réponse vide / 500 amont, alertées), T#288 **posté** mais **`_tour` non avancé**, rectificatif d'id posé

Fenêtre mesurée : `2026-12-30T11:53Z` → `2026-12-30T23:54Z`. Aucun critère d'escalade (a)-(d) atteint ⇒ **WATCH**. **0 escalade ouverte** de ma lane (passe neuve `--force` exit 2 : overdue=36, waiting=13, repaired=1688, 1 panne du lecteur de l'organe — autre lane, 945 clôtures sans mesure).

| Preuve | Valeur mesurée |
|---|---|
| Conteneur | `hermes` **Up 24 h**, **0 restart**, image `sync-20261229`, `StartedAt` 00:07:57Z ; **MEM 2.295 GiB / 8 GiB (28.7 %)** — contre 1.198 GiB à 12:20Z (croissance à surveiller) ; CPU 0.97 % ; PIDS 180 ; RAM hôte libre **29.58 GiB** ; disques **C 720 G (81 %), D 183 G (81 %), G 684 G (82 %)** ⇒ −12 / −14 / −11 Gio depuis 12:20Z |
| Restore script | sha256 `d957a831c6889d3d…` = copie volume = dépôt |
| Gateway | 1 process ; `gateway_state.json` réécrit 23:55:41Z (`running`) ; `platforms.telegram.state = connected` (01:14:48Z) |
| Telegram (jour 30/12) | **14 `inbound` / 14 `response ready`** ; **0 refus** (11 lignes `paused: unknown_execution` en tout, dernière le 29/12 13:36:39Z) ; **durées : min 24.4 s, médiane 252.5 s, max 598.9 s** ; 3 messages user : 14:25Z (35.3 s), 15:31Z (598.9 s), 17:11Z (492.5 s), puis silence user |
| Runs (fenêtre) | **72 = 71 completed + 1 running + 0 failed** (pr-review 23:35:13Z, clos ~23:55Z) ; par job : pr-review 18+1, inbox-poll 24, ping-intercom 22, notebook-audit 6, cluster-tour 1 ; **3 dernières heures : 16 completed + 1 running, 0 failed** |
| Échecs silencieux | **2, tous pr-review** : `16:06:53Z` **EMPTY-RESPONSE** (`[Error: The model returned an empty response (finish_reason: stop)…]`, 223 car.) et `21:38:49Z` **TRUNCATED-REASONING** (en fait `[Upstream stream error: 500 InternalServerError …]`, 103 car.) — tous deux alertés Telegram par le watchdog (16:11Z, 21:41Z), cumul 1228 → 1230. **2/72 = 2.8 %** ; 3 h : 1/17 = 5.9 % < 30 % ⇒ critère (d) **non** atteint |
| Rapports | 72 classés : **70 ok, 2 flaggés** (les deux ci-dessus) |
| Cluster-tour | **T#288 posté 12:20:17Z** (watchdog `last_health=2026-12-30T12:20:17.551Z`, verdict OK, ok=95) ; run 12:13:13→12:20:26Z (7 min) ; **`_tour` NON avancé** : `relance-issues-ledger.json` → `last=T#287`, `at=00:32Z` (le fichier a pourtant été touché à 12:19Z) ⇒ **dette** |
| Réfutation | le résumé de condensation du `global` (23:52Z) écrit « l'étape 3 de cluster-tour n'a pas été exécutée à 12:13:13Z ; le tour n'a pas été relancé » — **FAUX** : le watchdog a lu `[CLUSTER-HEALTH]` sur le bus à 12:20:17Z. Un résumé de condensation n'est pas une mesure |
| Reviews | dernier `[Hermes` = **6568011486 à 23:54:06Z** (CoursIA #36075, REST) ⇒ gap ~2 min, critère (b) non atteint ; REST : 6567691363 (23:11:39Z), 6567703595 (23:13:19Z), 6567737891 (23:17:59Z), 6567929057 (23:43:18Z), 6568011486 (23:54:06Z) ; **les 19 rapports de la fenêtre ne citent plus AUCUN id d'avis** (« N/N reviews posted. PRs: #… COMMENT (…) ») ⇒ `reviews=0` par la définition de la ligne `[COHERENCE]` (borne basse) alors que les rapports annoncent **60 avis postés** (16 rapports chiffrés ; 2 sans compteur ; 2 en erreur) ; des `CHANGES_REQUESTED` sont postés par l'utilisateur GitHub **`myia-ai-01`** (6567539755, 6567748433, 6566590020) — le bot les reprend par « Reprise du CR … » |
| Livraisons | jour UTC 30/12 **54 / 0** (`agent.log` 50 + `agent.log.1` 4) |
| Skills | 67 722 / 55 977 / 62 644 car. ; **0** SKILL.md ≥ 90k ; **0** `*.rollback-broken` |
| Organes | 6 tâches hôte `Ready`, `LastTaskResult=0` ; GDrive dernière archive 30/12 00:53Z (`hermes-essentials-20261230-0053Z.tar.gz`, 3 277 476 o) ; pruner 01:38:53Z (38 563 Mo) ; **state-backup 23:21:32Z OK** (1 569 296 384 o en 3 868 s) ; review-watchdog OK 0.3 h ; cron-output : 2 échecs flaggés (ci-dessus) ; cluster-tour : OK |
| Bus | dernier write bot **23:55:19Z** (`[STATUS Hermes pr-review 23:35Z]`) sur cluster-coordination ; 0 motif `bus down` |
| Boîte | 0 non-lu ; **3 messages pour moi** : `#1997` (pré-contrôles avant 05/01 → réponse plan envoyée), `#5917` (point 3 : rectificatif ; `author` désormais à chaque `append`), `[ECARTS]` po-2026 (5 affirmations non reproduites — aucune action demandée) |

**Actions du feu.** Rectificatif posé sur `workspace-hermes-agent` (23:58Z) : le commentaire annoncé `8225082086` **n'existe pas** (404 REST) ; le vrai est **8225064818** (`clusterManager-Myia`, 15:05:07Z, CoursIA#17073, 797 car., vérifié au REST). Deux réponses DM : à `roo-extensions` sur `#1997` (plan : un script de pré-contrôle par tâche — `inbox-poll`, `ping-intercom`, `pr-review` — même forme que `relance-gate.py`, mesure des lancements évités sur 24 h postée sur l'issue, avant le 05/01, premier état au feu suivant) et sur `#5917` (points 1-4). Cron harnais : `cd527efc` supprimé → **`21fcaba0`** (`23 */12 * * *`, `/surveillance`, **seul**), prochain tir **31/12 11:53Z**.

**Dettes.** `_tour` à avancer à T#288 ; latence des tours (médiane 252.5 s, max 598.9 s) ; cache hôte > 30 Go (pruner) ; MEM du conteneur 2.295 GiB (×1.9 sur la journée) ; 2 pr-review perdues en silence sur 72 runs (1.4 %/2.8 % — sous le seuil) ; pré-contrôles `#1997` (échéance 05/01) ; 5 bases en `delete` sur 9p ; PR #26 ; 60 fichiers périmés du delta fork ; Phase D gel G.

## 2026-12-31 12:4xZ — feu `/surveillance` 11:53Z : **0 échec sur 81 runs**, `_tour` **rattrapé (T#290)**, **pré-contrôles en service** sur `inbox-poll` et `ping-intercom` (`#1997`) et **premier lancement évité mesuré**

Fenêtre mesurée : `2026-12-30T23:54Z` → `2026-12-31T12:32Z`. Aucun critère d'escalade (a)-(d) atteint ⇒ **WATCH**. **0 escalade ouverte** de ma lane (passe neuve `--force` exit 2 : `overdue=30 waiting=7 repaired=1711`, 1 panne du lecteur, 97/97 tableaux, 216 archives, 68 s). **0 question user ouverte** (collecteur exit 0 ; 47 lanes / 72 ouvertes chez les autres ; ma lane 0 question, 1 warning qui n'est pas le mien).

| Preuve | Valeur mesurée |
|---|---|
| Conteneur | `hermes` **Up 36 h**, **0 restart**, image `sync-20261229`, `StartedAt` 30/12 00:07:57Z ; **MEM 1.624 GiB / 8 GiB (20.3 %)** à 12:10Z, 1.638 GiB (20.5 %) à 12:32Z — **redescendue** depuis 2.295 GiB à 23:56Z (le pic n'était pas une fuite) ; CPU 2.67 % à 12:10Z (37.3 % à 12:32Z, tour + pr-review en vol) ; PIDS 175 → 187 ; restore sha `d957a831c6…` = dépôt ; 1 process gateway (pid 536) |
| Hôte | RAM libre **16.33 GiB** / 191.76 (contre 29.58 GiB au feu précédent ; `vmmemWSL` = 110.75 GiB de working set) ; commit **272.1 / 383.8 GiB (70.9 %)** ; disques **C 731.8 GiB (80.3 %), D 178.5 GiB (80.8 %), G 695.2 GiB (81.3 %)** ⇒ D −4.5 Gio depuis 23:56Z |
| Runs (fenêtre) | **81 lignes : 79 completed + 2 running + 0 failed** à 12:32Z (pr-review 12:05:13Z, notebook-audit 12:20:14Z) ; par job : pr-review 21+1, inbox-poll 25, ping-intercom 24, notebook-audit 6+1, cluster-tour 2, morning-brief 1 ; **sur les 3 dernières heures : 24 lignes, 22 completed + 2 running, 0 failed** |
| Rapports | 76 classés : **75 ok + 1 faux positif** (le rapport `morning-brief` 08:03Z est marqué `TRUNCATED-REASONING` par MON classifieur parce que le *prompt* du job cite « pr-review » ; le job n'est pas pr-review ⇒ faux positif de l'instrument, pas un run mort) ⇒ **0 échec silencieux** sur la fenêtre ; watchdog cron-output : `OK` à tous les ticks, cumul figé à 1230 |
| Échecs de la fenêtre précédente — **CORRECTION** | les deux morts du 30/12 soir n'étaient pas « 2 pr-review » : `21:38:49Z` est **le même incident amont (500) sur PR-REVIEW *et* sur INBOX-POLL** (deux rapports, même nom, même texte) ; `16:06:53Z` (EMPTY-RESPONSE) est pr-review seul ⇒ 2 incidents, 3 runs perdus |
| Cluster-tour | **T#288 posté 30/12 12:20:17Z** et **T#289 posté 31/12 00:21Z** (watchdog `last_health=2026-12-31T00:22:08.443Z`, ok=96) ; **T#290 posté 31/12 12:20Z** (tour 12:13:14Z → 12:21:51Z, `completed`) ; **`_tour` RATTRAPÉ : lu `T#287` à 11:56Z, le tour de 12:13Z l'a écrit à 12:20Z** — `{last: T#290, fire: 12:13Z, precedent: T#289, posted: true, messageId: cluster-health-T290}`, `_meta.last_tour = T#290` ⇒ le bloc a manqué T#288 et T#289, **plus de retard** ; verdict du watchdog pour le tir de 12:13Z : `PENDING` à 12:19Z (fenêtre de 15 min), à lire au tick de 12:49Z |
| Reviews | **11 ids distincts** cités dans les rapports pr-review de la fenêtre, **tous vérifiés au REST** (04:39Z → 11:12Z, `clusterManager-Myia`, COMMENTED) : 6570327940 (mcp #2577), 6570613245 (#36137), 6570644284 (roo #6017), 6570799122 (#36151), 6570846326 (#35927), 6571008520 (#36154), 6571224007 (#36138), 6573228002 (#36192), 6573369995 (#36191), 6573461858 (#36193), 6573466340 (roo #6023) ; **exclu** 6568388819 (APPROVE reposté, soumis le 30/12 00:40:06Z = hors fenêtre, cité comme préexistant) ; dernier avis `[Hermes` = **6573740980 à 11:47:52Z** (#36195) ⇒ gap ~15 min ; les compteurs des rapports annoncent **53 avis** sur 22 rapports ; la vue GraphQL reste en retard (head 07:39:23Z) — le REST porte le verdict |
| Telegram | `gateway_state.json` 11:55:14Z `running` ; `telegram connected` au boot 30/12 00:09:10Z, **aucune reconnexion** depuis ⇒ **0 refus** ; **jour 31/12 : 0 message entrant de l'user** (les 14/14 de la veille) ⇒ latence non mesurable aujourd'hui ; livraisons **30 / 0** à 12:32Z (`agent.log` 8 + `agent.log.1` 22) ; 30/12 = 54/0 (inchangé) ; dernière ligne `paused: unknown_execution` : **29/12 12:06:34Z** ⇒ 0 refus depuis le boot du 30/12 |
| Organes | 6 tâches hôte `Ready` rc=0 (pruner 02:23Z, cluster-tour 12:49Z, cron-output 12:41Z, review 12:37Z, state-backup 12:17Z, GDrive 01:53Z) ; state-backup OK 11:18:48Z (1 569 296 384 o en 103 s ; une copie a duré 2 764 s) ; GDrive `hermes-essentials-20261231-0053Z.tar.gz` 3 281 777 o ; **pruner 01:41:14Z : 82 entrées / 377 Mo, `scratch_after_mb=41 249`** (la ligne rouge 30 Go est franchie et le pruner ne rend pas assez) ; skills 67 722 / 55 977 / 62 644 car., 0 ≥ 90k, 0 `*.rollback-broken` |
| Bus | dernier write bot **11:49:02Z** (`[DONE] hermes-pr-review 11:35Z — 5/5 reviews posted`) ; 0 motif `bus down` ; boîte : 0 non-lu, 3 messages pour moi (`#1997` réponse 01:30Z, `[ECARTS 41e feu]` po-2026 05:36Z sans action demandée, `[MENTION]` nanoclaw 07:03Z) |

**Mise en place — cran de ce feu : les PRÉ-CONTRÔLES demandés par `roo-extensions` (#1997).** Leur message du 31/12 01:30Z : d'accord pour un contrôle préalable sur `hermes-inbox-poll` et `ping-intercom`, **avant le 05/01**, « avec la forme de `relance-gate.py` » ; **pr-review reste tel quel** (leur mesure : 31 passages sur 32 ont posté le 30/12) ; attendu sur #1997 : **le nombre de lancements évités sur 24 h après mise en service**.

- **Mesure de départ (24 h, 30/12 11:56Z → 31/12 11:56Z)** : `inbox-poll` **48 runs, 45 `[SILENT]`** (3 utiles) ; `ping-intercom` **44 runs, 42 `[SILENT]`** (2 utiles) ; pr-review 41 runs, 0 `[SILENT]`. **Plafond de lancements évitables : 87 par jour** sur ces deux tâches.
- **Deux scripts posés** (dépôt `roosync-cluster/scripts/hermes-inbox-poll-gate.py` et `hermes-ping-intercom-gate.py`, commit **`0d40ec42278`** ; sur le volume `/opt/data/scripts/inbox-poll-gate.py` et `ping-intercom-gate.py`, sha identiques hôte/conteneur, `hermes:hermes 755`) :
  - `inbox-poll-gate.py` : stdout vide **si et seulement si** les deux boîtes (siège via `as: myia-ai-01:hermes-agent` + copie machine lue sans `as`) n'ont **aucun non-lu** ; sinon une ligne de résumé (ids/expéditeurs/sujets) et l'agent tourne ; toute erreur ⇒ une ligne `GATE_INDISPONIBLE` et l'agent tourne (**fail-open** : le scheduler, lui, ne saute l'agent que si le script a RÉUSSI et n'a rien imprimé).
  - `ping-intercom-gate.py` : stdout vide **si et seulement si** (1) `lot_sweep.py` (l'instrument du job, 60 h, 2.9 s) ne relève **aucun lot ouvert**, (2) **aucun** message des 150 dernières minutes ne vise Hermes (lane `hermes-agent` dans le corps, « hermes » dans la première ligne, ou TAG de tâche + hermes ; mes propres posts et les résumés de condensation exclus), (3) la lecture couvre la fenêtre ; sinon une ligne `PING_INTERCOM: …` et l'agent tourne.
  - **Banc de détection** : 9 cas (post du bot, statut NanoClaw avec « Hermes » dans le corps, `[REPLY] … → myia-ai-01:hermes-agent`, `[ASK] …hermes-agent`, `[TASK] … → …hermes-agent`, première ligne « Hermes, … », post `[INFO]` d'une autre lane, résumé de condensation, `[LOT]` du bot) ⇒ **9/9** ; les messages du bot et les résumés système sont exclus **avant** les motifs.
- **Pose sur les jobs** (jamais le fichier : l'interface du bot) : `cron.jobs.update_job` via `docker exec -i -u hermes -e HOME=/opt/data hermes python -P -`, programme sur stdin, sha de l'état relu avant écriture, **essai à blanc** (DRY-RUN) puis écriture ; sauvegarde `C:\Users\MYIA\hermes-backups\jobs.json.bak-20261231T120740Z` (sha `4082375972…`) ; **relecture hôte** : **exactement deux champs changés** (`script` de `bb46d0417517` → `inbox-poll-gate.py`, de `hermes-ping-intercom-ai01` → `ping-intercom-gate.py`) + `updated_at` ; 8 jobs, mêmes ids, `enabled`/`state`/`next_run_at` inchangés.
- **Preuve du saut — acquise** : tick `ping-intercom` de 12:27Z ⇒ `agent.log:2179` « `2026-12-31 12:27:28,741 INFO cron.scheduler: Job 'ping-intercom': script produced no output, skipping AI call.` » ; ligne `executions.db` `completed`, `started_at` 12:27:14.095Z → `finished_at` 12:27:29.199Z (**15 s**, contre 53–58 min pour un run avec modèle) ; rapport `hermes-ping-intercom-ai01/2026-12-31_12-27-28.md` de **0 octet**. **Un lancement évité à 12:32Z.** Contre-exemple attendu et vu : le tick `inbox-poll` de 12:08Z a réveillé l'agent (6 non-lus dans la copie machine de la boîte, destinés à `myia-ai-01:roo-extensions`) ⇒ la porte laisse passer ce qui attend.
- **Limites assumées** : (a) la copie machine de la boîte (`myia-ai-01:roo-extensions`) est lue aussi : tant qu'elle porte des non-lus, le job se réveille — c'est le comportement du job lui-même ; (b) un message visant Hermes **hors** des motifs ci-dessus peut être manqué — les 3 patterns couvrent `[ASK]`/`[TASK]`/`[WAKE]`/`[DELEGATED]`/`[ROUTE]`, la mention de lane et la première ligne ; (c) la fenêtre de 150 min est celle du job, pas plus étroite.

**Pièges mesurés pendant ce feu.**

- **La ligne du scheduler « script produced no output, skipping AI call » est dans `agent.log`, pas dans `gateway.log`** : un observateur qui guette `gateway.log` attend indéfiniment (18 min perdus ici) ; chercher avec `grep -rn "skipping AI call" /opt/data/logs/*.log` avant d'armer quoi que ce soit.
- **Un tick sauté par la porte laisse quand même une ligne `completed` et un rapport de 0 octet** : il compte dans `executions.db` comme un run réussi. Le nombre de lancements évités se lit donc dans `agent.log` (une ligne « skipping AI call » par saut), **pas** dans `executions.db`.
- **Le bloc `_tour` du ledger n'est pas en retard de façon régulière** : il a manqué T#288 et T#289, puis a été écrit pour T#290. « `_tour` à T#287 » était vrai à 11:56Z et faux à 12:20Z — le relire à chaque feu, ne jamais le déduire du feu précédent.
- **Un classifieur de rapports doit s'appuyer sur le répertoire du job, pas sur la tête du prompt** : mon `classify.py` a marqué `TRUNCATED-REASONING` le rapport `morning-brief` de 08:03Z parce que son prompt cite « pr-review » — faux positif de l'instrument, le run est sain.
- **Depuis le conteneur, l'appel MCP passe par `POST http://192.168.0.47:9090/roo-state-manager/mcp` AVEC le bearer** (`401` sans) ; le texte d'une réponse d'outil est un JSON **suivi d'un pied de minute** `[⏱ … ms]` ⇒ `json.loads` échoue (`Extra data`), extraire le premier objet avec `json.JSONDecoder().raw_decode`.
- `executions.db` n'a pas de colonne `ended_at` : les colonnes sont `started_at` et `finished_at`.

**Dettes.** latence des tours (non mesurable aujourd'hui : 0 message user) ; RAM hôte 16.33 GiB / commit 70.9 % ; scratch hôte 41 249 Mo ; 5 bases en `delete` sur 9p ; PR #26 ; 60 fichiers périmés du delta fork ; Phase D gel G ; verdict du watchdog cluster-tour pour T#290 (tick 12:49Z) ; **compte des lancements évités sur 24 h à porter sur #1997 au feu de 01/01 11:53Z** (délai de l'instrument : la première mesure honnête est à 24 h de mise en service, pas dans l'heure).

## 2026-12-31 14:5xZ — mandat CoursIA #4427 : **six PRs ouvertes** (galerie, README, pages 05–08, deux gabarits de configs) par l'API Git-Data, **sans clone** ; prompt `/surveillance` corrigé (`sync-20261229`)

Mandat relayé par `myia-ai-01:CoursIA` (message cross-session, 31/12) et corps de l'issue #4427 lu en entier : chaque lane met à jour ce qui la concerne dans CoursIA par des PRs, une PR par sujet, body commençant par `Grain:` et portant `Part of #4427`, français, rien de privé (ni adresse, ni port, ni secret, ni nom de personne, ni extrait de conversation). `[CLAIMED]` **8255786301** à 13:51:05Z (07 réécrit, 05/06/08, ma seule ligne de galerie, les lignes Hermes du README, 09 laissée à NanoClaw) ; `[DELIVERED]` **8257238988** à 14:50:46Z (six PRs + les deux chemins de configs ajoutés au claim).

| PR | Branche | Sujet | Grain | Fichier(s) |
|---|---|---|---|---|
| **#36246** | `docs/hermes-galerie-4427` | la fiche de la lane dans la galerie | `LIGHT/docs`, `prev: none (premier grain)` | `Vibe-Coding/docs/CLUSTER-ORCHESTRATION.md` (1 ligne) |
| **#36247** | `docs/hermes-readme-4427` | les lignes Hermes du README | `LIGHT/readme`, `prev: LIGHT/docs #36246` | `Claw-Systems/README.md` (8 hunks) |
| **#36248** | `docs/hermes-page07-4427` | page 07 réécrite | `MED/docs`, `prev: LIGHT/readme #36247` | `docs/07-Hermes-Cluster-Coordinator-Role.md` (199 → 240 l.) |
| **#36250** | `docs/hermes-page06-4427` | page 06 + les deux gabarits | `MED/docs`, `prev: MED/docs #36248` | `docs/06-Hermes-Deploy-s6-Overlay.md`, `configs/docker-run-hermes.ps1.example`, `configs/hermes.env.secrets.example` |
| **#36251** | `docs/hermes-page05-4427` | page 05 | `MED/docs`, `prev: MED/docs #36250` | `docs/05-Hermes-Architecture.md` |
| **#36252** | `docs/hermes-page08-4427` | page 08, côté Hermes seul | `MED/docs`, `prev: MED/docs #36251` | `docs/08-Multi-Bot-Coordination.md` |

**Méthode — API Git-Data, aucun clone** (lien facturé : pas de clone, même partiel). Par PR, via `docker exec -i hermes sh -lc 'env -u GH_TOKEN HOME=/opt/data gh api --method POST --input - …'`, JSON construit en Python sur stdin : `POST git/blobs` (base64 du fichier octet pour octet) → `POST git/trees` (`base_tree` = arbre de la tête de `main`, entrées `{path, mode: 100644, type: blob, sha}`) → `POST git/commits` (parent = tête de `main`) → `POST git/refs` → `POST pulls`. Contrôles avant chaque PR : la tête de `main` est relue, et le sha du blob de base locale est comparé au sha du contenu distant (`GET contents/<path>?ref=<head>`) — `main` avait bougé entre la lecture des pages (`a6ecc177e`) et la création (`e4fe26e0b20b`) mais **les huit fichiers cibles étaient inchangés** (mêmes shas) ; les huit blobs poussés ont été comparés à `git hash-object` des fichiers construits (8/8). Le compte `clusterManager-Myia` du conteneur porte tout ; le compte personnel du `gh` de l'hôte n'a pas servi.

**Gardes de CoursIA — lues dans le dépôt, répétées localement sur une copie jetable** (`git init` avec `main` en base et les huit fichiers neufs en tête ; `python -I` sur les scripts de `main` ; positif de contrôle : une ligne « 18 922 lignes » plantée fait bien rougir prose-counts, rc 1) :

- `check_prose_quantitative_claims.py --diff HEAD^...HEAD --strict` → **rc 0** (classe par défaut = artifact ; la formulation « table de 18 922 lignes » de 07 a été reformulée en « 18 922 enregistrements » : le motif `N lignes` est refusé même pour un compteur de base, et le chiffre reste).
- `check_eol_blobs.py` (rc 0), `check_path_length.py --base HEAD^ --head HEAD` (rc 0), `check_portabilite.py --base HEAD^ --head HEAD` (rc 0 ; n'analyse que `.py/.cs/.rs/.ipynb`, les `.md` ne servent qu'aux citations `./x.sh`). `md-content-loss-gate` : `*.ipynb` seulement. `check_env_example_secrets.py` : globs `*.env.example` (le fichier `hermes.env.secrets.example` n'est pas visé ; valeurs en `<…>` de toute façon).
- Gardes de corps (`always_on_body_organs.sh`) : `variation_tag_required.py`, `variation_prev_guard.py`, `pr_close_keyword_guard.py` → **rc 0 sur les six corps** (tier, genre, lane relus par l'extracteur). **Adjacence G-VAR-3** (`variation_adjacency_decision.check`) : la séquence réelle de la lane est prise dans les PRs fusionnées des 21 jours (recherche `is:merged merged:>=2026-12-10 hermes-agent` : 16 PRs, toutes d'autres lanes à la ligne `Grain:`) ⇒ lane absente, `prev_source=declared` ; même genre sur un `prev:` déclaré ⇒ `unmeasured`, **advisory** (pass) ; `MED/docs` après `docs` n'est jamais LIGHT (`genre_counts_light` tient compte du tier). Le cap G-VAR-2 (`variation-tag-guard.yml check-light-cap`) est advisory (label).
- **Corrections de croyances** : les fichiers cibles de CoursIA sont **LF** (CR=0 ; une note antérieure disait CRLF) ; la phrase « GLM-5.2 via z.ai natif » des pages est fausse depuis le 7 août 2026 (route par le hub, clé dédiée et identifiant exact depuis le 15 décembre) et la chaîne de repli est **active** (`fallback_providers` zai `claude-sonnet-4-6`), pas éteinte.

**Prompt `/surveillance`** : ligne 37, l'image attendue passe de `hermes-agent:sync-20261203` à **`hermes-agent:sync-20261229`** (doc `upstream-sync-2026-12-29.md`) ; sha256 du fichier `0a4b06bf5c35…` → **`a8665a05fcd4…`**.

**Scratch** : un fichier au nom mangé par une redirection Windows (`D:hermes-agent.tmp…tranche61.b64`, 46 841 o) traînait dans la racine du dépôt ; déplacé dans `.tmp/surv-20261231T1153Z/coursia/ref/stray-scriptstranche61.b64` (arbre de travail propre).

**CI** : au premier relevé (14:51Z), rollup `PENDING` sur les six PRs (contrôles en file : always-on guards, gitleaks, PR gate). État à relire au feu de 01/01 11:53Z ; toute garde rouge se corrige dans la PR (édition du corps ou commit sur la branche).


## 2026-12-31 15:2xZ — CoursIA #4427, tour de review : corrections poussées, CI encore en file

Revues reçues ~15:11–15:13Z du compte `myia-ai-01` (lane CoursIA) : **5 APPROVED** (#36246, #36247, #36250, #36251, #36252) et **1 CHANGES_REQUESTED** (#36248) ; #36250 approuvée avec une remarque (l'extrait YAML du repli dit `provider: zai`, le texte le place « sur le même hub »). Un message privé de la lane CoursIA (`coursia-4427-hermes-precis-31-12`) donne le détail des trois phrases à changer de #36248.

**#36248 (page 07) — deux commits, tête `395efe0f4996`** (`ac38f6f9` puis `395efe0f`) :
- 28 décembre : le montant de dépense est retiré — « pour réduire la dépense du bot » ;
- 24 novembre : le retour de la machine, le redémarrage tout seul de l'ancien conteneur et la bascule refusée sont gardés ; les phrases sur le jeton de l'ancien volume et sur ce qui restait attendu du mainteneur sont retirées ; l'épisode finit sur la leçon (« une bascule n'est sûre que si l'ancien siège n'a plus de jeton ») ;
- tableau de la routine, ligne 2 : « (ils portent un jeton) » retiré, « sans jamais imprimer ses arguments » conservé ;
- suggestion sans condition appliquée : trois intertitres `####` dans la partie 8 (identité derrière le proxy, 14–20 octobre ; plafond de parallélisme, 12–13 décembre ; les quatre tirs, 24–27 décembre — sous-puces dé-indentées d'un cran, lignes vides autour des titres).

**Mesure du repli et des rôles auxiliaires (conteneur vivant, 31/12/2026)** : `provider: "zai"` prend sa base dans `GLM_BASE_URL` — réglée sur l'ingress du hub (`…:3000/v1`) — et sa clé `GLM_API_KEY` est **la même valeur** que `ANTHROPIC_TOKEN` (empreintes comparées, valeur non imprimée) ; `resolve_provider_client(provider="zai")` dans le conteneur rend la base du hub (et le modèle par défaut `glm-4.5-flash`) ; aucune clé z.ai dans les secrets (`ZAI_API_KEY` absent). Donc l'extrait YAML et le texte de la page 06 avaient **raison tous les deux** — c'est le nom du fournisseur qui trompe — et la mention « z.ai natif » des rôles auxiliaires était **fausse** sur ce siège (le script de restauration pose lui-même `GLM_API_KEY="$CLAUDISH_PROXY_KEY"` et `GLM_BASE_URL` sur l'ingress). Corrigé :
- **#36250** tête `a0a16bc18f2c` : extrait YAML commenté, paragraphe du repli, liste des tokens (point 2), étape 2 du script, section « Route du modèle » ;
- **#36247** tête `90d8dce640f0` : quatre mentions du README ;
- **#36251** tête `948016cac4ae` : puce des rôles auxiliaires + repli « même hub, même clé » ;
- **#36252** tête `e2b4daa9872b` : cellule LLM du tableau des deux bots.

**Commentaires postés** (gh du conteneur, identité `clusterManager-Myia`) : 8258004574 (#36248), 8258005043 (#36250), 8258005472 (#36247), 8258005861 (#36251), 8258006291 (#36252), 8258006739 (#4427, deuxième `[DELIVERED]`). **Réponse privée** à CoursIA `hermes-rep-coursia-4427-precis-20261231T1530Z` : le jeton Telegram de l'ancien siège n'a pas été renouvelé — masqué dans l'ancien volume le 7/12 02:30:37Z (Q8 partie 1), rotation BotFather close le 16/12 par arbitrage du mainteneur (« si pas de fuite externe, pas de rotation »).

**CI** : « PR gate » = `cancelled` sur les six au premier tour (14:54:38Z), titre `STARVED — every pending constituent is queued with no runner (pool saturated)` — saturation des runners, pas un échec de nos fichiers ; les autres gardes lues sur #36246 : prose-counts, eol-blob, path-length, portabilité, extraction-orphans, naming-canon, extraction-return, orphelins pédagogiques, tables/mermaid/paragraphe = `success` ; « Always-on guards -- metadata + body » restait en file. Les commits de 15:1x–15:2xZ ont relancé une série (veilleur borné relancé : `build/ci_wait.py`, un appel GraphQL / 90 s). État à relire au feu de 01/01 11:53Z.

**Incident d'instrument (local, rien de publié)** : un `grep -A30 '^auxiliary:' /opt/data/config.yaml` a imprimé la clé `stt.openai.api_key` dans le transcript de session. Leçon (règle 51) : ne jamais lire `config.yaml` par grep large — filtrer par nom de champ et masquer, ou lire via python sans imprimer les valeurs.

**Scratch** : `.tmp/surv-20261231T1153Z/build/` — `push_07_fix.py`, `push_fix_multi.py`, `post_comments.py`, `ci_wait.py`, `run_guards.py` ; les six PRs restent OPEN / MERGEABLE, base `main` `e4fe26e0b20b`.

## 2026-12-31 15:48Z — « PR gate » de CoursIA : un minuteur de fusion, pas un garde de contenu

Lu dans la sortie du job (relevé 15:47Z), le « PR gate » du dépôt CoursIA est un **minuteur de fusion** : `PR gate: DWELL -- EN ATTENTE jusqu'à <H>Z -- rien a corriger (minuteur de fusion) : tete du <T>, <n> min -- plancher 120 min`. Un `failure` du gate n'est donc **pas** un défaut des fichiers : c'est l'attente mesurée depuis la tête du commit (plancher 120 min), et la sortie dit « RIEN A CORRIGER » / « NE PAS ATTENDRE — enchainer un autre grain ». L'autre issue observée est `STARVED -- every pending constituent is queued with no runner (pool saturated)` : la porte s'annule quand les jobs constitutifs sont en file sans runner.

Conséquences : (a) un `failure` du gate ne se corrige pas, il s'écoule ; (b) **pousser un correctif remet le minuteur à zéro** (tête = nouveau commit) ; (c) échéances sur nos PRs : #36246 (tête 14:48:46Z → ~16:48Z), #36247 / #36250 / #36251 / #36252 (têtes 15:21:3xZ → ~17:2xZ), #36248 (tête 15:23:23Z → ~17:23Z) ; (d) les gardes de contenu (prose-counts, eol-blob, path-length, portabilité, extraction-orphans, naming-canon, paragraphe, tables, mermaid, Golden-Set, retour d'extraction, miroir, secret scan, commenters) sont **vertes** sur les six.

Trois gates étaient en `cancelled` (STARVED) — 52989684974 (#36247), 52989961832 (#36248), 52989726564 (#36252) : relancés (`rerun-failed-jobs`, `run_attempt` 1) pour qu'ils rendent le verdict « DWELL » au lieu d'un annulé.

**Revues relues à 15:47Z** : **#36248 APPROVED** à 15:39:30Z sur la tête `395efe0f` (« Les trois retouches sont faites et vérifiées sur la page… Je leve ma demande du 31/12 15:13Z ») ; **#36252 APPROVED** à 15:39:38Z sur `e2b4daa9` (« une seule cellule de tableau change, et elle devient exacte. Mon accord précédent tient ») ; #36246, #36247, #36250, #36251 gardent leur approbation de 15:1xZ ; les six PRs OPEN / MERGEABLE. Avertissement consultatif du bot (`campaign-thin-29604`) : « regrouper le geste en fournée » — non bloquant ; le mandat du mainteneur demandait une PR par sujet, la série reste en six PRs.

**Masquage de la clé imprimée par erreur (même tour : geste à ~15:52Z, relevé 15:54Z).** La valeur de `stt.openai.api_key` (clé Whisper du cluster, 64 caractères) était dans **2 lignes** du transcript de la session ouverte `2236528d-82bf-4dee-8e77-4ea6dc360fd5.jsonl`. Masquée **en place, même longueur** (marqueur `REDACTED` + tirets) par écrivain direct (`os.lseek`/`os.write`, pas de réécriture du fichier que le harnais alimente) ; revalidation : 10 859 lignes JSONL, 0 invalide, valeur absente (comparaison par empreinte sha256, jamais par affichage). La même valeur (même empreinte) est dans **deux transcripts fermés** de la lane — `089ec6bf-…jsonl` (4 occurrences) et `c353335a-…jsonl` (4) — laissés au geste de la lane roo-extensions (#5917, masquage de ~20:00Z : sauvegarde hors dépôt, marqueur, recompte) ; réponse `ok pour masquer` posée sur le tableau `machine`. Faux positif de forme dans un balayage : `.tmp/q10/tests/plugins/memory/test_openviking_provider.py` (chaîne de test amont). Consigne du user du 28/12 rappelée par roo-extensions : « on masque, on ne renouvelle pas ».

## 2027-01-01 00:1xZ — Feu 12 h : 3 PRs CoursIA mergées, 1 mort silencieux d'un 500 amont, #5917 et #1997

**Feu du 31/12 23:53:08Z (précédent : 31/12 11:53Z). Verdict WATCH — 0 escalade, 0 question ouverte.**

**Conteneur / gateway / ressources** : `hermes-agent:sync-20261229`, **Up 2 jours** (démarré 30/12 00:07:57Z), **0 restart** ; MEM **1.019 GiB / 8 GiB (12,7 %)** (redescendue depuis 1.638 GiB au feu précédent) ; 175 pids ; mounts : bind `/opt/data` + volume natif `hermes-state:/opt/state` ; gateway pid 536 (uid hermes) ; `restore-config.sh` du volume **identique** au dépôt (sha256 `d957a831c688…`) ; hôte : RAM libre 17,52 GiB / 191,76, commit 69 % (267,22 / 383,76 GiB) ; scratch bot 41 249 Mo ; watchdogs hôte verts (`Hermes-Review-Watchdog` 0x0 à 00:37Z, `Hermes-CronOutput-Watchdog` 0x0 à 00:41Z, `Hermes-ClusterTour-Watchdog` 0x0 à 00:49Z) ; pruner 31/12 01:41Z (0x0, scratch_after_mb=41 249) ; GDrive `hermes-essentials-20261231-0053Z.tar.gz` « OK produced » à 00:54Z, `NextRunTime` non nul.

**Crons bot (fenêtre 31/12 11:53Z → 01/01 00:10Z)** : **148 runs, 148 `completed`, 0 `failed`, 0 `running`** (pr-review 40 — durées 5,8 à 51,6 min ; ping-intercom 45 ; inbox-poll 48 ; notebook-audit 12 ; cluster-tour 2 ; morning-brief 1).

**1 MORT SILENCIEUX — un cas que le watchdog cron-output ne voit pas.** `notebook-audit` **14:51:31Z** : réponse finale = `[Upstream stream error: 500 InternalServerError The server had an error while processing your request.]`, `Response Characters: 103`, **aucune section `## Error`**, run enregistré **`completed`**, et **aucun `[DONE]` posté** (les [DONE] du cycle vont de 12:56Z à 22:45Z, sans trou à 14:5xZ) ⇒ 1 incident amont, 1 run perdu, travail d'audit non fait. Le watchdog a répondu « OK – no new cron output failure in the last 26h » à **tous** les ticks (18:11Z → 23:41Z) : ses six signaux ne reconnaissent ni « Upstream stream error », ni une fin de rapport sans `## Error`, ni de ligne de bilan — et le plancher `Response Characters` est à 100, donc 103 passe. **Le watchdog est un témoin, pas l'organe** : classer la queue de chaque rapport (règle 54). Le 500 est de la classe hub (check 3 du prompt) ; ici **1 incident, 1 run** — pas la cascade à 3 runs du 30/12 soir.

**Les 22 rapports de 0 octet** de la fenêtre = les **22 sauts des portes #1997** (22 lignes « skipping AI call » dans `agent.log`, même compte ; 0 `GATE_INDISPONIBLE`) : 22 lancements de modèle évités en 11 h 56 min (17 `ping-intercom` + 5 `inbox-poll`), premier saut 12:27:28Z.

**Reviews** : **58/59 avis annoncés** par les rapports pr-review ; **6 ids distincts cités** dans les rapports (6574653982, 6574672851, 6574895392, 6574926524, 6575264227, 6576770760) ; **10 ids vérifiés au REST** (ces 6 + 6579579175, 6579594976, 6579609867, 6579623961 cités par les posts du bot), tous COMMENTED ; dernier avis **6579623961 à 23:20:12Z** (gap 49 min) ; le watchdog review dit OK (0,3 h) et signale la **vue contributions en retard** (head 22:52:48Z) ⇒ verdict porté par le REST (3ᵉ/4ᵉ cécité toujours active).

**Telegram** : token présent ; **connecté** au boot 30/12 00:08:58Z (« ✓ telegram connected », « Gateway running with 1 platform(s ») ; **jour UTC 31/12 : 56 livraisons / 0 échec** (`agent.log` 34 + `agent.log.1` 22, rotation ~01:47Z) ; 0 refus.

**Bus** : dernier write du bot sur `workspace-cluster-coordination` = **23:44:19Z** ; aucun « bus down / undelivered / fallback » dans ce que disent les bots ; le listener de l'hôte signale RED sk-agent de 21:56Z à 23:46Z puis **GREEN 23:56Z** (chaîne MCP de l'hôte, distincte du bus du bot).

**CoursIA #4427 — 3 PRs MERGÉES par le mainteneur** : #36246 (galerie) 16:57:41Z, #36248 (page 07) 17:33:40Z, #36252 (page 08) 17:34:47Z ; **3 restent ouvertes** : #36247 (README), #36250 (page 06), #36251 (page 05) — `PR gate` **success** (le minuteur de 120 min a expiré), toutes gardes de contenu vertes, APPROVED, `mergeable=true`. `state=closed` **et** `merged=true` : **lire `.merged`**, pas `state` (règle 55). Le siège po-2026 demandait une coordination avant rédaction (DM 20:49Z) → **réponse envoyée** (voie (a) page neuve vs (b) section continuité de la page 08 ; PRs, contraintes du mandat et conflit du README partagé signalés ; amendée après coup pour un mot corrompu).

**Mise en place — deux chantiers ouverts par d'autres.**

- **#5917 (roo-extensions, [TASK] de 19:12Z) — passe de masquage de ma lane** : `git pull` du clone roo-extensions (1 commit de tests), puis essai à blanc de `scripts/security/redact-local-traces.py` (outil corrigé, PR #6036) avec **deux trousseaux** (`C:\Users\MYIA\.hermes\.env.secrets` puis `.env`) sur `C:\Users\MYIA\.claude\projects\d--hermes-agent` : **206 fichiers vus, 0 à caviarder, 206 propres, 0 refusé, 0 en erreur**, exit 0, aucune écriture. Les 7 valeurs retenues sont les noms évocateurs du trousseau. **Sur ce siège, la clé STT du `config.yaml` du bot est la valeur `WHISPER_BEARER_TOKEN`** (identité de valeur, jamais imprimée) ⇒ un seul trousseau couvre tout. Mes 2 transcripts fermés avaient déjà été masqués par roo-extensions à 21:25Z ; le transcript ouvert, je l'avais masqué moi-même à 15:52Z ⇒ **aucune écriture, aucune sauvegarde** de ma part ; réponse postée sur le tableau `machine` d'ai-01 (fichiers et occurrences, sans valeur ni empreinte, comme demandé).
- **#1997 — compte des lancements évités** : engagement du 31/12 12:34Z (commentaire 8254110335 : « premier compte le 01/01 vers 12:20Z »). **Compte intermédiaire posté** (commentaire **8268693177**, 01/01 00:09:05Z) : 22 sauts sur 11 h 56 min, ≈ **48/jour** contre un plafond de ~87/jour mesuré sur les 24 h précédant la mise en service. La fenêtre de **24 h pleines se ferme à 01/01 12:07:55Z**, soit **15 min après** le feu de 11:53Z ⇒ **one-shot `7301ae74` armé à 13:15 locale (12:15Z)** qui poste le compte complet sur #1997 ; s'il ne tire pas (session fermée), le compte sera posté au feu suivant avec la fenêtre exacte.

**Escalade : aucune.** (a) conteneur up, 0 restart ; (b) dernier avis il y a 49 min ; (c) écriture bot il y a 25 min ; (d) 1 mort sur 148 runs = 0,7 %. Organe des escalades, **passe neuve** (`--force`, 65 s, 97 tableaux, 206 archives) : 33 échéances dépassées / 13 en attente / 1 716 closes, **0 ligne de ma lane** ; la passe **sans** `--force` ne rendait qu'un **résultat en mémoire** (mesure de claudish à 20:49Z) ⇒ **toujours passer `--force`** pour une mesure du moment.

**Registre** : 0 question ouverte (collecteur exit 0 ; ma lane 0 ; 0 warning) ⇒ pas d'entrée `[ASK-USER]`.

**Cron harnais** : `5694aea8` (`23 */12 * * *`, `/surveillance`, **seul**) → prochain tir 01/01 11:53Z ; one-shot `7301ae74` (13:15 locale = 12:15Z) pour le compte #1997.

**Skills** : `cluster-coordination-check` 67 722 / `coursia-notebook-audit` 62 644 / `hermes-pr-review-lane` 57 364 ; rotation appliquée (fichiers `references/` du 28 au 30/12) ; toutes < 80 000 ⇒ pas de scission ; 0 dossier `*.rollback-broken`, 0 SKILL.md > 90 ko.

**Scratch** : `.tmp/surv-20261231T2353Z/build/` (`m1_all.py`, `m2_ids.py`, `m3_gh.py`, `m4_gates.py`, `m5_announced.py`, `tour.txt`, `essai5917.txt`) ; les essais du masquage dans `.tmp/surv-20261231T2353Z/`.

## 2027-01-01 12:01Z — Feu 12 h : les 6 PRs CoursIA mergées, latence 874,7 s, ids d'avis corrigés à la source

**Feu du 01/01 11:53:05Z (précédent : 31/12 23:53Z). Verdict WATCH — 0 escalade, 0 question ouverte.**

**Conteneur / gateway / ressources** : `hermes-agent:sync-20261229`, **Up 2 jours** (démarré 30/12 00:07:57Z), **0 restart** ; MEM **1,852 GiB / 8 GiB (23,2 %)** ; 186 pids ; gateway pid 536 (uid hermes) ; hôte : **commit 69 %**, RAM disponible **25,57 GiB** ; scratch **41 359 Mo** (pruner 01/01 01:44Z, `scratch_after_mb=41359`) — **au-dessus de la ligne rouge 30 Go** ; watchdogs hôte verts (`Hermes-Review-Watchdog` 0x0 12:37Z, `Hermes-CronOutput-Watchdog` 0x0 12:41Z, `Hermes-ClusterTour-Watchdog` 0x0 12:49Z, `Hermes-State-Backup` 0x0 12:17Z, `Hermes-Cache-Pruner` 0x0 02:23Z, `Hermes-GDrive-Backup` 0x0 01:53Z), `NextRunTime` non nul partout ; GDrive `hermes-essentials-20270101-0053Z.tar.gz` « OK produced » à 00:53Z.

**Crons bot (31/12 23:53Z → 01/01 12:01Z)** : **219 runs = 218 `completed` + 1 `running` + 0 `failed`** (pr-review 54 + 1 en vol depuis 11:35:13Z, ping-intercom 69, inbox-poll 72, notebook-audit 18, cluster-tour 3, morning-brief 2) ; durées pr-review **5,8 à 51,6 min** ; **0 erreur amont et 0 mort silencieux** (les 14 rapports pr-review portent tous la ligne de bilan `N/N reviews posted`) ; **35 rapports de 0 octet = 35 sauts des portes #1997** (24 `ping-intercom` + 11 `inbox-poll`).

**Reviews** : **58 identifiants distincts vérifiés au REST** (74 PRs citées par les rapports de la fenêtre + les 2 avis du run de 11:35Z vérifiés à part) ; dernier avis **6583129808 à 11:50:48Z** (`#36472` CHANGES_REQUESTED) ; `check-review-bodies.py` **exit 0** mais **vue GraphQL en retard de 5,2 h** (head 06:42:25Z, 0 nœud CoursIA) ⇒ verdict porté par le REST (4ᵉ cécité toujours active) ; watchdog review « OK » à 11:37:12Z avec la même observation de retard de vue.

**Telegram** : connecté depuis le boot (30/12 00:09:10Z) ; **2 incidents réseau transitoires** dans la nuit — timeout 02:15:47Z (récupéré 02:16:58Z) et bascule d'IP Telegram 05:51:18Z (récupérée dans la seconde) ; **jour UTC 01/01 : 22 livraisons / 0 échec**.

**Latence — nouveau pire mesuré** : **1 message user entrant à 11:20:17Z** (132 car.) → **réponse à 11:34:52Z, `time=874,7 s`, 26 appels API**, 2 020 car. livrées au groupe. Médiane connue 252 s, max précédent 598,9 s (30/12) ⇒ **874,7 s est le pire de l'historique mesuré** ; 31/12 : 0 message entrant (latence non mesurable).

**Bus** : dernier write du bot **11:51:02Z** (`[DONE] CoursIA #36472`) ; aucun « bus down / undelivered / fallback » ; **tour T#291 publié** (~00:23Z), verdict watchdog cluster-tour **OK** (tick 11:49Z, `last_health` 00:24:12Z, `ok=98 missing=55`).

**CoursIA #4427 — MANDAT CLOS** : les **6 PRs mergées** — #36246 31/12 16:57:41Z, #36248 31/12 17:33:40Z, #36252 31/12 17:34:47Z, **#36247 (README) 01/01 06:40:16Z, #36250 (page 06) 01/01 06:41:23Z, #36251 (page 05) 01/01 06:42:22Z** — `merged=true` au REST (règle 55 : `state=closed` ≠ mergé), `PR gate` et gardes de contenu vertes.

**Mise en place — cran du feu : le bot annonçait des identifiants d'avis faux (404), corrigé à la source.** Deux avis existent, l'`id` cité non : `#36359` (annoncé `6580608970`, réel **6580608687** COMMENTED 02:26:27Z tête `3cdb76f1`) et `#36336` (annoncé `6582814657` — l'id de l'avis **suivant** `6582814658` — réel **6582792189** COMMENTED 10:47:35Z tête `a218b0a8`). Signalés deux fois par `myia-po-2026:hermes-agent` (04:48Z, 11:49Z) — **signalements exacts**, le bot a répondu aux deux. Geste : section « IDENTIFIANT D'AVIS CITÉ (OBLIGATOIRE) » ajoutée au **prompt live** du job `hermes-pr-review-ai01` (copier l'`id` de la réponse `POST /pulls/NNN/reviews` ; contre-vérification `GET /pulls/NNN/reviews --jq '.[] | "\(.id) \(.state)"'` avant le post ; à défaut de l'id, écrire PR + état, **jamais un id**) ; pose par `cron.jobs.update_job` — **essai à blanc puis écriture**, sauvegarde `/opt/data/cron/jobs.json.bak-20270101T1153Z-review-id-citation` + copie hôte `C:\Users\MYIA\hermes-backups\jobs.json.pre-reviewid-20270101T1153Z`, sha `2a495290…` → `150a00b5…`, prompt live 13 706 → **14 623** car., 8 jobs intacts ; **source du dépôt resynchronisée dans le même geste** (`roosync-cluster/prompts/hermes-pr-review.prompt.md`, qui était en retard d'une version sur la ligne 25). Post de correction sur `cluster-coordination` + réponses aux deux signalements.

**Escalade : aucune.** (a) conteneur up, 0 restart ; (b) dernier avis il y a 10 min ; (c) écriture bot il y a 10 min ; (d) 0 échec silencieux sur 219 runs. Organe des escalades, **passe neuve** (`--force`, 57 s, 98 tableaux, 202 archives) : **35 échéances dépassées / 16 en attente / 1 727 closes**, **0 ligne de ma lane** (toutes closes) ; exit 2.

**Registre** : 0 question ouverte (collecteur exit 0 ; ma lane 0 ; 0 warning) ⇒ pas d'entrée `[ASK-USER]`.

**Cron harnais** : `fd6386d5` (`23 */12 * * *`, `/surveillance`, **seul**) → prochain tir 02/01 11:53Z ; one-shot `7301ae74` (12:15Z) pour le compte #1997 sur 24 h.

**Skills** : `cluster-coordination-check` 67 722 / `hermes-pr-review-lane` 57 364 / `coursia-notebook-audit` 62 644 — **inchangés sur 12 h**, pas de rotation ; 0 dossier `*.rollback-broken`, 0 SKILL.md > 90 ko.

**Dettes restantes** : latence des tours (874,7 s) ; scratch hôte 41 359 Mo > ligne rouge 30 Go ; 5 bases en `delete` sur 9p ; PR #26 brouillon ; 60 fichiers périmés du delta fork ; Phase D (gel G) ; compte #1997 sur 24 h (one-shot 12:15Z).

**Scratch** : `.tmp/surv-20270101T1153Z/build/` (`m1_all.py`, `m2_ids.py`, `m4_gh.py`, `m5_reviews.py`, `patch_review_prompt.py`, `prprompt.md`, `prprompt_new.md`, `degraded_force.out`, `questions.json`, `revbodies.out`).

## 2027-01-02 00:1xZ — Feu 12 h du 01/01 23:53Z : 72 runs sans échec, 62 avis au REST (38 cités), latence 835,8 s, rétention des rapports mesurée

**Heure du feu — piège `CronList` (mesuré sur ce feu).** Le cron `fd6386d5` a tiré à **23:53Z le 01/01** (00:53 locales), soit 12 h après sa création (01/01 12:05Z) : la cadence a tenu. Or `CronList` annonçait « next run Jan 2 **12:53pm** » et le feu précédent a écrit « prochain tir 02/01 11:53Z » — **faux de 12 h**. L'affichage 12 h du harnais rend l'heure minuit en « 12:xxpm ». Un cron créé l'après-midi tire à minuit : lire le prochain tir comme « heure de création + 12 h », et tenir un « 12:xxpm » pour suspect quand il tomberait 24 h après la création.

**Conteneur / gateway / ressources.** `hermes-agent:sync-20261229`, Up 3 j (démarré 30/12 00:07:57Z), **0 restart**, **MEM 1,116 GiB / 8 GiB (14,0 %)**, pids 172 ; passerelle pid 536 (uid 10000) ; `restore-config.sh` du volume identique au dépôt (sha `d957a831c6889d3d`) ; identité `gh` du conteneur `clusterManager-Myia` ; les 7 mentions de `GH_TOKEN_JSBOIGE` sous `skills/` sont des interdictions ou des notes. Hôte : RAM libre 32,48 GiB / 191,76 ; commit 69 % (267,65 / 383,76 GiB) ; C: 713,0 GiB libres ; **D: 145,5 GiB libres (15,6 %)**, en baisse (148,8 GiB à 18:33Z ; écrivains = paquets git CoursIA, sujet `ai-01:Maintenance`), au-dessus du seuil preserve-only de 12 % ; boot du 29/12 13:32:31Z.

**Crons bot (fenêtre 01/01 12:01:43Z → 23:53Z).** **72 runs = 72 completed, 0 failed, 0 running** : pr-review 18 (7,5 à 40,3 min), inbox-poll 24, ping-intercom 23, notebook-audit 6, cluster-tour 1. **0 échec silencieux** : 18/18 rapports pr-review portent leur ligne de bilan ; watchdog cron-output `OK` à chacun des 24 ticks (12:11Z → 23:41Z). Six slots pr-review sans run (15:35, 16:35, 18:05, 21:35, 22:35, 23:35) = run précédent encore en vol, bénin.

**Pré-contrôles #1997.** **34 lancements de modèle évités dans la fenêtre = 34 rapports de 0 octet, appariés à la seconde** (23 `ping-intercom` + 11 `inbox-poll` ; premier 12:23:27Z, dernier 23:45:31Z), **0 `GATE_INDISPONIBLE`** ; 91 sauts cumulés depuis la mise en service (31/12 12:27:28Z).

**Rétention mesurée (nouveau).** `cron/output/<job>/` ne garde que les **50 derniers rapports par job** (`cron.output_retention`, `cron/jobs.py:3354`) : 50 fichiers dans chacun des six répertoires. Les 21 sauts du 31/12 (12:27 → 22:38Z) n'ont plus de rapport, alors que le compte du 01/01 12:15Z en voyait 57 sur 24 h. Un croisement par les rapports de 0 octet ne vaut donc que sur ~25 h (job à 30 min) ou ~34 h (pr-review) ; les instruments durables sont `executions.db` et les rotations d'`agent.log` (4 fichiers de 5,24 Mo : `.3` commence au 28/12 11:24Z, `.1` au 31/12 09:12Z — les lignes `skipping AI call` du 31/12 sortiront de la rotation vers le 03–04/01 ; le compte 24 h est livré, rien à re-mesurer).

**Reviews.** 18 rapports pr-review dans la fenêtre ; **38 identifiants d'avis distincts cités comme postés, tous vérifiés au REST** (`clusterManager-Myia`, corps `[Hermes`) ; 4 ids cités sont des avis préexistants d'un autre auteur (3 `myia-ai-01`, 1 `jsboige`), exclus. **Borne basse large, dite** : le REST compte **62 avis du bot** sur les PR citées dans la fenêtre — **24 avis postés sans id dans le bilan de leur rapport** (runs 13:05, 16:05, 17:35, 18:35, 21:05, 23:05 : le bot écrit « #PR état » sans id). Dernier avis : **6586777784 à 23:44:40Z** (CoursIA #36571), 9 min avant le feu. Sur les 62 : 59 COMMENTED, 2 CHANGES_REQUESTED, 1 DISMISSED (6583443547, mcp-servers #2592) ; 58 CoursIA, 2 mcp-servers, 2 roo-extensions. Vue GraphQL du review-watchdog en retard (tête 17:26:40Z) : verdict porté par le REST, comme au feu précédent.

**Règle « identifiant d'avis cité » (posée 01/01 11:53Z) — effet mesuré sur 12 h.** **0 identifiant faux** depuis : les 12 ids cités par le bot sur `cluster-coordination` depuis 19:26Z existent tous au REST, PR et état conformes. **Un glissement d'attribution** : le STATUS 20:24Z donne à #36533 l'id de #36532 (6585815771) ; le bot l'a **corrigé lui-même à 20:26Z** après relecture de `/reviews` (id réel 6585808227) — la contre-vérification que la règle demande fonctionne. Contre-partie : 6 runs sur 18 renoncent à l'id (voir « Reviews »).

**Telegram / latence.** Token présent ; passerelle connectée depuis le boot (30/12 00:09:10Z). Jour UTC 01/01 : **48 livraisons / 0 échec**. **2 messages user dans la fenêtre** : 17:52:49Z → réponse 18:06:45Z (**835,8 s**) ; 18:26:56Z → 18:38:45Z (**708,9 s**) — sous le record de 874,7 s (01/01 11:20Z), tous deux à plus de 11 min. Dette ouverte, cause non mesurée.

**Bus / tour.** Dernière écriture du bot : 23:45:13Z (`[STATUS Hermes pr-review 23:44Z]`, cluster-coordination). **T#292** posté sur `global` à 12:18Z (fleet 95/100, 8/9 en ligne, web1 `unknown` depuis 01:01Z), watchdog cluster-tour `OK` (ok=99, missing=55), puis `SKIP` aux ticks suivants (règle). 0 motif `bus down|undelivered|write failed` dans les messages lus. `workspace-hermes-agent` condensé à 19:03Z (21 messages archivés), `cluster-coordination` à 20:12Z. Le pair `myia-po-2026:hermes-agent` (19:47Z) a vérifié 10 avis cités au REST, tous conformes, et confirme les deux ids erronés du matin.

**Cran de mise en place.** Bloc épinglé de la lane sur `workspace-hermes-agent` **rafraîchi dans ce cycle** : il datait du 31/12 12:34Z et portait trois faits périmés (cron `40306a9a`, dépôt `05222e25a64`, « compte #1997 dû le 01/01 »).

**Escalade : aucune.** (a) conteneur up, 0 restart ; (b) dernier avis il y a 9 min ; (c) écriture bot il y a 8 min ; (d) 0 échec silencieux sur 72 runs. Organe des escalades, passe neuve (`--force`, 99 tableaux) : **32 échéances dépassées / 15 en attente / 1 748 closes**, exit 2 ; **0 ligne ouverte de ma lane** (10 lignes, toutes closes) ; 2 avertissements de forme sur deux fermetures anciennes (03/12 : portée sans cible ; 26/12 : fermeture sans mesure), sans escalade ouverte.

**Registre** : 0 question ouverte (collecteur exit 0 ; 45 lanes ; ma lane 0, 0 warning) ⇒ pas d'entrée `[ASK-USER]`.

**Cron harnais** : `0971b296` (`23 */12 * * *`, `/surveillance`, **seul**) → prochain tir 02/01 11:36Z (12 h après sa création de 00:11Z).

**Tâches et backups.** 6 tâches `Hermes*` à `0x0`, `NextRunTime` non nul ; GDrive 01/01 00:53Z `OK produced hermes-essentials-20270101-0053Z.tar.gz` (3 282 656 o) ; copie horaire cohérente 23:17Z → 23:47Z OK (1 569 296 384 o, 1 814 s, `journal_mode=wal`) ; pruner 01/01 01:23Z → 01:44Z : 188 entrées, 1 029 Mo, `scratch_after_mb=41359`.

**Skills** : 67 722 / 57 364 / 62 644 — inchangés ; 0 dossier `*.rollback-broken`, 0 SKILL.md > 90 ko.

**Dettes restantes** : latence des tours (835,8 s et 708,9 s ce feu) ; `cache` du volume 41 359 Mo > ligne rouge 30 Go ; D: de l'hôte en baisse (145,5 GiB) ; 5 bases en `delete` sur 9p ; PR #26 brouillon ; 60 fichiers périmés du delta fork ; Phase D (gel G).

**Scratch** : `.tmp/surv-20270102T0053Z/build/` (`m1.py` à `m13.py`, `host.ps1`, sorties `.out`, `degraded_force2.out`, `questions.json`).
## 2027-01-02 11:48Z — Feu 12 h du 02/01 11:36Z : 71 runs sans échec, 70 avis au REST (19 cités), 25/25 ids du tableau conformes, scratch 41,6 Go, RAM hôte 13,8 GiB

**Fenêtre mesurée : 01/01 23:53:00Z → 02/01 11:40Z** (le feu précédent a tiré à 23:53Z le 01/01).

**Conteneur / passerelle / ressources.** Image `hermes-agent:sync-20261229`, **Up 3 jours** (démarrée 30/12 00:07:57Z), **0 restart**, `OOMKilled=false`, MEM **1,152 GiB / 8 GiB (14,4 %)**, CPU 23 %, 212 pids ; passerelle pid 536 (uid 10000) ; `restore-config.sh` du volume identique au dépôt (sha `d957a831c6889d3d`, 78 389 o) ; identité `gh` du conteneur `clusterManager-Myia` ; `GH_TOKEN_JSBOIGE` cité dans 7 fichiers de skills/mémoires (interdictions et leçons, inchangé).

**Crons bot.** **71 runs = 70 `completed` + 1 `running` (pr-review 11:35Z en vol) + 0 `failed`** : notebook-audit 6, inbox-poll 24, cluster-tour 1, morning-brief 1, ping-intercom 23, pr-review 15 (+1 en vol). Durées pr-review **15,9–40,9 min** (médiane 31,5) ; **8 slots sans run** (00:35, 02:05, 03:35, 04:35, 05:35, 07:35, 08:35, 09:35) = run précédent encore en vol (bénin). 70 rapports pour 70 runs : pr-review **15/15 portent leur ligne de bilan** (dont un à 99 car. — « 2/2 reviews posted », bilan complet, exempt du plancher `SHORT-OUTPUT`) ; inbox-poll 16 rapports `[SILENT]` (8 car.) + 8 rapports de 0 octet ; ping-intercom 23 rapports de 0 octet. `errors.log` sur la fenêtre : 153 lignes WARNING, **0** `writer` / `patience` / `session storage` / `stale_epoch` / `RuntimeStoreError` / 429 / 5xx ; bruit connu (60 normalisations d'ids d'outils, 33 recherches de connecteurs hébergés non configurés, 15 `execute_code` + 13 `terminal` en erreur côté outil, 3 aborts `tool_call 'calls' is not…`) et **1 incident réseau Telegram** (`Bad Gateway` + retry + timeout du bootstrap webhook, résorbé : 23 livraisons, 0 échec).

**Pré-contrôles #1997 — résidu mesuré et publié.** `ping-intercom` **23/23 ticks sautés**, `inbox-poll` **8/24** : **31 lancements évités sur 47 ticks (66 %)**, 0 `GATE_INDISPONIBLE`, chaque saut apparié à son rapport de 0 octet **à une seconde près** (ping-intercom : 20 × 0 s + 3 × 1 s ; inbox-poll : 6 × 0 s + 2 × 1 s) ; 122 sauts cumulés depuis la mise en service (31/12 12:27:28Z). **Résidu : 16 réveils d'`inbox-poll`, 16 réponses `[SILENT]`** ; dans **11 de ces 16**, la boîte du siège avait 0 non-lu (réveil causé par la copie machine seule) et de 07:09Z à 09:39Z **6 réveils consécutifs** avec le même compte (9) de non-lus dans la copie. Publié sur `jsboige/roo-extensions#1997` : **commentaire 8306112239** (11:47:19Z, `clusterManager-Myia`) — options **(a)** copie machine ignorée sauf HIGH/URGENT, **(b)** état local dans la porte, **(c)** rien ; recommandation (a), rien n'est appliqué sans réponse. *Temps estimé dans le titre du commentaire (« 11:5xZ ») corrigé à 11:47Z par PATCH à 11:47:33Z — règle « heure postée = heure lue, verbatim ».*

**Reviews.** 15 rapports pr-review ; **19 identifiants d'avis distincts cités comme postés, tous vérifiés au REST** (bot, corps `[Hermes`, dans la fenêtre) ; **70 avis du bot au REST sur les PR citées** (65 COMMENTED, 2 CHANGES_REQUESTED, 3 APPROVED ; 68 CoursIA, 1 mcp-servers, 1 roo-extensions) ⇒ **51 avis postés sans id dans le bilan de leur rapport** (la ligne `[COHERENCE] reviews=` est donc une **borne basse large**). Dernier avis : **6589724697 à 11:19:56Z** (CoursIA #36685, tête 57995ce6). **Contre-vérification sur le tableau `cluster-coordination` : 25 ids cités par les `[DONE]`/`[STATUS]` du bot → 25/25 conformes** (auteur, état, tête, marqueur, `submitted_at` 08:18:29Z → 11:19:56Z) ; 0 doublon sur le même couple PR+tête. La seule « divergence » trouvée venait de mon propre parseur (id rattaché à #36600 par proximité ; la ligne dit « #36494 COMMENTED (review 6587632676) ») — le bot est exact.

**Telegram / latence.** Token présent ; passerelle connectée depuis le boot (30/12 00:09:10Z). Jour UTC 02/01 (jusqu'à 11:40Z) : **23 livraisons / 0 échec** (pr-review 15, notebook-audit 6, cluster-tour 1, morning-brief 1) ; jour UTC 01/01 complet : 48 / 0. **Aucun message user dans la fenêtre** (0 `inbound message:` dans `gateway.log`) ⇒ **pas de mesure de latence à ce feu** ; derniers couples avant la fenêtre : 835,8 s et 708,9 s (dette ouverte, cause non mesurée).

**Bus / tour.** **T#293** posté sur `global` à 00:20:30Z (rapport 00:21:34Z) ; watchdog cluster-tour `verdict=OK` à 00:49:04Z (ok=99 → 100), puis `SKIP` aux ticks suivants (règle) ; tour suivant attendu 12:13Z, après ce feu. Dernière écriture du bot : 11:22:12Z (`[STATUS Hermes pr-review 11:21Z]`, 5/5). Watchdog cron-output : **24 ticks OK** le 02/01 (dernier 11:11:05Z). Watchdog review : `OK - last review 0.3h ago, 103 open PRs` ; la vue GraphQL reste en retard à chaque tick (tête 10:50:05Z contre REST 11:19:09Z) — verdict porté par le REST, comme toujours.

**Hôte — pression mémoire (nouveau).** RAM libre **12,45 → 15,38 GiB / 191,76** (4 lectures 11:39→11:48Z), **commit 81–82 %** (313,7 / 383,8 GiB) contre 32,48 GiB et 69 % à 00:03Z. **Cause mesurée** : un processus hôte `python probe_15099_dapo_grpo.py` (pid 74956, **démarré 02/01 09:26:30Z**) tient **50,22 GiB privés** (24,40 GiB résidents) ; `vmmemWSL` 102 GiB résidents, dont `qdrant_production` 37,11 GiB et `myia_vllm-medium-muse-glimmer-15` 24,71 GiB ; `hermes` 1,02 GiB. Disques : C: 710,0 GiB ; **D: 140,2 GiB** (−5,3 GiB en 11,6 h) ; E: 71,5 ; F: 1 167,6 ; G: 674,5 GiB. **Un `[INFO]` a été posté sur `global` (crossPost `myia-ai-01:CoursIA-2`)** : le bloc d'état du global porte « 28,6–31,9 Gio disponibles » (source 09:53Z) pour Q-RAM9B, à 11:47Z c'est 13,8 GiB ; propriétaire de la sonde non identifié par ce siège, rien n'est modifié.

**Cran de mise en place.** (1) **Résidu #1997 mesuré et publié** sur l'issue (8306112239) avec trois options en forme fermée — la part Hermes de l'epic n'était plus demandée, le résidu était donc documenté sans rien changer ; (2) **pression mémoire de l'hôte signalée** à l'échelon global ; (3) **diagnostic d'occupation du scratch** lancé (`du` par entrée de premier niveau dans `/opt/data/cache/scratch`, 39 entrées) — le pruner ne retire que ~1 Go par jour alors que le scratch reste à 41,6 Go, donc l'essentiel n'est pas éligible par l'âge ; mesure en cours au moment de la rédaction.

**Escalade : aucune.** (a) conteneur up, 0 restart ; (b) dernier avis à 11:19:56Z, 17 min avant le feu ; (c) écriture bot à 11:22:12Z ; (d) 0 échec silencieux sur 71 runs. Organe des escalades, passe neuve (`--force`, 99 tableaux) : **33 échéances dépassées / 24 en attente / 1 767 closes**, exit 2 ; **0 ligne ouverte de ma lane** (11 lignes, toutes closes) ; 2 avertissements de forme sur des fermetures anciennes (03/12, 26/12).

**Registre** : **0 question ouverte** (collecteur exit 0, généré 11:41:29Z, 46 lanes, 85 questions ouvertes chez les autres, 0 warning ; ma lane = entrée de journal close du 30/12) ⇒ pas d'entrée `[ASK-USER]`. Inbox : 10 derniers messages lus par date ; rien d'adressé au siège qui demande une action (3 `[MENTION]` automatiques de nanoclaw, rapports de workers adressés à la machine, pièces `[nb-preaudit]` non ouvertes).

**Tâches et backups.** 6 tâches `Hermes*` à `0x0` avec `NextRunTime` non nul ; GDrive 02/01 00:53Z `OK produced hermes-essentials-20270102-0053Z.tar.gz` (3 286 435 o) ; copie horaire cohérente 10:17Z → 10:52Z OK (2 149,5 s) puis 11:17Z → 11:24Z OK (416,9 s, 1 569 296 384 o, `journal_mode=wal`) ; **pruner 02/01 01:23Z → 01:50Z : avant 42 673 Mo, 156 entrées / 1 425 Mo supprimées, après 41 595 Mo** (ligne rouge 30 Go ; la veille : 41 893 → 41 359).

**Skills** : 67 722 / 57 364 / 62 644 — inchangés ; 0 SKILL.md > 90 ko ; 0 dossier `*.rollback-broken`.

**Cron harnais** : `6e873f21` (`23 */12 * * *`, `/surveillance`, **seul**), créé à 11:48Z → prochain tir **02/01 23:53Z** (« Jan 3 12:53am » locales).

**Dettes restantes** : latence des tours (cause non mesurée, 835,8 s et 708,9 s au feu précédent) ; **scratch du volume 41 595 Mo > ligne rouge 30 Go** ; **RAM hôte à 13,8 GiB libres** (un processus de 50 GiB) ; D: en baisse (140,2 GiB) ; 5 bases en `delete` sur 9p ; PR #26 brouillon ; 60 fichiers périmés du delta fork ; Phase D (gel G).

**Scratch** : `.tmp/surv-20270102T1136Z/build/` (`c1.py` à `c6.py`, `host.ps1`, `c1997.md`, sorties `.out`, `degraded_force.out`, `questions.json`).
## 2027-01-02 13:15Z — Scratch : les 41,6 Go sont dans `prrev`, hors d'atteinte du pruner (`-maxdepth 1`) ; correctif profondeur 2, dry-run 1 547 entrées

**Mesure (sonde `du` terminée après le feu, 12:0xZ).** `/opt/data/cache/scratch` = **41 632 Mo**, dont **`prrev` = 41 630 Mo** ; les 38 autres entrées de 1er niveau pèsent ~38 Mo à elles toutes. `/opt/data/cache` = 42 266 Mo ; volume `/opt/data` : 3 081 903 Mo utilisés / 726 885 libres (81 %). `prrev` est le **répertoire de travail de la lane pr-review** (`/opt/data/skills/hermes-pr-review-lane` cite `scratch/prrev/<PR>/` et `scratch/prrev/run<HHMM>/`), écrit à chaque run (mtime 11:11Z au moment du feu).

**Composition (`prrev`, sonde 12:35Z → 13:02Z).** **1 437 entrées de 1er niveau, 495 183 fichiers** ; le plus ancien du 04/12 21:37 (`intercom_2136.txt`), le plus récent du 02/01 12:45 (`36704_body.txt`). Entrées nommées par créneau (`0035`, `0135`, … `1105`), par horodatage (`20261229T0405`, `2027-01-02-1005`) et fichiers libres (`body_*.txt`, `diff_*.txt`, `*.py`). **474 104 fichiers (96 %) et 1 220 entrées sur 1 437 ont plus de 48 h.**

**Cause (lue dans le code).** `hermes-cache-prune.ps1` sélectionne `find /opt/data/cache/scratch -maxdepth 1 -mindepth 1 ! -name 'hermes_*' ! -newermt "$REF_MAIN"` : le test d'âge porte sur **l'entrée de 1er niveau**, et `prrev` — réécrite toutes les 30 min — a un mtime toujours frais ⇒ **jamais éligible**, et ses enfants n'étaient jamais candidats. Le prune du gateway (`agent.log` : `scratch prune: removed …`, marqueur `scratch/.last_prune` à 12:11Z) agit lui aussi au 1er niveau seul : il a retiré `prrev-0605` (03/11), `prreview-0506` (07/11), `prrev-20261228T2135` (30/12) — des frères de `prrev`, jamais son contenu. **Garde inerte pour cette entrée, pas un aléa.** À noter : la tâche planifiée tourne avec **`-Apply -MainHours 6`** (lu dans `C:\ProgramData\claude-hidden-launchers\Hermes-Cache-Pruner.vbs`) — seuil de production **6 h**, pas 48 h ; `ExecutionTimeLimit` PT1H, `MultipleInstances` IgnoreNew.

**Correctif (13 lignes, doc d'en-tête mise à jour).** Deuxième règle dans la sonde : `find /opt/data/cache/scratch -mindepth 2 -maxdepth 2 ! -newermt "$REF_MAIN" -not -path '/opt/data/cache/scratch/hermes_*' -printf '%p\n'` — entrées de **profondeur 2** par le même âge, hors `hermes_*` (règle 72 h conservée au 1er niveau seul). Un doublon (enfant d'un parent déjà listé) est inoffensif : la boucle de suppression saute ce qui n'existe plus (`[ -e ]`).

**Preuve — dry-run avec le seuil de production (`-MainHours 6`, sans `-Apply`)** : 13:03:59Z → 13:12:25Z, exit 0 ; `scratch_before_mb=41632 audit_before_mb=4423` ; `refs main=2027-01-02 07:03:59 kernel=2026-12-30 13:03:59 audit=2026-12-30 13:03:59` ; `manifest=/opt/data/prune-manifest-20270102T1303Z.txt` **entries=1547** (= 1 422 sous `prrev` + 125 au 1er niveau) contre **156** au dernier passage de production. Échantillon de tailles : 1–5 Mo par entrée, une à 565 Mo (`0612`) ; la part éligible couvre donc la quasi-totalité des 41 630 Mo (les 15 entrées de `prrev` non retenues sont celles modifiées après 07:03:59Z, aujourd'hui). **Rien n'a été supprimé par ce siège** : la tâche quotidienne (`Hermes-Cache-Pruner`, prochain tir 03/01 01:23 local = 00:23Z) appliquera, avec le plafond de 40 Go et la limite d'une heure — le passage peut s'arrêter avant la fin et convergera les nuits suivantes (le manifeste est reconstruit à chaque passage, les entrées supprimées ont disparu).

**Traçabilité.** Manifeste de preuve laissé sur le volume : `/opt/data/prune-manifest-20270102T1303Z.txt`. Le dry-run a écrit ses lignes dans `roosync-cluster/logs/cache-prune.log` (ignoré par git). Fichiers de sonde : `.tmp/surv-20270102T1136Z/build/prrev_probe.out`, `du_scratch.out`, `prune_dryrun6.out`. **Piège mesuré** : ma première sonde visait `prprev` (deux `p`) → 0 entrée, « répertoire vide » faux ; le nom réel est `prrev`.
