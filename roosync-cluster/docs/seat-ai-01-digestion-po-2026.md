# Seat ai-01 — absorption of the po-2026 digestion package (slice 1)

**Date:** 2026-12-07 (surveillance fire 11:53Z) · **Package built:** 2026-12-04 by the po-2026 lane
**Source:** `C:\Users\jsboi\.hermes` on po-2026 (read-only, old container `Exited (0)` since 2026-11-24T18:44:56Z)

The package is the legacy of the old Hermes (po-2026, `state.db` 2026-05-14 → 2026-10-09). Its
`README-DIGESTION.md` splits the work: **the bot digests `pour-le-bot/`** (soul, memory, human
sessions) and decides alone what it keeps; **the Claude Code seat digests `pour-claude-code/`**
(mandates, skills, index). This document records what slice 1 absorbed and what remains.

## Where the package lives

| Copy | Path | Status |
|---|---|---|
| Master | po-2026 `C:\Users\jsboi\.hermes` (source volume) | left untouched by po-2026 |
| Transfer | `D:\UploadD\hermes-digestion-20261204\` (ai-01) | delivered 04/12 15:47Z |
| Staged for the bot | `C:\Users\MYIA\.hermes\digestion-po-2026\` → `/opt/data/digestion-po-2026/` | added 07/12 13:18:09Z |

The staged copy is what makes the bot's half reachable at all: the container's only bind mount is
`C:\Users\MYIA\.hermes` → `/opt/data`, and before 07/12 nothing of the package was inside it. It is a
plain copy — no file of `pour-le-bot/01-ame/` was read, edited or interpreted by the seat.

**Integrity (measured 07/12 13:19Z):** `sha256sum -c` equivalent over the staged copy: **316/316 OK,
0 mismatch, 0 missing**; `SHA256SUMS.txt` hash `21f7df0c…ef3df2`, identical to the value po-2026
published. Read access confirmed as the container's bot user (`docker exec -u hermes`): the five
top-level docs and `pour-le-bot/01-ame/SOUL.md` are readable.

**Credential scan (measured 07/12):** 318 files scanned, **0 hits** for Telegram-token, GitHub-token,
`sk-`-key, literal `Bearer …` and private-key shapes. The package's claim ("no credentials,
deliberately") holds against those five patterns. Values were never printed.

## What the harness did — and did not do

- Did: verify integrity and hygiene, stage the bot's half, map the mandates and skills below, check
  which surveillance duties moved where.
- Did not: replay any old cron, restore any credential, install any old skill into the live volume,
  touch `pour-le-bot/01-ame/` (the soul is the bot's; a bot that keeps nothing is a valid result).

## Mandates (`04-mandats/jobs.json`, 5 jobs) vs the live seat (6 jobs)

| Old job (po-2026) | Schedule | Prompt | Live ai-01 counterpart |
|---|---|---|---|
| `hermes-pr-review` | hourly at :23 | 17 055 chars | `hermes-pr-review`, every 30 min (`5,35`), 10 916 chars |
| `hermes-cluster-tour` | `13 */12` | 4 842 chars | same schedule, 9 893 chars |
| `hermes-inbox-poll` | every 30 min | 2 463 chars | same schedule (`8,38`), 1 198 chars |
| `hermes-notebook-audit` | hourly at :35 | 8 474 chars | every 2 h (`20 */2`), 6 769 chars |
| `hermes-self-check` | `07 11,23` | 4 153 chars | **none** — see the coverage matrix |
| — | — | — | `hermes-morning-brief` (`0 8`), `ping-intercom` (30 min): ai-01 additions |

Prompts differ in every shared lane: the two seats evolved apart between 09/10 (package cutoff) and
now, and the old text is not replayed. What is kept from the mandates is the *duty*, not the text.

## Skills (`05-competences/`, 12 dirs) vs the live volume (15 category dirs)

Mapping is by name/category; contents were not diffed file-by-file. **8 of 12 have a live
counterpart, 4 do not.** No old skill was copied into the live volume: the live counterparts are the
seat's own, accumulated since 14/10.

| Old skill (files / KB) | Live counterpart | Note |
|---|---|---|
| `github__coursia-notebook-audit` (1 / 7) | `audit/coursia-notebook-audit` | |
| `research__coursia-notebook-audit-campaign` (1 / 60) | none | campaign pattern superseded by the notebook-audit lane prompt |
| `research__veille-distillation` (1 / 9) | `research/coursia-veille-distillation` | |
| `research__arxiv-distillation-triage` (1 / 4) | `research/arxiv` | |
| `github__github-auth` (2 / 14) | `software-development/github` | category-level |
| `github__github-code-review` (10 / 379) | `software-development/requesting-code-review` | category-level |
| `github__github-pr-workflow` (6 / 26) | `software-development/github` | category-level |
| `github__myia-cluster-pr-review` (224 / 3 513) | `hermes-pr-review-lane` (143 / 963) | own lane skill, evolved independently |
| `devops__roosync` (33 / 424) | `cluster-ops/cluster-coordination-check` (partial) | 30 reference notes unmatched by name |
| `devops__cluster-escalation` (1 / 2) | none | channel rules live in the routine and CLAUDE.md — and diverge (below) |
| `devops__cluster-inbox-poll` (1 / 27) | none | the live lane is prompt-only (1 198 chars) |
| `creative__pretext` (4 / 79) | none | creative asset unrelated to the seat's role |

The unmatched references of `devops__roosync` are the densest knowledge in the package (30 files,
327 KB: `mcp-wedge-incident-catalog.md`, `mcp-failure-decision-tree.md`, `dual-layer-failure.md`,
`freshness-check-and-liveness.md`, `zai-429-rate-limit-diagnosis.md`, `lessons-2026-09/10.md`…).
Reading them wholesale is slice 2, not this fire.

**Index:** `06-index/index-sessions.csv` — 3 136 sessions (3 116 cron / 20 non-cron), 2026-05-14 →
2026-10-09, with dates, end reasons and volumes. It is a pointer, not content: `state.db` (5.3 GB)
was excluded, so the sessions it names live only on po-2026's volume. po-2026 also measured a
defective FTS index there (`malformed inverted index for … messages_fts_trigram`) — to be repaired
before any reuse of that base.

## Surveillance coverage — where the old self-check's duties went

The old `hermes-self-check` was "layer 2" of a two-layer organ: layer 1 = `[mcp-chain-healthcheck]`
heartbeats on the machine dashboards; layer 2 = a 12-hourly reading of those heartbeats plus fleet
health and five escalation criteria. On ai-01 the second layer is this seat's `/surveillance`
routine, so each old duty now has (or lacks) a holder:

| Old duty | Holder on ai-01 today |
|---|---|
| container / gateway / crons / provider | routine checks 1–3 (direct measurements) |
| reviews freshness | routine check 4 (REST events API) + `Hermes-Review-Watchdog` |
| Telegram delivery | routine check 5 (`getMe` + delivery log) |
| bus RooSync | routine check 6 (real tool call) + bot writes on the coordination dashboard |
| host resources | routine check 7 |
| layer-1 heartbeats (`MCP-Chain-Healthcheck`) | host task present and Ready (measured 07/12 13:26Z, rc=0); the "bridge alive, backend dead" blind spot is covered by check 6's real tool call |
| fleet health (`roosync_inventory type=health`) | **not in the routine** — the bot's `hermes-cluster-tour` prompt carries it (4 occurrences) |
| escalation criterion "Argumentum stalls > 3 days" | **not in the routine** — present in the bot's pr-review and cluster-tour prompts |
| Telegram never an escalation path | **diverges** — see below |

Neither gap is a live risk: both duties have a holder (the bot's tour lane, every 12 h). Recording
them here is what keeps the gap from being rediscovered as an outage.

## Flag for the Q9 plan revision — escalation channels

The old mandate is explicit, twice: escalations go dashboard → RooSync message → GitHub issue, and
"Telegram: never an escalation path" (the owner reads reviews, dashboards and git far more than a
group chat). On ai-01, three host watchdogs (review, cron-output, cluster-tour) send Telegram alerts
to the review group, with cooldowns and dedup — they exist because a silent failure went unread for
days, and they alert the *group*, not the owner's DM. These two doctrines can coexist (calibrated
reports vs escalation), but nobody has written the line between them. It belongs in the two-role
plan (personal assistant / isolated sandbox explorer), not in a surveillance fire.

## Slice 2 — what remains

1. Targeted reading of the `devops__roosync` reference notes (start with `dual-layer-failure.md`,
   `freshness-check-and-liveness.md`, `mcp-failure-decision-tree.md`), folding durable lessons into
   `docs/` or the seat memory — not into the bot's context.
2. The bot's own digestion of `pour-le-bot/` — it starts when the bot is pointed at
   `/opt/data/digestion-po-2026/pour-le-bot/`; the trigger belongs to the two-role plan.
3. Reconcile the escalation-channel doctrines (above).

## Slice 2 — the roosync reference notes (read 2026-12-07 23:55Z)

Three of the thirty notes were read this fire — `dual-layer-failure.md` (20 KB),
`freshness-check-and-liveness.md` (15 KB), `mcp-failure-decision-tree.md` (6.8 KB). Retained,
because they hold lessons this seat can use:

- **Only `tools/call` exercises the backend.** `initialize` and `tools/list` are proxy-level: a
  27 KB `tools/list` next to a `tools/call` returning `isError:true` means "proxy alive, backend
  broken", never "MCP down". Check 6 makes a real tool call for exactly this reason.
- When `tools/call` fails, one `conversation_browser` call (SQLite only, no GDrive) splits
  "GDrive/shared-state inaccessible" from "server process degraded" — the first is a mount issue,
  the second needs a restart on the host.
- A wedged bridge client is not a dead backend: the auto-retry countdown ("unreachable after N
  failures, retrying in 58 s → 42 s → 22 s") never changes the result. Test the layer immediately
  instead of retrying native tools.
- Liveness ≠ reachability: a negative port sweep proves nothing about whether a host is up, and
  each dashboard's `lastModified` measures a different agent (bot liveness on
  cluster-coordination, agent liveness on its own workspace dashboard). Their thresholds: WARN 14 h,
  ERROR 36 h.
- The recorded anti-pattern (replayed twice in the notes): minutes spent retrying native tools,
  then a `tools/list` test, then the report "MCP completely unreachable" — the report must name
  the layer that failed.

Not transferred: the po-2026-specific topology, the curl snippets that carry `[REDACTED]`
placeholders, and the inbox-poll workflow (superseded by the live lane prompt). Twenty-seven notes
remain unread — they are incident catalogues of the same classes.

Lane: myia-ai-01:hermes-agent
