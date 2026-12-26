# Slack 연동 가이드

**Case 보고를 고객 Slack 채널로 받기 위한 봇 생성, 토큰 점검, 배포, 확인 순서입니다.**

> [!IMPORTANT]
> **TL;DR**
> 1. **필요한 것 두 가지**: 봇 토큰(`xoxb-…`)과 채널 ID(`C…`)
> 2. **순서**: 앱 매니페스트로 봇 생성 → 채널에 봇 초대 → 토큰 · 채널 ID 입력 → `check-slack.ps1`로 점검 → 배포
> 3. **권한**: 봇 권한은 `chat:write` 하나. 채널 대화는 읽지 않음
> 4. **보고 방식**: Case 첫 보고는 채널, 격상 · 하향 · Agent 확인은 같은 스레드
> 5. **비밀값**: 토큰은 `notify.local.json`에만 두고 커밋하지 않음

## 1. 봇 만들기

1. [api.slack.com/apps](https://api.slack.com/apps)에서 **Create an App** → **Paste a manifest**를 고릅니다.
2. [slack/app-manifest.json](../slack/app-manifest.json) 내용을 JSON 탭에 붙여 넣고 워크스페이스를 선택합니다.
3. **Create and Install** → **Allow**로 설치합니다. 워크스페이스 정책에 따라 관리자 승인이 필요할 수 있습니다.
4. 왼쪽 메뉴 **OAuth & Permissions** → **OAuth Tokens**에서 **Bot User OAuth Token**(`xoxb-…`) 옆 **Copy**를 누릅니다. 설치 직후 열리는 **Basic Information**의 Client Secret, Signing Secret, Verification Token은 쓰지 않습니다.

- 앱 이름과 봇 이름은 매니페스트의 `name`, `display_name`에서 바꿉니다.
- 토큰 교체(token rotation)는 켜지 않습니다. 켜면 토큰이 주기적으로 만료되는데 Notifier는 토큰을 갱신하지 않습니다.
- Claude 같은 AI 도구에 연결한 Slack 커넥터는 이 봇을 대신할 수 없습니다. 커넥터는 그 도구 안에서만 쓰이므로 Azure의 Notifier에는 별도 봇 토큰이 필요합니다.

## 2. 채널 준비

1. Case 보고를 받을 채널을 정합니다. 공지나 잡담 채널과 섞이지 않게 전용 채널을 권장합니다.
2. 채널에서 봇을 초대합니다: `/invite @galaxy-image-incident`
3. 채널 이름을 눌러 나오는 채널 세부 정보 맨 아래에서 채널 ID(`C…`)를 복사합니다. 채널 이름이 아니라 ID를 씁니다.

## 3. 값 넣기

| 값 | 파일 | 키 |
|---|---|---|
| 봇 토큰 | `notify.local.json` ([notify.example.json](../notify.example.json)을 복사) | `slackBotToken` |
| 채널 ID | 환경 설정 `config/<이름>.local.json` | `slackChannel` |

두 파일 모두 `*.local.*`라서 커밋되지 않습니다.

## 4. 점검

배포 전에 토큰과 채널을 확인합니다. 토큰 값은 화면에 나오지 않습니다.

```powershell
./scripts/check-slack.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json -Post
```

- 토큰과 권한을 확인한 뒤 채널에 `[TEST]` 메시지 1건과 스레드 답글 1건을 올립니다. `-Post`를 빼면 메시지를 올리지 않고 토큰만 확인합니다.

| 오류 | 조치 |
|---|---|
| `invalid_auth`, `token_revoked` | 토큰을 다시 복사. 앱을 지웠으면 다시 설치 |
| `missing_scope` | 봇 권한에 `chat:write` 추가 후 앱 재설치 |
| `not_in_channel` | 채널에 봇 초대 |
| `channel_not_found` | 채널 ID 확인. 비공개 채널은 봇을 먼저 초대 |

## 5. 배포와 확인

```powershell
./scripts/deploy.ps1 -ConfigFile ./config/production.local.json -NotifyFile ./notify.local.json
```

- DRY_RUN에서도 판단이 `[DRY_RUN]`으로 보고되므로, 실제 Case를 열기 전에 채널에서 확인할 수 있습니다.
- 랩에서는 `python tests/lab-harness/scenarios.py --real-slack`으로 첫 보고, 격상, 하향, 닫기 검토가 스레드로 이어지는지 확인합니다 ([tests/lab-harness](../tests/lab-harness/README.md)).

| Case 결정 | Slack에 보이는 곳 |
|---|---|
| 열기 | 채널에 새 메시지 |
| 격상 | 스레드 답글 + 채널에도 표시 |
| 하향, 닫기 검토, Agent 확인 | 스레드 답글 |
| 중복 경보 | 보고 없음 |

보고 문구는 [notifier.json](../logicapp/notifier.json)의 `Headline`, `Details`에서 바꿉니다.

## 6. 운영

- **보고 실패**: Case 접수와 장부에는 영향이 없습니다. 자체 감시 경보 `img-hb-la-img-notify`가 담당자에게 알리고, 원인은 Notifier 실행 기록의 `SlackRejected` 오류에 나옵니다.
- **토큰 바꾸기**: 새 토큰을 `notify.local.json`에 넣고 점검한 뒤 다시 배포합니다.
- **`-NotifyFile` 빠뜨리지 않기**: 이 옵션 없이 다시 배포하면 토큰이 지워져 보고가 실패합니다. 배포 스크립트가 경고합니다.
- **Slack에서 Case 조작**: 스레드에서 Sev를 바꾸거나 코멘트를 남기는 기능은 다음 단계입니다 ([README 6장](../README.md#6-운영-전에-정할-것) 5번).
