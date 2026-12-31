#!/usr/bin/env bash
# check.sh <fleet.sh> <runs> <check runs> <green|red> <pairs> — one base-branch
# check of the fleet observer, between two pauses of three seconds. The check
# itself pauses one second at a time while it waits for a read of the remote, so
# the pauses that bound it have a length no code of the check uses.
#
# The backlog holds <runs> dispatched records, each with a manifest of its own,
# all of the pair `t/front main`; with <pairs> 2 one more names `t/front dev`.
# `red` puts a failed check run at the tip, a previous reading of the same
# failure with one open event, and the event's repair run, dispatched and not
# ended. Every previous reading is old enough to be read again. `gh` answers
# from the table written here.
set -u
engine=$1 runs=$2 checks=$3 state=$4 pairs=$5
here=$(cd "$(dirname "$0")" && pwd -P)
pace=$FLEET_PACE_ROOT runroot="$XDG_STATE_HOME/cc-cmds/run"
gh="${here%/*}/gh"
mkdir -p "$pace/master" "$runroot" "$here/manifests" "$gh"

manifest() { # manifest <run id> <base branch>
  printf '# 매니페스트\n\n**run-id**: %s\n\n## 대상\n\n- `target` | 별칭=front | 메인 워크트리=%s/wt | 베이스 브랜치=%s | 홈=예 | 원격 슬러그=t/front\n' \
    "$1" "$here" "$2" > "$here/manifests/$1.plan.md"
}
record() { # record <run id> [<more fields>]
  printf '{"schema":"cc-pace-backlog v1","status":"dispatched","manifest_path":"%s/manifests/%s.plan.md"%s}\n' \
    "$here" "$1" "${2:-}" >> "$pace/backlog.jsonl"
}
for ((i = 1; i <= runs; i++)); do manifest "R$i" main; record "R$i"; done
[ "$pairs" -lt 2 ] || { manifest D1 dev; record D1; }

answer() { printf '%s\t0\t%s\n' "$1" "$2" >> "$gh/gh.tsv"; }
pair() { # pair <base branch> <tip>
  local base=$1 tip=$2 k ok=$checks sigs= failed= events=
  printf '%s\n' "$tip" > "$gh/tip.$base"
  printf 'T\nfix: 고침\n%s\nsrc/a.txt\n' "${tip//a/c}" > "$gh/meta.$base"
  [ "$state" != red ] || ok=$((checks - 1))
  for ((k = 1; k <= checks; k++)); do
    if [ "$k" -le "$ok" ]; then
      printf '%s\tcheck-%s\tcompleted\tsuccess\tgithub-actions\thttps://example.invalid/runs/1/job/%s\n' "$k" "$k" "$k"
    else
      printf '%s\tcheck-%s\tcompleted\tfailure\tgithub-actions\thttps://example.invalid/runs/1/job/%s\n' "$k" "$k" "$k"
    fi
  done > "$gh/checks.$base"
  answer "api repos/t/front/commits/$base --jq .sha" "tip.$base"
  answer "api repos/t/front/commits/$tip --jq .commit.author.name, (.commit.message | split(\"\\n\")[0]), (.parents[0].sha // \"\"), (.files[]? | .filename, (.previous_filename // empty))" "meta.$base"
  answer "api --paginate repos/t/front/commits/$tip/check-runs?per_page=100 --jq .check_runs[] | [(.id | tostring), .name, (.status // \"\"), (.conclusion // \"\"), (.app.slug // \"\"), (.details_url // \"\")] | join(\"\\t\")" "checks.$base"
  k=초록
  if [ "$state" = red ]; then
    k=빨강 sigs='"front/check: 단계 실패"' failed="\"$checks\""
    events="{\"id\":\"0123456789ab\",\"first_commit\":\"$tip\",\"signatures\":[$sigs],\"checks\":[\"check-$checks\"],\"resolved_at\":null,\"resolved_commit\":null,\"hold_started_at\":null,\"repair\":{\"state\":\"띄움\",\"pr\":null,\"run_id\":\"RR1\",\"reason\":null}}"
  fi
  printf '{"schema":"cc-master-state v1","observed_at":"2026-01-01T00:00:00Z","observed_at_epoch":1767225600,"tip":"%s","state":"%s","precision":"단계","signatures":[%s],"failed_runs":[%s],"events":[%s]}\n' \
    "$tip" "$k" "$sigs" "$failed" "$events" > "$pace/master/t__front__$base.json"
  touch -t 202601010000 "$pace/master/t__front__$base.json"
}
pair main aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
[ "$pairs" -lt 2 ] || pair dev bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
if [ "$state" = red ]; then
  manifest RR1 main
  record RR1 ",\"kind\":\"master-repair\",\"event_id\":\"0123456789ab\",\"authorized_at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"deadline\":\"2030-01-01T00:00:00Z\""
  mkdir -p "$runroot/RR1"
  : > "$here/RR1.md"
  printf '%s/RR1.md\n' "$here" > "$runroot/RR1/ledger-path"
fi

# The fleet script runs its arguments when sourced. This call finds no live
# process with that fingerprint and returns, which leaves the functions.
# shellcheck disable=SC1090
. "$engine" master-watch - "$$" none
trap - EXIT TERM INT

# The wait for a read of the remote ends at the reader's notice, and looks at its
# process again when a second passes or there is no pipe: how often is the host's
# speed. Each read is looked at once here: the first look at a pid says it is
# there, the next waits until it is gone.
fx_pid=
cc_pid_exists() {
  case " ${FUNCNAME[*]} " in
    *" fleet_master_gh "*)
      if [ "$fx_pid" != "$1" ]; then fx_pid=$1; return 0; fi
      while kill -0 "$1" 2>/dev/null; do :; done
      return 1 ;;
  esac
  [ -n "${1:-}" ] || return 1
  kill -0 "$1" 2>/dev/null
}

sleep 3
( fleet_master_stage ) &
wait "$!"
for ((i = 1; i <= pairs; i++)); do
  [ "$i" = 1 ] && base=main || base=dev
  case "$(< "$pace/master/t__front__$base.json")" in *2026-01-01T00:00:00Z*) : > "$here/not-read" ;; esac
done
sleep 3
