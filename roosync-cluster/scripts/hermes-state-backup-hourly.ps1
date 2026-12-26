# hermes-state-backup-hourly.ps1 - Copie COHERENTE horaire de state.db
#
# Depuis la migration du 24/12, la base du bot vit dans un volume Docker NATIF
# (/opt/state/state.db) et n'est plus visible depuis le montage Windows. Les trois
# sauvegardes lisent donc /opt/data/state-backup.db, produit ici par l'API de
# sauvegarde SQLite (une sauvegarde ne lit jamais une base ouverte).
#
# Ecriture : <dst>.tmp puis rename (atomique) -> le fichier lu par les
# sauvegardes est toujours complet.
#
# Mesure du 24/12 (base encore sur le montage 9p) : une copie dure de 20 min a
# 6 h 17 (22 629 s, 15:17 -> 21:34Z). Trois defauts en decoulaient, corriges ici :
#   1. aucune exclusion mutuelle. La limite de 45 min de la tache arrete
#      l'instance suivie (pas le PowerShell enfant, qui finit la copie et ecrit
#      son OK), donc le tic horaire suivant repartait malgre IgnoreNew et ouvrait
#      une 2e copie sur le MEME <dst>.tmp.
#   2. sous PowerShell 5.1 (celui du lanceur), `2>&1` sur une commande native qui
#      ecrit sur stderr LEVE une erreur avant Write-Log : echec sans une ligne de
#      journal (prouve sur l'hote le 24/12 : RemoteException, code 1).
#   3. pas de ligne de debut quand la base native existe : une copie en vol
#      etait invisible.
#
# La limite de 45 min reste : elle donne un tic par heure pendant une copie
# longue, et ce tic devient une ligne SKIP. Une copie en vol depuis 8 h ou plus
# fait sortir en code 1 (ALERTE) : le LastTaskResult la signale.
#
# Usage : .\hermes-state-backup-hourly.ps1 [-DryRun]
param(
    [switch]$DryRun,
    [string]$ContainerName = "hermes",
    [string]$StateMount = "/opt/state",
    [string]$DataMount = "/opt/data",
    [string]$Src = "/opt/state/state.db",
    [string]$Dst = "/opt/data/state-backup.db",
    [string]$LogDir = "",
    [string]$LockName = "Local\Hermes-State-Backup",
    [int]$MaxInflightHours = 8
)

$ErrorActionPreference = "Stop"
$Invariant = [Globalization.CultureInfo]::InvariantCulture
$Helper = Join-Path $PSScriptRoot "state_backup.py"
if (-not $LogDir) { $LogDir = Join-Path $PSScriptRoot "..\logs" }
$LogFile = Join-Path $LogDir "state-backup.log"
$StampFile = Join-Path $LogDir "state-backup.inflight"

function Write-Log {
    param([string]$Text)
    $line = "[" + (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ") + "] " + $Text
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
    [System.IO.File]::AppendAllText($LogFile, $line + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
}

# Appel natif dont stderr est CAPTURE, pas lance : sous PowerShell 5.1 avec
# $ErrorActionPreference = "Stop", `2>&1` transforme la premiere ligne d'erreur
# d'une commande native en RemoteException terminante (mesure 24/12).
# Rend { Rc, Text } ; aucune ligne de journal ici (la valeur de retour est utilisee).
function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments)
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $out = & $Exe @Arguments 2>&1
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    $text = (($out | ForEach-Object { "$_" }) -join "`n").Trim()
    return [pscustomobject]@{ Rc = $rc; Text = $text }
}

if (-not (Test-Path $Helper)) { Write-Log "ERREUR helper absent : $Helper"; exit 1 }

# --- Une seule copie a la fois : mutex nomme, liber a la fin, et abandonne
# (donc repris) si le porteur meurt. ---
$lock = New-Object System.Threading.Mutex($false, $LockName)
$owns = $false
try { $owns = $lock.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owns = $true }
if (-not $owns) {
    $age = "depart inconnu"
    $alert = $false
    if (Test-Path $StampFile) {
        $since = (Get-Content -Path $StampFile -Raw).Trim()
        $age = "depart : $since"
        try {
            # AssumeUniversal SEUL convertit le timestamp (UTC) comme s'il etait
            # local -> un tampon de l'heure courante lisait "-1.0 h" en hiver.
            # Il faut AssumeUniversal + AdjustToUniversal (mesure au banc 24/12).
            $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
            $t0 = [DateTime]::ParseExact($since, "yyyy-MM-ddTHH:mm:ssZ", $Invariant, $styles)
            $hours = ((Get-Date).ToUniversalTime() - $t0).TotalHours
            $age = [string]::Format($Invariant, "depart : {0}, il y a {1:N1} h", $since, $hours)
            if ($hours -ge $MaxInflightHours) { $alert = $true }
        } catch { }
    }
    if ($alert) {
        Write-Log "ALERTE une copie est en vol depuis trop longtemps ($age)"
        exit 1
    }
    Write-Log "SKIP une copie est deja en cours ($age) - tic ignore"
    Write-Host "SKIP : copie deja en cours ($age) - tic ignore"
    exit 0
}

if ($DryRun) {
    Write-Host "DRY RUN : verrou libre, copie $Src -> $Dst via $Helper (conteneur $ContainerName) - rien d'ecrit"
    $lock.ReleaseMutex() | Out-Null
    $lock.Dispose()
    exit 0
}

try {
    $r = Invoke-Native docker @("inspect", "--format", "{{.State.Status}}", $ContainerName)
    if ($r.Rc -ne 0) { Write-Log "ERREUR docker inspect (rc=$($r.Rc)) : $($r.Text)"; exit 1 }
    if ($r.Text -ne "running") { Write-Log "conteneur $ContainerName : $($r.Text) - copie reportee"; exit 0 }

    # Le helper est pousse dans le conteneur (/tmp suffit : il n'est relu qu'ici).
    # Source : la base NATIVE si la migration est faite, sinon la base ordinaire d'avant
    # migration. Si aucune n'existe, rien a copier (pas d'erreur : l'organe est horaire).
    $r = Invoke-Native docker @("exec", $ContainerName, "sh", "-c", "test -f '$Src' && echo yes || echo no")
    if ($r.Rc -ne 0) { Write-Log "ERREUR docker exec (rc=$($r.Rc)) : $($r.Text)"; exit 1 }
    if ($r.Text -ne "yes") {
        $r = Invoke-Native docker @("exec", $ContainerName, "sh", "-c", "test -f '$DataMount/state.db' && test ! -L '$DataMount/state.db' && echo yes || echo no")
        if ($r.Rc -ne 0) { Write-Log "ERREUR docker exec (rc=$($r.Rc)) : $($r.Text)"; exit 1 }
        if ($r.Text -eq "yes") {
            $Src = "$DataMount/state.db"
            Write-Log "base native absente : copie depuis $Src (avant migration)"
        } else {
            Write-Log "aucune base a copier (ni $StateMount/state.db ni $DataMount/state.db) : rien a faire"
            exit 0
        }
    }

    $r = Invoke-Native docker @("cp", $Helper, "${ContainerName}:/tmp/state_backup.py")
    if ($r.Rc -ne 0) { Write-Log "ERREUR docker cp du helper a echoue (rc=$($r.Rc)) : $($r.Text)"; exit 1 }

    $began = (Get-Date).ToUniversalTime()
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
    [System.IO.File]::WriteAllText($StampFile, $began.ToString("yyyy-MM-ddTHH:mm:ssZ"))
    Write-Log "DEBUT $Src -> $Dst (conteneur $ContainerName, pid $PID)"

    $r = Invoke-Native docker @("exec", $ContainerName, "sh", "-c", "python3 /tmp/state_backup.py --src '$Src' --dst '$Dst'")
    $dur = [int]((Get-Date).ToUniversalTime() - $began).TotalSeconds
    if ($r.Rc -ne 0) {
        Write-Log "ERREUR copie (rc=$($r.Rc), $dur s) : $($r.Text)"
        exit 1
    }
    Write-Log "OK $($r.Text)"
    exit 0
}
finally {
    if (Test-Path $StampFile) { Remove-Item -Path $StampFile -Force -ErrorAction SilentlyContinue }
    try { $lock.ReleaseMutex() } catch { }
    $lock.Dispose()
}
