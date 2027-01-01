#!/usr/bin/env bash
# lint-bash-portability: self-skip
# Test the resident observer: its lifecycle, adoption, the wake FIFOs, the
# usage mark on a pinned copy, and what it must never touch.
#
# EVERYTHING RUNS AGAINST TEMPORARY TREES. The state root is a fresh
# `XDG_STATE_HOME`, and the observer is started from plugin trees this suite
# builds: three versions of one tree (to see a replacement go up and not down),
# each carrying a fixture job module, and a run whose pinned copy is one of
# them. The real plugin tree is only copied from, so a running observer of this
# machine is never judged, replaced or stopped. Every observer started here is
# stopped by the exit trap.
#
# THE STAGE GUARD IS CLEARED, AND ONE PIPELINE VARIABLE IS PLANTED. `ensure`
# starts nothing inside a stage, and this suite is run from one, so the two
# variables that mark a stage are unset; `CC_PIPELINE_RUN_ID` is then set to a
# value the fixture job must never see, which is what case 9 asserts.
#
# Usage: bash scripts/test-observer.sh

set -uo pipefail

CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
for _v in $(compgen -e); do
  case "$_v" in CC_PIPELINE_*) unset "$_v" ;; esac
done
unset CI CC_CMDS_OBSERVER _v
CC_PIPELINE_RUN_ID=leak-from-caller
export CC_PIPELINE_RUN_ID

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"
ORCH="$repo_root/plugins/cc-cmds/orchestrator"

if ! command -v python3 >/dev/null 2>&1; then
  printf 'SKIP: python3 가 없다 — 관측기를 띄울 수 없다\n'
  exit 0
fi

# Without a directory the suite stops here: `cd ""` stays where it is, and the
# trap below would then remove the directory the suite was started from.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-observer-test.XXXXXX") || exit 1
WORK=$(cd "$WORK" && pwd -P)
S="$WORK/state"
export XDG_STATE_HOME="$S"
export CC_OBSERVER_PERIOD=0.3 CC_OBSERVER_GRACE=600
mkdir -p "$S/cc-cmds/run" "$S/cc-cmds/session"

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
differ(){ if [ "$2" != "$3" ]; then ok "$1"; else bad "$1" "두 값이 같다: '$2'"; fi; }

# Every state root an observer was started under, so the trap can stop each.
ROOTS="$S"
cleanup() {
  local r p
  for r in $ROOTS; do
    p=$(cat "$r/cc-cmds/observer/observer.pid" 2>/dev/null || true)
    [ -n "$p" ] && kill -CONT "$p" 2>/dev/null
    XDG_STATE_HOME="$r" python3 "$TA/orchestrator/observer.py" stop >/dev/null 2>&1
  done
  for p in $STRAYS; do kill -KILL "$p" 2>/dev/null; done
  rm -rf "$WORK"
}
STRAYS=""
trap cleanup EXIT

# ---------------------------------------------------------------------------
# The trees
# ---------------------------------------------------------------------------

# The fixture job. It records what the judging call saw — the observer's pid and
# the names of any pipeline variable — through the run's own pinned script, and
# probes one file of its own so case 8 can move it.
make_tree() {
  local d="$1" v="$2"
  mkdir -p "$d/.claude-plugin" "$d/orchestrator"
  cp "$ORCH/observer.py" "$ORCH/observer-protocol" "$d/orchestrator/"
  printf '{"name":"cc-cmds","version":"%s"}\n' "$v" > "$d/.claude-plugin/plugin.json"
  cat > "$d/orchestrator/observer_fixt.py" <<'PY'
import os

JOB = "fixt"
PID_FILE = "fixt.pid"


def probes(run):
    return ["fixt.probe"]


def tick(ctx, run, changed, now):
    rc, out = ctx.call(run, ["fixt.sh"], 5)
    tmp = os.path.join(run, ".fixt.seen.tmp")
    with open(tmp, "w") as f:
        f.write("rc=%d\n%s" % (rc, out))
    os.rename(tmp, os.path.join(run, "fixt.seen"))
    return None
PY
  cat > "$d/orchestrator/fixt.sh" <<'SH'
printf 'observer=%s\n' "${CC_OBSERVER_PID:-}"
for v in $(compgen -e); do
  case "$v" in CC_PIPELINE_*) printf 'leak=%s\n' "$v" ;; esac
done
SH
}

TA="$WORK/tree-a"; make_tree "$TA" 1.0.0
TB="$WORK/tree-b"; make_tree "$TB" 1.1.0
TC="$WORK/tree-c"; make_tree "$TC" 0.9.0
OA="$TA/orchestrator/observer.py"
OB="$TB/orchestrator/observer.py"
OC="$TC/orchestrator/observer.py"

# The run: a pinned copy of tree B, a ledger outside the run directory, and a
# session index naming it.
RID=20261101-0000000a
RD="$S/cc-cmds/run/$RID"
mkdir -p "$RD/plugin" "$WORK/docs"
cp -R "$TB" "$RD/plugin/cc-cmds"
LEDGER="$WORK/docs/$RID.md"
printf '# 원장\n\n- `2026-11-01T00:00:00Z` 시작\n' > "$LEDGER"
printf '%s\n' "$LEDGER" > "$RD/ledger-path"
printf '%s\n' "$RID" > "$S/cc-cmds/session/sess1"
ledger_sum0=$(cksum < "$LEDGER")

# The notifier stubs, first on PATH. Nothing here may reach them.
STUB="$WORK/stub"; mkdir -p "$STUB"
NOTE_LOG="$WORK/notifier.log"
for n in terminal-notifier osascript; do
  printf '#!/bin/sh\necho "%s $*" >> "%s"\n' "$n" "$NOTE_LOG" > "$STUB/$n"
  chmod +x "$STUB/$n"
done
export PATH="$STUB:$PATH"

st()     { python3 "$1" status 2>/dev/null; }
opid()   { cat "$S/cc-cmds/observer/observer.pid" 2>/dev/null | tr -d '[:space:]'; }
rec_of() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' \
             "$S/cc-cmds/observer/record.json" "$1" 2>/dev/null; }
mode_of(){ python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1" 2>/dev/null; }
age_back(){ python3 -c 'import os,sys,time; t=time.time()-float(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$1" "$2"; }
alive()  { kill -0 "$1" 2>/dev/null; }

is_running(){ [ "$(st "$1")" = running ]; }
file_is()   { [ "$(tr -d '[:space:]' < "$1" 2>/dev/null)" = "$2" ]; }

# ---------------------------------------------------------------------------
# 1. ensure starts it
# ---------------------------------------------------------------------------
python3 "$OA" ensure; check "1 ensure 는 0 으로 끝난다" "$?" 0
wait_until is_running "$OA"
check "1 status 가 running" "$(st "$OA")" running
P1=$(rec_of pid)
check "1 record.json 의 열쇠 여섯" \
  "$(python3 -c 'import json,sys; print(",".join(sorted(json.load(open(sys.argv[1])))))' "$S/cc-cmds/observer/record.json")" \
  "fingerprint,pid,root,schema,started,version"
check "1 record.json 은 0600" "$(mode_of "$S/cc-cmds/observer/record.json")" 0o600
check "1 상태 디렉터리는 0700" "$(mode_of "$S/cc-cmds/observer")" 0o700
check "1 observer.pid 가 그 pid" "$(opid)" "$P1"
check "1 기록의 판본이 기동한 트리의 판본" "$(rec_of version)" 1.0.0
check "1 ensure 는 ensure.at 을 쓰지 않는다" \
  "$([ -e "$S/cc-cmds/observer/ensure.at" ] && echo 있음 || echo 없음)" 없음

# ---------------------------------------------------------------------------
# 2. versions: same keeps, lower keeps, higher replaces
# ---------------------------------------------------------------------------
python3 "$OA" ensure
check "2 같은 판본의 ensure 는 pid 를 바꾸지 않는다" "$(rec_of pid)" "$P1"
python3 "$OC" ensure
check "2 낮은 판본의 ensure 는 손대지 않는다" "$(rec_of pid)" "$P1"
python3 "$OB" ensure
P2=$(rec_of pid)
differ "2 높은 판본의 ensure 는 교체한다" "$P2" "$P1"
check "2 교체한 기록의 판본" "$(rec_of version)" 1.1.0
if alive "$P1"; then bad "2 옛 데몬이 내려갔다" "pid $P1 가 살아 있다"; else ok "2 옛 데몬이 내려갔다"; fi
wait_until is_running "$OB"

# ---------------------------------------------------------------------------
# 3. a stopped observer is hung, and ensure replaces it
# ---------------------------------------------------------------------------
kill -STOP "$P2"; STRAYS="$STRAYS $P2"
age_back "$S/cc-cmds/observer/heartbeat" 31
check "3 SIGSTOP 과 31초 전 heartbeat 이면 hung" "$(st "$OB")" hung
python3 "$OB" ensure
P3=$(rec_of pid)
differ "3 hung 이면 ensure 가 교체한다" "$P3" "$P2"
if alive "$P2"; then bad "3 멈춘 데몬은 KILL 로 내려갔다" "pid $P2 가 살아 있다"; else ok "3 멈춘 데몬은 KILL 로 내려갔다"; fi
wait_until is_running "$OB"
check "3 새 데몬이 running" "$(st "$OB")" running

# ---------------------------------------------------------------------------
# 4. the off switches and the stage guard
# ---------------------------------------------------------------------------
off_case() {
  local label="$1"; shift
  local r="$WORK/off-$label"
  mkdir -p "$r/cc-cmds/run" "$r/cc-cmds/session"
  env XDG_STATE_HOME="$r" "$@" python3 "$OA" ensure; check "4 $label: ensure 는 0" "$?" 0
  if [ -e "$r/cc-cmds/observer/ensure.at" ] || [ -e "$r/cc-cmds/observer/record.json" ]; then
    bad "4 $label: ensure.at 도 기록도 생기지 않는다" "$(ls "$r/cc-cmds/observer" 2>/dev/null | tr '\n' ' ')"
  else
    ok "4 $label: ensure.at 도 기록도 생기지 않는다"
  fi
}
off_case off CC_CMDS_OBSERVER=off
check "4 off: status 가 off" "$(env CC_CMDS_OBSERVER=off XDG_STATE_HOME="$WORK/off-off" python3 "$OA" status)" off
env CC_CMDS_OBSERVER=off python3 "$OB" adopt --run-dir "$RD" --job fixt -- x 2>/dev/null
differ "4 off: adopt 는 0 이 아니다" "$?" 0
off_case ci CI=1
check "4 CI: status 가 off" "$(env CI=1 XDG_STATE_HOME="$WORK/off-ci" python3 "$OA" status)" off
env CI=1 python3 "$OB" adopt --run-dir "$RD" --job fixt -- x 2>/dev/null
differ "4 CI: adopt 는 0 이 아니다" "$?" 0
off_case stage CC_PIPELINE_STAGE_ID=A#1
off_case segment CC_PIPELINE_SEGMENT=A

# ---------------------------------------------------------------------------
# 5. the grace ends an idle observer
# ---------------------------------------------------------------------------
G="$WORK/grace"; mkdir -p "$G/cc-cmds/run" "$G/cc-cmds/session"; ROOTS="$ROOTS $G"
env XDG_STATE_HOME="$G" CC_OBSERVER_GRACE=1 CC_OBSERVER_PERIOD=0.2 python3 "$OA" ensure
GP=$(cat "$G/cc-cmds/observer/observer.pid" 2>/dev/null | tr -d '[:space:]')
gone() { ! alive "$GP"; }
if [ -n "$GP" ] && wait_until gone; then ok "5 등록도 채택도 없으면 유예 뒤 끝난다"; else bad "5 유예 종료" "pid ${GP:-없음}"; fi
if [ -e "$G/cc-cmds/observer/record.json" ] || [ -e "$G/cc-cmds/observer/observer.pid" ]; then
  bad "5 유예 종료 뒤 기록과 observer.pid 가 없다" "$(ls "$G/cc-cmds/observer" | tr '\n' ' ')"
else
  ok "5 유예 종료 뒤 기록과 observer.pid 가 없다"
fi

# ---------------------------------------------------------------------------
# 6. adopt, and what it refuses
# ---------------------------------------------------------------------------
python3 "$OB" adopt --run-dir "$RD" --job fixt -- --run-dir "$RD" --interval 60
check "6 픽스처 작업의 adopt 는 0" "$?" 0
P3=$(opid)
check "6 pid 파일이 데몬 pid 를 담는다" "$(cat "$RD/fixt.pid" 2>/dev/null)" "$P3"
check "6 args 파일이 인자를 한 줄씩 담는다" "$(cat "$RD/observer.jobs/fixt.args" 2>/dev/null | tr '\n' '|')" \
  "--run-dir|$RD|--interval|60|"
check "6 observer.wake.d 는 0700" "$(mode_of "$RD/observer.wake.d")" 0o700

RN="$S/cc-cmds/run/20261101-0000000b"
mkdir -p "$RN/plugin"; cp -R "$TB" "$RN/plugin/cc-cmds"; rm -f "$RN/plugin/cc-cmds/orchestrator/observer-protocol"
python3 "$OB" adopt --run-dir "$RN" --job fixt -- x 2>/dev/null
differ "6 표지가 없는 런은 0 이 아니다" "$?" 0
python3 "$OB" adopt --run-dir "$RD" --job nope -- x 2>/dev/null
differ "6 모르는 작업은 0 이 아니다" "$?" 0
RO="$WORK/elsewhere/20261101-0000000c"
mkdir -p "$RO/plugin"; cp -R "$TB" "$RO/plugin/cc-cmds"
python3 "$OB" adopt --run-dir "$RO" --job fixt -- x 2>/dev/null
differ "6 런 루트 밖의 런 디렉터리는 0 이 아니다" "$?" 0
ln -s "$RD" "$S/cc-cmds/run/20261101-0000000d"
python3 "$OB" adopt --run-dir "$S/cc-cmds/run/20261101-0000000d" --job fixt -- x 2>/dev/null
differ "6 심볼릭 링크인 런 디렉터리는 0 이 아니다" "$?" 0
RL="$S/cc-cmds/run/20261101-0000000e"
mkdir -p "$RL"; ln -s "$TB" "$RL/plugin"
python3 "$OB" adopt --run-dir "$RL" --job fixt -- x 2>/dev/null
differ "6 고정 사본이 런 밖을 가리키는 런은 0 이 아니다" "$?" 0

# ---------------------------------------------------------------------------
# 9. what the judging call saw
# ---------------------------------------------------------------------------
seen_ok() { grep -q "^observer=$(opid)\$" "$RD/fixt.seen" 2>/dev/null; }
wait_until seen_ok
check "9 판정 호출의 CC_OBSERVER_PID 가 데몬 pid" "$(sed -n 's/^observer=//p' "$RD/fixt.seen" 2>/dev/null)" "$(opid)"
check "9 판정 호출의 환경에 CC_PIPELINE_* 가 없다" "$(grep -c '^leak=' "$RD/fixt.seen" 2>/dev/null)" 0

# ---------------------------------------------------------------------------
# 8. the wake FIFOs
# ---------------------------------------------------------------------------
WD="$RD/observer.wake.d"
FIFO="$WD/test.$$.fifo"
mkfifo -m 600 "$FIFO"
exec 7<>"$FIFO"
drain() { while read -r -t 1 -u 7 _; do :; done; }
# One byte read off the wake FIFO; `wait_until` repeats it until a byte comes.
wake_byte() { read -r -t 1 -u 7 _; }
sleep 1; drain
printf '1\n' > "$RD/fixt.probe"
if wait_until wake_byte; then ok "8 탐침이 바뀌면 FIFO 에 한 바이트가 온다"; else bad "8 탐침 변화의 깨움" "공용 상한 안에 오지 않았다"; fi
# Three changes, a period apart, with nothing read in between; the first byte is
# waited for, and what is left is counted over a quiet window.
printf '2\n' > "$RD/fixt.probe"; sleep 0.8
printf '3\n' > "$RD/fixt.probe"; sleep 0.8
printf '4\n' > "$RD/fixt.probe"; sleep 0.8
got=0
wait_until wake_byte && got=1
while read -r -t 1 -u 7 _; do got=$((got + 1)); done
check "8 읽지 않은 채 세 번 바꿔도 read 는 한 번만 성공한다" "$got" 1

true & DEADP=$!; wait "$DEADP" 2>/dev/null
mkfifo -m 600 "$WD/dead.$DEADP.fifo"
dead_gone() { [ ! -e "$WD/dead.$DEADP.fifo" ]; }
if wait_until dead_gone; then ok "8 주인 pid 가 죽은 FIFO 는 지워진다"; else bad "8 죽은 주인의 FIFO" "남아 있다"; fi

mkfifo -m 600 "$WD/noreader.$$.fifo"
printf '5\n' > "$RD/fixt.probe"
if wait_until wake_byte; then ok "8 읽는 쪽이 없는 FIFO 앞에서 바퀴가 막히지 않는다"; else bad "8 읽는 쪽 없는 FIFO" "다른 FIFO 의 깨움이 오지 않았다"; fi
rm -f "$WD/noreader.$$.fifo"

printf 'pid=1\nrefreshed=100\n' > "$RD/relay.live"
sleep 1; drain
printf 'pid=1\nrefreshed=200\n' > "$RD/relay.live"
if read -r -t 2 -u 7 _; then bad "8 relay.live 의 refreshed= 만 바뀐 것은 깨우지 않는다" "깨움이 왔다"; else ok "8 relay.live 의 refreshed= 만 바뀐 것은 깨우지 않는다"; fi
printf 'pid=2\nrefreshed=300\n' > "$RD/relay.live"
if wait_until wake_byte; then ok "8 relay.live 의 다른 내용이 바뀌면 깨운다"; else bad "8 relay.live 내용 변화" "깨움이 오지 않았다"; fi
exec 7>&-
rm -f "$FIFO"

# ---------------------------------------------------------------------------
# 7. a killed observer is replaced and the new one re-adopts from the index
# ---------------------------------------------------------------------------
P4=$(opid)
kill -KILL "$P4"
gone4() { ! alive "$P4"; }
wait_until gone4
python3 "$OB" ensure
P5=$(opid)
differ "7 KILL 뒤 ensure 는 새 데몬을 띄운다" "$P5" "$P4"
readopted() { file_is "$RD/fixt.pid" "$P5"; }
if wait_until readopted; then ok "7 새 데몬이 세션 색인으로 그 런을 다시 채택해 pid 파일을 다시 쓴다"
else bad "7 재채택" "fixt.pid=$(cat "$RD/fixt.pid" 2>/dev/null), 데몬=$P5"; fi

# ---------------------------------------------------------------------------
# 10. the usage mark of a pinned copy
# ---------------------------------------------------------------------------
python3 "$OB" stop
check "10 stop 뒤 기록이 없다" "$(ls "$S/cc-cmds/observer/record.json" 2>/dev/null)" ""
if [ -e "$RD/fixt.pid" ]; then bad "10 stop 은 작업 pid 파일을 지운다" "남아 있다"; else ok "10 stop 은 작업 pid 파일을 지운다"; fi
if [ -e "$RD/observer.jobs/fixt.args" ]; then ok "10 stop 뒤에도 args 는 남는다(재기동 복원)"; else bad "10 args 보존" "지워졌다"; fi
OP="$RD/plugin/cc-cmds/orchestrator/observer.py"
python3 "$OP" ensure
wait_until is_running "$OP"
P6=$(opid)
# The daemon is seen running before start() writes the mark, so wait for the
# mark to carry its pid instead of reading it right after the daemon is up.
mark_has_pid() { [ "$(sed -n 's/^pid=//p' "$RD/observer.code-inuse" 2>/dev/null)" = "$P6" ]; }
wait_until mark_has_pid
check "10 고정 사본으로 뜬 데몬이 사용 표지에 자기 pid 를 쓴다" "$(sed -n 's/^pid=//p' "$RD/observer.code-inuse" 2>/dev/null)" "$P6"
fp_want=$(LC_ALL=C ps -o lstart= -p "$P6" | tr -s ' ' | sed 's/^ //; s/ $//')
check "10 사용 표지의 지문이 ps lstart" "$(sed -n 's/^fingerprint=//p' "$RD/observer.code-inuse" 2>/dev/null)" "$fp_want"
check "10 사용 표지는 0600" "$(mode_of "$RD/observer.code-inuse")" 0o600
python3 "$OP" stop
if [ -e "$RD/observer.code-inuse" ]; then bad "10 stop 뒤 사용 표지가 지워진다" "남아 있다"; else ok "10 stop 뒤 사용 표지가 지워진다"; fi

# ---------------------------------------------------------------------------
# 11. what it never touched
# ---------------------------------------------------------------------------
check "11 픽스처 런의 원장 바이트가 그대로다" "$(cksum < "$LEDGER")" "$ledger_sum0"
if [ -e "$RD/halt" ]; then bad "11 halt/ 가 생기지 않는다" "생겼다"; else ok "11 halt/ 가 생기지 않는다"; fi
if [ -s "$NOTE_LOG" ]; then bad "11 알림 도구 스텁이 불리지 않는다" "$(cat "$NOTE_LOG")"; else ok "11 알림 도구 스텁이 불리지 않는다"; fi

# ---------------------------------------------------------------------------
# 12. a batch job keeps a slot while the ticks are slow
# ---------------------------------------------------------------------------
# Six runs whose tick holds its slot for a second and is due again at once, and
# one run of a batch job, are passed through `observe` and `batch` the way
# `one_pass` orders them. With one shared limit the ticks of the previous pass
# still held every slot whenever `batch` looked, so the batch never ran.
out=$(python3 - "$ORCH" "$WORK/slots" <<'PY'
import os, sys, threading, time
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import observer

base = sys.argv[2]
mu = threading.Lock()
live = {"n": 0, "max": 0}
calls = []


class Slow:
    PID_FILE = "slow.pid"

    @staticmethod
    def probes(run):
        return []

    @staticmethod
    def tick(ctx, run, changed, now):
        with mu:
            live["n"] += 1
            live["max"] = max(live["max"], live["n"])
        time.sleep(1.0)
        with mu:
            live["n"] -= 1
        return time.time()


class Batched:
    PID_FILE = "batched.pid"

    @staticmethod
    def probes(run):
        return []

    @staticmethod
    def tick(ctx, run, changed, now):
        return None

    @staticmethod
    def batch(ctx, runs, now):
        calls.append(now)


d = observer.Daemon()
d.mods = {"slow": Slow, "batched": Batched}
for i in range(7):
    rd = os.path.join(base, "r%d" % i)
    os.makedirs(rd)
    r = observer.Run(rd)
    r.jobs["batched" if i == 6 else "slow"] = observer.Job([])
    d.runs[rd] = r
end = time.time() + 3.0
while time.time() < end:
    now = time.time()
    due = []
    for r in list(d.runs.values()):
        due += d.observe(r, now)
    d.start_ticks(due, now)
    d.batch(now)
    time.sleep(0.1)
print("batches=%d" % len(calls))
print("maxticks=%d" % live["max"])
print("limit=%d" % observer.CHILD_LIMIT)
PY
)
n=$(printf '%s\n' "$out" | sed -n 's/^batches=//p')
if [ "${n:-0}" -ge 10 ]; then ok "12 틱이 슬롯을 붙잡고 있어도 일괄 질의가 주기마다 돈다"
else bad "12 틱이 슬롯을 붙잡고 있어도 일괄 질의가 주기마다 돈다" "3초 동안 batch ${n:-0}번"; fi
lim=$(printf '%s\n' "$out" | sed -n 's/^limit=//p')
check "12 쉬고 있는 일괄 잡 몫으로 틱은 상한보다 하나 적게 돈다" \
  "$(printf '%s\n' "$out" | sed -n 's/^maxticks=//p')" "$(( ${lim:-4} - 1 ))"

# ---------------------------------------------------------------------------
# 13. the start and end lines say who started it and why it ended
# ---------------------------------------------------------------------------
# Case 5's observer was started with two `CC_OBSERVER_` variables of its own and
# ended by the grace, so its log holds both lines.
GL="$G/cc-cmds/observer/observer.log"
start_line=$(grep '관측기 기동 pid=' "$GL" 2>/dev/null | tail -1)
case "$start_line" in
  *" 부모="[0-9]*:*" 환경="*CC_OBSERVER_GRACE*) ok "13 기동 줄에 부모 pid·명령 이름과 CC_OBSERVER_ 변수 이름이 있다" ;;
  *) bad "13 기동 줄의 부모·환경" "$start_line" ;;
esac
case "$start_line" in
  *CC_OBSERVER_GRACE=*|*CC_OBSERVER_PERIOD=*) bad "13 기동 줄은 변수 값을 남기지 않는다" "$start_line" ;;
  *) ok "13 기동 줄은 변수 값을 남기지 않는다" ;;
esac
check "13 유예 종료 뒤 종료 줄의 사유가 유예" \
  "$(grep '관측기 종료 pid=' "$GL" 2>/dev/null | tail -1 | sed -n 's/.* 사유=//p')" "유예"

# ---------------------------------------------------------------------------
# 14. the ticks of every run start while slow recomputations fill the slots
# ---------------------------------------------------------------------------
# Eight status line registrations whose script sleeps past the child timeout,
# and six runs of a job whose tick leaves a mark file. A recomputation took the
# slot a reaped one freed in the same pass, so the ticks found no slot for as
# long as recomputations kept failing; every run's tick must start within 30s
# of its adoption, and a tick kept waiting leaves a `바퀴 미룸` line.
H="$WORK/starve"; mkdir -p "$H/cc-cmds/run" "$H/cc-cmds/session"; ROOTS="$ROOTS $H"
TD="$WORK/tree-d"
mkdir -p "$TD/.claude-plugin" "$TD/orchestrator"
cp "$ORCH/observer.py" "$ORCH/observer-protocol" "$TD/orchestrator/"
printf '{"name":"cc-cmds","version":"1.0.0"}\n' > "$TD/.claude-plugin/plugin.json"
cat > "$TD/orchestrator/observer_mark.py" <<'PY'
import os

JOB = "mark"
PID_FILE = "mark.pid"


def probes(run):
    return []


def tick(ctx, run, changed, now):
    with open(os.path.join(run, "mark.ticked"), "a") as f:
        f.write("%d\n" % int(now))
    return now + 1.0
PY
printf 'sleep 30\n' > "$TD/orchestrator/statusline.sh"
OD="$TD/orchestrator/observer.py"
for i in 1 2 3 4 5 6 7 8; do
  printf '' > "$H/cc-cmds/session/sl$i"
  mkdir -p "$H/cc-cmds/observer/sl"
  printf 'script=%s\nsid=sl%s\ntranscript=\ncwd=/\n' "$TD/orchestrator/statusline.sh" "$i" \
    > "$H/cc-cmds/observer/sl/sl$i.reg"
done
starve_runs=""
for i in 1 2 3 4 5 6; do
  r="$H/cc-cmds/run/20261102-0000000$i"
  mkdir -p "$r/plugin"; cp -R "$TD" "$r/plugin/cc-cmds"
  starve_runs="$starve_runs $r"
done
# The observer starts on the registrations alone, so its first passes fill the
# slots with sleeping recomputations before any run is adopted.
env XDG_STATE_HOME="$H" CC_OBSERVER_TICK_DEFER_LOG=1 python3 "$OD" ensure
sleep 2
t_adopt=$(date +%s)
for r in $starve_runs; do
  env XDG_STATE_HOME="$H" CC_OBSERVER_TICK_DEFER_LOG=1 python3 "$OD" adopt --run-dir "$r" --job mark -- x \
    >/dev/null 2>&1 || bad "14 채택" "$r"
done
all_ticked() {
  local r
  for r in $starve_runs; do [ -s "$r/mark.ticked" ] || return 1; done
  return 0
}
# lint-test-clock: disable=elapsed-compare 대기 상한일 뿐 판정은 아래 n_ticked 의 check 가 한다
while ! all_ticked && [ $(( $(date +%s) - t_adopt )) -lt 30 ]; do sleep 0.5; done
n_ticked=0
for r in $starve_runs; do [ -s "$r/mark.ticked" ] && n_ticked=$((n_ticked + 1)); done
check "14 사실 계산이 슬롯을 채워도 채택 뒤 30초 안에 여섯 런의 잡 바퀴가 모두 돈다" "$n_ticked" 6
HL="$H/cc-cmds/observer/observer.log"
check "14 바퀴 실패 줄이 없다" "$(grep -c '바퀴 실패' "$HL" 2>/dev/null)" 0
if grep -q '바퀴 미룸 mark .* — 슬롯 [0-9]*/[0-9]* 가 [0-9]*초째 차 있다' "$HL" 2>/dev/null; then
  ok "14 슬롯을 기다린 잡 바퀴가 바퀴 미룸 줄을 남긴다"
else
  bad "14 바퀴 미룸 줄" "$(tail -5 "$HL" 2>/dev/null | tr '\n' '|')"
fi
env XDG_STATE_HOME="$H" python3 "$OD" stop

# ---------------------------------------------------------------------------
# 15. while a tick waits, the one recomputation goes round the registrations
# ---------------------------------------------------------------------------
# Three status line registrations whose inputs move on every pass, the way a
# session with a live run does when its ledger grows while its child runs.
# `recompute` is called as a waiting pass with no child running, and starting a
# child is recorded instead of run, so every registration stays eligible. The
# one slot must reach every registration, not the first one in sorted order on
# every pass.
RR="$WORK/rotate"
RT="$RR/cc-cmds/run/20261103-0000000r/plugin/cc-cmds/orchestrator"
mkdir -p "$RT" "$RR/cc-cmds/session" "$RR/cc-cmds/observer/sl"
printf 'sleep 30\n' > "$RT/statusline.sh"
for i in 1 2 3; do
  printf '' > "$RR/cc-cmds/session/rot$i"
  printf 'script=%s\nsid=rot%s\ntranscript=t0\ncwd=/\n' "$RT/statusline.sh" "$i" \
    > "$RR/cc-cmds/observer/sl/rot$i.reg"
done
out=$(XDG_STATE_HOME="$RR" python3 - "$ORCH" "$RR/cc-cmds/observer/sl" "$RT/statusline.sh" <<'PY'
import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import observer

kd, script = sys.argv[2], sys.argv[3]
d = observer.Daemon()
started = []
d.start_facts = lambda kind, sid, reg, sig, now, pair=None: started.append(sid)
for n in range(6):
    for i in (1, 2, 3):
        with open(os.path.join(kd, "rot%d.reg" % i), "w") as f:
            f.write("script=%s\nsid=rot%d\ntranscript=t%d\ncwd=/\n" % (script, i, n))
    d.recompute(1000.0 + n, waiting=1)
print("started=%s" % ",".join(started))
PY
)
check "15 바퀴가 기다리는 동안 사실 계산 슬롯 하나가 입력이 바뀌는 등록들을 돌아가며 준다" \
  "$(printf '%s\n' "$out" | sed -n 's/^started=//p')" "rot1,rot2,rot3,rot1,rot2,rot3"

# 16 — 런이 새 버전으로 옮겨 가면 루프는 `plugin.g<N>/cc-cmds` 아래의 사본에서 돈다.
# 관측기가 그 경로를 런의 사본으로 받지 않으면 옮겨 간 루프의 등록을 버린다. 세대는
# 2 부터이고 앞자리 0 은 없으므로, `plugin.g1`·`plugin.g02` 는 런의 사본이 아니다.
GR="$WORK/gen-root"
for gd in plugin plugin.g2 plugin.g12 plugin.g1 plugin.g02 plugin.gx; do
  mkdir -p "$GR/cc-cmds/run/rg/$gd/cc-cmds/orchestrator"
  printf '#!/bin/sh\n' > "$GR/cc-cmds/run/rg/$gd/cc-cmds/orchestrator/watch.sh"
done
out=$(XDG_STATE_HOME="$GR" python3 - "$ORCH" "$GR/cc-cmds/run/rg" <<'PY'
import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import observer

rd = sys.argv[2]
res = []
for gd in ("plugin", "plugin.g2", "plugin.g12", "plugin.g1", "plugin.g02", "plugin.gx"):
    p = os.path.join(rd, gd, "cc-cmds", "orchestrator", "watch.sh")
    res.append("%s=%s" % (gd, "예" if observer.script_ok(p, "watch.sh") else "아니오"))
print(" ".join(res))
PY
)
check "16 세대 사본의 스크립트를 런의 사본으로 받고 철자가 다른 세대 디렉터리는 받지 않는다" \
  "$out" "plugin=예 plugin.g2=예 plugin.g12=예 plugin.g1=아니오 plugin.g02=아니오 plugin.gx=아니오"

# 17 — 관측기 자신이 세대 사본에서 돌면 그 런에 `observer.code-inuse` 를 남긴다. 이
# 표지가 없으면 런 디렉터리가 도는 코드째로 회수된다.
out=$(XDG_STATE_HOME="$GR" python3 - "$ORCH" "$GR/cc-cmds/run/rg" <<'PY'
import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import observer

rd = sys.argv[2]
mark = os.path.join(rd, "observer.code-inuse")
res = []
for gd in ("plugin", "plugin.g2", "plugin.g02"):
    if os.path.exists(mark):
        os.unlink(mark)
    observer.CODE_ROOT = os.path.join(rd, gd, "cc-cmds")
    observer.Daemon().write_inuse()
    res.append("%s=%s" % (gd, "예" if os.path.exists(mark) else "아니오"))
print(" ".join(res))
PY
)
check "17 세대 사본에서 도는 관측기가 그 런에 사용 중 표지를 남긴다" \
  "$out" "plugin=예 plugin.g2=예 plugin.g02=아니오"

# 18 — master 작업. 런이 몇이든 주기마다 한 런의 고정 사본에만 `master-once` 를
# 시키고, 가장 오래전에 시킨 런부터 돌아가며 준다. 시각은 고정한 값을 넘겨 센다.
MR="$WORK/master-root"; MRR="$MR/cc-cmds/run"; ROOTS="$ROOTS $MR"
TM="$WORK/tree-m"; make_tree "$TM" 1.0.0
cp "$ORCH/observer_master.py" "$TM/orchestrator/"
cat > "$TM/orchestrator/fleet.sh" <<'SH'
printf '%s %s\n' "$(basename "${0%/plugin/*}")" "$*" >> "$TEST_MASTER_LOG"
[ ! -e "${0%/plugin/*}/fail" ] || exit 1
exit 0
case x in
    master-once)  : ;;
esac
SH
mkdir -p "$MR/cc-cmds/session"
for r in ma mb mc mold; do mkdir -p "$MRR/$r/plugin"; cp -R "$TM" "$MRR/$r/plugin/cc-cmds"; done
printf 'case x in master-watch) : ;; esac\n' > "$MRR/mold/plugin/cc-cmds/orchestrator/fleet.sh"
export TEST_MASTER_LOG="$WORK/master-once.log"; : > "$TEST_MASTER_LOG"
out=$(XDG_STATE_HOME="$MR" python3 - "$TM/orchestrator" "$MRR" <<'PY'
import os, sys, time
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import observer
import observer_master as m

root, log = sys.argv[2], os.environ["TEST_MASTER_LOG"]
rds = {n: os.path.join(root, n) for n in ("ma", "mb", "mc")}
d = observer.Daemon()
d.mods = {"master": m}
for n, rd in rds.items():
    r = observer.Run(rd)
    r.jobs["master"] = observer.Job(["u-" + n])
    d.runs[rd] = r
ctx = observer.Ctx(d, "master")


def asked():
    with open(log) as f:
        got = [" ".join(x.split()) for x in f]
    open(log, "w").close()
    return ",".join(got) or "-"


def round_at(now):
    return [m.tick(ctx, rd, False, now) for rd in rds.values()]


t = time.time()
due = round_at(t)
print("first=%s" % asked())
print("due=%s" % ",".join("%g" % (x - t) for x in due))
round_at(t + m.INTERVAL_S - 1)
print("early=%s" % asked())
for i in (1, 2, 3):
    round_at(t + i * m.INTERVAL_S)
    print("round%d=%s" % (i, asked()))
# The run whose turn it is fails: the next run is asked soon, not a period later.
t += 4 * m.INTERVAL_S
open(os.path.join(rds["mb"], "fail"), "w").close()
due = round_at(t)
print("failed=%s" % asked())
print("retry=%g" % (min(due) - t))
round_at(t + m.RETRY_S)
print("next=%s" % asked())
os.unlink(os.path.join(rds["mb"], "fail"))
# A run that ended is let go, and the others are still asked.
open(os.path.join(rds["ma"], "done"), "w").close()
round_at(t + m.RETRY_S + m.INTERVAL_S)
print("ended=%s" % asked())
d.apply_drops()
print("held=%s" % ",".join(n for n, rd in rds.items() if rd in d.runs and "master" in d.runs[rd].jobs))
os.environ["FLEET_MASTER_INTERVAL_TEST_SECONDS"] = "500"
print("longer=%d" % m._interval())
os.environ["FLEET_MASTER_INTERVAL_TEST_SECONDS"] = "2"
print("shorter=%d" % m._interval())
print("interval=%d" % m.INTERVAL_S)
print("pidfile=%s" % m.PID_FILE)
PY
)
mv_of() { printf '%s\n' "$out" | sed -n "s/^$1=//p"; }
check "18 런이 셋이어도 한 주기에 한 런만, 맡길 때의 레인으로 부른다" "$(mv_of first)" "ma master-once u-ma"
check "18 부른 뒤 다음 볼 시각은 한 주기 뒤다" "$(mv_of due)" "120,120,120"
check "18 한 주기가 차기 전에는 부르지 않는다" "$(mv_of early)" "-"
check "18 다음 주기에는 가장 오래전에 부른 런을 부른다" "$(mv_of round1) $(mv_of round2) $(mv_of round3)" \
  "mb master-once u-mb mc master-once u-mc ma master-once u-ma"
check "18 실패하면 한 주기를 기다리지 않고 다음 런을 부른다" "$(mv_of failed):$(mv_of retry):$(mv_of next)" \
  "mb master-once u-mb:10:mc master-once u-mc"
check "18 끝난 런은 놓고 남은 런을 계속 부른다" "$(mv_of ended):$(mv_of held)" "mb master-once u-mb:mb,mc"
check "18 시험용 주기 변수는 주기를 줄이기만 한다" "$(mv_of longer):$(mv_of shorter)" "120:2"
fleet_const() { sed -n "s/^readonly $1=\([0-9]*\).*/\1/p" "$ORCH/fleet.sh"; }
check "18 작업의 주기가 관측 자식의 주기와 같다" \
  "$(fleet_const FLEET_MASTER_INTERVAL_SECONDS):$(fleet_const FLEET_MASTER_WATCH_TICK_SECONDS)" "$(mv_of interval):$(mv_of interval)"
case "$(mv_of pidfile)" in
  ''|*.pid) bad "18 pid 기록의 이름은 스테이지로 읽히는 .pid 로 끝나지 않는다" "$(mv_of pidfile)" ;;
  *) ok "18 pid 기록의 이름은 스테이지로 읽히는 .pid 로 끝나지 않는다" ;;
esac
XDG_STATE_HOME="$MR" python3 "$TM/orchestrator/observer.py" adopt --run-dir "$MRR/mold" --job master -- u1 2>"$WORK/mold.err"
check "18 고정 사본의 fleet.sh 가 master-once 를 모르는 런은 맡지 않고 까닭을 남긴다" \
  "$?:$(grep -c '거절 — 런의 fleet.sh 에 master-once 가 없다' "$WORK/mold.err")" "2:1"
check "18 맡지 않은 런 때문에 관측기를 띄우지 않는다" "$([ -e "$MR/cc-cmds/observer/record.json" ] && echo 있음 || echo 없음)" 없음
XDG_STATE_HOME="$MR" python3 "$TM/orchestrator/observer.py" adopt --run-dir "$MRR/mc" --job master -- u1 2>/dev/null
check "18 새 사본의 런은 맡는다" "$?" 0
mc_asked() { grep -q '^mc master-once u1$' "$TEST_MASTER_LOG"; }
if wait_until mc_asked; then ok "18 맡은 데몬이 그 런의 master-once 를 부른다"; else bad "18 맡은 데몬의 호출" "$(cat "$TEST_MASTER_LOG")"; fi
XDG_STATE_HOME="$MR" python3 "$TM/orchestrator/observer.py" stop

# ---------------------------------------------------------------------------
# 19-28. a session's facts block: when it is computed, renewed and dropped
# ---------------------------------------------------------------------------
# Every pass below is one `recompute` with an injected clock, so nothing waits
# for the minutes it speaks of. `facts_fx.py` builds a run that holds one of
# every file and process the two display scripts read. In the cases that count
# computations, starting a child is replaced by writing a block at once; the
# cases that ask what is drawn run the real scripts, with a `date` stub that
# answers the injected clock. Each case has a state root of its own and they
# all run at the same time; their lines are read back in order below.
FXD="$WORK/fx"; mkdir -p "$FXD"
cat > "$FXD/facts_fx.py" <<'PY'
import atexit, os, subprocess, sys, time
sys.dont_write_bytecode = True
sys.path.insert(0, os.environ["FX_ORCH"])
import observer

observer.log = lambda msg: None   # standard output carries the verdicts

T = 1900000000         # the first computation
P = T + 60              # the pass that renews it
FAR = 9999999999
RID = "run-fx"
ROOT = os.environ["XDG_STATE_HOME"]


def ok(label):
    print("PASS\t" + label)


def bad(label, why):
    print("FAIL\t%s\t%s" % (label, str(why).replace("\n", "|")))


def check(label, got, want):
    if got == want:
        ok(label)
    else:
        bad(label, "got '%s', want '%s'" % (got, want))


procs = []


def spawn():
    p = subprocess.Popen(["sleep", "600"])
    procs.append(p)
    return p


def kill(p):
    p.kill()
    p.wait()


atexit.register(lambda: [kill(p) for p in procs if p.poll() is None])


def put(path, text, t):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    os.utime(path, (t, t))


class Fx:
    """One run, one session registered for both screens, one daemon."""
    n = 0

    def __init__(self, role=None, grew=T - 7200, reset=FAR, defer=FAR, resume=FAR,
                 seen=FAR, hb_at=None, refreshed=None, waited=None, nxt=FAR, stall="900\n%d\nx\n"):
        Fx.n += 1
        self.base = os.path.join(ROOT, "s%d" % Fx.n)
        os.environ["XDG_STATE_HOME"] = self.base
        self.rd = os.path.join(observer.run_root(), RID)
        self.code = os.path.join(self.rd, "plugin", "cc-cmds", "orchestrator")
        self.led = os.path.join(self.base, "docs", RID + ".md")
        self.wt = os.path.join(self.base, "wt")
        self.gd = os.path.join(self.base, "git", "worktrees", "b")
        self.idx = os.path.join(observer.session_dir(), "s")
        self.borrow = os.path.join(self.base, "cc-lane", "borrow.json")
        self.grew, self.reset, self.defer, self.resume = grew, reset, defer, resume
        self.hb_at, self.refreshed, self.waited, self.nxt = hb_at, refreshed, waited, nxt
        self.proc = spawn() if role else None
        self.role = role
        self.calls = []
        for n in ("statusline.sh", "run-pane.sh"):
            put(os.path.join(self.code, n), "exit 0\n", T)
        put(os.path.join(self.code, "watch.sh"), "INTERVAL=60; STALL=1200; ONCE=0\n", T)
        put(self.led, "- `segment` | id=B | 상태=실행중 | 워크트리=%s | prev=x\n" % self.wt, T)
        put(os.path.join(self.base, "docs", RID + ".plan.md"), "계획\n", T)
        put(self.idx, RID + "\n", T)
        put(self.borrow, "{}\n", T)
        put(os.path.join(observer.state_root(), "session-title-now", "s"), "제목\n", T)
        put(os.path.join(observer.state_root(), "pace", "busy", "m1"),
            "%d\nx\n%s\n" % (self.pid("busy"), RID), T)
        put(os.path.join(self.wt, ".git"), "gitdir: %s\n" % self.gd, T)
        put(os.path.join(self.gd, "HEAD"), "ref: refs/heads/b\n", T)
        put(os.path.join(self.gd, "commondir"), "../..\n", T)
        put(os.path.join(self.base, "git", "refs", "heads", "b"), "a" * 40 + "\n", T)
        put(os.path.join(self.base, "git", "packed-refs"), "b" * 40 + " refs/heads/p\n", T)
        self.f("ledger-path", self.led + "\n")
        self.f("shift.live", "%d\nx\n%d\n" % (self.pid("shift1"), self.pid("shift3")))
        self.f("A.pid", "%d\n" % self.pid("pid"))
        self.f("A.sup", "%d\n" % self.pid("sup"))
        for n in ("apply/X", "clause-exec/C"):
            self.f(n + ".sup", "%d\n" % self.pid(n + ".sup"))
            self.f(n + ".sup.self", "%d\n" % self.pid(n + ".sup.self"))
        self.f("watch.stall", stall % self.pid("stall") if "%" in stall else stall)
        self.f("watch.relay-seen", "1\tsr\t%d\n" % seen)
        for n in ("A.kind", "A.attempt", "A.start", "A.launch", "apply/X.launch", "ci-layer",
                  "routing-guard", "fixed-graph", "checks.observed", "started-at", "ends-on-done",
                  "shift-alive", "halt/A#1.md", "halt/shift/3.md", "log/A#1.json",
                  "log/shift-3.json"):
            self.f(n, n + "\n")
        self.f("big.txt", "x" * 9000)
        self.quiet(T)
        for kind, name, extra in (("sl", "statusline.sh", "transcript="),
                                  ("pane", "run-pane.sh", "index=" + self.idx)):
            put(observer.obs_path(kind, "s.reg"), "script=%s\nsid=s\n%s\ncwd=/\nenv.XDG_STATE_HOME=%s\n"
                % (os.path.join(self.code, name), extra, self.base), T)
        self.d = observer.Daemon()
        self.d.start_facts = self.start

    def pid(self, role):
        return self.proc.pid if self.role == role else os.getpid()

    def f(self, rel, text, t=T):
        put(os.path.join(self.rd, rel), text, t)

    def path(self, rel):
        return os.path.join(self.rd, rel)

    def quiet(self, t):
        """What a watcher, a poller, a waiting relay and a drawing session
        rewrite on their own while nothing happens."""
        self.f("watch.heartbeat", "패스 %d · 원장크기=1 · 마지막성장=%d\n" % (t, self.grew), self.hb_at or t)
        self.f("relay.live", "%d\nx\nrefreshed=%d\nstarted=1\nstages=A\nci=B\nreset=A:%d,교대#3:%d\n"
               "defer=%d\nresume=%d\n" % (self.pid("relay"), self.refreshed or t, self.reset, FAR,
                                          self.defer, self.resume), t)
        self.f("W.waiting", "계통=x\n갱신=%d\n보유자=%d\n" % (self.waited or t, self.pid("holder")), t)
        for n in observer.SESSION_SKIP:
            self.f(n, "%s %d\n" % (n, t), t)
        for n in ("watch", "checks"):
            self.f(n + ".pid", "%d" % self.pid(n), t)
        self.f("poll.log", "%d\n" % t, t)
        for n in ("watch.stall", "checks.observed", "started-at"):
            if os.path.exists(self.path(n)):
                os.utime(self.path(n), (t, t))
        for kind in ("sl", "pane"):
            put(observer.obs_path(kind, "s.seen"), "1", t)

    def next_of(self, now):
        return self.nxt(now) if callable(self.nxt) else self.nxt

    def start(self, kind, sid, reg, sig, now, pair=None, rows=None, nxt=None):
        self.calls.append((kind, now, pair is not None))
        nx = self.next_of(now)
        for k, g in [(kind, sig)] + ([("pane", pair[1])] if pair else []):
            text = "%s\ncomputed\t%d\nexpires\t%d\n" % (observer.KINDS[k]["head"], now, now + 60)
            if nx is not None:
                text += "next\t%s\n" % nx
            text += "rid\t%s\ngrew\t%d\nhb\t1\ntext\t가 나\t다\n" % (RID, self.grew)
            put(observer.obs_path(k, sid + ".facts"), text, now)
            self.d.facts[(k, sid)] = {"sig": g, "retry": None, "at": now}

    def step(self, now):
        """One pass; how many computations it started."""
        was = len(self.calls)
        self.d.recompute(now)
        return len(self.calls) - was

    def facts(self, kind="sl"):
        return observer.read_text(observer.obs_path(kind, "s.facts")) or ""

    def key(self, key, kind="sl"):
        return observer.block_value(self.facts(kind), key)

    def renewed(self):
        """Compute at T, renew at P; None, or what went wrong."""
        if self.step(T) != 1:
            return "첫 바퀴의 계산이 %d번" % len(self.calls)
        self.quiet(P)
        if self.step(P) != 0 or self.key("computed") != str(P) or self.key("computed", "pane") != str(P):
            return "P 에서 갱신되지 않았다 — 계산 %d번, computed=%s" % (len(self.calls), self.key("computed"))
        return None

    def after(self, change=None):
        """The computations of the two passes after a change made at P."""
        why = self.renewed()
        if why:
            return why
        if change:
            change(self)
        return self.step(P + 2) + self.step(P + 4)
PY

FX_NAMES=""
facts_case() {
  # facts_case <name> [ENV=...] — run the Python on standard input as one case
  # in the background, with `facts_fx` importable and a state root of its own.
  local n="$1"; shift
  mkdir -p "$FXD/$n"; cat > "$FXD/$n.py"
  env XDG_STATE_HOME="$FXD/$n" FX_ORCH="$ORCH" "$@" python3 "$FXD/$n.py" >"$FXD/$n.out" 2>"$FXD/$n.err" &
  eval "FX_PID_$n=$!"
  FX_NAMES="$FX_NAMES $n"
}

# 19. Every input moved under a renewed block is computed again in two passes.
facts_case moved <<'PY'
from facts_fx import *

W = lambda rel, text: (lambda x: x.f(rel, text, P + 1))
RM = lambda rel: (lambda x: os.unlink(x.path(rel)))


def add(path_of, text):
    def fn(x):
        p = path_of(x)
        put(p, (observer.read_text(p, 1 << 20) or "") + text, P + 1)
    return fn


git = lambda x, *p: os.path.join(x.base, "git", *p)


def detach(x):
    put(os.path.join(x.gd, "HEAD"), "c" * 40 + "\n", P + 1)


cases = [
    ("등록 내용", add(lambda x: observer.obs_path("sl", "s.reg"), "env.CC_SL_TRACE=1\n")),
    ("세션 색인", add(lambda x: x.idx, "run-two\n")),
    ("ledger-path", W("ledger-path", "/none\n")),
    ("원장", add(lambda x: x.led, "- `stage-wait` | x\n")),
    ("계획 파일", add(lambda x: os.path.join(x.base, "docs", RID + ".plan.md"), "x\n")),
    ("done 이 생김", W("done", "끝\n")),
    ("shift.live 내용", W("shift.live", "1\ny\n1\n")),
    ("ends-on-done 이 사라짐", RM("ends-on-done")),
    ("*.pid 내용", W("A.pid", "1\n")),
    ("*.pid 의 시각만", lambda x: os.utime(x.path("A.pid"), (P + 1, P + 1))),
    ("새 *.pid", W("Z.pid", "1\n")),
    ("watch.pid 내용", W("watch.pid", "1")),
    ("watch.pid 가 사라짐", RM("watch.pid")),
    ("checks.pid 내용", W("checks.pid", "1")),
    ("checks.pid 가 사라짐", RM("checks.pid")),
    ("*.waiting 내용", lambda x: x.f("W.waiting", "계통=y\n갱신=%d\n보유자=%d\n" % (P, os.getpid()), P + 1)),
    ("*.waiting 이 사라짐", RM("W.waiting")),
    ("shift-alive", W("shift-alive", "y\n")),
    ("새 중단 기록", W("halt/B#1.md", "x\n")),
    ("중단 기록의 내용", W("halt/A#1.md", "y\n")),
    ("새 교대 중단 기록", W("halt/shift/4.md", "x\n")),
    ("계정 차용 기록", add(lambda x: x.borrow, " ")),
    ("세션 제목", add(lambda x: os.path.join(observer.state_root(), "session-title-now", "s"), "x")),
    ("하트비트의 마지막 성장", lambda x: x.f("watch.heartbeat", "마지막성장=%d\n" % P, P)),
    ("하트비트가 사라짐", RM("watch.heartbeat")),
    ("relay.live 내용", lambda x: x.f("relay.live", observer.read_text(x.path("relay.live")) + "handback=1\n", P)),
    ("relay.live 가 사라짐", RM("relay.live")),
    ("watch.relay-seen 내용", W("watch.relay-seen", "1\tst:A\t%d\n" % FAR)),
    ("새 *.sup", W("Z.sup", "1\n")),
    ("새 apply/*.launch", W("apply/Z.launch", "x\n")),
    ("*.launch 의 시각만", lambda x: os.utime(x.path("A.launch"), (P + 1, P + 1))),
    ("새 *.pid.settling", W("A.pid.settling.7", "x\n")),
    ("새 clause-exec 파일", W("clause-exec/D.sup", "1\n")),
    ("*.kind", W("A.kind", "y\n")),
    ("*.attempt", W("A.attempt", "y\n")),
    ("스테이지의 .start", W("A.start", "y\n")),
    ("ci-layer", W("ci-layer", "y\n")),
    ("routing-guard", W("routing-guard", "y\n")),
    ("fixed-graph", W("fixed-graph", "y\n")),
    ("checks.observed", W("checks.observed", "y\n")),
    ("started-at 내용", W("started-at", "y\n")),
    ("watch.stall 값", W("watch.stall", "800\n%d\nx\n" % os.getpid())),
    ("새 페이스 표지", lambda x: put(os.path.join(observer.state_root(), "pace", "busy", "m2"),
                                 "1\nx\n%s\n" % RID, P + 1)),
    ("한도 재설정을 기다리는 스테이지의 스트림 로그", add(lambda x: x.path("log/A#1.json"), "x")),
    ("한도 재설정을 기다리는 교대의 스트림 로그", add(lambda x: x.path("log/shift-3.json"), "x")),
    ("CI 세그먼트의 브랜치 끝", lambda x: put(git(x, "refs", "heads", "b"), "d" * 40 + "\n", P + 1)),
    ("CI 세그먼트의 분리된 HEAD", detach),
    ("목록에 없던 새 파일", W("something-new", "x\n")),
    ("4KiB 를 넘는 파일의 크기", W("big.txt", "x" * 9001)),
]
for label, fn in cases:
    check("19 %s 이(가) 바뀌면 두 바퀴 안에 다시 계산한다" % label, Fx().after(fn), 1)

# A branch that is only in packed-refs.
x = Fx()
os.unlink(git(x, "refs", "heads", "b"))
put(git(x, "packed-refs"), "b" * 40 + " refs/heads/b\n", T)
check("19 packed-refs 의 브랜치 끝이 바뀌면 다시 계산한다",
      x.after(lambda x: put(git(x, "packed-refs"), "e" * 40 + " refs/heads/b\n", P + 1)), 1)

for role, label in (("relay", "릴레이 주인"), ("sup", "감독자"), ("pid", "스테이지"),
                    ("apply/X.sup", "적용 감독자"), ("apply/X.sup.self", "적용 감독자 자신"),
                    ("clause-exec/C.sup", "종료 절 감독자"),
                    ("clause-exec/C.sup.self", "종료 절 감독자 자신"),
                    ("shift1", "교대"), ("shift3", "교대의 자식"), ("holder", "대기의 보유자"),
                    ("stall", "멈춤 한도를 쓴 감시"), ("watch", "감시 루프"),
                    ("checks", "폴러"), ("busy", "페이스 표지의 보유자")):
    check("19 %s 프로세스가 죽으면 두 바퀴 안에 다시 계산한다" % label,
          Fx(role=role).after(lambda x: kill(x.proc)), 1)

# Nothing is written here: the clock alone passes the age between P+2 and P+4.
for label, kw in (
        ("하트비트가 120초를 넘게 묵으면", {"hb_at": P + 3 - 120}),
        ("릴레이의 refreshed 가 300초 묵으면", {"refreshed": P + 4 - 300}),
        ("한도 재설정+60 에서 120초가 지나면", {"reset": P + 3 - 180}),
        ("이월 시각에서 120초가 지나면", {"defer": P + 3 - 120}),
        ("계정 이전 재개에서 120초가 지나면", {"resume": P + 3 - 120}),
        ("감시가 처음 본 깨움 키가 120초 묵으면", {"seen": P + 3 - 120}),
        ("대기 표지의 갱신이 감시가 쓰는 멈춤 한도에 닿으면", {"waited": P + 4 - 900}),
        ("감시의 값이 없으면 대기 표지는 선언된 멈춤 한도에서",
         {"waited": P + 4 - 1200, "stall": "0\n1\nx\n"})):
    x = Fx(**kw)
    why = x.renewed()
    check("19 %s 바로 그 바퀴에 다시 계산한다" % label,
          why or (x.step(P + 2), x.step(P + 4)), (0, 1))
PY

# 20. What is not a change is not computed again.
facts_case still <<'PY'
from facts_fx import *

SAME = ("ledger-path", "shift.live", "A.sup", "A.kind", "watch.stall", "checks.observed",
        "started-at", "halt/A#1.md", "ci-layer")


def same(x):
    for n in SAME:
        x.f(n, observer.read_text(x.path(n)), P + 1)


def reg(x):
    p = observer.obs_path("sl", "s.reg")
    put(p, observer.read_text(p), P + 1)


def skipped(x):
    for n in observer.SESSION_SKIP + ("other.log", "apply/x.log"):
        x.f(n, "새 내용\n", P + 1)


def temp(x):
    x.f(".A.pid.tmp", "x", P + 1)
    x.f("relay.live.tmp.77", "x", P + 1)
    os.mkfifo(x.path("a.fifo"))


for label, fn in (
        ("아무 일도 없으면", None),
        ("감시와 폴러와 릴레이가 스스로 다시 쓰기만 하면", lambda x: x.quiet(P + 1)),
        ("작은 파일을 같은 내용으로 다시 쓰면", same),
        ("같은 내용의 등록을 다시 쓰면", reg),
        ("제외한 파일만 바뀌면", skipped),
        ("임시 파일과 FIFO 가 생기면", temp),
        ("다른 런의 페이스 표지가 생기면",
         lambda x: put(os.path.join(observer.state_root(), "pace", "busy", "o"), "1\nx\nother\n", P)),
        (".seen 만 다시 쓰면", lambda x: put(observer.obs_path("sl", "s.seen"), "1", P + 1))):
    check("20 %s 다시 계산하지 않는다" % label, Fx().after(fn), 0)
PY

# 21. A renewal: its bytes, its limits, and what cannot be renewed.
facts_case renew <<'PY'
from facts_fx import *

x = Fx(hb_at=P - 7)
x.step(T)
before = {k: x.facts(k).split("\n") for k in ("sl", "pane")}
x.quiet(P)
hb = x.path("watch.heartbeat")
hb0 = (open(hb, "rb").read(), os.stat(hb).st_mtime_ns)
n = x.step(P)
for k in ("sl", "pane"):
    want = list(before[k])
    for i, ln in enumerate(want):
        key = ln.split("\t")[0]
        if key in ("computed", "expires", "hb"):
            want[i] = "%s\t%d" % (key, {"computed": P, "expires": P + 60, "hb": P - 7}[key])
    check("21 갱신은 computed·expires·hb 만 바꾸고 다른 줄은 그대로 둔다 (%s)" % k,
          x.facts(k).split("\n"), want)
    check("21 갱신 뒤 임시 파일이 남지 않는다 (%s)" % k,
          sorted(os.listdir(observer.obs_path(k))), ["s.facts", "s.reg", "s.seen"])
check("21 갱신은 watch.heartbeat 의 내용도 시각도 바꾸지 않는다",
      (open(hb, "rb").read(), os.stat(hb).st_mtime_ns), hb0)
check("21 갱신은 계산을 시작하지 않는다", n, 0)

# The expiry a renewal writes stops where the heartbeat it carries turns stale.
for age, want in ((75, P + 46), (120, P + 1), (200, P + 60)):
    x = Fx(hb_at=P - age)
    x.step(T); x.quiet(P)
    check("21 하트비트가 %d초 묵었을 때 갱신한 만료" % age,
          (x.step(P), x.key("expires"), x.key("expires", "pane"), x.key("hb")),
          (0, str(want), str(want), str(P - age)))
x = Fx(hb_at=P - 75)
x.step(T); x.quiet(P); x.step(P)
x.hb_at = P + 40
x.quiet(P + 40)
check("21 하트비트에 걸린 만료는 새 하트비트가 오면 계산 없이 옮겨진다",
      (x.step(P + 46), x.key("hb"), x.key("expires")), (0, str(P + 40), str(P + 106)))

# The expiry a renewal writes stops at `next`, and the pass past it computes.
x = Fx(nxt=lambda now: P + 30 if now < P + 30 else FAR)
x.step(T); x.quiet(P); x.step(P)
check("21 갱신한 만료는 next 를 넘지 않는다", x.key("expires"), str(P + 30))
check("21 next 1초 앞에서는 다시 계산하지 않고 그 순간의 바퀴는 다시 계산한다",
      (x.step(P + 29), x.step(P + 30), x.step(P + 32)), (0, 1, 0))
x = Fx(nxt=lambda now: T + 10 if now < T + 10 else FAR)
x.step(T)
check("21 만료 전이라도 next 를 지난 바퀴는 다시 계산한다", (x.step(T + 9), x.step(T + 10)), (0, 1))

for label, nxt in (("없으면", None), ("숫자가 아니면", "soon"), ("두 번 있으면", "%d\nnext\t%d" % (FAR, FAR))):
    x = Fx(nxt=nxt)
    x.step(T)
    check("21 next 가 %s 만료 때 다시 계산한다" % label, (x.step(T + 50), x.step(P)), (0, 1))

for label, fn in (
        ("사라졌으면", lambda p: os.unlink(p)),
        ("머리 줄이 다르면", lambda p: put(p, "x\n" + observer.read_text(p), T + 1)),
        ("hb 줄이 없으면", lambda p: put(p, observer.read_text(p).replace("hb\t1\n", ""), T + 1))):
    x = Fx()
    x.step(T)
    fn(observer.obs_path("pane", "s.facts"))
    x.quiet(P)
    check("21 갱신할 블록이 %s 다시 계산한다" % label, x.step(P), 1)

x = Fx()
x.step(T)
x.d = observer.Daemon()
x.d.start_facts = x.start
check("21 새로 뜬 관측기는 첫 바퀴에 한 번 다시 계산한다", (x.step(T + 2), x.step(T + 4)), (1, 0))

# With every slot held, what only needs a renewal still gets one.
x = Fx()
x.step(T)
x.quiet(P)
x.d.children = [{"key": ("sl", "other")}] * observer.CHILD_LIMIT
x.d.recompute(P, waiting=1)
check("21 슬롯이 없어도 갱신은 한다", (len(x.calls), x.key("computed")), (1, str(P)))
os.unlink(x.path("A.kind"))
x.d.recompute(P + 2, waiting=1)
x.d.recompute(P + 4)
check("21 슬롯이 없으면 다시 계산은 시작하지 않는다", len(x.calls), 1)
PY

# 22. How often a session is computed while its run is at rest, and while its
# relay writes a wait row every ten minutes.
facts_case rate <<'PY'
from facts_fx import *


def grown(x):
    """The next instant the status line gives for a growth alone."""
    def nx(now):
        return min([t for t in (x.grew + 180, x.grew + 3600) if t > now] or [FAR])
    return nx


x = Fx()
at = [t for t in range(T, T + 302, 2) if not x.quiet(t) and x.step(t)]
check("22 변화가 없어도 300초에 다시 계산하고 그 전에는 하지 않는다", at, [T, T + 300])

x = Fx()
x.nxt = grown(x)
at = []
for t in range(T, T + 1200, 2):
    if (t - T) % 10 == 0:
        x.quiet(t)
    if x.step(t):
        at.append(t)
check("22 쉬는 런은 20분 동안 300초에 한 번 이하로 다시 계산한다",
      (len(at) <= 4, min(b - a for a, b in zip(at, at[1:])) >= 300), (True, True))
check("22 쉬는 런의 계산 하나가 두 블록을 함께 낸다", {c[2] for c in x.calls}, {True})

# A heartbeat every 90 seconds: no pass leaves a valid block whose `hb` would
# draw the living watcher as gone. At the default period a renewal comes ahead
# of the expiry, so it meets a heartbeat old enough for its age to matter.
x = Fx()
x.d.period = observer.DEFAULT_PERIOD
x.nxt = grown(x)
at, gone = [], []
for t in range(T, T + 1200, 2):
    if (t - T) % 10 == 0:
        x.hb_at = t - (t - T) % 90
        x.quiet(t)
    if x.step(t):
        at.append(t)
    elif x.key("hb") != "1" and t < int(x.key("expires")) \
            and t - int(x.key("hb")) > observer.HEARTBEAT_STALE_S:   # "1" is the stand-in's
        gone.append(t - T)
check("22 하트비트를 90초마다 쓰는 쉬는 런의 갱신된 블록은 워처를 사라진 것으로 그리지 않는다",
      (gone, len(at) <= 4), ([], True))

# A row at every ten minutes; the watcher sees the growth on its next pass.
x = Fx(grew=T - 30)
x.nxt = grown(x)
at, row = [], 0
for t in range(T, T + 3000, 2):
    if t > T and (t - T) % 600 == 0:
        with open(x.led, "a") as f:
            f.write("- `stage-wait` | x\n")
        os.utime(x.led, (t, t))
        row = t
    if row and t == row + 40:
        x.grew = row
    if (t - T) % 10 == 0:
        x.quiet(t)
    if x.step(t):
        at.append(t)
per = [sum(1 for a in at if T + w <= a < T + w + 600) for w in range(600, 3000, 600)]
if max(per) <= 4:
    ok("22 600초마다 stage-wait 행을 쓰는 런은 600초에 네 번 이하로 다시 계산한다 (%s)" % per)
else:
    bad("22 600초마다 stage-wait 행을 쓰는 런은 600초에 네 번 이하로 다시 계산한다", per)
PY

# 23. The mark a drawing session leaves, and the registration it keeps.
facts_case seen <<'PY'
from facts_fx import *


def left(kind="sl"):
    return sorted(os.listdir(observer.obs_path(kind)))


def passes(x, a, b):
    """Passes from `a` to `b`, as far apart as still counts as running on."""
    for t in range(a, b + 1, 30):
        x.step(t)


ALL = ["s.facts", "s.reg", "s.seen"]
x = Fx()
passes(x, T, T + 600)
check("23 .seen 이 600초 묵기까지는 등록이 남는다", left(), ALL)
x.step(T + 601)
check("23 600초를 넘게 묵으면 세 파일을 모두 지운다", (left(), left("pane")), ([], []))
check("23 내린 세션의 기록도 잊는다", (x.d.facts, x.d.facts_started), ({}, {}))

# The machine slept: no pass ran, and no session could draw.
x = Fx()
x.step(T)
x.step(T + 9000)
check("23 패스가 600초 넘게 비었다 이어져도 등록이 남는다", (left(), left("pane")), (ALL, ALL))
passes(x, T + 9000, T + 9600)
check("23 이어진 뒤 600초까지는 그리지 않아도 남는다", (left(), left("pane")), (ALL, ALL))
x.step(T + 9601)
check("23 이어진 뒤에도 그리지 않으면 600초를 넘겨 내린다", (left(), left("pane")), ([], []))

# The clock ran ahead and was set back: the age is counted from the new time.
x = Fx()
x.step(T)
x.step(T + 9000)
passes(x, T + 10, T + 610)
check("23 시계가 뒤로 가면 그 시각부터 600초까지 남는다", (left(), left("pane")), (ALL, ALL))
x.step(T + 611)
check("23 시계가 뒤로 간 뒤에도 600초를 넘기면 내린다", (left(), left("pane")), ([], []))

# The observer that slept was replaced before its first pass.
for label, last, want in (("오래 비었으면 등록을 남긴다", T, ALL),
                          ("31초 비었으면 등록을 남긴다", T + 8969, ALL),
                          ("30초 전이면 묵은 등록을 내린다", T + 8970, []),
                          ("없으면 묵은 등록을 내린다", None, [])):
    x = Fx()
    x.d = observer.Daemon(last)
    x.d.start_facts = x.start
    x.step(T + 9000)
    check("23 새 관측기는 앞 관측기의 하트비트가 %s" % label, left(), want)

x = Fx()
for t in range(T, T + 3000, 30):
    for k in ("sl", "pane"):
        put(observer.obs_path(k, "s.seen"), "1", t)
    x.step(t)
check("23 그리는 동안에는 50분이 지나도 등록이 남는다", (left(), left("pane")), (ALL, ALL))

x = Fx()
for k in ("sl", "pane"):
    os.unlink(observer.obs_path(k, "s.seen"))
passes(x, T, T + 660)
check("23 .seen 이 없는 등록은 내리지 않는다", left(), ["s.facts", "s.reg"])

os.environ["XDG_STATE_HOME"] = os.path.join(ROOT, "reg")
put(os.path.join(observer.session_dir(), "s"), "run-fx\n", T)
observer.make_dir(observer.obs_dir())
order = []
real = observer.write_atomic
observer.write_atomic = lambda p, *a: (order.append(os.path.basename(p)), real(p, *a))
observer.register({"sl_session": "s", "sl_script": os.path.join(os.environ["FX_ORCH"], "statusline.sh")})
check("23 등록은 .seen 을 먼저 쓰고 .reg 를 쓴다", order, ["s.seen", "s.reg"])
check("23 등록이 쓴 .seen 은 한 글자다", observer.read_text(observer.obs_path("sl", "s.seen")), "1")
PY

# 24. One computation for a session's two screens. The scripts here write down
# how they were called; the pane runs the status line itself when it is handed
# no rows, as the real one does.
facts_case join <<'PY'
from facts_fx import *

SL = r'''d=${0%/*}
if [ "${CC_SL_PANE_FIELDS:-}" = 1 ]; then echo child >> "$d/calls"; exit 0; fi
echo "sl${CC_SL_PANE_ROWS_OUT:++rows}${CC_FACTS_NEXT:++next}" >> "$d/calls"
[ ! -e "$d/fail" ] || exit 1
if [ -e "$d/dormant" ]; then printf 'cc-sl-facts 1\ndormant\t1\n'; exit 0; fi
printf 'cc-sl-facts 1\nexpires\t4000000060\nnext\t4000000030\nrid\trun-fx\n'
if [ -n "${CC_SL_PANE_ROWS_OUT:-}" ] && [ ! -e "$d/old" ]; then printf 'a\nb\nc' > "$CC_SL_PANE_ROWS_OUT"; fi
'''
PANE = r'''d=${0%/*}
if [ -r "${CC_PANE_SL_ROWS:-/none}" ]; then echo "pane+rows${CC_FACTS_NEXT:++next}" >> "$d/calls"
else echo "pane${CC_FACTS_NEXT:++next}" >> "$d/calls"; CC_SL_PANE_FIELDS=1 bash "$d/statusline.sh"; fi
printf 'cc-pane-facts 1\nexpires\t4000000060\nnext\t4000000060\nrid\trun-fx\n'
'''


def make(*flags):
    x = Fx()
    del x.d.start_facts
    install(x.code)
    for f in flags:
        put(os.path.join(x.code, f), "", T)
    return x


def install(code):
    put(os.path.join(code, "statusline.sh"), SL, T)
    put(os.path.join(code, "run-pane.sh"), PANE, T)


def drive(x, now=T):
    """One pass and every child it leads to."""
    x.d.recompute(now)
    while x.d.children:
        x.d.reap_children()
        time.sleep(0.02)


def calls(code):
    return (observer.read_text(os.path.join(code, "calls")) or "").split()


def edit(kind, old, new):
    p = observer.obs_path(kind, "s.reg")
    put(p, observer.read_text(p).replace(old, new), T)


def rows():
    return [n for n in os.listdir(observer.obs_dir()) if ".rows." in n]


x = make()
drive(x)
check("24 세 조건이 맞으면 상태줄을 한 번만 부르고 패널이 그 줄을 받는다",
      calls(x.code), ["sl+rows+next", "pane+rows+next"])
check("24 패널 블록의 next 와 만료는 상태줄이 정한다",
      (x.key("next", "pane"), x.key("expires", "pane")), ("4000000030", "4000000030"))
check("24 줄을 넘긴 파일은 지워진다", rows(), [])
check("24 두 블록이 같은 시각의 계산으로 남는다",
      [x.d.facts[(k, "s")]["at"] for k in ("sl", "pane")], [T, T])
x.f("A.kind", "새\n", T + 1)
drive(x, T + 2)
check("24 입력이 바뀌면 둘을 다시 함께 계산한다", calls(x.code)[2:], ["sl+rows+next", "pane+rows+next"])

x = make()
os.unlink(observer.obs_path("sl", "s.reg"))
drive(x)
check("24 패널만 등록되어 있으면 따로 계산한다", calls(x.code), ["pane+next", "child"])

x = make()
g2 = os.path.join(x.rd, "plugin.g2", "cc-cmds", "orchestrator")
install(g2)
edit("pane", x.code, g2)
drive(x)
check("24 두 스크립트의 디렉터리가 다르면 따로 계산한다",
      (calls(x.code), calls(g2)), (["sl+next"], ["pane+next", "child"]))

x = make()
edit("pane", "cwd=/\n", "cwd=/\nenv.CC_CMDS_AUTOPILOT_TZ=UTC\n")
drive(x)
check("24 함께 가진 입력 키의 값이 다르면 따로 계산한다", sorted(calls(x.code)), ["child", "pane+next", "sl+next"])

x = make("old")
drive(x)
check("24 줄을 쓰지 않는 옛 상태줄이면 패널이 스스로 부른다",
      calls(x.code), ["sl+rows+next", "pane+next", "child"])
check("24 그때도 패널 블록이 저장된다", x.key("next", "pane"), "4000000030")

x = make("dormant")
drive(x)
check("24 상태줄이 dormant 이면 그 등록만 내리고 패널은 따로 계산한다",
      (calls(x.code), os.path.exists(observer.obs_path("sl", "s.reg")),
       os.path.exists(observer.obs_path("pane", "s.facts"))),
      (["sl+rows+next", "pane+next", "child"], False, True))

x = make("fail")
now = int(time.time())
x.quiet(now)
drive(x, now)
drive(x, now + 2)
check("24 상태줄이 실패하면 두 종류 모두 재시도를 기다린다",
      (calls(x.code), [x.d.facts[(k, "s")]["retry"] is not None for k in ("sl", "pane")]),
      (["sl+rows+next"], [True, True]))
check("24 실패한 뒤에도 줄 파일이 남지 않는다", rows(), [])
drive(x, now + 60)
check("24 재시도 시각이 지나면 다시 부른다", calls(x.code), ["sl+rows+next"] * 2)
PY

# 25-27 run the real scripts. The clock they read is the `date` stub's file, so
# they need a `/bin/bash` that has no clock of its own.
cat > "$FXD/facts_real.py" <<'PY'
from facts_fx import *

NOW = int(time.time())
ORCH = os.environ["FX_ORCH"]
STUB = os.path.join(ROOT, "bin")
SCRIPT = {"sl": os.path.join(ORCH, "statusline.sh"), "pane": os.path.join(ORCH, "run-pane.sh")}
put(os.path.join(STUB, "date"), '#!/bin/sh\nif [ "$*" = "-u +%s" ]; then cat "${0%/*}/now"; '
    'else exec /bin/date "$@"; fi\n', NOW)
put(os.path.join(STUB, "python3"), "#!/bin/sh\nexit 0\n", NOW)
for n in ("date", "python3"):
    os.chmod(os.path.join(STUB, n), 0o755)
observer.CHILD_PATH = STUB + ":" + observer.CHILD_PATH
os.environ["HOME"] = ROOT
os.environ.pop("CLAUDE_CONFIG_DIR", None)


def clock(t):
    put(os.path.join(STUB, "now"), "%d\n" % t, NOW)


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


class Real:
    """A run of the real scripts' own shape under one session."""

    def __init__(self, sid, state="실행중", grew=NOW - 5, kinds=("sl", "pane")):
        self.sid, self.grew = sid, grew
        self.rid = "run-" + sid
        self.rd = os.path.join(observer.run_root(), self.rid)
        self.led = os.path.join(self.rd, "ledger.md")
        put(self.led, "- `segment` | id=S1 | 상태=%s | 워크트리=/none | prev=x\n" % state, grew)
        self.f("ledger-path", self.led + "\n", grew)
        put(os.path.join(observer.session_dir(), sid), self.rid + "\n", NOW)
        self.relay = None
        self.beat(NOW)
        self.register(kinds)

    def f(self, rel, text, t):
        put(os.path.join(self.rd, rel), text, t)

    def register(self, kinds=("sl", "pane")):
        opts = {}
        if "sl" in kinds:
            opts.update(sl_session=self.sid, sl_script=SCRIPT["sl"], sl_transcript="/dev/null")
        if "pane" in kinds:
            opts.update(pane_session=self.sid, pane_script=SCRIPT["pane"],
                        pane_index=os.path.join(observer.session_dir(), self.sid))
        observer.make_dir(observer.obs_dir())
        observer.register(opts)

    def beat(self, t):
        self.f("watch.heartbeat", "픽스처 원장 %d초 전 갱신 · 스테이지 0개 · 대기 승인 0건 · 비종단 세그먼트 1개 · "
               "생존=- · 원장크기=1 · 마지막성장=%d\n" % (t - self.grew, self.grew), t)
        if self.relay:
            self.f("relay.live", "%d\n%s\nrefreshed=%d\nstarted=1\nstages=-\n%s\n"
                   % (os.getpid(), observer.fingerprint(os.getpid()), t, self.relay), t)

    def seen(self, t):
        for k in ("sl", "pane"):
            p = observer.obs_path(k, self.sid + ".seen")
            if os.path.exists(p):
                os.utime(p, (t, t))

    def key(self, key, kind="sl"):
        return observer.block_value(
            observer.read_text(observer.obs_path(kind, self.sid + ".facts")) or "", key)

    def draw(self, kind, off=False):
        env = dict(os.environ, PATH=STUB + ":" + os.environ["PATH"])
        env.pop("CC_CMDS_OBSERVER", None)
        if off:
            env["CC_CMDS_OBSERVER"] = "off"
        argv = ["/bin/bash", SCRIPT[kind]] + ([self.sid] if kind == "pane" else [])
        data = '{"session_id":"%s","transcript_path":"/dev/null"}' % self.sid if kind == "sl" else ""
        return subprocess.run(argv, input=data.encode(), env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, cwd="/").stdout


def compute(d, now, want=None):
    """Passes at one clock until nothing is left to compute; the sessions done."""
    clock(now)
    end = time.monotonic() + 90
    while time.monotonic() < end:
        d.recompute(now)
        if not d.children:
            return True
        d.reap_children()
        time.sleep(0.05)
    return False


def watched(d):
    """Record what `d` would start instead of starting it."""
    started = []
    d.start_facts = lambda kind, sid, *a, **k: started.append(sid)
    return started
PY
REAL_ON=0
if [ "$(/bin/bash -c 'printf %s "${BASH_VERSINFO[0]}"' 2>/dev/null)" = 3 ]; then REAL_ON=1; fi
if [ "$REAL_ON" = 1 ]; then

# 25. A renewed block draws what the scripts draw on their own, for a run in
# flight, one that ended and one nobody moved for hours; and an ended session
# that was dropped comes back when it is drawn again.
facts_case drawn <<'PY'
from facts_real import *

runs = [("진행 중 런", Real("live")), ("오래 쉰 런", Real("idle", grew=NOW - 9000)),
        ("끝난 런", Real("ended", state="머지됨", grew=NOW - 9000))]
runs[2][1].f("done", "종단\n", NOW - 9000)
d = observer.Daemon()
check("25 처음부터 끝난 런의 세션도 등록되고 블록을 받는다",
      (compute(d, NOW), [r.key("rid", k) for _, r in runs for k in ("sl", "pane")]),
      (True, [r.rid for _, r in runs for _ in ("sl", "pane")]))
later = NOW + 60
for _, r in runs:
    r.beat(later)
    r.seen(later)
clock(later)
d.recompute(later)
check("25 60초 뒤의 바퀴는 여섯 블록을 모두 갱신하고 아무것도 계산하지 않는다",
      (len(d.children), {r.key("computed", k) for _, r in runs for k in ("sl", "pane")}), (0, {str(later)}))
put(observer.obs_path("observer.pid"), "%d\n" % os.getpid(), NOW)
put(observer.obs_path("heartbeat"), "%d\n" % later, NOW)
clock(later + 5)


def drawn(label, r):
    for k in ("sl", "pane"):
        seen = observer.obs_path(k, r.sid + ".seen")
        os.unlink(seen)
        fast = r.draw(k)
        hit = os.path.exists(seen)
        check("25 %s — 갱신한 블록으로 그린 화면이 직접 그린 것과 같다 (%s)" % (label, k),
              (hit, len(fast) > 0, fast.decode()), (True, True, r.draw(k, off=True).decode()))


for label, r in runs:
    drawn(label, r)

r = runs[2][1]
gone = later + 700
r.seen(later)
for _, o in runs[:2]:
    o.seen(gone)
for t in range(later, gone, 30):
    d.registrations(t)
compute(d, gone)
check("25 그리지 않은 끝난 세션은 내려간다",
      [os.path.exists(observer.obs_path(k, r.sid + e)) for k in ("sl", "pane")
       for e in (".reg", ".facts", ".seen")], [False] * 6)
r.register()
r.seen(gone)
compute(d, gone)
d.recompute(gone + 2)
check("25 다시 그려 등록된 끝난 세션은 다음 바퀴에도 남는다",
      [os.path.exists(observer.obs_path(k, r.sid + ".reg")) for k in ("sl", "pane")], [True, True])
clock(gone + 3)
drawn("다시 등록된 끝난 런", r)
PY

# 26. Every kind of instant the status line puts in `next`: the pass a second
# before it starts nothing for that session, and the pass at it computes.
facts_case instants <<'PY'
from facts_real import *

runs = []


def add(label, want, **kw):
    r = Real("n%d" % len(runs), kinds=("sl",), **kw)
    runs.append((label, r, want))
    return r


add("마지막 성장+180", lambda r: r.grew + 180)
add("마지막 성장+3600", lambda r: r.grew + 3600, grew=NOW - 3500)
for rel in ("S1.launch", "apply/S1.launch", "clause-exec/C1.launch", "S1.pid.settling.77"):
    add(rel + "+60", lambda r: NOW + 60).f(rel, "", NOW)
add("한도 재설정+60", lambda r: NOW + 80).relay = "ci=-\nreset=S1:%d\ndefer=-\nresume=-" % (NOW + 20)
add("릴레이의 재개 시각", lambda r: NOW + 70).relay = "ci=-\nreset=-\ndefer=-\nresume=%d" % (NOW + 70)
r = add("원장의 계정 이전 재개", lambda r: NOW + 70)
with open(r.led, "a") as f:
    f.write("- `계정 이전` | 교대=1 | 증거=사용량 | 결과=대기 | 레인=- | 계정=- | 재개 시각=%s | prev=x\n" % iso(NOW + 70))
os.utime(r.led, (r.grew, r.grew))
for label, first, second in (("CI 시계+300", 200, None), ("CI 진전 없음 5400", 5300, None),
                             ("CI 전체 상한 14400", 14300, 1000)):
    r = add(label, lambda r: NOW + 100)
    r.relay = "ci=S1\nreset=-\ndefer=-\nresume=-"
    r.f("checks.observed", "".join("%s\tS1\t7\tabc123\t대기\t0\t%d\t-\t-\n" % (iso(NOW - a), n)
                                   for a, n in ((first, 2), (second, 1)) if a), NOW)
for _, r, _ in runs:
    r.beat(NOW)
d = observer.Daemon()
if not compute(d, NOW):
    bad("26 계산이 끝나지 않았다", len(d.children))
started = watched(d)
for label, r, want in runs:
    nxt = observer.block_epoch(observer.read_text(observer.obs_path("sl", r.sid + ".facts")) or "", "next")
    got = [nxt]
    for t in (want(r) - 1, want(r)):
        r.beat(t)
        r.seen(t)
        del started[:]
        d.recompute(t)
        got.append(r.sid in started)
    check("26 %s — 1초 앞에서는 다시 계산하지 않고 그 순간에 다시 계산한다" % label, got, [want(r), False, True])
PY

# 27. A relay whose CI verdict has stood for 120 seconds stops holding its run
# up. Nothing in the inputs says so; the ceiling brings it to the screen. The
# verdict was first seen long before, so no clock of the CI wait falls between.
facts_case ceiling <<'PY'
from facts_real import *

r = Real("ci", grew=NOW - 9000, kinds=("sl",))
r.relay = "ci=S1\nreset=-\ndefer=-\nresume=-"
r.f("checks.observed", "".join("%s\tS1\t7\tabc123\t통과\t0\t0\t-\t-\n" % iso(NOW - a) for a in (1000, 100)), NOW)
r.beat(NOW)
d = observer.Daemon()
compute(d, NOW)
first = r.key("state")
check("27 판정이 온 지 120초 안에는 릴레이가 런을 도는 중으로 둔다", first, "도는중")
at = []
for t in range(NOW + 10, NOW + 301, 10):
    r.beat(t)
    r.seen(t)
    clock(t)
    d.recompute(t)
    if d.children:
        at.append(t - NOW)
        compute(d, t)
check("27 판정 뒤 120초가 지난 릴레이는 300초 천장의 다시 계산에서 유효하지 않게 나온다",
      (at, r.key("state") not in (None, first)), ([300], True))
PY
fi

# 28. When every registration was dropped the observer ends after its grace.
GD="$WORK/dropped"; mkdir -p "$GD/cc-cmds/run" "$GD/cc-cmds/session" "$GD/cc-cmds/observer/sl"; ROOTS="$ROOTS $GD"
printf '' > "$GD/cc-cmds/session/old"
printf 'printf "cc-sl-facts 1\\nexpires\\t1\\n"\n' > "$TA/orchestrator/statusline.sh"
printf 'script=%s\nsid=old\ntranscript=\ncwd=/\n' "$TA/orchestrator/statusline.sh" > "$GD/cc-cmds/observer/sl/old.reg"
printf 1 > "$GD/cc-cmds/observer/sl/old.seen"; age_back "$GD/cc-cmds/observer/sl/old.seen" 601
env XDG_STATE_HOME="$GD" CC_OBSERVER_GRACE=1 CC_OBSERVER_PERIOD=0.2 python3 "$OA" ensure
GP=$(cat "$GD/cc-cmds/observer/observer.pid" 2>/dev/null | tr -d '[:space:]')
if [ -n "$GP" ] && wait_until gone; then ok "28 그리는 세션이 없어 등록이 모두 내려가면 유예 뒤 끝난다"
else bad "28 등록이 모두 내려간 뒤의 유예 종료" "pid ${GP:-없음}"; fi
check "28 내려간 등록의 파일이 남지 않는다" "$(ls -A "$GD/cc-cmds/observer/sl")" ""

# 29. After a long sleep a draw may find the observer hung before its first pass
# and replace it. The new one is told when the old one last beat, so it keeps
# the registrations. A stopped process stands in for the sleeping machine.
WD="$WORK/woken"; WO="$WD/cc-cmds/observer"; ROOTS="$ROOTS $WD"
mkdir -p "$WD/cc-cmds/run" "$WD/cc-cmds/session" "$WO/sl"
printf '' > "$WD/cc-cmds/session/old"
printf 'script=%s\nsid=old\ntranscript=\ncwd=/\n' "$TA/orchestrator/statusline.sh" > "$WO/sl/old.reg"
printf 1 > "$WO/sl/old.seen"
woken_ensure() { env XDG_STATE_HOME="$WD" CC_OBSERVER_PERIOD=0.2 python3 "$OA" ensure; }
woken_facts() { [ -s "$WO/sl/old.facts" ]; }
woken_ensure; wait_until woken_facts
WP=$(tr -d '[:space:]' < "$WO/observer.pid")
kill -STOP "$WP"; STRAYS="$STRAYS $WP"
rm -f "$WO/sl/old.facts"
age_back "$WO/sl/old.seen" 700; age_back "$WO/heartbeat" 700
woken_ensure
differ "29 잠든 관측기는 교체된다" "$(tr -d '[:space:]' < "$WO/observer.pid")" "$WP"
if wait_until woken_facts && [ -e "$WO/sl/old.reg" ]; then ok "29 교체한 관측기가 잠들기 전의 등록을 남기고 계산한다"
else bad "29 교체한 관측기가 잠들기 전의 등록을 남기고 계산한다" "$(ls -A "$WO/sl" | tr '\n' ' ')"; fi

for n in $FX_NAMES; do
  eval "wait \"\$FX_PID_$n\""; rc=$?
  while IFS=$'\t' read -r verdict label why; do
    case "$verdict" in PASS) ok "$label" ;; *) bad "$label" "$why" ;; esac
  done < "$FXD/$n.out"
  [ "$rc" -eq 0 ] || bad "$n 케이스가 끝까지 돈다" "$(tail -3 "$FXD/$n.err" | tr '\n' '|')"
done
[ "$REAL_ON" = 1 ] || printf 'SKIP: 25-27 실제 화면 스크립트 — /bin/bash 가 3.2 가 아니라 시계를 스텁으로 고정할 수 없다\n'

printf '\ntest-observer: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
