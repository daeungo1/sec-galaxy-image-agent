# config: 배포 설정 파일

**`deploy.ps1 -ConfigFile`로 넘기는 JSON입니다. 키는 [infra/main.bicep](../infra/main.bicep)의 파라미터 이름과 같습니다.** `_`로 시작하는 키는 설명용이라 무시됩니다.

| 파일 | 용도 |
|---|---|
| [production.sample.json](production.sample.json) | 운영 템플릿. `production.local.json`으로 복사해서 채움 (`*.local.*`은 커밋되지 않음) |
| [lab.json](lab.json) | 2026-12-13~14 랩 시험 설정. 대기 시간을 줄이고 훈련 규칙을 켬 |

## 주요 키

| 키 | 뜻 | 운영 예 |
|---|---|---|
| `regions` | 리전별 `key`, `location`, `probeFrom`, `accountId` | 기존 Foundry 계정 리소스 ID |
| `deploymentName` | 앱이 호출하는 모델 배포 이름 | |
| `probeDeploymentName` | 프로브만 쓰는 작은 배포 (비우면 `deploymentName`) | 사용률이 높을 때 |
| `existingWorkspaceId` | 기존 Log Analytics 작업 영역 | 비우면 새로 만듦 |
| `options` | 배포할 대응안 | `[1]` |
| `sevBWindowSec`, `dedupeMinutes` | Agent 권고 대기(초), 중복 차단(분) | 900, 60 |
| `probeEnabled`, `probeIntervalMinutes` | 실제 이미지 프로브 | true, 5 |
| `includeDrills` | 훈련 · 오탐 규칙 | false |
| `thresholdOverrides` | Sev 임계값 변경 | 고객 Sev 기준 |
| `useRateAlerts`, `rateThresholdOverrides` | 5xx · 429를 건수 대신 비율(%)과 최소 요청 수로 판정 | true, 고객 트래픽 기준 |
| `onCall` | 담당자 경보 수신자 `{ emails, sms, voice }` (Action Group `ag-img-notify`). 재배포해도 유지 | `{ "emails": ["oncall@example.com"] }` |
| `slackChannel` | Case 보고 Slack 채널 ID | `C0123456789` |

Support 연락처와 Slack 토큰 · 웹후크 · 보고 메일 주소는 여기에 넣지 않고 `support.local.json`(`-SupportFile`), `notify.local.json`(`-NotifyFile`)으로 따로 넘깁니다.
