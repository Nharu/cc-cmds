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
d.start_facts = lambda kind, sid, reg, sig: started.append(sid)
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

printf '\ntest-observer: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
