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
| `region`, `alertId`, `firedAt`, `resourceId` | 경보 정보. `region`과 `firedAt`이 Case 이름(`galaxy-image-<region>-<yyyyMMddHHmmss>`)이 됨 |
| `reason` | `fast_path`, `deadline`, `agent_open`, `agent_downgrade_b`, `agent_downgrade_c`, `agent_no_case` |
| `summary` | Case 설명에 들어갈 신호 · 권고 요약 |
| `action` | `open`(기본. 새 Case 또는 더 높은 Sev로 격상), `downgrade`(더 낮은 `sev`로 하향 + 메모), `review`(닫기 검토 메모) |

응답 `outcome`: `opened`, `escalated`, `downgraded`, `reviewed`, `duplicate`.

### 중복 차단 장부

Ticket 워크플로는 **자기 실행 기록**을 리전별 장부로 씁니다. 성공한 실행의 `clientTrackingId`가 `case:<region>:<sev>:<case 이름>`(Case) 또는 `note:<region>:<case 이름>`(메모)이고, 중복은 `Cancelled`로 끝나 장부에 남지 않습니다. 리전별로 분리되어 있어 US와 EU에 동시에 장애가 나도 서로의 Case를 가리지 않습니다. `dedupeMinutes` 안에 같은 리전의 Case가 있으면 새로 열지 않고, 요청 Sev가 더 높으면 격상, `downgrade` 요청이 더 낮으면 하향합니다. Sev 순위는 C < B < A입니다.

- `Case_name`이 `galaxy-image-<region>-<firedAt>`으로 결정론적이라, `secondaryLocation`으로 Active-Active DR 워크플로(`la-img-opener-opt<N>-dr` / `la-img-ticket-opt<N>-dr`)를 함께 켜도 같은 경보에서 Support Case가 2개 열리지 않습니다(`ResourceNameExists` → `Find_ticket` 조회로 수렴).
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
| 격상 · 하향 | `PATCH severity`. 엔지니어가 맡은 뒤 Azure가 거절하면 `communications`에 수동 조치 요청 메모를 남긴 뒤 실행을 `Failed`로 종료해 장부에 거짓 Sev가 남지 않게 하고 담당자 경보(`img-hb-la-img-ticket-*`)를 울림 |
| 메모 | `communications`에 메모 추가. Case는 닫지 않음 (닫기는 사람이 판단) |
