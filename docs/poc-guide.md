# 고객 리소스 구성 가이드 (PoC)

**고객 Azure에 이 표준 구성을 올려 1차 PoC 검증까지 가는 순서입니다.** 단계마다 자세한 내용은 연결된 가이드 문서에 있습니다.

> [!IMPORTANT]
> **TL;DR**
> 1. **PoC 목적**: 고객이 현재 운영 중인 장애 기준 · 연락 체계를 Azure에 옮겨, 경보 → Case → Agent 재검증 → Slack 보고가 고객 리소스에서 맞게 동작하는지 확인
> 2. **순서**: 기준 정리 → 설정 파일 → PoC 리소스 그룹에 DRY_RUN 배포 → 훈련 경보로 검증 → 실제 리소스 시험 → 실제 Case 전환
>    - 2-1. PoC 중에는 Case를 열지 않는 DRY_RUN으로 판단만 기록. 실제 Case는 검증 뒤 `-LiveOption 1`
> 3. **고객이 정할 것 4가지**: 경보 기준, 연락 체계(Sev A 전화번호 포함), P1–P4 ↔ Azure 심각도, Slack 봇
> 4. **완료 기준**: [5장](#5-poc-검증-항목)의 검증 항목이 모두 기대대로 나오면 서비스 오픈 준비 단계로

## 1. 고객 기준 정리

| 정할 것 | 넣는 곳 | 자세히 |
|---|---|---|
| 경보 기준 (Sev 단계, 임계값, 담당자 호출 규칙) | [config/alert-criteria.json](../config/alert-criteria.json) | [경보 기준 바꾸기](alert-criteria.md) |
| 연락 체계 (담당자 메일 · SMS · 음성, 24시간 연락) | 환경 설정 `onCall` | [배포 가이드 5장](deployment-guide.md#5-연락-대상) |
| Support 연락처, Sev A용 전화번호 | `support.local.json` | [배포 가이드 5장](deployment-guide.md#5-연락-대상) |
| 고객 우선순위(P1–P4) ↔ Azure 심각도 | [case-ticket.json](../logicapp/case-ticket.json) | [경보 기준 바꾸기 4장](alert-criteria.md#4-코드를-고쳐야-하는-경우) |
| Case 보고 Slack 채널 · 봇 | 환경 설정 `slackChannel`, `notify.local.json` | [Slack 연동 가이드](slack-setup.md) |
| Agent 판단 절차 (고객 Runbook) | [sre-agent/](../sre-agent/README.md) 지침 · Skill | [Custom 가이드 4-4](customization.md#4-4-고객-agent로-바꾸기) |

## 2. 설정 파일

```powershell
Copy-Item config/production.sample.json config/poc.local.json
Copy-Item support.example.json support.local.json
Copy-Item notify.example.json notify.local.json
```

- `config/poc.local.json`: 리전, Foundry 계정(`regions[].accountId`), 모델 배포 이름, Log Analytics, `onCall`, `slackChannel` ([config/README](../config/README.md))
- 경보 기준을 고쳤으면 검사하고 Agent Skill의 Sev 표를 맞춥니다.

```powershell
./scripts/alert-criteria.ps1 -Write
```

- Slack 봇을 만들어 토큰과 채널 ID를 넣었으면 배포 전에 점검합니다 ([Slack 연동 가이드](slack-setup.md)).

```powershell
./scripts/check-slack.ps1 -ConfigFile ./config/poc.local.json -NotifyFile ./notify.local.json -Post
```

## 3. PoC 리소스 그룹에 DRY_RUN 배포

운영과 다른 리소스 그룹에 배포합니다. 훈련 경보(`img-drill-*`)를 만들어 장애를 일으키지 않고 전체 흐름을 볼 수 있습니다.

```powershell
az group create -n <PoC 리소스 그룹> -l <지역>
./scripts/deploy.ps1 -ResourceGroup <PoC 리소스 그룹> -ConfigFile ./config/poc.local.json -NotifyFile ./notify.local.json -IncludeDrills -SkipAgent -WhatIf
./scripts/deploy.ps1 -ResourceGroup <PoC 리소스 그룹> -ConfigFile ./config/poc.local.json -NotifyFile ./notify.local.json -IncludeDrills
```

- 첫 줄은 미리 보기, 둘째 줄이 배포입니다. 배포 후 확인 항목은 [배포 가이드 3-4](deployment-guide.md#3-4-배포-후-확인)에 있습니다.
- `regions[].accountId`를 비우면 PoC용 Foundry 계정과 배포를 새로 만듭니다. 고객 계정을 쓰면 진단 설정과 프로브 권한이 그 계정에 추가됩니다 ([배포 가이드 2장](deployment-guide.md#2-만들어지는-리소스)).

## 4. 훈련 경보로 검증

[tests/drill.py](../tests/drill.py)는 PoC 리소스 그룹을 가리켜 씁니다. 운영 리소스 그룹에는 쓰지 않습니다.

```powershell
$env:GALAXY_RG = '<PoC 리소스 그룹>'
python tests/drill.py health
python tests/drill.py bad us 3          # 5xx 훈련 규칙 → Sev B
python tests/drill.py report <시작 UTC 시각>
```

- 9개 조건을 한 번에 돌리는 시험은 [tests/option1-suite.sh](../tests/option1-suite.sh), Case 장부와 Slack 보고만 빠르게 보는 시험은 [tests/lab-harness](../tests/lab-harness/README.md)입니다.
- 같은 규칙을 다시 울릴 때는 앞 경보가 해소되고 닫힌 뒤에 울립니다. SRE Agent는 같은 규칙의 반복 경보를 앞 조사에 합칠 수 있습니다.

## 5. PoC 검증 항목

| 항목 | 기대 결과 | 보는 곳 |
|---|---|---|
| Case 판정 | 규칙 Sev(A · B · C)로 바로 기록, 경보 후 수십 초 이내 | Ticket 실행 기록 (`drill.py report`) |
| Agent 재검증 | 대기 시간 안에 권고 회신, 오탐은 하향 · 닫기 검토 | SRE Agent 포털, Case Opener 실행 기록 |
| Slack 보고 | Case 첫 보고는 채널, 이후 격상 · 하향 · Agent 확인은 같은 스레드 | Slack 채널 |
| 담당자 알림 | `onCallSignals` 규칙에서 메일 · SMS · 음성 | 담당자 수신함 |
| 자체 감시 | 워크플로 실패 시 `img-hb-*` 경보 | Azure Monitor 경보 |
| 실제 리소스 시험 | 고객 Foundry 계정의 실제 트래픽에서 오탐 없이 기준대로 판정 | DRY_RUN 보고, 며칠 관찰 |

## 6. 실제 Case 전환과 오픈 준비

1. **훈련 규칙 제거**: 운영 배포에는 `-IncludeDrills`를 빼고, 고객 계정(`regions[].accountId`)을 연결합니다.
2. **실제 Case**: Support 연락처를 넘겨 다시 배포합니다.

```powershell
./scripts/deploy.ps1 -ResourceGroup <운영 리소스 그룹> -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json -LiveOption 1 -SupportFile ./support.local.json
```

3. **운영 전에 정할 것**: [README 6장](../README.md#6-운영-전에-정할-것)의 결정 사항을 확인합니다. 운영 중 관리와 문제 해결은 [배포 가이드 6~7장](deployment-guide.md#6-운영-중)에 있습니다.
