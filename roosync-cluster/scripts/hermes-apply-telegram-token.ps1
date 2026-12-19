# Apply a rotated Telegram bot token to the running Hermes seat (ai-01).
#
# Usage: .\roosync-cluster\scripts\hermes-apply-telegram-token.ps1 [-Apply]
#
# Default = dry-run: compares the token in roosync-cluster\config\.env.secrets (the source
# the user edits after a BotFather rotation) with the one on the bot volume, and prints
# lengths and an equality flag only - values are never printed. Writes nothing.
#
# -Apply VERIFIES THE SOURCE TOKEN AGAINST TELEGRAM FIRST (getMe from the host); on failure
# nothing is written and the bot keeps polling with its current token. Only then does it run
# the seat's proven restore path (hermes-restore.ps1: copies the secrets into the container,
# runs the in-container restore script, restarts 'hermes') and verifies getMe again from
# inside the container. Expect about 1-2 minutes without Telegram polling.
# -CheckOnly runs only the source-token pre-check (use it right after a BotFather rotation,
# before asking for an application window).
#
# -ExpectedUsername (default MyIAHermesBot): a token that ANSWERS is not enough - a valid token
# belonging to ANOTHER bot passes every ok=true check and would silently put production on the
# wrong bot (po-2026 review 2026-12-09, remark 1). Every check compares the username Telegram
# returns with this value, and PASS always prints the username OBSERVED, never a constant.
#
# Rollback note (po-2026 review 2026-12-08, objection 2): after a BotFather REVOCATION the
# previous value is dead - restoring it is not a rollback. The real way back is a re-rotation.
#
# Context: Q8 arbitration of 2026-12-06 (relayed verbatim "Ok pour recycler le jeton");
# the old po-2026 volume's token was redacted on 2026-12-07, so this seat is the only
# holder of the live token.
param([switch]$Apply, [switch]$CheckOnly, [string]$ExpectedUsername = 'MyIAHermesBot')
$ErrorActionPreference = 'Stop'
$script:ObservedUsername = $null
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

function Test-Token([string]$tok) {
    # getMe from the HOST with a candidate value; returns $true only on ok=true AND a username
    # equal to $ExpectedUsername (a live token of another bot must never read as PASS).
    # Never prints the value; any echo of it in an error message is redacted.
    if (-not $tok) { return $false }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    try {
        $r = Invoke-RestMethod -Uri ('https://api.telegram.org/bot' + $tok + '/getMe') -TimeoutSec 20
        $u = [string]$r.result.username
        $script:ObservedUsername = $u
        Write-Host ('getMe: ok=' + $r.ok + ' username=' + $u + ' expected=' + $ExpectedUsername)
        if (-not $r.ok) { return $false }
        if ($u -ne $ExpectedUsername) {
            Write-Host "getMe: USERNAME MISMATCH - this token belongs to @$u, expected @$ExpectedUsername. Not accepted."
            return $false
        }
        return $true
    } catch {
        Write-Host (('getMe FAILED: ' + $_.Exception.GetType().Name + ': ' + $_.Exception.Message) -replace [regex]::Escape($tok), '***')
        return $false
    }
}

$src = Get-TokenValue $SecretsFile
$vol = Get-TokenValue $VolumeSecrets
if (-not $src) { Write-Error "No $key line in $SecretsFile (the value is never printed)." }
"source ($SecretsFile): present=$([bool]$src) length=$($src.Length)"
"volume ($VolumeSecrets): present=$([bool]$vol) length=$($vol.Length)"
if ($CheckOnly) {
    "CHECK: does the SOURCE token answer on Telegram AS @${ExpectedUsername} (nothing written)"
    if (Test-Token $src) { "RESULT: PASS - the source token answers as @$($script:ObservedUsername) (expected @$ExpectedUsername)."; exit 0 }
    "RESULT: FAIL - the source token does not answer as @$ExpectedUsername (observed: @$($script:ObservedUsername)). Nothing was written; the bot keeps polling with its current token."
    exit 1
}
$same = ($src -ceq $vol)
"same value: $same"
if ($same) {
    "Nothing to apply: source and volume already carry the same token."
    exit 0
}
if (-not $Apply) {
    "DRY-RUN: -Apply would FIRST verify the SOURCE token against Telegram (nothing is written on failure), then copy the source secrets into the container, run the restore script and restart 'hermes' (about 1-2 min without Telegram polling), then verify getMe again from inside the container."
    exit 0
}

"pre-check: does the SOURCE token answer on Telegram as @${ExpectedUsername} (the container is not touched yet)"
if (-not (Test-Token $src)) {
    "RESULT: FAIL (pre-check) - Telegram does not answer the SOURCE value in $SecretsFile as @$ExpectedUsername (observed: @$($script:ObservedUsername)). The container was NOT touched and the bot keeps polling with its current token."
    "Fix the source value (BotFather -> /mybots -> API Token shows the CURRENT token; regenerate only if you mean to) and run this script again."
    exit 1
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
    if ($out -match 'ok True username (\S+)') {
        $script:ObservedUsername = $Matches[1]
        if ($Matches[1] -eq $ExpectedUsername) { $verdict = 'PASS'; break }
        "attempt $i : USERNAME MISMATCH - the container answers as @$($Matches[1]), expected @$ExpectedUsername. Still failing."
    }
}
if ($verdict -eq 'PASS') {
    "RESULT: PASS - the new token answers on Telegram as @$($script:ObservedUsername) (expected @$ExpectedUsername)."
    exit 0
}
"RESULT: FAIL - hermes-restore.ps1 has already copied the SOURCE value and the container does not answer with it as @$ExpectedUsername (observed: @$($script:ObservedUsername)); the bot is NOT polling until a valid token is applied."
"After a BotFather REVOCATION the previous value is dead: do not restore it. Copy the current token from BotFather into $SecretsFile and run this script again (the pre-check will refuse a dead value before touching the container)."
"If the previous value was never revoked (a local edit only), restoring it in $SecretsFile and re-running is a valid fallback."
exit 1
