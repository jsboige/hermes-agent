<#
.SYNOPSIS
    Hermes PR-review activity watchdog — detects SILENT review gaps.

.DESCRIPTION
    The pr-review cron (c8559be3577c, hourly at :23) can complete with status=ok
    yet post ZERO reviews. This silent failure happens when:
      - the model/provider breaks (e.g. the 2026-08-07 z.ai 429 storm + 964s
        timeouts that halted all reviews for hours before the claudish switch),
      - gh auth drifts, or the reviewable-PR heuristic skips everything.

    Cron status does NOT reflect actual review output, so this watchdog checks
    the BUSINESS signal directly: GitHub reviews posted by the bot across the
    target repos. If open PRs exist but no review has been posted within
    AlertThresholdHours, it alerts.

    Designed as an INDEPENDENT observer: it reads GH_TOKEN + TELEGRAM_BOT_TOKEN
    from the host volume and queries the GitHub REST API directly (Invoke-
    RestMethod), so it keeps alerting even when the Hermes container itself is
    down — which is exactly when the gap is most likely.

    Alert channel: Telegram message to the review chat (same channel pr-review
    delivers to). A cooldown (state file) prevents spam: one alert per
    CooldownHours. All runs log to review-watchdog.log.

    Date handling: Invoke-RestMethod auto-deserializes JSON dates to [datetime]
    under the current culture (fr-FR here), which breaks naive subtraction and
    string round-tripping. All timestamps are normalized to UTC [datetime] via
    ConvertTo-UtcDateTime and formatted with InvariantCulture to avoid comma
    decimals ("722,2h" bug).

.NOTES
    Deploy as a Windows Scheduled Task (every 30 min at :07/:37, hidden launcher):
    .\register-host-watchdog.ps1 -Watchdog review          # dry run
    .\register-host-watchdog.ps1 -Watchdog review -Apply

    Author: Hermes Agent workspace
#>

param(
    [string[]]$TargetRepos = @("jsboige/CoursIA", "jsboige/roo-extensions", "jsboige/jsboige-mcp-servers"),
    # Resolved from the token identity at run time when left empty. Do NOT hardcode:
    # the token identity has already drifted once. Reviews are currently posted as
    # `clusterManager-Myia` while this watchdog filtered on `jsboige` -> it could
    # never match a review, so it reported "has NEVER posted a review" every 30 min
    # while reviews were landing hourly. It was blind to exactly the silent gap it
    # exists to catch, and its ALERT text names a cause (pr-review failing) that the
    # data contradicted.
    [string]$BotLogin = "",
    # NanoClaw posts under the same login; only reviews whose body carries this
    # marker are Hermes's. Without it, NanoClaw's reviews would mask a Hermes outage.
    # NOTE 2026-10-25: the bot drifted to "## Review Hermes (lane myia-ai-01:...)"
    # on 5/12 reviews of the 21:34-22:46Z window. The alternate marker below
    # still distinguishes Hermes from NanoClaw (which always tags "[NanoClaw").
    [string]$BodyMarker = "[Hermes",
    [double]$AlertThresholdHours = 4.0,
    [double]$CooldownHours = 4.0,
    # How many of the bot's latest reviews (all repos, newest first) are inspected.
    # NanoClaw shares the login; 100 (the GraphQL page maximum) spans well over the
    # alert threshold at both bots' combined review rate.
    [int]$MaxReviews = 100,
    # Host-side pr-review reports (same volume as $HostEnvFile). Used ONLY as a
    # REST cross-check before alerting: the bot's newest report names the PRs it
    # claims to have reviewed, and REST reads those PRs directly — immune to the
    # contributions-view lag (see the evaluate block).
    [string]$PrReviewReportsDir = "$env:USERPROFILE\.hermes\cron\output\hermes-pr-review-ai01",
    # Host volume (persists across container rebuilds) — read tokens here, NOT
    # from the container, so the watchdog works when the container is down.
    [string]$HostEnvFile = "$env:USERPROFILE\.hermes\.env",
    [string]$ReviewChatId = "-1003904676273",
    [string]$ContainerName = "hermes",
    [string]$LogPath = "$PSScriptRoot\..\logs\review-watchdog.log",
    [string]$StateFile = "$PSScriptRoot\..\logs\review-watchdog-state.json",
    # Evaluate and log the verdict, but send no alert and write no state.
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$Invariant = [Globalization.CultureInfo]::InvariantCulture

# --- helpers ---

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $timestamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ", $Invariant)
    $entry = "[$timestamp] [$Level] $Message"
    Write-Output $entry
    $logDir = Split-Path $LogPath -Parent
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    Add-Content -Path $LogPath -Value $entry -Encoding UTF8
}

function Get-EnvValue {
    param([string]$Key)
    if (-not (Test-Path $HostEnvFile)) { return $null }
    $line = Get-Content $HostEnvFile -ErrorAction SilentlyContinue |
        Where-Object { $_ -match "^$Key=" } | Select-Object -First 1
    if ($line) { return ($line -replace "^$Key=", "") }
    return $null
}

# Normalize a timestamp (Invoke-RestMethod gives [datetime] in current culture;
# strings come from elsewhere) to a UTC [datetime]. Avoids the op_Subtraction
# failure and comma-decimal display under fr-FR.
function ConvertTo-UtcDateTime {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq "") { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    if ($Value -is [DateTimeOffset]) { return $Value.UtcDateTime }
    try {
        return [datetime]::Parse("$Value", $Invariant, [Globalization.DateTimeStyles]::AdjustToUniversal)
    } catch { return $null }
}

function Get-State {
    if (Test-Path $StateFile) {
        try { return Get-Content $StateFile -Raw | ConvertFrom-Json } catch { }
    }
    return @{ LastAlert = $null; LastReviewSeen = $null; LastRun = $null }
}

function Set-State {
    param([hashtable]$State)
    $State | ConvertTo-Json | Set-Content $StateFile -Encoding UTF8
}

function Send-Telegram {
    param([string]$Text)
    $token = Get-EnvValue "TELEGRAM_BOT_TOKEN"
    # Write-Log emits on the success stream: inside this function it must go to the
    # host, or the caller receives @(logline, $false) - a truthy array - as "sent".
    if (-not $token) { Write-Log "TELEGRAM_BOT_TOKEN missing from $HostEnvFile — cannot alert." "WARN" | Out-Host; return $false }
    try {
        $body = @{ chat_id = $ReviewChatId; text = $Text; disable_web_page_preview = $true } | ConvertTo-Json
        # PS 5.1 re-encodes a string body to ANSI (cp1252) on send, which breaks
        # any non-ASCII char ("Bad Request: strings must be encoded in UTF-8").
        # Send pre-encoded UTF-8 bytes instead.
        $jsonBytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $null = Invoke-RestMethod -Uri "https://api.telegram.org/bot$token/sendMessage" `
            -Method Post -Body $jsonBytes -ContentType "application/json; charset=utf-8" -TimeoutSec 15
        return $true
    }
    catch {
        Write-Log "Telegram alert failed: $($_.Exception.Message)" "WARN" | Out-Host
        return $false
    }
}

function Invoke-Gh {
    param([string]$Path)
    try {
        return Invoke-RestMethod -Uri "https://api.github.com/$Path" -Headers $script:GhHeaders -TimeoutSec 20 -ErrorAction Stop
    }
    catch {
        # 2026-11-03: a 404 here is almost always a bad candidate reference, not
        # an outage — measured 14:37Z, the report regex caught "#2159" from prose
        # ("(fixes #2159)", an ISSUE number) and pulls/2159/reviews 404'd as a
        # WARN. Callers treat $null as "skip this candidate", so log 404s at INFO
        # and keep every other failure (403 rate limit, timeouts) at WARN with
        # GitHub's own explanation when there is one.
        $code = 0
        try { $code = [int]$_.Exception.Response.StatusCode } catch { }
        if ($code -eq 404) {
            Write-Log "GitHub API 404 ($Path) — reference is not a pull request (issue number caught by the report scan?); skipping this candidate." "INFO"
            return $null
        }
        $detail = ""
        try {
            $resp = $_.Exception.Response
            if ($resp) {
                $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
                $detail = " | body: " + $sr.ReadToEnd()
            }
        } catch { }
        Write-Log "GitHub API call failed ($Path): $($_.Exception.Message)$detail" "WARN" | Out-Host
        return $null
    }
}

# Fourth blindness, found 2026-10-25 23:24Z: the bot's body marker DRIFTED.
# Measured over the 21:09-22:46Z window, three live header forms:
#   "[Hermes] Review sur le head ..."                      (the contract)
#   "## Review Hermes (lane myia-ai-01:hermes-agent) ..."  (5 reviews)
#   "## Review Hermes - incrementale au head ..."          (1 review)
# Only the first form matched $BodyMarker, so a lane posting 5 reviews/cycle
# read as silent. Both filters below (GraphQL pick + REST cross-check) go
# through this predicate.
# Discrimination against NanoClaw (same login) is by EXPLICIT exclusion:
# a Hermes review quoting the NanoClaw analysis it increments (#22582,
# 22:44:42Z) contains the string "[NanoClaw" in its body — that one must
# still count, hence the exclusion is anchored to the body's first line.
function Test-HermesBody {
    param([object]$Body)
    $s = [string]$Body
    if (-not $s) { return $false }
    $lines = $s -split "`r?`n"
    $firstLine = $lines[0]
    # Anchored to a first line STARTING WITH the NanoClaw banner (spec validated
    # 10/10 on live reviews, 2026-10-25): a Hermes first line that merely
    # MENTIONS [NanoClaw mid-line (e.g. "## Review Hermes - prolonge l'analyse
    # [NanoClaw] ci-dessous") is still Hermes — a Contains() exclusion here
    # dropped exactly those (divergence caught by check-predicate-parity.py,
    # 2026-11-08, reserve #2 of the PR#26 external review).
    if ($firstLine.StartsWith('**[NanoClaw', [System.StringComparison]::Ordinal)) { return $false }
    # Fifth drift, measured 2026-11-02 08:00-08:36Z: the bot wrote its verdict as
    # a markdown HEADING — "## Verdict : CHANGES_REQUESTED — …", "## Verdict :
    # APPROVE — …" — in all five reviews of the 08:36 run and the three before
    # it. No "[Hermes" substring, no "## Review Hermes" prefix, so every one read
    # as not-Hermes: the REST cross-check found nothing newer than 29.3h and this
    # organ ALERTED "no review in 5.4h" at 08:37:19Z, ONE MINUTE after a real
    # review (#23899, 08:36:25Z) it had itself just been unable to classify.
    # NanoClaw's equivalent is a BARE "VERDICT: LGTM (…)" line followed by
    # "**[NanoClaw]**", so the markdown heading separates the two: 14/14 Hermes
    # and 12/12 NanoClaw classified correctly on the live window.
    if ($firstLine -match '^\s*#{1,6}\s*(?:Review\s+)?Verdict\s*:') {
        # Defensive (not yet observed): a body that names NanoClaw in its first
        # content lines is NanoClaw's, whatever its heading looks like.
        $head = @($lines | Select-Object -First 6 | Where-Object { $_.Trim() } | Select-Object -First 3)
        for ($i = 1; $i -lt $head.Count; $i++) {
            if ($head[$i] -match '^\s*\**\s*\[NanoClaw') { return $false }
        }
        return $true
    }
    if ($s.Contains($script:BodyMarker)) { return $true }
    if ($s.StartsWith("## Review Hermes")) { return $true }
    # 2026-11-01: two further first-line headers name Hermes but carry no
    # "[Hermes" substring, so they read as not-Hermes: "[APPROVE — Hermes,
    # lane myia-ai-01:hermes-agent, circuit #32…]" (roo #4487, 18:12:56Z) and
    # "[REVIEW Hermes — lane myia-ai-01:hermes-agent, circuit #3219…]"
    # (mcp-servers #1619, 18:19:58Z). Measured: they were the ONLY two reviews
    # of the 17:53→20:53Z window still visible in the contributions view, and
    # both were dropped — the window read as 0 reviews while REST showed 11.
    return ($firstLine -match '^\s*\**\s*\[[^\]\n]*\bHermes\b')
}

function Invoke-GhGraphQL {
    param([string]$Query)
    try {
        $body = [System.Text.Encoding]::UTF8.GetBytes((@{ query = $Query } | ConvertTo-Json -Compress))
        $r = Invoke-RestMethod -Uri "https://api.github.com/graphql" -Method Post -Headers $script:GhHeaders `
            -Body $body -ContentType "application/json; charset=utf-8" -TimeoutSec 20 -ErrorAction Stop
        if ($r.errors) {
            Write-Log "GitHub GraphQL errors: $(($r.errors | ForEach-Object { $_.message }) -join '; ')" "WARN" | Out-Host
            return $null
        }
        return $r.data
    }
    catch {
        Write-Log "GitHub GraphQL call failed: $($_.Exception.Message)" "WARN" | Out-Host
        return $null
    }
}

# Third blindness, found 2026-10-24 19:37Z: the GraphQL contributions view ITSELF
# missed CoursIA reviews for ~5 h (last visible 14:35Z) while REST showed marked
# reviews at 17:33/17:50/19:01Z — the same CoursIA re-stamp waves that blinded the
# two PR samplings also lag this view, and CoursIA is where Hermes posts ~all its
# reviews. Before ALERTing, read the PRs the bot's newest report claims to have
# reviewed and ask REST directly. Only a report written in the last 3 h counts:
# a stale one says nothing about the current window and must not mask an outage.
function Get-RestMarkedReviewsByRepo {
    # Same report scan as below, but returns the freshest marked review PER REPO
    # (hashtable @{ Latest; ByRepo }) instead of a single timestamp. Fifth
    # blindness (2026-11-01 20:53Z): the contributions view now decouples at its
    # HEAD — newest node 21:05:17Z while REST showed marked reviews up to
    # 23:43:42Z, and ZERO CoursIA node among the 100 — so the per-repo summary
    # printed CoursIA "lastMarkedReview=none" all evening while Hermes posted
    # ~all its reviews there. This scan is the per-repo floor.
    $result = @{ Latest = $null; ByRepo = @{} }
    if (-not (Test-Path $PrReviewReportsDir)) { return $result }
    # 2026-11-03 17:53Z: was 3. An abort WAVE measured 5 consecutive reports
    # (09:12->10:32Z EMPTY-RESPONSE) — with 3 scanned, every report in the <3h
    # window was an abort and the cross-check went blind while reviews were
    # landing (11:07Z read "3.3h" 5 min after 3 real reviews: they belonged to
    # a run still in flight, so NO report named them yet — the only fresher
    # evidence is the next tick).
    $reports = Get-ChildItem $PrReviewReportsDir -Filter *.md -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 6
    if ($null -eq $reports) { return $result }
    # 2026-10-24 22:37Z: the NEWEST report can be an abort whose Response names no
    # PR, leaving the cross-check with no candidates while reviews exist — try the
    # next reports (same < 3 h freshness rule) until one yields candidates.
    $candidates = @()
    $aborts = 0
    foreach ($report in @($reports)) {
        if (($now - $report.LastWriteTimeUtc).TotalHours -gt 3) { continue }
        $raw = Get-Content $report.FullName -Raw
        # 2026-11-26 16:07Z: a run killed mid-flight leaves a ZERO-BYTE report
        # (2026-11-26_15-47-16.md, 0 o, run 'interrupted' by the gateway restart).
        # Get-Content -Raw returns $null and LastIndexOf threw, so the whole organ
        # exited 1 on every tick instead of falling back to the next report. An
        # unreadable report is an abort-class blind input, never a crash.
        if ([string]::IsNullOrEmpty($raw)) { $aborts++; continue }
        $idx = $raw.LastIndexOf('## Response')
        if ($idx -lt 0) { continue }
        $responseText = $raw.Substring($idx)
        # An abort report's whole Response is the framework's apology text — it
        # names no PR. Count them so the blind window is legible in the log
        # instead of reading as "no candidates, no reason".
        if ($responseText -match 'failed: missing required parameters:' -or
            $responseText -match 'Stream ended without a finish_reason' -or
            $responseText -match 'model returned an empty response') { $aborts++ }
        foreach ($m in [regex]::Matches($responseText, '#(\d{4,6})([^\r\n]{0,60})')) {
            $pr = $m.Groups[1].Value
            $tail = $m.Groups[2].Value
            $repo = "jsboige/CoursIA"
            if ($tail -match 'Argumentum') { $repo = "jsboige/Argumentum" }
            elseif ($tail -match 'roo-extensions') { $repo = "jsboige/roo-extensions" }
            elseif ($tail -match 'mcp') { $repo = "jsboige/jsboige-mcp-servers" }
            $key = "$repo#$pr"
            if ($candidates -notcontains $key) { $candidates += $key }
        }
        if ($candidates.Count -gt 0) { break }
    }
    if ($candidates.Count -eq 0 -and $aborts -gt 0) {
        # Measured 2026-11-03 11:07Z: 3 aborts, 0 candidates, age fell back to a
        # stale LastReviewSeen while 3 fresh reviews existed. The blind window is
        # real and transient (next tick sees the in-flight run's report) — but it
        # must be NAMED, not read as "no candidates" with no reason.
        Write-Log "REST cross-check blind window: the $aborts newest pr-review report(s) <3h are aborts naming no PR — reviews from a run still in flight stay invisible until its report lands (age falls back to previous tick's floor)." "WARN"
    }
    # Cap at 6 PRs per tick (was 2): covers a full run's batch while staying far
    # from any rate budget at the 30-min tick.
    foreach ($c in ($candidates | Select-Object -First 6)) {
        $parts = $c -split '#'
        $reviews = Invoke-Gh "repos/$($parts[0])/pulls/$($parts[1])/reviews?per_page=30"
        if ($null -eq $reviews) { continue }
        foreach ($rv in @($reviews)) {
            if ($rv.user.login -ne $BotLogin) { continue }
            if (-not (Test-HermesBody $rv.body)) { continue }
            $t = ConvertTo-UtcDateTime $rv.submitted_at
            if ($null -eq $t) { continue }
            if (-not $result.ByRepo.ContainsKey($parts[0]) -or $t -gt $result.ByRepo[$parts[0]]) {
                $result.ByRepo[$parts[0]] = $t
            }
            if ($null -eq $result.Latest -or $t -gt $result.Latest) { $result.Latest = $t }
        }
    }
    return $result
}

function Get-RestMarkedReview {
    $r = Get-RestMarkedReviewsByRepo
    return $r.Latest
}

function Get-RestMarkedReviewFromEvents {
    # SIXTH blindness (measured 2026-12-11 06:07Z): the report-scan cross-check
    # only looks at PRs NAMED by the bot's own reports of the last 3 h. When those
    # reports are aborts (THREAD-FAIL, 429, interrupted) it has NO candidate and
    # falls back to a stale state, so the organ read "no review in 67.9h" while a
    # marked review had landed 11 h earlier (2026-12-10 19:11:29Z on CoursIA
    # #31465). The account's OWN event stream is independent of the reports:
    # GET /users/<login>/events/public lists the bot's public review events with
    # payload.review.submitted_at (the authoritative timestamp — the event's own
    # `created_at` is a RE-STAMP, see the 04/12 measurement). One call, no PR
    # sampling, no report dependency: this is the floor that cannot go blind.
    # Body classification reuses Test-HermesBody, so a NanoClaw body is excluded.
    $r = @{ Latest = $null; Scanned = 0; ByRepo = @{} }
    $events = Invoke-Gh "users/$BotLogin/events/public?per_page=100"
    if ($null -eq $events) { return $r }
    foreach ($ev in @($events)) {
        if ($ev.type -ne 'PullRequestReviewEvent') { continue }
        $rv = $ev.payload.review
        if ($null -eq $rv) { continue }
        if ($rv.user.login -ne $BotLogin) { continue }
        if (-not (Test-HermesBody $rv.body)) { continue }
        $t = ConvertTo-UtcDateTime $rv.submitted_at
        if ($null -eq $t) { continue }
        $r.Scanned++
        $repoName = [string]$ev.repo.name
        if ($repoName -and (-not $r.ByRepo.ContainsKey($repoName) -or $t -gt $r.ByRepo[$repoName])) {
            $r.ByRepo[$repoName] = $t
        }
        if ($null -eq $r.Latest -or $t -gt $r.Latest) { $r.Latest = $t }
    }
    return $r
}

# --- setup ---

$ghToken = Get-EnvValue "GH_TOKEN"
if (-not $ghToken) {
    Write-Log "GH_TOKEN missing from $HostEnvFile — cannot check review activity. Aborting." "ERROR"
    exit 1
}
$script:GhHeaders = @{
    Authorization          = "Bearer $ghToken"
    Accept                 = "application/vnd.github+json"
    "X-GitHub-Api-Version" = "2022-11-28"
    "User-Agent"           = "hermes-review-watchdog"
}

# Resolve the review bot's login from the token itself (see the $BotLogin note above).
# Abort rather than continue with an empty login: an empty login matches no review,
# which is indistinguishable from "the bot never reviews" and is the exact failure
# this organ was blind to. Failing loudly is the only honest option here.
if (-not $BotLogin) {
    # 2026-10-19: every :37 tick failed with a transient 403 on /user while every
    # :07 tick of the same script/token succeeded (5 in a row) - a single-shot
    # probe here was losing half the ticks. Retry with backoff before aborting.
    $me = $null
    foreach ($attempt in 1..3) {
        $me = Invoke-Gh "user"
        if ($me -and $me.login) { break }
        if ($attempt -lt 3) {
            Write-Log "Login resolution attempt $attempt/3 failed - retrying in 20s." "WARN" | Out-Host
            Start-Sleep -Seconds 20
        }
    }
    if ($me -and $me.login) {
        $BotLogin = $me.login
        Write-Log "Bot login resolved from the token: $BotLogin" "INFO"
    }
    else {
        Write-Log "Could not resolve the bot login from GH_TOKEN (3 attempts) — review detection would match nothing and cry wolf. Aborting." "ERROR"
        exit 1
    }
}

# --- collect review activity across target repos ---

$now = [datetime]::UtcNow
$totalOpenPrs = 0
$latestReview = $null   # UTC [datetime] of the most recent marked bot review
$repoLatest = @{}
$repoSummary = @()

# The bot's own reviews, newest first, across all repos, in ONE call. Any sampling by
# PR went blind: first the newest OPEN PRs (14/10 22:32Z, "never" for CoursIA 12 min
# after a Hermes review there), then the PRs the bot reviewed sorted by `updated` -
# 5788 of them on CoursIA, and one bulk-update wave (15/10 01:53Z, dozens of PRs in
# seconds) pushed every fresh review out of the window: it read 2.8h while Hermes
# had reviewed 14 min earlier.
$data = Invoke-GhGraphQL "query { user(login: `"$BotLogin`") { contributionsCollection { pullRequestReviewContributions(first: $MaxReviews, orderBy: {direction: DESC}) { nodes { pullRequestReview { submittedAt body } pullRequest { repository { nameWithOwner } } } } } } }"
if ($null -eq $data -or $null -eq $data.user) {
    # Without the reviews there is no verdict: "no review found" would cry wolf.
    Write-Log "Could not read the reviews of $BotLogin — no verdict this tick." "ERROR"
    exit 1
}
foreach ($n in $data.user.contributionsCollection.pullRequestReviewContributions.nodes) {
    $repo = $n.pullRequest.repository.nameWithOwner
    if ($TargetRepos -notcontains $repo) { continue }
    if (-not (Test-HermesBody $n.pullRequestReview.body)) { continue }
    $t = ConvertTo-UtcDateTime $n.pullRequestReview.submittedAt
    if ($null -eq $t) { continue }
    if (-not $repoLatest.ContainsKey($repo) -or $t -gt $repoLatest[$repo]) { $repoLatest[$repo] = $t }
    if ($null -eq $latestReview -or $t -gt $latestReview) { $latestReview = $t }
}

$restByRepo = $null
# Events-stream floor, read BEFORE the per-repo summary so the summary prints it.
# The report scan below is per-PR and can carry an ancient review (CoursIA read
# 4601.7h on 2026-12-11 06:07Z); the account's events give every repo's newest
# marked review in one call. When the REST scan holds something OLDER for a repo,
# the events value wins.
$evtByRepo = Get-RestMarkedReviewFromEvents
foreach ($repo in $TargetRepos) {
    # Open-PR count only: is there anything to review at all? One page, so 100 means 100+.
    $pulls = Invoke-Gh "repos/$repo/pulls?state=open&per_page=100"
    if ($null -eq $pulls) { $repoSummary += "$repo=(query-failed)"; continue }
    $openCount = @($pulls).Count
    $totalOpenPrs += $openCount
    $viaRest = $false
    $viaEvents = $false
    # A repo PRESENT in the view is not a fresh measurement either: on 02/11 the
    # view's head had frozen at 18:19:58Z, so roo-extensions and mcp-servers printed
    # "8.4h" — the head's age, not a reading taken now, and an UPPER bound on the
    # real age (a newer review would be invisible). Fill from the REST report scan
    # both when the repo is absent (fifth blindness: CoursIA, 2026-11-01) and when
    # the scan holds something fresher than the view for it.
    if ($null -eq $restByRepo) { $restByRepo = Get-RestMarkedReviewsByRepo }
    if ($restByRepo.ByRepo.ContainsKey($repo) -and
        (-not $repoLatest.ContainsKey($repo) -or $restByRepo.ByRepo[$repo] -gt $repoLatest[$repo])) {
        if ($repoLatest.ContainsKey($repo)) {
            Write-Log "View value superseded for $repo — REST scan has $(($restByRepo.ByRepo[$repo]).ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant)) against the view's $((($repoLatest[$repo])).ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant))." "INFO"
        }
        $repoLatest[$repo] = $restByRepo.ByRepo[$repo]
        $viaRest = $true
    }
    if ($evtByRepo.ByRepo.ContainsKey($repo) -and
        (-not $repoLatest.ContainsKey($repo) -or $evtByRepo.ByRepo[$repo] -gt $repoLatest[$repo])) {
        $repoLatest[$repo] = $evtByRepo.ByRepo[$repo]
        $viaRest = $false
        $viaEvents = $true
    }
    # "none" means none among the bot's $MaxReviews latest reviews AND none in the
    # REST report scan, not "never". Every age names the instrument that produced it:
    # a bare "8.4h" read as a measurement taken now when it was only the age of the
    # view's frozen head (02/11). "h(view)" is an UPPER bound on freshness.
    $age = if ($repoLatest.ContainsKey($repo)) {
        (($now - $repoLatest[$repo]).TotalHours).ToString("F1", $Invariant) + $(if ($viaEvents) { "h(events)" } elseif ($viaRest) { "h(REST)" } else { "h(view)" })
    } else { "none" }
    $repoSummary += "$repo(open=$(if ($openCount -ge 100) { '100+' } else { $openCount }),lastMarkedReview=$age)"
}

# If the REST scan saw a fresher marked review than the (head-lagged) view, adopt
# it now: same evidence the pre-ALERT cross-check would find, read earlier and
# without waiting to be about to cry wolf.
if ($restByRepo -eq $null) { $restByRepo = Get-RestMarkedReviewsByRepo }
if ($restByRepo.Latest -and (($null -eq $latestReview) -or ($restByRepo.Latest -gt $latestReview))) {
    Write-Log "GraphQL contributions view HEAD stale — REST scan found a fresher marked review at $($restByRepo.Latest.ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant)) (view head: $(if ($latestReview) { $latestReview.ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant) } else { 'none' }))." "WARN"
    $latestReview = $restByRepo.Latest
}

# --- evaluate ---

$hoursSince = $null
if ($latestReview) { $hoursSince = ($now - $latestReview).TotalHours }

$containerUp = $false
try {
    $st = docker inspect --format='{{.State.Status}}' $ContainerName 2>$null
    if ($LASTEXITCODE -eq 0 -and $st -eq "running") { $containerUp = $true }
} catch { }

$wouldAlert = ($totalOpenPrs -gt 0) -and (($null -eq $hoursSince) -or ($hoursSince -ge $AlertThresholdHours))
if ($wouldAlert) {
    # The GraphQL view may be wave-blind (see Get-RestMarkedReview): verify against
    # REST before crying wolf. A fresher REST finding replaces $latestReview so the
    # summary and the LastReviewSeen state stay truthful.
    $restLatest = Get-RestMarkedReview
    if (-not $restLatest) {
        # 2026-10-24 22:37Z: the newest report can be an abort (THREAD-FAIL) whose
        # Response names no PR, so the cross-check has no candidates — while the
        # GraphQL view reads 8.8h. A review REST-verified by a PREVIOUS tick
        # (state.LastReviewSeen, refreshed at most one cooldown-tick ago) is still
        # evidence and fresher than the wave-blind view.
        $statePeek = Get-State
        $prevSeen = ConvertTo-UtcDateTime $statePeek.LastReviewSeen
        if ($prevSeen -and (($null -eq $latestReview) -or ($prevSeen -gt $latestReview))) {
            $restLatest = $prevSeen
            Write-Log "REST cross-check had no candidates (newest report an abort?) — falling back to LastReviewSeen $($prevSeen.ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant)) from a previous tick." "WARN"
        }
    }
    # 2026-12-11 06:07Z: the report-scan fallback above can be stale BY HOURS when
    # every recent report is an abort — the organ then reads "67.9h" while a review
    # landed 11 h earlier. The account's own event stream does not depend on the
    # reports: if it carries a fresher marked review, that is the truth.
    $evt = $evtByRepo
    if ($evt.Latest -and (($null -eq $latestReview) -or ($evt.Latest -gt $latestReview))) {
        Write-Log "Events-stream cross-check found a marked review at $($evt.Latest.ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant)) ($($evt.Scanned) marked review(s) in the account's public events) — fresher than the view/report scan." "WARN"
        $latestReview = $evt.Latest
        $hoursSince = ($now - $latestReview).TotalHours
        if ($hoursSince -lt $AlertThresholdHours) {
            Write-Log "Events-stream cross-check STALE-VIEW downgrade — marked review at $($latestReview.ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant)); would-be ALERT downgraded to OK." "WARN"
            $wouldAlert = $false
        }
    }
    if ($restLatest -and (($null -eq $latestReview) -or ($restLatest -gt $latestReview))) {
        $latestReview = $restLatest
        $hoursSince = ($now - $latestReview).TotalHours
        if ($hoursSince -lt $AlertThresholdHours) {
            Write-Log "GraphQL contributions view STALE — REST cross-check found a marked review at $($latestReview.ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant)); would-be ALERT downgraded to OK (CoursIA wave blindness)." "WARN"
            $wouldAlert = $false
        }
    }
}

$status = "OK"
if ($totalOpenPrs -eq 0) {
    $detail = "no open PRs to review across $($TargetRepos -join ', ')"
}
elseif ($wouldAlert -and $null -eq $hoursSince) {
    $status = "ALERT"
    $detail = "$totalOpenPrs open PR(s) but no review marked '$BodyMarker' among the $MaxReviews latest reviews of $BotLogin (REST cross-check concurs)"
}
elseif ($wouldAlert) {
    $status = "ALERT"
    $detail = "no review in $([Math]::Round($hoursSince,1).ToString($Invariant))h (threshold ${AlertThresholdHours}h) despite $totalOpenPrs open PR(s) (REST cross-check concurs)"
}
else {
    $detail = "last review $([Math]::Round($hoursSince,1).ToString($Invariant))h ago, $totalOpenPrs open PR(s)"
}

$summary = "$status - $detail. Repos: $($repoSummary -join '; '). Container: $(if($containerUp){'up'}else{'DOWN'})."
Write-Log $summary $(if ($status -eq "ALERT") { "ERROR" } else { "INFO" })

if ($DryRun) {
    Write-Log "DRY RUN - no alert sent, state not written$(if ($status -eq 'ALERT') { ' (a real run would have alerted, cooldown permitting)' })." "INFO"
    exit 0
}

# --- alert (with cooldown) ---

$state = Get-State
$shouldAlert = $false
if ($status -eq "ALERT") {
    $cooldownOk = $true
    $lastAlert = ConvertTo-UtcDateTime $state.LastAlert
    if ($lastAlert) {
        if ((($now - $lastAlert).TotalHours) -lt $CooldownHours) { $cooldownOk = $false }
    }
    if ($cooldownOk) {
        $msg = "[REVIEW-WATCHDOG] $summary`n`nThe pr-review cron may be failing silently (status=ok, zero output). Check: gateway logs for 429/timeout/auth errors, gh auth in container, provider health."
        $sent = Send-Telegram $msg
        # Only a DELIVERED alert starts the cooldown. Setting $shouldAlert before the
        # send meant a failed delivery (measured 2026-10-09 08:07Z, request timeout)
        # still stamped LastAlert and suppressed the next 4h — the alert was silently
        # lost. A failed send costs nothing to retry: nothing reaches Telegram.
        $shouldAlert = $sent -eq $true
        Write-Log "Alert to Telegram chat $ReviewChatId (sent=$sent)." $(if ($sent) { "INFO" } else { "WARN" })
    }
    else {
        Write-Log "Alert suppressed (cooldown ${CooldownHours}h not elapsed since last alert)." "INFO"
    }
}

# LastReviewSeen is a HIGH-WATER MARK, not a mirror of this tick's reading: a
# wave-blind tick must never erase a fresher review a previous tick verified by
# REST (measured 2026-10-24 22:37Z: the GraphQL 13:46Z overwrote the REST 21:04Z
# found at 22:07Z, destroying the only fresh evidence before my fallback read it).
$prevSeen = ConvertTo-UtcDateTime $state.LastReviewSeen
$seenForState = $latestReview
if ($prevSeen -and (($null -eq $seenForState) -or ($prevSeen -gt $seenForState))) { $seenForState = $prevSeen }
Set-State @{
    LastRun        = $now.ToString("o", $Invariant)
    LastAlert      = if ($shouldAlert) { $now.ToString("o", $Invariant) } else { $state.LastAlert }
    LastReviewSeen = if ($seenForState) { $seenForState.ToString("o", $Invariant) } else { $null }
}
