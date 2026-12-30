<#
.SYNOPSIS
    Hermes cron-output watchdog — detects cron runs that FAIL SILENTLY.

.DESCRIPTION
    A cron run can die mid-flight and still be recorded as `status=ok`. Measured
    2026-10-08/09: 11 runs across 4 of the 5 Hermes lanes ended on a malformed
    tool call emitted by the hub-served model —

        Tool call "tool_call" failed: missing required parameters: calls.

    — which the framework turns into the run's FINAL RESPONSE (181 chars),
    delivers to Telegram, and records as `ok`. Nothing in jobs.json shows it.
    Consequence: a `[CLUSTER-HEALTH]` tour was silently skipped on 2026-10-08
    12:13Z, and 9 further failures left no trace at all.

    Only `hermes-cluster-tour` has a watchdog. This one covers ALL lanes by
    reading the per-run reports the cron scheduler writes to
    `<hermes home>/cron/output/<job-id>/<timestamp>.md`, which carry both the
    run's `Response Characters` count and its full response body.

    Eight signals (precision + recall):
      THREAD-FAIL  — the body contains the malformed-tool-call marker string.
      STREAM-CUT  — the framework's apology for an upstream stream that ended
                     mid-tool-call became the run's final response (2026-10-31).
      SHORT-OUTPUT — `Response Characters` below MinChars. The shortest real
                     report measured is 152 chars; a run that produced nothing
                     meaningful is a few dozen. An idle cycle is exempt by the
                     scheduler's OWN silence rule, ported in full (2026-12-18):
                     [SILENT] / SILENT / NO_REPLY and every shape the scheduler
                     suppresses, never a re-implementation of a fraction of it.
                     A pr-review response that carries the contract line
                     (N/N reviews posted) is exempt too: the bilan IS the proof,
                     whatever its length (measured 2026-12-30 11:20Z, 98 chars,
                     2 reviews verified at REST, one false Telegram alert).
      SEARCH-DUMP  — the final response ends in raw web-search results (numbered
                     bold titles, each followed by an indented non-GitHub URL):
                     the turn stopped right after a search, with no report.
                     Recorded `ok`. First seen 2026-10-15 12:34Z on ai-01, 4
                     pr-review runs that day, none of which posted its STATUS.
      RUN-ERROR    — the report carries the scheduler's `## Error` section with a
                     traceback (hub IndexError, repetition loop, content filter).
                     It has no `Response Characters` line, so neither signal
                     above could ever see it.
      RUN-FAILED   — the scheduler wrote its `(FAILED)` header WITHOUT the
                     `## Error` traceback section, or its `Error: <exc>` line
                     form: the run failed before the agent produced a final
                     response (state.db lock and authority errors — measured
                     2026-12-13 20:20:36Z, 280 bytes, and 2026-12-18 20:38:19Z,
                     146 bytes, `WriterMutexTimeout: database is locked`). Both
                     recorded `failed` in executions.db, both read "OK" here:
                     no marker, no `Response Characters` line, no `## Error`.
                     Programmatic header (cron/scheduler.py:2551 through
                     cron/scheduler_authority.py:100/153/231; cron/
                     scheduler.py:2140 for the `Error:` line), not model text.
      EMPTY-RESPONSE — the model returned an empty completion (finish_reason:
                     stop) and the framework's apology text became the run's
                     FINAL RESPONSE. Measured 2026-11-03 09:54->10:32Z: 5 runs
                     across 3 lanes (pr-review, notebook-audit, ping-intercom),
                     all recorded `ok`, all INVISIBLE to this organ (184-223
                     chars, above MinChars, no `## Error` section) while its log
                     read "no new cron output failure". Variant with "~N input
                     tokens" = the lane's conversation context is saturated
                     (09:12Z pr-review, ~184703 tokens). Root cause upstream
                     (ai-01 LLM primary / provider wave), lanes self-recovered
                     at their next slot — the signal is the RATE, not the event.
      TRUNCATED-REASONING — the run's final response is the model's mid-work
                     thinking, cut mid-thought, with no bilan, no terminal
                     marker and no error. Measured 2026-11-06 09:37:25Z
                     (pr-review, 1144 chars: "Vérifions d'abord si le top …"):
                     it posted ZERO reviews while this organ's log read "OK" at
                     09:41, 10:11 and 10:41Z — every other signal was blind
                     (above MinChars, no apology marker, no `## Error`).
                     Scoped to pr-review: its prompt makes the "N/N reviews
                     posted" bilan line mandatory, and that line is the
                     discriminator (48/50 measured reports carry it, the other
                     two say "reviews postées"/"publiées"). A generic
                     "no terminal marker" predicate was tried first and produced
                     4 false positives / 5 hits on real healthy reports.
                     The lower bound is MinChars since 2026-12-18: a 147-char
                     fragment ("... Bilan final.", ZERO review posted, run
                     15:35->16:10Z) sat between MinChars and the former 300-char
                     gate and read "OK" at 16:11Z and 16:41Z. On the 50 retained
                     pr-review reports (2026-12-16 20:23Z -> 2026-12-18 23:52Z)
                     every completed run carries the contract line except that
                     fragment and one DELIVERED run whose report was written in
                     Chinese (3 reviews verified at REST) — so a missing line is
                     not a proof of loss: when the response cites review id(s),
                     the log and the alert say so (NOTE), for a REST check.

    IMPORTANT — THREAD-FAIL does NOT mean the run's work was lost. The abort can
    land anywhere in the run, and the two measured cases differ:
      - 2026-10-08 12:13Z cluster-tour died BEFORE posting -> [CLUSTER-HEALTH]
        T#161 was never written (the tour watchdog alerted for it at 12:37Z).
      - 2026-10-09 00:13Z cluster-tour posted T#162 at 00:21:46Z and then died
        at 00:22:12Z -> the abort cost nothing but the run's own summary.
    So this organ reports the ABORT and stops there. Whether work was lost is
    per-run and has to be read from the report body; only lane-specific
    watchdogs (e.g. hermes-cluster-tour-watchdog.ps1) can judge that.

    INDEPENDENT observer: reads everything from the host volume, so it keeps
    alerting while the container is down — exactly when a silent failure is
    most likely to go unnoticed.

    Alert behaviour: EVERY failure is written to the log (full instrumentation,
    the rate is the data); Telegram alerts are aggregated per run and rate-
    limited by a state-file cooldown so a burst does not become spam. The
    cooldown is PER FAILURE FAMILY (reason), not global: a family already
    delivered inside the window waits, any other family is alerted.

    File tracking: already-reported files are remembered in the state file, so
    a failure alerts once, not once per tick. Only files modified within
    LookbackHours are scanned.

.NOTES
    Deploy as a Windows Scheduled Task on po-2026 (same pattern as
    hermes-review-watchdog.ps1):
    - Trigger: every 30 minutes (off-minute, e.g. :11/:41 — deliberately
      distinct from the review/MCP watchdogs' :07/:37)
    - Action: powershell -NoProfile -File "...\hermes-cron-output-watchdog.ps1"
    - Run whether user is logged on or not

    Author: Hermes Agent workspace
#>

param(
    # Hermes home on the host volume (persists across rebuilds).
    [string]$HermesHome = "$env:USERPROFILE\.hermes",
    # A run whose response is shorter than this produced nothing meaningful.
    # Length cannot separate a terse report from the known abort: a real pr-review
    # report measured 152 chars on ai-01 (15/10), the abort body is 181. THREAD-FAIL
    # catches the abort by its marker; this floor only catches near-empty runs.
    [int]$MinChars = 100,
    # Only inspect reports modified this recently.
    [double]$LookbackHours = 26.0,
    # At most one Telegram alert PER FAILURE FAMILY (reason) per cooldown window.
    [double]$CooldownHours = 3.0,
    # Cap on remembered filenames (keeps the state file small).
    [int]$MaxSeen = 400,
    [string]$HostEnvFile = "$env:USERPROFILE\.hermes\.env",
    [string]$ReviewChatId = "-1003904676273",
    # Validate detection and logging without sending any Telegram alert, and
    # without touching the state file. Use this to prove the organ works before
    # arming it.
    [switch]$DryRun,
    # One-time: adopt every failure currently in the window as already-known and
    # alert nothing. Used when arming the organ on an existing backlog, so the
    # first production tick reports 0 new instead of dumping the whole history.
    [switch]$Seed,
    [string]$LogPath = "$PSScriptRoot\..\logs\cron-output-watchdog.log",
    [string]$StateFile = "$PSScriptRoot\..\logs\cron-output-watchdog-state.json"
)

$ErrorActionPreference = "Stop"
$Invariant = [Globalization.CultureInfo]::InvariantCulture

# Marker the framework prints when the model emits an unusable tool call. The tool
# name and the missing-parameter list vary by model output (measured: "tool_call"/
# calls 08/10, "vision_analyze"/question 28/10 01:31Z — missed by the literal form):
# match the class shape, not the founding incident's exact string.
$ThreadFailMarker = 'failed: missing required parameters:'
# Stream cut mid-turn (measured 31/10 23:47Z, pr-review): the upstream stream ends
# while a tool call is in flight, the framework delivers its apology text as the
# run's FINAL RESPONSE (168 chars — above MinChars, so neither SHORT-OUTPUT nor
# THREAD-FAIL could see it), and the run is recorded `ok`. Same class as THREAD-FAIL:
# an abort that becomes the report.
$StreamCutMarker = 'Stream ended without a finish_reason'
# Empty completion delivered as the final response (measured 2026-11-03, two
# framework wordings: "...and the conversation context is very large
# (finish_reason: stop, ~NNN input tokens)" and "...(finish_reason: stop). This
# is usually transient..."). Response-only, same as STREAM-CUT: the prompt may
# quote the marker. Above MinChars (184/223), so no other signal can see it.
$EmptyResponseMarker = 'model returned an empty response'
# Scheduler error section: the heading, then a Python traceback.
$RunErrorPattern = '(?ms)^## Error\s*$.*?Traceback \(most recent call last\)'
# Scheduler-written failure WITHOUT a traceback section (see RUN-FAILED above). Two
# programmatic forms, both at the very top of the report: the header carrying
# "(FAILED)" (cron/scheduler_authority.py: "# Cron Job: <id> (FAILED)\n\n<error>\n"),
# and the bare "Error: <exc>" line under a plain header (cron/scheduler.py:2140).
$RunFailedHeaderPattern = '(?m)\A# Cron Job: [^\r\n]+\(FAILED\)[ \t]*\r?$'
$RunErrorLinePattern = '(?m)\A# Cron Job: [^\r\n]+\r?\n[ \t]*\r?\n?Error: \S'
# One raw search hit: "N. **title**" then an indented URL. GitHub URLs are excluded
# so a real report listing PR links on their own line cannot match.
$SearchHitPattern = '(?m)^\d+\. \*\*.+\*\*[ \t]*\r?\n[ \t]+https?://(?!github\.com)\S+'
$SearchDumpMinHits = 3
# An idle cycle is exempt by the scheduler's own silence rule, ported in full since
# 2026-12-18 in Test-SchedulerSilence (see the block above). History of the port:
# until then a single regex peeled only * / ** / backticks.
# Final response that is a TRUNCATED REASONING TAIL (measured 2026-11-06 09:37Z,
# pr-review): the model's mid-work thinking — "Tier-âgé : … Vérifions d'abord si
# le top #24116/#24534 ont des reviews … (non-clusterManager)." — became the run's
# FINAL RESPONSE. 1144 chars (above MinChars), no `## Error`, no apology marker,
# no [SILENT]: every existing signal read it as a normal report, and the organ
# logged "OK" at 09:41/10:11/10:41Z while the run had posted ZERO reviews.
# SCOPE = pr-review only, because its prompt makes a bilan line mandatory and that
# line is the discriminator. A generic "no terminal marker at all" predicate was
# built first and MEASURED against the retained corpus: 4 false positives out of
# 5 hits (audit c439 ends "Ledger 862/862, pop 862, drift 0" and a real ping with
# an [ASK] carry none of the assumed markers). The verb set comes from 50 measured
# pr-review reports: 48 say posted/postées/publiées; the 3rd non-conforming one
# (2026-11-05 01:38) says "reviews postées" — hence the French forms.
# Extending to another lane requires measuring THAT lane's contract first.
# 2026-12-10 11:31Z: a DELIVERED run (review 6278550498 posted 11:05:36Z) wrote
# "1/1 revues publiées" — the French noun "revue", not "review" — and was flagged
# TRUNCATED-REASONING + Telegram-alerted at 11:41Z for work that was not lost. A
# second delivered run (2026-12-09 02:22Z, flagged 02:41Z) says "2/5 avis publiés":
# the noun "avis" AND the masculine participle "publiés", where the verb set only
# knew the feminine "publiées". The bilan wording is an output format the model may
# re-word: assert on it, never assume.
# The contract line is an OUTPUT FORMAT the model re-words: measured 2026-12-18 09:56:04Z,
# a complete report ending "2/3 avis livres ... 2/2 revisions publiees + 1 revue completee"
# (2 new reviews verified at REST) was flagged TRUNCATED-REASONING for want of the words
# "revisions"/"livres" - same class as the [Hermes marker drift. Accept the wording variants.
$PrReviewContractPattern = '(?i)\d+\s*/\s*\d+\s+(?:reviews?|revues?|avis|r[ée]visions?)\s+(?:posted|post[ée]e?s?|publi[ée]e?s?|[ée]mise?s?|envoy[ée]e?s?|livr[ée]e?s?)'
# Lower bound of the TRUNCATED-REASONING predicate. Was 300 (the founding case
# measured 1144 chars). Measured 2026-12-18 16:10:53Z, pr-review: a 147-char
# mid-work fragment ("Reference ecrite (...). Bilan final.") — ZERO review posted
# — fell between MinChars and the gate and read "OK" at 16:11Z and 16:41Z. The
# prompt makes the contract line mandatory even at X=0, and the retained corpus
# (50 pr-review reports, 2026-12-16 20:23Z -> 2026-12-18 23:52Z) holds no
# completed run between MinChars and 300 chars other than aborts (caught first,
# by marker) and that fragment. Above MinChars anything the scheduler treats as
# silence is still exempt (Test-SchedulerSilence, checked before this gate).
$TruncatedMinChars = 100
# A review id as GitHub prints it: 10 digits, currently 64xxxxxxx (measured 2026-12-18:
# 6419696204). Cited in a pr-review response WITHOUT the contract line, it is evidence
# that the bilan was re-worded or translated rather than lost - said, not asserted.
# (First draft counted 9 digits and matched nothing: the harness caught it.)
$ReviewIdPattern = '\b6[0-9]{9}\b'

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

function Get-State {
    if (Test-Path $StateFile) {
        try { return Get-Content $StateFile -Raw | ConvertFrom-Json } catch { }
    }
    return [pscustomobject]@{ LastAlert = $null; LastRun = $null; SeenFiles = @(); FailureCount = 0 }
}

function Set-State {
    param($State)
    $State | ConvertTo-Json -Depth 4 | Set-Content $StateFile -Encoding UTF8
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

# job-id -> human name, from the live jobs.json (never hardcoded, so a renamed
# or added lane is labelled correctly without touching this script).
function Get-JobNameMap {
    $map = @{}
    $jobsFile = Join-Path $HermesHome "cron\jobs.json"
    if (-not (Test-Path $jobsFile)) { return $map }
    try {
        $raw = Get-Content $jobsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $jobs = if ($raw -is [array]) { $raw } elseif ($raw.jobs) { $raw.jobs } else { @() }
        foreach ($j in $jobs) {
            $id = "$($j.id)"
            if ($id) { $map[$id] = "$($j.name)" }
        }
    } catch {
        Write-Log "Could not parse jobs.json for lane names: $($_.Exception.Message)" "WARN"
    }
    return $map
}

# --- scheduler silence rule, PORTED (2026-12-18) ---
# The scheduler decides silence with one matcher:
# cron/scheduler.py _is_cron_silence_response -> gateway/response_filters.py
# is_autonomous_silence_response. Until 2026-12-18 this organ re-implemented a fraction
# of it with a single regex that peeled only * / ** / backticks. On 24 shapes that regex
# flagged 16: 9 the scheduler itself treats as silence (padded or damaged markers,
# bracketed prefix, fenced code span, invisible characters, CJK), 2 near-markers
# (<SILENT>) and 5 of real content. Measured case: 17/12 17:44:50Z on inbox-poll the
# model wrote <SILENT> (8 chars) and this organ raised SHORT-OUTPUT + a Telegram alert
# at 18:11:02Z for a healthy idle cycle. NB a "suppressed" delivery_outcome in
# executions.db proves nothing here: inbox-poll delivers to `local`, so every one of
# its runs reads "suppressed" whatever the response was.
# The functions below are a line-for-line port of the image's matcher
# (hermes-agent:sync-20261203), parity-proven against the real function. When the
# image changes that rule, this port must follow: re-run the parity harness.
# ASCII ONLY in this block: the file has no BOM and PS 5.1 reads it as ANSI, so the
# CJK markers are built from code points instead of being written as literals.

function Get-SilenceRule {
    # LIVE_GATEWAY_SILENT_MARKERS, _BRACKETED_SILENCE_MARKERS (the bracketed subset,
    # which drives the prefix rule) and _MARKER_LENGTH_CAP.
    $jing = ([string][char]0x9759) + [string][char]0x9ED8      # "silent", zh-Hans
    $chenmo = ([string][char]0x6C89) + [string][char]0x9ED8     # "silence", zh-Hans
    $shenhe = ([string][char]0x5BA1) + [string][char]0x6838     # "reviewed": a lane's drifted label
    return @{
        Markers   = @('[SILENT]', 'SILENT', 'NO_REPLY', 'NO REPLY', "[$jing]", $jing, "[$chenmo]", $chenmo, "[$shenhe]", $shenhe)
        Bracketed = @('[SILENT]', "[$jing]", "[$chenmo]", "[$shenhe]")
        Cap       = 64
    }
}

function Remove-FormatChars {
    # _strip_format_characters: Unicode format characters (category Cf) are dropped.
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return [regex]::Replace($Text, '\p{Cf}', '')
}

function Get-CanonicalCandidate {
    # _canonical_silence_candidate: Cf dropped, trimmed, upper-cased, whitespace runs
    # collapsed, then whitespace hugging the inside of square brackets dropped.
    param([string]$Text)
    $s = (Remove-FormatChars $Text).Trim().ToUpperInvariant()
    $s = [regex]::Replace($s, '\s+', ' ')
    $s = [regex]::Replace($s, '\[\s+', '[')
    $s = [regex]::Replace($s, '\s+\]', ']')
    return $s
}

function Test-EdgePunct {
    # _is_edge_punctuation: any punctuation, except the structural square brackets
    # (so a malformed "[SILENT" cannot become "SILENT").
    param([char]$Char)
    # .NET names the categories OtherPunctuation / DashPunctuation / OpenPunctuation ... :
    # the test is on the SUFFIX (Python: category startswith "P").
    if ($Char -eq [char]'[' -or $Char -eq [char]']') { return $false }
    return [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($Char).ToString().EndsWith('Punctuation')
}

function Remove-EdgePunct {
    # _strip_edge_silence_punctuation: "<SILENT>", "*NO_REPLY*", ".NO_REPLY", "(SILENT)".
    param([string]$Text)
    $s = 0
    $e = $Text.Length
    while ($s -lt $e -and (Test-EdgePunct ([char]$Text[$s]))) { $s++ }
    while ($e -gt $s -and (Test-EdgePunct ([char]$Text[$e - 1]))) { $e-- }
    return $Text.Substring($s, $e - $s).Trim()
}

function Test-IntentionalSilence {
    # is_intentional_silence_response: the whole text IS a marker (marker-sized).
    param([string]$Text)
    $rule = Get-SilenceRule
    $stripped = $Text.Trim()
    if ($stripped.Length -eq 0 -or $stripped.Length -gt $rule.Cap) { return $false }
    $forms = @($stripped)
    $depunctuated = Remove-EdgePunct $stripped
    if ($depunctuated -ne $stripped) { $forms += $depunctuated }
    foreach ($f in $forms) {
        $c = Get-CanonicalCandidate $f
        foreach ($m in $rule.Markers) {
            if ([string]::Equals($c, $m, [StringComparison]::Ordinal)) { return $true }
        }
    }
    return $false
}

function Remove-CodeWrap {
    # _strip_code_wrap: a whole-value fenced block, then symmetric inline backtick runs.
    param([string]$Text)
    $t = $Text.Trim()
    $fence = '```'
    if ($t.Length -ge 6 -and $t.StartsWith($fence, [StringComparison]::Ordinal) -and $t.EndsWith($fence, [StringComparison]::Ordinal)) {
        $inner = $t.Substring(3, $t.Length - 6)
        $nl = $inner.IndexOf("`n", [StringComparison]::Ordinal)
        if ($nl -ge 0) { $inner = $inner.Substring($nl + 1) }
        $t = $inner.Trim()
    }
    $bt = [char]'`'
    while ($t.Length -ge 2 -and $t[0] -eq $bt -and $t[$t.Length - 1] -eq $bt) {
        $t = $t.Trim($bt).Trim()
    }
    return $t
}

function Get-LeadingCodeSpan {
    # _strip_leading_code_span: content of a leading inline code span, as in
    # "`[SILENT]` note"; the text itself when there is none, or when the span
    # crosses a line (a fenced block opening with the marker is content).
    param([string]$Text)
    $bt = [string][char]'`'
    if (-not $Text.StartsWith($bt, [StringComparison]::Ordinal)) { return $Text }
    $run = $Text.Length - $Text.TrimStart([char]'`').Length
    $close = $Text.IndexOf(($bt * $run), $run, [StringComparison]::Ordinal)
    if ($close -lt 0) { return $Text }
    $segment = $Text.Substring($run, $close - $run)
    if ($segment.IndexOf("`n", [StringComparison]::Ordinal) -ge 0) { return $Text }
    return $segment.Trim()
}

function Test-WithinOneEdit {
    # _within_one_edit: optimal-string-alignment distance <= 1 (one dropped, extra,
    # replaced or swapped letter).
    param([string]$A, [string]$B)
    if ([Math]::Abs($A.Length - $B.Length) -gt 1) { return $false }
    if ($A.Length -eq $B.Length) {
        $diffs = @()
        for ($i = 0; $i -lt $A.Length; $i++) { if ($A[$i] -ne $B[$i]) { $diffs += $i } }
        if ($diffs.Count -le 1) { return $true }
        return ($diffs.Count -eq 2 -and $diffs[1] -eq ($diffs[0] + 1) -and $A[$diffs[0]] -eq $B[$diffs[1]] -and $A[$diffs[1]] -eq $B[$diffs[0]])
    }
    $short = $A
    $long = $B
    if ($A.Length -gt $B.Length) { $short = $B; $long = $A }
    for ($i = 0; $i -lt $long.Length; $i++) {
        if (($long.Substring(0, $i) + $long.Substring($i + 1)) -ceq $short) { return $true }
    }
    return $false
}

function Test-DamagedSilentMarker {
    # _is_damaged_silent_marker: a whole reply that is [SILENT] damaged in transit or
    # by the model's own typing ("[", "[S", "[SLENT]", "[SLIENT]", "[ SILENT ]").
    # "[URGENT]", "[SILVER]" and "[SLENT] extra words" are not that shape.
    param([string]$Text)
    $rule = Get-SilenceRule
    $form = (Remove-FormatChars $Text).Normalize([System.Text.NormalizationForm]::FormKC).ToLowerInvariant()
    $form = Remove-EdgePunct (Remove-CodeWrap $form)
    if ($form.Length -gt $rule.Cap) { return $false }
    $m = [regex]::Match($form, '\A\[\s*([^\s\[\]]*)\s*(\]?)\z')
    if (-not $m.Success) { return $false }
    $letters = $m.Groups[1].Value
    $closed = ($m.Groups[2].Value -eq ']')
    if (-not $closed -and 'silent'.StartsWith($letters, [StringComparison]::Ordinal)) { return $true }
    return (Test-WithinOneEdit $letters 'silent')
}

function Test-SchedulerSilence {
    # is_autonomous_silence_response: True when the scheduler suppresses the delivery.
    # Whole response, its first non-blank line or its last one holds nothing but a
    # marker; or a bracketed marker opens the response ("[SILENT] nothing new this
    # tick"); or the whole reply is a damaged marker. A token buried mid-sentence is
    # content.
    param([string]$Text)
    $stripped = (Remove-FormatChars $Text).Trim()
    if ($stripped.Length -eq 0) { return $false }
    $lines = @([regex]::Split($stripped, '\r\n|[\n\r\v\f\x85  \x1c\x1d\x1e]') | Where-Object { $_.Trim().Length -gt 0 })
    $rule = Get-SilenceRule
    $head = Get-CanonicalCandidate (Get-LeadingCodeSpan $stripped)
    foreach ($b in $rule.Bracketed) {
        if ($head.StartsWith($b, [StringComparison]::Ordinal)) { return $true }
    }
    if (Test-DamagedSilentMarker $stripped) { return $true }
    $candidates = @($stripped, $lines[0], $lines[$lines.Count - 1])
    foreach ($c in $candidates) {
        if ((Test-IntentionalSilence $c) -or (Test-IntentionalSilence (Remove-CodeWrap $c))) { return $true }
    }
    return $false
}

function Test-NearSilentMarker {
    # NOT part of the scheduler's rule, and deliberately so. A whole response (or its
    # first / last non-blank line) that is nothing but the token, optionally wrapped in
    # a SYMMETRIC pair of 1-2 non-word, non-bracket characters: "<SILENT>", "~~SILENT~~".
    # The scheduler treats "<" and ">" as math symbols, not punctuation, so it does NOT
    # strip them: on a lane that delivers to a chat it sends "<SILENT>" as content; on a
    # local-delivery lane nothing leaves the run either way. For THIS organ the only
    # question is "idle cycle or dead run?": a run whose whole response is that token is
    # an idle cycle, so it is exempt from SHORT-OUTPUT and logged NEAR-SILENT instead
    # (the rate is the data). Measured once in the retained corpus (17/12 17:44:50Z,
    # inbox-poll, 8 chars) against 49 exact markers.
    param([string]$Text)
    $t = (Remove-FormatChars $Text).Trim()
    if ($t.Length -eq 0 -or $t.Length -gt 64) { return $false }
    $lines = @([regex]::Split($t, '\r\n|[\n\r\v\f\x85  \x1c\x1d\x1e]') | Where-Object { $_.Trim().Length -gt 0 })
    $pattern = '\A([^\w\s\[\]]{1,2})?[ \t]*\[?(?:SILENT|NO_REPLY|NO REPLY)\]?[ \t]*(?(1)[^\w\s\[\]]{1,2})\z'
    foreach ($c in @($t, $lines[0], $lines[$lines.Count - 1])) {
        if ([regex]::IsMatch($c.Trim(), $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) { return $true }
    }
    return $false
}

# job-id -> delivery target (local | platform:chat), same source as the lane names.
# Only used to word the NEAR-SILENT log line: on a non-local lane the scheduler would
# SEND the unrecognized shape as content.
function Get-JobDeliverMap {
    $map = @{}
    $jobsFile = Join-Path $HermesHome "cron\jobs.json"
    if (-not (Test-Path $jobsFile)) { return $map }
    try {
        $raw = Get-Content $jobsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $jobs = if ($raw -is [array]) { $raw } elseif ($raw.jobs) { $raw.jobs } else { @() }
        foreach ($j in $jobs) {
            $id = "$($j.id)"
            if ($id) { $map[$id] = "$($j.deliver)" }
        }
    } catch { }
    return $map
}

# --- setup ---

$now = [datetime]::UtcNow
$outputRoot = Join-Path $HermesHome "cron\output"
if (-not (Test-Path $outputRoot)) {
    Write-Log "cron output root not found at $outputRoot — nothing to inspect." "WARN"
    exit 0
}

$state = Get-State
$seen = @()
if ($state.SeenFiles) { $seen = @($state.SeenFiles) }
$jobNames = Get-JobNameMap
$jobDeliver = Get-JobDeliverMap

# --- scan reports ---

$cutoff = $now.AddHours(-$LookbackHours)
$failures = @()

foreach ($dir in (Get-ChildItem -Path $outputRoot -Directory -ErrorAction SilentlyContinue)) {
    $jobId = $dir.Name
    $label = if ($jobNames.ContainsKey($jobId)) { $jobNames[$jobId] } else { $jobId }
    # How the NEAR-SILENT line is worded (Test-NearSilentMarker): only a lane that
    # delivers to a chat would let the unrecognized shape out of the run.
    $deliver = if ($jobDeliver.ContainsKey($jobId)) { $jobDeliver[$jobId] } else { '' }
    $nearLevel = 'INFO'
    $nearNote = ''
    if ($deliver -and $deliver -ne 'local') {
        $nearLevel = 'WARN'
        $nearNote = " - the lane delivers to '$deliver', so the scheduler would send it as content"
    }

    $reports = Get-ChildItem -Path $dir.FullName -Filter "*.md" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTimeUtc -ge $cutoff }

    foreach ($r in $reports) {
        $key = "$jobId/$($r.Name)"
        if ($seen -contains $key) { continue }
        # The report is written when the run ENDS, so a file touched in the last
        # two minutes may still be flushing — evaluating it mid-write would read
        # a truncated body and raise a false SHORT-OUTPUT.
        if (($now - $r.LastWriteTimeUtc).TotalMinutes -lt 2) { continue }

        $body = Get-Content $r.FullName -Raw -ErrorAction SilentlyContinue
        if ($null -eq $body) { continue }

        $reason = $null
        $note = $null
        # Only the response is searched for hits: the report also embeds the job's prompt.
        $respAt = $body.IndexOf('## Response')
        $response = if ($respAt -ge 0) { $body.Substring($respAt) } else { '' }
        if ($body -match [regex]::Escape($ThreadFailMarker)) {
            $reason = "THREAD-FAIL"
        }
        elseif ($response -match [regex]::Escape($StreamCutMarker)) {
            # Searched in the response only: the marker is the framework's apology
            # text, and reading the prompt for it would re-introduce prompt hits.
            $reason = "STREAM-CUT"
        }
        elseif ($response -match [regex]::Escape($EmptyResponseMarker)) {
            # Same class as STREAM-CUT: an apology text became the report.
            # Searched in the response only, for the same reason.
            $reason = "EMPTY-RESPONSE"
        }
        elseif ($body -match $RunErrorPattern) {
            $reason = "RUN-ERROR"
        }
        elseif ($body -match $RunFailedHeaderPattern -or $body -match $RunErrorLinePattern) {
            # Scheduler-written, certain: a failure that never reached the agent's
            # final response (state.db lock, authority). Checked after RUN-ERROR, so
            # a failure that DOES carry the traceback keeps its family.
            $reason = "RUN-FAILED"
        }
        elseif ([regex]::Matches($response, $SearchHitPattern).Count -ge $SearchDumpMinHits) {
            $reason = "SEARCH-DUMP"
        }
        else {
            # "**Response Characters:** 181"
            $m = [regex]::Match($body, 'Response Characters:\*{0,2}\s*(\d+)')
            if ($m.Success) {
                $chars = [int]$m.Groups[1].Value
                # An idle cycle is the SCHEDULER's own silence rule, ported in full since
                # 2026-12-18 (Test-SchedulerSilence, above). The rule (cron/scheduler.py
                # _is_cron_silence_response -> gateway/response_filters.py
                # is_autonomous_silence_response): [SILENT] — or the bracketless SILENT /
                # NO_REPLY / NO REPLY a model emits when it drops the brackets — as the
                # whole response or its own first/last line, trimmed, case-insensitive,
                # symmetric markdown wrap peeled. A token buried mid-sentence is content.
                # Until 2026-12-16 only the exact bare "[SILENT]" was exempt, so an idle
                # cycle could read as a dead run: measured that day on inbox-poll,
                # 03:39:59Z (94 chars ending in a [SILENT] line) and 04:39:24Z (bare
                # "SILENT") -> 2 SHORT-OUTPUT verdicts, 1 Telegram alert for nothing.
                # Only the SHORT-OUTPUT floor is concerned: the other signals (THREAD-FAIL,
                # RUN-ERROR, ...) are checked before, on their own markers.
                $finalText = $response -replace '(?s)\A## Response', ''
                $silent = Test-SchedulerSilence $finalText
                if (-not $silent -and (Test-NearSilentMarker $finalText)) {
                    # Idle cycle assumed (see Test-NearSilentMarker): exempt from the
                    # floor, but said - this shape is NOT in the scheduler's rule.
                    $silent = $true
                    Write-Log ("NEAR-SILENT — {0} ({1}): the response is a marker shape the scheduler does NOT recognize{2}" -f $label, $r.Name, $nearNote) $nearLevel
                }
                # A pr-review response that carries the CONTRACT LINE has delivered its
                # bilan: its length is not evidence of a dead run. Measured 2026-12-30
                # 11:20:18Z: a complete run (2/2 reviews posted, both verified at REST -
                # review 6559304979 at 11:15:37Z and review 6559348140 at 11:19:51Z)
                # whose whole response was 98 chars, below the 100-char floor, was read
                # as SHORT-OUTPUT and a Telegram alert went out for work that was done.
                # The same predicate as TRUNCATED-REASONING below decides it, so both
                # signals agree on what a bilan is. The floor still applies to every
                # other response, pr-review included.
                $hasContract = ($label -match 'pr-review') -and ($response -match $PrReviewContractPattern)
                if ($chars -lt $MinChars -and $silent -eq $false -and $hasContract -eq $false) { $reason = "SHORT-OUTPUT" }
                elseif ($chars -ge $TruncatedMinChars -and -not $silent -and $label -match 'pr-review' -and $response -notmatch $PrReviewContractPattern) {
                    $reason = "TRUNCATED-REASONING"
                    # Measured 2026-12-18 19:40:13Z: a DELIVERED run (3 reviews) whose
                    # report was written in Chinese - no "N/N reviews posted" line in any
                    # language this organ knows. Review id(s) in the response and absent
                    # from the prompt part are said here, so the reader checks REST
                    # before reading the run as lost. They are evidence, not a proof:
                    # a pre-existing id can be cited too.
                    $promptPart = if ($respAt -gt 0) { $body.Substring(0, $respAt) } else { '' }
                    $promptIds = @([regex]::Matches($promptPart, $ReviewIdPattern) | ForEach-Object { $_.Value })
                    $cited = @([regex]::Matches($response, $ReviewIdPattern) | ForEach-Object { $_.Value } | Where-Object { $promptIds -notcontains $_ } | Select-Object -Unique)
                    if ($cited.Count -gt 0) { $note = "cites review id(s) $($cited -join ', ') - bilan possibly re-worded or translated, verify at REST" }
                }
            }
        }

        if ($reason) {
            $failures += [pscustomobject]@{
                Job    = $label
                JobId  = $jobId
                File   = $r.Name
                When   = $r.LastWriteTimeUtc
                Reason = $reason
                Note   = $note
            }
            $noteText = if ($note) { " - NOTE: $note" } else { '' }
            Write-Log "FAILURE $reason — $label ($($r.Name), $($r.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', $Invariant)))$noteText" "ERROR"
        }
    }
}

# --- evaluate ---

$totalFailures = [int]$state.FailureCount + $failures.Count
$cooldownOk = $false
$blocked = @()
$sent = $false

if ($failures.Count -eq 0) {
    Write-Log "OK - no new cron output failure in the last ${LookbackHours}h (cumulative seen: $totalFailures)." "INFO"
}
else {
    $byLane = ($failures | Group-Object Job | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ", "
    Write-Log "DETECTED $($failures.Count) new failure(s): $byLane (cumulative: $totalFailures)." "ERROR"

    # Built unconditionally: the dry run must be able to show exactly what
    # would have been sent.
    $lines = $failures | Sort-Object When | ForEach-Object {
        $noteText = if ($_.Note) { " ($($_.Note))" } else { '' }
        "  - $($_.Job) @ $($_.When.ToString('MM-dd HH:mm', $Invariant))Z [$($_.Reason)]$noteText"
    }
    $reasons = @($failures | ForEach-Object { $_.Reason } | Sort-Object -Unique)
    $legend = @{
        'THREAD-FAIL'  = "THREAD-FAIL (recorded ok): a malformed tool call from the hub-served model became the run's final response."
        'STREAM-CUT'   = "STREAM-CUT (recorded ok): the upstream stream was cut mid-tool-call and the framework's apology became the report."
        'SHORT-OUTPUT' = "SHORT-OUTPUT (recorded ok): the run produced almost nothing."
        'SEARCH-DUMP'  = "SEARCH-DUMP (recorded ok): the run ended on raw web-search results instead of its report."
        'RUN-ERROR'    = "RUN-ERROR: the scheduler logged a traceback (see the report's Error section)."
        'RUN-FAILED'   = "RUN-FAILED: the scheduler recorded the run as failed before any final response (state.db lock / authority error, see the report's single error line)."
        'EMPTY-RESPONSE' = "EMPTY-RESPONSE (recorded ok): the model returned an empty completion and the framework's apology became the report (upstream/provider wave; check the lane's next slot for recovery)."
        'TRUNCATED-REASONING' = "TRUNCATED-REASONING (recorded ok): the run's final response carries no bilan line this organ recognizes and no error. Read the response: a mid-work fragment means the work was lost; review id(s) cited in the line above mean the bilan was probably re-worded or translated (verify at REST)."
    }
    $msg = @(
        "[CRON-OUTPUT-WATCHDOG] $($failures.Count) cron run(s) FAILED",
        "",
        ($lines -join "`n"),
        "",
        (($reasons | ForEach-Object { $legend[$_] }) -join "`n"),
        "",
        "$totalFailures cumulative. A failed run does NOT always mean lost work - a run that posted before failing cost nothing. Read <hermes home>/cron/output/<job-id>/ to tell which case it was."
    ) -join "`n"

    # The cooldown is PER REASON. Measured 2026-12-10: a delivered alert at 11:41Z
    # (a false TRUNCATED-REASONING on a run that had posted its review) started the
    # single 3 h cooldown, which then suppressed the alert for the real death at
    # 13:46Z ('session storage busy', RUN-ERROR) — two unrelated families, one
    # silence. A family already delivered inside the window waits; any family not
    # delivered inside the window is alerted, whatever else was alerted before.
    $alertedAt = @{}
    if ($state.AlertsByReason) {
        foreach ($a in @($state.AlertsByReason)) {
            if ($a.Reason -and $a.At) { $alertedAt["$($a.Reason)"] = "$($a.At)" }
        }
    }
    elseif ($state.LastAlert) {
        # State written by the single-cooldown version: which families that alert
        # listed is unknown, so keep its promise for at most one window (every
        # family counts as alerted then) rather than re-announce old failures.
        foreach ($k in $legend.Keys) { $alertedAt[$k] = "$($state.LastAlert)" }
    }
    foreach ($r in $reasons) {
        $fresh = $false
        $start = $alertedAt[$r]
        if ($start) {
            try {
                $t = [datetime]::Parse($start, $Invariant, [Globalization.DateTimeStyles]::AdjustToUniversal)
                $fresh = (($now - $t).TotalHours) -lt $CooldownHours
            } catch { }
        }
        if ($fresh) { $blocked += $r } else { $cooldownOk = $true }
    }

    if ($DryRun) {
        $verdict = if ($cooldownOk) { "WOULD SEND (families outside their cooldown)" } else { "WOULD SUPPRESS (every family inside its cooldown)" }
        $blockedText = if ($blocked.Count) { $blocked -join ", " } else { "none" }
        Write-Log "DRY RUN - alert suppressed, state not written. Per-family cooldown: $verdict; in cooldown: $blockedText. Would have sent:`n$msg" "INFO"
        exit 0
    }

    if ($Seed) {
        Write-Log "SEED - adopting $($failures.Count) existing failure(s) as already-known; no alert sent and no cooldown started." "INFO"
    }
    elseif ($cooldownOk) {
        $sent = Send-Telegram $msg
        Write-Log "Alert to Telegram chat $ReviewChatId (sent=$sent; families: $($reasons -join ', '))." $(if ($sent) { "INFO" } else { "WARN" })
    }
    else {
        Write-Log "Alert suppressed (cooldown ${CooldownHours}h not elapsed for: $($blocked -join ', '))." "INFO"
    }
}

# --- persist state ---

# A dry run that found nothing still reaches this point: it must not write either.
if ($DryRun) { exit 0 }

# Remember every failure reported so a later tick never double-counts it.
# Successful reports are deliberately NOT remembered: they can never turn into
# a failure afterwards, so re-reading them is harmless and keeps the state small.
$newSeen = @($seen)
foreach ($f in $failures) {
    $k = "$($f.JobId)/$($f.File)"
    if ($newSeen -notcontains $k) { $newSeen += $k }
}
if ($newSeen.Count -gt $MaxSeen) { $newSeen = $newSeen[($newSeen.Count - $MaxSeen)..($newSeen.Count - 1)] }

# Per-family cooldown bookkeeping. Only a DELIVERED alert starts a cooldown (same rule
# as the review watchdog): an undelivered one must not buy silence for its family.
$alertsByReason = @()
if ($state.AlertsByReason) {
    $alertsByReason = @(@($state.AlertsByReason) | ForEach-Object {
        [pscustomobject]@{ Reason = "$($_.Reason)"; At = "$($_.At)" }
    })
}
if ($sent -eq $true -and $reasons) {
    $stamp = $now.ToString("o", $Invariant)
    foreach ($r in $reasons) {
        $hit = $alertsByReason | Where-Object { $_.Reason -eq $r } | Select-Object -First 1
        if ($hit) { $hit.At = $stamp }
        else { $alertsByReason += [pscustomobject]@{ Reason = $r; At = $stamp } }
    }
}

Set-State ([pscustomobject]@{
    LastRun       = $now.ToString("o", $Invariant)
    # LastAlert = last alert of ANY family (kept for readers of the state file);
    # AlertsByReason carries the cooldown actually enforced.
    LastAlert     = if ($sent -eq $true) { $now.ToString("o", $Invariant) } else { $state.LastAlert }
    AlertsByReason = $alertsByReason
    SeenFiles     = $newSeen
    FailureCount  = $totalFailures
})
