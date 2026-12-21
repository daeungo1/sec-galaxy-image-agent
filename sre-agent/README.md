# sre-agent: 조사 Agent 정의

**Azure SRE Agent가 경보를 받아 신호가 실제인지 확인하고, Case Opener가 읽을 권고 한 줄을 남기게 하는 정의입니다.** 1안의 필수 구성입니다. Case는 규칙 Sev로 바로 열리고, 그 Sev를 재검증하는 것이 이 Agent입니다. [scripts/deploy-sre-agent.ps1](../scripts/deploy-sre-agent.ps1)이 그대로 업로드합니다.

| 파일 | 내용 |
|---|---|
| [agents/INSTRUCTIONS.md](agents/INSTRUCTIONS.md) | 하위 Agent 지침: 역할, 근거 우선순위, 대기 시간 · 안전 규칙, 답변 형식, 마지막 권고 줄 |
| [agents/image-incident-commander.json](agents/image-incident-commander.json) | 하위 Agent 설정 (Skill, 도구). `instructions`는 배포 때 INSTRUCTIONS.md로 채움 |
| [skills/image-incident-triage/SKILL.md](skills/image-incident-triage/SKILL.md) | 판단 절차: 신호 표, Sev 표, 확인할 명령, 실제 신호와 오탐 구분, 권고 결정 |

## 동작 방식

1. 경보 이름에 `img-`가 있으면(자체 감시 `img-hb-*` 제외) 대응 계획 `img-case-signals`가 조사를 시작합니다.
2. Agent는 Skill의 Sev 표로 **실제 신호만 남겨 Sev를 다시 계산**합니다. Case는 이미 규칙 Sev로 열려 있고, Agent는 Sev를 올리지 않습니다.
   - 사람이 Sev를 정한 경우(Slack 봇 연동 후)도 같습니다. 사람의 Sev를 출발점으로 재검증해 유지 · 하향 · 닫기 검토를 권고합니다.
3. 답변 마지막 줄의 권고를 Case Opener가 읽어 Case에 반영합니다.

```text
GALAXY_VERDICT_V1:{"alertGuid":"<소문자 GUID>","recommendation":"open|downgrade_b|downgrade_c|no_case|insufficient_evidence"}
```

## 고객 Agent로 바꿀 때

- **권고 줄 형식 유지**: 형식이 다르면 Case Opener는 권고가 없는 것으로 보고 규칙 Sev를 유지합니다.
- **Sev 표 일치**: SKILL.md 2장은 [main.bicep](../infra/main.bicep) 임계값, [case-opener.json](../logicapp/case-opener.json) `Set_sev`와 같아야 합니다.
- **읽기 전용**: Review 모드에서 승인이 필요한 명령을 쓰면 권고가 대기 시간을 넘깁니다.
- **훈련 규칙**: SKILL.md 6장은 랩의 `img-drill-*` 규칙 처리입니다. 운영 fork에서는 지워도 됩니다.
