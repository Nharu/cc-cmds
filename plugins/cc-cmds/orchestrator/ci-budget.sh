#!/usr/bin/env bash
#
# ci-budget.sh — counts the GitHub Actions jobs one account has running or
# queued, by runner class, and keeps the queue of segment pushes that wait for
# room under that account's job budget.
#
# WHO SOURCES THIS. The gate, after `liveness.sh` and `session-adopt.sh`, whose
# `cc_pid_exists`, `cc_index_lock`, `cc_index_unlock` and `cc_index_mtime` and
# whose constant `CC_CI_PUSH_HOLD_CAP_SECONDS` it uses. This file sources
# nothing.
#
# WHAT IT DECIDES AND WHAT IT DOES NOT. It answers whether one push may leave
# now, must wait, or cannot be judged. Which pushes are asked about, the refusal
# text and the ledger rows are the gate's.
#
# WHERE THE STATE LIVES, one directory per account (the owner of the target's
# slug) because the job limit is the account's and every run on this machine
# shares it:
#   repos          the repositories counted, kept for an hour
#   count          line 1 `<epoch>\t<standard>\t<macOS>`, then one line per
#                  active workflow run: `<slug>\t<head sha>\t<1 on a pull
#                  request run>\t<created>\t<active standard>\t<active
#                  macOS>\t<all standard>\t<all macOS>`
#   sizes          `<slug>\t<head sha>\t<standard>\t<macOS>` of the last pull
#                  request head counted in that repository
#   queue/         one file per (run, segment)
# A lock is held only while these files are read and written. The queue lock is
# never held across a network call.
#
# Compatibility: bash 3.2 (macOS stock) — no associative arrays, no `mapfile`,
# no `wait -n`; and every function survives a caller's `set -euo pipefail`.

# Constants, never read from the environment. A test that needs a shorter one
# assigns it after sourcing this file.
CC_CI_BUDGET_CACHE_SECONDS=120
CC_CI_BUDGET_READ_SECONDS=30
CC_CI_BUDGET_PARALLEL=4
CC_CI_BUDGET_REPOS_CACHE_SECONDS=3600
CC_CI_BUDGET_REPOS_WINDOW_SECONDS=604800
CC_CI_BUDGET_TURN_SECONDS=600
CC_CI_BUDGET_RESERVE_SECONDS=300
CC_CI_BUDGET_LOCK_TRIES=5
CC_CI_BUDGET_DEFAULT_STANDARD=20
CC_CI_BUDGET_DEFAULT_MACOS=5

cc_ci_budget_config() {
  # cc_ci_budget_config <standard|macos|repos> — the setting, from the
  # `<key><TAB><value>` lines of the settings file; the last line of a key wins.
  # `standard` and `macos` are positive integers, and a missing or malformed one
  # reads as its own default without touching the other. `repos` prints one
  # `<owner>/<name>` per line, dropping elements of any other form, and nothing
  # when the list is to be chosen automatically.
  local key="$1" file v def el
  file="${CC_CI_BUDGET_CONFIG:-${XDG_CONFIG_HOME:-${HOME:-}/.config}/cc-cmds/ci-budget}"
  v=""
  if [ -f "$file" ] && [ -r "$file" ]; then
    v=$(LC_ALL=C awk -F'\t' -v key="$key" '
      { sub(/\r$/, "") }
      $1 == key { v = $2 }
      END { gsub(/^[ ]+|[ ]+$/, "", v); printf "%s", v }
    ' "$file" 2>/dev/null || true)
  fi
  if [ "$key" = "repos" ]; then
    [ -n "$v" ] || return 0
    printf '%s\n' "$v" | tr ',' '\n' | while IFS= read -r el; do
      el=$(printf '%s' "$el" | tr -d ' ')
      case "${el#*/}" in .|..) continue ;; esac
      if printf '%s' "$el" | LC_ALL=C grep -qE '^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$'; then
        printf '%s\n' "$el"
      fi
    done
    return 0
  fi
  def=$CC_CI_BUDGET_DEFAULT_STANDARD
  [ "$key" != "macos" ] || def=$CC_CI_BUDGET_DEFAULT_MACOS
  case "$v" in ''|0*|*[!0-9]*) v=$def ;; esac
  [ "${#v}" -le 6 ] || v=$def
  printf '%s' "$v"
}

cc_ci_budget_root_into() {
  # cc_ci_budget_root_into <out-var> — the directory that holds one state
  # directory per account, assigned without starting a process.
  printf -v "$1" '%s' "${CC_CI_BUDGET_STATE_DIR:-${XDG_STATE_HOME:-${HOME:-}/.local/state}/cc-cmds/ci-budget}"
}

cc_ci_budget_root() {
  # `cc_ci_budget_root_into`, printed.
  local root
  cc_ci_budget_root_into root
  printf '%s' "$root"
}

cc_ci_budget_dir() {
  # cc_ci_budget_dir <owner> — that account's state directory. GitHub compares
  # owner names without case, so two spellings share one directory.
  printf '%s/%s' "$(cc_ci_budget_root)" "$(printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z')"
}

cc_ci_budget_gh() {
  # cc_ci_budget_gh <api path> — one GET, the only place this file calls `gh`.
  # It replaces the shell that runs it, so it is called in a subshell whose pid
  # is then the `gh` a deadline stops. A test names its stub in CC_REMOTE_GH, as
  # for the gate's pull-request read.
  export GH_PROMPT_DISABLED=1
  exec "${CC_REMOTE_GH:-gh}" api "$1"
}

cc_ci_budget_fetch() {
  # cc_ci_budget_fetch <dir> <deadline> — reads `<name>\t<api path>` lines on
  # standard input and writes each answer to <dir>/<name>, at most
  # CC_CI_BUDGET_PARALLEL at a time. Fails when any read failed or <deadline>, a
  # value of SECONDS, passed; what is still running then is stopped.
  local dir="$1" deadline="$2" name path rc=0 i more=1 busy tab
  local pids=()
  tab=$(printf '\t')
  while :; do
    busy=0; i=0
    while [ "$i" -lt "$CC_CI_BUDGET_PARALLEL" ]; do
      if [ -n "${pids[$i]:-}" ] && ! cc_pid_exists "${pids[$i]}"; then
        wait "${pids[$i]}" 2>/dev/null || rc=1
        pids[$i]=""
      fi
      if [ -z "${pids[$i]:-}" ] && [ "$more" = 1 ] && [ "$rc" = 0 ]; then
        if IFS="$tab" read -r name path; then
          ( cc_ci_budget_gh "$path" ) > "$dir/$name" 2>/dev/null < /dev/null &
          pids[$i]=$!
        else
          more=0
        fi
      fi
      [ -z "${pids[$i]:-}" ] || busy=1
      i=$((i + 1))
    done
    [ "$busy" = 1 ] || break
    if [ "$rc" != 0 ] || [ "$SECONDS" -ge "$deadline" ]; then
      rc=1; i=0
      while [ "$i" -lt "$CC_CI_BUDGET_PARALLEL" ]; do
        if [ -n "${pids[$i]:-}" ]; then
          kill "${pids[$i]}" 2>/dev/null || true
          wait "${pids[$i]}" 2>/dev/null || true
        fi
        i=$((i + 1))
      done
      break
    fi
    sleep 0.1
  done
  return "$rc"
}

cc_ci_budget_fetch_pages() {
  # cc_ci_budget_fetch_pages <dir> <deadline> <request file> — every request and
  # its later pages. A name ends in `.1`, and page <p> of it goes to the same
  # name ending in `.<p>`; `total_count` says how many pages there are.
  local dir="$1" deadline="$2" req="$3" name path total p tab
  tab=$(printf '\t')
  cc_ci_budget_fetch "$dir" "$deadline" < "$req" || return 1
  : > "$req.more"
  while IFS="$tab" read -r name path; do
    total=$(jq -r '.total_count | numbers' "$dir/$name" 2>/dev/null) || return 1
    case "$total" in ''|*[!0-9]*) return 1 ;; esac
    p=2
    while [ $(( (p - 1) * 100 )) -lt "$total" ]; do
      printf '%s\t%s&page=%s\n' "${name%.1}.$p" "$path" "$p" >> "$req.more"
      p=$((p + 1))
    done
  done < "$req"
  cc_ci_budget_fetch "$dir" "$deadline" < "$req.more"
}

cc_ci_budget_repos() {
  # cc_ci_budget_repos <owner> <state dir> <work dir> <deadline> — the
  # repositories to count, one `<owner>/<name>` per line: the settings' `repos`,
  # else the account's repositories that are not archived and were pushed to
  # within the window, kept for an hour. The list comes sorted by push time, so
  # a page whose last repository is older than the window is the last one read.
  local owner="$1" dir="$2" w="$3" deadline="$4" list now at base login p n last
  list=$(cc_ci_budget_config repos)
  if [ -n "$list" ]; then printf '%s\n' "$list"; return 0; fi
  now=$(date -u +%s)
  at=$(cc_index_mtime "$dir/repos")
  if [ -n "$at" ] && [ "$now" -ge "$at" ] \
     && [ $((now - at)) -lt "$CC_CI_BUDGET_REPOS_CACHE_SECONDS" ]; then
    cat "$dir/repos"; return 0
  fi
  printf 'user\tuser\n' > "$w/req.user"
  cc_ci_budget_fetch "$w" "$deadline" < "$w/req.user" || return 1
  login=$(jq -r '.login | strings' "$w/user" 2>/dev/null) || return 1
  [ -n "$login" ] || return 1
  if [ "$(printf '%s' "$login" | LC_ALL=C tr 'A-Z' 'a-z')" = "$(printf '%s' "$owner" | LC_ALL=C tr 'A-Z' 'a-z')" ]; then
    base='user/repos?affiliation=owner&sort=pushed&per_page=100'
  else
    base="orgs/$owner/repos?sort=pushed&per_page=100"
  fi
  : > "$w/repos.new"
  p=1
  while :; do
    printf 'repos.%s\t%s&page=%s\n' "$p" "$base" "$p" > "$w/req.repos"
    cc_ci_budget_fetch "$w" "$deadline" < "$w/req.repos" || return 1
    jq -r --argjson since "$((now - CC_CI_BUDGET_REPOS_WINDOW_SECONDS))" '
      .[] | select((.archived | not) and .pushed_at != null and (.pushed_at | fromdateiso8601) >= $since)
      | .full_name' "$w/repos.$p" >> "$w/repos.new" 2>/dev/null || return 1
    n=$(jq -r 'length' "$w/repos.$p" 2>/dev/null) || return 1
    [ "$n" = 100 ] || break
    last=$(jq -r --argjson since "$((now - CC_CI_BUDGET_REPOS_WINDOW_SECONDS))" '
      .[-1] | if .pushed_at != null and (.pushed_at | fromdateiso8601) >= $since then "in" else "out" end' \
      "$w/repos.$p" 2>/dev/null) || return 1
    [ "$last" = in ] || break
    p=$((p + 1))
  done
  cp "$w/repos.new" "$dir/.repos.$$" 2>/dev/null && mv -f "$dir/.repos.$$" "$dir/repos" 2>/dev/null || return 1
  cat "$w/repos.new"
}

cc_ci_budget_refresh_in() {
  # cc_ci_budget_refresh_in <owner> <state dir> <work dir> — one full count,
  # written to `count` and `sizes`. Fails, writing neither, when any read fails
  # or the whole takes longer than CC_CI_BUDGET_READ_SECONDS. Called with the
  # refresh lock held.
  #
  # THE CLASSES. A job whose labels hold `self-hosted` runs on the account's own
  # machine and uses none of the limit, so it is left out. A label that begins
  # with `macos` makes the job a macOS one, and every other job is standard.
  #
  # THE SIZE OF A PULL REQUEST HEAD counts every job of its runs, ended ones
  # included, since it stands for what the next push of that repository will
  # start; a skipped or cancelled job took no runner. Runs of one head start and
  # end apart, so a head counted before keeps the larger number of each class.
  local owner="$1" dir="$2" w="$3" deadline at repo i=0 st k id tab
  tab=$(printf '\t')
  deadline=$((SECONDS + CC_CI_BUDGET_READ_SECONDS))
  at=$(date -u +%s)
  cc_ci_budget_repos "$owner" "$dir" "$w" "$deadline" > "$w/list" || return 1
  : > "$w/req.runs"; : > "$w/slugs"; : > "$w/runs"; : > "$w/jobs"
  while IFS= read -r repo; do
    [ -n "$repo" ] || continue
    i=$((i + 1))
    printf 'r%s\t%s\n' "$i" "$repo" >> "$w/slugs"
    for st in in_progress queued; do
      printf 'r%s_%s.1\trepos/%s/actions/runs?status=%s&per_page=100\n' "$i" "$st" "$repo" "$st" >> "$w/req.runs"
    done
  done < "$w/list"
  if [ "$i" -gt 0 ]; then
    cc_ci_budget_fetch_pages "$w" "$deadline" "$w/req.runs" || return 1
    # A run that moved from queued to running between the two reads is in both.
    jq -r '(input_filename | sub(".*/"; "") | sub("_.*"; "")) as $k | .workflow_runs[]
      | [$k, (.id | tostring), .head_sha,
         (if .event == "pull_request" or .event == "pull_request_target" then "1" else "0" end),
         .created_at] | @tsv' "$w"/r*_*.* 2>/dev/null > "$w/runs.raw" || return 1
    LC_ALL=C sort -u "$w/runs.raw" | LC_ALL=C awk -F'\t' -v OFS='\t' -v slugs="$w/slugs" '
      BEGIN { while ((getline l < slugs) > 0) { split(l, a, "\t"); s[a[1]] = a[2] } }
      !(($1, $2) in seen) { seen[$1, $2] = 1; print "j" (++n), s[$1], $2, $3, $4, $5 }
    ' > "$w/runs" || return 1
  fi
  if [ -s "$w/runs" ]; then
    : > "$w/req.jobs"
    while IFS="$tab" read -r k repo id st; do
      printf '%s.1\trepos/%s/actions/runs/%s/jobs?per_page=100\n' "$k" "$repo" "$id" >> "$w/req.jobs"
    done < "$w/runs"
    cc_ci_budget_fetch_pages "$w" "$deadline" "$w/req.jobs" || return 1
    jq -r '(input_filename | sub(".*/"; "") | sub("\\..*"; "")) as $k | .jobs[]
      | ((.labels // []) | map(ascii_downcase)) as $l
      | select($l | index("self-hosted") | not)
      | [$k, (if any($l[]; startswith("macos")) then "macos" else "standard" end),
         (if .status == "in_progress" or .status == "queued" then "1" else "0" end),
         (if .conclusion == "skipped" or .conclusion == "cancelled" then "0" else "1" end)] | @tsv' \
      "$w"/j[0-9]*.* 2>/dev/null > "$w/jobs" || return 1
  fi
  LC_ALL=C awk -F'\t' -v OFS='\t' -v at="$at" '
    src == 1 { if ($2 == "macos") { am[$1] += $3; lm[$1] += $4 } else { as[$1] += $3; ls[$1] += $4 }; next }
    { line[++n] = tolower($2) OFS $4 OFS $5 OFS $6 OFS (as[$1] + 0) OFS (am[$1] + 0) OFS (ls[$1] + 0) OFS (lm[$1] + 0)
      ts += as[$1]; tm += am[$1] }
    END { print at, ts + 0, tm + 0; for (i = 1; i <= n; i++) print line[i] }
  ' src=1 "$w/jobs" src=2 "$w/runs" > "$w/count" || return 1
  [ -f "$dir/sizes" ] || : > "$dir/sizes" 2>/dev/null || return 1
  LC_ALL=C awk -F'\t' -v OFS='\t' '
    src == 1 { oh[$1] = $2; os[$1] = $3 + 0; om[$1] = $4 + 0; all[$1] = 1; next }
    FNR == 1 || $3 != 1 { next }
    { s[$1, $2] += $7; m[$1, $2] += $8; all[$1] = 1
      if (!($1 in nh) || $4 > nc[$1]) { nh[$1] = $2; nc[$1] = $4 } }
    END {
      for (r in all) {
        if (r in nh) {
          h = nh[r]; a = s[r, h]; b = m[r, h]
          if (oh[r] == h) { if (os[r] > a) a = os[r]; if (om[r] > b) b = om[r] }
        } else { h = oh[r]; a = os[r]; b = om[r] }
        print r, h, a, b
      }
    }
  ' src=1 "$dir/sizes" src=2 "$w/count" > "$w/sizes" || return 1
  cp "$w/sizes" "$dir/.sizes.$$" 2>/dev/null && mv -f "$dir/.sizes.$$" "$dir/sizes" 2>/dev/null || return 1
  cp "$w/count" "$dir/.count.$$" 2>/dev/null && mv -f "$dir/.count.$$" "$dir/count" 2>/dev/null || return 1
}

cc_ci_budget_fresh() {
  # cc_ci_budget_fresh <state dir> — `<standard>\t<macOS>` of a count young
  # enough to use; fails when there is none.
  local at std mac now tab
  tab=$(printf '\t')
  [ -f "$1/count" ] || return 1
  IFS="$tab" read -r at std mac < "$1/count" 2>/dev/null || return 1
  case "$at" in ''|*[!0-9]*) return 1 ;; esac
  case "$std" in ''|*[!0-9]*) return 1 ;; esac
  case "$mac" in ''|*[!0-9]*) return 1 ;; esac
  now=$(date -u +%s)
  [ "$now" -ge "$at" ] && [ $((now - at)) -lt "$CC_CI_BUDGET_CACHE_SECONDS" ] || return 1
  printf '%s\t%s' "$std" "$mac"
}

cc_ci_budget_count() {
  # cc_ci_budget_count <owner> — `<standard>\t<macOS>`: the account's jobs that
  # are running or queued. Fails when they could not be read, and never answers
  # with a count past its time: holding a push on a stale count would delay it
  # for jobs that may have ended.
  #
  # ONE PROCESS READS, THE REST WAIT FOR ITS ANSWER for at most the time a read
  # may take. A reader that failed leaves no fresh count behind, and the ones
  # that waited for it fail with it rather than each trying again in turn.
  local dir w rc=0 end
  dir=$(cc_ci_budget_dir "$1")
  mkdir -p "$dir" 2>/dev/null || return 1
  if cc_ci_budget_fresh "$dir"; then return 0; fi
  end=$((SECONDS + CC_CI_BUDGET_READ_SECONDS))
  if cc_index_lock "$dir/refresh"; then
    if ! cc_ci_budget_fresh "$dir" >/dev/null; then
      if w=$(mktemp -d "${TMPDIR:-/tmp}/cc-ci-budget.XXXXXX" 2>/dev/null); then
        cc_ci_budget_refresh_in "$1" "$dir" "$w" || rc=1
        rm -rf "$w" 2>/dev/null || true
      else
        rc=1
      fi
    fi
    cc_index_unlock "$dir/refresh"
    [ "$rc" = 0 ] || return 1
  else
    while [ -d "$dir/refresh.lock" ] && [ "$SECONDS" -lt "$end" ]; do sleep 0.5; done
  fi
  cc_ci_budget_fresh "$dir"
}

cc_ci_budget_queue_lock() {
  # cc_ci_budget_queue_lock <state dir> — the queue's lock, tried a fixed number
  # of times; each try waits about a second.
  local n=0
  while [ "$n" -lt "$CC_CI_BUDGET_LOCK_TRIES" ]; do
    if cc_index_lock "$1/queue"; then return 0; fi
    n=$((n + 1))
  done
  return 1
}

cc_ci_budget_entry_path() {
  # cc_ci_budget_entry_path <queue dir> <run> <segment>
  printf '%s/%s__%s' "$1" "${2//\//_}" "${3//\//_}"
}

cc_ci_budget_entry_write() {
  # cc_ci_budget_entry_write <file> <state> <hold start> <head> <turn or push
  # time> <reason> <reserved standard> <reserved macOS> <run dir> <run>
  # <segment> <slug> — one tab-separated line, replaced in one rename. No field
  # is empty: `-` stands for one that has no value, since `read` folds
  # neighbouring tabs. The states:
  #   기다림  in line
  #   차례    may push; its jobs are reserved until the push or the expiry
  #   만료    had the turn and did not push in time; out of line until it retries
  #   통과    pushed; its jobs stay reserved until a count can see them
  local f="$1" tmp
  shift
  tmp="${f%/*}/.${f##*/}.$$"
  ( IFS=$(printf '\t'); printf '%s\n' "$*" ) > "$tmp" 2>/dev/null || return 1
  mv -f "$tmp" "$f" 2>/dev/null
}

cc_ci_budget_size() {
  # cc_ci_budget_size <state dir> <slug> — `<standard>\t<macOS>` to reserve for
  # one push: the last pull request head counted there, else one standard job.
  local out=""
  if [ -f "$1/sizes" ]; then
    out=$(LC_ALL=C awk -F'\t' -v OFS='\t' -v r="$2" '
      $1 == tolower(r) && $3 + $4 > 0 { printf "%d\t%d", $3, $4; exit }' "$1/sizes" 2>/dev/null || true)
  fi
  [ -n "$out" ] || out=$(printf '1\t0')
  printf '%s' "$out"
}

cc_ci_budget_waiting() {
  # cc_ci_budget_waiting <queue dir> — the entries in line, in hold-start order.
  local f
  for f in "$1"/*; do
    [ -f "$f" ] || continue
    cat "$f" 2>/dev/null || true
  done | LC_ALL=C awk -F'\t' '$1 == "기다림"' | LC_ALL=C sort -t "$(printf '\t')" -k2,2n -k9,9 -k10,10
}

cc_ci_budget_settle() {
  # cc_ci_budget_settle <state dir> <queue dir> <now> — drops the entries whose
  # run has ended, ends spent reservations and unused turns, and prints
  # `<standard>\t<macOS>` still reserved. Called with the queue lock held.
  local dir="$1" q="$2" now="$3" f tab rs=0 rm_=0
  local st start head at why std mac rdir run seg slug
  tab=$(printf '\t')
  for f in "$q"/*; do
    [ -f "$f" ] || continue
    slug=""
    IFS="$tab" read -r st start head at why std mac rdir run seg slug < "$f" 2>/dev/null || true
    case "$start$std$mac" in ''|*[!0-9]*) slug="" ;; esac
    if [ -z "$slug" ] || [ ! -d "$rdir" ] || [ -e "$rdir/done" ]; then rm -f "$f" 2>/dev/null || true; continue; fi
    case "$st" in
      차례|통과) case "$at" in ''|*[!0-9]*) at=0 ;; esac ;;
      *) continue ;;
    esac
    if [ "$st" = 통과 ]; then
      if [ $((now - at)) -ge "$CC_CI_BUDGET_RESERVE_SECONDS" ] \
         || { [ -f "$dir/count" ] && LC_ALL=C awk -F'\t' -v h="$head" 'FNR > 1 && $2 == h { f = 1; exit } END { exit !f }' "$dir/count" 2>/dev/null; }; then
        rm -f "$f" 2>/dev/null || true
        continue
      fi
    elif [ $((now - at)) -ge "$CC_CI_BUDGET_TURN_SECONDS" ]; then
      cc_ci_budget_entry_write "$f" 만료 "$start" "$head" "$at" "$why" 0 0 "$rdir" "$run" "$seg" "$slug" || true
      continue
    fi
    rs=$((rs + std)); rm_=$((rm_ + mac))
  done
  printf '%s\t%s' "$rs" "$rm_"
}

cc_ci_budget_walk() {
  # cc_ci_budget_walk <state dir> <queue dir> <standard> <macOS> <now> — gives
  # the turn to the entries in line, in hold-start order, while both classes
  # have room for the count plus what is reserved. An entry past the hold cap
  # gets its turn with no room. It stops at the first entry that finds none, so
  # a later push never passes an earlier one. Called with the queue lock held.
  local dir="$1" q="$2" cs="$3" cm="$4" now="$5" bs bm res reason size tab
  local st start head at why std mac rdir run seg slug
  tab=$(printf '\t')
  bs=$(cc_ci_budget_config standard); bm=$(cc_ci_budget_config macos)
  res=$(cc_ci_budget_settle "$dir" "$q" "$now")
  cs=$((cs + ${res%%"$tab"*})); cm=$((cm + ${res#*"$tab"}))
  while IFS="$tab" read -r st start head at why std mac rdir run seg slug; do
    [ -n "$slug" ] || continue
    if [ $((now - start)) -ge "$CC_CI_PUSH_HOLD_CAP_SECONDS" ]; then reason=상한
    elif [ "$cs" -lt "$bs" ] && [ "$cm" -lt "$bm" ]; then reason=자리
    else break
    fi
    size=$(cc_ci_budget_size "$dir" "$slug")
    std=${size%%"$tab"*}; mac=${size#*"$tab"}
    cc_ci_budget_entry_write "$(cc_ci_budget_entry_path "$q" "$run" "$seg")" \
      차례 "$start" "$head" "$now" "$reason" "$std" "$mac" "$rdir" "$run" "$seg" "$slug" || return 1
    cs=$((cs + std)); cm=$((cm + mac))
  done <<EOF
$(cc_ci_budget_waiting "$q")
EOF
}

cc_ci_budget_decide() {
  # cc_ci_budget_decide <owner> <run> <segment> <HEAD> <now> <slug> <run dir>
  #   [<hold start from the ledger, or ->] [<1 to foretell only>]
  # — whether that push may leave now, as one tab-separated line with `-` for
  # what has no value:
  #   <통과|보류|미상> <standard> <macOS> <standard budget> <macOS budget>
  #   <place in line> <hold start> <reason> <leaves at the latest>
  # Times are epoch seconds. `통과` carries the reason its turn came for, `자리`
  # or `상한`. `미상` says the jobs could not be counted or the queue could not
  # be locked; its push leaves at once with the reason `판독 실패`.
  #
  # A PUSH IS ONE ENTRY WHATEVER ITS HEAD: a new commit on a held segment keeps
  # its place and its hold start. An entry the queue lost comes back with the
  # start the ledger's open hold recorded. A push that already passed is let
  # through again at the same HEAD, so one that failed on the network is not
  # judged a second time.
  #
  # FORETELLING WORKS ON A COPY of the queue and leaves no entry behind.
  local owner="$1" run="$2" seg="$3" head="$4" now="$5" slug="$6" rdir="$7" restored="${8:--}" dry="${9:-0}"
  local dir q f cnt="" bs bm cs=- cm=- tab size pos=- copy="" old=0
  local st="" start="" ohead="" at="" why="" std="" mac="" x1 x2 x3 x4
  tab=$(printf '\t')
  dir=$(cc_ci_budget_dir "$owner"); q="$dir/queue"
  bs=$(cc_ci_budget_config standard); bm=$(cc_ci_budget_config macos)
  f=$(cc_ci_budget_entry_path "$q" "$run" "$seg")
  if [ -f "$f" ]; then
    IFS="$tab" read -r st start ohead at why std mac x1 x2 x3 x4 < "$f" 2>/dev/null || true
    if [ "$st" = 통과 ] && [ "$ohead" = "$head" ] && [ $((now - at)) -lt "$CC_CI_BUDGET_RESERVE_SECONDS" ]; then
      printf '통과\t-\t-\t%s\t%s\t-\t%s\t%s\t-\n' "$bs" "$bm" "$start" "$why"
      return 0
    fi
  fi
  if cnt=$(cc_ci_budget_count "$owner"); then cs=${cnt%%"$tab"*}; cm=${cnt#*"$tab"}; else cnt=""; fi
  if ! mkdir -p "$q" 2>/dev/null || ! cc_ci_budget_queue_lock "$dir"; then
    printf '미상\t%s\t%s\t%s\t%s\t-\t-\t판독 실패\t-\n' "$cs" "$cm" "$bs" "$bm"
    return 0
  fi
  if [ "$dry" = 1 ]; then
    if copy=$(mktemp -d "${TMPDIR:-/tmp}/cc-ci-budget.XXXXXX" 2>/dev/null); then
      cp "$q"/* "$copy/" 2>/dev/null || true
    fi
    cc_index_unlock "$dir/queue"
    if [ -z "$copy" ]; then
      printf '미상\t%s\t%s\t%s\t%s\t-\t-\t판독 실패\t-\n' "$cs" "$cm" "$bs" "$bm"
      return 0
    fi
    q="$copy"; f=$(cc_ci_budget_entry_path "$q" "$run" "$seg")
  fi
  # The entry as the lock shows it: the relay may have given it the turn since.
  st=""; start=""; at=""; why=""; std=""; mac=""
  if [ -f "$f" ]; then
    IFS="$tab" read -r st start ohead at why std mac x1 x2 x3 x4 < "$f" 2>/dev/null || true
  fi
  case "$start" in ''|*[!0-9]*) st="" ;; esac
  case "$st" in
    기다림|차례|만료) old=1 ;;
    *) case "$restored" in ''|*[!0-9]*) start=$now ;; *) start=$restored; old=1 ;; esac ;;
  esac
  if [ -z "$cnt" ]; then
    size=$(cc_ci_budget_size "$dir" "$slug")
    cc_ci_budget_entry_write "$f" 통과 "$start" "$head" "$now" '판독 실패' \
      "${size%%"$tab"*}" "${size#*"$tab"}" "$rdir" "$run" "$seg" "$slug" || true
    [ "$dry" = 1 ] || cc_index_unlock "$dir/queue"
    [ -z "$copy" ] || rm -rf "$copy" 2>/dev/null || true
    [ "$old" = 1 ] || start=-
    printf '미상\t-\t-\t%s\t%s\t-\t%s\t판독 실패\t-\n' "$bs" "$bm" "$start"
    return 0
  fi
  if [ "$st" = 차례 ]; then
    cc_ci_budget_entry_write "$f" 차례 "$start" "$head" "$at" "$why" "$std" "$mac" "$rdir" "$run" "$seg" "$slug" || true
    # A turn that ran out just now goes back in line at its own start below.
    cc_ci_budget_settle "$dir" "$q" "$now" >/dev/null
    IFS="$tab" read -r st x1 < "$f" 2>/dev/null || true
  fi
  if [ "$st" != 차례 ]; then
    cc_ci_budget_entry_write "$f" 기다림 "$start" "$head" - - 0 0 "$rdir" "$run" "$seg" "$slug" || true
  fi
  cc_ci_budget_walk "$dir" "$q" "$cs" "$cm" "$now" || true
  st=""
  if [ -f "$f" ]; then
    IFS="$tab" read -r st start ohead at why std mac x1 x2 x3 x4 < "$f" 2>/dev/null || true
  fi
  case "$st" in
    차례)
      cc_ci_budget_entry_write "$f" 통과 "$start" "$head" "$now" "$why" "$std" "$mac" "$rdir" "$run" "$seg" "$slug" || true
      st=통과 ;;
    기다림)
      pos=$(cc_ci_budget_waiting "$q" | LC_ALL=C awk -F'\t' -v r="$run" -v s="$seg" '$9 == r && $10 == s { print NR; exit }')
      st=보류; why=- ;;
    *)
      # The entry could not be written, so nothing would ever give it a turn.
      st=미상; why='판독 실패' ;;
  esac
  [ "$dry" = 1 ] || cc_index_unlock "$dir/queue"
  [ -z "$copy" ] || rm -rf "$copy" 2>/dev/null || true
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$st" "$cs" "$cm" "$bs" "$bm" "${pos:--}" "$start" "$why" \
    "$((start + CC_CI_PUSH_HOLD_CAP_SECONDS))"
}

cc_ci_budget_run_queued() {
  # cc_ci_budget_run_queued <run> — true when the run has any queue entry, on
  # any account and in any state. It starts no process, so a caller that asks on
  # every poll calls `cc_ci_budget_run_members` only when this holds.
  local root f
  cc_ci_budget_root_into root
  for f in "$root"/*/queue/"${1//\//_}"__*; do
    [ ! -f "$f" ] || return 0
  done
  return 1
}

cc_ci_budget_run_members() {
  # cc_ci_budget_run_members <run> <now> — the held pushes of one run that are
  # still alive, on every account: `<segment>\t<기다림|차례>\t<hold start>\t<1 when
  # it may leave>\t<the epoch it could leave from, or ->`. A turn that ran out is
  # not one of them. No lock and no network: each entry file is replaced in one
  # rename.
  local run="$1" now="$2" f tab go since
  local st start head at why std mac rdir r seg slug
  tab=$(printf '\t')
  for f in "$(cc_ci_budget_root)"/*/queue/"${run//\//_}"__*; do
    [ -f "$f" ] || continue
    slug=""
    IFS="$tab" read -r st start head at why std mac rdir r seg slug < "$f" 2>/dev/null || true
    [ -n "$slug" ] && [ "$r" = "$run" ] || continue
    case "$start" in ''|*[!0-9]*) continue ;; esac
    go=0; since=-
    case "$st" in
      차례) case "$at" in ''|*[!0-9]*) continue ;; esac
            [ $((now - at)) -lt "$CC_CI_BUDGET_TURN_SECONDS" ] || continue
            go=1; since=$at ;;
      기다림) if [ $((now - start)) -ge "$CC_CI_PUSH_HOLD_CAP_SECONDS" ]; then
                go=1; since=$((start + CC_CI_PUSH_HOLD_CAP_SECONDS))
              fi ;;
      *) continue ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\n' "$seg" "$st" "$start" "$go" "$since"
  done
}

cc_ci_budget_drop() {
  # cc_ci_budget_drop <run> <segment> — takes that segment's held push out of the
  # line on every account. A push that already left keeps its entry, whose
  # reservation still stands for jobs no count has seen. A queue that cannot be
  # locked keeps its entry too. Always 0.
  local d f st x tab
  tab=$(printf '\t')
  for d in "$(cc_ci_budget_root)"/*; do
    f=$(cc_ci_budget_entry_path "$d/queue" "$1" "$2")
    [ -f "$f" ] || continue
    cc_ci_budget_queue_lock "$d" || continue
    st=""
    IFS="$tab" read -r st x < "$f" 2>/dev/null || true
    [ "$st" = 통과 ] || rm -f "$f" 2>/dev/null || true
    cc_index_unlock "$d/queue"
  done
  return 0
}

cc_ci_budget_poll() {
  # cc_ci_budget_poll <run> <now> — counts the jobs of every account a push of
  # that run waits on and gives out the turns there is room for. When the jobs
  # cannot be read only the run's own waiting pushes get their turn, with the
  # reason `판독 실패`: another run's relay reads for itself. A queue that cannot
  # be locked is left for the next poll.
  local run="$1" now="$2" d f cnt size tab reason
  local st start head at why std mac rdir r seg slug
  tab=$(printf '\t')
  for d in "$(cc_ci_budget_root)"/*; do
    [ -d "$d/queue" ] || continue
    LC_ALL=C awk -F'\t' -v r="$run" '$1 == "기다림" && $9 == r { f = 1; exit } END { exit !f }' \
      "$d/queue"/* 2>/dev/null || continue
    cnt=$(cc_ci_budget_count "${d##*/}") || cnt=""
    cc_ci_budget_queue_lock "$d" || continue
    if [ -n "$cnt" ]; then
      cc_ci_budget_walk "$d" "$d/queue" "${cnt%%"$tab"*}" "${cnt#*"$tab"}" "$now" || true
    else
      for f in "$d/queue/${run//\//_}"__*; do
        [ -f "$f" ] || continue
        slug=""
        IFS="$tab" read -r st start head at why std mac rdir r seg slug < "$f" 2>/dev/null || true
        [ "$st" = 기다림 ] && [ "$r" = "$run" ] && [ -n "$slug" ] || continue
        reason='판독 실패'
        [ $((now - start)) -lt "$CC_CI_PUSH_HOLD_CAP_SECONDS" ] || reason=상한
        size=$(cc_ci_budget_size "$d" "$slug")
        cc_ci_budget_entry_write "$f" 차례 "$start" "$head" "$now" "$reason" \
          "${size%%"$tab"*}" "${size#*"$tab"}" "$rdir" "$run" "$seg" "$slug" || true
      done
    fi
    cc_index_unlock "$d/queue"
  done
  return 0
}
