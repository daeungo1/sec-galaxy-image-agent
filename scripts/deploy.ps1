#requires -Version 7
<#
.SYNOPSIS
  Deploys the Galaxy Image incident response stack. Every option stays in DRY_RUN unless -LiveOption names one;
  that option then opens real Support tickets with the contact and classification in -SupportFile.
.EXAMPLE
  ./scripts/deploy.ps1 -Options 1,2,3 -IncludeDrills -NotifyEmail oncall@example.com
.EXAMPLE
  ./scripts/deploy.ps1 -Options 2 -LiveOption 2 -SupportFile ./support.local.json -TestNote 'Test of an automated pipeline. Please close.'
#>
param(
  [string]$ResourceGroup = 'rg-sec-galaxy-image',
  [string]$Location = 'eastus2',
  [ValidateSet(1, 2, 3)][int[]]$Options = @(2),
  [string]$ModelName = 'gpt-image-2.5-flare',
  [string]$ModelVersion = '2026-09-08',
  [string]$NotifyEmail = '',
  [string]$SreAgentName = 'sre-galaxy-image',
  [ValidateSet('', 'us', 'eu')][string]$BrokenProbe = '',
  [int]$SevBWindowSec = 900,
  [int]$Option3WindowSec = 900,
  [int]$DedupeMinutes = 60,
  [ValidateSet(0, 1, 2, 3)][int]$LiveOption = 0,
  [string]$SupportFile = '',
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
$support = @{}
if ($LiveOption -ne 0) {
  if ($LiveOption -notin $Options) { throw "-LiveOption $LiveOption is not in -Options." }
  if (-not $SupportFile) { throw '-LiveOption needs -SupportFile with serviceId, problemClassificationId and contact.' }
  $support = Get-Content $SupportFile -Raw | ConvertFrom-Json -AsHashtable
}

az group create -n $ResourceGroup -l $Location --tags workload=galaxy-image -o none

if (-not $SkipAgent) { & "$PSScriptRoot/deploy-sre-agent.ps1" -ResourceGroup $ResourceGroup -Location $Location -AgentName $SreAgentName }

$tags = az network list-service-tags -l $Location --query "values[?name=='ActionGroup'].properties.addressPrefixes | [0]" -o json | ConvertFrom-Json
$ranges = @($tags | Where-Object { $_ -notmatch ':' })
if (-not $ranges) { throw 'No ActionGroup service tag ranges returned.' }

$parameters = @{
  location          = @{ value = $Location }
  options           = @{ value = @($Options) }
  modelName         = @{ value = $ModelName }
  modelVersion      = @{ value = $ModelVersion }
  notifyEmail       = @{ value = $NotifyEmail }
  actionGroupRanges = @{ value = $ranges }
  sreAgentName      = @{ value = $SkipAgent ? '' : $SreAgentName }
  brokenProbe       = @{ value = $BrokenProbe }
  includeDrills     = @{ value = [bool]$IncludeDrills }
  probeEnabled      = @{ value = -not $DisableProbe }
  sevAWindowSec     = @{ value = @{ '1' = 600; '2' = 300; '3' = $Option3WindowSec } }
  sevBWindowSec     = @{ value = $SevBWindowSec }
  dedupeMinutes     = @{ value = $DedupeMinutes }
  extraOpenerNames  = @{ value = @($IncludeBaseline ? 'la-img-html-baseline' : @()) }
  dryRun            = @{ value = $true }
  liveOption        = @{ value = $LiveOption }
  testNote          = @{ value = $TestNote }
  support           = @{ value = $support }
}
$file = New-TemporaryFile
try {
  @{ '$schema' = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'; contentVersion = '1.0.0.0'; parameters = $parameters } |
    ConvertTo-Json -Depth 10 | Set-Content $file
  $verb = $WhatIf ? 'what-if' : 'create'
  $result = az deployment group $verb -g $ResourceGroup -n galaxy-image -f "$root/infra/main.bicep" -p "@$file" --query ($WhatIf ? '@' : 'properties.{state:provisioningState,accounts:outputs.accountNames.value,tickets:outputs.ticketPrincipals.value}') -o json
  $result
}
finally { Remove-Item $file }

if ($LiveOption -ne 0 -and -not $WhatIf) {
  # Support tickets live at subscription scope, so this one role cannot be granted from the resource group template.
  $principal = ($result | ConvertFrom-Json).tickets | Where-Object option -eq $LiveOption | Select-Object -ExpandProperty principalId
  $subscription = az account show --query id -o tsv
  az role assignment create --assignee-object-id $principal --assignee-principal-type ServicePrincipal --role 'Support Request Contributor' --scope "/subscriptions/$subscription" -o none
  Write-Host "Option $LiveOption opens real Support tickets."
}
