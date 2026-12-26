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
    [int]$PollMs = 5000
)
$ErrorActionPreference = "Continue"
$LogFile = "$Evidence\guardian.log"

function L([string]$Text) {
    [System.IO.File]::AppendAllText($LogFile, ([DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ") + " " + $Text + "`n"))
}
# NB : pas de fonction nommee `Docker` - `& 'docker'` resoudrait vers elle (fonction avant
# l'executable) et bouclerait jusqu'au depassement de profondeur d'appels (mesure 26/12, S7).
function DK { return ((& $script:DockerExe @args 2>$null) -join " ").Trim() }
function Alive([int]$ProcessId) {
    try { [void][System.Diagnostics.Process]::GetProcessById($ProcessId); return $true } catch { return $false }
}
function RunLine([switch]$WithStateVolume) {
    # Meme ligne que le script de migration (Configuration du siege : 8g/8g, pids 1024).
    # Aucun guillemet dans l'argument : PowerShell les ajoute lui-meme autour d'une valeur
    # qui en a besoin (un guillemet ecrit ici ferait partie de la valeur recue par docker).
    $mounts = @("-v", ('{0}:{1}' -f $script:VolumePath, $script:DataMount))
    if ($WithStateVolume) { $mounts += @("-v", ('{0}:{1}' -f $script:StateVolume, $script:StateMount)) }
    return ((& $script:DockerExe run -d --name $script:ContainerName --restart unless-stopped --memory 8g --memory-swap 8g --pids-limit 1024 @mounts $script:Image gateway run 2>$null) -join " ").Trim()
}

L ("gardien demarre : pid " + $PID + ", script " + $ScriptPid + ", conteneur " + $ContainerName)
$start = [DateTime]::UtcNow
while ((Alive $ScriptPid) -and (([DateTime]::UtcNow - $start).TotalSeconds -lt $MaxSeconds)) {
    [System.Threading.Thread]::Sleep($PollMs)
}
if (Alive $ScriptPid) {
    L ("le script est encore vivant apres " + $MaxSeconds + " s : le gardien s'arrete sans rien toucher")
    exit 3
}
L "script termine"

$exitCode = 1
try {
    $status = DK inspect --format '{{.State.Status}}' $ContainerName
    if ($status -eq "running") { L ("conteneur en cours : rien a faire"); exit 0 }
    if ($status -ne "") { L ("conteneur present, etat " + $status) } else { L "conteneur absent" }

    # Lien ou fichier ordinaire : demande a un conteneur annexe (entrypoint sh), jamais a l'hote
    # (Windows peut ne pas voir un lien pose depuis le conteneur).
    $isLink = DK run --rm --entrypoint sh -v "${VolumePath}:${DataMount}" $Image -c "test -L '$DataMount/state.db' && echo link || echo file"
    $seen = "indetermine (code $LASTEXITCODE)"
    if ($isLink -eq "link") { $seen = "LIEN" } elseif ($isLink -eq "file") { $seen = "fichier ordinaire" }
    L ("state.db vu du conteneur : " + $seen)

    if ($isLink -eq "link") {
        # Interruption APRES le renommage : lien retire, ancienne base remise en place.
        # Un chemin de base n'est JAMAIS supprime : seul le lien part, depuis le conteneur,
        # apres que `test -L` l'a prouve lien ; l'ancienne base ne remplace rien.
        $old = "$VolumePath\state.db.pre-migration-$Stamp"
        if (-not [System.IO.File]::Exists($old)) {
            L ("ANCIENNE BASE ABSENTE (" + $old + ") : rien touche - decision operateur (rollback.txt)")
            exit 2
        }
        $null = DK run --rm --entrypoint sh -v "${VolumePath}:${DataMount}" $Image -c "test -L '$DataMount/state.db' && rm '$DataMount/state.db'"
        L ("lien retire : code " + $LASTEXITCODE)
        if ($status -ne "") { $null = DK rm -f $ContainerName; L ("conteneur retire : code " + $LASTEXITCODE) }
        if ([System.IO.File]::Exists("$VolumePath\state.db")) {
            # Le lien tient : sans le volume, il pendrait et le bot partirait sur une base VIDE.
            # La copie du volume date de l'arret du conteneur (coherente), elle n'a pas ete verifiee.
            L "lien NON retire : le bot repart sur la copie du volume (non verifiee) - decision operateur (rollback.txt)"
            $null = RunLine -WithStateVolume
            L ("conteneur recree AVEC le volume : code " + $LASTEXITCODE)
        } else {
            [System.IO.File]::Move($old, "$VolumePath\state.db")
            L "ancienne base remise en place"
            $prevRestore = "$VolumePath\restore-config.sh.pre-migration-$Stamp"
            if ([System.IO.File]::Exists($prevRestore)) {
                [System.IO.File]::Copy($prevRestore, "$VolumePath\restore-config.sh", $true)
                L "restore-config.sh precedent remis en place"
            }
            $null = RunLine
            L ("conteneur recree SANS le volume : code " + $LASTEXITCODE)
        }
    } elseif ($isLink -eq "file") {
        # Interruption AVANT le renommage : l'ancienne base est intacte a sa place.
        if ($status -ne "") {
            $null = DK start $ContainerName
            L ("docker start : code " + $LASTEXITCODE)
        } else {
            $null = RunLine
            L ("conteneur recree SANS le volume : code " + $LASTEXITCODE)
        }
    } else {
        L "ETAT INDETERMINE : rien touche - decision operateur (rollback.txt)"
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
