#!/usr/bin/env bash
# The gate's load set: a gate that reads the set answers as one that reads its
# sources whole.
#
#   1. BUILD     the set of this tree is made and kept; a source the cutter does
#                not know, or one whose cut load differs, leaves no set and a
#                reason.
#   2. CALLS     the same calls through both gates: standard output, standard
#                error, exit code and every ledger row, byte for byte.
#   3. PLACE     what a file finds through its own path is the same.
#   4. FALLBACK  a set whose identifier is not the record's is not read.
#
# HOW TWO GATES ARE COMPARED. Both run from ONE directory, a copy `pin_take`
# made, and only the record beside it changes between the two passes: with the
# identifier the gate reads the set, with `-` it reads its sources. A run is
# built again from nothing at the same path for each pass and the clock is held
# by a stub `date`, so the two passes write the same bytes, digests and chain
# included, and nothing has to be normalised but a process id.
#
# CC_LOAD_SET_BASE=<dir holding a gate.sh> adds a third pass with the plugin
# tree of that gate in the same directory, so an edit of the gate can be held to
# the answers of the gate before it.
#
# The gate is called through the copy's directory, so the meta suite's census of
# suites that call the gate family does not list this file. The three lines that
# census asks for are here all the same.
#
# Usage: bash scripts/test-load-set.sh

set -uo pipefail

for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
SRC="$repo_root/plugins/cc-cmds"
FIX="$repo_root/tests/fixtures/measure-spawn-count/runs/gate/u8"

passed=0; failed=0
ok()    { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
die2()  { printf 'test-load-set: %s\n' "$1" >&2; exit 2; }

[ -d "$FIX" ] || die2 "픽스처 디렉터리가 없습니다: $FIX"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-load-set-test.XXXXXX") || die2 "mktemp 실패"
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------------------
# 1. BUILD
# ---------------------------------------------------------------------------
RD="$WORK/run"
ORCH="$RD/plugin/cc-cmds/orchestrator"
PINF="$RD/plugin-pin"
# The pin is taken from a copy outside the repository: from the repository it
# would hold the tracked files only, and a file not committed yet would be absent.
cp -R "$SRC" "$WORK/src" || die2 "원천을 복사하지 못했습니다"
( . "$SRC/orchestrator/pin.sh"; pin_take "$RD" "$WORK/src" ) >"$WORK/take.out" 2>&1 \
  || { sed 's/^/  /' "$WORK/take.out" >&2; die2 "사본을 뜨지 못했습니다"; }

pin_of() { awk -F'\t' -v k="$1" '$1 == k { print $2; exit }' "$PINF"; }
SET_ID=$(pin_of load-set)
check "이 트리의 적재 세트가 만들어지고 이유는 비어 있다" \
  "$(printf '%s' "$SET_ID" | grep -cE '^[0-9a-f]{64}$')/$(pin_of load-set-reason)" "1/-"
check "기록의 식별자가 세트의 id 다" "$SET_ID" "$(sed -n 1p "$ORCH/load-set.d/id" 2>/dev/null)"
check "식별자는 세트의 나머지 파일에서 다시 계산된다" "$SET_ID" \
  "$( cd "$ORCH/load-set.d" && find . -type f ! -path ./id | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1 )"
check "고정 다이제스트는 세트가 없는 소스 트리와 같은 식으로 잰다" "$(pin_of digest)" \
  "$( . "$SRC/orchestrator/pin.sh"
      cp -R "$RD/plugin/cc-cmds" "$WORK/bare" && rm -rf "$WORK/bare/orchestrator/load-set.d" && pin_digest "$WORK/bare" )"
rm -rf "$WORK/bare"

# Small gates of a few lines. mk_gate <name> <extra top-level text> writes one.
mk_gate() {
  local d="$WORK/small/$1/orchestrator"
  mkdir -p "$d"
  cp "$SRC/orchestrator/load-set.sh" "$d/"
  {
    printf '%s\n' '#!/usr/bin/env bash' 'GATE_DIR=${BASH_SOURCE[0]%/*}' \
      'first() {' '  printf "%s\n" "}"' '}' \
      'gate_main() { first; }'
    printf '%s\n' "$2"
    printf '%s\n' 'if [ "${CC_GATE_SOURCE_ONLY:-0}" = "1" ]; then' \
      '  return 0 2>/dev/null || exit 0' 'fi' 'gate_main "$@"' 'exit'
  } > "$d/gate.sh"
}
# small_set <name> — "<load-set>|<reason>|<있음|없음>" after the pin's builder.
small_set() {
  ( . "$SRC/orchestrator/pin.sh"
    pin_load_set_make "$WORK/small/$1" >/dev/null 2>&1
    [ "$PIN_LOAD_SET" = - ] || PIN_LOAD_SET=세트
    printf '%s|%s|' "$PIN_LOAD_SET" "$PIN_LOAD_SET_REASON"
    [ -e "$WORK/small/$1/orchestrator/load-set.d" ] && printf 있음 || printf 없음 )
}
mk_gate plain ''
check "작은 게이트도 세트가 된다" "$(small_set plain)" "세트|-|있음"
# The variable holds what the function looked like while the file was loading:
# its text in the whole file, the stand-in in the core.
mk_gate differs 'SEEN=$(declare -f first)'
check "잘라 읽은 결과가 원본과 다르면 세트를 지우고 이유를 남긴다" \
  "$(small_set differs)" "-|함수나 변수가 원본과 다릅니다|없음"
mk_gate place 'HERE=${BASH_SOURCE[0]##*/}'
check "모르는 BASH_SOURCE 형태는 세트를 만들지 않는다" \
  "$(small_set place)" "-|모르는 BASH_SOURCE 형태: gate.sh|없음"
mk_gate source '. "$HOME/x.sh"'
check "모르는 소스 줄은 세트를 만들지 않는다" \
  "$(small_set source)" "-|모르는 소스 줄: gate.sh|없음"
mk_gate return '[ -z "" ] || true
return 0'
check "모르는 최상위 return 은 세트를 만들지 않는다" \
  "$(small_set return | sed 's/gate\.sh:[0-9]*/gate.sh:N/')" "-|모르는 최상위 return·exit: gate.sh:N|없음"
mk_gate stale ''
mkdir -p "$WORK/small/stale/orchestrator/load-set.d/f"
printf 'planted\n' > "$WORK/small/stale/orchestrator/load-set.d/f/planted"
check "소스에 있던 같은 이름의 디렉터리는 세트에 섞이지 않는다" \
  "$(small_set stale)/$( [ -e "$WORK/small/stale/orchestrator/load-set.d/f/planted" ] && printf 남음 || printf 지움 )" \
  "세트|-|있음/지움"

# ---------------------------------------------------------------------------
# The record beside the copy, and the fixture run
# ---------------------------------------------------------------------------
cp "$PINF" "$WORK/pin.orig"
# record <value|없음> — the record with that `load-set` value, or without the key.
record() {
  if [ "$1" = 없음 ]; then grep -v '^load-set' "$WORK/pin.orig" > "$PINF"
  else awk -F'\t' -v OFS='\t' -v v="$1" '$1 == "load-set" { $2 = v } { print }' "$WORK/pin.orig" > "$PINF"
  fi
}

# One clock for every shell that asks `date`. A call that converts a given time
# keeps its own. It is an exported function and not a command on PATH, because
# the driver puts the system directories in front of whatever PATH it is given.
NOW=1790000000
REAL_DATE=$(type -P date)
if "$REAL_DATE" -d @0 +%s >/dev/null 2>&1; then DATE_AT="-d @$NOW"; else DATE_AT="-r $NOW"; fi
export REAL_DATE DATE_AT
date() {
  local a
  for a in "$@"; do case "$a" in -r|-j|-d|--date*|-f) "$REAL_DATE" "$@"; return ;; esac; done
  # shellcheck disable=SC2086 # the option and its value are two words
  "$REAL_DATE" $DATE_AT "$@"
}

sha() { shasum -a 256 | cut -d' ' -f1; }

# fixture <root> — an opened run's inputs: a repository, a manifest, a grant.
fixture() {
  local r="$1" f td pd bd line m
  mkdir -p "$r/u8/wt" "$r/u8/bin" "$r/home" "$r/gh-offline" || return 1
  cp -R "$FIX/repo/." "$r/u8/wt/"; cp -R "$FIX/bin/." "$r/u8/bin/"; cp -R "$FIX/top/." "$r/u8/"
  chmod +x "$r/u8/bin/noop" "$r/u8/bin/metrics-noop"
  ( cd "$r/u8/wt" && git init -q . && git config user.email t@example.invalid && git config user.name T \
      && git add -A && git commit -qm fixture && git branch -M main ) >/dev/null 2>&1 || return 1
  mkdir -p "$r/u8/wt/docs/pipeline-run"; cp -R "$FIX/wt-docs/." "$r/u8/wt/docs/"
  for f in "$r/u8/plan.md" "$r/u8/wt/docs/pipeline-grant/R1.md"; do
    sed "s|@ROOT@|$r|g" "$f" > "$f.fill" && mv "$f.fill" "$f"
  done
  m="$r/u8/plan.md"
  td=$(grep '^- `target` ' "$m" | sed 's/[[:space:]]\{1,\}/ /g' | LC_ALL=C sort | sha)
  pd=$(awk '/^```json$/ { f = 1; next } f && /^```$/ { exit } f' "$m" | sha)
  sed -e "s|@TD@|$td|" -e "s|@PD@|$pd|" "$m" > "$m.fill" && mv "$m.fill" "$m"
  bd=$(CC_ORCH_SOURCE_ONLY=1 MANIFEST="$m" "$BASH" -c '. "$1/run.sh"; MANIFEST="$2"; binding_set_bytes' _ "$SRC/orchestrator" "$m" | sha)
  : > "$m.fill"
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line" >> "$m.fill"
    [ "$line" = "## 인가" ] && printf '**구속 다이제스트**: %s\n' "$bd" >> "$m.fill"
  done < "$m"
  mv "$m.fill" "$m"
}

seat_env() {
  # seat_env <root> — the environment of every call below, set in a subshell.
  export -f date
  export HOME="$1/home" XDG_STATE_HOME="$1/state" XDG_CONFIG_HOME="$1/config" \
    CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 CC_CMDS_GATE_PATH_DISABLE_PREPEND=1 CC_CMDS_SESSION_NOTIFY=0 \
    CC_CMDS_ATTENTION=off CC_CMDS_ATTENTION_ROOT="$1/attention-absent" CC_GATE_PIN_DISABLE=1 \
    CC_GATE_PIN_SYNC_DISABLE=1 CC_CMDS_AUTOPILOT_AUTO_RESOLVE=0 CC_CLAUDE_BIN="$1/u8/bin/noop" \
    CC_GATE_STAGE_POLICY_SOURCES="$1/no-such-map" CC_GATE_PERSONAL_RULES_SOURCE="$1/u8/personal-untagged.md" \
    CC_METRICS_COLLECTOR="$1/u8/bin/metrics-noop" CC_METRICS_FILING_FILE="$1/no-such-metrics-filing" \
    CC_HALT_STOPS="$1/u8/bin/noop" CC_HALT_BACKLOG="" GH_CONFIG_DIR="$1/gh-offline" GH_HOST=invalid.invalid \
    GH_TOKEN="" GITHUB_TOKEN="" GIT_AUTHOR_DATE="$NOW +0000" GIT_COMMITTER_DATE="$NOW +0000"
  unset GATE_PACE_ROOT GATE_ACT_CWD TMUX TMUX_PANE CLAUDE_CODE_SESSION_ID CLAUDE_PROJECT_DIR
}

# call <label> <argv...> — one gate call, its four answers put on the transcript.
# `@H@` in an argument is the digest of a snapshot taken just before.
T="" M="" H="" N=0
call() {
  local label="$1" rc=0 a; shift
  local -a args=()
  for a in "$@"; do args[${#args[@]}]=${a//@H@/$H}; done
  N=$((N + 1))
  perl -e 'alarm 120; exec @ARGV or exit 127' "$BASH" "$ORCH/gate.sh" ${args[@]+"${args[@]}"} \
    >"$T/$N.out" 2>"$T/$N.raw" </dev/null || rc=$?
  # The host queue's admission line carries two process ids.
  sed '/^hostq: /s/[0-9][0-9]*/N/g' "$T/$N.raw" > "$T/$N.err"; rm -f "$T/$N.raw"
  printf '%s\n' "$rc" > "$T/$N.rc"; printf '%s\n' "$label" > "$T/$N.label"
}
digest() { H=$("$BASH" "$ORCH/gate.sh" snapshot --manifest "$M" --fields H 2>/dev/null </dev/null); }
seg_row() {
  digest
  call "장부 act 가 세그먼트 행을 쓴다" act --manifest "$M" --kind segment --target front --segment S1 --cutpoint 커밋 \
    --surface 읽기 --snapshot-digest @H@ --rationale 픽스처 -- "워크트리=$1/u8/wt" 상태=실행중 선행=없음
}
ex() {  # ex <label> <surface> <argv...> — an `exec` of segment S1
  local label="$1" s="$2"; shift 2
  call "$label" exec --manifest "$M" --target front --segment S1 --cutpoint 커밋 --surface "$s" \
    --snapshot-digest @H@ --rationale 시험 "$@"
}
as_stage() { CC_PIPELINE_STAGE_ID="S1#1"; CC_PIPELINE_SEGMENT=S1; export CC_PIPELINE_STAGE_ID CC_PIPELINE_SEGMENT; }

CASES="allow refuse words chain clause"
play_allow() {
  seg_row "$1"; as_stage; digest
  ex "읽기 exec 가 통과한다" 읽기 --emit-digest -- true
  digest
  ex "실패한 행위의 종료 코드가 지나간다" 읽기 -- cat "$1/no-such-file"
  call "스테이지의 전체 스냅숏" snapshot --manifest "$M"
  unset CC_PIPELINE_STAGE_ID CC_PIPELINE_SEGMENT
  call "좌석의 전체 스냅숏" snapshot --manifest "$M"
}
play_refuse() {
  seg_row "$1"; as_stage
  H=0000
  ex "낡은 다이제스트는 4" 읽기 -- true
  digest
  ex "등급 불일치는 6" 읽기 -- touch "$1/u8/wt/b.txt"
  # One switch decides whether a blocked reach waits for a person or parks.
  ex "막힌 도달은 승인을 기다리며 5" 트리밖쓰기 --reach 미상 -- touch "$1/out.txt"
  digest
  export CC_CMDS_AUTOPILOT_AUTO_RESOLVE=1
  ex "자동 해소가 켜지면 막힌 도달은 11" 트리밖쓰기 --reach 미상 -- touch "$1/out2.txt"
  export CC_CMDS_AUTOPILOT_AUTO_RESOLVE=0
  call "선언 없는 대상은 거절된다" exec --manifest "$M" --target nowhere --segment S1 --cutpoint 커밋 --surface 읽기 \
    --snapshot-digest "$H" --rationale 시험 -- true
}
play_words() {
  call "인자 없는 호출"
  call "모르는 동사" no-such-verb
  call "도움말" --help
  call "없는 매니페스트" snapshot --manifest "$1/none.md"
  call "등급 물음" grade --manifest "$M" -- git push origin main
  call "수락 보기" accept-view --manifest "$M"
  call "도달 물음" reach-screen --manifest "$M" --target front --surface 읽기 -- git status
}
play_chain() {
  local led="$1/u8/wt/docs/pipeline-run/R1.md"
  seg_row "$1"; digest
  sed 's/상태=실행중/상태=실행증/' "$led" > "$led.x" && mv "$led.x" "$led"
  ex "끊긴 원장에서 멈추고 종료 트랩을 지난다" 읽기 -- true
}
play_clause() {
  # What the dispatch half of a detached clause leaves for `clause-run`.
  local rd="$1/state/cc-cmds/run/R1" led="$1/u8/wt/docs/pipeline-run/R1.md" tree="$1/u8/wt-run-R1-cx-C1-1" prev row
  seg_row "$1"
  ( cd "$1/u8/wt" && git worktree add -q --detach "$tree" HEAD ) >/dev/null 2>&1
  mkdir -p "$rd/clause-exec"
  printf 'm-C1-1\n' > "$rd/clause-exec/C1#1.launch"
  printf 'true\0' > "$rd/clause-exec/C1#1.argv"
  printf 'x\n' > "$rd/clause-exec/C1#1.mark"
  prev=$(grep '^- `' "$led" | tail -n 1 | tr -d '\n' | sha)
  row='- `종료 절 분리 시작` | 절=C1 | 회차=1 | 명령=true | 명령 sha256='$(printf true | sha)' | 축2=읽기 | 실효 표면=읽기 | 결속=- | 사전 인가 행=- | 커밋='$(cd "$1/u8/wt" && git rev-parse HEAD)' | 트리=- | 트리 출처=- | 대상=front | 절단점=커밋 | 유도 절단점=커밋 | 시한=600 | 시한 끝=- | 감독 토큰=m-C1-1 | prev='
  printf '%s%s\n' "$row" "$prev" >> "$led"
  call "표지가 다른 분리 실행은 거절된다" clause-run --manifest "$M" --target front --clause C1 --round 1 --nonce other
  # The refused call took the launch token with it.
  printf 'm-C1-1\n' > "$rd/clause-exec/C1#1.launch"
  call "분리한 종료 절을 돌린다" clause-run --manifest "$M" --target front --clause C1 --round 1 --nonce m-C1-1
}

# play <pass> — every case through the gate at $ORCH, side by side.
play() {
  local c p pids="" rc=0
  for c in $CASES; do
    ( r="$WORK/root/$c"; T="$WORK/say/$1/$c"; M="$r/u8/plan.md"
      rm -rf "$r"; mkdir -p "$r" "$T"
      seat_env "$r"
      fixture "$r" || { printf '픽스처 실패\n' > "$T/broken"; exit 1; }
      cd "$r/u8/wt" || exit 1
      "play_$c" "$r"
      cp "$r/u8/wt/docs/pipeline-run/R1.md" "$T/ledger" 2>/dev/null || : > "$T/ledger"
      # A clause's output opens with the seconds it waited in the host queue. The
      # output is compared with that number as N, and so is the row's gist; the
      # output's digest in the row — the ledger's last, so no `prev` rests on it —
      # is left out.
      cat "$r"/state/cc-cmds/run/R1/clause-exec/*.out 2>/dev/null \
        | sed 's/큐 대기 [0-9]*초/큐 대기 N초/' > "$T/clause-out"
      sed '/^- `종료 절 실행` /{ s/ | 출력 sha256=[0-9a-f]* / | 출력 sha256=N /; s/큐 대기 [0-9]*초/큐 대기 N초/; }' \
        "$T/ledger" > "$T/ledger.x" && mv "$T/ledger.x" "$T/ledger"
      # The names the run directory holds, a process id in one written as N.
      ( cd "$r" && find state -type f 2>/dev/null | sed 's/\.[0-9][0-9]*\(\.\|$\)/.N\1/g' | LC_ALL=C sort ) > "$T/names"
    ) &
    pids="$pids $!"
  done
  for p in $pids; do wait "$p" || rc=1; done
  return "$rc"
}

# same <pass a> <pass b> — each case's calls and ledger, compared.
same() {
  local c f n label
  for c in $CASES; do
    n=0
    for f in "$WORK/say/$1/$c"/*.rc; do
      [ -f "$f" ] || continue
      f=${f%.rc}; n=$((n + 1)); label=$(cat "$f.label")
      local g="$WORK/say/$2/$c/${f##*/}" diffs="" k
      for k in rc out err; do cmp -s "$f.$k" "$g.$k" || diffs="$diffs $k"; done
      if [ -z "$diffs" ]; then ok "$1=$2 $c: $label (rc $(cat "$f.rc"))"
      else
        bad "$1=$2 $c: $label" "다른 것:$diffs"
        for k in $diffs; do diff "$f.$k" "$g.$k" | sed -n '1,12p' | cut -c1-400 | sed 's/^/    /' >&2; done
      fi
    done
    [ "$n" -gt 0 ] || bad "$1=$2 $c" "호출이 하나도 돌지 않았습니다"
    for f in ledger names clause-out; do
      if cmp -s "$WORK/say/$1/$c/$f" "$WORK/say/$2/$c/$f"; then ok "$1=$2 $c: $f 가 같다"
      else
        bad "$1=$2 $c: $f 가 같다" "다르다"
        diff "$WORK/say/$1/$c/$f" "$WORK/say/$2/$c/$f" | sed -n '1,12p' | cut -c1-400 | sed 's/^/    /' >&2
      fi
    done
  done
}

# ---------------------------------------------------------------------------
# 2. CALLS
# ---------------------------------------------------------------------------
record -
play whole || bad "원본 게이트의 회차" "픽스처나 호출이 끝나지 않았습니다"
record "$SET_ID"
play set || bad "세트 게이트의 회차" "픽스처나 호출이 끝나지 않았습니다"
same whole set

# What the calls were chosen for, so that two gates failing alike do not pass.
rc_of() { cat "$WORK/say/whole/$1/$2.rc" 2>/dev/null; }
check "고른 호출이 고른 종료 코드로 끝났다" \
  "행=$(rc_of allow 1) 읽기=$(rc_of allow 2) 스냅숏=$(rc_of allow 4)/$(rc_of allow 5) 낡음=$(rc_of refuse 2) 등급=$(rc_of refuse 3) 도달=$(rc_of refuse 4)/$(rc_of refuse 5) 절=$(rc_of clause 3)" \
  "행=0 읽기=0 스냅숏=0/0 낡음=4 등급=6 도달=5/11 절=0"
check "실패한 행위와 끊긴 원장은 0 이 아니다" \
  "$( [ "$(rc_of allow 3)" != 0 ] && [ "$(rc_of chain 2)" != 0 ] && printf yes || printf no )" "yes"
check "분리한 종료 절이 끝 행을 썼다" \
  "$(grep -c '^- `종료 절 실행` ' "$WORK/say/whole/clause/ledger")" "1"

# ---------------------------------------------------------------------------
# 3. PLACE
# ---------------------------------------------------------------------------
places() {
  ( seat_env "$WORK/place"; mkdir -p "$WORK/place/home"
    CC_GATE_SOURCE_ONLY=1 "$BASH" -c '. "$1/gate.sh"; set +eu
      printf "%s\n" "$GATE_DIR" "$ORCH_DIR" "$(route__dir)" "$CC_NOTIFY_FOCUS" "$cc_notify_attention_lib" \
        "$cc_notify_session_adopt_lib" "$cc_liveness_src"
      LEDGER="$2"; apply_target_stopped front; printf "%s\n" "$?"
      ( self_check ); printf "%s\n" "$?"' _ "$ORCH" "$WORK/say/whole/allow/ledger" 2>&1 )
}
record -; places > "$WORK/places.whole"
record "$SET_ID"; places > "$WORK/places.set"
if cmp -s "$WORK/places.whole" "$WORK/places.set"; then ok "자기 자리를 찾는 함수와 변수가 같은 답을 낸다"
else bad "자기 자리를 찾는 함수와 변수가 같은 답을 낸다" "$(diff "$WORK/places.whole" "$WORK/places.set" | sed -n '1,10p')"; fi
check "그 답은 사본의 자리다" "$(sed -n 3p "$WORK/places.set")" "$ORCH"

# ---------------------------------------------------------------------------
# 4. FALLBACK
# ---------------------------------------------------------------------------
# path_of <orchestrator dir> — 세트 or 전체, by whether the set's variable stands.
path_of() {
  CC_GATE_SOURCE_ONLY=1 "$BASH" -c '. "$1/gate.sh" 2>/dev/null; printf "%s" "${GATE_LOAD_SET_DIR:+세트}"; [ -n "${GATE_LOAD_SET_DIR:-}" ] || printf 전체' _ "$1"
}
record "$SET_ID"; check "기록의 식별자가 같으면 세트를 읽는다" "$(path_of "$ORCH")" 세트
record "${SET_ID%?}x"; check "기록의 식별자가 다르면 전부 읽는다" "$(path_of "$ORCH")" 전체
record -; check "이유만 적힌 기록이면 전부 읽는다" "$(path_of "$ORCH")" 전체
record 없음; check "키가 없는 기록이면 전부 읽는다" "$(path_of "$ORCH")" 전체
record "$SET_ID"
mv "$ORCH/load-set.d/id" "$WORK/id"
check "세트에 id 가 없으면 전부 읽는다" "$(path_of "$ORCH")" 전체
mv "$WORK/id" "$ORCH/load-set.d/id"
check "고정되지 않은 트리는 전부 읽는다" "$(path_of "$SRC/orchestrator")" 전체

# A later generation reads its own record, not the first copy's.
mkdir -p "$RD/plugin.g2"; cp -R "$RD/plugin/cc-cmds" "$RD/plugin.g2/cc-cmds"
record -
printf 'schema\t1\nload-set\t%s\nload-set-reason\t-\n' "$SET_ID" > "$RD/plugin.g2/generation"
check "다시 고정한 세대는 자기 기록의 값으로 세트를 읽는다" \
  "$(path_of "$RD/plugin.g2/cc-cmds/orchestrator")/$(path_of "$ORCH")" "세트/전체"
record "$SET_ID"
printf 'schema\t1\nload-set\t-\nload-set-reason\t이유\n' > "$RD/plugin.g2/generation"
check "그 세대의 기록이 비면 첫 사본의 기록을 빌리지 않는다" \
  "$(path_of "$RD/plugin.g2/cc-cmds/orchestrator")/$(path_of "$ORCH")" "전체/세트"
rm -rf "$RD/plugin.g2"

# A function file that is gone ends the call; the stand-in does not call itself.
# The words differ by shell: under `set -e` bash 3.2 ends at the `.` of a missing
# file with its own message, a later bash goes on to the stand-in's. Both name it.
mv "$ORCH/load-set.d/f/gate_main" "$WORK/gate_main"
rc=0
out=$(perl -e 'alarm 60; exec @ARGV or exit 127' "$BASH" "$ORCH/gate.sh" --help 2>&1 </dev/null) || rc=$?
mv "$WORK/gate_main" "$ORCH/load-set.d/f/gate_main"
case "$out" in *'적재 세트의 함수 파일을 읽지 못했습니다: gate_main'*|*'/load-set.d/f/gate_main: '*) out=적음 ;; esac
check "함수 파일이 없으면 1 로 끝나고 이름을 적는다" "$rc/$out" "1/적음"

# ---------------------------------------------------------------------------
# The gate before an edit, in the same directory
# ---------------------------------------------------------------------------
if [ -n "${CC_LOAD_SET_BASE:-}" ]; then
  [ -f "$CC_LOAD_SET_BASE/gate.sh" ] || die2 "CC_LOAD_SET_BASE 에 gate.sh 가 없습니다: $CC_LOAD_SET_BASE"
  record -
  mv "$RD/plugin" "$WORK/plugin.now"
  mkdir -p "$RD/plugin"; cp -R "$CC_LOAD_SET_BASE/.." "$RD/plugin/cc-cmds"
  rm -rf "$ORCH/load-set.d"
  play base || bad "견줄 게이트의 회차" "픽스처나 호출이 끝나지 않았습니다"
  same base whole
fi

printf 'test-load-set: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ]
