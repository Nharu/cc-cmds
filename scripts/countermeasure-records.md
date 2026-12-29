# 대책 기록 등록부

반복 실수를 막으려고 넣은 대책(린트·훅·게이트 룰·프롬프트 조항)마다 막을 사례, 이웃 사례, 우회 경로, 운영 비용, 규칙 상태, 판정을 한 블록으로 적는 곳이다. 쓰는 법과 각 칸의 뜻은 `scripts/countermeasure-protocol.md` 에 있고, `scripts/lint-countermeasure-records.sh` 가 이 파일을 트리와 대조한다.

- `## 기록` 의 `### <이름>` 블록 하나가 대책 하나다.
- `## 대책 아닌 감지 파일` 은 린트가 감지하지만 실패를 막지 않는 파일의 면제 목록이다. 줄마다 `` - `<경로>` — <사유> `` 꼴로 적는다.
- 규약보다 먼저 트리에 있던 대책은 `scripts/lint-countermeasure-records.baseline` 에 있다. 그 대책에 기록을 쓰면 기준선의 줄을 지운다.

## 기록

### 알림 환경 변수 이름 린트
**종류**: 린트
**위치**: `scripts/lint-notify-env-name.sh`
**막을 사례**: `tests/fixtures/lint-notify-env-name/FAIL-name-drift/` — 알림 스위치 변수 이름이 정본과 어긋난 경우; `tests/fixtures/lint-notify-env-name/FAIL-unregistered-switch/` — 등록되지 않은 스위치 변수를 읽는 경우
**이웃 사례**: `tests/fixtures/lint-notify-env-name/OK-match/` — 이름이 정본과 같은 경우는 통과시킨다
**우회 경로**: 알려진 것 없음 — 대책 기록 규약을 들일 때 린트 본문과 픽스처만 읽었고 다른 진입 경로는 찾아보지 않았다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 스테이지 규칙 편집 훅
**종류**: 훅
**위치**: `plugins/cc-cmds/hooks/stage-rules-edit.sh`
**막을 사례**: `scripts/test-stage-rules-edit-hook.sh#spoke "앵커 고치기"` — 고친 지침 파일의 `강제:` 표지 앵커가 죽으면 훅이 고치라고 말한다
**이웃 사례**: `scripts/test-stage-rules-edit-hook.sh#silent "다른 CLAUDE.md"` — 사용자 지침 파일이 아닌 CLAUDE.md 편집에는 말하지 않는다
**우회 경로**: Edit·Write·MultiEdit 밖의 길(셸 리다이렉션, sed 따위)로 지침 파일을 고치면 PostToolUse 훅이 불리지 않는다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 절단점 준수 게이트 룰
**종류**: 게이트 룰
**위치**: `plugins/cc-cmds/orchestrator/rules/절단점-준수.rule`
**막을 사례**: `scripts/test-gate.sh#ok "거부 사유가 절단점으로 보고된다 (가장 근본적인 이유가 이긴다)"` — 인가된 절단점을 넘는 행위를 거부하고 사유를 절단점으로 댄다
**이웃 사례**: `scripts/test-gate.sh#check "절단점 이하의 행위는 통과한다"` — 인가된 절단점 이하의 행위는 통과시킨다
**우회 경로**: 게이트를 거치지 않는 셸 호출은 이 룰이 보지 못한다; 룰별 끔 설정으로 끄면 로드되지 않는다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 지운 코드 자리 주석 금지 조항
**종류**: 프롬프트 조항
**위치**: `plugins/cc-cmds/orchestrator/stage-policy.md#No code or test comment marks where removed code was`
**막을 사례**: 코드를 지우거나 옮기면서 그 자리에 「여기 있던 함수는 옮겼다」 꼴의 주석을 남기는 변경
**이웃 사례**: 지금 코드가 하는 일을 설명하는 주석은 그대로 둔다
**우회 경로**: 조항을 읽은 모델이 따르지 않아도 막는 기계 검사가 없다; 무인 스테이지 밖의 대화형 세션은 이 정책 파일을 싣지 않는다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**상태 근거**: 2026-11-23 — 게이트가 스테이지를 띄울 때 `plugins/cc-cmds/orchestrator/gate.sh` 의 `policy="$GATE_DIR/stage-policy.md"` 줄(47936행)로 이 파일을 읽어 스테이지 지시에 싣는다
**판정**: 미판정

### 대책 기록 린트
**종류**: 린트
**위치**: `scripts/lint-countermeasure-records.sh`
**막을 사례**: `tests/fixtures/lint-countermeasure-records/FAIL-new-lint-unrecorded/` — 기록 없이 새 린트를 들이면 실패한다
**이웃 사례**: `tests/fixtures/lint-countermeasure-records/OK-new-lint-recorded/` — 같은 새 린트에 기록이 있으면 통과한다
**우회 경로**: 기준선 파일에 경로를 손으로 더하면 통과한다; 면제 목록에 대책을 대책 아님으로 적으면 통과한다; hooks.json 밖에서 설치되는 훅(게이트가 런 설정으로 거는 훅 등)은 감지되지 않는다; 프롬프트 조항은 감지되지 않는다; hooks.json 의 `modules` 항목(지금 `./autopilot-status.tsx`)은 command 가 아니어서 훅 갈래에 걸리지 않으므로 감지되지 않는다; 게이트 룰의 끔 설정은 「세션에 로드됨」 측정에 반영되지 않는다; 운영 비용 갱신 시점 (1) — 오차단이나 재시도 때문에 대책을 고치는 변경이 같은 변경에서 칸을 갱신하는지 — 은 검사되지 않는다; 기준선 대책 하나를 지우고 새 대책을 그 줄 자리에 넣으면 이름 바꿈과 가려지지 않아 통과한다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### test-gate 전량 승인 훅
**종류**: 훅
**위치**: `plugins/cc-cmds/hooks/test-gate-full-pretool.sh`
**막을 사례**: `scripts/test-test-gate-full-pretool-hook.sh#run_case "make 로 감싼 --full 은 묻는다"` — 대화형 세션에서 직렬로 수 시간 걸리는 test-gate 전량 실행을 사람에게 묻지 않고 띄우는 경우에 승인을 묻는다
**이웃 사례**: `scripts/test-test-gate-full-pretool-hook.sh#run_case "--full 이 경로보다 앞인 읽기는 묻지 않는다"` — `--full` 을 스크립트 경로보다 앞에 둔 읽기 명령과 좁힌 실행에는 묻지 않는다
**우회 경로**: 변수나 글롭으로 스크립트 경로나 `--full` 을 가린 호출, 다른 이름으로 복사한 스크립트는 걸리지 않는다; 사람이 터미널에서 직접 친 명령에는 훅이 없다; 무인 스테이지(`CC_PIPELINE_RUN_ID` 가 있는 환경)에서는 훅이 비키고 test-gate 자신의 거절이 막는다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 시나리오 발동 경계 린트
**종류**: 린트
**위치**: `scripts/lint-skill-trigger-scenarios.sh`
**막을 사례**: `tests/fixtures/lint-skill-trigger-scenarios/FAIL-missing-file/` — 모델 발동 스킬에 시나리오 파일이 없는 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-extra-file/` — 모델 발동 집합 밖 이름의 시나리오 파일이 있는 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-version-token/` — 첫 줄 판 토큰이 틀린 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-header/` — 열 머리 줄이 틀린 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-field-count/` — 데이터 줄의 칸 수가 넷이 아닌 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-empty-field/` — 빈 칸이 있는 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-whitespace/` — 칸 앞뒤에 공백이 있는 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-id-grammar/` — id 문법 위반; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-id-duplicate/` — 파일 안 id 중복; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-utterance-duplicate/` — 집합 전체에서 같은 발화가 두 번 나오는 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-unknown-cc-name/` — 모델 발동 집합에 없는 `cc-cmds:` 이름을 기대하는 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-external-grammar/` — 외부 스킬 이름 문법 위반; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-trigger-floor/` — 발동 발화가 셋보다 적은 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-neighbor-floor/` — 이웃 발화가 셋보다 적은 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-no-external/` — 집합 전체에 외부 스킬을 기대하는 줄이 없는 경우; `tests/fixtures/lint-skill-trigger-scenarios/FAIL-missing-key-counted/` — `disable-model-invocation` 키가 없는 스킬을 모델 발동으로 세어 시나리오 파일을 요구하는 경우
**이웃 사례**: `tests/fixtures/lint-skill-trigger-scenarios/base/` — 형식과 완결성을 갖춘 시나리오 집합은 통과시킨다
**우회 경로**: 형식은 맞지만 기대값이 실제 경계와 다른 발화는 통과한다(경계가 맞는지는 측정 하네스만 잰다); `SCENARIO_ROOT`·`SKILLS_ROOT` 를 덮어써 부르면 다른 트리를 검사한다; 설명문(description·when_to_use)을 고치고 측정 하네스로 다시 재지 않아도 린트는 통과한다; 모델 발동 집합은 `plugins/cc-cmds/skills/*/SKILL.md` 만 보므로 다른 플러그인이나 사용자 스킬은 감지되지 않는다 — 린트 본문, 시험과 픽스처, Makefile 의 등록만 찾아보았다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 호스트 큐 세션 훅
**종류**: 훅
**위치**: `plugins/cc-cmds/hooks/hostq-pretool.sh`
**막을 사례**: `scripts/test-host-queue.sh#run_case "감싸지 않은 make test 는 고친 명령과 함께 거부한다"` — 대화형 세션이 시험·빌드 실행을 호스트 큐를 거치지 않고 띄워 다른 세션·CI 잡의 실행과 겹치는 경우를 거부하고 감싼 명령을 안내한다; `scripts/test-host-queue.sh#run_case "하위 에이전트의 감싼 호출에도 이름을 붙인다"` — 감싼 호출 앞에 붙은 변수를 `--front` 로 알리지 않아 큐가 모르는 채로 실행을 스팟에 보내는 경우를 거부하고 이름을 넣은 명령을 안내한다; `scripts/test-host-queue.sh#run_case "큐 대상 게이트 exec 앞의 변수는 -- 뒤로 옮기라고 거부한다"` — 게이트 `exec` 앞에 붙은 변수를 큐가 보지 못하는 경우를 거부한다; `scripts/test-host-queue.sh#run_case "큐 대상 게이트 act 앞의 변수도 -- 뒤로 옮기라고 거부한다"` — 게이트 `act` 앞에 붙은 변수를 큐가 보지 못하는 경우를 거부한다
**이웃 사례**: `scripts/test-host-queue.sh#run_case "감싼 백그라운드 호출은 들인다"` — 큐 래퍼로 감싸 백그라운드와 `timeout` 7200000 으로 부른 호출과 큐 대상이 아닌 명령에는 아무것도 내지 않는다. 큐 대상 조각이 모두 짧게 끝난 기록(중앙값 10초 미만)이 있는 명령이면 감싼 전면 호출도 들인다; `scripts/test-host-queue.sh#run_case "감싼 호출 앞에 큐 자신의 변수만 있으면 들인다"` — 큐 자신의 변수는 `--front` 로 알리지 않아도 된다; `scripts/test-host-queue.sh#run_case "큐 대상이 아닌 게이트 exec 는 보지 않는다"` — 큐를 거치지 않는 명령의 게이트 `exec` 는 앞에 변수가 있어도 들인다; `scripts/test-host-queue.sh#run_case "큐 대상이 아닌 게이트 act 는 보지 않는다"` — 큐를 거치지 않는 명령의 게이트 `act` 는 앞에 변수가 있어도 들인다
**우회 경로**: 엔진을 셸 변수가 든 경로나 디렉터리를 알 수 없는 상대 경로로 부르면 앞에 붙은 변수를 검사하지 않는다; 앞선 명령에서 `export` 한 변수는 보지 못한다; 분류기의 기본 목록과 레포의 `.cc-hostq` 선언 밖의 시험·빌드 명령(이름을 바꾼 스크립트, 변수로 가린 명령)은 걸리지 않는다; 나눌 수 없는 명령(닫히지 않은 따옴표)은 `hook.log` 한 줄과 함께 들인다; 사람이 터미널에서 직접 친 명령에는 훅이 없다; 훅 입력에 `run_in_background`·`timeout` 키가 없으면 그 키의 검사는 빠진다; 무인 스테이지(`CC_PIPELINE_RUN_ID` 가 있는 환경)에서는 훅이 비키고 게이트의 감싸기가 큐를 맡는다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 백그라운드 작업 회수 훅
**종류**: 훅
**위치**: `plugins/cc-cmds/hooks/bg-reclaim-hook.sh`
**막을 사례**: `scripts/test-gate.sh#check "125: 한도를 넘긴 작업은 유예 뒤 회수된다"` — 대화형 세션이 Bash 도구로 띄운 백그라운드 작업이 CPU 를 끝없이 써도 아무도 거두지 않는 경우에 경고를 세션에 넣고, 유예가 지나도 그대로면 그 작업을 끝낸다
**이웃 사례**: `scripts/test-gate.sh#check "125: CPU 를 쓰지 않는 작업은 회수되지 않는다"` — CPU 를 쓰지 않고 기다리는 작업과 한도를 올린 작업은 경고도 회수도 하지 않는다
**우회 경로**: 감시자가 보기 전에 추적 트리를 벗어난 프로세스, 다른 세션이나 터미널이 띄운 프로세스, 한도 아래에서 끝나는 짧은 프로세스가 잇달아 뜨는 경우는 걸리지 않는다; 명령에 `CC_BG_CPU_LIMIT` 표지를 크게 적으면 한도가 그만큼(최대 24시간) 올라간다; 무인 스테이지(`CC_PIPELINE_RUN_ID` 가 있는 환경)에서는 훅이 비킨다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 스테이지 포그라운드 대기 훅
**종류**: 훅
**위치**: `plugins/cc-cmds/hooks/stage-foreground-wait-pretool.sh`
**막을 사례**: `scripts/test-stage-foreground-wait-pretool-hook.sh#denied "1 임시 대기 스크립트는 거부된다"` — 구현·리드 수정 스테이지의 리드가 긴 `timeout` 을 선언한 포그라운드 호출로 턴을 붙잡아 5분 캐시가 끝나고 다음 요청이 대화 전체를 다시 기록하는 경우를 거부하고, 백그라운드로 띄우고 턴을 끝내라고 안내한다
**이웃 사례**: `scripts/test-stage-foreground-wait-pretool-hook.sh#quiet "3 180000 은 통과한다"` — `timeout` 이 없거나 180000 이하인 호출, 백그라운드 호출, 하위 에이전트의 호출에는 아무것도 내지 않는다
**우회 경로**: 짧은 `timeout` 의 호출을 되풀이하면 걸리지 않는다(호출마다 요청이 나가 캐시는 살아 있다); 포그라운드 하위 에이전트 호출과 한 응답에 실린 여러 호출의 합이 5분을 넘는 경우는 걸리지 않는다; `CC_PIPELINE_CACHE_KEEPALIVE` 가 `1` 이 아닌 곳(다른 스테이지, 대화형 세션, `CC_ORCH_CACHE_KEEPALIVE=off`)에서는 훅이 비킨다 — 훅 본문, 시험, hooks.json 등록만 찾아보았다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

### 이름으로 종료하는 명령 훅
**종류**: 훅
**위치**: `plugins/cc-cmds/hooks/process-kill-pretool.sh`
**막을 사례**: `scripts/test-process-kill-pretool-hook.sh#denied "1 사고 명령은 거부된다"` — 옵션을 패턴 뒤에 둔 `pkill` 이 macOS 에서 사용자의 프로세스 대부분을 종료한 경우를 거부하고 순서를 고친 명령을 안내한다. 이름으로 종료하는 명령에 다른 Claude 세션, 무인 런, 다른 세션의 프로세스, launchd 에이전트가 함께 걸리는 경우도 거부한다
**이웃 사례**: `scripts/test-process-kill-pretool-hook.sh#quiet "2 자기 세션의 서버만 걸리면 통과한다"` — 자기 세션의 프로세스나 주인을 알 수 없는 프로세스만 걸리는 명령, pid 를 직접 적은 `kill`, `pgrep` 만 있는 명령에는 아무것도 내지 않는다
**우회 경로**: 스크립트 파일 안의 명령, `ssh`·`adb`·`docker exec` 로 보내는 명령, `xargs pkill`, `find -exec`, `eval`, `trap` 문자열, `ps | grep | awk | xargs kill`, `lsof -t | xargs kill` 은 걸리지 않는다; 조회와 실행 사이에 생긴 프로세스는 판정에 들어가지 않는다; `jq`·`pgrep` 이 없거나 조회가 실패하거나 명령을 나눌 수 없으면 통과한다(어긋난 옵션 순서는 조회가 실패해도 거부한다); 주인을 알 수 없는 프로세스만 걸리면 통과한다; `/clear` 앞에 띄운 자기 프로세스는 다른 세션 것으로 읽혀 거부된다
**오차단**: 미측정
**재시도**: 미측정
**사람 개입**: 미측정
**유지 보수**: 미측정
**상태**: 세션에 로드됨
**판정**: 미판정

## 대책 아닌 감지 파일

- `plugins/cc-cmds/hooks/active-notify-pretool.sh` — 알림 헬퍼의 디스패처 호출을 스스로 승인할 뿐 어떤 행위도 막지 않는다
- `plugins/cc-cmds/hooks/session-ask-notify.sh` — 질문 도구가 뜰 때 데스크탑 알림을 보낼 뿐이다
- `plugins/cc-cmds/hooks/session-status-snapshot.sh` — 세션 상태를 표시용으로 적어 둘 뿐이다
- `plugins/cc-cmds/hooks/session-return-dismiss.sh` — 사용자가 돌아오면 떠 있는 알림을 걷을 뿐이다
- `plugins/cc-cmds/hooks/session-permission-notify.sh` — 권한 요청과 에이전트 시작·끝을 알림으로 알릴 뿐이다
- `plugins/cc-cmds/hooks/session-turn-notify.sh` — 턴이 끝났음을 알림으로 알릴 뿐이다
- `plugins/cc-cmds/hooks/session-title.sh` — 세션 제목을 정할 뿐이다
- `plugins/cc-cmds/hooks/statusline-sessionstart.sh` — 상태 줄을 설치하는 표시 장치일 뿐이다
- `plugins/cc-cmds/hooks/remote-reply/posttool.sh` — 원격 텍스트 답의 표지 줄을 추가 맥락으로 낼 뿐 어떤 행위도 막지 않는다
- `plugins/cc-cmds/hooks/witness-write-pretool.sh` — 런 밖 증인 디렉터리의 구성원 초안·체크포인트 Write 를 스스로 승인할 뿐 어떤 행위도 막지 않는다
- `plugins/cc-cmds/hooks/session-adopt.sh` — 파생 세션을 부모 런의 계보와 색인에 이을 뿐 어떤 행위도 막지 않는다
- `plugins/cc-cmds/hooks/stage-cache-keepalive.sh` — 기다리는 구현 리드를 깨워 프롬프트 캐시를 살려 둘 뿐 어떤 행위도 막지 않는다
