# 2026-12-29 — Rebase of the `state.db` native-volume hotfix on upstream v1.0.6 (seat ai-01)

**Trigger:** the upstream sync of 29/12 (`upstream/main` = `a892beb8c6c`, `pyproject` 1.0.6,
18 203 commits since `a789234d31`). The sync **changes** `gateway/run_runtime.py`, the file the
2026-12-26 hotfix patches — and upstream **keeps** the control that refuses the seat's store.

## Why this file exists

The 26/12 hotfix makes `_build_profile_authority` trust the operator store link the opener
already accepts (`/opt/data/state.db -> /opt/state/state.db`, the native Docker volume
`hermes-state`). Without it, a migrated seat **cannot start**: the store resolves to `/opt/state`,
the home is `/opt/data`, and the gateway raises
`session authority database does not belong to the reserved profile /opt/data` (refusal n° 2 of
tir 3, the ELOOP loop).

Upstream v1.0.6 **rewrote that file**: its sha256 (LF) is
`0573bb4c91a30fc340feec70df37622a8ad4d8c27e23cd232f32f802f155deec`, against
`4d61149381934bfc24bfcf2b51e1fb9cbce1a1b562c8037bce565be2b3b147b8` for the v0.23.6 file the
26/12 hotfix was written against. `hermes-restore-config.sh` §8d-bis applies a hotfix **only while
the image file still carries the pre-hotfix sha256** — so on the new image it would skip, with a
WARN, and the gateway would refuse its store at every boot.

**This hotfix is the same two hunks, rebased on the v1.0.6 file.** The upstream predicate the
hotfix relies on is unchanged: `persistence/sqlite/_state/dbfile.py:87`
`_is_operator_store_link(link, link_st)` still exists and still compares owners only (the hotfix
keeps its own `S_ISLNK` test, the way the opener's callers do).

| file | sha256 original (image `sync-20261229`) | sha256 patched |
|---|---|---|
| `gateway/run_runtime.py` (53 030 o LF) | `0573bb4c91a30fc340feec70df37622a8ad4d8c27e23cd232f32f802f155deec` | `c8fc17a03959d8cebbb618795a966efd841669a83928b47a011f2e4e9b31a9fc` (53 648 o) |

The patch is byte-for-byte the 2026-12-26 one, with the marker moved to
`HOTFIX (seat/ai-01, 2026-12-29)`:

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

## Deploy

- The file must be on the persistent volume **before** the seat is recreated:
  `/opt/data/roosync-hotfixes/20261229/run_runtime.py` (LF bytes).
- `hermes-restore-config.sh` **§8d-ter** (new) applies it at every boot, only while the image
  file still has the pre-hotfix sha256 (a later upstream change → skipped with a WARN, never
  overwritten). Idempotent: the marker in the file → no-op.
- **§8d-bis (2026-12-26) stays**: it serves the *old* image (rollback path) and, on the new image,
  skips with an explicit WARN (`sha256 … != pre-hotfix …`) immediately before §8d-ter applies.
  The two sections are independent; both are safe on either image.

## Proof

`verify_hotfix.py` (run inside the image, no live state.db, no container state):

```bash
docker run --rm --entrypoint sh -v <this directory>:/work:ro hermes-agent:sync-20261229 \
    -c "python3 /work/verify_hotfix.py"                       # as root: every shape
docker run --rm --user 10000:10000 --entrypoint sh -v <this directory>:/work:ro hermes-agent:sync-20261229 \
    -c "python3 /work/verify_hotfix.py"                       # as the gateway user
```

It checks the fingerprint (sha256 of the patched file without carriage returns), that the file
compiles standalone, that the **decision block is verbatim** in `_build_profile_authority`
(one door only, the original `if owner != home` still follows it), and that the hotfix's answer
equals the opener's own answer on five shapes: an ordinary file, an operator link (the migrated
layout), a dangling link (volume not mounted), a link owned by another uid, a link to a file owned
by another uid.

## The other two hotfixes of 23/12 on the new image

- `persistence/sqlite/_holder.py` — **upstream fixed it** (`list_meta_prefix` now reads a literal
  prefix as an index-bounded range, `key_prefix_ranges_casefold`). §8d skips the fork's patch
  (sha mismatch) and upstream's version applies: it is the same fix, plus case folding.
- `cron/github_review_guard.py` — the file is **fork-owned**: the branch carries the patched
  content (sha `83db8dba…`, marker present), so §8d sees the marker and does nothing. The guard
  that blocks only *fleet* reviews stays in force.
- `tools/results.py` — **upstream rewrote the spillover sweep** (digest-suffixed archive names,
  read-only reference scan, delete only what no message references, keep what is unknown). The
  fork's 23/12 patch (return 0, delete nothing) no longer applies and is **not** rebased: the
  motivation was the 9p lock contention, which the native-volume migration removed for
  `state.db`. The sweep becomes active again — to be measured on a real WAL copy before the
  recreate (see `docs/SEAT-AI-01.md`, 29/12).

## Trap (unchanged, restated)

Any future upstream change to `gateway/run_runtime.py` voids this hotfix: §8d-ter skips and the
seat refuses its store at every boot. The image-change procedure must rebase it **before**
switching a migrated seat to the new image — or land the change upstream.
