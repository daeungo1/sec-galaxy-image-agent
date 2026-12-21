#requires -Version 7
<#
.SYNOPSIS
  Reads and checks config/alert-criteria.json, and writes its Sev table into the agent skill.

.DESCRIPTION
  The alert criteria (Sev levels, thresholds, on-call signals) live in one file. Three parts use them:
    - infra/main.bicep (alert rules and the Case Opener Sev rule), through deploy.ps1
    - the agent skill section 2 (sre-agent/skills/image-incident-triage/SKILL.md), through deploy-sre-agent.ps1
    - this script, which keeps the skill in the repository in step with the file
  deploy.ps1 and deploy-sre-agent.ps1 dot-source it for Read-AlertCriteria and Format-AlertCriteriaBlock.

.PARAMETER File
  Criteria file. Default: config/alert-criteria.json.
.PARAMETER Write
  Rewrite the criteria block of SKILL.md in the repository from the file. Run it after changing the criteria.
.PARAMETER Check
  Fail when the file is invalid or SKILL.md is out of step with it (CI).

.EXAMPLE
  ./scripts/alert-criteria.ps1 -Write
#>
param(
  [string]$File = '',
  [switch]$Write,
  [switch]$Check
)

$script:CriteriaGroups = @('probe', 'reach', 'platform', 'latency', 'latencyCrit', 'quota', 'quotaCrit')
$script:CriteriaSignals = @('probe', 'reach', '5xx', 'avr', 'dur', '429', '429crit', 'latency', 'latcrit', '5xxrate', '429rate', '429critrate')
$script:CriteriaThresholds = @('serverErrors', 'availabilityPercent', 'throttled', 'throttledCrit', 'probeSeconds', 'logP95Ms', 'logP95CritMs', 'slowRequests')
$script:CriteriaRates = @('minRequests', 'errorRatePercent', 'throttleRatePercent', 'throttleCritRatePercent', 'keepCountCrit')
$script:SkillPath = Join-Path (Split-Path $PSScriptRoot) 'sre-agent/skills/image-incident-triage/SKILL.md'
$script:BlockStart = '<!-- alert-criteria:start -->'
$script:BlockEnd = '<!-- alert-criteria:end -->'

function Read-AlertCriteria([string]$Path) {
  if (-not $Path) { $Path = Join-Path (Split-Path $PSScriptRoot) 'config/alert-criteria.json' }
  $c = Get-Content $Path -Raw | ConvertFrom-Json -AsHashtable
  $problems = [System.Collections.Generic.List[string]]::new()

  $sev = $c.sev
  if (-not $sev) { $problems.Add('"sev" is missing.') }
  else {
    $seen = @{}
    foreach ($level in 'A', 'B', 'C') {
      foreach ($g in @($sev[$level])) {
        if (-not $g) { continue }
        if ($g -notin $script:CriteriaGroups) { $problems.Add("sev.$level has unknown group '$g' (known: $($script:CriteriaGroups -join ', ')).") }
        if ($seen[$g]) { $problems.Add("group '$g' is in sev.$($seen[$g]) and sev.$level; put it in one level.") }
        $seen[$g] = $level
      }
    }
    if ($sev.twoSignalsMakeA -isnot [bool]) { $problems.Add('sev.twoSignalsMakeA must be true or false.') }
  }
  foreach ($k in @($c.thresholds.Keys)) { if ($k -notin $script:CriteriaThresholds) { $problems.Add("thresholds.$k is unknown (known: $($script:CriteriaThresholds -join ', ')).") } }
  foreach ($k in @($c.rateThresholds.Keys)) { if ($k -notin $script:CriteriaRates) { $problems.Add("rateThresholds.$k is unknown (known: $($script:CriteriaRates -join ', ')).") } }
  foreach ($s in @($c.onCallSignals)) { if ($s -and $s -notin $script:CriteriaSignals) { $problems.Add("onCallSignals has unknown signal '$s' (known: $($script:CriteriaSignals -join ', ')).") } }
  if ($problems.Count) { throw "Alert criteria $Path`n  $($problems -join "`n  ")" }

  $t = $c.thresholds ?? @{}
  if ($t.throttledCrit -le $t.throttled) { Write-Warning 'thresholds.throttledCrit is not above throttled: every Sev B 429 alert is also Sev A.' }
  if ($t.logP95CritMs -le $t.logP95Ms) { Write-Warning 'thresholds.logP95CritMs is not above logP95Ms: every Sev B latency alert is also Sev A.' }
  $c
}

# Markdown for SKILL.md section 2, from the criteria. Numbers missing from the file are the main.bicep defaults.
function Format-AlertCriteriaBlock([hashtable]$Criteria) {
  $t = @{ serverErrors = 0; availabilityPercent = 95; throttled = 5; throttledCrit = 10; probeSeconds = 60; logP95Ms = 10000; logP95CritMs = 15000; slowRequests = 2 }
  foreach ($k in @($Criteria.thresholds.Keys)) { $t[$k] = $Criteria.thresholds[$k] }
  $r = @{ minRequests = 20; errorRatePercent = 5; throttleRatePercent = 5; throttleCritRatePercent = 15; keepCountCrit = $true }
  foreach ($k in @($Criteria.rateThresholds.Keys)) { $r[$k] = $Criteria.rateThresholds[$k] }
  $sev = $Criteria.sev
  $list = { param($groups) (@($groups) | Where-Object { $_ } | ForEach-Object { "``$_``" }) -join ', ' }
  $two = @(@($sev.B) + @($sev.C) | Where-Object { $_ })
  $aRow = & $list $sev.A
  if ($sev.twoSignalsMakeA -and $two.Count -ge 2) {
    $aRow = ($aRow ? "$aRow, or " : '') + "two or more different groups among $(& $list $two) (``latencyCrit`` counts as latency, ``quotaCrit`` as quota)"
  }
  $rows = @(
    "| A | $($aRow ? $aRow : 'none') | critical |"
    "| B | $((& $list $sev.B) ? (& $list $sev.B) : 'none') | moderate |"
    "| C | $((& $list $sev.C) ? (& $list $sev.C) : 'none') | minimal |"
  )
  $unused = @($script:CriteriaGroups | Where-Object { $_ -notin @(@($sev.A) + @($sev.B) + @($sev.C)) })
  $lines = @(
    $script:BlockStart
    "<!-- Written by scripts/alert-criteria.ps1 from config/alert-criteria.json (criteria $($Criteria.criteriaVersion)). Edit that file, not this block. -->"
    ''
    '| Sev | Evidence groups (section 1) | Case |'
    '|---|---|---|'
    $rows
    ''
  )
  if ($unused.Count) { $lines += "Groups that open no case: $(& $list $unused). Alerts of these groups are not evidence for a Sev."; $lines += '' }
  $lines += "Limits behind the rules, per 5 minutes: 429 above $($t.throttled) (quota) and above $($t.throttledCrit) (quotaCrit); server-side p95 of HTTP 200 above $($t.logP95Ms) ms (latency) and above $($t.logP95CritMs) ms (latencyCrit), each with at least $($t.slowRequests) requests over the limit; 5xx above $($t.serverErrors) or availability below $($t.availabilityPercent)% (platform); average probe duration above $($t.probeSeconds) s (latency)."
  $lines += "With rate rules (``*rate`` names, ``useRateAlerts`` $(([bool]$Criteria.useRateAlerts).ToString().ToLower())): 5xx share above $($r.errorRatePercent)% (platform), 429 share above $($r.throttleRatePercent)% (quota) and above $($r.throttleCritRatePercent)% (quotaCrit), each with at least $($r.minRequests) requests. The rule description states the exact limit."
  $lines += $script:BlockEnd
  ($lines -join "`n")
}

# SKILL.md text with its criteria block replaced.
function Update-SkillCriteria([string]$Text, [hashtable]$Criteria) {
  $pattern = "(?s)$([regex]::Escape($script:BlockStart)).*?$([regex]::Escape($script:BlockEnd))"
  if ($Text -notmatch $pattern) { throw "SKILL.md has no $($script:BlockStart) ... $($script:BlockEnd) block." }
  $block = Format-AlertCriteriaBlock $Criteria
  [regex]::Replace($Text, $pattern, { param($m) $block })
}

# Run directly (not dot-sourced): -Write or -Check.
if ($MyInvocation.InvocationName -ne '.') {
  $ErrorActionPreference = 'Stop'
  $criteria = Read-AlertCriteria $File
  $text = (Get-Content $script:SkillPath -Raw) -replace "`r`n", "`n"
  $updated = Update-SkillCriteria $text $criteria
  if ($Write) {
    if ($updated -ne $text) { Set-Content $script:SkillPath $updated -Encoding utf8NoBOM -NoNewline; Write-Host 'SKILL.md criteria block updated.' }
    else { Write-Host 'SKILL.md already matches the criteria.' }
  }
  elseif ($updated -ne $text) {
    Write-Error 'SKILL.md is out of step with the alert criteria: run ./scripts/alert-criteria.ps1 -Write'
    exit 1
  }
  else { Write-Host "Alert criteria $($criteria.criteriaVersion) valid; SKILL.md matches." }
}
