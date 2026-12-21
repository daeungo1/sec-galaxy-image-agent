# Logic App 워크플로

**경보를 받아 Sev를 판정하고, Support Case를 열고, 그 결과를 Slack과 메일로 보고하는 네 워크플로입니다.** 정의 파일은 Bicep이 그대로 읽어 배포합니다(`loadJsonContent`). 각 단계의 `description`은 Logic Apps 디자이너에도 보입니다.

| 파일 | 리소스 | 역할 | 동시 실행 |
|---|---|---|---|
| [case-opener.json](case-opener.json) | `la-img-opener-opt<N>` | 경보마다 Sev 판정, Agent 권고 대기, Ticket 호출. 해소된 경보 닫기 | 병렬 (경보당 1 실행) |
| [case-ticket.json](case-ticket.json) | `la-img-ticket-opt<N>` | 중복 차단, Support Case 생성 · 격상 · 하향 · 메모 | 1개씩 |
| [notifier.json](notifier.json) | `la-img-notify` | 결정마다 Slack(첫 보고는 채널, 이후는 스레드), 메일, 텍스트 웹후크로 보고. Case는 바꾸지 않음 | 1개씩 |
| [probe.json](probe.json) | `la-img-probe-<region>` | 반대 리전에서 실제 이미지 요청 (관리 ID) | 일정 주기 |

## Case Opener 처리 순서

1. **신호 확인**: 경보 규칙 이름을 신호 맵(`signals` 파라미터, [main.bicep](../infra/main.bicep))에서 찾아 리전과 증거 그룹을 얻습니다. 맵에 없는 규칙은 무시합니다.
2. **Sev 판정**: 같은 리전에서 지금 울리는 경보를 모두 읽어 Sev A · B · C를 계산합니다. 1안은 첫 판정에서 바로 멈추고, 2·3안은 90초 동안 다시 읽습니다(Sev A면 바로 멈춤).
3. **처리**: 1안은 판정한 Sev로 바로 Case를 엽니다. 2·3안은 Agent 권고를 기다린 뒤 엽니다.
4. **권고 반영**: 1안에서 먼저 연 Case에 Agent 권고를 Ticket으로 보냅니다. 같은 Sev면 유지, 낮으면 하향 + 메모, `no_case`면 닫기 검토 메모입니다.
5. **격상**: 같은 장애의 다음 경보가 더 높은 Sev로 판정되면 같은 Case를 격상합니다(C→B, B·C→A).
6. **해소된 경보**: `Resolved` 알림이 오면 그 경보를 Closed로 바꿉니다. SRE Agent가 같은 규칙의 다음 경보를 새 조사로 다루게 하기 위해서입니다.

## 인터페이스

### Ticket 요청 (Case Opener → Ticket)

| 필드 | 값 |
|---|---|
| `sev` | `A`(critical), `B`(moderate), `C`(minimal) |
| `region`, `alertId`, `firedAt`, `resourceId` | 경보 정보. 리전과 `firedAt`이 Case 이름(`galaxy-image-<region>-<yyyyMMddHHmmss>`)이 됨 |
| `reason` | `fast_path`, `deadline`, `agent_open`, `agent_downgrade_b`, `agent_downgrade_c`, `agent_no_case` |
| `summary` | Case 설명에 들어갈 신호 · 권고 요약 |
| `action` | `open`(기본. 새 Case 또는 더 높은 Sev로 격상), `downgrade`(더 낮은 `sev`로 하향 + 메모), `review`(닫기 검토 메모) |

응답 `outcome`: `opened`, `escalated`, `downgraded`, `reviewed`, `duplicate`, `nothing_to_adjust`(Agent 권고가 왔지만 이 리전에 열린 Case가 없음). 실제 Case를 열면 `supportTicketId`(Microsoft에 말할 Support 요청 번호)도 돌려줍니다.

### 중복 차단 장부

Ticket 워크플로는 **자기 실행 기록**을 장부로 씁니다. 성공한 실행의 `clientTrackingId`가 `case:<region>:<sev>:<case 이름>`(Case) 또는 `note:<region>:<case 이름>`(메모)이고, 장부는 **리전별**이라 us와 eu 장애가 동시에 나도 서로의 Case로 합쳐지지 않습니다. 중복은 `Cancelled`로 끝나 장부에 남지 않습니다. `dedupeMinutes` 안에 Case가 있으면 새로 열지 않고, 요청 Sev가 더 높으면 격상, `downgrade` 요청이 더 낮으면 하향합니다. Sev 순위는 C < B < A입니다.

- `dedupeMinutes`는 Agent 대기(`sevBWindowSec`)보다 길어야 합니다. 짧으면 늦게 온 Agent 권고가 반영할 Case를 찾지 못합니다(2·3안은 두 번째 Case가 열림). `deploy.ps1`이 경고합니다.
- 장부 조회가 실패하면 Case를 엽니다. 중복이 장애 누락보다 낫기 때문입니다.

### Agent 권고 줄

SRE Agent 답변의 **마지막 줄**을 읽습니다. 형식이 다르면 권고가 없는 것으로 봅니다.

```
GALAXY_VERDICT_V1:{"alertGuid":"<소문자 GUID>","recommendation":"open|downgrade_b|downgrade_c|no_case|insufficient_evidence"}
```

- Agent는 Alert Rule과 같은 Sev 표로 **실제 신호만 남겨 Sev를 다시 계산**합니다. `open`은 규칙 Sev 유지, `downgrade_b` · `downgrade_c`는 그 Sev로 하향, `no_case`는 실제 신호 없음입니다. Agent는 Sev를 올리지 못합니다.
- `open`은 상관된 어느 경보의 권고든 받고, 하향과 `no_case`는 그 경보 자신의 조사 결과만 받습니다.
- 이전 형식의 `downgrade`는 한 단계 하향으로 처리합니다.
- `insufficient_evidence`는 권고 없음과 같습니다. 대기 시간이 끝나면 규칙 판정을 따릅니다.
- 고객 Agent로 바꿀 때 이 줄 형식만 지키면 워크플로는 그대로 씁니다.

## Support API 동작

| 상황 | 처리 |
|---|---|
| Sev A / B / C | `critical` + 24시간 응답 / `moderate` / `minimal`. critical은 연락처에 전화번호가 없으면 API가 거절 |
| critical 거절 | 같은 이름으로 `moderate` 접수, 제목에 `[Sev A, filed as B]` 표시 |
| 접수 응답 지연 | 생성은 비동기라 첫 호출이 실패로 보여도 Case가 있을 수 있음. 최대 6회 조회 후 판단 |
| 격상 · 하향 | `PATCH severity`. 엔지니어가 맡은 Case는 Azure가 거절하므로([문서](https://learn.microsoft.com/powershell/module/az.support/update-azsupportticket)), 거절되면 같은 요청을 메모(communications)로 남기고 실행을 Failed로 끝냄. 적용되지 않은 Sev가 장부에 남지 않고, 자체 감시 경보가 담당자에게 알림 |
| 메모 | `communications`에 메모 추가. Case는 닫지 않음 (닫기는 사람이 판단) |

### Notifier 요청 (Ticket → Notifier)

Ticket은 결정을 응답한 뒤 Notifier를 부릅니다. Notifier는 먼저 응답하고 보고하므로, 보고가 늦거나 실패해도 Case 결정과 장부에는 영향이 없습니다. 보고 실패는 Notifier의 실패한 동작 수(`ActionsFailed`)로 자체 감시 경보가 알립니다.

| 필드 | 값 |
|---|---|
| `outcome` | `opened`, `escalated`, `downgraded`, `reviewed`, `confirmed`(Agent가 열린 Case의 Sev를 유지) |
| `caseName`, `sev`, `region`, `reason`, `summary`, `alertId`, `firedAt` | Ticket 요청과 같음 |
| `dryRun` | true면 보고에 `[DRY_RUN]`. 운영 전 관찰 기간에도 판단이 Slack에 보임 |
| `supportTicketId` | 새 Case의 Support 요청 번호 (DRY_RUN이면 없음) |

- **Slack**: Case의 첫 보고는 채널에, 이후 보고는 그 스레드에 답글로 갑니다. 격상은 채널에도 보입니다(`reply_broadcast`).
- **Case ↔ 스레드 연결**: Ticket 장부처럼 Notifier **자기 실행 기록**을 씁니다. 실행마다 `clientTrackingId`가 Case 이름이고 출력 `threadTs`에 스레드 ts를 남겨, 다음 보고가 이를 찾아 답글을 답니다. Storage 계정이 없어서 Storage 공용 네트워크를 막는 Azure Policy가 있어도 동작합니다(Consumption Logic App은 사설 Storage에 닿지 못함).
- **메시지 metadata**: `event_type: galaxy_case`, `caseName`, `region`, `sev`. 다음 단계의 Slack 수신기(스레드 멘션으로 코멘트·Sev 변경)가 이 값으로 Case를 찾습니다.
- **사람의 Sev 변경 (다음 단계 설계)**: Slack 수신기는 사람이 정한 Sev를 Ticket에 일반 요청으로 넘기고, 장부에는 규칙 Sev와 같은 `case:<region>:<sev>:<case>` 항목으로 남깁니다. 사람용 고정 항목을 따로 두지 않으므로, 이후 SRE Agent 권고가 같은 규칙으로 유지 · 하향 · 닫기 검토를 반영합니다.
- **메일**: `notify.emails`가 있고 Office 365 Outlook 연결(`office365-img-notify`)이 있으면 결정마다 보냅니다. 제목은 결정 + Case 이름이라 받은편지함에서 Case별로 찾기 쉽고, Sev A 열기 · 격상은 중요도 높음입니다. 연결은 배포 후 메일함 소유자가 포털에서 한 번 승인합니다(API 연결 > API 연결 편집 > 권한 부여 > 저장). 메일은 그 메일함에서 나갑니다.
- **웹후크**: `opened`, `escalated`만 `{"text": ...}`로 보냅니다(Google Chat 공간, Slack incoming webhook).
- **비밀값**: 봇 토큰, 웹후크 URL, 메일 주소는 `notify` SecureObject로만 들어오고, HTTP · 메일 입력은 secureData라 실행 기록에 남지 않습니다.

## Custom 지점

JSON에는 주석을 쓸 수 없어서, 각 단계의 뜻은 `description`(디자이너에 표시)과 파라미터의 `metadata.description`에 적었습니다. 고객이 자주 고치는 곳은 아래와 같습니다.

| 고칠 것 | 파일 · 단계 | 함께 고칠 곳 |
|---|---|---|
| Sev 조합 (어떤 증거 그룹이면 A · B · C) | case-opener.json `Set_sev` | [main.bicep](../infra/main.bicep) 신호 맵, [SKILL.md](../sre-agent/skills/image-incident-triage/SKILL.md) 2장 |
| Case 제목 · 설명 | case-ticket.json `Create_support_ticket`, `Create_fallback_ticket`의 `title`, `description`, 모델 정보는 `Model_facts` | 없음 |
| Slack · 메일 · 웹후크 보고 문구 | notifier.json `Headline`, `Details`. 메일 제목 · 중요도는 `Send_email` | 없음 |
| Support 심각도 매핑 (A critical, B moderate, C minimal) | case-ticket.json `Create_support_ticket`, `Raise_severity`, `Lower_severity` | Sev 표 문서 |
| 프로브 요청 (프롬프트, 크기, 품질) | probe.json `Generate`, `Generate_again` | 없음. 요청 1건마다 이미지 1장 과금 |
| Agent 권고 대기 주기 | case-opener.json `Poll_delay` (10초) | 없음 |

워크플로를 디자이너에서 고친 경우 **코드 보기의 JSON을 이 파일에 다시 붙여 넣어야** 다음 배포에서 덮어쓰이지 않습니다. 파라미터 값은 Bicep이 넣으므로 `parameters` 블록의 정의만 남깁니다.
