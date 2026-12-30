# Upstream Sync — 2026-12-29 (upstream v1.0.6)

**Demand:** user, 2026-12-29 13:18Z — « Note également qu'herme répond de façon très intermittente et a raté la plupart de mes derniers messages. Tu dois investiguer et lancer une MAJ upstream à la reprise pour essayer de fiabiliser tout ça. »
**Lane:** `myia-ai-01:hermes-agent` · **Branch:** `sync/2026-12-29` · **Seat:** ai-01 (Windows 11, Docker Desktop)
**Strategy:** merge, never rebase (precedent `upstream-sync-2026-12-03.md`).
**Cause of the intermittence (measured, RAPPORTÉE):** the Telegram conversation `20261023_232229_af540834` was **paused** since the 28/12 23:02Z boot (`unknown_execution` at session startup) — 7 user messages refused on 29/12, 6 unanswered. The remedy was the user's `/discard`; **v1.0.6 makes the pause visible — and, measured on the seat after the recreate (30/12 00:09Z), it also LIFTS it**: the startup recovery settles the lost turn as `interrupted (not replayed)` and recovers the session `ready`, so the next message is admitted (§5.2). `/discard` was not needed.

---

## 1. Before the merge

| Fact | Value |
| --- | --- |
| deployed image before | `hermes-agent:sync-20261203` (`fcc7a55bba2c`, v0.23.6, 4.75 GB) |
| seat branch before | `seat/ai-01` = `598a4768c47` |
| upstream merged | `NousResearch/hermes-agent` `main` @ `a892beb8c6c` (29/12 13:44:06Z), `pyproject` **1.0.6** |
| upstream commits merged | **18 203** (since `a789234d31`, 03/12 16:17Z) |
| host | **rebooted 29/12 13:32:31Z** (user request, to recover GPU card 1) — the seat came back at 13:34:16Z; this sync runs **after** the bot is back |

**Conflict surface computed BEFORE merging:** a trial merge (`git merge-tree --write-tree sync/2026-12-03 upstream/main`) predicted **5 conflicts**; the real merge produced exactly those — 3 *file-location* conflicts (`website/docs/**` renamed by upstream to `apps/docs/content/en/**`, the 3 Atropos docs) and 2 *content* conflicts (`pyproject.toml`, `tests/agent/test_subdirectory_hints.py`).

## 2. The commits of `sync/2026-12-29`

| Commit | Time (+0100) | Subject |
| --- | --- | --- |
| `e024a41a90e` | 15:35:21 | Merge upstream/main (v1.0.6, 18 203 commits) into sync/2026-12-29 |
| `c4ffc0d9407` | 15:37:19 | Merge seat/ai-01 into sync/2026-12-29 (77 seat commits) |
| `2fbe55dc8e2` | 15:41:48 | chore(seat): stamp 1.0.6+seat.20261229 |
| `8a35e8880c3` | 16:0x | fix(seat): rebase the native-volume store hotfix on upstream v1.0.6 (section 8d-ter) |

All four carry `Lane: myia-ai-01:hermes-agent` + `Co-Authored-By`. The branch is pushed
(`origin/sync/2026-12-29` = `8a35e8880c3`). This report is committed on `seat/ai-01` (the repo's
convention for sync reports) and merged into `sync/2026-12-29` afterwards.

**Conflict resolutions (hand-resolved, never blind):**

| path | resolution |
| --- | --- |
| `pyproject.toml` | `version = "1.0.6"` (upstream's) — the seat stamp is applied afterwards, in its own commit |
| `tests/agent/test_subdirectory_hints.py` | upstream's file (509 lines) **+** the fork's class `TestDeletedProcessCwd` (30 lines) appended — upstream rewrote that file on 28/12 (3 commits), the fork's regression test for the deleted-cwd guard is kept |
| 3 × `website/docs/**` → `apps/docs/content/en/**` | left at git's suggested new paths; the blobs are **identical** to the fork's copies (`0a5aa00f`, `81fc6539`, `7cce92a7`) — no content conflict, only a location one |

## 3. Our fork after the merge — measured residual delta

`git diff --numstat upstream/main...HEAD` on the branch: **169 files, 40 310 insertions, 4 deletions**.

**Seven files are genuine patches on files upstream still ships:**

| file | delta | what |
| --- | --- | --- |
| `Dockerfile` | +8 | CRLF strips on `s6-rc.d` and `cont-init.d`, `COPY docker/cont-init.d/013-roosync-restore`, `014-roosync-backup` |
| `docker/main-wrapper.sh` | +17/−2 | `.env` load, venv activation, cwd guard (s6 starts with `PWD=/root`) |
| `.gitattributes` | +4 | a 3-line comment + `.env.example text eol=lf` |
| `.gitignore` | +11 | the seat's secret and scratch rules (`.env.secrets`, `.tmp/`, `scratchpad_*`, `C:Users*`) |
| `agent/subdirectory_hints.py` | **+32/−1** | **`_resolve_working_dir`** — a gateway whose process cwd was deleted (cron review workdirs under a tmp prefix) must not die at tracker construction; `Path.resolve()` itself consults `os.getcwd()` on Windows, so the explicit-working-dir branch needs the guard too |
| `scripts/check_no_tmp_literals.py` | +5 | three seat `_BASELINE` entries (auto-merged with upstream's own additions) |
| `pyproject.toml` | +1/−1 | the stamp `1.0.6+seat.20261229` |

**The `agent/subdirectory_hints.py` patch was undocumented** until this measurement (it is not in
`patches-to-reapply.md`): upstream touched the same file on 28/12 — three commits
(`c9c2589326e`, `9acf2b99776`, `dd19baa90b8`) — so the merge kept **both** sides.

**111 paths are stale copies** — upstream deleted them, the fork keeps the last upstream version,
byte-identical (upstream's `environments/` (43), `roosync-cluster/` (35), `tools/` (6), `tests/` (5),
`.claude/` (9), `optional-skills/` (4), `contributors/` (4), `docker/` (2), plus `rl_cli.py`,
`.gitmodules`, `tinker-atropos`). **50 paths are fork-owned** (the `roosync-cluster/` tree, the
prompts, the cron guard, the docs). **No path of ours differs from an upstream file it still ships**
outside the seven above. (`.gitmodules`, also in the diff, is a **stale copy**: upstream shipped
it in the past, deleted it, and ours is byte-identical to its last version.)

## 4. The blocker: the `state.db` hotfix is void on v1.0.6

The seat's store lives in the **native Docker volume** `hermes-state` (`/opt/state/state.db`),
reached through the symlink `/opt/data/state.db` (migration of 27/12, tir 4). The gateway refuses
that layout **without** the 2026-12-26 hotfix on `gateway/run_runtime.py`: it resolves the store
path and raises `session authority database does not belong to the reserved profile /opt/data`
(refusal n° 2 of tir 3 — the ELOOP loop).

**Upstream v1.0.6 changed that file** (sha256 LF `0573bb4c91a30fc340feec70df37622a8ad4d8c27e23cd232f32f802f155deec`,
against `4d611493…` for the v0.23.6 file) and **kept** the control in `_build_profile_authority`.
The restore script applies a hotfix **only while the image file still carries its pre-hotfix
sha256** (§8d-bis) ⇒ on the new image it would skip, with a WARN, and the gateway would refuse its
store **at every boot**.

**Fix (this sync):** the same two hunks rebased on the v1.0.6 file, marker
`HOTFIX (seat/ai-01, 2026-12-29)`, patched sha256 `c8fc17a03959d8cebbb618795a966efd841669a83928b47a011f2e4e9b31a9fc`
(`roosync-cluster/hotfixes/20261229/`), plus **§8d-ter** in `hermes-restore-config.sh` (§8d-bis
stays, for the old image). The predicate the hotfix imports is unchanged upstream
(`persistence/sqlite/_state/dbfile.py:87 _is_operator_store_link`).

**The other two hotfixes of 23/12, measured against v1.0.6:**

- `persistence/sqlite/_holder.py` — **upstream fixed it** (`list_meta_prefix` now reads a literal
  prefix as an index-bounded range, `key_prefix_ranges_casefold`): the fork's patch is skipped
  (sha mismatch) and upstream's version applies — the same fix, plus case folding.
- `cron/github_review_guard.py` — fork-owned; the branch already carries the patched content
  (sha `83db8dba…`, marker present) ⇒ §8d sees the marker and does nothing.
- `tools/results.py` — **upstream rewrote the spillover sweep** (digest-suffixed names, read-only
  reference scan, delete only what no message references, keep what is unknown). The fork's 23/12
  patch ("return 0, delete nothing") is **not** rebased: its motivation was the 9p lock contention,
  which the native-volume migration removed for `state.db`. **The sweep becomes active again** — to
  be measured on a real WAL copy before the recreate (§7).

## 5. Deployment (executed 30/12 00:07:57Z by `myia-ai-01:Maintenance` — §5.2 holds the measured result)

| Step | State |
| --- | --- |
| image build | **DONE** — `hermes-agent:sync-20261229`, id `c7e6ebca873a`, **6.01 Go** (the old image is 4.75 Go: v1.0.6 carries more), built 29/12 16:01:52Z with the buildx builder `hermes-sync` (docker-container driver, **capped to 6 CPU / 16 Go** so the vllm instrumented GPU test keeps the host); log: `.tmp/reprise-20261229T1344Z/build-20261229.log` |
| image content | stamp `version = "1.0.6+seat.20261229"` ✓ ; `/etc/cont-init.d/` carries `013-roosync-restore` + `014-roosync-backup` ✓ ; the Anthropic SDK module the §8c patch monkeypatches is present (`anthropic/lib/streaming/_messages.py`, SDK still pinned **0.125.0**, unchanged upstream) ✓ |
| preservation backup | **DONE** 29/12 17:18–17:23Z, additive folder on the GDrive share (`hermes-backups\pre-sync-20261229\`): coherent base gz 461 001 943 o (sha256 `a9e399e6…`), essentials tar 3 241 820 o (sha256 `f8014e03…`), `MANIFEST.txt`; Maintenance re-read it present before the gesture (RAPPORTÉ, its post of 00:07:30Z) |
| rehearsal | **PASS** (`roosync-cluster/scripts/hermes-sync-rehearsal.py`, scratch home + scratch native volume, no secrets, no Telegram). Phases 1-3 (29/12 17:11-17:13Z, scratch `sync-rehearsal-20261229j`): phase 2 (new image, native volume) **PASS** — tick, §8d-ter **applies** the rebased hotfix, §8d-bis skips as expected, `lien et cible appartiennent a hermes (uid 10000)`, the opener **switches the base to WAL** (`on-disk journal_mode was delete and has been switched to WAL`), `state.db` **absent** from the boot's cross-VM labels, header bytes 18-19 = `2 2`, sidecars present, **0** `asyncio.run.exception`, `verify_hotfix.py` **as root (5/5 shapes) and as the gateway uid (3/3)**; phase 3 (old image on the same base) **PASS** — tick, no JSONL fallback, 0 exception ⇒ **the rollback by image is real**. Phase 5 (29/12 17:13-17:15Z, scratch `sync-rehearsal-20261229k`) on a **copy of the seat's real 1.53 GB coherent backup**: new image **PASS** (tick **50 s** after start, WAL, sidecars, 0 exception, no store migration line — only the config schema 0 → 64), old image on the result **PASS** (tick **40 s**, no fallback) ⇒ the cut costs about a minute and the schema survives the round trip. The upstream hourly spillover sweep, measured on copies only: `retention_hours 336` (the seat's `sessions.retention_days` = 14), reference scan **36.1 s** over the 1.53 GB coherent backup (20 253 referenced names), sweep **231.8 s** over the reproduced archive set (20 481 files) removing **68** archives (1 301 + 82 files are older than 14 days, the other 1 315 are still referenced → kept). The sweep runs in the **housekeeping thread** (`gateway/run_housekeeping_disk.py` → `_housekeeping_chore`), not in the asyncio loop ⇒ it does not re-create the 23/12 freeze mechanism (that one was the 9p lock, removed by the native-volume migration). |
| container recreate | **DONE by `myia-ai-01:Maintenance`** (not by this lane) — answer to the closed-form request: DM 00:03Z, **choice (a)**; short cut announced on its dashboard at 00:07:30Z; new container `StartedAt` **30/12 00:07:57Z**; the old one is kept as `hermes-pre-sync-20261229` (restart `no`) |
| hotfix deposit | **DONE** before the recreate — read on the volume at 00:10Z: `/opt/data/roosync-hotfixes/20261229/run_runtime.py` sha256 `c8fc17a0…`, `restore-config.sh` sha256 `d957a831…` (LF) |
| verification after | **DONE** by this lane, read-only, 00:09:46–00:12Z: every check of the deployment note's §3 held (table in §5.2). Two statements of this document were **refuted** by the gesture and are corrected in §5.2: the Telegram pause is **lifted** by v1.0.6, and `docker stop` (10 s) kills the gateway before its 30 s drain ends |

### 5.1 What the rehearsal had to get right before its verdict meant anything

Nine passes ran (16:05 → 17:15Z). The first six produced verdicts that were **artefacts of the
harness**, not facts about the image; each is listed here because the same trap awaits the next
rehearsal on this seat.

| # | Time (UTC) | Symptom | Cause (measured) | Fix in the harness |
| --- | --- | --- | --- | --- |
| 1 | 16:05 | phase 1 container `exited 1` | no provider configured → first-run guard refuses a non-TTY boot | stub writes a minimal `config.yaml` (dummy `custom` provider on a closed local port) |
| 2 | 16:08 | `exited 2` | `unsafe_control_permissions`: a fresh Windows bind mount reads `0777`; **the check already existed in v0.23.6 and the live seat passes it** (`700 hermes:hermes`) | stub mirrors the live mode (`chown hermes:hermes`, `chmod 700`) |
| 3 | 16:18 | `exited 0`, all three phases | the image has **no default CMD**; without `gateway run` the wrapper starts the interactive CLI, which exits 0 without a terminal | the run line carries `gateway run`, as the live container does |
| 4 | 16:21 | no tick in 420 s while the gateway was up | the scheduler line is written to `/opt/data/logs/gateway.log`, **never** to `docker logs` | probe reads that file |
| 5 | 16:40 | "tick after 0 s", checks on a container 1 s old | the tick line of the **previous** boot was still in the log | the probe reads past the pre-boot offset **and** keeps only lines stamped after the container's `StartedAt` (UTC) |
| 6 | 16:43 | link not posed, no WAL | the phase-1 **ordinary file** was left in place; §8e never touches an ordinary file | phase 1 mirrors the migration script: base renamed and kept, `ln -s` + `chown -h 10000:10000` |
| 7 | 16:46 | neither image ticks: `state.db is not writable: directory /opt/state is read-only for this user` | Docker creates a named volume root as `root:root 755`; the live seat's `/opt/state` is `10000:10000 770` | volume root handed to the gateway uid |
| 8 | 17:01 | `wal_held = False` on a base proven in WAL | the descriptor probe samples one instant and the gateway opens its handles on demand — **the live seat, WAL proven at tir 4, showed 0 descriptor at 17:05Z** | verdict rests on durable facts: the opener's own line, header `2 2`, sidecars, no cross-VM label |
| 9 | 17:08 | `header_wal = False` | `od` wrapped the 20-byte header on two 16-byte lines | one line of 20 values (`-w20`) |

Limits of the proof, stated: the real-base pass (phase 5) ran on a **stub home** (no sessions, no
skills, no MCP, no Telegram) with the real base alone, so it measures the store's opening and the
schema round trip, not the live seat's full boot; and the descriptor probe is informational only.

### 5.2 The deployment as executed (30/12 00:07:57Z) — read-only post-checks by this lane

`myia-ai-01:Maintenance` answered the closed-form request of 29/12 17:24Z (DM 00:03Z: **choice
(a)**, "I recreate this cycle, outside the tick, after reading `DEPLOY.md` in full"), announced
the short cut on its dashboard at 00:07:30Z and recreated the container. Everything below was
**measured by this lane, read-only, between 00:09:46Z and 00:16Z**.

| # | Check (deployment note §3) | Result |
| --- | --- | --- |
| — | container | image `hermes-agent:sync-20261229`, `StartedAt` 00:07:57Z, **0 restart**; the old container kept as `hermes-pre-sync-20261229` (`Exited (137)`, restart `no`) |
| — | files on the volume | `restore-config.sh` sha256 `d957a831…`, `roosync-hotfixes/20261229/run_runtime.py` sha256 `c8fc17a0…` — the deployment note's values |
| 1 | hotfix lines | read in **`docker logs`** (the restore script writes to stdout, not to `gateway.log`): `hotfix 20261229 run_runtime.py applied to /opt/hermes/gateway/run_runtime.py`; `hotfix 20261226 run_runtime.py SKIPPED` (expected on the new image); the `_holder.py` and `results.py` hotfixes **skipped** because upstream fixed both files (§4); **0** `asyncio.run.exception`, **0** "reserved profile" |
| 2 | scheduler line | `/opt/data/logs/gateway.log`: `Cron scheduler will tick 1 profile(s): ['default']` at **00:09:13Z**, 76 s after `StartedAt` |
| 3 | WAL, durable proofs | header bytes 18-19 = `2 2`; `state.db-wal` (60 077 872 o) and `state.db-shm` present, owned `10000:10000`; no cross-VM line for `state.db` at this boot |
| 4 | volume root | `/opt/state` = `10000:10000 770`; link `/opt/data/state.db -> /opt/state/state.db` owned `10000:10000` |
| 5 | Telegram | connected 00:09:10Z; **the pause is lifted** (correction 1 below) |
| 6 | jobs | `jobs.json` intact: 8 jobs, same ids; the first two runs on the new image (`hermes-inbox-poll`, `ping-intercom`, 00:09:15Z) completed |
| 7 | spillover sweep | reactivated by upstream; first hourly passage to be read at the next surveillance fire |
| — | store exceptions since the boot | **0** (`RuntimeStoreError`, `stale_epoch`, `not writable`, `asyncio.run.exception`) |

**Two statements of this document were refuted by the gesture and are corrected here.**

1. **The Telegram pause does not survive v1.0.6.** At 00:09:13Z the new gateway logged
   `Lost chat turn b687bdca… on session 20261023_232229_af540834 settled interrupted (not
   replayed); telling the chat`, then `Native session startup recovery 20261023_232229_af540834
   (/opt/data): ready`. An inbound Telegram message at 00:09:13,577Z was **admitted**: a turn
   started on that session (preflight compression, ~203 634 tokens, at 00:11:03Z) and **0**
   `paused: unknown_execution` line was written since the boot. Under v0.23.6 the same recovery
   ended in `unknown_execution` and refused every message (7 on 29/12). The document said
   "visible but not lifted"; the measurement says **lifted** — **`/discard` was not needed**.
2. **`docker stop` kills the gateway before its own drain ends.** The gateway drains in-flight
   cron jobs for up to 30 s (`cron_drain_timeout=30s`) but `docker stop` sends SIGKILL after 10 s:
   the old container exited **137** and the new gateway logged the previous life as "exited
   UNCLEANLY". The pr-review run started at 23:35:42Z was **cut** (`failed` / `interrupted`,
   32 min in flight; two of its five reviews were already posted — 6553074556, 6553122024 — the
   other three return to the pool at the next tick). The deployment note now carries
   `docker stop -t 60 hermes`.

Counters read at 00:12Z in `cron/executions.db` (SUPPOSÉ for the cause): 1 001 rows before the
gesture, 1 000 after although two runs had been added — three old rows were pruned (retention of
the new scheduler).

## 6. What changed upstream that matters for this seat (v1.0.6 vs v0.23.6)

| upstream commit | what | consequence here |
| --- | --- | --- |
| `00acf2946aa` | a startup **warning** when a conversation is blocked at session startup | the user will finally *see* why the bot answers intermittently |
| `8cc10e9d128` + `425d42affb4` | **re-notify every 900 s** a blocked conversation (`gateway/session_ingress.py:282`) | a real hold stops being silent; it does **not** stop being a hold. On this seat no hold remained after the recreate: the session recovered `ready` (§5.2) |
| `c46d33ad224` | a conversation is paused only on a **real hold** | the startup-recovery state (`unknown_execution`) is *not* a hold — **measured 30/12 00:09Z**: v1.0.6 settles the lost turn as `interrupted (not replayed)` and recovers the session **`ready`**; the pause that refused every message under v0.23.6 no longer occurs (§5.2) |
| upstream `list_meta_prefix` | index-bounded prefix read | the 23/12 hotfix #1 becomes unnecessary (§4) |
| upstream `tools/results.py` | spillover sweep rewritten | the hourly sweep reactivates (§4, §7) |

## 7. Open findings and risks (measured before the recreate)

1. **The hourly spillover sweep deletes again — measured on copies (29/12 16:09–16:14Z).**
   Upstream deletes archive files under `cache/spillover` and `cache/pruned` older than the
   session retention window **when no message references them** (unknown ⇒ keep). On the seat's
   real archive set (19 922 `pruned` + 559 `spillover` = 20 481 files, reproduced as empty
   placeholders with the same names and mtimes) and the seat's coherent backup as the store:
   `retention_hours 336`, reference scan 36.1 s, sweep 231.8 s, **68 files removed** (1 383 are
   older than 14 days; 1 315 of those are still referenced and kept). The sweep runs in the
   **housekeeping thread**, so the asyncio loop is not blocked; the other hourly chores wait
   ~4 min behind it. The pre-recreate backup covers both directories (proof of preservation).
2. **The gateway refuses a home writable by another user** — `hermes_cli/gateway_runtime_discovery.py::_private_node`
   (`unsafe_control_permissions`: "chmod go-w /opt/data"). The check **already existed in
   v0.23.6** and **the live seat passes it**: `/opt/data` is `700 hermes:hermes` (measured 29/12
   16:1xZ). It is not a blocker here, but any rehearsal on a **fresh** Windows bind mount reads
   `0777` and the boot exits 2 there (measured twice, 16:05Z and 16:08Z) — the rehearsal mirrors
   the live mode.
3. **Schema round trip — measured, the rollback by image is real.** On a copy of the real 1.53 GB
   base the new image ticks 50 s after start with no store migration line, and the old image
   (`sync-20261203`) reopens the result 40 s after start without falling back to JSONL (§5). The
   preservation backup stays mandatory: it is the rollback for a failure that is not the schema.
4. **The store opener now refuses a directory the gateway uid cannot write** — `persistence/sqlite/_state/repair.py:594`
   ("`state.db is not writable: directory /opt/state is read-only for this user`"). The check is on
   the **directory** of the volume, not on the file. The live `hermes-state` root is `10000:10000 770`
   (measured 29/12 17:00Z) and a volume keeps its ownership across a recreate — but **a recreated
   container must mount the existing volume `hermes-state`, never a fresh one**, and the post-checks
   read `/opt/state`'s ownership when the gateway does not come up.
5. **The image has no default CMD.** A container started without the explicit `gateway run`
   command exits 0 a minute after boot ("Input is not a terminal"), s6 bringing the whole tree
   down. The `docker run` line in the deployment note carries it; the migration script's recreate
   line carries it too.
6. ~~**The Telegram pause survives the upgrade** until the user sends `/discard`; the upgrade does
   not substitute for it.~~ **Refuted by the gesture (30/12 00:09Z, §5.2):** v1.0.6 recovers the
   session `ready` and admits the next message; `/discard` is no longer needed.
7. `check-review-bodies.py` on the seat exits 2 (GraphQL contributions view lagging) — pre-existing,
   the verdict is carried by the REST cross-check.

## 8. Rollback

- The image `hermes-agent:sync-20261203` (and `sync-20261118`) are kept; the rollback is the image
  path, as on 03/12 — **the schema round trip is now measured** (§5, phase 5: the old image reopens
  the migrated real base, tick 40 s, no fallback).
- The **preservation backup** is the second line: it is the only rollback for a failure that is not
  the schema (a broken script, a wrong volume, a lost link).
- The old container is kept stopped and renamed before the recreate (as on 03/12: `hermes-pre-sync-…`),
  restart policy `no` — two pollers on the same bot token are forbidden.

## 9. Not done in this cycle (deliberately)

- **The recreate of the `hermes` container** — not by this lane: it belongs to
  `myia-ai-01:Maintenance`, which executed it on **30/12 00:07:57Z** after this lane's closed-form
  request (§5.2).
- **Deleting the 111 stale paths** — no deletion without a preservation proof; the upstream
  sync precedent (03/12) kept them too.
- **Merging `sync/2026-12-29` into `seat/ai-01`** — the branch is pushed; the merge stays a
  coordinator's call, as on 03/12.
