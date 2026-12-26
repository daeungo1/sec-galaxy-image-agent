#Requires -Version 7
<#
.SYNOPSIS
  Checks the Slack bot token and channel before deploy.ps1 uses them. Prints the workspace and bot name, never the token.
.DESCRIPTION
  1. auth.test: the token works, which workspace and bot it belongs to, and it has the chat:write scope.
  2. With -Post: posts a test message and a thread reply, in the way the Notifier (logicapp/notifier.json) does.
     This is the only check that shows the bot is in the channel, because chat:write alone cannot read channels.
.PARAMETER ConfigFile
  Environment config that holds slackChannel (the same file as for deploy.ps1).
.PARAMETER NotifyFile
  JSON with slackBotToken (notify.example.json). Never commit the real file.
.PARAMETER Channel
  Channel ID, if it is not in the config file yet.
.EXAMPLE
  ./scripts/check-slack.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json
  ./scripts/check-slack.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json -Post
#>
param(
  [string]$ConfigFile = '',
  [string]$NotifyFile = './notify.local.json',
  [string]$Channel = '',
  [switch]$Post
)
$ErrorActionPreference = 'Stop'

# What to do for the errors people meet while setting up the bot.
$fixes = @{
  invalid_auth      = 'The token is wrong. Copy the Bot User OAuth Token again.'
  account_inactive  = 'The app was removed from the workspace. Install it again.'
  token_revoked     = 'The token was revoked. Install the app again and copy the new token.'
  missing_scope     = 'Add the bot scope chat:write and reinstall the app.'
  not_in_channel    = 'Invite the bot in the channel: /invite @galaxy-image-incident'
  channel_not_found = 'Check the channel ID (not the name). In a private channel, invite the bot first.'
  is_archived       = 'The channel is archived.'
}

$notify = Get-Content $NotifyFile -Raw | ConvertFrom-Json -AsHashtable
$token = [string]$notify.slackBotToken
if ($notify.slackApi) { throw "$NotifyFile has slackApi, which sends reports to the lab mock. Remove it to use real Slack." }
if ($token -notmatch '^xoxb-[A-Za-z0-9-]{20,}$') { throw "$NotifyFile has no bot token in slackBotToken (it starts with xoxb-)." }
if (-not $Channel -and $ConfigFile) { $Channel = [string](Get-Content $ConfigFile -Raw | ConvertFrom-Json -AsHashtable).slackChannel }
if ($Channel -cnotmatch '^[CG][A-Z0-9]{8,}$') { throw 'slackChannel must be a channel ID such as C0123456789, not a name.' }

function Invoke-Slack([string]$Method, [hashtable]$Body) {
  $response = Invoke-WebRequest "https://slack.com/api/$Method" -Method Post -Headers @{ Authorization = "Bearer $token" } `
    -ContentType 'application/json; charset=utf-8' -Body ($Body | ConvertTo-Json -Depth 5)
  $result = $response.Content | ConvertFrom-Json -AsHashtable
  if (-not $result.ok) { throw "Slack $Method failed: $($result.error). $($fixes[[string]$result.error])" }
  $result.scopes = [string]($response.Headers['x-oauth-scopes'] -join ',')
  $result
}

$auth = Invoke-Slack 'auth.test' @{}
if (($auth.scopes -split ',').Trim() -notcontains 'chat:write') { throw "The bot has no chat:write scope. $($fixes.missing_scope)" }
Write-Host "Token OK: workspace '$($auth.team)', bot '$($auth.user)', scopes $($auth.scopes)"

if (-not $Post) { Write-Host 'Channel not checked. Add -Post to send a test message and a thread reply.'; return }
$first = Invoke-Slack 'chat.postMessage' @{ channel = $Channel; text = "[TEST] Galaxy Image case report: channel check" }
$reply = Invoke-Slack 'chat.postMessage' @{ channel = $Channel; thread_ts = $first.ts; text = '[TEST] Later reports of the same case come here, in the thread.' }
Write-Host "Channel OK: test message $($first.ts) and thread reply $($reply.ts) posted."
