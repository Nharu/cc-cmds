#!/usr/bin/env bash
# GitHub Actions self-hosted runner job-completed hook
# (ACTIONS_RUNNER_HOOK_JOB_COMPLETED). Releases the lease the job-started hook
# took for this job's Runner.Worker process. Always exits 0.

hq_hook_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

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

owner=$(hq_hook_worker)
[ -n "$owner" ] || owner=$PPID
bash "$hq_hook_dir/hostq.sh" release --owner-pid "$owner" 2>&1 \
  || echo "hostq: 경고 — 리스를 풀지 못했다, 소유자가 끝나면 다음 입장 때 거둔다"
exit 0
