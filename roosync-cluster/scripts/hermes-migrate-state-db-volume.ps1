# hermes-migrate-state-db-volume.ps1 - Tir de la migration de `state.db` hors du montage 9p
#
# Pourquoi (mesure, 23-24/12) : la base fait 1,3 Go sur le montage Windows (9p/drvfs),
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
#     de Maintenance) : en repetition, la variante ELOOP est repliee par le script en 96 s, quand
#     le tir 3 avait attendu ses 900 s avant de se replier ; duree non mesuree sur le siege de
#     production, dont le demarrage est plus lent ;
#   - les journaux de la passe de verification sont lus DANS le conteneur : la vue de l'hote peut
#     rester en retard sur un fichier tenu ouvert (mesure 26/12 16:58Z) ;
#   - les sidecars d'une copie PRECEDENTE du volume (-wal, -shm) sont ecartes avant la copie : un
#     -wal rejoue sur une copie fraiche ecraserait des pages plus recentes ;
#   - preconditions sans geste : sha256 du fichier d'image a corriger, du correctif, marqueurs du
#     restore script, uid de la passerelle.
#
# Durci le 27/12 pour le tir 4 - conditions posees par le coordinateur (roo-extensions #5843 :
# la lane qui tire ecrit les trois preuves avant la coupe). En -Apply le script refuse de
# demarrer, et refuse encore a l'instant d'arret, tant que l'une manque :
#   (i)  PAUSES QUI SURVIVENT A L'ARRET. Mesure 27/12 : la section 5 du restore script, jouee a
#        chaque boot, remet en service tout job en pause dont `paused_reason` ne commence pas par
#        `operator-hold:` -- c'est elle qui a efface les pauses du 26/12 au boot suivant le repli.
#        Le script exige ces pauses sur les jobs longs (-HoldJobIds), posees par la lane cible
#        (hermes-hold-jobs.ps1), les relit apres le redemarrage (preuve `holds_survived_stop`),
#        les leve en fin de tir reussi (sauf -KeepHolds), apres un retour arriere, et apres un
#        refus avant l'arret (rien n'est alors laisse en place) ;
#   (ii) BOITE DE LA LANE CIBLE LUE AVANT LE GESTE. La raison des pauses porte `inbox-lu=<UTC>`
#        (instant de la derniere lecture de sa boite, atteste par la lane cible). Le script relit
#        la boite de la lane cible par le bus (lecture seule, `as:` d'une lane de confiance) : une
#        lettre du tireur, ou HIGH/URGENT, plus recente que cet instant = refus. Bus illisible,
#        ou boite rendue differente de la lane cible = refus ;
#   (iii) OUVREUR REEL TESTE. -OpenerProof : le fichier de resultat d'une repetition reussie sur
#        la vraie image (hermes-migration-rehearsal.ps1), portant le sha256 de CE script et l'id
#        de CETTE image -- la preuve est liee au TEXTE du script et a l'image. Le sha256 est celui
#        du texte SANS ses retours chariot : le depot impose `*.ps1 text eol=crlf` (.gitattributes),
#        un checkout neuf porte donc des CRLF ou la copie de travail de la lane porte des LF --
#        memes caracteres, autres octets (mesure 27/12 03:10Z : i/lf w/lf, attr eol=crlf). La
#        preuve suit le script, pas l'agencement de fins de ligne d'un checkout.
#        La repetition elle-meme (-Rehearsal, refuse sur le siege de production) est ce qui la produit.
# Le texte qu'une passe ecrit pour `sh` (gate.sh) est ecrit sans ses CR ; celui qu'elle ecrit pour
# python (probe.py, wal.py, gate.py) supporte les deux fins de ligne.
#
# Lisibilite au moment du tir (mesure 27/12, serie de 02:30Z) : la ligne de levee d'une pause
# portait 600 caracteres de bruit par job. L'image ecrit un avertissement sur sa sortie erreur a
# chaque appel de son CLI ; sous Windows PowerShell 5.1, `2>&1` en fait des ErrorRecord. La ligne
# ne garde plus que la sortie standard et le code ; la sortie erreur n'est jointe qu'a un code non nul.
#
# Reluse des montages d'un conteneur recree (mesure 27/12, serie de 03:12Z) : Docker Desktop rend
# une source Windows tantot `C:\chemin`, tantot sa forme interne `/run/desktop/mnt/host/c/chemin`
# (intermittent). Les deux sont ramenees a la forme Windows avant comparaison ; le refus reste
# entier pour tout autre dossier. Mesure : 2 recreations correctes refusees sur 4 dans la serie de
# 03:12Z ; sur les 15 recreations du chemin de migration faites avant ce correctif, 13 avaient rendu
# la forme Windows et 2 la forme VM. La ligne "conteneur demarre" porte la forme RENTREE par Docker
# et la forme comparee : l'evidence d'un tir dit laquelle Docker a rendue.
# Un mutex nomme : deux lancements simultanaires feraient deux arrets.
#
# Usage :
#   .\hermes-migrate-state-db-volume.ps1            # plan, rien n'est arrete ; dit ce qu'il reste a satisfaire
#   .\hermes-migrate-state-db-volume.ps1 -Apply -OpenerProof <fichier de resultat d'une repetition reussie>
#                                                  # le geste : refuse de demarrer (et refuse a l'instant d'arret)
#                                                  # tant qu'une des trois conditions du tir 4 manque
# Protocole du tir 4 (roo-extensions #5843) :
#   1. repetition sur copie de travail : hermes-migration-rehearsal.ps1 -Apply -Variant ok
#      -> rehearsal-result.txt (variant, verdict, sha256 du script, id de l'image) ;
#   2. le tireur nomme T (>= 10 min) a la lane cible ; la lane cible lit SA boite, pose les pauses
#      (hermes-hold-jobs.ps1 -Action pose -InboxLu <instant de sa lecture>), les relit, et ecrit au
#      tireur: pauses posees ;
#   3. a partir de la, le tireur n'ecrit PLUS rien a la lane cible avant le verdict : toute lettre du
#      tireur (ou HIGH/URGENT) plus recente que la lecture attestee annule le tir, par construction ;
#   4. le tireur lance -Apply -OpenerProof <fichier>. Sans les pauses posees : refus, rien n'est arrete.
param(
    [switch]$Apply,
    [string]$ContainerName = "hermes",
    [string]$VolumePath = "",
    [string]$StateVolume = "hermes-state",
    [string]$StateMount = "/opt/state",
    [string]$DataMount = "/opt/data",
    [string]$BackupRoot = "",
    [int]$QuietWaitSeconds = 2400,
    [int]$GatewayWaitSeconds = 900,
    [string[]]$HoldJobIds = @("hermes-pr-review-ai01", "99adb22edff5", "hermes-cluster-tour-ai01"),
    [switch]$KeepHolds,
    [string]$TargetLane = "myia-ai-01:hermes-agent",
    [string]$LauncherLane = "myia-ai-01:Maintenance",
    [string]$BusUrl = "http://127.0.0.1:9090/roo-state-manager/mcp",
    [string]$OpenerProof = "",
    [int]$OpenerProofMaxAgeHours = 72,
    [int]$HoldMaxAgeMinutes = 120,
    [switch]$Rehearsal
)

$ErrorActionPreference = "Stop"
# Les ids des jobs longs sont inseres tels quels dans une commande shell (levee des pauses) :
# seuls les caracteres d'un id de job du bot y sont admis.
foreach ($id in $HoldJobIds) {
    if ("$id" -notmatch '^[A-Za-z0-9_.-]+$') { throw "HoldJobIds : id refusable dans une commande shell : '$id' - rien n'est fait." }
}
if ($HoldJobIds.Count -eq 0) { throw "HoldJobIds : la liste des jobs longs a mettre en pause est vide - rien n'est fait." }
# Un seul script a la fois sur un meme conteneur : deux lancements simultanaires (une relance
# pendant l'attente d'un moment calme) feraient deux arrets. Un mutex abandonne (processus tue)
# est pris comme libre.
$Mutex = New-Object System.Threading.Mutex($false, "Global\hermes-state-db-migration-$ContainerName")
$ownsMutex = $false
try { $ownsMutex = $Mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $ownsMutex = $true }
if (-not $ownsMutex) { throw "Une autre instance de ce script travaille deja sur $ContainerName : rien n'est fait." }
# La repetition produit la preuve d'ouvreur, elle ne peut pas l'exiger : l'exemption vaut sur une
# copie de travail seulement -- jamais sur le siege de production.
$RehearsalOk = $false
if ($Rehearsal) {
    $prodHome = "$env:USERPROFILE\.hermes"
    if ($ContainerName -eq "hermes" -or $VolumePath.TrimEnd('\') -ieq $prodHome.TrimEnd('\')) {
        throw "-Rehearsal est refuse sur le siege de production (conteneur hermes / $prodHome) : la condition (iii) s'y applique."
    }
    $RehearsalOk = $true
}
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
    $py = "import sqlite3;c=sqlite3.connect(r'file:${VolumePath}\cron\executions.db?mode=ro',uri=True);" +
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

# --- Conditions du tir 4 (roo-extensions #5843) ---------------------------------------------
# Ce bloc lit sans rien modifier : jobs.json (le fichier du planificateur, jamais la base), le
# jeton du bus (lu, jamais affiche), la boite de la lane cible (lue, jamais marquee). Seule
# `Resume-Holds` agit : elle leve les pauses par l'interface du bot lui-meme.

# Un instant UTC, quelle que soit sa forme : texte ISO 8601 (le JSON du bus), ou DateTime /
# DateTimeOffset deja construits par ConvertFrom-Json (selon le PowerShell) ; sinon $null.
function ConvertTo-UtcInstant {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [DateTime]) { return ([DateTimeOffset]$Value).ToUniversalTime() }
    $text = "$Value".Trim()
    if (-not $text) { return $null }
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    $v = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($text, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$v)) { return $v }
    # .NET Framework peut refuser une fraction a plus de 3 chiffres : precision a la seconde.
    $t2 = ($text -replace '\.\d+(?=[Zz]|[+-]\d\d:?\d\d)$)', '')
    if ([DateTimeOffset]::TryParse($t2, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$v)) { return $v }
    return $null
}

# Les pauses des jobs longs. Completes = chaque job attendu est present, `enabled` faux, avec une
# raison debutant par `operator-hold:` (celle que le restore script garde au boot) et portant
# `inbox-lu=<UTC>`, le meme instant pour tous. `Held` : les ids en pause operator-hold: (ceux
# que ce tir peut lever). L'anciennete de la lecture attestee n'est pas jugee ici.
function Get-HoldState {
    $st = @{ Ok = $false; Complete = $false; InboxLu = $null; Rows = @(); Held = @(); JobsFile = (Join-Path $VolumePath "cron\jobs.json") }
    $jobs = @()
    $buf = New-Object byte[] 0
    $read = 0
    try {
        $fs = [System.IO.File]::Open($st.JobsFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $buf = New-Object byte[] $fs.Length
            while ($read -lt $buf.Length) { $n = $fs.Read($buf, $read, $buf.Length - $read); if ($n -le 0) { break }; $read += $n }
        } finally { $fs.Dispose() }
        $jobs = @(([System.Text.Encoding]::UTF8.GetString($buf, 0, $read) | ConvertFrom-Json).jobs)
    } catch { $st.Rows = @("jobs.json illisible (" + $st.JobsFile + ") : " + $_.Exception.Message); return $st }
    $ok = $true
    $lus = @()
    foreach ($id in $HoldJobIds) {
        $j = @($jobs | Where-Object { "$($_.id)" -eq "$id" })
        if ($j.Count -eq 0) { $ok = $false; $st.Rows += "$id | ABSENT de jobs.json"; continue }
        $reason = "$($j[0].paused_reason)"
        $held = ($j[0].enabled -eq $false) -and $reason.StartsWith("operator-hold:")
        $lu = $null
        if ($reason -match 'inbox-lu=(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z)') { $lu = ConvertTo-UtcInstant $Matches[1] }
        if ($held) { $st.Held += "$id" } else { $ok = $false }
        if ($lu) { $lus += $lu } else { $ok = $false }
        $st.Rows += ("{0} | enabled={1} | state={2} | pause operator-hold={3} | lecture attestee={4}" -f $id, $j[0].enabled, $j[0].state,
            $(if ($held) { "oui" } else { "NON" }), $(if ($lu) { $lu.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ") } else { "NON" }))
    }
    if ($lus.Count -gt 0) {
        $first = $lus[0]
        foreach ($x in $lus) { if ($x -ne $first) { $ok = $false; $st.Rows += "REFUS : les pauses ne portent pas le meme instant de lecture" } }
        $st.InboxLu = $first
    }
    $st.Complete = $ok
    $st.Ok = $ok
    return $st
}

# Les derniers messages de la boite de la lane CIBLE, par le bus (lecture seule). Le bearer seul
# rend la boite du processus hote ; `as:` n'est honore que pour une lane de confiance -- la boite
# rendue est controlee contre la lane attendue (mesure 27/12 : la route rend bien celle de
# myia-ai-01:hermes-agent). Rien du jeton n'est ecrit ni affiche.
function Get-TargetInbox {
    param($InboxLu, [int]$PerPage = 20, [int]$MaxPages = 10)
    $res = @{ Ok = $false; Error = ""; Messages = @(); Total = 0; Pages = 0 }
    $sec = Join-Path $VolumePath ".env.secrets"
    if (-not (Test-Path -LiteralPath $sec)) { $res.Error = "jeton du bus absent ($sec)"; return $res }
    $bearer = $null
    try {
        foreach ($line in [System.IO.File]::ReadAllLines($sec)) {
            if ($line -match '^\s*MCP_AUTH_TOKEN\s*=\s*"?(.+?)"?\s*$') { $bearer = $Matches[1]; break }
        }
    } catch { $res.Error = "jeton du bus illisible"; return $res }
    if (-not $bearer) { $res.Error = "MCP_AUTH_TOKEN absent de $sec"; return $res }
    $headers = @{ Authorization = "Bearer $bearer"; Accept = "application/json, text/event-stream" }
    $initBody = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"hermes-migration","version":"1.0"}}}'
    try {
        $init = Invoke-WebRequest -Uri $BusUrl -Method Post -Headers $headers -Body $initBody -ContentType "application/json" -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
        $sid = $null
        foreach ($k in @($init.Headers.Keys)) { if ("$k" -ieq "mcp-session-id") { $sid = $init.Headers[$k]; break } }
        if ($sid) {
            $headers["mcp-session-id"] = "$sid"
            $null = Invoke-WebRequest -Uri $BusUrl -Method Post -Headers $headers -Body '{"jsonrpc":"2.0","method":"notifications/initialized"}' -ContentType "application/json" -UseBasicParsing -TimeoutSec 10 -ErrorAction SilentlyContinue
        }
    } catch { $res.Error = "bus injoignable ($BusUrl) : " + $_.Exception.Message; return $res }
    # La boite se lit par pages, de la plus recente : on s'arrete des qu'une lettre est plus ancienne
    # que la lecture attestee. Tout ce qui est plus recent doit avoir ete vu (un tireur ne se cache
    # pas derriere une vague de rapports de workers) : borne atteinte sans avoir trouve de lettre
    # deja lue = refus.
    $reached = $false
    for ($page = 1; $page -le $MaxPages; $page++) {
        $callJson = @{ jsonrpc = "2.0"; id = (1 + $page); method = "tools/call"; params = @{ name = "roosync_messages"; arguments = @{
                    action = "inbox"; status = "all"; format = "json"; per_page = $PerPage; page = $page; as = $TargetLane } } } | ConvertTo-Json -Depth 8 -Compress
        $content = ""
        try {
            $resp = Invoke-WebRequest -Uri $BusUrl -Method Post -Headers $headers -Body ([System.Text.Encoding]::UTF8.GetBytes($callJson)) -ContentType "application/json; charset=utf-8" -UseBasicParsing -TimeoutSec 30 -ErrorAction Stop
            $content = if ($resp.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($resp.Content) } else { "$($resp.Content)" }
        } catch { $res.Error = "bus injoignable ($BusUrl, page $page) : " + $_.Exception.Message; return $res }
        if ($content -match '"isError"\s*:\s*true') { $res.Error = "le bus a rendu un resultat d'erreur (page $page)"; return $res }
        if ($content -match "(^|\n)data:\s*\{") {
            $content = ((@($content -split "`n" | Where-Object { $_ -match "^data:\s*(\{.*)$" })[-1]) -replace "^data:\s*", "")
        }
        $text = $null
        try { $text = [string]($content | ConvertFrom-Json).result.content[0].text } catch { $res.Error = "reponse du bus illisible (page $page)"; return $res }
        $a = $text.IndexOf("{"); $b = $text.LastIndexOf("}")
        if ($a -lt 0 -or $b -le $a) { $res.Error = "JSON introuvable dans le texte du resultat du bus (page $page)"; return $res }
        $inner = $null
        try { $inner = $text.Substring($a, $b - $a + 1) | ConvertFrom-Json } catch { $res.Error = "JSON du resultat du bus illisible (page $page)"; return $res }
        $box = "$($inner.machine_id):$($inner.workspace_id)"
        if ($box -ne $TargetLane) { $res.Error = "le bus a rendu la boite de $box, attendue : $TargetLane (as: non honore)"; return $res }
        $msgs = @($inner.messages)
        if ($page -eq 1) { $res.Total = $inner.total }
        if ($msgs.Count -eq 0) { $reached = $true; break }
        $res.Messages += $msgs
        $res.Pages = $page
        $oldest = ConvertTo-UtcInstant $msgs[-1].timestamp
        if ($oldest -and -not ($oldest -gt $InboxLu)) { $reached = $true; break }
        if ($msgs.Count -lt $PerPage) { $reached = $true; break }
    }
    if (-not $reached) { $res.Error = "plus de $($MaxPages * $PerPage) lettres plus recentes que la lecture attestee : la boite n'a pas pu etre lue en entier"; return $res }
    $res.Ok = $true
    return $res
}

# Lettres que la lane cible n'a pas pu lire : plus recentes que sa derniere lecture attestee, ET
# venant du tireur OU de priorite HIGH/URGENT (de qui que ce soit). Les rapports de workers et les
# autres messages MEDIUM/LOW adresses a la machine ne bloquent pas.
function Get-InboxBlocking {
    param($Inbox, $InboxLu)
    $b = @()
    foreach ($m in $Inbox.Messages) {
        $ts = ConvertTo-UtcInstant $m.timestamp
        if ($ts -and -not ($ts -gt $InboxLu)) { continue }
        $fromLauncher = ("$($m.from)" -eq $LauncherLane)
        $urgent = (@("HIGH", "URGENT") -contains "$($m.priority)")
        if ($fromLauncher -or $urgent -or (-not $ts)) { $b += $m }
    }
    return ,$b
}

# Les trois conditions du tir 4, mesurees. `Lines` : ce que le tireur recopie dans ses preuves.
function Get-Attempt4State {
    $r = @{ Ok = $true; Lines = @(); Holds = $null; Blocking = @(); InboxError = ""; InboxCount = 0;
        HoldOk = $false; InboxOk = $false; ProofOk = $false; ProofNote = ""; ScriptSha = ""; ImageId = "" }
    $r.Holds = Get-HoldState
    $r.Lines += ("(i) pauses qui survivent a l'arret : " + $HoldJobIds.Count + " jobs attendus (" + ($HoldJobIds -join ", ") + ")")
    foreach ($l in $r.Holds.Rows) { $r.Lines += "    $l" }
    $r.HoldOk = $r.Holds.Ok
    if ($r.HoldOk) {
        $age = ((Get-Date).ToUniversalTime() - $r.Holds.InboxLu.UtcDateTime).TotalMinutes
        $r.Lines += ("    lecture de la boite attestee par les pauses : inbox-lu=" + $r.Holds.InboxLu.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ") + " (" + [math]::Round($age) + " min)")
        if ($age -lt 0 -or $age -gt $HoldMaxAgeMinutes) { $r.HoldOk = $false; $r.Lines += "    REFUS : lecture attestee hors delai (entre 0 et $HoldMaxAgeMinutes min)" }
    } else {
        $r.Lines += "    A SATISFAIRE : chaque job doit exister, etre en pause, avec la meme raison debutant par ``operator-hold:`` et portant ``inbox-lu=<UTC>`` (hermes-hold-jobs.ps1 -Action pose)"
    }
    if ($r.Holds.Ok) {
        $r.Lines += ("(ii) boite de la lane cible lue avant le geste : " + $TargetLane + " (tireur : " + $LauncherLane + ")")
        $inbox = Get-TargetInbox -InboxLu $r.Holds.InboxLu
        if (-not $inbox.Ok) {
            $r.InboxError = $inbox.Error
            $r.Lines += ("    REFUS : " + $inbox.Error)
        } else {
            $r.InboxCount = $inbox.Messages.Count
            # Pas de @() ici : la fonction rend deja son tableau (return ,$b) ; @() l'emboite une
            # seconde fois (PowerShell 5.1 et 7, mesure 27/12 01:52Z) et une liste VIDE lit alors
            # 1 element -- faux refus a champs vides (repetition ok de 01:44Z).
            $r.Blocking = Get-InboxBlocking -Inbox $inbox -InboxLu $r.Holds.InboxLu
            $newer = 0
            foreach ($m in $inbox.Messages) { $ts = ConvertTo-UtcInstant $m.timestamp; if (-not $ts -or $ts -gt $r.Holds.InboxLu) { $newer++ } }
            $newest = "(aucun message)"
            if ($r.InboxCount -gt 0) { $newest = "" + $inbox.Messages[0].timestamp + " de " + $inbox.Messages[0].from }
            $r.Lines += ("    lue par le bus : " + $inbox.Pages + " page(s), " + $newer + " lettre(s) plus recente(s) que la lecture attestee ; plus recent : " + $newest)
            if ($r.Blocking.Count -gt 0) {
                foreach ($m in $r.Blocking) { $r.Lines += ("    REFUS : lettre non lue par la lane cible : " + $m.timestamp + " de " + $m.from + " (" + $m.priority + ") id=" + $m.id) }
            } else { $r.Lines += "    aucune lettre du tireur, ni HIGH/URGENT, plus recente que la lecture attestee" }
        }
        $r.InboxOk = ($inbox.Ok -and $r.Blocking.Count -eq 0)
    } else {
        $r.Lines += "(ii) boite de la lane cible : non lue par ce script (pas de lecture attestee par les pauses)"
    }
    $r.ScriptSha = Get-TextSha256 -Path $PSCommandPath
    $r.ImageId = "$(docker inspect --format '{{.Image}}' $ContainerName 2>$null)".Trim()
    $shortImg = $r.ImageId; if ($shortImg.Length -gt 19) { $shortImg = $shortImg.Substring(0, 19) }
    $r.Lines += ("(iii) ouvreur reel teste avec CE script sur CETTE image : sha256 " + $r.ScriptSha.Substring(0, 16) + ", image " + $shortImg)
    if ($RehearsalOk) {
        $r.ProofOk = $true
        $r.ProofNote = "repetition"
        $r.Lines += "    REPETITION : la preuve n'est pas exigee ici, c'est cette execution qui la produit"
    } elseif (-not $OpenerProof) {
        $r.Lines += "    A SATISFAIRE : -OpenerProof <fichier de resultat d'une repetition reussie : hermes-migration-rehearsal.ps1 -Apply -Variant ok>"
    } elseif (-not (Test-Path -LiteralPath $OpenerProof)) {
        $r.Lines += "    REFUS : fichier de preuve introuvable : $OpenerProof"
    } else {
        $pt = [System.IO.File]::ReadAllText($OpenerProof)
        $pVerdict = ""; $pSha = ""; $pImg = ""; $pVariant = ""
        if ($pt -match '(?m)^verdict=(.+)$') { $pVerdict = $Matches[1].Trim() }
        if ($pt -match '(?m)^script_sha256=([0-9a-fA-F]{64})') { $pSha = $Matches[1].ToLower() }
        if ($pt -match '(?m)^image_id=(\S+)') { $pImg = $Matches[1] }
        if ($pt -match '(?m)^variant=(\S+)') { $pVariant = $Matches[1] }
        $pAge = ((Get-Date).ToUniversalTime() - (Get-Item -LiteralPath $OpenerProof).LastWriteTimeUtc).TotalHours
        $shortP = $pImg; if ($shortP.Length -gt 19) { $shortP = $shortP.Substring(0, 19) }
        $r.Lines += ("    preuve : " + $OpenerProof + " (variant " + $pVariant + ", " + [math]::Round($pAge, 1) + " h)")
        $r.Lines += ("    verdict=" + $pVerdict + " ; script=" + $(if ($pSha) { $pSha.Substring(0, 16) } else { "ABSENT" }) + " ; image=" + $(if ($pImg) { $shortP } else { "ABSENT" }))
        if ($pVariant -ne "ok") { $r.Lines += "    REFUS : la preuve doit venir de la repetition du variant ok" }
        elseif ($pVerdict -ne "WAL VU PAR LA PASSERELLE") { $r.Lines += "    REFUS : la repetition n'a pas etabli le WAL vu par la passerelle" }
        elseif ($pSha -ne $r.ScriptSha) { $r.Lines += "    REFUS : la repetition a porte un AUTRE script (sha256 different) : refaire une repetition avec CE script" }
        elseif ($r.ImageId -and $pImg -ne $r.ImageId) { $r.Lines += "    REFUS : la repetition a porte une AUTRE image que celle du conteneur" }
        elseif ($pAge -gt $OpenerProofMaxAgeHours -or $pAge -lt 0) { $r.Lines += "    REFUS : preuve trop ancienne (max $OpenerProofMaxAgeHours h) ou datee dans le futur" }
        else { $r.ProofOk = $true; $r.ProofNote = $OpenerProof }
    }
    $r.Ok = $r.HoldOk -and $r.InboxOk -and $r.ProofOk
    return $r
}

# Leve, par l'interface du bot lui-meme (le CLI de l'image, comme la lane cible pour les poser),
# les pauses de ce tir. Rend une ligne par job ; n'echoue jamais.
function Resume-Holds {
    $ErrorActionPreference = "Continue"
    $lines = @()
    foreach ($id in $HoldJobIds) {
        # L'image ecrit un avertissement sur sa sortie erreur a chaque appel de son CLI ("install out
        # of sync"). Sous Windows PowerShell 5.1, `2>&1` en fait des ErrorRecord : mis bout a bout
        # avec la sortie standard, ils noient la ligne utile (mesure 27/12, serie de 02:30Z : 2 043
        # caracteres pour trois levees reussies) et un lecteur au moment du tir y voit un echec.
        # Seule la sortie standard est gardee ; la sortie erreur n'est jointe qu'a un code non nul.
        # Le code de sortie est celui de docker : lui seul dit si la levee a eu lieu.
        $errText = ""
        $out = @(docker exec -u hermes -e HOME=$DataMount $ContainerName sh -c "/opt/hermes/.venv/bin/hermes cron resume $id" 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $errText = $errText + " " + $_.Exception.Message } else { "$_" }
        })
        $rc = $LASTEXITCODE
        $text = ((($out -join " ") -replace "\s+", " ").Trim())
        if ($rc -ne 0) { $text = $text + " ; erreur : " + (($errText -replace "\s+", " ").Trim()) }
        $lines += ("    {0} : code {1} {2}" -f $id, $rc, $text)
    }
    return ,$lines
}

# Apres une recreation : attend la ligne d'ordonnanceur du NOUVEAU boot (attente bornee), pour ne pas
# toucher jobs.json pendant que le boot le reecrit (section 5 du restore script).
function Wait-GatewayScheduler {
    param([long]$Offset, [int]$Seconds = 900)
    $dl = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $dl) {
        $t = Get-NewLogTextInCtn -Name "gateway.log" -Offset $Offset
        if ($t -match "Cron scheduler will tick") { return $true }
        Start-Sleep -Seconds 10
    }
    return $false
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
# Empreinte d'IDENTITE d'un script texte : sha256 de ses octets SANS les CR. Le depot impose
# `*.ps1 text eol=crlf` (.gitattributes) : un checkout neuf porte des CRLF, la copie de travail de
# la lane des LF -- memes caracteres, autres octets (mesure 27/12 03:10Z : i/lf w/lf, attr eol=crlf).
# Sur les octets bruts, la preuve d'ouvreur serait refusee au premier checkout qui reecrit le fichier.
function Get-TextSha256 {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $ms = New-Object System.IO.MemoryStream
    try {
        $buf = New-Object byte[] 65536
        while (($n = $fs.Read($buf, 0, $buf.Length)) -gt 0) {
            $w = 0
            for ($i = 0; $i -lt $n; $i++) { if ($buf[$i] -ne 13) { $buf[$w] = $buf[$i]; $w++ } }
            $ms.Write($buf, 0, $w)
        }
        return ([System.BitConverter]::ToString($sha.ComputeHash($ms.ToArray()))).Replace("-", "").ToLower()
    } finally { $ms.Dispose(); $fs.Dispose(); $sha.Dispose() }
}
# Forme canonique d'un montage, pour comparer celui que Docker rend a celui qui etait demande :
# `<source>:<destination>`, en minuscules. Docker Desktop rend une source Windows sous deux formes :
# `C:\chemin`, ou sa forme interne dans la VM, `/run/desktop/mnt/host/c/chemin` -- et c'est
# INTERMITTENT (mesure 27/12 : recreations de 03:14Z et 03:18Z, sonde T6 de 03:28Z ; le conteneur
# porte le bon dossier, seule la representation change, et l'ordre des montages peut changer aussi).
# Les deux sont ramenees a la forme Windows. Toute autre forme est gardee telle quelle : la
# comparaison refusera. Sans cette conversion, un montage correct a ete refuse (code 11) dans 2 des 4
# recreations de la serie de 03:12Z -- 2 refus sur les 15 recreations du chemin de migration faites
# avant le correctif : arret du bot pour rien, puis retour arriere.
# (Definie avant la section 0, qui l'emploie : une fonction n'existe qu'apres sa definition.)
function ConvertTo-BindCanonical {
    param([string]$Bind)
    $t = "$Bind".Trim()
    $m = [regex]::Match($t, '^(.*):([^:]*)$')
    if (-not $m.Success) { return $t.ToLowerInvariant() }
    $src = $m.Groups[1].Value
    $vm = [regex]::Match($src, '^/run/desktop/mnt/host/([A-Za-z])/(.*)$')
    if ($vm.Success) { $src = $vm.Groups[1].Value + ':\' + ($vm.Groups[2].Value -replace '/', '\') }
    return ($src.ToLowerInvariant() + ':' + $m.Groups[2].Value)
}
$RequiredCommands = "Write-Host", "Test-Path", "Join-Path", "Get-Item", "Get-Date", "New-Item", "Move-Item", "Copy-Item",
    "Start-Sleep", "Out-Null", "Out-String", "Sort-Object", "ForEach-Object", "Select-Object", "Get-PSDrive", "Start-Process", "Split-Path",
    "ConvertFrom-Json", "ConvertTo-Json", "Invoke-WebRequest", "New-Object", "Where-Object"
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
# Montages du conteneur actuel, relus par Docker. La recreation les reproduit depuis les parametres
# (home + volume d'etat) : un montage present ici et absent de ces parametres serait perdu en
# silence. Le conteneur actuel doit donc porter le home seul (mesure 27/12 01:26Z sur le siege :
# un seul bind, C:\Users\MYIA\.hermes:/opt/data).
$liveBinds = @((docker inspect --format '{{range .HostConfig.Binds}}{{println .}}{{end}}' $ContainerName 2>$null) | Where-Object { $_ })
$liveBindsS = (@($liveBinds | ForEach-Object { ConvertTo-BindCanonical $_ } | Sort-Object) -join " | ")
$wantLiveS = ConvertTo-BindCanonical "${VolumePath}:${DataMount}"
$liveBindsOk = ($liveBindsS -eq $wantLiveS)
Say "montages du conteneur actuel, relus par Docker : $(($liveBinds | Sort-Object) -join ' | ')"
if (-not $liveBindsOk) {
    if ($Apply) { throw "Le conteneur $ContainerName ne porte pas exactement ${VolumePath}:${DataMount} (lu : $liveBindsS) : la recreation ne reproduirait pas sa disposition. Rien n'est arrete." }
    Say "  !! A SATISFAIRE : le conteneur actuel doit porter exactement ${VolumePath}:${DataMount}"
}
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
# La section 5 du restore script du depot garde-t-elle les pauses `operator-hold:` au boot ? C'est
# ce fichier qui sera depose (6b) : sans l'exception, un job en pause serait remis en service au
# redemarrage et la condition (i) ne tiendrait pas.
if (-not $restoreText.Contains("not str(job.get('paused_reason') or '').startswith('operator-hold:')")) {
    throw "La section 5 du restore script du depot ne garde pas les pauses operator-hold: au boot (un job en pause serait remis en service) : $RepoRestore. Rien n'est arrete."
}
Say "restore script du depot : section 5 garde les pauses operator-hold: au boot"

# --- 0c. Conditions du tir 4 (voir en tete) ----------------------------------------------
# Etat du geste, initialise ICI, avant toute section qui peut le modifier. Mesure 27/12 02:08Z
# (repetition eloop) : ces quatre affectations vivaient plus bas, entre les definitions de
# fonctions, donc s'executaient APRES la section 1a et remettaient `$HoldsExpected` a faux : le
# retour arriere du script ne levait jamais les pauses posees pour le tir.
$Stopped = $false
$OldMoved = $false
$Old = $null
$HoldsExpected = $false
$a4 = Get-Attempt4State
Step "conditions du tir 4 : pauses qui survivent a l'arret, boite de la lane cible lue, ouvreur reel teste"
foreach ($l in $a4.Lines) { Write-Host $l }
Say ("conditions : " + $(if ($a4.Ok) { "TENUES" } else { "NON TENUES (pauses=$($a4.HoldOk), boite lue=$($a4.InboxOk), ouvreur teste=$($a4.ProofOk))" }))
if ($Apply -and -not $a4.Ok) {
    # Refus AVANT tout geste : rien n'est arrete. Les pauses de ce tir sont LEVEES quand c'est le tir
    # qui s'annule (lecture attestee perimee, lettre que la lane cible n'a pas lue) : la lane ne doit
    # pas rester privee de ses jobs longs jusqu'a son prochain reveil. Elles sont CONSERVEES quand le
    # refus ne depend que du tireur (preuve d'ouvreur absente, perimee ou d'un autre script : il
    # corrige son argument et relance) ou que les pauses sont incompletes (la lane cible les pose :
    # elles sont a elle).
    $lift = @()
    $liftNote = "Aucune pause a lever (aucune posee)."
    if ($a4.Holds.Complete -and -not ($a4.HoldOk -and $a4.InboxOk)) {
        $lift = Resume-Holds
        $liftNote = "Pauses de ce tir levees : " + ($lift -join " ; ")
    } elseif ($a4.Holds.Complete) {
        $liftNote = "Pauses de ce tir CONSERVEES (refus du cote du tireur : corriger l'argument, relancer)."
    } elseif ($a4.Holds.Held.Count -gt 0) {
        $liftNote = "Pauses incompletes, laissees telles quelles (" + ($a4.Holds.Held -join ", ") + ") : elles appartiennent a la lane qui les pose."
    }
    $refusal = (@(
        "timestamp=" + (Get-Date).ToUniversalTime().ToString("o")
        "refus=conditions du tir 4 non remplies au lancement ; rien n'a ete arrete"
    ) + $a4.Lines + @($liftNote) + @($lift)) -join "`n"
    try { Write-Utf8NoBom -Path (Join-Path $BackupRoot ("state-db-migration-refusal-" + $Stamp + ".txt")) -Text ($refusal + "`n") } catch { }
    throw ("Conditions du tir 4 non remplies (pauses=$($a4.HoldOk), boite lue=$($a4.InboxOk), ouvreur teste=$($a4.ProofOk)) : rien n'est arrete. " +
        $liftNote + " Detail : " + ($a4.Lines -join " | "))
}

if (-not $Apply) {
    Write-Host ""
    Write-Host "=== PLAN ==="
    Write-Host "  0c. AVANT l'arret et a l'instant d'arret : conditions du tir 4 (ci-dessus) ; refus = rien n'est arrete"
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

# --- 1a. Les trois conditions du tir 4, relues A L'INSTANT DE L'ARRET ----------------------
# L'attente a pu durer une heure : une lettre a pu arriver, une pause etre levee, la lecture
# attestee vieillir. Ce qui est vrai a l'instant d'arret seul compte, et c'est ici que la lane qui
# tire ecrit ses trois preuves (roo-extensions #5843) : AVANT l'arret, dans le dossier de preuves.
New-Item -ItemType Directory -Path $Evidence -Force | Out-Null
$a4b = Get-Attempt4State
Step "relecture des conditions du tir 4 a l'instant de l'arret"
foreach ($l in $a4b.Lines) { Write-Host $l }
if (-not $a4b.Ok) {
    # Rien n'est arrete. Un tir qui s'annule ici ne laisse aucune pause derriere lui.
    $lift = Resume-Holds
    $refusal = (@(
        "timestamp=" + (Get-Date).ToUniversalTime().ToString("o")
        "refus=conditions du tir 4 non remplies a l'instant de l'arret ; rien n'a ete arrete"
    ) + $a4b.Lines + @("pauses_levees=" + $(if ($lift.Count) { $lift -join " | " } else { "aucune" }))) -join "`n"
    try { Write-Utf8NoBom -Path (Join-Path $Evidence "refusal.txt") -Text ($refusal + "`n") } catch { }
    throw ("Conditions du tir 4 non remplies a l'instant de l'arret, apres l'attente (pauses=$($a4b.HoldOk), boite lue=$($a4b.InboxOk), ouvreur teste=$($a4b.ProofOk)) : rien n'est arrete, le conteneur n'est pas touche. Pauses de ce tir levees : " + ($lift -join " ; ") + ". Detail : " + ($a4b.Lines -join " | "))
}
try {
    $luText = $a4b.Holds.InboxLu.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ")
    Write-Utf8NoBom -Path (Join-Path $Evidence "proofs.txt") -Text ((@(
        "preuves_ecrites_avant_l_arret=" + (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        "script_sha256=$($a4b.ScriptSha)"
        "image_id=$($a4b.ImageId)"
        "tireur=$LauncherLane"
        "lane_cible=$TargetLane"
        "target_inbox_lu=$luText"
        "opener_proof=$($a4b.ProofNote)"
    ) + $a4b.Lines) -join "`n")
    # Lu par le gardien (autre processus) : les pauses de CE tir, et l'instant de lecture qu'elles
    # attestent -- il ne leve jamais une pause qui n'est pas la leur.
    Write-Utf8NoBom -Path (Join-Path $Evidence "holds.txt") -Text ((@("inbox-lu=$luText") + @($a4b.Holds.Held | ForEach-Object { "hold=$_" })) -join "`n")
} catch {
    $lift = Resume-Holds
    throw ("Les preuves des trois conditions n'ont pas pu etre ecrites dans $Evidence : rien n'est arrete. Pauses de ce tir levees : " + ($lift -join " ; ") + " Cause : " + $_.Exception.Message)
}
$HoldsExpected = $true
Say ("preuves des trois conditions, ecrites avant l'arret : " + (Join-Path $Evidence 'proofs.txt') + " ; pauses attendues : " + $a4b.Holds.Held.Count)

# --- 2. Arret du conteneur + dossier de preuves ------------------------------------------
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
# 5) pauses des jobs longs de ce tir (raison operator-hold: : elles survivent au boot). Le script les
#    a levees en fin de tir ; apres un retour arriere MANUEL, les lever une fois la ligne
#    "Cron scheduler will tick" apparue dans gateway.log, UN APPEL PAR ID :
#    docker exec -u hermes -e HOME=$DataMount $ContainerName sh -c "/opt/hermes/.venv/bin/hermes cron resume <id>"
#    ids : $($HoldJobIds -join ' , ')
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
    # Taille du journal passerelle AVANT le relancement : la levee des pauses attendra la ligne
    # d'ordonnanceur de CE boot (voir Lift-HoldsAfterBoot).
    $script:restartGwOffset = Get-FileLength -Path (Join-Path $VolumePath "logs\$LogGw")
    $rc = Start-ContainerWithBinds -Binds @("${VolumePath}:${DataMount}")
    Say ("conteneur relance sans le volume (code " + $rc + ")")
    if ($rc -eq 0) {
        if ($HoldsExpected -and -not $KeepHolds) { Lift-HoldsAfterBoot -Why "retour a l'etat d'avant" -Offset $script:restartGwOffset }
    } else {
        Write-Host "!!! LE CONTENEUR N'EST PAS REPARTI (code $rc) : le relancer a la main (rollback.txt)"
    }
}
# (`$Old` et `$HoldsExpected` sont initialises avant la section 0c -- jamais ici : cette ligne
# s'executerait apres la section 1a, qui a deja pose `$HoldsExpected = $true`.)

# Relance du conteneur sur la disposition d'avant (arrete par ce script, ancienne base intacte a sa
# place). Rend le code de `docker start`. La taille du journal passerelle est memorisee AVANT : la
# levee des pauses attendra l'ordonnanceur de CE boot.
function Start-StoppedContainer {
    $ErrorActionPreference = "Continue"
    $script:restartGwOffset = Get-FileLength -Path (Join-Path $VolumePath "logs\$LogGw")
    docker start $ContainerName | Out-Null
    return $LASTEXITCODE
}

# Conteneur CREE sans tourner, montages relus par Docker, lance seulement s'ils sont exactement
# ceux demandes. Le point d'entree de l'image est une passerelle : sur un montage non relu elle
# tourne sur un dossier inattendu (mesure 27/12 01:14Z, harnais de repetition : cinq passerelles
# de travail lancees sur la racine du profil utilisateur). Rend le code de `docker start`, 10
# (creation refusee) ou 11 (montages refuses : conteneur supprime, jamais lance).
function Start-ContainerWithBinds {
    param([string[]]$Binds)
    $a = @("create", "--name", $ContainerName, "--restart", "unless-stopped", "--memory", "8g", "--memory-swap", "8g", "--pids-limit", "1024")
    foreach ($b in $Binds) { $a += @("-v", $b) }
    $a += @($Image, "gateway", "run")
    $null = & docker @a
    if ($LASTEXITCODE -ne 0) { return 10 }
    $seenRaw = @((docker inspect --format '{{range .HostConfig.Binds}}{{println .}}{{end}}' $ContainerName 2>$null) | Where-Object { $_ })
    # Forme RENTREE par Docker, gardee telle quelle pour l'evidence (la comparaison porte sur la forme canonique).
    $script:bindsRawSeen = (@($seenRaw | Sort-Object) -join " | ")
    $seen = @($seenRaw | ForEach-Object { ConvertTo-BindCanonical $_ })
    $wantS = (@($Binds | ForEach-Object { ConvertTo-BindCanonical $_ } | Sort-Object) -join " | ")
    $seenS = (@($seen | Sort-Object) -join " | ")
    if ($seen.Count -ne $Binds.Count -or -not $seen -or $wantS -ne $seenS) {
        docker rm -f $ContainerName 2>$null | Out-Null
        Write-Host ("  MONTAGES REFUSES (conteneur jamais lance) : lu = [" + ((@($seenRaw) | Sort-Object) -join " | ") + "] ; demande = [" + ((@($Binds) | Sort-Object) -join " | ") + "]")
        return 11
    }
    docker start $ContainerName | Out-Null
    return $LASTEXITCODE
}

# Montages declares d'un conteneur, relus par Docker (lecture seule), forme canonique, separes par " | ".
function Get-ContainerBinds {
    $seen = @((docker inspect --format '{{range .HostConfig.Binds}}{{println .}}{{end}}' $ContainerName 2>$null) | Where-Object { $_ })
    return (@($seen | ForEach-Object { ConvertTo-BindCanonical $_ } | Sort-Object) -join " | ")
}

# Levee des pauses de ce tir apres un (re)demarrage sur l'ancienne disposition. On attend la ligne
# d'ordonnanceur de CE boot : la section 5 du restore script rejoue jobs.json pendant le cont-init,
# AVANT la passerelle -- lever avant elle, c'est se faire ecraser. Attente bornee : au dela, on leve
# quand meme et le journal le dit.
function Lift-HoldsAfterBoot {
    param([string]$Why, [long]$Offset, [int]$Seconds = 900)
    $ErrorActionPreference = "Continue"
    $ready = Wait-GatewayScheduler -Offset $Offset -Seconds $Seconds
    $script:holdsLifted = Resume-Holds
    Write-Host ("  pauses des jobs longs, apres " + $Why + " : ordonnanceur du nouveau boot " +
        $(if ($ready) { "atteint" } else { "NON atteint en $Seconds s" }) + " ; levees par l'interface du bot :")
    foreach ($l in $script:holdsLifted) { Write-Host $l }
}

# --- 1b. Filet : TOUTE erreur apres l'arret remet le bot en marche -------------------------
# Mesure 26/12 (tir 2) : une exception non prevue apres l'arret a laisse le conteneur
# arrete, aucun `throw` ne passant par un repli. `$Stopped` : le conteneur a ete arrete par CE
# script. `$OldMoved` : l'ancienne base a deja ete renommee -- alors seul le retour arriere
# complet convient (un lien pendu sur un conteneur sans le volume = base vide au demarrage).
# (`$Stopped`, `$OldMoved`, `$Old`, `$HoldsExpected` sont initialises avant la section 0c.)
function Restore-AfterStop {
    $ErrorActionPreference = "Continue"
    try {
        if ($OldMoved) { Restore-OldLayout; return }
        $id = "$(docker inspect --format '{{.Id}}' $ContainerName 2>$null)".Trim()
        if ($id) {
            $running = "$(docker inspect --format '{{.State.Running}}' $ContainerName 2>$null)".Trim()
            if ($running -ne "true") {
                $rc = Start-StoppedContainer
                Say ("REPLI : conteneur relance SANS le volume (code " + $rc + ") - ancienne base intacte a sa place")
            } else { Say "REPLI : conteneur deja en cours - rien a faire" }
            if ($HoldsExpected -and -not $KeepHolds -and $null -ne $script:restartGwOffset) {
                Lift-HoldsAfterBoot -Why "relance sans le volume" -Offset $script:restartGwOffset
            }
        } else {
            $rc = Start-ContainerWithBinds -Binds @("${VolumePath}:${DataMount}")
            Say ("REPLI : conteneur absent, recree SANS le volume (code " + $rc + ") - ancienne base intacte")
        }
    } catch { Write-Host ("!!! LE REPLI A ECHOUE : " + $_.Exception.Message + " -- relancer le conteneur a la main (rollback.txt)") }
}
trap {
    $msg = $_.Exception.Message
    Write-Host ""
    Write-Host ("!!! ERREUR : " + $msg)
    Write-Host ("!!!    ligne " + $_.InvocationInfo.ScriptLineNumber + " : " + "$($_.InvocationInfo.Line)".Trim())
    # Le repli d'abord (bot remis en marche, pauses de ce tir levees), le bilan ensuite : il dit ce
    # qui a ete fait. Le gardien n'agit qu'apres la fin de CE processus.
    if ($Stopped) { Restore-AfterStop }
    $liftText = "sans objet (aucune pause attendue)"
    if ($HoldsExpected) {
        $liftText = "NON"
        if (@($script:holdsLifted).Count -gt 0) { $liftText = (@($script:holdsLifted) -join " | ") }
    }
    try {
        Write-Utf8NoBom -Path (Join-Path $Evidence "failure.txt") -Text (@(
            "timestamp=" + (Get-Date).ToUniversalTime().ToString("o")
            "error=$msg"
            "line=" + $_.InvocationInfo.ScriptLineNumber
            "container_stopped_by_script=$Stopped"
            "old_base_moved=$OldMoved"
            "restart_offset=$script:restartGwOffset"
            "holds_expected=$HoldsExpected"
            "holds_lifted=$liftText"
        ) -join "`n")
    } catch { }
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
    if ($KeepHolds) { $gArgs += "-KeepHolds" }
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
    $null = Start-StoppedContainer
    throw "Le volume $StateVolume n'est pas lisible : conteneur relance (l'ancienne base est intacte)."
}

Step "copie de state.db vers $StateMount (source fermee = copie coherente)"
# Le gateway tourne en uid 10000 (s6-setuidgid hermes) : le DOSSIER du volume doit etre
# writable par lui, sinon la creation de state.db-wal / -shm echoue et la base s'ouvre mal.
$copyCmd = "cp '$DataMount/state.db' '$StateMount/state.db' && chown 10000:10000 '$StateMount' && chmod 770 '$StateMount' && chown 10000:10000 '$StateMount/state.db' && chmod 660 '$StateMount/state.db' && ls -la '$StateMount'"
docker run --rm --entrypoint sh -v "${StateVolume}:${StateMount}" -v "${VolumePath}:${DataMount}" $Image -c $copyCmd
if ($LASTEXITCODE -ne 0) {
    # Le conteneur est arrete depuis l'etape 2 : on ne laisse pas le bot arrete.
    $null = Start-StoppedContainer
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
    $null = Start-StoppedContainer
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
    $null = Start-StoppedContainer
    throw "La sonde sur la copie n'a rien rendu : migration interrompue, conteneur relance (l'ancienne base est intacte)."
}
Say "sonde : $probeOut"
Write-Utf8NoBom -Path (Join-Path $Evidence "probe-before.json") -Text $probeOut
if ($probeOut -notmatch '"integrity":\s*\[\s*"ok"') {
    $null = Start-StoppedContainer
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
    $null = Start-StoppedContainer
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
$rc = Start-ContainerWithBinds -Binds @("${VolumePath}:${DataMount}", "${StateVolume}:${StateMount}")
if ($rc -ne 0) {
    throw ("Le conteneur n'a pas demarre avec le volume (code " + $rc + $(if ($rc -eq 11) { " : montages refuses, conteneur jamais lance" } else { "" }) + ") : retour a l'etat d'avant (conteneur relance sans le volume).")
}
$BindsAfter = Get-ContainerBinds
Say ("conteneur demarre ; montages relus, forme rentree par Docker : " + $script:bindsRawSeen + " ; forme comparee : " + $BindsAfter)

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

# Preuve (i), relue sur le siege apres le redemarrage : les pauses ont-elles SURVECU a l'arret et au
# boot (section 5 du restore script, rejouee par le cont-init) ? Puis le script les leve par
# l'interface du bot (sauf -KeepHolds) : le tir est fini, la lane recouvre ses jobs longs. Un job
# dont le creneau est passe partira au tick suivant (politique de rattrapage du planificateur).
$holdsAfter = Get-HoldState
$holdsSurvived = $holdsAfter.Complete -and ($null -ne $a4b.Holds.InboxLu) -and ($holdsAfter.InboxLu -eq $a4b.Holds.InboxLu)
Say ("pauses relues apres le redemarrage : " + $(if ($holdsSurvived) { "SURVECUES a l'arret et au boot" } else { "ABSENTES ou changees" }))
foreach ($l in $holdsAfter.Rows) { Write-Host "    $l" }
$holdsLiftLines = @()
if (-not $KeepHolds) { $holdsLiftLines = Resume-Holds; $script:holdsLifted = $holdsLiftLines }
$holdsLeft = Get-HoldState
$holdsLiftedOk = ($holdsLeft.Held.Count -eq 0)
if ($KeepHolds) { $holdsState = "kept(-KeepHolds)" } else { $holdsState = "$holdsLiftedOk" }
Say ("pauses levees en fin de tir : " + $(if ($KeepHolds) { "non (-KeepHolds : la lane les leve elle-meme)" } elseif ($holdsLiftedOk) { "oui (les $($HoldJobIds.Count) jobs longs sont reconduits)" } else { "INCOMPLET : encore en pause : " + ($holdsLeft.Held -join ", ") }))
foreach ($l in $holdsLiftLines) { Write-Host $l }

$verdict = if ($walSeen) { "WAL VU PAR LA PASSERELLE" } else { "NON PROUVE (le bot tourne ; ne pas presenter la contention comme reparee)" }
Write-Utf8NoBom -Path (Join-Path $Evidence "after.txt") -Text (@(
    "timestamp=$Stamp"
    "container=$ContainerName"
    "image=$Image"
    "image_id=$($a4b.ImageId)"
    "script_sha256=$($a4b.ScriptSha)"
    "volume=$StateVolume"
    "binds_after_recreate=$BindsAfter"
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
    "holds_expected=$($HoldJobIds -join ',')"
    "holds_survived_stop=$holdsSurvived"
    "holds_lifted=$holdsState"
    "target_lane=$TargetLane"
    "target_inbox_lu=$($a4b.Holds.InboxLu.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ'))"
    "launcher=$LauncherLane"
    "opener_proof=$($a4b.ProofNote)"
    "verdict=$verdict"
) -join "`n")

Write-Host ""
Write-Host "=== VERDICT : $verdict ==="
Write-Host "  preuves   : $Evidence"
Write-Host "  conditions du tir 4 (ecrites avant l'arret) : $(Join-Path $Evidence 'proofs.txt')"
Write-Host "  pauses des jobs longs : survives a l'arret et au boot = $holdsSurvived ; levees en fin de tir = $holdsState"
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
