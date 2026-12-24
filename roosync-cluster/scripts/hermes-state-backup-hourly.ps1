# hermes-state-backup-hourly.ps1 — Copie COHERENTE horaire de state.db
#
# Depuis la migration du 24/12, la base du bot vit dans un volume Docker NATIF
# (/opt/state/state.db) et n'est plus visible depuis le montage Windows. Les trois
# sauvegardes lisent donc /opt/data/state-backup.db, produit ici par l'API de
# sauvegarde SQLite (une sauvegarde ne lit jamais une base ouverte).
#
# Ecriture : <dst>.tmp puis rename (atomique) -> le fichier lu par les
# sauvegardes est toujours complet.
#
# Usage : .\hermes-state-backup-hourly.ps1 [-DryRun]
param(
    [switch]$DryRun,
    [string]$ContainerName = "hermes",
    [string]$StateMount = "/opt/state",
    [string]$DataMount = "/opt/data",
    [string]$Src = "/opt/state/state.db",
    [string]$Dst = "/opt/data/state-backup.db"
)

$ErrorActionPreference = "Stop"
$Invariant = [Globalization.CultureInfo]::InvariantCulture
$Helper = Join-Path $PSScriptRoot "state_backup.py"
$LogDir = Join-Path $PSScriptRoot "..\logs"
$LogFile = Join-Path $LogDir "state-backup.log"

function Write-Log {
    param([string]$Text)
    $line = "[" + (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ") + "] " + $Text
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
    Add-Content -Path $LogFile -Value $line -Encoding utf8
}

if (-not (Test-Path $Helper)) { Write-Log "ERREUR helper absent : $Helper"; exit 1 }
if ($DryRun) {
    Write-Host "DRY RUN : copie $Src -> $Dst via $Helper (conteneur $ContainerName)"
    exit 0
}

$state = docker inspect --format '{{.State.Status}}' $ContainerName 2>$null
if ($state -ne "running") {
    Write-Log "conteneur $ContainerName : $state - copie reportee"
    exit 0
}

# Le helper est pousse dans le conteneur (/tmp suffit : il n'est relu qu'ici).
# Source : la base NATIVE si la migration est faite, sinon la base ordinaire d'avant
# migration. Si aucune n'existe, rien a copier (pas d'erreur : l'organe est horaire).
$srcExists = (docker exec $ContainerName sh -c "test -f '$Src' && echo yes || echo no" 2>$null | Out-String).Trim()
if ($srcExists -ne "yes") {
    $fb = (docker exec $ContainerName sh -c "test -f '$DataMount/state.db' && test ! -L '$DataMount/state.db' && echo yes || echo no" 2>$null | Out-String).Trim()
    if ($fb -eq "yes") {
        $Src = "$DataMount/state.db"
        Write-Log "base native absente : copie depuis $Src (avant migration)"
    } else {
        Write-Log "aucune base a copier (ni $StateMount/state.db ni $DataMount/state.db) : rien a faire"
        exit 0
    }
}

docker cp $Helper "${ContainerName}:/tmp/state_backup.py" 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Log "ERREUR docker cp du helper a echoue"; exit 1 }

$out = & docker exec $ContainerName sh -c "python3 /tmp/state_backup.py --src '$Src' --dst '$Dst'" 2>&1
$rc = $LASTEXITCODE
$text = ($out | Out-String).Trim()
if ($rc -ne 0) {
    Write-Log "ERREUR copie (rc=$rc) : $text"
    exit 1
}
Write-Log "OK $text"
exit 0
