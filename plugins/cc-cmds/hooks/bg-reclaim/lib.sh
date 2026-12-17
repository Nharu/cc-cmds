#!/usr/bin/env bash
#
# bg-reclaim/lib.sh — the functions the background task reclaim hook, its
# watcher and its control command share. Sourced, never run.
#
# THE CONTRACT THESE FILES IMPLEMENT IS WRITTEN DOWN IN ../README.md, section
# "The background task reclaim hook".
#
# STATE DIRECTORY. `${CC_BG_RECLAIM_DIR:-${TMPDIR:-/tmp}/cc-cmds-bg-reclaim}`,
# made with umask 077. Every record is one line of tab-separated fields, its
# own key first, so a whole directory reads with one `cat`:
#   claudes/<pid>   <pid> <lstart>                      a registered claude
#   turn/<pid>      <epoch>                             its last prompt
#   procs/<pid>     <pid> <lstart> <claude> <limit s> <group> <deadline> <root> <cmd>
#   limits/<pid>    <pid> <limit s> <lstart>            a raised limit
#   events/<claude>/pending/<name>, events/<claude>/delivered/<name>
#   waiter/<claude> <token>                             the live Stop waiter
#   watch.lock/     pid (<pid> <lstart>), owner (<pid> <lstart>)
# `<group>` is the job shell's process group when the job shell leads it, else
# `-`; `<deadline>` is the epoch of a pending termination, else `-`.
#
# bash 3.2: no associative arrays, no mapfile; every `ps` call runs under
# `LC_ALL=C` so `lstart` reads the same in the hook and in the watcher.

BGR_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BGR_DEFAULT_CPU_SEC=${CC_BG_RECLAIM_DEFAULT_CPU_SEC:-3600}
BGR_GRACE_SEC=${CC_BG_RECLAIM_GRACE_SEC:-600}
BGR_POLL_SEC=${CC_BG_RECLAIM_POLL_SEC:-15}
BGR_MAX_CPU_SEC=86400
BGR_KILL_WAIT_SEC=5
BGR_WAITER_MAX_SEC=86000
case "$BGR_DEFAULT_CPU_SEC" in ''|*[!0-9]*|0) BGR_DEFAULT_CPU_SEC=3600 ;; esac
case "$BGR_GRACE_SEC" in ''|*[!0-9]*) BGR_GRACE_SEC=600 ;; esac
case "$BGR_POLL_SEC" in ''|*[!0-9]*|0) BGR_POLL_SEC=15 ;; esac

BGR_DIR=${CC_BG_RECLAIM_DIR:-${TMPDIR:-/tmp}/cc-cmds-bg-reclaim}
BGR_DIR=${BGR_DIR%/}

# bgr_dir_trusted — 0 when the state directory is a real directory, not a
# symbolic link, owned by this user and closed to everyone else (mode 0700).
# Under a shared /tmp another account could otherwise make it first and choose
# the paths the watcher removes, the processes it signals and the text that
# reaches the session.
bgr_dir_trusted() {
  [ -d "$BGR_DIR" ] && [ ! -L "$BGR_DIR" ] && [ -O "$BGR_DIR" ] || return 1
  case "$(LC_ALL=C ls -ld "$BGR_DIR" 2>/dev/null)" in
    drwx------*) return 0 ;;
  esac
  return 1
}

# bgr_init — make the state directory tree; 1 when it cannot be made or is not
# trusted (bgr_dir_trusted), and then every caller steps aside.
bgr_init() {
  (umask 077; mkdir -p "$BGR_DIR") >/dev/null 2>&1
  bgr_dir_trusted || return 1
  (umask 077; mkdir -p "$BGR_DIR/claudes" "$BGR_DIR/turn" "$BGR_DIR/procs" \
    "$BGR_DIR/limits" "$BGR_DIR/events" "$BGR_DIR/waiter") >/dev/null 2>&1
}

# bgr_write <file> <content> — write content plus a newline through a dot file
# `mktemp` makes in the same directory, then `mv -f`; 1 on failure.
bgr_write() {
  local f=$1 tmp
  tmp=$(mktemp "${f%/*}/.${f##*/}.XXXXXX" 2>/dev/null) || return 1
  if ! (umask 077; printf '%s\n' "$2" > "$tmp") >/dev/null 2>&1; then
    rm -f "$tmp" >/dev/null 2>&1
    return 1
  fi
  if ! mv -f "$tmp" "$f" >/dev/null 2>&1; then
    rm -f "$tmp" >/dev/null 2>&1
    return 1
  fi
  return 0
}

# bgr_lstart <pid> — print the start time of a live process, whitespace
# normalised; nothing when the process does not exist.
bgr_lstart() {
  LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | awk 'NF { $1 = $1; print; exit }'
}

# bgr_comm_base <comm> — the basename of a `ps` comm value, a login shell's
# leading `-` dropped.
bgr_comm_base() {
  local c=${1##*/}
  printf '%s' "${c#-}"
}

# bgr_claude_pid — the claude process this hook runs under: CC_BG_RECLAIM_CLAUDE_PID
# when set, else the first of $PPID and up to seven of its ancestors whose
# executable name is `claude`. Prints nothing when none is found.
bgr_claude_pid() {
  local p=$PPID i=0 line pp comm
  if [ -n "${CC_BG_RECLAIM_CLAUDE_PID:-}" ]; then
    case "$CC_BG_RECLAIM_CLAUDE_PID" in *[!0-9]*) return 0 ;; esac
    printf '%s' "$CC_BG_RECLAIM_CLAUDE_PID"
    return 0
  fi
  while [ "$i" -lt 8 ]; do
    case "$p" in ''|*[!0-9]*|0|1) return 0 ;; esac
    line=$(LC_ALL=C ps -o ppid=,comm= -p "$p" 2>/dev/null) || return 0
    [ -n "$line" ] || return 0
    pp=$(printf '%s' "$line" | awk '{ print $1; exit }')
    comm=$(printf '%s' "$line" | awk '{ $1 = ""; sub(/^ +/, ""); print; exit }')
    if [ "$(bgr_comm_base "$comm")" = claude ]; then
      printf '%s' "$p"
      return 0
    fi
    p=$pp
    i=$((i + 1))
  done
  return 0
}

# bgr_register_claude <pid> — record the claude with its start time; 1 when it
# is not alive.
bgr_register_claude() {
  local st
  st=$(bgr_lstart "$1")
  [ -n "$st" ] || return 1
  if [ -f "$BGR_DIR/claudes/$1" ] \
     && [ "$(cut -f2 "$BGR_DIR/claudes/$1" 2>/dev/null)" = "$st" ]; then
    return 0
  fi
  bgr_write "$BGR_DIR/claudes/$1" "$1	$st"
}

# bgr_alive_as <pid> <lstart> — 0 when <pid> is a number naming a live process
# that started then.
bgr_alive_as() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ -n "$2" ] && [ "$(bgr_lstart "$1")" = "$2" ]
}

# bgr_lock_alive — 0 when watch.lock/ belongs to a live holder: the watcher its
# `pid` file names when that file exists; else the hook its `owner` file names,
# which is starting the watcher; else, with neither file, a lock made less than
# a minute ago whose maker has not written yet. A dead `pid` is dead whatever
# `owner` says, and an empty lock older than that was left by a maker that died
# between `mkdir` and its first write.
bgr_lock_alive() {
  local l="$BGR_DIR/watch.lock" f
  [ -d "$l" ] || return 1
  for f in pid owner; do
    if [ -f "$l/$f" ]; then
      bgr_alive_as "$(cut -f1 "$l/$f" 2>/dev/null)" "$(cut -f2 "$l/$f" 2>/dev/null)"
      return
    fi
  done
  [ -z "$(find "$l" -maxdepth 0 -mmin +1 2>/dev/null)" ]
}

# bgr_ensure_watch — start the watcher unless a live one holds the lock. The
# lock is taken with `mkdir`; a dead lock is moved aside with `mv` first, so
# only one caller removes it.
bgr_ensure_watch() {
  local me_st wpid wst
  if [ -d "$BGR_DIR/watch.lock" ]; then
    bgr_lock_alive && return 0
    mv "$BGR_DIR/watch.lock" "$BGR_DIR/.watch.lock.stale.$$" >/dev/null 2>&1 || return 0
    rm -rf "$BGR_DIR/.watch.lock.stale.$$" >/dev/null 2>&1
  fi
  (umask 077; mkdir "$BGR_DIR/watch.lock") >/dev/null 2>&1 || return 0
  me_st=$(bgr_lstart "$$")
  bgr_write "$BGR_DIR/watch.lock/owner" "$$	$me_st" || true
  # `set -m` gives the watcher its own process group, so nothing that signals
  # the hook's group reaches it; `nohup` keeps it through a hangup.
  wpid=$( (set -m; CC_BG_RECLAIM_DIR=$BGR_DIR nohup bash "$BGR_LIB_DIR/watch.sh" \
            </dev/null >/dev/null 2>&1 & printf '%s' "$!") 2>/dev/null )
  case "$wpid" in
    ''|*[!0-9]*)
      rm -rf "$BGR_DIR/watch.lock" >/dev/null 2>&1
      return 0
      ;;
  esac
  wst=$(bgr_lstart "$wpid")
  [ -n "$wst" ] && bgr_write "$BGR_DIR/watch.lock/pid" "${wpid}	${wst}"
  return 0
}

# bgr_has_work <claude> — 0 when the claude has a tracked process, or a live
# direct child shaped like a Bash tool shell the watcher has not seen yet.
bgr_has_work() {
  local c=$1
  if cat "$BGR_DIR"/procs/* 2>/dev/null | awk -F'\t' -v c="$c" '$3 == c { f = 1 } END { exit !f }'; then
    return 0
  fi
  LC_ALL=C ps -A -ww -o ppid=,args= 2>/dev/null | awk -v c="$c" '
    $1 == c {
      i = index($0, " -c ")
      if (i > 0 && index(substr($0, i), "/shell-snapshots/snapshot-") > 0) { f = 1 }
    }
    END { exit !f }'
}

# bgr_claim <claude> <kinds> — move each pending event whose kind is in
# <kinds> (`warn`, or `warn reclaim`) to delivered/ and print it; an event
# another caller moved first is skipped. Event names are
# `<epoch>-<seq>-<kind>-<pid>`, so a glob lists them oldest first.
bgr_claim() {
  local c=$1 kinds=$2 pend dlv f n k
  pend="$BGR_DIR/events/$c/pending"
  dlv="$BGR_DIR/events/$c/delivered"
  [ -d "$pend" ] || return 0
  (umask 077; mkdir -p "$dlv") >/dev/null 2>&1 || return 0
  for f in "$pend"/*; do
    [ -f "$f" ] || continue
    n=${f##*/}
    k=${n#*-*-}
    k=${k%%-*}
    case " $kinds " in *" $k "*) ;; *) continue ;; esac
    mv "$f" "$dlv/$n" >/dev/null 2>&1 || continue
    cat "$dlv/$n" 2>/dev/null
  done
  return 0
}

# BGR_AWK_SECS — an awk function, `secs(v)`, reading a `ps` time or elapsed
# time `[dd-][hh:]mm:ss[.ss]` as whole seconds.
BGR_AWK_SECS='
    function secs(v,   d, n, a, s) {
      d = 0
      if (index(v, "-") > 0) { d = substr(v, 1, index(v, "-") - 1); v = substr(v, index(v, "-") + 1) }
      n = split(v, a, ":"); s = 0
      if (n == 3) s = a[1] * 3600 + a[2] * 60 + a[3]
      else if (n == 2) s = a[1] * 60 + a[2]
      else s = a[1]
      return int(d * 86400 + s)
    }'

# bgr_cpu_sec <pid> — the CPU time the process has used, in whole seconds;
# nothing when it does not exist.
bgr_cpu_sec() {
  case "$1" in ''|*[!0-9]*) return 0 ;; esac
  LC_ALL=C ps -o time= -p "$1" 2>/dev/null | awk "$BGR_AWK_SECS"'
    NF { print secs($1); exit }'
}

# bgr_fmt_dur <seconds> — `h:mm:ss`, or `m:ss` under an hour.
bgr_fmt_dur() {
  awk -v s="$1" 'BEGIN {
    s = int(s); h = int(s / 3600); m = int((s % 3600) / 60); x = s % 60
    if (h > 0) printf "%d:%02d:%02d", h, m, x; else printf "%d:%02d", m, x }'
}

# bgr_fmt_limit <seconds> — a limit as minutes when whole, else seconds.
bgr_fmt_limit() {
  awk -v s="$1" 'BEGIN { s = int(s); if (s % 60 == 0) printf "%d min", s / 60; else printf "%d s", s }'
}

# bgr_fmt_utc <epoch> — `YYYY-MM-DDTHH:MM:SSZ`, computed in awk because `date`
# formats an epoch differently on BSD and GNU.
bgr_fmt_utc() {
  awk -v t="$1" 'BEGIN {
    t = int(t); d = int(t / 86400); r = t - d * 86400
    z = d + 719468; era = int(z / 146097); doe = z - era * 146097
    yoe = int((doe - int(doe / 1460) + int(doe / 36524) - int(doe / 146096)) / 365)
    y = yoe + era * 400; doy = doe - (365 * yoe + int(yoe / 4) - int(yoe / 100))
    mp = int((5 * doy + 2) / 153); dd = doy - int((153 * mp + 2) / 5) + 1
    mm = (mp < 10) ? mp + 3 : mp - 9; if (mm <= 2) y++
    printf "%04d-%02d-%02dT%02d:%02d:%02dZ", y, mm, dd, int(r / 3600), int((r % 3600) / 60), r % 60 }'
}

# bgr_list <claude|""> <head> — the tracked processes of one claude (all when
# empty), highest CPU first, one line each: pid, CPU, limit, elapsed, state,
# command cut to <head> characters.
bgr_list() {
  local c=$1 head=$2 now
  now=$(date +%s)
  {
    LC_ALL=C ps -A -o pid=,time=,etime= 2>/dev/null | awk '{ print "P\t" $1 "\t" $2 "\t" $3 }'
    cat "$BGR_DIR"/procs/* 2>/dev/null | awk '{ print "T\t" $0 }'
  } | awk -F'\t' -v c="$c" -v head="$head" -v now="$now" "$BGR_AWK_SECS"'
    function dur(s,   h, m, x) {
      h = int(s / 3600); m = int((s % 3600) / 60); x = s % 60
      if (h > 0) return sprintf("%d:%02d:%02d", h, m, x)
      return sprintf("%d:%02d", m, x)
    }
    function lim(s) { if (s % 60 == 0) return sprintf("%d min", s / 60); return sprintf("%d s", s) }
    $1 == "P" { cpu[$2] = secs($3); et[$2] = secs($4); next }
    $1 == "T" {
      if ($2 !~ /^[0-9]+$/ || $5 !~ /^[0-9]+$/) next
      if (c != "" && $4 != c) next
      if (!($2 in cpu)) next
      st = ($7 == "-") ? "running" : sprintf("over its limit, terminated in %d s unless raised", ($7 > now) ? $7 - now : 0)
      cmd = $9; if (length(cmd) > head) cmd = substr(cmd, 1, head) "..."
      printf "%d\t%s\n", cpu[$2], sprintf("pid %s · cpu %s / limit %s · elapsed %s · %s · %s", $2, dur(cpu[$2]), lim($5), dur(et[$2]), st, cmd)
    }' | sort -t "$(printf '\t')" -k1,1nr | cut -f2-
}
