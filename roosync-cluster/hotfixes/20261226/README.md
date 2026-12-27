# 2026-12-26 — `state.db` on a native Docker volume: two refusals in the image, and the hotfix (seat ai-01)

**Trigger:** tir 3 of the migration (Maintenance's script, launched 15:25:48Z with `-Apply
-QuietWaitSeconds 5400`, no job paused).

## Symptom

The new layout was posed at 16:38:42Z (`/opt/data/state.db -> /opt/state/state.db`, old base renamed)
and the container recreated with `hermes-state:/opt/state` at 16:38:44Z. The gateway then crashed
**36 times in 14 minutes** (`gateway.start` 16:39:15.80Z → 16:53:26.30Z, 36 `asyncio.run.exception`),
every time on:

```
RuntimeError("/opt/data/state.db did not open: OSError: [Errno 40] Too many levels of symbolic links: '/opt/data/state.db'")
```

At 900 s the script's own `throw` fired, its `trap` rolled the seat back (16:53:45.98Z), Telegram was
healthy again at 16:54:50.964Z. **Bot outage: 16 min 47 s**, on the old layout again.

## Measured root causes — two, in series

**1. The link's owner.** The store opener accepts a `state.db` symlink only when the link AND its
target belong to the process euid (`persistence/sqlite/_state/dbfile.py:86 _is_operator_store_link`,
"A link or target owned by anyone else is refused as planted (#109857)"; used by
`refuse_planted_state_db_link` and by `persistence/sqlite/_holder.py:189-196`, the `#145075`
exception, which raises `ELOOP` otherwise). The script posed the link **as root**: link uid 0 ≠ 10000.
Reproduced on a scratch copy: root-owned link → the identical `OSError: [Errno 40]`;
`chown -h 10000:10000 <link>` → accepted, header `2 2`; a link created as uid 10000 → accepted.

**2. The gateway's authority check.** With the link accepted, the real gateway still refused (found
17:28Z by starting the real gateway on a scratch model): `gateway/run_runtime.py::_build_profile_authority`
computes `owner = Path(store_location(scope)).resolve().parent` and raises
`session authority database does not belong to the reserved profile /opt/data` when it differs from
the home. A store at `/opt/state/state.db` resolves to `/opt/state` ≠ `/opt/data`.

**What the 24/12 proof had not exercised:** it called the image's `path_on_cross_vm_fs()` on a copy
and opened the copy with `open_persistence`. It never started the gateway, and never through a link
posed by root. Both refusals were outside what it measured.

## Fix

- **Link owned by the gateway user.** `hermes-migrate-state-db-volume.ps1` poses the link then
  `chown -h <uid of hermes>:<gid>`; `hermes-restore-config.sh` §8e re-asserts it at every boot
  (cont-init runs as root) and prints the owners it reads.
- **This hotfix — `gateway/run_runtime.py`.** `_build_profile_authority` trusts exactly the link the
  opener already accepts: same predicate, plus `S_ISLNK` (the opener's callers test it before calling
  `_is_operator_store_link`, which compares owners only). Any other path keeps the original control.

```python
def _hf26_operator_store_link(location) -> bool:
    import os
    import stat
    try:
        st = os.lstat(location)
        if not stat.S_ISLNK(st.st_mode):
            return False
        from persistence.sqlite._state.dbfile import _is_operator_store_link
        return _is_operator_store_link(Path(location), st)
    except (OSError, ImportError):
        return False
...
        if location is not None and _hf26_operator_store_link(location):
            owner = home
        else:
            owner = (persistence.scope.profile_dir if location is None
                     else (await asyncio.to_thread(Path(location).resolve)).parent)
        if owner != home:
            raise RuntimeError(...)
```

| file | sha256 original (image `sync-20261203`) | sha256 patched |
|---|---|---|
| `gateway/run_runtime.py` (44 324 o) | `4d61149381934bfc24bfcf2b51e1fb9cbce1a1b562c8037bce565be2b3b147b8` | `e735aac6ad18ee48ab0faa4a72e4d2dfec78926e4e0ea9c682c7fe2bfc2d0662` (45 453 o) |

*Rejected on the way:* the first version (sha `ce83ee6d…`) called the opener's predicate without
`S_ISLNK` and answered True for an ordinary file of this uid — it would have skipped the authority
check for any own store reached through a symlinked parent directory. Caught by `verify_hotfix.py`
at 18:53Z, before any rehearsal of the migration script.

## Proofs

All on scratch copies. The live container and the live volume were not touched.

| rehearsal | what ran | result |
|---|---|---|
| v3 (17:28Z) | real gateway, `--entrypoint sh` + `s6-setuidgid hermes hermes gateway run`, link owned by uid 10000, **no** hotfix | refused: `session authority database does not belong to the reserved profile /opt/data` |
| v4 (17:41Z) | same + hotfix, **real 1.46 GB copy** in a native volume | `Cron scheduler will tick` 17:41:38Z (22 s after start); gateway holds 6× `state.db`, 1× `-shm`, 3× `-wal`; cross-VM warnings for `cron/executions.db` and `kanban.db` only; 0 lock / patience / epoch error |
| v6 (17:50Z) | the gate's open/close while stopped, then the gateway | `Cron scheduler will tick` 17:50:54Z |
| **T7 (18:23Z) and T7b (18:57Z)** | **the image's real entrypoint** (s6-overlay boot, cont-init, CMD `gateway run`), scratch home without secrets, real copy, restore stub carrying the verbatim sections 8d / 8d-bis / 8e | `hotfix 20261226 run_runtime.py applied`; `state.db : lien et cible appartiennent a hermes (uid 10000)`; `[stage2] Warning: refusing chown through symlinked path /opt/data/state.db — continuing` (the upstream boot hook leaves the link alone); `Cron scheduler will tick` at 18:23:53.987Z and 18:57:24.529Z (32 s and 24 s after `docker run`); gateway pid holds 6× `/opt/state/state.db`, 1× `-shm`, 3× `-wal`; cross-VM warnings for `cron/executions.db`, `kanban.db`, `response_store.db`, `runs_idempotency.db` — **none for `state.db`**; 0 `asyncio.run.exception` |

`verify_hotfix.py` (run inside the image, 18:58Z): as root 5/5 shapes, as uid 10000 3/3 — the hotfix's
decision equals the opener's (`S_ISLNK` and its predicate) on an ordinary file, an operator link, a
dangling link, a link owned by another uid, a link to a file owned by another uid; negative control:
the unpatched image file fails the fingerprint check.

## Rehearsals of the migration script itself (`-Apply`, Windows PowerShell 5.1, 19:05–19:18Z)

Four runs of `hermes-migrate-state-db-volume.ps1 -Apply` on scratch homes: byte-identical copies of the
two scripts + the hotfix, a **stub** restore script carrying the verbatim sections 8d / 8d-bis / 8e, a
fake `cron/executions.db`, a 352 KB fake `state.db`, a scratch volume pre-seeded with a stale
`state.db-wal`, the real image entrypoint and gateway (no secrets, no Telegram token). Launched from
pwsh 7 through `Start-Process powershell.exe -File` — the shooter's launcher, so the 5.1 parser and
argument passing are the ones exercised. Evidence dirs kept under
`C:\Users\MYIA\hermes-backups\scratch-linktest-20261226T1707Z\mig-<variant>\evidence\`.

| variant | what it exercises | result (measured) |
|---|---|---|
| `ok` | nominal | **exit 0 in 206 s** (19:05:28 → 19:08:54); gate `PORTE : OK`; recreate StartedAt 19:05:50.743Z, `Cron scheduler will tick` 23 s later (19:06:13.795); verdict **`WAL VU PAR LA PASSERELLE`** — gateway pid holds 5× `/opt/state/state.db`, 1× `-shm`, 3× `-wal`, link uid 10000, hotfix marker 2 lines, cross-VM warnings for `cron/executions.db`, `kanban.db`, `response_store.db`, `runs_idempotency.db` and **none for `state.db`**; 0 exceptions; the stale `state.db-wal` moved aside (`state.db-wal.stale-…`); `telegram_healthy=False` (scratch home, expected) |
| `ok-killed` | script process killed 5 s after the recreate (19:10:04.545Z, StartedAt 19:09:59.339Z), gateway healthy | guardian: « conteneur en cours sans verdict ni repli du script : observation » → at 19:13:03Z « passerelle stable (up (pid 262 pgid 262) 180 seconds ; morts : 0) : le bot tourne sur la disposition migree, rien a faire - verdict a lire par l'operateur »; container left on the migrated layout, 0 exceptions, tick 19:10:22.300Z |
| `eloop` | the tir 3 mode: the stub's `_state_link_to_hermes` sabotaged to `chown -h 0:0` so the **gate passes** (link posed uid 10000) and the **boot** re-owns the link → ELOOP loop; script alive | at **3 uncaught exceptions** (threshold 2) the wait throws (line 697), `failure.txt` 19:15:06.393Z, `Restore-OldLayout` → container relaunched without the volume at 19:15:07.78Z, tick 19:15:32.163Z; **exit 1, 72 s from launch to relaunch** (tir 3: 15 min 42 s from stop to rollback) |
| `eloop-killed` | same crash loop, script killed 17 s after the recreate (19:17:00.668Z, StartedAt 19:16:43.645Z; 1 death then) | guardian 19:17:02Z observation → 19:17:14Z « passerelle morte 2 fois depuis la recreation … retour a l'etat d'avant » → container removed, link removed, old base restored, previous `restore-config.sh` restored, container recreated without the volume at 19:17:16.5Z, tick 19:17:42.224Z; the counter read 2 deaths in s6 `death_tally` (14 bytes) |

Proved by these runs: the gate, the re-owning boot, the 2-exception abort and the guardian's new branch,
each on the real entrypoint. **Not** exercised: the real restore script's sections 1–8c (secrets, networks,
MCP), the bot's Telegram path, and the failure rate of real runs (no real cron was consumed).

## Rehearsal of the whole tir-4 protocol (`hermes-migration-rehearsal.ps1`, 27/12, Windows PowerShell 5.1)

The coordinator made three conditions part of attempt 4 (roo-extensions #5843): pauses that survive the
stop, the target lane's inbox read before the gesture, the real opener tested. `hermes-migrate-state-db-volume.ps1
-Apply` now refuses to start — and refuses again at the instant of the stop — while any of them is
missing, and `hermes-migration-rehearsal.ps1` replays the whole protocol on a scratch copy of the seat:

- per variant, a scratch home under `C:\Users\MYIA\hermes-backups\migration-rehearsal\run-<stamp>-<variant>\`
  (byte-identical copies of the scripts, the hotfix, a **stub** restore script carrying the verbatim
  sections 5 / 8d / 8d-bis / 8e, a fake bus token only), a scratch container `hermes-rehearsal-<variant>`
  (`--memory 2g --memory-swap 2g --pids-limit 512`) and a scratch state volume; no secret, no Telegram;
  the bases are created by the image's own gateway (two-phase boot), never by hand;
- `ok`, `launcher` and `eloop` start with the state volume **already holding a stale copy and its
  sidecars**, which is production's state at attempt 4 (the volume was created at tir 2);
- `launcher` runs the shooter's real path (`-Apply -OpenerProof`, no `-Rehearsal`) on the three scripts
  converted to **CRLF** — the shape of a fresh checkout — with the proof produced on the LF bytes;
- every container that boots the real entrypoint is **created without running**, its binds **read back
  from Docker**, and started only if they are exactly the scratch home (incident of 01:14Z: a
  `${home}` in a PowerShell string is the automatic `$HOME` — five scratch gateways ran on the root of
  the user profile; 43 entries moved aside, never deleted);
- a parity test opens each series: the bind canonicalisation of the three scripts, extracted by AST,
  must agree on 10 inputs, equate the two spellings of one path and refuse any other directory —
  Docker Desktop returns a Windows bind source as `C:\path` or as `/run/desktop/mnt/host/c/path`,
  intermittently (series of 04:26Z: 2 Windows forms and 3 VM forms in 5 recreations; before the fix,
  2 of the 15 recreations of the migration path were refused for that reason alone).

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File <repo>\roosync-cluster\scripts\hermes-migration-rehearsal.ps1 -Variant all -Apply
```

Twelve variants: `ok`, `launcher`, `eloop`, `ok-killed`, `eloop-killed`, `noholds`, `inbox-new-letter`,
`inbox-wrong-box`, `inbox-urgent`, `inbox-late-letter`, `no-opener-proof`, `stale-proof`. A full series
takes ~31 min. `ok` writes `rehearsal-result.txt`, the proof `-OpenerProof` consumes: it carries the
verdict, the sha256 of the migration script's text **without carriage returns** (`.gitattributes` forces
CRLF on `*.ps1`) and the image id, and is valid 72 h. **Any edit of the migration script or any change of
image voids it**: re-run the series. Results, the defects the series caught and the limits:
`docs/SEAT-AI-01.md`, section « 2026-12-27 — tir 4 prepared ».

## What a crash loop looks like on this image (measured 18:40Z, deliberate)

Container started without the state volume (dangling link): the restore script prints
`WARN state.db : /opt/data/state.db est un lien PEND … la passerelle REFUSERA de demarrer (ELOOP)`,
the dispatcher logs `SQLite session store unavailable, falling back to JSONL: [Errno 40]`, then the
`RuntimeError`, and s6 restarts the service: 2nd death ≈ 33 s after `docker run`, then every 20–30 s.
The container stays `running` the whole time. The s6 counter is `supervise/death_tally`, **binary:
one 14-byte record per death** (size 0 → 14 → 28 → 42 read during the loop); there is no `death` file
on this image.

## Deploy

- `hermes-migrate-state-db-volume.ps1` step 6a deposits this file on the volume
  (`roosync-hotfixes/20261226/run_runtime.py`) and checks its fingerprint before anything is stopped.
- Step 6c (gate) replays the boot while the seat is stopped, in a helper container: `bash -n` of the
  deployed restore script, the verbatim §8d-bis block applied to the image file, fingerprint, then —
  as `hermes` — the opener's predicate on the link, the patched module loaded standalone, a real
  open and close of the store through the link. A refusal rolls back before the container is recreated.
- `hermes-restore-config.sh` §8d-bis applies it at every boot, only while the image file still has the
  pre-hotfix sha256 (an upstream change → skipped with a WARN, never overwritten).

## Trap after an image change

If an upstream sync changes `gateway/run_runtime.py`, §8d-bis is **skipped** and, on a migrated seat,
the gateway refuses its store at every boot (refusal 2). The image-change procedure must rebase this
hotfix — or land the change upstream — **before** switching a migrated seat to the new image. The
migration script refuses to start (before any stop) on an image whose file is neither the pre-hotfix
nor the hotfixed sha256; the gate refuses a deployed hotfix that does not apply.

## Status on the seat

- **Migration done by tir 4 (2026-12-27, 13:06:26Z → 13:10:01Z): `verdict=WAL VU PAR LA PASSERELLE`,
  `store_exceptions_after_recreate=0`.** The hotfix was applied at the recreated container's boot
  (`hotfix_20261226_marker_lines=2`, `run_runtime.py` = `e735aac6…`); the link, its uid and the
  opener's predicate passed the script's gate before the recreate (`gate.txt`: « PORTE : OK »).
  Telegram was cut 2 min 0 s. Verified independently, read-only, at 13:49Z: the gateway pid holds
  the `-wal` and `-shm` files, `state.db` is absent from the boot's cross-VM WARNING labels.
  `docs/SEAT-AI-01.md`, section « 2026-12-27 13:10Z ».
- Attempt 4 had been prepared as follows — the three conditions set by the coordinator
  (roo-extensions #5843: pauses that survive the stop, the target lane's inbox read before the
  gesture, the real opener tested) are enforced by `hermes-migrate-state-db-volume.ps1` and were
  rehearsed on scratch copies by `hermes-migration-rehearsal.ps1` (section above).

## Still open

- The 24 h re-measure of the failure rate (first reading at 44 min: 4 runs, 0 store failure; the
  patience rate had already fallen to 0 before the migration, so the sample shows no regression,
  not a measured gain).
- Five other stores stay in DELETE mode on the Windows mount.

## Upstream proposal

`_build_profile_authority` should trust the same operator store link the opener already accepts
(`#145075`): an owner check that resolves the store path defeats a store deliberately moved to other
storage and linked back.
