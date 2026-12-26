# Fork 후 Custom 가이드

> [!IMPORTANT]
> 1. **이 저장소의 성격**: 장애 대응 워크플로를 정의하고 랩에서 검증한 샘플
>    - 1-1. Sev 기준, 임계값, 시나리오, 이름 규칙은 모두 랩 검증용 Sample
>    - 1-2. 고객은 fork해서 자기 Azure 환경에 맞게 바꿔 씀
> 2. **바꾸는 방법 두 가지**
>    - 2-1. 고객 환경 값(리전, 계정, 임계값, 시간): 설정 파일 `config/<이름>.local.json`. 코드를 고치지 않아 원본 변경을 받아오기 쉬움
>    - 2-2. 구조 변경(규칙 추가, 판단 방식, 알림 수단): 코드의 `CUSTOMIZE:` 표시 지점. `git grep -n "CUSTOMIZE:"`로 전체 목록 확인
> 3. **함께 바꿔야 하는 곳**: Sev 표는 3곳, 경보 규칙 이름은 4곳이 같은 규칙을 씀 ([3장](#3-함께-바꿔야-하는-곳))
> 4. **순서**: 설정 파일 → Sev 기준 → 알림 · 연락처 → Agent → DRY_RUN 배포 → 실제 Case 배포

## 1. 무엇을 어디서 바꾸나

| 바꿀 것 | 위치 | 방법 |
|---|---|---|
| 리전, 기존 Foundry 계정 | 설정 파일 `regions` | 리전마다 `key`, `location`, `probeFrom`, `accountId`. `accountId`가 있으면 계정을 새로 만들지 않음 |
| 모델 배포 이름 | 설정 파일 `deploymentName` | 앱이 호출하는 배포 이름. 경보와 프로브가 이 이름으로 필터 |
| 프로브 전용 배포 | 설정 파일 `probeDeploymentName` | 사용률이 높으면 앱 배포는 429를 돌려주고 프로브는 429를 정상으로 봄. 작은 별도 배포(리전마다 같은 이름, 직접 생성)를 두면 프로브가 장애를 볼 수 있고 앱 지표에도 섞이지 않음 |
| Log Analytics | 설정 파일 `existingWorkspaceId` | 비우면 `law-galaxy-image`를 새로 만듦 |
| **경보 기준** (Sev 단계, 임계값, 비율 경보, 담당자 호출 규칙) | [config/alert-criteria.json](../config/alert-criteria.json) | 한 파일로 Alert rule, Case Opener Sev 판정, Agent Skill Sev 표가 함께 바뀜. [경보 기준 바꾸기](alert-criteria.md) |
| Agent 대기, 중복 차단 | 설정 파일 `sevBWindowSec`, `dedupeMinutes` | 운영 900초, 60분. 중복 차단이 대기보다 길어야 함 |
| 프로브 | 설정 파일 `probeEnabled`, `probeIntervalMinutes` | 요청 내용(프롬프트, 크기)은 [probe.json](../logicapp/probe.json)의 `Generate` |
| 담당자 알림 | 설정 파일 `onCall` (`emails`, `sms`, `voice`) | 어떤 규칙이 담당자에게 가는지는 기준 파일 `onCallSignals`. ITSM 웹훅 · Teams는 [alerts.bicep](../infra/modules/alerts.bicep)의 `notify`에 추가 |
| Case 보고 (Slack, 메일, 웹후크) | 설정 파일 `slackChannel`, `notify.local.json`(`-NotifyFile`) | [notify.example.json](../notify.example.json)을 복사. Slack 봇 토큰([Slack 연동 가이드](slack-setup.md)), 메일 수신자 `emails`(배포 후 Outlook 연결 한 번 승인), 텍스트 웹후크(Google Chat 등). 문구는 [notifier.json](../logicapp/notifier.json) `Headline`, `Details`. 커밋 금지 |
| Support 연락처 | `support.local.json` | [support.example.json](../support.example.json)을 복사. Sev A(critical)는 전화번호 필수. 커밋 금지 |
| Case 이름 접두사 | [case-opener.bicep](../infra/modules/case-opener.bicep)의 `service` | `galaxy-image-<리전>-<시각>` 형식 |
| 태그 | [main.bicep](../infra/main.bicep)의 `tags` | 고객 Azure Policy가 요구하는 태그 |
| 리소스 그룹, Agent 이름 | [deploy.ps1](../scripts/deploy.ps1) 파라미터 | `-ResourceGroup`, `-SreAgentName` |
| Agent 모델, 읽기 권한 범위 | [deploy-sre-agent.ps1](../scripts/deploy-sre-agent.ps1) | 설정 파일의 `regions[].accountId`, `existingWorkspaceId`에 읽기 권한이 자동으로 붙음. 그 밖의 범위는 `-AdditionalScopes` |
| Agent 판단 규칙 | [INSTRUCTIONS.md](../sre-agent/agents/INSTRUCTIONS.md)(지침), [SKILL.md](../sre-agent/skills/image-incident-triage/SKILL.md)(판단 절차) | 고객 Runbook을 반영. 권고 줄 형식은 유지. SKILL.md 2장 Sev 표는 기준 파일에서 자동 생성 |

## 2. 순서

1. **fork와 설정 파일**: `config/production.sample.json`을 `config/production.local.json`으로 복사합니다. `*.local.*`은 `.gitignore`에 있어 커밋되지 않습니다.
2. **환경 값**: `regions[].accountId`, `deploymentName`, `existingWorkspaceId`, `onCall`을 채웁니다. 명령과 확인 방법은 [배포 가이드](deployment-guide.md)에 있습니다.
3. **경보 기준**: [config/alert-criteria.json](../config/alert-criteria.json)을 고객 기준으로 고치고 `./scripts/alert-criteria.ps1 -Write`를 실행합니다. 숫자와 Sev 조합 모두 이 파일에서 바꿉니다 ([경보 기준 바꾸기](alert-criteria.md)).
4. **Support 연락처와 보고 채널**: `support.local.json`을 만듭니다. `serviceId`와 `problemClassificationId`는 `az support services list`로 찾습니다. Slack 보고를 쓰면 `notify.local.json`과 설정 파일 `slackChannel`도 채웁니다(봇을 채널에 초대). 메일 보고는 `notify.local.json`의 `emails`만 채우고, 첫 배포 뒤 API 연결 `office365-img-notify`를 승인합니다(보내는 메일함은 공용 · 서비스 메일함 권장).
5. **변경 미리 보기**: `./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -WhatIf`
6. **DRY_RUN 배포**: `-LiveOption` 없이 배포합니다. Case는 열리지 않고 판단만 Ticket 실행 기록에 남습니다(`Record_dry_run`). Slack · 메일을 켰으면 판단이 `[DRY_RUN]` 보고로 올라와 실제 장애와 비교할 수 있습니다.
7. **실제 Case 배포**: 판단이 맞으면 `-LiveOption 1 -SupportFile ./support.local.json`으로 다시 배포합니다.

## 3. 함께 바꿔야 하는 곳

이 워크플로는 여러 파일이 같은 이름과 형식을 약속으로 씁니다. 한 곳만 바꾸면 경보가 무시되거나 권고가 반영되지 않습니다.

| 약속 | 정의하는 곳 | 같이 쓰는 곳 |
|---|---|---|
| **Sev 표** (어떤 그룹이면 A · B · C, 임계값) | [config/alert-criteria.json](../config/alert-criteria.json) | 배포 때 자동 반영: main.bicep `sevRules` · `thresholds`, [case-opener.json](../logicapp/case-opener.json) `Set_sev`, [SKILL.md](../sre-agent/skills/image-incident-triage/SKILL.md) 2장 |
| **증거 그룹** `probe`, `reach`, `platform`, `latency`, `quota`, `latencyCrit`, `quotaCrit` | [main.bicep](../infra/main.bicep) 신호 맵 `kinds` | [alert-criteria.ps1](../scripts/alert-criteria.ps1) `CriteriaGroups`, SKILL.md 1장 |
| **경보 규칙 이름** `img-<신호>-<리전>` | [alerts.bicep](../infra/modules/alerts.bicep) | 신호 맵 `kinds`(main.bicep), 대응 계획 필터 `--title-contains img-`([deploy-sre-agent.ps1](../scripts/deploy-sre-agent.ps1)), [drill.py](../tests/drill.py), [option1-suite.sh](../tests/option1-suite.sh) |
| **Agent 권고 줄** `GALAXY_VERDICT_V1:{...}` | [INSTRUCTIONS.md](../sre-agent/agents/INSTRUCTIONS.md) | case-opener.json `Wait_for_agent`(`Tails`, `Well_formed`) |
| **Ticket 요청 필드** `sev`, `region`, `action` 등 | case-opener.json `Open_fast_case`, `Open_case`, `Adjust_case` | [case-ticket.json](../logicapp/case-ticket.json) 트리거 스키마 |
| **워크플로 이름** `la-img-opener-opt<N>`, `la-img-ticket-opt<N>` | [case-opener.bicep](../infra/modules/case-opener.bicep) | 자체 감시 규칙 `img-hb-*`(alerts.bicep), drill.py |
| **Case 이름** `<service>-<region>-<yyyyMMddHHmmss>` | case-opener.bicep `service` | case-ticket.json 장부(`clientTrackingId` = `case:<region>:<sev>:<case 이름>`), notifier.json 스레드 테이블, drill.py `cases` |
| **Notifier 요청** `outcome`, `caseName`, `sev` 등 | case-ticket.json `Notify`, `Notify_confirmed` | [notifier.json](../logicapp/notifier.json) 트리거 스키마 |

## 4. 자주 하는 변경

### 4-1. 임계값만 바꾸기

[config/alert-criteria.json](../config/alert-criteria.json)의 `thresholds`를 고칩니다.

```json
"thresholds": { "throttled": 50, "throttledCrit": 200, "logP95Ms": 20000, "logP95CritMs": 30000, "serverErrors": 0, "availabilityPercent": 95, "probeSeconds": 60, "slowRequests": 2 }
```

트래픽이 많은 운영 환경은 건수보다 비율이 맞습니다. 같은 파일에서 바꿉니다.

```json
"useRateAlerts": true,
"rateThresholds": { "minRequests": 100, "errorRatePercent": 5, "throttleRatePercent": 5, "throttleCritRatePercent": 15, "keepCountCrit": true }
```

- 5분 동안 요청이 `minRequests` 이상일 때만 비율을 봅니다. 한산한 시간의 요청 몇 건으로 Case가 열리지 않습니다.
- 비율 규칙은 진단 로그(`AzureDiagnostics`, `RequestResponse`)를 읽어 메트릭보다 몇 분 늦습니다. 그래서 `img-429crit` 건수 규칙은 빠른 안전망으로 남겨 둡니다(`keepCountCrit: false`로 끔).
- 두 종류 규칙은 항상 배포되고 스위치는 어느 쪽을 켤지만 정합니다. 되돌려도 꺼진 규칙이 남아 울리지 않습니다.
- 기준값은 실제 트래픽에서 정합니다. 랩 로그로 질의를 돌려 보면 요청이 적은 시간대는 `minRequests`에 걸려 울리지 않는 것을 확인할 수 있습니다.

### 4-2. 경보 규칙 추가

1. [alerts.bicep](../infra/modules/alerts.bicep)의 `perRegion`(메트릭) 또는 `logRules`(로그)에 규칙을 넣습니다. 이름은 `img-<신호>-<리전>`을 지킵니다.
2. [main.bicep](../infra/main.bicep) 신호 맵 `kinds`에 접두사와 증거 그룹(`probe`, `reach`, `platform`, `latency`, `quota`, `latencyCrit`, `quotaCrit`)을 넣습니다. 빠지면 Case Opener가 무시합니다.
3. [alert-criteria.ps1](../scripts/alert-criteria.ps1) `CriteriaSignals`에 신호 이름을 넣습니다. 담당자도 호출하려면 기준 파일 `onCallSignals`에 넣고, 규칙의 `actions`를 `contains(onCallSignals, '<신호>')` 형태로 씁니다.
4. [SKILL.md](../sre-agent/skills/image-incident-triage/SKILL.md) 1장(신호 표)과 4장(실제 신호 판단)에 새 신호를 설명합니다.
5. 새 증거 그룹이면 `alert-criteria.ps1` `CriteriaGroups`에도 넣고 기준 파일 `sev`의 한 단계에 둡니다. Case Opener와 Skill Sev 표는 기준 파일을 따릅니다.

### 4-3. 리전 추가

설정 파일 `regions`에 항목을 하나 더 넣습니다. 규칙, 프로브, 가용성 테스트가 리전마다 만들어집니다. 훈련 규칙(`img-drill-*`)은 첫 리전(us)에만 있습니다.

### 4-4. 고객 Agent로 바꾸기

[sre-agent/](../sre-agent/)의 지침([INSTRUCTIONS.md](../sre-agent/agents/INSTRUCTIONS.md))과 Skill을 고객의 지침, Skill.md로 바꿉니다. 배포 스크립트가 두 파일을 그대로 올립니다. 지킬 것은 네 가지입니다.

- 답변 마지막 줄에 `GALAXY_VERDICT_V1:{"alertGuid":"...","recommendation":"..."}`
- Review 모드, 읽기 전용 명령만 (승인을 기다리면 대기 시간을 넘김)
- Sev 표는 Alert Rule과 같게. Agent는 Sev를 올리지 않음
- 사람이 정한 Sev도 규칙 Sev처럼 재검증 (유지 · 하향 · 닫기 검토)

### 4-5. 이름 규칙 바꾸기

`img-`, `la-img-`, `ag-img-`, `galaxy-image` 같은 접두사를 고객 명명 규칙으로 바꿀 수 있지만, [3장](#3-함께-바꿔야-하는-곳)의 모든 곳을 함께 바꿔야 합니다. 바꾼 뒤 DRY_RUN으로 경보가 Case Opener에서 무시되지 않는지 먼저 확인합니다.

## 5. 랩 전용 요소

운영에서는 쓰지 않습니다. 남겨 둬도 기본값에서는 배포되지 않고, fork에서 지워도 됩니다.

| 요소 | 배포 조건 | 지울 때 함께 지울 곳 |
|---|---|---|
| 훈련 · 오탐 규칙 `img-drill-*`, `img-smoke-*` | `includeDrills: true` | alerts.bicep `drills`, main.bicep 신호 맵의 해당 줄, SKILL.md 6장 |
| 처음 설계(HTML) 비교 워크플로 | `-IncludeBaseline` | [tests/html-baseline/](../tests/html-baseline/), deploy.ps1 `IncludeBaseline` |
| 2안 · 3안 | `options`에 2, 3 포함 | 기본값 `[1]`이면 배포되지 않음. case-opener.json의 2·3안 분기는 두어도 동작에 영향 없음 |
| 랩 설정과 시험 기록 | 없음 (문서) | [config/lab.json](../config/lab.json), [docs/validation.md](validation.md), `docs/test-results*.svg` |
| 시험 도구 | 없음 (로컬 실행) | [tests/drill.py](../tests/drill.py), [tests/option1-suite.sh](../tests/option1-suite.sh). 운영 리소스 그룹에 쓰지 않음 |
| Slack 대역 · Ticket 전달 Logic App | 직접 배포할 때만 | [tests/lab-harness/](../tests/lab-harness/) |

## 6. 공유 · 배포 전 확인

- **비밀값**: `support.local.json`, `notify.local.json`, `config/*.local.json`은 커밋하지 않습니다. 전화번호, Slack 토큰, 웹후크 URL, 보고 메일 주소, 구독 ID, Case 번호가 저장소에 없는지 확인합니다.
- **CI**: [validate.yml](../.github/workflows/validate.yml)이 JSON, Python, shell, Bicep, PowerShell 문법과 [계약 테스트](../tests/test_contracts.py)(3장의 약속이 서로 맞는지)를 검사합니다.
- **What-If**: 운영 리소스 그룹에는 `-WhatIf`로 변경 내용을 먼저 봅니다.
- **비용**: SRE Agent는 조사하지 않아도 과금되고, 삭제해야 멈춥니다. 월비용은 [README 참고 추정치](../README.md#참고-추정치-월비용)에 있습니다.
