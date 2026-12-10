# Galaxy Image 장애 대응

고객 GCP 앱이 호출하는 Microsoft Foundry 이미지 모델의 장애를 Azure 신호만으로 감지하고, Microsoft Support 케이스를 자동으로 여는 구성입니다. 기준일 2026-12-11.

> [!IMPORTANT]
> - **2안(Agent 시간제한)을 추천합니다.** Agent가 답하면 84초, 답이 없어도 308초에 Sev A 케이스가 기록됐고, 오탐은 걸러졌습니다.
> - 설계의 큰 틀(Azure Monitor → Case Opener → SRE Agent → Support)은 맞습니다. **판정 규칙, 대기 방식, 중복 방지는 고쳐야 했습니다.**
> - **UK 리전에는 Flare가 없습니다.** Sweden Central로 바꿨고, 리전을 늘려도 쿼터는 늘지 않았습니다.
> - 모든 시험은 DRY_RUN입니다. Flare 쿼터가 없어 `gpt-image-2`로 대신했으니, 임계값은 Flare로 다시 정해야 합니다.

## 최종 아키텍처

**감지와 알림은 세 안이 같고, 케이스를 열기 전에 Agent를 얼마나 기다리는지만 다릅니다.**

![최종 아키텍처](docs/architecture.svg)

| 판정 | 조건 (같은 리전에서 지금 울리는 경보) |
|---|---|
| Sev A | probe, reach, platform 중 2종 이상 |
| Sev B | platform 하나만, 또는 latency |
| 케이스 없음 | probe만, reach만, 429 |

- **probe**: 반대 리전의 Logic App이 5분마다 관리 ID로 실제 이미지를 요청합니다.
- **reach**: 5개 지점에서 키 없이 요청합니다. 401이 오면 게이트웨이가 살아 있는 것입니다.
- **platform**: Foundry의 5xx와 `ModelAvailabilityRate`입니다. 원천이 같아 1종으로 셉니다.

## 1~3안

**Agent가 제때 답하면 2안과 3안의 속도는 같습니다. 차이는 Agent가 답하지 않을 때 드러납니다.**

![1~3안 실측 비교](docs/options.svg)

| | 1안 즉시 Open | 2안 Agent 시간제한 (추천) | 3안 Agent 주도 |
|---|---|---|---|
| 동작 | Sev A면 바로 열고 Agent는 사후 분석 | Agent 판정을 기다리되 300초에 규칙대로 Open | Agent가 Sev까지 정하고 900초에 규칙대로 Open |
| Sev A, Agent 정상 | 7초 | 84초 | 86초 |
| Sev A, Agent 무응답 | 6초 | 308초 | 603초 (랩 마감 600초) |
| 오탐 | 케이스가 열림 | 걸러짐 | 걸러짐 |
| probe만 실패 | 규칙으로 종료 | 규칙으로 종료 | Agent까지 호출 |
| 맞는 경우 | 5분도 기다릴 수 없고 오탐 케이스를 감수할 때 | 5분 남짓의 상한과 케이스 품질이 모두 필요할 때 | 기존 Agent 자산의 판단력을 먼저 검증할 때 |

마감 300초의 근거는 Agent 판정 7건이 74~173초에 나온 것입니다. 표본이 적으므로 운영 전에 p95로 다시 정하십시오. 시나리오별 결과와 한계는 [검증 기록](docs/validation.md)에 있습니다.

## HTML 설계에서 고친 것

**실제로 배포하거나 공식 문서를 확인하면서 10가지를 바꿨습니다.**

| HTML 설계 | 문제 | 최종안 | 근거 |
|---|---|---|---|
| US, UK endpoint | Flare가 UK 리전에 없음 | US + Sweden Central | [리전별 제공 모델](https://learn.microsoft.com/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability) |
| 리전 이중화로 여유 확보 | Global Standard 쿼터가 구독 단위로 합산되어 429에는 도움이 안 됨 | 429는 케이스 대신 쿼터 증설로 처리 | [쿼터 문서](https://learn.microsoft.com/azure/foundry/openai/quotas-limits), 랩에서 모든 리전이 4/4로 표시 |
| Standard test에 api-key | 키 인증을 끈 계정에서 사용 불가 | 프로브는 관리 ID, 도달성은 익명 401 확인 | 배포 확인 |
| 5xx와 가용률을 2종으로 계산 | 같은 원천이라 5xx만으로 Sev A가 됨 | platform 1종으로 묶음 | 규칙 분석 |
| 테스트만 실패하면 케이스 없음 | 게이트웨이가 멈추면 5xx도 기록되지 않아 큰 장애를 놓침 | probe + reach면 Sev A | 규칙 분석, 장애 주입은 못 함 |
| 최근 10분에 시작한 경보만 결합 | 먼저 울린 경보가 빠져 A가 B로 낮아짐 | 지금 울리는 경보를 모두 결합 | T4 실측 |
| Opener 동시 실행 1개 | Sev B 대기가 Sev A를 막음 | Opener는 병렬, Ticket만 1개씩 | T5에서 414초 대기 |
| 시간 단위 ticket 이름으로 중복 방지 | 정시를 넘기면 2건, A와 B가 따로 열림, DRY_RUN에서 검증 불가 | 실행 이력을 장부로 쓰고 60분 중복 차단, B→A 격상 | T5 실측 |
| 고정 시간 Delay | Agent가 일찍 답해도 끝까지 기다림 | 10초마다 판정 조회, 마감은 경보 시각 기준 | T4, T6b 실측 |
| Agent thread 병합 (기본 3시간) | 경보별 판정을 구분할 수 없음 | 병합 끔, 판정에 경보 GUID 포함 | 설계 분석, T4에서 판정 혼선 확인 |

<details><summary>기존 galaxy-image-agent 저장소와 달라진 점</summary>

| 기존 저장소 | 이 저장소 |
|---|---|
| US만 구성 | US와 EU, 서로 반대 리전에서 감시 |
| 주기적인 프로브 없음 | 5분 주기 프로브와 도달성 테스트 |
| 합성 이벤트와 429로 1~3안을 대신 시험 | 실제 경보가 세 안에 동시에 전달됨 |
| 장애 단위 중복 방지 없음 | 60분 중복 차단과 격상 |
| 3안 마감을 따로 시험하지 않음 | Agent를 끄고 마감 Open 확인 |
</details>

<details><summary>HTML에 있지만 넣지 않은 것</summary>

- **요청 수 급감 신호**: 고객의 실제 트래픽이 있어야 임계값을 정할 수 있습니다.
- **예비 리전 Opener**: Opener는 East US 2 한 곳에 있습니다. 이 리전 전체가 멈추면 케이스가 자동으로 열리지 않습니다. 운영 전에 결정해야 합니다.
- **SMS, 음성, Teams 알림**: 담당자 번호와 채널이 필요합니다. 지금은 메일만 있습니다.
</details>

## 배포

**PowerShell 7, Azure CLI, 대상 구독의 리소스 및 역할 할당 권한이 필요합니다.** 스크립트는 항상 DRY_RUN으로 배포합니다.

```powershell
./scripts/deploy.ps1 -Options 2 -NotifyEmail oncall@example.com
```

세 안을 나란히 비교하려면 다음과 같이 배포합니다.

```powershell
./scripts/deploy.ps1 -Options 1,2,3 -IncludeDrills -NotifyEmail oncall@example.com
```

훈련 명령은 `python tests/drill.py`를 실행하면 나옵니다.

> [!WARNING]
> 울리는 중인 경보 규칙을 끄면 그 경보가 해소되지 않고 남아 다음 판정의 증거로 집계됩니다. 규칙을 끈 뒤에는 남은 경보를 **Closed**로 바꾸십시오. `drill.py rule <이름> off`는 이 작업까지 합니다.

| 경로 | 내용 |
|---|---|
| [infra/](infra/) | Foundry, 프로브, 경보, Case Opener Bicep |
| [logicapp/](logicapp/) | Opener, Ticket, 프로브 워크플로 |
| [sre-agent/](sre-agent/) | 조사 Agent와 Skill. 고객의 Agent.md, Skill.md를 옮길 위치 |
| [tests/](tests/) | 훈련 도구, HTML 원안 비교용 워크플로 |

## 운영 전에 정할 것

1. **Flare로 재측정.** 쿼터를 확보해 지연 임계값과 정상 범위를 다시 잽니다.
2. **Support 조건.** ProDirect, Premier, Unified 중 하나와 구독 범위의 Support Request Contributor 역할이 필요합니다. 실제 케이스는 협의 후 Sev B 이하로 한 번 시험합니다.
3. **알림과 예비 리전.** 24시간 연락 수단과 Opener 이중화 여부를 정합니다.
4. **과거 장애 재현.** 고객의 장애 이력으로 Agent 판단 일치율을 잽니다.

비용: SRE Agent는 조사하지 않아도 시간당 4 AAU가 과금되며, 중지가 아니라 **삭제해야** 멈춥니다. 프로브는 리전마다 하루 288장의 이미지를 만들며 `-DisableProbe`로 멈출 수 있습니다.
