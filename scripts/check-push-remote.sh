#!/usr/bin/env bash
# Run `check-push.sh run` for HEAD on a remote Linux host and bring the stamp
# back. scripts/check-push.sh calls this before it takes a place in the host
# queue (its routing, CC_CHECK_PUSH_ROUTE=1); a remote that cannot take the run
# ends 75 and the run goes on here as it always did.
#
# THE REMOTE IS OPTIONAL AND DECLARED PER HOST, NOT IN THE REPOSITORY. The file
# CC_CHECK_PUSH_REMOTE_CONF (default: cc-cmds/check-push-remote under
# ${XDG_CONFIG_HOME:-$HOME/.config}) holds `name=value` lines:
#   host=<ssh destination>   required; user@address or an ssh config alias
#   key=<private key file>   optional; passed to ssh as -i
#   dir=<path on the remote> optional; a clone of this repository whose
#                            `origin` the remote can fetch (default
#                            cc-cmds-check-push, relative to the remote home);
#                            a leading `~/`, or `~` alone, is the remote home
# Without the file, or without `host=`, there is no remote.
#
# WHAT RUNS THERE IS THE SAME COMMAND ON THE SAME COMMIT. HEAD is pushed to the
# remote clone under refs/check-push/<id>, checked out detached in a worktree
# of its own, the base branch is fetched from the remote clone's `origin` (so
# the worktree has a fresh FETCH_HEAD, which an unattended run reads its base
# from), and `bash scripts/check-push.sh run` runs there with this run's TZ,
# CC_PIPELINE_RUN_ID, CC_PIPELINE_STAGE_ID, CHECK_PUSH_SECTIONS,
# CHECK_PUSH_GOALS, CHECK_PUSH_JOBS, CHECK_PUSH_REUSE, CHECK_PUSH_BUDGET_SECS,
# CHECK_PUSH_FAIL_FAST, CHECK_PUSH_BASE_BRANCH, CHECK_PUSH_SATURATION_PERMILLE
# and CC_TEST_SLOTS. TZ is the zone the Makefile pins the tests to: the named
# test-gate sections do not go through make, so without it they would run in the
# remote host's own zone. Its output is passed on unchanged. The base it merges
# with is the one the remote fetched, which may be newer than this worktree's.
#
# THE STAMP COMES BACK ONLY FROM A RUN THAT ENDED 0 THERE. The remote stamp of
# HEAD's tree is copied under this repository's common git directory when it
# names v=2 and this commit, with one more line, `원격=있음`. A head-mode stamp
# (합침=안함) does not replace a merged tree's stamp that is already here, the
# rule a run on this host follows. An unattended run
# deletes this repository's stamp of the tree before the remote run starts, as
# a merged run here does. With CC_PIPELINE_RUN_DIR and CC_PIPELINE_SEGMENT set
# the remote run's verdict file is copied to push-check/<segment>.md of the run
# directory, and a remote run that left none removes it.
#
# THE CAUSE AND RESUME RECORDS TRAVEL WITH AN UNATTENDED RUN. check-push.sh
# keeps, per commit, a cause record (cc-cmds-check-push-cause/<commit>) that
# `check-push.sh cause` counts load and code failures from, and a resume record
# (cc-cmds-check-push-resume/<commit>), both under the common git directory.
# With CC_PIPELINE_RUN_ID set, this repository's two records of HEAD replace the
# remote's before the run (one missing here removes the remote's, so an older
# remote run's is never read), and a record that cannot be sent leaves the run
# here. After a run that reached its end, the remote settles its cause record
# with `check-push.sh cause`, so an attempt cut without its end line is settled
# by the host its pid lived on, and the cause record comes back over this
# repository's (one missing there removes this one). So does the resume record
# after a failure there. A pass there removes the remote's, but this repository's
# stays until the stamp is in place: whatever ends the run before that leaves
# what the commit failed on before. A record that cannot be brought back is said
# in a warning, and the cause count then misses that attempt.
#
# WHAT THE REMOTE DOES NOT TAKE. A run with CHECK_PUSH_BASE (the base may not
# be on the remote) ends 75 before anything is sent.
#
# THE MACOS SECTIONS ARE KEPT BACK. The sections CHECK_PUSH_SECTIONS names out of
# `make -s print-darwin-gate-sections` need macOS, so the remote gets the
# others, and hears which ones were kept back in CC_CHECK_PUSH_KEPT_SECTIONS;
# when there are no others it gets the value as it is, because a run
# that names none may be refused. A list that cannot be read keeps nothing back.
# The moment the remote run starts, and not before, `check-push.sh mac` starts
# beside it with the sections kept back and the commit that was sent: it leaves
# them to the pull request's CI or runs them on this host. An answer for another
# commit is no answer. The two parts are joined here:
#   - both passed: the stamp waits in a temporary file for the macOS part, then
#     takes the sections CI runs into `CI몫절=`, or the ones run here into
#     `맥몫=` with `맥몫베이스=`, `맥몫트리=` and `맥몫합침=`, and that part's
#     doubles into `대역=`. The ones that passed here after failures under load
#     alone join `부하실패=` and get their own `부하 실패 뒤 통과` line. The two
#     parts may have tested different bases
#   - the remote failed: the macOS part is stopped and the remote's code is the
#     run's
#   - the macOS part failed: the remote run still goes to its end, then the
#     failure is recorded with `check-push.sh mac-failed` and there is no stamp
#   - the remote passed and the macOS part ended without a result: there is no
#     stamp, and in an unattended run `check-push.sh mac-cut` puts that end into
#     the cause record after the remote's pass
#   - the remote did not finish: the macOS part is stopped, a failure it already
#     named is recorded, and 75 runs all here
# INT, TERM and HUP first record a failure the macOS part already named, or,
# after a pass there, that it was cut, and then stop both parts.
#
# Exit codes: the remote run's own code when it ran to its end and the macOS
# part, if any, passed or was left to CI; else, after a pass there, that part's:
# 1 failed or without a result, 4 no fresh base, 5 unfinished. 75 when the
# remote could not take the run or did not finish it (no declaration, not
# reachable, push or worktree failed, the connection dropped, or the stamp of a
# passed run could not be brought back). 128 and the signal's number after a
# signal in a run with a macOS part. 2 usage.
#
#   CC_CHECK_PUSH_REMOTE_SSH  the ssh command (default ssh); the self-test
#                             swaps in a double. An unattended run
#                             (CC_PIPELINE_RUN_ID set) ignores it and says so
#   bash scripts/check-push-remote.sh --self-test

set -uo pipefail

CPR_UNAVAILABLE=75
CPR_CAUSE_DIR="cc-cmds-check-push-cause"
CPR_RESUME_DIR="cc-cmds-check-push-resume"
CPR_ENV_NAMES="TZ CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID CHECK_PUSH_SECTIONS CHECK_PUSH_GOALS CHECK_PUSH_JOBS CHECK_PUSH_REUSE CHECK_PUSH_BUDGET_SECS CHECK_PUSH_FAIL_FAST CHECK_PUSH_BASE_BRANCH CHECK_PUSH_SATURATION_PERMILLE CC_TEST_SLOTS"

cpr_say() { printf 'check-push: 원격 — %s\n' "$1" >&2; }

# The value of <name> in the declaration file $1, or nothing.
cpr_conf() {
  awk -v k="$2" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$1" 2>/dev/null
}

# <dir> as a path relative to the remote home when it is written with a leading
# `~`: bash versions differ in whether `printf %q` escapes that character, and
# an escaped one is not the home. `~user` is another home and stays as written.
cpr_home_dir() {
  local d="$1"
  case "$d" in
    '~'|'~/'*)
      d="${d:1}"
      while [ "${d:0:1}" = "/" ]; do d="${d:1}"; done
      d="${d:-.}" ;;
  esac
  printf '%s\n' "$d"
}

# The two comma lists $1 and $2 as one without repeats; 없음 is the empty list,
# in and out.
cpr_union() {
  local it out=""
  for it in $(printf '%s,%s' "$1" "$2" | tr ',' ' '); do
    [ "$it" != "없음" ] || continue
    case ",$out," in *",$it,"*) ;; *) out="${out:+$out,}$it" ;; esac
  done
  printf '%s' "${out:-없음}"
}

# Splits the sections CHECK_PUSH_SECTIONS names into the ones macOS alone can
# run (CPR_MAC) and the others (CPR_REST), comma-joined. A list of macOS
# sections that cannot be read names none.
cpr_split_sections() {
  local named darwin s
  CPR_MAC=""
  CPR_REST=""
  named=$(printf '%s' "${CHECK_PUSH_SECTIONS:-}" | tr ',\n\t' '   ')
  [ -n "${named// /}" ] || return 0
  darwin=$(make -s print-darwin-gate-sections 2>/dev/null | tr ',\n\t' '   ') || darwin=""
  for s in $named; do
    case " $darwin " in
      *" $s "*) case ",$CPR_MAC," in *",$s,"*) ;; *) CPR_MAC="${CPR_MAC:+$CPR_MAC,}$s" ;; esac ;;
      *) CPR_REST="${CPR_REST:+$CPR_REST,}$s" ;;
    esac
  done
}

# Runs the remote command "$@" with its output kept in $1 and passed on without
# the marker lines.
cpr_pipe() {
  local out="$1"
  shift
  "$@" < /dev/null 2>&1 | tee "$out" | grep -v '^check-push-remote: '
}

# --- the macOS part ------------------------------------------------------------
#
# CPR_RPID and CPR_MPID are the two parts while they run, CPR_MRC what the macOS
# part ended with, CPR_RES its result file and CPR_TMPS every temporary file a
# signal has to remove. CPR_HEAD is the commit both parts are for, CPR_PASSED is
# 1 from the remote's pass until the run's own end is settled, and CPR_NOTED 1
# once the macOS part's end is recorded. CPR_LOAD is what cpr_merge found, and
# CPR_BACK 1 once the remote part's attempt is in this repository's cause record.
CPR_LOAD=""
CPR_BACK=""
CPR_HEAD=""
CPR_PASSED=""
CPR_NOTED=""
CPR_MAC=""
CPR_REST=""
CPR_RPID=""
CPR_MPID=""
CPR_MRC=""
CPR_RES=""
CPR_TMPS=()

# check-push.sh's verb $1 on the macOS sections, in this process.
cpr_mac_verb() {
  exec env CC_CHECK_PUSH_MAC_SECTIONS="$CPR_MAC" CC_CHECK_PUSH_MAC_RESULT="$CPR_RES" CC_CHECK_PUSH_MAC_COMMIT="$CPR_HEAD" \
    CC_CHECK_PUSH_MAC_REMOTE="$CPR_BACK" bash "$CPR_TOP/scripts/check-push.sh" "$1" < /dev/null
}

# Waits for the macOS part, if there is one, and takes its exit code.
cpr_mac_wait() {
  [ -n "$CPR_MPID" ] || return 0
  wait "$CPR_MPID"
  CPR_MRC=$?
  CPR_MPID=""
}

# Stops those of the parts $@ that still run; the id of one that ended may be
# another process's by now. The seconds they get cover the ones the macOS part
# gives its own jobs.
cpr_stop() {
  local p run live=""
  run=" $(jobs -rp | tr '\n' ' ') "
  for p in "$@"; do
    case "$run" in *" $p "*) live="$live $p" ;; esac
  done
  # shellcheck disable=SC2086
  tt_pool_stop $(($(tt_stop_grace) + 30)) $live
}

cpr_mac_stop() {
  [ -n "$CPR_MPID" ] || return 0
  cpr_stop "$CPR_MPID"
  cpr_mac_wait 2>/dev/null
}

cpr_drop_tmps() {
  [ "${#CPR_TMPS[@]}" = 0 ] || rm -f "${CPR_TMPS[@]}"
  CPR_TMPS=()
}

# The sections the macOS part's result names as failed, or nothing.
cpr_mac_failed() {
  [ -n "$CPR_RES" ] && [ "$(cpr_conf "$CPR_RES" 커밋)" = "$CPR_HEAD" ] || return 0
  cpr_conf "$CPR_RES" 실패절
}

# Records, once, what the macOS part ended with: the failure it named, or, after
# a pass there in an unattended run, that it came to no result. The verb ignores
# the signals: one sent to the whole process group would end it before it wrote,
# and this shell takes that signal once the verb is done.
cpr_mac_note() {
  [ -z "$CPR_NOTED" ] || return 0
  if [ -n "$(cpr_mac_failed)" ]; then
    CPR_NOTED=1
    (trap '' INT TERM HUP; cpr_mac_verb mac-failed)
  elif [ -n "$CPR_PASSED" ] && [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    CPR_NOTED=1
    (trap '' INT TERM HUP; cpr_mac_verb mac-cut)
  fi
}

# Ends the run on a signal with exit code $1, leaving neither part behind. What
# there is to record goes first: who sent the signal may kill this shell before
# the parts have stopped.
cpr_signal() {
  local p
  trap '' INT TERM HUP
  cpr_mac_note
  # shellcheck disable=SC2086
  cpr_stop $CPR_RPID $CPR_MPID
  for p in $CPR_RPID $CPR_MPID; do wait "$p" 2>/dev/null; done
  cpr_drop_tmps
  exit "$1"
}

# 0 when the macOS part passed or was left to CI. Otherwise the code this run
# ends with, and that end is recorded; it comes after the remote's records are
# back, which would replace what is recorded here.
cpr_mac_end() {
  local share="" failed
  failed=$(cpr_mac_failed)
  [ "$(cpr_conf "$CPR_RES" 커밋)" != "$CPR_HEAD" ] || share=$(cpr_conf "$CPR_RES" 몫)
  case "$CPR_MRC" in
    0)
      [ "$share" != CI ] || return 0
      if [ "$share" = "로컬" ] && [ -n "$(cpr_conf "$CPR_RES" 트리)" ] && [ -z "$failed" ]; then return 0; fi
      ;;
    1)
      if [ -n "$failed" ]; then
        cpr_mac_note
        return 1
      fi
      ;;
    4|5)
      cpr_say "macOS 절 $CPR_MAC 이 끝나지 않았다(종료 코드 $CPR_MRC) · 도장을 찍지 않는다"
      cpr_mac_note
      return "$CPR_MRC"
      ;;
  esac
  cpr_say "macOS 절 $CPR_MAC 의 결과가 없다(종료 코드 $CPR_MRC) · 도장을 찍지 않는다"
  cpr_mac_note
  return 1
}

# Writes what became of the macOS sections into the remote stamp $1: the ones
# left to CI join CI몫절, the ones run here go into the 맥몫 fields, and those of
# them that passed after failures under load alone join 부하실패. CPR_LOAD gets
# the last ones the remote run did not name itself.
cpr_merge() {
  local f="$1" ln body="" share d ci="" dbl="" lp="" it
  CPR_LOAD=""
  share=$(cpr_conf "$CPR_RES" 몫)
  d=$(cpr_conf "$CPR_RES" 대역)
  while IFS= read -r ln || [ -n "$ln" ]; do
    case "$ln" in
      부하실패=*) lp="${ln#*=}"; continue ;;
      CI몫절=*) ci="${ln#*=}"; continue ;;
      대역=*) dbl="${ln#*=}"; continue ;;
      맥몫=*|맥몫베이스=*|맥몫트리=*|맥몫합침=*) continue ;;
    esac
    body="$body$ln"$'\n'
  done < "$f"
  [ "$share" != CI ] || ci=$(cpr_union "$ci" "$CPR_MAC")
  body="${body}대역=$(cpr_union "$dbl" "$d")"$'\n'
  body="${body}CI몫절=${ci:-없음}"$'\n'
  if [ "$share" != CI ]; then
    body="$body$(printf '맥몫=%s\n맥몫베이스=%s\n맥몫트리=%s\n맥몫합침=%s' "$CPR_MAC" \
      "$(cpr_conf "$CPR_RES" 베이스)" "$(cpr_conf "$CPR_RES" 트리)" "$(cpr_conf "$CPR_RES" 합침)")"$'\n'
    for it in $(cpr_conf "$CPR_RES" 부하실패 | tr ',' ' '); do
      case ",$lp," in *",$it,"*) ;; *) CPR_LOAD="${CPR_LOAD:+$CPR_LOAD,}$it" ;; esac
    done
  fi
  [ -z "$lp$CPR_LOAD" ] || body="${body}부하실패=$(cpr_union "$lp" "$CPR_LOAD")"$'\n'
  printf '%s' "$body" > "$f"
}

cpr_run() {
  local rc
  cpr_run_parts
  rc=$?
  cpr_drop_tmps
  trap - INT TERM HUP
  return "$rc"
}

cpr_run_parts() {
  local conf host key dir ssh_bin head tree gdir id q n v envs="" out rc mark stamp tmp old got="" seg="" vdir="" settle="" rel cmd mrc
  local -a so
  conf="${CC_CHECK_PUSH_REMOTE_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/check-push-remote}"
  [ -f "$conf" ] || return "$CPR_UNAVAILABLE"
  host=$(cpr_conf "$conf" host)
  [ -n "$host" ] || return "$CPR_UNAVAILABLE"
  key=$(cpr_conf "$conf" key)
  dir=$(cpr_conf "$conf" dir)
  dir=$(cpr_home_dir "${dir:-cc-cmds-check-push}")
  ssh_bin="${CC_CHECK_PUSH_REMOTE_SSH:-ssh}"
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    ssh_bin="ssh"
    [ -z "${CC_CHECK_PUSH_REMOTE_SSH:-}" ] || cpr_say "무인 런은 CC_CHECK_PUSH_REMOTE_SSH 를 무시하고 ssh 를 쓴다"
  fi

  if [ -n "${CHECK_PUSH_BASE:-}" ]; then
    cpr_say "CHECK_PUSH_BASE 로 base 를 지정한 실행은 보내지 않는다 · 여기서 돈다"
    return "$CPR_UNAVAILABLE"
  fi
  cpr_split_sections
  if [ -n "$CPR_MAC" ]; then
    # The helpers that stop a process with everything it started.
    # shellcheck source=scripts/test-tree.sh
    if ! . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-tree.sh" || ! CPR_TOP=$(git rev-parse --show-toplevel); then
      cpr_say "macOS 절을 따로 돌릴 준비를 하지 못했다 · 여기서 돈다"
      return "$CPR_UNAVAILABLE"
    fi
  fi

  head=$(git rev-parse --verify --quiet 'HEAD^{commit}') || return "$CPR_UNAVAILABLE"
  tree=$(git rev-parse --verify --quiet "$head^{tree}") || return "$CPR_UNAVAILABLE"
  CPR_HEAD="$head"
  gdir=$(git rev-parse --git-common-dir 2>/dev/null) || return "$CPR_UNAVAILABLE"
  gdir=$(cd "$gdir" 2>/dev/null && pwd -P) || return "$CPR_UNAVAILABLE"

  so=(-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=30 -o ServerAliveCountMax=4 -o StrictHostKeyChecking=accept-new)
  [ -z "$key" ] || so+=(-i "$key")

  q=$(printf '%q' "$dir")
  if ! "$ssh_bin" "${so[@]}" "$host" "git -C $q rev-parse --git-dir" > /dev/null 2>&1; then
    cpr_say "닿지 않거나 레포 사본이 없다 · 여기서 돈다"
    return "$CPR_UNAVAILABLE"
  fi

  id="$head-$$-$(date +%s)"
  if ! GIT_SSH_COMMAND="$(printf '%q ' "$ssh_bin" "${so[@]}")" git push -q "$host:$dir" "$head:refs/check-push/$id" > /dev/null 2>&1; then
    cpr_say "커밋을 보내지 못했다 · 여기서 돈다"
    return "$CPR_UNAVAILABLE"
  fi

  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    for rel in "$CPR_CAUSE_DIR/$head" "$CPR_RESUME_DIR/$head"; do
      if ! cpr_put_record "$ssh_bin" "$host" "$q" "$rel" "$gdir/$rel" "${so[@]}"; then
        cpr_clean "$ssh_bin" "$host" "$q" "$id" "" "${so[@]}"
        cpr_say "기록 ${rel%%/*} 을 보내지 못했다 · 여기서 돈다"
        return "$CPR_UNAVAILABLE"
      fi
    done
    settle="env CC_CHECK_PUSH_KEEP=0 CC_PIPELINE_RUN_ID=$(printf '%q' "$CC_PIPELINE_RUN_ID") bash scripts/check-push.sh cause > /dev/null 2>&1"
  fi

  for n in $CPR_ENV_NAMES; do
    v="${!n:-}"
    # With no other section the named ones go as they are: a run whose head
    # changed gate.sh is refused when it names none.
    if [ "$n" = CHECK_PUSH_SECTIONS ] && [ -n "$CPR_MAC" ] && [ -n "$CPR_REST" ]; then v="$CPR_REST"; fi
    [ -z "$v" ] || envs="$envs $n=$(printf '%q' "$v")"
  done
  # The records sent may name a section kept back; without this the run there
  # would take it for one nothing covers.
  if [ -n "$CPR_MAC" ] && [ -n "$CPR_REST" ]; then
    envs="$envs CC_CHECK_PUSH_KEPT_SECTIONS=$(printf '%q' "$CPR_MAC")"
  fi
  if [ -n "${CC_PIPELINE_RUN_DIR:-}" ] && [ -n "${CC_PIPELINE_SEGMENT:-}" ]; then
    seg="$CC_PIPELINE_SEGMENT"
    vdir="check-push-remote-run/$id"
    envs="$envs CC_PIPELINE_RUN_DIR=\"\$HOME\"/$(printf '%q' "$vdir") CC_PIPELINE_SEGMENT=$(printf '%q' "$seg")"
  fi

  # An unattended run tests a merge, so an older base's pass no longer speaks
  # for this tree, whatever the remote run ends in.
  [ -z "${CC_PIPELINE_RUN_ID:-}" ] || rm -f "$gdir/cc-cmds-check-push/$tree"

  out=$(mktemp "${TMPDIR:-/tmp}/cc-check-push-remote.XXXXXX") || return "$CPR_UNAVAILABLE"
  CPR_TMPS+=("$out")
  if [ -n "$CPR_MAC" ]; then
    CPR_RES=$(mktemp "${TMPDIR:-/tmp}/cc-check-push-remote-mac.XXXXXX") || return "$CPR_UNAVAILABLE"
    # mac-run keeps an unattended run's attempt beside its result.
    CPR_TMPS+=("$CPR_RES" "$CPR_RES.cause")
  fi
  cpr_say "$(printf '%s' "$host" | sed 's/^.*@//') 에서 돈다 (커밋 $head)"
  # The two marker lines tell a run that ended there from a connection that
  # dropped: only a run with its end line has an exit code of its own.
  cmd="
    cd $q || exit 97
    w=\"\$HOME/check-push-remote-wt/$id\"
    mkdir -p \"\$HOME/check-push-remote-wt\" || exit 97
    git worktree add -q --detach \"\$w\" $head || exit 97
    cd \"\$w\" || exit 97
    git fetch -q origin $(printf '%q' "${CHECK_PUSH_BASE_BRANCH:-master}") || exit 97
    printf 'check-push-remote: 시작 %s\n' $id
    env CC_CHECK_PUSH_KEEP=0$envs bash scripts/check-push.sh run
    rc=\$?
    $settle
    printf 'check-push-remote: 끝 %s rc=%s\n' $id \"\$rc\"
  "
  if [ -z "$CPR_MAC" ]; then
    cpr_pipe "$out" "$ssh_bin" "${so[@]}" "$host" "$cmd"
  else
    # Both parts run in the background so that a signal reaches this shell at
    # once, and stops both, instead of after the one in the foreground.
    cpr_say "macOS 절 $CPR_MAC 은 그 옆에서 따로 본다"
    trap 'cpr_signal 130' INT
    trap 'cpr_signal 143' TERM
    trap 'cpr_signal 129' HUP
    cpr_pipe "$out" "$ssh_bin" "${so[@]}" "$host" "$cmd" &
    CPR_RPID=$!
    cpr_mac_verb mac &
    CPR_MPID=$!
    wait "$CPR_RPID"
    CPR_RPID=""
  fi
  mark=$(grep "^check-push-remote: 끝 $id rc=" "$out" | tail -n 1)
  rm -f "$out"
  rc="${mark##*rc=}"
  case "$rc" in
    ''|*[!0-9]*)
      cpr_mac_stop
      # The run here may pass what the macOS part just failed on, and has to
      # know that it did.
      cpr_mac_note
      cpr_clean "$ssh_bin" "$host" "$q" "$id" "$vdir" "${so[@]}"
      cpr_say "실행이 끝까지 가지 못했다 · 여기서 돈다"
      return "$CPR_UNAVAILABLE" ;;
  esac

  # A failure there decides the run, so the macOS part has nothing left to say.
  if [ "$rc" = 0 ]; then CPR_PASSED=1; else cpr_mac_stop; fi

  if [ -n "$settle" ]; then
    # A pass there removed the remote's resume record, and bringing that back
    # would remove this one before the commit has its stamp.
    for rel in "$CPR_CAUSE_DIR/$head" "$CPR_RESUME_DIR/$head"; do
      if [ "$rc" = 0 ] && [ "${rel%%/*}" = "$CPR_RESUME_DIR" ]; then continue; fi
      if cpr_get_record "$ssh_bin" "$host" "$q" "$rel" "$gdir/$rel" "${so[@]}"; then
        [ "${rel%%/*}" != "$CPR_CAUSE_DIR" ] || CPR_BACK=1
      else
        cpr_say "경고 — 기록 ${rel%%/*} 을 가져오지 못했다 · 원인 셈이 이번 원격 시도를 세지 않는다"
      fi
    done
  fi

  if [ -n "$vdir" ]; then
    mkdir -p "$CC_PIPELINE_RUN_DIR/push-check" 2>/dev/null
    tmp="$CC_PIPELINE_RUN_DIR/push-check/.$seg.remote.$$"
    if "$ssh_bin" "${so[@]}" "$host" "cat \"\$HOME\"/$(printf '%q' "$vdir/push-check/$seg.md")" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
      mv -f "$tmp" "$CC_PIPELINE_RUN_DIR/push-check/$seg.md" 2>/dev/null || cpr_say "경고 — 판정 파일을 쓰지 못했다"
    else
      rm -f "$tmp" "$CC_PIPELINE_RUN_DIR/push-check/$seg.md"
    fi
  fi

  if [ "$rc" = 0 ]; then
    mkdir -p "$gdir/cc-cmds-check-push" 2>/dev/null
    stamp="$gdir/cc-cmds-check-push/$tree"
    tmp="$gdir/cc-cmds-check-push/.stamp.remote.$$"
    CPR_TMPS+=("$tmp")
    if "$ssh_bin" "${so[@]}" "$host" "cd $q && cat \"\$(git rev-parse --git-common-dir)/cc-cmds-check-push/$tree\"" > "$tmp" 2>/dev/null \
      && grep -qx 'v=2' "$tmp" && grep -qx "commit=$head" "$tmp"; then
      got=1
    fi
    if [ -n "$got" ] && [ -n "$CPR_MAC" ]; then
      # The remote is done with, so nothing is left there however long the
      # macOS part still takes.
      cpr_clean "$ssh_bin" "$host" "$q" "$id" "$vdir" "${so[@]}"
      [ -z "$CPR_MPID" ] || cpr_say "통과 — macOS 절 $CPR_MAC 이 끝나기를 기다린다"
      cpr_mac_wait
      cpr_mac_end
      mrc=$?
      [ "$mrc" = 0 ] || return "$mrc"
      cpr_merge "$tmp" || got=""
    fi
    if [ -n "$got" ] && printf '원격=있음\n' >> "$tmp"; then
      got=""
      old=""
      [ ! -f "$stamp" ] || old=$(cpr_conf "$stamp" 합침)
      if [ "$(cpr_conf "$tmp" 합침)" = "안함" ] && [ -n "$old" ] && [ "$old" != "안함" ]; then
        rm -f "$tmp"
        got=1
        cpr_say "통과 — 트리 $tree 에는 합친 트리 도장(합침=$old)이 이미 있어 가져온 head 모드 도장으로 바꾸지 않는다"
      elif mv -f "$tmp" "$stamp"; then
        got=1
        cpr_say "통과 — 트리 $tree 의 도장을 가져왔다"
      fi
    else
      got=""
    fi
    if [ -n "$got" ]; then
      CPR_PASSED=""
      [ -z "$settle" ] || rm -f "$gdir/$CPR_RESUME_DIR/$head"
      # The remote run said its own; this is the line for what passed here.
      [ -z "$CPR_LOAD" ] || printf 'check-push: 부하 실패 뒤 통과 — %s\n' "$CPR_LOAD"
    else
      rm -f "$tmp"
      cpr_mac_stop
      # A part that was only cut here needs no record: the run here is the next
      # attempt. A signal until then still records it.
      [ -z "$(cpr_mac_failed)" ] || cpr_mac_note
      cpr_clean "$ssh_bin" "$host" "$q" "$id" "$vdir" "${so[@]}"
      CPR_PASSED=""
      cpr_say "통과했으나 도장을 가져오지 못했다 · 여기서 돈다"
      return "$CPR_UNAVAILABLE"
    fi
  else
    # The macOS part may have failed too before it was stopped.
    cpr_mac_note
  fi
  cpr_clean "$ssh_bin" "$host" "$q" "$id" "$vdir" "${so[@]}"
  return "$rc"
}

# Puts this repository's record $5 on the remote as <its common git
# directory>/$4, or removes the remote's when there is none here. 1 when the
# remote did not take it.
cpr_put_record() {
  local ssh_bin="$1" host="$2" q="$3" rel="$4" f="$5"
  shift 5
  if [ -f "$f" ]; then
    "$ssh_bin" "$@" "$host" "cd $q && g=\$(git rev-parse --git-common-dir) && mkdir -p \"\$g/${rel%/*}\" && cat > \"\$g/$rel\"" < "$f" > /dev/null 2>&1
  else
    "$ssh_bin" "$@" "$host" "cd $q && rm -f \"\$(git rev-parse --git-common-dir)/$rel\"" < /dev/null > /dev/null 2>&1
  fi
}

# Brings the remote's record <its common git directory>/$4 back over this
# repository's $5, or removes $5 when the remote has none. 1 when it could not
# be read, and $5 is then left as it was.
cpr_get_record() {
  local ssh_bin="$1" host="$2" q="$3" rel="$4" f="$5" tmp
  shift 5
  mkdir -p "${f%/*}" 2>/dev/null || return 1
  tmp="${f%/*}/.${f##*/}.remote.$$"
  if ! "$ssh_bin" "$@" "$host" "cd $q && r=\"\$(git rev-parse --git-common-dir)/$rel\" && if [ -f \"\$r\" ]; then echo 있음; cat \"\$r\"; else echo 없음; fi" < /dev/null > "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  case "$(head -n 1 "$tmp")" in
    있음) tail -n +2 "$tmp" > "$tmp.body" && mv -f "$tmp.body" "$f" || { rm -f "$tmp" "$tmp.body"; return 1; } ;;
    없음) rm -f "$f" ;;
    *)    rm -f "$tmp"; return 1 ;;
  esac
  rm -f "$tmp"
}

# Removes what one run left on the remote: its worktree, its ref and its
# verdict directory. A cleanup that fails changes nothing here.
cpr_clean() {
  local ssh_bin="$1" host="$2" q="$3" id="$4" vdir="$5"
  shift 5
  "$ssh_bin" "$@" "$host" "
    git -C $q worktree remove --force \"\$HOME/check-push-remote-wt/$id\"
    git -C $q update-ref -d refs/check-push/$id
    ${vdir:+rm -rf \"\$HOME\"/$(printf '%q' "$vdir")}
  " < /dev/null > /dev/null 2>&1 || true
}

# --- self-test ---------------------------------------------------------------

# The double stands in for ssh and git's transport both: it drops the options,
# then runs the command in a "remote home" of the test's own, so the whole
# exchange runs on this host with no network.
cpr_self_test() {
  local passed=0 failed=0 T self rc out W R th hh v
  ok()  { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
  bad() { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
  check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got「$2」 want「$3」"; fi; }
  has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "「$3」 없음: $2" ;; esac; }
  self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  for v in $(compgen -e); do
    case "$v" in GIT_DIR|GIT_WORK_TREE|GIT_INDEX_FILE|GIT_COMMON_DIR|CC_PIPELINE_*|CHECK_PUSH_*|CC_CHECK_PUSH_*|CC_TEST_SLOT*|MAKEFLAGS|MFLAGS|MAKELEVEL) unset "$v" ;; esac
  done
  T=$(mktemp -d "${TMPDIR:-/tmp}/check-push-remote-selftest.XXXXXX") || return 1
  T=$(cd "$T" && pwd -P)
  mkdir -p "$T/bin" "$T/rhome" "$T/conf"
  sgit() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c init.defaultBranch=master "$@"; }

  # ssh double: `ssh [-o x]... [-i key] <host> <command>` runs the command with
  # HOME set to the remote home; a host named `down` is not reachable. It
  # hands over none of the caller's environment (sshd takes at most what its
  # AcceptEnv names), so a variable the command line does not carry is missing
  # there.
  cat > "$T/bin/ssh" <<EOF
#!/usr/bin/env bash
while [ "\$#" -gt 0 ]; do
  case "\$1" in -o|-i) shift 2 ;; *) break ;; esac
done
host="\$1"; shift
[ "\$host" != down ] || exit 255
cd "$T/rhome" && env -i PATH="\$PATH" HOME="$T/rhome" GIT_CONFIG_GLOBAL=/dev/null bash -c "\$*"
EOF
  chmod +x "$T/bin/ssh"

  # The repository: a check-push.sh double that stamps like the real one (합침
  # is 안함 unless the run is unattended; badv.txt and badcommit.txt each break
  # one line of the stamp), and a Makefile that names two macOS sections. Its
  # mac verb answers as MAC_MODE says and logs to MAC_T, which only a call on
  # this host has; wait.txt names a file the remote run waits for, and hang.txt
  # one it leaves its pid in before it hangs.
  W="$T/w"; R="$T/rhome/cc-cmds-check-push"
  mkdir -p "$W/scripts"
  cat > "$W/scripts/check-push.sh" <<'EOF'
#!/usr/bin/env bash
t=$(git rev-parse 'HEAD^{tree}'); c=$(git rev-parse HEAD)
g=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
if [ "${1:-}" = cause ]; then
  mkdir -p "$g/cc-cmds-check-push-cause" && printf '정리\t%s\n' "${CC_PIPELINE_RUN_ID:-}" >> "$g/cc-cmds-check-push-cause/$c"
  exit 0
fi
s="${CC_CHECK_PUSH_MAC_SECTIONS:-}"
case "${1:-}" in mac*) c="${CC_CHECK_PUSH_MAC_COMMIT:-없음}" ;; esac
put() { printf '몫=%s\n사유=w\n절=%s\n실패절=%s\n베이스=mb\n트리=%s\n합침=합침\n대역=%s\n커밋=%s\n' "$1" "$s" "$2" "$3" "$4" "$c" > "$CC_CHECK_PUSH_MAC_RESULT"; }
case "${1:-}" in
  mac)
    printf 'mac %s\n' "$s" >> "$MAC_T/mac.log"
    case "${MAC_MODE:-ci}" in
      ci) put CI "" mt 없음 ;;
      local) put 로컬 "" mt 없음 ;;
      double) put 로컬 "" mt D1 ;;
      loadpass) put 로컬 "" mt 없음; printf '부하실패=84\n' >> "$CC_CHECK_PUSH_MAC_RESULT" ;;
      fail) put 로컬 "$s" mt 없음; : > "$MAC_T/mac.done"; exit 1 ;;
      move)
        git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m moved
        put 로컬 "$s" mt 없음; exit 1 ;;
      other) c=0000000000000000000000000000000000000000; put 로컬 "" mt 없음 ;;
      otherfail) c=0000000000000000000000000000000000000000; put 로컬 "$s" mt 없음; exit 1 ;;
      termcut) exit 5 ;;
      noname) put 로컬 "" "" ""; exit 1 ;;
      notree) put 로컬 "" "" "" ;;
      empty) ;;
      unfinished) put 로컬 "" "" ""; exit 5 ;;
      nobase) put 로컬 "" "" ""; exit 4 ;;
      hang|failhang)
        [ "$MAC_MODE" = hang ] || put 로컬 "$s" mt 없음
        bash -c '. "$1"; wait_holder' _ "$MAC_T/wait-fixture.sh" > /dev/null 2>&1 &
        trap 'kill "$!"; exit 143' TERM
        printf '%s\n%s\n' "$$" "$!" > "$MAC_T/mac.tmp" && mv "$MAC_T/mac.tmp" "$MAC_T/mac.pid"
        wait "$!" ;;
    esac
    exit 0 ;;
  mac-failed|mac-cut)
    printf '%s\n' "${CC_CHECK_PUSH_MAC_REMOTE:-없음}" > "$MAC_T/mac.back"
    [ "${MAC_MODE:-}" != termcut ] || kill -TERM "$$" "$PPID"
    printf '%s %s 원인=%s 재개=%s\n' "$1" "$(sed -n 's/^실패절=//p' "$CC_CHECK_PUSH_MAC_RESULT")" \
      "$(cat "$g/cc-cmds-check-push-cause/$c" 2>/dev/null | tr '\n\t' '| ')" "$(cat "$g/cc-cmds-check-push-resume/$c" 2>/dev/null | tr '\n' '|')" >> "$MAC_T/mac.log"
    exit 1 ;;
esac
if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
  mkdir -p "$g/cc-cmds-check-push-cause" "$g/cc-cmds-check-push-resume"
  printf '원격\t%s\n' "$CC_PIPELINE_RUN_ID" >> "$g/cc-cmds-check-push-cause/$c"
  printf '시도\n' >> "$g/cc-cmds-check-push-resume/$c"
fi
printf 'ran: id=%s sec=%s fetch=%s\n' "${CC_PIPELINE_RUN_ID:-}" "${CHECK_PUSH_SECTIONS:-}" "$([ -f "$(git rev-parse --git-dir)/FETCH_HEAD" ] && echo 있음 || echo 없음)"
env | sed 's/^/got: /'
if [ -n "${CC_PIPELINE_RUN_DIR:-}" ] && [ -f verdict.txt ]; then
  mkdir -p "$CC_PIPELINE_RUN_DIR/push-check" && cp verdict.txt "$CC_PIPELINE_RUN_DIR/push-check/$CC_PIPELINE_SEGMENT.md"
fi
[ ! -f wait.txt ] || { . "$(cat wait.txt)/wait-fixture.sh"; wait_until test -e "$(cat wait.txt)/$(cat waitfor.txt)"; }
if [ -f hang.txt ]; then
  . "$(cat hang.txt)/wait-fixture.sh"
  wait_holder > /dev/null 2>&1 &
  printf '%s\n%s\n' "$$" "$!" > "$(cat hang.txt)/remote.tmp" && mv "$(cat hang.txt)/remote.tmp" "$(cat hang.txt)/remote.pid"
  wait "$!"
fi
[ ! -f fail.txt ] || exit 1
[ "${CHECK_PUSH_GOALS:-}" != fail ] || exit 1
[ ! -f drop.txt ] || kill -9 $PPID
mkdir -p "$g/cc-cmds-check-push"
rm -f "$g/cc-cmds-check-push-resume/$c"
ver=2; [ ! -f badv.txt ] || ver=1
[ ! -f badcommit.txt ] || c=0000000000000000000000000000000000000000
m=안함; [ -z "${CC_PIPELINE_RUN_ID:-}" ] || m=합침
[ -f nostamp.txt ] || printf 'v=%s\ncommit=%s\n합침=%s\n대역=없음\n' "$ver" "$c" "$m" > "$g/cc-cmds-check-push/$t"
[ -f nostamp.txt ] || [ "$m" = 안함 ] || printf 'CI몫절=%s\n' "$([ -f nocishare.txt ] && echo 없음 || echo 9)" >> "$g/cc-cmds-check-push/$t"
[ ! -f load.txt ] || printf '부하실패=%s\n' "$(cat load.txt)" >> "$g/cc-cmds-check-push/$t"
EOF
  printf 'print-darwin-gate-sections:\n\t@echo 18,84\n' > "$W/Makefile"
  (cd "$W" && sgit init -q . && sgit add -A && sgit commit -q -m one) || { bad "준비" "레포"; return 1; }
  sgit clone -q "$W" "$R" || { bad "준비" "원격 사본"; return 1; }
  # The remote clone fetches its base from a path of its own, and takes pushes.
  (cd "$R" && sgit config receive.denyCurrentBranch ignore)
  printf 'host=spot\n' > "$T/conf/ok"
  printf 'host=down\n' > "$T/conf/down"
  : > "$T/conf/empty"
  crun() { (cd "$W" && env PATH="$T/bin:$PATH" GIT_CONFIG_GLOBAL=/dev/null CC_CHECK_PUSH_REMOTE_SSH="$T/bin/ssh" "$@" bash "$self" 2>&1); }
  stamp_of() { printf '%s/.git/cc-cmds-check-push/%s' "$W" "$(cd "$W" && git rev-parse 'HEAD^{tree}')"; }
  commit() { (cd "$W" && sgit add -A && sgit commit -q -m "$1"); }
  left_of() { find "$W/.git/cc-cmds-check-push" -name '.stamp.remote.*' | wc -l | tr -d ' '; }

  # --- no remote -------------------------------------------------------------
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/none"); rc=$?
  check "선언 파일이 없으면 75" "$rc" "75"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/empty"); rc=$?
  check "host 줄이 없으면 75" "$rc" "75"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/down"); rc=$?
  check "닿지 않으면 75" "$rc" "75"
  has "닿지 않은 줄" "$out" "check-push: 원격 — 닿지 않거나 레포 사본이 없다"

  # --- what it does not take ---------------------------------------------------
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CHECK_PUSH_BASE=HEAD); rc=$?
  check "CHECK_PUSH_BASE 는 75" "$rc" "75"

  # --- a pass brings the stamp back ---------------------------------------------
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r1 CHECK_PUSH_SECTIONS=5,7); rc=$?
  check "통과: 0" "$rc" "0"
  has "통과: 원격에서 같은 환경으로 돌았고 FETCH_HEAD 가 있다" "$out" "ran: id=r1 sec=5,7 fetch=있음"
  hh=$(cd "$W" && git rev-parse HEAD)
  check "통과: 도장이 이 커밋의 것이고 원격 줄이 붙는다" "$(grep -c -x -e "commit=$hh" -e '원격=있음' "$(stamp_of)" 2>/dev/null)" "2"
  case "$out" in *"check-push-remote: "*) bad "표지 줄은 내보내지 않는다" "$out" ;; *) ok "표지 줄은 내보내지 않는다" ;; esac
  check "통과: 원격에 워크트리와 ref 가 남지 않는다" "$(cd "$R" && git worktree list | wc -l | tr -d ' ') $(cd "$R" && git for-each-ref refs/check-push | wc -l | tr -d ' ')" "1 0"

  # --- the variables the remote run gets ------------------------------------------
  # Written out here and not read from CPR_ENV_NAMES, so a name dropped from that
  # list fails.
  local -a fwd=(TZ=Asia/Seoul CC_PIPELINE_RUN_ID=r2 'CC_PIPELINE_STAGE_ID=I1#3' 'CHECK_PUSH_SECTIONS=5 7'
    CHECK_PUSH_GOALS=run-x CHECK_PUSH_JOBS=3 CHECK_PUSH_REUSE=0 CHECK_PUSH_BUDGET_SECS=900 CHECK_PUSH_FAIL_FAST=1
    CHECK_PUSH_BASE_BRANCH=master CHECK_PUSH_SATURATION_PERMILLE=1700 CC_TEST_SLOTS=6)
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" "${fwd[@]}")
  for v in "${fwd[@]}"; do
    check "원격 실행이 받는 변수: ${v%%=*}" "$(printf '%s\n' "$out" | grep -F "got: ${v%%=*}=")" "got: $v"
  done

  # --- a failure there is this run's failure --------------------------------------
  (cd "$W" && : > fail.txt && printf 'v\n' > verdict.txt); commit fail
  mkdir -p "$T/run/push-check"; printf 'old\n' > "$T/run/push-check/A.md"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r1 CC_PIPELINE_RUN_DIR="$T/run" CC_PIPELINE_SEGMENT=A); rc=$?
  check "실패: 원격의 종료 코드 그대로이고 도장이 없다" "$rc $([ -f "$(stamp_of)" ] && echo 있음 || echo 없음)" "1 없음"
  check "실패: 판정 파일을 가져온다" "$(cat "$T/run/push-check/A.md" 2>/dev/null)" "v"
  (cd "$W" && sgit rm -q fail.txt verdict.txt); commit pass-again
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r1 CC_PIPELINE_RUN_DIR="$T/run" CC_PIPELINE_SEGMENT=A); rc=$?
  check "통과: 원격이 판정 파일을 남기지 않으면 지운다" "$rc $([ -f "$T/run/push-check/A.md" ] && echo 있음 || echo 없음)" "0 없음"

  # --- an unattended run drops the older stamp first --------------------------------
  th=$(stamp_of)
  (cd "$W" && : > fail.txt); commit fail2
  (cd "$W" && sgit rm -q fail.txt); commit same-tree-as-before
  check "앞선 통과의 도장이 같은 트리에 남아 있다" "$([ -f "$th" ] && [ "$th" = "$(stamp_of)" ] && echo 예)" "예"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CHECK_PUSH_GOALS=fail); rc=$?
  check "무인이 아닌 실행의 실패는 앞선 도장을 그대로 둔다" "$rc $([ -f "$th" ] && echo 있음 || echo 없음)" "1 있음"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r1 CHECK_PUSH_GOALS=fail); rc=$?
  check "무인 실행은 원격 실행 전에 앞선 도장을 지운다" "$rc $([ -f "$th" ] && echo 있음 || echo 없음)" "1 없음"
  (cd "$W" && : > nostamp.txt); commit nostamp
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok"); rc=$?
  check "통과했으나 도장이 없으면 75" "$rc" "75"
  has "도장을 못 가져온 줄" "$out" "check-push: 원격 — 통과했으나 도장을 가져오지 못했다"

  # --- a stamp that breaks one condition is not taken --------------------------------
  (cd "$W" && sgit rm -q nostamp.txt); commit stamps-again
  for v in badv badcommit; do
    (cd "$W" && : > "$v.txt"); commit "$v"
    out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok"); rc=$?
    check "어긋난 도장($v): 75, 도장도 임시 파일도 없다" "$rc $([ -f "$(stamp_of)" ] && echo 있음 || echo 없음) $(left_of)" "75 없음 0"
    has "어긋난 도장($v)의 줄" "$out" "check-push: 원격 — 통과했으나 도장을 가져오지 못했다"
    (cd "$W" && sgit rm -q "$v.txt"); commit "no-$v"
  done

  # --- a head-mode stamp does not replace a merged tree's ------------------------------
  hh=$(cd "$W" && git rev-parse HEAD)
  printf 'v=2\ncommit=old\n합침=합침\n' > "$(stamp_of)"
  th=$(cksum < "$(stamp_of)")
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok"); rc=$?
  check "합친 트리 도장이 있으면 대화형 통과는 0 이고 도장이 그대로다" "$rc $(cksum < "$(stamp_of)") $(left_of)" "0 $th 0"
  has "합친 트리 도장을 지킨 줄" "$out" "check-push: 원격 — 통과 — 트리 $(cd "$W" && git rev-parse 'HEAD^{tree}') 에는 합친 트리 도장(합침=합침)이 이미 있어 가져온 head 모드 도장으로 바꾸지 않는다"
  check "도장을 지킨 실행도 원격에 워크트리를 남기지 않는다" "$(cd "$R" && git worktree list | wc -l | tr -d ' ')" "1"
  printf 'v=2\ncommit=old\n합침=안함\n' > "$(stamp_of)"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok"); rc=$?
  check "head 모드 도장은 가져온 도장으로 바뀐다" "$rc $(grep -c -x -e "commit=$hh" -e '합침=안함' -e '원격=있음' "$(stamp_of)")" "0 3"

  # --- an unattended run takes no ssh double from its environment ----------------------
  printf '#!/usr/bin/env bash\necho called >> "%s/ssh-rec.log"\nexec "%s/bin/ssh" "$@"\n' "$T" "$T" > "$T/bin/ssh-rec"
  chmod +x "$T/bin/ssh-rec"
  : > "$T/ssh-rec.log"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_CHECK_PUSH_REMOTE_SSH="$T/bin/ssh-rec" CC_PIPELINE_RUN_ID=r1); rc=$?
  check "무인 런은 CC_CHECK_PUSH_REMOTE_SSH 를 부르지 않고 ssh 로 통과한다" "$rc $(wc -l < "$T/ssh-rec.log" | tr -d ' ') $(grep -c -x -e "commit=$hh" -e '합침=합침' -e '원격=있음' "$(stamp_of)")" "0 0 3"
  check "무인 런이 무시한 줄은 하나다" "$(printf '%s\n' "$out" | grep -c -x 'check-push: 원격 — 무인 런은 CC_CHECK_PUSH_REMOTE_SSH 를 무시하고 ssh 를 쓴다')" "1"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_CHECK_PUSH_REMOTE_SSH="$T/bin/ssh-rec"); rc=$?
  check "대화형은 CC_CHECK_PUSH_REMOTE_SSH 를 따르고 무시 줄이 없다" "$rc $([ -s "$T/ssh-rec.log" ] && echo 불림) $(printf '%s\n' "$out" | grep -c '무시하고')" "0 불림 0"

  # --- dir= written with a tilde ----------------------------------------------------
  local -a dirs=('~/a' a '~//a' a '~' . '~/' . a a /abs/a /abs/a '~u/a' '~u/a')
  for ((v = 0; v < ${#dirs[@]}; v += 2)); do
    check "dir=${dirs[v]}" "$(cpr_home_dir "${dirs[v]}")" "${dirs[v + 1]}"
  done
  printf 'host=spot\ndir=%s\n' '~/cc-cmds-check-push' > "$T/conf/tilde"
  rm -f "$(stamp_of)"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/tilde"); rc=$?
  check "dir=~/ 로 적은 사본에서 통과해 도장을 가져온다" "$rc $(grep -c -x "commit=$hh" "$(stamp_of)" 2>/dev/null)" "0 1"

  # --- a run that never reached its end ---------------------------------------------
  (cd "$W" && : > drop.txt); commit drop
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok"); rc=$?
  check "끝 줄 없이 끊긴 실행은 75" "$rc" "75"
  has "끊긴 줄" "$out" "check-push: 원격 — 실행이 끝까지 가지 못했다"

  # --- the cause and resume records travel with an unattended run ---------------
  local lc lr
  (cd "$W" && sgit rm -q drop.txt && : > fail.txt); commit records
  hh=$(cd "$W" && git rev-parse HEAD)
  lc="$W/.git/cc-cmds-check-push-cause/$hh"; lr="$W/.git/cc-cmds-check-push-resume/$hh"
  mkdir -p "${lc%/*}" "${lr%/*}"
  printf '앞\n' > "$lc"; printf 'v=1\n' > "$lr"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r3); rc=$?
  check "기록: 실패한 원격 시도가 이 레포의 원인 기록에 이어지고 원격에서 정리된 뒤 돌아온다" "$rc $(tr '\n\t' '| ' < "$lc")" "1 앞|원격 r3|정리 r3|"
  check "기록: 재개 기록도 원격 시도를 담아 돌아온다" "$(tr '\n' '|' < "$lr")" "v=1|시도|"
  rm -f "$lc" "$lr"
  printf '낡음\n' > "$R/.git/cc-cmds-check-push-cause/$hh"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r4); rc=$?
  check "기록: 이 레포에 없는 기록은 원격의 앞선 것을 지운 뒤 돈다" "$rc $(tr '\n\t' '| ' < "$lc")" "1 원격 r4|정리 r4|"
  (cd "$W" && sgit rm -q fail.txt); commit records-pass
  hh=$(cd "$W" && git rev-parse HEAD)
  lc="$W/.git/cc-cmds-check-push-cause/$hh"; lr="$W/.git/cc-cmds-check-push-resume/$hh"
  printf 'v=1\n' > "$lr"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r5); rc=$?
  check "기록: 원격 통과가 지운 재개 기록은 여기서도 지워진다" "$rc $([ -f "$lr" ] && echo 있음 || echo 없음) $(tr '\n\t' '| ' < "$lc")" "0 없음 원격 r5|정리 r5|"
  (cd "$W" && : > nostamp.txt); commit records-nostamp
  hh=$(cd "$W" && git rev-parse HEAD)
  lr="$W/.git/cc-cmds-check-push-resume/$hh"
  printf '앞선\n' > "$lr"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CC_PIPELINE_RUN_ID=r5); rc=$?
  check "기록: 통과했으나 도장을 못 가져오면 앞선 재개 기록이 남는다" "$rc $(cat "$lr" 2>/dev/null)" "75 앞선"
  (cd "$W" && sgit rm -q nostamp.txt); commit records-again
  printf '그대로\n' > "$lc"
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok"); rc=$?
  check "기록: 무인이 아닌 실행은 기록을 오가게 하지 않는다" "$rc $(cat "$lc")" "0 그대로"

  # --- the macOS sections run beside the remote run --------------------------------
  # shellcheck source=scripts/wait-fixture.sh
  . "$(dirname "$self")/wait-fixture.sh"
  cp "$(dirname "$self")/wait-fixture.sh" "$T/wait-fixture.sh"
  local log pid pids f
  # A run with 5 and 84 named, mac answering as $1 says.
  mrun() {
    local mode="$1"
    shift
    rm -f "$T/mac.log" "$T/mac.pid" "$T/mac.done" "$T/remote.pid"
    crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" MAC_T="$T" MAC_MODE="$mode" CHECK_PUSH_SECTIONS=5,84 "$@"
  }
  sfield() { sed -n "s/^$1=//p" "$(stamp_of)" 2>/dev/null; }
  maclog() { [ ! -f "$T/mac.log" ] || tr '\n' '|' < "$T/mac.log"; }
  has_stamp() { if [ -f "$(stamp_of)" ]; then echo 있음; else echo 없음; fi; }
  tmps_of() { find "$T/tmpd" "$W/.git/cc-cmds-check-push" "$W/.git/cc-cmds-check-push-resume" -type f \( -name 'cc-check-push-remote*' -o -name '.*' \) 2>/dev/null | wc -l | tr -d ' '; }
  gone() { local p; for p in "$@"; do ! kill -0 "$p" 2>/dev/null || return 1; done; }
  mkdir -p "$T/tmpd"
  export TMPDIR="$T/tmpd"

  out=$(mrun ci CC_PIPELINE_RUN_ID=m1); rc=$?
  check "나누기: 원격은 나머지 절만 받고 이 호스트 몫은 macOS 절만 받는다" "$rc $(printf '%s\n' "$out" | grep -c '^ran: id=m1 sec=5 ') $(maclog)" "0 1 mac 84|"
  check "나누기: 원격은 남겨 둔 절의 이름을 받는다" "$(printf '%s\n' "$out" | grep 'KEPT_SECTIONS')" "got: CC_CHECK_PUSH_KEPT_SECTIONS=84"
  check "합치기: CI 몫은 CI몫절 에 더하고 맥몫은 없다" "$(sfield CI몫절) $(sfield 맥몫) $(sfield 대역) $(sfield 원격)" "9,84  없음 있음"
  (cd "$W" && : > nocishare.txt); commit nocishare
  out=$(mrun ci CC_PIPELINE_RUN_ID=m1); rc=$?
  check "합치기: CI몫절 이 없음이면 갈아 끼운다" "$rc $(sfield CI몫절)" "0 84"
  (cd "$W" && sgit rm -q nocishare.txt); commit no-nocishare
  rm -f "$(stamp_of)"
  out=$(mrun ci); rc=$?
  check "합치기: 필드가 없는 대화형 도장에는 CI몫절 을 새로 적는다" "$rc $(sfield CI몫절)" "0 84"
  out=$(mrun local CC_PIPELINE_RUN_ID=m1); rc=$?
  check "합치기: 이 호스트에서 돈 몫은 맥몫 네 필드다" "$rc $(sfield 맥몫) $(sfield 맥몫베이스) $(sfield 맥몫트리) $(sfield 맥몫합침) $(sfield CI몫절) $(sfield 대역)" "0 84 mb mt 합침 9 없음"
  check "합치기: 필드가 겹치지 않는다" "$(sed 's/=.*//' "$(stamp_of)" | sort | uniq -d | wc -l | tr -d ' ')" "0"
  out=$(mrun double CC_PIPELINE_RUN_ID=m1); rc=$?
  check "합치기: 이 호스트 몫의 대역을 더한다" "$rc $(sfield 대역)" "0 D1"
  # <what the remote stamp names>:<what the stamp here names>:<lines said here>
  for v in :84:1 g1:g1,84:1 g1,84:g1,84:0; do
    if [ -n "${v%%:*}" ]; then
      printf '%s\n' "${v%%:*}" > "$W/load.txt"; commit "load-$v"
    fi
    out=$(mrun loadpass CC_PIPELINE_RUN_ID=m1); rc=$?
    f="${v#*:}"
    check "합치기: 부하 실패 뒤 통과한 macOS 절은 부하실패 한 줄에 들고, 원격이 말하지 않았을 때만 말한다 (원격: ${v%%:*})" \
      "$rc $(sfield 부하실패) $(printf '%s\n' "$out" | grep -c -x 'check-push: 부하 실패 뒤 통과 — 84')" "0 ${f%:*} ${f##*:}"
  done
  (cd "$W" && sgit rm -q load.txt); commit no-load
  out=$(mrun local CC_PIPELINE_RUN_ID=m1 CHECK_PUSH_SECTIONS='84 18,84'); rc=$?
  check "나누기: macOS 절뿐이면 원격은 지명한 값 그대로 받는다" "$rc $(printf '%s\n' "$out" | grep -c '^ran: id=m1 sec=84 18,84 ') $(maclog) $(sfield 맥몫)" "0 1 mac 84,18| 84,18"
  check "나누기: 지명한 값을 그대로 받는 원격에는 남겨 둔 절이 없다" "$(printf '%s\n' "$out" | grep -c 'KEPT_SECTIONS')" "0"
  out=$(mrun ci CHECK_PUSH_SECTIONS=5,7); rc=$?
  check "나누기: macOS 절이 없으면 이 호스트 몫이 없다" "$rc $(printf '%s\n' "$out" | grep -c ' sec=5,7 ') $(maclog)" "0 1 "
  printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/make"; chmod +x "$T/bin/make"
  out=$(mrun ci); rc=$?
  rm -f "$T/bin/make"
  check "나누기: 목록을 읽지 못하면 macOS 절이 없는 것으로 본다" "$rc $(printf '%s\n' "$out" | grep -c ' sec=5,84 ') $(maclog)" "0 1 "
  out=$(mrun ci CC_CHECK_PUSH_REMOTE_CONF="$T/conf/down"); rc=$?
  check "닿지 않으면 이 호스트 몫을 시작하지 않는다" "$rc $(maclog)" "75 "

  # The macOS part fails first: the remote run, which waits for that, still ends.
  printf '%s\n' "$T" > "$W/wait.txt"; printf 'mac.done\n' > "$W/waitfor.txt"; commit mac-fails
  hh=$(cd "$W" && git rev-parse HEAD)
  lr="$W/.git/cc-cmds-check-push-resume/$hh"
  printf '앞선\n' > "$lr"
  out=$(mrun fail CC_PIPELINE_RUN_ID=m2); rc=$?
  check "이 호스트 몫만 실패: 원격은 끝까지 돌고, 1 이고 도장이 없다" "$rc $(printf '%s\n' "$out" | grep -c '^ran: ') $(has_stamp) $(tmps_of)" "1 1 없음 0"
  check "이 호스트 몫만 실패: 원격 기록을 가져온 뒤, 앞선 재개 기록을 둔 채 적는다" "$(maclog)" "mac 84|mac-failed 84 원인=원격 m2|정리 m2| 재개=앞선||"
  (cd "$W" && : > fail.txt); commit both-fail
  out=$(mrun fail CC_PIPELINE_RUN_ID=m2); rc=$?
  check "두 몫이 모두 실패하면 이 호스트 몫의 실패도 적는다" "$rc $(has_stamp) $(maclog)" "1 없음 mac 84|mac-failed 84 원인=원격 m2|정리 m2| 재개=시도||"
  check "원격이 끝나 원인 기록이 돌아왔으면 mac-failed 에 알린다" "$(cat "$T/mac.back")" "1"
  (cd "$W" && sgit rm -q fail.txt && : > nostamp.txt); commit mac-fails-nostamp
  out=$(mrun fail CC_PIPELINE_RUN_ID=m2); rc=$?
  check "이 호스트 몫이 실패했고 도장을 못 가져오면 그 실패를 적고 75" "$rc $(maclog)" "75 mac 84|mac-failed 84 원인=원격 m2|정리 m2| 재개=|"
  (cd "$W" && sgit rm -q nostamp.txt && : > drop.txt); commit mac-fails-drop
  out=$(mrun fail CC_PIPELINE_RUN_ID=m2); rc=$?
  check "이 호스트 몫이 실패했고 원격이 끊기면 그 실패를 적고 75" "$rc $(maclog)" "75 mac 84|mac-failed 84 원인= 재개=|"
  check "원격이 끊겼으면 원인 기록이 돌아왔다고 알리지 않는다" "$(cat "$T/mac.back")" "없음"
  (cd "$W" && sgit rm -q drop.txt wait.txt waitfor.txt); commit mac-odd
  out=$(mrun termcut CC_PIPELINE_RUN_ID=m2); rc=$?
  check "끊긴 몫을 적는 동안 모두에게 온 TERM: 한 번 적고 143" "$rc $(maclog)" "143 mac 84|mac-cut  원인=원격 m2|정리 m2| 재개=|"
  hh=$(cd "$W" && git rev-parse HEAD)
  lc="$W/.git/cc-cmds-check-push-cause/$hh"; lr="$W/.git/cc-cmds-check-push-resume/$hh"
  for f in noname:1 notree:1 empty:1 other:1 otherfail:1 unfinished:5 nobase:4; do
    rm -f "$lc"; printf '앞선\n' > "$lr"
    out=$(mrun "${f%:*}" CC_PIPELINE_RUN_ID=m2); rc=$?
    v=""; [ "$f" != otherfail:1 ] || v=84
    check "이 호스트 몫이 ${f%:*}: 종료 코드 ${f#*:} 이고 도장이 없고, 원격의 통과 뒤에 끊긴 것으로 적는다" \
      "$rc $(has_stamp) $(cat "$lr" 2>/dev/null) $(maclog)" "${f#*:} 없음 앞선 mac 84|mac-cut $v 원인=원격 m2|정리 m2| 재개=앞선||"
  done
  out=$(mrun unfinished); rc=$?
  check "대화형 실행의 끊긴 몫은 적지 않는다" "$rc $(maclog)" "5 mac 84|"
  out=$(mrun local CC_PIPELINE_RUN_ID=m2); rc=$?
  check "두 몫이 모두 통과하면 앞선 재개 기록을 지운다" "$rc $(has_stamp) $([ -f "$lr" ] && echo 있음 || echo 없음)" "0 있음 없음"

  # The head moves while the parts run: what is recorded is the sent commit's.
  printf 'm\n' > "$W/moved.txt"; commit before-move
  hh=$(cd "$W" && git rev-parse HEAD)
  printf '앞선\n' > "$W/.git/cc-cmds-check-push-resume/$hh"
  out=$(mrun move CC_PIPELINE_RUN_ID=m2); rc=$?
  check "실행 중 HEAD 가 옮겨 가도 보낸 커밋의 기록에 적는다" "$rc $([ "$hh" != "$(cd "$W" && git rev-parse HEAD)" ] && echo 옮김) $(maclog)" "1 옮김 mac 84|mac-failed 84 원인=원격 m2|정리 m2| 재개=앞선||"

  # The remote ends while the macOS part still runs.
  printf '%s\n' "$T" > "$W/wait.txt"; printf 'mac.pid\n' > "$W/waitfor.txt"; : > "$W/fail.txt"; commit remote-fails
  out=$(mrun hang CC_PIPELINE_RUN_ID=m3); rc=$?
  pids=$(cat "$T/mac.pid" 2>/dev/null)
  # shellcheck disable=SC2086
  check "원격만 실패: 이 호스트 몫을 멈추고 원격의 코드로 끝난다" "$rc $(has_stamp) $(printf '%s\n' "$pids" | grep -c .) $(wait_until gone $pids && echo 없음) $(maclog) $(tmps_of)" "1 없음 2 없음 mac 84| 0"
  (cd "$W" && sgit rm -q fail.txt && : > drop.txt); commit remote-drops
  out=$(mrun hang CC_PIPELINE_RUN_ID=m3); rc=$?
  pids=$(cat "$T/mac.pid" 2>/dev/null)
  # shellcheck disable=SC2086
  check "원격이 끊기면 이 호스트 몫을 멈추고 75" "$rc $(printf '%s\n' "$pids" | grep -c .) $(wait_until gone $pids && echo 없음) $(tmps_of)" "75 2 없음 0"
  out=$(mrun failhang CC_PIPELINE_RUN_ID=m3); rc=$?
  pids=$(cat "$T/mac.pid" 2>/dev/null)
  # shellcheck disable=SC2086
  check "원격이 끊길 때 한 절이 실패한 채 돌던 이 호스트 몫: 그 실패를 적고 75" "$rc $(wait_until gone $pids && echo 없음) $(maclog) $(tmps_of)" "75 없음 mac 84|mac-failed 84 원인= 재개=| 0"
  (cd "$W" && sgit rm -q drop.txt && : > nostamp.txt); commit remote-nostamp
  out=$(mrun hang CC_PIPELINE_RUN_ID=m3); rc=$?
  pids=$(cat "$T/mac.pid" 2>/dev/null)
  # shellcheck disable=SC2086
  check "도장을 가져오지 못하면 이 호스트 몫을 멈추고 75" "$rc $(printf '%s\n' "$pids" | grep -c .) $(wait_until gone $pids && echo 없음)" "75 2 없음"

  # A run in the background with 5 and 84 named, mac answering as $1 says; it
  # leaves its pid in pid and its output in $log.
  log="$T/sig.log"
  brun() {
    local mode="$1"
    shift
    rm -f "$T/mac.log" "$T/mac.pid" "$T/mac.done" "$T/remote.pid"
    (cd "$W" && exec env PATH="$T/bin:$PATH" GIT_CONFIG_GLOBAL=/dev/null CC_CHECK_PUSH_REMOTE_SSH="$T/bin/ssh" CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" \
      MAC_T="$T" MAC_MODE="$mode" CHECK_PUSH_SECTIONS=5,84 "$@" bash "$self") > "$log" 2>&1 &
    pid=$!
  }

  # A signal after the remote's pass, while the macOS part still runs.
  (cd "$W" && sgit rm -q nostamp.txt); commit remote-passes
  hh=$(cd "$W" && git rev-parse HEAD)
  lr="$W/.git/cc-cmds-check-push-resume/$hh"
  printf '앞선\n' > "$lr"
  brun hang CC_PIPELINE_RUN_ID=m4
  wait_until grep -q '끝나기를 기다린다' "$log"
  kill -TERM "$pid"
  wait "$pid"; rc=$?
  pids=$(cat "$T/mac.pid" 2>/dev/null)
  # shellcheck disable=SC2086
  check "원격 통과 뒤 TERM: 앞선 재개 기록이 남고 끊긴 것으로 적고 도장이 없다" \
    "$rc $(has_stamp) $(cat "$lr" 2>/dev/null) $(maclog) $(wait_until gone $pids && echo 없음) $(tmps_of)" \
    "143 없음 앞선 mac 84|mac-cut  원인=원격 m4|정리 m4| 재개=앞선|| 없음 0"

  # A signal while both run, and one after the macOS part named a failure.
  (cd "$W" && sgit rm -q wait.txt waitfor.txt); printf '%s\n' "$T" > "$W/hang.txt"; commit both-hang
  brun fail CC_PIPELINE_RUN_ID=m4
  wait_until test -e "$T/mac.done"
  wait_until test -e "$T/remote.pid"
  kill -TERM "$pid"
  wait "$pid"; rc=$?
  pids=$(cat "$T/remote.pid" 2>/dev/null)
  # shellcheck disable=SC2086
  check "원격이 도는 동안 TERM: 이미 난 이 호스트 몫의 실패를 적는다" "$rc $(maclog) $(wait_until gone $pids && echo 없음) $(tmps_of)" "143 mac 84|mac-failed 84 원인= 재개=| 없음 0"
  brun failhang CC_PIPELINE_RUN_ID=m4
  wait_until test -e "$T/mac.pid"
  wait_until test -e "$T/remote.pid"
  kill -TERM "$pid"
  wait "$pid"; rc=$?
  pids=$(cat "$T/mac.pid" "$T/remote.pid" 2>/dev/null)
  # shellcheck disable=SC2086
  check "두 몫이 도는 동안 TERM: 한 절이 실패한 채 돌던 이 호스트 몫의 실패를 적는다" \
    "$rc $(printf '%s\n' "$pids" | grep -c .) $(maclog) $(wait_until gone $pids && echo 없음) $(tmps_of)" "143 4 mac 84|mac-failed 84 원인= 재개=| 없음 0"
  for f in TERM:143 HUP:129; do
    brun hang
    wait_until test -e "$T/mac.pid"
    wait_until test -e "$T/remote.pid"
    kill -"${f%:*}" "$pid"
    wait "$pid"; rc=$?
    pids=$(cat "$T/mac.pid" "$T/remote.pid" 2>/dev/null)
    # shellcheck disable=SC2086
    check "${f%:*}: 두 몫을 모두 멈추고 ${f#*:}" "$rc $(printf '%s\n' "$pids" | grep -c .) $(wait_until gone $pids && echo 없음) $(tmps_of)" "${f#*:} 4 없음 0"
  done

  rm -rf "$T"
  printf 'check-push-remote self-test: %d passed, %d failed\n' "$passed" "$failed"
  [ "$failed" = "0" ]
}

# --- main --------------------------------------------------------------------

case "${1:-}" in
  '')          cpr_run ;;
  --self-test) cpr_self_test ;;
  *)           printf 'check-push-remote: 사용법 — 인자 없이, 또는 --self-test\n' >&2; exit 2 ;;
esac
