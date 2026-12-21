# config: 배포 설정 파일

**설정은 두 종류입니다. 경보 기준은 모든 환경이 같이 쓰는 파일 하나, 환경 값은 환경마다 파일 하나입니다.** `_`로 시작하는 키는 설명용이라 무시됩니다.

| 파일 | 용도 | 넘기는 방법 |
|---|---|---|
| [alert-criteria.json](alert-criteria.json) | **경보 기준**: Sev 단계, 임계값, 비율 경보, 담당자 호출 규칙 ([설명](../docs/alert-criteria.md)) | 자동 (`deploy.ps1 -AlertCriteriaFile`로 바꿀 수 있음) |
| [production.sample.json](production.sample.json) | 운영 환경 값 템플릿. `production.local.json`으로 복사해서 채움 (`*.local.*`은 커밋되지 않음) | `-ConfigFile` |
| [lab.json](lab.json) | 랩 시험 환경 값 (2026-12-13~21). 대기 시간을 줄이고 훈련 규칙을 켬 | `-ConfigFile` |

## 환경 값 파일의 주요 키

키는 [infra/main.bicep](../infra/main.bicep)의 파라미터 이름과 같습니다.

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
| `onCall` | 담당자 경보 수신자 `{ emails, sms, voice }` (Action Group `ag-img-notify`). 재배포해도 유지 | `{ "emails": ["oncall@example.com"] }` |
| `slackChannel` | Case 보고 Slack 채널 ID | `C0123456789` |

Support 연락처와 Slack 토큰 · 웹후크 · 보고 메일 주소는 여기에 넣지 않고 `support.local.json`(`-SupportFile`), `notify.local.json`(`-NotifyFile`)으로 따로 넘깁니다.

경보 기준 키(`sevRules`, `thresholdOverrides`, `useRateAlerts`, `rateThresholdOverrides`, `onCallSignals`)를 환경 값 파일에 넣으면 기준 파일보다 우선하고 배포 때 경고가 나옵니다. 기준은 한 곳에 둡니다.
