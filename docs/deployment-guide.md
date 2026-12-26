# 배포 가이드

**이 저장소를 처음 받아 고객 Azure에 배포하는 순서입니다.** 준비물 → 설정 파일 → DRY_RUN 배포 → 확인 → 실제 Case 순서로 진행합니다. 구조를 바꾸는 방법은 [Fork 후 Custom 가이드](customization.md)에 있습니다. PoC 전체 순서는 [고객 리소스 구성 가이드 (PoC)](poc-guide.md)에서 시작합니다.

> [!IMPORTANT]
> 1. **준비물**: 대상 리소스 그룹 Owner 권한, 기존 Foundry 계정 · 모델 배포 정보, Azure CLI · PowerShell 7
> 2. **설정 파일**: 경보 기준 1개(`config/alert-criteria.json`, 커밋) + 환경 값 3개(배포 설정, Support 연락처, Case 보고. `*.local.json`이라 커밋되지 않음)
>    - 2-1. 담당자 메일 · SMS · 음성은 배포 설정의 `onCall`. 재배포해도 유지됨
> 3. **Alert rule**: 리전마다 규칙 9개 + 자체 감시. 기준(Sev 단계, 임계값, 담당자 호출)은 기준 파일 하나에서 바꿈 ([4장](#4-alert-rule), [경보 기준 바꾸기](alert-criteria.md))
>    - 3-1. 기준 파일이 Alert rule, Case Opener Sev 판정, Agent Skill Sev 표를 함께 정함
> 4. **연락 대상 3종**: 담당자(경보 알림), Microsoft Support 연락처(Case에 기록), Case 보고 채널 ([5장](#5-연락-대상))
>    - 4-1. Case 보고 채널은 Slack. 메일 · 웹후크는 보조 채널
> 5. **SRE Agent 필수**: 지침(`INSTRUCTIONS.md`)과 Skill로 모든 Case Sev를 재검증. 사람이 정한 Sev도 같은 규칙으로 재검증
> 6. **순서**: 미리 보기 → DRY_RUN(Case 없이 판단만 기록) → 며칠 관찰 → 실제 Case(`-LiveOption 1`)

> [!NOTE]
> Sev 기준과 임계값은 검증용 Sample입니다. 고객의 장애 등급, 실제 트래픽, 연락 체계에 맞춰 다시 정한 뒤 운영에 씁니다.

## 1. 준비물

| 항목 | 내용 |
|---|---|
| Azure 권한 | 대상 리소스 그룹 Owner(또는 Contributor + User Access Administrator). 관리 ID 역할 할당을 만들기 때문 |
| | Foundry 계정이 있는 리소스 그룹에도 같은 권한 (진단 설정과 프로브 권한을 추가) |
| | 실제 Case 단계(`-LiveOption`)는 구독 범위 역할 할당 권한 (Ticket 워크플로에 Support Request Contributor 부여) |
| 기존 리소스 정보 | 리전마다 Foundry 계정 리소스 ID, 앱이 호출하는 모델 배포 이름, (선택) 기존 Log Analytics 작업 영역 ID |
| Support 정보 | 서비스 ID와 문제 분류 ID (`az support services list`, `az support services problem-classifications list`) |
| 연락 정보 | 담당자 메일 · 휴대폰, Support Case에 적을 연락처와 전화번호(Sev A 필수) |
| 도구 | Azure CLI(`az login`, `az account set`), Bicep(`az bicep install`), PowerShell 7. 테스트는 Python 3.10+ |

## 2. 만들어지는 리소스

**대상 리소스 그룹 하나에 만들어지고, 고객 Foundry 계정에는 진단 설정과 프로브 권한만 추가됩니다.** 모델 배포는 건드리지 않습니다.

| 리소스 | 이름 | 역할 |
|---|---|---|
| Case Opener | `la-img-opener-opt1` | 경보를 받아 Sev A/B/C 판정, 바로 Case Open 요청 |
| Ticket | `la-img-ticket-opt1` | Support Case 생성 · Sev 조정 · 메모, 리전별 중복 차단 |
| Notifier | `la-img-notify` | 결정마다 Slack · 메일 · 웹후크 보고 |
| 실제 이미지 프로브 | `la-img-probe-<리전>` | 반대 리전에서 5분마다 이미지 요청 (`probeEnabled`) |
| Action Group | `ag-img-notify`, `ag-img-opener` | 담당자 알림, Case Opener 호출 |
| 경보 규칙 | `img-*` | [4장](#4-alert-rule) |
| Application Insights | `appi-galaxy-image` | 가용성 테스트(키 없이 401 확인) |
| Log Analytics | `law-galaxy-image` | `existingWorkspaceId`가 비었을 때만 생성 |
| SRE Agent | `sre-galaxy-image` | **필수.** 경보마다 Case Sev 재검증. 지침([INSTRUCTIONS.md](../sre-agent/agents/INSTRUCTIONS.md)) · Skill · 대응 계획 포함. 조사하지 않아도 과금 |
| Outlook 연결 | `office365-img-notify` | 메일 보고를 켤 때만 |
| 고객 Foundry 계정 쪽 | 진단 설정 `to-law`, 프로브 관리 ID 역할 | 지연 경보용 로그, 프로브 요청 권한 |

## 3. 배포 순서

### 3-1. 설정 파일 만들기

```powershell
Copy-Item config/production.sample.json config/production.local.json
Copy-Item support.example.json support.local.json
Copy-Item notify.example.json notify.local.json   # Case 보고를 쓸 때만
```

| 파일 | 채울 것 | 설명 |
|---|---|---|
| `config/alert-criteria.json` | 고객 경보 기준: `sev`, `thresholds`, `onCallSignals` 등 (복사하지 않고 직접 고침) | [경보 기준 바꾸기](alert-criteria.md). 고친 뒤 `./scripts/alert-criteria.ps1 -Write` |
| `config/production.local.json` | `regions[].accountId`, `deploymentName`, `existingWorkspaceId`, `onCall`, `slackChannel` | 키 설명은 [config/README.md](../config/README.md) |
| `support.local.json` | `serviceId`, `problemClassificationId`, `contact` | 실제 Case 단계에서만 씀. Sev A는 전화번호가 없으면 moderate로 열림 |
| `notify.local.json` | `slackBotToken`(Case 보고 채널), `emails`, `webhooks`(보조) | Slack은 배포 설정의 `slackChannel`도 필요 ([Slack 연동 가이드](slack-setup.md)). 봇을 아직 만들지 않았으면 비워 두고 나중에 넣어 재배포 |

### 3-2. 미리 보기

리소스 그룹이 있어야 미리 볼 수 있습니다. 처음이면 먼저 만듭니다.

```powershell
az group create -n <리소스 그룹> -l <리전>
./scripts/deploy.ps1 -ResourceGroup <리소스 그룹> -ConfigFile ./config/production.local.json -SkipAgent -WhatIf
```

### 3-3. DRY_RUN 배포

**Case는 열지 않고, 열었을 판단만 Ticket 실행 기록과 보고 채널에 남깁니다.**

```powershell
./scripts/deploy.ps1 -ResourceGroup <리소스 그룹> -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json
```

- 배포 스크립트가 SRE Agent를 만들고 지침 · Skill · 대응 계획을 올립니다. 설정의 Foundry 계정과 작업 영역에는 Agent 읽기 권한을 줍니다. `-SkipAgent`는 미리 보기용이며, 빼고 배포하면 Case를 아무도 재검증하지 않습니다.
- 메일 보고를 켰으면 경고 안내대로 포털에서 Outlook 연결을 한 번 승인합니다.
- 경고가 나오면 그대로 두지 말고 확인합니다. 예: 담당자 수신자 없음, Slack 토큰 없음.

### 3-4. 배포 후 확인

| 확인 | 방법 |
|---|---|
| 담당자 알림 | 포털 `ag-img-notify` → 작업 그룹 테스트로 메일 · SMS 수신 확인 |
| 경보 규칙 | 포털 경보 규칙 목록에서 `img-*`가 사용 중인지. 비율 경보를 켰으면 건수 규칙은 꺼진 것이 정상 |
| 프로브 | `la-img-probe-<리전>` 실행 기록이 5분마다 Succeeded |
| SRE Agent | Agent 포털에서 대응 계획 `img-case-signals`, Skill `image-incident-triage`, 하위 Agent `image-incident-commander`의 지침이 보이는지 |
| 보고 채널 | Slack 채널에 봇 초대, 메일 연결 상태 Connected |

### 3-5. 관찰과 실제 Case 전환

1. **관찰**: DRY_RUN으로 며칠 운영하며 판단(`[DRY_RUN]` 보고, Ticket 실행 기록)을 실제 장애 이력과 비교합니다.
2. **조정**: 오탐이나 놓친 장애가 있으면 `thresholdOverrides` 또는 `useRateAlerts`를 바꿔 같은 명령으로 다시 배포합니다.
3. **실제 Case**: 판단이 맞으면 Support 연락처를 넘겨 다시 배포합니다.

```powershell
./scripts/deploy.ps1 -ResourceGroup <리소스 그룹> -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json -LiveOption 1 -SupportFile ./support.local.json
```

> [!TIP]
> 시험 경보로 전체 흐름을 보고 싶으면 운영과 다른 리소스 그룹에 `-IncludeDrills`로 배포해 [tests/drill.py](../tests/drill.py)를 씁니다. 운영 리소스 그룹에는 훈련 규칙을 만들지 않습니다.

## 4. Alert rule

**경보가 울리면 Case Opener가 같은 리전에서 지금 울리는 경보를 모아 Sev를 정합니다.** 서로 다른 신호 2종이 함께 울리면 Sev A입니다. Support 심각도는 Sev A critical, Sev B moderate, Sev C minimal입니다.

아래 값은 모두 [config/alert-criteria.json](../config/alert-criteria.json)의 Sample 기준입니다. 고객 기준으로 바꾸는 방법은 [경보 기준 바꾸기](alert-criteria.md)에 있습니다.

> [!NOTE]
> 고객 우선순위(P1–P4)와 Azure 심각도의 대응은 고객이 Alert rule과 함께 정합니다. 바꾸는 곳은 [case-ticket.json](../logicapp/case-ticket.json)의 `Create_support_ticket`, `Raise_severity`, `Lower_severity`입니다. Azure 심각도 중 critical 이상은 전화번호가 필수입니다.

| 규칙 (리전마다) | 신호 | 기본 조건 (5분) | 단독 Sev | 담당자 알림 |
|---|---|---|---|---|
| `img-probe-<리전>` | 실제 이미지 요청 2회 연속 실패 | 프로브 실패 1회 이상 | C | O |
| `img-reach-<리전>` | 가용성 테스트(키 없이, 401이 정상) | 2곳 이상에서 실패 | C | O |
| `img-5xx-<리전>` | Foundry 5xx | `serverErrors` 0건 초과 | B | |
| `img-avr-<리전>` | Foundry 가용률 | `availabilityPercent` 95% 미만 | B | |
| `img-dur-<리전>` | 프로브 전체 소요 시간 (15분) | 평균 `probeSeconds` 60초 초과 | B | |
| `img-latency-<리전>` | 서버 p95 지연 (진단 로그) | `logP95Ms` 10초 초과 + 느린 요청 `slowRequests` 2건 이상 | B | |
| `img-latcrit-<리전>` | 서버 p95 지연 (진단 로그) | `logP95CritMs` 15초 초과 + 느린 요청 2건 이상 | A | |
| `img-429-<리전>` | HTTP 429 | `throttled` 5건 초과 | B | O |
| `img-429crit-<리전>` | HTTP 429 | `throttledCrit` 10건 초과 | A | O |

- 모든 규칙은 Case Opener와 SRE Agent에 전달됩니다. "담당자 알림" O는 기준 파일 `onCallSignals`에 있는 규칙이며 `ag-img-notify`에도 갑니다.
- 5xx와 가용률은 같은 원천이라 2종 결합에서 1종으로 셉니다.

<details>
<summary><b>비율 경보, 자체 감시 규칙</b></summary>

**비율 경보** (`useRateAlerts: true`): 트래픽이 많으면 건수 대신 비율로 판정합니다. 진단 로그를 읽어 메트릭보다 몇 분 늦으므로, `img-429crit` 건수 규칙은 빠른 안전망으로 남깁니다(`keepCountCrit`).

| 규칙 | 기본 조건 (5분, 요청 `minRequests` 20건 이상일 때만) | 대신하는 규칙 | 담당자 알림 |
|---|---|---|---|
| `img-5xxrate-<리전>` | 5xx `errorRatePercent` 5% 초과 | `img-5xx` | |
| `img-429rate-<리전>` | 429 `throttleRatePercent` 5% 초과 | `img-429` | O |
| `img-429critrate-<리전>` | 429 `throttleCritRatePercent` 15% 초과 | `img-429crit` | O |

**자체 감시** (모두 담당자에게만): 대응 파이프라인이 멈추면 사람이 직접 처리해야 하므로 알립니다.

| 규칙 | 뜻 | 할 일 |
|---|---|---|
| `img-hb-probe-<리전>` | 15분간 프로브 성공 없음 | 프로브 중단 · 설정 오류 확인 |
| `img-hb-la-img-opener-opt1`, `img-hb-la-img-ticket-opt1` | 판정 · Case 워크플로 실패 | 실행 기록 확인, 필요하면 포털에서 Case 직접 접수 |
| `img-hb-la-img-notify` | Slack · 메일 · 웹후크 보고 실패 | 토큰 · 연결 상태 확인. Case에는 영향 없음 |

</details>

### 4-1. 바꾸는 곳

| 바꿀 것 | 위치 |
|---|---|
| 임계값 | 기준 파일 `thresholds`, `rateThresholds` (키는 위 표의 `serverErrors`, `throttled` 등) |
| 건수 ↔ 비율 | 기준 파일 `useRateAlerts` |
| Sev 조합 (어떤 그룹이 A · B · C, 2종 결합) | 기준 파일 `sev` |
| 담당자에게 보낼 규칙 | 기준 파일 `onCallSignals` |
| 새 규칙 · 평가 창 · 쿼리 | 코드 변경 ([경보 기준 바꾸기 4장](alert-criteria.md#4-코드를-고쳐야-하는-경우)) |

기준 파일을 고친 뒤 `./scripts/alert-criteria.ps1 -Write`로 검사하고 Agent Skill의 Sev 표를 맞춥니다. 배포하면 Alert rule, Case Opener, SRE Agent가 같은 기준으로 바뀝니다.

## 5. 연락 대상

**누가 무엇을 받는지 세 갈래로 나뉩니다.** 담당자 알림은 경보 그대로, Case 보고는 Case 결정, Support 연락처는 Microsoft가 고객에게 연락할 때 씁니다.

| 대상 | 받는 것 | 설정 위치 | 필수 |
|---|---|---|---|
| 담당자 | 경보 메일 · SMS · 음성 (4장 "담당자 알림" 규칙, 자체 감시) | 배포 설정 `onCall` | 권장 |
| Microsoft Support 연락처 | Case에 기록되는 연락처. 엔지니어가 이 메일 · 전화로 연락 | `support.local.json` `contact` | 실제 Case 단계 필수 |
| Case 보고 | 열기 · 격상 · 하향 · 닫기 검토 · Agent 확인 (모델 정보, Support 요청 번호 포함) | Slack: `notify.local.json` 토큰 + 배포 설정 `slackChannel`. 메일 · 웹후크는 보조 | Slack 봇 준비 후 |

```json
"onCall": {
  "emails": ["oncall@example.com", "sre-team@example.com"],
  "sms": [{ "countryCode": "82", "phoneNumber": "10XXXXXXXX" }],
  "voice": []
}
```

- **담당자**: 경보는 Azure(azure-noreply@microsoft.com)가 보내므로 별도 승인이 없습니다. 같은 사람을 `-NotifyEmail`로도 줄 수 있지만, 설정 파일에 두어야 재배포 때 빠지지 않습니다.
- **Support 연락처**: Sev A는 critical로 열리며 전화번호가 필수입니다. 24시간 받을 수 있는 번호를 넣습니다.
- **Case 보고**
  - Slack(Case 보고 채널): 봇 토큰(`chat:write`)과 채널 ID. Case 첫 보고는 채널, 이후는 같은 스레드. 봇 만들기부터 확인까지는 [Slack 연동 가이드](slack-setup.md)를 따릅니다.
  - 메일: `emails`에 수신자. 보내는 메일함으로 Outlook 연결을 한 번 승인합니다(공용 · 서비스 메일함 권장).
  - 웹후크: Google Chat 등 텍스트 웹후크. 열기 · 격상만 보냅니다.

### 5-1. Sev를 누가 정하고 누가 고치나

| 단계 | 누가 | 내용 |
|---|---|---|
| Case Open | Alert rule | 규칙 Sev(A · B · C)로 바로 Open |
| 격상 | Alert rule, 사람 | 더 높은 Sev 경보가 울리면 같은 Case를 격상. 사람도 Sev를 정할 수 있음 (Slack 봇 연동 후) |
| 재검증 · 조정 | SRE Agent | 지침 · Skill의 Sev 표로 실제 신호만 남겨 다시 계산. 유지 · 하향 · 닫기 검토 메모 |
| 닫기 | 사람 | Agent는 닫기를 권고만 함 |

- 사람이 정한 Sev도 규칙 Sev와 같은 출발점으로 봅니다. Agent는 Sev를 올리지 않고, 신호가 뒷받침하지 않으면 하향이나 닫기 검토를 권고합니다.
- 그래서 지침과 Skill이 들어간 SRE Agent가 이 구성의 필수 요소입니다.

## 6. 운영 중

- **재배포**: 설정을 바꾸면 같은 명령으로 다시 배포합니다. 명령을 스크립트로 저장해 두면 옵션이 빠지지 않습니다.
- **비밀값**: `*.local.json`은 커밋하지 않습니다. 배포 스크립트는 이 값을 임시 파일로만 넘기고 지웁니다.
- **비용**: SRE Agent는 조사하지 않아도 과금되고 삭제해야 멈춥니다. 월비용 추정은 [README](../README.md#참고-추정치-월비용)에 있습니다.
- **삭제**: 리소스 그룹을 지운 뒤, Foundry 계정의 진단 설정 `to-law`, 프로브 역할 할당, 구독 범위 Support Request Contributor 할당을 따로 지웁니다.

## 7. 문제 해결

| 증상 | 원인 | 조치 |
|---|---|---|
| 경보는 울리는데 담당자 메일이 없음 | `onCall`, `-NotifyEmail` 모두 비어 있음 | 배포 설정 `onCall`에 넣고 재배포. 받은편지함의 정크 메일함도 확인 |
| 경보가 울려도 Case 판단이 없음 | 새 규칙이 신호 맵에 없음 | [main.bicep](../infra/main.bicep) `kinds`에 접두사 등록 |
| 실제 Case가 열리지 않음 | `-LiveOption` 없이 배포(DRY_RUN), 또는 Support 역할 없음 | `-LiveOption 1 -SupportFile`로 재배포. 구독 범위 역할 할당 권한 확인 |
| Sev A가 moderate로 열림 | Support 연락처에 전화번호 없음 | `support.local.json` `contact.phoneNumber` |
| Sev 변경이 거절되어 메모만 남음 | Microsoft 엔지니어가 이미 맡은 Case | 정상 동작. 자체 감시 경보가 담당자에게 알리므로 엔지니어와 직접 조율 |
| 메일 보고 실패 | Outlook 연결 미승인 | 포털 API 연결 `office365-img-notify` → 권한 부여 → 저장 |
| Slack 보고 실패 (`not_in_channel`, `invalid_auth`) | 봇 미초대, 토큰 오류 | `scripts/check-slack.ps1 -Post`로 원인 확인 ([Slack 연동 가이드 4장](slack-setup.md#4-점검)) |
| 지연 경보가 늦거나 안 울림 | 진단 로그 수집 지연 | 정상 범위는 수 분. [README 6장](../README.md#6-운영-전에-정할-것) 2번 참고 |
