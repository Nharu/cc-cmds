#!/usr/bin/env bash
# Measure how one `gate.sh exec` splits between LOADING the gate and the CHILD
# PROCESSES its execution path starts.
#
# WHAT IS MEASURED. One stage-shaped `gate.sh exec` — the call every Bash tool
# use of an unattended stage goes through — taken apart into:
#
#   load share  — from process start until the source-only seam just before
#                 `gate_main`: bash starting, then reading and running the top
#                 level of gate.sh and of everything it sources. Measured by
#                 running gate.sh with `CC_GATE_SOURCE_ONLY=1` (mode LH). The
#                 cost of an empty bash (mode B) is reported beside it as a
#                 breakdown, not subtracted.
#   child share — CPU: everything the top gate process reaped (external
#                 commands and `$( )` subshells alike), read from bash's own
#                 `times` at exit, minus the same figure for the load-only run.
#                 Time: the union of the intervals external commands ran,
#                 measured by wrapping every executable name on PATH in a shell
#                 function (mode EW, a separate run, because the wrapping costs
#                 time of its own), minus the same for a wrapped load-only run
#                 (mode LW).
#   the rest    — whatever is left: bash interpreting and running the execution
#                 path itself, and the exit tail.
#
# ONE SPAN FOR EVERY CHILD FIGURE. The child CPU, the external-command CPU, the
# interval union and the count all cover the execution path: from the end of
# the load phase to the top process's call of `exit`. `times` is read in the
# `exit` override, before bash runs the gate's EXIT trap, so the children that
# trap starts are not in the child CPU; the wrapped runs therefore write a
# monotonic mark in the same override and drop every external command started
# after it, and the load phase's external commands are taken off with LW just
# as LH takes the load phase's reaped CPU off. The EXIT trap's children land in
# the rest.
#
# THE CALLER IS A STAGE. The measured runs carry the two markers a stage launch
# exports (`CC_PIPELINE_SEGMENT`, `CC_PIPELINE_STAGE_ID`), and the snapshot
# digest they present is taken with the same markers, so the exec takes the
# stage's digest path and not the router's. `caller` reports which path the
# exec's own digest line shows.
#
# THE GATE IS NOT CHANGED. The load share uses the seam that already exists;
# the CPU split uses a `BASH_ENV` hook that overrides `exit` in the top gate
# process only; the external-command intervals use shell functions, which bash
# looks up before PATH — a stub directory in front of PATH would not work,
# because `run.sh` puts the system directories in front of whatever PATH it
# inherits. Calls by absolute path and `command <name>` bypass the functions,
# so the external count and CPU are lower bounds; `abs_path_calls` reports how
# many such lines gate.sh and the files it sources carry.
#
# NOTHING OF A REAL RUN IS TOUCHED. Every measured process starts under `env -i`
# with only PATH, HOME, TMPDIR, the locale and USER passed through, plus fixture
# values: a state home, a config home, an empty Claude config directory, the
# attention spool, dashboard and observer off, gh pointed at an unreachable
# host, no CLI. The run it acts on is a synthetic one built under `mktemp -d`: a
# git repository, a manifest, a grant, and a ledger of `--rows` chained rows.
# The ledger and the state home are restored from a pristine copy before every
# run, which is also what lets one snapshot digest serve every run. At the end
# the real state home and the real ledgers are checked for the fixture's run id
# (`real_state_untouched`).
#
# CONDITIONS. `idle` waits (`--idle-wait`, checking every 30 seconds) for load1
# below the core count and accepts the measurement only if load1 is still below
# it at the end. `loaded` starts self-ending CPU loops (130 minus the starting
# load1 of them, capped), ramps for at most 150 seconds, adds more if load1 is
# still under 100, measures inside the remaining window, and never keeps load on
# for more than `--max-load-secs` (at most 300) in total. `any` measures as the
# host is. `both` is idle, then loaded.
#
# Usage:
#   bash scripts/measure-gate-load.sh [--condition idle|loaded|both|any] [--rounds N]
#        [--rows N] [--idle-wait SECS] [--max-load-secs SECS] [--workdir DIR]
#        [--debug-hook] [--pr-section]
#
#   --rounds N         exactly N rounds; without it 15, cut to no fewer than 5
#                      when the condition's time budget runs out
#   --rows N           rows in the synthetic ledger (default 700)
#   --pr-section       print the Korean markdown table for a pull request body
#                      on standard output, and the key lines on standard error
#
# Seams: GATE_SH (default: the repository's plugins/cc-cmds/orchestrator/gate.sh),
# MEASURE_GATE_LOAD_LOAD1_SEQ (comma-separated load1 values the host readings
# take in order, for the self-test), MEASURE_GATE_LOAD_BURNERS (a fixed number
# of load processes), MEASURE_GATE_LOAD_POLL_SECS (the idle re-check interval).
#
# Output: one `key=value` line per figure. Exit codes: 0 measured, 2 could not
# measure (a refused argument, a fixture the gate did not accept, an exec that
# did not pass, a hook that did not record).

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
GATE="${GATE_SH:-$repo_root/plugins/cc-cmds/orchestrator/gate.sh}"
RUN_SH="$repo_root/plugins/cc-cmds/orchestrator/run.sh"
PY=/usr/bin/python3
PYH="$script_dir/measure-gate-load.py"

CONDITION=any
ROUNDS=""
ROWS=700
IDLE_WAIT=0
MAX_LOAD=300
WORKDIR=""
DEBUG_HOOK=0
PR_SECTION=0
die2() { printf 'measure-gate-load: %s\n' "$1" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --condition)     CONDITION="${2:?--condition needs a value}"; shift 2 ;;
    --rounds)        ROUNDS="${2:?--rounds needs a value}"; shift 2 ;;
    --rows)          ROWS="${2:?--rows needs a value}"; shift 2 ;;
    --idle-wait)     IDLE_WAIT="${2:?--idle-wait needs a value}"; shift 2 ;;
    --max-load-secs) MAX_LOAD="${2:?--max-load-secs needs a value}"; shift 2 ;;
    --workdir)       WORKDIR="${2:?--workdir needs a value}"; shift 2 ;;
    --debug-hook)    DEBUG_HOOK=1; shift ;;
    --pr-section)    PR_SECTION=1; shift ;;
    -h|--help) sed -n '2,72p' "$0"; exit 0 ;;
    *) die2 "unknown argument: $1" ;;
  esac
done

case "$CONDITION" in idle|loaded|both|any) ;; *) die2 "--condition must be idle, loaded, both or any" ;; esac
for v in "$ROWS" "$IDLE_WAIT" "$MAX_LOAD" ${ROUNDS:+"$ROUNDS"}; do
  case "$v" in ''|*[!0-9]*) die2 "not a non-negative integer: $v" ;; esac
done
[ "$MAX_LOAD" -le 300 ] || die2 "--max-load-secs is at most 300 (got $MAX_LOAD) — load is never kept on for longer"
[ "$MAX_LOAD" -ge 1 ] || die2 "--max-load-secs must be at least 1"
[ -z "$ROUNDS" ] || [ "$ROUNDS" -ge 1 ] || die2 "--rounds must be at least 1"
[ "$ROWS" -ge 1 ] || die2 "--rows must be at least 1"
[ -f "$GATE" ] || die2 "gate.sh not found: $GATE"
[ -f "$RUN_SH" ] || die2 "run.sh not found: $RUN_SH"
[ -x "$PY" ] || die2 "$PY not found — the clock and CPU readings need it"
[ -f "$PYH" ] || die2 "helper not found: $PYH"

# The real locations, read BEFORE anything below could shadow them.
REAL_STATE="${XDG_STATE_HOME:-$HOME/.local/state}"
REAL_LEDGER="${CC_PIPELINE_LEDGER:-}"

if [ -n "$WORKDIR" ]; then
  [ -d "$WORKDIR" ] || die2 "--workdir is not a directory: $WORKDIR"
  WORK=$(mktemp -d "$WORKDIR/cc-measure-gate-load.XXXXXX") || die2 "mktemp failed"
else
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-measure-gate-load.XXXXXX") || die2 "mktemp failed"
fi

BURNERS=""
reap_burners() {
  local p
  for p in $BURNERS; do kill "$p" 2>/dev/null; done
  for p in $BURNERS; do wait "$p" 2>/dev/null; done
}
burners_alive() {
  local p n=0
  for p in $BURNERS; do
    if kill -0 "$p" 2>/dev/null; then n=$((n + 1)); fi
  done
  printf '%s' "$n"
}
cleanup() { reap_burners; rm -rf "$WORK"; }
trap cleanup EXIT
trap 'cleanup; trap - EXIT; exit 130' INT
trap 'cleanup; trap - EXIT; exit 143' TERM
trap 'cleanup; trap - EXIT; exit 129' HUP

KEYS="$WORK/keys"
: > "$KEYS"
key() { printf '%s=%s\n' "$1" "$2" >> "$KEYS"; }
emit_keys() {
  if [ "$PR_SECTION" = "1" ]; then cat "$KEYS" >&2; else cat "$KEYS"; fi
}
fail2() {
  # Print what was measured before refusing, so the reason has its numbers.
  emit_keys
  die2 "$1"
}

# ---------- host readings -----------------------------------------------------
LOAD1_SEQ="${MEASURE_GATE_LOAD_LOAD1_SEQ:-}"
HOST_LOAD1=0
HOST_NCPU=1
host_read() {
  # Sets HOST_LOAD1 and HOST_NCPU without a subshell, so the injected sequence
  # is consumed in this shell.
  "$PY" -I "$PYH" host > "$WORK/host" 2>/dev/null || return 1
  HOST_LOAD1=$(sed -n 's/^load1=//p' "$WORK/host")
  HOST_NCPU=$(sed -n 's/^ncpu=//p' "$WORK/host")
  if [ -n "$LOAD1_SEQ" ]; then
    HOST_LOAD1="${LOAD1_SEQ%%,*}"
    case "$LOAD1_SEQ" in *,*) LOAD1_SEQ="${LOAD1_SEQ#*,}" ;; esac
  fi
}
# load1 compared with an integer, in awk because bash has no floats.
lt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 < b + 0) }'; }

# ---------- the synthetic fixture ---------------------------------------------
RID="20000101-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
REPO="$WORK/repo"
STATE="$WORK/state"
mkdir -p "$REPO" "$STATE" "$WORK/config" "$WORK/claude-config" "$WORK/gh-offline" "$WORK/bin" "$WORK/pristine"
( cd "$REPO" \
  && git init -q . \
  && git config user.email measure@example.invalid \
  && git config user.name measure \
  && mkdir -p docs/pipeline-run docs/pipeline-grant \
  && echo one > a.txt && git add -A && git commit -qm one \
  && git branch -M main ) >/dev/null 2>&1 || die2 "could not build the fixture repository"
WT=$(cd "$REPO" && git rev-parse --show-toplevel)
CG=$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir)
MANIFEST="$WT/plan.md"
LEDGER="$WT/docs/pipeline-run/$RID.md"
GRANT="$WT/docs/pipeline-grant/$RID.md"
RUN_DIR="$STATE/cc-cmds/run/$RID"
ACTION=true
RATIONALE="measure-gate-load 픽스처 읽기"

printf '#!/bin/sh\nprintf %s\\\\n %s\n' "'%s'" "'{\"fired\":[],\"close\":[]}'" > "$WORK/bin/metrics-noop"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/halt-noop"
chmod +x "$WORK/bin/metrics-noop" "$WORK/bin/halt-noop"
printf -- '- an untagged fixture rule\n' > "$WORK/personal-rules.md"

# The environment of every measured process. Only these pass; nothing of the
# caller's pipeline, session or Claude settings does.
MEAS_ENV=(
  "PATH=$PATH" "HOME=$HOME" "TMPDIR=${TMPDIR:-/tmp}" "USER=${USER:-measure}"
  "LANG=${LANG:-C}" "LC_ALL=${LC_ALL:-}" "LC_CTYPE=${LC_CTYPE:-}"
  "XDG_STATE_HOME=$STATE" "XDG_CONFIG_HOME=$WORK/config"
  "CLAUDE_CONFIG_DIR=$WORK/claude-config"
  "CC_CMDS_ATTENTION_ROOT=/dev/null/cc-cmds-attention"
  "CC_CMDS_DASHBOARD=off" "CC_CMDS_OBSERVER=off"
  "GH_CONFIG_DIR=$WORK/gh-offline" "GH_HOST=invalid.invalid" "GH_TOKEN=" "GITHUB_TOKEN="
  "GH_ENTERPRISE_TOKEN=" "GITHUB_ENTERPRISE_TOKEN=" "GH_NO_UPDATE_NOTIFIER=1"
  "CC_CLAUDE_BIN=/usr/bin/false"
  "CC_METRICS_COLLECTOR=$WORK/bin/metrics-noop" "CC_METRICS_FILING_FILE=$WORK/no-such-metrics-filing"
  "CC_HALT_STOPS=$WORK/bin/halt-noop" "CC_HALT_BACKLOG="
  "CC_GATE_STAGE_POLICY_SOURCES=$WORK/no-such-map"
  "CC_GATE_PERSONAL_RULES_SOURCE=$WORK/personal-rules.md"
  "CC_PIPELINE_RUN_ID=$RID" "CC_PIPELINE_RUN_DIR=$RUN_DIR" "CC_PIPELINE_MANIFEST=$MANIFEST"
  "CC_PIPELINE_LEDGER=$LEDGER" "CC_PIPELINE_TARGET=measure"
)
# The markers a stage launch exports. Every measured run carries them; the
# fixture is opened without them, the way a router opens a run.
STAGE_SEG=S1
STAGE_ID="S1#1"
STAGE_ENV=("CC_PIPELINE_SEGMENT=$STAGE_SEG" "CC_PIPELINE_STAGE_ID=$STAGE_ID" "CC_PIPELINE_GRANT=$GRANT")

# Binding digest, computed by the orchestrator's own code over the finished
# manifest and inserted into `## 인가` (the shape test-gate.sh builds).
row_t="- \`target\` | 별칭=measure | 메인 워크트리=$WT | 공통 git 디렉터리=$CG | 베이스 브랜치=main | 홈=예 | 원격 슬러그=measure/measure | 절단점=PR | 말단 행위 상한=없음"
TD=$(printf '%s\n' "$row_t" | sed 's/[[:space:]]\{1,\}/ /g' | sort | shasum -a 256 | cut -d' ' -f1)
PLAN='{ "steps": [] }'
PD=$(printf '%s\n' "$PLAN" | shasum -a 256 | cut -d' ' -f1)
{
  printf '# 파이프라인 런 매니페스트 — %s\n' "$RID"
  printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$RID"
  printf '     anchor-kind=repo; anchor-key=measure/measure;\n'
  printf '     owner-doc=(없음); origin-worktree=%s;\n' "$WT"
  printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
  printf '## 런 정체\n'
  printf '**킥오프 일시**: 2000-01-01T00:00:00Z\n**런 id**: %s\n' "$RID"
  printf '**앵커 종류**: repo\n**앵커 키**: measure/measure\n**사용자 확인 문면**: 계측 픽스처\n\n'
  printf '## 의도\n```text\n계측\n```\n\n'
  printf '## 대상\n**대상 맵 다이제스트**: %s\n%s\n\n' "$TD" "$row_t"
  printf '## 요소\n**설계 문서**: (없음)\n**적용 주체**: (해당 없음)\n\n'
  printf '## 실행 계획\n**계획 다이제스트**: %s\n**승인 문면**: 계측\n```json\n%s\n```\n\n' "$PD" "$PLAN"
  printf '## 인가\n**런 최대 절단점**: PR\n**종료 지점**: 계측이 끝나면\n'
  printf '**벽시계 마감**: 2099-01-01T00:00:00Z\n**시각 정합 마커**: 없음\n'
  printf '**사다리 가용 단 수**: 4\n**미선언 상황 처분**: park\n'
} > "$MANIFEST"
BD=$(cd "$WT" && env -i "${MEAS_ENV[@]}" CC_ORCH_SOURCE_ONLY=1 RUN_SH="$RUN_SH" M="$MANIFEST" \
  bash -c '. "$RUN_SH"; MANIFEST="$M"; binding_set_bytes | shasum -a 256 | cut -d" " -f1' 2>/dev/null)
[ -n "$BD" ] || die2 "could not compute the fixture manifest's binding digest"
: > "$MANIFEST.bd"
while IFS= read -r line || [ -n "$line" ]; do
  printf '%s\n' "$line" >> "$MANIFEST.bd"
  [ "$line" != "## 인가" ] || printf '**구속 다이제스트**: %s\n' "$BD" >> "$MANIFEST.bd"
done < "$MANIFEST"
mv "$MANIFEST.bd" "$MANIFEST"

cat > "$GRANT" <<GRANTEOF
# 파이프라인 인가 기록 — $RID
<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=(없음); origin-worktree=$WT; NOT a design doc; mechanism-local, never staged by a skill -->

## 인가 $RID
**인가 일시**: 2000-01-01T00:00:00Z
**종료 지점**: 계측 픽스처
**권한 절단점**: PR
**말단 행위 상한**: 없음
**직렬 웨이브 고지**: 해당 없음
**시각 정합 마커**: 없음
**사용자 확인 문면**: 계측 픽스처 인가
**설계 문서 전체 sha256**: (해당 없음)
**보고서**: $LEDGER
GRANTEOF

gate_fx() {
  # gate_fx <verb args...> — the real gate (or the GATE_SH shim) on the fixture.
  ( cd "$WT" && env -i "${MEAS_ENV[@]}" /usr/bin/env bash "$GATE" "$@" )
}
gate_fx_stage() {
  # gate_fx_stage <verb args...> — the same, called the way a stage calls it.
  ( cd "$WT" && env -i "${MEAS_ENV[@]}" "${STAGE_ENV[@]}" /usr/bin/env bash "$GATE" "$@" )
}

# Open the run. The first verb records the run's opening rows; only after that
# do the filler rows go on, chained from the last row the gate wrote.
gate_fx snapshot --manifest "$MANIFEST" --fields H > "$WORK/open.out" 2> "$WORK/open.err" \
  || { sed -n '1,20p' "$WORK/open.err" >&2; die2 "the gate refused the fixture run (snapshot)"; }
[ -f "$LEDGER" ] || : > "$LEDGER"
have=$(grep -c '^- `' "$LEDGER" 2>/dev/null || true)
last=$(grep '^- `' "$LEDGER" 2>/dev/null | tail -1)
if [ -n "$last" ]; then
  prev=$(printf '%s' "$last" | shasum -a 256 | cut -d' ' -f1)
else
  prev=$(printf '%s' "## 실행 $RID" | shasum -a 256 | cut -d' ' -f1)
fi
# The filler rows have the shape of the stage reads real ledgers are made of —
# the measured stage's own segment and actor — each with its own argv and
# digest, so the execution path reads what it reads on a real run.
i=$((have + 1))
while [ "$i" -le "$ROWS" ]; do
  dg=$(printf 'filler-%s' "$i" | shasum -a 256 | cut -d' ' -f1)
  row="- \`자율 승인\` | 교대=0 | kind= | 결정=exec | 대상=measure | 세그먼트=$STAGE_SEG | 절단점=커밋 | 유도 절단점=- | 축2=읽기 | 자격=주변 | 행위자=스테이지 | 등급 출처=표 | 선언=읽기 | 표지=- | 파괴 출처=- | 도달=- | 유도 도달=- | 식별자 대조=미선언 | 행위 다이제스트=$dg | argv=grep -n filler$i a.txt | 근거=픽스처 채움 행 $i | prev=$prev"
  printf '%s\n' "$row"
  prev=$(printf '%s' "$row" | shasum -a 256 | cut -d' ' -f1)
  i=$((i + 1))
done >> "$LEDGER"

# The digest the measured exec presents is the stage's, taken as the stage.
gate_fx_stage snapshot --manifest "$MANIFEST" --fields H > "$WORK/h.out" 2> "$WORK/h.err" \
  || { sed -n '1,20p' "$WORK/h.err" >&2; die2 "the gate refused the fixture run after the filler rows"; }
H=$(grep -E '^[0-9a-f]{64}' "$WORK/h.out" | tail -1)
[ -n "$H" ] || die2 "no snapshot digest from the fixture run"
rows_seen=$(grep -c '^- `' "$LEDGER")

# The pristine copies every run starts from.
cp -Rp "$STATE" "$WORK/pristine/state"
cp -p "$LEDGER" "$WORK/pristine/ledger"
ledger_pristine_sha=$(shasum -a 256 < "$WORK/pristine/ledger" | cut -d' ' -f1)
fx_restore() {
  rm -rf "$STATE"
  cp -Rp "$WORK/pristine/state" "$STATE"
  cp -p "$WORK/pristine/ledger" "$LEDGER"
}

EXEC_ARGS=(exec --manifest "$MANIFEST" --target measure --segment "$STAGE_SEG" --cutpoint 커밋
  --surface 읽기 --snapshot-digest "$H" --emit-digest --rationale "$RATIONALE" -- "$ACTION")

# ---------- the BASH_ENV hooks -------------------------------------------------
# The exit hook: the top gate process records its own `times` once, on its way
# out, and leaves with the code it was leaving with. `times` writes straight to
# the file — inside `$( )` it would report the subshell's zero counters.
cat > "$WORK/hook-times.sh" <<'HOOK'
if [ -z "${CC_MEASURE_TOP:-}" ]; then CC_MEASURE_TOP=$$; export CC_MEASURE_TOP; fi
if [ "$CC_MEASURE_TOP" = "$$" ] && [ "${BASH_SUBSHELL:-0}" = 0 ]; then
  exit() {
    local cc_measure_rc=$?
    if [ "$$" = "$CC_MEASURE_TOP" ] && [ "$BASH_SUBSHELL" = 0 ] && [ -z "${CC_MEASURE_DONE:-}" ]; then
      CC_MEASURE_DONE=1
      printf 'hook\n' >> "$CC_MEASURE_HOOK_REC"
      times >> "$CC_MEASURE_HOOK_REC"
    fi
    builtin exit "${1:-$cc_measure_rc}"
  }
fi
HOOK
# The wrapping hook: in the top gate process only, every executable name on
# PATH and in the system directories (not a builtin, not a keyword) becomes a
# function that runs the real command through `measure-gate-load.py wrap`. A
# bash the gate starts inherits CC_MEASURE_TOP and defines nothing, so what
# runs inside it is counted once, inside its own interval. The same `exit`
# override as the exit hook writes a monotonic mark where the exit hook reads
# `times`; `wrapsum` drops every command started after it, which is what keeps
# the gate's EXIT trap out of the external figures as it is out of the child
# CPU. The mark is written by absolute path, so it is not itself a record.
cat > "$WORK/hook-wrap.sh" <<'HOOK'
if [ -z "${CC_MEASURE_TOP:-}" ]; then CC_MEASURE_TOP=$$; export CC_MEASURE_TOP; fi
if [ "$CC_MEASURE_TOP" = "$$" ] && [ "${BASH_SUBSHELL:-0}" = 0 ]; then
  exit() {
    local cc_measure_rc=$?
    if [ "$$" = "$CC_MEASURE_TOP" ] && [ "$BASH_SUBSHELL" = 0 ] && [ -z "${CC_MEASURE_DONE:-}" ]; then
      CC_MEASURE_DONE=1
      "$CC_MEASURE_PY" -I "$CC_MEASURE_PYH" mark "$CC_MEASURE_WRAP_REC"
    fi
    builtin exit "${1:-$cc_measure_rc}"
  }
  cc_measure_skip=" $(compgen -b | tr '\n' ' ') $(compgen -k | tr '\n' ' ') "
  cc_measure_ifs=$IFS
  IFS=:
  for cc_measure_d in /usr/bin /bin /usr/sbin /sbin $PATH; do
    IFS=$cc_measure_ifs
    [ -d "$cc_measure_d" ] || continue
    for cc_measure_f in "$cc_measure_d"/*; do
      cc_measure_n=${cc_measure_f##*/}
      case "$cc_measure_n" in
        ''|[0-9]*|-*|.*|*[!A-Za-z0-9_.-]*) continue ;;
      esac
      case "$cc_measure_skip" in *" $cc_measure_n "*) continue ;; esac
      [ -f "$cc_measure_f" ] && [ -x "$cc_measure_f" ] || continue
      declare -F "$cc_measure_n" >/dev/null && continue
      eval "$cc_measure_n() { \"\$CC_MEASURE_PY\" -I \"\$CC_MEASURE_PYH\" wrap \"\$CC_MEASURE_WRAP_REC\" $cc_measure_n -- $cc_measure_n \"\$@\"; }"
    done
  done
  IFS=$cc_measure_ifs
  unset cc_measure_d cc_measure_f cc_measure_n cc_measure_skip cc_measure_ifs
fi
HOOK

# ---------- one measured run ----------------------------------------------------
LAST_W=0; LAST_C=0; LAST_RC=0
meas_run() {
  # meas_run <rec> <extra env...> -- <argv...> — run in the fixture repository
  # under the measured environment; sets LAST_W, LAST_C (ms) and LAST_RC.
  local rec="$1"; shift
  local extra=()
  while [ "$1" != "--" ]; do extra+=("$1"); shift; done
  shift
  : > "$rec"
  ( cd "$WT" && env -i "${MEAS_ENV[@]}" "${STAGE_ENV[@]}" ${extra[@]+"${extra[@]}"} "$PY" -I "$PYH" run "$rec" -- "$@" ) \
    > "$WORK/last.out" 2> "$WORK/last.err"
  LAST_RC=$?
  LAST_W=$(sed -n 's/^run wall_ms=\([0-9.]*\) .*/\1/p' "$rec" | tail -1)
  LAST_C=$(sed -n 's/^run .*cpu_ms=\([0-9.]*\) .*/\1/p' "$rec" | tail -1)
  [ -n "$LAST_W" ] || LAST_W=0
  [ -n "$LAST_C" ] || LAST_C=0
}
pass_row() {
  # 1 when the run left the gate's `exec` row for this act in the fixture ledger.
  if grep '^- `자율 승인` ' "$LEDGER" | grep '결정=exec ' | grep -qF "근거=$RATIONALE"; then
    printf 1
  else
    printf 0
  fi
}
hook_field() { "$PY" -I "$PYH" hooksum "$1" | sed -n "s/^$2=//p"; }

wrap_field() { sed -n "s/^$2=//p" "$1"; }
digest_caller() {
  # digest_caller <stderr file> — which actor the gate's own `[gate-digest]`
  # line names: `stage` when it is the stage id the run handed the gate,
  # `router` when the gate took the caller for the router, `unverified` when
  # there is no line or it names anyone else.
  local a
  a=$(sed -n 's/^\[gate-digest\] H=[^ ]* actor=\(.*\)$/\1/p' "$1" | tail -1)
  if [ -z "$a" ]; then
    printf unverified
  elif [ "$a" = "$STAGE_ID" ]; then
    printf stage
  elif [ "$a" = router ]; then
    printf router
  else
    printf unverified
  fi
}

EXEC_RC_ALL=0
PASS_ALL=1
HOOK_LOAD_ALL=""
HOOK_EXEC_ALL=""
MARK_ALL=""
CALLER_ALL=""
ROUNDS_FILE="$WORK/rounds"
: > "$ROUNDS_FILE"

measure_round() {
  # measure_round <condition> <round number> — B, LH, EH, then LW and EW.
  local cond="$1" r="$2" bw bc lw lc ls lch ew ec es ech hl he n x u nl xl ul ml mw caller
  host_read || HOST_LOAD1=0
  local l1="$HOST_LOAD1"

  meas_run "$WORK/rec.b" -- /usr/bin/env bash -c :
  bw=$LAST_W; bc=$LAST_C

  fx_restore
  : > "$WORK/hook.l"
  meas_run "$WORK/rec.l" CC_GATE_SOURCE_ONLY=1 BASH_ENV="$WORK/hook-times.sh" \
    CC_MEASURE_HOOK_REC="$WORK/hook.l" -- /usr/bin/env bash "$GATE" "${EXEC_ARGS[@]}"
  lw=$LAST_W; lc=$LAST_C
  hl=$(hook_field "$WORK/hook.l" hook_records)
  ls=$(hook_field "$WORK/hook.l" self_cpu_ms)
  lch=$(hook_field "$WORK/hook.l" child_cpu_ms)

  fx_restore
  : > "$WORK/hook.e"
  meas_run "$WORK/rec.e" BASH_ENV="$WORK/hook-times.sh" CC_MEASURE_HOOK_REC="$WORK/hook.e" \
    -- /usr/bin/env bash "$GATE" "${EXEC_ARGS[@]}"
  ew=$LAST_W; ec=$LAST_C
  [ "$LAST_RC" = 0 ] || { EXEC_RC_ALL=$LAST_RC; sed -n '1,15p' "$WORK/last.err" >&2; }
  [ "$(pass_row)" = 1 ] || PASS_ALL=0
  caller=$(digest_caller "$WORK/last.err")
  he=$(hook_field "$WORK/hook.e" hook_records)
  es=$(hook_field "$WORK/hook.e" self_cpu_ms)
  ech=$(hook_field "$WORK/hook.e" child_cpu_ms)

  # LW: the load phase's external commands, taken off EW's as LH's reaped CPU
  # is taken off EH's.
  fx_restore
  : > "$WORK/wrap.l"
  meas_run "$WORK/rec.lw" CC_GATE_SOURCE_ONLY=1 BASH_ENV="$WORK/hook-wrap.sh" \
    CC_MEASURE_WRAP_REC="$WORK/wrap.l" CC_MEASURE_PY="$PY" CC_MEASURE_PYH="$PYH" \
    -- /usr/bin/env bash "$GATE" "${EXEC_ARGS[@]}"
  "$PY" -I "$PYH" wrapsum "$WORK/wrap.l" > "$WORK/wrapsum.l"
  nl=$(wrap_field "$WORK/wrapsum.l" ext_count)
  xl=$(wrap_field "$WORK/wrapsum.l" ext_cpu_ms)
  ul=$(wrap_field "$WORK/wrapsum.l" ext_union_ms)
  ml=$(wrap_field "$WORK/wrapsum.l" marks)

  fx_restore
  : > "$WORK/wrap.rec"
  meas_run "$WORK/rec.w" BASH_ENV="$WORK/hook-wrap.sh" CC_MEASURE_WRAP_REC="$WORK/wrap.rec" \
    CC_MEASURE_PY="$PY" CC_MEASURE_PYH="$PYH" -- /usr/bin/env bash "$GATE" "${EXEC_ARGS[@]}"
  [ "$LAST_RC" = 0 ] || { EXEC_RC_ALL=$LAST_RC; sed -n '1,15p' "$WORK/last.err" >&2; }
  [ "$(pass_row)" = 1 ] || PASS_ALL=0
  "$PY" -I "$PYH" wrapsum "$WORK/wrap.rec" > "$WORK/wrapsum"
  n=$(wrap_field "$WORK/wrapsum" ext_count)
  x=$(wrap_field "$WORK/wrapsum" ext_cpu_ms)
  u=$(wrap_field "$WORK/wrapsum" ext_union_ms)
  mw=$(wrap_field "$WORK/wrapsum" marks)

  HOOK_LOAD_ALL="$HOOK_LOAD_ALL${hl:-0} "
  HOOK_EXEC_ALL="$HOOK_EXEC_ALL${he:-0} "
  MARK_ALL="$MARK_ALL${ml:-0} ${mw:-0} "
  case " $CALLER_ALL " in *" $caller "*) ;; *) CALLER_ALL="$CALLER_ALL $caller" ;; esac
  [ "$DEBUG_HOOK" != 1 ] || key "${cond}_r${r}_hook_records" "load:${hl:-0},exec:${he:-0},wrap_load:${ml:-0},wrap_exec:${mw:-0}"
  if [ "${hl:-0}" != 1 ] || [ "${he:-0}" != 1 ]; then
    key hook_records_load "${hl:-0}"
    key hook_records_exec "${he:-0}"
    key exec_rc "$EXEC_RC_ALL"
    fail2 "the exit hook did not record exactly once in the top gate process (load ${hl:-0}, exec ${he:-0})"
  fi
  if [ "${ml:-0}" != 1 ] || [ "${mw:-0}" != 1 ]; then
    key wrap_marks_load "${ml:-0}"
    key wrap_marks_exec "${mw:-0}"
    fail2 "the wrapped runs did not mark the top process's exit exactly once (load ${ml:-0}, exec ${mw:-0}) — the external figures would cover another span than the child CPU"
  fi
  if [ "$EXEC_RC_ALL" != 0 ] || [ "$PASS_ALL" != 1 ]; then
    key exec_rc "$EXEC_RC_ALL"
    key exec_pass_row "$PASS_ALL"
    fail2 "the fixture exec did not pass (rc $EXEC_RC_ALL, pass row $PASS_ALL) — the round is discarded"
  fi
  if [ "$caller" = router ]; then
    key caller router
    fail2 "the measured exec took the router's digest path, not the stage's"
  fi
  printf 'round cond=%s load1=%s B_w=%s B_c=%s L_w=%s L_c=%s L_self=%s L_child=%s E_w=%s E_c=%s E_self=%s E_child=%s X=%s U=%s N=%s XL=%s UL=%s NL=%s\n' \
    "$cond" "$l1" "$bw" "$bc" "$lw" "$lc" "$ls" "$lch" "$ew" "$ec" "$es" "$ech" "$x" "$u" "$n" "$xl" "$ul" "$nl" >> "$ROUNDS_FILE"
}

run_rounds() {
  # run_rounds <condition> <budget seconds> — explicit --rounds is taken as
  # given; otherwise 15, stopping at no fewer than 5 (or, under load, as many
  # as fit) once the next round would not fit the budget.
  local cond="$1" budget="$2" want min r t0 took
  want=${ROUNDS:-15}
  min=5
  [ -z "$ROUNDS" ] || min=$ROUNDS
  [ "$min" -le "$want" ] || min=$want
  r=1
  t0=$SECONDS
  while [ "$r" -le "$want" ]; do
    measure_round "$cond" "$r"
    took=$(( (SECONDS - t0) / r ))
    if [ -z "$ROUNDS" ] && [ "$r" -ge "$min" ] && [ $(( SECONDS - t0 + took )) -gt "$budget" ]; then
      break
    fi
    if [ "$cond" = loaded ] && [ $(( SECONDS - t0 + took )) -gt "$budget" ]; then
      break
    fi
    r=$((r + 1))
  done
}

# ---------- the conditions -------------------------------------------------------
POLL="${MEASURE_GATE_LOAD_POLL_SECS:-30}"
host_read || die2 "could not read the host's load"
NCPU="$HOST_NCPU"
CONDS=""
IDLE_STATE="not-requested"
IDLE_LOAD1_MIN=""
LOADED_STATE="not-requested"
RAMP_END="-"
BURNERS_LEFT="-"

do_idle() {
  local waited=0 seen
  CONDS="${CONDS}idle,"
  host_read
  seen="$HOST_LOAD1"
  while ! lt "$HOST_LOAD1" "$NCPU"; do
    if [ "$waited" -ge "$IDLE_WAIT" ]; then
      IDLE_STATE=unavailable
      IDLE_LOAD1_MIN="$seen"
      return 0
    fi
    sleep "$POLL"
    waited=$((waited + POLL))
    host_read
    if lt "$HOST_LOAD1" "$seen"; then seen="$HOST_LOAD1"; fi
  done
  IDLE_LOAD1_MIN="$seen"
  run_rounds idle 900
  IDLE_STATE=accepted
  # Every round's own reading counts as "during the measurement".
  if awk '$1 == "round" && $2 == "cond=idle" { split($3, a, "="); if (a[2] + 0 >= n + 0) bad = 1 } END { exit !bad }' \
       n="$NCPU" "$ROUNDS_FILE"; then
    IDLE_STATE=disturbed
  fi
  host_read
  lt "$HOST_LOAD1" "$NCPU" || IDLE_STATE=disturbed
  return 0
}

start_burners() {
  # start_burners <count> <seconds> — self-ending CPU loops.
  local k=0
  while [ "$k" -lt "$1" ]; do
    "$PY" -I "$PYH" burn "$2" &
    BURNERS="$BURNERS$! "
    k=$((k + 1))
  done
}

do_loaded() {
  local t_start start n cap ramp left add poll lmin lmax
  CONDS="${CONDS}loaded,"
  t_start=$SECONDS
  host_read
  start="$HOST_LOAD1"
  cap=150
  n=$(awk -v l="$start" -v c="$cap" 'BEGIN { n = int(130 - l); if (n < 1) n = 1; if (n > c) n = c; print n }')
  [ -z "${MEASURE_GATE_LOAD_BURNERS:-}" ] || n="$MEASURE_GATE_LOAD_BURNERS"
  start_burners "$n" "$MAX_LOAD"
  # The ramp: at most 150 seconds, and at most half the window, polling every
  # few seconds so a signal is acted on promptly.
  ramp=150
  [ "$ramp" -le $((MAX_LOAD / 2)) ] || ramp=$((MAX_LOAD / 2))
  poll=5
  while [ $((SECONDS - t_start)) -lt "$ramp" ]; do
    host_read
    lt "$HOST_LOAD1" 100 || break
    sleep 1
    [ $(( (SECONDS - t_start) % poll )) -ne 0 ] || :
  done
  host_read
  RAMP_END="$HOST_LOAD1"
  if lt "$RAMP_END" 100 && [ -z "${MEASURE_GATE_LOAD_BURNERS:-}" ]; then
    add=$(awk -v l="$RAMP_END" -v have="$n" -v c="$cap" 'BEGIN { a = int(130 - l); if (have + a > c) a = c - have; if (a < 0) a = 0; print a }')
    left=$(( MAX_LOAD - (SECONDS - t_start) ))
    [ "$add" -le 0 ] || [ "$left" -le 0 ] || start_burners "$add" "$left"
  fi
  left=$(( MAX_LOAD - (SECONDS - t_start) - 5 ))
  [ "$left" -ge 1 ] || left=1
  run_rounds loaded "$left"
  reap_burners
  BURNERS_LEFT=$(burners_alive)
  BURNERS=""
  LOADED_STATE=measured
  lt "$RAMP_END" 100 && LOADED_STATE=short
  return 0
}

case "$CONDITION" in
  idle)   do_idle ;;
  loaded) do_loaded ;;
  both)   do_idle; do_loaded ;;
  any)    CONDS="any,"; run_rounds any 900 ;;
esac

# ---------- static facts -----------------------------------------------------------
gate_dir=$(cd "$(dirname "$GATE")" && pwd)
src_files="$GATE"
for f in $(grep -oE '\. "[^"]*/[A-Za-z0-9_.-]+\.sh"' "$GATE" 2>/dev/null | sed -E 's|.*/([A-Za-z0-9_.-]+\.sh)"$|\1|' | sort -u); do
  [ ! -f "$gate_dir/$f" ] || src_files="$src_files $gate_dir/$f"
done
abs_calls=0
for f in $src_files; do
  c=$(grep -vE '^[[:space:]]*#' "$f" | grep -cE '(^|[;&|(`[:space:]])/(usr/)?(s?bin|local/bin)/[a-z]' || true)
  abs_calls=$((abs_calls + ${c:-0}))
done
bash_path=$(env -i "PATH=$PATH" /usr/bin/env bash -c 'command -v bash' 2>/dev/null)
bash_version=$(env -i "PATH=$PATH" /usr/bin/env bash -c 'printf "%s" "$BASH_VERSION"' 2>/dev/null)
target_lines=$(wc -l < "$GATE" | tr -d ' ')
target_commit=$( (cd "$(dirname "$GATE")" && git log -1 --format=%h -- "$GATE") 2>/dev/null)
[ -n "$target_commit" ] || target_commit="-"

# ---------- the real state was not touched ---------------------------------------
untouched=1
[ ! -e "$REAL_STATE/cc-cmds/run/$RID" ] || untouched=0
if [ -n "$REAL_LEDGER" ] && [ -f "$REAL_LEDGER" ] && grep -qF "$RID" "$REAL_LEDGER"; then untouched=0; fi
if [ -d "$repo_root/docs/pipeline-run" ] && grep -rlqF "$RID" "$repo_root/docs/pipeline-run" 2>/dev/null; then untouched=0; fi
fixture_ledger_intact=0
[ "$(shasum -a 256 < "$WORK/pristine/ledger" | cut -d' ' -f1)" != "$ledger_pristine_sha" ] || fixture_ledger_intact=1

# ---------- output -------------------------------------------------------------------
all_one() { local v; for v in $1; do [ "$v" = 1 ] || { printf 0; return; }; done; printf 1; }
key exec_rc "$EXEC_RC_ALL"
key exec_pass_row "$PASS_ALL"
key real_state_untouched "$untouched"
key fixture_ledger_pristine_intact "$fixture_ledger_intact"
key hook_records_load "$(all_one "${HOOK_LOAD_ALL:-0}")"
key hook_records_exec "$(all_one "${HOOK_EXEC_ALL:-0}")"
key wrap_marks_once "$(all_one "${MARK_ALL:-0}")"
CALLER="${CALLER_ALL# }"
case "$CALLER" in ''|*' '*) CALLER="mixed:${CALLER:-none}" ;; esac
CALLER=$(printf '%s' "$CALLER" | tr ' ' ',')
key caller "$CALLER"
key caller_markers "CC_PIPELINE_SEGMENT=$STAGE_SEG,CC_PIPELINE_STAGE_ID=$STAGE_ID"
"$PY" -I "$PYH" overall "$ROUNDS_FILE" >> "$KEYS"
key abs_path_calls "$abs_calls"
key ncpu "$NCPU"
key idle_state "$IDLE_STATE"
key idle_load1_min "${IDLE_LOAD1_MIN:--}"
key loaded_state "$LOADED_STATE"
key loaded_load1_ramp_end "$RAMP_END"
if [ "$LOADED_STATE" != not-requested ]; then
  key loaded_load1_min "$(awk '$2 == "cond=loaded" { split($3, a, "="); v = a[2] + 0; if (!s || v < m) m = v; s = 1 } END { printf "%.2f", m }' "$ROUNDS_FILE")"
  key loaded_load1_max "$(awk '$2 == "cond=loaded" { split($3, a, "="); v = a[2] + 0; if (v > m) m = v } END { printf "%.2f", m }' "$ROUNDS_FILE")"
else
  key loaded_load1_min "-"
  key loaded_load1_max "-"
fi
key burners_left "$BURNERS_LEFT"
key bash_path "$bash_path"
key bash_version "$bash_version"
key target_lines "$target_lines"
key target_commit "$target_commit"
key rows "$rows_seen"
key rounds "$(grep -c '^round ' "$ROUNDS_FILE" || true)"
key action "$ACTION"
IFS=, read -r -a cond_list <<< "${CONDS%,}"
for c in "${cond_list[@]}"; do
  "$PY" -I "$PYH" report "$ROUNDS_FILE" "$c" >> "$KEYS"
done

if [ "$PR_SECTION" = 1 ]; then
  {
    printf 'conditions=%s\n' "${CONDS%,}"
    printf 'idle_state=%s\nidle_load1_min=%s\nloaded_state=%s\nloaded_load1_ramp_end=%s\n' \
      "$IDLE_STATE" "${IDLE_LOAD1_MIN:--}" "$LOADED_STATE" "$RAMP_END"
    printf 'ncpu=%s\nabs_path_calls=%s\nbash_version=%s\nrows=%s\ntarget_lines=%s\ntarget_commit=%s\naction=%s\n' \
      "$NCPU" "$abs_calls" "$bash_version" "$rows_seen" "$target_lines" "$target_commit" "$ACTION"
    printf 'caller=%s\nstage_segment=%s\n' "$CALLER" "$STAGE_SEG"
  } > "$WORK/meta"
  "$PY" -I "$PYH" prtable "$ROUNDS_FILE" "$WORK/meta"
fi
emit_keys
exit 0
