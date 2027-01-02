#!/usr/bin/env bash
# Test driver for the spot executor plugins/cc-cmds/hostq/spot-exec.sh and the
# instance agent plugins/cc-cmds/hostq/spot-agent.sh.
#
# The executor runs against a mock `aws` that keeps the bucket in a directory,
# writes down every call and takes its behaviour from small hook files, so no
# scenario reaches AWS. The agent runs for real, as root, in an Ubuntu
# container; without a running Docker that section is skipped, except on CI,
# where it then fails.
#
# Every scenario has directories of its own (HOME, XDG, bucket, clock). The
# groups below do not depend on each other and run a few at a time; their
# output is printed in order at the end. CC_SPOT_EXEC_GROUPS="a b" runs only
# those groups, for use while mending one.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
src="$repo_root/plugins/cc-cmds/hostq"
# shellcheck source=wait-fixture.sh
. "$script_dir/wait-fixture.sh"

for f in spot-exec.sh spot-agent.sh; do
  if [[ ! -x "$src/$f" ]]; then
    echo "FAIL: not executable: $src/$f" >&2
    exit 2
  fi
done

# Test doubles, pipeline values and AWS settings of the caller would change the
# verdicts.
for nm in $(compgen -e); do
  case "$nm" in
    CC_PIPELINE_*|HOSTQ_TEST_*|AWS_*|SPOT_*|CC_HOSTQ_*|GIT_DIR|GIT_WORK_TREE|GIT_INDEX_FILE) unset "$nm" ;;
  esac
done

work=$(mktemp -d "${TMPDIR:-/tmp}/test-spot-exec.XXXXXX")
work=$(cd "$work" && pwd -P)
ct_name="cc-spot-exec-test-$$-$RANDOM"
top_pids=()

cleanup() {
  local p
  for p in ${top_pids[@]+"${top_pids[@]}"}; do kill "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# The docker command finds its daemon through the caller's own settings.
real_home=$HOME
export HOME="$work/home"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$work/bin"
EX="$src/spot-exec.sh"
T=$'\t'
T0=1765800000 # 2025-12-15 12:00:00 UTC
AMI=ami-0123456789abcdef0
ROLE=AROATESTROLE

ok() { echo "PASS: $1"; }
bad() {
  echo "FAIL: $1"
  [[ -z "${2:-}" ]] || printf '%s\n' "$2" | sed 's/^/  /'
}
# chk <label> <command...>: passes when the command succeeds.
chk() {
  local l=$1
  shift
  if "$@"; then ok "$l"; else bad "$l" "$* — $(tail -n 5 "$S/run.err" 2>/dev/null)"; fi
}
eq() { [[ "$1" == "$2" ]] || { echo "  기대 [$2] 실제 [$1]"; return 1; }; }
sha() {
  if command -v shasum > /dev/null 2>&1; then shasum -a 256; else sha256sum; fi | awk '{print $1}'
}
fp() {
  # shellcheck disable=SC2046
  set -- $(LC_ALL=C ps -o lstart= -p "$1")
  printf '%s' "$*"
}

# --- the mock aws ----------------------------------------------------------------

# A hook is a file $MOCK_DIR/on.<key> or on.<run>.<key>, sourced in place of the
# default answer; it returns 99 to go on to that answer. In a hook, N is how
# often this run has made this kind of call. $MOCK_DIR/agent (or agent.<run>)
# plays the instance: it is sourced when `request` has been uploaded.
cat > "$work/bin/aws" <<'MOCK'
#!/usr/bin/env bash
M=$MOCK_DIR
R=$MOCK_RUN
S=${M%/mock}
B=$M/bucket
T=$'\t'
mark=v0
[ ! -e "$S/$R/verdict" ] || mark=v1
printf '%s %s %s\n' "$mark" "$R" "$*" >> "$M/log"
fail() {
  printf '\nAn error occurred (%s) when calling the Mock operation: refused\n' "$1" >&2
  exit "${2:-254}"
}
silent() { echo 'Could not connect to the endpoint URL' >&2; exit 255; }
set_now() { printf '%s\n' "$1" > "$S/.now.$$" && mv -f "$S/.now.$$" "$S/now"; }
now_add() { set_now "$(($(cat "$S/now") + $1))"; }
sha() { if command -v shasum > /dev/null 2>&1; then shasum -a 256; else sha256sum; fi | awk '{print $1}'; }
rq() { sed -n "s/^$1=//p" "$IN/request"; }
piece() { mkdir -p "$OUT"; printf '%s' "$2" > "$OUT/$(printf 'out.%012d' "$1")"; }
abort() { mkdir -p "$OUT"; printf 'v=1\n사유=%s\nend=v1\n' "$1" > "$OUT/abort"; }
# A finished result with exit status $1. RES_* variables bend it.
result() {
  mkdir -p "$OUT"
  [ -f "$OUT/output" ] || printf 'hello\nworld\n' > "$OUT/output"
  {
    printf 'v=1\nid=%s\nrequest_sha256=%s\ncommit=%s\ntree=%s\n' "$(rq id)" "$(sha < "$IN/request")" "$(rq commit)" "$(rq tree)"
    printf 'image=%s\nmachine=Linux x86_64\ntools=git=git version 2.50\n' "${RES_IMAGE:-$(rq image) ami-0123456789abcdef0}"
    printf 'started=%s\nended=1765800100\nexit=%s\noutput_sha256=%s\n' "${RES_STARTED:-1765800050}" "$1" "$(sha < "$OUT/output")"
    [ -z "${RES_ARTIFACT:-}" ] || printf 'artifact=%s\n' "$RES_ARTIFACT"
    [ -z "${RES_COLLECT+x}" ] || printf 'collect=%s\n' "$RES_COLLECT"
    printf '%s\n' "${RES_END:-end=v1}"
  } > "$OUT/result"
}
arg_after() {
  local want=$1
  shift
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "$want" ]; then printf '%s' "$2"; return; fi
    shift
  done
}
P=""
case "$1 $2" in
  'ec2 create-fleet') key=fleet ;;
  'ec2 terminate-instances') key=term ;;
  'ec2 describe-spot-price-history') key=price ;;
  'ec2 describe-instances')
    case "$*" in *LaunchTime*) key=sweep ;; *State.Name*) key=state ;; *) key=type ;; esac
    ;;
  's3api list-objects-v2')
    key=list
    pre=$(arg_after --prefix "$@")
    P=${pre#outbox/}
    P=${P%/}
    ;;
  's3 cp')
    case "$3" in s3://*) key=get; obj=${3#s3://bucket-t/} ;; *) key=put; obj=${4#s3://bucket-t/} ;; esac
    P=${obj#*/}
    P=${P%%/*}
    name=${obj#*/*/}
    key="$key.${name//\//_}"
    ;;
  *) echo "mock aws: unknown call $*" >&2; exit 252 ;;
esac
IN="$B/inbox/$P"
OUT="$B/outbox/$P"
N=$(($(cat "$M/n.$R.$key" 2>/dev/null || echo 0) + 1))
echo "$N" > "$M/n.$R.$key"
for h in "$M/on.$R.$key" "$M/on.$key"; do
  if [ -f "$h" ]; then
    . "$h"
    [ "$?" = 99 ] || exit 0
    break
  fi
done
case "$key" in
  fleet) printf 'fleet\tfleet-1\ninstance\tc7i.xlarge\t%s\n' "$(cat "$M/iid.$R" 2>/dev/null || echo i-0abc)" ;;
  term)
    shift 3
    while [ "$#" -gt 0 ]; do
      case "$1" in --*) break ;; esac
      printf '%s\tshutting-down\n' "$1"
      shift
    done
    ;;
  price) printf '2025-12-15T10:00:00+00:00\t0.070000\n2025-12-15T11:00:00+00:00\t0.082100\n' ;;
  sweep) ;;
  type) printf 'c6i.xlarge\tap-northeast-2a\n' ;;
  state) printf 'running\tNone\n' ;;
  list)
    if [ -d "$OUT" ]; then (cd "$B" && find "${pre%/}" -type f | sort); else echo None; fi
    ;;
  put.*)
    mkdir -p "$IN"
    cp "$3" "$B/$obj"
    if [ "$name" = request ]; then
      if [ -f "$M/agent.$R" ]; then . "$M/agent.$R"; elif [ -f "$M/agent" ]; then . "$M/agent"; else now_add 3600; result 0; fi
    fi
    ;;
  get.*) if [ -f "$B/$obj" ]; then cp "$B/$obj" "$4"; else fail 404 1; fi ;;
esac
exit 0
MOCK
chmod +x "$work/bin/aws"
export PATH="$work/bin:$PATH"

# --- fixtures ----------------------------------------------------------------------

# The repository commands are sent from: two commits, and next to them what must
# never leave — an unreachable blob, an untracked and an ignored file.
repo="$work/repo"
git init -q -b main "$repo"
(
  cd "$repo" || exit 1
  echo base > a.txt
  echo secret.txt > .gitignore
  git add -A
  git commit -qm base
  git checkout -q -b topic
  mkdir d
  echo topic > d/b.txt
  git add -A
  git commit -qm topic
  git checkout -q main
  echo later > c.txt
  git add -A
  git commit -qm later
  git checkout -q topic
  echo UNREACHABLE-CONTENT | git hash-object -w --stdin > "$work/unreachable"
  echo UNTRACKED-CONTENT > untracked.txt
  echo IGNORED-CONTENT > secret.txt
) || { echo "FAIL: 고정 레포를 만들지 못했다"; exit 1; }
COMMIT=$(cd "$repo" && git rev-parse topic)
TREE=$(cd "$repo" && git rev-parse 'topic^{tree}')
BASE=$(cd "$repo" && git rev-parse main)
# Prints a commit on top of topic that also holds path $1 with mode $2 and object
# $3, without touching the index or the working tree.
commit_with() {
  (
    cd "$repo" || exit 1
    export GIT_INDEX_FILE="$work/index.tmp"
    rm -f "$GIT_INDEX_FILE"
    git read-tree topic && git update-index --add --cacheinfo "$2,$3,$1" \
      && tree=$(git write-tree) && git commit-tree -m "$1" -p topic "$tree"
  )
}
blob() { (cd "$repo" && git hash-object -w --stdin); }
SUB_COMMIT=$(commit_with d/sub 160000 "$BASE")
LFS_COMMIT=$(commit_with .gitattributes 100644 "$(printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' | blob)")
LFS_DEEP_COMMIT=$(commit_with d/.gitattributes 100644 "$(printf '*.txt text\n*.bin\tfilter=lfs\n' | blob)")
ATTR_COMMIT=$(commit_with .gitattributes 100644 "$(printf '*.txt text\n*.bin filter=lfsx\n' | blob)")
for nm in "$SUB_COMMIT" "$LFS_COMMIT" "$LFS_DEEP_COMMIT" "$ATTR_COMMIT"; do
  [[ "$nm" =~ ^[0-9a-f]{40}$ ]] || { echo "FAIL: 고정 커밋을 만들지 못했다"; exit 1; }
done
git init -q -b main "$work/other"
(cd "$work/other" && echo other > o.txt && git add -A && git commit -qm other)

conf_text() {
  cat <<EOF
v=1
profile=spot-test
region=ap-northeast-2
launch_template=lt-0aa
subnets=subnet-0a,subnet-0b
instance_role_id=$ROLE
instance_types=c7i.xlarge,c6i.xlarge
bucket=bucket-t
run_tag=cc-spot-run
max_running=10
max_minutes=90
max_price_usd=0.10
launch_stop_usd=45
month_cap_usd=50
unknown_key=x
image.ubuntu2404=$AMI
EOF
}

# Opens scenario $1: its directories, settings and clock.
sc() {
  S="$work/s/$1"
  mkdir -p "$S/home" "$S/config/cc-cmds" "$S/state" "$S/mock/bucket"
  export HOME="$S/home" XDG_CONFIG_HOME="$S/config" XDG_STATE_HOME="$S/state" MOCK_DIR="$S/mock" MOCK_RUN=run
  export HOSTQ_TEST_SPOT_POLL=0.1 HOSTQ_TEST_SPOT_RETRY_SECS=0 HOSTQ_TEST_SPOT_LOCK_SECS=30 HOSTQ_TEST_SPOT_NOW="$S/now"
  CONF="$S/config/cc-cmds/spot-host.conf"
  U="$S/state/cc-cmds/spot/usage"
  E="$S/state/cc-cmds/spot/exec"
  conf_text > "$CONF"
  chmod 600 "$CONF"
  clock "$T0"
  mkreq run
}
clock() { printf '%s\n' "$1" > "$S/.clock" && mv -f "$S/.clock" "$S/now"; }

# Replaces setting $1 with $2, or drops it without a second argument.
setconf() {
  awk -v k="$1" -v v="${2-}" -v d="$#" 'index($0, k "=") == 1 { if (d == 2) print k "=" v; next } { print }' "$CONF" > "$CONF.new"
  cat "$CONF.new" > "$CONF"
}

# The run id of run $1 of this scenario.
rid() { printf '%s' "$S/$1" | sha | cut -c 1-32; }

# Makes the request directory of run $1; further arguments <key>=<value> replace
# lines of the request (an empty value keeps the key, `-key` drops the line).
mkreq() {
  local r=$1 kv
  shift
  mkdir -p "$S/$r/request" "$S/$r/result"
  cat > "$S/$r/request/request" <<EOF
v=1
id=$(rid "$r")
repo=o/n
created=$T0
commit=$COMMIT
tree=$TREE
base=$BASE
base_branch=main
image=ubuntu2404
prepare=없음
budget_secs=없음
undecided_exit=없음
mac_share=없음
arg=true
end=v1
EOF
  for kv in "$@"; do
    awk -v kv="$kv" 'BEGIN { k = kv; sub(/^-/, "", k); sub(/=.*/, "", k) }
      index($0, k "=") == 1 { if (kv !~ /^-/) print kv; next } { print }' "$S/$r/request/request" > "$S/$r/req.new"
    mv -f "$S/$r/req.new" "$S/$r/request/request"
  done
}

hook() { cat > "$S/mock/on.$1"; }
agent() { cat > "$S/mock/${1:-agent}"; }

# Runs the executor for run $1 in $GO_DIR, by default the top of the repository;
# RC is its exit status.
go() {
  local r=${1:-run}
  (cd "${GO_DIR:-$repo}" && MOCK_RUN=$r exec bash "$EX" run --request "$S/$r/request" --result "$S/$r/result" --verdict "$S/$r/verdict") \
    > "$S/$r.out" 2> "$S/$r.err"
  RC=$?
}
# The same in the background, as a process group of its own; PID is its leader.
go_bg() {
  local r=${1:-run}
  # shellcheck disable=SC2016
  (cd "$repo" && MOCK_RUN=$r exec perl -e 'setpgrp(0, 0); $SIG{INT} = "DEFAULT"; exec @ARGV or exit 127' \
    bash "$EX" run --request "$S/$r/request" --result "$S/$r/result" --verdict "$S/$r/verdict") \
    > "$S/$r.out" 2> "$S/$r.err" &
  PID=$!
  printf '%s\n' "$PID" > "$S/$r.pid"
  g_pids+=("$PID")
}
join() {
  wait_until _wait_fixture_gone "$1" || return 1
  wait "$1"
  RC=$?
}

vget() { sed -n "s/^$1=//p" "$S/${2:-run}/verdict" 2>/dev/null; }
# The lines of run $1 in the usage record.
ulines() { cat "$U"/*.tsv 2>/dev/null | awk -F '\t' -v i="$(rid "${1:-run}")" '$2 == i'; }
states() { ulines "${1:-run}" | cut -f 11 | tr '\n' ' '; }
calls() { cat "$S/mock/log" 2>/dev/null; }
no_calls() { [[ ! -s "$S/mock/log" ]]; }

# Adds a usage line: <month> <id digit> <start> <settled> <state> [<reserved>].
urow() {
  mkdir -p "$U"
  printf 'v1\t%s\to/n\ti-0dead\tc7i.xlarge\t%s\t-\t0.1000\t%s\t%s\t%s\n' "$(uid "$2")" "$3" "${6:-0.1500}" "$4" "$5" >> "$U/$1.tsv"
}
uid() { printf "%032d" 0 | tr 0 "$1"; }

# Without any usage file there is no line to be malformed.
usage_wellformed() {
  { cat "$U"/*.tsv 2>/dev/null || true; } | awk -F '\t' '
    function usd(s) { return s ~ /^[0-9]+\.[0-9][0-9][0-9][0-9]$/ }
    NF != 11 || $1 != "v1" || length($2) != 32 || $2 ~ /[^0-9a-f]/ || $3 == "" || $5 == "" { bad = 1 }
    $4 != "-" && $4 !~ /^i-[0-9a-f]+$/ { bad = 1 }
    $6 !~ /^[0-9]+$/ || ($7 != "-" && $7 !~ /^[0-9]+$/) { bad = 1 }
    !usd($8) || !usd($9) || ($10 != "-" && !usd($10)) { bad = 1 }
    index(" 예약 실행중 완료 중단 시간초과 기동실패 유실 ", " " $11 " ") == 0 { bad = 1 }
    END { exit bad }'
}

# fin <label> <reason or -:exit> <last state or none> <settled USD or *> [run]
# Checks how a run ended: verdict, last usage line, and what holds for every end
# — the instance was asked to terminate before the verdict existed, every usage
# line is well formed, and the pack is gone.
fin() {
  local l=$1 want=$2 st=$3 usd=$4 r=${5:-run} why="" res code reason last iid id
  id=$(sed -n 's/^id=//p' "$S/$r/request/request" | tr A-F a-f)
  case "$want" in
    -:*) res=돌았음; code=${want#-:}; reason=- ;;
    *) res=안돌았음; code=-; reason=$want ;;
  esac
  [[ "$(vget 결과 "$r")/$(vget 종료코드 "$r")/$(vget 사유 "$r")" == "$res/$code/$reason" ]] \
    || why="$why 결과 파일=[$(tr '\n' ' ' < "$S/$r/verdict" 2>/dev/null)]"
  [[ "$(awk 'END { print NR }' "$S/$r/verdict" 2>/dev/null)" == 7 ]] || why="$why 결과 파일이 일곱 줄이 아니다"
  last=$(cat "$U"/*.tsv 2>/dev/null | awk -F '\t' -v i="$id" '$2 == i { l = $0 } END { print l }')
  if [[ "$st" == none ]]; then
    [[ -z "$last" ]] || why="$why 줄이 있다=[$last]"
  else
    [[ "$(printf '%s' "$last" | cut -f 11)" == "$st" ]] || why="$why 마지막 줄=[$last]"
    [[ "$usd" == '*' || "$(printf '%s' "$last" | cut -f 10)" == "$usd" ]] || why="$why 확정=[$last]"
  fi
  iid=$(awk -F '\t' '$1 == "instance" { split($3, a, " "); print a[1]; exit }' "$E/$id/fleet" 2>/dev/null)
  if [[ -n "$iid" ]]; then
    grep -q "^v0 $r ec2 terminate-instances --instance-ids $iid " "$S/mock/log" || why="$why 결과 파일보다 먼저 온 종료 요청이 없다"
  fi
  usage_wellformed || why="$why 꼴이 틀린 줄이 있다"
  [[ ! -e "$E/$id/objects.pack" ]] || why="$why objects.pack 이 남았다"
  if [[ -z "$why" ]]; then ok "$l"; else bad "$l" "$why
$(tail -n 8 "$S/$r.err" 2>/dev/null)"; fi
}

# rd <label> <reason, empty for yes>: what `ready` answers, without calling AWS.
rd() {
  local out rc want=1
  out=$(bash "$EX" ready 2> "$S/run.err")
  rc=$?
  [[ -n "$2" ]] || want=0
  if [[ "$out/$rc" == "$2/$want" ]] && no_calls; then ok "$1"; else bad "$1" "[$out] $rc $(cat "$S/run.err")"; fi
}

# A live process holding the usage lock, until unlock_live.
lock_live() {
  wait_holder > /dev/null 2>&1 &
  HOLDER=$!
  g_pids+=("$HOLDER")
  LOCKTOKEN="t.$HOLDER.$(fp "$HOLDER" | tr ' ' _)"
}

# --- groups ------------------------------------------------------------------------------

g_settings() {
  local k v
  sc ready-ok
  rd "ready — 설정과 도구가 있고 기록이 없으면 보낼 수 있다" ""
  sc no-conf
  rm -f "$CONF"
  rd "ready — 설정 파일이 없으면 설정없음" 설정없음
  go
  fin "run — 설정 파일이 없으면 설정없음" 설정없음 none -
  chk "run — 설정 파일이 없으면 AWS 를 부르지 않는다" no_calls
  for k in v profile region launch_template subnets instance_role_id instance_types bucket run_tag \
    max_running max_minutes max_price_usd launch_stop_usd image.ubuntu2404; do
    sc "drop-$k"
    setconf "$k"
    go
    if [[ "$(vget 사유)" == 설정없음 ]] && no_calls && [[ "$(bash "$EX" ready 2>/dev/null)" == 설정없음 ]]; then
      ok "설정에 $k 가 없으면 ready 와 run 이 설정없음"
    else
      bad "설정에 $k 가 없으면 ready 와 run 이 설정없음" "$(cat "$S/run/verdict" "$S/run.err")"
    fi
  done
  for v in v=2 max_running=0 max_minutes=10 max_price_usd=0.00 max_price_usd=0.12345 launch_stop_usd=x \
    subnets=subnet-0a, launch_template=abc image.ubuntu2404=none; do
    sc "bad-$v"
    setconf "${v%%=*}" "${v#*=}"
    rd "설정 값 $v 는 키가 없는 것과 같다" 설정없음
  done
  sc mode
  chmod 644 "$CONF"
  rd "설정 파일의 mode 가 600 이 아니면 설정없음" 설정없음
  sc conf-link
  mv "$CONF" "$S/real.conf"
  ln -s "$S/real.conf" "$CONF"
  rd "설정 파일이 링크이면 따라간다" ""
  sc no-image
  mkreq run image=other
  go
  fin "요청의 이미지가 설정에 없으면 설정없음" 설정없음 none -
  chk "요청의 이미지가 설정에 없으면 AWS 를 부르지 않는다" no_calls

  # One directory holding every tool, and copies of it with some taken out.
  mkdir -p "$work/tools"
  local d p gone
  for p in aws git awk shasum sha256sum openssl bash env sh perl mktemp mv rm mkdir rmdir find cat tail wc ps date sleep tr cp dirname cut sed; do
    d=$(command -v "$p" 2>/dev/null) && ln -sf "$d" "$work/tools/$p"
  done
  for gone in aws git awk "shasum sha256sum openssl"; do
    sc "tool-${gone%% *}"
    cp -R "$work/tools" "$S/tools"
    for p in $gone; do rm -f "$S/tools/$p"; done
    (
      PATH="$S/tools"
      hash -r
      bash "$EX" ready > "$S/ready.out" 2>/dev/null
      cd "$repo" && bash "$EX" run --request "$S/run/request" --result "$S/run/result" --verdict "$S/run/verdict" 2> "$S/run.err"
    )
    chk "이 기기에 $gone 이 없으면 ready 가 도구없음" eq "$(cat "$S/ready.out")" 도구없음
    fin "이 기기에 $gone 이 없으면 run 이 도구없음" 도구없음 none -
    chk "이 기기에 $gone 이 없으면 AWS 를 부르지 않는다" no_calls
  done
}

g_request() {
  local kv n=0
  for kv in repo= repo=n repo=o/n/x "repo=o /n" budget_secs=0 budget_secs=-1 budget_secs=abc budget_secs= \
    id=xyz commit=abc base=없음 base_branch=없음 -end -budget_secs -repo; do
    n=$((n + 1))
    sc "req-$n"
    mkreq run "$kv"
    go
    if [[ "$(vget 사유)" == 요청거부 && "$RC" == 75 ]] && no_calls && [[ ! -e "$U" ]]; then
      ok "요청의 [$kv] 는 요청거부이고 AWS 호출과 기록 줄이 없다"
    else
      bad "요청의 [$kv] 는 요청거부이고 AWS 호출과 기록 줄이 없다" "$RC $(cat "$S/run/verdict" "$S/run.err")"
    fi
  done
  sc req-none
  rm "$S/run/request/request"
  go
  chk "요청 파일이 없으면 요청거부" eq "$(vget 사유)" 요청거부

  sc usage-error
  (cd "$repo" && bash "$EX" run --request "$S/run/request" --result "$S/run/result" 2>/dev/null)
  chk "인자가 모자라면 2 로 끝난다" eq "$?" 2
  (cd "$repo" && bash "$EX" run --bogus x --request "$S/run/request" --result "$S/run/result" --verdict "$S/run/verdict" 2>/dev/null)
  chk "모르는 인자이면 2 로 끝난다" eq "$?" 2
  chk "인자가 틀리면 결과 파일을 쓰지 않는다" test ! -e "$S/run/verdict"

  sc upper-id
  local up
  up=$(rid run | tr a-f A-F)
  mkreq run "id=$up"
  go
  fin "대문자 id 의 요청이 돈다" -:0 완료 0.0821
  chk "결과 파일의 실행id 는 받은 그대로다" eq "$(vget 실행id)" "$up"
  chk "사용 기록의 실행 id 는 소문자다" eq "$(states | wc -w | tr -d ' ')" 3
  rm -f "$S/mock/log"
  rd "대문자 id 의 실행 뒤에도 ready 가 막히지 않는다" ""
  rm -f "$S/run/verdict"
  go
  chk "같은 id 를 다시 보내면 요청거부" eq "$(vget 사유)" 요청거부
}

g_record() {
  local m good n=0 row
  sc sum-edge
  urow 202512 1 "$T0" 44.8500 완료
  rd "합계와 예약의 합이 상한과 같으면 보낸다" ""
  urow 202512 2 "$T0" 0.0001 완료
  rd "합계와 예약의 합이 상한을 넘으면 상한" 상한
  go
  fin "합계가 상한을 넘으면 run 이 상한" 상한 none -
  chk "합계가 상한을 넘으면 AWS 를 부르지 않는다" no_calls
  sc sum-last
  urow 202512 1 "$T0" - 예약 44.9000
  urow 202512 1 "$T0" 0.0100 완료 44.9000
  rd "같은 실행 id 는 마지막 줄만 센다" ""
  urow 202512 2 "$T0" - 유실 44.9000
  rd "확정USD 가 - 이면 예약USD 로 센다" 상한
  sc sum-prev
  urow 202511 1 "$T0" 44.9900 완료
  rd "지난달의 비용은 이번 달 합계에 들지 않는다" ""

  good="v1${T}$(uid 1)${T}o/n${T}-${T}c7i.xlarge${T}$T0${T}-${T}0.1${T}0.15${T}-${T}기동실패"
  sc rows-good
  mkdir -p "$U"
  printf '%s\n' "$good" > "$U/202512.tsv"
  rd "소수 자리가 짧은 금액의 줄도 읽는다" ""
  while IFS= read -r row; do
    for m in 202512 202511; do
      n=$((n + 1))
      sc "rows-$n"
      mkdir -p "$U"
      printf '%s\n%s\n' "$good" "$row" > "$U/$m.tsv"
      rd "$m 의 읽을 수 없는 줄 [${row//$T/ }] 은 상한" 상한
    done
    chk "읽을 수 없는 줄의 자리를 표준오류에 적는다($n)" grep -q "$m.tsv:2 " "$S/run.err"
  done <<EOF
v2${good#v1}
$good${T}x
${good%"$T"*}
${good/$(uid 1)/$(uid A)}
${good/$(uid 1)/abc}
${good/o\/n/}
${good/c7i.xlarge/}
${good/$T0/12x}
${good/0.15/0.12345}
${good/0.15/-1}
${good/기동실패/모름}

EOF
  sc no-newline
  urow 202511 3 1 - 예약
  urow 202512 1 "$T0" 0.0100 완료
  printf 'v1\tpartial' >> "$U/202512.tsv"
  cp -R "$U" "$S/before"
  go
  fin_quiet "[행 run 3 기록 읽기와 잠금] 줄바꿈 없이 끝난 기록이면 상한이고 AWS 를 부르지 않는다" 상한
  chk "줄바꿈 없이 끝난 기록이 있으면 유실 줄을 포함해 한 바이트도 덧붙이지 않는다" diff -r "$S/before" "$U"

  sc readonly
  urow 202512 1 "$T0" 0.0100 완료
  chmod 400 "$U/202512.tsv"
  if [[ -w "$U/202512.tsv" ]]; then
    ok "[행 run 3 줄 덧붙이기] root 로 돌아 쓰기 실패를 만들 수 없어 판정하지 않는다"
  else
    go
    fin "[행 run 3 줄 덧붙이기] 예약 줄을 쓰지 못하면 상한" 상한 none -
    chk "예약 줄을 쓰지 못하면 AWS 를 부르지 않는다" no_calls
  fi

  sc running
  setconf max_running 1
  urow 202512 1 "$((T0 - 6000))" - 실행중
  rd "주인이 없어도 max_minutes 와 10분이 지나기 전에는 실행으로 센다" 동시상한
  go
  fin "동시 실행 한도에 닿으면 run 이 동시상한" 동시상한 none -
  chk "동시 실행 한도에 닿으면 AWS 를 부르지 않는다" no_calls
  clock "$((T0 + 1))"
  rd "그 시간이 지난 실행은 세지 않는다" ""
  go run
  sc running-close
  setconf max_running 1
  urow 202511 1 "$((T0 - 90000))" - 실행중
  go
  fin "주인이 죽고 시간도 지난 줄이 있어도 run 이 돈다" -:0 완료 0.0821
  chk "그 줄은 있던 달 파일에서 유실로 닫힌다" eq "$(tail -n 1 "$U/202511.tsv" | cut -f 2,7,10,11 | tr '\t' ' ')" "$(uid 1) - - 유실"
  sc running-owner
  setconf max_running 1
  urow 202512 1 "$((T0 - 90000))" - 실행중
  lock_live
  mkdir -p "$E/$(uid 1)"
  printf '%s %s\n' "$HOLDER" "$(fp "$HOLDER")" > "$E/$(uid 1)/owner"
  rd "주인이 살아 있으면 시간이 지나도 센다" 동시상한
  LC_ALL=ko_KR.UTF-8 LANG=ko_KR.UTF-8 rd "주인의 시작 시각은 로케일이 달라도 같게 읽힌다" 동시상한
}

# fin for a scenario whose usage record is broken on purpose.
fin_quiet() {
  if [[ "$(vget 사유)" == "$2" ]] && no_calls; then ok "$1"; else bad "$1" "$(cat "$S/run/verdict" "$S/run.err")"; fi
}

g_lock() {
  local a b
  lock_live
  sc lock-held
  export HOSTQ_TEST_SPOT_LOCK_SECS=1
  mkdir -p "$U/.lock/$LOCKTOKEN"
  go
  fin "살아 있는 주인이 잠금을 쥐고 있으면 상한" 상한 none -
  chk "잠금을 잡지 못하면 AWS 를 부르지 않는다" no_calls
  chk "살아 있는 주인의 잠금을 건드리지 않는다" test -d "$U/.lock/$LOCKTOKEN"
  rd "ready 는 잠금을 보지 않는다" ""

  sc lock-bare
  mkdir -p "$U/.lock"
  go
  fin "토큰 없이 남은 잠금은 치우고 잡는다" -:0 완료 0.0821
  chk "끝난 뒤 잠금이 남지 않는다" test ! -e "$U/.lock"

  # Two runs at once where only one fits, over a lock whose holder is dead. Even
  # settled, the first leaves no room for the second.
  true &
  a=$!
  wait "$a"
  sc lock-race
  setconf launch_stop_usd 0.2
  mkreq r1
  mkreq r2
  echo i-01 > "$S/mock/iid.r1"
  echo i-02 > "$S/mock/iid.r2"
  mkdir -p "$U/.lock/t.$a.gone"
  go_bg r1
  a=$PID
  go_bg r2
  b=$PID
  join "$a"
  join "$b"
  chk "동시에 온 두 실행은 죽은 주인의 잠금 위에서도 하나만 상한 안에 든다" \
    eq "$(printf '%s\n%s\n' "$(vget 사유 r1)" "$(vget 사유 r2)" | sort | tr '\n' ' ')" "- 상한 "
  chk "예약 줄은 하나다" eq "$(cat "$U"/*.tsv | grep -c "${T}예약\$")" 1
  chk "기동 요청은 하나다" eq "$(calls | grep -c create-fleet)" 1
  chk "두 실행 뒤 잠금이 남지 않는다" test ! -e "$U/.lock"
}

# The launch errors of family $1, given its codes.
fleet_codes() {
  local want=$1 c
  shift
  for c in "$@"; do
    sc "fleet-list-$c"
    printf 'printf "fleet\\tfleet-1\\nerror\\t%s\\n"\n' "$c" | hook fleet
    go
    fin "기동 응답의 오류 $c 는 $want" "$want" 기동실패 0.0000
    sc "fleet-deny-$c"
    echo "fail $c" | hook fleet
    go
    fin "거부된 기동 요청의 $c 는 $want" "$want" 기동실패 0.0000
  done
}
g_fleet_auth() {
  fleet_codes 자격없음 UnauthorizedOperation AuthFailure UnrecognizedClientException InvalidClientTokenId \
    ExpiredToken RequestExpired AccessDenied AccessDeniedException
}
g_fleet_conf() {
  fleet_codes 설정없음 InvalidLaunchTemplateId.NotFound InvalidSubnetID.NotFound InvalidParameterValue \
    InvalidAMIID.NotFound InvalidFleetConfiguration
  fleet_codes 용량없음 InsufficientInstanceCapacity SpotMaxPriceTooLow MaxSpotInstanceCountExceeded NeverSeenBefore
}

g_launch() {
  sc fleet-row
  echo 'fail UnauthorizedOperation' | hook fleet
  go
  fin "[행 run 6 거부] 거부되면 그 코드의 사유와 확정 0 의 기동실패" 자격없음 기동실패 0.0000
  sc fleet-253
  echo 'echo "Unable to locate credentials" >&2; exit 253' | hook fleet
  go
  fin "[행 run 6 종료 코드 253] 자격없음과 확정 0 의 기동실패" 자격없음 기동실패 0.0000
  sc fleet-silent
  echo silent | hook fleet
  go
  fin "[행 run 6 응답 없음] 용량없음과 확정 - 의 기동실패" 용량없음 기동실패 -
  sc fleet-garbage
  echo 'echo "<html>"' | hook fleet
  go
  fin "읽을 수 없는 기동 응답은 용량없음과 확정 -" 용량없음 기동실패 -
  sc fleet-mixed
  echo 'printf "fleet\tf\nerror\tInsufficientInstanceCapacity\nerror\tInvalidSubnetID.NotFound\nerror\tSpotMaxPriceTooLow\n"' | hook fleet
  go
  fin "용량 오류에 설정 오류가 섞이면 설정없음" 설정없음 기동실패 0.0000
  sc fleet-mixed2
  echo 'printf "fleet\tf\nerror\tInvalidSubnetID.NotFound\nerror\tUnauthorizedOperation\nerror\tInvalidParameterValue\n"' | hook fleet
  go
  fin "설정 오류에 자격 오류가 섞이면 자격없음" 자격없음 기동실패 0.0000

  sc fleet-args
  go
  local t s line n=0
  line=$(calls | grep create-fleet)
  for t in c7i.xlarge c6i.xlarge; do
    for s in subnet-0a subnet-0b; do
      [[ "$line" == *"{\"InstanceType\":\"$t\",\"SubnetId\":\"$s\",\"MaxPrice\":\"0.10\"}"* ]] && n=$((n + 1))
    done
  done
  chk "기동 요청의 후보는 모든 종류와 서브넷의 짝이고 저마다 MaxPrice 가 있다" eq "$n/$(printf '%s' "$line" | grep -o MaxPrice | wc -l | tr -d ' ')" 4/4
  chk "기동 요청은 instant 이고 실행 id 를 client token 으로 준다" \
    eq "$([[ "$line" == *"--type instant --client-token $(rid run) "* ]] && echo y)" y
  chk "기동 요청에 태그를 넣지 않는다" eq "$([[ "$line" != *ag-spec* ]] && echo y)" y
  chk "모든 AWS 호출에 프로필과 리전과 시간 제한이 있다" \
    eq "$(calls | grep -vc -e '--profile spot-test --region ap-northeast-2 --cli-connect-timeout 10 --cli-read-timeout 60$')" 0
  chk "사용 기록은 예약, 실행중, 완료 순서다" eq "$(states)" "예약 실행중 완료 "
  chk "예약 줄은 첫 종류와 상한 가격을 적는다" eq "$(ulines | sed -n 1p | cut -f 4-10 | tr '\t' ' ')" "- c7i.xlarge $T0 - 0.1000 0.1500 -"
  chk "실행중 줄은 실제 종류와 최신 가격을 적는다" eq "$(ulines | sed -n 2p | cut -f 4-10 | tr '\t' ' ')" "i-0abc c6i.xlarge $T0 - 0.0821 0.1500 -"

  sc fleet-two
  echo 'printf "fleet\tf\ninstance\tc7i.xlarge\ti-0abc i-0bbb\n"' | hook fleet
  # shellcheck disable=SC2016
  echo 'case "$*" in *i-0bbb*) fail UnauthorizedOperation ;; esac; return 99' | hook term
  go
  fin "[행 run 6 둘째 인스턴스] 둘째를 끝내지 못해도 첫째로 이어 간다" -:0 완료 0.0821
  chk "둘째 인스턴스의 종료를 세 번 요청한다" eq "$(calls | grep -c 'terminate-instances --instance-ids i-0bbb ')" 3

  sc type-gone
  echo 'fail InvalidInstanceID.NotFound' | hook type
  go
  fin "[행 run 7 종류와 가용 영역] 읽지 못하면 기동 응답의 종류와 상한 가격으로 센다" -:0 완료 0.1000
  chk "읽지 못한 종류는 기동 응답의 값이다" eq "$(ulines | sed -n 2p | cut -f 5,8)" "c7i.xlarge${T}0.1000"
  sc price-none
  echo 'echo None' | hook price
  go
  fin "[행 run 7 가격] 읽지 못하면 시간당USD 는 상한 가격이다" -:0 완료 0.1000

  sc int-fleet
  # shellcheck disable=SC2016
  echo ': > "$S/in"; while [ ! -e "$S/out" ]; do sleep 0.1; done; return 99' | hook fleet
  go_bg
  wait_until test -e "$S/in"
  kill -INT -- "-$PID"
  : > "$S/out"
  join "$PID"
  fin "[행 run 6 호출 중 신호] 응답을 읽고 뜬 인스턴스를 끝낸 뒤 중단" 중단 중단 0.0000
  chk "INT 로 끝나면 종료 코드가 130 이다" eq "$RC" 130
  sc int-fleet-none
  # shellcheck disable=SC2016
  echo ': > "$S/in"; while [ ! -e "$S/out" ]; do sleep 0.1; done; silent' | hook fleet
  go_bg
  wait_until test -e "$S/in"
  kill -TERM "$PID"
  : > "$S/out"
  join "$PID"
  fin "기동 요청 중 신호가 오고 응답을 읽지 못하면 중단과 확정 -" 중단 중단 -
}

# Puts a stand-in for program $1 before the real one. Standard input is its
# body; the real program runs after it, unless the body ends the stand-in.
stand_in() {
  mkdir -p "$S/bin"
  { echo '#!/usr/bin/env bash'; cat; printf 'exec "%s" "$@"\n' "$(command -v "$1")"; } > "$S/bin/$1"
  chmod +x "$S/bin/$1"
}

# A signal from the terminal reaches the whole process group, so also the
# subshell that is making a value for the usage record.
g_signal() {
  sc int-launch-time
  stand_in date <<EOF
if [ -s "$E/$(rid run)/fleet" ] && mkdir "$S/hit" 2>/dev/null; then kill -INT 0; fi
EOF
  HOSTQ_TEST_SPOT_NOW="" PATH="$S/bin:$PATH" go_bg
  join "$PID"
  chk "기동 시각을 읽는 중에 INT 가 왔다" test -d "$S/hit"
  fin "기동 시각을 읽는 중에 INT 가 와도 꼴이 맞는 줄로 중단" 중단 중단 '*'
  chk "기동 시각을 읽는 중의 INT 뒤에도 다음 요청을 받는다" env HOSTQ_TEST_SPOT_NOW= bash "$EX" ready

  sc int-price
  stand_in awk <<EOF
case "\$*" in *p=0.082100*) if mkdir "$S/hit" 2>/dev/null; then kill -INT 0; fi ;; esac
EOF
  PATH="$S/bin:$PATH" go_bg
  join "$PID"
  chk "가격을 바꾸는 중에 INT 가 왔다" test -d "$S/hit"
  fin "가격을 바꾸는 중에 INT 가 와도 꼴이 맞는 줄로 중단" 중단 중단 0.0000
  chk "가격을 바꾸는 중의 INT 가 가격을 지우지 않는다" eq "$(ulines | cut -f 8 | tr '\n' ' ')" "0.1000 0.0821 0.0821 "
  chk "가격을 바꾸는 중의 INT 뒤에도 다음 요청을 받는다" bash "$EX" ready

  sc int-line-check
  stand_in awk <<EOF
if [ "\${!#}" = - ] && [ -s "$E/$(rid run)/fleet" ] && mkdir "$S/hit" 2>/dev/null; then kill -INT 0; fi
EOF
  PATH="$S/bin:$PATH" go_bg
  join "$PID"
  chk "기록할 줄을 검사하는 중에 INT 가 왔다" test -d "$S/hit"
  fin "기록할 줄을 검사하는 중에 INT 가 오면 중단" 중단 중단 0.0000
  chk "검사하는 중의 INT 가 맞는 줄을 빠뜨리지 않는다" eq "$(ulines | cut -f 11 | tr '\n' ' ')" "예약 실행중 중단 "

  sc int-id
  stand_in tr <<EOF
if [ "\$*" = "A-F a-f" ] && mkdir "$S/hit" 2>/dev/null; then kill -INT 0; fi
EOF
  PATH="$S/bin:$PATH" go_bg
  join "$PID"
  chk "실행 id 를 소문자로 바꾸는 중에 INT 가 왔다" test -d "$S/hit"
  fin "실행 id 를 소문자로 바꾸는 중에 INT 가 오면 줄 없이 중단" 중단 none -
  chk "실행 id 를 바꾸는 중의 INT 로 끝나면 AWS 를 부르지 않고 종료 코드가 130 이다" eq "$(no_calls && echo y) $RC" "y 130"

  # A line the reader would refuse is never written, whatever made it.
  sc bad-clock
  stand_in date <<'EOF'
echo x
exit 0
EOF
  HOSTQ_TEST_SPOT_NOW="" PATH="$S/bin:$PATH" go
  fin "읽는 쪽이 거절할 줄은 쓰지 않고 상한" 상한 none -
  chk "읽는 쪽이 거절할 줄은 어느 파일에도 남지 않는다" eq "$(cat "$U"/*.tsv 2>/dev/null)" ""
  chk "줄을 쓰지 못하면 AWS 를 부르지 않는다" no_calls
}

g_send() {
  local v min want
  sc order
  # shellcheck disable=SC2016
  echo 'cp "$3" "$S/kept.pack"; return 99' | hook put.objects.pack
  go
  chk "inbox 에는 팩, 에이전트, 설정, 요청의 순서로 올린다" \
    eq "$(calls | sed -n "s/.* s3:\/\/bucket-t\/inbox\/$ROLE:i-0abc\/\([^ ]*\) .*/\1/p" | tr '\n' ' ')" \
    "objects.pack spot-agent.sh agent.conf request "
  chk "올린 에이전트는 실행기 옆의 파일이다" cmp -s "$src/spot-agent.sh" "$S/mock/bucket/inbox/$ROLE:i-0abc/spot-agent.sh"
  chk "팩 크기와 걸린 시간을 표준오류에 적는다" eq "$(grep -c -e '팩 크기 [0-9]* 바이트' -e '올리기까지 [0-9]*초' "$S/run.err")" 2

  git init -q --bare "$S/bare.git"
  (cd "$S/bare.git" && git index-pack --stdin < "$S/kept.pack" > /dev/null 2>&1)
  (cd "$S/bare.git" && git cat-file --batch-all-objects --batch-check='%(objectname)') | sort > "$S/have"
  (cd "$repo" && git rev-list --objects "$COMMIT" "$BASE") | cut -d ' ' -f 1 | sort > "$S/want"
  chk "팩의 객체는 두 커밋에서 닿는 객체와 같다" cmp -s "$S/have" "$S/want"
  chk "팩에 객체가 있다" test -s "$S/have"
  chk "닿지 않는 객체가 팩에 없다" eq "$(grep -c "$(cat "$work/unreachable")" "$S/have")" 0
  (cd "$S/bare.git" && git cat-file --batch-all-objects --batch) > "$S/content" 2>/dev/null
  chk "작업 트리에만 있는 내용이 팩에 없다" eq "$(grep -a -c -e UNREACHABLE-CONTENT -e UNTRACKED-CONTENT -e IGNORED-CONTENT "$S/content")" 0

  sc git-dir
  # shellcheck disable=SC2016
  echo 'cp "$3" "$S/kept.pack"; return 99' | hook put.objects.pack
  GIT_DIR="$work/other/.git" GIT_WORK_TREE="$work/other" go
  fin "GIT_DIR 이 다른 레포를 가리켜도 돈다" -:0 완료 0.0821
  git init -q --bare "$S/bare.git"
  (cd "$S/bare.git" && git index-pack --stdin < "$S/kept.pack" > /dev/null 2>&1 \
    && git cat-file --batch-all-objects --batch-check='%(objectname)' | sort > "$S/have")
  chk "GIT_DIR 이 다른 레포를 가리켜도 같은 객체를 보낸다" cmp -s "$S/have" "$work/s/order/want"

  sc no-base
  mkreq run base=없음 base_branch=없음
  # shellcheck disable=SC2016
  echo 'cp "$3" "$S/kept.pack"; return 99' | hook put.objects.pack
  go
  git init -q --bare "$S/bare.git"
  (cd "$S/bare.git" && git index-pack --stdin < "$S/kept.pack" > /dev/null 2>&1 \
    && git cat-file --batch-all-objects --batch-check='%(objectname)' | sort > "$S/have")
  (cd "$repo" && git rev-list --objects "$COMMIT") | cut -d ' ' -f 1 | sort > "$S/want"
  chk "베이스가 없으면 요청 커밋에서 닿는 객체만 보낸다" cmp -s "$S/have" "$S/want"

  while read -r min v want; do
    sc "limit-$min-$v"
    setconf max_minutes "$min"
    mkreq run "budget_secs=$v"
    go
    chk "max_minutes=$min, budget_secs=$v 의 제한 시간은 $want" \
      eq "$(tr '\n' ' ' < "$S/mock/bucket/inbox/$ROLE:i-0abc/agent.conf")" "v=1 limit_secs=$want chunk_secs=0.1 end=v1 "
  done <<EOF
120 없음 4800
60 없음 3000
90 99999999999999999999 4800
90 4801 4800
90 600 600
EOF

  while read -r v want min; do
    sc "whole-$v"
    mkreq run "commit=$want"
    go
    fin "커밋에 원격으로 가지 않는 내용이 있으면 띄우지 않고 요청거부($v)" 요청거부 기동실패 0.0000
    chk "그런 커밋이면 AWS 를 부르지 않는다($v)" no_calls
    chk "그 까닭을 표준오류에 적는다($v)" grep -qF "커밋에 $min" "$S/run.err"
  done <<EOF
sub $SUB_COMMIT 서브모듈이 있다
lfs $LFS_COMMIT LFS 선언이 있다
lfs-deep $LFS_DEEP_COMMIT LFS 선언이 있다
EOF
  sc whole-subdir
  mkdir "$repo/elsewhere"
  mkreq run "commit=$SUB_COMMIT"
  GO_DIR="$repo/elsewhere" go
  fin "다른 하위 디렉터리에서 불러도 커밋의 서브모듈을 찾아 요청거부" 요청거부 기동실패 0.0000
  chk "하위 디렉터리에서 서브모듈을 찾으면 AWS 를 부르지 않고 까닭을 적는다" \
    eq "$(no_calls && echo y) $(grep -c '커밋에 서브모듈이 있다' "$S/run.err")" "y 1"
  sc whole-literal
  mkreq run "commit=$LFS_DEEP_COMMIT"
  GIT_LITERAL_PATHSPECS=1 go
  fin "GIT_LITERAL_PATHSPECS 가 켜져 있어도 커밋의 LFS 선언을 찾아 요청거부" 요청거부 기동실패 0.0000
  chk "그 변수가 켜진 채 LFS 선언을 찾으면 AWS 를 부르지 않고 까닭을 적는다" \
    eq "$(no_calls && echo y) $(grep -c '커밋에 LFS 선언이 있다' "$S/run.err")" "y 1"
  sc whole-attr
  mkreq run "commit=$ATTR_COMMIT" "tree=$(cd "$repo" && git rev-parse "$ATTR_COMMIT^{tree}")"
  go
  fin "LFS 가 아닌 .gitattributes 만 있는 커밋은 돈다" -:0 완료 0.0821
  sc whole-tree
  mkreq run "commit=$(printf '%040d' 1)"
  go
  fin "[행 run 4 서브모듈과 LFS] 커밋의 트리를 읽지 못하면 띄우지 않고 요청거부" 요청거부 기동실패 0.0000
  chk "트리를 읽지 못하면 AWS 를 부르지 않고 까닭을 적는다" \
    eq "$(no_calls && echo y) $(grep -c '서브모듈 검사가 실패했다' "$S/run.err")" "y 1"
  sc whole-grep
  echo '[ "$1" != grep ] || exit 128' | stand_in git
  PATH="$S/bin:$PATH" go
  fin "[행 run 4 서브모듈과 LFS] LFS 선언을 찾지 못하고 실패하면 띄우지 않고 요청거부" 요청거부 기동실패 0.0000
  chk "LFS 검사가 실패하면 AWS 를 부르지 않고 까닭을 적는다" \
    eq "$(no_calls && echo y) $(grep -c 'LFS 검사가 실패했다' "$S/run.err")" "y 1"

  sc pack-fail
  mkreq run "base=$(printf '%040d' 1)"
  go
  fin "[행 run 4 팩 실패] 묶을 커밋이 없으면 띄우지 않고 요청거부" 요청거부 기동실패 0.0000
  chk "팩을 만들지 못하면 AWS 를 부르지 않는다" no_calls
  sc pack-signal
  stand_in git <<EOF
if [ "\$1" = pack-objects ]; then
  while [ ! -s "$S/run.pid" ]; do sleep 0.1; done
  kill -TERM "\$(cat "$S/run.pid")"
  exit 143
fi
EOF
  PATH="$S/bin:$PATH" go_bg
  join "$PID"
  fin "[행 run 4 팩 신호] 묶는 중 신호가 오면 띄우지 않고 중단" 중단 중단 0.0000
  chk "묶는 중 신호가 오면 AWS 를 부르지 않는다" no_calls
  chk "TERM 으로 끝나면 종료 코드가 143 이다" eq "$RC" 143

  sc put-denied
  echo 'fail AccessDenied 1' | hook put.spot-agent.sh
  go
  fin "[행 run 8 거부] 올리기가 거부되면 자격없음과 유실" 자격없음 유실 0.0000
  sc put-silent
  echo silent | hook put.objects.pack
  go
  fin "[행 run 8 응답 없음] 올리기에 응답이 없으면 결과없음과 유실" 결과없음 유실 0.0000
  sc put-gone
  echo 'fail NoSuchBucket 1' | hook put.request
  go
  fin "버킷이 없으면 결과없음과 유실" 결과없음 유실 0.0000
}

g_result() {
  local n
  sc result-ok
  agent <<'EOF'
now_add 3600
result 7
EOF
  go
  fin "결과가 오면 돌았음과 결과의 exit" -:7 완료 0.0821
  chk "종료 코드는 결과의 exit 다" eq "$RC" 7
  chk "결과 파일에 시작 시각과 비용이 있다" eq "$(vget 시작) $(vget 비용)" "1765800050 0.0821"
  chk "결과 디렉터리에 결과와 출력이 있다" test -s "$S/run/result/result" -a -s "$S/run/result/output"
  chk "원격 출력을 한 번 찍는다" eq "$(cat "$S/run.out")" $'hello\nworld'
  chk "요청의 부모 디렉터리에 다른 것을 남기지 않는다" eq "$(cd "$S/run" && find . | sort | tr '\n' ' ')" \
    ". ./request ./request/request ./result ./result/output ./result/result ./verdict "

  sc artifact
  mkreq run
  agent <<'EOF'
mkdir -p "$OUT/artifact/dir"
echo art > "$OUT/artifact/dir/f.txt"
RES_ARTIFACT="dir/f.txt $(sha < "$OUT/artifact/dir/f.txt")" result 0
EOF
  go
  fin "가져올 파일이 있는 결과를 받는다" -:0 완료 0.0000
  chk "가져온 파일이 결과 디렉터리에 있다" eq "$(cat "$S/run/result/artifact/dir/f.txt" 2>/dev/null)" art

  sc artifact-dot
  mkreq run
  agent <<'EOF'
mkdir -p "$OUT/artifact/dir"
echo art > "$OUT/artifact/dir/f.txt"
RES_ARTIFACT="./dir//f.txt $(sha < "$OUT/artifact/dir/f.txt")" result 0
EOF
  go
  fin "./ 와 // 가 든 경로의 결과를 받는다" -:0 완료 0.0000
  chk "그 파일이 결과 디렉터리에 있다" eq "$(cat "$S/run/result/artifact/./dir//f.txt" 2>/dev/null)" art

  sc collect
  agent <<'EOF'
mkdir -p "$OUT"
echo pack > "$OUT/collect.tar.gz"
RES_COLLECT="ok $(sha < "$OUT/collect.tar.gz") 5 1" result 0
EOF
  go
  fin "회수한 묶음이 있는 결과를 받는다" -:0 완료 0.0000
  chk "묶음이 결과 디렉터리에 있다" eq "$(cat "$S/run/result/collect.tar.gz" 2>/dev/null)" pack
  sc collect-fail
  echo 'RES_COLLECT="fail 회수할 경로가 없다 — dist" result 0' | agent
  go
  fin "회수하지 못했다는 결과도 그대로 받는다" -:0 완료 0.0000
  chk "그때는 묶음을 받으려 하지 않는다" test ! -e "$S/mock/n.run.get.collect.tar.gz" -a -s "$S/run/result/result"
  sc collect-lost
  echo 'RES_COLLECT="ok $(echo x | sha) 5 1" result 0' | agent
  go
  fin "묶음을 받지 못하면 결과없음과 유실" 결과없음 유실 0.0000
  chk "묶음이 없는 결과를 넘기지 않는다" test ! -e "$S/run/result/result"

  while IFS='|' read -r n v; do
    sc "refuse-$n"
    echo "$v" | agent
    go
    fin "받은 결과의 [$v] 은 결과거부" 결과거부 완료 0.0000
    chk "거부한 결과를 넘기지 않는다($n)" test ! -e "$S/run/result/result"
  done <<'EOF'
1|RES_IMAGE="ubuntu2404 ami-0ffff" result 0
2|RES_IMAGE="other ami-0123456789abcdef0" result 0
3|result 256
4|result x
5|RES_STARTED=soon result 0
6|RES_END=ended=1 result 0
7|RES_ARTIFACT="../x 00" result 0
8|RES_ARTIFACT="/etc/x 00" result 0
9|RES_ARTIFACT="a/../b 00" result 0
10|RES_ARTIFACT=" 00" result 0
11|RES_ARTIFACT="dir/ 00" result 0
12|RES_COLLECT="" result 0
13|RES_COLLECT="ok 00 5 1" result 0
14|RES_COLLECT="ok $(echo x | sha) 5" result 0
15|RES_COLLECT="fail " result 0
16|RES_COLLECT="fail a$(printf '\ncollect=fail b')" result 0
EOF

  sc get-fail
  echo silent | hook get.output
  go
  fin "[행 run 10 결과 받기] 세 번 받지 못하면 결과없음과 유실" 결과없음 유실 0.0821
  chk "받기를 세 번 한다" eq "$(cat "$S/mock/n.run.get.output")" 3
  sc get-late
  # shellcheck disable=SC2016
  echo '[ "$N" -ge 3 ] || fail SlowDown 1; return 99' | hook get.result
  go
  fin "받기가 두 번 실패하고 되면 결과를 받는다" -:0 완료 0.0821

  # The instance speaks a little at a time: one more piece at each listing.
  sc pieces
  echo ':' | agent
  hook list <<'EOF'
case "$N" in
  2) piece 0 "$(printf 'one\nx')x" ;;
  3) piece 6 "two" ;;
  4) piece 9 "$(printf '\nthree')" ;;
  6) printf 'one\nxxtwo\nthree\nfour\n' > "$OUT/output"; result 0 ;;
esac
return 99
EOF
  # shellcheck disable=SC2016
  echo '[ "$N" -ge 2 ] || silent; return 99' | hook get.out.000000000006
  go
  fin "[행 run 9 조각 받기] 받지 못한 조각은 다음 차례에 다시 받는다" -:0 완료 0.0000
  chk "조각은 순서대로 한 번씩 찍히고 나머지는 output 에서 찍는다" eq "$(cat "$S/run.out")" $'one\nxxtwo\nthree\nfour'
  chk "앞 조각이 빠진 동안 뒤 조각을 찍지 않는다" eq "$(cat "$S/mock/n.run.get.out.000000000006")" 2
  sc piece-lost
  echo ':' | agent
  hook list <<'EOF'
case "$N" in
  1) piece 0 "late" ;;
  4) printf 'later\n' > "$OUT/output"; result 0 ;;
esac
return 99
EOF
  go
  fin "[행 에이전트 10 조각 올리기] 늦게 온 조각이 있어도 결과를 받는다" -:0 완료 0.0000
  chk "끝내 오지 않은 조각은 output 에서 찍는다" eq "$(cat "$S/run.out")" later
}

g_ends() {
  local r
  sc abort-time
  echo 'now_add 1800; piece 0 partial; abort 시간초과' | agent
  go
  fin "에이전트가 시간초과를 알리면 시간초과" 시간초과 시간초과 0.0411
  chk "그때까지의 출력을 찍는다" eq "$(cat "$S/run.out")" partial
  while IFS= read -r r; do
    sc "abort-tools-${r%% *}${r##* }"
    echo 'abort 도구없음' | agent
    go
    fin "[행 $r] 에이전트가 도구없음을 알리면 도구없음과 완료" 도구없음 완료 0.0000
  done <<'EOF'
에이전트 1 받기
에이전트 2 도구 확인
에이전트 5·8 복제와 fetch
EOF
  sc abort-odd
  echo 'abort 몰라' | agent
  go
  fin "모르는 사유의 abort 는 결과없음" 결과없음 유실 0.0000
  sc abort-fail
  echo 'abort 시간초과' | agent
  echo 'fail AccessDenied 1' | hook get.abort
  go
  fin "[행 run 9 abort 받기] 세 번 받지 못하면 결과없음과 유실" 결과없음 유실 0.0000
  chk "abort 받기를 세 번 한다" eq "$(cat "$S/mock/n.run.get.abort")" 3

  sc gone
  echo ':' | agent
  echo 'printf "terminated\tClient.InstanceInitiatedShutdown\n"' | hook state
  go
  fin "[행 에이전트 12·13 올리기] 결과 없이 꺼진 인스턴스는 결과없음과 유실" 결과없음 유실 0.0000
  sc gone-abort
  echo 'piece 0 text' | agent
  echo 'printf "stopping\tNone\n"' | hook state
  go
  fin "[행 에이전트 abort 올리기] abort 없이 꺼진 인스턴스도 결과없음과 유실" 결과없음 유실 0.0000
  sc gone-spot
  echo ':' | agent
  echo 'printf "shutting-down\tServer.SpotInstanceTermination\n"' | hook state
  go
  fin "스팟 중단으로 사라지면 중단" 중단 중단 0.0000
  chk "스팟 중단의 종료 코드는 75 다" eq "$RC" 75
  sc gone-late
  echo ':' | agent
  # shellcheck disable=SC2016
  echo 'IN="$B/inbox/AROATESTROLE:i-0abc"; OUT="$B/outbox/AROATESTROLE:i-0abc"; result 0; printf "terminated\tNone\n"' | hook state
  go
  fin "꺼지기 직전에 올라온 결과를 받는다" -:0 완료 0.0000
  sc gone-unlisted
  echo ':' | agent
  echo 'printf "terminated\tNone\n"' | hook state
  # shellcheck disable=SC2016
  echo 'case "$N" in 5) silent ;; 6) result 0 ;; esac; return 99' | hook list
  go
  fin "꺼진 뒤 목록을 읽지 못하면 다음 차례에 다시 본다" -:0 완료 0.0000

  sc state-fail
  echo ':' | agent
  # shellcheck disable=SC2016
  echo 'case "$N" in 1) fail InvalidInstanceID.NotFound ;; 2) silent ;; 3) return 0 ;; esac; return 99' | hook state
  # shellcheck disable=SC2016
  echo '[ "$N" -lt 17 ] || result 0; return 99' | hook list
  go
  fin "[행 run 9 인스턴스 상태] 상태를 읽지 못하면 판정하지 않고 이어 간다" -:0 완료 0.0000
  chk "상태는 네 차례에 한 번 읽는다" eq "$(cat "$S/mock/n.run.state")" 4

  sc term
  echo ':' | agent
  go_bg
  wait_until test -e "$S/mock/n.run.list"
  kill -TERM "$PID"
  join "$PID"
  fin "기동 뒤 TERM 이 오면 종료를 요청하고 중단" 중단 중단 0.0000
  sc hup
  echo ':' | agent
  go_bg
  wait_until test -e "$S/mock/n.run.list"
  kill -HUP -- "-$PID"
  join "$PID"
  fin "창이 닫혀도 종료를 요청하고 중단" 중단 중단 0.0000
  chk "HUP 로 끝나면 종료 코드가 129 다" eq "$RC" 129
  sc pipe
  echo 'piece 0 "text"; piece 4 "more"; now_add 60; result 0' | agent
  (cd "$repo" && bash "$EX" run --request "$S/run/request" --result "$S/run/result" --verdict "$S/run/verdict" 2> "$S/run.err" | true)
  fin "출력을 읽는 쪽이 먼저 닫혀도 끝까지 간다" -:0 완료 0.0014
}

g_deadline() {
  # 90 minutes and 300 seconds after the launch.
  local over=$((90 * 60 + 301))
  sc deadline
  echo "now_add $over" | agent
  go
  fin "마감이 지나도록 결과가 없으면 시간초과이고 비용은 max_minutes 까지다" 시간초과 시간초과 0.1232
  sc deadline-edge
  echo "now_add $((over - 1))" | agent
  # shellcheck disable=SC2016
  echo '[ "$N" -lt 3 ] || result 0; return 99' | hook list
  go
  fin "마감 시각까지는 기다린다" -:0 완료 0.1232
  sc woke
  echo "now_add 90000; result 0" | agent
  echo 'printf "i-0abc\tterminated\n"' | hook term
  go
  fin "마감 뒤에 깨어도 와 있던 결과를 받고 비용은 max_minutes 까지만 센다" -:0 완료 0.1232
  sc woke-offline
  echo "now_add 90000; result 0" | agent
  # shellcheck disable=SC2016
  echo '[ "$N" -gt 1 ] || silent; return 99' | hook list
  go
  fin "깬 직후 목록을 읽지 못해도 와 있던 결과를 받는다" -:0 완료 0.1232
  sc offline
  echo "now_add 90000; result 0" | agent
  echo silent | hook list
  go
  fin "[행 run 9 목록 읽기] 마감 뒤 연속 20번 읽지 못하면 결과없음과 유실" 결과없음 유실 0.1232
  chk "목록을 스무 번 읽어 본다" eq "$(cat "$S/mock/n.run.list")" 20

  sc term-gone
  echo 'now_add 90000; result 0' | agent
  echo 'fail InvalidInstanceID.NotFound' | hook term
  go
  fin "[행 run 11 종료 요청] 찾을 수 없다는 답은 확인이 아니어서 확정이 - 다" -:0 완료 -
  chk "종료를 세 번 요청한다" eq "$(cat "$S/mock/n.run.term")" 3
  chk "확인하지 못한 비용은 - 다" eq "$(vget 비용)" -
  sc term-late
  # shellcheck disable=SC2016
  echo 'case "$N" in 1) silent ;; 2) printf "i-0abc\trunning\n"; return 0 ;; esac; return 99' | hook term
  go
  fin "종료 요청이 세 번째에 확인되면 비용을 적는다" -:0 완료 0.0821

  sc month
  clock 1767225599
  go
  fin "달이 바뀌기 직전에 예약한 실행이 끝난다" -:0 완료 0.0821
  chk "그 실행의 줄은 모두 예약한 달에 있다" eq "$(ls "$U") $(states)" "202512.tsv 예약 실행중 완료 "
  sc month-lost
  clock 1767225600
  urow 202512 1 1767135600 - 예약
  go
  chk "지난달의 닫히지 않은 줄은 지난달 파일에서 유실이 된다" eq "$(tail -n 1 "$U/202512.tsv" | cut -f 11)" 유실
  chk "새 실행은 이번 달 파일에 적힌다" eq "$(cut -f 11 "$U/202601.tsv" | tr '\n' ' ')" "예약 실행중 완료 "
}

g_sweep() {
  sc sweep
  # An hour old and nobody's; just ten minutes old; young; no readable time.
  echo 'printf "i-0a1\t2025-12-15T11:00:00+00:00\ni-0a2\t2025-12-15T11:50:00+00:00\ni-0a3\t2025-12-15T11:59:00+00:00\ni-0a4\tNone\ni-0a5\t2025-12-15T11:49:59Z\n"' | hook sweep
  go
  fin "남은 인스턴스를 정리하고 돈다" -:0 완료 0.0821
  chk "10분이 지난 것만 한 번에 끝낸다" eq "$(calls | grep terminate-instances | sed -n 1p | sed 's/.*--instance-ids \(.*\) --query.*/\1/')" "i-0a1 i-0a5"
  chk "실행 태그 값이 1 이고 꺼지지 않은 인스턴스만 찾는다" eq "$(calls | grep LaunchTime | grep -c -e \
    '--filters Name=tag:cc-spot-run,Values=1 Name=instance-state-name,Values=pending,running,stopping,stopped ')" 1
  sc sweep-fail
  echo 'fail UnauthorizedOperation' | hook sweep
  go
  fin "[행 run 5 describe-instances] 정리할 것을 찾지 못해도 이어 간다" -:0 완료 0.0821
  sc sweep-term
  echo 'printf "i-0a1\t2025-12-15T11:00:00+00:00\n"' | hook sweep
  # shellcheck disable=SC2016
  echo 'case "$*" in *i-0a1*) silent ;; esac; return 99' | hook term
  go
  fin "[행 run 5 terminate-instances] 정리가 실패해도 이어 간다" -:0 완료 0.0821
  chk "실패한 정리를 되풀이하지 않는다" eq "$(calls | grep -c 'terminate-instances --instance-ids i-0a1 ')" 1

  # Run a cannot record that it runs, because the lock is held while it
  # launches; run b then sweeps.
  lock_live
  sc sweep-live
  export HOSTQ_TEST_SPOT_LOCK_SECS=1
  mkreq a
  mkreq b
  echo ':' | agent agent.a
  echo i-0aa > "$S/mock/iid.a"
  echo i-0bb > "$S/mock/iid.b"
  echo "mkdir -p '$U/.lock/$LOCKTOKEN'; return 99" | hook a.fleet
  echo 'printf "i-0aa\t2025-12-15T12:00:00+00:00\ni-0a1\t2025-12-15T12:00:00+00:00\n"' | hook b.sweep
  go_bg a
  wait_until test -e "$S/mock/n.a.list"
  rm -rf "$U/.lock"
  chk "[행 run 7 실행중 줄] 잠금을 잡지 못하면 줄 없이 전송으로 이어 간다" eq "$(states a)" "예약 "
  clock "$((T0 + 700))"
  export HOSTQ_TEST_SPOT_LOCK_SECS=30
  go b
  fin "다른 실행이 살아 있는 동안 도는 실행" -:0 완료 0.0821 b
  chk "실행중 줄이 없는 살아 있는 실행의 인스턴스를 끝내지 않는다" \
    eq "$(calls | grep '^v0 b ec2 terminate-instances' | sed 's/.*--instance-ids \(.*\) --query.*/\1/' | tr '\n' ' ')" "i-0a1 i-0bb "
  kill -TERM "$PID"
  join "$PID"
  fin "그 실행도 신호로 끝난다" 중단 중단 '*' a

  sc end-lock
  export HOSTQ_TEST_SPOT_LOCK_SECS=1
  echo "mkdir -p '$U/.lock/$LOCKTOKEN'; now_add 3600; result 0" | agent
  go
  chk "[행 run 12 마지막 줄] 마감에서 잠금을 잡지 못해도 결과 파일을 쓴다" eq "$(vget 결과) $(vget 비용)" "돌았음 0.0821"
  chk "마지막 줄이 없으면 실행중으로 남는다" eq "$(states)" "예약 실행중 "
  chk "마감에서 잠금을 잡지 못해도 종료를 요청한다" eq "$(calls | grep -c '^v0 run ec2 terminate-instances')" 1
  rm -rf "$U/.lock"
  clock "$((T0 + 90000))"
  mkreq next
  rm -f "$S/mock/agent"
  go next
  fin "다음 실행이 돈다" -:0 완료 0.0821 next
  chk "닫히지 않은 줄을 다음 실행이 유실로 닫는다" eq "$(states)" "예약 실행중 유실 "

  sc old-dirs
  mkdir -p "$E/old" "$E/new"
  touch -t 202001010000 "$E/old"
  go
  chk "30일이 지난 상태 디렉터리만 지운다" test ! -e "$E/old" -a -d "$E/new"
}

# --- the container ---------------------------------------------------------------------------

# Runs docker as a child for at most $1 seconds. The parent stays and kills it:
# the docker command itself ignores an alarm it inherits.
timed() {
  # shellcheck disable=SC2016
  perl -e '
    my $t = shift;
    my $p = fork;
    defined $p or exit 126;
    if (!$p) { exec @ARGV or exit 127 }
    $SIG{ALRM} = sub { kill KILL => $p; waitpid $p, 0; exit 124 };
    alarm $t;
    waitpid $p, 0;
    exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
  ' "$@"
}

# What runs inside the container, as root. Every scenario is a directory below
# /w/ct with the inbox the executor made, bent as the scenario needs.
write_inner() {
  cat > "$1" <<'INNER'
#!/usr/bin/env bash
trap 'chown -R "$OWNER" /w' EXIT
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -y -qq git iptables curl procps ca-certificates > /w/apt.log 2>&1 || { echo install > /w/failed; exit 1; }
need=""
command -v useradd > /dev/null || need="$need passwd"
command -v runuser > /dev/null && command -v setsid > /dev/null || need="$need util-linux" # lint-bash-portability: disable=setsid
# shellcheck disable=SC2086
[ -z "$need" ] || apt-get install -y -qq $need >> /w/apt.log 2>&1 || { echo install > /w/failed; exit 1; }

# The real curl and git say who called them, and with how many AWS_ variables.
: > /tmp/calls
chmod 666 /tmp/calls
for t in curl git; do
  mv "/usr/bin/$t" "/usr/bin/$t.real"
  printf '#!/bin/bash\nprintf "%%s\\n" "%s uid=$(id -u) aws=$(env | grep -c ^AWS_) $*" >> /tmp/calls\n[ "$1" != ls-files ] || [ ! -e /srv/cc-spot/slow ] || sleep 600\nexec /usr/bin/%s.real "$@"\n' "$t" "$t" > "/usr/bin/$t"
  chmod 755 "/usr/bin/$t"
done
export PATH="/w/ctbin:$PATH" AWS_ACCESS_KEY_ID=root-only AWS_SECRET_ACCESS_KEY=root-only
export SPOT_BUCKET=bucket-t SPOT_PREFIX=role:i-0ct SPOT_REGION=r

# Prints the pids that have the agent's FIFO open: for reading only with $1 = r,
# in any way with $1 = any.
fifo_pids() {
  local f pid flags
  for f in /proc/[0-9]*/fd/*; do
    [ "$f" -ef /run/spot/output.fifo ] || continue
    pid=${f#/proc/}
    pid=${pid%%/*}
    if [ "$1" = r ]; then
      flags=$(sed -n 's/^flags:[[:space:]]*//p' "/proc/$pid/fdinfo/${f##*/}" 2>/dev/null)
      [ -n "$flags" ] && [ $((8#$flags & 3)) = 0 ] || continue
    fi
    echo "$pid"
  done | sort -u
}

# Kills the reader of the output once the command's first line went through.
kill_reader() {
  local p
  until grep -q READER-UP /run/spot/output 2>/dev/null; do sleep 0.1; done
  for p in $(fifo_pids r); do
    kill -KILL "$p" && echo "$p" >> "$CT/killed"
  done
}

# Keeps a writing end of the FIFO that is not the agent's, and says so.
hold_fifo() {
  until [ -p /run/spot/output.fifo ]; do sleep 0.1; done
  exec 9> /run/spot/output.fifo
  : > /tmp/ct.held
  exec sleep infinity
}

for d in /w/ct/*/; do
  d=${d%/}
  export CT=$d
  pkill -KILL -u cc-spot
  userdel cc-spot 2>/dev/null
  iptables -F OUTPUT
  ip6tables -F OUTPUT
  rm -rf /srv/cc-spot /run/spot
  mkdir -p /run/spot
  : > /tmp/calls
  export SPOT_DEADLINE=$(($(date +%s) + $(cat "$d/left")))
  export HOSTQ_TEST_SPOT_KILL_SECS=$(cat "$d/kill-secs" 2>/dev/null || echo 1)
  export HOSTQ_TEST_SPOT_COLLECT_MAX=$(cat "$d/collect-max" 2>/dev/null || echo 524288000)
  bash /w/spot-agent.sh > "$d/log" 2>&1 &
  agent=$!
  hook=""
  if [ -e "$d/kill-reader" ]; then
    kill_reader &
    hook=$!
  elif [ -e "$d/hold-fifo" ]; then
    hold_fifo &
    hook=$!
  fi
  wait "$agent"
  echo "$?" > "$d/rc"
  stat -c '%n %a %U' /run/spot/output /run/spot/output.fifo > "$d/modes" 2>&1 # lint-bash-portability: disable=stat -c
  fifo_pids any > "$d/fifo-pids"
  if [ -n "$hook" ]; then
    kill "$hook" 2>/dev/null
    wait "$hook" 2>/dev/null
  fi
  rm -f /tmp/ct.held
  id -u cc-spot > "$d/uid" 2>/dev/null
  pgrep -u cc-spot > "$d/procs"
  iptables -L OUTPUT -v -n -x > "$d/rules"
  stat -c '%a %U' /run/spot > "$d/runmode" # lint-bash-portability: disable=stat -c
  cp /tmp/calls "$d/calls"
done
INNER
}

ct_sc() {
  C="$work/w/ct/$1"
  mkdir -p "$C"
  cp -R "$inbox" "$C/inbox"
  echo "${2:-5400}" > "$C/left"
}
# Appends lines to the scenario's request, before its end line.
ct_req() {
  grep -v -e '^end=' -e '^arg=' "$C/inbox/request" > "$C/req.new"
  cat >> "$C/req.new"
  echo end=v1 >> "$C/req.new"
  mv -f "$C/req.new" "$C/inbox/request"
}
ct_conf() { printf 'v=1\nlimit_secs=%s\nchunk_secs=1\nend=v1\n' "$1" > "$C/inbox/agent.conf"; }
rget() { sed -n "s/^$1=//p" "$C/outbox/result" 2>/dev/null; }
# ct_collect <scenario> <kind> <values of collect, by spaces> <shell text> [<seconds left>]
ct_collect() {
  local text=${4//%/%25}
  ct_sc "$1" "${5:-5400}"
  ct_conf 600
  sed 's/^prepare=.*/prepare=mkdir old; echo o > old\/o.txt/' "$inbox/request" > "$C/inbox/request"
  {
    printf 'collect_kind=%s\n' "$2"
    printf '%s\n' "$3" | tr ' ' '\n' | sed 's/^/collect=/'
    printf 'arg=bash\narg=-c\narg=%s\n' "${text//$'\n'/%0A}"
  } | ct_req
}
# ct_got <label> <scenario> <files, each followed by |>: the files were sent, and
# the result's line describes the object.
ct_got() {
  local got n
  C="$work/w/ct/$2"
  rm -rf "$C/x"
  mkdir "$C/x"
  tar -xzf "$C/outbox/collect.tar.gz" -C "$C/x" 2>/dev/null
  got=$(cd "$C/x" && find . ! -type d | LC_ALL=C sort | sed 's,^\./,,' | tr '\n' '|')
  n=$(printf '%s' "$3" | tr -cd '|' | wc -c)
  chk "컨테이너 — $1" eq "$got $(rget exit) $(rget collect)" \
    "$3 0 ok $(sha < "$C/outbox/collect.tar.gz") $(($(wc -c < "$C/outbox/collect.tar.gz"))) $((n))"
}
# ct_lost <label> <scenario> <reason>: nothing was sent, for that reason.
ct_lost() {
  C="$work/w/ct/$2"
  chk "컨테이너 — $1" eq "$(rget exit) $(rget collect) $(ls "$C/outbox" | grep -c collect)" "0 fail $3 0"
}
# ct_abort <label> <reason>: the agent gave up for that reason, no test command ran.
ct_abort() {
  if [[ "$(cat "$C/outbox/abort" 2>/dev/null)" == $'v=1\n사유='"$2"$'\nend=v1' && ! -e "$C/outbox/result" \
    && "$(cat "$C/rc")" == 0 && "$(cat "$C"/outbox/out.* 2>/dev/null)" != *TEST-RAN* ]]; then
    ok "$1"
  else
    bad "$1" "$(ls "$C/outbox" 2>/dev/null; tail -n 20 "$C/log")"
  fi
}

g_container() {
  local rc inbox out v n held="출력의 쓰기 쪽이 닫히지 않아 받기를 끊는다"
  # The inbox comes from the executor, so the agent gets the very pack it sends.
  sc ct-source
  go
  inbox="$S/mock/bucket/inbox/$ROLE:i-0abc"
  if [[ ! -s "$inbox/objects.pack" || ! -s "$inbox/request" ]]; then
    bad "컨테이너 — 실행기가 올린 inbox 가 있다" "$(cat "$S/run.err")"
    return
  fi

  if ! command -v docker > /dev/null 2>&1 || ! HOME="$real_home" timed 30 docker info > /dev/null 2>&1; then
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
      bad "컨테이너 — CI 에서는 Docker 가 돌아야 한다"
    else
      echo "SKIP: Docker 가 돌지 않아 컨테이너 시험을 건너뜁니다"
    fi
    return
  fi
  export HOME="$real_home"
  if ! timed 30 docker image inspect ubuntu:24.04 > /dev/null 2>&1 \
    && ! timed 300 docker pull -q ubuntu:24.04 > "$work/pull.log" 2>&1; then
    bad "컨테이너 — ubuntu:24.04 이미지를 받는다" "$(tail -n 5 "$work/pull.log")"
    return
  fi

  mkdir -p "$work/w/ctbin" "$work/w/ct"
  cp "$src/spot-agent.sh" "$work/w/spot-agent.sh"
  cat > "$work/w/ctbin/aws" <<'EOF'
#!/bin/bash
map() { case "$1" in s3://bucket-t/inbox/role:i-0ct/*) echo "$CT/inbox/${1#*/role:i-0ct/}" ;; s3://*) echo "$CT/outbox/${1#*/role:i-0ct/}" ;; *) echo "$1" ;; esac; }
[ "$1 $2" = "s3 cp" ] || exit 252
echo "$*" >> "$CT/aws.log"
to=$(map "$4")
mkdir -p "$(dirname "$to")"
cp "$(map "$3")" "$to"
EOF
  cat > "$work/w/ctbin/curl" <<'EOF'
#!/bin/bash
case "$*" in *latest/api/token*) echo tok ;; *latest/meta-data/ami-id*) echo ami-0123456789abcdef0 ;; *) exit 22 ;; esac
EOF
  cat > "$work/w/ctbin/spot-verify-tools" <<'EOF'
#!/bin/bash
echo "ok bash: GNU bash, version 5.2"
echo "ok docker daemon: running"
[ ! -e "$CT/no-tools" ]
EOF
  printf '#!/bin/bash\nexit 0\n' > "$work/w/ctbin/docker"
  chmod +x "$work/w/ctbin"/*
  write_inner "$work/w/inner.sh"

  ct_sc normal
  ct_conf 600
  awk '/^prepare=/ { print "prepare=echo prep-uid=$(id -u) prep-aws=$(env | grep -c ^AWS_) $FOO; echo made > made.txt"; next } { print }' \
    "$C/inbox/request" > "$C/req.new" && mv -f "$C/req.new" "$C/inbox/request"
  ct_req <<'EOF'
env=FOO=a b
artifact=made.txt
artifact=./made.txt
artifact=.//made.txt
artifact=./link.txt
artifact=link.txt
artifact=ldir/b.txt
artifact=ldir//b.txt
artifact=missing.txt
arg=bash
arg=-c
arg=echo%20TEST-RAN%0Aecho%20uid=$(id%20-u)%20aws=$(env%20|%20grep%20-c%20^AWS_)%20"$FOO"%0Aecho%20home=$HOME%20cwd=$PWD%0Aecho%20fetch=$(git%20rev-parse%20FETCH_HEAD)%20head=$(git%20rev-parse%20HEAD)%0A/usr/bin/curl%20-s%20-m%205%20-X%20PUT%20http://169.254.169.254/latest/api/token;%20echo%20curl=$?%0Als%20/run/spot%202>/dev/null;%20echo%20ls=$?%0Agit%20status%20--short%20|%20wc%20-l%0Aln%20-s%20/etc/passwd%20link.txt;%20ln%20-s%20d%20ldir%0Aecho%20to-stderr%20>&2%0Aecho%20"arg:$1"%0Aumask%0Atail%20-f%20/dev/null%20&%0Aexit%203
arg=zero
arg=100%25%20%0Aok
EOF
  ct_sc limit
  ct_conf 5
  ct_req <<'EOF'
arg=bash
arg=-c
arg=echo%20LONG;%20tail%20-f%20/dev/null%20&%20setsid%20tail%20-f%20/dev/null%20&%20tail%20-f%20/dev/null
EOF
  # Cleans up for longer than the two seconds runuser gives its child after TERM.
  ct_sc term-slow
  ct_conf 5
  echo 60 > "$C/kill-secs"
  ct_req <<'EOF'
arg=bash
arg=-c
arg=finish()%20{%20sleep%203;%20echo%20LAST-LINE;%20exit%200;%20};%20trap%20finish%20TERM;%20echo%20UP;%20while%20:;%20do%20sleep%200.1;%20done
EOF
  ct_sc env-names
  ct_conf 600
  sed 's#^prepare=.*#prepare=echo prep=$(umask),$HOME,$USER,$LOGNAME,$PATH,$LANG,$OTHER,$(env | grep -c from-mac)#' \
    "$inbox/request" > "$C/inbox/request"
  ct_req <<'EOF'
env=HOME=/from-mac/home
env=USER=from-mac
env=LOGNAME=from-mac
env=SHELL=/from-mac/sh
env=PATH=/from-mac/bin
env=PWD=/from-mac/pwd
env=TMPDIR=/from-mac/tmp
env=LANG=C
env=OTHER=kept
arg=bash
arg=-c
arg=echo%20test=$(umask),$HOME,$USER,$LOGNAME,$PATH,$LANG,$OTHER,$(env%20|%20grep%20-c%20from-mac)%0Aecho%20files=$(find%20.%20-path%20./.git%20-prune%20-o%20-type%20f%20!%20-perm%20-004%20-print%20|%20wc%20-l)/$(find%20.%20-path%20./.git%20-prune%20-o%20-type%20f%20-perm%20-004%20-print%20|%20wc%20-l)
EOF
  ct_sc deadline 200
  ct_conf 600
  ct_req <<'EOF'
arg=echo
arg=TEST-RAN
EOF
  ct_sc prep-share 800
  ct_conf 600
  sed 's/^prepare=.*/prepare=echo TEST-RAN/' "$inbox/request" > "$C/inbox/request"
  ct_req <<'EOF'
arg=echo
arg=TEST-RAN
EOF
  ct_sc prep-fail
  ct_conf 600
  sed 's/^prepare=.*/prepare=echo preparing; exit 9/' "$inbox/request" > "$C/inbox/request"
  ct_req <<'EOF'
arg=echo
arg=TEST-RAN
EOF
  ct_sc no-tools
  : > "$C/no-tools"
  ct_req <<'EOF'
arg=echo
arg=TEST-RAN
EOF
  ct_sc bad-pack
  head -c 100 "$inbox/objects.pack" > "$C/inbox/objects.pack"
  ct_req <<'EOF'
arg=echo
arg=TEST-RAN
EOF
  ct_sc reopen
  ct_conf 600
  sed 's,^prepare=.*,prepare=echo p1; echo p2 > /dev/stderr; echo p3; echo p4 | tee /dev/stderr > /dev/null; echo p5,' \
    "$inbox/request" > "$C/inbox/request"
  ct_req <<'EOF'
arg=bash
arg=-c
arg=echo%20t1;%20echo%20t2%20>%20/dev/stderr;%20echo%20t3;%20echo%20t4%20|%20tee%20/dev/stderr%20>%20/dev/null;%20echo%20t5
EOF
  ct_sc prep-behind
  ct_conf 120
  sed 's,^prepare=.*,prepare=(until [ -e go.sig ]; do sleep 0.1; done; echo behind; : > done.sig) \& echo prepared,' \
    "$inbox/request" > "$C/inbox/request"
  ct_req <<'EOF'
arg=bash
arg=-c
arg=echo%20before;%20:%20>%20go.sig;%20until%20[%20-e%20done.sig%20];%20do%20sleep%200.1;%20done;%20echo%20after
EOF
  ct_sc reader-quiet
  ct_conf 30
  : > "$C/kill-reader"
  ct_req <<'EOF'
arg=bash
arg=-c
arg=echo%20READER-UP;%20exec%20tail%20-f%20/dev/null
EOF
  ct_sc reader-zero
  ct_conf 30
  : > "$C/kill-reader"
  ct_req <<'EOF'
arg=bash
arg=-c
arg=trap%20""%20PIPE;%20echo%20READER-UP;%20while%20echo%20x;%20do%20sleep%200.1;%20done%202>%20/dev/null;%20exit%200
EOF
  ct_sc writer-held
  ct_conf 30
  : > "$C/hold-fifo"
  ct_req <<'EOF'
arg=bash
arg=-c
arg=until%20[%20-e%20/tmp/ct.held%20];%20do%20sleep%200.1;%20done;%20echo%20w1;%20echo%20w2%20>&2;%20exit%205
EOF
  ct_collect co-new build '*' 'mkdir -p dist node_modules/x .next/cache .next/static web/coverage none; echo a > dist/a.js; chmod 755 dist/a.js
    ln dist/a.js dist/hard.js; echo b > "dist/가 b.js"; echo s > secret.txt; echo t > a.txt
    for f in node_modules/x/n .next/cache/c .next/static/s web/coverage/v; do echo x > $f; done'
  ct_collect co-zero build '*' true
  ct_collect co-apk gradle-debug '*' 'mkdir -p app/build/outputs/apk app/build/tmp; echo a > app/build/outputs/apk/a.apk; echo t > app/build/tmp/t'
  ct_collect co-apk-none gradle-debug '*' 'mkdir -p app/build/tmp; echo t > app/build/tmp/t'
  ct_collect co-path build 'dist ./out//r.txt old' 'mkdir -p dist/node_modules dist/sub/.git out; for f in dist/node_modules/n dist/sub/.git/g dist/sub/s out/r.txt out/other; do echo x > $f; done'
  ct_collect co-path-none build 'dist nope' 'mkdir dist; echo x > dist/a'
  ct_collect co-link build '*' 'mkdir dist; ln -s /etc/passwd dist/l'
  ct_collect co-path-link build 'dist' 'mkdir real; echo x > real/a; ln -s real dist'
  ct_collect co-path-up build 'up/a' 'mkdir real; echo x > real/a; ln -s real up'
  ct_collect co-elf build '*' 'mkdir dist; echo x > dist/a; cp /bin/true dist/t'
  ct_collect co-elf-gradle gradle '*' 'mkdir lib; cp /bin/true lib/t'
  ct_collect co-big build '*' 'mkdir dist; head -c 5000 /dev/urandom > dist/r'
  echo 1000 > "$C/collect-max"
  ct_collect co-exit build '*' 'mkdir dist; echo x > dist/a; exit 3'
  ct_collect co-closed gradle '*' 'mkdir lib; echo x > lib/a; chmod 000 lib/a'
  ct_collect co-control build '*' 'mkdir dist; echo x > "dist/$(printf "a\tb")"'
  ct_collect co-slow build '*' 'mkdir dist; echo x > dist/a; : > ~/slow' 280
  ct_conf 10

  timed 1800 docker run --rm --init --name "$ct_name" --cap-add NET_ADMIN -e "OWNER=$(id -u):$(id -g)" \
    -v "$work/w:/w" ubuntu:24.04 bash /w/inner.sh > "$work/ct.log" 2>&1
  rc=$?
  [[ "$rc" != 124 ]] || timed 30 docker rm -f "$ct_name" > /dev/null 2>&1
  if [[ "$rc" != 0 && ! -e "$work/w/ct/writer-held/rc" ]]; then
    bad "컨테이너 — 패키지를 설치하고 에이전트를 돌린다" "$rc $(cat "$work/w/failed" 2>/dev/null) $(tail -n 10 "$work/ct.log" "$work/w/apt.log" 2>/dev/null)"
    return
  fi

  C="$work/w/ct/normal"
  out="$C/outbox/output"
  n=$(cat "$C/uid")
  chk "컨테이너 — 결과가 올라오고 end=v1 로 끝난다" eq "$(tail -n 1 "$C/outbox/result" 2>/dev/null || tail -n 20 "$C/log")" end=v1
  chk "컨테이너 — result 를 마지막에 올린다" eq "$(tail -n 1 "$C/aws.log" | cut -d ' ' -f 4)" s3://bucket-t/outbox/role:i-0ct/result
  chk "컨테이너 — 테스트 명령은 root 가 아니고 AWS_ 변수가 없고 요청의 env 를 받는다" \
    eq "$(grep '^uid=' "$out")/$([[ "$n" -gt 0 ]] && echo y)" "uid=$n aws=0 a b/y"
  chk "컨테이너 — 준비 명령도 root 가 아니고 AWS_ 변수가 없다" eq "$(grep '^prep-uid=' "$out")" "prep-uid=$n prep-aws=0 a b"
  chk "컨테이너 — 테스트 사용자의 메타데이터 요청은 연결이 거절된다" eq "$(grep '^curl=' "$out")" curl=7
  chk "컨테이너 — 그 거절을 REJECT 규칙이 셌다" eq "$(awk '$3 == "REJECT" && $9 == "169.254.169.254" { print ($1 >= 2) ? "y" : $1 }' "$C/rules")" y
  chk "컨테이너 — FETCH_HEAD 는 베이스 커밋이고 HEAD 는 요청 커밋이다" eq "$(grep '^fetch=' "$out")" "fetch=$BASE head=$COMMIT"
  chk "컨테이너 — 복제본에서 HOME 을 두고 돈다" eq "$(grep '^home=' "$out")" "home=/srv/cc-spot cwd=/srv/cc-spot/work"
  chk "컨테이너 — 테스트 사용자는 작업 디렉터리를 읽지 못한다" eq "$(grep '^ls=' "$out" | grep -vc 'ls=0') $(cat "$C/runmode")" "1 700 root"
  chk "컨테이너 — 인자를 풀어 그대로 넘긴다" eq "$(grep -A 1 '^arg:' "$out")" $'arg:100% \nok'
  chk "컨테이너 — 표준오류도 같은 출력에 담긴다" grep -q '^to-stderr$' "$out"
  chk "컨테이너 — 결과의 commit, tree, exit 가 맞다" eq "$(rget commit) $(rget tree) $(rget exit)" "$COMMIT $TREE 3"
  chk "컨테이너 — 결과의 이미지와 도구 줄이 맞다" eq "$(rget image)/$(rget tools | tr '\n' ',')" \
    "ubuntu2404 $AMI/bash=GNU bash, version 5.2,docker daemon=running,"
  chk "컨테이너 — 요청과 출력의 sha256 이 맞다" eq "$(rget request_sha256) $(rget output_sha256)" "$(sha < "$C/inbox/request") $(sha < "$out")"
  v=$(echo made | sha)
  chk "컨테이너 — 일반 파일만 가져오고 ./ 와 // 가 든 경로도 받는다" eq "$(rget artifact)" \
    "made.txt $v"$'\n'"./made.txt $v"$'\n'".//made.txt $v"
  chk "컨테이너 — 조각을 이으면 출력과 같다" eq "$(cat "$C"/outbox/out.* | sha)" "$(sha < "$out")"
  chk "컨테이너 — 끝난 뒤 테스트 사용자의 프로세스가 없다" test ! -s "$C/procs"
  chk "컨테이너 — 출력 파일은 root 만 열고 FIFO 는 쓰기만 열려 있다" \
    eq "$(cat "$C/modes")" $'/run/spot/output 600 root\n/run/spot/output.fifo 622 root'
  chk "컨테이너 — 끝난 뒤 FIFO 를 연 프로세스가 없다" test ! -s "$C/fifo-pids"
  chk "컨테이너 — 쓰기 쪽이 다른 프로세스에 새지 않는다" eq "$(grep -cF "$held" "$C/log")" 0
  # The front end takes no key it does not know, and every single key once.
  v=$(sed 's/=.*//' "$C/outbox/result" | grep -v -e '^tools$' -e '^artifact$' | tr '\n' ' ')
  chk "컨테이너 — 결과의 키는 계약의 키뿐이다" eq "$v" \
    "v id request_sha256 commit tree image machine started ended exit output_sha256 end "
  chk "컨테이너 — 차단 확인 요청은 테스트 사용자의 것이다" eq "$(grep '^curl ' "$C/calls" | sed -n 1p | cut -d ' ' -f 1-3)" "curl uid=$n aws=0"
  for v in "clone -q" "checkout -q --detach" "rev-parse HEAD^{tree}" "fetch -q origin main"; do
    chk "컨테이너 — git $v 은 테스트 사용자로 돌고 AWS_ 변수가 없다" \
      eq "$(grep -F -- " $v" "$C/calls" | grep '^git ' | cut -d ' ' -f 1-3 | sort -u)" "git uid=$n aws=0"
  done
  chk "컨테이너 — root 는 복제본에서 git 을 돌리지 않는다" \
    eq "$(grep '^git uid=0 ' "$C/calls" | grep -vc -e ' init -q --bare ' -e ' --git-dir=/srv/cc-spot/origin.git ')" 0

  C="$work/w/ct/limit"
  ct_abort "컨테이너 — 제한 시간을 넘기면 시간초과" 시간초과
  chk "컨테이너 — 끊기 전의 출력을 올린다" eq "$(cat "$C"/outbox/out.* 2>/dev/null | sed -n 1p)" LONG
  chk "컨테이너 — 제한 시간을 넘긴 뒤 테스트 사용자의 프로세스가 남지 않는다" eq "$(cat "$C/procs")/$([[ -s "$C/uid" ]] && echo y)" /y
  C="$work/w/ct/term-slow"
  ct_abort "컨테이너 — TERM 뒤에 정리하는 명령도 제한 시간을 넘기면 시간초과" 시간초과
  chk "컨테이너 — TERM 뒤 2초 넘게 정리하고 쓴 마지막 줄을 올린다" eq "$(cat "$C"/outbox/out.* 2>/dev/null | tail -n 1)" LAST-LINE
  chk "컨테이너 — 정리가 끝난 뒤 테스트 사용자의 프로세스가 남지 않는다" eq "$(cat "$C/procs")/$([[ -s "$C/uid" ]] && echo y)" /y
  C="$work/w/ct/env-names"
  out="$C/outbox/output"
  v="0022,/srv/cc-spot,cc-spot,cc-spot,/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin,C,kept,0"
  chk "컨테이너 — 준비 명령은 umask 0022 이고 요청의 사용자·경로 변수를 받지 않고 다른 변수는 받는다" eq "$(grep '^prep=' "$out")" "prep=$v"
  chk "컨테이너 — 테스트 명령은 umask 0022 이고 요청의 사용자·경로 변수를 받지 않고 다른 변수는 받는다" eq "$(grep '^test=' "$out")" "test=$v"
  chk "컨테이너 — 복제본의 파일을 다른 사용자도 읽을 수 있다" eq "$(grep '^files=' "$out")" files=0/3
  chk "컨테이너 — 빠뜨린 변수의 이름만 표준오류에 적는다" \
    eq "$(sed -n 's/^spot-agent: 요청의 환경 변수 \([A-Z]*\) 은 넘기지 않는다$/\1/p' "$C/log" | tr '\n' ' ')$(grep -c from-mac "$C/log")" \
    "HOME USER LOGNAME SHELL PATH PWD TMPDIR 0"
  C="$work/w/ct/deadline"
  ct_abort "컨테이너 — 전원이 꺼지기 240초 안쪽이면 명령을 돌리지 않고 시간초과" 시간초과
  C="$work/w/ct/prep-share"
  ct_abort "컨테이너 — 준비 명령의 몫이 없으면 아무것도 돌리지 않고 시간초과" 시간초과
  C="$work/w/ct/prep-fail"
  ct_abort "컨테이너 — 준비 명령이 실패하면 도구없음" 도구없음
  chk "컨테이너 — 실패한 준비 명령의 출력을 올린다" eq "$(cat "$C"/outbox/out.* 2>/dev/null)" preparing
  C="$work/w/ct/no-tools"
  ct_abort "컨테이너 — 도구 확인이 실패하면 도구없음" 도구없음
  C="$work/w/ct/bad-pack"
  ct_abort "컨테이너 — 깨진 팩이면 도구없음" 도구없음

  C="$work/w/ct/reopen"
  out="$C/outbox/output"
  chk "컨테이너 — 명령이 /dev/stderr 를 다시 열어도 앞뒤 출력이 순서대로 남는다" \
    eq "$(cat "$out" 2>/dev/null)/$(rget exit)" $'p1\np2\np3\np4\np5\nt1\nt2\nt3\nt4\nt5/0'
  chk "컨테이너 — 다시 연 출력도 조각을 이으면 출력과 같다" eq "$(cat "$C"/outbox/out.* 2>/dev/null)" "$(cat "$out" 2>/dev/null)"
  C="$work/w/ct/prep-behind"
  chk "컨테이너 — 준비 명령이 남긴 프로세스의 출력이 제자리에 담긴다" \
    eq "$(cat "$C/outbox/output" 2>/dev/null)/$(rget exit)" $'prepared\nbefore\nbehind\nafter/0'
  for v in reader-quiet reader-zero; do
    C="$work/w/ct/$v"
    ct_abort "컨테이너 — 출력을 받는 프로세스가 죽으면 도구없음($v)" 도구없음
    chk "컨테이너 — 그 프로세스를 테스트가 죽였다($v)" test -s "$C/killed"
    chk "컨테이너 — 그 뒤 남은 프로세스가 없다($v)" eq "$(cat "$C/procs" "$C/fifo-pids")/$([[ -s "$C/uid" ]] && echo y)" /y
  done
  C="$work/w/ct/writer-held"
  chk "컨테이너 — 남이 쓰기 쪽을 쥐고 있어도 결과와 출력이 올라간다" \
    eq "$(cat "$C/outbox/output" 2>/dev/null)/$(rget exit)" $'w1\nw2/5'
  chk "컨테이너 — 쓰기 쪽이 남아 있었다고 로그에 남긴다" grep -qF "$held" "$C/log"

  ct_got "명령이 새로 만든 추적하지 않는 파일만 모은다" co-new '.next/static/s|dist/a.js|dist/hard.js|dist/가 b.js|secret.txt|'
  chk "컨테이너 — 모은 파일의 내용과 실행 비트가 그대로다" \
    eq "$(cat "$C/x/dist/hard.js" "$C/x/dist/가 b.js") $([[ -x "$C/x/dist/a.js" && ! -x "$C/x/secret.txt" ]] && echo y)" $'a\nb y'
  chk "컨테이너 — 묶음의 항목은 모두 일반 파일이다" eq "$(tar -tvzf "$C/outbox/collect.tar.gz" | cut -c 1 | sort -u)" -
  chk "컨테이너 — collect 줄은 end 바로 앞이다" eq "$(tail -n 2 "$C/outbox/result" | sed 's/=.*//' | tr '\n' ' ')" "collect end "
  chk "컨테이너 — 묶음을 result 보다 먼저 올린다" eq "$(tail -n 2 "$C/aws.log" | cut -d ' ' -f 4 | sed 's,.*/,,' | tr '\n' ' ')" "collect.tar.gz result "
  chk "컨테이너 — 파일 목록은 테스트 사용자의 git 이 만든다" \
    eq "$(grep '^git .* ls-files ' "$C/calls" | cut -d ' ' -f 1-3)" "git uid=$(cat "$C/uid") aws=0"
  ct_got "만든 파일이 없으면 0개로 성공이다" co-zero ''
  ct_got "gradle-debug 는 build/outputs 아래만 모은다" co-apk 'app/build/outputs/apk/a.apk|'
  ct_lost "gradle-debug 에서 모을 것이 없으면 실패다" co-apk-none "build/outputs 아래에 새로 만든 파일이 없다"
  ct_got "지정한 경로는 오래된 파일까지 모으고 .git 만 뺀다" co-path 'dist/node_modules/n|dist/sub/s|old/o.txt|out/r.txt|'
  ct_lost "지정한 경로가 없으면 실패다" co-path-none "회수할 경로가 없다 — nope"
  ct_lost "새로 만든 심볼릭 링크가 있으면 실패다" co-link "심볼릭 링크가 있다 — dist/l"
  ct_lost "지정한 경로가 심볼릭 링크면 실패다" co-path-link "회수할 경로에 심볼릭 링크가 있다 — dist"
  ct_lost "지정한 경로의 상위가 심볼릭 링크면 실패다" co-path-up "회수할 경로에 심볼릭 링크가 있다 — up/a"
  ct_lost "Gradle 이 아닌 빌드의 ELF 파일은 실패다" co-elf "맥에서 쓸 수 없는 ELF 파일이 있다 — dist/t"
  ct_got "Gradle 빌드의 ELF 파일은 모은다" co-elf-gradle 'lib/t|'
  ct_lost "압축한 크기가 상한을 넘으면 실패다" co-big "압축한 크기가 1000바이트를 넘는다"
  ct_lost "테스트 사용자가 읽을 수 없는 파일이 있으면 실패다" co-closed "파일을 묶지 못했다"
  ct_lost "이름에 제어 문자가 있으면 실패다" co-control "파일 이름에 제어 문자가 있다"
  ct_lost "모으는 시간이 모자라면 실패다" co-slow "시간 안에 모으지 못했다"
  C="$work/w/ct/co-exit"
  chk "컨테이너 — 0 이 아닌 종료 코드면 모으지 않는다" \
    eq "$(rget exit) $(rget collect) $(ls "$C/outbox" | grep -c collect) $(grep -c ' ls-files ' "$C/calls")" "3  0 0"
}

# --- run the groups -----------------------------------------------------------------------------

all_groups="container settings request record lock fleet_auth fleet_conf launch signal send result ends deadline sweep"
groups=${CC_SPOT_EXEC_GROUPS:-$all_groups}
par=5

for g in $groups; do
  while [[ "$(jobs -pr | wc -l)" -ge "$par" ]]; do sleep 0.1; done
  (
    trap - EXIT
    g_pids=()
    "g_$g"
    for p in ${g_pids[@]+"${g_pids[@]}"}; do kill "$p" 2>/dev/null; done
    : > "$work/done.$g"
  ) > "$work/out.$g" 2>&1 &
  top_pids+=("$!")
done
wait

passed=0
failures=0
for g in $groups; do
  cat "$work/out.$g"
  passed=$((passed + $(grep -c '^PASS: ' "$work/out.$g")))
  failures=$((failures + $(grep -c '^FAIL: ' "$work/out.$g")))
  if [[ ! -e "$work/done.$g" ]]; then
    echo "FAIL: 무리 $g 가 끝까지 돌지 않았다"
    failures=$((failures + 1))
  fi
done

# Every external call whose failure has an agreed next step keeps a scenario.
if [[ "$groups" == "$all_groups" ]]; then
  while IFS= read -r row; do
    if grep -qF "PASS: [행 $row]" "$work"/out.*; then
      passed=$((passed + 1))
      echo "PASS: 외부 호출의 실패마다 시나리오가 있다 — $row"
    else
      failures=$((failures + 1))
      echo "FAIL: 통과한 시나리오가 없는 외부 호출의 실패 — $row"
    fi
  done <<'EOF'
run 3 기록 읽기와 잠금
run 3 줄 덧붙이기
run 4 서브모듈과 LFS
run 4 팩 실패
run 4 팩 신호
run 5 describe-instances
run 5 terminate-instances
run 6 거부
run 6 종료 코드 253
run 6 응답 없음
run 6 호출 중 신호
run 6 둘째 인스턴스
run 7 종류와 가용 영역
run 7 가격
run 7 실행중 줄
run 8 거부
run 8 응답 없음
run 9 목록 읽기
run 9 조각 받기
run 9 abort 받기
run 9 인스턴스 상태
run 10 결과 받기
run 11 종료 요청
run 12 마지막 줄
에이전트 1 받기
에이전트 2 도구 확인
에이전트 5·8 복제와 fetch
에이전트 10 조각 올리기
에이전트 12·13 올리기
에이전트 abort 올리기
EOF
fi

echo "test-spot-exec: $passed passed, $failures failed"
[[ "$failures" -eq 0 ]]
