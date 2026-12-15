#requires -Version 7
<#
.SYNOPSIS
  Deploys the Galaxy Image incident response stack to one resource group.

.DESCRIPTION
  1. Creates or updates the Azure SRE Agent, its skill and response plan (deploy-sre-agent.ps1).
  2. Deploys infra/main.bicep: endpoints and probes, alert rules, Case Opener and Ticket workflows.
  3. With -LiveOption, grants that option's Ticket workflow Support Request Contributor on the subscription,
     so that it opens real Azure Support cases. Without it every option stays in DRY_RUN.

  Settings come from three places, later ones winning:
    defaults in infra/main.bicep  <  -ConfigFile (JSON, keys are main.bicep parameter names)  <  parameters given here
  Keep customer-specific values (regions with existing account IDs, thresholds, timers) in a config file:
  config/production.sample.json is the template, config/lab.json the lab used for the tests.

.PARAMETER ConfigFile
  JSON object whose keys are main.bicep parameters, for example regions, thresholdOverrides, sevBWindowSec.
.PARAMETER Options
  Response options to deploy. 1 was chosen; deploy only 1 in production.
.PARAMETER LiveOption
  The option that calls Azure Support. 0 keeps everything in DRY_RUN. Needs -SupportFile.
.PARAMETER SupportFile
  JSON with serviceId, problemClassificationId and contact (support.example.json). Never commit the real file.
.PARAMETER TestNote
  Marks real cases as tests: [TEST] in the title and this text first in the description. Leave empty in production.
.PARAMETER SevBWindowSec
  Seconds a Sev B or C signal waits for the SRE Agent verdict. Option 1 has opened the case already. Production 900.
.PARAMETER DedupeMinutes
  Minutes in which another signal of the same incident joins the open case and the agent verdict can adjust it.
  Production 60; keep it above the Sev B window.
.PARAMETER Thresholds
  Overrides of the Sev thresholds, for example @{ throttled = 20; throttledCrit = 50 }.
.PARAMETER Capacity
  Lab: capacity of created deployments per region, for example @{ us = 2 }.
.PARAMETER IncludeDrills
  Lab: create drill and smoke alert rules. Never in production.
.PARAMETER WhatIf
  Show what would change without deploying.

.EXAMPLE
  # Production, DRY_RUN first: decisions are recorded in the Ticket run history, no case is opened
  ./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -NotifyEmail oncall@example.com

.EXAMPLE
  # Production, live
  ./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -LiveOption 1 -SupportFile ./support.local.json -NotifyEmail oncall@example.com

.EXAMPLE
  # Lab, as used for the 2026-12-13 tests (real cases marked [TEST])
  ./scripts/deploy.ps1 -ConfigFile ./config/lab.json -LiveOption 1 -SupportFile ./support.local.json -TestNote 'TEST ONLY: please close.' -IncludeDrills -DisableProbe
#>
param(
  [string]$ResourceGroup = 'rg-sec-galaxy-image',
  [string]$Location = 'eastus2',
  [string]$SecondaryLocation = '',
  [string]$ConfigFile = '',
  [ValidateSet(1, 2, 3)][int[]]$Options = @(1),
  [string]$ModelName = 'gpt-image-2.5-flare',
  [string]$ModelVersion = '2026-09-08',
  [string]$ProbeDeploymentName = '',
  [string]$NotifyEmail = '',
  [string]$SreAgentName = 'sre-galaxy-image',
  [ValidateSet('', 'us', 'eu')][string]$BrokenProbe = '',
  [int]$SevBWindowSec = 900,
  [int]$Option3WindowSec = 900,
  [int]$DedupeMinutes = 60,
  [hashtable]$Capacity = @{},
  [hashtable]$Thresholds = @{},
  [hashtable]$RateThresholds = @{},
  [ValidateSet(0, 1, 2, 3)][int]$LiveOption = 0,
  [string]$SupportFile = '',
  [string]$TestNote = '',
  [switch]$UseRateAlerts,
  [switch]$EnableLogArchive,
  [int]$LogArchiveRetentionDays = 365,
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

# --- Template parameters ---------------------------------------------------------------------------------------
# Each entry: main.bicep parameter = value from this script. 'from' names the script parameter it comes from, so that
# a value given on the command line wins over the config file, and a default does not.
$fromScript = [ordered]@{
  location               = @{ from = 'Location'; value = $Location }
  secondaryLocation      = @{ from = 'SecondaryLocation'; value = $SecondaryLocation }
  options                = @{ from = 'Options'; value = @($Options) }
  modelName              = @{ from = 'ModelName'; value = $ModelName }
  modelVersion           = @{ from = 'ModelVersion'; value = $ModelVersion }
  probeDeploymentName    = @{ from = 'ProbeDeploymentName'; value = $ProbeDeploymentName }
  notifyEmail            = @{ from = 'NotifyEmail'; value = $NotifyEmail }
  sreAgentName           = @{ from = 'SkipAgent'; value = $SkipAgent ? '' : $SreAgentName }
  brokenProbe            = @{ from = 'BrokenProbe'; value = $BrokenProbe }
  includeDrills          = @{ from = 'IncludeDrills'; value = [bool]$IncludeDrills }
  probeEnabled           = @{ from = 'DisableProbe'; value = -not $DisableProbe }
  sevAWindowSec          = @{ from = 'Option3WindowSec'; value = @{ '1' = 600; '2' = 300; '3' = $Option3WindowSec } }
  sevBWindowSec          = @{ from = 'SevBWindowSec'; value = $SevBWindowSec }
  dedupeMinutes          = @{ from = 'DedupeMinutes'; value = $DedupeMinutes }
  capacityByRegion       = @{ from = 'Capacity'; value = $Capacity }
  thresholdOverrides     = @{ from = 'Thresholds'; value = $Thresholds }
  useRateAlerts          = @{ from = 'UseRateAlerts'; value = [bool]$UseRateAlerts }
  rateThresholdOverrides = @{ from = 'RateThresholds'; value = $RateThresholds }
  enableLogArchive       = @{ from = 'EnableLogArchive'; value = [bool]$EnableLogArchive }
  logArchiveRetentionDays = @{ from = 'LogArchiveRetentionDays'; value = $LogArchiveRetentionDays }
  extraOpenerNames       = @{ from = 'IncludeBaseline'; value = @($IncludeBaseline ? 'la-img-html-baseline' : @()) }
}
$config = $ConfigFile ? (Get-Content $ConfigFile -Raw | ConvertFrom-Json -AsHashtable) : @{}
$values = @{}
foreach ($name in $fromScript.Keys) { $values[$name] = $fromScript[$name].value }
foreach ($name in $config.Keys) {
  if ($name.StartsWith('_')) { continue } # comments in the config file
  $entry = $fromScript[$name]
  if (-not $entry -or -not $PSBoundParameters.ContainsKey($entry.from)) { $values[$name] = $config[$name] }
}
# Set here only: the live switch, the secret contact and the Action Group ranges.
$values.dryRun = $true
$values.liveOption = $LiveOption
$values.testNote = $TestNote
$values.support = $support

# The agent verdict (and, in options 2 and 3, a Sev B signal that waits out its window) must still find the open case
# of the same incident. With a shorter dedupe window a late verdict finds nothing to adjust, or a second case opens.
if ($values.dedupeMinutes * 60 -le $values.sevBWindowSec) {
  Write-Warning "dedupeMinutes $($values.dedupeMinutes) is not longer than sevBWindowSec $($values.sevBWindowSec): a late agent verdict may not adjust the open case."
}

# --- Deploy ----------------------------------------------------------------------------------------------------
# -WhatIf changes nothing: the resource group and the agent must already exist.
if (-not $WhatIf) {
  az group create -n $ResourceGroup -l $values.location --tags workload=galaxy-image -o none
  if (-not $SkipAgent) {
    $extraScopes = @()
    if ($values.ContainsKey('regions') -and $values.regions) {
      foreach ($regionEntry in $values.regions) {
        if ($regionEntry.accountId) { $extraScopes += [string]$regionEntry.accountId }
      }
    }
    $workspaceScope = $values.ContainsKey('existingWorkspaceId') ? [string]$values.existingWorkspaceId : ''
    & "$PSScriptRoot/deploy-sre-agent.ps1" -ResourceGroup $ResourceGroup -Location $values.location -AgentName $SreAgentName -AdditionalScopes $extraScopes -WorkspaceScope $workspaceScope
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
  $result = az deployment group $verb -g $ResourceGroup -n galaxy-image -f "$root/infra/main.bicep" -p "@$file" --query ($WhatIf ? '@' : 'properties.{state:provisioningState,accounts:outputs.accountNames.value,tickets:outputs.ticketPrincipals.value,drTickets:outputs.drTicketPrincipals.value,logArchiveStorage:outputs.logArchiveStorageAccount.value}') -o json
  $result
}
finally { Remove-Item $file } # it holds the Support contact

# --- Live option -----------------------------------------------------------------------------------------------
if ($LiveOption -ne 0 -and -not $WhatIf) {
  # Support tickets live at subscription scope, so this one role cannot be granted from the resource group template.
  # Grants the role to both primary and optional Active-Active DR ticket workflows for the live option.
  $parsed = $result | ConvertFrom-Json
  $allTickets = @($parsed.tickets) + @($parsed.drTickets)
  $liveTickets = @($allTickets | Where-Object { $_.option -eq $LiveOption -and $_.principalId })
  $subscription = az account show --query id -o tsv
  foreach ($ticket in $liveTickets) {
    az role assignment create --assignee-object-id $ticket.principalId --assignee-principal-type ServicePrincipal --role 'Support Request Contributor' --scope "/subscriptions/$subscription" -o none
  }
  Write-Host "Option $LiveOption opens real Support tickets ($($liveTickets.Count) ticket workflow(s) authorized)."
}
