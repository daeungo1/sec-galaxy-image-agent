# scripts: 배포 스크립트

**PowerShell 7과 Azure CLI로 전체 구성을 배포합니다.** 다시 실행해도 같은 결과가 나오도록 만들었습니다.

| 파일 | 하는 일 |
|---|---|
| [deploy.ps1](deploy.ps1) | ① SRE Agent 생성 · 갱신(`deploy-sre-agent.ps1` 호출) ② `infra/main.bicep` 배포 ③ `-LiveOption`이면 Ticket 워크플로에 구독 범위 Support 권한 부여 |
| [deploy-sre-agent.ps1](deploy-sre-agent.ps1) | Agent(Review 모드, 읽기 전용), Skill, 하위 Agent, 대응 계획(`img-` 경보만) |

## 설정 우선순위

```text
infra/main.bicep 기본값  <  -ConfigFile (JSON, 키 = main.bicep 파라미터 이름)  <  명령줄 파라미터
```

고객 환경 값은 `config/<이름>.local.json`에 두고 `-ConfigFile`로 넘깁니다. 명령줄은 실행마다 바뀌는 값(`-LiveOption`, `-WhatIf`)에 씁니다.

## 자주 쓰는 실행

```powershell
# 변경 미리 보기
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -WhatIf

# DRY_RUN: Case를 열지 않고 판단만 기록
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -NotifyEmail oncall@example.com

# 실제 Case 접수
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -LiveOption 1 -SupportFile ./support.local.json -NotifyEmail oncall@example.com
```

## 주의

- **권한**: 배포 계정에 리소스 그룹 Owner(또는 Contributor + User Access Administrator)가 필요합니다. 관리 ID 역할 할당을 만들기 때문입니다. `-LiveOption`은 구독 범위 역할 할당 권한도 필요합니다.
- **비밀값**: `support.local.json`은 임시 파라미터 파일로만 전달되고 배포 후 지웁니다. 저장소에 커밋하지 않습니다.
- **Agent 범위**: 기본은 이 리소스 그룹만 읽습니다. 고객 Foundry 계정과 작업 영역이 다른 리소스 그룹에 있으면 `deploy-sre-agent.ps1`의 `CUSTOMIZE:` 지점에서 범위를 추가합니다.
- **비용**: SRE Agent는 조사하지 않아도 시간당 과금되고, 중지가 아니라 삭제해야 멈춥니다.
