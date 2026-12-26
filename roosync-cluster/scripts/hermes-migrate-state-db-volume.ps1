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
# Durci le 24/12 apres l'incident stale_epoch (mesure) :
#   - tout conteneur auxiliaire porte `--entrypoint` : SANS lui, l'entrypoint de l'image
#     demarre une PASSERELLE sur le volume vivant ; elle prend la fence d'epoch du store
#     (runtime_epoch) et la passerelle principale se retrouve a ne plus pouvoir ecrire :
#     tous ses runs cron meurent en 1-2 s (`RuntimeStoreError: stale_epoch`) ;
#   - le lien n'est pose que si l'emplacement est libre (aucun `rm` sur le chemin de la base) ;
#   - la passerelle n'est declaree demarree que sur des lignes ecrites APRES l'arret ;
#   - le WAL est prouve par ce que le PROCESSUS passerelle tient ouvert (state.db-wal) et
#     par l'absence de l'avertissement cross-VM pour state.db, les autres bases servant
#     de temoin ;
#   - un echec apres l'arret ne laisse jamais le bot arrete (relance ou retour arriere).
#
# Durci le 26/12 apres le tir 2 (mesure, 13:35:52Z) - exception APRES l'arret, bot reste
# arrete 3 min 20 s jusqu'a une relance manuelle par Maintenance :
#   - `Get-FileHash` etait introuvable dans un powershell.exe 5.1 lance depuis pwsh 7
#     (PSModulePath herite) : l'empreinte passe par .NET et les cmdlets requises sont
#     verifiees AVANT tout geste (le script refuse de demarrer sinon) ;
#   - `trap` : TOUTE erreur apres l'arret passe par un repli (relance, ou retour arriere des
#     que l'ancienne base a ete renommee) ; `failure.txt` garde la cause ;
#   - gardien detache (hermes-migration-guardian.ps1) : si ce processus est TUE apres
#     l'arret, le gardien attend sa fin puis remet le bot en marche sur l'etat d'avant.
#
# Durci le 26/12 apres le tir 3 (mesure, 16:39-16:53Z : la nouvelle disposition est posee, la
# passerelle plante 36 fois, le `trap` replie a 900 s, bot coupe 16 min 47 s) :
#   - REFUS 1 : l'ouvreur du store n'accepte un lien `state.db` que s'il appartient a l'uid de la
#     passerelle ET s'il pointe vers un fichier de ce meme uid (persistence/sqlite/_state/dbfile.py,
#     #145075). Le lien etait pose par root -> `OSError: [Errno 40] Too many levels of symbolic links`.
#     Il est desormais pose puis rendu a l'uid de la passerelle ;
#   - REFUS 2 (trouve en repetant le vrai demarrage) : gateway/run_runtime.py::_build_profile_authority
#     resout le chemin du store et exige que son dossier parent soit le home (/opt/state != /opt/data).
#     Correctif : hotfix 20261226 (roosync-cluster/hotfixes/20261226/run_runtime.py), depose sur le
#     volume ici et applique au boot par la section 8d-bis du restore script ;
#   - PORTE avant la recreation du conteneur : sous l'uid de la passerelle, le predicat REEL de
#     l'image sur le lien pose, puis ouverture et fermeture reelles du store a travers le lien.
#     Un refus coute quelques secondes d'arret, pas une boucle ;
#   - arret de l'attente des que la passerelle a leve 2 exceptions apres la recreation (proposition
#     de Maintenance) : le tir 3 aurait ete replie en ~2 min au lieu de 15 ;
#   - les journaux de la passe de verification sont lus DANS le conteneur : la vue de l'hote peut
#     rester en retard sur un fichier tenu ouvert (mesure 26/12 16:58Z) ;
#   - les sidecars d'une copie PRECEDENTE du volume (-wal, -shm) sont ecartes avant la copie : un
#     -wal rejoue sur une copie fraiche ecraserait des pages plus recentes ;
#   - preconditions sans geste : sha256 du fichier d'image a corriger, du correctif, marqueurs du
#     restore script, uid de la passerelle.
#
# Usage :
#   .\hermes-migrate-state-db-volume.ps1            # plan, rien n'est arrete
#   .\hermes-migrate-state-db-volume.ps1 -Apply    # le geste
param(
    [switch]$Apply,
    [string]$ContainerName = "hermes",
    [string]$VolumePath = "",
    [string]$StateVolume = "hermes-state",
    [string]$StateMount = "/opt/state",
    [string]$DataMount = "/opt/data",
    [string]$BackupRoot = "",
    [int]$QuietWaitSeconds = 2400,
    [int]$GatewayWaitSeconds = 900
)

$ErrorActionPreference = "Stop"
# VolumePath et BackupRoot ne sont des parametres que pour les repetitions sur copie de travail
# (meme script, home et preuves de travail) ; vides = valeurs du siege.
if (-not $VolumePath) { $VolumePath = "$env:USERPROFILE\.hermes" }
if (-not $BackupRoot) { $BackupRoot = "$env:USERPROFILE\hermes-backups" }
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

# --- ecriture sans BOM (un script python lu par python3, un shell lu par bash) -----------
function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

# --- lignes ecrites dans un journal DEPUIS un offset ----------------------------------
# Une ligne "Gateway running" d'un boot anterieur ne prouve rien : on ne compte que
# les octets ecrits apres l'arret du conteneur.
function Get-NewLogText {
    param([string]$Path, [long]$Offset)
    if (-not (Test-Path $Path)) { return "" }
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        if ($fs.Length -lt $Offset) { $fs.Seek(0, [System.IO.SeekOrigin]::Begin) | Out-Null }
        else { $fs.Seek($Offset, [System.IO.SeekOrigin]::Begin) | Out-Null }
        $len = $fs.Length - $fs.Position
        if ($len -le 0) { return "" }
        $buf = New-Object byte[] $len
        $read = 0
        while ($read -lt $len) {
            $n = $fs.Read($buf, $read, $len - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        return [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
    } finally { $fs.Dispose() }
}

# --- longueur par une POIGNEE OUVERTE (pas l'entree de dossier) ---------------------------
# Mesure 26/12 16:58Z : l'entree de dossier Windows d'un journal tenu ouvert par le conteneur
# (`Get-Item`) est restee en retard de plusieurs minutes sur la taille reelle.
function Get-FileLength {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try { return $fs.Length } finally { $fs.Dispose() }
}

# --- lignes ecrites dans un journal DEPUIS un offset, lues DANS le conteneur --------------
# La vue de l'hote (taille comme contenu) peut rester en retard sur un fichier que le conteneur
# tient ouvert ; le conteneur, lui, lit ce que la passerelle vient d'ecrire. Appelable seulement
# conteneur en cours.
function Get-NewLogTextInCtn {
    param([string]$Name, [long]$Offset)
    $text = (docker exec $ContainerName sh -c "tail -c +$($Offset + 1) '$DataMount/logs/$Name' 2>/dev/null" | Out-String)
    return $text
}

# --- 0a. Empreinte par .NET + fonctions de module requises ---------------------------------
# Mesure 26/12 (tir 2, 13:35:52Z) : lance par `Start-Process powershell.exe` depuis pwsh 7,
# l'enfant herite le PSModulePath de pwsh 7 et `Get-FileHash` a ete introuvable -- APRES l'arret
# du conteneur. Le script ne l'utilise plus (empreinte par .NET) et il refuse de demarrer s'il
# lui manque une cmdlet qu'il emploie : verifiee ICI, avant tout geste (le mode PLAN compris :
# un PLAN lance par le vrai lanceur est l'epreuve de son environnement).
function Get-Sha256Hex {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try { return ([System.BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLower() }
    finally { $fs.Dispose(); $sha.Dispose() }
}
$RequiredCommands = "Write-Host", "Test-Path", "Join-Path", "Get-Item", "Get-Date", "New-Item", "Move-Item", "Copy-Item",
    "Start-Sleep", "Out-Null", "Out-String", "Sort-Object", "ForEach-Object", "Select-Object", "Get-PSDrive", "Start-Process", "Split-Path"
$Missing = @($RequiredCommands | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) })
if ($Missing.Count -gt 0) {
    # Reparation : le PSModulePath par defaut de Windows PowerShell (systeme + machine + utilisateur).
    $env:PSModulePath = @("$env:SystemRoot\System32\WindowsPowerShell\v1.0\Modules",
        [Environment]::GetEnvironmentVariable("PSModulePath", "Machine"),
        [Environment]::GetEnvironmentVariable("PSModulePath", "User")) -join ";"
    $Missing = @($RequiredCommands | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) })
}

Write-Host "=== migration state.db -> volume Docker natif ==="
Write-Host ("  conteneur : $ContainerName (image $Image)")
Write-Host ("  volume   : $StateVolume -> $StateMount")
Write-Host ("  dossier  : $VolumePath")
Write-Host ("  preuves  : $Evidence")
Write-Host ("  mode     : " + $(if ($Apply) { "APPLY (geste reel)" } else { "PLAN (rien n'est arrete)" }))
Say "cmdlets requises : $(if ($Missing.Count) { 'MANQUANTES ' + ($Missing -join ', ') } else { 'toutes presentes (' + $RequiredCommands.Count + ')' })"
if ($Missing.Count -gt 0) {
    throw "Environnement PowerShell incomplet (cmdlets manquantes : $($Missing -join ', ')) - PSModulePath herite d'un autre PowerShell ? Rien n'a ete arrete."
}

# --- 0. preconditions ------------------------------------------------------------------
if (-not (Test-Path $VolumePath)) { throw "Volume absent : $VolumePath" }
$Live = Join-Path $VolumePath "state.db"
if (-not (Test-Path $Live)) { throw "state.db absent du volume : $Live" }
$Item = Get-Item $Live
Say "state.db actuel : $(if ($Item.LinkType) { "LIEN ($($Item.LinkType))" } else { 'fichier ordinaire' }), $($Item.Length) octets"
if ($Item.LinkType) { throw "state.db est deja un lien : migration deja faite (verifier avant de re-tirer)." }
# Windows peut ne pas voir un lien pose depuis le conteneur : on demande aussi au conteneur.
$ctnRunning = "$(docker inspect --format '{{.State.Running}}' $ContainerName 2>$null)".Trim()
if ($ctnRunning -eq "true") {
    $inCtn = (docker exec $ContainerName sh -c "test -L '$DataMount/state.db' && echo link || echo file" 2>$null | Out-String).Trim()
    Say "state.db vu du conteneur : $inCtn"
    if ($inCtn -eq "link") { throw "state.db est deja un lien (vu du conteneur) : migration deja faite (verifier avant de re-tirer)." }
}
$volExists = (docker volume ls --format '{{.Name}}') -contains $StateVolume
Say "volume $StateVolume : $(if ($volExists) { 'existe deja' } else { 'a creer' })"
Say "runs cron en vol au controle : $(Get-RunningRuns)"
$free = (Get-PSDrive -Name C).Free / 1GB
Say "espace libre C: : $([math]::Round($free, 1)) Gio (le volume Docker vit sur C:)"

# --- 0b. Preconditions du correctif 20261226 (lecture seule, AVANT tout geste) ----------------
# Mesure 26/12 (tir 3) : la passerelle refuse un `state.db` lie de deux facons (voir en tete).
# Ici, rien n'est arrete : on prouve que le correctif POURRA s'appliquer au boot. L'une de ces
# lignes qui manque arrete le script avant l'arret du conteneur.
$RunRuntimeTarget = "/opt/hermes/gateway/run_runtime.py"
$RunRuntimePreSha = "4d61149381934bfc24bfcf2b51e1fb9cbce1a1b562c8037bce565be2b3b147b8"
$HotfixMarker = "HOTFIX (seat/ai-01, 2026-12-26)"
$HotfixSha = "e735aac6ad18ee48ab0faa4a72e4d2dfec78926e4e0ea9c682c7fe2bfc2d0662"
$HotfixFile = Join-Path (Split-Path -Parent $PSScriptRoot) "hotfixes\20261226\run_runtime.py"
$RepoRestore = Join-Path $PSScriptRoot "hermes-restore-config.sh"
$imgFacts = @((docker run --rm --entrypoint sh $Image -c "id -u hermes; id -g hermes; sha256sum '$RunRuntimeTarget' | cut -d' ' -f1" | Out-String).Trim() -split "\r?\n")
if ($imgFacts.Count -ne 3 -or $imgFacts[0] -notmatch '^\d+$' -or $imgFacts[1] -notmatch '^\d+$' -or $imgFacts[2] -notmatch '^[0-9a-f]{64}$') {
    throw "uid/gid de hermes ou sha256 de gateway/run_runtime.py illisibles dans l'image $Image. Rien n'est arrete."
}
$HermesUid = $imgFacts[0]; $HermesGid = $imgFacts[1]; $imageSha = $imgFacts[2]
Say "passerelle : utilisateur hermes = uid ${HermesUid}, gid ${HermesGid} (dans l'image)"
Say "image : sha256 de gateway/run_runtime.py = $($imageSha.Substring(0, 16))"
$imageHotfixed = ($imageSha -eq $HotfixSha)
if (-not $imageHotfixed -and $imageSha -ne $RunRuntimePreSha) {
    throw "L'image $Image a change (gateway/run_runtime.py sha256 $imageSha) : le correctif 20261226 ne s'appliquerait pas et la passerelle refuserait le lien state.db. Rien n'est arrete."
}
if ($imageHotfixed) { Say "image : le correctif 20261226 est deja dans l'image" }
if (-not (Test-Path -LiteralPath $HotfixFile)) { throw "Correctif introuvable : $HotfixFile. Rien n'est arrete." }
$hb = [System.IO.File]::ReadAllBytes($HotfixFile)
$hc = New-Object System.Collections.Generic.List[byte]
for ($i = 0; $i -lt $hb.Length; $i++) { if ($hb[$i] -ne 13) { $hc.Add($hb[$i]) } }
$sha = [System.Security.Cryptography.SHA256]::Create()
try { $hotfixShaNow = ([System.BitConverter]::ToString($sha.ComputeHash($hc.ToArray()))).Replace("-", "").ToLower() } finally { $sha.Dispose() }
if ($hotfixShaNow -ne $HotfixSha) { throw "Le correctif du depot a pour sha256 $hotfixShaNow (attendu $HotfixSha) : $HotfixFile. Rien n'est arrete." }
Say "correctif du depot : sha256 conforme ($($hotfixShaNow.Substring(0, 16))), marqueur present : $([System.IO.File]::ReadAllText($HotfixFile).Contains($HotfixMarker))"
$restoreText = ""
if (Test-Path -LiteralPath $RepoRestore) { $restoreText = [System.IO.File]::ReadAllText($RepoRestore) }
$restoreOk = ($restoreText.Contains($HotfixMarker)) -and ($restoreText.Contains("_hf_apply2 run_runtime.py ")) -and ($restoreText.Contains("_state_link_to_hermes"))
if (-not $restoreOk) {
    throw "Le restore script du depot ne porte pas le correctif 20261226 (marqueur, _hf_apply2 run_runtime.py, _state_link_to_hermes) : $RepoRestore. Rien n'est arrete."
}
Say "restore script du depot : sections 8d-bis et 8e (proprietaire du lien) presentes"

if (-not $Apply) {
    Write-Host ""
    Write-Host "=== PLAN ==="
    Write-Host "  1. attendre un moment sans run en vol (max $QuietWaitSeconds s)"
    Write-Host "  2. docker stop $ContainerName            (SIGTERM, drainage)"
    Write-Host "  3. docker volume create $StateVolume ; sidecars d'une copie precedente ecartes ; copie de state.db -> $StateMount/state.db"
    Write-Host "  4. preuves : sha256 source == copie ; integrity_check + lignes/table sur la copie"
    Write-Host "  5. PRAGMA journal_mode=WAL sur la copie (hors ligne)"
    Write-Host "  6. ancienne base renommee (7 j) + lien $DataMount/state.db -> $StateMount/state.db, rendu a l'uid de la passerelle"
    Write-Host "  6b. correctif 20261226 depose sur le volume + restore script (sections 8d-bis, 8e)"
    Write-Host "  6c. PORTE : predicat de l'image sur le lien + ouverture/fermeture du store, sous l'uid de la passerelle"
    Write-Host "  7. recreation du conteneur avec -v ${StateVolume}:${StateMount}"
    Write-Host "  8. verifications : mode WAL, passerelle (retour arriere des 2 exceptions), Telegram, 0 echec de patience"
    Write-Host "  9. preuves + rollback.txt dans $Evidence"
    exit 0
}

# --- 1. Fenetre sans run en vol ----------------------------------------------------------
Step "attente d'un moment sans run cron en vol"
$deadline = (Get-Date).AddSeconds($QuietWaitSeconds)
$quiet = 0
while ((Get-Date) -lt $deadline) {
    $running = Get-RunningRuns
    if ($running -lt 0) {
        # Sonde incapable de mesurer -> je ne tire pas (regle degrade-escalation :
        # pas de contournement quand l'instrument ne sait pas repondre).
        Write-Host "    executions.db illisible - nouvel essai dans 30 s (je ne tire pas sans savoir si un run est en vol)"
        $quiet = 0
    } elseif ($running -gt 0) {
        Write-Host ("    runs en vol : $running - attente")
        $quiet = 0
    } else {
        $quiet++
        if ($quiet -ge 2) { break }
        Start-Sleep -Seconds 5
        continue
    }
    Start-Sleep -Seconds 30
}
if ($quiet -lt 2) { throw "Aucun moment sans run en vol mesure (ou executions.db illisible) apres $QuietWaitSeconds s : migration reportee (aucun run tue)." }
Say "aucun run en vol (deux lectures a 5 s d'intervalle)"

# --- 2. Arret du conteneur + dossier de preuves ------------------------------------------
New-Item -ItemType Directory -Path $Evidence -Force | Out-Null
$rollback = @"
# Rollback de la migration state.db -> $StateVolume ($Stamp)
# 1) arreter :  docker stop $ContainerName ; docker rm $ContainerName
# 2) retirer le lien (un LIEN seulement -- jamais un fichier ; la commande n'efface rien d'autre) :
#    docker run --rm --entrypoint sh -v "${VolumePath}:${DataMount}" $Image -c "test -L '$DataMount/state.db' && rm '$DataMount/state.db'"
# 3) remettre l'ancienne base :  rename "$VolumePath\state.db.pre-migration-$Stamp" -> "$VolumePath\state.db"
# 4) relancer SANS le volume :
docker run -d --name $ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 -v ${VolumePath}:${DataMount} $Image gateway run
# Ce que le retour arriere laisse : la copie native reste dans le volume $StateVolume (rien n'y est
# efface). Ce que la passerelle a pu y ecrire APRES la migration n'est pas reporte sur l'ancienne base.
"@
Write-Utf8NoBom -Path (Join-Path $Evidence "rollback.txt") -Text $rollback
Say "rollback ecrit : $(Join-Path $Evidence 'rollback.txt')"

# Journaux : seules les lignes ecrites APRES l'arret comptent. Les offsets sont pris juste apres
# l'arret (voir plus bas) : les descripteurs du bot y sont fermes.
$LogGw = "gateway.log"
$LogErr = "errors.log"
$LogDiag = "gateway-exit-diag.log"
$gwOffset = 0; $errOffset = 0; $diagOffset = 0

# Retour a l'etat d'avant, en cas d'echec APRES l'arret : ancienne base remise en
# place, lien retire (un lien symbolique seulement, jamais un fichier), conteneur
# relance SANS le volume. Sans cela, un echec laisse le bot arrete.
function Restore-OldLayout {
    # Un repli n'a pas le droit d'echouer sur un avertissement : sous PowerShell 5.1, `2>$null`
    # sur une commande native qui ecrit sur stderr leve une erreur terminante avec "Stop".
    $ErrorActionPreference = "Continue"
    Write-Host "  RETOUR A L'ETAT D'AVANT : ancienne base remise en place, conteneur sans le volume"
    docker rm -f $ContainerName 2>$null | Out-Null
    docker run --rm --entrypoint sh -v "${VolumePath}:${DataMount}" $Image -c "test -L '$DataMount/state.db' && rm '$DataMount/state.db'" 2>$null | Out-Null
    if ($Old -and (Test-Path -LiteralPath $Old)) { Move-Item -LiteralPath $Old -Destination $Live -Force }
    $prevRestore = Join-Path $VolumePath "restore-config.sh.pre-migration-$Stamp"
    if (Test-Path -LiteralPath $prevRestore) { Copy-Item -LiteralPath $prevRestore -Destination (Join-Path $VolumePath "restore-config.sh") -Force }
    docker run -d --name $ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 `
        -v "${VolumePath}:${DataMount}" $Image gateway run | Out-Null
    Say ("conteneur relance sans le volume (code " + $LASTEXITCODE + ")")
}
$Old = $null

# --- 1b. Filet : TOUTE erreur apres l'arret remet le bot en marche -------------------------
# Mesure 26/12 (tir 2) : une exception non prevue apres l'arret a laisse le conteneur
# arrete, aucun `throw` ne passant par un repli. `$Stopped` : le conteneur a ete arrete par CE
# script. `$OldMoved` : l'ancienne base a deja ete renommee -- alors seul le retour arriere
# complet convient (un lien pendu sur un conteneur sans le volume = base vide au demarrage).
$Stopped = $false
$OldMoved = $false
function Restore-AfterStop {
    $ErrorActionPreference = "Continue"
    try {
        if ($OldMoved) { Restore-OldLayout; return }
        $id = "$(docker inspect --format '{{.Id}}' $ContainerName 2>$null)".Trim()
        if ($id) {
            $running = "$(docker inspect --format '{{.State.Running}}' $ContainerName 2>$null)".Trim()
            if ($running -ne "true") {
                docker start $ContainerName | Out-Null
                Say ("REPLI : conteneur relance SANS le volume (code " + $LASTEXITCODE + ") - ancienne base intacte a sa place")
            } else { Say "REPLI : conteneur deja en cours - rien a faire" }
        } else {
            docker run -d --name $ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 `
                -v "${VolumePath}:${DataMount}" $Image gateway run | Out-Null
            Say ("REPLI : conteneur absent, recree SANS le volume (code " + $LASTEXITCODE + ") - ancienne base intacte")
        }
    } catch { Write-Host ("!!! LE REPLI A ECHOUE : " + $_.Exception.Message + " -- relancer le conteneur a la main (rollback.txt)") }
}
trap {
    $msg = $_.Exception.Message
    Write-Host ""
    Write-Host ("!!! ERREUR : " + $msg)
    Write-Host ("!!!    ligne " + $_.InvocationInfo.ScriptLineNumber + " : " + "$($_.InvocationInfo.Line)".Trim())
    try {
        Write-Utf8NoBom -Path (Join-Path $Evidence "failure.txt") -Text (@(
            "timestamp=" + (Get-Date).ToUniversalTime().ToString("o")
            "error=$msg"
            "line=" + $_.InvocationInfo.ScriptLineNumber
            "container_stopped_by_script=$Stopped"
            "old_base_moved=$OldMoved"
        ) -join "`n")
    } catch { }
    if ($Stopped) { Restore-AfterStop }
    exit 1
}

# --- 1c. Gardien : si CE processus est tue apres l'arret, lui relance le bot ----------------
# Un `trap` ne s'execute pas sur un processus tue. Le gardien est un processus detache qui
# attend la fin de ce processus, puis remet le bot en marche sur l'etat d'avant.
$GuardianScript = Join-Path $PSScriptRoot "hermes-migration-guardian.ps1"
if (Test-Path -LiteralPath $GuardianScript) {
    $gArgs = @("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", "`"$GuardianScript`"",
        "-ContainerName", $ContainerName, "-ScriptPid", "$PID", "-Evidence", "`"$Evidence`"", "-Image", $Image,
        "-VolumePath", "`"$VolumePath`"", "-DataMount", $DataMount, "-Stamp", $Stamp)
    $g = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $gArgs -WindowStyle Hidden -PassThru
    Say ("gardien lance : pid " + $g.Id + " (journal : " + (Join-Path $Evidence "guardian.log") + ")")
} else {
    Say "ATTENTION : gardien introuvable ($GuardianScript) - aucun repli si ce processus est tue apres l'arret"
}

Step "arret du conteneur (SIGTERM, drainage)"
docker stop -t 120 $ContainerName | Out-Null
if ($LASTEXITCODE -ne 0) { throw "docker stop a echoue : l'ancienne base n'a pas ete touchee." }
$Stopped = $true
Say "conteneur arrete"

# Offsets des journaux, pris APRES l'arret : les descripteurs du bot sont fermes (ses lignes de
# fermeture ne comptent pas comme neuves) et la longueur vient d'une poignee ouverte.
$gwOffset = Get-FileLength -Path (Join-Path $VolumePath "logs\$LogGw")
$errOffset = Get-FileLength -Path (Join-Path $VolumePath "logs\$LogErr")
$diagOffset = Get-FileLength -Path (Join-Path $VolumePath "logs\$LogDiag")
Say ("journaux a l'arret (octets) : " + $LogGw + "=" + $gwOffset + ", " + $LogErr + "=" + $errOffset + ", " + $LogDiag + "=" + $diagOffset)

# --- 3. Volume + copie -------------------------------------------------------------------
Step "creation du volume $StateVolume"
docker volume create $StateVolume | Out-Null
if ($LASTEXITCODE -ne 0) { throw "docker volume create a echoue." }

# Un -wal appartient a la base pour laquelle il a ete ecrit : rejoue sur une copie fraiche, il
# ecraserait des pages plus recentes. Ceux d'une copie precedente sont ecartes (deplaces, dates),
# jamais supprimes.
# NB : aucun guillemet double DANS cette commande. Mesure 26/12 18:45Z : sous Windows PowerShell 5.1
# (le lanceur du tireur), un argument -c contenant des espaces ET des guillemets doubles internes arrive
# TRONQUE a sh (`Syntax error: end of file unexpected`) ; sous pwsh 7 il passe : une repetition lancee
# sous pwsh 7 ne voit donc pas ce defaut.
$staleCmd = 'for s in state.db-wal state.db-shm; do if [ -e {0}/$s ]; then mv {0}/$s {0}/$s.stale-{1} && echo ecarte : $s; fi; done; ls -la {0}' -f $StateMount, $Stamp
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" $Image -c $staleCmd
if ($LASTEXITCODE -ne 0) {
    docker start $ContainerName | Out-Null
    throw "Le volume $StateVolume n'est pas lisible : conteneur relance (l'ancienne base est intacte)."
}

Step "copie de state.db vers $StateMount (source fermee = copie coherente)"
# Le gateway tourne en uid 10000 (s6-setuidgid hermes) : le DOSSIER du volume doit etre
# writable par lui, sinon la creation de state.db-wal / -shm echoue et la base s'ouvre mal.
$copyCmd = "cp '$DataMount/state.db' '$StateMount/state.db' && chown 10000:10000 '$StateMount' && chmod 770 '$StateMount' && chown 10000:10000 '$StateMount/state.db' && chmod 660 '$StateMount/state.db' && ls -la '$StateMount'"
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${VolumePath}:${DataMount}" $Image -c $copyCmd
if ($LASTEXITCODE -ne 0) {
    # Le conteneur est arrete depuis l'etape 2 : on ne laisse pas le bot arrete.
    docker start $ContainerName | Out-Null
    throw "La copie a echoue : l'ancienne base est intacte, conteneur relance."
}
Say "copie faite"

# --- 4. Preuves sur la copie --------------------------------------------------------------
Step "preuves : sha256 source / copie, integrite, lignes par table (sur la COPIE)"
$srcHash = Get-Sha256Hex -Path $Live
$copyHash = (docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" $Image -c "sha256sum '$StateMount/state.db' | cut -d' ' -f1").Trim()
Say "sha256 source : $srcHash"
Say "sha256 copie  : $copyHash"
if ($srcHash -ne $copyHash) {
    docker start $ContainerName | Out-Null
    throw "Les empreintes different : la copie n'est pas fidele. L'ancienne base est intacte, conteneur relance."
}
Write-Utf8NoBom -Path (Join-Path $Evidence "sha256.txt") -Text "source $srcHash`ncopy   $copyHash`n"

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
Write-Utf8NoBom -Path $probeFile -Text $probePy
$probeOut = (docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${Evidence}:/work" $Image -c "python3 /work/probe.py '$StateMount/state.db'")
if (-not $probeOut) {
    docker start $ContainerName | Out-Null
    throw "La sonde sur la copie n'a rien rendu : migration interrompue, conteneur relance (l'ancienne base est intacte)."
}
Say "sonde : $probeOut"
Write-Utf8NoBom -Path (Join-Path $Evidence "probe-before.json") -Text $probeOut
if ($probeOut -notmatch '"integrity":\s*\[\s*"ok"') {
    docker start $ContainerName | Out-Null
    throw "integrity_check sur la copie : $probeOut"
}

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
Write-Utf8NoBom -Path $walFile -Text $walPy
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${Evidence}:/work" $Image -c "python3 /work/wal.py '$StateMount/state.db'"
if ($LASTEXITCODE -ne 0) {
    docker start $ContainerName | Out-Null
    throw "La conversion WAL a echoue : conteneur relance (l'ancienne base est intacte)."
}
$hdr = (docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" $Image -c "head -c 20 '$StateMount/state.db' | od -An -tu1 | tr -s ' '").Trim()
Say "en-tete de la copie (octets 18-19 = 2 => WAL) : $hdr"

# --- 6. Ancienne base renommee + lien --------------------------------------------------
Step "renommage de l'ancienne base (conservee 7 jours) + pose du lien"
$Old = Join-Path $VolumePath "state.db.pre-migration-$Stamp"
Move-Item -LiteralPath $Live -Destination $Old
$OldMoved = $true
Say "ancienne base : $Old"
# Aucune suppression ici : le lien n'est pose QUE si rien n'existe a cet emplacement
# (ni fichier, ni lien, meme pendant). Un emplacement occupe = echec = retour arriere.
# REFUS 1 (voir en tete) : l'ouvreur du store n'accepte ce lien que s'il appartient a l'uid de la
# passerelle. Pose par root, il est rendu a hermes (lchown sur le lien seul) ; la porte 6c le
# verifie avec le predicat de l'image avant toute recreation.
$linkCmd = "test ! -e '$DataMount/state.db' && test ! -L '$DataMount/state.db' && ln -s '$StateMount/state.db' '$DataMount/state.db' && chown -h ${HermesUid}:${HermesGid} '$DataMount/state.db' && ls -lan '$DataMount/state.db'"
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${VolumePath}:${DataMount}" $Image -c $linkCmd
if ($LASTEXITCODE -ne 0) {
    # Le repli (retour arriere complet) est fait par le `trap`, une seule fois.
    throw "Le lien n'a pas ete pose : retour a l'etat d'avant (ancienne base remise en place, conteneur relance sans le volume)."
}
Say "lien pose : $DataMount/state.db -> $StateMount/state.db, rendu a l'uid ${HermesUid}"

# --- 6a. Correctif 20261226 depose sur le volume (applique au boot : section 8d-bis) -------
# REFUS 2 (voir en tete) : sans lui, la passerelle refuse un store dont le dossier resolu n'est
# pas le home. L'ancienne copie deployee, s'il y en a une, est conservee.
$HotfixDir = Join-Path $VolumePath "roosync-hotfixes\20261226"
New-Item -ItemType Directory -Path $HotfixDir -Force | Out-Null
$HotfixLive = Join-Path $HotfixDir "run_runtime.py"
if (Test-Path -LiteralPath $HotfixLive) { Copy-Item -LiteralPath $HotfixLive -Destination "$HotfixLive.pre-migration-$Stamp" -Force }
[System.IO.File]::WriteAllBytes($HotfixLive, $hc.ToArray())
$HotfixLiveSha = Get-Sha256Hex -Path $HotfixLive
if ($HotfixLiveSha -ne $HotfixSha) { throw "Le correctif depose sur le volume a pour sha256 $HotfixLiveSha (attendu $HotfixSha) : retour a l'etat d'avant." }
Say "correctif depose : $HotfixLive (sha256 $($HotfixLiveSha.Substring(0, 16)))"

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

# --- 6c. PORTE : l'ouvreur REEL de l'image accepte-t-il ce lien, sous l'uid de la passerelle ? --
# Mesure 26/12 (tir 3) : le conteneur a ete recree sur un lien que l'ouvreur refusait ; la
# passerelle a plante 36 fois et le repli n'est venu qu'a 900 s. Ici, conteneur ARRETE, on demande
# a l'image elle-meme : (1) son predicat sur le lien (`_is_operator_store_link`, celui de
# l'ouvreur) ; (2) une ouverture PUIS une fermeture reelles du store a travers le lien -- celles
# d'une commande CLI lancee bot arrete. Un echec = retour arriere immediat.
$gateSh = @'
#!/bin/sh
# PORTE de la migration (hermes-migrate-state-db-volume.ps1, etape 6c). Ce conteneur auxiliaire rejoue
# ce que le boot fera vraiment -- dans SA couche, conteneur de production ARRETE : le boot applique le
# correctif par la section 8d-bis du restore script depose (cont-init tourne en root), puis la passerelle
# (uid hermes) ouvre le store a travers le lien. Rien n'est ecrit sur le volume /opt/data.
DATA="$1"; STATE="$2"; PRE_SHA="$3"; HF_SHA="$4"; RR=/opt/hermes/gateway/run_runtime.py
echo "== restore script depose : syntaxe + marqueurs"
if ! bash -n "$DATA/restore-config.sh"; then
    echo "PORTE REFUSEE : bash -n a echoue sur $DATA/restore-config.sh (le boot le rejoue sous set -e)"
    exit 10
fi
if ! grep -q '^# 8d-bis' "$DATA/restore-config.sh" || ! grep -q '^_hf_apply2 run_runtime.py ' "$DATA/restore-config.sh"; then
    echo "PORTE REFUSEE : section 8d-bis absente du restore script depose"
    exit 10
fi
echo "bash -n : OK ; section 8d-bis presente"
echo "== repetition de la section 8d-bis (texte du script depose) sur le fichier de l'image de CE conteneur"
HF2_BLOCK=$(sed -n '/^# 8d-bis/,/^_hf_apply2 run_runtime.py /p' "$DATA/restore-config.sh")
if [ -z "$HF2_BLOCK" ]; then
    echo "PORTE REFUSEE : bloc 8d-bis illisible dans le restore script depose"
    exit 10
fi
DATA="$DATA" eval "$HF2_BLOCK"
RR_NOW=$(sha256sum "$RR" | cut -d' ' -f1)
echo "sha256 de $RR apres application : $RR_NOW"
if [ "$RR_NOW" != "$HF_SHA" ]; then
    echo "PORTE REFUSEE : le correctif 20261226 ne s'est pas applique (sha256 $RR_NOW, attendu $HF_SHA, avant correctif $PRE_SHA)"
    exit 7
fi
echo "== porte sous l'uid de la passerelle"
exec /command/s6-setuidgid hermes python3 /work/gate.py "$DATA/state.db" "$STATE/state.db" "$DATA" "$PRE_SHA" "$HF_SHA"
'@
$gatePy = @'
import os, sys
sys.stderr = sys.stdout
link, target, data, pre_sha, hf_sha = sys.argv[1:6]
sys.path.insert(0, "/opt/hermes")
os.chdir("/opt/hermes")
os.environ["HERMES_HOME"] = data
from pathlib import Path
p = Path(link)
try:
    st = os.lstat(p)
    ts = os.stat(p)
except OSError as e:
    print("PORTE REFUSEE : lien ou cible illisible : %s" % e)
    sys.exit(3)
if os.path.realpath(str(p)) != os.path.realpath(target):
    print("PORTE REFUSEE : le lien resout vers %s, attendu %s" % (os.path.realpath(str(p)), target))
    sys.exit(3)
try:
    from persistence.sqlite._state.dbfile import _is_operator_store_link
    ok = _is_operator_store_link(p, st)
except Exception as e:
    print("PORTE REFUSEE : predicat de l'image introuvable : %s: %s" % (type(e).__name__, e))
    sys.exit(4)
print("PORTE : uid=%d lien_uid=%d cible_uid=%d predicat_ouvreur=%s" % (os.geteuid(), st.st_uid, ts.st_uid, ok))
if not ok:
    print("PORTE REFUSEE : l'ouvreur du store refuse ce lien (lien et cible doivent appartenir a l'uid %d)" % os.geteuid())
    sys.exit(3)
# Le module TEL QUE le boot le laissera dans l'image : gate.sh vient d'y appliquer la section 8d-bis.
# Charge seul (pas d'import du paquet gateway : aucune passerelle ne demarre ici).
t = Path("/opt/hermes/gateway/run_runtime.py")
try:
    src = t.read_text(encoding="utf-8")
    ns = {"__name__": "hf26_gate_run_runtime", "__file__": str(t)}
    exec(compile(src, str(t), "exec"), ns)
    trusted = bool(ns["_hf26_operator_store_link"](p))
except Exception as e:
    print("PORTE REFUSEE : le module gateway/run_runtime.py de l'image n'est pas chargeable ou sans _hf26_operator_store_link : %s: %s" % (type(e).__name__, str(e)[:200]))
    sys.exit(7)
print("PORTE : marque du correctif dans l'image : %s ; controle d'autorite : ce store est reconnu comme lien de l'operateur = %s" % ("oui" if "HOTFIX (seat/ai-01, 2026-12-26)" in src else "NON", trusted))
if not trusted:
    print("PORTE REFUSEE : le controle d'autorite de l'image refuserait ce store (dossier resolu != home)")
    sys.exit(7)
try:
    from persistence_assembly import open_persistence, profile_scope
    handle = open_persistence(profile_scope(home=Path(data)), eager=True)
    handle.close()
except Exception as e:
    print("PORTE REFUSEE : ouverture du store a travers le lien : %s: %s" % (type(e).__name__, str(e)[:200]))
    sys.exit(5)
with open(p, "rb") as f:
    f.seek(16)
    b = f.read(4)
print("PORTE : ouverture puis fermeture du store OK par le lien ; en-tete octets 18-19 = %d %d" % (b[2], b[3]))
if (b[2], b[3]) != (2, 2):
    print("PORTE REFUSEE : la copie n'est pas en WAL")
    sys.exit(6)
print("PORTE : OK")
'@
Write-Utf8NoBom -Path (Join-Path $Evidence "gate.sh") -Text ($gateSh -replace "`r", "")
Write-Utf8NoBom -Path (Join-Path $Evidence "gate.py") -Text $gatePy
$gateOut = (docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${VolumePath}:${DataMount}" -v "${Evidence}:/work:ro" $Image -c "sh /work/gate.sh '$DataMount' '$StateMount' '$RunRuntimePreSha' '$HotfixSha'" | Out-String)
$gateRc = $LASTEXITCODE
Write-Utf8NoBom -Path (Join-Path $Evidence "gate.txt") -Text ("exit=" + $gateRc + "`n" + $gateOut)
Say ("porte : " + ($gateOut.Trim() -replace "\r?\n", " | "))
if ($gateRc -ne 0 -or $gateOut -notmatch 'PORTE : OK') {
    throw "PORTE REFUSEE (code $gateRc) : le boot refuserait la disposition posee. Retour a l'etat d'avant. Derniere ligne : $(($gateOut.Trim() -split '\r?\n')[-1])"
}

# --- 7. Recreation du conteneur ---------------------------------------------------------
Step "recreation du conteneur avec le volume en plus"
docker rm $ContainerName | Out-Null
docker run -d --name $ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 `
    -v "${VolumePath}:${DataMount}" -v "${StateVolume}:${StateMount}" $Image gateway run | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "Le conteneur n'a pas demarre avec le volume : retour a l'etat d'avant (conteneur relance sans le volume)."
}
Say "conteneur demarre"

# --- 8. Verifications -------------------------------------------------------------------
# Seules les lignes ecrites APRES l'arret comptent : une ligne "Starting Hermes Gateway"
# d'un boot anterieur ne prouve rien. Temps mesure sur ce siege (24/12) : 6 min du
# `docker run` au `gateway.start` (cont-init sur 9p), puis ~2 min jusqu'a "Starting
# Hermes Gateway", puis ~1 min jusqu'au cron ; Telegram peut arriver par reprise en
# arriere-plan (08:46:25Z -> 08:48:33Z).
Step "attente de la passerelle (lignes ecrites apres le redemarrage)"
$deadline = (Get-Date).AddSeconds($GatewayWaitSeconds)
$up = $false; $telegram = $false; $crashes = @()
# Une entree `asyncio.run.exception` du journal de sortie : la ligne JSON porte le tag puis `exc_repr`.
$rxCrash = '"tag":\s*"asyncio\.run\.exception"[^\r\n]*?"exc_repr":\s*"((?:[^"\\]|\\.)*?)"'
while ((Get-Date) -lt $deadline) {
    $newGw = Get-NewLogTextInCtn -Name $LogGw -Offset $gwOffset
    if ($newGw -match "Cron scheduler will tick") { $up = $true }
    if ($newGw -match "Telegram polling confirmed healthy") { $telegram = $true }
    if ($up -and $telegram) { break }
    if (-not $up) {
        # Retour arriere TOT (mesure 26/12, tir 3 ; proposition de Maintenance) : une passerelle qui
        # leve deux exceptions non rattrapees apres sa recreation est en boucle -- le tir 3 en a leve
        # 36 en 14 min, le repli n'est venu qu'a la borne. Un demarrage sain n'en leve aucune
        # (mesure 26/12 18:04Z : 0 sur les 108 autres demarrages du journal).
        $newDiag = Get-NewLogTextInCtn -Name $LogDiag -Offset $diagOffset
        $crashes = @([regex]::Matches($newDiag, $rxCrash) | ForEach-Object {
            $c = $_.Groups[1].Value
            if ($c.Length -gt 200) { $c.Substring(0, 200) } else { $c }
        })
        if ($crashes.Count -ge 2) {
            throw ("La passerelle a leve " + $crashes.Count + " exceptions non rattrapees apres sa recreation (premiere : " + $crashes[0] + ") : retour a l'etat d'avant. Lire gateway.log, errors.log, gateway-exit-diag.log.")
        }
    }
    Start-Sleep -Seconds 15
}
if (-not $up) {
    throw "La passerelle n'a pas atteint son ordonnanceur cron en $GatewayWaitSeconds s : retour a l'etat d'avant. Lire gateway.log, errors.log, gateway-exit-diag.log."
}
Say ("passerelle : ordonnanceur cron atteint" + $(if ($telegram) { ", Telegram sain" } else { " ; Telegram PAS encore confirme (reprise en arriere-plan)" }))

# Stabilite : le processus declare proprietaire (gateway.lock) est vivant 30 s plus tard.
Start-Sleep -Seconds 30
$lockPid = $null
$lockText = Get-NewLogText -Path (Join-Path $VolumePath "gateway.lock") -Offset 0
if ($lockText -match '"pid":\s*(\d+)') { $lockPid = $Matches[1] }
$ownerAlive = $false
if ($lockPid) {
    docker exec $ContainerName test -e "/proc/$lockPid" 2>$null | Out-Null
    $ownerAlive = ($LASTEXITCODE -eq 0)
}
Say "proprietaire declare (gateway.lock) : pid $lockPid, vivant : $ownerAlive"

# Exceptions non rattrapees depuis la recreation, relues une derniere fois apres la stabilite : celles
# d'APRES l'atteinte de l'ordonnanceur comptent aussi dans le bilan.
$crashesFinal = @([regex]::Matches((Get-NewLogTextInCtn -Name $LogDiag -Offset $diagOffset), $rxCrash))
Say "exceptions non rattrapees de la passerelle depuis la recreation : $($crashesFinal.Count) (retour arriere automatique a partir de 2 avant l'ordonnanceur)"

$mode2 = (docker exec $ContainerName sh -c "head -c 20 '$DataMount/state.db' | od -An -tu1 | tr -s ' '").Trim()
Say "en-tete de la base vue du conteneur (octets 18-19 = 2 => WAL) : $mode2"
$resolved = (docker exec $ContainerName sh -c "readlink -f '$DataMount/state.db'").Trim()
Say "chemin resolu par le conteneur : $resolved"
$writeOk = (docker exec --user 10000:10000 $ContainerName sh -c "touch '$StateMount/.writeprobe' && rm -f '$StateMount/.writeprobe' && echo OK").Trim()
Say "ecriture du dossier $StateMount en uid 10000 : $writeOk"

# Preuve 1 - ce que LE PROCESSUS passerelle tient ouvert : en WAL il tient state.db-wal
# (et -shm) ; en DELETE il n'y a pas de -wal (mesure avant, 24/12 : 2 x /opt/data/state.db).
# Sous l'uid 10000, le sien : sans CAP_SYS_PTRACE, root voit les descripteurs mais pas
# leur cible (mesure : sortie vide en root).
$fdScript = 'for p in /proc/[0-9]*; do if ls -l $p/fd 2>/dev/null | grep -q state.db; then echo pid $(basename $p); ls -l $p/fd 2>/dev/null | grep state.db | awk ''{print $NF}'' | sort | uniq -c; fi; done'
$fdOut = (docker exec --user 10000:10000 $ContainerName sh -c $fdScript | Out-String).Trim()
Say "fichiers de la base tenus ouverts par les processus :"
Write-Host $fdOut
$walFiles = (docker exec $ContainerName sh -c "ls -la '$StateMount' | grep state.db").Trim()
Say "dossier $StateMount :"
Write-Host $walFiles

# Preuve 2 - l'avertissement que la passerelle ecrit a chaque ouverture d'une base sur
# un montage cross-VM (sqlite_support, mesure le 24/12 a 08:45Z). Apres migration il doit
# disparaitre pour state.db et RESTER pour les bases non migrees (temoin positif).
$newErr = Get-NewLogTextInCtn -Name $LogErr -Offset $errOffset
$rx = '(?m)^\S+ \S+ WARNING hermes_state: (?<label>[^:]+): database directory is on a cross-VM filesystem'
$labels = @([regex]::Matches($newErr, $rx) | ForEach-Object { $_.Groups['label'].Value } | Sort-Object -Unique)
$stateWarned = $labels -contains "state.db"
Say ("avertissements cross-VM du nouveau boot : " + $(if ($labels.Count) { $labels -join " | " } else { "(aucun)" }))
$walHeld = $fdOut -match 'state\.db-wal'
$walSeen = ($resolved -eq "$StateMount/state.db") -and (-not $stateWarned) -and $labels.Count -gt 0 -and $walHeld -and $ownerAlive

# Le lien est-il a la passerelle, le correctif a-t-il ete applique au boot ?
$linkUid = (docker exec $ContainerName sh -c "stat -c %u '$DataMount/state.db'" | Out-String).Trim()
$hfMarkers = (docker exec $ContainerName sh -c "grep -c 'HOTFIX (seat/ai-01, 2026-12-26)' /opt/hermes/gateway/run_runtime.py" | Out-String).Trim()
Say "lien vu du conteneur : proprietaire uid $linkUid (passerelle : uid $HermesUid) ; marque du correctif dans gateway/run_runtime.py : $hfMarkers ligne(s)"

$verdict = if ($walSeen) { "WAL VU PAR LA PASSERELLE" } else { "NON PROUVE (le bot tourne ; ne pas presenter la contention comme reparee)" }
Write-Utf8NoBom -Path (Join-Path $Evidence "after.txt") -Text (@(
    "timestamp=$Stamp"
    "container=$ContainerName"
    "image=$Image"
    "volume=$StateVolume"
    "link=$DataMount/state.db -> $StateMount/state.db"
    "gateway_uid=$HermesUid"
    "link_uid=$linkUid"
    "hotfix_20261226_marker_lines=$hfMarkers"
    "store_exceptions_after_recreate=$($crashesFinal.Count)"
    "resolved=$resolved"
    "old_base=$Old"
    "gateway_scheduler_up=$up"
    "telegram_healthy=$telegram"
    "owner_pid=$lockPid"
    "owner_alive=$ownerAlive"
    "header=$mode2"
    "write_probe_uid10000=$writeOk"
    "cross_vm_warned_labels=$($labels -join ',')"
    "state_db_cross_vm_warned=$stateWarned"
    "gateway_holds_wal=$walHeld"
    "verdict=$verdict"
) -join "`n")

Write-Host ""
Write-Host "=== VERDICT : $verdict ==="
Write-Host "  preuves   : $Evidence"
Write-Host "  base ouverte par les processus :"
Write-Host $fdOut
Write-Host "  dossier du volume :"
Write-Host $walFiles
Write-Host "  avertissements cross-VM du nouveau boot : $(if ($labels.Count) { $labels -join ', ' } else { '(aucun)' })"
Write-Host "  ancienne base conservee : $Old (7 jours)"
Write-Host "  retour arriere manuel : $(Join-Path $Evidence 'rollback.txt')"
if (-not $walSeen) {
    Write-Host "  WAL NON PROUVE : le bot tourne sur le volume natif mais rien n'etablit qu'il y utilise WAL."
    Write-Host "  Decision a l'operateur dans le meme tour : garder, ou retour arriere (rollback.txt)."
}
