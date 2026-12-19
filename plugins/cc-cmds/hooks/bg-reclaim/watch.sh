#!/usr/bin/env bash
#
# bg-reclaim/watch.sh — the watcher of the background task reclaim hook. One
# runs per state directory; `lib.sh`'s `bgr_ensure_watch` starts it detached
# (`set -m` + `nohup`) and it ends by itself when no registered claude is alive
# and nothing is tracked.
#
# THE CONTRACT THIS FILE IMPLEMENTS IS WRITTEN DOWN IN ../README.md, section
# "The background task reclaim hook".
#
# ONE CYCLE, every CC_BG_RECLAIM_POLL_SEC seconds:
#   1. read `ps -A` once for pid, ppid, pgid, CPU time, elapsed time and the
#      command line, once for the executable name and once for the start time;
#   2. drop a registered claude that is gone or whose start time changed;
#   3. track every direct child of a registered claude that is a Bash tool
#      shell — executable `zsh`, `bash` or `sh`, and `/shell-snapshots/snapshot-`
#      after ` -c ` in its command line — and every process whose parent is
#      tracked, except an executable named `claude` (with its subtree) and this
#      watcher's own children. A tracked process stays tracked while its pid
#      and start time hold, also after its parent becomes 1;
#   4. compare each tracked process's CPU time with its limit: over it, the
#      first time, write a warning event and set a deadline (now + grace); past
#      the deadline and still over the limit, reclaim it; under a raised limit,
#      clear the warning and the deadline; over a limit changed since the last
#      cycle, warn again with a new deadline;
#   5. reclaim: check the start time again, then TERM — the job shell's process
#      group when the process is in the group its job shell leads, else the
#      process alone — and KILL the same scope after 5 seconds if it is still
#      there; then write a reclaim event.
#
# WHY `set -uo pipefail` AND NOT `-e`: a failed read or write of one record must
# not end the watcher, which would leave every other process unwatched. Every
# path is silent; the watcher's output is the state directory.
set -uo pipefail
shopt -s nullglob

if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi

# shellcheck source=./lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh" || exit 0
bgr_init || exit 0

ME=$$
ME_ST=$(bgr_lstart "$ME")
CTL="$BGR_LIB_DIR/ctl.sh"
SEQ=0
T=$(mktemp -d "${TMPDIR:-/tmp}/cc-bg-reclaim-watch.XXXXXX" 2>/dev/null) || exit 0
trap 'rm -rf "$T"' EXIT
trap 'exit 0' TERM INT

# The hook that started this watcher writes its pid file right after the
# start; writing it here as well covers a hook killed in between.
if [ -d "$BGR_DIR/watch.lock" ] && [ ! -f "$BGR_DIR/watch.lock/pid" ]; then
  bgr_write "$BGR_DIR/watch.lock/pid" "${ME}	${ME_ST}" || true
fi

# owns_lock — 0 while watch.lock/pid names this watcher.
owns_lock() {
  [ "$(cut -f1 "$BGR_DIR/watch.lock/pid" 2>/dev/null)" = "$ME" ] \
    && [ "$(cut -f2 "$BGR_DIR/watch.lock/pid" 2>/dev/null)" = "$ME_ST" ]
}

# event <claude> <kind> <pid> <text> — one event file, written beside pending/
# and moved in, so a reader never sees half of one.
event() {
  local d="$BGR_DIR/events/$1" n
  (umask 077; mkdir -p "$d/pending") >/dev/null 2>&1 || return 0
  SEQ=$((SEQ + 1))
  n="$(date +%s)-$(printf '%06d' "$SEQ")-$2-$3"
  bgr_write "$d/.$n" "$4" || return 0
  mv -f "$d/.$n" "$d/pending/$n" >/dev/null 2>&1 || rm -f "$d/.$n" >/dev/null 2>&1
}

# cycle — one pass; 1 when there is nothing left to watch.
cycle() {
  local now line kind pid st claude lim grp dl root cpu cmd pg scope sent alive i
  now=$(date +%s)
  LC_ALL=C ps -A -ww -o pid=,ppid=,pgid=,time=,etime=,args= > "$T/ps" 2>/dev/null || return 0
  LC_ALL=C ps -A -o pid=,comm= > "$T/comm" 2>/dev/null || return 0
  LC_ALL=C ps -A -o pid=,lstart= > "$T/lstart" 2>/dev/null || return 0
  cat "$BGR_DIR"/claudes/* > "$T/claudes" 2>/dev/null || : > "$T/claudes"
  cat "$BGR_DIR"/procs/* > "$T/procs" 2>/dev/null || : > "$T/procs"
  cat "$BGR_DIR"/limits/* > "$T/limits" 2>/dev/null || : > "$T/limits"

  # One awk pass joins the three reads with the records and prints:
  #   C <pid>                           a registered claude that is gone
  #   T <pid> <st> <claude> <lim> <grp> <deadline> <root> <cmd>   the new table
  #   W <pid> <claude> <cpu> <lim> <deadline> <root> <cmd>        warn now
  #   R <pid> <st> <claude> <cpu> <lim> <grp> <pgid> <root> <cmd> reclaim now
  #   L <pid>                           a raised limit whose process is gone
  awk -F'\t' -v me="$ME" -v now="$now" -v grace="$BGR_GRACE_SEC" \
      -v defl="$BGR_DEFAULT_CPU_SEC" -v maxl="$BGR_MAX_CPU_SEC" "$BGR_AWK_SECS"'
    function base(c) { sub(/.*\//, "", c); sub(/^-/, "", c); return c }
    function clean(s) { gsub(/[\t\r\n]/, " ", s); return s }
    # The limit a job shell command line asks for with CC_BG_CPU_LIMIT=<n>[m|h];
    # no marker, 0 or a malformed value gives the default, more than the
    # maximum gives the maximum.
    function marker(a,   i, r, n, u, nx) {
      i = index(a, "CC_BG_CPU_LIMIT=")
      if (i == 0) return defl
      r = substr(a, i + 16)
      if (!match(r, /^[0-9]+/)) return defl
      n = substr(r, 1, RLENGTH) + 0; r = substr(r, RLENGTH + 1)
      u = substr(r, 1, 1)
      if (u == "m" || u == "h") { r = substr(r, 2) } else { u = "m" }
      nx = substr(r, 1, 1)
      if (nx ~ /[A-Za-z0-9_.]/) return defl
      if (n <= 0) return defl
      n = (u == "h") ? n * 3600 : n * 60
      return (n > maxl) ? maxl : n
    }
    # The original command of a Bash tool shell: the text after `eval '"'"'`,
    # without the trailer the harness appends; the whole line otherwise.
    function jobcmd(a,   i, j) {
      i = index(a, "eval '"'"'")
      if (i == 0) return a
      a = substr(a, i + 6)
      j = index(a, "'"'"' < /dev/null")
      if (j > 0) a = substr(a, 1, j - 1)
      return a
    }
    # The three `ps` reads are blank-separated, not tab-separated, and `ps -A`
    # pads the last column with trailing blanks, which are dropped here so a
    # start time reads the same as the hook'"'"'s `ps -p` read of it.
    FILENAME == ARGV[1] || FILENAME == ARGV[2] {
      line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line)
      p = line; sub(/[ \t].*$/, "", p)
      r = line; if (!sub(/^[^ \t]+[ \t]+/, "", r)) r = ""
      if (FILENAME == ARGV[1]) { gsub(/[ \t]+/, " ", r); lst[p] = r } else { cm[p] = base(r) }
      next
    }
    FILENAME == ARGV[3] {
      line = $0; sub(/^[ \t]+/, "", line); sub(/[ \t]+$/, "", line)
      split(line, w, /[ \t]+/)
      p = w[1]; pp[p] = w[2]; pg[p] = w[3]; cpu[p] = secs(w[4])
      a = line
      for (k = 1; k <= 5; k++) { if (!sub(/^[^ \t]+[ \t]+/, "", a)) a = "" }
      args[p] = clean(a); order[++np] = p
      next
    }
    # A record whose key, pid or group field is not a number is skipped: those
    # fields become paths the shell removes and targets it signals.
    FILENAME == ARGV[4] {
      if ($1 !~ /^[0-9]+$/) next
      if (lst[$1] != "" && lst[$1] == $2) live[$1] = 1; else print "C\t" $1
      next
    }
    FILENAME == ARGV[5] {
      if ($1 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/ || $4 !~ /^[0-9]+$/ || $7 !~ /^[0-9]+$/) next
      if ($5 != "-" && $5 !~ /^[0-9]+$/) next
      if ($6 != "-" && $6 !~ /^[0-9]+$/) next
      if (lst[$1] == "" || lst[$1] != $2) next
      tr[$1] = 1; tst[$1] = $2; tcl[$1] = $3; tli[$1] = $4; tgr[$1] = $5
      tdl[$1] = $6; tro[$1] = $7; tcm[$1] = $8
      next
    }
    FILENAME == ARGV[6] {
      if ($1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/) next
      if (lst[$1] != "" && lst[$1] == $3) { ov[$1] = $2 } else { print "L\t" $1 }
      next
    }
    END {
      # Membership is tested with `in` throughout: a plain `tr[x]` or `live[x]`
      # read would add x to the array, and `for (p in tr)` and the claude count
      # below would then take in every process `ps` listed.
      # New job shells.
      for (i = 1; i <= np; i++) {
        p = order[i]
        if ((p in tr) || !(pp[p] in live)) continue
        b = cm[p]
        if (b != "zsh" && b != "bash" && b != "sh") continue
        a = args[p]; k = index(a, " -c ")
        if (k == 0 || index(substr(a, k), "/shell-snapshots/snapshot-") == 0) continue
        tr[p] = 1; tst[p] = lst[p]; tcl[p] = pp[p]; tli[p] = marker(a)
        tgr[p] = (pg[p] == p) ? p : "-"; tdl[p] = "-"; tro[p] = p
        tcm[p] = substr(jobcmd(a), 1, 200)
      }
      # Descendants, to a fixed point: `ps` lists a child before its parent
      # when the pid space wrapped.
      do {
        added = 0
        for (i = 1; i <= np; i++) {
          p = order[i]
          if ((p in tr) || !(pp[p] in tr)) continue
          if (p == me || pp[p] == me || cm[p] == "claude") continue
          q = pp[p]
          tr[p] = 1; tst[p] = lst[p]; tcl[p] = tcl[q]; tli[p] = tli[q]
          tgr[p] = tgr[q]; tdl[p] = "-"; tro[p] = tro[q]
          tcm[p] = substr(args[p], 1, 200); added = 1
        }
      } while (added)
      nt = 0
      for (p in tr) {
        if (!(p in cpu)) continue
        nt++
        lim = (p in ov) ? ov[p] : tli[p]
        dl = tdl[p]; c = cpu[p]
        # A limit changed since the last cycle (a raise the process has
        # already used up by the time it is read) starts over: a new warning
        # and a new deadline, never the old deadline without a warning.
        if (c < lim) { dl = "-" }
        else if (dl == "-" || lim + 0 != tli[p] + 0) {
          dl = now + grace
          print "W\t" p "\t" tcl[p] "\t" c "\t" lim "\t" dl "\t" tro[p] "\t" tcm[p]
        } else if (now >= dl) {
          # The group is signalled only when it is the one the job shell leads
          # and is neither this watcher'"'"'s group nor the claude'"'"'s.
          g = tgr[p]
          sc = (g != "-" && g == pg[p] && g + 0 > 1 && g != pg[me] && g != pg[tcl[p]]) ? "group" : "pid"
          print "R\t" p "\t" tst[p] "\t" tcl[p] "\t" c "\t" lim "\t" g "\t" sc "\t" tro[p] "\t" tcm[p]
        }
        print "T\t" p "\t" tst[p] "\t" tcl[p] "\t" lim "\t" tgr[p] "\t" dl "\t" tro[p] "\t" tcm[p]
      }
      nc = 0
      for (p in live) nc++
      print "N\t" nc "\t" nt
    }' "$T/lstart" "$T/comm" "$T/ps" "$T/claudes" "$T/procs" "$T/limits" > "$T/out" 2>/dev/null || return 0

  # Registered claudes that are gone, with their turn, waiter and events.
  while IFS="$(printf '\t')" read -r kind pid _; do
    case "$kind" in
      C) rm -rf "$BGR_DIR/claudes/$pid" "$BGR_DIR/turn/$pid" "$BGR_DIR/waiter/$pid" \
           "$BGR_DIR/events/$pid" >/dev/null 2>&1 ;;
      L) rm -f "$BGR_DIR/limits/$pid" >/dev/null 2>&1 ;;
    esac
  done < "$T/out"

  # The table: rewrite every live record, drop the rest.
  : > "$T/keep"
  while IFS= read -r line; do
    case "$line" in T"	"*) ;; *) continue ;; esac
    pid=$(printf '%s' "$line" | cut -f2)
    printf '%s\n' "$pid" >> "$T/keep"
    bgr_write "$BGR_DIR/procs/$pid" "${line#T	}" || true
  done < "$T/out"
  for f in "$BGR_DIR"/procs/*; do
    grep -qx -F -- "${f##*/}" "$T/keep" 2>/dev/null || rm -f "$f" >/dev/null 2>&1
  done

  # Warnings.
  while IFS="$(printf '\t')" read -r kind pid claude cpu lim dl root cmd; do
    [ "$kind" = W ] || continue
    event "$claude" warn "$pid" "[cc-bg-reclaim] CPU limit reached: pid $pid (job shell $root) has used $(bgr_fmt_dur "$cpu") of CPU; its limit is $(bgr_fmt_limit "$lim"). It will be terminated at $(bgr_fmt_utc "$dl") (in $(bgr_fmt_dur "$BGR_GRACE_SEC")) unless it ends or its limit is raised.
Command: ${cmd:0:120}
If it is no longer needed: kill $pid
To keep it running, give it a new total limit above the CPU it has used: bash $CTL extend $pid <total minutes>"
  done < "$T/out"

  # Reclaims: TERM every target first, then wait once and KILL what is left.
  : > "$T/sent"
  while IFS="$(printf '\t')" read -r kind pid st claude cpu lim grp scope root cmd; do
    [ "$kind" = R ] || continue
    bgr_alive_as "$pid" "$st" || continue
    if [ "$scope" = group ]; then
      kill -TERM -- "-$grp" >/dev/null 2>&1 || kill -TERM "$pid" >/dev/null 2>&1
    else
      kill -TERM "$pid" >/dev/null 2>&1
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$st" "$claude" "$cpu" "$lim" "$grp" "$scope" "$root" "$cmd" >> "$T/sent"
  done < "$T/out"
  if [ -s "$T/sent" ]; then
    i=0
    while [ "$i" -lt $((BGR_KILL_WAIT_SEC * 4)) ]; do
      alive=0
      while IFS="$(printf '\t')" read -r pid st _; do
        bgr_alive_as "$pid" "$st" && alive=1
      done < "$T/sent"
      [ "$alive" = 1 ] || break
      sleep 0.25
      i=$((i + 1))
    done
    while IFS="$(printf '\t')" read -r pid st claude cpu lim grp scope root cmd; do
      sent=TERM
      if bgr_alive_as "$pid" "$st"; then
        sent="TERM, then KILL"
        if [ "$scope" = group ]; then
          kill -KILL -- "-$grp" >/dev/null 2>&1 || kill -KILL "$pid" >/dev/null 2>&1
        else
          kill -KILL "$pid" >/dev/null 2>&1
        fi
      fi
      if [ "$scope" = group ]; then scope="process group $grp"; else scope="the process alone"; fi
      event "$claude" reclaim "$pid" "[cc-bg-reclaim] Terminated pid $pid (job shell $root) after the grace period: it had used $(bgr_fmt_dur "$cpu") of CPU against a limit of $(bgr_fmt_limit "$lim"). Sent $sent to $scope.
Command: ${cmd:0:120}"
    done < "$T/sent"
  fi

  # Nothing left when no registered claude is alive and nothing is tracked.
  ! grep -qx "N	0	0" "$T/out"
}

while :; do
  [ -d "$BGR_DIR" ] || exit 0
  owns_lock || exit 0
  if ! cycle; then
    # Nothing left: release the lock, then look once more for a claude a hook
    # registered meanwhile — that hook saw the lock held and started nobody.
    owns_lock && rm -rf "$BGR_DIR/watch.lock" >/dev/null 2>&1
    set -- "$BGR_DIR"/claudes/*
    [ "$#" -gt 0 ] || exit 0
    (umask 077; mkdir "$BGR_DIR/watch.lock") >/dev/null 2>&1 || exit 0
    bgr_write "$BGR_DIR/watch.lock/pid" "${ME}	${ME_ST}" || exit 0
  fi
  sleep "$BGR_POLL_SEC"
done
