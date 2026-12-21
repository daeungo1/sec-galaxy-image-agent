#requires -Version 7
<#
.SYNOPSIS
  Creates or updates the Azure SRE Agent that investigates Galaxy Image alerts. Safe to re-run.

.DESCRIPTION
  - Agent in Review mode with Low access: it reads, it never changes resources or alert state.
  - Reader, Monitoring Reader and Log Analytics Reader on this resource group; Reader and Monitoring Reader on each
    -AdditionalScopes entry (existing Foundry accounts) and Log Analytics Reader on -WorkspaceScope.
  - Skill sre-agent/skills/image-incident-triage and subagent image-incident-commander, whose instructions come from
    sre-agent/agents/INSTRUCTIONS.md (settings in image-incident-commander.json). The agent is a required part of
    option 1: it re-checks every case Sev, set by the rules or by a person, against the same Sev table. Put the
    customer's own instructions and skill there for production; keep the verdict line format (GALAXY_VERDICT_V1),
    which the Case Opener parses.
  - Response plan img-case-signals: picks up Azure Monitor alerts whose name contains img- (not img-hb-*,
    which only page people), Sev0 and Sev1.

  The agent bills hourly even when idle; delete it (not stop) to stop the charge.
#>
param(
  [string]$ResourceGroup = 'rg-sec-galaxy-image',
  [string]$Location = 'eastus2',
  [string]$AlertCriteriaFile = '',
  [string]$AgentName = 'sre-galaxy-image',
  [string[]]$AdditionalScopes = @(),
  [string]$WorkspaceScope = ''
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
    --default-model '{provider:MicrosoftFoundry,name:gpt-5.4}' --grant-access-to-me admin -o none # CUSTOMIZE: model (AAU rate differs)
}
# Read-only access to this resource group, plus the customer's Foundry accounts and workspace when they live elsewhere
# (other resource groups or subscriptions). deploy.ps1 passes regions[].accountId and existingWorkspaceId here.
# CUSTOMIZE: add any other scope the agent must read (for example the application's own resource group).
az sre managed-resource grant @common --identity system --scope $scope --roles Reader 'Monitoring Reader' 'Log Analytics Reader' -o none
$managedScopes = [System.Collections.Generic.List[string]]::new()
$managedScopes.Add($scope)

$extraScopes = @($AdditionalScopes | Where-Object { $_ -and $_ -ne $scope } | Select-Object -Unique)
foreach ($extraScope in $extraScopes) {
  az sre managed-resource grant @common --identity system --scope $extraScope --roles Reader 'Monitoring Reader' -o none
  if (-not $managedScopes.Contains($extraScope)) { $managedScopes.Add($extraScope) }
}
if ($WorkspaceScope -and $WorkspaceScope -ne $scope) {
  az sre managed-resource grant @common --identity system --scope $WorkspaceScope --roles Reader 'Log Analytics Reader' -o none
  if (-not $managedScopes.Contains($WorkspaceScope)) { $managedScopes.Add($WorkspaceScope) }
}

# Shorthand syntax, not JSON: JSON quotes do not survive az.cmd on Windows. Resource IDs contain no commas.
az sre agent update -g $ResourceGroup -n $AgentName `
  --knowledge-graph-configuration "{identity:system,managed-resources:[$($managedScopes -join ',')]}" `
  --incident-management-configuration '{type:AzMonitor,connection-name:azmonitor}' -o none

# Only read commands: in Review mode anything that needs approval stalls the verdict past the deadline.
# The skill's Sev table is written from the alert criteria file, so the agent judges by the deployed criteria.
. "$PSScriptRoot/alert-criteria.ps1"
$criteria = Read-AlertCriteria $AlertCriteriaFile
# Same folder name as in the repository, in case the skill name is taken from it.
$skillDir = Join-Path ([System.IO.Path]::GetTempPath()) "galaxy-skill-$PID/image-incident-triage"
New-Item -ItemType Directory -Force $skillDir | Out-Null
try {
  $skill = (Get-Content "$root/sre-agent/skills/image-incident-triage/SKILL.md" -Raw) -replace "`r`n", "`n"
  Update-SkillCriteria $skill $criteria | Set-Content "$skillDir/SKILL.md" -Encoding utf8NoBOM -NoNewline
  az sre skill create @common --file-path "$skillDir/SKILL.md" --tools RunAzCliReadCommands --overwrite true -o none
}
finally { Remove-Item -Recurse -Force (Split-Path $skillDir) }
Write-Host "Skill uses alert criteria $($criteria.criteriaVersion)"
# The subagent's instructions are kept in INSTRUCTIONS.md so they can be read and edited; its leading comment is dropped.
$subagent = Get-Content "$root/sre-agent/agents/image-incident-commander.json" -Raw | ConvertFrom-Json -AsHashtable
$subagent.instructions = ((Get-Content "$root/sre-agent/agents/INSTRUCTIONS.md" -Raw) -replace '(?s)^\s*<!--.*?-->\s*', '').Trim()
$subagentFile = New-TemporaryFile
try {
  $subagent | ConvertTo-Json -Depth 10 | Set-Content $subagentFile -Encoding utf8NoBOM
  az sre subagent create @common -n image-incident-commander --value "@$subagentFile" --overwrite true -o none
}
finally { Remove-Item $subagentFile }

# CUSTOMIZE: the title filter follows the rule name prefix (img-). Change both together.
# Merging is off and one attempt per alert: the Case Opener matches each verdict to one alert instance.
# A repeat firing of a rule whose last alert only resolved is still folded into that alert's thread by the agent;
# the Case Opener closes resolved alerts so that the next firing gets a fresh investigation.
az sre response-plan create @common -n img-case-signals --platform AzMonitor --subagent image-incident-commander `
  --title-contains img- --title-not-contains img-hb --priority Sev0 Sev1 --mode review `
  --merge-enabled false --max-investigation-attempts 1 --overwrite true -o none
Write-Host "SRE Agent $AgentName ready"
