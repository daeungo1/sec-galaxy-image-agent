# Galaxy Image 서비스 장애 대응 Agent Architecture

**아키텍처 설계 · 테스트 가이드**

**목적**: Image 모델을 안정적으로 운영하도록 장애를 모니터링하고 긴급 대응하는 Agent 구성을 실제로 시험해, 알맞은 아키텍처를 설계합니다.

**대상**: 고객 GCP의 Galaxy Image 앱이 호출하는 Microsoft Foundry `gpt-image-2.5-flare`. 앱은 텔레메트리를 보내지 않으므로 Azure 쪽 신호만 씁니다. 기준일 2026-12-13.

> [!IMPORTANT]
> **TL;DR**
> 1. **아키텍처 설계안 (1안 확정)**: Azure Monitor 경보 → Case Opener가 Sev 판정 → Sev A 즉시 Support Case → SRE Agent 사후 조사 → 권고에 따라 Sev 조정
>    - 1-1. Azure 기본 기능(경보, Action Group, Support API) + Custom 구현 4종(프로브, Case Opener, Ticket, Agent Skill)
>    - 1-2. 1안 선택 이유: Case Open이 가장 빠르고 Agent 상태와 무관, 오탐은 Agent 권고로 사후 하향
> 2. **실제 Case 종합 테스트**: 6개 조건 × 3회, 실제 Flare 트래픽과 실제 Microsoft Support Case로 검증
>    - 2-1. Sev A: 경보 후 3~9초에 critical Case 접수, 1~3분 뒤 Agent 권고로 유지 또는 B 하향
>    - 2-2. Sev B: Agent 권고 뒤 접수, 경보 후 약 1분 40초~2분 40초
>    - 2-3. 18회 중 16회 기대대로 판정, 실제 Case 19건 접수 후 모두 닫음
>    - 2-4. 장애 시작부터 경보까지 약 3~5분 (지연은 진단 로그 수집 때문에 더 김)
> 3. **테스트로 찾아 보완한 점 7건**: Critical 접수 조건(전화번호), Agent 조사 누락, 권한, 비동기 접수, 지연 오탐, 훈련 규칙, 중복 차단 시간
> 4. **Production 준비**: 리소스 구성과 코드는 Production 기준, Sev 기준 · Alert Rule · 시나리오는 Sample ([7장](#7-production-적용-시-custom-항목))
>    - 4-1. 고객의 기존 Foundry 계정 · Log Analytics에 연결, 판단 기록 보존, DRY_RUN → 실제 Case 단계 전환
>    - 4-2. Sev 기준 · 임계값은 설정 파일 하나에서 Custom (고객 SLA, 트래픽, 장애 이력 기준)

> [!NOTE]
> 이 가이드의 **Sev A/B 기준, 임계값, 장애 시나리오는 랩 검증용 Sample**입니다. 구조와 동작 방식을 확인하려고 정한 값이며, Production에서는 고객의 장애 등급 정의, 실제 트래픽, 연락 체계에 맞춰 다시 정해야 합니다.

## 1. 아키텍처 설계안

**모든 신호를 Azure Monitor 경보로 모은 뒤, Case Opener와 SRE Agent에 동시에 보냅니다.** 진한 테두리와 `Custom` 표시는 직접 구현할 부분, 흰 상자는 Azure 기본 기능을 설정만 하는 부분입니다.

![아키텍처 설계안](docs/architecture.svg)

| # | 구성요소 | 기능 | 제품 | 구분 |
|---|---|---|---|---|
| 1 | 실제 이미지 프로브 | 반대 리전에서 5분마다 관리 ID로 이미지를 만들고, 2회 연속 실패하면 실패로 기록 | Logic App (Consumption) | **Custom** |
| 2 | 가용성 테스트 | 5개 지점에서 키 없이 요청. 401이 오면 게이트웨이는 정상 | Application Insights Standard test | 기본 기능 |
| 3 | 메트릭 | Foundry 요청 결과(5xx, 429, 가용률)와 ①② 결과. 수집 지연 보통 1분 이내 | Azure Monitor Metrics | 기본 기능 |
| 4 | 로그 | Foundry 진단 로그로 지연(p95)과 원인 분석, Case Opener · Ticket 판단 기록 보존 | Log Analytics Workspace | 기본 기능 (진단 설정) |
| 5 | 경보 통합 | 메트릭 · 로그 경보를 1분마다 평가해 전달 | Azure Monitor 경보 규칙, Action Group | 기본 기능 (규칙 설정) |
| 6 | 담당자 알림 | 메일, SMS, 음성 / Teams, Slack(웹훅) | Action Group / Logic Apps | 기본 기능 / **Custom** |
| 7 | Case Opener | 같은 리전의 경보를 묶어 Sev 판정. Sev A는 즉시 ⑨로, Sev B는 Agent 권고를 기다림. 해소된 경보 정리 | Logic App (Consumption) | **Custom** |
| 8 | 확인 · RCA | 경보를 직접 받아 읽기 전용으로 조사하고, 권고(`open`, `downgrade`, `no_case`)를 회신 | Azure SRE Agent | 제품 기본, Skill · Response plan **Custom** |
| 9 | Ticket | Support Case 접수, 중복 차단, Sev 격상 · 하향, 닫기 검토 메모 | Logic App (Consumption) | **Custom** |
| 10 | Support Case | Sev A는 critical(전화번호 필수), Sev B는 moderate | Azure Support API | 기본 기능 (API 호출) |

## 2. Sev 판정 기준 (Sample)

**같은 리전에서 지금 울리는 경보를 묶어 판정합니다.** 아래 값은 이번 시험에 쓴 Sample입니다.

| Sev | 조건 (5분 기준) | 처리 |
|---|---|---|
| **A** | 429가 10건 초과 | Support Case critical, 즉시 접수 |
| | 지연 p95 15초 초과 **그리고** 15초 넘는 요청 2건 이상 | |
| | 지연 · 429 · 5xx · 프로브 · 가용성 중 **2종이 동시에** 울림 | |
| **B** | 429가 5건 초과 | Support Case moderate, Agent 권고 뒤 접수 |
| | 지연 p95 10초 초과 **그리고** 10초 넘는 요청 2건 이상 | |
| | 5xx 1건 이상 | |
| 없음 | 프로브만, 가용성 테스트만 실패 | 담당자 알림만 |

- 지연은 HTTP 200 응답만 셉니다. 빠르게 끝나는 오류 응답이 p95를 낮추지 않게 하기 위해서입니다.
- "2건 이상" 조건은 요청이 적을 때 느린 요청 1건이 곧 p95가 되어 오탐이 나는 것을 막습니다 ([5장](#5-테스트로-찾아-보완한-점) 5번).
- 평소 Flare 응답은 p50 6~7초, p95 약 8초였습니다(저품질 단순 요청). 임계값은 이 기준선 위에 둬야 합니다.

## 3. 1안 처리 흐름

**Sev A는 기다리지 않고 Case를 열고, Agent 권고는 사후에 Case에 반영합니다.**

![1~3안 처리 흐름](docs/options-flow.svg)

1. **경보**: 경보 규칙이 울리면 Action Group이 Case Opener를 호출하고, SRE Agent도 같은 경보를 받아 조사를 시작합니다.
2. **Sev 판정**: Case Opener가 같은 리전에서 울리는 경보를 모아 [2장](#2-sev-판정-기준-sample) 기준으로 판정합니다.
3. **Sev A**: 즉시 Ticket을 호출해 critical Case를 엽니다. 그 뒤 최대 10분 동안 Agent 권고를 기다립니다.
4. **Sev B**: Agent 권고를 최대 15분(랩 8분) 기다린 뒤 Case를 엽니다.
5. **권고 반영**: Ticket이 같은 Case에 반영합니다.

| Agent 권고 | Sev A로 열린 Case | Sev B 신호 |
|---|---|---|
| `open` (장애 확인) | Sev A 유지 | Sev B Case 접수 |
| `downgrade` (부분 장애) | Sev B로 하향 + 메모 | Sev B Case 접수 |
| `no_case` (장애 아님) | Sev A 유지 + 닫기 검토 메모 | Case 없음 |
| 회신 없음 | Sev A 유지 | 대기 끝에 경보가 남아 있으면 Sev B 접수 |

- 같은 장애는 60분 안에 1건으로 묶고, Sev B Case 뒤에 Sev A 조건이 오면 같은 Case를 격상합니다.
- Agent는 Case를 직접 열거나 닫지 않습니다. 권고만 회신하고 실제 처리는 Ticket이 합니다.

## 4. 실제 Case 종합 테스트 결과

**6개 조건을 3회씩, 실제 Flare 트래픽으로 일으켜 실제 Microsoft Support Case로 접수했습니다.** 2026-12-13, 1안 단독 배포, Case 제목에 `[TEST]`를 붙이고 각 실행 직후 자동으로 닫았습니다.

| 조건 | 일으킨 방법 | Case 결과 (3회) | 경보까지 | 경보 → Case | 경보 → Agent 권고 | Agent 권고 → Sev 조정 |
|---|---|---|---|---|---|---|
| A-429 | 요청을 하나씩 보내 429를 정확히 12건 | A 3회 (2회는 Agent 권고로 B 하향) ¹ | 3분 8초~5분 13초 | 3~5초 | 78~130초 | B 하향 1~9초 |
| A-지연 | 상세 프롬프트 고품질 요청 4건, 각 19~23초 | A 3회 (모두 A 유지) | 4분 38초~5분 28초 | 4~9초 | 104~150초 | (A 유지) |
| A-복합 | B-지연 요청 4건, 90초 뒤 429 7건 | A 2회, B 1회 ² ¹ | 3분 30초~4분 32초 | 5초 | 76~193초 | (A 유지) |
| B-429 | 요청을 하나씩 보내 429를 정확히 7건 | B 2회, 없음 1회 ³ | 3분 4초~3분 41초 | 98~99초 | 89~95초 | (B로 접수) |
| B-지연 | 상세 프롬프트 요청 4건, 각 11~13초 | B 3회 | 2분 42초~3분 25초 ⁵ | 102~154초, 1회 486초 ⁴ | 96~146초 | (B로 접수) |
| B-5xx | 훈련 규칙(아래 참고) | B 3회 | 3분 24초~3분 52초 ⁵ | 97~155초, 1회 484초 ⁴ | 86~129초 | (B로 접수) |

- ¹ A-429 2회차와 A-복합 3회차는 Sev A Case 뒤에 Sev B Case가 1건씩 더 열렸습니다. 함께 울린 Sev B 경보가 Agent 회신 없이 8분 대기를 채웠고, 랩의 중복 차단 5분이 지나 같은 장애로 묶이지 않았습니다. [5장](#5-테스트로-찾아-보완한-점) 7번.
- ² 1회차는 지연 경보가 울리지 않아 429만으로 Sev B가 됐습니다. 같은 조회를 직접 실행하면 조건을 만족해(p95 12.3초, 느린 요청 2건) 원인은 확인하지 못했고, 2·3회차에는 재현되지 않았습니다.
- ³ Agent가 경보를 확인(Acknowledged)만 하고 조사를 시작하지 않았고, 대기 중 경보가 해소되어 Case를 열지 않았습니다. [6장](#6-운영-전에-정할-것) 1번 참고.
- ⁴ 보완 전 실행입니다. Agent 조사가 시작되지 않아 Sev B 대기 끝(8분)에 규칙으로 접수했습니다. [5장](#5-테스트로-찾아-보완한-점) 2번, 6번.
- ⁵ 보완 전 1회차 제외. 지연은 느린 요청 1건 기준이라 86초, 5xx는 배포 직후 남아 있던 요청으로 4초에 울렸습니다.

- **5xx는 실제로 일으킬 수 없어** 훈련 규칙 `img-drill-5xx-us`로 대신했습니다. 잘못된 요청에 오는 HTTP 400을 5xx로 간주하며, Agent에게는 규칙 설명으로 훈련임을 알립니다.
- 429와 지연은 실제 Flare 응답입니다. US 배포 용량을 2로 두고 시험했습니다.
- 실행별 상세는 [검증 기록](docs/validation.md)에 있습니다.

**Case Open 정상 작동 확인**: Ticket 워크플로가 Azure Support API로 연 Case의 접수 메일입니다. 제목의 `[TEST]`와 본문 안내로 시험 Case임을 밝혔습니다.

![Case Open 정상 작동 확인](docs/images/case-open.png)

## 5. 테스트로 찾아 보완한 점

**실제 Case로 돌려 보니 DRY_RUN에서는 보이지 않던 문제 7건이 나왔고, 모두 코드나 배포 설정에 반영했습니다.**

| # | 증상 | 원인 | 보완 |
|---|---|---|---|
| 1 | Sev A Case 접수 거절 | Support API는 critical Case에 연락처 전화번호를 요구 ([문서](https://learn.microsoft.com/azure/templates/microsoft.support/2024-04-01/supporttickets#contactprofile)) | 연락처에 전화번호 추가. 그래도 거절되면 moderate로 대신 접수하고 제목에 `[Sev A, filed as B]` 표시. 배포 시 번호가 없으면 경고 |
| 2 | 같은 규칙이 다시 울리면 Agent가 조사하지 않음 | SRE Agent는 같은 규칙의 반복 경보를 기존 조사에 합침. 앞 경보가 **해소(Resolved)** 상태면 재조사 없이 합쳐짐 ([문서](https://learn.microsoft.com/azure/sre-agent/azure-monitor-alerts)) | Case Opener가 해소된 경보를 Closed로 바꿔 다음 경보가 새 조사가 되게 함 |
| 3 | 2번 처리가 403으로 실패 | 구독 경로의 경보 상태 변경은 구독 범위 권한이 필요 | 리소스 그룹 경로로 호출해 리소스 그룹 범위 Monitoring Contributor로 충분하게 함 |
| 4 | Case는 열렸는데 실행 기록은 실패 | Support Case 접수는 비동기. 응답이 늦으면 확인 조회가 "없음"을 받고, 재시도는 "이미 있음"을 받음 | 접수 실패로 보이면 Case가 실제로 있는지 최대 6회 조회한 뒤 판단. 대체 접수가 중복 Case를 만들지 않음 |
| 5 | 평범한 요청 1건으로 지연 Sev B Case 접수 | 분당 1건 수준이면 5분 창의 표본이 5개라 느린 요청 1건(10.3초)이 곧 p95 | 기준 초과 요청 2건 이상 조건 추가 (Sev A와 같은 방식) |
| 6 | 5xx 훈련 경보가 울리지 않음 | 울리는 중에 끈 규칙은 해소되지 않아, 다시 켜도 새 경보를 내지 않음 | 켜고 끄지 않아도 저절로 해소되는 훈련 규칙 `img-drill-5xx-us`로 교체 |
| 7 | 장애 1건에 Case 2건 (Sev A, 8분 뒤 Sev B) | 랩의 중복 차단 5분이 Sev B 대기 8분보다 짧아, 대기를 마친 Sev B 신호가 Sev A Case를 찾지 못함 | 운영값(대기 15분, 중복 차단 60분)에서는 생기지 않음. 중복 차단이 대기보다 짧으면 배포 시 경고 |

그 밖에, 요청을 한꺼번에 보내 429를 만들면 통과된 요청이 줄을 서서 지연 Sev A까지 함께 울렸습니다. **실제 용량 부족 장애에서는 429와 지연이 같이 오므로 Sev A(2종 동시)로 판정된다**는 뜻이기도 합니다. 시험에서는 429만 보려고 요청을 하나씩 보냈습니다.

## 6. 운영 전에 정할 것

1. **Agent가 회신하지 않을 때 Sev B를 어떻게 할지.** 지금은 대기 끝에 경보가 남아 있을 때만 접수합니다. 보완 후 Sev B 신호가 Agent 회신 없이 대기를 채운 경우가 3회였고, 1회는 그사이 경보가 해소되어 Case가 없었습니다(B-429 3회차). "회신이 없으면 처음 판정대로 접수"로 바꿀 수 있습니다.
2. **로그 경보 누락 대비.** 지연 경보가 조건을 만족하고도 울리지 않은 경우가 1회 있었습니다. 진단 로그 기반 경보는 메트릭보다 늦고 불확실하므로, 중요한 지연 기준은 메트릭 경보(프로브 시간)와 함께 두는 것을 검토합니다 ([문서](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-troubleshoot-log#a-log-search-alert-didnt-fire-when-it-should-have)).
3. **2안 전환 조건.** 1안 Case에서 Agent 권고와 실제 결과의 일치율을 쌓고, Case를 열기 전에 Agent를 기다릴지(2안) 정합니다.
4. **알림 채널과 연락처.** critical Case용 전화번호, 24시간 연락 수단, 예비 리전 Case Opener 여부를 정합니다.
5. **Support 조건.** ProDirect, Premier, Unified 중 하나와, Ticket 워크플로에 구독 범위 Support Request Contributor 역할이 필요합니다.

## 7. Production 적용 시 Custom 항목

**리소스 구성과 코드는 Production 기준으로 준비했고, Sev 기준 · Alert Rule · Agent 판단은 고객 환경에 맞춰 바꿀 Sample입니다.** 바꿀 값은 코드가 아니라 설정 파일 하나([config/production.sample.json](config/production.sample.json))에 모았습니다.

**Production 기준으로 준비된 것**

| 항목 | 내용 |
|---|---|
| 기존 Foundry 계정 연결 | `regions[].accountId`에 고객 계정 ID를 넣으면 새 계정을 만들지 않고, 진단 설정과 프로브 권한만 계정 쪽 리소스 그룹에 추가 (다른 구독도 가능) |
| 기존 Log Analytics | `existingWorkspaceId`로 고객 작업 영역 사용, 비우면 새로 생성 |
| 판단 기록 보존 | Case Opener · Ticket 실행 기록을 Log Analytics로 전송 (누가 언제 무엇을 판단했는지) |
| 최소 권한 | 모든 워크플로가 관리 ID. 경보 조회 · 닫기는 리소스 그룹 범위, Support는 Ticket 워크플로 하나만 구독 범위 |
| 안전한 전환 | 기본 DRY_RUN(판단만 기록) → `-LiveOption 1`로 실제 Case. 랩 전용 훈련 규칙은 기본 제외 |
| 설정 분리 | 기본값 < 설정 파일(`-ConfigFile`) < 명령줄. 연락처는 `support.local.json`, 둘 다 커밋 제외 |

**고객 환경에 맞춰 바꿀 것**

| 항목 | 이 저장소 (Sample) | Production에서 할 일 |
|---|---|---|
| Sev 기준 · 임계값 | [2장](#2-sev-판정-기준-sample)의 429 건수, 지연 초, 2종 결합 | 고객 장애 등급과 SLA, 실제 TPS · 지연 기준선으로 `thresholdOverrides` 설정. 건수 대신 비율(%) 권장 |
| Alert Rule | 429 · 지연 · 5xx · 프로브 · 가용성 ([alerts.bicep](infra/modules/alerts.bicep)) | 규칙 추가 · 변경 시 [main.bicep](infra/main.bicep)의 신호 맵에도 등록 (빠지면 Case Opener가 무시) |
| 장애 시나리오 | 429, 지연, 5xx(훈련) 6종 | 고객 장애 이력과 Postmortem으로 재정의 |
| Agent 판단 | 이 저장소의 Skill과 Agent 지침 | 고객 Agent.md, Skill.md를 `sre-agent/`에 옮기되 권고 줄 형식(`GALAXY_VERDICT_V1`)은 유지 ([계약](logicapp/README.md#agent-권고-줄)) |
| 대기 시간 | Sev B 8분, 중복 차단 5분 (랩) | Sev B 15분, 중복 차단 60분. **중복 차단은 Sev B 대기보다 길게** ([5장](#5-테스트로-찾아-보완한-점) 7번) |
| Case 내용 · 알림 | 시험용 `[TEST]` 제목, 메일 | 실제 서비스 정보와 영향 범위, SMS · 음성 · Teams 등 고객 연락 체계 |

**적용 순서**

1. `config/production.sample.json`을 `config/production.local.json`으로 복사해 계정 ID, 배포 이름, 임계값을 채웁니다.
2. `support.example.json`을 `support.local.json`으로 복사해 연락처와 전화번호를 채웁니다.
3. DRY_RUN으로 배포해 며칠 동안 판단 기록(Ticket 실행 기록)을 실제 장애 이력과 비교합니다.
4. 임계값을 조정한 뒤 `-LiveOption 1`로 다시 배포합니다.

## 8. 1~3안 비교

**감지와 경보는 같고, Case를 열기 전에 SRE Agent 판정을 기다리는지, 얼마나 기다리는지만 다릅니다.** 2026-12-13에 1안으로 확정했습니다.

| 의사결정 포인트 | 1안 즉시 Open | 2안 Agent Time limit | 3안 Agent 주도 |
|---|---|---|---|
| Case Open 전 Agent 대기 | 없음 | 최대 5분 | 판정까지 (제한 없음) |
| 오탐일 때 | Case가 열리고 Agent 권고로 메모 | Agent가 걸러 Case 없음 | Agent가 걸러 Case 없음 |
| Agent 조사 지연 시 | 영향 없음 | 5분에 자동 Open | Case 미오픈 |
| 이런 조건에 맞음 | 가장 짧은 SLA, 오탐 Case 감수 가능 | 시간 상한과 Case 품질이 모두 필요 | 기존 Agent.md, Skill.md의 판단을 우선 |

![실제 장애 시 소요 시간](docs/options-timeline.svg)

세 안은 같은 코드이고 배포 옵션 `-Options`와 대기 시간만 다릅니다. 대기 시간은 경보 시각부터 재므로 처리가 밀려도 늘어나지 않습니다.

**\*참고: 경보까지 약 3분의 구성** (장애 시작 → Action Group 실행)

| 단계 | 대략 시간 | 내용 |
|---|---|---|
| 메트릭 수집 | 1분 이내 | Foundry 요청 결과가 1분 단위 메트릭으로 도착 ([문서](https://learn.microsoft.com/azure/azure-monitor/logs/data-ingestion-time#azure-metrics-resource-logs-activity-logs)) |
| 임계값 도달 | 0~1분 | 최근 5분 합계가 임계값을 넘을 때까지 누적 |
| 평가 주기 | 0~1분 | 1분마다 평가 |
| Action Group 실행 | 수십 초 | 경보 Fired 기록 후 Case Opener 호출, 담당자 알림 |

Prod TPS가 높아도 수집과 평가 주기는 줄지 않아 하한은 약 2분입니다. 지연 경보는 진단 로그 수집이 더해져 3~5분입니다.

## 9. 2차 테스트 계획

**고객의 실제 장애 대응 Agent와 프로세스로 1안을 구체화합니다.**

1. **고객 코드 이관**: GCP에서 쓰는 장애 대응 Agent 구성(Agent.md, Skill.md, 연동 스크립트)을 `sre-agent/`에 반영
2. **실제 프로세스 적용**: 고객의 장애 등급, 연락 체계, Case 접수 기준을 Case Opener와 Ticket 규칙에 반영 ([7장](#7-production-적용-시-custom-항목))
3. **재검증**: 같은 시험 도구로 시나리오를 다시 돌려 경보, Case Open, Agent 권고 시간을 p95로 측정

## 기술 세부 사항

### A. 랩 구성 리소스

**리소스 그룹 `rg-sec-galaxy-image` (East US 2, Foundry EU는 Sweden Central)에 배포했습니다.** 종류별로 대표 이름 1개만 적었습니다.

| # | 구성요소 | 리소스 종류 | 대표 이름 | 개수 | 캡처 화면 예시 |
|---|---|---|---|---|---|
| - | Foundry 모델 | Foundry (AI Services) 계정, 모델 배포 | `aif-galaxy-us-…` / 배포 `galaxy-image`, ..etc | 계정 2 | 배포 목록 (gpt-image-2.5-flare) |
| 1 | 실제 이미지 프로브 | Logic App (Consumption) | `la-img-probe-us`, ..etc | 2 (시험 후 꺼 둠) | 실행 기록 |
| 2 | 가용성 테스트 | Application Insights, Standard test | `appi-galaxy-image` / `img-reach-us`, ..etc | 1 / 2 | 가용성 결과 |
| 3 | 메트릭 경보 | Azure Monitor 메트릭 경보 규칙 | `img-429-us`, `img-429crit-us`, ..etc | 26 (훈련 · 자체 감시 포함) | 경보 규칙 목록, 발생 경보 목록 |
| 4 | 로그 경보 | Log Analytics Workspace, 로그 경보 규칙 | `law-galaxy-image` / `img-latency-us`, `img-latcrit-us`, ..etc | 1 / 4 | 로그 쿼리 결과, 경보 조건 |
| 5 | 경보 통합 | Action Group | `ag-img-opener`, ..etc | 2 (Case Opener용, 담당자 메일용) | 알림 · 작업 목록 |
| 7 | Case Opener | Logic App (Consumption) | `la-img-opener-opt1`, ..etc | 1 (1안) | 실행 기록 (Sev 판정, Agent 대기) |
| 8 | 확인 · RCA | Azure SRE Agent, 대응 계획 | `sre-galaxy-image` / `img-case-signals` | 1 | 조사 스레드와 권고 회신 |
| 9 | Ticket | Logic App (Consumption) | `la-img-ticket-opt1`, ..etc | 1 (1안) | 실행 기록 (Support API 호출) |
| 10 | Support Case | Azure Support 요청 | `[TEST] [Sev A] Foundry image model degradation: us` | 시험마다 접수 후 닫음 | 지원 요청 목록 |

2안 · 3안 워크플로(`la-img-opener-opt2` 등)는 비교 시험 후 경보 연결을 끊고 남겨 두었습니다.

### B. 배포와 시험

**PowerShell 7, Azure CLI, 대상 구독의 리소스 및 역할 할당 권한이 필요합니다.** 설정은 main.bicep 기본값, `-ConfigFile`, 명령줄 순서로 덮어씁니다.

```powershell
# Production, DRY_RUN: Case를 열지 않고 판단만 기록
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json
```

```powershell
# Production, 실제 Case 접수
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -LiveOption 1 -SupportFile ./support.local.json
```

```powershell
# 랩 (2026-12-13 종합 테스트와 같은 설정, 실제 Case에 [TEST] 표시)
./scripts/deploy.ps1 -ConfigFile ./config/lab.json -LiveOption 1 -SupportFile ./support.local.json -TestNote 'TEST ONLY: please close.' -IncludeDrills
```

`-WhatIf`를 붙이면 아무것도 바꾸지 않고 변경 예정만 보여 줍니다. 이번 정리 후 랩에 실행해, 새로 추가한 실행 기록 전송 외에는 설명 문구만 바뀌는 것을 확인했습니다.

종합 테스트는 아래 스크립트로 돌렸습니다. 조건마다 실행 후 경보와 Case를 닫고, 규칙이 해소될 때까지 기다린 뒤 다음 조건으로 넘어갑니다.

```powershell
bash tests/option1-suite.sh ./out 3
```

| 경로 | 내용 |
|---|---|
| [config/](config/) | 배포 설정. `production.sample.json`(템플릿), `lab.json`(이번 랩) |
| [infra/](infra/) | Bicep. `main.bicep`(파라미터 · 신호 맵), `modules/`(엔드포인트, 계정 권한, 경보, Case Opener) |
| [logicapp/](logicapp/) | Case Opener, Ticket, 프로브 워크플로와 [인터페이스 설명](logicapp/README.md) |
| [sre-agent/](sre-agent/) | 조사 Agent와 Skill. 고객의 Agent.md, Skill.md를 옮길 위치 |
| [scripts/](scripts/) | `deploy.ps1`(전체 배포), `deploy-sre-agent.ps1`(Agent, Skill, 대응 계획) |
| [tests/](tests/) | 시험 도구 `drill.py`, 종합 시험 `option1-suite.sh`, 처음 설계(HTML) 비교용 워크플로 |

**비용**: SRE Agent는 조사하지 않아도 시간당 4 AAU가 과금되며, 중지가 아니라 **삭제해야** 멈춥니다. 프로브는 리전마다 하루 288장의 이미지를 만들며 `-DisableProbe`로 멈출 수 있습니다.

### C. SRE Agent에 남는 기록

**경보마다 만든 조사 스레드와, 거기서 뽑은 학습 내용이 Agent 안에 남아 다음 조사에 쓰입니다.** ([메모리](https://learn.microsoft.com/azure/sre-agent/memory), [보안 개요](https://learn.microsoft.com/azure/sre-agent/security-overview#data-residency))

| 기록 | 내용 | 보존 |
|---|---|---|
| 조사 스레드 | 경보별 조사 과정, 실행한 명령, RCA, 권고 회신(`GALAXY_VERDICT_V1`) | 직접 삭제할 때까지 |
| 세션 인사이트 (자동 학습) | 스레드가 30분 조용해지면 증상, 해결 단계, 원인을 요약해 색인 | 지속 |
| 메모리 · 지식 문서 | 사용자가 저장한 사실, 업로드한 Runbook과 Postmortem | 지속 |
| 실행 감사 로그 | 모든 `az` 명령을 Application Insights에 `AgentAzCliExecution` 이벤트로 기록 | Application Insights 보존 기간 |

랩의 훈련 스레드도 학습 대상입니다. 운영 전환 전에 훈련 스레드를 지우거나 별도 Agent로 시작하는 것이 안전합니다.

### D. 처음 설계(HTML)에서 보완한 점

**배포와 시험, 공식 문서 확인으로 10가지를 바꿨습니다.**

| 처음 설계 | 문제 | 설계안 | 근거 |
|---|---|---|---|
| US, UK endpoint | Flare가 UK 리전에 없음 | US + Sweden Central | [리전별 제공 모델](https://learn.microsoft.com/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability) |
| 리전 이중화로 여유 확보 | Global Standard 쿼터가 구독 단위로 합산되어 429에는 도움이 안 됨 | 429는 쿼터 증설과 함께 Sev 기준으로 판정 | [쿼터 문서](https://learn.microsoft.com/azure/foundry/openai/quotas-limits) |
| 가용성 테스트에 api-key | 키 인증을 끈 계정에서 사용 불가 | 프로브는 관리 ID, 가용성 테스트는 키 없이 401 확인 | 배포 확인 |
| 5xx와 가용률을 2종으로 계산 | 같은 원천이라 5xx만으로 Sev A가 됨 | 플랫폼 오류 1종으로 묶음 | 규칙 분석 |
| 가용성 테스트만 실패하면 Case 없음 | 게이트웨이가 멈추면 5xx도 기록되지 않아 큰 장애를 놓침 | 프로브 + 가용성 테스트면 Sev A | 규칙 분석 |
| 최근 10분에 시작한 경보만 결합 | 먼저 울린 경보가 빠져 A가 B로 낮아짐 | 지금 울리는 경보를 모두 결합 | 시험에서 확인 |
| Case Opener 동시 실행 1개 | Sev B 대기가 Sev A를 막음 | Case Opener는 병렬, Ticket만 1개씩 | 시험에서 414초 대기 |
| 시간 단위 ticket 이름으로 중복 방지 | 정시를 넘기면 2건, A와 B가 따로 열림 | 실행 이력으로 중복 차단, B→A 격상 | 시험에서 확인 |
| 고정 시간 대기 | Agent가 일찍 답해도 끝까지 기다림 | 10초마다 판정 조회, 대기는 경보 시각 기준 | 시험에서 확인 |
| Agent 조사 병합 (기본 3시간) | 경보별 판정을 구분할 수 없음 | 병합 끔, 판정에 경보 ID 포함, 해소된 경보 정리 | 시험에서 확인 |

### E. 이전 시험 (2026-12-10 ~ 12-11)

1~3안을 나란히 배포해 DRY_RUN으로 비교했고, 2안으로 실제 Sev B Case 1건을 접수했습니다. 이때 Agent가 승인이 필요한 로그 조회에서 멈춰 Skill을 고쳤습니다. 결과는 [검증 기록](docs/validation.md#이전-시험-2026-12-1012-11)에 있습니다.
