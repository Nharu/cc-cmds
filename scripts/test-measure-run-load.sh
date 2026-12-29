#!/usr/bin/env bash
# Self-test for scripts/measure-run-load.sh.
#
#   1. counting — on a fake plugin tree whose processes can be counted by hand,
#      every axis gives that number, and `--compare` gives the ratio, a `-` for
#      a row the earlier output lacks;
#   2. dividing — with `--runs 1,2` what the runs share is in the total once
#      and divided by the number of runs;
#   3. `--rev` — two commits give two values, and the caller's checkout and
#      worktree list stay as they were;
#   4. refusals — an unknown commit, a comparison across event scripts, bad
#      arguments: exit 2 and no table;
#   5. a round in which a run did not finish is thrown away and played once
#      more, and a second time in a row ends without a value;
#   6. isolation — nothing under the caller's home changes, no command that
#      reaches outside is called, no process and no scratch directory stays;
#   7. the repository's own plugin tree plays the short script to the end;
#   8. sampling — where every call of an event costs the same, playing some of
#      them gives the figures of playing all;
#   9. a call cut after its first round is taken up by the same call and by no
#      other, and nothing is left to take up once the table is out;
#  10. a run count that cannot be measured holds `-` and leaves the figures of
#      the others in the table, whichever comes first, and a comparison with
#      that table reads its `-` rows as rows it does not have;
#  11. what the observer hands to a process it lets go of is in the CPU of the
#      observer's axis as if the observer had waited for it;
#  12. a call cut while its driver starts a child, or while its driver does not
#      answer at all, ends in bounded time and leaves nothing.
#
# The groups share nothing, so they run side by side. Naming groups as arguments
# (count, divide, rev, again, never, partial, real, sample, resume, handed, cut)
# runs only those.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$script_dir/.." && pwd)
MEASURE="$script_dir/measure-run-load.sh"
FIXTURES="$REPO/tests/fixtures/measure-run-load"
SHORT="$FIXTURES/short.tsv"
. "$script_dir/wait-fixture.sh"

ok()   { printf 'PASS: %s\n' "$1"; }
bad()  { printf 'FAIL: %s — %s\n' "$1" "${2:-}"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
# cell <output> <runs> <axis> <column> — one cell of the table.
cell() { awk -F'\t' -v n="$2" -v a="$3" -v c="$4" '$1 == n && $2 == a { print $c }' "$1"; }
# factor <output> <runs> — `<what the watched window was multiplied by> <the laps
# it held>`; a lap of the fake watcher is one heartbeat.
factor() {
  sed -n 's/^# 창	//p' "$1" | tr '/' '\n' \
    | sed -n "s/^ *$2개 프로세스 수 .*×\([0-9.]*\) · 심박 \([0-9]*\)번.*/\1 \2/p"
}
# near <name> <got> <fixed part> <per lap> <factor and laps> — got = fixed +
# per lap × laps × factor, as far as the one printed decimal of the factor can tell.
near() {
  if awk -v g="$2" -v f="$3" -v p="$4" -v k="$5" \
    'BEGIN { split(k, w, " "); p *= w[2]; d = g - f - p * w[1]; if (d < 0) d = -d
             exit !(g != "" && p > 0 && w[1] > 0 && d <= p * 0.05 + 0.1) }'; then
    ok "$1"
  else
    bad "$1" "got '$2', want $3 + $4 × ($5)"
  fi
}
# show <rc> <standard error> — why a call that should have passed did not.
show() { [ "$1" = 0 ] || tail -n 20 "$2" >&2; }

# A short name: the real gate writes paths below it into rows of a capped length.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-mrlt.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT

# make_tree <dir> — a plugin tree that keeps the few promises the measurer
# relies on. Apart from builtins it runs only what the numbers below count.
make_tree() {
  local t=$1
  mkdir -p "$t/orchestrator" "$t/hooks" "$t/hostq"
  cat > "$t/orchestrator/run.sh" <<'EOF'
binding_set_bytes() { echo fixture; }
EOF
  cat > "$t/orchestrator/gate.sh" <<'EOF'
#!/usr/bin/env bash
here=${BASH_SOURCE[0]%/*} src=${BASH_SOURCE[0]%/*/*}
verb=$1; shift
manifest="" kind="" id=""
while [ $# -gt 0 ]; do
  case "$1" in
    --manifest) manifest=$2; shift 2 ;;
    --kind) kind=$2; shift 2 ;;
    --emit-digest) shift ;;
    --) shift; break ;;
    *) shift 2 ;;
  esac
done
while IFS= read -r line; do
  case "$line" in '**런 id**: '*) id=${line#*: } ;; esac
done < "$manifest"
rd="$XDG_STATE_HOME/cc-cmds/run/$id" ledger="${manifest%/*}/docs/pipeline-run/$id.md"
H=0000000000000000000000000000000000000000000000000000000000000000
case "$verb.$kind" in
  snapshot.)
    case "$here" in
      "$rd"/*) cat /dev/null; cat /dev/null ;;
      *)
        if [ -e "$src/fail-once" ]; then rm "$src/fail-once"; exit 1; fi
        mkdir -p "$rd/plugin"
        cp -R "$src" "$rd/plugin/cc-cmds"
        printf 'plugin-dir\t%s\n' "$rd/plugin/cc-cmds" > "$rd/plugin-pin"
        printf -- '- `런 시작` | x\n' >> "$ledger" ;;
    esac
    if [ -e "$src/load-set" ]; then echo ': loaded' > "$rd/set.sh"; . "$rd/set.sh"; fi
    echo "$H"; exit 0 ;;
  exec.)
    # The first digest of a stage is stale, as after another writer's row.
    [ -e "$rd/stale" ] || { : > "$rd/stale"; exit 4; }
    if [ -e "$src/calls-to" ]; then read -r calls < "$src/calls-to"; echo "$id" >> "$calls"; fi
    ( : )
    cat /dev/null
    [ ! -e "$src/one-more" ] || cat /dev/null
    "$@" ;;
  act.*) if [ -e "$src/acts-to" ]; then read -r acts < "$src/acts-to"; echo "$kind" >> "$acts"; fi ;;
esac
case "$verb.$kind" in
  exec.) ;;
  act.router-shift)
    "$CC_CLAUDE_BIN" -p shift > /dev/null
    printf -- '- `교대 기동` | x\n' >> "$ledger" ;;
  act.segment)
    ( : )
    cat /dev/null
    case "$id" in *02) [ ! -e "$src/drop-row" ] || kind="" ;; esac
    [ -z "$kind" ] || printf -- '- `자율 승인` | kind=segment | 결정=act\n' >> "$ledger" ;;
  *) exit 2 ;;
esac
echo "[gate-digest] H=$H actor=fixture" >&2
EOF
  cat > "$t/hooks/gate-pretool.sh" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"hookSpecificOutput":{"permissionDecision":"allow"}}'
EOF
  cat > "$t/orchestrator/fleet.sh" <<'EOF'
#!/usr/bin/env bash
cat /dev/null
src=${0%/*/*}
# work — half a second of CPU or so, and the word that it is done.
work() {
  i=0; while [ "$i" -lt 150000 ]; do i=$((i + 1)); done
  : > "$CC_CMDS_LAP_DONE"
}
case "$1" in
  master-watch)
    # The job this child serves is alive, and its start is told as `ps` has it.
    rd=$CC_PIPELINE_RUN_DIR
    LC_ALL=C ps -o lstart= -p "$3" > "$rd/job"
    read -r -a start < "$rd/job"
    [ "${start[*]}" = "$4" ] || { echo "job $3 did not start at $4" >&2; exit 9; }
    mkfifo "$rd/master.fifo"; exec 9<> "$rd/master.fifo"
    echo 0 > "$rd/master.done"
    # The observer does this child's work from here on.
    [ ! -e "$src/handed" ] || exit 0
    last=""
    while :; do
      read -r -t 1 _ <&9
      [ -e "$rd/watch.heartbeat" ] || continue
      now=""; while read -r beat; do now=$beat; done < "$rd/watch.heartbeat"
      [ "$now" != "$last" ] || continue
      last=$now
      read -r -t 1 _ <&9
      cat /dev/null
      echo "$now" > "$rd/master.done"
    done ;;
  master-once)
    if [ "$(< "$src/handed")" = detached ]; then ( work ) & else ( work ); fi
    exit 0 ;;
esac
if [ -e "$src/ticks-to" ]; then
  read -r ticks < "$src/ticks-to"; echo "$*" >> "$ticks"
  # The first tick of a lane, and the first sensor's, finds nothing to reuse.
  [ -e "$FLEET_PACE_ROOT/warm.$*" ] || { : > "$FLEET_PACE_ROOT/warm.$*"; cat /dev/null; cat /dev/null; }
fi
case "$1" in
  dispatch) [ ! -e "$src/hang" ] || sleep 600; bash "${0%/*}/successor.sh" scan ;;
  sensor) launchctl list; gh api rate_limit 2> /dev/null || : ;;
esac
EOF
  cat > "$t/orchestrator/successor.sh" <<'EOF'
#!/usr/bin/env bash
i=0; while [ "$i" -lt 30000 ]; do i=$((i + 1)); done
cat /dev/null
EOF
  # A lap does its work a second away from the beat that opens and closes the
  # measurer's window, and the first run's next beat waits for the observer and
  # the child that reads master to have done their share of this one, so that no
  # lap spills into another however slow the host is. The first beat waits until
  # that child is set up. The second run's first beat always comes late: the
  # measurer takes what the observer does before every run has beaten for a cost
  # of starting, so the observer begins its laps only after that beat.
  cat > "$t/orchestrator/watch.sh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case "$1" in --run-dir) rd=$2 ;; esac; shift 2; done
mkfifo "$rd/watch.fifo"; exec 9<> "$rd/watch.fifo"
python3 "${0%/*}/observer.py" start
while [ ! -e "$rd/master.done" ]; do read -r -t 1 _ <&9; done
case "$rd" in *02) read -r -t 2 _ <&9 ;; esac
n=0
while :; do
  # Appended, so that a beat is one change of the file and not two.
  n=$((n + 1)); echo "$n" >> "$rd/watch.heartbeat"
  read -r -t 1 _ <&9
  cat /dev/null; cat /dev/null; cat /dev/null
  while read -r -t 1 _ <&9
    seen=$n mine=$n
    case "$rd" in *01)
      seen=""; [ ! -e "$rd/watch.done" ] || read -r seen < "$rd/watch.done"
      [ -e "${0%/*/*}/handed" ] || read -r mine < "$rd/master.done" ;;
    esac
    [ "$seen $mine" != "$n $n" ]
  do :; done
done
EOF
  printf '#!/usr/bin/env bash\nexit 0\n' > "$t/orchestrator/checks.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$t/orchestrator/feed.sh"
  cat > "$t/orchestrator/observer.py" <<'EOF'
import glob, os, signal, subprocess, sys, time
state = os.environ["XDG_STATE_HOME"] + "/cc-cmds"
home, pidfile = state + "/observer", state + "/observer/observer.pid"


def beat():
    """(the first run's directory, the number of its last beat), once every run has one"""
    runs = glob.glob(state + "/run/*/plugin-pin")
    if len(glob.glob(state + "/run/*/watch.heartbeat")) < len(runs):
        return "", ""
    for path in sorted(glob.glob(state + "/run/*01/watch.heartbeat")):
        with open(path) as f:
            return os.path.dirname(path), (f.read().split() or [""])[-1]
    return "", ""


if sys.argv[1] == "start":
    os.makedirs(home, exist_ok=True)
    try:
        os.mkdir(home + "/lock")
        subprocess.Popen([sys.executable, __file__, "serve"], start_new_session=True,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except FileExistsError:
        pass
    while not os.path.exists(pidfile):
        time.sleep(0.05)
elif sys.argv[1] == "serve":
    with open(pidfile + ".tmp", "w") as f:
        f.write("%d\n" % os.getpid())
    os.rename(pidfile + ".tmp", pidfile)
    env, last = dict(os.environ, CC_OBSERVER_PID=str(os.getpid())), ""
    while os.path.isdir(home):
        time.sleep(0.05)
        run, now = beat()
        if now and now != last:
            last = now
            time.sleep(0.8)
            for _ in range(2):
                subprocess.run(["cat", "/dev/null"], env=env)
            here = os.path.dirname(os.path.abspath(__file__))
            if os.path.exists(os.path.dirname(here) + "/handed"):
                done = run + "/lap." + now
                subprocess.run(["bash", here + "/fleet.sh", "master-once", "a1"],
                               env=dict(env, CC_CMDS_LAP_DONE=done))
                while not os.path.exists(done):
                    time.sleep(0.05)
            with open(run + "/watch.tmp", "w") as f:
                f.write(now + "\n")
            os.rename(run + "/watch.tmp", run + "/watch.done")
elif os.path.exists(pidfile):
    with open(pidfile) as f:
        os.kill(int(f.read()), signal.SIGKILL)
    os.unlink(pidfile)
    os.rmdir(home + "/lock")
EOF
  cat > "$t/hostq/hostq.sh" <<'EOF'
#!/usr/bin/env bash
lease="$CC_HOSTQ_DIR/lease"
case "$1" in
  acquire) echo held > "$lease" ;;
  release) echo free > "$lease" ;;
  run)
    if [ -e "${0%/*/*}/locks-to" ]; then read -r locks < "${0%/*/*}/locks-to"; echo "${HOSTQ_TEST_LOCK_SECS:-}" >> "$locks"; fi
    while [ "$1" != -- ]; do shift; done; shift
    mkfifo "$CC_HOSTQ_DIR/$$"; exec 9<> "$CC_HOSTQ_DIR/$$"
    while read -r held < "$lease"; [ "$held" = held ]; do read -r -t 1 _ <&9; done
    "$@" ;;
esac
EOF
}

# measure <name> <argument…> — one call with a scratch home of its own.
measure() {
  local d="$WORK/$1"; shift
  mkdir -p "$d/tmp"
  TMPDIR="$d/tmp" bash "$MEASURE" --script "$SHORT" "$@" > "$d/out" 2> "$d/err"
}

# ---------------------------------------------------------------------------
# 1. counting, 6. isolation
# ---------------------------------------------------------------------------
group_count() {
  local d="$WORK/count" k rc before n
  mkdir -p "$d/trap" "$d/home/.local/state/cc-cmds/run/20000101-00000001" "$d/home/.claude-x" "$d/tmp"
  make_tree "$d/tree"; echo "$d/calls" > "$d/tree/calls-to"; echo "$d/locks" > "$d/tree/locks-to"
  echo "$d/acts" > "$d/tree/acts-to"
  echo kept > "$d/home/.local/state/cc-cmds/run/20000101-00000001/state"
  echo kept > "$d/home/.claude-x/settings.json"
  for n in gh launchctl osascript terminal-notifier security curl; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/outside"\nexit 1\n' "$n" "$d" > "$d/trap/$n"
  done
  # A watch shim as a test tree puts it on PATH: the measurer uses `cp` itself,
  # and the shim's own processes must not come into the figure of the copy.
  mkdir "$d/watch.shim"
  # shellcheck disable=SC2016 # expanded by the shim
  printf '#!/usr/bin/env bash\n: "$(uname)" "$(uname)"\nexec "%s" "$@"\n' "$(type -P cp)" > "$d/watch.shim/cp"
  chmod +x "$d/trap"/* "$d/watch.shim/cp"
  # An earlier output: the hook at 8 processes, and no row for `act`.
  { printf '# 대본 sha256\t%s\n' "$(shasum -a 256 < "$SHORT" | cut -d' ' -f1)"
    printf '1\t훅\t8\t8\t10\t10\n'; } > "$d/earlier.tsv"
  before=$(cd "$d/home" && find . | sort; cd "$d/home" && find . -type f -exec cksum {} + | sort)
  env -u XDG_STATE_HOME -u XDG_CONFIG_HOME HOME="$d/home" PATH="$d/watch.shim:$d/trap:$PATH" TMPDIR="$d/tmp" \
    bash "$MEASURE" "$d/tree" --script "$SHORT" --compare "$d/earlier.tsv" > "$d/out" 2> "$d/err"
  rc=$?
  check "계수 — 종료 0" "$rc" 0
  show "$rc" "$d/err"
  # Two Bash calls: the shell and the `cat` that drains the payload, each time.
  check "계수 — 훅" "$(cell "$d/out" 1 훅 3)" 4
  # The copying call: shell, mkdir, cp. The stale call: shell. Two calls that
  # pass: shell, subshell, cat.
  check "계수 — 게이트 exec" "$(cell "$d/out" 1 '게이트 exec' 3)" 10
  check "계수 — act" "$(cell "$d/out" 1 act 3)" 3
  # Three readings of the shell and two `cat`s: the shift's, the stage's first
  # and the one after the stale call.
  check "계수 — snapshot" "$(cell "$d/out" 1 snapshot 3)" 9
  check "계수 — 교대" "$(cell "$d/out" 1 교대 3)" 2
  # The dispatch: shell, cat. The sensor: shell, cat, launchctl, gh.
  check "계수 — 파견은 스캔을 뺀 값" "$(cell "$d/out" 1 파견 3)" 6
  check "계수 — 스캔" "$(cell "$d/out" 1 스캔 3)" 2
  check "계수 — 대기는 한 번 재어 횟수를 곱한 값" "$(cell "$d/out" 1 대기 3)" 4
  check "계수 — 두 회차의 대기자가 모두 늘린 잠금 상한을 받는다" "$(tr '\n' ' ' < "$d/locks")" "3600 3600 "
  check "계수 — 머리의 잠금 상한" "$(sed -n 's/^# 큐 잠금 상한	//p' "$d/out")" 3600초
  check "계수 — 값 없는 런 수가 없다" "$(sed -n 's/^# 값 없는 런 수	//p' "$d/out")" 없음
  check "계수 — 미분류" "$(cell "$d/out" 1 미분류 3)" 0
  # Two rounds of two counted calls. Any more were made while the run was
  # watched, and the figures above do not hold them.
  n=$(wc -l < "$d/calls")
  check "계수 — 감시하는 동안에도 런의 사건이 이어진다" "$([ "$n" -ge 8 ] && echo 예 || echo "$n")" 예
  # The script has two Bash calls for one act and one shift, so half the rows of
  # the watched stretch are of the kinds a watcher does not hold back on. Each
  # round has one of either kind before it, and at least one of either in it.
  check "계수 — 감시하는 동안 act 와 교대도 이어진다" \
    "$(sort "$d/acts" | uniq -c | awk '{ printf "%s %s/", $2, ($1 >= 4 ? "예" : $1) }')" "router-shift 예/segment 예/"
  check "계수 — 그 몫은 대본의 비율대로다" \
    "$(awk -v b="$((n - 4))" -v a="$(($(wc -l < "$d/acts") - 4))" 'BEGIN { print (a - b <= 2 && b - a <= 2) }')" 1
  # The window holds the script's length and that mix however often the heart
  # beats: two rows, five seconds apart.
  check "계수 — 창은 대본의 길이보다 짧지 않다" \
    "$(factor "$d/out" 1 | awk '{ print ($1 > 0 && $1 <= 360 && $2 >= 2) }')" 1
  k=$(factor "$d/out" 1)
  # Once: three shells, mkfifo, the observer's start; and of the child that reads
  # master the shell, its `cat`, ps and mkfifo. Every lap: four `cat`s.
  near "계수 — 감시는 시작 비용 한 번과 바퀴 비용" "$(cell "$d/out" 1 감시 3)" 9 4 "$k"
  near "계수 — 공용 데몬" "$(cell "$d/out" 1 '공용 데몬' 3)" 0 2 "$k"
  near "계수 — 합계는 모든 축의 합" "$(cell "$d/out" 1 합계 3)" 49 6 "$k"
  check "계수 — 머리의 사본 비용" "$(grep -c '^# 사본 비용	1개 프로세스 3 · CPU ' "$d/out")" 1
  check "계수 — 머리의 master 관측 자식" "$(sed -n 's/^# master 관측 자식	//p' "$d/out")" "1개 재생 1 · 먼저 끝남 0"
  check "계수 — 떨어진 프로세스 없음" "$(sed -n 's/^# 떨어진 프로세스	//p' "$d/out")" "1개 0"
  check "계수 — 적재 경로는 원본" "$(sed -n 's/^# 적재 경로	//p' "$d/out")" 원본
  check "계수 — CPU 가 0 인 축은 미분류뿐" \
    "$(awk -F'\t' '$1 == 1 && $5 <= 0 { printf "%s ", $2 }' "$d/out")" "미분류 "
  check "견주기 — 비율" "$(cell "$d/out" 1 훅 7)" 0.500
  check "견주기 — 상대 파일에 없는 행" "$(cell "$d/out" 1 act 7)$(cell "$d/out" 1 act 8)" "--"

  check "격리 — 부른 쪽 홈이 그대로다" \
    "$(cd "$d/home" && find . | sort; cd "$d/home" && find . -type f -exec cksum {} + | sort)" "$before"
  check "격리 — 밖에 닿는 명령을 부르지 않는다" "$(cat "$d/outside" 2>/dev/null)" ""
  check "격리 — 작업 디렉터리가 남지 않는다" "$(ls -A "$d/tmp")" ""
  # shellcheck disable=SC2009 # the whole command line is what is searched
  check "격리 — 프로세스가 남지 않는다" "$(ps -axo command= | grep -F "$d/tmp/" | grep -vF 'grep -F')" ""
}

# ---------------------------------------------------------------------------
# 2. dividing
# ---------------------------------------------------------------------------
group_divide() {
  local d="$WORK/divide" rc a
  make_tree "$d/tree"
  measure divide "$d/tree" --runs 1,2; rc=$?
  check "나눗셈 — 종료 0" "$rc" 0
  show "$rc" "$d/err"
  check "나눗셈 — 비교가 없으면 여섯 칸" "$(awk -F'\t' '$1 == 1 { print NF }' "$d/out" | sort -u)" 6
  for a in 파견 스캔; do
    check "나눗셈 — $a 총합은 런 수와 무관하다" "$(cell "$d/out" 2 "$a" 3)" "$(cell "$d/out" 1 "$a" 3)"
  done
  check "나눗셈 — 파견 런당 값은 절반" "$(cell "$d/out" 2 파견 4)" 3
  near "나눗셈 — 공용 데몬은 하나" "$(cell "$d/out" 2 '공용 데몬' 3)" 0 2 "$(factor "$d/out" 2)"
  near "나눗셈 — 공용 데몬 런당 값은 절반" "$(cell "$d/out" 2 '공용 데몬' 4)" 0 1 "$(factor "$d/out" 2)"
  check "나눗셈 — 런마다 드는 축은 총합이 두 배" "$(cell "$d/out" 2 훅 3)" 8
  check "나눗셈 — 런마다 드는 축은 런당 값이 같다" "$(cell "$d/out" 2 훅 4)" "$(cell "$d/out" 1 훅 4)"
}

# ---------------------------------------------------------------------------
# 3. --rev, 4. refusals
# ---------------------------------------------------------------------------
group_rev() {
  local d="$WORK/rev" r="$WORK/rev/repo" before a b rc
  mkdir -p "$r/scripts" "$r/tests/fixtures" "$d/tmp1" "$d/tmp2"
  cp "$script_dir/measure-run-load.sh" "$script_dir/measure-run-load.py" "$r/scripts/"
  cp -R "$FIXTURES" "$r/tests/fixtures/"
  make_tree "$r/plugins/cc-cmds"
  ( cd "$r" && git init -q . && git config user.email test@example.invalid && git config user.name test \
    && git add -A && git commit -qm one \
    && touch plugins/cc-cmds/one-more plugins/cc-cmds/load-set && git add -A && git commit -qm two \
    && echo open > untracked ) > /dev/null 2>&1
  before=$(cd "$r" && git status --porcelain && git worktree list && git rev-parse HEAD)
  ( cd "$r" && TMPDIR="$d/tmp1" bash scripts/measure-run-load.sh --rev HEAD~1 --script tests/fixtures/measure-run-load/short.tsv ) \
    > "$d/1.out" 2> "$d/1.err" &
  a=$!
  ( cd "$r" && TMPDIR="$d/tmp2" bash scripts/measure-run-load.sh --rev HEAD --script tests/fixtures/measure-run-load/short.tsv ) \
    > "$d/2.out" 2> "$d/2.err" &
  b=$!
  wait "$a"; rc=$?; check "--rev — 앞 커밋 종료 0" "$rc" 0; show "$rc" "$d/1.err"
  wait "$b"; rc=$?; check "--rev — 뒤 커밋 종료 0" "$rc" 0; show "$rc" "$d/2.err"
  check "--rev — 앞 커밋의 값" "$(cell "$d/1.out" 1 '게이트 exec' 3)" 10
  check "--rev — 뒤 커밋의 값" "$(cell "$d/2.out" 1 '게이트 exec' 3)" 12
  check "--rev — 머리의 커밋" "$(sed -n 's/^# 커밋	//p' "$d/1.out")" "$(cd "$r" && git rev-parse HEAD~1)"
  check "--rev — 사본이 적재 세트를 읽으면 그렇게 적는다" "$(sed -n 's/^# 적재 경로	//p' "$d/2.out")" 세트
  check "--rev — 부른 쪽 레포가 그대로다" \
    "$(cd "$r" && git status --porcelain && git worktree list && git rev-parse HEAD)" "$before"

  measure refuse --rev no-such-commit; check "거절 — 없는 커밋은 종료 2" "$?" 2
  printf '# 대본 sha256\t%064d\n1\t훅\t8\t8\t10\t10\n' 0 > "$d/other.tsv"
  measure refuse "$r/plugins/cc-cmds" --compare "$d/other.tsv"; check "거절 — 대본이 다른 비교는 종료 2" "$?" 2
  check "거절 — 대본이 다르다고 적는다" "$(grep -c '대본이 다릅니다' "$WORK/refuse/err")" 1
  check "거절 — 표를 내지 않는다" "$(cat "$WORK/refuse/out")" ""
  measure refuse "$r/plugins/cc-cmds" --rev HEAD; check "거절 — 트리와 --rev 를 함께 쓰면 종료 2" "$?" 2
  measure refuse "$r/plugins/cc-cmds" --runs 0; check "거절 — --runs 0 은 종료 2" "$?" 2
  printf 'Bash\t1\t런\t-\n' > "$d/part.tsv"
  measure refuse "$r/plugins/cc-cmds" --script "$d/part.tsv"; check "거절 — 사건이 빠진 대본은 종료 2" "$?" 2
  # <what is wrong> <event> <times> <argument>, the other events as they are.
  while read -r what name count arg; do
    awk -F'\t' -v OFS='\t' -v n="${name//_/ }" -v c="$count" -v a="$arg" \
      '$1 == n { $2 = c; $4 = a } $1 == "교대" { $2 = 2 } { print }' "$SHORT" > "$d/bad.tsv"
    measure refuse "$r/plugins/cc-cmds" --script "$d/bad.tsv"
    check "거절 — ${what//_/ } 대본은 종료 2" "$?" 2
  done <<'EOF'
샘플_수가_0_인 Bash 4 0
샘플_수가_횟수보다_큰 Bash 4 5
샘플_수가_없는 Bash 4 -
샘플이_교대_구간보다_적은 Bash 4 1
횟수가_0_인데_샘플이_있는 센서_틱 0 55/1
첫_틱만_부르는 파견_틱 4 1/1
부를_수가_횟수보다_큰 센서_틱 4 55/5
EOF
}

# ---------------------------------------------------------------------------
# 5. rounds that do not stand
# ---------------------------------------------------------------------------
group_again() {
  local d="$WORK/again" rc
  make_tree "$d/tree"; : > "$d/tree/fail-once"
  measure again "$d/tree"; rc=$?
  check "버린 회차 — 다시 돌아 종료 0" "$rc" 0
  show "$rc" "$d/err"
  check "버린 회차 — 머리에 수를 적는다" "$(sed -n 's/^# 버린 회차	//p' "$d/out")" 1
  check "버린 회차 — 값은 온전한 회차의 것" "$(cell "$d/out" 1 '게이트 exec' 3)" 10
}
group_never() {
  local d="$WORK/never"
  make_tree "$d/tree"; : > "$d/tree/drop-row"
  measure never "$d/tree" --runs 2; check "거듭 어긋난 회차 — 종료 1" "$?" 1
  check "거듭 어긋난 회차 — 값을 내지 않는다" "$(cat "$d/out")" ""
  check "거듭 어긋난 회차 — 까닭을 두 번 적는다" "$(grep -c '마친 런이 1개로 2개와 다릅니다' "$d/err")" 2
  check "거듭 어긋난 회차 — 작업 디렉터리가 남지 않는다" "$(ls -A "$d/tmp")" ""
}

# ---------------------------------------------------------------------------
# 10. a run count without a value
# ---------------------------------------------------------------------------
group_partial() {
  local d="$WORK/partial" rc a k
  mkdir -p "$d"
  make_tree "$d/tree"; make_tree "$d/drop"; : > "$d/drop/drop-row"
  measure partial-after "$d/drop" --runs 1,2 & a=$!
  measure partial-before "$d/drop" --runs 2,1; rc=$?
  check "값 없는 런 수 — 앞에 와도 종료 3" "$rc" 3
  [ "$rc" = 3 ] || show 1 "$WORK/partial-before/err"
  wait "$a"; rc=$?
  check "값 없는 런 수 — 뒤에 오면 종료 3" "$rc" 3
  [ "$rc" = 3 ] || show 1 "$WORK/partial-after/err"
  for k in after before; do
    check "값 없는 런 수($k) — 1개의 훅" "$(cell "$WORK/partial-$k/out" 1 훅 3)" 4
    check "값 없는 런 수($k) — 1개의 게이트 exec" "$(cell "$WORK/partial-$k/out" 1 '게이트 exec' 3)" 10
    check "값 없는 런 수($k) — 2개의 열두 행은 모두 -" \
      "$(awk -F'\t' '$1 == 2 { print $3 $4 $5 $6 }' "$WORK/partial-$k/out" | sort | uniq -c | xargs)" "12 ----"
    check "값 없는 런 수($k) — 머리에 런 수와 종류를 적는다" \
      "$(sed -n 's/^# 값 없는 런 수	//p' "$WORK/partial-$k/out")" "2개 프로세스 수"
    check "값 없는 런 수($k) — 버린 회차를 센다" "$(sed -n 's/^# 버린 회차	//p' "$WORK/partial-$k/out")" 2
    check "값 없는 런 수($k) — 이어받을 것도 작업 디렉터리도 남지 않는다" "$(ls -A "$WORK/partial-$k/tmp")" ""
  done

  measure partial-compare "$d/tree" --runs 1,2 --compare "$WORK/partial-after/out"; rc=$?
  check "값 없는 런 수 — 그 표와 견주어도 종료 0" "$rc" 0
  show "$rc" "$WORK/partial-compare/err"
  check "값 없는 런 수 — 값이 있는 행은 비율을 낸다" "$(cell "$WORK/partial-compare/out" 1 훅 7)" 1.000
  check "값 없는 런 수 — 값이 없는 행의 비율은 -" \
    "$(cell "$WORK/partial-compare/out" 2 훅 3)$(cell "$WORK/partial-compare/out" 2 훅 7)$(cell "$WORK/partial-compare/out" 2 훅 8)" "8--"
}

# ---------------------------------------------------------------------------
# 7. the repository's own tree
# ---------------------------------------------------------------------------
group_real() {
  local d="$WORK/r" rc
  mkdir "$d"
  TMPDIR="$d" bash "$MEASURE" --script "$SHORT" > "$d/out" 2> "$d/err"; rc=$?
  check "실제 트리 — 종료 0" "$rc" 0
  show "$rc" "$d/err"
  check "실제 트리 — 열 축과 미분류, 합계" "$(awk -F'\t' '$1 == 1 { printf "%s/", $2 }' "$d/out")" \
    "훅/게이트 exec/act/snapshot/교대/감시/파견/스캔/대기/공용 데몬/미분류/합계/"
  check "실제 트리 — 사본 게이트를 지났다" "$(grep -cE '^# 적재 경로	(세트|원본)$' "$d/out")" 1
  check "실제 트리 — 사본을 만든 비용이 있다" "$(grep -cE '^# 사본 비용	1개 프로세스 [1-9]' "$d/out")" 1
  # A tree that starts this child in another way has to be played that way: the
  # load would otherwise go missing from the figure without a word.
  check "실제 트리 — master 관측 자식을 재생한다" "$(grep -cE '^# master 관측 자식	1개 재생 1 · ' "$d/out")" 1
}

# ---------------------------------------------------------------------------
# 8. sampling
# ---------------------------------------------------------------------------
group_sample() {
  local d="$WORK/sample" k a rc
  mkdir -p "$d"
  for k in all some; do
    make_tree "$d/tree.$k"; echo "$d/ticks.$k" > "$d/tree.$k/ticks-to"
  done
  # <Bash> <dispatch> <sensor>: how many calls of each are played.
  script() { printf 'Bash\t6\t런\t%s\n원장 행\t2\t런\t12\n교대\t2\t런\t-\n큐 대기\t1\t런\t3\n흐른 시간\t1\t런\t1/5\n파견 틱\t5\t호스트\t2/%s\n센서 틱\t7\t호스트\t55/%s\n' "$@"; }
  script 6 5 7 > "$d/all.tsv"
  script 2 3 3 > "$d/some.tsv"
  measure sample-all "$d/tree.all" --script "$d/all.tsv" & a=$!
  measure sample-some "$d/tree.some" --script "$d/some.tsv"; rc=$?
  check "샘플 — 종료 0" "$rc" 0; show "$rc" "$WORK/sample-some/err"
  wait "$a"; rc=$?
  check "샘플 — 전부 부른 쪽 종료 0" "$rc" 0; show "$rc" "$WORK/sample-all/err"
  # The copying call and one stale call, then six that pass.
  check "샘플 — 거절된 호출과 첫 호출은 곱하지 않는다" "$(cell "$WORK/sample-some/out" 1 '게이트 exec' 3)" 22
  # Ten dispatches and seven sensors, and two more processes on the first of
  # each lane and of the sensor.
  check "샘플 — 첫 틱은 한 번만 센다" "$(cell "$WORK/sample-some/out" 1 파견 3)" 54
  for k in 훅 '게이트 exec' act snapshot 교대 파견 스캔 대기; do
    check "샘플 — $k 값이 전부 부른 값과 같다" \
      "$(cell "$WORK/sample-some/out" 1 "$k" 3)" "$(cell "$WORK/sample-all/out" 1 "$k" 3)"
  done
  check "샘플 — 틱을 그만큼 덜 부른다" "$(wc -l < "$d/ticks.some" | tr -d ' ')/$(wc -l < "$d/ticks.all" | tr -d ' ')" 18/34
  check "샘플 — 머리에 부른 수와 횟수를 적는다" "$(sed -n 's/^# 샘플	//p' "$WORK/sample-some/out")" \
    "런마다 Bash 2/6 · 레인마다 파견 틱 3/5 · 센서 틱 3/7"
}

# ---------------------------------------------------------------------------
# 9. taking up a cut call
# ---------------------------------------------------------------------------
group_resume() {
  local d="$WORK/resume" m p i a b c
  m="$d/other/scripts"
  mkdir -p "$d/tmp" "$m" "$d/other/tests/fixtures"
  make_tree "$d/tree"
  cp "$script_dir/measure-run-load.sh" "$script_dir/measure-run-load.py" "$m/"
  cp -R "$FIXTURES" "$d/other/tests/fixtures/"
  echo '# another tool' >> "$m/measure-run-load.py"
  { cat "$SHORT"; echo '# another script'; } > "$d/other.tsv"
  # call <name> <tool directory> <event script>
  call() { TMPDIR="$d/tmp" bash "$2/measure-run-load.sh" "$d/tree" --script "$3" > "$d/$1.out" 2> "$d/$1.err"; }
  taken() { sed -n 's/^# 이어받은 회차	//p' "$d/$1.out"; }

  TMPDIR="$d/tmp" bash "$MEASURE" "$d/tree" --script "$SHORT" > "$d/cut.out" 2> "$d/cut.err" &
  p=$!
  # A call that ends by itself ends the wait too, and fails the check below.
  while kill -0 "$p" 2> /dev/null && ! ls "$d/tmp"/cc-mrl-kept.*/1.count.1.json > /dev/null 2>&1; do sleep 0.1; done
  kill -TERM "$p"; wait "$p"
  check "이어받기 — 끊긴 호출은 종료 143" "$?" 143
  check "이어받기 — 끊긴 호출은 표를 내지 않는다" "$(cat "$d/cut.out")" ""
  check "이어받기 — 끝난 회차만 남는다" "$(cd "$d/tmp" && find . -type f | sed 's|.*/||')" 1.count.1.json

  call same "$script_dir" "$SHORT" & a=$!
  call script "$script_dir" "$d/other.tsv" & b=$!
  call tool "$m" "$SHORT" & c=$!
  wait "$a"; i=$?; check "이어받기 — 같은 호출 종료 0" "$i" 0; show "$i" "$d/same.err"
  wait "$b"; i=$?; check "이어받기 — 다른 대본 종료 0" "$i" 0; show "$i" "$d/script.err"
  wait "$c"; i=$?; check "이어받기 — 다른 도구 종료 0" "$i" 0; show "$i" "$d/tool.err"
  check "이어받기 — 같은 호출은 끝난 회차를 이어받는다" "$(taken same)" 1
  check "이어받기 — 이어받은 회차는 다시 돌지 않는다" "$(grep -c '프로세스 수 회차' "$d/same.err")" 0
  check "이어받기 — 이어받은 값도 온전하다" "$(cell "$d/same.out" 1 '게이트 exec' 3)" 10
  check "이어받기 — 대본이 다르면 이어받지 않는다" "$(taken script)" 0
  check "이어받기 — 도구가 다르면 이어받지 않는다" "$(taken tool)" 0
  check "이어받기 — 표를 낸 뒤에는 아무것도 남지 않는다" "$(ls -A "$d/tmp")" ""

  # Two of the same call at once: neither has anything to take up, and only one
  # of them keeps its rounds.
  call again1 "$script_dir" "$SHORT" & a=$!
  call again2 "$script_dir" "$SHORT" & b=$!
  wait "$a"; i=$?; check "이어받기 — 다음 호출 종료 0" "$i" 0; show "$i" "$d/again1.err"
  wait "$b"; i=$?; check "이어받기 — 함께 부른 호출 종료 0" "$i" 0; show "$i" "$d/again2.err"
  check "이어받기 — 다음 호출은 처음부터 잰다" "$(taken again1)$(taken again2)" 00
  check "이어받기 — 함께 도는 같은 호출은 남긴 회차를 쓰지 않는다" \
    "$(cat "$d/again1.err" "$d/again2.err" | grep -c '이어받지 않습니다')" 1
  check "이어받기 — 함께 돌아도 아무것도 남지 않는다" "$(ls -A "$d/tmp")" ""
}

# ---------------------------------------------------------------------------
# 11. work the observer lets go of
# ---------------------------------------------------------------------------
group_handed() {
  local d="$WORK/handed" k a rc
  mkdir -p "$d"
  for k in detached reaped; do make_tree "$d/$k"; echo "$k" > "$d/$k/handed"; done
  measure handed-detached "$d/detached" & a=$!
  measure handed-reaped "$d/reaped"; rc=$?
  check "맡긴 일 — 데몬이 거두는 쪽 종료 0" "$rc" 0; show "$rc" "$WORK/handed-reaped/err"
  wait "$a"; rc=$?
  check "맡긴 일 — 떼어 내는 쪽 종료 0" "$rc" 0; show "$rc" "$WORK/handed-detached/err"
  check "맡긴 일 — 일을 넘긴 자식은 먼저 끝났다고 적는다" \
    "$(sed -n 's/^# master 관측 자식	//p' "$WORK/handed-detached/out")" "1개 재생 1 · 먼저 끝남 1"
  # A lap's work is the same in both, so its CPU per lap is too: without the
  # detached process hardly any of it would be left.
  for k in detached reaped; do
    sed -n 's/^# 창	//p' "$WORK/handed-$k/out" | sed -n 's|.* / 1개 CPU .*×\([0-9.]*\) · 심박 \([0-9]*\)번.*|\1 \2|p' > "$d/$k.laps"
  done
  check "맡긴 일 — 떼어 낸 프로세스의 CPU 도 공용 데몬에 든다" \
    "$(awk -v x="$(cell "$WORK/handed-detached/out" 1 '공용 데몬' 5)" -v y="$(cell "$WORK/handed-reaped/out" 1 '공용 데몬' 5)" \
      -v p="$(cat "$d/detached.laps")" -v q="$(cat "$d/reaped.laps")" \
      'BEGIN { split(p, a, " "); split(q, b, " ")
               if (y <= 0 || a[1] * a[2] <= 0 || b[1] * b[2] <= 0) { print "값 없음"; exit }
               r = (x / a[1] / a[2]) / (y / b[1] / b[2]); print (r > 0.6 && r < 1.6 ? "예" : r) }')" 예
}

# ---------------------------------------------------------------------------
# 12. a cut while the driver lives
# ---------------------------------------------------------------------------
group_cut() {
  local d="$WORK/cut" a b
  # cut_start <name> — a call in the background with a scratch home of its own;
  # `p` is its pid. gone <name> — what it left behind.
  cut_start() {
    mkdir -p "$d/$1"
    make_tree "$d/$1.tree"
    [ "$1" != stopped ] || : > "$d/$1.tree/hang"
    TMPDIR="$d/$1" bash "$MEASURE" "$d/$1.tree" --script "$SHORT" > "$d/$1.out" 2> "$d/$1.err" &
    p=$!
  }
  # shellcheck disable=SC2009 # the whole command line is what is searched
  gone() { ls -A "$d/$1"; ps -axo command= | grep -F -e "$d/$1/" -e "$d/$1.tree/" | grep -vF 'grep -F'; }

  # A start that hangs: the hook's payload is a pipe here, read once by the
  # `cat` below. The driver then opens it with the lock in its hand, for ever.
  cut_hanging() {
    local p root="" c
    has_root() { root=$(echo "$d/hanging"/cc-mrl.*/1co1.1/tmp); [ -d "$root" ]; }
    cut_start hanging
    wait_until has_root
    mkfifo "$root/payload.1"
    cat "$root/payload.1" > /dev/null & c=$!
    # A call that ends by itself ends the wait too, and fails the check below.
    while kill -0 "$c" 2>/dev/null && kill -0 "$p" 2>/dev/null; do sleep 0.1; done
    kill "$c" 2>/dev/null
    sleep 1
    kill -TERM "$p"; wait "$p"
    check "끊기 — 자식을 띄우다 멈춘 구동기도 종료 143" "$?" 143
    check "끊기 — 그 구동기는 스스로 끝난다" "$(grep -c '강제로 끝냈습니다' "$d/hanging.err")" 0
    check "끊기 — 그 뒤에 아무것도 남지 않는다" "$(gone hanging)" ""
  }
  # A driver that does nothing any more, with a sleeper and with a tick of the
  # measured tree, whose command line does not name the scratch root.
  cut_stopped() {
    local p pid
    # shellcheck disable=SC2009
    has_seat() { [ -n "$(ps -axo command= | grep -F "$d/stopped/" | grep '/seat 86400$')" ]; }
    # shellcheck disable=SC2009
    has_tick() { [ -n "$(ps -axo command= | grep -F "$d/stopped.tree/orchestrator/fleet.sh dispatch" | grep -vF 'grep -F')" ]; }
    cut_start stopped
    wait_until has_tick
    check "끊기 — 재는 트리의 틱이 돌고 있다" "$?" 0
    wait_until has_seat
    check "끊기 — 오래 자는 자식을 이름으로 찾을 수 있다" "$?" 0
    # shellcheck disable=SC2009
    pid=$(ps -axo pid=,command= | grep -F "$d/stopped/" | awk '/ drive root=/ && !/grep/ { print $1; exit }')
    kill -STOP "$pid"
    kill -TERM "$p"; wait "$p"
    check "끊기 — 멈춘 구동기를 기다리다 끝나는 호출도 종료 143" "$?" 143
    check "끊기 — 강제로 끝냈다고 적는다" "$(grep -c '강제로 끝냈습니다' "$d/stopped.err")" 1
    check "끊기 — 멈춘 구동기의 자식도 남지 않는다" "$(gone stopped)" ""
  }
  mkdir -p "$d"
  cut_hanging > "$d/hanging.result" & a=$!
  cut_stopped > "$d/stopped.result" & b=$!
  wait "$a" "$b"
  cat "$d/hanging.result" "$d/stopped.result"
}

GROUPS_ALL="${*:-count divide rev again never partial real sample resume handed cut}"
for g in $GROUPS_ALL; do { "group_$g"; : > "$WORK/$g.ended"; } > "$WORK/$g.result" & done
wait
for g in $GROUPS_ALL; do cat "$WORK/$g.result"; done > "$WORK/result"
grep '^PASS: ' "$WORK/result"
grep -v '^PASS: ' "$WORK/result" >&2
passed=$(grep -c '^PASS: ' "$WORK/result"); failed=$(grep -c '^FAIL: ' "$WORK/result")
# The checks a group did not come to would otherwise be missing unseen.
for g in $GROUPS_ALL; do
  [ -e "$WORK/$g.ended" ] || { printf 'FAIL: %s 묶음이 끝까지 돌지 않았다\n' "$g" >&2; failed=$((failed + 1)); }
done
printf 'test-measure-run-load: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ] || exit 1
