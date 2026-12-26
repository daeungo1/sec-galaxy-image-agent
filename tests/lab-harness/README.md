# lab-harness: 경보·트래픽·Slack 없이 Ticket과 Notifier 시험

**랩 전용 Logic App 두 개로 Ticket 장부와 Slack 보고를 단계별로 시험합니다.** 경보를 울리거나 이미지를 만들지 않고, DRY_RUN이라 Support Case도 열리지 않습니다. 운영에는 배포하지 않습니다.

| 파일 | 내용 |
|---|---|
| [lab-harness.bicep](lab-harness.bicep) | 두 Logic App 배포 |
| [mock.json](mock.json) | `la-img-slack-mock`: Slack Web API처럼 응답(`ok`, `ts`)하고, Notifier가 보낸 내용을 실행 기록에 남김. 토큰 값은 남기지 않고 `hasBearer`만 기록. 콜백 URL은 SAS 서명이 있어 Authorization 헤더를 거절하므로 랩에서는 토큰을 `X-Lab-Authorization` 헤더로 받음(`slackApi.authHeader`) |
| [harness.json](harness.json) | `la-img-ticket-harness`: 받은 요청을 Ticket 워크플로에 전달. Ticket은 Logic App만 호출할 수 있어서 둠 |
| [scenarios.py](scenarios.py) | 9단계 시나리오를 보내고 결과, Slack 메시지, 스레드를 확인 |

## 준비

```powershell
az deployment group create -g rg-<lab> -n lab-harness -f tests/lab-harness/lab-harness.bicep -o none
$cb = az rest --method post --url "https://management.azure.com/subscriptions/<sub>/resourceGroups/rg-<lab>/providers/Microsoft.Logic/workflows/la-img-slack-mock/triggers/manual/listCallbackUrl?api-version=2019-05-01" | ConvertFrom-Json
$q = ($cb.queries.PSObject.Properties | ForEach-Object { "$($_.Name)=$([uri]::EscapeDataString($_.Value))" }) -join '&'
@{
  slackBotToken = 'xoxb-lab-dummy'
  slackApi      = @{ base = "$($cb.basePath)/"; queries = $cb.queries; authHeader = 'X-Lab-Authorization' }
  webhooks      = @("$($cb.basePath)/webhook?$q", "$($cb.basePath)/webhook?$($q -replace 'sig=[^&]+','sig=invalid')")
} | ConvertTo-Json -Depth 5 | Set-Content notify.local.json   # *.local.* is never committed
```

`config/lab.json`을 `config/lab.local.json`으로 복사해 `"slackChannel": "C0LABMOCK"`을 넣고, `-LiveOption` 없이(DRY_RUN) 배포합니다.

```powershell
./scripts/deploy.ps1 -ConfigFile ./config/lab.local.json -NotifyFile ./notify.local.json -IncludeDrills -TestNote 'TEST ONLY'
python tests/lab-harness/scenarios.py
```

**실제 Slack 채널로 시험**: 봇은 [Slack 연동 가이드](../../docs/slack-setup.md)대로 만듭니다. `notify.local.json`에서 `slackApi`를 빼고 실제 봇 토큰(`xoxb-…`, `chat:write`)을 넣은 뒤, `slackChannel`에 실제 채널 ID를 넣어 배포합니다(봇을 채널에 초대). 확인은 `python tests/lab-harness/scenarios.py --real-slack`으로 합니다. Slack 쪽은 대역 대신 Notifier 실행 기록(Slack 응답 `ok`, Case마다 스레드 하나)으로 확인하고, 메시지는 채널에서 눈으로 봅니다. 웹후크는 대역을 가리킬 때만 확인합니다.

## 시나리오와 기대 결과

| # | 요청 | 결과 | Slack |
|---|---|---|---|
| 1 | us Sev C 열기 | `opened` | 채널에 첫 보고, 웹후크 |
| 2 | us Sev B 열기 | `escalated` | us 스레드 답글 + 채널에도 표시, 웹후크 |
| 3 | eu Sev A 열기 | `opened` | eu 첫 보고 (리전별 장부라 us와 섞이지 않음) |
| 4 | us Sev B 열기 | `duplicate` | 없음 |
| 5 | us Sev B, Agent `open` | `duplicate` → 확인 보고 | us 스레드: Agent가 Sev 유지 |
| 6 | us Sev C 하향 | `downgraded` | us 스레드 |
| 7 | eu 닫기 검토 | `reviewed` | eu 스레드 |
| 8 | eu Sev A 열기 | `duplicate` | 없음 (검토 메모는 Sev를 바꾸지 않음) |
| 9 | Case 없는 리전에 Agent 하향 | `nothing_to_adjust` | 없음 (실행이 실패하지 않아야 함) |

두 번째 웹후크는 서명을 일부러 틀리게 둡니다. 웹후크 하나가 실패해도 Notifier 실행과 Slack 스레드가 이어지는지 확인합니다(`with a failed webhook`). 시나리오는 이전 실행의 중복 차단 시간(랩 5분)이 지난 뒤 돌립니다.

시험이 끝나면 두 Logic App은 지워도 됩니다. 실제 Slack으로 바꾸려면 `notify.local.json`에서 `slackApi`를 빼고 실제 봇 토큰과 채널 ID를 넣습니다.
