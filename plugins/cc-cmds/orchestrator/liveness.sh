#!/usr/bin/env bash
# liveness.sh — the shared read-only predicates about a run's state.
#
# WHY THIS FILE EXISTS. Three consumers asked "is this run still going?" and
# each answered it with its own code: the gate's render counted `*.pid` files
# without testing whether any process was behind them, `gate_live_stages()`
# tested `kill -0` but not pid reuse, and the watcher tested both. Measured: 21
# pid files, 5 live processes, and a render that reported "살아 있는 스테이지:
# 1개 / 런 상태: 진행 중" for a run whose recorded pid was dead. The divergence
# was not a bug in any one of them — it was three implementations of one
# predicate, which is a thing that cannot stay consistent.
#
# NOTHING HERE WRITES. That is the property that lets a status line call these
# on every render. The watcher's `ledger_idle_read` is deliberately absent: computing an
# elapsed-since-last-growth needs somewhere to remember the previous size, the
# watcher remembers it in `watch.state`, and a write is exactly what a status
# line may not do.
#
# THE SETTLEMENT CANDIDATE PREDICATE AND THE `.settling` RECLAIM live in
# `cc_orphan_stages` below, and they are here rather than in the gate's prelude
# because three readers — the watcher's alarm, the snapshot's `orphan_stages[]`
# and the prelude that settles a lost dispatch as `외부 종료` — must see one
# list. A settler that pre-empts a record by renaming `<seg>.pid` to
# `<seg>.pid.settling.<pid>` and then dies leaves a name no `*.pid` glob walks,
# so a visible orphan would become an invisible one; the reclaim rule (a
# `.settling` marker older than 60 seconds is listed again) sits inside the
# enumeration so every reader inherits it without spelling it a second time.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`, no `wait -n`.

# Sibling resolution uses `$BASH_SOURCE` and not `$0`, because under a
# source-only seam `$0` is the SOURCING script.
cc_liveness_src=${BASH_SOURCE[0]:-$0}
case "$cc_liveness_src" in
  */*) cc_liveness_src=${cc_liveness_src%/*}; [ -n "$cc_liveness_src" ] || cc_liveness_src=/ ;;
  *) cc_liveness_src=. ;;
esac
CC_LIVENESS_DIR=$(cd "$cc_liveness_src" && pwd)
unset cc_liveness_src
export CC_LIVENESS_DIR

cc_stage_is_live() {
  # cc_stage_is_live <run-dir> <segment> — succeeds when that segment's recorded
  # pid is still the process the run started.
  #
  # ONE STAGE AT A TIME, so that a consumer needing the answer about a single
  # segment — which name belongs beside a "running" glyph — can have it without
  # growing a judgement of its own. `cc_live_stages` below is this function in a
  # loop, and that is the whole relationship between them: the census and the
  # label cannot disagree because there is nothing for them to disagree about.
  #
  # `kill -0` on recorded pids, never `wait -n`: that builtin does not exist on
  # the interpreter floor, and a re-attached stage is not this shell's child so
  # `wait` would report a clean exit for a process it never reaped.
  #
  # The `.start` fingerprint is what separates "still running" from "that pid
  # belongs to something else now". A run directory deliberately survives a
  # reboot, so a recorded pid can come back pointing at an unrelated process.
  local run_dir="$1" seg="$2" f pid rec now
  [ -n "$run_dir" ] && [ -n "$seg" ] || return 1
  f="$run_dir/$seg.pid"
  [ -f "$f" ] || return 1
  # The fingerprint's shape must not depend on the sourcing script's locale, or
  # two of the four consumers compare different strings for the same process and
  # disagree about whether it is alive. Pinning it here is not enough on its own:
  # `LC_TIME` loses to `LC_ALL`, so a consumer launched from a shell that exports
  # `LC_ALL` kept reading the localised form while the writer — which clears
  # `LC_ALL` before it records — had written the C form. The capture itself
  # therefore pins `LC_ALL`, which nothing outranks; this stays for the callers
  # that read a fingerprint without going through the capture.
  local LC_TIME=C
  export LC_TIME
  # A pid file is a STAGE only if it carries a sibling one of the two spawners
  # leaves beside it: both write `<name>.start`, and the driver writes
  # `<stage>.pgid` on top of that. The glob its callers walk has no namespace,
  # and a run directory holds pids that are not stages — the watcher's
  # `watch.pid` is one — so without this the count answers a different question
  # than its name, and the run's termination condition, which has no resolving
  # verb, would never come true while a watcher ran. `.start` alone is NOT the
  # test, and the reason is no longer that the driver declines to write one: a
  # run directory laid down before the driver started recording fingerprints
  # carries only `.pgid`, so requiring `.start` would silently undercount every
  # stage in it.
  [ -f "$run_dir/$seg.start" ] || [ -f "$run_dir/$seg.pgid" ] || return 1
  cc__file_bytes pid "$f"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  # IDENTITY IS VERIFIED, NEVER ASSUMED. The two spawners leave the SAME
  # handle — a start-time fingerprint — so this asks for it first, and its
  # absence now means an older run directory rather than a different spawner.
  # Skipping the check whenever that handle was missing is what left the
  # driver's stages on a bare `kill -0`, which is the pid-reuse hole this
  # file exists to close.
  cc__file_bytes rec "$run_dir/$seg.start"
  if [ -n "$rec" ]; then
    cc__proc_fingerprint_into now "$pid"
    [ "$rec" = "$now" ] || return 1
    return 0
  fi
  # NOTHING TO COMPARE AGAINST — its own case, not a pass. That is what this
  # branch originally meant, and it means it again now that both spawners
  # record a fingerprint. An empty `.start` is reachable: either spawner's
  # redirection creates the file before `ps` writes into it. A missing one means
  # a run directory a driver laid down before it recorded fingerprints at all,
  # and the `.pgid` compare below is the FALLBACK for exactly those directories
  # — not the driver's regular path. An empty or unreadable `.pgid` is reachable
  # the same way. Not counting is the safe direction: the run's termination
  # condition has no resolving verb, so an over-count ends the run's ability to
  # finish permanently, while an under-count costs one render.
  cc__file_bytes rec "$run_dir/$seg.pgid"
  rec=${rec//[[:space:]]/}
  [ -n "$rec" ] || return 1
  now=$(cc_proc_pgid "$pid")
  [ -n "$now" ] || return 1
  [ "$rec" = "$now" ] || return 1
  return 0
}

cc_live_stages() {
  # cc_live_stages <run-dir> — count of stages actually running.
  #
  # The census, not the judgement: every decision about a single pid lives in
  # `cc_stage_is_live` above. The `if` is not stylistic — a bare `&&` here
  # returns non-zero on the last iteration when that stage is dead, and this
  # file is sourced by consumers running under `set -e`.
  local n
  cc_live_stages_into n "${1:-}"
  printf '%s' "$n"
}

cc_live_stages_into() {
  # cc_live_stages_into <var> <run-dir> — `cc_live_stages`, set into <var>.
  local __ls_f __ls_seg __ls_n=0
  if [ -n "${2:-}" ]; then
    for __ls_f in "$2"/*.pid; do
      [ -f "$__ls_f" ] || continue
      __ls_seg=${__ls_f##*/}; __ls_seg=${__ls_seg%.pid}
      if cc_stage_is_live "$2" "$__ls_seg"; then __ls_n=$((__ls_n + 1)); fi
    done
  fi
  printf -v "$1" '%s' "$__ls_n"
}

cc_orphan_stages() {
  # cc_orphan_stages <run-dir> — the segment ids whose dispatch record outlived
  # the process it names, one per line.
  #
  # THIS IS THE FINGERPRINT OF A LOST DISPATCH, and it exists because that
  # failure was silent at every layer that could have spoken. `gate_launch_stage`
  # writes `<seg>.pid`, blocks on the stage, and then removes the record and
  # writes the `stage-result` row — in that order, in one function. So a record
  # that is still here while its process is gone means the line after the block
  # never ran, which means the outcome was never recorded and the stage's own
  # stream has no terminal line either. Nothing else in the run says so: the
  # dispatching shift ends normally, its stream carries a result line, and the
  # ledger shows a shift that finished and a stage that never was.
  #
  # Measured: three dispatches lost this way in one run, zero rows written, and
  # every layer reporting success. The dispatch had been issued in the
  # foreground, the harness moved it to a background task at the tool timeout
  # and reported that as a non-error, and the moved process died with the
  # shift's session.
  #
  # NARROWER THAN `! cc_stage_is_live`, deliberately. That predicate is also
  # false when a run directory predates fingerprint recording, and calling those
  # orphans would report an alarm on directories where nothing is wrong. What is
  # asked here is only "is the process this record names still here" — a dead
  # pid, or a live pid that is now somebody else. An unverifiable record is left
  # out; under-reporting costs a render, over-reporting teaches its reader to
  # ignore the alarm.
  #
  # NARROWER AGAIN WHERE A SUPERVISOR IS RECORDED. The gate's supervisor writes
  # the `stage-result` row FIRST and removes the record afterwards, so there is a
  # window — the CLI is gone, the row is being written — in which the pid alone
  # reads as an orphan, and a settler acting on that reading would write a false
  # `외부 종료` beside the real row about to land. So where `<seg>.sup` names a
  # supervisor, the record is an orphan only when the supervisor is gone too:
  # its pid dead, or — when `<seg>.sup.start` holds a fingerprint — reused. A
  # `.sup` with an empty or missing fingerprint is judged on `kill -0` alone,
  # the same reading the `.start` compare below applies to a CLI pid. A run
  # directory with no `.sup` at all behaves exactly as before.
  #
  # AND THE `.settling` RECLAIM. A settler pre-empts a record by renaming its
  # pid file to `<seg>.pid.settling.<pid>`; if it dies before appending its row
  # the record survives under a name no `*.pid` glob reaches. Those markers are
  # walked here too and listed once their mtime is older than 60 seconds — the
  # question for them is "is this PRE-EMPTION still alive", not "is the CLI",
  # so neither the pid nor the `.sup` condition applies to a reclaimed entry.
  local run_dir="$1" f seg pid rec now sup sup_rec sup_now mt nowts
  [ -n "$run_dir" ] || return 0
  for f in "$run_dir"/*.pid; do
    [ -f "$f" ] || continue
    seg=${f##*/}; seg=${seg%.pid}
    # THE RUN-SCOPE PROCESSES' OWN RECORDS LIVE HERE TOO AND ARE NOT STAGES.
    # `watch.pid` and `checks.pid` are written by loops the gate never dispatched
    # and never blocks on, so the reasoning above — "the line after the block
    # never ran" — has no counterpart for them. Left in, each normal exit of
    # either loop raises a false orphan alarm on every single run.
    #
    # THIS EXEMPTION IS BY NAME, AND IT IS A DIFFERENT MECHANISM FROM THE ONE
    # THE LIVE CENSUS USES. `cc_live_stages`/`cc_stage_is_live` above exempt the
    # same two files STRUCTURALLY — they require a `.start`/`.pgid` sibling and
    # neither loop writes one — so nothing there needs a name. Here the question
    # is only "is this pid still here", which any pid file answers, so the name
    # is the only handle there is. Reading the two exemptions as one mechanism
    # leads to deleting this line on the grounds that the structural check
    # already covers it, and then the alarm returns.
    case "$seg" in watch|checks) continue ;; esac
    cc__file_bytes pid "$f"
    [ -n "$pid" ] || continue
    if ! kill -0 "$pid" 2>/dev/null; then
      cc_supervisor_is_live "$run_dir" "$seg" || printf '%s\n' "$seg"
      continue
    fi
    # Alive, so the only remaining orphan is pid reuse — that pid is a different
    # process now. Judged only where a fingerprint was recorded to judge against.
    cc__file_bytes rec "$run_dir/$seg.start"
    if [ -n "$rec" ]; then
      cc__proc_fingerprint_into now "$pid"
      if [ "$rec" != "$now" ]; then
        cc_supervisor_is_live "$run_dir" "$seg" || printf '%s\n' "$seg"
      fi
    fi
  done
  # The clock is read at the first marker, so a run with none reads no clock.
  nowts=""
  for f in "$run_dir"/*.pid.settling*; do
    [ -f "$f" ] || continue
    seg=${f##*/}; seg=${seg%%.pid.settling*}
    [ -n "$seg" ] || continue
    mt=$(cc_mtime "$f")
    [ -n "$mt" ] || continue
    [ -n "$nowts" ] || nowts=$(date -u +%s)
    [ $((nowts - mt)) -gt 60 ] || continue
    printf '%s\n' "$seg"
  done
  return 0
}

cc_supervisor_is_live() {
  # cc_supervisor_is_live <run-dir> <segment> — succeeds when `<seg>.sup` names
  # a supervisor that is still the process the dispatch started.
  #
  # NO `.sup` IS "NO SUPERVISOR", i.e. failure: the caller asks this only after
  # the CLI pid has been judged gone, and a record without a supervisor is then
  # exactly what an orphan is. A `.sup` whose fingerprint file is empty or
  # absent is judged on `kill -0` alone — a supervisor that exited between pid
  # capture and fingerprint capture (a launch token it was refused, say) leaves
  # the file empty, and that is a recorded fact rather than a defect to hide.
  local run_dir="$1" seg="$2" sup rec now
  [ -f "$run_dir/$seg.sup" ] || return 1
  cc__file_bytes sup "$run_dir/$seg.sup"
  sup=${sup//[[:space:]]/}
  [ -n "$sup" ] || return 1
  kill -0 "$sup" 2>/dev/null || return 1
  cc__file_bytes rec "$run_dir/$seg.sup.start"
  [ -n "$rec" ] || return 0
  cc__proc_fingerprint_into now "$sup"
  [ "$rec" = "$now" ]
}

cc__apply_pair_live() {
  # cc__apply_pair_live <pid file> <fingerprint file> — the judgement
  # `cc_supervisor_is_live` makes, on one named pair: a pid that is alive and,
  # where a fingerprint was recorded, still the process it names.
  local pid rec now
  [ -f "$1" ] || return 1
  cc__file_bytes pid "$1"
  pid=${pid//[[:space:]]/}
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  cc__file_bytes rec "$2"
  [ -n "$rec" ] || return 0
  cc__proc_fingerprint_into now "$pid"
  [ "$rec" = "$now" ]
}

cc_apply_supervisor_is_live() {
  # cc_apply_supervisor_is_live <run-dir> <segment> — succeeds while the
  # detached apply supervisor of that segment is up, or about to be.
  #
  # TWO RECORDS, EITHER ONE ENOUGH. The dispatch writes `apply/<seg>.sup` and
  # `.sup.start` from the pid its detach helper printed, after that helper
  # returns; the supervisor writes `apply/<seg>.sup.self` and `.sup.self.start`
  # as soon as it has consumed its launch token. A supervisor can consume the
  # token before the dispatch writes its pair, and a dispatch that dies in
  # between never writes it, so the supervisor's own pair covers that window.
  #
  # AN UNCONSUMED `.launch` YOUNGER THAN 60 SECONDS IS A START IN PROGRESS: the
  # token is written before the detach, so for a moment it is the only record.
  # The consumed token's mtime is not read — `mv` keeps the mtime of the write,
  # so it says when the launch was written, not when the supervisor took it.
  [ -n "$1" ] && [ -n "$2" ] || return 1
  cc__detached_records_live "$1/apply" "$2"
}

cc__detached_records_live() {
  # cc__detached_records_live <records dir> <name> — the judgement of a
  # detached supervisor whose records are `<dir>/<name>.sup`, `.sup.start`,
  # `.sup.self`, `.sup.self.start` and `.launch`: either pid pair alive, or an
  # unconsumed launch token at most 60 seconds old. The apply supervisor and the
  # detached clause execution share it, so the two cannot be judged two ways.
  local d="$1" n="$2" mt now
  [ -n "$d" ] && [ -n "$n" ] || return 1
  cc__apply_pair_live "$d/$n.sup" "$d/$n.sup.start" && return 0
  cc__apply_pair_live "$d/$n.sup.self" "$d/$n.sup.self.start" && return 0
  [ -f "$d/$n.launch" ] || return 1
  mt=$(cc_mtime "$d/$n.launch")
  [ -n "$mt" ] || return 1
  now=$(date -u +%s)
  [ $((now - mt)) -le 60 ]
}

cc_supervisor_key_is_live() {
  # cc_supervisor_key_is_live <run-dir> <key> — succeeds while the detached
  # supervised run the key names is up, or about to be. `apply:<seg>` is a
  # detached apply (records under `apply/`), `cx:<clause id>#<round>` a
  # detached clause execution (records under `clause-exec/`, named
  # `<clause id>#<round>`). Any other key fails. THE ONE JUDGEMENT of a live
  # supervised run: the relay's wait and wake sets, the run's settlement, the
  # watcher, the attention record, the rekick report and the dashboard's port
  # all read it, so a new key kind is added here once.
  local run_dir="$1" k="$2"
  [ -n "$run_dir" ] || return 1
  case "$k" in
    apply:?*) cc__detached_records_live "$run_dir/apply" "${k#apply:}" ;;
    cx:?*) cc__detached_records_live "$run_dir/clause-exec" "${k#cx:}" ;;
    *) return 1 ;;
  esac
}

cc_supervised_keys() {
  # cc_supervised_keys <run-dir> — the keys of the live detached supervised
  # runs, comma-joined in a fixed order (applies, then clause executions), or
  # empty. Each record file names one key; a key is printed once and only when
  # `cc_supervisor_key_is_live` holds for it.
  cc__supervised_keys_scan "$1"
  printf '%s' "$CC__SK_KEYS"
}

cc__supervised_keys_scan() {
  # cc__supervised_keys_scan <run-dir> — sets CC__SK_KEYS to what
  # `cc_supervised_keys` prints, so a caller in this shell forks nothing when
  # the run has no record.
  local run_dir="$1" f k keys="" seen=" "
  CC__SK_KEYS=""
  [ -n "$run_dir" ] || return 0
  for f in "$run_dir"/apply/*.sup "$run_dir"/apply/*.sup.self "$run_dir"/apply/*.launch \
           "$run_dir"/clause-exec/*.sup "$run_dir"/clause-exec/*.sup.self "$run_dir"/clause-exec/*.launch; do
    [ -f "$f" ] || continue
    k=${f##*/}
    case "$k" in *.sup.self) k=${k%.sup.self} ;; *.sup) k=${k%.sup} ;; *.launch) k=${k%.launch} ;; esac
    [ -n "$k" ] || continue
    case "$f" in */clause-exec/*) k="cx:$k" ;; *) k="apply:$k" ;; esac
    case "$seen" in *" $k "*) continue ;; esac
    seen="$seen$k "
    if cc_supervisor_key_is_live "$run_dir" "$k"; then
      keys="${keys:+$keys,}$k"
    fi
  done
  CC__SK_KEYS=$keys
}

cc_supervised_run_is_live() {
  # cc_supervised_run_is_live <run-dir> — succeeds while any detached
  # supervised run (`apply:` or `cx:`) of the run is live.
  cc__supervised_keys_scan "$1"
  [ -n "$CC__SK_KEYS" ]
}

cc_segment_apply_phase() {
  # cc_segment_apply_phase <ledger> <segment> — where that segment's apply
  # stands, read from its `segment` rows alone: `대기`, `미정산`, `진행`,
  # `불명`, `멈춤`, or empty.
  #
  #   대기    the last row is `머지됨 적용=대기`
  #   미정산  the last row is `머지됨 적용=미정산`
  #   진행    the last row is `적용 준비`, and the walk reaches a `머지됨`
  #           carrying `적용=대기` or `적용=미정산`
  #   불명    the last row is `park`, and the walk reaches a `머지됨` carrying
  #           `적용=미정산`, or crosses a `park 적용=불명`
  #   멈춤    the last row is `park`, the walk reaches a `머지됨` carrying
  #           `적용=대기`, and crosses no `적용=불명`
  #   empty   anything else — before the merge, a merge that owes no apply,
  #           a `완료`
  #
  # THE WALK goes back from the last row over `park` and `적용 준비` rows to
  # the first row that is neither. ONE PREDICATE FOR EVERY READER: the gate's
  # landing, terminal and import readers and this file's segment counts all
  # read this word, so none of them spells the state strings on its own. The
  # manifest is not opened; the gate writes the apply marker on the merge row.
  local ledger="$1" seg="$2"
  [ -n "$ledger" ] && [ -f "$ledger" ] && [ -n "$seg" ] || return 0
  LC_ALL=C awk -F'|' -v seg="$seg" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^- `segment`/ {
      hit = 0; st = ""; ap = ""
      for (i = 2; i <= NF; i++) {
        f = trim($i)
        if (f == "id=" seg) hit = 1
        else if (substr(f, 1, 7) == "상태=") st = substr(f, 8)
        else if (substr(f, 1, 7) == "적용=") ap = substr(f, 8)
      }
      if (hit) { n++; S[n] = st; A[n] = ap }
    }
    END {
      if (n == 0) exit
      last = S[n]
      if (last == "머지됨") {
        if (A[n] == "대기" || A[n] == "미정산") printf "%s", A[n]
        exit
      }
      if (last != "park" && last != "적용 준비") exit
      unk = 0
      for (j = n; j >= 1 && (S[j] == "park" || S[j] == "적용 준비"); j--)
        if (S[j] == "park" && A[j] == "불명") unk = 1
      rs = (j >= 1) ? S[j] : ""; ra = (j >= 1) ? A[j] : ""
      owed = (rs == "머지됨" && (ra == "대기" || ra == "미정산"))
      if (last == "적용 준비") { if (owed) printf "진행"; exit }
      if (unk || (rs == "머지됨" && ra == "미정산")) printf "불명"
      else if (rs == "머지됨" && ra == "대기") printf "멈춤"
    }
  ' "$ledger" 2>/dev/null || true
  return 0
}

cc_live_stage_records() {
  # cc_live_stage_records <run-dir> — one line per stage `cc_stage_is_live`
  # accepts: `<segment>\t<stage-id>\t<pid>\t<sup>\t<start>`.
  #
  # THE ONE SOURCE for the snapshot's `live_stages[]` and the render's list of
  # names beside "살아 있는 스테이지: N개". The census (`cc_live_stages`) is a
  # count and could not tell a router WHICH segment to `wait` on; this is the
  # same predicate returning the names, so the two cannot disagree. The stage id
  # is `<seg>#<attempt>` when `<seg>.attempt` exists and the bare segment when
  # it does not (a driver-spawned stage has no pin); `sup` is the supervisor's
  # pid from `<seg>.sup`, or `-` for a record the driver wrote.
  local run_dir="$1" f seg pid att sup start
  [ -n "$run_dir" ] || return 0
  for f in "$run_dir"/*.pid; do
    [ -f "$f" ] || continue
    seg=${f##*/}; seg=${seg%.pid}
    cc_stage_is_live "$run_dir" "$seg" || continue
    pid=$( { cat "$f" 2>/dev/null || true; } | tr -d '[:space:]')
    att=$( { cat "$run_dir/$seg.attempt" 2>/dev/null || true; } | tr -d '[:space:]')
    sup=$( { cat "$run_dir/$seg.sup" 2>/dev/null || true; } | tr -d '[:space:]')
    start=$( { cat "$run_dir/$seg.start" 2>/dev/null || true; } | tr -d '\n')
    printf '%s\t%s\t%s\t%s\t%s\n' "$seg" "$seg${att:+#$att}" "$pid" "${sup:--}" "$start"
  done
  return 0
}

cc_stage_kind() {
  # cc_stage_kind <run-dir> <ledger> <segment> — the kind of that segment's
  # stage, or empty.
  #
  # THE RUNNING KIND FIRST. The gate writes `<seg>.kind` when it launches a stage
  # and removes it when it settles one, so while the file is there it names the
  # stage that is up NOW — which the ledger cannot, because `stage-result` is
  # written when a stage ends and so names the kind that ran LAST. The driver
  # leaves no `.kind`, so its stages fall through to the ledger. An empty
  # `.kind` is reachable — the gate writes `$kind` as given, and its own lost
  # dispatch settlement guards with `종류=${kind:-미상}` — and falls through too.
  #
  # THE ROW IS MATCHED BY ITS HEAD MARK, never by the words in it. A `자율 승인`
  # row whose `argv=` quotes `stage-result` and `세그먼트=<seg> ` is not a stage
  # result, and read as a substring it became the last one and emptied the slot.
  # The segment is a whole field for the same reason.
  #
  # The one source for the status line's kind slot and the pane's running
  # detail, so the two cannot name two kinds for one stage.
  local run_dir="$1" ledger="$2" seg="$3" k=""
  [ -n "$seg" ] || return 0
  if [ -n "$run_dir" ] && [ -f "$run_dir/$seg.kind" ]; then
    k=$( { cat "$run_dir/$seg.kind" 2>/dev/null || true; } | tr -d '[:space:]')
  fi
  if [ -n "$k" ]; then printf '%s' "$k"; return 0; fi
  [ -n "$ledger" ] && [ -f "$ledger" ] || return 0
  LC_ALL=C awk -F'|' -v seg="$seg" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^- `stage-result`/ {
      hit = 0; k = ""
      for (i = 2; i <= NF; i++) {
        f = trim($i)
        if (f == "세그먼트=" seg) hit = 1
        else if (substr(f, 1, 7) == "종류=") k = substr(f, 8)
      }
      if (hit) last = k
    }
    END { printf "%s", last }
  ' "$ledger" 2>/dev/null || true
  return 0
}

cc_shift_is_live() {
  # cc_shift_is_live <run-dir> — succeeds when `shift.live` names a shift child
  # that is still the process the launcher started.
  #
  # `shift.live` holds the pid on line 1 and its fingerprint on line 2. BOTH
  # ARE REQUIRED: without the fingerprint, pid reuse after the shift ends would
  # keep the watcher's `shift_active` true forever and permanently disarm its
  # after-stage arm. The name is outside the `*.pid` glob on purpose, so a live
  # shift is never counted as a live stage.
  local run_dir="$1" pid rec now
  [ -f "$run_dir/shift.live" ] || return 1
  pid=$(sed -n '1p' "$run_dir/shift.live" 2>/dev/null | tr -d '[:space:]')
  rec=$(sed -n '2p' "$run_dir/shift.live" 2>/dev/null || true)
  [ -n "$pid" ] && [ -n "$rec" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  now=$(cc_proc_fingerprint "$pid")
  [ "$rec" = "$now" ]
}

cc_shift_launcher_is_live() {
  # cc_shift_launcher_is_live <run-dir> — succeeds when lines 3 and 4 of
  # `shift.live` name a launcher that is still the process that wrote them: the
  # gate process that waits on the shift and traces its end.
  #
  # A SHIFT THAT ENDED IS STILL HELD BY ITS LAUNCHER. Between the shift's exit
  # and the launcher's next record (`relay.live`, then the removal of
  # `shift.live`) nobody else is alive in the run. A record without the two
  # lines answers no. `cc_shift_is_live` does not read them.
  local f="${1:-}/shift.live" l="" pid="" rec=""
  [ -f "$f" ] && [ -r "$f" ] || return 1
  { IFS= read -r l; IFS= read -r l; IFS= read -r pid; IFS= read -r rec; } 2>/dev/null < "$f" || :
  cc_holder_is_live "${pid//[[:space:]]/}" "$rec"
}

cc_relay_is_live() {
  # cc_relay_is_live <run-dir> — succeeds when `relay.live` names a relay that
  # is still the process that wrote it: the seat call's gate process, waiting
  # out of turn for a shift that ended `handoff 사유=대기`.
  #
  # PID AND FINGERPRINT ONLY, the same pair `shift.live` carries on its first
  # two lines. Freshness is not asked here: a relay that stopped refreshing still
  # holds the run, so the run-end verbs read this and the watcher reads
  # `cc_relay_is_effective` below. The file outlives its relay on purpose, so
  # its mere existence says nothing.
  local run_dir="$1" pid rec
  [ -f "$run_dir/relay.live" ] || return 1
  pid=$(sed -n '1p' "$run_dir/relay.live" 2>/dev/null | tr -d '[:space:]')
  rec=$(sed -n '2p' "$run_dir/relay.live" 2>/dev/null || true)
  cc_holder_is_live "$pid" "$rec"
}

cc_relay_field() {
  # cc_relay_field <run-dir> <name> — the value of the `<name>=` line of
  # `relay.live`, or empty. Names are this file's own literals.
  [ -f "$1/relay.live" ] || return 0
  { sed -n "s/^$2=//p" "$1/relay.live" 2>/dev/null || true; } | tail -1
}

cc_relay_wait_stages() {
  # cc_relay_wait_stages <run-dir> — the keys of the stages and supervisors that
  # are live now, comma-joined, or empty: the stage half of a relay's wait set.
  #
  # THE SAME LIVENESS `gate.sh wait` POLLS — `cc_stage_is_live ||
  # cc_supervisor_is_live` — so a stage the foreground wait would have waited on
  # is one the relay waits on, including a supervisor still waiting for an
  # account with no stage pid yet. The poller's and the watcher's own pid files
  # are not stages.
  #
  # A DETACHED APPLY IS WAITED ON TOO, under the key `apply:<seg>`: its records
  # sit under `apply/`, where neither stage predicate looks, and it is judged
  # by `cc_apply_supervisor_is_live`. It is not a stage — the stage count and
  # the orphan sweep read only the run directory itself. A DETACHED CLAUSE
  # EXECUTION is waited on the same way, under `cx:<clause id>#<round>`, its
  # records under `clause-exec/`. Both come from `cc_supervised_keys`.
  local run_dir="$1" f k keys="" seen=" " sk
  [ -n "$run_dir" ] || return 0
  for f in "$run_dir"/*.pid "$run_dir"/*.sup; do
    [ -f "$f" ] || continue
    k=${f##*/}
    case "$k" in *.pid) k=${k%.pid} ;; *.sup) k=${k%.sup} ;; esac
    case "$k" in ''|watch|checks) continue ;; esac
    case "$seen" in *" $k "*) continue ;; esac
    seen="$seen$k "
    if cc_stage_is_live "$run_dir" "$k" || cc_supervisor_is_live "$run_dir" "$k"; then
      keys="${keys:+$keys,}$k"
    fi
  done
  sk=$(cc_supervised_keys "$run_dir")
  [ -z "$sk" ] || keys="${keys:+$keys,}$sk"
  printf '%s' "$keys"
}

cc_ci_round() {
  # cc_ci_round <ledger> <segment> <head sha> — the rerun round of that
  # `(segment, head sha)`, as `키=값` lines:
  #
  #   u=<n>      `CI 처분 처분=재실행 상태=요청` rows of the pair — the budget spent
  #   a=<state>  the state of the pair's highest `회차`: 없음 (no round) · 열림 · 수락 · 실패
  #   g=<n>      the highest `회차` of the pair's `상태=수락` rows, 0 when none
  #   f=<n>      the distinct `head sha` values of the segment's `처분=수정` rows
  #   fix=<0|1>  whether the pair itself carries a `처분=수정` row
  #   base=<v>   `기본 브랜치` of the `요청` row of round g, empty when none
  #   ad=<v>     `처분` of the highest `회차` — 재실행 or 라벨, empty when none
  #   ra=<state> the state of the pair's highest `처분=재실행` round, 없음 when none
  #   lab=<0|1>  whether the pair carries any `처분=라벨` row
  #   max=<n>    the highest `회차` of the pair whatever its `처분`, 0 when none
  #   hold=<0|1> whether the highest `처분=재실행` round is 열림 and carries a
  #              `상태=확인보류` row
  #   hobs=<v>   `관측` of that `확인보류` row, empty when hold=0
  #   hline=<n>  the ledger line number of that row, empty when hold=0
  #
  # A HOLD IS A MARK ON AN OPEN ROUND, NOT A ROUND STATE. A `확인보류` row
  # changes neither the round's state nor g, so the merge check, the poller's
  # key and the relay's verdict reader treat a held round exactly as any open
  # round; only `다음` and the relay read `hold`.
  #
  # ONE READER FOR FOUR CONSUMERS — the gate's CI layer, the merge check, the
  # poller's key and the relay's verdict reader — so none of them counts rounds
  # of its own and the four cannot derive different rounds from one ledger.
  #
  # A LABEL ROUND IS A ROUND, NOT A RERUN. `처분=라벨` rows — the label act's —
  # enter a, g and max exactly as rerun rows do, so a label that started a new
  # run moves the poller to a new round key and the merge check accepts only that
  # round's `통과`; they never enter u, the rerun budget. Rounds of both kinds
  # share one numbering, the next round being max + 1 whatever its kind, so a
  # rerun after an accepted label round opens a round of its own.
  #
  # THE ROUND RISES ON `수락` ONLY. A `요청` row opens a round and is written
  # before the POST, so a round GitHub never accepted — a gate that died after the
  # row, or a POST or confirmation that closed `실패` — keeps g where it was, and
  # what the poller sees in that window stays an observation of the earlier round
  # rather than reading as a re-failure. `요청` alone is what u counts, so one
  # rerun is never counted twice and a death after the row still spends it.
  local ledger="$1" seg="$2" sha="$3"
  if [ -z "$ledger" ] || [ ! -f "$ledger" ] || [ -z "$seg" ]; then
    printf 'u=0\na=없음\ng=0\nf=0\nfix=0\nbase=\nad=\nra=없음\nlab=0\nmax=0\nhold=0\nhobs=\nhline=\n'
    return 0
  fi
  LC_ALL=C awk -F'|' -v seg="$seg" -v sha="$sha" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function val(n,   i, f) {
      for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, n "=") == 1) return substr(f, length(n) + 2) }
      return ""
    }
    /^- `CI 처분` / {
      if (val("세그먼트") != seg) next
      d = val("처분"); s = val("상태"); h = val("head sha"); k = val("회차")
      if (d == "수정") {
        if (h != "" && !(h in fixsha)) { fixsha[h] = 1; f++ }
        if (h == sha) fix = 1
        next
      }
      if ((d != "재실행" && d != "라벨") || h != sha) next
      if (d == "라벨") lab = 1
      if (k !~ /^[0-9]+$/) next
      k = k + 0
      if (s == "요청") {
        if (d == "재실행") { u++; if (k > rtop) rtop = k }
        if (!(k in st)) st[k] = "열림"
        disp[k] = d
        req_base[k] = val("기본 브랜치")
        if (k > top) top = k
      } else if (s == "수락") {
        st[k] = "수락"; disp[k] = d
        if (k > g) g = k
        if (k > top) top = k
        if (d == "재실행" && k > rtop) rtop = k
      } else if (s == "실패") {
        st[k] = "실패"; disp[k] = d
        if (k > top) top = k
        if (d == "재실행" && k > rtop) rtop = k
      } else if (s == "확인보류" && d == "재실행") {
        hobs[k] = val("관측"); hln[k] = NR
      }
    }
    END {
      ad = (top + 0 > 0) ? disp[top] : ""
      if (ad == "재실행" && u + 0 == 0) a = "없음"
      else a = (top + 0 > 0) ? st[top] : ""
      if (a == "") a = "없음"
      ra = (u + 0 > 0 && rtop + 0 > 0) ? st[rtop] : ""
      if (ra == "") ra = "없음"
      hold = 0; ho = ""; hl = ""
      if (ra == "열림" && (rtop in hln)) { hold = 1; ho = hobs[rtop]; hl = hln[rtop] }
      printf "u=%d\na=%s\ng=%d\nf=%d\nfix=%d\nbase=%s\nad=%s\nra=%s\nlab=%d\nmax=%d\nhold=%d\nhobs=%s\nhline=%s\n", u, a, g, f, fix, req_base[g], ad, ra, lab, top, hold, ho, hl
    }
  ' "$ledger" 2>/dev/null || printf 'u=0\na=없음\ng=0\nf=0\nfix=0\nbase=\nad=\nra=없음\nlab=0\nmax=0\nhold=0\nhobs=\nhline=\n'
}

cc_ci_round_get() {
  # cc_ci_round_get <cc_ci_round output> <key> — one value of it.
  printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1
}

cc_ci_round_get_into() {
  # cc_ci_round_get_into <var> <cc_ci_round output> <key> — `cc_ci_round_get`,
  # set into <var>: the value of the first line that starts with `<key>=`.
  local __cg_l
  printf -v "$1" '%s' ""
  while IFS= read -r __cg_l; do
    case "$__cg_l" in "$3="*) printf -v "$1" '%s' "${__cg_l#"$3="}"; return 0 ;; esac
  done <<EOF
$2
EOF
  return 0
}

cc_ci_latest_verdict() {
  # cc_ci_latest_verdict <run-dir> <ledger> <segment> — `<상태>\t<관측>` of the
  # newest `checks` verdict of that segment's CURRENT ROUND, or nothing when the
  # segment has no verdict at all.
  #
  # THE THREE SOURCES IN THE POLLER'S OWN ORDER: the ledger's `checks` rows, then
  # every `checks.observed.draining.*` oldest first, then `checks.observed`. A
  # later source holds a later observation, so the last verdict found is the
  # newest. READ ONLY: no drain, no row, no `gh` — the relay and the watcher both
  # read through here, and the drain keeps its single caller on the act path.
  #
  # THE HEAD IS THE NEWEST VERDICT'S OWN SHA. This reader takes a segment id and
  # knows no worktree tip, so the pair whose round it reads is the one the newest
  # verdict was observed on, and g comes from `cc_ci_round` for that pair. Only
  # that `(segment, sha, g)` is counted: right after a rerun the earlier round's
  # `실패` does not wake the relay, and once a fix moves the head the new head's
  # first observation moves the pair, so the old head's rounds filter nothing on
  # it. A `실패` with checks still running reads `대기`, and so does a pair whose
  # current round has no verdict yet.
  #
  # THE RELAY'S WAKE DOES NOT READ ITS HEAD HERE. `cc_ci_relay_condition` takes
  # the head from the segment worktree and judges that head's round; this reader
  # stays for the callers that hold no worktree.
  local run_dir="$1" ledger="$2" seg="$3" recs="" last sha g pick st pend ob tab
  [ -n "$seg" ] || return 0
  tab=$(printf '\t')
  recs=$(cc_ci_records "$run_dir" "$ledger" "$seg")
  last=$(printf '%s\n' "$recs" | awk 'NF > 0' | tail -1)
  [ -n "$last" ] || return 0
  sha=${last%%"$tab"*}
  g=$(cc_ci_round_get "$(cc_ci_round "$ledger" "$seg" "$sha")" g)
  pick=$(printf '%s\n' "$recs" | LC_ALL=C awk -F'\t' -v sha="$sha" -v g="${g:-0}" \
    'NF > 0 && $1 == sha && $2 == g { p = $0 } END { printf "%s", p }')
  ob=$(printf '%s' "$last" | cut -f5)
  if [ -z "$pick" ]; then
    printf '대기\t%s' "$ob"
    return 0
  fi
  pend=$(printf '%s' "$pick" | cut -f3)
  st=$(printf '%s' "$pick" | cut -f4)
  ob=$(printf '%s' "$pick" | cut -f5)
  if [ "$st" = "실패" ] && [ "${pend:-0}" -gt 0 ] 2>/dev/null; then
    st="대기"
  fi
  printf '%s\t%s' "$st" "$ob"
}

cc_ci_records() {
  # cc_ci_records <run-dir> <ledger> <segment> — every verdict of that segment
  # from the three sources, oldest first, as
  # `<sha>\t<g>\t<진행 중>\t<상태>\t<관측>\t<원장 줄>` lines. The last column is
  # the ledger line number of a `checks` row, and `-` for an observation still
  # in a poller file: the relay's wake consumption compares a verdict's place in
  # the ledger with the last `교대 기동` row, and an observation not yet
  # transcribed has no place there.
  #
  # THE THREE SOURCES IN THE POLLER'S OWN ORDER: the ledger's `checks` rows, then
  # every `checks.observed.draining.*` oldest first, then `checks.observed`. An
  # empty <run-dir> reads the ledger alone, which is what the gate reads.
  local run_dir="$1" ledger="$2" seg="$3" f
  [ -n "$seg" ] || return 0
  if [ -n "$ledger" ] && [ -f "$ledger" ]; then
    LC_ALL=C awk -F'|' -v seg="$seg" '
      function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
      /^- `checks` / {
        hit = 0; st = ""; ob = ""; sh = ""; g = "0"; pd = "0"
        for (i = 2; i <= NF; i++) {
          f = trim($i)
          if (f == "세그먼트=" seg) hit = 1
          else if (index(f, "상태=") == 1) st = substr(f, length("상태=") + 1)
          else if (index(f, "관측=") == 1) ob = substr(f, length("관측=") + 1)
          else if (index(f, "head sha=") == 1) sh = substr(f, length("head sha=") + 1)
          else if (index(f, "재실행 회차=") == 1) g = substr(f, length("재실행 회차=") + 1)
          else if (index(f, "진행 중=") == 1) pd = substr(f, length("진행 중=") + 1)
        }
        if (g !~ /^[0-9]+$/) g = "0"
        if (pd !~ /^[0-9]+$/) pd = "0"
        if (hit && st != "") printf "%s\t%d\t%d\t%s\t%s\t%d\n", sh, g, pd, st, ob, NR
      }
    ' "$ledger" 2>/dev/null || true
  fi
  [ -n "$run_dir" ] || return 0
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$f" ] || continue
    cc_ci_observed_records "$f" "$seg" | awk 'NF > 0 { print $0 "\t-" }'
  done <<EOF
$( { ls -tr "$run_dir"/checks.observed.draining.* 2>/dev/null || true; } )
EOF
  cc_ci_observed_records "$run_dir/checks.observed" "$seg" | awk 'NF > 0 { print $0 "\t-" }'
  return 0
}

cc_ci_observed_records() {
  # cc_ci_observed_records <file> <segment> — every verdict of that segment in
  # one poller file as `<sha>\t<g>\t<진행 중>\t<상태>\t<관측>` lines, oldest
  # first. A status outside the poller's vocabulary is skipped, the way the drain
  # skips it. A line of the earlier seven-column shape (time, segment, PR, sha,
  # 상태, 필수 집합, 실패 체크) reads as round 0 with nothing running.
  [ -f "$1" ] || return 0
  LC_ALL=C awk -F'\t' -v seg="$2" '
    $2 == seg && ($5 == "대기" || $5 == "통과" || $5 == "실패" || $5 == "미등록" || $5 == "판정 불가") {
      g = 0; pd = 0
      if (NF >= 9 && $6 ~ /^[0-9]+$/ && $7 ~ /^[0-9]+$/) { g = $6 + 0; pd = $7 + 0 }
      printf "%s\t%d\t%d\t%s\t%s\n", $4, g, pd, $5, $1
    }
  ' "$1" 2>/dev/null || true
}

cc_ci_observed_verdict() {
  # cc_ci_observed_verdict <file> <segment> — the last verdict for that segment
  # in one poller file (tab-separated: time, segment, PR, sha, 상태, …), as
  # `<상태>\t<관측>`, or nothing. A status outside the poller's vocabulary is
  # skipped, the way the drain skips it.
  [ -f "$1" ] || return 0
  LC_ALL=C awk -F'\t' -v seg="$2" '
    $2 == seg && ($5 == "대기" || $5 == "통과" || $5 == "실패" || $5 == "미등록" || $5 == "판정 불가") { last = $5 "\t" $1 }
    END { printf "%s", last }
  ' "$1" 2>/dev/null || true
}

cc_relay_result_after_ref() {
  # cc_relay_result_after_ref <ledger> [<run-dir>] — succeeds when a
  # `stage-result` row follows the reference row: the ledger's latest `handoff
  # 사유=대기`, or — while the relay waits out a shift that died of the limit,
  # which the gate says by a `reset=교대#…` entry in `relay.live` — the latest
  # `handoff` of all, that shift's `무기록`.
  #
  # THE STAGE WAKE IS ALSO READ FROM THE LEDGER, NOT FROM LIVENESS ALONE. The
  # wait set is derived again at three moments — the handoff, the relay's start,
  # a seat re-entry — and a stage that ended between two of them has left the
  # live set without ever being seen to end. Its `stage-result` row is still
  # there, after the reference row.
  #
  # THE `무기록` REFERENCE IS WHY THE SECOND ARGUMENT EXISTS. Read from an older
  # shift's `대기`, the cut attempt's own `한도 종료` row — and after a reboot the
  # settlement's `외부 종료` rows — would stand after the reference and wake the
  # relay before the reset it is holding for. Whether the death was limit-shaped
  # is the gate's judgement, from the stream with jq; it reaches this file only
  # as the entry it wrote, so no stream is read here.
  #
  # A SHIFT THE GATE MOVED TO A LISTED ACCOUNT leaves no `교대#…` entry: its
  # reset is that account's, and the relay does not wait it out. The relay holds
  # after a `무기록` only when the gate allowed it, so a live relay record under a
  # latest `무기록` makes that row the reference too.
  local anyref=0
  [ -n "$1" ] && [ -f "$1" ] || return 1
  case ",$(cc_relay_field "${2:-}" reset)," in *,교대#*) anyref=1 ;; esac
  if [ "$anyref" = 0 ] && [ -n "${2:-}" ] && [ -f "$2/relay.live" ]; then
    case "$( { LC_ALL=C grep -E '^- `handoff` ' "$1" 2>/dev/null || true; } | tail -1)" in
      *' | 사유=무기록 | '*|*' | 사유=무기록') anyref=1 ;;
    esac
  fi
  # `사유=이월` is a reference row too: the relay waits after it as after `대기`.
  LC_ALL=C awk -v anyref="$anyref" '
    /^- `handoff` / {
      if (anyref == 1 || index($0, " | 사유=대기 | ") > 0 || index($0, " | 사유=이월 | ") > 0) { ref = 1; after = 0 }
    }
    /^- `stage-result` / { if (ref) after = 1 }
    END { exit(after ? 0 : 1) }
  ' "$1"
}

# THE RESET GRACE — how long past a cut's `resetsAt` the relay waits before it
# wakes for that reset. Every one of 37 re-attachments after a reset found a
# first frame that was not `rejected`, the earliest 118 seconds after it, so 60
# is the floor that was measured to hold and nothing below it was. The test hook
# `CC_GATE_RESET_GRACE_TEST_SECONDS` may only shorten it, the shape of the
# relay's hold hook: a test waits less, and a real wait is never lengthened.
CC_RESET_GRACE_SECONDS=60

cc_reset_grace() {
  local t="${CC_GATE_RESET_GRACE_TEST_SECONDS:-}"
  case "$t" in
    ''|*[!0-9]*) printf '%s' "$CC_RESET_GRACE_SECONDS"; return 0 ;;
  esac
  t=$((10#$t))
  if [ "$t" -ge 0 ] && [ "$t" -lt "$CC_RESET_GRACE_SECONDS" ]; then
    printf '%s' "$t"
  else
    printf '%s' "$CC_RESET_GRACE_SECONDS"
  fi
}

cc_relay_cut_cleared_at() {
  # cc_relay_cut_cleared_at <ledger> <key> — the `기록 시각` epoch of the first
  # `한도 해제` row below the cut row of <key>, or empty. The cut row of a stage
  # key is that stage's latest `stage-result`; of `교대#<n>` it is that shift's
  # `무기록` handoff. The row is found by its fixed head, never by a substring
  # of the line, so a field that quotes the row name does not match.
  local ledger="$1" key="$2" at
  [ -n "$ledger" ] && [ -f "$ledger" ] && [ -n "$key" ] || return 0
  at=$(LC_ALL=C awk -F'|' -v key="$key" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function has(f,   i) { for (i = 2; i <= NF; i++) if (trim($i) == f) return 1; return 0 }
    function val(n,   i, f) {
      for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, n "=") == 1) return substr(f, length(n) + 2) }
      return ""
    }
    BEGIN { shift = (index(key, "교대#") == 1) ? substr(key, length("교대#") + 1) : "" }
    /^- `stage-result` / { if (shift == "" && has("스테이지=" key)) { cut = 1; at = "" } ; next }
    /^- `handoff` / { if (shift != "" && has("교대=" shift) && has("사유=무기록")) { cut = 1; at = "" } ; next }
    /^- `한도 해제` / { if (cut && at == "") at = val("기록 시각") }
    END { printf "%s", at }
  ' "$ledger" 2>/dev/null || true)
  [ -n "$at" ] || return 0
  cc_iso_to_epoch "$at"
}

# THE CI WAIT'S TWO CLOCKS, declared once and read by the gate, the relay and
# the watcher alike. On a CI join target (a routed run's segment whose cutpoint
# is `PR`, `머지` or `배포`):
#   - a round-0 verdict V reading `미등록` counts as "no CI" once its `관측` is
#     `CC_CI_UNREGISTERED_GRACE_SECONDS` old. The poller writes one row per
#     transition, so an unbroken `미등록` is one row and its `관측` is the first
#     sighting; a round that went `미등록` → `판정 불가` → `미등록` restarts the
#     grace at the last transition.
#   - every other wait for a verdict — no row, `대기`, a failure still running,
#     `판정 불가`, `미등록` — ends at the earlier of two deadlines, and `다음`
#     then reads `CI 대기 한도`:
#       the stall limit   `CC_CI_STALL_SECONDS` after the last progress P, the
#                         later of the wait clock (`cc_ci_wait_clock`) and the
#                         progress clock (`cc_ci_progress_clock`);
#       the absolute cap  `CC_CI_WAIT_CAP_SECONDS` after the wait clock,
#                         however long the progress goes on.
#     Progress is a change of the (`상태`, `진행 중`) pair between the round's
#     verdicts with every `판정 불가` left out: a check that ends lowers the
#     running count and a check that registers raises it, and the poller writes
#     a line for each. A `판정 불가`, and a verdict that comes back to the pair
#     before it, is not progress. `cc_ci_wait_deadline` gives the earlier
#     deadline; `cc_ci_wait_capped` says whether it has passed.
#   - the verdict V of a round is its newest verdict, except that a newest
#     `판정 불가` whose newest earlier non-`판정 불가` verdict is `통과` leaves
#     that `통과` as V (`cc_ci_pick_verdict`; the gate's `gate_ci_verdict_row`
#     and its `CI 결과` clause reader `gate_clause_ci_checks_state` apply the
#     same rule to ledger rows). A `통과` of one head and round does
#     not go back by itself on GitHub, so a `gh pr checks` that broke once after
#     it must not put the round back to waiting with its clock long past. A
#     `판정 불가` after `대기`, `실패` or `미등록` stays V.
# The grace measured against one sample: CI started 33 seconds after the commit
# and the 60-second poller saw `대기` at 84, so 300 leaves three times that. The
# two limits measured against three observed CIs whose checks all passed: the
# longest gap between two checks ending was 955 seconds and the longest single
# check took 3179, so a 5400-second stall never parks a CI still finishing its
# last long shard; the last check ended 8191 and 7621 seconds after the wait
# clock, so 14400 leaves 1.7 times that. A CI with no progress at all from the
# start parks at the stall limit, earlier than the absolute cap. Both are
# constants, never read from the environment.
CC_CI_UNREGISTERED_GRACE_SECONDS=300
CC_CI_STALL_SECONDS=5400
CC_CI_WAIT_CAP_SECONDS=14400
# A rerun round held for confirmation (`CI 처분 … 처분=재실행 상태=확인보류`:
# every POST answered 2xx but the attempt or the checks screen did not move
# inside the act's own confirmation loops) is confirmed again once, by a later
# shift, `CC_CI_RERUN_RECHECK_SECONDS` after the hold row's `관측`. Until then
# `다음` reads `CI 대기`; from then on `CI 재실행`, and the relay wakes on it.
# A constant, never read from the environment: the wait is what keeps the same
# shift from confirming again seconds later.
CC_CI_RERUN_RECHECK_SECONDS=120
# The longest the job budget holds one segment push: past it the push leaves
# with no room for its jobs. `cc_ci_wait_clock` leaves out no more than this per
# hold, so a hold whose closing row is missing cannot push a wait limit back for
# ever. A constant, never read from the environment.
CC_CI_PUSH_HOLD_CAP_SECONDS=3600

cc_ci_push_hold_seconds() {
  # cc_ci_push_hold_seconds <ledger> <segment> <from epoch> <to epoch> — the
  # seconds between the two times the job budget held that segment's push. A hold
  # runs from the `보류 시작` of a `push 보류` row reading `상태=시작` to the `관측`
  # of the `해제` row after it, or to <to> while none follows, and counts at most
  # CC_CI_PUSH_HOLD_CAP_SECONDS. A `시작` row met while another hold is open ends
  # that one, so no second is counted twice. Rows pair by segment, not by head:
  # a commit made during a hold does not end it.
  local ledger="$1" seg="$2" from="$3" to="$4" s e a b sum=0 tab
  [ -n "$ledger" ] && [ -f "$ledger" ] || { printf '0'; return 0; }
  tab=$(printf '\t')
  while IFS="$tab" read -r s e; do
    [ -n "$s" ] || continue
    a=$(cc_iso_to_epoch "$s")
    [ -n "$a" ] || continue
    if [ "$e" = "-" ]; then b=$to; else b=$(cc_iso_to_epoch "$e"); fi
    [ -n "$b" ] || b=$to
    [ $((b - a)) -le "$CC_CI_PUSH_HOLD_CAP_SECONDS" ] || b=$((a + CC_CI_PUSH_HOLD_CAP_SECONDS))
    [ "$a" -ge "$from" ] || a=$from
    [ "$b" -le "$to" ] || b=$to
    [ "$b" -le "$a" ] || sum=$((sum + b - a))
  done <<EOF
$(LC_ALL=C awk -F'|' -v seg="$seg" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function val(n,   i, f) {
      for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, n "=") == 1) return substr(f, length(n) + 2) }
      return ""
    }
    /^- `push 보류` / {
      if (val("세그먼트") != seg) next
      st = val("상태")
      if (st == "시작") {
        if (open != "") print open "\t" val("보류 시작")
        open = val("보류 시작")
      } else if (st == "해제" && open != "") { print open "\t" val("관측"); open = "" }
    }
    END { if (open != "") print open "\t-" }
  ' "$ledger" 2>/dev/null || true)
EOF
  printf '%s' "$sum"
}

cc_ci_segment_row_field() {
  # cc_ci_segment_row_field <ledger> <segment> <key> — <key> of the segment's
  # last `segment` row, the one whose `id` field equals <segment>, or empty.
  # The same row the gate's `gate_segment_field` reads.
  [ -n "$1" ] && [ -f "$1" ] && [ -n "$2" ] || return 0
  LC_ALL=C awk -F'|' -v seg="$2" -v key="$3" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^- `segment` / {
      hit = 0; v = ""
      for (i = 2; i <= NF; i++) {
        f = trim($i)
        if (f == "id=" seg) hit = 1
        else if (index(f, key "=") == 1) v = substr(f, length(key) + 2)
      }
      if (hit) last = v
    }
    END { printf "%s", last }
  ' "$1" 2>/dev/null || true
}

cc_ci_worktree_head() {
  # cc_ci_worktree_head <worktree> — the commit that worktree's HEAD names, or
  # empty. A local read: no fetch, no network.
  [ -n "$1" ] && [ -d "$1" ] || return 0
  ( cd "$1" 2>/dev/null && git --no-optional-locks rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null ) || true
}

cc_ci_wait_clock() {
  # cc_ci_wait_clock <run-dir> <ledger> <segment> <head sha> <round> <worktree>
  # — `<UTC time>\t<evidence line>`: when the wait for round <round> of
  # (segment, head) began, and the ledger line of the row it was read from.
  # The sources, first that parses wins:
  #   1. the earliest verdict of that (segment, head, round) — its `관측`;
  #   2. on a round ≥ 1, the newest `CI 처분 처분=재실행 상태=수락` row of
  #      (segment, head) — its `관측`, which the gate stamps in UTC;
  #   3. the head's commit time, read in UTC, whatever the round.
  #   4. once one of the three has set the clock, the latest `기록 시각` of the
  #      segment's `중단 답` rows a person gave replaces it when later — the
  #      latest, not the last row, because a carried row repeats an earlier
  #      row's time. A row whose `답한 주체` is `교대`, `좌석` or `스테이지`, or that has no
  #      `답한 주체` and whose `근거` opens with `자동 채택(구속-이탈) — `, is not
  #      a person's (the two branches of the gate's `gate_halt_answer_is_auto`).
  #      A `기록 시각` that does not parse leaves out that row only.
  # The evidence line is `-` for a verdict still in a poller file and empty for
  # the commit time, which no row carries.
  #
  # A PERSON'S ANSWER RESTARTS THE WAIT. The time a segment spent waiting on a
  # person, at whatever halt, is not CI's to spend, so one answer buys one cap
  # from its own time. Taking the later of the two never moves the clock back.
  #
  # THE EARLIEST ROW, NOT THE NEWEST: a round whose verdict goes back and forth
  # is measured from its first sighting, so the clock never moves back. A round
  # ≥ 1 opens on its acceptance rather than on the failure before it, so a rerun
  # accepted late does not start its round already past the cap.
  #
  # A SOURCE THAT DOES NOT PARSE IS ABSENT, and the commit time stands behind
  # every one, so on a head that resolves the clock is always set and one badly
  # written row cannot make the cap disappear. The commit time is read with
  # `format-local` under `TZ=UTC`: `cc_iso_to_epoch` drops any offset, and a
  # `%cI` of `+09:00` would shift the clock by nine hours.
  #
  # THE TIME THE JOB BUDGET HELD THE PUSH IS ADDED LAST, whichever source set the
  # clock: the seconds `cc_ci_push_hold_seconds` counts between the clock and
  # now. No check can run for a head that has not been pushed, so a hold spends
  # neither the stall limit nor the absolute cap; both start from this clock, so
  # one addition moves both. The evidence line stays the row the clock was read
  # from.
  local run_dir="$1" ledger="$2" seg="$3" sha="$4" g="${5:-0}" wt="$6" r ob
  local res="" tab t ln ep bep="" best="" bestln="" cur held
  [ -n "$seg" ] && [ -n "$sha" ] || return 0
  tab=$(printf '\t')
  r=$(cc_ci_records "$run_dir" "$ledger" "$seg" \
      | LC_ALL=C awk -F'\t' -v sha="$sha" -v g="$g" 'NF > 0 && $1 == sha && $2 == g { print; exit }')
  if [ -n "$r" ]; then
    ob=$(printf '%s' "$r" | cut -f5)
    if [ -n "$(cc_iso_to_epoch "$ob")" ]; then
      res="$ob$tab$(printf '%s' "$r" | cut -f6)"
    fi
  fi
  if [ -z "$res" ] && [ "$g" -ge 1 ] 2>/dev/null && [ -n "$ledger" ] && [ -f "$ledger" ]; then
    r=$(LC_ALL=C awk -F'|' -v seg="$seg" -v sha="$sha" '
      function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
      function val(n,   i, f) {
        for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, n "=") == 1) return substr(f, length(n) + 2) }
        return ""
      }
      /^- `CI 처분` / {
        if (val("세그먼트") == seg && val("처분") == "재실행" && val("상태") == "수락" && val("head sha") == sha)
          p = val("관측") "\t" NR
      }
      END { printf "%s", p }
    ' "$ledger" 2>/dev/null || true)
    ob=$(printf '%s' "$r" | cut -f1)
    if [ -n "$r" ] && [ -n "$(cc_iso_to_epoch "$ob")" ]; then
      res="$r"
    fi
  fi
  if [ -z "$res" ] && [ -n "$wt" ] && [ -d "$wt" ]; then
    ob=$( ( cd "$wt" 2>/dev/null && TZ=UTC git --no-optional-locks log -1 \
            --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%cd "$sha" 2>/dev/null ) || true)
    [ -z "$(cc_iso_to_epoch "$ob")" ] || res="$ob$tab"
  fi
  [ -n "$res" ] || return 0
  if [ -n "$ledger" ] && [ -f "$ledger" ]; then
    r=$(LC_ALL=C awk -F'|' -v seg="$seg" '
      function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
      function val(n,   i, f) {
        for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, n "=") == 1) return substr(f, length(n) + 2) }
        return ""
      }
      /^- `중단 답` / {
        if (val("세그먼트") != seg) next
        by = val("답한 주체")
        if (by == "교대" || by == "좌석" || by == "스테이지") next
        if (by == "" && index(val("근거"), "자동 채택(구속-이탈) — ") == 1) next
        print val("기록 시각") "\t" NR
      }
    ' "$ledger" 2>/dev/null || true)
    while IFS="$tab" read -r t ln; do
      [ -n "$t" ] || continue
      ep=$(cc_iso_to_epoch "$t")
      [ -n "$ep" ] || continue
      if [ -z "$bep" ] || [ "$ep" -gt "$bep" ]; then bep=$ep; best=$t; bestln=$ln; fi
    done <<EOF
$r
EOF
    if [ -n "$bep" ]; then
      cur=$(cc_iso_to_epoch "${res%%"$tab"*}")
      if [ -z "$cur" ] || [ "$bep" -gt "$cur" ]; then res="$best$tab$bestln"; fi
    fi
    if LC_ALL=C grep -qF -e '- `push 보류` ' "$ledger" 2>/dev/null; then
      cur=$(cc_iso_to_epoch "${res%%"$tab"*}")
      held=$(cc_ci_push_hold_seconds "$ledger" "$seg" "$cur" "$(date -u +%s)")
      [ "$held" -eq 0 ] || res="$(cc_epoch_to_iso $((cur + held)))$tab${res#*"$tab"}"
    fi
  fi
  printf '%s' "$res"
}

cc_ci_unregistered_expired() {
  # cc_ci_unregistered_expired <상태> <round> <관측> [<now>] — succeeds when a
  # verdict is round 0's `미등록` and its `관측` is at least the grace old.
  local ep now="${4:-}"
  [ "$1" = "미등록" ] && [ "${2:-0}" = "0" ] || return 1
  ep=$(cc_iso_to_epoch "$3")
  [ -n "$ep" ] || return 1
  [ -n "$now" ] || now=$(date -u +%s)
  [ $((ep + CC_CI_UNREGISTERED_GRACE_SECONDS)) -le "$now" ]
}

cc_ci_pick_verdict() {
  # cc_ci_pick_verdict <head sha> <round> — reads `cc_ci_records` lines on
  # standard input and prints V of that (head, round): its newest record, or,
  # when that newest record is `판정 불가` and the newest earlier record that
  # is not `판정 불가` is `통과`, that `통과` record. Nothing when the pair has
  # no record. The relay's condition and the gate's time arms read V here.
  LC_ALL=C awk -F'\t' -v sha="$1" -v g="$2" '
    NF > 0 && $1 == sha && $2 == g { p = $0; ps = $4; if ($4 != "판정 불가") { q = $0; qs = $4 } }
    END {
      if (ps == "판정 불가" && qs == "통과") printf "%s", q
      else printf "%s", p
    }'
}

cc_ci_progress_clock() {
  # cc_ci_progress_clock <run-dir> <ledger> <segment> <head sha> <round> —
  # `<UTC time>\t<evidence line>`: when the CI of that (segment, head, round)
  # last made progress, or nothing when it has no verdict. The round's records
  # (`cc_ci_records`) are read oldest first with every `판정 불가` left out;
  # the answer is the `관측` and the evidence column of the first record of
  # the last unbroken stretch of records sharing one (`상태`, `진행 중`) pair.
  # A verdict that came back to the pair before it, across a `판정 불가`, so
  # continues that stretch and is not progress.
  local run_dir="$1" ledger="$2" seg="$3" sha="$4" g="${5:-0}"
  [ -n "$seg" ] && [ -n "$sha" ] || return 0
  cc_ci_records "$run_dir" "$ledger" "$seg" \
    | LC_ALL=C awk -F'\t' -v sha="$sha" -v g="$g" '
        NF > 0 && $1 == sha && $2 == g && $4 != "판정 불가" {
          k = $4 SUBSEP ($3 + 0)
          if (k != pk) { t = $5 "\t" $6; pk = k }
        }
        END { printf "%s", t }'
}

cc_ci_wait_deadline() {
  # cc_ci_wait_deadline <wait clock time> [<last progress time>] — the epoch the
  # wait ends at: the earlier of the wait clock plus `CC_CI_WAIT_CAP_SECONDS`
  # and the last progress plus `CC_CI_STALL_SECONDS`, where the last progress is
  # the later of the wait clock and <last progress time>. A progress time that
  # is empty or does not parse reads as the wait clock. Nothing when the wait
  # clock does not parse.
  local ep pp cap st
  ep=$(cc_iso_to_epoch "$1")
  [ -n "$ep" ] || return 0
  pp=""
  [ -z "${2:-}" ] || pp=$(cc_iso_to_epoch "$2")
  if [ -z "$pp" ] || [ "$pp" -lt "$ep" ]; then pp=$ep; fi
  cap=$((ep + CC_CI_WAIT_CAP_SECONDS)); st=$((pp + CC_CI_STALL_SECONDS))
  if [ "$st" -lt "$cap" ]; then printf '%s' "$st"; else printf '%s' "$cap"; fi
}

cc_ci_wait_capped() {
  # cc_ci_wait_capped <wait clock time> [<now>] [<last progress time>] —
  # succeeds when the wait's deadline (`cc_ci_wait_deadline`) has passed: the
  # absolute cap since the wait clock, or the stall limit since the last
  # progress. An empty <now> is the current time.
  local dl now="${2:-}"
  dl=$(cc_ci_wait_deadline "$1" "${3:-}")
  [ -n "$dl" ] || return 1
  [ -n "$now" ] || now=$(date -u +%s)
  [ "$dl" -le "$now" ]
}

cc_ci_rerun_parked() {
  # cc_ci_rerun_parked <ledger> <segment> <head sha> — succeeds when a rerun
  # `도달 park` row of the segment stands below the first `checks` row of
  # (segment, head). The park row carries no head, so the head is tied to it by
  # line order: an older head's park sits above the new head's first verdict. A
  # head with no `checks` row in the ledger has no park of its own yet.
  [ -n "$1" ] && [ -f "$1" ] && [ -n "$2" ] && [ -n "$3" ] || return 1
  LC_ALL=C awk -F'|' -v seg="$2" -v sha="$3" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function val(n,   i, f) {
      for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, n "=") == 1) return substr(f, length(n) + 2) }
      return ""
    }
    /^- `checks` / { if (!first && val("세그먼트") == seg && val("head sha") == sha) first = NR; next }
    /^- `blocked` / {
      if (!first) next
      d = val("도달 판정")
      if (val("사유") == "도달 park" && val("세그먼트") == seg && (d == "재실행대상미상" || d == "재실행배포트리거")) hit = 1
    }
    END { exit(hit ? 0 : 1) }
  ' "$1" 2>/dev/null
}

cc_ci_relay_condition() {
  # cc_ci_relay_condition <run-dir> <ledger> <segment> [<now>] — the wake
  # conditions of a segment the relay waits on for CI, one
  # `<wake epoch>\t<evidence line>` line each in the order they stand, or
  # nothing when there is none:
  #   `통과`, or a failure with nothing running   wake at the verdict's `관측`
  #   a held rerun round past its recheck time    wake at the hold row's
  #                                               `관측 + recheck`, evidence
  #                                               that row (`hline`)
  #   round 0's `미등록` past the grace            wake at `관측 + grace`
  #   the wait's deadline reached                 wake at `cc_ci_wait_deadline`
  #                                               (the stall limit or the
  #                                               absolute cap, the earlier)
  # No verdict, `대기`, a failure still running, `판정 불가` and `미등록`
  # inside the grace do not wake before that deadline, and a verdict that only
  # moves the running count is progress, which moves the deadline and wakes
  # nothing. V is `cc_ci_pick_verdict`'s.
  #
  # AN EXPIRED `미등록` IS FOLLOWED BY THE CAP. A shift that woke on the expiry
  # and still ended waiting on CI consumed that condition, and the same verdict
  # row still stands; the cap is then the wait's end, so its line comes after
  # and the caller takes the first one not consumed.
  #
  # THE HEAD IS THE SEGMENT WORKTREE'S TIP, read from the `워크트리` of the
  # segment's last `segment` row, so a verdict of another head never wakes. A
  # worktree that does not resolve falls back to the newest verdict's own sha.
  local run_dir="$1" ledger="$2" seg="$3" now="${4:-}" tab recs last wt h g v st pend ob ln ep clk rd hl hep pg
  [ -n "$seg" ] || return 0
  tab=$(printf '\t')
  [ -n "$now" ] || now=$(date -u +%s)
  recs=$(cc_ci_records "$run_dir" "$ledger" "$seg")
  wt=$(cc_ci_segment_row_field "$ledger" "$seg" '워크트리')
  h=$(cc_ci_worktree_head "$wt")
  if [ -z "$h" ]; then
    last=$(printf '%s\n' "$recs" | awk 'NF > 0' | tail -1)
    [ -n "$last" ] || return 0
    h=${last%%"$tab"*}
  fi
  rd=$(cc_ci_round "$ledger" "$seg" "$h")
  g=$(cc_ci_round_get "$rd" g)
  g=${g:-0}
  # THE HELD ROUND'S RECHECK, ahead of every early return and of the other
  # condition lines but right after a verdict line: a held round leaves g where
  # it was, so its verdict line is normally a `통과` or a settled `실패` that
  # returns at once, and the consumer stops at the first line not consumed.
  # Printed only once the recheck time has come — the consumer wakes on any
  # line — or when `관측` does not parse, which reads as past.
  hl=""
  if [ "$(cc_ci_round_get "$rd" hold)" = "1" ]; then
    hep=$(cc_iso_to_epoch "$(cc_ci_round_get "$rd" hobs)")
    if [ -z "$hep" ]; then
      hl=$(printf '\t%s' "$(cc_ci_round_get "$rd" hline)")
    elif [ "$now" -ge $((hep + CC_CI_RERUN_RECHECK_SECONDS)) ]; then
      hl=$(printf '%s\t%s' "$((hep + CC_CI_RERUN_RECHECK_SECONDS))" "$(cc_ci_round_get "$rd" hline)")
    fi
  fi
  v=$(printf '%s\n' "$recs" | cc_ci_pick_verdict "$h" "$g")
  if [ -n "$v" ]; then
    pend=$(printf '%s' "$v" | cut -f3); st=$(printf '%s' "$v" | cut -f4)
    ob=$(printf '%s' "$v" | cut -f5); ln=$(printf '%s' "$v" | cut -f6)
    if [ "$st" = "통과" ] || { [ "$st" = "실패" ] && [ "${pend:-0}" -eq 0 ] 2>/dev/null; }; then
      printf '%s\t%s\n' "$(cc_iso_to_epoch "$ob")" "$ln"
      [ -z "$hl" ] || printf '%s\n' "$hl"
      return 0
    fi
  fi
  [ -z "$hl" ] || printf '%s\n' "$hl"
  if [ -n "$v" ]; then
    if cc_ci_unregistered_expired "$st" "$g" "$ob" "$now"; then
      printf '%s\t%s\n' "$(( $(cc_iso_to_epoch "$ob") + CC_CI_UNREGISTERED_GRACE_SECONDS ))" "$ln"
    fi
  fi
  clk=$(cc_ci_wait_clock "$run_dir" "$ledger" "$seg" "$h" "$g" "$wt")
  [ -n "$clk" ] || return 0
  pg=$(cc_ci_progress_clock "$run_dir" "$ledger" "$seg" "$h" "$g")
  pg=${pg%%"$tab"*}
  cc_ci_wait_capped "${clk%%"$tab"*}" "$now" "$pg" || return 0
  ep=$(cc_ci_wait_deadline "${clk%%"$tab"*}" "$pg")
  printf '%s\t%s\n' "$ep" "${clk#*"$tab"}"
}

cc_ci_early_condition() {
  # cc_ci_early_condition <run-dir> <ledger> <segment> — the relay's reading of
  # the early rerun predicate E, as `<wake epoch>\t<evidence line>`, or nothing:
  # a run the CI layer stands on — `<run-dir>/routing-guard` reads `1`, or
  # `<run-dir>/ci-layer` reads `1` and `<run-dir>/fixed-graph` is absent, the
  # same judgment as `run_ci_layer` of `run.sh`, inlined because this file does
  # not source that one — the segment neither
  # `머지됨` nor `park`, a live review stage on it, its worktree tip resolves,
  # no round of either kind on that head (max = 0, so an accepted label round,
  # which never raises u, ends it too), round 0's verdict a failure with
  # nothing running, and no rerun `도달 park` row below the head's first
  # `checks` row. The wake is that verdict's `관측`.
  #
  # THE CUTPOINT IS NOT READ. This file opens no manifest, and it need not: a
  # `checks` row exists only where a pull request does, and the router opens
  # one only at a cutpoint of `PR` or above, so a segment the rest of E holds
  # for is a CI join target. THE `라벨 인정` ROWS ARE NOT READ EITHER, for the
  # same reason, so this copy is a superset of the gate's `gate_ci_early`,
  # which also drops a failure of an acknowledged check. A shift woken for one
  # finds `ci_early[]` empty and takes no act, and the consumption rule wakes
  # it on that evidence once. The gate's clause only makes E false, so this
  # copy never misses a wake the gate's would give.
  local run_dir="$1" ledger="$2" seg="$3" st wt h mx recs v
  [ -n "$run_dir" ] && [ -n "$seg" ] || return 0
  if [ "$( { sed -n '1p' "$run_dir/routing-guard" 2>/dev/null || true; } | tr -d '[:space:]')" != "1" ]; then
    [ ! -e "$run_dir/fixed-graph" ] || return 0
    [ "$( { sed -n '1p' "$run_dir/ci-layer" 2>/dev/null || true; } | tr -d '[:space:]')" = "1" ] || return 0
  fi
  st=$(cc_ci_segment_row_field "$ledger" "$seg" '상태')
  case "$st" in 머지됨|park) return 0 ;; esac
  cc_stage_is_live "$run_dir" "$seg" || return 0
  [ "$(cc_stage_kind "$run_dir" "$ledger" "$seg")" = "review" ] || return 0
  wt=$(cc_ci_segment_row_field "$ledger" "$seg" '워크트리')
  h=$(cc_ci_worktree_head "$wt")
  [ -n "$h" ] || return 0
  mx=$(cc_ci_round_get "$(cc_ci_round "$ledger" "$seg" "$h")" max)
  [ "${mx:-0}" = "0" ] || return 0
  recs=$(cc_ci_records "$run_dir" "$ledger" "$seg")
  v=$(printf '%s\n' "$recs" | LC_ALL=C awk -F'\t' -v sha="$h" \
    'NF > 0 && $1 == sha && $2 == 0 { p = $0 } END { printf "%s", p }')
  [ -n "$v" ] || return 0
  [ "$(printf '%s' "$v" | cut -f4)" = "실패" ] || return 0
  [ "$(printf '%s' "$v" | cut -f3)" = "0" ] || return 0
  if cc_ci_rerun_parked "$ledger" "$seg" "$h"; then return 0; fi
  printf '%s\t%s\n' "$(cc_iso_to_epoch "$(printf '%s' "$v" | cut -f5)")" "$(printf '%s' "$v" | cut -f6)"
}

cc_relay_last_shift_launch() {
  # cc_relay_last_shift_launch <ledger> — `<line>\t<기록 시각 epoch>` of the
  # ledger's last `교대 기동` row, or nothing.
  local r tab
  [ -n "$1" ] && [ -f "$1" ] || return 0
  tab=$(printf '\t')
  r=$(LC_ALL=C awk -F'|' '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^- `교대 기동` / {
      at = ""
      for (i = 2; i <= NF; i++) { f = trim($i); if (index(f, "기록 시각=") == 1) at = substr(f, length("기록 시각=") + 1) }
      p = NR "\t" at
    }
    END { printf "%s", p }
  ' "$1" 2>/dev/null || true)
  [ -n "$r" ] || return 0
  printf '%s\t%s' "${r%%"$tab"*}" "$(cc_iso_to_epoch "${r#*"$tab"}")"
}

cc_failover_wait_resume() {
  # cc_failover_wait_resume <ledger> — the resume time, as epoch seconds, of the
  # run's account-failover wait, or nothing when the run is not in one.
  #
  # ONE DEFINITION FOR THE GATE, THE RELAY, THE FLEET TICK AND THE WATCHER. A
  # run is in that wait when the latest `계정 이전` row after the latest
  # `handoff` reads `결과=대기`, and its `재개 시각` is the resume time. A row of
  # any other result after it ends the wait, and so does a new `handoff`.
  # Read from the file and not a row memo: readers call it while the gate
  # appends.
  local at
  cc_failover_wait_resume_into at "${1:-}"
  printf '%s' "$at"
}

cc__failover_row() {
  # cc__failover_row <ledger> — the latest `계정 이전` row after the latest
  # `handoff`, or nothing.
  LC_ALL=C awk '
    /^- `handoff` / { r = "" }
    /^- `계정 이전` / { r = $0 }
    END { printf "%s", r }
  ' "$1" 2>/dev/null || true
}

cc_failover_wait_resume_into() {
  # cc_failover_wait_resume_into <var> <ledger> — `cc_failover_wait_resume`,
  # set into <var>. The file is read by one `awk`, through the parse memo, so
  # only a caller that opened a memo window reuses the row; the `재개 시각` field
  # of the row it finds — the last `|`-separated field after the first that
  # starts with `재개 시각=` once its blanks and tabs are trimmed — is taken out
  # by expansions, and the stamp is converted by `cc_iso_to_epoch_into`.
  local __fw_r __fw_rest __fw_f __fw_at="" __fw_tab=$'\t'
  printf -v "$1" '%s' ""
  [ -n "${2:-}" ] && [ -f "$2" ] || return 0
  cc__memo_capture __fw_r cc__failover_row "$2"
  case "$__fw_r" in *" | 결과=대기 | "*) : ;; *) return 0 ;; esac
  __fw_rest=${__fw_r#*|}
  while :; do
    __fw_f=${__fw_rest%%|*}
    while :; do
      case "$__fw_f" in ' '*|"$__fw_tab"*) __fw_f=${__fw_f#?} ;; *) break ;; esac
    done
    while :; do
      case "$__fw_f" in *' '|*"$__fw_tab") __fw_f=${__fw_f%?} ;; *) break ;; esac
    done
    case "$__fw_f" in "재개 시각="*) __fw_at=${__fw_f#"재개 시각="} ;; esac
    case "$__fw_rest" in *'|'*) __fw_rest=${__fw_rest#*|} ;; *) break ;; esac
  done
  [ -n "$__fw_at" ] && [ "$__fw_at" != "-" ] || return 0
  cc_iso_to_epoch_into "$1" "$__fw_at"
}

# How long past a failover wait's resume time the watcher still reads the run
# as waiting: the gate's resume grace (`GATE_FAILOVER_RESUME_GRACE_SECONDS`,
# 900), the fleet tick's quiet window (`FLEET_FAILOVER_QUIET_SECONDS`, 600) and
# one dispatch tick (`FLEET_DISPATCH_START_INTERVAL`, 120). This is the delay
# while the host stays awake and ticks run on their interval: the interval is
# a floor, so a tick held by dispatch work or a sleeping host adds to it. The
# watcher takes a sleep off its own clock (`failover_waiting` in `watch.sh`);
# nothing here promises the next call by this time.
CC_FAILOVER_WATCH_SLACK_SECONDS=1620

cc_failover_waiting_now() {
  # cc_failover_waiting_now <ledger> [<now>] [<slack>] — succeeds while the
  # run's account-failover wait has not reached its resume time plus <slack>
  # seconds (0 when absent). The fleet tick reads it with no slack to know a
  # chain ended in a wait still ahead. The watcher reads it with
  # `CC_FAILOVER_WATCH_SLACK_SECONDS` to keep silence and post-terminal
  # non-response records out of a wait the gate chose: at the resume time
  # itself the relay or the tick has yet to call, and a silence record there
  # would leave a run-scope `blocked` row nothing clears on its own.
  local at now="${2:-}" slack="${3:-0}"
  cc_failover_wait_resume_into at "${1:-}"
  case "$at" in ''|*[!0-9]*) return 1 ;; esac
  case "$now" in ''|*[!0-9]*) now=$(date -u +%s) ;; esac
  case "$slack" in ''|*[!0-9]*) slack=0 ;; esac
  [ "$now" -lt $((at + slack)) ]
}

cc_relay_condition_consumed() {
  # cc_relay_condition_consumed <last launch line> <last launch epoch> <wake
  # epoch> <evidence line> — succeeds when the last `교대 기동` row stands below
  # the condition's evidence row (no such clause when the evidence is no row)
  # and was written at or after the wake time. Evidence still in a poller file
  # (`-`) is never consumed.
  #
  # THE PAIR THIS KEEPS. The relay waits only while a shift ended `대기` and
  # launches the next one when it wakes, so the last `교대 기동` belongs to the
  # shift that just waited. That shift's snapshot held every row above its
  # launch row, and a condition true at its launch stayed true for it, so it
  # acted on the condition, recorded that it could not, or chose to wait —
  # waking it again on the same evidence repeats the same turn. A row
  # transcribed below the launch row was not consumed and wakes once more.
  local sl="$1" se="$2" wake="$3" ev="$4"
  case "$sl" in ''|*[!0-9]*) return 1 ;; esac
  case "$ev" in
    -) return 1 ;;
    '') : ;;
    *[!0-9]*) return 1 ;;
    *) [ "$sl" -gt "$ev" ] || return 1 ;;
  esac
  [ -n "$wake" ] || return 0
  case "$se" in ''|*[!0-9]*) return 1 ;; esac
  [ "$se" -ge "$wake" ]
}

cc_relay_wake_keys() {
  # cc_relay_wake_keys <run-dir> <ledger> — one line per wake condition standing
  # now for the relay `relay.live` records: `<key>\t<epoch of its own clock>`,
  # the clock empty where the evidence carries none.
  #
  #   sr\t            a `stage-result` row after the reference row
  #   st:<key>\t      a stage or supervisor of the wait set is no longer live
  #   ci:<seg>\t<ep>  the CI wait of the segment's worktree tip ended: `통과` or
  #                   a settled failure (clock: `관측`), a held rerun round past
  #                   its recheck time (clock: the hold row's `관측 + recheck`),
  #                   round 0's `미등록` past the grace (clock: `관측 + grace`),
  #                   or the wait's deadline, the stall limit or the absolute
  #                   cap (clock: `cc_ci_wait_deadline`) —
  #                   `cc_ci_relay_condition`
  #   ce:<seg>\t<ep>  a live review stage's segment whose failure has settled
  #                   with no round of either kind — the early rerun predicate
  #                   (clock: that verdict's `관측`) — `cc_ci_early_condition`
  #   rl:<key>\t<ep>  a cut's reset plus the grace has passed (clock: that sum)
  #   lc:<key>\t<ep>  a `한도 해제` row stands below the cut row (clock: its
  #                   `기록 시각`)
  #   dl:이월\t<ep>   the `이월` hand-off's clock — the deadline plus one second —
  #                   has passed (clock: that time, the `defer=` line)
  #   fr:계정 이전\t<ep>  the resume time of the run's account-failover wait has
  #                   passed (clock: that time, the `resume=` line)
  #
  # ONE READER FOR THE RELAY AND THE WATCHER. The relay wakes when this prints
  # anything; the watcher asks how long each line has stood. A segment with no
  # verdict yet does not wake. The two reset keys carry their own clock, so the
  # watcher ages them by it and not by the pass that first saw them.
  #
  # A CI KEY STANDS ONCE PER CONDITION. A `ci:` or `ce:` condition is consumed
  # once the last `교대 기동` row stands below its evidence row and was written
  # at or after its wake time (`cc_relay_condition_consumed`): the shift that
  # launched on it has seen it, so the same evidence does not launch the same
  # shift again. Evidence still in a poller file is never consumed — the launch
  # drains it into the ledger above its own row, so the next shift sees it.
  local run_dir="$1" ledger="$2" k v tab now grace ep at sl se c
  [ -f "$run_dir/relay.live" ] || return 0
  tab=$(printf '\t')
  if cc_relay_result_after_ref "$ledger" "$run_dir"; then printf 'sr\t\n'; fi
  now=$(date -u +%s)
  grace=$(cc_reset_grace)
  for v in $(cc_relay_field "$run_dir" reset | tr ',' ' '); do
    [ "$v" != "-" ] || continue
    k=${v%:*}; ep=${v##*:}
    case "$ep" in ''|*[!0-9]*) continue ;; esac
    [ -n "$k" ] && [ "$k" != "$v" ] || continue
    if [ "$now" -ge $((ep + grace)) ]; then
      printf 'rl:%s\t%s\n' "$k" "$((ep + grace))"
    fi
    at=$(cc_relay_cut_cleared_at "$ledger" "$k")
    [ -z "$at" ] || printf 'lc:%s\t%s\n' "$k" "$at"
  done
  ep=$(cc_relay_field "$run_dir" defer)
  case "$ep" in
    ''|*[!0-9]*) : ;;
    *) [ "$now" -lt "$ep" ] || printf 'dl:이월\t%s\n' "$ep" ;;
  esac
  ep=$(cc_relay_field "$run_dir" resume)
  case "$ep" in
    ''|*[!0-9]*) : ;;
    *) [ "$now" -lt "$ep" ] || printf 'fr:계정 이전\t%s\n' "$ep" ;;
  esac
  for k in $(cc_relay_field "$run_dir" stages | tr ',' ' '); do
    [ "$k" != "-" ] || continue
    # An `apply:<seg>` or `cx:<clause id>#<round>` key is a detached supervised
    # run, judged where its records are; read as a stage it would wake the
    # relay on every poll while it runs.
    case "$k" in
      apply:*|cx:*)
        cc_supervisor_key_is_live "$run_dir" "$k" || printf 'st:%s\t\n' "$k"
        continue ;;
    esac
    if ! cc_stage_is_live "$run_dir" "$k" && ! cc_supervisor_is_live "$run_dir" "$k"; then
      printf 'st:%s\t\n' "$k"
    fi
  done
  c=$(cc_relay_last_shift_launch "$ledger")
  sl=${c%%"$tab"*}; se=""
  [ -z "$c" ] || se=${c#*"$tab"}
  for k in $(cc_relay_field "$run_dir" ci | tr ',' ' '); do
    [ "$k" != "-" ] || continue
    while IFS= read -r c; do
      [ -n "$c" ] || continue
      ep=${c%%"$tab"*}
      if cc_relay_condition_consumed "$sl" "$se" "$ep" "${c#*"$tab"}"; then continue; fi
      printf 'ci:%s\t%s\n' "$k" "$ep"
      break
    done <<EOF
$(cc_ci_relay_condition "$run_dir" "$ledger" "$k" "$now")
EOF
  done
  for k in $(cc_relay_field "$run_dir" stages | tr ',' ' '); do
    [ "$k" != "-" ] || continue
    c=$(cc_ci_early_condition "$run_dir" "$ledger" "$k")
    [ -n "$c" ] || continue
    ep=${c%%"$tab"*}
    if cc_relay_condition_consumed "$sl" "$se" "$ep" "${c#*"$tab"}"; then continue; fi
    printf 'ce:%s\t%s\n' "$k" "$ep"
  done
  return 0
}

cc_relay_seen_at() {
  # cc_relay_seen_at <run-dir> <relay-start> <key> — the epoch the watcher
  # first saw that wake key stand for that relay, from `watch.relay-seen`, or
  # empty. The watcher writes the file; nothing here does.
  [ -f "$1/watch.relay-seen" ] || return 0
  LC_ALL=C awk -F'\t' -v s="$2" -v k="$3" '$1 == s && $2 == k { print $3; exit }' \
    "$1/watch.relay-seen" 2>/dev/null || true
}

# THE TWO VALUES A RELAY IS JUDGED EFFECTIVE ON, declared once: `refreshed` has
# to be younger than CC_RELAY_SILENCE_SECONDS, and no wake condition may stand
# longer than CC_RELAY_AFTER_STAGE_SECONDS without a successor. `cc_run_state`
# and every reader of it read these, and the dashboard's port reads them from
# this file. The watcher keeps its own defaults with the same values
# (`SILENCE`, `AFTER_STAGE`), and `scripts/test-liveness-agreement.sh` fails
# when the two drift apart.
CC_RELAY_SILENCE_SECONDS=300
CC_RELAY_AFTER_STAGE_SECONDS=120

cc_relay_is_effective() {
  # cc_relay_is_effective <run-dir> <ledger> <silence> <after-stage> — succeeds
  # when a relay is live AND doing its job: pid and fingerprint, a `refreshed`
  # younger than <silence>, and no wake condition that has stood longer than
  # <after-stage> without a successor.
  #
  # THE WAKE CLOCK COMES FROM EVIDENCE THE RELAY DOES NOT WRITE. A relay that
  # stamped its own wake time would, hung, never stamp it, and this would never
  # turn false. A CI wake is timed by the verdict's `관측`; a stage wake by the
  # watcher pass that first saw it, kept per key in `watch.relay-seen` so the
  # clock survives `--once` and a restarted watcher. A key not yet seen cannot
  # be overdue.
  local run_dir="$1" ledger="$2" silence="$3" after="$4" now ref started k c
  cc_relay_is_live "$run_dir" || return 1
  now=$(date -u +%s)
  ref=$(cc_relay_field "$run_dir" refreshed)
  case "$ref" in ''|*[!0-9]*) return 1 ;; esac
  [ $((now - ref)) -lt "$silence" ] || return 1
  started=$(cc_relay_field "$run_dir" started)
  while IFS="$(printf '\t')" read -r k c; do
    [ -n "$k" ] || continue
    [ -n "$c" ] || c=$(cc_relay_seen_at "$run_dir" "$started" "$k")
    case "$c" in ''|*[!0-9]*) continue ;; esac
    [ $((now - c)) -le "$after" ] || return 1
  done <<EOF
$(cc_relay_wake_keys "$run_dir" "$ledger")
EOF
  return 0
}

cc_iso_to_epoch() {
  # `YYYY-MM-DDTHH:MM:SSZ` → epoch seconds, or empty when it does not parse.
  #
  # NEITHER `date -d` NOR `date -j -f` MAY BE USED. The first is GNU, the second
  # BSD, and the portability lint denies both — the same wall the gate's deadline
  # check hit, which it got around by comparing digit strings because it only
  # needed an ordering. This caller needs a DIFFERENCE against a threshold in
  # seconds, and no digit-string compare yields one, so the conversion is done in
  # the shell.
  #
  # The arithmetic is the standard civil-to-days one. Every intermediate stays
  # non-negative for years at or after 1970, which is what lets `$(( ))`'s
  # truncating division stand in for floor. `10#` on every field because `08` and
  # `09` are invalid octal and would abort the expansion.
  #
  # A SELF-CONTAINED BODY, because a test lifts this function on its own source
  # text. `cc_iso_to_epoch_into` below is the same conversion set into a
  # variable with no fork, and `scripts/test-liveness-agreement.sh` holds the two
  # to one answer.
  local s="$1" digits y m d hh mm ss era yoe doy doe days
  digits=$(printf '%s' "$s" | tr -cd '0-9')
  [ ${#digits} -ge 14 ] || return 0
  y=$((10#$(printf '%s' "$digits" | cut -c1-4)))
  m=$((10#$(printf '%s' "$digits" | cut -c5-6)))
  d=$((10#$(printf '%s' "$digits" | cut -c7-8)))
  hh=$((10#$(printf '%s' "$digits" | cut -c9-10)))
  mm=$((10#$(printf '%s' "$digits" | cut -c11-12)))
  ss=$((10#$(printf '%s' "$digits" | cut -c13-14)))
  [ "$y" -ge 1970 ] || return 0
  [ "$m" -ge 1 ] && [ "$m" -le 12 ] || return 0
  [ "$d" -ge 1 ] && [ "$d" -le 31 ] || return 0
  # March-based year: January and February belong to the preceding one, which is
  # what removes the leap day from the middle of the count.
  if [ "$m" -le 2 ]; then y=$((y - 1)); fi
  era=$((y / 400))
  yoe=$((y - era * 400))
  if [ "$m" -gt 2 ]; then
    doy=$(( (153 * (m - 3) + 2) / 5 + d - 1 ))
  else
    doy=$(( (153 * (m + 9) + 2) / 5 + d - 1 ))
  fi
  doe=$(( yoe * 365 + yoe / 4 - yoe / 100 + doy ))
  days=$(( era * 146097 + doe - 719468 ))
  printf '%s' $(( days * 86400 + hh * 3600 + mm * 60 + ss ))
}

cc_iso_to_epoch_into() {
  # cc_iso_to_epoch_into <var> <iso> — `cc_iso_to_epoch`, set into <var> rather
  # than printed, and with the digits taken out by expansions instead of `tr` and
  # `cut`, so a cycle that converts a stamp forks for none of it. <var> is set
  # empty when <iso> does not parse. The digit class is spelled out rather than
  # written as a range, so no locale's collation can widen it.
  local __s="${2:-}" __dg __y __m __d __hh __mm __ss __era __yoe __doy __doe __days
  printf -v "$1" '%s' ""
  __dg=${__s//[!0123456789]/}
  [ ${#__dg} -ge 14 ] || return 0
  __y=$((10#${__dg:0:4}))
  __m=$((10#${__dg:4:2}))
  __d=$((10#${__dg:6:2}))
  __hh=$((10#${__dg:8:2}))
  __mm=$((10#${__dg:10:2}))
  __ss=$((10#${__dg:12:2}))
  [ "$__y" -ge 1970 ] || return 0
  [ "$__m" -ge 1 ] && [ "$__m" -le 12 ] || return 0
  [ "$__d" -ge 1 ] && [ "$__d" -le 31 ] || return 0
  # March-based year: January and February belong to the preceding one, which is
  # what removes the leap day from the middle of the count.
  if [ "$__m" -le 2 ]; then __y=$((__y - 1)); fi
  __era=$((__y / 400))
  __yoe=$((__y - __era * 400))
  if [ "$__m" -gt 2 ]; then
    __doy=$(( (153 * (__m - 3) + 2) / 5 + __d - 1 ))
  else
    __doy=$(( (153 * (__m + 9) + 2) / 5 + __d - 1 ))
  fi
  __doe=$(( __yoe * 365 + __yoe / 4 - __yoe / 100 + __doy ))
  __days=$(( __era * 146097 + __doe - 719468 ))
  printf -v "$1" '%s' $(( __days * 86400 + __hh * 3600 + __mm * 60 + __ss ))
}

cc_epoch_to_iso() {
  # Epoch seconds → `YYYY-MM-DDTHH:MM:SSZ`, or empty when it is not a
  # non-negative integer. The inverse of `cc_iso_to_epoch`, in the shell for the
  # same reason: `date -r` is BSD, `date -d @` is GNU, and the portability lint
  # denies both.
  local __cc_iso
  cc_epoch_to_iso_into __cc_iso "${1:-}"
  printf '%s' "$__cc_iso"
}

cc_epoch_to_iso_into() {
  # cc_epoch_to_iso_into <var> <epoch> — `cc_epoch_to_iso`, set into <var>
  # rather than printed, so a loop that stamps every cycle forks for none of
  # them. <var> is set empty when <epoch> is not a non-negative integer.
  local __e="${2:-}" __days __secs __z __era __doe __yoe __y __doy __mp __d __m
  case "$__e" in ''|*[!0-9]*) printf -v "$1" '%s' ""; return 0 ;; esac
  __e=$((10#$__e))
  __days=$((__e / 86400)); __secs=$((__e % 86400))
  __z=$((__days + 719468))
  __era=$((__z / 146097))
  __doe=$((__z - __era * 146097))
  __yoe=$(( (__doe - __doe / 1460 + __doe / 36524 - __doe / 146096) / 365 ))
  __y=$((__yoe + __era * 400))
  __doy=$((__doe - (365 * __yoe + __yoe / 4 - __yoe / 100)))
  __mp=$(( (5 * __doy + 2) / 153 ))
  __d=$((__doy - (153 * __mp + 2) / 5 + 1))
  if [ "$__mp" -lt 10 ]; then __m=$((__mp + 3)); else __m=$((__mp - 9)); fi
  if [ "$__m" -le 2 ]; then __y=$((__y + 1)); fi
  printf -v "$1" '%04d-%02d-%02dT%02d:%02d:%02dZ' "$__y" "$__m" "$__d" \
    $((__secs / 3600)) $((__secs % 3600 / 60)) $((__secs % 60))
}

cc_clock_start() {
  # cc_clock_start — anchors the memory clock: one `date` now, and the shell's
  # own `SECONDS` from here on. `SECONDS` counts wall-clock seconds, so a host
  # sleep or a clock step moves it the same way it moves `date`. The anchor
  # records the value `SECONDS` has now rather than resetting it, so a caller
  # that times itself with `SECONDS` keeps its count. A loop that reads the
  # time every cycle calls this once and `cc_clock_now_into` after, and forks
  # for no reading.
  CC_CLOCK_EPOCH0=$(date -u +%s)
  CC_CLOCK_SECONDS0=$SECONDS
}

cc_clock_now_into() {
  # cc_clock_now_into <var> — the current epoch from the memory clock, which
  # `cc_clock_start` must have anchored first.
  printf -v "$1" '%s' $((CC_CLOCK_EPOCH0 + SECONDS - CC_CLOCK_SECONDS0))
}

cc__file_bytes() {
  # cc__file_bytes <var> <path> — sets <var> to what `$(cat <path>)` prints: the
  # file's bytes less their trailing newlines, or empty when the file cannot be
  # read. A builtin read, so a probe that walks every record of a run forks
  # nothing per file.
  local __cc_fb=""
  { IFS= read -r -d '' __cc_fb < "$2"; } 2>/dev/null || :
  while :; do
    case "$__cc_fb" in *$'\n') __cc_fb=${__cc_fb%$'\n'} ;; *) break ;; esac
  done
  printf -v "$1" '%s' "$__cc_fb"
}

cc_pid_exists() {
  # cc_pid_exists <pid> — succeeds when some process holds that pid, and says
  # nothing about WHICH process that is.
  #
  # A BARE EXISTENCE TEST, and the name says so, because every other predicate
  # here answers "is it still the process that was started" and this one cannot:
  # its caller is the gate's `checks` drain lock, whose owner line records a pid
  # and a time and no start fingerprint. It lives here rather than inline because
  # a `kill -0` written in the gate is a liveness judgement of the gate's own,
  # which is the divergence this file exists to prevent. Pid reuse is bounded by
  # that caller instead: it also takes a lock over on age, so a recycled pid
  # keeps a dead owner's lock for at most the sixty seconds that arm allows.
  [ -n "${1:-}" ] || return 1
  kill -0 "$1" 2>/dev/null
}

cc_holder_is_live() {
  # cc_holder_is_live <pid> <fingerprint> — succeeds when that pid is still the
  # process whose start fingerprint was recorded beside it. The holder records
  # of a dispatch lock and a waiting marker are judged here, so the gate keeps
  # no liveness test of its own.
  local pid="${1:-}" fp="${2:-}"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  [ -n "$fp" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  [ "$(cc_proc_fingerprint "$pid")" = "$fp" ]
}

cc_proc_fingerprint() {
  # cc_proc_fingerprint <pid> — the pid's start time, whitespace-normalised.
  # The pair (pid, start time) is the identity; the pid alone is not.
  #
  # `LC_ALL` rather than `LC_TIME`, because this string is compared across
  # process boundaries and the two sides do not share an environment. `ps -o
  # lstart=` is a localised date — under a Korean locale it reads `2026년 9월 4일
  # 금요일 00시 35분 25초` where the C locale reads `Fri Sep 4 00:35:25 2026` —
  # and `LC_TIME` is overridden by an inherited `LC_ALL`, so a writer that had
  # cleared `LC_ALL` and a reader that had not produced different strings for one
  # live process. The reader then called it dead. `LC_ALL` as a command prefix
  # outranks every other locale variable and does not leak past this line.
  #
  # A DEAD PID IS AN ANSWER, NOT A FAILURE, and this always succeeds to say so to
  # the caller's shell. `ps` exits 1 when the pid is gone, and under the
  # `set -euo pipefail` this file is sourced into, a status raised here ends the
  # caller on the spot. The callers are supervisors and liveness probes, and
  # asking about a process that has already been reaped is their ordinary case —
  # measured: a stage that exited before its supervisor reached this line took
  # the supervisor down with it, leaving no terminal row, no cleanup and a
  # record nothing could settle. The empty string this returns for a dead pid is
  # what every caller already treats as "no fingerprint".
  local __cc_fp
  cc__proc_fingerprint_into __cc_fp "$1"
  if [ -n "$__cc_fp" ]; then printf '%s\n' "$__cc_fp"; fi
}

cc__proc_fingerprint_into() {
  # cc__proc_fingerprint_into <var> <pid> — `cc_proc_fingerprint`, set into
  # <var>: the `ps` line with each run of blanks made one space and the ends
  # trimmed, by word splitting rather than a `sed`, so a probe pays for `ps`
  # alone. <var> is empty for a dead pid, and this always succeeds. With the
  # process-table memo on (`cc_proc_memo_enable`), a pid the table holds is
  # answered from it, and only a pid it lacks costs its own `ps`. Inside a
  # fingerprint window (`cc_proc_window_begin`), a pid already asked about is
  # answered from that window.
  local __cc_ps="" __cc_hit=0 __cc_win=0 IFS=$' \t\n'
  local -a __cc_w=()
  if [ "${CC__PS_MEMO:-0}" = 1 ] && [ "${CC__PS_LOADED:-0}" != 1 ]; then
    cc__proc_memo_load
  fi
  # Only a pid the table could hold under that exact spelling is looked up: a
  # leading zero would read as octal in the subscript, and a run of ten or more
  # digits could overflow it onto another pid. Either goes to its own `ps`.
  case "${CC__PS_MEMO:-0}:${2:-}" in
    1:*[!0123456789]*|1:|1:0*|1:??????????*) ;;
    1:*)
      if [ -n "${CC__PS_LS[$2]+x}" ]; then
        __cc_ps=${CC__PS_LS[$2]}
        __cc_hit=1
      fi ;;
  esac
  # The window is asked only for a plain pid, which is a safe array subscript.
  if [ "$__cc_hit" = 0 ] && [ "${CC__FP_WIN:-0}" = 1 ]; then
    case "${2:-}" in
      ''|0*|*[!0123456789]*|??????????*) ;;
      *)
        __cc_win=1
        if [ -n "${CC__FP_LS[$2]+x}" ]; then __cc_ps=${CC__FP_LS[$2]}; __cc_hit=1; fi ;;
    esac
  fi
  if [ "$__cc_hit" = 0 ]; then
    __cc_ps=$(LC_ALL=C ps -o lstart= -p "$2" 2>/dev/null) || __cc_ps=""
    if [ "$__cc_win" = 1 ] && [ -n "$__cc_ps" ]; then CC__FP_LS[$2]=$__cc_ps; fi
  fi
  read -r -a __cc_w <<< "$__cc_ps" || :
  if [ "${#__cc_w[@]}" -gt 0 ]; then
    printf -v "$1" '%s' "${__cc_w[*]}"
  else
    printf -v "$1" '%s' ""
  fi
}

# THE PROCESS-TABLE MEMO. A one-shot reader that judges every run of a session
# index — the status line, and the pane through it — asked `ps` once per live
# pid, so its cost grew with the number of live runs. With the memo on, the
# first fingerprint question reads the whole table with one `ps -A`, and every
# later question is answered from it, so the cost is one `ps` however many runs
# there are. A pid the table lacks (started after the read, or a malformed
# argument) still gets its own `ps`, so an answer is never weaker than before.
#
# OFF UNLESS A CALLER TURNS IT ON, and it never turns off: the table is a
# snapshot, and a long-lived reader (the watcher, the gate, a supervisor) must
# ask the kernel each time. Only a process that lives for one render may call
# `cc_proc_memo_enable`. `kill -0`, which every liveness test asks first, still
# reads the kernel, so a process that exited after the snapshot is still dead.
#
# THE TABLE IS AN INDEXED ARRAY WITH THE PID AS ITS SUBSCRIPT, not one string
# searched by pattern. Under bash 3.2 a `${tab#*<key>}` lookup tries every
# prefix length against the pattern and a string built by appending copies it
# whole each line, so both grew faster than the table: on a host with about
# 2,000 processes the load took about a second and one lookup of a recent pid
# up to two, against about 8ms for the `ps -p` the memo replaces. A subscript
# lookup and an element assignment do not scan the other entries' bytes. The
# array is inherited by a `$( )` subshell, so once this shell has loaded it a
# question asked inside one costs no second load.
CC__PS_MEMO=${CC__PS_MEMO:-0}
CC__PS_LOADED=0
CC__PS_LS=()

cc_proc_memo_enable() {
  # cc_proc_memo_enable — turns the process-table memo on for this process.
  CC__PS_MEMO=1
}

# THE FINGERPRINT WINDOW is the memo a long-lived reader may use. Between
# `cc_proc_window_begin` and `cc_proc_window_end` a pid costs one `ps`, however
# many judgements ask about it, and the end forgets every answer, so nothing is
# carried from one cycle to the next. The caller keeps it to one run of reads
# with no wait inside. `kill -0` still reads the kernel each time, and a pid
# that had no process is not remembered.
CC__FP_WIN=0
CC__FP_LS=()

cc_proc_window_begin() {
  # cc_proc_window_begin — opens an empty window; one already open is emptied.
  CC__FP_WIN=1
  CC__FP_LS=()
}

cc_proc_window_end() {
  # cc_proc_window_end — closes the window and forgets its answers.
  CC__FP_WIN=0
  CC__FP_LS=()
}

cc__proc_memo_load() {
  # cc__proc_memo_load — reads the process table once into CC__PS_LS, the
  # `lstart` text of each pid at the pid's subscript, and marks it loaded. A
  # `ps` that fails turns the memo off, and each question then asks `ps` for
  # its own pid.
  local __pm_out __pm_l __pm_pid __pm_noglob=0 IFS=$'\n'
  CC__PS_LS=()
  CC__PS_LOADED=1
  if ! __pm_out=$(LC_ALL=C ps -A -o pid=,lstart= 2>/dev/null); then
    CC__PS_MEMO=0; return 0
  fi
  case $- in *f*) __pm_noglob=1 ;; esac
  set -f
  for __pm_l in $__pm_out; do
    __pm_l=${__pm_l#"${__pm_l%%[![:space:]]*}"}
    __pm_pid=${__pm_l%%[[:space:]]*}
    case "$__pm_pid" in ''|0*|*[!0123456789]*|??????????*) continue ;; esac
    CC__PS_LS[$__pm_pid]=${__pm_l#"$__pm_pid"}
  done
  [ "$__pm_noglob" = 1 ] || set +f
}

cc_proc_pgid() {
  # cc_proc_pgid <pid> — the pid's process group id, or empty.
  # THIS IS A FALLBACK, NOT AN IDENTITY. The driver now records a start-time
  # fingerprint beside the pid as well, so the only records that reach here are
  # the ones written before it did. What the compare still filters out is a
  # stale record with no live group leader behind it; what it cannot filter out
  # is pid reuse, because the driver spawns under job control and the child then
  # leads its own group — the recorded value IS the pid, so anything that holds
  # that pid next matches as long as it leads a group of its own.
  ps -o pgid= -p "$1" 2>/dev/null | tr -d '[:space:]'
}

# ---------------------------------------------------------------------------
# The wake chain — when the machine last woke, and the host seam it rests on.
#
# IT MOVED HERE WHOLE, from the driver. A waiting stage's freshness is measured
# from the later of its own refresh and the machine's wake, and the readers of
# that freshness — the watcher, the status line, the snapshot — source this file
# and not the driver. Moving one function would have cut the chain: the wake
# reading needs its source, the source needs the platform test, the platform
# test needs the host. The driver sources this file, so its callers are the same.
#
# THE HOST IS READ, NEVER ASSIGNED, HERE. The driver assigns `ORCH_HOST_OS` once
# at its top level and other places read that variable directly, and the test
# harness assigns it too. This file is sourced on every status-line render, so a
# top-level assignment would start `uname` per render, and an assignment inside
# the function is lost whenever the function runs in a substitution. A shell
# that sourced only this file reads the injection seam, then `uname`.
# ---------------------------------------------------------------------------
platform_supported() { [ "${ORCH_HOST_OS:-${CC_CMDS_ORCH_HOST_OS:-$(uname -s)}}" = "Darwin" ]; }

# Source selection is seam-driven, so it is exercised under injection on any
# runner. Whether the selected binary EXISTS is a separate question, and it is
# one only the darwin leg can answer.
#
# A KEY THE TEST HOOK NAMES IS SELECTED ON ANY HOST. The hook below answers it
# without the kernel, so the host does not decide whether it is read; tying it
# to the host test left it unread wherever the caller's `ORCH_HOST_OS` does not
# reach the reading — a gate entered in-process restores the host it was
# sourced on, over the value the call set.
sysctl_source() {
  case ",${CC_SYSCTL_TEST_VALUES:-}," in *",$1="*) printf '%s' "$1"; return 0 ;; esac
  platform_supported && printf '%s' "$1" || printf ''
}
boot_source() { sysctl_source kern.boottime; }
wake_source() { sysctl_source kern.waketime; }
sleep_source() { sysctl_source kern.sleeptime; }

# Sleep discriminator. Closing the lid leaves a stage alive with a stalled
# transcript, which the resume table would otherwise read as the limit-exhaustion
# shape and act on — killing and re-running on false evidence. Wall-clock moves
# across a sleep; the wake timestamp records that it happened.
sysctl_sec() {
  # No key selected (non-darwin) means no reading, not a reading of zero. The
  # pipeline is guarded so a missing key cannot abort a caller running under
  # `set -e`.
  #
  # THE TEST HOOK OVERRIDES ALL THREE KERNEL VALUES AT ONE SEAM.
  # `CC_SYSCTL_TEST_VALUES` holds `<key>=<epoch>` pairs joined by `,` —
  # `kern.boottime=…,kern.sleeptime=…,kern.waketime=…` — and a key it names is
  # answered from there instead of the kernel, so the boot marker of a
  # boot-time re-entry and the measured fields of a re-attachment pass through
  # the same reading the tests set. A key it does not name is still read live.
  [ -n "$1" ] || return 0
  local t
  case ",${CC_SYSCTL_TEST_VALUES:-}," in
    *",$1="*)
      t=",${CC_SYSCTL_TEST_VALUES},"; t=${t#*",$1="}; t=${t%%,*}
      case "$t" in ''|*[!0-9]*) return 0 ;; esac
      printf '%s\n' "$t"; return 0 ;;
  esac
  { sysctl -n "$1" 2>/dev/null || true; } \
    | awk -F'[ ,]+' '{for(i=1;i<=NF;i++) if($i=="sec"){print $(i+2); exit}}'
}
boot_epoch() { sysctl_sec "$(boot_source)"; }
wake_epoch() { sysctl_sec "$(wake_source)"; }
sleep_epoch() { sysctl_sec "$(sleep_source)"; }

machine_slept_since() {
  local since="$1" w
  w=$(wake_epoch)
  [ -n "$w" ] || return 1
  [ "$w" = "0" ] && return 1
  [ "$w" -gt "$since" ]
}

# ---------------------------------------------------------------------------
# The effective stall threshold, for a stage that waits for an account.
#
# A WAITER PACES ITS HEARTBEAT ON THE WATCHER'S THRESHOLD, so it has to read the
# value the watcher is actually using. The watcher keeps `watch.stall` on every
# cycle and does not rewrite it when its contents are unchanged — line 1 the
# threshold in seconds, line 2 its own pid, line 3 that pid's fingerprint — and
# the value counts only while that writer is still the same
# live process: a dead watcher's test value must not pull every wait down to it.
#
# WITHOUT A LIVE WRITER, THE SHIPPED DEFAULT IS READ FROM THE WATCHER ITSELF —
# its one default declaration, matched with the same expression the threshold-pin
# lint uses, in the watcher beside this file (the run's pinned copy when the gate
# sourced it). There is no second literal to drift. When that declaration is not
# exactly one, nothing is printed and the status is 1: the caller does not wait.
# ---------------------------------------------------------------------------
cc_effective_stall_into() {
  # cc_effective_stall_into <out-var> <run-dir> — `cc_effective_stall`, assigned
  # instead of printed, with the same status. Only the watcher's default
  # declaration is scanned with `grep`; its lines are counted here, and a
  # present `watch.stall` falls to the printing form.
  local __ces_f="${2:-}/watch.stall" __ces_decl __ces_v
  if [ -n "${2:-}" ] && [ -f "$__ces_f" ]; then
    __ces_v=$(cc_effective_stall "$2") || return 1
    printf -v "$1" '%s' "$__ces_v"
    return 0
  fi
  __ces_decl=$(LC_ALL=C grep -oE '(^|[;[:space:]])STALL=[0-9]+' "$CC_LIVENESS_DIR/watch.sh" 2>/dev/null || true)
  [ -n "$__ces_decl" ] || return 1
  case "$__ces_decl" in *$'\n'*) return 1 ;; esac
  __ces_v=${__ces_decl##*=}
  [ "$((10#$__ces_v))" -gt 0 ] || return 1
  printf -v "$1" '%s' "$((10#$__ces_v))"
}

cc_effective_stall() {
  # cc_effective_stall <run-dir> — the threshold in seconds, or rc 1.
  local f="${1:-}/watch.stall" v pid rec now decl n
  if [ -n "${1:-}" ] && [ -f "$f" ]; then
    v=$( { sed -n '1p' "$f" 2>/dev/null || true; } | tr -d '[:space:]')
    pid=$( { sed -n '2p' "$f" 2>/dev/null || true; } | tr -d '[:space:]')
    rec=$(sed -n '3p' "$f" 2>/dev/null || true)
    case "$v:$pid" in
      *[!0-9:]*|:*|*:) ;;
      *)
        if [ "$((10#$v))" -gt 0 ] && [ -n "$rec" ] && kill -0 "$pid" 2>/dev/null; then
          now=$(cc_proc_fingerprint "$pid")
          if [ "$rec" = "$now" ]; then printf '%s' "$((10#$v))"; return 0; fi
        fi
        ;;
    esac
  fi
  decl=$(LC_ALL=C grep -oE '(^|[;[:space:]])STALL=[0-9]+' "$CC_LIVENESS_DIR/watch.sh" 2>/dev/null || true)
  [ -n "$decl" ] || return 1
  n=$(printf '%s\n' "$decl" | grep -c '' || true)
  [ "$n" = "1" ] || return 1
  v=${decl##*=}
  [ "$((10#$v))" -gt 0 ] || return 1
  printf '%s' "$((10#$v))"
}

cc_wait_chunk() {
  # cc_wait_chunk <stall> — half the threshold, never below one second. A row
  # every half threshold leaves the other half for the router call that comes
  # between two rows; the floor keeps a test-sized threshold from a busy loop.
  local s
  cc_wait_chunk_into s "${1:-0}"
  printf '%s' "$s"
}

cc_wait_chunk_into() {
  # cc_wait_chunk_into <out-var> <stall> — `cc_wait_chunk`, assigned instead of
  # printed.
  local __cwc_s="$((10#${2:-0}))"
  __cwc_s=$((__cwc_s / 2))
  [ "$__cwc_s" -ge 1 ] || __cwc_s=1
  printf -v "$1" '%s' "$__cwc_s"
}

# ---------------------------------------------------------------------------
# Stages that wait for an account before they spawn.
#
# A WAITING STAGE HAS NO PROCESS OF ITS OWN YET, so none of the predicates above
# can see it: no `<key>.pid`, so it is neither live nor an orphan. What it has is
# a marker, `<key>.waiting`, written by whoever waits — the gate's supervisor or
# the driver — as `key=value` lines: 보유자 (the waiting process), 지문 (its
# fingerprint), 기록자 (게이트 or 드라이버), 계보, 그룹, 까지 (epoch or `-`),
# 갱신 (epoch of the last heartbeat), 종류, 논스, 시도, 재파견, 예비 (the reset
# passes the wait has seen, a one-line JSON array the router reads back).
#
# MEMBERSHIP IS THE HOLDER'S LIFE, NOT A CLOCK. A key is waiting when the holder
# is still the process that wrote the marker, the key has no live stage, and the
# attempt has no terminal row — no `stage-result` and no `blocked` row naming its
# lineage. A refresh time is a wall clock, and a machine that slept two hours
# would otherwise drop a healthy waiter and let the key be dispatched again.
#
# FRESHNESS IS SEPARATE AND ONLY QUIETS ALARMS. A member is fresh while the later
# of its refresh and the machine's wake is younger than the effective stall
# threshold. A waiter whose refresh stopped while its holder lives is still a
# member — it is not dispatched again — but it no longer quiets the watcher;
# killing the holder is the recovery, and settlement then closes the attempt.
#
# None of these counts toward `cc_live_stages`: a waiting stage holds no
# account yet, and that census means running stages.
# ---------------------------------------------------------------------------
cc_waiting_field() {
  # cc_waiting_field <marker> <key> — the value of that key, or empty.
  { sed -n "s/^$2=//p" "$1" 2>/dev/null || true; } | tail -1
}

cc_waiting_field_into() {
  # cc_waiting_field_into <out-var> <marker> <key> — `cc_waiting_field`,
  # assigned instead of printed: the value of the last `<key>=` line, empty when
  # there is none or the marker cannot be read. A builtin read of the marker.
  local __cwf_l __cwf_v='' __cwf_k="$3="
  if [ -r "$2" ] && [ -f "$2" ]; then
    while IFS= read -r __cwf_l || [ -n "$__cwf_l" ]; do
      case "$__cwf_l" in "$__cwf_k"*) __cwf_v="${__cwf_l#"$__cwf_k"}" ;; esac
    done 2>/dev/null < "$2" || :
  fi
  printf -v "$1" '%s' "$__cwf_v"
}

cc_rows_naming_lineage() {
  # cc_rows_naming_lineage <lineage> — the stdin rows that carry `계보=<lineage>`
  # as a whole value. `B:S1#1` must not match inside `B:S1#10`, so the character
  # after the value has to end it.
  awk -v pat="계보=$1" '{
    s = $0
    while ((i = index(s, pat)) > 0) {
      c = substr(s, i + length(pat), 1)
      if (c !~ /[0-9A-Za-z_.#:-]/) { print; next }
      s = substr(s, i + length(pat))
    }
  }'
}

cc_waiting_is_member() {
  # cc_waiting_is_member <run-dir> <ledger> <key> — succeeds when that key is a
  # waiting stage.
  local run_dir="$1" ledger="$2" key="$3" f pid fp now att lin
  [ -n "$run_dir" ] && [ -n "$key" ] || return 1
  f="$run_dir/$key.waiting"
  [ -f "$f" ] || return 1
  pid=$(cc_waiting_field "$f" '보유자' | tr -d '[:space:]')
  fp=$(cc_waiting_field "$f" '지문')
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  [ -n "$fp" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  now=$(cc_proc_fingerprint "$pid")
  [ "$fp" = "$now" ] || return 1
  if cc_stage_is_live "$run_dir" "$key"; then return 1; fi
  [ -n "$ledger" ] && [ -f "$ledger" ] || return 0
  att=$(cc_waiting_field "$f" '시도' | tr -d '[:space:]')
  lin=$(cc_waiting_field "$f" '계보')
  if [ -n "$att" ] \
     && [ -n "$( { grep -E '^- `stage-result`' "$ledger" 2>/dev/null || true; } \
                 | { grep -F -e "세그먼트=$key " -e "스테이지=$key " || true; } \
                 | { grep -F "실행 버전=$att " || true; } )" ]; then
    return 1
  fi
  if [ -n "$lin" ] \
     && [ -n "$( { grep -E '^- `blocked`' "$ledger" 2>/dev/null || true; } | cc_rows_naming_lineage "$lin")" ]; then
    return 1
  fi
  return 0
}

cc_waiting_age_base() {
  # cc_waiting_age_base <refreshed> <wake> — the epoch freshness is measured
  # from: the later of the two, the refresh alone when the wake is empty or 0.
  local r="${1:-0}" w="${2:-}"
  case "$r" in ''|*[!0-9]*) r=0 ;; esac
  case "$w" in ''|*[!0-9]*) w=0 ;; esac
  if [ "$w" -gt "$r" ]; then printf '%s' "$w"; else printf '%s' "$r"; fi
}

cc_waiting_records() {
  # cc_waiting_records <run-dir> <ledger> [stall] [now] — one line per waiting
  # stage:
  # `<key>\t<lineage>\t<group>\t<until>\t<refreshed>\t<holder>\t<writer>\t<fresh>`,
  # `<fresh>` being `true` or `false`. The stall threshold defaults to the
  # effective one; with none, no member is fresh. Freshness is measured at <now>
  # when it is given, else at one `date` read at the first member. The wake time
  # and the effective stall are read at the first member either way.
  local run_dir="$1" ledger="$2" stall="${3:-}" at="${4:-}" primed="" f key wake now base fresh upd
  [ -n "$run_dir" ] || return 0
  for f in "$run_dir"/*.waiting; do
    [ -f "$f" ] || continue
    key=${f##*/}; key=${key%.waiting}
    cc_waiting_is_member "$run_dir" "$ledger" "$key" || continue
    if [ -z "$primed" ]; then
      primed=1
      if [ -n "$at" ]; then now=$at; else now=$(date -u +%s); fi
      wake=$(wake_epoch)
      [ -n "$stall" ] || stall=$(cc_effective_stall "$run_dir" || true)
    fi
    upd=$(cc_waiting_field "$f" '갱신' | tr -d '[:space:]')
    base=$(cc_waiting_age_base "$upd" "$wake")
    fresh=false
    if [ -n "$stall" ] && [ "$base" -gt 0 ] && [ $((now - base)) -lt "$stall" ]; then fresh=true; fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$key" "$(cc_waiting_field "$f" '계보')" \
      "$(cc_waiting_field "$f" '그룹')" "$(cc_waiting_field "$f" '까지')" "$upd" \
      "$(cc_waiting_field "$f" '보유자' | tr -d '[:space:]')" "$(cc_waiting_field "$f" '기록자')" "$fresh"
  done
  return 0
}

cc_waiting_fresh_count() {
  # cc_waiting_fresh_count <run-dir> <ledger> [stall] [now] — how many waiting
  # stages are fresh (at <now> when it is given). The readers that count a live
  # stage count these beside it.
  # A run with no marker counts none without starting the pipeline.
  local n f any=""
  if [ -n "${1:-}" ]; then
    for f in "$1"/*.waiting; do
      if [ -f "$f" ]; then any=1; break; fi
    done
  fi
  [ -n "$any" ] || { printf '0'; return 0; }
  n=$(cc_waiting_records "$@" | awk -F'\t' '$8 == "true"' | grep -c . || true)
  printf '%s' "${n:-0}"
}

cc_waiting_fresh_count_into() {
  # cc_waiting_fresh_count_into <var> <run-dir> <ledger> [stall] [now] —
  # `cc_waiting_fresh_count`, set into <var>. A run with no marker counts
  # none without a fork.
  local __wf_var="$1" __wf_f __wf_n=""
  shift
  if [ -n "${1:-}" ]; then
    for __wf_f in "$1"/*.waiting; do
      if [ -f "$__wf_f" ]; then __wf_n=$(cc_waiting_fresh_count "$@"); break; fi
    done
  fi
  printf -v "$__wf_var" '%s' "${__wf_n:-0}"
}

# ---------------------------------------------------------------------------
# The approval and segment tables — one `awk` pass in place of a pipeline per id.
#
# The four readers below (`cc_open_approvals`, `cc_open_approval_rows`,
# `cc_nonterminal_segments`, `cc_segment_states`) and `cc_segment_count` asked
# the ledger once per id, through `grep`, `tr`, `sed` and `tail`, and a watcher
# pass paid that for every approval and segment the run ever opened. A table
# prints, in one pass, one line per distinct id in first-seen order, its fields
# split by the unit separator (`\037`; a tab would collapse an empty field
# under a whitespace `IFS`):
#
#   approvals   `<id>\037<상태>\037<절단점>`
#   segments    `<id>\037<상태>`
#
# Each field is what the per-id pipeline it replaces reads: the id collection,
# the row it looks up (the last row holding `| 승인 id=<id> |`, or `id=<id> `
# for a segment) and the last `상태=`/`절단점=` field of that row with its
# trailing blanks cut.
#
# SAME BYTES OR NO TABLE. The pipeline ran in the caller's locale and split its
# ids with the shell's `IFS` and glob expansion; the table runs in the C locale.
# Where the two could read a row differently the table prints the single line
# `F`, and the reader runs the per-id pipeline, which stays beside it verbatim:
# an id outside `[A-Za-z0-9_.:#@%+,=/-]` (a blank, a glob character, a
# non-ASCII byte), a field value holding anything but printable ASCII and Hangul
# syllables (a tab, `\037`, or a Unicode blank a UTF-8 `sed` would trim), a row
# that is not valid UTF-8, or an `IFS` other than the default.
# `scripts/test-liveness-agreement.sh` compares each reader with the pipeline
# on ledgers built to land on each of these edges.
# ---------------------------------------------------------------------------
cc__table_awk_lib='
  function rtrim(s) { sub(/[[:space:]]+$/, "", s); return s }
  function bad_utf8(s,   c) {
    c = s
    gsub(/[\302-\337][\200-\277]|[\340-\357][\200-\277][\200-\277]|[\360-\364][\200-\277][\200-\277][\200-\277]/, "", c)
    return c ~ /[\200-\377]/
  }
  function plain(s,   c) {
    c = s
    gsub(/[\352-\354][\200-\277][\200-\277]|\355[\200-\237][\200-\277]/, "", c)
    return c !~ /[^ -~]/
  }
  function safe_id(s) { return s ~ /^[A-Za-z0-9_.:#@%+,=\/-]+$/ }
  function last_field(row, key,   n, i, f, v, a) {
    v = ""
    n = split(row, a, "|")
    for (i = 1; i <= n; i++) {
      f = a[i]; sub(/^ */, "", f)
      if (index(f, key) == 1) v = substr(f, length(key) + 1)
    }
    return rtrim(v)
  }
'

# ---------------------------------------------------------------------------
# THE LAUNCH EVIDENCE ROW — ONE DEFINITION FOR THREE READERS.
#
# Whether a halt record was handled without an answer (`cc__halt_answer_state`
# reading `자동처리`), whether a cone block was passed by a new attempt of its
# subject (`cc_cone_blocked`) and whether a stall block raised from a watcher's
# observation was contradicted by progress (`cc__blocked_fold`) all ask one
# question of the ledger: did an attempt actually run? `launch_evidence(line)`
# answers it, and every awk program that asks prepends this string, so the
# three readers cannot drift apart. The Python copy in `dashboard_read.py`
# (`_launch_evidence`) follows the same four conditions, and
# `scripts/test-liveness-agreement.sh` holds the two copies to one answer per
# row through `cc__launch_evidence_rows` below.
#
# A row is evidence only when it is a `stage-result` row that meets all five:
#
#   session   — it has a `세션 id` and the value is neither `-` nor `미상`. The
#               gate and the driver write `stage-result` rows with no session
#               (a document size block, the settlement of a halt answer), and a
#               driver row whose real id was never read carries a derived uuid,
#               so on driver rows the next two conditions carry the weight;
#   block     — it has no `차단` field (`차단=파견 전` stopped before dispatch);
#   death     — it is not a row the gate's `gate_row_is_pre_session_death`
#               reads as a death before the session started: `답 운반` present
#               with `세션 id=미상`, or `관측` beginning `스폰 전 대기 중`.
#               The session condition covers both already; this one keeps the
#               direction "the gate's pre-session death is never evidence"
#               true on its own, and `scripts/test-gate.sh` feeds one row set
#               to both checks;
#   end       — its `종단 부류` is `정상 완료` or `의도된 park`. The second is
#               written only when the attempt left its own halt record, so the
#               wait for a person moves onto that record. A crash, an external
#               end, a limit end and every other class end with no record of
#               their own, and treating them as evidence would leave a person
#               nothing to read. The values are chosen, not excluded, so a class
#               added later is not evidence until it is added here;
#   stopped   — it has no `런 종료 멈춤` field. An attempt the run's own end
#               stopped carries `의도된 park` with no halt record behind it, so
#               the wait for a person has nowhere to move to.
#
# A row that only carries `계보=B:<key>#<n>` — `stage-lease`, `stage-wait`,
# `blocked` — is never evidence: those are written before a launch, for an
# account-wait heartbeat, and for attempts that never started.
# ---------------------------------------------------------------------------
cc__launch_evidence_awk_lib='
  function le_fld(line, name,   n, i, a, s, v) {
    v = ""
    n = split(line, a, "|")
    for (i = 2; i <= n; i++) {
      s = a[i]; sub(/^[ \t]+/, "", s)
      if (index(s, name "=") == 1) { v = substr(s, length(name) + 2); sub(/[ \t]+$/, "", v) }
    }
    return v
  }
  function le_has(line, name,   n, i, a, s) {
    n = split(line, a, "|")
    for (i = 2; i <= n; i++) {
      s = a[i]; sub(/^[ \t]+/, "", s)
      if (index(s, name "=") == 1) return 1
    }
    return 0
  }
  function launch_evidence(line,   sid, t) {
    if (index(line, "- `stage-result`") != 1) return 0
    sid = le_fld(line, "세션 id")
    if (sid == "" || sid == "-" || sid == "미상") return 0
    if (le_has(line, "차단")) return 0
    if (le_fld(line, "답 운반") != "" && sid == "미상") return 0
    if (index(le_fld(line, "관측"), "스폰 전 대기 중") == 1) return 0
    if (le_has(line, "런 종료 멈춤")) return 0
    t = le_fld(line, "종단 부류")
    return (t == "정상 완료" || t == "의도된 park")
  }
'

cc__launch_evidence_rows() {
  # cc__launch_evidence_rows — for each ledger row on standard input, `1` when
  # it is a launch evidence row (`launch_evidence` above) and `0` otherwise, one
  # line per row. The test entry point that holds the shell definition, the
  # Python copy and the gate's pre-session death check to one answer.
  LC_ALL=C awk "$cc__launch_evidence_awk_lib"'{ print (launch_evidence($0) ? 1 : 0) }'
}

cc__approval_table() {
  # cc__approval_table <ledger> — the approval table described above, or `F`.
  LC_ALL=C awk "$cc__table_awk_lib"'
    index($0, "- `승인`") == 1 {
      if (bad_utf8($0)) bad = 1
      rows[++nr] = $0
      n = split($0, a, "|")
      for (i = 1; i <= n; i++) {
        f = a[i]; sub(/^ */, "", f)
        if (index(f, "승인 id=") != 1) continue
        id = rtrim(substr(f, length("승인 id=") + 1))
        if (id == "") continue
        if (!safe_id(id)) bad = 1
        if (!(id in seen)) { seen[id] = 1; ids[++ni] = id }
      }
    }
    END {
      if (bad) { print "F"; exit }
      out = ""
      for (j = 1; j <= ni; j++) {
        id = ids[j]; pat = "| 승인 id=" id " |"; row = ""
        for (r = nr; r >= 1; r--) if (index(rows[r], pat)) { row = rows[r]; break }
        st = last_field(row, "상태="); cp = last_field(row, "절단점=")
        if (!plain(st) || !plain(cp)) { print "F"; exit }
        out = out id "\037" st "\037" cp "\n"
      }
      printf "%s", out
    }
  ' "$1" 2>/dev/null || true
}

cc__segment_table() {
  # cc__segment_table <ledger> — the segment table described above, or `F`.
  # The id is what `sed 's/.*id=\([^|]*\).*/\1/'` takes: the text after the
  # row's last `id=`, up to the next `|`.
  LC_ALL=C awk "$cc__table_awk_lib"'
    index($0, "- `segment`") == 1 {
      if (bad_utf8($0)) bad = 1
      rows[++nr] = $0
      s = $0; p = 0
      while ((i = index(s, "id=")) > 0) { p = 1; s = substr(s, i + 3) }
      if (!p) next
      i = index(s, "|"); if (i > 0) s = substr(s, 1, i - 1)
      id = rtrim(s)
      if (id == "") next
      if (!safe_id(id)) bad = 1
      if (!(id in seen)) { seen[id] = 1; ids[++ni] = id }
    }
    END {
      if (bad) { print "F"; exit }
      out = ""
      for (j = 1; j <= ni; j++) {
        id = ids[j]; pat = "id=" id " "; row = ""
        for (r = nr; r >= 1; r--) if (index(rows[r], pat)) { row = rows[r]; break }
        st = last_field(row, "상태=")
        if (!plain(st)) { print "F"; exit }
        out = out id "\037" st "\n"
      }
      printf "%s", out
    }
  ' "$1" 2>/dev/null || true
}

# THE PARSE MEMO. A reader that asks one ledger several questions in a row —
# `cc_run_state_into` asks for the segment table twice and the approval table
# and the blocked fold once — parses it once inside a memo window and takes
# the later answers from shell variables. The window is opened by
# `cc_ledger_memo_begin` and closed by `cc_ledger_memo_end`; outside one,
# every call parses the file again, so a long-lived reader (the gate, the
# relay, the fleet tick) never reads a stale parse. Windows nest by count, and
# only the outermost one clears the memo. What the memo holds is the output of
# a parse — a table, the fold's lines — never a verdict drawn from it.
CC__LM_DEPTH=${CC__LM_DEPTH:-0}
CC__LM_KEYS=(); CC__LM_VALS=()

cc_ledger_memo_begin() {
  # cc_ledger_memo_begin — opens a memo window (see above).
  if [ "${CC__LM_DEPTH:-0}" -le 0 ]; then CC__LM_DEPTH=0; CC__LM_KEYS=(); CC__LM_VALS=(); fi
  CC__LM_DEPTH=$((CC__LM_DEPTH + 1))
}

cc_ledger_memo_end() {
  # cc_ledger_memo_end — closes the window `cc_ledger_memo_begin` opened.
  CC__LM_DEPTH=$(( ${CC__LM_DEPTH:-0} - 1 ))
  if [ "$CC__LM_DEPTH" -le 0 ]; then CC__LM_DEPTH=0; CC__LM_KEYS=(); CC__LM_VALS=(); fi
  return 0
}

cc__memo_capture() {
  # cc__memo_capture <var> <function> <arg>... — sets <var> to what
  # `$(<function> <arg>...)` prints, taken from the memo when a window is open
  # and the same call was made inside it.
  local __mc_var="$1" __mc_key="" __mc_a __mc_j=0 __mc_v
  shift
  for __mc_a in "$@"; do __mc_key="$__mc_key$__mc_a"$'\037'; done
  if [ "${CC__LM_DEPTH:-0}" -gt 0 ]; then
    while [ "$__mc_j" -lt "${#CC__LM_KEYS[@]}" ]; do
      if [ "${CC__LM_KEYS[$__mc_j]}" = "$__mc_key" ]; then
        printf -v "$__mc_var" '%s' "${CC__LM_VALS[$__mc_j]}"
        return 0
      fi
      __mc_j=$((__mc_j + 1))
    done
  fi
  __mc_v=$("$@")
  if [ "${CC__LM_DEPTH:-0}" -gt 0 ]; then
    CC__LM_KEYS[${#CC__LM_KEYS[@]}]=$__mc_key
    CC__LM_VALS[${#CC__LM_VALS[@]}]=$__mc_v
  fi
  printf -v "$__mc_var" '%s' "$__mc_v"
}

cc__table_into() {
  # cc__table_into <var> <table function> <ledger> — sets <var> to that table
  # behind a leading newline, so `${var#*"<newline><id><US>"}` finds an id's
  # line, and succeeds; fails, setting nothing, when the table answered `F` or
  # the shell's `IFS` is not the default one the per-id pipeline was split by.
  local __cc_t
  case "${IFS-$' \t\n'}" in $' \t\n') ;; *) return 1 ;; esac
  cc__memo_capture __cc_t "$2" "$3"
  [ "$__cc_t" != F ] || return 1
  printf -v "$1" '\n%s' "$__cc_t"
}

cc_open_approvals_into() {
  # cc_open_approvals_into <var> <ledger> — `cc_open_approvals`, set into
  # <var>. The table path forks only for the table itself; where the table
  # declines, the per-id pipeline of `cc_open_approvals` answers.
  local __oa_id __oa_st __oa_cp __oa_n=0 __oa_tbl
  if [ -z "${2:-}" ]; then printf -v "$1" '%s' 0; return 0; fi
  if cc__table_into __oa_tbl cc__approval_table "$2"; then
    while IFS=$'\037' read -r __oa_id __oa_st __oa_cp; do
      [ -n "$__oa_id" ] || continue
      if [ "$__oa_st" = "대기" ]; then __oa_n=$((__oa_n + 1)); fi
    done <<EOF
$__oa_tbl
EOF
    printf -v "$1" '%s' "$__oa_n"
    return 0
  fi
  __oa_n=$(cc_open_approvals "$2")
  printf -v "$1" '%s' "$__oa_n"
}

cc_open_approvals() {
  # cc_open_approvals <ledger> — count of approvals still waiting.
  # Last row per id wins: the ledger is append-only, so a resolution is a later
  # row rather than an edit of the earlier one.
  #
  # The id is matched as a whole field, `| 승인 id=<id> |`. A later row that
  # quotes a waiting id in its question text belongs to another approval, and
  # read as a substring it became the waiting id's last row and hid it.
  local ledger="$1" id st n=0 tbl cp
  [ -n "$ledger" ] || { printf '0'; return 0; }
  if cc__table_into tbl cc__approval_table "$ledger"; then
    while IFS=$'\037' read -r id st cp; do
      [ -n "$id" ] || continue
      if [ "$st" = "대기" ]; then n=$((n + 1)); fi
    done <<EOF
$tbl
EOF
    printf '%s' "$n"
    return 0
  fi
  for id in $( { grep -E '^- `승인`' "$ledger" 2>/dev/null || true; } \
               | tr '|' '\n' | sed -n 's/^ *승인 id=//p' | sed 's/[[:space:]]*$//' | sort -u); do
    [ -n "$id" ] || continue
    st=$( { grep -E '^- `승인`' "$ledger" 2>/dev/null | grep -F "| 승인 id=$id |" || true; } | tail -1 \
          | tr '|' '\n' | sed -n 's/^ *상태=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ "$st" = "대기" ] && n=$((n + 1))
  done
  printf '%s' "$n"
}

# `완료` is the third terminal state, and its absence forced every honest
# router into a false statement. A stage that produced its output and had
# nothing to merge — an audit, a review, a census — could only be recorded as
# `머지됨` (claiming a merge that did not happen) or `park` (recording a success
# as a blockage, which the morning report then cannot tell from a real one). And
# the termination condition demands every segment reach a terminal state, so
# declining to choose left the run unable to end at all.
#
# THE ENUMERATION LIVES HERE, once. It used to be declared beside the gate's
# termination check while this file carried a two-element copy in a `case`, so
# the same segment was terminal to one reader and in flight to the other.
#
# `readonly` under a guard, because this file is sourced by more than one
# consumer and a second `source` in one shell would otherwise abort with
# "readonly variable". The guard admits the canonical value and overwrites any
# other, so a caller cannot pre-seed a different terminal set.
case " ${TERMINAL_SEGMENT_STATES:-} " in
  " 머지됨 완료 park ") ;;
  *) readonly TERMINAL_SEGMENT_STATES="머지됨 완료 park" ;;
esac

cc__nonterminal_segment_scan() {
  # cc__nonterminal_segment_scan <ledger> — sets `CC__NTS_IDS` to the ids of
  # the segments not in a terminal state, each followed by a newline, and
  # `CC__NTS_N` to their number. `TERMINAL_SEGMENT_STATES` above is the
  # enumeration; everything else is in flight. The membership test is the
  # gate's, verbatim, because a second spelling of it is how the two readers
  # diverged in the first place.
  #
  # A `머지됨` WHOSE APPLY IS STILL OWED IS IN FLIGHT: `cc_segment_apply_phase`
  # reads `대기` (the gate's segment arm marks the merge of a segment that owes
  # its apply — a fact derived from the manifest, which this reader does not
  # open) or `미정산` (a merge carried in from an earlier run whose apply did
  # not finish). That word is how the gate's condition 1 and this set agree.
  #
  # `cc_nonterminal_segment_ids` and `cc_nonterminal_segments` both read this
  # one scan, so the set and the count are one test. The results go into two
  # globals rather than through a pipe, so the count, which the gate reads,
  # forks nothing beyond what the scan itself runs.
  local ledger="$1" sid row st tbl
  CC__NTS_IDS='' CC__NTS_N=0
  [ -n "$ledger" ] || return 0
  # From the table, the apply phase is read only for a terminal 상태: a
  # segment whose 상태 is not terminal is in flight whatever that phase says.
  if cc__table_into tbl cc__segment_table "$ledger"; then
    while IFS=$'\037' read -r sid st; do
      [ -n "$sid" ] || continue
      case " $TERMINAL_SEGMENT_STATES " in
        *" $st "*)
          case "$(cc_segment_apply_phase "$ledger" "$sid")" in
            대기|미정산) CC__NTS_IDS="$CC__NTS_IDS$sid"$'\n'; CC__NTS_N=$((CC__NTS_N + 1)) ;;
          esac ;;
        *) CC__NTS_IDS="$CC__NTS_IDS$sid"$'\n'; CC__NTS_N=$((CC__NTS_N + 1)) ;;
      esac
    done <<EOF
$tbl
EOF
    return 0
  fi
  for sid in $( { grep -E '^- `segment`' "$ledger" 2>/dev/null || true; } \
                | sed -n 's/.*id=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' | sort -u); do
    [ -n "$sid" ] || continue
    row=$( { grep -E '^- `segment`' "$ledger" 2>/dev/null | grep -F "id=$sid " || true; } | tail -1)
    st=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *상태=//p' | sed 's/[[:space:]]*$//' | tail -1)
    case "$(cc_segment_apply_phase "$ledger" "$sid")" in
      대기|미정산) CC__NTS_IDS="$CC__NTS_IDS$sid"$'\n'; CC__NTS_N=$((CC__NTS_N + 1)); continue ;;
    esac
    case " $TERMINAL_SEGMENT_STATES " in
      *" $st "*) ;;
      *) CC__NTS_IDS="$CC__NTS_IDS$sid"$'\n'; CC__NTS_N=$((CC__NTS_N + 1)) ;;
    esac
  done
  return 0
}

cc_nonterminal_segment_ids() {
  # cc_nonterminal_segment_ids <ledger> — the ids of the segments not in a
  # terminal state, one per line, by `cc__nonterminal_segment_scan`. The
  # watcher reads the set to tell the segments a shift's halt record holds
  # from the ones nothing holds.
  cc__nonterminal_segment_scan "$1"
  printf '%s' "$CC__NTS_IDS"
}

cc_nonterminal_segments() {
  # cc_nonterminal_segments <ledger> — count of segments not in a terminal
  # state, by `cc__nonterminal_segment_scan`, as an integer with no newline
  # (`0` with no ledger).
  cc__nonterminal_segment_scan "$1"
  printf '%s' "$CC__NTS_N"
}

cc_segment_count_into() {
  # cc_segment_count_into <var> <ledger> — `cc_segment_count`, set into <var>.
  local __sc_tbl __sc_sid __sc_st __sc_n=0
  if [ -z "${2:-}" ]; then printf -v "$1" '%s' 0; return 0; fi
  if cc__table_into __sc_tbl cc__segment_table "$2"; then
    while IFS=$'\037' read -r __sc_sid __sc_st; do
      [ -n "$__sc_sid" ] || continue
      __sc_n=$((__sc_n + 1))
    done <<EOF
$__sc_tbl
EOF
    printf -v "$1" '%s' "$__sc_n"
    return 0
  fi
  __sc_n=$(cc_segment_count "$2")
  printf -v "$1" '%s' "$__sc_n"
}

cc_segment_count() {
  # cc_segment_count <ledger> — distinct segment ids the run has opened.
  # The terminal predicate needs this as a guard: with no segments at all,
  # "every segment is terminal" is vacuously true and a run that has not begun
  # would render as finished.
  local ledger="$1" tbl sid st n=0
  [ -n "$ledger" ] || { printf '0'; return 0; }
  if cc__table_into tbl cc__segment_table "$ledger"; then
    while IFS=$'\037' read -r sid st; do
      [ -n "$sid" ] || continue
      n=$((n + 1))
    done <<EOF
$tbl
EOF
    printf '%s\n' "$n"
    return 0
  fi
  { grep -E '^- `segment`' "$ledger" 2>/dev/null || true; } \
    | sed -n 's/.*id=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' | sort -u \
    | grep -c . || true
}

cc__blocked_fold() {
  # cc__blocked_fold <ledger> — one line per unresolved block that holds the
  # whole run, as `<사유><TAB><원인><TAB><스코프><TAB><앵커 세그먼트>`, sorted
  # by 사유. `cc_unresolved_blocked` and `cc_unresolved_blocked_where` below are
  # its only readers.
  #
  # THE RULE IS "LAST ROW PER 사유", NOT "ANY ROW". Counting raw rows made the
  # gate's termination condition a one-way latch: a ledger row is never deleted,
  # so a single run-scope block — including one a watcher raised on a false
  # positive — took the run's ability to propose done away permanently.
  #
  # The caller counts (`| wc -l`) and the caller decides what each 원인 means;
  # this function only applies the fold. That is what lets the gate's condition
  # 5 and the status line read the same rule instead of two copies of it.
  local ledger="$1"
  [ -n "$ledger" ] && [ -f "$ledger" ] || return 0
  # EVERY grep in this pipeline needs its own guard, not just the first. A middle
  # `grep` that matches nothing exits 1, `pipefail` promotes that to the whole
  # pipeline, and the caller runs this as a BARE statement under `set -e` — so a
  # ledger with no run-scope block at all, which is the ordinary case, killed the
  # gate's verb with status 1 and NO message. Every other refusal in this file
  # carries a sentence naming the repair; this path was the one that said nothing,
  # and a silent failure is the only kind a router cannot recover from.
  #
  # `LC_ALL=C` on the sort, because `사유` is Korean free text by contract and
  # this sort is a SET operation — it decides how many distinct run-scope blocks
  # the ledger holds, which is what the termination conditions and the status
  # line both read. Under `en_US.UTF-8` the collation gives every Hangul
  # syllable the same weight, so two reasons with the same non-Hangul shape and
  # the same syllable counts compare equal and one is dropped. Measured on this
  # host: `강제 표면 이동` and `자동 채택 미달` are one line under that locale and
  # two under C — and both of those are values this field is written with, so
  # the fold is reachable without anybody adding a word. Losing either is bad;
  # losing the first is worst, because it is
  # the block the gate raises when a file its boundary rests on was edited — and
  # a resolved block surviving in its place makes the run eligible to propose an
  # ending with the strongest block still open, reporting nothing.
  #
  # THE TARGET SET IS RUN-SCOPE ROWS AND STEP-ANCHORED CONE ROWS. A deadline
  # park on a design step has no segment to anchor to, so its cone row names the
  # step id in `앵커 세그먼트` — and a step stands in front of every segment, so
  # that row holds the whole run exactly as a run-scope row would. The anchor is
  # read from that field alone, never from `대상`: the driver's own cone rows
  # carry no such field (the `원인=무효화` row and the `대상=<결함>` row among
  # them), and reading "not a segment id" off `대상` would turn each of them into
  # a run stop that condition 5 then reports as unresolvable. A segment anchor
  # always has its `segment` row before its first dispatch, so "the field is set
  # and names no segment" is decidable from the ledger alone.
  #
  # A `clause-<id>` anchor is not a step. The gate makes that key for a
  # termination clause's evidence request, and the cone stands on that one
  # clause: it holds no segment and no step, and the run is already held by
  # the unsettled clause itself. So the row stays out of the set, as a
  # segment-anchored cone does, and a person's unanswered request shows up as
  # an unanswered record under `halt/shift/`, not as a run stop.
  #
  # A `베이스-<별칭>` anchor is not a step either. The base-move check makes that
  # key when a move cannot be recorded on a segment, and its cone stands on that
  # target's acts, so the row stays out of the set, as a `clause-<id>` anchor
  # does. Leaving it out does not let the run end over the stop: the gate's
  # condition 5 also reads the base-move latch files (`gate_base_guard_done_unmet`)
  # and refuses the end while a target or segment latch names a record with no
  # answer, whichever target the proposal names. This set alone does not hold
  # the run on that stop.
  #
  # The fold — last row per `사유` — runs inside that set, so an act-scope row
  # that reuses a run block's `사유` neither hides it nor stands in for it.
  #
  # A STEP CONE IS ALSO RELEASED BY A LATER ATTEMPT OF THE SAME KEY. Its `근거`
  # carries `계보=B:<키>#<N>`; when the resume command re-dispatches that key,
  # the new attempt's `stage-wait` or `stage-lease` row carries `계보=B:<키>#<M>`
  # with M > N, and that row is the evidence the park was acted on. A row whose
  # lineage is not of that shape — every driver lineage — is released by
  # `원인=해소` alone. The cone display (`cc_cone_blocked`) hides a cone row
  # on launch evidence only, so one row can leave this fold on a lease or wait
  # lineage and still show as a cone block; that difference is kept.
  #
  # A STALL OBSERVATION IS RELEASED BY PROGRESS. When the last row of a `사유`
  # is run scope with `원인=불명` and `대상=-`, it is one the gate copied from a
  # watcher's stall file (`라이브니스 침묵`, `스테이지 종단 후 라우터 무응답`,
  # `세그먼트 미개시`) — "the run looks stopped" — and a progress row after it
  # contradicts that observation directly, so the block is released. A
  # progress row is a launch evidence row of any key (`launch_evidence`) or a
  # `segment` row whose `상태` is not `park`. `교대 기동`, `stage-lease`,
  # `stage-wait` and rows that only carry a lineage are not progress: a shift
  # is a response to a stall, not a refutation of it, and the others are
  # written without anything moving. The class is read from two structural
  # fields, `원인` and `대상`, never from the `사유` text. Every other class —
  # a `원인=불명` row that names its target (the driver's apply-unknown park),
  # `막힘`, `무효화`, `판정 불가`, `거절 소진` — is released by `원인=해소`
  # alone, because progress does not say its cause is gone. A stall that comes
  # back after the release is written as a new row and stands until the next
  # progress row.
  LC_ALL=C awk "$cc__launch_evidence_awk_lib"'
    function fld(line, name,   n, i, a, s, v) {
      n = split(line, a, /\|/); v = ""
      for (i = 2; i <= n; i++) {
        s = a[i]; sub(/^[ \t]+/, "", s)
        if (index(s, name "=") == 1) { v = substr(s, length(name) + 2); sub(/[ \t]+$/, "", v) }
      }
      return v
    }
    function lineages(line,   s, out, p) {
      s = line; out = ""; p = length("계보=B:")
      while (match(s, /계보=B:[^ |#]+#[0-9]+/)) {
        out = out " " substr(s, RSTART + p, RLENGTH - p)
        s = substr(s, RSTART + RLENGTH)
      }
      return out
    }
    { lin[NR] = lineages($0) }
    launch_evidence($0) { lastprog = NR }
    /^- `segment`/ {
      id = fld($0, "id"); if (id != "") seg[id] = 1
      if (fld($0, "상태") != "park") lastprog = NR
      next
    }
    /^- `blocked`/ {
      nb++; bnr[nb] = NR; bscope[nb] = fld($0, "스코프"); bwhy[nb] = fld($0, "사유")
      banchor[nb] = fld($0, "앵커 세그먼트"); bcause[nb] = fld($0, "원인")
      btarget[nb] = fld($0, "대상")
    }
    END {
      # Segment ids are known only once the whole ledger is read, so the set is
      # filtered here rather than row by row.
      for (b = 1; b <= nb; b++) {
        why = bwhy[b]
        if (why == "") continue
        if (bscope[b] == "run") step = 0
        else if (bscope[b] == "cone" && banchor[b] != "" && !(banchor[b] in seg) \
                 && index(banchor[b], "clause-") != 1 \
                 && index(banchor[b], "베이스-") != 1) step = 1
        else continue
        last[why] = bnr[b]; lastcause[why] = bcause[b]; laststep[why] = step
        lastscope[why] = bscope[b]; lastanchor[why] = banchor[b]
        lasttarget[why] = btarget[b]
      }
      for (why in last) {
        if (lastcause[why] == "해소") continue
        if (!laststep[why] && lastcause[why] == "불명" && lasttarget[why] == "-" \
            && lastprog > last[why]) continue
        if (laststep[why] && split(lin[last[why]], own, " ") > 0) {
          k = own[1]; sub(/#[0-9]+$/, "", k); nn = own[1]; sub(/^.*#/, "", nn)
          released = 0
          for (j = last[why] + 1; j <= NR && !released; j++) {
            m = split(lin[j], later, " ")
            for (x = 1; x <= m; x++) {
              lk = later[x]; sub(/#[0-9]+$/, "", lk); ln = later[x]; sub(/^.*#/, "", ln)
              if (lk == k && ln + 0 > nn + 0) { released = 1; break }
            }
          }
          if (released) continue
        }
        printf "%s\t%s\t%s\t%s\n", why, lastcause[why], lastscope[why], lastanchor[why]
      }
    }
  ' "$ledger" | LC_ALL=C sort
}

cc_unresolved_blocked() {
  # cc_unresolved_blocked <ledger> — one line per unresolved block that holds
  # the whole run — a run-scope row, or a cone row anchored on a design step —
  # as `<원인><TAB><사유>`. The fold is `cc__blocked_fold`'s.
  cc__blocked_fold "$1" | LC_ALL=C awk -F '\t' '{ printf "%s\t%s\n", $2, $1 }'
}

cc_unresolved_blocked_into() {
  # cc_unresolved_blocked_into <var> <ledger> [<count var>] — sets <var> to
  # what `cc_unresolved_blocked` prints, and <count var>, when given, to its
  # line count (`| grep -c .`). The fold runs once, through the parse memo,
  # and its two fields are swapped by expansions.
  local __ub_f __ub_l __ub_r __ub_out="" __ub_n=0 __ub_tab=$'\t'
  cc__memo_capture __ub_f cc__blocked_fold "${2:-}"
  while IFS= read -r __ub_l; do
    [ -n "$__ub_l" ] || continue
    __ub_n=$((__ub_n + 1))
    case "$__ub_l" in
      *"$__ub_tab"*)
        __ub_r=${__ub_l#*"$__ub_tab"}
        __ub_out="$__ub_out${__ub_r%%"$__ub_tab"*}$__ub_tab${__ub_l%%"$__ub_tab"*}"$'\n' ;;
      *) __ub_out="$__ub_out$__ub_tab$__ub_l"$'\n' ;;
    esac
  done <<EOF
$__ub_f
EOF
  printf -v "$1" '%s' "$__ub_out"
  [ -z "${3:-}" ] || printf -v "$3" '%s' "$__ub_n"
}

cc_unresolved_blocked_where() {
  # cc_unresolved_blocked_where <ledger> — the same set as
  # `cc_unresolved_blocked`, as `<사유><TAB><스코프><TAB><앵커 세그먼트>` of the
  # row the fold kept. The snapshot projects these two fields; reading them off
  # the row the fold chose — not off "the last row of that 사유" — is what keeps
  # a later act-scope row with the same 사유 from relabelling a run block.
  cc__blocked_fold "$1" | LC_ALL=C awk -F '\t' '{ printf "%s\t%s\t%s\n", $1, $3, $4 }'
}

cc_open_approval_rows() {
  # cc_open_approval_rows <ledger> — one line per approval still waiting, as
  # `<id><TAB><절단점>`, with `-` when the row carries no 절단점.
  #
  # THE ROWS BEHIND `cc_open_approvals`, NOT A SECOND FOLD. The id collection,
  # the whole-field match and the last-row-per-id rule are that function's,
  # spelled the same way, so the line count here and its number are one answer.
  # `scripts/test-liveness-agreement.sh` holds the two together. The count stays
  # where it is rather than becoming `| wc -l` over this, because the run state
  # and the status line read it and are not to move.
  local ledger="$1" id row st cp tbl open sorted rest nl=$'\n' us=$'\037'
  [ -n "$ledger" ] || return 0
  if cc__table_into tbl cc__approval_table "$ledger"; then
    open=""
    while IFS=$'\037' read -r id st cp; do
      [ -n "$id" ] && [ "$st" = "대기" ] || continue
      open="$open$id$nl"
    done <<EOF
$tbl
EOF
    [ -n "$open" ] || return 0
    sorted=$(sort -u <<EOF
$open
EOF
)
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      rest=${tbl#*"$nl$id$us"}; rest=${rest%%"$nl"*}; cp=${rest#*"$us"}
      printf '%s\t%s\n' "$id" "${cp:--}"
    done <<EOF
$sorted
EOF
    return 0
  fi
  for id in $( { grep -E '^- `승인`' "$ledger" 2>/dev/null || true; } \
               | tr '|' '\n' | sed -n 's/^ *승인 id=//p' | sed 's/[[:space:]]*$//' | sort -u); do
    [ -n "$id" ] || continue
    row=$( { grep -E '^- `승인`' "$ledger" 2>/dev/null | grep -F "| 승인 id=$id |" || true; } | tail -1)
    st=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *상태=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ "$st" = "대기" ] || continue
    cp=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *절단점=//p' | sed 's/[[:space:]]*$//' | tail -1)
    printf '%s\t%s\n' "$id" "${cp:--}"
  done
  return 0
}

cc_segment_states() {
  # cc_segment_states <ledger> — one line per segment, as
  # `<id><TAB><last 상태><TAB><open|done>`.
  #
  # THE THIRD FIELD IS THE VERDICT AND READERS TAKE IT FROM HERE. It is the
  # membership test of `cc_nonterminal_segments`, a `머지됨` whose apply is
  # still owed (`cc_segment_apply_phase` reads `대기` or `미정산`) included, and
  # that case cannot be told from the 상태 field alone — so a reader that
  # re-applied `TERMINAL_SEGMENT_STATES` to the second field would be the
  # second copy that function's comment says split two readers before.
  # The `open` lines number exactly what that function counts.
  local ledger="$1" sid row st verdict tbl sorted rest nl=$'\n' us=$'\037'
  [ -n "$ledger" ] || return 0
  if cc__table_into tbl cc__segment_table "$ledger"; then
    sorted=""
    while IFS=$'\037' read -r sid st; do
      [ -n "$sid" ] || continue
      sorted="$sorted$sid$nl"
    done <<EOF
$tbl
EOF
    [ -n "$sorted" ] || return 0
    sorted=$(sort -u <<EOF
$sorted
EOF
)
    while IFS= read -r sid; do
      [ -n "$sid" ] || continue
      rest=${tbl#*"$nl$sid$us"}; st=${rest%%"$nl"*}
      verdict=open
      case " $TERMINAL_SEGMENT_STATES " in
        *" $st "*)
          case "$(cc_segment_apply_phase "$ledger" "$sid")" in
            대기|미정산) ;;
            *) verdict=done ;;
          esac ;;
      esac
      printf '%s\t%s\t%s\n' "$sid" "${st:--}" "$verdict"
    done <<EOF
$sorted
EOF
    return 0
  fi
  for sid in $( { grep -E '^- `segment`' "$ledger" 2>/dev/null || true; } \
                | sed -n 's/.*id=\([^|]*\).*/\1/p' | sed 's/[[:space:]]*$//' | sort -u); do
    [ -n "$sid" ] || continue
    row=$( { grep -E '^- `segment`' "$ledger" 2>/dev/null | grep -F "id=$sid " || true; } | tail -1)
    st=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *상태=//p' | sed 's/[[:space:]]*$//' | tail -1)
    verdict=open
    case "$(cc_segment_apply_phase "$ledger" "$sid")" in
      대기|미정산) ;;
      *)
        case " $TERMINAL_SEGMENT_STATES " in
          *" $st "*) verdict=done ;;
        esac ;;
    esac
    printf '%s\t%s\t%s\n' "$sid" "${st:--}" "$verdict"
  done
  return 0
}

cc_cone_blocked() {
  # cc_cone_blocked <ledger> — one line per cone-scope block still standing, as
  # `<held|unresolved><TAB><subject><TAB><원인><TAB><사유><TAB><관측|->`.
  #
  # ITS CONSUMERS ARE `run-pane.sh` AND THE GATE SNAPSHOT'S `cone_blocks[]`,
  # which projects these lines as they are. `cc_run_state`, `cc_run_grade`, the
  # gate's termination conditions and `statusline.sh` do not call it, and a
  # cone block is deliberately not part of any run verdict: no ledger field
  # records whether a cone block is still in force and no verb resolves one, so
  # what this returns is a display rule, not a judgement a run may end on.
  #
  # THE SUBJECT is `앵커 세그먼트`, or `대상` when the row has no anchor. The
  # driver's `park()` writes no anchor and puts the concrete reason in `관측`
  # under a generic `사유`, so that field is carried out too.
  #
  # THE FOLD keeps the last row per (subject, 사유). It runs in awk under
  # `LC_ALL=C`, so two keys are one only when their bytes are — the same reason
  # `cc_unresolved_blocked` pins its sort: 사유 is Korean free text and a
  # collating comparison merges distinct reasons.
  #
  # A ROW IS HIDDEN when a `segment` row for its subject that is not `park`
  # appears anywhere after it — any one, not the last one. A cone row, then
  # park, then 실행중, then a park with no new cone row stays hidden: the later
  # park did not come from that reason. A re-dispatch that parks again makes
  # the driver write a fresh cone row, which shows on its own.
  #
  # A SUBJECT WITH NO `segment` ROW AT ALL is `unresolved` — an alias such as a
  # `판정 불가` subject or a review finding id the driver parked. Whether it
  # still stands cannot be read off the ledger, so the caller counts these
  # rather than listing them.
  #
  # A routing run does not write `segment` rows again while a segment cycles
  # through implementation and re-convergence, so two more rules hide a row,
  # held or unresolved alike:
  #
  #   the record it points at was handled — the row carries the structural
  #     field `중단 기록=<path>` and `cc_halt_answered` succeeds for that
  #     record. The free-text `근거` is never read for a path. The answer test
  #     is the halt functions below, called once per such row after the awk
  #     pass, so the fold carries the path as an internal column and drops it
  #     before printing.
  #   a new attempt of the subject ran after it — a launch evidence row
  #     (`launch_evidence`) of the subject's key with an attempt number above
  #     N0 comes after the row, N0 being the largest attempt of the subject
  #     seen up to and including the row: lineages `계보=B:<subject>#<n>`
  #     (the row's own `근거` included, where a deadline park carries its
  #     lineage) and the `실행 버전` of the subject's `stage-result` rows. A
  #     late `stage-result` of the same attempt does not exceed N0, and a row
  #     that only carries a lineage is not evidence, so neither hides it. This
  #     rule applies only when the subject's lineage was seen up to the row: a
  #     routing run writes each attempt's `stage-lease` before it spawns, so N0
  #     then includes the attempt in progress, while a run without routing
  #     writes no lineage and N0 would hold only finished attempts. And it never
  #     applies to a row that carries `중단 기록=`: while that record still
  #     waits for a person the row must stay, because the seat's waiting
  #     decisions report reads these rows to know a record was pointed at.
  #
  # Output is in ledger order of each kept row; 원인 is passed through as
  # written. The five columns and their order are unchanged by the two rules.
  local ledger="$1" line rest halt pre tail
  [ -n "$ledger" ] && [ -f "$ledger" ] || return 0
  { LC_ALL=C awk -F'|' "$cc__launch_evidence_awk_lib"'
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function field(name,   i, f, n) {
      n = length(name)
      for (i = 2; i <= NF; i++) {
        f = trim($i)
        if (substr(f, 1, n) == name) return substr(f, n + 1)
      }
      return ""
    }
    {
      s0 = $0
      while (match(s0, /계보=B:[^ |#]+#[0-9]+/)) {
        tok = substr(s0, RSTART + length("계보=B:"), RLENGTH - length("계보=B:"))
        s0 = substr(s0, RSTART + RLENGTH)
        lk = tok; sub(/#[0-9]+$/, "", lk); ln = tok; sub(/^.*#/, "", ln)
        linseen[lk] = 1
        if (!(lk in maxn) || ln + 0 > maxn[lk]) maxn[lk] = ln + 0
      }
    }
    /^- `stage-result`/ {
      sk = field("스테이지="); sn = field("실행 버전=")
      if (sk != "" && sn ~ /^[0-9]+$/ && (!(sk in maxn) || sn + 0 > maxn[sk])) maxn[sk] = sn + 0
      if (sk != "" && sn ~ /^[0-9]+$/ && launch_evidence($0)) {
        ne++; evK[ne] = sk; evN[ne] = sn + 0; evNR[ne] = NR
      }
      next
    }
    /^- `segment`/ {
      id = field("id=")
      if (id == "") next
      seen[id] = 1
      if (field("상태=") != "park") moved[id] = NR
      next
    }
    /^- `blocked`/ {
      if (field("스코프=") != "cone") next
      subj = field("앵커 세그먼트=")
      if (subj == "") subj = field("대상=")
      if (subj == "") next
      reason = field("사유=")
      key = subj SUBSEP reason
      if (!(key in last)) order[++nk] = key
      last[key] = NR
      kSubj[key] = subj; kReason[key] = reason
      kCause[key] = field("원인="); kObs[key] = field("관측=")
      kHalt[key] = field("중단 기록=")
      kLin[key] = (subj in linseen)
      kN0[key] = (subj in maxn) ? maxn[subj] : 0
    }
    END {
      for (i = 1; i <= nk; i++) {
        key = order[i]; s = kSubj[key]
        if (!(s in seen)) kind = "unresolved"
        else if ((s in moved) && moved[s] > last[key]) continue
        else kind = "held"
        if (kHalt[key] == "" && kLin[key]) {
          passed = 0
          for (e = 1; e <= ne && !passed; e++)
            if (evK[e] == s && evNR[e] > last[key] && evN[e] > kN0[key]) passed = 1
          if (passed) continue
        }
        obs = kObs[key]; if (obs == "") obs = "-"
        printf "%d\t%s\t%s\t%s\t%s\t%s\t%s\n", last[key], kind, s, kCause[key], kReason[key], obs, kHalt[key]
      }
    }
  ' "$ledger" 2>/dev/null | LC_ALL=C sort -n -k1,1 | cut -f2- || true; } \
  | while IFS= read -r line; do
      halt=${line##*$'\t'}; rest=${line%$'\t'*}
      if [ -n "$halt" ]; then
        case "$halt" in
          */halt/*)
            pre=${halt%/halt/*}
            tail="/${pre##*/}/halt/${halt#"$pre"/halt/}"
            cc_halt_answered "$ledger" "$tail" "$halt" && continue ;;
        esac
      fi
      printf '%s\n' "$rest"
    done
  return 0
}

cc_mtime() {
  # cc_mtime <path> — epoch seconds, or empty.
  # `stat` diverges between BSD and GNU on the very flag this needs, so neither
  # spelling is used. `date -r` is present on both and takes the file directly.
  [ -f "$1" ] || return 0
  date -u -r "$1" +%s 2>/dev/null || true
}

# THE MTIME MEMO. `cc_mtime` is a `date` per file, and a one-shot reader that
# judges every run of a session index asked it for each run's ledger and
# heartbeat, so its cost grew with the number of runs. `cc_mtime_memo_load`
# reads the mtimes of every file such a reader may ask about with one `stat`,
# and `cc_mtime_into` answers a path the memo holds from it. A path it does not
# hold — no memo was loaded, the file appeared after the load, `stat` failed or
# printed a line that does not parse — gets `cc_mtime`, so the answer is the one
# `cc_mtime` gives in every case the memo cannot speak to.
#
# `stat` IS ASKED IN BOTH SPELLINGS, BSD FIRST. The flag that prints an mtime is
# the very one BSD and GNU disagree on, which is why `cc_mtime` uses `date -r`;
# here one call over many files is the point, so the BSD form runs and, only if
# it fails, the GNU form. `-L` follows a link to the file's own time, as
# `date -r` does. A load replaces the memo; a long-lived reader never loads one,
# because the values are a snapshot.
#
# THE MEMO IS TWO PARALLEL ARRAYS AND A CURSOR, not one string searched by
# pattern: under bash 3.2 a `${tab#*<key>}` lookup over a string of 150 entries
# cost seconds a lookup. A lookup compares paths from the entry after the last
# hit, wrapping once, and a reader that asks in the order it loaded — the status
# line does, run by run — finds each path at the first comparison.
CC__MT_K=()
CC__MT_V=()
CC__MT_AT=0

cc_mtime_memo_load() {
  # cc_mtime_memo_load <path>... — loads the mtimes of the regular files among
  # <path>... into the memo, each path in CC__MT_K and its epoch at the same
  # index of CC__MT_V. Empty and missing paths are skipped without a fork.
  local __mm_p __mm_out __mm_l __mm_t __mm_n __mm_k=0 __mm_noglob=0 IFS=$' \t\n'
  local -a __mm_a=()
  CC__MT_K=(); CC__MT_V=(); CC__MT_AT=0
  for __mm_p in "$@"; do
    [ -n "$__mm_p" ] && [ -f "$__mm_p" ] || continue
    __mm_a[${#__mm_a[@]}]=$__mm_p
  done
  [ "${#__mm_a[@]}" -gt 0 ] || return 0
  __mm_out=$(stat -L -f '%m %N' -- "${__mm_a[@]}" 2>/dev/null) \
    || __mm_out=$(stat -L -c '%Y %n' -- "${__mm_a[@]}" 2>/dev/null) \
    || return 0
  case $- in *f*) __mm_noglob=1 ;; esac
  set -f
  IFS=$'\n'
  for __mm_l in $__mm_out; do
    __mm_t=${__mm_l%% *}
    __mm_n=${__mm_l#* }
    case "$__mm_t" in ''|*[!0123456789]*) continue ;; esac
    [ "$__mm_n" != "$__mm_l" ] || continue
    [ -n "$__mm_n" ] || continue
    CC__MT_K[$__mm_k]=$__mm_n
    CC__MT_V[$__mm_k]=$__mm_t
    __mm_k=$((__mm_k + 1))
  done
  [ "$__mm_noglob" = 1 ] || set +f
}

cc_mtime_into() {
  # cc_mtime_into <var> <path> — sets <var> to `cc_mtime <path>`, from the memo
  # when it holds the path, else by `cc_mtime` itself (a path that is not a
  # regular file is empty without a fork, as `cc_mtime` answers it).
  local __mi_r="" __mi_n=${#CC__MT_K[@]} __mi_j=0 __mi_i
  if [ -n "${2:-}" ]; then
    while [ "$__mi_j" -lt "$__mi_n" ]; do
      __mi_i=$(( (CC__MT_AT + __mi_j) % __mi_n ))
      if [ "${CC__MT_K[$__mi_i]}" = "$2" ]; then
        CC__MT_AT=$(( (__mi_i + 1) % __mi_n ))
        printf -v "$1" '%s' "${CC__MT_V[$__mi_i]}"
        return 0
      fi
      __mi_j=$((__mi_j + 1))
    done
  fi
  [ -n "${2:-}" ] && [ -f "$2" ] && __mi_r=$(cc_mtime "$2")
  printf -v "$1" '%s' "$__mi_r"
}

cc_ledger_size() {
  # cc_ledger_size <ledger> — the ledger's size in bytes, or empty.
  #
  # SIZE, NOT MTIME. An mtime moves without a byte changing, and a restored file
  # carries an old one. Size is what the watcher already measures, and having
  # the status line measure the same quantity is the point of this function
  # existing at all.
  [ -f "$1" ] || return 0
  wc -c < "$1" 2>/dev/null | tr -d ' ' || true
}

cc_ledger_growth_at() {
  # cc_ledger_growth_at <run-dir> [ledger] — epoch seconds when the ledger last
  # grew, or empty when nothing about this run has been recorded at all.
  #
  # THE HEARTBEAT FIELD IS THE RULE NOW, AND ITS ABSENCE IS THE EXCEPTION.
  # Measured 2026-09-07: 113 of 167 heartbeats on this host carry `마지막성장`.
  # The watcher publishes it, so a run with a live or recent watcher has it.
  #
  # THE LEDGER MTIME IS THE FALLBACK, AND IT IS OPTIONAL BY POSITION so that a
  # one-argument call — every caller before this second parameter existed —
  # keeps its old meaning. Reaching for it is not the same claim: the heartbeat
  # says "the watcher saw the ledger grow at T", the mtime says "the file was
  # last written at T". Both are facts about the RUN rather than about the
  # watcher, which is what lets a single value stand behind both.
  #
  # EMPTY IS STILL A VERDICT. When neither exists, nothing has been recorded
  # about this run — and `cc_run_state` reads that as 버려짐 rather than as
  # 진행중, because "no clock to judge by" is not evidence of progress.
  local v
  cc_ledger_growth_at_into v "$@"
  printf '%s' "$v"
}

cc_ledger_growth_at_into() {
  # cc_ledger_growth_at_into <var> <run-dir> [ledger] — `cc_ledger_growth_at`,
  # set into <var>. The heartbeat is read by the shell: on each line the digits
  # after the last `마지막성장=` that has any, the last such line winning, which
  # is what `sed -n 's/.*마지막성장=\([0-9][0-9]*\).*/\1/p' | tail -1` printed.
  # Only the ledger-mtime fallback forks.
  local __ga_hb __ga_v="" __ga_l __ga_s __ga_p __ga_post
  printf -v "$1" '%s' ""
  [ -n "${2:-}" ] || return 0
  __ga_hb="$2/watch.heartbeat"
  if [ -f "$__ga_hb" ] && [ -r "$__ga_hb" ]; then
    while IFS= read -r __ga_l || [ -n "$__ga_l" ]; do
      __ga_s=$__ga_l
      while :; do
        case "$__ga_s" in *마지막성장=*) ;; *) break ;; esac
        __ga_p=${__ga_s%마지막성장=*}
        __ga_post=${__ga_s#"$__ga_p"마지막성장=}
        case "$__ga_post" in
          [0123456789]*) __ga_v=${__ga_post%%[!0123456789]*}; break ;;
        esac
        __ga_s=$__ga_p
      done
      __ga_l=""
    done 2>/dev/null < "$__ga_hb"
    if [ -n "$__ga_v" ]; then printf -v "$1" '%s' "$__ga_v"; return 0; fi
  fi
  [ -n "${3:-}" ] || return 0
  [ -f "$3" ] || return 0
  cc_mtime_into __ga_v "$3"
  printf -v "$1" '%s' "$__ga_v"
}

cc_run_ends_on_done() {
  # cc_run_ends_on_done <run-dir> — succeeds when the run carries the
  # `ends-on-done` marker: the gate writes it once, when the seat's
  # `router-shift` actually launches a shift. Such a run settles its exit
  # clauses after the last segment and ends on `done`, so the ledger-derived
  # terminal conjunction does not end it. A run without the marker — an old
  # run, a driver run, a seat run that never launched a shift — keeps the
  # derived rule.
  [ -e "$1/ends-on-done" ]
}

cc_run_end_settled() {
  # cc_run_end_settled <run-dir> — succeeds when `done` exists and the
  # settlement is over: the run has no marker, or no shift is alive.
  #
  # SAME ANSWER FROM EVERY PROCESS. `cc_shift_is_live` reads only `shift.live`
  # and the process table, so the status line, the reaper, the watcher and the
  # gate's shift-return site all see the same moment. A reader that cannot see
  # the shift's process reads "no shift" and shows 종단 at `done`, which is
  # early by the done-tail only.
  [ -f "$1/done" ] || return 1
  cc_run_ends_on_done "$1" || return 0
  ! cc_shift_is_live "$1"
}

cc_run_settle_stuck() {
  # cc_run_settle_stuck <run-dir> <ledger> — succeeds when a marker-bearing run
  # sits in the settlement window with nobody settling it: no `done`, no live
  # stage, no pending approval, every segment terminal and at least one of
  # them, no unresolved run-scope block, and no live shift.
  #
  # Only the reaper reads this. Such a run never reads as 종단, so without it
  # the reaper would keep it forever; with it the run is reaped after the same
  # retention a 종단 run gets.
  local run_dir="$1" ledger="$2" n
  cc_run_ends_on_done "$run_dir" || return 1
  [ -f "$run_dir/done" ] && return 1
  n=$(cc_live_stages "$run_dir")
  [ "${n:-0}" -eq 0 ] 2>/dev/null || return 1
  n=$(cc_open_approvals "$ledger")
  [ "${n:-0}" -eq 0 ] 2>/dev/null || return 1
  n=$(cc_nonterminal_segments "$ledger")
  [ "${n:-0}" -eq 0 ] 2>/dev/null || return 1
  n=$(cc_segment_count "$ledger")
  [ "${n:-0}" -ge 1 ] 2>/dev/null || return 1
  n=$(cc_unresolved_blocked "$ledger" | grep -c . || true)
  [ "${n:-0}" -eq 0 ] 2>/dev/null || return 1
  ! cc_shift_is_live "$run_dir"
}

cc_run_idle_seconds() {
  # cc_run_idle_seconds <run-dir> <ledger> [now] — seconds since the ledger last
  # grew, clamped at zero, or empty when there is no clock at all.
  #
  # ONE IDLE FOR EVERY JUDGE. `cc_run_state` crosses into 버려짐 on this value and
  # `cc_run_settled_for_report` settles a run on it; two subtractions would let
  # one run be abandoned to the status line and still unsettled to the reporter.
  #
  # Clamped, because a ledger mtime in the future is not hypothetical — one run
  # on this host measured 28 seconds ahead. A negative idle would otherwise read
  # as the freshest run on the screen.
  #
  # With `CC__RI_INTO` naming a variable the value is set there instead of
  # printed; `cc_run_idle_seconds_into` calls it that way, so the subtraction
  # stays in this one body. The target must not be `now`, `grew` or `__ri_idle`,
  # the locals below.
  local now="${3:-}" grew __ri_idle
  [ -z "${CC__RI_INTO:-}" ] || printf -v "$CC__RI_INTO" '%s' ""
  cc_ledger_growth_at_into grew "${1:-}" "${2:-}"
  [ -n "$grew" ] || return 0
  if [ -z "$now" ]; then
    if [ -n "${CC_CLOCK_EPOCH0:-}" ]; then
      cc_clock_now_into now
    else
      now=$(date -u +%s)
    fi
  fi
  __ri_idle=$((now - grew))
  [ "$__ri_idle" -lt 0 ] && __ri_idle=0
  if [ -n "${CC__RI_INTO:-}" ]; then
    printf -v "$CC__RI_INTO" '%s' "$__ri_idle"
  else
    printf '%s' "$__ri_idle"
  fi
}

cc_run_idle_seconds_into() {
  # cc_run_idle_seconds_into <var> <run-dir> <ledger> [now] —
  # `cc_run_idle_seconds`, set into <var> without a subshell. Without <now> the
  # time comes from the memory clock when the caller anchored it
  # (`cc_clock_start`), else from one `date`.
  local __ri_var=$1
  shift
  CC__RI_INTO=$__ri_var cc_run_idle_seconds "$@"
}

cc_run_settled_for_report() {
  # cc_run_settled_for_report <run-dir> <ledger> [abandon-seconds] — succeeds
  # when the run has settled, i.e. whatever is still unresolved in it is not
  # going to resolve on its own.
  #
  #   settled ⟺ state = 종단   ∧ idle ≥ 600
  #           ∨ state = 버려짐
  #           ∨ state = 승인대기 ∧ idle ≥ abandon
  #
  # THE THIRD ARM IS WHY THIS IS NOT `cc_run_state = 버려짐`. That function returns
  # 승인대기 before it looks at the clock, so a run holding an approval nobody
  # answers would never settle and its wait would never be reported.
  #
  # NO NEW TOKEN. This is a predicate over the existing ones (정산중, a run still
  # settling its exit clauses, is not settled here), so `cc_run_grade` and
  # the render's arms stay exactly as they are. `abandon` is inherited from
  # `cc_run_state`'s declaration when the caller passes none.
  #
  # 600 SECONDS AFTER 종단, because a finished run's log is still being written
  # for a while after `done` and a report taken inside that window reads a
  # ledger that is about to change.
  #
  # A LIVE DETACHED APPLY IS NEVER SETTLED, whatever the state says. The
  # supervisor writes nothing until its command ends, and the row it is about to
  # write (`park 적용=불명` and its run-scope block) is exactly what a report
  # taken now would miss for good. `cc_run_state` reads such a run as 진행중 only
  # past its 종단 and 승인대기 arms, and both of those can settle, so the
  # supervisor is asked first here.
  # A supervisor that died leaves no live key, and its run settles as before.
  # A live detached clause execution (`cx:`) holds the run open the same way.
  local run_dir="$1" ledger="$2" abandon="${3:-}" s idle
  cc_supervised_run_is_live "$run_dir" && return 1
  if [ -n "$abandon" ]; then
    s=$(cc_run_state "$run_dir" "$ledger" "" "$abandon")
  else
    s=$(cc_run_state "$run_dir" "$ledger")
    abandon=3600
  fi
  idle=$(cc_run_idle_seconds "$run_dir" "$ledger")
  # No clock reads as infinitely idle, the same reading `cc_run_state` gives it.
  case "$s" in
    버려짐) return 0 ;;
    종단)     [ -z "$idle" ] && return 0; [ "$idle" -ge 600 ] 2>/dev/null ;;
    승인대기) [ -z "$idle" ] && return 0; [ "$idle" -ge "$abandon" ] 2>/dev/null ;;
    *)        return 1 ;;
  esac
}

cc_run_grade() {
  # cc_run_grade <token> — the selection rank of a state token, 1 (best) to 9.
  #
  # PURE, AND THAT IS THE WHOLE POINT. A version of this that took a run
  # directory and re-derived the state would walk the predicates a second time
  # on every render; measured 2026-09-07 that second pass costs 60–120ms per run
  # and a twelve-run session already spends 1.5s on one render. So the caller
  # grades the token it already has, and this function does no I/O.
  #
  # SIX RANKS, NOT TWO CLASSES. The old comparison ranked on "no sign of having
  # finished", which let a run that never opened a segment — permanently
  # non-terminal by construction — hold a session forever. Ranking on evidence
  # instead: a live stage beats a waiting approval, which beats a ledger that
  # moved inside `stall`, which beats a ledger that passed `stall` but not
  # `abandon`, which beats a finished run, which beats one that has gone quiet
  # past `abandon`. Six ranks carry seven tokens: 정산중 shares rank 3 with
  # 진행중, because a run settling its exit clauses deserves the same attention
  # as a run in progress.
  #
  # 정지경고 OUTRANKS 종단, and that is the rank this table exists to get right.
  # A run between two stages is still a run, and the gap between one stage ending
  # and the next being dispatched routinely passes `stall` — so while 정지경고 sat
  # below 종단, every one of those gaps handed the line to a run that finished
  # yesterday. Quiet is not finished. The still-going run keeps the screen and the
  # glyph is what says it has gone quiet.
  #
  # 버려짐 STAYS BELOW 종단, so `abandon` now separates the ORDER as well as the
  # glyph and the wording. Crossing that mark is exactly what drops a quiet run
  # beneath every finished one, which is the difference between "nobody has
  # written for three minutes" and "nobody has written for an hour".
  #
  # THE DEFAULT ARM IS THE WORST RANK ON PURPOSE — an unknown token must not
  # take the screen. It is also SILENT, so a token added to `cc_run_state`
  # without an arm here would quietly sink instead of failing; that is what
  # `scripts/lint-statusline-token-arms.sh` exists to catch on the render side,
  # and this function has to grow with the vocabulary in the same edit.
  #
  # THIS GRADE HAS TWO CONSUMERS, `statusline.sh` and the dashboard's port in
  # `dashboard_read.py`, and `scripts/test-liveness-agreement.sh` binds them: it
  # compares the port's grade against this function on each token this function
  # ranks, the list derived from the arms below, and on an unknown one. A token
  # added here needs its arm in the port in the same edit, or that suite fails.
  case "$1" in
    도는중)   printf '1' ;;
    승인대기) printf '2' ;;
    진행중)   printf '3' ;;
    정산중)   printf '3' ;;
    정지경고) printf '4' ;;
    종단)     printf '5' ;;
    버려짐)   printf '6' ;;
    *)        printf '9' ;;
  esac
}

cc__rs_put() {
  # cc__rs_put <token> — inside `cc_run_state_into`, sets the variable it names
  # in CC__RS_INTO to <token> and succeeds; outside it, fails, so the caller's
  # `|| printf '<token>'` prints the token instead.
  [ -n "${CC__RS_INTO:-}" ] || return 1
  printf -v "$CC__RS_INTO" '%s' "$1"
}

cc_run_state_into() {
  # cc_run_state_into <var> <run-dir> <ledger> [stall-seconds] [abandon-seconds]
  # [now] — sets <var> to the one token `cc_run_state` prints, by running it in
  # this shell. A reader that judges every run of an index calls this rather
  # than `$(cc_run_state …)`, so a run costs no fork for the substitution.
  # <var> must not be one of the names `cc_run_state` declares local
  # (`run_dir`, `ledger`, `stall`, `abandon`, `now`, `idle`, `readable`), which
  # would set the local.
  local CC__RS_INTO="$1"
  shift
  printf -v "$CC__RS_INTO" '%s' ""
  cc_run_state "$@"
}

cc__run_state_front() {
  # cc__run_state_front <run-dir> <ledger> — the part of `cc_run_state` that
  # comes before the question of what is alive. Sets CC__RSF_TOKEN to 도는중,
  # 종단, 정산중 or 승인대기, or to empty when none of them holds, and
  # CC__RSF_SETTLE to 1 when the run sits in the settlement window, else 0.
  # `cc_run_liveness` reads the ledger-derived 종단 from here too.
  #
  # Every count is taken into a variable rather than through `$( )`, and the
  # ledger's tables and fold are parsed once, inside one parse-memo window that
  # this call opens and closes.
  local run_dir="$1" ledger="$2"
  local live wait_n pend nonterm n_seg blocked_n blocked_out
  CC__RSF_TOKEN=""; CC__RSF_SETTLE=0

  # A FRESH WAITER IS FOLDED INTO THE LIVE COUNT, never given a token of its
  # own: every token this function can return needs an arm in the status line,
  # and a stage waiting for an account is, to a reader of the run, a run that
  # is still going. Its freshness is judged on the watcher's effective
  # threshold, not on `stall` above, because the waiter paces its refresh on
  # that one.
  cc_live_stages_into live "$run_dir"
  cc_waiting_fresh_count_into wait_n "$run_dir" "$ledger"
  live=$(( ${live:-0} + ${wait_n:-0} ))
  # AN EFFECTIVE RELAY IS FOLDED IN THE SAME WAY. A run whose relay waits on a
  # halt record's confirmation runs no stage and grows no ledger for hours, and
  # it is not abandoned while that relay refreshes `relay.live` and has no
  # overdue wake. Judged before the idle tests, so the window between the stall
  # and the abandon thresholds reads 도는중 too; a stopped relay (a stale
  # `refreshed`) is not effective, and its run falls to the idle tests as before.
  if cc_relay_is_effective "$run_dir" "$ledger" "$CC_RELAY_SILENCE_SECONDS" "$CC_RELAY_AFTER_STAGE_SECONDS"; then
    live=$((live + 1))
  fi
  [ "$live" -gt 0 ] 2>/dev/null && { CC__RSF_TOKEN=도는중; return 0; }

  cc_ledger_memo_begin
  cc_unresolved_blocked_into blocked_out "$ledger" blocked_n
  cc_open_approvals_into pend "$ledger"
  cc__nonterminal_segment_scan "$ledger"
  nonterm=$CC__NTS_N
  cc_segment_count_into n_seg "$ledger"
  cc_ledger_memo_end

  # terminal ⟺ no unresolved run-scope block ∧ ( settled done ∨ ( no
  # `ends-on-done` marker ∧ live = 0 ∧ pend = 0 ∧ nonterm = 0 ∧ n_seg ≥ 1 ) )
  #
  # A RUN CARRYING THE MARKER ENDS ON `done` AND ON NOTHING ELSE. Its seat
  # settles the exit clauses after the last segment, so the ledger-derived
  # conjunction only opens the settlement window (`CC__RSF_SETTLE=1`), which
  # `cc_run_state` judges as it judges a run in progress, printing 정산중 where
  # that run would print 진행중. A `done` whose shift is still alive is the
  # done-tail: 정산중 with no age ladder, because the shift has not handed the
  # seat its turn yet.
  if [ "${blocked_n:-0}" -eq 0 ] 2>/dev/null; then
    if [ -f "$run_dir/done" ]; then
      if cc_run_end_settled "$run_dir"; then
        CC__RSF_TOKEN=종단
      else
        CC__RSF_TOKEN=정산중
      fi
      return 0
    fi
    if [ "${pend:-0}" -eq 0 ] 2>/dev/null \
       && [ "${nonterm:-0}" -eq 0 ] 2>/dev/null \
       && [ "${n_seg:-0}" -ge 1 ] 2>/dev/null; then
      if cc_run_ends_on_done "$run_dir"; then CC__RSF_SETTLE=1; else CC__RSF_TOKEN=종단; return 0; fi
    fi
  fi

  [ "${pend:-0}" -gt 0 ] 2>/dev/null && { CC__RSF_TOKEN=승인대기; return 0; }
  return 0
}

cc_run_state() {
  # cc_run_state <run-dir> <ledger> [stall-seconds] [abandon-seconds] [now] —
  # one token, printed (or set, under `cc_run_state_into`).
  #
  # Tokens: 도는중 · 승인대기 · 종단 · 정지경고 · 진행중 · 정산중 · 버려짐
  #
  # TERMINAL IS JUDGED BEFORE THE STALL WARNING. A run that has finished has no
  # live stage and a ledger that stopped growing, which is also exactly the
  # shape of a stalled one; ordering the tests the other way labels every clean
  # finish a stall.
  #
  # THAT IS A TEST ORDER AND NOT A RANK. `cc_run_grade` puts 정지경고 ABOVE 종단,
  # which is the opposite direction, and the two do not conflict: this block
  # decides which token a run gets, the grade decides which of two runs holds the
  # line. Reading one as the other is what the two headings are spelled out to
  # prevent.
  #
  # AND 버려짐 IS JUDGED AFTER BOTH, for a sharper reason than tidiness. The
  # watcher's pass-side terminal arm compares this token against `종단` to
  # announce a run without the `ends-on-done` marker that ended by derivation;
  # a marker-bearing run is announced by the gate when its shift returns, or by
  # the watcher's loop exit on `done`, neither of which reads this token. An
  # idle arm placed before the terminal block would turn finished runs into
  # 버려짐 and silence the pass-side announcement. So the two arms that can
  # return 버려짐 both sit BELOW the terminal block and the 승인대기 test, which
  # `cc__run_state_front` holds, and the token is only ever given to a run that
  # is neither finished nor waiting for an approval. That is what keeps the
  # `종단` set byte-identical without opening `watch.sh` to check.
  #
  # `abandon` is declared here, once, and every consumer passes it explicitly or
  # inherits this default. Two consumers reading one run with two thresholds
  # would grade it differently and nobody would see the disagreement.
  #
  # For a run without the `ends-on-done` marker, `done` is a shortcut, not the
  # definition. Measured 2026-09-07: 99 of 202 run directories had the file,
  # because many runs never reach the propose-done path — so a predicate that
  # only read `done` would answer "진행 중" forever for runs that had plainly
  # ended. A run WITH the marker is the opposite case: its seat writes `done`
  # when the exit clauses are settled, so there `done` (with no live shift) is
  # the definition, and the ledger-derived conjunction reads as 정산중.
  #
  # A fifth argument, <now>, is the time the idle tests measure against; a
  # caller that already holds the time passes it instead of a `date`.
  #
  # WHAT IS ALIVE IS NOT JUDGED HERE. Past the front part, `cc__run_alive_judge`
  # answers, and its verdict picks the token: a live run is never 정지경고 or
  # 버려짐 however quiet its ledger is, and a dead one is 정지경고 at once however
  # lately its ledger grew. Only 불명 and 사람대기 go by the age of the ledger.
  #
  # TWO GLOBALS FOR A CALLER IN THIS SHELL. `CC_RUN_STATE_WAIT` is the verdict
  # (직접작업, 할당량대기 or CI대기) a 진행중 or 정산중 came from, and empty for
  # every other token. `CC__RL_VERDICT` is the verdict of `cc__run_alive_judge`,
  # and empty when the front part gave the token and that judge was not asked.
  local run_dir="$1" ledger="$2" stall="${3:-180}" abandon="${4:-3600}" now="${5:-}"
  local idle readable=""
  CC_RUN_STATE_WAIT=""; CC__RL_VERDICT=""; CC__RL_BASIS=""

  cc__run_state_front "$run_dir" "$ledger"
  case "$CC__RSF_TOKEN" in
    도는중)   cc__rs_put 도는중 || printf '도는중'; return 0 ;;
    종단)     cc__rs_put 종단 || printf '종단'; return 0 ;;
    정산중)   cc__rs_put 정산중 || printf '정산중'; return 0 ;;
    승인대기) cc__rs_put 승인대기 || printf '승인대기'; return 0 ;;
  esac

  if cc__readable_file "$ledger"; then readable=$ledger; fi
  cc__run_alive_judge "$run_dir" "$readable" "$now"
  case "$CC__RL_VERDICT" in
    스테이지) cc__rs_put 도는중 || printf '도는중'; return 0 ;;
    직접작업|할당량대기|CI대기)
      CC_RUN_STATE_WAIT=$CC__RL_VERDICT
      [ "$CC__RSF_SETTLE" = 1 ] && { cc__rs_put 정산중 || printf '정산중'; return 0; }
      cc__rs_put 진행중 || printf '진행중'; return 0 ;;
  esac

  cc_run_idle_seconds_into idle "$run_dir" "$ledger" "$now"
  # NO CLOCK AT ALL IS THE STRONGEST IDLE SIGNAL, not the weakest. Neither the
  # watcher's field nor a ledger file means nothing has ever been recorded about
  # this run, and the honest reading of that is 버려짐 rather than 진행중.
  [ -n "$idle" ] || { cc__rs_put 버려짐 || printf '버려짐'; return 0; }
  [ "$idle" -ge "$abandon" ] 2>/dev/null && { cc__rs_put 버려짐 || printf '버려짐'; return 0; }
  [ "$CC__RL_VERDICT" = 죽음 ] && { cc__rs_put 정지경고 || printf '정지경고'; return 0; }
  [ "$idle" -ge "$stall" ] 2>/dev/null && { cc__rs_put 정지경고 || printf '정지경고'; return 0; }

  [ "$CC__RSF_SETTLE" = 1 ] && { cc__rs_put 정산중 || printf '정산중'; return 0; }
  cc__rs_put 진행중 || printf '진행중'
}

# THE WATCHERS' IDLE-EXIT THRESHOLD, declared here once and read by both
# `watch.sh` and `checks.sh`. Neither declares a value of its own, and
# `scripts/lint-watch-threshold-pins.sh` holds that: two watchers of one run
# going quiet at two different moments would leave one of them behind for a
# reason nobody could read off either file.
#
# 24 HOURS, AND THE NUMBER IS CHOSEN TO BE LONGER THAN A NIGHT. A run that waits
# for a person overnight is in a legitimate state, and so is one that waits out
# a weekend morning; a shorter value would take the progress channel away from
# the very run somebody is about to answer. The predicate below already leaves
# out runs with an open approval or an unanswered halt record, so this number
# covers only the run that waits for nobody.
#
# NOT `readonly`: this file is sourced more than once in one shell, and a plain
# assignment also overwrites whatever a caller's environment carried.
CC_RUN_IDLE_EXIT_SECONDS=86400

# ---------------------------------------------------------------------------
# THE HALT RECORD'S SHAPE, READ IN ONE PLACE. `run.sh` and the gate source this
# file, so the option-line rule below is the one the gate's option check, the
# morning report's option block, the format predicate and the person-held test
# under it all read; three copies of it drifted apart once already. It lives
# here rather than in `run.sh` because the read-only tools (the watcher, the
# fleet view, the feed) source this file alone, and the answer state they read
# depends on it. `dashboard_read.py` carries the same rule as `halt_option_lines`.
# ---------------------------------------------------------------------------
halt_option_lines() {
  # halt_option_lines — the option lines of the halt record text on stdin,
  # verbatim: the lines of its `**선택지**:` block — opened only by a
  # `**선택지**:` line with nothing after the colon, closed by the next line
  # that starts with `**` or by the closing fence — that read `` - `<label>` ``
  # alone or followed by ` — <description>`. A line of that shape outside the
  # block (a command halt's command line, a line quoted into the question) is
  # not an option.
  LC_ALL=C awk '
    $0 == "<!-- /cc-pipeline-halt v1 -->" { exit }
    inb && /^\*\*/ { inb = 0 }
    /^\*\*선택지\*\*:[ \t]*$/ { inb = 1; next }
    inb && /^- `[^`]+`$/ { print; next }
    inb && /^- `[^`]+` — / { print }
  ' 2>/dev/null || true
}

cc_halt_person_held() {
  # cc_halt_person_held <record file> — succeeds when the record puts options
  # before a person: the file exists, its first line opens with the
  # `<!-- cc-pipeline-halt v1;` header, one line of it is the closing fence
  # `<!-- /cc-pipeline-halt v1 -->`, `halt_option_lines` prints at least one
  # line for it, and its `**스텝**` does not begin with `Step 1.5d`,
  # `Step 3 구현 중 반증` or `Step 3 구현 결함 반증`.
  #
  # A RECORD LIKE THIS WAITS FOR A PERSON'S ANSWER, NOT FOR THE KEY'S NEXT
  # ATTEMPT. The next attempt does not answer the question the record asks; a
  # re-dispatch over it only runs the same step again past a question nobody
  # answered. So the answer state never reads such a record as `자동처리`, and
  # the gate refuses a dispatch of its key until a `중단 답` row names it.
  #
  # THE THREE REFUTATION TOKENS ARE LEFT OUT. Those records carry options too,
  # but the gate's decision function picks the branch (`구현 수정`, re-convergence,
  # parking) and the driver or the routing shift dispatches the same segment
  # again with no `중단 답` row; holding them here would stop that loop that runs
  # without a person. `run.sh`'s `halt_refutation_token` names a fourth token,
  # `Step 1.5a 반증 대기`, which stays inside this test: the decision function
  # always routes that record to a person.
  #
  # ONLY A RECORD `halt-answer` ACCEPTS IS HELD. The gate's `중단 답` refuses a
  # record whose first line is not the `<!-- cc-pipeline-halt v1;` header or
  # that carries no `<!-- /cc-pipeline-halt v1 -->` line, and that row is the
  # one way to release a held key. Such a record left behind by an attempt that
  # exited non-zero is never moved aside as malformed, so holding it would keep
  # its key refused until the run ends with no answer able to release it. The
  # two checks below are that act's two checks, spelled the same way.
  [ -n "${1:-}" ] && [ -f "$1" ] || return 1
  local hfirst=''
  IFS= read -r hfirst < "$1" || true
  [ "${hfirst#<!-- cc-pipeline-halt v1;}" != "$hfirst" ] || return 1
  grep -qxF '<!-- /cc-pipeline-halt v1 -->' "$1" 2>/dev/null || return 1
  [ -n "$(halt_option_lines < "$1")" ] || return 1
  case "$(sed -n 's/^\*\*스텝\*\*: //p' "$1" 2>/dev/null | sed -n '1p')" in
    'Step 1.5d'*|'Step 3 구현 중 반증'*|'Step 3 구현 결함 반증'*) return 1 ;;
  esac
  return 0
}

cc__halt_answer_state() {
  # cc__halt_answer_state <ledger> <tail> [<record>] — `없음` when no `중단 답`
  # row names the record whose `중단 기록=` ends in <tail>, `되돌림` when its
  # last such row is named by a later block's `막힌 답 줄`, `답함` when one
  # does otherwise, and `자동처리` when none does but a later attempt of the
  # record's key ran (`cc__halt_auto_next`) and the record does not put options
  # before a person (`cc_halt_person_held`). A shift's evidence request about a
  # parked segment's clauses reads `거둠` in place of `없음` or `되돌림` once the
  # segment resumed (`cc_halt_withdrawn_line`).
  #
  # THE ORDER IS FIXED: the record's own answer state first, then the gate
  # record its `게이트 기록=` points at, and only when both read `없음` the
  # automatic handling — always tested on the original record's tail, never
  # on the record the pointer names. `답함` and `되돌림` always come before
  # `자동처리`: a person's answer and a returned answer are facts that have to
  # show as themselves, so an answer returned to a person stays waiting even
  # when the key's next attempt ran.
  #
  # A RECORD THAT PUTS OPTIONS BEFORE A PERSON STAYS `없음` whatever later
  # attempt of its key ran: the next attempt does not answer its question.
  # Both steps read the same record file, resolved once below.
  #
  # Fields are matched whole between ` | ` separators, the record on its tail
  # for the reason `cc_unanswered_halts` gives.
  #
  # A STAGE RECORD THAT POINTS AT THE GATE'S RECORD IS ANSWERED WITH IT. A stage
  # whose act the base-move check stopped writes a record with no options and
  # names the gate's record in its `**관측 상세**` as `게이트 기록=<경로>`: the
  # one decision is the gate's, and a person answers that record only. So a
  # stage record no answer names takes the state of the record it points at.
  # The record file is <record> when given, and otherwise the tail resolved
  # under this run's directory or the state home's run directory of the same
  # name. One step only: the gate's record points nowhere further.
  #
  # The value is the path up to its `.md`, with no backtick: a stage writes the
  # token the way its instructions show it, so `` `게이트 기록=<경로>` `` and a
  # sentence's closing `.` or `,` must not become part of the path. The reader
  # in dashboard_read.py takes the same bytes.
  local st f g pre rest leaf
  st=$(cc__halt_answer_state_of "$1" "$2")
  f="${3:-}"
  if [ -z "$f" ]; then
    leaf=${2#/}; leaf=${leaf%%/*}
    rest=${2#/"$leaf"/}
    if [ -n "${RUN_DIR:-}" ] && [ "${RUN_DIR##*/}" = "$leaf" ]; then
      f="${RUN_DIR%/}/$rest"
    else
      f="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$leaf/$rest"
    fi
  fi
  if [ "$st" = "없음" ]; then
    if [ -f "$f" ]; then
      g=$(sed -n 's/^\*\*관측 상세\*\*:.*게이트 기록=`\{0,1\}\([^ `]*\.md\).*$/\1/p' "$f" 2>/dev/null | sed -n '1p')
      case "$g" in
        */halt/*)
          pre=${g%/halt/*}; rest=${g#"$pre"/halt/}
          g="/${pre##*/}/halt/$rest"
          [ "$g" = "$2" ] || st=$(cc__halt_answer_state_of "$1" "$g") ;;
      esac
    fi
  fi
  if [ "$st" = "없음" ] && [ -n "$(cc__halt_auto_next "$1" "$2")" ] \
     && ! cc_halt_person_held "$f"; then
    st="자동처리"
  fi
  printf '%s' "$st"
}

cc__halt_auto_next() {
  # cc__halt_auto_next <ledger> <tail> — `<M><TAB><종류|->` when the record
  # <tail> names was handled by a later attempt of its key, and nothing
  # otherwise.
  #
  # TWO CONDITIONS, BOTH STRUCTURAL. (1) What follows `/halt/` in the tail is a
  # name with no slash of the form `<key>#<N>.md`, N decimal; the key is
  # everything before the last `#`, colons included. That leaves out a routing
  # shift's record under `halt/shift/`, the gate's `decision-collect-*` record,
  # an adopted copy `#adopted-<run>` and a driver record with no attempt suffix.
  # (2) The ledger holds a launch evidence row (`launch_evidence`) whose
  # `스테이지` is that key verbatim and whose `실행 버전` is some M > N. The row's
  # position is not read: attempt numbers only grow within one key of one run's
  # ledger. A driver record named `<stage>:<segment>#<n>` meets no row, because
  # the driver's `stage-result` carries the stage alone, so it stays waiting.
  #
  # WHY THE NEXT ATTEMPT AND NOT THE SHIFT'S APPROVAL ROW. The shift's
  # `자율 승인` row says what it handled only in its free-text `근거`. That the
  # key's next attempt really ran — a session, not blocked before dispatch, not
  # dead before its session, ended normally or on its own halt record — is the
  # structural fact that the stop was passed; if that attempt stops again it
  # leaves its own record, so the wait for a person does not vanish.
  #
  # M is the smallest attempt number that meets (2); 종류 is the `종류` of the
  # first such row of that M in the ledger, or `-` when it has none.
  local name key n
  case "$2" in */halt/*) ;; *) return 0 ;; esac
  name=${2#/*/halt/}
  case "$name" in */*|"$2") return 0 ;; esac
  case "$name" in *'#'*.md) ;; *) return 0 ;; esac
  n=${name%.md}; key=${n%'#'*}; n=${n##*'#'}
  case "$n" in ''|*[!0-9]*) return 0 ;; esac
  [ -n "$key" ] && [ -n "$1" ] && [ -f "$1" ] || return 0
  LC_ALL=C awk -v k="$key" -v n="$n" "$cc__launch_evidence_awk_lib"'
    index($0, "- `stage-result`") == 1 && launch_evidence($0) {
      if (le_fld($0, "스테이지") != k) next
      m = le_fld($0, "실행 버전")
      if (m !~ /^[0-9]+$/ || m + 0 <= n + 0) next
      if (best == "" || m + 0 < best + 0) {
        best = m + 0; kind = le_fld($0, "종류"); if (kind == "") kind = "-"
      }
    }
    END { if (best != "") printf "%s\t%s\n", best, kind }
  ' "$1" 2>/dev/null || true
}

cc__halt_answer_state_of() {
  # cc__halt_answer_state_of <ledger> <tail> — `cc__halt_answer_state` of the
  # record <tail> names alone, with no pointer followed. A record a `승인 이월`
  # row with `결과=들임` names is answered too: it is the copy of an earlier
  # run's record a person approved there, and nobody is asked about it here.
  #
  # A shift's evidence request that no answer stands on reads `거둠` once the
  # parked segment it asks about resumed (`cc_halt_withdrawn_line`). An answered
  # one stays `답함`: the answer row stands whatever the segment does next.
  #
  # Only a shift's record needs the state in a variable. The others print it
  # straight through, because the relay's wait asks this on every turn and a
  # capture costs one more process each time.
  local st
  case "$2" in
    */halt/shift/*) ;;
    *) cc__halt_answer_row_state "$1" "$2"; return 0 ;;
  esac
  st=$(cc__halt_answer_row_state "$1" "$2")
  [ "$st" = '답함' ] || [ -z "$(cc_halt_withdrawn_line "$1" "$2")" ] || st='거둠'
  printf '%s' "$st"
}

cc__halt_answer_row_state() {
  # cc__halt_answer_row_state <ledger> <tail> — what the ledger's answer rows
  # say of the record <tail> names: `답함`, `되돌림` or `없음`. A withdrawn
  # request is not told apart here.
  [ -n "$1" ] && [ -f "$1" ] || { printf '없음'; return 0; }
  awk -v t="$2" '
    { nf = split($0, f, / \| /) }
    index($0, "- `중단 답` | ") == 1 || (index($0, "- `승인 이월` | ") == 1 && index($0 " ", " | 결과=들임 ")) {
      for (i = 2; i <= nf; i++) {
        if (index(f[i], "중단 기록=") != 1) continue
        v = substr(f[i], length("중단 기록=") + 1)
        sub(/[[:space:]]+$/, "", v)
        if (length(v) >= length(t) && substr(v, length(v) - length(t) + 1) == t) last = NR
      }
    }
    index($0, "- `blocked` | ") == 1 {
      for (i = 2; i <= nf; i++) {
        s = f[i]; sub(/[[:space:]]+$/, "", s)
        if (index(s, "막힌 답 줄=") == 1) stamped[substr(s, length("막힌 답 줄=") + 1)] = 1
      }
    }
    END {
      if (!last) { printf "없음"; exit }
      if (stamped[last ""]) { printf "되돌림"; exit }
      printf "답함"
    }' "$1" 2>/dev/null || printf '없음'
}

cc_halt_withdrawn_line() {
  # cc_halt_withdrawn_line <ledger> <tail> — the ledger line that withdrew the
  # evidence request whose record path ends in <tail>, or nothing.
  #
  # A REQUEST THAT ASKS ABOUT A PARKED SEGMENT'S CLAUSES IS WITHDRAWN WHEN THE
  # SEGMENT RESUMES. Its vouching row — the last cone `blocked` row naming the
  # record with a `기록 다이제스트` — carries that segment as `park 세그먼트`, and
  # the first later `segment` row of the segment whose `상태` is given and is
  # not `park` is the line. A `segment` row with no `상태` resumes nothing, and a
  # later park does not bring the request back. A request with no
  # `park 세그먼트` is never withdrawn.
  #
  # It reads no answer: whether an answer stood before the line is the caller's
  # to ask.
  [ -n "$1" ] && [ -f "$1" ] || return 0
  CC_HWL_TAIL="$2" LC_ALL=C awk '
    function fld(name,   i, s, v) {
      v = ""
      for (i = 2; i <= nf; i++) {
        s = f[i]; sub(/[ \t]+$/, "", s)
        if (index(s, name "=") == 1) v = substr(s, length(name) + 2)
      }
      return v
    }
    BEGIN { t = ENVIRON["CC_HWL_TAIL"]; ps = ""; wd = 0 }
    index($0, "- `blocked` | ") == 1 {
      nf = split($0, f, / \| /)
      rec = fld("중단 기록")
      if (length(rec) < length(t) || substr(rec, length(rec) - length(t) + 1) != t) next
      if (fld("스코프") != "cone" || fld("기록 다이제스트") == "") next
      ps = fld("park 세그먼트"); wd = 0
      next
    }
    ps != "" && !wd && index($0, "- `segment` | ") == 1 {
      nf = split($0, f, / \| /)
      if (fld("id") != ps) next
      s = fld("상태")
      if (s != "" && s != "park") wd = NR
    }
    END { if (wd) printf "%s", wd }
  ' "$1" 2>/dev/null || true
}

cc_halt_returned() {
  # cc_halt_returned <ledger> <tail> — succeeds when the record's answer was
  # returned to a person: its last `중단 답` row is the one a later routing
  # block names by `막힌 답 줄`, and no `중단 답` naming the record follows.
  #
  # A RETURNED RECORD IS UNANSWERED AGAIN. The shift could not carry the answer
  # out and wrote a block saying so; the gate stamped that block with the
  # answer's line. Every reader of "is this record still waiting for a person"
  # — this file's count, rekick's list, the snapshot's `returned_halts[]` and
  # the automatic-answer bound — asks this one function, so none of them can
  # read the record as answered while another reads it as waiting. A person's
  # new `중단 답` ends the state, because the new row is the last one and no
  # block names it.
  [ "$(cc__halt_answer_state "$1" "$2" "${3:-}")" = "되돌림" ]
}

cc_halt_load_wait() {
  # cc_halt_load_wait <record> — succeeds when the record is a push check's
  # wait for the host's load to fall: its `**스텝**` is the phrase below, alone
  # or followed by ` — `, and the run directory it stands in holds no
  # `fixed-graph`. The routing shift re-dispatches such a stage itself, so the
  # record asks no person anything; a run the fixed-graph driver entered has no
  # shift to do that, and there the record waits for a person like any other.
  #
  # THE PHRASE IS SPELLED HERE ONCE for code, and inside the function rather
  # than beside it: the rekick helper and `waiting-decisions.sh` carry functions
  # over by name, and a variable outside would stay behind.
  #
  # The first `**스텝**` line is read in this shell, its trailing whitespace
  # dropped: the function runs once per record wherever halt records are
  # walked, so it forks nothing.
  local rec="${1:-}" dir st='' line
  [ -n "$rec" ] && [ -f "$rec" ] || return 1
  case "$rec" in */halt/*) dir=${rec%/halt/*} ;; *) return 1 ;; esac
  [ ! -e "$dir/fixed-graph" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '**스텝**: '*) st=${line#'**스텝**: '}; break ;; esac
  done 2>/dev/null < "$rec" || true
  st=${st%"${st##*[![:space:]]}"}
  [ "${st%% — *}" = 'push 전 검사 부하 대기' ]
}

cc_halt_answered() {
  # cc_halt_answered <ledger> <tail> [<record>] — succeeds when the record no
  # longer waits for a person: a `중단 답` row names it and its answer was not
  # returned (`cc_halt_returned`), the record points at a gate record that is
  # answered so, a later attempt of its key ran (`자동처리`), or the parked
  # segment it asks about resumed and took the question back (`거둠`). A record
  # that waits for the host's load never waited for one (`cc_halt_load_wait`),
  # which only a caller that passes <record> learns.
  #
  # Every caller asks "is this record still waiting for a person" — the count
  # below, the waiting decisions report, rekick's carried-over list, the
  # morning report's list of shift stops and the cone display's hiding rule —
  # so the automatic handling reaches all of them through this one function.
  case "$(cc__halt_answer_state "$1" "$2" "${3:-}")" in
    답함|자동처리|거둠) return 0 ;;
  esac
  cc_halt_load_wait "${3:-}"
}

cc_auto_handled_halts() {
  # cc_auto_handled_halts <run-dir> <ledger> — one line per halt record under
  # `<run-dir>/halt/` whose state is `자동처리`, as
  # `<key>#<N><TAB><key>#<M><TAB><종류|->`: the record's name without `.md`,
  # the attempt that passed it (`cc__halt_auto_next`) and that attempt's kind.
  # The walk is `cc_unanswered_halts`'s; a record under `halt/shift/` never
  # reads `자동처리`. Its reader is the run pane's `halt-auto` bundle.
  local run_dir="${1%/}" ledger="$2" f name tail nx key
  [ -n "$run_dir" ] && [ -d "$run_dir/halt" ] && [ -n "$ledger" ] || return 0
  for f in "$run_dir"/halt/*.md; do
    [ -f "$f" ] || continue
    case "$f" in *.answer.md) continue ;; esac
    name=${f##*/}
    tail="/${run_dir##*/}/halt/$name"
    [ "$(cc__halt_answer_state "$ledger" "$tail" "$f")" = "자동처리" ] || continue
    nx=$(cc__halt_auto_next "$ledger" "$tail")
    [ -n "$nx" ] || continue
    name=${name%.md}; key=${name%'#'*}
    printf '%s\t%s#%s\t%s\n' "$name" "$key" "${nx%%$'\t'*}" "${nx#*$'\t'}"
  done
  return 0
}

cc_unanswered_halts() {
  # cc_unanswered_halts <run-dir> <ledger> — count of halt records under
  # `<run-dir>/halt/` that still wait for a person: no `중단 답` row names them
  # and no later attempt of their key ran, or their answer was returned to a
  # person (`cc_halt_returned`), and the request was not withdrawn. The test is
  # `cc_halt_answered`'s.
  #
  # A HALT RECORD IS A QUESTION TO A PERSON, and until a row answers it the run
  # is waiting rather than idle. The answer attachment the seat writes beside a
  # record (`<record>.answer.md`) is not a question and is not counted.
  #
  # MATCHED ON THE WHOLE FIELD, and on the path's tail from the run directory's
  # own name down. The gate writes `중단 기록=<its run dir>/halt/<name>.md`, and a
  # watcher may have been handed the same directory under another spelling (a
  # trailing slash, a symlinked state home); the run id and the record name are
  # what both spellings share. The ledger is this run's own, so the tail is
  # unique in it.
  #
  # `halt/shift/` IS SCANNED TOO. The gate writes a routing shift's halt record
  # there, one level down, and it is as much a question to a person as a
  # stage's; its tail keeps the `shift/` component, which is what the gate's
  # row carries.
  local run_dir="${1%/}" ledger="$2" f name tail n=0
  [ -n "$run_dir" ] && [ -d "$run_dir/halt" ] || { printf '0'; return 0; }
  for f in "$run_dir"/halt/*.md "$run_dir"/halt/shift/*.md; do
    [ -f "$f" ] || continue
    case "$f" in *.answer.md) continue ;; esac
    name=${f##*/}
    case "$f" in
      "$run_dir"/halt/shift/*) tail="/${run_dir##*/}/halt/shift/$name" ;;
      *) tail="/${run_dir##*/}/halt/$name" ;;
    esac
    if [ -n "$ledger" ] && cc_halt_answered "$ledger" "$tail" "$f"; then
      continue
    fi
    n=$((n + 1))
  done
  printf '%s' "$n"
}

cc__shift_halt_waiting_rows() {
  # cc__shift_halt_waiting_rows <run-dir> <ledger> — one line per shift halt
  # record that waits for a person, as
  # `<기록 이름><TAB><자리><TAB><앵커><TAB><경로><TAB><의존 세그먼트 수><TAB><의존 세그먼트>`,
  # the last four fields read off the cone `blocked` row that vouches for it.
  # `cc_waiting_shift_halts` and `cc_shift_halt_held` are its readers, so the
  # two read one test of "waiting" and one choice of the vouching row.
  #
  # A RECORD WAITS WHEN FOUR THINGS HOLD. It sits in `halt/shift/` and is not an
  # answer attachment; a cone `blocked` row names it in `중단 기록` and carries
  # a `기록 다이제스트` (the gate's own test of who wrote a shift record,
  # `gate_shift_halt_row_of`, the last such row winning); `cc_halt_answered`
  # says no answer stands (a returned answer is waiting again) and the request
  # was not withdrawn; and, for a termination clause's request, at least one of
  # its clauses has no `종료 절` row after the vouching row (the gate's
  # `gate_clause_open_request` closes a request that way, clause by clause).
  # The clauses are the row's `묶인 절`, or the id of its `clause-<id>` anchor
  # when it carries none.
  #
  # A file with no vouching row is not waiting. The gate moves the record into
  # place before it writes the row, so a pass between the two reads nothing;
  # the row grows the ledger and the next pass reads it.
  #
  # MATCHED ON THE PATH'S TAIL from the run directory's own name down, as
  # `cc_unanswered_halts` matches it: the watcher may hold the run directory
  # under another spelling than the one the gate wrote into the row.
  #
  # This is not `cc_unanswered_halts`. That count reads neither the vouching
  # row nor a clause's closing row, and the termination check and several
  # readers read it, so the two extra conditions live here only.
  local run_dir="${1%/}" ledger="$2" f name tail row anchor
  [ -n "$run_dir" ] && [ -d "$run_dir/halt/shift" ] && [ -n "$ledger" ] && [ -f "$ledger" ] || return 0
  for f in "$run_dir"/halt/shift/*.md; do
    [ -f "$f" ] || continue
    case "$f" in *.answer.md) continue ;; esac
    name=${f##*/}
    tail="/${run_dir##*/}/halt/shift/$name"
    row=$(CC_SHW_TAIL="$tail" LC_ALL=C awk '
      function fld(line, name,   n, i, a, s, v) {
        n = split(line, a, /\|/); v = ""
        for (i = 2; i <= n; i++) {
          s = a[i]; sub(/^[ \t]+/, "", s)
          if (index(s, name "=") == 1) { v = substr(s, length(name) + 2); sub(/[ \t]+$/, "", v) }
        }
        return v
      }
      BEGIN { t = ENVIRON["CC_SHW_TAIL"]; hit = ""; nc = 0; open = 0 }
      /^- `blocked` / {
        if (fld($0, "스코프") != "cone") next
        rec = fld($0, "중단 기록")
        if (length(rec) < length(t) || substr(rec, length(rec) - length(t) + 1) != t) next
        if (fld($0, "기록 다이제스트") == "") next
        an = fld($0, "앵커 세그먼트")
        hit = fld($0, "자리") "\t" an "\t" fld($0, "의존 세그먼트 수") "\t" fld($0, "의존 세그먼트")
        ids = fld($0, "묶인 절")
        if (ids == "" && index(an, "clause-") == 1) ids = substr(an, length("clause-") + 1)
        nc = split(ids, c, /,/); open = nc
        next
      }
      /^- `종료 절` / {
        id = (hit != "" && open > 0) ? fld($0, "id") : ""
        for (i = 1; id != "" && i <= nc; i++) if (c[i] == id) { c[i] = ""; open-- }
        next
      }
      END { if (hit != "" && (nc == 0 || open > 0)) print hit }
    ' "$ledger" 2>/dev/null || true)
    [ -n "$row" ] || continue
    if cc_halt_answered "$ledger" "$tail" "$f"; then
      continue
    fi
    anchor=${row#*$'\t'}; anchor=${anchor%%$'\t'*}
    printf '%s\t%s\t%s\t%s\t%s\n' "${name%.md}" "${row%%$'\t'*}" "$anchor" "$f" "${row#*$'\t'*$'\t'}"
  done
  return 0
}

cc_person_halts() {
  # cc_person_halts <run-dir> <ledger> — one line per unanswered halt record
  # that puts options before a person, as
  # `<key><TAB>halt/<key>#<N>.md<TAB><스텝 value>`: a record directly under
  # `<run-dir>/halt/` (not `halt/shift/`, not an `.answer.md`) whose name is
  # `<key>#<N>.md` with N decimal — the key everything before the last `#`,
  # the rule `cc__halt_auto_next` uses — that `cc_halt_answered` reads as not
  # answered and `cc_halt_person_held` holds. The walk order is
  # `cc_unanswered_halts`'s.
  #
  # A NAME OF ANY OTHER SHAPE IS NOT LISTED. The automatic handling never
  # reaches such a record, so no dispatch of a key could pass it.
  #
  # The gate's skill dispatch check, the snapshot's `awaiting_halts[]` and the
  # `답 대기 기록` field of the gate's `handoff` row all read this one list, so
  # what refuses a dispatch and what shows the wait cannot disagree.
  local run_dir="${1%/}" ledger="$2" f name tail n key step
  [ -n "$run_dir" ] && [ -d "$run_dir/halt" ] || return 0
  for f in "$run_dir"/halt/*.md; do
    [ -f "$f" ] || continue
    case "$f" in *.answer.md) continue ;; esac
    name=${f##*/}
    case "$name" in *'#'*.md) ;; *) continue ;; esac
    n=${name%.md}; key=${n%'#'*}; n=${n##*'#'}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ -n "$key" ] || continue
    tail="/${run_dir##*/}/halt/$name"
    if [ -n "$ledger" ] && cc_halt_answered "$ledger" "$tail" "$f"; then
      continue
    fi
    cc_halt_person_held "$f" || continue
    step=$(sed -n 's/^\*\*스텝\*\*: //p' "$f" 2>/dev/null | sed -n '1p' | tr -d '\t')
    printf '%s\thalt/%s\t%s\n' "$key" "$name" "$step"
  done
  return 0
}

cc_waiting_shift_halts() {
  # cc_waiting_shift_halts <run-dir> <ledger> — one line per shift halt record
  # that waits for a person, as `<기록 이름><TAB><자리><TAB><앵커><TAB><경로>`.
  # The name is the file name without `.md` (`clause-C2#1`), the site and the
  # anchor are the vouching row's `자리` and `앵커 세그먼트`. What "waiting"
  # means is `cc__shift_halt_waiting_rows`'s. The watcher raises one banner
  # per line and counts the lines into its person-waiting aggregate.
  cc__shift_halt_waiting_rows "$1" "$2" | LC_ALL=C awk -F '\t' '{ printf "%s\t%s\t%s\t%s\n", $1, $2, $3, $4 }'
}

cc_shift_halt_question() {
  # cc_shift_halt_question <record> — the value of the record's first
  # `**질문 문면**: ` line, or nothing. The gate writes that field on one line.
  [ -n "${1:-}" ] && [ -f "$1" ] || return 0
  LC_ALL=C awk -v p='**질문 문면**: ' 'index($0, p) == 1 { printf "%s", substr($0, length(p) + 1); exit }' "$1" 2>/dev/null || true
}

cc__comma_list_items() {
  # cc__comma_list_items <list> [count] — the elements of a comma-separated
  # list, one per line with surrounding whitespace trimmed; with a second
  # argument, only the number of elements holding a non-blank character, as an
  # integer with no newline. The list is read through the environment, not
  # `-v`, so awk does not unescape it, and no builtin is a pipeline element.
  CC_CLI_LIST="$1" CC_CLI_MODE="${2:-}" awk 'BEGIN {
    n = split(ENVIRON["CC_CLI_LIST"], a, ","); c = 0
    for (i = 1; i <= n; i++) {
      v = a[i]; sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v)
      if (ENVIRON["CC_CLI_MODE"] == "count") { if (v != "") c++ } else print v
    }
    if (ENVIRON["CC_CLI_MODE"] == "count") printf "%d", c
  }'
}

cc_shift_halt_held() {
  # cc_shift_halt_held <run-dir> <ledger> — the segments the waiting shift
  # halt records hold, one per line and each once: the union of every waiting
  # record's vouching-row `의존 세그먼트` list, which carries the anchor.
  #
  # A CLIPPED LIST IS READ SMALL. The gate bounds the list on the row and puts
  # the whole of it in `<run-dir>/cone.<앵커>`; a `의존 세그먼트 수` above the
  # list's element count says the list was clipped. That file stands in only
  # when it holds exactly that many elements — the next cone on the same
  # anchor rewrites it — and otherwise the record holds its anchor alone.
  # Reading the set small makes the aggregate banner rarer, never wrong.
  local run_dir="${1%/}" ledger="$2" nm site anchor path cnt list have alt
  {
    while IFS=$'\t' read -r nm site anchor path cnt list; do
      [ -n "$nm" ] || continue
      have=$(cc__comma_list_items "$list" count)
      case "$cnt" in ''|*[!0-9]*) cnt=$have ;; esac
      if [ "$cnt" -gt "$have" ]; then
        list=$anchor
        if [ -n "$anchor" ] && [ -f "$run_dir/cone.$anchor" ]; then
          alt=$(tr -d '\n' < "$run_dir/cone.$anchor" 2>/dev/null || true)
          if [ "$(cc__comma_list_items "$alt" count)" = "$cnt" ]; then
            list=$alt
          fi
        fi
      fi
      [ -n "$list" ] || list=$anchor
      cc__comma_list_items "$list"
    done <<EOF
$(cc__shift_halt_waiting_rows "$run_dir" "$ledger")
EOF
  } | awk 'NF && !seen[$0]++'
}

cc_run_idle_exit() {
  # cc_run_idle_exit <run-dir> [T] [ledger] [since] — succeeds when the run's
  # watchers have nothing left to watch: no live shift, no live stage and no
  # fresh waiter; no open approval; no unanswered halt record; and a ledger that
  # has not grown for T seconds, nor been watched by this caller for less than
  # T. T defaults to `CC_RUN_IDLE_EXIT_SECONDS`, the ledger to the caller's
  # `LEDGER`; `since` is the epoch the caller started watching.
  #
  # THIS IS NOT `버려짐`, and the difference is the whole reason it exists.
  # `cc_run_state` reads a run that waits on a halt record as abandoned after
  # an hour, because it never looks at `halt/`; a watcher that went quiet on
  # that token would leave a person's unanswered question with no progress
  # channel behind it. The two conditions that mean "a person owes this run an
  # answer" are tested here first, and only a run that waits for nobody can
  # pass.
  #
  # THE RUN STAYS OPEN. Nothing here writes, and a watcher that leaves on this
  # predicate writes no `done`: closing a run that another run took over, or that
  # a person gave up, is `gate.sh end-abandoned`. A run that moves again later
  # gets its watchers back from the seat when it launches the next shift.
  #
  # UNREADABLE GROWTH IS NOT IDLENESS. When neither the heartbeat field nor the
  # ledger's mtime can be read, the answer is "not idle", so a reader that
  # cannot see the clock keeps watching rather than leaving.
  #
  # THE CLOCK IS THE LATEST OF THREE, NOT THE HEARTBEAT ALONE. A watcher that
  # left on this predicate stops writing `watch.heartbeat`, so its `마지막성장`
  # stays a day old for good; read first, as `cc_ledger_growth_at` does, it made
  # a watcher the seat had just started again leave on its first iteration — a
  # row appended since then could not move it, and the seat starts the watcher
  # before the shift that would make anything live. So the ledger's own mtime
  # counts beside the field, and the optional fourth argument — the epoch the
  # caller started watching — counts too: a watcher leaves only after watching
  # this run for T seconds itself, never on a clock a previous watcher left.
  local run_dir="$1" t="${2:-}" ledger="${3:-${LEDGER:-}}" since="${4:-}" n grew v now idle
  [ -n "$t" ] || t="$CC_RUN_IDLE_EXIT_SECONDS"
  case "$t" in ''|*[!0-9]*) return 1 ;; esac
  [ -n "$run_dir" ] && [ -d "$run_dir" ] || return 1
  cc_shift_is_live "$run_dir" && return 1
  n=$(cc_live_stages "$run_dir")
  n=$(( ${n:-0} + $(cc_waiting_fresh_count "$run_dir" "$ledger") ))
  [ "$n" -eq 0 ] 2>/dev/null || return 1
  n=$(cc_open_approvals "$ledger")
  [ "${n:-0}" -eq 0 ] 2>/dev/null || return 1
  n=$(cc_unanswered_halts "$run_dir" "$ledger")
  [ "${n:-0}" -eq 0 ] 2>/dev/null || return 1
  grew=$(cc_ledger_growth_at "$run_dir" "$ledger")
  [ -n "$grew" ] || return 1
  case "$grew" in *[!0-9]*) return 1 ;; esac
  for v in "$(cc_mtime "$ledger")" "$since"; do
    case "$v" in ''|*[!0-9]*) continue ;; esac
    [ "$v" -gt "$grew" ] && grew=$v
  done
  now=$(date -u +%s)
  idle=$((now - grew))
  [ "$idle" -lt 0 ] && idle=0
  [ "$idle" -ge "$t" ]
}

# How many watcher cycles a quiet run goes between two full passes. The watcher
# runs a full pass on every cycle of a working run; on a quiet one it runs one
# every this many cycles, and on the cycles between only when a probe of the
# run directory saw something new. `checks.sh` polls and `feed.sh` re-reads on
# the same multiple. Declared here and nowhere else.
CC_QUIET_PASS_EVERY=4

cc_watch_mode_quiet() {
  # cc_watch_mode_quiet <run-dir> <interval> — succeeds when the watcher's last
  # full pass judged the run quiet and that verdict is fresh. `watch.mode` holds
  # `quiet <epoch>` or `work <epoch>`, rewritten by the watcher every cycle; a
  # missing or unreadable file, any other word, or an epoch older than three of
  # the caller's <interval> is a working run, so a watcher that died or stalled
  # never leaves a companion polling slowly. The time comes from the memory clock
  # when the caller anchored one.
  local run_dir="${1:-}" iv="${2:-}" m="" e="" now
  { read -r m e; } 2>/dev/null < "$run_dir/watch.mode" || :
  [ "$m" = "quiet" ] || return 1
  case "$e" in ''|*[!0-9]*) return 1 ;; esac
  iv=${iv%%.*}
  case "$iv" in ''|*[!0-9]*) iv=1 ;; esac
  [ "$iv" -ge 1 ] || iv=1
  if [ -n "${CC_CLOCK_EPOCH0:-}" ]; then cc_clock_now_into now; else now=$(date -u +%s); fi
  [ $((now - e)) -le $((3 * iv)) ]
}

cc_run_quiet() {
  # cc_run_quiet <run-dir> <ledger> [<live> <approvals> <halts> <idle> <stall>]
  # — succeeds when the run is QUIET: it waits for a person or does no work.
  # No live shift, no live relay, and no live stage or fresh waiter (<live>,
  # their sum); and besides, an open approval (<approvals>), an unanswered halt
  # record (<halts>), or a ledger that has not grown for the stall threshold
  # (<idle> seconds against <stall>). Every other run is a working run.
  #
  # THE VALUES ARE TAKEN WHEN GIVEN. The watcher decides this on each full pass
  # from the counts that pass has already read, so it passes them and nothing
  # is read twice; an argument left empty is read here. With no readable growth
  # clock the ledger is not idle, so such a run is quiet only on an approval or
  # a halt.
  local run_dir="${1:-}" ledger="${2:-}" live="${3:-}" appr="${4:-}" halts="${5:-}" idle="${6:-}" stall="${7:-}" grew v now
  [ -n "$run_dir" ] && [ -d "$run_dir" ] || return 1
  if cc_shift_is_live "$run_dir"; then return 1; fi
  if cc_relay_is_live "$run_dir"; then return 1; fi
  case "$live" in
    ''|*[!0-9]*) live=$(( $(cc_live_stages "$run_dir") + $(cc_waiting_fresh_count "$run_dir" "$ledger") )) ;;
  esac
  [ "$live" -eq 0 ] || return 1
  case "$appr" in ''|*[!0-9]*) appr=$(cc_open_approvals "$ledger") ;; esac
  if [ "${appr:-0}" -gt 0 ] 2>/dev/null; then return 0; fi
  case "$halts" in ''|*[!0-9]*) halts=$(cc_unanswered_halts "$run_dir" "$ledger") ;; esac
  if [ "${halts:-0}" -gt 0 ] 2>/dev/null; then return 0; fi
  case "$stall" in ''|*[!0-9]*) stall=$(cc_effective_stall "$run_dir" || true) ;; esac
  case "$stall" in ''|*[!0-9]*) return 1 ;; esac
  case "$idle" in
    ''|*[!0-9]*)
      grew=$(cc_ledger_growth_at "$run_dir" "$ledger")
      v=$(cc_mtime "$ledger")
      case "$grew" in ''|*[!0-9]*) grew="" ;; esac
      case "$v" in ''|*[!0-9]*) : ;; *) if [ -z "$grew" ] || [ "$v" -gt "$grew" ]; then grew=$v; fi ;; esac
      [ -n "$grew" ] || return 1
      now=$(date -u +%s)
      idle=$((now - grew))
      ;;
  esac
  [ "$idle" -ge "$stall" ]
}

# ---------------------------------------------------------------------------
# THE FLEET'S READING OF ONE RUN — is it alive and what is it waiting for, until
# when may it run, and may it be closed. Admission, closing and display read a
# run through the public functions below (`cc_relay_wait_kind`,
# `cc_run_liveness`, `cc_run_deadline_epoch`, `cc_run_deadline_none`,
# `cc_run_close_verdict`) and through `fleet-census.sh`, which prints them for
# every open run of the host. Two functions write what they read: the fleet run
# marker (`cc_fleet_busy_write_self`) and the launch record
# (`cc_run_launch_write`). A name that begins with `cc__` is internal to them.
#
# `cc_run_state` ANSWERS ANOTHER QUESTION and is not replaced: it carries stall
# and abandon thresholds and names what a screen shows. `cc_run_liveness` takes
# no threshold and never reads the ledger's idle time as evidence, so a quiet run
# with a live process is never dead here.
#
# WHAT IS ALIVE IS JUDGED ONCE, in `cc__run_alive_judge`, which both call; and
# whether a run ended is judged once, in `cc__run_state_front`, which both call
# too. Neither part calls either caller.
#
# THE LEDGER'S CONTENT IS READ ONLY THROUGH THE PREDICATES ABOVE. The functions
# here test that the file is there and readable and pass its path on; none of
# them opens it. `scripts/test-run-liveness.sh` records the predicate calls to
# show that a finished run's ledger is not read, and a read of its own here
# would pass that record unseen.
# ---------------------------------------------------------------------------
cc__readable_file() {
  # cc__readable_file <path> — succeeds for a regular file that can be read.
  [ -n "${1:-}" ] && [ -f "$1" ] && [ -r "$1" ]
}

cc__fleet_busy_dir_into() {
  # cc__fleet_busy_dir_into <var> — the directory of the fleet run markers.
  printf -v "$1" '%s' "${FLEET_PACE_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace}/busy"
}

cc_fleet_busy_write_self() {
  # cc_fleet_busy_write_self <lane> <run-id> [<line>…] — this process's fleet
  # run marker, `busy/<lane>.<pid>`: the pid, its start fingerprint and the run
  # id, one per line, then each further argument on a line of its own. THE
  # FORMAT IS SPELLED ONLY HERE. The lane of a driver no fleet job started is
  # `_direct`, which no account id can equal.
  #
  # The fingerprint is taken under `TZ=UTC0`, as every reader takes it. The file
  # is renamed into place, and the temporary name begins with a dot so that no
  # reader's glob reaches it. Returns 1 when nothing was written.
  local d tmp fp
  [ "$#" -ge 2 ] && [ -n "$1" ] && [ -n "$2" ] || return 1
  cc__fleet_busy_dir_into d
  fp=$(TZ=UTC0 CC__PS_MEMO=0 CC__FP_WIN=0 cc_proc_fingerprint "$$")
  [ -n "$fp" ] || return 1
  mkdir -p "$d" 2>/dev/null || return 1
  tmp=$(mktemp "$d/.tmp.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$$" "$fp" "${@:2}" > "$tmp" 2>/dev/null \
     && mv -f "$tmp" "$d/$1.$$" 2>/dev/null; then return 0; fi
  rm -f "$tmp"
  return 1
}

cc_fleet_busy_is_live() {
  # cc_fleet_busy_is_live <run-dir> — succeeds while a fleet run marker carries
  # this run's id and names a live holder: the evidence that a fixed-graph
  # driver holds the run. A marker's first three lines are the pid, the start
  # fingerprint and the run id (`cc_fleet_busy_write_self`).
  #
  # The fingerprint is taken under `TZ=UTC0` as the writer took it. The
  # process-table memo and the fingerprint window are off for that one question:
  # their text is in the caller's zone.
  local run_dir="${1%/}" name d f pid fp run
  name=${run_dir##*/}
  [ -n "$name" ] || return 1
  cc__fleet_busy_dir_into d
  for f in "$d"/*; do
    [ -f "$f" ] && [ -r "$f" ] || continue
    pid=""; fp=""; run=""
    { IFS= read -r pid; IFS= read -r fp; IFS= read -r run; } 2>/dev/null < "$f" || :
    run=${run//[[:space:]]/}
    [ "$run" = "$name" ] || continue
    pid=${pid//[[:space:]]/}
    if TZ=UTC0 CC__PS_MEMO=0 CC__FP_WIN=0 cc_holder_is_live "$pid" "$fp"; then return 0; fi
  done
  return 1
}

cc__relay_wait_kind_into() {
  # cc__relay_wait_kind_into <kind-var> <field-var> <run-dir> <ledger> — what a
  # live relay waits for, and the `relay.live` field that says so; both empty
  # when no relay is live. A field that is empty or `-` is absent.
  #
  # A RELAY THAT CANNOT BE TOLD APART COUNTS AS WORK (`직접작업`, field `없음`):
  # no field at all, or only `ci=` with a ledger that cannot be read. `defer=`
  # waits for the deadline and is counted as work for the same reason — the
  # reading that keeps the run's place is the safe one.
  local __rw_v
  printf -v "$1" '%s' ""
  printf -v "$2" '%s' ""
  cc_relay_is_live "$3" || return 0
  for __rw_v in stages defer reset resume ci; do
    case "$(cc_relay_field "$3" "$__rw_v")" in ''|-) continue ;; esac
    case "$__rw_v" in
      stages|defer) printf -v "$1" '%s' 직접작업 ;;
      reset|resume) printf -v "$1" '%s' 할당량대기 ;;
      ci)
        cc__readable_file "${4:-}" || continue
        printf -v "$1" '%s' CI대기 ;;
    esac
    printf -v "$2" '%s' "$__rw_v"
    return 0
  done
  printf -v "$1" '%s' 직접작업
  printf -v "$2" '%s' 없음
}

cc_relay_wait_kind() {
  # cc_relay_wait_kind <run-dir> <ledger> — `직접작업`, `할당량대기` or `CI대기`
  # for a live relay, and nothing when no relay is live. Returns 0, or 2 when
  # the arguments are not two.
  [ "$#" -eq 2 ] || return 2
  local __wk_kind __wk_field
  cc__relay_wait_kind_into __wk_kind __wk_field "$1" "$2"
  if [ -n "$__wk_kind" ]; then printf '%s\n' "$__wk_kind"; fi
  return 0
}

cc__rl_set() { CC__RL_VERDICT=$1; CC__RL_BASIS=$2; }

cc__pid_alive() {
  # cc__pid_alive <text> — succeeds when <text>, blanks taken out, is a pid some
  # process holds. Only a positive decimal is one: `kill -0 0` and a negative pid
  # ask about process groups.
  local p="${1//[[:space:]]/}"
  case "$p" in ''|0*|*[!0123456789]*) return 1 ;; esac
  cc_pid_exists "$p"
}

cc__stage_unpaired_live() {
  # cc__stage_unpaired_live <run-dir> <stage> — succeeds when `<stage>.pid` names
  # a live process and neither `<stage>.start` nor `<stage>.pgid` holds anything
  # to identify it by. `cc_stage_is_live` answers no for that record, and the
  # census keeps answering no; here it keeps the run from reading as dead.
  local p
  cc__file_bytes p "$1/$2.start"
  [ -z "${p//[[:space:]]/}" ] || return 1
  cc__file_bytes p "$1/$2.pgid"
  [ -z "${p//[[:space:]]/}" ] || return 1
  cc__file_bytes p "$1/$2.pid"
  cc__pid_alive "$p"
}

cc__record_nofp_live() {
  # cc__record_nofp_live <record> — succeeds when line 1 of a `shift.live` or
  # `relay.live` names a live pid and line 2, its fingerprint, is empty.
  local p="" fp=""
  [ -f "$1" ] && [ -r "$1" ] || return 1
  { IFS= read -r p; IFS= read -r fp; } 2>/dev/null < "$1" || :
  [ -z "${fp//[[:space:]]/}" ] || return 1
  cc__pid_alive "$p"
}

cc__run_alive_judge() {
  # cc__run_alive_judge <run-dir> <ledger or empty> <now or empty> — the part of
  # the verdict that asks what is alive, into CC__RL_VERDICT and CC__RL_BASIS:
  # the first clause that holds, from 스테이지 to 죽음. <ledger> is empty when it
  # cannot be read; an empty <now> is read from `date` by the predicates that
  # need a time.
  #
  # SHARED BY `cc_run_state` AND `cc_run_liveness`, SO IT CALLS NEITHER, nor the
  # state's front part: that is what keeps the two from calling each other in a
  # loop. `scripts/test-run-liveness.sh` records the calls.
  #
  # A RECORD THAT CANNOT BE JUDGED KEEPS THE RUN'S PLACE. A pid with nothing
  # beside it to check its identity against (`:unpaired`) is alive for as long
  # as a process holds that pid. The ledger's idle time is no evidence here.
  local __rl_dir="$1" __rl_led="$2" __rl_now="$3"
  local __rl_f __rl_k __rl_v="" __rl_recs="" __rl_line __rl_fresh=$'\n' __rl_wait="" __rl_kind __rl_field
  local __rl_held=0 __rl_pass

  # 스테이지. One pass per basis, so that the basis does not depend on which key
  # sorts first. A supervisor whose key is a fresh waiter is waiting for an
  # account and is left to 할당량대기; a waiter that stopped refreshing still has
  # a live process behind it and counts here.
  for __rl_f in "$__rl_dir"/*.pid; do
    [ -f "$__rl_f" ] || continue
    __rl_k=${__rl_f##*/}; __rl_k=${__rl_k%.pid}
    case "$__rl_k" in ''|watch|checks) continue ;; esac
    if cc_stage_is_live "$__rl_dir" "$__rl_k"; then cc__rl_set 스테이지 stage; return 0; fi
  done
  # One read of the waiting records: the fresh members answer 할당량대기 and the
  # supervisor test below, and a member that is not fresh has a live holder,
  # which membership already checked by pid and fingerprint.
  for __rl_f in "$__rl_dir"/*.waiting; do
    [ -f "$__rl_f" ] || continue
    __rl_recs=$(cc_waiting_records "$__rl_dir" "$__rl_led" '' "$__rl_now")
    break
  done
  __rl_wait=0
  while [ -n "$__rl_recs" ]; do
    __rl_line=${__rl_recs%%$'\n'*}
    case "$__rl_recs" in *$'\n'*) __rl_recs=${__rl_recs#*$'\n'} ;; *) __rl_recs="" ;; esac
    case "$__rl_line" in
      *$'\t'true) __rl_wait=$((__rl_wait + 1)); __rl_fresh="$__rl_fresh${__rl_line%%$'\t'*}"$'\n' ;;
      *$'\t'false) __rl_held=1 ;;
    esac
  done
  for __rl_f in "$__rl_dir"/*.sup; do
    [ -f "$__rl_f" ] || continue
    __rl_k=${__rl_f##*/}; __rl_k=${__rl_k%.sup}
    case "$__rl_k" in ''|watch|checks) continue ;; esac
    cc_supervisor_is_live "$__rl_dir" "$__rl_k" || continue
    case "$__rl_fresh" in *$'\n'"$__rl_k"$'\n'*) continue ;; esac
    cc__rl_set 스테이지 supervisor; return 0
  done
  # A live pid with nothing beside it to identify it. It may be another process
  # that took the number over, and the reading that keeps the run is the safe
  # one: a run that reads as dead can be closed.
  for __rl_f in "$__rl_dir"/*.pid; do
    [ -f "$__rl_f" ] || continue
    __rl_k=${__rl_f##*/}; __rl_k=${__rl_k%.pid}
    case "$__rl_k" in ''|watch|checks) continue ;; esac
    if cc__stage_unpaired_live "$__rl_dir" "$__rl_k"; then cc__rl_set 스테이지 stage:unpaired; return 0; fi
  done

  # 직접작업 · 할당량대기 · CI대기.
  #
  # THE SHIFT IS READ BEFORE THE RELAY: a launcher whose shift ended writes
  # `relay.live` first and removes `shift.live` after, so in this order one of the
  # two records is there at every moment of that hand-over.
  #
  # BOTH ARE READ TWICE when the first reading finds nothing. A relay that ends
  # hands the run over the other way, so a reading that looked at the shift before
  # the relay launched it, and at the relay after that relay had ended, saw
  # neither. The second pass reads only those two records.
  for __rl_pass in 1 2; do
    if cc_shift_is_live "$__rl_dir"; then cc__rl_set 직접작업 shift.live; return 0; fi
    if cc__record_nofp_live "$__rl_dir/shift.live"; then cc__rl_set 직접작업 shift.live:unpaired; return 0; fi
    # The launcher on lines 3 and 4 holds the run before its shift is up and
    # after it is gone, the reading the gate's launch claim makes.
    if cc_shift_launcher_is_live "$__rl_dir"; then cc__rl_set 직접작업 shift.launcher; return 0; fi
    if [ "$__rl_pass" = 1 ]; then
      if cc_supervised_run_is_live "$__rl_dir"; then cc__rl_set 직접작업 supervised; return 0; fi
      if cc_fleet_busy_is_live "$__rl_dir"; then cc__rl_set 직접작업 busy; return 0; fi
    fi
    cc__relay_wait_kind_into __rl_kind __rl_field "$__rl_dir" "$__rl_led"
    if [ "$__rl_kind" = 직접작업 ]; then cc__rl_set 직접작업 "relay:$__rl_field"; return 0; fi
    if cc__record_nofp_live "$__rl_dir/relay.live"; then cc__rl_set 직접작업 relay:unpaired; return 0; fi
    if [ "$__rl_pass" = 1 ]; then
      # A waiter that stopped refreshing while its holder lives. The records
      # above leave out a marker with no fingerprint, which is read here.
      if [ "$__rl_held" = 0 ]; then
        for __rl_f in "$__rl_dir"/*.waiting; do
          [ -f "$__rl_f" ] || continue
          cc_waiting_field_into __rl_v "$__rl_f" '지문'
          [ -z "$__rl_v" ] || continue
          cc_waiting_field_into __rl_v "$__rl_f" '보유자'
          if cc__pid_alive "$__rl_v"; then __rl_held=1; break; fi
        done
      fi
      if [ "$__rl_held" = 1 ]; then cc__rl_set 직접작업 waiting:holder; return 0; fi
      if [ "$__rl_wait" -gt 0 ]; then cc__rl_set 할당량대기 waiting; return 0; fi
      if cc_failover_waiting_now "$__rl_led" "$__rl_now"; then cc__rl_set 할당량대기 failover; return 0; fi
    fi
    if [ -n "$__rl_kind" ]; then cc__rl_set "$__rl_kind" "relay:$__rl_field"; return 0; fi
  done

  # Nothing is alive from here on, and only the ledger can say whether the run
  # waits for a person.
  if [ -z "$__rl_led" ]; then cc__rl_set 불명 원장없음; return 0; fi
  cc_open_approvals_into __rl_v "$__rl_led"
  if [ "${__rl_v:-0}" -gt 0 ]; then cc__rl_set 사람대기 "승인:$__rl_v"; return 0; fi
  __rl_v=$(cc_unanswered_halts "$__rl_dir" "$__rl_led")
  if [ "${__rl_v:-0}" -gt 0 ]; then cc__rl_set 사람대기 "정지기록:$__rl_v"; return 0; fi
  cc__rl_set 죽음 없음
}

cc__run_liveness_judge() {
  # cc__run_liveness_judge <run-dir> <ledger or empty> <now> — the verdict and
  # its basis: 종단 first, then `cc__run_alive_judge`. <ledger> is empty when it
  # cannot be read.
  local __rl_dir="$1" __rl_led="$2" __rl_now="$3"

  # An empty `done` ends nothing, and the state's front part takes its `done`
  # branch for it, so the ledger-derived end is asked only with no `done` at all.
  if [ -s "$__rl_dir/done" ]; then cc__rl_set 종단 'done'; return 0; fi
  if [ -n "$__rl_led" ] && [ ! -e "$__rl_dir/done" ] && ! cc_run_ends_on_done "$__rl_dir"; then
    cc__run_state_front "$__rl_dir" "$__rl_led"
    if [ "$CC__RSF_TOKEN" = 종단 ]; then cc__rl_set 종단 원장종단; return 0; fi
  fi
  cc__run_alive_judge "$__rl_dir" "$__rl_led" "$__rl_now"
}

cc__run_liveness_eval() {
  # cc__run_liveness_eval <run-dir> <ledger> <now> — `cc_run_liveness`'s three
  # fields, into CC__RL_VERDICT, CC__RL_BASIS and CC__RL_IDLE.
  local __re_led="" __re_idle=""
  if cc__readable_file "$2"; then __re_led=$2; fi
  cc__run_liveness_judge "$1" "$__re_led" "$3"
  CC__RL_IDLE="-"
  [ "${CC_RL_NO_IDLE:-0}" != 1 ] || return 0
  # A finished run's ledger is not opened; its age is the file's own.
  cc_run_idle_seconds_into __re_idle "$1" "$__re_led" "$3"
  CC__RL_IDLE=${__re_idle:--}
}

cc__fleet_now_into() {
  # cc__fleet_now_into <var> [<now>] — <now> as a plain decimal, or one `date`
  # when it was not given at all. Fails when the value, given or printed by
  # `date`, is not a decimal integer, the empty string included: a time that is
  # not a number would pass every later comparison as a passed deadline.
  local __fn_v
  if [ "$#" -lt 2 ]; then __fn_v=$(date -u +%s 2>/dev/null) || return 1; else __fn_v=$2; fi
  case "$__fn_v" in ''|*[!0123456789]*) return 1 ;; esac
  printf -v "$1" '%s' "$((10#$__fn_v))"
}

cc_run_liveness() {
  # cc_run_liveness <run-dir> <ledger> [<now>] — one line,
  # `<verdict>\t<basis>\t<idle seconds>\n`. Returns 0, or 2 on a wrong argument:
  # not two or three of them, a <run-dir> that is not a directory, a <now> that
  # is not a decimal integer. Without <now>, a clock that does not print a
  # decimal integer returns 2 too, with nothing printed. An empty or unreadable
  # <ledger> is not an error; it is a ledger that could not be read.
  #
  # The verdict is the first of these that holds:
  #
  #   종단        `done` is not empty, or a run without `ends-on-done` whose
  #               ledger says it ended
  #   스테이지    a live stage, a live stage supervisor that is not waiting for
  #               an account, or a live stage pid with no record to identify it
  #               by (`stage:unpaired`)
  #   직접작업    a routing shift or its launcher (`shift.launcher`), a detached
  #               supervised run, a fixed-graph driver, a relay that waits for
  #               work, a live pid in a shift or relay record without a
  #               fingerprint (`shift.live:unpaired`, `relay:unpaired`), or an
  #               account waiter that stopped refreshing while its holder lives
  #               (`waiting:holder`)
  #   할당량대기  a fresh account waiter, an account failover whose resume time
  #               is ahead, or a relay that waits for a reset
  #   CI대기      a relay that waits for CI
  #   불명        nothing is alive and the ledger cannot be read
  #   사람대기    an open approval or an unanswered halt record
  #   죽음        none of these
  #
  # The basis is one word naming the evidence. The idle seconds are how long ago
  # the ledger last grew, or `-`; they are shown and never judged on. A caller
  # that reads the verdict alone sets `CC_RL_NO_IDLE=1` for the call, and that
  # field is then `-` without a read of the file's time.
  [ "$#" -ge 2 ] && [ "$#" -le 3 ] || return 2
  local __lv_dir="$1" __lv_led="$2" __lv_now
  [ -n "$__lv_dir" ] && [ -d "$__lv_dir" ] || return 2
  shift 2
  cc__fleet_now_into __lv_now "$@" || return 2
  cc__run_liveness_eval "$__lv_dir" "$__lv_led" "$__lv_now"
  printf '%s\t%s\t%s\n' "$CC__RL_VERDICT" "$CC__RL_BASIS" "$CC__RL_IDLE"
}

cc__manifest_deadline_into() {
  # cc__manifest_deadline_into <var> <manifest> — the value of the first
  # `**벽시계 마감**: ` line of the manifest's `## 인가` section, or empty: the
  # rule of `manifest_field` in `run.sh`, which this file does not source. The
  # lines are read by the shell itself: the gate asks this on every call, and it
  # forks nothing.
  local __md_l="" __md_in=0 __md_v=""
  while IFS= read -r __md_l || [ -n "$__md_l" ]; do
    case "$__md_l" in
      '## 인가') __md_in=1 ;;
      '## '*) [ "$__md_in" = 0 ] || break ;;
      '**벽시계 마감**: '*)
        [ "$__md_in" = 1 ] || continue
        __md_v=${__md_l#'**벽시계 마감**: '}; break ;;
    esac
  done 2>/dev/null < "$2"
  printf -v "$1" '%s' "$__md_v"
}

cc__launch_shift_into() {
  # cc__launch_shift_into <var> <launch file> — the `shift_s` of a launch record,
  # or failure when the file is not exactly these five lines, in order and each
  # ended by a newline:
  #
  #   schema=cc-run-launch v1
  #   authorized_at=<YYYY-MM-DDTHH:MM:SSZ>
  #   launched_at=<YYYY-MM-DDTHH:MM:SSZ>
  #   shift_s=<seconds>
  #   class=<급함|사람|무인>
  #
  # A half-written file fails on its missing last newline. Whether `shift_s` is
  # the difference of the two times is the writer's rule and is not checked.
  local __ls_l="" __ls_n=0 __ls_s="" __ls_e
  cc__readable_file "$2" || return 1
  while IFS= read -r __ls_l; do
    __ls_n=$((__ls_n + 1))
    case "$__ls_n:$__ls_l" in
      '1:schema=cc-run-launch v1') ;;
      2:authorized_at=[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z|\
      3:launched_at=[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z)
        cc_iso_to_epoch_into __ls_e "${__ls_l#*=}"
        [ -n "$__ls_e" ] || return 1 ;;
      4:shift_s=*)
        __ls_s=${__ls_l#shift_s=}
        case "$__ls_s" in ''|*[!0123456789]*|0?*|???????????*) return 1 ;; esac ;;
      5:class=급함|5:class=사람|5:class=무인) ;;
      *) return 1 ;;
    esac
    __ls_l=""
  done 2>/dev/null < "$2"
  [ -z "$__ls_l" ] && [ "$__ls_n" -eq 5 ] || return 1
  printf -v "$1" '%s' "$__ls_s"
}

cc__iso_instant_into() {
  # cc__iso_instant_into <var> <iso> — epoch seconds of a `YYYY-MM-DDTHH:MM:SS`
  # stamp that ends in `Z` or `±HH:MM`. Fails on every other text. THE RULE IS
  # `deadline_instant`'s in `run.sh`: the wall-clock part must render back to
  # itself, which refuses `T24:00:00`, month 13 and `09-31` alike, and an offset
  # has at most 59 minutes and lies within ±14:00.
  local __ii_e __ii_b __ii_z __ii_o=0
  case "$2" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ;;
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9][+-][0-9][0-9]:[0-9][0-9]) ;;
    *) return 1 ;;
  esac
  cc_iso_to_epoch_into __ii_e "${2:0:19}Z"
  [ -n "$__ii_e" ] || return 1
  cc_epoch_to_iso_into __ii_b "$__ii_e"
  [ "$__ii_b" = "${2:0:19}Z" ] || return 1
  __ii_z=${2:19}
  if [ "$__ii_z" != Z ]; then
    [ "$((10#${__ii_z:4:2}))" -le 59 ] || return 1
    __ii_o=$(( 10#${__ii_z:1:2} * 3600 + 10#${__ii_z:4:2} * 60 ))
    [ "$__ii_o" -le 50400 ] || return 1
    case "$__ii_z" in +*) __ii_o=$((0 - __ii_o)) ;; esac
  fi
  printf -v "$1" '%s' "$((__ii_e + __ii_o))"
}

cc_run_deadline_none() {
  # cc_run_deadline_none <manifest> — succeeds when the manifest names no
  # deadline: `없음`, `(없음)`, an empty value or no line at all. Returns 1 for
  # every other manifest, one that cannot be read included, and 2 when the
  # argument is not one. A caller whose `cc_run_deadline_epoch` returned 1 asks
  # this to tell "no deadline" from "a deadline that does not read".
  [ "$#" -eq 1 ] || return 2
  local __dn_dl
  cc__readable_file "$1" || return 1
  cc__manifest_deadline_into __dn_dl "$1"
  case "$__dn_dl" in ''|없음|'(없음)') return 0 ;; esac
  return 1
}

cc_run_deadline_epoch() {
  # cc_run_deadline_epoch <run-dir> <manifest> — the run's effective deadline as
  # epoch seconds: the manifest's `벽시계 마감`, plus the `shift_s` of the run's
  # `launch` record when there is one, so the time a run waited to be launched
  # is not taken from it. The gate and the driver judge the deadline by this
  # reading (`gate_deadline_epoch_into`, `deadline_epoch_into`).
  #
  # Returns 0 when it printed, 1 with nothing printed when the manifest's
  # deadline does not read (`없음` included) or `launch` is there and is not in
  # its form, and 2 when the arguments are not two or <run-dir> is not a
  # directory.
  [ "$#" -eq 2 ] || return 2
  [ -n "$1" ] && [ -d "$1" ] || return 2
  local __de_v
  cc_run_deadline_epoch_into __de_v "$1" "$2" || return 1
  printf '%s\n' "$__de_v"
}

cc_run_deadline_epoch_into() {
  # cc_run_deadline_epoch_into <var> <run-dir> <manifest> —
  # `cc_run_deadline_epoch`, set into <var>, for a caller that may ask before
  # its run has a directory: an empty <run-dir>, or one that is not there, is a
  # run without `launch`. Returns 1 when the deadline does not read.
  local __di_dl __di_ep __di_shift=0
  cc__readable_file "$3" || return 1
  cc__manifest_deadline_into __di_dl "$3"
  cc__iso_instant_into __di_ep "$__di_dl" || return 1
  if [ -n "$2" ] && { [ -e "$2/launch" ] || [ -L "$2/launch" ]; }; then
    cc__launch_shift_into __di_shift "$2/launch" || return 1
  fi
  printf -v "$1" '%s' "$((__di_ep + __di_shift))"
}

cc__launch_class_into() {
  # cc__launch_class_into <var> <manifest> — the class of a launch nobody named
  # one for: `급함` when the manifest's `## 인가` section carries a `급한 런`
  # row, else `사람`.
  local __lc_u=""
  if cc__readable_file "$2"; then
    __lc_u=$(LC_ALL=C awk '
      $0 == "## 인가" { inb = 1; next }
      inb && /^## / { exit }
      inb && index($0, "- `급한 런`") == 1 { print 1; exit }
    ' "$2" 2>/dev/null) || __lc_u=""
  fi
  if [ -n "$__lc_u" ]; then printf -v "$1" '%s' 급함; else printf -v "$1" '%s' 사람; fi
}

cc_run_launch_write() {
  # cc_run_launch_write <run-dir> <run-id> <manifest> — the run's `launch`
  # record, in the form `cc__launch_shift_into` reads. A record that is there
  # stays as it is. THE CALLER IS THE CALL THAT MADE THE RUN DIRECTORY, right
  # after it, and no other: a record written into an older run would move that
  # run's deadline.
  #
  # The launcher hands over when the run was authorized and its class in
  # `CC_RUN_LAUNCH_AUTHORIZED_AT` and `CC_RUN_LAUNCH_CLASS`. Both are read only
  # when `CC_RUN_LAUNCH_RUN_ID` is this run's id, so values inherited from
  # another run's launch say nothing here. The class `없음` is a run that carries
  # no launch record. A time that was not handed over or does not read is the
  # launch time itself, which leaves the deadline where the manifest put it.
  #
  # Returns 0 when the record is there or is not to be written, 1 when it could
  # not be written, 2 on a wrong argument.
  [ "$#" -eq 3 ] && [ -n "$1" ] && [ -d "$1" ] && [ -n "$2" ] || return 2
  local __lw_d=$1 __lw_f="$1/launch" __lw_at="" __lw_cls="" __lw_now __lw_au="" __lw_s __lw_t __lw_ia __lw_il
  if [ -e "$__lw_f" ] || [ -L "$__lw_f" ]; then return 0; fi
  if [ "${CC_RUN_LAUNCH_RUN_ID:-}" = "$2" ]; then
    __lw_at=${CC_RUN_LAUNCH_AUTHORIZED_AT:-}
    __lw_cls=${CC_RUN_LAUNCH_CLASS:-}
  fi
  case "$__lw_cls" in
    없음) return 0 ;;
    급함|사람|무인) ;;
    *) cc__launch_class_into __lw_cls "$3" ;;
  esac
  cc__fleet_now_into __lw_now || return 1
  # A backlog record may spell the time with a fraction or an offset without a
  # colon, as `fleet_iso_epoch` accepts it.
  case "$__lw_at" in
    ???????????????????.[0-9]*)
      __lw_t=${__lw_at:20}
      while :; do case "$__lw_t" in [0-9]*) __lw_t=${__lw_t#?} ;; *) break ;; esac; done
      __lw_at="${__lw_at:0:19}$__lw_t" ;;
  esac
  case "$__lw_at" in
    ???????????????????[+-][0-9][0-9][0-9][0-9]) __lw_at="${__lw_at:0:22}:${__lw_at:22}" ;;
  esac
  cc__iso_instant_into __lw_au "$__lw_at" || __lw_au=$__lw_now
  __lw_s=$((__lw_now - __lw_au))
  if [ "$__lw_s" -lt 0 ]; then __lw_s=0; fi
  cc_epoch_to_iso_into __lw_ia "$__lw_au"
  cc_epoch_to_iso_into __lw_il "$__lw_now"
  [ -n "$__lw_ia" ] && [ -n "$__lw_il" ] || return 1
  __lw_t=$(mktemp "$__lw_d/.launch.XXXXXX" 2>/dev/null) || return 1
  if printf 'schema=cc-run-launch v1\nauthorized_at=%s\nlaunched_at=%s\nshift_s=%s\nclass=%s\n' \
       "$__lw_ia" "$__lw_il" "$__lw_s" "$__lw_cls" > "$__lw_t" 2>/dev/null; then
    mv -n "$__lw_t" "$__lw_f" 2>/dev/null || :
  fi
  rm -f "$__lw_t"
  [ -e "$__lw_f" ]
}

cc__close_verdict_from() {
  # cc__close_verdict_from <verdict> <basis> <run-dir> <ledger> <manifest> <now>
  # <deadline-rc> <deadline> — `cc_run_close_verdict`'s token, from a liveness
  # verdict and a deadline the caller already has.
  #
  # THE APPROVALS AND THE HALT RECORDS ARE READ AGAIN, so a fault in the liveness
  # verdict cannot turn a run that waits for a person into `닫음`. And `닫음`
  # needs the verdict `죽음`: when a run judged `사람대기` was answered between
  # the two readings, the token stays the wait the verdict's basis names, and the
  # next call reads the run again.
  local __cv_v="$1" __cv_b="$2" __cv_n
  if [ "$__cv_v" = 종단 ]; then printf '종단\n'; return 0; fi
  if ! cc__readable_file "$5" || [ "$7" != 0 ] || [ "$__cv_v" = 불명 ]; then
    printf '판독불가\n'; return 0
  fi
  # Closing is hard to take back, so a time that is not a number closes nothing.
  case "$6" in ''|*[!0123456789]*) printf '판독불가\n'; return 0 ;; esac
  case "$8" in ''|*[!0123456789]*) printf '판독불가\n'; return 0 ;; esac
  if [ "$6" -le "$8" ]; then printf '마감전\n'; return 0; fi
  case "$__cv_v" in 스테이지|직접작업|할당량대기|CI대기) printf '살아있음\n'; return 0 ;; esac
  __cv_n=$(cc_open_approvals "$4")
  if [ "${__cv_n:-0}" -gt 0 ]; then printf '승인대기\n'; return 0; fi
  __cv_n=$(cc_unanswered_halts "$3" "$4")
  if [ "${__cv_n:-0}" -gt 0 ]; then printf '정지기록대기\n'; return 0; fi
  case "$__cv_v:$__cv_b" in
    죽음:*) printf '닫음\n' ;;
    사람대기:승인:*) printf '승인대기\n' ;;
    사람대기:정지기록:*) printf '정지기록대기\n' ;;
    *) printf '판독불가\n' ;;
  esac
}

cc_run_close_verdict() {
  # cc_run_close_verdict <run-dir> <ledger> <manifest> [<now>] — may the run be
  # closed as abandoned. One token, the first that holds:
  #
  #   종단          the liveness verdict is 종단
  #   판독불가      the manifest or its deadline does not read, a time is not a
  #                 number, or the liveness verdict is 불명
  #   마감전        <now> is not past the effective deadline
  #   살아있음      a stage, work, or a wait for an account or CI is alive
  #   승인대기      an approval is open
  #   정지기록대기  a halt record is unanswered
  #   닫음          none of these
  #
  # Returns 0, or 2 on a wrong argument, judged as `cc_run_liveness` judges it.
  [ "$#" -ge 3 ] && [ "$#" -le 4 ] || return 2
  local __cr_dir="$1" __cr_led="$2" __cr_man="$3" __cr_now __cr_dl __cr_rc=0
  [ -n "$__cr_dir" ] && [ -d "$__cr_dir" ] || return 2
  shift 3
  cc__fleet_now_into __cr_now "$@" || return 2
  cc__run_liveness_eval "$__cr_dir" "$__cr_led" "$__cr_now"
  __cr_dl=$(cc_run_deadline_epoch "$__cr_dir" "$__cr_man") || __cr_rc=$?
  cc__close_verdict_from "$CC__RL_VERDICT" "$CC__RL_BASIS" "$__cr_dir" "$__cr_led" "$__cr_man" \
    "$__cr_now" "$__cr_rc" "$__cr_dl"
}
