#requires -Version 7
<#
.SYNOPSIS
  Creates the read-only SRE Agent, its skill, custom agent and response plans. Safe to re-run.
#>
param(
  [string]$ResourceGroup = 'rg-sec-galaxy-image',
  [string]$Location = 'eastus2',
  [string]$AgentName = 'sre-galaxy-image'
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path $PSScriptRoot
$scope = az group show -n $ResourceGroup --query id -o tsv
$common = @('-g', $ResourceGroup, '--agent-name', $AgentName)

$exists = az resource list -g $ResourceGroup --resource-type Microsoft.App/agents --query "[?name=='$AgentName'] | length(@)" -o tsv
if ($exists -eq '0') {
  az sre agent create -g $ResourceGroup -n $AgentName -l $Location --system-assigned true `
    --action-configuration '{identity:system,mode:Review,access-level:Low}' `
    --default-model '{provider:MicrosoftFoundry,name:gpt-5.4}' --grant-access-to-me admin -o none
}
az sre managed-resource grant @common --identity system --scope $scope --roles Reader 'Monitoring Reader' 'Log Analytics Reader' -o none
az sre agent update -g $ResourceGroup -n $AgentName `
  --knowledge-graph-configuration "{identity:system,managed-resources:[$scope]}" `
  --incident-management-configuration '{type:AzMonitor,connection-name:azmonitor}' -o none

az sre skill create @common --file-path "$root/sre-agent/skills/image-incident-triage/SKILL.md" --tools RunAzCliReadCommands --overwrite true -o none
az sre subagent create @common -n image-incident-commander --value "@$root/sre-agent/agents/image-incident-commander.json" --overwrite true -o none

# Merging is off: Case Opener matches each verdict to one alert instance.
az sre response-plan create @common -n img-case-signals --platform AzMonitor --subagent image-incident-commander `
  --title-contains img- --title-not-contains img-hb img-429 --priority Sev0 Sev1 --mode review `
  --merge-enabled false --max-investigation-attempts 1 --overwrite true -o none
Write-Host "SRE Agent $AgentName ready"
