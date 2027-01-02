#!/bin/bash
# Hermes post-rebuild config restore
# Usage: docker exec hermes bash /opt/data/restore-config.sh
# Or from host: ./roosync-cluster/scripts/hermes-restore-config.sh
#
# Secrets are NEVER hardcoded here. They come from:
#   1. /opt/data/.env.secrets (if present — copy from host .env.secrets before running)
#   2. Environment variables (Docker -e flags)

set -e
DATA="/opt/data"
SECRETS_FILE="$DATA/.env.secrets"

echo "Restoring Hermes deployment config..."

# 0. Load secrets from file if present, otherwise use env vars
if [ -f "$SECRETS_FILE" ]; then
    echo "  -> Loading secrets from $SECRETS_FILE"
    set -a
    source "$SECRETS_FILE"
    set +a
else
    echo "  -> No .env.secrets file, using environment variables"
fi

# 1. Overwrite model config — claudish proxy route (Phase 2 v3 restored 2026-08-07)
# Routes via the claudish hub (po-2025, 192.168.0.50:3000 since 2026-09-05 — NOT
# po-2023/.46): claude-sonnet-4-6 is a sonnet role name, served as glm-5.3 on 2026-10-14.
# Auth via x-proxy-key (mandatory since claudish auth hardening 2026-07-10) carried
# in ANTHROPIC_CUSTOM_HEADERS. This is the prescribed fix from claudish (msg
# msg-20260807T185007-xvk0jc) after the z.ai-native fallback was rejected by user
# as not following claudish's instructions. GLM_API_KEY retained for aux tasks
# (compression, image, browser, web).
# 2026-12-15 (ai-01 seat): HERMES_MAIN_MODEL (non-secret, .env.secrets) switches the main model
# to an EXACT model id carried by the dedicated `hermes-bot` hub key (user decision 15/12:
# "same kind of resources as nanoclaw", relayed by myia-po-2025:claudish) and, ONLY when
# HERMES_FALLBACK_MODEL is set, a fallback_providers chain. The fallback is opt-in since
# 2026-12-16: zai/glm-4.5-air returned HTTP 502 "All 2 providers failed for model
# 'glm-4.5-air'" at the hub, so a 429 on glm-5.3 (retryable on the primary) switched the
# run to a dead model and killed it (3 runs, 15/12 20:07 x2 and 23:47).
# Unset HERMES_MAIN_MODEL -> previous behaviour, so the po-2026 seat is untouched. The value
# is applied in the custom-provider block below (after the sed, which normalises old names).
# 2026-12-23 (ai-01 seat): the fallback is re-enabled on THIS seat with
# HERMES_FALLBACK_MODEL=claude-sonnet-4-6 (measurements: roosync-cluster/docs/SEAT-AI-01.md).
# The hub key 'hermes-bot' allow-lists claude-sonnet-4-6, glm-4.5-air, glm-5.3, local-agent
# (403 on every other catalogue model), and on this seat the zai route IS the hub with the
# SAME key (GLM_BASE_URL == ANTHROPIC_BASE_URL) -> the fallback buys a model swap, not a
# separate quota. glm-4.5-air is not the choice: 2 timeouts at 60 s on the anthropic wire
# (23/12 23:30Z); claude-sonnet-4-6 answered 4/4 in 1.3-2.8 s, served by glm-5.4.
# Verified: `hermes fallback check --live` -> Config ok / Auth ok / Live ok / 5124 ms.
# The mechanism below is unchanged (variable in, chain out); only the value moved.
if [ -n "${HERMES_MAIN_MODEL:-}" ]; then
    echo "  -> Setting model: $HERMES_MAIN_MODEL (exact id on the dedicated hermes-bot key; fallback=${HERMES_FALLBACK_MODEL:-none})"
else
    echo "  -> Setting model: claude-sonnet-4-6 (anthropic wire via claudish -> gc@glm-5.2)"
fi
# Extended regex, optional quotes — robust to upstream stage2-hook format changes.
sed -i -E 's/^  default: "?(anthropic\/claude-opus-4\.6|claude-sonnet-4-6|glm-5\.2|glm-5-turbo)"?$/  default: "claude-sonnet-4-6"/' "$DATA/config.yaml"

# Ensure provider is set to anthropic (built-in profile, transport=anthropic_messages).
# x-proxy-key + ANTHROPIC_BASE_URL (step 4) route the gateway to claudish.
if grep -q '^  provider:' "$DATA/config.yaml"; then
    sed -i -E 's/^  provider: "?(auto|openrouter|anthropic|zai)"?$/  provider: "anthropic"/' "$DATA/config.yaml"
else
    sed -i '/^  default: "claude-sonnet-4-6"/a\  provider: "anthropic"' "$DATA/config.yaml"
fi

# 1c. Set compression threshold for GLM-5.2 1M context.
# Default upstream is 0.5 (= 500k on 1M, compresses too late). We pin to 0.24
# so summarization triggers at ~250k tokens, leaving headroom while letting
# long coordination sessions use most of the 1M window before compacting.
if command -v yq >/dev/null 2>&1; then
    yq -i '.compression.threshold = 0.24' "$DATA/config.yaml"
else
    sed -i 's/^  threshold: 0.5/  threshold: 0.24/' "$DATA/config.yaml"
fi
echo "  -> Compression threshold: 0.24 (~250k on 1M context)"

# 1a. api_max_retries: 3 -> 7 (backoff crest-riding, NOT max-absorb).
# z.ai HTTP 429 code 1305 "service overloaded" = sustained crest (40-44/h
# nocturne). Existing jittered_backoff (base 2s, cap 60s) is correct but
# with 5 retries abandons after ~62s BEFORE reaching the cap -> run dies,
# coordinator blind 2h. 7 lets retries reach the 60s cap (attempts 6-7 wait
# ~60-90s, matching the ~82s inter-429 gap) = genuine back-off that rides
# the crest. NOT hammering: later retries SPACE OUT (60s) not quick-fire.
# Model downgrade rejected (glm-5.1 superseded by 5.2).
if command -v yq >/dev/null 2>&1; then
    yq -i '.agent.api_max_retries = 7' "$DATA/config.yaml"
else
    sed -i 's/^  api_max_retries: [0-9][0-9]*/  api_max_retries: 7/' "$DATA/config.yaml"
fi
echo "  -> api_max_retries: 7 (reach 60s backoff cap, ride overload crests)"


# 1d. Patch jittered_backoff call site for HTTP 429 (conversation_loop.py:3439).
# 2026-06-25: z.ai hardened concurrent access quota. Upstream default
# base_delay=2.0s, max_delay=60.0s is too tight — each Hermes request retries
# too fast under saturation, adding concurrent pressure on the very pool that
# is overloaded. Patched to base_delay=5.0s, max_delay=120.0s — aligns with
# the in-code _retry_after cap (120s) and the invalid-response site at :1357
# which already uses 5.0/120.0. Combined with api_max_retries=7 (step 1a):
# retries now 5->10->20->40->80->120->120s ~= 6.5 min total back-off, well
# below the 30 min cron gateway_timeout. Idempotent: skips if already patched.
echo "  -> Checking conversation_loop.py backoff tuning (line 3439)"
CONV_LOOP="/opt/hermes/agent/conversation_loop.py"
if [ -f "$CONV_LOOP" ]; then
    if grep -q 'jittered_backoff(retry_count, base_delay=2\.0, max_delay=60\.0)' "$CONV_LOOP"; then
        sed -i 's|jittered_backoff(retry_count, base_delay=2\.0, max_delay=60\.0)|jittered_backoff(retry_count, base_delay=5.0, max_delay=120.0)|g' "$CONV_LOOP"
        find /opt/hermes/agent/__pycache__/ -name "conversation_loop*" -delete 2>/dev/null || true
        echo "  -> backoff patched: base 2.0->5.0s, max 60->120s (429 path) + .pyc cleared"
    else
        echo "  -> backoff already tuned to 5.0/120.0 (no-op)"
    fi
fi

# 1b. CRITICAL: Remove DUPLICATE provider: "auto" that upstream expansion adds
echo "  -> Checking for duplicate provider: auto..."
grep -n '^ *provider: "auto"' "$DATA/config.yaml" | while read line; do
    linenum=$(echo "$line" | cut -d: -f1)
    sed -i "${linenum}s|^ *provider: \"auto\"|  # provider: \"auto\"  # REMOVED: duplicate overrides zai|" "$DATA/config.yaml"
done

# 2. Remove OpenRouter base_url contamination
echo "  -> Checking for OpenRouter base_url contamination..."
if grep -q '^ *base_url: "https://openrouter.ai/api/v1"' "$DATA/config.yaml"; then
    echo "  -> FOUND OpenRouter base_url — commenting out"
    sed -i 's|^ *base_url: "https://openrouter.ai/api/v1"|#  base_url: "https://openrouter.ai/api/v1"  # REMOVED: use zai native|' "$DATA/config.yaml"
fi

# 3. Replace/add RooSync deployment section
# Remove ALL RooSync sections (from previous runs) and original upstream sections
# that we override, to prevent YAML duplicate key errors.
echo "  -> Removing old RooSync and upstream sections..."
LINE=$(grep -n '# --- RooSync deployment config' "$DATA/config.yaml" | head -1 | cut -d: -f1)
if [ -n "$LINE" ]; then
    head -n $((LINE - 1)) "$DATA/config.yaml" > /tmp/config_strip.yaml
    mv /tmp/config_strip.yaml "$DATA/config.yaml"
fi
# Remove original auxiliary: section (upstream) — we replace it
LINE=$(grep -n '^auxiliary:' "$DATA/config.yaml" | head -1 | cut -d: -f1)
if [ -n "$LINE" ]; then
    head -n $((LINE - 1)) "$DATA/config.yaml" > /tmp/config_aux.yaml
    mv /tmp/config_aux.yaml "$DATA/config.yaml"
fi
# Remove original stt: section (upstream) — we replace it
LINE=$(grep -n '^stt:' "$DATA/config.yaml" | head -1 | cut -d: -f1)
if [ -n "$LINE" ]; then
    head -n $((LINE - 1)) "$DATA/config.yaml" > /tmp/config_stt.yaml
    mv /tmp/config_stt.yaml "$DATA/config.yaml"
fi
# Remove any approvals: section
LINE=$(grep -n '^approvals:' "$DATA/config.yaml" | tail -1 | cut -d: -f1)
if [ -n "$LINE" ]; then
    head -n $((LINE - 1)) "$DATA/config.yaml" > /tmp/config_appr.yaml
    mv /tmp/config_appr.yaml "$DATA/config.yaml"
fi
# Remove original memory: section (upstream 2026-10 sync ships a top-level
# memory: key BEFORE auxiliary:, which the strip above does not reach) — we
# replace it. Deletes every ^memory: block (key line + indented children +
# blank padding), keeps comments and the next top-level key. A duplicate
# memory: key is not a cosmetic YAML nitpick: the gateway survives it via
# .env fallback, but the cron scheduler HARD-REFUSES every job ("Hermes
# stopped ... formatting error") — full cron outage (incident 2026-10-07,
# 5/5 jobs error, T#159 missed).
echo "  -> Removing upstream memory: section(s)..."
awk '
    /^memory:/ { skip = 1; next }
    skip && /^[^ \t]/ { skip = 0 }
    !skip { print }
' "$DATA/config.yaml" > /tmp/config_mem.yaml && mv /tmp/config_mem.yaml "$DATA/config.yaml"

# Point the main model at the claudish hub through a CUSTOM provider. Upstream's
# default pairs claude-sonnet-* with NATIVE Anthropic, and the 2026-10 sync added
# an endpoint validator (_anthropic_base_url_override_ok) that accepts only
# api.anthropic.com / .claude.com / .azure.com hosts, or a URL whose path ends in
# /anthropic. The ANTHROPIC_BASE_URL env route that worked pre-sync is therefore
# IGNORED and the agent 401s against native Anthropic ("invalid x-api-key").
# claudish (hub po-2025:3000) serves the native Messages protocol at the ROOT
# (/v1/messages -> 200; /anthropic/v1/messages -> 404), which the validator
# rejects. A custom_providers entry carries base_url + transport explicitly and
# bypasses the native-endpoint validator. Incident 2026-10-07.
# CLAUDISH_MACHINE (per seat, in .env.secrets) becomes the X-Claudish-Machine header
# the hub tags each request with. Without it the hub infers the lane from the key,
# and the ai-01 seat's requests were logged as myia-po-2026 (2026-10-15).
echo "  -> Pointing main model at claudish hub (custom provider)"
python3 - "$DATA/config.yaml" << 'PYEOF'
import os, sys
from ruamel.yaml import YAML
p = sys.argv[1]
y = YAML(typ="rt")
d = y.load(open(p))
d.setdefault("model", {})["provider"] = "claudish"
d.pop("custom_providers", None)
entry = {
    "name": "claudish",
    "base_url": "http://192.168.0.50:3000",
    "api_mode": "anthropic_messages",
    "key_env": "ANTHROPIC_TOKEN",
}
machine = os.environ.get("CLAUDISH_MACHINE", "").strip()
if machine:
    entry["extra_headers"] = {"X-Claudish-Machine": machine}
d["custom_providers"] = [entry]
# HERMES_MAIN_MODEL set -> exact main model; HERMES_FALLBACK_MODEL set -> fallback chain.
# fallback_providers is a ROOT key (hermes_cli/config_defaults.py DEFAULT_CONFIG; config.py:
# "Move fallback_model to the top level of config.yaml") — never nest it under model:.
# The fallback is OPT-IN since 2026-12-16 (measured: zai/glm-4.5-air = HTTP 502 at the hub;
# with the chain on, a 429 on glm-5.3 fell back to the dead model and killed the run instead
# of retrying the primary). Unset -> the chain is removed again at the next boot.
main_model = os.environ.get("HERMES_MAIN_MODEL", "").strip()
fb_model = os.environ.get("HERMES_FALLBACK_MODEL", "").strip()
if main_model:
    d.setdefault("model", {})["default"] = main_model
if main_model and fb_model:
    d["fallback_providers"] = [{"provider": "zai", "model": fb_model}]
else:
    d.pop("fallback_providers", None)
y.dump(d, open(p, "w"))
print("     model.provider=claudish + custom_providers entry"
      + (f" (X-Claudish-Machine: {machine})" if machine else " (no CLAUDISH_MACHINE: hub infers the lane)")
      + (f" model.default={main_model}" if main_model else "")
      + (f" + fallback_providers=[zai/{fb_model}]" if main_model and fb_model else ""))
PYEOF

# Require secrets — NO hardcoded fallbacks
STT_API_KEY="${WHISPER_BEARER_TOKEN:-}"
MCP_AUTH="${MCP_AUTH_TOKEN:-}"
if [ -z "$STT_API_KEY" ]; then echo "ERROR: WHISPER_BEARER_TOKEN not set (add to .env.secrets)"; exit 1; fi
if [ -z "$MCP_AUTH" ]; then echo "ERROR: MCP_AUTH_TOKEN not set (add to .env.secrets)"; exit 1; fi

cat >> "$DATA/config.yaml" << EOF

# --- RooSync deployment config (2026-05-16) ---
# Memory char-limit tuning (anti-livelock, incident 2026-08-11). Upstream
# defaults 2200/1375 are too tight for a coordinator bot that accrues one
# durable entry per incident/decision. Near-full MEMORY.md + a normal batch
# overflowed -> write rejected -> bot reinterpreted as "consolidate first"
# -> livelock (~20 min, ~30 leaked Telegram messages). Raising 2x gives
# headroom so a normal batch no longer overflows -> no rejection -> no loop.
memory:
  memory_char_limit: 4400
  user_char_limit: 2750

# All auxiliary tasks use z.ai provider (openrouter/nous cause 401 in gateway)
auxiliary:
  compression:
    provider: "zai"
    model: "glm-4.5-air"
  image:
    provider: "zai"
  browser:
    provider: "zai"
  web:
    provider: "zai"

# STT — Cluster Whisper endpoint (self-hosted on po-2023, OpenAI-compatible)
stt:
  enabled: true
  provider: "openai"
  openai:
    model: "whisper-1"
    base_url: "https://whisper-api.myia.io/v1"
    api_key: "${STT_API_KEY}"
EOF

# 2b. ai-01 seat (HERMES_MAIN_MODEL set): compression via the claudish route, reasoning off.
# 2026-12-17 (feu 23:53Z). glm-4.5-air on the hub dies in bursts during the z.ai plan walls
# (HTTP 502 all_providers_failed — its second stage is a dead OpenRouter 401), and every
# compression pays the failed detour before falling back to the main model, which then
# truncates mid-summary during the same walls (finish_reason=length): 15 aborts / 34 attempts
# over 24 h (15/12 18:45Z -> 16/12 22:30Z), 0 run lost. Measured 17/12 in a dry-run on a copy
# through the real code path: custom:claudish/glm-5.3 on the Messages wire -> HTTP 200,
# finish=stop, 9,029 completion tokens with reasoning_effort none (18,706 with reasoning on).
# The OpenAI wire caps the same summary at 4,096 tokens (all burned in reasoning, 0 content):
# never route compression through /v1/chat/completions. The trigger is PINNED to the old aux
# window (202,752 tokens) so the cadence does not move; the 0.24 threshold the 1c step writes
# never applied on this seat (no yq in the image, and no `  threshold: 0.5` line to sed).
# po-2026 (HERMES_MAIN_MODEL unset) is untouched.
if [ -n "${HERMES_MAIN_MODEL:-}" ]; then
python3 - "$DATA/config.yaml" << 'PYEOF'
import sys
from ruamel.yaml import YAML
p = sys.argv[1]
y = YAML(typ="rt")
d = y.load(open(p, encoding="utf-8"))
aux = d.setdefault("auxiliary", {})
comp = dict(aux.get("compression") or {})
comp["provider"] = "custom:claudish"
comp["model"] = "glm-5.3"
comp["reasoning_effort"] = "none"
aux["compression"] = comp
d.setdefault("compression", {})["threshold_tokens"] = 180000
y.dump(d, open(p, "w", encoding="utf-8"))
print("     auxiliary.compression -> custom:claudish/glm-5.3 (reasoning_effort none), compression.threshold_tokens=180000")
PYEOF
fi

# 3b. MCP servers — detect if ai-01 proxy is available, fallback to local
# Boot race (measured ai-01 2026-10-16 21:12Z): hermes and the proxy container
# start together after a machine reboot; a single-shot probe can fire before the
# proxy answers, flipping the seat onto the local fallback — which is broken
# wherever /opt/roo-state-manager is not mounted (degraded ~2h until a manual
# restart). Retry: the proxy is same-host on ai-01 and wins every real race;
# the delay only costs boots where it is genuinely down.
MCP_PROXY_UP=false
if command -v curl &>/dev/null; then
    for _attempt in 1 2 3 4 5 6 7 8 9; do
        HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST \
           "http://192.168.0.47:9090/sk-agent/mcp" \
           -H "Authorization: Bearer ${MCP_AUTH}" \
           -H "Content-Type: application/json" \
           -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"probe","version":"1.0"}}}' \
           --connect-timeout 5 --max-time 10 2>/dev/null || true)
        case "$HTTP_CODE" in
            200|401|403|405) MCP_PROXY_UP=true; break ;;
        esac
        sleep 10
    done
fi

# A seat without the /opt/roo-state-manager mount (ai-01) can NEVER run the
# local fallback — there is no source to copy. Point it at the proxy anyway:
# the gateway parks a failed MCP server and self-probes every 300 s
# (tools/mcp_tool_server_run.py), so the bridges heal by themselves once the
# proxy returns. Only a seat that carries the mount (po-2026) keeps the local
# fallback.
if [ "$MCP_PROXY_UP" = true ] || [ ! -d /opt/roo-state-manager ]; then
    if [ "$MCP_PROXY_UP" = true ]; then
        echo "  -> MCP proxy (192.168.0.47:9090) reachable — using remote"
    else
        echo "  -> MCP proxy unreachable but /opt/roo-state-manager absent — writing remote URLs anyway (bridges self-probe every 300s)"
    fi
    cat >> "$DATA/config.yaml" << EOF

# MCP servers — LAN direct to ai-01 proxy
mcp_servers:
  roo-state-manager:
    command: npx
    args:
      - -y
      - mcp-remote
      - http://192.168.0.47:9090/roo-state-manager/mcp
      - --allow-http
      - --header
      - "Authorization:Bearer ${MCP_AUTH}"
  sk-agent:
    command: npx
    args:
      - -y
      - mcp-remote
      - http://192.168.0.47:9090/sk-agent/mcp
      - --allow-http
      - --header
      - "Authorization:Bearer ${MCP_AUTH}"
  searxng:
    command: npx
    args:
      - -y
      - mcp-remote
      - http://192.168.0.47:9090/searxng/mcp
      - --allow-http
      - --header
      - "Authorization:Bearer ${MCP_AUTH}"
EOF
else
    echo "  -> MCP proxy (192.168.0.47:9090) unreachable — using local fallback"
    # CRITICAL: Copy roo-state-manager to /tmp BEFORE patching.
    # The volume mount is rw — sed -i on /opt/roo-state-manager would corrupt
    # the host .env (see regression #560). We patch ONLY the copy.
    # node_modules is a symlink to the host install, so we prefer cp -L to
    # dereference it. Some host installs carry a dangling self-symlink
    # (node_modules/roo-state-manager) that makes cp -L abort; tolerate it by
    # falling back to plain cp -r (keep links). NEVER let this abort the restore
    # — .env/config.yaml generation must run regardless of MCP copy success.
    echo "  -> Copying roo-state-manager to /tmp (isolated from host)"
    rm -rf /tmp/roo-state-manager 2>/dev/null
    cp -rL /opt/roo-state-manager /tmp/roo-state-manager 2>/dev/null \
        || cp -r /opt/roo-state-manager /tmp/roo-state-manager 2>/dev/null \
        || echo "  -> WARN: roo-state-manager copy incomplete (MCP may be degraded), continuing"

    # Patch the COPY (.env) for container mode
    # GDrive virtual drive can't be Docker-mounted — clear shared path
    # Qdrant is on ai-01 (down) — disable to prevent FATAL crash
    if [ -f /tmp/roo-state-manager/.env ]; then
        echo "  -> Patching /tmp/roo-state-manager/.env for container mode"
        sed -i 's|^ROOSYNC_SHARED_PATH=.*|ROOSYNC_SHARED_PATH=|' /tmp/roo-state-manager/.env
        sed -i 's|^QDRANT_URL=.*|QDRANT_URL=http://localhost:1|' /tmp/roo-state-manager/.env
        # Keep ROOSYNC_AUTO_SYNC=true — dashboard/messages work in-memory without GDrive
    fi
    # Patch the COPY (index.js) — unhandled rejection handler to NOT crash on Qdrant/fetch errors
    # The server's process.on('unhandledRejection') calls process.exit(1) for any
    # error that isn't IO or shared-path related. Qdrant fetch failures trigger this.
    if [ -f /tmp/roo-state-manager/build/index.js ]; then
        echo "  -> Patching /tmp copy: index.js unhandledRejection handler (container-safe)"
        sed -i "s/logger.error('Unhandled rejection (FATAL) at:', { promise: String(promise), \.\.\.reasonInfo });/logger.error('Unhandled rejection (degraded, container mode):', { promise: String(promise), ...reasonInfo });/" /tmp/roo-state-manager/build/index.js
        sed -i "/Unhandled rejection (degraded, container mode)/{n;s/process.exit(1);/return; \/\/ patched: don\\'t crash/}" /tmp/roo-state-manager/build/index.js
    fi
    cat >> "$DATA/config.yaml" << EOF

# MCP servers — LOCAL fallback (ai-01 proxy down)
# roo-state-manager: stdio direct (COPY in /tmp, patched for container — NEVER touches host)
# sk-agent + searxng: via local mcp-proxy container on port 9092
mcp_servers:
  roo-state-manager:
    command: node
    args:
      - /tmp/roo-state-manager/mcp-wrapper.cjs
    env:
      NODE_PATH: /tmp/roo-state-manager/node_modules
      DEFAULT_WORKSPACE: /opt/data
  sk-agent:
    command: npx
    args:
      - -y
      - mcp-remote
      - http://host.docker.internal:9092/sk-agent/mcp
      - --allow-http
      - --header
      - "Authorization:Bearer ${MCP_AUTH}"
  searxng:
    command: npx
    args:
      - -y
      - mcp-remote
      - http://host.docker.internal:9092/searxng/mcp
      - --allow-http
      - --header
      - "Authorization:Bearer ${MCP_AUTH}"
EOF
fi

# Auto-approve for gateway cron jobs (no user to approve in gateway mode)
cat >> "$DATA/config.yaml" << EOF

approvals:
  mode: off
  cron_mode: approve
EOF

# 4. Restore .env — non-secret config + secrets from env/file
echo "  -> Restoring .env with all tokens"
# Resolve the aux GLM pair at SHELL level, before the heredoc. NEVER place an
# if/else inside the heredoc body below: an unquoted heredoc writes it literally
# (incident 2026-09-28: both branches landed in .env, dotenv last-definition-wins
# made the revoked legacy key effective -> aux compression 401 on every retry).
if [ -n "$CLAUDISH_PROXY_KEY" ]; then
    GLM_API_KEY="$CLAUDISH_PROXY_KEY"
    GLM_BASE_URL="${GLM_INGRESS_URL:-http://192.168.0.50:3000/v1}"
else
    GLM_API_KEY=${GLM_API_KEY:-}
    GLM_BASE_URL=${GLM_BASE_URL:-https://open.bigmodel.cn/api/coding/paas/v4}
fi
cat > "$DATA/.env" << EOF
TELEGRAM_ALLOWED_USERS=6541428999
TELEGRAM_GROUP_ALLOWED_USERS=6541428999
TELEGRAM_HOME_CHANNEL=-1003904676273
GATEWAY_ALLOW_ALL_USERS=false

# HOME — prevent subprocess/terminal tools from resolving to /root
# (s6-overlay injects HOME=/root; load_dotenv restores this before each cron run)
HOME=/opt/data

# XDG — prevent gateway-locks from landing in /root/.local/state
XDG_STATE_HOME=/opt/data/.local/state

# z.ai / GLM provider (auxiliary tasks: compression, image, browser, web).
# Single pair — resolved at shell level in the section 4 prelude above.
# 2026-09-28 incident: a previous version put the shell if/else here, inside
# this unquoted heredoc body; both branches were written literally and the
# revoked legacy pair (last definition wins) caused aux compression 401s.
GLM_API_KEY="$GLM_API_KEY"
GLM_BASE_URL="$GLM_BASE_URL"

# Anthropic / claudish — VALIDATED WORKING 2026-08-07.
# Gateway routes via the claudish hub (po-2025:3000 since 2026-09-15; the old
# po-2023 relay .46 stays up but is no longer the canonical hop),
# claude-sonnet-4-6 -> glm-5.2.
# Auth: claudish accepts Hermes's native x-api-key header (a third-party anthropic
# endpoint makes build_anthropic_client send api_key as x-api-key). x-proxy-key is
# NOT required on /v1/messages — proven by a direct probe (HTTP 200 + glm-5.2 body)
# and an end-to-end 'hermes -z' returning a correct, instruction-following reply.
# (No backticks in this heredoc: it is unquoted, so they would EXECUTE the command.)
# NOTE: ANTHROPIC_CUSTOM_HEADERS is NOT read by Hermes (grep across .py = 0 refs),
# so x-proxy-key cannot be sent via env regardless; if claudish later enforces it,
# a custom_providers block (transport: anthropic_messages + extra_headers) is the
# only mechanism. NEVER log the key.
# UPDATE 2026-12-15 (ai-01 seat): CLAUDISH_PROXY_KEY now carries the DEDICATED scoped key
# hermes-bot (allowModels claude-sonnet-4-6, glm-4.5-air, glm-5.3; concurrency 6), which
# REPLACED the fleet key in .env.secrets. Main model = HERMES_MAIN_MODEL (glm-5.3), fallback
# zai/glm-4.5-air; both ride this key. Scope probed 15/12 12:23Z without printing the value:
# glm-4.5-air -> 200, glm-5.3 -> 200, glm-5.4 (off-list) -> 403 permission_error.
# UPDATE 2026-10-14 (ai-01 seat): the hub now ENFORCES the proxy key — a request
# with x-api-key=placeholder gets 401 "keyless request for claude-sonnet-4-6
# resolves to a server-held credential (glm-5.3) — proxy key required". Probed:
# the hub accepts the fleet proxy key as x-proxy-key OR as x-api-key, so the
# custom provider's key_env (ANTHROPIC_TOKEN -> x-api-key) carries it. The alias
# now resolves to glm-5.3.
ANTHROPIC_BASE_URL=http://192.168.0.50:3000
ANTHROPIC_TOKEN=${CLAUDISH_PROXY_KEY:-placeholder}

# Telegram bot
TELEGRAM_BOT_TOKEN=${TELEGRAM_BOT_TOKEN:-}

# GitHub tokens
GH_TOKEN_CLUSTERMANAGER=${GH_TOKEN_CLUSTERMANAGER:-}
GH_TOKEN_JSBOIGEEPITA=${GH_TOKEN_JSBOIGEEPITA:-}
GH_TOKEN_JSBOIGE=${GH_TOKEN_JSBOIGE:-}
GH_TOKEN=${GH_TOKEN_CLUSTERMANAGER:-}
EOF

# 4b. Mirror .env into s6 container_environment. The 2026-10 upstream sync
# spawns the gateway via a DYNAMIC s6 service (gateway-default, per-profile)
# whose run script does NOT source /opt/data/.env — only our main-wrapper
# does, and the dynamic respawn path bypasses it. with-contenv reads this
# directory at EVERY service start, so writing the vars here makes every
# spawn path see them. Without it, provider=anthropic resolves to
# api.anthropic.com and 401s (incident 2026-10-07: cron jobs error after a
# WSL-reboot respawn lost the env).
if [ -d /run/s6/container_environment ]; then
    set -a; . "$DATA/.env"; set +a
    for v in ANTHROPIC_TOKEN ANTHROPIC_BASE_URL GLM_API_KEY GLM_BASE_URL \
             TELEGRAM_BOT_TOKEN TELEGRAM_HOME_CHANNEL GH_TOKEN \
             GH_TOKEN_CLUSTERMANAGER GH_TOKEN_JSBOIGEEPITA GH_TOKEN_JSBOIGE; do
        eval "val=\${$v:-}"
        if [ -n "$val" ]; then
            printf '%s' "$val" > "/run/s6/container_environment/$v"
        fi
    done
    echo "  -> Injected gateway env into /run/s6/container_environment"
fi

# 5. Fix jobs.json format
echo "  -> Checking jobs.json format"
if [ -f "$DATA/cron/jobs.json" ]; then
    python3 -c "
import json
with open('$DATA/cron/jobs.json', 'r') as f:
    data = json.load(f)
if isinstance(data, list):
    data = {'jobs': data}
for job in data.get('jobs', []):
    sched = job.get('schedule')
    if isinstance(sched, str):
        job['schedule'] = {'kind': 'cron', 'expr': sched, 'display': sched}
    if job.get('repeat') == 'forever':
        job['repeat'] = None
    # Remove toolset restrictions — cluster crons need full access. A ONE-SHOT's allowlist is
    # deliberate (an operator guard: the digestion jobs run with ["file","no_mcp"] — no terminal,
    # no MCP), so it is kept. Measured 2026-12-11: the unconditional delete had stripped it.
    _sched = job.get('schedule') if isinstance(job.get('schedule'), dict) else {}
    _is_once = _sched.get('kind') == 'once'
    _repeat = job.get('repeat') if isinstance(job.get('repeat'), dict) else {}
    _spent = _is_once and isinstance(_repeat.get('times'), int) and _repeat.get('completed', 0) >= _repeat['times']
    if 'enabled_toolsets' in job and not _is_once:
        del job['enabled_toolsets']
    # Re-enable paused jobs — except an explicit operator hold (paused_reason
    # prefixed 'operator-hold:'), which only the operator lifts. This script runs
    # on every boot, so without the exception a deliberate hold dies at restart.
    # A SPENT one-shot (repeat limit reached) is left as the scheduler wrote it: re-enabling it
    # at every boot flipped two finished digestion jobs back to enabled+scheduled
    # (measured 2026-12-11 00:14Z; only cron.jobs.claim_dispatch kept them from re-running).
    if job.get('enabled') is False and not _spent and not str(job.get('paused_reason') or '').startswith('operator-hold:'):
        job['enabled'] = True
        job.pop('paused_at', None)
        job.pop('paused_reason', None)
        job['state'] = 'scheduled'
    # Enforce 30min interval for ping-intercom (alternance with NanoClaw :15,:45)
    if 'ping-intercom' in job.get('name', '') and job.get('schedule', {}).get('kind') == 'interval':
        job['schedule']['minutes'] = 30
        job['schedule']['display'] = 'every 30m'
        job['schedule_display'] = 'every 30m'
with open('$DATA/cron/jobs.json', 'w') as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
print('  -> jobs.json OK')
" 2>/dev/null || echo "  -> Warning: could not check jobs.json format"
fi

# 5b. Ensure #2505 read-body directive in pr-review prompt (issue #2505, 2026-06-23)
# Idempotent: inject the "read all existing reviews before posting" discipline into
# the hermes-pr-review cron prompt if the marker is absent. Guarantees the directive
# survives a full rebuild (jobs.json prompts are NOT regenerated elsewhere).
echo "  -> Checking #2505 read-body directive in pr-review prompt"
if [ -f "$DATA/cron/jobs.json" ]; then
python3 -c "
import json
path = '$DATA/cron/jobs.json'
with open(path, 'r') as f:
    data = json.load(f)
MARKER = 'READ-BODY issue #2505'
DIRECTIVE = (
    '\n\n## \u26a0\ufe0f REGLE ANTI-SPAM \u2014 PRIORITE ABSOLUE - READ-BODY issue #2505\n\n'
    '**Discipline read-body (issue #2505, 2026-06-23) :** avant de poster, lis TOUTES '
    'les reviews + commentaires existants (humains ET bots, **dont NanoClaw**) sur la PR '
    '(`gh pr view NNN --json reviews,comments`). Ne poste que du **contenu reellement neuf**. '
    'Ne **jamais dupliquer** ni **contredire aveuglement** une review deja postee - en cas de '
    'desaccord, lis d abord sa justification et sois explicite sur ce qui est neuf/incorrect. '
    'Tout deja couvert -> silence (ou bref \`[ACK]\`).\n'
)
changed = False
for job in data.get('jobs', []):
    if job.get('name') == 'hermes-pr-review':
        p = job.get('prompt', '')
        if MARKER not in p:
            # Insert right after the first line (role declaration)
            if '\n' in p:
                head, rest = p.split('\n', 1)
                job['prompt'] = head + DIRECTIVE + rest
            else:
                job['prompt'] = p + DIRECTIVE
            changed = True
if changed:
    with open(path, 'w') as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print('  -> #2505 read-body directive injected into pr-review prompt')
else:
    print('  -> #2505 read-body directive already present (no-op)')
" 2>/dev/null || echo "  -> Warning: could not check #2505 directive"
fi

# 5c. Idempotent: inject the "sequential review processing" directive into the
# hermes-pr-review prompt to prevent any future fan-out via Task tool / sub-agents.
# 2026-06-25: z.ai hardened concurrent access -> reducing parallel API emission
# from the bot side (claudish handles the proxy side via 529 patient-backoff).
# Hermes is implicitly sequential today but this anchor prevents regression.
echo "  -> Checking sequential-review directive in pr-review prompt"
if [ -f "$DATA/cron/jobs.json" ]; then
python3 -c "
import json
path = '$DATA/cron/jobs.json'
with open(path, 'r') as f:
    data = json.load(f)
MARKER = 'TRAITEMENT SEQUENTIEL STRICT'
DIRECTIVE = (
    '

## TRAITEMENT SEQUENTIEL STRICT (#debit-zai 2026-06-25)

'
    '**Pour limiter la pression concurrente sur z.ai (durcissement quotas 2026-06-25)** : '
    'traiter les PRs **une apres l autre dans ce tour principal**. INTERDIT :
'
    '- Lancer des sous-agents (Task tool) pour paralleliser les reviews
'
    '- Emettre plusieurs gh API calls en parallele (parallel tool calls dans un meme tour)

'
    'Finir 1 PR completement (fetch + dedup + diff + review post) avant de passer a la '
    'suivante. Plafond \`Max 5 PRs/cycle\` inchange - juste **etale sequentiellement** '
    'au lieu de fan-out. Cron lance toutes les 1h, donc largement le temps.
'
)
changed = False
for job in data.get('jobs', []):
    if job.get('name') == 'hermes-pr-review':
        p = job.get('prompt', '')
        # Match both accented and de-accented marker variants
        if MARKER not in p and 'TRAITEMENT SEQUENTIEL' not in p.upper() and 'SEQUENTIEL STRICT' not in p.upper():
            anchor_a = '## REGLE TOKENS'
            anchor_b = '## RULE TOKENS'
            inserted = False
            for anc in ('## REGLE TOKENS', '## RULE TOKENS', '## TOKENS PAR REPO'):
                if anc in p:
                    p = p.replace(anc, DIRECTIVE.strip() + '

' + anc, 1)
                    inserted = True
                    break
            if not inserted:
                p = p + DIRECTIVE
            job['prompt'] = p
            changed = True
if changed:
    with open(path, 'w') as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print('  -> sequential-review directive injected into pr-review prompt')
else:
    print('  -> sequential-review directive already present (no-op)')
" 2>/dev/null || echo "  -> Warning: could not check sequential-review directive"
fi

# 5d. Idempotent: enforce Telegram presence for cluster-tour + pr-review crons.
# 2026-06-26: Hermes appeared silent in the group chat because every cron
# returned [SILENT] when the board was covered / cluster stable. The cron
# scheduler injects a system directive letting the agent emit "[SILENT]" to
# suppress delivery (cron/scheduler.py:1139-1142, detected at :2064). We
# counter-mand it at the JOB-PROMPT level so Hermes always posts at least a
# one-line status (heartbeat), developing (<=3 lines) only when something is
# notable. inbox-poll (30min cadence) is intentionally left SILENT-on-RAS to
# avoid ~48 msgs/day noise; its value is silent background processing.
echo "  -> Checking chat-presence directive in cluster-tour + pr-review prompts"
if [ -f "$DATA/cron/jobs.json" ]; then
python3 -c "
import json
path = '$DATA/cron/jobs.json'
with open(path, 'r') as f:
    data = json.load(f)
MARKER = 'PRESENCE-CHAT 2026-06-26'
HEADER = (
    '\n\n## DIRECTIVE PRESENCE-CHAT 2026-06-26\n\n'
    '**Presence chat obligatoire.** Meme si rien de notable, poste au moins 1 phrase '
    'disant ce que tu as verifie (ex: tour 18:00Z - cluster 6/6 stable, board couvert, RAS). '
    'Developpe (jusqu a 3 lignes) uniquement si quelque chose est notable. '
    '**Ne reponds JAMAIS [SILENT] dans ce job** - le marker systeme du scheduler est '
    'contre-mande ici ; ta reponse est TOUJOURS livree a Telegram.\n'
)
CLUSTER_NEW = 'Poste TOUJOURS un message - JAMAIS [SILENT]. 1 phrase en RAS, jusqu a 3 lignes si delta notable.'
PRREV_NEW = 'Poste TOUJOURS ce bilan meme si X=0 (ex: pr-review 19:23Z - board couvert, 0 nouveaute, Z SHA-skips). Ne reponds jamais [SILENT].'
changed = False
for job in data.get('jobs', []):
    name = job.get('name', '')
    p = job.get('prompt', '')
    if name in ('hermes-cluster-tour', 'hermes-pr-review'):
        if MARKER not in p:
            if name == 'hermes-cluster-tour':
                p = p.replace('Silence si RAS', CLUSTER_NEW)
            else:
                p = p.replace('Ne liste que les reviews EFFECTIVEMENT postees.', 'Ne liste que les reviews EFFECTIVEMENT postees. ' + PRREV_NEW)
            if '\n## FORMAT OUTPUT' in p:
                p = p.replace('\n## FORMAT OUTPUT', HEADER + '\n## FORMAT OUTPUT', 1)
            else:
                p = p + HEADER
            job['prompt'] = p
            changed = True
if changed:
    with open(path, 'w') as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print('  -> chat-presence directive injected into cluster-tour + pr-review prompts')
else:
    print('  -> chat-presence directive already present (no-op)')
" 2>/dev/null || echo "  -> Warning: could not check chat-presence directive"
fi


# 5e. Idempotent: anti-false-positive health-check guardrail for cluster-tour.
# 2026-07-03: Hermes escalated "vLLM:5002 DOWN ~13h" x5 (nearly triggered an
# unnecessary ai-01 vLLM restart). Root cause: from inside its container the bot
# curled 127.0.0.1:5002 (empty container loopback) instead of the real ai-01
# endpoint 192.168.0.47:5002 (which was UP, HTTP 401). Firsthand host diagnosis.
# We pin roosync_inventory type=health as the authoritative source and forbid
# ad-hoc loopback curls at the job-prompt level so the false positive cannot recur.
echo "  -> Checking health-source directive in cluster-tour prompt"
if [ -f "$DATA/cron/jobs.json" ]; then
python3 -c "
import json
path = '$DATA/cron/jobs.json'
with open(path, 'r') as f:
    data = json.load(f)
MARKER = 'HEALTH-SOURCE 2026-07-03'
BLOCK = (
    '\n\n## DIRECTIVE HEALTH-SOURCE 2026-07-03\n\n'
    '**Source autoritaire sante fleet.** roosync_inventory type=health est LA source '
    'de verite pour etat des services. Ne lance JAMAIS de curl ad-hoc pour declarer un '
    'service DOWN. Depuis ce container, 127.0.0.1 ne voit AUCUN service LAN : vLLM tourne '
    'sur ai-01 (192.168.0.47:5002), embeddings sur host.docker.internal:8004. Un RST sur '
    'loopback ne prouve JAMAIS une panne. HTTP 401 = service UP (auth-gated), pas DOWN. '
    'Ne signale un service DOWN QUE si roosync_inventory type=health le rapporte '
    'unreachable. Incident 2026-07-02 : faux positif vLLM:5002 escalade x5 via curl '
    '127.0.0.1 (loopback container vide) alors que le vrai endpoint ai-01 etait UP.\n'
)
changed = False
for job in data.get('jobs', []):
    if job.get('name') == 'hermes-cluster-tour':
        p = job.get('prompt', '')
        if MARKER not in p:
            if '\n## FORMAT OUTPUT' in p:
                p = p.replace('\n## FORMAT OUTPUT', BLOCK + '\n## FORMAT OUTPUT', 1)
            else:
                p = p + BLOCK
            job['prompt'] = p
            changed = True
if changed:
    with open(path, 'w') as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print('  -> health-source directive injected into cluster-tour prompt')
else:
    print('  -> health-source directive already present (no-op)')
" 2>/dev/null || echo "  -> Warning: could not check health-source directive"
fi


# 5f. Idempotent: CoursIA README-totals review rule in pr-review prompt.
# 2026-09-24: arbitrage user relayed by ai-01|CoursIA on the global dashboard (ASK 08:50Z).
# ai-01 merged jsboige/CoursIA#17029 (a README totals bump) that should never have passed;
# user verbatim: "on n'a trop laisse passer de ces MAJ de totaux qui sont sans fin et inutiles".
# The rule lands in CoursIA .claude/rules/pr-review-discipline.md via PR #17633 (still open),
# so it is inlined here to take effect immediately and to survive rebuilds.
# Normalize (strip then re-append) instead of a marker-guarded append: the first live
# attempt keyed on a marker whose text never matched the injected heading, so the block
# was appended again on every run (observed 2026-09-24: two copies in jobs.json).
# No backticks in BLOCK: this python source sits inside a double-quoted bash string,
# so backticks would be command-substituted by the shell before python ever sees them.
echo "  -> Checking README-totals directive in pr-review prompt"
if [ -f "$DATA/cron/jobs.json" ]; then
python3 -c "
import json, re
path = '$DATA/cron/jobs.json'
with open(path, 'r') as f:
    data = json.load(f)
BLOCK = (
    '\n\n## DIRECTIVE README-TOTALS CoursIA #17633 (arbitrage user 2026-09-24)\n\n'
    '**PR de README CoursIA dont la substance est une mise a jour de TOTAUX** (nombre de '
    'notebooks, comptes par langage ou sous-dossier, comptes de cellules, bandeaux \"N notebooks\") '
    '-> **CHANGES_REQUESTED**. Ces chiffres relevent de la regeneration du catalogue '
    '(CATALOG-STATUS, #2651) : une ligne de compte fausse se SUPPRIME, elle ne se remet pas a jour. '
    'Cette regle PRIME sur l ancien point E \"audit fichier entier des comptes\" de '
    'pr-review-discipline.md : on n encadre pas ces PRs, on les ecarte.\n'
    '**Apres l ajout d un notebook, une PR de README doit livrer le CORPS qui presente ce '
    'notebook** : sa section, ses lignes de navigation, les acquis et les parcours, fidele au '
    'notebook. Une PR de README qui ne bouge que des comptes est CHANGES_REQUESTED.\n'
    'Source canonique : \".claude/rules/pr-review-discipline.md\" sur jsboige/CoursIA@main '
    '(lecture : gh api repos/jsboige/CoursIA/contents/.claude/rules/pr-review-discipline.md '
    '--jq .content | base64 -d) - PR de harnais #17633. Directive inline : elle precede le merge '
    'et reste valable meme si #17633 n est pas encore mergee. Exemple fondateur : #17029 '
    '(mergee a tort, revert #17632).\n'
)
ANCHOR = '\n## CHECKLIST REVIEW (par PR)'
changed = False
for job in data.get('jobs', []):
    if job.get('name') == 'hermes-pr-review':
        orig = job.get('prompt', '')
        p = re.sub(r'\n+## DIRECTIVE README-TOTALS CoursIA #17633.*?(?=\n+## |\Z)', '', orig, flags=re.S)
        p = p.replace(ANCHOR, BLOCK + ANCHOR, 1) if ANCHOR in p else p + BLOCK
        if p != orig:
            job['prompt'] = p
            changed = True
if changed:
    with open(path, 'w') as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print('  -> README-totals directive (re)applied to pr-review prompt')
else:
    print('  -> README-totals directive already canonical (no-op)')
" 2>/dev/null || echo "  -> Warning: could not check README-totals directive"
fi


# 6. Install croniter
echo "  -> Checking croniter"
/opt/hermes/.venv/bin/python3 -c 'import croniter' 2>/dev/null && echo "  -> croniter already installed" || {
    echo "  -> Installing croniter..."
    uv pip install --python /opt/hermes/.venv/bin/python3 --force-reinstall croniter 2>/dev/null && echo "  -> croniter installed" || echo "  -> Warning: croniter install failed"
}

# 7. Install gh CLI if missing
echo "  -> Checking gh CLI"
if ! command -v gh &>/dev/null; then
    echo "  -> Installing gh CLI..."
    ARCH=$(dpkg --print-architecture 2>/dev/null || echo "amd64")
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg 2>/dev/null
    echo "deb [arch=$ARCH signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list
    apt-get update -qq 2>/dev/null && apt-get install -y -qq gh 2>/dev/null
    gh --version 2>/dev/null && echo "  -> gh CLI installed" || echo "  -> Warning: gh CLI install failed"
else
    echo "  -> gh CLI already installed: $(gh --version 2>/dev/null | head -1)"
fi

# 7b. Install jq if missing
echo "  -> Checking jq"
if ! command -v jq &>/dev/null; then
    echo "  -> Installing jq..."
    apt-get update -qq 2>/dev/null && apt-get install -y -qq jq 2>/dev/null
    jq --version 2>/dev/null && echo "  -> jq installed" || echo "  -> Warning: jq install failed"
else
    echo "  -> jq already installed: $(jq --version 2>/dev/null)"
fi

# 7c. gh auth login with GH_TOKEN (persists to /opt/data so it survives restarts)
# The agent's terminal strips GH_TOKEN/GITHUB_TOKEN (Tier-1, local_env_policy.py), so
# the bot's gh only authenticates through a STORED login: hosts.yml in the hermes
# user's config dir ($HOME=/opt/data). `gh auth login` refuses to store anything
# while GH_TOKEN is set (sourced from .env.secrets above), and the old `|| true`
# plus a `gh auth status` that read that same GH_TOKEN reported a false success.
# Measured on the ai-01 seat 2026-10-14: .config/gh empty and root-owned, the bot
# found gh unauthenticated and posted an audit under GH_TOKEN_JSBOIGE (the
# operator's PERSONAL account on that seat).
echo "  -> Configuring gh CLI auth"
GH_TOKEN_VAL="${GH_TOKEN_CLUSTERMANAGER:-}"
GH_CFG=/opt/data/.config/gh
gh_stored_login() { env -u GH_TOKEN -u GITHUB_TOKEN GH_CONFIG_DIR="$GH_CFG" gh api user --jq .login 2>/dev/null; }
if [ -n "$GH_TOKEN_VAL" ]; then
    # Persist gh config to /opt/data so it survives container restarts
    mkdir -p "$GH_CFG"
    ln -sf /opt/data/.config/gh /root/.config/gh 2>/dev/null || true
    printf '%s\n' "$GH_TOKEN_VAL" | env -u GH_TOKEN -u GITHUB_TOKEN GH_CONFIG_DIR="$GH_CFG" \
        gh auth login --hostname github.com --with-token --insecure-storage 2>/dev/null || true
    chown -R 10000:10000 /opt/data/.config 2>/dev/null || true
    chmod 700 "$GH_CFG" 2>/dev/null || true
    GH_LOGIN="$(gh_stored_login)"
    if [ -n "$GH_LOGIN" ]; then
        echo "  -> gh auth stored for the bot: $GH_LOGIN (token from GH_TOKEN_CLUSTERMANAGER)"
    else
        echo "  -> Warning: gh auth login failed (no stored login usable without GH_TOKEN)"
    fi
else
    # Try reusing existing auth if already in /opt/data/.config/gh
    if [ -d "/opt/data/.config/gh" ]; then
        ln -sf /opt/data/.config/gh /root/.config/gh 2>/dev/null || true
        if [ -n "$(gh_stored_login)" ]; then
            echo "  -> gh auth restored from /opt/data/.config/gh"
        else
            echo "  -> Warning: GH_TOKEN_CLUSTERMANAGER not set, gh auth not configured"
        fi
    else
        echo "  -> Warning: GH_TOKEN_CLUSTERMANAGER not set, gh auth not configured"
    fi
fi

# 8. Inject secrets into s6 container environment so they're available
# to the CMD (main-wrapper.sh) via with-contenv, and thus to cron terminal tool.
S6_ENV="/run/s6/container_environment"
if [ -d "$S6_ENV" ]; then
    for var in GLM_API_KEY TELEGRAM_BOT_TOKEN GH_TOKEN_CLUSTERMANAGER GH_TOKEN_JSBOIGEEPITA GH_TOKEN_JSBOIGE GH_TOKEN MCP_AUTH_TOKEN WHISPER_BEARER_TOKEN; do
        val="${!var:-}"
        if [ -n "$val" ]; then
            printf '%s' "$val" > "$S6_ENV/$var"
        fi
    done
    # XDG_STATE_HOME: prevent gateway-locks from landing in /root/.local/state
    # (regression from s6-overlay HOME=/root in container_environment)
    printf '/opt/data/.local/state' > "$S6_ENV/XDG_STATE_HOME"
    # Fix HOME to point at the persistent volume instead of /root
    printf '/opt/data' > "$S6_ENV/HOME"
    echo "  -> Secrets + XDG_STATE_HOME + HOME injected into s6 container environment"
fi

# 8a. Fix ownership
chown hermes:hermes "$DATA/config.yaml" "$DATA/.env" "$DATA/cron/jobs.json" "$DATA/SOUL.md" "$DATA/.config" "$DATA/kanban.db" "$DATA/kanban.db-wal" "$DATA/kanban.db-shm" 2>/dev/null || true

# 8b. Symlink config files into hermes home (~/.hermes = $DATA/.hermes/)
# Hermes reads config from ~/.hermes/ but restore writes to $DATA/ (volume root).
HERMES_HOME="$DATA/.hermes"
mkdir -p "$HERMES_HOME/cron" 2>/dev/null || true
ln -sf "$DATA/config.yaml" "$HERMES_HOME/config.yaml" 2>/dev/null || true
ln -sf "$DATA/.env" "$HERMES_HOME/.env" 2>/dev/null || true
ln -sf "$DATA/.env.secrets" "$HERMES_HOME/.env.secrets" 2>/dev/null || true
ln -sf "$DATA/cron/jobs.json" "$HERMES_HOME/cron/jobs.json" 2>/dev/null || true

# 8b. Patch kanban SCHEMA_SQL — remove premature CREATE INDEX for session_id
# Upstream bug: SCHEMA_SQL has CREATE INDEX on session_id before migration adds the column
KANBAN_FILE="/opt/hermes/hermes_cli/kanban_db.py"
if [ -f "$KANBAN_FILE" ]; then
    echo "  -> Patching kanban SCHEMA_SQL (session_id index)"
    # Comment out the premature index creation
    if grep -q 'CREATE INDEX IF NOT EXISTS idx_tasks_session_id ON tasks(session_id)' "$KANBAN_FILE"; then
        sed -i 's|CREATE INDEX IF NOT EXISTS idx_tasks_session_id ON tasks(session_id)|-- CREATE INDEX IF NOT EXISTS idx_tasks_session_id ON tasks(session_id)  -- PATCHED: migration creates it after ALTER TABLE|' "$KANBAN_FILE"
        # Clear __pycache__ so patch takes effect
        find /opt/hermes -name '*.pyc' -delete 2>/dev/null || true
        find /opt/hermes -name '__pycache__' -type d -empty -delete 2>/dev/null || true
        echo "  -> Kanban SCHEMA_SQL patched"
    else
        echo "  -> Kanban SCHEMA_SQL already patched (or upstream fixed)"
    fi
else
    echo "  -> Warning: kanban_db.py not found at $KANBAN_FILE"
fi

# 8b. Fix /root permissions for hermes user
# The gateway drops to hermes (UID 10000) via s6-setuidgid, but Python's
# os.path.expanduser('~') and various library calls resolve to /root when
# HOME is inherited from the Docker env. /root is 700 by default (Debian),
# causing Permission denied on terminal, file, and browser tools.
chmod 755 /root

# 8c. Anthropic SDK streaming hardening for non-native Anthropic dialects
# (claudish / GLM / MiniMax). Two incidents, one class.
#
# 2026-08-24 (po-2026): claudish emitted thinking content blocks WITHOUT the
# required `signature` field; the SDK's streaming accumulate_event() then left
# event.content_block as a plain dict and crashed on .model_dump() -> every LLM
# cron failed 7/7 retries (inbox-poll, pr-review).
#
# 2026-10-29 (ai-01): the same class again, this time NOT limited to thinking.
# The SDK validates each SSE event against RawMessageStreamEvent; when validation
# fails it falls back to an UNCHECKED construct, which leaves nested fields as raw
# dicts -> `AttributeError: 'dict' object has no attribute 'model_dump'` on the
# FIRST API call of every run (4 runs x 3/3 retries, 15:38Z-16:09Z, pr-review /
# notebook-audit / ping-intercom). Measured shapes that leave content_block as a
# dict on SDK 0.87.0: the event JSON carries no `type`, or its `type` disagrees
# with the SSE `event:` line. A missing/odd FIELD (signature-less thinking,
# tool_use without input, text without text) is NOT affected.
#
# The 08-24 patch retyped dict `thinking` blocks only, so it could not protect the
# other shapes. This version handles the CLASS: an event that is not a model is
# rebuilt with construct_type, a block declared as a delta but carrying a block is
# rebuilt as a block start, and any content_block without model_dump() is rebuilt
# into a real block (known types get their SDK class, unknown types a permissive
# model).
#
# Written on EVERY boot (not only when the .pth is missing): the file is the
# patch, the .pth is only the loader. A missing patch must never survive a boot
# because a loader file was already there.
# Resolved from the venv interpreter: the image's Python minor moves with upstream
# syncs (3.13 -> 3.14 on the 2026-10 ai-01 build) and a hardcoded path aborts the
# whole restore here under set -e, skipping the verification block.
SP_DIR="$(/opt/hermes/.venv/bin/python -c 'import sysconfig; print(sysconfig.get_paths()["purelib"])')"
cat > "$SP_DIR/zz_claudish_thinking_patch.py" <<'ZCEOF'
"""Anthropic SDK streaming hardening for non-native Anthropic dialects
(claudish / GLM / MiniMax).

Failure class (ai-01, 2026-10-29): the Anthropic SDK validates each SSE event
against ``RawMessageStreamEvent``. When validation fails it falls back to an
UNCHECKED construct (``construct_type_unchecked``), which leaves nested fields as
raw dicts. ``accumulate_event`` then does ``event.content_block.model_dump()`` ->
``AttributeError: 'dict' object has no attribute 'model_dump'`` and every LLM
turn of the run dies (3/3 retries), typically on the first API call.

Measured shapes that leave ``content_block`` as a dict (SDK 0.87.0):
  - the event JSON carries no ``type`` (the SDK back-fills it from the SSE
    ``event:`` line),
  - the event JSON ``type`` disagrees with the SSE ``event:`` line.
Content blocks with a missing/odd field (signature-less ``thinking``,
``tool_use`` without ``input``, ``text`` without ``text``) are NOT affected.

The first version of this patch (po-2026, 2026-08-24) retyped dict ``thinking``
blocks only; it could not protect the other block types. This version handles the
CLASS:
  1. an event that is not a model is rebuilt with ``construct_type`` (validated),
  2. an event declared as a delta but carrying a block is rebuilt as a start,
  3. any remaining ``content_block`` without ``model_dump()`` is rebuilt into a
     real block (known types get their proper SDK class, unknown types get a
     permissive model).

Loaded via zz_claudish_thinking_patch.pth in site-packages.
"""
import anthropic.lib.streaming._messages as _am
from anthropic._models import construct_type
from anthropic.types import (
    RawMessageStreamEvent,
    ThinkingBlock,
    RedactedThinkingBlock,
    TextBlock,
    ToolUseBlock,
)

try:
    from anthropic.types import ServerToolUseBlock
except Exception:  # pragma: no cover - older SDKs
    ServerToolUseBlock = None

try:
    from pydantic import BaseModel, ConfigDict

    class _LooseBlock(BaseModel):
        """Permissive block for a content type the SDK does not know."""
        model_config = ConfigDict(extra="allow")
        type: str

except Exception:  # pragma: no cover - pydantic always present in practice
    _LooseBlock = None


def _retyped_block(cb):
    """Build a real content block from a raw dict (or from nothing at all)."""
    if not isinstance(cb, dict):
        cb = {}
    kind = cb.get("type")
    try:
        if kind == "thinking":
            return ThinkingBlock(
                type="thinking",
                thinking=cb.get("thinking") or "",
                signature=cb.get("signature") or "",
            )
        if kind == "redacted_thinking":
            return RedactedThinkingBlock(type="redacted_thinking", data=cb.get("data") or "")
        if kind == "text":
            return TextBlock(type="text", text=cb.get("text") or "")
        if kind == "tool_use":
            return ToolUseBlock(
                type="tool_use",
                id=cb.get("id") or "",
                name=cb.get("name") or "",
                input=cb.get("input") if isinstance(cb.get("input"), dict) else {},
            )
        if kind == "server_tool_use" and ServerToolUseBlock is not None:
            return ServerToolUseBlock(
                type="server_tool_use",
                id=cb.get("id") or "",
                name=cb.get("name") or "",
                input=cb.get("input") if isinstance(cb.get("input"), dict) else {},
            )
    except Exception:
        pass
    data = dict(cb)
    data.setdefault("type", "unknown")
    if _LooseBlock is not None:
        try:
            return _LooseBlock(**data)
        except Exception:
            pass
    return TextBlock(type="text", text="")


if getattr(_am.accumulate_event, "__name__", "") != "_retyped_accumulate":
    _orig_accumulate = _am.accumulate_event

    def _retyped_accumulate(*args, **kwargs):
        try:
            if "event" in kwargs:
                ev = kwargs.get("event")
            else:
                ev = args[0] if args else None
            if ev is not None and not hasattr(ev, "model_dump"):
                # The SDK handed us a raw dict (its unchecked union fallback). Rebuild it
                # with validation so the nested content_block becomes a real model.
                rebuilt = construct_type(type_=RawMessageStreamEvent, value=ev)
                if "event" in kwargs:
                    kwargs["event"] = rebuilt
                elif args:
                    args = (rebuilt,) + tuple(args[1:])
                ev = rebuilt
            cb = getattr(ev, "content_block", None)
            ev_type = getattr(ev, "type", None)
            if cb is not None and ev_type == "content_block_delta":
                # The dialect declares a delta but carries a block: it is a block start.
                index = getattr(ev, "index", 0) or 0
                raw = cb if isinstance(cb, dict) else getattr(cb, "model_dump", lambda: {})()
                rebuilt = construct_type(
                    type_=RawMessageStreamEvent,
                    value={"type": "content_block_start", "index": index, "content_block": raw},
                )
                if "event" in kwargs:
                    kwargs["event"] = rebuilt
                elif args:
                    args = (rebuilt,) + tuple(args[1:])
                ev = rebuilt
                cb = getattr(ev, "content_block", None)
                ev_type = getattr(ev, "type", None)
            if not hasattr(cb, "model_dump"):
                if isinstance(cb, dict) or ev_type == "content_block_start":
                    ev.content_block = _retyped_block(cb if isinstance(cb, dict) else {})
        except Exception:
            pass
        return _orig_accumulate(*args, **kwargs)

    _am.accumulate_event = _retyped_accumulate
ZCEOF
echo "import zz_claudish_thinking_patch" > "$SP_DIR/zz_claudish_thinking_patch.pth"
echo "  -> Anthropic SDK streaming hardening installed (sitecustomize)"

# 8d. RooSync hotfix 2026-12-23 (seat ai-01): state.db scan hotspots — gateway freeze loop.
# Evidence: roosync-cluster/docs/SEAT-AI-01.md ("2026-12-23 soir — gels de la passerelle"),
# ticket Q18 on the global dashboard. Applied ONLY when the image file still matches the sha256
# of the pre-hotfix original (an upstream sync that changes the file -> skipped, never
# overwritten) and the patched copy is present on the volume (deployed from
# roosync-cluster/hotfixes/20261223/). Idempotent: the HOTFIX marker in the file -> no-op.
#   _holder.py  list_meta_prefix: LIKE scan -> primary-key range. The 5 s heartbeat poller held
#               the exclusive state.db lock for a 18 922-row / 66.8 MB SCAN every 5 s.
#   results.py  cleanup_spillover_cache: returns 0 (no store read, no deletion). The hourly age
#               sweep iterated every message's content (1.3 GB) under the same lock.
HF_DIR="$DATA/roosync-hotfixes/20261223"
_hf_apply() {  # $1 = file name in HF_DIR, $2 = target in the image, $3 = sha256 pre-hotfix
    if [ ! -f "$HF_DIR/$1" ] || [ ! -f "$2" ]; then
        echo "  -> hotfix $1 not present (volume copy or image file missing) — skipped"
        return 0
    fi
    if grep -q 'HOTFIX (seat/ai-01, 2026-12-23)' "$2" 2>/dev/null; then
        echo "  -> hotfix $1 already applied"
        return 0
    fi
    _hf_cur=$(sha256sum "$2" 2>/dev/null | cut -d' ' -f1)
    if [ "$_hf_cur" != "$3" ]; then
        echo "  -> WARN hotfix $1 SKIPPED: $2 sha256 ${_hf_cur:-unreadable} != pre-hotfix $3 (upstream changed the file)"
        return 0
    fi
    cp -p "$2" "$2.pre-hotfix-20261223" 2>/dev/null || echo "  -> WARN could not save $2.pre-hotfix-20261223"
    if cat "$HF_DIR/$1" > "$2"; then
        echo "  -> hotfix $1 applied to $2"
    else
        echo "  -> WARN hotfix $1 write failed on $2"
    fi
}
_hf_apply _holder.py /opt/hermes/persistence/sqlite/_holder.py b289c69a3448f7e2e1e470b4740cbc9b5a35cf12cc1407b459aeee5dce5aad4f
_hf_apply results.py /opt/hermes/tools/results.py a7a518701abaf521c5fe87f3668b6deb41950e58d2aba7db3148e647effab900
_hf_apply github_review_guard.py /opt/hermes/cron/github_review_guard.py bec0d4a197f476853f28e88cac8b2d849749812eda01618698e131c2f905fef3

# 8d-bis. RooSync hotfix 2026-12-26 (seat ai-01): a `state.db` operator store link belongs to its profile.
# Mesure 26/12 (tir 3 de la migration, 16:39-16:53Z) : 36 plantages de la passerelle. Deux refus dans
# l'image :
#   (1) l'ouvreur du store n'accepte un lien `state.db` que s'il appartient a l'uid du processus ET s'il
#       pointe vers un fichier de ce meme uid (persistence/sqlite/_state/dbfile.py, #145075). Le lien
#       etait pose par root -> ELOOP. Corrige cote script de migration et section 8e (proprietaire) ;
#   (2) une fois le lien accepte, gateway/run_runtime.py::_build_profile_authority resout le chemin du
#       store et exige que son dossier parent soit le home (/opt/state != /opt/data) ->
#       "session authority database does not belong to the reserved profile". Le fichier corrige fait
#       confiance au MEME lien que l'ouvreur accepte deja (meme predicat) ; tout autre chemin garde le
#       controle d'origine. Preuve : la vraie passerelle de l'image, sur maquette puis sur la copie
#       reelle, atteint "Cron scheduler will tick" en ~20 s et tient le WAL
#       (roosync-cluster/docs/SEAT-AI-01.md, 26/12 17:38-17:51Z).
# Meme garde que 8d : applique ONLY si le fichier de l'image porte le sha256 d'avant correctif (un sync
# upstream qui le change -> saute, jamais ecrase) et si la copie patchee est sur le volume (deposee
# par roosync-cluster/hotfixes/20261226/). Idempotent : le marqueur HOTFIX dans le fichier -> no-op.
HF2_DIR="$DATA/roosync-hotfixes/20261226"
_hf_apply2() {  # $1 = file name in HF2_DIR, $2 = target in the image, $3 = sha256 pre-hotfix
    if [ ! -f "$HF2_DIR/$1" ] || [ ! -f "$2" ]; then
        echo "  -> hotfix 20261226 $1 not present (volume copy or image file missing) — skipped"
        return 0
    fi
    if grep -q 'HOTFIX (seat/ai-01, 2026-12-26)' "$2" 2>/dev/null; then
        echo "  -> hotfix 20261226 $1 already applied"
        return 0
    fi
    _hf_cur=$(sha256sum "$2" 2>/dev/null | cut -d' ' -f1)
    if [ "$_hf_cur" != "$3" ]; then
        echo "  -> WARN hotfix 20261226 $1 SKIPPED: $2 sha256 ${_hf_cur:-unreadable} != pre-hotfix $3 (upstream changed the file) — la passerelle REFUSERA un lien state.db"
        return 0
    fi
    cp -p "$2" "$2.pre-hotfix-20261226" 2>/dev/null || echo "  -> WARN could not save $2.pre-hotfix-20261226"
    if cat "$HF2_DIR/$1" > "$2"; then
        echo "  -> hotfix 20261226 $1 applied to $2"
    else
        echo "  -> WARN hotfix 20261226 $1 write failed on $2"
    fi
}
_hf_apply2 run_runtime.py /opt/hermes/gateway/run_runtime.py 4d61149381934bfc24bfcf2b51e1fb9cbce1a1b562c8037bce565be2b3b147b8

# 8d-ter. RooSync hotfix 2026-12-29 (seat ai-01): REBASE du correctif 2026-12-26 sur l'amont v1.0.6.
# Mesure 29/12 (sync upstream, a892beb8c6c, pyproject 1.0.6) : l'amont a MODIFIE gateway/run_runtime.py
# (sha256 LF 0573bb4c91a30fc340feec70df37622a8ad4d8c27e23cd232f32f802f155deec, contre 4d611493... pour
# v0.23.6) et CONTIENT toujours le controle d'origine de _build_profile_authority ("owner != home" ->
# RuntimeError "session authority database does not belong to the reserved profile"). Consequence : sur
# l'image nouvelle, la section 8d-bis saute (sha different du pre-correctif) et la passerelle REFUSERA
# le lien state.db du volume natif -> refus n° 2 du tir 3, boucle ELOOP. Le correctif 2026-12-26 (les
# deux memes hunks : l'aide _hf26_operator_store_link + l'appel au point d'usage) est donc REPOSE sur le
# fichier v1.0.6 (roosync-cluster/hotfixes/20261229/run_runtime.py, sha patche c8fc17a0...).
# Meme garde que 8d / 8d-bis : applique ONLY si le fichier de l'image porte le sha256 d'avant correctif
# (un sync upstream ulterieur le change -> saute, jamais ecrase) et si la copie patchee est sur le volume
# (deposee par roosync-cluster/hotfixes/20261229/). Idempotent : le marqueur HOTFIX dans le fichier ->
# no-op. 8d-bis reste en place : il sert l'ancienne image (retour arriere) et saute sans bruit sur la
# nouvelle (WARN explicite ci-dessus).
HF3_DIR="$DATA/roosync-hotfixes/20261229"
_hf_apply3() {  # $1 = file name in HF3_DIR, $2 = target in the image, $3 = sha256 pre-hotfix
    if [ ! -f "$HF3_DIR/$1" ] || [ ! -f "$2" ]; then
        echo "  -> hotfix 20261229 $1 not present (volume copy or image file missing) — skipped"
        return 0
    fi
    if grep -q 'HOTFIX (seat/ai-01, 2026-12-29)' "$2" 2>/dev/null; then
        echo "  -> hotfix 20261229 $1 already applied"
        return 0
    fi
    _hf_cur=$(sha256sum "$2" 2>/dev/null | cut -d' ' -f1)
    if [ "$_hf_cur" != "$3" ]; then
        echo "  -> WARN hotfix 20261229 $1 SKIPPED: $2 sha256 ${_hf_cur:-unreadable} != pre-hotfix $3 (upstream changed the file again) — la passerelle REFUSERA un lien state.db"
        return 0
    fi
    cp -p "$2" "$2.pre-hotfix-20261229" 2>/dev/null || echo "  -> WARN could not save $2.pre-hotfix-20261229"
    if cat "$HF3_DIR/$1" > "$2"; then
        echo "  -> hotfix 20261229 $1 applied to $2"
    else
        echo "  -> WARN hotfix 20261229 $1 write failed on $2"
    fi
}
_hf_apply3 run_runtime.py /opt/hermes/gateway/run_runtime.py 0573bb4c91a30fc340feec70df37622a8ad4d8c27e23cd232f32f802f155deec

# 8e. state.db sur volume Docker NATIF (migration du 24/12, decision Maintenance 23/12 21:28Z).
# La base vit dans le volume `hermes-state` monte sur /opt/state ; le chemin attendu par
# Hermes (/opt/data/state.db) est un lien symbolique vers la cible native. Hermes resout le
# lien (os.path.realpath) et voit donc un chemin NATIF : SQLite accepte WAL et le pool de
# lecteurs `mode=ro` s'active. Sur 9p, WAL etait refuse (journal_mode=delete) => lecture et
# ecriture sous le meme verrou exclusif : 17 echecs de patience d'ecriture en 3 h 35 le 23/12.
# Mesures : roosync-cluster/docs/SEAT-AI-01.md ("2026-12-24 - migration state.db hors 9p").
# Securite : un fichier ordinaire n'est JAMAIS efface (il peut porter des donnees) ; si la
# cible native manque, on ne fabrique pas de base vide cote volume (une base neuve ferait
# croire a une perte de sessions) et l'ouvreur du store refuse un lien pend (#145075) : la
# passerelle ne demarre alors PAS (boucle ELOOP visible dans gateway-exit-diag.log) -> c'est
# une panne qui se voit, pas une perte silencieuse. Remede : recreer le conteneur avec
# -v hermes-state:/opt/state (la copie native est intacte dans le volume).
# Proprietaire du lien (mesure 26/12, tir 3 de la migration) : l'ouvreur du store
# (persistence/sqlite/_state/dbfile.py, #145075) n'accepte un lien `state.db` que s'il appartient a
# l'uid de la passerelle ET s'il pointe vers un fichier de ce meme uid. Un lien pose par root est
# refuse : ELOOP, la passerelle boucle (36 plantages, 16:39-16:53Z). cont-init tourne en root : tout
# lien passe ici est rendu a hermes (lchown sur le lien seul, jamais sur la cible).
_state_link_to_hermes() {  # $1 = le lien symbolique
    chown -h "$(id -u hermes):$(id -g hermes)" "$1" 2>/dev/null \
        || echo "  -> WARN state.db : le lien n'a pas pu etre rendu a hermes (chown -h impossible)"
}
STATE_VOL_DIR="/opt/state"
STATE_DB_TARGET="$STATE_VOL_DIR/state.db"
STATE_DB_LINK="$DATA/state.db"
if [ -f "$STATE_DB_TARGET" ]; then
    if [ -L "$STATE_DB_LINK" ] && [ "$(readlink "$STATE_DB_LINK")" = "$STATE_DB_TARGET" ]; then
        _state_link_to_hermes "$STATE_DB_LINK"
        echo "  -> state.db : lien deja pose vers $STATE_DB_TARGET"
    elif [ -e "$STATE_DB_LINK" ] && [ ! -L "$STATE_DB_LINK" ]; then
        echo "  -> WARN state.db est un fichier ordinaire (pas un lien) : le volume natif n'est pas utilise"
    else
        rm -f "$STATE_DB_LINK" 2>/dev/null
        if ln -s "$STATE_DB_TARGET" "$STATE_DB_LINK" 2>/dev/null; then
            _state_link_to_hermes "$STATE_DB_LINK"
            echo "  -> state.db : lien pose vers $STATE_DB_TARGET"
        else
            echo "  -> WARN state.db : creation du lien impossible sur ce montage"
        fi
    fi
    if [ -L "$STATE_DB_LINK" ]; then
        # `|| echo "?"` : sous `set -e` une substitution en echec ferait tomber le script de boot.
        _lu=$(stat -c %u "$STATE_DB_LINK" 2>/dev/null || echo "?")
        _tu=$(stat -c %u "$STATE_DB_TARGET" 2>/dev/null || echo "?")
        _hu=$(id -u hermes 2>/dev/null || echo "")
        if [ -n "$_hu" ] && [ "$_lu" = "$_hu" ] && [ "$_tu" = "$_hu" ]; then
            echo "  -> state.db : lien et cible appartiennent a hermes (uid $_hu)"
        else
            echo "  -> WARN state.db : la passerelle REFUSERA ce lien — proprietaires lien=${_lu:-?} cible=${_tu:-?}, attendu uid ${_hu:-?}"
        fi
    fi
else
    echo "  -> state.db : pas de base dans $STATE_VOL_DIR"
    if [ -L "$STATE_DB_LINK" ]; then
        echo "  -> WARN state.db : $STATE_DB_LINK est un lien PEND vers $STATE_DB_TARGET — la passerelle REFUSERA de demarrer (ELOOP). Recreer le conteneur avec -v hermes-state:/opt/state (la copie native est intacte dans le volume)."
    else
        echo "  -> state.db : siege sans volume natif (comportement d'avant)"
    fi
fi

# 9. Verify everything
echo ""
echo "=== VERIFICATION ==="
PASS=0
FAIL=0

check() {
    local label="$1"
    local result="$2"
    # Accept any detail starting with "OK" (e.g. "OK (value masked)") as a pass.
    case "$result" in
        OK*)
            echo "  [PASS] $label${result#OK}"
            PASS=$((PASS + 1))
            ;;
        *)
            echo "  [FAIL] $label — $result"
            FAIL=$((FAIL + 1))
            ;;
    esac
}

# Model — claudish route. Nominal: claude-sonnet-4-6 (role name, anthropic wire via claudish,
# restored 2026-08-07). With HERMES_MAIN_MODEL set (ai-01 seat, 2026-12-15): that exact id.
# A fallback_providers block is expected ONLY when HERMES_FALLBACK_MODEL is set (opt-in 16/12).
EXPECT_MODEL="${HERMES_MAIN_MODEL:-claude-sonnet-4-6}"
MODEL=$(grep '^  default:' "$DATA/config.yaml" | head -1)
[[ "$MODEL" == *"$EXPECT_MODEL"* ]] && check "Model" "OK" || check "Model" "got: $MODEL (expected $EXPECT_MODEL)"
if [ -n "${HERMES_MAIN_MODEL:-}" ] && [ -n "${HERMES_FALLBACK_MODEL:-}" ]; then
    FB_COUNT=$(grep -c '^fallback_providers:' "$DATA/config.yaml" || true)
    [ "$FB_COUNT" = "1" ] && check "Fallback chain (fallback_providers, root level)" "OK" || check "Fallback chain" "count=$FB_COUNT"
elif [ -n "${HERMES_MAIN_MODEL:-}" ]; then
    FB_COUNT=$(grep -c '^fallback_providers:' "$DATA/config.yaml" || true)
    [ "$FB_COUNT" = "0" ] && check "Fallback chain (fallback_providers, root level)" "OK (none: HERMES_FALLBACK_MODEL unset)" || check "Fallback chain" "count=$FB_COUNT (expected 0)"
fi
# Compression route (ai-01, 2026-12-17, step 2b): aux compression on the claudish route, reasoning off, trigger pinned.
if [ -n "${HERMES_MAIN_MODEL:-}" ]; then
    AUXC=$(awk '/^auxiliary:/{f=1} f&&/^  compression:/{g=1} g{print} g&&/reasoning_effort:/{exit}' "$DATA/config.yaml")
    [[ "$AUXC" == *'custom:claudish'* && "$AUXC" == *'reasoning_effort: "none"'* ]] && check "Aux compression route" "OK (custom:claudish/glm-5.3, reasoning off)" || check "Aux compression route" "unexpected: $(echo "$AUXC" | tr '\n' ' ')"
    THR=$(grep -c '^  threshold_tokens: 180000' "$DATA/config.yaml" || true)
    [ "$THR" = "1" ] && check "Compression trigger pin (threshold_tokens)" "OK (180000)" || check "Compression trigger pin" "count=$THR (expected 1)"
fi

# YAML valid (no duplicate keys)
DUP_AUX=$(grep -c '^auxiliary:' "$DATA/config.yaml")
DUP_STT=$(grep -c '^stt:' "$DATA/config.yaml")
DUP_MCP=$(grep -c '^mcp_servers:' "$DATA/config.yaml")
DUP_APPR=$(grep -c '^approvals:' "$DATA/config.yaml")
if [ "$DUP_AUX" -le 1 ] && [ "$DUP_STT" -le 1 ] && [ "$DUP_MCP" -le 1 ] && [ "$DUP_APPR" -le 1 ]; then
    check "YAML no duplicate keys" "OK"
else
    check "YAML duplicates" "aux=$DUP_AUX stt=$DUP_STT mcp=$DUP_MCP appr=$DUP_APPR"
fi

# Provider — claudish route (restored 2026-08-07): main provider is anthropic.
# Auxiliary providers stay on zai (image, browser, web); compression is on custom:claudish
# on the ai-01 seat only (step 2b, 2026-12-17).
PROV=$(grep '^  provider:' "$DATA/config.yaml" | head -1)
[[ "$PROV" == *anthropic* ]] && check "Provider (main=anthropic)" "OK" || check "Provider" "got: $PROV"

# ANTHROPIC_BASE_URL must point at the claudish hub (po-2025:3000 since 2026-09-15).
ANTH_URL=$(grep -c '^ANTHROPIC_BASE_URL=http://192.168.0.50:3000' "$DATA/.env" 2>/dev/null || true)
[ "$ANTH_URL" = "1" ] && check "ANTHROPIC_BASE_URL (claudish hub po-2025)" "OK" || check "ANTHROPIC_BASE_URL" "missing/wrong (count=$ANTH_URL)"

# Aux GLM traffic must ride the hub ingress with the fleet proxy key (the legacy
# direct z.ai key was revoked 2026-09-15). Since 2026-12-15 the ai-01 seat holds the DEDICATED
# scoped key hermes-bot in that same variable (51 chars, not 64-hex) — accept any token-shaped
# value. Verify presence WITHOUT printing values.
KEY_LEN=$(grep -oE '^CLAUDISH_PROXY_KEY=[A-Za-z0-9_.:-]{32,}$' "$DATA/.env.secrets" 2>/dev/null | head -1 | wc -c)
[ "$KEY_LEN" -gt 0 ] && check "CLAUDISH_PROXY_KEY provisioned (hub ingress auth)" "OK (value masked)" || check "CLAUDISH_PROXY_KEY" "not provisioned (aux GLM falls back to revoked direct key)"
# Exactly ONE GLM pair, on the hub ingress. A second definition of either var
# (broken heredoc, stray append) wins under dotenv last-definition-wins and
# silently re-points aux at the revoked endpoint — count BOTH vars, not just
# the hub URL (the 2026-09-28 .env passed the old check while broken).
GLM_KEY_COUNT=$(grep -c '^GLM_API_KEY=' "$DATA/.env" 2>/dev/null || true)
GLM_URL_COUNT=$(grep -c '^GLM_BASE_URL=' "$DATA/.env" 2>/dev/null || true)
GLM_URL=$(grep -c '^GLM_BASE_URL=http://192.168.0.50:3000/v1$' "$DATA/.env" 2>/dev/null || true)
if [ "$GLM_KEY_COUNT" = "1" ] && [ "$GLM_URL_COUNT" = "1" ] && [ "$GLM_URL" = "1" ]; then
    check "GLM aux pair (unique, hub ingress)" "OK"
else
    check "GLM aux pair" "duplicate or off-hub (keys=$GLM_KEY_COUNT urls=$GLM_URL_COUNT on-hub=$GLM_URL)"
fi

# No duplicate provider: auto
DUP=$(grep -c '^ *provider: "auto"' "$DATA/config.yaml" || true)
[ "$DUP" = "0" ] && check "No duplicate provider:auto" "OK" || check "No duplicate provider:auto" "found $DUP"

# No OpenRouter contamination
OR_URL=$(grep -c 'openrouter.ai' "$DATA/config.yaml" || true)
[ "$OR_URL" = "0" ] && check "No OpenRouter base_url" "OK" || check "No OpenRouter base_url" "found $OR_URL"

# Auxiliary
AUX=$(grep -c 'provider: "zai"' "$DATA/config.yaml")
[ "$AUX" -ge 4 ] && check "Auxiliary providers (zai)" "OK" || check "Auxiliary providers" "only $AUX zai entries"

# STT
STT=$(grep -c 'whisper-api.myia.io' "$DATA/config.yaml")
[ "$STT" -ge 1 ] && check "STT endpoint" "OK" || check "STT endpoint" "not found"

# MCP servers
MCPS=$(grep -c 'mcp_servers:' "$DATA/config.yaml")
[ "$MCPS" -ge 1 ] && check "MCP servers section" "OK" || check "MCP servers section" "not found"
MCP_COUNT=$(grep -c '192.168.0.47:9090' "$DATA/config.yaml")
[ "$MCP_COUNT" -ge 3 ] && check "MCP bridges (3)" "OK" || check "MCP bridges" "only $MCP_COUNT"

# Approvals
APPR=$(grep -c 'cron_mode: approve' "$DATA/config.yaml")
[ "$APPR" -ge 1 ] && check "Approvals (cron_mode)" "OK" || check "Approvals" "not found"

# .env secrets
for tok in GLM_API_KEY TELEGRAM_BOT_TOKEN GH_TOKEN_CLUSTERMANAGER; do
    VAL=$(grep "^${tok}=" "$DATA/.env" | cut -d= -f2)
    [ -n "$VAL" ] && check ".env $tok" "OK" || check ".env $tok" "EMPTY"
done

# jobs.json
if [ -f "$DATA/cron/jobs.json" ]; then
    JOBS=$(python3 -c "import json; d=json.load(open('$DATA/cron/jobs.json')); print(len(d.get('jobs',[])))" 2>/dev/null || echo 0)
    [ "$JOBS" -ge 1 ] && check "Cron jobs ($JOBS)" "OK" || check "Cron jobs" "found $JOBS"
    TOOLSETS=$(python3 -c "import json; d=json.load(open('$DATA/cron/jobs.json')); print(sum(1 for j in d.get('jobs',[]) if 'enabled_toolsets' in j))" 2>/dev/null || echo "?")
    [ "$TOOLSETS" = "0" ] && check "No enabled_toolsets restrictions" "OK" || check "No enabled_toolsets" "$TOOLSETS jobs have restrictions"
else
    check "Cron jobs" "jobs.json not found"
fi

# gh CLI
command -v gh &>/dev/null && check "gh CLI" "OK" || check "gh CLI" "not installed"

# croniter
/opt/hermes/.venv/bin/python3 -c 'import croniter' 2>/dev/null && check "croniter" "OK" || check "croniter" "not installed"

# jq
command -v jq &>/dev/null && check "jq" "OK" || check "jq" "not installed"

# gh auth
# What the BOT sees: no GH_TOKEN in its terminal, stored login as user hermes.
GH_BOT_LOGIN="$(su -s /bin/sh hermes -c 'env -u GH_TOKEN -u GITHUB_TOKEN HOME=/opt/data gh api user --jq .login' 2>/dev/null)"
[ "$GH_BOT_LOGIN" = "clusterManager-Myia" ] && check "gh auth" "OK" || check "gh auth" "bot sees '${GH_BOT_LOGIN:-unauthenticated}', expected clusterManager-Myia"

# gh config persisted
[ -d "/opt/data/.config/gh" ] && check "gh config persisted" "OK" || check "gh config persisted" "not found in /opt/data"

# kanban patch — OK if our PATCHED marker is present, OR if the premature
# CREATE INDEX line is simply gone (upstream fixed the ordering bug; observed
# at the 2026-09-06 sync — the guard must not read a fixed-upstream as FAIL).
if [ -f "$KANBAN_FILE" ]; then
    KPATCH=$(grep -c 'PATCHED: migration creates it' "$KANBAN_FILE" || true)
    if [ "$KPATCH" -ge 1 ]; then
        check "Kanban session_id patch" "OK"
    elif ! grep -q 'CREATE INDEX IF NOT EXISTS idx_tasks_session_id ON tasks(session_id)' "$KANBAN_FILE"; then
        check "Kanban session_id patch" "OK (upstream fixed — premature index absent)"
    else
        check "Kanban session_id patch" "not applied"
    fi
fi

# Symlinks hermes home (config must be visible from ~/.hermes/)
SYMLINK_OK=0
for f in config.yaml .env .env.secrets cron/jobs.json; do
    TARGET="$DATA/.hermes/$f"
    if [ -L "$TARGET" ]; then
        LINK=$(readlink "$TARGET")
        SYMLINK_OK=$((SYMLINK_OK + 1))
    elif [ -f "$TARGET" ]; then
        check "Symlink .hermes/$f" "FILE EXISTS (not symlink)"
    else
        check "Symlink .hermes/$f" "MISSING"
    fi
done
[ "$SYMLINK_OK" -ge 4 ] && check "Symlinks hermes home ($SYMLINK_OK/4)" "OK" || check "Symlinks hermes home" "only $SYMLINK_OK/4"

# Kanban DB writable
KDB="$DATA/.hermes/kanban.db"
if [ -f "$KDB" ] || [ -L "$KDB" ]; then
    REAL_KDB=$(readlink -f "$KDB" 2>/dev/null || echo "$KDB")
    KW=$(/opt/hermes/.venv/bin/python3 -c "
import sqlite3
conn=sqlite3.connect('$REAL_KDB')
conn.execute('CREATE TABLE IF NOT EXISTS _write_test (id INTEGER)')
conn.execute('DROP TABLE IF EXISTS _write_test')
conn.commit()
conn.close()
print('OK')" 2>/dev/null || echo "FAIL: not writable as hermes")
    check "Kanban DB writable" "$KW"
else
    check "Kanban DB" "not found (will be created on first use)"
fi

# Gateway Telegram state (check after process has had time to start)
sleep 3
GS_FILE=""
for gf in "$DATA/.hermes/gateway_state.json" "$DATA/gateway_state.json"; do
    if [ -f "$gf" ]; then GS_FILE="$gf"; break; fi
done
if [ -n "$GS_FILE" ]; then
    GS=$(python3 -c "
import json
d=json.load(open('$GS_FILE'))
tg=d.get('platforms',{}).get('telegram',{}).get('state','unknown')
print(tg)" 2>/dev/null || echo "parse_error")
    [[ "$GS" == *"connected"* ]] && check "Telegram state" "OK" || check "Telegram state" "$GS"
else
    check "Gateway state" "not yet written (normal during boot)"
fi

echo ""
if [ "$FAIL" = "0" ]; then
    echo "=== ALL $PASS CHECKS PASSED ==="
else
    echo "=== $PASS passed, $FAIL FAILED ==="
fi
echo "Done. Restart container to apply: docker restart hermes"
