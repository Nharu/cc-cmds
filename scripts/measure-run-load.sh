#!/usr/bin/env bash
# Measure what one hour of unattended runs costs the host, per run: the number
# of processes started and the CPU spent, by axis.
#
#   bash scripts/measure-run-load.sh [<plugin tree>] [--rev <commit>]
#        [--runs <n,…>] [--compare <file>] [--script <file>] [--rounds <n>]
#
#   <plugin tree>     the plugin directory to measure; default plugins/cc-cmds of
#                     this checkout
#   --rev <commit>    measure plugins/cc-cmds as that commit has it, taken with
#                     `git archive` so that no checkout or worktree is touched
#   --runs <n,…>      how many runs live at once, one table each; default 1
#   --compare <file>  add the ratio of each per-run figure to the same row of an
#                     earlier output of this tool
#   --script <file>   the event script; default tests/fixtures/measure-run-load/script.tsv
#   --rounds <n>      measure n times and print medians; default 1
#
# WHAT IS PLAYED. Fixture runs live side by side and play the events of one hour
# from the event script: a stage's Bash calls (the hook, then a gate `exec`),
# ledger rows (`act`), shifts, a wait in the host queue, the dispatch and sensor
# ticks of the host, and the passing of time under the run's watchers: watch.sh,
# checks.sh, feed.sh and the child that reads master for the run's job. What all
# runs share is in the total once and divided by the number of runs.
#
# WHAT IS NOT MEASURED. The model, the tests a stage runs and the CI runners.
# `gh` has no answer here, so what a reading of GitHub sets off is missing.
# A process that left its parent before it was reaped is missing from the CPU
# figure; the `떨어진 프로세스` line says how many there were. One that does so
# while the runs are watched is read as it lives and is in `공용 데몬`, short of
# its last twentieth of a second.
#
# TWO ROUNDS PER RUN COUNT. The number of processes is read under logging stubs
# and a DEBUG trap, which cost CPU of their own, so CPU is read in a second
# round without them.
#
# A REPEATED EVENT IS SAMPLED. The event script gives how often an event happens
# in the hour and how many of those are played; the figure of a played call is
# multiplied by what it stands for. The `샘플` line has both numbers.
#
# THE HOUR IS NOT WAITED OUT. The ticks are played back to back and the wait in
# the queue goes on beside them. The watchers are read over a window and
# multiplied to an hour, while their run goes on writing ledger rows at the
# hour's pace and in the hour's mix of Bash calls, acts and shifts. The event
# script gives the least length of the window, which is made long enough to hold
# that mix; the window, the factor and the heartbeats seen are in the header.
# Acts and shifts share their part over the runs together, so the window of a
# single run may hold acts alone. The `master 관측 자식` line says how many of the
# children that read master were started, and how many ended before the window
# did: such a child handed its work to the observer or found nothing to do.
#
# A CUT CALL IS TAKEN UP AGAIN. Finished rounds are kept under TMPDIR until the
# table is out, and the same call (tree, event script, tool, --runs, --rounds)
# within a day plays only the rest. Once the table is out nothing is kept, so
# the next call measures anew. The `이어받은 회차` line says how many were taken up.
#
# NOTHING OF A REAL RUN IS TOUCHED. Every round lives in its own `mktemp -d`
# root and starts from `env -i`: home, state, config, pace, queue and account
# directories are all below that root, `gh` answers from a double that knows no
# network, and `launchctl` and the notifiers are doubles that do nothing. After
# every round the real state root is searched for the fixture's run ids.
#
# THE QUEUE'S LOCK IS WAITED FOR LONGER THAN IN A REAL RUN. A waiter that does
# not get the queue's lock in 120 seconds runs its command without a lease, and
# many runs at once come to that. A wait is then not the one the script asks
# for, so the limit is raised in every round; the `큐 잠금 상한` line has it.
#
# A RUN COUNT WITHOUT A VALUE DOES NOT HOLD BACK THE OTHERS. When a round is
# discarded twice, the rest of that run count is skipped, its rows hold `-`, and
# the `값 없는 런 수` line says which round it was.
#
# The table goes to standard output, progress to standard error. Exit codes:
# 0 measured, 1 could not measure, 2 usage, 3 the table is out but some run
# count has no value.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$script_dir/.." && pwd -P)
DRIVER="$script_dir/measure-run-load.py"
FIXTURES="$REPO/tests/fixtures/measure-run-load"

say()  { printf 'measure-run-load: %s\n' "$1" >&2; }
die1() { say "$1"; exit 1; }
die2() { say "$1"; exit 2; }

TREE="" REV="" RUNS=1 COMPARE="" SCRIPT="$FIXTURES/script.tsv" ROUNDS=1
while [ $# -gt 0 ]; do
  case "$1" in
    --rev|--runs|--compare|--script|--rounds)
      [ $# -ge 2 ] && [ -n "$2" ] || die2 "$1 에 값이 없습니다"
      case "$1" in
        --rev) REV=$2 ;; --runs) RUNS=$2 ;; --compare) COMPARE=$2 ;;
        --script) SCRIPT=$2 ;; --rounds) ROUNDS=$2 ;;
      esac
      shift 2 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    -*) die2 "알 수 없는 인자: $1" ;;
    *) [ -z "$TREE" ] || die2 "플러그인 트리는 하나만 받습니다: $1"; TREE=$1; shift ;;
  esac
done
[ -z "$TREE" ] || [ -z "$REV" ] || die2 "플러그인 트리와 --rev 는 함께 쓰지 않습니다"
case ",$RUNS," in *[!0-9,]*|*,,*|*,0*) die2 "--runs 는 쉼표로 나눈 양의 정수입니다: $RUNS" ;; esac
case "$ROUNDS" in ''|*[!0-9]*|0*) die2 "--rounds 는 양의 정수입니다: $ROUNDS" ;; esac
for n in ${RUNS//,/ }; do [ "$n" -le 255 ] || die2 "런은 255개까지입니다: $n"; done
[ -z "$COMPARE" ] || [ -f "$COMPARE" ] || die2 "견줄 파일이 없습니다: $COMPARE"
[ -f "$SCRIPT" ] || die2 "대본이 없습니다: $SCRIPT"

# A fixture git ignores would measure here and be missing everywhere else.
ignored=$(cd "$REPO" && find tests/fixtures/measure-run-load -type f 2>/dev/null \
  | git check-ignore --no-index --stdin 2>/dev/null) || :
[ -z "$ignored" ] || die2 "git 이 무시하는 픽스처가 있습니다: $ignored"

# The commands a fixture run calls are resolved past the watch shims a test
# tree puts on PATH (`*.shim`) and past a version manager's (`shims`): both are
# scripts, and their own processes would be counted as the run's.
CLEAN_PATH="" SHIM_PATH="" ifs=$IFS
IFS=:
for p in $PATH; do
  case "$p" in ''|*.shim|*.shim/) continue ;; esac
  SHIM_PATH="${SHIM_PATH:+$SHIM_PATH:}$p"
  case "$p" in */shims|*/shims/) continue ;; esac
  CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$p"
done
IFS=$ifs
# `type -P` answers with the remembered path of a command this shell has already
# run, whatever PATH says, so what is remembered is dropped first.
real() { hash -r; PATH=$CLEAN_PATH type -P "$1" || PATH=$SHIM_PATH type -P "$1"; }
PY=$(real python3) || die2 "python3 이 없습니다"
BASH_BIN=$(real bash) || die2 "bash 가 없습니다"
for n in git jq perl shasum; do real "$n" >/dev/null || die2 "$n 이 없습니다"; done
"$PY" -I "$DRIVER" check-script "$SCRIPT" ${COMPARE:+"$COMPARE"} || exit 2
SCRIPT=$(cd "$(dirname "$SCRIPT")" && pwd -P)/$(basename "$SCRIPT")

REAL_STATE="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds"
TOKEN=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
# Short names: the gate writes these paths into ledger rows of a capped length.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-mrl.XXXXXX") || die1 "mktemp 실패"
WORK=$(cd "$WORK" && pwd -P) || die1 "작업 디렉터리에 들어가지 못했습니다"

DRIVER_PID="" KEPT=""
# How long the driver may take to end what it started, in seconds.
DRIVER_GRACE=30
# leftovers — `<pid> <command>` of every process that names the scratch root.
leftovers() {
  # shellcheck disable=SC2009 # the whole command line is what is searched
  ps -axo pid=,command= | WORK="$WORK" awk 'index($0, ENVIRON["WORK"]) { print }'
}
cleanup() {
  local p i kids
  trap '' INT TERM HUP
  if [ -n "$DRIVER_PID" ]; then
    kill -TERM "$DRIVER_PID" 2>/dev/null
    for ((i = 0; i < DRIVER_GRACE * 5; i++)); do
      kill -0 "$DRIVER_PID" 2>/dev/null || break
      sleep 0.2
    done
    # Each child of the driver leads a process group of its own. A call of the
    # measured tree does not name the scratch root, so the children are read
    # while the driver is still their parent.
    kids=$(ps -axo pid=,ppid= | awk -v d="$DRIVER_PID" '$2 == d { print $1 }')
    if kill -KILL "$DRIVER_PID" 2>/dev/null; then
      say "구동기가 ${DRIVER_GRACE}초 안에 끝나지 않아 강제로 끝냈습니다"
      for p in $kids; do kill -KILL -- "-$p" 2>/dev/null; done
    fi
    wait "$DRIVER_PID" 2>/dev/null
  fi
  # A call cut while it wrote its fixture has children that go on writing, and
  # they carry this script's own command line, not the scratch root's name.
  for p in $(jobs -p); do kill -TERM "$p" 2>/dev/null; done
  wait 2>/dev/null
  # The scratch root's name is this call's own, so what still names it is too.
  leftovers | while read -r p _; do kill -KILL "$p" 2>/dev/null; done
  if [ -n "$KEPT" ]; then
    # Rounds that finished stay for the next call; without any, nothing does.
    if ls "$KEPT"/*.json >/dev/null 2>&1; then rm -rf "$KEPT/lock"; else rm -rf "$KEPT"; fi
  fi
  # `CC_MEASURE_RUN_LOAD_KEEP` keeps the scratch root for reading a failure.
  if [ -n "${CC_MEASURE_RUN_LOAD_KEEP:-}" ]; then say "작업 디렉터리를 남깁니다 — $WORK"; return; fi
  # A command one of those children had started may still put a file into a
  # directory that is being emptied; it ends by itself.
  for _ in 1 2 3 4 5; do
    rm -rf "$WORK" 2>/dev/null
    [ -e "$WORK" ] || return
    sleep 1
  done
  say "작업 디렉터리를 지우지 못했습니다 — $WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# ---------------------------------------------------------------------------
# The tree
# ---------------------------------------------------------------------------
if [ -n "$REV" ]; then
  COMMIT=$(cd "$REPO" && git rev-parse --verify --quiet "$REV^{commit}") || die2 "커밋을 찾지 못했습니다: $REV"
  mkdir "$WORK/rev"
  (cd "$REPO" && git archive "$COMMIT" plugins/cc-cmds) | tar -x -C "$WORK/rev" \
    || die2 "커밋에 plugins/cc-cmds 가 없습니다: $REV"
  PLUGIN="$WORK/rev/plugins/cc-cmds"
else
  PLUGIN=$(cd "${TREE:-$REPO/plugins/cc-cmds}" 2>/dev/null && pwd -P) || die2 "플러그인 트리가 없습니다: $TREE"
  COMMIT=$(cd "$PLUGIN" && git rev-parse --verify --quiet HEAD 2>/dev/null) || COMMIT="-"
  if [ "$COMMIT" != - ] && [ -n "$(cd "$PLUGIN" && git status --porcelain -- . 2>/dev/null)" ]; then
    COMMIT="$COMMIT (커밋하지 않은 변경 있음)"
  fi
fi
for f in orchestrator/gate.sh orchestrator/run.sh orchestrator/fleet.sh orchestrator/watch.sh \
         hooks/gate-pretool.sh hostq/hostq.sh; do
  [ -f "$PLUGIN/$f" ] || die2 "플러그인 트리에 $f 가 없습니다: $PLUGIN"
done

# ---------------------------------------------------------------------------
# The counting apparatus
# ---------------------------------------------------------------------------

# write_doubles <root> — commands that reach outside the host or the root.
write_doubles() {
  local d="$1/doubles" n
  mkdir -p "$d"
  for n in terminal-notifier osascript launchctl; do printf '#!/bin/sh\nexit 0\n' > "$d/$n"; done
  printf '#!/bin/sh\nexit 44\n' > "$d/security"
  # shellcheck disable=SC2016 # the double's own variables
  printf '#!/bin/sh\necho "$*" >> "%s/log/gh-miss"\necho "gh: no answer in this fixture: $*" >&2\nexit 1\n' "$1" > "$d/gh"
  # The model: one result line, no work.
  printf '#!/bin/sh\necho %s\nexit 0\n' \
    "'{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"duration_ms\":1,\"session_id\":\"00000000-0000-4000-8000-000000000000\",\"result\":\"\"}'" > "$d/claude"
  printf '#!/bin/sh\necho %s\n' "'{\"fired\":[],\"close\":[]}'" > "$d/metrics-noop"
  printf '#!/bin/sh\nexit 0\n' > "$d/halt-noop"
  chmod +x "$d"/*
}

# write_stubs <root> — one logging stub per name. A stub writes its line and
# execs the command, so nothing in it starts a process; the ` self` mark says
# that the process was already counted. The log is the caller's axis, except
# that a follow-up scan has its own and so has everything the observer starts.
write_stubs() {
  local root=$1 d="$1/stubs" n cmd
  mkdir -p "$d"
  { cat "$FIXTURES/stubs"; printf '%s\n' claude gh terminal-notifier osascript launchctl security; } > "$root/stub-names"
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    if [ -e "$root/doubles/$n" ]; then cmd="$root/doubles/$n"; else cmd=$(real "$n") || continue; fi
    {
      # shellcheck disable=SC2016 # the stub's own variables
      printf '#!/bin/sh\ns=; [ "$$" != "${CC_SPAWN_SELF:-}" ] || s=" self"\n: "${CC_SPAWN_LOG:=%s/log/other.log}"\n' "$root"
      # shellcheck disable=SC2016
      printf '[ -z "${CC_OBSERVER_PID:-}" ] || CC_SPAWN_LOG="%s/log/daemon.log"\n' "$root"
      # shellcheck disable=SC2016
      [ "$n" != bash ] || printf 'case "${1:-}" in */successor.sh) CC_SPAWN_LOG="${CC_MEASURE_SCAN_LOG:-%s/log/scan.log}" ;; esac\n' "$root"
      # shellcheck disable=SC2016
      printf 'echo "$$ exec %s ppid=$PPID$s" >> "$CC_SPAWN_LOG"\nCC_SPAWN_SELF=$$; export CC_SPAWN_SELF CC_SPAWN_LOG\nexec "%s" "$@"\n' "$n" "$cmd"
    } > "$d/$n"
    chmod +x "$d/$n"
  done < "$root/stub-names"
}

# write_env <root> — what every bash reads at its start. In a count round, a
# DEBUG trap that writes a line when it first runs in a new subshell and puts
# the stubs back in front of a PATH the target rewrote. The trap runs inside
# the target's functions, so its names carry a prefix no target uses. In a CPU
# round, a scan runs one level down so that its CPU can be told from the tick's.
write_env() {
  local root=$1
  cat > "$root/count.env.sh" <<EOF
__mrlx_stubs='$root/stubs'
: "\${CC_SPAWN_LOG:=$root/log/other.log}"
[ -z "\${CC_OBSERVER_PID:-}" ] || CC_SPAWN_LOG='$root/log/daemon.log'
export CC_SPAWN_LOG
EOF
  cat >> "$root/count.env.sh" <<'EOF'
set -T
__mrlx_last=0 __mrlx_in= __mrlx_pid=
if [ -n "${BASHPID:-}" ]; then
  trap '[ -n "$__mrlx_in" ] || { __mrlx_in=1; case $PATH in "$__mrlx_stubs":*) ;; *) PATH="$__mrlx_stubs:$PATH" ;; esac; if [ "$BASH_SUBSHELL" != "$__mrlx_last" ]; then __mrlx_last=$BASH_SUBSHELL; echo "$BASHPID fork" >> "$CC_SPAWN_LOG"; export CC_SPAWN_SELF=$BASHPID; fi; __mrlx_in=; }; :' DEBUG
else
  trap '[ -n "$__mrlx_in" ] || { __mrlx_in=1; case $PATH in "$__mrlx_stubs":*) ;; *) PATH="$__mrlx_stubs:$PATH" ;; esac; if [ "$BASH_SUBSHELL" != "$__mrlx_last" ]; then __mrlx_last=$BASH_SUBSHELL; __mrlx_pid=$(exec /bin/sh -c "echo \$PPID") || :; echo "$__mrlx_pid fork" >> "$CC_SPAWN_LOG"; export CC_SPAWN_SELF=$__mrlx_pid; fi; __mrlx_in=; }; :' DEBUG
fi
EOF
  # `$0` is the script's name only once the script itself runs, so the question
  # is asked in a trap that goes off once, before the script's first command.
  cat > "$root/cpu.env.sh" <<'EOF'
if [ -n "${CC_MEASURE_TIMES:-}" ] && [ -z "${CC_MEASURE_SCAN:-}" ]; then
  trap 'trap - DEBUG
    case "$0" in
      */successor.sh)
        export CC_MEASURE_SCAN=1
        "$BASH" "$0" "$@"
        __mrlx_rc=$?
        times >> "$CC_MEASURE_TIMES"
        exit "$__mrlx_rc" ;;
    esac' DEBUG
fi
EOF
}

# ---------------------------------------------------------------------------
# The fixture
# ---------------------------------------------------------------------------

sha256() { shasum -a 256 | cut -d' ' -f1; }

# write_run <root> <index> — one run's repository, manifest and grant.
write_run() {
  local root=$1 i=$2 rid wt cg m row td pd bd line plan='{ "steps": [] }'
  rid="20000101-$TOKEN$(printf '%02x' "$i")"
  wt="$root/repo/$i"
  mkdir -p "$wt" "$root/remote/$i/measure"
  git init -q --bare "$root/remote/$i/measure/measure.git"
  ( cd "$wt" && git init -q . \
    && git config user.email measure@example.invalid && git config user.name measure \
    && mkdir -p docs/pipeline-run docs/pipeline-grant \
    && echo one > a.txt && printf 'docs/\nplan.md\n' > .gitignore \
    && git add -A && git commit -qm one && git branch -M main \
    && git remote add origin "$root/remote/$i/measure/measure.git" && git push -q origin main ) >/dev/null 2>&1 || return 1
  cg=$(cd "$wt" && git rev-parse --path-format=absolute --git-common-dir) || return 1
  m="$wt/plan.md"
  row="- \`target\` | 별칭=measure | 메인 워크트리=$wt | 공통 git 디렉터리=$cg | 베이스 브랜치=main | 홈=예 | 원격 슬러그=measure/measure | 절단점=PR | 말단 행위 상한=없음"
  td=$(printf '%s\n' "$row" | sed 's/[[:space:]]\{1,\}/ /g' | sort | sha256)
  pd=$(printf '%s\n' "$plan" | sha256)
  # shellcheck disable=SC2016 # the backticks are the manifest's own fences
  {
    printf '# 파이프라인 런 매니페스트 — %s\n' "$rid"
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$rid"
    printf '     anchor-kind=repo; anchor-key=measure/measure;\n'
    printf '     owner-doc=(없음); origin-worktree=%s;\n' "$wt"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: 2000-01-01T00:00:00Z\n**런 id**: %s\n' "$rid"
    printf '**앵커 종류**: repo\n**앵커 키**: measure/measure\n**사용자 확인 문면**: 측정 픽스처\n\n'
    printf '## 의도\n```text\n측정\n```\n\n'
    printf '## 대상\n**대상 맵 다이제스트**: %s\n%s\n\n' "$td" "$row"
    printf '## 요소\n**설계 문서**: (없음)\n**적용 주체**: (해당 없음)\n\n'
    printf '## 실행 계획\n**계획 다이제스트**: %s\n**승인 문면**: 측정\n```json\n%s\n```\n\n' "$pd" "$plan"
    printf '## 인가\n**런 최대 절단점**: PR\n**종료 지점**: 측정이 끝나면\n'
    printf '**벽시계 마감**: 2099-01-01T00:00:00Z\n**시각 정합 마커**: 없음\n'
    printf '**사다리 가용 단 수**: 4\n**미선언 상황 처분**: park\n'
  } > "$m"
  # The binding digest is the plugin's own computation over the manifest, put
  # under the authorization heading as a kickoff does.
  # shellcheck disable=SC2016 # expanded by the inner bash
  bd=$(cd "$wt" && env -i "${MEAS_ENV[@]}" CC_ORCH_SOURCE_ONLY=1 RUN_SH="$PLUGIN/orchestrator/run.sh" M="$m" \
    "$BASH_BIN" -c '. "$RUN_SH"; MANIFEST="$M"; binding_set_bytes' 2>/dev/null | sha256) || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line"
    [ "$line" != "## 인가" ] || printf '**구속 다이제스트**: %s\n' "$bd"
  done < "$m" > "$m.bd" && mv "$m.bd" "$m"
  cat > "$wt/docs/pipeline-grant/$rid.md" <<EOF
# 파이프라인 인가 기록 — $rid
<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=(없음); origin-worktree=$wt; NOT a design doc; mechanism-local, never staged by a skill -->

## 인가 $rid
**인가 일시**: 2000-01-01T00:00:00Z
**종료 지점**: 측정 픽스처
**권한 절단점**: PR
**말단 행위 상한**: 없음
**직렬 웨이브 고지**: 해당 없음
**시각 정합 마커**: 없음
**사용자 확인 문면**: 측정 픽스처 인가
**설계 문서 전체 sha256**: (해당 없음)
**보고서**: $wt/docs/pipeline-run/$rid.md
EOF
}

# write_root <root> <runs> <accounts> — everything a round starts from; leaves
# the environment of its processes in MEAS_ENV.
write_root() {
  local root=$1 n=$2 acc=$3 i
  mkdir -p "$root"/{home,tmp,log,config/cc-lane,state/cc-lane,pace,launch-agents,hostq,gh,repo}
  write_doubles "$root"
  write_env "$root"
  : > "$root/pace/admission.off"
  printf -- '- an untagged fixture rule\n' > "$root/personal-rules.md"
  for ((i = 1; i <= acc; i++)); do mkdir -p "$root/home/.claude-a$i/projects"; done
  jq -n --arg root "$root" --argjson n "$acc" '{schema: "cc-lane-accounts v1", accounts: [range(1; $n + 1)
    | {id: "a\(.)", config_dir: "\($root)/home/.claude-a\(.)", unattended: "enabled", interactive_reserved: false}]}' \
    > "$root/config/cc-lane/accounts.json" || return 1
  MEAS_ENV=(
    "PATH=$root/doubles:$CLEAN_PATH" "HOME=$root/home" "TMPDIR=$root/tmp" "USER=${USER:-measure}"
    "LANG=${LANG:-C}" "LC_ALL=${LC_ALL:-}" "LC_CTYPE=${LC_CTYPE:-}" "SHELL=/bin/sh" "TERM=dumb"
    "XDG_STATE_HOME=$root/state" "XDG_CONFIG_HOME=$root/config" "CLAUDE_CONFIG_DIR=$root/home/.claude-a1"
    "FLEET_PACE_ROOT=$root/pace" "FLEET_LAUNCH_AGENTS_DIR=$root/launch-agents"
    "FLEET_LAUNCHCTL=$root/doubles/launchctl" "CC_HOSTQ_DIR=$root/hostq"
    "HOSTQ_TEST_LOCK_SECS=$LOCK_SECS"
    "CC_CMDS_ATTENTION_ROOT=/dev/null/cc-cmds-attention" "CC_CMDS_DASHBOARD=off"
    "CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1"
    "GH_CONFIG_DIR=$root/gh" "GH_HOST=invalid.invalid" "GH_TOKEN=" "GITHUB_TOKEN="
    "GH_ENTERPRISE_TOKEN=" "GITHUB_ENTERPRISE_TOKEN=" "GH_NO_UPDATE_NOTIFIER=1"
    "CC_CLAUDE_BIN=$root/doubles/claude" "CC_GATE_PIN_SYNC_DISABLE=1"
    "CC_METRICS_COLLECTOR=$root/doubles/metrics-noop" "CC_METRICS_FILING_FILE=$root/no-such-metrics-filing"
    "CC_HALT_STOPS=$root/doubles/halt-noop" "CC_HALT_BACKLOG="
    "CC_GATE_STAGE_POLICY_SOURCES=$root/no-such-map" "CC_GATE_PERSONAL_RULES_SOURCE=$root/personal-rules.md"
  )
  for ((i = 1; i <= n; i++)); do
    write_run "$root" "$i" || : > "$root/fixture-failed" &
    [ $((i % 8)) -ne 0 ] || wait
  done
  wait
  [ ! -e "$root/fixture-failed" ]
}

# ---------------------------------------------------------------------------
# Taking up a cut call
# ---------------------------------------------------------------------------

started() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null; }

# what_is_measured — everything the figures follow from.
what_is_measured() {
  if [ -n "$REV" ]; then
    printf 'commit %s\n' "$COMMIT"
  else
    (cd "$PLUGIN" && find . -type f | LC_ALL=C sort | tr '\n' '\0' | xargs -0 shasum -a 256)
  fi
  sha256 < "$SCRIPT"
  cat "$script_dir/measure-run-load.sh" "$DRIVER" | sha256
  printf 'runs %s\nrounds %s\n' "$RUNS" "$ROUNDS"
}

# take_up — sets KEPT to the directory of this very call's finished rounds and
# brings those less than a day old into the output directory. KEPT stays empty
# while another live call has the directory: that one then plays every round.
take_up() {
  local d pid start
  d="$(dirname "$WORK")/cc-mrl-kept.$(what_is_measured | sha256 | cut -c1-24)"
  mkdir -p "$d" || return 0
  if ! mkdir "$d/lock" 2>/dev/null; then
    { read -r pid; read -r start; } 2>/dev/null < "$d/lock/owner" || :
    if [ -z "${pid:-}" ] || [ "$(started "$pid" | xargs)" = "${start:-}" ]; then
      say "같은 측정이 돌고 있어 이어받지 않습니다 — $d"
      return 0
    fi
    rm -rf "$d/lock"
    mkdir "$d/lock" 2>/dev/null || return 0
  fi
  KEPT=$d
  printf '%s\n%s\n' "$$" "$(started "$$" | xargs)" > "$d/lock/owner"
  find "$d" -name '*.json' -type f -mmin +1440 -exec rm -f {} +
  cp "$d"/*.json "$WORK/out/" 2>/dev/null || :
}

# ---------------------------------------------------------------------------
# The rounds
# ---------------------------------------------------------------------------

LANES=$(awk -F'\t' '$1 == "파견 틱" { split($4, a, "/"); print a[1] }' "$SCRIPT")
[ "$LANES" -ge 1 ] || LANES=1
LOCK_SECS=3600
mkdir "$WORK/out"

# no_strays — the fixture's run ids carry this call's token; none may be outside
# the scratch root.
no_strays() {
  local strays
  strays=$(find "$REAL_STATE" -maxdepth 3 -name "*20000101-$TOKEN*" 2>/dev/null | head -n 5)
  [ -n "$strays" ] || strays=$(grep -rl "20000101-$TOKEN" "$REAL_STATE/host-queue" "$REAL_STATE/observer" "$REAL_STATE/pace" 2>/dev/null | head -n 5)
  [ -z "$strays" ] || die1 "실제 상태 루트에 픽스처 런이 남았습니다 — $strays"
}

# play <runs> <count|cpu> <round> — one round, played once more when discarded;
# returns 1 when it was discarded both times.
play() {
  local n=$1 mode=$2 r=$3 try root rc acc=$1 left name="$1.$2.$3.json"
  if [ -s "$WORK/out/$name" ]; then RESUMED=$((RESUMED + 1)); return 0; fi
  [ "$acc" -ge "$LANES" ] || acc=$LANES
  for try in 1 2; do
    root="$WORK/$n${mode:0:2}$r.$try"
    say "런 $n 개 · $([ "$mode" = count ] && echo '프로세스 수' || echo CPU) 회차 $r/$ROUNDS"
    write_root "$root" "$n" "$acc" || die1 "픽스처를 만들지 못했습니다"
    [ "$mode" != count ] || write_stubs "$root"
    env -i "${MEAS_ENV[@]}" "$PY" -I "$DRIVER" drive "root=$root" "plugin=$PLUGIN" "runs=$n" "token=$TOKEN" \
      "mode=$mode" "script=$SCRIPT" "bash=$BASH_BIN" "trace=$([ "$mode.$r" = count.1 ] && echo 1)" \
      "discarded=$((try - 1))" "out=$WORK/out/$name" &
    DRIVER_PID=$!
    wait "$DRIVER_PID"; rc=$?
    DRIVER_PID=""
    left=$(leftovers)
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      [ -n "$left" ] || break
      sleep 1; left=$(leftovers)
    done
    [ -z "$left" ] || die1 "끝난 회차의 프로세스가 남아 있습니다 — $left"
    [ -n "${CC_MEASURE_RUN_LOAD_KEEP:-}" ] || rm -rf "$root"
    no_strays
    case "$rc" in
      0)
        # Renamed into place, so that a cut call leaves whole rounds only.
        [ -z "$KEPT" ] || { cp "$WORK/out/$name" "$KEPT/part" && mv "$KEPT/part" "$KEPT/$name"; } \
          || say "끝난 회차를 남기지 못했습니다 — $name"
        return 0 ;;
      3) ;;
      *) die1 "구동기가 종료 $rc 로 끝났습니다" ;;
    esac
  done
  say "런 $n 개 회차가 두 번 어긋나 값을 내지 않습니다"
  return 1
}

load_avg() { uptime | sed 's/.*load average[s]*: *//'; }
LOAD_START=$(load_avg)
RESUMED=0
take_up
# <runs>:<count|cpu> of every run count without a value, separated by commas.
MISSING="" measured=0
for n in ${RUNS//,/ }; do
  for ((r = 1; r <= ROUNDS; r++)); do
    for mode in count cpu; do
      play "$n" "$mode" "$r" || { MISSING="${MISSING:+$MISSING,}$n:$mode"; continue 3; }
    done
  done
  measured=$((measured + 1))
done
[ "$measured" -gt 0 ] || die1 "값을 낸 런 수가 없습니다"

# shellcheck disable=SC2016 # expanded by the measured bash
"$PY" -I "$DRIVER" report "dir=$WORK/out" "runs=$RUNS" "compare=$COMPARE" "commit=$COMMIT" \
  "script=$SCRIPT" "script_sha=$(sha256 < "$SCRIPT")" "rounds=$ROUNDS" "resumed=$RESUMED" \
  "missing=$MISSING" "lock_secs=$LOCK_SECS" \
  "load_start=$LOAD_START" "load_end=$(load_avg)" \
  "bash_version=$("$BASH_BIN" -c 'printf %s "$BASH_VERSION"')" || die1 "표를 내지 못했습니다"
# With a run count missing too: a second measurement that took up the first one's
# rounds would not be one of its own.
[ -z "$KEPT" ] || rm -f "$KEPT"/*.json
[ -z "$MISSING" ] || exit 3
