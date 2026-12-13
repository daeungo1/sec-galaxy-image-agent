# Galaxy Image 서비스 장애 대응 Agent Architecture

**목적**: Image 모델을 안정적으로 운영하도록 장애를 모니터링하고 긴급 대응하는 Agent 구성을 실제로 시험해, 가장 알맞은 아키텍처를 설계합니다.

**대상**: 고객 GCP의 Galaxy Image 앱이 호출하는 Microsoft Foundry `gpt-image-2.5-flare`. 앱은 텔레메트리를 보내지 않으므로 Azure 쪽 신호만 씁니다. 기준일 2026-12-11.

> [!IMPORTANT]
> **TL;DR**
> 1. **아키텍처**: 감시 신호 → Azure Monitor 경보 → Case Opener · SRE Agent → Azure Support 케이스
>    - 1-1. 감시 신호 4종: 이미지 프로브, 가용성 테스트, 메트릭, 로그
>    - 1-2. 판정: 신호 2종 이상 Sev A, 플랫폼 오류 · 지연 단독 Sev B, 429 케이스 제외
> 2. **1~3안 차이**: Case Open 전 Agent 대기 시간만 상이, Alert 약 3분 공통
>    - 2-1. Case Open 예상: 1안 3분 20초, 2안 · 3안 5분 20초(Agent 정상)
>    - 2-2. Agent 조사 지연 시: 2안 Time limit 5분 후 자동 Open, 3안 판정 전까지 미오픈
>    - 2-3. 의사결정 포인트: 속도 우선(1안), 시간 상한과 Case 품질 병행(2안), Agent 판단 우선(3안)
> 3. **실제 Flare 검증**: 경보부터 실제 Support 케이스 접수까지 전 과정 동작 확인
>    - 3-1. 429: 경보 3분 12초, 케이스 없음
>    - 3-2. 지연: Sev B 실제 케이스 접수, Support API 5초, SRE Agent 판정 144초
> 4. **다음 단계**: 1안 우선 적용, 고객 GCP 장애 대응 Agent 코드 기반 2차 테스트
>    - 4-1. 1안 Custom 구현 4종(프로브, Case Opener, Ticket, Agent Skill) 구체화
>    - 4-2. 2안 · 3안은 1안 운영 중 Agent 판정 정확도 확인 후 전환 검토

## 1. 아키텍처 설계안

**모든 신호를 Azure Monitor 경보로 모은 뒤, Case Opener와 SRE Agent에 동시에 보냅니다.** 그림은 우선 적용할 1안 기준이며, 2안과 3안은 ⑦ Case Opener의 대기 시간만 다릅니다. 진한 테두리와 `Custom` 표시는 직접 구현해야 하는 부분, 흰 상자는 Azure 기본 기능을 설정만 하는 부분입니다.

![아키텍처 설계안](docs/architecture.svg)

| # | 구성요소 | 기능 | 제품 | 구분 |
|---|---|---|---|---|
| 1 | 실제 이미지 프로브 | 반대 리전에서 5분마다 관리 ID로 이미지를 만들고, 2회 연속 실패하면 실패로 기록 | Logic App (Consumption) | **Custom** (워크플로) |
| 2 | 가용성 테스트 | 5개 지점에서 키 없이 요청. 401이 오면 게이트웨이는 정상 | Application Insights Standard test | 기본 기능 |
| 3 | 메트릭 | Foundry 5xx, 가용률, 429와 ①② 결과. 수집 지연 보통 1분 이내 | Azure Monitor Metrics | 기본 기능 |
| 4 | 로그 | Foundry 진단 로그로 지연(p95)과 원인 분석. 수집 지연 보통 1분 46초 | Log Analytics Workspace | 기본 기능 (진단 설정) |
| 5 | 경보 통합 | 메트릭 경보 1분, 로그 경보 1~5분(설계안 1분)마다 평가해 전달 | Azure Monitor 경보 규칙, Action Group | 기본 기능 (규칙 설정) |
| 6 | 담당자 알림 | 메일, SMS, 음성, Teams, Slack(웹훅). Case 관련 알림 시점은 1~3안에 따라 다름 | Action Group, Logic Apps | 메일 · SMS · 음성 기본 기능, Teams · Slack **Custom** |
| 7 | Case Opener | Sev를 판정하고 Case를 열 시점을 결정. 1안은 Sev A면 바로 ⑨로 | Logic App (Consumption) | **Custom** (워크플로) |
| 8 | 확인 · RCA | 경보를 직접 받아 읽기 전용으로 조사하고 판정을 회신. 조사 기록과 학습 내용은 Agent에 남음 ([D](#d-sre-agent에-남는-기록)) | Azure SRE Agent | 제품 기본, Skill · Response plan **Custom** |
| 9 | Ticket | 60분 안의 같은 장애는 1건으로, US와 EU 동시 장애도 1건으로, Sev B를 A로 격상 | Logic App (Consumption) | **Custom** (워크플로) |
| 10 | Support 케이스 | Sev A는 critical, Sev B는 moderate로 접수 | Azure Support API | 기본 기능 (API 호출) |

| 판정 | 조건 (같은 리전에서 지금 울리는 경보) | 처리 |
|---|---|---|
| Sev A | 프로브, 가용성 테스트, 플랫폼 오류 중 2종 이상 | Support 케이스 (critical) |
| Sev B | 플랫폼 오류 하나, 또는 지연 | Support 케이스 (moderate) |
| 케이스 없음 | 프로브만, 가용성 테스트만, 429 | 담당자 알림만 |

**1안 구현 범위 (Custom)**

| Custom 구현 | 1안에서 하는 일 | 2안 · 3안에서 추가되는 일 |
|---|---|---|
| ① 실제 이미지 프로브 | 반대 리전에서 이미지 생성 시험 | 같음 |
| ⑦ Case Opener | 신호 결합으로 Sev 판정, Sev A 즉시 ⑨ 호출 | Agent 판정 조회와 Time limit 대기 |
| ⑧ SRE Agent Skill · Response plan | Case 뒤 RCA, Sev 유지 · 하향 · 닫기 권고 | 판정 회신이 Case Open 조건이 됨 |
| ⑨ Ticket | 중복 차단, Sev B→A 격상, Support API 호출 | 같음 |
| ⑥ Teams · Slack 알림 | 선택 (메일 · SMS · 음성은 기본 기능) | 같음 |

## 2. 1~3안 시나리오

**감지와 경보는 같고, Case를 열기 전에 SRE Agent 판정을 기다리는지, 얼마나 기다리는지만 다릅니다.**

![1~3안 처리 흐름](docs/options-flow.svg)

| 의사결정 포인트 | 1안 즉시 Open | 2안 Agent Time limit | 3안 Agent 주도 |
|---|---|---|---|
| Case Open 전 Agent 대기 | 없음 | 최대 5분 | 판정까지 (제한 없음) |
| 오탐일 때 | Case가 열리고 사람이 닫음 | Agent가 걸러 Case 없음 | Agent가 걸러 Case 없음 |
| Agent 조사 지연 시 | 영향 없음 | 5분에 자동 Open | Case 미오픈 |
| Agent가 Sev를 올릴 수 있나 | 아니오 | 아니오 | 예 (B를 A로) |
| 사람이 할 일 | Case마다 Agent 권고를 보고 정리 | Time limit로 열린 Case만 확인 | Agent가 멈췄는지 따로 감시 |
| 이런 조건에 맞음 | 가장 짧은 SLA, 오탐 Case 감수 가능 | 시간 상한과 Case 품질이 모두 필요 | 기존 Agent.md, Skill.md의 판단을 우선 |

**우선 1안으로 진행합니다.** Case Open이 가장 빠르고 Agent 상태와 무관하며, Custom 구현 중 Agent 판정 대기 로직이 빠집니다. 1안에서 SRE Agent는 Case를 연 뒤 RCA와 Sev 조정 권고를 맡고, 그 판정이 충분히 정확하다고 확인되면 2안(Time limit) 전환을 검토합니다.

세 안은 같은 코드이고 배포 옵션 `-Options`와 Time limit 값만 다릅니다. Time limit은 경보 시각부터 재므로 처리가 밀려도 늘어나지 않습니다. 3안은 원래 Time limit이 없지만, 이 저장소는 방치되지 않도록 안전장치(기본 900초)를 둘 수 있게 했습니다.

## 3. 실제 장애 시 소요 시간 (Prod 추산)

**Alert까지 약 3분은 세 안이 같고, 그 뒤 Agent를 기다리는 시간이 Case Open 시점을 가릅니다.**

![실제 장애 시 소요 시간](docs/options-timeline.svg)

| 구간 | 랩 실측 | 추산에 쓴 값 | Prod에서 달라지는 점 |
|---|---|---|---|
| 장애 → Alert | 2분 37초~3분 37초 (5회), Flare 429는 3분 12초 | 3분 | 수집과 평가 주기가 정하므로 TPS가 커도 크게 줄지 않음. 임계값은 건수 대신 비율(%)로 |
| Alert → SRE Agent 결과 | 74~173초 (8회, Flare 지연 144초) | 2분 | 조회 방식이 같아 비슷함 |
| Agent 결과 → Case 기록 | 조회 10초 간격 + Ticket 약 5초 | 15초 | 같음 |
| Case 기록 → Support 접수 | 5초 (실제 케이스 1건) | 5초 | 같음 |
| Agent 조사 지연 | 2안 308초에 Open, 3안은 안전장치에서 Open | 2안 5분, 3안 미오픈 | 같음 |

프로브 신호가 있어야 Sev A가 되는 장애는 프로브가 5분마다 돌기 때문에 Alert가 최대 약 7분까지 늦어질 수 있습니다. 표본이 적으므로 운영 전에 p95로 다시 정하십시오.

**\*참고: Alert 약 3분의 구성** (장애 시작 → Action Group 실행)

| 단계 | 대략 시간 | 내용 |
|---|---|---|
| 메트릭 수집 | 1분 이내 | Foundry 요청 결과가 1분 단위 메트릭으로 Azure Monitor에 도착 ([문서](https://learn.microsoft.com/azure/azure-monitor/logs/data-ingestion-time#azure-metrics-resource-logs-activity-logs)) |
| Threshold 도달 | 0~1분 | 최근 5분 합계가 임계값(예: 5xx 2건, 429 5건 초과)을 넘을 때까지 오류 누적 |
| 평가 주기 | 0~1분 | 메트릭 경보 1분마다 평가 |
| Action Group 실행 | 수십 초 | 경보 Fired 기록 후 Case Opener 호출, SRE Agent 전달, 담당자 알림 |

- 합계는 실측(2분 37초~3분 37초, Flare 429는 3분 12초)이며, 단계별 시간은 문서와 설정 기준 추정입니다.
- Prod TPS가 높아도 수집과 평가 주기는 줄지 않아 하한은 약 2분입니다. 임계값을 비율(%)로 바꾸면 Threshold 도달 시간만 줄일 수 있습니다.
- 지연 경보는 15분 범위를 5분마다 평가해 실측 3분 53초~4분 49초로 더 깁니다.

## 4. 실제 Flare 시험 결과

**실제 Flare 모델로 429와 지연을 일으켰고, Sev B는 실제 Microsoft Support 케이스로 접수됐습니다.** 시험 기간에는 2안만 `dryRun=false`로 두고, 1안과 3안은 기록만 남겼습니다.

| 시험 | 방법 | Alert | SRE Agent | Case |
|---|---|---|---|---|
| 실제 429 | 이미지 요청 12개를 한 번에 보내 11개가 429 | 3분 12초 | 호출하지 않음 (설계대로) | 없음 (설계대로) |
| 실제 지연, 1차 | 지연 경보 임계값을 60초에서 3초로 낮춤. 실제 생성 시간은 7~9초 | 임계값 변경 후 4분 49초 | 승인이 필요한 로그 조회에서 멈춤 | Sev B Time limit(15분)에 **실제 케이스 접수** |
| 실제 지연, 2차 | 같은 방법, Agent Skill 수정 후 | 임계값 변경 후 3분 53초 | **144초에 판정 회신** (Sev B 유지) | 152초에 처리 완료. 같은 장애로 보고 중복 차단 (설계대로) |

**Case Open 정상 작동 확인**: 2안 Ticket 워크플로가 Azure Support API로 연 케이스의 접수 메일입니다. 제목의 `[TEST]`와 본문의 안내 문구로 시험 케이스임을 밝혔습니다.

![Case Open 정상 작동 확인](docs/images/case-open.png)

> [!NOTE]
> 1차 지연 시험에서 Agent는 `az monitor log-analytics query`를 실행하려다 Review 모드의 승인 대기로 멈췄습니다. Skill을 고쳐 승인이 필요 없는 메트릭 조회만 쓰게 했습니다. Agent가 멈출 수 있다는 점이 2안의 Time limit이 필요한 이유이기도 합니다.

DRY_RUN으로 진행한 시나리오별 결과(오탐, Agent 조사 지연, Sev B→A 격상, 자체 감시 등)는 [검증 기록](docs/validation.md)에 있습니다.

## 5. 운영 전에 정할 것

1. **1안 운영 기준과 2안 전환 조건.** 1안 Case에서 Agent 권고(유지, 하향, 닫기)와 실제 결과의 일치율을 쌓고, 2안으로 넘어갈 기준과 Time limit 값을 정합니다.
2. **임계값을 비율로.** Prod 트래픽 기준으로 5xx, 429, 지연 임계값을 정합니다.
3. **알림 채널과 시점.** 24시간 연락 수단, 안별 Case 알림 시점, 예비 리전 Case Opener 여부를 정합니다.
4. **Support 조건.** ProDirect, Premier, Unified 중 하나와, Ticket 워크플로에 구독 범위 Support Request Contributor 역할이 필요합니다.

## 6. 2차 테스트 계획

**1안을 우선 적용해, 고객의 실제 장애 대응 Agent로 프로세스를 검증하고 구체화합니다.**

1. **고객 코드 이관**: 현재 GCP에서 쓰는 장애 대응 Agent 구성 코드(Agent.md, Skill.md, 연동 스크립트)를 받아 `sre-agent/`에 반영. Review 모드에서 승인이 필요한 명령은 제외
2. **실제 프로세스 적용**: 고객의 장애 등급, 연락 체계, Case 접수 기준을 Case Opener와 Ticket 규칙에 반영
3. **1안 구체화**: Custom 구현 4종을 고객 환경에 맞추고, Case Open 알림 시점과 담당자의 사후 Sev 조정 절차를 확정
4. **재검증**: 1안으로 장애 시나리오를 다시 실행해 Alert, Case Open, Agent 권고 시간을 p95로 측정

## 기술 세부 사항

### A. 랩 구성 리소스

**리소스 그룹 `rg-sec-galaxy-image` (East US 2, Foundry EU는 Sweden Central)에 배포한 리소스입니다.** 종류별로 대표 이름 1개만 적었습니다.

| # | 구성요소 | 리소스 종류 | 대표 이름 | 개수 | 캡처 화면 예시 |
|---|---|---|---|---|---|
| - | Foundry 모델 | Foundry (AI Services) 계정, 모델 배포 | `aif-galaxy-us-…` / 배포 `galaxy-image`, ..etc | 계정 2 | 배포 목록 (gpt-image-2.5-flare) |
| 1 | 실제 이미지 프로브 | Logic App (Consumption) | `la-img-probe-us`, ..etc | 2 | 실행 기록 |
| 2 | 가용성 테스트 | Application Insights, Standard test | `appi-galaxy-image` / `img-reach-us`, ..etc | 1 / 2 | 가용성 결과 |
| 3 | 메트릭 경보 | Azure Monitor 메트릭 경보 규칙 | `img-5xx-us`, ..etc | 23 (훈련·자체 감시 포함) | 경보 규칙 목록, 발생 경보 목록 |
| 4 | 로그 | Log Analytics Workspace, 로그 경보 규칙 | `law-galaxy-image` / `img-latency-us`, ..etc | 1 / 2 | 로그 쿼리 결과, 경보 조건 (1분 평가) |
| 5 | 경보 통합 | Action Group | `ag-img-opener`, ..etc | 2 (Case Opener용, 담당자 메일용) | 알림 · 작업 목록 |
| 7 | Case Opener | Logic App (Consumption) | `la-img-opener-opt2`, ..etc | 3 (1~3안) | 실행 기록 (Sev 판정, Agent 대기) |
| 8 | 확인 · RCA | Azure SRE Agent, 대응 계획 | `sre-galaxy-image` / `img-case-signals` | 1 | 조사 스레드와 판정 회신 |
| 9 | Ticket | Logic App (Consumption) | `la-img-ticket-opt2`, ..etc | 3 (1~3안) | 실행 기록 (Support API 호출) |
| 10 | Support 케이스 | Azure Support 요청 | `[TEST] [Sev B] Foundry image model degradation: us` | 1 (시험 후 닫음) | 지원 요청 목록 |
| - | 비교용 | Logic App (Consumption) | `la-img-html-baseline` | 1 | 처음 설계(HTML) 비교용 |

### B. 처음 설계(HTML)에서 보완한 점

**배포와 시험, 공식 문서 확인으로 10가지를 바꿨습니다.**

| 처음 설계 | 문제 | 설계안 | 근거 |
|---|---|---|---|
| US, UK endpoint | Flare가 UK 리전에 없음 | US + Sweden Central | [리전별 제공 모델](https://learn.microsoft.com/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability) |
| 리전 이중화로 여유 확보 | Global Standard 쿼터가 구독 단위로 합산되어 429에는 도움이 안 됨 | 429는 Case 대신 쿼터 증설로 처리 | [쿼터 문서](https://learn.microsoft.com/azure/foundry/openai/quotas-limits) |
| 가용성 테스트에 api-key | 키 인증을 끈 계정에서 사용 불가 | 프로브는 관리 ID, 가용성 테스트는 키 없이 401 확인 | 배포 확인 |
| 5xx와 가용률을 2종으로 계산 | 같은 원천이라 5xx만으로 Sev A가 됨 | 플랫폼 오류 1종으로 묶음 | 규칙 분석 |
| 가용성 테스트만 실패하면 Case 없음 | 게이트웨이가 멈추면 5xx도 기록되지 않아 큰 장애를 놓침 | 프로브 + 가용성 테스트면 Sev A | 규칙 분석 |
| 최근 10분에 시작한 경보만 결합 | 먼저 울린 경보가 빠져 A가 B로 낮아짐 | 지금 울리는 경보를 모두 결합 | 시험에서 확인 |
| Case Opener 동시 실행 1개 | Sev B 대기가 Sev A를 막음 | Case Opener는 병렬, Ticket만 1개씩 | 시험에서 414초 대기 |
| 시간 단위 ticket 이름으로 중복 방지 | 정시를 넘기면 2건, A와 B가 따로 열림 | 실행 이력으로 60분 중복 차단, B→A 격상 | 시험에서 확인 |
| 고정 시간 대기 | Agent가 일찍 답해도 끝까지 기다림 | 10초마다 판정 조회, Time limit은 경보 시각 기준 | 시험에서 확인 |
| Agent 조사 병합 (기본 3시간) | 경보별 판정을 구분할 수 없음 | 병합 끔, 판정에 경보 ID 포함 | 시험에서 확인 |

<details><summary>처음 설계에 있지만 이번 시험에 넣지 않은 것</summary>

- **요청 수 급감 신호**: 고객의 실제 트래픽이 있어야 임계값을 정할 수 있습니다.
- **예비 리전 Case Opener**: 지금은 East US 2 한 곳에 있어, 이 리전 전체가 멈추면 Case가 자동으로 열리지 않습니다.
- **SMS, 음성, Teams 알림**: 담당자 번호와 채널이 필요합니다. 시험은 메일만 연결했습니다.
- **과거 장애 재현으로 Agent 판단 일치율 측정**: 고객의 장애 이력이 필요합니다.
</details>

### C. 배포와 시험

**PowerShell 7, Azure CLI, 대상 구독의 리소스 및 역할 할당 권한이 필요합니다.** 기본은 모든 안이 DRY_RUN입니다.

```powershell
./scripts/deploy.ps1 -Options 2 -NotifyEmail oncall@example.com
```

세 안을 나란히 비교하고, 그중 한 안만 실제 Support 케이스를 열게 하려면 다음과 같이 배포합니다. `support.local.json`에는 serviceId, problemClassificationId, 연락처를 넣습니다.

```powershell
./scripts/deploy.ps1 -Options 1,2,3 -IncludeDrills -LiveOption 2 -SupportFile ./support.local.json -TestNote 'TEST ONLY: please close.' -NotifyEmail oncall@example.com
```

훈련 명령은 `python tests/drill.py`를 실행하면 나옵니다.

> [!WARNING]
> 울리는 중인 경보 규칙을 끄면 그 경보가 해소되지 않고 남아 다음 판정의 증거로 집계됩니다. `drill.py rule <이름> off`는 남은 경보를 Closed로 바꾸는 작업까지 합니다.

| 경로 | 내용 |
|---|---|
| [infra/](infra/) | Foundry, 프로브, 경보, Case Opener Bicep |
| [logicapp/](logicapp/) | Case Opener, Ticket, 프로브 워크플로 |
| [sre-agent/](sre-agent/) | 조사 Agent와 Skill. 고객의 Agent.md, Skill.md를 옮길 위치 |
| [tests/](tests/) | 훈련 도구, 처음 설계(HTML) 비교용 워크플로 |

**비용**: SRE Agent는 조사하지 않아도 시간당 4 AAU가 과금되며, 중지가 아니라 **삭제해야** 멈춥니다. 프로브는 리전마다 하루 288장의 이미지를 만들며 `-DisableProbe`로 멈출 수 있습니다. 2026-12-11 시험 이후 랩의 프로브는 꺼 두었습니다.

### D. SRE Agent에 남는 기록

**경보마다 만든 조사 스레드와, 거기서 뽑은 학습 내용이 Agent 안에 남아 다음 조사에 쓰입니다.** ([메모리](https://learn.microsoft.com/azure/sre-agent/memory), [보안 개요](https://learn.microsoft.com/azure/sre-agent/security-overview#data-residency))

| 기록 | 내용 | 보존 |
|---|---|---|
| 조사 스레드 | 경보별 조사 과정, 실행한 명령, RCA, 판정 회신(`GALAXY_VERDICT_V1`) | 직접 삭제할 때까지 |
| 세션 인사이트 (자동 학습) | 스레드가 30분 조용해지면 증상, 해결 단계, 원인, 피할 점을 요약해 색인. 같은 리소스의 과거 장애를 먼저 참고 | 지속 |
| 메모리 · 지식 문서 | 사용자가 저장한 사실, 업로드한 Runbook과 Postmortem (`.md`, `.txt`) | 지속 |
| 실행 감사 로그 | 모든 `az` 명령을 Application Insights에 `AgentAzCliExecution` 이벤트로 기록 | Application Insights 보존 기간 |

- 원본 로그와 메트릭은 따로 복사하지 않고, 스레드 안의 요약과 일부 결과만 남습니다.
- 랩의 훈련 스레드도 학습 대상입니다. 운영 전환 전에 훈련 스레드를 지우거나 별도 Agent로 시작하는 것이 안전합니다.
- 고객의 과거 장애 Postmortem을 지식 문서로 올리면 2차 테스트의 Agent 판단 비교에 쓸 수 있습니다.
