#!/usr/bin/env bash
# Spot executor: rents one EC2 spot instance per request, sends the commits to
# it, streams its output back, collects the result and ends the instance.
# spot.sh beside this file is its only caller.
#
#   spot-exec.sh ready
#       Exit 0 and no output when a request can be sent now; exit 1 and one
#       reason word on standard output when not. Looks at this Mac only and
#       never calls AWS.
#   spot-exec.sh run --request <dir> --result <dir> --verdict <file>
#       Reads <dir>/request, runs it on an instance and writes result/result,
#       result/output, result/artifact/<path> and, when the instance sent the
#       files a build made, result/collect.tar.gz. Standard output is the remote
#       output, printed as it arrives. The verdict file (seven lines, the form
#       spot.sh documents) is written last, after the instance was asked to
#       terminate. Exit status: the remote exit status for 돌았음, 75 for
#       안돌았음, 128+n after signal n. A usage error exits 2 and writes no
#       verdict file.
#
# Host settings: ${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/spot-host.conf, a
# regular file (a link is followed) of mode exactly 600 owned by the caller,
# read line by line and never sourced. Without it nothing calls AWS.
#
# State, under ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/spot/:
#   usage/<UTC YYYYMM>.tsv   one line per state of a run, eleven tab-separated
#       columns, the last line of a run id counting:
#         v1, run id, repo, instance id|-, type, start, end|-, USD per hour,
#         reserved USD, settled USD|-, state
#       (예약 실행중 완료 중단 시간초과 기동실패 유실). Times are epoch
#       seconds. All lines of a run go to the file of the month it was reserved
#       in. A file with a line not of this form is not read past: no request is
#       sent until a person has fixed that line.
#   usage/.lock/             the lock under which lines are checked and added
#   exec/<run id>/           this executor's own files: owner, month,
#       objects.pack (removed once uploaded), agent.conf, fleet (the launch
#       response), printed. Removed 30 days later.
#
# Instance side: the boot script of the launch template waits for
# inbox/<role id>:<instance id>/request, so `request` goes up last; then it runs
# spot-agent.sh from the same prefix as root. The agent answers under outbox/
# with out.<offset> pieces while it runs, and at the end `output`,
# artifact/<path>, collect.tar.gz and then `result`, or `abort`.
#
# Test stand-ins: HOSTQ_TEST_SPOT_POLL (15), HOSTQ_TEST_SPOT_LOCK_SECS (30),
# HOSTQ_TEST_SPOT_RETRY_SECS (5), and HOSTQ_TEST_SPOT_NOW, a file whose integer
# is the current time at every reading.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`.

umask 077

SX_SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
SX_CONF=${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/spot-host.conf
SX_STATE=${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/spot
SX_USAGE=$SX_STATE/usage
SX_LOCK=$SX_USAGE/.lock
SX_RE_HEX32='^[0-9A-Fa-f]{32}$'
SX_RE_HEX40='^[0-9a-f]{40}$'
SX_RE_REPO='^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$'
SX_RE_NAME='^[A-Za-z0-9._-]+$'
SX_RE_BRANCH='^[A-Za-z0-9._/-]+$'
SX_RE_USD='^[0-9]+(\.[0-9]{1,4})?$'
T=$'\t'
NL=$'\n'

SX_SIG=""
SX_BY_SIG=0
SX_LOCKED=0
SX_IID=""
SX_RESERVED=0
SX_DIR=""
SX_STARTED=-

sx_msg() { printf 'spot-exec: %s\n' "$*" >&2; }

sx_usage_error() {
  sx_msg "사용법 — spot-exec.sh ready | run --request <디렉터리> --result <디렉터리> --verdict <파일>"
  exit 2
}

# Writes $2 as it is to file $1 under a temporary name, then moves it in.
sx_put() {
  local tmp
  tmp=$(mktemp "${1%/*}/.spot-exec.XXXXXX" 2>/dev/null) || return 1
  if printf '%s' "$2" > "$tmp" && mv -f "$tmp" "$1"; then return 0; fi
  rm -f "$tmp"
  return 1
}

# The value of stand-in $1 when it is a number, else $2.
sx_num() {
  case "$1" in ''|*[!0-9.]*) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac
}
SX_POLL=$(sx_num "${HOSTQ_TEST_SPOT_POLL:-}" 15)
SX_RETRY=$(sx_num "${HOSTQ_TEST_SPOT_RETRY_SECS:-}" 5)
SX_LOCK_SECS=$(sx_num "${HOSTQ_TEST_SPOT_LOCK_SECS:-}" 30)
SX_LOCK_SECS=${SX_LOCK_SECS%%.*}
SX_LOCK_SECS=${SX_LOCK_SECS:-0}

sx_now() {
  local v=""
  if [ -n "${HOSTQ_TEST_SPOT_NOW:-}" ] && [ -f "$HOSTQ_TEST_SPOT_NOW" ]; then
    IFS= read -r v < "$HOSTQ_TEST_SPOT_NOW" || true
  fi
  case "$v" in ''|*[!0-9]*) date +%s ;; *) printf '%s\n' "$v" ;; esac
}

# Epoch seconds $1 as UTC `YYYYMM YYYY-MM-DDTHH:MM:SSZ`.
sx_utc() {
  LC_ALL=C awk -v t="$1" 'BEGIN {
    d = int(t / 86400); s = t - d * 86400
    z = d + 719468; era = int(z / 146097); doe = z - era * 146097
    yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365)
    doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100))
    mp = int((5 * doy + 2) / 153)
    dd = doy - int((153 * mp + 2) / 5) + 1
    m = mp < 10 ? mp + 3 : mp - 9
    y = yoe + era * 400 + (m <= 2)
    printf "%04d%02d %04d-%02d-%02dT%02d:%02d:%02dZ\n", y, m, y, m, dd, int(s / 3600), int(s % 3600 / 60), s % 60
  }'
}

# Waits $1 seconds; a signal ends the wait at once.
sx_nap() {
  local p
  sleep "$1" < /dev/null > /dev/null 2>&1 &
  p=$!
  [ -n "$SX_SIG" ] || wait "$p" 2>/dev/null
  kill "$p" 2>/dev/null
  wait "$p" 2>/dev/null
  return 0
}

sx_on_signal() {
  [ -n "$SX_SIG" ] || SX_SIG=$1
}

# Puts the output of command $2... into variable $1; 1 when there is none. A
# signal this process only notes would end the subshell of a plain $(...) and
# leave the value empty, so the subshell ignores it; one that comes before the
# subshell does so is answered by running the command again.
sx_val() {
  local sx_name=$1 sx_out="" sx_n
  shift
  for sx_n in 1 2 3; do
    if sx_out=$(trap '' INT TERM HUP; "$@") && [ -n "$sx_out" ]; then break; fi
    sx_out=""
  done
  printf -v "$sx_name" '%s' "$sx_out"
  [ -n "$sx_out" ]
}

# USD $1 with four decimals.
sx_usd4() {
  LC_ALL=C awk -v p="$1" 'BEGIN { printf "%.4f", p }'
}

# USD of $2 minutes at $1 per hour, rounded up to four decimals.
sx_cost_cap() {
  LC_ALL=C awk -v p="$1" -v m="$2" 'BEGIN {
    u = p * m / 60 * 10000; r = int(u); if (u - r > 0.000001) r++
    printf "%.4f", r / 10000
  }'
}

# Run id $1 in lower case.
sx_lower() {
  printf '%s' "$1" | LC_ALL=C tr A-F a-f
}

# --- this Mac ------------------------------------------------------------------

sx_tools_ok() {
  local t
  for t in aws git awk; do
    if ! command -v "$t" > /dev/null 2>&1; then sx_msg "이 기기에 도구가 없다 — $t"; return 1; fi
  done
  if ! command -v shasum > /dev/null 2>&1 && ! command -v sha256sum > /dev/null 2>&1 \
    && ! command -v openssl > /dev/null 2>&1; then
    sx_msg "이 기기에 sha256 도구가 없다"
    return 1
  fi
  return 0
}

# 0 when $2 is a value key $1 may hold.
sx_conf_value_ok() {
  local re
  case "$1" in
    v) [ "$2" = 1 ]; return ;;
    profile) case "$2" in ''|-*) return 1 ;; esac; return 0 ;;
    region) re='^[a-z0-9-]+$' ;;
    launch_template) re='^lt-[0-9a-f]+$' ;;
    subnets) re='^subnet-[0-9a-f]+(,subnet-[0-9a-f]+)*$' ;;
    instance_role_id) re='^[A-Za-z0-9]+$' ;;
    instance_types) re='^[a-z0-9-]+\.[a-z0-9-]+(,[a-z0-9-]+\.[a-z0-9-]+)*$' ;;
    bucket) re='^[a-z0-9][a-z0-9.-]*$' ;;
    run_tag) re='^[A-Za-z0-9_.:/+@-]+$' ;;
    max_running) re='^[1-9][0-9]{0,5}$' ;;
    max_minutes) [[ "$2" =~ ^[1-9][0-9]{0,5}$ ]] && [ "$2" -gt 10 ]; return ;;
    max_price_usd|launch_stop_usd) [[ "$2" =~ $SX_RE_USD ]] && [[ "$2" =~ [1-9] ]]; return ;;
    image.*) [[ "${1#image.}" =~ $SX_RE_NAME ]] || return 1; re='^ami-[0-9a-f]+$' ;;
    *) return 1 ;;
  esac
  [[ "$2" =~ $re ]]
}

# Reads the host settings into C_*; C_IMAGES holds ` <name>=<id> ` words.
sx_conf_load() {
  local line key val seen=" "
  C_IMAGES=" "
  if [ -z "$(find -L "$SX_CONF" -maxdepth 0 -type f -perm 600 2>/dev/null)" ] || [ ! -O "$SX_CONF" ] || [ ! -r "$SX_CONF" ]; then
    sx_msg "기기 설정 $SX_CONF 이 없거나 본인 소유의 mode 600 일반 파일이 아니다"
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; *=*) ;; *) continue ;; esac
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      v|profile|region|launch_template|subnets|instance_role_id|instance_types|bucket|run_tag|max_running|max_minutes|max_price_usd|launch_stop_usd|image.*) ;;
      *) continue ;;
    esac
    case "$seen" in
      *" $key "*) sx_msg "기기 설정에 키 $key 가 두 번 나온다"; return 1 ;;
    esac
    if ! sx_conf_value_ok "$key" "$val"; then
      sx_msg "기기 설정의 $key 값의 꼴이 틀렸다"
      continue
    fi
    seen="$seen$key "
    case "$key" in
      profile) C_PROFILE=$val ;;
      region) C_REGION=$val ;;
      launch_template) C_TEMPLATE=$val ;;
      subnets) C_SUBNETS=$val ;;
      instance_role_id) C_ROLE=$val ;;
      instance_types) C_TYPES=$val ;;
      bucket) C_BUCKET=$val ;;
      run_tag) C_TAG=$val ;;
      max_running) C_RUNNING=$val ;;
      max_minutes) C_MINUTES=$val ;;
      max_price_usd) C_PRICE=$val ;;
      launch_stop_usd) C_STOP=$val ;;
      image.*) C_IMAGES="$C_IMAGES${key#image.}=$val " ;;
    esac
  done < "$SX_CONF"
  for key in v profile region launch_template subnets instance_role_id instance_types bucket run_tag \
    max_running max_minutes max_price_usd launch_stop_usd; do
    case "$seen" in *" $key "*) ;; *) sx_msg "기기 설정에 쓸 수 있는 $key 가 없다"; return 1 ;; esac
  done
  if [ "$C_IMAGES" = " " ]; then sx_msg "기기 설정에 쓸 수 있는 image.<이름> 이 없다"; return 1; fi
  # The most a run can cost, rounded up to four decimals, and the hourly cap in
  # the form the usage lines use.
  sx_val C_RESERVE sx_cost_cap "$C_PRICE" "$C_MINUTES" && sx_val C_PRICE4 sx_usd4 "$C_PRICE"
}

# --- owners and the lock ---------------------------------------------------------

# The start time of pid $1 as one line, in the C locale; nothing when it is gone.
sx_fp() {
  local out
  out=$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null) || return 0
  # shellcheck disable=SC2086
  set -- $out
  printf '%s' "$*"
}

# 0 when the process with pid $1 and start time $2 (spaces as `_`) is gone.
# When ps gives no start time, the pid alone decides.
sx_holder_gone() {
  local cur
  cur=$(sx_fp "$1")
  if [ -n "$cur" ] && [ -n "$2" ]; then
    [ "${cur// /_}" != "$2" ]
  else
    ! kill -0 "$1" 2>/dev/null
  fi
}

# 0 when the executor of state directory $1 is alive.
sx_owner_alive() {
  local pid="" fp=""
  [ -f "$1/owner" ] || return 1
  read -r pid fp < "$1/owner" 2>/dev/null || true
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  ! sx_holder_gone "$pid" "${fp// /_}"
}

# The lock is the directory usage/.lock, held by the process whose token, the
# empty directory `t.<pid>.<start time>`, is the only one in it — the same
# protocol as the lock of hostq.sh. A dead holder's lock is taken over by
# renaming its token to one's own; the rename fails when the token is gone, so
# a verdict that went stale meanwhile harms nobody.

# 0 when this process's token is the only one; else the token is withdrawn.
sx_lock_settle() {
  local f own="$SX_LOCK/$SX_TOKEN"
  for f in "$SX_LOCK"/t.*; do
    if [ "$f" != "$own" ]; then
      rmdir "$own" 2>/dev/null
      return 1
    fi
  done
  [ -d "$own" ] || return 1
  SX_LOCKED=1
  return 0
}

# Takes the lock; 1 when it could not within the limit. The limit is counted on
# the real clock: a stand-in clock may stand still.
sx_lock() {
  local start f id seen miss=0 fp
  fp=$(sx_fp "$$")
  SX_TOKEN="t.$$.${fp// /_}"
  mkdir -p "$SX_USAGE" 2>/dev/null || { sx_msg "사용 기록 디렉터리를 만들 수 없다 — $SX_USAGE"; return 1; }
  start=$(date +%s)
  while :; do
    if mkdir "$SX_LOCK" 2>/dev/null; then
      miss=0
      if mkdir "$SX_LOCK/$SX_TOKEN" 2>/dev/null; then
        if sx_lock_settle; then return 0; fi
      else
        rmdir "$SX_LOCK" 2>/dev/null
      fi
    else
      seen=0
      for f in "$SX_LOCK"/t.*; do
        [ -d "$f" ] || continue
        seen=1
        id=${f##*/t.}
        if sx_holder_gone "${id%%.*}" "${id#*.}" && mv "$f" "$SX_LOCK/$SX_TOKEN" 2>/dev/null; then
          if sx_lock_settle; then return 0; fi
          break
        fi
      done
      if [ "$seen" = 1 ] || [ ! -d "$SX_LOCK" ]; then
        miss=0
      else
        # No token for 5 seconds: its maker died before placing one. rmdir
        # leaves a lock that has got a token meanwhile alone.
        miss=$((miss + 1))
        if [ "$miss" -ge 25 ]; then
          rmdir "$SX_LOCK" 2>/dev/null
          miss=0
        fi
      fi
    fi
    if [ $(($(date +%s) - start)) -ge "$SX_LOCK_SECS" ]; then
      sx_msg "사용 기록의 잠금을 ${SX_LOCK_SECS}초 안에 잡지 못했다"
      return 1
    fi
    sleep 0.2
  done
}

sx_unlock() {
  local g
  [ "$SX_LOCKED" = 1 ] || return 0
  SX_LOCKED=0
  [ -d "$SX_LOCK/$SX_TOKEN" ] || return 0
  g="$SX_USAGE/.gone.$$.$RANDOM"
  mv "$SX_LOCK" "$g" 2>/dev/null || return 0
  rm -rf "$g"
}

# --- the usage record --------------------------------------------------------------

# The last byte of file $1 with an x after it, which keeps a newline.
sx_last_byte() {
  tail -c 1 "$1" 2>/dev/null && printf x
}

# 0 when file $1 is empty, absent or ends with a newline.
sx_ends_clean() {
  local last
  [ -s "$1" ] || return 0
  sx_val last sx_last_byte "$1" && [ "$last" = "${NL}x" ]
}

# Checks usage file $1 (- for standard input) and prints `S<TAB><sum in 1/10000 USD>` and, for every
# run whose last state is open, `O<TAB><line>`. 1 when a line is malformed.
sx_usage_file() {
  LC_ALL=C awk -F '\t' '
    function money(s, i) {
      if (s !~ /^[0-9]+(\.[0-9]+)?$/) return 0
      i = index(s, ".")
      return i == 0 || length(s) - i <= 4
    }
    function why() {
      if ($1 != "v1") return "첫 컬럼이 v1 이 아니다"
      if (NF != 11) return "컬럼이 11개가 아니다"
      if (length($2) != 32 || $2 ~ /[^0-9a-f]/) return "실행 id 의 꼴이 틀렸다"
      if ($3 == "") return "레포가 비었다"
      if ($4 != "-" && $4 !~ /^i-[0-9a-f]+$/) return "인스턴스 id 의 꼴이 틀렸다"
      if ($5 == "") return "종류가 비었다"
      if ($6 !~ /^[0-9]+$/) return "기동시각의 꼴이 틀렸다"
      if ($7 != "-" && $7 !~ /^[0-9]+$/) return "종료시각의 꼴이 틀렸다"
      if (!money($8)) return "시간당USD 의 꼴이 틀렸다"
      if (!money($9)) return "예약USD 의 꼴이 틀렸다"
      if ($10 != "-" && !money($10)) return "확정USD 의 꼴이 틀렸다"
      if (!($11 in states)) return "모르는 상태다"
      return ""
    }
    BEGIN {
      n = split("예약 실행중 완료 중단 시간초과 기동실패 유실", a, " ")
      for (i = 1; i <= n; i++) states[a[i]] = 1
      n = 0
    }
    {
      w = why()
      if (w != "") {
        printf "spot-exec: 사용 기록을 읽을 수 없다 — %s:%d %s\n", FILENAME, FNR, w > "/dev/stderr"
        failed = 1
        exit 1
      }
      if (!($2 in last)) order[++n] = $2
      last[$2] = $0
      usd[$2] = ($10 == "-") ? $9 : $10
      open[$2] = ($11 == "예약" || $11 == "실행중")
    }
    END {
      if (failed) exit 1
      for (i = 1; i <= n; i++) {
        sum += int(usd[order[i]] * 10000 + 0.5)
        if (open[order[i]]) printf "O\t%s\n", last[order[i]]
      }
      printf "S\t%.0f\n", sum
    }
  ' "$1"
}

# Reads this month's and last month's record. SX_SUM is this month's total in
# 1/10000 USD, SX_OPEN the open lines, each after its month and a tab. $1 is 1
# when the reader holds no lock: a last line still being written is then looked
# at once more.
sx_usage_load() {
  local m prev f out line y mm
  SX_SUM=0
  SX_OPEN=""
  if ! sx_val SX_READ_AT sx_now || ! sx_val m sx_utc "$SX_READ_AT"; then
    sx_msg "지금 시각을 읽지 못했다"
    return 1
  fi
  m=${m%% *}
  y=${m%??}
  mm=$((10#${m#????}))
  if [ "$mm" = 1 ]; then prev="$((10#$y - 1))12"; else printf -v prev '%s%02d' "$y" "$((mm - 1))"; fi
  SX_MONTH=$m
  if [ -e "$SX_USAGE" ] && { [ ! -d "$SX_USAGE" ] || [ ! -r "$SX_USAGE" ] || [ ! -x "$SX_USAGE" ]; }; then
    sx_msg "사용 기록 디렉터리를 읽을 수 없다 — $SX_USAGE"
    return 1
  fi
  for m in "$prev" "$SX_MONTH"; do
    f="$SX_USAGE/$m.tsv"
    [ -e "$f" ] || [ -L "$f" ] || continue
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then sx_msg "사용 기록을 읽을 수 없다 — $f"; return 1; fi
    if ! sx_ends_clean "$f"; then
      [ "$1" != 1 ] || sleep 0.2
      if ! sx_ends_clean "$f"; then
        sx_msg "사용 기록을 읽을 수 없다 — $f:$(LC_ALL=C awk 'END { print NR }' "$f") 줄바꿈 없이 끝났다"
        return 1
      fi
    fi
    out=$(sx_usage_file "$f") || return 1
    while IFS= read -r line; do
      case "$line" in
        S"$T"*) [ "$m" != "$SX_MONTH" ] || SX_SUM=${line#*"$T"} ;;
        O"$T"*) SX_OPEN="$SX_OPEN$m$T${line#*"$T"}$NL" ;;
      esac
    done <<EOF
$out
EOF
  done
  return 0
}

# Counts the open runs of the reading above into SX_COUNT: those whose executor
# lives or whose instance may still. The others go to SX_LOST.
sx_usage_count() {
  local now=$SX_READ_AT line m v id repo iid kind start rest
  SX_COUNT=0
  SX_LOST=""
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    IFS=$T read -r m v id repo iid kind start rest <<EOF
$line
EOF
    if sx_owner_alive "$SX_STATE/exec/$id" || [ "$now" -le $((10#$start + C_MINUTES * 60 + 600)) ]; then
      SX_COUNT=$((SX_COUNT + 1))
    else
      SX_LOST="$SX_LOST$line$NL"
    fi
  done <<EOF
$SX_OPEN
EOF
}

# 0 when one more run stays within the monthly stop and the running limit; else
# SX_REASON says which not.
sx_usage_room() {
  if ! LC_ALL=C awk -v s="$SX_SUM" -v r="$C_RESERVE" -v l="$C_STOP" \
    'BEGIN { exit !(s + int(r * 10000 + 0.5) <= int(l * 10000 + 0.5)) }'; then
    SX_REASON=상한
    return 1
  fi
  if [ "$SX_COUNT" -ge "$C_RUNNING" ]; then
    SX_REASON=동시상한
    return 1
  fi
  return 0
}

# Prints something and returns 0 when the reader accepts line $1.
sx_line_check() {
  printf '%s\n' "$1" | sx_usage_file - 2>/dev/null
}

# Adds line $2 to usage file $1 in one write. A file that does not end with a
# newline gets nothing, so a broken line stays where a person will find it. A
# line the reader would refuse is not written: it would stop every later run.
sx_append() {
  local seen
  if ! sx_ends_clean "$1"; then
    sx_msg "사용 기록이 줄바꿈 없이 끝나 줄을 덧붙이지 않는다 — $1"
    return 1
  fi
  if ! sx_val seen sx_line_check "$2"; then
    sx_msg "꼴이 틀린 줄을 사용 기록에 쓰지 않는다 — $1"
    return 1
  fi
  if ! { printf '%s\n' "$2" >> "$1"; } 2>/dev/null; then
    sx_msg "사용 기록에 줄을 쓰지 못했다 — $1"
    return 1
  fi
}

# Puts this run's line into SX_ROW: end time $1, settled USD $2, state $3.
sx_row() {
  printf -v SX_ROW 'v1\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' \
    "$SX_ID" "$R_REPO" "${SX_IID:--}" "$SX_KIND" "$SX_START" "$1" "$SX_HOURLY" "$C_RESERVE" "$2" "$3"
}

# Records a later line of this run under the lock. A failure is reported and
# nothing more: the open line left behind is closed by a later run.
sx_record() {
  sx_row "$1" "$2" "$3"
  if sx_lock; then
    sx_append "$SX_FILE" "$SX_ROW" && { sx_unlock; return 0; }
    sx_unlock
  fi
  sx_msg "사용 기록에 $3 줄을 남기지 못했다"
  return 1
}

sx_ready() {
  SX_REASON=도구없음
  sx_tools_ok || return 1
  SX_REASON=설정없음
  sx_conf_load || return 1
  SX_REASON=상한
  sx_usage_load 1 || return 1
  sx_usage_count
  sx_usage_room
}

# --- AWS --------------------------------------------------------------------------

# Every AWS call goes through here: standard output to file $1, standard error
# to aws.err. The call ignores the signals a terminal sends to the whole
# process group, so neither a launch response nor a terminate request is lost.
# SX_RC is its exit status; SX_CODE the error code the service answered with;
# SX_FAIL is `denied` (the service refused), `gone` (no such object or
# instance) or `silent` (no readable answer).
sx_aws() {
  local out=$1 line
  shift
  SX_CODE=""
  SX_FAIL=""
  (
    trap '' INT TERM HUP
    exec aws "$@" --profile "$C_PROFILE" --region "$C_REGION" --cli-connect-timeout 10 --cli-read-timeout 60
  ) < /dev/null > "$out" 2> "$SX_DIR/aws.err"
  SX_RC=$?
  [ "$SX_RC" != 0 ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      *"An error occurred ("*")"*)
        SX_CODE=${line#*An error occurred \(}
        SX_CODE=${SX_CODE%%\)*}
        break
        ;;
    esac
  done < "$SX_DIR/aws.err"
  case "$SX_CODE" in
    '') if [ "$SX_RC" = 253 ]; then SX_FAIL=denied; else SX_FAIL=silent; fi ;;
    NoSuchKey|404|NoSuchBucket|InvalidInstanceID.NotFound) SX_FAIL=gone ;;
    *) SX_FAIL=denied ;;
  esac
  sx_msg "aws $1 $2 실패 — 종료 코드 $SX_RC${SX_CODE:+, $SX_CODE}"
  return 1
}

# Fetches outbox object $1 to file $2, up to $3 times. The pauses between tries
# here and below are not cut short by a signal that has already come.
sx_fetch() {
  local n=1
  while ! sx_aws "$SX_DIR/aws.out" s3 cp "s3://$C_BUCKET/outbox/$SX_PREFIX/$1" "$2" --only-show-errors; do
    [ "$n" -lt "$3" ] || return 1
    n=$((n + 1))
    sleep "$SX_RETRY"
  done
  [ -f "$2" ]
}

# Asks instances $@ to terminate, up to three times. 0 when the answer for the
# first of them says it is going down; SX_TERM_AT is when that was asked. "No
# such instance" is no confirmation: an instance too new to be seen yet gets
# the same answer as one long gone.
sx_terminate() {
  local n=1 id st
  while :; do
    SX_TERM_AT=$(sx_now)
    if sx_aws "$SX_DIR/aws.out" ec2 terminate-instances --instance-ids "$@" \
      --query 'TerminatingInstances[].[InstanceId,CurrentState.Name]' --output text; then
      while read -r id st; do
        [ "$id" = "$1" ] || continue
        case "$st" in shutting-down|terminated) return 0 ;; esac
      done < "$SX_DIR/aws.out"
    fi
    [ "$n" -lt 3 ] || break
    n=$((n + 1))
    sleep "$SX_RETRY"
  done
  sx_msg "인스턴스 종료를 확인하지 못했다 — $*"
  return 1
}

# --- the end of a run ---------------------------------------------------------------

# The one way a run ends: ask the instance to terminate, record the last line,
# write the verdict. $1 is the reason (- when the command ran), $2 the last
# state in the record (- for no line), $3 the settled USD (`cost`: what the
# instance cost when its end is confirmed), $4 the remote exit status.
sx_end() {
  local reason=$1 state=$2 usd=$3 code=${4:--} res=안돌았음 end=- out=75
  trap '' TERM INT HUP
  if [ -n "$SX_IID" ]; then
    if sx_terminate "$SX_IID"; then
      end=$SX_TERM_AT
      if [ "$usd" = cost ]; then
        usd=$(LC_ALL=C awk -v p="$SX_HOURLY" -v s="$SX_START" -v e="$end" -v m="$C_MINUTES" 'BEGIN {
          t = e - s; if (t > m * 60) t = m * 60; if (t < 0) t = 0
          printf "%.4f", p * t / 3600
        }')
      fi
    else
      usd=-
    fi
  fi
  if [ "$SX_RESERVED" = 1 ] && [ "$state" != - ]; then sx_record "$end" "$usd" "$state"; fi
  sx_unlock
  [ -z "$SX_DIR" ] || rm -f "$SX_DIR/objects.pack"
  [ "$SX_RESERVED" = 1 ] || usd=-
  if [ "$reason" = - ]; then res=돌았음; out=$code; fi
  if ! sx_put "$SX_VERDICT" "v=1
결과=$res
종료코드=$code
사유=$reason
실행id=${R_ID:--}
시작=$SX_STARTED
비용=$usd
"; then
    sx_msg "결과 파일을 쓰지 못했다 — $SX_VERDICT"
    exit 75
  fi
  [ "$SX_BY_SIG" = 0 ] || out=$((128 + SX_SIG))
  exit "$out"
}

# Ends the run as 중단 when a signal has come; $1 and $2 are the state and the
# settled USD of that end.
sx_check_signal() {
  [ -n "$SX_SIG" ] || return 0
  SX_BY_SIG=1
  sx_end 중단 "$1" "$2"
}

# --- run ----------------------------------------------------------------------------

# Reads the request into R_*; 1 with SX_WHY when it is not a finished request.
sx_request_load() {
  local f="$SX_REQUEST/request" line key val n=0 last="" seen=" "
  R_ID=""
  SX_WHY="요청 파일이 없다"
  [ -f "$f" ] && [ -r "$f" ] || return 1
  # The id is read first, so that an answer to a broken request still names it.
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in id=?*) R_ID=${line#id=}; break ;; esac
  done < "$f"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    last=$line
    if [ "$n" = 1 ] && [ "$line" != v=1 ]; then SX_WHY="첫 줄이 v=1 이 아니다"; return 1; fi
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      id|repo|commit|base|base_branch|image|budget_secs)
        SX_WHY="키 $key 가 두 번 나온다"
        case "$seen" in *" $key "*) return 1 ;; esac
        seen="$seen$key "
        SX_WHY="$key 의 꼴이 틀렸다"
        ;;
    esac
    case "$key" in
      id) [[ "$val" =~ $SX_RE_HEX32 ]] || return 1 ;;
      repo) [[ "$val" =~ $SX_RE_REPO ]] || return 1; R_REPO=$val ;;
      commit) [[ "$val" =~ $SX_RE_HEX40 ]] || return 1; R_COMMIT=$val ;;
      base) [[ "$val" =~ $SX_RE_HEX40 ]] || [ "$val" = 없음 ] || return 1; R_BASE=$val ;;
      base_branch) [[ "$val" =~ $SX_RE_BRANCH ]] || [ "$val" = 없음 ] || return 1; R_BRANCH=$val ;;
      image) [[ "$val" =~ $SX_RE_NAME ]] || return 1; R_IMAGE=$val ;;
      budget_secs) [[ "$val" =~ ^[1-9][0-9]*$ ]] || [ "$val" = 없음 ] || return 1; R_BUDGET=$val ;;
    esac
  done < "$f"
  SX_WHY="마지막 줄이 end=v1 이 아니다"
  [ "$last" = end=v1 ] || return 1
  for key in id repo commit base base_branch image budget_secs; do
    SX_WHY="키 $key 가 없다"
    case "$seen" in *" $key "*) ;; *) return 1 ;; esac
  done
  SX_WHY="base 와 base_branch 가 짝이 맞지 않는다"
  if [ "$R_BASE" = 없음 ]; then [ "$R_BRANCH" = 없음 ]; else [ "$R_BRANCH" != 없음 ]; fi
}

# Reserves this run in the usage record. 1 with SX_REASON when it may not run.
sx_reserve() {
  local line m v id repo iid kind start end hourly reserved rest
  SX_REASON=상한
  sx_lock || return 1
  sx_usage_load 0 || return 1
  sx_usage_count
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    IFS=$T read -r m v id repo iid kind start end hourly reserved rest <<EOF
$line
EOF
    sx_append "$SX_USAGE/$m.tsv" "$v$T$id$T$repo$T$iid$T$kind$T$start$T-$T$hourly$T$reserved$T-${T}유실" || return 1
  done <<EOF
$SX_LOST
EOF
  sx_usage_room || return 1
  SX_REASON=상한
  # The time of the reading above, so that the reservation and the file it goes
  # to name the same month.
  SX_START=$SX_READ_AT
  SX_FILE="$SX_USAGE/$SX_MONTH.tsv"
  sx_row - - 예약
  sx_put "$SX_DIR/month" "$SX_MONTH$NL$SX_ROW$NL" || return 1
  sx_append "$SX_FILE" "$SX_ROW" || return 1
  SX_RESERVED=1
  sx_unlock
}

# git on the repository the working directory names, whatever the environment
# says.
sx_git() {
  (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_LITERAL_PATHSPECS
    GIT_OPTIONAL_LOCKS=0 exec git "$@"
  )
}

# 0 when the requested commit has neither submodules nor LFS files: a pack holds
# the contents of neither.
sx_whole() {
  local tree
  if ! tree=$(sx_git ls-tree -r --full-tree "$R_COMMIT" 2>/dev/null); then
    sx_msg "커밋의 서브모듈 검사가 실패했다"
    return 1
  fi
  case "$tree" in
    160000\ *|*"$NL"160000\ *) sx_msg "커밋에 서브모듈이 있다"; return 1 ;;
  esac
  sx_git grep -q -E '(^|[[:space:]])filter=lfs([[:space:]]|$)' "$R_COMMIT" -- ':(top,glob)**/.gitattributes' > /dev/null 2>&1
  case "$?" in
    1) return 0 ;;
    0) sx_msg "커밋에 LFS 선언이 있다" ;;
    *) sx_msg "커밋의 LFS 검사가 실패했다" ;;
  esac
  return 1
}

# Packs the objects reachable from the requested commits.
sx_pack() {
  local size
  sx_whole || return 1
  {
    printf '%s\n' "$R_COMMIT"
    [ "$R_BASE" = 없음 ] || printf '%s\n' "$R_BASE"
  } | sx_git pack-objects -q --revs --stdout > "$SX_DIR/objects.pack" || return 1
  size=$(wc -c < "$SX_DIR/objects.pack")
  sx_msg "팩 크기 $((size)) 바이트"
}

# Terminates tagged instances no living run of this Mac launched, once they are
# ten minutes old. Instances of a living run are known by its launch response,
# not by the usage record, where a line can be missing.
sx_sweep() {
  local now mine=" " d kind type ids id at ids_old=()
  if ! sx_aws "$SX_DIR/sweep" ec2 describe-instances \
    --filters "Name=tag:$C_TAG,Values=1" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].[InstanceId,LaunchTime]' --output text; then
    sx_msg "남은 인스턴스를 찾지 못해 정리를 건너뛴다"
    return 0
  fi
  for d in "$SX_STATE"/exec/*/; do
    d=${d%/}
    [ -f "$d/fleet" ] && sx_owner_alive "$d" || continue
    while IFS=$T read -r kind type ids; do
      [ "$kind" != instance ] || mine="$mine$ids "
    done < "$d/fleet"
  done
  now=$(sx_now)
  while read -r id at; do
    case "$id" in i-*) ;; *) continue ;; esac
    case "$mine" in *" $id "*) continue ;; esac
    at=$(sx_epoch "$at")
    [ -n "$at" ] && [ $((now - at)) -gt 600 ] || continue
    ids_old+=("$id")
  done < "$SX_DIR/sweep"
  [ "${#ids_old[@]}" -gt 0 ] || return 0
  sx_msg "남은 인스턴스를 끝낸다 — ${ids_old[*]}"
  sx_aws "$SX_DIR/aws.out" ec2 terminate-instances --instance-ids "${ids_old[@]}" \
    --query 'TerminatingInstances[].[InstanceId,CurrentState.Name]' --output text \
    || sx_msg "남은 인스턴스를 끝내지 못했다"
  return 0
}

# The epoch seconds of UTC time $1 (2026-01-02T03:04:05+00:00, or with a Z);
# nothing for any other form.
sx_epoch() {
  LC_ALL=C awk -v s="$1" 'BEGIN {
    if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9](\.[0-9]+)?(Z|\+00:00)$/) exit
    y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
    if (m <= 2) y--
    era = int(y / 400); yoe = y - era * 400
    doy = int((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5) + d - 1
    doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
    printf "%.0f\n", (era * 146097 + doe - 719468) * 86400 + substr(s, 12, 2) * 3600 + substr(s, 15, 2) * 60 + substr(s, 18, 2)
  }'
}

# The reason for launch error code $1.
sx_fleet_reason() {
  case "$1" in
    UnauthorizedOperation|AuthFailure|UnrecognizedClientException|InvalidClientTokenId|ExpiredToken|RequestExpired|AccessDenied*)
      printf 자격없음 ;;
    InvalidLaunchTemplate*|InvalidSubnet*|InvalidParameter*|InvalidAMIID*|InvalidFleetConfiguration*)
      printf 설정없음 ;;
    *) printf 용량없음 ;;
  esac
}

# Launches one instance; ends the run when none came up.
sx_launch() {
  local types subnets t s over="" kind a b reason=용량없음 r usd=0.0000 got=0 id extra=()
  types=${C_TYPES//,/ }
  subnets=${C_SUBNETS//,/ }
  for t in $types; do
    for s in $subnets; do
      over="$over${over:+,}{\"InstanceType\":\"$t\",\"SubnetId\":\"$s\",\"MaxPrice\":\"$C_PRICE\"}"
    done
  done
  # Tags come from the launch template. The client token keeps a request the
  # CLI sends again from launching a second instance.
  # shellcheck disable=SC2016
  if sx_aws "$SX_DIR/fleet" ec2 create-fleet --type instant --client-token "$SX_ID" \
    --target-capacity-specification TotalTargetCapacity=1,OnDemandTargetCapacity=0,SpotTargetCapacity=1,DefaultTargetCapacityType=spot \
    --spot-options AllocationStrategy=price-capacity-optimized \
    --launch-template-configs "[{\"LaunchTemplateSpecification\":{\"LaunchTemplateId\":\"$C_TEMPLATE\",\"Version\":\"\$Default\"},\"Overrides\":[$over]}]" \
    --query "[['fleet',FleetId],Instances[].['instance',InstanceType,join(' ',InstanceIds)],Errors[].['error',ErrorCode]]" \
    --output text; then
    sx_val SX_LAUNCHED sx_now || SX_LAUNCHED=$SX_START
    while IFS=$T read -r kind a b; do
      case "$kind" in
        fleet) got=1 ;;
        instance)
          got=1
          for id in $b; do
            case "$id" in i-*) ;; *) continue ;; esac
            if [ -z "$SX_IID" ]; then
              SX_IID=$id
              case "$a" in ''|None) ;; *) SX_KIND=$a ;; esac
            else
              extra+=("$id")
            fi
          done
          ;;
        error)
          got=1
          sx_msg "기동 오류 — $a"
          r=$(sx_fleet_reason "$a")
          # A setting or permission to mend is not hidden behind the capacity
          # errors of other candidates.
          case "$r,$reason" in 자격없음,*|설정없음,용량없음) reason=$r ;; esac
          ;;
      esac
    done < "$SX_DIR/fleet"
    if [ "$got" = 0 ]; then sx_msg "기동 응답을 읽을 수 없다"; usd=-; fi
  elif [ -n "$SX_CODE" ]; then
    reason=$(sx_fleet_reason "$SX_CODE")
  elif [ "$SX_RC" = 253 ]; then
    reason=자격없음
  else
    usd=-
  fi
  if [ -z "$SX_IID" ]; then
    sx_check_signal 중단 "$usd"
    sx_end "$reason" 기동실패 "$usd"
  fi
  SX_START=$SX_LAUNCHED
  SX_PREFIX="$C_ROLE:$SX_IID"
  sx_msg "인스턴스 $SX_IID 를 띄웠다"
  if [ "${#extra[@]}" -gt 0 ]; then
    for id in "${extra[@]}"; do sx_terminate "$id" || true; done
  fi
  sx_check_signal 중단 cost
}

# Finds the instance's type and price, and records it as running.
sx_record_launch() {
  local type="" az="" at price best="" usd=""
  if sx_aws "$SX_DIR/aws.out" ec2 describe-instances --instance-ids "$SX_IID" \
    --query 'Reservations[].Instances[].[InstanceType,Placement.AvailabilityZone]' --output text; then
    read -r type az < "$SX_DIR/aws.out" || true
  fi
  if [[ "$type" =~ ^[a-z0-9-]+\.[a-z0-9-]+$ ]] && [[ "$az" =~ ^[a-z0-9-]+$ ]]; then
    SX_KIND=$type
    at=$(sx_utc "$(sx_now)")
    if sx_aws "$SX_DIR/aws.out" ec2 describe-spot-price-history --instance-types "$type" --availability-zone "$az" \
      --product-descriptions Linux/UNIX --start-time "${at#* }" \
      --query 'SpotPriceHistory[].[Timestamp,SpotPrice]' --output text; then
      while read -r at price; do
        [[ "$price" =~ ^[0-9]+(\.[0-9]+)?$ ]] || continue
        if [ -z "$best" ] || [[ "$at" > "$best" ]]; then best=$at; usd=$price; fi
      done < "$SX_DIR/aws.out"
    fi
  fi
  if [ -n "$usd" ] && sx_val usd sx_usd4 "$usd"; then
    SX_HOURLY=$usd
  else
    sx_msg "스팟 가격을 읽지 못해 상한 가격으로 센다"
  fi
  sx_record - - 실행중 || true
}

# Uploads file $1 as inbox object $2; ends the run when that fails.
sx_upload() {
  sx_check_signal 중단 cost
  sx_aws "$SX_DIR/aws.out" s3 cp "$1" "s3://$C_BUCKET/inbox/$SX_PREFIX/$2" --only-show-errors && return 0
  rm -f "$SX_DIR/objects.pack"
  if [ "$SX_FAIL" = denied ]; then sx_end 자격없음 유실 cost; fi
  sx_end 결과없음 유실 cost
}

sx_send() {
  local cap=$(((C_MINUTES - 10) * 60)) limit
  if [ "$R_BUDGET" = 없음 ]; then limit=4800; elif [ "${#R_BUDGET}" -gt 9 ]; then limit=$cap; else limit=$R_BUDGET; fi
  [ "$limit" -le "$cap" ] || limit=$cap
  sx_put "$SX_DIR/agent.conf" "v=1
limit_secs=$limit
chunk_secs=$SX_POLL
end=v1
" || sx_end 결과없음 유실 cost
  sx_upload "$SX_DIR/objects.pack" objects.pack
  rm -f "$SX_DIR/objects.pack"
  sx_upload "$SX_SELF/spot-agent.sh" spot-agent.sh
  sx_upload "$SX_DIR/agent.conf" agent.conf
  sx_upload "$SX_REQUEST/request" request
  sx_msg "기동 응답부터 요청을 올리기까지 $(($(sx_now) - SX_START))초"
}

# Lists the outbox into the file `list`, one key per line.
sx_list() {
  sx_aws "$SX_DIR/list" s3api list-objects-v2 --bucket "$C_BUCKET" --prefix "outbox/$SX_PREFIX/" \
    --query 'Contents[].[Key]' --output text
}

# 0 when the last listing holds outbox object $1.
sx_listed() {
  local key
  while IFS= read -r key; do
    [ "$key" != "outbox/$SX_PREFIX/$1" ] || return 0
  done < "$SX_DIR/list"
  return 1
}

# Prints the listed pieces that continue what was printed. A piece that cannot
# be fetched now is tried again next time.
sx_pieces() {
  local name size
  while :; do
    name=$(printf 'out.%012d' "$SX_PRINTED")
    sx_listed "$name" || return 0
    sx_fetch "$name" "$SX_DIR/piece" 1 || return 0
    size=$(wc -c < "$SX_DIR/piece")
    [ "$((size))" -gt 0 ] || return 0
    cat "$SX_DIR/piece"
    SX_PRINTED=$((SX_PRINTED + size))
    sx_put "$SX_DIR/printed" "$SX_PRINTED$NL" || true
    rm -f "$SX_DIR/piece"
  done
}

# 0 when $1 is a relative path with no `..` component and no slash at its end.
sx_path_ok() {
  case "$1" in ''|/*|*/) return 1 ;; esac
  case "/$1/" in */../*) return 1 ;; esac
  return 0
}

# Collects the listed result and ends the run.
sx_collect() {
  local f="$SX_DIR/result" line key val last="" image="" exit="" started="" arts="" p tmp collect="" ncollect=0 re
  sx_fetch result "$f" 3 || sx_end 결과없음 유실 cost
  while IFS= read -r line || [ -n "$line" ]; do
    last=$line
    key=${line%%=*}
    val=${line#*=}
    case "$key" in
      image) image=$val ;;
      exit) exit=$val ;;
      started) started=$val ;;
      artifact) arts="$arts${val% *}$NL" ;;
      collect) collect=$val; ncollect=$((ncollect + 1)) ;;
    esac
  done < "$f"
  SX_WHY=""
  re='^(ok [0-9a-f]{64} [0-9]{1,12} [0-9]{1,9}|fail .*[^ ].*)$'
  if [ "$last" != end=v1 ]; then
    SX_WHY="마지막 줄이 end=v1 이 아니다"
  elif [ "$image" != "$R_IMAGE $SX_AMI" ]; then
    SX_WHY="이미지가 기기 설정과 다르다"
  elif ! [[ "$exit" =~ ^[0-9]{1,3}$ ]] || [ "$((10#$exit))" -gt 255 ]; then
    SX_WHY="exit 의 꼴이 틀렸다"
  elif ! [[ "$started" =~ ^[0-9]+$ ]]; then
    SX_WHY="started 의 꼴이 틀렸다"
  elif [ "$ncollect" -gt 1 ]; then
    SX_WHY="collect 가 두 번 나온다"
  elif [ "$ncollect" = 1 ] && ! [[ "$collect" =~ $re ]]; then
    SX_WHY="collect 의 꼴이 틀렸다"
  fi
  if [ -n "$arts" ]; then
    while IFS= read -r p; do
      sx_path_ok "$p" || SX_WHY="artifact 경로를 쓸 수 없다"
    done <<EOF
${arts%"$NL"}
EOF
  fi
  if [ -n "$SX_WHY" ]; then
    sx_msg "결과를 받지 않는다 — $SX_WHY"
    sx_end 결과거부 완료 cost
  fi
  while [ -n "$arts" ]; do
    p=${arts%%"$NL"*}
    arts=${arts#*"$NL"}
    tmp="$SX_RESULT/artifact/$p"
    if ! mkdir -p "${tmp%/*}" 2>/dev/null || ! sx_fetch "artifact/$p" "$tmp" 3; then sx_end 결과없음 유실 cost; fi
  done
  case "$collect" in
    ok\ *) sx_fetch collect.tar.gz "$SX_RESULT/collect.tar.gz" 3 || sx_end 결과없음 유실 cost ;;
  esac
  sx_fetch output "$SX_RESULT/output" 3 || sx_end 결과없음 유실 cost
  tail -c "+$((SX_PRINTED + 1))" "$SX_RESULT/output"
  if ! tmp=$(mktemp "$SX_RESULT/.spot-exec.XXXXXX") || ! cp "$f" "$tmp" || ! mv -f "$tmp" "$SX_RESULT/result"; then
    sx_msg "결과 디렉터리에 쓰지 못했다 — $SX_RESULT"
    sx_end 결과없음 유실 cost
  fi
  SX_STARTED=$started
  sx_end - 완료 cost "$((10#$exit))"
}

# Reads the listed abort note and ends the run with its reason.
sx_aborted() {
  local line last="" why=""
  sx_fetch abort "$SX_DIR/abort" 3 || sx_end 결과없음 유실 cost
  while IFS= read -r line || [ -n "$line" ]; do
    last=$line
    case "$line" in 사유=*) why=${line#*=} ;; esac
  done < "$SX_DIR/abort"
  sx_pieces
  case "$last,$why" in
    end=v1,시간초과) sx_end 시간초과 시간초과 cost ;;
    end=v1,도구없음) sx_end 도구없음 완료 cost ;;
  esac
  sx_end 결과없음 유실 cost
}

# Looks at the outbox once: prints new pieces and ends the run when a result or
# an abort note is there. 1 when it could not be listed.
sx_look() {
  sx_list || return 1
  sx_pieces
  if sx_listed result; then sx_collect; fi
  if sx_listed abort; then sx_aborted; fi
  return 0
}

# Waits for the outcome. The outbox is looked at before the clock is, so what
# arrived while this Mac slept is taken before the deadline is judged.
sx_wait() {
  local turn=0 due=0 late=0 listed state code deadline=$((SX_START + C_MINUTES * 60 + 300))
  while :; do
    if sx_look; then listed=1; else listed=0; fi
    sx_check_signal 중단 cost
    turn=$((turn + 1))
    if [ $((turn % 4)) = 0 ] || [ "$due" = 1 ]; then
      due=0
      state=""
      code=""
      if sx_aws "$SX_DIR/aws.out" ec2 describe-instances --instance-ids "$SX_IID" \
        --query 'Reservations[].Instances[].[State.Name,StateReason.Code]' --output text; then
        read -r state code < "$SX_DIR/aws.out" || true
      fi
      case "$state" in
        shutting-down|terminated|stopping|stopped)
          # The result may have come up just before the power went off.
          if sx_look; then
            sx_msg "인스턴스가 결과 없이 꺼졌다 — $state ${code:--}"
            if [ "$code" = Server.SpotInstanceTermination ]; then sx_end 중단 중단 cost; fi
            sx_end 결과없음 유실 cost
          fi
          due=1
          ;;
      esac
    fi
    if [ "$(sx_now)" -gt "$deadline" ]; then
      if [ "$listed" = 1 ]; then
        sx_msg "마감까지 결과가 오지 않았다"
        sx_end 시간초과 시간초과 cost
      fi
      late=$((late + 1))
      if [ "$late" -ge 20 ]; then
        sx_msg "마감 뒤 outbox 를 계속 읽지 못했다"
        sx_end 결과없음 유실 cost
      fi
    else
      late=0
    fi
    sx_check_signal 중단 cost
    sx_nap "$SX_POLL"
  done
}

sx_run() {
  local d fp okreq=1
  SX_REQUEST=""
  SX_RESULT=""
  SX_VERDICT=""
  while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || sx_usage_error
    case "$1" in
      --request) SX_REQUEST=$2 ;;
      --result) SX_RESULT=$2 ;;
      --verdict) SX_VERDICT=$2 ;;
      *) sx_usage_error ;;
    esac
    shift 2
  done
  [ -n "$SX_REQUEST" ] && [ -d "$SX_REQUEST" ] && [ -n "$SX_RESULT" ] && [ -d "$SX_RESULT" ] || sx_usage_error
  case "$SX_VERDICT" in ''|*/) sx_usage_error ;; */*) d=${SX_VERDICT%/*}; d=${d:-/} ;; *) d=. ;; esac
  [ -d "$d" ] || sx_usage_error
  d=$(cd "$d" && pwd -P) || sx_usage_error
  SX_VERDICT="${d%/}/${SX_VERDICT##*/}"
  SX_REQUEST=$(cd "$SX_REQUEST" && pwd -P) || sx_usage_error
  SX_RESULT=$(cd "$SX_RESULT" && pwd -P) || sx_usage_error
  trap 'sx_on_signal 15' TERM
  trap 'sx_on_signal 2' INT
  trap 'sx_on_signal 1' HUP
  # A reader that closed the output must not end this process before the
  # instance is asked to terminate.
  trap '' PIPE
  rm -f "$SX_VERDICT"

  sx_request_load || okreq=0
  sx_tools_ok || sx_end 도구없음 - -
  sx_conf_load || sx_end 설정없음 - -
  if [ "$okreq" = 0 ]; then
    sx_msg "요청을 읽을 수 없다 — $SX_WHY"
    sx_end 요청거부 - -
  fi
  case "$C_IMAGES" in
    *" $R_IMAGE="*) SX_AMI=${C_IMAGES#*" $R_IMAGE="}; SX_AMI=${SX_AMI%% *} ;;
    *) sx_msg "요청의 이미지 $R_IMAGE 가 기기 설정에 없다"; sx_end 설정없음 - - ;;
  esac
  sx_val SX_ID sx_lower "$R_ID" || sx_end 요청거부 - -
  SX_KIND=${C_TYPES%%,*}
  SX_HOURLY=$C_PRICE4
  SX_PRINTED=0
  mkdir -p "$SX_STATE/exec" 2>/dev/null
  find "$SX_STATE/exec" -mindepth 1 -maxdepth 1 -type d -mmin +43200 -exec rm -rf {} + 2>/dev/null
  if ! mkdir "$SX_STATE/exec/$SX_ID" 2>/dev/null; then
    sx_msg "실행 id $SX_ID 의 상태 디렉터리를 만들 수 없다"
    sx_end 요청거부 - -
  fi
  SX_DIR="$SX_STATE/exec/$SX_ID"
  fp=$(sx_fp "$$")
  sx_put "$SX_DIR/owner" "$$ $fp$NL" || sx_end 요청거부 - -

  sx_check_signal - -
  if ! sx_reserve; then
    sx_check_signal - -
    sx_end "$SX_REASON" - -
  fi
  sx_check_signal 중단 0.0000
  if ! sx_pack; then
    sx_check_signal 중단 0.0000
    sx_msg "커밋을 묶지 못했다"
    sx_end 요청거부 기동실패 0.0000
  fi
  sx_check_signal 중단 0.0000
  sx_sweep
  sx_check_signal 중단 0.0000
  sx_launch
  sx_record_launch
  sx_send
  sx_wait
}

case "${1:-}" in
  ready)
    [ "$#" = 1 ] || sx_usage_error
    if sx_ready; then exit 0; fi
    printf '%s\n' "$SX_REASON"
    exit 1
    ;;
  run)
    shift
    sx_run "$@"
    ;;
  *) sx_usage_error ;;
esac
