# Apply a rotated Telegram bot token to the running Hermes seat (ai-01).
#
# Usage: .\roosync-cluster\scripts\hermes-apply-telegram-token.ps1 [-Apply]
#
# Default = dry-run: compares the token in roosync-cluster\config\.env.secrets (the source
# the user edits after a BotFather rotation) with the one on the bot volume, and prints
# lengths and an equality flag only - values are never printed. Writes nothing.
#
# -Apply runs the seat's proven restore path (hermes-restore.ps1: copies the secrets into
# the container, runs the in-container restore script, restarts 'hermes'), then verifies
# getMe from inside the container. Expect about 1-2 minutes without Telegram polling.
#
# Context: Q8 arbitration of 2026-12-06 (relayed verbatim "Ok pour recycler le jeton");
# the old po-2026 volume's token was redacted on 2026-12-07, so this seat is the only
# holder of the live token.
param([switch]$Apply)
$ErrorActionPreference = 'Stop'
$RepoRoot = (Resolve-Path (Join-Path (Join-Path $PSScriptRoot '..') '..')).Path
$SecretsFile = Join-Path $RepoRoot 'roosync-cluster\config\.env.secrets'
$VolumeSecrets = 'C:\Users\MYIA\.hermes\.env.secrets'
$utf8 = [Text.UTF8Encoding]::new($false)
$key = 'TELEGRAM_BOT_TOKEN'

function Get-TokenValue([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $line = @(([IO.File]::ReadAllText($path, $utf8) -split "`n") | Where-Object { $_ -match ('^\s*' + $key + '=') }) | Select-Object -First 1
    if (-not $line) { return $null }
    $v = ($line -replace ('^\s*' + $key + '='), '').Trim()
    if ($v.Length -ge 2 -and (($v[0] -eq '"' -and $v[-1] -eq '"') -or ($v[0] -eq "'" -and $v[-1] -eq "'"))) { $v = $v.Substring(1, $v.Length - 2) }
    return $v
}

$src = Get-TokenValue $SecretsFile
$vol = Get-TokenValue $VolumeSecrets
if (-not $src) { Write-Error "No $key line in $SecretsFile (the value is never printed)." }
"source ($SecretsFile): present=$([bool]$src) length=$($src.Length)"
"volume ($VolumeSecrets): present=$([bool]$vol) length=$($vol.Length)"
$same = ($src -ceq $vol)
"same value: $same"
if ($same) {
    "Nothing to apply: source and volume already carry the same token."
    exit 0
}
if (-not $Apply) {
    "DRY-RUN: -Apply would copy the source secrets into the container, run the restore script and restart 'hermes' (about 1-2 min without Telegram polling), then verify getMe."
    exit 0
}

"container before: $(docker ps --filter 'name=^hermes$' --format '{{.Status}}')"
& (Join-Path $RepoRoot 'roosync-cluster\scripts\hermes-restore.ps1')
"hermes-restore.ps1 exit=$LASTEXITCODE"

$py = @'
import os, json, urllib.request
t = os.environ.get("TELEGRAM_BOT_TOKEN", "")
try:
    r = urllib.request.urlopen("https://api.telegram.org/bot" + t + "/getMe", timeout=15)
    d = json.loads(r.read().decode()); print("getMe http", r.status, "ok", d.get("ok"), "username", (d.get("result") or {}).get("username"))
except Exception as e:
    print("getMe FAILED", type(e).__name__)
'@
$verdict = $null
for ($i = 1; $i -le 6; $i++) {
    Start-Sleep -Seconds 15
    $out = $py | docker exec -u hermes -e HOME=/opt/data -i hermes sh -c 'set -a; . /opt/data/.env; set +a; /opt/hermes/.venv/bin/python -'
    "attempt $i : $out"
    if ($out -match 'ok True') { $verdict = 'PASS'; break }
}
if ($verdict -eq 'PASS') {
    "RESULT: PASS - the new token answers on Telegram (@MyIAHermesBot)."
    exit 0
}
"RESULT: FAIL - the new token does not answer. Roll back by restoring the previous value in $SecretsFile and running this script again."
exit 1
