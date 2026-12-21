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
# WHAT THE REMOTE DOES NOT TAKE. A run with CHECK_PUSH_BASE (the base may not
# be on the remote), and a run that names a section of
# `make -s print-darwin-gate-sections` (those sections need macOS), end 75
# before anything is sent.
#
# Exit codes: the remote run's own code when it ran to its end; 75 when the
# remote could not take the run or did not finish it (no declaration, not
# reachable, push or worktree failed, the connection dropped, or the stamp of a
# passed run could not be brought back). 2 usage.
#
#   CC_CHECK_PUSH_REMOTE_SSH  the ssh command (default ssh); the self-test
#                             swaps in a double. An unattended run
#                             (CC_PIPELINE_RUN_ID set) ignores it and says so
#   bash scripts/check-push-remote.sh --self-test

set -uo pipefail

CPR_UNAVAILABLE=75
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

# 0 when a section CHECK_PUSH_SECTIONS names is one macOS alone can run.
cpr_names_darwin_section() {
  local named darwin s d
  named=$(printf '%s' "${CHECK_PUSH_SECTIONS:-}" | tr ',\n\t' '   ')
  [ -n "${named// /}" ] || return 1
  darwin=$(make -s print-darwin-gate-sections 2>/dev/null | tr ',\n\t' '   ') || return 1
  for s in $named; do
    for d in $darwin; do
      [ "$s" != "$d" ] || return 0
    done
  done
  return 1
}

cpr_run() {
  local conf host key dir ssh_bin head tree gdir id q n v envs="" out rc mark stamp tmp old got="" seg="" vdir=""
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
  if cpr_names_darwin_section; then
    cpr_say "macOS 에서만 도는 절을 지명한 실행은 보내지 않는다 · 여기서 돈다"
    return "$CPR_UNAVAILABLE"
  fi

  head=$(git rev-parse --verify --quiet 'HEAD^{commit}') || return "$CPR_UNAVAILABLE"
  tree=$(git rev-parse --verify --quiet 'HEAD^{tree}') || return "$CPR_UNAVAILABLE"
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

  for n in $CPR_ENV_NAMES; do
    v="${!n:-}"
    [ -z "$v" ] || envs="$envs $n=$(printf '%q' "$v")"
  done
  if [ -n "${CC_PIPELINE_RUN_DIR:-}" ] && [ -n "${CC_PIPELINE_SEGMENT:-}" ]; then
    seg="$CC_PIPELINE_SEGMENT"
    vdir="check-push-remote-run/$id"
    envs="$envs CC_PIPELINE_RUN_DIR=\"\$HOME\"/$(printf '%q' "$vdir") CC_PIPELINE_SEGMENT=$(printf '%q' "$seg")"
  fi

  # An unattended run tests a merge, so an older base's pass no longer speaks
  # for this tree, whatever the remote run ends in.
  [ -z "${CC_PIPELINE_RUN_ID:-}" ] || rm -f "$gdir/cc-cmds-check-push/$tree"

  out=$(mktemp "${TMPDIR:-/tmp}/cc-check-push-remote.XXXXXX") || return "$CPR_UNAVAILABLE"
  cpr_say "$(printf '%s' "$host" | sed 's/^.*@//') 에서 돈다 (커밋 $head)"
  # The two marker lines tell a run that ended there from a connection that
  # dropped: only a run with its end line has an exit code of its own.
  "$ssh_bin" "${so[@]}" "$host" "
    cd $q || exit 97
    w=\"\$HOME/check-push-remote-wt/$id\"
    mkdir -p \"\$HOME/check-push-remote-wt\" || exit 97
    git worktree add -q --detach \"\$w\" $head || exit 97
    cd \"\$w\" || exit 97
    git fetch -q origin $(printf '%q' "${CHECK_PUSH_BASE_BRANCH:-master}") || exit 97
    printf 'check-push-remote: 시작 %s\n' $id
    env CC_CHECK_PUSH_KEEP=0$envs bash scripts/check-push.sh run
    rc=\$?
    printf 'check-push-remote: 끝 %s rc=%s\n' $id \"\$rc\"
  " < /dev/null 2>&1 | tee "$out" | grep -v '^check-push-remote: '
  mark=$(grep "^check-push-remote: 끝 $id rc=" "$out" | tail -n 1)
  rm -f "$out"
  rc="${mark##*rc=}"
  case "$rc" in
    ''|*[!0-9]*)
      cpr_clean "$ssh_bin" "$host" "$q" "$id" "$vdir" "${so[@]}"
      cpr_say "실행이 끝까지 가지 못했다 · 여기서 돈다"
      return "$CPR_UNAVAILABLE" ;;
  esac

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
    if "$ssh_bin" "${so[@]}" "$host" "cd $q && cat \"\$(git rev-parse --git-common-dir)/cc-cmds-check-push/$tree\"" > "$tmp" 2>/dev/null \
      && grep -qx 'v=2' "$tmp" && grep -qx "commit=$head" "$tmp" \
      && printf '원격=있음\n' >> "$tmp"; then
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
    fi
    if [ -z "$got" ]; then
      rm -f "$tmp"
      cpr_clean "$ssh_bin" "$host" "$q" "$id" "$vdir" "${so[@]}"
      cpr_say "통과했으나 도장을 가져오지 못했다 · 여기서 돈다"
      return "$CPR_UNAVAILABLE"
    fi
  fi
  cpr_clean "$ssh_bin" "$host" "$q" "$id" "$vdir" "${so[@]}"
  return "$rc"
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
  # one line of the stamp), and a Makefile that names one macOS section.
  W="$T/w"; R="$T/rhome/cc-cmds-check-push"
  mkdir -p "$W/scripts"
  cat > "$W/scripts/check-push.sh" <<'EOF'
#!/usr/bin/env bash
t=$(git rev-parse 'HEAD^{tree}'); c=$(git rev-parse HEAD)
g=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
printf 'ran: id=%s sec=%s fetch=%s\n' "${CC_PIPELINE_RUN_ID:-}" "${CHECK_PUSH_SECTIONS:-}" "$([ -f "$(git rev-parse --git-dir)/FETCH_HEAD" ] && echo 있음 || echo 없음)"
env | sed 's/^/got: /'
if [ -n "${CC_PIPELINE_RUN_DIR:-}" ] && [ -f verdict.txt ]; then
  mkdir -p "$CC_PIPELINE_RUN_DIR/push-check" && cp verdict.txt "$CC_PIPELINE_RUN_DIR/push-check/$CC_PIPELINE_SEGMENT.md"
fi
[ ! -f fail.txt ] || exit 1
[ "${CHECK_PUSH_GOALS:-}" != fail ] || exit 1
[ ! -f drop.txt ] || kill -9 $PPID
mkdir -p "$g/cc-cmds-check-push"
ver=2; [ ! -f badv.txt ] || ver=1
[ ! -f badcommit.txt ] || c=0000000000000000000000000000000000000000
m=안함; [ -z "${CC_PIPELINE_RUN_ID:-}" ] || m=합침
[ -f nostamp.txt ] || printf 'v=%s\ncommit=%s\n합침=%s\n' "$ver" "$c" "$m" > "$g/cc-cmds-check-push/$t"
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
  out=$(crun CC_CHECK_PUSH_REMOTE_CONF="$T/conf/ok" CHECK_PUSH_SECTIONS=5,84); rc=$?
  check "macOS 절을 지명하면 75" "$rc $(printf '%s\n' "$out" | grep -c '^ran:')" "75 0"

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
