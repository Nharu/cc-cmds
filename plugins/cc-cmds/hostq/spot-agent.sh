#!/usr/bin/env bash
# Spot agent: runs one request on the rented instance and sends the result back.
# spot-exec.sh uploads it; the boot script of the launch template runs it as
# root on Ubuntu 24.04 with
#   SPOT_BUCKET    the transfer bucket
#   SPOT_PREFIX    <role id>:<instance id>, this instance's own prefix
#   SPOT_REGION    the bucket's region
#   SPOT_DEADLINE  epoch seconds at which the instance powers off
# and powers the instance off when it ends.
#
# It reads inbox/<prefix>/{request,agent.conf,objects.pack} and writes, under
# outbox/<prefix>/:
#   out.<12-digit offset>   pieces of the output while the commands run
#   artifact/<path>, output, collect.tar.gz when the request asks for the files
#                           the test command made and it ended with 0, and
#                           `result` last, when the test command ended
#   abort                   last, when there is no result: v=1,
#                           사유=도구없음|시간초과, end=v1
# Exit 0 when `result` or `abort` went up, else not 0.
#
# The test command and everything that touches the clone runs as the user
# cc-spot with an emptied environment: no role credentials, and a firewall rule
# that refuses its connections to the instance metadata address. root never runs
# git in a repository cc-spot owns nor a file below /srv/cc-spot, and reads
# below it only after all processes of cc-spot are gone.
#
# The commands write to a FIFO that a root process copies into the output file.
# A command that opens /dev/stderr opens its own output again and truncates it
# when that is a file; a FIFO loses nothing.
#
# Test stand-ins: HOSTQ_TEST_SPOT_KILL_SECS (30), the seconds between TERM and
# KILL when a time limit is reached, and HOSTQ_TEST_SPOT_COLLECT_MAX
# (524288000), the largest collect.tar.gz in bytes.

umask 077

SA_RUN=/run/spot
chmod 700 "$SA_RUN" && cd "$SA_RUN" || exit 1

SA_HOME=/srv/cc-spot
SA_USER=cc-spot
SA_WORK=$SA_HOME/work
SA_ORIGIN=$SA_HOME/origin.git
SA_ENV=("HOME=$SA_HOME" "USER=$SA_USER" "LOGNAME=$SA_USER"
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8)
SA_KILL=${HOSTQ_TEST_SPOT_KILL_SECS:-30}
SA_COLLECT_MAX=${HOSTQ_TEST_SPOT_COLLECT_MAX:-524288000}
# What is left before the power goes off, for sending the result.
SA_MARGIN=240
# Seconds for the FIFO to open, and for its reader to end once it is closed.
SA_FIFO_WAIT=10
SA_PUSHER="" SA_READER="" SA_HOLDER=""

sa_msg() { printf 'spot-agent: %s\n' "$*" >&2; }

for nm in SPOT_BUCKET SPOT_PREFIX SPOT_REGION SPOT_DEADLINE; do
  if [ -z "${!nm:-}" ]; then sa_msg "환경 변수 $nm 이 없다"; exit 1; fi
done

# --- transfer --------------------------------------------------------------------

sa_aws() {
  aws "$@" --region "$SPOT_REGION" --cli-connect-timeout 10 --cli-read-timeout 60
}

sa_get() {
  sa_aws s3 cp "s3://$SPOT_BUCKET/inbox/$SPOT_PREFIX/$1" "$SA_RUN/$1" --only-show-errors
}

# Uploads file $1 as outbox object $2, up to three times.
sa_put() {
  local n
  for n in 1 2 3; do
    if sa_aws s3 cp "$1" "s3://$SPOT_BUCKET/outbox/$SPOT_PREFIX/$2" --only-show-errors; then return 0; fi
    sa_msg "올리기 실패($n) — $2"
    [ "$n" = 3 ] || sleep 2
  done
  return 1
}

# Uploads what the output grew by since the last piece. The offset moves only
# when the upload succeeded, so a failed piece is sent again, grown, next time.
sa_piece() {
  local off size
  [ -f output ] || return 0
  off=$(cat pushed 2>/dev/null) || off=0
  size=$(stat -c %s output)
  [ "$size" -gt "$off" ] || return 0
  tail -c "+$((off + 1))" output | head -c "$((size - off))" > piece
  timeout 60 aws s3 cp piece "s3://$SPOT_BUCKET/outbox/$SPOT_PREFIX/$(printf 'out.%012d' "$off")" \
    --only-show-errors --region "$SPOT_REGION" --cli-connect-timeout 10 --cli-read-timeout 60 || return 1
  printf '%s\n' "$size" > pushed
}

# Sends pieces until told to stop by TERM; an upload under way is finished, so
# the offset is always known afterwards.
sa_pusher() {
  local stop=0 nap
  trap 'stop=1' TERM
  while [ "$stop" = 0 ]; do
    sleep "$SA_CHUNK" &
    nap=$!
    wait "$nap"
    kill "$nap" 2>/dev/null
    sa_piece || sa_msg "출력 조각을 올리지 못했다. 다음 주기에 다시 올린다"
  done
}

# Opens the FIFO into the output file and starts sending pieces. 1 when it could
# not be opened; sa_close then ends what was started.
sa_push_start() {
  local t
  [ -z "$SA_PUSHER" ] || return 0
  : > output || return 1
  # cc-spot cannot reach this path, but a command that opens /dev/stderr opens
  # the FIFO again through its descriptor and needs the right to write to it.
  mkfifo -m 622 output.fifo || return 1
  cat output.fifo >> output &
  SA_READER=$!
  # Keeps the reader going between the commands. A process of its own, because
  # every child of this shell would inherit a descriptor held here.
  (
    exec > output.fifo || exit 1
    : > fifo.open || exit 1
    exec sleep infinity
  ) &
  SA_HOLDER=$!
  t=$(date +%s)
  until [ -e fifo.open ]; do
    kill -0 "$SA_READER" 2>/dev/null && kill -0 "$SA_HOLDER" 2>/dev/null \
      && [ $(($(date +%s) - t)) -lt "$SA_FIFO_WAIT" ] || return 1
    sleep 0.1
  done
  sa_pusher &
  SA_PUSHER=$!
}

# Ends the processes of cc-spot and closes the FIFO, so that the output file
# holds everything they wrote. 1 when a process stayed or the reader failed.
# Does nothing when the FIFO is not open.
sa_close() {
  local rc=0 t
  [ -n "$SA_READER" ] || return 0
  sa_reap || rc=1
  if [ -n "$SA_HOLDER" ]; then
    kill "$SA_HOLDER" 2>/dev/null
    wait "$SA_HOLDER" 2>/dev/null
    SA_HOLDER=""
  fi
  t=$(date +%s)
  while kill -0 "$SA_READER" 2>/dev/null; do
    if [ $(($(date +%s) - t)) -ge "$SA_FIFO_WAIT" ]; then
      sa_msg "출력의 쓰기 쪽이 닫히지 않아 받기를 끊는다"
      kill -KILL "$SA_READER" 2>/dev/null
      wait "$SA_READER" 2>/dev/null
      SA_READER=""
      return "$rc"
    fi
    sleep 0.1
  done
  wait "$SA_READER" 2>/dev/null || rc=1
  SA_READER=""
  return "$rc"
}

# Stops the pusher and sends the rest of the output.
sa_push_end() {
  local n
  [ -n "$SA_PUSHER" ] || return 0
  kill "$SA_PUSHER" 2>/dev/null
  wait "$SA_PUSHER" 2>/dev/null
  SA_PUSHER=""
  for n in 1 2 3; do
    if sa_piece; then return 0; fi
    [ "$n" = 3 ] || sleep 2
  done
  return 1
}

# Ends without a result, for reason $1.
sa_abort() {
  sa_msg "테스트 결과 없이 끝낸다 — $1${2:+ ($2)}"
  sa_close || sa_msg "출력을 끝까지 받지 못했다"
  sa_push_end || sa_msg "남은 출력을 올리지 못했다"
  printf 'v=1\n사유=%s\nend=v1\n' "$1" > abort
  sa_put abort abort || exit 1
  exit 0
}

# --- the test user -----------------------------------------------------------------

# Runs argv as cc-spot in directory $1 with the fixed environment.
sa_as_user() { sa_as_user_fed "$@" < /dev/null; }

# The same with the caller's standard input.
sa_as_user_fed() {
  local dir=$1
  shift
  (
    umask 022
    cd "$dir" || exit 1
    exec runuser -u "$SA_USER" -- env -i "${SA_ENV[@]}" "$@"
  )
}

# Ends every process of cc-spot.
sa_reap() {
  local n=0
  while pkill -KILL -u "$SA_USER"; do
    n=$((n + 1))
    if [ "$n" -ge 50 ]; then sa_msg "$SA_USER 의 프로세스가 남아 있다"; return 1; fi
    sleep 0.2
  done
  return 0
}

# Ends the command whose session leader is $1. TERM goes to the processes of
# cc-spot only: the leader is root's runuser, which on TERM kills its child two
# seconds later, whatever time that still needs. KILL goes to the leader by
# itself too: without a reader it hangs opening the FIFO, before it has a session.
sa_cut() {
  local n
  pkill -TERM -u "$SA_USER"
  n=$(date +%s)
  while pkill -0 -u "$SA_USER" && [ $(($(date +%s) - n)) -lt "$SA_KILL" ]; do sleep 0.2; done
  kill -KILL -- "-$1" "$1" 2>/dev/null
  sa_reap
  wait "$1" 2>/dev/null
}

# Runs argv as cc-spot in the clone, in a session of its own, with the fixed
# environment and then the request's variables; its output goes to the FIFO.
# SA_RC is its exit status. 1 when it was ended at the limit of $1 seconds, 2
# when the reader of the FIFO died, which it never does while the FIFO is open.
sa_run_limited() {
  local limit=$1 pid start
  shift
  start=$(date +%s)
  (
    umask 022
    cd "$SA_WORK" || exit 126
    exec setsid runuser -u "$SA_USER" -- env -i "${SA_ENV[@]}" ${R_ENV[@]+"${R_ENV[@]}"} "$@"
  ) < /dev/null > output.fifo 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ $(($(date +%s) - start)) -ge "$limit" ]; then
      sa_msg "제한 시간 ${limit}초를 넘겨 끝낸다"
      sa_cut "$pid"
      return 1
    fi
    if ! kill -0 "$SA_READER" 2>/dev/null; then
      sa_cut "$pid"
      return 2
    fi
    sleep 0.5
  done
  wait "$pid"
  SA_RC=$?
  kill -0 "$SA_READER" 2>/dev/null || return 2
}

# Gives up when sa_run_limited returned $1 other than 0 for the command named $2.
sa_ran() {
  case "$1" in
    0) ;;
    1) sa_abort 시간초과 "$2" ;;
    *) sa_abort 도구없음 "$2 — 출력을 받는 프로세스가 죽었다" ;;
  esac
}

# --- 1. inputs ---------------------------------------------------------------------

for nm in request agent.conf objects.pack; do
  sa_get "$nm" || sa_abort 도구없음 "$nm 을 받지 못했다"
done
SA_REQ_SHA=$(sha256sum request | cut -d ' ' -f 1)

# Undoes the %XX quoting of $1 into SA_DEC.
sa_dec() {
  local s=$1 c hex
  SA_DEC=""
  while [[ "$s" == *%* ]]; do
    SA_DEC+=${s%%\%*}
    s=${s#*%}
    hex=${s:0:2}
    [[ "$hex" =~ ^[0-9A-Fa-f]{2}$ ]] || return 1
    printf -v c '%b' "\\x$hex"
    SA_DEC+=$c
    s=${s:2}
  done
  SA_DEC+=$s
}

sa_read_request() {
  local line key val last=""
  R_ID="" R_COMMIT="" R_BASE=없음 R_BRANCH=없음 R_IMAGE="" R_PREPARE=없음
  R_ENV=() R_ARGS=() R_ARTIFACTS=() R_KIND="" R_COLLECT=()
  while IFS= read -r line || [ -n "$line" ]; do
    last=$line
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      id) R_ID=$val ;;
      commit) R_COMMIT=$val ;;
      base) R_BASE=$val ;;
      base_branch) R_BRANCH=$val ;;
      image) R_IMAGE=$val ;;
      prepare) R_PREPARE=$val ;;
      env)
        [[ "$val" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || return 1
        # These describe the sender's own user and paths, which do not exist here.
        case "${val%%=*}" in
          HOME|USER|LOGNAME|SHELL|PATH|PWD|TMPDIR) sa_msg "요청의 환경 변수 ${val%%=*} 은 넘기지 않는다" ;;
          *) R_ENV+=("$val") ;;
        esac
        ;;
      arg) sa_dec "$val" || return 1; R_ARGS+=("$SA_DEC") ;;
      artifact) R_ARTIFACTS+=("$val") ;;
      collect_kind) R_KIND=$val ;;
      collect) R_COLLECT+=("$val") ;;
    esac
  done < request
  [ "$last" = end=v1 ] && [ -n "$R_ID" ] && [ -n "$R_IMAGE" ] && [ "${#R_ARGS[@]}" -gt 0 ] || return 1
  [[ "$R_COMMIT" =~ ^[0-9a-f]{40}$ ]] || return 1
  if [ "$R_BASE" = 없음 ]; then [ "$R_BRANCH" = 없음 ]; else [[ "$R_BASE" =~ ^[0-9a-f]{40}$ ]] && [ "$R_BRANCH" != 없음 ]; fi
}

sa_read_conf() {
  local line last=""
  SA_LIMIT="" SA_CHUNK=""
  while IFS= read -r line || [ -n "$line" ]; do
    last=$line
    case "$line" in
      limit_secs=*) SA_LIMIT=${line#*=} ;;
      chunk_secs=*) SA_CHUNK=${line#*=} ;;
    esac
  done < agent.conf
  [ "$last" = end=v1 ] && [[ "$SA_LIMIT" =~ ^[0-9]+$ ]] && [[ "$SA_CHUNK" =~ ^[0-9]+(\.[0-9]+)?$ ]]
}

sa_read_request || sa_abort 도구없음 "요청을 읽을 수 없다"
sa_read_conf || sa_abort 도구없음 "agent.conf 를 읽을 수 없다"

# --- 2. tools ----------------------------------------------------------------------

timeout 60 spot-verify-tools > tools.out 2>&1 || { cat tools.out >&2; sa_abort 도구없음 "spot-verify-tools 가 실패했다"; }
# The image's own check does not look at these.
for nm in iptables ip6tables curl useradd runuser setsid pkill; do
  command -v "$nm" > /dev/null 2>&1 || sa_abort 도구없음 "$nm 이 없다"
done

# --- 3. the test user, kept away from the metadata address -----------------------------

groupadd -f docker || sa_abort 도구없음 "docker 그룹을 만들지 못했다"
useradd -M -d "$SA_HOME" -s /bin/bash -G docker "$SA_USER" || sa_abort 도구없음 "$SA_USER 를 만들지 못했다"
SA_UID=$(id -u "$SA_USER") || sa_abort 도구없음 "$SA_USER 의 uid 를 읽지 못했다"

# $1 is the command, $2 the metadata address, $3 -I or -C.
sa_rule() {
  "$1" -w 10 "$3" OUTPUT -d "$2" -m owner --uid-owner "$SA_UID" -j REJECT
}

# The packets the IPv4 rule has refused so far.
sa_refused() {
  iptables -w 10 -L OUTPUT -v -n -x | awk '$3 == "REJECT" && $9 == "169.254.169.254" { n += $1 } END { print n + 0 }'
}

sa_rule iptables 169.254.169.254 -I && sa_rule ip6tables fd00:ec2::254 -I \
  && sa_rule iptables 169.254.169.254 -C && sa_rule ip6tables fd00:ec2::254 -C \
  || sa_abort 도구없음 "메타데이터 차단 규칙을 걸지 못했다"
before=$(sa_refused)
sa_as_user / /usr/bin/curl -s -m 5 -o /dev/null -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
  http://169.254.169.254/latest/api/token
rc=$?
after=$(sa_refused)
if [ "$rc" != 7 ] || [ "$after" -le "$before" ]; then
  sa_abort 도구없음 "$SA_USER 의 메타데이터 요청이 규칙으로 거절되지 않았다(curl $rc, 패킷 $before -> $after)"
fi

# --- 4. the image id ------------------------------------------------------------------

token=$(curl -sf --retry 5 --retry-connrefused -m 10 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
  http://169.254.169.254/latest/api/token) || sa_abort 도구없음 "메타데이터 토큰을 받지 못했다"
SA_AMI=$(curl -sf --retry 5 --retry-connrefused -m 10 -H "X-aws-ec2-metadata-token: $token" \
  http://169.254.169.254/latest/meta-data/ami-id) || sa_abort 도구없음 "이미지 id 를 읽지 못했다"
unset token
[[ "$SA_AMI" =~ ^ami-[0-9a-f]+$ ]] || sa_abort 도구없음 "이미지 id 의 꼴이 틀렸다"

# --- 5. the bare repository and the clean clone ------------------------------------------

# root builds the bare repository while it still owns it.
sa_origin() {
  local head=cc-spot-commit zero=0000000000000000000000000000000000000000
  [ "$R_BASE" = 없음 ] || head=$R_BRANCH
  install -d -o "$SA_USER" -g "$SA_USER" -m 700 "$SA_HOME" || return 1
  git init -q --bare --initial-branch="$head" "$SA_ORIGIN" || return 1
  git --git-dir="$SA_ORIGIN" index-pack --stdin < objects.pack > /dev/null || return 1
  # Each branch must be new: a base branch of the other's name is an error.
  if [ "$R_BASE" != 없음 ]; then
    git --git-dir="$SA_ORIGIN" update-ref "refs/heads/$R_BRANCH" "$R_BASE" "$zero" || return 1
  fi
  git --git-dir="$SA_ORIGIN" update-ref refs/heads/cc-spot-commit "$R_COMMIT" "$zero" || return 1
  chown -R "$SA_USER:$SA_USER" "$SA_ORIGIN"
}

sa_origin || sa_abort 도구없음 "받은 팩으로 레포를 세우지 못했다"
sa_as_user "$SA_HOME" git clone -q --no-checkout "$SA_ORIGIN" "$SA_WORK" \
  && sa_as_user "$SA_WORK" git checkout -q --detach "$R_COMMIT" \
  && SA_TREE=$(sa_as_user "$SA_WORK" git rev-parse 'HEAD^{tree}') \
  || sa_abort 도구없음 "복제본을 만들지 못했다"

# --- 6 and 7. the prepare command --------------------------------------------------------

if [ "$R_PREPARE" != 없음 ]; then
  # It may run only as long as the test command still gets its whole limit.
  limit=$((SPOT_DEADLINE - $(date +%s) - SA_MARGIN - SA_LIMIT))
  [ "$limit" -gt 0 ] || sa_abort 시간초과 "준비 명령에 쓸 시간이 없다"
  sa_push_start || sa_abort 도구없음 "출력을 받을 FIFO 를 열지 못했다"
  sa_run_limited "$limit" bash -c "$R_PREPARE"
  sa_ran "$?" "준비 명령"
  [ "$SA_RC" = 0 ] || sa_abort 도구없음 "준비 명령이 $SA_RC 로 끝났다"
fi

# --- 8. the base branch -------------------------------------------------------------------

if [ "$R_BASE" != 없음 ]; then
  sa_as_user "$SA_WORK" git fetch -q origin "$R_BRANCH" || sa_abort 도구없음 "베이스 브랜치를 fetch 하지 못했다"
fi

# --- 9 to 11. the test command ---------------------------------------------------------------

limit=$((SPOT_DEADLINE - $(date +%s) - SA_MARGIN))
[ "$limit" -le "$SA_LIMIT" ] || limit=$SA_LIMIT
[ "$limit" -gt 0 ] || sa_abort 시간초과 "테스트 명령에 쓸 시간이 없다"
sa_push_start || sa_abort 도구없음 "출력을 받을 FIFO 를 열지 못했다"
# What the test command makes is newer than this file.
[ "${#R_COLLECT[@]}" = 0 ] || : > collect.mark || sa_abort 도구없음 "시각 표지를 만들지 못했다"
started=$(date +%s)
sa_run_limited "$limit" "${R_ARGS[@]}"
sa_ran "$?" "테스트 명령"
ended=$(date +%s)
sa_close || sa_abort 도구없음 "남은 프로세스를 끝내지 못했거나 출력을 끝까지 받지 못했다"

# --- the files the test command made --------------------------------------------------------------

# Path components whose files are not worth bringing back.
SA_SKIP='(^|/)([.][gG][iI][tT]|node_modules|[.]gradle|[.]cxx|[.]cache|[.]turbo|__pycache__|[.]venv|venv|coverage|[.]next/cache)(/|$)'

# Runs argv as cc-spot in the clone with the caller's standard input. 124 or 137
# when it was ended for the time the result needs.
sa_timed() {
  local left=$((SPOT_DEADLINE - $(date +%s) - SA_MARGIN))
  [ "$left" -gt 0 ] || return 124
  sa_as_user_fed "$SA_WORK" timeout -k 5 "$left" "$@"
}

# SA_WHY: why the files cannot be sent, $2 unless status $1 says the time ran out.
sa_why() {
  case "$1" in 124|137) SA_WHY="시간 안에 모으지 못했다" ;; *) SA_WHY=$2 ;; esac
}

# Prints the first entry of the NUL-ended list $1 in printable ASCII.
sa_first() { head -z -n 1 "$1" | tr -d '\0' | LC_ALL=C tr -c '\040-\176' '?'; }

# Each of these two writes `<type letter> <path>`, ended by NUL, of what is to be
# sent into collect.typed; 1 with SA_WHY when it cannot.

# The files git does not track that are newer than the mark.
sa_pick_new() {
  sa_timed git ls-files -o -z < /dev/null > collect.all || { sa_why "$?" "추적하지 않는 파일의 목록을 만들지 못했다"; return 1; }
  LC_ALL=C grep -zavE "$SA_SKIP" collect.all > collect.kept
  if [ "$R_KIND" = gradle-debug ]; then
    mv collect.kept collect.all
    LC_ALL=C grep -zaE '(^|/)build/outputs/' collect.all > collect.kept
  fi
  sa_timed find -files0-from - -maxdepth 0 -newermt "@$(stat -c %.9Y collect.mark)" -printf '%y %p\0' \
    < collect.kept > collect.typed || { sa_why "$?" "만든 파일을 고르지 못했다"; return 1; }
}

# Everything below the paths the request names.
sa_pick_paths() {
  local p rest comp at
  : > collect.all
  for p in "${R_COLLECT[@]}"; do
    case "/$p/" in //*|*/../*|*/.[gG][iI][tT]/*) SA_WHY="회수할 경로를 쓸 수 없다 — $p"; return 1 ;; esac
    rest=$p
    at=.
    while [ -n "$rest" ]; do
      comp=${rest%%/*}
      if [ "$comp" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
      case "$comp" in ''|.) continue ;; esac
      at="$at/$comp"
      if [ -L "$SA_WORK/$at" ]; then SA_WHY="회수할 경로에 심볼릭 링크가 있다 — $p"; return 1; fi
    done
    if [ ! -e "$SA_WORK/$at" ]; then SA_WHY="회수할 경로가 없다 — $p"; return 1; fi
    sa_timed find "$at" -iname .git -prune -o -printf '%y %p\0' < /dev/null >> collect.all \
      || { sa_why "$?" "회수할 경로를 읽지 못했다 — $p"; return 1; }
  done
  LC_ALL=C sed -z 's,^\(.\) \./,\1 ,' collect.all > collect.typed
}

# Packs the files the request asks for into SA_TAR. SA_COLLECT is the value of
# the result's `collect` line; 1 with SA_WHY when they cannot be sent.
sa_pack() {
  local n size
  local -a st
  if [ "${R_COLLECT[0]}" = '*' ]; then sa_pick_new || return 1; else sa_pick_paths || return 1; fi
  if [ "$(tr -d '\0' < collect.typed | wc -c)" != "$(LC_ALL=C tr -d '\0-\037\177' < collect.typed | wc -c)" ]; then
    SA_WHY="파일 이름에 제어 문자가 있다"
    return 1
  fi
  LC_ALL=C grep -za '^l ' collect.typed > collect.links
  if [ -s collect.links ]; then SA_WHY="심볼릭 링크가 있다 — $(sa_first collect.links | cut -c 3-)"; return 1; fi
  LC_ALL=C grep -za '^f ' collect.typed | LC_ALL=C sed -z 's/^f //' | LC_ALL=C sort -zu > collect.files
  n=$(tr -cd '\0' < collect.files | wc -c)
  if [ "$R_KIND" = gradle-debug ] && [ "$n" = 0 ]; then SA_WHY="build/outputs 아래에 새로 만든 파일이 없다"; return 1; fi
  if [ "$R_KIND" = build ]; then
    # shellcheck disable=SC2016
    sa_timed xargs -0 -r perl -e 'for (@ARGV) {
      open my $f, "<:raw", $_ or exit 1;
      defined read $f, my $b, 4 or exit 1;
      if ($b eq "\x7fELF") { print "$_\0"; exit 0 }
    }' -- < collect.files > collect.elf || { sa_why "$?" "읽을 수 없는 파일이 있다"; return 1; }
    if [ -s collect.elf ]; then SA_WHY="맥에서 쓸 수 없는 ELF 파일이 있다 — $(sa_first collect.elf)"; return 1; fi
  fi
  # On the disk: /run is a small tmpfs.
  SA_TAR=$(mktemp /var/tmp/spot-collect.XXXXXX) || { SA_WHY="묶음 파일을 만들지 못했다"; return 1; }
  sa_timed tar --create --gzip --null --no-recursion --hard-dereference --owner=0 --group=0 --numeric-owner \
    --files-from=- < collect.files | head -c "$((SA_COLLECT_MAX + 1))" > "$SA_TAR"
  st=("${PIPESTATUS[@]}")
  size=$(stat -c %s "$SA_TAR")
  if [ "$size" -gt "$SA_COLLECT_MAX" ]; then SA_WHY="압축한 크기가 ${SA_COLLECT_MAX}바이트를 넘는다"; return 1; fi
  if [ "${st[0]}" != 0 ] || [ "${st[1]}" != 0 ]; then sa_why "${st[0]}" "파일을 묶지 못했다"; return 1; fi
  SA_COLLECT="ok $(sha256sum "$SA_TAR" | cut -d ' ' -f 1) $size $n"
}

SA_COLLECT=""
if [ "${#R_COLLECT[@]}" -gt 0 ] && [ "$SA_RC" = 0 ]; then
  if ! sa_pack; then
    sa_msg "결과를 모으지 못했다 — $SA_WHY"
    SA_COLLECT="fail $SA_WHY"
  fi
  sa_reap || sa_abort 도구없음 "결과를 모은 뒤 남은 프로세스를 끝내지 못했다"
fi

# --- 12 and 13. files and the result ------------------------------------------------------------

# 0 when path $2 under directory $1 is a regular file reached through no
# symbolic link. Empty and `.` components are passed over, as the front end does.
sa_plain_under() {
  local p=$1 rest=$2 comp
  case "$rest" in ''|/*|*/) return 1 ;; esac
  case "/$rest/" in */../*) return 1 ;; esac
  [ -d "$p" ] && [ ! -L "$p" ] || return 1
  while [ -n "$rest" ]; do
    comp=${rest%%/*}
    if [ "$comp" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
    [ -n "$comp" ] || continue
    p="$p/$comp"
    [ ! -L "$p" ] || return 1
  done
  [ -f "$p" ]
}

sa_push_end || sa_msg "남은 출력 조각을 올리지 못했다. output 으로 보낸다"
sa_put output output || exit 1
{
  printf 'v=1\nid=%s\nrequest_sha256=%s\ncommit=%s\ntree=%s\n' "$R_ID" "$SA_REQ_SHA" "$R_COMMIT" "$SA_TREE"
  printf 'image=%s %s\nmachine=%s\n' "$R_IMAGE" "$SA_AMI" "$(uname -sm)"
  sed -n 's/^ok \([^:=]*\): \(..*\)$/tools=\1=\2/p' tools.out
  printf 'started=%s\nended=%s\nexit=%s\noutput_sha256=%s\n' "$started" "$ended" "$SA_RC" \
    "$(sha256sum output | cut -d ' ' -f 1)"
} > result
for p in ${R_ARTIFACTS[@]+"${R_ARTIFACTS[@]}"}; do
  if ! sa_plain_under "$SA_WORK" "$p"; then sa_msg "가져올 파일이 없거나 일반 파일이 아니다 — $p"; continue; fi
  sa_put "$SA_WORK/$p" "artifact/$p" || exit 1
  printf 'artifact=%s %s\n' "$p" "$(sha256sum "$SA_WORK/$p" | cut -d ' ' -f 1)" >> result
done
case "$SA_COLLECT" in ok\ *) sa_put "$SA_TAR" collect.tar.gz || exit 1 ;; esac
[ -z "$SA_COLLECT" ] || printf 'collect=%s\n' "$SA_COLLECT" >> result
printf 'end=v1\n' >> result
sa_put result result || exit 1
sa_msg "결과를 올렸다 — exit $SA_RC"
exit 0
