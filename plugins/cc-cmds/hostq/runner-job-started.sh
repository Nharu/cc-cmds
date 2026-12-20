#!/usr/bin/env bash
# GitHub Actions self-hosted runner job-started hook (ACTIONS_RUNNER_HOOK_JOB_STARTED).
# Waits in the host queue as a CI job, then lets the job run under a lease owned
# by the job's Runner.Worker process, so the lease lives exactly as long as the
# job. A device is claimed when a `ci-device <repo glob> <workflow glob>
# <job glob> <device key>` line of ~/.config/cc-cmds/host-queue.conf matches
# GITHUB_REPOSITORY, GITHUB_WORKFLOW and GITHUB_JOB. Queue progress goes to
# standard output so it shows in the job log. Always exits 0: a broken queue
# must never fail a job.

hq_hook_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# The pid of the Runner.Worker process above this hook; empty when none.
hq_hook_worker() {
  local pid=$$ ppid comm n=0
  while [ -n "$pid" ] && [ "$pid" -gt 1 ] && [ "$n" -lt 64 ]; do
    comm=$(ps -o comm= -p "$pid" 2>/dev/null)
    case "${comm##*/}" in
      Runner.Worker*) printf '%s' "$pid"; return 0 ;;
    esac
    ppid=$(ps -o ppid= -p "$pid" 2>/dev/null)
    pid=${ppid//[[:space:]]/}
    n=$((n + 1))
  done
  return 1
}

# The device key of the first ci-device line matching this job; empty when none.
hq_hook_device() {
  local conf="$HOME/.config/cc-cmds/host-queue.conf" line
  [ -r "$conf" ] || return 0
  set -f
  while IFS= read -r line || [ -n "$line" ]; do
    # shellcheck disable=SC2086
    set -- $line
    [ "$#" -eq 5 ] && [ "$1" = ci-device ] || continue
    # shellcheck disable=SC2254
    case "${GITHUB_REPOSITORY:-}" in $2) ;; *) continue ;; esac
    # shellcheck disable=SC2254
    case "${GITHUB_WORKFLOW:-}" in $3) ;; *) continue ;; esac
    # shellcheck disable=SC2254
    case "${GITHUB_JOB:-}" in $4) ;; *) continue ;; esac
    set +f
    printf '%s' "$5"
    return 0
  done < "$conf"
  set +f
  return 0
}

owner=$(hq_hook_worker)
if [ -z "$owner" ]; then
  owner=$PPID
  echo "hostq: 경고 — Runner.Worker 를 찾지 못해 부모 pid ${owner} 를 리스 소유자로 쓴다"
fi
device=$(hq_hook_device)
if [ -n "$device" ]; then
  bash "$hq_hook_dir/hostq.sh" acquire --kind ci --owner-pid "$owner" \
    --key "ci|${GITHUB_REPOSITORY:-}|${GITHUB_WORKFLOW:-}|${GITHUB_JOB:-}" --device "$device" 2>&1 \
    || echo "hostq: 경고 — 큐 엔진이 실패했다, 리스 없이 잡을 진행한다"
else
  bash "$hq_hook_dir/hostq.sh" acquire --kind ci --owner-pid "$owner" \
    --key "ci|${GITHUB_REPOSITORY:-}|${GITHUB_WORKFLOW:-}|${GITHUB_JOB:-}" 2>&1 \
    || echo "hostq: 경고 — 큐 엔진이 실패했다, 리스 없이 잡을 진행한다"
fi
exit 0
