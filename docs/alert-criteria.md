# 경보 기준 바꾸기

**경보 기준(Sev 단계, 임계값, 담당자 호출 규칙)은 [config/alert-criteria.json](../config/alert-criteria.json) 한 파일에 있습니다.** 이 파일을 고치고 배포하면 Alert rule, Case Opener의 Sev 판정, SRE Agent Skill의 Sev 표가 함께 바뀝니다.

> [!IMPORTANT]
> **TL;DR**
> 1. **기준 파일 하나**: `config/alert-criteria.json`. 모든 환경(랩, 운영)이 같은 파일을 씀
>    - 1-1. 환경 값(리전, 계정, 담당자, Slack 채널)은 배포 설정 파일에 따로 둠 ([config/README](../config/README.md))
> 2. **자동으로 맞춰지는 곳 3곳**: Alert rule 임계값 · 담당자 호출, Case Opener Sev 판정, Agent Skill Sev 표
> 3. **바꾸는 순서**: 기준 파일 수정 → `alert-criteria.ps1 -Write` → 미리 보기 → DRY_RUN 관찰 → 실제 Case
> 4. **코드를 고쳐야 하는 경우**: 새 Alert rule, 평가 창(5분) 변경, 새 증거 그룹 ([4장](#4-코드를-고쳐야-하는-경우))
> 5. **기준 버전**: `criteriaVersion`에 고객 기준의 이름과 날짜를 적어 Skill과 배포 기록에서 확인

## 1. 파일 구성

| 키 | 뜻 | 기본값 (Sample) |
|---|---|---|
| `criteriaVersion` | 기준 이름 · 날짜. Skill과 배포 출력에 표시 | `sample-2026-12-21` |
| `sev.A`, `sev.B`, `sev.C` | 각 Sev를 여는 증거 그룹 | A: `latencyCrit`, `quotaCrit` / B: `platform`, `latency`, `quota` / C: `probe`, `reach` |
| `sev.twoSignalsMakeA` | B · C 그룹 중 서로 다른 2종이 같은 리전에서 함께 울리면 Sev A | `true` |
| `thresholds` | 건수 규칙 임계값 (5분 기준) | 아래 표 |
| `useRateAlerts`, `rateThresholds` | 5xx · 429를 건수 대신 비율(%)과 최소 요청 수로 판정 | `false`, 20건 · 5% · 5% · 15% |
| `onCallSignals` | 담당자(Action Group `ag-img-notify`)도 호출하는 규칙 신호 | `probe`, `reach`, `429`, `429crit`, `429rate`, `429critrate` |

**증거 그룹과 규칙**

| 증거 그룹 | 규칙 신호 (`img-<신호>-<리전>`) | 임계값 키 |
|---|---|---|
| `probe` | `probe` (실제 이미지 요청 2회 연속 실패) | |
| `reach` | `reach` (가용성 테스트, 2곳 이상 실패) | |
| `platform` | `5xx`, `avr`, `5xxrate` | `serverErrors`, `availabilityPercent`, `errorRatePercent` |
| `latency` | `dur`, `latency` | `probeSeconds`, `logP95Ms`, `slowRequests` |
| `latencyCrit` | `latcrit` | `logP95CritMs`, `slowRequests` |
| `quota` | `429`, `429rate` | `throttled`, `throttleRatePercent` |
| `quotaCrit` | `429crit`, `429critrate` | `throttledCrit`, `throttleCritRatePercent` |

<details>
<summary><b>임계값 키 전체</b></summary>

| 키 | 뜻 | 기본값 |
|---|---|---|
| `serverErrors` | 5분간 5xx가 이 건수 초과 | 0 |
| `availabilityPercent` | Foundry 가용률이 이 값 미만 | 95 |
| `throttled` | 5분간 429가 이 건수 초과 (quota) | 5 |
| `throttledCrit` | 5분간 429가 이 건수 초과 (quotaCrit) | 10 |
| `probeSeconds` | 프로브 평균 소요 시간이 이 초 초과 (15분 창) | 60 |
| `logP95Ms` | HTTP 200 서버 p95가 이 ms 초과 (latency) | 10000 |
| `logP95CritMs` | HTTP 200 서버 p95가 이 ms 초과 (latencyCrit) | 15000 |
| `slowRequests` | 지연 한도를 넘은 요청이 이 건수 이상이어야 함 | 2 |
| `rateThresholds.minRequests` | 비율 판정에 필요한 5분간 최소 요청 수 | 20 |
| `rateThresholds.errorRatePercent` | 5xx 비율 (platform) | 5 |
| `rateThresholds.throttleRatePercent` | 429 비율 (quota) | 5 |
| `rateThresholds.throttleCritRatePercent` | 429 비율 (quotaCrit) | 15 |
| `rateThresholds.keepCountCrit` | 비율 규칙을 켜도 `img-429crit` 건수 규칙을 안전망으로 유지 | true |

</details>

## 2. 자동으로 맞춰지는 곳

| 어디 | 어떻게 |
|---|---|
| Alert rule ([alerts.bicep](../infra/modules/alerts.bicep)) | `deploy.ps1`이 `thresholds`, `rateThresholds`, `useRateAlerts`, `onCallSignals`를 넘겨 규칙 임계값과 Action Group 연결을 정함 |
| Case Opener Sev 판정 ([case-opener.json](../logicapp/case-opener.json) `Set_sev`) | `sev`를 워크플로 매개변수 `sevRules`로 받아 판정. 어느 단계에도 없는 그룹은 Case를 열지 않음 |
| Agent Skill Sev 표 ([SKILL.md](../sre-agent/skills/image-incident-triage/SKILL.md) 2장) | `deploy-sre-agent.ps1`이 기준 파일로 표와 임계값 문장을 다시 써서 올림. 저장소의 SKILL.md는 `alert-criteria.ps1 -Write`로 맞춤 |

> [!NOTE]
> 사람이 정한 Sev도 이 기준으로 재검증합니다. Agent는 같은 Sev 표로 유지 · 하향 · 닫기 검토를 권고하고 Sev를 올리지 않습니다.

## 3. 바꾸는 순서

1. **기준 파일 수정**: 고객 기준으로 `config/alert-criteria.json`을 고치고 `criteriaVersion`을 바꿉니다.
2. **검사 · Skill 반영**

```powershell
./scripts/alert-criteria.ps1 -Write
```

   - 알 수 없는 그룹 · 키 · 신호, 두 단계에 들어간 그룹이 있으면 오류로 멈춥니다.
   - 저장소의 SKILL.md 2장 표가 새 기준으로 바뀝니다. 이 변경도 같이 커밋합니다 (CI가 `-Check`로 확인).
3. **미리 보기**

```powershell
./scripts/deploy.ps1 -ResourceGroup <리소스 그룹> -ConfigFile ./config/production.local.json -SkipAgent -WhatIf
```

4. **DRY_RUN 배포 · 관찰**: 며칠 동안 Ticket 실행 기록과 Slack 보고로 Sev 판정이 기대와 같은지 봅니다.
5. **실제 Case**: `-LiveOption 1`로 다시 배포합니다. 순서 전체는 [배포 가이드 3장](deployment-guide.md#3-배포-순서)에 있습니다.

<details>
<summary><b>바꾸는 예</b></summary>

**429를 Sev A 하나로만 보기** (quota를 Sev A로 올림)

```json
"sev": { "A": ["latencyCrit", "quotaCrit", "quota"], "B": ["platform", "latency"], "C": ["probe", "reach"], "twoSignalsMakeA": true }
```

**2종 결합 규칙 끄기**

```json
"sev": { "A": ["latencyCrit", "quotaCrit"], "B": ["platform", "latency", "quota"], "C": ["probe", "reach"], "twoSignalsMakeA": false }
```

**가용성 테스트 단독으로는 Case를 열지 않기** (`reach`를 어느 단계에도 넣지 않음)

```json
"sev": { "A": ["latencyCrit", "quotaCrit"], "B": ["platform", "latency", "quota"], "C": ["probe"], "twoSignalsMakeA": true }
```

**트래픽이 많은 운영 환경**

```json
"useRateAlerts": true,
"rateThresholds": { "minRequests": 200, "errorRatePercent": 2, "throttleRatePercent": 5, "throttleCritRatePercent": 20, "keepCountCrit": true }
```

**지연 Sev A도 담당자 호출**

```json
"onCallSignals": ["probe", "reach", "429", "429crit", "429rate", "429critrate", "latcrit"]
```

</details>

## 4. 코드를 고쳐야 하는 경우

기준 파일로 바꿀 수 없는 것과 고칠 곳입니다. 같은 변경에서 함께 고칩니다.

| 바꿀 것 | 고칠 곳 |
|---|---|
| 새 Alert rule (예: 새 메트릭, 새 KQL) | [alerts.bicep](../infra/modules/alerts.bicep)에 규칙 추가 (이름 `img-<신호>-<리전>`), [main.bicep](../infra/main.bicep) 신호 맵 `kinds`에 그룹 등록, [alert-criteria.ps1](../scripts/alert-criteria.ps1) `CriteriaSignals`에 신호 추가, SKILL.md 1장 · 4장에 설명 |
| 새 증거 그룹 | 위 항목 + `alert-criteria.ps1` `CriteriaGroups`. Case Opener는 기준 파일의 그룹 목록을 그대로 씀 |
| 평가 창 · 주기 (기본 5분 · 1분) | alerts.bicep의 `window`, `every`, `windowSize`, `evaluationFrequency`. 임계값의 "5분 기준"도 함께 바뀜 |
| 지연 쿼리 · 대상 상태 코드 | alerts.bicep의 `logRules` 쿼리, 메트릭 규칙의 `dimensions` |
| Azure Support 심각도 대응 (P1–P4 등) | [case-ticket.json](../logicapp/case-ticket.json) `Create_support_ticket`, `Raise_severity`, `Lower_severity`. critical 이상은 전화번호 필수 |
| Agent 판단 절차 · 고객 Runbook | [INSTRUCTIONS.md](../sre-agent/agents/INSTRUCTIONS.md), SKILL.md (2장 표는 손대지 않음) |

규칙과 이름 계약은 [Custom 가이드 3장](customization.md#3-함께-바꿔야-하는-곳)에 더 자세히 있습니다.
