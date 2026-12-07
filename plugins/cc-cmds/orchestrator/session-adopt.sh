#!/usr/bin/env bash
#
# session-adopt.sh — joins a session that was derived from another session (a
# fork, a copy into another account's configuration home) to the runs its
# parent belongs to, and owns the per-index-file mutex that join and the gate's
# own index writers share.
#
# WHO SOURCES THIS. The gate sources it beside `notify-run.sh` so its index
# writers keep calling the same lock. The session-adopt hook and the turn hook
# source it after `notify-run.sh`, which defines the seat guard it requires.
# `notify-run.sh` itself never sources it at the top level: it keeps only this
# file's path and sources it inside a child shell per call, so the watcher and
# the other hooks that source `notify-run.sh` get none of these names.
#
# WHAT THE TOP LEVEL HOLDS. Function definitions only, and every assignment
# inside them is `local`: the gate is sourced into the test harness's shell,
# and a global name here would land there. This file sources nothing.
#
# WHAT A CALL MAY DO. Every failure returns 0 having written nothing more. No
# function writes a byte to stdout or stderr, none calls `exit`, and all of them
# behave the same under a caller's `set -u` and `pipefail`.
#
# Compatibility: bash 3.2 (macOS stock) — no associative arrays, no `mapfile`,
# no case-modification expansions.

cc_index_mtime() {
  # The modification time of a path in epoch seconds, empty when it is gone.
  # The lock below dates an owner-less lockdir with it; the gate keeps its own
  # `gate_mtime` for its other callers.
  [ -e "$1" ] || return 0
  date -u -r "$1" +%s 2>/dev/null || true
}

cc_index_lock() {
  # cc_index_lock <index-file> — a mutex over ONE forward session index file,
  # held by the appender and by the prune's swap. Returns 0 when held, 1 when
  # the caller must go without it.
  #
  # WHY A LOCK AT ALL, when the append side spent a paragraph explaining that it
  # does not take one. The two sides had written down contracts that cannot both
  # be true: the appender said a lost id SELF-HEALS on the session's next gate
  # entry and left the hazard to the prune, while the prune said a lost append
  # is the one failure it is not allowed to have. Its compare-and-swap cannot
  # deliver that — the (size, mtime) pair is re-read BEFORE the `mv`, so an
  # append landing between the comparison and the rename is overwritten by a
  # swap that already decided nothing had moved. Check-then-act with another
  # writer in the gap is not a guarantee, it is a narrow window, and that window
  # has been observed closing TWICE. Once locally while eight other suites were
  # running, which is the reading the issue was filed on and which reads as "make
  # enough load and it reproduces". Then on a CI runner, where by the time this
  # suite reached the assertion the job's other fifteen had been finished for
  # twenty minutes and it was the only thing running. So load OUTSIDE this suite
  # is not what opens it. Load inside is — the case runs a writer against the
  # reaper on purpose, and without a concurrent writer there is no window at all,
  # because check-then-act with nobody in the gap does nothing.
  #
  # `mkdir` because it is atomic on every filesystem this runs on and needs no
  # external tool, the same reason the settings mutex uses it. The lock is PER
  # INDEX FILE, not over the directory: two sessions appending to their own
  # indexes have no reason to wait on each other, and the prune walks files one
  # at a time anyway.
  #
  # THE BUDGET IS DELIBERATELY SHORT. The appender runs on every gate entry —
  # over 875 times in the busiest run measured — so the thing that must not
  # happen is a gate entry stalling behind a reaper. Twenty sleeps of 50ms
  # across twenty-one `mkdir` attempts hold the wait to about a second — about,
  # because `sleep` is a floor rather than a ceiling and the attempts fork. A
  # caller that times out is expected to skip its
  # write rather than force it: that is exactly the self-healing the append side
  # already documented, and it is now the ONLY path that skips, instead of being
  # a property invoked to excuse a race.
  #
  # THAT BUDGET IS PER INDEX FILE, not per cycle, and the prune walks every file
  # in the directory. A cycle that meets N locked indexes waits about N seconds,
  # and nothing caps the total. At this tree's scale the prune runs on a sparse
  # cadence and meets contention almost never, so the sum has not been worth
  # bounding; a tree with many actively-appended session indexes would have to
  # revisit it.
  #
  # A LOCK THAT OUTLIVES ITS HOLDER EXPIRES, and leaving that out would have been
  # worse here than anywhere else in this file. The settings mutex can refuse
  # forever and stay safe, because a caller that cannot take it returns its
  # previous answer; a caller that cannot take THIS one skips its write. A
  # lockdir left behind by a process killed between the `mkdir` and the release
  # would therefore switch off this session's index updates permanently and the
  # prune's pass over that file with them, with no symptom anywhere. The reap
  # lock already had to learn this and the shape is copied from it: an owner line
  # written straight after the `mkdir`, the directory's own mtime as the fallback
  # when that line cannot be read, and a threshold that decides both.
  #
  # SIXTY SECONDS, against a critical section measured in milliseconds — one
  # file's scan and rename, or one `grep` and one `printf`. Four orders of
  # magnitude of headroom is what keeps the expiry from ever reaching a live
  # holder, and the reap lock's fifteen minutes would be the wrong number for
  # the same reason in the other direction: this path runs on every gate entry.
  local lockdir="$1.lock" waited=0 owner ots now dead
  while ! mkdir "$lockdir" 2>/dev/null; do
    waited=$(( waited + 1 ))
    if [ "$waited" -gt 20 ]; then
      owner=$(cat "$lockdir/owner" 2>/dev/null || true)
      ots=$(printf '%s' "$owner" | sed -n 's/^[0-9][0-9]*[[:space:]][[:space:]]*\([0-9][0-9]*\)$/\1/p')
      [ -n "$ots" ] || ots=$(cc_index_mtime "$lockdir")
      # "THE LOCK IS GONE" AND "THE LOCK CANNOT BE DATED" ARE DIFFERENT EVENTS
      # and used to fall down the same branch. If the holder releases between
      # the last failed `mkdir` and the `cat` above, the owner line is
      # unreadable AND the directory has no mtime, so both reads come back
      # empty — and giving up there skips a write against a lock that is not
      # there any more. One attempt separates them: it succeeds exactly when the
      # lock is gone, and fails exactly when the lock is present but undateable,
      # which is the case that must still give up.
      if [ -z "$ots" ]; then
        mkdir "$lockdir" 2>/dev/null || return 1
        break
      fi
      now=$(date -u +%s)
      [ $((now - ots)) -ge 60 ] || return 1
      # THE STEAL IS A RENAME, so exactly one waiter wins it. `rm -rf` and then
      # `mkdir` lets two waiters that timed out together both believe they hold
      # the lock: the second `rm -rf` removes the directory the first has just
      # created. A rename names one winner and the losers get ENOENT. Whoever
      # loses the `mkdir` that follows returns 1 and skips this write, which is
      # the same safe direction as any other failure to take the lock.
      dead="$lockdir.dead.$$.$now"
      mv "$lockdir" "$dead" 2>/dev/null || return 1
      rm -rf "$dead" 2>/dev/null || true
      mkdir "$lockdir" 2>/dev/null || return 1
      break
    fi
    sleep 0.05
  done
  printf '%s %s\n' "$$" "$(date -u +%s)" > "$lockdir/owner" 2>/dev/null || true
  return 0
}

cc_index_unlock() {
  # THE RELEASE IS ONE RENAME, the form the reap lock already arrived at. An
  # earlier version of this function used a single `rm -rf`, on the reasoning
  # that not producing an owner-less lock is cheaper than covering one — but
  # `rm -rf` on a directory unlinks the owner line and THEN removes the
  # directory, so that version passed through the very state it claimed not to
  # produce, on every ordinary release, and leaned entirely on the mtime
  # fallback it was arguing against.
  #
  # THE DESTINATION CARRIES THE PID AND A TIMESTAMP because `mv` into a
  # directory that already exists moves the source INSIDE it rather than
  # failing. A fixed name would nest retired locks inside one another the first
  # time a pid was reused and a cleanup had failed, and the nested one would
  # never be walked again.
  #
  # THE RETIRED LOCK LANDS IN THE SESSION DIRECTORY, which is not where the reap
  # lock puts its own — that one retires into a place nothing enumerates, so its
  # comment can say no scan walks it. This one does not get to say that: the
  # prune globs this directory every cycle. It is still harmless, because that
  # walk takes `[ -f "$f" ]` and a retired lock is a directory. What it is not
  # is free — an `rm -rf` that keeps failing leaves them to accumulate and the
  # glob grows.
  local dead="$1.lock.dead.$$.$(date -u +%s)"
  if mv "$1.lock" "$dead" 2>/dev/null; then
    rm -rf "$dead" 2>/dev/null || true
  fi
}

cc_session_transcript_ok() {
  # cc_session_transcript_ok <id> <path> — true when <path> may stand for the
  # transcript of session <id>: absolute, its last name exactly `<id>.jsonl`, no
  # whitespace and none of `*`, `?`, `[`, and a regular file that is not a
  # symbolic link. The gate's consumers split `gate_transcript_files` into words
  # and glob nothing, so a path that fails any of these is never written nor
  # handed back.
  local id="${1:-}" p="${2:-}"
  case "$p" in /*) ;; *) return 1 ;; esac
  case "$p" in *[[:space:]]*|*'*'*|*'?'*|*'['*) return 1 ;; esac
  [ -n "$id" ] || return 1
  [ "${p##*/}" = "$id.jsonl" ] || return 1
  if [ -L "$p" ] || [ ! -f "$p" ]; then return 1; fi
  return 0
}

cc_session_adopt_scan() {
  # cc_session_adopt_scan <transcript> — prints the parent candidates one
  # transcript names, one per line, and the line `=subprocess` once per derived
  # row that carries the string value `subprocess`. Candidates are the strings
  # under a top-level `forkedFrom` in the first 200 lines and every string of a
  # row whose top-level values include `derived-from`. Copied lines are read
  # here as well: a copy of a stage's or a shift's session carries its
  # subprocess row only in them, and it must be refused all the same.
  local f="$1"
  { head -n 200 "$f" 2>/dev/null || true; } \
    | { grep -F '"forkedFrom":{' || true; } \
    | { jq -r -R 'fromjson? | .forkedFrom? | .. | strings' 2>/dev/null || true; }
  { grep -F '"derived-from"' "$f" 2>/dev/null || true; } \
    | { jq -r -R 'fromjson? | select(type == "object")
          | select([.[]? | strings] | index("derived-from"))
          | [.. | strings]
          | if index("subprocess") then "=subprocess" else .[] end' 2>/dev/null || true; }
  return 0
}

cc_session_adopt_mark() {
  # cc_session_adopt_mark <cc-cmds dir> <sid> <verdict> — the verdict marker,
  # first line `cc-session-adopt v1`, second the verdict. The directory is made
  # without `-p`: one under a state root that has no `cc-cmds` directory has
  # no run to join either, and the marker is then simply not written.
  local d="$1/session-adopt" tmp
  if [ ! -d "$d" ]; then
    mkdir "$d" 2>/dev/null || [ -d "$d" ] || return 0
  fi
  tmp="$d/.$2.tmp.$$"
  if printf 'cc-session-adopt v1\n%s\n' "$3" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$d/$2" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
  else
    rm -f "$tmp" 2>/dev/null || true
  fi
  return 0
}

cc_session_adopt_append() {
  # cc_session_adopt_append <file> <line> — appends <line> to <file> under the
  # file's index lock unless it is already a whole line there. Returns 1 when
  # the lock could not be taken or the append failed.
  local rc=0
  cc_index_lock "$1" || return 1
  if ! grep -qxF -- "$2" "$1" 2>/dev/null; then
    printf '%s\n' "$2" >> "$1" 2>/dev/null || rc=1
  fi
  cc_index_unlock "$1"
  return "$rc"
}

cc_session_adopt() {
  # cc_session_adopt <sid> <transcript> — when <sid> is a derived session whose
  # parent belongs to a run's lineage, appends <sid> to that run's
  # `session-lineage`, records <transcript> as `session-transcript/<sid>` under
  # the run directory, and appends the run id to the forward index
  # `session/<sid>`. Every judged session gets one marker under
  # `session-adopt/`, and a marker present means the session is not judged
  # again; a session with no derived signal gets none.
  #
  # THE OFF SWITCH COMES FIRST and uses the session banners' value grammar, so
  # an empty or unrecognised value reads as on.
  case "${CC_CMDS_SESSION_ADOPT:-}" in
    0|[Oo][Ff][Ff]|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]) return 0 ;;
  esac
  local sid="${1:-}" tp="${2:-}" st base nfork dir scan line c f level=1
  local visited queue next cands="" rej=0 runs="" rid rd ok=1 tmp
  case "$sid" in ''|*[!A-Za-z0-9-]*) return 0 ;; esac
  cc_session_transcript_ok "$sid" "$tp" || return 0
  st="${XDG_STATE_HOME:-${HOME:-}/.local/state}"
  case "$st" in ''|/.local/state) return 0 ;; esac
  # THE SEAT GUARD. A stage, a shift, a segment session and a boot-time re-entry
  # all carry a marker in their environment and the hooks inherit it; none of
  # them may widen a lineage. Called without the predicate defined, nothing is
  # judged.
  [ "$(type -t cc_caller_is_router 2>/dev/null || true)" = function ] || return 0
  cc_caller_is_router || return 0
  base="$st/cc-cmds"
  if [ -e "$base/session-adopt/$sid" ]; then return 0; fi
  command -v jq >/dev/null 2>&1 || return 0
  # THE CHEAP TEST. A session that is not derived carries no top-level
  # `forkedFrom` in its head, and leaves no marker so it is tested again next
  # turn rather than leaving one file per session behind.
  nfork=$({ head -n 200 "$tp" 2>/dev/null || true; } | { grep -cF '"forkedFrom":{' || true; })
  case "${nfork:-0}" in ''|0) return 0 ;; esac
  dir="${tp%/*}"
  visited=" $sid "
  queue=""
  scan=$(cc_session_adopt_scan "$tp")
  # THE CHAIN. A candidate with no index file of its own may be a derived
  # session too; its transcript beside this one is read the same way. The
  # direct parents are level 1 and the farthest candidate read is eight
  # derivations away; the visited set ends a cycle.
  while :; do
    next=""
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        =subprocess) rej=1; continue ;;
        ''|*[!A-Za-z0-9-]*) continue ;;
      esac
      case "$visited" in *" $line "*) continue ;; esac
      visited="$visited$line "
      cands="$cands $line"
      next="$next $line"
    done <<EOF
$scan
EOF
    [ "$rej" = 0 ] || break
    [ "$level" -lt 8 ] || break
    queue="$next"
    [ -n "$queue" ] || break
    level=$((level + 1))
    scan=""
    for c in $queue; do
      [ ! -f "$base/session/$c" ] || continue
      f="$dir/$c.jsonl"
      cc_session_transcript_ok "$c" "$f" || continue
      scan="$scan
$(cc_session_adopt_scan "$f")"
    done
    [ -n "$scan" ] || break
  done
  if [ "$rej" != 0 ]; then
    cc_session_adopt_mark "$base" "$sid" "rejected subprocess"
    return 0
  fi
  # THE RUNS. The index holds stage sessions as well, so an index line alone
  # chooses nothing: the run is chosen only when the candidate is a whole line
  # of that run's lineage. A finished run is chosen the same way.
  for c in $cands; do
    [ -f "$base/session/$c" ] || continue
    while IFS= read -r rid || [ -n "$rid" ]; do
      case "$rid" in ''|*[!A-Za-z0-9_-]*) continue ;; esac
      case " $runs " in *" $rid "*) continue ;; esac
      rd="$base/run/$rid"
      [ -d "$rd" ] || continue
      grep -qxF -- "$c" "$rd/session-lineage" 2>/dev/null || continue
      runs="$runs $rid"
    done < "$base/session/$c"
  done
  if [ -z "$runs" ]; then
    cc_session_adopt_mark "$base" "$sid" "none"
    return 0
  fi
  # THE WRITES, per run in this order: lineage, transcript record, index. The
  # run directory is never created here; only its `session-transcript`
  # directory is, without `-p`. Any failure leaves the marker unwritten, so the
  # next hook starts over and every append filters its duplicate.
  for rid in $runs; do
    rd="$base/run/$rid"
    if ! cc_session_adopt_append "$rd/session-lineage" "$sid"; then ok=0; continue; fi
    if [ ! -d "$rd/session-transcript" ]; then
      mkdir "$rd/session-transcript" 2>/dev/null || [ -d "$rd/session-transcript" ] || { ok=0; continue; }
    fi
    tmp="$rd/session-transcript/.$sid.tmp.$$"
    if printf '%s\n' "$tp" > "$tmp" 2>/dev/null && mv -f "$tmp" "$rd/session-transcript/$sid" 2>/dev/null; then
      :
    else
      rm -f "$tmp" 2>/dev/null || true
      ok=0
      continue
    fi
    if ! cc_session_adopt_append "$base/session/$sid" "$rid"; then ok=0; continue; fi
  done
  if [ "$ok" = 1 ]; then
    cc_session_adopt_mark "$base" "$sid" "adopted$runs"
  fi
  return 0
}

cc_session_adopt_prune() {
  # cc_session_adopt_prune <cc-cmds dir> — removes the markers whose removal is
  # also the condition for judging the session again. An `adopted` marker goes
  # when none of the run directories it names is left; any other marker goes
  # once it is more than a day old. No marker directory, nothing to do.
  local root="$1" d="$1/session-adopt" f verdict now mt rid keep
  local -a rids
  [ -d "$d" ] || return 0
  now=$(date -u +%s)
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    verdict=$(sed -n '2p' "$f" 2>/dev/null || true)
    case "$verdict" in
      adopted\ *)
        rids=()
        read -r -a rids <<EOF
${verdict#adopted }
EOF
        keep=0
        if [ "${#rids[@]}" -gt 0 ]; then
          for rid in "${rids[@]}"; do
            case "$rid" in ''|*[!A-Za-z0-9_-]*) continue ;; esac
            if [ -d "$root/run/$rid" ]; then keep=1; fi
          done
        fi
        if [ "$keep" = 0 ]; then rm -f "$f" 2>/dev/null || true; fi
        ;;
      *)
        mt=$(cc_index_mtime "$f")
        if [ -n "$mt" ] && [ $((now - mt)) -gt 86400 ]; then
          rm -f "$f" 2>/dev/null || true
        fi
        ;;
    esac
  done
  return 0
}
