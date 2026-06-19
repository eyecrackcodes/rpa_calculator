<#
  rpa-report.ps1
  --------------------------------------------------------------------------
  Triggers the Apify actor "eyecrackcodes/dsb-rpa-scraper" for either TODAY
  or WEEK-TO-DATE, waits for it to finish, reads the per-agent results,
  builds a Slack Block Kit "RPA Min" leaderboard, and posts it to a Slack
  Incoming Webhook.

  RPA Min (per agent) = ICD queue minutes + CRM total dials + CRM talk
                        minutes + Dialpad talk minutes.
  (Each dial counts as 1 minute -- this is intentional, not a bug.)
  The actor already computes this as the field `rpa_minutes`; this script
  just sums it across the requested date range and presents it.

  Usage (normally launched by the .bat files):
      powershell -ExecutionPolicy Bypass -File rpa-report.ps1 -Mode today
      powershell -ExecutionPolicy Bypass -File rpa-report.ps1 -Mode week
#>

param(
  [ValidateSet('today', 'week')]
  [string]$Mode = 'today'
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# --------------------------------------------------------------------------
# 0. Helpers
# --------------------------------------------------------------------------

# Escape a string so it is safe to embed inside a JSON string literal.
function ConvertTo-JsonString([string]$s) {
  if ($null -eq $s) { return '' }
  $s = $s -replace '\\', '\\'
  $s = $s -replace '"', '\"'
  $s = $s -replace "`r", ''
  $s = $s -replace "`n", '\n'
  $s = $s -replace "`t", '\t'
  return $s
}

# Build a guaranteed-valid JSON array of strings (PowerShell 5.1 collapses
# single-element arrays when using ConvertTo-Json, so we build it by hand).
function ConvertTo-JsonStringArray($items) {
  $parts = @()
  foreach ($i in @($items)) { $parts += ('"' + (ConvertTo-JsonString $i) + '"') }
  return '[' + ($parts -join ',') + ']'
}

function Write-Step([string]$msg) {
  Write-Host ""
  Write-Host (">> " + $msg) -ForegroundColor Cyan
}

# --------------------------------------------------------------------------
# 1. Load config
# --------------------------------------------------------------------------
$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$configPath = Join-Path $ScriptDir 'config.json'

if (-not (Test-Path $configPath)) {
  throw "config.json not found next to this script ($configPath)."
}

$config          = Get-Content $configPath -Raw | ConvertFrom-Json
$apifyToken      = $config.apifyToken
$slackWebhookUrl = $config.slackWebhookUrl
$tzId            = if ($config.timezone) { $config.timezone } else { 'Central Standard Time' }

if ([string]::IsNullOrWhiteSpace($apifyToken) -or $apifyToken -like '*PASTE*') {
  throw "apifyToken is missing in config.json."
}
if ([string]::IsNullOrWhiteSpace($slackWebhookUrl) -or $slackWebhookUrl -like '*PASTE*') {
  throw "slackWebhookUrl is missing in config.json. Paste your Slack Incoming Webhook URL there (see README)."
}

$ActorId = 'eyecrackcodes~dsb-rpa-scraper'
$ApiBase = 'https://api.apify.com/v2'

# --------------------------------------------------------------------------
# 2. Work out which date(s) to scrape (in the configured timezone)
# --------------------------------------------------------------------------
try   { $tz = [System.TimeZoneInfo]::FindSystemTimeZoneById($tzId) }
catch { $tz = [System.TimeZoneInfo]::Local }

$nowLocal = [System.TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz)
$today    = $nowLocal.Date

$dates = @()
if ($Mode -eq 'today') {
  $dates = @($today.ToString('yyyy-MM-dd'))
  $rangeLabel = $today.ToString('ddd, MMM d')
}
else {
  # Week-to-date, week starts Monday.
  $dow            = [int]$today.DayOfWeek          # Sunday = 0 ... Saturday = 6
  $daysSinceMonday = ($dow + 6) % 7                # Monday -> 0
  $monday         = $today.AddDays(-$daysSinceMonday)
  $d = $monday
  while ($d -le $today) { $dates += $d.ToString('yyyy-MM-dd'); $d = $d.AddDays(1) }
  $rangeLabel = $monday.ToString('MMM d') + ' -> ' + $today.ToString('MMM d')
}

Write-Step ("Mode: $Mode  |  Dates: " + ($dates -join ', '))
if ($Mode -eq 'week' -and $dates.Count -gt 1) {
  Write-Host ("   Heads-up: each day takes ~4 min to scrape, so this run may take ~" + (4 * $dates.Count) + " minutes.") -ForegroundColor Yellow
}

# --------------------------------------------------------------------------
# 3. Reuse the last run's input (encrypted creds) and swap in our dates
# --------------------------------------------------------------------------
Write-Step "Reading last run's saved input from Apify..."
$lastRun = Invoke-RestMethod -Uri "$ApiBase/acts/$ActorId/runs/last?token=$apifyToken"
$kvId    = $lastRun.data.defaultKeyValueStoreId
if (-not $kvId) { throw "Could not find a previous run to reuse credentials from." }

$runInput = Invoke-RestMethod -Uri "$ApiBase/key-value-stores/$kvId/records/INPUT?token=$apifyToken"

# Rebuild the payload by hand so the credentials stay exactly as stored
# (encrypted) and the dates array is always valid JSON.
$payload =
  '{' +
  '"apiKey":"'   + (ConvertTo-JsonString $runInput.apiKey)   + '",' +
  '"username":"' + (ConvertTo-JsonString $runInput.username) + '",' +
  '"password":"' + (ConvertTo-JsonString $runInput.password) + '",' +
  '"timezone":"' + (ConvertTo-JsonString $(if ($runInput.timezone) { $runInput.timezone } else { 'America/Chicago' })) + '",' +
  '"backfillDates":' + (ConvertTo-JsonStringArray $dates) +
  '}'

# --------------------------------------------------------------------------
# 4. Start the actor run
# --------------------------------------------------------------------------
Write-Step "Starting the scraper run..."
$startBytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
$run = Invoke-RestMethod -Method Post -Uri "$ApiBase/acts/$ActorId/runs?token=$apifyToken" `
        -ContentType 'application/json; charset=utf-8' -Body $startBytes
$runId     = $run.data.id
$datasetId = $run.data.defaultDatasetId
Write-Host "   Run started: $runId"

# --------------------------------------------------------------------------
# 5. Poll until the run finishes
# --------------------------------------------------------------------------
Write-Step "Waiting for the run to finish (this is the slow part)..."
$status      = 'READY'
$maxMinutes  = 45
$deadline    = (Get-Date).AddMinutes($maxMinutes)
$pollErrors  = 0
while ($status -eq 'READY' -or $status -eq 'RUNNING') {
  Start-Sleep -Seconds 10
  try {
    $st         = Invoke-RestMethod -Uri "$ApiBase/acts/$ActorId/runs/$runId`?token=$apifyToken"
    $status     = $st.data.status
    $pollErrors = 0
    Write-Host ("   " + (Get-Date -Format 'HH:mm:ss') + "  status: $status")
  }
  catch {
    # Transient (e.g. the run isn't queryable for a second right after it starts) -- retry.
    $pollErrors++
    Write-Host ("   " + (Get-Date -Format 'HH:mm:ss') + "  (status check retrying, attempt $pollErrors)") -ForegroundColor DarkYellow
    if ($pollErrors -ge 12) { throw "Could not read run status after $pollErrors attempts: $($_.Exception.Message)" }
  }
  if ((Get-Date) -gt $deadline) { throw "Timed out after $maxMinutes minutes waiting for the run." }
}
if ($status -ne 'SUCCEEDED') {
  throw "Run finished with status '$status'. Check the run in the Apify console: https://console.apify.com/actors/runs/$runId"
}

# --------------------------------------------------------------------------
# 6. Read the dataset and aggregate per agent (summed across the date range)
# --------------------------------------------------------------------------
Write-Step "Reading results..."
$items = Invoke-RestMethod -Uri "$ApiBase/datasets/$datasetId/items?token=$apifyToken&clean=true"

$agents = @{}
foreach ($r in @($items)) {
  $name = [string]$r.agent_name
  if ([string]::IsNullOrWhiteSpace($name)) { continue }
  if (-not $agents.ContainsKey($name)) {
    $agents[$name] = [ordered]@{ name = $name; queue = 0.0; dials = 0.0; crmTalk = 0.0; dpTalk = 0.0; rpa = 0.0; deducted = 0.0 }
  }
  $a = $agents[$name]
  $a.queue   += [double]$r.icd_queue_time_minutes
  $a.dials   += [double]$r.crm_total_dials
  $a.crmTalk += [double]$r.crm_talk_minutes
  $a.dpTalk  += [double]$r.dialpad_talk_minutes
  $a.rpa     += [double]$r.rpa_minutes
}

# Scrape-health flags from the actor (crm_ok / icd_ok). Missing field = treat as OK
# (backward compatible). Used to warn instead of silently posting understated numbers.
$crmFailed = @($items | Where-Object { $_.crm_ok -eq $false }).Count -gt 0
$icdFailed = @($items | Where-Object { $_.icd_ok -eq $false }).Count -gt 0

# --------------------------------------------------------------------------
# 6b. Dial-quality adjustment (anti-gaming). The first $dqGrace dials always count
#     in full (a normal day of unanswered calls is fine). Dials BEYOND the grace are
#     credited in proportion to CRM talk: at >= $dqT talk-min/dial -> full credit,
#     0 talk -> no credit on the excess. Talk & queue time are never touched.
# --------------------------------------------------------------------------
$dqEnabled = $true
$dqT       = 0.33
$dqGrace   = 50.0
if ($config.dialQualityCheck) {
  if ($null -ne $config.dialQualityCheck.enabled) { $dqEnabled = [bool]$config.dialQualityCheck.enabled }
  if ($config.dialQualityCheck.minTalkPerDial)    { $dqT       = [double]$config.dialQualityCheck.minTalkPerDial }
  if ($null -ne $config.dialQualityCheck.graceDials) { $dqGrace = [double]$config.dialQualityCheck.graceDials }
}
foreach ($a in $agents.Values) {
  if ($dqEnabled -and $dqT -gt 0 -and $a.dials -gt $dqGrace) {
    $talkPerDial = $a.crmTalk / $a.dials
    $factor      = [Math]::Min(1.0, $talkPerDial / $dqT)
    $excess      = $a.dials - $dqGrace
    $a.deducted  = $excess * (1.0 - $factor)   # only the un-talk-backed dials beyond grace
    $a.rpa       = $a.rpa - $a.deducted
  }
}

$sorted = @($agents.Values | Sort-Object { [double]$_.rpa } -Descending)

# Team totals
$teamRpa = 0.0; $teamQ = 0.0; $teamD = 0.0; $teamC = 0.0; $teamP = 0.0
foreach ($a in $sorted) {
  $teamRpa += $a.rpa; $teamQ += $a.queue; $teamD += $a.dials; $teamC += $a.crmTalk; $teamP += $a.dpTalk
}

# --------------------------------------------------------------------------
# 7. Build the Slack Block Kit message
# --------------------------------------------------------------------------
Write-Step "Formatting Slack message..."

$titlePrefix = if ($Mode -eq 'today') { 'RPA Min - Today' } else { 'RPA Min - Week-to-Date' }
$headerText  = ":bar_chart: $titlePrefix - $rangeLabel"

# Number formatter (thousands separators, no decimals)
function N([double]$v) { return [math]::Round($v).ToString('N0') }

$footerText = ""
if ($sorted.Count -eq 0) {
  $summaryText = "*No agent activity found for this period yet.*"
  $tableChunks = @()
  $topText     = ""
}
else {
  # Team summary line intentionally omitted.
  $summaryText = ""

  # Top 3 callout with medals (in hours)
  $medals = @(':first_place_medal:', ':second_place_medal:', ':third_place_medal:')
  $topLines = @()
  for ($i = 0; $i -lt [Math]::Min(3, $sorted.Count); $i++) {
    $hrs = '{0:N1}' -f ($sorted[$i].rpa / 60)
    $topLines += ($medals[$i] + " *" + $sorted[$i].name + "* - " + $hrs + " hrs")
  }
  $topText = $topLines -join "`n"

  # Aligned monospace leaderboard table. When the dial-quality rule is ON, an "Adj" column
  # shows dial-minutes deducted (anti-gaming) - blank where no adjustment applies.
  if ($dqEnabled) {
    $fmt  = '{0,-2} {1,-18} {2,6} {3,7} {4,6} {5,6} {6,5} {7,6}'
    $head = ($fmt -f '#', 'Agent', 'Queue', 'Dialpad', 'Calls', 'Talk', 'Adj', 'Hours')
  } else {
    $fmt  = '{0,-2} {1,-18} {2,6} {3,7} {4,6} {5,6} {6,6}'
    $head = ($fmt -f '#', 'Agent', 'Queue', 'Dialpad', 'Calls', 'Talk', 'Hours')
  }
  $rule   = '-' * $head.Length
  $rows   = @($head, $rule)
  $rank   = 0
  foreach ($a in $sorted) {
    $rank++
    $nm = $a.name
    if ($nm.Length -gt 18) { $nm = $nm.Substring(0, 18) }
    $hrs = '{0:N1}' -f ($a.rpa / 60)
    if ($dqEnabled) {
      $adj = if ([math]::Round($a.deducted) -ge 1) { '-' + [math]::Round($a.deducted) } else { '' }
      $rows += ($fmt -f $rank, $nm,
                  [math]::Round($a.queue), [math]::Round($a.dpTalk), [math]::Round($a.dials),
                  [math]::Round($a.crmTalk), $adj, $hrs)
    } else {
      $rows += ($fmt -f $rank, $nm,
                  [math]::Round($a.queue), [math]::Round($a.dpTalk), [math]::Round($a.dials),
                  [math]::Round($a.crmTalk), $hrs)
    }
  }

  # Chunk rows so no single Slack section exceeds ~2800 chars
  $tableChunks = @()
  $buf = @($rows[0], $rows[1])   # repeat header+rule in each chunk
  $bufLen = ($buf -join "`n").Length
  for ($i = 2; $i -lt $rows.Count; $i++) {
    if (($bufLen + $rows[$i].Length + 1) -gt 2600) {
      $tableChunks += ('```' + "`n" + ($buf -join "`n") + "`n" + '```')
      $buf = @($rows[0], $rows[1])
      $bufLen = ($buf -join "`n").Length
    }
    $buf += $rows[$i]
    $bufLen += $rows[$i].Length + 1
  }
  if ($buf.Count -gt 2) { $tableChunks += ('```' + "`n" + ($buf -join "`n") + "`n" + '```') }

  # Transparency footer: list agents whose dials were discounted for low talk/dial.
  if ($dqEnabled) {
    $flagged = @($sorted | Where-Object { [math]::Round($_.deducted) -ge 1 } | Sort-Object { [double]$_.deducted } -Descending)
    if ($flagged.Count -gt 0) {
      $fLines = $flagged | ForEach-Object {
        $tpd = '{0:N2}' -f ($_.crmTalk / [Math]::Max(1, $_.dials))
        "  - *" + $_.name + "*  -" + ([math]::Round($_.deducted)) + " dial-min  (talk/dial " + $tpd + ")"
      }
      $footerText = ":warning: *Dial-quality adjustment* - first " + ([math]::Round($dqGrace)) +
                    " dials always count; dials beyond that need talk behind them (>= " +
                    ([math]::Round($dqT * 60)) + " sec/dial):`n" + ($fLines -join "`n")
    }
  }
}

# Assemble blocks as raw JSON (controlled escaping keeps emoji + alignment intact)
$blocks = @()
$blocks += ('{"type":"header","text":{"type":"plain_text","text":"' + (ConvertTo-JsonString $headerText) + '","emoji":true}}')
# Scrape-failure banner (prominent, right under the header) so understated numbers are never
# mistaken for real ones. Daily totals re-scrape, so the next good run recovers the data.
if ($crmFailed -or $icdFailed) {
  $w = @()
  if ($crmFailed) { $w += "*CRM data did not load this run* - Calls & CRM talk are understated." }
  if ($icdFailed) { $w += "*ICD data did not load this run* - queue time is understated." }
  $warnText = ":rotating_light: " + ($w -join "  ") + "  The next scheduled run will recover it."
  $blocks += ('{"type":"section","text":{"type":"mrkdwn","text":"' + (ConvertTo-JsonString $warnText) + '"}}')
}
if ($summaryText -ne '') {
  $blocks += ('{"type":"section","text":{"type":"mrkdwn","text":"' + (ConvertTo-JsonString $summaryText) + '"}}')
}
if ($topText -ne '') {
  $blocks += ('{"type":"section","text":{"type":"mrkdwn","text":"' + (ConvertTo-JsonString $topText) + '"}}')
}
$blocks += '{"type":"divider"}'
foreach ($chunk in $tableChunks) {
  $blocks += ('{"type":"section","text":{"type":"mrkdwn","text":"' + (ConvertTo-JsonString $chunk) + '"}}')
}
if ($footerText -ne '') {
  $blocks += '{"type":"divider"}'
  $blocks += ('{"type":"context","elements":[{"type":"mrkdwn","text":"' + (ConvertTo-JsonString $footerText) + '"}]}')
}

$fallback = "$titlePrefix - $rangeLabel - Team RPA Min " + (N $teamRpa)
$slackBody = '{"text":"' + (ConvertTo-JsonString $fallback) + '","blocks":[' + ($blocks -join ',') + ']}'

# --------------------------------------------------------------------------
# 8. Post to Slack
# --------------------------------------------------------------------------
Write-Step "Posting to Slack..."
$slackBytes = [System.Text.Encoding]::UTF8.GetBytes($slackBody)
$null = Invoke-RestMethod -Method Post -Uri $slackWebhookUrl `
          -ContentType 'application/json; charset=utf-8' -Body $slackBytes

Write-Host ""
Write-Host ("DONE. Posted RPA Min for " + $rangeLabel + " (Team total: " + (N $teamRpa) + " min, " + $sorted.Count + " agents).") -ForegroundColor Green
