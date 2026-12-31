#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The run dashboard: its read model over fixture runs, its HTTP contract, and
# its lifecycle commands.
#
# THIS SUITE DOES NOT RUN THE GATE, THE DRIVER OR THE WATCHER, and that is
# what keeps it outside the notifier leak predicate in
# `scripts/test-liveness-agreement.sh`. The lifecycle cases that must pass
# through the gate's run-open branch live in `scripts/test-gate.sh`.
#
# EVERY SERVER THIS SUITE STARTS IS STOPPED. The switch is turned back on only
# inside `dash`, with `CI` and the stage-seat markers removed and the state
# home pointed at this suite's scratch directory, and the exit trap stops every
# server any of those state homes recorded.
#
# Usage: bash scripts/test-dashboard.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
DASH="$ORCH/dashboard.py"
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-dashboard.XXXXXX")
XDG_STATE_HOME="$WORK/state"
export XDG_STATE_HOME
mkdir -p "$XDG_STATE_HOME"
# The attention spool every server and query of this suite reads, in place of
# the host's: a waiting run needs a person only while a session its lineage
# names has a live status snapshot here.
SPOOL="$WORK/spool"
mkdir -p "$SPOOL/status"
CC_CMDS_ATTENTION_ROOT="$SPOOL"
export CC_CMDS_ATTENTION_ROOT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

if ! command -v python3 >/dev/null 2>&1; then
  bad "python3" "python3 를 찾지 못했다 — 이 스위트는 한 줄도 돌 수 없다"
  exit 1
fi
if ! command -v curl >/dev/null 2>&1; then
  bad "curl" "curl 을 찾지 못했다 — HTTP 계약을 잴 수 없다"
  exit 1
fi

pyq() { PYTHONDONTWRITEBYTECODE=1 python3 "$@"; }

seat_line() {
  # seat_line <run-dir> <session-id> — one more session in the run's lineage.
  printf '%s\n' "$2" >> "$1/session-lineage"
}
seat_snap() {
  # seat_snap <session-id> [<last_activity_ms>] — the session's status snapshot
  # in the suite's spool; the activity time defaults to now.
  printf '{"schema":1,"session_id":"%s","last_activity_ms":%s}\n' "$1" "${2:-$(date +%s)000}" \
    > "$SPOOL/status/$1.json"
}

dash() {
  # dash <state-home> <port> <verb> [args…] — the switch ON, for this call only.
  local xdg="$1" port="$2"; shift 2
  env -u CI -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID \
    XDG_STATE_HOME="$xdg" CC_CMDS_DASHBOARD=on CC_CMDS_DASHBOARD_PORT="$port" \
    CC_CMDS_DASHBOARD_IDLE="${DASH_IDLE:-600}" PYTHONDONTWRITEBYTECODE=1 \
    python3 "${DASH_PY:-$DASH}" "$@"
}

rec_file() { printf '%s/cc-cmds/dashboard/server' "$1"; }
rec_get() {
  pyq -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$(rec_file "$1")" "$2" 2>/dev/null
}
wait_gone() {
  [ -n "${1:-}" ] || return 0
  wait_pid_gone "$1"
}
http_is() {
  # http_is <port> <path> <code> — the response code of one request is <code>.
  [ "$(get "$1" "$2")" = "$3" ]
}
port_taken() {
  # port_taken <port> — something accepts a connection on that local port.
  pyq -c 'import socket,sys
socket.create_connection(("127.0.0.1",int(sys.argv[1])),timeout=1).close()' "$1" 2>/dev/null
}
# The body of a port holder: listens on <port> while this suite's shell lives.
PORT_HOLDER='import os,socket,sys,time
s=socket.socket(); s.bind(("127.0.0.1",int(sys.argv[1]))); s.listen(8)
while True:
    try:
        os.kill(int(sys.argv[2]), 0)
    except OSError:
        break
    time.sleep(1)'
stop_in() {
  local pid
  pid=$(rec_get "$1" pid)
  [ -n "$pid" ] || return 0
  kill "$pid" 2>/dev/null
  wait_gone "$pid"
}
free_port() {
  pyq -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}
serve_count() {
  # serve_count <state-home> — servers recorded under that state home whose pid
  # is alive and still the process whose start fingerprint the record holds.
  #
  # NOT A HOST-WIDE `pgrep`. Every non-stage run open on this host starts a real
  # server that outlives the run, so a count of every `dashboard.py serve` on
  # the host fails these cases on a machine that uses the feature — on correct
  # code, every time. A replaced server is not in the record, so the case that
  # swaps one asserts separately that the old pid is gone.
  local f pid fp now n=0
  for f in $(find "$1" -path '*/cc-cmds/dashboard/server' 2>/dev/null); do
    pid=$(pyq -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$f" 2>/dev/null)
    fp=$(pyq -c 'import json,sys; print(json.load(open(sys.argv[1]))["fingerprint"])' "$f" 2>/dev/null)
    [ -n "$pid" ] && [ -n "$fp" ] || continue
    kill -0 "$pid" 2>/dev/null || continue
    now=$( { LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null || true; } | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')
    if [ "$now" = "$fp" ]; then n=$((n + 1)); fi
  done
  printf '%s' "$n"
}
suite_serve_pids() {
  # Server processes started from this tree's dashboard.py, one pid per line,
  # sorted — the servers this suite and only this tree can have started.
  { pgrep -f "$DASH serve --fd" 2>/dev/null || true; } | sort
}
cleanup() {
  local f pid
  for f in $(find "$WORK" -path '*/cc-cmds/dashboard/server' 2>/dev/null); do
    pid=$(pyq -c 'import json,sys; print(json.load(open(sys.argv[1]))["pid"])' "$f" 2>/dev/null)
    [ -n "$pid" ] && kill "$pid" 2>/dev/null
  done
  [ -n "${HOLDER_PID:-}" ] && kill "$HOLDER_PID" 2>/dev/null
  # A `preview` server writes no record, so the loop above cannot find it; the
  # suite holds its pid itself.
  [ -n "${PREVIEW_PID:-}" ] && kill "$PREVIEW_PID" 2>/dev/null
  fx_reap
  rm -rf "$WORK"
}
trap cleanup EXIT

get() {
  # get <port> <path> [curl args…] — status code on stdout, body in $WORK/body.
  local port="$1" path="$2"; shift 2
  curl -s --path-as-is -o "$WORK/body" -D "$WORK/head" -w '%{http_code}' --max-time 10 \
    -H 'X-CC-Poll: 1' "$@" "http://127.0.0.1:$port$path"
}
etag_of() { sed -n 's/^[Ee][Tt][Aa][Gg]: *//p' "$WORK/head" | tr -d '\r'; }
jq_body() {
  pyq -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(eval(sys.argv[2]))' "$WORK/body" "$1"
}

# ---------------------------------------------------------------------------
# Fixtures on the main root
# ---------------------------------------------------------------------------
fx_mkrun live-run; fx_ledger_path; fx_segment S1 실행중; fx_stage_live S1; fx_heartbeat 0 5
LIVE_DIR="$FX_RUN_DIR"
fx_mkrun done-run; fx_ledger_path; fx_segment S1 머지됨; fx_done
fx_mkrun dead-run; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 7200
mkdir -p "$XDG_STATE_HOME/cc-cmds/run/noledger"

# T3 — waiting on an approval, grown four days ago, its seat session alive.
fx_mkrun old-pend; fx_ledger_path; fx_segment S1 실행중; fx_approval A1 대기; fx_heartbeat 0 345600
seat_line "$FX_RUN_DIR" sid-old-pend; seat_snap sid-old-pend

# T4 — no sup.log, a size-0 .err, one stage without its cost row.
fx_mkrun t4-run; fx_ledger_path
fx_row 'stage-result' '세그먼트=S1' '스테이지=S1' '종류=implement' '종료 코드=0' '실행 버전=1' '종단 부류=정상 완료'
fx_row 'cost' '누적 usd=1.5' '스테이지 수=1' "관측 시각=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
fx_row 'stage-result' '세그먼트=S2' '스테이지=S2' '종류=review' '종료 코드=1' '실행 버전=2' '종단 부류=외부 종료'
mkdir -p "$FX_RUN_DIR/log"
: > "$FX_RUN_DIR/log/S1#1.err"
fx_age_file "$FX_RUN_DIR/log/S1#1.err" 120

# T2 / T5 — a repository base with `.git`, a golden ledger with its run
# directory, and a reclaimed ledger without one.
BASE="$WORK/repo"
PR="$BASE/docs/pipeline-run"
mkdir -p "$BASE/.git" "$PR"
GOLD="$PR/golden-run.md"
{
  printf '# 파이프라인 런 보고서 — golden-run\n\n'
  printf '산문 줄 하나 — 행이 아니다.\n'
  printf -- '- `run` | 시작=2026-10-01T00:00:00Z | prev=x\n'
  printf -- '- `segment` | id=A1 | id=A1 | 상태=실행중 | 브랜치=`seg/a|1` | prev=x\n'
  printf -- '- `cycle` | 세그먼트=A1 | 사이클=1 | P0=1 | P1=2 | 모드=전체 | prev=x\n'
  printf '\n# 아침 보고서\n\n'
  printf -- '- `segment` | id=A1 | 상태=머지됨 | prev=x\n'
  printf -- '- `종료 절` | id=C1 | 상태=보류 | prev=x\n'
  printf -- '- `종료 절` | id=C1 | 상태=충족 | prev=x\n'
  printf -- '- `segment` | id=B1 | 상태=실행중 | prev=x'
} > "$GOLD"
{
  printf '# 매니페스트 — golden-run\n\n## 실행 계획\n\n```json\n'
  printf '{"steps":[{"id":"A","skill":"implement","summary":"s","depends_on":[]}]}\n'
  printf '```\n\n## 인가\n\n**종료 지점**: 모든 세그먼트 머지\n**비용 천장**: 50 USD\n'
  printf -- '- `종료 절` | id=C1 | 문면=모든 세그먼트가 머지된다 |\n'
  printf -- '- `종료 절` | id=C2 | 문면=리뷰 P0 가 0 이다 |\n'
} > "$PR/golden-run.plan.md"
mkdir -p "$XDG_STATE_HOME/cc-cmds/run/golden-run"
printf '%s\n' "$GOLD" > "$XDG_STATE_HOME/cc-cmds/run/golden-run/ledger-path"

{
  printf '# 파이프라인 런 보고서 — reclaimed-run\n\n'
  printf -- '- `segment` | id=R1 | 상태=머지됨 | prev=x\n'
  printf -- '- `cost` | 누적 usd=2.0 | 관측 시각=2026-09-20T00:00:00Z | prev=x\n'
} > "$PR/reclaimed-run.md"
# The side files carry the H1s they carry on this host. The interview record
# begins with the same three words as a ledger, so a prefix shorter than the
# ledger's own H1 would take it for one.
printf '# 매니페스트 — reclaimed-run\n' > "$PR/reclaimed-run.plan.md"
printf '# 파이프라인 런 인터뷰 기록 — reclaimed-run\n' > "$PR/reclaimed-run.interview.md"
printf '# 킥오프 — reclaimed-run\n' > "$PR/reclaimed-run.kickoff.md"
printf '# 인계 — 런 reclaimed-run 무효화 시점의 상태\n' > "$PR/HANDOFF-reclaimed-run.md"
printf '# 파이프라인 런 인터뷰 기록 — interview-only\n' > "$PR/interview-only.md"

# A base without `.git` — a leaked test repository. Its run is listed through
# its run directory; its orphan ledger is not reclaimed.
NOGIT="$WORK/nogit/docs/pipeline-run"
mkdir -p "$NOGIT"
printf '# 파이프라인 런 보고서 — nogit-run\n\n- `segment` | id=N1 | 상태=머지됨 | prev=x\n' > "$NOGIT/nogit-run.md"
printf '# 파이프라인 런 보고서 — nogit-orphan\n\n- `segment` | id=N2 | 상태=머지됨 | prev=x\n' > "$NOGIT/nogit-orphan.md"
mkdir -p "$XDG_STATE_HOME/cc-cmds/run/nogit-run"
printf '%s\n' "$NOGIT/nogit-run.md" > "$XDG_STATE_HOME/cc-cmds/run/nogit-run/ledger-path"

# T37 — two reclaimed ledgers that are not terminal: one with an open approval,
# one with no approval whose ledger was written just now. Their last cost row
# is old, so their period time is outside three days and the `days=3` counts
# above do not move.
{
  printf '# 파이프라인 런 보고서 — recl-pend\n\n'
  printf -- '- `segment` | id=S1 | 상태=실행중 | prev=x\n'
  printf -- '- `승인` | 승인 id=Q1 | 상태=대기 | 대상=- | 절단점=경계 | 질문 문면=픽스처 | 답변 문면=- | 해소 시각=- | prev=x\n'
  printf -- '- `cost` | 누적 usd=1.0 | 관측 시각=2026-09-20T00:00:00Z | prev=x\n'
} > "$PR/recl-pend.md"
fx_age_file "$PR/recl-pend.md" 864000
{
  printf '# 파이프라인 런 보고서 — recl-open\n\n'
  printf -- '- `segment` | id=S1 | 상태=실행중 | prev=x\n'
  printf -- '- `cost` | 누적 usd=1.0 | 관측 시각=2026-09-20T00:00:00Z | prev=x\n'
} > "$PR/recl-open.md"

# T38 — a run directory without `ledger-path` whose every entry is ten days
# old: `started-at`, halt records (one past the cut size, an answer file and a
# link among them), logs and a link out of the run directory.
OLD_SHELL="$XDG_STATE_HOME/cc-cmds/run/old-shell"
mkdir -p "$OLD_SHELL/halt/shift" "$OLD_SHELL/log"
printf '1790812800\n' > "$OLD_SHELL/started-at"
printf '첫 기록 본문\n' > "$OLD_SHELL/halt/A#1.md"
pyq -c 'import sys; open(sys.argv[1], "w").write("a" * 9000)' "$OLD_SHELL/halt/B#1.md"
printf '답\n' > "$OLD_SHELL/halt/A#1.answer.md"
printf '교대 기록\n' > "$OLD_SHELL/halt/shift/C#1.md"
printf '런 디렉터리 밖 비밀\n' > "$WORK/outside.md"
ln -s "$WORK/outside.md" "$OLD_SHELL/halt/link.md"
ln -s "$WORK/outside.md" "$OLD_SHELL/log/link.err"
: > "$OLD_SHELL/log/A#1.err"
printf 'x\n' > "$OLD_SHELL/log/A#1.sup.log"
OLD_T=$(( $(date +%s) - 864000 ))
pyq -c 'import os, sys
t = int(sys.argv[2])
for d, dirs, files in os.walk(sys.argv[1], topdown=False):
    for n in files + dirs:
        os.utime(os.path.join(d, n), (t, t), follow_symlinks=False)
os.utime(sys.argv[1], (t, t))' "$OLD_SHELL" "$OLD_T"

# T39 — a finished run with one segment merged and then marked 완료, and one
# marked 완료 with no merge.
fx_mkrun seg-merge; fx_ledger_path; fx_segment S1 머지됨; fx_segment S1 완료; fx_segment S2 완료; fx_done

snapshot_tree() {
  pyq -c '
import hashlib, os, sys
h = hashlib.sha256()
for top in sys.argv[1:]:
    for d, dirs, files in os.walk(top):
        dirs.sort()
        for n in sorted(files) + sorted(dirs):
            p = os.path.join(d, n)
            st = os.lstat(p)
            h.update(("%s %d %d\n" % (p, st.st_size, st.st_mtime_ns)).encode())
print(h.hexdigest())' "$XDG_STATE_HOME/cc-cmds/run" "$BASE" "$WORK/nogit"
}

# ---------------------------------------------------------------------------
# T18 (no server) — the link names the port the next ensure would try.
# ---------------------------------------------------------------------------
P1=$(free_port)
check "T18 서버가 없으면 링크 뒤에 꺼져 있다는 안내가 붙는다" \
  "$(dash "$XDG_STATE_HOME" "$P1" url live-run)" \
  "http://127.0.0.1:$P1/run/live-run 서버가 꺼져 있습니다 — \`/cc-cmds:dashboard\`"

# ---------------------------------------------------------------------------
# One server over the main root
# ---------------------------------------------------------------------------
BEFORE=$(snapshot_tree)
dash "$XDG_STATE_HOME" "$P1" ensure; rc=$?
check "ensure 가 0 으로 끝난다" "$rc" "0"
check "서버가 덮어쓴 포트에 떴다" "$(rec_get "$XDG_STATE_HOME" port)" "$P1"
check "기록 파일의 모드가 600 이다" \
  "$(pyq -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$(rec_file "$XDG_STATE_HOME")")" "0o600"
check "T18 서버가 있으면 링크 한 줄이다" "$(dash "$XDG_STATE_HOME" "$P1" url live-run)" "http://127.0.0.1:$P1/run/live-run"

# T1
get "$P1" '/api/runs?days=3' >/dev/null
check "T1 살아 있는 런은 live 띠다" "$(jq_body '[r["band"] for r in d["runs"] if r["id"]=="live-run"]')" "['live']"
check "T1 살아 있는 런의 상태는 도는중이다" "$(jq_body '[r["state"] for r in d["runs"] if r["id"]=="live-run"]')" "['도는중']"
check "T1 종단 런은 recent 띠다" "$(jq_body '[r["band"] for r in d["runs"] if r["id"]=="done-run"]')" "['recent']"
check "T1 버려진 런은 기본 목록에 없다" "$(jq_body '[r["id"] for r in d["runs"] if r["id"] in ("dead-run","noledger")]')" "[]"
check "T1 숨긴 개수가 2 다" "$(jq_body 'd["hidden"]')" "2"
get "$P1" '/api/runs?days=3&dead=1' >/dev/null
check "T1 보이기로 두 껍데기가 나온다" \
  "$(jq_body 'sorted(r["id"] for r in d["runs"] if r.get("hidden"))')" "['dead-run', 'noledger']"

# T3
get "$P1" '/api/runs?days=all' >/dev/null
check "T3 오래된 승인대기는 older 띠다" "$(jq_body '[r["band"] for r in d["runs"] if r["id"]=="old-pend"]')" "['older']"
check "T3 토큰은 그대로 승인대기다" "$(jq_body '[r["state"] for r in d["runs"] if r["id"]=="old-pend"]')" "['승인대기']"
check "T3 승인대기(오래됨)으로 적힌다" "$(jq_body '[("승인대기(오래됨)" in r["notes"]) for r in d["runs"] if r["id"]=="old-pend"]')" "[True]"
live_api=$(jq_body 'len([r for r in d["runs"] if r["band"]=="live"])')
live_idle=$(cd "$ORCH" && pyq -c 'import dashboard_read as m; print(m.Model().live_count())')
check "T3 유휴 판정의 살아 있는 런 수가 위 띠의 수와 같다" "$live_idle" "$live_api"
OLDP_ROOT="$WORK/oldp/cc-cmds/run"
mkdir -p "$OLDP_ROOT"
cp -R "$XDG_STATE_HOME/cc-cmds/run/old-pend" "$OLDP_ROOT/"
printf '%s\n' "$OLDP_ROOT/old-pend/fixture-ledger.md" > "$OLDP_ROOT/old-pend/ledger-path"
cp -p "$XDG_STATE_HOME/cc-cmds/run/old-pend/watch.heartbeat" "$OLDP_ROOT/old-pend/watch.heartbeat"
check "T3 오래된 승인대기 하나뿐인 런 루트에서 유휴 판정의 살아 있는 런은 0 이다" \
  "$(cd "$ORCH" && pyq -c 'import dashboard_read as m,sys; print(m.Model(root=sys.argv[1]).live_count())' "$OLDP_ROOT")" "0"

# T4
get "$P1" '/api/runs/t4-run' >/dev/null
check "T4 sup.log 없이 크기 0 .err 의 시작 원천은 err 다" "$(jq_body 'd["timeline"][0]["start_src"]')" "err"
check "T4 cost 행이 있는 스테이지의 끝 원천은 cost 다" "$(jq_body 'd["timeline"][0]["end_src"]')" "cost"
check "T4 cost 행이 빠진 스테이지의 끝은 없음이다" "$(jq_body 'd["timeline"][1]["end_src"]')" "없음"
check "T4 그 스테이지의 비용은 0 이 아니라 불명이다" "$(jq_body 'd["timeline"][1]["usd"]')" "None"
check "T4 비용 불명 수가 1 이다" "$(jq_body 'd["cost"]["unknown"]')" "1"
check "T4 재부착 기록이 없는 런으로 표시된다" "$(jq_body 'd["has_sup"]')" "False"

# T5
get "$P1" '/api/runs?days=all' >/dev/null
check "T5 회수된 런이 이름 줄기를 런 id 로 목록에 있다" \
  "$(jq_body '[(r["band"], "런 디렉터리 회수됨" in r["notes"]) for r in d["runs"] if r["id"]=="reclaimed-run"]')" "[('older', True)]"
check "T5 부속 파일은 런으로 읽히지 않는다" \
  "$(jq_body 'sorted(r["id"] for r in d["runs"] if ("reclaimed-run" in r["id"] and r["id"]!="reclaimed-run") or r["id"]=="interview-only")')" "[]"
check "T5 .git 없는 바탕의 원장은 회수되지 않는다" \
  "$(jq_body '[r["id"] for r in d["runs"] if r["id"]=="nogit-orphan"]')" "[]"
check "T5 .git 없는 바탕의 런도 런 디렉터리로는 보인다" \
  "$(jq_body '[r["id"] for r in d["runs"] if r["id"]=="nogit-run"]')" "['nogit-run']"

# T37 — a reclaimed run that is not terminal is 버려짐 and hidden, whether it
# holds an open approval or its ledger grew a moment ago.
check "T37 종단이 아닌 회수 런 둘은 기본 목록에 없다" \
  "$(jq_body '[r["id"] for r in d["runs"] if r["id"] in ("recl-pend","recl-open")]')" "[]"
get "$P1" '/api/runs?days=all&dead=1' >/dev/null
check "T37 dead=1 에서 그 둘은 버려짐·dead·숨김이다" \
  "$(jq_body 'sorted((r["id"], r["state"], r["attention"], r["hidden"]) for r in d["runs"] if r["id"] in ("recl-pend","recl-open"))')" \
  "[('recl-open', '버려짐', 'dead', True), ('recl-pend', '버려짐', 'dead', True)]"
check "T37 열린 승인은 회수 런에서도 waiting 에 남는다" \
  "$(jq_body '[[w["ref"] for w in r["waiting"]] for r in d["runs"] if r["id"]=="recl-pend"]')" "[['Q1']]"
check "T37 회수된 종단 런은 그대로 종단이다" \
  "$(jq_body '[(r["state"], r["hidden"]) for r in d["runs"] if r["id"]=="reclaimed-run"]')" "[('종단', False)]"

# T38 — the hidden count and the "N of M" total are counted inside the chosen
# period and base, with a ledger-less directory timed by its latest file.
ids_at() {
  # ids_at <query> — sorted ids of one list request, its `hidden` after a tab.
  get "$P1" "/api/runs?$1" >/dev/null
  jq_body '"%s\t%s" % (sorted(r["id"] for r in d["runs"]), d["hidden"])'
}
for q in "days=3" "days=30" "days=all" "days=all&base=$BASE"; do
  shown=$(ids_at "$q"); all=$(ids_at "$q&dead=1")
  check "T38 $q 에서 버려진 런 보기로 늘어나는 행 수가 숨긴 수와 같다" \
    "$(pyq -c 'import ast,sys
a, h = sys.argv[1].split("\t"); b, h1 = sys.argv[2].split("\t")
print(len(ast.literal_eval(b)) - len(ast.literal_eval(a)) == int(h) and int(h1) == 0)' "$shown" "$all")" "True"
done
check "T38 열흘 전 껍데기는 days=3 에서 보기를 켜도 없다" \
  "$(ids_at 'days=3&dead=1' | pyq -c 'import sys; print("old-shell" in sys.stdin.read())')" "False"
check "T38 열흘 전 껍데기는 days=all 에서 보기를 켜면 있다" \
  "$(ids_at 'days=all&dead=1' | pyq -c 'import sys; print("old-shell" in sys.stdin.read())')" "True"
get "$P1" '/api/runs?days=all&dead=1' >/dev/null
check "T38 껍데기 행의 시각은 가장 늦은 파일 시각이다" \
  "$(jq_body '[(r["ended_at"], r["last_growth"]) for r in d["runs"] if r["id"]=="old-shell"]')" "[($OLD_T, $OLD_T)]"
get "$P1" "/api/runs?days=all&dead=1&base=$BASE" >/dev/null
check "T38 레포를 고르면 원장 없는 디렉터리는 행에도 숨긴 수에도 없다" \
  "$(jq_body '[r["id"] for r in d["runs"] if r["base"] is None]')" "[]"

# T39 — a segment that went through 머지됨 counts as merged when it ends 완료.
get "$P1" '/api/runs?days=all' >/dev/null
check "T39 머지 뒤 완료는 머지, 머지 없는 완료는 done 이다" \
  "$(jq_body '[(r["seg"]["total"], r["seg"]["merged"], r["seg"]["done"]) for r in d["runs"] if r["id"]=="seg-merge"]')" "[(2, 1, 1)]"

# T40 — the detail of a ledger-less directory shows what is left in it.
check "T40 원장 없는 디렉터리의 상세는 200 이다" "$(get "$P1" '/api/runs/old-shell')" "200"
check "T40 껍데기 상세의 표지·경로·이유·시각" \
  "$(jq_body '(d["shell"], d["id"], d["run_dir"] == __import__("os").path.abspath("'"$OLD_SHELL"'"), d["reason"], d["started_at"], d["last_file_at"])')" \
  "(True, 'old-shell', True, 'ledger-path 없음', 1790812800, $OLD_T)"
check "T40 중단 기록은 답 파일과 링크를 빼고 halt/shift 까지 이름순이다" \
  "$(jq_body '([h["name"] for h in d["halts"]], d["halts_more"])')" "(['halt/A#1.md', 'halt/B#1.md', 'halt/shift/C#1.md'], 0)"
check "T40 중단 기록 본문은 8192 바이트에서 자른다" \
  "$(jq_body '[len(h["text"].encode()) for h in d["halts"]]')" "[18, 8192, 14]"
check "T40 로그는 링크를 빼고 이름순이다" "$(jq_body '(d["logs"], d["logs_more"])')" "(['A#1.err', 'A#1.sup.log'], 0)"
check "T40 런 디렉터리 밖 파일 내용은 응답에 없다" \
  "$(pyq -c 'import sys; print("비밀" in open(sys.argv[1], encoding="utf-8").read())' "$WORK/body")" "False"
check "T40 원장도 디렉터리도 없는 id 는 404 다" "$(get "$P1" '/api/runs/no-such-dir')" "404"

# T2
get "$P1" '/api/runs/golden-run' >/dev/null
check "T2 세그먼트가 기대와 같다 (되풀이 키, 펜스 값, 두 H1, 반쪽 줄 제외)" \
  "$(jq_body '[(s["id"], s["state"], s["history"], s["branch"], s["cycles"]) for s in d["segments"]]')" \
  "[('A1', '머지됨', ['실행중', '머지됨'], 'seg/a|1', [{'cycle': '1', 'mode': '전체', 'p0': 1, 'p1': 2}])]"
check "T2 종료 절이 매니페스트 문면과 원장의 마지막 판정이다" \
  "$(jq_body '[(c["id"], c["text"], c["state"]) for c in d["clauses"]]')" \
  "[('C1', '모든 세그먼트가 머지된다', '충족'), ('C2', '리뷰 P0 가 0 이다', '미판정')]"
check "T2 단계 그래프가 매니페스트에서 온다" "$(jq_body '[s["id"] for s in d["manifest"]["steps"]]')" "['A']"
check "T2 런 시작은 run 행의 시작이다" "$(jq_body 'd["run_start"]')" "1790812800"
# The values below were taken from the read model before it numbered ledger
# lines and grew the new keys; only the five intended changes may move an
# existing key, and none of them reaches this run.
check "T2 골든 원장의 timeline 이 줄 번호를 더하기 전과 같다" "$(jq_body 'd["timeline"]')" "[]"
check "T2 골든 원장의 목록 키 값이 바뀌지 않는다" \
  "$(jq_body 'json.dumps({k: v for k, v in d["summary"].items() if k in ("band","cost_usd","goal","grade","hidden","id","live_stages","notes","seg","slug","state")}, ensure_ascii=False, sort_keys=True)')" \
  '{"band": "recent", "cost_usd": null, "goal": "모든 세그먼트 머지", "grade": 5, "hidden": false, "id": "golden-run", "live_stages": [], "notes": [], "seg": {"done": 0, "merged": 1, "open": 0, "park": 0, "total": 1}, "slug": null, "state": "종단"}'
check "T2 골든 원장의 상세 키 값이 바뀌지 않는다" \
  "$(jq_body 'json.dumps(dict({k: d[k] for k in ("clauses","derived","done_text","has_sup","manifest","run_start","segments","shifts")}, cost={k: d["cost"][k] for k in ("ceiling","external_end","ratio","unknown","usd")}), ensure_ascii=False, sort_keys=True)')" \
  '{"clauses": [{"id": "C1", "state": "충족", "text": "모든 세그먼트가 머지된다"}, {"id": "C2", "state": "미판정", "text": "리뷰 P0 가 0 이다"}], "cost": {"ceiling": 50.0, "external_end": 0, "ratio": null, "unknown": 0, "usd": null}, "derived": {"nonterminal_segments": [], "open_approvals": 0, "unresolved_blocks": 0}, "done_text": null, "has_sup": false, "manifest": {"ceiling": "50 USD", "deadline": null, "goal": "모든 세그먼트 머지", "steps": [{"depends_on": [], "id": "A", "skill": "implement"}]}, "run_start": 1790812800, "segments": [{"branch": "seg/a|1", "cycles": [{"cycle": "1", "mode": "전체", "p0": 1, "p1": 2}], "deps": [], "history": ["실행중", "머지됨"], "id": "A1", "state": "머지됨"}], "shifts": []}'
check "T2 골든 원장의 base 가 그대로다" "$(jq_body 'd["summary"]["base"]')" "$BASE"
printf '\n' >> "$GOLD"
# This suite just wrote the ledger; the no-write baseline restarts here.
BEFORE=$(snapshot_tree)
t2_both() {
  get "$P1" '/api/runs/golden-run' >/dev/null
  [ "$(jq_body '[s["id"] for s in d["segments"]]')" = "['A1', 'B1']" ]
}
wait_until t2_both
check "T2 반쪽 줄은 다음 틱에 들어간다" "$(jq_body '[s["id"] for s in d["segments"]]')" "['A1', 'B1']"

# T6
check "T6 낯선 Host 는 403" "$(get "$P1" /api/runs -H "Host: evil.example:$P1")" "403"
check "T6 POST 는 405" "$(get "$P1" /api/runs -X POST)" "405"
check "T6 ../ 가 든 런 id 는 404" "$(get "$P1" '/api/runs/..%2F..%2Fetc')" "404"
check "T34 역슬래시가 든 런 id 는 404" "$(get "$P1" '/api/runs/live-run%5Cx')" "404"
check "T34 NUL 이 든 런 id 는 404" "$(get "$P1" '/api/runs/live-run%00x')" "404"
check "T6 localhost 와 포트는 받는다" "$(get "$P1" /healthz -H "Host: localhost:$P1")" "200"
check "T6 CSP 가 붙는다" "$(grep -ci "^content-security-policy: default-src 'self'" "$WORK/head")" "1"
check "T6 CORS 머리가 없다" "$(grep -ci '^access-control-' "$WORK/head")" "0"

# T7
get "$P1" '/api/runs/live-run' >/dev/null
E1=$(etag_of)
check "T7 같은 틱의 둘째 요청은 304" "$(get "$P1" '/api/runs/live-run' -H "If-None-Match: $E1")" "304"
kill "$(cat "$LIVE_DIR/S1.pid")" 2>/dev/null
wait_gone "$(cat "$LIVE_DIR/S1.pid")"
t7_moved() { [ "$(get "$P1" '/api/runs/live-run' -H "If-None-Match: $E1")" = "200" ]; }
wait_until t7_moved
check "T7 파일이 그대로여도 스테이지가 죽으면 앞 ETag 에 200" "$(get "$P1" '/api/runs/live-run' -H "If-None-Match: $E1")" "200"
check "T7 그 런의 상태가 바뀌어 있다" "$(jq_body 'd["summary"]["state"]')" "정지경고"

# T15 — the served screen draws the halt record's options and keeps the
# question's line breaks.
get "$P1" '/app.css' >/dev/null
check "T15 받은 app.css 의 .wrest 규칙이 줄 구분을 지킨다" \
  "$(grep -c '^\.wrest {.*white-space: pre-wrap' "$WORK/body")" "1"
get "$P1" '/app.js' >/dev/null
check "T15 받은 app.js 가 대기 항목의 선택지를 그린다" \
  "$(grep -q 'w\.options' "$WORK/body" && printf 있음 || printf 없음)" "있음"
check "T15 받은 app.js 가 마감이 없는 런과 마감을 읽지 못한 런을 가른다" \
  "$(grep -c 'deadline_state === "판독실패" ? "마감 판독 실패" : "마감 없음"' "$WORK/body")" "1"
check "T15 받은 app.js 가 상태 뒤에 생존 판별을 붙인다" \
  "$(grep -c 'r\.wait ? text + " · " + r\.wait : text' "$WORK/body")" "1"

# T13
get "$P1" '/' >/dev/null; get "$P1" '/run/golden-run' >/dev/null; get "$P1" '/app.js' >/dev/null
get "$P1" '/app.css' >/dev/null; get "$P1" '/api/runs?days=7&dead=1' >/dev/null
get "$P1" "/api/runs?days=30&base=$BASE" >/dev/null; get "$P1" /healthz >/dev/null
check "T13 API 를 모두 부른 뒤 런 루트와 원장 트리가 그대로다" "$(snapshot_tree)" "$BEFORE"
check "T13 레포에 __pycache__ 가 생기지 않는다" \
  "$(find "$repo_root/plugins" -name __pycache__ 2>/dev/null | grep -c . || true)" "0"

stop_in "$XDG_STATE_HOME"

# ---------------------------------------------------------------------------
# T8 — two ensures at once leave one server and one record.
# ---------------------------------------------------------------------------
S8="$WORK/s8"; mkdir -p "$S8"; P8=$(free_port)
B8=$(suite_serve_pids)
dash "$S8" "$P8" ensure & e1=$!
dash "$S8" "$P8" ensure & e2=$!
FX_PIDS="${FX_PIDS:-}$e1 $e2 "
# The two ensures end within the shared ceiling; what the race must not leave —
# a second server, a server outside the record, a held lock — is asserted below.
# The spawn lock's wait has no test seam, so an ensure that waits on the lock
# longer than it should but still ends within the ceiling is not caught here.
t8_done() { ! kill -0 "$e1" 2>/dev/null && ! kill -0 "$e2" 2>/dev/null; }
if wait_until t8_done; then
  wait "$e1"; r1=$?
  wait "$e2"; r2=$?
else
  r1=hung; r2=hung
fi
check "T8 두 ensure 가 모두 0 으로 끝난다" "$r1:$r2" "0:0"
check "T8 서버가 하나다" "$(serve_count "$S8")" "1"
# A losing ensure that spawned anyway would leave a server the record does not
# name, which the count above cannot see; the processes this tree started
# during the race are read instead, less the recorded one.
check "T8 기록 밖에 남은 서버가 없다" \
  "$(comm -13 <(printf '%s\n' "$B8") <(suite_serve_pids) | grep -vx "$(rec_get "$S8" pid)" | grep -c . || true)" "0"
check "T8 기록 파일이 하나다" "$(find "$S8/cc-cmds/dashboard" -maxdepth 1 -type f \( -name server -o -name '.server.tmp*' \) | grep -c .)" "1"
check "T8 잠금이 남지 않는다" "$( [ -d "$S8/cc-cmds/dashboard/spawn.lock.d" ] && printf held || printf free )" "free"
stop_in "$S8"

# ---------------------------------------------------------------------------
# T9 — another listener holds the port.
# ---------------------------------------------------------------------------
S9="$WORK/s9"; mkdir -p "$S9"; P9=$(free_port)
pyq -c "$PORT_HOLDER" "$P9" "$WAIT_FIXTURE_OWNER" &
HOLDER_PID=$!
wait_until port_taken "$P9"
dash "$S9" "$P9" ensure
p9=$(rec_get "$S9" port)
if [ -n "$p9" ] && [ "$p9" != "$P9" ]; then ok "T9 서버가 다른 포트로 떴다"; else bad "T9 포트" "기록의 포트가 '$p9' 다"; fi
check "T9 url 이 기록의 포트를 쓴다" "$(dash "$S9" "$P9" url r)" "http://127.0.0.1:$p9/run/r"
stop_in "$S9"
kill "$HOLDER_PID" 2>/dev/null; HOLDER_PID=""

# ---------------------------------------------------------------------------
# T10 — the newer version wins, and only the newer.
# ---------------------------------------------------------------------------
copy_plugin() {
  # copy_plugin <dir> <version> — a plugin tree carrying only the dashboard.
  mkdir -p "$1/.claude-plugin" "$1/orchestrator"
  printf '{"name":"cc-cmds","version":"%s"}\n' "$2" > "$1/.claude-plugin/plugin.json"
  cp "$ORCH/dashboard.py" "$ORCH/dashboard_read.py" "$1/orchestrator/"
  cp -R "$ORCH/dashboard" "$1/orchestrator/"
}
S10="$WORK/s10"; mkdir -p "$S10"; P10=$(free_port)
copy_plugin "$WORK/old" 0.0.1
copy_plugin "$WORK/high" 999.0.0
REAL_V=$(pyq -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$repo_root/plugins/cc-cmds/.claude-plugin/plugin.json")
DASH_PY="$WORK/old/orchestrator/dashboard.py" dash "$S10" "$P10" ensure
old_pid=$(rec_get "$S10" pid)
get "$(rec_get "$S10" port)" /healthz >/dev/null
check "T10 낮은 버전 서버가 떴다" "$(jq_body 'd["version"]')" "0.0.1"
dash "$S10" "$P10" ensure
wait_gone "$old_pid"
check "T10 낮으면 갈아 끼운 뒤 서버가 하나다" "$(serve_count "$S10")" "1"
get "$(rec_get "$S10" port)" /healthz >/dev/null
check "T10 /healthz 가 새 버전으로 답한다" "$(jq_body 'd["version"]')" "$REAL_V"
check "T10 옛 pid 는 끝나 있다" "$(kill -0 "$old_pid" 2>/dev/null && printf alive || printf gone)" "gone"
DASH_PY="$WORK/high/orchestrator/dashboard.py" dash "$S10" "$P10" ensure
high_pid=$(rec_get "$S10" pid)
dash "$S10" "$P10" ensure
check "T10 높게 답하는 서버는 둔다" "$(rec_get "$S10" pid)" "$high_pid"
get "$(rec_get "$S10" port)" /healthz >/dev/null
check "T10 그 서버가 높은 버전으로 계속 답한다" "$(jq_body 'd["version"]')" "999.0.0"
stop_in "$S10"

# ---------------------------------------------------------------------------
# T11 — idle exit; poll requests do not hold the server.
# ---------------------------------------------------------------------------
S11="$WORK/s11"; mkdir -p "$S11"; P11=$(free_port)
DASH_IDLE=2 dash "$S11" "$P11" ensure
pid11=$(rec_get "$S11" pid)
# Polled the whole time it is waited for: a poll that held the server would
# keep it alive past the shared ceiling.
polled_gone() { get "$P11" '/api/runs' >/dev/null; ! kill -0 "$pid11" 2>/dev/null; }
wait_until polled_gone
wait_gone "$pid11"
check "T11 폴링만 받는 서버가 유휴로 끝난다" "$(kill -0 "$pid11" 2>/dev/null && printf alive || printf gone)" "gone"
check "T11 기록 파일은 그대로다" "$( [ -f "$(rec_file "$S11")" ] && printf kept || printf gone )" "kept"

# ---------------------------------------------------------------------------
# T12 — the off switch and CI.
# ---------------------------------------------------------------------------
S12="$WORK/s12"; mkdir -p "$S12"; P12=$(free_port)
env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID XDG_STATE_HOME="$S12" CC_CMDS_DASHBOARD=off \
  CC_CMDS_DASHBOARD_PORT="$P12" PYTHONDONTWRITEBYTECODE=1 python3 "$DASH" ensure; rc=$?
check "T12 끄개면 ensure 가 0 이다" "$rc" "0"
check "T12 끄개면 기록이 없다" "$( [ -e "$(rec_file "$S12")" ] && printf yes || printf no )" "no"
env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID XDG_STATE_HOME="$S12" CC_CMDS_DASHBOARD=on CI=1 \
  CC_CMDS_DASHBOARD_PORT="$P12" PYTHONDONTWRITEBYTECODE=1 python3 "$DASH" ensure; rc=$?
check "T12 CI 면 ensure 가 0 이다" "$rc" "0"
check "T12 CI 면 기록이 없다" "$( [ -e "$(rec_file "$S12")" ] && printf yes || printf no )" "no"
check "T12 어느 쪽도 서버를 남기지 않는다" "$(serve_count "$S12")" "0"

# ---------------------------------------------------------------------------
# T15–T29 — what a person owes a run, the hiding and the period, results,
# steps, judgments, costs, the display zone and the preview entry. Their
# fixtures sit in a state home of their own, so the counts the cases above
# assert on the main root do not move.
# ---------------------------------------------------------------------------
NX="$WORK/nx"
MAIN_XDG="$XDG_STATE_HOME"
XDG_STATE_HOME="$NX"
mkdir -p "$NX/cc-cmds/run"
LIVENESS="$ORCH/liveness.sh"

nq() {
  # nq <expression> [<CC_CMDS_AUTOPILOT_TZ> [<now, ISO>]] — the expression's
  # value over this state home, `M` a fresh model, `m` the module and `now` the
  # request time. With no second argument the zone variable is unset.
  (cd "$ORCH" && env -u CC_CMDS_AUTOPILOT_TZ XDG_STATE_HOME="$NX" PYTHONDONTWRITEBYTECODE=1 python3 -c '
import json, os, sys, time
if len(sys.argv) > 2:
    os.environ["CC_CMDS_AUTOPILOT_TZ"] = sys.argv[2]
import dashboard_read as m
M = m.Model()
now = m.iso_epoch(sys.argv[3]) if len(sys.argv) > 3 else int(time.time())
print(eval(sys.argv[1]))' "$@")
}
row_of() {
  # row_of <run-id> <expression over r> [days] — one list row's value.
  nq "[($2) for r in M.runs(days='${3:-3}', dead=True, exp=True, now=now)['runs'] if r['id'] == '$1']"
}
halt_rec() {
  # halt_rec <path> <question line> <second line> — a halt record in the
  # gate's field shape, its question over two lines. The opening header and
  # the closing fence are the ones the gate's `중단 답` requires, so the record
  # is one a person's answer can settle and the person-held test holds it.
  mkdir -p "$(dirname "$1")"
  printf '<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator -->\n**스킬**: implement-unattended\n**스텝**: Step 3 — 픽스처\n**분류**: gate-unanswerable\n**질문 문면**: %s\n%s\n**선택지**:\n- `재시도` — 다시 돈다\n**추천**: `재시도`\n<!-- /cc-pipeline-halt v1 -->\n' \
    "$2" "$3" > "$1"
}
halt_rec_noopt() {
  # halt_rec_noopt <path> <question line> — a halt record in the gate's field
  # shape with no option line and no recommendation: the record a key's next
  # attempt passes, as against `halt_rec`'s, which waits for a person.
  mkdir -p "$(dirname "$1")"
  printf '<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator -->\n**스킬**: implement-unattended\n**스텝**: Step 3 — 픽스처\n**분류**: precondition-failed\n**질문 문면**: %s\n**선택지**: (없음) — 픽스처\n<!-- /cc-pipeline-halt v1 -->\n' \
    "$2" > "$1"
}
ids_in() {
  # ids_in <query> — sorted run ids of one list request.
  nq "sorted(r['id'] for r in M.runs($1, now=now)['runs'])"
}

fx_mkrun need-dead; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 7200
halt_rec "$FX_RUN_DIR/halt/S1#1.md" "어느 쪽으로   갈까요" "  둘째 줄입니다"
# An open approval keeps it 승인대기 past the abandon age, and its live seat
# keeps it a need, which the period does not hide.
fx_mkrun need-old; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 432000; fx_approval O1 대기
halt_rec "$FX_RUN_DIR/halt/shift/S1#1.md" "오래된 질문" ""
fx_age_file "$FX_LEDGER" 432000
seat_line "$FX_RUN_DIR" sid-need-old; seat_snap sid-need-old

fx_mkrun pend-run; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 5
seat_line "$FX_RUN_DIR" sid-pend-run; seat_snap sid-pend-run
for a in "P1|-" "P2|A"; do
  fx_row '승인' "승인 id=${a%%|*}" '상태=대기' '대상=cc-cmds' '절단점=머지' '유도 절단점=머지' \
    '행위 다이제스트=d1' "막는 세그먼트=${a#*|}" '질문 문면=사전 인가 밖 행위를 수행할까요' '답변 문면=-' \
    '발행 시각=2026-10-01T00:00:00Z' '해소 시각=-'
done
fx_row '승인' '승인 id=P3' '상태=대기' '대상=-' '절단점=판단' '질문 문면=어느 안을 고를까요' '답변 문면=-' \
  '발행 시각=2026-10-01T01:00:00Z' '해소 시각=-'
fx_approval B1 대기

for id in ended-left ended-old; do
  fx_mkrun "$id"; fx_ledger_path; fx_segment S1 머지됨; fx_approval Z1 대기; fx_done
  halt_rec "$FX_RUN_DIR/halt/S1#1.md" "끝난 뒤 남은 질문" ""
done
fx_age_file "$FX_RUN_DIR/done" 432000
fx_age_file "$FX_LEDGER" 432000

# A base with `.git`: two reclaimed ledgers, and the run directories whose
# ledgers live in it — the step, judgment and link fixture among them.
NB="$WORK/nbase"; NBP="$NB/docs/pipeline-run"
mkdir -p "$NB/.git" "$NBP"
{
  printf -- '# 파이프라인 런 보고서 — rec-pend\n\n- `segment` | id=S1 | 상태=실행중 | prev=x\n'
  printf -- '- `승인` | 승인 id=Q1 | 상태=대기 | 대상=- | 절단점=경계 | 질문 문면=회수 런의 질문 | 답변 문면=- | 발행 시각=2026-10-01T00:00:00Z | 해소 시각=- | prev=x\n'
} > "$NBP/rec-pend.md"
fx_age_file "$NBP/rec-pend.md" 432000
printf -- '# 파이프라인 런 보고서 — rec-done\n\n- `segment` | id=R1 | 상태=머지됨 | prev=x\n' > "$NBP/rec-done.md"

sr()  { fx_row 'stage-result' "$@" '종료 코드=0'; }
cst() { fx_row 'cost' "누적 usd=$1" "스테이지 수=1" "관측 시각=$2"; }

fx_mkrun nb-anchor; FX_LEDGER="$NBP/nb-anchor.md"; : > "$FX_LEDGER"; fx_ledger_path
{
  printf '# 파이프라인 런 매니페스트 — nb-anchor\n\n## 대상\n'
  printf -- '- `target` | 별칭=cc-cmds | 원격 슬러그=Nharu/cc-cmds | 절단점=머지\n\n## 실행 계획\n\n```json\n'
  printf '{"steps":[{"id":"D1","skill":"design"},{"id":"AU","skill":"design-audit"},{"id":"SP","skill":"split"},'
  printf '{"id":"V1","skill":"visual"},{"id":"I1","skill":"implement"},{"id":"R1","skill":"review"}]}\n```\n\n'
  printf '## 인가\n\n**벽시계 마감**: 2099-01-01T00:00:00Z\n'
} > "$NBP/nb-anchor.plan.md"
fx_row 'run' '시작=2026-10-01T00:00:00Z' '설계 문서=/d/doc.md' '보고서=/d/report.md'
fx_row 'segment' 'id=A' '상태=실행중' '브랜치=seg/a' 'PR=11' '레포=Other/repo'
fx_row 'segment' 'id=B' '상태=머지됨' '브랜치=seg/b' 'PR=12'
sr '세그먼트=-' '스테이지=D1' '종류=design' '실행 버전=1' '종단 부류=의도된 park'; cst 1.0 2026-10-01T01:00:00Z
sr '세그먼트=-' '스테이지=D1' '종류=design' '실행 버전=2' '종단 부류=정상 완료'; cst 2.0 2026-10-01T02:00:00Z
sr '세그먼트=-' '스테이지=S2' '실행 버전=1' '종단 부류=정상 완료'; cst 2.5 2026-10-01T03:00:00Z
sr '세그먼트=-' '스테이지=AU' '종류=reconverge' '실행 버전=1' '종단 부류=외부 종료'; cst 3.0 2026-10-01T04:00:00Z
sr '세그먼트=-' '스테이지=S2split' '종류=split' '실행 버전=1' '종단 부류=정상 완료'; cst 3.5 2026-10-01T05:00:00Z
sr '세그먼트=A' '스테이지=A' '종류=implement' '실행 버전=1' '종단 부류=정상 완료'; cst 4.5 2026-10-01T06:00:00Z
sr '세그먼트=A' '스테이지=S5' '실행 버전=1' '종단 부류=정상 완료'; cst 5.0 2026-10-01T07:00:00Z
sr '세그먼트=A' '스테이지=A' '종류=lead-fix' '실행 버전=2' '종단 부류=크래시 rc=1'; cst 5.25 2026-10-01T08:00:00Z
sr '세그먼트=A' '스테이지=S4' '실행 버전=2' '종단 부류=정상 완료'; cst 6.0 2026-10-01T09:00:00Z
sr '세그먼트=A' '스테이지=A' '종류=review' '실행 버전=3' '종단 부류=정상 완료'; cst 6.5 2026-10-01T10:00:00Z
sr '세그먼트=A' '스테이지=A' '종류=reconverge' '실행 버전=3' '종단 부류=정상 완료'; cst 7.0 2026-10-01T11:00:00Z
sr '세그먼트=B' '스테이지=B' '종류=implement' '실행 버전=1' '종단 부류=정상 완료'
fx_row '자율 승인' 'kind=exec' 'argv=x| kind=judgment |y' '계보=B:A#1'
fx_row '자율 승인' 'kind=judgment' '결정=채택' '세그먼트=A' '판단 부류=감사-발견' '등급=1' '기준=c1' '되돌리는 법=r1' \
  '근거=g1' '출처=implement' '해소 승인=-'
fx_row '자율 승인' 'kind=judgment' '결정=채택' '세그먼트=B' '판단 부류=잔여-항목' '등급=1' '기준=c2' '되돌리는 법=r2' \
  '근거=g2' '출처=review' '해소 승인=J1'
fx_row '승인' '승인 id=J1' '상태=대기' '대상=-' '절단점=판단' '질문 문면=q' '답변 문면=-' \
  '발행 시각=2026-10-01T04:30:00Z' '해소 시각=-'
fx_row '승인' '승인 id=J1' '상태=승인' '대상=-' '절단점=판단' '질문 문면=q' '답변 문면=채택' '처분 사유=자동 해소' \
  '발행 시각=2026-10-01T04:30:00Z' '해소 시각=2026-10-01T05:00:00Z'
for a in "좌석 실행|답한 주체=좌석|g3|06" "재시도|답한 주체=교대|g4|07" "보류|답한 주체=사람|g5|08" \
         "재수렴|-|자동 채택(구속-이탈) — 구속 티어|09"; do
  IFS='|' read -r pick by why hh <<EOF
$a
EOF
  if [ "$by" = "-" ]; then
    fx_row '중단 답' '세그먼트=A' '중단 기록=/x/nb-anchor/halt/A#1.md' "선택지=$pick" "근거=$why" \
      "기록 시각=2026-10-01T$hh:00:00Z"
  else
    fx_row '중단 답' '세그먼트=A' '중단 기록=/x/nb-anchor/halt/A#1.md' "선택지=$pick" "$by" "근거=$why" \
      "기록 시각=2026-10-01T$hh:00:00Z"
  fi
done
fx_row '중단 답' '세그먼트=A' '중단 기록=/x/nb-anchor/halt/A#1.md' '선택지=잔여로 두고 동결' '답한 주체=스테이지' \
  '근거=g6' '기록 시각=2026-10-01T09:15:00Z'
fx_row '승인' '승인 id=K1' '상태=대기' '대상=-' '절단점=경계' '질문 문면=k' '답변 문면=-' \
  '발행 시각=2026-10-01T09:30:00Z' '해소 시각=-'
fx_row '승인' '승인 id=K1' '상태=승인' '대상=-' '절단점=경계' '질문 문면=k' '답변 문면=보류' '처분 사유=자동 해소' \
  '발행 시각=2026-10-01T09:30:00Z' '해소 시각=2026-10-01T10:00:00Z'
fx_row 'cycle' '세그먼트=A' '사이클=1' 'P0=1' 'P1=2' '모드=전체' '리뷰 종결=수정' '리포트 경로=/r/a1.md'
fx_row 'cycle' '세그먼트=A' '사이클=2' 'P0=0' 'P1=0' '모드=확인'
fx_stage_live A; fx_stage_meta A review 4
# The running review's supervisor log: its first line is the attempt's start.
mkdir -p "$FX_RUN_DIR/log"
printf '2026-10-01T11:30:00Z [run] 매니페스트 검사 통과 — 픽스처\n' > "$FX_RUN_DIR/log/A#4.sup.log"

fx_mkrun nb-two; FX_LEDGER="$NBP/nb-two.md"; : > "$FX_LEDGER"; fx_ledger_path; fx_heartbeat 0 5
{
  printf '# 파이프라인 런 매니페스트 — nb-two\n\n## 대상\n'
  printf -- '- `target` | 별칭=cc-cmds | 원격 슬러그=Nharu/cc-cmds | 절단점=머지\n'
  printf -- '- `target` | 별칭=other | 원격 슬러그=Nharu/other | 절단점=머지\n\n## 실행 계획\n\n```json\n'
  printf '{"steps":[{"id":"I1","skill":"implement"},{"id":"I2","skill":"implement"},{"id":"R1","skill":"review"}]}\n'
  printf '```\n\n## 인가\n\n**벽시계 마감**: 없음\n'
} > "$NBP/nb-two.plan.md"
fx_row 'segment' 'id=A' '상태=실행중' 'PR=21'
fx_row 'segment' 'id=B' '상태=실행중' 'PR=22' '레포=not a slug'
sr '세그먼트=A' '스테이지=A' '종류=implement' '실행 버전=1' '종단 부류=정상 완료'
sr '세그먼트=A' '스테이지=A' '종류=review' '실행 버전=1' '종단 부류=정상 완료'
# A running review with neither a supervisor log nor an `.err`, so its start is
# unknown; and B, whose running attempt already has its result row.
sr '세그먼트=B' '스테이지=B' '종류=implement' '실행 버전=2' '종단 부류=정상 완료'
fx_stage_live A; fx_stage_meta A review 2
fx_stage_live B; fx_stage_meta B implement 2

# Two targets whose main worktrees share a prefix, and pull requests named by
# segment, checks and 원격 판독 rows: A's worktree is cut from /w/cc-cmds, B's
# only pull request is in a checks row, C's two numbers are in 원격 판독 rows,
# D's worktree is only in the manifest's adoption row, and two checks rows have
# no segment — one a number B already holds, one a number no segment holds.
fx_mkrun nb-multi; FX_LEDGER="$NBP/nb-multi.md"; : > "$FX_LEDGER"; fx_ledger_path; fx_heartbeat 0 5
{
  printf '# 파이프라인 런 매니페스트 — nb-multi\n\n## 대상\n'
  printf -- '- `target` | 별칭=cc | 메인 워크트리=/w/cc | 원격 슬러그=Own/cc | 절단점=머지\n'
  printf -- '- `target` | 별칭=cc-cmds | 메인 워크트리=/w/cc-cmds | 원격 슬러그=Own/cc-cmds | 절단점=머지\n\n'
  printf -- '- `세그먼트 입양` | 세그먼트=D | 브랜치=seg/d | 워크트리=/w/cc-run-x-D\n\n## 실행 계획\n\n```json\n'
  printf '{"steps":[{"id":"I1","skill":"implement"}]}\n```\n\n## 인가\n\n**벽시계 마감**: 없음\n'
} > "$NBP/nb-multi.plan.md"
fx_row 'segment' 'id=A' '상태=실행중' 'PR=31' '워크트리=/w/cc-cmds-run-x-A'
fx_row 'segment' 'id=B' '상태=실행중'
fx_row 'segment' 'id=C' '상태=실행중' '워크트리=/w/cc-run-x-C'
fx_row 'segment' 'id=D' '상태=실행중' 'PR=35' '워크트리=-'
fx_row 'checks' 'PR=Other/b#32' 'head sha=s1' '상태=진행중' '세그먼트=B'
fx_row '원격 판독' '세그먼트=B' 'PR=32' 'PR 상태=OPEN'
fx_row '원격 판독' '세그먼트=C' 'PR=33' 'PR 상태=CLOSED'
fx_row '원격 판독' '세그먼트=C' 'PR=34' 'PR 상태=OPEN'
fx_row 'checks' 'PR=Other/b#32' 'head sha=s2' '상태=통과' '세그먼트=-'
fx_row 'checks' 'PR=Own/cc#36' 'head sha=s3' '상태=통과' '세그먼트=-'

# An experiment base: under `<state home>/cc-cmds/`, as a suite's scratch tree is.
EBP="$NX/cc-cmds/exp/repo/docs/pipeline-run"
mkdir -p "$EBP"
fx_mkrun exp-run; FX_LEDGER="$EBP/exp-run.md"; : > "$FX_LEDGER"; fx_ledger_path; fx_segment S1 머지됨
cst 7.0 "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
fx_mkrun exp-dead; FX_LEDGER="$EBP/exp-dead.md"; : > "$FX_LEDGER"; fx_ledger_path
fx_segment S1 실행중; fx_heartbeat 0 7200

fx_mkrun cache-end; fx_ledger_path; fx_segment S1 머지됨; fx_done
fx_mkrun cache-dead; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 7200
mkdir -p "$NX/cc-cmds/run/nx-shell"

for a in "res-ok|종료 조건 성립 · 근거 g" "res-bd|경계 마감 · 근거 g" "res-void|무효화 · 근거 g" \
         "res-q|질의 잔여 2건 · 승인 A · 근거 g" \
         "res-p0|P0 잔존 — 확인 리뷰 상한에서 P0 가 남은 세그먼트: A · 무효화 x · 근거 종료 조건 성립" \
         "res-unk|픽스처"; do
  fx_mkrun "${a%%|*}"; fx_ledger_path; fx_segment S1 머지됨
  printf '2026-10-02T00:00:00Z 종단 — %s\n' "${a#*|}" > "$FX_RUN_DIR/done"
done
fx_mkrun res-derived; fx_ledger_path; fx_segment S1 머지됨

TB="$WORK/tzbase"; mkdir -p "$TB/docs/pipeline-run"
fx_mkrun tz-run; FX_LEDGER="$TB/docs/pipeline-run/tz-run.md"; : > "$FX_LEDGER"; fx_ledger_path
fx_segment S1 머지됨
cst 1.0 2026-10-09T14:00:00Z; cst 3.0 2026-10-09T16:00:00Z; cst 6.0 2026-10-10T02:00:00Z; cst 10.0 2026-10-10T18:00:00Z
fx_done
pyq -c 'import calendar,os,sys,time
t = calendar.timegm(time.strptime(sys.argv[2], "%Y-%m-%dT%H:%M:%SZ")); os.utime(sys.argv[1], (t, t))' \
  "$FX_RUN_DIR/done" 2026-10-09T16:30:00Z

for id in lin-with lin-without; do fx_mkrun "$id"; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 5; done
fx_row '자율 승인' 'kind=exec' 'argv=x| kind=judgment |y' '계보=B:S1#1'

fx_mkrun tl-run; fx_ledger_path
{
  printf '# 파이프라인 런 보고서 — tl-run\n\n'
  printf -- '- `run` | 시작=2026-10-01T00:00:00Z | prev=x\n'
  printf -- '- `segment` | id=A | 상태=실행중 | prev=x\n'
  printf -- '- `stage-result` | 세그먼트=- | 스테이지=D1 | 종류=design | 종료 코드=0 | 실행 버전=1 | 종단 부류=정상 완료\n'
  printf -- '- `cost` | 누적 usd=1.0 | 관측 시각=2026-10-01T01:00:00Z | prev=x\n'
  printf -- '- `자율 승인` | kind=exec | 계보=B:A#1 | prev=x\n'
  printf -- '- `stage-result` | 세그먼트=A | 스테이지=S4 | 종료 코드=0 | 실행 버전=1 | 종단 부류=정상 완료\n'
  printf -- '- `cost` | 누적 usd=3.5 | 관측 시각=2026-10-01T02:00:00Z | prev=x\n'
  printf -- '- `stage-result` | 세그먼트=A | 스테이지=A | 종류=review | 종료 코드=1 | 실행 버전=2 | 종단 부류=외부 종료\n'
} > "$FX_LEDGER"

NEW_KEYS="['attention', 'deadline', 'deadline_left_s', 'deadline_state', 'elapsed_s', 'ended_day', 'experiment', 'now', 'prs', 'result', 'seat_active', 'started_at', 'wait', 'waiting']"

# T15 — a halt record does not make an abandoned run need a person.
check "T15 답 없는 기록이 있는 두 시간 무성장 런은 버려짐·dead·숨김이다" \
  "$(row_of need-dead '(r["state"], r["attention"], r["hidden"], r["seat_active"])' 3)" "[('버려짐', 'dead', True, False)]"
check "T15 그 런이 기본 목록에 없다" "$(nq "'need-dead' in [r['id'] for r in M.runs(now=now)['runs']]")" "False"
check "T15 waiting 에 기록의 질문 문면이 줄 구분과 들여쓰기를 지키고 줄 안의 공백만 접어 담긴다" \
  "$(row_of need-dead '[(w["kind"], w["text"], w["returned"], w["recommend"]) for w in r["waiting"]]' 3)" \
  "[[('중단 기록', '어느 쪽으로 갈까요\\n  둘째 줄입니다', False, '\`재시도\`')]]"
check "T15 상세의 중단 기록 항목에 선택지가 라벨과 설명으로 실린다" \
  "$(nq "[w['options'] for w in M.detail('need-dead', now=now)['waiting']]")" \
  "[[{'label': '재시도', 'text': '다시 돈다'}]]"
check "T15 목록 행의 대기 항목에는 상세에서만 쓰는 필드가 없다" \
  "$(row_of need-dead '[sorted(set(w) & {"options", "gist", "risk", "recommend_reason"}) for w in r["waiting"]]' 3)" \
  "[[[]]]"

# T15 — a halt record whose question carries a bulleted line, an indented line
# and a line shaped like an option, with the three fields the run detail shows.
# The run sits in a run root of its own, so the counts T19 asserts do not move.
XDG_STATE_HOME="$WORK/hx"
HXR="$XDG_STATE_HOME/cc-cmds/run"
mkdir -p "$HXR"
fx_mkrun halt-multi; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 7200
mkdir -p "$FX_RUN_DIR/halt"
cat > "$FX_RUN_DIR/halt/S1#1.md" <<'EOF'
<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator -->
**스킬**: implement-unattended
**스텝**: Step 3 — 픽스처
**분류**: gate-unanswerable
**질문 문면**:   첫 줄   질문입니다
- 점 목록 줄
  들여쓴	  줄
- `X` — 질문 안에 인용한 줄


**판정 요지**: 요지 첫 줄
요지 둘째 줄
**선택지**:
- `가` — 가 설명
- `나` — 나 설명
- `다`
**추천**: `가`
**추천 근거**: 근거입니다
**선택지 리스크**: 가 — 위험 하나 / 나 — 위험 둘
<!-- /cc-pipeline-halt v1 -->
EOF
XDG_STATE_HOME="$NX"
hx_wait() {
  # hx_wait <expression over w> — the expression per waiting item of halt-multi's detail, as JSON.
  nq "json.dumps([($1) for w in m.Model(root='$HXR').detail('halt-multi', now=now)['waiting']], ensure_ascii=False)"
}
check "T15 여러 줄 질문이 줄 구분·들여쓰기를 지키고 블록 끝의 빈 줄은 빠진다" \
  "$(hx_wait 'w["text"]')" '["첫 줄 질문입니다\n- 점 목록 줄\n  들여쓴 줄\n- `X` — 질문 안에 인용한 줄"]'
check "T15 선택지는 선택지 블록의 줄만 셋이고 질문 안의 인용 줄은 들지 않는다" \
  "$(hx_wait 'w["options"]')" \
  '[[{"label": "가", "text": "가 설명"}, {"label": "나", "text": "나 설명"}, {"label": "다", "text": null}]]'
check "T15 판정 요지·선택지 리스크·추천 근거가 실린다" \
  "$(hx_wait '[w["gist"], w["risk"], w["recommend_reason"]]')" \
  '[["요지 첫 줄\n요지 둘째 줄", "가 — 위험 하나 / 나 — 위험 둘", "근거입니다"]]'
check "T15 목록 행의 그 항목에는 상세에서만 쓰는 필드가 없다" \
  "$(nq "[sorted(w) for r in m.Model(root='$HXR').runs(days='all', dead=True, exp=True, now=now)['runs'] if r['id'] == 'halt-multi' for w in r['waiting']]")" \
  "[['class', 'kind', 'recommend', 'ref', 'returned', 'since', 'skill', 'step', 'text']]"
check "T15 활성 좌석의 기간 밖 need 런이 기본 목록에 보이고 band 는 그대로다" \
  "$(nq "[(r['attention'], r['band']) for r in M.runs(now=now)['runs'] if r['id'] == 'need-old']")" \
  "[('need', 'older')]"
check "T15 halt/shift/ 의 기록도 기다리는 것이다" \
  "$(row_of need-old 'any(w["ref"].endswith("/halt/shift/S1#1.md") for w in r["waiting"])' all)" "[True]"

# T16 — open approvals: an action approval carries its target, cut point and
# blocked segment; judgment and boundary approvals carry their question as is.
check "T16 활성 좌석의 열린 승인 런은 승인대기·need 다" \
  "$(row_of pend-run '(r["state"], r["attention"], r["seat_active"])' 3)" "[('승인대기', 'need', True)]"
check "T16 승인 문면 (행위 승인 덧붙임, 막는 세그먼트=- 생략, 판단·경계 그대로)" \
  "$(row_of pend-run '[(w["ref"], w["text"]) for w in r["waiting"]]' 3)" \
  "[[('B1', '픽스처'), ('P1', '사전 인가 밖 행위를 수행할까요 — 대상 cc-cmds · 절단점 머지'), ('P2', '사전 인가 밖 행위를 수행할까요 — 대상 cc-cmds · 절단점 머지 · 막는 세그먼트 A'), ('P3', '어느 안을 고를까요')]]"
check "T16 승인의 since 는 발행 시각이다" "$(row_of pend-run '[w["since"] for w in r["waiting"] if w["ref"] == "P1"]' 3)" "[[1790812800]]"
check "T16 목록의 waiting.text 는 400 바이트에서 자른다" \
  "$(nq "[len(m.clip_bytes(t).encode()) for t in ('가' * 200, 'a' * 401, 'ab')]")" "[399, 400, 2]"

# T17 — an ended run's leftovers are a side mark, not a need.
check "T17 끝난 런의 남은 기록은 ended 에 두 항목이다" \
  "$(row_of ended-left '(r["state"], r["attention"], sorted(w["kind"] for w in r["waiting"]))' 3)" \
  "[('종단', 'ended', ['승인', '중단 기록'])]"
check "T17 기간 밖의 끝난 런은 기본 목록에 없다" "$(nq "'ended-old' in [r['id'] for r in M.runs(now=now)['runs']]")" "False"

# T18 — reclaimed runs are 종단 or 버려짐 and never need a person.
check "T18 열린 승인이 있는 회수 런은 버려짐·dead 이고 waiting 에 담긴다" \
  "$(row_of rec-pend '(r["state"], r["attention"], [w["ref"] for w in r["waiting"]], r["now"], r["result"])' all)" \
  "[('버려짐', 'dead', ['Q1'], None, None)]"
check "T18 오래 자라지 않은 회수 런은 기본 목록에 없다" "$(nq "'rec-pend' in [r['id'] for r in M.runs(now=now)['runs']]")" "False"
check "T18 모두 끝난 회수 런은 종단·ended·미상이다" \
  "$(row_of rec-done '(r["state"], r["attention"], r["result"])' all)" \
  "[('종단', 'ended', {'class': '미상', 'label': None, 'line': None})]"

# T19 — the two hiding reasons and the experiment toggle. Hidden with both
# toggles off: need-dead, cache-dead, the reclaimed rec-pend and the shell
# nx-shell; exp-dead joins them when experiments are shown. With dead=True no
# row is hidden, the shell included.
for t in "False False|4|2" "True False|5|0" "False True|0|2" "True True|0|0"; do
  q=${t%%|*}; e=${q% *}; d=${q#* }; rest=${t#*|}
  check "T19 exp=$e dead=$d 의 숨긴 수와 실험 숨긴 수" \
    "$(nq "(lambda R: (R['hidden'], R['hidden_experiment']))(M.runs(days='all', exp=$e, dead=$d, now=now))")" \
    "(${rest%|*}, ${rest#*|})"
  check "T19 exp=$e dead=$d 에서 실험 런은 exp 로만, 버려진 런은 dead 로만 보인다" \
    "$(nq "(lambda ids: [i in ids for i in ('exp-run', 'exp-dead', 'cache-dead')])([r['id'] for r in M.runs(days='all', exp=$e, dead=$d, now=now)['runs']])")" \
    "[$e, $( [ "$e" = True ] && [ "$d" = True ] && printf True || printf False ), $d]"
done
check "T19 실험 base 는 exp=0 의 bases 에 없고 exp=1 에 있다" \
  "$(nq "[any('/cc-cmds/exp/' in b for b in M.runs(days='all', exp=x, now=now)['bases']) for x in (False, True)]")" "[False, True]"
check "T19 실험 런의 비용은 exp=1 일 때만 합계에 든다" \
  "$(nq "[round(M.runs(days='all', exp=x, now=now)['totals']['period_usd'] - M.runs(days='all', now=now)['totals']['period_usd'], 6) for x in (False, True)]")" \
  "[0.0, 7.0]"
check "T19 base 없는 런이 섞여도 by_base 에 열쇠 - 가 있다" \
  "$(nq "'-' in M.runs(days='all', dead=True, now=now)['totals']['by_base']")" "True"
# The one hidden run of that base is its reclaimed rec-pend; nx-shell, outside
# every base, is not counted.
check "T19 고른 레포 밖의 런은 어느 숨긴 수에도 들지 않는다" \
  "$(nq "(lambda R: (R['hidden'], R['hidden_experiment']))(M.runs(days='all', base='$NB', now=now))")" "(1, 0)"

# T20 — results.
check "T20 결과 분류 (다섯 꼴, 알 수 없는 줄, 파생 종단, 무효화가 붙은 P0 잔존)" \
  "$(nq "[(r['id'], r['result']['class'], r['result']['label']) for r in M.runs(days='all', now=now)['runs'] if r['id'].startswith('res-')]" \
     | pyq -c 'import ast,sys; print(sorted(ast.literal_eval(sys.stdin.read())))')" \
  "[('res-bd', '경계', '경계 마감'), ('res-derived', '파생 종단', None), ('res-ok', '종료 조건 성립', None), ('res-p0', 'P0 잔존', None), ('res-q', '질의 잔여', None), ('res-unk', '미상', None), ('res-void', '무효화', None)]"
check "T20 결과의 line 은 done 첫 줄 원문이다" \
  "$(row_of res-bd 'r["result"]["line"]' all)" "['2026-10-02T00:00:00Z 종단 — 경계 마감 · 근거 g']"

# T21 — the day's cost and the display zone.
check "T21 KST 자정 앞뒤의 누적 차이가 오늘 쓴 비용이다" \
  "$(nq "(lambda R: (R['totals']['today_usd'], R['today'], R['tz_label'], R['tz_offset_s'], R['runs'][0]['ended_day']))(M.runs(days='all', base='$TB', now=now))" '' 2026-10-10T20:00:00Z)" \
  "(4.0, '2026-10-11', 'KST', 32400, '2026-10-10')"
check "T21 UTC 로 두면 자정과 날짜가 함께 옮겨진다" \
  "$(nq "(lambda R: (R['totals']['today_usd'], R['today'], R['tz_label'], R['tz_offset_s'], R['runs'][0]['ended_day']))(M.runs(days='all', base='$TB', now=now))" UTC 2026-10-10T20:00:00Z)" \
  "(7.0, '2026-10-10', 'UTC', 0, '2026-10-09')"
check "T21 상세 응답 머리의 tz_offset_s" \
  "$(nq "M.detail('tz-run', now=now)['tz_offset_s']" UTC)·$(nq "M.detail('tz-run', now=now)['tz_offset_s']" '')" "0·32400"

# T22 — every value of the zone table, against the shell's own reading.
dtz_shell() {
  # dtz_shell [<value>] — `cc_display_tz_load`'s two values; no argument leaves it unset.
  if [ "$#" -eq 0 ]; then
    env -u CC_CMDS_AUTOPILOT_TZ bash -c '. "$1"; cc_display_tz_load; printf "%s %s" "$CC_DTZ_OFF" "$CC_DTZ_LABEL"' _ "$ORCH/display-tz.sh"
  else
    CC_CMDS_AUTOPILOT_TZ="$1" bash -c '. "$1"; cc_display_tz_load; printf "%s %s" "$CC_DTZ_OFF" "$CC_DTZ_LABEL"' _ "$ORCH/display-tz.sh"
  fi
}
dtz_port() {
  if [ "$#" -eq 0 ]; then
    env -u CC_CMDS_AUTOPILOT_TZ PYTHONDONTWRITEBYTECODE=1 python3 "$ORCH/dashboard_read.py" display-tz
  else
    PYTHONDONTWRITEBYTECODE=1 python3 "$ORCH/dashboard_read.py" display-tz "$1"
  fi
}
check "T22 시간대 없음 — 포트" "$(dtz_port)" "32400 KST"
check "T22 시간대 없음 — 셸과 같다" "$(dtz_port)" "$(dtz_shell)"
NL_VALUE=$(printf -- '-05:30\nx'); NL_VALUE=${NL_VALUE%x}
WIDE_VALUE=$(printf -- '-\331\240\331\245:\331\243\331\240')
for t in "|32400 KST" "utc|0 UTC" "Z|0 UTC" "+09:00|32400 KST" "+00:00|0 UTC" "-05:30|-19800 UTC-05:30" \
         "+15:00|32400 KST" "Asia/Seoul|32400 KST" "+0900|32400 KST" "+9|32400 KST" \
         "-12:00|-43200 UTC-12:00" "+14:00|50400 UTC+14:00" "+05:59|21540 UTC+05:59" \
         "-12:01|32400 KST" "+14:01|32400 KST" "+05:60|32400 KST" "NL|32400 KST" "WIDE|32400 KST"; do
  v=${t%%|*}; want=${t#*|}; label="$v"
  case "$v" in NL) v="$NL_VALUE"; label='-05:30 + 개행' ;; WIDE) v="$WIDE_VALUE"; label='ASCII 가 아닌 숫자의 -05:30' ;; esac
  check "T22 시간대 '$label' — 포트" "$(dtz_port "$v")" "$want"
  check "T22 시간대 '$label' — 셸과 같다" "$(dtz_port "$v")" "$(dtz_shell "$v")"
done

# T23 — steps, from plan steps and `stage-result` rows in both writers' shapes.
STEPS=$(nq "[(s['id'], s['kind'], s['status'], s['attempts'], s['end_class']) for s in M.detail('nb-anchor', now=now)['steps']]")
check "T23 스텝 진행 (park 뒤 완료, S2 와 재수렴, 드라이버 이름만, 시도 없음, 세그먼트 두 꼴, .kind=review)" "$STEPS" \
  "[('D1', 'design', '끝남', 2, '정상 완료'), ('AU', 'reconverge', '실패', 2, '외부 종료'), ('SP', 'split', '끝남', 1, '정상 완료'), ('V1', None, '대기', 0, None), ('I1', 'implement', '끝남', 3, '정상 완료'), ('R1', 'review', '도는 중', 3, None)]"
check "T23 세그먼트가 두 스텝에 자식으로 달린다" \
  "$(nq "[(s['id'], s['segments']) for s in M.detail('nb-anchor', now=now)['steps'] if s['segments']]")" \
  "[('I1', [{'id': 'A', 'status': '끝남', 'attempts': 2, 'live': None}, {'id': 'B', 'status': '끝남', 'attempts': 1, 'live': None}]), ('R1', [{'id': 'A', 'status': '도는 중', 'attempts': 3, 'live': {'seg': 'A', 'attempt': '4', 'nth': 4, 'start': 1790854200}}, {'id': 'B', 'status': '끝남', 'attempts': 0, 'live': None}])]"
check "T23 도는 시도는 timeline 의 마지막 항목 하나이고 감독 로그 첫 줄이 시작이다" \
  "$(nq "(lambda tl: ([t['live'] for t in tl].count(True), tl[-1]['live'], [(t['end'], t['end_src'], t['attempt'], t['seg'], t['step'], t['start'], t['start_src'], t['class'], t['usd']) for t in tl if t['live']]))(M.detail('nb-anchor', now=now)['timeline'])")" \
  "(1, True, [(None, '없음', '4', 'A', 'R1', 1790854200, 'sup', None, None)])"
check "T23 도는 R1 의 시작은 도는 시도의 시작이고 끝과 종단 부류는 비어 있다" \
  "$(nq "[(s['started'], s['ended'], s['end_class'], s['live']) for s in M.detail('nb-anchor', now=now)['steps'] if s['id'] == 'R1']")" \
  "[(1790854200, None, None, [{'seg': 'A', 'attempt': '4', 'nth': 4, 'start': 1790854200}])]"
check "T23 끝난 항목의 step 은 그 결과 행을 센 스텝이다" \
  "$(nq "[(t['stage'], t['kind'], t['seg'], t['step']) for t in M.detail('nb-anchor', now=now)['timeline'] if not t['live'] and t['kind'] in ('implement', 'design')]")" \
  "[('D1', 'design', None, 'D1'), ('D1', 'design', None, 'D1'), ('A', 'implement', 'A', 'I1'), ('B', 'implement', 'B', 'I1')]"
check "T23 비용 불명 수는 도는 시도를 세지 않는다" \
  "$(nq "(M.detail('nb-anchor', now=now)['cost']['unknown'], M.detail('nb-anchor', now=now)['cost']['external_end'])")" "(1, 1)"
check "T23 시작을 모르는 도는 시도는 start 가 null 이고 그 스텝의 started 도 null 이다" \
  "$(nq "(lambda d: ([(t['stage'], t['start'], t['start_src'], t['step']) for t in d['timeline'] if t['live']], [(s['id'], s['started'], s['ended'], s['end_class'], [e['nth'] for e in s['live']]) for s in d['steps'] if s['live']]))(M.detail('nb-two', now=now))")" \
  "([('A', None, '없음', 'R1')], [('R1', None, None, None, [2])])"
check "T23 같은 실행 버전의 결과 행이 이미 있는 이름은 도는 시도 항목이 없다" \
  "$(nq "[t['stage'] for t in M.detail('nb-two', now=now)['timeline'] if t['live'] and t['stage'] == 'B']")" "[]"
check "T23 스텝의 시작·끝·비용은 시도에서 온다" \
  "$(nq "[(s['id'], s['ended'], s['usd']) for s in M.detail('nb-anchor', now=now)['steps'] if s['id'] in ('D1', 'I1')]")" \
  "[('D1', 1790820000, 2.0), ('I1', 1790845200, 1.75)]"
check "T23 implement 스텝이 둘이면 implement 시도는 어느 스텝에도 달리지 않는다" \
  "$(nq "[(s['id'], s['attempts']) for s in M.detail('nb-two', now=now)['steps']]")" "[('I1', 0), ('I2', 0), ('R1', 1)]"
check "T23 now 는 살아 있는 스테이지의 이름·종류·시도다" \
  "$(row_of nb-anchor 'r["now"]' all)" "[{'stage': 'A', 'kind': 'review', 'attempt': '4', 'blocked': None}]"
check "T23 timeline 항목 모양이 그대로다" \
  "$(nq "sorted(set(k for t in M.detail('nb-anchor', now=now)['timeline'] for k in t))")" \
  "['attempt', 'class', 'duration_s', 'end', 'end_src', 'kind', 'live', 'rc', 'reattach', 'seg', 'shift', 'stage', 'start', 'start_src', 'step', 'usd']"

# T24 — the cost breakdowns, each summing to the run's total.
check "T24 by_step (세그먼트 reconverge 비용은 기타)" \
  "$(nq "sorted((k, round(v, 6)) for k, v in M.detail('nb-anchor', now=now)['cost']['by_step'].items())")" \
  "[('AU', 1.0), ('D1', 2.0), ('I1', 1.75), ('R1', 1.25), ('SP', 0.5), ('기타', 0.5)]"
check "T24 세 분해의 합이 각각 usd 와 같다" \
  "$(nq "(lambda c: [round(sum(c[k].values()) - c['usd'], 6) for k in ('by_step', 'by_kind', 'by_segment')])(M.detail('nb-anchor', now=now)['cost'])")" \
  "[0.0, 0.0, 0.0]"
check "T24 by_segment" \
  "$(nq "sorted((k, round(v, 6)) for k, v in M.detail('nb-anchor', now=now)['cost']['by_segment'].items())")" \
  "[('A', 3.5), ('기타', 3.5)]"

# T25 — judgments: two judgments, four automatic answers (a stage's own ladder
# freeze among them) and one automatic resolution; the execution row quoting
# `kind=judgment` and a person's answer are not among them.
check "T25 자율 판단 일곱 항목과 각 at" \
  "$(nq "[(j['source'], j['at'], j['결정'], j['해소 승인']) for j in M.detail('nb-anchor', now=now)['judgments']['items']]")" \
  "[('판단', None, '채택', '-'), ('판단', 1790830800, '채택', 'J1'), ('자동 답', 1790834400, '좌석 실행', None), ('자동 답', 1790838000, '재시도', None), ('자동 답', 1790845200, '재수렴', None), ('자동 답', 1790846100, '잔여로 두고 동결', None), ('자동 해소', 1790848800, '보류', 'K1')]"
check "T25 판단 부류별 개수" "$(nq "M.detail('nb-anchor', now=now)['judgments']['by_class']")" "{'감사-발견': 1, '잔여-항목': 1}"

# T26 — reviews, links and PRs.
check "T26 리뷰 사이클 (옛 행의 빈 필드는 null)" \
  "$(nq "M.detail('nb-anchor', now=now)['reviews']")" \
  "[{'seg': 'A', 'cycles': [{'사이클': '1', 'P0': 1, 'P1': 2, '모드': '전체', '리뷰 종결': '수정', '리포트 경로': '/r/a1.md'}, {'사이클': '2', 'P0': 0, 'P1': 0, '모드': '확인', '리뷰 종결': None, '리포트 경로': None}]}]"
check "T26 PR 주소 (레포= 우선, 단일 대상 슬러그)" "$(row_of nb-anchor 'r["prs"]' all)" \
  "[[{'seg': 'A', 'number': 11, 'url': 'https://github.com/Other/repo/pull/11'}, {'seg': 'B', 'number': 12, 'url': 'https://github.com/Nharu/cc-cmds/pull/12'}]]"
check "T26 슬러그를 정할 수 없거나 꼴이 아니면 url 이 null 이다" \
  "$(row_of nb-two '[p["url"] for p in r["prs"]]' all)" "[[None, None]]"
check "T26 PR 은 segment·checks·원격 판독 행에서 모이고 레포는 checks 슬러그·워크트리 대응·입양 워크트리로 정해진다" \
  "$(row_of nb-multi '[(p["seg"], p["number"], p["url"]) for p in r["prs"]]' all)" \
  "[[('A', 31, 'https://github.com/Own/cc-cmds/pull/31'), ('D', 35, 'https://github.com/Own/cc/pull/35'), ('B', 32, 'https://github.com/Other/b/pull/32'), ('C', 33, 'https://github.com/Own/cc/pull/33'), ('C', 34, 'https://github.com/Own/cc/pull/34'), ('-', 36, 'https://github.com/Own/cc/pull/36')]]"
check "T26 링크" \
  "$(nq "(lambda L: (L['branches'], L['design_doc'], L['report'], L['review_reports'], L['ledger'] == '$NBP/nb-anchor.md', L['manifest'] == '$NBP/nb-anchor.plan.md'))(M.detail('nb-anchor', now=now)['links'])")" \
  "([{'seg': 'A', 'branch': 'seg/a'}, {'seg': 'B', 'branch': 'seg/b'}], '/d/doc.md', '/d/report.md', [{'seg': 'A', 'cycle': '1', 'path': '/r/a1.md'}], True, True)"
check "T26 마감이 시각이면 epoch 이고 남은 초가 있다" \
  "$(row_of nb-anchor '(r["deadline"], r["deadline_left_s"] > 0, r["started_at"], r["elapsed_s"] > 0)' all)" \
  "[(4070908800, True, 1790812800, True)]"
check "T26 마감이 시각이 아니면 원문이고 남은 초는 null 이다" \
  "$(row_of nb-two '(r["deadline"], r["deadline_left_s"])' all)" "[('없음', None)]"
check "T26 마감 상태가 있음과 없음을 가르고, 매니페스트가 없으면 판독실패다" \
  "$(row_of nb-anchor 'r["deadline_state"]' all) $(row_of nb-two 'r["deadline_state"]' all) $(row_of need-dead '(r["deadline_state"], r["deadline"])' all)" \
  "['있음'] ['없음'] [('판독실패', None)]"

# T26b — the effective deadline: the manifest's `## 인가` line, its offset and
# the launch record's shift; a run with no deadline is told apart from one whose
# deadline does not read.
cat > "$WORK/dl.py" <<'PY'
import os, sys
import dashboard_read as m

work = sys.argv[1]
man, launch = os.path.join(work, "dl.plan.md"), os.path.join(work, "launch")
GOOD = "schema=cc-run-launch v1\nauthorized_at=2026-10-01T00:00:00Z\nlaunched_at=2026-10-01T00:10:00Z\nshift_s=600\nclass=사람\n"


def dl(auth, before="", rec=None):
    with open(man, "w", encoding="utf-8") as f:
        f.write("# 파이프라인 런 매니페스트 — dl\n\n%s## 인가\n\n%s\n## 뒤\n\n**벽시계 마감**: 2001-01-01T00:00:00Z\n" % (before, auth))
    if os.path.lexists(launch):
        os.remove(launch)
    if rec is not None:
        with open(launch, "w", encoding="utf-8") as f:
            f.write(rec)
    return m.effective_deadline(work, man)


line = "**벽시계 마감**: %s\n"
for name, got in (
        ("zulu", dl(line % "2099-01-01T00:00:00Z")),
        ("offset", dl(line % "2099-01-01T09:00:00+09:00")),
        ("launch", dl(line % "2099-01-01T00:00:00Z", rec=GOOD)),
        ("launch-bad", dl(line % "2099-01-01T00:00:00Z", rec=GOOD.replace("shift_s=600", "shift_s=-1"))),
        ("none", dl(line % "없음")),
        ("none-paren", dl(line % "(없음)")),
        ("no-line", dl("")),
        ("outside", dl("", before="## 앞\n\n**벽시계 마감**: 2099-01-01T00:00:00Z\n\n")),
        ("garbage", dl(line % "내일 아침")),
        ("bad-offset", dl(line % "2099-01-01T00:00:00+0900")),
        ("no-offset", dl(line % "2099-01-01T00:00:00")),
        ("no-such-day", dl(line % "2099-02-30T00:00:00Z")),
        ("no-manifest", m.effective_deadline(work, os.path.join(work, "no-such.md")))):
    print(name, got[0], got[1])
PY
mkdir -p "$WORK/dl"
check "T26b 유효 마감 — 오프셋·개시 이동은 더하고, 없음과 판독실패를 가른다" \
  "$(cd "$ORCH" && PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$ORCH" python3 "$WORK/dl.py" "$WORK/dl" 2>&1)" \
"zulu 있음 4070908800
offset 있음 4070908800
launch 있음 4070909400
launch-bad 판독실패 2099-01-01T00:00:00Z
none 없음 없음
none-paren 없음 (없음)
no-line 없음 None
outside 없음 None
garbage 판독실패 내일 아침
bad-offset 판독실패 2099-01-01T00:00:00+0900
no-offset 판독실패 2099-01-01T00:00:00
no-such-day 판독실패 2099-02-30T00:00:00Z
no-manifest 판독실패 None"

# T27 — line numbers.
check "T27 계보=B: 자율 승인 행이 섞여도 상태 토큰이 같다" \
  "$(nq "(lambda s: len(s) == 2 and s['lin-with'] == s['lin-without'])(dict((r['id'], (r['state'], r['band'], r['attention'])) for r in M.runs(days='all', dead=True, now=now)['runs'] if r['id'].startswith('lin-')))")" "True"
check "T27 그 행은 judgments 에 들지 않는다" "$(nq "M.detail('lin-with', now=now)['judgments']['items']")" "[]"
check "T27 timeline 이 줄 번호를 더하기 전과 같다" \
  "$(nq "json.dumps(M.detail('tl-run', now=now)['timeline'], ensure_ascii=False, sort_keys=True)")" \
  '[{"attempt": "1", "class": "정상 완료", "duration_s": null, "end": 1790816400, "end_src": "cost", "kind": "design", "live": false, "rc": 0, "reattach": null, "seg": null, "shift": null, "stage": "D1", "start": null, "start_src": "없음", "step": null, "usd": 1.0}, {"attempt": "1", "class": "정상 완료", "duration_s": null, "end": 1790820000, "end_src": "cost", "kind": null, "live": false, "rc": 0, "reattach": null, "seg": "A", "shift": null, "stage": "S4", "start": null, "start_src": "없음", "step": null, "usd": 2.5}, {"attempt": "2", "class": "외부 종료", "duration_s": null, "end": null, "end_src": "없음", "kind": "review", "live": false, "rc": 1, "reattach": null, "seg": "A", "shift": null, "stage": "A", "start": null, "start_src": "없음", "step": null, "usd": null}]'
LN="$WORK/ln/ln-run"; mkdir -p "$LN"; halt_rec "$LN/halt/S1.md" "되돌림 질문" ""
check "T27 원장을 나눠 읽어도 되돌림 판정이 한 번에 읽은 것과 같다" \
  "$(cd "$ORCH" && pyq -c '
import os, sys
import dashboard_read as m
rd = sys.argv[1]; lp = os.path.join(rd, "L.md")
with open(lp, "w") as f:
    f.write("# 파이프라인 런 보고서\n\n- `segment` | id=S1 | 상태=실행중\n- `중단 답` | 중단 기록=%s/halt/S1.md | 선택지=재시도\n" % rd)
led = m.Ledger(lp); led.refresh()
n = lambda L: len(m.unanswered_halt_records(rd, L.numbered()))
a = n(led)
with open(lp, "a") as f:
    f.write("- `blocked` | 스코프=cone | 원인=막힘 | 막힌 답 줄=4")
led.refresh(); b = n(led)
with open(lp, "a") as f:
    f.write("\n")
led.refresh(); c = n(led)
whole = m.Ledger(lp); whole.refresh()
print(a, b, c, n(whole))' "$LN")" "0 0 1 1"
check "T27 그 판정이 셸과 같다" \
  "$(bash -c '. "$1"; cc_unanswered_halts "$2" "$2/L.md"' _ "$LIVENESS" "$LN")" "1"

# T27b — a record with no option that a later attempt of its key passed, and
# one a person answered, leave the dashboard's unanswered list; one whose next
# attempt only crashed stays, and so does a record with options a later attempt
# of its key passed: it waits for a person's answer, not for the next attempt.
LA="$WORK/la/la-run"; mkdir -p "$LA"
halt_rec_noopt "$LA/halt/A#1.md" "자동 처리 질문"
halt_rec "$LA/halt/B#1.md" "답한 질문" ""
halt_rec "$LA/halt/C#1.md" "남는 질문" ""
halt_rec "$LA/halt/D#1.md" "사람 몫 질문" ""
check "T27b 선택지 없는 기록은 다음 시도가 지나면 빠지고 사람 몫 선택지 기록은 남는다" \
  "$(cd "$ORCH" && pyq -c '
import os, sys
import dashboard_read as m
rd = sys.argv[1]; lp = os.path.join(rd, "L.md")
with open(lp, "w") as f:
    f.write("# 파이프라인 런 보고서\n\n"
            "- `stage-result` | 스테이지=A | 실행 버전=2 | 세션 id=s2 | 종단 부류=정상 완료\n"
            "- `중단 답` | 중단 기록=%s/halt/B#1.md | 선택지=재시도\n"
            "- `stage-result` | 스테이지=C | 실행 버전=2 | 세션 id=c2 | 종단 부류=크래시\n"
            "- `stage-result` | 스테이지=D | 실행 버전=2 | 세션 id=d2 | 종단 부류=정상 완료\n" % rd)
led = m.Ledger(lp); led.refresh()
print(" ".join(sorted(os.path.basename(r[0] if isinstance(r, tuple) else r) for r in m.unanswered_halt_records(rd, led.numbered()))))' "$LA")" "C#1.md D#1.md"
check "T27b 그 수가 셸과 같다" \
  "$(bash -c '. "$1"; cc_unanswered_halts "$2" "$2/L.md"' _ "$LIVENESS" "$LA")" "2"

# T27c — the copy of an earlier run's approval leaves the list once a `승인
# 이월` row with `결과=들임` names it; a row that brought nothing in answers no
# record.
LC="$WORK/lc/lc-run"; mkdir -p "$LC"
halt_rec "$LC/halt/S2P#approved-x-v.md" "이월한 질문" ""
halt_rec "$LC/halt/S2P#1.md" "남는 질문" ""
check "T27c 들임 행이 가리키는 승인 사본은 빠지고 못 들임 행의 기록은 남는다" \
  "$(cd "$ORCH" && pyq -c '
import os, sys
import dashboard_read as m
rd = sys.argv[1]; lp = os.path.join(rd, "L.md")
with open(lp, "w") as f:
    f.write("# 파이프라인 런 보고서\n\n"
            "- `승인 이월` | 세그먼트=- | 스테이지=S2P | 판정 부류=시각-판정 | 결과=들임 | 중단 기록=%s/halt/S2P#approved-x-v.md | 선택지=승인 | 답한 주체=사람 | 출처 런=x\n"
            "- `승인 이월` | 세그먼트=- | 스테이지=S2P | 판정 부류=디자인-시스템-판정 | 결과=못 들임 | 까닭=다이제스트 다름 | 출처 런=x | 출처 기록=x/halt/S2P#1.md\n" % rd)
led = m.Ledger(lp); led.refresh()
print(" ".join(sorted(os.path.basename(r[0] if isinstance(r, tuple) else r) for r in m.unanswered_halt_records(rd, led.numbered()))))' "$LC")" "S2P#1.md"
check "T27c 그 수가 셸과 같다" \
  "$(bash -c '. "$1"; cc_unanswered_halts "$2" "$2/L.md"' _ "$LIVENESS" "$LC")" "1"

# T27d — an evidence request about a parked segment's clauses leaves the list
# when the segment resumes, and a ledger read in parts says so on the pass that
# brings the resuming row.
LW="$WORK/lw/lw-run"; mkdir -p "$LW"; halt_rec "$LW/halt/shift/clause-C1#1.md" "묶은 근거 요청" ""
check "T27d 재개 행이 붙으면 묶은 근거 요청이 빠지고 나눠 읽어도 같다" \
  "$(cd "$ORCH" && pyq -c '
import os, sys
import dashboard_read as m
rd = sys.argv[1]; lp = os.path.join(rd, "L.md")
with open(lp, "w") as f:
    f.write("# 파이프라인 런 보고서\n\n- `segment` | id=S1 | 상태=park\n"
            "- `blocked` | 스코프=cone | 원인=막힘 | 앵커 세그먼트=clause-C1 | 중단 기록=%s/halt/shift/clause-C1#1.md | 기록 다이제스트=abc | 묶인 절=C1,C2 | park 세그먼트=S1 | prev=0\n" % rd)
led = m.Ledger(lp); led.refresh()
n = lambda L: len(m.unanswered_halt_records(rd, L.numbered()))
a = n(led)
with open(lp, "a") as f:
    f.write("- `segment` | id=S1 | PR=7\n")
led.refresh(); b = n(led)
with open(lp, "a") as f:
    f.write("- `segment` | id=S1 | 상태=실행중\n- `segment` | id=S1 | 상태=park\n")
led.refresh(); c = n(led)
whole = m.Ledger(lp); whole.refresh()
print(a, b, c, n(whole))' "$LW")" "1 1 0 0"
check "T27d 그 판정이 셸과 같다" \
  "$(bash -c '. "$1"; cc_unanswered_halts "$2" "$2/L.md"' _ "$LIVENESS" "$LW")" "0"

# T30 — the seat: a waiting run needs a person only while a session its lineage
# names has a live snapshot. These runs sit in a run root of their own, so the
# counts T19 asserts do not move.
XDG_STATE_HOME="$WORK/sx"
SXR="$XDG_STATE_HOME/cc-cmds/run"
mkdir -p "$SXR"
for id in seat-on seat-off seat-two seat-boot seat-nolin; do
  fx_mkrun "$id"; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 5; fx_approval A1 대기
done
seat_line "$SXR/seat-on" sid-on; seat_snap sid-on
seat_line "$SXR/seat-off" sid-off
seat_line "$SXR/seat-two" sid-gone; seat_line "$SXR/seat-two" sid-back; seat_snap sid-back
# A snapshot last active at epoch 1000 s: before any boot time a case passes
# above 1000, after any it passes below.
seat_line "$SXR/seat-boot" sid-boot; seat_snap sid-boot 1000000
fx_mkrun seat-dead; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 7200
halt_rec "$FX_RUN_DIR/halt/S1#1.md" "버려진 런의 질문" ""
seat_line "$FX_RUN_DIR" sid-dead; seat_snap sid-dead
XDG_STATE_HOME="$NX"

sx_row() {
  # sx_row <run-id> <expression over r> — one row of the seat root's list, every run shown.
  nq "[($2) for r in m.Model(root='$SXR').runs(days='all', dead=True, exp=True, now=now)['runs'] if r['id'] == '$1']"
}
check "T30 활성 스냅샷이 있는 좌석의 승인대기 런은 need 다" \
  "$(sx_row seat-on '(r["state"], r["attention"], r["hidden"], r["seat_active"])')" "[('승인대기', 'need', False, True)]"
check "T30 스냅샷이 없는 좌석의 승인대기 런은 dead·숨김이다" \
  "$(sx_row seat-off '(r["state"], r["attention"], r["hidden"], r["seat_active"])')" "[('승인대기', 'dead', True, False)]"
# The boot filter is off on a host that is not macOS, so the counts read the
# same on every host.
check "T30 좌석 없는 대기 런은 hidden 과 hidden_no_seat 에 함께 세이고 기본 목록에 없다 (버려짐은 hidden 에만)" \
  "$(ORCH_HOST_OS=Linux nq "(lambda R: (R['hidden'], R['hidden_no_seat'], sorted(r['id'] for r in R['runs'])))(m.Model(root='$SXR').runs(days='all', now=now))")" \
  "(3, 2, ['seat-boot', 'seat-on', 'seat-two'])"
check "T30 dead=True 면 좌석 없는 대기 런이 목록에 나온다" \
  "$(nq "'seat-off' in [r['id'] for r in m.Model(root='$SXR').runs(days='all', dead=True, now=now)['runs']]")" "True"
check "T30 계보의 뒤 세션만 스냅샷이 있어도 need 다" \
  "$(sx_row seat-two '(r["attention"], r["seat_active"])')" "[('need', True)]"
check "T30 버려짐 런은 살아 있는 스냅샷이 있어도 dead·숨김이다" \
  "$(sx_row seat-dead '(r["state"], r["attention"], r["hidden"], r["seat_active"])')" "[('버려짐', 'dead', True, True)]"
check "T30 부팅 시각보다 이른 스냅샷은 비활성이고 늦은 스냅샷은 활성이다" \
  "$(nq "(lambda M2: (M2.discover(), [(M2.evaluate(M2.find('seat-boot'), m.ProcTable(), now, seats=m.SeatTable(boot=b)))['attention'] for b in (2000, 999)])[1])(m.Model(root='$SXR'))")" \
  "['dead', 'need']"
check "T30 부팅 시각이 없으면 거름을 건너뛴다" \
  "$(nq "m.SeatTable(boot=None).seat_active('$SXR/seat-boot')")" "True"
check "T30 스풀 루트가 없으면 승인대기 런은 need 이고 seat_active 는 None 이다" \
  "$(CC_CMDS_ATTENTION_ROOT="$WORK/nospool" sx_row seat-off '(r["attention"], r["seat_active"])')" "[('need', None)]"
check "T30 계보 파일이 없는 대기 런은 스풀이 있으면 비활성이다" \
  "$(sx_row seat-nolin '(r["attention"], r["seat_active"])')" "[('dead', False)]"
check "T30 상세 summary 에도 같은 attention·hidden·seat_active 가 실린다" \
  "$(nq "(lambda s: (s['attention'], s['hidden'], s['seat_active']))(m.Model(root='$SXR').detail('seat-off', now=now)['summary'])")" \
  "('dead', True, False)"

# T31 — a dispatch wait shows its cause: the group comes from the `근거` of the
# last `stage-wait` row of the marker's lineage, and the end information from
# that row's `까지` and `호스트`. These runs sit in a run root of their own, and
# the wake reading is taken off the host seam so a marker refreshed seconds ago
# is fresh on any machine.
XDG_STATE_HOME="$WORK/wx"
WXR="$XDG_STATE_HOME/cc-cmds/run"
mkdir -p "$WXR"
wx_waiter() {
  # wx_waiter <key> <계보> — a fresh marker held by a live process, in the shape
  # `scripts/test-liveness-agreement.sh` gives its `ag_waiter`.
  local pid fp
  wait_holder >/dev/null 2>&1 &
  pid=$!
  FX_PIDS="${FX_PIDS:-}$pid "
  fp=$(LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')
  printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=%s\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=1\n' \
    "$pid" "$fp" "$2" "$(( $(date -u +%s) - 5 ))" > "$FX_RUN_DIR/$1.waiting"
}
wx_wait() {
  # wx_wait <계보> <근거> <까지> <호스트> — one `stage-wait` row in the gate's field order.
  fx_row 'stage-wait' "계보=$1" '그룹=-' '계정=-' "까지=$3" '비용=-' '비용 출처=-' "근거=$2" "호스트=$4" \
    '기록 시각=2026-11-17T17:05:49Z'
}
for id in wc-host wc-acct wc-norow wc-odd wc-last wc-drv wc-nolin wc-nocell; do
  fx_mkrun "$id"; fx_ledger_path; fx_segment W1 실행중; fx_heartbeat 0 5
done
FX_RUN_DIR="$WXR/wc-host"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 'B:W1#1'; wx_wait 'B:W1#1' host-saturated - '포화 ratio=8823 ncpu=18 표본=2026-11-17T17:44:50Z'
FX_RUN_DIR="$WXR/wc-acct"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 'B:W1#1'; wx_wait 'B:W1#1' group-exhausted 2026-11-18T03:00:00Z -
FX_RUN_DIR="$WXR/wc-norow"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 'B:W1#1'; wx_wait 'B:W1#2' host-saturated - -
FX_RUN_DIR="$WXR/wc-odd"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 'B:W1#1'; wx_wait 'B:W1#1' no-such-reason - -
FX_RUN_DIR="$WXR/wc-last"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 'B:W1#1'
wx_wait 'B:W1#1' host-saturated - '포화 ratio=8823 ncpu=18 표본=2026-11-17T17:44:50Z'
wx_wait 'B:W1#1' group-exhausted 2026-11-18T03:00:00Z -
FX_RUN_DIR="$WXR/wc-drv"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 'I1#2'; wx_wait 'I1#2' lease-lock-busy - -
FX_RUN_DIR="$WXR/wc-nolin"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 ''; wx_wait 'B:W1#1' host-saturated - -
FX_RUN_DIR="$WXR/wc-nocell"; FX_LEDGER="$FX_RUN_DIR/fixture-ledger.md"
wx_waiter W1 'B:W1#1'; fx_row 'stage-wait' '계보=B:W1#1' '그룹=-' '까지=-' '호스트=-'
XDG_STATE_HOME="$NX"

wx_row() {
  # wx_row <run-id> <expression over w> — the run's waiting items, every run shown.
  ORCH_HOST_OS=Linux nq "[[($2) for w in r['waiting']] for r in m.Model(root='$WXR').runs(days='all', dead=True, exp=True, now=now)['runs'] if r['id'] == '$1']"
}
WX_LEAVE=$(sed -n 's/^readonly FLEET_HOST_LEAVE_PERMILLE=\([0-9][0-9]*\).*/\1/p' "$ORCH/fleet.sh")
check "T31 호스트 포화 대기는 갈래·문구·근거와 부하·코어·표본·해제 문턱을 싣는다 (C1)" \
  "$(wx_row wc-host '(w["kind"], w["text"], w["reason"], w["until"], w["host"])')" \
  "[[('호스트 포화', '호스트 포화 대기', 'host-saturated', None, {'ratio_permille': 8823, 'ncpu': 18, 'sampled_at': 1794937490, 'leave_permille': $WX_LEAVE})]]"
check "T31 해제 문턱은 fleet.sh 선언에서 읽은 값이다" "$WX_LEAVE" "1500"
check "T31 계정 한도 대기는 까지 를 epoch 로 싣고 host 는 없다 (C2)" \
  "$(wx_row wc-acct '(w["kind"], w["text"], w["reason"], w["until"], w["host"])')" \
  "[[('계정 한도', '계정 한도 대기', 'group-exhausted', 1794970800, None)]]"
check "T31 같은 계보의 행이 없으면 원인 미상이고 근거는 None 이다 (C3)" \
  "$(wx_row wc-norow '(w["kind"], w["text"], w["reason"], w["until"], w["host"])')" \
  "[[('원인 미상', '원인 미상 대기', None, None, None)]]"
check "T31 닫힌 어휘 밖 근거는 원인 미상이고 원값을 싣는다 (C3)" \
  "$(wx_row wc-odd '(w["kind"], w["reason"])')" "[[('원인 미상', 'no-such-reason')]]"
check "T31 같은 계보의 마지막 행이 원인이다" \
  "$(wx_row wc-last '(w["kind"], w["reason"], w["until"], w["host"])')" "[[('계정 한도', 'group-exhausted', 1794970800, None)]]"
check "T31 B: 로 시작하지 않는 계보도 짝지어진다" \
  "$(wx_row wc-drv '(w["kind"], w["text"], w["reason"])')" "[[('차례·임대 대기', '차례·임대 대기', 'lease-lock-busy')]]"
check "T31 표지에 계보가 없으면 원인 미상이다" \
  "$(wx_row wc-nolin '(w["kind"], w["reason"])')" "[[('원인 미상', None)]]"
check "T31 행에 근거 칸이 없으면 원인 미상이다" \
  "$(wx_row wc-nocell '(w["kind"], w["reason"], w["host"])')" "[[('원인 미상', None, None)]]"
check "T31 대기 항목의 ref·since·returned 는 표지 이름·기준 시각·False 다" \
  "$(wx_row wc-host '(w["ref"], isinstance(w["since"], int), w["returned"])')" "[[('W1.waiting', True, False)]]"
check "T31 파견 대기만 있는 런은 사람을 기다리지 않는다" \
  "$(ORCH_HOST_OS=Linux nq "[r['attention'] == 'need' for r in m.Model(root='$WXR').runs(days='all', dead=True, exp=True, now=now)['runs'] if r['id'] == 'wc-host']")" "[False]"
WX_VOCAB=$(sed -n "s/^  local wait_reason=' \(.*\) '\$/\1/p" "$ORCH/run.sh" | tr ' ' '\n' | sort | tr '\n' ' ')
check "T31 갈래 매핑의 키 집합이 run.sh 의 wait_reason 어휘와 같다" \
  "$(nq "' '.join(sorted(m.WAIT_REASON_GROUP)) + ' '")" "$WX_VOCAB"
check "T31 run.sh 의 wait_reason 어휘를 읽었다" "$(printf '%s' "$WX_VOCAB" | wc -w | tr -d ' ')" "14"
check "T31 응답 어디에도 사용량 한도 종류가 없다" \
  "$(ORCH_HOST_OS=Linux nq "sum(1 for r in m.Model(root='$WXR').runs(days='all', dead=True, exp=True, now=now)['runs'] for w in r['waiting'] if w['kind'] == '사용량 한도')")" "0"
check "T31 여덟 런 모두 파견 대기 하나를 싣는다" \
  "$(ORCH_HOST_OS=Linux nq "sorted((r['id'], len(r['waiting'])) for r in m.Model(root='$WXR').runs(days='all', dead=True, exp=True, now=now)['runs'])")" \
  "[('wc-acct', 1), ('wc-drv', 1), ('wc-host', 1), ('wc-last', 1), ('wc-nocell', 1), ('wc-nolin', 1), ('wc-norow', 1), ('wc-odd', 1)]"
check "T31 상세의 waiting 도 같은 갈래를 싣는다" \
  "$(ORCH_HOST_OS=Linux nq "[w['kind'] for w in m.Model(root='$WXR').detail('wc-acct', now=now)['waiting']]")" "['계정 한도']"

# T32–T36 — a kept evaluation is reused only while nothing it read has moved,
# the detail finds its run without a full discovery, and the list and the
# detail compute under locks of their own. Every case holds the reusing model
# against one built with `reuse=False`, which evaluates afresh at every call.
# These runs sit in a run root of their own, beside a base with `.git` whose
# ledgers they write, so the base's other ledgers are reclaimed runs.
XDG_STATE_HOME="$WORK/rx"
RXR="$XDG_STATE_HOME/cc-cmds/run"
RB="$WORK/rxbase"; RBP="$RB/docs/pipeline-run"
mkdir -p "$RXR" "$RB/.git" "$RBP"
rx_run() { fx_mkrun "$1"; FX_LEDGER="$RBP/$1.md"; : > "$FX_LEDGER"; fx_ledger_path; }
rx_run rx-end;   fx_segment S1 머지됨; fx_heartbeat 600 600; fx_done
rx_run rx-dead;  fx_segment S1 실행중; fx_heartbeat 0 7200
rx_run rx-wait;  fx_segment S1 실행중; fx_heartbeat 0 5; fx_approval A1 대기
rx_run rx-run;   fx_segment S1 실행중; fx_heartbeat 0 5; fx_stage_live S1
rx_run rx-stall; fx_segment S1 실행중; fx_heartbeat 0 1800
rx_run rx-go;    fx_segment S1 실행중; fx_heartbeat 0 5; fx_shift_live
printf -- '# 파이프라인 런 보고서 — rx-rec\n\n- `segment` | id=R1 | 상태=머지됨 | prev=x\n' > "$RBP/rx-rec.md"
{
  printf -- '# 파이프라인 런 보고서 — rx-recw\n\n- `segment` | id=S1 | 상태=실행중 | prev=x\n'
  printf -- '- `승인` | 승인 id=Q1 | 상태=대기 | 대상=- | 절단점=경계 | 질문 문면=q | 답변 문면=- | 발행 시각=2026-10-01T00:00:00Z | 해소 시각=- | prev=x\n'
} > "$RBP/rx-recw.md"
fx_age_file "$RBP/rx-recw.md" 432000
for id in iv-led iv-done iv-man iv-clock; do rx_run "$id"; fx_segment S1 실행중; fx_heartbeat 0 7200; done
rx_run iv-halt;  fx_segment S1 머지됨; fx_done
rx_run iv-entry; fx_segment S1 실행중; fx_heartbeat 0 5; fx_approval A1 대기
# A dead stage whose `.start` is a live process's fingerprint: rewriting the pid
# file alone, in place, brings the stage back to life.
rx_run iv-pid;   fx_segment S1 실행중; fx_heartbeat 0 7200; fx_stage_dead S1
wait_holder >/dev/null 2>&1 &
RX_LIVE=$!
FX_PIDS="${FX_PIDS:-}$RX_LIVE "
LC_ALL=C ps -o lstart= -p "$RX_LIVE" 2>/dev/null | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//' > "$FX_RUN_DIR/S1.start"
# The process facts of these two come from a fake table: a stage pid and a
# member waiter's holder that no real process has.
rx_run iv-proc;  fx_segment S1 실행중; fx_heartbeat 0 7200
printf '4242420' > "$FX_RUN_DIR/S1.pid"; printf 'FP1' > "$FX_RUN_DIR/S1.start"
rx_run iv-wake;  fx_segment S1 실행중; fx_heartbeat 0 7200
printf '보유자=4242421\n지문=FPW\n기록자=게이트\n계보=B:S1#1\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=1\n' \
  "$(( $(date -u +%s) - 5 ))" > "$FX_RUN_DIR/S1.waiting"
rx_run iv-ps;    fx_segment S1 실행중; fx_heartbeat 0 7200; fx_stage_dead S1
# Abandoned runs a detached apply or a fleet marker brings back. Their `apply/`
# stands before the first evaluation, so a new record moves `apply/` alone.
for id in iv-sup iv-busy qk-sup qk-busy; do
  rx_run "$id"; fx_segment S1 실행중; fx_heartbeat 0 7200; mkdir -p "$FX_RUN_DIR/apply"
done
rx_run rx-gone;  fx_segment S1 머지됨; fx_done
mkdir -p "$RXR/rx-shell"
mkdir -p "$RXR/rx-empty"; : > "$RXR/rx-empty/ledger-path"
# T43 — runs of their own, since T33 has already moved the iv-* runs. qk-halt
# has its `halt/` before the first evaluation, so a new record moves `halt/`
# and not the run directory.
rx_run qk-led;   fx_segment S1 실행중; fx_heartbeat 0 7200
rx_run qk-entry; fx_segment S1 실행중; fx_heartbeat 0 5; fx_approval A1 대기
rx_run qk-halt;  fx_segment S1 머지됨; fx_done; mkdir -p "$FX_RUN_DIR/halt"
rx_run qk-pid;   fx_segment S1 실행중; fx_heartbeat 0 7200; fx_stage_dead S1
LC_ALL=C ps -o lstart= -p "$RX_LIVE" 2>/dev/null | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//' > "$FX_RUN_DIR/S1.start"
XDG_STATE_HOME="$NX"

cat > "$WORK/rx.py" <<'PY'
import json, os, shutil, sys, threading, time
import dashboard_read as m

root, live_pid = sys.argv[1], int(sys.argv[2])
NOW = int(time.time())
ALL = dict(days="all", dead=True, exp=True)


def say(label, cond, detail=""):
    print("%s\t%s\t%s" % ("ok" if cond else "bad", label, detail))


def js(o):
    return json.dumps(o, ensure_ascii=False, sort_keys=True, default=str)


def counted(model):
    """The ids `model` evaluated afresh, in order."""
    seen = []
    inner = model._evaluate

    def wrap(src, procs, now):
        seen.append(src.id)
        return inner(src, procs, now)

    model._evaluate = wrap
    return seen


class Fake:
    """A process table whose answers the case sets: rows None is a failed `ps`."""

    def __init__(self, rows, wake="0"):
        self.rows = rows
        self._wake = wake

    def exists(self, pid):
        return self.rows is not None and pid in self.rows

    def fingerprint(self, pid):
        return (self.rows or {}).get(pid, ("", ""))[1]

    fingerprint_utc = fingerprint

    def pgid(self, pid):
        return (self.rows or {}).get(pid, ("", ""))[0]

    def wake(self):
        return self._wake


def src_of(model, rid):
    model.discover()
    return model.find(rid)


# T32 — reuse returns what a fresh evaluation returns.
R = m.Model(root=root)
F = m.Model(root=root, reuse=False)
seen = counted(R)
first = R.runs(now=NOW, **ALL)
states = {r["id"]: r["state"] for r in first["runs"]}
want = {"rx-end": "종단", "rx-dead": "버려짐", "rx-wait": "승인대기", "rx-run": "도는중",
        "rx-stall": "정지경고", "rx-go": "진행중"}
say("T32 픽스처가 일곱 갈래 상태를 낸다",
    {k: states.get(k) for k in want} == want
    and states.get("rx-rec") in m.REUSABLE_STATES and states.get("rx-recw") in m.REUSABLE_STATES,
    js(states))
keep = sorted(k for k, s in states.items() if s in m.REUSABLE_STATES)
del seen[:]
second = R.runs(now=NOW, **ALL)
waits = {r["id"]: r["wait"] for r in first["runs"]}
say("T32 살아 있는 교대로 진행중인 런만 wait 에 판별을 싣는다",
    waits["rx-go"] == "직접작업" and all(waits[k] is None for k in ("rx-end", "rx-dead", "rx-wait", "rx-run", "rx-stall")),
    js(waits))
say("T32 둘째 목록 호출은 세 상태의 런을 다시 평가하지 않는다",
    not set(seen) & set(keep) and {"rx-end", "rx-dead", "rx-wait", "rx-rec", "rx-recw"} <= set(keep),
    "다시 평가=%s 재사용 대상=%s" % (sorted(seen), keep))
say("T32 둘째 목록 호출은 나머지 런을 새로 평가한다",
    {"rx-run", "rx-stall", "rx-go"} <= set(seen), js(sorted(seen)))
fresh = F.runs(now=NOW, **ALL)
say("T32 첫째·둘째 목록 응답이 새 평가와 바이트로 같다",
    js(first) == js(fresh) and js(second) == js(fresh))
for rid in ("rx-end", "rx-dead", "rx-wait", "rx-run", "rx-stall", "rx-go", "rx-rec", "rx-recw"):
    a1 = R.detail(rid, now=NOW)
    a2 = R.detail(rid, now=NOW)
    b = F.detail(rid, now=NOW)
    say("T32 %s 상세가 두 번 다 새 평가와 같다" % rid, js(a1) == js(b) and js(a2) == js(b))
say("T32 live_count 가 새 평가와 같다", R.live_count(now=NOW) == F.live_count(now=NOW))
for rid in ("rx-run", "rx-go", "rx-stall"):
    hb = m.mtime_s(os.path.join(root, rid, "watch.heartbeat"))
    got = [r["watch_age_s"] for r in second["runs"] if r["id"] == rid]
    say("T32 %s 의 watch_age_s 는 now - 심박 mtime 이다" % rid, got == [max(0, NOW - hb)], js(got))
hb = m.mtime_s(os.path.join(root, "rx-end", "watch.heartbeat"))
del seen[:]
later = [r["watch_age_s"] for r in R.runs(now=NOW + 50, **ALL)["runs"] if r["id"] == "rx-end"]
say("T32 재사용된 종단 런의 watch_age_s 는 그 호출의 now 로 센다",
    "rx-end" not in seen and later == [NOW + 50 - hb], js(later))


# T33 — anything an evaluation read that moves makes the next one fresh.
def case(label, rid, mutate=None, before=None, after=None, at=NOW):
    R = m.Model(root=root)
    seen = counted(R)
    src = src_of(R, rid)
    tb = before or m.ProcTable()
    R.evaluate(src, tb, NOW)
    R.evaluate(src, tb, NOW)
    say("T33 %s — 바뀌기 전에는 재사용된다" % label, seen.count(rid) == 1, js(seen))
    if mutate:
        mutate()
    ta = after or m.ProcTable()
    a = R.evaluate(src_of(R, rid), ta, at)
    say("T33 %s — 바뀐 뒤에는 새로 평가한다" % label, seen.count(rid) == 2, js(seen))
    F = m.Model(root=root, reuse=False)
    b = F.evaluate(src_of(F, rid), ta, at)
    say("T33 %s — 새 평가와 같다" % label, js(a) == js(b), "%s / %s" % (a["state"], b["state"]))


def run_path(rid, *names):
    return os.path.join(root, rid, *names)


def ledger_of(rid):
    with open(run_path(rid, "ledger-path")) as f:
        return f.read().strip()


def append(path, text):
    with open(path, "a") as f:
        f.write(text)


case("원장 행 추가", "iv-led",
     lambda: append(ledger_of("iv-led"), "- `segment` | id=S2 | 상태=머지됨 | prev=x\n"))


def halt():
    os.makedirs(run_path("iv-halt", "halt"), exist_ok=True)
    with open(run_path("iv-halt", "halt", "S1#1.md"), "w") as f:
        f.write("<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator -->\n"
                "**스킬**: implement-unattended\n**스텝**: Step 3 — 픽스처\n**분류**: gate-unanswerable\n"
                "**질문 문면**: 끝난 뒤 생긴 질문\n**선택지**:\n- `재시도` — 다시 돈다\n"
                "**추천**: `재시도`\n<!-- /cc-pipeline-halt v1 -->\n")


case("중단 기록 생성", "iv-halt", halt)
case("done 생성", "iv-done", lambda: append(run_path("iv-done", "done"), "종단 — 픽스처\n"))
case("런 디렉터리 새 항목", "iv-entry", lambda: append(run_path("iv-entry", "extra"), "x\n"))

pid_file = run_path("iv-pid", "S1.pid")
ino = os.stat(pid_file).st_ino


def rewrite_pid():
    with open(pid_file, "r+") as f:
        f.seek(0)
        f.truncate()
        f.write(str(live_pid))


case("pid 파일 제자리 재작성", "iv-pid", rewrite_pid)
say("T33 pid 파일은 같은 inode 로 다시 쓰였다", os.stat(pid_file).st_ino == ino)

man = os.path.join(os.path.dirname(ledger_of("iv-man")), "iv-man.plan.md")


def write_man(deadline):
    def go():
        with open(man, "w") as f:
            f.write("# 파이프라인 런 매니페스트 — iv-man\n\n## 대상\n"
                    "- `target` | 별칭=cc-cmds | 원격 슬러그=Nharu/cc-cmds | 절단점=머지\n\n"
                    "## 인가\n\n**벽시계 마감**: %s\n" % deadline)
    return go


case("매니페스트 생성", "iv-man", write_man("2099-01-01T00:00:00Z"))
case("매니페스트 수정", "iv-man", write_man("2098-01-01T00:00:00Z, 늘림"))
case("pid 존재 변화", "iv-proc", before=Fake({}), after=Fake({4242420: ("1", "FP1")}))
case("ps 읽기 실패", "iv-ps", before=m.ProcTable(), after=Fake(None))
case("시계 되감기", "iv-clock", at=NOW - 100)


os.environ["FLEET_PACE_ROOT"] = os.path.join(root, "..", "rx-pace")


def add_sup(rid):
    def go():
        for name, text in (("S1.sup", str(live_pid)), ("S1.sup.start", m.ProcTable().fingerprint(live_pid))):
            with open(run_path(rid, "apply", name), "w") as f:
                f.write(text + "\n")
    return go


def add_busy(rid):
    def go():
        d = os.path.join(os.environ["FLEET_PACE_ROOT"], "busy")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "u1." + rid), "w") as f:
            f.write("%d\n%s\n%s\n" % (live_pid, m.ProcTable().fingerprint_utc(live_pid), rid))
    return go


def state_now(rid):
    F = m.Model(root=root, reuse=False)
    r = F.evaluate(src_of(F, rid), m.ProcTable(), NOW)
    return r["state"], r["wait"]


say("T33 살릴 것이 생기기 전의 런은 버려짐이다",
    [state_now(r) for r in ("iv-sup", "iv-busy")] == [("버려짐", None)] * 2)
case("apply/ 의 살아 있는 감독자", "iv-sup", add_sup("iv-sup"))
case("이 런의 살아 있는 fleet 표지", "iv-busy", add_busy("iv-busy"))
say("T33 감독자나 표지가 살린 런은 진행중이고 직접작업이다",
    [state_now(r) for r in ("iv-sup", "iv-busy")] == [("진행중", "직접작업")] * 2,
    js([state_now(r) for r in ("iv-sup", "iv-busy")]))


def chain(label, rid, tables):
    R = m.Model(root=root)
    F = m.Model(root=root, reuse=False)
    same = True
    shown = []
    for t in tables:
        a = R.evaluate(src_of(R, rid), t, NOW)
        b = F.evaluate(src_of(F, rid), t, NOW)
        same = same and js(a) == js(b)
        shown.append(a["state"])
    say("T33 %s — 표가 바뀔 때마다 새 평가와 같다" % label, same, js(shown))


chain("지문 변화", "iv-proc",
      [Fake({4242420: ("1", "FP1")}), Fake({4242420: ("1", "FPX")}), Fake({}), Fake({4242420: ("1", "FP1")})])
chain("멤버 대기자의 깨어난 시각 변화", "iv-wake",
      [Fake({}), Fake({4242421: ("1", "FPW")}), Fake({4242421: ("1", "FPW")}, wake=str(NOW)),
       Fake({4242421: ("1", "FPW")}), Fake({})])

R = m.Model(root=root)
seen = counted(R)
src = src_of(R, "rx-rec")
R.evaluate(src, m.ProcTable(), NOW)
R.evaluate(src, Fake(None), NOW)
say("T33 회수된 런은 ps 읽기가 실패해도 재사용된다", seen.count("rx-rec") == 1, js(seen))

# T34 — the detail's direct lookup answers what a full discovery answers.
R = m.Model(root=root)
M2 = m.Model(root=root)
M2.lookup = lambda rid: (M2.discover(), M2.find(rid))[1]
sh1, sh2 = R.detail("rx-shell", now=NOW), M2.detail("rx-shell", now=NOW)
say("T34 껍데기 런의 상세는 둘 다 같은 껍데기 상세다",
    sh1 is not None and sh1.get("shell") is True and js(sh1) == js(sh2), js(sh1))
say("T34 껍데기 상세는 원천을 남기지 않는다", "rx-shell" not in R.sources, js(sorted(R.sources)))
for rid in ("rx-empty", "rx-rec", "rx-recw", "rx-end", "no-such-run"):
    say("T34 %s 상세가 전체 탐색과 같다" % rid, js(R.detail(rid, now=NOW)) == js(M2.detail(rid, now=NOW)))
R.detail("rx-gone", now=NOW)
had = "rx-gone" in R.sources
shutil.rmtree(os.path.join(root, "rx-gone"))
R.detail("rx-end", now=NOW)
say("T34 지운 런의 원천은 다음 상세 뒤 남지 않는다", had and "rx-gone" not in R.sources, js(sorted(R.sources)))
say("T34 지운 런의 상세가 전체 탐색과 같다", js(R.detail("rx-gone", now=NOW)) == js(M2.detail("rx-gone", now=NOW)))
bs = os.path.join(root, "rx-bs\\x")
os.makedirs(bs)
with open(os.path.join(bs, "ledger-path"), "w") as f:
    f.write(ledger_of("rx-end") + "\n")
n = len(R.sources)
say("T34 역슬래시·NUL 이 든 id 는 원천 없이 거부된다",
    R.lookup("rx-bs\\x") is None and R.lookup("rx-end\0") is None and R.detail("rx-bs\\x", now=NOW) is None
    and len(R.sources) == n)
shutil.rmtree(bs)

# T35 — freshness: a live run is never kept, and the abandon threshold is read
# at the request's own clock.
R = m.Model(root=root)
R.runs(now=NOW, **ALL)
say("T35 도는중·진행중·정지경고 런은 기록되지 않는다",
    [R.find(rid).kept for rid in ("rx-run", "rx-go", "rx-stall")] == [None, None, None])
g = m.heartbeat_growth(os.path.join(root, "rx-stall"))[0]
src = R.find("rx-stall")
got = [R.evaluate(src, m.ProcTable(), g + m.ABANDON_S + d)["state"] for d in (-1, 0, -1)]
say("T35 정지경고 런은 버려짐 문턱 직전·직후·되감은 시각에 정지경고·버려짐·정지경고다",
    got == ["정지경고", "버려짐", "정지경고"], js(got))

# T36 — the detail computes while the list computation holds its lock.
import dashboard as d

st = d.State(1, "t", "v", root, {})
started, release = threading.Event(), threading.Event()


def slow():
    started.set()
    release.wait(20)
    return m.ListSnapshot(NOW, [], 0, "UTC")


st.list_model.snapshot = slow
th = threading.Thread(target=lambda: st.runs_entry("all", None, False, False))
th.start()
started.wait(10)
entry = st.tick(("detail", "rx-end"), lambda: st.detail_model.detail("rx-end", now=NOW))
blocked = th.is_alive() and st.list_lock.locked() and not release.is_set()
release.set()
th.join(20)
say("T36 목록 계산이 락을 쥔 동안 상세 틱이 끝난다", blocked and entry is not None and b"rx-end" in entry[0])
say("T36 목록 요청도 계산이 풀린 뒤 끝난다", not th.is_alive())


def counting_snapshot(st, pause, make=None):
    """Replace the list model's snapshot with one that sleeps `pause` first and
    counts its calls; `make` builds the snapshot instead of the real one."""
    calls = []
    real = st.list_model.snapshot

    def wrapped(now=None):
        calls.append(time.monotonic())
        time.sleep(pause)
        return make(len(calls)) if make else real(now)

    st.list_model.snapshot = wrapped
    return calls


def timed(fn):
    t0 = time.monotonic()
    out = fn()
    return out, time.monotonic() - t0


# T41 — a computation longer than the tick is still reused, and requests with
# different filters wait on one computation rather than queueing behind each
# other.
st = d.State(1, "t", "v", root, {})
calls = counting_snapshot(st, 3.5)
ends = {}


def ask(days):
    st.runs_entry(days, None, False, False)
    ends[days] = time.monotonic()


t0 = time.monotonic()
ths = [threading.Thread(target=ask, args=(days,)) for days in ("3", "7", "30", "all")]
for t in ths:
    t.start()
for t in ths:
    t.join(30)
took = [ends[k] - t0 for k in sorted(ends)]
say("T41 서로 다른 필터 넷의 동시 요청이 계산 하나를 함께 기다린다", len(calls) == 1, "계산=%d" % len(calls))
say("T41 네 요청이 계산 한 번 시간 안에 모두 끝난다",
    len(ends) == 4 and max(took) < 6.0, js([round(x, 2) for x in took]))
say("T41 네 요청이 끝난 시각의 차가 1초보다 작다",
    len(ends) == 4 and max(ends.values()) - min(ends.values()) < 1.0, js([round(x, 2) for x in took]))
(_e, same) = timed(lambda: st.runs_entry("3", None, False, False))
(_e, other) = timed(lambda: st.runs_entry("all", "no-such-base", True, True))
say("T41 계산이 3초를 넘어도 같은 필터와 새 필터가 새 계산 없이 1초 안에 돌아온다",
    len(calls) == 1 and same < 1.0 and other < 1.0, "계산=%d 같은=%.2f 새=%.2f" % (len(calls), same, other))


# T42 — a stale snapshot answers at once while one background computation
# makes the next, the freshness is counted from the end of a computation, and
# a failed computation keeps the snapshot it had.
class Boom(Exception):
    pass


fail_next = []


def marked(n):
    if fail_next:
        fail_next.pop()
        raise Boom("픽스처 실패")
    return m.ListSnapshot(NOW + n, [], 0, "UTC")


def settle(st, limit=10.0):
    end = time.monotonic() + limit
    while time.monotonic() < end:
        with st.cache_lock:
            if not st.computing:
                return True
        time.sleep(0.02)
    return False


st = d.State(1, "t", "v", root, {}, tick_s=0.2)
calls = counting_snapshot(st, 0.5, marked)
b1 = st.runs_entry("3", None, False, False)
b1again = st.runs_entry("3", None, False, False)
say("T42 신선 기한 안의 요청은 계산을 시작하지 않는다",
    len(calls) == 1 and b1again == b1 and not st.computing, "계산=%d" % len(calls))
time.sleep(1.1)
(b_stale, t_stale) = timed(lambda: st.runs_entry("3", None, False, False))
(b_other, _t) = timed(lambda: st.runs_entry("3", None, False, False))
say("T42 기한이 지난 뒤의 요청은 직전 본문을 0.3초 안에 돌려준다",
    b_stale == b1 and b_other == b1 and t_stale < 0.3, "%.2f" % t_stale)
say("T42 그 사이 다른 요청은 둘째 계산을 시작하지 않는다", st.attempt == 2, "시도=%d" % st.attempt)
settle(st)
b2 = st.runs_entry("3", None, False, False)
say("T42 계산이 끝난 뒤의 요청은 새 본문과 다른 ETag 를 받는다",
    len(calls) == 2 and b2[0] != b1[0] and b2[1] != b1[1], "계산=%d" % len(calls))
time.sleep(1.1)
fail_next.append(1)
b_keep = st.runs_entry("3", None, False, False)
settle(st)
b_keep2 = st.runs_entry("3", None, False, False)
say("T42 계산이 실패해도 직전 본문이 계속 나간다",
    b_keep == b2 and b_keep2 == b2 and st.failure is not None and st.failure[0] == 3,
    "실패=%r" % (st.failure,))
say("T42 실패 뒤 기한 지난 요청이 다시 계산한다", st.attempt == 4, "시도=%d" % st.attempt)
settle(st)
b3 = st.runs_entry("3", None, False, False)
say("T42 다시 한 계산의 결과가 나간다", b3[0] not in (b1[0], b2[0]))
st = d.State(1, "t", "v", root, {}, tick_s=0.2)
fail_next.append(1)
counting_snapshot(st, 0.3, marked)
got = None
try:
    st.runs_entry("3", None, False, False)
except Boom as e:
    got = e
say("T42 스냅샷이 없을 때 계산이 실패하면 기다리던 요청이 그 예외를 받는다", isinstance(got, Boom), repr(got))
# A later attempt that fails before the waiter wakes still ends the wait: the
# waiter holds attempt 1 while a failure of attempt 2 is recorded.
st = d.State(1, "t", "v", root, {}, tick_s=0.2)
held, let_go = threading.Event(), threading.Event()


def held_snapshot(now=None):
    held.set()
    let_go.wait(20)
    return m.ListSnapshot(NOW, [], 0, "UTC")


st.list_model.snapshot = held_snapshot
waiter_got = []


def waiter():
    try:
        st.runs_entry("3", None, False, False)
        waiter_got.append("본문")
    except Boom as e:
        waiter_got.append(e)


wt = threading.Thread(target=waiter, daemon=True)
wt.start()
held.wait(10)
with st.cache_lock:
    waiter_attempt = st.attempt
    st.attempt = 2
    st.failure = (2, Boom("뒤 시도 실패"))
    st.list_ready.notify_all()
wt.join(2)
waiter_alive = wt.is_alive()
let_go.set()
wt.join(20)
settle(st)
say("T42 기다리는 요청 뒤의 시도가 실패해도 기다리던 요청이 그 예외를 받는다",
    waiter_attempt == 1 and not waiter_alive and len(waiter_got) == 1 and isinstance(waiter_got[0], Boom),
    "시도=%d 살아있음=%s 결과=%r" % (waiter_attempt, waiter_alive, waiter_got))


# T43 — the list model with `full_every` compares the cheap key until a kept
# run's full comparison is due.
def qcase(label, rid, mutate, at_change):
    Q = m.Model(root=root, full_every=30)
    seen = counted(Q)
    src = src_of(Q, rid)
    tb = m.ProcTable()
    Q.evaluate(src, tb, NOW)
    Q.evaluate(src, tb, NOW)
    say("T43 %s — 바뀌기 전에는 재사용된다" % label, seen.count(rid) == 1 and src.kept is not None, js(seen))
    mutate()
    if at_change != NOW:
        Q.evaluate(src_of(Q, rid), tb, NOW)
        say("T43 %s — full_due 전에는 그대로 재사용된다" % label, seen.count(rid) == 1, js(seen))
    a = Q.evaluate(src_of(Q, rid), tb, at_change)
    say("T43 %s — 새로 평가한다" % label, seen.count(rid) == 2, js(seen))
    F = m.Model(root=root, reuse=False)
    b = F.evaluate(src_of(F, rid), tb, at_change)
    say("T43 %s — 새 평가와 같다" % label, js(a) == js(b), "%s / %s" % (a["state"], b["state"]))


qcase("원장 행 추가", "qk-led",
      lambda: append(ledger_of("qk-led"), "- `segment` | id=S2 | 상태=머지됨 | prev=x\n"), NOW)
qcase("런 디렉터리 새 항목", "qk-entry", lambda: append(run_path("qk-entry", "extra"), "x\n"), NOW)


def qk_halt():
    with open(run_path("qk-halt", "halt", "S1#1.md"), "w") as f:
        f.write("<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator -->\n"
                "**스킬**: implement-unattended\n**스텝**: Step 3 — 픽스처\n**분류**: gate-unanswerable\n"
                "**질문 문면**: 끝난 뒤 생긴 질문\n**선택지**:\n- `재시도` — 다시 돈다\n"
                "**추천**: `재시도`\n<!-- /cc-pipeline-halt v1 -->\n")


rd_before = os.stat(run_path("qk-halt")).st_mtime_ns
qcase("halt/ 새 중단 기록", "qk-halt", qk_halt, NOW)
say("T43 새 중단 기록은 런 디렉터리 mtime 을 바꾸지 않았다", os.stat(run_path("qk-halt")).st_mtime_ns == rd_before)
rd_before = os.stat(run_path("qk-sup")).st_mtime_ns
qcase("apply/ 의 살아 있는 감독자", "qk-sup", add_sup("qk-sup"), NOW)
say("T43 새 감독자 기록은 런 디렉터리 mtime 을 바꾸지 않았다", os.stat(run_path("qk-sup")).st_mtime_ns == rd_before)
qcase("이 런의 살아 있는 fleet 표지", "qk-busy", add_busy("qk-busy"), NOW)
qk_pid = run_path("qk-pid", "S1.pid")


def qk_rewrite():
    with open(qk_pid, "r+") as f:
        f.seek(0)
        f.truncate()
        f.write(str(live_pid))


qcase("pid 파일 제자리 재작성", "qk-pid", qk_rewrite, NOW + 60)

Q = m.Model(root=root, full_every=30)
Q.snapshot(NOW)
kept_dirs = {s.run_dir for s in Q.sources.values() if s.kept is not None and s.run_dir}
stamped = []
real_stamp = m.dir_entries_stamp


def counting_stamp(rd):
    stamped.append(rd)
    return real_stamp(rd)


m.dir_entries_stamp = counting_stamp
try:
    snap = Q.snapshot(NOW)
finally:
    m.dir_entries_stamp = real_stamp
say("T43 full_due 전 둘째 계산은 보관된 원천에 dir_entries_stamp 를 부르지 않는다",
    len(kept_dirs) >= 5 and not set(stamped) & kept_dirs,
    "보관=%d 부름=%s" % (len(kept_dirs), js(sorted(set(stamped) & kept_dirs))))
before = js([r for r, _p in snap.pairs])
F = m.Model(root=root, reuse=False)
for f in (dict(days="3"), dict(days="7", dead=True), dict(days="30", exp=True),
          dict(days="all", dead=True, exp=True)):
    say("T43 스냅샷 하나의 %s 뷰가 새 평가의 runs() 와 같다" % js(f),
        js(Q.view(snap, **f)) == js(F.runs(now=NOW, **f)))
say("T43 view 뒤에도 스냅샷 행이 바뀌지 않는다", js([r for r, _p in snap.pairs]) == before)
print("end\t-\t-")
PY
(cd "$ORCH" && env -u CC_CMDS_AUTOPILOT_TZ XDG_STATE_HOME="$WORK/rx" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$ORCH" \
  python3 "$WORK/rx.py" "$RXR" "$RX_LIVE" > "$WORK/rx.out" 2> "$WORK/rx.err")
RX_END=no
while IFS="$(printf '\t')" read -r kind label detail; do
  case "$kind" in
    ok)  ok "$label" ;;
    bad) bad "$label" "$detail" ;;
    end) RX_END=yes ;;
  esac
done < "$WORK/rx.out"
check "T32–T36·T41–T43 의 파이썬 단언이 끝까지 돌았다" "$RX_END" "yes"
[ "$RX_END" = yes ] || sed 's/^/  rx: /' "$WORK/rx.err" >&2

# T28 — the HTTP layer over this root: the toggle reaches the tick cache, the
# shell row, and the evaluation cache picking up a new halt record.
PN=$(free_port)
dash "$NX" "$PN" ensure
get "$PN" '/api/runs?days=all&exp=0' >/dev/null; B0=$(cat "$WORK/body"); E0=$(etag_of)
get "$PN" '/api/runs?days=all&exp=1' >/dev/null; B1=$(cat "$WORK/body"); E1x=$(etag_of)
check "T28 같은 틱의 exp=0 과 exp=1 은 본문이 다르다" "$( [ "$B0" != "$B1" ] && printf 다름 || printf 같음 )" "다름"
check "T28 같은 틱의 exp=0 과 exp=1 은 ETag 가 다르다" "$( [ "$E0" != "$E1x" ] && printf 다름 || printf 같음 )" "다름"
get "$PN" '/api/runs?days=all&dead=1' >/dev/null
check "T28 셸 행이 새 키를 모두 가진다" \
  "$(jq_body '[(r["attention"], r["waiting"], r["now"], r["result"], r["prs"], r["experiment"]) for r in d["runs"] if r["id"] == "nx-shell"]')" \
  "[('dead', [], None, None, [], False)]"
check "T28 모든 행이 새 키를 가진다" \
  "$(jq_body "sorted({k for r in d['runs'] for k in $NEW_KEYS if k not in r})")" "[]"
check "T28 버려진 런은 dead 다" "$(jq_body '[r["attention"] for r in d["runs"] if r["id"] == "cache-dead"]')" "['dead']"
check "T28 얼어 있는 끝난 런은 기록이 없을 때 waiting 이 비어 있다" \
  "$(jq_body '[(r["attention"], len(r["waiting"])) for r in d["runs"] if r["id"] == "cache-end"]')" "[('ended', 0)]"
halt_rec "$NX/cc-cmds/run/cache-end/halt/S1#1.md" "얼린 뒤 생긴 질문" ""
halt_rec "$NX/cc-cmds/run/cache-dead/halt/S1#1.md" "버려진 뒤 생긴 질문" ""
t28_both() {
  get "$PN" '/api/runs?days=all&dead=1' >/dev/null
  [ "$(jq_body '[len(r["waiting"]) for r in d["runs"] if r["id"] in ("cache-end", "cache-dead")]')" = "[1, 1]" ]
}
wait_until t28_both
check "T28 얼어 있던 끝난 런에 기록을 더하면 waiting 이 바뀌고 ended 그대로다" \
  "$(jq_body '[(r["attention"], len(r["waiting"])) for r in d["runs"] if r["id"] == "cache-end"]')" "[('ended', 1)]"
check "T28 버려진 런에 기록을 더하면 다음 응답에서 waiting 이 바뀌고 dead 그대로다" \
  "$(jq_body '[(r["attention"], len(r["waiting"])) for r in d["runs"] if r["id"] == "cache-dead"]')" "[('dead', 1)]"

# T29 — the preview entry: up inside a stage, the resident server untouched.
REC_BEFORE=$(cat "$(rec_file "$NX")")
PUB_PID=$(rec_get "$NX" pid)
PX="$WORK/px"; mkdir -p "$PX/cc-cmds/run"
PP=$(free_port)
env -u CI XDG_STATE_HOME="$PX" CC_PIPELINE_STAGE_ID='A#1' CC_PIPELINE_SEGMENT=A CC_CMDS_DASHBOARD_PORT="$PN" \
  PYTHONDONTWRITEBYTECODE=1 python3 "$DASH" preview --port "$PP" 2>"$WORK/preview.err" &
PREVIEW_PID=$!
wait_until http_is "$PP" /healthz 200
check "T29 스테이지 표지가 있어도 preview 가 /healthz 에 답한다" "$(get "$PP" /healthz)" "200"
check "T29 preview 가 / 를 내준다" "$(get "$PP" /)" "200"
check "T29 preview 가 /api/runs 를 내준다" "$(get "$PP" /api/runs)" "200"
check "T29 preview 는 공용 서버의 기록·잠금·로그를 만들지 않는다" \
  "$( [ -e "$PX/cc-cmds/dashboard" ] && printf 있음 || printf 없음 )" "없음"
check "T29 미리 띄운 공용 서버의 기록이 그대로다" "$(cat "$(rec_file "$NX")")" "$REC_BEFORE"
check "T29 미리 띄운 공용 서버가 그대로 돈다" "$(kill -0 "$PUB_PID" 2>/dev/null && printf alive || printf gone)" "alive"
kill "$PREVIEW_PID" 2>/dev/null
wait_gone "$PREVIEW_PID"
check "T29 preview 가 SIGTERM 으로 내려간다" "$(kill -0 "$PREVIEW_PID" 2>/dev/null && printf alive || printf gone)" "gone"
PREVIEW_PID=""
pv() { env -u CI XDG_STATE_HOME="$PX" CC_CMDS_DASHBOARD_PORT="$1" PYTHONDONTWRITEBYTECODE=1 \
         python3 "$DASH" preview --port "$2" 2>/dev/null; }
PQ=$(free_port)
pv "$PN" 0; rc=$?
check "T29 포트 0 이면 띄우지 않는다" "$( [ "$rc" -ne 0 ] && printf 비영 || printf 0 )" "비영"
pv "$PQ" "$PQ"; rc=$?
check "T29 공용 서버 포트면 띄우지 않는다" "$( [ "$rc" -ne 0 ] && printf 비영 || printf 0 )" "비영"
PH=$(free_port)
pyq -c "$PORT_HOLDER" "$PH" "$WAIT_FIXTURE_OWNER" &
HOLDER_PID=$!
wait_until port_taken "$PH"
pv "$PN" "$PH"; rc=$?
check "T29 쓰이는 포트면 띄우지 않는다" "$( [ "$rc" -ne 0 ] && printf 비영 || printf 0 )" "비영"
kill "$HOLDER_PID" 2>/dev/null; HOLDER_PID=""
check "T29 거부된 preview 도 공용 서버의 기록을 만들지 않는다" \
  "$( [ -e "$PX/cc-cmds/dashboard" ] && printf 있음 || printf 없음 )" "없음"
stop_in "$NX"
XDG_STATE_HOME="$MAIN_XDG"

# ---------------------------------------------------------------------------
# T41 — A ledger with no `run` row takes its start only from rows that record
# an event of the run itself. A `master 판독` or `pace` row records something
# observed outside the run, so it is never a start; with nothing else the start
# and the elapsed time stay empty; and a run-own stamp older than the run id's
# date less fourteen hours is passed over. The runs sit in a root of their own.
# ---------------------------------------------------------------------------
XDG_STATE_HOME="$WORK/stx"
STR="$XDG_STATE_HOME/cc-cmds/run"
mkdir -p "$STR"
fx_mkrun 20261208-5a000001; fx_ledger_path
fx_row 'master 판독' '대상=cc-cmds' 'sha=abc' '관측=2026-11-02T12:35:21Z'
fx_row 'pace' '관측=2026-11-02T12:40:00Z' '상태=정상'
fx_row '교대 기동' '서수=1' '사유=킥오프' '기록 시각=2026-12-08T05:54:34Z'
fx_row 'segment' 'id=A' '상태=실행중'
fx_mkrun 20261208-5a000002; fx_ledger_path
fx_row 'master 판독' '대상=cc-cmds' 'sha=abc' '관측=2026-11-02T12:35:21Z'
fx_row 'pace' '관측=2026-11-02T12:40:00Z' '상태=정상'
fx_row 'segment' 'id=A' '상태=실행중'
fx_mkrun 20261208-5a000003; fx_ledger_path
fx_row 'cost' '누적 usd=1.0' '스테이지 수=1' '관측 시각=2026-12-06T00:00:00Z'
fx_row '승인' '승인 id=F1' '상태=승인' '대상=-' '절단점=경계' '질문 문면=q' '답변 문면=a' \
  '발행 시각=2026-12-08T01:00:00Z' '해소 시각=2026-12-08T01:05:00Z'
fx_row 'segment' 'id=A' '상태=실행중'
stq() {
  # stq <run-id> <expression over r (list row) and d (detail)> — over this root.
  (cd "$ORCH" && PYTHONDONTWRITEBYTECODE=1 python3 -c '
import sys, time
import dashboard_read as m
now = int(time.time())
M = m.Model(root=sys.argv[1])
r = [x for x in M.runs(days="all", dead=True, exp=True, now=now)["runs"] if x["id"] == sys.argv[2]][0]
d = M.detail(sys.argv[2], now=now)
print(eval(sys.argv[3]))' "$STR" "$1" "$2")
}
check "T41 run 행이 없으면 목록·상세의 시작은 교대 기동 시각이다" \
  "$(stq 20261208-5a000001 '(r["started_at"], d["summary"]["started_at"], d["run_start"]) == (m.iso_epoch("2026-12-08T05:54:34Z"),) * 3')" "True"
check "T41 경과는 master 판독 시각부터 재지 않는다" \
  "$(stq 20261208-5a000001 'r["elapsed_s"] is not None and r["elapsed_s"] < now - m.iso_epoch("2026-11-02T12:35:21Z")')" "True"
check "T41 런 자신의 행이 없으면 시작·경과를 비운다" \
  "$(stq 20261208-5a000002 '(r["started_at"], r["elapsed_s"], d["summary"]["started_at"], d["run_start"])')" \
  "(None, None, None, None)"
check "T41 런 id 날짜의 하한보다 이른 시각은 시작이 아니다" \
  "$(stq 20261208-5a000003 '(r["started_at"], d["run_start"]) == (m.iso_epoch("2026-12-08T01:00:00Z"),) * 2')" "True"
XDG_STATE_HOME="$MAIN_XDG"

# ---------------------------------------------------------------------------
# T44 — a visual approval (an approval row reading `판단 부류=시각-승인`) carries
# `visual` in the detail response only: the screens of its blocked segment's
# slice, or every sidecar screen; the reason line when no screen has a canvas;
# and the latest visual-judgement halt to answer. Each run has a base of its
# own, so its design document and sidecar are its own.
# ---------------------------------------------------------------------------
XDG_STATE_HOME="$WORK/vix"
VXR="$XDG_STATE_HOME/cc-cmds/run"
mkdir -p "$VXR"
vx_run() {
  # vx_run <run-id> [<설계 문서 value, or - for none>] — a live run whose ledger
  # sits in its own base, with one open visual approval blocking B and one open
  # judgement approval of another class.
  local doc="${2-docs/vdoc.md}"
  VXB="$WORK/vxb/$1"; mkdir -p "$VXB/docs/pipeline-run" "$VXB/docs/visual"
  fx_mkrun "$1"; FX_LEDGER="$VXB/docs/pipeline-run/$1.md"; : > "$FX_LEDGER"; fx_ledger_path
  if [ "$doc" = "-" ]; then fx_row 'run' "run-id=$1"; else fx_row 'run' "run-id=$1" "설계 문서=$doc"; fi
  fx_segment B 실행중; fx_heartbeat 0 5
  fx_row '승인' '승인 id=V1' '상태=대기' '대상=-' '절단점=판단' '질문 문면=시각 승인 대기' '답변 문면=-' \
    '막는 세그먼트=B' '판단 부류=시각-승인' '발행 시각=2026-12-01T00:00:00Z' '해소 시각=-'
  fx_row '승인' '승인 id=V2' '상태=대기' '대상=-' '절단점=판단' '질문 문면=다른 판단' '답변 문면=-' \
    '막는 세그먼트=B' '판단 부류=감사-발견' '발행 시각=2026-12-01T00:00:00Z' '해소 시각=-'
}
vx_doc() {
  # vx_doc <화면 line or - for none> — the design document with a slice B.
  { printf '# 문서\n\n## 구현 슬라이싱\n\n### 슬라이스 A — 다른 것\n**화면**: s2\n\n### 슬라이스 B — 볼 것\n**스킬**: implement\n'
    [ "$1" = "-" ] || printf '**화면**: %s\n' "$1"
    printf '\n## 다음 섹션\n\n### 슬라이스 B\n**화면**: s2\n'; } > "$VXB/docs/vdoc.md"
}
vx_side() {
  # vx_side <id=artifact value>... — the sidecar's screen blocks in order.
  { printf '# 시각 사이드카\n\n### 묶음\n**아티팩트**: https://example.test/not-a-screen\n'
    local s; for s in "$@"; do printf '\n### 화면 %s\n**상태**: 초안\n**아티팩트**: %s\n**아티팩트**: https://example.test/second\n' "${s%%=*}" "${s#*=}"; done
  } > "$VXB/docs/visual/docs-vdoc.md"
}
vx_halt() {
  # vx_halt <file name> <step> [<age seconds>] — a visual publish halt record.
  mkdir -p "$FX_RUN_DIR/halt"
  printf '<!-- cc-pipeline-halt v1; writer=visual-publish-unattended; reader=orchestrator -->\n**스킬**: visual-publish-unattended\n**스텝**: %s\n**분류**: gate-unanswerable\n**질문 문면**: 시각 판정\n**선택지**:\n- `채택` — 고른다\n**추천**: `채택`\n<!-- /cc-pipeline-halt v1 -->\n' \
    "$2" > "$FX_RUN_DIR/halt/$1"
  [ -z "${3:-}" ] || fx_age_file "$FX_RUN_DIR/halt/$1" "$3"
}
U1=https://example.test/a/s1
vx_run vis-pub; vx_doc 's1, s3'; vx_side "s1=$U1" 's2=(미발행)'
vx_halt 'S2P#1.md' '시각-판정 — 첫 판정' 600; vx_halt 'S2P#2.md' '디자인-시스템-판정'; vx_halt 'S2P#3.md' '금지-후보'
vx_run vis-dir; vx_doc 's1'; vx_side "s1=$U1"
vx_halt 'S2P#1.md' '시각-판정 — 첫 판정' 600; vx_halt 'S2P#2.md' '방향-판정 — 회차 1 · 고치기 0회'; vx_halt 'S2P#3.md' '금지-후보'
vx_run vis-all; vx_doc -; vx_side "s1=$U1" 's2=(미발행)'
vx_run vis-none; vx_doc 's1'
vx_run vis-noblk; vx_doc 's1'; printf '# 시각 사이드카\n\n### 묶음\n' > "$VXB/docs/visual/docs-vdoc.md"
vx_run vis-unpub; vx_doc 's1'; vx_side 's1=(미발행)'
vx_run vis-fail; vx_doc 's1'; vx_side 's1=(미발행)'; vx_halt 'S2P#1.md' '발행-실패 — 업로드 거절'
vx_run vis-nodoc -
vx_run vis-abs "$WORK/vxb/vis-abs/docs/vdoc.md"; vx_doc 's1, s3'; vx_side "s1=$U1"
vx_run vis-out "$WORK/elsewhere/docs/vdoc.md"; vx_doc 's1'; vx_side "s1=$U1"
vq() {
  # vq <run-id> <expression over v (V1's visual), d (detail) and m> — over this root.
  (cd "$ORCH" && PYTHONDONTWRITEBYTECODE=1 python3 -c '
import sys, time
import dashboard_read as m
now = int(time.time())
M = m.Model(root=sys.argv[1])
d = M.detail(sys.argv[2], now=now)
v = [w for w in d["waiting"] if w.get("ref") == "V1"][0].get("visual")
print(eval(sys.argv[3]))' "$VXR" "$1" "$2")
}
check "T44 슬라이스 화면 목록이 있으면 그 화면만 목록 순서로, 사이드카에 없는 id 는 주소 없음" \
  "$(vq vis-pub '(v["segment"], v["screens"], v["missing"])')" \
  "('B', [{'id': 's1', 'url': '$U1'}, {'id': 's3', 'url': None}], None)"
check "T44 답할 중단 기록은 시각-판정·디자인-시스템-판정 가운데 늦은 것이다" \
  "$(vq vis-pub 'v["answer_ref"].endswith("/halt/S2P#2.md")')" "True"
check "T44 앞선 시각-판정 보다 늦은 방향-판정 이 답할 중단 기록이다" \
  "$(vq vis-dir 'v["answer_ref"].endswith("/halt/S2P#2.md")')" "True"
check "T44 판단 부류가 다른 승인에는 visual 이 없다" \
  "$(vq vis-pub '[("visual" in w) for w in d["waiting"] if w.get("ref") == "V2"]')" "[False]"
check "T44 상세를 만든 뒤에도 summary 의 대기 항목에 visual 이 없다" \
  "$(vq vis-pub 'any("visual" in w for w in d["summary"]["waiting"])')" "False"
check "T44 목록 응답의 대기 항목에 visual 이 없다" \
  "$(vq vis-pub '[any("visual" in w for w in r["waiting"]) for r in M.runs(days="all", dead=True, exp=True, now=now)["runs"] if r["id"] == "vis-pub"]')" "[False]"
check "T44 슬라이스에 화면 줄이 없으면 사이드카의 모든 화면이다" \
  "$(vq vis-all '([s["id"] for s in v["screens"]], v["missing"], v["answer_ref"])')" "(['s1', 's2'], None, None)"
check "T44 사이드카가 없으면 S2V 문면이다" "$(vq vis-none 'v["missing"]')" "캔버스 아직 없음 — 시각 단계(S2V)가 화면을 아직 만들지 않았습니다"
check "T44 화면 블록이 없으면 화면 없음 문면이다" "$(vq vis-noblk 'v["missing"]')" "캔버스 아직 없음 — 시각 사이드카에 화면이 없습니다"
check "T44 모두 미발행이면 발행 전 문면이고 화면은 그대로 싣는다" \
  "$(vq vis-unpub '(v["missing"], v["screens"])')" "('캔버스 아직 없음 — S2P 가 아직 발행하지 않았습니다', [{'id': 's1', 'url': None}])"
check "T44 발행 실패 중단 기록이 있으면 발행 실패 문면이다" "$(vq vis-fail 'v["missing"]')" "캔버스 아직 없음 — S2P 발행이 실패해 중단 기록이 답을 기다립니다"
check "T44 run 행에 설계 문서가 없으면 볼 화면 없음 문면이다" "$(vq vis-nodoc 'v["missing"]')" "볼 화면 없음 — 이 런에 설계 문서가 없습니다"
check "T44 base 밑의 절대 경로 설계 문서는 상대 경로와 같게 읽는다" \
  "$(vq vis-abs '(v["screens"], v["missing"])')" "([{'id': 's1', 'url': '$U1'}, {'id': 's3', 'url': None}], None)"
check "T44 base 밖의 절대 경로 설계 문서는 사이드카 없음이다" "$(vq vis-out 'v["missing"]')" "캔버스 아직 없음 — 시각 단계(S2V)가 화면을 아직 만들지 않았습니다"
XDG_STATE_HOME="$MAIN_XDG"

# ---------------------------------------------------------------------------
# T45 — 버전 이동 행은 접히지 않고 남는다. 런이 어느 버전으로 옮겼는지는 이 행만
# 말하므로, 남기는 계열 목록에서 빠지면 대시보드가 그 사실을 잃는다.
# ---------------------------------------------------------------------------
check "T45 남기는 계열 목록이 버전 이동을 싣는다" \
  "$(cd "$ORCH" && pyq -c 'import dashboard_read as m; print("버전 이동" in m.KEEP_SERIES)')" "True"

# ---------------------------------------------------------------------------
# T14 — Python 3.9 syntax, pinned by the parser rather than by the host.
# ---------------------------------------------------------------------------
for f in "$ORCH"/dashboard*.py; do
  r=$(pyq -c 'import ast,sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3, 9)); print("ok")' "$f" 2>&1)
  check "T14 $(basename "$f") 는 Python 3.9 문법이다" "$r" "ok"
done

printf '\n통과 %s · 실패 %s\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
