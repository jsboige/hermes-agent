# Upstream Sync — 2026-12-29 (upstream v1.0.6)

**Demand:** user, 2026-12-29 13:18Z — « Note également qu'herme répond de façon très intermittente et a raté la plupart de mes derniers messages. Tu dois investiguer et lancer une MAJ upstream à la reprise pour essayer de fiabiliser tout ça. »
**Lane:** `myia-ai-01:hermes-agent` · **Branch:** `sync/2026-12-29` · **Seat:** ai-01 (Windows 11, Docker Desktop)
**Strategy:** merge, never rebase (precedent `upstream-sync-2026-12-03.md`).
**Cause of the intermittence (measured, RAPPORTÉE):** the Telegram conversation `20261023_232229_af540834` has been **paused** since the 28/12 23:02Z boot (`unknown_execution` at session startup) — 7 user messages refused on 29/12, 6 unanswered. The remedy is the user's `/discard`; **upstream v1.0.6 makes the pause visible but does not lift it** (see §6).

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

## 5. Deployment (in progress at the time of writing)

| Step | State |
| --- | --- |
| image build | **DONE** — `hermes-agent:sync-20261229`, id `c7e6ebca873a`, **6.01 Go** (the old image is 4.75 Go: v1.0.6 carries more), built 29/12 16:01:52Z with the buildx builder `hermes-sync` (docker-container driver, **capped to 6 CPU / 16 Go** so the vllm instrumented GPU test keeps the host); log: `.tmp/reprise-20261229T1344Z/build-20261229.log` |
| image content | stamp `version = "1.0.6+seat.20261229"` ✓ ; `/etc/cont-init.d/` carries `013-roosync-restore` + `014-roosync-backup` ✓ ; the Anthropic SDK module the §8c patch monkeypatches is present (`anthropic/lib/streaming/_messages.py`, SDK still pinned **0.125.0**, unchanged upstream) ✓ |
| preservation backup | to do before the recreate (`hermes-essentials-<stamp>.tar.gz` on the GDrive share) |
| rehearsal | **in progress** (`roosync-cluster/scripts/hermes-sync-rehearsal.py`, scratch home + scratch native volume, no secrets, no Telegram). Measured so far: §8d-ter **applies** the rebased hotfix on the new image and §8d-bis skips as expected; `verify_hotfix.py` inside the new image passes **as root (5/5 shapes) and as the gateway uid (3/3)**; the upstream hourly spillover sweep, measured on copies only: `retention_hours 336` (the seat's `sessions.retention_days` = 14), reference scan **36.1 s** over the 1.53 GB coherent backup (20 253 referenced names), sweep **231.8 s** over the reproduced archive set (20 481 files) removing **68** archives (1 301 + 82 files are older than 14 days, the other 1 315 are still referenced → kept). The sweep runs in the **housekeeping thread** (`gateway/run_housekeeping_disk.py` → `_housekeeping_chore`), not in the asyncio loop ⇒ it does not re-create the 23/12 freeze mechanism (that one was the 9p lock, removed by the native-volume migration). |
| container recreate | **not by this lane** — the container belongs to `myia-ai-01:Maintenance`; `-v hermes-state:/opt/state` is mandatory |
| hotfix deposit | `/opt/data/roosync-hotfixes/20261229/run_runtime.py` (LF bytes) **before** the recreate |
| verification after | gateway, Telegram (pause lifted?), `unknown_execution` lines, `check-review-bodies.py`, watchdog format drift, `results.py` sweep behaviour |

## 6. What changed upstream that matters for this seat (v1.0.6 vs v0.23.6)

| upstream commit | what | consequence here |
| --- | --- | --- |
| `00acf2946aa` | a startup **warning** when a conversation is blocked at session startup | the user will finally *see* why the bot answers intermittently |
| `8cc10e9d128` + `425d42affb4` | **re-notify every 900 s** a blocked conversation (`gateway/session_ingress.py:282`) | the pause stops being silent; it does **not** stop being a pause |
| `c46d33ad224` | a conversation is paused only on a **real hold** | the startup-recovery pause (`unknown_execution`) is *not* a hold — it stays until `/discard` |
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
3. **Schema migration on a 1.44 GB base.** v0.23.6 → v1.0.6 migrates the store at boot; if the
   migration is forward-only, the old image can no longer open the migrated base ⇒ the rollback
   path (image `sync-20261203`) must be tested by the round trip (§5, phase 3).
4. **The Telegram pause survives the upgrade** until the user sends `/discard`; the upgrade does
   not substitute for it.
5. `check-review-bodies.py` on the seat exits 2 (GraphQL contributions view lagging) — pre-existing,
   the verdict is carried by the REST cross-check.

## 8. Rollback

- The image `hermes-agent:sync-20261203` (and `sync-20261118`) are kept; the rollback is the image
  path, as on 03/12 — **subject to risk 2** (the schema migration).
- The old container is kept stopped and renamed before the recreate (as on 03/12: `hermes-pre-sync-…`),
  restart policy `no` — two pollers on the same bot token are forbidden.

## 9. Not done in this cycle (deliberately)

- **The recreate of the `hermes` container** — it belongs to `myia-ai-01:Maintenance`; this lane
  only prepares the image, the hotfix and the measurements.
- **Deleting the 111 stale paths** — no deletion without a preservation proof; the upstream
  sync precedent (03/12) kept them too.
- **Merging `sync/2026-12-29` into `seat/ai-01`** — the branch is pushed; the merge stays a
  coordinator's call, as on 03/12.
