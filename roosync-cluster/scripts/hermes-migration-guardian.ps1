# hermes-migration-guardian.ps1 - gardien du geste de migration de `state.db`
# (lance par hermes-migrate-state-db-volume.ps1 juste AVANT l'arret du conteneur).
#
# Pourquoi (mesure du 26/12, tir 2) : le script de migration a leve une exception APRES
# l'arret du conteneur (`Get-FileHash` introuvable dans un powershell.exe 5.1 lance depuis
# pwsh 7) ; rien ne relancait le bot, qui est reste arrete jusqu'a une intervention manuelle
# (13:35:39Z -> 13:38:24Z). Un `trap` couvre les exceptions ; il ne couvre pas un processus
# TUE (arret de l'appelant, deconnexion, fin de session). Ce gardien, lui, est un processus
# detache : il attend la fin du script, puis, si le conteneur est arrete ou absent, remet le
# bot en marche sur l'etat d'avant. Il ne supprime rien et ne cree jamais de base vide :
# si `state.db` est deja un lien, l'ancienne base est remise en place et le lien retire.
#
# Windows PowerShell 5.1, SANS AUCUNE cmdlet de module : un enfant de pwsh 7 herite son
# PSModulePath et perd les fonctions de module (la cause du tir 2). .NET + docker.exe.
# Les conteneurs auxiliaires portent tous `--entrypoint sh` : sans lui, l'entrypoint de
# l'image demarre une PASSERELLE sur le volume vivant (fence d'epoch, runs cron tues).
#
# Sorties : 0 = bot en marche ; 1 = le repli n'a pas remis le bot en marche ;
#           2 = etat indetermine, rien touche ; 3 = script toujours vivant, rien touche.
# Journal : <Evidence>\guardian.log
#
# Mesure 26/12 (tir 3) : un conteneur "running" peut porter une passerelle en boucle de plantage
# (36 morts sous s6 en 14 min). Si le script est mort SANS verdict (after.txt) ni repli (failure.txt)
# alors que le conteneur tourne, le gardien OBSERVE le service passerelle : 2 morts ou plus
# (compteur s6 `death`, tmpfs du conteneur) -> retour a l'etat d'avant ; StableSeconds d'affilee ->
# le bot tourne sur la disposition migree, rien a faire ; au dela de ObserveSeconds sans les deux ->
# etat indetermine (sortie 2).
#
# Ajout 27/12 (tir 4, conditions de roo-extensions #5843) : le script leve lui-meme, en fin de
# tir, les pauses `operator-hold:` des jobs longs posees pour ce tir. S'il est TUE avant, le gardien
# les leve a sa place (fichier holds.txt du dossier de preuves : `inbox-lu=<UTC>` + `hold=<id>`),
# par l'interface du bot (docker exec ... hermes cron resume <id>), sur l'ancienne comme sur la
# disposition migree, une fois la ligne d'ordonnanceur du boot apparue : la section 5 du restore
# script rejoue jobs.json pendant le cont-init, lever avant elle serait ecrase. Il ne touche qu'une
# pause dont jobs.json porte encore l'instant `inbox-lu=` lu dans holds.txt -- jamais celle d'un
# autre tir, ni les one-shots `operator-hold:` plus anciens.
# Ajout 27/12 01:51Z : un script termine AVEC verdict (after.txt) ferme le geste -- le gardien
# sort sans rien toucher, meme si le conteneur est alors arrete ou absent (mesure en repetition :
# il avait remis a l'etat d'avant une migration reussie dont le conteneur venait d'etre retire).
# Sans after.txt : repli du script (failure.txt) ou script tue -> les regles ci-dessus.
# Ajout 27/12 01:14Z : le conteneur que le gardien recree est CREE sans tourner, ses montages sont
# RELUS par Docker, il n'est lance que s'ils sont exactement ceux demandes (une passerelle de
# l'image lancee sur un montage non relu tourne sur un dossier inattendu).
# Ajout 27/12 03:30Z : Docker Desktop rend une source Windows tantot `C:\chemin`, tantot sa forme
# interne dans la VM `/run/desktop/mnt/host/c/chemin` (intermittent). La reluse ramene les deux a la
# forme Windows avant de comparer ; tout autre dossier reste refuse.
param(
    [Parameter(Mandatory = $true)][string]$ContainerName,
    [Parameter(Mandatory = $true)][int]$ScriptPid,
    [Parameter(Mandatory = $true)][string]$Evidence,
    [Parameter(Mandatory = $true)][string]$Image,
    [string]$StateVolume = "hermes-state",
    [string]$StateMount = "/opt/state",
    [Parameter(Mandatory = $true)][string]$VolumePath,
    [string]$DataMount = "/opt/data",
    [string]$Stamp = "",
    [string]$DockerExe = "docker",
    [int]$MaxSeconds = 14400,
    [int]$PollMs = 5000,
    [int]$ObserveSeconds = 900,
    [int]$StableSeconds = 180,
    [int]$LiftWaitSeconds = 900,
    [switch]$KeepHolds
)
$ErrorActionPreference = "Continue"
$LogFile = "$Evidence\guardian.log"

function L([string]$Text) {
    [System.IO.File]::AppendAllText($LogFile, ([DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ") + " " + $Text + "`n"))
}
# NB : pas de fonction nommee `Docker` - `& 'docker'` resoudrait vers elle (fonction avant
# l'executable) et bouclerait jusqu'au depassement de profondeur d'appels (mesure 26/12, S7).
function DK { return ((& $script:DockerExe @args 2>$null) -join " ").Trim() }
# Forme canonique d'un montage relu par Docker, pour la comparer a celle demandee :
# `<source>:<destination>`, en minuscules. Docker Desktop rend une source Windows sous deux formes,
# `C:\chemin` ou sa forme interne dans la VM `/run/desktop/mnt/host/c/chemin`, de facon
# INTERMITTENTE (mesure 27/12 : recreations de 03:14Z et 03:18Z, sonde T6 de 03:28Z ; le conteneur
# porte le bon dossier, seule la representation change, et l'ordre des montages peut changer). Les
# deux sont ramenees a la forme Windows ; toute autre forme est gardee telle quelle, et la
# comparaison refuse. Meme fonction dans le script de migration et dans le harnais de repetition.
function BindCanonical([string]$Bind) {
    $t = "$Bind".Trim()
    $m = [regex]::Match($t, '^(.*):([^:]*)$')
    if (-not $m.Success) { return $t.ToLowerInvariant() }
    $src = $m.Groups[1].Value
    $vm = [regex]::Match($src, '^/run/desktop/mnt/host/([A-Za-z])/(.*)$')
    if ($vm.Success) { $src = $vm.Groups[1].Value + ':\' + ($vm.Groups[2].Value -replace '/', '\') }
    return ($src.ToLowerInvariant() + ':' + $m.Groups[2].Value)
}
function Alive([int]$ProcessId) {
    try { [void][System.Diagnostics.Process]::GetProcessById($ProcessId); return $true } catch { return $false }
}
# Recree le conteneur : CREE sans tourner, montages RELUS par Docker, lance seulement s'ils sont
# exactement ceux demandes. Meme ligne que le script de migration (Configuration du siege :
# 8g/8g, pids 1024). Aucun guillemet dans l'argument : PowerShell les ajoute lui-meme autour d'une
# valeur qui en a besoin (un guillemet ecrit ici ferait partie de la valeur recue par docker).
# Rend une ligne de journal (code de `docker start`, ou motif de refus).
function RunLine([switch]$WithStateVolume) {
    $mounts = @("-v", ('{0}:{1}' -f $script:VolumePath, $script:DataMount))
    if ($WithStateVolume) { $mounts += @("-v", ('{0}:{1}' -f $script:StateVolume, $script:StateMount)) }
    $null = DK create --name $script:ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 @mounts $script:Image gateway run
    if ($LASTEXITCODE -ne 0) { return ("creation refusee : code " + $LASTEXITCODE) }
    $seenRaw = DK inspect --format '{{range $i, $b := .HostConfig.Binds}}{{if $i}};{{end}}{{$b}}{{end}}' $script:ContainerName
    $seenList = @()
    foreach ($s in (@($seenRaw -split ';'))) { if ($s.Trim()) { $seenList += (BindCanonical $s) } }
    $okBinds = ($seenList.Count -eq ($mounts.Count / 2))
    for ($i = 1; $okBinds -and $i -lt $mounts.Count; $i += 2) {
        $okBinds = $false
        foreach ($s in $seenList) { if ($s -eq (BindCanonical $mounts[$i])) { $okBinds = $true } }
    }
    if (-not $okBinds) {
        $null = DK rm -f $script:ContainerName
        return ("MONTAGES REFUSES (conteneur jamais lance) : lu brut=[" + $seenRaw + "] ; demande=[" + $mounts[1] + $(if ($WithStateVolume) { " ; " + $mounts[3] } else { "" }) + "]")
    }
    $started = DK start $script:ContainerName
    return ("docker start : code " + $LASTEXITCODE + " " + $started)
}
# Recreation journalisee ; si le conteneur n'existe pas ensuite (creation ou montages refuses), le
# gardien ne passe pas quinze minutes a attendre un ordonnanceur qui ne viendra pas.
function Recreated([string]$Label, [switch]$WithStateVolume) {
    $line = RunLine -WithStateVolume:$WithStateVolume
    L ($Label + " : " + $line)
    $now = DK inspect --format '{{.State.Status}}' $script:ContainerName
    if (-not $now) {
        L ("!!! LE GARDIEN N'A PAS PU RECREER LE CONTENEUR " + $script:ContainerName + " : le relancer a la main (rollback.txt)")
        exit 1
    }
}
# Taille du journal passerelle (entree de dossier, .NET seul) : a lire conteneur ARRETE, quand
# plus personne n'y ecrit ; -1 si le fichier n'existe pas.
function LogLength {
    try { $fi = New-Object System.IO.FileInfo("$($script:VolumePath)\logs\gateway.log"); if ($fi.Exists) { return $fi.Length } } catch { }
    return -1
}
# La ligne d'ordonnanceur du NOUVEAU boot est-elle ecrite APRES l'offset ? Lue DANS le conteneur
# (la vue de l'hote peut rester en retard sur un fichier tenu ouvert). Aucun guillemet double dans
# l'argument de sh (Windows PowerShell 5.1 le tronquerait).
function WaitScheduler([long]$Offset, [int]$Seconds) {
    $from = $Offset + 1
    if ($from -lt 1) { $from = 1 }
    $dl = [DateTime]::UtcNow.AddSeconds($Seconds)
    while ([DateTime]::UtcNow -lt $dl) {
        $o = DK exec $script:ContainerName sh -c "tail -c +$from '$($script:DataMount)/logs/gateway.log' 2>/dev/null | grep -c 'Cron scheduler will tick'"
        if ($o -match '^\d+$') { if ([int]$o -gt 0) { return $true } }
        [System.Threading.Thread]::Sleep($script:PollMs)
    }
    return $false
}
# Leve les pauses de CE tir (holds.txt). Jamais une pause d'un autre tir. N'echoue jamais.
function LiftHolds([string]$Why) {
    try {
        if ($script:KeepHolds) { L ("pauses : -KeepHolds, laissees en place (" + $Why + ")"); return }
        $hf = "$($script:Evidence)\holds.txt"
        if (-not [System.IO.File]::Exists($hf)) { L ("pauses : pas de holds.txt dans " + $script:Evidence + " (" + $Why + ") : rien a lever"); return }
        $lu = ""
        $ids = @()
        foreach ($ln in [System.IO.File]::ReadAllLines($hf)) {
            if ($ln -match '^inbox-lu=(.+)$') { $lu = $Matches[1].Trim() }
            if ($ln -match '^hold=(.+)$') { $ids += $Matches[1].Trim() }
        }
        if ($ids.Count -eq 0 -or $lu -eq "") { L ("pauses : holds.txt illisible (" + $Why + ")"); return }
        $jobsText = ""
        try { $jobsText = [System.IO.File]::ReadAllText("$($script:VolumePath)\cron\jobs.json") } catch { }
        if (-not $jobsText.Contains("inbox-lu=" + $lu)) {
            L ("pauses : jobs.json ne porte plus inbox-lu=" + $lu + " : deja levees ou d'un autre tir, rien touche (" + $Why + ")")
            return
        }
        foreach ($id in $ids) {
            if ($id -notmatch '^[A-Za-z0-9_.-]+$') { L ("pauses : id refuse : " + $id); continue }
            $o = DK exec -u hermes -e ("HOME=" + $script:DataMount) $script:ContainerName sh -c ("/opt/hermes/.venv/bin/hermes cron resume " + $id)
            L ("pause levee " + $id + " (" + $Why + ") : " + (($o -replace '\s+', ' ').Trim()))
            [System.Threading.Thread]::Sleep(1000)
        }
        $still = ""
        try { $still = [System.IO.File]::ReadAllText("$($script:VolumePath)\cron\jobs.json") } catch { }
        if ($still.Contains("inbox-lu=" + $lu)) { L ("pauses : inbox-lu=" + $lu + " TOUJOURS dans jobs.json apres la levee (" + $Why + ")") }
        else { L ("pauses : levees, inbox-lu=" + $lu + " disparu de jobs.json (" + $Why + ")") }
    } catch { L ("pauses : la levee a echoue : " + $_.Exception.Message + " (" + $Why + ")") }
}
# Relance (ou recreation) du conteneur puis levee des pauses : a appeler avec la taille du journal
# relue AVANT le demarrage.
function LiftAfterBoot([string]$Why, [long]$Offset) {
    $ok = WaitScheduler -Offset $Offset -Seconds $script:LiftWaitSeconds
    L ("ordonnanceur du boot en cours, lu dans le conteneur : " + $(if ($ok) { "atteint" } else { "NON atteint en $script:LiftWaitSeconds s" }))
    LiftHolds $Why
}

L ("gardien demarre : pid " + $PID + ", script " + $ScriptPid + ", conteneur " + $ContainerName + $(if ($KeepHolds) { ", pauses a conserver" } else { "" }))
$start = [DateTime]::UtcNow
while ((Alive $ScriptPid) -and (([DateTime]::UtcNow - $start).TotalSeconds -lt $MaxSeconds)) {
    [System.Threading.Thread]::Sleep($PollMs)
}
if (Alive $ScriptPid) {
    L ("le script est encore vivant apres " + $MaxSeconds + " s : le gardien s'arrete sans rien toucher")
    exit 3
}
L "script termine"
# Mesure 27/12 01:51Z (repetition ok) : le script avait REUSSI (after.txt ecrit), le conteneur de
# travail a ete retire juste apres sa fin, et le gardien - voyant "conteneur absent" - a deroule
# un retour arriere complet sur une migration reussie (lien retire, ancienne base remise,
# conteneur recree sans le volume). Un verdict ecrit ferme le geste : le script a leve lui-meme
# les pauses (sauf -KeepHolds). Quel que soit l'etat du conteneur, le gardien ne touche a rien.
if ([System.IO.File]::Exists("$Evidence\after.txt")) {
    L "script termine avec son verdict (after.txt) : le gardien ne touche a rien, quel que soit l'etat du conteneur"
    exit 0
}

$exitCode = 1
$gwLen = -1
try {
    $status = DK inspect --format '{{.State.Status}}' $ContainerName
    if ($status -eq "running" -and -not [System.IO.File]::Exists("$Evidence\after.txt") -and -not [System.IO.File]::Exists("$Evidence\failure.txt")) {
        # Conteneur en cours ne veut pas dire passerelle en marche (mesure 26/12, tir 3 : 36 plantages
        # de la passerelle sous s6 pendant 14 min, conteneur "running"). Ici le script est mort SANS
        # verdict ni repli : il a ete tue pendant sa passe de verification, juste apres la recreation.
        # On OBSERVE : une passerelle qui meurt 2 fois (compteur s6 `death`, dossier tmpfs du conteneur)
        # est une boucle de plantage -> retour a l'etat d'avant ; une passerelle qui tient
        # $StableSeconds s d'affilee est demarree -> rien a faire. Au dela de $ObserveSeconds sans
        # les deux : etat indetermine, rien touche.
        L ("conteneur en cours sans verdict ni repli du script : observation (jusqu'a " + $ObserveSeconds + " s ; plantage a partir de 2 morts du service passerelle, stable apres " + $StableSeconds + " s d'affilee)")
        $obsDeadline = [DateTime]::UtcNow.AddSeconds($ObserveSeconds)
        $settled = $false
        while ([DateTime]::UtcNow -lt $obsDeadline) {
            if ([System.IO.File]::Exists("$Evidence\after.txt") -or [System.IO.File]::Exists("$Evidence\failure.txt")) {
                L "verdict ou repli du script ecrit pendant l'observation : rien a faire"
                exit 0
            }
            if ((DK inspect --format '{{.State.Status}}' $ContainerName) -ne "running") { break }
            # Morts du service passerelle. Mesure 26/12 18:40Z sur l'image du siege : le compteur s6 est
            # `supervise/death_tally`, BINAIRE -- un enregistrement de 14 octets par mort (taille 0, 14,
            # 28, 42... lues au fil d'une boucle de plantage) ; `cat` le rend illisible. Une taille non
            # multiple de 14, ou un fichier absent : 0 (s6 ancien : `death` en texte, dernier token).
            # NB : aucun guillemet double dans ces commandes (un argument qui contient des espaces ET
            # des guillemets doubles est decoupe par le passage d'arguments de Windows PowerShell 5.1).
            $deaths = DK exec $ContainerName sh -c 'for d in /run/hermes-service/gateway-*; do if [ -f $d/supervise/death_tally ]; then s=$(stat -c %s $d/supervise/death_tally 2>/dev/null || echo 0); if [ $s -gt 0 ] && [ $((s % 14)) -eq 0 ]; then echo $((s / 14)); else echo 0; fi; else cat $d/supervise/death 2>/dev/null || echo 0; fi; done | head -n 1'
            $deathCount = -1
            $tokens = @(@($deaths -split '\s+') | Where-Object { $_ -ne '' })
            if ($tokens.Count -gt 0 -and $tokens[-1] -match '^\d+$') { $deathCount = [int]$tokens[-1] }
            $svstat = DK exec $ContainerName sh -c 'for d in /run/hermes-service/gateway-*; do /command/s6-svstat $d 2>/dev/null; done | head -n 1'
            $upSeconds = -1
            if ($svstat -match 'up \(pid \d+[^)]*\)\s+(\d+) seconds') { $upSeconds = [int]$Matches[1] }
            if ($deathCount -ge 2) {
                L ("passerelle morte " + $deathCount + " fois depuis la recreation (" + $svstat + ") : boucle de plantage, retour a l'etat d'avant")
                $gwLen = LogLength
                $null = DK rm -f $ContainerName
                L ("conteneur retire : code " + $LASTEXITCODE)
                $settled = $true
                break
            }
            if ($upSeconds -ge $StableSeconds) {
                L ("passerelle stable (" + $svstat + " ; morts : " + $deathCount + ") : le bot tourne sur la disposition migree, rien a faire - verdict a lire par l'operateur")
                LiftHolds "script tue, passerelle stable sur la disposition migree"
                exit 0
            }
            [System.Threading.Thread]::Sleep($PollMs)
        }
        if (-not $settled) {
            $status = DK inspect --format '{{.State.Status}}' $ContainerName
            if ($status -eq "running") {
                L ("ETAT INDETERMINE apres l'observation (conteneur en cours, passerelle ni stable ni en boucle) : rien touche, pauses laissees en place - decision operateur (rollback.txt)")
                exit 2
            }
        } else {
            $status = DK inspect --format '{{.State.Status}}' $ContainerName
        }
    }
    if ($status -eq "running") {
        L "conteneur en cours : rien a faire"
        # Le script a ecrit son verdict ou son repli : il a leve lui-meme les pauses (rien ici si
        # jobs.json ne les porte plus). Apres le repli du script le conteneur vient juste d'etre
        # relance : la section 5 du restore script rejoue jobs.json pendant le cont-init, on attend
        # donc la ligne d'ordonnanceur de CE boot (offset porte par failure.txt) avant de toucher.
        $off = $null
        $ft = "$Evidence\failure.txt"
        if ([System.IO.File]::Exists($ft)) {
            foreach ($ln in [System.IO.File]::ReadAllLines($ft)) { if ($ln -match '^restart_offset=(\d+)\s*$') { $off = [long]$Matches[1] } }
        }
        if ($null -ne $off) { LiftAfterBoot "conteneur en cours apres le repli du script" $off }
        else { LiftHolds "conteneur en cours apres le script" }
        exit 0
    }
    if ($status -ne "") { L ("conteneur present, etat " + $status) } else { L "conteneur absent" }

    # Lien ou fichier ordinaire : demande a un conteneur annexe (entrypoint sh), jamais a l'hote
    # (Windows peut ne pas voir un lien pose depuis le conteneur).
    $isLink = DK run --rm --entrypoint sh -v "${VolumePath}:${DataMount}" $Image -c "test -L '$DataMount/state.db' && echo link || echo file"
    $seen = "indetermine (code $LASTEXITCODE)"
    if ($isLink -eq "link") { $seen = "LIEN" } elseif ($isLink -eq "file") { $seen = "fichier ordinaire" }
    L ("state.db vu du conteneur : " + $seen)
    if ($gwLen -lt 0) { $gwLen = LogLength }

    if ($isLink -eq "link") {
        # Interruption APRES le renommage : lien retire, ancienne base remise en place.
        # Un chemin de base n'est JAMAIS supprime : seul le lien part, depuis le conteneur,
        # apres que `test -L` l'a prouve lien ; l'ancienne base ne remplace rien.
        $old = "$VolumePath\state.db.pre-migration-$Stamp"
        if (-not [System.IO.File]::Exists($old)) {
            L ("ANCIENNE BASE ABSENTE (" + $old + ") : rien touche, pauses laissees en place - decision operateur (rollback.txt)")
            exit 2
        }
        $null = DK run --rm --entrypoint sh -v "${VolumePath}:${DataMount}" $Image -c "test -L '$DataMount/state.db' && rm '$DataMount/state.db'"
        L ("lien retire : code " + $LASTEXITCODE)
        if ($status -ne "") { $null = DK rm -f $ContainerName; L ("conteneur retire : code " + $LASTEXITCODE) }
        if ([System.IO.File]::Exists("$VolumePath\state.db")) {
            # Le lien tient : sans le volume, il pendrait et le bot partirait sur une base VIDE.
            # La copie du volume date de l'arret du conteneur (coherente), elle n'a pas ete verifiee.
            L "lien NON retire : le bot repart sur la copie du volume (non verifiee) - decision operateur (rollback.txt)"
            Recreated "conteneur recree AVEC le volume" -WithStateVolume
        } else {
            [System.IO.File]::Move($old, "$VolumePath\state.db")
            L "ancienne base remise en place"
            $prevRestore = "$VolumePath\restore-config.sh.pre-migration-$Stamp"
            if ([System.IO.File]::Exists($prevRestore)) {
                [System.IO.File]::Copy($prevRestore, "$VolumePath\restore-config.sh", $true)
                L "restore-config.sh precedent remis en place"
            }
            Recreated "conteneur recree SANS le volume"
        }
        LiftAfterBoot "retour a l'etat d'avant par le gardien" $gwLen
    } elseif ($isLink -eq "file") {
        # Interruption AVANT le renommage : l'ancienne base est intacte a sa place.
        if ($status -ne "") {
            $null = DK start $ContainerName
            L ("docker start : code " + $LASTEXITCODE)
        } else {
            Recreated "conteneur recree SANS le volume"
        }
        LiftAfterBoot "relance sans le volume par le gardien" $gwLen
    } else {
        L "ETAT INDETERMINE : rien touche, pauses laissees en place - decision operateur (rollback.txt)"
        exit 2
    }

    $final = DK inspect --format '{{.State.Status}}' $ContainerName
    L ("etat final : " + $final)
    if ($final -eq "running") { $exitCode = 0 }
} catch {
    L ("LE GARDIEN A ECHOUE : " + $_.Exception.Message + " - decision operateur (rollback.txt)")
    $exitCode = 1
}
exit $exitCode
