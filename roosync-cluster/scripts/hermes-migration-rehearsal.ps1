# hermes-migration-rehearsal.ps1 - repetition du tir 4 de la migration state.db sur une COPIE de travail
#
# Pourquoi (roo-extensions #5843, condition (iii) du tir 4 : 'the real opener tested, not only the
# script') : hermes-migrate-state-db-volume.ps1 -Apply exige, avant tout geste, un fichier
# -OpenerProof = le resultat d'une repetition REUSSIE de CE script sur la VRAIE image du siege
# (meme sha256 de script, meme id d'image). Ce harnais la produit : il monte une copie de travail
# (home de travail, volume de travail, conteneur de travail hermes-rehearsal-<variant>) a partir de
# l'image du siege et rejoue le protocole du tir 4 : pauser les jobs longs par l'interface du bot
# (hermes-hold-jobs.ps1), lancer le script, lire son verdict.
#
# Rien de la production n'est touche : conteneur de travail, volume de travail, home de travail sous
# $WorkRoot ; aucun secret (le .env.secrets de travail ne porte qu'un jeton factice pour le bus) ;
# aucun appel Telegram (pas de jeton) ; le bus est un serveur HTTP factice local qui rend une boite
# myia-ai-01:hermes-agent (scenario regle par variant).
#
# Deux regles mesurees le 27/12 a 01:14Z (incident, voir SEAT-AI-01.md) :
#  - le conteneur de travail est CREE sans tourner, ses montages sont RELUS par Docker (home de
#    travail seul, marque par ce harnais), il n'est lance que s'ils sont exactement cela ; une
#    ligne `-v ${home}:...` avait monte la racine du profil utilisateur dans cinq passerelles ;
#  - les bases (state.db, executions.db) sont creees par la passerelle de l'image (phase de
#    fabrication : demarrage, ordonnanceur atteint, arret propre, second demarrage). Une base
#    ecrite a la main n'a pas son schema : "no such column: session_id", boucle de plantage.
#
# Une troisieme regle, mesuree le 27/12 a 03:10Z : le depot impose `*.ps1 text eol=crlf`
# (.gitattributes) alors que la copie de travail de la lane est en LF (i/lf w/lf, attr eol=crlf) --
# memes caracteres, autres octets. L'empreinte d'identite du script de migration est donc celle
# de son texte sans les CR, et le variant launcher tourne sur les trois scripts de travail
# convertis en CRLF (la forme d'un checkout neuf), avec la preuve produite sur les octets LF.
#
# L'etat de PRODUCTION au tir 4 est rejoue : le volume d'etat preexiste (cree au tir 2), avec une
# copie perimee et ses sidecars (ok, launcher, eloop : volume amorce avant la passe, relu apres).
#
# Une quatrieme regle, mesuree le 27/12 a 03:14Z (serie de 03:12Z) : Docker Desktop rend une source
# Windows tantot `C:\chemin`, tantot sa forme interne dans la VM `/run/desktop/mnt/host/c/chemin`,
# de facon INTERMITTENTE (2 recreations correctes refusees sur 4 dans cette serie ; sur les 15
# recreations du chemin de migration faites avant le correctif, 13 avaient rendu la forme Windows
# et 2 la forme VM ; la sonde T6 de 03:28Z l'a rendue aussi, sans son sur-ensemble T7). Le conteneur
# porte le bon dossier ; seule la representation change, et l'ordre des montages aussi. Toute reluse
# (harnais, script de migration, gardien) ramene les deux formes a la forme Windows avant de
# comparer ; la parite des trois textes est verifiee au debut de chaque serie
# (Test-BindCanonicalParity), la forme n'etant pas forcement rencontree en une serie.
#
# Variants (un conteneur a la fois) :
#   ok              geste complet en mode -Rehearsal : exit 0, verdict WAL VU PAR LA PASSERELLE,
#                   holds_survived_stop=True, holds_lifted=True, jobs reconduits 3/3.
#                   Ecrit rehearsal-result.txt (la preuve -OpenerProof des tirs suivants).
#   launcher        le chemin REEL du tireur : -Apply -OpenerProof rehearsal-result.txt, SANS
#                   -Rehearsal, sur les scripts de travail en CRLF : la condition (iii) est
#                   exercee de bout en bout -> exit 0.
#   eloop           restart script deploye sabote (chown -h 0:0 du lien a 8e) : la passerelle boucle
#                   (tir 3) -> 2 exceptions -> repli, bot relance sans le volume, pauses levees.
#   ok-killed       script TUE 5 s apres la recreation -> gardien : passerelle stable -> pauses levees.
#   eloop-killed    script TUE 17 s apres la recreation -> gardien : 2 morts -> retour arriere -> pauses levees.
#   noholds         aucune pause posee -> refus au lancement (i), rien d'arrete.
#   inbox-new-letter  une lettre HIGH du tireur plus recente que la lecture attestee -> refus (ii), pauses levees.
#   inbox-wrong-box   le bus rend une autre boite (as: non honore) -> refus (ii), pauses levees.
#   inbox-urgent      un URGENT d'une autre lane plus recent que la lecture attestee -> refus (ii), pauses levees.
#   inbox-late-letter la lettre arrive PENDANT l'attente -> refus a la relecture d'avant-arret (1a), rien d'arrete, pauses levees.
#   no-opener-proof -Apply sans -OpenerProof -> refus (iii), pauses CONSERVEES (tireur).
#   stale-proof     -Apply avec une preuve d'un AUTRE script -> refus (iii), pauses CONSERVEES.
#
# Usage :
#   .\hermes-migration-rehearsal.ps1 -Variant ok              # plan (rien n'est fait)
#   .\hermes-migration-rehearsal.ps1 -Variant ok -Apply       # la repetition
#   .\hermes-migration-rehearsal.ps1 -Variant all -Apply      # toute la serie (ok d'abord : produit la preuve)
# Windows PowerShell 5.1 (le lanceur du tireur). ASCII seulement. Un conteneur de travail a la fois.
param(
    [string]$Variant = "ok",
    [switch]$Apply,
    [string]$WorkRoot = "",
    [string]$Image = "",
    [int]$BootWaitSeconds = 240,
    [int]$QuietWaitSeconds = 30,
    [int]$GatewayWaitSeconds = 90
)
$ErrorActionPreference = "Continue"
$AllVariants = @("ok", "launcher", "eloop", "ok-killed", "eloop-killed", "noholds", "inbox-new-letter",
    "inbox-wrong-box", "inbox-urgent", "inbox-late-letter", "no-opener-proof", "stale-proof")
$JOBIDS = @("hermes-pr-review-ai01", "99adb22edff5", "hermes-cluster-tour-ai01")
if (-not $WorkRoot) { $WorkRoot = "$env:USERPROFILE\hermes-backups\migration-rehearsal" }
if (-not $Image) { $Image = (& docker inspect --format '{{.Config.Image}}' hermes 2>$null | Out-String).Trim() }
if (-not $Image) { $Image = "hermes-agent:sync-20261203" }
$Src = $PSScriptRoot
$ScriptSrc = Join-Path $Src "hermes-migrate-state-db-volume.ps1"
$GuardianSrc = Join-Path $Src "hermes-migration-guardian.ps1"
$HoldSrc = Join-Path $Src "hermes-hold-jobs.ps1"
$RestoreSrc = Join-Path $Src "hermes-restore-config.sh"
$HotfixSrc = Join-Path (Split-Path -Parent $Src) "hotfixes\20261226\run_runtime.py"
$PSEXE = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"

if (-not $Apply) {
    Write-Host "=== REPETITION du tir 4 (plan : rien n'est lance) ==="
    Write-Host "  image      : $Image"
    Write-Host "  travail    : $WorkRoot\run-<horodate>-<variant>\ (home, scripts, backups, hotfix)"
    Write-Host "  conteneur  : hermes-rehearsal-<variant>  (volume de travail hermes-state-rehearsal-<variant>)"
    Write-Host "  regle      : cree sans tourner, montages relus par Docker (home de travail seul), puis lance"
    Write-Host "  fabrication: la passerelle de l'image cree les bases du home de travail (demarrage, arret, second demarrage)"
    Write-Host "  production : volume d'etat preexistant amorce (copie perimee + sidecars) pour ok, launcher, eloop ; launcher en CRLF"
    Write-Host "  variants   : $($AllVariants -join ', ')"
    Write-Host "  preuve produite par ok : $WorkRoot\rehearsal-result.txt (consommee par -Variant launcher)"
    exit 0
}

if ($Variant -eq "all") { $targets = $AllVariants }
elseif ($AllVariants -contains $Variant) { $targets = @($Variant) }
else { throw "variant inconnu : $Variant (connus : $($AllVariants -join ', '))" }
foreach ($f in @($ScriptSrc, $GuardianSrc, $HoldSrc, $RestoreSrc, $HotfixSrc)) { if (-not (Test-Path -LiteralPath $f)) { throw "fichier source absent : $f" } }
New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null
$Stamp = (Get-Date).ToUniversalTime().ToString("yyyyMMdd-HHmmssZ")
$Summary = New-Object System.Collections.Generic.List[string]
$Failures = 0

function Say2([string]$Text) { Write-Host ("[" + (Get-Date).ToUniversalTime().ToString("HH:mm:ss") + "Z] " + $Text); $script:Summary.Add($Text) }
function Dock { return ((& docker @args 2>$null) -join "`n").Trim() }
function Fail([string]$Text) { Say2 ("  ECHEC : " + $Text); $script:Failures++ }

# --- le bus factice (python, stdlib) -----------------------------------------------------------
$BusPy = @'
import json, sys
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT = int(sys.argv[1]); SCEN = sys.argv[2]; COUNT = sys.argv[3]

def iso(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%S.") + "%03dZ" % (dt.microsecond // 1000)

def old_msgs():
    out = []
    for i in range(45):
        out.append({"id": "fake-old-%02d" % i, "from": "myia-ai-01:vllm", "subject": "rapport ancien %d" % i,
                    "priority": "MEDIUM", "status": "read", "timestamp": "2026-01-01T00:00:%02d.000Z" % (i % 60),
                    "preview": "x"})
    return out

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def _send(self, code, obj=None):
        body = b"" if obj is None else json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n).decode("utf-8", "replace")
        try:
            req = json.loads(raw)
        except Exception:
            req = {}
        m = req.get("method") or ""
        if m == "initialize":
            self._send(200, {"jsonrpc": "2.0", "id": req.get("id"), "result": {"protocolVersion": "2024-11-05", "capabilities": {}, "serverInfo": {"name": "fake-bus", "version": "1.0"}}})
            return
        if m.startswith("notifications/"):
            self._send(202)
            return
        if m == "tools/call":
            a = (req.get("params") or {}).get("arguments") or {}
            page = int(a.get("page") or 1); per = int(a.get("per_page") or 20)
            scen = "ok"
            try:
                scen = open(SCEN).read().strip() or "ok"
            except Exception:
                pass
            cnt = 0
            try:
                cnt = int(open(COUNT).read().strip() or "0")
            except Exception:
                pass
            cnt += 1
            try:
                open(COUNT, "w").write(str(cnt))
            except Exception:
                pass
            machine, ws = "myia-ai-01", "hermes-agent"
            if scen == "inbox-wrong-box":
                ws = "autre-workspace"
            msgs = old_msgs()
            new = None
            if scen == "inbox-new-letter" or (scen == "inbox-late-letter" and cnt >= 2):
                new = {"id": "fake-lettre-tireur-%d" % cnt, "from": "myia-ai-01:Maintenance", "subject": "nouvelle lettre du tireur", "priority": "HIGH", "status": "unread", "timestamp": iso(datetime.now(timezone.utc)), "preview": "x"}
            if scen == "inbox-urgent":
                new = {"id": "fake-urgent", "from": "myia-ai-01:roo-extensions", "subject": "urgent", "priority": "URGENT", "status": "unread", "timestamp": iso(datetime.now(timezone.utc)), "preview": "x"}
            if new:
                msgs = [new] + msgs
            total = len(msgs)
            chunk = msgs[(page - 1) * per: page * per]
            inner = {"machine_id": machine, "workspace_id": ws, "total": total, "unread": 1 if new else 0, "page": page, "per_page": per, "messages": chunk}
            text = "```json\n" + json.dumps(inner, indent=2) + "\n```"
            self._send(200, {"jsonrpc": "2.0", "id": req.get("id"), "result": {"content": [{"type": "text", "text": text}]}})
            return
        self._send(200, {"jsonrpc": "2.0", "id": req.get("id"), "error": {"code": -32601, "message": "method not found"}})

HTTPServer(("127.0.0.1", PORT), H).serve_forever()
'@
$BusFile = Join-Path $WorkRoot "fake-bus.py"
[System.IO.File]::WriteAllText($BusFile, $BusPy, (New-Object System.Text.UTF8Encoding($false)))
# Port libre pour le bus factice.
$tl = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
$tl.Start(); $Port = $tl.LocalEndpoint.Port; $tl.Stop()
$ScenFile = Join-Path $WorkRoot "fake-bus-scenario.txt"
$CountFile = Join-Path $WorkRoot "fake-bus-count.txt"
[System.IO.File]::WriteAllText($ScenFile, "ok", (New-Object System.Text.UTF8Encoding($false)))
[System.IO.File]::WriteAllText($CountFile, "0", (New-Object System.Text.UTF8Encoding($false)))
$BusUrl = "http://127.0.0.1:$Port/roo-state-manager/mcp"
$Bus = Start-Process -FilePath "python" -ArgumentList @($BusFile, "$Port", $ScenFile, $CountFile) -WindowStyle Hidden -PassThru
Start-Sleep -Seconds 1
if ($Bus.HasExited) { throw "le bus factice n'a pas demarre (python $BusFile)" }
Say2 ("bus factice : pid " + $Bus.Id + " port $Port ; image $Image ; travail $WorkRoot")

# --- donnees de travail : les bases viennent de l'image (phase de fabrication, voir 3b) ---------

function Build-Stub([string]$RepoRestore, [switch]$Sabotage) {
    $t = [System.IO.File]::ReadAllText($RepoRestore)
    $a = $t.IndexOf("# 5. Fix jobs.json format"); $b = $t.IndexOf("# 5b. Ensure #2505", $a)
    if ($a -lt 0 -or $b -le $a) { throw "extraction de la section 5 du restore script impossible" }
    $s5 = $t.Substring($a, $b - $a)
    $c = $t.IndexOf("# 8d. RooSync hotfix 2026-12-23"); $d = $t.IndexOf("# 9. Verify everything", $c)
    if ($c -lt 0 -or $d -le $c) { throw "extraction des sections 8d..8e du restore script impossible" }
    $s8 = $t.Substring($c, $d - $c)
    if ($Sabotage) {
        $needle = 'chown -h "$(id -u hermes):$(id -g hermes)" "$1"'
        if (-not $s8.Contains($needle)) { throw "sabotage eloop : ligne chown -h de _state_link_to_hermes introuvable" }
        $s8 = $s8.Replace($needle, 'chown -h 0:0 "$1"')
    }
    $stub = (@(
            "#!/bin/bash"
            "# STUB de repetition (hermes-migration-rehearsal.ps1) : sections 5 et 8d/8d-bis/8e du vrai"
            "# hermes-restore-config.sh, VERBATIM. Rien d'autre : ni secrets, ni reseau, ni installation."
            "set -e"
            'DATA="/opt/data"'
            'echo "[stub] restore-config.sh (repetition)"'
            $s5
            $s8
            'echo "[stub] fin"'
        ) -join "`n")
    return ($stub -replace "`r", "")
}

function New-FakeJobs([string]$Path) {
    $now = [DateTimeOffset]::UtcNow
    $slot = $now.AddMinutes(25)
    $slotMin = $slot.Minute
    $next = (New-Object DateTimeOffset($slot.Year, $slot.Month, $slot.Day, $slot.Hour, $slotMin, 0, [TimeSpan]::Zero)).ToString("yyyy-MM-ddTHH:mm:ss+00:00")
    $created = $now.ToString("yyyy-MM-ddTHH:mm:ss+00:00")
    $names = @{ "hermes-pr-review-ai01" = "hermes-pr-review"; "99adb22edff5" = "hermes-notebook-audit"; "hermes-cluster-tour-ai01" = "hermes-cluster-tour" }
    $jobs = @()
    foreach ($id in $JOBIDS) {
        $jobs += [ordered]@{
            id = $id; name = $names[$id]; prompt = "repetition : ne rien faire (job factice, minute $slotMin)"; skills = @(); skill = $null
            model = $null; provider = $null; base_url = $null; script = $null; no_agent = $false; context_from = $null
            schedule = [ordered]@{ kind = "cron"; expr = "$slotMin * * * *"; display = "$slotMin * * * *" }
            schedule_display = "$slotMin * * * *"; repeat = [ordered]@{ times = $null; completed = 0 }
            enabled = $true; state = "scheduled"; paused_at = $null; paused_reason = $null; created_at = $created
            next_run_at = $next; last_run_at = $null; last_status = $null; last_error = $null; deliver = "local"
            origin = "rehearsal"; failure_streak = 0
        }
    }
    $doc = [ordered]@{ jobs = $jobs; updated_at = $created }
    [System.IO.File]::WriteAllText($Path, (($doc | ConvertTo-Json -Depth 8) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
}

function Get-HoldSummary([string]$HomeDir) {
    try {
        $jf = Join-Path $HomeDir "cron\jobs.json"
        $fs = [System.IO.File]::Open($jf, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try { $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8); $txt = $sr.ReadToEnd(); $sr.Dispose() } finally { $fs.Dispose() }
        $jobs = @(($txt | ConvertFrom-Json).jobs)
    } catch { return @{ Err = $_.Exception.Message } }
    $held = @(); $enabled = 0; $reasons = @()
    foreach ($id in $JOBIDS) {
        $j = @($jobs | Where-Object { "$($_.id)" -eq "$id" })
        if ($j.Count -eq 0) { continue }
        $r = "$($j[0].paused_reason)"
        if ($j[0].enabled -eq $true) { $enabled++ }
        if (($j[0].enabled -eq $false) -and $r.StartsWith("operator-hold:")) { $held += $id; $reasons += $r }
    }
    return @{ Jobs = $jobs; Enabled = $enabled; Held = $held; Reasons = $reasons; Err = "" }
}

function Get-TickCount([string]$Ctn) {
    $o = (& docker exec $Ctn sh -c "grep -c 'Cron scheduler will tick' /opt/data/logs/gateway.log 2>/dev/null || true" 2>$null | Out-String).Trim()
    if ($o -match '^\d+$') { return [int]$o } else { return -1 }
}
function Wait-Tick([string]$Ctn, [int]$Seconds, [int]$Baseline = 0) {
    # Attend une ligne d'ordonnanceur de PLUS que la ligne de base (un deuxieme boot ne rejoue pas
    # la ligne du premier).
    $dl = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $dl) {
        $n = Get-TickCount $Ctn
        if ($n -gt $Baseline) { return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}
function Test-Stopped([string]$Ctn, [int]$Seconds = 90) {
    $dl = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $dl) {
        $r = (& docker inspect --format '{{.State.Running}}' $Ctn 2>$null | Out-String).Trim()
        if ($r -eq "false") { return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}
function Get-ScratchGuardians([string]$Ctn) {
    # Le gardien de CE conteneur de travail (processus detache lance par le script de migration) :
    # reconnu au nom du script et au nom du conteneur dans sa ligne de commande (jamais un joker).
    return @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match 'hermes-migration-guardian' -and $_.CommandLine.Contains($Ctn) })
}
function Stop-ScratchGuardian([string]$Ctn) {
    # Le gardien ne doit pas voir le menage : conteneur absent apres la fin du script, il
    # recreerait (mesure 27/12 01:51Z : retour arriere deroule apres une reussite). On attend
    # sa fin propre (bornee), on ne l'arrete que s'il dure encore.
    $dl = (Get-Date).AddSeconds(120)
    while ((Get-Date) -lt $dl) {
        $procs = Get-ScratchGuardians $Ctn
        if ($procs.Count -eq 0) { return $true }
        Start-Sleep -Seconds 3
    }
    foreach ($gp in (Get-ScratchGuardians $Ctn)) {
        try { Stop-Process -Id $gp.ProcessId -Force -ErrorAction Stop; Say2 ("  gardien de travail encore vivant apres 120 s : arrete (pid " + $gp.ProcessId + ")") } catch { }
    }
    return $false
}

function Get-Evidence([string]$Backups) {
    if (-not (Test-Path -LiteralPath $Backups)) { return $null }
    $d = @(Get-ChildItem -LiteralPath $Backups -Directory -Filter "state-db-migration-*" | Sort-Object Name)
    if ($d.Count -eq 0) { return $null }
    return $d[-1].FullName
}
function Read-Text([string]$Path) { if ($Path -and (Test-Path -LiteralPath $Path)) { return [System.IO.File]::ReadAllText($Path) } else { return "" } }
function Field([string]$Text, [string]$Key) { if ($Text -match ("(?m)^" + [regex]::Escape($Key) + "=(.*)$")) { return $Matches[1].Trim() } else { return "" } }

$script:LastBindText = ""
function Assert-ScratchHome([string]$HomeDir) {
    # Le home de travail doit etre un dossier cree par ce harnais, sous sa racine de travail,
    # et porter sa marque. Rien d'autre n'est jamais monte dans un conteneur.
    $full = [System.IO.Path]::GetFullPath($HomeDir).TrimEnd('\')
    $wrk = [System.IO.Path]::GetFullPath($WorkRoot).TrimEnd('\')
    if (-not $full.StartsWith($wrk + '\', [System.StringComparison]::OrdinalIgnoreCase)) { throw "home de travail hors de la racine de travail : $full (racine $wrk)" }
    $prof = [System.IO.Path]::GetFullPath($env:USERPROFILE).TrimEnd('\')
    if ($full -ieq $prof -or $full -ieq ($prof + '\.hermes') -or $full.Length -le 3) { throw "home de travail interdit : $full" }
    if (-not (Test-Path -LiteralPath (Join-Path $full 'rehearsal-home.marker') -PathType Leaf)) { throw "marque absente du home de travail : $full" }
    if (-not (Test-Path -LiteralPath (Join-Path $full 'cron\jobs.json') -PathType Leaf)) { throw "jobs.json factice absent du home de travail : $full" }
}
function Assert-Binds([string]$Container, [string]$HomeDir) {
    # Relit les montages declares du conteneur : exactement un, home de travail -> /opt/data.
    $json = Dock inspect --format '{{json .HostConfig.Binds}}' $Container
    # Sous PowerShell 5.1, ConvertFrom-Json rend un tableau JSON comme UN objet (tableau imbrique) :
    # on aplatit explicitement, sinon le texte imprime est "System.Object[]".
    $parsed = $null
    try { $parsed = $json | ConvertFrom-Json } catch { $parsed = $null }
    $binds = @()
    if ($parsed -is [System.Array]) { $binds = @($parsed | ForEach-Object { [string]$_ }) }
    elseif ($null -ne $parsed -and "$parsed" -ne "") { $binds = @([string]$parsed) }
    $script:LastBindText = ($binds -join ' ; ')
    if ($binds.Count -ne 1) { return $false }
    # Les deux representations d'un meme chemin Windows (voir ConvertTo-BindCanonical).
    return ((ConvertTo-BindCanonical ([string]$binds[0])) -eq (ConvertTo-BindCanonical ([System.IO.Path]::GetFullPath($HomeDir).TrimEnd('\') + ':/opt/data')))
}

# Forme canonique d'un montage, pour comparer celui que Docker rend a celui qui etait demande :
# `<source>:<destination>`, en minuscules. Docker Desktop rend une source Windows sous deux formes :
# `C:\chemin`, ou sa forme interne dans la VM, `/run/desktop/mnt/host/c/chemin` -- et c'est
# INTERMITTENT (mesure 27/12 : recreations de 03:14Z et 03:18Z, sonde T6 de 03:28Z). Les deux sont
# ramenees a la forme Windows ; toute autre forme est gardee telle quelle. Meme fonction que dans
# le script de migration (ConvertTo-BindCanonical) et le gardien (BindCanonical) ; leur parite est
# verifiee au debut de chaque serie (Test-BindCanonicalParity).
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
# La forme que Docker rend etant intermittent, une serie ne la rencontre pas forcement : la
# conversion est donc eprouvee ici sur ses entrees, avec le texte MEME des trois scripts (extrait
# par leur AST). Rend le nombre d'ecarts.
function Test-BindCanonicalParity {
    $bad = 0
    $srcs = @(@{ Name = "migration"; Path = $ScriptSrc; Fn = "ConvertTo-BindCanonical"; As = "Canon_Migration" },
        @{ Name = "gardien"; Path = $GuardianSrc; Fn = "BindCanonical"; As = "Canon_Guardian" })
    foreach ($s in $srcs) {
        $tokens = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($s.Path, [ref]$tokens, [ref]$errs)
        # Le bloc de recherche est une fermeture : le nom cherche doit etre fixe AVANT l'appel.
        $fnName = $s.Fn
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName }.GetNewClosure(), $true)
        if (-not $fn) { Say2 ("  ECHEC : fonction " + $s.Fn + " introuvable dans " + $s.Path); $bad++; continue }
        Invoke-Expression ($fn.Extent.Text.Replace($s.Fn, $s.As))
    }
    $c = @(
        'C:\Users\MYIA\hermes-backups\migration-rehearsal\run-X\home:/opt/data',
        'c:\users\myia\hermes-backups\migration-rehearsal\run-x\home:/opt/data',
        '/run/desktop/mnt/host/c/Users/MYIA/hermes-backups/migration-rehearsal/run-X/home:/opt/data',
        '/run/desktop/mnt/host/c/users/myia/hermes-backups/migration-rehearsal/run-x/home:/opt/data',
        'C:\Users\MYIA\.hermes:/opt/data',
        '/run/desktop/mnt/host/c/Users/MYIA/.hermes:/opt/data',
        '/mnt/c/Users/MYIA/hermes-backups/migration-rehearsal/run-X/home:/opt/data',
        'hermes-state:/opt/state',
        'C:\Users\MYIA\hermes-backups\migration-rehearsal\run-X\home',
        ''
    )
    $impls = @("Canon_Migration", "Canon_Guardian", "ConvertTo-BindCanonical")
    $res = @{}
    foreach ($i in $impls) {
        $res[$i] = @()
        foreach ($x in $c) { $res[$i] += (& $i $x) }
    }
    for ($k = 0; $k -lt $c.Count; $k++) {
        if ("$($res[$impls[0]][$k])" -ne "$($res[$impls[1]][$k])" -or "$($res[$impls[0]][$k])" -ne "$($res[$impls[2]][$k])") { Say2 ("  ECHEC : les trois scripts canonicalisent differemment '" + $c[$k] + "'"); $bad++ }
    }
    $r0 = $res[$impls[0]]
    foreach ($k in @(1, 2, 3)) { if ($r0[$k] -ne $r0[0]) { Say2 ("  ECHEC : la forme " + $k + " du meme montage n'est pas ramenee a la forme Windows"); $bad++ } }
    if ($r0[5] -ne $r0[4]) { Say2 "  ECHEC : la forme VM du home de production n'est pas ramenee a sa forme Windows"; $bad++ }
    if ($r0[4] -eq $r0[0]) { Say2 "  ECHEC : deux dossiers differents ont la meme forme canonique"; $bad++ }
    if ($r0[6] -eq $r0[0] -or $r0[6] -eq $r0[4]) { Say2 "  ECHEC : une forme inconnue (/mnt/c/...) est acceptee comme un chemin connu"; $bad++ }
    if ($r0[7] -ne 'hermes-state:/opt/state') { Say2 "  ECHEC : un volume nomme est altere"; $bad++ }
    if ($r0[9] -ne '') { Say2 "  ECHEC : une entree vide n'est pas rendue vide"; $bad++ }
    if ($bad -eq 0) { Say2 ("  forme canonique des montages : parite des 3 scripts sur " + $c.Count + " entrees ; formes Windows et VM du meme chemin confondues, tout autre dossier refuse") }
    return $bad
}

function Seed-StaleVolume([string]$Vol, [string]$Img) {
    # L'etat REEL du volume de production au tir 4 (mesure 26/12 19:13Z) : le volume existe deja
    # (cree au tir 2), porte une copie perimee d'un essai precedent avec ses sidecars, et n'est pas
    # monte. Amorce : base et sidecars factices. Le conteneur auxiliaire porte --entrypoint et ne
    # monte QUE le volume de travail.
    $null = (& docker volume create $Vol 2>$null | Out-String).Trim()
    # Aucun guillemet double dans la commande (Windows PowerShell 5.1 tronque un argument -c qui en porte).
    $cmd = 'head -c 1048576 /dev/zero > /opt/state/state.db; head -c 32768 /dev/zero > /opt/state/state.db-wal; head -c 32768 /dev/zero > /opt/state/state.db-shm; ls -A /opt/state'
    $o = (& docker run --rm --entrypoint sh -v "${Vol}:/opt/state" $Img -c $cmd 2>$null | Out-String)
    if ($LASTEXITCODE -ne 0 -or -not $o.Trim()) { throw "amorcage du volume de travail $Vol a echoue : $o" }
    return (@($o -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join " ")
}
function Get-VolumeListing([string]$Vol, [string]$Img) {
    $o = (& docker run --rm --entrypoint sh -v "${Vol}:/opt/state" $Img -c 'ls -A /opt/state' 2>$null | Out-String)
    return (@($o -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join " ")
}
function Convert-ScriptsToCrlf([string]$Dir) {
    # La forme d'un checkout NEUF : le depot impose `*.ps1 text eol=crlf` (.gitattributes), la copie
    # de travail de la lane est en LF (mesure 27/12 03:10Z : i/lf w/lf, attr eol=crlf).
    $n = 0
    foreach ($sf in @("hermes-migrate-state-db-volume.ps1", "hermes-migration-guardian.ps1", "hermes-hold-jobs.ps1")) {
        $sp = Join-Path $Dir $sf
        [System.IO.File]::WriteAllText($sp, [regex]::Replace([System.IO.File]::ReadAllText($sp), "\r?\n", "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
    foreach ($b in [System.IO.File]::ReadAllBytes((Join-Path $Dir "hermes-migrate-state-db-volume.ps1"))) {
        if ($b -eq 13) { $n++ } elseif ($b -eq 10) { $n-- }
    }
    return $n
}

function Invoke-Variant([string]$Name) {
    Say2 ("=== variant " + $Name + " ===")
    $dir = Join-Path $WorkRoot ("run-" + $Stamp + "-" + $Name)
    $homeDir = Join-Path $dir "home"
    $scriptsDir = Join-Path $dir "scripts"
    $backups = Join-Path $dir "backups"
    $hotfixDir = Join-Path $dir "hotfixes\20261226"
    foreach ($d in @($dir, $homeDir, (Join-Path $homeDir "cron"), (Join-Path $homeDir "logs"), $scriptsDir, $backups, $hotfixDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    $ctn = "hermes-rehearsal-$Name"
    $vol = "hermes-state-rehearsal-$Name"
    $null = Stop-ScratchGuardian $ctn
    & docker rm -f $ctn 2>$null | Out-Null
    & docker volume rm $vol 2>$null | Out-Null

    # 1. la copie de travail : scripts identiques octet pour octet, stub du restore script, hotfix
    Copy-Item -LiteralPath $ScriptSrc -Destination (Join-Path $scriptsDir "hermes-migrate-state-db-volume.ps1")
    Copy-Item -LiteralPath $GuardianSrc -Destination $scriptsDir
    Copy-Item -LiteralPath $HoldSrc -Destination $scriptsDir
    Copy-Item -LiteralPath $HotfixSrc -Destination (Join-Path $hotfixDir "run_runtime.py")
    [System.IO.File]::WriteAllText((Join-Path $scriptsDir "hermes-restore-config.sh"), (Build-Stub -RepoRestore $RestoreSrc), (New-Object System.Text.UTF8Encoding($false)))
    if ($Name -like "eloop*") {
        [System.IO.File]::WriteAllText((Join-Path $scriptsDir "hermes-restore-config.sh"), (Build-Stub -RepoRestore $RestoreSrc -Sabotage), (New-Object System.Text.UTF8Encoding($false)))
    }
    # le restore script "precedent" du home (celui qu'un retour arriere remet en place) : non sabote
    [System.IO.File]::WriteAllText((Join-Path $homeDir "restore-config.sh"), (Build-Stub -RepoRestore $RestoreSrc), (New-Object System.Text.UTF8Encoding($false)))
    $(if ($Name -like "eloop*") { "sabotage eloop : chown -h 0:0 dans le restore script deploye" } else { "restore script deploye : stub non sabote" }) | ForEach-Object { Say2 ("  " + $_) }
    [System.IO.File]::WriteAllText((Join-Path $homeDir "rehearsal-home.marker"), ("hermes-rehearsal " + $Stamp + " " + $Name + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText((Join-Path $homeDir ".env.secrets"), "MCP_AUTH_TOKEN=jeton-factice-de-repetition`n", (New-Object System.Text.UTF8Encoding($false)))
    # Le chemin REEL du tireur, tel qu'un checkout neuf le delivre : les trois scripts de travail
    # en CRLF. La preuve d'ouvreur, produite par le variant ok sur les octets LF, doit etre acceptee
    # (empreinte d'identite = texte sans les CR) et le script doit aller jusqu'au verdict. Le
    # fichier qu'une passe ecrit pour sh est deja ecrit sans ses CR (gate.sh).
    if ($Name -eq "launcher") {
        $nEol = Convert-ScriptsToCrlf $scriptsDir
        if ($nEol -ne 0) { throw "conversion CRLF inattendue du script de travail : CR moins LF = $nEol" }
        $nCr = @([System.IO.File]::ReadAllBytes((Join-Path $scriptsDir "hermes-migrate-state-db-volume.ps1")) | Where-Object { $_ -eq 13 }).Count
        if ($nCr -lt 100) { throw "conversion CRLF inattendue : $nCr fins de ligne seulement" }
        Say2 ("  scripts de travail en CRLF (forme d'un checkout neuf : " + $nCr + " fins de ligne) ; la preuve d'ouvreur a ete produite sur les octets LF")
    }

    # 2. donnees de travail : TROIS jobs factices. Les bases (state.db, cron/executions.db, kanban.db)
    # ne sont pas fabriquees a la main : une base ecrite a la main n'a pas le schema de l'image
    # (mesure 27/12 01:34Z : "no such column: session_id", passerelle en boucle de plantage). C'est
    # la passerelle de l'image qui les cree (phase de fabrication, 3b), puis elle s'arrete.
    New-FakeJobs (Join-Path $homeDir "cron\jobs.json")

    # 3. le conteneur de travail (disposition d'avant : home seul, pas de volume d'etat).
    # Cree SANS etre lance : le point d'entree de l'image (une passerelle) ne tourne que si les
    # montages relus sont exactement le home de travail. Incident du 27/12 01:14Z : la ligne
    # portait ${home} (la variable automatique = C:\Users\<compte>), cinq passerelles de travail
    # ont demarre sur la racine du profil utilisateur.
    Assert-ScratchHome $homeDir
    $createOut = Dock create --name $ctn --memory 2g --memory-swap 2g --pids-limit 512 -v "${homeDir}:/opt/data" $Image gateway run
    if ($createOut -notmatch '^[0-9a-f]{12,64}$') { throw "docker create du conteneur de travail a echoue : $createOut" }
    $bindOk = Assert-Binds $ctn $homeDir
    if (-not $bindOk) {
        $null = Dock rm -f $ctn
        throw ("MONTAGE REFUSE pour $ctn (jamais lance) : " + $script:LastBindText + " -- attendu : " + $homeDir + ":/opt/data seul")
    }
    $startOut = Dock start $ctn
    if ($startOut -ne $ctn) { $null = Dock rm -f $ctn; throw "docker start du conteneur de travail a echoue : $startOut" }
    $cid0 = Dock inspect --format '{{.Id}}' $ctn
    if (-not (Wait-Tick $ctn $BootWaitSeconds 0)) { $null = Dock rm -f $ctn; throw "le bot de travail ($ctn) n'a pas atteint son ordonnanceur en $BootWaitSeconds s" }
    Say2 ("  fabrication : premiere passe de l'image atteinte (id " + $cid0.Substring(0, 12) + "), ordonnanceur atteint ; montage relu : " + $script:LastBindText)

    # 3b. phase de fabrication : arret propre, les bases creees par l'image restent dans le home ;
    # second demarrage = la disposition d'avant le tir.
    $base0 = Get-TickCount $ctn
    $null = Dock stop -t 60 $ctn
    if (-not (Test-Stopped $ctn)) { $null = Dock rm -f $ctn; throw "le bot de travail ($ctn) ne s'est pas arrete" }
    $made = Get-Item -LiteralPath (Join-Path $homeDir "state.db") -ErrorAction SilentlyContinue
    if (-not $made -or $made.Length -lt 10000) { $null = Dock rm -f $ctn; throw "la passerelle de l'image n'a pas cree state.db dans le home de travail" }
    $madeEx = Get-Item -LiteralPath (Join-Path $homeDir "cron\executions.db") -ErrorAction SilentlyContinue
    Say2 ("  bases creees par l'image : state.db " + $made.Length + " octets ; executions.db " + $(if ($madeEx) { $madeEx.Length } else { "ABSENTE" }) + " octets")
    $startOut = Dock start $ctn
    if ($startOut -ne $ctn) { $null = Dock rm -f $ctn; throw "second docker start du conteneur de travail a echoue : $startOut" }
    if (-not (Wait-Tick $ctn $BootWaitSeconds $base0)) { $null = Dock rm -f $ctn; throw "le bot de travail ($ctn) n'a pas atteint son ordonnanceur au second boot en $BootWaitSeconds s" }
    Start-Sleep -Seconds 5
    Say2 "  bot de travail demarre sur la disposition d'avant (home seul), ordonnanceur atteint"

    # 3c. le volume d'etat PREEXISTE (production au tir 4) : copie perimee d'un essi precedent et
    # ses sidecars, non monte. Le script doit ecarter les sidecars (deplaces, dates, jamais
    # supprimes) et ecraser la copie perimee ; relu dans le volume en fin de passe (etape 7).
    $staleVol = ($Name -eq "ok" -or $Name -eq "launcher" -or $Name -eq "eloop")
    if ($staleVol) {
        $seed = Seed-StaleVolume $vol $Image
        Say2 ("  volume de travail preexistant, amarre d'une copie perimee et de ses sidecars : " + $seed)
    }

    # 4. scenario du bus + poses
    $scen = "ok"
    if ($Name -eq "inbox-new-letter") { $scen = "inbox-new-letter" }
    if ($Name -eq "inbox-wrong-box") { $scen = "inbox-wrong-box" }
    if ($Name -eq "inbox-urgent") { $scen = "inbox-urgent" }
    if ($Name -eq "inbox-late-letter") { $scen = "inbox-late-letter" }
    [System.IO.File]::WriteAllText($ScenFile, $scen, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText($CountFile, "0", (New-Object System.Text.UTF8Encoding($false)))
    $poseHolds = ($Name -ne "noholds")
    if ($poseHolds) {
        $lu = [DateTimeOffset]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
        $poseOut = (& $PSEXE -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptsDir "hermes-hold-jobs.ps1") -Action pose -InboxLu $lu -ContainerName $ctn -VolumePath $homeDir -Letter ("rehearsal-" + $Name) -By "rehearsal" 2>&1 | Out-String)
        $poseRc = $LASTEXITCODE
        [System.IO.File]::WriteAllText((Join-Path $dir "pose.txt"), $poseOut, (New-Object System.Text.UTF8Encoding($false)))
        if ($poseRc -ne 0) { Say2 $poseOut; throw "la pose des pauses a echoue (code $poseRc) : voir $dir\pose.txt" }
        Say2 ("  pauses posees (inbox-lu=$lu) : " + (($poseOut -split "`r?`n" | Where-Object { $_ -match 'EN PAUSE' }) -join " | "))
    } else {
        Say2 "  aucune pause posee (variant noholds)"
    }
    $h1 = Get-HoldSummary $homeDir
    Say2 ("  jobs avant le tir : enabled=" + $h1.Enabled + "/3 held=" + $h1.Held.Count)

    # 5. le script, par le lanceur du tireur (powershell.exe 5.1, -File)
    $sCopy = Join-Path $scriptsDir "hermes-migrate-state-db-volume.ps1"
    $sArgs = @("-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", $sCopy,
        "-ContainerName", $ctn, "-VolumePath", $homeDir, "-BackupRoot", $backups, "-StateVolume", $vol,
        "-BusUrl", $BusUrl, "-QuietWaitSeconds", "$QuietWaitSeconds", "-GatewayWaitSeconds", "$GatewayWaitSeconds")
    if ($Name -eq "ok" -or $Name -eq "eloop" -or $Name -eq "ok-killed" -or $Name -eq "eloop-killed" -or $Name -eq "noholds" -or $Name -like "inbox-*") {
        $sArgs += @("-Rehearsal", "-Apply")
    } elseif ($Name -eq "launcher") {
        $proof = Join-Path $WorkRoot "rehearsal-result.txt"
        if (-not (Test-Path -LiteralPath $proof)) { throw "rehearsal-result.txt absent : lancer -Variant ok -Apply d'abord" }
        $sArgs += @("-Apply", "-OpenerProof", $proof)
    } elseif ($Name -eq "no-opener-proof") {
        $sArgs += @("-Apply")
    } elseif ($Name -eq "stale-proof") {
        $bad = Join-Path $dir "stale-proof.txt"
        $fake = "variant=ok`nverdict=WAL VU PAR LA PASSERELLE`nscript_sha256=" + ("0" * 64) + "`nimage_id=" + (Dock inspect --format '{{.Image}}' $ctn) + "`n"
        [System.IO.File]::WriteAllText($bad, $fake, (New-Object System.Text.UTF8Encoding($false)))
        $sArgs += @("-Apply", "-OpenerProof", $bad)
    }
    $t0 = Get-Date
    $p = Start-Process -FilePath $PSEXE -ArgumentList $sArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $dir "script-out.txt") -RedirectStandardError (Join-Path $dir "script-err.txt")
    # Le handle doit etre ouvert PENDANT que le processus vit : sans lui, ExitCode est illisible
    # apres coup (Start-Process -PassThru de Windows PowerShell 5.1).
    try { $null = $p.Handle } catch { }
    $killed = $false
    if ($Name -eq "ok-killed" -or $Name -eq "eloop-killed") {
        $delay = 5; if ($Name -eq "eloop-killed") { $delay = 17 }
        $dl = (Get-Date).AddSeconds(600); $seen = $false
        while ((Get-Date) -lt $dl) {
            $m = Dock inspect --format '{{.State.Running}}|{{range .Mounts}}{{.Name}} {{end}}' $ctn
            if ($m -match '^true\|' -and $m -match [regex]::Escape($vol)) { $seen = $true; break }
            if ($p.HasExited) { break }
            Start-Sleep -Seconds 2
        }
        if (-not $seen) { Fail "recreation jamais vue (le script a fini avant ?)" }
        else {
            Start-Sleep -Seconds $delay
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $killed = $true; Say2 ("  script TUE " + $delay + " s apres la recreation (pid " + $p.Id + ")") } catch { Fail ("Stop-Process : " + $_.Exception.Message) }
        }
    }
    $waited = $p.WaitForExit(1500000)
    if (-not $waited) { Fail "le script n'a pas fini en 1500 s (pid $($p.Id))" }
    $exit = $null
    try { if ($p.HasExited) { $exit = [int]$p.ExitCode } } catch { Say2 ("  (code de sortie illisible : " + $_.Exception.Message + ")") }
    $dur = [int]((Get-Date) - $t0).TotalSeconds
    Say2 ("  script termine : code " + $(if ($null -eq $exit) { "?" } else { "$exit" }) + " ; duree " + $dur + " s")

    # 6. le gardien, s'il a ete lance (script tue) : attendre son verdict
    $ev = Get-Evidence $backups
    if ($killed -or ($Name -eq "ok-killed") -or ($Name -eq "eloop-killed")) {
        $dl = (Get-Date).AddSeconds(700); $done = $false
        while ((Get-Date) -lt $dl) {
            $g = ""
            if ($ev) { $g = Read-Text (Join-Path $ev "guardian.log") }
            if ($g -match "pauses : (levees|inbox-lu=[^ ]+ TOUJOURS|la levee a echoue|jobs\.json ne porte plus|pas de holds\.txt|-KeepHolds)") { $done = $true; break }
            if ($g -match "ETAT INDETERMINE|ANCIENNE BASE ABSENTE") { $done = $true; break }
            Start-Sleep -Seconds 3
        }
        if (-not $done) { Fail "le gardien n'a pas rendu son verdict en 700 s (voir guardian.log)" }
        Start-Sleep -Seconds 2
    }

    # 7. resultats
    $out = Read-Text (Join-Path $dir "script-out.txt")
    $afterTxt = ""; $failTxt = ""; $proofsTxt = ""; $refusEv = ""; $holdsTxt = ""; $guardTxt = ""
    if ($ev) {
        $afterTxt = Read-Text (Join-Path $ev "after.txt")
        $failTxt = Read-Text (Join-Path $ev "failure.txt")
        $proofsTxt = Read-Text (Join-Path $ev "proofs.txt")
        $refusEv = Read-Text (Join-Path $ev "refusal.txt")
        $holdsTxt = Read-Text (Join-Path $ev "holds.txt")
        $guardTxt = Read-Text (Join-Path $ev "guardian.log")
    }
    $h2 = Get-HoldSummary $homeDir
    $ci = Dock inspect --format '{{.Id}}|{{.State.Status}}|{{.State.StartedAt}}' $ctn
    Say2 ("  conteneur apres : " + $ci)
    Say2 ("  jobs apres : enabled=" + $h2.Enabled + "/3 held=" + $h2.Held.Count + " reasons=" + (($h2.Reasons | ForEach-Object { $_.Substring(0, [Math]::Min(70, $_.Length)) }) -join " ; "))

    $refusalFile = ""
    if (Test-Path -LiteralPath $backups) { $rf = @(Get-ChildItem -LiteralPath $backups -File -Filter "state-db-migration-refusal-*.txt"); if ($rf.Count -gt 0) { $refusalFile = Read-Text $rf[-1].FullName } }

    $isRefusalVariant = ($Name -eq "noholds" -or $Name -eq "inbox-new-letter" -or $Name -eq "inbox-wrong-box" -or $Name -eq "inbox-urgent" -or $Name -eq "inbox-late-letter" -or $Name -eq "no-opener-proof" -or $Name -eq "stale-proof")
    if ($isRefusalVariant) {
        if ($exit -ne 1) { Fail "code attendu 1, lu $exit" }
        $msg = $out + "`n" + (Read-Text (Join-Path $dir "script-err.txt"))
        if ($Name -eq "noholds") {
            if ($msg -notmatch "Conditions du tir 4 non remplies \(pauses=False") { Fail "le refus attendu (conditions non remplies au lancement, pauses=False) n'est pas dans la sortie" }
            if ($h2.Held.Count -ne 0) { Fail "des pauses ont ete posees alors qu'aucune n'etait attendue" }
        } elseif ($Name -eq "inbox-late-letter") {
            if (-not $refusEv) { Fail "refusal.txt attendu dans le dossier de preuves (refus a 1a)" }
            if ($msg -notmatch "a l'instant de l'arret") { Fail "le refus attendu (a l'instant de l'arret) n'est pas dans la sortie" }
        } elseif ($Name -eq "inbox-new-letter" -or $Name -eq "inbox-urgent") {
            if ($msg -notmatch "lettre non lue par la lane cible") { Fail "le refus attendu (lettre non lue) n'est pas dans la sortie" }
            if ($h2.Held.Count -ne 0 -or $h2.Enabled -ne 3) { Fail "les pauses du tir annule ne sont pas levees (enabled=$($h2.Enabled) held=$($h2.Held.Count))" }
        } elseif ($Name -eq "inbox-wrong-box") {
            if ($msg -notmatch "attendue : myia-ai-01:hermes-agent") { Fail "le refus attendu (boite rendue differente) n'est pas dans la sortie" }
            if ($h2.Held.Count -ne 0 -or $h2.Enabled -ne 3) { Fail "les pauses du tir annule ne sont pas levees (enabled=$($h2.Enabled) held=$($h2.Held.Count))" }
        } elseif ($Name -eq "no-opener-proof") {
            if ($msg -notmatch "A SATISFAIRE : -OpenerProof") { Fail "le refus attendu (-OpenerProof manquant) n'est pas dans la sortie" }
            if ($h2.Held.Count -ne 3) { Fail "les pauses auraient du etre CONSERVEES (refus cote tireur) : held=$($h2.Held.Count)" }
        } elseif ($Name -eq "stale-proof") {
            if ($msg -notmatch "un AUTRE script") { Fail "le refus attendu (preuve d'un autre script) n'est pas dans la sortie" }
            if ($h2.Held.Count -ne 3) { Fail "les pauses auraient du etre CONSERVEES (refus cote tireur) : held=$($h2.Held.Count)" }
        }
        if ($Name -ne "inbox-late-letter") {
            $cidNow = Dock inspect --format '{{.Id}}' $ctn
            if ($cidNow -ne $cid0) { Fail "le conteneur a change : le script a touche au conteneur sur un refus" }
            if ($ev) { Fail "un dossier de preuves existe ($ev) alors que le refus est anterieur a l'arret" }
        } else {
            $cidNow = Dock inspect --format '{{.Id}}' $ctn
            if ($cidNow -ne $cid0) { Fail "le conteneur a change : le script a touche au conteneur sur un refus a 1a" }
            if ($h2.Held.Count -ne 0 -or $h2.Enabled -ne 3) { Fail "les pauses du tir annule ne sont pas levees (enabled=$($h2.Enabled) held=$($h2.Held.Count))" }
        }
    } elseif ($Name -eq "ok" -or $Name -eq "launcher") {
        if ($exit -ne 0) { Fail "code attendu 0, lu $exit (voir failure.txt / script-out.txt)" }
        if (-not $afterTxt) { Fail "after.txt absent" }
        $verdict = Field $afterTxt "verdict"
        if ($verdict -ne "WAL VU PAR LA PASSERELLE") { Fail "verdict = '$verdict'" }
        if ((Field $afterTxt "holds_survived_stop") -ne "True") { Fail "holds_survived_stop = '$(Field $afterTxt 'holds_survived_stop')'" }
        if ((Field $afterTxt "holds_lifted") -ne "True") { Fail "holds_lifted = '$(Field $afterTxt 'holds_lifted')'" }
        # Mesure 27/12 (serie de 02:30Z) : la ligne de levee portait ~600 caracteres de bruit
        # NativeCommandError par job (avertissement de l'image passe sur sa sortie erreur).
        if ($out -match "NativeCommandError") { Fail "la sortie du script porte du bruit NativeCommandError : ligne de levee illisible" }
        if ($out -notmatch "\S+ : code 0 Resumed job") { Fail "ligne de levee attendue (<id> : code 0 Resumed job) absente de la sortie du script" }
        if ($h2.Enabled -ne 3 -or $h2.Held.Count -ne 0) { Fail "jobs non reconduits apres le tir (enabled=$($h2.Enabled) held=$($h2.Held.Count))" }
        if (-not $proofsTxt) { Fail "proofs.txt absent" }
        if ((Field $proofsTxt "script_sha256") -ne (Field $afterTxt "script_sha256")) { Fail "sha256 du script differents entre proofs.txt et after.txt" }
        if (-not $holdsTxt) { Fail "holds.txt absent" }
        if ($ev -and $proofsTxt -and $afterTxt) {
            $pT = (Get-Item -LiteralPath (Join-Path $ev "proofs.txt")).LastWriteTimeUtc
            $aT = (Get-Item -LiteralPath (Join-Path $ev "after.txt")).LastWriteTimeUtc
            if ($pT -gt $aT) { Fail "proofs.txt ecrit APRES after.txt" }
        }
        if ((Field $proofsTxt "target_inbox_lu") -ne (Field $afterTxt "target_inbox_lu")) { Fail "instant de lecture differents entre proofs.txt et after.txt" }
        $bindsWant = (@((ConvertTo-BindCanonical "${homeDir}:/opt/data"), (ConvertTo-BindCanonical "${vol}:/opt/state")) | Sort-Object) -join " | "
        $bindsGot = Field $afterTxt "binds_after_recreate"
        if ($bindsGot -ne $bindsWant) { Fail "montages apres recreation : lu '$bindsGot', attendu '$bindsWant'" }
        if ($Name -eq "launcher") {
            if ((Field $proofsTxt "opener_proof") -notmatch "rehearsal-result\.txt") { Fail "proofs.txt ne porte pas la preuve -OpenerProof (opener_proof=$(Field $proofsTxt 'opener_proof'))" }
        }
        if ($Name -eq "ok" -and (Field $proofsTxt "opener_proof") -ne "repetition") { Fail "proofs.txt : opener_proof attendu = repetition, lu '$(Field $proofsTxt 'opener_proof')'" }
        if ($Name -eq "ok") {
            if ($verdict -eq "WAL VU PAR LA PASSERELLE" -and (Field $afterTxt "holds_survived_stop") -eq "True" -and (Field $afterTxt "holds_lifted") -eq "True") {
                $res = @(
                    "variant=ok"
                    "verdict=$verdict"
                    "script_sha256=$(Field $afterTxt 'script_sha256')"
                    "image_id=$(Field $afterTxt 'image_id')"
                    "timestamp=$(Field $afterTxt 'timestamp')"
                    "run=$dir"
                    "conclusion=la repetition a etabli WAL vu par la passerelle, pauses survecu a l'arret, levees"
                ) -join "`n"
                [System.IO.File]::WriteAllText((Join-Path $WorkRoot "rehearsal-result.txt"), ($res + "`n"), (New-Object System.Text.UTF8Encoding($false)))
                [System.IO.File]::WriteAllText((Join-Path $dir "rehearsal-result.txt"), ($res + "`n"), (New-Object System.Text.UTF8Encoding($false)))
                Say2 ("  preuve ecrite : " + (Join-Path $WorkRoot "rehearsal-result.txt"))
            } else { Fail "preuve non ecrite (verdict ou pauses)" }
        }
    } elseif ($Name -eq "eloop") {
        if ($exit -ne 1) { Fail "code attendu 1, lu $exit" }
        if (-not $failTxt) { Fail "failure.txt absent" }
        if ($failTxt -notmatch "exceptions non rattrapees") { Fail "failure.txt ne porte pas la boucle de plantage" }
        if ($failTxt -notmatch "holds_lifted=.*code 0") { Fail "failure.txt : pauses non levees apres le repli" }
        if ($failTxt -match "NativeCommandError" -or $out -match "NativeCommandError") { Fail "ligne de levee illisible apres le repli (bruit NativeCommandError)" }
        if ($guardTxt -match "lien retire|ancienne base remise|recree|docker start") { Fail "le gardien a agi (retour arriere ou relance) alors que le script a fait son propre repli" }
        if ($h2.Enabled -ne 3 -or $h2.Held.Count -ne 0) { Fail "jobs non reconduits apres le repli (enabled=$($h2.Enabled) held=$($h2.Held.Count))" }
        if ($ci -notmatch "\|running\|") { Fail "conteneur non relance apres le repli : $ci" }
    } elseif ($Name -eq "ok-killed" -or $Name -eq "eloop-killed") {
        if (-not $killed) { Fail "le script n'a pas ete tue" }
        if (-not $guardTxt) { Fail "guardian.log absent" }
        if ($Name -eq "ok-killed") {
            if ($guardTxt -notmatch "passerelle stable") { Fail "le gardien n'a pas vu la passerelle stable" }
        } else {
            if ($guardTxt -notmatch "boucle de plantage") { Fail "le gardien n'a pas vu la boucle de plantage" }
            if ($guardTxt -notmatch "ancienne base remise en place") { Fail "le gardien n'a pas remis l'ancienne base" }
        }
        if ($guardTxt -notmatch "pauses : levees") { Fail "le gardien n'a pas leve les pauses" }
        if ($h2.Enabled -ne 3 -or $h2.Held.Count -ne 0) { Fail "jobs non reconduits par le gardien (enabled=$($h2.Enabled) held=$($h2.Held.Count))" }
        if ($ci -notmatch "\|running\|") { Fail "conteneur non en cours a la fin : $ci" }
    }

    # Le volume d'etat preexistant (3c) : les sidecars de la copie precedente ont ete ecartes
    # (deplaces, dates), pas supprimes -- a condition que la passe ait atteint la copie (un refus
    # avant l'arret, legitime, n'a rien a ecarter).
    if ($staleVol) {
        $vl = Get-VolumeListing $vol $Image
        if ($ev -and (Test-Path -LiteralPath (Join-Path $ev "sha256.txt"))) {
            Say2 ("  volume de travail apres la passe : " + $vl)
            if ($vl -notmatch 'state\.db-wal\.stale-') { Fail "le -wal de la copie precedente n'a pas ete ecarte (deplace, date) : $vl" }
            if ($vl -notmatch 'state\.db-shm\.stale-') { Fail "le -shm de la copie precedente n'a pas ete ecarte (deplace, date) : $vl" }
        } else {
            Say2 ("  volume de travail apres une passe arretee avant la copie (controle des sidecars non applicable) : " + $vl)
        }
    }

    Say2 ("  dossier : " + $dir)

    # 8. menage : le gardien de travail a fini AVANT le conteneur (sinon il le recree), puis le
    # conteneur et le volume de travail (rien de la production)
    $null = Stop-ScratchGuardian $ctn
    & docker rm -f $ctn 2>$null | Out-Null
    & docker volume rm $vol 2>$null | Out-Null
    $left = @(& docker ps -a --filter "name=$ctn" -q 2>$null | Where-Object { $_ -and $_.Trim() })
    if ($left.Count -gt 0) { Fail "le conteneur de travail $ctn survit au menage" }
}

$parityBad = Test-BindCanonicalParity
if ($parityBad -gt 0) { throw ("parite de la forme canonique des montages non etablie (" + $parityBad + " ecarts) : aucun conteneur n'est cree") }

try {
    foreach ($v in $targets) {
        try { Invoke-Variant $v } catch {
            Fail ("variant " + $v + " : " + $_.Exception.Message)
            $null = Stop-ScratchGuardian ("hermes-rehearsal-" + $v)
            & docker rm -f ("hermes-rehearsal-" + $v) 2>$null | Out-Null
            & docker volume rm ("hermes-state-rehearsal-" + $v) 2>$null | Out-Null
        }
    }
} finally {
    try { if ($Bus -and -not $Bus.HasExited) { Stop-Process -Id $Bus.Id -Force -ErrorAction SilentlyContinue } } catch { }
    # Aucun conteneur ni gardien de travail ne survit a l'harnais (noms explicites, jamais un joker).
    foreach ($v in $AllVariants) {
        try {
            $null = Stop-ScratchGuardian ("hermes-rehearsal-" + $v)
            & docker rm -f ("hermes-rehearsal-" + $v) 2>$null | Out-Null
        } catch { Write-Host ("  (menage final " + $v + " : " + $_.Exception.Message + ")") }
    }
}
$sumFile = Join-Path $WorkRoot ("rehearsal-summary-" + $Stamp + ".txt")
Say2 ("=== fin : echecs=" + $Failures + " ; resume " + $sumFile + " ===")
foreach ($s in $Summary) { [System.IO.File]::AppendAllText($sumFile, $s + "`n", (New-Object System.Text.UTF8Encoding($false))) }
if ($Failures -gt 0) { exit 1 }
exit 0
