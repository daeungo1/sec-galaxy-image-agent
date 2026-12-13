# Galaxy Image 이미지 모델 장애 대응 Agent

**아키텍처 설계 · 테스트 종합 가이드** · 기준일 2026-12-13

Microsoft Foundry 이미지 모델(`gpt-image-2.5-flare`)의 장애를 Azure에서 감지하고, 심각도(Sev)를 판정해 **Microsoft Support Case를 자동으로 여는** 구성입니다. 처음 설계를 검증해 1~3안을 만들고, 비교 시험 뒤 1안으로 확정해 실제 Support Case로 검증했습니다.

> [!IMPORTANT]
> **TL;DR**
> 1. **진행 흐름**: 처음 설계 검토 → 1~3안 설계 · 비교 시험 → 1안 확정 → 실제 Case 시험 → Production 준비
> 2. **1~3안 비교 → 1안 확정**: Case 전 Agent 대기 방식만 다른 세 안 중, Case가 가장 빠르고 Agent 상태와 무관한 1안 선택
>    - 2-1. 1안의 단점(오탐 Case)은 Agent 권고로 사후 하향 · 닫기 검토 메모
> 3. **1안 검증**: 실제 Support Case로 18회 시험, 16회 기대대로 판정
>    - 3-1. Sev A는 경보 후 3~9초, Sev B는 약 2분에 Case 접수
> 4. **Production 준비**: 고객의 기존 Foundry 계정에 연결, 기준값은 설정 파일에서 Custom, 운영 전 결정 4건

> [!NOTE]
> Sev 기준, 임계값, 장애 시나리오는 **검증용 Sample**입니다. Production에서는 고객의 장애 등급, 실제 트래픽, 연락 체계에 맞춰 다시 정합니다.

## 진행 흐름 한눈에

**앞의 세 단계에서 방식을 정하고, 뒤의 세 단계에서 1안을 실제로 검증해 운영할 수 있게 정리했습니다.**

![진행 흐름](docs/journey.svg)

| 단계 | 시기 | 한 일 | 결과 | 자세히 |
|---|---|---|---|---|
| 1. 처음 설계 검토 | 출발점 | 고객 HTML 설계를 실제로 배포해 확인 | 리전, 인증, 중복 차단 등 10가지 보완 | [1장](#1-아키텍처) |
| 2. 1~3안 설계 | 설계 | Case 전 Agent 대기 방식을 3가지로 설계 | 같은 코드, 배포 옵션만 다름 | [2장](#2-13안-설계와-비교-시험) |
| 3. 비교 시험 | 12-10~11 | 세 안을 나란히 배포해 같은 경보로 비교 | 결함 5건 수정, 2안으로 실제 Case 1건 | [2장](#2-13안-설계와-비교-시험) |
| 4. 1안 확정 | 12-13 | 속도, Agent 장애 영향, 오탐 처리 비교 | 1안 | [3장](#3-1안-확정) |
| 5. 실제 Case 시험 | 12-13 | 6개 조건 × 3회, 실제 Support Case 접수 | 18회 중 16회 기대대로, 보완 7건 | [5장](#5-실제-case-종합-테스트) |
| 6. Production 준비 | 12-13 | 기존 계정 연결, 설정 분리, 판단 기록 보존 | DRY_RUN → 실제 Case 단계 전환 | [6장](#6-production-적용) |

## 1. 아키텍처

**모든 신호를 Azure Monitor 경보로 모아 Case Opener와 SRE Agent에 동시에 보냅니다.** 1~3안 모두 이 구성을 공유합니다. 진한 테두리는 직접 구현한 부분, 흰 상자는 Azure 기본 기능입니다.

![아키텍처](docs/architecture.svg)

| 역할 | 구성요소 | 구현 |
|---|---|---|
| 감지 | 실제 이미지 프로브, 가용성 테스트, Foundry 메트릭 · 진단 로그, 경보 규칙 | Azure 기본 기능 (프로브만 Custom) |
| 판정 | **Case Opener**: 같은 리전 경보를 묶어 Sev A/B 결정 | Logic App, Custom |
| 조사 | **Azure SRE Agent**: 읽기 전용으로 조사하고 권고 회신 | 제품 기본, Skill만 Custom |
| 접수 | **Ticket**: Support Case 생성 · Sev 조정 · 메모, 중복 차단 | Logic App, Custom |

<details>
<summary><b>구성요소 상세 (10개)</b></summary>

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

</details>

<details>
<summary><b>처음 설계(HTML)에서 바꾼 점 (10가지)</b></summary>

**배포와 시험, 공식 문서 확인으로 바꿨습니다.**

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

</details>

## 2. 1~3안 설계와 비교 시험

**감지와 경보는 같고, Case를 열기 전에 SRE Agent 판정을 기다리는지, 얼마나 기다리는지만 다른 세 안을 설계했습니다.** 세 안은 같은 코드이며 배포 옵션 `-Options`와 대기 시간만 다릅니다.

![1~3안 처리 흐름](docs/options-flow.svg)

| 의사결정 포인트 | 1안 즉시 Open | 2안 Agent Time limit | 3안 Agent 주도 |
|---|---|---|---|
| Case Open 전 Agent 대기 | 없음 | 최대 5분 | 판정까지 (제한 없음) |
| 오탐일 때 | Case가 열리고 Agent 권고로 메모 | Agent가 걸러 Case 없음 | Agent가 걸러 Case 없음 |
| Agent 조사 지연 시 | 영향 없음 | 5분에 자동 Open | Case 미오픈 |
| 이런 조건에 맞음 | 가장 짧은 SLA, 오탐 Case 감수 가능 | 시간 상한과 Case 품질이 모두 필요 | 기존 Agent.md, Skill.md의 판단을 우선 |

대기 시간은 경보 시각부터 재므로 처리가 밀려도 늘어나지 않습니다.

### 비교 시험 (2026-12-10~11)

**세 안을 나란히 배포하고 같은 경보를 보내 결과를 비교했습니다.** 12-10은 판단만 기록하는 DRY_RUN(`gpt-image-2`로 대신), 12-11은 실제 Flare 트래픽으로 2안만 실제 Support Case를 열었습니다. 시간은 경보부터 Case 기록까지입니다.

| 시나리오 | 1안 | 2안 | 3안 | 보여 준 점 |
|---|---|---|---|---|
| Sev A (프로브 + 플랫폼 오류), 3회 | **3회 모두 A**, 4~7초 | 1회 누락, 2회 B, 3회 A (84초) | 1회 누락, 2회 B, 3회 A (86초) | 2·3안은 Agent 결함이 곧 Case 누락 · 하향. 결함 수정 후 통과 |
| Sev B 뒤에 Sev A | A, 4초 | B 133초 → 같은 Case를 A로 격상 | B 135초 → A로 격상 | 세 안 모두 Case 1건으로 처리 |
| 오탐 (정상 트래픽에 경보) | A, 5초 + 정리 권고 | Case 없음 | Case 없음 | 2·3안은 오탐을 Case 전에 걸러냄 |
| Agent 조사 지연 (대응 계획 끔) | A, 6초 | A, 308초 (Time limit) | A, 603초 (랩 안전장치) | 1안만 Agent 상태와 무관 |
| 프로브만 실패 | Case 없음 | Case 없음 | Case 없음 | 세 안 모두 통과 |
| 실제 Flare 지연 (12-11) | 기록만 | **실제 Sev B Case 접수** | 기록만 | Agent가 멈춰 Time limit에 접수. Skill 수정 후 144초에 권고 회신 |

<details>
<summary><b>비교 시험에서 찾아 고친 결함 (5건)</b></summary>

| # | 결함 | 수정 |
|---|---|---|
| 1 | 먼저 울린 경보의 `no_case` 권고가 뒤이은 Sev A까지 취소 | `open`은 연관 경보 어느 것의 권고든 받고, `downgrade` · `no_case`는 그 경보 자신의 권고만 받음 |
| 2 | 오래 울리던 경보를 Sev 판정과 Agent 조사가 놓침 | 시작 시각과 관계없이 지금 울리는 경보를 모두 셈. Agent 조회 명령을 Skill에 필수로 명시 |
| 3 | 프로브의 권한 오류(401)가 장애 증거로 집계 | 400 · 401 · 403 · 404는 장애 증거에서 제외하고 담당자에게 따로 알림 |
| 4 | 빠르게 끝나는 오류 응답이 지연 p95를 낮춤 | HTTP 200 응답만 집계 |
| 5 | 꺼 둔 규칙의 경보가 계속 증거로 남음 | 규칙을 끌 때 남은 경보를 Closed로 정리 |

12-11 실제 Flare 시험에서는 Agent가 사람 승인이 필요한 로그 조회 명령에서 멈췄습니다. Skill에서 그 명령을 금지하고 프로브 메트릭을 쓰게 한 뒤, 같은 시험에서 144초에 권고를 회신했습니다. 상세는 [검증 기록](docs/validation.md#이전-시험-2026-12-1012-11)에 있습니다.

</details>

## 3. 1안 확정

**2026-12-13, Case Open 속도와 안정성을 우선해 1안으로 확정했습니다.** 1안의 단점인 오탐 Case는 Agent 권고로 사후에 처리합니다.

| 판단 기준 | 1안 즉시 Open | 2안 · 3안 (Case 전 Agent 대기) | 근거 |
|---|---|---|---|
| Case Open 속도 | 경보 후 수 초 | Agent 판정까지 1분 반 이상, Agent 조사 지연 시 5~10분 | 비교 시험 |
| Agent 장애 · 결함의 영향 | 없음 (Case는 규칙으로 열림) | Case 누락 · Sev 하향 위험. 2안은 Time limit로 상한, 3안은 상한 없음 | 비교 시험 Sev A 1·2회차 |
| 오탐 처리 | Case가 열린 뒤 Agent 권고로 하향 · 닫기 검토 메모 | Case를 열기 전에 걸러냄 | 비교 시험 오탐 시나리오 |

![실제 장애 시 소요 시간](docs/options-timeline.svg)

- **1안의 단점 보완**: Agent 권고가 오면 Ticket이 같은 Case에 자동 반영합니다 (`downgrade` → Sev B 하향 + 메모, `no_case` → 닫기 검토 메모).
- **2안 전환 여지**: 같은 코드라 배포 옵션만 바꾸면 됩니다. 1안 운영 중 Agent 권고와 실제 결과의 일치율을 쌓아 판단합니다 ([7장](#7-운영-전에-정할-것)).

## 4. 1안 장애 처리 흐름

**Sev A는 기다리지 않고 Case를 열고, Agent 권고는 사후에 반영합니다.** Sev B는 Agent가 장애를 확인한 뒤 엽니다.

![장애 처리 흐름 (1안)](docs/option1-flow.svg)

| Sev | 조건 (5분, Sample) | Case |
|---|---|---|
| **A** | 429 10건 초과 · 지연 p95 15초 초과(2건 이상) · 신호 2종 동시 | critical, 즉시 |
| **B** | 429 5건 초과 · 지연 p95 10초 초과(2건 이상) · 5xx 1건 이상 | moderate, Agent 확인 후 |
| 없음 | 프로브 또는 가용성 테스트만 실패 | 없음 (담당자 알림) |

## 5. 실제 Case 종합 테스트

**확정한 1안을 실제 트래픽으로 장애를 일으켜 실제 Microsoft Support Case로 검증했습니다.** 시험 Case는 제목에 `[TEST]`를 붙이고 실행 직후 닫았습니다.

![실제 Case 종합 테스트 결과](docs/test-results.svg)

- **빗나간 2회**: 지연 경보가 울리지 않은 1회(원인 미확인), Agent가 조사하지 않아 Case가 없던 1회
- **시험 중 보완 7건**: Critical 접수 조건, Agent 재조사, 비동기 접수 등. 모두 코드에 반영 (아래 상세)
- 실행별 기록은 [검증 기록](docs/validation.md)에 있습니다.

<details>
<summary><b>Case 접수 화면</b></summary>

Ticket 워크플로가 Azure Support API로 연 Case의 접수 메일입니다.

![Case Open 정상 작동 확인](docs/images/case-open.png)

</details>

<details>
<summary><b>테스트로 찾아 보완한 점 (7건)</b></summary>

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

</details>

## 6. Production 적용

**리소스 구성과 코드는 Production 기준으로 준비했습니다.** 고객별로 바꿀 값은 설정 파일 하나([config/production.sample.json](config/production.sample.json))에 모았습니다.

| 준비된 것 | 고객 환경에 맞춰 바꿀 것 |
|---|---|
| 기존 Foundry 계정 · Log Analytics 연결 (다른 구독 가능) | Sev 기준 · 임계값 (고객 SLA, 실제 TPS 기준, 비율 권장) |
| 판단 기록을 Log Analytics에 보존 | Alert Rule 추가 · 변경 |
| 관리 ID와 최소 권한 | Agent 판단 규칙 (고객 Agent.md, Skill.md) |
| DRY_RUN → 실제 Case 단계 전환 | Case 내용, 알림 채널, 연락처 |

**적용 순서**

1. **설정**: 계정 ID, 배포 이름, 임계값은 설정 파일에, 연락처와 전화번호는 `support.local.json`에 입력
2. **DRY_RUN 배포**: Case를 열지 않고 판단만 기록, 며칠간 실제 장애 이력과 비교
3. **조정 후 실제 적용**: 임계값을 맞춘 뒤 `-LiveOption 1`로 다시 배포

<details>
<summary><b>Production 준비 · Custom 항목 상세</b></summary>

**준비된 것**

| 항목 | 내용 |
|---|---|
| 기존 Foundry 계정 연결 | `regions[].accountId`에 고객 계정 ID를 넣으면 새 계정을 만들지 않고, 진단 설정과 프로브 권한만 계정 쪽 리소스 그룹에 추가 (다른 구독도 가능) |
| 기존 Log Analytics | `existingWorkspaceId`로 고객 작업 영역 사용, 비우면 새로 생성 |
| 판단 기록 보존 | Case Opener · Ticket 실행 기록을 Log Analytics로 전송 (누가 언제 무엇을 판단했는지) |
| 최소 권한 | 모든 워크플로가 관리 ID. 경보 조회 · 닫기는 리소스 그룹 범위, Support는 Ticket 워크플로 하나만 구독 범위 |
| 안전한 전환 | 기본 DRY_RUN(판단만 기록) → `-LiveOption 1`로 실제 Case. 랩 전용 훈련 규칙은 기본 제외 |
| 설정 분리 | 기본값 < 설정 파일(`-ConfigFile`) < 명령줄. 연락처는 `support.local.json`, 둘 다 커밋 제외 |

**바꿀 것**

| 항목 | 이 저장소 (Sample) | Production에서 할 일 |
|---|---|---|
| Sev 기준 · 임계값 | [4장](#4-1안-장애-처리-흐름)의 429 건수, 지연 초, 2종 결합 | 고객 장애 등급과 SLA, 실제 TPS · 지연 기준선으로 `thresholdOverrides` 설정. 건수 대신 비율(%) 권장 |
| Alert Rule | 429 · 지연 · 5xx · 프로브 · 가용성 ([alerts.bicep](infra/modules/alerts.bicep)) | 규칙 추가 · 변경 시 [main.bicep](infra/main.bicep)의 신호 맵에도 등록 (빠지면 Case Opener가 무시) |
| 장애 시나리오 | 429, 지연, 5xx(훈련) 6종 | 고객 장애 이력과 Postmortem으로 재정의 |
| Agent 판단 | 이 저장소의 Skill과 Agent 지침 | 고객 Agent.md, Skill.md를 `sre-agent/`에 옮기되 권고 줄 형식(`GALAXY_VERDICT_V1`)은 유지 ([계약](logicapp/README.md#agent-권고-줄)) |
| 대기 시간 | Sev B 8분, 중복 차단 5분 (랩) | Sev B 15분, 중복 차단 60분. **중복 차단은 Sev B 대기보다 길게** ([5장](#5-실제-case-종합-테스트) "테스트로 찾아 보완한 점" 7번) |
| Case 내용 · 알림 | 시험용 `[TEST]` 제목, 메일 | 실제 서비스 정보와 영향 범위, SMS · 음성 · Teams 등 고객 연락 체계 |

</details>

## 7. 운영 전에 정할 것

| # | 결정 사항 | 배경 |
|---|---|---|
| 1 | Agent가 회신하지 않을 때 Sev B 처리 | 지금은 대기 끝에 경보가 남아 있을 때만 접수. 시험 중 그사이 경보가 해소되어 Case가 없던 경우 1회 |
| 2 | 지연 경보 보완 | 진단 로그 기반 경보가 1회 울리지 않음. 메트릭 기반 경보와 함께 두는 방안 검토 ([문서](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-troubleshoot-log#a-log-search-alert-didnt-fire-when-it-should-have)) |
| 3 | 연락 체계 | critical Case용 전화번호, 24시간 연락 수단, 알림 채널 |
| 4 | 2안 전환 기준 | 1안 운영에서 Agent 권고 정확도를 쌓은 뒤 Case 전 Agent 대기(2안) 여부 결정 |

## 부록

<details>
<summary><b>A. 장애 시작부터 경보까지 약 3분인 이유</b></summary>

| 단계 | 대략 시간 | 내용 |
|---|---|---|
| 메트릭 수집 | 1분 이내 | Foundry 요청 결과가 1분 단위 메트릭으로 도착 ([문서](https://learn.microsoft.com/azure/azure-monitor/logs/data-ingestion-time#azure-metrics-resource-logs-activity-logs)) |
| 임계값 도달 | 0~1분 | 최근 5분 합계가 임계값을 넘을 때까지 누적 |
| 평가 주기 | 0~1분 | 1분마다 평가 |
| Action Group 실행 | 수십 초 | 경보 Fired 기록 후 Case Opener 호출, 담당자 알림 |

Prod TPS가 높아도 수집과 평가 주기는 줄지 않아 하한은 약 2분입니다. 지연 경보는 진단 로그 수집이 더해져 3~5분입니다.

</details>

<details>
<summary><b>B. 배포 방법과 저장소 구성</b></summary>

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

</details>

<details>
<summary><b>C. 랩 구성 리소스</b></summary>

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

</details>

<details>
<summary><b>D. SRE Agent에 남는 기록</b></summary>

**경보마다 만든 조사 스레드와, 거기서 뽑은 학습 내용이 Agent 안에 남아 다음 조사에 쓰입니다.** ([메모리](https://learn.microsoft.com/azure/sre-agent/memory), [보안 개요](https://learn.microsoft.com/azure/sre-agent/security-overview#data-residency))

| 기록 | 내용 | 보존 |
|---|---|---|
| 조사 스레드 | 경보별 조사 과정, 실행한 명령, RCA, 권고 회신(`GALAXY_VERDICT_V1`) | 직접 삭제할 때까지 |
| 세션 인사이트 (자동 학습) | 스레드가 30분 조용해지면 증상, 해결 단계, 원인을 요약해 색인 | 지속 |
| 메모리 · 지식 문서 | 사용자가 저장한 사실, 업로드한 Runbook과 Postmortem | 지속 |
| 실행 감사 로그 | 모든 `az` 명령을 Application Insights에 `AgentAzCliExecution` 이벤트로 기록 | Application Insights 보존 기간 |

랩의 훈련 스레드도 학습 대상입니다. 운영 전환 전에 훈련 스레드를 지우거나 별도 Agent로 시작하는 것이 안전합니다.

</details>

<details>
<summary><b>E. 2차 테스트 계획</b></summary>

1. **고객 코드 이관**: 고객의 장애 대응 Agent 구성(Agent.md, Skill.md, 연동 스크립트)을 `sre-agent/`에 반영
2. **실제 프로세스 적용**: 고객의 장애 등급, 연락 체계, Case 접수 기준을 설정 파일과 Ticket 규칙에 반영
3. **재검증**: 같은 시험 도구로 경보, Case 접수, Agent 권고 시간을 다시 측정

</details>
