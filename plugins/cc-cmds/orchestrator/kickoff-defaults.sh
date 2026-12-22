#!/usr/bin/env bash
#
# kickoff-defaults.sh — the autopilot kickoff's reader for its boundary-question
# defaults.
#
# A person may write the answers to the kickoff's boundary questions ahead of
# time, in one host file, and override the run-wide ones for a single run with
# environment variables. This program reads, validates and cross-checks those
# values and prints what the kickoff should show the person at 5o. It decides
# nothing on its own: every value it marks `적용` is still read to the person and
# confirmed once before Step 6 freezes it into the manifest.
#
# ONLY THE KICKOFF CALLS THIS. The gate, the driver, the fleet and the watcher
# never read the file or the variables, so a running run is not changed by
# editing the file. Inside a pipeline run (`CC_PIPELINE_RUN_ID`,
# `CC_PIPELINE_STAGE_ID` or `CC_PIPELINE_SHIFT_ID` set) this program refuses
# with exit 3 before it reads anything.
#
# The file
#
#   ${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/autopilot-defaults
#   CC_CMDS_AUTOPILOT_DEFAULTS_FILE=<absolute path>   replaces the path for a run
#   CC_CMDS_AUTOPILOT_DEFAULTS_FILE=off               reads no file
#
# NO CREDENTIAL VALUE GOES INTO THIS FILE. It sits beside the credential store
# and is not one: it is not mode-restricted, and its whole-file sha256 is shown
# to the person on every kickoff.
#
# Grammar, one line at a time — anything else is ignored as `문법 오류`:
#
#   (empty line)
#   # a whole-line comment
#   [<owner>/<name>]            a repository section; lines before the first one
#                               are run-wide
#   <key> = <value>             split at the first `=`, both ends trimmed; no
#                               end-of-line comment, no quoting, a trailing CR is
#                               dropped, a TAB or other control byte in the value
#                               is a syntax error
#
# The file is NEVER sourced: it is read with `read -r` and the values are only
# ever compared, so a value such as `$(…)` is a string and runs nothing.
#
# The run-wide keys can also come from the environment, and a valid variable
# beats the file: CC_CMDS_AUTOPILOT_DEFAULT_{LADDER_RUNGS,STAGNATION_BOUND,
# COST_CEILING,DEADLINE,DECISION_CONFIRM,ROSTER_MODEL,PLUGIN_ALLOW,
# ACCOUNT_FAILOVER}. An invalid
# variable is ignored together with the file's value for the same key; an empty
# one is unset. Two run-wide keys, `auto-adopt` and `act-allow`, have no
# variable: they are read from the file only.
# PLUGIN_ALLOW is a `,`-separated list of `<이름>@<마켓>` keys and replaces every
# run-wide `plugin-allow` line of the file; its value `없음` means no run-wide
# plugin default for this run. One element of the wrong shape (an empty one, or
# `없음` beside another) voids the whole variable. Repository sections are not
# replaced. ACCOUNT_FAILOVER is the same kind of list of lane inventory ids and
# replaces every `account-failover` line, a run-wide key only: the accounts are
# the host's, not a repository's.
#
# Usage
#
#   kickoff-defaults.sh --target <owner/name> [--target …]
#                       [--apply-actor 파이프라인|사람|없음] [--now <epoch>]
#   kickoff-defaults.sh --check-deadline <ISO8601> [--now <epoch>]
#   kickoff-defaults.sh --resolve-deadline <5e answer> [--now <epoch>]
#   kickoff-defaults.sh --carry <previous manifest> --kickoff-at <ISO8601>
#                       --expect-sha256 <hex> [--now <epoch>] [--auto]
#   kickoff-defaults.sh --apply-probe-sha <manifest draft> [--alias <target alias>]
#   kickoff-defaults.sh --digests <manifest draft>
#   kickoff-defaults.sh --apply-check <manifest draft> --worktree <main worktree>
#                       [--expect-entry <sha256>]
#   kickoff-defaults.sh --measure-entry <manifest draft> --source <source manifest>
#                       --worktree <main worktree>
#   kickoff-defaults.sh --plugin-candidates [--confirmed <키>]… [--released <키>]…
#   kickoff-defaults.sh --preauth-candidates <worktree>
#   kickoff-defaults.sh --probe-check <manifest draft>
#   kickoff-defaults.sh --failover-candidates
#   kickoff-defaults.sh --deadline-notice --ledger-dir <dir> --plan-skills <skill>[,<skill>…] --deadline <5e answer> [--now <epoch>]
#
# `--deadline-notice` takes its three arguments and `--now` only, and each of
# the three goes with it only. It measures, from the home target's ledgers, how
# often runs of this plan's shape and this deadline length ran out of time, and
# how long runs of this shape took to complete. `--ledger-dir` is the home
# target's main worktree `docs/pipeline-run`, the only directory read;
# `--plan-skills` is this plan's `steps[].skill` joined by commas, and only
# whether it holds `design-audit` is read; `--deadline` is the deadline answer,
# whose length L is resolved by `kd_deadline` (`dr_resolve`) as
# `--resolve-deadline` does — an answer that does not resolve is a usage error
# (2). TAB-separated, no header, exit 0 even when the ledgers do not read:
#
#   형태       <감사 단계가 든 계획|감사 단계가 없는 계획>
#   고지       <fixed text with the measured figures>
#   긴 마감    +<N>h  같은 형태로 완료한 런의 소요 상위 10%
#
# or `표본 부족<TAB><fixed text>` in place of `고지` and with no `긴 마감` row —
# the text 「원장을 읽지 못해 재지 못했습니다 — <사유>」 when the directory is
# missing, unreadable or holds no manifest. The rules: every `*.plan.md` is read
# for `**킥오프 일시**`, `**벽시계 마감**`, a `"skill": "design-audit"` step
# under `## 실행 계획` and the `이어받은 런` of a `사전 인가` row; only the
# ledgers of runs kicked off within 30 days of now are opened. A run's end is
# the row the re-kickoff's `rk_end_select` picks — `종료 부류=완료` is a completion,
# `재킥 원인=마감` a deadline end, anything else neither — and its time is the
# first `기록 시각` after that row. The rate counts the window's runs of the
# same shape (by their own manifest) whose deadline length is within 0.875·L
# to 1.125·L and that completed or ran out of time; under 20 it is `표본 부족`.
# The time to completion of each completed window run runs from the kickoff of
# its chain root, followed through `이어받은 런` at most 10 steps while a
# manifest exists, and the shape is the root's; under 20 such runs the second
# sentence says so and no `긴 마감` row is printed. The median and the top 10%
# are nearest-rank (`ceil(0.5·n)`th and `ceil(0.9·n)`th ascending); `긴 마감`
# is the top 10% rounded up to whole hours, printed only when longer than L.
# No row carries a recommendation suffix.
#
# `--probe-check <manifest draft>` takes no other argument and asks the
# pre-authorization rule, in its probe mode and unchanged, whether the draft's
# rows open what the night will run, one TAB-separated line per declaration
# and no header:
#
#   맞음    <종류>  <형태>
#   어긋남  <종류>  <형태>  P=<0|1> 형태=<완전|러너|없음>
#
# <종류> is `준비 <별칭>` for a target's `실행 준비`, asked with the
# preparation's own fixed declaration (no mark, not destroying, no reach);
# `래퍼` for the form of a `사전 인가` row whose first word is bash, sh or zsh;
# `근거 실행 <절 id>` for each `근거 실행` form of a `종료 절` row. The last two
# are asked with no mark, the input the gate's manifest preauthorization
# question uses, and the form itself as the argv. A declaration is `맞음` only
# when the probe gives `P=1` and `형태=완전`. A missing or unreadable draft is
# refused (3).
#
# After those, one more line for each `근거 실행` form whose first word is bash,
# sh, zsh, python3 or node, about the script the form runs:
#
#   맞음    스크립트 <절 id>  <형태>
#   어긋남  스크립트 <절 id>  <형태>  <사유>
#
# The script word is the first word after the interpreter that does not start
# with `-`, every word before it being a closed flag of that interpreter. The
# form is `맞음` when every target's base tip (`refs/remotes/origin/<베이스>`,
# else `<베이스>`, read in the target's main worktree) tracks the script as a
# regular file and no `실행 복사` lists it, or when a `실행 복사` lists it, a
# `확인 스크립트` row of that target names it and the main worktree file has
# that row's hash. Otherwise the first reason that holds, in this order:
# `스크립트 자리 판독 불가` (a word before it is not a closed flag), `절대 경로`,
# `베이스 끝 판독 불가` (a target has no main worktree or base branch, or its
# `git ls-tree` fails), `이름만 — 추적되지 않음` (no slash and no base tip
# tracks it), `추적도 복사도 아님`, `추적되는데 복사 목록에 있음`, `확인 스크립트
# 행 없음`, `해시 불일치`. The target fields and the base branch are read by
# the driver's own functions.
#
# Output (main mode) is TAB-separated, the first line `cc-kickoff-defaults v1`:
#
#   원천  <path|off|없음|해석불가>  <sha256|->  <run-wide variables read>
#   적용  <범위>  <키>  <값>  <출처>  <확대 0|1>  <효과 한 줄>
#   무시  <범위>  <키|변수>  <날값>  <출처>  <사유 토큰>  <사유 문면>
#
# `--check-deadline` prints one line, `지남` or `남음`, and no header.
# `--resolve-deadline` prints one line and no header: `ok<TAB><absolute><TAB>
# <상대|절대><TAB><length>`, the length being the resolved deadline minus now as
# an ISO 8601 duration, or `<사유 토큰><TAB><사유 문면>`; it exits 0 either way.
#
# `--apply-probe-sha` reads a manifest draft the kickoff wrote with its file
# tool and prints two lines and no header, both measured by the driver's own
# functions on the draft's bytes:
#
#   프로브  <sha256 of the `**적용 프로브**` value, backticks stripped>
#   행      없음 | 맞음 | 거부<TAB><the manifest check's refusal text>
#
# The probe never passes through a shell command line, so a `'` inside it is
# measured as written; `printf '%s' '<probe>'` would strip it. The `행` line is
# the manifest check's `적용 프로브 코드` half, which the run's first gate call
# would otherwise be the first to run.
#
# A draft whose `**적용 지점**` and `**적용 프로브**` are both `(대상별)` holds one
# probe per target, so it takes `--alias`: the two lines are then measured on
# that alias's `**적용 프로브@<별칭>**` and on its own `적용 프로브 코드` row.
# Without `--alias` such a draft is refused (3) with the aliases that deploy
# named, and so is an alias no `## 대상` row carries, in either form. `--alias`
# goes with `--apply-probe-sha` only (2).
#
# `--digests` reads a complete manifest draft the kickoff wrote with its file
# tool and prints the two digests the manifest check recomputes at entry, two
# TAB-separated lines and no header:
#
#   대상 맵 다이제스트  <sha256 of the canonical target rows>
#   구속 다이제스트     <sha256 of the frozen binding set>
#
# Both are measured by the driver's own serializations on a private copy of the
# draft, and neither serialization reads the two digest fields, so a draft with
# a placeholder `-` in both yields the values to write into them. It takes no
# other argument. An empty or missing value, or another argument beside it, is
# a usage error (2); a path that is missing, unreadable or a directory, a draft
# without the `cc-run-manifest v1` kind token, or one with no target row, is
# refused (3) — the last so an empty input never yields the empty-input hash.
#
# `--apply-check <manifest draft> --worktree <main worktree>` takes no other
# argument than `--expect-entry`, and `--worktree` goes with it or with
# `--measure-entry` alone. The target is the draft's one
# `## 대상` row whose `메인 워크트리` is --worktree (both resolved to real
# paths); its base tip — `refs/remotes/origin/<베이스 브랜치>`, else
# `refs/heads/<베이스 브랜치>` — is checked out in a temporary worktree, the
# target's `확인 스크립트` files are staged into it as the night stages them,
# and the `**적용 지점**` command is run once in its check mode and the
# `**적용 프로브**` once, each in a new session with no terminal, stdin from
# /dev/null and a time limit. In a draft whose two lines are `(대상별)` both are
# read from that target's `@<별칭>` lines and the mapping from its own row, so
# the kickoff calls this once per deploying target, each with its main
# worktree. The temporary worktree is removed; the log
# directory `${TMPDIR:-/tmp}/cc-apply-check.XXXXXX` is kept. TAB-separated
# lines, no header:
#
#   점검        통과 | 실패 | 꼴 거부 | 표지 없음 | 진입 불일치 (--expect-entry)
#   유형        <failure type>              (check failed)
#   근거        <one masked stderr line>    (check failed)
#   미룸        <path>                      (each path the check deferred)
#   프로브      맞음 | 실패  <exit code | 시간 초과> | 실행 안 함  -  (--expect-entry, check ran nothing)
#   프로브 유형  <failure type>              (probe failed)
#   프로브 근거  <one masked stderr line>    (probe failed)
#   행          <the `적용 점검` row>         (check passed and probe matched)
#   기준        <the ref the tree was made from>
#   로그        <check stderr file>
#   프로브 로그  <probe stderr file>
#
# The probe matches when its exit code is the mapping's 불필요 or 필요 code
# (only 0 with no `적용 프로브 코드` row). It exits 0 whenever both ran. No
# matching target row, no base branch or neither ref, a temporary worktree
# that could not be made or verify scripts that could not be staged are
# refused (3) with nothing on stdout.
#
# `--expect-entry <sha256>` (64 lowercase hex, with `--apply-check` only) is the
# entry script's sha256 the check may run: an entry script whose bytes differ
# runs nothing, and the output is `점검<TAB>진입 불일치`, `진입<TAB><measured
# sha256>`, `프로브<TAB>실행 안 함<TAB>-` and the `기준`, `로그` and `프로브 로그`
# lines, with no `행` line; exit 0. A check that ran nothing for another reason
# (`꼴 거부`, `표지 없음`) under `--expect-entry` does not run the probe either and
# prints the same `프로브` line with no `프로브 유형` or `프로브 근거` line.
#
# `--measure-entry <manifest draft> --source <source manifest> --worktree <main
# worktree>` takes no other argument, and `--source` goes with it alone. It runs
# nothing: in the tree `--apply-check` would make for the same draft and
# worktree, verify scripts staged, it picks the step, the shape, the path and the
# marker as the check does and measures the entry script. Three TAB-separated
# lines, no header, exit 0:
#
#   원천 진입  <the source's first `적용 점검` row's `진입 sha256` | 없음>
#   원천 명령  <the same row's `명령 sha256` | 없음>
#   진입       <sha256> | 잴수없음<TAB><단계를 하나로 고르지 못함|꼴 거부|표지 없음>
#
# A draft or source that does not read, or a tree that could not be prepared,
# is refused (3) with nothing on stdout.
#
# `--plugin-candidates` takes no other argument than its own two and prints,
# with no header, the plugin keys the kickoff's 5t proposes from, read from the
# account directory `CLAUDE_CONFIG_DIR` (else `$HOME/.claude`) and every
# `config_dir` of the lane inventory
# `${XDG_CONFIG_HOME:-$HOME/.config}/cc-lane/accounts.json`:
#
#   허용  <키>                 a key of the plugin allow seed, on in every run
#   후보  <키>  <설명 한 줄>    a user key the seed does not hold; the description
#                              is the first line of the installed plugin's own
#                              `.description`, or `-`
#
# `--confirmed <키>` names a `plugin-allow` default the person confirmed at 5o:
# it is left out of the candidates. `--released <키>` names one the person
# released at 5o: it is a candidate whether or not an account holds it, and its
# description is `킥오프 기본값`. Both repeat; without them the output is the same.
#
# `--preauth-candidates <worktree>` takes no other argument and prints, with no
# header, the `사전 인가` rows the kickoff's 5p proposes from the traces among
# the worktree's tracked files (`git ls-files`):
#
#   후보      <row: 형태=… | … | 사유=…>  <the trace path>
#   준비후보  <preparation command>       <the lockfile path>
#
# A build wrapper (`gradlew`, `mvnw`) gives the runner row the opaque repair
# line prints, spelled `./<name>` when it sits at the root; a root lockfile
# (`package-lock.json`, `yarn.lock`, `pnpm-lock.yaml`) gives a `준비후보` line
# (`npm ci --no-audit`, `yarn install --frozen-lockfile`, `pnpm install
# --frozen-lockfile`), which is no row: the kickoff asks it for a target's
# `실행 준비` after 5x; an `.xcodeproj`/`.xcworkspace` gives `xcrun simctl` and
# `xcodebuild`; a Gradle build file applying `com.android.application` gives
# `emulator -avd`, `avdmanager` and `adb`; a `.maestro/` flow gives `maestro`.
# Every device row reaches `기기전역`, and the rows that make or boot a device
# carry `짝 정리=기기 정리`. No trace, no line.
#
# The keys are the ones the gate turns off in every run's settings; a candidate
# becomes on only through a `플러그인 허용` row the person accepted at 5t, or
# through a `plugin-allow` default confirmed at 5o.
#
# `--failover-candidates` takes no other argument and prints, with no header, one
# line `후보<TAB><id>` per account the kickoff's 5v offers: the accounts of the
# lane inventory `${XDG_CONFIG_HOME:-$HOME/.config}/cc-lane/accounts.json` whose
# `unattended` is `enabled` and which are neither `interactive_reserved` nor
# `publish_only`, in the inventory's order. An inventory that cannot be read
# exits non-zero and prints no candidate, and 5v then proposes none.
#
# `--carry` reads a previous run's frozen manifest as the answers and the file
# only as the thing it is compared with. The same header and `원천` row, then:
#
#   적용          <범위>  <키>  <이전 값>  이전 매니페스트  <확대 0|1>  <효과 한 줄>
#   차이          <범위>  <키>  <이전 값>  <파일 값>  <출처>
#   빈칸          <범위>  <키>  <파일 값>  <출처>  <확대 0|1>  <효과 한 줄>
#   권한          <범위>  <키>  <이어받는 값 축자>  <확대 0|1>  <효과 한 줄>
#   마감          ok  <새 절대 마감>  <간격 초>  [출처=길이]
#   마감          <사유 토큰>  <사유 문면>
#   이어받지 않음  <범위>  <키>  <사유 토큰>  <사유 문면>
#
# `--auto` goes only with `--carry` and is the seat's link: where the previous
# interval cannot be carried, the deadline falls back to `--kickoff-at` plus the
# `길이` of the previous manifest's `재킥오프` row, and the `ok` line carries
# `출처=길이`. Without that row, or without `--auto`, the failure line stands.
#
# Every key of the key table yields, per scope it lives in, an `적용` row, a
# `빈칸` row or an `이어받지 않음` row. `act-allow`, a key of both scopes, yields
# them once for the run, as `auto-adopt` does: the manifest's `사전 인가` rows
# carry no target. The exception is `plugin-allow`, which yields rows
# per plugin key: a `권한` row (under one `적용` summary) or an `이어받지 않음`
# row for each previous `플러그인 허용` row, a `빈칸` row for each applied default
# no previous row holds, an `이어받지 않음` row for each ignored default of a key
# nothing else names, and the one row `이어받지 않음 런 plugin-allow 원천 없음`
# only when none of those exists. It has no `차이` row. A previous row whose key
# is now in the seed or judged not installed is not carried; one whose key
# cannot be judged, because an account file could not be read, is.
# `account-failover` yields rows per account the same way, with every previous
# `계정 이전 허용` row carried byte for byte and nothing judged again.
# `apply-probe`, `apply-probe-codes` and `apply-check` yield run-wide rows when
# the previous manifest holds one apply for the run. When it holds one per
# target, the first two yield rows in the scope of each target that deploys or
# has a probe line, compared with that target's own section of the file, and
# `apply-check` one `다시 물음` row per target that deploys.
# The previous manifest is copied once to a
# private file whose whole sha256 must equal `--expect-sha256` — the hash the
# kickoff verified — and every read after that is of the copy.
#
# Exit codes: 0 read (zero rows included) · 2 usage, a `--check-deadline`
# value that is not the absolute form, or a `--deadline-notice` deadline that
# does not resolve to a length · 3 refused (inside a run), the
# vocabulary could not be read, or the `--carry` copy does not hash to
# `--expect-sha256`. On 2 and 3 stdout is empty and stderr carries one line.
#
# Compatibility: bash 3.2 — no associative arrays, no `declare -A`. Time is
# computed with jq, and the ledger times `--deadline-notice` reads with awk
# arithmetic; `date` is not used, `%z` is not used.

set -uo pipefail

KD_PROG='kickoff-defaults.sh'
KD_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)

kd_refuse() { printf '%s: %s\n' "$KD_PROG" "$1" >&2; exit 3; }
kd_usage()  { printf '%s: %s\n' "$KD_PROG" "$1" >&2; exit 2; }

# A copy of the pre-authorization rule's `closed_flags_only`: its body, from the
# line after the name to the closing brace, is byte-identical to the rule's, and
# a test cuts both and compares them. It assigns `i` and `w` without `local`,
# because the rule file is plain sh; its caller here declares them local.
# Defined before the argument handling because `--probe-check` reads the script
# position with it and exits before the rest of this file is read.
kd_closed_flags_only() {   # $1 interpreter, $2 shape, $3 script position: every word before it is a flag that changes no program source
  i=0; set -f
  for w in $2; do
    i=$((i + 1))
    { [ "$i" -ge 2 ] && [ "$i" -lt "$3" ]; } || continue
    case "$1:$w" in
      bash:-?*|sh:-?*|zsh:-?*) case "${w#-}" in *[!euvx]*) set +f; return 1 ;; esac ;;
      python3:-?*) case "${w#-}" in *[!uBEIsSO]*) set +f; return 1 ;; esac ;;
      *) set +f; return 1 ;;
    esac
  done
  set +f; return 0
}

# kd_pk_script_reason <shape> — the `스크립트` line's verdict for one bound
# shape whose first word is bash, sh, zsh, python3 or node: nothing when the
# script word is one the night can run with the bytes frozen at kickoff, else
# the first reason that holds, in this order — 스크립트 자리 판독 불가, 절대
# 경로, 베이스 끝 판독 불가, 이름만 — 추적되지 않음, 추적도 복사도 아님, 추적되는데
# 복사 목록에 있음, 확인 스크립트 행 없음, 해시 불일치. The target fields, the
# base branch, the `실행 복사` elements and the `확인 스크립트` rows are read by
# the driver's own functions (`target_aliases`, `target_field`, `base_branch`,
# `gate_clause_exec_copy_list`'s field, `verify_script_pairs`), sourced by the
# caller with MANIFEST on the draft. Paths are compared with a leading `./`
# taken off on both sides. Every target's base tip is read: a script tracked by
# any of them is a tracked script.
kd_pk_script_reason() {
  local s="$1" a0 j=1 pos='' i w op rel al main base ref ls tracked=0 incopy='' v e p h o t
  local -a ws=()
  read -r -a ws <<<"$s"
  a0=${ws[0]}
  while [ "$j" -lt "${#ws[@]}" ]; do
    case "${ws[$j]}" in -*) j=$((j + 1)) ;; *) pos=$j; break ;; esac
  done
  if [ -z "$pos" ] || ! kd_closed_flags_only "$a0" "$s" "$((pos + 1))"; then
    printf '스크립트 자리 판독 불가'; return 0
  fi
  op=${ws[$pos]}
  case "$op" in /*) printf '절대 경로'; return 0 ;; esac
  rel=${op#./}
  for al in $(target_aliases 2>/dev/null); do
    main=$(target_field "$al" '메인 워크트리' 2>/dev/null || true)
    case "$main" in ''|'(없음)') printf '베이스 끝 판독 불가'; return 0 ;; esac
    base=$(RUN_DIR='' BASE_BRANCH='' base_branch "$al" 2>/dev/null || true)
    [ -n "$base" ] || { printf '베이스 끝 판독 불가'; return 0; }
    ref="$base"
    if (cd "$main" 2>/dev/null && git rev-parse --verify --quiet "refs/remotes/origin/$base" >/dev/null 2>&1); then
      ref="refs/remotes/origin/$base"
    fi
    ls=$(cd "$main" 2>/dev/null && git ls-tree "$ref" -- "$rel" 2>/dev/null) || { printf '베이스 끝 판독 불가'; return 0; }
    t=$'\t'
    case "$ls" in
      "100644 blob "*|"100755 blob "*) [ "${ls#*"$t"}" = "$rel" ] && tracked=1 ;;
    esac
    v=$(target_field "$al" '실행 복사' 2>/dev/null || true)
    [ "$v" != '(없음)' ] || v=''
    v="$v,"
    while [ -n "$v" ]; do
      e=${v%%,*}; v=${v#*,}
      e="${e#"${e%%[![:space:]]*}"}"; e="${e%"${e##*[![:space:]]}"}"
      [ -n "$e" ] && [ "${e#./}" = "$rel" ] && incopy="$incopy $al"
    done
  done
  case "$rel" in
    */*) ;;
    *) [ "$tracked" = "1" ] || { printf '이름만 — 추적되지 않음'; return 0; } ;;
  esac
  if [ "$tracked" != "1" ] && [ -z "$incopy" ]; then printf '추적도 복사도 아님'; return 0; fi
  if [ "$tracked" = "1" ] && [ -n "$incopy" ]; then printf '추적되는데 복사 목록에 있음'; return 0; fi
  [ "$tracked" = "1" ] && return 0
  for al in $incopy; do
    h=''
    while IFS="$(printf '\t')" read -r p o; do
      [ -n "$p" ] && [ "$p" = "$rel" ] && h=$o
    done <<EOF
$(verify_script_pairs "$al")
EOF
    [ -n "$h" ] || { printf '확인 스크립트 행 없음'; return 0; }
  done
  for al in $incopy; do
    main=$(target_field "$al" '메인 워크트리' 2>/dev/null || true)
    while IFS="$(printf '\t')" read -r p o; do
      [ -n "$p" ] && [ "$p" = "$rel" ] || continue
      [ "$(verify_script_observed "${main%/}/$rel")" = "$o" ] || { printf '해시 불일치'; return 0; }
    done <<EOF
$(verify_script_pairs "$al")
EOF
  done
  return 0
}

for kd_v in CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID; do
  eval "kd_val=\${$kd_v:-}"
  if [ -n "$kd_val" ]; then
    kd_refuse "파이프라인 런 안에서는 읽지 않습니다 — 킥오프 기본값은 킥오프만 읽습니다 ($kd_v 가 설정돼 있습니다)"
  fi
done

# The key table — a closed set. These two lines are the code side of the key
# table SKILL.md 5o carries, and a lint compares the two sets.
KD_RUN_KEYS='ladder-rungs stagnation-bound cost-ceiling deadline decision-confirm roster-model roster-model.<역할> auto-adopt plugin-allow account-failover act-allow'
KD_REPO_KEYS='cutpoint review-ceiling terminal-cap dev-ids deploy-triggers act-allow apply-probe apply-probe-codes apply-actor plugin-allow'
# Where `--carry` finds each key in a frozen manifest. Not compared by the lint
# that compares the two lines above with 5o, so the test asserts that every key
# there yields a row. `<인가>` and `<요소>` are `**<필드>**: ` lines of that
# section, `<대상>` a `<필드>=` field of each `target` row, `<행>` the rows of
# that kind anywhere in the file.
kd_carry_field() {
  case "$1" in
    ladder-rungs)       printf '인가\t사다리 가용 단 수' ;;
    stagnation-bound)   printf '인가\t무진전 상한' ;;
    cost-ceiling)       printf '인가\t비용 천장' ;;
    deadline)           printf '인가\t벽시계 마감' ;;
    decision-confirm)   printf '인가\t결정 수거 확정' ;;
    roster-model|roster-model.*) printf '행\t설계 로스터' ;;
    auto-adopt)         printf '행\t자동 채택' ;;
    cutpoint)           printf '대상\t절단점' ;;
    review-ceiling)     printf '대상\t리뷰 정책 상한' ;;
    terminal-cap)       printf '대상\t말단 행위 상한' ;;
    dev-ids)            printf '대상\tdev 식별자' ;;
    deploy-triggers)    printf '대상\t배포트리거 식별자' ;;
    act-allow)          printf '행\t사전 인가' ;;
    apply-probe)        printf '요소\t적용 프로브' ;;
    apply-probe-codes)  printf '행\t적용 프로브 코드' ;;
    apply-actor)        printf '요소\t적용 주체' ;;
    plugin-allow)       printf '행\t플러그인 허용' ;;
    account-failover)   printf '행\t계정 이전 허용' ;;
    *) return 1 ;;
  esac
}
# Keys refused by name, so that whoever tried one reads why rather than a typo.
KD_NAMED_REFUSED='termination launch defer notify apply-command apply-radius'

KD_ENV_PREFIX='CC_CMDS_AUTOPILOT_DEFAULT'
KD_ENV_FILE_VAR='CC_CMDS_AUTOPILOT_DEFAULTS_FILE'
KD_ENV_RUN_VARS='CC_CMDS_AUTOPILOT_DEFAULT_ACCOUNT_FAILOVER CC_CMDS_AUTOPILOT_DEFAULT_COST_CEILING CC_CMDS_AUTOPILOT_DEFAULT_DEADLINE CC_CMDS_AUTOPILOT_DEFAULT_DECISION_CONFIRM CC_CMDS_AUTOPILOT_DEFAULT_LADDER_RUNGS CC_CMDS_AUTOPILOT_DEFAULT_PLUGIN_ALLOW CC_CMDS_AUTOPILOT_DEFAULT_ROSTER_MODEL CC_CMDS_AUTOPILOT_DEFAULT_STAGNATION_BOUND'

KD_ABS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$'

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
KD_NT=0
KD_AA_GIVEN=0; KD_AA=''
KD_NOW=''
KD_CHECK_GIVEN=0; KD_CHECK=''
KD_RESOLVE_GIVEN=0; KD_RESOLVE=''
KD_CARRY_GIVEN=0; KD_CARRY=''; KD_KAT=''; KD_XSHA=''; KD_AUTO=0
KD_APS_GIVEN=0; KD_APS=''; KD_ALIAS=''
KD_DIG_GIVEN=0; KD_DIG=''
KD_PC_GIVEN=0; KD_PC_CONFIRMED=''; KD_PC_RELEASED=''
KD_PA_GIVEN=0; KD_PA=''
KD_PK_GIVEN=0; KD_PK=''
KD_FC_GIVEN=0
KD_DN_GIVEN=0; KD_DN_LEDGER=''; KD_DN_SKILLS=''; KD_DN_DEADLINE=''; KD_DN_ARGS=0
KD_AC_GIVEN=0; KD_AC=''; KD_WT=''; KD_XENTRY=''
KD_ME_GIVEN=0; KD_ME=''; KD_SRC=''
while [ $# -gt 0 ]; do
  case "$1" in
    --target)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--target 에 값이 없습니다"
      case "$2" in
        */*/*|/*|*/|*[[:space:]]*) kd_usage "--target 은 <owner>/<name> 이어야 합니다: '$2'" ;;
        */*) ;;
        *) kd_usage "--target 은 <owner>/<name> 이어야 합니다: '$2'" ;;
      esac
      KD_TARGET[KD_NT]="$2"; KD_NT=$((KD_NT + 1)); shift 2 ;;
    --apply-actor)
      [ $# -ge 2 ] || kd_usage "--apply-actor 에 값이 없습니다"
      case "$2" in
        파이프라인|사람|없음) ;;
        *) kd_usage "--apply-actor 는 파이프라인·사람·없음 중 하나여야 합니다: '$2'" ;;
      esac
      KD_AA_GIVEN=1; KD_AA="$2"; shift 2 ;;
    --now)
      [ $# -ge 2 ] || kd_usage "--now 에 값이 없습니다"
      case "$2" in
        ''|*[!0-9]*) kd_usage "--now 는 epoch 초 정수여야 합니다: '$2'" ;;
      esac
      KD_NOW="$2"; shift 2 ;;
    --check-deadline)
      [ $# -ge 2 ] || kd_usage "--check-deadline 에 값이 없습니다"
      KD_CHECK_GIVEN=1; KD_CHECK="$2"; shift 2 ;;
    --resolve-deadline)
      [ $# -ge 2 ] || kd_usage "--resolve-deadline 에 값이 없습니다"
      KD_RESOLVE_GIVEN=1; KD_RESOLVE="$2"; shift 2 ;;
    --carry)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--carry 에 값이 없습니다"
      KD_CARRY_GIVEN=1; KD_CARRY="$2"; shift 2 ;;
    --kickoff-at)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--kickoff-at 에 값이 없습니다"
      KD_KAT="$2"; shift 2 ;;
    --expect-sha256)
      [ $# -ge 2 ] || kd_usage "--expect-sha256 에 값이 없습니다"
      printf '%s\n' "$2" | grep -E '^[0-9a-f]{64}$' >/dev/null \
        || kd_usage "--expect-sha256 은 소문자 16진 64자여야 합니다"
      KD_XSHA="$2"; shift 2 ;;
    --apply-probe-sha)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--apply-probe-sha 에 값이 없습니다"
      KD_APS_GIVEN=1; KD_APS="$2"; shift 2 ;;
    --alias)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--alias 에 대상 별칭이 없습니다"
      KD_ALIAS="$2"; shift 2 ;;
    --digests)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--digests 에 값이 없습니다"
      KD_DIG_GIVEN=1; KD_DIG="$2"; shift 2 ;;
    --plugin-candidates)
      KD_PC_GIVEN=1; shift ;;
    --preauth-candidates)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--preauth-candidates 에 작업 트리 경로가 없습니다"
      KD_PA_GIVEN=1; KD_PA="$2"; shift 2 ;;
    --probe-check)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--probe-check 에 매니페스트 초안 경로가 없습니다"
      KD_PK_GIVEN=1; KD_PK="$2"; shift 2 ;;
    --failover-candidates)
      KD_FC_GIVEN=1; shift ;;
    --apply-check)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--apply-check 에 매니페스트 초안 경로가 없습니다"
      KD_AC_GIVEN=1; KD_AC="$2"; shift 2 ;;
    --worktree)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--worktree 에 대상 메인 워크트리 경로가 없습니다"
      KD_WT="$2"; shift 2 ;;
    --expect-entry)
      [ $# -ge 2 ] || kd_usage "--expect-entry 에 값이 없습니다"
      printf '%s\n' "$2" | grep -E '^[0-9a-f]{64}$' >/dev/null \
        || kd_usage "--expect-entry 는 소문자 16진 64자여야 합니다"
      KD_XENTRY="$2"; shift 2 ;;
    --measure-entry)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--measure-entry 에 매니페스트 초안 경로가 없습니다"
      KD_ME_GIVEN=1; KD_ME="$2"; shift 2 ;;
    --source)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--source 에 원천 매니페스트 경로가 없습니다"
      KD_SRC="$2"; shift 2 ;;
    --confirmed|--released)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "$1 에 값이 없습니다"
      printf '%s\n' "$2" | grep -E '^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+$' >/dev/null \
        || kd_usage "$1 은 <이름>@<마켓> 이어야 합니다: '$2'"
      if [ "$1" = "--confirmed" ]; then KD_PC_CONFIRMED="$KD_PC_CONFIRMED$2
"
      else KD_PC_RELEASED="$KD_PC_RELEASED$2
"
      fi
      shift 2 ;;
    --auto)
      KD_AUTO=1; shift ;;
    --deadline-notice)
      KD_DN_GIVEN=1; shift ;;
    --ledger-dir)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--ledger-dir 에 값이 없습니다"
      KD_DN_ARGS=1; KD_DN_LEDGER="$2"; shift 2 ;;
    --plan-skills)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--plan-skills 에 값이 없습니다"
      KD_DN_ARGS=1; KD_DN_SKILLS="$2"; shift 2 ;;
    --deadline)
      [ $# -ge 2 ] && [ -n "$2" ] || kd_usage "--deadline 에 값이 없습니다"
      KD_DN_ARGS=1; KD_DN_DEADLINE="$2"; shift 2 ;;
    *) kd_usage "모르는 인자: '$1'" ;;
  esac
done

# `--measure-entry` takes `--source` and `--worktree` and nothing else, and
# `--source` goes with it only; `--expect-entry` goes with `--apply-check` only.
# Checked before every other mode, so no other mode's check has to name them.
if [ "$KD_ME_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ "$KD_DIG_GIVEN" = "0" ] && [ "$KD_PC_GIVEN" = "0" ] && [ "$KD_PA_GIVEN" = "0" ] \
    && [ "$KD_PK_GIVEN" = "0" ] && [ "$KD_FC_GIVEN" = "0" ] && [ "$KD_AC_GIVEN" = "0" ] \
    && [ "$KD_DN_GIVEN" = "0" ] && [ "$KD_DN_ARGS" = "0" ] \
    && [ -z "$KD_KAT$KD_XSHA$KD_NOW$KD_PC_CONFIRMED$KD_PC_RELEASED$KD_XENTRY" ] && [ "$KD_AUTO" = "0" ] \
    || kd_usage "--measure-entry 는 --source·--worktree 말고 다른 인자와 함께 쓰지 않습니다"
  [ -n "$KD_SRC" ] || kd_usage "--measure-entry 에는 --source 가 필요합니다"
  [ -n "$KD_WT" ] || kd_usage "--measure-entry 에는 --worktree 가 필요합니다"
elif [ -n "$KD_SRC" ]; then
  kd_usage "--source 는 --measure-entry 와 함께만 씁니다"
fi
if [ -n "$KD_XENTRY" ] && [ "$KD_AC_GIVEN" = "0" ]; then
  kd_usage "--expect-entry 는 --apply-check 와 함께만 씁니다"
fi

# `--alias` goes with `--apply-probe-sha` only. Checked before every mode, so no
# other mode's check has to name it.
if [ -n "$KD_ALIAS" ] && [ "$KD_APS_GIVEN" = "0" ]; then
  kd_usage "--alias 는 --apply-probe-sha 와 함께만 씁니다"
fi

# `--deadline-notice` takes its own three arguments and `--now`, and nothing
# else; its three arguments go with it only. Checked before every other mode, so
# no other mode's check has to name them.
if [ "$KD_DN_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ "$KD_DIG_GIVEN" = "0" ] && [ "$KD_PC_GIVEN" = "0" ] && [ "$KD_PA_GIVEN" = "0" ] \
    && [ "$KD_PK_GIVEN" = "0" ] && [ "$KD_FC_GIVEN" = "0" ] \
    && [ "$KD_AC_GIVEN" = "0" ] && [ -z "$KD_WT" ] \
    && [ -z "$KD_KAT$KD_XSHA$KD_PC_CONFIRMED$KD_PC_RELEASED" ] && [ "$KD_AUTO" = "0" ] \
    || kd_usage "--deadline-notice 는 --ledger-dir·--plan-skills·--deadline·--now 밖의 인자와 함께 쓰지 않습니다"
  [ -n "$KD_DN_LEDGER" ] || kd_usage "--deadline-notice 에는 --ledger-dir 이 필요합니다"
  [ -n "$KD_DN_SKILLS" ] || kd_usage "--deadline-notice 에는 --plan-skills 가 필요합니다"
  [ -n "$KD_DN_DEADLINE" ] || kd_usage "--deadline-notice 에는 --deadline 이 필요합니다"
elif [ "$KD_DN_ARGS" = "1" ]; then
  kd_usage "--ledger-dir·--plan-skills·--deadline 은 --deadline-notice 와 함께만 씁니다"
fi

if [ "$KD_PK_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ "$KD_PC_GIVEN" = "0" ] && [ "$KD_PA_GIVEN" = "0" ] && [ "$KD_DIG_GIVEN" = "0" ] && [ "$KD_FC_GIVEN" = "0" ] \
    && [ "$KD_AC_GIVEN" = "0" ] && [ -z "$KD_WT" ] \
    && [ -z "$KD_KAT$KD_XSHA$KD_NOW$KD_PC_CONFIRMED$KD_PC_RELEASED" ] && [ "$KD_AUTO" = "0" ] \
    || kd_usage "--probe-check 는 다른 인자와 함께 쓰지 않습니다"
  { [ -f "$KD_PK" ] && [ -r "$KD_PK" ]; } || kd_refuse "매니페스트 초안을 읽을 수 없습니다: $KD_PK"
  KD_PK_RULE="$KD_DIR/rules/사전-인가-대조.sh"
  [ -r "$KD_PK_RULE" ] || kd_refuse "사전 인가 대조기를 읽을 수 없습니다: $KD_PK_RULE"
  # One `<종류>\t<형태>` line per declaration, in the draft's order: the targets'
  # preparations, then the wrapper rows, then every bound form of every clause.
  KD_PK_DECL=$(awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^- `target`/ {
      n = split($0, f, "|"); al = ""; pr = ""
      for (i = 2; i <= n; i++) { s = trim(f[i])
        if (s ~ /^별칭=/) al = substr(s, length("별칭=") + 1)
        if (s ~ /^실행 준비=/) pr = trim(substr(s, length("실행 준비=") + 1)) }
      if (pr != "") T = T "준비 " al "\t" pr "\n"
    }
    /^- `사전 인가`/ {
      n = split($0, f, "|")
      for (i = 2; i <= n; i++) { s = trim(f[i])
        if (s ~ /^형태=(bash|sh|zsh) /) W = W "래퍼\t" substr(s, length("형태=") + 1) "\n" }
    }
    /^- `종료 절`/ {
      n = split($0, f, "|"); id = ""
      for (i = 2; i <= n; i++) { s = trim(f[i]); if (s ~ /^id=/) id = substr(s, 4) }
      for (i = 2; i <= n; i++) { s = trim(f[i])
        if (s ~ /^근거 실행=/) { v = trim(substr(s, length("근거 실행=") + 1))
          if (v != "" && v != "-") C = C "근거 실행 " id "\t" v "\n" } }
    }
    END { printf "%s%s%s", T, W, C }' "$KD_PK")
  printf '%s\n' "$KD_PK_DECL" | while IFS='	' read -r kd_pk_kind kd_pk_shape; do
    [ -n "$kd_pk_kind" ] || continue
    case "$kd_pk_kind" in
      준비\ *) kd_pk_d=0 ;;
      *) kd_pk_d='' ;;
    esac
    # The preparation is asked with its own fixed declaration; a wrapper or a
    # bound form with no mark, as the gate's manifest question asks it.
    if [ -n "$kd_pk_d" ]; then
      kd_pk_out=$(GATE_PREAUTH_PROBE=1 GATE_SURFACE='워크트리쓰기' GATE_MARK='' GATE_MARK_TRIGGER='' \
                  GATE_DESTRUCTIVE=0 GATE_REACH_EFF='-' GATE_ARGV="$kd_pk_shape" GATE_MANIFEST="$KD_PK" \
                  /bin/sh "$KD_PK_RULE" 2>/dev/null) || kd_pk_out=''
    else
      kd_pk_out=$(GATE_PREAUTH_PROBE=1 GATE_MARK='' GATE_MARK_TRIGGER='' \
                  GATE_ARGV="$kd_pk_shape" GATE_MANIFEST="$KD_PK" \
                  /bin/sh "$KD_PK_RULE" 2>/dev/null) || kd_pk_out=''
    fi
    kd_pk_f=" ${kd_pk_out%% 제안=*} "
    kd_pk_p=0; kd_pk_k='없음'
    case "$kd_pk_f" in *" P=1 "*) kd_pk_p=1 ;; esac
    case "$kd_pk_f" in *" 형태=완전 "*) kd_pk_k=완전 ;; *" 형태=러너 "*) kd_pk_k=러너 ;; esac
    if [ "$kd_pk_p" = "1" ] && [ "$kd_pk_k" = "완전" ]; then
      printf '맞음\t%s\t%s\n' "$kd_pk_kind" "$kd_pk_shape"
    else
      printf '어긋남\t%s\t%s\tP=%s 형태=%s\n' "$kd_pk_kind" "$kd_pk_shape" "$kd_pk_p" "$kd_pk_k"
    fi
  done
  # Then one `스크립트` line per bound form whose first word is an interpreter,
  # read by the driver's own readers of the draft. The driver is sourced only
  # when there is such a form.
  printf '%s\n' "$KD_PK_DECL" | {
    kd_pk_src=0
    while IFS='	' read -r kd_pk_kind kd_pk_shape; do
      case "$kd_pk_kind" in '근거 실행 '*) ;; *) continue ;; esac
      case " bash sh zsh python3 node " in *" ${kd_pk_shape%% *} "*) ;; *) continue ;; esac
      if [ "$kd_pk_src" = "0" ]; then
        [ -r "$KD_DIR/run.sh" ] || kd_refuse "run.sh 를 읽을 수 없습니다: $KD_DIR/run.sh"
        # shellcheck disable=SC1091
        CC_ORCH_SOURCE_ONLY=1 . "$KD_DIR/run.sh" >/dev/null 2>&1 || kd_refuse "run.sh 를 들여오지 못했습니다"
        set +e +u
        set +o pipefail
        for kd_f in target_aliases target_field base_branch verify_script_pairs verify_script_observed; do
          command -v "$kd_f" >/dev/null 2>&1 || kd_refuse "run.sh 에 $kd_f 가 없습니다"
        done
        MANIFEST="$KD_PK"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
        kd_pk_src=1
      fi
      kd_pk_why=$(kd_pk_script_reason "$kd_pk_shape")
      if [ -z "$kd_pk_why" ]; then
        printf '맞음\t스크립트 %s\t%s\n' "${kd_pk_kind#근거 실행 }" "$kd_pk_shape"
      else
        printf '어긋남\t스크립트 %s\t%s\t%s\n' "${kd_pk_kind#근거 실행 }" "$kd_pk_shape" "$kd_pk_why"
      fi
    done
  } || exit $?
  exit 0
fi

if [ "$KD_FC_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ "$KD_PC_GIVEN" = "0" ] && [ "$KD_PA_GIVEN" = "0" ] && [ "$KD_DIG_GIVEN" = "0" ] && [ -z "$KD_KAT$KD_XSHA$KD_NOW$KD_PC_CONFIRMED$KD_PC_RELEASED" ] && [ "$KD_AUTO" = "0" ] \
    && [ "$KD_AC_GIVEN" = "0" ] && [ -z "$KD_WT" ] \
    || kd_usage "--failover-candidates 는 다른 인자와 함께 쓰지 않습니다"
  command -v jq >/dev/null 2>&1 || kd_refuse "jq 가 없어 레인 인벤토리를 읽을 수 없습니다"
  kd_fc_inv="${XDG_CONFIG_HOME:-$HOME/.config}/cc-lane/accounts.json"
  # The whole answer is held before anything prints, so a file that fails
  # part-way yields no candidate at all rather than some.
  kd_fc_out=$(jq -er '
      .accounts as $a | ($a | type == "array") or error("accounts")
      | $a[]
      | select(.unattended == "enabled"
               and (.interactive_reserved != true) and (.publish_only != true)
               and ((.id | type) == "string") and (.id | test("^[a-z0-9-]+$")))
      | "후보\t" + .id' "$kd_fc_inv" 2>/dev/null); kd_fc_rc=$?
  # jq -e answers 4 on no output at all: an inventory with no such account is a
  # valid answer of no candidates; anything else is a file that did not read.
  case "$kd_fc_rc" in
    0|4) ;;
    *) kd_refuse "레인 인벤토리를 읽을 수 없습니다: $kd_fc_inv" ;;
  esac
  [ -z "$kd_fc_out" ] || printf '%s\n' "$kd_fc_out"
  exit 0
fi

if [ "$KD_PC_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ "$KD_DIG_GIVEN" = "0" ] && [ -z "$KD_KAT$KD_XSHA$KD_NOW" ] && [ "$KD_AUTO" = "0" ] \
    && [ "$KD_AC_GIVEN" = "0" ] && [ -z "$KD_WT" ] \
    || kd_usage "--plugin-candidates 는 다른 인자와 함께 쓰지 않습니다"
  command -v jq >/dev/null 2>&1 || kd_refuse "jq 가 없어 플러그인 기록을 읽을 수 없습니다"
  [ -r "$KD_DIR/plugin-isolation.sh" ] || kd_refuse "plugin-isolation.sh 를 읽을 수 없습니다: $KD_DIR/plugin-isolation.sh"
  # shellcheck disable=SC1091
  . "$KD_DIR/plugin-isolation.sh"
  # The account directories the lane can launch a run under: this session's
  # own, and every account the lane inventory names.
  KD_PC_DIRS=$(pi_kickoff_account_dirs)
  KD_PC_ALLOW=$(pi_allow_keys "$KD_DIR/plugin-allow.seed")
  KD_PC_USER=$(IFS='
'; pi_user_keys $KD_PC_DIRS)
  [ -z "$KD_PC_ALLOW" ] || printf '%s\n' "$KD_PC_ALLOW" | awk '{ print "허용\t" $0 }'
  # A default released at 5o is a candidate even where no account holds it.
  KD_PC_KEYS=$(printf '%s\n%s' "$KD_PC_USER" "$KD_PC_RELEASED" | pi_filter_keys)
  # The description is the first line of the plugin's own manifest, read from
  # the install path the account's install record names; `-` when none reads.
  printf '%s\n' "$KD_PC_KEYS" | while IFS= read -r kd_pc_key; do
    [ -n "$kd_pc_key" ] || continue
    printf '%s\n' "$KD_PC_ALLOW" | grep -qxF -- "$kd_pc_key" && continue
    printf '%s' "$KD_PC_CONFIRMED" | grep -qxF -- "$kd_pc_key" && continue
    if printf '%s' "$KD_PC_RELEASED" | grep -qxF -- "$kd_pc_key"; then
      printf '후보\t%s\t%s\n' "$kd_pc_key" '킥오프 기본값'
      continue
    fi
    kd_pc_desc=''
    kd_pc_ifs=$IFS; IFS='
'
    for kd_pc_d in $KD_PC_DIRS; do
      [ -z "$kd_pc_desc" ] || break
      kd_pc_path=$(jq -r --arg k "$kd_pc_key" \
        '.plugins[$k] // empty | if type == "array" then .[0].installPath else .installPath end // empty' \
        "$kd_pc_d/plugins/installed_plugins.json" 2>/dev/null) || kd_pc_path=''
      [ -n "$kd_pc_path" ] || continue
      kd_pc_desc=$(jq -r '.description // empty' "$kd_pc_path/.claude-plugin/plugin.json" 2>/dev/null \
        | head -n 1 | tr '\t' ' ') || kd_pc_desc=''
    done
    IFS=$kd_pc_ifs
    printf '후보\t%s\t%s\n' "$kd_pc_key" "${kd_pc_desc:--}"
  done
  exit 0
fi
[ -z "$KD_PC_CONFIRMED$KD_PC_RELEASED" ] || kd_usage "--confirmed·--released 는 --plugin-candidates 와 함께만 씁니다"

if [ "$KD_PA_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ "$KD_DIG_GIVEN" = "0" ] && [ -z "$KD_KAT$KD_XSHA$KD_NOW" ] && [ "$KD_AUTO" = "0" ] \
    && [ "$KD_AC_GIVEN" = "0" ] && [ -z "$KD_WT" ] \
    || kd_usage "--preauth-candidates 는 다른 인자와 함께 쓰지 않습니다"
  [ -d "$KD_PA" ] || kd_usage "--preauth-candidates 의 작업 트리가 디렉터리가 아닙니다: '$KD_PA'"
  # The tracked files of the target's worktree are the only evidence: a trace
  # that is not committed is not one the run's worktree will hold.
  KD_PA_FILES=$(cd "$KD_PA" && git ls-files 2>/dev/null) \
    || kd_refuse "작업 트리의 추적 파일을 읽지 못했습니다: $KD_PA"
  kd_pa_first() {
    # kd_pa_first <awk regex on the path> — the first tracked path matching it.
    printf '%s\n' "$KD_PA_FILES" | awk -v re="$1" '$0 ~ re { print; exit }'
  }
  kd_pa_emit() { printf '후보\t%s\t%s\n' "$1" "$2"; }
  # This mode returns before run.sh is sourced, so the reserved value is spelled
  # here; the manifest check (`PREAUTH_DEVICE_PAIR` in run.sh) is what accepts it.
  PREAUTH_DEVICE_PAIR='기기 정리'
  # Build wrappers: the runner row the opaque repair line prints for a script
  # the manifest does not name — the runner with its script operand.
  # A wrapper at the root is spelled `./<name>`: bash looks a script word with
  # no slash up on PATH before the working directory, and the matcher compares
  # the operand word as written, so the row, the clause's `근거 실행` and the
  # argv a shift runs all take this one spelling.
  for kd_pa_w in gradlew mvnw; do
    kd_pa_p=$(kd_pa_first "(^|/)$kd_pa_w\$")
    [ -n "$kd_pa_p" ] || continue
    case "$kd_pa_p" in */*) kd_pa_s="$kd_pa_p" ;; *) kd_pa_s="./$kd_pa_p" ;; esac
    kd_pa_emit "형태=bash $kd_pa_s | 사유=레포에 $kd_pa_p 가 있어 빌드가 이 러너를 부른다" "$kd_pa_p"
  done
  # Lockfiles at the root: the preparation command each one implies. These are
  # not `사전 인가` rows to propose at 5p; the kickoff asks them after 5x, for
  # the targets' `실행 준비`. Each form reaches past its first non-option
  # operand, so the matcher reads a row of it as complete.
  for kd_pa_l in package-lock.json yarn.lock pnpm-lock.yaml; do
    printf '%s\n' "$KD_PA_FILES" | grep -qxF -- "$kd_pa_l" || continue
    case "$kd_pa_l" in
      package-lock.json) kd_pa_f='npm ci --no-audit' ;;
      yarn.lock) kd_pa_f='yarn install --frozen-lockfile' ;;
      pnpm-lock.yaml) kd_pa_f='pnpm install --frozen-lockfile' ;;
    esac
    printf '준비후보\t%s\t%s\n' "$kd_pa_f" "$kd_pa_l"
  done
  # Xcode: the simulator lifecycle and the build and test of a simulator
  # destination, both under the device cleanup.
  kd_pa_p=$(printf '%s\n' "$KD_PA_FILES" \
    | awk 'match($0, /\.(xcodeproj|xcworkspace)\//) { print substr($0, 1, RSTART + RLENGTH - 2); exit }')
  if [ -n "$kd_pa_p" ]; then
    kd_pa_emit "형태=xcrun simctl | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=$PREAUTH_DEVICE_PAIR | 사유=레포에 $kd_pa_p 가 있어 시뮬레이터 수명주기가 필요하다" "$kd_pa_p"
    kd_pa_emit "형태=xcodebuild | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=$PREAUTH_DEVICE_PAIR | 사유=같은 흔적 — 시뮬레이터 목적지의 빌드·시험" "$kd_pa_p"
  fi
  # Android: a Gradle build file that applies the application plugin.
  kd_pa_p=''
  while IFS= read -r kd_pa_f; do
    [ -n "$kd_pa_f" ] || continue
    if grep -q 'com\.android\.application' "$KD_PA/$kd_pa_f" 2>/dev/null; then
      kd_pa_p="$kd_pa_f"; break
    fi
  done <<EOF
$(printf '%s\n' "$KD_PA_FILES" | awk '/(^|\/)build\.gradle(\.kts)?$/')
EOF
  if [ -n "$kd_pa_p" ]; then
    kd_pa_emit "형태=emulator -avd | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=$PREAUTH_DEVICE_PAIR | 사유=레포에 $kd_pa_p 이 있어 에뮬레이터가 필요하다" "$kd_pa_p"
    kd_pa_emit "형태=avdmanager | 표면=트리밖쓰기 | 도달=기기전역 | 짝 정리=$PREAUTH_DEVICE_PAIR | 사유=같은 흔적 — AVD 만들기·지우기" "$kd_pa_p"
    kd_pa_emit "형태=adb | 표면=트리밖쓰기 | 도달=기기전역 | 사유=같은 흔적 — 에뮬레이터 대상 설치·실행" "$kd_pa_p"
  fi
  # Maestro: a flow directory.
  kd_pa_p=$(printf '%s\n' "$KD_PA_FILES" \
    | awk 'match($0, /(^|\/)\.maestro\//) { print substr($0, 1, RSTART + RLENGTH - 2); exit }')
  if [ -n "$kd_pa_p" ]; then
    kd_pa_emit "형태=maestro | 표면=트리밖쓰기 | 도달=기기전역 | 사유=레포에 $kd_pa_p 흐름이 있다" "$kd_pa_p"
  fi
  exit 0
fi

if [ "$KD_APS_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ -z "$KD_KAT$KD_XSHA" ] \
    && [ "$KD_AC_GIVEN" = "0" ] && [ -z "$KD_WT" ] \
    || kd_usage "--apply-probe-sha 는 --alias 말고 다른 인자와 함께 쓰지 않습니다"
fi
if [ "$KD_DIG_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ -z "$KD_KAT$KD_XSHA$KD_NOW" ] && [ "$KD_AUTO" = "0" ] \
    && [ "$KD_AC_GIVEN" = "0" ] && [ -z "$KD_WT" ] \
    || kd_usage "--digests 는 다른 인자와 함께 쓰지 않습니다"
fi
if [ "$KD_AC_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    && [ "$KD_RESOLVE_GIVEN" = "0" ] && [ "$KD_CARRY_GIVEN" = "0" ] && [ "$KD_APS_GIVEN" = "0" ] \
    && [ "$KD_DIG_GIVEN" = "0" ] && [ -z "$KD_KAT$KD_XSHA$KD_NOW" ] && [ "$KD_AUTO" = "0" ] \
    || kd_usage "--apply-check 는 --worktree·--expect-entry 말고 다른 인자와 함께 쓰지 않습니다"
  [ -n "$KD_WT" ] || kd_usage "--apply-check 에는 --worktree 가 필요합니다"
elif [ -n "$KD_WT" ] && [ "$KD_ME_GIVEN" = "0" ]; then
  kd_usage "--worktree 는 --apply-check 또는 --measure-entry 와 함께만 씁니다"
fi
if [ "$KD_CHECK_GIVEN" = "1" ] && [ "$KD_RESOLVE_GIVEN" = "1" ]; then
  kd_usage "--check-deadline 과 --resolve-deadline 은 함께 쓰지 않습니다"
fi
if [ "$KD_CARRY_GIVEN" = "1" ] && [ "$KD_RESOLVE_GIVEN" = "1" ]; then
  kd_usage "--carry 와 --resolve-deadline 은 함께 쓰지 않습니다"
fi
if [ "$KD_AUTO" = "1" ] && [ "$KD_CARRY_GIVEN" = "0" ]; then
  kd_usage "--auto 는 --carry 와 함께만 씁니다"
fi
if [ "$KD_CARRY_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] && [ "$KD_CHECK_GIVEN" = "0" ] \
    || kd_usage "--carry 는 --target·--apply-actor·--check-deadline 과 함께 쓰지 않습니다 — 대상과 적용 주체는 이전 매니페스트에서 읽습니다"
  [ -n "$KD_KAT" ] || kd_usage "--carry 에는 --kickoff-at 이 필요합니다"
  [ -n "$KD_XSHA" ] || kd_usage "--carry 에는 --expect-sha256 이 필요합니다"
elif [ "$KD_APS_GIVEN" = "1" ] || [ "$KD_DIG_GIVEN" = "1" ] || [ "$KD_DN_GIVEN" = "1" ] \
     || [ "$KD_AC_GIVEN" = "1" ] || [ "$KD_ME_GIVEN" = "1" ]; then
  :
elif [ -n "$KD_KAT$KD_XSHA" ]; then
  kd_usage "--kickoff-at·--expect-sha256 은 --carry 와 함께만 씁니다"
elif [ "$KD_CHECK_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] \
    || kd_usage "--check-deadline 은 --target·--apply-actor 와 함께 쓰지 않습니다"
elif [ "$KD_RESOLVE_GIVEN" = "1" ]; then
  [ "$KD_NT" -eq 0 ] && [ "$KD_AA_GIVEN" = "0" ] \
    || kd_usage "--resolve-deadline 은 --target·--apply-actor 와 함께 쓰지 않습니다"
else
  [ "$KD_NT" -gt 0 ] || kd_usage "--target 이 하나 이상 필요합니다"
fi

command -v jq >/dev/null 2>&1 || kd_refuse "jq 가 없어 시각을 계산할 수 없습니다"
if [ -z "$KD_NOW" ]; then
  KD_NOW=$(jq -n 'now | floor' 2>/dev/null) || KD_NOW=''
  case "$KD_NOW" in
    ''|*[!0-9]*) kd_refuse "지금 시각을 읽지 못했습니다" ;;
  esac
fi

# ---------------------------------------------------------------------------
# Time — the resolver is sourced, never copied, so a carried deadline is
# computed with the arithmetic the kickoff used.
# ---------------------------------------------------------------------------
[ -r "$KD_DIR/deadline-resolve.sh" ] || kd_refuse "deadline-resolve.sh 를 읽을 수 없습니다: $KD_DIR/deadline-resolve.sh"
# shellcheck disable=SC1091
. "$KD_DIR/deadline-resolve.sh"

# kd_deadline <value> — prints `ok<TAB><absolute><TAB><상대|절대><TAB><length>`
# or `<사유 토큰><TAB><사유 문면>`; <length> is the resolved deadline minus now.
kd_deadline() { dr_resolve "$1" "$KD_NOW"; }

# ---------------------------------------------------------------------------
# --deadline-notice — what the home target's own ledgers measured for a plan of
# this shape and a deadline of this length. It observes and never claims a
# cause: whether an audit stage is why a run ran out of time cannot be told from
# the ledgers.
# ---------------------------------------------------------------------------
# ISO 8601 (`Z` or `±HH:MM`) to epoch seconds by days-from-civil arithmetic
# inside awk, so no `date` process is started per file or value; -1 when the
# text does not read. `fld` is `rk_end_field`'s reading of a ` | ` row.
KD_DN_AWK_LIB='
function ep(s,   y, mo, d, h, mi, se, r, off, sg, yy, era, yoe, mp, doy, doe, days) {
  if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) return -1
  y = substr(s, 1, 4) + 0; mo = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
  h = substr(s, 12, 2) + 0; mi = substr(s, 15, 2) + 0; se = substr(s, 18, 2) + 0
  r = substr(s, 20); off = 0
  if (r ~ /^[+-][0-9][0-9]:[0-9][0-9]/) { sg = (substr(r, 1, 1) == "-") ? -1 : 1; off = sg * (substr(r, 2, 2) * 3600 + substr(r, 5, 2) * 60) }
  else if (substr(r, 1, 1) != "Z") return -1
  yy = y - (mo <= 2 ? 1 : 0); era = int(yy / 400); yoe = yy - era * 400
  mp = (mo + 9) % 12; doy = int((153 * mp + 2) / 5) + d - 1
  doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
  days = era * 146097 + doe - 719468
  return days * 86400 + h * 3600 + mi * 60 + se - off
}
function fld(line, k,   n, f, i, s) {
  n = split(line, f, / \| /)
  for (i = 2; i <= n; i++) { s = f[i]; sub(/[[:space:]]+$/, "", s); if (index(s, k "=") == 1) return substr(s, length(k) + 2) }
  return ""
}
'
if [ "$KD_DN_GIVEN" = "1" ]; then
  kd_dn_r=$(kd_deadline "$KD_DN_DEADLINE")
  kd_dn_len=''
  if [ "$(printf '%s\n' "$kd_dn_r" | cut -f1)" = "ok" ]; then
    kd_dn_len=$(dr_duration_seconds "$(printf '%s\n' "$kd_dn_r" | cut -f4)") || kd_dn_len=''
  fi
  case "$kd_dn_len" in
    ''|*[!0-9]*|0) kd_usage "--deadline 을 마감 길이로 풀지 못했습니다: '$KD_DN_DEADLINE'" ;;
  esac
  # The shape is the one axis: whether the plan holds a design-audit step.
  kd_dn_audit=$(printf '%s\n' "$KD_DN_SKILLS" | awk -F',' '
    { for (i = 1; i <= NF; i++) { s = $i; gsub(/^[ \t]+|[ \t]+$/, "", s); if (s == "design-audit") { print 1; exit } } }')
  if [ "$kd_dn_audit" = "1" ]; then kd_dn_shape='감사 단계가 든 계획'; else kd_dn_shape='감사 단계가 없는 계획'; kd_dn_audit=0; fi
  printf '형태\t%s\n' "$kd_dn_shape"
  kd_dn_why=''
  if [ ! -d "$KD_DN_LEDGER" ]; then
    kd_dn_why="원장 디렉터리가 없습니다: $KD_DN_LEDGER"
  elif [ ! -r "$KD_DN_LEDGER" ] || [ ! -x "$KD_DN_LEDGER" ]; then
    kd_dn_why="원장 디렉터리를 읽을 수 없습니다: $KD_DN_LEDGER"
  fi
  set --
  if [ -z "$kd_dn_why" ]; then
    for kd_dn_f in "${KD_DN_LEDGER%/}"/*.plan.md; do
      [ -f "$kd_dn_f" ] && [ -r "$kd_dn_f" ] && set -- "$@" "$kd_dn_f"
    done
    [ $# -gt 0 ] || kd_dn_why="원장 디렉터리에 매니페스트가 없습니다: $KD_DN_LEDGER"
  fi
  if [ -n "$kd_dn_why" ]; then
    printf '표본 부족\t원장을 읽지 못해 재지 못했습니다 — %s\n' "$kd_dn_why"
    exit 0
  fi
  # Every manifest, one line each: <id> <kickoff epoch> <deadline epoch>
  # <audit 0|1> <the run it carries on from>. A manifest whose kickoff or
  # deadline does not read as a time is left out.
  kd_dn_tab=$(LC_ALL=C awk "$KD_DN_AWK_LIB"'
    function emit() { if (id != "" && k >= 0 && d >= 0) printf "%s\t%d\t%d\t%d\t%s\n", id, k, d, a, pv }
    FNR == 1 { emit(); id = FILENAME; sub(/.*\//, "", id); sub(/\.plan\.md$/, "", id); k = -1; d = -1; a = 0; pv = ""; sec = "" }
    /^## / { sec = $0; sub(/[[:space:]]+$/, "", sec); next }
    index($0, "**킥오프 일시**: ") == 1 { if (k < 0) k = ep(substr($0, length("**킥오프 일시**: ") + 1)); next }
    index($0, "**벽시계 마감**: ") == 1 { if (d < 0) d = ep(substr($0, length("**벽시계 마감**: ") + 1)); next }
    index($0, "- `사전 인가` | 이어받은 런=") == 1 { if (pv == "") pv = fld($0, "이어받은 런"); next }
    sec == "## 실행 계획" && $0 ~ /"skill": *"design-audit"/ { a = 1 }
    END { emit() }' "$@" 2>/dev/null); kd_dn_rc=$?
  if [ "$kd_dn_rc" -ne 0 ]; then
    printf '표본 부족\t원장을 읽지 못해 재지 못했습니다 — 매니페스트를 집계하지 못했습니다\n'
    exit 0
  fi
  # Only the ledgers of runs kicked off in the last 30 days are opened, so the
  # cost of a call grows with the window, not with every run ever kept.
  set -- /dev/null
  while IFS= read -r kd_dn_id; do
    [ -n "$kd_dn_id" ] || continue
    kd_dn_f="${KD_DN_LEDGER%/}/$kd_dn_id.md"
    [ -f "$kd_dn_f" ] && [ -r "$kd_dn_f" ] && set -- "$@" "$kd_dn_f"
  done <<EOF
$(printf '%s\n' "$kd_dn_tab" | awk -F'\t' -v now="$KD_NOW" 'NF >= 4 && $2 <= now && now - $2 <= 2592000 { print $1 }')
EOF
  KD_DN_TABLE="$kd_dn_tab" LC_ALL=C awk -v NOW="$KD_NOW" -v L="$kd_dn_len" -v CUR="$kd_dn_audit" \
      -v SHAPE="$kd_dn_shape" "$KD_DN_AWK_LIB"'
    function fmt(x,   v) { v = sprintf("%.1f", x); sub(/\.0$/, "", v); return v }
    BEGIN {
      nr = split(ENVIRON["KD_DN_TABLE"], R, "\n")
      for (i = 1; i <= nr; i++) {
        if (split(R[i], f, "\t") < 4) continue
        K[f[1]] = f[2] + 0; D[f[1]] = f[3] + 0; A[f[1]] = f[4] + 0; P[f[1]] = f[5]
      }
    }
    FNR == 1 { id = FILENAME; sub(/.*\//, "", id); sub(/\.md$/, "", id); endseen = 0 }
    # The end row is the one rk_end_select picks: the first `자율 승인` row with
    # 결정=종료, or `blocked` row with 스코프=run, that carries a 재킥 원인 — a
    # `blocked` row whose cause is 대상미선언 or 슬라이싱 is passed over.
    !endseen && ((index($0, "- `자율 승인` | ") == 1 && index($0, " | 결정=종료 | ") > 0) ||
                 (index($0, "- `blocked` | ") == 1 && index($0, " | 스코프=run | ") > 0)) {
      v = fld($0, "재킥 원인"); if (v == "") next
      if (index($0, "- `blocked` | ") == 1 && (v == "대상미선언" || v == "슬라이싱")) next
      endseen = 1; cl = fld($0, "종료 부류")
      C[id] = (cl == "완료") ? "완료" : (v == "마감") ? "마감" : "기타"
      next
    }
    # The end row has no time of its own: the first 기록 시각 after it is when
    # the run ended.
    endseen && !(id in E) && index($0, "기록 시각=") > 0 { t = ep(fld($0, "기록 시각")); if (t >= 0) E[id] = t }
    END {
      n = 0; m = 0; k = 0
      for (id in C) {
        if (!(id in K) || A[id] != CUR) continue
        if (C[id] != "완료" && C[id] != "마감") continue
        len = D[id] - K[id]
        if (8 * len < 7 * L || 8 * len > 9 * L) continue
        n++; if (C[id] == "마감") m++
      }
      # The time to completion runs from the kickoff of the chain root, found
      # through 이어받은 런 at most ten steps back while a manifest exists, and
      # the root manifest gives the shape.
      for (id in C) {
        if (C[id] != "완료" || !(id in E) || !(id in K)) continue
        r = id
        for (s = 0; s < 10; s++) { p = P[r]; if (p == "" || !(p in K)) break; r = p }
        if (A[r] != CUR) continue
        t = E[id] - K[r]; if (t < 0) continue
        V[++k] = t
      }
      for (i = 2; i <= k; i++) { x = V[i]; for (j = i - 1; j >= 1 && V[j] > x; j--) V[j + 1] = V[j]; V[j + 1] = x }
      lo = fmt(7 * L / 8 / 3600); hi = fmt(9 * L / 8 / 3600)
      if (n < 20) {
        printf "표본 부족\t같은 형태 런이 부족해 재지 못했습니다 — 지난 30일 %s·마감 길이 %s~%s시간으로 끝난 런 %d건(하한 20건)\n", SHAPE, lo, hi, n
        exit
      }
      s1 = sprintf("지난 30일 이 레포 원장에서 %s으로 마감 길이 %s~%s시간에 킥오프해 끝난 런 %d건 중 %d건(%d%%)이 마감으로 끝났습니다.", SHAPE, lo, hi, n, m, int(100 * m / n + 0.5))
      if (k < 20) {
        printf "고지\t%s 같은 형태로 완료한 런이 %d건뿐이라 완료 소요는 재지 못했습니다(하한 20건)\n", s1, k
        exit
      }
      h50 = V[int((k + 1) / 2)]; h90 = V[int((9 * k + 9) / 10)]
      printf "고지\t%s 같은 형태로 완료한 런 %d건의 소요(재킥오프로 이어 간 시간 포함)는 중앙값 %.1f시간, 상위 10%% %.1f시간입니다\n", s1, k, h50 / 3600, h90 / 3600
      nh = int((h90 + 3599) / 3600)
      if (nh * 3600 > L) printf "긴 마감\t+%dh\t같은 형태로 완료한 런의 소요 상위 10%%\n", nh
    }' "$@" 2>/dev/null \
    || printf '표본 부족\t원장을 읽지 못해 재지 못했습니다 — 원장을 집계하지 못했습니다\n'
  exit 0
fi

if [ "$KD_RESOLVE_GIVEN" = "1" ]; then
  printf '%s\n' "$(kd_deadline "$KD_RESOLVE")"
  exit 0
fi

if [ "$KD_CHECK_GIVEN" = "1" ]; then
  printf '%s\n' "$KD_CHECK" | grep -E "$KD_ABS_RE" >/dev/null \
    || kd_usage "절대 마감 형태(YYYY-MM-DDTHH:MM:SS±HH:MM)가 아닙니다: '$KD_CHECK'"
  KD_E=$(dr_abs_epoch "$KD_CHECK") || KD_E=''
  case "$KD_E" in
    ''|*[!0-9-]*) kd_usage "절대 마감을 시각으로 읽지 못했습니다: '$KD_CHECK'" ;;
  esac
  if [ "$KD_E" -le "$KD_NOW" ]; then printf '지남\n'; else printf '남음\n'; fi
  exit 0
fi

# ---------------------------------------------------------------------------
# Vocabulary — sourced from the driver, never copied. The definitions-only seam
# loads the constants and functions and returns before any pipeline runs; the
# strict modes it imports are dropped right after.
# ---------------------------------------------------------------------------
[ -r "$KD_DIR/run.sh" ] || kd_refuse "run.sh 를 읽을 수 없습니다: $KD_DIR/run.sh"
# shellcheck disable=SC1091
CC_ORCH_SOURCE_ONLY=1 . "$KD_DIR/run.sh" >/dev/null 2>&1 || kd_refuse "run.sh 를 들여오지 못했습니다"
set +e +u
set +o pipefail
if [ -z "${CUTPOINTS:-}" ] || [ -z "${REVIEW_POLICIES:-}" ] \
   || [ -z "${JUDGMENT_CLASSES:-}" ] || [ -z "${JUDGMENT_CLASSES_FORBIDDEN:-}" ]; then
  kd_refuse "run.sh 에서 어휘를 읽지 못했습니다"
fi
for kd_f in cutpoint_index cutpoint_token manifest_id_element_reason; do
  command -v "$kd_f" >/dev/null 2>&1 || kd_refuse "run.sh 에 $kd_f 가 없습니다"
done
# The runner names come from the one line the pre-authorization matcher reads.
KD_RUNNERS=$(awk -F'"' '/^runners="/ { print $2; exit }' "$KD_DIR/rules/사전-인가-대조.sh" 2>/dev/null)
[ -n "$(printf '%s' "$KD_RUNNERS" | tr -d ' ')" ] || kd_refuse "사전 인가 대조기에서 러너 목록을 읽지 못했습니다"

# ---------------------------------------------------------------------------
# `--apply-probe-sha` — the hash of the draft's probe and the manifest check's
# verdict on its `적용 프로브 코드` row, from the driver's own functions. Read
# from a private copy so the hash and the check measure the same bytes.
# ---------------------------------------------------------------------------
if [ "$KD_APS_GIVEN" = "1" ]; then
  for kd_f in target_aliases manifest_row_fields manifest_apply_code_rows apply_manifest_form \
              apply_manifest_value apply_deploy_aliases apply_rows_of apply_unquote apply_probe_sha \
              apply_code_row_check; do
    command -v "$kd_f" >/dev/null 2>&1 || kd_refuse "run.sh 에 $kd_f 가 없습니다"
  done
  [ -r "$KD_APS" ] && [ ! -d "$KD_APS" ] || kd_refuse "매니페스트 초안을 읽을 수 없습니다: $KD_APS"
  KD_COPY=$(mktemp "${TMPDIR:-/tmp}/cc-kickoff-aps.XXXXXX" 2>/dev/null) || kd_refuse "개인 사본을 만들지 못했습니다"
  trap 'rm -f "$KD_COPY"' EXIT
  cat -- "$KD_APS" > "$KD_COPY" 2>/dev/null || kd_refuse "매니페스트 초안을 개인 사본으로 옮기지 못했습니다"
  MANIFEST="$KD_COPY"
  if [ -n "$KD_ALIAS" ]; then
    target_aliases | grep -qxF -- "$KD_ALIAS" \
      || kd_refuse "--alias 가 초안 ## 대상 의 별칭이 아닙니다: $KD_ALIAS"
  fi
  # The alias whose code row is judged. A row that names no target belongs to no
  # alias, so in the per-target form it is judged first, as the empty alias the
  # manifest check refuses.
  kd_aps_al="$KD_ALIAS"
  case "$(apply_manifest_form)" in
    한줄) kd_aps_al='' ;;
    대상별)
      if [ -z "$KD_ALIAS" ]; then
        kd_aps_d=$(apply_deploy_aliases | paste -sd, - | sed 's/,/, /g')
        kd_refuse "적용 프로브가 대상별입니다 — --alias <별칭> 으로 대상을 지정하십시오 (절단점이 배포인 대상: ${kd_aps_d:-없음})"
      fi
      apply_manifest_value "$KD_ALIAS" '적용 프로브' >/dev/null \
        || kd_refuse "초안에 적용 프로브@$KD_ALIAS 값이 없습니다: $KD_APS"
      while IFS= read -r kd_r; do
        [ -z "$kd_r" ] || [ -n "$(manifest_row_fields "$kd_r" '대상' 1)" ] || kd_aps_al=''
      done <<EOF
$(manifest_apply_code_rows)
EOF
      ;;
    *) kd_refuse "초안의 적용 지점과 적용 프로브 가운데 한 줄만 $APPLY_PER_TARGET 입니다: $KD_APS" ;;
  esac
  printf '프로브\t%s\n' "$(apply_probe_sha "$(apply_unquote "$(apply_manifest_value "$KD_ALIAS" '적용 프로브')")")"
  if kd_rows=$(apply_rows_of manifest_apply_code_rows "$kd_aps_al") && [ -z "$kd_rows" ]; then
    printf '행\t없음\n'
  elif kd_err=$( (apply_code_row_check "$kd_aps_al") 2>&1 >/dev/null ); then
    printf '행\t맞음\n'
  else
    printf '행\t거부\t%s\n' "$(printf '%s' "${kd_err#*\[run\]\[stop\] }" | LC_ALL=C tr '\001-\037\177' ' ')"
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# `--digests` — the two digests the manifest check recomputes at entry, by the
# same serializations and the same hash, read from a private copy so both are
# measured on one set of bytes. `MANIFEST` is set only after the driver was
# sourced: sourcing resets it to empty. The memo is cleared so every reader
# opens the copy.
# ---------------------------------------------------------------------------
if [ "$KD_DIG_GIVEN" = "1" ]; then
  for kd_f in canonical_targets binding_set_bytes; do
    command -v "$kd_f" >/dev/null 2>&1 || kd_refuse "run.sh 에 $kd_f 가 없습니다"
  done
  [ -r "$KD_DIG" ] && [ ! -d "$KD_DIG" ] || kd_refuse "매니페스트 초안을 읽을 수 없습니다: $KD_DIG"
  KD_COPY=$(mktemp "${TMPDIR:-/tmp}/cc-kickoff-dig.XXXXXX" 2>/dev/null) || kd_refuse "개인 사본을 만들지 못했습니다"
  trap 'rm -f "$KD_COPY"' EXIT
  cat -- "$KD_DIG" > "$KD_COPY" 2>/dev/null || kd_refuse "매니페스트 초안을 개인 사본으로 옮기지 못했습니다"
  MANIFEST="$KD_COPY"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
  grep -q 'cc-run-manifest v1' "$KD_COPY" </dev/null \
    || kd_refuse "매니페스트 초안에 cc-run-manifest v1 종류 표지가 없습니다: $KD_DIG"
  [ -n "$(canonical_targets)" ] || kd_refuse "매니페스트 초안에 대상 행이 없습니다: $KD_DIG"
  kd_tdig=$(canonical_targets | shasum -a 256 | cut -d' ' -f1)
  kd_bdig=$(binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
  printf '%s\n' "$kd_tdig" | grep -E '^[0-9a-f]{64}$' >/dev/null \
    || kd_refuse "대상 맵 다이제스트를 계산하지 못했습니다"
  printf '%s\n' "$kd_bdig" | grep -E '^[0-9a-f]{64}$' >/dev/null \
    || kd_refuse "구속 다이제스트를 계산하지 못했습니다"
  printf '대상 맵 다이제스트\t%s\n구속 다이제스트\t%s\n' "$kd_tdig" "$kd_bdig"
  exit 0
fi

# ---------------------------------------------------------------------------
# `--apply-check` — the apply command's check and the probe, run once each in a
# temporary worktree of the target's base tip, by the functions the night's
# apply uses: the same verify-script staging, the same check, the same timed
# runner and the same exit-code mapping. The draft is read from a private copy,
# so the hashes in the row and the strings that ran are one set of bytes. The
# whole answer is held until the end, so a refusal prints nothing on stdout.
#
# The tree is prepared by two functions `--measure-entry` shares, so the entry
# script it measures is the file the check would run: `kd_tree_target` copies
# the draft and picks the target row and the base ref, `kd_tree_make` checks
# that ref out in a temporary worktree and stages the verify scripts. Both
# refuse (3) on the spot, and the cleanup trap removes the tree on every way out.
# ---------------------------------------------------------------------------
KD_COPY=''; KD_AC_TREE=''; KD_SRC_COPY=''
kd_ac_cleanup() {
  if [ -n "$KD_AC_TREE" ]; then
    ( cd "$kd_ac_main" && git worktree remove --force "$KD_AC_TREE" ) >/dev/null 2>&1
    rm -rf "$KD_AC_TREE" 2>/dev/null
    ( cd "$kd_ac_main" && git worktree prune ) >/dev/null 2>&1
  fi
  [ -z "$KD_COPY" ] || rm -f "$KD_COPY"
  [ -z "$KD_SRC_COPY" ] || rm -f "$KD_SRC_COPY"
}

# kd_tree_target <draft> — the draft's private copy as MANIFEST, and the target
# (`kd_ac_main`, `kd_ac_al`, `kd_ac_base`, `kd_ac_ref`) whose main worktree is
# --worktree.
kd_tree_target() {
  [ -r "$1" ] && [ ! -d "$1" ] || kd_refuse "매니페스트 초안을 읽을 수 없습니다: $1"
  kd_ac_main=$(cd "$KD_WT" 2>/dev/null && pwd -P) || kd_refuse "--worktree 를 열 수 없습니다: $KD_WT"
  KD_COPY=$(mktemp "${TMPDIR:-/tmp}/cc-kickoff-ac.XXXXXX" 2>/dev/null) || { KD_COPY=''; kd_refuse "개인 사본을 만들지 못했습니다"; }
  KD_AC_TREE=''
  # The temporary worktree goes on every way out, an interrupt included; the
  # log directory stays, for the person to open the files the output names.
  trap 'kd_ac_cleanup' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  cat -- "$1" > "$KD_COPY" 2>/dev/null || kd_refuse "매니페스트 초안을 개인 사본으로 옮기지 못했습니다"
  MANIFEST="$KD_COPY"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
  # The target is the one `## 대상` row whose main worktree is --worktree, both
  # resolved to their real paths.
  kd_ac_al=''; kd_ac_base=''
  while IFS= read -r kd_ac_row; do
    [ -n "$kd_ac_row" ] || continue
    kd_ac_w=$(manifest_row_fields "$kd_ac_row" '메인 워크트리' | head -1)
    [ -n "$kd_ac_w" ] || continue
    kd_ac_w=$(cd "$kd_ac_w" 2>/dev/null && pwd -P) || continue
    [ "$kd_ac_w" = "$kd_ac_main" ] || continue
    kd_ac_al=$(manifest_row_fields "$kd_ac_row" '별칭' | head -1)
    kd_ac_base=$(manifest_row_fields "$kd_ac_row" '베이스 브랜치' | head -1)
    break
  done <<EOF
$(manifest_targets)
EOF
  [ -n "$kd_ac_al" ] || kd_refuse "초안 ## 대상 에 메인 워크트리가 --worktree 인 행이 없습니다: $KD_WT"
  # No base branch is not derived from the main worktree's HEAD, as the driver
  # does: that would check whatever the main checkout happens to hold.
  case "$kd_ac_base" in
    ''|'(없음)') kd_refuse "대상 $kd_ac_al 의 베이스 브랜치가 초안에 없어 점검할 트리를 정하지 못했습니다" ;;
  esac
  if ( cd "$kd_ac_main" && git rev-parse --verify --quiet "refs/remotes/origin/$kd_ac_base^{commit}" ) >/dev/null 2>&1; then
    kd_ac_ref="refs/remotes/origin/$kd_ac_base"
  elif ( cd "$kd_ac_main" && git rev-parse --verify --quiet "refs/heads/$kd_ac_base^{commit}" ) >/dev/null 2>&1; then
    kd_ac_ref="refs/heads/$kd_ac_base"
  else
    kd_refuse "대상 $kd_ac_al 에 refs/remotes/origin/$kd_ac_base 도 refs/heads/$kd_ac_base 도 없습니다"
  fi
}

# kd_tree_make — the temporary worktree of `kd_ac_ref` (`KD_AC_TREE`), its HEAD
# (`kd_ac_head`), and the target's verify scripts staged into it as the night
# stages them.
kd_tree_make() {
  KD_AC_TREE=$(mktemp -d "${TMPDIR:-/tmp}/cc-apply-check-tree.XXXXXX" 2>/dev/null) \
    || { KD_AC_TREE=''; kd_refuse "임시 워크트리 자리를 만들지 못했습니다"; }
  ( cd "$kd_ac_main" && git worktree add --detach "$KD_AC_TREE" "$kd_ac_ref" ) >/dev/null 2>&1 \
    || kd_refuse "임시 워크트리를 만들지 못했습니다: $kd_ac_ref"
  kd_ac_head=$(cd "$KD_AC_TREE" && git rev-parse --verify HEAD 2>/dev/null) || kd_ac_head=''
  printf '%s\n' "$kd_ac_head" | grep -Eq '^[0-9a-f]{40}$' || kd_refuse "임시 워크트리의 HEAD 를 읽지 못했습니다"
  if ! kd_ac_why=$(apply_verify_scripts_stage "$kd_ac_al" "$KD_AC_TREE" "$kd_ac_head"); then
    kd_refuse "확인 스크립트를 임시 워크트리에 놓지 못해 점검하지 않았습니다 — $kd_ac_why"
  fi
}

if [ "$KD_AC_GIVEN" = "1" ]; then
  for kd_f in manifest_field manifest_targets manifest_row_fields apply_unquote apply_probe_sha \
              apply_manifest_form apply_manifest_value apply_probe_codes apply_verify_scripts_stage apply_check apply_check_value \
              apply_timed_run apply_failure_class; do
    command -v "$kd_f" >/dev/null 2>&1 || kd_refuse "run.sh 에 $kd_f 가 없습니다"
  done
  command -v perl >/dev/null 2>&1 || kd_refuse "perl 이 없어 새 세션과 시간 제한으로 실행할 수 없습니다"
  kd_tree_target "$KD_AC"
  # In the per-target form the two values are the target's own lines.
  kd_ac_at=''
  [ "$(apply_manifest_form)" = "한줄" ] || kd_ac_at="@$kd_ac_al"
  kd_ac_cmd=$(apply_unquote "$(apply_manifest_value "$kd_ac_al" '적용 지점')")
  kd_ac_probe=$(apply_unquote "$(apply_manifest_value "$kd_ac_al" '적용 프로브')")
  [ -n "$kd_ac_cmd" ] || kd_refuse "매니페스트 초안에 적용 지점${kd_ac_at}이 없습니다: $KD_AC"
  [ -n "$kd_ac_probe" ] || kd_refuse "매니페스트 초안에 적용 프로브${kd_ac_at}가 없습니다: $KD_AC"
  kd_tree_make
  kd_ac_log=$(mktemp -d "${TMPDIR:-/tmp}/cc-apply-check.XXXXXX" 2>/dev/null) || kd_refuse "로그 디렉터리를 만들지 못했습니다"
  : > "$kd_ac_log/check.out"; : > "$kd_ac_log/check.err"
  kd_ac_out=$(apply_check "$KD_AC_TREE" "$kd_ac_cmd" kickoff "$kd_ac_log/check" "$KD_XENTRY")
  kd_ac_v=$(apply_check_value "$kd_ac_out" '점검')
  # With --expect-entry, a check that ran no apply command — its entry bytes
  # were not the expected ones, or it stopped on the shape or the marker before
  # comparing them — runs no probe either: the answer is the check's lines (the
  # measured bytes among them on a mismatch), `프로브 실행 안 함`, and where the
  # tree and the (empty) logs are. Without --expect-entry the probe runs as before.
  if [ -n "$KD_XENTRY" ]; then
    case "$kd_ac_v" in
      '진입 불일치'|'꼴 거부'|'표지 없음')
        : > "$kd_ac_log/probe.out"; : > "$kd_ac_log/probe.err"
        printf '%s\n프로브\t실행 안 함\t-\n기준\t%s\n로그\t%s\n프로브 로그\t%s\n' "$kd_ac_out" "$kd_ac_ref" "$kd_ac_log/check.err" "$kd_ac_log/probe.err"
        exit 0 ;;
    esac
  fi
  # The probe: the caller's environment without `CC_APPLY_CHECK`, the three
  # variables the night's probe receives, in a new session with no terminal.
  APPLY_PROBE_ENV=("$APPLY_ENV_RUN_ID=$(manifest_field '런 정체' '런 id')" \
                   "$APPLY_ENV_SEGMENT=kickoff" "$APPLY_ENV_MERGE=$kd_ac_head")
  : > "$kd_ac_log/probe.out"; : > "$kd_ac_log/probe.err"
  kd_ac_pres=$(apply_timed_run "$KD_AC_TREE" "$kd_ac_log/probe" probe-env sh -c "$kd_ac_probe")
  kd_ac_pv='실패'; kd_ac_pc=''; kd_ac_pty=''; kd_ac_pev=''
  case "$kd_ac_pres" in
    'rc '*) kd_ac_pc=${kd_ac_pres#rc } ;;
    timeout) kd_ac_pc='시간 초과'; kd_ac_pty='시간 초과'; kd_ac_pev='시간 제한에 걸렸다 — 입력을 기다렸을 수 있다' ;;
    *) kd_refuse "적용 프로브를 새 세션으로 띄우지 못했습니다 — $kd_ac_pres" ;;
  esac
  if [ -z "$kd_ac_pty" ]; then
    # A mapping row whose probe hash is not the present probe defines no code:
    # the night refuses before its pre-probe on the same row.
    if kd_ac_codes=$(apply_probe_codes "$kd_ac_probe" "$kd_ac_al"); then
      kd_ac_nu=${kd_ac_codes%% *}; kd_ac_ne=${kd_ac_codes#* }
      if [ "$kd_ac_pc" = "$kd_ac_nu" ] || { [ "$kd_ac_ne" != "-" ] && [ "$kd_ac_pc" = "$kd_ac_ne" ]; }; then
        kd_ac_pv='맞음'
      fi
    else
      kd_ac_pty='기타'; kd_ac_pev='적용 프로브 코드 행이 지금 적용 프로브에 묶여 있지 않아 대응을 정하지 못했다'
    fi
    if [ "$kd_ac_pv" = '실패' ] && [ -z "$kd_ac_pty" ]; then
      kd_ac_cls=$(apply_failure_class "$kd_ac_log/probe.err" "$kd_ac_pc")
      kd_ac_pty=${kd_ac_cls%%	*}; kd_ac_pev=${kd_ac_cls#*	}
    fi
  fi
  kd_ac_txt=$(printf '%s\n' "$kd_ac_out" | grep -v '^진입	')
  kd_ac_txt="$kd_ac_txt
$(printf '프로브\t%s\t%s' "$kd_ac_pv" "$kd_ac_pc")"
  if [ "$kd_ac_pv" = '실패' ]; then
    kd_ac_txt="$kd_ac_txt
$(printf '프로브 유형\t%s\n프로브 근거\t%s' "$kd_ac_pty" "$kd_ac_pev")"
  fi
  if [ "$kd_ac_v" = '통과' ] && [ "$kd_ac_pv" = '맞음' ]; then
    kd_ac_entry=$(apply_check_value "$kd_ac_out" '진입')
    kd_ac_nd=$(printf '%s\n' "$kd_ac_out" | grep -c '^미룸	')
    kd_ac_txt="$kd_ac_txt
$(printf '행\t- `적용 점검` | 결과=통과 | 명령 sha256=%s | 프로브 sha256=%s | 진입 sha256=%s | 대상=%s | 기준 커밋=%s | 미룸=%s' \
      "$(apply_probe_sha "$kd_ac_cmd")" "$(apply_probe_sha "$kd_ac_probe")" "$kd_ac_entry" "$kd_ac_al" "$kd_ac_head" "$kd_ac_nd")"
  fi
  printf '%s\n기준\t%s\n로그\t%s\n프로브 로그\t%s\n' "$kd_ac_txt" "$kd_ac_ref" "$kd_ac_log/check.err" "$kd_ac_log/probe.err"
  exit 0
fi

# ---------------------------------------------------------------------------
# `--measure-entry` — the entry script's bytes the check would run, measured
# without running anything, beside the source manifest's `적용 점검` row values.
# The step, the shape, the path and the marker are decided by the functions
# `apply_check` uses, in its order, in the tree `--apply-check` would run in.
# ---------------------------------------------------------------------------
if [ "$KD_ME_GIVEN" = "1" ]; then
  for kd_f in manifest_field manifest_targets manifest_row_fields manifest_apply_check_rows apply_unquote \
              apply_manifest_form apply_manifest_value apply_check_row apply_verify_scripts_stage apply_check_step apply_check_shape apply_check_resolve \
              apply_check_marked; do
    command -v "$kd_f" >/dev/null 2>&1 || kd_refuse "run.sh 에 $kd_f 가 없습니다"
  done
  [ -r "$KD_SRC" ] && [ ! -d "$KD_SRC" ] || kd_refuse "원천 매니페스트를 읽을 수 없습니다: $KD_SRC"
  KD_SRC_COPY=$(mktemp "${TMPDIR:-/tmp}/cc-kickoff-me.XXXXXX" 2>/dev/null) || { KD_SRC_COPY=''; kd_refuse "개인 사본을 만들지 못했습니다"; }
  trap 'kd_ac_cleanup' EXIT
  cat -- "$KD_SRC" > "$KD_SRC_COPY" 2>/dev/null || kd_refuse "원천 매니페스트를 개인 사본으로 옮기지 못했습니다"
  kd_tree_target "$KD_ME"
  # The source row is the manifest's one row in the one-line form, and the row
  # of the target being measured in the per-target form.
  kd_me_row=$(MANIFEST="$KD_SRC_COPY"; MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; apply_check_row "$kd_ac_al")
  kd_me_se=''; kd_me_sc=''
  if [ -n "$kd_me_row" ]; then
    kd_me_se=$(manifest_row_fields "$kd_me_row" '진입 sha256' 1)
    kd_me_sc=$(manifest_row_fields "$kd_me_row" '명령 sha256' 1)
  fi
  kd_ac_at=''
  [ "$(apply_manifest_form)" = "한줄" ] || kd_ac_at="@$kd_ac_al"
  kd_ac_cmd=$(apply_unquote "$(apply_manifest_value "$kd_ac_al" '적용 지점')")
  [ -n "$kd_ac_cmd" ] || kd_refuse "매니페스트 초안에 적용 지점${kd_ac_at}이 없습니다: $KD_ME"
  kd_tree_make
  kd_me_cmd=$(apply_check_step "$MANIFEST" "$kd_ac_cmd")
  kd_me_e=''
  case "$kd_me_cmd" in
    *' && '*) kd_me_e=$(printf '진입\t잴수없음\t단계를 하나로 고르지 못함') ;;
  esac
  if [ -z "$kd_me_e" ]; then
    if ! kd_me_sh=$(apply_check_shape "$kd_me_cmd"); then
      kd_me_e=$(printf '진입\t잴수없음\t꼴 거부')
    else
      kd_me_file=$(apply_check_resolve "$KD_AC_TREE" "${kd_me_sh%%	*}" "${kd_me_sh#*	}")
      if ! apply_check_marked "$kd_me_file"; then
        kd_me_e=$(printf '진입\t잴수없음\t표지 없음')
      else
        kd_me_sha=$(shasum -a 256 < "$kd_me_file" 2>/dev/null | cut -d' ' -f1)
        printf '%s\n' "$kd_me_sha" | grep -Eq '^[0-9a-f]{64}$' \
          || kd_refuse "진입 스크립트를 재지 못했습니다: $kd_me_file"
        kd_me_e=$(printf '진입\t%s' "$kd_me_sha")
      fi
    fi
  fi
  printf '원천 진입\t%s\n원천 명령\t%s\n%s\n' "${kd_me_se:-없음}" "${kd_me_sc:-없음}" "$kd_me_e"
  exit 0
fi

# ---------------------------------------------------------------------------
# Plugins — the main mode judges each `plugin-allow` default and `--carry` each
# previous `플러그인 허용` row with the shared judgment, so 5o's ignored rows,
# the carried rows and the re-kickoff helper's re-derivation agree. The account
# set is read once, here; the seed is the copy beside this helper.
# ---------------------------------------------------------------------------
[ -r "$KD_DIR/plugin-isolation.sh" ] || kd_refuse "plugin-isolation.sh 를 읽을 수 없습니다: $KD_DIR/plugin-isolation.sh"
# shellcheck disable=SC1091
. "$KD_DIR/plugin-isolation.sh"
KD_PI_SEED=$(pi_seed_keys "$KD_DIR/plugin-allow.seed")
KD_PI_USER=$(pi_kickoff_user_keys)
KD_PI_FAIL=$(pi_kickoff_read_fail)
kd_pi_state() { pi_judge "$KD_PI_SEED" "$KD_PI_USER" "$KD_PI_FAIL" "$1"; }

# ---------------------------------------------------------------------------
# `--carry` — the previous manifest, copied once and read only as the copy.
#
# The driver's accessors take a path and read the file again on every call, so
# hashing the original and then reading it would measure one set of bytes and
# use another. The copy is made first, hashed, and becomes `MANIFEST`; nothing
# after this block opens the original path.
# ---------------------------------------------------------------------------
# kd_wide_instant <value> — epoch seconds, or nothing. A trailing `Z` and a
# trailing `±HHMM` are first rewritten to the `±HH:MM` the driver's reader
# takes, and the driver's own reader then decides: it renders the value back to
# itself and refuses an offset beyond ±14:00, so this reads no instant the gate
# would not.
kd_wide_instant() {
  local s
  s=$(jq -rn --arg s "$1" '$s | sub("Z$"; "+00:00") | sub("(?<g>[+-])(?<h>[0-9]{2})(?<m>[0-9]{2})$"; "\(.g)\(.h):\(.m)")' 2>/dev/null) || s=''
  [ -n "$s" ] || return 0
  deadline_instant "$s"
}
if [ "$KD_CARRY_GIVEN" = "1" ]; then
  for kd_f in deadline_instant manifest_field target_field target_aliases manifest_preauth_rows manifest_autoadopt_rows_anywhere manifest_design_roster_rows_anywhere manifest_rekick_rows manifest_plugin_allow_rows manifest_failover_allow_rows apply_code_row_reask apply_probe_run_bound apply_manifest_form apply_manifest_value apply_rows_of apply_is_deploy_alias; do
    command -v "$kd_f" >/dev/null 2>&1 || kd_refuse "run.sh 에 $kd_f 가 없습니다"
  done
  KD_KAT_E=$(kd_wide_instant "$KD_KAT")
  case "$KD_KAT_E" in
    ''|*[!0-9]*) kd_usage "--kickoff-at 을 시각으로 읽지 못했습니다: '$KD_KAT'" ;;
  esac
  [ -r "$KD_CARRY" ] && [ ! -d "$KD_CARRY" ] || kd_refuse "이전 매니페스트를 읽을 수 없습니다: $KD_CARRY"
  KD_COPY=$(mktemp "${TMPDIR:-/tmp}/cc-kickoff-carry.XXXXXX" 2>/dev/null) || kd_refuse "개인 사본을 만들지 못했습니다"
  trap 'rm -f "$KD_COPY"' EXIT
  chmod 600 "$KD_COPY" 2>/dev/null || kd_refuse "개인 사본의 권한을 600 으로 두지 못했습니다"
  cat -- "$KD_CARRY" > "$KD_COPY" 2>/dev/null || kd_refuse "이전 매니페스트를 개인 사본으로 옮기지 못했습니다"
  if command -v shasum >/dev/null 2>&1; then
    kd_csha=$(shasum -a 256 "$KD_COPY" | awk '{ print $1 }')
  else
    kd_csha=$(sha256sum "$KD_COPY" | awk '{ print $1 }')
  fi
  [ "$kd_csha" = "$KD_XSHA" ] \
    || kd_refuse "이전 매니페스트가 킥오프가 검증한 해시와 다릅니다 — 검증 뒤에 바뀐 파일은 이어받지 않습니다"
  MANIFEST="$KD_COPY"
  # The targets are the copy's `target` rows; the file's sections are matched
  # to them by remote slug.
  KD_NT=0
  while IFS= read -r kd_al; do
    [ -n "$kd_al" ] || continue
    kd_sl=$(target_field "$kd_al" '원격 슬러그')
    KD_TALIAS[KD_NT]="$kd_al"
    KD_TARGET[KD_NT]="${kd_sl:-$kd_al}"
    KD_NT=$((KD_NT + 1))
  done <<EOF
$(target_aliases)
EOF
  # The interview's apply-actor answer is the one the previous run froze.
  case "$(manifest_field '요소' '적용 주체')" in
    파이프라인) KD_AA_GIVEN=1; KD_AA='파이프라인' ;;
    사람) KD_AA_GIVEN=1; KD_AA='사람' ;;
    *) KD_AA_GIVEN=1; KD_AA='없음' ;;
  esac
fi

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------
kd_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}
# One field of a TSV row: no TAB, no newline, no control byte.
kd_cell() { printf '%s' "$1" | LC_ALL=C tr '\001-\037\177' ' '; }
kd_in() {   # kd_in <word> <space-separated list>
  case "$1" in ''|*[[:space:]]*) return 1 ;; esac
  case " $2 " in *" $1 "*) return 0 ;; esac
  return 1
}
kd_norm_slug() {
  local s
  s=$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z')
  printf '%s' "${s%.git}"
}
kd_words() { printf '%s' "$1" | awk '{ print NF }'; }
kd_cut_i() { cutpoint_index "$1" 2>/dev/null; }

# Cost ceiling: the gate's figure grammar (`gate_cost_figure_ok`, two `case`
# arms, copied because the gate is not sourced here — a test samples both), and
# a value of zero is refused besides: the gate accepts it, and it never fires.
kd_cost_ok() {
  case "$1" in ''|*[!0-9.]*) return 1 ;; esac
  case "$1" in *.*.*|*.) return 1 ;; esac
  case "$1" in *[1-9]*) return 0 ;; esac
  return 2
}

# A `형태` is a runner form when the pre-authorization matcher would treat it as
# one. The script position is the first non-option word, measured on the form
# itself (2 when none). An interpreter form is complete only when that word is a
# real script word — present, not a dash word, not stdin — and every word before
# it is a closed flag; code strings, modules and stdin stay runners whatever
# their length. Any other runner is complete once it has more words than that
# position.
kd_is_runner_form() {
  local first nwords pos w2 i w
  first=$(printf '%s' "$1" | awk '{ print $1; exit }')
  case "$KD_RUNNERS" in *" $first "*) ;; *) return 1 ;; esac
  nwords=$(kd_words "$1")
  pos=$(printf '%s' "$1" | awk '{ for (i = 2; i <= NF; i++) { if ($i ~ /^-/) continue; print i; exit } }')
  [ -n "$pos" ] || pos=2
  case " bash sh zsh python3 node " in *" $first "*)
    w2=$(printf '%s' "$1" | awk -v p="$pos" '{ print $p }')
    # `+*` too: `bash +e` turns an option off, it is not a script word, and a
    # form that stopped there would open `bash +e -c …` and any path after it.
    case "$w2" in ''|-*|+*|/dev/stdin|/dev/fd/*|/proc/*/fd/*|'<('*) return 0 ;; esac
    kd_closed_flags_only "$first" "$1" "$pos" && return 1
    return 0 ;;
  esac
  [ "$nwords" -gt "$pos" ] && return 1
  return 0
}

# ---------------------------------------------------------------------------
# Entries. bash 3.2 has no associative arrays, so an entry is one index across
# parallel arrays:
#   E_SCOPE  run | <target index> | other (a section that is not a target)
#   E_KEY E_RAW E_SRC     what was written and where
#   E_ST     ok | ign | hide
#   E_RT E_RM            reason token and text when ign
#   E_NORM E_ID E_X      normalized value, list identity, extra (deadline form)
#   E_PLACED             1 when the key is known and in the right scope
#   E_SECDUP             1 when its section header is duplicated
#   E_FOLD               on a run-wide `act-allow` entry, the note naming the
#                        section rows folded into it (empty otherwise)
# ---------------------------------------------------------------------------
KD_N=0
kd_add() {   # kd_add <scope> <key> <raw> <src>
  E_SCOPE[KD_N]="$1"; E_KEY[KD_N]="$2"; E_RAW[KD_N]="$3"; E_SRC[KD_N]="$4"
  E_ST[KD_N]='ok'; E_RT[KD_N]=''; E_RM[KD_N]=''; E_NORM[KD_N]="$3"; E_ID[KD_N]=''; E_X[KD_N]=''
  E_PLACED[KD_N]=0; E_SECDUP[KD_N]=0; E_FOLD[KD_N]=''
  KD_I=$KD_N
  KD_N=$((KD_N + 1))
}
kd_ign() { E_ST[$1]='ign'; E_RT[$1]="$2"; E_RM[$1]="$3"; }

# kd_validate <index> — the per-key rule for a placed key. Leaves E_ST ok with
# E_NORM set, or marks the entry ignored.
kd_validate() {
  local i="$1" k="${E_KEY[$1]}" v="${E_RAW[$1]}" r tok rest f1 f2 f3 f4 e reason nf
  if [ -z "$v" ]; then kd_ign "$i" '형식 오류' '값이 비어 있습니다'; return; fi
  case "$k" in
    ladder-rungs)
      case "$v" in 4|2) ;; *) kd_ign "$i" '어휘 밖' '허용: 4 2' ;; esac ;;
    stagnation-bound)
      case "$v" in
        없음) ;;
        *) printf '%s\n' "$v" | grep -E '^[1-9][0-9]*$' >/dev/null \
             || kd_ign "$i" '형식 오류' '0 으로 시작하지 않는 양의 정수 또는 없음' ;;
      esac ;;
    cost-ceiling)
      [ "$v" = "없음" ] && return
      kd_cost_ok "$v"; r=$?
      case "$r" in
        0) ;;
        2) kd_ign "$i" '형식 오류' '0 은 한도가 아닙니다 — 게이트가 받지만 그 천장은 발동하지 않습니다' ;;
        *) kd_ign "$i" '형식 오류' '통화 기호·단위 없이 숫자와 점 하나 이하로 쓰고 점으로 끝내지 않습니다, 또는 없음' ;;
      esac ;;
    deadline)
      r=$(kd_deadline "$v")
      tok="${r%%	*}"; rest="${r#*	}"
      if [ "$tok" = "ok" ]; then
        E_NORM[$i]="${rest%%	*}"; rest="${rest#*	}"; E_X[$i]="${rest%%	*}"
      else
        kd_ign "$i" "$tok" "$rest"
      fi ;;
    decision-confirm)
      case "$v" in 자동|수동) ;; *) kd_ign "$i" '어휘 밖' '허용: 자동 수동' ;; esac ;;
    roster-model|roster-model.*)
      case "$v" in opus|sonnet|haiku) ;; *) kd_ign "$i" '어휘 밖' '허용: opus sonnet haiku' ;; esac ;;
    cutpoint)
      if kd_in "$v" "$CUTPOINTS"; then :
      elif tok=$(cutpoint_token "$v" 2>/dev/null); then
        kd_ign "$i" '표시형' "토큰 \`$tok\` 로 쓰십시오"
      else
        kd_ign "$i" '어휘 밖' "허용: $CUTPOINTS"
      fi ;;
    review-ceiling)
      kd_in "$v" "$REVIEW_POLICIES" || kd_ign "$i" '어휘 밖' "허용: $REVIEW_POLICIES" ;;
    terminal-cap)
      case "$v" in
        없음) ;;
        *) printf '%s\n' "$v" | grep -E '^[1-9][0-9]*$' >/dev/null \
             || kd_ign "$i" '형식 오류' '없음 또는 양의 정수' ;;
      esac ;;
    dev-ids|deploy-triggers)
      [ "$v" = "없음" ] && return
      # The manifest check splits on `,` and trims nothing, so the applied value is
      # the trimmed elements joined by a bare `,` — the spelling it accepts.
      local side=dev IFS_SAVE="$IFS" joined=''
      [ "$k" = "deploy-triggers" ] && side=deploy
      IFS=','
      for e in $v; do
        IFS="$IFS_SAVE"
        e=$(kd_trim "$e")
        if ! reason=$(manifest_id_element_reason "$side" "$e"); then
          IFS="$IFS_SAVE"
          kd_ign "$i" '형식 오류' "$reason"
          return
        fi
        joined="${joined:+$joined,}$e"
        IFS=','
      done
      IFS="$IFS_SAVE"
      case "$v" in *,) kd_ign "$i" '형식 오류' '목록이 쉼표로 끝납니다 — 빈 원소입니다'; return ;; esac
      E_NORM[$i]="$joined" ;;
    act-allow)
      # Two fields (the old form: 형태=·사유=) or four or five (the new form:
      # 형태=·표면=·도달=·[짝 정리=]·사유=), in that order. A new-form row then
      # meets the driver's own `preauth_row_refusal`, the check the manifest
      # check runs on the frozen row, so the two writers refuse the same rows.
      local kd_aa_shape='필드는 형태=·사유= 둘(옛 형식)이거나 형태=·표면=·도달=·[짝 정리=]·사유= 넷 또는 다섯(새 형식)이고 이 순서입니다'
      local kd_fs='' kd_fr='' kd_fp='' kd_why
      nf=$(printf '%s' "$v" | awk -F'|' '{ print NF }')
      case "$nf" in
        2|4|5) ;;
        *) kd_ign "$i" '형식 오류' "$kd_aa_shape"; return ;;
      esac
      f1=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $1 }')")
      f2=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $NF }')")
      if [ "$nf" != "2" ]; then
        kd_fs=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $2 }')")
        kd_fr=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $3 }')")
        case "$kd_fs" in 표면=*) ;; *) kd_ign "$i" '형식 오류' "$kd_aa_shape"; return ;; esac
        case "$kd_fr" in 도달=*) ;; *) kd_ign "$i" '형식 오류' "$kd_aa_shape"; return ;; esac
        if [ "$nf" = "5" ]; then
          kd_fp=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $4 }')")
          case "$kd_fp" in '짝 정리='*) ;; *) kd_ign "$i" '형식 오류' "$kd_aa_shape"; return ;; esac
        fi
      fi
      case "$f1" in 형태=*) ;; *) kd_ign "$i" '형식 오류' "$kd_aa_shape"; return ;; esac
      case "$f2" in 사유=*) ;; *) kd_ign "$i" '형식 오류' "$kd_aa_shape"; return ;; esac
      if [ "$nf" != "2" ]; then
        kd_why=$(preauth_row_refusal "$v") || { kd_ign "$i" '형식 오류' "$kd_why"; return; }
      fi
      # The row goes out byte for byte, and the matcher compares the text after
      # `형태=` with the argv head joined by single spaces, so any other spacing
      # in the form would be confirmed here and then never match.
      f1="${f1#형태=}"; f2=$(kd_trim "${f2#사유=}")
      if [ -z "$(kd_trim "$f1")" ] || [ -z "$f2" ]; then kd_ign "$i" '형식 오류' '형태 와 사유 는 비지 않습니다'; return; fi
      if [ "$f1" != "$(printf '%s' "$f1" | awk '{ $1 = $1; print }')" ]; then
        kd_ign "$i" '형식 오류' '형태 는 = 바로 뒤에 공백 없이 낱말 사이를 한 칸으로 씁니다 — 대조기가 이 철자 그대로 비교합니다'; return
      fi
      # The matcher normalizes the act's argv — argv0 to its basename, every later
      # `-x=y` word dropped — and not the form, so a form that this normalization
      # would change matches no act at all, not even the one spelled like it. The
      # awk is the matcher's own; the form is refused rather than normalized here,
      # because dropping `-chdir=infra` would freeze a wider grant than was written.
      r=$(printf '%s' "$f1" | awk '
        {
          for (i = 1; i <= NF; i++) {
            w = $i
            if (i == 1) { n = split(w, parts, "/"); w = parts[n] }
            else if (w ~ /^-.*=/) continue
            printf "%s%s", (out++ ? " " : ""), w
          }
          print ""
        }')
      if [ "$f1" != "$r" ]; then
        kd_ign "$i" '형식 오류' "형태 는 대조기가 보는 철자로 씁니다 — 명령 경로 없이, -x=y 낱말 없이 (대조기가 보는 철자: \`$r\`). 이 철자는 뗀 경로의 모든 값을 열고, 이 철자의 마지막 낱말 앞에 -x=y 낱말이 끼어든 행위는 열지 않으며, 이 낱말들로 시작하는 비파괴 행위는 마지막 낱말 뒤에 무엇이 오든 전부 엽니다. 기기전역 칸은 다릅니다 — 행위를 명령 경로 없이 낱말 그대로 다 적은 행만 판단 없이 열고, 그 밖의 행위는 판단 호출이 행의 형태와 사유에 비추어 열지 정합니다 — 행을 두지 않으면 그 행위는 승인 대기로 갑니다"; return
      fi
      if [ "$(kd_words "$f1")" -lt 2 ]; then
        kd_ign "$i" '형식 오류' '형태 는 <명령> <하위 명령> 처럼 두 낱말 이상의 접두입니다 — 한 낱말은 그 명령 전부를 엽니다'; return
      fi
      # The comparison key across targets: the reason alone for an old-form
      # row; every field after the shape for a new-form one, so two targets that
      # disagree on where the act lands or what undoes it are told apart.
      E_ID[$i]="$f1"
      if [ "$nf" = "2" ]; then
        E_X[$i]="$f2"
      else
        E_X[$i]="$kd_fs | $kd_fr | ${kd_fp:-짝 정리=-} | 사유=$f2"
      fi ;;
    auto-adopt)
      nf=$(printf '%s' "$v" | awk -F'|' '{ print NF }')
      if [ "$nf" != "4" ]; then
        kd_ign "$i" '형식 오류' '필드는 정확히 판단 부류=<값> | 상한=<값> | 심각도 상한=<값> | 사유=<값> 넷이고 이 순서입니다'; return
      fi
      f1=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $1 }')")
      f2=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $2 }')")
      f3=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $3 }')")
      f4=$(kd_trim "$(printf '%s' "$v" | awk -F'|' '{ print $4 }')")
      case "$f1|$f2|$f3|$f4" in
        '판단 부류='*'|상한='*'|심각도 상한='*'|사유='*) ;;
        *) kd_ign "$i" '형식 오류' '필드는 정확히 판단 부류=<값> | 상한=<값> | 심각도 상한=<값> | 사유=<값> 넷이고 이 순서입니다'; return ;;
      esac
      # The class field's name is stripped up to its `=` (the case above fixed
      # the prefix), so the literal is not spelled here with nothing after it.
      f1="${f1#*=}"; f2="${f2#상한=}"; f3="${f3#심각도 상한=}"; f4="${f4#사유=}"
      # The row goes out byte for byte, and the manifest check and the gate take
      # the class from right after its `=` without trimming the front, so a
      # space there would be confirmed here and then stop the run.
      for e in "$f1" "$f2" "$f3" "$f4"; do
        case "$e" in
          [[:space:]]*) kd_ign "$i" '형식 오류' '각 필드의 값은 = 바로 뒤에 공백 없이 씁니다 — 매니페스트 검사가 이 철자 그대로 읽습니다'; return ;;
        esac
      done
      f1=$(kd_trim "$f1"); f2=$(kd_trim "$f2"); f3=$(kd_trim "$f3"); f4=$(kd_trim "$f4")
      if ! kd_in "$f1" "$JUDGMENT_CLASSES"; then
        kd_ign "$i" '어휘 밖' "판단 부류 허용: $JUDGMENT_CLASSES"; return
      fi
      if kd_in "$f1" "$JUDGMENT_CLASSES_FORBIDDEN"; then
        kd_ign "$i" '금지 부류' "게이트가 스스로 채택하지 않는 부류입니다: $JUDGMENT_CLASSES_FORBIDDEN"; return
      fi
      case "$f2" in
        없음) ;;
        *) printf '%s\n' "$f2" | grep -E '^[0-9]+$' >/dev/null \
             || { kd_ign "$i" '형식 오류' '상한 은 없음 또는 정수입니다'; return; } ;;
      esac
      case "$f3" in
        critical|major|minor|trivial) ;;
        *) kd_ign "$i" '어휘 밖' '심각도 상한 허용: critical major minor trivial'; return ;;
      esac
      [ -n "$f4" ] || { kd_ign "$i" '형식 오류' '사유 는 비지 않습니다'; return; }
      E_ID[$i]="$f1"; E_X[$i]="상한=$f2 · 심각도 상한=$f3" ;;
    apply-probe) ;;
    apply-probe-codes)
      # `<불필요>/<필요>`, each the manifest check's value — 0–125, no leading
      # zero, never 1 — and the two different. The check is the driver's own, so
      # a value applied here is one the frozen row passes.
      case "$v" in
        */*/*|/*|*/) kd_ign "$i" '형식 오류' '<불필요>/<필요> 꼴입니다 (예: 0/21)'; return ;;
        */*) ;;
        *) kd_ign "$i" '형식 오류' '<불필요>/<필요> 꼴입니다 (예: 0/21)'; return ;;
      esac
      f1="${v%%/*}"; f2="${v#*/}"
      if ! apply_code_value_ok "$f1" || ! apply_code_value_ok "$f2"; then
        kd_ign "$i" '형식 오류' '각 값은 앞자리 0 없는 0–125 의 정수이고 1 이 아닙니다 — 1 은 일반 실패, 126·127 은 실행 불가·없는 명령, 128 이상은 신호와 도구 오류입니다'; return
      fi
      [ "$f1" != "$f2" ] || kd_ign "$i" '형식 오류' '두 값이 같습니다 — 불필요와 필요는 서로 다른 코드입니다' ;;
    apply-actor)
      case "$v" in 파이프라인|사람) ;; *) kd_ign "$i" '어휘 밖' '허용: 파이프라인 사람' ;; esac ;;
    plugin-allow)
      # The shape is the manifest check's `플러그인=` cell, through the same
      # filter the gate applies; a value of any other shape freezes no row.
      v=$(kd_trim "$v")
      if [ "$(printf '%s\n' "$v" | pi_filter_keys)" != "$v" ]; then
        kd_ign "$i" '형식 오류' '<이름>@<마켓> 하나이고 @inline·@builtin 키가 아닙니다'; return
      fi
      E_NORM[$i]="$v"; E_ID[$i]="$v"
      r=$(kd_pi_state "$v")
      case "$r" in
        시드) kd_ign "$i" '시드' '플러그인 허용 시드에 있어 모든 런에서 이미 켜집니다' ;;
        미설치) kd_ign "$i" '미설치' '킥오프가 읽는 어느 계정 디렉터리에도 설치돼 있지 않습니다' ;;
        '판정 불가'*) kd_ign "$i" '판정 불가' "계정 설치 기록을 읽지 못해 설치 여부를 판정하지 못했습니다 — 읽지 못한 경로: ${r#*	}" ;;
      esac ;;
    account-failover)
      # One lane inventory id, the `계정=` cell the manifest check accepts.
      # Whether the inventory still enables it is judged at launch, not here:
      # an account outside it shows as `인벤토리 밖` on the `후보=` field.
      v=$(kd_trim "$v")
      if ! printf '%s\n' "$v" | grep -Ex '[a-z0-9-]+' >/dev/null; then
        kd_ign "$i" '형식 오류' '레인 인벤토리 id 하나입니다 — 영문 소문자·숫자·- 만 씁니다'; return
      fi
      E_NORM[$i]="$v"; E_ID[$i]="$v" ;;
  esac
}

kd_named_reason() {
  case "$1" in
    termination) printf '종료 지점은 런마다 묻습니다' ;;
    launch|defer) printf '기동 시점은 5n 에서만 고릅니다' ;;
    notify) printf '배너는 CC_CMDS_AUTOPILOT_NOTIFY 로만 끕니다' ;;
    apply-command|apply-radius) printf '적용 명령·파급 범위는 런마다 묻습니다 — 매니페스트에 자리가 없습니다' ;;
  esac
}

# kd_place <index> <scope kind run|repo> — classify a key line by key and scope.
kd_place() {
  local i="$1" where="$2" k="${E_KEY[$1]}" want=''
  if kd_in "$k" "$KD_NAMED_REFUSED"; then
    kd_ign "$i" '이름 지은 거부' "$(kd_named_reason "$k")"; return
  fi
  case "$k" in
    roster-model.*)
      if printf '%s\n' "${k#roster-model.}" | grep -E '^[a-z0-9-]+$' >/dev/null; then want=run; fi ;;
    plugin-allow|act-allow)
      # The two keys of both scopes: a run-wide line and a section line are both
      # in place. The plugin lists are gathered into one union; a run-wide
      # `act-allow` row is weighed against the section rows of the same form
      # after the same-scope checks.
      want="$where" ;;
    *)
      if [ "$k" != "roster-model.<역할>" ] && kd_in "$k" "$KD_RUN_KEYS"; then want=run
      elif kd_in "$k" "$KD_REPO_KEYS"; then want=repo
      fi ;;
  esac
  if [ -z "$want" ]; then kd_ign "$i" '모르는 키' '닫힌 키 집합에 없는 키입니다'; return; fi
  if [ "$want" != "$where" ]; then
    if [ "$want" = "run" ]; then
      kd_ign "$i" '자리 틀림' '런 단위 키는 첫 구획 머리 앞에 둡니다'
    else
      kd_ign "$i" '자리 틀림' '레포 키는 [<owner>/<name>] 구획 안에 둡니다'
    fi
    return
  fi
  E_PLACED[$i]=1
  kd_validate "$i"
}

# ---------------------------------------------------------------------------
# Targets
# ---------------------------------------------------------------------------
kd_t=0
while [ "$kd_t" -lt "$KD_NT" ]; do
  T_NORM[kd_t]=$(kd_norm_slug "${KD_TARGET[kd_t]}")
  T_CUT[kd_t]=''
  # Carried, the cutpoint is the previous run's, and every cross check below
  # that leans on it leans on that value rather than on the file's.
  if [ "$KD_CARRY_GIVEN" = "1" ]; then
    kd_c=$(target_field "${KD_TALIAS[kd_t]}" '절단점')
    kd_in "$kd_c" "$CUTPOINTS" && T_CUT[kd_t]="$kd_c"
  fi
  kd_t=$((kd_t + 1))
done
kd_target_of() {   # kd_target_of <normalized slug> → target index, or nothing
  local j=0
  while [ "$j" -lt "$KD_NT" ]; do
    [ "${T_NORM[j]}" = "$1" ] && { printf '%s' "$j"; return 0; }
    j=$((j + 1))
  done
  return 1
}

# ---------------------------------------------------------------------------
# Source
# ---------------------------------------------------------------------------
KD_SRC=''; KD_FILE=''
KD_FILE_VAR_BAD=0
kd_base=''
if [ -n "${XDG_CONFIG_HOME:-}" ]; then kd_base="$XDG_CONFIG_HOME"
elif [ -n "${HOME:-}" ]; then kd_base="$HOME/.config"
fi
case "$kd_base" in /*) KD_FILE="$kd_base/cc-cmds/autopilot-defaults" ;; *) KD_SRC='해석불가' ;; esac
kd_fv="${CC_CMDS_AUTOPILOT_DEFAULTS_FILE:-}"
if [ -n "$kd_fv" ]; then
  case "$kd_fv" in
    off) KD_SRC='off'; KD_FILE='' ;;
    /*) KD_SRC=''; KD_FILE="$kd_fv" ;;
    *) KD_SRC='해석불가'; KD_FILE=''; KD_FILE_VAR_BAD=1 ;;
  esac
fi
KD_SHA='-'
if [ -z "$KD_SRC" ]; then
  if [ ! -e "$KD_FILE" ]; then
    KD_SRC='없음'; KD_FILE=''
  elif [ ! -f "$KD_FILE" ] || [ ! -r "$KD_FILE" ]; then
    KD_SRC='해석불가'; KD_FILE=''
  else
    KD_SRC="$KD_FILE"
    if command -v shasum >/dev/null 2>&1; then
      KD_SHA=$(shasum -a 256 "$KD_FILE" | awk '{ print $1 }')
    else
      KD_SHA=$(sha256sum "$KD_FILE" | awk '{ print $1 }')
    fi
    [ -n "$KD_SHA" ] || KD_SHA='-'
  fi
fi

# ---------------------------------------------------------------------------
# The file — read once, two passes: the section headers first, so a duplicated
# header is known before either of its sections is read.
# ---------------------------------------------------------------------------
KD_NL=0
if [ -n "$KD_FILE" ]; then
  while IFS= read -r kd_line || [ -n "$kd_line" ]; do
    L_TEXT[KD_NL]="${kd_line%$'\r'}"
    KD_NL=$((KD_NL + 1))
  done < "$KD_FILE"
fi

kd_header_inner() {   # prints the slug of a well-formed header line, else fails
  case "$1" in \[*\]) ;; *) return 1 ;; esac
  local in="${1#\[}"; in="${in%\]}"
  printf '%s\n' "$in" | grep -E '^[^/[:space:]]+/[^/[:space:]]+$' >/dev/null || return 1
  printf '%s' "$in"
}

KD_HNORMS=''
kd_l=0
while [ "$kd_l" -lt "$KD_NL" ]; do
  kd_t=$(kd_trim "${L_TEXT[kd_l]}")
  if kd_in_h=$(kd_header_inner "$kd_t"); then
    KD_HNORMS="$KD_HNORMS$(kd_norm_slug "$kd_in_h")
"
  fi
  kd_l=$((kd_l + 1))
done

kd_cur='run'; kd_cur_dup=0
kd_l=0
while [ "$kd_l" -lt "$KD_NL" ]; do
  kd_ln=$((kd_l + 1))
  kd_t=$(kd_trim "${L_TEXT[kd_l]}")
  kd_l=$((kd_l + 1))
  case "$kd_t" in ''|'#'*) continue ;; esac
  case "$kd_t" in
    \[*)
      if kd_in_h=$(kd_header_inner "$kd_t"); then
        kd_hn=$(kd_norm_slug "$kd_in_h")
        kd_cnt=$(printf '%s' "$KD_HNORMS" | grep -cxF -- "$kd_hn")
        kd_cur_dup=0; [ "${kd_cnt:-0}" -gt 1 ] && kd_cur_dup=1
        if kd_ti=$(kd_target_of "$kd_hn"); then kd_cur="$kd_ti"; else kd_cur='other'; fi
      else
        kd_add "$kd_cur" '-' "$kd_t" "파일:$kd_ln"
        [ "$kd_cur" = "other" ] && E_ST[KD_I]='hide' || kd_ign "$KD_I" '문법 오류' '구획 머리는 [<owner>/<name>] 입니다'
        kd_cur='bad'; kd_cur_dup=0
      fi
      continue ;;
  esac
  case "$kd_t" in
    *=*)
      kd_k=$(kd_trim "${kd_t%%=*}"); kd_v=$(kd_trim "${kd_t#*=}")
      kd_add "$kd_cur" "${kd_k:--}" "$kd_v" "파일:$kd_ln"
      if [ "$kd_cur" = "other" ]; then E_ST[KD_I]='hide'; continue; fi
      E_SECDUP[KD_I]=$kd_cur_dup
      case "$kd_k$kd_v" in
        *[[:cntrl:]]*) kd_ign "$KD_I" '문법 오류' '키나 값에 TAB 이나 제어 문자가 있습니다'; continue ;;
      esac
      if [ -z "$kd_k" ]; then kd_ign "$KD_I" '문법 오류' '= 앞에 키가 없습니다'; continue; fi
      if [ "$kd_cur" = "bad" ]; then
        kd_ign "$KD_I" '자리 틀림' '문법 오류인 구획 머리 아래의 줄입니다'; continue
      fi
      if [ "$kd_cur" = "run" ]; then kd_place "$KD_I" run; else kd_place "$KD_I" repo; fi ;;
    *)
      kd_add "$kd_cur" '-' "$kd_t" "파일:$kd_ln"
      if [ "$kd_cur" = "other" ]; then E_ST[KD_I]='hide'
      else kd_ign "$KD_I" '문법 오류' '빈 줄·# 주석·[<owner>/<name>]·<키> = <값> 중 어느 것도 아닙니다'
      fi ;;
  esac
done

# A section header seen twice (after normalization) voids both sections.
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "${E_SECDUP[kd_i]}" = "1" ] && [ "${E_ST[kd_i]}" != "hide" ]; then
    kd_ign "$kd_i" '중복' '같은 레포 구획이 두 번 나옵니다 (대소문자·끝 .git 무시) — 두 구획을 모두 쓰지 않습니다'
    E_PLACED[kd_i]=0
  fi
  kd_i=$((kd_i + 1))
done

# A scalar key twice in one scope: both are ignored, so neither silently wins.
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "${E_PLACED[kd_i]}" = "1" ]; then
    case "${E_KEY[kd_i]}" in
      act-allow|auto-adopt|plugin-allow|account-failover) ;;
      *)
        kd_j=$((kd_i + 1))
        while [ "$kd_j" -lt "$KD_N" ]; do
          if [ "${E_PLACED[kd_j]}" = "1" ] && [ "${E_SCOPE[kd_j]}" = "${E_SCOPE[kd_i]}" ] \
             && [ "${E_KEY[kd_j]}" = "${E_KEY[kd_i]}" ]; then
            kd_ign "$kd_i" '중복' '한 범위에 같은 키가 두 번 있습니다 — 둘 다 쓰지 않습니다'
            kd_ign "$kd_j" '중복' '한 범위에 같은 키가 두 번 있습니다 — 둘 다 쓰지 않습니다'
          fi
          kd_j=$((kd_j + 1))
        done ;;
    esac
  fi
  kd_i=$((kd_i + 1))
done

# The same `형태`, the same `판단 부류` or the same plugin again in one scope:
# the later one goes.
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  case "${E_KEY[kd_i]}" in
    act-allow|auto-adopt|plugin-allow|account-failover)
      if [ "${E_ST[kd_i]}" = "ok" ]; then
        kd_j=$((kd_i + 1))
        while [ "$kd_j" -lt "$KD_N" ]; do
          if [ "${E_ST[kd_j]}" = "ok" ] && [ "${E_KEY[kd_j]}" = "${E_KEY[kd_i]}" ] \
             && [ "${E_SCOPE[kd_j]}" = "${E_SCOPE[kd_i]}" ] && [ "${E_ID[kd_j]}" = "${E_ID[kd_i]}" ]; then
            if [ "${E_KEY[kd_i]}" = "act-allow" ] \
               && { case "${E_X[kd_i]}${E_X[kd_j]}" in *표면=*) true ;; *) false ;; esac; } \
               && [ "${E_X[kd_j]%% | 사유=*}" != "${E_X[kd_i]%% | 사유=*}" ]; then
              # The same form with another surface, reach or cleanup: the
              # manifest check refuses that pair, so neither is offered.
              kd_ign "$kd_i" '값 충돌' "같은 형태의 행이 ${E_SRC[kd_j]} 에 다른 표면·도달·짝 정리로 또 있습니다 — 둘 다 쓰지 않습니다"
              kd_ign "$kd_j" '값 충돌' "같은 형태의 행이 ${E_SRC[kd_i]} 에 다른 표면·도달·짝 정리로 또 있습니다 — 둘 다 쓰지 않습니다"
              break
            fi
            kd_ign "$kd_j" '중복' "같은 항목이 앞(${E_SRC[kd_i]})에 이미 있습니다 — 뒤엣것을 쓰지 않습니다"
          fi
          kd_j=$((kd_j + 1))
        done
      fi ;;
  esac
  kd_i=$((kd_i + 1))
done

# The same `형태` in the run-wide area and in target sections: the same-scope
# rule above, widened across the two scopes. Only applied entries meet here, so
# a run-wide row both of whose lines a same-scope `값 충돌` voided blocks no
# section row, and the sections that are not targets (hidden) or sit under a
# bad header (ignored) are not weighed. When every section row agrees with the
# run-wide row, under the same-scope predicate, they fold into it; when one
# differs in surface, reach or cleanup, the run-wide row and every section row
# of that form go, whatever the order of the sections.
kd_aa_src() {   # kd_aa_src <index> — the entry's place as a conflict text names it
  case "${E_SCOPE[$1]}" in
    run) printf '런 전체 %s' "${E_SRC[$1]}" ;;
    *) printf '%s %s' "${KD_TARGET[${E_SCOPE[$1]}]}" "${E_SRC[$1]}" ;;
  esac
}
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "${E_ST[kd_i]}" = "ok" ] && [ "${E_KEY[kd_i]}" = "act-allow" ] && [ "${E_SCOPE[kd_i]}" = "run" ]; then
    kd_members=''; kd_conflict=0; kd_reason_diff=0
    kd_j=0
    while [ "$kd_j" -lt "$KD_N" ]; do
      if [ "${E_ST[kd_j]}" = "ok" ] && [ "${E_KEY[kd_j]}" = "act-allow" ] \
         && [ "${E_ID[kd_j]}" = "${E_ID[kd_i]}" ]; then
        case "${E_SCOPE[kd_j]}" in
          [0-9]*)
            kd_members="$kd_members $kd_j"
            if { case "${E_X[kd_i]}${E_X[kd_j]}" in *표면=*) true ;; *) false ;; esac; } \
               && [ "${E_X[kd_j]%% | 사유=*}" != "${E_X[kd_i]%% | 사유=*}" ]; then
              kd_conflict=1
            elif [ "${E_X[kd_j]}" != "${E_X[kd_i]}" ]; then
              kd_reason_diff=1
            fi ;;
        esac
      fi
      kd_j=$((kd_j + 1))
    done
    if [ -n "$kd_members" ] && [ "$kd_conflict" = "1" ]; then
      for kd_m in "$kd_i" $kd_members; do
        kd_srcs=''
        for kd_o in "$kd_i" $kd_members; do
          [ "$kd_o" = "$kd_m" ] && continue
          kd_srcs="${kd_srcs:+$kd_srcs, }$(kd_aa_src "$kd_o")"
        done
        kd_ign "$kd_m" '범위 충돌' "같은 형태의 행이 $kd_srcs 에 다른 표면·도달·짝 정리로 있습니다 — 런 전체 행과 레포 구획 행을 모두 쓰지 않고 5p 에서 다시 묻습니다"
      done
    elif [ -n "$kd_members" ]; then
      kd_srcs=''
      for kd_m in $kd_members; do
        kd_srcs="${kd_srcs:+$kd_srcs, }$(kd_aa_src "$kd_m")"
        E_ST[kd_m]='hide'
      done
      E_FOLD[kd_i]="레포 구획($kd_srcs)의 같은 형태 행을 이 행 하나로 접었습니다"
      [ "$kd_reason_diff" = "1" ] && E_FOLD[kd_i]="${E_FOLD[kd_i]} — 사유가 다른 행은 런 전체 행의 사유를 씁니다"
    fi
  fi
  kd_i=$((kd_i + 1))
done

# ---------------------------------------------------------------------------
# Environment — run-wide keys only, named after the key. Names are enumerated
# (never values) to catch a misspelled variable; rows go out in name order.
# ---------------------------------------------------------------------------
KD_ENVN=0
for kd_v in $KD_ENV_RUN_VARS; do
  eval "kd_val=\${$kd_v:-}"
  [ -n "$kd_val" ] && KD_ENVN=$((KD_ENVN + 1))
done
kd_env_names=$(
  {
    compgen -e | grep "^$KD_ENV_PREFIX" || true
  } | sort -u
)
kd_key_of_var() {
  case "$1" in
    CC_CMDS_AUTOPILOT_DEFAULT_LADDER_RUNGS) printf 'ladder-rungs' ;;
    CC_CMDS_AUTOPILOT_DEFAULT_STAGNATION_BOUND) printf 'stagnation-bound' ;;
    CC_CMDS_AUTOPILOT_DEFAULT_COST_CEILING) printf 'cost-ceiling' ;;
    CC_CMDS_AUTOPILOT_DEFAULT_DEADLINE) printf 'deadline' ;;
    CC_CMDS_AUTOPILOT_DEFAULT_DECISION_CONFIRM) printf 'decision-confirm' ;;
    CC_CMDS_AUTOPILOT_DEFAULT_ROSTER_MODEL) printf 'roster-model' ;;
    CC_CMDS_AUTOPILOT_DEFAULT_PLUGIN_ALLOW) printf 'plugin-allow' ;;
    CC_CMDS_AUTOPILOT_DEFAULT_ACCOUNT_FAILOVER) printf 'account-failover' ;;
    *) return 1 ;;
  esac
}
# kd_env_plugins <variable> <value> [key] — a list variable, one entry per
# element: the plugin list (`plugin-allow`, the default) or the account list
# (`account-failover`). Sets KD_ENV_OK to 1 when the variable stands (`없음`
# included, which makes no entry) and 0 when it is void; a void one leaves a
# single ignored entry carrying the whole value.
kd_env_plugins() {
  local var="$1" val="$2" key="${3:-plugin-allow}" e seen='' bad='' IFS_SAVE="$IFS"
  KD_ENV_OK=1
  case "$val" in
    *[[:cntrl:]]*) bad='값에 TAB 이나 제어 문자가 있습니다' ;;
    없음) return ;;
  esac
  # The checks run on the whole value first: the shape filter is line-based,
  # so an element is judged only once no control byte can split it.
  if [ -z "$bad" ]; then
    case "$val" in ,*|*,|*,,*) bad='빈 원소가 있습니다 — 쉼표 사이와 양 끝에 키를 씁니다' ;; esac
  fi
  set -f
  if [ -z "$bad" ]; then
    IFS=','
    for e in $val; do
      IFS="$IFS_SAVE"
      e=$(kd_trim "$e")
      if [ -z "$e" ]; then bad='빈 원소가 있습니다 — 쉼표 사이와 양 끝에 키를 씁니다'; break; fi
      if [ "$e" = "없음" ]; then bad='없음 은 값 전체로만 씁니다 — 다른 키와 섞지 않습니다'; break; fi
      if [ "$key" = "account-failover" ]; then
        if ! printf '%s\n' "$e" | grep -Ex '[a-z0-9-]+' >/dev/null; then
          bad="원소 '$e' 가 레인 인벤토리 id 가 아닙니다 — 영문 소문자·숫자·- 만 씁니다"; break
        fi
      elif [ "$(printf '%s\n' "$e" | pi_filter_keys)" != "$e" ]; then
        bad="원소 '$e' 가 <이름>@<마켓> 이 아니거나 @inline·@builtin 키입니다"; break
      fi
      IFS=','
    done
    IFS="$IFS_SAVE"
  fi
  if [ -n "$bad" ]; then
    set +f
    KD_ENV_OK=0
    kd_add run "$key" "$val" "환경:$var"
    kd_ign "$KD_I" '형식 오류' "$bad — 변수 전체와 파일의 런 전역 $key 줄을 쓰지 않습니다"
    return
  fi
  IFS=','
  for e in $val; do
    IFS="$IFS_SAVE"
    e=$(kd_trim "$e")
    kd_add run "$key" "$e" "환경:$var"
    if printf '%s' "$seen" | grep -qxF -- "$e"; then
      kd_ign "$KD_I" '중복' '같은 원소가 변수 앞쪽에 이미 있습니다 — 뒤엣것을 쓰지 않습니다'
    else
      kd_validate "$KD_I"
      seen="$seen$e
"
    fi
    IFS=','
  done
  IFS="$IFS_SAVE"
  set +f
}
for kd_v in $kd_env_names; do
  if [ "$kd_v" = "$KD_ENV_FILE_VAR" ]; then
    if [ "$KD_FILE_VAR_BAD" = "1" ]; then
      kd_add run "$kd_v" "$kd_fv" "환경:$kd_v"
      kd_ign "$KD_I" '형식 오류' '절대 경로 또는 off 여야 합니다 — 기본 경로로 물러서지 않고 파일을 읽지 않습니다'
    fi
    continue
  fi
  if ! kd_k=$(kd_key_of_var "$kd_v"); then
    kd_add run "$kd_v" '' "환경:$kd_v"
    kd_ign "$KD_I" '모르는 환경변수' "알려진 이름: $KD_ENV_RUN_VARS $KD_ENV_FILE_VAR"
    continue
  fi
  eval "kd_val=\${$kd_v:-}"
  [ -n "$kd_val" ] || continue
  kd_ei=$KD_N
  if [ "$kd_k" = "plugin-allow" ] || [ "$kd_k" = "account-failover" ]; then
    # A list: the variable stands or falls whole, whatever each element's own
    # judgment, and it replaces the file's run-wide lines as a whole.
    kd_env_plugins "$kd_v" "$kd_val" "$kd_k"
  else
    kd_add run "$kd_k" "$kd_val" "환경:$kd_v"
    case "$kd_val" in
      *[[:cntrl:]]*) kd_ign "$kd_ei" '형식 오류' '값에 TAB 이나 제어 문자가 있습니다' ;;
      *) kd_validate "$kd_ei" ;;
    esac
    KD_ENV_OK=0; [ "${E_ST[kd_ei]}" = "ok" ] && KD_ENV_OK=1
  fi
  kd_i=0
  while [ "$kd_i" -lt "$kd_ei" ]; do
    if [ "${E_SCOPE[kd_i]}" = "run" ] && [ "${E_KEY[kd_i]}" = "$kd_k" ] && [ "${E_ST[kd_i]}" = "ok" ]; then
      case "${E_SRC[kd_i]}" in
        파일:*)
          if [ "$KD_ENV_OK" = "1" ]; then
            E_ST[kd_i]='hide'
          else
            kd_ign "$kd_i" '환경변수 무효' "같은 키의 환경변수 $kd_v 가 무효라 파일 값도 쓰지 않습니다"
          fi ;;
      esac
    fi
    kd_i=$((kd_i + 1))
  done
done

# The same plugin in two scopes is one key of the union: the first applied
# entry stands and the later ones are hidden, so the manifest gets one row and
# the manifest check's duplicate-key refusal is not met. "First" counts the
# run-wide entries (the variable's elements included) before the target
# sections, then the sections in file order — not creation order, in which the
# variable's elements come last.
kd_pa_seen=''
for kd_pass in run repo; do
  kd_i=0
  while [ "$kd_i" -lt "$KD_N" ]; do
    if [ "${E_ST[kd_i]}" = "ok" ] && [ "${E_KEY[kd_i]}" = "plugin-allow" ]; then
      case "$kd_pass:${E_SCOPE[kd_i]}" in
        run:run|repo:[0-9]*)
          if printf '%s' "$kd_pa_seen" | grep -qxF -- "${E_ID[kd_i]}"; then
            E_ST[kd_i]='hide'
          else
            kd_pa_seen="$kd_pa_seen${E_ID[kd_i]}
"
          fi ;;
      esac
    fi
    kd_i=$((kd_i + 1))
  done
done

# ---------------------------------------------------------------------------
# Cross checks — the values that lean on another answer.
# ---------------------------------------------------------------------------
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "$KD_CARRY_GIVEN" = "0" ] && [ "${E_ST[kd_i]}" = "ok" ] && [ "${E_KEY[kd_i]}" = "cutpoint" ]; then
    case "${E_SCOPE[kd_i]}" in run|other|bad) ;; *) T_CUT[${E_SCOPE[kd_i]}]="${E_RAW[kd_i]}" ;; esac
  fi
  kd_i=$((kd_i + 1))
done
KD_DEPLOY_N=0
kd_t=0
while [ "$kd_t" -lt "$KD_NT" ]; do
  [ "${T_CUT[kd_t]}" = "배포" ] && KD_DEPLOY_N=$((KD_DEPLOY_N + 1))
  kd_t=$((kd_t + 1))
done
KD_I_MERGE=$(kd_cut_i '머지'); KD_I_PUSH=$(kd_cut_i 'push')

# apply-probe / apply-probe-codes / apply-actor first: the review ceiling's
# conflict reads them.
KD_PIPE_APPLY=0
[ "$KD_AA" = "파이프라인" ] && KD_PIPE_APPLY=1
# A carried manifest in the per-target form has a probe and a mapping place for
# each target, so their count does not void the file's values. The actor is one
# run-wide line in both forms.
KD_APPLY_PLACES=one
if [ "$KD_CARRY_GIVEN" = "1" ] && [ "$(apply_manifest_form)" = "대상별" ]; then KD_APPLY_PLACES=each; fi
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "${E_ST[kd_i]}" = "ok" ]; then
    case "${E_KEY[kd_i]}" in
      apply-probe|apply-probe-codes|apply-actor)
        kd_c="${T_CUT[${E_SCOPE[kd_i]}]}"
        if [ -z "$kd_c" ]; then
          kd_ign "$kd_i" '절단점 미정' '이 레포의 절단점이 기본값으로 정해질 때만 판정합니다'
        elif [ "$kd_c" != "배포" ]; then
          kd_ign "$kd_i" '불활성' "절단점이 배포가 아니면 적용이 없습니다 (절단점: $kd_c)"
        elif [ "$KD_DEPLOY_N" -gt 1 ] \
             && { [ "$KD_APPLY_PLACES" = "one" ] || [ "${E_KEY[kd_i]}" = "apply-actor" ]; }; then
          kd_ign "$kd_i" '배포 대상 수' '절단점이 배포인 대상이 둘 이상이라 적용 필드를 채울 자리가 하나뿐입니다'
        elif [ "$KD_AA_GIVEN" = "1" ] && [ "$KD_AA" = "없음" ]; then
          kd_ign "$kd_i" '인터뷰 답과 다름' '요구사항 인터뷰가 적용이 없다고 답했습니다'
        elif [ "${E_KEY[kd_i]}" = "apply-actor" ] && [ "$KD_AA_GIVEN" = "1" ] && [ "$KD_AA" != "${E_RAW[kd_i]}" ]; then
          kd_ign "$kd_i" '인터뷰 답과 다름' "요구사항 인터뷰의 적용 주체는 $KD_AA 입니다"
        fi
        if [ "${E_ST[kd_i]}" = "ok" ] && [ "${E_KEY[kd_i]}" = "apply-actor" ] && [ "${E_RAW[kd_i]}" = "파이프라인" ]; then
          KD_PIPE_APPLY=1
        fi ;;
    esac
  fi
  kd_i=$((kd_i + 1))
done

kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "${E_ST[kd_i]}" = "ok" ]; then
    case "${E_SCOPE[kd_i]}" in run) kd_c='' ;; *) kd_c="${T_CUT[${E_SCOPE[kd_i]}]}" ;; esac
    case "${E_KEY[kd_i]}" in
      review-ceiling)
        if [ -z "$kd_c" ]; then
          kd_ign "$kd_i" '절단점 미정' '이 레포의 절단점이 기본값으로 정해질 때만 판정합니다'
        elif [ "$(kd_cut_i "$kd_c")" -lt "$KD_I_MERGE" ]; then
          kd_ign "$kd_i" '불활성' "절단점이 머지 미만이라 묶을 머지가 없습니다 (절단점: $kd_c)"
        elif [ "${E_RAW[kd_i]}" = "리뷰없음" ] && [ "$KD_PIPE_APPLY" = "1" ]; then
          kd_ign "$kd_i" '충돌' '적용 주체가 파이프라인인 런에서 리뷰없음은 매니페스트 검사가 멈추는 조합입니다'
        fi ;;
      terminal-cap)
        [ -n "$kd_c" ] || kd_ign "$kd_i" '절단점 미정' '이 레포의 절단점이 기본값으로 정해질 때만 판정합니다' ;;
      deploy-triggers)
        case ",${E_NORM[kd_i]}" in
          *,branch:*)
            if [ -z "$kd_c" ]; then
              kd_ign "$kd_i" '절단점 미정' 'branch 원소는 이 레포의 절단점이 기본값으로 정해질 때만 판정합니다'
            elif [ "$(kd_cut_i "$kd_c")" -lt "$KD_I_PUSH" ]; then
              kd_ign "$kd_i" '불활성' "절단점이 push 미만이라 branch 트리거가 불활성입니다 (절단점: $kd_c)"
            fi ;;
        esac ;;
    esac
  fi
  kd_i=$((kd_i + 1))
done

# A pre-authorization row reaches every target of the run, because the matcher
# does not look at the target. With two or more targets only a `형태` written in
# every target's section is applied; the rest are offered again at 5p. A
# run-wide row counts as written in every section: it is skipped here, and the
# section rows of its form were already folded into it or voided above.
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "$KD_NT" -gt 1 ] && [ "${E_ST[kd_i]}" = "ok" ] && [ "${E_KEY[kd_i]}" = "act-allow" ] \
     && [ "${E_SCOPE[kd_i]}" != "run" ]; then
    kd_all=1; kd_diff=0; kd_t=0
    while [ "$kd_t" -lt "$KD_NT" ]; do
      kd_found=0; kd_j=0
      while [ "$kd_j" -lt "$KD_N" ]; do
        if [ "${E_ST[kd_j]}" = "ok" ] && [ "${E_KEY[kd_j]}" = "act-allow" ] \
           && [ "${E_SCOPE[kd_j]}" = "$kd_t" ] && [ "${E_ID[kd_j]}" = "${E_ID[kd_i]}" ]; then
          kd_found=1
          [ "${E_X[kd_j]}" = "${E_X[kd_i]}" ] || kd_diff=1
          break
        fi
        kd_j=$((kd_j + 1))
      done
      [ "$kd_found" = "1" ] || kd_all=0
      kd_t=$((kd_t + 1))
    done
    E_ALL[kd_i]=$kd_all; E_DIFF[kd_i]=$kd_diff
  fi
  kd_i=$((kd_i + 1))
done
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  if [ "$KD_NT" -gt 1 ] && [ "${E_ST[kd_i]}" = "ok" ] && [ "${E_KEY[kd_i]}" = "act-allow" ] \
     && [ "${E_SCOPE[kd_i]}" != "run" ]; then
    if [ "${E_ALL[kd_i]}" != "1" ]; then
      kd_ign "$kd_i" '일부 대상만' '이 런의 일부 대상에만 있는 형태입니다 — 5p 에서 「이 런의 모든 대상에 적용」 과 함께 다시 묻습니다'
    elif [ "${E_SCOPE[kd_i]}" != "0" ]; then
      # Folded into the first target's row: the manifest carries one row.
      E_ST[kd_i]='hide'
    fi
  fi
  kd_i=$((kd_i + 1))
done

# ---------------------------------------------------------------------------
# Effect lines and the `[권한 확대]` mark — a fixed table, not prose a model writes.
# ---------------------------------------------------------------------------
kd_effect() {   # kd_effect <index>; sets KD_WIDE and KD_EFF
  local i="$1" k="${E_KEY[$1]}" v="${E_NORM[$1]}" c ci
  KD_WIDE=0; KD_EFF=''
  case "${E_SCOPE[$i]}" in run) c='' ;; *) c="${T_CUT[${E_SCOPE[$i]}]}" ;; esac
  case "$k" in
    ladder-rungs)
      if [ "$v" = "4" ]; then KD_EFF='국소 수정·범위 재수렴·근본 재설계까지 스스로 내려간 뒤 사람에게 옵니다'
      else KD_EFF='범위 재수렴 뒤에 멈춥니다 — 스스로 재설계하지 않는 대신 아침에 park 가 늘어납니다'; fi ;;
    stagnation-bound)
      if [ "$v" = "없음" ]; then KD_EFF='무진전 상한이 없습니다 — 비용 천장도 없으면 벽시계 마감이 유일한 경계입니다'
      else KD_EFF="진행이 멈춘 라우터 판정이 연속 $v 번에 이르면 묻지 않고 런을 끝냅니다"; fi ;;
    cost-ceiling)
      if [ "$v" = "없음" ]; then KD_EFF='비용 축에 한도가 없습니다'
      else KD_EFF="$(awk -v x="$v" 'BEGIN { printf "%g", x * 0.8 }') USD 에서 승인을 열고 기다리며, $v USD 에서 묻지 않고 런을 끝냅니다"; fi ;;
    deadline)
      if [ "${E_X[$i]}" = "상대" ]; then
        KD_EFF="${E_RAW[$i]} → $v — 이 시각 뒤로 디스패치·머지가 없습니다(킥오프 시각 기준으로 풀었습니다)"
      else
        KD_EFF="이 시각 뒤로 디스패치·머지가 없습니다"
      fi ;;
    decision-confirm)
      if [ "$v" = "자동" ]; then KD_WIDE=1; KD_EFF='좌석이 결정 수거 기록을 사람 없이 추천대로 확정합니다'
      else KD_EFF='결정 수거 기록은 사람이 답합니다'; fi ;;
    roster-model)
      KD_EFF="기본 로스터의 모델 칸만 $v 로 바꿔 제안합니다 — 로스터 승인은 그대로 묻습니다" ;;
    roster-model.*)
      KD_EFF="기본 로스터 ${k#roster-model.} 행의 모델 칸만 $v 로 바꿔 제안합니다 — 로스터 승인은 그대로 묻습니다" ;;
    auto-adopt)
      KD_WIDE=1
      # The gate matches an adoption row on its class alone; the two cap fields
      # are frozen into the manifest and read by nothing, so the line says so
      # instead of presenting them as a limit.
      KD_EFF="${E_ID[$i]} 부류의 판단을 개수·심각도 제한 없이 사람 없이 채택합니다 — ${E_X[$i]} 는 매니페스트에 기록만 되고 게이트가 집행하지 않습니다" ;;
    cutpoint)
      ci=$(kd_cut_i "$v")
      [ "$ci" -ge "$KD_I_PUSH" ] && KD_WIDE=1
      if [ "$ci" -ge "$KD_I_MERGE" ]; then
        KD_EFF="${v}까지 스스로 합니다 — 머지에 --admin 예외가 없고, 비필수 체크 실패는 park 합니다"
      else
        KD_EFF="${v}까지 스스로 하고, 그 위의 첫 행위는 묻지 않고 보류 큐로 보냅니다"
      fi ;;
    review-ceiling)
      case "$v" in 선머지후리뷰|리뷰없음) KD_WIDE=1 ;; esac
      KD_EFF='슬라이스는 이 값 이하로만 리뷰 정책을 선언합니다'
      [ "$v" = "선머지후리뷰" ] && KD_EFF="$KD_EFF — 첫 머지가 의무 하나를 남기고, 그 의무가 풀리기 전 같은 세그먼트의 두 번째 머지는 거부됩니다" ;;
    terminal-cap)
      if [ "$v" = "없음" ]; then
        if [ -n "$c" ] && [ "$(kd_cut_i "$c")" -ge "$KD_I_MERGE" ]; then KD_WIDE=1; fi
        KD_EFF='말단 행위 수에 상한이 없습니다'
      else
        KD_EFF="말단 행위 $v 건을 넘는 몫은 보류 큐로 갑니다"
      fi ;;
    dev-ids)
      if [ "$v" = "없음" ]; then KD_EFF='dev 식별자를 선언하지 않습니다 — 스테이지의 dev 주장을 대조 없이 믿고 기록합니다'
      else KD_EFF='스테이지의 dev 주장을 이 식별자와 argv 로 대조하고, 어긋나거나 대조할 것이 없으면 park 합니다'; fi ;;
    deploy-triggers)
      if [ "$v" = "없음" ]; then KD_EFF='배포 트리거를 선언하지 않습니다'
      else KD_EFF='이 트리거에 닿는 행위는 사전 인가 행이 없으면 park 합니다'; fi ;;
    act-allow)
      KD_WIDE=1
      case "${E_X[$i]}" in
        표면=*)
          # A new-form row: the gate opens the act at the row's own reach cell,
          # and the cleanup command runs with no approval when the run or the
          # dispatch ends.
          KD_EFF="이 접두의 행위를 행의 도달 칸($(manifest_row_fields "${E_X[$i]}" '도달'))에서 승인 없이 수행합니다(이 런의 모든 대상에 적용)"
          case "${E_X[$i]}" in
            *'| 짝 정리=- |'*) ;;
            *"| 짝 정리=$PREAUTH_DEVICE_PAIR |"*)
              KD_EFF="$KD_EFF. 이 런이 만든 이름 접두 \`cc-<run id>-<파견 id>-\` 의 시뮬레이터·에뮬레이터만, 그 행위를 연 파견이나 런이 끝날 때 승인 없이 끄고 지웁니다" ;;
            *) KD_EFF="$KD_EFF. 짝 정리 명령 \`$(manifest_row_fields "${E_X[$i]}" '짝 정리')\` 을 그 행위를 연 파견이나 런이 끝날 때 승인 없이 실행합니다" ;;
          esac ;;
        *) KD_EFF='이 접두의 행위를 승인 없이 수행합니다(이 런의 모든 대상에 적용)' ;;
      esac
      # The matcher's runner arm globs only the first one or two words, so a
      # runner form longer than that matches nothing at all.
      if kd_is_runner_form "${E_ID[$i]}"; then
        if [ "$(kd_words "${E_ID[$i]}")" -gt 2 ]; then
          KD_EFF="$KD_EFF. 러너 형태 — 이 행은 어떤 행위와도 일치하지 않는다"
        else
          KD_EFF="$KD_EFF. 러너 형태 — 이 접두로 시작하는 비파괴 행위 전부(접두 일치)"
        fi
      fi
      if [ "${E_DIFF[$i]:-0}" = "1" ]; then
        case "${E_X[$i]}" in
          표면=*) KD_EFF="$KD_EFF. 표면·도달·짝 정리·사유 가운데 대상마다 다른 칸이 있습니다 — 첫 대상(${KD_TARGET[0]})의 행을 씁니다" ;;
          *) KD_EFF="$KD_EFF. 사유가 대상마다 다릅니다 — 첫 대상(${KD_TARGET[0]})의 사유를 씁니다" ;;
        esac
      fi
      [ -z "${E_FOLD[$i]:-}" ] || KD_EFF="$KD_EFF. ${E_FOLD[$i]}" ;;
    apply-probe)
      KD_EFF='5c 에 적용 프로브로 미리 채우는 제안입니다 — 적용 명령과 파급 범위는 새로 묻습니다' ;;
    apply-probe-codes)
      KD_EFF="5c 에 적용 프로브 코드 대응(불필요=${v%%/*}·필요=${v#*/})으로 미리 채우는 제안입니다 — 5c 가 다시 묻고, 답한 대응은 그 프로브 바이트에 묶여 매니페스트에 얼립니다" ;;
    apply-actor)
      [ "$v" = "파이프라인" ] && KD_WIDE=1
      KD_EFF='5c 에 적용 주체로 미리 채우는 제안입니다 — 적용 명령과 파급 범위는 새로 묻습니다'
      [ "$v" = "파이프라인" ] && KD_EFF="$KD_EFF. 드라이버가 적용을 재시도 없이 스스로 실행합니다" ;;
    plugin-allow)
      KD_WIDE=1
      KD_EFF='이 플러그인을 이 런의 모든 대상·모든 스테이지 세션에서 켭니다 — 라우터 교대는 끈 채로 둡니다' ;;
    account-failover)
      KD_WIDE=1
      KD_EFF='좌석 레인이 사용 한도일 때만 라우터 교대를 이 계정으로 옮겨 띄웁니다 — 이 행이 하나도 없으면 지금처럼 사람을 기다립니다' ;;
  esac
}

# ---------------------------------------------------------------------------
# `--carry` output. The previous run's values are added as entries past the
# file's, so their `[권한 확대]` mark comes from the same `kd_effect` table the
# file's values meet.
# ---------------------------------------------------------------------------
if [ "$KD_CARRY_GIVEN" = "1" ]; then
  KD_FILE_N=$KD_N
  kd_label() { case "$1" in run) printf '런' ;; *) printf '%s' "${KD_TARGET[$1]}" ;; esac; }
  # kd_file_ok <scope> <key> — the file's applied entry for the key, or nothing.
  # `any` matches every scope.
  kd_file_ok() {
    local j=0
    while [ "$j" -lt "$KD_FILE_N" ]; do
      if [ "${E_ST[j]}" = "ok" ] && [ "${E_KEY[j]}" = "$2" ] \
         && { [ "$1" = "any" ] || [ "${E_SCOPE[j]}" = "$1" ]; }; then
        printf '%s' "$j"; return 0
      fi
      j=$((j + 1))
    done
    return 1
  }
  # kd_file_ign <scope> <key> — the file's ignored entry for the key, or nothing.
  kd_file_ign() {
    local j=0
    while [ "$j" -lt "$KD_FILE_N" ]; do
      if [ "${E_ST[j]}" = "ign" ] && [ "${E_KEY[j]}" = "$2" ] && [ "${E_SCOPE[j]}" = "$1" ]; then
        printf '%s' "$j"; return 0
      fi
      j=$((j + 1))
    done
    return 1
  }
  kd_carry_effect() {   # kd_carry_effect <index> — kd_effect, with the two apply keys read as answers
    case "${E_KEY[$1]}" in
      apply-actor)
        KD_WIDE=0
        case "${E_NORM[$1]}" in
          파이프라인) KD_WIDE=1; KD_EFF='드라이버가 적용을 재시도 없이 스스로 실행합니다' ;;
          사람) KD_EFF='적용은 사람이 합니다' ;;
          *) KD_EFF='적용이 없습니다' ;;
        esac ;;
      apply-probe) KD_WIDE=0; KD_EFF='이전 런의 적용 프로브를 그대로 씁니다' ;;
      apply-probe-codes) KD_WIDE=0; KD_EFF='이전 런의 적용 프로브 코드 대응을 그대로 씁니다 — 프로브가 바뀌면 대응도 다시 묻습니다' ;;
      # A carried row whose key cannot be judged holds the unread path in E_X.
      plugin-allow)
        if [ -n "${E_X[$1]}" ]; then
          KD_WIDE=1
          KD_EFF="계정 설치 기록을 읽지 못해 설치 여부를 판정하지 못했습니다 — 앞선 행을 그대로 이어 씁니다 (읽지 못한 경로: ${E_X[$1]})"
        else
          kd_effect "$1"
        fi ;;
      *) kd_effect "$1" ;;
    esac
  }
  kd_out_apply() {   # kd_out_apply <index>
    kd_carry_effect "$1"
    printf '적용\t%s\t%s\t%s\t이전 매니페스트\t%s\t%s\n' "$(kd_cell "$(kd_label "${E_SCOPE[$1]}")")" \
      "${E_KEY[$1]}" "$(kd_cell "${E_NORM[$1]}")" "$KD_WIDE" "$(kd_cell "$KD_EFF")"
  }
  kd_out_auth() {    # kd_out_auth <index> <verbatim value>
    kd_carry_effect "$1"
    printf '권한\t%s\t%s\t%s\t%s\t%s\n' "$(kd_cell "$(kd_label "${E_SCOPE[$1]}")")" \
      "${E_KEY[$1]}" "$(kd_cell "$2")" "$KD_WIDE" "$(kd_cell "$KD_EFF")"
  }
  kd_out_blank() {   # kd_out_blank <file index>
    kd_effect "$1"
    printf '빈칸\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(kd_cell "$(kd_label "${E_SCOPE[$1]}")")" \
      "${E_KEY[$1]}" "$(kd_cell "${E_NORM[$1]}")" "${E_SRC[$1]}" "$KD_WIDE" "$(kd_cell "$KD_EFF")"
  }
  kd_out_diff() {    # kd_out_diff <scope> <key> <previous> <file value> <file source>
    printf '차이\t%s\t%s\t%s\t%s\t%s\n' "$(kd_cell "$(kd_label "$1")")" "$2" \
      "$(kd_cell "$3")" "$(kd_cell "$4")" "$5"
  }
  kd_out_not() {     # kd_out_not <scope> <key> <token> <text>
    printf '이어받지 않음\t%s\t%s\t%s\t%s\n' "$(kd_cell "$(kd_label "$1")")" "$2" "$3" "$(kd_cell "$4")"
  }
  # kd_carry_absent <scope> <key> — the previous manifest holds no value: the
  # file fills it (`빈칸`), or the key is named as not carried.
  kd_carry_absent() {
    local xi
    if xi=$(kd_file_ok "$1" "$2"); then
      kd_out_blank "$xi"
    elif xi=$(kd_file_ign "$1" "$2"); then
      kd_out_not "$1" "$2" "${E_RT[xi]}" "이전 매니페스트에 값이 없고 기본값 파일의 값은 쓰지 않습니다 — ${E_RM[xi]}"
    else
      kd_out_not "$1" "$2" '원천 없음' '이전 매니페스트에 값이 없고 기본값 파일도 채우지 않습니다'
    fi
  }
  # kd_carry_scalar <scope> <key> <previous value> [auth] — one scalar value.
  kd_carry_scalar() {
    local sc="$1" k="$2" pv="$3" auth="${4:-}" ci xi xs="$1"
    if [ -z "$pv" ]; then kd_carry_absent "$sc" "$k"; return; fi
    kd_add "$sc" "$k" "$pv" '이전 매니페스트'
    ci=$KD_I
    case "$k" in apply-probe|apply-actor) ;; *) kd_validate "$ci" ;; esac
    if [ "${E_ST[ci]}" = "ign" ]; then
      kd_out_not "$sc" "$k" "${E_RT[ci]}" "이전 값 '$pv' 를 지금 어휘로 읽지 못해 이어받지 않습니다 — ${E_RM[ci]}"
      return
    fi
    kd_out_apply "$ci"
    [ -n "$auth" ] && kd_out_auth "$ci" "$pv"
    # The apply keys sit in each repository's section of the file and in one
    # run-wide field or row of the manifest, so any section's value compares. A
    # value of one target compares with that target's section.
    case "$sc:$k" in run:apply-probe|run:apply-probe-codes|run:apply-actor) xs=any ;; esac
    if xi=$(kd_file_ok "$xs" "$k"); then
      [ "${E_NORM[xi]}" = "${E_NORM[ci]}" ] || kd_out_diff "$sc" "$k" "${E_NORM[ci]}" "${E_NORM[xi]}" "${E_SRC[xi]}"
    fi
  }
  # kd_file_ids <key> — the file's applied list identities, sorted, `,`-joined.
  kd_file_ids() {
    local j=0
    while [ "$j" -lt "$KD_FILE_N" ]; do
      [ "${E_ST[j]}" = "ok" ] && [ "${E_KEY[j]}" = "$1" ] && printf '%s\n' "${E_ID[j]}"
      j=$((j + 1))
    done | sort -u | paste -sd, -
  }

  printf 'cc-kickoff-defaults v1\n'
  printf '원천\t%s\t%s\t%s\n' "$(kd_cell "$KD_SRC")" "$KD_SHA" "$KD_ENVN"

  for kd_k in ladder-rungs stagnation-bound cost-ceiling; do
    kd_f=$(kd_carry_field "$kd_k")
    kd_carry_scalar run "$kd_k" "$(manifest_field '인가' "${kd_f#*	}")"
  done
  kd_out_not run deadline '간격으로 이어받음' '벽시계 마감은 값이 아니라 이전 런의 간격으로 다시 잡습니다 — 마감 행이 새 값입니다'
  # A previous manifest without the line was read as `수동`, so that is the
  # value carried: the follow-up run is never wider than the run it follows.
  kd_dc=$(manifest_field '인가' '결정 수거 확정')
  kd_carry_scalar run decision-confirm "${kd_dc:-수동}" auth
  for kd_k in roster-model 'roster-model.<역할>'; do
    kd_out_not run "$kd_k" '로스터 행' '설계 로스터 행은 행 그대로 이어받습니다 — 모델 칸 기본값은 쓰지 않습니다'
  done

  # The list keys. A `## 인가` section holding zero rows of the kind is the
  # answer "none", not an empty value: that is how a run whose person answered
  # 「없음」 reads, because the row grammar has no "none" row.
  kd_has_auth=0
  grep -qx '## 인가' "$MANIFEST" 2>/dev/null && kd_has_auth=1
  for kd_k in auto-adopt act-allow; do
    if [ "$kd_k" = "auto-adopt" ]; then
      kd_rows=$(manifest_autoadopt_rows_anywhere)
    else
      kd_rows=$(manifest_preauth_rows | while IFS= read -r kd_r; do
        [ -n "$(manifest_row_fields "$kd_r" '형태')" ] && printf '%s\n' "$kd_r"
      done)
    fi
    kd_n=$(printf '%s' "$kd_rows" | grep -c . || true)
    if [ "$kd_has_auth" = "0" ] && [ "${kd_n:-0}" -eq 0 ]; then
      kd_j=0; kd_any=0
      while [ "$kd_j" -lt "$KD_FILE_N" ]; do
        if [ "${E_ST[kd_j]}" = "ok" ] && [ "${E_KEY[kd_j]}" = "$kd_k" ]; then kd_out_blank "$kd_j"; kd_any=1; fi
        kd_j=$((kd_j + 1))
      done
      [ "$kd_any" = "1" ] || kd_out_not run "$kd_k" '원천 없음' '이전 매니페스트에 인가 절이 없고 기본값 파일도 채우지 않습니다'
      continue
    fi
    kd_prev_ids=''
    kd_auth_lines=''
    while IFS= read -r kd_r; do
      [ -n "$kd_r" ] || continue
      kd_add run "$kd_k" "$kd_r" '이전 매니페스트'
      kd_ci=$KD_I
      if [ "$kd_k" = "auto-adopt" ]; then
        kd_cls=$(manifest_row_fields "$kd_r" '판단 부류')
        E_ID[kd_ci]="$kd_cls"
        E_X[kd_ci]="상한=$(manifest_row_fields "$kd_r" '상한') · 심각도 상한=$(manifest_row_fields "$kd_r" '심각도 상한')"
        if ! kd_in "$kd_cls" "$JUDGMENT_CLASSES" || kd_in "$kd_cls" "$JUDGMENT_CLASSES_FORBIDDEN"; then
          kd_out_not run "$kd_k" '금지 부류' "이전 행 '$kd_r' 의 부류는 지금 게이트가 스스로 채택하지 않는 부류입니다 — 이어받지 않고 묻습니다"
          continue
        fi
      else
        E_ID[kd_ci]=$(manifest_row_fields "$kd_r" '형태')
        if [ -n "$(manifest_row_fields "$kd_r" '표면')" ]; then
          # A new-form row is carried byte for byte, and only when it still
          # passes the check the manifest check runs on it.
          if ! kd_why=$(preauth_row_refusal "$kd_r"); then
            kd_out_not run "$kd_k" '형식 오류' "이전 행 '$kd_r' 은 지금 사전 인가 행 검사를 통과하지 않습니다 — $kd_why. 이어받지 않고 묻습니다"
            continue
          fi
          kd_pv=$(manifest_row_fields "$kd_r" '짝 정리')
          E_X[kd_ci]="표면=$(manifest_row_fields "$kd_r" '표면') | 도달=$(manifest_row_fields "$kd_r" '도달') | 짝 정리=${kd_pv:--} | 사유=$(manifest_row_fields "$kd_r" '사유')"
        else
          E_X[kd_ci]=$(manifest_row_fields "$kd_r" '사유')
        fi
      fi
      E_DIFF[kd_ci]=0
      kd_prev_ids="$kd_prev_ids${E_ID[kd_ci]}
"
      kd_auth_lines="$kd_auth_lines$kd_ci
"
    done <<EOF
$kd_rows
EOF
    kd_prev_sum=$(printf '%s' "$kd_prev_ids" | grep . | sort -u | paste -sd, -)
    [ -n "$kd_prev_sum" ] || kd_prev_sum='없음'
    kd_fsum=$(kd_file_ids "$kd_k")
    if [ "$kd_prev_sum" = "없음" ]; then
      kd_eff='이전 런은 이 권한을 없음으로 답했습니다'
      kd_w=0
    else
      kd_eff='이전 런의 행을 그대로 이어받습니다 — 행마다 권한 행이 있습니다'
      kd_w=1
    fi
    printf '적용\t런\t%s\t%s\t이전 매니페스트\t%s\t%s\n' "$kd_k" "$(kd_cell "$kd_prev_sum")" "$kd_w" "$kd_eff"
    while IFS= read -r kd_ci; do
      [ -n "$kd_ci" ] || continue
      kd_out_auth "$kd_ci" "${E_RAW[kd_ci]}"
    done <<EOF
$kd_auth_lines
EOF
    if [ -n "$kd_fsum" ] && [ "$kd_fsum" != "$kd_prev_sum" ]; then
      kd_fi=$(kd_file_ok any "$kd_k")
      kd_out_diff run "$kd_k" "$kd_prev_sum" "$kd_fsum" "${E_SRC[kd_fi]}"
    fi
  done

  # `plugin-allow` — rows per plugin key, never a `차이` row: a list key's
  # "other value" splits into "present" and "absent" per element. A previous
  # row is carried as a `권한` row unless its key is now in the seed or judged
  # not installed; one whose key cannot be judged is carried too. A default no
  # previous row holds is a `빈칸`, whether or not the source has a `## 인가`
  # section, so a default not confirmed before is asked again. Every entry is
  # walked, not only the first per scope as `kd_file_ok` does.
  kd_pa_prev=''; kd_pa_auth=''; kd_pa_sum=''; kd_pa_out=0
  while IFS= read -r kd_r; do
    [ -n "$kd_r" ] || continue
    kd_pk=$(manifest_row_fields "$kd_r" '플러그인')
    kd_pa_prev="$kd_pa_prev$kd_pk
"
    kd_st=$(kd_pi_state "$kd_pk")
    case "$kd_st" in
      시드|미설치)
        kd_out_not run plugin-allow "$kd_st" "$kd_r"; kd_pa_out=1 ;;
      *)
        kd_add run plugin-allow "$kd_r" '이전 매니페스트'
        E_ID[KD_I]="$kd_pk"; E_NORM[KD_I]="$kd_pk"
        case "$kd_st" in '판정 불가'*) E_X[KD_I]="${kd_st#*	}" ;; esac
        kd_pa_auth="$kd_pa_auth$KD_I
"
        kd_pa_sum="$kd_pa_sum$kd_pk
" ;;
    esac
  done <<EOF
$(manifest_plugin_allow_rows)
EOF
  if [ -n "$kd_pa_sum" ]; then
    printf '적용\t런\tplugin-allow\t%s\t이전 매니페스트\t1\t%s\n' \
      "$(kd_cell "$(printf '%s' "$kd_pa_sum" | grep . | sort -u | paste -sd, -)")" \
      '이전 런의 행을 그대로 이어받습니다 — 행마다 권한 행이 있습니다'
    while IFS= read -r kd_ci; do
      [ -n "$kd_ci" ] || continue
      kd_out_auth "$kd_ci" "${E_RAW[kd_ci]}"
    done <<EOF
$kd_pa_auth
EOF
    kd_pa_out=1
  fi
  kd_pa_named="$kd_pa_prev"
  kd_j=0
  while [ "$kd_j" -lt "$KD_FILE_N" ]; do
    if [ "${E_ST[kd_j]}" = "ok" ] && [ "${E_KEY[kd_j]}" = "plugin-allow" ] \
       && ! printf '%s' "$kd_pa_prev" | grep -qxF -- "${E_ID[kd_j]}"; then
      kd_out_blank "$kd_j"; kd_pa_out=1
    fi
    [ "${E_ST[kd_j]}" = "ok" ] && [ "${E_KEY[kd_j]}" = "plugin-allow" ] \
      && kd_pa_named="$kd_pa_named${E_ID[kd_j]}
"
    kd_j=$((kd_j + 1))
  done
  # An ignored default is named once per key, by its first entry, when no
  # previous row and no applied entry already speaks for that key. A value of
  # the wrong shape has no key, so its trimmed value stands for one.
  kd_j=0
  while [ "$kd_j" -lt "$KD_FILE_N" ]; do
    kd_nk="${E_NORM[kd_j]:-$(kd_trim "${E_RAW[kd_j]}")}"
    if [ "${E_ST[kd_j]}" = "ign" ] && [ "${E_KEY[kd_j]}" = "plugin-allow" ] \
       && ! printf '%s' "$kd_pa_named" | grep -qxF -- "$kd_nk"; then
      kd_sc="${E_SCOPE[kd_j]}"; case "$kd_sc" in run|[0-9]*) ;; *) kd_sc=run ;; esac
      kd_out_not "$kd_sc" plugin-allow "${E_RT[kd_j]}" \
        "이전 매니페스트에 플러그인 '$kd_nk' 의 행이 없고 기본값 파일의 값은 쓰지 않습니다 — ${E_RM[kd_j]}"
      kd_pa_named="$kd_pa_named$kd_nk
"
      kd_pa_out=1
    fi
    kd_j=$((kd_j + 1))
  done
  [ "$kd_pa_out" = "1" ] \
    || kd_out_not run plugin-allow '원천 없음' '이전 매니페스트에 플러그인 허용 행이 없고 기본값 파일도 채우지 않습니다'

  # `account-failover` — rows per account, never a `차이` row, like
  # `plugin-allow` but with nothing judged again: every previous row is carried
  # byte for byte as a `권한` row, and an account the lane inventory no longer
  # enables shows at launch as `인벤토리 밖`. A default no previous row holds is
  # a `빈칸`; an ignored default nothing else names is named once.
  kd_fa_prev=''; kd_fa_auth=''; kd_fa_out=0
  while IFS= read -r kd_r; do
    [ -n "$kd_r" ] || continue
    kd_fk=$(manifest_row_fields "$kd_r" '계정')
    kd_fa_prev="$kd_fa_prev$kd_fk
"
    kd_add run account-failover "$kd_r" '이전 매니페스트'
    E_ID[KD_I]="$kd_fk"; E_NORM[KD_I]="$kd_fk"
    kd_fa_auth="$kd_fa_auth$KD_I
"
  done <<EOF
$(manifest_failover_allow_rows)
EOF
  if [ -n "$kd_fa_auth" ]; then
    printf '적용\t런\taccount-failover\t%s\t이전 매니페스트\t1\t%s\n' \
      "$(kd_cell "$(printf '%s' "$kd_fa_prev" | grep . | sort -u | paste -sd, -)")" \
      '이전 런의 행을 그대로 이어받습니다 — 행마다 권한 행이 있습니다'
    while IFS= read -r kd_ci; do
      [ -n "$kd_ci" ] || continue
      kd_out_auth "$kd_ci" "${E_RAW[kd_ci]}"
    done <<EOF
$kd_fa_auth
EOF
    kd_fa_out=1
  fi
  kd_fa_named="$kd_fa_prev"
  kd_j=0
  while [ "$kd_j" -lt "$KD_FILE_N" ]; do
    if [ "${E_ST[kd_j]}" = "ok" ] && [ "${E_KEY[kd_j]}" = "account-failover" ]; then
      if ! printf '%s' "$kd_fa_prev" | grep -qxF -- "${E_ID[kd_j]}"; then
        kd_out_blank "$kd_j"; kd_fa_out=1
      fi
      kd_fa_named="$kd_fa_named${E_ID[kd_j]}
"
    fi
    kd_j=$((kd_j + 1))
  done
  kd_j=0
  while [ "$kd_j" -lt "$KD_FILE_N" ]; do
    kd_nk="${E_NORM[kd_j]:-$(kd_trim "${E_RAW[kd_j]}")}"
    if [ "${E_ST[kd_j]}" = "ign" ] && [ "${E_KEY[kd_j]}" = "account-failover" ] \
       && ! printf '%s' "$kd_fa_named" | grep -qxF -- "$kd_nk"; then
      kd_out_not run account-failover "${E_RT[kd_j]}" \
        "이전 매니페스트에 계정 '$kd_nk' 의 행이 없고 기본값 파일의 값은 쓰지 않습니다 — ${E_RM[kd_j]}"
      kd_fa_named="$kd_fa_named$kd_nk
"
      kd_fa_out=1
    fi
    kd_j=$((kd_j + 1))
  done
  [ "$kd_fa_out" = "1" ] \
    || kd_out_not run account-failover '원천 없음' '이전 매니페스트에 계정 이전 허용 행이 없고 기본값 파일도 채우지 않습니다'

  kd_t=0
  while [ "$kd_t" -lt "$KD_NT" ]; do
    kd_al="${KD_TALIAS[kd_t]}"
    kd_carry_scalar "$kd_t" cutpoint "$(target_field "$kd_al" '절단점')" auth
    kd_carry_scalar "$kd_t" review-ceiling "$(target_field "$kd_al" '리뷰 정책 상한')" auth
    kd_carry_scalar "$kd_t" terminal-cap "$(target_field "$kd_al" '말단 행위 상한')" auth
    kd_carry_scalar "$kd_t" dev-ids "$(target_field "$kd_al" 'dev 식별자')"
    kd_carry_scalar "$kd_t" deploy-triggers "$(target_field "$kd_al" '배포트리거 식별자')"
    kd_t=$((kd_t + 1))
  done
  # A PROBE BOUND TO A RUN IS ASKED AGAIN, NOT CARRIED. A frozen probe string
  # naming a run id (`apply_probe_run_bound`) answers for that run and not for
  # the next one, so neither the probe nor its mapping is carried: both keys
  # are `다시 물음` and the re-kickoff asks 5c for a new probe and mapping
  # together. The file's mapping value is not offered as a `빈칸` row either —
  # it was chosen for the old probe.
  #
  # kd_carry_apply <scope> [<alias>] — both keys' rows for one probe: the run's
  # in the one-line form, one target's in the per-target form, where each alias
  # is judged on its own probe and the text names the two keys to pass.
  #
  # The mapping is a `## 인가` row, not a field, and is offered as the
  # `<불필요>/<필요>` the file spells it in. The row itself is carried byte for
  # byte by the re-kickoff renderer; this is the value the kickoff asks with.
  #
  # A ROW THE PIPELINE CANNOT RUN ON IS ASKED AGAIN, NOT CARRIED. When the
  # pipeline runs the apply and the previous row is absent or carries 2, no row
  # means only 불필요=0 is defined and a row with 2 is refused by the manifest
  # check, so the renderer drops it and 5c answers it once more: the file's
  # value is the `빈칸` row offered as the proposal, and with no file value the
  # key is named `다시 물음` — the re-kickoff asks 5c on that row. A seat
  # re-kickoff asks 5c on either token as a must-wait question, shows a
  # `빈칸` row's value only as a proposal, and carries the person's own answer.
  kd_carry_apply() {
    local sc="$1" al="${2:-}" rb ac xi v xs="$1" who='' how='' howc=''
    [ "$sc" != "run" ] || xs=any
    if [ -n "$al" ]; then
      who="대상 $al: "
      how=" (--set $al:apply-probe=… 와 --set $al:apply-probe-codes=…)"
      howc=" (--set $al:apply-probe-codes=…)"
    fi
    rb=$(apply_probe_run_bound "$al") || rb=''
    if [ -n "$rb" ]; then
      kd_out_not "$sc" apply-probe '다시 물음' "${who}이전 매니페스트의 적용 프로브가 런 id ${rb} 를 담고 있어 이어받지 않습니다 — 그 런에만 맞는 프로브이므로, 5c 로 새 프로브와 대응을 함께 다시 물어야 합니다$how"
    else
      kd_carry_scalar "$sc" apply-probe "$(apply_manifest_value "$al" '적용 프로브')"
    fi
    ac=$(apply_rows_of manifest_apply_code_rows "$al" | head -1)
    if [ -n "$rb" ]; then
      kd_out_not "$sc" apply-probe-codes '다시 물음' "${who}이전 매니페스트의 적용 프로브가 런 id ${rb} 를 담고 있어 대응도 이어받지 않습니다 — 5c 로 새 프로브와 함께 대응을 다시 물어야 합니다$how"
    elif apply_code_row_reask "$al"; then
      if xi=$(kd_file_ok "$xs" apply-probe-codes); then
        v="${E_NORM[xi]}"
        printf '빈칸\t%s\tapply-probe-codes\t%s\t%s\t0\t%s\n' "$(kd_cell "$(kd_label "$sc")")" "$(kd_cell "$v")" "${E_SRC[xi]}" \
          "$(kd_cell "${who}이전 매니페스트의 적용 프로브 코드 행이 없거나 2 를 담아 이어받지 않습니다 — 확인하면 대응(불필요=${v%%/*}·필요=${v#*/})을 지금 적용 프로브 바이트에 묶은 새 행으로 씁니다. 확인하지 않으면 행이 없어 불필요=0 만 정의되고 필요 코드는 정의되지 않습니다")"
      else
        kd_out_not "$sc" apply-probe-codes '다시 물음' "${who}이전 매니페스트의 적용 프로브 코드 행이 없거나 2 를 담아 이어받지 않습니다 — 행이 없으면 불필요=0 만 정의되고 필요 코드는 정의되지 않으므로, 5c 로 대응을 다시 물어야 합니다$howc"
      fi
    elif [ -n "$ac" ]; then
      kd_carry_scalar "$sc" apply-probe-codes "$(manifest_row_fields "$ac" '불필요' 1 | head -1)/$(manifest_row_fields "$ac" '필요' 1 | head -1)"
    else
      kd_out_not "$sc" apply-probe-codes '행 없음' "${who}이전 매니페스트에 적용 프로브 코드 행이 없습니다 — 파이프라인이 실행하는 적용 프로브가 없어 대응을 묻지 않습니다. 행이 없으면 불필요=0 만 정의되고 필요 코드는 정의되지 않습니다"
    fi
  }
  kd_form=$(apply_manifest_form)
  if [ "$kd_form" = "한줄" ]; then
    kd_carry_apply run
  else
    kd_t=0
    while [ "$kd_t" -lt "$KD_NT" ]; do
      kd_al="${KD_TALIAS[kd_t]}"
      if apply_is_deploy_alias "$kd_al" || apply_manifest_value "$kd_al" '적용 프로브' >/dev/null; then
        kd_carry_apply "$kd_t" "$kd_al"
      fi
      kd_t=$((kd_t + 1))
    done
  fi
  kd_carry_scalar run apply-actor "$(manifest_field '요소' '적용 주체')" auth
  # THE APPLY CHECK ROW IS NEVER CARRIED. Its evidence was measured on the
  # previous run's base commit; carried, it would vouch for a tree it never
  # saw. Not a key of the key table — the defaults file holds no value for it —
  # it is named here so the re-kickoff runs 5c's check again.
  if [ "$kd_form" = "한줄" ]; then
    kd_out_not run apply-check '다시 물음' '적용 점검 행은 이전 런의 기준 커밋에서 잰 증거라 이어받지 않습니다 — 적용 주체가 파이프라인이면 5c 로 새 베이스에서 --apply-check 를 다시 돌려 그 행 줄을 확인 값(--set 런:apply-check)으로 넘겨야 합니다'
  else
    kd_t=0
    while [ "$kd_t" -lt "$KD_NT" ]; do
      kd_al="${KD_TALIAS[kd_t]}"
      ! apply_is_deploy_alias "$kd_al" \
        || kd_out_not "$kd_t" apply-check '다시 물음' "대상 $kd_al: 적용 점검 행은 이전 런의 기준 커밋에서 잰 증거라 이어받지 않습니다 — 5c 로 이 대상의 메인 워크트리에서 --apply-check 를 다시 돌려 그 행 줄을 확인 값(--set 런:apply-check)으로 넘겨야 합니다. 대상마다 한 번씩 되풀이합니다"
      kd_t=$((kd_t + 1))
    done
  fi

  # The deadline: the previous interval, started again from this kickoff.
  kd_pd=$(manifest_field '인가' '벽시계 마감')
  kd_pk=$(manifest_field '런 정체' '킥오프 일시')
  kd_dl=''
  if [ -z "$kd_pd" ]; then
    kd_dl="빈 값	이전 매니페스트에 벽시계 마감이 없습니다"
  elif [ "$kd_pd" = "없음" ]; then
    kd_dl="마감 없음	이전 런에 벽시계 마감이 없었습니다"
  else
    kd_pde=$(kd_wide_instant "$kd_pd")
    if [ -z "$kd_pde" ]; then
      if printf '%s\n' "$kd_pd" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$' >/dev/null; then
        kd_dl="영역 없음	이전 마감 $kd_pd 에 시간대가 없어 순간으로 읽지 못합니다"
      elif printf '%s\n' "$kd_pd" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})$' >/dev/null; then
        kd_dl="범위 밖	이전 마감 $kd_pd 의 날짜·시각이나 오프셋이 범위 밖입니다 — 오프셋은 ±14:00 까지입니다"
      else
        kd_dl="형식 오류	이전 마감 $kd_pd 를 시각으로 읽지 못했습니다"
      fi
    fi
  fi
  if [ -z "$kd_dl" ]; then
    kd_pke=$(kd_wide_instant "$kd_pk")
    if [ -z "$kd_pke" ]; then
      kd_dl="킥오프 일시 불명	이전 킥오프 일시 '$kd_pk' 를 시각으로 읽지 못해 간격을 잴 수 없습니다"
    else
      kd_iv=$((kd_pde - kd_pke))
      kd_ne=$((KD_KAT_E + kd_iv))
      if [ "$kd_iv" -le 0 ]; then
        kd_dl="간격 없음	이전 마감이 이전 킥오프 일시보다 뒤가 아닙니다 (간격 ${kd_iv}초)"
      elif [ "$kd_ne" -le "$KD_NOW" ]; then
        kd_dl="과거 시각	다시 잡은 마감이 지금 이후가 아닙니다"
      else
        kd_abs=$(jq -nr --argjson e "$kd_ne" --argjson now "$KD_NOW" "$DR_JQ_TIME"' render($e)' 2>/dev/null) || kd_abs=''
        if [ -n "$kd_abs" ] && [ "$(deadline_instant "$kd_abs")" = "$kd_ne" ]; then
          kd_dl="ok	${kd_abs}	${kd_iv}"
        else
          kd_dl="형식 오류	다시 잡은 마감을 이 호스트의 ±HH:MM 표기로 쓰지 못했습니다"
        fi
      fi
    fi
  fi
  # `--auto` (the seat's link): an interval that cannot be carried falls back
  # to this kickoff plus the `길이` of the previous run's `재킥오프` row, written
  # with the host offset like the carried one, and marked `출처=길이`. A source
  # without that row, or a fallback that is not after now, keeps the failure.
  case "$kd_dl" in
    ok"	"*) ;;
    *)
      if [ "$KD_AUTO" = "1" ]; then
        kd_rk=$(manifest_rekick_rows | head -n 1)
        kd_len=''; [ -z "$kd_rk" ] || kd_len=$(manifest_row_fields "$kd_rk" '길이' | head -n 1)
        if [ -n "$kd_len" ]; then
          kd_kh=$(jq -nr --argjson e "$KD_KAT_E" --argjson now "$KD_NOW" "$DR_JQ_TIME"' render($e)' 2>/dev/null) || kd_kh=''
          kd_fb=''; [ -z "$kd_kh" ] || kd_fb=$(dr_add_duration "$kd_kh" "$kd_len" "${kd_kh: -6}") || kd_fb=''
          kd_fbe=''; [ -z "$kd_fb" ] || kd_fbe=$(deadline_instant "$kd_fb")
          case "$kd_fbe" in
            ''|*[!0-9]*) ;;
            *) [ "$kd_fbe" -le "$KD_NOW" ] || kd_dl="ok	${kd_fb}	$((kd_fbe - KD_KAT_E))	출처=길이" ;;
          esac
        fi
      fi ;;
  esac
  printf '마감\t%s\n' "$(printf '%s' "$kd_dl" | LC_ALL=C tr '\001-\010\012-\037\177' ' ')"
  exit 0
fi

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------
printf 'cc-kickoff-defaults v1\n'
printf '원천\t%s\t%s\t%s\n' "$(kd_cell "$KD_SRC")" "$KD_SHA" "$KD_ENVN"
kd_i=0
while [ "$kd_i" -lt "$KD_N" ]; do
  case "${E_SCOPE[kd_i]}" in
    run|bad) kd_scope='런' ;;
    other) kd_scope='' ;;
    *) kd_scope="${KD_TARGET[${E_SCOPE[kd_i]}]}" ;;
  esac
  if [ "${E_SCOPE[kd_i]}" = "bad" ]; then kd_scope='런'; fi
  case "${E_ST[kd_i]}" in
    ok)
      kd_effect "$kd_i"
      printf '적용\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(kd_cell "$kd_scope")" "$(kd_cell "${E_KEY[kd_i]}")" \
        "$(kd_cell "${E_NORM[kd_i]}")" "${E_SRC[kd_i]}" "$KD_WIDE" "$(kd_cell "$KD_EFF")" ;;
    ign)
      printf '무시\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(kd_cell "$kd_scope")" "$(kd_cell "${E_KEY[kd_i]}")" \
        "$(kd_cell "${E_RAW[kd_i]}")" "${E_SRC[kd_i]}" "${E_RT[kd_i]}" "$(kd_cell "${E_RM[kd_i]}")" ;;
  esac
  kd_i=$((kd_i + 1))
done
exit 0
