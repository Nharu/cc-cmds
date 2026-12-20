#!/usr/bin/env bash
# Installs the host queue's runner hooks for every GitHub Actions self-hosted
# runner of this host.
#
#   install-runner-hooks.sh [--dry-run] [--uninstall]
#
# Copies the engine and the hooks to ${XDG_DATA_HOME:-$HOME/.local/share}/
# cc-cmds/host-queue/ (the runner must not point into the plugin cache, which
# moves on every plugin update) with an `installed-from` file of their sha256,
# which `hostq.sh status` compares to report a stale copy. Then, for each
# $HOME/actions-runner* directory holding a `.runner` file, sets
# ACTIONS_RUNNER_HOOK_JOB_STARTED and ACTIONS_RUNNER_HOOK_JOB_COMPLETED in its
# `.env` (the previous file kept as `.env.bak-<epoch>`) and restarts the runner
# service so it reads them. A runner whose service is not loaded is left alone,
# but when it is up all the same, started by hand, it is named and the script
# exits 1; a runner running a job is restarted once the job ends, checked every
# 30 seconds for up to an hour, after which the runners still busy are named and
# the script exits 1. A runner whose `.env` changed keeps an empty
# `.env.hostq-restart` file beside it until it has been restarted or seen down,
# so a run that ended early is finished by running the script again.
#
# --dry-run prints what would change and changes nothing. --uninstall removes
# the two lines, restarts the runners the same way, and removes the copy. The
# copy stays, and the script exits 1, while any runner could not be edited or
# restarted: a job of a runner still holding the old settings fails when the
# hook file is missing.
#
# HOSTQ_TEST_INSTALL_POLL and HOSTQ_TEST_INSTALL_MAX stand in for the 30-second
# check and the one-hour limit; only the test suite sets them.

set -u

src=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
dest="${XDG_DATA_HOME:-$HOME/.local/share}/cc-cmds/host-queue"
# Every file the hooks run or source. hostq.sh sources classify.sh.
files=(hostq.sh classify.sh runner-job-started.sh runner-job-completed.sh)
mark=.env.hostq-restart
dry=0
uninstall=0
poll=${HOSTQ_TEST_INSTALL_POLL:-30}
limit=${HOSTQ_TEST_INSTALL_MAX:-3600}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1 ;;
    --uninstall) uninstall=1 ;;
    *) echo "사용법: install-runner-hooks.sh [--dry-run] [--uninstall]" >&2; exit 2 ;;
  esac
  shift
done

say() {
  if [ "$dry" = 1 ]; then printf '(dry-run) %s\n' "$1"; else printf '%s\n' "$1"; fi
}

sha_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

# The launchd label of runner directory $1.
runner_label() {
  local dir=$1 svc="" url name slug
  if [ -f "$dir/.service" ]; then
    IFS= read -r svc < "$dir/.service" || true
    svc=${svc##*/}
    svc=${svc%.plist}
  fi
  if [ -n "$svc" ]; then
    printf '%s' "$svc"
    return 0
  fi
  url=$(LC_ALL=C tr -d '\r' < "$dir/.runner" | awk -F '"' '/"gitHubUrl"/ { print $4; exit }')
  name=$(LC_ALL=C tr -d '\r' < "$dir/.runner" | awk -F '"' '/"agentName"/ { print $4; exit }')
  slug=${url#*://}
  slug=${slug#*/}
  slug=${slug%/}
  slug=${slug//\//-}
  printf 'actions.runner.%s.%s' "$slug" "$name"
}

# 0 when program $2 of runner directory $1 is running: Runner.Listener while the
# runner is up, Runner.Worker while it runs a job.
runner_runs() {
  ps -A -o command= 2>/dev/null | awk -v d="$1/bin" -v p="$2" '
    index($0, d) == 1 && index($0, p) { found = 1 }
    END { exit !found }'
}

# Rewrites .env of runner directory $1 without the two hook lines, adding them
# back unless uninstalling. 0 when the file changed, 1 when it already read so,
# 2 when it could not be changed. The restart mark is put before the change.
runner_env() {
  local dir=$1 env="$1/.env" tmp want
  want=""
  if [ "$uninstall" = 0 ]; then
    want="ACTIONS_RUNNER_HOOK_JOB_STARTED=$dest/runner-job-started.sh
ACTIONS_RUNNER_HOOK_JOB_COMPLETED=$dest/runner-job-completed.sh"
  fi
  tmp=$(mktemp "$dir/.env.hostq.XXXXXX") || return 2
  if [ -f "$env" ]; then
    grep -v -e '^ACTIONS_RUNNER_HOOK_JOB_STARTED=' -e '^ACTIONS_RUNNER_HOOK_JOB_COMPLETED=' "$env" > "$tmp"
  fi
  [ -z "$want" ] || printf '%s\n' "$want" >> "$tmp"
  if [ -f "$env" ] && cmp -s "$env" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  if [ ! -f "$env" ] && [ ! -s "$tmp" ]; then
    rm -f "$tmp"
    return 1
  fi
  if [ "$dry" = 1 ]; then
    rm -f "$tmp"
    say "${env} 의 훅 줄을 고친다"
    return 0
  fi
  [ ! -f "$env" ] || cp -p "$env" "$env.bak-$(date +%s)"
  if ! touch "$dir/$mark" || ! mv -f "$tmp" "$env"; then
    rm -f "$tmp"
    return 2
  fi
  say "${env} 의 훅 줄을 고쳤다"
  return 0
}

# --- the copy ----------------------------------------------------------------------------

if [ "$uninstall" = 0 ]; then
  for f in "${files[@]}"; do
    if [ ! -f "$src/$f" ]; then
      echo "install-runner-hooks: ${src}/${f} 이 없다" >&2
      exit 2
    fi
  done
  if [ "$dry" = 1 ]; then
    say "${dest} 에 ${files[*]} 를 복사한다"
  else
    mkdir -p "$dest"
    : > "$dest/installed-from.tmp"
    for f in "${files[@]}"; do
      cp "$src/$f" "$dest/.$f.tmp"
      chmod 755 "$dest/.$f.tmp"
      mv -f "$dest/.$f.tmp" "$dest/$f"
      printf '%s %s\n' "$(sha_of "$src/$f")" "$f" >> "$dest/installed-from.tmp"
    done
    mv -f "$dest/installed-from.tmp" "$dest/installed-from"
    say "${dest} 에 ${files[*]} 를 복사했다"
  fi
fi

# --- the runners --------------------------------------------------------------------------

uid=$(id -u)
failed=0
pending=()
for dir in "$HOME"/actions-runner*; do
  [ -d "$dir" ] && [ -f "$dir/.runner" ] || continue
  runner_env "$dir"
  rc=$?
  if [ "$rc" = 2 ]; then
    echo "install-runner-hooks: ${dir}/.env 를 고치지 못했다" >&2
    failed=1
    continue
  fi
  [ "$rc" = 0 ] || [ -e "$dir/$mark" ] || continue
  pending+=("$dir|$(runner_label "$dir")")
done

waited=0
while [ "${#pending[@]}" -gt 0 ]; do
  rest=()
  for item in "${pending[@]}"; do
    dir=${item%%|*}
    label=${item#*|}
    if ! launchctl print "gui/$uid/$label" >/dev/null 2>&1; then
      if runner_runs "$dir" Runner.Listener; then
        echo "install-runner-hooks: ${label} 는 launchd 밖에서 도는 중이라 다시 띄우지 못한다 — 러너를 멈추고 같은 인자로 이 스크립트를 다시 돌린 뒤 러너를 띄운다" >&2
        failed=1
        continue
      fi
      say "${label} 는 로드되어 있지 않아 다시 띄우지 않는다"
      [ "$dry" = 1 ] || rm -f "$dir/$mark"
      continue
    fi
    if runner_runs "$dir" Runner.Worker; then
      rest+=("$item")
      continue
    fi
    if [ "$dry" = 1 ]; then
      say "${label} 를 다시 띄운다"
    elif launchctl kickstart -k "gui/$uid/$label" >/dev/null 2>&1; then
      rm -f "$dir/$mark"
      say "${label} 를 다시 띄웠다"
    else
      echo "install-runner-hooks: ${label} 를 다시 띄우지 못했다 — 같은 인자로 이 스크립트를 다시 돌린다" >&2
      failed=1
    fi
  done
  pending=(${rest[@]+"${rest[@]}"})
  [ "${#pending[@]}" -gt 0 ] || break
  if [ "$dry" = 1 ]; then
    for item in "${pending[@]}"; do say "${item#*|} 는 잡을 도는 중이라 잡이 끝나면 다시 띄운다"; done
    break
  fi
  if [ "$waited" -ge "$limit" ]; then
    for item in "${pending[@]}"; do
      echo "install-runner-hooks: ${item#*|} 는 아직 잡을 도는 중이라 다시 띄우지 못했다 — 잡이 끝난 뒤 같은 인자로 이 스크립트를 다시 돌린다" >&2
    done
    exit 1
  fi
  sleep "$poll"
  waited=$((waited + poll))
done

[ "$failed" = 0 ] || exit 1

if [ "$uninstall" = 1 ]; then
  if [ "$dry" = 1 ]; then
    say "${dest} 를 지운다"
  elif [ -d "$dest" ]; then
    rm -rf "$dest"
    say "${dest} 를 지웠다"
  fi
fi
exit 0
