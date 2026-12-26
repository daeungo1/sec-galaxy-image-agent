# 검증 기록

> [!IMPORTANT]
> - 2026-12-14에 1안을 **Sev A~C 즉시 Open, Agent 사후 반영** 구조로 바꿔 랩에 다시 배포하고, 9개 조건을 실제 Support Case로 1회씩 시험했습니다. Case 9건을 열었고 모두 닫았습니다.
> - 같은 날 SRE Agent 지침과 Skill을 Alert Rule의 Sev 표에 맞췄습니다. Agent는 신호가 실제인지 확인하고, 같은 표로 Sev를 다시 계산해 권고합니다.
> - 429와 지연은 실제 `gpt-image-2.5-flare` 트래픽, 5xx · 프로브는 훈련 규칙, 오탐은 정상 응답에 울리는 smoke 규칙으로 일으켰습니다.
> - Sev 기준과 시나리오는 랩 검증용 Sample입니다. 랩은 Agent 대기 8분(운영 15분), 중복 차단 5분(운영 60분)으로 돌렸습니다.
> - 이전 구조(Sev B는 Agent 확인 뒤 Open)의 2026-12-13 기록과 1~3안 비교(2026-12-10~11)는 아래에 있습니다.
> - **2026-12-26 실제 Slack 연동 시험**: 실제 Slack 채널로 9단계 보고를 확인하고, `[TEST]` Case 1건을 실제로 열어 Slack 첫 보고(23초)와 Agent 확인 답글까지 확인한 뒤 닫았습니다(아래 첫 절).
> - **2026-12-21 종합 시험 (DRY_RUN)**: 지침 분리 · Slack 보고 · 리전별 장부를 넣은 최신 코드로 9개 조건을 다시 돌렸습니다. Case 판정은 9/9 규칙 Sev대로 4~17초에 기록됐고, 경보 기준 파일 구조로 바꾼 뒤 랩에 다시 배포해 확인했습니다(아래). 새 구조로 `[TEST]` Case 1건을 실제로 열어(Sev C, 14초) 확인하고 닫았습니다.
> - 2026-12-21에 리전별 장부, Slack 보고, 비율 경보를 DRY_RUN 랩에서 시험했습니다(아래). 실제 Case는 열지 않았습니다.
> - 같은 날 메일 보고(Office 365 Outlook 연결)를 추가해, 연결 승인 전 상태와 메일을 끈 상태를 시험했습니다. 실제 메일 발송은 연결 승인 뒤에 확인합니다.

## 실제 Slack 연동 시험 (2026-12-26)

**[Slack 연동 가이드](slack-setup.md) 순서대로 봇을 만들어 실제 채널에 연결하고, 9단계 보고와 실제 `[TEST]` Case 1건을 확인했습니다.** 봇은 [slack/app-manifest.json](../slack/app-manifest.json)으로 만들었고 권한은 `chat:write` 하나입니다.

| 확인한 것 | 결과 |
|---|---|
| 토큰 · 채널 점검 (`check-slack.ps1 -Post`) | 통과. 채널에 `[TEST]` 메시지 1건, 스레드 답글 1건 |
| 모의 Slack 9단계 (DRY_RUN) | 결정 9/9, Slack 6/6, 웹후크 3/3 (1개는 일부러 실패) |
| 실제 Slack 9단계 (DRY_RUN) | 결정 9/9, 보고 6/6. 리전마다 첫 보고는 채널, 이후는 같은 스레드, 격상은 채널에도 표시 |
| 특수 문자 | `&`, `<`, `>`가 든 신호 문구가 채널에 그대로 표시 |

**실제 Case (`-LiveOption 1`)**: 프로브 훈련 규칙(`img-drill-probe-us`)을 울렸습니다.

| 단계 | 경보(12:31:26Z) 후 | 결과 |
|---|---|---|
| Case Opener → Ticket | 14초 | Sev C 판정, `[TEST]` Support Case를 minimal로 실제 접수 (Support API 5초) |
| Slack 첫 보고 | 23초 | 채널에 Case 이름과 Support 요청 번호 표시 |
| SRE Agent 권고 | 174초 (Ticket 반영) | `open` (규칙 Sev C 유지) |
| Slack 확인 보고 | 176초 | 같은 스레드에 답글 |

Case는 확인 뒤 닫았고 랩은 DRY_RUN으로 되돌렸습니다. 훈련 규칙은 정상 요청이 1건 있어야 울립니다. 규칙을 켠 뒤 `tests/drill.py traffic us 1`을 함께 실행합니다.

## 종합 시험 (2026-12-21, DRY_RUN)

최신 main(`556166f`)을 랩에 배포하고 [tests/option1-suite.sh](../tests/option1-suite.sh)로 9개 조건을 1회씩 돌렸습니다(06:36~09:27Z). Case는 열지 않고 판단만 Ticket 실행 기록과 Slack(모의) 보고로 남겼습니다. 바로 앞에 [lab-harness](../tests/lab-harness/README.md) 장부 · 보고 시나리오 9단계도 통과했습니다(Slack 6/6, 웹후크 3/3).

| 조건 | 울린 규칙 | Case 판정 | 경보 → 판정 | Agent 권고 | 반영 |
|---|---|---|---|---|---|
| A-429 | 429, 429crit, latency | B → A | 14초, 격상 5초 | open ×2 (157~168초), latency는 `insufficient_evidence` | 규칙 Sev 유지 |
| B-지연 | latency, latcrit ¹ | B → A | 14초, 격상 3초 | open ×2 (142~154초) | (유지) |
| B-5xx | 훈련 `img-drill-5xx-us` | B | 14초 | 회신 없음 ² | 규칙 Sev 유지 |
| A-지연 | latency, latcrit | B → A | 13초, 격상 3초 | 회신 없음 ² | 규칙 Sev 유지 |
| B-429 | 429, latency, latcrit ¹ | B → A | 14초, 격상 5초 | open ×2 (218~237초), 429는 회신 없음 ² | (유지) |
| A-복합 | latcrit, 429, latency | A | 4초 | open ×3 (135~173초) | (유지) |
| C-프로브 | 훈련 `img-drill-probe-us` | C | 15초 | open (158초) | (유지) |
| 오탐 단독 | smoke `img-smoke-platform-us` | B | 14초 | 회신 없음 ² | 규칙 Sev 유지 |
| 오탐 + 실제 | 프로브 훈련 + smoke | C → B ³ | 17초, 격상 17초 | `downgrade_c` ×2 (157~273초) | C 하향 (경보 후 283초) |

- ¹ 랩 배포 용량이 작아 느린 요청과 429 요청이 줄을 서면서 Sev A 지연 규칙까지 울렸습니다. Case Opener는 울린 규칙대로 A로 판정했습니다.
- ² SRE Agent가 같은 규칙의 반복 경보를 1시간 안에 연 앞 조사 스레드에 합쳐 새 권고를 내지 않았습니다(5건). Case Opener는 대기 시간이 끝나면 규칙 Sev를 그대로 둡니다. 9개 조건을 20분 간격으로 같은 규칙에 연달아 울린 시험 방식에서 두드러졌습니다.
- ³ 두 경보가 3초 간격으로 울렸지만 각 판정이 경보 목록에서 상대 경보를 아직 보지 못해, 2종 결합 Sev A 대신 B로 기록됐습니다. 오탐(smoke)이 섞인 조건이라 Agent 하향 뒤 최종 C는 맞습니다. 12-14 시험에서는 같은 조건이 A로 격상됐습니다. 실제 2종 동시 장애에서 A를 놓치지 않도록 판정 뒤 경보 목록을 한 번 더 읽는 보완이 필요합니다(README 6장 7번).

| 항목 | 값 |
|---|---|
| 규칙 Sev대로 판정 기록 | 9 / 9 (경보 후 4~17초) |
| 같은 Case 격상 | 5 / 5 |
| 오탐 사후 반영 | 1 / 2 (C 하향 1, 단독 오탐은 Agent 회신 없음) |
| Agent 권고 회신 | 18건 중 13건 (135~273초). 나머지 5건은 앞 조사에 합쳐짐 |
| 장애 Case 하향 · 닫기 오판 | 0 |

**경보 기준 파일 구조 확인**: 경보 기준을 `config/alert-criteria.json`으로 옮긴 뒤 같은 랩에 다시 배포했습니다. 배포 미리 보기에서 Alert rule 29개는 모두 변경 없음, Case Opener는 Sev 식만 `sevRules` 매개변수로 바뀌었습니다. 기본 기준에서 새 Sev 식은 이전 식과 128개 증거 조합 모두 같은 결과입니다. 배포 후 Case Opener의 `sevRules`와 Agent Skill의 Sev 표(`criteria sample-2026-12-21`)가 기준 파일 값으로 올라간 것을 확인했고, 프로브 훈련 규칙을 울려 Sev C 판정(14초)과 Agent `open` 회신(205초)을 확인했습니다.

**실제 Case 확인 (13:08Z)**: 같은 구조로 랩을 실제 접수 모드(`-LiveOption 1`)로 다시 배포하고 프로브 훈련 규칙을 울렸습니다. 경보 14초 뒤 `[TEST]` Support Case가 minimal(Sev C)로 실제 접수됐고(Support API 6초), 확인 뒤 닫고 랩을 DRY_RUN으로 되돌렸습니다. SRE Agent는 이 경보에 새 조사를 만들지 않아(같은 규칙의 앞 경보 3건 뒤) Case Opener가 대기 시간 뒤 규칙 Sev C를 유지했습니다. README 6장 8번과 같은 동작입니다.

## 메일 보고 랩 시험 (2026-12-21, DRY_RUN)

**메일 보고는 선택 기능이라, 켜고 끄는 두 경우 모두 Case 장부와 Slack 보고에 영향이 없는지 확인했습니다.** 실제 메일 도착은 Outlook 연결을 승인한 뒤 확인할 항목으로 남았습니다.

| 확인한 것 | 결과 |
|---|---|
| 메일 켜기, 연결 승인 전 | Notifier 6회 모두 Succeeded. `Send_email`만 실패(BadRequest), Slack 스레드 6/6과 장부 9/9는 그대로. 실패는 자체 감시(`ActionsFailed`)로 집계 |
| 실패 원인 분리 | 같은 연결로 최소 본문을 보내는 임시 워크플로도 같은 오류. 본문이 아니라 미승인 연결이 원인 (임시 워크플로는 삭제) |
| 메일 끄기 (`emails` 없음) | Outlook 연결 없이 배포 성공(`$connections` 빈 값), `To_email`은 건너뜀 |
| 메일 발송 방식 | Azure Communication Services Email은 2026-10-23 이후 만든 리소스에서 쓸 수 없어(서비스 종료 예정) Outlook 커넥터로 결정 |
| 아직 확인 안 함 | 실제 수신, 제목 · 중요도 · 본문 서식 (연결 승인 필요) |

**실제 경보 시험 (2026-12-21 05:14Z, DRY_RUN)**: `gpt-image-2.5-flare` us에 요청을 하나씩 보내 429를 정확히 7건 만들었습니다(`tests/drill.py until429 us 7`).

| 단계 | 시각 (UTC) | 결과 |
|---|---|---|
| 경보 | 05:18:21 (첫 요청 3분 33초 뒤) | `img-429-us` 발생. `ag-img-notify`(담당자 메일)와 `ag-img-opener` 동시 실행. 담당자 메일 수신 확인 |
| Case Opener → Ticket | +15초 | Sev B(quota)로 판정, DRY_RUN이라 Case 기록만 (`opened`) |
| Notifier | +17초 | 채널에 첫 보고 |
| SRE Agent | +107초 | `open` 권고(규칙 Sev 유지) → Ticket `duplicate`(설계대로 중복 중단) → Notifier가 같은 스레드에 확인 보고 |
| 자체 감시 | 05:21:20 | 일부러 넣은 잘못된 웹후크 실패로 `img-hb-la-img-notify` 발생 (담당자 메일) |

**Agent 지침 분리 후 확인 (2026-12-21 06:10Z, DRY_RUN)**: 지침을 `sre-agent/agents/INSTRUCTIONS.md`로 옮겨 다시 올린 뒤 훈련 규칙 `img-drill-5xx-us`를 울렸습니다. 경보 후 19초에 Sev B로 기록, Agent는 130초에 형식에 맞는 권고(`open`)를 회신했고 같은 Case에 확인으로 반영됐습니다.

## Slack 보고 · 리전별 장부 랩 시험 (2026-12-21, DRY_RUN)

**경보 · 트래픽 없이 Ticket을 직접 호출해 9단계를 시험했고, 장부 결과 9/9, Slack 스레드 6/6이 기대와 같았습니다.** Slack은 랩 대역([tests/lab-harness](../tests/lab-harness/))으로 대신했고, 웹후크 하나는 일부러 실패시켰습니다.

| 확인한 것 | 결과 |
|---|---|
| 리전별 장부 | us C 열기 → B 격상, 같은 시각 eu A는 별도 Case. 중복 · 하향 · 닫기 검토가 각 리전 Case에만 반영 |
| Case 이름 | `galaxy-image-<region>-<firedAt>` |
| Slack | 리전마다 첫 보고는 채널, 이후 보고 4건은 같은 스레드. 격상은 채널에도 표시 |
| 실패한 웹후크 | 해당 동작만 실패, Notifier 실행과 스레드는 유지 (자체 감시는 `ActionsFailed`로 알림) |
| 비밀값 | 실행 기록에 토큰 · 웹후크 URL 없음 (`secureData`, 인덱스 반복) |
| 비율 경보 질의 | 12-11 · 13 · 14 랩 로그로 실행. 429 비율이 33~100%였지만 5분 요청이 최대 16건이라 `minRequests` 20에 걸려 한 번도 울리지 않음 (한산한 시간 오탐 방지 동작 확인) |
| Agent 읽기 범위 | `-AdditionalScopes`(Foundry 계정), `-WorkspaceScope`(작업 영역)로 역할 부여 |

<details>
<summary><b>시험 중 찾아 고친 결함 (5건)</b></summary>

| # | 증상 | 원인 | 조치 |
|---|---|---|---|
| 1 | Notifier가 Case ↔ 스레드 테이블에 403 | 구독 정책이 Storage 공용 네트워크를 끔. Consumption Logic App은 사설 Storage에 닿지 못함 | Storage를 없애고 Ticket 장부처럼 Notifier 자기 실행 기록으로 스레드를 찾음 |
| 2 | 같은 Case의 보고 2건이 스레드가 아닌 채널로 감 | 실행 목록은 `$top`을 먼저 적용하고 필터를 나중에 적용. 다른 Case 실행이 최신이면 빈 결과 | 최근 250개 실행에서 이 Case의 스레드를 찾음 |
| 3 | Agent 권고가 왔는데 열린 Case가 없으면 Ticket 실행 실패 (main에도 있던 결함) | `split()`에 null | `coalesce`로 빈 값 처리, 응답에 `nothing_to_adjust` 그대로 반환 |
| 4 | Case 기록이 실패해도 Ticket 실행이 Succeeded가 될 수 있음 (검토에서 발견) | 보고 뒤 `Done`이 Skipped에도 실행 | Skipped 제외. 보고 실패만 실행 결과에서 빼고 Case 기록 실패는 담당자 경보 |
| 5 | 웹후크 하나가 실패하면 다음 보고가 새 스레드로 감 (검토에서 발견) | 실패한 실행은 스레드 출력을 남기지 않음 | 웹후크 실패로 실행을 끝내지 않고, 자체 감시를 `ActionsFailed`로 변경 |

</details>

## 실제 Case 종합 테스트 (2026-12-14)

| 조건 | 일으킨 방법 | 규칙 Sev | Case Sev 변화 | 경보 → Case | 경보 → Agent 권고 | 권고 → 반영 |
|---|---|---|---|---|---|---|
| A-429 | 요청을 하나씩 보내 429를 정확히 12건 | A (함께 울린 B 포함) | critical | 5초 | 98~100초, 유지 ×2 | (유지) |
| B-지연 | 상세 프롬프트 요청 4건, 각 11~13초 | B | moderate | 14초 | 회신 없음 ¹ | — |
| B-5xx | 훈련 규칙 `img-drill-5xx-us` (HTTP 400을 5xx로 간주) | B | moderate | 13초 | 146초, `downgrade_b` ² | 유지로 처리 |
| A-지연 | 고품질 요청 4건, 각 19~23초 | B → A | moderate → critical | 18초, A 경보 후 격상 4초 | 113~131초, 유지 ×2 | (유지) |
| B-429 | 요청을 하나씩 보내 429를 정확히 7건 | B | moderate | 15초 | 95초, 유지 | (유지) |
| A-복합 | B-지연 요청 4건, 90초 뒤 429 7건 | B → A | moderate → critical | 14초, A 경보 후 격상 4초 | 136~150초, 유지 ×2 | (유지) |
| C-프로브 | 훈련 규칙 `img-drill-probe-us` | C | minimal | 15초 | 80초, 유지 | (유지) |
| 오탐 단독 | smoke 규칙 `img-smoke-platform-us` (정상 응답에 울림) | B | moderate | 15초 | 87초, `no_case` | 닫기 검토 메모 6초 |
| 오탐 + 실제 | 프로브 훈련 규칙 + smoke 규칙 | C → A | minimal → critical → minimal | 14초, A 경보 후 격상 13초 | smoke 119초 `downgrade_c`, 프로브 175초 유지 | C 하향 + 메모 8초 |

- ¹ Agent가 경보를 확인(Acknowledged)만 하고 조사 스레드를 만들지 않았습니다. 12-13에도 같은 동작이 있었습니다. 1안에서는 Case가 이미 규칙 Sev로 열려 있어 영향이 없습니다.
- ² Agent가 Incident 제목의 경보 등급 `[Sev1]`을 Case Sev A로 읽고 B로 하향하라고 했습니다. Case Opener는 규칙 Sev보다 높지 않은 하향을 유지로 처리했습니다. 시험 중 Skill과 지침에 둘의 구분을 명시해 다시 배포했고, 이후 실행에서는 재발하지 않았습니다.
- B · C의 13~18초에는 Case Opener 판정 루프의 10초 대기(경보 조회 인덱싱 대기)가 포함됩니다. Sev A는 이 대기 없이 바로 엽니다.

| 항목 | 값 |
|---|---|
| 규칙 Sev대로 바로 Case Open | 9 / 9 (critical, moderate, minimal 모두 접수 확인) |
| 같은 Case 격상 | 3 / 3 (B→A 2회, C→A 1회) |
| 오탐 사후 반영 | 2 / 2 (닫기 검토 메모 1, C 하향 1) |
| 경보 → Agent 권고 | 80~175초 (13건 중 12건 회신) |
| Agent 권고 분포 | open 9, downgrade_c 1, no_case 1, downgrade_b(오인) 1, 회신 없음 1 |

## 실제 Case 종합 테스트 (2026-12-13, 이전 구조: Sev B는 Agent 확인 뒤 Open)

**조건 (Sample)**

| 조건 | 기대 Sev | 일으킨 방법 |
|---|---|---|
| A-429 | A | 요청을 하나씩 보내 HTTP 429를 정확히 12건 (Sev A 한도 10건) |
| A-지연 | A | 상세 프롬프트 고품질 요청 4건, 서버 시간 19~23초 (Sev A 한도 p95 15초, 2건 이상) |
| A-복합 | A | B-지연 요청 4건과 90초 뒤 429 7건 (서로 다른 신호 2종) |
| B-429 | B | 요청을 하나씩 보내 HTTP 429를 정확히 7건 (Sev B 한도 5건) |
| B-지연 | B | 상세 프롬프트 저품질 요청 4건, 서버 시간 11~13초 (Sev B 한도 p95 10초, 2건 이상) |
| B-5xx | B | 잘못된 요청(HTTP 400)으로 훈련 규칙 `img-drill-5xx-us` 발생 |

429를 한꺼번에 보내면 통과한 요청이 줄을 서서 지연 경보까지 울리므로, 429 조건은 하나씩 보냈습니다. 실행마다 경보와 Case를 닫고 규칙이 해소될 때까지 기다린 뒤 다음 실행으로 넘어갔습니다.

**실행별 결과**

| 실행 | 울린 경보 | 트래픽 → 경보 | 처음 연 Case | 경보 → Case | Agent 권고 | 경보 → 권고 | Sev 조정 | 실행 후 Case |
|---|---|---|---|---|---|---|---|---|
| R1 A-429 | 429, 429crit | 3분 8초 | Sev A | 3초 | downgrade | 1분 55초 | downgraded | B (moderate) |
| R2 A-429 | 429, 429crit | 5분 13초 | Sev A, 이어서 B ¹ | 5초 | insufficient_evidence | 1분 18초 | - | A (critical) + B (moderate) |
| R3 A-429 | 429, 429crit | 3분 48초 | Sev A | 3초 | downgrade | 2분 10초 | downgraded | B (moderate) |
| R1 A-지연 | latcrit, latency | 4분 38초 | Sev A | 4초 | open | 2분 19초 | - | A (critical) |
| R2 A-지연 | latcrit, latency | 5분 20초 | Sev A | 9초 | open | 2분 30초 | - | A (critical) |
| R3 A-지연 | latcrit, latency | 5분 28초 | Sev A | 5초 | open | 1분 44초 | - | A (critical) |
| R1 A-복합 | 429 (지연 미발생 ²) | 5분 12초 | Sev B | 2분 7초 | downgrade | 1분 59초 | - | B (moderate) |
| R2 A-복합 | 429, latency | 4분 32초 | Sev A | 5초 | open | 1분 16초 | - | A (critical) |
| R3 A-복합 | 429, latency | 3분 30초 | Sev A, 이어서 B ¹ | 5초 | open | 3분 13초 | - | A (critical) + B (moderate) |
| R1 B-429 | 429 | 3분 41초 | Sev B | 1분 39초 | downgrade | 1분 29초 | - | B (moderate) |
| R2 B-429 | 429 | 3분 32초 | Sev B | 1분 38초 | downgrade | 1분 35초 | - | B (moderate) |
| R3 B-429 | 429 | 3분 4초 | 없음 ³ | - | 회신 없음 | - | - | Case 없음 |
| R1 B-지연 ⁴ | latency | 1분 26초 | Sev B | 8분 6초 | 회신 없음 | - | - | B (moderate) |
| R2 B-지연 | latency | 3분 25초 | Sev B | 2분 34초 | downgrade | 2분 26초 | - | B (moderate) |
| R3 B-지연 | latency | 2분 42초 | Sev B | 1분 42초 | downgrade | 1분 36초 | - | B (moderate) |
| R1 B-5xx ⁴ | drill-5xx | 4초 | Sev B | 8분 4초 | 회신 없음 | - | - | B (moderate) |
| R2 B-5xx | drill-5xx | 3분 52초 | Sev B | 1분 37초 | downgrade | 1분 26초 | - | B (moderate) |
| R3 B-5xx | drill-5xx | 3분 24초 | Sev B | 2분 35초 | downgrade | 2분 9초 | - | B (moderate) |

- 시간은 실행 시작(트래픽 전송) 또는 Case를 연 경보가 울린 시각부터 잽니다. 처음 연 Case의 "경보 → Case"는 그 Case를 요청한 경보 기준입니다.
- ¹ Sev A Case 뒤에 Sev B Case가 1건 더 열렸습니다. 함께 울린 Sev B 경보가 Agent 회신 없이 8분 대기를 채웠고, 랩의 중복 차단 5분이 지나 같은 장애로 묶이지 않았습니다. 운영값(60분)에서는 생기지 않으며, 중복 차단이 대기보다 짧으면 배포 시 경고합니다.
- ² 지연 경보가 울리지 않았습니다. 같은 조회를 직접 실행하면 p95 12.3초, 10초 넘는 요청 2건으로 조건을 만족했고, 규칙 설정과 상태도 정상이었습니다. 원인은 확인하지 못했고 2·3회차에는 재현되지 않았습니다.
- ³ Agent가 경보를 확인만 하고 조사를 시작하지 않았고, 8분 대기 중에 경보가 해소되어 Case를 열지 않았습니다.
- ⁴ 보완 전 실행입니다. 같은 규칙의 앞 경보가 해소 상태로 남아 Agent가 새 조사를 시작하지 않았습니다(Case Opener가 해소된 경보를 닫도록 보완). B-5xx 1회차는 배포 직후 남아 있던 요청으로 4초 만에 울렸습니다.

**요약**

| 항목 | 값 |
|---|---|
| 기대대로 판정 | 18회 중 16회 (A-복합 1회차 B, B-429 3회차 Case 없음) |
| 실제 Case | 19건 (critical 8, moderate 11), 실행 직후 모두 닫음 |
| Sev A 경보 → critical Case | 3~9초 |
| Sev B 경보 → Case (보완 후) | 97~155초 |
| 경보 → Agent 권고 | 76~193초 |
| Agent 권고 → Sev 하향 | 1~9초 (A-429 2회) |
| Agent 권고 분포 | open 5, downgrade 9, insufficient_evidence 1, 회신 없음 3 (보완 전 2 포함) |

## 이 기록으로 증명되지 않는 것

- **실제 장애에서의 판단.** 장애는 트래픽으로 흉내 냈고, 5xx는 훈련 규칙의 설명을 사실로 받아들이도록 Skill에 약속한 상태입니다.
- **운영 임계값.** 랩 트래픽은 분당 1~2건입니다. Production 임계값은 실제 TPS와 기준선으로 정해야 합니다.
- **시간의 분포.** 조건마다 1~3회라 p95를 말할 수 없습니다.
- **운영 대기 시간.** Agent 대기 15분, 중복 차단 60분으로는 돌리지 않았습니다.
- **반복 측정.** 12-14 구조는 조건마다 1회만 실행했습니다. 격상(`Raise_severity`)과 minimal 하향은 실제 API로 확인했지만 횟수가 적습니다.

## 이전 시험 (2026-12-10~12-11)

1~3안을 나란히 배포해 같은 경보를 보내 비교했습니다. 12-10은 DRY_RUN, 12-11은 2안으로 실제 Sev B Case 1건을 접수했습니다. 12-10 시험은 Flare 쿼터가 없어 `gpt-image-2`로 대신했습니다.

### 실제 Flare 시험 (2026-12-11)

**`gpt-image-2.5-flare`(Global Standard, 용량 1)로 다시 시험했고, 2안만 `dryRun=false`로 두어 실제 Support 케이스를 열었습니다.** 1안과 3안은 같은 경보를 받아 기록만 남겼습니다.

| 시나리오 | 방법 | Alert | SRE Agent | Case |
|---|---|---|---|---|
| F1 실제 429 | 01:03:14에 이미지 요청 12개 동시 전송, 11개 429 | 01:06:26 (3분 12초) | 호출하지 않음 | 세 안 모두 없음 (통과) |
| F2 실제 지연, 1차 | 지연 경보 임계값 60초 → 3초. 실제 생성 7~9초 | 01:13:34 (변경 후 4분 49초) | 55초에 조사 시작, 91초에 승인 필요한 로그 조회에서 멈춤 | Sev B Time limit 900초에 세 안 모두 기록, 2안은 **실제 Support 케이스 접수** (API 5초) |
| F2 실제 지연, 2차 | Skill 수정 후 같은 방법 | 01:48:32 (변경 후 3분 53초) | 75초에 조사 시작, **144초에 `downgrade` 회신** (Sev B 유지) | 세 안 모두 152~157초에 처리. 1차 케이스와 같은 장애로 보고 60분 중복 차단, 새 케이스 없음 (통과) |

- 실제 케이스: 제목 `[TEST] [Sev B] Foundry image model degradation: us`, Severity Moderate, Azure Internal 플랜. 경보 발생부터 904초에 Ticket 시작, 909초에 접수. 접수 메일 수신을 확인했고 시험 후 사용자가 닫았습니다.
- 1차에서 Agent가 멈춘 원인: Review 모드에서 `az monitor log-analytics query`는 사람의 승인을 기다립니다. Skill에서 이 명령을 금지하고 프로브 메트릭 `RunSuccessLatency`만 쓰게 했습니다.

### 결과 (DRY_RUN, 2026-12-10)

시간은 경보 발생부터 케이스 기록까지입니다. HTML의 시나리오 번호를 그대로 썼습니다.

| 시나리오 | 주입 방법 | 1안 | 2안 | 3안 | 판정 |
|---|---|---|---|---|---|
| T3 프로브만 실패 | 프로브를 없는 호스트로 변경 | 케이스 없음 | 케이스 없음 | Agent `no_case`, 케이스 없음 | 통과 |
| T4 Sev A, 1차 | 프로브 실패 + platform 훈련 경보 | A, 4초 | **케이스 누락** | **케이스 누락** | 실패 |
| T4 Sev A, 2차 | 같음 | A, 6초 | **B**, 125초 | **B**, 121초 | 실패 |
| T4 Sev A, 3차 | 같음 | A, 7초 | A, 84초 | A, 86초 | 통과 |
| T5 Sev B 뒤에 Sev A | latency, 이어서 platform 훈련 경보 | A 1건, 4초, 중복 1건 차단 | B 133초, 같은 케이스를 A로 격상 133초 | B 135초, A로 격상 122초 | 통과 |
| T6a 오탐 | 정상 트래픽에 울리는 platform 경보 | A, 5초 (정리 권고) | Agent가 걸러 케이스 없음 | Agent가 걸러 케이스 없음 | 통과 |
| T6b Agent 조사 지연 | 대응 계획 끔 | A, 6초 | A, 308초 (Time limit 300초) | A, 603초 (랩 안전장치 600초) | 통과 |
| T7 실제 429 | 이미지 요청 12개 동시 전송, 11개 429 | 케이스 없음 | 케이스 없음 | 케이스 없음, Agent 미호출 | 통과 |
| T8 자체 감시 | 1안 Opener 설정을 일부러 손상 | 실행 실패, 164초에 담당자 경보 | B, 100초 | B, 106초 | 통과 |

T5의 격상 시간은 두 번째 경보(platform)부터 잰 값입니다. T8은 프로브가 정상인 상태에서 platform 경보만 울린 경우라 Sev B가 맞습니다.

### 테스트로 찾아 고친 결함

<details><summary>1. 먼저 울린 경보의 <code>no_case</code>가 뒤이은 Sev A를 취소함 (T4 1차)</summary>

프로브만 실패했을 때 Agent가 낸 `no_case`를, 10분 뒤 platform 경보까지 겹친 Sev A가 자기 판정으로 읽었습니다. 2안과 3안이 약 6초 만에 케이스를 버렸습니다.

수정: `open`은 연관된 어느 경보의 판정이든 받고, `downgrade`와 `no_case`는 그 경보 자신의 조사 결과만 받습니다.
</details>

<details><summary>2. 오래 울리고 있는 경보를 Agent가 놓침 (T4 2차)</summary>

37분째 울리던 프로브 경보를 Agent가 조회하지 않아 `downgrade`로 판정했습니다. 규칙 쪽에서도 시작 시각으로 자르는 시간창은 같은 문제를 만듭니다.

수정: 규칙은 시작 시각과 관계없이 지금 울리는 경보를 모두 셉니다. Skill에는 조회 명령을 그대로 적어 필수로 했고, 조회에 실패하면 `insufficient_evidence`를 내도록 했습니다.
</details>

<details><summary>3. 프로브의 권한 오류가 장애 증거로 집계됨 (계획에 없던 발견)</summary>

EU 프로브가 역할 할당 뒤 약 1시간 동안 간헐적으로 `401 PermissionDenied`를 받아 `img-probe-eu` 경보가 3번 울렸습니다. 케이스로 이어지지는 않았지만, platform 경보와 겹쳤다면 Sev A가 됐을 상황입니다.

수정: 400, 401, 403, 404는 실행을 `Cancelled`로 끝내 장애 증거에서 뺍니다. 15분 동안 성공한 프로브가 없으면 담당자에게 따로 알립니다. 배포 이름 오류로 다시 실행해 `Cancelled`로 끝나는 것을 확인했습니다.
</details>

<details><summary>4. 지연 p95에 빠른 오류 응답이 섞임</summary>

5 ms 만에 끝나는 404와 429가 p95를 낮춰 실제 지연을 가릴 수 있었습니다. 수정: HTTP 200만 집계합니다.
</details>

<details><summary>5. 끈 규칙의 경보가 계속 증거로 남음 (T8 정리 중)</summary>

울리는 중에 규칙을 끄면 경보가 `Fired`로 남습니다. 지금 울리는 경보를 모두 세는 규칙에서는 다음 프로브 실패를 잘못된 Sev A로 만듭니다.

수정: 훈련 도구가 규칙을 끌 때 남은 경보를 `Closed`로 바꾸고, Agent의 조회도 Opener처럼 `Closed`를 제외합니다. 이 변경은 조회 명령만 확인했고 시나리오를 다시 돌리지는 않았습니다.
</details>

### HTML 원안 Case Opener와 비교

같은 경보를 HTML의 `case-opener.json`([배포용으로 옮긴 사본](../tests/html-baseline/))에도 보냈습니다. Agent 판단을 받는 `case-decision`은 포함하지 않았으므로 **판정과 대기 동작만** 비교한 것입니다.

| 관찰 | 실측 |
|---|---|
| 10분 시간창이 오래 울린 프로브 경보를 버림 | T4에서 Sev A 조건을 Sev B로 판정. T4 2차, 3차와 T6b에서 반복 |
| 동시 실행 1개라 앞 경보의 대기가 뒤 경보를 막음 | T5에서 platform 경보가 414초 동안 줄을 섬. 대기값을 480초로 줄인 상태였고, 원안 기본값 900초라면 더 길어집니다 |
| 해소 알림도 같은 줄에 섬 | 14:03:15에 받은 해소 알림이 14:17:41에야 처리됨 |

일부 실행에서 원안이 케이스를 만들지 않은 것은 훈련 트래픽이 요청 1개뿐이라 대기 중에 경보가 해소된 영향도 있습니다. 원안의 누락률로 읽으면 안 됩니다.

### 그 밖의 실측

| 항목 | 값 |
|---|---|
| 경보 발생부터 Agent 판정까지 | 74~173초 (8건, Flare 지연 144초 포함) |
| Agent가 판정 없이 멈춘 경우 | 1건 (T4 1차, 조사 시작 19초 뒤 중단) |
| 429 발생부터 경보까지 | 2분 52초, Flare 3분 12초 (2회) |
| 익명 도달성 테스트 | 5개 지점 235회 모두 성공, 평균 41~561 ms |
| 진단 로그 수집 지연 | p50 1분 46초, 최대 8분 16초 (51건) |
| 이미지 1장 생성 (`gpt-image-2`, low) | p50 약 9~10초 |
