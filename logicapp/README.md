# Logic App 워크플로

**경보를 받아 Sev를 판정하고 Support Case를 여는 세 워크플로입니다.** 정의 파일은 Bicep이 그대로 읽어 배포합니다(`loadJsonContent`). 각 단계의 `description`은 Logic Apps 디자이너에도 보입니다.

| 파일 | 리소스 | 역할 | 동시 실행 |
|---|---|---|---|
| [case-opener.json](case-opener.json) | `la-img-opener-opt<N>` | 경보마다 Sev 판정, Agent 권고 대기, Ticket 호출. 해소된 경보 닫기 | 병렬 (경보당 1 실행) |
| [case-ticket.json](case-ticket.json) | `la-img-ticket-opt<N>` | 중복 차단, Support Case 생성 · 격상 · 하향 · 메모 | 1개씩 |
| [probe.json](probe.json) | `la-img-probe-<region>` | 반대 리전에서 실제 이미지 요청 (관리 ID) | 일정 주기 |

## Case Opener 처리 순서

1. **신호 확인**: 경보 규칙 이름을 신호 맵(`signals` 파라미터, [main.bicep](../infra/main.bicep))에서 찾아 리전과 증거 그룹을 얻습니다. 맵에 없는 규칙은 무시합니다.
2. **상관 분석**: 90초 동안 같은 리전에서 지금 울리는 경보를 다시 읽어 Sev를 계산합니다. Sev A가 되면 바로 멈춥니다.
3. **처리**: 옵션과 Sev에 따라 바로 열거나(1안 Sev A), Agent 권고를 기다린 뒤 엽니다.
4. **권고 반영**: 1안에서 먼저 연 Case에 Agent 권고(`downgrade`, `no_case`, `open`)를 Ticket으로 보냅니다.
5. **해소된 경보**: `Resolved` 알림이 오면 그 경보를 Closed로 바꿉니다. SRE Agent가 같은 규칙의 다음 경보를 새 조사로 다루게 하기 위해서입니다.

## 인터페이스

### Ticket 요청 (Case Opener → Ticket)

| 필드 | 값 |
|---|---|
| `sev` | `A` 또는 `B` |
| `region`, `alertId`, `firedAt`, `resourceId` | 경보 정보. `firedAt`이 Case 이름(`galaxy-image-<yyyyMMddHHmmss>`)이 됨 |
| `reason` | `fast_path`, `deadline`, `agent_open`, `agent_downgrade`, `agent_no_case` |
| `summary` | Case 설명에 들어갈 신호 · 권고 요약 |
| `action` | `open`(기본), `downgrade`(A→B 하향 + 메모), `review`(닫기 검토 메모) |

응답 `outcome`: `opened`, `escalated`, `downgraded`, `reviewed`, `duplicate`.

### 중복 차단 장부

Ticket 워크플로는 **자기 실행 기록**을 장부로 씁니다. 성공한 실행의 `clientTrackingId`가 `case:<sev>:<case 이름>`(Case) 또는 `note:<case 이름>`(메모)이고, 중복은 `Cancelled`로 끝나 장부에 남지 않습니다. `dedupeMinutes` 안에 Case가 있으면 새로 열지 않고, Sev A 요청이면 기존 Case를 격상합니다.

- `dedupeMinutes`는 Sev B 대기(`sevBWindowSec`)보다 길어야 합니다. 짧으면 Sev A Case 뒤에 Sev B 대기를 마친 신호가 두 번째 Case를 엽니다. `deploy.ps1`이 경고합니다.
- 장부 조회가 실패하면 Case를 엽니다. 중복이 장애 누락보다 낫기 때문입니다.

### Agent 권고 줄

SRE Agent 답변의 **마지막 줄**을 읽습니다. 형식이 다르면 권고가 없는 것으로 봅니다.

```
GALAXY_VERDICT_V1:{"alertGuid":"<소문자 GUID>","recommendation":"open|downgrade|no_case|insufficient_evidence"}
```

- `open`은 상관된 어느 경보의 권고든 받고, `downgrade`와 `no_case`는 그 경보 자신의 조사 결과만 받습니다.
- `insufficient_evidence`는 권고 없음과 같습니다. 대기 시간이 끝나면 규칙 판정을 따릅니다.
- 고객 Agent로 바꿀 때 이 줄 형식만 지키면 워크플로는 그대로 씁니다.

## Support API 동작

| 상황 | 처리 |
|---|---|
| Sev A | `critical` + 24시간 응답. 연락처에 전화번호가 없으면 API가 거절 |
| critical 거절 | 같은 이름으로 `moderate` 접수, 제목에 `[Sev A, filed as B]` 표시 |
| 접수 응답 지연 | 생성은 비동기라 첫 호출이 실패로 보여도 Case가 있을 수 있음. 최대 6회 조회 후 판단 |
| 격상 · 하향 | `PATCH severity`. 엔지니어가 맡은 뒤에는 Azure가 거절할 수 있고, 실패한 실행은 담당자 경보로 이어짐 |
| 메모 | `communications`에 메모 추가. Case는 닫지 않음 (닫기는 사람이 판단) |
