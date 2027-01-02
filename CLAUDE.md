# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Workspace Purpose

This workspace is dedicated to **deploying and operating the Hermes Agent platform** on machine `myia-po-2026`. It is part of the Myia AI cluster managed by RooSync.

**Upstream:** [nousresearch/hermes-agent](https://github.com/nousresearch/hermes-agent) → fork [jsboige/hermes-agent](https://github.com/jsboige/hermes-agent)
**Our drift:** `roosync-cluster/` directory (ADR, scripts, docs) — isolated from upstream code
**Epic:** roo-extensions #1862 (Hermes Phase 2 — Bootstrap), parent #1864 (Cycle 26 — Cluster Expansion)

### Cluster context (RooSync)

| Workspace | Machine(s) | Role |
|-----------|------------|------|
| roo-extensions | ai-01, po-2023/24/25/26 | Code, MCPs, coordination |
| nanoclaw | web1 (ai-01 sessions) | Docker agents, IPC, ClusterManager Telegram bot |
| CoursIA | po-2023 | Training and courses |
| Argumentum | ai-01 | Logical argumentation |
| vllm / myia-open-webui | ai-01 | LLM inference |
| **hermes-agent** | **po-2026** | **Routing, audit, orchestration (THIS)** |

### Hermes orchestration role

Hermes is a **read-only** cluster coordinator: route tasks, track hand-offs, audit cluster health. See `.claude/CLAUDE.md` and `.claude/rules/` for the full orchestrator identity and protocols.

### Communication channels

- **Bot coordination:** `roosync_dashboard(type: "workspace", workspace: "cluster-coordination")` — deployment reports, inter-bot messages
- **Dashboard workspace:** `roosync_dashboard(type: "workspace", workspace: "hermes-agent")`
- **Dashboard global:** `roosync_dashboard(type: "global")` — routing + health reports
- **Cross-machine:** `roosync_send/read` for urgent notifications
- **Neighbor:** nanoclaw (ai-01) — mention via dashboard with `mentions: [{userId: {machineId: "myia-ai-01", workspace: "nanoclaw"}}]`

The upstream development guide lives in `AGENTS.md` and `CONTRIBUTING.md`. This file covers what's needed to work effectively in this repo.

---

## Build & Development Commands

```bash
# Install (first time)
uv venv .venv --python 3.11
source .venv/bin/activate  # Linux/WSL; Windows: .venv\Scripts\Activate.ps1
uv pip install -e ".[all,dev]"

# Install optional: browser tools
npm install

# Run the agent
hermes              # Interactive CLI
hermes --tui        # Ink-based TUI
hermes gateway      # Messaging gateway (Telegram, Discord, etc.)

# Tests — ALWAYS use the wrapper script, not pytest directly
scripts/run_tests.sh                                  # Full suite
scripts/run_tests.sh tests/gateway/                   # One directory
scripts/run_tests.sh tests/agent/test_foo.py::test_x  # One test
scripts/run_tests.sh -v --tb=long                     # With extra pytest flags

# If you must run pytest directly (Windows, IDE): use -n 4 and activate venv
python -m pytest tests/ -q -n 4

# TUI development (ui-tui/)
cd ui-tui && npm install
npm run dev          # Watch mode
npm run build        # Full build
npm run type-check   # tsc --noEmit
npm test             # vitest

# Diagnostics
hermes doctor
hermes version
```

### Key test constraints
- `scripts/run_tests.sh` enforces CI parity: TZ=UTC, LANG=C.UTF-8, credential env vars blanked, `-n 4` workers
- `tests/conftest.py` isolates `HERMES_HOME` to temp dirs — tests never write to `~/.hermes/`
- Integration tests are marked `@pytest.mark.integration` and excluded by default

---

## Architecture (Big Picture)

```
User message → AIAgent._run_agent_loop() (run_agent.py)
  ├── System prompt assembly (agent/prompt_builder.py)
  ├── LLM API call (OpenAI-compatible, any provider)
  ├── If tool_calls → dispatch via tools/registry.py → execute → loop
  ├── If text response → persist session → return
  └── Context compression if approaching token limit

CLI (cli.py) ──prompt_toolkit──> Interactive terminal
TUI (ui-tui/) ──stdio JSON-RPC──> tui_gateway/ ──> AIAgent
Gateway (gateway/run.py) ──platform adapters──> Telegram/Discord/Slack/WhatsApp/Signal/...
```

### File dependency chain
```
tools/registry.py  (no deps, imported by all tools)
       ↑
tools/*.py  (each calls registry.register() at import time)
       ↑
model_tools.py  (triggers tool discovery)
       ↑
run_agent.py, cli.py, batch_runner.py
```

### Key entry points

| File | Role |
|------|------|
| `run_agent.py` | `AIAgent` class — core conversation loop, tool dispatch |
| `cli.py` | `HermesCLI` — interactive CLI with prompt_toolkit |
| `model_tools.py` | Tool orchestration, `handle_function_call()` |
| `toolsets.py` | Tool groupings and platform presets |
| `hermes_state.py` | SQLite session store with FTS5 search |
| `hermes_cli/main.py` | CLI entry point, arg parsing, profile support |
| `hermes_cli/config.py` | Config management, `DEFAULT_CONFIG`, env var definitions |
| `hermes_cli/commands.py` | Central slash command registry (`COMMAND_REGISTRY`) |
| `gateway/run.py` | `GatewayRunner` — platform lifecycle, message routing |
| `agent/prompt_builder.py` | System prompt assembly (identity, skills, context, memory) |

### User configuration

| Path | Purpose |
|------|---------|
| `~/.hermes/config.yaml` | All settings (model, terminal, toolsets, compression...) |
| `~/.hermes/.env` | API keys and secrets ONLY |
| `~/.hermes/auth.json` | OAuth credentials |
| `~/.hermes/skills/` | Active skills |
| `~/.hermes/state.db` | SQLite session database |

### Profile system

Multiple isolated instances via `HERMES_HOME` override. All code must use `get_hermes_home()` from `hermes_constants` — never hardcode `~/.hermes`.

---

## Critical Gotchas

1. **Always `get_hermes_home()`, never `Path.home() / ".hermes"`** — breaks profiles. Use `display_hermes_home()` for user-facing messages.
2. **Never alter context mid-conversation** — breaks prompt caching. Changes to tools/skills/memory take effect next session by default.
3. **Gateway has TWO message guards** — new commands that must reach the runner while agent is blocked need to bypass both the base adapter queue and the gateway runner intercept.
4. **No `simple_term_menu`** in new code — has rendering bugs. Use `hermes_cli/curses_ui.py`.
5. **No ANSI `\033[K`** in spinner/display — leaks under prompt_toolkit. Use space-padding.
6. **Tool schemas must not reference tools from other toolsets** — those tools may be unavailable.
7. **Tests must not write to `~/.hermes/`** — `_isolate_hermes_home` autouse fixture redirects to temp.

---

## Platform Support

- **Primary**: Linux, macOS, WSL2
- **Native Windows**: Not supported — use WSL2
- **Android/Termux**: Supported via `.[termux]` extra

---

## Configuration Notes

Three config loaders exist — know which one you're in:

| Loader | Used by | Location |
|--------|---------|----------|
| `load_cli_config()` | CLI mode | `cli.py` |
| `load_config()` | Most CLI subcommands | `hermes_cli/config.py` |
| Direct YAML load | Gateway runtime | `gateway/run.py` + `gateway/config.py` |

---

## Deployment (po-2026)

> **Seat on hold since 2026-11-24.** The production Hermes bot runs on the `ai-01` seat; the container `hermes` on po-2026 is stopped **on purpose** (exit 0, `FinishedAt` 2026-11-24T18:44:56Z) and must **never** be started or restarted while the hold lasts. The commands in this section describe the deployment as it ran before the hold. From this seat, during the hold: no Docker or container start, no scheduled-task change, no volume, credential or routing change, no automatic restore. The dated state is on the RooSync dashboard `workspace-hermes-agent`; the continuity plan belongs to the `ai-01:hermes-agent` seat.
>
> **Freeze on service cuts since 2026-12-17 (user decision, 13:49Z).** A UAC window on po-2024 stopped the model relay of that seat at 13:38Z before an independent path was back, and its script crashed with every agent of the seat left without a model. The user froze every window that cuts a model relay or a service (Docker Desktop, containers, WSL, relay) on every seat until a new order from them, and told every lane to review its own gestures on the same two points: nothing cuts the model path of a seat before an independent path is restored **and proved in service**; whoever cuts must be able to repair without what they cut. The rules as written, and what each lane must publish on its `machine` dashboard, are in `po2024-maint-fenetre-relais-regles-20261217T1425Z` on the RooSync `global` dashboard. This lane holds no UAC kit and no gesture that cuts a service; acknowledged on the `machine` dashboard (`po2026-ack-mandat-gel-20261217T1613Z`).

### Container

- **Image:** `hermes-agent:s6-sync-20261006` (local build from the fork after the upstream sync of 2026-10-06, NOT upstream pull; id `5ac66819cc75`, built 2026-10-07)
- **PID 1:** `s6-svscan` (s6-overlay v3.2.3.0, replaces old tini/gosu)
- **User:** `hermes` (UID 10000) via `s6-setuidgid`
- **Volume:** `C:\Users\jsboi\.hermes` → `/opt/data` (persistent across rebuilds)
- **Ports:** `-p 9120:9119` (host 9120 → container 9119 dashboard UI)

### Docker run command (production)

```powershell
docker run -d --name hermes `
  --restart unless-stopped `
  -v C:\Users\jsboi\.hermes:/opt/data `
  -v C:\dev\roo-extensions\mcps\internal\servers\roo-state-manager:/opt/roo-state-manager:ro `
  --add-host=host.docker.internal:host-gateway `
  -p 9120:9119 `
  hermes-agent:s6-sync-20261006 gateway run
```

**NOTE:** Use PowerShell (not Git Bash) for `docker run` — Git Bash path conversion breaks `-v` mount targets.

No `-e` flags needed — all secrets come from `/opt/data/.env.secrets` loaded by the restore script.

### Boot sequence (s6-overlay Architecture B)

```
/init (s6-svscan, PID 1)
  ├── s6-rc-compile bundle (oneshot-runner, fix-attrs)
  ├── cont-init.d/ (lexicographic order):
  │   ├── 01-hermes-setup     ← stage2-hook.sh: sync bundled skills
  │   ├── 013-roosync-restore ← OUR SHIM: invokes /opt/data/restore-config.sh
  │   ├── 015-supervise-perms ← chown supervise/ trees
  │   └── 02-reconcile-profiles ← register default profile
  ├── s6-rc services:
  │   ├── main-hermes  ← CMD wrapper (main-wrapper.sh)
  │   └── dashboard    ← Web dashboard server
  └── CMD = main-wrapper.sh
      └── exec s6-setuidgid hermes hermes gateway run
```

### Restore script

`roosync-cluster/scripts/hermes-restore-config.sh` is copied to `/opt/data/restore-config.sh` on the persistent volume. Called by `013-roosync-restore` cont-init.d shim on every container start.

**What it does (in order):**
1. Load secrets from `/opt/data/.env.secrets`
2. Set model to `glm-5-turbo` with `provider: "zai"`
3. Remove duplicate `provider: "auto"` and OpenRouter `base_url` contamination
4. Append RooSync deployment config (auxiliary providers, STT, MCP servers, approvals)
5. **MCP auto-detection**: probe `192.168.0.47:9090` (ai-01 proxy). If unreachable, use local fallback (see below)
6. Write `/opt/data/.env` with all tokens (GLM, Telegram, GitHub)
7. Fix `jobs.json` format (list→dict, schedule normalization, remove toolset restrictions)
8. Install `croniter`, `gh` CLI, `jq`
9. Configure `gh auth` (persisted to `/opt/data/.config/gh`)
10. Patch kanban `SCHEMA_SQL` (session_id index before migration)
11. Run verification checks (PASS/FAIL)

### Local MCP proxy (when ai-01 is down)

When ai-01 (`192.168.0.47:9090`) is unreachable, the restore script activates local MCP infrastructure:

| Server | Transport | Details |
|--------|-----------|---------|
| roo-state-manager | stdio direct | Volume-mounted from roo-extensions, `.env` patched (GDrive/Qdrant disabled), `index.js` patched (FATAL → degrade) |
| sk-agent | mcp-remote via proxy | `host.docker.internal:9092/sk-agent/mcp` |
| searxng | mcp-remote via proxy | `host.docker.internal:9092/searxng/mcp` |

**Local proxy container:** `myia-mcp-proxy` (TBXark Go proxy, port 9092). Config: `roosync-cluster/docker/mcp-proxy/config.json`, compose: `roosync-cluster/docker/docker-compose.yml`.

**Container patches applied by restore script:**
- Restore script copies `/opt/roo-state-manager` → `/tmp/roo-state-manager` then patches the COPY only (never touches host volume — regression #560)
- `/tmp/roo-state-manager/.env`: `ROOSYNC_SHARED_PATH=` (empty), `QDRANT_URL=http://localhost:1`
- `/tmp/roo-state-manager/build/index.js`: unhandledRejection handler patched to `return` instead of `process.exit(1)` — prevents FATAL crash when Qdrant is unreachable

**Volume mount:** roo-state-manager is mounted as `ro` (read-only). The restore script copies to `/tmp/` before patching to prevent host `.env` corruption (#560).

### 3 Windows patches (MUST re-apply after upstream sync)

These patches exist because Windows git checkout introduces CRLF and s6-overlay env isolation breaks Docker ENV inheritance.

1. **CRLF strip** — Dockerfile adds `RUN find /etc/s6-overlay/s6-rc.d -type f -exec sed -i 's/\r$//' {} +` and same for `/etc/cont-init.d` after each COPY block. Without this, `s6-rc-compile` fails with "invalid type".

2. **`#!/command/with-contenv sh`** shebang on `docker/main-wrapper.sh`. Without this, CMD runs with only ~6 env vars (PATH, PWD, etc.) — Dockerfile ENV and `docker run -e` are NOT inherited. `with-contenv` loads from `/run/s6/container_environment/`.

3. **`export HOME="/opt/data"`** in main-wrapper.sh. `with-contenv` injects `HOME=/root` from Docker env, but `s6-setuidgid hermes` cannot write to `/root/`. Must override before exec.

### Dockerfile drift (our additions vs upstream)

These are the ONLY lines we add to the upstream Dockerfile:

```dockerfile
# After COPY docker/s6-rc.d/:
RUN find /etc/s6-overlay/s6-rc.d -type f -exec sed -i 's/\r$//' {} +

# After COPY docker/cont-init.d/*:
COPY --chmod=0755 docker/cont-init.d/013-roosync-restore /etc/cont-init.d/013-roosync-restore
RUN find /etc/cont-init.d -type f -exec sed -i 's/\r$//' {} +
```

Plus modifications to `docker/main-wrapper.sh` (shebang + HOME override — see patch #2 and #3 above).

### Persistent volume contents (survives rebuild)

| Path | Content |
|------|---------|
| `state.db` | SQLite session database |
| `sessions/` | Conversation history |
| `skills/` | Custom skills |
| `memories/` | Agent memories |
| `config.yaml` | Full config (restored by script) |
| `.env` | Tokens (regenerated by script) |
| `.env.secrets` | Secret values for script |
| `SOUL.md` | Agent personality |
| `cron/jobs.json` | Scheduled jobs |
| `.config/gh/` | GitHub CLI auth |
| `restore-config.sh` | Copy of restore script |

**NOT persistent** (reinstalled by restore script): `gh` CLI, `jq`, `croniter`, kanban patch.

**Skill size cap (measured 2026-12-18/19).** `tools/skill_manager_tool.py` refuses a SKILL.md above `MAX_SKILL_CONTENT_CHARS = 100_000` — and a failed batch patch rolls back by renaming the dir to `<name>.rollback-broken` (a second failure stacks the suffix, measured: `hermes-pr-review-lane.rollback-broken.rollback-broken` at 136 811 chars, dir broken out of the index). The bot cannot repair it itself (`skill_manage` refuses even a reduction while the file is over the cap) — the operator splits a big section into `references/<file>.md` with a pointer in SKILL.md, then renames the dir back to the frontmatter name. Done once 2026-12-19 (63 394-char section → `references/lecons-index.md`, 73 753 chars after, backup `C:\Users\MYIA\hermes-backups\skill-hermes-pr-review-lane-20261219T0100Z`). Done again 2026-12-20 on `skills/cluster-ops/cluster-coordination-check/SKILL.md` (122 790 → 90 094 chars, 92 848 bytes; six top-level sections moved verbatim to `references/lecons-*-2026-12-19.md` with one-line pointers; backup `C:\Users\MYIA\hermes-backups\skill-cluster-coordination-check-20261220T0020Z`, 55 files). This time the dir was NOT in `.rollback-broken`: the file had simply grown past the cap between two successful patches — three `skill_manage` refusals (121 866 / 121 124 / 122 832 chars at 13:16Z, 13:20Z, 23:54Z on 19/12) with no rollback — so the cap can be crossed silently and the organ-side split is what re-opens `skill_manage`. The limit counts characters (`len`), not bytes. **`patch` is not guarded (measured 2026-12-20).** After that split the file was rewritten at 06:31:02Z (+2 542 bytes, a 7-line lesson) by the `patch` tool of the check run, not by `skill_manage` (12 `skill_manage` successes that day, 0 on this skill): `patch` writes SKILL.md with no size check, so the cap can be crossed that way too, and a later successful `skill_manage` call proves nothing — the measure is `len()` of the file at every surveillance fire. Countermeasure 2026-12-20: a section at the top of that SKILL.md (« Taille de ce fichier — où écrire une leçon ») sends new lessons to `references/lecons-<sujet>-<date>.md` with a one-line pointer in SKILL.md, and tells the bot to measure before writing and to add no line at 95 000 or more; 93 492 chars after, backup `C:\Users\MYIA\hermes-backups\skill-cluster-coordination-check-20261220T1250Z` (61 files). Whether the bot follows the rule is read from the file size and `agent.log` at the next fires, not assumed. **Read 20/12 19:38Z: followed once** — the 17:12Z check wrote its lesson to `references/lecons-ack-dans-claim-lane-soeur-2026-12-20.md` and added only a 249-char pointer (93 741 chars). **But two other skills were near the cap as journals**: `audit/coursia-notebook-audit/SKILL.md` (never split) was at 96 727 chars (100 195 bytes) after the 19:32Z cycle — one « Précédent N » paragraph per cycle — and `hermes-pr-review-lane/SKILL.md` had regrown from 73 753 to 89 017 chars in one day. Both split 20/12 ~19:45Z the same way (verbatim move, one pointer; backups `skill-coursia-notebook-audit-20261220T1944Z` 161 files, `skill-hermes-pr-review-lane-20261220T1944Z` 293 files): 59 « Précédent » paragraphs (cycles 1083–1552) → `references/precedents-1083-1552.md` (29 183 chars left); 91 dated entries (02/11–30/11) → `references/lecons-2026-11-02-30-archives.md` (46 270 chars left). Each now carries a rotation rule: at 60 000 chars the bot moves its oldest entries to a `references/` file and leaves one pointer; at 95 000 it adds nothing and says so. **Lesson: a 95 000 threshold checked every 12 h is too late for a skill growing ~10 000 chars a day** — the routine measures three skills and treats 80 000 without rotation as the split line for the two journals; `find … -maxdepth 3 -name SKILL.md -size +90k` sweeps the rest.

### Rollback

Not during the hold: this starts a container (see the hold note at the top of this section). Measured 2026-12-16 with `docker images` (read-only): `pre-sync-20260602` and `s6-sync-20260602` no longer exist on this host — the local tags are `s6-sync-20260823`, `s6-sync-20260906` and `s6-sync-20261006`.

```powershell
# If the current image (s6-sync-20261006) is broken, restore the previous one:
docker stop hermes
docker rm hermes
docker run -d --name hermes `
  --restart unless-stopped `
  -v C:\Users\jsboi\.hermes:/opt/data `
  -v C:\dev\roo-extensions\mcps\internal\servers\roo-state-manager:/opt/roo-state-manager:ro `
  --add-host=host.docker.internal:host-gateway `
  -p 9120:9119 `
  hermes-agent:s6-sync-20260906 gateway run
```

### Backup protocol

**Do not use `hermes-backup.ps1` while the po-2026 hold lasts.** It stops the container **and then starts it again** (lines 23, 42 and 74), and the old `hermes` container must never be started again. Its tar also skips `.npm`, `logs`, `cache`, `*.pyc`, `sandboxes`, `backups` and `./C:`, so its archives (latest: `hermes-20261007-022736.tar.gz`) are partial. The complete copy of the volume is the raw archive below.

**Auto-backup:** cont-init.d `012-roosync-backup` snapshots critical files on every boot (before restore). Stored in `/opt/data/backups/auto-YYYYMMDD-HHmmss.tar.gz` (max 3 rotated, ~20MB each).

**Manual pre-rebuild backup:**
```powershell
.\roosync-cluster\scripts\hermes-backup.ps1 -Reason "description"
```
Stops container, tars full volume to `C:\Users\jsboi\hermes-backups\`, restarts container. Keeps last 5.

**Post-op verification:**
```powershell
.\roosync-cluster\scripts\hermes-verify.ps1
```
12 checks: gateway process, Telegram connected, config/env symlinks, model, MCPs, cron jobs, kanban writable, gh auth, MCP health.

**Raw archive of the old volume (2026-12-06) — the reference copy for the po-2026 hold.** Made on the user's decision (relay of 06/12: « Q11 : oui, copie brute de l'ancien volume »): `C:\Users\jsboi\hermes-backups\hermes-20261206-092552.tar.zst` — 30,817,020,375 bytes (28.70 GiB), tar in PAX format + zstd, SHA-256 `3313a3b5d31d59638fa27bca2bf4dbb4e21d00d1d2c53e34010b7576595e063b`, no exclusion: 92,143 directories, 474,404 regular files (52.64 GiB of content), 246,868 hard links, 4,567 symlinks. Verified the same day: every member checked against an inventory taken before the copy, and the content of every regular file compared by SHA-256 with a new read of the source (817,982/817,982 members, 0 problem, 0 missing); two inventories of the volume (08:47Z and 10:35Z) are byte-identical. The volume was quiescent: its last write is 08:07:02Z, the collector's last run.

Not carried, and what was measured: 3 sockets (no content); NTFS permissions (every entry: an unprotected DACL of inherited ACEs only, no explicit ACE); alternate data streams (none on 474,404 files); extended attributes other than owner, group and mode (none on 817,982 entries); creation and access times (not measured). The source volume stays in place and remains the reference for those. The archive holds the volume's secrets as they were: never commit, share or upload it. Tool, inventories, scan outputs and a `README.md` (re-verify and restore procedures) are in `C:\Users\jsboi\hermes-backups\hermes-20261206-092552-tools\`; the tool is kept there, not in this repository (machine-specific, below the CI code-health bar).

Why the simple methods fail on this volume (measured 2026-12-06):
- Windows `tar.exe` fails on every WSL symlink (« Cannot stat: Invalid argument », reparse tag `0xa000001d`) and **skips it**: an archive that looks complete and lacks 4,567 entries.
- GNU tar run from WSL on `/mnt/c` is bound by the 9p mount: 0.69 MB/s here.
- A native cold open is latency-bound by the antivirus (100 files/s alone, about 2,500 with 64 readers). A second read of the same files is 30 times faster and measures nothing: benchmark on files that were not read yet.
- The stray directory the volume shows as `C:` is named `C` + U+F03A on NTFS (DrvFs keeps characters Win32 forbids in a private-use range). Windows cannot open `…\C:\…` but opens that real name, found in the listing of the parent; `dir /x` shows only `C`.
- `/mnt/c` without the `metadata` option stores neither owners nor modes: restore into a Linux file system, not into a Windows drive.

**Restore from backup:**
```powershell
docker stop hermes
docker run --rm -v C:\Users\jsboi\.hermes:C:\Users\jsboi\.hermes -v C:\Users\jsboi\hermes-backups:/backups alpine tar -xzf /backups/hermes-XXXXXX.tar.gz -C /opt/data/
docker start hermes
```
The last line starts the old container: never during the po-2026 hold. The raw archive above restores with `zstd -dc <archive> | tar -x -C <Linux target>` (see the tools folder's `README.md`).

### ai-01 seat — `state.db` on a native Docker volume (2026-12-24; DONE by tir 4 on 2026-12-27)

On the production seat (ai-01, volume `C:\Users\MYIA\.hermes`, a 9p/drvfs mount) the 1.30 GB base is forced to `journal_mode=delete`: reads and writes contend for one exclusive lock, which froze the gateway four times on 23/12 and still costs ~6 writer-patience failures an hour after the 20:32Z hotfix. The durable fix agreed with `myia-ai-01:Maintenance` is to move the base into a **native Docker volume**:

- volume **`hermes-state`** mounted on **`/opt/state`**, base `/opt/state/state.db`;
- `/opt/data/state.db` becomes a **symlink** to it (the store path is fixed in the image, `persistence_assembly.py:200`); `sqlite_support.path_on_cross_vm_fs()` tests `os.path.realpath()`, so the directory seen is the native one and WAL is accepted — proved on a copy in the container (24/12 00:29Z), then on the live process by tir 4 (27/12 13:10Z: header bytes 18-19 `2 2`, the gateway pid holds the `-wal` and `-shm` files);
- `hermes-restore-config.sh` §8e re-creates the link at every boot and never touches an ordinary file;
- the tir is `roosync-cluster/scripts/hermes-migrate-state-db-volume.ps1` (PLAN by default, `-Apply` does it): integrity_check and per-table counts on the copy, old base renamed and kept 7 days, `rollback.txt` written before the stop, no deletion;
- a container recreated **without** `-v hermes-state:/opt/state` starts with an empty database (the link would dangle) — the `docker run` line must carry that mount;
- backups no longer read `state.db` (a tar of a link carries nothing): the hourly task `Hermes-State-Backup` writes the coherent copy `/opt/data/state-backup.db` through the SQLite backup API (`state_backup.py`) and `hermes-backup.ps1`, `hermes-backup-essentials.ps1 -Weekly` and the GDrive copy archive that file. **Restoring** therefore means putting the archived `state-backup.db` back into the volume as `/opt/state/state.db` with the container stopped — not extracting it into `/opt/data`.

**Status at 24/12 01:05Z: tooling committed (`8efa58b95a1`), script sent to Maintenance for review, tir NOT done.** Window 24/12 09:00–12:00 local. Do not describe the contention as fixed until the gateway's own `journal_mode` reads WAL and the failure rate has been re-measured. Detail, proofs and the post-tir checklist: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-24 — state.db off the 9p mount ».

**Status at 24/12 09:15Z: still no reply from Maintenance (DM 00:59Z, re-read 08:25Z), tir NOT fired.** The script was hardened after the incident below: the link is created only on a free path, a failed step never leaves the bot stopped, and the WAL verdict rests on the gateway's own open files plus the absence of the cross-VM WARNING for `state.db`.

**Status at 25/12 12:30Z: Maintenance GO for 25/12 12:00–14:00 local; tir launched 11:13Z then HELD at 11:59Z; NOT done — the contention is NOT repaired.** At 11:05Z the gate was green (41.0 GiB free, commit 84 %) and `-Apply -QuietWaitSeconds 4200` (deviation from 2400, disclosed) was launched in the background; at 11:57Z free memory read 25.9–26.1 GiB, the script was still provably in its quiet-wait loop (pr-review `running` since 11:05:22Z), and the task was stopped — nothing touched (same container, ordinary file 1 380 118 528 o, no `hermes-state` volume). Maintenance confirmed at 12:23Z that their gate FILE stayed labelled VERT while the level was 26–32 Go: **measure `FreePhysicalMemory` directly, a gate label can lag**. The constraint that actually blocks the gesture is the **quiet minute**: the script stops the container only when `cron/executions.db` has zero `running` rows (two readings 5 s apart); pr-review (`5,35 * * * *`) lasts 53–58 min and overlaps the next tick, so the quiet gaps are only ~4–7 min just before a :05/:35 tick when the previous run has ended. At 12:27Z the gate was green (48 GiB, 79 %) and Maintenance had confirmed (a), but pr-review, notebook-audit and cluster-tour were in flight → no quiet minute before the window's end (13:00Z). New window named by Maintenance: **26/12 09:00–12:00 local (08:00–11:00Z)**, same condition (three 5-min readings ≥ 34.5 Go, commit < 90 %); one-shot `3a43657e` (26/12 08:57 local) launches `-Apply -QuietWaitSeconds ≈ 9500` (bound 10:40Z) and returns without touching anything if no quiet minute comes. Cgroup counters also read on 25/12: `memory.events` `oom 3 / oom_kill 1`, `memory.peak` = 8 589 938 688 o (the 8 GiB cap), no timestamp — and `docker inspect .State.OOMKilled` is the PREVIOUS instance's flag. Detail: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-25 12:30Z — tir launched at 11:13Z, held at 11:59Z ».

**Status at 25/12 23:57Z: surveillance 12 h — WATCH; tir NOT done (reporté au 26/12 09:00–12:00 locales); Q19 close par son critère.** 65 runs dans la fenêtre = 64 completed / 1 failed / 0 running ; organe cron-output `OK` à 23:41Z ; tour T#278 publié à 12:33Z. 30 avis mesurés (27 cités + 3 sans id), 27/27 relus au REST (auteur `clusterManager-Myia`, 1ʳᵉ ligne `[Hermes`) — **deux doublons sur une même tête** : CoursIA #34807 tête `147097d0` (lane `myia-ai-01` CHANGES_REQUESTED 22:08:38Z puis bot COMMENTED 22:09:32Z) et #34710 tête `51d68f4b` (lane APPROVED 13:21:59Z puis bot COMMENTED 13:29:16Z) ⇒ Q19 close. **`check-review-bodies.py` sort en exit 2 : la vue GraphQL est à 804 h de retard (tête 22/11, elle a reculé depuis 02:52Z le 25/12) — le REST porte seul le verdict.** La contention 9p suit la charge du bot : patience d'écriture 3/h à 13Z, 3/h à 15Z, **zéro de 16Z à 23:57Z** ; elle n'est pas réparée. Au moment de la relecture l'hôte était à 26,44 Gio libres / commit 86,7 % ⇒ **la porte mémoire de Maintenance n'est pas remplie** ; la contrainte réelle reste la minute calme. Le one-shot `3a43657e` (26/12 08:57 locale) le porte. Le budget des blocs épinglés du `global` est saturé (65 265/65 536 o) : ma première écriture a été refusée par #5148, j'ai raccourci **mon** bloc et posté une `[WARN]` — la marge flotte est de ~271 o. Crones harnais : surveillance `bd9d528a` (`23 */12 * * *`, seul), tir `3a43657e`. Detail: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-25 23:57Z — Surveillance 12 h ».

**Status at 26/12 08:10Z: the tir one-shot fired and the seat STOOD DOWN — Maintenance takes the tir at 11:03Z; NOT done at 08:10Z.** Three Maintenance messages newer than the 25/12 agreement: 00:05Z « porte ROUGE, ne tire pas à 08:57 » ; 05:17Z « porte VERTE depuis 04:47Z, choisis ton créneau » ; 06:18Z « choix (a) retenu et **je prends le tir à mon compte** » — 10:13Z cut announcement on the machine dashboard, 11:03Z gate re-read (no fire if not VERTE or commit ≥ 90 %), then `hermes-migrate-state-db-volume.ps1 -Apply -QuietWaitSeconds 3600` from Maintenance's seat. The lane had answered in the thread through the bot's coordination check (`hermes-reply-maint-feu-vert-state-db-20261226T0555Z`, `hermes-reply-maint-creneau-1103Z-20261226T0631Z`). **Rule that decided: a newer Maintenance message primes — the seat fires nothing, launches no script, holds no cron of the bot; one shooter only.** The seat's one-shot `3a43657e` is consumed; **never launch the migration script from this seat while Maintenance owns the tir** — two shooters on the same base is the hazard. Seat's own gate readings: 07:59:33Z 42.54 GiB / commit 87 % → 08:08:28Z 40.99 GiB / 87 % (VERTE, but −5.4 GiB free and +4.8 commit points against Maintenance's 05:12Z read). Verification one-shot **`aae9b948`** (26/12 13:45 local = 12:45Z) measures the post-gesture state and reports `[DONE]` only if PROVEN. Correction sent to Maintenance: « le 25/12, ton tir a eu lieu… sans incident » is false — the 25/12 tir never executed the gesture. Detail: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-26 08:10Z — the tir one-shot fired and the seat STOOD DOWN ».

**Status at 26/12 12:44Z: third tir without a gesture — NOT done.** Maintenance launched the script at 11:05:54Z (`-Apply -QuietWaitSeconds 3600`); it returned at 12:05:54Z « migration reportée (aucun run tué) ». The pr-review run started at 11:05:22Z ended at 12:06:25Z: **the all-jobs silence opened 31 s after the bound**. Measured by the seat at 12:12:07Z: no migration process, no `state-db-migration-*` directory, container unchanged (23/12 14:08:21Z, 0 restart, bind mount only), no `hermes-state` volume, `/opt/data/state.db` an ordinary file of 1 445 650 432 o. **The quiet minute is the binding constraint**: pr-review runs last 16–70 min (median 43) every 30 min, plus cluster-tour and notebook-audit — a 60-min wait does not reliably contain a minute with nothing in flight (three attempts, zero gesture). `hermes cron pause <id>` was read in code (`cron/jobs.py:2166`: an edit of `jobs.json` under its lock, no `state.db`, no epoch fence) and **not executed**. Proposal sent to Maintenance in closed form: **(a)** the harness seat pauses the three long jobs on its letter and at the instant T it names, so the silence is acquired; (b) no pause, wait ≥ 2 h; (c) its choice. Without an answer: no pause, nothing launched. Maintenance announced a relaunch at its 13:13Z watch or a later hourly one (at the latest 21:13Z), wait 2 h. The verification one-shot `aae9b948` was **deleted** (nothing to verify before the gesture): re-arm one on the announcement of a tir. Two reading traps measured this fire: a review with no `[Hermes` marker under the shared login is not the bot's until its body is read (6511095743 = NanoClaw, marker on line 2); a task code `267014` is a copy still in flight, not a failed one. Detail: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-26 12:44Z — Surveillance 12 h: third tir without a gesture ».

**Status at 26/12 14:16Z: tir n° 2 (Maintenance's, 13:29:51Z) died mid-gesture — bot back on the OLD layout, script hardened (commit `a8c3215d478`, pushed); the migration is NOT done.** The 13:16Z control read Maintenance's refusal (gate VERTE but commit 88.10 % ≥ 88 %): the 3 pauses posed 13:03:56–13:04:23Z were lifted at 13:19:58–13:20:27Z (verified in `jobs.json` 13:20:46Z), the 13:27Z one-shot deleted. At 13:29:28Z Maintenance's letter said « T = 13:28Z — pause tes 3 jobs maintenant »; a second letter announced the tir launched 13:29:51Z (pid 56260, `-Apply -QuietWaitSeconds 5400`). Read at 13:34:27Z — a DM does not wake the harness session — pr-review was paused at 13:35:28Z, the container stopped at 13:35:39Z (the pause of the other two was cut by the stop); the silence had opened by itself (pr-review run 12:35:21Z→13:35:06Z ended, the 13:35 tick skipped). Evidence `state-db-migration-20261226-132952Z` (rollback.txt only), volume `hermes-state` created, copy done, then the script died at 13:35:52Z on line 229: **`Get-FileHash` not found** in the `powershell.exe` 5.1 child started by `Start-Process` from pwsh 7 (inherited `PSModulePath`) → exception after the stop, no fallback → bot down 13:35:39Z→13:39:29Z (3 min 50 s; Maintenance's `docker start hermes` 13:38:24Z, gateway 13:39:29Z, Telegram 13:39:41Z, cron 13:39:47Z, no `stale_epoch`). Cause RAPPORTÉE by Maintenance (13:57Z, error text from its launcher) and VÉRIFIÉE here (`Get-FileHash: MANQUANTE` when powershell.exe 5.1 is started from pwsh 7); my SUPPOSÉ hypothesis « launcher bounded to 6 min » was false and was retracted (dashboard `[INFO]` 14:16Z, DM 14:13Z). `state.db` is again an ordinary file on 9p (1 449 869 312 o, header 18-19 = `1 1`); volume `hermes-state` holds a stale 13:35Z copy, not mounted (the next tir overwrites it). **Fix — `a8c3215d478`**: .NET sha256 (`Get-Sha256Hex`) instead of `Get-FileHash`; `Get-Command` on 16 required cmdlets BEFORE any gesture (refuses to start otherwise, repairs an inherited PSModulePath once); `trap` (failure.txt + `Restore-AfterStop`: `docker start` on the old layout, full rollback once the old base is renamed); detached guardian `hermes-migration-guardian.ps1` (PS 5.1, native docker only: if the script's process is killed after the stop, it waits for the PID to end then restarts the bot on the previous state). Tests: guardian stub S1–S6, real-docker S7 (exit 0, restarted), end-to-end on scratch copies with a throwaway `--entrypoint sh` container: T5 injected throw after the stop → exit 1, `failure.txt`, `REPLI : conteneur relance SANS le volume (code 0)`, container running; T6 `Stop-Process` on the script PID → guardian restarted it (`docker start : code 0`); PLAN exit 0 under PS 5.1 and through `pwsh 7 → Start-Process powershell.exe` (« cmdlets requises : toutes presentes (16) »). Protocol for tir n° 3 (DM 14:13Z): Maintenance re-reads `a8c3215d478`, runs the PLAN under its corrected launcher, then names T ≥ 10 min ahead; the seat arms a one-shot before T, reads the letter, pauses the 3 long jobs and confirms « pauses posées » by DM before T — without that confirmation, no tir; or no pause and `-Apply -QuietWaitSeconds 5400` as at tir 2. One shooter only. Detail: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-26 14:20Z — tir n° 2 dies mid-gesture ».

**Status at 26/12 19:20Z: tir 3 (Maintenance's, 15:25:48Z) crashed 36 times on ELOOP (16:39–16:53Z), the trap rolled back after 16 min 47 s; two refusals in the image named and fixed (commit `ab1dcfc1e027`, pushed); migration NOT done, contention NOT repaired.** The script posed the link as root; the store opener accepts a `state.db` link only when the link and its target belong to the gateway uid 10000 (`persistence/sqlite/_state/dbfile.py:86 _is_operator_store_link`, #145075 → `ELOOP` otherwise). Once that is fixed, a second refusal appears: `gateway/run_runtime.py::_build_profile_authority` resolves the store path and requires its parent to be the home (`/opt/state` ≠ `/opt/data`). The 24/12 proof (`open_persistence` on a copy) had exercised neither — no gateway, no s6 boot, no root-posed link. Fix: the link is posed then `chown -h` to the gateway uid (script + §8e of the restore script, re-asserted at every boot); hotfix `roosync-cluster/hotfixes/20261226/run_runtime.py` (sha256 `4d611493…` → `e735aac6ad18ee48ab0faa4a72e4d2dfec78926e4e0ea9c682c7fe2bfc2d0662`), applied at boot by §8d-bis only while the image file keeps the pre-hotfix sha256 — **an upstream change of `gateway/run_runtime.py` must rebase the hotfix BEFORE a migrated seat takes the new image**; unit-proven in the image by `verify_hotfix.py`; gate 6c before the recreate (the image's own opener predicate + a real open/close as the gateway uid → refusal rolls back in seconds); the wait aborts on 2 uncaught exceptions; the guardian observes a running container whose script died and rolls back from 2 gateway deaths (`death_tally`, 14 bytes per death). Proofs: real image boot on scratch twice (T7 18:23Z, T7b 18:57Z: tick 24–32 s after `docker run`) and 4 `-Apply` rehearsals of the script under Windows PowerShell 5.1 on scratch homes (ok: exit 0 in 206 s, verdict `WAL VU PAR LA PASSERELLE`; ok-killed: guardian leaves a stable gateway alone; eloop: abort + rollback in 72 s; eloop-killed: guardian rolls back from 2 deaths) — stub restore script (verbatim 8d/8d-bis/8e), no secrets, no Telegram. Measured refutation of Maintenance's variant (1) (`volume-subpath` file mount on `/opt/data/state.db`): `path_on_cross_vm_fs` looks at the directory → 9p → no WAL (19:16Z). The bot's own deliverable on the volume (`roosync-hotfixes\2026-12-26\tir3-eloop-cause-et-correctif\restore-config.sh.patched`) carries refusal 1 only — the DM says not to use it. Production at 19:13Z: old layout, `state.db` ordinary file 1 463 672 832 o, header `1 1`, volume `hermes-state` holding the 16:38Z copy not mounted, live `restore-config.sh` = the 24/12 version (71 189 o, no 8d-bis), the 3 pauses erased by the shutdown. DM « correctif à relire » `hermes-tir3-correctif-a-relire-20261226T1919Z` (19:19Z): Maintenance = sole shooter; PLAN under its launcher (`-Environment @{ PSModulePath = $null }`) → exit 0 (19:16Z); pauses only if it writes before 23:53Z (the seat's next wake) naming T after it; else `-Apply -QuietWaitSeconds 5400`; `after.txt` must carry `verdict=WAL VU PAR LA PASSERELLE` and `store_exceptions_after_recreate=0`. Detail: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-26 19:20Z — tir 3: … » ; `roosync-cluster/hotfixes/20261226/README.md`.

**Status at 27/12 05:35Z: tir 4 prepared — the three conditions are enforced by the migration script and rehearsed on scratch copies (three complete series of 12 variants, 12/12); migration NOT done, contention NOT repaired.** Conditions set by the coordinator (roo-extensions #5843): pauses that survive the stop (`operator-hold: … ; inbox-lu=<UTC>` in the paused reason — the restore script's §5 re-enables every other pause at boot), the target lane's inbox read before the gesture (the script re-reads `myia-ai-01:hermes-agent`'s box through the bus; a shooter letter or any HIGH/URGENT newer than `inbox-lu` refuses), the real opener tested (`-OpenerProof`: result of a successful rehearsal of THIS script text on THIS image, 72 h). The script refuses at start and again at the instant of the stop while any is missing; proofs in `proofs.txt` / `holds.txt` before the cut. Rehearsal harness `roosync-cluster/scripts/hermes-migration-rehearsal.ps1` (12 variants: ok, launcher, eloop, ok-killed, eloop-killed, noholds, inbox-new-letter, inbox-wrong-box, inbox-urgent, inbox-late-letter, no-opener-proof, stale-proof; ~31 min per series; scratch homes/containers/volumes only). Final identity **`f922af6cd78f60d723070077442254dd0a1a1c0d0bff840a5f552e3212589400`** = sha256 of the script text WITHOUT CR (`.gitattributes` forces CRLF on `*.ps1`; a raw-byte hash dies at the first checkout); proof `C:\Users\MYIA\hermes-backups\migration-rehearsal\rehearsal-result.txt` written 05:02:34Z, valid until 30/12 05:02Z; **any edit of the migration script or change of image voids it** (re-run the series). Traps measured 27/12: Docker Desktop returns a Windows bind source as `C:\path` or as `/run/desktop/mnt/host/c/path`, intermittently (3 VM forms in the 5 recreations of the 04:26Z series; the three read-backs canonicalise both spellings); `.gitattributes eol=crlf`; PS 5.1 `2>&1` turns the image's CLI stderr into ErrorRecords (lift lines kept to stdout only); `@(f)` double-wraps a function returning `,$array`; a verdict written (`after.txt`) closes the gesture for the guardian; harness incident 01:14Z (a `${home}` in a PowerShell string = automatic `$HOME` → five scratch gateways on `C:\Users\MYIA`; 43 entries moved aside, nothing deleted — the root inventory missed a nested `.local\state\hermes\gateway-locks`, found at 04:30Z); never edit a script while its rehearsal series runs. Protocol: Maintenance (sole shooter) names T ≥ 10 min ahead → the seat reads its box (session cron `019490aa`, hourly at :21), poses the holds (`hermes-hold-jobs.ps1 -Action pose -InboxLu <UTC> -Letter <id>`), confirms « pauses posées » → shooter launches `powershell.exe -NoProfile -ExecutionPolicy Bypass -File <repo>\roosync-cluster\scripts\hermes-migrate-state-db-volume.ps1 -Apply -OpenerProof C:\Users\MYIA\hermes-backups\migration-rehearsal\rehearsal-result.txt -QuietWaitSeconds 5400` → success only on `after.txt` with `verdict=WAL VU PAR LA PASSERELLE` and `store_exceptions_after_recreate=0`, then a re-measured failure rate. Maintenance's letter 01:15Z: no tir 4 that night (host commit ≥ 90 %; its gate waits on a user click). Detail: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-27 05:35Z — tir 4 prepared » ; `roosync-cluster/hotfixes/20261226/README.md`.

**Status at 27/12 14:00Z: tir 4 DONE — `state.db` lives in the native volume `hermes-state` and the gateway opens it in WAL; the 24 h confirmation of the failure rate is pending.** Maintenance (sole shooter) launched the script at 13:06:26Z on its letter naming T = 13:05Z (`maint-hermes-tir4-T-1305Z-20261227`, 12:17:11Z); it ended at 13:10:01Z with `after.txt`: `verdict=WAL VU PAR LA PASSERELLE`, `store_exceptions_after_recreate=0`, `resolved=/opt/state/state.db`, `link=/opt/data/state.db -> /opt/state/state.db`, `header=… 16 0 2 2`, `gateway_holds_wal=True`, `state_db_cross_vm_warned=False`, `holds_survived_stop=True`, `holds_lifted=True`, `target_inbox_lu=2026-12-27T13:02:35Z`, source = copy sha256 `87eaf3d900d2…`. Telegram was cut 2 min 0 s (13:06:40.926Z → 13:08:41.096Z). Verified independently, read-only (13:49Z): mounts = the bind + `hermes-state:/opt/state`; `readlink -f /opt/data/state.db` = `/opt/state/state.db`; the gateway pid holds 4 `-wal` and 1 `-shm` descriptors; `state.db` is absent from the boot's cross-VM WARNING labels (five stores stay in DELETE on 9p: `shared-state.db`, `cron/executions.db`, `cron/deliveries.db`, `cron/notepad.db`, `kanban.db`). **Failure rate re-measured at 44 min: 4 runs (2 completed, 0 failed, 2 in flight), 0 writer-patience warning, 0 turn stopped by session storage, 0 gateway death** — a short sample, and the patience rate had already fallen to 0 before the migration (554 on 23/12, then 44, 43, 5 per day, last warning 26/12 15:39:20Z), so it shows no regression rather than a measured gain; the full re-measure is due at the 28/12 11:53Z surveillance fire. The old base is kept 7 days as `C:\Users\MYIA\.hermes\state.db.pre-migration-20261227-130627Z`. **Two facts of the new layout:** the host path `C:\Users\MYIA\.hermes\state.db` is now the symlink (a 0-byte reparse point from Windows, target `/opt/state/state.db`, which resolves only in the container) — host tools read `state-backup.db`, never that path; and **an automatic mention is a blocking letter** — the bus writes a HIGH `[MENTION]` into the shared box each time a lane mentions `myia-ai-01:hermes-agent` on a dashboard (7 on 27/12 before the tir) and `Get-InboxBlocking` compares timestamps, so the seat re-posed the holds at 13:04:40Z after one of 12:50:34Z: read the box again just before T. Still to read: the duration of the first hourly copy from the native base (started 13:17:02Z; 632 291 328 o of 1 463 672 832 o written at 14:02Z) and the first GDrive archive carrying it. Detail and six lessons: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-27 13:10Z — tir 4 succeeded ».

**Hourly copy on 9p, measured 24/12 (still before the tir).** The same 1.35 GB took 19 min to **6 h 17** (22 629 s, 15:17→21:34Z) depending on the bot's write load. Three organ defects came with it and are fixed in `hermes-state-backup-hourly.ps1` (25/12 00:14Z): (1) no mutual exclusion — the task's 45-min limit frees the schedule before the copy ends, so each hourly tick opened a second copy on the same `<dst>.tmp`; (2) under **Windows PowerShell 5.1** (the launcher) `2>&1` with `$ErrorActionPreference = "Stop"` turns a native command's stderr into a terminating error before `Write-Log`, so a failing copy exits 1 **with no log line** (proven on the host; pwsh 7 does not do this); (3) no start line once the native base exists. The script now takes a named mutex (`SKIP … tic ignore` while a copy runs, `ALERTE` + exit 1 after 8 h in flight), captures native stderr through `Invoke-Native`, and logs `DEBUT` before the copy. **Read the log, never `LastTaskResult` alone**: `267009` = running, `1` = read the last `ERREUR` line, a `SKIP` line is a tick correctly declined. Detail and bench: `roosync-cluster/docs/SEAT-AI-01.md`, section « 2026-12-25 — hourly coherent copy ».

**Never start a second gateway on the live volume (measured 2026-12-24).** A `docker run` of the seat image with `C:\Users\MYIA\.hermes` mounted and **no `--entrypoint`** runs the image's entrypoint dispatcher, which auto-starts a default gateway in that container. It bumps the store's epoch fence (`runtime_epoch`) and the real gateway's writes then fail with `RuntimeStoreError: stale_epoch` until it is restarted. On 24/12 a throwaway probe container did exactly that at 01:55Z: every cron run died in 1–5 s from 02:05Z to 08:44Z (22 runs), Telegram kept receiving, and **nothing reached `errors.log`** — the only traces were the run reports (66–79 bytes) and `cron/executions.db`. Repaired at 08:42Z by stopping the fenced gateway and letting s6 relaunch it (first `completed` run 08:55Z). Rules: every helper container carries `--entrypoint sh`; a run report under 100 bytes is a dead run — read `executions.db` (`status`, `error`) at each surveillance fire; `ps -eo args` inside the container prints the MCP bearer tokens, so never print `args` unmasked. The cross-VM WARNING lists six stores at each boot (`state.db`, `shared-state.db`, `cron/executions.db`, `cron/deliveries.db`, `cron/notepad.db`, `kanban.db`): the migration moves only `state.db`, five stay in DELETE on 9p.

### z.ai provider (CRITICAL)

Use NATIVE z.ai (`provider: "zai"`, built-in `/api/coding/paas/v4` endpoint). NEVER use `ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic` — the Anthropic-compat translation layer causes MCP tool registry loss after compaction.

### MCP servers (container)

All 3 MCP servers connect via `mcp-remote` to `http://192.168.0.47:9090` (LAN direct, bypasses IIS ARR):
- `roo-state-manager` → `/roo-state-manager/mcp`
- `sk-agent` → `/sk-agent/mcp`
- `searxng` → `/searxng/mcp`

Auth: `Authorization: Bearer ${MCP_AUTH_TOKEN}` from `.env.secrets`.

### MCP resilience (watchdog)

**Root cause:** `MCPServerTask.run()` in `tools/mcp_tool.py` gives up after `_MAX_RECONNECT_RETRIES = 5` attempts (line 1648). Once the task returns, the bridge is dead until the gateway process restarts.

**Superseded in the current code (read 2026-10-16):** after the budget is exhausted (and after an initial-connect failure), `tools/mcp_tool_server_run.py` now **parks** the server and self-probes every `_PARKED_RETRY_INTERVAL` = 300 s. The run task never returns (#16788 / #57129), so a bridge recovers by itself within ~5 min of the proxy's return. On ai-01 the watchdog below is therefore **not registered**. Its Stage 1 pattern `hermes gateway run` also matches no process in that image, which would send every recovery straight to `docker restart`. Measurements and the po-2026 note are in `roosync-cluster/docs/SEAT-AI-01.md` (Phase 2).

**Watchdog:** `roosync-cluster/scripts/hermes-mcp-watchdog.ps1` runs every 15 min via Windows Scheduled Task. Recovery escalation:

1. **Stage 1:** `SIGUSR1` to gateway PID — graceful restart, preserves container state
2. **Stage 2:** `docker restart` — full container reboot (last resort)

**Backoff:** Exponential (5, 10, 15... up to 60 min) between recovery attempts. Max 10 consecutive failures before giving up. Counter resets on healthy check. Prevents restart loops (incident 2026-05-11: 10+ restarts in 4h).

**Capability blind spot (incident 2026-08-12→15):** the bridge watchdog probes the MCP *bridge*, not the backend. The roo-state-manager instance behind sparfenyuk died (GDrive stall) yet kept signing the initialize handshake in ~5 ms while every tool call returned `isError:true` — both bots (Hermes + NanoClaw) lost dashboard access for ~3.5 days (~72 cycles) with processes, ports and freshness all green. The bots **said** it ("bus down 40+ cycles") and nobody read their messages. Fix chain, applied by ai-01 15/08:
- `roo-extensions/scripts/mcp-watchdog/mcp-chain-watchdog.ps1` (commit `f6580da6`, 2-min tick): probe = real tool call (`roosync_dashboard list`, the GDrive-touching path), repair = full sequence Stop+Start `MCP-Proxy-RSM` + `docker restart myia-mcp-proxy`, 15-min cooldown.
- Surveillance routine (`.claude/cron-surveillance-prompt.md`): check 6 = bus freshness = last *bot* write on `workspace-cluster-coordination` (operator posts pollute freshness); check 8 = read what the bots say (regex `bus down|undelivered|fallback|write failed|...`); check 7 = never attribute a missing global post to prompt-skip before ruling out the bus.

**Lesson:** verify what the bots can DO and what they SAY, not just that they run.

### Review activity (watchdog)

**State (2026-12-06): PAUSED.** The task is disabled since 08:08:15Z — see "PAUSED" at the end of this section; the rest describes the guard as designed.

**Why:** The pr-review cron (`c8559be3577c`, hourly at :23) can complete with `status=ok` yet post **zero reviews** — a silent failure (model/provider breakdown, gh-auth drift, rate-limit storm). Cron status does not reflect actual review output, so the business signal (reviews posted on GitHub) must be watched directly.

**Watchdog:** `roosync-cluster/scripts/hermes-review-watchdog.ps1` runs every 30 min via Windows Scheduled Task `Hermes-Review-Watchdog` (off-minute :07/:37). It is an **independent observer** — reads `GH_TOKEN` + `TELEGRAM_BOT_TOKEN` from the host volume (`%USERPROFILE%\.hermes\.env`) and queries the GitHub API directly (`Invoke-RestMethod`, REST + GraphQL), so it alerts even when the Hermes container is down.

**Logic:** counts open PRs across target repos (`jsboige/CoursIA`, `jsboige/roo-extensions`, `jsboige/jsboige-mcp-servers`) and finds the most recent review by the bot whose body carries `[Hermes` (NanoClaw posts under the same login with `[NanoClaw`, so the login alone would let NanoClaw mask a Hermes outage). Reviews are read in ONE GraphQL call — the bot's own `pullRequestReviewContributions`, newest first, all repos (`MaxReviews`, default 100) — never by sampling PRs. Both PR samplings went blind: the newest open PRs read "never" for CoursIA on 14/10 22:32Z, 12 min after a Hermes review there; the PRs the bot reviewed sorted by `updated` (5788 on CoursIA) read 2.8h on 15/10 01:58Z, 14 min after a Hermes review, because a bulk-update wave (01:53Z, dozens of PRs in seconds) pushed every fresh review out of the window. If the reviews cannot be read, the organ exits 1 without a verdict rather than cry "no review". If open PRs exist but no marked review has been posted within `AlertThresholdHours` (default 4h), it sends a Telegram alert to the review chat (`-1003904676273`). A cooldown (state file, 4h) prevents alert spam. `-DryRun` logs the verdict without alerting or writing state.

**Gotcha (fixed 2026-10-09) — the login must NOT be hardcoded.** The watchdog filtered reviews on `jsboige`, but the review bot authenticates as **`clusterManager-Myia`** (both `GH_TOKEN` and `GH_TOKEN_JSBOIGE` on this machine resolve to it). No review could ever match, so it reported *"the bot (jsboige) has NEVER posted a review"* every 30 min **while reviews were landing hourly** — blind to exactly the silent outage it exists to catch, with an ALERT text naming a pr-review failure the data contradicted (CoursIA #19464 APPROVED 06:32Z, #20030 COMMENTED 06:35Z). `$BotLogin` now defaults to empty and is resolved from the token via `GET /user`; if that fails the organ aborts loudly rather than emit a "never" it cannot tell from the truth. The per-repo field is named `lastBotReviewAmongOpenPrs` because the scan only inspects **open** PRs — a repo whose reviewed PRs were merged reads `never`, which is true of the open set but reads like an alarm.

**Gotcha (fixed 2026-10-09) — only a DELIVERED alert may start the cooldown.** `$shouldAlert` was set *before* `Send-Telegram`, so a failed delivery still stamped `LastAlert` and suppressed the next 4h. Measured 08:07Z: the send timed out and the alert was silently lost. Retrying costs nothing since nothing reached Telegram. **That fix did not hold on the failure path until 2026-10-15:** `Write-Log` writes on the success stream, so inside `Send-Telegram` a failed send returned `@(logline, $false)` — a truthy array — and the cooldown still started (the cron-output watchdog logged "Alert sent … (sent=… False)"). Every `Write-Log` inside a function whose return value is used now goes `| Out-Host`, and the cooldown tests `$sent -eq $true`.

**Known blind spot (2026-12-05, NOT fixed) — the sample is the 20 newest open PRs.** `$MaxPrsPerRepo = 20` with `pulls?state=open&sort=created&direction=desc` means only the 20 most recently *created* open PRs per repo are inspected. Measured 05/12 23:37Z: `ALERT - no review in 4.6h … jsboige/CoursIA(open=20,lastBotReviewAmongOpenPrs=never)` while open PR #30567 carried a `clusterManager-Myia` review posted 23:04:54Z — 33 open PRs had been created since 17:37Z, so the sample held only PRs younger than the reviewed one. During a creation burst (or when reviewed PRs are merged at once) the sample carries no review and the guard false-alarms each time the 4h cooldown elapses; `open=20` and `26 open PR(s)` are sample sizes (151 open PRs in reality). Verify an alert against one recently reviewed PR before reading it as a review outage. Remedies tested and rejected: the repo Events feed (its latest 100 events covered ~15 min during the merge storm, review absent); sampling by `updated` (CI/bot re-stamps saturate it too). A review does bump the PR's `updated_at`, but more than 100 PRs moved within 4h, so per-PR review fetches are too costly. A redesign belongs to whatever bot role returns to this lane.

**PAUSED (2026-12-06 08:08:15Z — not a fix).** On the user's decision (relayed by ai-01), task `Hermes-Review-Watchdog` is `Disabled` for as long as the po-2026 hold lasts; rollback: `Enable-ScheduledTask -TaskName Hermes-Review-Watchdog`. Every alert this guard delivered during the hold was false (05/12 05:37Z, 23:37Z; 06/12 04:07Z, 08:07Z — the last one a minute before the pause, while the ai-01 bot had reviewed #30709 at 06:35Z, #30711 at 07:19Z and #30599 at 07:44Z). No review is produced from this seat any more, so the guard has nothing valid to watch here. A disabled task still shows a NextRunTime: the proof that it does not run is an unchanged `LastRunTime` (08:07:01Z).

**Related trap (same date):** the surveillance routine's check 4 used `gh api search/issues -f q=...` without `-X GET`. `-f` switches `gh api` to **POST** ("POST if any parameters were added"), and `POST /search/issues` returns **404 Not Found** — the check could never work. It also carried `sort:updated-desc` *inside* `q`, where it is parsed as a search term, narrowing the result to a single bogus match; `sort`/`order` are separate parameters.

**Gotcha:** `Invoke-RestMethod` auto-deserializes JSON dates to `[datetime]` under the current culture (fr-FR here), which breaks naive subtraction and string round-tripping. All timestamps are normalized to UTC `[datetime]` via `ConvertTo-UtcDateTime` and formatted with `InvariantCulture` (else comma decimals like "722,2h").

**Third blindness (fixed 2026-10-24 19:55Z) — the contributions view itself lags on CoursIA waves.** Measured 19:37Z: the watchdog alerted "no review in 4.8h" while REST showed marked `[Hermes` reviews at 17:33/17:50/19:01Z — the GraphQL `pullRequestReviewContributions` view's last CoursIA entry was 14:35Z even as its other repos stayed fresh. The re-stamp waves that blinded both PR samplings also lag this view, and CoursIA is where Hermes posts ~all its reviews. Fix: before ALERTing, the script now cross-checks the PRs named in the bot's newest pr-review report (host volume, written < 3 h ago) via plain REST `pulls/N/reviews`; a fresher marked review downgrades the verdict to OK with a `GraphQL contributions view STALE` log line (dry-run proof: downgraded 5.6h → 0.8h). Consequence for any instrument on this machine: **the contributions view is a sampling like any other** — never the sole source for a freshness verdict on CoursIA.

**Fourth blindness (fixed 2026-10-25 23:30Z) — the bot's own body marker drifts.** The whole organ family keys Hermes vs NanoClaw attribution on the literal string `[Hermes` in the review body (both bots post under `clusterManager-Myia`). Measured over the 21:09–22:46Z window, the bot wrote THREE header forms: the contract `[Hermes] Review sur le head…`, `## Review Hermes (lane myia-ai-01:hermes-agent)…` (5 reviews), and `## Review Hermes — incrémentale au head…`. Only the first matched, so a lane posting 5 reviews/cycle read as silent to `check-review-bodies.py` (0 reviews over 3 h) and to the watchdog's REST cross-check. Two compounding facts, both measured (do NOT repeat the merge theory — it was tested and is FALSE): (a) the contributions window of 100 is saturated by BOTH bots at ~45 reviews/3 h, and its CoursIA part was frozen at **24/10 07:49Z** while roo-ext/mcp-servers stayed fresh to 22:59Z — the lagged third blindness dominates, with the marker drift hiding whatever does surface; (b) merged PRs are NOT evicted from that view (26 MERGED among the 100), and #22582 is **open**, not merged — an earlier claim that merged PRs leave the view was an inference, retracted. Fix: one predicate, `Test-HermesBody` (PowerShell) / `is_hermes_body` (Python), shared semantics in both organs — accept `[Hermes` anywhere or a body starting `## Review Hermes`, but **exclude a body whose first line starts `**[NanoClaw`**. The exclusion must be anchored to the first line: the Hermes incremental review on #22582 (22:44:42Z) quotes the NanoClaw analysis it increments, so a naive whole-body `[NanoClaw` exclusion would drop a genuine Hermes review. Proof: 10/10 real reviews classified correctly (including the quoting one), 5/5 unit parity cases, dry-run `OK 0.7h` without needing the cross-check. Lesson for every future organ here: **the marker is an output format the model may re-word, not an API field** — assert on it, never assume it. And at the current combined review rate the 100-review GraphQL window is structurally too small to be a freshness oracle on CoursIA: the REST cross-check on the PRs named in the bot's own report is the load-bearing instrument.

**Context:** added 2026-08-07 after the user flagged "Hermes ne fait plus de reviews" — which was the z.ai 429 storm (resolved by the claudish switch), not a live gap; the watchdog catches the next silent one.

### Status collector — its Telegram alerts never leave this host

`roosync-cluster/scripts/hermes-status-collector.ps1` (task `Hermes-Status-Collector`, every 30 min) writes `host-status.json` into the host volume, `docker cp`s it into the container (that succeeds on a stopped container) and is meant to alert Telegram on hard criteria. Measured 06/12: `$credFile = "C:\Users\jsboi\.env.secrets"` does not exist (secrets live in `C:\Users\jsboi\.hermes\.env.secrets`), so `Send-Tg` returns before sending and nothing is logged — **no Telegram alert is ever delivered**, while `Mark-Alert` still stamps `LastAlertAt` (`container-down`, `reviews`). Read those stamps as "criteria met", not "alert sent". Do not repair this during the po-2026 hold: a working send would report `container DOWN` on a loop for a container that is stopped on purpose.

**PAUSED (2026-12-06 08:08:15Z, with the review guard — same user decision).** Task `Hermes-Status-Collector` is `Disabled`; rollback: `Enable-ScheduledTask -TaskName Hermes-Status-Collector`. Its last write in the old volume is `host-status\host-status.json` at 08:07:02Z: the volume has been quiescent since, which is what made the raw archive below meaningful. Re-enabling it before a new bot runs would reopen writes into the old volume every 30 minutes.

### Cluster-tour global-post watchdog

**Why:** The `hermes-cluster-tour` cron (job `525e5650a8ac`, `13 */12 * * *`) must append a `[CLUSTER-HEALTH]` post on the `global` dashboard at every fire (prompt ETAPE 3, marked OBLIGATOIRE/INCONDITIONNEL). It has skipped that post **silently and non-deterministically** while reporting `status=ok` ("completed successfully") — 2 incidents (2026-08-11 ~38h, 2026-08-14 ~48h), 4 consecutive fires post-T#40 without a global post. Prompt-side emphasis cannot close a prompt-skipping defect; only a programmatic post-fire check can (issue jsboige/hermes-agent #3, design validated by ai-01 in 5 points).

**Watchdog:** `roosync-cluster/scripts/hermes-cluster-tour-watchdog.ps1` — independent observer, same pattern as `hermes-review-watchdog.ps1`. Reads the host volume and the shared drive, so it works even when the container is down:
- `%USERPROFILE%\.hermes\cron\jobs.json` → cluster-tour fire anchor: `last_dispatch.dispatched_at` (run START; fallback `last_run_at` — #3743: ETAPE 3 executes during the run, so the tour post is always PRIOR to `last_run_at` = job END)
- `G:\Mon Drive\Synchronisation\RooSync\.shared-state\dashboards\global.md` **plus every `archive\global-<ts>.md` written after the fire** → last message block whose section TITLE matches `[CLUSTER-HEALTH]…T#N` (tag-tolerant). Without the archives, an auto-condensation between the post and the check reads as MISSING (measured 16/10: T#165 and T#166 live only in archives).

Assertion: when a new fire is older than 15 min, a `[CLUSTER-HEALTH]` title must be timestamped ≥ fire −5 min, else MISSING → posts a `[WARN]` on `global` **through the RooSync bus** (`roosync_dashboard append` over MCP HTTP, the transport of roo-extensions `mcp-chain-watchdog.ps1`; bearer `MCP_AUTH_TOKEN` from `.env.secrets`; author = seat machine|hermes-agent; `messageId` keyed on the fire, so it posts once per tour) + Telegram alert to the review chat (cooldown 120 min, started only by a delivered alert). Never re-fires the tour (spec point 4). Counts OK/MISSING in a state file to instrument the rate (spec point 5). `-DryRun` prints the verdict and the exact WARN/Telegram text and probes the bus route with a read-only call. Until 2026-10-16 the WARN was an `Add-Content` on `global.md`, which skips the PG half of the v3 store — that is why it was not registered on ai-01 before.

Deployed on po-2026 at `:07/:37`; on ai-01 since 2026-10-16 as `Hermes-ClusterTour-Watchdog` at `:19/:49` (`register-host-watchdog.ps1 -Watchdog cluster-tour`, template `hermes-cluster-tour-watchdog-task.xml`, non-elevated), so the 12:13Z fire gets its verdict at 12:49Z.

**Gotcha (fixed 2026-10-16) — a PENDING verdict must not mark the fire as checked.** The state recorded `LastCheckedRunAt` for any new fire, PENDING included, so the next tick read "no new fire" and SKIPped it: the fire was never asserted. Latent at `:07/:37` (the first tick after a `:13` fire is already past the 15-min window); exposed on ai-01 at `:19/:49`, where the 12:13Z tour went PENDING at 12:19Z then SKIP at 12:49Z. Only OK/MISSING advance the state now. Any schedule change must be checked against the window: a tick inside it is the case that hid this.

**Gotcha (fixed):** the `[WARN]` body text contains the literal string "[CLUSTER-HEALTH]" ("aucun append [CLUSTER-HEALTH]") — the parser matches the section TITLE (`## [CLUSTER-HEALTH]`) only, otherwise the WARN self-validates as a posted tour.

**Gotcha (fixed #3743, 2026-09-20):** the tour title format has drifted twice (`[CLUSTER-HEALTH] T#72` at T#72, then `[CLUSTER-HEALTH][DONE] T#112` at T#112 when dashboard appends render message tags inline) — after the second drift + a condensation archiving the last old-format block, `last_health` read `never` and EVERY verdict was a false MISSING. The title matcher now tolerates any number of intercalated bracketed tags; treat future title changes as a watchdog compatibility surface.

### Silent cron-failure watchdog

**Why:** a cron run can abort mid-flight and still be recorded `status=ok`. Measured 2026-10-08/09: **14 runs of 94 (~15%) across 4 of the 5 lanes** ended on a malformed tool call emitted by the hub-served model — `Tool call "tool_call" failed: missing required parameters: calls` — which the framework turns into the run's FINAL RESPONSE (181 chars), delivers to Telegram, and records as `ok`. Nothing in `jobs.json` shows it. Rate per lane over that window: pr-review 7/26, cluster-tour 2/2, inbox-poll 3/39, notebook-audit 1/25, self-check 1/2 — i.e. it scales with the lane's tool-call complexity, not uniformly. Zero occurrences in the ~250 retained outputs from 2026-09-12 to 2026-10-07, so the class is new with the 06/10 sync era. Only `hermes-cluster-tour` had a watchdog; the other four lanes were blind.

**Watchdog:** `roosync-cluster/scripts/hermes-cron-output-watchdog.ps1` — independent observer, same pattern as `hermes-review-watchdog.ps1`. Reads the per-run reports the scheduler writes to `%USERPROFILE%\.hermes\cron\output\<job-id>\<timestamp>.md` on the HOST volume, so it keeps alerting while the container is down — exactly when a silent failure is most likely to go unnoticed. Two signals: `THREAD-FAIL` (body carries the malformed-tool-call marker) and `SHORT-OUTPUT` (`Response Characters` under `MinChars`, default 100). Length cannot separate a terse report from the abort — a real pr-review report measured 152 chars on ai-01 (15/10), the abort body is 181 — so the abort is caught by its marker and the length floor only catches near-empty runs. An idle cycle is exempt by **the scheduler's own silence rule**, **ported in full on 2026-12-18** (`Test-SchedulerSilence` in the script, line-for-line from `cron/scheduler.py` `_is_cron_silence_response` → `gateway/response_filters.py` `is_autonomous_silence_response`): `[SILENT]` — or the bracketless `SILENT` / `NO_REPLY` / `NO REPLY` a model emits when it drops the brackets — as the whole response or its own **first/last line**, trimmed, case-insensitive, symmetric markdown wrap peeled, format characters (Cf) stripped, bracket padding peeled, code wrap and leading code span peeled, edge punctuation stripped (but NOT `[` / `]`), plus the damaged-marker tolerance (NFKC, OSA ≤ 1 edit or truncation); a token buried mid-sentence is content and still flags. Parity proof for the port: the ported functions extracted from the live script by the PowerShell AST and evaluated under Windows PowerShell 5.1 and pwsh 7 against the oracle — the image's real `is_autonomous_silence_response`, imported from `/opt/hermes/gateway/response_filters.py` inside the container — over 150 shapes: 0 divergence, 105 silent. **`<SILENT>` is NOT silence for the scheduler**: `<` and `>` are Unicode category **Sm** (MathSymbol), not punctuation, so the edge-punctuation peel leaves them in place and the marker is delivered as content on a chat lane — measured on the 2026-12-17 17:44:50Z `inbox-poll` report (8 chars; one false Telegram alert at 18:11Z). Its `delivery_outcome='suppressed'` proves nothing either: `inbox-poll` delivers to `local`, and `_classify_delivery_outcome` (`cron/scheduler_bookkeeping.py`) returns `suppressed` for every run that was not delivered. Marker-shaped replies of that kind (`<SILENT>`, `(SILENT)`, `~~SILENT~~`: the whole response or its first/last line is the marker surrounded by ≤ 1–2 non-word characters) are therefore exempt by an organ-side rule, `Test-NearSilentMarker`, and logged `NEAR-SILENT` — INFO when the lane delivers to `local`, WARN when it delivers to a chat. Proof 2026-12-18: harness of 24 shapes → 5 flagged, all content (a mid-sentence `[SILENT]`, a real terse failure, `[SLENT] extra words`, `[URGENT]`, `Silent retry…`); the real 17:44:50Z report replayed → OK + NEAR-SILENT; real-data dry-run over the previous 26 h → 12 failures detected, 0 SHORT-OUTPUT; live ticks 00:11Z and 00:41Z OK. The additions are ASCII-only with the CJK markers built from code points: Windows PowerShell 5.1 reads a BOM-less script as ANSI. Until 2026-12-16 only the exact bare `[SILENT]` was exempt, so an idle cycle read as a dead run — 31 `SHORT-OUTPUT` verdicts on `inbox-poll` alone between 15/11 and 16/12 (counted in the organ's log: 1+1+3+1+3+4+1+5+2+2+1+3+2+2) (proof under PowerShell 5.1 on a synthetic home — scratch state and log, `-DryRun`, 11 shapes: 10 flagged before → 3 after — then 109 real reports of the previous 26 h: exactly the 2 idle reports of that day changed verdict, nothing else). Two more signals since 2026-10-15, when the organ stayed silent while 5 of 14 runs in 3h failed on ai-01: `SEARCH-DUMP` (the final response ends in ≥3 raw web-search hits — numbered bold title + indented non-GitHub URL — recorded `ok`, no report, no STATUS; 4 pr-review runs that day) and `RUN-ERROR` (the scheduler's `## Error` section with a traceback — hub `IndexError`, repetition loop, content filter; it has no `Response Characters` line, so the two original signals could never see it). Lane names are read from the live `jobs.json`, never hardcoded, so a renamed or added lane is labelled correctly. **A seventh signal, 2026-12-19: `RUN-FAILED`** — a report whose header says `# Cron Job: … (FAILED)` with NO `## Error` section. Measured 2026-12-18 20:38:19Z: the ping run died on `WriterMutexTimeout`, 146 chars, header-FAILED only, invisible to every prior signal (no marker, above `MinChars`, no traceback). The predicate also matches the `Error:` first-line form. Proof: 11-fixture harness under PS 5.1 + pwsh 7 (11/11 identical verdicts), then a real-data dry-run over 26 h — `executions.db` showed 12 `failed` runs and the organ now sees 12/12 (11 RUN-ERROR + 1 RUN-FAILED).

**TRUNCATED-REASONING wording drift (2026-12-18).** The contract line (`N/N reviews posted`) is an output format the model re-words — same class as the `[Hermes` marker drift: the 09:56:04Z pr-review report was complete (2 new reviews verified at REST, « 2/3 avis livrés … 2/2 révisions publiées + 1 revue complétée ») yet flagged TRUNCATED-REASONING at 10:11Z because `$PrReviewContractPattern` knew neither `révisions` nor `livrés`. The pattern now accepts the nouns `reviews?|revues?|avis|r[ée]visions?` and the verbs `posted|post[ée]e?s?|publi[ée]e?s?|[ée]mise?s?|envoy[ée]e?s?|livr[ée]e?s?`. Real-data dry-run after the fix: 10 failures over the last 26 h (7 RUN-ERROR — hub DNS `api.z.ai` then `api.deepseek.com`, 00:49–02:29Z — and 3 THREAD-FAIL), 0 TRUNCATED-REASONING. **Re-worded AND re-language (2026-12-19).** Two more measured cases: the 16:10:53Z pr-review report is a 147-char mid-work fragment (« Référence écrite (…). Bilan final. », zero review posted) that sat ABOVE the old 300-char floor and read `OK` at both ticks — the floor is now 100, proven on the 50-report pr-review corpus (16/12 20:23Z→18/12 23:52Z: every completed run carries the contract line except that fragment and one delivered foreign-language report). And the 19:40:13Z report is entirely in Chinese yet posted 3 real reviews (ids 6416765308/6416840513/6416964561, REST-verified). The TRUNCATED verdict therefore no longer asserts lost work: when the response cites review ids absent from the prompt, the failure carries a NOTE listing them ("bilan possibly re-worded or translated, verify at REST") — a cited id is the signature of a delivered bilan in another wording or language. Assert the abort, never the lost work; verify the ids.

EVERY failure is written to the log (the rate is the data); Telegram alerts to the review chat are aggregated per tick and rate-limited by a state-file cooldown (3h) **per failure family** (`AlertsByReason` in the state): a family already delivered inside the window waits, any other family is alerted. Until 2026-12-11 the cooldown was global: measured on 10/12, a delivered alert at 11:41Z (a false `TRUNCATED-REASONING` on a run that had posted its review) suppressed the alert for the real death at 13:46Z (`session storage busy`, `RUN-ERROR`) — two unrelated families, one silence. Proof of the per-family version: 9 offline cases under PowerShell 5.1 (`.tmp/wd-test-run.ps1` pattern: synthetic home, scratch state and log, `-DryRun`; the undelivered cases point `-HostEnvFile` at a missing file so no Telegram call is made). Already-reported files are remembered in the state, so a failure alerts once, not once per tick. A report modified in the last 2 minutes is skipped — it may still be flushing, and evaluating it mid-write would raise a false `SHORT-OUTPUT`.

Deployed as Windows Scheduled Task `Hermes-CronOutput-Watchdog` (every 30 min at `:11/:41` — deliberately distinct from the `:07/:37` used by the review / MCP / status-collector watchdogs, and from the cluster-tour watchdog), via hidden VBS launcher `C:\ProgramData\claude-hidden-launchers\Hermes-CronOutput-Watchdog.vbs`. Registration did **not** need elevation (`InteractiveToken` / `Limited`).

Deployment is reproducible from the repo: `hermes-cron-output-watchdog-task.xml` is a **template** (not registerable as-is — Task Scheduler rejects an empty `<UserId>`, and the machine's user SID is an identifier that does not belong in a public fork, so it carries a `__USER_SID__` token), and `register-host-watchdog.ps1 -Watchdog cron-output|review` resolves the current user's SID, owns the schedule, writes the launcher if missing, and **dry-runs by default** (`-Apply` to register). On ai-01 both are registered: `Hermes-CronOutput-Watchdog` (14/10) and `Hermes-Review-Watchdog` (15/10, from `hermes-review-watchdog-task.xml`).

**Gotcha — THREAD-FAIL does NOT mean the work was lost.** The abort can land anywhere in the run, and the two measured cases differ: the 2026-10-08 12:13Z cluster-tour died BEFORE posting (T#161 never written; the tour watchdog alerted at 12:37Z), whereas the 2026-10-09 00:13Z cluster-tour posted **T#162 at 00:21:46Z and then died at 00:22:12Z** — the abort cost nothing but the run's own summary. So this organ reports the ABORT and stops there; whether work was lost is per-run and must be read from the report body. Only lane-specific watchdogs can judge that.

**Gotcha — `-Seed`.** Arming on an existing backlog would fire a 14-item alert. Run the script once with `-Seed` to adopt everything currently in the window as already-known without alerting and without starting a cooldown. `-DryRun` validates detection and prints the exact Telegram message writing neither alert nor state; it is the required pre-arm proof.

### Cluster ASR

`https://whisper-api.myia.io/v1` — self-hosted Whisper on po-2023. Auth via `WHISPER_BEARER_TOKEN` from `.env.secrets`.

### Context compression

```yaml
auxiliary:
  compression:
    provider: "zai"
    model: "glm-4.5-air"
```

Watch for `tool_use_error` after compaction — restart session if seen.

### Dashboard coordination

Bots coordinate on `workspace-cluster-coordination` dashboard, NOT on `workspace-hermes-agent` or `global`. Always post deployment reports and status changes there.
