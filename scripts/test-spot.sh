#!/usr/bin/env bash
# Test driver for the spot run interface plugins/cc-cmds/hostq/spot.sh.
#
# spot.sh and the real classify.sh are copied into a temporary bin directory
# with a mock spot-exec.sh and a mock hostq.sh beside them; the mocks take
# their behaviour from files in that directory and record what they were
# given there. HOME and the XDG directories are moved under the temporary
# directory, so no registration, notice or run directory of this host is read
# or touched. The real hostq.sh is called only for its own exit codes, against
# a store of its own.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
src="$repo_root/plugins/cc-cmds/hostq"
# shellcheck source=wait-fixture.sh
. "$script_dir/wait-fixture.sh"

for f in spot.sh classify.sh hostq.sh; do
  if [[ ! -x "$src/$f" ]]; then
    echo "FAIL: not executable: $src/$f" >&2
    exit 2
  fi
done

# Test doubles and pipeline values of the caller would change every verdict.
for nm in $(compgen -e); do
  case "$nm" in
    CC_PIPELINE_*|HOSTQ_TEST_*|CC_?*_TEST_*|FLEET_?*_TEST_*) unset "$nm" ;;
    CC_CHECK_PUSH_MAKE|CC_TEST_TREE_GATE|CC_TEST_TREE_SHARD|CC_TEST_TREE_MAKE|CC_TEST_TREE_GH) unset "$nm" ;;
    CC_CHECK_PUSH_LOAD_SAMPLE|CC_CHECK_PUSH_REQUIRED_CONTEXTS) unset "$nm" ;;
    CC_HOSTQ_*|GIT_DIR|GIT_WORK_TREE|GIT_INDEX_FILE|SAFE_*|MY_*|API_TOKEN) unset "$nm" ;;
  esac
done

passed=0
failures=0
work=$(mktemp -d "${TMPDIR:-/tmp}/test-spot.XXXXXX")
work=$(cd "$work" && pwd -P)
bgpids=()

cleanup() {
  local p
  for p in ${bgpids[@]+"${bgpids[@]}"}; do kill "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

export HOME="$work/home"
export XDG_STATE_HOME="$work/state"
export XDG_CONFIG_HOME="$work/config"
export XDG_DATA_HOME="$work/data"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_CONFIG_HOME/cc-cmds" "$XDG_DATA_HOME"
cfg="$XDG_CONFIG_HOME/cc-cmds/spot-repos.conf"
notice_dir="$XDG_STATE_HOME/cc-cmds/spot/notice"
rundir="$XDG_STATE_HOME/cc-cmds/spot/run"
T=$'\t'
PERLRESET='$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; exec { $ARGV[0] } @ARGV or exit 127;'

ok() { echo "PASS: $1"; passed=$((passed + 1)); }
bad() {
  echo "FAIL: $1"
  [[ -z "${2:-}" ]] || printf '  %s\n' "$2"
  failures=$((failures + 1))
}

sha() {
  if command -v shasum > /dev/null 2>&1; then shasum -a 256 "$1"; else sha256sum "$1"; fi | awk '{print $1}'
}

# --- fixtures ------------------------------------------------------------------

bin="$work/bin"

# Writes the mock executor and the mock queue into directory $1.
write_mocks() {
  cat > "$1/spot-exec.sh" <<'MOCK'
#!/usr/bin/env bash
d=$(cd "$(dirname "$0")" && pwd)
sha() {
  if command -v shasum > /dev/null 2>&1; then shasum -a 256 "$1"; else sha256sum "$1"; fi | awk '{print $1}'
}
case "${1:-}" in
  ready)
    [ ! -f "$d/ready.out" ] || cat "$d/ready.out"
    exit "$(cat "$d/ready.rc" 2>/dev/null || echo 0)"
    ;;
  run) shift ;;
  *) exit 9 ;;
esac
while [ "$#" -gt 0 ]; do
  case "$1" in
    --request) rq=$2; shift 2 ;;
    --result) rs=$2; shift 2 ;;
    --verdict) vf=$2; shift 2 ;;
    *) exit 9 ;;
  esac
done
printf '%s\n' "$PWD" > "$d/exec.cwd"
cat > "$d/exec.stdin"
cp "$rq/request" "$d/exec.request"
: > "$d/exec.called"
id=$(sed -n 's/^id=//p' "$rq/request")
mode=$(cat "$d/exec.mode" 2>/dev/null || echo ok)
wv() {
  printf 'v=1\n결과=%s\n종료코드=%s\n사유=%s\n실행id=%s\n시작=1700000000\n비용=0.12\n' "$1" "$2" "$3" "$id" > "$vf"
}
case "$mode" in
  notrun:*) wv 안돌았음 - "${mode#notrun:}"; exit 0 ;;
  none) exit 0 ;;
  badpair1) wv 돌았음 - -; exit 0 ;;
  badpair2) wv 안돌았음 0 상한; exit 0 ;;
  sleep)
    onsig() {
      printf '%s\n' "$1" > "$d/exec.sig"
      if [ -e "$d/../verdict" ]; then echo present > "$d/exec.sawverdict"; else echo absent > "$d/exec.sawverdict"; fi
      wv 안돌았음 - 중단
      exit 0
    }
    trap 'onsig TERM' TERM
    trap 'onsig INT' INT
    : > "$d/exec.started"
    while :; do sleep 0.1; done
    ;;
esac
exitc=$(cat "$d/exec.exit" 2>/dev/null || echo 0)
printf 'remote-out\n'
printf 'remote-out\n' > "$rs/output"
commit=$(sed -n 's/^commit=//p' "$rq/request")
tree=$(sed -n 's/^tree=//p' "$rq/request")
image=$(sed -n 's/^image=//p' "$rq/request")
mkdir -p "$rs/artifact"
arts=""
if [ ! -e "$d/exec.noart" ]; then
  for p in $(sed -n 's/^artifact=//p' "$rq/request"); do
    mkdir -p "$rs/artifact/$(dirname "$p")"
    printf 'art %s\n' "$p" > "$rs/artifact/$p"
    arts="${arts}artifact=$p $(sha "$rs/artifact/$p")
"
  done
fi
{
  echo v=1
  echo "id=$id"
  echo "request_sha256=$(sha "$rq/request")"
  echo "commit=$commit"
  echo "tree=$tree"
  echo "image=$image sha256:0123"
  echo "machine=Linux x86_64"
  echo "tools=bash=5.2"
  echo "started=1700000001"
  echo "ended=1700000009"
  echo "exit=$exitc"
  echo "output_sha256=$(sha "$rs/output")"
  printf '%s' "$arts"
  # exec.tar is the pack to send, exec.cline the line to write in its place.
  if [ -f "$d/exec.tar" ]; then
    cp "$d/exec.tar" "$rs/collect.tar.gz"
    [ -f "$d/exec.cline" ] || echo "collect=ok $(sha "$d/exec.tar") $(($(wc -c < "$d/exec.tar"))) $(cat "$d/exec.count")"
  fi
  cat "$d/exec.cline" 2>/dev/null
  echo "end=v1"
} > "$rs/result"
code=$exitc
z40=0000000000000000000000000000000000000000
edit() { sed "$1" "$rs/result" > "$rs/result.t" && mv "$rs/result.t" "$rs/result"; }
case "$(cat "$d/exec.mutate" 2>/dev/null)" in
  firstline) edit 's/^v=1$/v=2/' ;;
  noend) edit '/^end=/d' ;;
  dupkey) edit 's/^machine=.*/&\
machine=again/' ;;
  unknown) edit 's/^machine=.*/&\
extra=1/' ;;
  exitfmt) edit 's/^exit=.*/exit=300/' ;;
  imageid) edit "s/^image=.*/image=$image/" ;;
  id) edit 's/^id=.*/id=ffffffffffffffffffffffffffffffff/' ;;
  request_sha256) edit "s/^request_sha256=.*/request_sha256=${z40}000000000000000000000000/" ;;
  commit) edit "s/^commit=.*/commit=$z40/" ;;
  tree) edit "s/^tree=.*/tree=$z40/" ;;
  image) edit 's/^image=.*/image=other sha256:0123/' ;;
  exitmismatch) code=$((exitc + 7)) ;;
  outputsha) printf 'more\n' >> "$rs/output" ;;
  outputlink) cp "$rs/output" "$rs/output.real"; rm "$rs/output"; ln -s output.real "$rs/output" ;;
  artsha) printf 'more\n' >> "$rs/artifact/out/report.txt" ;;
  artunreq)
    printf 'x\n' > "$rs/artifact/extra.txt"
    edit "s|^end=v1\$|artifact=extra.txt $(sha "$rs/artifact/extra.txt")\\
end=v1|"
    ;;
  artlink)
    cp "$rs/artifact/out/report.txt" "$rs/real.txt"
    rm "$rs/artifact/out/report.txt"
    ln -s ../../real.txt "$rs/artifact/out/report.txt"
    ;;
  reqchange) printf 'hook.late=1\n' >> "$rq/request" ;;
  # One header byte: the size is the same and the pack can still be read.
  packsha) printf '\377' | dd of="$rs/collect.tar.gz" bs=1 seek=9 conv=notrunc 2>/dev/null ;;
  packlink) mv "$rs/collect.tar.gz" "$rs/real.gz"; ln -s real.gz "$rs/collect.tar.gz" ;;
  packgone) rm "$rs/collect.tar.gz" ;;
  headmove) git commit -q --allow-empty -m moved ;;
esac
printf 'v=1\n결과=돌았음\n종료코드=%s\n사유=-\n실행id=%s\n시작=1700000000\n비용=0.12\n' "$code" "$id" > "$vf"
exit 0
MOCK
  cat > "$1/hostq.sh" <<'MOCK'
#!/usr/bin/env bash
d=$(cd "$(dirname "$0")" && pwd)
printf '%s\n' "$@" > "$d/hostq.args"
printf '%s\n' "${CC_HOSTQ_PART_OF-unset}" > "$d/hostq.partof"
[ "${1:-}" = run ] || exit 2
shift
[ "${1:-}" = -- ] || exit 2
shift
exec "$@"
MOCK
  chmod 755 "$1/spot-exec.sh" "$1/hostq.sh"
}

# A fresh bin directory: spot.sh, the real classify.sh and both mocks.
fresh_bin() {
  rm -rf "$bin"
  mkdir -p "$bin"
  cp "$src/spot.sh" "$src/classify.sh" "$bin/"
  write_mocks "$bin"
}

mkrepo() {
  local dir=$1 url=${2:-}
  mkdir -p "$dir"
  (
    cd "$dir" || exit 1
    git init -q
    [ -z "$url" ] || git remote add origin "$url"
    mkdir -p web
    echo a > f
    echo w > web/x
    git add f web/x
    git commit -q -m init
  )
}

repo="$work/repo"
mkrepo "$repo" git@github.com:acme/widget.git

conf() {
  printf '%s\n' "$@" > "$cfg"
  chmod 600 "$cfg"
}

base_block=(
  "[acme/widget]"
  "enabled = 1"
  "macos = make ios"
  "secret = make deploy*"
  "local = make docs"
  "commit = make check-push"
  "commit = make check-push *"
  "commit = bash scripts/check-push.sh run"
  "commit = bash scripts/check-push.sh run *"
  "commit = bash -c *check-push*"
  "send = npm test"
  "send = npm test *"
  "send = npm ci"
  "send = make ios"
  "send = make deploy"
  "send = make docs"
  "send = bash -c *"
  "send = sudo *"
  "send = npm --prefix web test"
  "send = make check-push"
  "image = linux-1"
  "env = SAFE_*"
  "env = API_TOKEN"
  "env = MY_*"
  "artifact = out/report.txt"
)
base_conf() { conf "${base_block[@]}" "$@"; }

# Runs spot.sh with the arguments from directory $CWD (default: the repo);
# sets rc, out and err.
CWD=""
spot() {
  (cd "${CWD:-$repo}" && bash "$bin/spot.sh" "$@") > "$work/o" 2> "$work/e"
  rc=$?
  out=$(cat "$work/o")
  err=$(cat "$work/e")
}

# expect_class <name> <class> <repo> <reason> <command...>; --top is $TOP
# (default: the repo).
TOP=""
expect_class() {
  local name=$1 want="$2$T$3$T$4"
  shift 4
  spot class --top "${TOP:-$repo}" -- "$@"
  if [[ "$rc" == 0 && "$out" == "$want" ]]; then ok "class: $name"; else bad "class: $name" "got [$out] rc=$rc err=[$err]"; fi
}

fresh_bin
base_conf

# --- class output ----------------------------------------------------------------

expect_class "swift 는 등록 없이도 macos" macos acme/widget - swift test
expect_class "xcodebuild 는 macos" macos acme/widget - xcodebuild test
expect_class "xcrun -sdk 값 뒤의 swift 는 macos" macos acme/widget - xcrun -sdk macosx swift test
expect_class "xcrun --toolchain 값 뒤의 simctl 은 macos" macos acme/widget - xcrun --toolchain default simctl list
expect_class "문자열 조각의 xcodebuild 는 macos" macos acme/widget - bash -c 'echo hi && xcodebuild test'
expect_class "등록의 macos 가 send 와 함께 맞음" macos acme/widget - make ios
expect_class "등록의 secret 가 send 와 함께 맞음" stay acme/widget 비밀 make deploy
expect_class "등록의 local 이 send 와 함께 맞음" stay acme/widget 로컬결과 make docs
expect_class "어디에도 맞지 않으면 미등록" stay acme/widget 미등록 make lint
expect_class "send 에 맞으면 linux" linux acme/widget - npm test
expect_class "글롭 모양 make check-push" linux acme/widget - make check-push
expect_class "글롭 모양 make check-push *" linux acme/widget - make check-push CHECK_PUSH_SECTIONS=1
expect_class "글롭 모양 bash scripts/check-push.sh run" linux acme/widget - bash scripts/check-push.sh run
expect_class "글롭 모양 bash scripts/check-push.sh run *" linux acme/widget - bash scripts/check-push.sh run --x
expect_class "sudo 는 send 에 맞아도 미등록" stay acme/widget 미등록 sudo swift test
expect_class "첫 단어가 \$s 인 조각은 미등록" stay acme/widget 미등록 bash -c '$s test'
expect_class "\$'…' 로 만든 첫 단어는 미등록" stay acme/widget 미등록 bash -c "\$'\\x73wift' test"

# Row 3 and 5: no origin, no file, no block.
mkrepo "$work/noorigin"
TOP="$work/noorigin" CWD="$work/noorigin" expect_class "origin 이 없으면 레포 - 미등록" stay - 미등록 npm test
mv "$cfg" "$cfg.keep"
expect_class "등록 파일이 없으면 미등록" stay acme/widget 미등록 npm test
mv "$cfg.keep" "$cfg"
conf "[other/repo]" "enabled = 1" "send = npm test" "image = x"
expect_class "레포 블록이 없으면 미등록" stay acme/widget 미등록 npm test
base_conf

# Row 13: no HEAD commit.
mkdir -p "$work/empty"
(cd "$work/empty" && git init -q && git remote add origin https://github.com/acme/widget.git)
TOP="$work/empty" CWD="$work/empty" expect_class "HEAD 커밋이 없으면 커밋안됨" stay acme/widget 커밋안됨 npm test

# Row 15 and the commit exception.
echo new > "$repo/untracked"
expect_class "send 명령은 무시되지 않은 새 파일이 있으면 커밋안됨" stay acme/widget 커밋안됨 npm test
expect_class "commit 과 send 에 함께 맞는 명령은 더러운 트리에서도 linux" linux acme/widget - make check-push
rm -f "$repo/untracked"
echo changed > "$repo/f"
expect_class "send 명령은 고친 파일이 있으면 커밋안됨" stay acme/widget 커밋안됨 npm test
(cd "$repo" && git checkout -q -- f)
(cd "$repo" && git config status.showUntrackedFiles no)
echo new > "$repo/untracked"
expect_class "status.showUntrackedFiles=no 여도 새 파일을 본다" stay acme/widget 커밋안됨 npm test
rm -f "$repo/untracked"
(cd "$repo" && git config --unset status.showUntrackedFiles)

# The splitter and stripper the classification relies on (the five inputs of
# the design's first observation), on the real classify.sh.
v1() {
  (
    . "$src/classify.sh"
    hq_split "$1" || { echo split-failed; exit 0; }
    i=0
    res=""
    while [ "$i" -lt "$HQ_N" ]; do
      _hq_load_words "$i"
      hq_strip
      IFS=' '
      res="$res${HQ_W[*]};"
      unset IFS
      i=$((i + 1))
    done
    printf '%s' "$res"
  )
}
v1_case() {
  local got
  got=$(v1 "$2")
  if [[ "$got" == "$3" ]]; then ok "classify.sh: $1"; else bad "classify.sh: $1" "got [$got] want [$3]"; fi
}
v1_case "이은 명령은 조각 둘" "npm ci && npm test" "npm ci;npm test;"
v1_case "env -C 와 앞 변수를 벗긴다" "env -C web BAR=2 npm test" "npm test;"
v1_case "명령 치환은 단어에 남는다" 'echo "$(swift test)" && npm test' 'echo $(swift test);npm test;'
v1_case "리다이렉션 대상은 버린다" 'npm test > "$(swift test)"' "npm test;"
v1_case "here-doc 본문은 버린다" $'bash -s <<EOF\nswift test\nEOF\n' "bash -s;"

# A classify.sh missing one function the classification uses.
fresh_bin
printf '\nunset -f hq_strip\n' >> "$bin/classify.sh"
expect_class "함수 하나가 없는 classify.sh 는 설정오류" stay - 설정오류 npm test
fresh_bin

# --- the new sending rules ---------------------------------------------------------

CWD="$repo/web" expect_class "하위 디렉터리에서 부른 명령은 미등록" stay acme/widget 미등록 npm test
CWD="$repo/web" expect_class "하위 디렉터리의 commit 명령도 미등록" stay acme/widget 미등록 make check-push
TOP="$repo/web" CWD="$repo/web" expect_class "--top 이 최상위가 아니면 미등록" stay acme/widget 미등록 npm test
expect_class "env -C 는 미등록" stay acme/widget 미등록 env -C web npm test
expect_class "env 의 모르는 옵션은 미등록" stay acme/widget 미등록 env -S 'npm test'
expect_class "npm --prefix web test 는 보낸다" linux acme/widget - npm --prefix web test

expect_class "이은 실행 전체가 글롭에 맞음" linux acme/widget - bash -c 'npm ci && npm test'
expect_class "이은 실행의 조각이 secret 에 맞음" stay acme/widget 비밀 bash -c 'npm ci && make deploy'
expect_class "명령 치환 안의 swift 는 macos" macos acme/widget - bash -c 'echo $(swift test)'
expect_class "백틱 안의 secret 조각" stay acme/widget 비밀 bash -c 'echo `make deploy`'
# The piece around a substitution is judged by its own words.
expect_class "명령 치환을 품은 swift 조각은 macos" macos acme/widget - bash -c 'swift build -j $(sysctl -n hw.ncpu)'
expect_class "백틱을 품은 swift 조각은 macos" macos acme/widget - bash -c 'swift build -j `sysctl -n hw.ncpu`'
expect_class "명령 치환을 품은 xcrun swift 조각은 macos" macos acme/widget - bash -c 'xcrun -sdk macosx swift test $(true)'
expect_class "명령 치환을 품은 sudo 조각은 미등록" stay acme/widget 미등록 bash -c 'sudo make test $(nproc)'
expect_class "명령 치환을 품은 앞 변수 뒤의 secret 조각" stay acme/widget 비밀 bash -c 'SAFE_X=1 make deploy $(date +%s)'
expect_class "명령 치환을 품은 env 뒤의 secret 조각" stay acme/widget 비밀 bash -c 'env make deploy $(date)'
expect_class "치환 안에 명령이 없어도 바깥 secret 조각을 본다" stay acme/widget 비밀 bash -c 'make deploy $(X=1)'
expect_class "명령 치환을 품은 중첩 -c 문자열의 secret 조각" stay acme/widget 비밀 bash -c 'bash -c "make deploy" $(true)'
expect_class "명령 치환을 품은 eval 문자열의 secret 조각" stay acme/widget 비밀 bash -c 'eval "make deploy" $(true)'
expect_class "명령 치환을 품은 무해한 조각은 보낸다" linux acme/widget - bash -c 'npm test -- $(date +%s)'
expect_class "리다이렉션 대상의 명령 치환은 미등록" stay acme/widget 미등록 bash -c 'npm test > "$(swift test)"'
expect_class "here-doc 은 미등록" stay acme/widget 미등록 bash -c $'cat <<EOF\nswift test\nEOF'
expect_class "here-string 은 미등록" stay acme/widget 미등록 bash -c 'cat <<< x'
expect_class "나눌 수 없는 문자열은 미등록" stay acme/widget 미등록 bash -c "npm test 'open"

expect_class "허용된 앞 변수" linux acme/widget - SAFE_X=1 npm test
expect_class "허용되지 않은 앞 변수" stay acme/widget 미등록 FOO=1 npm test
expect_class "env 뒤의 허용되지 않은 변수" stay acme/widget 미등록 env FOO=1 npm test
expect_class "commit 명령의 맨 앞 변수는 예외" linux acme/widget - FOO=1 make check-push
expect_class "문자열 안의 앞 변수는 commit 예외가 없다" stay acme/widget 미등록 bash -c 'FOO=1 make check-push'

expect_class "앞 변수의 대역" stay acme/widget 대역 HOSTQ_TEST_NOW=1 npm test
expect_class "단어 속 대역" stay acme/widget 대역 bash -c 'CC_GATE_TEST_X=1 npm test'
CC_TEST_TREE_GATE=x expect_class "환경의 대역" stay acme/widget 대역 npm test
CC_TEST_SLOTS=4 expect_class "CC_TEST_SLOTS 는 대역이 아니다" linux acme/widget - npm test
CC_TEST_TREE_GATE='' expect_class "값이 빈 대역 변수는 켜진 것이 아니다" linux acme/widget - npm test
TOP="$work/noorigin" CWD="$work/noorigin" expect_class "대역은 등록보다 먼저" stay - 대역 HOSTQ_TEST_NOW=1 npm test

expect_class "정확한 이름의 비밀 변수는 넘긴다" linux acme/widget - API_TOKEN=x npm test
expect_class "글롭에만 맞는 비밀 이름은 앞 변수로 못 넘긴다" stay acme/widget 미등록 MY_TOKEN=1 npm test
[[ "$err" == *MY_TOKEN* ]] && ok "class: 글롭에 걸린 비밀 이름을 알린다" || bad "class: 글롭에 걸린 비밀 이름을 알린다" "$err"
MY_PASSWORD=p expect_class "환경의 비밀 이름은 넘기지 않고 linux" linux acme/widget - npm test
[[ "$err" == *MY_PASSWORD* ]] && ok "class: 환경의 비밀 이름을 알린다" || bad "class: 환경의 비밀 이름을 알린다" "$err"
SAFE_NL=$'a\nb' expect_class "넘길 변수의 값에 줄바꿈" stay acme/widget 미등록 npm test

mkrepo "$work/sub" git@github.com:acme/widget.git
(
  cd "$work/sub" || exit 1
  c=$(git rev-parse HEAD)
  git update-index --add --cacheinfo "160000,$c,mod"
  git commit -q -m sub
)
TOP="$work/sub" CWD="$work/sub" expect_class "서브모듈이 있는 커밋은 미등록" stay acme/widget 미등록 make check-push
mkrepo "$work/lfs" git@github.com:acme/widget.git
(
  cd "$work/lfs" || exit 1
  mkdir -p deep
  echo '*.bin filter=lfs diff=lfs merge=lfs -text' > deep/.gitattributes
  git add deep/.gitattributes
  git commit -q -m lfs
)
TOP="$work/lfs" CWD="$work/lfs" expect_class "하위 디렉터리의 LFS 선언이 있는 커밋은 미등록" stay acme/widget 미등록 npm test
[[ "$err" == *LFS* ]] && ok "class: LFS 까닭을 표준오류에 낸다" || bad "class: LFS 까닭을 표준오류에 낸다" "$err"

# --- the kind of a command -----------------------------------------------------------

mkrepo "$work/kind"
(
  cd "$work/kind" || exit 1
  mkdir -p scripts web/scripts
  for f in scripts/test-a.sh scripts/b-test.sh scripts/lint-c.sh scripts/other.sh web/scripts/test-w.sh; do echo : > "$f"; done
  git add -A
  git commit -q -m scripts
  echo : > scripts/test-new.sh
)
mkrepo "$work/android"
(
  cd "$work/android" || exit 1
  mkdir -p app/src/main
  echo x > app/src/main/AndroidManifest.xml
  git add -A
  git commit -q -m android
)
# Reads `<kind or ->[+out][+local]<tab><shell words>` lines and compares what
# sp_cmd_kind answers for each in repository $1.
kinds() {
  local line want got words n=0 wrong=""
  while IFS= read -r line; do
    want=${line%%"$T"*}
    words=${line#*"$T"}
    n=$((n + 1))
    got=$(
      . "$src/spot.sh"
      cd "$1" || exit 1
      SP_TOP=$1
      eval "set -- $words"
      sp_cmd_kind "$(git rev-parse HEAD)" "$@"
      if [ -z "$SP_CMD_KIND" ]; then echo -; exit; fi
      [ "$SP_CMD_OUT" = 0 ] || SP_CMD_KIND="$SP_CMD_KIND+out"
      [ "$SP_CMD_LOCAL" = 0 ] || SP_CMD_KIND="$SP_CMD_KIND+local"
      echo "$SP_CMD_KIND"
    )
    [[ "$got" == "$want" ]] || wrong="$wrong [$words → $got, 기대 $want]"
  done
  if [[ -z "$wrong" && "$n" -gt 0 ]]; then ok "kind: $2 ($n)"; else bad "kind: $2" "$wrong"; fi
}
K="$work/kind"
kinds "$K" "패키지 관리자의 스크립트" <<EOF
test${T}npm test
test${T}pnpm test
test${T}yarn test
test${T}npm run lint
test${T}npm run type-check
test${T}pnpm run tsc
test${T}yarn run test:unit
test${T}npm --prefix web run check
build+out${T}npm run build
build+out${T}pnpm run build:web
build+out${T}npm -w web run build
build+out${T}NODE_ENV=production npm run build
-${T}npm run test:e2e
-${T}npm run build:android
-${T}npm run test:unit-watch
-${T}npm run build:prod.release
-${T}npm run dev
-${T}npm run builder
-${T}npm ci
-${T}npm exec jest
EOF
kinds "$K" "npx 와 pnpm exec" <<EOF
test${T}npx jest
test${T}npx vitest run
test${T}pnpm exec eslint .
test${T}npx tsc --noEmit
build+out${T}npx tsc
build+out${T}pnpm exec tsc -p web
build+out${T}npx tsc --noEmit false
-${T}npx vitest
-${T}npx jest --watch
-${T}npx tsc --watch
-${T}npx cowsay
-${T}npx -c 'jest'
-${T}jest
-${T}vitest run
-${T}eslint .
-${T}tsc --noEmit
-${T}pytest
EOF
kinds "$K" "make 의 모든 목표" <<EOF
test${T}make test
test${T}make -j4 lint check-cheap V=1
test${T}make run/scripts/test-a.sh
build+out${T}make build
build+out${T}make test build-web
-${T}make
-${T}make test deploy
-${T}make check-items
-${T}make run/scripts/other.sh
EOF
kinds "$K" "커밋에 있는 스크립트" <<EOF
test${T}bash scripts/test-a.sh --x
test${T}scripts/b-test.sh
test${T}./scripts/lint-c.sh
test${T}bash $K/scripts/test-a.sh
test${T}bash -c 'cd web && bash scripts/test-w.sh'
-${T}bash scripts/test-w.sh
-${T}bash scripts/test-new.sh
-${T}bash scripts/other.sh
-${T}bash web/../../kind/scripts/test-a.sh
EOF
kinds "$K" "Gradle, Android 가 아닌 레포" <<EOF
gradle${T}./gradlew test
gradle${T}gradle :app:testDebugUnitTest lint
gradle+out${T}./gradlew build
gradle+out${T}./gradlew --console plain :lib:jar check
gradle-debug+out${T}./gradlew assembleDebug
gradle-debug+out${T}./gradlew :app:assembleFreeDebug bundleDebug
-${T}./gradlew
-${T}./gradlew assembleDebug installDebug
-${T}./gradlew assembleRelease
-${T}./gradlew publish
-${T}./gradlew -t test
EOF
kinds "$work/android" "Gradle, Android 레포" <<EOF
gradle${T}./gradlew testDebugUnitTest
gradle-debug+out${T}./gradlew assembleDebug
-${T}./gradlew build
-${T}./gradlew assemble
EOF
kinds "$K" "이은 명령과 리다이렉션" <<EOF
build+out${T}bash -c 'npm test && npm run build'
gradle+out${T}bash -c 'npm run build && ./gradlew test'
gradle-debug+out${T}bash -c './gradlew test && ./gradlew assembleDebug'
build+out${T}bash -c 'cd web && npm run build'
build+out${T}bash -c 'npm run build > /dev/null 2>&1'
build+out${T}bash -c 'npm run build 2>&1 && npm test </dev/null'
test${T}bash -c 'npm test -- -t "a > b"'
-${T}bash -c 'npm run build > out.log'
-${T}bash -c 'npm run build >> out.log'
-${T}bash -c 'npm run build 2> err.log'
-${T}bash -c 'npm run build &> /dev/null.log'
-${T}bash -c '> out.log && npm run build'
-${T}bash -c 'npm run build | tail'
-${T}bash -c 'npm run build; true'
-${T}bash -c 'npm run build || true'
-${T}bash -c 'npm run build & npm test'
-${T}bash -c '! npm run build'
-${T}bash -c 'npm ci && npm run build'
-${T}bash -c 'npm run build && cd web'
-${T}bash -c 'cd /tmp && npm run build'
-${T}bash -c 'cd ../x && npm run build'
-${T}bash -c 'npm run build -- \$(date)'
-${T}bash -c 'exec npm test && npm run build'
EOF
kinds "$K" "트리 밖을 가리키거나 트리에 쓰는 인자" <<EOF
build+out${T}npm run build -- --out $K/dist
-${T}npm run build -- --out /tmp/x
-${T}npm run build -- --out=/tmp/x
-${T}npm run build -- '~/x'
-${T}bash -c 'npm run build -- \$HOME/x'
-${T}npm run build -- $K/../x
test+local${T}npx jest -u
test+local${T}npx eslint --fix .
test+local${T}npm test -- --coverage
test+local${T}npx jest --outputFile=r.json
EOF

# --- registration ------------------------------------------------------------------

chmod 644 "$cfg"
expect_class "mode 644 는 설정오류" stay acme/widget 설정오류 npm test
spot ready
[[ "$rc" == 1 && "$out" == 설정없음 ]] && ok "ready: mode 644 는 설정없음" || bad "ready: mode 644 는 설정없음" "rc=$rc out=$out"
chmod 600 "$cfg"
conf "enabled = 1" "${base_block[@]}"
expect_class "첫 블록 앞의 키는 파일 전체 오류" stay acme/widget 설정오류 npm test
conf "${base_block[@]}" "[acme]"
expect_class "꼴이 틀린 블록 머리는 파일 전체 오류" stay acme/widget 설정오류 npm test
conf "${base_block[@]}" "[other/x]" "enabled = 1" "bogus = 1"
expect_class "다른 블록의 오류는 번지지 않는다" linux acme/widget - npm test
for bk in "bogus = 1" "noequals" "image =" "enabled = 2" "enabled = 1" "artifact = out/a b.txt" "artifact = /abs" "artifact = ../up" "env = BAD.NAME" "image = bad/name"; do
  conf "${base_block[@]}" "$bk"
  expect_class "블록 오류 「${bk}」 는 설정오류" stay acme/widget 설정오류 npm test
done
for bk in "collect = /abs" "collect = ../up" "collect = dist/*" "collect = **" "collect = a b" "collect ="; do
  conf "${base_block[@]}" "$bk"
  expect_class "블록 오류 「${bk}」 는 설정오류" stay acme/widget 설정오류 npm test
done
conf "${base_block[@]}" "collect = dist" "collect = *"
expect_class "collect 의 * 를 경로 뒤에 섞으면 설정오류" stay acme/widget 설정오류 npm test
conf "${base_block[@]}" "collect = *" "collect = dist"
expect_class "collect 의 * 를 경로 앞에 섞으면 설정오류" stay acme/widget 설정오류 npm test
conf "${base_block[@]}" "collect = *"
expect_class "collect 가 * 하나인 블록" linux acme/widget - npm test
conf "${base_block[@]}" "collect = dist" "collect = apps/web/out.txt"
expect_class "collect 가 경로 여럿인 블록" linux acme/widget - npm test
conf "[acme/widget]" "send = npm test" "image = x"
expect_class "enabled 가 없으면 설정오류" stay acme/widget 설정오류 npm test
conf "[acme/widget]" "enabled = 1" "send = npm test"
expect_class "send 가 있는데 image 가 없으면 설정오류" stay acme/widget 설정오류 npm test
conf "${base_block[@]}" "${base_block[@]}"
expect_class "같은 레포의 블록이 둘이면 설정오류" stay acme/widget 설정오류 npm test
conf "[acme/widget]" "enabled = 0" "bogus = 1"
expect_class "오류는 enabled = 0 보다 먼저" stay acme/widget 설정오류 npm test
conf "[acme/widget]" "enabled = 0" "send = npm test" "image = x"
expect_class "enabled = 0 은 꺼짐" stay acme/widget 꺼짐 npm test

rm -rf "$notice_dir"
conf "${base_block[@]}" "bogus = 1"
expect_class "알림 첫 호출" stay acme/widget 설정오류 npm test
n1=$(printf '%s\n' "$err" | grep -c 'spot: 등록 파일')
expect_class "알림 둘째 호출" stay acme/widget 설정오류 npm test
n2=$(printf '%s\n' "$err" | grep -c 'spot: 등록 파일')
[[ "$n1" == 1 && "$n2" == 0 ]] && ok "registry: 같은 내용의 오류는 한 번 알린다" || bad "registry: 같은 내용의 오류는 한 번 알린다" "n1=$n1 n2=$n2"
[[ "$err" != *bogus* ]] || bad "registry: 알림에 값을 적지 않는다"
conf "# 고침" "${base_block[@]}" "bogus = 1"
expect_class "내용이 바뀐 뒤" stay acme/widget 설정오류 npm test
n3=$(printf '%s\n' "$err" | grep -c 'spot: 등록 파일')
[[ "$n3" == 1 ]] && ok "registry: 내용이 바뀌면 다시 한 번 알린다" || bad "registry: 내용이 바뀌면 다시 한 번 알린다" "n3=$n3"
rm -rf "$notice_dir"
conf "[a.b/c]" "enabled = 1" "bogus = 1" "[a/b.c]" "enabled = 1" "bogus = 1"
spot class --top "$repo" -- npm test
n4=$(printf '%s\n' "$err" | grep -c 'spot: 등록 파일')
nf=$(find "$notice_dir" -type f | wc -l | tr -d ' ')
[[ "$n4" == 2 && "$nf" == 2 ]] && ok "registry: a.b/c 와 a/b.c 의 알림은 따로 나간다" || bad "registry: a.b/c 와 a/b.c 의 알림은 따로 나간다" "n4=$n4 nf=$nf"
rm -rf "$notice_dir"
mkdir -p "$(dirname "$notice_dir")"
: > "$notice_dir"
conf "${base_block[@]}" "bogus = 1"
expect_class "표시 파일을 만들 수 없음 1" stay acme/widget 설정오류 bash -c 'npm test'
expect_class "표시 파일을 만들 수 없음 2" stay acme/widget 설정오류 bash -c 'npm test'
[[ "$(printf '%s\n' "$err" | grep -c 'spot: 등록 파일')" -ge 1 ]] && ok "registry: 표시 파일을 만들 수 없으면 매번 알린다" || bad "registry: 표시 파일을 만들 수 없으면 매번 알린다" "$err"
rm -f "$notice_dir"
base_conf

# --- ready -------------------------------------------------------------------------

expect_ready() {
  local name=$1 wrc=$2 wout=$3
  spot ready
  if [[ "$rc" == "$wrc" && "$out" == "$wout" ]]; then ok "ready: $name"; else bad "ready: $name" "rc=$rc out=[$out] err=[$err]"; fi
}
rm -f "$bin/classify.sh"
expect_ready "classify.sh 가 없으면 도구없음" 1 도구없음
fresh_bin
mv "$cfg" "$cfg.keep"
expect_ready "등록 파일이 없으면 설정없음" 1 설정없음
mv "$cfg.keep" "$cfg"
conf "enabled = 1"
expect_ready "파일 전체의 오류는 설정없음" 1 설정없음
base_conf
rm -f "$bin/spot-exec.sh"
expect_ready "실행기가 없으면 실행기없음" 1 실행기없음
fresh_bin
conf "[acme/widget]" "enabled = 0" "[other/x]" "enabled = 0" "[bad/x]" "enabled = 1" "bogus = 1"
expect_ready "켜진 블록이 없고 꺼진 블록이 있으면 꺼짐" 1 꺼짐
conf "[bad/x]" "enabled = 1" "bogus = 1"
expect_ready "오류 없는 블록이 없으면 설정없음" 1 설정없음
base_conf
expect_ready "실행기의 0 은 0 이고 출력이 없다" 0 ""
echo 1 > "$bin/ready.rc"
echo 상한 > "$bin/ready.out"
expect_ready "실행기의 1 과 사유는 그대로" 1 상한
echo 뭐지 > "$bin/ready.out"
expect_ready "실행기의 모르는 사유는 실행기없음" 1 실행기없음
echo 4 > "$bin/ready.rc"
rm -f "$bin/ready.out"
expect_ready "실행기의 모르는 종료 코드는 실행기없음" 1 실행기없음
fresh_bin

# --- run -----------------------------------------------------------------------------

V="$work/verdict"
idn=0
# Sets RID to a new run id; called in this shell so the counter advances.
newid() { idn=$((idn + 1)); RID=$(printf '%032d' "$idn"); }
reset_mocks() {
  rm -f "$bin"/exec.* "$bin"/hostq.args "$bin"/hostq.partof "$bin"/ready.* "$work"/req.* "$work"/imp.*
}

# spot_run <command...>: runs `spot.sh run` from $CWD with a new id.
spot_run() {
  newid
  spot run --top "${TOP:-$repo}" --id "$RID" --verdict "$V" -- "$@"
}
vget() { sed -n "s/^$1=//p" "$V" 2>/dev/null; }
verdict_is() {
  local name=$1 res=$2 code=$3 reason=$4 got
  got="$(vget 결과)|$(vget 종료코드)|$(vget 사유)|$(vget 실행id)"
  if [[ "$got" == "$res|$code|$reason|$RID" && "$(head -n 1 "$V" 2>/dev/null)" == v=1 ]]; then
    ok "run: $name"
  else
    bad "run: $name" "got [$got] rc=$rc err=[$err]"
  fi
}
expect_notrun() {
  verdict_is "$1" 안돌았음 - "$2"
  [[ "$rc" == 75 ]] || bad "run: $1 — 종료 코드 75" "rc=$rc"
}

cat > "$work/hook-req.sh" <<REQ
#!/usr/bin/env bash
w="$work"
REQ
cat >> "$work/hook-req.sh" <<'REQ'
f=$CC_SPOT_REQUEST/request
printf '%s\n' "$@" > "$w/req.args"
printf '%s\n' "$CC_SPOT_REQUEST" > "$w/req.env"
sub() {
  awk -v k="$1" -v v="$2" 'index($0, k "=") == 1 { print k "=" v; next } { print }' "$f" > "$f.t" && mv "$f.t" "$f"
}
case "$(cat "$w/req.mode" 2>/dev/null)" in
  three) exit 3 ;;
  five) exit 5 ;;
  noend) exit 0 ;;
  fixed) sub commit 0000000000000000000000000000000000000000 ;;
  basechg) sub base 1111111111111111111111111111111111111111; sub base_branch main; sub prepare "echo hi" ;;
  undecided) sub undecided_exit 3 ;;
  macshare) sub mac_share 있음 ;;
  colladd) echo collect=extra >> "$f" ;;
  collchg) sub collect other ;;
  colldrop) grep -v '^collect=' "$f" > "$f.t" && mv "$f.t" "$f" ;;
  collkind) sub collect_kind gradle ;;
  sleep)
    trap 'echo TERM > "$w/req.sig"; exit 0' TERM
    : > "$w/req.started"
    while :; do sleep 0.1; done
    ;;
esac
echo hook.note=1 >> "$f"
echo end=v1 >> "$f"
REQ
cat > "$work/hook-imp.sh" <<IMP
#!/usr/bin/env bash
w="$work"
IMP
cat >> "$work/hook-imp.sh" <<'IMP'
: > "$w/imp.called"
printf '%s\n%s\n%s\n' "$CC_SPOT_REQUEST" "$CC_SPOT_RESULT" "${CC_HOSTQ_PART_OF-unset}" > "$w/imp.env"
if [ -e "$w/verdict" ]; then echo present > "$w/imp.verdict"; else echo absent > "$w/imp.verdict"; fi
case "$(cat "$w/imp.mode" 2>/dev/null)" in
  sleep)
    trap 'echo TERM > "$w/imp.sig"; exit 0' TERM
    : > "$w/imp.started"
    while :; do sleep 0.1; done
    ;;
  '') exit 0 ;;
  *) exit "$(cat "$w/imp.mode")" ;;
esac
IMP
chmod 755 "$work/hook-req.sh" "$work/hook-imp.sh"
commit_block=(
  "[acme/widget]"
  "enabled = 1"
  "commit = make check-push"
  "commit = make check-push *"
  "send = npm test"
  "send = npm test *"
  "image = linux-1"
  "env = SAFE_*"
  "artifact = out/report.txt"
  "request = bash $work/hook-req.sh \"\$@\""
  "import = bash $work/hook-imp.sh"
)

# The not-run reasons the front end gives.
reset_mocks
base_conf
spot_run npm test
verdict_is "보낸 명령이 돌았음" 돌았음 0 -
[[ "$rc" == 0 && "$out" == remote-out ]] && ok "run: 표준출력에 원격 출력만 있다" || bad "run: 표준출력에 원격 출력만 있다" "rc=$rc out=[$out]"
[[ "$(vget 시작)" == 1700000001 && "$(vget 비용)" == 0.12 ]] && ok "run: 시작은 결과의 started, 비용은 실행기의 값" || bad "run: 시작은 결과의 started, 비용은 실행기의 값" "$(cat "$V")"
[[ "$(cat "$bin/exec.cwd")" == "$repo" && ! -s "$bin/exec.stdin" ]] && ok "run: 실행기는 --top 에서 빈 표준입력으로 돈다" || bad "run: 실행기는 --top 에서 빈 표준입력으로 돈다" "$(cat "$bin/exec.cwd")"
[[ -f "$rundir/$RID/request/request" && -d "$rundir/$RID/result" ]] && ok "run: 실행 디렉터리에 request/ 와 result/" || bad "run: 실행 디렉터리에 request/ 와 result/"

mv "$cfg" "$cfg.keep"
reset_mocks
spot_run npm test
expect_notrun "등록 파일이 없으면 설정없음" 설정없음
mv "$cfg.keep" "$cfg"
rm -f "$bin/spot-exec.sh"
spot_run npm test
expect_notrun "실행기가 없으면 실행기없음" 실행기없음
fresh_bin
rm -f "$bin/classify.sh"
spot_run npm test
expect_notrun "classify.sh 가 없으면 도구없음" 도구없음
fresh_bin
conf "[acme/widget]" "enabled = 0" "send = npm test" "image = x" "[other/x]" "enabled = 1" "send = npm test" "image = x"
spot_run npm test
expect_notrun "레포 블록이 꺼져 있으면 꺼짐" 꺼짐
base_conf
spot_run make lint
expect_notrun "보낼 수 없는 명령은 요청거부" 요청거부
[[ ! -e "$bin/exec.called" ]] && ok "run: 요청거부면 실행기를 부르지 않는다" || bad "run: 요청거부면 실행기를 부르지 않는다"
for r in 자격없음 상한 동시상한 용량없음 시간초과; do
  reset_mocks
  echo "notrun:$r" > "$bin/exec.mode"
  spot_run npm test
  expect_notrun "실행기가 낸 $r" "$r"
done
reset_mocks
echo none > "$bin/exec.mode"
spot_run npm test
expect_notrun "실행기의 결과 파일이 없으면 결과없음" 결과없음
for m in badpair1 badpair2; do
  reset_mocks
  echo "$m" > "$bin/exec.mode"
  spot_run npm test
  expect_notrun "실행기 결과의 짝이 어긋나면 결과없음 ($m)" 결과없음
done

# Requests.
reset_mocks
base_conf
SAFE_VAR=hello API_TOKEN=t MY_PASSWORD=p spot_run npm test --flag 'a b' '%x' $'l\nm' ''
verdict_is "인자를 감싼 요청이 돌았음" 돌았음 0 -
keys=$(awk -F= '{print $1}' "$bin/exec.request" | uniq | tr '\n' ' ')
[[ "$keys" == "v id repo created commit tree base base_branch image prepare budget_secs undecided_exit mac_share artifact env arg end " ]] \
  && ok "request: 키와 순서" || bad "request: 키와 순서" "$keys"
args=$(sed -n 's/^arg=//p' "$bin/exec.request" | tr '\n' '|')
[[ "$args" == "npm|test|--flag|a%20b|%25x|l%0Am||" ]] && ok "request: 인자 감싸기(공백, %, 줄바꿈, 빈 인자)" || bad "request: 인자 감싸기" "$args"
envs=$(sed -n 's/^env=//p' "$bin/exec.request" | sort | tr '\n' '|')
[[ "$envs" == "API_TOKEN=t|SAFE_VAR=hello|" ]] && ok "request: 넘긴 변수는 env 가 허용한 것뿐" || bad "request: 넘긴 변수" "$envs"
[[ "$(sed -n 's/^repo=//p' "$bin/exec.request")" == acme/widget && "$(sed -n 's/^base=//p' "$bin/exec.request")" == 없음 \
  && "$(sed -n 's/^commit=//p' "$bin/exec.request")" == "$(cd "$repo" && git rev-parse HEAD)" \
  && "$(sed -n 's/^tree=//p' "$bin/exec.request")" == "$(cd "$repo" && git rev-parse 'HEAD^{tree}')" ]] \
  && ok "request: repo, base, commit, tree" || bad "request: repo, base, commit, tree" "$(cat "$bin/exec.request")"

(cd "$repo" && git update-ref refs/remotes/origin/main HEAD)
reset_mocks
base_conf "base = main" "prepare = npm ci"
spot_run npm test
[[ "$(sed -n 's/^base=//p' "$bin/exec.request")" == "$(cd "$repo" && git rev-parse HEAD)" \
  && "$(sed -n 's/^base_branch=//p' "$bin/exec.request")" == main && "$(sed -n 's/^prepare=//p' "$bin/exec.request")" == "npm ci" ]] \
  && ok "request: 등록의 base 와 prepare" || bad "request: 등록의 base 와 prepare" "$(cat "$bin/exec.request")"
reset_mocks
base_conf "base = nowhere"
spot_run npm test
expect_notrun "찾을 수 없는 베이스는 요청거부" 요청거부

conf "${commit_block[@]}"
reset_mocks
FOO=1 spot_run FOO=1 SAFE_A=2 make check-push
verdict_is "commit 명령이 돌았음" 돌았음 0 -
args=$(sed -n 's/^arg=//p' "$bin/exec.request" | tr '\n' '|')
[[ "$args" == "SAFE_A=2|make|check-push|" ]] && ok "request: commit 명령의 허용되지 않은 맨 앞 변수를 뺀다" || bad "request: commit 명령의 맨 앞 변수" "$args"
[[ "$(cat "$work/req.args" | tr '\n' '|')" == "FOO=1|SAFE_A=2|make|check-push|" && "$(cat "$work/req.env")" == "$rundir/$RID/request" ]] \
  && ok "request: request 명령은 원래 명령과 CC_SPOT_REQUEST 를 받는다" || bad "request: request 명령의 입력" "$(cat "$work/req.args")"
grep -q '^hook.note=1$' "$bin/exec.request" && ok "request: request 명령이 적은 hook 값이 나간다" || bad "request: hook 값"
for m in three:보낼것없음 five:요청거부 noend:요청거부 fixed:요청거부; do
  reset_mocks
  echo "${m%%:*}" > "$work/req.mode"
  spot_run make check-push
  expect_notrun "request 명령 ${m%%:*}" "${m#*:}"
  [[ ! -e "$bin/exec.called" ]] || bad "run: request 명령 ${m%%:*} 뒤 실행기를 부르지 않는다"
done
reset_mocks
echo basechg > "$work/req.mode"
spot_run make check-push
verdict_is "base 와 prepare 를 바꾼 요청은 나간다" 돌았음 0 -

# Result checks: every item made wrong one at a time.
conf "${base_block[@]}"
for m in firstline noend dupkey unknown exitfmt imageid reqchange id request_sha256 commit tree image exitmismatch outputsha outputlink artsha artunreq artlink; do
  reset_mocks
  echo "$m" > "$bin/exec.mutate"
  spot_run npm test
  expect_notrun "결과 확인 $m 은 결과거부" 결과거부
done
reset_mocks
: > "$bin/exec.noart"
spot_run npm test
verdict_is "요청한 파일이 결과에 없어도 결과는 유지" 돌았음 0 -
[[ "$err" == *out/report.txt* ]] && ok "run: 결과에 없는 요청 파일의 이름을 알린다" || bad "run: 결과에 없는 요청 파일의 이름을 알린다" "$err"
reset_mocks
echo 2 > "$bin/exec.exit"
spot_run npm test
verdict_is "원격 실패는 돌았음과 그 종료코드" 돌았음 2 -
[[ "$rc" == 2 ]] && ok "run: 돌았음의 종료 코드는 종료코드" || bad "run: 돌았음의 종료 코드는 종료코드" "rc=$rc"

# Import.
conf "${commit_block[@]}"
imp_case() {
  local name=$1 rexit=$2 imode=$3 res=$4 code=$5 reason=$6
  reset_mocks
  echo "$rexit" > "$bin/exec.exit"
  [ -z "$imode" ] || echo "$imode" > "$work/imp.mode"
  spot_run make check-push
  verdict_is "$name" "$res" "$code" "$reason"
}
imp_case "원격 0, import 0 은 돌았음 0" 0 "" 돌았음 0 -
imp_case "원격 0, import 1 은 돌았음 1" 0 1 돌았음 1 -
imp_case "원격 2, import 0 은 돌았음 2" 2 "" 돌았음 2 -
imp_case "원격 2, import 1 은 돌았음 2" 2 1 돌았음 2 -
imp_case "import 의 그 밖 코드는 결과거부" 0 4 안돌았음 - 결과거부
[[ "$(sed -n 2p "$work/imp.env")" == "$rundir/$RID/result" && "$(sed -n 3p "$work/imp.env")" == unset ]] \
  && ok "import: CC_SPOT_RESULT 를 받고 큐를 거치지 않는다" || bad "import: 환경" "$(cat "$work/imp.env")"
reset_mocks
echo present > "$V"
spot_run make check-push
[[ "$(cat "$work/imp.verdict")" == absent ]] && ok "run: import 가 도는 동안 결과 파일이 없다(예전 파일도 지운다)" || bad "run: import 가 도는 동안 결과 파일이 없다"
reset_mocks
echo undecided > "$work/req.mode"
echo 3 > "$bin/exec.exit"
spot_run make check-push
expect_notrun "undecided_exit 의 종료 코드는 미완" 미완
[[ ! -e "$work/imp.called" ]] && ok "import: 미완에서는 부르지 않는다" || bad "import: 미완에서는 부르지 않는다"
reset_mocks
echo macshare > "$work/req.mode"
spot_run make check-push
verdict_is "mac_share=있음 의 import" 돌았음 0 -
[[ "$(tr '\n' '|' < "$bin/hostq.args")" == "run|--|bash|-c|bash $work/hook-imp.sh|" && "$(cat "$bin/hostq.partof")" == "$RID" ]] \
  && ok "import: mac_share=있음 이면 옆 hostq.sh run 을 CC_HOSTQ_PART_OF 와 부른다" || bad "import: hostq 인자" "$(cat "$bin/hostq.args" 2>/dev/null) / $(cat "$bin/hostq.partof" 2>/dev/null)"
conf "[acme/widget]" "enabled = 1" "commit = make check-push" "image = linux-1"
reset_mocks
echo 5 > "$bin/exec.exit"
spot_run make check-push
verdict_is "import 가 없으면 원격 종료 코드" 돌았음 5 -

# Files a build made.
crepo="$work/crepo"
mkrepo "$crepo" git@github.com:acme/widget.git
(
  cd "$crepo" || exit 1
  printf 'dist/\nout\nDIST2/\n' > .gitignore
  mkdir pkg
  echo x > pkg/Main.txt
  git add -A
  git commit -q -m more
)
collect_block=(
  "[acme/widget]"
  "enabled = 1"
  "send = npm *"
  "send = ./gradlew *"
  "send = bash -c *"
  "commit = make build"
  "image = linux-1"
)
collect_conf() { conf "${collect_block[@]}" "$@"; }

# pack <type>|<mode>|<name>|<content, or the target of a link>...: the pack the
# mock executor sends, written byte by byte so that any name and type can be in it.
pack() {
  # shellcheck disable=SC2016
  perl -e '
    for (@ARGV) {
      my ($type, $mode, $name, $body) = split /\|/, $_, 4;
      my $link = $type eq "0" ? "" : $body;
      $body = "" if $type ne "0";
      my $h = pack "a100a8a8a8a12a12A8a1a100a6a2a32a32a8a8a155x12", $name, sprintf("%07o", oct $mode), "0000000", "0000000",
        sprintf("%011o", length $body), sprintf("%011o", 1700000000), "", $type, $link, "ustar", "00", "", "", "", "", "";
      substr($h, 148, 8) = sprintf "%06o\0 ", unpack "%32C*", $h;
      print $h, $body, "\0" x (-length($body) % 512);
    }
    print "\0" x 1024' -- "$@" | gzip -c > "$bin/exec.tar"
  echo "$#" > "$bin/exec.count"
}
crun() { TOP="$crepo" CWD="$crepo" spot_run "$@"; }
# The files of the work tree git does not track, with their contents.
ctree() {
  (cd "$crepo" && find . -path ./.git -prune -o ! -type d -print | LC_ALL=C sort | while IFS= read -r p; do
    git ls-files --error-unmatch "$p" > /dev/null 2>&1 || printf '%s=%s|' "${p#./}" "$(cat "$p" 2>/dev/null)"
  done)
}
cclean() { (cd "$crepo" && chmod -R u+w . && git clean -fdxq); }
req_collect() { sed -n '/^collect/p' "$bin/exec.request" | tr '\n' '|'; }

reset_mocks
collect_conf "artifact = out/report.txt" "collect = dist" "collect = apps/web/out" "env = SAFE_*"
pack
SAFE_A=1 crun npm run build
verdict_is "회수를 요청한 빌드, 파일 0개" 돌았음 0 -
keys=$(awk -F= '{print $1}' "$bin/exec.request" | uniq | tr '\n' ' ')
[[ "$keys" == "v id repo created commit tree base base_branch image prepare budget_secs undecided_exit mac_share artifact collect_kind collect env arg end " \
  && "$(req_collect)" == "collect_kind=build|collect=dist|collect=apps/web/out|" ]] \
  && ok "request: collect_kind 와 collect 는 artifact 뒤에 온다" || bad "request: collect 의 자리" "$keys $(req_collect)"
[[ "$err" == *"회수한 파일 0개"* ]] && ok "collect: 0개도 알린다" || bad "collect: 0개도 알린다" "$err"
# req_case <name> <want> <want of the notice> <command...>
req_case() {
  local name=$1 want=$2 notice=$3 seen=0
  shift 3
  reset_mocks
  [[ -z "$want" ]] || pack
  crun "$@"
  [[ "$err" != *"알아보지 못한 명령이라 결과를 회수하지 않는다"* ]] || seen=1
  [[ "$(req_collect)/$seen/$(vget 결과)" == "$want/$notice/돌았음" ]] && ok "request: $name" || bad "request: $name" "$(req_collect)/$seen $err"
}
collect_conf "collect = *"
req_case "자동 찾기와 Gradle 디버그 빌드" "collect_kind=gradle-debug|collect=*|" 0 ./gradlew assembleDebug
req_case "결과 파일이 있는 Gradle 작업" "collect_kind=gradle|collect=*|" 0 ./gradlew jar
req_case "테스트는 회수도 안내도 없다" "" 0 npm test
req_case "결과 파일이 없는 Gradle 작업도 안내가 없다" "" 0 ./gradlew check
req_case "알아보지 못한 명령은 안내하고 그대로 돈다" "" 1 bash -c 'npm run build | tail'
collect_conf
req_case "collect 가 없는 블록은 묻지도 않는다" "" 0 bash -c 'npm run build | tail'
collect_conf "collect = dist" "request = bash $work/hook-req.sh \"\$@\""
for m in colladd collchg colldrop collkind; do
  reset_mocks
  echo "$m" > "$work/req.mode"
  TOP="$crepo" CWD="$crepo" spot_run make build
  expect_notrun "request 명령의 $m 은 요청거부" 요청거부
  [[ "$err" == *"앞단이 정한 값"* ]] || bad "run: $m 의 까닭" "$err"
done
reset_mocks
pack
crun make build
verdict_is "request 명령이 collect 를 그대로 두면 나간다" 돌았음 0 -

# What the result says about the files.
collect_conf "collect = dist"
one='0|644|dist/a|new'
z64=$(printf '%064d' 0)
res_case() {
  local name=$1 res=$2 code=$3 reason=$4
  crun npm run build
  verdict_is "$name" "$res" "$code" "$reason"
  [[ -z "$(ctree)" ]] || bad "run: $name — 아무것도 놓지 않는다" "$(ctree)"
  cclean
}
for m in packsha packlink packgone; do
  reset_mocks
  pack "$one"
  echo "$m" > "$bin/exec.mutate"
  res_case "묶음 확인 $m 은 결과거부" 안돌았음 - 결과거부
done
for v in "ok $z64 5 1" "ok x 5 1" "ok" "fail" "ok $z64 5 1 1"; do
  reset_mocks
  pack "$one"
  echo "collect=$v" > "$bin/exec.cline"
  res_case "collect 의 값 [$v] 은 결과거부" 안돌았음 - 결과거부
done
reset_mocks
pack "$one"
echo "collect=ok $(sha "$bin/exec.tar") 1 1" > "$bin/exec.cline"
res_case "크기가 다르면 결과거부" 안돌았음 - 결과거부
reset_mocks
pack "$one"
echo 2 > "$bin/exec.count"
res_case "파일 수가 다르면 결과거부" 안돌았음 - 결과거부
reset_mocks
res_case "요청했는데 collect 가 없으면 결과거부" 안돌았음 - 결과거부
reset_mocks
printf 'collect=fail a\ncollect=fail b\n' > "$bin/exec.cline"
res_case "collect 가 두 번이면 결과거부" 안돌았음 - 결과거부
reset_mocks
echo 4 > "$bin/exec.exit"
res_case "0 이 아닌 종료 코드는 collect 없이 통과" 돌았음 4 -
reset_mocks
echo 4 > "$bin/exec.exit"
pack "$one"
res_case "0 이 아닌 종료 코드에 collect 가 있으면 결과거부" 안돌았음 - 결과거부
reset_mocks
pack "$one"
crun npm test
verdict_is "요청하지 않은 collect 는 결과거부" 안돌았음 - 결과거부
reset_mocks
echo "collect=fail 회수할 경로가 없다 — dist" > "$bin/exec.cline"
res_case "스팟의 회수 실패는 돌았음 1" 돌았음 1 -
[[ "$err" == *"회수할 경로가 없다 — dist"* && "$err" != *collect.tar.gz* ]] && ok "collect: 회수 실패의 까닭을 알린다" || bad "collect: 회수 실패의 까닭을 알린다" "$err"

# Placing.
reset_mocks
pack '0|755|web/dist/run.sh|#!/bin/sh' '0|600|web/dist/deep/er/a.txt|new a' '0|644|dist/가 b|ko' '0|644|web/dist/old|new old'
mkdir -p "$crepo/web/dist"
echo "old old" > "$crepo/web/dist/old"
echo keep > "$crepo/web/dist/keep"
(cd "$crepo" && echo web/dist >> .git/info/exclude && cd web && umask 022 && cd "$crepo" && exec bash "$bin/spot.sh" run --top "$crepo" --id "$(printf '%032d' 900001)" --verdict "$V" -- npm run build) > "$work/o" 2> "$work/e"
rc=$?
err=$(cat "$work/e")
[[ "$rc" == 0 && "$(ctree)" == 'dist/가 b=ko|web/dist/deep/er/a.txt=new a|web/dist/keep=keep|web/dist/old=new old|web/dist/run.sh=#!/bin/sh|' ]] \
  && ok "collect: 같은 자리에 놓고 덮어쓰고 다른 파일은 둔다" || bad "collect: 놓기" "rc=$rc $(ctree) $err"
modes=$(perl -e 'printf "%o ", (stat $_)[2] & 07777 for @ARGV' "$crepo/web/dist/run.sh" "$crepo/web/dist/deep/er/a.txt" "$crepo/web/dist/deep")
[[ "$modes" == "755 644 755 " ]] && ok "collect: 실행 비트를 지키고 나머지 모드는 부른 쪽의 umask 를 따른다" || bad "collect: 모드" "$modes"
[[ "$err" == *"회수한 파일 4개를 놓았다 — "*dist*web* ]] && ok "collect: 파일 수와 최상위 경로를 알린다" || bad "collect: 파일 수와 최상위 경로를 알린다" "$err"
[[ ! -e "$rundir/$(printf '%032d' 900001)/result/collect.tar.gz" && ! -e "$rundir/$(printf '%032d' 900001)/collect" ]] \
  && ok "collect: 놓은 뒤 묶음과 푼 파일을 지운다" || bad "collect: 놓은 뒤 묶음과 푼 파일을 지운다"
cclean

reset_mocks
pack "$one"
old=$(cd "$crepo" && git rev-parse HEAD)
echo headmove > "$bin/exec.mutate"
res_case "보낸 뒤 HEAD 가 바뀌면 결과거부" 안돌았음 - 결과거부
(cd "$crepo" && git reset -q --hard "$old")
n=0
for v in '2|644|dist/l|/etc/passwd' '1|644|dist/h|dist/a' '5|755|dist/d|' '0|644|/abs-x|x' '0|644|dist/../../up|x' '0|644|.git/hooks/x|x' '0|644|dist/.GIT/x|x' $'0|644|dist/a\tb|x'; do
  n=$((n + 1))
  reset_mocks
  pack "$one" "$v"
  res_case "쓸 수 없는 항목 $n [${v%|*}] 은 결과거부" 안돌았음 - 결과거부
done
[[ ! -e "$work/up" && ! -e /abs-x && ! -e "$crepo/.git/hooks/x" ]] && ok "collect: 트리 밖에 쓰지 않는다" || bad "collect: 트리 밖에 쓰지 않는다"

# lost_case <name> <entry>: what does not fit the work tree ends with 1.
lost_case() {
  local name=$1 before
  reset_mocks
  pack "$one" "$2"
  before=$(ctree)
  crun npm run build
  verdict_is "$name" 돌았음 1 -
  [[ "$(ctree)" == "$before" && "$err" == *"$rundir/$RID/result/collect.tar.gz"* && -s "$rundir/$RID/result/collect.tar.gz" ]] \
    && ok "collect: $name — 놓지 않고 묶음의 위치를 알린다" || bad "collect: $name — 놓지 않고 묶음의 위치를 알린다" "$(ctree) $err"
}
lost_case "추적 파일과 겹치면 회수 실패" '0|644|pkg/Main.txt|x'
lost_case "대소문자만 다른 추적 파일과 겹쳐도 회수 실패" '0|644|PKG/main.TXT|x'
lost_case "추적 파일 아래의 자리면 회수 실패" '0|644|f/x|x'
mkdir -p "$crepo/dist/real" "$crepo/dist/dir"
ln -s real "$crepo/dist/link"
ln -s none "$crepo/dist/dangling"
lost_case "상위 경로가 심볼릭 링크면 회수 실패" '0|644|dist/link/x|x'
lost_case "놓을 자리가 심볼릭 링크면 회수 실패" '0|644|dist/dangling|x'
lost_case "놓을 자리가 디렉터리면 회수 실패" '0|644|dist/dir|x'
cclean
collect_conf "collect = dist" "import = bash $work/hook-imp.sh"
reset_mocks
pack '0|644|f|x'
crun make build
verdict_is "import 가 있는 회수 실패도 돌았음 1" 돌았음 1 -
[[ ! -e "$work/imp.called" ]] && ok "collect: 회수 실패면 import 를 부르지 않는다" || bad "collect: 회수 실패면 import 를 부르지 않는다"
collect_conf "collect = dist"

# A copy that fails: the second directory cannot be written to.
if [[ "$(id -u)" != 0 ]]; then
  reset_mocks
  mkdir -p "$crepo/dist/closed"
  echo old > "$crepo/dist/a"
  chmod 555 "$crepo/dist/closed"
  pack "$one" '0|644|dist/fresh/b|x' '0|644|dist/closed/x|x'
  crun npm run build
  verdict_is "복사가 실패하면 결과거부" 안돌았음 - 결과거부
  [[ "$(ctree)" == "dist/a=old|" && ! -e "$crepo/dist/fresh" ]] && ok "collect: 복사가 실패하면 아무것도 바뀌지 않는다" || bad "collect: 복사가 실패하면 아무것도 바뀌지 않는다" "$(ctree)"
  cclean
fi
# A rename that fails at the second file.
mkdir -p "$work/perl"
cat > "$work/perl/SpotRename.pm" <<'EOF'
package SpotRename;
my $n = 0;
BEGIN { *CORE::GLOBAL::rename = sub { if (++$n == 2) { $! = 5; return 0 } CORE::rename($_[0], $_[1]) } }
1;
EOF
reset_mocks
pack "$one" '0|644|dist/b|x' '0|644|dist/c|x'
PERL5LIB="$work/perl" PERL5OPT=-MSpotRename crun npm run build
verdict_is "이름 바꾸기가 실패하면 결과거부" 안돌았음 - 결과거부
[[ "$(ctree)" == "dist/a=new|" ]] && ok "collect: 이미 놓은 파일만 두고 임시 파일을 지운다" || bad "collect: 이미 놓은 파일만 두고 임시 파일을 지운다" "$(ctree)"
cclean

# The real queue never ends with 0 or 1 by itself.
hq_rc() {
  (CC_HOSTQ_DIR="$work/hq" bash "$src/hostq.sh" run "$@") > /dev/null 2>&1
  echo $?
}
r=$(hq_rc --)
[[ "$r" != 0 && "$r" != 1 ]] && ok "hostq: 명령이 없으면 0 과 1 이 아니다($r)" || bad "hostq: 명령이 없으면 0 과 1 이 아니다" "rc=$r"
r=$(hq_rc -- "$work/no-such-program")
[[ "$r" != 0 && "$r" != 1 ]] && ok "hostq: 실행 파일이 없으면 0 과 1 이 아니다($r)" || bad "hostq: 실행 파일이 없으면 0 과 1 이 아니다" "rc=$r"

# Signals. spot.sh is started with INT reset, as an interactive caller has it.
sig_run() {
  newid
  ( cd "$repo" && exec perl -e "$PERLRESET" -- bash "$bin/spot.sh" run --top "$repo" --id "$RID" --verdict "$V" -- "$@" ) > "$work/o" 2> "$work/e" &
  spid=$!
  bgpids+=("$spid")
}
sig_wait() {
  wait "$spid"
  rc=$?
  err=$(cat "$work/e")
}
base_conf
for s in TERM:143 INT:130; do
  reset_mocks
  echo sleep > "$bin/exec.mode"
  sig_run npm test
  wait_until test -e "$bin/exec.started"
  kill "-${s%%:*}" "$spid"
  sig_wait
  verdict_is "실행기 도중 ${s%%:*} 은 중단" 안돌았음 - 중단
  [[ "$rc" == "${s#*:}" ]] && ok "signal: ${s%%:*} 의 종료 코드 ${s#*:}" || bad "signal: ${s%%:*} 의 종료 코드" "rc=$rc"
  [[ "$(cat "$bin/exec.sig" 2>/dev/null)" == "${s%%:*}" ]] && ok "signal: ${s%%:*} 이 실행기에 닿는다" || bad "signal: ${s%%:*} 이 실행기에 닿는다"
  [[ "$(cat "$bin/exec.sawverdict" 2>/dev/null)" == absent && "$(vget 시작)" == 1700000000 && "$(vget 비용)" == 0.12 ]] \
    && ok "signal: 결과 파일은 실행기가 끝난 뒤에 생기고 시작과 비용을 옮긴다" || bad "signal: 결과 파일의 때와 값" "$(cat "$V" 2>/dev/null)"
done
reset_mocks
echo sleep > "$bin/exec.mode"
sig_run npm test
wait_until test -e "$bin/exec.started"
kill -HUP "$spid"
sig_wait
[[ "$rc" == 129 && "$(cat "$bin/exec.sig" 2>/dev/null)" == TERM ]] && ok "signal: HUP 은 TERM 으로 전한다" || bad "signal: HUP 은 TERM 으로 전한다" "rc=$rc"
conf "${commit_block[@]}"
reset_mocks
echo sleep > "$work/imp.mode"
sig_run make check-push
wait_until test -e "$work/imp.started"
kill -TERM "$spid"
sig_wait
verdict_is "import 도중의 TERM 은 중단" 안돌았음 - 중단
[[ "$(cat "$work/imp.sig" 2>/dev/null)" == TERM ]] && ok "signal: TERM 이 import 에 닿는다" || bad "signal: TERM 이 import 에 닿는다"
reset_mocks
echo sleep > "$work/req.mode"
sig_run make check-push
wait_until test -e "$work/req.started"
kill -TERM "$spid"
sig_wait
verdict_is "request 명령 도중의 TERM 은 중단" 안돌았음 - 중단
[[ "$(cat "$work/req.sig" 2>/dev/null)" == TERM && ! -e "$bin/exec.called" ]] \
  && ok "signal: request 명령 도중의 TERM 은 실행기를 부르지 않는다" || bad "signal: request 명령 도중의 TERM 은 실행기를 부르지 않는다"

# The verdict file and the run directories.
base_conf
reset_mocks
newid
spot run --top "$repo" --id "$RID" --verdict "$V" -- npm test
spot run --top "$repo" --id "$RID" --verdict "$V" -- npm test
expect_notrun "같은 실행 id 는 요청거부" 요청거부
mkdir -p "$rundir/old1" "$rundir/new1"
perl -e 'my $t = time - 31 * 86400; utime $t, $t, $ARGV[0]' "$rundir/old1"
reset_mocks
spot_run npm test
[[ ! -e "$rundir/old1" && -d "$rundir/new1" ]] && ok "run: 30일이 지난 실행 디렉터리만 지운다" || bad "run: 30일이 지난 실행 디렉터리만 지운다"
rm -f "$V"
newid
spot run --top relative --id "$RID" --verdict "$V" -- npm test
[[ "$rc" == 2 && ! -e "$V" ]] && ok "run: 상대 경로 --top 은 사용법 오류이고 결과 파일을 쓰지 않는다" || bad "run: 상대 경로 --top" "rc=$rc"
spot run --top "$repo" --id xyz --verdict "$V" -- npm test
[[ "$rc" == 2 && ! -e "$V" ]] && ok "run: 틀린 --id 는 사용법 오류" || bad "run: 틀린 --id" "rc=$rc"
newid
spot run --top "$repo" --id "$RID" --verdict "$work/none/verdict" -- npm test
[[ "$rc" == 2 ]] && ok "run: 없는 --verdict 디렉터리는 사용법 오류" || bad "run: 없는 --verdict 디렉터리" "rc=$rc"
newid
spot run --top "$repo" --id "$RID" --verdict "$V" --
[[ "$rc" == 2 ]] && ok "run: 빈 명령은 사용법 오류" || bad "run: 빈 명령" "rc=$rc"
spot class --top relative -- npm test
[[ "$rc" == 2 ]] && ok "class: 상대 경로 --top 은 사용법 오류" || bad "class: 상대 경로 --top" "rc=$rc"

echo "test-spot: $passed passed, $failures failed"
[[ "$failures" == 0 ]]
