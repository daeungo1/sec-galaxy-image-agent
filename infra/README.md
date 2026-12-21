# infra: Bicep 템플릿

**리소스 그룹 하나에 경보, Case Opener, Ticket, Notifier, 프로브, 가용성 테스트를 배포하는 Bicep입니다.** 직접 `az deployment`로 돌리지 않고 [scripts/deploy.ps1](../scripts/deploy.ps1)로 배포합니다. 스크립트가 Action Group IP 범위, Support 연락처, Slack 토큰, Agent 이름을 채워 넣습니다.

| 파일 | 만드는 것 | 고칠 때 |
|---|---|---|
| [main.bicep](main.bicep) | 파라미터, Sev 임계값, 신호 맵, Log Analytics · Application Insights, 모듈 호출 | 경보 기준(`sevRules`, 임계값, `onCallSignals`)은 `config/alert-criteria.json`으로, 리전 · 시간은 환경 설정 파일로. 신호 맵은 규칙을 추가할 때 |
| [modules/endpoint.bicep](modules/endpoint.bicep) | 리전 하나: Foundry 계정(랩만), 프로브 Logic App, 가용성 테스트 | 사설 엔드포인트, 테스트 위치 · 주기 |
| [modules/account-access.bicep](modules/account-access.bicep) | Foundry 계정의 진단 설정, 프로브 권한. 계정이 있는 리소스 그룹에 배포 | 진단 로그 범주 |
| [modules/alerts.bicep](modules/alerts.bicep) | Action Group 2개, 메트릭 · 로그 · 가용성 경보, 비율 경보(`useRateAlerts`), 자체 감시 규칙 | 규칙 추가 · 변경, 알림 수신자 |
| [modules/case-opener.bicep](modules/case-opener.bicep) | 대응안 하나: Case Opener + Ticket 워크플로, 관리 ID 권한, 실행 기록 전송 | Case 이름 접두사, 워크플로 이름 |
| [modules/notifier.bicep](modules/notifier.bicep) | `la-img-notify`(Slack · 메일 · 웹후크 보고), 메일용 Office 365 Outlook 연결 `office365-img-notify`(`emailReports`일 때만). Case ↔ 스레드 연결은 자기 실행 기록이라 Storage 없음 | 보고 채널 |

## 배포 흐름

```text
main.bicep
├─ law-galaxy-image, appi-galaxy-image        (existingWorkspaceId가 있으면 작업 영역은 만들지 않음)
├─ endpoint.bicep × 리전 수                     → account-access.bicep (계정의 리소스 그룹)
├─ notifier.bicep                               → logicapp/notifier.json (Ticket이 결정마다 호출)
├─ case-opener.bicep × options                  → logicapp/case-opener.json, case-ticket.json을 그대로 읽어 배포
└─ alerts.bicep                                 → 규칙이 Action Group을 거쳐 Case Opener를 호출
```

## 고칠 때 알아 둘 것

- **`CUSTOMIZE:` 표시**: 고객이 바꿀 것으로 예상한 지점입니다. `git grep -n "CUSTOMIZE:" infra`
- **신호 맵**: `main.bicep`의 `kinds`에 없는 규칙은 Case Opener가 무시합니다. 규칙을 추가하면 여기도 넣습니다.
- **Sev 표**: 임계값과 Sev 조합 모두 [config/alert-criteria.json](../config/alert-criteria.json)에서 바꿉니다. 배포하면 Case Opener(`sevRules`)와 Agent Skill Sev 표가 같은 값으로 바뀝니다.
- **기존 계정**: `regions[].accountId`를 주면 그 계정에는 진단 설정과 프로브 권한만 추가됩니다. 모델 배포는 건드리지 않습니다.
- 상세 순서는 [Fork 후 Custom 가이드](../docs/customization.md)에 있습니다.
