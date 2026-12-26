#requires -Version 7
<#
.SYNOPSIS
  Deploys the Galaxy Image incident response stack to one resource group.

.DESCRIPTION
  1. Creates or updates the Azure SRE Agent, its skill and response plan (deploy-sre-agent.ps1).
  2. Deploys infra/main.bicep: endpoints and probes, alert rules, Case Opener and Ticket workflows.
  3. With -LiveOption, grants that option's Ticket workflow Support Request Contributor on the subscription,
     so that it opens real Azure Support cases. Without it every option stays in DRY_RUN.
  Case reports go to Slack when the config sets slackChannel and -NotifyFile gives the bot token, and by e-mail when
  -NotifyFile lists emails (Office 365 Outlook connection, authorized once in the portal). DRY_RUN decisions are
  reported too, marked [DRY_RUN], so the team can compare them with real incidents before going live.

  Settings come from four places, later ones winning:
    defaults in infra/main.bicep  <  -AlertCriteriaFile  <  -ConfigFile (keys are main.bicep parameter names)
    <  parameters given here
  Alert criteria (Sev levels, thresholds, on-call signals) live in config/alert-criteria.json; the agent skill gets
  the same Sev table. Environment values (regions with existing account IDs, timers, on-call people, Slack channel)
  live in the config file: config/production.sample.json is the template, config/lab.json the lab.

.PARAMETER AlertCriteriaFile
  Alert criteria: sev, thresholds, useRateAlerts, rateThresholds, onCallSignals. Default config/alert-criteria.json.
.PARAMETER ConfigFile
  JSON object whose keys are main.bicep parameters, for example regions, onCall, slackChannel, sevBWindowSec.
.PARAMETER Options
  Response options to deploy. 1 was chosen; deploy only 1 in production.
.PARAMETER LiveOption
  The option that calls Azure Support. 0 keeps everything in DRY_RUN. Needs -SupportFile.
.PARAMETER SupportFile
  JSON with serviceId, problemClassificationId and contact (support.example.json). Never commit the real file.
.PARAMETER NotifyFile
  JSON with slackBotToken, webhooks and emails, all optional (notify.example.json). Never commit the real file.
.PARAMETER TestNote
  Marks real cases as tests: [TEST] in the title and this text first in the description. Leave empty in production.
.PARAMETER SevBWindowSec
  Seconds a Sev B or C signal waits for the SRE Agent verdict. Option 1 has opened the case already. Production 900.
.PARAMETER DedupeMinutes
  Minutes in which another signal of the same incident joins the open case and the agent verdict can adjust it.
  Production 60; keep it above the Sev B window.
.PARAMETER Thresholds
  One-off overrides of the criteria file thresholds, for example @{ throttled = 20; throttledCrit = 50 }.
.PARAMETER Capacity
  Lab: capacity of created deployments per region, for example @{ us = 2 }.
.PARAMETER IncludeDrills
  Lab: create drill and smoke alert rules. Never in production.
.PARAMETER WhatIf
  Show what would change without deploying.

.EXAMPLE
  # Production, DRY_RUN first: decisions are recorded in the Ticket run history, no case is opened
  ./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json

.EXAMPLE
  # Production, live
  ./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json -LiveOption 1 -SupportFile ./support.local.json

.EXAMPLE
  # Lab, as used for the 2026-12-14 tests (real cases marked [TEST])
  ./scripts/deploy.ps1 -ConfigFile ./config/lab.json -LiveOption 1 -SupportFile ./support.local.json -TestNote 'TEST ONLY: please close.' -IncludeDrills
#>
# CUSTOMIZE: resource group, region and agent name. Pass them on the command line or change the defaults in a fork.
param(
  [string]$ResourceGroup = 'rg-sec-galaxy-image',
  [string]$Location = 'eastus2',
  [string]$ConfigFile = '',
  [string]$AlertCriteriaFile = '',
  [ValidateSet(1, 2, 3)][int[]]$Options = @(1),
  [string]$ModelName = 'gpt-image-2.5-flare',
  [string]$ModelVersion = '2026-09-08',
  [string]$NotifyEmail = '',
  [string]$SreAgentName = 'sre-galaxy-image',
  [ValidateSet('', 'us', 'eu')][string]$BrokenProbe = '',
  [int]$SevBWindowSec = 900,
  [int]$Option3WindowSec = 900,
  [int]$DedupeMinutes = 60,
  [hashtable]$Capacity = @{},
  [hashtable]$Thresholds = @{},
  [ValidateSet(0, 1, 2, 3)][int]$LiveOption = 0,
  [string]$SupportFile = '',
  [string]$NotifyFile = '',
  [string]$TestNote = '',
  [switch]$IncludeDrills,
  [switch]$IncludeBaseline,
  [switch]$DisableProbe,
  [switch]$SkipAgent,
  [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path $PSScriptRoot

# --- Support contact -------------------------------------------------------------------------------------------
$support = @{}
if ($LiveOption -ne 0) {
  if ($LiveOption -notin $Options) { throw "-LiveOption $LiveOption is not in -Options." }
  if (-not $SupportFile) { throw '-LiveOption needs -SupportFile with serviceId, problemClassificationId and contact.' }
  $support = Get-Content $SupportFile -Raw | ConvertFrom-Json -AsHashtable
  # Sev A opens as 'critical', and the Support API rejects a critical ticket without a phone number.
  # Without it, the Ticket workflow files Sev A as moderate and says so in the title.
  if (-not $support.contact.phoneNumber) { Write-Warning "$SupportFile has no contact.phoneNumber: the Support API rejects 'critical' tickets without one, so Sev A will be filed as moderate." }
}

# --- Report channels -------------------------------------------------------------------------------------------
$notify = $NotifyFile ? (Get-Content $NotifyFile -Raw | ConvertFrom-Json -AsHashtable) : @{}

# --- Template parameters ---------------------------------------------------------------------------------------
# Each entry: main.bicep parameter = value from this script. 'from' names the script parameter it comes from, so that
# a value given on the command line wins over the config file, and a default does not.
$fromScript = [ordered]@{
  location           = @{ from = 'Location'; value = $Location }
  options            = @{ from = 'Options'; value = @($Options) }
  modelName          = @{ from = 'ModelName'; value = $ModelName }
  modelVersion       = @{ from = 'ModelVersion'; value = $ModelVersion }
  notifyEmail        = @{ from = 'NotifyEmail'; value = $NotifyEmail }
  sreAgentName       = @{ from = 'SkipAgent'; value = $SkipAgent ? '' : $SreAgentName }
  brokenProbe        = @{ from = 'BrokenProbe'; value = $BrokenProbe }
  includeDrills      = @{ from = 'IncludeDrills'; value = [bool]$IncludeDrills }
  probeEnabled       = @{ from = 'DisableProbe'; value = -not $DisableProbe }
  sevAWindowSec      = @{ from = 'Option3WindowSec'; value = @{ '1' = 600; '2' = 300; '3' = $Option3WindowSec } }
  sevBWindowSec      = @{ from = 'SevBWindowSec'; value = $SevBWindowSec }
  dedupeMinutes      = @{ from = 'DedupeMinutes'; value = $DedupeMinutes }
  capacityByRegion   = @{ from = 'Capacity'; value = $Capacity }
  extraOpenerNames   = @{ from = 'IncludeBaseline'; value = @($IncludeBaseline ? 'la-img-html-baseline' : @()) }
}
$config = $ConfigFile ? (Get-Content $ConfigFile -Raw | ConvertFrom-Json -AsHashtable) : @{}
$values = @{}
foreach ($name in $fromScript.Keys) { $values[$name] = $fromScript[$name].value }

# Alert criteria: one file for the alert rules, the Case Opener Sev rule and the agent skill.
. "$PSScriptRoot/alert-criteria.ps1"
$criteriaPath = $AlertCriteriaFile ? (Resolve-Path $AlertCriteriaFile).Path : "$root/config/alert-criteria.json"
$criteria = Read-AlertCriteria $criteriaPath
$fromCriteria = [ordered]@{ sevRules = 'sev'; thresholdOverrides = 'thresholds'; useRateAlerts = 'useRateAlerts'; rateThresholdOverrides = 'rateThresholds'; onCallSignals = 'onCallSignals' }
foreach ($name in $fromCriteria.Keys) { if ($criteria.ContainsKey($fromCriteria[$name])) { $values[$name] = $criteria[$fromCriteria[$name]] } }
Write-Host "Alert criteria $($criteria.criteriaVersion) from $criteriaPath"

foreach ($name in $config.Keys) {
  if ($name.StartsWith('_')) { continue } # comments in the config file
  if ($fromCriteria.Contains($name)) { Write-Warning "$ConfigFile sets $name, which overrides the alert criteria file. Keep alert criteria in one place." }
  $entry = $fromScript[$name]
  if (-not $entry -or -not $PSBoundParameters.ContainsKey($entry.from)) { $values[$name] = $config[$name] }
}
if ($Thresholds.Count) { # one-off overrides on the command line, on top of the criteria
  $merged = @{} + ($values.thresholdOverrides ?? @{})
  foreach ($k in $Thresholds.Keys) { $merged[$k] = $Thresholds[$k] }
  $values.thresholdOverrides = $merged
}
# Set here only: the live switch, the secret contact and the Action Group ranges.
$values.dryRun = $true
$values.liveOption = $LiveOption
$values.testNote = $TestNote
$values.support = $support
$values.notify = $notify
$onCall = $values.onCall ?? @{}
if (-not $values.notifyEmail -and -not ($onCall.emails -or $onCall.sms -or $onCall.voice)) {
  Write-Warning 'No on-call receivers (onCall in the config file, or -NotifyEmail): alerts reach the Case Opener but nobody is mailed.'
}
if ($values.slackChannel -and -not $notify.slackBotToken) { Write-Warning 'slackChannel is set but -NotifyFile has no slackBotToken: every Slack report will fail.' }
if ($notify.slackBotToken -and -not $values.slackChannel) { Write-Warning '-NotifyFile has slackBotToken but the config has no slackChannel: nothing is reported to Slack.' }
if ($values.slackChannel -and $values.slackChannel -cnotmatch '^[CG][A-Z0-9]{8,}$') { throw 'slackChannel must be a channel ID such as C0123456789, not a name.' }
if ($notify.slackBotToken -and -not $notify.slackApi -and $notify.slackBotToken -notmatch '^xoxb-[A-Za-z0-9-]{20,}$') { throw "$NotifyFile slackBotToken is not a bot token (xoxb-...). Check it with scripts/check-slack.ps1 (docs/slack-setup.md)." }
if ($notify.emails -and -not $values.ContainsKey('emailReports')) { $values.emailReports = $true } # recipients listed: create the mail connection

# The agent verdict (and, in options 2 and 3, a Sev B signal that waits out its window) must still find the open case
# of the same incident. With a shorter dedupe window a late verdict finds nothing to adjust, or a second case opens.
if ($values.dedupeMinutes * 60 -le $values.sevBWindowSec) {
  Write-Warning "dedupeMinutes $($values.dedupeMinutes) is not longer than sevBWindowSec $($values.sevBWindowSec): a late agent verdict may not adjust the open case."
}

# --- Deploy ----------------------------------------------------------------------------------------------------
# -WhatIf changes nothing: the resource group and the agent must already exist.
if (-not $WhatIf) {
  az group create -n $ResourceGroup -l $values.location --tags workload=galaxy-image -o none
  if ($SkipAgent) {
    Write-Warning 'No SRE Agent: cases still open at the rule Sev, but nobody re-checks them (no downgrade, no closure review). Option 1 needs the agent.'
  }
  if (-not $SkipAgent) {
    # The agent must read the customer's Foundry accounts and workspace, wherever they live.
    $accountScopes = @($values.regions | Where-Object { $_.accountId } | ForEach-Object { [string]$_.accountId })
    $workspaceScope = [string]($values.existingWorkspaceId ?? '')
    & "$PSScriptRoot/deploy-sre-agent.ps1" -ResourceGroup $ResourceGroup -Location $values.location -AgentName $SreAgentName -AdditionalScopes $accountScopes -WorkspaceScope $workspaceScope -AlertCriteriaFile $criteriaPath
  }
}

# Only Azure Monitor Action Groups may call the Case Opener: allow the IPv4 ranges of the ActionGroup service tag.
$tags = az network list-service-tags -l $values.location --query "values[?name=='ActionGroup'].properties.addressPrefixes | [0]" -o json | ConvertFrom-Json
$values.actionGroupRanges = @($tags | Where-Object { $_ -notmatch ':' })
if (-not $values.actionGroupRanges) { throw 'No ActionGroup service tag ranges returned.' }

$parameters = @{}
foreach ($name in $values.Keys) { $parameters[$name] = @{ value = $values[$name] } }
$file = New-TemporaryFile
try {
  @{ '$schema' = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'; contentVersion = '1.0.0.0'; parameters = $parameters } |
    ConvertTo-Json -Depth 10 | Set-Content $file
  $verb = $WhatIf ? 'what-if' : 'create'
  $result = az deployment group $verb -g $ResourceGroup -n galaxy-image -f "$root/infra/main.bicep" -p "@$file" --query ($WhatIf ? '@' : 'properties.{state:provisioningState,accounts:outputs.accountNames.value,tickets:outputs.ticketPrincipals.value}') -o json
  $result
}
finally { Remove-Item $file } # it holds the Support contact, the Slack token and the report addresses

# --- E-mail connection -----------------------------------------------------------------------------------------
# An Office 365 Outlook connection is created unauthorized. Someone with a mailbox authorizes it once; mails are then
# sent from that mailbox. Until then every e-mail report fails (self-check img-hb-la-img-notify).
if ($values.emailReports -and -not $WhatIf) {
  $mail = az resource show -g $ResourceGroup --resource-type Microsoft.Web/connections -n office365-img-notify --query 'properties.overallStatus' -o tsv
  if ($mail -ne 'Connected') {
    Write-Warning "E-mail reports need a one-time sign-in: Azure portal > $ResourceGroup > API connection office365-img-notify > Edit API connection > Authorize > Save."
  }
}

# --- Live option -----------------------------------------------------------------------------------------------
if ($LiveOption -ne 0 -and -not $WhatIf) {
  # Support tickets live at subscription scope, so this one role cannot be granted from the resource group template.
  $principal = ($result | ConvertFrom-Json).tickets | Where-Object option -eq $LiveOption | Select-Object -ExpandProperty principalId
  $subscription = az account show --query id -o tsv
  az role assignment create --assignee-object-id $principal --assignee-principal-type ServicePrincipal --role 'Support Request Contributor' --scope "/subscriptions/$subscription" -o none
  Write-Host "Option $LiveOption opens real Support tickets."
}
