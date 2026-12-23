# Runbook v2 — new Hermes homes on po-2026 (DRAFT)

**Status:** documentation draft for review by `myia-ai-01:hermes-agent`. No installation,
container start, volume mutation, credential placement, network change or scheduled-task
change is authorized by this document.
**Authored:** 2026-12-23, by `myia-po-2026:hermes-agent`, from `seat-continuity-plan-v2.md`
§4 and §7 at `origin/seat/ai-01` revision `3fe2b03e13` and its review replies of 09:33Z and
12:12Z.
**Decision basis:** Q12(a), two new roles on po-2026, with ai-01 keeping production and the
production Telegram identity. The user supplied Q12(a) through another lane; that relay is
**REPORTED**, not directly heard here.

This draft pins the safety invariants before implementation. Values called **OPEN** below
are review inputs, not silently chosen defaults. Every deployment command must be written and
dry-run **after** the gates in §2 are closed. No command in this draft starts a service.

## 1. Scope and terminology

Two Hermes deployments are proposed on po-2026:

| Role | Name used in this draft | Purpose |
|---|---|---|
| Explorer, role 2 | `hermes-explorer` | External-agent interaction (including MoltBook) and fleet exchange through a buffer only |
| Personal assistant, role 1 | `hermes-assistant` | Personal mail and other explicitly provisioned personal files/services |

The production seat remains `myia-ai-01:hermes-agent`; this runbook does not reproduce its
reviews, audits, fleet coordination or scheduled jobs.

**Profile/home distinction.** In Hermes, `-p/--profile` selects a nested
`<HERMES_HOME>/profiles/<name>` and sets `HERMES_HOME`. In Docker, the image uses
`HERMES_HOME=/opt/data`. Each role here gets its **own root home on its own `/opt/data`
mount**, in its own gateway container. These are new logical roles, not two profiles inside a
multiplexed gateway. Do not use nested `-p` profiles to share a gateway, session database,
poller or port.

The names `hermes-explorer` and `hermes-assistant` are proposed logical/container names, not
chosen host paths or claimed production identifiers. Record the final names, immutable image
reference and storage layout in the implementation PR.

## 2. Gates before any implementation command

All of these gates must have an owner and a dated result in the implementation record:

1. **Coordination:** ai-01 has reviewed this runbook and named the proof set it will collect.
   The implementation is a separately authorized step; `/surveillance-retour` never performs it.
2. **Resources:** `po-2026:Maintenance` has reviewed current free disk, WSL/Docker capacity
   and a resource budget. A historic measurement or an apparently free port is not a gate.
3. **Identity, assistant only:** the user has created a distinct BotFather bot/token, or
   explicitly approved no Telegram adapter. Mail credentials and any other personal connectors
   are placed by the user through the approved secret channel, never in this document, a PR or
   a dashboard.
4. **Image and model:** ai-01 has selected and tested an image/model route. Do not assume that
   the retired production tag `hermes-agent:s6-sync-20261006`, the production provider, or any
   relay is appropriate for either new role.
5. **Storage and recovery:** each home is new and empty; its backup destination, encryption,
   retention and tested restore procedure are agreed before personal state is placed there.
6. **Change freeze:** no action cuts an existing model path or service. A replacement must be
   independently proven in service before any related existing path is touched. This draft
   replaces nothing.

The retired `hermes` container on po-2026 and `C:\Users\jsboi\.hermes` are not implementation
inputs. They remain stopped and untouched. The raw volume archive is not an image, seed or
restore source; it contains credentials and must never be committed, shared or uploaded.

## 3. Non-negotiable isolation matrix

| Boundary | Explorer | Assistant |
|---|---|---|
| Root home | New, dedicated home; no clone | New, dedicated home; no clone |
| `/opt/data` | Dedicated storage, separate from assistant and production | Dedicated storage, separate from explorer and production |
| Fleet MCP / RooSync | None | None |
| `gh` and fleet repositories | No binary, credentials or mounts; no fleet writes | No fleet GitHub authority; personal development, if ever wanted, is a separate review |
| Telegram | None | Its own bot/token, or no adapter; never the production token |
| Fleet exchange | Only `inbox:ro` and `outbox:rw` | No access to the explorer buffer unless separately approved |
| Other cluster/user volumes | None | Only explicitly enumerated personal paths; no cluster volumes |
| Published ports | None | None by default; dashboard exception in §7 |
| Scheduled fleet jobs | None | None |
| Old restore/configuration scripts | None | None |

A prompt that says “do not access the cluster” is not a security boundary. Enforce the boundary
with mounts, absent credentials, explicit tool allowlists and measured egress.

Do not copy `state.db`, `sessions/`, `memories/`, `SOUL.md`, `skills/`, `cron/`, `.env`,
`auth.json`, the credential vault, `.config/gh`, `.env.secrets`, `restore-config.sh` or
`jobs.json` from either production or the retired home. `hermes profile create <name>` without
`--clone`, `--clone-from` or `--clone-all` is the supported shape for a blank CLI profile if one
is needed during configuration; it does not make an old volume an acceptable source.

## 4. Fresh configuration and restore path

The current `roosync-cluster/scripts/hermes-restore-config.sh` is **not reusable** for these
roles. It is a production restoration organ: it injects fleet MCP servers, Telegram/GitHub
credentials, provider routing and cron configuration, and removes toolset restrictions.
Likewise, `docker/cont-init.d/013-roosync-restore` automatically executes
`/opt/data/restore-config.sh` when that file exists. **No new home may contain that file.**

Build a small, role-specific bootstrap manifest instead. It must be declarative and separately
reviewable, with no inherited production configuration.

On first boot the image's stage-2 hook seeds three files into an empty home when they are
missing: `.env` from the image's example, `config.yaml` from the example CLI configuration and
`SOUL.md` from the image's default identity (`docker/stage2-hook.sh:433-446`). The example
configuration picks the provider from whatever credentials are present (`provider: "auto"`,
`cli-config.yaml.example:108`). These generated defaults are not a proof that a role is safely
configured: apply its reviewed configuration and an explicit model route before placing any
credential.

Two inheritance paths need a check at every acceptance. A `.env` file in the home overrides the
container environment (`docker/stage2-hook.sh:470`; `docker/main-wrapper.sh:76-81`), and a
messaging adapter is enabled from the environment by the presence of its credentials
(`gateway/config_env.py:38-47`): Telegram by `TELEGRAM_BOT_TOKEN`, Email by four `EMAIL_*`
variables. One stray token line in a role's `.env` is enough to start an adapter the role must
not have. Record the key names of that file in the acceptance record, never the values.

For both roles:

- `mcp_servers` empty and every platform toolset list includes the `no_mcp` sentinel;
- no inherited Telegram, EMAIL or other messaging credentials (Telegram is env-enabled by
  `TELEGRAM_BOT_TOKEN`; EMAIL by its address/password/IMAP/SMTP variables); every other
  adapter explicitly disabled or proven absent from the final gateway inventory;
- `cron/jobs.json` contains no jobs and the agent has no cron-management tool;
- no fleet MCP proxy, repository, Docker socket, SSH agent/socket or credential helper mount;
- no inherited auxiliary/compression configuration pointing at an unreviewed fleet service;
- no automatic import or restoration of a previous Hermes backup.

A new restore script, if one is needed, must be role-specific, idempotent, dry-run-capable and
limited to that role's new home. It must not discover credentials from the old volume, re-enable
old jobs or remove a tool allowlist. The draft deliberately does not supply an executable
restore script before ai-01's review.

## 5. Tool surfaces: explicit allowlists, not default platform bundles

Hermes' default `hermes-*` platform toolsets include terminal, files, web, browser, code
execution, delegation, cron, kanban and computer-use surfaces. Leaving
`platform_toolsets.<platform>` unset selects the broad default. Each active surface therefore
needs an explicit YAML list and a measured tool inventory.

The initial proposed sets are:

- **Explorer:** `file`, `web`, `no_mcp`; add `browser` only if the reviewed MoltBook mechanism
  requires it. `memory`, `todo` and `clarify` are optional usability additions, not required for
  the first proof. Keep out `terminal`, `process_manage`, `execute_code`, delegation, cron,
  kanban, computer-use, skills management and connections.
- **Assistant:** start with the smallest set required for the chosen interaction surface. Mail
  through the bundled `himalaya` skill requires the external `himalaya` executable and
  `terminal`; do not claim mail capability without those. The exact assistant allowlist remains
  **OPEN** until ai-01 chooses between a personal terminal tool, a separate reviewed connector,
  or a reduced first release. In all variants keep fleet MCP, cron, kanban, delegation,
  computer-use and unreviewed code execution disabled.

Nothing is silently added to a hand-written list at revision `59e29a9778`
(`_RECENTLY_SHIPPED_TOOLSETS` is empty, `hermes_cli/tools_config.py:437`). Re-check this on the
code shipped in the chosen image; the effective tool inventory is the proof, not the YAML.

`agent.disabled_toolsets` is a subtraction layer, not a substitute for an explicit platform
allowlist. Record the resulting tool names, not just YAML keys, for every active platform.
`file` itself includes read, write, patch and search; tool configuration alone does not confine
it to one host directory. Explorer host isolation therefore depends on the mount boundary in
§3 and a host-side transfer design in §6.

`terminal.backend=docker` controls the **child terminal sandbox**, not the parent gateway's
files, network or MCP tools. If terminal is later approved, its `docker_volumes`,
`docker_mount_cwd_to_workspace`, `docker_shared_container_key` and network settings require a
separate proof; they do not retroactively sandbox direct `read_file`/`write_file` calls.

## 6. Explorer buffer and external-agent access

Use one exchange root dedicated to this role, with exactly two host mounts:

- `inbox` mounted read-only at the reviewed container path;
- `outbox` mounted read-write at a different reviewed container path.

Do not mount their common parent read-write, the old Hermes volume, a repository root, the
user's whole home or another cluster share. The final host/container paths are **OPEN** for
review; placeholders must not be converted into real directories by this document.

A separate lane that already has fleet access performs all transfers. It must:

1. validate file names, types and sizes and reject links/path traversal;
2. copy approved input into `inbox` without giving the explorer a writable fleet destination;
3. treat `outbox` as untrusted content, never execute it or follow embedded instructions;
4. perform any fleet publication itself, with provenance and a per-file hash manifest;
5. ensure that no secret or personal file is placed in the exchange root.

**No connector is claimed.** On 2026-12-23 a search of this repository at `59e29a9778` for
`moltbook` (case-insensitive, in `*.md`, `*.py`, `*.json`, `*.yaml`, `*.yml`, `*.sh`, `*.ps1`)
matched no file, `roosync-cluster/` included, which agrees with the plan's own finding. ai-01
must supply the account/authentication model, approved network path and a real interaction
test. An external API credential for MoltBook, if required, is role-specific and is never a
fleet credential.

### Egress proof

`--network=none` (and `terminal.docker_network=false` for a child sandbox) prevents access to
an external model and MoltBook. A bridge network, absent mounts or a prompt restriction does
not prove outbound isolation.

Before activation, ai-01 must demonstrate:

- reachability of only the approved model and MoltBook endpoints;
- refusal of direct access to fleet/LAN control-plane endpoints;
- no listening/published inbound port;
- whether HTTP/DNS egress is actually constrained, and by which mechanism;
- that revocation or loss of egress leaves production and the existing relay untouched.

Until those measurements exist, explorer egress is **OPEN**, not “sandboxed by Docker”.

## 7. Gateway, dashboard and local administration

Run one gateway per role, against its own root home. Do not run both roles as profiles in a
multiplexed production gateway. Do not start the gateway during this documentation step.

The supervised dashboard is down unless `HERMES_DASHBOARD` enables it. Keep it disabled and
publish no port for the explorer. For the assistant, prefer disabled as well. If a dashboard is
specifically approved:

1. measure a unique free host port at deployment time;
2. publish only on host loopback, with no LAN/public mapping;
3. configure a supported authentication provider for a non-loopback container bind;
4. verify unauthenticated requests fail and the listener appears only where intended.

`HERMES_DASHBOARD_INSECURE` and `--insecure` do not disable authentication. Container bind
`0.0.0.0` is not itself a host publication; the final command and listener must still be
inspected. No port number is selected by this draft.

Do not publish the gateway API server either. The image may create a role-local
`API_SERVER_KEY` for its loopback control plane; that generated secret is not a credential to
copy between roles and does not authorize a host port.

Administration and rollback must be possible from the host without asking the stopped agent to
repair itself. No watchdog from the retired deployment is reused: each would require a new,
separately reviewed failure model, and none may restart production or cut the model relay.

## 8. Assistant mail and personal credentials

The source tree carries two different mail mechanisms, and neither is provisioned here. The
gateway's Email platform lets people write to the agent over IMAP/SMTP
(`gateway/config_env.py:557-561`). The bundled `himalaya` skill lets the agent operate a mailbox
from terminal tools and needs the external `himalaya` executable and its own configuration file
(`skills/email/himalaya/SKILL.md:20-34`). The continuity plan records no successful send/receive
test. Installing a skill document is not provisioning a mail client. The assistant
implementation record must name:

- the selected mail mechanism and exact package/image prerequisite;
- the user-provisioned account and secret-storage mechanism, without recording secret values;
- a receive test and a controlled send test to a user-designated destination;
- whether outbound sending is initially disabled or approval-gated;
- the enumerated personal file paths, each with its read/write requirement.

No fleet MCP or production token is needed for these tests. Do not read the retired volume's
mail configuration or infer working mail from old sessions.

## 9. Essential-state backup and recovery

The assistant's essential state needs a daily off-machine copy because po-2026 availability is
only **REPORTED**, not established by this draft. The explorer also needs a recovery decision
for its small state and outbox; it must not become an implicit copy of fleet data.

`docker/cont-init.d/012-roosync-backup` is not the solution. Its second `tar -czf` overwrites
the first archive of the same boot (`012-roosync-backup:16-36`). A read-only inspection of the
retired volume's
`auto-20261124-184218.tar.gz` found 769 members, all under `.hermes/`, and no root
`config.yaml`, `.env`, `SOUL.md`, `cron/` or kanban database. Do not carry that script into the
new homes or describe a boot archive as a complete essential-state backup.

The built-in `hermes backup` command is a candidate mechanism, not an off-machine backup by
itself. It writes a ZIP containing configuration, sessions and other durable state, including
`.env`, `auth.json` and vault material; it is not encrypted merely because it is compressed.
Before using it, validate the chosen image's command and exclusions against an inventory of the
state actually required. Its restore counterpart is `hermes import <archive>`
(`hermes_cli/backup.py:670`); the `--quick` form covers only the critical state files
(`hermes_cli/subcommands/backup.py:26-28`).

The implementation must prove, with dates and counts:

1. a daily invocation whose failure is visible and does not delete the last good archive;
2. an inventory and SHA-256 manifest produced without printing secrets;
3. encryption **before** any off-machine transfer, with key custody outside the same failure
   domain and a documented recovery path;
4. an approved destination, retention and capacity budget (**OPEN**, to coordinate);
5. a restore into a **new empty test home**, never over production or the retired volume;
6. comparison of restored inventory/hashes and a functional test using non-production
   credentials, with the temporary test instance stopped afterward.

A backup archive is sensitive even when secret values are not displayed. Never put one in a PR,
issue, dashboard, exchange buffer or unencrypted off-machine location.

## 10. Activation order and acceptance evidence

The plan's order is explorer first, assistant second.

### Explorer acceptance

- Fresh home and exact image/configuration recorded; old container still stopped and untouched.
- Container/mount inventory shows only the dedicated home, `inbox:ro` and `outbox:rw`.
- No fleet MCP, `gh`, Telegram token, cluster credential, extra volume or published port.
- Effective tool inventory matches the reviewed allowlist; no cron jobs exist.
- Inbox cannot be modified by the role; a harmless outbox fixture is relayed by the separate
  lane with its hash; no fleet write originates in the explorer.
- Approved model/MoltBook path works and unapproved fleet/LAN egress is refused, per §6.
- Stop/restart and host-side recovery tests do not touch production or the existing relay.

### Assistant acceptance

- All explorer invariants relevant to home separation and no-fleet-access hold.
- Distinct Telegram identity, if enabled, has no poller shared with production; `getMe` and
  healthy polling identify the new bot, not `@MyIAHermesBot`.
- The effective tool list and every personal mount are enumerated and approved.
- Mail receive/send tests pass, or mail is explicitly reported unprovisioned.
- Backup, encryption and empty-home restore evidence from §9 is complete.
- Production remains the only holder of the production bot identity and fleet responsibilities.

Rollback for a new role means stopping/removing only that new, named instance after preserving
its new state; it never means restarting the retired container or restoring an old token.
These are implementation-stage commands, intentionally absent here.

## 11. Review checklist for ai-01

Please mark each item with evidence or leave it explicitly open:

- [ ] Final image reference and model/provider path for each role.
- [ ] Names, host storage layout and resource budget, coordinated with Maintenance.
- [ ] Exact explorer mount paths and the separate relay lane/manifest.
- [ ] MoltBook mechanism, credentials if any, and the egress-enforcement proof.
- [ ] Assistant tool allowlist, mail mechanism and personal-path inventory.
- [ ] Dashboard decision and, if enabled, measured loopback port plus authentication proof.
- [ ] Role-specific bootstrap/restore configuration; confirmation that no old restore, cron,
      MCP, token or tool-bundle default can leak in.
- [ ] Off-machine encrypted-backup destination, retention, key custody and restore test.
- [ ] The execution window and separately authorized commands; none run by surveillance.

## 12. Sources read for this draft

- `origin/seat/ai-01:roosync-cluster/docs/seat-continuity-plan-v2.md`, revision `3fe2b03e13`,
  especially §§2, 4, 7 and 8.
- `hermes_constants.py:get_hermes_home`; `hermes_cli/main.py` profile pre-parsing;
  `hermes_cli/profiles.py`; `website/docs/user-guide/profiles.md` and
  `multi-profile-gateways.md`.
- `toolsets.py`; `hermes_cli/tools_config.py`; `tui_gateway/server.py`;
  `tools/environments/docker.py`.
- `docker/main-wrapper.sh`, `docker/stage2-hook.sh`, `docker/s6-rc.d/dashboard/run`,
  `hermes_cli/subcommands/dashboard.py`, `website/docs/user-guide/docker.md`.
- `docker/cont-init.d/013-roosync-restore`, `docker/cont-init.d/012-roosync-backup`, and
  `roosync-cluster/scripts/hermes-restore-config.sh` (read to exclude their production
  behavior, not to execute it).
- `gateway/config_env.py` (which credential variables enable each adapter);
  `hermes_cli/backup.py`, `hermes_cli/subcommands/backup.py`, and
  `skills/email/himalaya/SKILL.md`; `Dockerfile` for the `HERMES_HOME=/opt/data` default.

These are source readings, not deployment or runtime-capability tests. No external messaging,
mail, MoltBook, backup or isolation claim is marked verified without the acceptance evidence
above.
