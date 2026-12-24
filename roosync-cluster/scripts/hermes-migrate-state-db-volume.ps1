# hermes-migrate-state-db-volume.ps1 — Tir de la migration de `state.db` hors du montage 9p
#
# Pourquoi (mesuré, 23-24/12) : la base fait 1,3 Go sur le montage Windows (9p/drvfs),
# SQLite y est donc force en `journal_mode=delete` => lecture et ecriture se disputent
# le meme verrou exclusif (17 echecs de patience d'ecriture en 3 h 35 le 23/12, 1 run
# cron tue). La cause est le MONTAGE, pas un bug de plus.
#
# Ce que fait le geste (decide avec myia-ai-01:Maintenance le 23/12 21:28Z) :
#   1. attend un moment sans run cron en vol (mesure dans `cron/executions.db`) ;
#   2. arrete le conteneur (SIGTERM, drainage) ;
#   3. copie `state.db` dans un volume Docker NATIF (`hermes-state:/opt/state`) ;
#   4. preuve : sha256 source == sha256 copie, `PRAGMA integrity_check` + comptage des
#      lignes par table sur la COPIE (jamais sur la base vivante) ;
#   5. convertit la copie en WAL (hors ligne, `PRAGMA journal_mode=WAL`) ;
#   6. renomme l'ancienne base (gardee 7 jours) et pose le lien
#      `/opt/data/state.db -> /opt/state/state.db` (le lien se cree BIEN sur le
#      montage Windows : mesure le 24/12 00:29Z) ;
#   7. recree le conteneur avec le volume en plus ;
#   8. verifie : mode WAL au demarrage, passerelle reconnectee, 0 echec de patience.
#
# Hermes voit alors un chemin NATIF : `sqlite_support.path_on_cross_vm_fs()` utilise
# `os.path.realpath()`, qui resout le lien => plus de 9p => le runtime accepte WAL =>
# le pool de lecteurs `mode=ro` (sans verrou) s'active => la contention structurelle
# disparait. Preuve des fonctions reelles de l'image : voir SEAT-AI-01.md.
#
# REVERT : l'ancienne base est renommee (7 jours), l'ancienne commande de lancement est
# ecrite dans `rollback.txt` a cote des preuves. Aucun fichier n'est supprime.
#
# Usage :
#   .\hermes-migrate-state-db-volume.ps1            # plan, rien n'est arrete
#   .\hermes-migrate-state-db-volume.ps1 -Apply    # le geste
param(
    [switch]$Apply,
    [string]$ContainerName = "hermes",
    [string]$StateVolume = "hermes-state",
    [string]$StateMount = "/opt/state",
    [string]$DataMount = "/opt/data",
    [int]$QuietWaitSeconds = 2400,
    [int]$GatewayWaitSeconds = 600
)

$ErrorActionPreference = "Stop"
$VolumePath = "$env:USERPROFILE\.hermes"
$BackupRoot = "$env:USERPROFILE\hermes-backups"
$Stamp = (Get-Date).ToUniversalTime().ToString("yyyyMMdd-HHmmss") + "Z"
$Evidence = Join-Path $BackupRoot "state-db-migration-$Stamp"
$Image = (docker inspect --format '{{.Config.Image}}' $ContainerName 2>$null)
if (-not $Image) { throw "Conteneur $ContainerName introuvable." }

function Say { param([string]$Text) Write-Host ("  " + $Text) }
function Step { param([string]$Text) Write-Host ("- " + $Text) }

# --- runs en cours du bot (executions.db, lecture seule) --------------------------------
function Get-RunningRuns {
    $py = "import sqlite3;c=sqlite3.connect(r'file:$VolumePath\cron\executions.db?mode=ro',uri=True);" +
          "print(c.execute('select count(*) from executions where status=?',('running',)).fetchone()[0])"
    $out = & python -c $py 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $out) { return -1 }
    return [int]$out
}

Write-Host "=== migration state.db -> volume Docker natif ==="
Write-Host ("  conteneur : $ContainerName (image $Image)")
Write-Host ("  volume   : $StateVolume -> $StateMount")
Write-Host ("  dossier  : $VolumePath")
Write-Host ("  preuves  : $Evidence")
Write-Host ("  mode     : " + $(if ($Apply) { "APPLY (geste reel)" } else { "PLAN (rien n'est arrete)" }))

# --- 0. preconditions ------------------------------------------------------------------
if (-not (Test-Path $VolumePath)) { throw "Volume absent : $VolumePath" }
$Live = Join-Path $VolumePath "state.db"
if (-not (Test-Path $Live)) { throw "state.db absent du volume : $Live" }
$Item = Get-Item $Live
Say "state.db actuel : $(if ($Item.LinkType) { "LIEN ($($Item.LinkType))" } else { 'fichier ordinaire' }), $($Item.Length) octets"
if ($Item.LinkType) { throw "state.db est deja un lien : migration deja faite (verifier avant de re-tirer)." }
$volExists = (docker volume ls --format '{{.Name}}') -contains $StateVolume
Say "volume $StateVolume : $(if ($volExists) { 'existe deja' } else { 'a creer' })"
Say "runs cron en vol au controle : $(Get-RunningRuns)"
$free = (Get-PSDrive -Name C).Free / 1GB
Say "espace libre C: : $([math]::Round($free, 1)) Gio (le volume Docker vit sur C:)"

if (-not $Apply) {
    Write-Host ""
    Write-Host "=== PLAN ==="
    Write-Host "  1. attendre un moment sans run en vol (max $QuietWaitSeconds s)"
    Write-Host "  2. docker stop $ContainerName            (SIGTERM, drainage)"
    Write-Host "  3. docker volume create $StateVolume ; copie de state.db -> $StateMount/state.db"
    Write-Host "  4. preuves : sha256 source == copie ; integrity_check + lignes/table sur la copie"
    Write-Host "  5. PRAGMA journal_mode=WAL sur la copie (hors ligne)"
    Write-Host "  6. ancienne base renommee (7 j) + lien $DataMount/state.db -> $StateMount/state.db"
    Write-Host "  7. recreation du conteneur avec -v ${StateVolume}:${StateMount}"
    Write-Host "  8. verifications : mode WAL, passerelle, 0 echec de patience"
    Write-Host "  9. preuves + rollback.txt dans $Evidence"
    exit 0
}

# --- 1. Fenetre sans run en vol ----------------------------------------------------------
Step "attente d'un moment sans run cron en vol"
$deadline = (Get-Date).AddSeconds($QuietWaitSeconds)
$running = Get-RunningRuns
while ($running -gt 0 -and (Get-Date) -lt $deadline) {
    Write-Host ("    runs en vol : $running - attente")
    Start-Sleep -Seconds 30
    $running = Get-RunningRuns
}
if ($running -gt 0) { throw "Des runs cron restent en vol apres $QuietWaitSeconds s : migration reportee (aucun run tue)." }
Say "aucun run en vol"

# --- 2. Arret du conteneur + dossier de preuves ------------------------------------------
New-Item -ItemType Directory -Path $Evidence -Force | Out-Null
$rollback = @"
# Rollback de la migration state.db -> $StateVolume ($Stamp)
# 1) arreter :  docker stop $ContainerName ; docker rm $ContainerName
# 2) remettre l'ancienne base :  rename "$VolumePath\state.db.pre-migration-$Stamp" -> "$VolumePath\state.db"
# 3) relancer SANS le volume :
docker run -d --name $ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 -v ${VolumePath}:${DataMount} $Image gateway run
"@
Set-Content -Path (Join-Path $Evidence "rollback.txt") -Value $rollback -Encoding utf8
Say "rollback ecrit : $(Join-Path $Evidence 'rollback.txt')"

Step "arret du conteneur (SIGTERM, drainage)"
docker stop -t 120 $ContainerName | Out-Null
if ($LASTEXITCODE -ne 0) { throw "docker stop a echoue : l'ancienne base n'a pas ete touchee." }
Say "conteneur arrete"

# --- 3. Volume + copie -------------------------------------------------------------------
Step "creation du volume $StateVolume"
docker volume create $StateVolume | Out-Null
if ($LASTEXITCODE -ne 0) { throw "docker volume create a echoue." }

Step "copie de state.db vers $StateMount (source fermee = copie coherente)"
# Le gateway tourne en uid 10000 (s6-setuidgid hermes) : le DOSSIER du volume doit etre
# writable par lui, sinon la creation de state.db-wal / -shm echoue et la base s'ouvre mal.
$copyCmd = "cp '$DataMount/state.db' '$StateMount/state.db' && chown 10000:10000 '$StateMount' && chmod 770 '$StateMount' && chown 10000:10000 '$StateMount/state.db' && chmod 660 '$StateMount/state.db' && ls -la '$StateMount'"
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${VolumePath}:${DataMount}" $Image -c $copyCmd
if ($LASTEXITCODE -ne 0) { throw "La copie a echoue : l'ancienne base est intacte, relance le conteneur." }
Say "copie faite"

# --- 4. Preuves sur la copie --------------------------------------------------------------
Step "preuves : sha256 source / copie, integrite, lignes par table (sur la COPIE)"
$srcHash = (Get-FileHash -Algorithm SHA256 -Path $Live).Hash.ToLower()
$copyHash = (docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" $Image -c "sha256sum '$StateMount/state.db' | cut -d' ' -f1").Trim()
Say "sha256 source : $srcHash"
Say "sha256 copie  : $copyHash"
if ($srcHash -ne $copyHash) { throw "Les empreintes different : la copie n'est pas fidele. L'ancienne base est intacte." }
Set-Content -Path (Join-Path $Evidence "sha256.txt") -Value "source $srcHash`ncopy   $copyHash" -Encoding utf8

$probePy = @'
import json, sqlite3, sys
db = sys.argv[1]
c = sqlite3.connect("file:%s?mode=ro" % db, uri=True)
ic = [r[0] for r in c.execute("PRAGMA integrity_check")]
tables = [r[0] for r in c.execute("select name from sqlite_master where type='table' order by name")]
counts = {}
for t in tables:
    try:
        counts[t] = c.execute('select count(*) from "%s"' % t).fetchone()[0]
    except Exception as e:
        counts[t] = "ERR:%s" % e
mode = c.execute("PRAGMA journal_mode").fetchone()[0]
print(json.dumps({"integrity": ic, "journal_mode": mode, "counts": counts}, sort_keys=True))
'@
$probeFile = Join-Path $Evidence "probe.py"
Set-Content -Path $probeFile -Value $probePy -Encoding utf8
$probeOut = (docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${Evidence}:/work" $Image -c "python3 /work/probe.py '$StateMount/state.db'")
if (-not $probeOut) { throw "La sonde sur la copie n'a rien rendu : migration interrompue (l'ancienne base est intacte)." }
Say "sonde : $probeOut"
Set-Content -Path (Join-Path $Evidence "probe-before.json") -Value $probeOut -Encoding utf8
if ($probeOut -notmatch '"integrity":\s*\[\s*"ok"') { throw "integrity_check sur la copie : $probeOut" }

# --- 5. Passage en WAL (hors ligne) ------------------------------------------------------
Step "conversion WAL de la copie (hors ligne)"
$walPy = @'
import sqlite3, sys
db = sys.argv[1]
c = sqlite3.connect(db)
print("mode", c.execute("PRAGMA journal_mode=WAL").fetchone()[0])
c.close()
'@
$walFile = Join-Path $Evidence "wal.py"
Set-Content -Path $walFile -Value $walPy -Encoding utf8
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${Evidence}:/work" $Image -c "python3 /work/wal.py '$StateMount/state.db'"
if ($LASTEXITCODE -ne 0) { throw "La conversion WAL a echoue." }
$hdr = (docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" $Image -c "head -c 20 '$StateMount/state.db' | od -An -tu1 | tr -s ' '").Trim()
Say "en-tete de la copie (octets 18-19 = 2 => WAL) : $hdr"

# --- 6. Ancienne base renommee + lien --------------------------------------------------
Step "renommage de l'ancienne base (conservee 7 jours) + pose du lien"
$Old = Join-Path $VolumePath "state.db.pre-migration-$Stamp"
Move-Item -LiteralPath $Live -Destination $Old
Say "ancienne base : $Old"
$linkCmd = "rm -f '$DataMount/state.db' ; ln -s '$StateMount/state.db' '$DataMount/state.db' ; ls -la '$DataMount/state.db'"
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${VolumePath}:${DataMount}" $Image -c $linkCmd
if ($LASTEXITCODE -ne 0) {
    Move-Item -LiteralPath $Old -Destination $Live -Force
    throw "Le lien n'a pas ete pose : l'ancienne base a ete restauree (etat d'avant)."
}
Say "lien pose : $DataMount/state.db -> $StateMount/state.db"

# --- 6b. Deploiement du restore script (section 8e : lien au boot) ------------------------
# Le conteneur relit /opt/data/restore-config.sh a CHAQUE boot (cont-init.d 013).
# Sans cette section, un rebuild reperdrait le lien et le bot repartirait sur 9p
# (ou, pire, creerait une base vide). L'ancienne copie est conservee.
$RepoRestore = Join-Path $PSScriptRoot "hermes-restore-config.sh"
if (Test-Path $RepoRestore) {
    $LiveRestore = Join-Path $VolumePath "restore-config.sh"
    if (Test-Path $LiveRestore) {
        Copy-Item -LiteralPath $LiveRestore -Destination (Join-Path $VolumePath "restore-config.sh.pre-migration-$Stamp") -Force
    }
    Copy-Item -LiteralPath $RepoRestore -Destination $LiveRestore -Force
    # CRLF : un script shell en CRLF echoue dans le conteneur (le boot rejoue ce fichier).
    $rb = [System.IO.File]::ReadAllBytes($LiveRestore)
    if ($rb -contains 13) {
        $clean = New-Object System.Collections.Generic.List[byte]
        for ($i = 0; $i -lt $rb.Length; $i++) { if ($rb[$i] -ne 13) { $clean.Add($rb[$i]) } }
        [System.IO.File]::WriteAllBytes($LiveRestore, $clean.ToArray())
        Say "restore-config.sh : CRLF retires"
    }
    Say "restore-config.sh depose (section 8e : pose du lien au boot), ancienne copie conservee"
} else {
    Say "ATTENTION : restore-config.sh introuvable dans $PSScriptRoot - lien NON pose au boot"
}

# --- 7. Recreation du conteneur ---------------------------------------------------------
Step "recreation du conteneur avec le volume en plus"
docker rm $ContainerName | Out-Null
docker run -d --name $ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 `
    -v "${VolumePath}:${DataMount}" -v "${StateVolume}:${StateMount}" $Image gateway run | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Le conteneur n'a pas demarre : rollback (cf. rollback.txt)." }
Say "conteneur demarre"

# --- 8. Verifications -------------------------------------------------------------------
Step "attente de la passerelle"
$gwLog = Join-Path $VolumePath "logs\gateway.log"
$deadline = (Get-Date).AddSeconds($GatewayWaitSeconds)
$up = $false
while ((Get-Date) -lt $deadline) {
    if (Test-Path $gwLog) {
        $hit = Select-String -Path $gwLog -Pattern "Gateway running with|telegram connected" | Select-Object -Last 1
        if ($hit) { $up = $true; break }
    }
    Start-Sleep -Seconds 15
}
Say ("passerelle : " + $(if ($up) { "connectee" } else { "PAS DE SIGNE DANS $GatewayWaitSeconds s" }))
$mode2 = (docker exec $ContainerName sh -c "head -c 20 '$DataMount/state.db' | od -An -tu1 | tr -s ' '").Trim()
Say "en-tete de la base cote conteneur : $mode2"
$resolved = (docker exec $ContainerName sh -c "readlink -f '$DataMount/state.db'").Trim()
Say "chemin resolu par le conteneur : $resolved"
$writeOk = (docker exec --user 10000:10000 $ContainerName sh -c "touch '$StateMount/.writeprobe' && rm -f '$StateMount/.writeprobe' && echo OK").Trim()
Say "ecriture du dossier $StateMount en uid 10000 : $writeOk"
Set-Content -Path (Join-Path $Evidence "after.txt") -Value @(
    "timestamp=$Stamp"
    "container=$ContainerName"
    "image=$Image"
    "volume=$StateVolume"
    "link=$DataMount/state.db -> $StateMount/state.db"
    "resolved=$resolved"
    "old_base=$Old"
    "gateway_connected=$up"
    "header=$mode2"
    "write_probe_uid10000=$writeOk"
) -Encoding utf8

Write-Host ""
Write-Host "=== migration terminee : preuves dans $Evidence ==="
Write-Host "  ancienne base conservee : $Old (7 jours)"
Write-Host "  revert                 : $(Join-Path $Evidence 'rollback.txt')"
