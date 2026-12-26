# docs: 설계 · 검증 문서

| 파일 | 내용 |
|---|---|
| [poc-guide.md](poc-guide.md) | 고객 리소스 구성 가이드 (PoC): 기준 정리부터 DRY_RUN 배포, 훈련 경보 검증, 실제 Case 전환까지. 다른 가이드로 이어지는 시작 문서 |
| [deployment-guide.md](deployment-guide.md) | 배포 가이드: 준비물, 만들어지는 리소스, 배포 순서, Alert rule 목록, 연락 대상, 문제 해결 |
| [customization.md](customization.md) | Fork 후 Custom 가이드: 무엇을 어디서 바꾸는지, 함께 바꿔야 하는 곳 |
| [alert-criteria.md](alert-criteria.md) | 경보 기준 바꾸기: `config/alert-criteria.json` 키, 자동으로 맞춰지는 곳, 코드를 고쳐야 하는 경우 |
| [slack-setup.md](slack-setup.md) | Slack 연동 가이드: 봇 생성(앱 매니페스트), 채널 초대, 토큰 점검, 배포와 확인 |
| [validation.md](validation.md) | 시험 기록: 2026-12-26 실제 Slack 연동과 실제 Case, 12-21 리전별 장부 · 보고 · 실제 경보 메일, 12-14 Sev A~C 즉시 Open, 12-13 이전 구조, 12-10~11 1~3안 비교 |
| [architecture.svg](architecture.svg) | 전체 아키텍처 (README 1장) |
| [options-flow.svg](options-flow.svg), [options-timeline.svg](options-timeline.svg) | 1~3안 흐름과 시간 비교 (README 2장) |
| [option1-flow.svg](option1-flow.svg) | 1안 처리 흐름과 Sev 표 (README 3장) |
| [test-results.svg](test-results.svg), [test-results-2026-12-13.svg](test-results-2026-12-13.svg) | 실제 Case 시험 결과 (README 4장) |
| [images/](images/) | Support Case 접수 화면 |
| [icons/](icons/) | Azure 공식 아키텍처 아이콘과 SVG에 넣는 스크립트(`embed_icons.py`) |

SVG는 텍스트 파일이라 고객 환경에 맞게 글자와 숫자를 직접 고칠 수 있습니다.
