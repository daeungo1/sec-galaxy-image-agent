# Logic App 워크플로

**경보를 받아 Sev를 판정하고 Support Case를 여는 세 워크플로입니다.** 정의 파일은 Bicep이 그대로 읽어 배포합니다(`loadJsonContent`). 각 단계의 `description`은 Logic Apps 디자이너에도 보입니다.

| 파일 | 리소스 | 역할 | 동시 실행 |
|---|---|---|---|
| [case-opener.json](case-opener.json) | `la-img-opener-opt<N>` | 경보마다 Sev 판정, Agent 권고 대기, Ticket 호출. 해소된 경보 닫기 | 병렬 (경보당 1 실행) |
| [case-ticket.json](case-ticket.json) | `la-img-ticket-opt<N>` | 중복 차단, Support Case 생성 · 격상 · 하향 · 메모 | 1개씩 |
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
| `region`, `alertId`, `firedAt`, `resourceId` | 경보 정보. `firedAt`이 Case 이름(`galaxy-image-<yyyyMMddHHmmss>`)이 됨 |
| `reason` | `fast_path`, `deadline`, `agent_open`, `agent_downgrade_b`, `agent_downgrade_c`, `agent_no_case` |
| `summary` | Case 설명에 들어갈 신호 · 권고 요약 |
| `action` | `open`(기본. 새 Case 또는 더 높은 Sev로 격상), `downgrade`(더 낮은 `sev`로 하향 + 메모), `review`(닫기 검토 메모) |

응답 `outcome`: `opened`, `escalated`, `downgraded`, `reviewed`, `duplicate`.

### 중복 차단 장부

Ticket 워크플로는 **자기 실행 기록**을 장부로 씁니다. 성공한 실행의 `clientTrackingId`가 `case:<sev>:<case 이름>`(Case) 또는 `note:<case 이름>`(메모)이고, 중복은 `Cancelled`로 끝나 장부에 남지 않습니다. `dedupeMinutes` 안에 Case가 있으면 새로 열지 않고, 요청 Sev가 더 높으면 격상, `downgrade` 요청이 더 낮으면 하향합니다. Sev 순위는 C < B < A입니다.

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
| 격상 · 하향 | `PATCH severity`. 엔지니어가 맡은 뒤에는 Azure가 거절할 수 있고, 실패한 실행은 담당자 경보로 이어짐 |
| 메모 | `communications`에 메모 추가. Case는 닫지 않음 (닫기는 사람이 판단) |

## Custom 지점

JSON에는 주석을 쓸 수 없어서, 각 단계의 뜻은 `description`(디자이너에 표시)과 파라미터의 `metadata.description`에 적었습니다. 고객이 자주 고치는 곳은 아래와 같습니다.

| 고칠 것 | 파일 · 단계 | 함께 고칠 곳 |
|---|---|---|
| Sev 조합 (어떤 증거 그룹이면 A · B · C) | case-opener.json `Set_sev` | [main.bicep](../infra/main.bicep) 신호 맵, [SKILL.md](../sre-agent/skills/image-incident-triage/SKILL.md) 2장 |
| Case 제목 · 설명 | case-ticket.json `Create_support_ticket`, `Create_fallback_ticket`의 `title`, `description` | 없음 |
| Support 심각도 매핑 (A critical, B moderate, C minimal) | case-ticket.json `Create_support_ticket`, `Raise_severity`, `Lower_severity` | Sev 표 문서 |
| 프로브 요청 (프롬프트, 크기, 품질) | probe.json `Generate`, `Generate_again` | 없음. 요청 1건마다 이미지 1장 과금 |
| Agent 권고 대기 주기 | case-opener.json `Poll_delay` (10초) | 없음 |

워크플로를 디자이너에서 고친 경우 **코드 보기의 JSON을 이 파일에 다시 붙여 넣어야** 다음 배포에서 덮어쓰이지 않습니다. 파라미터 값은 Bicep이 넣으므로 `parameters` 블록의 정의만 남깁니다.
