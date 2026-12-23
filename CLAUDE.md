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

**Watchdog:** `roosync-cluster/scripts/hermes-review-watchdog.ps1` runs every 30 min via Windows Scheduled Task `Hermes-Review-Watchdog` (off-minute :07/:37). It is an **independent observer** — reads `GH_TOKEN` + `TELEGRAM_BOT_TOKEN` from the host volume (`C:\Users\jsboi\.hermes\.env`) and queries the GitHub REST API directly (`Invoke-RestMethod`), so it alerts even when the Hermes container is down.

**Logic:** counts open PRs across target repos (`jsboige/CoursIA`, `jsboige/roo-extensions`) and the most recent review by the bot. If open PRs exist but no review has been posted within `AlertThresholdHours` (default 4h), it sends a Telegram alert to the review chat (`-1003904676273`). A cooldown (state file, 4h) prevents alert spam.

**Gotcha (fixed 2026-10-09) — the login must NOT be hardcoded.** The watchdog filtered reviews on `jsboige`, but the review bot authenticates as **`clusterManager-Myia`** (both `GH_TOKEN` and `GH_TOKEN_JSBOIGE` on this machine resolve to it). No review could ever match, so it reported *"the bot (jsboige) has NEVER posted a review"* every 30 min **while reviews were landing hourly** — blind to exactly the silent outage it exists to catch, with an ALERT text naming a pr-review failure the data contradicted (CoursIA #19464 APPROVED 06:32Z, #20030 COMMENTED 06:35Z). `$BotLogin` now defaults to empty and is resolved from the token via `GET /user`; if that fails the organ aborts loudly rather than emit a "never" it cannot tell from the truth. The per-repo field is named `lastBotReviewAmongOpenPrs` because the scan only inspects **open** PRs — a repo whose reviewed PRs were merged reads `never`, which is true of the open set but reads like an alarm.

**Gotcha (fixed 2026-10-09) — only a DELIVERED alert may start the cooldown.** `$shouldAlert` was set *before* `Send-Telegram`, so a failed delivery still stamped `LastAlert` and suppressed the next 4h. Measured 08:07Z: the send timed out and the alert was silently lost. Retrying costs nothing since nothing reached Telegram.

**Known blind spot (2026-12-05, NOT fixed) — the sample is the 20 newest open PRs.** `$MaxPrsPerRepo = 20` with `pulls?state=open&sort=created&direction=desc` means only the 20 most recently *created* open PRs per repo are inspected. Measured 05/12 23:37Z: `ALERT - no review in 4.6h … jsboige/CoursIA(open=20,lastBotReviewAmongOpenPrs=never)` while open PR #30567 carried a `clusterManager-Myia` review posted 23:04:54Z — 33 open PRs had been created since 17:37Z, so the sample held only PRs younger than the reviewed one. During a creation burst (or when reviewed PRs are merged at once) the sample carries no review and the guard false-alarms each time the 4h cooldown elapses; `open=20` and `26 open PR(s)` are sample sizes (151 open PRs in reality). Verify an alert against one recently reviewed PR before reading it as a review outage. Remedies tested and rejected: the repo Events feed (its latest 100 events covered ~15 min during the merge storm, review absent); sampling by `updated` (CI/bot re-stamps saturate it too). A review does bump the PR's `updated_at`, but more than 100 PRs moved within 4h, so per-PR review fetches are too costly. A redesign belongs to whatever bot role returns to this lane.

**PAUSED (2026-12-06 08:08:15Z — not a fix).** On the user's decision (relayed by ai-01), task `Hermes-Review-Watchdog` is `Disabled` for as long as the po-2026 hold lasts; rollback: `Enable-ScheduledTask -TaskName Hermes-Review-Watchdog`. Every alert this guard delivered during the hold was false (05/12 05:37Z, 23:37Z; 06/12 04:07Z, 08:07Z — the last one a minute before the pause, while the ai-01 bot had reviewed #30709 at 06:35Z, #30711 at 07:19Z and #30599 at 07:44Z). No review is produced from this seat any more, so the guard has nothing valid to watch here. A disabled task still shows a NextRunTime: the proof that it does not run is an unchanged `LastRunTime` (08:07:01Z).

**Related trap (same date):** the surveillance routine's check 4 used `gh api search/issues -f q=...` without `-X GET`. `-f` switches `gh api` to **POST** ("POST if any parameters were added"), and `POST /search/issues` returns **404 Not Found** — the check could never work. It also carried `sort:updated-desc` *inside* `q`, where it is parsed as a search term, narrowing the result to a single bogus match; `sort`/`order` are separate parameters.

**Gotcha:** `Invoke-RestMethod` auto-deserializes JSON dates to `[datetime]` under the current culture (fr-FR here), which breaks naive subtraction and string round-tripping. All timestamps are normalized to UTC `[datetime]` via `ConvertTo-UtcDateTime` and formatted with `InvariantCulture` (else comma decimals like "722,2h").

**Context:** added 2026-08-07 after the user flagged "Hermes ne fait plus de reviews" — which was the z.ai 429 storm (resolved by the claudish switch), not a live gap; the watchdog catches the next silent one.

### Status collector — its Telegram alerts never leave this host

`roosync-cluster/scripts/hermes-status-collector.ps1` (task `Hermes-Status-Collector`, every 30 min) writes `host-status.json` into the host volume, `docker cp`s it into the container (that succeeds on a stopped container) and is meant to alert Telegram on hard criteria. Measured 06/12: `$credFile = "C:\Users\jsboi\.env.secrets"` does not exist (secrets live in `C:\Users\jsboi\.hermes\.env.secrets`), so `Send-Tg` returns before sending and nothing is logged — **no Telegram alert is ever delivered**, while `Mark-Alert` still stamps `LastAlertAt` (`container-down`, `reviews`). Read those stamps as "criteria met", not "alert sent". Do not repair this during the po-2026 hold: a working send would report `container DOWN` on a loop for a container that is stopped on purpose.

**PAUSED (2026-12-06 08:08:15Z, with the review guard — same user decision).** Task `Hermes-Status-Collector` is `Disabled`; rollback: `Enable-ScheduledTask -TaskName Hermes-Status-Collector`. Its last write in the old volume is `host-status\host-status.json` at 08:07:02Z: the volume has been quiescent since, which is what made the raw archive below meaningful. Re-enabling it before a new bot runs would reopen writes into the old volume every 30 minutes.

### Cluster-tour global-post watchdog

**Why:** The `hermes-cluster-tour` cron (job `525e5650a8ac`, `13 */12 * * *`) must append a `[CLUSTER-HEALTH]` post on the `global` dashboard at every fire (prompt ETAPE 3, marked OBLIGATOIRE/INCONDITIONNEL). It has skipped that post **silently and non-deterministically** while reporting `status=ok` ("completed successfully") — 2 incidents (2026-08-11 ~38h, 2026-08-14 ~48h), 4 consecutive fires post-T#40 without a global post. Prompt-side emphasis cannot close a prompt-skipping defect; only a programmatic post-fire check can (issue jsboige/hermes-agent #3, design validated by ai-01 in 5 points).

**Watchdog:** `roosync-cluster/scripts/hermes-cluster-tour-watchdog.ps1` — independent observer, same pattern as `hermes-review-watchdog.ps1`. Reads everything from the HOST volume so it works even when the container is down:
- `C:\Users\jsboi\.hermes\cron\jobs.json` → cluster-tour fire anchor: `last_dispatch.dispatched_at` (run START; fallback `last_run_at` — #3743: ETAPE 3 executes during the run, so the tour post is always PRIOR to `last_run_at` = job END)
- `G:\Mon Drive\Synchronisation\RooSync\.shared-state\dashboards\global.md` → last message block whose section TITLE matches `[CLUSTER-HEALTH]…T#N` (tag-tolerant)

Assertion: when a new fire is older than 15 min, a `[CLUSTER-HEALTH]` title must be timestamped ≥ fire −5 min, else MISSING → appends a `[WARN]` directly on `global.md` (visible exactly where the post should have been, read by every cluster MCP agent) + Telegram alert to the review chat (cooldown 120 min). Never re-fires the tour (spec point 4). Counts OK/MISSING in a state file to instrument the rate (spec point 5).

Deployed as Windows Scheduled Task `Hermes-ClusterTour-Watchdog` (every 30 min off-minute `:07/:37`, via hidden VBS launcher in `C:\ProgramData\claude-hidden-launchers\`), so a fire at 12:13Z is checked by ~12:37Z.

**Gotcha (fixed):** the `[WARN]` body text contains the literal string "[CLUSTER-HEALTH]" ("aucun append [CLUSTER-HEALTH]") — the parser matches the section TITLE (`## [CLUSTER-HEALTH]`) only, otherwise the WARN self-validates as a posted tour.

**Gotcha (fixed #3743, 2026-09-20):** the tour title format has drifted twice (`[CLUSTER-HEALTH] T#72` at T#72, then `[CLUSTER-HEALTH][DONE] T#112` at T#112 when dashboard appends render message tags inline) — after the second drift + a condensation archiving the last old-format block, `last_health` read `never` and EVERY verdict was a false MISSING. The title matcher now tolerates any number of intercalated bracketed tags; treat future title changes as a watchdog compatibility surface.

### Silent cron-failure watchdog

**Why:** a cron run can abort mid-flight and still be recorded `status=ok`. Measured 2026-10-08/09: **14 runs of 94 (~15%) across 4 of the 5 lanes** ended on a malformed tool call emitted by the hub-served model — `Tool call "tool_call" failed: missing required parameters: calls` — which the framework turns into the run's FINAL RESPONSE (181 chars), delivers to Telegram, and records as `ok`. Nothing in `jobs.json` shows it. Rate per lane over that window: pr-review 7/26, cluster-tour 2/2, inbox-poll 3/39, notebook-audit 1/25, self-check 1/2 — i.e. it scales with the lane's tool-call complexity, not uniformly. Zero occurrences in the ~250 retained outputs from 2026-09-12 to 2026-10-07, so the class is new with the 06/10 sync era. Only `hermes-cluster-tour` had a watchdog; the other four lanes were blind.

**Watchdog:** `roosync-cluster/scripts/hermes-cron-output-watchdog.ps1` — independent observer, same pattern as `hermes-review-watchdog.ps1`. Reads the per-run reports the scheduler writes to `C:\Users\jsboi\.hermes\cron\output\<job-id>\<timestamp>.md` on the HOST volume, so it keeps alerting while the container is down — exactly when a silent failure is most likely to go unnoticed. Two signals: `THREAD-FAIL` (body carries the malformed-tool-call marker) and `SHORT-OUTPUT` (`Response Characters` under `MinChars`, default 300; a real report is ~400-2000 chars). Lane names are read from the live `jobs.json`, never hardcoded, so a renamed or added lane is labelled correctly.

EVERY failure is written to the log (the rate is the data); Telegram alerts to the review chat are aggregated per tick and rate-limited by a state-file cooldown (3h). Already-reported files are remembered in the state, so a failure alerts once, not once per tick. A report modified in the last 2 minutes is skipped — it may still be flushing, and evaluating it mid-write would raise a false `SHORT-OUTPUT`.

Deployed as Windows Scheduled Task `Hermes-CronOutput-Watchdog` (every 30 min at `:11/:41` — deliberately distinct from the `:07/:37` used by the review / MCP / status-collector watchdogs, and from the cluster-tour watchdog), via hidden VBS launcher `C:\ProgramData\claude-hidden-launchers\Hermes-CronOutput-Watchdog.vbs`. Registration did **not** need elevation (`InteractiveToken` / `Limited`).

Deployment is reproducible from the repo: `hermes-cron-output-watchdog-task.xml` is a **template** (not registerable as-is — Task Scheduler rejects an empty `<UserId>`, and the machine's user SID is an identifier that does not belong in a public fork, so it carries a `__USER_SID__` token), and `register-cron-output-watchdog.ps1` resolves the current user's SID, owns the schedule, writes the launcher if missing, and **dry-runs by default** (`-Apply` to register).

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
