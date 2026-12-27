# hermes-hold-jobs.ps1 - pauses des jobs longs du bot Hermes qui SURVIVENT a l'arret du conteneur
#
# Pourquoi (mesure 27/12, roo-extensions #5843) : la section 5 du restore script
# (hermes-restore-config.sh), jouee a CHAQUE boot, remet en service tout job en pause dont
# `paused_reason` ne commence pas par `operator-hold:`. Les pauses du 26/12, posees par
# `hermes cron pause <id>` (sans raison), ont donc ete effacees au boot qui a suivi le repli du
# tir 3. Une pause dont la raison porte ce prefixe est gardee au boot : c'est la condition (i) du
# tir 4 (' pauses that survive a stop '), lue par hermes-migrate-state-db-volume.ps1.
#
# Actions (tout passe par l'interface du bot lui-meme : jamais une edition directe de jobs.json) :
#   show                  lit jobs.json (lecture seule, cote hote) : etat des jobs longs
#   pose  -InboxLu <UTC>  met en pause les jobs longs, raison ' operator-hold: ... ; inbox-lu=<UTC> '.
#                         -InboxLu = instant de la derniere lecture de SA boite par la lane cible :
#                         c'est l'attestation de la condition (ii). Refusee si vieille de plus de
#                         15 min ou dans le futur.
#   lift                  leve les pauses ' operator-hold: ' des jobs longs (avec -InboxLu : seulement
#                         celles qui attestent cet instant).
#
# Un run deja en vol n'est pas coupe par une pause : il va jusqu'a sa fin, le script de migration
# attend qu'aucun ne reste (executions.db). `pose` imprime les runs en vol.
#
# Usage :
#   .\hermes-hold-jobs.ps1 -Action show
#   .\hermes-hold-jobs.ps1 -Action pose -InboxLu 2026-12-27T10:05:00Z -Letter maint-hermes-tir4-T-1020Z
#   .\hermes-hold-jobs.ps1 -Action lift
param(
    [ValidateSet("show", "pose", "lift")][string]$Action = "show",
    [string]$ContainerName = "hermes",
    [string]$VolumePath = "",
    [string]$DataMount = "/opt/data",
    [string[]]$JobIds = @("hermes-pr-review-ai01", "99adb22edff5", "hermes-cluster-tour-ai01"),
    [string]$InboxLu = "",
    [string]$Letter = "",
    [string]$Lane = "myia-ai-01:hermes-agent",
    [string]$By = "harnais",
    [int]$MaxAgeMinutes = 15
)
$ErrorActionPreference = "Stop"
if (-not $VolumePath) { $VolumePath = "$env:USERPROFILE\.hermes" }
# Un appel `powershell.exe -File ... -JobIds a,b,c` ne decoupe pas la liste : on accepte les deux formes.
$JobIds = @(@($JobIds) | ForEach-Object { "$_" -split "," } | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
if ($JobIds.Count -eq 0) { throw "JobIds : aucun id de job." }
foreach ($id in $JobIds) {
    if ($id -notmatch '^[A-Za-z0-9_.-]+$') { throw "JobIds : id refusable dans une commande shell : '$id' - rien n'est fait." }
}
foreach ($txt in @($Lane, $By, $Letter)) {
    if ($txt -notmatch '^[A-Za-z0-9_.:@/ -]*$') { throw "Lane, By, Letter : caracteres admis = lettres, chiffres, _ . : @ / et espace ('$txt') - rien n'est fait." }
}
$JobsFile = Join-Path $VolumePath "cron\jobs.json"
$Prefix = "operator-hold:"

function Read-Jobs {
    $fs = [System.IO.File]::Open($JobsFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $buf = New-Object byte[] $fs.Length
        $read = 0
        while ($read -lt $buf.Length) { $n = $fs.Read($buf, $read, $buf.Length - $read); if ($n -le 0) { break }; $read += $n }
    } finally { $fs.Dispose() }
    return @(([System.Text.Encoding]::UTF8.GetString($buf, 0, $read) | ConvertFrom-Json).jobs)
}

function Show-State {
    param($Jobs)
    $rows = @()
    foreach ($j in $Jobs) {
        $reason = "$($j.paused_reason)"
        if ((@($JobIds) -contains "$($j.id)") -or $reason.StartsWith($Prefix)) {
            $held = ($j.enabled -eq $false) -and $reason.StartsWith($Prefix)
            $rows += ("    {0} | enabled={1} | state={2} | next={3} | pause operator-hold={4} | {5}" -f $j.id, $j.enabled, $j.state, $j.next_run_at,
                $(if ($held) { "oui" } elseif ($j.enabled -eq $false) { "AUTRE PAUSE (effacee au boot)" } else { "non" }), $reason)
        }
    }
    return ,$rows
}

$jobs = Read-Jobs

if ($Action -eq "show") {
    Write-Host ("jobs longs de $ContainerName ($JobsFile) :")
    foreach ($r in (Show-State -Jobs $jobs)) { Write-Host $r }
    exit 0
}

if ($Action -eq "lift") {
    $ErrorActionPreference = "Continue"
    $rc = 0
    foreach ($id in $JobIds) {
        $j = @($jobs | Where-Object { "$($_.id)" -eq "$id" })
        if ($j.Count -eq 0) { Write-Host "    $id | ABSENT de jobs.json"; $rc = 1; continue }
        $reason = "$($j[0].paused_reason)"
        if (-not (($j[0].enabled -eq $false) -and $reason.StartsWith($Prefix))) { Write-Host "    $id | pas en pause operator-hold : rien a lever"; continue }
        if ($InboxLu -and -not $reason.Contains("inbox-lu=$InboxLu")) { Write-Host "    $id | pause d'un autre tir (pas inbox-lu=$InboxLu) : non touchee"; continue }
        # L'image ecrit un avertissement sur sa sortie erreur a chaque appel de son CLI ; sous
        # Windows PowerShell 5.1, `2>&1` en fait des ErrorRecord qui noient la ligne utile (mesure
        # 27/12). Seule la sortie standard est gardee ; l'erreur n'est jointe qu'a un code non nul.
        $errText = ""
        $out = @(docker exec -u hermes -e "HOME=$DataMount" $ContainerName sh -c "/opt/hermes/.venv/bin/hermes cron resume $id" 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $errText = $errText + " " + $_.Exception.Message } else { "$_" }
        })
        $code = $LASTEXITCODE
        $text = ((($out -join " ") -replace "\s+", " ").Trim())
        if ($code -ne 0) { $text = $text + " ; erreur : " + (($errText -replace "\s+", " ").Trim()) }
        Write-Host ("    {0} | levee : code {1} {2}" -f $id, $code, $text)
        if ($code -ne 0) { $rc = 1 }
    }
    $jobs = Read-Jobs
    foreach ($r in (Show-State -Jobs $jobs)) { Write-Host $r }
    exit $rc
}

# --- pose -----------------------------------------------------------------------------------
$lu = [DateTimeOffset]::MinValue
$styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
if (-not $InboxLu) { throw "pose : -InboxLu <instant UTC> est requis (instant de la derniere lecture de la boite de la lane $Lane). Rien n'est fait." }
$t = "$InboxLu".Trim()
if (-not [DateTimeOffset]::TryParse($t, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$lu)) {
    throw "pose : -InboxLu illisible ('$InboxLu') : attendu un instant ISO 8601 UTC (2026-12-27T10:05:00Z). Rien n'est fait."
}
$age = ((Get-Date).ToUniversalTime() - $lu.UtcDateTime).TotalMinutes
if ($age -lt -1 -or $age -gt $MaxAgeMinutes) {
    throw ("pose : la lecture attestee date de " + [math]::Round($age, 1) + " min (admis : 0 a $MaxAgeMinutes min). Relire SA boite, puis poser. Rien n'est fait.")
}
$luText = $lu.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ")
$reason = ("operator-hold: tir state.db (migration hors du montage 9p) ; posee par $By, lane $Lane ; inbox-lu=" + $luText +
    $(if ($Letter) { " ; lettre=$Letter" } else { "" }) + " ; a lever en fin de tir (hermes-migrate-state-db-volume.ps1 ou -Action lift)")
if ($reason.Contains("'")) { throw "pose : raison refusable (apostrophe). Rien n'est fait." }

# Le programme passe par l'entree standard : ni l'id ni la raison ne traversent la ligne de
# commandes (espaces, `;`, `:` -- un argument de sh -c qui contient des espaces ET des guillemets
# doubles arrive tronque sous Windows PowerShell 5.1). Meme fonction que le CLI `hermes cron pause`.
$py = @'
import sys
sys.path.insert(0, "/opt/hermes")
from cron.jobs import pause_job
ids = __IDS__
reason = __REASON__
for i in ids:
    try:
        j = pause_job(i, reason)
        if j is None:
            print("%s | ABSENT de jobs.json" % i)
        else:
            print("%s | EN PAUSE enabled=%s state=%s" % (i, j.get("enabled"), j.get("state")))
    except Exception as e:
        print("%s | REFUS %s: %s" % (i, type(e).__name__, str(e)[:200]))
'@
$py = $py.Replace("__IDS__", "[" + ((@($JobIds) | ForEach-Object { "'" + $_ + "'" }) -join ", ") + "]").Replace("__REASON__", "'" + $reason + "'")
$ErrorActionPreference = "Continue"
$out = ($py | docker exec -i -u hermes -e "HOME=$DataMount" $ContainerName sh -c "cd /opt/hermes && exec /opt/hermes/.venv/bin/python -P -" 2>&1 | Out-String)
$code = $LASTEXITCODE
Write-Host ("pose des pauses (raison " + $Prefix + " ... inbox-lu=" + $luText + ") par l'interface du bot : code " + $code)
foreach ($l in ($out.Trim() -split "\r?\n")) { if ($l.Trim()) { Write-Host "    $($l.Trim())" } }
if ($code -ne 0) { exit 1 }

# Relit ce qui est vraiment ecrit.
$jobs = Read-Jobs
$ok = $true
foreach ($id in $JobIds) {
    $j = @($jobs | Where-Object { "$($_.id)" -eq "$id" })
    $r = "$($j[0].paused_reason)"
    if ($j.Count -eq 0 -or -not (($j[0].enabled -eq $false) -and $r.StartsWith($Prefix) -and $r.Contains("inbox-lu=" + $luText))) { $ok = $false }
}
Write-Host "etat relu dans jobs.json :"
foreach ($r in (Show-State -Jobs $jobs)) { Write-Host $r }

# Runs en vol (lecture seule, cote hote) : une pause ne les coupe pas.
$ex = Join-Path $VolumePath "cron\executions.db"
if (Test-Path -LiteralPath $ex) {
    # Accolades obligatoires : sans elles `$ex?mode` est lu comme une variable nommee `ex?mode`
    # (vide) et l'URI devient `file:=ro` -- mesure 27/12 01:31Z, la ligne disait "illisible".
    $pyd = "import sqlite3;c=sqlite3.connect(r'file:${ex}?mode=ro',uri=True);" +
        "rows=c.execute('select job_id, started_at from executions where status=? order by started_at',('running',)).fetchall();" +
        "print('RUNS', len(rows));[print('RUN', r[0], r[1]) for r in rows]"
    $ro = (& python -c $pyd 2>$null | Out-String)
    $lines = @(($ro.Trim() -split "\r?\n") | Where-Object { $_.Trim() })
    if ($LASTEXITCODE -ne 0 -or $lines.Count -eq 0) { Write-Host "runs en vol : executions.db illisible (non mesure)" }
    else {
        $n = [int](($lines[0] -split ' ')[1])
        Write-Host ("runs en vol (tous jobs) : " + $n)
        foreach ($l in ($lines | Select-Object -Skip 1)) {
            $p = $l -split ' '
            if (@($JobIds) -contains $p[1]) { Write-Host ("    " + $l + "  <- de ce tir : il ira jusqu'a sa fin") }
        }
    }
}
if (-not $ok) { Write-Host "ATTENTION : toutes les pauses ne sont pas posees (voir ci-dessus)."; exit 1 }
Write-Host ("pauses posees et relues : inbox-lu=" + $luText + " ; a ecrire au tireur : 'pauses posees' (puis plus rien a la lane cible avant le verdict).")
exit 0
