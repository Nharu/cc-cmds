#!/usr/bin/env bash
# test-pins.sh — `pins.sh`, the list of open runs with the version each is
# pinned to and its distance from the newest release.
#
# WHAT IS ASSERTED: every column of every line over one run root that mixes
# moved, held, old-format, fixed-graph, unpinned, sourceless and finished runs;
# that `--fetch` reads a release the source has not seen, and that a fetch that
# cannot be done costs one stderr line and not the list; and that nothing in the
# run root is written. The remote is a bare repository on disk.
#
# Compatibility: bash 3.2.

set -uo pipefail

export CC_CMDS_AUTOPILOT_NOTIFY=0
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
# shellcheck source=run-fixture.sh
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-pins.XXXXXX") || exit 2
WORK=$(cd "$WORK" && pwd -P) || exit 2
TREE="$WORK/tree"
export XDG_STATE_HOME="$TREE/state"
trap 'rm -rf "$WORK"' EXIT
fx_require_isolated_state

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf 'PASS: %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1"; [ -z "${2:-}" ] || printf '    %s\n' "$2"; }
check() {
  # check <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "기대 '$3', 관측 '$2'"; fi
}
has() {
  # has <name> <text> <part>
  case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' 이 없음 — 관측 '$2'" ;; esac
}
hasnt() {
  # hasnt <name> <text> <part>
  case "$2" in *"$3"*) bad "$1" "'$3' 이 있음 — 관측 '$2'" ;; *) ok "$1" ;; esac
}
tree_list() { find "$TREE" -print | LC_ALL=C sort; find "$TREE" -type f -exec cksum {} + | LC_ALL=C sort; }
refs_of() { ( cd "$1" && git for-each-ref ); }
tool() {
  # tool <arg>... — stdout in $WORK/out, stderr in $WORK/err, status in RC.
  RC=0
  ( cd "$WORK" && TMPDIR="$WORK/tmp" "$BASH" "$ORCH/pins.sh" "$@" ) > "$WORK/out" 2> "$WORK/err" || RC=$?
}
line_of() { awk -F'\t' -v id="$1" '$1 == id' "$WORK/out"; }
row() {
  # row <name> <run id> <field>... — the run's whole line.
  local name="$1" want="$2" f
  shift 2
  local id="$want"
  for f in "$@"; do want="$want"$'\t'"$f"; done
  check "$name" "$(line_of "$id")" "$want"
}

ROOT="$XDG_STATE_HOME/cc-cmds/run"
DOCS="$TREE/docs"
REMOTE="$WORK/remote.git"
PUB="$WORK/pub"
SRC="$WORK/src"
PLUGIN="$SRC/plugins/cc-cmds"
mkdir -p "$ROOT" "$DOCS" "$WORK/tmp" "$PUB"

# --- 원격과 원천 레포 --------------------------------------------------------
commit_version() {
  # commit_version <version> <message> — in the publishing clone, pushed.
  ( cd "$PUB" && mkdir -p plugins/cc-cmds/.claude-plugin \
    && printf '{\n  "name": "cc-cmds",\n  "version": "%s"\n}\n' "$1" > plugins/cc-cmds/.claude-plugin/plugin.json \
    && git add -A && git commit -qm "$2" && git push -q origin master )
}
git init -q --bare -b master "$REMOTE"
( cd "$PUB" && git init -q -b master . && git remote add origin "$REMOTE" )
commit_version 3.86.9 'chore(release): v3.86.9'
commit_version 3.86.16 'chore(release): v3.86.16'
commit_version 3.87.0 'chore(release): v3.87.0'
# Not a release: its title is not one, whatever its body and `plugin.json` say.
commit_version 9.9.9 'fix(meta): 설명을 고친다

chore(release): v9.9.9'
# Nor these: a release commit a merge brought in from a side branch, and a release
# title on a commit that leaves `plugin.json` alone.
( cd "$PUB" && git checkout -q -b side )
( cd "$PUB" && printf '{\n  "name": "cc-cmds",\n  "version": "8.0.0"\n}\n' > plugins/cc-cmds/.claude-plugin/plugin.json \
  && git commit -qam 'chore(release): v8.0.0' && git checkout -q master \
  && git merge -q --no-ff -m '곁가지를 합친다' side \
  && git commit -q --allow-empty -m 'chore(release): v8.1.0' && git push -q origin master )
git clone -q "$REMOTE" "$SRC"

# --- 런 ----------------------------------------------------------------------
C1=1111111111111111111111111111111111111111
C2=2222222222222222222222222222222222222222
kv() {
  # kv <file> <key> <value>...
  local f="$1"; shift
  while [ $# -ge 2 ]; do printf '%s\t%s\n' "$1" "$2"; shift 2; done > "$f"
}
run() {
  # run <id> [<first run row's field>] — a run whose ledger has that `run` row.
  fx_mkrun "$1"
  rm -f "$FX_LEDGER"
  FX_LEDGER="$DOCS/$1.md"
  printf '# 원장\n\n' > "$FX_LEDGER"
  fx_row run "run-id=$1" "${2:-베이스 추적 변경=없음}" "베이스 검사 기준선=녹색"
  fx_ledger_path
}
pin() {
  # pin <version> [<source>] [<base>] [<follow>] — the current run's `plugin-pin`.
  kv "$FX_RUN_DIR/plugin-pin" schema 1 source "${2:-$PLUGIN}" commit "$C1" version "$1" \
    base-branch "${3:-master}" follow "${4:-릴리스}" origin-url "$REMOTE"
}
old_pin() {
  # old_pin <version> — a pin taken before `follow` and `origin-url` existed.
  kv "$FX_RUN_DIR/plugin-pin" schema 1 source "$PLUGIN" commit "$C1" version "$1" base-branch master
}
state() {
  # state <result> <reason>
  kv "$FX_RUN_DIR/repin.state" result "$1" candidate-version 3.87.0 reason "$2" at 2026-01-01T00:00:00Z
}

run r01-first;  pin 3.86.16
run r02-moved;  pin 3.86.9; state 이동 -
kv "$FX_RUN_DIR/plugin-generation" generation 2 commit "$C2" version 3.87.0
run r03-held;   pin 3.86.16; state 보류 '산 실행'
run r04-old '베이스 청결=예'; old_pin 3.86.16; state 보류 '산 실행'
run r05-graph '베이스 청결=예'; pin 3.86.16; state 보류 '산 실행'
run r06-second; fx_row run "run-id=r06-second" '베이스 청결=예'; pin 3.86.16; state 보류 '인가 차이'
run r07-inside '메모=베이스 청결=예'; fx_row segment 세그먼트=A '베이스 청결=예'; pin 3.86.16
run r08-nopin
run r09-gone;   pin 3.86.16 "$WORK/no-such-dir" master 고정
run r10-nobase; pin 3.86.16 "$PLUGIN" - 고정
run r11-numeric; pin 3.86.9
run r12-noversion; pin -
run r13-nobranch; pin 3.86.16 "$PLUGIN" no-such-branch
run r14-otherledger '베이스 청결=예'; pin 3.86.16
mv "$FX_LEDGER" "$DOCS/other.md"; printf '%s\n' "$DOCS/other.md" > "$FX_RUN_DIR/ledger-path"
run r15-done;   pin 3.86.16; fx_done
run r16-emptydone; pin 3.87.0; : > "$FX_RUN_DIR/done"
run R00-upper;  pin 3.86.16
run .r00-dot;   pin 3.86.16
mkdir "$ROOT/r17"$'\t'"tab"
printf 'x\n' > "$ROOT/a-file"

# --- 기본 출력 ---------------------------------------------------------------
before=$(tree_list); refs_before=$(refs_of "$SRC")
tool
check '기본 실행은 종료 0' "$RC" 0
check '런 루트와 원장을 바꾸지 않음' "$(tree_list)" "$before"
check '첫 줄은 컬럼 이름' "$(sed -n 1p "$WORK/out")" \
  "$(printf '런 id\t세대\t고정 버전\t커밋\t최신 버전\t뒤처진 릴리스 수\tfollow\t마지막 결과\t사유')"
row '1세대, 시도한 적 없는 런' r01-first 1 3.86.16 111111111 3.87.0 1 릴리스 - -
row '옮긴 런은 현재 세대의 버전과 커밋' r02-moved 2 3.87.0 222222222 3.87.0 0 릴리스 이동 -
row '보류한 런은 그 사유' r03-held 1 3.86.16 111111111 3.87.0 1 릴리스 보류 '산 실행'
row '이전 형식이 다른 사유보다 앞섬' r04-old 1 3.86.16 111111111 3.87.0 1 - 보류 '이전 형식'
row '고정 그래프가 마지막 시도의 사유보다 앞섬' r05-graph 1 3.86.16 111111111 3.87.0 1 릴리스 보류 '고정 그래프'
row '게이트의 run 행 뒤에 온 드라이버의 run 행도 봄' r06-second 1 3.86.16 111111111 3.87.0 1 릴리스 보류 '고정 그래프'
row '다른 필드의 값 안에 든 글자와 다른 계열의 행은 세지 않음' r07-inside 1 3.86.16 111111111 3.87.0 1 릴리스 - -
row 'plugin-pin 이 없는 런' r08-nopin 1 '(고정 안 함)' - 미상 미상 - - '이전 형식'
row '원천이 없는 런' r09-gone 1 3.86.16 111111111 미상 미상 고정 - -
row '베이스를 모르는 런' r10-nobase 1 3.86.16 111111111 미상 미상 고정 - -
row '버전은 숫자로 비교' r11-numeric 1 3.86.9 111111111 3.87.0 2 릴리스 - -
row '고정 버전을 모르면 수도 모름' r12-noversion 1 미상 111111111 3.87.0 미상 릴리스 - -
row '원격 추적 ref 가 없는 브랜치' r13-nobranch 1 3.86.16 111111111 미상 미상 릴리스 - -
row '이름이 다른 원장은 읽지 않음' r14-otherledger 1 3.86.16 111111111 3.87.0 1 릴리스 - -
check '끝난 런은 나오지 않음' "$(line_of r15-done)" ''
row '빈 done 은 끝난 런이 아님' r16-emptydone 1 3.87.0 111111111 3.87.0 0 릴리스 - -
check '런은 이름의 바이트 순서로 한 줄씩, 점으로 시작하는 이름 포함' "$(sed 1d "$WORK/out" | cut -f1 | tr '\n' ' ')" \
  '.r00-dot R00-upper r01-first r02-moved r03-held r04-old r05-graph r06-second r07-inside r08-nopin r09-gone r10-nobase r11-numeric r12-noversion r13-nobranch r14-otherledger r16-emptydone '
check '탭이 든 이름만 표준 오류에 한 줄' "$(wc -l < "$WORK/err" | tr -d ' ')" 1
has '그 줄은 싣지 않았다고 말함' "$(cat "$WORK/err")" '이름에 제어 문자가 있어 싣지 않습니다'
cp "$WORK/out" "$WORK/out.plain"
GIT_DIR="$WORK/none.git" GIT_WORK_TREE="$WORK" tool
check '물려받은 GIT_DIR 이 답을 바꾸지 않음' "$(cat "$WORK/out")" "$(cat "$WORK/out.plain")"

tool --all
row '--all 은 끝난 런도 냄' r15-done 1 3.86.16 111111111 3.87.0 1 릴리스 - -
check '--all 은 나머지 런도 그대로 냄' "$(sed 1d "$WORK/out" | wc -l | tr -d ' ')" 18

# --- --fetch -----------------------------------------------------------------
commit_version 3.88.0 'chore(release): v3.88.0'
tool
row '가져오기 전에는 아는 최신' r01-first 1 3.86.16 111111111 3.87.0 1 릴리스 - -
check '--fetch 없이는 원천의 ref 를 바꾸지 않음' "$(refs_of "$SRC")" "$refs_before"
rmdir "$ROOT/r17"$'\t'"tab"
before=$(tree_list)
tool --fetch
check '--fetch 는 종료 0' "$RC" 0
check '가져온 런은 표준 오류에 나오지 않음' "$(cat "$WORK/err")" \
  'pins.sh: 가져오지 못했습니다 — r13-nobranch. 이미 있는 원격 추적 ref 로 냅니다'
row '--fetch 는 새 릴리스를 읽음' r01-first 1 3.86.16 111111111 3.88.0 2 릴리스 - -
row '같은 원천의 이전 형식 런도 새 릴리스를 읽음' r04-old 1 3.86.16 111111111 3.88.0 2 - 보류 '이전 형식'
check '--fetch 도 런 루트와 원장을 바꾸지 않음' "$(tree_list)" "$before"

mv "$REMOTE" "$REMOTE.away"
tool --fetch
check '원격을 읽지 못해도 종료 0' "$RC" 0
check '런마다가 아니라 브랜치마다 표준 오류 한 줄' "$(wc -l < "$WORK/err" | tr -d ' ')" 2
has '그 줄은 가져오지 못했다고 말함' "$(cat "$WORK/err")" '가져오지 못했습니다'
hasnt '그 줄에 URL 이 없음' "$(cat "$WORK/err")" "$REMOTE"
row '이미 있는 ref 의 값' r01-first 1 3.86.16 111111111 3.88.0 2 릴리스 - -
mv "$REMOTE.away" "$REMOTE"

# A run root of its own: one run per case, so no other run fetches for it.
XDG_STATE_HOME="$TREE/state2"
commit_version 3.89.0 'chore(release): v3.89.0'
run f1; pin 3.88.0
kv "$FX_RUN_DIR/plugin-pin" source "$PLUGIN" commit "$C1" version 3.88.0 base-branch master \
  follow 릴리스 origin-url "$WORK/elsewhere.git"
refs_before=$(refs_of "$SRC")
tool --fetch
has 'origin 이 고정한 URL 과 다르면 가져오지 않음' "$(cat "$WORK/err")" '가져오지 않았습니다'
check '그때 ref 는 그대로' "$(refs_of "$SRC")" "$refs_before"
row '그때 값은 아는 최신' f1 1 3.88.0 111111111 3.88.0 0 릴리스 - -
hasnt '그 줄에도 URL 이 없음' "$(cat "$WORK/err")" elsewhere

kv "$FX_RUN_DIR/plugin-pin" source "$PLUGIN" commit "$C1" version 3.88.0 base-branch master \
  follow 고정 origin-url -
tool --fetch
has '적은 URL 이 없으면 가져오지 않음' "$(cat "$WORK/err")" 'origin URL 이 없음'
check 'URL 이 없을 때도 ref 는 그대로' "$(refs_of "$SRC")" "$refs_before"

pin 3.88.0
( cd "$SRC" && git config core.sshCommand "touch $WORK/ran" )
tool --fetch
has '설정이 전송 명령을 정하면 가져오지 않음' "$(cat "$WORK/err")" '전송 방식을 정함'
check '전송 명령이 있을 때도 ref 는 그대로' "$(refs_of "$SRC")" "$refs_before"
( cd "$SRC" && git config --unset core.sshCommand )

# A fetch of `origin` by name would run this one, on a local remote too.
old_pin 3.88.0
( cd "$SRC" && git config remote.origin.uploadpack "touch $WORK/ran; git-upload-pack" )
tool --fetch
has 'origin 에서 가져올 때도 설정의 전송 명령을 막음' "$(cat "$WORK/err")" '전송 방식을 정함'
check '설정이 정한 전송 명령이 실행되지 않음' "$([ -e "$WORK/ran" ] && echo 실행됨)" ''
( cd "$SRC" && git config --unset remote.origin.uploadpack )

tool --fetch
row 'URL 을 적지 않은 이전 형식은 origin 에서 가져옴' f1 1 3.88.0 111111111 3.89.0 1 - - '이전 형식'

pin 3.88.0
run f2; kv "$FX_RUN_DIR/plugin-pin" source "$PLUGIN" commit "$C1" version 3.88.0 base-branch master \
  follow 릴리스 origin-url "$WORK/elsewhere.git"
run f3; pin 3.88.0
tool --fetch
check 'URL 이 다른 런의 안내 줄은 앞의 런이 가져왔어도 나옴' "$(cat "$WORK/err")" \
  'pins.sh: 가져오지 않았습니다 — f2: origin 이 다른 곳을 가리킴. 이미 있는 원격 추적 ref 로 냅니다'

# --- 기록된 값 ----------------------------------------------------------------
XDG_STATE_HOME="$TREE/state3"
run v1; pin 3.89.0; state 보류 $'산\033[31m\t실행\177'
run v2; kv "$FX_RUN_DIR/plugin-pin" source "$PLUGIN" commit '(미상)' version '(미상)' base-branch master follow 고정
run v3; kv "$FX_RUN_DIR/plugin-pin" source "$PLUGIN" commit '(미커밋)' version 3.89.0 base-branch master follow 고정
tool
row '값 안의 제어 문자는 공백으로' v1 1 3.89.0 111111111 3.89.0 0 릴리스 보류 '산 [31m 실행 '
row '기록이 (미상) 이면 커밋은 -, 버전은 미상' v2 1 미상 - 3.89.0 미상 고정 - -
row '(미커밋) 은 그대로' v3 1 3.89.0 '(미커밋)' 3.89.0 0 고정 - -
cp "$WORK/out" "$WORK/out.plain"
LC_ALL=C tool
check 'C 로케일에서도 한글이 깨지지 않음' "$(cat "$WORK/out")" "$(cat "$WORK/out.plain")"

# --- 부분 클론 ----------------------------------------------------------------
# Only the checked-out commit's blobs are here; the release commit's is not.
XDG_STATE_HOME="$TREE/state4"
PART="$WORK/part"
commit_version 9.9.8 'fix(meta): 설명을 다시 고친다'
( cd "$REMOTE" && git config uploadpack.allowFilter true )
git clone -q --filter=blob:none "file://$REMOTE" "$PART"
missing_of() { ( cd "$PART" && git rev-list --objects --all --missing=print | grep -c '^?' ); }
run p1; pin 3.88.0 "$PART/plugins/cc-cmds"
missing_before=$(missing_of)
tool
check '픽스처의 부분 클론에 없는 객체가 있음' "$([ "$missing_before" -gt 0 ] && echo 예)" 예
row '릴리스의 plugin.json 이 없으면 최신은 미상' p1 1 3.88.0 111111111 미상 미상 릴리스 - -
check '부분 클론에 없는 객체를 가져오지 않음' "$(missing_of)" "$missing_before"

# --- 인자와 런 루트 ----------------------------------------------------------
tool --nope
check '모르는 인자는 종료 2' "$RC" 2
check '모르는 인자는 목록을 내지 않음' "$(cat "$WORK/out")" ''
XDG_STATE_HOME="$TREE/none"
tool
check '없는 런 루트는 종료 1' "$RC" 1
check '없는 런 루트는 목록을 내지 않음' "$(cat "$WORK/out")" ''
mkdir -p "$XDG_STATE_HOME/cc-cmds/run"
tool
check '빈 런 루트는 컬럼 이름만' "$RC $(wc -l < "$WORK/out" | tr -d ' ')" '0 1'
check '임시 파일을 만들지 않음' "$(ls -A "$WORK/tmp")" ''

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
