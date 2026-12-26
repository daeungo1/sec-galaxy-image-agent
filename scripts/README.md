# scripts: 배포 스크립트

**PowerShell 7과 Azure CLI로 전체 구성을 배포합니다.** 다시 실행해도 같은 결과가 나오도록 만들었습니다.

| 파일 | 하는 일 |
|---|---|
| [deploy.ps1](deploy.ps1) | ① SRE Agent 생성 · 갱신(`deploy-sre-agent.ps1` 호출) ② `infra/main.bicep` 배포 ③ `-LiveOption`이면 Ticket 워크플로에 구독 범위 Support 권한 부여 |
| [deploy-sre-agent.ps1](deploy-sre-agent.ps1) | Agent(Review 모드, 읽기 전용), Skill(Sev 표는 경보 기준 파일에서), 하위 Agent(지침은 `INSTRUCTIONS.md`), 대응 계획(`img-` 경보만), 고객 Foundry 계정 · 작업 영역 읽기 권한 |
| [alert-criteria.ps1](alert-criteria.ps1) | `config/alert-criteria.json` 검사, `-Write`로 저장소의 SKILL.md Sev 표 갱신, `-Check`로 어긋남 확인(CI). 두 배포 스크립트가 함께 씀 |
| [check-slack.ps1](check-slack.ps1) | Slack 봇 토큰 · 권한 점검, `-Post`로 채널에 시험 메시지와 스레드 답글. 토큰은 출력하지 않음 ([Slack 연동 가이드](../docs/slack-setup.md)) |

## 설정 우선순위

```text
infra/main.bicep 기본값  <  -AlertCriteriaFile (기본 config/alert-criteria.json)  <  -ConfigFile  <  명령줄 파라미터
```

경보 기준은 `config/alert-criteria.json`에 둡니다([경보 기준 바꾸기](../docs/alert-criteria.md)). 고객 환경 값은 `config/<이름>.local.json`에 두고 `-ConfigFile`로 넘깁니다. 명령줄은 실행마다 바뀌는 값(`-LiveOption`, `-WhatIf`)에 씁니다.

## 자주 쓰는 실행

```powershell
# 경보 기준 검사, SKILL.md Sev 표 갱신
./scripts/alert-criteria.ps1 -Write

# Slack 봇 토큰과 채널 점검
./scripts/check-slack.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json -Post

# 변경 미리 보기
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -WhatIf

# DRY_RUN: Case를 열지 않고 판단만 기록
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json

# 실제 Case 접수 + Slack · 메일 보고
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -LiveOption 1 -SupportFile ./support.local.json -NotifyFile ./notify.local.json
```

## 주의

- **권한**: 배포 계정에 리소스 그룹 Owner(또는 Contributor + User Access Administrator)가 필요합니다. 관리 ID 역할 할당을 만들기 때문입니다. `-LiveOption`은 구독 범위 역할 할당 권한도 필요합니다.
- **비밀값**: `support.local.json`, `notify.local.json`은 임시 파라미터 파일로만 전달되고 배포 후 지웁니다. 저장소에 커밋하지 않습니다.
- **담당자 알림**: 설정 파일 `onCall`(메일 · SMS · 음성)에 둡니다. `-NotifyEmail`로 한 명을 줄 수도 있지만 명령마다 붙여야 하고, 빠뜨리면 그 수신자가 지워집니다. 수신자가 하나도 없으면 경고합니다.
- **메일 보고**: `notify.local.json`에 `emails`가 있으면 Office 365 Outlook 연결 `office365-img-notify`를 만듭니다. 연결은 승인 전 상태로 만들어지므로, 배포가 끝나면 경고대로 포털에서 한 번 승인합니다. 승인 전에는 메일 보고가 실패하고 Notifier 자체 감시 경보가 알립니다.
- **Agent 범위**: 이 리소스 그룹에 더해 설정 파일의 `regions[].accountId`(Reader, Monitoring Reader)와 `existingWorkspaceId`(Log Analytics Reader)를 자동으로 읽게 합니다. 다른 구독에 있어도 됩니다. 그 밖의 범위는 `deploy-sre-agent.ps1 -AdditionalScopes`로 넘깁니다.
- **비용**: SRE Agent는 조사하지 않아도 시간당 과금되고, 중지가 아니라 삭제해야 멈춥니다.
