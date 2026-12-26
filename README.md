# Galaxy Image 이미지 모델 장애 대응 Agent

**아키텍처 설계 · 테스트 종합 가이드 · PoC 개발 표준 구성** · 기준일 2026-12-26

Microsoft Foundry 이미지 모델(`gpt-image-2.5-flare`)의 장애를 Azure에서 감지하고, 심각도(Sev)를 판정해 **Microsoft Support Case를 자동으로 여는** 표준 구성입니다. 1~3안을 비교 시험한 뒤 1안으로 확정하고 실제 Support Case로 검증했습니다. 고객은 이 저장소를 fork해 자기 환경 값과 경보 기준을 넣고 서비스 오픈을 준비합니다.

> [!IMPORTANT]
> **TL;DR**
> 1. **[고객 리소스 구성 가이드 (PoC)](docs/poc-guide.md)**: 고객 Azure에 이 구성을 올려 1차 PoC 검증까지 가는 순서. 기준 정리 → 설정 파일 → DRY_RUN 배포 → 훈련 경보 검증 → 실제 리소스 시험 → 실제 Case
>    - 1-1. 단계마다 [배포 가이드](docs/deployment-guide.md), [경보 기준 바꾸기](docs/alert-criteria.md), [Custom 가이드](docs/customization.md)로 이어짐
> 2. **표준 아키텍처 (1안 확정)**: 1~3안 비교 시험 결과로 1안 확정. 이 구성으로 고객 환경에서 서비스 오픈을 준비
>    - 2-1. Azure Monitor 경보 → Case Opener(Sev A~C 판정) → Ticket(Support Case 바로 Open) → Slack 보고
>    - 2-2. SRE Agent(필수)가 지침 · Skill로 재검증해 사후 반영 (유지 · 하향 · 닫기 검토). 사람이 정한 Sev도 같은 기준으로 재검증
>    - 2-3. 오탐 관리의 핵심은 Alert rule 기준. Alert rule, Case Opener, Agent Skill이 같은 기준 파일을 씀
> 3. **시험 결과**: 실제 Support Case로 9개 조건 모두 규칙 Sev대로 바로 Open (2026-12-14), 최신 코드 DRY_RUN 종합 시험 9/9 판정과 경보 기준 파일 구조의 실제 Case 접수 확인 (2026-12-21), 실제 Slack 채널 보고와 실제 Case 접수 · Agent 회신까지 한 번에 확인 (2026-12-26)
>    - 3-1. Sev A는 경보 후 4~5초, Sev B · C는 13~18초. 오탐은 Agent가 걸러 닫기 검토 메모 · C 하향. 장애 Case를 잘못 내리거나 닫은 경우 0
>    - 3-2. PoC에서 보완할 2건: 동시 2종 경보의 Sev A 판정, 같은 규칙 반복 경보의 Agent 재조사 ([6장](#6-운영-전에-정할-것) 7 · 8번)
> 4. **고객 환경에 맞출 부분** (표준 구성에서 바꾸는 곳)
>    - 4-1. **경보 기준**: [config/alert-criteria.json](config/alert-criteria.json). Sev 단계 · 임계값 · 담당자 호출 규칙 ([경보 기준 바꾸기](docs/alert-criteria.md))
>    - 4-2. **환경 값**: `config/production.local.json`. 기존 Foundry 계정 · 모델 배포 · Log Analytics · 리전, 담당자(`onCall`), Slack 채널
>    - 4-3. **Support 접수**: `support.local.json` (Sev A critical은 전화번호 필수), 고객 우선순위(P1–P4) ↔ Azure 심각도 대응
>    - 4-4. **보고 채널**: 고객 Slack 봇과 채널. 앱 매니페스트로 봇을 만들고 토큰 · 채널 ID를 넣음 ([Slack 연동 가이드](docs/slack-setup.md))
>    - 4-5. **Agent 판단**: [sre-agent/](sre-agent/README.md)의 지침 · Skill에 고객 Runbook 반영 (권고 줄 형식은 유지)
> 5. **오픈 준비 순서**: 고객 리소스에 DRY_RUN 배포 → 실제 리소스 시험으로 기준 조정 → 실제 Case(`-LiveOption 1`) → 서비스 오픈
>    - 5-1. 운영 전에 정할 것은 [6장](#6-운영-전에-정할-것), 단계별 명령은 [배포 가이드](docs/deployment-guide.md), 바꿀 위치 전체는 [Custom 가이드](docs/customization.md)와 코드의 `CUSTOMIZE:` 표시

> [!TIP]
> **처음 받았다면** [고객 리소스 구성 가이드 (PoC)](docs/poc-guide.md)부터 보세요. 자세한 배포 순서는 [배포 가이드](docs/deployment-guide.md)에 있습니다. 경보 기준을 고객 기준으로 바꿀 때는 [경보 기준 바꾸기](docs/alert-criteria.md)를 봅니다. 준비물, 만들어지는 리소스, Alert rule 목록과 기본값, 연락 대상(담당자 · Support 연락처 · Case 보고) 설정, DRY_RUN → 실제 Case 순서가 한 문서에 있습니다.

> [!NOTE]
> Sev 기준, 임계값, 장애 시나리오, 연락처는 **검증용 Sample**입니다. 서비스 오픈 전에 고객의 장애 등급, 실제 트래픽, 연락 체계에 맞춰 위 4번 항목을 다시 정합니다.

### 저장소 구성과 쓰는 법

**장애 대응 워크플로를 정의하고 랩에서 검증한 샘플입니다. 고객은 fork해서 자기 Azure 환경에 맞게 고쳐 씁니다.** 고객 환경 값은 설정 파일에, 구조 변경은 코드의 `CUSTOMIZE:` 표시 지점(`git grep -n "CUSTOMIZE:"`)에서 합니다. 순서와 함께 바꿔야 하는 곳은 [Fork 후 Custom 가이드](docs/customization.md)에 있습니다.

```text
sec-galaxy-image-agent/
├─ config/        alert-criteria.json (경보 기준, 모든 환경 공통), 환경 값 JSON     → config/README.md
├─ infra/         Bicep. 경보, Case Opener · Ticket · Notifier, 프로브, 가용성 테스트 → infra/README.md
├─ logicapp/      워크플로 정의 JSON (Case Opener, Ticket, Notifier, 프로브)와 인터페이스 → logicapp/README.md
├─ sre-agent/     SRE Agent 지침과 Skill (Alert Rule과 같은 Sev 표)                  → sre-agent/README.md
├─ scripts/       deploy.ps1, deploy-sre-agent.ps1, alert-criteria.ps1 (기준 검사), check-slack.ps1 → scripts/README.md
├─ slack/         Slack 봇 앱 매니페스트                                            → docs/slack-setup.md
├─ tests/         계약 테스트(CI), 랩 시험 도구 (drill.py, lab-harness, 처음 설계 비교) → tests/README.md
├─ docs/          PoC · 배포 · 경보 기준 · Slack · Custom 가이드, 아키텍처 SVG, 검증 기록  → docs/README.md
├─ support.example.json   Support 연락처 템플릿 (support.local.json으로 복사, 커밋 금지)
└─ notify.example.json    Slack 토큰 · 웹후크 · 보고 메일 주소 템플릿 (notify.local.json으로 복사, 커밋 금지)
```

## 1. 아키텍처 설계안

**모든 신호를 Azure Monitor 경보로 모아 Case Opener와 SRE Agent에 동시에 보냅니다.** 1~3안 모두 이 구성을 공유합니다. 진한 테두리는 직접 구현한 부분, 흰 상자는 Azure 기본 기능입니다.

![아키텍처](docs/architecture.svg)

| 역할 | 구성요소 | 구현 |
|---|---|---|
| 감지 | 실제 이미지 프로브, 가용성 테스트, Foundry 메트릭 · 진단 로그, 경보 규칙 | Azure 기본 기능 (프로브만 Custom) |
| 판정 | **Case Opener**: 같은 리전 경보를 묶어 Sev A/B/C 결정, 바로 Case Open | Logic App, Custom |
| 재검증 | **Azure SRE Agent**(필수): Alert Rule과 같은 Sev 표로 실제 신호인지 확인하고 권고 회신. 지침과 Skill은 `sre-agent/` 폴더에서 배포 때 업로드 | 제품 기본, 지침 · Skill Custom |
| 기준 | **경보 기준 파일** `config/alert-criteria.json`: Alert rule 임계값 · 담당자 호출, Case Opener Sev 판정, Agent Skill Sev 표를 한 번에 정함 | 설정 파일, Custom |
| 접수 | **Ticket**: Support Case 생성 · Sev 조정 · 메모, 리전별 중복 차단 | Logic App, Custom |
| 보고 | **Notifier**: 결정마다 Slack(Case 첫 보고는 채널, 이후는 스레드)과 메일(Office 365 Outlook 연결)로 보고, Google Chat 등 웹후크 | Logic App, Custom |

<details>
<summary><b>구성요소 상세 (10개)</b></summary>

| # | 구성요소 | 기능 | 제품 | 구분 |
|---|---|---|---|---|
| 1 | 실제 이미지 프로브 | 반대 리전에서 5분마다 관리 ID로 이미지를 만들고, 2회 연속 실패하면 실패로 기록 | Logic App (Consumption) | **Custom** |
| 2 | 가용성 테스트 | 5개 지점에서 키 없이 요청. 401이 오면 게이트웨이는 정상 | Application Insights Standard test | 기본 기능 |
| 3 | 메트릭 | Foundry 요청 결과(5xx, 429, 가용률)와 ①② 결과. 수집 지연 보통 1분 이내 | Azure Monitor Metrics | 기본 기능 |
| 4 | 로그 | Foundry 진단 로그로 지연(p95)과 원인 분석, Case Opener · Ticket 판단 기록 보존 | Log Analytics Workspace | 기본 기능 (진단 설정) |
| 5 | 경보 통합 | 메트릭 · 로그 경보를 1분마다 평가해 전달 | Azure Monitor 경보 규칙, Action Group | 기본 기능 (규칙 설정) |
| 6 | 담당자 알림 | 메일, SMS, 음성 / Case 보고: 모델 정보와 Support 요청 번호를 담아 Slack 채널에 첫 보고, 격상 · 하향 · Agent 확인은 같은 스레드에. 같은 보고를 메일로도(Sev A 열기 · 격상은 중요도 높음). 열기 · 격상은 텍스트 웹후크(Google Chat 등)에도 | Action Group / Logic App (Notifier) | 기본 기능 / **Custom** |
| 7 | Case Opener | 같은 리전의 경보를 묶어 Sev A/B/C 판정, 즉시 ⑨로. Agent 권고는 열린 Case에 사후 반영. 해소된 경보 정리 | Logic App (Consumption) | **Custom** |
| 8 | 재검증 · RCA | 경보를 직접 받아 읽기 전용으로 조사. Alert Rule과 같은 Sev 표로 실제 신호만 남겨 Sev를 다시 계산하고 권고(`open`, `downgrade_b`, `downgrade_c`, `no_case`)를 회신 | Azure SRE Agent | 제품 기본, Skill · Response plan **Custom** |
| 9 | Ticket | Support Case 접수, 리전별 중복 차단, Sev 격상 · 하향(엔지니어가 맡아 거절되면 메모로 대신하고 담당자 경보), 닫기 검토 메모 | Logic App (Consumption) | **Custom** |
| 10 | Support Case | Sev A는 critical(전화번호 필수), Sev B는 moderate, Sev C는 minimal | Azure Support API | 기본 기능 (API 호출) |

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

## 2. 1~3안 비교와 1안 선택

**Case를 열기 전에 SRE Agent 판정을 얼마나 기다리는지만 다른 세 안을 비교 시험한 뒤, 1안을 선택했습니다.** 감지와 경보는 같고, 세 안은 같은 코드에서 배포 옵션 `-Options`와 대기 시간만 다릅니다.

### 2-1. 1~3안 설계

![1~3안 처리 흐름](docs/options-flow.svg)

| 의사결정 포인트 | 1안 즉시 Open | 2안 Agent Time limit | 3안 Agent 주도 |
|---|---|---|---|
| Case Open 전 Agent 대기 | 없음 | 최대 5분 | 판정까지 (제한 없음) |
| 오탐일 때 | Case가 열리고 Agent 권고로 메모 | Agent가 걸러 Case 없음 | Agent가 걸러 Case 없음 |
| Agent 조사 지연 시 | 영향 없음 | 5분에 자동 Open | Case 미오픈 |
| 이런 조건에 맞음 | 가장 짧은 SLA, 오탐 Case 감수 가능 | 시간 상한과 Case 품질이 모두 필요 | 기존 Agent.md, Skill.md의 판단을 우선 |

대기 시간은 경보 시각부터 재므로 처리가 밀려도 늘어나지 않습니다.

### 2-2. 비교 시험 (2026-12-10~11)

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

### 2-3. 1안 선택

**2026-12-13, Case Open 속도와 안정성을 우선해 1안으로 확정했습니다.** 1안의 단점인 오탐 Case는 Agent 권고로 사후에 처리합니다.

| 판단 기준 | 1안 즉시 Open | 2안 · 3안 (Case 전 Agent 대기) | 근거 |
|---|---|---|---|
| Case Open 속도 | 경보 후 수 초 | Agent 판정까지 1분 반 이상, Agent 조사 지연 시 5~10분 | 비교 시험 |
| Agent 장애 · 결함의 영향 | 없음 (Case는 규칙으로 열림) | Case 누락 · Sev 하향 위험. 2안은 Time limit로 상한, 3안은 상한 없음 | 비교 시험 Sev A 1·2회차 |
| 오탐 처리 | Case가 열린 뒤 Agent 권고로 하향 · 닫기 검토 메모 | Case를 열기 전에 걸러냄 | 비교 시험 오탐 시나리오 |

![실제 장애 시 소요 시간](docs/options-timeline.svg)

- **1안의 단점 보완**: Agent 권고가 오면 Ticket이 같은 Case에 자동 반영합니다 (`downgrade_b` · `downgrade_c` → 그 Sev로 하향 + 메모, `no_case` → 닫기 검토 메모).
- **2안 전환 여지**: 같은 코드라 배포 옵션만 바꾸면 됩니다. 1안 운영 중 Agent 권고와 실제 결과의 일치율을 쌓아 판단합니다 ([6장](#6-운영-전에-정할-것)).

## 3. 1안 장애 처리 흐름

**Alert Rule에 걸리면 Sev A · B · C로 바로 Case를 열고, SRE Agent의 재검증 결과는 열린 Case에 사후 반영합니다.**

![장애 처리 흐름 (1안)](docs/option1-flow.svg)

| 단계 | 처리 | 담당 |
|---|---|---|
| 1. Sev 판정 | 같은 리전에서 울리는 경보를 묶어 아래 Sev 표로 판정 | Case Opener |
| 2. 즉시 Case Open | Sev A critical, Sev B moderate, Sev C minimal | Ticket |
| 3. 재검증 | 신호마다 실제인지 확인하고, 실제 신호만으로 같은 표에서 Sev를 다시 계산 | SRE Agent |
| 4. 사후 반영 | 같은 Sev는 유지, 낮은 Sev는 하향 + 메모, 실제 신호가 없으면 닫기 검토 메모 | Ticket |
| 격상 | 같은 장애의 다음 경보가 더 높은 Sev로 판정되면 같은 Case를 격상 | Case Opener, Ticket |
| 5. 보고 | 열기 · 격상 · 하향 · 닫기 검토 · Agent 확인마다 Slack 스레드와 메일로 보고. DRY_RUN 판단도 `[DRY_RUN]`으로 보고 | Notifier |

| Sev | 조건 (5분, 같은 리전, Sample) | Case |
|---|---|---|
| **A** | 429 10건 초과 · 지연 p95 15초 초과(2건 이상) · 서로 다른 신호 2종 동시 | critical |
| **B** | 429 5건 초과 · 지연 p95 10초 초과(2건 이상) · 5xx 1건 이상 중 1종 | moderate |
| **C** | 실제 이미지 프로브 또는 가용성 테스트만 실패 | minimal |

이 표와 숫자는 [config/alert-criteria.json](config/alert-criteria.json)의 Sample 기준이며 고객 기준으로 이 파일 하나를 고칩니다([경보 기준 바꾸기](docs/alert-criteria.md)). 트래픽이 많은 운영 환경은 5xx · 429를 건수 대신 **비율(%)과 최소 요청 수**로 판정합니다(`useRateAlerts`). 리전마다 장부가 따로라 us와 eu 장애가 동시에 나도 각자 Case가 열립니다.

**Alert Rule과 SRE Agent 정렬**: Case는 Alert Rule로 열리므로, Agent가 자기 기준으로 Sev를 정하면 Case와 권고가 어긋납니다. Agent 지침과 Skill에 Alert Rule과 같은 Sev 표를 넣고, Agent는 **신호가 실제인지만** 판단하도록 바꿨습니다.

| 항목 | 이전 | 지금 |
|---|---|---|
| Agent 역할 | 증상을 보고 자체 판단 (예: 429가 한도를 넘어도 정상 응답이 남아 있으면 하향) | Alert Rule 신호가 실제인지 확인하고, 같은 Sev 표로 다시 계산 |
| Sev 상향 | 판단 기준 없음 | 하지 않음. 더 높은 Sev는 Alert Rule이 울릴 때 Case Opener가 격상 |
| 권고 값 | `open`, `downgrade`, `no_case` | `open`(유지), `downgrade_b`, `downgrade_c`, `no_case`(닫기 검토) |
| 기준을 바꿀 때 | Alert Rule만 변경 | Alert Rule, Case Opener, Agent Skill의 Sev 표를 함께 변경 ([Skill](sre-agent/skills/image-incident-triage/SKILL.md)) |

오탐을 줄이는 핵심은 **Alert Rule 기준**입니다. Agent는 잘못 울린 신호를 걸러 Case를 낮추거나 닫기 검토를 요청할 뿐, 기준 자체를 대신하지 않습니다.

## 4. 실제 Case 종합 테스트

**바꾼 1안(Sev A~C 즉시 Open, Agent 사후 반영)을 랩에 다시 배포하고, 실제 트래픽과 훈련 · 오탐 규칙으로 9개 조건을 실제 Microsoft Support Case로 검증했습니다.** 2026-12-14에 조건마다 1회 실행했고, 시험 Case는 제목에 `[TEST]`를 붙여 실행 직후 닫았습니다.

![실제 Case 종합 테스트 결과](docs/test-results.svg)

- **규칙대로 바로 Open**: 9개 조건 모두 규칙 Sev로 Case가 열렸습니다. Sev A는 경보 후 4~5초, Sev B · C는 13~18초입니다.
- **격상**: 같은 장애에서 더 높은 Sev 경보가 오면 새 Case 없이 같은 Case를 격상했습니다 (3회, 4~13초).
- **오탐 처리**: 오탐 규칙만 울리면 닫기 검토 메모, 실제 신호와 섞이면 오탐만 빼고 Sev C로 하향했습니다 (권고 후 6~8초).
- **Agent 정렬**: 실제 장애 경보에는 모두 유지 권고를 냈습니다. 이전 Skill의 자체 판단 하향(예: A-429를 B로)은 더 이상 나오지 않았습니다.
- **남은 점**: Agent가 조사하지 않은 경우가 1회 있었습니다. 1안에서는 Case가 이미 규칙대로 열려 있어 영향이 없습니다.
- 실행별 기록은 [검증 기록](docs/validation.md)에 있습니다.

<details>
<summary><b>이전 시험 (2026-12-13, Sev B는 Agent 확인 뒤 Open하던 구조)</b></summary>

6개 조건을 3회씩 실행해 18회 중 16회가 기대대로 판정됐고, 실제 Case 19건을 접수한 뒤 모두 닫았습니다. 이때 Sev B는 Agent 권고를 기다려 경보 후 약 2분에 열렸습니다. 이 결과를 바탕으로 Sev A~C 모두 바로 여는 지금 구조로 바꿨습니다.

![실제 Case 종합 테스트 결과 (2026-12-13)](docs/test-results-2026-12-13.svg)

</details>

<details>
<summary><b>Case 접수 화면</b></summary>

Ticket 워크플로가 Azure Support API로 연 Case의 접수 메일입니다.

![Case Open 정상 작동 확인](docs/images/case-open.png)

</details>

<details>
<summary><b>테스트로 찾아 보완한 점 (8건)</b></summary>

| # | 증상 | 원인 | 보완 |
|---|---|---|---|
| 1 | Sev A Case 접수 거절 | Support API는 critical Case에 연락처 전화번호를 요구 ([문서](https://learn.microsoft.com/azure/templates/microsoft.support/2024-04-01/supporttickets#contactprofile)) | 연락처에 전화번호 추가. 그래도 거절되면 moderate로 대신 접수하고 제목에 `[Sev A, filed as B]` 표시. 배포 시 번호가 없으면 경고 |
| 2 | 같은 규칙이 다시 울리면 Agent가 조사하지 않음 | SRE Agent는 같은 규칙의 반복 경보를 기존 조사에 합침. 앞 경보가 **해소(Resolved)** 상태면 재조사 없이 합쳐짐 ([문서](https://learn.microsoft.com/azure/sre-agent/azure-monitor-alerts)) | Case Opener가 해소된 경보를 Closed로 바꿔 다음 경보가 새 조사가 되게 함 |
| 3 | 2번 처리가 403으로 실패 | 구독 경로의 경보 상태 변경은 구독 범위 권한이 필요 | 리소스 그룹 경로로 호출해 리소스 그룹 범위 Monitoring Contributor로 충분하게 함 |
| 4 | Case는 열렸는데 실행 기록은 실패 | Support Case 접수는 비동기. 응답이 늦으면 확인 조회가 "없음"을 받고, 재시도는 "이미 있음"을 받음 | 접수 실패로 보이면 Case가 실제로 있는지 최대 6회 조회한 뒤 판단. 대체 접수가 중복 Case를 만들지 않음 |
| 5 | 평범한 요청 1건으로 지연 Sev B Case 접수 | 분당 1건 수준이면 5분 창의 표본이 5개라 느린 요청 1건(10.3초)이 곧 p95 | 기준 초과 요청 2건 이상 조건 추가 (Sev A와 같은 방식) |
| 6 | 5xx 훈련 경보가 울리지 않음 | 울리는 중에 끈 규칙은 해소되지 않아, 다시 켜도 새 경보를 내지 않음 | 켜고 끄지 않아도 저절로 해소되는 훈련 규칙 `img-drill-5xx-us`로 교체 |
| 7 | 장애 1건에 Case 2건 (Sev A, 8분 뒤 Sev B) | 랩의 중복 차단 5분이 Sev B 대기 8분보다 짧아, 대기를 마친 Sev B 신호가 Sev A Case를 찾지 못함 | Sev A~C를 모두 바로 여는 지금 구조에서는 생기지 않음. 중복 차단이 Agent 대기보다 짧으면 늦은 권고가 반영되지 않으므로 배포 시 경고 |
| 8 | Sev B Case에 Agent가 "B로 하향" 권고 | Agent가 Incident 제목의 경보 등급 `[Sev1]`을 Case Sev A로 오인 | Skill과 지침에 둘의 구분 명시. Case Opener는 규칙 Sev보다 높지 않은 하향 권고를 유지로 처리 |

그 밖에, 요청을 한꺼번에 보내 429를 만들면 통과된 요청이 줄을 서서 지연 Sev A까지 함께 울렸습니다. **실제 용량 부족 장애에서는 429와 지연이 같이 오므로 Sev A(2종 동시)로 판정된다**는 뜻이기도 합니다. 시험에서는 429만 보려고 요청을 하나씩 보냈습니다.

</details>

## 5. Production 적용

**리소스 구성과 코드는 Production 기준으로 준비했습니다.** 경보 기준은 [config/alert-criteria.json](config/alert-criteria.json)에, 환경 값은 [config/production.sample.json](config/production.sample.json)을 복사한 파일에 모았습니다.

| 준비된 것 | 고객 환경에 맞춰 바꿀 것 |
|---|---|
| 기존 Foundry 계정 · Log Analytics 연결 (다른 구독 가능) | 경보 기준 파일: Sev 단계 · 임계값 · 담당자 호출 (고객 SLA, 실제 TPS 기준, 비율 권장) |
| 판단 기록을 Log Analytics에 보존 | Alert Rule 추가 · 변경 |
| 관리 ID와 최소 권한 | Agent 판단 규칙 (고객 지침 INSTRUCTIONS.md, Skill.md) |
| DRY_RUN → 실제 Case 단계 전환 | Case 내용, 알림 채널, 연락처 |
| Slack · 메일 보고, 비율 경보, 계약 테스트(CI) | Slack 채널, 보고 메일 주소, 비율 기준값 |

**적용 순서**

1. **설정**: 경보 기준은 `config/alert-criteria.json`(고친 뒤 `scripts/alert-criteria.ps1 -Write`), 계정 ID · 배포 이름 · 담당자(`onCall`) · Slack 채널은 환경 설정 파일, Support 연락처와 전화번호는 `support.local.json`
2. **DRY_RUN 배포**: Case를 열지 않고 판단만 기록, 며칠간 실제 장애 이력과 비교
3. **조정 후 실제 적용**: 기준 파일을 맞춘 뒤 `-LiveOption 1`로 다시 배포

단계별 명령과 확인 방법은 [배포 가이드](docs/deployment-guide.md)에, 바꿀 위치와 함께 고쳐야 하는 파일은 [Fork 후 Custom 가이드](docs/customization.md)에 정리했습니다.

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
| 설정 분리 | 기본값 < 경보 기준 파일 < 환경 설정 파일(`-ConfigFile`) < 명령줄. 연락처는 `support.local.json`, Slack 토큰 · 보고 메일 주소는 `notify.local.json`, 모두 커밋 제외 |
| Agent 읽기 범위 | 설정 파일의 고객 Foundry 계정과 작업 영역에 읽기 권한을 자동 부여 (다른 구독 가능) |
| Case 보고 | Slack 채널 첫 보고 + 스레드 갱신. Case ↔ 스레드 연결은 Notifier 실행 기록이라 Storage가 필요 없음 (Storage 공용 네트워크 차단 정책에도 동작) |
| 메일 보고 | Office 365 Outlook 연결. Azure Communication Services Email은 2026-10-23 이후 만든 리소스에서 쓸 수 없어(서비스 종료 예정) 제외. 연결은 메일함 소유자가 포털에서 한 번 승인 |
| 계약 테스트 | 경보 이름 ↔ 신호 맵 ↔ Case Opener ↔ Skill이 어긋나거나, Skill Sev 표가 경보 기준 파일과 다르면 CI가 실패 ([test_contracts.py](tests/test_contracts.py), `alert-criteria.ps1 -Check`) |

**바꿀 것**

| 항목 | 이 저장소 (Sample) | Production에서 할 일 |
|---|---|---|
| Sev 기준 · 임계값 | [3장](#3-1안-장애-처리-흐름)의 429 건수, 지연 초, 2종 결합 | 고객 장애 등급과 SLA, 실제 TPS · 지연 기준선으로 [alert-criteria.json](config/alert-criteria.json)의 `sev`, `thresholds` 설정. 트래픽이 많으면 `useRateAlerts`로 비율(%) 판정 |
| Alert Rule | 429 · 지연 · 5xx · 프로브 · 가용성 ([alerts.bicep](infra/modules/alerts.bicep)) | 기준 변경은 기준 파일로. 새 규칙은 [main.bicep](infra/main.bicep) 신호 맵에도 등록 (빠지면 Case Opener가 무시, [경보 기준 바꾸기 4장](docs/alert-criteria.md#4-코드를-고쳐야-하는-경우)) |
| 장애 시나리오 | 429, 지연, 5xx(훈련) 6종 | 고객 장애 이력과 Postmortem으로 재정의 |
| Agent 판단 | 이 저장소의 Skill과 Agent 지침 | 고객 지침과 Skill을 `sre-agent/agents/INSTRUCTIONS.md`, `sre-agent/skills/`에 옮기되 권고 줄 형식(`GALAXY_VERDICT_V1`)은 유지 ([계약](logicapp/README.md#agent-권고-줄)) |
| 대기 시간 | Agent 권고 대기 8분, 중복 차단 5분 (랩) | Agent 권고 대기 15분, 중복 차단 60분. **중복 차단은 Agent 대기보다 길게** (늦은 권고도 같은 Case에 반영) ([4장](#4-실제-case-종합-테스트) "테스트로 찾아 보완한 점" 7번) |
| Case 내용 · 알림 | 시험용 `[TEST]` 제목, 메일, Slack(설정 시) | 실제 서비스 정보와 영향 범위, SMS · 음성 · Slack 채널 등 고객 연락 체계 |
| 프로브 대상 | 앱과 같은 배포 | 사용률이 높으면 프로브 전용 작은 배포(`probeDeploymentName`). 앱 배포의 429를 정상으로 보는 문제를 피함 |

</details>

## 6. 운영 전에 정할 것

| # | 결정 사항 | 배경 |
|---|---|---|
| 1 | Sev C 범위 | 지금은 프로브나 가용성 테스트만 실패해도 Sev C(minimal) Case를 엶. 담당자 알림만으로 둘지 결정 |
| 2 | 지연 경보 보완 | 진단 로그 기반 경보가 1회 울리지 않음. 메트릭 기반 경보와 함께 두는 방안 검토 ([문서](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-troubleshoot-log#a-log-search-alert-didnt-fire-when-it-should-have)) |
| 3 | 연락 체계 | critical Case용 전화번호, 24시간 연락 수단. **Case 보고 채널은 Slack으로 결정** ([Slack 연동 가이드](docs/slack-setup.md)로 봇 생성) |
| 4 | 2안 전환 기준 | 1안 운영에서 Agent 권고 정확도를 쌓은 뒤 Case 전 Agent 대기(2안) 여부 결정 |
| 5 | Slack에서 Case 조작 | **사람이 정한 Sev는 규칙 Sev와 같이 다룸으로 결정**: SRE Agent가 지침 · Skill 기준으로 재검증해 유지 · 하향 · 닫기 검토를 반영. 스레드 멘션 수신기(Slack 서명 검증용 Azure Functions)는 다음 단계 |
| 6 | 고객 우선순위(P1–P4) ↔ Azure 심각도 | 고객이 Alert rule과 함께 결정. 지금은 Sev A critical, B moderate, C minimal ([Ticket](logicapp/case-ticket.json) `Create_support_ticket`, `Raise_severity`, `Lower_severity`에서 바꿈) |
| 7 | 동시 2종 경보의 Sev A 보완 | 12-21 시험에서 3초 간격으로 울린 두 경보가 서로를 아직 경보 목록에서 보지 못해 Sev A 대신 B로 기록됨 (12-14에는 A로 격상). Agent 대기 중 경보 목록을 한 번 더 읽어 격상하는 보완을 PoC에서 적용 ([검증 기록](docs/validation.md#종합-시험-2026-12-21-dry_run)) |
| 8 | 같은 규칙 반복 경보의 Agent 재조사 | 해소된 경보를 닫아도 SRE Agent가 1시간 안의 같은 규칙 반복 경보를 앞 조사에 합친 사례 5건 (12-21). Case는 규칙 Sev로 유지되어 안전하나, 반복 장애에서 하향 · 닫기 권고가 늦을 수 있음. 실제 리소스 시험에서 빈도를 보고 대응 계획 설정 조정 검토 |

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
# 랩 (2026-12-14 종합 테스트와 같은 설정, 실제 Case에 [TEST] 표시)
./scripts/deploy.ps1 -ConfigFile ./config/lab.json -LiveOption 1 -SupportFile ./support.local.json -TestNote 'TEST ONLY: please close.' -IncludeDrills
```

`-WhatIf`를 붙이면 아무것도 바꾸지 않고 변경 예정만 보여 줍니다. 이번 정리 후 랩에 실행해, 새로 추가한 실행 기록 전송 외에는 설명 문구만 바뀌는 것을 확인했습니다.

종합 테스트는 아래 스크립트로 돌렸습니다. 조건마다 실행 후 경보와 Case를 닫고, 규칙이 해소될 때까지 기다린 뒤 다음 조건으로 넘어갑니다.

```powershell
bash tests/option1-suite.sh ./out 3
```

| 경로 | 내용 |
|---|---|
| [config/](config/README.md) | 배포 설정. `production.sample.json`(템플릿), `lab.json`(이번 랩) |
| [infra/](infra/README.md) | Bicep. `main.bicep`(파라미터 · 신호 맵), `modules/`(엔드포인트, 계정 권한, 경보, Case Opener) |
| [logicapp/](logicapp/) | Case Opener, Ticket, 프로브 워크플로와 [인터페이스 설명](logicapp/README.md) |
| [sre-agent/](sre-agent/README.md) | 조사 Agent 지침(INSTRUCTIONS.md)과 Skill. 고객의 지침, Skill.md를 옮길 위치 |
| [scripts/](scripts/README.md) | `deploy.ps1`(전체 배포), `deploy-sre-agent.ps1`(Agent, Skill, 대응 계획) |
| [tests/](tests/README.md) | 시험 도구 `drill.py`, 종합 시험 `option1-suite.sh`, 처음 설계(HTML) 비교용 워크플로 |

**비용**: SRE Agent는 조사하지 않아도 시간당 4 AAU가 과금되며, 중지가 아니라 **삭제해야** 멈춥니다. 프로브는 리전마다 하루 288장의 이미지를 만들며 `-DisableProbe`로 멈출 수 있습니다. 전체 월비용은 [참고 추정치](#참고-추정치-월비용)에 있습니다.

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
<summary><b>E. PoC 다음 단계 (실제 리소스 시험 → Prod)</b></summary>

1. **고객 경보 기준 반영**: 최신 고객 기준을 `config/alert-criteria.json`에 넣고 `scripts/alert-criteria.ps1 -Write` ([경보 기준 바꾸기](docs/alert-criteria.md))
2. **고객 Agent 구성 이관**: 고객의 지침 · Skill · 연동 스크립트를 `sre-agent/agents/INSTRUCTIONS.md`, `sre-agent/skills/`에 반영 (권고 줄 형식 유지)
3. **실제 프로세스 적용**: 연락 체계(`onCall`, Slack 봇), Support 심각도 대응(P1–P4)을 설정 파일과 Ticket 규칙에 반영
4. **재검증**: 같은 시험 도구(`tests/option1-suite.sh`, `tests/lab-harness`)로 경보, Case 접수, Agent 권고 시간을 다시 측정

</details>

## 참고 추정치: 월비용

**Flare 1000 PTU를 사용률 90%로 쓸 때, 이 아키텍처의 리소스 비용은 여유를 두고 월 약 108만 원입니다.** 모델(PTU) 비용은 뺐습니다. 단가는 [Azure 소매 가격 API](https://prices.azure.com/api/retail/prices)의 KRW, eastus2 정가(2026-12-14 조회)이고, 계약 할인과 VAT는 뺐습니다. 사용량은 실제보다 크게 잡았습니다.

| 리소스 | 산정 근거 (여유 포함) | 월비용 (원) |
|---|---|---:|
| SRE Agent 상시 비용 | 4 AAU × 730시간 = 2,920 AAU × ₩134.24 ([요금](https://learn.microsoft.com/azure/sre-agent/pricing-billing)). Agent가 있는 동안 고정 | 392,000 |
| SRE Agent 조사 비용 | 경보 조사 월 100건 × 건당 20 AAU(문서 예시 약 12 AAU) + 채팅 · RCA 500 AAU = 2,500 AAU | 336,000 |
| Log Analytics 수집 | 월 35 GB × ₩3,705. 요청 로그 28 GB(아래 요청 수의 큰 쪽) + 실행 · 가용성 로그. 30일 보관은 수집 요금에 포함 | 130,000 |
| 가용성 테스트 (Standard) | 2개 × 5개 위치 × 5분 주기 = 월 87,600회 × ₩0.6712 | 59,000 |
| Blob 장기 보관 | 내보내기 월 70 GB × ₩134.24 + 1년 누적 840 GB × ₩24.70 + 쓰기 트랜잭션 | 36,000 |
| 로그 경보 | 지연 · 지연 심각 × US/EU = 4개, 1분 주기 × ₩4,027.2 | 17,000 |
| Logic App (Consumption) | 프로브 월 17,500회 + 경보 월 500회 가정 ≈ 월 15만 동작. Notifier(메일 커넥터 포함)는 경보 수만큼이라 1,000원 미만 | 10,000 |
| 메트릭 경보 | 18개 중 10개 무료, 8개 × ₩134.24 | 2,000 |
| Action Group, Foundry 계정, Log Analytics 작업 영역 | 리소스 자체 비용 없음 (이메일 · 웹훅 알림은 무료 범위) | 0 |
| 소계 | | 982,000 |
| 예비비 10% | 경보 · 조사 횟수 증가, 로그 증가 | 98,000 |
| **합계** | | **약 1,080,000** |

- **요청 수**: [PTU 산정 문서](https://learn.microsoft.com/azure/foundry/openai/how-to/provisioned-throughput-sizing#estimate-ptus-for-image-model) 기준 1 PTU = 정규화 1,200 TPM이고, 90%면 분당 정규화 108만 토큰입니다.
  - 문서 예시 크기 이미지(출력 7,024 토큰): 분당 약 26건, 월 약 112만 건
  - 작은 이미지(출력 약 300 토큰): 분당 약 540건, 월 약 2,360만 건. **로그는 이 큰 쪽으로 잡았습니다**
- **랩 측정값**: 요청 로그 1건 약 1.2 KB, Case Opener 실행 1회 약 95 동작 (2026-12-07~14).
- **PTU는 사용률과 무관**: 배포한 PTU만큼 과금되고 사용률은 요청 수와 로그 양에만 영향을 줍니다. 프로브 이미지(월 약 1.75만 장)도 PTU 안에서 처리됩니다.
- **비율 경보를 켜면**(`useRateAlerts`): 로그 경보 6개(3종 × 2리전) 월 약 24,000원이 늘고, 꺼지는 건수 메트릭 경보만큼 조금 줄어듭니다.
- 빠진 비용: 모델(PTU), Microsoft Support 계약(Unified 등), 네트워크 전송, 고객 Log Analytics의 다른 데이터.

<details>
<summary><b>로그 보관 방안: Log Analytics 30일 + Blob 장기 보관</b></summary>

**Log Analytics는 30일을 그대로 두고, 데이터 내보내기 규칙으로 Blob에 장기 보관하는 방안입니다.** 비용 산정용 가이드이며, 이 저장소 코드에는 포함하지 않았습니다. 운영 배포 때 고객 표준(Storage 정책, 보관 기간)에 맞춰 추가합니다.

| 항목 | 내용 |
|---|---|
| Log Analytics 30일 | 31일까지는 수집 요금에 포함이라 줄여도 비용이 같습니다. 최소값도 4일입니다 ([보존 문서](https://learn.microsoft.com/azure/azure-monitor/logs/data-retention-configure)) |
| 내보내는 테이블 | `AzureDiagnostics`: Foundry 요청 · 감사 로그, Case Opener · Ticket 실행 기록. Application Insights 테이블(가용성 결과, Agent 감사 이벤트)은 [내보내기 미지원](https://learn.microsoft.com/azure/azure-monitor/logs/logs-data-export)이라 Log Analytics에만 남습니다 |
| 저장 위치 | 작업 영역과 같은 리전의 Storage(Premium 불가), 테이블별 컨테이너 `am-<테이블>`, 5분 단위 JSON Lines |
| 보관 기간 | Storage 수명 주기 규칙으로 기간(예: 365일)이 지나면 삭제. Append Blob은 삭제 동작만 지원합니다 ([수명 주기 문서](https://learn.microsoft.com/azure/storage/blobs/lifecycle-management-policy-structure#rules)) |
| 계층 | 내보내기는 **Append Blob**으로 씁니다. 접근 계층(Cool, Cold)은 Block Blob에만 적용돼 Hot 단가(₩24.70/GB)로 계산했습니다. Cold(₩4.83/GB)와의 차이는 1년 누적 840 GB 기준 월 약 1.7만 원입니다 |
| 보안 | 공개 접근 차단, 공유 키 비활성화(Entra ID 인증만), TLS 1.2. 내보내기는 신뢰할 수 있는 Azure 서비스로 접근 |
| 기존 작업 영역 | 규칙은 작업 영역에 만들고(작업 영역당 최대 10개), 배포 계정에 Log Analytics Contributor가 필요합니다. Storage는 작업 영역 리전에 둡니다 |
| 다른 방법 | 진단 설정에 Storage 대상을 더하면 ₩335.6/GB(Platform Logs)로 내보내기 규칙(₩134.24/GB)보다 비쌉니다 |

</details>
