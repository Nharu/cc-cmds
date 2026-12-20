# cc-cmds

Engineering workflow commands for Claude Code.

## Commands

<!-- SKILLS_TABLE_START -->

| Command | Description | When to use |
|---------|-------------|-------------|
| `/cc-cmds:autopilot` | 목표 하나를 받아 이 세션이 라우터가 되어 스킬 호출을 스스로 정하며 완주시키는 파이프라인의 킥오프와 아침 보고 | 사용자가 설계 문서·레포·PR·브랜치, 또는 아직 산출물이 없는 목표를 던져 두고 설계·감사·구현·리뷰·머지·적용까지 알아서 이어지게 하고 싶을 때 — 진행은 이 터미널로 중계되고 중요한 결정만 물어 온다. 또는 그렇게 돌린 런의 아침 보고를 받을 때 |
| `/cc-cmds:autopilot-router-shift` | 게이트가 띄운 헤드리스 라우터 샤드가 받는 라우팅 루프 — 스냅숏을 읽어 한 행위를 정하고 게이트에 넘기며, 상한·승인·종단·중단·대기에서 인수인계 행을 남기고 끝난다 | 이 커맨드는 사람이 치는 것이 아니다 — 라우터 샤드가 받는 스킬이다. 리드 세션이 `gate.sh act --kind router-shift` 로 교대를 시작할 때 그 샤드가 이 문서를 프롬프트로 받는다 |
| `/cc-cmds:dashboard` | 이 호스트의 autopilot 런들을 한 화면에 보여주는 로컬 대시보드 서버를 띄우고 링크를 알려준다 | 사용자가 런 진행 대시보드를 다시 열거나, 서버가 꺼졌다는 안내(「서버가 꺼져 있습니다 — `/cc-cmds:dashboard`」)를 보고 다시 올리려 할 때 |
| `/cc-cmds:design` | 에이전트 팀을 활용한 기능 설계 토론 진행 | 사용자가 새 기능 설계/아키텍처 결정/다관점 검토가 필요한 설계 논의를 요청할 때 |
| `/cc-cmds:design-analyze` | 에이전트 팀을 활용한 제3자 설계 문서 다관점 분석 (읽기 전용) | 타인이 작성한 설계/리팩토링 문서를 원본 수정 없이 다관점으로 분석하고 분석 산출물(보고서/주석본/피드백)을 생성하고자 할 때 |
| `/cc-cmds:design-audit` | 동결된 설계 문서를 독립 리더 팬아웃으로 1회 감사하고 정합 조정 1회 후 정지 (반복 루프 없음) | 설계 문서 작성이 끝나 더 이상 수정하지 않을 시점에, 문서를 동결한 뒤 레포 실측 기반 독립 감사로 잔여 결함을 드러내고 이름 붙은 하류 소유자에게 인계하고자 할 때 (design 종단 이후 · implement 직전) |
| `/cc-cmds:design-audit-unattended` | 동결된 설계 문서를 독립 리더 팬아웃으로 1회 감사하고 정합 조정 1회 후 정지 (무인 — 사람 확인 없이 park) | 자율 파이프라인 드라이버가 감사 스테이지를 헤드리스로 디스패치할 때. 사람이 직접 부르는 경우에는 `/cc-cmds:design-audit`를 쓸 것 |
| `/cc-cmds:design-base` | 여러 티켓으로 나눌 큰 작업의 베이스 설계 — 티켓 간 계약과 병렬화 최대의 티켓 분할을 설계하고, 감사 뒤 트래커 발행까지 | 요청이 각자 독자적 설계 판단이 필요한 조각들로 나뉘는 큰 작업이라, 단일 설계 문서 하나로 구현 슬라이스를 나누기보다 먼저 조각 간 계약과 티켓 분할을 정하고 조각마다 따로 설계하려 할 때 |
| `/cc-cmds:design-base-unattended` | 베이스 설계의 무인 팔 — 좌석·드라이버가 파견하면 베이스 문서의 토론·저장(드라이버면 동결까지)을, `--split` 이면 감사 뒤 분할 점검과 트래커 발행을 돈다 (질문은 park·정지 기록으로) | 사람이 직접 부르지 않는다. `design-base` 리드 좌석이 Step 2 승인 뒤 `claude -p` 로 파견하거나(다리), autopilot 이 베이스 런의 설계 단계와 분할 단계로 파견한다(스테이지) |
| `/cc-cmds:design-discuss-unattended` | 설계 세션의 무인 팔 — 좌석이 파견하면 Step 3 토론과 Step 4 종합·저장을 도는 다리, autopilot 드라이버가 파견하면 Step 7U 동결까지 도는 스테이지 (질문은 park·정지 기록으로) | 사람이 직접 부르지 않는다. `design` 리드 좌석이 Step 2 승인 뒤 `claude -p` 로 파견하거나(다리), autopilot 드라이버가 `design_required` 인 런의 첫 스테이지로 파견한다(스테이지) |
| `/cc-cmds:design-lite` | 2인 팀을 활용한 경량 설계 토론 | 깊은 다관점 분석보다 빠른 방향 설정이 우선될 때 (sonnet 단독 합성으로 미묘한 invariant 누락 가능) |
| `/cc-cmds:design-reconverge` | 반증된 검증 항목이나 설계 결함 발견 하나에 스코프된 재수렴 — 설계를 고치고 두 값 판정 후 정지 (무인) | 자율 파이프라인 드라이버가 사다리 R2(재설계) 레인에 진입할 때, 라우터 교대가 구현 단계의 잔여 항목 반증(implement-unattended Step 1.5d 또는 Step 3 구현 중 반증 중단)을 재수렴으로 파견할 때, 사람이 감사 종합 질문의 후보 요구를 채택해 라우터 교대가 재수렴으로 넘길 때, 또는 구현 단계의 구속 티어 이탈 중단(implement-unattended CFI-U3)에 사람이 `재수렴` 을 골라(또는 매니페스트의 `구속-이탈` 자동 채택 행으로) 라우터 교대가 넘길 때, 또는 확인 리뷰 상한의 P0 잔존으로 끝난 런의 후속 런이 첫 단계에서 재수렴을 골랐을 때, 또는 무인 설계 사다리 정지에 사람이 `골격 재검토` 를 골라 라우터 교대가 `잔여 동결 재검토` 범위로 넘길 때(사람 답이 재부착이 아니라 재수렴으로 가는 예외), 또는 무인 감사가 상한 안의 회차에서 골격급 결함을 내고 게이트가 그 감사 키에 자동 재수렴을 열어 라우터 교대나 구동기가 `감사 골격급` 범위로 넘길 때, 또는 사람이 문구·구조가 설계 문서와 다른 화면을 `시각-판정` 에서 승인해 승인 술어가 `승인 보류 — 설계 문서 반영 대기` 를 내고 라우터 교대가 `승인 화면 반영` 범위로 넘길 때. 사람이 참여하는 재설계는 `/cc-cmds:design`으로 처음부터 다시 수렴할 것 |
| `/cc-cmds:design-solo-unattended` | 리드 단독 설계의 무인 팔 — autopilot 이 `solo` 티어 런과 `team-4` 단일 설계의 `solo-audit` 경로 런의 설계 단계로 파견하면 리드 혼자 요약을 쓰고 동결한다 (팀 없음, 질문은 정지 기록으로) | 사람이 직접 부르지 않는다. autopilot 드라이버·게이트가 선택 함수가 이 스킬을 고른 런 — `solo` 티어이거나 `team-4` 이고 `design_path` 가 `solo-audit` 이며 `design_required` 인 런 — 의 설계 스테이지로 파견한다 |
| `/cc-cmds:design-upgrade` | 팀 구성 강화 분석 (모델·역할 축) | 직전 `/design` 팀 구성 제안에서 opus 승격이 유의미한 역할이 있는지, 또는 누락 도메인을 메울 신규 역할·과부하 역할 분할이 필요한지 second-opinion으로 검토할 때 |
| `/cc-cmds:implement` | 설계 문서 기반 구현 | 사용자가 작성된 설계 문서를 바탕으로 단계적 계획을 세우고 실제 구현을 수행하기를 원할 때 |
| `/cc-cmds:implement-unattended` | 설계 문서 기반 구현 (무인 — 사람 확인 없이 오케스트레이터가 라우팅) | 자율 파이프라인 드라이버가 세그먼트 구현 스테이지를 헤드리스로 디스패치할 때. 사람이 직접 부르는 경우에는 `/cc-cmds:implement`를 쓸 것 |
| `/cc-cmds:review` | 에이전트 팀을 활용한 다관점 코드 리뷰 | 사용자가 PR/로컬 diff/파일 경로에 대한 다관점 코드 리뷰(보안/성능/품질 등)를 요청할 때 |
| `/cc-cmds:review-lite` | 2인 팀을 활용한 경량 코드 리뷰 | 빠른 코드 리뷰가 목적이고 다관점 심층 분석이 불필요할 때 (큰 PR coverage gap, 미묘한 race condition·authn bypass 검출률 약화 가능) |
| `/cc-cmds:review-unattended` | 에이전트 팀을 활용한 다관점 코드 리뷰 (무인 — 사람 확인 없이 리포트까지 완주) | 자율 파이프라인 드라이버가 리뷰 스테이지를 헤드리스로 디스패치할 때. 사람이 직접 부르는 경우에는 `/cc-cmds:review`를 쓸 것 |
| `/cc-cmds:review-upgrade` | 리뷰어 구성 강화 분석 (모델·역할 축) | 직전 `/review` Step 3 리뷰어 구성 제안에서 opus 승격이 유의미한 역할이 있는지, 누락된 리뷰 관점을 메울 신규 리뷰어 추가가 필요한지, 또는 과부하 리뷰어 분할이 필요한지 second-opinion으로 검토할 때 |
| `/cc-cmds:visual` | 설계 문서의 화면을 로컬에서 생성·검토하고, Claude Design 에 발행·동기하며, 구현 승인을 사이드카에 쓴다 (대화형, 고정 계정 좌석) | 무인 런이 `검토 통과` 로 남긴 화면을 아침에 발행·캔버스 편집·동기한 뒤 구현을 승인할 때, 또는 사이드카 없는 설계 문서의 화면을 대화형으로 처음 만들 때. 무인 파이프라인 스테이지는 생성에 `/cc-cmds:visual-unattended`, 계획에 `S2P` 단계가 있는 런의 발행·승인에 `/cc-cmds:visual-publish-unattended` 를 쓴다 |
| `/cc-cmds:visual-publish-unattended` | 런 안에서 `검토 통과` 화면을 고정 계정으로 Claude Design 에 발행하고, 사람의 시각 판정 답에 따라 구현 승인·수정 반영·금지 후보 반영을 한다 (무인 — 사람 판단은 중단 기록으로) | 자율 파이프라인이 계획에 동결된 `S2P` 단계를 헤드리스로 파견할 때. 사람이 직접 발행할 때는 `/cc-cmds:visual` 을 쓸 것 |
| `/cc-cmds:visual-unattended` | 동결된 설계 문서의 화면을 로컬에서 생성하고 세 회 안의 검토로 `검토 통과` 까지 올린다 (무인 — 사람 확인 없이 정지 기록) | 자율 파이프라인 드라이버나 라우터가 시각 단계를 헤드리스로 파견할 때. 사람이 직접 부르는 경우에는 `/cc-cmds:visual` 을 쓸 것 |

<!-- SKILLS_TABLE_END -->

## Prerequisites

`/cc-cmds:design`, `/cc-cmds:design-audit` 등 에이전트 팀 기반 커맨드는 **Claude Code 2.1.178 이상**이 필요합니다. 팀원은 nameless background task(`Agent` 도구)로 구동되므로 별도 환경변수 설정은 필요 없습니다(이전에 안내하던 `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS`는 더 이상 요구되지 않습니다).

### 완료 알림 (선택)

**1단계 — 설치** (필수 선결 조건):

```bash
brew install terminal-notifier
brew install jq   # 플러그인 훅 전반의 의존성(PreToolUse 자동 승인, 상태줄 자동 설치)
```

**2단계 — 자연어 요청**:

- **단발 알림** — 사용자가 지정한 시점(작업 완료 등)에 모델이 알림을 1회 발송합니다. 여러 시점을 함께 지정하면 각 시점마다 발송합니다.
- **반복 알림** — 모델이 작업이 진행된 매 turn 종료 직전 자체적으로 알림을 발송합니다 (취소할 때까지). hook이 아닌 모델 판단 기반이라, 모델이 turn 끝의 호출을 놓치면 해당 turn 알림이 누락될 수 있습니다.

**사용 예시** (대화 중 이렇게 말하면 됩니다):

| 이렇게 말하세요 | 동작 |
| --- | --- |
| `"npm run build 끝나면 알림 줘"` | 단발 — 완료 시 1회 |
| `"배포 완료되면 알려줘"` | 단발 — 완료 시 1회 |
| `"PR 리뷰 시작할 때랑 끝날 때 알림 줘"` | 단발 (2회) — 각 시점 발송 |
| `"lint 끝날 때, 빌드 끝날 때, 배포 완료 시 알림 줘"` | 단발 (3회) — 각 시점 발송 |
| `"작업이 70% 정도 끝나면 알림 줘"` | 단발 — 모델 추정 시점 1회 (근사값) |
| `"매 단계마다 알림 줘"` | 반복 — 매 turn 발송; `"알림 취소"`로 중단 |
| `"알림 취소"` | 반복·단발 모두 취소 |

※ **진행률·중간 지점 표현 주의** — `"70% 정도 끝나면"`, `"중간쯤 되면"`처럼 백분율이나 중간 지점을 지정하면, 모델이 작업을 진행하며 **스스로 추정한** 시점에 알림을 1회 보냅니다. 진행률 측정기나 타이머가 따로 동작하는 것이 아니므로 실제 발송 시점은 모델의 주관적 판단에 따른 근사값입니다.

**3단계 — 최초 macOS 권한 승인** (1단계 완료 후): 첫 알림 시 macOS 권한 다이얼로그가 표시됩니다. 미리 트리거하려면 `"알림 테스트 한 번 해줘"`로 발화하여 테스트 알림을 받고 **허용**을 클릭하세요. (Claude Code의 Bash 권한 다이얼로그는 플러그인의 PreToolUse hook이 자동 승인하므로 표시되지 않습니다 — macOS 알림 권한 다이얼로그만 1회 응답하면 됩니다.) 다이얼로그를 놓쳤다면 시스템 설정 → 알림 → terminal-notifier에서 수동 활성화. 권한 거부 후 복구는 셸에서 `terminal-notifier -message 'cc-cmds permission test' -title '[cc-cmds] test' -group cc-cmds-active-notify -sound 'default' -execute ':'` 직접 실행으로 재트리거 (스킬 bypass와 동일 형식이라 banner 외관이 일치).

**배너 클릭** — active-notify 배너, autopilot 런 배너, 일반 세션 훅 배너를 클릭하면 그 배너를 띄운 세션의 iTerm2 창·탭으로 이동하고 tmux window·pane까지 선택합니다. iTerm2 tmux 통합(`tmux -CC`)에서도, iTerm2 탭 안의 일반 tmux에서도 동작합니다. iTerm2가 아닌 터미널, tmux 밖의 세션, 이미 닫힌 pane에서는 클릭해도 아무 일도 일어나지 않습니다. 처음 클릭할 때 macOS가 iTerm2 제어(자동화)를 허용할지 한 번 묻고, 거부하면 클릭은 아무 일도 하지 않습니다. 이 선택은 시스템 설정 → 개인 정보 보호 및 보안 → 자동화에서 되돌릴 수 있습니다.

terminal-notifier가 없거나 macOS가 아니면 알림은 오류 없이 비활성화됩니다.

### 시각 디자인 (Claude Design)

`/cc-cmds:visual` 은 설계 문서의 화면을 로컬에서 만들고 검토한 뒤, Claude Design 에 발행하고 캔버스 편집을 되당겨 구현을 승인하는 대화형 스킬입니다. 무인 런에서는 `/cc-cmds:visual-unattended` 가 화면을 `검토 통과` 까지만 올리고, 발행·동기·구현 승인은 아침에 사람 좌석에서 `/cc-cmds:visual` 로 합니다.

- **문서별 계정**: 발행된 캔버스는 만든 계정에 묶이므로, Claude Design 에 닿는 국면은 문서마다 정해진 계정과 `claude auth status` 의 계정이 같을 때만 진행합니다. 첫 발행이 그 계정을 `docs/visual-account/<slug>.md` 에 기록하고, 이후 그 문서는 기록된 계정으로만 다시 발행·동기합니다. 아직 발행 전인 문서는 `~/.config/cc-cmds/claude-design` 의 `allow = <주소>` 줄들과 `account = <주소>` 줄을 합친 허용 목록 가운데 하나로 로그인하면 됩니다. 이 파일은 사람이 직접 씁니다. 기록 없이 이미 발행된 문서는 `visual-config.sh assign <문서> <주소>` 로 계정을 정해 줘야 하며, 그 전에는 그 국면에서 멈춥니다. 이미 기록된 계정을 허용 목록의 다른 계정으로 옮기려면 런 밖에서 `visual-config.sh move <문서> <주소>` 를 실행합니다(레인 목록 `~/.config/cc-lane/accounts.json` 이 있는 호스트에서는 그 계정으로 로그인된 레인이 있어야 합니다). 다음 발행이 캔버스를 새 계정으로 다시 발행하므로 URL 이 바뀌고, 옛 캔버스의 열린 코멘트는 읽을 수 있으면 다음 다시 생성의 입력으로 옮겨집니다. 대화형 `/cc-cmds:visual` 은 로그인 계정이 문서 계정과 다르고 옮길 수 있으면 멈추는 대신 이동할지 묻고, 무인 런의 `발행-실패` 는 같은 조건에서 `다른 계정으로 이동` 선택지를 냅니다.
- **금지 목록**: 흔히 AI 티로 불리는 패턴의 목록이 처음 쓸 때 `~/.config/cc-cmds/visual-bans` 로 심어지고, 검토자가 찾은 새 패턴은 사람이 하나씩 승인한 뒤에만 더해집니다. 레포 디자인 시스템의 `**금지 해제**` 줄로 항목별로 끌 수 있습니다.
- **검토 렌더**: 검토용 스크린숏은 시스템 Chrome 헤드리스로 찍습니다. Chrome 이 없으면 HTML 만으로 검토하고 그 사실을 사이드카에 적습니다.

## Install

```bash
# 1. 마켓플레이스 등록
/plugin marketplace add Nharu/cc-cmds

# 2. 플러그인 설치
/plugin install cc-cmds@cc-cmds
```

### 상태줄 자동 설치

플러그인을 설치하면 **다음 세션을 시작할 때** cc-cmds 상태줄이 설정 디렉터리(`CLAUDE_CONFIG_DIR`, 없으면 `~/.claude`)의 `settings.json` 에 설치됩니다. 플러그인이 업데이트되어 설치 경로가 바뀌면 세션 시작 시 스스로 다시 맞춥니다.

- **이미 다른 상태줄을 쓰고 있으면 건드리지 않습니다.** cc-cmds 가 설치한 것이 아닌 `statusLine` 은 그대로 둡니다.
- **`jq` 가 없으면 자동 설치만 조용히 비활성화됩니다.** 세션 시작을 막거나 오류를 띄우지 않습니다.
- **처음 여는 폴더에서는** 워크스페이스 신뢰를 수락한 **다음** 세션에서 설치됩니다.
- 최초 설치가 일어난 세션에서 안내문이 한 번 뜹니다. 상태줄이 있으면 화면 하단의 키보드 힌트가 대부분 가려집니다.
- **끄기**: `CC_CMDS_STATUSLINE_AUTOINSTALL=0` 을 설정합니다. **`0` 만이 끄는 값이고, 그 밖의 어떤 값도(미설정 포함) 켜짐입니다** — `=1` 은 끄지 않습니다. 이 변수는 **앞으로의** 자동 설치와 자동 재지정만 막고 **이미 설치된 상태줄은 지우지 않습니다.** 이미 생긴 상태줄을 없애려면 아래 [Uninstall](#uninstall) 을 따릅니다.
- 백업은 설정 파일 옆에 두 개(`settings.json.orig`·`settings.json.prev`)까지만 쌓입니다. 다만 중단된 실행이 임시 파일을 남길 수 있고, 그 정리 방법도 [Uninstall](#uninstall) 에 있습니다.

## Usage

```
/cc-cmds:design <task>
/cc-cmds:design-lite <task>
/cc-cmds:design-audit <design-doc-path> [<note>] [--base]
/cc-cmds:design-upgrade
/cc-cmds:implement <design-doc-path>
/cc-cmds:review [<target>] [<directive>]
/cc-cmds:review-lite [<target>]
```

각 커맨드의 옵션·입력 형태 세부는 아래 [Options](#options) 섹션 참조.

대화형 세션에서는 상태 표시줄이 고른 autopilot 런의 상태를 `autopilot` 패널로 보여 주며(살아 있는 런마다 한 번 저절로 열림), `/autopilot-status` 로 그 패널을 열고 닫는다. 패널은 전체 화면 세션에서 110칸 이상이라 도킹될 때만 보이고, 그 밖의 화면에서는 명령이 안내 한 줄만 띄운다 — 동작 규약과 전체 화면을 켜는 법은 [`plugins/cc-cmds/hooks/README.md`](plugins/cc-cmds/hooks/README.md) 참조.

## Update

```
/plugin update cc-cmds
```

## Uninstall

플러그인은 쓰면서 상태줄만 끄려는 경우가 먼저입니다. 아래 순서대로 읽으세요. 아래의 `<설정 디렉터리>` 는 `CLAUDE_CONFIG_DIR`, 없으면 `~/.claude` 입니다.

### 1. 환경변수는 상태줄을 지우지 않는다

`CC_CMDS_STATUSLINE_AUTOINSTALL=0` 은 **앞으로** 자동 설치와 자동 재지정이 일어나지 않게 할 뿐이고, 이미 설치된 상태줄은 그대로 남습니다. 이 플러그인에는 설정 파일에서 상태줄을 지우는 동작이 없습니다. 이미 생긴 상태줄을 없애려면 다음 절의 방법을 따릅니다.

### 2. 상태줄을 끄는 방법

끄는 방법은 하나입니다 — `<설정 디렉터리>/settings.json` 의 `statusLine` 키를 지웁니다. 이것이 이 플러그인이 그 파일에 쓴 것의 **전부**를 되돌립니다(`refreshInterval` 도 그 키의 하위 키입니다).

- **`settings.json.cc-statusline-owned` 는 지우지 말고 그대로 둡니다.** 그 파일이 있어야 다음 세션이 「사용자가 지웠다」로 읽고 다시 설치하지 않습니다. 지우면 다음 세션에 상태줄이 되살아납니다.
- `statusLine` 객체 안에 손으로 넣어 둔 `padding`·`hideVimModeIndicator` 가 있었다면, 키를 통째로 지울 때 그것도 함께 사라집니다. 그 둘만 남기고 싶으면 `statusLine.command` 와 `statusLine.refreshInterval` 두 하위 키만 지웁니다.

### 3. 형제 파일 정리 (플러그인을 지운 뒤)

플러그인을 제거해도 `settings.json` 의 상태줄 명령은 남습니다. 플러그인과 함께 훅이 사라지므로 스스로 고쳐지지 않으며, 남은 명령은 스크립트가 없으면 설치 전 상태로 돌아갑니다(원래 상태줄이 있었으면 그 명령이, 없었으면 빈 상태줄이 뜹니다). 위 2절로 키를 지운 뒤 플러그인을 제거하고, 그다음 설정 파일 옆의 흔적을 두 줄로 정리합니다. **순서가 고정입니다** — 첫 줄이 락 디렉터리를 먼저 치우지 않으면 둘째 줄이 그것에 부딪혀 rc 1 로 끝납니다(파일들은 지워지지만 오류가 납니다).

```bash
rmdir <설정 디렉터리>/settings.json.cc-statusline.lock 2>/dev/null
rm -f <설정 디렉터리>/settings.json.cc-statusline*
```

둘째 줄은 마커, 소유 비트 파일, 그리고 중단된 실행이 남긴 임시 파일(`settings.json.cc-statusline.tmp.*`·`.bak-tmp.*`·`.mk-tmp.*`)까지 함께 지웁니다. 플러그인을 이미 지운 뒤라면 되살릴 훅이 없으므로 안전합니다. **플러그인을 계속 쓸 생각이면 이 두 줄을 돌리지 않습니다.**

손으로 한 번이라도 상태줄을 설치했던 기기에는 옛 판이 쓰기마다 만든 `settings.json.pre-statusline-<숫자>` 백업이 개수 제한 없이 남아 있습니다. 이 판은 그런 파일을 새로 만들지 않지만 이미 있는 것을 지우지도 않습니다. `settings.json` 은 `env` 블록에 API 키를 담을 수 있고 그 파일들은 그 시점의 축자 사본이므로, 필요 없으면 직접 지웁니다:

```bash
rm -f <설정 디렉터리>/settings.json.pre-statusline-*
```

### 4. 백업 두 슬롯은 복구용 스냅숏

`settings.json.orig` 와 `settings.json.prev` 는 끄는 방법이 아니라 복구용 스냅숏입니다. 앞의 것은 이 플러그인이 **처음** 쓰기 직전의 설정 파일 전체, 뒤의 것은 **직전** 쓰기 직전의 설정 파일 전체입니다. 상태줄만 끄려고 이것을 되돌리면 안 됩니다 — 그 사이에 바뀐 테마·모델·승인된 권한·`env` 블록까지 전부 그때 상태로 돌아갑니다. 이것을 쓰는 경우는 하나뿐입니다: **설정 파일 자체가 손상돼 복구가 필요할 때.** 되돌릴 생각이 없다면 두 이름을 직접 지웁니다:

```bash
rm -f <설정 디렉터리>/settings.json.orig <설정 디렉터리>/settings.json.prev
```

### 5. 지운 상태줄을 다시 받는 방법

위 2절과 정반대 조작입니다. 기기가 둘로 나뉩니다.

- 다른 상태줄이 있어 설치를 건너뛰기만 했던 기기(`settings.json.cc-statusline-owned` 가 없다)는 `statusLine` 키만 지우면 다음 세션에 설치됩니다.
- 한 번이라도 이 플러그인의 상태줄을 가졌던 기기는 `settings.json.cc-statusline-owned` 를 **지우고** 새 세션을 엽니다.

### 플러그인 제거

```
/plugin uninstall cc-cmds
```

## Troubleshooting

- **설정 디렉터리의 `settings.local.json` 에 `statusLine` 을 넣어도 아무 일도 일어나지 않습니다.** Claude Code 가 사용자 설정 디렉터리의 그 파일을 읽지 않기 때문입니다. 상태줄은 같은 디렉터리의 `settings.json` 에 둡니다.
- **`settings.json` 을 심볼릭 링크나 하드 링크로 관리하면(dotfiles 관리자 등) 상태줄이 자동으로 설치되지 않습니다.** 플러그인 업데이트 뒤의 경로 재지정도 일어나지 않고, 마커 `settings.json.cc-statusline` 에 `reason=linked` 가 남습니다. 설치기가 파일을 이름째 갈아 끼우면 링크가 일반 파일로 바뀌어 관리하는 원본과 갈라지기 때문입니다. 상태줄 값은 관리하는 원본에 손으로 넣고, 플러그인이 판올림되면 손으로 다시 겨눕니다.

## Options

<!-- SKILLS_OPTIONS_START -->

- [/cc-cmds:autopilot](#cc-cmdsautopilot)
- [/cc-cmds:autopilot-router-shift](#cc-cmdsautopilot-router-shift)
- [/cc-cmds:dashboard](#cc-cmdsdashboard)
- [/cc-cmds:design](#cc-cmdsdesign)
- [/cc-cmds:design-analyze](#cc-cmdsdesign-analyze)
- [/cc-cmds:design-audit](#cc-cmdsdesign-audit)
- [/cc-cmds:design-audit-unattended](#cc-cmdsdesign-audit-unattended)
- [/cc-cmds:design-base](#cc-cmdsdesign-base)
- [/cc-cmds:design-base-unattended](#cc-cmdsdesign-base-unattended)
- [/cc-cmds:design-discuss-unattended](#cc-cmdsdesign-discuss-unattended)
- [/cc-cmds:design-lite](#cc-cmdsdesign-lite)
- [/cc-cmds:design-reconverge](#cc-cmdsdesign-reconverge)
- [/cc-cmds:design-solo-unattended](#cc-cmdsdesign-solo-unattended)
- [/cc-cmds:design-upgrade](#cc-cmdsdesign-upgrade)
- [/cc-cmds:implement](#cc-cmdsimplement)
- [/cc-cmds:implement-unattended](#cc-cmdsimplement-unattended)
- [/cc-cmds:review](#cc-cmdsreview)
- [/cc-cmds:review-lite](#cc-cmdsreview-lite)
- [/cc-cmds:review-unattended](#cc-cmdsreview-unattended)
- [/cc-cmds:review-upgrade](#cc-cmdsreview-upgrade)
- [/cc-cmds:visual](#cc-cmdsvisual)
- [/cc-cmds:visual-publish-unattended](#cc-cmdsvisual-publish-unattended)
- [/cc-cmds:visual-unattended](#cc-cmdsvisual-unattended)

### /cc-cmds:autopilot

**Usage**: `/cc-cmds:autopilot [의도 또는 대상] [--hotfix] [--urgent] [--report] | /cc-cmds:autopilot --urgent <런 id>`

| Option | Default | Summary |
| --- | --- | --- |
| `<의도 또는 대상>` | _(optional)_ | 이 런이 무엇에 관한 것인지 — 설계 문서 경로(`.md`), 레포 슬러그, PR·브랜치 참조, 또는 아직 산출물이 없는 자유 텍스트 의도. 앵커 종류는 1막의 진입 판정이 정한다. 같은 세션이 연 런이 멈춘 뒤 비우거나 `다시`·`이어서`·`재개` 같은 재개 낱말, 또는 그 런의 의도 문면 그대로 부르면 그 런의 답을 이어받아 새 런을 바로 시작한다(재킥오프). 끝나지 않은 채 멈춘 런은 `다시`·`재킥오프` 같은 재킥 낱말로 부를 때만 이어받아 닫고, 빈 인자·재개 낱말·의도 문면으로는 이어받지 않고 그 런의 재개를 안내한다. 인자 끝에 런 id 를 붙이면(`다시 20261107-6fefac54`, `20261107-6fefac54`) 그 런 하나로 판정하고, 이 세션에 이어갈 런이 여럿이면 어느 런인지 묻는다. |
| `--hotfix` | off (일반 킥오프 — 설계 범위·티어·경로, 요구 인터뷰, 경계 질문을 모두 묻는다) | 핫픽스 킥오프. 의도 되읽기, 대상 레포 확인, 절단점(머지·배포), 계획 승인 네 질문만 하고, 계획은 단독 설계 → 구현 → 리뷰 고정 틀에 리뷰 정책 상한 `선머지후리뷰` 로 얼린다. 나머지 값은 킥오프 기본값 파일과 고정값으로 채워 계획 승인 화면에 모두 보인다. 라우팅 런에서만 기동한다. |
| `--urgent` | off (급하지 않은 런 — 사용 한도 대기에서 차례대로 기다리고, 차용 중인 기증 계정에 들지 않는다) | 급한 런. 킥오프에 붙이면 매니페스트에 `급한 런` 행을 얼려, 한도 대기에서 급하지 않은 대기자보다 앞에 서고 공유로 차용 중인 기증 계정 그룹에 마지막 후보로 들 수 있다. 어느 계획 틀에도 붙고 질문을 더하지 않는다. `--urgent <런 id>` 하나만 주면 킥오프가 아니라 이미 도는 그 런에 급함을 다는 표시 모드다. 핫픽스 킥오프는 이 플래그 없이도 급한 런이다. |
| `--report` | off (킥오프 모드 — 1막 인터뷰 후 드라이버 기동) | 아침 보고 모드. 그 런의 매니페스트·원장·보고서, 설계 문서, 그리고 매니페스트나 `run` 행이 없을 때 킥오프 흔적을 읽어 한국어로 렌더링만 하고, 새 런을 시작하지 않는다. |
| `--successor <원천 런 id>` | off (사람이 부르는 킥오프·보고 모드) | 사람이 부르는 모드가 아니다. 좌석 없이 끝난 런을 호스트 틱이 판정할 때 `successor.sh session` 이 띄운 헤드리스 세션만 이 모드로 부른다. 그 런의 호스트 선점을 이 세션이 쥐고 있지 않으면 아무것도 쓰지 않고 끝나고, 쥐고 있으면 좌석과 같은 재킥오프 절차로 후속 런의 매니페스트를 얼리기까지만 하고 기동하지 않는다. |

> _Parsing (`<의도 또는 대상>`): `$ARGUMENTS` 전체를 의도로 읽는다. `.md` 토큰이 있으면 문서 앵커 후보로 우선 해석하되, 최종 앵커 종류는 진입 판정과 사용자 확인이 정한다. 재킥오프인지는 1막 맨 앞의 판별이 닫힌 낱말 목록, 인자 끝의 런 id, 이 세션 런들의 의도 문면으로 정한다. 끝의 런 id 는 그 런 하나로 판정하고(이 세션의 런이 아니면 이유를 알리고 멈춘다), 이 세션에 이어갈 런이 여럿이면 어느 런인지 묻고, 그 밖의 인자는 새 런이다. 인자가 정확히 `--urgent` 와 런 id 꼴(`YYYYMMDD-` 뒤 16진 8자리) 토큰 하나일 때만 도중 급함 표시 모드이고, 그 밖에 `--urgent` 가 붙은 인자는 급한 킥오프의 의도로 읽는다 — `--urgent --hotfix` 는 핫픽스 킥오프, `--urgent --report` 는 인자 오류다._

### /cc-cmds:autopilot-router-shift

**Usage**: `(사람이 치는 커맨드가 아니다 — gate.sh act --kind router-shift 가 claude -p 로 넘긴다)`

_`autopilot` 의 Act 2b 를 대신 도는 헤드리스 좌석이다. 사람에게 묻는 자리도, 배너를 띄우는 자리도, 진행 채널을 여는 자리도 아니다 — 그 셋은 전부 리드에 남는다. 이 샤드가 하는 것은 스냅숏을 읽고 한 행위를 정해 게이트에 넘기는 것뿐이며, 끝날 때 후임이 읽을 인수인계 행 하나를 남긴다._

### /cc-cmds:dashboard

**Usage**: `/cc-cmds:dashboard [<run-id>]`

| Option | Default | Summary |
| --- | --- | --- |
| `<run-id>` | _(optional)_ | 링크가 바로 가리킬 런 id. 없으면 전체 런 목록 링크를 낸다. |

> _Parsing (`<run-id>`): 인자 전체를 런 id 하나로 쓴다. 비어 있으면 목록 링크다._

### /cc-cmds:design

**Usage**: `/cc-cmds:design <task>`

| Option | Default | Summary |
| --- | --- | --- |
| `<task>` | (required) | 설계 토론을 진행할 작업 주제 (자유형 한국어/영문 텍스트). |

### /cc-cmds:design-analyze

**Usage**: `/cc-cmds:design-analyze <design-doc-path> [--no-codebase] [--report-only]`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 분석 대상 제3자 설계 문서 경로 (`.md`). 원본은 절대 수정하지 않음. |
| `--no-codebase` | off (코드베이스 grounding 활성) | 코드베이스 교차검증 비활성화 — 문서 자체만으로 분석 (doc-only 모드). |
| `--report-only` | off (산출물 대화형 선택) | Step 7 산출물 선택 대화만 건너뛰고 보고서만 생성. Step 6 워크스루(발견별 검토)는 그대로 유지 — 완전 비대화 아님(산출물 범위 한정 플래그). |

### /cc-cmds:design-audit

**Usage**: `/cc-cmds:design-audit <design-doc-path> [<note>] [--base]`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 감사 대상 설계 문서 경로 (`.md`). 첫 리더 spawn 직전의 sha256으로 동결되며, 감사가 끝날 때까지 어떤 바이트도 수정되지 않는다. |
| `<note>` | _(optional)_ | 문서 경로 뒤 자유 텍스트. 전 리더에게 **축어로 동일하게** 주입되는 초점 메모 (리더별로 다르게 주면 보강 통계가 무의미해지므로 금지). |
| `--base` | off | base 설계 문서 모드 — 기존 내용의 정합·완결만 감사하고 신규 구현 세부 제안을 금지한다. FE 파이프라인이 확장한 base 문서의 호출 형태. |

### /cc-cmds:design-audit-unattended

**Usage**: `/cc-cmds:design-audit-unattended <design-doc-path> [<note>] [--base]`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 감사 대상 설계 문서 경로 (`.md`). 드라이버가 메인 워크트리 절대 경로로 넘긴다. 첫 리더 spawn 직전의 sha256으로 동결된다. |
| `<note>` | _(optional)_ | 문서 경로 뒤 자유 텍스트. 전 리더에게 **축어로 동일하게** 주입되는 초점 메모. |
| `--base` | off | base 설계 문서 모드 — 기존 내용의 정합·완결만 감사하고 신규 구현 세부 제안을 금지한다. |

### /cc-cmds:design-base

**Usage**: `/cc-cmds:design-base <task> | --split <문서>`

| Option | Default | Summary |
| --- | --- | --- |
| `<task>` | (required) | 베이스 설계를 진행할 작업 주제 (자유형 한국어/영문 텍스트). `--split` 모드에서는 쓰지 않는다. |
| `--split <문서>` | off | 분할 모드 — 동결·감사를 마친 베이스 설계 문서를 다시 점검하고, 고른 트래커에 베이스 티켓과 각 티켓을 발행하거나 문서만으로 분할을 기록한다. |

> _Parsing (`<task>`): `$ARGUMENTS` 에 `--split` 토큰이 없으면 전체가 작업 주제다._

> _Parsing (`--split <문서>`): `--split` 다음의 첫 `.md` 토큰이 베이스 문서 경로다. 있으면 설계 흐름(Step 1–7)은 돌지 않는다._

### /cc-cmds:design-base-unattended

**Usage**: `/cc-cmds:design-base-unattended <brief-or-doc-path> [<task-sentence>] | --split <문서>`

| Option | Default | Summary |
| --- | --- | --- |
| `<brief-or-doc-path>` | (required) | 좌석 파견: `docs/design-brief/{slug}.md` — `design-base` 좌석이 쓴 인터뷰 브리프. 드라이버 파견: 베이스 설계 문서 경로(메인 워크트리 절대 경로 — 아직 없을 수 있다). |
| `<task-sentence>` | _(optional)_ | 드라이버 파견에서만 — 매니페스트 `## 의도` 의 첫 줄. |
| `--split <문서>` | off | 분할 단계 — 감사를 마친 베이스 문서를 다시 점검하고 매니페스트 `베이스 발행` 행대로 트래커에 발행하거나 문서만으로 기록한다. 드라이버 파견에서만 쓴다. |

> _Parsing (`<brief-or-doc-path>`): `$ARGUMENTS`의 첫 `.md` 토큰. 어느 파견인지는 `CC_PIPELINE_RUN_ID` 의 유무로 가른다._

> _Parsing (`<task-sentence>`): 첫 `.md` 토큰 이후의 모든 내용. 좌석 파견과 `--split` 에서는 무시한다._

> _Parsing (`--split <문서>`): `--split` 다음의 첫 `.md` 토큰이 베이스 문서 경로(메인 워크트리 절대 경로)다._

### /cc-cmds:design-discuss-unattended

**Usage**: `/cc-cmds:design-discuss-unattended <brief-or-doc-path> [<task-sentence>]`

| Option | Default | Summary |
| --- | --- | --- |
| `<brief-or-doc-path>` | (required) | 좌석 파견: `docs/design-brief/{slug}.md` — 좌석이 쓴 인터뷰 브리프. 드라이버 파견: 설계 문서 경로(메인 워크트리 절대 경로, 드라이버가 준다 — 아직 없을 수 있다). |
| `<task-sentence>` | _(optional)_ | 드라이버 파견에서만 — 매니페스트 `## 의도` 의 첫 줄. 인터뷰 브리프가 없을 때 과제 문면이 되는 한 문장. |

> _Parsing (`<brief-or-doc-path>`): `$ARGUMENTS`의 첫 `.md` 토큰. 어느 파견인지는 이 인자가 아니라 `CC_PIPELINE_RUN_ID` 의 유무로 가른다._

> _Parsing (`<task-sentence>`): 첫 `.md` 토큰 이후의 모든 내용. 좌석 파견에서는 무시한다._

### /cc-cmds:design-lite

**Usage**: `/cc-cmds:design-lite <task>`

| Option | Default | Summary |
| --- | --- | --- |
| `<task>` | (required) | 설계 토론을 진행할 작업 주제 (자유형 한국어/영문 텍스트). |

### /cc-cmds:design-reconverge

**Usage**: `/cc-cmds:design-reconverge <design-doc-path> <scope>`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 재수렴 대상 설계 문서 경로 (`.md`). 드라이버와 라우터 교대가 메인 워크트리 절대 경로로 넘긴다. |
| `<scope>` | (required) | 재수렴 스코프. `R<n>` 형태의 잔여 검증 항목 식별자, `(정규화 파일 경로, 카테고리 태그)` 형태의 문제 동일성, `감사 종합 요구 <중단 기록 절대 경로>` 형태의 채택된 감사 종합 요구, `구속 티어 이탈 <중단 기록 절대 경로>` 형태의 사람이 재수렴을 고른 구속 티어 이탈, `설계 수준 잔여 <리뷰 리포트 절대 경로>` 형태의 확인 리뷰가 설계 수준으로 분류한 잔여 발견, `상한 P0 잔여 <리뷰 리포트 절대 경로>` 형태의 앞 런이 확인 리뷰 상한에서 남긴 P0 발견, 또는 `잔여 동결 재검토 <중단 기록 절대 경로>` 형태의 사람이 `골격 재검토` 를 고른 사다리 정지, 또는 경로 없는 문구 `감사 골격급` 형태의 무인 감사가 상한 안의 회차에서 낸 골격급 결함(보고서는 설계 문서에서 유도한다), 또는 `승인 화면 반영 <시각-판정 중단 기록 절대 경로>` 형태의 사람이 승인한 화면 문구·구조를 설계 문서에 반영하는 범위. |

> _Parsing (`<design-doc-path>`): `$ARGUMENTS`의 첫 `.md` 토큰을 경로로 해석._

> _Parsing (`<scope>`): 첫 `.md` 토큰 이후의 모든 내용. 비어 있으면 중단 기록을 남기고 정지 — 스코프 없는 재설계는 이 스킬이 하는 일이 아니다._

### /cc-cmds:design-solo-unattended

**Usage**: `/cc-cmds:design-solo-unattended <doc-path> [<task-sentence>]`

| Option | Default | Summary |
| --- | --- | --- |
| `<doc-path>` | (required) | 설계 문서 경로(메인 워크트리 절대 경로, 드라이버가 준다 — 아직 없을 수 있다). |
| `<task-sentence>` | _(optional)_ | 매니페스트 `## 의도` 의 첫 줄. 인터뷰 기록이 없을 때 과제 문면이 되는 한 문장. |

> _Parsing (`<doc-path>`): `$ARGUMENTS`의 첫 `.md` 토큰. 드라이버 파견 전용이라 `CC_PIPELINE_RUN_ID` 가 비어 있으면 아무것도 쓰지 않고 끝난다._

> _Parsing (`<task-sentence>`): 첫 `.md` 토큰 이후의 모든 내용._

### /cc-cmds:design-upgrade

**Usage**: `/cc-cmds:design-upgrade`

_이 커맨드는 별도 인자를 받지 않으며, 직전 `/design` 팀 구성 제안이 현재 대화 컨텍스트에 있어야 동작한다. 모델 승격과 역할 추가·분할은 강화가 유의미할 때만 제안하며, 그 외에는 유지 사유를 제시한다. 독립 실행 시 결과가 불정확할 수 있다._

### /cc-cmds:implement

**Usage**: `/cc-cmds:implement <design-doc-path> [scope-directive]`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 구현 대상 설계 문서 경로 (`.md`). |
| `[scope-directive]` | _(optional)_ | 구현 범위를 좁히는 자유형 자연어 지시문 (예: `"Phase 2"`, `"PR #0"`). |

> _Parsing (`<design-doc-path>`): `$ARGUMENTS`의 첫 `.md` 토큰을 경로로 해석. 이후 토큰은 scope directive로 전달._

> _Parsing (`[scope-directive]`): 첫 `.md` 토큰 이후의 모든 내용. 단일 바깥쪽 쌍따옴표로 감싸져 있으면 그 쌍만 제거하고 안쪽 따옴표·구두점은 보존._

### /cc-cmds:implement-unattended

**Usage**: `/cc-cmds:implement-unattended <design-doc-path> [scope-directive]`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 구현 대상 설계 문서 경로 (`.md`). 드라이버가 메인 워크트리 절대 경로로 넘긴다. |
| `[scope-directive]` | _(optional)_ | 구현 범위를 좁히는 자유형 자연어 지시문. 드라이버가 세그먼트 범위를, 라우터의 수정 재파견이 리뷰 리포트의 수정 대상을 이 자리에 싣는다. |

> _Parsing (`<design-doc-path>`): `$ARGUMENTS`의 첫 `.md` 토큰을 경로로 해석. 이후 토큰은 scope directive로 전달._

> _Parsing (`[scope-directive]`): 첫 `.md` 토큰 이후의 모든 내용. 단일 바깥쪽 쌍따옴표로 감싸져 있으면 그 쌍만 제거하고 안쪽 따옴표·구두점은 보존._

### /cc-cmds:review

**Usage**: `/cc-cmds:review [<target>] [--base-sha <sha>] [--declared-files <csv>] [--expand <분야>[,<분야>]] [<directive>]`

| Option | Default | Summary |
| --- | --- | --- |
| `<target>` | _(optional)_ | 리뷰 대상. 입력 형태에 따라 PR/브랜치/파일 모드로 자동 분기. |
| `<directive>` | _(optional)_ | 리뷰 관점 지시문. `<target>` 뒤에 자연어로 부가 (예: "보안 중심으로"). |
| `--base-sha <sha>` | off (`gh pr view … baseRefName` 또는 기본 브랜치에서 base 를 스스로 유도) | diff 의 base 를 호출자가 지정. 이미 base 를 아는 호출자(파이프라인 드라이버 등)가 리뷰의 재유도를 없애기 위해 넘긴다. 넘겨받은 값은 신뢰하지 않고 `git merge-base --is-ancestor` 로 검증하며, 검증에 실패하면 기존 유도로 폴백하고 그 사실을 리포트 개요에 남긴다. |
| `--declared-files <csv>` | off (변경 파일 집합을 diff 에서만 유도) | 이 변경이 건드리기로 **선언된** 파일 집합(쉼표 구분). diff 는 무엇이 바뀌었는지만 말하고 무엇이 바뀌기로 되어 있었는지는 말하지 않으므로, 선언 밖 파일이 리뷰 범위 안에 있을 때 그것을 지목할 수 있게 한다. |
| `--expand <분야>[,<분야>]` | off (기술 분야만 리뷰 — 기획서 없이 추정한 요구 지적과 문서 표현 다듬기는 등급 없이 `## 범위 밖 관찰` 절에만 남는다) | 기본에서 빠진 리뷰 분야를 연다. 값은 `요구`(적힌 근거 없이 추정한 제품·기획 요구 판단)와 `문서표현`(사람이 읽는 문서의 문장 다듬기·구성·설명 보강·뜻을 바꾸지 않는 오탈자) 둘이다. 열린 분야의 발견은 같은 심각도 기준으로 등급을 받는다. |

**`<target>` 입력 형태별 처리:**

- **PR URL** — `https://github.com/owner/repo/pull/42` → PR 번호 추출 후 `gh pr view`로 메타데이터 수집
- **PR 번호** — `42` → 숫자만일 때 PR 번호로 해석
- **브랜치 이름** — `feat/auth-flow` → 하이픈·영문 포함 시 브랜치로 해석, `gh pr list --head`로 연관 PR 조회
- **파일/디렉토리 경로** — `src/auth/` → 파일 리뷰 모드; `gh` 명령 사용 안 함
- **혼합 (타겟 + 지시문)** — `PR #42 보안 중심으로` → 타겟 추출 후 지시문을 팀 구성·컨텍스트 패키지·보고서에 전파. **지시문은 깊이/커버리지에만 영향**; severity는 기술 기준으로 독립 평가.
- **(생략)** — 빈 입력 시 현재 브랜치/PR 자동 감지 체인 실행

> _Parsing (`<target>`): 숫자만 포함된 토큰(`42`)은 PR 번호, 하이픈·영문 포함 토큰(`42-fix-bug`)은 브랜치로 해석. 순수 숫자 + 브랜치 동시 존재 시 PR 번호 우선. 어느 형태에도 해당되지 않으면 `AskUserQuestion`으로 명확화._

> _Parsing (`<directive>`): 지시문은 severity 기준을 변경하지 않음 — 리뷰 팀 구성과 컨텍스트 가중치에만 영향. 인식된 플래그와 그 값을 뺀 나머지가 지시문이며, 인식되지 않는 `--` 토큰은 지시문으로 흡수하지 않고 경고 후 폐기한다._

> _Parsing (`--base-sha <sha>`): `--base-sha` 다음 토큰을 값으로 취한다. 값이 없으면 플래그를 무시하고 기존 유도를 쓴다. 이 토큰과 값은 `<directive>` 추출 전에 인자열에서 제거된다._

> _Parsing (`--declared-files <csv>`): `--declared-files` 다음 토큰을 값으로 취한다. 쉼표·공백을 포함할 수 있으므로 인용 부호로 감싸 넘긴다. 이 토큰과 값은 `<directive>` 추출 전에 인자열에서 제거된다._

> _Parsing (`--expand <분야>[,<분야>]`): `--expand` 다음 토큰을 값으로 취해 쉼표로 나눈다. 두 번 주면 합집합이고, 모르는 값은 경고 한 줄과 함께 버리며, 남은 값이 없으면 플래그를 주지 않은 것과 같다. 이 토큰과 값은 `<directive>` 추출 전에 인자열에서 제거된다. 분야는 이 플래그로만 열린다 — 지시문은 분야를 열지 않는다._

### /cc-cmds:review-lite

**Usage**: `/cc-cmds:review-lite [<target>] [--base-sha <sha>] [--declared-files <csv>] [--expand <분야>[,<분야>]]`

| Option | Default | Summary |
| --- | --- | --- |
| `<target>` | _(optional)_ | 리뷰 대상 (PR 번호/URL, 브랜치, 파일/디렉토리, 또는 생략 시 현재 브랜치 자동 감지). PR 크기 무관 — 큰 PR 은 report 의 *리뷰 범위* 섹션에 미커버 영역 명시. |
| `--base-sha <sha>` | off (`gh pr view … baseRefName` 또는 기본 브랜치에서 base 를 스스로 유도) | diff 의 base 를 호출자가 지정. 넘겨받은 값은 `git merge-base --is-ancestor` 로 검증하며, 실패하면 기존 유도로 폴백하고 그 사실을 리포트 개요에 남긴다. lite 에서도 동일하다. |
| `--declared-files <csv>` | off (변경 파일 집합을 diff 에서만 유도) | 이 변경이 건드리기로 선언된 파일 집합(쉼표 구분). diff 는 무엇이 바뀌었는지만 말하므로, 선언 밖 파일을 지목할 수 있게 한다. |
| `--expand <분야>[,<분야>]` | off (기술 분야만 리뷰 — 추정한 요구 지적과 문서 표현 다듬기는 등급 없이 `## 범위 밖 관찰` 절에만 남는다) | 기본에서 빠진 리뷰 분야를 연다. 값은 `요구`와 `문서표현` 둘이며, 고정 2인 가운데 코드 품질·로직 리뷰어가 맡는다. lite 는 문서를 받는 길이 없어 기획서는 늘 없음이다 — 기획서와 대조하려면 /cc-cmds:review 를 쓴다. |

> _Parsing (`--base-sha <sha>`): `--base-sha` 다음 토큰을 값으로 취한다. 값이 없으면 플래그를 무시하고 기존 유도를 쓴다._

> _Parsing (`--declared-files <csv>`): `--declared-files` 다음 토큰을 값으로 취한다. 쉼표·공백을 포함할 수 있으므로 인용 부호로 감싸 넘긴다._

> _Parsing (`--expand <분야>[,<분야>]`): `--expand` 다음 토큰을 값으로 취해 쉼표로 나눈다. 두 번 주면 합집합이고, 모르는 값은 경고 한 줄과 함께 버리며, 남은 값이 없으면 플래그를 주지 않은 것과 같다. 이 토큰과 값은 대상 뒤 여분 토큰 판정 전에 인자열에서 제거된다._

### /cc-cmds:review-unattended

**Usage**: `/cc-cmds:review-unattended <target> [--report-path <abs-path>] [--base-sha <sha>] [--declared-files <csv>] [--seat-commits <list>] [--post-merge <commit>] [--merged <commit>] [--judge-head <sha>] [--slice <id>] [--expand <분야>[,<분야>]] [--basis-cycle <n>] [--basis-review-head <sha>] [--basis-report-path <abs-path>] [--resolve-basis-cycle <n>] [--resolve-basis-head <sha>] [--resolve-base <sha>] [--recover --scratch-dir <abs-path>] [--lead-fix <abs-path>] [--recheck <abs-path>] [--pr-head <sha>] [--depth 전체|가벼움] [--post-ready] [<directive>]`

| Option | Default | Summary |
| --- | --- | --- |
| `<target>` | (required) | 리뷰 대상. 드라이버가 방금 만든 PR 번호나 브랜치를 넘긴다. |
| `<directive>` | _(optional)_ | 리뷰 관점 지시문. severity 기준은 바꾸지 않고 팀 구성과 컨텍스트 가중치에만 영향. |
| `--report-path <abs-path>` | off (리포트를 cwd 상대 `docs/reviews/{slug}.md`에 기록) | 뒤에 오는 **메인 워크트리 절대 경로**에 리포트를 기록한다. 세그먼트 워크트리에서 실행될 때 리포트가 그 트리에 떨어져 철거와 함께 파괴되는 것을 막는 유일한 수단. |
| `--base-sha <sha>` | off (`gh pr view … baseRefName` 또는 기본 브랜치에서 base 를 스스로 유도) | diff 의 base 를 드라이버가 지정. 드라이버는 세그먼트가 갈라져 나온 base 를 이미 알고 있으므로, 이 값이 있으면 리뷰가 그것을 다시 유도하지 않는다. 넘겨받은 값은 신뢰하지 않고 `git merge-base --is-ancestor` 로 검증하며, 실패하면 기존 유도로 폴백하고 그 사실을 리포트 개요에 남긴다. |
| `--declared-files <csv>` | off (변경 파일 집합을 diff 에서만 유도) | 이 세그먼트가 건드리기로 **선언된** 파일 집합(쉼표 구분). diff 는 무엇이 바뀌었는지만 말하고 무엇이 바뀌기로 되어 있었는지는 말하지 않으므로, 선언 밖 파일이 리뷰 범위 안에 있을 때 그것을 지목할 수 있게 한다. |
| `--seat-commits <list>` | off (이 세그먼트에 좌석이 적용한 강제 표면 편집이 없다) | 사람 승인 뒤 게이트가 이 세그먼트 브랜치에 만든 좌석 적용 커밋 목록(`<sha> (<경로>, …); …`). 그 커밋이 바꾼 파일은 선언 집합 안이므로 리뷰 범위이며, 리뷰는 그 변경을 다른 커밋과 똑같이 읽고 개요에 커밋과 경로를 한 줄로 남긴다. |
| `--post-merge <commit>` | off (머지 전 리뷰 — 머지 커밋에서 아무것도 다시 돌리지 않는다) | 머지 먼저(선머지후리뷰) 세그먼트의 사후 리뷰. 값은 다시 검증할 커밋 — 베이스에 생긴 머지 커밋, 또는 브랜치가 머지된 것보다 앞선 커밋을 지녔을 때(아직 머지되지 않은 리드 수정) 게이트가 고른 브랜치 팁. PR 대상은 열린 PR 과 닫힌 PR 모두에서 브랜치로 풀고, 그 커밋을 분리 체크아웃에 꺼내 설계 문서의 재현 절차와 이 슬라이스 몫의 구현 시 검증 레시피를 다시 돌려 결과를 리포트에 남기며, 실패는 P0 로 적는다. 몫이 아닌 항목은 `미실행` 으로 적는다(Step 1). diff 기준은 그대로 `--base-sha`...브랜치 팁. |
| `--merged <commit>` | off (머지된 PR 은 정지 사유) | 사람이 리뷰보다 먼저 머지해 머지 대조가 미포함 위반이 된 리뷰 먼저(선리뷰후머지) 세그먼트의 덮는 리뷰. 값은 베이스에 생긴 머지 커밋. PR 대상은 열린 PR 과 닫힌 PR 모두에서 브랜치로 풀어 가장 최근 PR 을 대상으로 삼고, diff 는 `--base-sha`...PR 의 head 다. `--post-merge` 와 달리 머지 커밋에서 설계 점검을 다시 돌리지 않고, 개요에 머지 커밋을 지목하는 한 줄만 남긴다. `--post-merge` 와 함께 오면 `--post-merge` 가 이긴다. |
| `--judge-head <sha>` | off | 머지된 PR 을 입양한 세그먼트의 판정 헤드(워크트리 HEAD). 지적·줄 번호·`리뷰 HEAD` 의 기준. |
| `--slice <id>` | off (슬라이스 범위를 적용하지 않고 모든 발견을 센다 — 개요에 `적용 안 됨 — 인자 없음`) | 이 세그먼트가 구현한 설계 슬라이스 id. 지시문의 `설계는 <doc>` 이 가리키는 설계 문서의 `## 구현 슬라이싱` 에서 같은 id 의 블록을 이 슬라이스의 범위로 읽고, 다른 선언 슬라이스에 배정된 P1·P2·P3 발견을 `## 다른 슬라이스 몫 (집계 제외)` 절로 옮겨 집계에서 뺀다. 문서·절·블록이 없으면 모두 센다. |
| `--expand <분야>[,<분야>]` | off (기술 분야만 리뷰 — 추정한 요구 지적과 문서 표현 다듬기는 등급 없이 `## 범위 밖 관찰` 절에만 남는다) | 기본에서 빠진 리뷰 분야를 연다. 값은 `요구`와 `문서표현` 둘이다. 드라이버와 게이트가 매니페스트 계획의 `review_expand` 를 리뷰 파견마다 싣는다. 분야는 이 플래그로만 열리며, 앵커 브리프의 의도 문장이나 `## 실행 계획` 블록은 분야를 열지 않는다. `--lead-fix` 는 이 플래그를 읽지 않는다. |
| `--basis-cycle <n>` | off (delta mode is not attempted; review runs full) | The 사이클 number of this segment's most recent FULL review cycle. Required together with --basis-review-head and --basis-report-path to attempt delta mode — all three or none. Any one missing or malformed drops the whole attempt to a full review, never a halt. |
| `--basis-review-head <sha>` | off (delta mode is not attempted; review runs full) | The 리뷰 HEAD of the cycle named by --basis-cycle. Verified with git merge-base --is-ancestor against the target head named explicitly, never the caller's ambient HEAD. On failure, or when the three-flag set is incomplete or malformed, the arm falls back to a full review and records why in the report overview. |
| `--basis-report-path <abs-path>` | off (delta mode is not attempted; review runs full) | Main-worktree absolute path to the --basis-cycle report — the source of the prior findings this cycle re-adjudicates. Read-only; never written by this arm. Must be absolute or it is treated as malformed. |
| `--resolve-basis-cycle <n>` | off (resolution mode is not attempted; review runs full) | The 사이클 number of this segment's last cycle that is not a resolution, whose 리뷰 HEAD a base resolution merged onto the base. Required together with --resolve-basis-head and --resolve-base to attempt resolution mode — all three or none. Any one missing or malformed drops the whole attempt to a full review, never a halt. |
| `--resolve-basis-head <sha>` | off (resolution mode is not attempted; review runs full) | B — the 리뷰 HEAD of the cycle named by --resolve-basis-cycle. Must be an ancestor of the target head named explicitly. |
| `--resolve-base <sha>` | off (resolution mode is not attempted; review runs full) | T — the base the resolution merged, as the gate's 베이스 판정 row named it. The review reads only what `<target head> ^B ^T` adds, with --remerge-diff. |
| `--recover` | off (팀을 띄워 Steps 2~4 를 정상 수행) | Steps 2~4 를 통째로 대체해 팀을 하나도 띄우지 않고, 드라이버가 지명한 위트니스 scratch 디렉터리의 디스크 내용만으로 리포트를 합성한다. 크래시로 죽은 리뷰 스테이지의 부분 산출물을 되살리는 경로. |
| `--scratch-dir <abs-path>` | off (지명 없음 — 후보를 열거하고 하나가 지명될 때까지 아무것도 복구하지 않는다) | 드라이버가 지명한 위트니스 scratch 디렉터리. 한 논리 세그먼트가 여러 번 재시도되면 디렉터리도 여럿이고 각 시도가 자기 원장에서 `epoch 1` 을 얻으므로, 어느 시도를 관측했는지 아는 드라이버만 지명할 수 있다. |
| `--lead-fix <abs-path>` | off (리뷰 모드 — 코드를 고치지 않는다) | 리드 수정 모드. 뒤에 오는 상한 리포트의 P0·P1 항목만 리드가 직접 고쳐 세그먼트 브랜치에 커밋하고(대상 절단점이 push 를 인가하면 민 뒤), 항목마다 `수정됨` 또는 `수정 불가 — <사유>` 한 줄을 적은 수정 기록을 리포트 옆에 남긴다. 팀을 띄우지 않고 새 리포트를 쓰지 않는다. |
| `--recheck <abs-path>` | off (상한 리포트 항목을 다시 판정하지 않는다) | 확인 리뷰. 평소의 리뷰를 그대로 돌리면서, 뒤에 오는 상한 리포트의 P0·P1 항목을 리드 수정의 수정 기록과 함께 항목마다 코드에서 다시 판정하고, 중복을 걷어 이번 사이클의 발견과 합쳐 센다. |
| `--pr-head <sha>` | off (PR 의 head 를 원격에서 읽어 diff 끝으로 쓴다) | 리뷰어 런의 고정 헤드. 리뷰 전용 세그먼트를 계획할 때 게이트가 원격의 PR 헤드와 대조해 고정한 커밋이다. 이 값이 있으면 diff 는 `git diff <--base-sha>...<pr-head>` 이고 `리뷰 HEAD` 줄도 이 sha 다 — 리뷰 중에 작성자가 브랜치를 옮겨도 리뷰와 게시는 같은 커밋을 본다. PR 헤드의 파일은 cwd 가 아니라 세그먼트 워크트리에서 읽는다(Step 1). |
| `--depth 전체|가벼움` | 전체 (Step 3 의 팀 구성 그대로) | 리뷰 깊이. `가벼움` 은 Step 3 의 팀 구성 대신 단일 라운드의 작은 구성 — 대화형 `review-lite` 의 단일 라운드와 같은 수·역할의 리뷰어 — 으로 리뷰한다. 리포트 형식·등급 판정선·게시 항목은 깊이와 무관하게 같다. |
| `--post-ready` | off (게시 항목 절을 쓰지 않는다) | 리포트에 `## 게시 항목` 절을 쓴다 — P0·P1 지적마다 게시용 한 항목. 이 스테이지는 그래도 게시하지 않으며, 게시는 게이트의 `act --kind review-post` 가 이 절을 읽어 한다. |

> _Parsing (`<target>`): 숫자만 포함된 토큰은 PR 번호, `https://github.com/<owner>/<repo>/pull/<n>` 형태는 그 레포의 PR 번호(리뷰어 런이 넘긴다), 하이픈·영문 포함 토큰은 브랜치로 해석. 어느 형태에도 해당되지 않으면 중단 기록을 남기고 정지._

> _Parsing (`<directive>`): 타겟과 인식된 플래그(`--report-path`·`--base-sha`·`--declared-files`·`--seat-commits`·`--post-merge`·`--merged`·`--judge-head`·`--slice`·`--expand`·`--basis-cycle`·`--basis-review-head`·`--basis-report-path`·`--resolve-basis-cycle`·`--resolve-basis-head`·`--resolve-base`·`--recover`·`--scratch-dir`·`--lead-fix`·`--recheck`·`--pr-head`·`--depth`·`--post-ready`)의 값을 뺀 나머지. 인식되지 않는 `--` 토큰은 지시문으로 흡수하지 않고 폐기하며, 폐기 사실을 리포트에 한 줄 남긴다._

> _Parsing (`--report-path <abs-path>`): `--report-path` 다음 토큰을 값으로 취한다. 값이 없거나 절대 경로가 아니면 중단 기록을 남기고 정지._

> _Parsing (`--base-sha <sha>`): `--base-sha` 다음 토큰을 값으로 취한다. 값이 없으면 플래그를 무시하고 기존 유도를 쓴다 — 정지하지 않는다. 원격 없는 저장소의 브랜치 대상은 예외다 — 값이 없거나 검증에 실패하면 중단 기록을 남기고 정지한다._

> _Parsing (`--declared-files <csv>`): `--declared-files` 다음 토큰을 값으로 취한다. 쉼표·공백을 포함할 수 있어 드라이버가 인용 부호로 감싸 넘긴다. 값이 없으면 플래그를 무시한다 — 정지하지 않는다._

> _Parsing (`--seat-commits <list>`): `--seat-commits` 다음 토큰을 값으로 취한다. 공백·괄호·쌍반점을 포함하므로 드라이버가 인용 부호로 감싸 넘긴다. 값이 없으면 플래그를 무시한다 — 정지하지 않는다._

> _Parsing (`--post-merge <commit>`): `--post-merge` 다음 토큰을 값으로 취한다. 값이 없으면 플래그를 버리고 개요에 한 줄 남긴다 — 정지하지 않는다._

> _Parsing (`--merged <commit>`): `--merged` 다음 토큰을 값으로 취한다. 값이 없으면 플래그를 버리고 개요에 한 줄 남긴다 — 정지하지 않는다. `--post-merge` 와 함께 오면 `--merged` 를 버리고 개요에 한 줄 남긴다._

> _Parsing (`--judge-head <sha>`): 다음 토큰이 값. 정지·버림 조건은 Step 1 의 `--judge-head` 불릿._

> _Parsing (`--slice <id>`): `--slice` 다음 토큰을 값으로 취한다. 값이 없으면 플래그를 버리고 개요에 한 줄 남긴다 — 정지하지 않는다._

> _Parsing (`--expand <분야>[,<분야>]`): `--expand` 다음 토큰을 값으로 취해 쉼표로 나눈다. 두 번 주면 합집합이다. 값이 없거나 모르는 값이면 정지하지 않고 버리며 개요에 한 줄 남긴다. 남은 값이 없으면 플래그를 주지 않은 것과 같다._

> _Parsing (`--basis-cycle <n>`): `--basis-cycle` takes the next token as its value. Missing, or not a positive integer, or either companion flag itself missing or malformed → all three are treated as absent for this call; full review, no halt. One overview line records the attempt only when at least one of the three was actually supplied on argv._

> _Parsing (`--basis-review-head <sha>`): `--basis-review-head` takes the next token as its value. Value missing → treated as absent; see --basis-cycle's parse_note for the joint-absence rule._

> _Parsing (`--basis-report-path <abs-path>`): `--basis-report-path` takes the next token as its value. Value missing or not an absolute path → treated as absent; see --basis-cycle's parse_note for the joint-absence rule._

> _Parsing (`--resolve-basis-cycle <n>`): `--resolve-basis-cycle` takes the next token as its value. Missing, or not a positive integer, or either companion flag missing or malformed → all three are treated as absent for this call; full review, no halt, one overview line when at least one was supplied._

> _Parsing (`--resolve-basis-head <sha>`): `--resolve-basis-head` takes the next token as its value. Value missing → treated as absent; see --resolve-basis-cycle's parse_note for the joint-absence rule._

> _Parsing (`--resolve-base <sha>`): `--resolve-base` takes the next token as its value. Value missing → treated as absent; see --resolve-basis-cycle's parse_note for the joint-absence rule._

> _Parsing (`--recover`): 값을 취하지 않는다. 이 플래그가 없으면 복구 절 전체가 발동하지 않는다._

> _Parsing (`--scratch-dir <abs-path>`): `--scratch-dir` 다음 토큰을 값으로 취한다. 값이 없거나 절대 경로가 아니면 지명이 없는 것으로 다뤄 열거 후 거부 경로로 간다._

> _Parsing (`--lead-fix <abs-path>`): `--lead-fix` 다음 토큰을 값으로 취한다. 값이 없거나 절대 경로가 아니거나 읽을 수 있는 리포트가 아니면 중단 기록을 남기고 정지 — 고칠 항목을 모르는 수정은 하지 않는다. `--recover`·`--recheck` 와 함께 오면 중단 기록을 남기고 정지._

> _Parsing (`--recheck <abs-path>`): `--recheck` 다음 토큰을 값으로 취한다. 값이 없거나 절대 경로가 아니거나 읽을 수 있는 리포트가 아니면 중단 기록을 남기고 정지 — 상한 항목을 빼고 센 리뷰는 알려진 결함을 머지로 보낸다. 수정 기록이 없는 것은 정지 사유가 아니다. `--recover` 와 함께 오면 크래시한 확인 리뷰의 복구이며, 위트니스에 판정이 없는 상한 항목은 `미해결` 로 센다._

> _Parsing (`--pr-head <sha>`): `--pr-head` 다음 토큰을 값으로 취한다. 값이 없거나 `git rev-parse --verify <값>^{commit}` 이 cwd 에서 풀지 못하면 중단 기록을 남기고 정지 — 고정 헤드 없는 게시용 리뷰는 게시 위치가 어긋난다._

> _Parsing (`--depth 전체|가벼움`): `--depth` 다음 토큰을 값으로 취한다. `전체`·`가벼움` 밖의 값이거나 값이 없으면 버리고 `전체` 로 리뷰하며 개요에 한 줄 남긴다 — 정지하지 않는다._

> _Parsing (`--post-ready`): 값을 취하지 않는다._

### /cc-cmds:review-upgrade

**Usage**: `/cc-cmds:review-upgrade [--expand <분야>[,<분야>]]`

| Option | Default | Summary |
| --- | --- | --- |
| `--expand <분야>[,<분야>]` | off (입력의 `리뷰 분야` 줄이 연 분야만 이어받는다 — 줄이 없는 옛 입력은 기술(기본)) | 입력에서 이어받은 리뷰 분야에 더할 분야. 값은 `요구`와 `문서표현` 둘이다. 열린 분야가 없으면 요구·문서표현 관점의 ADD 를 제안하지 않고, 열린 분야가 있으면 그 분야를 담당 범위로 하는 ADD 와 재투입 안내에 분야를 함께 싣는다. |

> _Parsing (`--expand <분야>[,<분야>]`): `--expand` 다음 토큰을 값으로 취해 쉼표로 나눈다. 두 번 주면 합집합이고, 모르는 값은 경고 한 줄과 함께 버리며, 남은 값이 없으면 플래그를 주지 않은 것과 같다._

### /cc-cmds:visual

**Usage**: `/cc-cmds:visual <design-doc-path>`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 대상 설계 문서 경로 (`.md`). 사이드카 `<base>/docs/visual/<slug>.md` 의 상태가 이번 국면을 정한다. |

### /cc-cmds:visual-publish-unattended

**Usage**: `/cc-cmds:visual-publish-unattended <design-doc-path>`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 동결된 설계 문서 경로 (`.md`). 드라이버가 메인 워크트리 절대 경로로 넘긴다. |

### /cc-cmds:visual-unattended

**Usage**: `/cc-cmds:visual-unattended <design-doc-path>`

| Option | Default | Summary |
| --- | --- | --- |
| `<design-doc-path>` | (required) | 동결된 설계 문서 경로 (`.md`). 드라이버가 메인 워크트리 절대 경로로 넘긴다. |

<!-- SKILLS_OPTIONS_END -->

## License

MIT
