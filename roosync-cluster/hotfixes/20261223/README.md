# 2026-12-23 — Gateway freeze loop: root cause and hotfix (seat ai-01)

**Trigger:** the user pasted their Telegram stream twice (18:24Z and ~20:00Z), the second time with
"Bon ça ne va pas je ne suis pas content de votre capacité à diagnostiquer et réparer".

## Symptom

Between 17:38Z and 18:43Z the gateway froze three times (watchdog `exit 75`), Telegram was down
~51 min out of 65, zero Hermes reviews after 15:31:14Z with 107 open PRs. Same signature on
22/12 at 12:22Z and 14:22Z. A fourth freeze at 19:25:54Z. No Docker restart, no OOM (rss ~450 MB
of 8 g).

## Measured root cause

`state.db` sits on the Windows host bind mount (9p/virtiofs) → the store forces
`journal_mode=delete` → **reads and writes share one exclusive lock**
(`persistence/sqlite/_holder.py::_read_ctx`, `with self._lock:` line ~687).

Two unbounded scans took that lock repeatedly:

1. `list_meta_prefix` used `SELECT key, value FROM state_meta WHERE key LIKE ? ESCAPE '\'`
   → `SCAN state_meta`: **18 922 rows / 66.8 MB of values** (17 641 `gateway.admission.result.v1.*`
   = 49.6 MB, 1 281 `gateway.local_policy.v1:*` = 15.7 MB), called every **5 s** by the heartbeat
   poller (`hermes_cli/heartbeat.py` `POLL_SECONDS = 5.0`, started unconditionally at
   `gateway/run_startup.py:1529`).
2. `tools/results.py::cleanup_spillover_cache` (hourly housekeeping) →
   `spillover_reference_rows` iterates **every message's content** (1.3 GB) under the same lock
   (seen in the 17:40Z dump). Live archive set: 708 `cache/spillover` + 14 938 `cache/pruned`,
   most of them older than the retention window.

The asyncio loop itself does synchronous reads (`session_cron.observe → sessions.get →
_read_one → _read_ctx`), so it blocks on the lock like a writer → 3 missed liveness probes →
exit 75 → slow relaunch (data migrations lease 499–567 s, platform plugin timeouts) → all missed
cron jobs fire at once → contention → next freeze.

## Hotfix applied (container only, not committed)

Files under `/opt/hermes`, originals and patched copies saved on the persistent volume in
`/opt/data/hotfix-backup-20261223/`:

| file | sha256 original | sha256 patched |
|---|---|---|
| `persistence/sqlite/_holder.py` | `b289c69a3448f7e2e1e470b4740cbc9b5a35cf12cc1407b459aeee5dce5aad4f` | `09762f1780ef5370…` |
| `tools/results.py` | `a7a518701abaf521c5fe87f3668b6deb41950e58d2aba7db3148e647effab900` | `b52156e7bf8ae417…` |
| `cron/github_review_guard.py` | `bec0d4a197f476853f28e88cac8b2d849749812eda01618698e131c2f905fef3` | `83db8dba71703b1d26378802109f724a86713ee109f97acd3c8fd55dc399f74f` |

1. `list_meta_prefix` reads a literal prefix as a primary-key **range**
   (`key >= prefix AND key < upper`, upper = last char + 1) →
   `SEARCH state_meta USING INDEX sqlite_autoindex_state_meta_1`.
   Tests: 5 real prefixes on the Q17 copy return identical rows; `heartbeat:` 0.0002 s vs 0.088 s.
   Difference: the range is case-sensitive where LIKE folded ASCII case — no such key exists here.
2. `cleanup_spillover_cache` returns 0 without opening the store and **deletes nothing**.
   Archives are still reclaimed with their owning session (SessionDB delete/prune).
   *Rejected on the way:* deleting by mtime alone is wrong — retention is last-activity based, and
   a session from 2026-10-23 was still active today, so expired files can still be referenced.
3. `cron/github_review_guard.py` — the pre-POST duplicate guard counted **any** review on the head
   SHA, so another fleet account's review silenced the lane. Measured 2026-12-23: the lane
   `myia-ai-01:CoursIA` reviews under the GitHub account `myia-ai-01` (a User account created
   2026-04-17), its reviews at 20:43:58Z (#34140) and 21:06:49Z (#34171) made the bot skip both
   PRs — 0 Hermes review in 6.2 h (last 15:31:14Z) while the review-watchdog correctly alarmed.
   The guard now blocks only a **fleet** review: a body carrying `[Hermes` / `[NanoClaw`, or a
   review under the lane's own login (`$EXPECTED`). This matches the lane's written rule
   ("poster seulement si aucune review [Hermes]/[NanoClaw] sur la SHA de tete courant",
   `roosync-cluster/prompts/hermes-pr-review.prompt.md`) — the code was stricter than the rule.
   Verified on live data with `gh api --jq`: #34140 1 → 0 (no longer blocked), #34171 1 → 0,
   #34045 (real Hermes reviews) still 2 → still blocked. The POST runs in its own
   `python3 -c` process, so the patched module is picked up without restarting the gateway.

## Restart mechanics (documentation correction)

- `main-hermes` is `sleep infinity` (no-op); the real service is
  **`/run/hermes-service/gateway-default`**, its pid is in `cron/ticker_heartbeat`.
- **SIGUSR1 = "restart when idle" with no timeout** (warns after 1800 s): it never interrupts a
  turn, so with a 50-min cron turn running it does not restart anything. Use
  **`docker exec hermes /command/s6-svc -t /run/hermes-service/gateway-default`** (SIGTERM,
  30 s drain, marks in-flight cron interrupted, s6 relaunches). Service log:
  `/opt/data/logs/gateways/default/current`.

## Early results after the 20:36:43Z relaunch

- Telegram connected at 20:38:57Z (2 min 14 s), versus up to 20 min in earlier restarts.
- 8 lock warnings during boot (20:36:43→20:37:10, data migrations), **none after**.
- No freeze, ticker advancing, inbox-poll completed in 2 min 51 s.

## Still open

- Purge of the 17 641 `gateway.admission.result.v1.*` rows (upstream leak, not understood).
- The other two `state_meta` LIKE scans: `_local.py:176` (local session sweep),
  `_runtime_ends.py:139` (stored closes), plus `housekeeping/_retirement.py` GLOB scans.
- Provider-side 429 ("Usage limit reached for 5 hour", reset 19:53:47Z) and 529 GLM overload —
  a separate axis; the bot's "add a fallback provider" advice was wrong for the lock failures but
  this axis is real.
- Hotfix persistence: rebuilding the container loses it → restore script + PR.
