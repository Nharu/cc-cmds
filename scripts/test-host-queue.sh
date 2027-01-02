#!/usr/bin/env bash
# Test driver for the host queue: plugins/cc-cmds/hostq/classify.sh,
# hostq.sh, the two runner hooks, install-runner-hooks.sh and the session hook
# plugins/cc-cmds/hooks/hostq-pretool.sh. The unattended path through the gate
# is asserted by the gate's own suite, section 83q.
#
# Every case runs against a store of its own under a temporary directory, with
# HOME and the XDG directories moved there too, so no queue, setting or runner
# of this host is read or touched. The clock and the load average are files
# the cases write (HOSTQ_TEST_NOW, HOSTQ_TEST_LOAD1); the engine polls every
# 0.1 seconds, and every second in the cases on what ends a wait. A lease held
# for a case is owned by a `wait_holder` the case starts and kills. The installer
# runs with stub `launchctl` and `ps` commands on PATH.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
src="$repo_root/plugins/cc-cmds/hostq"
engine="$src/hostq.sh"
# shellcheck source=wait-fixture.sh
. "$script_dir/wait-fixture.sh"

for f in hostq.sh classify.sh runner-job-started.sh runner-job-completed.sh install-runner-hooks.sh; do
  if [[ ! -x "$src/$f" ]]; then
    echo "FAIL: not executable: $src/$f" >&2
    exit 2
  fi
done

passed=0
failures=0
# Without a directory the suite stops here: `cd ""` stays where it is, and the
# trap below would then remove the directory the suite was started from.
work=$(mktemp -d "${TMPDIR:-/tmp}/test-host-queue.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P)
holders=()

cleanup() {
  local p
  : > "$work/sim.stop"
  for p in ${holders[@]+"${holders[@]}"}; do kill "$p" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

export HOME="$work/home"
export XDG_STATE_HOME="$work/state"
export XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config"
mkdir -p "$HOME/.config/cc-cmds" "$XDG_DATA_HOME"
unset CC_HOSTQ_LEASE CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID CC_PIPELINE_RUN_DIR GITHUB_ACTIONS GITHUB_REPOSITORY GITHUB_WORKFLOW GITHUB_JOB
conf="$HOME/.config/cc-cmds/host-queue.conf"
nowf="$work/now"
loadf="$work/load1"
export HOSTQ_TEST_NOW="$nowf"
export HOSTQ_TEST_LOAD1="$loadf"
export HOSTQ_TEST_NCPU=4
export HOSTQ_TEST_POLL=0.1
export CC_CMDS_AUTOPILOT_TZ=UTC
qn=0

ok() { echo "PASS: $1"; passed=$((passed + 1)); }
bad() {
  echo "FAIL: $1"
  [[ -z "${2:-}" ]] || printf '  %s\n' "$2"
  failures=$((failures + 1))
}
check() {
  local name=$1
  shift
  if "$@"; then ok "$name"; else bad "$name"; fi
}

# Both are put in place whole: an engine in the background that reads the file
# while it is empty takes the real clock or the real load instead.
set_now() { echo "$1" > "$nowf.new" && mv -f "$nowf.new" "$nowf"; }
now() { cat "$nowf"; }
set_load() { echo "$1" > "$loadf.new" && mv -f "$loadf.new" "$loadf"; }

# A fresh store, the default settings, the clock at 1000000 and a light load.
fresh() {
  qn=$((qn + 1))
  export CC_HOSTQ_DIR="$work/q$qn"
  printf 'HOSTQ_CAPACITY=4\n' > "$conf"
  set_now 1000000
  set_load 0.1
}

count() {
  local n=0 f
  for f in "$1"/*; do [[ -e "$f" ]] && n=$((n + 1)); done
  echo "$n"
}
tickets() { count "$CC_HOSTQ_DIR/tickets"; }
leases() { count "$CC_HOSTQ_DIR/leases"; }

gone() { ! kill -0 "$1" 2>/dev/null; }
is_n() { [[ "$($1)" == "$2" ]]; }

# Starts a lease holder: a sleep that owns a lease taken with the given options.
# Its pid is in $holder.
hold() {
  wait_holder > /dev/null 2>&1 &
  holder=$!
  holders+=("$holder")
  bash "$engine" acquire --owner-pid "$holder" "$@" > /dev/null 2>&1
}
drop() {
  kill "$1" 2>/dev/null || true
  wait "$1" 2>/dev/null || true
}

# Starts `hostq.sh run <args>` in the background; its pid is in $bg, its
# output in $work/<tag>.out and $work/<tag>.err.
bgrun() {
  local tag=$1
  shift
  bash "$engine" run "$@" > "$work/$tag.out" 2> "$work/$tag.err" &
  bg=$!
}

# --- the classifier -------------------------------------------------------------

cls() { ( . "$src/classify.sh"; hq_classify "$1" "${2:-$repo_root}" ); }
clsw() { ( . "$src/classify.sh"; _hq_text_verdict "$1" "${2:-$repo_root}" 0; printf '%s|%s\n' "$HQ_V" "$HQ_V_WEIGHT" ); }

cls_case() {
  local name=$1 want=$2 line=$3 cwd=${4:-$repo_root} got
  got=$(cls "$line" "$cwd")
  # shellcheck disable=SC2053
  if [[ "$got" == $want ]]; then ok "classify: $name"; else bad "classify: $name" "got [$got] want [$want]"; fi
}

cls_case "make test" "queued *|make%20test -" "make test"
cls_case "make with no target" "queued *|make -" "make"
cls_case "make lint is not a test" "pass" "make lint"
cls_case "npm test" "queued *|npm%20test -" "npm test"
cls_case "npm run lint" "pass" "npm run lint"
cls_case "npm run test:unit" "queued *" "npm run test:unit"
cls_case "git status" "pass" "git status"
cls_case "second piece of &&" "queued *|pytest%20-q -" "cd sub && pytest -q"
cls_case "quoted text is not a command" "pass" "echo 'make test; cargo test'"
cls_case "bash -c string" "queued *|cargo%20test -" "bash -c 'cargo test'"
cls_case "assignments and wrappers" "queued *|go%20test%20./... -" "FOO=1 timeout 60 go test ./..."
cls_case "here-doc body" "pass" $'cat <<EOF\nmake test\nEOF'
cls_case "unclosed quote" "pass" "make test 'oops"
cls_case "queue wrapper" "pass" "bash plugins/cc-cmds/hostq/hostq.sh run -- make test"
cls_case "gate" "pass" "/x/plugins/cc-cmds/orchestrator/gate.sh exec -- make test"
cls_case "adb with serial" "queued * device:android:emu-5554" "adb -s emu-5554 install a.apk"
cls_case "adb from ANDROID_SERIAL" "queued * device:android:emu-9" "ANDROID_SERIAL=emu-9 adb install a.apk"
cls_case "adb devices" "pass" "adb devices"
cls_case "maestro without device" "queued * device:android:\\*" "maestro test flow.yaml"
cls_case "maestro on an iOS UDID" "queued * device:ios:0A1B2C3D-0000-1111-2222-333344445555" "maestro --device 0A1B2C3D-0000-1111-2222-333344445555 test flow.yaml"
cls_case "xcodebuild test with id" "queued * device:ios:ABC" "xcodebuild test -scheme S -destination 'platform=iOS Simulator,id=ABC'"
cls_case "gradle connected" "queued * device:android:\\*" "./gradlew connectedDebugAndroidTest"
cls_case "bash -c: a build, then a device" "queued *|flutter%20build%20apk device:android:emu1" "bash -c 'flutter build apk && adb -s emu1 install a.apk'"
cls_case "bash -c: a device, then a build" "queued *|flutter%20build%20apk device:android:emu1" "bash -c 'adb -s emu1 install a.apk && flutter build apk'"
cls_case "bash -c: the same device twice" "queued *|make%20test device:android:emu1" "bash -c 'make test; adb -s emu1 install a.apk; adb -s emu1 shell x'"
cls_case "bash -c: two devices of one platform" "queued *|make%20build device:android:emu1,device:android:emu2" "bash -c 'make build; adb -s emu1 install a.apk; adb -s emu2 install a.apk'"
cls_case "bash -c: devices of two platforms" "queued *|make%20build device:android:\\*,device:ios:U1" "bash -c 'make build; maestro test f.yaml; xcrun simctl boot U1'"
cls_case "command line: a build, then a device" "queued *|make%20build device:android:emu1" "make build && adb -s emu1 install a.apk"
cls_case "this repository: test script" "queued *|bash%20scripts/test-slots.sh -" "bash scripts/test-slots.sh"
cls_case "this repository: make run/" "queued *" "make run/scripts/test-slots.sh"
for line in "bash scripts/test-gate.sh --list" "bash scripts/test-gate.sh --sections 5 --list" \
  "bash scripts/test-gate.sh --sections 5 --estimate" "bash scripts/test-gate.sh --estimate --sections 5" \
  "bash scripts/test-gate.sh --estimate" "bash scripts/test-gate.sh --digests" \
  "bash scripts/test-gate.sh --sections 5 --cut-digest" \
  "make check-push-verify" "make -s check-push-verify" "make print-rest-goals" "make lint readme"; do
  cls_case "this repository: $line is left out of the queue" "pass" "$line"
done
cls_case "this repository: a test-gate run of sections is queued" "queued *" "bash scripts/test-gate.sh --sections 5"
cls_case "a subshell's last word ends at its )" "queued *|npm%20test -" "(cd web && npm test)"
cls_case "a word that opened ( keeps its )" "pass" 'echo $(make test)'
cls_case "adb logcat observes, holds no device" "pass" "adb -s emu1 logcat -v time"
cls_case "adb shell screenrecord observes" "pass" "adb -s emu1 shell screenrecord /sdcard/a.mp4"
cls_case "adb exec-out screenrecord observes" "pass" "adb exec-out screenrecord --output-format=h264 -"
cls_case "adb shell am start holds the device" "queued * device:android:emu1" "adb -s emu1 shell am start x"
cls_case "simctl io observes" "pass" "xcrun simctl io booted recordVideo a.mp4"

decl="$work/repo"
mkdir -p "$decl/.git" "$decl/sub"
cat > "$decl/.cc-hostq" <<'EOF'
# a comment
queued ./run-e2e*
exclude make test-lint*
weight make build* 7
device ./run-e2e* device:ios:*
weight adb -s emu7 * 1
weight broken
EOF
cls_case "declared queued with device" "queued *|./run-e2e%20smoke device:ios:\\*" "./run-e2e smoke" "$decl/sub"
cls_case "declared exclude" "pass" "make test-lint" "$decl"
got=$(clsw "make build" "$decl")
want="queued *|make%20build -|7"
# shellcheck disable=SC2053
if [[ "$got" == $want ]]; then ok "classify: declared weight"; else bad "classify: declared weight" "got [$got]"; fi
got=$(clsw "bash -c 'make build'" "$decl")
# shellcheck disable=SC2053
if [[ "$got" == $want ]]; then ok "classify: declared weight through bash -c"; else bad "classify: declared weight through bash -c" "got [$got]"; fi
got=$(clsw "bash -c 'make build && ./run-e2e smoke && cargo test'" "$decl")
[[ "$got" == "queued $decl|./run-e2e%20smoke device:ios:*|" ]] && ok "classify: bash -c takes the key of the first piece with no declared weight and a later piece's declared device" || bad "classify: bash -c takes the key of the first piece with no declared weight and a later piece's declared device" "got [$got]"
got=$(clsw "bash -c 'cargo test'" "$decl")
[[ "$got" == "queued $decl|cargo%20test -|" ]] && ok "classify: bash -c with no declared weight leaves it empty" || bad "classify: bash -c with no declared weight leaves it empty" "got [$got]"
got=$(cls "make test" "$decl")
[[ "$got" == "queued $decl|make%20test -" ]] && ok "classify: key names the top level" || bad "classify: key names the top level" "got [$got]"

# clsd <line> [cwd]: HQ_V_DEVOP of the line, `-` when empty.
clsd() { ( . "$src/classify.sh"; _hq_text_verdict "$1" "${2:-$decl}" 0; printf '%s\n' "${HQ_V_DEVOP:--}" ); }
devop_case() {
  local name=$1 want=$2 got
  got=$(clsd "$3" "${4:-$decl}")
  if [[ "$got" == "$want" ]]; then ok "classify: $name"; else bad "classify: $name" "got [$got] want [$want]"; fi
}
devop_case "device operations only are marked" 1 "bash -c 'true || adb -s emu1 shell input tap 1 2; echo in'"
devop_case "a build beside a device operation is not" - "bash -c 'true || adb -s emu1 shell input tap 1 2 || make build; echo in'"
devop_case "simctl boot is a device operation" 1 "xcrun simctl boot U1"
devop_case "a declared weight takes the mark away" - "adb -s emu7 shell input tap 1 2"
devop_case "an adb command that holds no device is not queued" - "adb devices"
devop_case "a device test run is not a device operation" - "maestro test flow.yaml"

# multi_case <name> <want> <line>: HQ_V_MULTI of the line, `-` when empty. The
# value set beforehand must not come through.
multi_case() {
  local name=$1 want=$2 got
  got=$( . "$src/classify.sh"; HQ_V_MULTI=1; _hq_text_verdict "$3" "$decl" 0; printf '%s' "${HQ_V_MULTI:--}" )
  if [[ "$got" == "$want" ]]; then ok "classify: $name"; else bad "classify: $name" "got [$got] want [$want]"; fi
}
multi_case "one queued piece is not several" - "cd sub && make test"
multi_case "two queued pieces are several" 1 "make test && npm test"
multi_case "two queued pieces inside bash -c are several" 1 "bash -c 'make test && npm test'"
multi_case "one queued piece inside bash -c is not several" - "bash -c 'cd sub; make test'"
multi_case "a line that is not queued is not several" - "git status && ls"
got=$( . "$src/classify.sh"; hq_classify_argv "$decl" bash -c 'make test; npm ci' > /dev/null; printf '%s' "${HQ_V_MULTI:--}" )
[[ "$got" == 1 ]] && ok "classify: the argv form tells several pieces" || bad "classify: the argv form tells several pieces" "got [$got]"

# masked_case <name> <want> <argv...>: HQ_V_MASKED of the argv, `-` when empty.
masked_case() {
  local name=$1 want=$2 got
  shift 2
  got=$( . "$src/classify.sh"; HQ_V_MASKED=x; hq_classify_argv "$decl" "$@" > /dev/null; printf '%s' "${HQ_V_MASKED:--}" )
  if [[ "$got" == "$want" ]]; then ok "classify: $name"; else bad "classify: $name" "got [$got] want [$want]"; fi
}
masked_case "a plain argv masks nothing" - npm test
masked_case "one piece in bash -c masks nothing" - bash -c 'npm test > log 2>&1'
masked_case "pieces joined by && mask nothing" - bash -c 'cd sub && FOO=1 npm test && echo done'
masked_case "a separator in quotes masks nothing" - bash -c 'npm test -- -t "a | b; c"'
masked_case "a pipe masks" 1 bash -c 'npm test 2>&1 | tail -20'
masked_case "a |& masks" 1 bash -c 'npm test |& tail -20'
masked_case "a ; masks" 1 bash -c 'npm test; echo rc=$?'
masked_case "a newline masks" 1 bash -c $'npm test\necho done'
masked_case "a || masks" 1 bash -c 'true || npm test'
masked_case "a trailing & masks" 1 bash -c 'npm test &'
masked_case "a leading ! masks" 1 bash -c '! npm test'
masked_case "a ! after time masks" 1 bash -c 'cd sub && time ! npm test'
masked_case "an exit before the last piece masks" 1 bash -c 'exit 0 && npm test'
masked_case "an exec before the last piece masks" 1 bash -c 'cd sub && exec true && npm test'
masked_case "an exec of the last piece masks nothing" - bash -c 'cd sub && exec npm test'
masked_case "a wrapped bash -c is read too" 1 env FOO=1 timeout 60 bash -c 'npm test | tail'
masked_case "a bash -c inside bash -c masks" 1 bash -c 'bash -c "npm test | tail"'
masked_case "a string that cannot be split masks" 1 bash -c 'npm test "oops'
masked_case "a string with nothing queued masks as well" 1 bash -c './all.sh | tail'

# A main checkout, three linked worktrees of it (w2's `.git` file holds a
# relative path) and a submodule.
main="$work/main"
mkdir -p "$main/.git" "$main/vendor" "$work/w1" "$work/w2" "$work/w3"
printf 'gitdir: %s/.git/worktrees/w1\n' "$main" > "$work/w1/.git"
printf 'gitdir: ../main/.git/worktrees/w2\n' > "$work/w2/.git"
printf 'gitdir: %s/.git/worktrees/w3\n' "$main" > "$work/w3/.git"
printf 'gitdir: ../.git/modules/vendor\n' > "$main/vendor/.git"
want="queued $main|make%20test -"
got=$(cls "make test" "$main")
[[ "$got" == "$want" ]] && ok "classify: a main checkout's key names its own top level" || bad "classify: a main checkout's key names its own top level" "got [$got]"
got=$(cls "make test" "$work/w1")
[[ "$got" == "$want" ]] && ok "classify: a linked worktree has the main checkout's key" || bad "classify: a linked worktree has the main checkout's key" "got [$got]"
got=$(cls "make test" "$work/w2")
[[ "$got" == "$want" ]] && ok "classify: a linked worktree with a relative gitdir has it too" || bad "classify: a linked worktree with a relative gitdir has it too" "got [$got]"
got=$(cls "make test" "$main/vendor")
[[ "$got" == "queued $main/vendor|make%20test -" ]] && ok "classify: a submodule's key names its own top level" || bad "classify: a submodule's key names its own top level" "got [$got]"

# The role a queued verdict carries: `serve` for a dev server, `client` for a
# playwright test, empty otherwise. The cases read from a directory with a
# `.git` of its own and no `.cc-hostq`, so only the default list decides.
plain="$work/plain"
mkdir -p "$plain/.git"
clsr() { ( . "$src/classify.sh"; _hq_text_verdict "$1" "$plain" 0; printf '%s|%s\n' "${HQ_V%% *}" "$HQ_V_ROLE" ); }
clsa() { ( . "$src/classify.sh"; HQ_W=("$@"); _hq_verdict "$plain" 0; printf '%s|%s\n' "${HQ_V%% *}" "$HQ_V_ROLE" ); }
role_case() {
  local name=$1 want=$2 got
  got=$(clsr "$3")
  if [[ "$got" == "$want" ]]; then ok "role: $name"; else bad "role: $name" "got [$got] want [$want]"; fi
}
role_case "npx tsc is queued" "queued|" "npx tsc --noEmit"
role_case "bare tsc is queued" "queued|" "tsc -p ."
role_case "pnpm exec tsc is queued" "queued|" "pnpm exec tsc"
role_case "npm ci is queued" "queued|" "npm ci"
role_case "npm install is queued" "queued|" "npm install"
role_case "npm i is queued" "queued|" "npm i"
role_case "jest is queued" "queued|" "jest --runInBand"
role_case "vitest is queued" "queued|" "vitest run"
role_case "bare vitest is queued" "queued|" "vitest"
role_case "tsc -w is a watch and not queued" "pass|" "tsc -w -p ."
role_case "npx tsc --watch is a watch and not queued" "pass|" "npx tsc --watch"
role_case "jest --watch is a watch and not queued" "pass|" "jest --watch"
role_case "jest --watchAll is a watch and not queued" "pass|" "npx jest --watchAll"
role_case "jest -w is a worker count and queued" "queued|" "jest -w 4"
role_case "vitest watch is a watch and not queued" "pass|" "vitest watch"
role_case "pnpm exec vitest --watch is a watch and not queued" "pass|" "pnpm exec vitest --watch"
role_case "npm test has no role" "queued|" "npm test"
role_case "npm run dev serves" "queued|serve" "npm run dev"
role_case "npm run-script dev:web serves" "queued|serve" "npm run-script dev:web"
role_case "npm --prefix web run dev serves" "queued|serve" "npm --prefix web run dev"
role_case "pnpm dev serves" "queued|serve" "pnpm dev"
role_case "yarn dev serves" "queued|serve" "yarn dev"
role_case "npm dev is not a script call" "pass|" "npm dev"
role_case "next dev serves" "queued|serve" "next dev -p 3000"
role_case "npx next dev serves" "queued|serve" "npx next dev"
role_case "next build is not queued" "pass|" "next build"
role_case "playwright test is a client" "queued|client" "playwright test"
role_case "npx playwright test is a client" "queued|client" "npx playwright test e2e"
role_case "pnpm exec playwright test is a client" "queued|client" "pnpm exec playwright test"
role_case "bash -c carries the role" "queued|serve" "bash -c 'npm run dev'"
role_case "two queued pieces have no role" "queued|" "npm run dev & npx playwright test"
role_case "a passing line has no role" "pass|" "git status"
got=$(clsa npx playwright test)
[[ "$got" == "queued|client" ]] && ok "role: the argv form carries the role" || bad "role: the argv form carries the role" "got [$got]"
excl="$work/excl"
mkdir -p "$excl/.git"
printf 'exclude npm ci\nexclude npm run dev*\n' > "$excl/.cc-hostq"
cls_case "declared exclude wins over npm ci" "pass" "npm ci" "$excl"
cls_case "declared exclude wins over npm run dev" "pass" "npm run dev" "$excl"

# weight_case <name> <want: verdict|weight> <line> [cwd]
weight_case() {
  local name=$1 want=$2 got
  got=$(clsw "$3" "${4:-$plain}")
  if [[ "$got" == "$want" ]]; then ok "weight: $name"; else bad "weight: $name" "got [$got] want [$want]"; fi
}
for line in "npm ci" "npm install" "npm i" "npm --prefix web ci" "pnpm install" "pnpm i" "pnpm ci" "yarn install" "yarn ci"; do
  weight_case "$line weighs 1" "queued $plain|${line// /%20} -|1" "$line"
done
for line in "yarn" "pnpm add x" "yarn add x" "pnpm exec install"; do
  weight_case "$line is not queued" "pass|" "$line"
done
instw="$work/instw"
mkdir -p "$instw/.git"
printf 'weight npm ci 3\n' > "$instw/.cc-hostq"
weight_case "a declared weight wins over an install's 1" "queued $instw|npm%20ci -|3" "npm ci" "$instw"

# A line of several pieces is as heavy as its heaviest piece, in any order.
weight_case "an install, then a test" "queued $plain|npm%20test -|" "npm ci && npm test"
weight_case "a test, then an install" "queued $plain|npm%20test -|" "npm test && npm ci"
weight_case "an install and a test in bash -c" "queued $plain|npm%20test -|" "bash -c 'npm ci && npm test'"
weight_case "two installs" "queued $plain|npm%20ci -|1" "npm ci && npm i"
weight_case "a device operation, then an install" "queued $plain|adb%20-s%20emu1%20install%20a.apk device:android:emu1|1" "adb -s emu1 install a.apk && npm ci"
weight_case "an install, then a declared weight" "queued $decl|make%20build -|7" "npm ci && make build" "$decl"
weight_case "a declared weight, then none" "queued $decl|cargo%20test -|" "make build && cargo test" "$decl"

# A make command of several targets is matched target by target.
weight_case "make: an excluded target beside a declared weight" "queued $decl|make%20test-lint%20build -|7" "make test-lint build" "$decl"
weight_case "make: a declared weight beside a target with none" "queued $decl|make%20build%20check -|" "make build check" "$decl"
weight_case "make: excluded targets only" "pass|" "make test-lint test-lint2" "$decl"
for line in "make check-push check" "make check check-push" "make check-push CHECK_PUSH_SECTIONS=1 check" "make check-push-verify check"; do
  got=$(clsw "$line")
  [[ "$got" == queued\ *" -|" ]] && ok "weight: $line is queued with no declared weight" || bad "weight: $line is queued with no declared weight" "got [$got]"
done
for line in "make check-items check-push" "make check-push check-items"; do
  got=$(clsw "$line")
  [[ "$got" == queued\ *" -|4" ]] && ok "weight: $line weighs 4" || bad "weight: $line weighs 4" "got [$got]"
done

# --- the engine: running ---------------------------------------------------------

fresh
out=$(bash "$engine" run -- sh -c 'echo "$CC_HOSTQ_LEASE"; exit 3' 2> "$work/e.err")
rc=$?
[[ "$rc" == 3 ]] && ok "run: ends with the command's exit status" || bad "run: ends with the command's exit status" "rc=$rc"
[[ "$out" == a-* ]] && ok "run: CC_HOSTQ_LEASE names the lease" || bad "run: CC_HOSTQ_LEASE names the lease" "out=[$out]"
check "run: the lease is gone afterwards" is_n leases 0
[[ "$(cat "$CC_HOSTQ_DIR/format")" == "cc-hostq v1" ]] && ok "run: the store carries its format" || bad "run: the store carries its format"
out=$(echo piped | bash "$engine" run -- cat)
[[ "$out" == piped ]] && ok "run: the command keeps standard input" || bad "run: the command keeps standard input" "out=[$out]"

fresh
CC_PIPELINE_RUN_ID=x bash "$engine" run -- sh -c 'echo "$CC_HOSTQ_LEASE"' > "$work/k.out" 2>&1
[[ "$(cat "$work/k.out")" == b-* ]] && ok "run: a pipeline run waits as unattended" || bad "run: a pipeline run waits as unattended" "$(cat "$work/k.out")"

# --- the engine: a broken queue opens ------------------------------------------------

fresh
mkdir -p "$CC_HOSTQ_DIR"
echo "cc-hostq v0" > "$CC_HOSTQ_DIR/format"
out=$(bash "$engine" run -- echo ran 2> "$work/b.err")
[[ "$out" == ran ]] && grep -q '큐 고장' "$work/b.err" && grep -q $'\t고장 때 열림\t' "$CC_HOSTQ_DIR/bypass.log" \
  && ok "broken: a foreign format runs the command with a warning" || bad "broken: a foreign format runs the command with a warning" "$(cat "$work/b.err")"

# Starts an engine that takes the queue lock and keeps it until it is killed;
# its pid is in $lp.
lock_hold() {
  rm -f "$work/lock.in"
  bash -c '. "$1"; hq_store_init; HQ_MY_FP=$(hq_fp $$); hq_lock || exit 1
    : > "$2"; while kill -0 "$3" 2>/dev/null; do sleep 0.2; done' _ "$engine" "$work/lock.in" "$$" > /dev/null 2>&1 &
  lp=$!
  holders+=("$lp")
  wait_until test -e "$work/lock.in" || bad "lock: the fixture holds the lock"
}
kill9() {
  kill -KILL "$1" 2>/dev/null
  wait "$1" 2>/dev/null
}

fresh
lock_hold
read -r op ofp < "$CC_HOSTQ_DIR/lock/owner"
[[ "$op" == "$lp" && -n "$ofp" ]] && ok "lock: owner names the holder and its start time" || bad "lock: owner names the holder and its start time" "[$op $ofp]"
out=$(HOSTQ_TEST_LOCK_SECS=1 bash "$engine" run -- echo ran 2> "$work/l.err")
[[ "$out" == ran ]] && grep -q '잠금을 1초 안에 잡지 못함' "$work/l.err" \
  && ok "broken: a lock not taken in time opens" || bad "broken: a lock not taken in time opens" "$(cat "$work/l.err")"
kill9 "$lp"
out=$(HOSTQ_TEST_LOCK_SECS=4 bash "$engine" run -- echo ran 2> "$work/l2.err")
[[ "$out" == ran ]] && ! grep -q '고장' "$work/l2.err" && ok "lock: a dead owner's lock is taken over" || bad "lock: a dead owner's lock is taken over" "$(cat "$work/l2.err")"

# Two engines find the same dead holder. The slow one reads that verdict, and
# before it acts the fast one takes the lock over and keeps it.
fresh
lock_hold
dead=$lp
kill9 "$dead"
rm -f "$work/slow.read" "$work/lock.in"
HOSTQ_TEST_LOCK_SECS=2 bash -c '. "$1"; HQ_MY_FP=$(hq_fp $$)
  eval "real_$(declare -f hq_fp)"
  hq_fp() {
    local v
    v=$(real_hq_fp "$1")
    if [ "$1" = "$DEAD" ]; then
      : > "$READ"
      while [ ! -e "$FAST" ]; do sleep 0.1; kill -0 "$SUITE" 2>/dev/null || exit 1; done
    fi
    printf "%s" "$v"
  }
  DEAD=$2 READ=$3 FAST=$4 SUITE=$5
  hq_lock && echo took; HQ_LOCKED=1; hq_unlock; echo end' _ "$engine" "$dead" "$work/slow.read" "$work/lock.in" "$$" > "$work/slow.out" 2>&1 &
slow=$!
holders+=("$slow")
wait_until test -e "$work/slow.read" || bad "lock: the slow engine reads the dead holder"
lock_hold
wait "$slow"
read -r op ofp < "$CC_HOSTQ_DIR/lock/owner"
[[ "$(cat "$work/slow.out")" == end && "$op" == "$lp" ]] \
  && ok "lock: a stale verdict neither takes nor frees the lock another engine took over" || bad "lock: a stale verdict neither takes nor frees the lock another engine took over" "$(cat "$work/slow.out") owner=$op fast=$lp"
out=$(. "$engine"; HQ_MY_FP=x; HQ_TOKEN="t.$$.x"; mkdir "$HQ_DIR/lock/$HQ_TOKEN"; hq_lock_settle || echo "withdrawn $(count "$HQ_DIR/lock")")
[[ "$out" == "withdrawn 2" ]] && ok "lock: a token placed in a held lock is withdrawn" || bad "lock: a token placed in a held lock is withdrawn" "$out"
kill9 "$lp"

fresh
mkdir -p "$CC_HOSTQ_DIR/lock"
out=$(HOSTQ_TEST_LOCK_SECS=60 bash "$engine" run -- echo ran 2> "$work/l3.err")
[[ "$out" == ran && ! -s "$work/l3.err" ]] && ok "lock: a lock whose maker died before marking it is cleared" || bad "lock: a lock whose maker died before marking it is cleared" "$(cat "$work/l3.err")"

fresh
bash -c '. "$1"; hq_conf_load; hq_store_init; HQ_MY_FP=$(hq_fp $$); O_KIND=ci
  hq_ticket_put() { kill -TERM $$; sleep 0.1; }
  hq_enqueue_wait x' _ "$engine" > /dev/null 2>&1
rc=$?
[[ "$rc" == 143 && ! -e "$CC_HOSTQ_DIR/lock" ]] && ok "signal: TERM under the first lock frees it" || bad "signal: TERM under the first lock frees it" "rc=$rc"

# --- the engine: settings ------------------------------------------------------------

fresh
printf 'HOSTQ_DISABLE=1\n' > "$conf"
out=$(bash "$engine" run -- sh -c 'echo "[${CC_HOSTQ_LEASE:-}]"')
[[ "$out" == "[]" && ! -e "$CC_HOSTQ_DIR" ]] && ok "settings: HOSTQ_DISABLE=1 in the file runs the command directly" || bad "settings: HOSTQ_DISABLE=1 in the file runs the command directly" "out=[$out]"
fresh
out=$(HOSTQ_DISABLE=1 bash "$engine" run -- sh -c 'echo "[${CC_HOSTQ_LEASE:-}]"')
[[ "$out" == "[a-"* ]] && ok "settings: HOSTQ_DISABLE in the environment does nothing" || bad "settings: HOSTQ_DISABLE in the environment does nothing" "out=[$out]"
fresh
printf 'HOSTQ_CAPACITY=abc\nnot a setting\nHOSTQ_NOPE=1\nci-device a b\nHOSTQ_LOAD_FACTOR=2.5\nHOSTQ_LIGHT_WEIGHT=0\n' > "$conf"
out=$(bash "$engine" run -- echo ran 2> "$work/c.err")
n=$(grep -c '경고 — 설정' "$work/c.err")
[[ "$out" == ran && "$n" == 5 ]] && ok "settings: bad lines are warned about and ignored" || bad "settings: bad lines are warned about and ignored" "n=$n $(cat "$work/c.err")"

# --- the engine: admission ------------------------------------------------------------

fresh
set_load 99
hold --weight 99
st=$(bash "$engine" status)
[[ "$st" == *"무게 2 "* ]] && ok "admission: the first run goes in under any load, its weight capped at half" || bad "admission: the first run goes in under any load, its weight capped at half" "$st"
drop "$holder"

fresh
hold --weight 2
h1=$holder
set_now 1000100
out=$(bash "$engine" run --weight 2 -- echo in 2>&1)
[[ "$out" == in ]] && ok "capacity: a run that fits goes in" || bad "capacity: a run that fits goes in" "$out"
set_now 1000150
hold --weight 2
h2=$holder
set_now 1000200
bgrun cap --weight 1 -- echo in
wait_until is_n tickets 1
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "capacity: a run that does not fit waits"; else bad "capacity: a run that does not fit waits"; fi
drop "$h2"
if wait_until gone "$bg"; then
  ok "capacity: the run goes in once a holder dies"
  grep -q $'\t거둔 표\t' "$CC_HOSTQ_DIR/bypass.log" && ok "reap: a dead holder's lease is logged" || bad "reap: a dead holder's lease is logged"
else
  bad "capacity: the run goes in once a holder dies"
fi
drop "$h1"

fresh
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
bgrun load --weight 2 -- echo in
sleep 0.6
if kill -0 "$bg" 2>/dev/null; then ok "load: a run waits while load1 is high"; else bad "load: a run waits while load1 is high"; fi
set_load 0.5
wait_until gone "$bg" && ok "load: the run goes in when the load drops" || bad "load: the run goes in when the load drops"
drop "$h1"

fresh
hold --weight 2
h1=$holder
set_now 1000005
bgrun settle --weight 2 -- echo in
sleep 0.6
if kill -0 "$bg" 2>/dev/null; then ok "settle: a run waits within the settle time"; else bad "settle: a run waits within the settle time"; fi
set_now 1000020
wait_until gone "$bg" && ok "settle: the run goes in after it" || bad "settle: the run goes in after it"
drop "$h1"

fresh
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
bgrun pb --kind 무인 -- sh -c "echo B >> '$work/order1'"
b1=$bg
wait_until is_n tickets 1
bgrun pa --kind 대화형 -- sh -c "echo A >> '$work/order1'"
a1=$bg
wait_until is_n tickets 2
drop "$h1"
set_load 0.1
wait_until gone "$a1"
wait_until gone "$b1"
[[ "$(cat "$work/order1" 2>/dev/null | tr -d '\n')" == AB ]] && ok "order: interactive goes before unattended" || bad "order: interactive goes before unattended" "$(cat "$work/order1" 2>/dev/null)"

fresh
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
bgrun ob --kind 무인 -- sh -c "echo B >> '$work/order2'"
b1=$bg
wait_until is_n tickets 1
set_now 1000800
bgrun oa --kind 대화형 -- sh -c "echo A >> '$work/order2'"
a1=$bg
wait_until is_n tickets 2
drop "$h1"
set_load 0.1
wait_until gone "$a1"
wait_until gone "$b1"
[[ "$(cat "$work/order2" 2>/dev/null | tr -d '\n')" == BA ]] && ok "order: an aged unattended run goes first" || bad "order: an aged unattended run goes first" "$(cat "$work/order2" 2>/dev/null)"

fresh
hold --weight 1 --device device:android:emu1
h1=$holder
set_now 1000100
bgrun dv1 --weight 1 --device 'device:android:*' -- echo one
d1=$bg
wait_until is_n tickets 1
bgrun dv2 --weight 1 --device device:ios:X -- echo two
d2=$bg
if wait_until gone "$d2"; then ok "device: a run on another device passes the one that waits"; else bad "device: a run on another device passes the one that waits"; fi
if kill -0 "$d1" 2>/dev/null; then ok "device: a platform-wide claim waits for that platform's lease"; else bad "device: a platform-wide claim waits for that platform's lease"; fi
drop "$h1"
wait_until gone "$d1" && ok "device: it goes in when the device is free" || bad "device: it goes in when the device is free"

# The build and device pieces are classified but never run: `true ||` skips them.
for dev in device:android:emu1 device:ios:U1; do
  fresh
  hold --weight 1 --device "$dev"
  h1=$holder
  set_now 1000100
  bgrun dvc --weight 1 -- bash -c 'true || flutter build apk || adb -s emu1 install a.apk || xcrun simctl boot U1; echo in'
  wait_until is_n tickets 1 || bad "device: the bash -c run queues ($dev)"
  sleep 0.5
  if kill -0 "$bg" 2>/dev/null; then ok "device: a bash -c run whose build comes first waits for $dev"; else bad "device: a bash -c run whose build comes first waits for $dev"; fi
  drop "$h1"
  wait_until gone "$bg" && [[ "$(cat "$work/dvc.out")" == in ]] && ok "device: it goes in when $dev is free" || bad "device: it goes in when $dev is free" "$(cat "$work/dvc.err")"
done

clash() { ( . "$engine"; hq_dev_clash "$1" "$2" ); }
both=device:android:emu1,device:ios:U1
clash "$both" device:ios:U1 && clash device:ios:U1 "$both" && clash "$both" 'device:ios:*' && clash 'device:android:*,device:ios:U2' "$both" \
  && ok "device: several keys clash when any one of them does" || bad "device: several keys clash when any one of them does"
! clash "$both" device:android:emu2 && ! clash device:ios:U2,device:android:emu2 "$both" && ! clash "$both" - && ! clash "" "$both" \
  && ok "device: several keys leave other devices free" || bad "device: several keys leave other devices free"

fresh
printf 'HOSTQ_CAPACITY=8\n' > "$conf"
hold --weight 4
h1=$holder
set_now 1000100
hold --weight 2
h2=$holder
set_now 1000200
bgrun hol1 --weight 4 -- echo big
x1=$bg
wait_until is_n tickets 1
set_now 1000201
bgrun hol2 --weight 2 -- echo small
x2=$bg
wait_until is_n tickets 2
sleep 0.6
if kill -0 "$x2" 2>/dev/null; then ok "order: a blocked head blocks the runs behind it"; else bad "order: a blocked head blocks the runs behind it"; fi
drop "$h1"
drop "$h2"
wait_until gone "$x1"
wait_until gone "$x2" && ok "order: both go in when room is made" || bad "order: both go in when room is made"

# --- the engine: the minimum share and the reason a ticket is held back -----------------
# A capacity of 8 gives a share of 4; the load line is 1.5 x 4 CPUs = 6.

# held <name> <used>/<capacity> <reason>: the summary line of status names the
# only ticket and gives exactly this reason.
held() {
  local got want
  got=$(bash "$engine" status | grep '^사용 무게 ')
  want="사용 무게 $2 · load1 $(cat "$loadf") · 막힘 $(ls "$CC_HOSTQ_DIR/tickets") $3"
  if [[ "$got" == "$want" ]]; then ok "$1"; else bad "$1" "got [$got] want [$want]"; fi
}

fresh
printf 'HOSTQ_CAPACITY=8\n' > "$conf"
hold --weight 2
h1=$holder
set_now 1000005
set_load 9
bgrun ms1 --weight 2 -- echo in
wait_until is_n tickets 1
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "share: a run within the share waits within the settle time"; else bad "share: a run within the share waits within the settle time"; fi
held "reason: the settle time alone holds back a run within the share" 2/8 "안정 10초 남음"
set_now 1000015
wait_until gone "$bg" && [[ "$(cat "$work/ms1.out")" == in && "$(cat "$loadf")" == 9 ]] \
  && ok "share: after it the run goes in while load1 is high" || bad "share: after it the run goes in while load1 is high" "$(cat "$work/ms1.err")"
kill "$bg" 2>/dev/null
drop "$h1"

fresh
printf 'HOSTQ_CAPACITY=8\n' > "$conf"
hold --weight 4
h1=$holder
set_now 1000005
set_load 9
bgrun ms2 --weight 2 -- echo in
wait_until is_n tickets 1
held "reason: the settle time and the load are both named" 4/8 "안정 10초 남음, 부하 선 6"
set_now 1000100
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "share: a run past the share waits while load1 is high"; else bad "share: a run past the share waits while load1 is high"; fi
held "reason: the load line" 4/8 "부하 선 6"
set_load 0.5
wait_until gone "$bg" && ok "share: it goes in when the load drops" || bad "share: it goes in when the load drops"
drop "$h1"

fresh
printf 'HOSTQ_CAPACITY=8\nHOSTQ_MIN_SHARE=0\n' > "$conf"
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
bgrun ms3 --weight 2 -- echo in
wait_until is_n tickets 1
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "share: HOSTQ_MIN_SHARE=0 leaves the load check to every run"; else bad "share: HOSTQ_MIN_SHARE=0 leaves the load check to every run"; fi
held "reason: the load line with the share off" 2/8 "부하 선 6"
drop "$h1"
wait_until gone "$bg"

# A heavy ticket within the share whose owner checks the load all the same: an
# older engine wrote it without `share=`, or the line does not read as a number.
# Its owner is alive and never lets it in, so the light run must pass it.
for line in "" "share=x"; do
  fresh
  printf 'HOSTQ_CAPACITY=8\n' > "$conf"
  hold --weight 2
  h1=$holder
  set_now 1000100
  set_load 9
  old=a-0001000050-0000000001-000001
  printf 'pid=%s\nfp=%s\nweight=2\ndevice=-\nkind=대화형\nkey=old\ncmd=old\narrived=1000050\nlight=0\n%s\n' \
    "$h1" "$( . "$engine"; hq_fp "$h1" )" "$line" > "$CC_HOSTQ_DIR/tickets/$old"
  held "reason: the load line for a heavy ticket with [$line] for its share" 2/8 "부하 선 6"
  bgrun ms7 --weight 1 -- echo in
  wait_until gone "$bg" && [[ "$(cat "$work/ms7.out")" == in && -f "$CC_HOSTQ_DIR/tickets/$old" ]] \
    && ok "share: a light run passes a heavy ticket with [$line] for its share" || bad "share: a light run passes a heavy ticket with [$line] for its share" "$(cat "$work/ms7.err")"
  kill "$bg" 2>/dev/null
  drop "$h1"
done

# share_of <settings>: the share those settings give, then the count of warnings.
share_of() {
  printf '%b' "$1" > "$conf"
  ( . "$engine"; hq_conf_load; printf '%s' "$C_MIN_SHARE" ) 2> "$work/ms.err"
  printf '|%s' "$(grep -c '경고 — 설정 .*HOSTQ_MIN_SHARE 는 0 이상의 정수여야 한다' "$work/ms.err")"
}
share_case() {
  local got
  got=$(share_of "$2")
  if [[ "$got" == "$3" ]]; then ok "share: $1"; else bad "share: $1" "got [$got] want [$3] $(cat "$work/ms.err")"; fi
}
fresh
share_case "the default is half the capacity, rounded down" 'HOSTQ_CAPACITY=9\n' "4|0"
share_case "the default follows the CPU count when no capacity is set" '' "2|0"
share_case "a set value is taken, whatever the order of the keys" 'HOSTQ_MIN_SHARE=3\nHOSTQ_CAPACITY=18\n' "3|0"
for v in abc -1 1.5 10000000 ''; do
  share_case "the value [$v] is warned about and the default is used" "HOSTQ_MIN_SHARE=$v\nHOSTQ_CAPACITY=18\n" "9|1"
done
rm -f "$conf"
got=$( . "$engine"; hq_conf_load; printf '%s' "$C_MIN_SHARE" )
[[ "$got" == 2 ]] && ok "share: the default stands without a settings file" || bad "share: the default stands without a settings file" "got [$got]"

# The leases hold the whole capacity of 4.
fresh
hold --weight 2
h1=$holder
set_now 1000100
hold --weight 2
h2=$holder
set_now 1000105
set_load 9
bgrun ms4 --weight 2 -- echo in
wait_until is_n tickets 1
held "reason: a heavy run names every condition it fails, in order" 4/4 "무게 6/4, 안정 10초 남음, 부하 선 6"
kill -TERM "$bg"
wait "$bg" 2>/dev/null
bgrun ms5 --weight 1 -- echo in
wait_until is_n tickets 1
held "reason: a light run names the capacity alone" 4/4 "무게 5/4"
kill -TERM "$bg"
wait "$bg" 2>/dev/null
drop "$h1"
drop "$h2"

fresh
hold --weight 1 --device device:android:emu1
h1=$holder
set_now 1000005
set_load 9
bgrun ms6 --weight 2 --device "device:android:*" -- echo in
wait_until is_n tickets 1
held "reason: a taken device is named alone, by the ticket's own key" 1/4 "장치 device:android:*"
kill -TERM "$bg"
wait "$bg" 2>/dev/null
[[ "$(bash "$engine" status | grep '^사용 무게 ')" == "사용 무게 1/4 · load1 9 · 막힘 없음" ]] \
  && ok "reason: with no ticket held back status says so" || bad "reason: with no ticket held back status says so" "$(bash "$engine" status)"

# The lease of a dead owner is still there for the next engine to reap.
drop "$h1"
store_state() { ( cd "$CC_HOSTQ_DIR" && grep -r '' tickets leases last-admit ); }
before=$(store_state)
bash "$engine" status > /dev/null
[[ -n "$before" && "$(leases)" == 1 && "$(store_state)" == "$before" ]] \
  && ok "status: it writes nothing and reaps nothing" || bad "status: it writes nothing and reaps nothing" "$(store_state)"

# --- the engine: a given arrival ------------------------------------------------------

# The name of the ticket whose engine pid is $1, or nothing.
tk_of() {
  local f p
  p=$(printf '%010d' "$1")
  for f in "$CC_HOSTQ_DIR"/tickets/[ab]-*-"$p"-*; do
    [[ -f "$f" ]] && { printf '%s' "${f##*/}"; return 0; }
  done
  return 0
}
tk_has() { [[ -n "$(tk_of "$1")" ]]; }
tk_arrived() { sed -n 's/^arrived=//p' "$CC_HOSTQ_DIR/tickets/$(tk_of "$1")" 2>/dev/null; }

fresh
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
bgrun ar1 --kind 무인 --weight 2 -- sh -c "echo B1 >> '$work/order3'"
b1=$bg
wait_until is_n tickets 1
set_now 1000200
bgrun ar2 --kind 무인 --weight 2 --arrived 1000050 -- sh -c "echo B2 >> '$work/order3'"
b2=$bg
wait_until is_n tickets 2
drop "$h1"
set_load 0.1
wait_until gone "$b1"
wait_until gone "$b2"
[[ "$(cat "$work/order3" 2>/dev/null | tr -d '\n')" == B2B1 ]] && ok "arrived: a later ticket given an earlier arrival goes first" || bad "arrived: a later ticket given an earlier arrival goes first" "$(cat "$work/order3" 2>/dev/null)"

fresh
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
bgrun ag1 --kind 무인 --weight 2 -- sh -c "echo B1 >> '$work/order4'"
b1=$bg
wait_until is_n tickets 1
set_now 1000150
bgrun ag2 --kind 대화형 --weight 2 -- sh -c "echo A >> '$work/order4'"
a1=$bg
wait_until is_n tickets 2
set_now 1000200
bgrun ag3 --kind 무인 --weight 2 --arrived 999000 -- sh -c "echo B2 >> '$work/order4'"
b2=$bg
wait_until is_n tickets 3
drop "$h1"
set_load 0.1
wait_until gone "$b1"
wait_until gone "$a1"
wait_until gone "$b2"
[[ "$(cat "$work/order4" 2>/dev/null | tr -d '\n')" == B2AB1 ]] && ok "arrived: an arrival older than the age limit goes ahead of the tickets already waiting" || bad "arrived: an arrival older than the age limit goes ahead of the tickets already waiting" "$(cat "$work/order4" 2>/dev/null)"

fresh
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
bgrun fut --kind 무인 --weight 2 --arrived 1000500 -- echo in
x1=$bg
bgrun env1 --kind 무인 --weight 2 -- echo in
x2=$bg
HQ_ARRIVED=5 bash "$engine" run --kind 무인 --weight 2 -- echo in > "$work/env2.out" 2> "$work/env2.err" &
x3=$!
bgrun plain --weight 2 -- echo in
x4=$bg
wait_until is_n tickets 4
[[ "$(tk_of "$x1")" == "b-0001000100-$(printf '%010d' "$x1")-000001" && "$(tk_arrived "$x1")" == 1000100 ]] \
  && ok "arrived: a time later than now is taken as now" || bad "arrived: a time later than now is taken as now" "$(tk_of "$x1") $(tk_arrived "$x1")"
[[ "$(tk_of "$x3")" == "b-0001000100-$(printf '%010d' "$x3")-000001" && "$(tk_arrived "$x3")" == 1000100 ]] \
  && ok "arrived: HQ_ARRIVED from the environment does not set the arrival" || bad "arrived: HQ_ARRIVED from the environment does not set the arrival" "$(tk_of "$x3") $(tk_arrived "$x3")"
[[ "$(tk_of "$x4")" == "a-0001000100-$(printf '%010d' "$x4")-000001" && "$(tk_arrived "$x4")" == 1000100 \
  && "$(tk_of "$x2")" == "b-0001000100-$(printf '%010d' "$x2")-000001" ]] \
  && ok "arrived: a run without the option names its ticket by the time it is written" || bad "arrived: a run without the option names its ticket by the time it is written" "$(tk_of "$x4") $(tk_arrived "$x4") $(tk_of "$x2")"
drop "$h1"
set_load 0.1
for p in "$x1" "$x2" "$x3" "$x4"; do wait_until gone "$p"; done

fresh
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
wait_holder > /dev/null 2>&1 &
h2=$!
holders+=("$h2")
bash "$engine" acquire --owner-pid "$h2" --kind 무인 --weight 2 > /dev/null 2>&1 &
x5=$!
wait_until is_n tickets 1
[[ "$(tk_of "$x5")" == "b-0001000100-$(printf '%010d' "$x5")-000001" && "$(tk_arrived "$x5")" == 1000100 ]] \
  && ok "arrived: an acquire without the option names its ticket by the time it is written" || bad "arrived: an acquire without the option names its ticket by the time it is written" "$(tk_of "$x5") $(tk_arrived "$x5")"
drop "$h1"
set_load 0.1
wait_until gone "$x5"
drop "$h2"

fresh
rcs=""
for v in abc '' -5 12x; do
  bash "$engine" run --arrived "$v" -- true > /dev/null 2>&1
  rcs="$rcs$?,"
done
bash "$engine" acquire --owner-pid $$ --arrived x1 > /dev/null 2>&1
rcs="$rcs$?,"
bash "$engine" release --owner-pid $$ --arrived 1000000 > /dev/null 2>&1
rcs="$rcs$?"
[[ "$rcs" == 2,2,2,2,2,2 ]] && ok "arrived: a value that is not digits, and the option on release, end 2" || bad "arrived: a value that is not digits, and the option on release, end 2" "$rcs"

# --- the engine: light runs ------------------------------------------------------------
# A light run that must not wait is started in the background and must end
# while the clock stays where the case put it.

fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
bgrun lt1 --weight 1 -- echo in
wait_until gone "$bg" && [[ "$(cat "$work/lt1.out")" == in && "$(now)" == 1000100 ]] \
  && ok "light: a light run goes in while load1 is high" || bad "light: a light run goes in while load1 is high" "$(cat "$work/lt1.err")"
drop "$h1"

fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
mkdir -p "$work/npmstub"
printf '#!/bin/sh\necho "npm $*"\n' > "$work/npmstub/npm"
chmod +x "$work/npmstub/npm"
PATH="$work/npmstub:$PATH" bgrun lt1n -- npm ci
wait_until gone "$bg" && [[ "$(cat "$work/lt1n.out")" == "npm ci" && "$(now)" == 1000100 ]] \
  && ok "light: npm ci goes in without --weight while load1 is high" || bad "light: npm ci goes in without --weight while load1 is high" "$(cat "$work/lt1n.err")"
drop "$h1"

fresh
hold --weight 2
h1=$holder
set_now 1000005
bgrun lt2 --weight 1 -- echo in
wait_until gone "$bg" && [[ "$(now)" == 1000005 ]] \
  && ok "light: a light run goes in within the settle time" || bad "light: a light run goes in within the settle time" "$(cat "$work/lt2.err")"
drop "$h1"

fresh
hold --weight 2
h1=$holder
set_now 1000010
bgrun lt3 --weight 1 -- echo in
wait_until gone "$bg"
[[ "$(cat "$CC_HOSTQ_DIR/last-admit")" == 1000000 ]] && ok "light: a light admission leaves last-admit alone" || bad "light: a light admission leaves last-admit alone" "$(cat "$CC_HOSTQ_DIR/last-admit")"
set_now 1000016
bgrun lt3b --weight 2 -- echo in
wait_until gone "$bg" && [[ "$(now)" == 1000016 ]] \
  && ok "light: the settle time counts from the last heavy admission" || bad "light: the settle time counts from the last heavy admission" "$(cat "$work/lt3b.err")"
drop "$h1"

fresh
hold --weight 2
h1=$holder
set_now 1000100
hold --weight 2
h2=$holder
bgrun lt4 --weight 1 -- echo in
wait_until is_n tickets 1
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "light: a light run waits for capacity"; else bad "light: a light run waits for capacity"; fi
drop "$h2"
wait_until gone "$bg" && ok "light: it goes in once capacity is free" || bad "light: it goes in once capacity is free"
drop "$h1"

fresh
hold --weight 1 --device device:android:emu1
h1=$holder
set_load 9
bgrun lt5 --weight 1 --device device:android:emu1 -- echo in
wait_until is_n tickets 1
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "light: a light run waits for its device"; else bad "light: a light run waits for its device"; fi
drop "$h1"
wait_until gone "$bg" && ok "light: it goes in once the device is free" || bad "light: it goes in once the device is free"

# A heavy ticket blocked by capacity: leases 2 and 1 of 4, the ticket weighs 2.
fresh
hold --weight 2
h1=$holder
set_now 1000100
hold --weight 1
h2=$holder
set_now 1000200
bgrun lt6h --weight 2 -- echo big
x1=$bg
wait_until is_n tickets 1
bgrun lt6 --weight 1 -- echo in
wait_until gone "$bg" && kill -0 "$x1" 2>/dev/null \
  && ok "light: a light run passes a heavy ticket blocked by capacity" || bad "light: a light run passes a heavy ticket blocked by capacity"
drop "$h1"
drop "$h2"
wait_until gone "$x1"

fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
bgrun lt7h --weight 2 -- echo big
x1=$bg
wait_until is_n tickets 1
bgrun lt7 --weight 1 -- echo in
wait_until gone "$bg" && kill -0 "$x1" 2>/dev/null \
  && ok "light: a light run passes a heavy ticket blocked by load" || bad "light: a light run passes a heavy ticket blocked by load"
set_load 0.1
wait_until gone "$x1" && ok "light: the passed heavy ticket goes in when the load drops" || bad "light: the passed heavy ticket goes in when the load drops"
drop "$h1"

# The heavy run keeps its lease until rel8 exists; the light run counts the
# leases when it starts, so 3 means the heavy run went in first.
fresh
hold --weight 2
h1=$holder
set_now 1000100
hold --weight 1
h2=$holder
set_now 1000200
bgrun lt8h --weight 2 -- sh -c "while [ ! -e '$work/rel8' ]; do sleep 0.1; done"
x1=$bg
wait_until is_n tickets 1
set_now 1000801
bgrun lt8 --weight 1 -- sh -c 'ls "$CC_HOSTQ_DIR/leases" | wc -l'
x2=$bg
wait_until is_n tickets 2
sleep 0.5
if kill -0 "$x2" 2>/dev/null; then ok "guard: a light run waits behind a heavy ticket blocked by capacity past HOSTQ_AGE_SECS"; else bad "guard: a light run waits behind a heavy ticket blocked by capacity past HOSTQ_AGE_SECS"; fi
drop "$h1"
wait_until gone "$x2"
[[ "$(tr -d ' ' < "$work/lt8.out")" == 3 ]] && ok "guard: the heavy ticket goes in first once room is made" || bad "guard: the heavy ticket goes in first once room is made" "$(cat "$work/lt8.out" "$work/lt8.err")"
touch "$work/rel8"
wait_until gone "$x1"
drop "$h2"

fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
bgrun lt9h --weight 2 -- echo big
x1=$bg
wait_until is_n tickets 1
set_now 1000800
bgrun lt9 --weight 1 -- echo in
wait_until gone "$bg" && kill -0 "$x1" 2>/dev/null \
  && ok "guard: a heavy ticket blocked only by load is passed however long it waited" || bad "guard: a heavy ticket blocked only by load is passed however long it waited"
set_load 0.1
wait_until gone "$x1"
drop "$h1"

# First runs: no measured weight. The pieces are classified but never run.
fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
bgrun lt10 -- bash -c 'true || adb -s emu1 shell input tap 1 2; echo in'
wait_until gone "$bg" && [[ "$(cat "$work/lt10.out")" == in ]] \
  && ok "light: a first run of device operations only goes in while load1 is high" || bad "light: a first run of device operations only goes in while load1 is high" "$(cat "$work/lt10.err")"
bgrun lt10b -- bash -c 'true || adb -s emu1 shell input tap 1 2 || make build; cat "$CC_HOSTQ_DIR/leases/$CC_HOSTQ_LEASE"'
wait_until gone "$bg" && grep -qx 'light=0' "$work/lt10b.out" && grep -qx 'rule=macos' "$work/lt10b.out" \
  && ok "light: a first run with a build beside the device operation is a heavy macos one" || bad "light: a first run with a build beside the device operation is a heavy macos one" "$(cat "$work/lt10b.out" "$work/lt10b.err")"
set_load 0.1
drop "$h1"

# The argument shape the gate builds: --kind 무인 --key <key> --device <device> --.
fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
bgrun lt10g --kind 무인 --key gate/devop --device device:android:emu1 -- bash -c 'true || adb -s emu1 shell input tap 1 2; echo in'
wait_until gone "$bg" && [[ "$(cat "$work/lt10g.out")" == in ]] \
  && ok "light: a first run of device operations with the gate's --key and --device goes in while load1 is high" || bad "light: a first run of device operations with the gate's --key and --device goes in while load1 is high" "$(cat "$work/lt10g.err")"
mkdir -p "$CC_HOSTQ_DIR/weights"
echo 3 > "$CC_HOSTQ_DIR/weights/gate%2Fdevop-heavy"
bgrun lt10m --kind 무인 --key gate/devop-heavy --device device:android:emu1 -- bash -c 'true || adb -s emu1 shell input tap 1 2; cat "$CC_HOSTQ_DIR/leases/$CC_HOSTQ_LEASE"'
wait_until gone "$bg" && grep -qx 'weight=2' "$work/lt10m.out" && grep -qx 'light=0' "$work/lt10m.out" \
  && ok "light: a measured weight above 1 comes before the device operation default" || bad "light: a measured weight above 1 comes before the device operation default" "$(cat "$work/lt10m.out" "$work/lt10m.err")"
grep -qx 'rule=macos' "$work/lt10m.out" && ok "macos: a heavy run with a device goes in at once beside a stay one while load1 is high" || bad "macos: a heavy run with a device goes in at once beside a stay one while load1 is high" "$(cat "$work/lt10m.out")"
set_load 0.1
drop "$h1"

# A device key with a space (a simulator name) stays whole in the admission order.
sdev='device:ios:iPhone 15'
fresh
hold --weight 2 --device "$sdev"
h1=$holder
set_now 1000100
bgrun lt13h --weight 2 --device "$sdev" -- echo in
x1=$bg
bgrun lt13 --weight 1 --device "$sdev" -- echo in
x2=$bg
wait_until is_n tickets 2
sleep 0.5
if kill -0 "$x1" 2>/dev/null && kill -0 "$x2" 2>/dev/null; then ok "device: heavy and light runs wait for a device key with a space"; else bad "device: heavy and light runs wait for a device key with a space"; fi
drop "$h1"
wait_until gone "$x1" && wait_until gone "$x2" && ok "device: they go in once that device is free" || bad "device: they go in once that device is free"

fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
bgrun lt14 --weight 1 --device "$sdev" -- echo in
wait_until gone "$bg" && [[ "$(cat "$work/lt14.out")" == in ]] \
  && ok "light: a light run on a free device key with a space goes in while load1 is high" || bad "light: a light run on a free device key with a space goes in while load1 is high" "$(cat "$work/lt14.err")"
drop "$h1"

fresh
printf 'HOSTQ_CAPACITY=4\nHOSTQ_LIGHT_WEIGHT=2\n' > "$conf"
hold --weight 1
h1=$holder
set_load 9
bgrun lt11 --weight 2 -- echo in
wait_until gone "$bg" && ok "light: HOSTQ_LIGHT_WEIGHT=2 makes a weight 2 run light" || bad "light: HOSTQ_LIGHT_WEIGHT=2 makes a weight 2 run light" "$(cat "$work/lt11.err")"
drop "$h1"

fresh
printf 'HOSTQ_CAPACITY=2\n' > "$conf"
hold --weight 1
h1=$holder
set_now 1000100
set_load 9
bgrun lt12 --weight 4 -- echo in
wait_until is_n tickets 1
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "light: lightness is judged before the half-capacity cap"; else bad "light: lightness is judged before the half-capacity cap"; fi
set_load 0.1
wait_until gone "$bg"
drop "$h1"

# --- the engine: weights -------------------------------------------------------------

fresh
bash "$engine" run --key test/key -- sh -c "echo 1000030 > '$nowf'" > /dev/null 2>&1
[[ "$(head -n 1 "$CC_HOSTQ_DIR/weights/test%2Fkey" 2>/dev/null)" == 1 ]] && ok "weight: a run of 10 seconds or more is measured" || bad "weight: a run of 10 seconds or more is measured"
bash "$engine" run --key short/key -- sh -c "echo 1000035 > '$nowf'" > /dev/null 2>&1
[[ ! -e "$CC_HOSTQ_DIR/weights/short%2Fkey" ]] && ok "weight: a shorter run is not" || bad "weight: a shorter run is not"
calc=$( . "$engine"; hq_weight_calc 40000 10; printf ' '; hq_weight_calc 1000 10; printf ' '; hq_weight_calc 99999 9 )
[[ "$calc" == "4 1 " ]] && ok "weight: max(1, ceil(cpu / wall - 0.25))" || bad "weight: max(1, ceil(cpu / wall - 0.25))" "[$calc]"
fresh
mkdir -p "$CC_HOSTQ_DIR/weights"
echo 3 > "$CC_HOSTQ_DIR/weights/m"
hold --weight 1
h1=$holder
set_load 9
set_now 1000100
bgrun wm --key m -- true
wait_until is_n tickets 1
st=$(bash "$engine" status)
[[ "$st" == *"표 "*"무게 2 "* ]] && ok "weight: a measured weight is capped at half the capacity" || bad "weight: a measured weight is capped at half the capacity" "$st"

# --- the engine: progress, signals, nesting -------------------------------------------

# 0 once the waiting run has reported; else moves the clock 70 seconds on.
reported() {
  grep -Eq '^hostq: 대기 [0-9]+초 — 앞 0개 · 사용 무게 1/4 · load1 9 · 예상 시작 최소 0분 뒤\([0-9]{2}:[0-9]{2} 이후\) · 끝 모름\(이 실행의 기록 없음\) · 근거 없는 실행 1개 · 하나씩 돌 때 기준 · 막힘 부하 선 6$' "$work/wm.err" && return 0
  set_now $(($(now) + 70))
  return 1
}
wait_until reported \
  && ok "progress: a waiting run reports every 60 seconds" || bad "progress: a waiting run reports every 60 seconds" "$(cat "$work/wm.err")"
kill -TERM "$bg"
wait "$bg"
rc=$?
[[ "$rc" == 143 && "$(tickets)" == 0 ]] && ok "signal: TERM while waiting removes the ticket and exits 143" || bad "signal: TERM while waiting removes the ticket and exits 143" "rc=$rc tickets=$(tickets)"
drop "$h1"

fresh
bgrun sig -- sleep 30
wait_until is_n leases 1
kill -TERM "$bg"
wait "$bg"
rc=$?
[[ "$rc" == 143 && "$(leases)" == 0 ]] && ok "signal: TERM while running reaches the command and frees the lease" || bad "signal: TERM while running reaches the command and frees the lease" "rc=$rc leases=$(leases)"

# The stub `perl` holds the moment between the start of the engine's child and
# the exec of the command: it writes `win.up`, waits for `win.go` and then
# becomes the real perl. A signal it gets while it waits is noted in `win.sig`
# and lost, as one sent to a child that has not exec'd yet is.
realperl=$(command -v perl)
pbin="$work/pbin"
mkdir -p "$pbin"
{
  printf '#!/bin/sh\n'
  for s in TERM HUP INT; do printf 'trap '\''echo %s >> "%s"'\'' %s\n' "$s" "$work/win.sig" "$s"; done
  printf ': > "%s"\n' "$work/win.up"
  printf 'while [ ! -e "%s" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\n' "$work/win.go" "$$"
  printf 'trap - TERM HUP INT\nexec "%s" "$@"\n' "$realperl"
} > "$pbin/perl"
chmod +x "$pbin/perl"
# The stub `mv` holds the moment the lease file is placed: it does the move, then
# writes `win.up` and waits for `win.go` when the target is a lease. The move that
# frees a lease has another target name, so it is not held.
realmv=$(command -v mv)
mbin="$work/mbin"
mkdir -p "$mbin"
{
  printf '#!/bin/sh\n"%s" "$@"\nrc=$?\n' "$realmv"
  printf 'for a; do last=$a; done\ncase "$last" in\n  */leases/[ab]-*)\n'
  printf '    : > "%s"\n' "$work/win.up"
  printf '    while [ ! -e "%s" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\n' "$work/win.go" "$$"
  printf '    ;;\nesac\nexit "$rc"\n'
} > "$mbin/mv"
chmod +x "$mbin/mv"
# The stub `mktemp` holds the moment the directory for the launcher's files is
# made: it writes `win.up`, waits for `win.go`, makes the directory and notes it in
# `win.made`. It has no traps, so a signal ends it unless the engine shields it.
# With WIN_FAIL=1 the first such call fails after the wait, as one a signal ended.
realmktemp=$(command -v mktemp)
tbin="$work/tbin"
mkdir -p "$tbin"
{
  printf '#!/bin/sh\ncase "$*" in\n  */cc-hostq-run.*) ;;\n  *) exec "%s" "$@" ;;\nesac\n' "$realmktemp"
  printf ': > "%s"\n' "$work/win.up"
  printf 'while [ ! -e "%s" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\n' "$work/win.go" "$$"
  printf 'if [ "${WIN_FAIL:-}" = 1 ] && [ ! -e "%s" ]; then : > "%s"; exit 1; fi\n' "$work/win.failed" "$work/win.failed"
  printf '"%s" "$@" || exit 1\n: > "%s"\n' "$realmktemp" "$work/win.made"
} > "$tbin/mktemp"
chmod +x "$tbin/mktemp"
# win_case <stub directory> <signal> <exit status> <test name> [group]
# With `group` the engine leads a process group of its own and the signal goes to
# the whole group; the directory must then have been made in spite of it. The
# request, which had its place already, is written down as given up.
win_case() {
  local rc to ev
  rm -f "$work"/win.*
  fresh
  [[ "${5:-}" != group ]] || set -m
  PATH="$1:$PATH" bgrun win -- sh -c ": > '$work/win.started'; sleep 5"
  set +m
  to=$bg
  if [[ "${5:-}" == group ]]; then to="-$bg"; else : > "$work/win.made"; fi
  wait_until test -e "$work/win.up"
  kill "-$2" -- "$to"
  sleep 0.3
  : > "$work/win.go"
  wait "$bg"
  rc=$?
  ev=$(cat "$CC_HOSTQ_DIR"/starts/*.tsv 2>/dev/null | cut -f 2)
  if [[ "$rc" == "$3" && "$ev" == 포기 && "$(leases)" == 0 && "$(tickets)" == 0 && -e "$work/win.made" && ! -e "$work/win.sig" && ! -e "$work/win.started" ]]; then
    ok "$4"
  else
    bad "$4" "rc=$rc events=[$ev] leases=$(leases) tickets=$(tickets) made=$([[ -e "$work/win.made" ]] && echo yes || echo no) sent to the child=[$(cat "$work/win.sig" 2>/dev/null)] started=$([[ -e "$work/win.started" ]] && echo yes || echo no)"
  fi
}
win_case "$mbin" TERM 143 "signal: TERM as the lease is placed frees it without starting the command"
win_case "$mbin" HUP 129 "signal: HUP as the lease is placed frees it without starting the command"
win_case "$pbin" TERM 143 "signal: TERM before the command starts ends the run without starting it"
win_case "$pbin" HUP 129 "signal: HUP before the command starts ends the run without starting it"
win_case "$tbin" TERM 143 "signal: TERM to the group as the launch directory is made ends the run without starting the command" group
win_case "$tbin" HUP 129 "signal: HUP to the group as the launch directory is made ends the run without starting the command" group
WIN_FAIL=1 win_case "$tbin" TERM 143 "signal: a launch directory that a signal kept from being made is tried once more" group

# The command ends half a second after it was let go, so a second signal would
# still be counted; it is let go too when no signal came.
fresh
bgrun once -- sh -c "trap 'echo TERM >> \"$work/once.sig\"' TERM; : > '$work/once.up'
  while [ ! -e '$work/once.go' ] && kill -0 $$ 2>/dev/null; do sleep 0.1; done
  sleep 0.5; exit 143"
wait_until test -e "$work/once.up"
kill -TERM "$bg"
wait_until test -s "$work/once.sig"
: > "$work/once.go"
wait "$bg"
rc=$?
n=$(grep -c . "$work/once.sig" 2>/dev/null)
[[ "$rc" == 143 && "$n" == 1 && "$(leases)" == 0 ]] && ok "signal: TERM while running reaches the command exactly once" || bad "signal: TERM while running reaches the command exactly once" "rc=$rc times=$n leases=$(leases)"

fresh
out=$(bash "$engine" run -- bash "$engine" run -- echo inner 2>&1)
[[ "$out" == inner ]] && ok "nesting: a run inside an admitted run goes straight through" || bad "nesting: a run inside an admitted run goes straight through" "$out"
hold --weight 1
h1=$holder
lname=$(cd "$CC_HOSTQ_DIR/leases" && ls)
CC_HOSTQ_LEASE=$lname bgrun fake -- echo fake
wait_until is_n tickets 1
sleep 0.4
if kill -0 "$bg" 2>/dev/null; then ok "nesting: a borrowed CC_HOSTQ_LEASE does not skip the queue"; else bad "nesting: a borrowed CC_HOSTQ_LEASE does not skip the queue"; fi
kill -TERM "$bg"
wait "$bg" 2>/dev/null
drop "$h1"

out=$(bash "$engine" run -- bash -c 'bash "$1" acquire --owner-pid $$ 2>&1; echo "rc=$?"' _ "$engine")
[[ "$out" == *"hostq: 중첩 — 리스를 새로 쓰지 않음"*"rc=0" && "$(leases)" == 0 ]] \
  && ok "nesting: acquire under an admitted run writes no lease and exits 0" || bad "nesting: acquire under an admitted run writes no lease and exits 0" "$out"
hold --weight 1
grep -qx 'role=-' "$CC_HOSTQ_DIR"/leases/a-* && ok "acquire: the lease reads role=-" || bad "acquire: the lease reads role=-" "$(cat "$CC_HOSTQ_DIR"/leases/a-*)"
drop "$holder"

# --- the engine: the pause of a waiting run ----------------------------------------------

# Without its pipe the engine pauses with `sleep`. A stand-in writes down each
# whole-second pause and ends it when the case says so, so the case holds the
# lengths of the pauses and takes no time of its own. `<dir>/naps` holds them,
# `<dir>/go.<n>` ends the n-th.
napbin="$work/napbin"
mkdir -p "$napbin"
real_sleep=$(command -v sleep)
cat > "$napbin/sleep" <<EOF
#!/usr/bin/env bash
case "\$1" in *.*) exec "$real_sleep" "\$1" ;; esac
echo "\$1" >> "\$NAP_DIR/naps"
n=\$(wc -l < "\$NAP_DIR/naps" | tr -d ' ')
i=0
until [ -e "\$NAP_DIR/go.\$n" ] || [ "\$i" -ge 2400 ]; do "$real_sleep" 0.05; i=\$((i + 1)); done
EOF
printf '#!/bin/bash\nexit 1\n' > "$napbin/mkfifo"
chmod +x "$napbin"/*
napping() { [[ -f "$NAP_DIR/naps" && "$(wc -l < "$NAP_DIR/naps" | tr -d ' ')" == "$1" ]]; }
naps() { tr '\n' ' ' < "$NAP_DIR/naps"; }

fresh
hold --weight 4
h1=$holder
export NAP_DIR="$work/naps"
mkdir -p "$NAP_DIR"
PATH="$napbin:$PATH" HOSTQ_TEST_POLL="" bgrun nap --weight 4 -- echo in
wait_until napping 1
for n in 1 2 3 4 5; do
  : > "$NAP_DIR/go.$n"
  wait_until napping $((n + 1))
done
[[ "$(naps)" == "2 2 2 2 2 2 " ]] \
  && ok "pause: each one lasts 2 seconds, however long nothing changes" || bad "pause: each one lasts 2 seconds, however long nothing changes" "$(naps)"
[[ "$(tickets)" == 1 && ! -e "$CC_HOSTQ_DIR/waits" ]] \
  && ok "pause: the waiting run keeps nothing in the store but its ticket" || bad "pause: the waiting run keeps nothing in the store but its ticket" "$(ls "$CC_HOSTQ_DIR")"
bash "$engine" release --owner-pid "$h1" > /dev/null 2>&1
: > "$NAP_DIR/go.6"
wait_until gone "$bg"
[[ "$(cat "$work/nap.out") $(naps)" == "in 2 2 2 2 2 2 " ]] \
  && ok "pause: a place given back is taken at the end of the pause" || bad "pause: a place given back is taken at the end of the pause" "$(naps) $(cat "$work/nap.out")"
unset NAP_DIR
drop "$h1"

# --- the engine: a run that has ended --------------------------------------------------

# as <run> <stage> <command…>: the command with the pipeline values of a stage,
# an empty one left out.
as() {
  local run=$1 stage=$2
  shift 2
  if [[ -n "$stage" ]]; then
    CC_PIPELINE_RUN_ID=$run CC_PIPELINE_STAGE_ID=$stage "$@"
  else
    CC_PIPELINE_RUN_ID=$run "$@"
  fi
}
cancel() { bash "$engine" cancel "$@"; }

fresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
as R1 A#1 bgrun cn1 --weight 2 -- true
c1=$bg
wait_until is_n tickets 1
got=$(grep -hE '^(run|stage)=' "$CC_HOSTQ_DIR"/tickets/* | tr '\n' ' ')
[[ "$got" == "run=R1 stage=A#1 " ]] && ok "cancel: a ticket names its run and stage" || bad "cancel: a ticket names its run and stage" "$got"
got=$(grep -hE '^(run|stage)=' "$CC_HOSTQ_DIR"/leases/* | tr '\n' ' ')
[[ "$got" == "run=- stage=- " ]] && ok "cancel: an entry from outside a run reads run=- and stage=-" || bad "cancel: an entry from outside a run reads run=- and stage=-" "$got"
st=$(bash "$engine" status)
[[ "$st" == *"런 R1 · 스테이지 A#1 · 대기 "* && "$st" == *"런 - · 스테이지 - · 입장 "* ]] \
  && ok "status: each line names the run and the stage" || bad "status: each line names the run and the stage" "$st"

as R2 A#1 bgrun cn2 --weight 2 -- true
c2=$bg
as R1 "" bgrun cn3 --weight 2 -- true
c3=$bg
wait_until is_n tickets 3
set_now 1000300
as R1 "" bgrun cn4 --weight 2 -- true
c4=$bg
wait_until is_n tickets 4
got=$(cancel --run R1 --ended 1000200 2> "$work/cn.err")
rc=$?
[[ "$rc" == 0 && "$got" == "stage=A#1" ]] && ok "cancel: it names the stage of an entry it stops" || bad "cancel: it names the stage of an entry it stops" "rc=$rc [$got] $(cat "$work/cn.err")"
wait "$c1"
rc=$?
[[ "$rc" == 143 ]] && ok "cancel: a waiting stage run ends with 143" || bad "cancel: a waiting stage run ends with 143" "rc=$rc"
wait "$c3"
rc=$?
[[ "$rc" == 143 ]] && ok "cancel: an entry without a stage that arrived before the end is stopped" || bad "cancel: an entry without a stage that arrived before the end is stopped" "rc=$rc"
sleep 0.5
if kill -0 "$c2" 2>/dev/null; then ok "cancel: another run's ticket stays"; else bad "cancel: another run's ticket stays"; fi
if kill -0 "$c4" 2>/dev/null; then ok "cancel: an entry without a stage that arrived after the end stays"; else bad "cancel: an entry without a stage that arrived after the end stays"; fi
check "cancel: only the stopped tickets are gone" is_n tickets 2
got=$(cancel --run R1 --ended 1000200 2>&1)
[[ -z "$got" ]] && is_n tickets 2 && ok "cancel: a second call changes nothing" || bad "cancel: a second call changes nothing" "$got"
kill -TERM "$c2" "$c4"
wait "$c2" "$c4" 2>/dev/null
drop "$h1"

# An admitted run: everything below the engine goes, the engine then frees the
# lease itself. Another run's admitted work goes on.
fresh
rm -f "$work/cg1" "$work/cg2"
as R1 A#1 bgrun cl1 --weight 1 -- bash -c 'sleep 60 & echo $! > "$1.n"; mv "$1.n" "$1"; wait' _ "$work/cg1"
c1=$bg
set_now 1000100
as R2 B#1 bgrun cl2 --weight 1 -- bash -c 'sleep 60 & echo $! > "$1.n"; mv "$1.n" "$1"; wait' _ "$work/cg2"
c2=$bg
wait_until test -e "$work/cg1" && wait_until test -e "$work/cg2" || bad "cancel: the fixture runs start"
got=$(cancel --run R1 --ended 1000200 2>&1)
[[ "$got" == "stage=A#1" ]] && gone "$(cat "$work/cg1")" && ok "cancel: an admitted run's grandchild is stopped" || bad "cancel: an admitted run's grandchild is stopped" "$got"
wait "$c1"
rc=$?
[[ "$rc" == 143 ]] && is_n leases 1 && ok "cancel: its engine ends with 143 and frees the lease" || bad "cancel: its engine ends with 143 and frees the lease" "rc=$rc leases=$(leases)"
if kill -0 "$c2" 2>/dev/null && kill -0 "$(cat "$work/cg2")" 2>/dev/null; then ok "cancel: another run's command goes on"; else bad "cancel: another run's command goes on"; fi
kill -TERM "$c2"
wait "$c2" 2>/dev/null

# A lease taken by `acquire` belongs to the shell that asked: what it started
# is stopped, the shell itself lives.
fresh
rm -f "$work/cs1" "$work/cs2"
bash -c 'sleep 60 & echo $! > "$1.n"; mv "$1.n" "$1"; wait; : > "$2"; while kill -0 "$3" 2>/dev/null; do sleep 0.2; done' \
  _ "$work/cs1" "$work/cs2" "$$" > /dev/null 2>&1 &
osh=$!
holders+=("$osh")
wait_until test -e "$work/cs1" || bad "cancel: the fixture shell starts"
as R1 A#1 bash "$engine" acquire --owner-pid "$osh" > /dev/null 2>&1
got=$(cancel --run R1 --ended 1000200 2>&1)
[[ "$got" == "stage=A#1" ]] && wait_until test -e "$work/cs2" && gone "$(cat "$work/cs1")" && kill -0 "$osh" 2>/dev/null \
  && ok "cancel: what is below an acquiring shell stops and the shell lives" || bad "cancel: what is below an acquiring shell stops and the shell lives" "$got"
check "cancel: the shell's lease is left to its release" is_n leases 1
drop "$osh"

fresh
rm -f "$work/ck"
as R1 A#1 bgrun ck -- bash -c 'trap "" TERM; echo $$ > "$1.n"; mv "$1.n" "$1"; for i in $(seq 1 300); do sleep 0.2; done' _ "$work/ck"
wait_until test -e "$work/ck" || bad "cancel: the fixture run starts"
t0=$(date +%s)
cancel --run R1 --ended 1000200 > /dev/null 2>&1
took=$(($(date +%s) - t0))
wait_until gone "$(cat "$work/ck")" && [[ "$took" -ge 9 ]] \
  && ok "cancel: what ignores TERM gets KILL after the grace" || bad "cancel: what ignores TERM gets KILL after the grace" "took=$took"
wait "$bg" 2>/dev/null

# A pid that was reused: the record's start time is not the process's.
fresh
hold --weight 1
bash "$engine" release --owner-pid "$holder" > /dev/null 2>&1
printf 'pid=%s\nfp=Thu Jan 1 00:00:00 1970\nweight=1\nkind=무인\narrived=1000000\nrun=R1\nstage=A#1\n' "$holder" > "$CC_HOSTQ_DIR/tickets/b-reused"
got=$(cancel --run R1 --ended 1000200 2>&1)
[[ -z "$got" ]] && kill -0 "$holder" 2>/dev/null && ok "cancel: a process with another start time is not signalled" || bad "cancel: a process with another start time is not signalled" "$got"
drop "$holder"

fresh
got=$(as R1 A#1 bash "$engine" run -- bash -c 'bash "$1" cancel --run R1 --ended 1000200; echo "rc=$?"' _ "$engine" 2>&1)
[[ "$got" == "rc=0" ]] && ok "cancel: it leaves itself and its ancestors alone" || bad "cancel: it leaves itself and its ancestors alone" "$got"

fresh
cancel --run R1 --ended 1000200 > "$work/cu.out" 2>&1
rc=$?
[[ "$rc" == 0 && ! -s "$work/cu.out" && ! -e "$CC_HOSTQ_DIR" ]] && ok "cancel: with no store there is nothing to do" || bad "cancel: with no store there is nothing to do" "rc=$rc $(cat "$work/cu.out")"
got=""
cancel --ended 1 > /dev/null 2>&1; got="$got$? "
cancel --run R1 > /dev/null 2>&1; got="$got$? "
cancel --run - --ended 1 > /dev/null 2>&1; got="$got$? "
cancel --run R1 --ended 1x > /dev/null 2>&1; got="$got$? "
cancel --run R1 --ended > /dev/null 2>&1; got="$got$?"
[[ "$got" == "2 2 2 2 2" ]] && ok "cancel: a missing or malformed option is a usage error" || bad "cancel: a missing or malformed option is a usage error" "$got"
bash "$engine" run -- true > /dev/null 2>&1
mkdir -p "$work/nops"
printf '#!/bin/sh\nexit 1\n' > "$work/nops/ps"
chmod +x "$work/nops/ps"
got=$(PATH="$work/nops:$PATH" bash "$engine" cancel --run R1 --ended 1000200 2>&1)
rc=$?
[[ "$rc" == 1 && "$got" == *"프로세스 목록을 읽을 수 없음"* ]] && ok "cancel: an unreadable process list is reported with 1" || bad "cancel: an unreadable process list is reported with 1" "rc=$rc $got"
echo "cc-hostq v0" > "$CC_HOSTQ_DIR/format"
got=$(cancel --run R1 --ended 1000200 2>&1)
rc=$?
[[ "$rc" == 1 && "$got" == *"거두지 못함"* ]] && ok "cancel: a foreign format is reported with 1" || bad "cancel: a foreign format is reported with 1" "rc=$rc $got"

# The mark the gate leaves in the run directory before it scans.
fresh
rd="$work/rundir"
mkdir -p "$rd"
: > "$rd/run-end-cancel"
got=$(CC_PIPELINE_RUN_DIR=$rd as R1 A#1 bash "$engine" run -- echo ran 2> "$work/cm.err")
rc=$?
[[ "$rc" == 143 && -z "$got" ]] && is_n tickets 0 && is_n leases 0 && grep -q '런이 끝나 실행하지 않는다' "$work/cm.err" \
  && ok "cancel mark: a stage's run ends with 143 before its command starts" || bad "cancel mark: a stage's run ends with 143 before its command starts" "rc=$rc [$got] $(cat "$work/cm.err")"
got=$(CC_PIPELINE_RUN_DIR=$rd as R1 "" bash "$engine" run -- echo ran 2>&1)
[[ "$got" == ran ]] && ok "cancel mark: a run without a stage goes on" || bad "cancel mark: a run without a stage goes on" "$got"
rm -f "$rd/run-end-cancel"
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
CC_PIPELINE_RUN_DIR=$rd as R1 A#1 bgrun cm2 --weight 2 -- echo ran
wait_until is_n tickets 1
: > "$rd/run-end-cancel"
set_load 0.1
wait "$bg"
rc=$?
[[ "$rc" == 143 && ! -s "$work/cm2.out" ]] && is_n leases 1 \
  && ok "cancel mark: a run admitted after the mark does not start" || bad "cancel mark: a run admitted after the mark does not start" "rc=$rc $(cat "$work/cm2.out") leases=$(leases)"
drop "$h1"

# --- the engine: the weight record ---------------------------------------------------

# note <key> <weight> <load1 at the start> <load1 at the end>: records one
# measurement in the case's store (4 CPUs). rec <key>: its lines joined by `|`.
note() { ( . "$engine"; hq_conf_load; hq_store_init; hq_weight_note "$@" ); }
rec() { tr '\n' '|' < "$CC_HOSTQ_DIR/weights/$1" 2>/dev/null; }
rec_case() {
  local name=$1 want=$2 got
  got=$(rec "$3")
  if [[ "$got" == "$want" ]]; then ok "record: $name"; else bad "record: $name" "got [$got] want [$want]"; fi
}

fresh
for n in 6 1 2 1 3; do note r "$n" 0.1 0.1; done
rec_case "the weight is the largest of the measurements" "6|samples=6 1 2 1 3|" r
note r 2 0.1 0.1
rec_case "the sixth measurement drops the oldest" "3|samples=1 2 1 3 2|" r
note r 1 4 0.1
note r 2 0.1 9
note r 3 0.1 ""
rec_case "a run that shared the CPUs does not lower or refill the record" "3|samples=1 2 1 3 2|" r
note r 5 9 9
rec_case "a run that shared the CPUs raises the weight" "5|samples=2 1 3 2 5|" r
note d 4 9 9
[[ ! -e "$CC_HOSTQ_DIR/weights/d" ]] && ok "record: with no record, a shared run is held against the default weight" || bad "record: with no record, a shared run is held against the default weight" "$(rec d)"
note d 5 9 9
rec_case "with no record, a shared run above the default weight is taken" "5|samples=5|" d
echo 3 > "$CC_HOSTQ_DIR/weights/old"
note old 1 0.1 0.1
rec_case "a file of one line reads as one measurement" "3|samples=3 1|" old

fresh
mkdir -p "$CC_HOSTQ_DIR/weights"
echo 3 > "$CC_HOSTQ_DIR/weights/e"
bash "$engine" run --key e -- sh -c "echo 1000030 > '$nowf'; echo 9 > '$loadf'" > /dev/null 2>&1
rec_case "the engine passes the load at the end of a run" "3|" e
bash "$engine" run --key e -- sh -c "echo 1000060 > '$nowf'; echo 0.1 > '$loadf'" > /dev/null 2>&1
rec_case "the engine passes the load at the start of a run" "3|" e
bash "$engine" run --key e -- sh -c "echo 1000090 > '$nowf'" > /dev/null 2>&1
rec_case "a run with the CPUs to itself is recorded" "3|samples=3 1|" e

# Three worktrees of one repository start the same heavy command on a host of 12
# CPUs. The stub `npm` lives until `sim.stop` appears or the suite ends: the
# suite waits for the runs it stops, so their end must not hang on a signal that
# may reach the stub before it has started.
sbin="$work/sbin"
mkdir -p "$sbin"
printf '#!/bin/sh\nwhile [ ! -e "%s" ] && kill -0 %s 2>/dev/null; do sleep 0.2; done\n' "$work/sim.stop" "$$" > "$sbin/npm"
chmod +x "$sbin/npm"
sim_fresh() {
  rm -f "$work/sim.stop"
  fresh
  printf 'HOSTQ_CAPACITY=12\n' > "$conf"
  simkey=$(. "$engine"; hq_key "$work/w1" "npm test"; printf '%s' "$HQ_KEY")
}
sim_is() { [[ "$(leases) $(tickets)" == "$1 $2" ]]; }
sim_full() { cat "$work"/sim-*.err 2>/dev/null | grep -Ec '앞 0개 · 사용 무게 12/12 '; }
sim_more() { [[ "$(sim_full)" -gt "$1" ]]; }
# sim_start: starts `npm test` in w1, w2 and w3 and moves the clock past the
# settle time, so the second one goes in.
sim_start() {
  local d back=$PWD
  sims=()
  rm -f "$work"/sim-*.err
  for d in w1 w2 w3; do
    cd "$work/$d" || return 1
    PATH="$sbin:$PATH" bgrun "sim-$d" -- npm test
    cd "$back" || return 1
    sims+=("$bg")
    holders+=("$bg")
  done
  wait_until sim_is 1 2 || return 1
  set_now 1000100
  wait_until sim_is 2 1
}
# sim_hold: moves the clock past the settle time three more times, each after
# the waiting run reported a full queue. A report follows a refused admission, so
# the last one follows a refusal the settle time had no part in.
sim_hold() {
  local t n
  for t in 1000200 1000300 1000400; do
    n=$(sim_full)
    set_now "$t"
    wait_until sim_more "$n" || return 1
  done
  sim_is 2 1
}
sim_stop() {
  local p
  : > "$work/sim.stop"
  for p in "${sims[@]}"; do drop "$p"; done
}

export HOSTQ_TEST_NCPU=12
sim_fresh
note "$simkey" 6 0.1 0.1
sim_start && sim_hold \
  && ok "overlap: a weight of 6 measured in one worktree keeps the third worktree's run out" || bad "overlap: a weight of 6 measured in one worktree keeps the third worktree's run out" "leases=$(leases) tickets=$(tickets) $(cat "$work"/sim-*.err)"
sim_stop
sim_fresh
note "$simkey" 6 0.1 0.1
note "$simkey" 1 20 20
sim_start && sim_hold \
  && ok "overlap: a weight of 1 measured under load in between changes nothing" || bad "overlap: a weight of 1 measured under load in between changes nothing" "leases=$(leases) tickets=$(tickets) $(cat "$work"/sim-*.err)"
sim_stop
sim_fresh
sim_start && set_now 1000200 && wait_until sim_is 3 0 \
  && ok "overlap: with no measured weight all three go in" || bad "overlap: with no measured weight all three go in" "leases=$(leases) tickets=$(tickets) $(cat "$work"/sim-*.err)"
sim_stop

# picked <argv...>: the weight a run of argv from this repository gets after its
# key was measured at PICKED_W (1 when unset), then the measured weight.
picked() {
  ( cd "$repo_root" && . "$engine" && hq_conf_load && hq_store_init || exit 1
    O_KEY=""; O_DEVICE=""
    hq_derive "$@"
    hq_weight_note "$O_KEY" "${PICKED_W:-1}" 0.1 0.1
    hq_weight_pick 무인 "$O_KEY" "" "$HQ_DECL_WEIGHT"
    printf '%s|%s' "$HQ_WEIGHT" "$(head -n 1 "$(hq_weight_file "$O_KEY")")" )
}
sim_fresh
got=$(picked make check-items CHECK_PUSH_SECTIONS=1)
[[ "$got" == "4|1" ]] && ok "declared: check-items weighs 4 whatever was measured" || bad "declared: check-items weighs 4 whatever was measured" "got [$got]"
got=$(PICKED_W=6 picked npm ci)
[[ "$got" == "1|6" ]] && ok "declared: npm ci weighs 1 whatever was measured" || bad "declared: npm ci weighs 1 whatever was measured" "got [$got]"
got=$(picked make test)
[[ "$got" == "1|1" ]] && ok "declared: a command with no declared weight takes the measured one" || bad "declared: a command with no declared weight takes the measured one" "got [$got]"
for line in "make check-items" "make -s check-items CHECK_PUSH_SECTIONS=1" "make check-items CHECK_PUSH_GOALS=x" "bash scripts/test-gate.sh --sections 전량"; do
  got=$(clsw "$line")
  [[ "$got" == queued\ *"|4" ]] && ok "declared: $line weighs 4" || bad "declared: $line weighs 4" "got [$got]"
done
# check-push takes its own place in the queue, or runs on a remote host, so the
# classifier leaves the make target alone.
for line in "make check-push" "make -s check-push CHECK_PUSH_SECTIONS=1" "make check-push CHECK_PUSH_SECTIONS=1 CHECK_PUSH_GOALS=x" "make check-push-verify"; do
  got=$(cls "$line")
  [[ "$got" == "pass" ]] && ok "declared: $line is left out of the queue" || bad "declared: $line is left out of the queue" "got [$got]"
done
# The declared weights are the default job counts of the scripts they speak of.
want=$(sed -nE 's/^CP_JOBS="\$\{CHECK_PUSH_JOBS:-([0-9]+)\}"$/\1/p' "$repo_root/scripts/check-push.sh")
got=$(awk '/^weight make .*check-items/ { print $NF }' "$repo_root/.cc-hostq" | sort -u)
[[ -n "$want" && "$got" == "$want" ]] && ok "declared: the check-items weights equal check-push.sh's default job count" || bad "declared: the check-items weights equal check-push.sh's default job count" "declared=[$got] default=[$want]"
want=$(sed -nE 's/^ *local l="\$\{CC_TEST_GATE_LANES:-([0-9]+)\}"$/\1/p' "$repo_root/scripts/test-gate.sh")
got=$(awk '/^weight bash scripts\/test-gate\.sh / { print $NF }' "$repo_root/.cc-hostq" | sort -u)
[[ -n "$want" && "$got" == "$want" ]] && ok "declared: the test-gate weight equals its default lane count" || bad "declared: the test-gate weight equals its default lane count" "declared=[$got] default=[$want]"
export HOSTQ_TEST_NCPU=4

# --- the engine: a dev server and the tests that use it -------------------------------
# Stub `npm` and `npx` stand in for a dev server and a playwright test: `npm`
# records its pid and sleeps, `npx` prints the lease it was given. Each project
# directory has a `.git` of its own, so its top level is itself.

rbin="$work/rbin"
mkdir -p "$rbin" "$work/proj/.git" "$work/proj2/.git" "$work/nogit"
printf '#!/bin/sh\necho $$ > "%s/npm.pid"\nexec sleep 30\n' "$work" > "$rbin/npm"
printf '#!/bin/sh\necho "lease=${CC_HOSTQ_LEASE:-}"\n[ -z "${NPX_SLEEP:-}" ] || exec sleep "$NPX_SLEEP"\n' > "$rbin/npx"
chmod +x "$rbin/npm" "$rbin/npx"
here=$PWD
# srv_up <dir>: starts `npm run dev` from <dir> through the queue; waits for its lease.
srv_up() {
  rm -f "$work/npm.pid"
  cd "$1" || return 1
  PATH="$rbin:$PATH" bgrun srv -- npm run dev
  srv=$bg
  cd "$here" || return 1
  wait_until is_n leases 1
}
# cli <dir> <argv…>: runs argv from <dir> through the queue; stdout in $out, stderr in $work/cli.err.
cli() {
  local d=$1
  shift
  out=$(cd "$d" && PATH="$rbin:$PATH" bash "$engine" run -- "$@" 2> "$work/cli.err")
}
srv_down() {
  drop "$srv"
  [[ ! -s "$work/npm.pid" ]] || kill "$(cat "$work/npm.pid")" 2>/dev/null || true
}

fresh
srv_up "$work/proj"
slease=$(cd "$CC_HOSTQ_DIR/leases" && ls)
grep -qx 'role=serve' "$CC_HOSTQ_DIR/leases/$slease" && grep -qx "top=$work/proj" "$CC_HOSTQ_DIR/leases/$slease" \
  && ok "serve: a dev server holds a lease with its role and top level" || bad "serve: a dev server holds a lease with its role and top level" "$(cat "$CC_HOSTQ_DIR/leases/$slease")"
cli "$work/proj" npx playwright test
[[ "$out" == "lease=" && "$(cat "$work/cli.err")" == *"hostq: 붙음 — 서버 리스 $slease"* && "$(leases)" == 1 && "$(tickets)" == 0 ]] \
  && ok "serve: a playwright test of the same top level joins without a ticket or lease" || bad "serve: a playwright test of the same top level joins without a ticket or lease" "out=[$out] $(cat "$work/cli.err")"
cli "$work/proj2" npx playwright test
[[ "$out" == lease=a-* && "$(cat "$work/cli.err")" != *"붙음"* ]] \
  && ok "serve: a playwright test of another top level takes its own lease" || bad "serve: a playwright test of another top level takes its own lease" "out=[$out]"
cli "$work/proj" npx tsc
[[ "$out" == lease=a-* && "$(cat "$work/cli.err")" != *"붙음"* ]] \
  && ok "serve: a run of the same top level that is not a client takes its own lease" || bad "serve: a run of the same top level that is not a client takes its own lease" "out=[$out]"
srv_down
wait_until is_n leases 0 && ok "serve: the lease is gone when the server ends" || bad "serve: the lease is gone when the server ends"

# A serve lease holds back no admission: under a load above the factor, a run
# of another top level is admitted at once, as if no lease were live.
fresh
srv_up "$work/proj"
set_load 50
cli "$work/proj2" npx tsc
[[ "$out" == lease=a-* && "$(tickets)" == 0 ]] \
  && ok "serve: a serve lease does not hold back the next ticket under load" || bad "serve: a serve lease does not hold back the next ticket under load" "out=[$out] $(cat "$work/cli.err")"
set_load 0.1
srv_down

# One client at a time joins a lease; while it lives the next one queues.
fresh
srv_up "$work/proj"
slease=$(cd "$CC_HOSTQ_DIR/leases" && ls)
( cd "$work/proj" && NPX_SLEEP=30 PATH="$rbin:$PATH" bash "$engine" run -- npx playwright test > "$work/c1.out" 2> "$work/c1.err" ) &
c1=$!
joined() { [[ -s "$CC_HOSTQ_DIR/joins/$slease" ]]; }
wait_until joined || bad "serve: the first client joins" "$(cat "$work/c1.err")"
cli "$work/proj" npx playwright test
[[ "$out" == lease=a-* && "$(cat "$work/cli.err")" != *"붙음"* ]] \
  && ok "serve: a second client queues while the first joined one lives" || bad "serve: a second client queues while the first joined one lives" "out=[$out] $(cat "$work/cli.err")"
pkill -P "$c1" 2>/dev/null || true
drop "$c1"
cli "$work/proj" npx playwright test
[[ "$out" == "lease=" && "$(cat "$work/cli.err")" == *"붙음"* ]] \
  && ok "serve: a client joins again once the joined one is gone" || bad "serve: a client joins again once the joined one is gone" "out=[$out] $(cat "$work/cli.err")"
out=$(cd "$work/proj" && PATH="$rbin:$PATH" bash "$engine" run --device device:ios:Z -- npx playwright test 2> "$work/cli.err")
[[ "$out" == lease=a-* ]] \
  && ok "serve: a client with a device never joins" || bad "serve: a client with a device never joins" "out=[$out] $(cat "$work/cli.err")"
srv_down
wait_until is_n leases 0
cli "$work/proj" npx playwright test
[[ ! -e "$CC_HOSTQ_DIR/joins/$slease" ]] \
  && ok "serve: a join record whose lease is gone is removed" || bad "serve: a join record whose lease is gone is removed" "$(ls "$CC_HOSTQ_DIR/joins" 2>&1)"

fresh
srv_up "$work/proj"
kill -KILL "$srv"
wait "$srv" 2>/dev/null
cli "$work/proj" npx playwright test
[[ "$out" == lease=a-* && "$(cat "$work/cli.err")" != *"붙음"* ]] \
  && ok "serve: a client never joins a lease whose owner is gone" || bad "serve: a client never joins a lease whose owner is gone" "out=[$out]"
srv_down

fresh
srv_up "$work/nogit"
grep -qx 'top=-' "$CC_HOSTQ_DIR"/leases/a-* && ok "serve: no top level reads top=-" || bad "serve: no top level reads top=-" "$(cat "$CC_HOSTQ_DIR"/leases/a-*)"
cli "$work/nogit" npx playwright test
[[ "$out" == lease=a-* && "$(cat "$work/cli.err")" != *"붙음"* ]] \
  && ok "serve: a client with no top level never joins" || bad "serve: a client with no top level never joins" "out=[$out]"
srv_down

fresh
srv_up "$work/proj"
slease=$(cd "$CC_HOSTQ_DIR/leases" && ls)
grep -v -e '^role=' -e '^top=' "$CC_HOSTQ_DIR/leases/$slease" > "$work/old.lease"
cat "$work/old.lease" > "$CC_HOSTQ_DIR/leases/$slease"
cli "$work/proj" npx playwright test
bash "$engine" status > /dev/null 2>&1
rc=$?
[[ "$out" == lease=a-* && "$(cat "$work/cli.err")" != *"붙음"* && "$rc" == 0 ]] \
  && ok "serve: a lease written without role and top reads as role - and top -" || bad "serve: a lease written without role and top reads as role - and top -" "out=[$out] rc=$rc"
srv_down

# --- the engine: the start records ------------------------------------------------------

# starts: every start record of the case's store. nstarts: how many. scol <n>:
# column <n> of the last one. sevents: their events joined by a space.
starts() { cat "$CC_HOSTQ_DIR"/starts/*.tsv 2>/dev/null; }
nstarts() { starts | grep -c .; }
scol() { starts | tail -n 1 | cut -f "$1"; }
sevents() { starts | cut -f 2 | tr '\n' ' '; }
# in_range <value> <low> <high>
in_range() { [[ "$1" =~ ^[0-9]+$ && "$1" -ge "$2" && "$1" -le "$3" ]]; }
# origin_repo <dir> <url>: a checkout whose origin remote is <url>.
origin_repo() {
  mkdir -p "$1/.git"
  printf '[core]\n\tbare = false\n[remote "up"]\n\turl = https://github.com/Other/up\n[remote "origin"]\n\turl = %s\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n' "$2" > "$1/.git/config"
}
# A background job of a shell without job control ignores INT, and bash keeps an
# ignored signal ignored; perl gives the engine its default back.
bgrun_int() {
  local tag=$1
  shift
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or exit 127;' -- bash "$engine" run "$@" > "$work/$tag.out" 2> "$work/$tag.err" &
  bg=$!
}

org="$work/org"
origin_repo "$org" git@github.com:Acme/app.git
printf 'secret/key word\n' > "$work/key.raw"
keysha=$( . "$engine"; hq_sha "$work/key.raw" )

fresh
( cd "$org" && bash "$engine" run --kind 무인 --weight 2 --key 'secret/key word' -- sh -c 'exit 3; : hidden-text' ) 2> "$work/s1.err"
rc=$?
want=$(printf 'v1\t시작\t1000000\tASKED\t맥\tstay\t2\t0\t무인\tAcme/app\t%s\tWHY\t-' "$keysha")
asked=$(scol 4)
got=$(starts)
[[ "$rc" == 3 && "$(nstarts)" == 1 && "$(starts | awk -F '\t' -v OFS='\t' '{ $4 = "ASKED"; if ($12 ~ /^맥-남김:./) $12 = "WHY"; print }')" == "$want" && ! -s "$work/s1.err" ]] \
  && ok "starts: a run leaves one line of 13 columns" || bad "starts: a run leaves one line of 13 columns" "rc=$rc [$got] want [$want]"
[[ "$keysha" =~ ^[0-9a-f]{64}$ && "$(scol 11)" == "$keysha" ]] && ok "starts: the key is a sha256" || bad "starts: the key is a sha256" "[$(scol 11)]"
in_range "$asked" 999900 1000000 && ok "starts: without --arrived the request time is when the engine started" || bad "starts: without --arrived the request time is when the engine started" "asked=[$asked]"
[[ "$got" != *secret* && "$got" != *hidden-text* ]] && ok "starts: neither the weight key nor the command is in the line" || bad "starts: neither the weight key nor the command is in the line" "$got"
[[ -s "$CC_HOSTQ_DIR/starts/197001.tsv" ]] && ok "starts: the file is named after the month" || bad "starts: the file is named after the month" "$(ls "$CC_HOSTQ_DIR/starts")"

fresh
set_now 1798761599
bash "$engine" run -- true
set_now 1798761600
bash "$engine" run -- true
[[ "$(cd "$CC_HOSTQ_DIR/starts" && echo *)" == "202612.tsv 202701.tsv" ]] && ok "starts: the month is the UTC one" || bad "starts: the month is the UTC one" "$(ls "$CC_HOSTQ_DIR/starts")"

fresh
hold --weight 1 --kind ci --key secret/hold
[[ "$(nstarts)" == 1 && "$(starts | awk -F '\t' '{ print NF, $2, $3, $5, $7, $8, $9 }')" == "13 시작 1000000 맥 1 1 ci" && "$(scol 11)" =~ ^[0-9a-f]{64}$ ]] \
  && ok "starts: an acquire leaves one line" || bad "starts: an acquire leaves one line" "$(starts)"
drop "$holder"

fresh
bash "$engine" run --arrived 999000 -- true
[[ "$(scol 3) $(scol 4)" == "1000000 999000" ]] && ok "starts: --arrived is the request time" || bad "starts: --arrived is the request time" "$(starts)"
bash "$engine" run --arrived 1000500 -- true
[[ "$(scol 4)" == 1000000 ]] && ok "starts: a later --arrived is cut to now" || bad "starts: a later --arrived is cut to now" "$(starts)"
bash "$engine" run --arrived 99999999999 -- true
[[ "$(scol 4)" == 1000000 ]] && ok "starts: an --arrived of eleven digits is cut to now" || bad "starts: an --arrived of eleven digits is cut to now" "$(starts)"

fresh
bash "$engine" run -- bash "$engine" run -- true
bash "$engine" run -- bash -c 'bash "$1" acquire --owner-pid $$' _ "$engine" 2> /dev/null
[[ "$(sevents)" == "시작 시작 " ]] && ok "starts: a nested run or acquire leaves no line" || bad "starts: a nested run or acquire leaves no line" "$(starts)"
fresh
srv_up "$work/proj"
wait_until is_n nstarts 1
cli "$work/proj" npx playwright test
[[ "$out" == "lease=" && "$(nstarts)" == 1 ]] && ok "starts: a client that joined a server leaves no line" || bad "starts: a client that joined a server leaves no line" "out=[$out] $(starts)"
srv_down
fresh
printf 'HOSTQ_DISABLE=1\n' > "$conf"
bash "$engine" run -- true
[[ ! -e "$CC_HOSTQ_DIR" ]] && ok "starts: a run with the queue off leaves no line" || bad "starts: a run with the queue off leaves no line" "$(starts)"

# wait_signal <signal> <exit status>: a waiting run ends on the signal.
wait_signal() {
  fresh
  hold --weight 2
  set_load 9
  set_now 1000100
  bgrun_int ws --weight 2 --arrived 1000040 -- echo in
  wait_until is_n tickets 1
  set_now 1000700
  kill "-$1" "$bg"
  wait "$bg"
  rc=$?
  [[ "$rc" == "$2" && "$(sevents)" == "시작 포기 " && "$(starts | tail -n 1 | cut -f 3-10)" == $'1000700\t1000040\t-\tstay\t2\t0\t대화형\t'* && "$(tickets)" == 0 && ! -s "$work/ws.out" ]] \
    && ok "starts: $1 while waiting leaves one 포기 line and exits $2" || bad "starts: $1 while waiting leaves one 포기 line and exits $2" "rc=$rc $(starts)"
  drop "$holder"
}

fresh
hold --weight 2
set_load 9
set_now 1000100
( cd "$org" && exec bash "$engine" run --kind 무인 --weight 2 --key 'secret/key word' --arrived 1000050 -- echo in ) > /dev/null 2>&1 &
bg=$!
wait_until is_n tickets 1
[[ "$(cat "$CC_HOSTQ_DIR"/tickets/b-*)" == *$'\nasked=1000050\nrepo=Acme/app' ]] && ok "starts: the ticket carries the request time and the repository" || bad "starts: the ticket carries the request time and the repository" "$(cat "$CC_HOSTQ_DIR"/tickets/b-*)"
kill9 "$bg"
drop "$holder"
set_now 1000900
bash "$engine" run -- true
want=$(printf 'v1\t포기\t1000900\t1000050\t-\tstay\t2\t0\t무인\tAcme/app\t%s\t-\t-' "$keysha")
[[ "$(sevents)" == "시작 포기 시작 " && "$(starts | sed -n 2p)" == "$want" && "$(tickets)" == 0 ]] \
  && ok "starts: a waiting run killed outright gets its line from the next run" || bad "starts: a waiting run killed outright gets its line from the next run" "$(starts)"

fresh
hold --weight 2
set_load 9
set_now 1000100
bgrun old --weight 2 -- echo in
wait_until is_n tickets 1
kill9 "$bg"
tk=$(cd "$CC_HOSTQ_DIR/tickets" && ls)
grep -v -e '^asked=' -e '^repo=' "$CC_HOSTQ_DIR/tickets/$tk" > "$work/old.ticket"
cat "$work/old.ticket" > "$CC_HOSTQ_DIR/tickets/$tk"
drop "$holder"
bash "$engine" run -- true
[[ "$(sevents)" == "시작 시작 " && "$(tickets)" == 0 ]] && grep -q "거둔 표"$'\t'"tickets/$tk" "$CC_HOSTQ_DIR/bypass.log" \
  && ok "starts: a dead ticket of an older engine is reaped without a line" || bad "starts: a dead ticket of an older engine is reaped without a line" "$(starts)"

wait_signal INT 130
wait_signal TERM 143
wait_signal HUP 129

# The real clock, since the wait for the lock is measured in it.
fresh
lock_hold
out=$(HOSTQ_TEST_NOW="" HOSTQ_TEST_LOCK_SECS=2 bash "$engine" run -- echo ran 2> /dev/null)
[[ "$out" == ran && "$(sevents)" == "시작 " && $(($(scol 3) - $(scol 4))) -ge 2 ]] \
  && ok "starts: a run that never got the lock leaves one line with that wait" || bad "starts: a run that never got the lock leaves one line with that wait" "out=[$out] $(starts)"
HOSTQ_TEST_LOCK_SECS=1 bash "$engine" acquire --owner-pid "$$" 2> /dev/null
rc=$?
[[ "$rc" == 0 && "$(sevents)" == "시작 시작 " ]] && ok "starts: an acquire that never got the lock leaves one line" || bad "starts: an acquire that never got the lock leaves one line" "rc=$rc $(starts)"
kill9 "$lp"

fresh
mkdir -p "$CC_HOSTQ_DIR"
: > "$CC_HOSTQ_DIR/starts"
out=$(bash "$engine" run -- sh -c 'echo "$CC_HOSTQ_LEASE"; exit 3' 2> "$work/s2.err")
rc=$?
[[ "$rc" == 3 && "$out" == a-* && ! -s "$work/s2.err" && ! -s "$CC_HOSTQ_DIR/starts" ]] \
  && ok "starts: a file in place of the directory changes nothing else" || bad "starts: a file in place of the directory changes nothing else" "rc=$rc out=[$out] $(cat "$work/s2.err")"
fresh
mkdir -p "$CC_HOSTQ_DIR/starts/197001.tsv"
out=$(bash "$engine" run -- sh -c 'echo "$CC_HOSTQ_LEASE"; exit 3' 2> "$work/s3.err")
rc=$?
[[ "$rc" == 3 && "$out" == a-* && ! -s "$work/s3.err" ]] \
  && ok "starts: a record that cannot be written changes nothing else" || bad "starts: a record that cannot be written changes nothing else" "rc=$rc out=[$out] $(cat "$work/s3.err")"

# A write that fails after its file was opened. With a file size limit of 0 every
# write of the engine to a file does, standard error included. The store has its
# `format`, so the first one to fail is past the store check: the ticket cannot be
# put, and the run goes ahead without a lease.
no_room() {
  mkdir -p "$CC_HOSTQ_DIR"
  echo 'cc-hostq v1' > "$CC_HOSTQ_DIR/format"
  bash -c 'trap "" XFSZ; ulimit -f 0; exec bash "$@"' _ "$engine" "$@"
}
fresh
out=$(no_room run -- sh -c 'echo ran; exit 3' 2> "$work/s4.err")
rc=$?
[[ "$rc" == 3 && "$out" == ran ]] && ok "starts: a run whose every write fails still runs its command" || bad "starts: a run whose every write fails still runs its command" "rc=$rc out=[$out]"
fresh
out=$(no_room acquire --owner-pid "$$" 2> "$work/s4.err")
rc=$?
[[ "$rc" == 0 && -z "$out" ]] && ok "starts: an acquire whose every write fails exits 0" || bad "starts: an acquire whose every write fails exits 0" "rc=$rc out=[$out]"

# Only the append of the start record fails: its file is /dev/full or, on a host
# without one, descriptor 9, a pipe nobody reads.
mkfifo "$work/unread"
exec 8<> "$work/unread" 9> "$work/unread" 8>&-
no_append() {
  fresh
  mkdir -p "$CC_HOSTQ_DIR/starts"
  if [[ -e /dev/full ]]; then ln -s /dev/full "$CC_HOSTQ_DIR/starts/197001.tsv"; else ln -s /dev/fd/9 "$CC_HOSTQ_DIR/starts/197001.tsv"; fi
  out=$(trap '' PIPE; bash "$engine" "$@" 2> "$work/s5.err")
  rc=$?
}
no_append run --key k -- sh -c "echo 1000010 > '$nowf'; echo ran; exit 3"
[[ "$rc" == 3 && "$out" == ran && ! -s "$work/s5.err" && "$(leases)" == 0 && -s "$CC_HOSTQ_DIR/durations/exact/k" ]] \
  && ok "starts: a run whose record fails to append ends as its command did" || bad "starts: a run whose record fails to append ends as its command did" "rc=$rc out=[$out] $(cat "$work/s5.err")"
no_append acquire --owner-pid "$$"
[[ "$rc" == 0 && -z "$out" && "$(leases)" == 1 && "$(grep -vc '^hostq: ' "$work/s5.err")" == 0 ]] \
  && ok "starts: an acquire whose record fails to append takes its lease" || bad "starts: an acquire whose record fails to append takes its lease" "rc=$rc out=[$out] $(cat "$work/s5.err")"
exec 9>&-

# repo_case <name> <want> <url>: the repository column for an origin of <url>.
repo_case() {
  origin_repo "$work/orgc" "$3"
  ( cd "$work/orgc" && bash "$engine" run -- true )
  [[ "$(scol 10)" == "$2" ]] && ok "starts: repository, $1" || bad "starts: repository, $1" "got [$(scol 10)] want [$2]"
}
fresh
repo_case "https" Acme/app https://github.com/Acme/app
repo_case "ssh" Acme/app ssh://git@github.com/Acme/app.git
repo_case "a local path" - /srv/git/app.git
repo_case "a file URL" - file:///srv/git/app.git
repo_case "a character outside the allowed ones" - 'https://github.com/Ac me/app'
repo_case "a URL with a password" Acme/app https://someone:hunter2@github.com/Acme/app.git/
[[ "$(starts)" != *hunter2* && "$(starts)" != *someone* ]] && ok "starts: nothing else of the URL is in the line" || bad "starts: nothing else of the URL is in the line" "$(starts)"
mkdir -p "$work/orgw/sub"
printf 'gitdir: %s/.git/worktrees/orgw\n' "$org" > "$work/orgw/.git"
( cd "$work/orgw/sub" && bash "$engine" run -- true )
[[ "$(scol 10)" == Acme/app ]] && ok "starts: repository, a linked worktree" || bad "starts: repository, a linked worktree" "$(starts)"
( cd "$work/nogit" && bash "$engine" run -- true )
[[ "$(scol 10)" == - ]] && ok "starts: repository, no checkout" || bad "starts: repository, no checkout" "$(starts)"
( cd "$org" && GITHUB_REPOSITORY=Acme/ci bash "$engine" run --kind ci -- true )
[[ "$(scol 9) $(scol 10)" == "ci Acme/ci" ]] && ok "starts: repository, GITHUB_REPOSITORY in a CI job" || bad "starts: repository, GITHUB_REPOSITORY in a CI job" "$(starts)"
( cd "$org" && GITHUB_REPOSITORY=Acme/ci bash "$engine" run -- true )
[[ "$(scol 10)" == Acme/app ]] && ok "starts: repository, GITHUB_REPOSITORY outside a CI job is not read" || bad "starts: repository, GITHUB_REPOSITORY outside a CI job is not read" "$(starts)"

# --- the engine: the duration record ----------------------------------------------------

# durf <exact|family> <key>: the record's path. drec: its lines joined by `|`.
# dur <exact|family> <key> <seconds>: writes a record of one sample.
durf() { printf '%s/durations/%s/%s' "$CC_HOSTQ_DIR" "$1" "${2//\//%2F}"; }
drec() { tr '\n' '|' < "$(durf "$1" "$2")" 2>/dev/null; }
dur() {
  mkdir -p "$CC_HOSTQ_DIR/durations/$1"
  printf '%s\nsamples=%s\n' "$3" "$3" > "$(durf "$1" "$2")"
}
same() {
  if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "got [$2] want [$3]"; fi
}

fresh
dkey='/r/a|bash%20t.sh%20--sections%205'
bash "$engine" run --key "$dkey" -- sh -c "echo 1000030 > '$nowf'" > /dev/null 2>&1
same "duration: a run leaves its seconds" "$(drec exact "$dkey")" "30|samples=30|"
same "duration: and leaves them for its family" "$(drec family '/r/a|bash%20t.sh')" "30|samples=30|"
bash "$engine" run --key "$dkey" -- sh -c "echo 1000034 > '$nowf'" > /dev/null 2>&1
same "duration: a short run is recorded too, the lower middle sample first" "$(drec exact "$dkey")" "4|samples=30 4|"
bash "$engine" run --key "$dkey" -- sh -c "echo 1000043 > '$nowf'; exit 3" > /dev/null 2>&1
same "duration: a run that failed in under 10 seconds adds nothing" "$(drec exact "$dkey") $(drec family '/r/a|bash%20t.sh')" "4|samples=30 4| 4|samples=30 4|"
bash "$engine" run --key "$dkey" -- sh -c "echo 1000053 > '$nowf'; exit 3" > /dev/null 2>&1
same "duration: a run that failed after 10 seconds is recorded" "$(drec exact "$dkey") $(drec family '/r/a|bash%20t.sh')" "10|samples=30 4 10| 10|samples=30 4 10|"

fresh
bgrun dsig --key 'r|sig' -- sleep 30
wait_until is_n leases 1
set_now 1000050
kill -TERM "$bg"
wait "$bg"
rc=$?
[[ "$rc" == 143 && ! -e "$CC_HOSTQ_DIR/durations" ]] && ok "duration: a run ended by a signal leaves none" || bad "duration: a run ended by a signal leaves none" "rc=$rc"

# The stub `npm` moves the clock 50 seconds on and ends by itself.
dbin="$work/dbin"
mkdir -p "$dbin"
printf '#!/bin/sh\necho 1000050 > "%s"\n' "$nowf" > "$dbin/npm"
chmod +x "$dbin/npm"
fresh
( cd "$work/proj" && PATH="$dbin:$PATH" bash "$engine" run --key 'r|dev' -- npm run dev ) > /dev/null 2>&1
[[ "$(now)" == 1000050 && ! -e "$CC_HOSTQ_DIR/durations" ]] && ok "duration: a dev server leaves none" || bad "duration: a dev server leaves none" "now=$(now)"
set_now 1000000
( cd "$work/proj" && PATH="$dbin:$PATH" bash "$engine" run --key 'r|unit' -- npm test ) > /dev/null 2>&1
same "duration: the same stub run as a test leaves one" "$(drec exact 'r|unit')" "50|samples=50|"

fresh
hold --kind ci --key 'ci|own/app|ci|e2e'
set_now 1000090
bash "$engine" release --owner-pid "$holder"
same "duration: release records the seconds since the admission" "$(drec exact 'ci|own/app|ci|e2e')" "90|samples=90|"
[[ "$(leases)" == 0 && ! -e "$CC_HOSTQ_DIR/durations/family" ]] && ok "duration: a CI job has no family" || bad "duration: a CI job has no family"
drop "$holder"
hold --key 'r|dead'
set_now 1000200
drop "$holder"
bash "$engine" run --key 'r|next' -- true > /dev/null 2>&1
[[ "$(leases)" == 0 && -e "$(durf exact 'r|next')" && ! -e "$(durf exact 'r|dead')" ]] \
  && ok "duration: a reaped lease leaves none" || bad "duration: a reaped lease leaves none"

fresh
( . "$engine"; hq_store_init; for n in 50 10 40 20 30 60; do hq_dur_note k "$n"; done; hq_dur_note k -5; hq_dur_note k x )
same "duration: the last five samples and their median" "$(drec exact k)" "30|samples=10 40 20 30 60|"

# fam_case <name> <want> <key>
fam_case() { same "family: $1" "$( . "$engine"; hq_family_key "$3"; printf '%s' "$HQ_FAMILY" )" "$2"; }
fam_case "ends before an option" 'r|bash%20t.sh' 'r|bash%20t.sh%20--sections%205,7'
fam_case "ends before an assignment" 'r|make%20check-push' 'r|make%20check-push%20X=1'
fam_case "holds three words at most" 'r|a%20b%20c' 'r|a%20b%20c%20d'
fam_case "is empty when it would be the key itself" '' 'r|npm%20test'
fam_case "is empty with no word before the first option" '' 'r|-x%20y'
fam_case "is empty for a CI job" '' 'ci|own/app|ci|e2e'
fam_case "is empty for an acquire key" '' 'acquire|무인'
fam_case "is empty for a key with no bar" '' 'gate/devop'
long=$(printf 'x%.0s' $(seq 1 130))
fam_case "is empty when a shortened key's last word is reached" '' "r|a%20${long:0:112}~12345"
fam_case "holds the whole words of a shortened key" 'r|a%20b%20c' "r|a%20b%20c%20${long:0:110}~12345"

# clock_case <zone> <want>: epoch 1000000 is 13:46:40 UTC.
clock_case() { same "clock: zone [$1]" "$( . "$engine"; CC_CMDS_AUTOPILOT_TZ=$1; hq_clock 1000000 )" "$2"; }
clock_case UTC 13:46
clock_case z 13:46
clock_case "" 22:46
clock_case -08:30 05:16
clock_case +14:00 03:46
clock_case +15:00 22:46
clock_case +09:60 22:46
clock_case Asia/Seoul 22:46

# --- the engine: short runs --------------------------------------------------------------
# A run whose exact record has a median under 10 seconds is short: weight 1 and,
# after 30 seconds behind a full queue, the one extra place.

# spick <run's options> -- <argv...>: the weight and the short mark a run gets,
# as `<weight>|<short>`. SP_LIGHT stands in for the light weight setting.
spick() {
  ( . "$engine"
    hq_parse_opts "$@"
    shift "$O_REST"
    hq_check_opts
    hq_conf_load
    [ -z "${SP_LIGHT:-}" ] || C_LIGHT_WEIGHT=$SP_LIGHT
    hq_derive "$@"
    hq_short_ok
    hq_weight_pick "$O_KIND" "$O_KEY" "$O_WEIGHT" "$HQ_DECL_WEIGHT" "${HQ_CMD_WEIGHT:-}" "$HQ_SHORT_OK"
    printf '%s|%s' "$HQ_WEIGHT" "$HQ_SHORT" )
}
# in_dir <dir> <command...>: the command run from <dir>.
in_dir() { ( cd "$1" && shift && "$@" ); }

fresh
printf 'HOSTQ_CAPACITY=20\n' > "$conf"
dur exact 'r|nine' 9
dur exact 'r|ten' 10
dur exact 'r|both' 3
dur exact 'r|text' abc
dur exact 'r|empty' ""
dur exact 'r|zeros' 009
dur family 'r|fam' 3
mkdir -p "$CC_HOSTQ_DIR/weights"
echo 9 > "$CC_HOSTQ_DIR/weights/r|both"
echo 9 > "$CC_HOSTQ_DIR/weights/r|ten"
same "short: a median of 9 seconds weighs 1" "$(spick --key 'r|nine' -- true)" "1|1"
same "short: a median of 10 seconds leaves the measured weight" "$(spick --key 'r|ten' -- true)" "9|0"
same "short: a short record comes before a measured weight" "$(spick --key 'r|both' -- true)" "1|1"
same "short: a median with leading zeros is read in base ten" "$(spick --key 'r|zeros' -- true)" "1|1"
same "short: a record that is not a number counts as none" "$(spick --key 'r|text' -- true) $(spick --key 'r|empty' -- true)" "4|0 4|0"
same "short: a family record alone does not count" "$(spick --key 'r|fam%20--a' -- true)" "4|0"
same "short: no record weighs the default" "$(spick --key 'r|none' -- true)" "4|0"
same "short: a given weight comes first" "$(spick --key 'r|nine' --weight 5 -- true)" "5|0"
got=$(spick --kind ci --key 'r|nine' -- true)
[[ "$got" == *"|0" ]] && ok "short: a CI job's weight comes first" || bad "short: a CI job's weight comes first" "got [$got]"
dur exact "$decl|make%20build" 3
same "short: a declared weight comes first" "$(in_dir "$decl" spick -- make build)" "7|0"
got=$(in_dir "$decl" spick --key 'r|nine' --device - -- make build)
[[ "$got" == *"|0" ]] && ok "short: a declared weight keeps a run with --key and --device from being short" || bad "short: a declared weight keeps a run with --key and --device from being short" "got [$got]"
got=$(SP_LIGHT=0 spick --key 'r|nine' -- true)
same "short: with no light runs there is no short one" "${got#*|}" 0
got=$(in_dir "$plain" spick --key 'r|nine' -- npm run dev)
same "short: a dev server is never short" "${got#*|}" 0
same "short: a bash -c line of several queued pieces is never short" "$(in_dir "$plain" spick --key 'r|nine' -- bash -c 'make test && npm test')" "4|0"
same "short: a bash -c line of one queued piece is" "$(in_dir "$plain" spick --key 'r|nine' -- bash -c 'make test')" "1|1"
hold --key 'r|nine'
same "short: an acquire is never short" "$(sed -n 's/^weight=//p' "$CC_HOSTQ_DIR"/leases/*)" 4
drop "$holder"

fresh
hold --weight 2
h1=$holder
set_now 1000005
set_load 9
dur exact 'r|s' 3
bgrun sr1 --key 'r|s' -- echo in
wait_until gone "$bg" && [[ "$(cat "$work/sr1.out")" == in && "$(now)" == 1000005 && "$(cat "$CC_HOSTQ_DIR/last-admit")" == 1000000 ]] \
  && ok "short: a short run goes in within the settle time and under a high load" || bad "short: a short run goes in within the settle time and under a high load" "$(cat "$work/sr1.err")"
bgrun sr2 --key 'r|first' -- echo in
wait_until is_n tickets 1
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "short: a first run with no record waits"; else bad "short: a first run with no record waits"; fi
grep -qx 'short=0' "$CC_HOSTQ_DIR"/tickets/* && ok "short: its ticket says it is not short" || bad "short: its ticket says it is not short"
kill -TERM "$bg"
wait "$bg" 2>/dev/null
drop "$h1"

fresh
dur exact 'r|g' 3
mkdir -p "$CC_HOSTQ_DIR/weights"
echo 3 > "$CC_HOSTQ_DIR/weights/r|g"
bash "$engine" run --key 'r|g' -- sh -c "echo 1000030 > '$nowf'" > /dev/null 2>&1
same "short: one long run among the samples leaves it short" "$(drec exact 'r|g') $(spick --key 'r|g' -- true)" "3|samples=3 30| 1|1"
bash "$engine" run --key 'r|g' -- sh -c "echo 1000060 > '$nowf'" > /dev/null 2>&1
same "short: once the median is long the measured weight is back" "$(drec exact 'r|g') $(spick --key 'r|g' -- true)" "30|samples=3 30 30| 2|0"

fresh
hold --key 'r|rel%20--a'
set_now 1000009
bash "$engine" release --owner-pid "$holder"
[[ "$(leases)" == 0 && ! -e "$CC_HOSTQ_DIR/durations" ]] && ok "duration: a release in under 10 seconds leaves none" || bad "duration: a release in under 10 seconds leaves none"
drop "$holder"
hold --kind ci --key 'ci|own/app|ci|quick'
set_now 1000014
bash "$engine" release --owner-pid "$holder"
same "duration: a CI job's release in under 10 seconds is recorded" "$(drec exact 'ci|own/app|ci|quick')" "5|samples=5|"
drop "$holder"

# The stub `npm` moves the clock STUB_SECS on (2 by default), ends with STUB_RC
# (1 by default) and leaves a mark when it is done.
mbin="$work/mbin"
mkdir -p "$mbin"
cat > "$mbin/npm" <<EOF
#!/bin/sh
echo \$((\$(cat "$nowf") + \${STUB_SECS:-2})) > "$nowf.npm" && mv -f "$nowf.npm" "$nowf"
: > "$work/mbin.ran"
exit "\${STUB_RC:-1}"
EOF
chmod +x "$mbin/npm"
mkey="$plain|npm%20run%20build"
# build_run <line>: the line run under the queue as a `bash -c` string, in a
# fresh store.
build_run() {
  fresh
  rm -f "$work/mbin.ran"
  ( cd "$plain" && PATH="$mbin:$PATH" bash "$engine" run -- bash -c "$1" ) > /dev/null 2>&1
}
for line in 'npm run build 2>&1 | tail -20' 'npm run build; echo rc=$?' 'true || npm run build' '! npm run build' 'npm run build &'; do
  build_run "$line"
  rc=$?
  # The build in the background may end after the run did.
  if [[ "$line" == *' &' ]]; then wait_until test -e "$work/mbin.ran"; fi
  [[ "$rc" == 0 && ! -e "$(durf exact "$mkey")" && "$(in_dir "$plain" spick -- npm run build)" == "2|0" ]] \
    && ok "duration: bash -c '$line' leaves no short record" || bad "duration: bash -c '$line' leaves no short record" "rc=$rc $(cat "$(durf exact "$mkey")" 2>&1)"
done
for line in 'npm run build' 'cd . && npm run build'; do
  STUB_RC=0 build_run "$line"
  same "duration: bash -c '$line' that succeeded is recorded" "$(drec exact "$mkey") $(in_dir "$plain" spick -- npm run build)" "2|samples=2| 1|1"
done
STUB_SECS=12 build_run 'npm run build 2>&1 | tail -20'
same "duration: a masked bash -c string of 10 seconds or more is recorded" "$(drec exact "$mkey")" "12|samples=12|"

# This stub `npm` answers TERM with a status of 0, as `flutter build` does.
cbin="$work/cbin"
mkdir -p "$cbin"
cat > "$cbin/npm" <<EOF
#!/bin/sh
trap 'exit 0' TERM
: > "$work/cancel.up"
while kill -0 $$ 2>/dev/null; do sleep 0.1; done
exit 1
EOF
chmod +x "$cbin/npm"
# cancel_run <seconds>: `npm run build` under the queue in a fresh store, passed
# TERM once that many seconds have gone by.
cancel_run() {
  fresh
  rm -f "$work/cancel.up"
  ( cd "$plain" && PATH="$cbin:$PATH" exec bash "$engine" run -- npm run build ) > /dev/null 2>&1 &
  bg=$!
  wait_until test -e "$work/cancel.up"
  set_now $((1000000 + $1))
  kill -TERM "$bg"
  wait "$bg"
}
cancel_run 4
rc=$?
[[ "$rc" == 0 && ! -e "$(durf exact "$mkey")" && "$(in_dir "$plain" spick -- npm run build)" == "2|0" ]] \
  && ok "duration: a cancelled run that ends with 0 in under 10 seconds leaves none" || bad "duration: a cancelled run that ends with 0 in under 10 seconds leaves none" "rc=$rc $(cat "$(durf exact "$mkey")" 2>&1)"
cancel_run 12
same "duration: a cancelled run that ends with 0 after 10 seconds or more is recorded" "$? $(drec exact "$mkey")" "0 12|samples=12|"
# The signal comes after the command was started and before the engine waits for
# it: hq_note, called in between, sends it once the stub is up.
fresh
rm -f "$work/cancel.up"
( cd "$plain" && PATH="$cbin:$PATH" exec bash -c '. "$1"
  up=$2
  hq_note() {
    while [ ! -e "$up" ] && kill -0 "$HQ_CHILD" 2>/dev/null; do sleep 0.05; done
    kill -TERM $$
  }
  hq_cmd_run -- npm run build' sig "$engine" "$work/cancel.up" ) > /dev/null 2>&1
rc=$?
[[ "$rc" == 0 && -e "$work/cancel.up" && ! -e "$(durf exact "$mkey")" ]] \
  && ok "duration: nor does one signalled before the engine waits for it" || bad "duration: nor does one signalled before the engine waits for it" "rc=$rc $(cat "$(durf exact "$mkey")" 2>&1)"

# full: leases of 2 and 2 fill the capacity of 4, the second on device $1 when
# given; the clock is at 1000200 and `r|s` and `r|t` are short.
full() {
  fresh
  dur exact 'r|s' 3
  dur exact 'r|t' 3
  hold --weight 2
  h1=$holder
  set_now 1000100
  hold --weight 2 --device "${1:--}"
  h2=$holder
  set_now 1000200
}
until_rel() { printf "while [ ! -e '%s/%s' ]; do sleep 0.1; done" "$work" "$1"; }
full
bgrun ep1 --key 'r|s' -- sh -c "$(until_rel ep.rel)"
x1=$bg
wait_until is_n tickets 1
held "extra: a short run names the capacity while it waits" 4/4 "무게 5/4"
set_now 1000229
sleep 0.5
[[ "$(tickets) $(leases)" == "1 2" ]] && ok "extra: a short run waits 29 seconds behind a full queue" || bad "extra: a short run waits 29 seconds behind a full queue" "$(tickets) $(leases)"
set_now 1000230
wait_until is_n leases 3 && grep -lqx 'weight=0' "$CC_HOSTQ_DIR"/leases/* \
  && ok "extra: at 30 seconds it goes in with a lease of weight 0" || bad "extra: at 30 seconds it goes in with a lease of weight 0" "$(cat "$work/ep1.err")"
[[ "$(bash "$engine" status)" == *"사용 무게 4/4 "* ]] && ok "extra: its lease adds nothing to the used weight" || bad "extra: its lease adds nothing to the used weight" "$(bash "$engine" status)"
bgrun ep2 --key 'r|t' -- echo in
x2=$bg
wait_until is_n tickets 1
set_now 1000300
sleep 0.5
if kill -0 "$x2" 2>/dev/null; then ok "extra: the next short run waits while the place is taken"; else bad "extra: the next short run waits while the place is taken"; fi
touch "$work/ep.rel"
wait_until gone "$x1"
wait_until gone "$x2" && ok "extra: it goes in once the place is free" || bad "extra: it goes in once the place is free"
bgrun ep3 --weight 1 -- echo in
wait_until is_n tickets 1
set_now 1000400
sleep 0.5
if kill -0 "$bg" 2>/dev/null; then ok "extra: a light run that is not short gets no extra place"; else bad "extra: a light run that is not short gets no extra place"; fi
kill -TERM "$bg"
wait "$bg" 2>/dev/null
drop "$h1"
drop "$h2"

full "$sdev"
bgrun ed1 --key 'r|s' --device "$sdev" -- echo in
x1=$bg
wait_until is_n tickets 1
set_now 1000300
sleep 0.5
if kill -0 "$x1" 2>/dev/null; then ok "extra: a short run still waits for its device"; else bad "extra: a short run still waits for its device"; fi
bgrun ed2 --key 'r|t' --device 'device:ios:iPhone 16' -- echo in
x2=$bg
wait_until is_n tickets 2
set_now 1000330
wait_until gone "$x2" && kill -0 "$x1" 2>/dev/null \
  && ok "extra: one on another device key with a space goes in" || bad "extra: one on another device key with a space goes in" "$(cat "$work/ed2.err")"
drop "$h1"
drop "$h2"
wait_until gone "$x1"

# Leases 2 and 1 of 4 leave room for a light run, but a heavy ticket has waited
# on capacity past HOSTQ_AGE_SECS.
fresh
dur exact 'r|s' 3
hold --weight 2
h1=$holder
set_now 1000100
hold --weight 1
h2=$holder
set_now 1000200
bgrun eg1 --weight 2 -- echo big
x1=$bg
wait_until is_n tickets 1
set_now 1000801
bgrun eg2 --key 'r|s' -- sh -c 'cat "$CC_HOSTQ_DIR/leases/$CC_HOSTQ_LEASE"'
x2=$bg
wait_until is_n tickets 2
set_now 1000830
sleep 0.5
if kill -0 "$x2" 2>/dev/null; then ok "extra: a short run waits behind an aged heavy ticket for 29 seconds"; else bad "extra: a short run waits behind an aged heavy ticket for 29 seconds"; fi
set_now 1000831
wait_until gone "$x2" && kill -0 "$x1" 2>/dev/null && grep -qx 'weight=0' "$work/eg2.out" \
  && ok "extra: at 30 seconds it passes that ticket in the extra place" || bad "extra: at 30 seconds it passes that ticket in the extra place" "$(cat "$work/eg2.out" "$work/eg2.err")"
drop "$h1"
drop "$h2"
wait_until gone "$x1"

# A lease in the extra place written by hand. Its owner, in $h3, is a process
# beside the runs: a run under the owner would count as nested and never queue.
extra_lease() {
  wait_holder > /dev/null 2>&1 &
  h3=$!
  holders+=("$h3")
  mkdir -p "$CC_HOSTQ_DIR/leases"
  printf 'pid=%s\nfp=%s\nweight=0\ndevice=-\nkind=대화형\nkey=x\ncmd=x\narrived=1000000\nadmitted=1000000\nrole=-\ntop=-\n' \
    "$h3" "$( . "$engine"; hq_fp "$h3" )" > "$CC_HOSTQ_DIR/leases/a-0001000000-0000000001-000001"
}
full
extra_lease
bgrun ew1 --weight 2 -- echo in
wait_until is_n tickets 1
held "extra: a heavy ticket's reason leaves the extra place out" 4/4 "무게 6/4"
kill -TERM "$bg"
wait "$bg" 2>/dev/null
drop "$h1"
drop "$h2"
drop "$h3"
fresh
bash "$engine" run -- true > /dev/null 2>&1
extra_lease
set_load 99
bgrun ew2 --weight 2 -- echo in
wait_until gone "$bg" && [[ "$(leases)" == 1 && "$(now)" == 1000000 ]] \
  && ok "extra: beside a lease in the extra place alone a heavy run goes in as the first" || bad "extra: beside a lease in the extra place alone a heavy run goes in as the first" "$(cat "$work/ew2.err")"
kill "$bg" 2>/dev/null
drop "$h3"

printf 'pid=1\nfp=x\nweight=1\nlight=1\n' > "$work/oldticket"
got=$( . "$engine"; hq_rec_read "$work/oldticket"; printf '%s' "$R_short" )
same "extra: a ticket with no short line is not short" "$got" 0

# short_rc <short's arguments...>: its exit status, then whatever it printed.
short_rc() {
  local out rc
  out=$(bash "$engine" short "$@" 2>&1)
  rc=$?
  printf '%s[%s]' "$rc" "$out"
}
fresh
same "short command: with no store it says no" "$(short_rc --key 'r|s' -- true)" "1[]"
[[ ! -e "$CC_HOSTQ_DIR" ]] && ok "short command: it makes no store" || bad "short command: it makes no store"
dur exact 'r|s' 3
dur exact 'r|l' 30
dur exact "$plain|make%20test" 3
store_sum() { ( cd "$CC_HOSTQ_DIR" && find . -type f -exec cksum {} + | sort; find . | sort ); }
before=$(store_sum)
same "short command: a short run is 0" "$(short_rc --key 'r|s' -- true)" "0[]"
same "short command: a long one is 1" "$(short_rc --key 'r|l' -- true)" "1[]"
same "short command: the key is made from the directory" "$(in_dir "$plain" short_rc -- make test) $(in_dir "$decl" short_rc -- make test)" "0[] 1[]"
same "short command: a given weight is 1" "$(short_rc --key 'r|s' --weight 1 -- true)" "1[]"
same "short command: a bad option is 1" "$(short_rc --nope -- true) $(short_rc --key 'r|s' --weight x -- true)" "1[] 1[]"
same "short command: no command is 1" "$(short_rc --key 'r|s' --) $(short_rc)" "1[] 1[]"
printf 'HOSTQ_DISABLE=1\n' > "$conf"
same "short command: a queue turned off is 1" "$(short_rc --key 'r|s' -- true)" "1[]"
[[ "$(store_sum)" == "$before" ]] && ok "short command: it changes nothing in the store" || bad "short command: it changes nothing in the store" "$(store_sum)"

# --- the engine: the estimate ------------------------------------------------------------

# queue_two: a lease of $lk taken at 1000000, a ticket of $tk put at 1000099 and
# one of $mk at 1000100 (13:48:20 UTC), both held back by the load. Returns once
# the last one has printed its first line, which goes to $first.
queue_two() {
  hold --weight 2 --key "$lk"
  h1=$holder
  set_load 9
  set_now 1000099
  bgrun eta1 --weight 2 --key "$tk" -- true
  x1=$bg
  wait_until is_n tickets 1
  set_now 1000100
  bgrun eta2 --weight 2 --key "$mk" -- true
  x2=$bg
  wait_until grep -q '줄에 섬' "$work/eta2.err"
  first=$(head -n 1 "$work/eta2.err")
}
stop_two() {
  kill -TERM "$x1" "$x2"
  wait "$x1" "$x2" 2>/dev/null
  drop "$h1"
}
lk='r|bash%20l.sh%20--a'
tk='r|bash%20t.sh%20--a'
mk='r|bash%20m.sh%20--a'

fresh
dur exact "$lk" 300
dur exact "$tk" 120
dur exact "$mk" 60
dur family 'r|bash%20m.sh' 9999
queue_two
same "estimate: the first line adds the lease's time left and the ticket ahead" "$first" \
  "hostq: 줄에 섬 — 앞 1개 · 예상 시작 13:54(6분 뒤) · 끝 13:55(7분 뒤) · 하나씩 돌 때 기준"
set_now 1000160
wait_until grep -q '^hostq: 대기 ' "$work/eta2.err"
second=$(sed -n 2p "$work/eta2.err")
same "estimate: the 60-second line carries it before the reason it waits" "$second" \
  "hostq: 대기 60초 — 앞 1개 · 사용 무게 2/4 · load1 9 · 예상 시작 13:54(5분 뒤) · 끝 13:55(6분 뒤) · 하나씩 돌 때 기준 · 막힘 부하 선 6"
ahead_of() { local v=${1#*— 앞 }; printf '%s' "${v%%개*}"; }
same "estimate: both lines count the same runs ahead" "$(ahead_of "$first")" "$(ahead_of "$second")"
stop_two

fresh
dur exact "$lk" 300
dur exact "$mk" 60
queue_two
same "estimate: a ticket ahead with no record makes it a lower bound" "$first" \
  "hostq: 줄에 섬 — 앞 1개 · 예상 시작 최소 3분 뒤(13:51 이후) · 끝 최소 4분 뒤(13:52 이후) · 근거 없는 실행 1개 · 하나씩 돌 때 기준"
stop_two

fresh
dur exact "$lk" 50
dur exact "$tk" 120
dur exact "$mk" 60
queue_two
same "estimate: a lease past its record makes it a lower bound" "$first" \
  "hostq: 줄에 섬 — 앞 1개 · 예상 시작 최소 2분 뒤(13:50 이후) · 끝 최소 3분 뒤(13:51 이후) · 근거 없는 실행 1개 · 하나씩 돌 때 기준"
stop_two

fresh
dur exact "$lk" 300
dur family 'r|bash%20t.sh' 120
dur family 'r|bash%20m.sh' 60
queue_two
same "estimate: times taken from the family are counted as guesses" "$first" \
  "hostq: 줄에 섬 — 앞 1개 · 예상 시작 13:54(6분 뒤) · 끝 13:55(7분 뒤) · 어림 2개(비슷한 명령의 기록) · 하나씩 돌 때 기준"
stop_two

fresh
dur exact "$lk" 300
dur exact "$tk" 120
queue_two
same "estimate: a run with no record of its own has no end" "$first" \
  "hostq: 줄에 섬 — 앞 1개 · 예상 시작 13:54(6분 뒤) · 끝 모름(이 실행의 기록 없음) · 하나씩 돌 때 기준"
stop_two

fresh
dur exact "$lk" abc
dur exact "$tk" ""
dur family 'r|bash%20m.sh' 60
queue_two
same "estimate: a record that is not a number counts as none" "$first" \
  "hostq: 줄에 섬 — 앞 1개 · 예상 시작 최소 0분 뒤(13:48 이후) · 끝 최소 1분 뒤(13:49 이후) · 근거 없는 실행 2개 · 어림 1개(비슷한 명령의 기록) · 하나씩 돌 때 기준"
stop_two

fresh
bash "$engine" run -- true > "$work/eta3.out" 2>&1
[[ ! -s "$work/eta3.out" ]] && ok "estimate: a run admitted at the first try prints nothing" || bad "estimate: a run admitted at the first try prints nothing" "$(cat "$work/eta3.out")"

# put_rec <leases|tickets> <name> <key> <role> <admitted>: a record by hand.
put_rec() {
  mkdir -p "$CC_HOSTQ_DIR/$1"
  printf 'pid=1\nfp=x\nweight=2\ndevice=-\nkind=무인\nkey=%s\ncmd=c %s\narrived=1000040\nadmitted=%s\nrole=%s\ntop=-\n' \
    "$3" "$2" "$5" "$4" > "$CC_HOSTQ_DIR/$1/$2"
}
fresh
set_now 1000100
put_rec leases a-1 'r|one%20--a' - 1000000
put_rec leases a-2 'r|two%20--a' - 1000000
put_rec leases a-3 'r|three' - 1000000
put_rec leases a-4 'r|four' - 1000000
put_rec leases a-5 'r|one%20--a' - ""
put_rec leases a-6 'r|one%20--a' serve 1000000
put_rec tickets b-1 'r|one%20--a' - ""
dur exact 'r|one%20--a' 300
dur family 'r|two' 300
dur exact 'r|four' 99
st=$(bash "$engine" status 2>&1)
lease_line() { printf '리스 %s · 출처 무인 · 소유 pid 1 · 무게 2 · 장치 - · 런 - · 스테이지 - · 입장 %s초 전 · 예상 끝 %s · c %s' "$1" "$2" "$3" "$1"; }
line_of() { printf '%s\n' "$st" | grep "^$1 "; }
same "status: a lease shows when it ends" "$(line_of '리스 a-1')" "$(lease_line a-1 100 '13:52(4분 뒤)')"
same "status: an end taken from the family is marked" "$(line_of '리스 a-2')" "$(lease_line a-2 100 '13:52(4분 뒤, 어림)')"
same "status: a lease with no record" "$(line_of '리스 a-3')" "$(lease_line a-3 100 '모름(기록 없음)')"
same "status: a lease past its record" "$(line_of '리스 a-4')" "$(lease_line a-4 100 '모름(기록보다 오래 돎)')"
same "status: a lease with no admission time" "$(line_of '리스 a-5')" "$(lease_line a-5 '?' '모름(입장 시각 없음)')"
same "status: a dev server's lease" "$(line_of '리스 a-6')" "$(lease_line a-6 100 '해당 없음(서버)')"
same "status: a ticket line has no estimate" "$(line_of '표 b-1')" "표 b-1 · 출처 무인 · 무게 2 · 장치 - · 런 - · 스테이지 - · 대기 60초 · c b-1"
# 200 seconds left of each of the two known leases; three leases tell nothing
# and the dev server is left out.
same "estimate: a dev server is left out, a lease with no admission time is not" \
  "$( . "$engine"; hq_conf_load; hq_eta_text b-1 'r|one%20--a' )" \
  "예상 시작 최소 6분 뒤(13:55 이후) · 끝 최소 11분 뒤(14:00 이후) · 근거 없는 실행 3개 · 어림 1개(비슷한 명령의 기록) · 하나씩 돌 때 기준"
out=$( . "$engine"; hq_conf_load; hq_eta_text b-9 'r|one%20--a' )
rc=$?
[[ "$rc" != 0 && -z "$out" ]] && ok "estimate: a ticket not in the queue has none" || bad "estimate: a ticket not in the queue has none" "rc=$rc [$out]"

# release_case <what the lease has> <key> <role> <admitted>: released 50 seconds
# after an admission at 1000000, the lease leaves no duration record.
release_case() {
  fresh
  set_now 1000050
  put_rec leases a-1 "$2" "$3" "$4"
  bash "$engine" release --owner-pid 1
  [[ "$(leases)" == 0 && ! -e "$CC_HOSTQ_DIR/durations" ]] \
    && ok "duration: release of a lease with $1 leaves none" || bad "duration: release of a lease with $1 leaves none" "leases=$(leases)"
}
release_case "no key" "" - 1000000
release_case "the serve role" 'r|rel' serve 1000000
release_case "no admission time" 'r|rel' - ""
release_case "an admission time that is not a number" 'r|rel' - x

# The wait loop alone, its estimate failing: refused twice, 60 seconds apart.
fresh
out=$( . "$engine"; hq_conf_load; tries=0
  hq_eta_text() { printf 'half'; return 1; }
  hq_lock() { :; }
  hq_unlock() { :; }
  hq_try_admit() {
    HQ_AHEAD=2; HQ_USED=1; tries=$((tries + 1))
    [ "$tries" -lt 2 ] || set_now 1000060
    [ "$tries" -ge 3 ]
  }
  O_KEY=k
  hq_wait 2>&1
  echo "rc=$?" )
same "estimate: one that fails is left out and the wait goes on" "$out" \
  $'hostq: 줄에 섬 — 앞 2개\nhostq: 대기 60초 — 앞 2개 · 사용 무게 1/4 · load1 0.1 · 막힘 없음\nrc=0'

fresh
mkdir -p "$CC_HOSTQ_DIR"
echo x > "$CC_HOSTQ_DIR/durations"
out=$(bash "$engine" run --key wk -- sh -c "echo 1000030 > '$nowf'; exit 3" 2>&1)
rc=$?
[[ "$rc" == 3 && -z "$out" && "$(cat "$CC_HOSTQ_DIR/durations")" == x ]] \
  && ok "duration: a store that cannot hold records changes neither the exit status nor the output" || bad "duration: a store that cannot hold records changes neither the exit status nor the output" "rc=$rc [$out]"
same "duration: the weight record keeps its two lines" "$(rec wk)" "1|samples=1|"
rm -f "$CC_HOSTQ_DIR/durations"
dur exact wk abc
bash "$engine" run --key wk -- sh -c "echo 1000037 > '$nowf'" > /dev/null 2>&1
rc=$?
same "duration: a damaged record is written anew" "$rc $(drec exact wk)" "0 7|samples=7|"

# --- status --------------------------------------------------------------------------

fresh
mkdir -p "$CC_HOSTQ_DIR"
t=$(now)
printf '%s\t거둔 표\tx\n%s\t거둔 표\ty\n%s\t고장 때 열림\tz\n' $((t - 100000)) $((t - 10)) $((t - 10)) > "$CC_HOSTQ_DIR/bypass.log"
st=$(bash "$engine" status)
[[ "$st" == *"고장 때 열림 1 · 낡은 사본 0 · 거둔 표 1"* ]] && ok "status: bypass counts cover the last 24 hours" || bad "status: bypass counts cover the last 24 hours" "$st"
[[ "${st%%$'\n'*}" != *"낡음"* ]] && ok "status: no copy, no stale line" || bad "status: no copy, no stale line"
inst="$XDG_DATA_HOME/cc-cmds/host-queue"
mkdir -p "$inst"
echo "deadbeef hostq.sh" > "$inst/installed-from"
st=$(bash "$engine" status)
[[ "${st%%$'\n'*}" == "hostq: 러너 훅 사본이 낡음 — install-runner-hooks.sh 를 다시 돌린다" && "$st" == *"낡은 사본 1"* ]] \
  && ok "status: a stale copy is reported first and logged" || bad "status: a stale copy is reported first and logged" "$st"
rm -rf "$inst"

# --- placement: which ticket goes in ---------------------------------------------------
# A copy of the engine and the classifier beside a mock `spot.sh`, which answers
# from the files of $mk: `class` (its output; none: exit 3), `ready` (one line for
# each call, the last one kept: 0, a reason, or `!<n>` for exit <n>) and `run`,
# shell code that may call `verdict <결과> <종료코드> <사유> <id> <시작>`. It writes
# its arguments to `log`, tab-separated, what it saw of a run to `ran` and the
# signals it got to `sig`.

pdir="$work/plugin"
mk="$work/mock"
mkdir -p "$pdir" "$work/plugin0" "$mk"
cp "$src/hostq.sh" "$src/classify.sh" "$pdir/"
cp "$src/hostq.sh" "$src/classify.sh" "$work/plugin0/"
{
  printf '#!/usr/bin/env bash\nm="%s"\n' "$mk"
  cat <<'EOF'
sub=$1
shift
{ printf '%s' "$sub"; for a in "$@"; do printf '\t%s' "$a"; done; echo; } >> "$m/log"
case "$sub" in
  class)
    [ -e "$m/class" ] || exit 3
    cat "$m/class"
    ;;
  ready)
    a=$(head -n 1 "$m/ready")
    if [ "$(grep -c . "$m/ready")" -gt 1 ]; then
      tail -n +2 "$m/ready" > "$m/ready.new" && mv "$m/ready.new" "$m/ready"
    elif [ -e "$m/last.do" ]; then
      . "$m/last.do"
    fi
    case "$a" in 0) exit 0 ;; '!'*) exit "${a#!}" ;; esac
    echo "$a"
    exit 1
    ;;
  run)
    id=$4 v=$6
    printf 'id=%s\nlease=%s\nleases=%s\nspot=%s\n' "$id" "${CC_HOSTQ_LEASE-none}" \
      "$(ls "$CC_HOSTQ_DIR/leases" | grep -c .)" "$(ls "$CC_HOSTQ_DIR/spot" | grep -c .)" > "$m/ran"
    for s in INT TERM HUP; do trap "echo $s >> '$m/sig'" "$s"; done
    verdict() {
      printf 'v=1\n결과=%s\n종료코드=%s\n사유=%s\n실행id=%s\n시작=%s\n비용=-\n' "$@" > "$v.new"
      mv "$v.new" "$v"
    }
    . "$m/run"
    ;;
esac
EOF
} > "$pdir/spot.sh"
engine="$pdir/hostq.sh"
cd "$org" || exit 2

# pfresh [<class>[:<reason>]] [<ready answers>]: a fresh store and mock; without
# arguments a linux run that can be sent, whose command ended with 0.
pfresh() {
  local c=${1:-linux} why=-
  fresh
  rm -f "$mk"/*
  case "$c" in *:*) why=${c#*:}; c=${c%%:*} ;; esac
  printf '%s\tAcme/app\t%s\n' "$c" "$why" > "$mk/class"
  printf '%s\n' "${2:-0}" > "$mk/ready"
  echo 'echo remote; verdict 돌았음 0 - "$id" 1000007' > "$mk/run"
}
# lcols <list>: columns of the last start record, joined by spaces.
lcols() { starts | tail -n 1 | cut -f "$1" | tr '\t' ' '; }
mlog() { grep "^$1" "$mk/log" 2>/dev/null; }
nlog() { mlog "$1" | grep -c .; }
clean_spot() { [[ -z "$(ls -A "$CC_HOSTQ_DIR/spot" 2>&1)" ]]; }
hexid() { [[ "$1" =~ ^[0-9a-f]{32}$ ]]; }

# lse <name> <rule> <weight> [device] [kind]: a lease by hand. tkt <name> <arrived>
# <rule> <weight> [reserve] [linux_max] [device] [kind]: a ticket by hand. The rule
# `light` makes a light run, `old` a record of an engine that writes no rule.
# CLS gives a class other than the rule, OPID and OFP a living owner.
rule_lines() {
  case "$1" in
    old) ;;
    light) printf 'light=1\nclass=-\nrule=-\n' ;;
    *) printf 'light=0\nclass=%s\nrule=%s\n' "${CLS:-$1}" "$1" ;;
  esac
}
lse() {
  mkdir -p "$CC_HOSTQ_DIR/leases" "$CC_HOSTQ_DIR/tickets"
  { printf 'pid=%s\nfp=%s\nweight=%s\ndevice=%s\nkind=%s\nkey=k\ncmd=c\narrived=999000\nadmitted=999000\nrole=%s\ntop=-\n' \
      "${OPID:-1}" "${OFP:-x}" "$3" "${4:--}" "${5:-무인}" "${ROLE:--}"
    rule_lines "$2"; } > "$CC_HOSTQ_DIR/leases/$1"
}
tkt() {
  mkdir -p "$CC_HOSTQ_DIR/leases" "$CC_HOSTQ_DIR/tickets"
  { printf 'pid=%s\nfp=%s\nweight=%s\ndevice=%s\nkind=%s\nkey=k\ncmd=c\narrived=%s\nshare=4\nrole=-\ntop=-\n' \
      "${OPID:-1}" "${OFP:-x}" "$4" "${7:--}" "${8:-무인}" "$2"
    rule_lines "$3"
    printf 'reserve=%s\nlinux_max=%s\nid=-\nreason=-\n' "${5:-0}" "${6:-2}"; } > "$CC_HOSTQ_DIR/tickets/$1"
}
# room: a fresh store of capacity 8, where a heavy run weighs 4 at most and the
# load line is 6.
room() {
  fresh
  printf 'HOSTQ_CAPACITY=8\n' > "$conf"
}
# pick <name> <ticket that goes in, or empty> [<why the first blocked one waits>]
pick() {
  local got
  got=$( . "$engine"; hq_conf_load; hq_decide 1000000; printf '%s|%s' "$HQ_CAND" "$HQ_WHY" )
  if [[ "${got%%|*}" == "$2" && ( -z "${3:-}" || "${got#*|}" == "$3" ) ]]; then ok "place: $1"; else bad "place: $1" "got [$got] want [$2|${3:-any}]"; fi
}

room
lse a-1 stay 4
lse a-2 stay 4
tkt b-1 999500 stay 2 4
tkt b-2 999900 macos 2
set_load 9
echo 999999 > "$CC_HOSTQ_DIR/last-admit"
pick "a macos ticket goes in whatever the capacity, the load and the settle time" b-2
tkt b-1 999000 stay 2 4
pick "and whatever holds back an aged ticket before it" b-2
room
lse a-1 macos 4
tkt b-1 999900 macos 4
pick "beside another macos run a macos ticket that fits goes in" b-1
set_load 9
pick "beside one it is held to the load" "" "부하 선 6"
set_load 0.1
lse a-2 light 1
pick "beside one it is held to the capacity" "" "무게 9/8"
echo 999999 > "$CC_HOSTQ_DIR/last-admit"
rm -f "$CC_HOSTQ_DIR/leases/a-2"
pick "beside one it is held to the settle time" "" "안정 14초 남음"
room
lse a-1 macos 3
lse a-2 stay 2
tkt b-1 999000 stay 4 0
tkt b-2 999900 macos 2
pick "beside one it waits behind a blocked ticket" "" "무게 9/8"
room
lse a-1 light 1 device:ios:A
tkt b-1 999800 macos 2 0 2 device:ios:A
pick "a macos ticket waits for its device" "" "장치 device:ios:A"
tkt b-2 999900 macos 2 0 2 device:ios:B
pick "and holds back no later one meanwhile" b-2 "장치 device:ios:A"

room
lse a-1 stay 2
tkt b-1 999900 stay 2 4
pick "a stay ticket goes in up to the capacity less the reserve" b-1
tkt b-1 999900 stay 3 4
pick "beyond that it waits" "" "macOS 몫 5/4"
tkt b-1 999900 stay 3 0
pick "with a reserve of 0 it goes in" b-1
room
lse a-1 macos 4
tkt b-1 999900 stay 4 4
pick "a macos run takes nothing from what stay runs may use" b-1
tkt b-1 999900 stay 2 4
set_load 9
pick "a macos run counts toward the share" "" "부하 선 6"
room
lse a-1 light 2
lse a-2 stay 2
tkt b-1 999900 stay 2 4
pick "a light run's weight is left out of the reserve" b-1
room
ROLE=serve lse a-1 stay 4
lse a-2 stay 0
lse a-3 stay 2
tkt b-1 999900 stay 2 4
pick "a dev server and the extra place are left out of it too" b-1
room
tkt b-1 999900 stay 4 6
pick "with no run there a stay ticket goes in whatever the reserve" b-1
room
lse a-1 macos 1
lse a-2 stay 4
tkt b-1 999000 stay 1 4
tkt b-2 999900 macos 2
pick "a ticket held back by the reserve alone holds back no macos ticket" b-2 "macOS 몫 5/4"
room
lse a-1 stay 3
tkt b-1 999800 stay 2 4
tkt b-2 999900 stay 1 4
pick "it holds back a later stay ticket" "" "macOS 몫 5/4"
tkt b-1 999000 stay 2 4
tkt b-2 999900 light 1
pick "but no light one, even past the age limit" b-2
room
tkt b-1 999399 stay 2 4
tkt b-2 999400 macos 2
pick "past the age limit a stay ticket ranks with the macos ones" b-1
tkt b-1 999400 stay 2 4
tkt b-2 999900 macos 2
pick "at the limit it does not yet" b-2

room
lse a-1 linux 1
tkt b-1 999990 linux 1 4
pick "a linux ticket goes in beside one linux run" b-1
lse a-2 linux 1
pick "the third linux run waits" "" "맥의 Linux 2/2"
tkt b-1 999990 linux 1 4 3
pick "the limit is the one on the ticket" b-1
CLS=linux lse a-2 stay 1
tkt b-1 999990 linux 1 4
pick "a run back from a spot host counts toward no limit" b-1
CLS=linux tkt b-0 999980 stay 4 4
pick "one that waits comes before a linux ticket" "" "macOS 몫 6/4"
room
tkt b-1 999990 linux 1 4 0
pick "a limit of 0 holds with no run there" "" "맥의 Linux 0/0"
room
lse a-1 macos 1
tkt b-1 999990 linux 1 4
pick "a macos run keeps linux tickets out" "" "macOS 실행 먼저"
room
lse a-1 light 1 device:ios:A
tkt b-1 999990 linux 1 4
tkt b-2 999995 macos 1 0 2 device:ios:A
pick "so does a macos ticket" "" "장치 device:ios:A"
room
lse a-1 light 1 device:ios:A
tkt b-1 999990 linux 1 4
tkt b-2 999995 stay 1 4 2 device:ios:A
pick "and a stay ticket" "" "맥에 남는 실행 먼저"
room
lse a-1 linux 1
tkt b-1 999980 linux 1 4 1
tkt b-2 999990 linux 1 4 2
pick "a blocked linux ticket holds back a later linux one" "" "맥의 Linux 1/1"
tkt b-2 999990 stay 1 4
pick "but no stay one" b-2
room
lse a-1 stay 4
lse a-2 macos 3
tkt b-1 999400 linux 4 4
tkt b-2 999990 light 1
pick "nor a light one up to the age limit" b-2 "무게 11/8, macOS 몫 8/4, macOS 실행 먼저"
tkt b-1 999399 linux 4 4
pick "past it one that lacks capacity holds back a light one" "" "무게 11/8, macOS 몫 8/4, macOS 실행 먼저"
tkt b-0 999000 stay 1 4
pick "but not while it stands behind a blocked heavy ticket" b-2 "macOS 몫 5/4"

# reserve_room <capacity> <reserve>: a fresh store with those two settings.
reserve_room() {
  fresh
  printf 'HOSTQ_CAPACITY=%s\nHOSTQ_MACOS_RESERVE=%s\n' "$1" "$2" > "$conf"
}
for s in "7 4 3" "8 6 2"; do
  read -r cap res free <<< "$s"
  reserve_room "$cap" "$res"
  lse a-1 light 1
  tkt b-1 999900 stay 4 "$res"
  pick "capacity $cap, reserve $res: beside light runs alone a heavier stay ticket goes in" b-1
  lse a-2 stay 1
  pick "capacity $cap, reserve $res: beside a stay run it waits" "" "macOS 몫 5/$free"
  rm -f "$CC_HOSTQ_DIR"/leases/*
  for n in 1 2 3 4 5; do lse "a-$n" light 1; done
  tkt b-1 999399 stay 4 "$res"
  tkt b-2 999990 light 1
  pick "capacity $cap, reserve $res: light runs that fill the capacity end up behind it" "" "무게 9/$cap"
done
reserve_room 7 4
lse a-1 stay 4
lse a-2 light 1
tkt b-1 999990 macos 4
set_load 9
echo 999999 > "$CC_HOSTQ_DIR/last-admit"
pick "beside a stay run heavier than the reserve leaves the first macos ticket goes in" b-1

# The reasons as a reader gets them. The owner lives, so nothing is reaped, and
# is no ancestor of the run below, which would else count as nested in its lease.
room
wait_holder > /dev/null 2>&1 &
OPID=$!
holders+=("$OPID")
OFP=$( . "$engine"; hq_fp "$OPID" )
lse a-1 stay 4
lse a-2 macos 1
tkt a-0000999990-1 999990 linux 1 4 0
tkt a-0000999991-1 999991 stay 4 4
want="막힘 a-0000999990-1 macOS 몫 5/4, 맥의 Linux 0/0, macOS 실행 먼저, 맥에 남는 실행 먼저"
st=$(bash "$engine" status | grep '^사용 무게 ')
[[ "$st" == *"$want" ]] && ok "place: status names every reason" || bad "place: status names every reason" "$st"
bgrun prog --weight 2 -- true
# The wait has begun once this line is out: the clock moves only then.
wait_until grep -q '^hostq: 줄에 섬' "$work/prog.err"
set_now 1000070
wait_until grep -q "^hostq: 대기 .* · ${want/a-0000999990-1 /}\$" "$work/prog.err" && ok "place: so does the progress line" || bad "place: so does the progress line" "$(cat "$work/prog.err")"
kill -TERM "$bg"
wait "$bg" 2>/dev/null
drop "$OPID"
unset OPID OFP

room
lse a-1 stay 1
tkt b-1 999980 old 1
tkt b-2 999990 linux 1 4
pick "a ticket of an older engine is judged by today's order" b-1
tkt b-1 999980 old 1 0 2 - ci
pick "a CI job's too" b-1
room
lse a-1 light 1
tkt b-1 999980 linux 1 4
tkt b-2 999990 old 1
pick "a stay ticket of an older engine keeps linux tickets out" b-2 "맥에 남는 실행 먼저"
room
lse a-1 light 1 device:ios:A
tkt b-1 999980 old 1 0 2 device:ios:A
tkt b-2 999990 linux 1 4
pick "one that waits for a device counts as a macos ticket" "" "장치 device:ios:A"
[[ "$( . "$engine"; hq_conf_load; hq_decide 1000000; printf '%s' "$HQ_MACOS" )" == 1 ]] && ok "place: and sends linux runs off" || bad "place: and sends linux runs off"
room
lse a-1 stay 4
lse a-2 old 4 - ci
tkt b-1 999990 macos 1
pick "a lease of an older engine for a CI job counts as a macos run" "" "무게 9/8"
room
lse a-1 old 4
tkt b-1 999990 stay 1 4
pick "any other one counts as a stay run" "" "macOS 몫 5/4"

# --- placement: the class of a run -------------------------------------------------------

# class_of <name> <want: class and reason> <command...>
class_of() {
  local name=$1 want=$2
  shift 2
  "$@" > "$work/p.out" 2> "$work/p.err"
  if [[ "$(nstarts)" == 1 && "$(lcols 6,12)" == "$want" ]]; then ok "class: $name"; else bad "class: $name" "want [$want] $(starts) $(cat "$work/p.err")"; fi
}
pfresh
class_of "a CI job is macos" "macos 맥-macos" bash "$engine" run --kind ci --weight 2 -- true
[[ ! -e "$mk/log" ]] && ok "class: spot.sh is asked nothing for it" || bad "class: spot.sh is asked nothing for it" "$(cat "$mk/log")"
pfresh
class_of "a run with a device is macos" "macos 맥-macos" bash "$engine" run --device device:ios:A --weight 2 -- true
pfresh
class_of "an acquire is stay" "stay 맥-남김:자리만" hold --weight 2
[[ "$(cat "$mk/log")" == ready ]] && ok "class: only whether spot is on is asked for it" || bad "class: only whether spot is on is asked for it" "$(cat "$mk/log")"
drop "$holder"
pfresh
class_of "a dev server is stay" "stay 맥-남김:로컬결과" env PATH="$dbin:$PATH" bash "$engine" run --weight 2 -- npm run dev
pfresh macos
class_of "macos from spot.sh" "macos 맥-macos" bash "$engine" run --weight 2 -- true
[[ "$(mlog class)" == "class"$'\t'"--top"$'\t'"$org"$'\t'"--"$'\t'"true" && "$(nlog ready)" == 0 ]] \
  && ok "class: spot.sh gets the top level and the command" || bad "class: spot.sh gets the top level and the command" "$(cat "$mk/log")"
pfresh macos 꺼짐
class_of "macos with spot off" "macos 맥-macos" bash "$engine" run --weight 2 -- true
for why in 비밀 로컬결과 미등록 커밋안됨 꺼짐 설정오류 대역; do
  pfresh "stay:$why"
  class_of "stay, $why" "stay 맥-남김:$why" bash "$engine" run --weight 2 -- true
done
pfresh
class_of "a linux run that finds room here" "linux 맥-한가" bash "$engine" run --weight 2 -- true
pfresh linux 상한
class_of "a linux run that cannot be sent" "linux 맥-스팟불가:상한" bash "$engine" run --weight 2 -- true
pfresh
class_of "a light run has none" "- -" bash "$engine" run --weight 1 -- true
[[ ! -e "$mk/log" ]] && ok "class: a light run is not classified" || bad "class: a light run is not classified" "$(cat "$mk/log")"
pfresh
class_of "no spot.sh" "stay 맥-남김:설정오류" bash "$work/plugin0/hostq.sh" run --weight 2 -- true
pfresh
class_of "no git top level" "stay 맥-남김:레포밖" in_dir "$work/nogit" bash "$engine" run --weight 2 -- true
pfresh
class_of "neither spot.sh nor a git top level" "stay 맥-남김:설정오류" in_dir "$work/nogit" bash "$work/plugin0/hostq.sh" run --weight 2 -- true
pfresh
rm -f "$mk/class"
class_of "a spot.sh that fails" "stay 맥-남김:설정오류" bash "$engine" run --weight 2 -- true
pfresh windows
class_of "an answer that cannot be read" "stay 맥-남김:설정오류" bash "$engine" run --weight 2 -- true

# reserve_case <ready answer> <want: reserve|rule|reason>: capacity 4.
reserve_case() {
  local got
  pfresh linux "$1"
  got=$( . "$engine"
    hq_conf_load
    hq_store_init
    hq_parse_opts --
    O_KIND=무인
    hq_derive true
    HQ_LIGHT=0
    hq_place true
    printf '%s|%s|%s' "$HQ_RESERVE" "$HQ_RULE" "$HQ_REASON" )
  same "reserve: ready answers [$1]" "$got" "$2"
}
reserve_case 0 "2|linux|-"
for why in 설정없음 꺼짐 실행기없음 도구없음; do reserve_case "$why" "0|stay|맥-스팟불가:$why"; done
reserve_case '!5' "0|stay|맥-스팟불가:실행기없음"
reserve_case nonsense "0|stay|맥-스팟불가:실행기없음"
for why in 자격없음 상한 동시상한 용량없음; do reserve_case "$why" "2|stay|맥-스팟불가:$why"; done

fresh
printf 'HOSTQ_CAPACITY=7\n' > "$conf"
three() { ( . "$engine"; hq_conf_load; printf '%s %s %s' "$C_MACOS_RESERVE" "$C_LINUX_MAX" "$C_SPOT_AFTER_SECS" ) 2> "$work/conf.err"; }
same "settings: the defaults of the three placement keys" "$(three)" "4 2 30"
printf 'HOSTQ_CAPACITY=7\nHOSTQ_MACOS_RESERVE=0\nHOSTQ_LINUX_MAX=0\nHOSTQ_SPOT_AFTER_SECS=0\n' > "$conf"
same "settings: each takes 0" "$(three) $(cat "$work/conf.err")" "0 0 0 "
printf 'HOSTQ_CAPACITY=7\nHOSTQ_MACOS_RESERVE=x\nHOSTQ_LINUX_MAX=-1\nHOSTQ_SPOT_AFTER_SECS=\n' > "$conf"
same "settings: a wrong value is ignored with a warning" "$(three) $(grep -c '경고' "$work/conf.err")" "4 2 30 3"

# --- placement: runs sent to a spot host --------------------------------------------------

# pbg <tag> <run's arguments>: like bgrun, in a way that INT reaches the engine.
pbg() { bgrun_int "$@"; }
always() { printf 'HOSTQ_CAPACITY=4\nHOSTQ_LINUX_MAX=0\n' > "$conf"; }

pfresh
hold --kind ci --weight 2
h1=$holder
bash "$engine" run --weight 2 --key 'r|spot' -- sh -c 'echo mac' > "$work/p.out" 2> "$work/p.err"
rc=$?
id=$(sed -n 's/^id=//p' "$mk/ran" 2>/dev/null)
[[ "$rc" == 0 && "$(cat "$work/p.out")" == remote && "$(lcols 2,3,5,6,7,8,12)" == "시작 1000007 스팟 linux 2 0 스팟-macos" ]] \
  && ok "spot: beside a macos run a linux one is sent at once" || bad "spot: beside a macos run a linux one is sent at once" "rc=$rc $(cat "$work/p.out" "$work/p.err") $(starts)"
hexid "$id" && [[ "$(scol 13)" == "$id" ]] && ok "spot: the start record carries the run id" || bad "spot: the start record carries the run id" "id=[$id] $(starts)"
[[ "$(mlog run)" == "run"$'\t'"--top"$'\t'"$org"$'\t'"--id"$'\t'"$id"$'\t'"--verdict"$'\t'"$CC_HOSTQ_DIR/spot/.verdict.$id"$'\t'"--"$'\t'"sh"$'\t'"-c"$'\t'"echo mac" ]] \
  && ok "spot: spot.sh gets the top level, the id, the verdict file and the command" || bad "spot: spot.sh gets the top level, the id, the verdict file and the command" "$(cat "$mk/log")"
[[ "$(sed 1d "$mk/ran" | tr '\n' ' ')" == "lease=none leases=1 spot=1 " ]] && ok "spot: a sent run holds a spot record and no lease" || bad "spot: a sent run holds a spot record and no lease" "$(cat "$mk/ran")"
[[ "$(nstarts)" == 2 && ! -e "$CC_HOSTQ_DIR/durations" && "$(count "$CC_HOSTQ_DIR/weights")" == 0 ]] && clean_spot \
  && ok "spot: it leaves one line, no weight or duration record and nothing in the store" || bad "spot: it leaves one line, no weight or duration record and nothing in the store" "$(starts) $(ls -A "$CC_HOSTQ_DIR/spot")"
drop "$h1"

pfresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
pbg p30 --weight 2 -- echo mac
wait_until is_n tickets 1
set_now 1000129
sleep 0.5
[[ "$(tickets) $(nlog run)" == "1 0" ]] && ok "spot: a linux run waits 29 seconds for room here" || bad "spot: a linux run waits 29 seconds for room here" "$(tickets) $(cat "$mk/log")"
set_now 1000130
wait_until gone "$bg"
# The request time is less the real seconds the engine took to get there.
[[ "$(cat "$work/p30.out")" == remote && "$(lcols 5,12)" == "스팟 스팟-넘침" ]] && in_range "$(scol 4)" 1000000 1000100 \
  && ok "spot: at 30 seconds it is sent" || bad "spot: at 30 seconds it is sent" "$(cat "$work/p30.err") $(starts)"
drop "$h1"

# One that is not sent for a long time and lacks capacity holds back light runs
# once it is past the age limit.
for age in 600 601; do
  pfresh
  printf 'HOSTQ_CAPACITY=4\nHOSTQ_SPOT_AFTER_SECS=100000\n' > "$conf"
  hold --weight 2
  h1=$holder
  hold --weight 1
  h2=$holder
  set_now 1000100
  pbg age --weight 2 --arrived $((1000100 - age)) -- echo mac
  x1=$bg
  wait_until is_n tickets 1
  bgrun lt --weight 1 -- echo in
  if [[ "$age" == 600 ]]; then
    wait_until gone "$bg" && [[ "$(cat "$work/lt.out")" == in && "$(tickets)" == 1 ]] \
      && ok "spot: up to the age limit a waiting linux run lets a light one by" || bad "spot: up to the age limit a waiting linux run lets a light one by" "$(cat "$work/lt.err")"
  else
    wait_until is_n tickets 2
    sleep 0.5
    [[ "$(tickets)" == 2 && ! -s "$work/lt.out" ]] && ok "spot: past it the light one waits" || bad "spot: past it the light one waits" "$(cat "$work/lt.err")"
  fi
  drop "$h1"
  drop "$h2"
  wait_until gone "$bg"
  wait_until gone "$x1"
  [[ "$(cat "$work/age.out" "$work/lt.out" | tr '\n' ' ') $(nlog run)" == "mac in  0" ]] && ok "spot: both run here in the end ($age)" || bad "spot: both run here in the end ($age)" "$(cat "$work/age.err" "$work/lt.err")"
done

# Refused right before it is sent, for good even: the reserve stays as it was.
pfresh linux $'0\n꺼짐'
hold --weight 2
h1=$holder
printf '0\n꺼짐\n' > "$mk/ready"
set_now 1000100
set_load 9
pbg pref --weight 2 --arrived 1000060 -- echo mac
refused() { grep -qx 'reason=맥-스팟불가:꺼짐' "$CC_HOSTQ_DIR"/tickets/a-* 2>/dev/null; }
wait_until refused
t=$(cat "$CC_HOSTQ_DIR"/tickets/a-* 2>/dev/null)
[[ "$t" == *$'\nclass=linux\nrule=stay\nreserve=2\nid=-\n'* && "$t" == *"arrived=1000060"* ]] \
  && ok "spot: refused right before it is sent, it waits on as a stay run with its reserve" || bad "spot: refused right before it is sent, it waits on as a stay run with its reserve" "$t"
drop "$h1"
wait_until gone "$bg"
[[ "$(cat "$work/pref.out")" == mac && "$(nlog run)" == 0 && "$(lcols 4,5,6,12,13)" == "1000060 맥 linux 맥-스팟불가:꺼짐 -" ]] \
  && ok "spot: it then runs here with that reason" || bad "spot: it then runs here with that reason" "$(cat "$work/pref.err") $(starts)"

# result <name> <what the mock does> <exit status> <output> <columns 3, 5, 6 and 12>
result() {
  local rc id
  pfresh
  always
  printf '%s\n' "$2" > "$mk/run"
  bash "$engine" run --weight 2 --arrived 999990 -- sh -c 'echo mac; exit 5' > "$work/p.out" 2> "$work/p.err"
  rc=$?
  id=$(sed -n 's/^id=//p' "$mk/ran" 2>/dev/null)
  if [[ "$rc" == "$3" && "$(cat "$work/p.out")" == "$4" && "$(lcols 3,5,6,12)" == "$5" && "$(scol 13)" == "$id" && "$(scol 4)" == 999990 \
    && "$(nstarts) $(nlog run) $(tickets) $(leases)" == "1 1 0 0" ]] && hexid "$id" && clean_spot; then
    ok "result: $1"
  else
    bad "result: $1" "rc=$rc out=[$(cat "$work/p.out")] $(starts) $(cat "$work/p.err")"
  fi
}
result "a command that ended with 0" 'verdict 돌았음 0 - "$id" 1000007; exit 9' 0 "" "1000007 스팟 linux 스팟-넘침"
result "a command that failed is not run again" 'verdict 돌았음 7 - "$id" 1000007' 7 "" "1000007 스팟 linux 스팟-넘침"
result "no start time: the time it was sent" 'verdict 돌았음 0 - "$id" -' 0 "" "1000000 스팟 linux 스팟-넘침"
result "not run" 'verdict 안돌았음 - 중단 "$id" -' 5 mac "1000000 맥 linux 맥-복귀:중단"
result "not run, for a reason nobody knows" 'verdict 안돌았음 - 이상함 "$id" -' 5 mac "1000000 맥 linux 맥-복귀:결과없음"
result "no verdict file, whatever the exit status" 'exit 0' 5 mac "1000000 맥 linux 맥-복귀:결과없음"
result "a verdict of another run" 'verdict 돌았음 0 - 0123456789abcdef0123456789abcdef 1000007' 5 mac "1000000 맥 linux 맥-복귀:결과없음"
result "a verdict whose exit status is no number" 'verdict 돌았음 x - "$id" 1000007' 5 mac "1000000 맥 linux 맥-복귀:결과없음"
result "a verdict of another version" 'verdict 돌았음 0 - "$id" 1; sed "s/^v=1/v=2/" "$v" > "$v.new"; mv "$v.new" "$v"' 5 mac "1000000 맥 linux 맥-복귀:결과없음"

# Back without a result, a run waits at its old place as a stay one.
pfresh
hold --kind ci --weight 2
h1=$holder
set_load 9
echo 'verdict 안돌았음 - 용량없음 "$id" -' > "$mk/run"
pbg back --weight 2 --arrived 999000 -- echo mac
# The ticket is written before the spot record goes, so both are waited for.
back() { grep -qx 'reason=맥-복귀:용량없음' "$CC_HOSTQ_DIR"/tickets/a-* 2>/dev/null && clean_spot; }
wait_until back
tk=$(cd "$CC_HOSTQ_DIR/tickets" && ls)
id=$(sed -n 's/^id=//p' "$mk/ran")
[[ "$tk" == a-0000999000-* && "$(cat "$CC_HOSTQ_DIR/tickets/$tk")" == *$'\nclass=linux\nrule=stay\nreserve=2\nid='"$id"$'\n'* ]] && clean_spot \
  && ok "back: its ticket keeps the arrival time, the reserve and the id" || bad "back: its ticket keeps the arrival time, the reserve and the id" "$tk $(cat "$CC_HOSTQ_DIR/tickets/$tk")"
drop "$h1"
wait_until gone "$bg"
[[ "$(cat "$work/back.out")" == mac && "$(nlog run)" == 1 && "$(lcols 4,5,6,12)" == "999000 맥 linux 맥-복귀:용량없음" ]] \
  && ok "back: it is not sent again" || bad "back: it is not sent again" "$(cat "$work/back.err") $(starts)"

# A signal that comes back here, as the command is being launched on this host.
# The stub `perl` holds only a start made after the mock wrote `held`.
hbin="$work/hbin"
mkdir -p "$hbin"
{
  printf '#!/bin/sh\nif [ -e "%s/held" ]; then\n' "$mk"
  printf '  : > "%s"\n' "$work/win.up"
  printf '  while [ ! -e "%s" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\n' "$work/win.go" "$$"
  printf 'fi\nexec "%s" "$@"\n' "$realperl"
} > "$hbin/perl"
chmod +x "$hbin/perl"
pfresh
always
rm -f "$work"/win.*
echo 'verdict 안돌았음 - 중단 "$id" -; : > "$m/held"' > "$mk/run"
PATH="$hbin:$PATH" bgrun bl --weight 2 -- sh -c ": > '$work/win.started'"
wait_until test -e "$work/win.up"
kill -TERM "$bg"
sleep 0.3
: > "$work/win.go"
wait "$bg"
rc=$?
[[ "$rc" == 143 && "$(nlog run)" == 1 && "$(sevents)" == "포기 " && "$(tickets) $(leases)" == "0 0" && ! -e "$work/win.started" ]] && clean_spot \
  && ok "back: a signal as the command is launched here ends the run without starting it" || bad "back: a signal as the command is launched here ends the run without starting it" "rc=$rc $(starts) $(cat "$work/bl.err")"

# sent_signal <signal> <exit status> <what the mock does once it got it> <name> <columns 2, 5, 6 and 12>
sent_signal() {
  local rc
  pfresh
  always
  printf ': > "$m/up"\nwhile [ ! -s "$m/sig" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\n%s\n' "$$" "$3" > "$mk/run"
  pbg ps --weight 2 -- echo mac
  wait_until test -e "$mk/up"
  kill "-$1" "$bg"
  wait "$bg"
  rc=$?
  if [[ "$rc" == "$2" && "$(cat "$mk/sig")" == "$1" && "$(lcols 2,5,6,12)" == "$5" && "$(nstarts) $(tickets) $(leases)" == "1 0 0" && ! -s "$work/ps.out" ]] \
    && [[ "$(scol 13)" == "$(sed -n 's/^id=//p' "$mk/ran")" ]] && clean_spot; then
    ok "signal: $4"
  else
    bad "signal: $4" "rc=$rc sig=[$(cat "$mk/sig" 2>/dev/null)] $(starts) $(cat "$work/ps.err")"
  fi
}
sent_signal INT 130 'verdict 안돌았음 - 중단 "$id" -' "INT reaches a sent run, which has then given up" "포기 - linux -"
sent_signal TERM 143 'verdict 안돌았음 - 중단 "$id" -' "TERM reaches a sent run, which has then given up" "포기 - linux -"
sent_signal HUP 129 'exit 1' "HUP reaches a sent run, which has then given up" "포기 - linux -"
sent_signal TERM 143 'verdict 돌았음 x - "$id" 1000007' "a sent run ended by a signal, whose exit status is no number, has given up" "포기 - linux -"
sent_signal TERM 3 'verdict 돌았음 3 - "$id" 1000007' "a sent run that ended in spite of it keeps its result" "시작 스팟 linux 스팟-넘침"

# What a run that has ended left on a spot host, or was about to send there.
pfresh
always
printf ': > "$m/up"\nwhile [ ! -s "$m/sig" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\nverdict 안돌았음 - 중단 "$id" -\n' "$$" > "$mk/run"
as R1 A#1 pbg pc --weight 2 -- echo mac
wait_until test -e "$mk/up"
got=$(grep -hE '^(run|stage)=' "$CC_HOSTQ_DIR"/spot/* | tr '\n' ' ')
[[ "$got" == "run=R1 stage=A#1 " ]] && ok "cancel: a spot record names its run and stage" || bad "cancel: a spot record names its run and stage" "$got"
got=$(cancel --run R2 --ended 1000200 2>&1)
[[ -z "$got" && ! -s "$mk/sig" ]] && ! clean_spot && ok "cancel: another run's sent run goes on" || bad "cancel: another run's sent run goes on" "$got"
got=$(cancel --run R1 --ended 1000200 2>&1)
wait_until gone "$bg" || kill -KILL "$bg" 2>/dev/null
wait "$bg"
rc=$?
[[ "$rc" == 143 && "$got" == "stage=A#1" && "$(cat "$mk/sig" 2>/dev/null)" == TERM && "$(nlog run)" == 1 && "$(sevents)" == "포기 " && "$(tickets) $(leases)" == "0 0" && ! -s "$work/pc.out" ]] && clean_spot \
  && ok "cancel: TERM reaches a sent run, which does not start here either" || bad "cancel: TERM reaches a sent run, which does not start here either" "rc=$rc [$got] $(starts) $(cat "$work/pc.err")"

# sent_mark <name> <runs of spot.sh>: the stage's run in $bg ends with 143 for the
# mark, and leaves one line and nothing else.
sent_mark() {
  local rc
  wait_until gone "$bg" || kill -KILL "$bg" 2>/dev/null
  wait "$bg"
  rc=$?
  if [[ "$rc" == 143 && "$(nlog run)" == "$2" && "$(sevents)" == "포기 " && "$(tickets) $(leases)" == "0 0" && ! -s "$work/pm.out" ]] && clean_spot; then
    ok "cancel mark: $1"
  else
    bad "cancel mark: $1" "rc=$rc $(starts) $(cat "$work/pm.out" "$work/pm.err" "$mk/log")"
  fi
  rm -f "$rd/run-end-cancel"
}
# The first `ready` is asked before the ticket is written, the last one right
# before the run is sent.
pfresh
always
rm -f "$rd/run-end-cancel"
printf '0\n0\n' > "$mk/ready"
printf ': > "%s"\n' "$rd/run-end-cancel" > "$mk/last.do"
CC_PIPELINE_RUN_DIR=$rd as R1 A#1 pbg pm --weight 2 -- echo mac
sent_mark "a run is not sent after the mark" 0
[[ "$(nlog ready)" == 2 ]] && ok "cancel mark: it came once the run was queued" || bad "cancel mark: it came once the run was queued" "$(cat "$mk/log")"
pfresh
always
printf 'verdict 안돌았음 - 용량없음 "$id" -\n: > "%s"\n' "$rd/run-end-cancel" > "$mk/run"
CC_PIPELINE_RUN_DIR=$rd as R1 A#1 pbg pm --weight 2 -- echo mac
sent_mark "a run that came back does not start here after the mark" 1
pfresh
always
rm -f "$work"/win.*
: > "$mk/held"
CC_PIPELINE_RUN_DIR=$rd PATH="$hbin:$PATH" as R1 A#1 bgrun pm --weight 2 -- echo mac
wait_until test -e "$work/win.up"
: > "$rd/run-end-cancel"
: > "$work/win.go"
sent_mark "a run whose launcher is starting is not sent after the mark" 0

# The stub `mktemp` fails for the store directories that `noput` names, so no file
# can be put there while every other write works.
xbin="$work/xbin"
mkdir -p "$xbin"
{
  printf '#!/bin/sh\nfor n in $(cat "%s/noput" 2>/dev/null); do\n' "$mk"
  printf '  case "$*" in */"$n"/.tmp.*) exit 1 ;; esac\ndone\nexec "%s" "$@"\n' "$realmktemp"
} > "$xbin/mktemp"
chmod +x "$xbin/mktemp"
# unwritable <name> <columns 2, 5, 6 and 12>: the run in $bg goes ahead without a
# lease after one warning and leaves one line and nothing else.
unwritable() {
  wait_until gone "$bg" || kill -KILL "$bg" 2>/dev/null
  wait "$bg" 2>/dev/null
  if [[ "$(cat "$work/pw.out")" == "mac none" && "$(grep -c '큐 고장' "$work/pw.err")" == 1 && "$(lcols 2,5,6,12)" == "$2" && "$(nstarts) $(tickets) $(leases)" == "1 0 0" ]] && clean_spot; then
    ok "unwritable: $1"
  else
    bad "unwritable: $1" "$(cat "$work/pw.out" "$work/pw.err") $(starts)"
  fi
}
nolease='echo "mac ${CC_HOSTQ_LEASE:-none}"'
pfresh
echo leases > "$mk/noput"
PATH="$xbin:$PATH" bgrun pw --weight 2 -- sh -c "$nolease"
unwritable "a lease" "시작 맥 linux 맥-한가"
pfresh
echo tickets > "$mk/noput"
PATH="$xbin:$PATH" bgrun pw --weight 2 -- sh -c "$nolease"
unwritable "a ticket" "시작 맥 linux 맥-한가"
pfresh
always
# The first ticket is written before the mock names the directories.
printf '0\n0\n' > "$mk/ready"
echo 'echo spot tickets > "$m/noput"' > "$mk/last.do"
PATH="$xbin:$PATH" bgrun pw --weight 2 -- sh -c "$nolease"
unwritable "a spot record and then the stay ticket" "시작 맥 linux 맥-스팟불가:실행기없음"
[[ "$(nlog run)" == 0 ]] && ok "unwritable: spot.sh was not run for it" || bad "unwritable: spot.sh was not run for it" "$(cat "$mk/log")"

# A spot record alone that cannot be written leaves the queue working: the run
# waits as a stay one and gets a lease.
pfresh
echo spot > "$mk/noput"
hold --kind ci --weight 2
h1=$holder
set_load 9
PATH="$xbin:$PATH" bgrun pw --weight 2 --arrived 999990 -- sh -c 'echo "mac ${CC_HOSTQ_LEASE:+lease}"'
unsent() { grep -qx 'reason=맥-스팟불가:실행기없음' "$CC_HOSTQ_DIR"/tickets/a-* 2>/dev/null; }
wait_until unsent
t=$(cat "$CC_HOSTQ_DIR"/tickets/a-* 2>/dev/null)
[[ "$t" == *$'\nclass=linux\nrule=stay\nreserve=2\nid=-\n'* && "$t" == *"arrived=999990"* ]] \
  && ok "unwritable: without a spot record the run waits on as a stay one" || bad "unwritable: without a spot record the run waits on as a stay one" "$t"
drop "$h1"
wait_until gone "$bg"
[[ "$(cat "$work/pw.out")" == "mac lease" && "$(nlog run)" == 0 && "$(lcols 2,4,5,6,12,13)" == "시작 999990 맥 linux 맥-스팟불가:실행기없음 -" \
  && "$(grep -c '경고 — 스팟 기록을 쓸 수 없음' "$work/pw.err")" == 1 ]] && ! grep -q '큐 고장' "$work/pw.err" && clean_spot \
  && ok "unwritable: it then runs here with a lease, after one warning" || bad "unwritable: it then runs here with a lease, after one warning" "$(cat "$work/pw.out" "$work/pw.err") $(starts)"

# The lock is lost right before the run is sent: `ready` answers once another
# engine holds it.
pfresh
always
printf '0\n0\n' > "$mk/ready"
printf ': > "$m/asked"\nwhile [ ! -e "$m/go" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\n' "$$" > "$mk/last.do"
HOSTQ_TEST_LOCK_SECS=2 bgrun pw --weight 2 -- sh -c "$nolease"
wait_until test -e "$mk/asked"
lock_hold
: > "$mk/go"
unwritable "the lock right before the run is sent" "시작 맥 linux 맥-한가"
[[ "$(nlog run)" == 0 ]] && ok "unwritable: nor was it run without the lock" || bad "unwritable: nor was it run without the lock" "$(cat "$mk/log")"
kill9 "$lp"
pfresh linux $'0\n상한'
always
echo 'echo tickets > "$m/noput"' > "$mk/last.do"
PATH="$xbin:$PATH" bgrun pw --weight 2 -- sh -c "$nolease"
unwritable "the stay ticket of a refused run" "시작 맥 linux 맥-스팟불가:상한"
pfresh
always
echo 'echo tickets > "$m/noput"; verdict 안돌았음 - 중단 "$id" -' > "$mk/run"
PATH="$xbin:$PATH" bgrun pw --weight 2 -- sh -c "$nolease"
unwritable "the stay ticket of a run that came back" "시작 맥 linux 맥-복귀:중단"
pfresh
echo leases > "$mk/noput"
wait_holder > /dev/null 2>&1 &
ohp=$!
holders+=("$ohp")
PATH="$xbin:$PATH" bash "$engine" acquire --owner-pid "$ohp" --weight 2 > /dev/null 2> "$work/pw.err" &
bg=$!
wait_until gone "$bg" || kill -KILL "$bg" 2>/dev/null
wait "$bg"
rc=$?
[[ "$rc" == 0 && "$(sevents)" == "시작 " && "$(tickets) $(leases)" == "0 0" ]] && ok "unwritable: an acquire whose lease cannot be written exits 0" || bad "unwritable: an acquire whose lease cannot be written exits 0" "rc=$rc $(starts)"

# A sent run whose engine was killed outright: the next engine writes its line.
# reaped <name> [ticket]: with `ticket` its ticket is left there too.
reaped() {
  local id tk
  pfresh
  always
  printf ': > "$m/up"\nwhile [ ! -e "$m/go" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\n' "$$" > "$mk/run"
  bgrun pk --weight 2 -- echo mac
  wait_until test -e "$mk/up"
  tk=$(cd "$CC_HOSTQ_DIR/spot" && ls)
  id=$(sed -n 's/^id=//p' "$mk/ran")
  [[ -z "${2:-}" ]] || cp "$CC_HOSTQ_DIR/spot/$tk" "$CC_HOSTQ_DIR/tickets/$tk"
  kill9 "$bg"
  : > "$mk/go"
  : > "$CC_HOSTQ_DIR/spot/.verdict.$id"
  set_now 1000900
  bash "$engine" run --weight 1 -- true
  if [[ "$(sevents)" == "포기 시작 " && "$(starts | sed -n 1p | cut -f 3,6,13)" == $'1000900\tlinux\t'"$id" && "$(tickets)" == 0 ]] && clean_spot; then
    ok "reaped: $1"
  else
    bad "reaped: $1" "$(starts) $(ls -A "$CC_HOSTQ_DIR/spot" "$CC_HOSTQ_DIR/tickets")"
  fi
}
reaped "a spot record of a dead engine leaves one line"
reaped "one whose ticket is there too leaves one line as well" ticket

pfresh
hold --kind ci --weight 2
h1=$holder
printf ': > "$m/up"\nwhile [ ! -e "$m/go" ] && kill -0 %s 2>/dev/null; do sleep 0.05; done\nverdict 돌았음 0 - "$id" 1000007\n' "$$" > "$mk/run"
bgrun pst --weight 2 -- echo mac
x1=$bg
wait_until test -e "$mk/up"
set_load 9
bgrun pst2 --kind ci --weight 2 -- echo in
x2=$bg
wait_until is_n tickets 1
set_now 1000012
st=$(bash "$engine" status)
id=$(sed -n 's/^id=//p' "$mk/ran")
tk=$(cd "$CC_HOSTQ_DIR/spot" && ls)
same "status: a run on a spot host" "$(printf '%s\n' "$st" | grep '^스팟 ')" "스팟 $tk · 출처 대화형 · 소유 pid $x1 · 실행 $id · 사유 스팟-macos · 보낸 지 12초 · echo mac"
[[ "$st" == *"리스 "*"소유 pid $h1 · 분류 macos · "* && "$st" == *"표 "*"출처 ci · 분류 macos · "* ]] && ok "status: leases and tickets show their class" || bad "status: leases and tickets show their class" "$st"
: > "$mk/go"
wait_until gone "$x1"
set_load 0.1
set_now 1000100
wait_until gone "$x2"
drop "$h1"

# --- placement: calls that are part of a spot run -----------------------------------------

# With spot off no room is left aside, so two stay leases fill the store.
part='echo "[${CC_HOSTQ_PART_OF-unset}]"'
pfresh stay:미등록 꺼짐
hold --weight 2
h1=$holder
set_now 1000100
hold --weight 2
h2=$holder
set_load 9
n=$(nstarts)
CC_HOSTQ_PART_OF=x bgrun pp --weight 2 -- sh -c "$part; cat \"\$CC_HOSTQ_DIR/leases/\$CC_HOSTQ_LEASE\""
wait_until gone "$bg"
[[ "$(head -n 1 "$work/pp.out")" == "[unset]" && "$(nstarts)" == "$n" ]] && grep -qx 'rule=macos' "$work/pp.out" \
  && ok "part: a heavy one goes in as a macos run, leaves no line and does not pass the mark on" || bad "part: a heavy one goes in as a macos run, leaves no line and does not pass the mark on" "$(cat "$work/pp.out" "$work/pp.err") $(starts)"
drop "$h1"
drop "$h2"
pfresh
out=$(CC_HOSTQ_PART_OF=x bash "$engine" run --weight 1 -- sh -c "$part" 2>&1)
[[ "$out" == "[unset]" && "$(nstarts)" == 0 ]] && ok "part: nor does a light one" || bad "part: nor does a light one" "$out $(starts)"
out=$(bash "$engine" run --weight 1 -- env CC_HOSTQ_PART_OF=x bash "$engine" run -- sh -c "$part" 2>&1)
[[ "$out" == "[unset]" ]] && ok "part: a nested one does not pass the mark on" || bad "part: a nested one does not pass the mark on" "$out"
printf 'HOSTQ_DISABLE=1\n' > "$conf"
out=$(CC_HOSTQ_PART_OF=x bash "$engine" run -- sh -c "$part" 2>&1)
[[ "$out" == "[unset]" ]] && ok "part: nor does one with the queue off" || bad "part: nor does one with the queue off" "$out"
pfresh
hold --kind ci --weight 2
h1=$holder
set_load 9
CC_HOSTQ_PART_OF=x bgrun pp --weight 2 -- echo mac
wait_until is_n tickets 1
grep -q '^asked=' "$CC_HOSTQ_DIR"/tickets/* && bad "part: its ticket has no request time" || ok "part: its ticket has no request time"
kill -TERM "$bg"
wait "$bg"
rc=$?
[[ "$rc" == 143 && "$(sevents)" == "시작 " && "$(tickets)" == 0 ]] && ok "part: ended by a signal it leaves no line" || bad "part: ended by a signal it leaves no line" "rc=$rc $(starts)"
CC_HOSTQ_PART_OF=x bgrun pp --weight 2 -- echo mac
wait_until is_n tickets 1
kill9 "$bg"
bash "$engine" run --weight 1 -- true
[[ "$(sevents)" == "시작 시작 " && "$(tickets)" == 0 ]] && ok "part: reaped it leaves none either" || bad "part: reaped it leaves none either" "$(starts)"
drop "$h1"

# --- placement: the variables in front ----------------------------------------------------

pfresh
always
bash "$engine" run --front FOO --front BAR_1 --weight 2 -- true > /dev/null 2>&1
[[ "$(mlog class)" == *$'\t--\tenv\tFOO=\tBAR_1=\ttrue' && "$(mlog run)" == *$'\t--\ttrue' ]] \
  && ok "front: the names reach spot.sh class alone" || bad "front: the names reach spot.sh class alone" "$(cat "$mk/log")"
pfresh
bash "$engine" run --weight 2 -- env FOO=1 true > /dev/null 2>&1
[[ "$(mlog class)" == *$'\t--\tenv\tFOO=1\ttrue' ]] && ok "front: an env in the command reaches it as it is" || bad "front: an env in the command reaches it as it is" "$(cat "$mk/log")"
for n in 1X A=B 'A B' ""; do
  bash "$engine" run --front "$n" -- true > /dev/null 2>&1
  rc=$?
  [[ "$rc" == 2 ]] && ok "front: [$n] is a usage error" || bad "front: [$n] is a usage error" "rc=$rc"
done
hold --front FOO --weight 2
rc=$?
bash "$engine" release --front FOO --owner-pid "$holder"
[[ "$rc $? $(leases)" == "0 0 0" ]] && ok "front: acquire and release take it" || bad "front: acquire and release take it" "rc=$rc leases=$(leases)"
drop "$holder"

# --- the rounds of an acquire and the reaping -----------------------------------------------

# round <arrived>: an acquire that waits; its pid is in $bg.
round() {
  bash "$engine" acquire --owner-pid "$ohp" --weight 2 --key 'r|round' --arrived "$1" > /dev/null 2> "$work/rd.err" &
  bg=$!
}
held_n() { count "$CC_HOSTQ_DIR/held"; }
held_time() { cat "$CC_HOSTQ_DIR"/held/* 2>/dev/null | cut -f 2,3,4 | tr '\t' ' '; }
pfresh
hold --kind ci --weight 2
h1=$holder
set_load 9
for t in 1000100 1000200; do
  set_now "$t"
  round 1000050
  wait_until is_n tickets 1
  kill -TERM "$bg"
  wait "$bg" 2>/dev/null
  same "rounds: the wait that ended at $t is the one kept" "$(held_n) $(held_time) $(sevents)" "1 포기 $t 1000050 시작 "
done
round 1000050
wait_until is_n tickets 1
kill9 "$bg"
set_now 1000300
bash "$engine" run --weight 1 -- true
same "rounds: so is one whose engine was killed" "$(held_n) $(held_time) $(sevents)" "1 포기 1000300 1000050 시작 시작 "
set_load 0.1
round 1000050
wait "$bg"
same "rounds: a start removes it" "$(held_n) $(leases) $(sevents)" "0 2 시작 시작 시작 "
bash "$engine" release --owner-pid "$ohp"
set_load 9
set_now 1000400
round 1000350
wait_until is_n tickets 1
kill -TERM "$bg"
wait "$bg" 2>/dev/null
set_now $((1000400 + 86400))
bash "$engine" run --weight 1 -- true
same "rounds: after a day it is still kept" "$(held_n) $(sevents)" "1 시작 시작 시작 시작 "
set_now $((1000400 + 86401))
bash "$engine" run --weight 1 -- true
same "rounds: after more than a day it moves to the start records with its time" "$(held_n) $(starts | grep 포기 | cut -f 3,4 | tr '\t' ' ')" "0 1000400 1000350"
rm -rf "$CC_HOSTQ_DIR/held"
: > "$CC_HOSTQ_DIR/held"
n=$(starts | grep -c 포기)
round 1000360
wait_until is_n tickets 1
kill -TERM "$bg"
wait "$bg" 2>/dev/null
[[ "$(starts | grep -c 포기)" == $((n + 1)) ]] && ok "rounds: with nowhere to keep it the line is written at once" || bad "rounds: with nowhere to keep it the line is written at once" "$(starts)"
drop "$h1"

# The clock runs on at every look, and a TERM comes between the removal of a dead
# ticket and its line: the line is written all the same, at the time given.
pfresh stay:미등록
hold --kind ci --weight 2
h1=$holder
set_load 9
bgrun rp --weight 2 --key 'r|dead' -- echo in
wait_until is_n tickets 1
kill9 "$bg"
bash -c '. "$1"
  clock=$2
  HQ_MY_FP=$(hq_fp $$)
  hq_parse_opts --kind 무인 --key own
  hq_conf_load
  hq_store_init
  hq_now() { local t; t=$(cat "$clock"); echo $((t + 1000)) > "$clock"; printf "%s" "$t"; }
  hq_bypass() { kill -TERM $$; }
  hq_wait_traps
  hq_reap 1000900
  echo late' _ "$engine" "$nowf" > "$work/rp.out" 2>&1
rc=$?
[[ "$rc" == 143 && ! -s "$work/rp.out" && "$(tickets)" == 0 && "$(starts | sed -n 2p | cut -f 2,3)" == $'포기\t1000900' && "$(nstarts)" == 3 ]] \
  && ok "reaped: a signal between the removal and the line loses neither, and the time is the decision's" || bad "reaped: a signal between the removal and the line loses neither, and the time is the decision's" "rc=$rc $(cat "$work/rp.out") $(starts)"
drop "$h1"
drop "$ohp"

# --- the wait: what brings a waiting engine back ----------------------------------------------
# The engine looks once a second here and the clock stands still unless the case
# moves it, so no minute passes by itself: a run that goes in was brought in by a
# look. Every program the engine calls writes its name and arguments to $evlog
# first. CC_TEST_HOSTQ_EVENT_ENGINE runs the events against another engine.

evlog="$work/ev.log"
evbin="$work/evbin"
evbin0="$work/evbin0"
mkdir -p "$evbin" "$evbin0" "$work/evtmp"
for t in awk cat cksum cut date grep head ls mkdir mkfifo mktemp mv od ps rm rmdir sed shasum sleep sort sysctl tail tr uname wc; do
  real=$(type -P "$t") || continue
  printf '#!/bin/bash\necho "%s $*" >> "%s"\nexec %s "$@"\n' "$t" "$evlog" "$real" > "$evbin/$t"
  cp "$evbin/$t" "$evbin0/$t"
done
printf '#!/bin/bash\nexit 1\n' > "$evbin0/mkfifo"
chmod +x "$evbin"/* "$evbin0"/*
# macOS checks a new executable at its first start, which takes a while: here, not
# in the first event that is timed.
for t in "$evbin"/* "$evbin0"/*; do "$t" --version > /dev/null 2>&1 < /dev/null; done
: > "$evlog"

# ev <tag> <run's arguments>: a run that waits; returns once it stands in line.
ev() {
  TMPDIR="$work/evtmp" PATH="${EV_BIN:-$evbin}:$PATH" HOSTQ_TEST_POLL=${EV_POLL:-1} bgrun "$@"
  wait_until grep -q '^hostq: 줄에 섬' "$work/$1.err"
}
ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
# ev_in <name> <pid> <tag>: that run goes in. The time it took since $t0 is
# printed, not judged.
ev_in() {
  local d end=0
  wait_until gone "$2" || end=1
  d=$(($(ms) - t0))
  if [[ "$end" == 0 && "$(cat "$work/$3.out")" == in ]]; then ok "wait: $1"; else bad "wait: $1" "${d}ms $(cat "$work/$3.err")"; fi
  echo "  ${d}ms"
}
# ev_sent <name> <pid> <tag> <reason>: that run goes to a spot host for the reason;
# the time is printed as above.
ev_sent() {
  local d
  wait_until gone "$2"
  d=$(($(ms) - t0))
  same "wait: $1" "$(cat "$work/$3.out") $(lcols 5,12)" "remote 스팟 $4"
  echo "  ${d}ms"
}
still() { if kill -0 "$2" 2>/dev/null; then ok "wait: $1"; else bad "wait: $1"; fi; }
let_go() { bash "$engine" release --owner-pid "$1"; }
# two_held <capacity> <weight> <weight>: two leases, h1 and h2, past the settle time.
two_held() {
  fresh
  printf 'HOSTQ_CAPACITY=%s\n' "$1" > "$conf"
  hold --weight "$2"
  h1=$holder
  set_now 1000100
  hold --weight "$3"
  h2=$holder
  set_now 1000200
}
# No spot.sh beside this one: no room is left aside for macos runs.
engine=${CC_TEST_HOSTQ_EVENT_ENGINE:-$work/plugin0/hostq.sh}

two_held 4 2 2
ev w1 --weight 1 -- echo in
sleep 0.5
n=$(wc -l < "$evlog")
sleep 3
same "wait: a waiting engine starts no program and takes no lock while nothing changes" "$(wc -l < "$evlog")" "$n"
still "it still waits then" "$bg"
t0=$(ms); let_go "$h2"
ev_in "a released lease lets it in" "$bg" w1
drop "$h2"
drop "$h1"

two_held 4 2 2
ev w2 --weight 1 -- echo in
t0=$(ms); drop "$h2"
ev_in "so does an owner that died without releasing" "$bg" w2
drop "$h1"

fresh
hold --weight 1
set_now 1000100
set_load 9
ev w3 --weight 2 -- echo in
t0=$(ms); set_load 0.5
ev_in "so does a load that drops" "$bg" w3
drop "$holder"

fresh
hold --weight 2
set_now 1000014
ev w4 --weight 2 -- echo in
t0=$(ms); set_now 1000015
ev_in "so does the end of the settle time" "$bg" w4
drop "$holder"

fresh
printf 'HOSTQ_CAPACITY=8\n' > "$conf"
hold --weight 4
h1=$holder
hold --weight 1 --device device:ios:L
h2=$holder
set_now 1000100
set_load 9
ev w5 --weight 2 -- echo in
x1=$bg
set_now 1000101
ev w6 --weight 1 --device device:ios:L -- echo in
t0=$(ms); let_go "$h2"
ev_in "a freed device lets a light run in behind another's heavy one that the load holds back" "$bg" w6
still "the heavy one waits on" "$x1"
set_load 0.1
wait_until gone "$x1"
drop "$h1"
drop "$h2"

for how in TERM KILL; do
  two_held 8 4 2
  ev w7 --weight 4 -- echo in
  x1=$bg
  set_now 1000201
  ev w8 --weight 2 -- echo in
  t0=$(ms)
  if [[ "$how" == KILL ]]; then kill9 "$x1"; else kill -TERM "$x1"; fi
  ev_in "an earlier waiter that ends by $how lets the next one in" "$bg" w8
  drop "$h1"
  drop "$h2"
done

# The ticket takes longer to remove than the pause lasts, so the time of the pause
# runs out while the engine is ending. /bin/bash, which on macOS is the 3.2 that
# cuts a trap short then, runs the engine.
evslow="$work/evslow"
mkdir -p "$evslow"
ln -s /bin/bash "$evslow/bash"
printf '#!/bin/bash\ncase "$1" in */tickets/*) /bin/sleep 2 ;; esac\nexec %s "$@"\n' "$(type -P mv)" > "$evslow/mv"
chmod +x "$evslow/mv"
# ev_end <signal> <ceiling>: sends it to the waiting engine; sets rc to the exit
# code, `-` when the engine is still there at the ceiling.
ev_end() {
  kill "-$1" "$bg"
  if CC_TEST_WAIT_CEILING=$2 wait_until gone "$bg"; then
    wait "$bg" 2>/dev/null
    rc=$?
  else
    rc=-
    kill -KILL "$bg" 2>/dev/null
  fi
}
for how in TERM:143 HUP:129; do
  two_held 4 2 2
  EV_BIN="$evslow:$evbin" ev w19 --weight 1 -- echo in
  sleep 0.5
  ev_end "${how%:*}" 120
  same "wait: ${how%:*} in a pause ends the engine for good" "$rc/$(tickets)/$(cat "$work/w19.out")" "${how#*:}/0/"
  drop "$h1"
  drop "$h2"
done

# A caller may send KILL soon after TERM, so the end does not wait for the pause to
# run out: this one lasts 99 seconds.
two_held 4 2 2
EV_POLL=99 EV_BIN="$evslow:$evbin" ev w20 --weight 1 -- echo in
sleep 0.5
ev_end TERM 40
same "wait: TERM ends a long pause at once" "$rc/$(tickets)/$(cat "$work/w20.out")" "143/0/"
drop "$h1"
drop "$h2"

two_held 8 4 2
ev w9 --weight 4 -- sh -c "echo 1 >> '$work/ev-order'; echo in"
x1=$bg
set_now 1000201
ev w10 --weight 2 -- sh -c "echo 2 >> '$work/ev-order'; echo in"
t0=$(ms); let_go "$h1"; let_go "$h2"
ev_in "two waiters go in on one change" "$bg" w10
wait_until gone "$x1"
same "wait: in the order they came" "$(tr -d '\n' < "$work/ev-order")" 12
drop "$h1"
drop "$h2"

two_held 4 2 2
dur exact 'r|evs' 3
ev w11 --key 'r|evs' -- echo in
set_now 1000229
sleep 1.5
still "a short run waits 29 seconds" "$bg"
t0=$(ms); set_now 1000230
ev_in "at 30 seconds it takes the extra place" "$bg" w11
drop "$h1"
drop "$h2"

two_held 8 4 2
set_now 1000300
ev w12 --kind 대화형 --weight 4 -- echo in
x1=$bg
ev w13 --kind 무인 --weight 2 --arrived 1000200 -- echo in
set_now 1000800
sleep 1.5
still "an unattended run waits behind a blocked interactive one" "$bg"
t0=$(ms); set_now 1000801
ev_in "past the age limit it passes that one" "$bg" w13
drop "$h1"
drop "$h2"
wait_until gone "$x1"

# The lease's owner turns into another process with the same pid.
fresh
wait_holder > /dev/null 2>&1 &
h1=$!
holders+=("$h1")
OPID=$h1 OFP=$( . "$src/hostq.sh"; hq_fp "$h1" ) lse a-0000999000-1 stay 4
ev w14 --weight 2 -- echo in
OPID=$h1 OFP='Thu Jan 1 00:00:00 1970' lse a-0000999000-1 stay 4
t0=$(ms); set_now 1000060
ev_in "a lease whose pid is another process by now is freed at the check of the minute" "$bg" w14
drop "$h1"

two_held 4 2 2
ev w15 --weight 1 -- echo in
rm -f "$CC_HOSTQ_DIR"/tickets/*
wait_until is_n tickets 1 && ok "wait: a ticket that is gone is written again" || bad "wait: a ticket that is gone is written again"
t0=$(ms); let_go "$h2"
ev_in "and its run goes in" "$bg" w15
drop "$h1"
drop "$h2"

# The pipe of the pause is closed before the command starts.
fds='for n in 3 4 5 6 7 8 9; do if { : >&$n; } 2>/dev/null; then echo "$n"; fi; done'
two_held 4 2 2
ev w16 --weight 1 -- bash -c "$fds"
let_go "$h2"
wait_until gone "$bg"
same "wait: the command holds no descriptor of the wait" "$(cat "$work/w16.out")" "$(bash -c "$fds")"
drop "$h1"
drop "$h2"
same "wait: none of these waits called sleep to pause" "$(grep -cx 'sleep 1' "$evlog")" 0

# Without the pipe, and for a pause under a second, it is `sleep`.
slept() { [[ "$(grep -cx "sleep $1" "$evlog")" -ge 2 ]]; }
for s in 1 0.1; do
  : > "$evlog"
  two_held 4 2 2
  if [[ "$s" == 1 ]]; then b=$evbin0; else b=$evbin; fi
  EV_BIN=$b EV_POLL=$s ev w17 --weight 1 -- echo in
  wait_until slept "$s" && ok "wait: sleep $s stands in for the pipe" || bad "wait: sleep $s stands in for the pipe" "$(cat "$evlog")"
  t0=$(ms); let_go "$h2"
  ev_in "the run goes in all the same ($s)" "$bg" w17
  drop "$h1"
  drop "$h2"
done
[[ -z "$(ls -d "$work/evtmp"/cc-hostq-wait.* 2>/dev/null)" ]] && ok "wait: no pipe is left behind" || bad "wait: no pipe is left behind"

engine="$pdir/hostq.sh"
pfresh
hold --weight 2
set_now 1000100
set_load 9
ev w18 --weight 2 -- echo in
set_now 1000129
sleep 1.5
same "wait: a linux run waits 29 seconds for room" "$(tickets) $(nlog run)" "1 0"
t0=$(ms); set_now 1000130
ev_sent "at 30 seconds the look sends it" "$bg" w18 스팟-넘침
drop "$holder"

# held_by <name> <reason>: what the first blocked ticket waits for right now.
held_by() {
  same "wait: $1" "$( . "$engine"; hq_conf_load; hq_decide "$(now)"; printf '%s' "$HQ_WHY" )" "$2"
}

pfresh
hold --weight 2
h1=$holder
set_now 1000100
set_load 9
ev w21 --weight 2 -- echo in
sleep 1.5
same "wait: a linux run waits for the load" "$(tickets) $(nlog run)" "1 0"
t0=$(ms); OPID=$h1 OFP=$( . "$engine"; hq_fp "$h1" ) tkt b-0001000100-1 1000100 macos 2
ev_sent "a macos ticket that appears sends it" "$bg" w21 스팟-macos
drop "$h1"

# hand_leases <rule> <weight>: a lease of that rule and a stay one of weight 1, both
# owned by the living h1.
hand_leases() {
  wait_holder > /dev/null 2>&1 &
  h1=$!
  holders+=("$h1")
  OFP=$( . "$engine"; hq_fp "$h1" )
  OPID=$h1 lse a-0000999000-1 "$1" "$2"
  OPID=$h1 lse a-0000999000-2 stay 1
  unset OFP
}

pfresh
printf 'HOSTQ_CAPACITY=8\nHOSTQ_MACOS_RESERVE=0\nHOSTQ_LINUX_MAX=1\nHOSTQ_SPOT_AFTER_SECS=100000\n' > "$conf"
hand_leases linux 2
ev w22 --weight 2 -- echo in
held_by "a linux run waits for the number of linux runs here" "맥의 Linux 1/1"
t0=$(ms); rm -f "$CC_HOSTQ_DIR/leases/a-0000999000-1"
ev_in "it goes in once that number drops" "$bg" w22
drop "$h1"

pfresh stay:비밀
printf 'HOSTQ_CAPACITY=8\nHOSTQ_MACOS_RESERVE=4\n' > "$conf"
hand_leases stay 3
ev w23 --weight 2 -- echo in
held_by "a stay run waits for the share kept for macos runs" "macOS 몫 6/4"
t0=$(ms); rm -f "$CC_HOSTQ_DIR/leases/a-0000999000-1"
ev_in "it goes in once that share is free again" "$bg" w23
drop "$h1"

pfresh
hold --weight 2
h1=$holder
printf '0\n꺼짐\n' > "$mk/ready"
set_now 1000100
set_load 9
ev w24 --weight 2 -- echo in
set_now 1000130
wait_until refused && ok "wait: a run that cannot be sent after all waits on as a stay run" || bad "wait: a run that cannot be sent after all waits on as a stay run" "$(cat "$CC_HOSTQ_DIR"/tickets/* "$work/w24.err")"
still "it is still in line then" "$bg"
t0=$(ms); let_go "$h1"
ev_in "and goes in here once there is room" "$bg" w24
same "wait: nothing was sent, and the start record says why" "$(nlog run) $(lcols 5,6,12)" "0 맥 linux 맥-스팟불가:꺼짐"
drop "$h1"

cd "$here" || exit 2
engine="$src/hostq.sh"

# --- the decision against one made by programs --------------------------------------------------
# Stores made at random, each judged twice: by hq_decide, and by was_decide, which
# sorts with `sort` and compares the load with `awk`. And whenever the ticket of a
# waiting engine goes in or is to be sent by the decision under the lock, the look
# without it must say so.

was_load_ok() {
  local l
  l=$(hq_load1)
  [ -n "$l" ] || return 0
  awk -v l="$l" -v f="$C_LOAD_FACTOR" -v n="$(hq_ncpu)" 'BEGIN { exit !(l + 0 < f * n) }'
}
was_load_line() {
  awk -v f="$C_LOAD_FACTOR" -v n="$(hq_ncpu)" 'BEGIN { printf "%g", f * n }'
}
was_settle_left() {
  local last=""
  if [ -f "$HQ_DIR/last-admit" ]; then
    IFS= read -r last < "$HQ_DIR/last-admit" 2>/dev/null || true
  fi
  case "$last" in ''|*[!0-9]*) printf 0; return 0 ;; esac
  printf '%s' $((C_SETTLE_SECS - ($1 - last)))
}
was_ticket_order() {
  local f nl=$'\n' lines="" name eg
  for f in "$HQ_DIR"/tickets/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    hq_rule_set ticket
    name=${f##*/}
    eg=${name:0:1}
    if [ "$R_rule" = macos ] || [ $(($1 - R_arrived)) -gt "$C_AGE_SECS" ]; then eg=0; fi
    lines="$lines$eg $R_arrived $name $R_weight $R_light $R_share $R_short $R_rule $R_reserve $R_linux_max ${R_device:--}$nl"
  done
  printf '%s' "$lines" | LC_ALL=C sort -k1,1 -k2,2n -k3,3
}
was_decide() {
  local now=$1 f nl=$'\n' used=0 nlease=0 ldevs="" sorted arr name w d lt ahead=0 mine_seen=0 o
  local blocked=0 guard=0 fits left why share st taken=0 extra
  local rule res lmax nmac=0 nlin=0 rest=0 wmac=0 wstay=0 rblocked=0 lblocked=0 held rwhy lwhy
  HQ_CAND=""
  HQ_CAND_EXTRA=0
  HQ_WHY=""
  HQ_WHY_NAME=""
  for f in "$HQ_DIR"/leases/[ab]-*; do
    [ -f "$f" ] || continue
    hq_rec_read "$f" || continue
    ldevs="$ldevs$R_device$nl"
    [ "$R_role" != serve ] || continue
    if [ "$((10#$R_weight))" -eq 0 ]; then taken=1; continue; fi
    used=$((used + R_weight))
    nlease=$((nlease + 1))
    hq_rule_set lease
    case "$R_rule" in
      macos) nmac=$((nmac + 1)) ;;
      stay) rest=$((rest + R_weight)) ;;
      linux) rest=$((rest + R_weight)); nlin=$((nlin + 1)) ;;
    esac
  done
  sorted=$(was_ticket_order "$now")
  HQ_USED=$used
  while read -r _ _ _ _ _ _ _ rule _; do
    case "$rule" in
      macos|old-macos) wmac=$((wmac + 1)) ;;
      stay|old-stay) wstay=$((wstay + 1)) ;;
    esac
  done <<EOF
$sorted
EOF
  HQ_MACOS=0
  [ $((nmac + wmac)) -eq 0 ] || HQ_MACOS=1
  while read -r _ arr name w lt share st rule res lmax d; do
    [ -n "$name" ] || continue
    if [ "$name" = "$HQ_TICKET" ]; then mine_seen=1; fi
    [ "$mine_seen" = 1 ] || ahead=$((ahead + 1))
    [ -z "$HQ_CAND" ] || continue
    why=""
    o=""
    while IFS= read -r o; do
      [ -n "$o" ] || continue
      if hq_dev_clash "$d" "$o"; then o=clash; break; fi
    done <<EOF
$ldevs
EOF
    if [ "$o" = clash ]; then
      why="장치 $d"
    elif { [ "$nlease" -eq 0 ] && [ "$rule" != linux ]; } || { [ "$rule" = macos ] && [ "$nmac" -eq 0 ]; }; then
      HQ_CAND=$name
    else
      rwhy=""
      lwhy=""
      fits=0
      [ $((used + w)) -gt "$C_CAPACITY" ] || fits=1
      if [ "$lt" = 1 ]; then
        extra=0
        if [ "$st" = 1 ] && [ "$taken" = 0 ] && [ $((now - arr)) -ge "$HQ_SHORT_WAIT_SECS" ]; then extra=1; fi
        if [ "$extra" = 1 ] && { [ "$guard" = 1 ] || [ "$fits" = 0 ]; }; then
          HQ_CAND=$name
          HQ_CAND_EXTRA=1
          continue
        fi
        [ "$guard" = 0 ] || continue
      else
        case "$rule" in
          macos) held=$blocked ;;
          linux) held=$((blocked + rblocked + lblocked)) ;;
          *) held=$((blocked + rblocked)) ;;
        esac
        [ "$held" -eq 0 ] || continue
      fi
      [ "$fits" = 1 ] || why="무게 $((used + w))/${C_CAPACITY}"
      if [ "$lt" != 1 ]; then
        if [ "$nlease" -gt 0 ]; then
          left=$(was_settle_left "$now")
          [ "$left" -le 0 ] || why="${why:+$why, }안정 ${left}초 남음"
          if [ $((used + w)) -gt "$share" ] && ! was_load_ok; then
            why="${why:+$why, }부하 선 $(was_load_line)"
          fi
          if [ "$rule" != macos ] && [ "$res" -gt 0 ] && [ "$rest" -gt 0 ] && [ $((rest + w)) -gt $((C_CAPACITY - res)) ]; then
            rwhy="macOS 몫 $((rest + w))/$((C_CAPACITY - res))"
          fi
        fi
        if [ "$rule" = linux ]; then
          [ "$nlin" -lt "$lmax" ] || lwhy="맥의 Linux $nlin/$lmax"
          [ "$HQ_MACOS" = 0 ] || lwhy="${lwhy:+$lwhy, }macOS 실행 먼저"
          [ "$wstay" -eq 0 ] || lwhy="${lwhy:+$lwhy, }맥에 남는 실행 먼저"
        fi
        if [ "$fits" = 0 ] && [ $((now - arr)) -gt "$C_AGE_SECS" ]; then guard=1; fi
      fi
      if [ -z "$why$rwhy$lwhy" ]; then
        HQ_CAND=$name
      elif [ "$rule" = linux ]; then
        lblocked=1
      elif [ -n "$why" ]; then
        blocked=1
      else
        rblocked=1
      fi
      [ -z "$rwhy" ] || why="${why:+$why, }$rwhy"
      [ -z "$lwhy" ] || why="${why:+$why, }$lwhy"
    fi
    if [ -n "$why" ] && [ -z "$HQ_WHY" ]; then
      HQ_WHY=$why
      HQ_WHY_NAME=$name
    fi
  done <<EOF
$sorted
EOF
  HQ_AHEAD=$ahead
}

# rnd <word...>: sets RND to one of the words.
rnd() { shift $((RANDOM % $#)); RND=$1; }
# rnd_rec <file> <ticket|lease>: a record at random, owned by this shell.
rnd_rec() {
  local w d r light=0 rec
  rnd 0 1 1 2 2 3 4 5; w=$RND
  rnd - - - - - device:android:e1 'device:ios:X Y' 'device:android:*' device:android:e1,device:ios:Z; d=$RND
  rnd stay stay linux linux macos old light light; r=$RND
  rec="pid=$$"$'\n'"fp=x"$'\n'"weight=$w"$'\n'"device=$d"$'\n'
  rnd 무인 무인 대화형 ci; rec="${rec}kind=$RND"$'\n'"key=k"$'\n'
  case "$r" in old) ;; light) light=1; rec="${rec}light=1"$'\n'"rule=-"$'\n' ;; *) rec="${rec}light=0"$'\n'"rule=$r"$'\n' ;; esac
  if [ "$2" = lease ]; then
    rnd - - - - - - serve; rec="${rec}role=$RND"$'\n'"admitted=999000"$'\n'
  else
    rnd 0 2 4 4 6; rec="${rec}arrived=$3"$'\n'"share=$RND"$'\n'
    rnd 0 2 4; rec="${rec}reserve=$RND"$'\n'
    rnd 0 1 2 2; rec="${rec}linux_max=$RND"$'\n'
    [ "$light" = 0 ] || { rnd 0 1; rec="${rec}short=$RND"$'\n'; }
  fi
  printf '%s' "$rec" > "$1"
}
decision() { printf -v DEC '%s|' "$HQ_CAND" "$HQ_CAND_EXTRA" "$HQ_WHY" "$HQ_WHY_NAME" "$HQ_AHEAD" "$HQ_USED" "$HQ_MACOS"; }
# rnd_stores <seed> <count>: one line for each store on which the two differ or a
# look misses, then the counts of tickets that went in, were sent and waited on.
rnd_stores() {
  local i n at was order due went=0 sent=0 quiet=0 names nl=$'\n'
  . "$engine"
  hq_conf_load
  HQ_DIR="$work/rnd"
  mkdir -p "$HQ_DIR/leases" "$HQ_DIR/tickets" "$HQ_DIR/spot"
  RANDOM=$1
  for ((i = 1; i <= $2; i++)); do
    rm -f "$HQ_DIR"/leases/* "$HQ_DIR"/tickets/* "$HQ_DIR/last-admit"
    rnd 4 6 8 10; C_CAPACITY=$RND
    rnd 1.5 1.5 1 0.75 2.125; C_LOAD_FACTOR=$RND
    rnd 0.1 0.1 3 4.00 5.99 6 6.00 6.01 8.499 8.5 9 40; echo "$RND" > "$loadf"
    rnd 0 1 1 2 2 3 4; n=$RND
    for ((; n > 0; n--)); do rnd_rec "$HQ_DIR/leases/a-0000999000-$n" lease; done
    rnd 1 2 3 4 5 6; n=$RND
    names=()
    for ((; n > 0; n--)); do
      rnd 0 1 29 30 31 100 100 599 600 601 5000; at=$((1000000 - RND))
      rnd a b; f="$RND-000$at-$((RANDOM % 12))"
      rnd "" "" .1 -2; f="$f$RND"
      rnd_rec "$HQ_DIR/tickets/$f" ticket "$at"
      names+=("$f")
    done
    rnd none none 999980 999985 999986 999999 1000000 x; [ "$RND" = none ] || echo "$RND" > "$HQ_DIR/last-admit"
    rnd "${names[@]}"
    HQ_TICKET=$RND
    was_decide 1000000
    # The ticket that goes in is looked at from its own engine.
    if [ -n "$HQ_CAND" ] && [ $((i % 3)) -ne 0 ]; then HQ_TICKET=$HQ_CAND; was_decide 1000000; fi
    decision
    was=$DEC
    HQ_LOAD1=""
    hq_decide 1000000
    decision
    [ "$DEC" = "$was" ] || echo "store $i: [$DEC], by programs [$was]"
    order=$(was_ticket_order 1000000)
    [ "$HQ_ORDER" = "$order$nl" ] || echo "store $i: order [$HQ_ORDER], by programs [$order]"
    hq_settle_left 1000000
    [ "$HQ_LEFT" = "$(was_settle_left 1000000)" ] || echo "store $i: settle $HQ_LEFT"
    hq_rec_read "$HQ_DIR/tickets/$HQ_TICKET"
    HQ_RULE=${R_rule:--}
    HQ_ARRIVED=$R_arrived
    due=0
    if [ "$HQ_CAND" = "$HQ_TICKET" ]; then
      due=1
      went=$((went + 1))
    elif hq_send_due 1000000; then
      due=1
      sent=$((sent + 1))
    fi
    HQ_SEEN=$nl
    HQ_STUCK=$nl
    hq_scan
    HQ_LOAD1=""
    if ! hq_look 1000000 0; then
      quiet=$((quiet + 1))
      [ "$due" = 0 ] || echo "store $i: the look misses $HQ_TICKET"
    fi
  done
  echo "counts $went $sent $quiet"
}
fresh
seed=${CC_TEST_HOSTQ_SEED:-$RANDOM}
echo "  CC_TEST_HOSTQ_SEED=$seed"
got=$( rnd_stores "$seed" 300 2>&1 )
read -r _ went sent quiet <<< "$(printf '%s\n' "$got" | tail -n 1)"
same "decide: 300 random stores are judged as with sort and awk, and no look misses a turn (seed $seed)" "$(printf '%s\n' "$got" | sed '$d')" ""
[[ "${went:-0}" -ge 30 && "${sent:-0}" -ge 5 && "${quiet:-0}" -ge 30 ]] && ok "decide: those stores hold runs that go in, are sent and wait on" || bad "decide: those stores hold runs that go in, are sent and wait on" "$got"

# --- the runner hooks ----------------------------------------------------------------

fresh
printf 'HOSTQ_CAPACITY=4\nci-device own/* * e2e device:android:emu1\n' > "$conf"
# A link keeps the name the process table shows; a copied shell binary is
# refused by macOS code signing.
ln -s "$(command -v bash)" "$work/Runner.Worker"
GITHUB_REPOSITORY=own/app GITHUB_WORKFLOW=ci GITHUB_JOB=e2e "$work/Runner.Worker" -c '
  echo $$ > "$1/worker.pid"
  bash "$2/runner-job-started.sh" > "$1/hook.out"
  echo "rc=$?" >> "$1/hook.out"
  cat "$CC_HOSTQ_DIR"/leases/* > "$1/lease.txt"
  bash "$2/runner-job-completed.sh" > /dev/null
  ls "$CC_HOSTQ_DIR/leases" > "$1/after.txt"
  :' _ "$work" "$src"
wp=$(cat "$work/worker.pid")
grep -qx "pid=$wp" "$work/lease.txt" && grep -qx 'kind=ci' "$work/lease.txt" \
  && ok "hook: the lease is owned by Runner.Worker as a CI job" || bad "hook: the lease is owned by Runner.Worker as a CI job" "$(cat "$work/lease.txt" "$work/hook.out")"
grep -qx 'device=device:android:emu1' "$work/lease.txt" && ok "hook: a matching ci-device line claims the device" || bad "hook: a matching ci-device line claims the device"
grep -qx 'rc=0' "$work/hook.out" && [[ ! -s "$work/after.txt" ]] && ok "hook: completed releases the lease" || bad "hook: completed releases the lease"

stub="$work/stubhooks"
mkdir -p "$stub"
cp "$src/runner-job-started.sh" "$src/runner-job-completed.sh" "$stub/"
printf '#!/usr/bin/env bash\nexit 7\n' > "$stub/hostq.sh"
out=$(bash "$stub/runner-job-started.sh" 2>&1)
rc=$?
[[ "$rc" == 0 && "$out" == *"큐 엔진이 실패했다"* ]] && ok "hook: an engine failure never fails the job" || bad "hook: an engine failure never fails the job" "rc=$rc $out"
bash "$stub/runner-job-completed.sh" > /dev/null 2>&1
rc=$?
[[ "$rc" == 0 ]] && ok "hook: completed exits 0 on an engine failure" || bad "hook: completed exits 0 on an engine failure" "rc=$rc"

# --- the installer -------------------------------------------------------------------

sourced=$(grep -oE '\. "\$HQ_SELF_DIR/[A-Za-z0-9._-]+"' "$engine" | sed -E 's/.*\/([^"]+)"/\1/')
arr=$(grep -E '^files=\(' "$src/install-runner-hooks.sh")
miss=""
for f in $sourced runner-job-started.sh runner-job-completed.sh hostq.sh; do
  [[ "$arr" == *" $f"* || "$arr" == *"($f"* ]] || miss="$miss $f"
done
[[ -n "$sourced" && -z "$miss" ]] && ok "install: the copy list holds every file the hooks run or source" || bad "install: the copy list holds every file the hooks run or source" "missing:$miss"

ih="$work/ihome"
bin="$work/stubbin"
mkdir -p "$ih/actions-runner" "$ih/actions-runner-2" "$ih/actions-runner-x" "$bin"
printf '\xef\xbb\xbf{\n  "agentName": "agent1",\n  "gitHubUrl": "https://github.com/own/repo"\n}\n' > "$ih/actions-runner/.runner"
printf 'LANG=C\n' > "$ih/actions-runner/.env"
printf '{\n  "agentName": "agent2",\n  "gitHubUrl": "https://github.com/own"\n}\n' > "$ih/actions-runner-2/.runner"
printf '/Users/x/Library/LaunchAgents/actions.runner.own.agent2.plist\n' > "$ih/actions-runner-2/.service"
cat > "$bin/launchctl" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$work/launchctl.log"
if [ "\$1" = print ]; then grep -qx "\${2##*/}" "$work/loaded" 2>/dev/null; exit; fi
if [ "\$1" = kickstart ] && [ -e "$work/kickfail" ]; then exit 1; fi
exit 0
EOF
cat > "$bin/ps" <<EOF
#!/usr/bin/env bash
cat "$work/busy" 2>/dev/null
exit 0
EOF
chmod +x "$bin/launchctl" "$bin/ps"
echo "actions.runner.own-repo.agent1" > "$work/loaded"
idata="$work/idata"
inst() { HOME="$ih" XDG_DATA_HOME="$idata" PATH="$bin:$PATH" HOSTQ_TEST_INSTALL_POLL=1 HOSTQ_TEST_INSTALL_MAX=2 bash "$src/install-runner-hooks.sh" "$@"; }

out=$(inst --dry-run 2>&1)
[[ $? == 0 && ! -e "$idata" && "$(cat "$ih/actions-runner/.env")" == "LANG=C" && "$out" == *"(dry-run)"* ]] \
  && ok "install: --dry-run changes nothing" || bad "install: --dry-run changes nothing" "$out"
: > "$work/launchctl.log"
out=$(inst 2>&1)
rc=$?
d="$idata/cc-cmds/host-queue"
good=1
for f in hostq.sh classify.sh runner-job-started.sh runner-job-completed.sh; do
  [[ -x "$d/$f" ]] || good=0
  grep -qx "$(shasum -a 256 "$src/$f" | awk '{print $1}') $f" "$d/installed-from" || good=0
done
[[ "$rc" == 0 && "$good" == 1 ]] && ok "install: the files are copied with their sha256" || bad "install: the files are copied with their sha256" "rc=$rc $out"
grep -qx "ACTIONS_RUNNER_HOOK_JOB_STARTED=$d/runner-job-started.sh" "$ih/actions-runner/.env" \
  && grep -qx "ACTIONS_RUNNER_HOOK_JOB_COMPLETED=$d/runner-job-completed.sh" "$ih/actions-runner/.env" \
  && grep -qx 'LANG=C' "$ih/actions-runner/.env" && ls "$ih/actions-runner"/.env.bak-* > /dev/null 2>&1 \
  && ok "install: .env gets the hook lines, the old file is kept" || bad "install: .env gets the hook lines, the old file is kept" "$(cat "$ih/actions-runner/.env")"
[[ ! -e "$ih/actions-runner-x/.env" ]] && ok "install: a directory without .runner is left alone" || bad "install: a directory without .runner is left alone"
grep -q 'kickstart -k gui/[0-9]*/actions.runner.own-repo.agent1' "$work/launchctl.log" \
  && ! grep -q 'kickstart.*agent2' "$work/launchctl.log" \
  && grep -q 'print gui/[0-9]*/actions.runner.own.agent2' "$work/launchctl.log" \
  && ok "install: only a loaded runner is restarted, its label read from .service or .runner" || bad "install: only a loaded runner is restarted, its label read from .service or .runner" "$(cat "$work/launchctl.log")"
: > "$work/launchctl.log"
inst > /dev/null 2>&1
! grep -q kickstart "$work/launchctl.log" && ok "install: a second run changes and restarts nothing" || bad "install: a second run changes and restarts nothing"
st=$(XDG_DATA_HOME="$idata" bash "$engine" status)
[[ "$st" != *"낡음"* ]] && ok "install: a fresh copy is not reported stale" || bad "install: a fresh copy is not reported stale" "$st"

echo "$ih/actions-runner/bin.2.300.0/Runner.Worker spawnclient 1 2" > "$work/busy"
out=$(inst --uninstall 2>&1)
rc=$?
[[ "$rc" == 1 && "$out" == *"actions.runner.own-repo.agent1 는 아직 잡을 도는 중"* ]] \
  && ok "install: a runner busy past the limit is named and exits 1" || bad "install: a runner busy past the limit is named and exits 1" "rc=$rc $out"
[[ "$(cat "$ih/actions-runner/.env")" == "LANG=C" && -x "$d/runner-job-started.sh" ]] \
  && ok "install: the copy stays while a runner waits for its restart" || bad "install: the copy stays while a runner waits for its restart"
rm -f "$work/busy"

# The .env already reads as wanted; only the restart is left to do.
touch "$work/kickfail"
: > "$work/launchctl.log"
out=$(inst --uninstall 2>&1)
rc=$?
[[ "$rc" == 1 && -x "$d/runner-job-started.sh" ]] && grep -q 'kickstart.*agent1' "$work/launchctl.log" \
  && ok "install: a failed restart exits 1 and keeps the copy" || bad "install: a failed restart exits 1 and keeps the copy" "rc=$rc $out"
rm -f "$work/kickfail"
: > "$work/launchctl.log"
out=$(inst --uninstall 2>&1)
rc=$?
[[ "$rc" == 0 && "$(cat "$ih/actions-runner/.env")" == "LANG=C" && ! -e "$d" ]] && grep -q 'kickstart.*agent1' "$work/launchctl.log" \
  && ok "install: --uninstall run again restarts the runner, then removes the copy" || bad "install: --uninstall run again restarts the runner, then removes the copy" "rc=$rc $out"

echo "$ih/actions-runner/bin.2.300.0/Runner.Worker spawnclient 1 2" > "$work/busy"
inst > /dev/null 2>&1
rc=$?
rm -f "$work/busy"
: > "$work/launchctl.log"
inst > /dev/null 2>&1
rc2=$?
n=$(grep -c 'kickstart.*agent1' "$work/launchctl.log")
inst > /dev/null 2>&1
n2=$(grep -c 'kickstart.*agent1' "$work/launchctl.log")
[[ "$rc $rc2 $n $n2" == "1 0 1 1" ]] && ok "install: run again after the limit, it restarts the runner once" || bad "install: run again after the limit, it restarts the runner once" "rc=$rc rc2=$rc2 n=$n n2=$n2"

# agent2 is not loaded in launchd but was started by hand.
echo "$ih/actions-runner-2/bin/Runner.Listener run" > "$work/busy"
out=$(inst --uninstall 2>&1)
rc=$?
[[ "$rc" == 1 && "$out" == *"actions.runner.own.agent2 는 launchd 밖에서 도는 중"* && -x "$d/runner-job-started.sh" ]] \
  && ok "install: a runner up outside launchd exits 1 and keeps the copy" || bad "install: a runner up outside launchd exits 1 and keeps the copy" "rc=$rc $out"
rm -f "$work/busy"
out=$(inst --uninstall 2>&1)
rc=$?
[[ "$rc" == 0 && ! -e "$d" ]] && ok "install: run again once that runner is down, the copy is removed" || bad "install: run again once that runner is down, the copy is removed" "rc=$rc $out"

# --- the session hook ------------------------------------------------------------------
# Each case feeds hooks/hostq-pretool.sh one Bash tool payload and checks its
# exit code and output. The commands are data, never run. Unless a case names
# another, the payload's cwd is a directory with a `.git` of its own, so no
# `.cc-hostq` of this repository is read.

hook_sh="$repo_root/plugins/cc-cmds/hooks/hostq-pretool.sh"
hroot="$repo_root/plugins/cc-cmds"
hrepo="$work/hrepo"
mkdir -p "$hrepo/.git"
hq_w="bash \"$hroot/hostq/hostq.sh\" run --"
# hq_f <name...>: the wrapper that tells the queue of the variables in front.
hq_f() {
  local n s=""
  for n in "$@"; do s="$s --front $n"; done
  printf 'bash "%s/hostq/hostq.sh" run%s --' "$hroot" "$s"
}
hkstore="$work/hkq"

# payload <command> [<run_in_background>|-] [<timeout>|-] [<agent id>] [<cwd>]:
# one hook input; `-` leaves that key out of tool_input.
payload() {
  jq -nc --arg c "$1" --arg bg "${2:--}" --arg t "${3:--}" --arg a "${4:-}" --arg d "${5:-$hrepo}" '
    {tool_name: "Bash", cwd: $d,
     tool_input: ({command: $c}
       + (if $bg == "-" then {} else {run_in_background: ($bg == "true")} end)
       + (if $t == "-" then {} else {timeout: ($t | tonumber)} end))}
    + (if $a == "" then {} else {agent_id: $a} end)'
}

# run_case <name> <want: deny|empty> <fixed string the deny reason holds, or ""> <payload> [<run id>]
run_case() {
  local name=$1 want=$2 pat=$3 in=$4 run_id=${5:-} rc=0 out dec reason
  printf '%s' "$in" > "$work/hk-in.json"
  CC_HOSTQ_DIR="$hkstore" CLAUDE_PLUGIN_ROOT="$hroot" CC_PIPELINE_RUN_ID="$run_id" \
    bash "$hook_sh" < "$work/hk-in.json" > "$work/hk-out" 2> "$work/hk-err" || rc=$?
  out=$(cat "$work/hk-out")
  if [[ "$rc" != 0 ]]; then bad "hook: $name" "exit $rc"; return; fi
  if [[ "$want" == empty ]]; then
    if [[ -z "$out" ]]; then ok "hook: $name"; else bad "hook: $name" "want empty output, got: $out"; fi
    return
  fi
  dec=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)
  reason=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)
  if [[ "$dec" == deny && "$reason" == *"$pat"* ]]; then ok "hook: $name"; else bad "hook: $name" "got: $out"; fi
}
hklog() { cat "$hkstore/hook.log" 2>/dev/null; }

mkdir -p "$hkstore"
run_case "감싸지 않은 make test 는 고친 명령과 함께 거부한다" deny \
  "cd sub && FOO=1 $(hq_f FOO) make test > log 2>&1" "$(payload 'cd sub && FOO=1 make test > log 2>&1' true 7200000)"
run_case "거부 이유가 백그라운드와 timeout 7200000 을 함께 안내한다" deny \
  '`run_in_background` 를 참으로, `timeout` 을 7200000 으로' "$(payload 'make test' true 7200000)"
run_case "두 큐 대상 조각은 그 자리에서 각각 감싼다" deny \
  "$hq_w npm test; echo ok | $hq_w go test ./..." "$(payload 'npm test; echo ok | go test ./...' true 7200000)"
run_case "bash -c 안에서 찾은 조각은 bash -c 원문 전체를 감싼다" deny \
  "$hq_w bash -c \"make test\"" "$(payload 'bash -c "make test"' true 7200000)"
# fix_case <name> <command> <want>: the deny reason gives exactly <want>, which
# bash can parse and the hook lets through when it is called again.
fix_case() {
  local name=$1 want=$3
  run_case "$name" deny "다시 부르십시오: $want — " "$(payload "$2" true 7200000)"
  if bash -n -c "$want" 2> "$work/hk-err"; then ok "hook: $name — 구문이 맞다"; else bad "hook: $name — 구문이 맞다" "$(cat "$work/hk-err")"; fi
  run_case "$name — 다시 부르면 들인다" empty "" "$(payload "$want" true 7200000)"
}
fix_case "앞 조각에 같은 글자가 있어도 큐 대상 조각만 감싼다" 'cmake .. && make' "cmake .. && $hq_w make"
fix_case "주석과 here-doc 본문의 같은 글자는 바꾸지 않는다" \
  $'# make test\ncat <<E > f\nmake test\nE\nmake test' $'# make test\ncat <<E > f\nmake test\nE\n'"$hq_w make test"
fix_case "한글이 앞에 있어도 조각의 자리가 맞다" "echo '빌드 make' && make test" "echo '빌드 make' && $hq_w make test"
fix_case "따옴표 값의 대입은 bash 앞에 남는다" \
  'NODE_OPTIONS="--max-old-space-size=4096 --x" npm test' "NODE_OPTIONS=\"--max-old-space-size=4096 --x\" $(hq_f NODE_OPTIONS) npm test"
fix_case "변수·치환·백슬래시 값의 대입은 bash 앞에 남는다" \
  'A=$HOME B=$(echo a b) C=`echo c d` D=a\ b make test' "A=\$HOME B=\$(echo a b) C=\`echo c d\` D=a\\ b $(hq_f A B C D) make test"
fix_case "반복문의 do 는 bash 앞에 남는다" \
  'for i in 1 2 3; do make test; done' "for i in 1 2 3; do $hq_w make test; done"
fix_case "조건문의 키워드는 bash 앞에 남는다" \
  'if ! make test; then make build; else { npm test; }; fi' "if ! $hq_w make test; then $hq_w make build; else { $hq_w npm test; }; fi"
fix_case "time 과 그 뒤의 대입은 bash 앞에 남는다" 'time -p FOO=1 make test' "time -p FOO=1 $(hq_f FOO) make test"
fix_case "command 와 exec 는 bash 앞에 남는다" \
  'command make test && exec -a x make build' "command $hq_w make test && exec -a x $hq_w make build"
fix_case "앞말에 붙은 리다이렉션은 띄어서 감싼다" \
  'FOO=1>log make test; B=a\ >log make test; if>log make build; then exec>log npm test; fi' \
  "FOO=1 $(hq_f FOO) >log make test; B=a\\  $(hq_f B) >log make test; if $hq_w >log make build; then exec $hq_w >log npm test; fi"
fix_case "괄호로 묶은 조각도 괄호 안에서 감싼다" '(cd web && npm test)' "(cd web && $hq_w npm test)"
fix_case "기기 로그를 켠 채 같은 기기를 조작하면 조작만 감싼다" \
  'adb -s emu1 logcat > d.log & adb -s emu1 shell am start x; kill %1' \
  "adb -s emu1 logcat > d.log & $hq_w adb -s emu1 shell am start x; kill %1"
fix_case "env 와 timeout 은 큐 안에서 돈다" 'FOO=1 env BAR=2 timeout 60 make test' "FOO=1 $(hq_f FOO) env BAR=2 timeout 60 make test"
fix_case "큐 자신의 변수는 이름을 붙이지 않는다" 'CC_HOSTQ_DIR=/x HOSTQ_Y=1 FOO=1 make test' "CC_HOSTQ_DIR=/x HOSTQ_Y=1 FOO=1 $(hq_f FOO) make test"
fix_case "감싼 호출 앞의 변수도 run 뒤에 이름을 붙인다" "FOO=1 $hq_w make test" "FOO=1 $(hq_f FOO) make test"
fix_case "빠진 이름만 붙인다" "A=1 B=2 $(hq_f A) make test" "A=1 B=2 $(hq_f B A) make test"
fix_case "감싼 호출 앞의 env 도 같다" "env FOO=1 $hq_w npm test" "env FOO=1 $(hq_f FOO) npm test"
fix_case "감싼 호출과 감싸지 않은 명령을 한 번에 고친다" \
  "FOO=1 $hq_w npm test && BAR=1 make test; A=1 $hq_w make build" "FOO=1 $(hq_f FOO) npm test && BAR=1 $(hq_f BAR) make test; A=1 $(hq_f A) make build"
run_case "하위 에이전트의 감싸지 않은 명령에도 이름을 붙인다" deny "FOO=1 $(hq_f FOO) make test — " "$(payload 'FOO=1 make test' - - agent-1)"
run_case "하위 에이전트의 감싼 호출에도 이름을 붙인다" deny "FOO=1 $(hq_f FOO) make test — " "$(payload "FOO=1 $hq_w make test" - - agent-1)"
run_case "감싼 호출 앞에 큐 자신의 변수만 있으면 들인다" empty "" "$(payload "CC_HOSTQ_DIR=/x HOSTQ_Y=1 $hq_w make test" true 7200000)"
run_case "없는 경로의 엔진을 부르는 호출은 들인다" empty "" "$(payload "FOO=1 bash /p/hostq/hostq.sh run -- make test" true 7200000)"
# Copies of the engine at other paths, and one of an engine without `--front`.
mkdir -p "$work/eng/hostq" "$work/oldeng/hostq" "$hrepo/hostq" "$hrepo/nested/hostq"
for d in "$work/eng" "$hrepo" "$hrepo/nested"; do cp "$src/hostq.sh" "$d/hostq/hostq.sh"; done
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/oldeng/hostq/hostq.sh"
fix_case "다른 절대 경로의 새 엔진에도 이름을 붙인다" \
  "FOO=1 bash \"$work/eng/hostq/hostq.sh\" run -- make test" "FOO=1 bash \"$work/eng/hostq/hostq.sh\" run --front FOO -- make test"
fix_case "상대 경로의 새 엔진도 같다" "FOO=1 bash hostq/hostq.sh run -- make test" "FOO=1 bash hostq/hostq.sh run --front FOO -- make test"
rm -rf "$hrepo/hostq"
fix_case "앞의 cd 로 옮긴 디렉터리에서 상대 경로를 찾는다" \
  "cd nested && FOO=1 bash hostq/hostq.sh run -- make test" "cd nested && FOO=1 bash hostq/hostq.sh run --front FOO -- make test"
HOME="$work" fix_case "홈으로 시작하는 경로도 찾는다" \
  "FOO=1 bash ~/eng/hostq/hostq.sh run -- make test" "FOO=1 bash ~/eng/hostq/hostq.sh run --front FOO -- make test"
run_case "하위 에이전트가 부른 다른 경로의 엔진도 같다" deny "run --front FOO -- make test — " \
  "$(payload "FOO=1 bash \"$work/eng/hostq/hostq.sh\" run -- make test" - - agent-1)"
run_case "이름을 모르는 옛 엔진은 들인다" empty "" "$(payload "FOO=1 bash \"$work/oldeng/hostq/hostq.sh\" run -- make test" true 7200000)"
run_case "셸 변수가 든 경로의 엔진은 들인다" empty "" "$(payload "FOO=1 bash \"\$E/hostq/hostq.sh\" run -- make test" true 7200000)"
cp -R "$hrepo/nested/hostq" "$hrepo/hostq"
run_case "디렉터리를 알 수 없는 상대 경로의 엔진은 들인다" empty "" "$(payload "cd nested || FOO=1 bash hostq/hostq.sh run -- make test" true 7200000)"
run_case "env -C 로 옮긴 상대 경로의 엔진은 들인다" empty "" "$(payload "env -C nested FOO=1 bash hostq/hostq.sh run -- make test" true 7200000)"
rm -rf "$hrepo/hostq" "$hrepo/nested/hostq"
gx="bash /p/orchestrator/gate.sh exec --manifest m --"
run_case "큐 대상 게이트 exec 앞의 변수는 -- 뒤로 옮기라고 거부한다" deny '`env FOO=<값> <명령>`' "$(payload "FOO=1 $gx make test" true 7200000)"
run_case "그 앞의 env 도 같다" deny '`env FOO=<값> <명령>`' "$(payload "env FOO=1 $gx make test" true 7200000)"
run_case "하위 에이전트의 게이트 exec 도 같다" deny '`env FOO=<값> <명령>`' "$(payload "FOO=1 $gx make test" - - agent-1)"
run_case "게이트와 큐의 변수는 그 앞에 둘 수 있다" empty "" "$(payload "CC_PIPELINE_A=1 CC_CMDS_B=1 CC_HOSTQ_DIR=/x HOSTQ_Y=1 $gx make test" true 7200000)"
run_case "큐 대상이 아닌 게이트 exec 는 보지 않는다" empty "" "$(payload "FOO=1 $gx git status" false 120000)"
ga="bash /p/orchestrator/gate.sh act --manifest m --kind"
# lacks <name> <text...>: the output of the last case holds none of the texts.
lacks() {
  local name=$1 t hit=""
  shift
  for t in "$@"; do [[ "$(cat "$work/hk-out")" != *"$t"* ]] || hit="$hit [$t]"; done
  if [[ -z "$hit" ]]; then ok "hook: $name"; else bad "hook: $name" "found$hit in $(cat "$work/hk-out")"; fi
}
run_case "큐 대상 게이트 act 앞의 변수도 -- 뒤로 옮기라고 거부한다" deny '`env FOO=<값> BAR=<값> <명령>`' \
  "$(payload "FOO=zz9 BAR=zz9 $ga cut -- make test" false 120000)"
lacks "그 안내에는 값도 백그라운드 요구도 짧은 기록도 없다" zz9 run_in_background 7200000 "짧게 끝난 기록"
run_case "게이트 exec 앞의 변수가 여럿이면 모두 적는다" deny '`env FOO=<값> BAR=<값> <명령>`' "$(payload "FOO=zz9 BAR=zz9 $gx make test" true 7200000)"
lacks "그 안내에는 값이 없다" zz9 export
for g in "$gx" "$ga cut --"; do
  v=${g#*gate.sh }
  v=${v%% *}
  for a in "" agent-1; do
    [[ -z "$a" ]] && t='`timeout` 을 7200000 으로' || t='`timeout` 을 600000 으로'
    run_case "게이트 $v 앞에 비밀로 보이는 이름이 있으면 큐를 직접 부르라고 한다${a:+(하위 에이전트)}" deny \
      "\`API_TOKEN=<값> $(hq_f API_TOKEN) <명령>\`" "$(payload "API_TOKEN=hunter2 $g make test" - - "$a")"
    lacks "그 안내에는 값도 export 도 없다($v${a:+, 하위 에이전트})" hunter2 export '`env '
    run_case "게이트 $v 앞에 비밀과 다른 이름이 섞이면 모두 --front 로 적는다${a:+(하위 에이전트)}" deny \
      "\`FOO=<값> db_password=<값> $(hq_f FOO db_password) <명령>\`" "$(payload "FOO=zz9 db_password=hunter2 $g make test" - - "$a")"
    lacks "섞인 안내에도 값과 export 가 없다($v${a:+, 하위 에이전트})" hunter2 zz9 export '`env '
    run_case "그 안내는 직접 부를 때의 timeout 을 적는다($v${a:+, 하위 에이전트})" deny "$t" "$(payload "FOO=zz9 db_password=hunter2 $g make test" - - "$a")"
  done
done
run_case "안내한 직접 큐 호출은 들인다" empty "" "$(payload "FOO=1 db_password=hunter2 $(hq_f FOO db_password) make test" true 7200000)"
run_case "고칠 조각이 함께 있으면 게이트 호출을 먼저 고치라고 한다" deny '게이트 호출을 먼저 고쳐' \
  "$(payload "API_TOKEN=hunter2 $gx make test; BAR=zz9 $hq_w npm test; make build" true 7200000)"
lacks "그 안내에는 고친 명령도 값도 없다" hunter2 zz9 "다음 명령으로"
run_case "큐 대상이 아닌 게이트 act 는 보지 않는다" empty "" "$(payload "FOO=1 $ga cut -- git status" false 120000)"
run_case "clause-exec 게이트 act 는 보지 않는다" empty "" "$(payload "FOO=1 $ga clause-exec --clause c1 -- make test" false 120000)"
run_case "앞에 변수가 없는 게이트 act 는 전면 호출도 들인다" empty "" "$(payload "$ga cut -- make test" false 120000)"
run_case "앞선 export 는 보지 못한다" empty "" "$(payload "export FOO=1; $gx make test" true 7200000)"
same "hook: 비밀로 보는 이름의 목록이 spot.sh 와 같다" "$(grep -F '*TOKEN*|' "$hook_sh")" "$(grep -F '*TOKEN*|' "$src/spot.sh")"
[[ "$(grep -cF '*TOKEN*|' "$hook_sh")" == 1 ]] && ok "hook: 그 목록은 한 줄이다" || bad "hook: 그 목록은 한 줄이다"
run_case "하위 에이전트의 감싸지 않은 호출은 timeout 600000 을 안내한다" deny \
  '`timeout` 을 600000 으로' "$(payload 'make test' - - agent-1)"
if [[ "$(cat "$work/hk-out")" != *run_in_background* ]]; then ok "hook: 하위 에이전트의 거부 이유에는 백그라운드 요구가 없다"; else bad "hook: 하위 에이전트의 거부 이유에는 백그라운드 요구가 없다" "$(cat "$work/hk-out")"; fi
run_case "감싼 백그라운드 호출은 들인다" empty "" "$(payload "$hq_w make test" true 7200000)"
run_case "감싼 전면 호출은 두 값을 함께 안내하며 거부한다" deny \
  '`run_in_background` 를 참으로, `timeout` 을 7200000 으로' "$(payload "$hq_w make test" false 600000)"
run_case "감싼 백그라운드 호출도 timeout 이 7200000 이 아니면 거부한다" deny \
  '7200000' "$(payload "$hq_w make test" true 600000)"
run_case "하위 에이전트의 감싼 전면 호출은 들인다" empty "" "$(payload "$hq_w make test" false 600000 agent-1)"
run_case "큐 대상 argv 의 게이트 exec 는 감싼 조각이다" deny \
  '7200000' "$(payload "bash /p/orchestrator/gate.sh exec --manifest m -- make test" false 120000)"
run_case "큐 대상 argv 의 백그라운드 게이트 exec 는 들인다" empty "" \
  "$(payload "bash /p/orchestrator/gate.sh exec --manifest m -- make test" true 7200000)"
run_case "감싸지 않은 npm ci 는 고친 명령과 함께 거부한다" deny "$hq_w npm ci" "$(payload 'npm ci' true 7200000)"
run_case "감싸지 않은 npm run dev 는 고친 명령과 함께 거부한다" deny "$hq_w npm run dev" "$(payload 'npm run dev' true 7200000)"
run_case "감싼 npm run dev 의 백그라운드 호출은 들인다" empty "" "$(payload "$hq_w npm run dev" true 7200000)"
run_case "감싼 npm run dev 의 전면 호출은 거부한다" deny '7200000' "$(payload "$hq_w npm run dev" false 600000)"
run_case "큐 대상이 아닌 명령에는 아무것도 내지 않는다" empty "" "$(payload 'ls -la && git status' false 120000)"
for line in "make check-push-verify" "bash scripts/test-gate.sh --sections 5 --estimate"; do
  run_case "이 레포의 $line 는 감싸지 않아도 들인다" empty "" "$(payload "$line" false 120000 "" "$repo_root")"
done
line="bash scripts/test-gate.sh --sections 5"
run_case "이 레포의 test-gate 섹션 실행은 감싸지 않으면 거부한다" deny "$hq_w $line" \
  "$(payload "$line" true 7200000 "" "$repo_root")"
run_case "무인 스테이지에서는 비켜선다" empty "" "$(payload 'make test' false 120000)" run-1
: > "$hkstore/hook.log"
run_case "키가 없으면 그 키의 검사만 건너뛴다" empty "" "$(payload "$hq_w make test")"
[[ "$(hklog)" == *"run_in_background 키 없음"* && "$(hklog)" == *"timeout 키 없음"* ]] \
  && ok "hook: 없는 키마다 hook.log 에 한 줄을 남긴다" || bad "hook: 없는 키마다 hook.log 에 한 줄을 남긴다" "$(hklog)"
run_case "timeout 키만 있어도 그 값은 검사한다" deny '7200000' "$(payload "$hq_w make test" - 600000)"
: > "$hkstore/hook.log"
run_case "나눌 수 없는 명령은 들인다" empty "" "$(payload 'make test "x' false 120000)"
[[ "$(hklog)" == *"나눌 수 없는 명령"* ]] && ok "hook: 나눌 수 없는 명령은 hook.log 에 남는다" || bad "hook: 나눌 수 없는 명령은 hook.log 에 남는다" "$(hklog)"
# Short runs. `make test` and `npm test` are short in both directories, `go test`
# in the nested one alone, and `cargo test` nowhere.
mkdir -p "$hrepo/nested/.git"
for d in "$hrepo" "$hrepo/nested"; do
  for k in make%20test npm%20test; do CC_HOSTQ_DIR="$hkstore" dur exact "$d|$k" 3; done
done
CC_HOSTQ_DIR="$hkstore" dur exact "$hrepo/nested|go%20test%20./..." 3
CC_HOSTQ_DIR="$hkstore" dur exact 'r|given' 3
hq_o="bash \"$hroot/hostq/hostq.sh\" run"
fgsay="짧게 끝난 기록이 있는 명령이라 포그라운드로 불러도 됩니다."
short_pass() { run_case "$1" empty "" "$(payload "$2" false 600000)"; }
short_deny() { run_case "$1" deny '7200000' "$(payload "$2" false 600000)"; }
short_pass "감싼 짧은 명령은 전면 호출도 들인다" "$hq_w make test"
short_pass "감싼 조각이 모두 짧으면 들인다" "FOO=1 $(hq_f FOO) make test > log 2>&1; $hq_w npm test | tail"
short_deny "하나라도 짧지 않으면 거부한다" "$hq_w make test && $hq_w cargo test"
short_deny "기록이 없는 명령은 거부한다" "$hq_w cargo test"
short_pass "감싼 호출의 선택도 엔진에 넘긴다" "$hq_o --key 'r|given' -- cargo test"
short_deny "선택이 짧지 않다고 정하면 거부한다" "$hq_o --weight 4 -- make test"
short_deny "게이트 exec 는 기록이 짧아도 거부한다" "bash /p/orchestrator/gate.sh exec --manifest m -- make test"
short_deny "기록은 도는 디렉터리의 것이어야 한다" "$hq_w go test ./..."
short_pass "앞의 cd 를 따라간다" "cd nested && $hq_w go test ./..."
short_pass "세미콜론과 줄바꿈으로 이은 cd 도 따라간다" $'cd nested;\n'"ls"$'\n'"$hq_w go test ./..."
short_pass "절대 경로의 cd 도 따라간다" "cd '$hrepo/nested' && $hq_w go test ./..."
short_pass "&& 로만 이어진 뒤쪽 cd 는 따라간다" "ls && cd nested && $hq_w go test ./..."
short_deny "&& 뒤의 cd 는 건너뛰었을 수 있다" "ls && cd nested; $hq_w make test"
short_deny "|| 로 이은 cd 는 알 수 없다" "cd nested || $hq_w make test"
short_deny "& 로 이은 cd 는 알 수 없다" "cd nested & $hq_w make test"
short_deny "파이프의 cd 는 알 수 없다" "cd nested | $hq_w make test"
short_deny "괄호 안의 cd 는 알 수 없다" "(cd nested && $hq_w make test)"
short_deny "조건문 안의 cd 는 알 수 없다" "if true; then ls; cd nested; $hq_w make test; fi"
short_deny "없는 경로의 cd 는 알 수 없다" "cd none; $hq_w make test"
short_deny "cd - 는 알 수 없다" "cd - && $hq_w make test"
short_deny "선택이 붙은 cd 는 알 수 없다" "cd -P nested && $hq_w make test"
short_deny "대입이 붙은 cd 는 알 수 없다" "A=1 cd nested && $hq_w make test"
short_deny "pushd 는 알 수 없다" "pushd nested && $hq_w make test"
short_deny "env -C 로 옮긴 실행은 알 수 없다" "env -C nested $hq_w make test"
run_case "감싸지 않은 짧은 명령은 포그라운드로 불러도 된다고 안내한다" deny \
  "다시 부르십시오: cd nested && FOO=1 $(hq_f FOO) go test ./... — $fgsay" "$(payload 'cd nested && FOO=1 go test ./...' false 600000)"
[[ "$(cat "$work/hk-out")" != *run_in_background* ]] && ok "hook: 그 안내에는 백그라운드 요구가 없다" || bad "hook: 그 안내에는 백그라운드 요구가 없다" "$(cat "$work/hk-out")"
run_case "감싼 조각이 짧지 않으면 백그라운드를 안내한다" deny '`timeout` 을 7200000 으로' "$(payload "make test; $hq_w cargo test" false 600000)"
run_case "하위 에이전트의 안내는 짧은 명령에도 그대로다" deny '`timeout` 을 600000 으로' "$(payload 'make test' - - agent-1)"
[[ ! -e "$hkstore/bypass.log" ]] && ok "hook: 훅은 bypass.log 에 쓰지 않는다" || bad "hook: 훅은 bypass.log 에 쓰지 않는다"
head -c 1048577 /dev/zero | tr '\0' 'x' > "$hkstore/hook.log"
run_case "1 MiB 를 넘은 hook.log 는 돌린 뒤 덧붙인다" empty "" "$(payload "$hq_w make test")"
[[ -f "$hkstore/hook.log.1" && "$(wc -c < "$hkstore/hook.log" | tr -d ' ')" -lt 1000 ]] \
  && ok "hook: hook.log.1 로 이름을 바꾸고 새 파일에 쓴다" || bad "hook: hook.log.1 로 이름을 바꾸고 새 파일에 쓴다"
rm -rf "$hkstore"
run_case "저장소가 없으면 hook.log 를 만들지 않는다" empty "" "$(payload "$hq_w make test")"
[[ ! -e "$hkstore" ]] && ok "hook: 저장소 디렉터리를 만들지 않는다" || bad "hook: 저장소 디렉터리를 만들지 않는다"

echo "test-host-queue: $passed passed, $failures failed"
[[ "$failures" == 0 ]]
