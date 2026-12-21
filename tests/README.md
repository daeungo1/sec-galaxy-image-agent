# tests: 랩 시험 도구

**계약 테스트(CI)와 랩 시험 도구입니다.** 랩 도구는 실제 트래픽과 훈련 규칙으로 장애를 일으키고 경보 → Case → Agent 권고를 기록합니다. 실제 이미지 요청(과금)을 보내고 규칙을 켜고 끄므로 운영 리소스 그룹에는 쓰지 않습니다.

| 파일 | 내용 |
|---|---|
| [test_contracts.py](test_contracts.py) | 계약 테스트 (CI가 매번 실행): 경보 이름 ↔ 신호 맵 ↔ Case Opener ↔ Skill, Ticket의 리전별 장부와 PATCH 대체 경로, Notifier의 비밀값 보호. `python tests/test_contracts.py -v` |
| [lab-harness/](lab-harness/) | 경보·트래픽·Slack 없이 Ticket 장부와 Slack 보고를 단계별로 시험 (Slack 대역 + Ticket 전달 Logic App, 9단계 시나리오) |
| [drill.py](drill.py) | 명령 모음: 트래픽(429, 지연, 400), 규칙 켜기 · 끄기, 대기, 결과 보고, `[TEST]` Case 닫기. 사용법은 파일 첫 주석 |
| [option1-suite.sh](option1-suite.sh) | 1안 종합 시험: Sev A · B · C와 오탐 조건을 차례로 실행하고 Case를 닫음 |
| [html-baseline/](html-baseline/) | 처음 설계 문서(HTML)의 Case Opener를 그대로 옮긴 비교용 워크플로. `deploy.ps1 -IncludeBaseline`일 때만 배포 |

## 실행 준비

```powershell
$env:GALAXY_RG = 'rg-<lab>'          # 시험할 랩 리소스 그룹
$env:GALAXY_AGENT = 'sre-<lab>'      # SRE Agent 이름
$env:GALAXY_DEPLOYMENT = '<deployment>'
python tests/drill.py health
```

```powershell
bash tests/option1-suite.sh ./out 1   # 결과 폴더, 반복 횟수
```

- 랩은 `config/lab.json`과 `-IncludeDrills`로 배포합니다(대기 시간 단축, 훈련 규칙 포함).
- 실제 Case를 여는 시험은 `-TestNote`로 제목에 `[TEST]`를 붙이고, 끝나면 `drill.py cases <시각> close`로 닫습니다.
- 결과 기록 예시는 [docs/validation.md](../docs/validation.md)에 있습니다.
