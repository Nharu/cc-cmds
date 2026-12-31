#!/usr/bin/env bash
#
# successor.sh — the judgment of a follow-up run for a run that ended, and the
# one record of it.
#
# A run whose manifest carries a `재킥오프` consent row may be carried on by a
# follow-up run when it ends. Who judges depends on whether a seat is there: a
# live seat judges in the return of the gate call that ended the run, and the
# host tick (`fleet.sh dispatch`) judges a run that ended with no seat, or one
# the host started. Either way the judgment lands here, as one record per
# source run, so a run that ended and was never judged can be told from one
# that was.
#
# THIS PROGRAM IS THE ONLY WRITER OF THE RECORDS. Every other component reads
# them through `report` and `pending`, or reads the files. The contract the
# later tickets rely on:
#
#   - who judges: the seat for a run whose seat is alive, the host tick for a
#     run with no seat or one the host started; a person takes any judgment
#     over with "다시 <런 id>";
#   - what remains: one `successor/<source run id>/record.json` per source run,
#     whose `상태` is one of four values; an ended run with no record is a
#     missed judgment;
#   - one follow-up only: `commit.<n>`. A new path that writes a follow-up
#     manifest takes that marker first;
#   - adding values or fields is allowed; changing what a value means raises
#     `schema`.
#
# FILES, under `<pace root>/successor/` (`FLEET_PACE_ROOT`, else
# `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace`) — not under the run
# directory, which is reclaimed while the judgment has to stay readable:
#
#   applied-at              when this program first ran (UTC ISO), made once, by
#                           any command but `report` and `followup`
#   last-scan               when the last `scan` ended (UTC ISO)
#   scan.lock/owner         the one `scan` running on this host: `<pid> <지문>`
#   <source>/record.json    the record (schema `cc-successor v1`)
#   <source>/claim.<n>      the n-th claim: 행위자, 세션, pid, 지문, 시각
#   <source>/release.<n>    the n-th claim given back
#   <source>/commit.<n>     the right to write the follow-up manifest
#   <source>/asked          a copy of the answers a person gave the seat
#   <source>/session.log    the headless judgment session's output
#   <source>/session.launches  one line per headless session started
#                           (session id, UTC ISO); the host starts no third
#   <source>/start.launches  one line per time the host started a follow-up run
#                           (UTC ISO, follow-up id); written by `fleet.sh`,
#                           which starts each follow-up at most twice
#   <source>/ended          the follow-up id the host saw end; written by
#                           `fleet.sh`, and read once that run's directory is
#                           reclaimed
#   <source>/last-try       when `scan` last began to judge the source (UTC ISO)
#   <source>/error         the one-line cause of a claim or marker that could
#                           not be made for an environment reason
#
# and one file in the source run's own directory, which goes when the run does:
#
#   log/successor-scan.skip  what `scan` read to decide that it has nothing to do
#                           for this run: `<크기> <수정 시각>\t<경로>` per file,
#                           `없음\t<경로>` for one that was not there. While
#                           every line still holds, `scan` does not read the run.
#                           It stands in `log/` because the gate picks the run
#                           directories to reclaim by their own modification
#                           time, which a file made beside `done` would renew. A
#                           run with no `log/` has none and is judged every time.
#
# A CLAIM IS A HARD LINK THAT ONLY EVER COUNTS UP. The largest claim is free
# when it was released or its holder is not alive; a full temp file is then
# linked to the next number. The one link that succeeds holds it. A link that
# fails beside an existing file lost (exit 3); one that fails with no file there
# is an environment error (the cause goes to `error`, exit 4). No claim file is
# removed or overwritten, so two takers that both saw a dead claim cannot both
# win. Every record write first checks that the largest claim is still this
# caller's and not released. `commit.<n>` is made and told apart the same way.
#
# A PERSON MAY TAKE OVER A CLAIM THAT READS AS ALIVE. A session's snapshot
# outlives the session until the next boot, so a seat that is gone can still read
# as alive. `judge --actor 사람 --take-over` links the next number over an
# unreleased claim of a seat or a person, and the holder it replaced has every
# later write refused. A host's claim is never taken over: its liveness is a
# process identity, and its session ends within the hour.
#
# STARTED MEANS A `교대 기동` ROW. Whether a follow-up ever started is read from
# its own ledger; `기동=예` and a `ledger-path` only show that a start was
# prepared. A ledger that exists and cannot be read counts as started.
#
# LIVENESS. A host claim is alive while its pid is the process whose start
# fingerprint it recorded (`cc_holder_is_live`); a seat's or a person's claim is
# alive while the one session it names has a live status snapshot, by the seat
# rule below. A claim that cannot be read counts as alive. A run's seat is alive
# when the run directory has no `host-started` and a session of its
# `session-lineage` has a live snapshot: `<spool>/status/<safe sid>.json` whose
# `last_activity_ms` is after this boot, the rule `SeatTable` of
# `dashboard_read.py` reads. A spool root that cannot be read is `미상`, and an
# unknown seat opens nothing.
#
# The prohibition lines are the re-kickoff helper's: `judge` runs its `judge`
# mode from the source manifest's base and records what it prints. That helper
# writes nothing; the record is written here.
#
# Usage
#
#   successor.sh judge   --source <id> --base <base> --actor <좌석|호스트|사람> [--asked <파일>]
#                        [--take-over]   (--actor 사람 only)
#   successor.sh await   --source <id> --base <base> --timeout <초>
#   successor.sh hold    --source <id> --base <base>
#   successor.sh decline --source <id> --ground <파일>
#   successor.sh ask     --source <id> --question <파일>
#   successor.sh release --source <id>
#   successor.sh commit  --source <id> --successor <새 id>
#   successor.sh opened  --source <id> --ground <파일>
#   successor.sh started --source <id> --successor <기동한 후속 id>
#   successor.sh scan
#   successor.sh session --source <id>
#   successor.sh report  <원장> <런 id>
#   successor.sh pending --base <base>
#   successor.sh followup --source <id> [--base <base>]
#
# `followup` prints `<next follow-up><TAB><last run>` along the follow-ups that
# started, and nothing when none did; it exits 0 either way and writes nothing.
#
# Every writer command but `judge` and `scan` also takes `--actor`; without it
# the actor is the one of the caller's own live claim, else `호스트` when no
# `CLAUDE_CODE_SESSION_ID` is set and `좌석` when one is.
#
# Exit codes: 0 done; 1 no judgment (the helper's output could not be read, the
# record is in a state this actor does not move or has a `schema` this program
# does not know, nothing to record); 2 usage;
# 3 another holder has the claim or the marker; 4 an environment error.

set -uo pipefail

SC_PROG=successor.sh
SC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SC_REKICK="$SC_DIR/rekick.sh"

# shellcheck source=liveness.sh
. "$SC_DIR/liveness.sh" || { printf '%s: liveness.sh 를 소싱하지 못했다\n' "$SC_PROG" >&2; exit 4; }

SC_SCHEMA='cc-successor v1'
SC_PACE_ROOT="${FLEET_PACE_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace}"
SC_ROOT="$SC_PACE_ROOT/successor"
SC_RUN_ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run"
SC_OFF="$SC_PACE_ROOT/successor.off"
SC_MISS_SECONDS=600          # a run ended this long with no judgment is a missed one
SC_SETTLE_CAP_SECONDS=7200   # an unsettled end stays `종료 정착` this long after `done`
SC_CUT_SETTLE_SECONDS=1200   # a `종료 정착` wait not refreshed this long is cut
SC_CUT_FLOOR_SECONDS=4200    # a `시작 하한` wait, from the later of its time and its refresh
SC_CUT_SESSION_SECONDS=86400 # a `세션 판단` wait
SC_PENDING_DAYS=14
SC_PENDING_MAX=5
SC_LAUNCH_MAX=2              # headless sessions per source
SC_SCAN_JUDGE_MAX=${SUCCESSOR_SCAN_JUDGE_MAX:-8}   # `rekick.sh judge` calls in one scan
SC_SCAN_SECONDS=${SUCCESSOR_SCAN_SECONDS:-600}     # a scan this old starts no new run
SC_SCAN_INTERVAL=120         # a scan ended this lately is not repeated: `fleet.sh`'s dispatch interval
SC_SCAN_LOCK="$SC_ROOT/scan.lock"
SC_SCAN_LOCK_GRACE=10        # a lock with no owner line this old is a dead taker's
SC_SCAN_LOCKED=""
SC_SKIP_FILE=log/successor-scan.skip
SC_SKIP_BATCH=200            # runs whose files one `stat` measures
SC_SKIP_SETTLE_SECONDS=2     # a file changed this shortly before the scan is not recorded
SC_RK_CALLS=0               # `rekick.sh judge` calls this process made
SC_SESSION_SECONDS=${SUCCESSOR_SESSION_SECONDS:-3600}
SC_KILL_GRACE_SECONDS=${SUCCESSOR_KILL_GRACE_SECONDS:-30}
TAB=$(printf '\t')

sc_usage() { printf '%s: %s\n' "$SC_PROG" "$1" >&2; exit 2; }
sc_log()   { printf '%s: %s\n' "$SC_PROG" "$1" >&2; }
sc_now()   { printf '%s' "${SUCCESSOR_NOW_EPOCH:-$(date -u +%s)}"; }
sc_iso()   { jq -rn --argjson e "$1" '$e | todate'; }
sc_epoch() { jq -rn --arg s "$1" '$s | fromdateiso8601' 2>/dev/null; }

# ---------------------------------------------------------------------------
# Paths of a source run.
# ---------------------------------------------------------------------------

sc_paths() {
  # sc_paths <source id> <base> — SC_SRC, SC_BASE, SC_LEDGER, SC_MAN, SC_RD, SC_D.
  SC_SRC="$1"; SC_BASE="${2%/}"
  SC_LEDGER="$SC_BASE/docs/pipeline-run/$SC_SRC.md"
  SC_MAN="$SC_BASE/docs/pipeline-run/$SC_SRC.plan.md"
  SC_RD="$SC_RUN_ROOT/$SC_SRC"
  SC_D="$SC_ROOT/$SC_SRC"
}

sc_base_of_ledger() {
  # sc_base_of_ledger <ledger path> — `<base>` of `<base>/docs/pipeline-run/<id>.md`.
  local l="$1"
  case "$l" in */docs/pipeline-run/*.md) printf '%s' "${l%/docs/pipeline-run/*}" ;; *) return 1 ;; esac
}

sc_paths_from_record() {
  # sc_paths_from_record <source id> — the paths the record holds; fails without one.
  local f="$SC_ROOT/$1/record.json" b
  [ -f "$f" ] || return 1
  b=$(jq -r '.["베이스"] // empty' "$f" 2>/dev/null)
  [ -n "$b" ] || return 1
  sc_paths "$1" "$b"
}

sc_valid_id() {
  case "$1" in ''|*/*|.|..|*[!A-Za-z0-9._-]*) return 1 ;; esac
  return 0
}

# ---------------------------------------------------------------------------
# The application time.
# ---------------------------------------------------------------------------

sc_applied() {
  # sc_applied — make `applied-at` once; the first thing every command but
  # `report` and `followup` does. A time that could not be made leaves no file:
  # an empty one would never be made again.
  local f="$SC_ROOT/applied-at" t v
  [ -f "$f" ] && return 0
  v=$(sc_iso "$(sc_now)" 2>/dev/null)
  [ -n "$v" ] || return 0
  mkdir -p "$SC_ROOT" 2>/dev/null || return 0
  t="$SC_ROOT/.applied-at.$$"
  printf '%s\n' "$v" > "$t" 2>/dev/null || { rm -f "$t"; return 0; }
  ln "$t" "$f" 2>/dev/null || true
  rm -f "$t"
}

sc_applied_epoch() {
  local v
  v=$(sed -n '1p' "$SC_ROOT/applied-at" 2>/dev/null)
  [ -n "$v" ] || return 1
  sc_epoch "$v"
}

sc_done_epoch() {
  # sc_done_epoch <run dir> — the leading UTC ISO time of `done`'s first line,
  # else the file's modification time.
  local f="$1/done" first iso
  [ -e "$f" ] || return 1
  first=$(sed -n '1p' "$f" 2>/dev/null)
  iso=$(printf '%s' "$first" | grep -oE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z' || true)
  if [ -n "$iso" ]; then sc_epoch "$iso"; return 0; fi
  cc_mtime "$f"
}

sc_consented() {
  # sc_consented <manifest> — the manifest carries a `재킥오프` consent row.
  grep -qE '^- `재킥오프`' "$1" 2>/dev/null
}

sc_knows_record() {
  # sc_knows_record <run dir> — the run's pinned plugin copy carries this
  # program. A run started by an older version has a seat that judges without
  # leaving a record.
  [ -e "$1/plugin/cc-cmds/orchestrator/successor.sh" ]
}

sc_line_count() {
  # sc_line_count <file> — its lines, 0 without one.
  [ -f "$1" ] || { printf '0'; return 0; }
  awk 'END { printf "%d", NR }' "$1" 2>/dev/null
}

sc_start_count() {
  # sc_start_count <source id> <follow-up id> — how many times the host started
  # that follow-up of the source. A follow-up opened after it has its own count.
  local f="$SC_ROOT/$1/start.launches"
  [ -f "$f" ] || { printf '0'; return 0; }
  awk -F '\t' -v id="$2" '$2 == id { n++ } END { printf "%d", n }' "$f" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Whether a follow-up ever started.
# ---------------------------------------------------------------------------

sc_followup_ledger() {
  # sc_followup_ledger <base> <follow-up id> — where that run's ledger is: the
  # file its run directory names, else beside the main worktree of the
  # manifest's `origin-worktree`, else in that worktree, else under the base —
  # the last too when that worktree is gone and nothing can be asked of it.
  local base="$1" id="$2" wt lb="" led
  led=$(sed -n '1p' "$SC_RUN_ROOT/$id/ledger-path" 2>/dev/null)
  if [ -n "$led" ] && [ -e "$led" ]; then printf '%s' "$led"; return 0; fi
  wt=$(sed -n 's/.*[[:space:];]origin-worktree=\([^;]*\);*.*/\1/p' \
    "$base/docs/pipeline-run/$id.plan.md" 2>/dev/null | sed -n '1p' | sed 's/[[:space:]]*$//')
  [ -d "$wt" ] || wt=""
  if [ -n "$wt" ]; then
    lb=$( cd "$wt" 2>/dev/null && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null )
    [ -z "$lb" ] || lb=$(dirname "$lb")
  fi
  printf '%s/docs/pipeline-run/%s.md' "${lb:-${wt:-$base}}" "$id"
}

sc_successor_started() {
  # sc_successor_started <base> <follow-up id> — its ledger holds a
  # `교대 기동` row. No ledger is a run never started; one that is there and
  # cannot be read counts as started.
  local led rc=0
  [ -n "$2" ] || return 1
  led=$(sc_followup_ledger "$1" "$2")
  [ -e "$led" ] || return 1
  grep -q '^- `교대 기동` ' "$led" 2>/dev/null || rc=$?
  [ "$rc" != "1" ]
}

sc_started_followup() {
  # sc_started_followup <record dir> <base> — print the first commit marker's
  # follow-up that started; 1 when none did.
  local f s
  for f in "$1"/commit.*; do
    [ -e "$f" ] || continue
    s=$(sc_field "$f" 후속)
    if sc_successor_started "$2" "$s"; then printf '%s' "$s"; return 0; fi
  done
  return 1
}

sc_followup_chain() {
  # sc_followup_chain <run id> <base> — `<next follow-up><TAB><last run>` along
  # the started follow-ups of that run, 1 when none started. A run already seen
  # ends the walk. The base of each follow-up is the one its own record holds,
  # else the one its `ledger-path` names, else the one before it.
  local id="$1" base="${2%/}" next="" s b seen=" $1 "
  while s=$(sc_started_followup "$SC_ROOT/$id" "$base"); do
    sc_valid_id "$s" || break
    case "$seen" in *" $s "*) break ;; esac
    seen="$seen$s "; id=$s
    [ -n "$next" ] || next=$s
    b=$(sc_rec_get "$id" 베이스)
    [ -n "$b" ] || b=$(sc_base_of_ledger "$(sed -n '1p' "$SC_RUN_ROOT/$id/ledger-path" 2>/dev/null)") || b=""
    [ -z "$b" ] || base=${b%/}
  done
  [ -n "$next" ] || return 1
  printf '%s\t%s' "$next" "$id"
}

# ---------------------------------------------------------------------------
# Seat liveness, the shell twin of `SeatTable`.
# ---------------------------------------------------------------------------

sc_attention_root() {
  local r="${CC_CMDS_ATTENTION_ROOT:-}"
  if [ -z "$r" ]; then
    [ -n "${HOME:-}" ] || return 1
    r="$HOME/.local/state/cc-cmds/attention"
  fi
  [ -d "$r" ] || return 1
  printf '%s' "$r"
}

sc_safe_sid() { printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9_.-]/_/g'; }

sc_session_live() {
  # sc_session_live <session id> — 0 alive, 1 not alive, 2 the spool cannot be read.
  local root f ms boot
  root=$(sc_attention_root) || return 2
  [ -n "$1" ] || return 1
  case "$1" in .*) return 1 ;; esac
  f="$root/status/$(sc_safe_sid "$1").json"
  [ -f "$f" ] || return 1
  ms=$(jq -r 'if (.last_activity_ms | type) == "number" and (.last_activity_ms | floor) == .last_activity_ms then .last_activity_ms else empty end' "$f" 2>/dev/null) || return 1
  [ -n "$ms" ] || return 1
  boot=$(boot_epoch 2>/dev/null || true)
  case "$boot" in
    ''|*[!0-9]*) return 0 ;;
  esac
  [ "$ms" -ge $((boot * 1000)) ] || return 1
  return 0
}

sc_seat_state() {
  # sc_seat_state <run dir> — `없음`, `살아 있음` or `미상`.
  local rd="$1" s rc
  if [ -e "$rd/host-started" ]; then printf '없음'; return 0; fi
  sc_attention_root >/dev/null || { printf '미상'; return 0; }
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    rc=0; sc_session_live "$s" || rc=$?
    case "$rc" in
      0) printf '살아 있음'; return 0 ;;
      2) printf '미상'; return 0 ;;
    esac
  done < <(cat "$rd/session-lineage" 2>/dev/null)
  printf '없음'
}

# ---------------------------------------------------------------------------
# Claims and markers.
# ---------------------------------------------------------------------------

sc_max_n() {
  # sc_max_n <dir> <prefix> — the largest n of `<prefix>.<n>`, 0 with none.
  local d="$1" p="$2" f n max=0
  for f in "$d/$p".*; do
    [ -e "$f" ] || continue
    n=${f##*.}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ "$n" -gt "$max" ] && max=$n
  done
  printf '%s' "$max"
}

sc_field() {
  # sc_field <file> <key> — the value of a `<key>\t<value>` line.
  awk -F '\t' -v k="$2" '$1 == k { sub(/^[^\t]*\t/, ""); print; exit }' "$1" 2>/dev/null
}

sc_claim_live() {
  # sc_claim_live <claim file> — its holder is alive; unreadable counts as alive.
  local f="$1" a s p fp rc
  [ -r "$f" ] || return 0
  a=$(sc_field "$f" 행위자); s=$(sc_field "$f" 세션); p=$(sc_field "$f" pid); fp=$(sc_field "$f" 지문)
  [ -n "$a" ] || return 0
  if [ "$a" = "호스트" ]; then
    [ -n "$p" ] || return 0
    # With no fingerprint the pid alone can only show that the holder is gone.
    [ -n "$fp" ] || { kill -0 "$p" 2>/dev/null; return; }
    cc_holder_is_live "$p" "$fp"
    return
  fi
  rc=0; sc_session_live "$s" || rc=$?
  [ "$rc" = "1" ] && return 1
  return 0
}

sc_claim_held() {
  # sc_claim_held <dir> — the largest claim is held: not released and alive.
  local d="$1" n
  n=$(sc_max_n "$d" claim)
  [ "$n" -gt 0 ] || return 1
  [ -e "$d/release.$n" ] && return 1
  sc_claim_live "$d/claim.$n"
}

sc_own_claim() {
  # sc_own_claim <dir> <session> — print n when the largest claim is this
  # session's and not released.
  local d="$1" s="$2" n
  n=$(sc_max_n "$d" claim)
  [ "$n" -gt 0 ] || return 1
  [ -e "$d/release.$n" ] && return 1
  [ "$(sc_field "$d/claim.$n" 세션)" = "$s" ] || return 1
  printf '%s' "$n"
}

sc_error() {
  # sc_error <dir> <cause> — the one-line cause, written beside the record.
  local t="$1/.error.$$"
  printf '%s\n' "$2" > "$t" 2>/dev/null && mv -f "$t" "$1/error" 2>/dev/null
  rm -f "$t" 2>/dev/null
  return 0
}

sc_link_next() {
  # sc_link_next <dir> <prefix> <n> <content> — link a full temp file to
  # `<prefix>.<n>`. 0 made, 3 lost, 4 environment error.
  local d="$1" p="$2" n="$3" t err
  t="$d/.$p.$n.$$"
  if ! printf '%s' "$4" > "$t" 2>/dev/null; then
    rm -f "$t" 2>/dev/null
    sc_error "$d" "$p.$n 의 임시 파일을 쓰지 못했다"
    return 4
  fi
  if err=$(ln "$t" "$d/$p.$n" 2>&1); then rm -f "$t"; return 0; fi
  rm -f "$t"
  [ -e "$d/$p.$n" ] && return 3
  sc_error "$d" "$p.$n 을 하드 링크로 만들지 못했다 — ${err:-원인 미상}"
  return 4
}

sc_take() {
  # sc_take <dir> <actor> <session> <pid> [take-over] — reuse this session's
  # claim or take the next one. Sets SC_CLAIM_N. 0, 3 or 4. A fifth argument of
  # 1 is a person's take-over: a live claim of a seat or a person, this
  # session's own seat claim included, is passed by the next number too.
  local d="$1" a="$2" s="$3" p="$4" over="${5:-0}" n fp rc held
  mkdir -p "$d" 2>/dev/null || { printf '%s: %s 을 만들지 못했다\n' "$SC_PROG" "$d" >&2; return 4; }
  if n=$(sc_own_claim "$d" "$s"); then
    held=$(sc_field "$d/claim.$n" 행위자)
    if [ "$over" != "1" ] || [ "$held" != "좌석" ]; then
      [ "$held" = "$a" ] || sc_log "이 세션이 $held 로 쥔 선점을 그대로 쓴다 (요청한 행위자: $a)"
      SC_CLAIM_N=$n
      return 0
    fi
  fi
  n=$(sc_max_n "$d" claim)
  if [ "$n" -gt 0 ] && [ ! -e "$d/release.$n" ] && sc_claim_live "$d/claim.$n"; then
    [ "$over" = "1" ] || return 3
    case "$(sc_field "$d/claim.$n" 행위자)" in 좌석|사람) ;; *) return 3 ;; esac
  fi
  fp=$(cc_proc_fingerprint "$p" 2>/dev/null || true)
  rc=0
  sc_link_next "$d" claim $((n + 1)) "$(printf '행위자\t%s\n세션\t%s\npid\t%s\n지문\t%s\n시각\t%s\n' \
    "$a" "$s" "$p" "$fp" "$(sc_iso "$(sc_now)")")" || rc=$?
  [ "$rc" = "0" ] && SC_CLAIM_N=$((n + 1))
  return "$rc"
}

sc_holder_line() {
  # sc_holder_line <dir> — who holds the largest claim, on stderr.
  local f
  f="$1/claim.$(sc_max_n "$1" claim)"
  sc_log "선점 보유자 — 행위자 $(sc_field "$f" 행위자) · 세션 $(sc_field "$f" 세션) · 시각 $(sc_field "$f" 시각)"
}

sc_release() {
  # sc_release <dir> <n> — give the n-th claim back; never fails the caller.
  local d="$1" n="$2" t
  [ -n "$n" ] && [ "$n" -gt 0 ] || return 0
  [ -e "$d/release.$n" ] && return 0
  t="$d/.release.$n.$$"
  printf '시각\t%s\n' "$(sc_iso "$(sc_now)")" > "$t" 2>/dev/null && ln "$t" "$d/release.$n" 2>/dev/null
  rm -f "$t" 2>/dev/null
  return 0
}

sc_own_commit() {
  # sc_own_commit <dir> <session> — print the follow-up id of the largest
  # commit marker when this session made it.
  local d="$1" n
  n=$(sc_max_n "$d" commit)
  [ "$n" -gt 0 ] || return 1
  [ "$(sc_field "$d/commit.$n" 세션)" = "$2" ] || return 1
  sc_field "$d/commit.$n" 후속
}

sc_current_successor() {
  # sc_current_successor <dir> <follow-up id> — no larger commit marker replaced
  # it: the largest one names this follow-up, or there is none.
  local n
  n=$(sc_max_n "$1" commit)
  [ "$n" = "0" ] || [ "$(sc_field "$1/commit.$n" 후속)" = "$2" ]
}

# ---------------------------------------------------------------------------
# The record.
# ---------------------------------------------------------------------------

sc_rec() { printf '%s' "$SC_ROOT/$1/record.json"; }

sc_rec_get() {
  # sc_rec_get <source> <field> — one field, empty when absent or null.
  jq -r --arg k "$2" '.[$k] // empty | tostring' "$(sc_rec "$1")" 2>/dev/null
}

sc_schema_ok() {
  # sc_schema_ok <source> — there is no record, or one of the schema this
  # program writes. Another schema may mean other things by the same fields.
  [ -e "$(sc_rec "$1")" ] || return 0
  [ "$(sc_rec_get "$1" schema)" = "$SC_SCHEMA" ] && return 0
  sc_log "$1 의 기록은 이 버전이 모르는 schema 다 — 쓰지 않는다"
  return 1
}

sc_replaces_opened() {
  # sc_replaces_opened <dir> <session> — an `열었음` record may move on: this
  # session made the largest commit marker, for another follow-up than the one
  # the record names, and that one never started.
  local own cur
  own=$(sc_own_commit "$1" "$2") || return 1
  cur=$(sc_rec_get "$SC_SRC" 후속)
  [ "$own" != "$cur" ] && ! sc_successor_started "$SC_BASE" "$cur"
}

sc_may() {
  # sc_may <actor> <state> <wait kind> <next> <seat state> — the transition
  # table. <state> empty means no record; <next> is one of the four states or
  # `기동` (the `기동` flag of an opened record). The callers that move an
  # `열었음` record also ask `sc_replaces_opened`.
  local a="$1" st="$2" wk="$3" nx="$4" seat="$5"
  case "$st" in
    '') [ "$nx" != "기동" ] ;;
    '대기 중')
      [ "$nx" != "기동" ] || return 1
      case "$wk" in
        '사람 답')
          case "$a" in 좌석|사람) [ "$nx" != "판정 누락" ] ;; *) return 1 ;; esac ;;
        *)
          case "$a" in
            호스트)
              # A wait the seat let lapse is the one host write beside a live seat.
              [ "$nx" = "판정 누락" ] && return 0
              [ "$seat" = "없음" ] ;;
            *) return 0 ;;
          esac ;;
      esac ;;
    '판정 누락')
      case "$a" in 좌석|사람) case "$nx" in 열었음|'열지 않음'|'대기 중') return 0 ;; esac ;; esac
      return 1 ;;
    '열지 않음')
      [ "$a" = "사람" ] || return 1
      case "$nx" in 열었음|'대기 중') return 0 ;; esac
      return 1 ;;
    열었음)
      [ "$nx" = "기동" ] && return 0
      [ "$a" = "사람" ] || return 1
      case "$nx" in 열었음|'열지 않음') return 0 ;; esac
      return 1 ;;
    *) return 1 ;;
  esac
}

sc_put() {
  # sc_put <dir> <session> <jq filter> [jq args…] — apply the filter to the
  # record (or a new one) and publish it. The largest claim must still be this
  # session's and unreleased; otherwise nothing is written and 3 is returned.
  local d="$1" s="$2" f="$3" now cur t
  shift 3
  sc_own_claim "$d" "$s" >/dev/null || { sc_log "선점이 더는 이 세션의 것이 아니다 — 기록을 쓰지 않는다"; return 3; }
  sc_schema_ok "$SC_SRC" || return 1
  now=$(sc_iso "$(sc_now)")
  cur="$d/record.json"; t="$d/.record.$$"
  { if [ -f "$cur" ]; then cat "$cur"; else printf '{}'; fi; } \
    | jq --arg schema "$SC_SCHEMA" --arg src "$SC_SRC" --arg led "$SC_LEDGER" --arg man "$SC_MAN" \
         --arg base "$SC_BASE" --arg now "$now" "$@" '
        {"schema": $schema, "원천": $src, "원장": $led, "매니페스트": $man, "베이스": $base,
         "상태": null, "대기 종류": null, "다시 볼 시각": null, "담당": null, "세션": null,
         "사유": null, "근거": null, "질문": null, "후속": null, "기동": null, "시도": 0,
         "처음 시각": $now} + . + {"schema": $schema, "갱신 시각": $now}
        | '"$f" > "$t" 2>/dev/null || { rm -f "$t"; sc_error "$d" "record.json 을 쓰지 못했다"; return 4; }
  mv -f "$t" "$cur" || { rm -f "$t"; sc_error "$d" "record.json 을 옮기지 못했다"; return 4; }
  return 0
}

# The decision fields a new verdict replaces as a whole.
SC_DECIDE='. + {"상태": $st, "대기 종류": (if $wk == "" then null else $wk end),
  "다시 볼 시각": (if $at == "" then null else $at end), "담당": $who, "세션": $sess,
  "사유": (if $why == "" then null else $why end), "근거": (if $gr == "" then null else $gr end),
  "질문": $q}'

sc_decide() {
  # sc_decide <dir> <session> <actor> <state> <wait> <at> <reason> <ground> <questions json>
  #           [extra filter [jq args…]] — the jq args bind the extra filter's variables.
  local d="$1" s="$2" a="$3" st="$4" wk="$5" at="$6" why="$7" gr="$8" q="$9" extra="${10:-.}"
  shift 9
  [ $# -eq 0 ] || shift
  sc_put "$d" "$s" "$SC_DECIDE | $extra" --arg st "$st" --arg wk "$wk" --arg at "$at" \
    --arg who "$a" --arg sess "$s" --arg why "$why" --arg gr "$gr" --argjson q "$q" "$@"
}

sc_questions() {
  # sc_questions — the `대기<TAB>종류<TAB>키<TAB>질문` lines on stdin as a JSON list.
  awk -F '\t' '$1 == "대기" { k = $2; key = $3; sub(/^[^\t]*\t[^\t]*\t[^\t]*\t/, ""); printf "%s\t%s\t%s\n", k, key, $0 }' \
    | jq -R -s 'split("\n") | map(select(length > 0) | split("\t") | {"종류": .[0], "키": .[1], "질문": (.[2:] | join("\t"))})'
}

# ---------------------------------------------------------------------------
# Who is calling.
# ---------------------------------------------------------------------------

sc_identity() {
  # sc_identity <dir> [actor] — SC_ACTOR and SC_SESSION for a writer command.
  local d="$1" a="${2:-}" n
  SC_SESSION="${CLAUDE_CODE_SESSION_ID:-}"
  [ -n "$SC_SESSION" ] || SC_SESSION="host-$$-$(sc_now)"
  if [ -z "$a" ] && n=$(sc_own_claim "$d" "$SC_SESSION" 2>/dev/null); then
    a=$(sc_field "$d/claim.$n" 행위자)
  fi
  if [ -z "$a" ]; then
    if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then a=좌석; else a=호스트; fi
  fi
  case "$a" in 좌석|호스트|사람) ;; *) sc_usage "--actor 는 좌석·호스트·사람 중 하나다: $a" ;; esac
  SC_ACTOR="$a"
}

sc_uuid() {
  local u=""
  if command -v uuidgen >/dev/null 2>&1; then u=$(uuidgen 2>/dev/null)
  elif [ -r /proc/sys/kernel/random/uuid ]; then u=$(cat /proc/sys/kernel/random/uuid)
  fi
  if [ -z "$u" ]; then
    u=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n' \
      | awk '{ printf "%s-%s-4%s-a%s-%s", substr($0,1,8), substr($0,9,4), substr($0,14,3), substr($0,18,3), substr($0,21,12) }')
  fi
  printf '%s' "$u" | tr '[:upper:]' '[:lower:]'
}

# ---------------------------------------------------------------------------
# Wait cuts, shared by `scan`, `report` and `pending`.
# ---------------------------------------------------------------------------

sc_wait_cut() {
  # sc_wait_cut <source> <now> — the record is a wait whose refresh lapsed.
  local f wk up at ue ae ref lim
  f=$(sc_rec "$1")
  [ "$(jq -r '.["상태"] // empty' "$f" 2>/dev/null)" = "대기 중" ] || return 1
  wk=$(jq -r '.["대기 종류"] // empty' "$f"); up=$(jq -r '.["갱신 시각"] // empty' "$f")
  ue=$(sc_epoch "$up"); [ -n "$ue" ] || return 1
  case "$wk" in
    '종료 정착') ref=$ue; lim=$SC_CUT_SETTLE_SECONDS ;;
    '시작 하한')
      at=$(jq -r '.["다시 볼 시각"] // empty' "$f"); ae=$(sc_epoch "$at")
      ref=$ue; [ -n "$ae" ] && [ "$ae" -gt "$ref" ] && ref=$ae
      lim=$SC_CUT_FLOOR_SECONDS ;;
    '세션 판단') ref=$ue; lim=$SC_CUT_SESSION_SECONDS ;;
    *) return 1 ;;
  esac
  [ $(( $2 - ref )) -gt "$lim" ]
}

# ---------------------------------------------------------------------------
# judge
# ---------------------------------------------------------------------------

sc_keep_asked() {
  # sc_keep_asked <dir> <file> — keep a copy of a person's answers; the next
  # judge without `--asked` passes it.
  cp "$2" "$1/.asked.$$" 2>/dev/null && mv -f "$1/.asked.$$" "$1/asked"
}

sc_cmd_judge() {
  # sc_cmd_judge <actor> <asked file or empty> [take-over] — SC_* paths set.
  local a="$1" asked="$2" over="${3:-0}" d="$SC_D" st wk seat rc out verdict lines settled de now
  local keep=0 claimf qj at why
  if [ -n "$asked" ]; then
    [ -r "$asked" ] || sc_usage "--asked 파일을 읽을 수 없다: $asked"
    # The helper below runs from the source's base, not from here.
    case "$asked" in /*) ;; *) asked="$PWD/$asked" ;; esac
  fi
  sc_schema_ok "$SC_SRC" || return 1
  sc_identity "$d" "$a"
  if [ "$a" = "사람" ]; then
    # A person takes the claim only, and records nothing. Before the `done`
    # check: the re-kickoff also carries on a run that ended without `done`
    # (invalidated by a forced surface move, or past its wall-clock deadline).
    rc=0; sc_take "$d" "$SC_ACTOR" "$SC_SESSION" "${SC_HOLDER_PID:-$$}" "$over" || rc=$?
    [ "$rc" != "3" ] || sc_holder_line "$d"
    [ "$rc" != "0" ] || [ -z "$asked" ] || sc_keep_asked "$d" "$asked"
    return "$rc"
  fi
  if [ ! -e "$SC_RD/done" ]; then
    sc_log "원천 런 $SC_SRC 에 done 이 없다 — 게이트가 끝낸 런이 아니라 판정하지 않는다"
    return 1
  fi
  if [ "$a" = "호스트" ] && [ -z "${CLAUDE_CODE_SESSION_ID:-}" ]; then
    SC_SESSION="${SC_HOST_SESSION:-$(sc_uuid)}"
  elif [ "$a" = "호스트" ] && ! sc_own_claim "$d" "$SC_SESSION" >/dev/null 2>&1; then
    # A session judges as the host only inside the judgment session the host
    # started, which already holds the claim under that session's id.
    sc_log "이 세션은 원천 런 $SC_SRC 의 호스트 선점을 쥐고 있지 않다 — 아무것도 쓰지 않는다"
    return 3
  fi
  rc=0; sc_take "$d" "$SC_ACTOR" "$SC_SESSION" "${SC_HOLDER_PID:-$$}" || rc=$?
  [ "$rc" = "0" ] || return "$rc"

  st=$(sc_rec_get "$SC_SRC" 상태); wk=$(sc_rec_get "$SC_SRC" '대기 종류')
  seat=$(sc_seat_state "$SC_RD")
  if ! sc_may "$SC_ACTOR" "$st" "$wk" '대기 중' "$seat"; then
    sc_log "기록 상태 ${st}${wk:+ · $wk} 는 $SC_ACTOR 가 옮기지 않는다"
    sc_release "$d" "$SC_CLAIM_N"
    return 1
  fi

  if [ -n "$asked" ]; then
    ! sc_keep_asked "$d" "$asked" || asked="$d/asked"
  elif [ -f "$d/asked" ]; then
    asked="$d/asked"
  fi

  settled=0; cc_run_end_settled "$SC_RD" && settled=1
  claimf="$d/claim.$SC_CLAIM_N"
  local -a extra=()
  [ -z "$asked" ] || extra+=(--asked "$asked")
  [ "$SC_ACTOR" != "호스트" ] || extra+=(--claim "$claimf")
  rc=0
  SC_RK_CALLS=$((SC_RK_CALLS + 1))
  out=$(cd "$SC_BASE" 2>/dev/null && CLAUDE_CODE_SESSION_ID="$SC_SESSION" bash "$SC_REKICK" judge \
          --prev "$SC_SRC" --base "$SC_BASE" ${extra[@]+"${extra[@]}"} 2>/dev/null) || rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  verdict=""
  if [ "$rc" = "0" ] && [ "$(printf '%s\n' "$out" | sed -n '1p')" = "cc-rekick v1" ]; then
    verdict=$(printf '%s\n' "$out" | sed -n '2p' | awk -F '\t' '$1 == "판정" { print $2 }')
  fi
  lines=$(printf '%s\n' "$out" | grep "^금지선${TAB}" || true)
  qj='null'; at=""; why=""
  case "$verdict" in
    금지|대기|미룸|허용) ;;
    *)
      sc_log "rekick.sh judge 의 판정을 읽지 못했다 (종료 $rc) — 기록하지 않는다"
      sc_release "$d" "$SC_CLAIM_N"
      return 1 ;;
  esac
  if [ "$settled" = "0" ] || printf '%s\n' "$lines" | grep -q "^금지선${TAB}L1${TAB}"; then
    de=$(sc_done_epoch "$SC_RD" 2>/dev/null || true); now=$(sc_now)
    if [ -n "$de" ] && [ $((now - de)) -gt "$SC_SETTLE_CAP_SECONDS" ]; then
      sc_decide "$d" "$SC_SESSION" "$SC_ACTOR" '열지 않음' '' '' "${lines:-종료 정착 상한}" '' null || rc=$?
    else
      sc_decide "$d" "$SC_SESSION" "$SC_ACTOR" '대기 중' '종료 정착' '' "$lines" '' null || rc=$?
    fi
  else
    case "$verdict" in
      금지) sc_decide "$d" "$SC_SESSION" "$SC_ACTOR" '열지 않음' '' '' "$lines" '' null || rc=$? ;;
      대기)
        qj=$(printf '%s\n' "$out" | sc_questions)
        sc_decide "$d" "$SC_SESSION" "$SC_ACTOR" '대기 중' '사람 답' '' '' '' "$qj" || rc=$? ;;
      미룸)
        at=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "사실" && $2 == "시작 하한" { print $3; exit }')
        sc_decide "$d" "$SC_SESSION" "$SC_ACTOR" '대기 중' '시작 하한' "$at" '' '' null || rc=$? ;;
      허용)
        sc_decide "$d" "$SC_SESSION" "$SC_ACTOR" '대기 중' '세션 판단' '' '' '' null || rc=$?
        [ "${SC_FROM_SCAN:-0}" = "1" ] || keep=1 ;;
    esac
  fi
  [ "$keep" = "1" ] || sc_release "$d" "$SC_CLAIM_N"
  return "$rc"
}

# ---------------------------------------------------------------------------
# The writer commands of the seat, the host session and a person.
# ---------------------------------------------------------------------------

sc_writer_begin() {
  # sc_writer_begin <actor or empty> <next state> — identity, claim, transition.
  local st wk seat rc
  sc_schema_ok "$SC_SRC" || return 1
  sc_identity "$SC_D" "$1"
  rc=0; sc_take "$SC_D" "$SC_ACTOR" "$SC_SESSION" "${SC_HOLDER_PID:-$$}" || rc=$?
  [ "$rc" = "0" ] || return "$rc"
  st=$(sc_rec_get "$SC_SRC" 상태); wk=$(sc_rec_get "$SC_SRC" '대기 종류')
  seat=$(sc_seat_state "$SC_RD")
  if ! sc_may "$SC_ACTOR" "$st" "$wk" "$2" "$seat"; then
    sc_log "기록 상태 ${st:-없음}${wk:+ · $wk} 에서 $2 로는 $SC_ACTOR 가 옮기지 않는다"
    sc_release "$SC_D" "$SC_CLAIM_N"
    return 1
  fi
  if [ "$st" = "열었음" ] && [ "$2" != "기동" ] && ! sc_replaces_opened "$SC_D" "$SC_SESSION"; then
    sc_log "열었음 기록은 다음 개설 표지를 만든 사람이, 앞 후속이 기동된 적이 없을 때만 옮긴다"
    sc_release "$SC_D" "$SC_CLAIM_N"
    return 1
  fi
  return 0
}

sc_cmd_await() {
  local t="$1" rc=0
  sc_writer_begin 좌석 '대기 중' || return
  sc_decide "$SC_D" "$SC_SESSION" "$SC_ACTOR" '대기 중' '종료 정착' '' '' '' null || rc=$?
  sc_release "$SC_D" "$SC_CLAIM_N"
  [ "$rc" = "0" ] || return "$rc"
  (cd "$SC_BASE" 2>/dev/null && bash "$SC_REKICK" await --arg "$SC_SRC" --timeout "$t")
}

sc_cmd_hold() {
  local rc=0
  sc_writer_begin 좌석 '대기 중' || return
  sc_put "$SC_D" "$SC_SESSION" '.' || rc=$?
  sc_release "$SC_D" "$SC_CLAIM_N"
  [ "$rc" = "0" ] || return "$rc"
  (cd "$SC_BASE" 2>/dev/null && bash "$SC_REKICK" hold --prev "$SC_SRC" --base "$SC_BASE")
}

sc_cmd_decline() {
  local g="$1" rc=0
  [ -r "$g" ] || sc_usage "--ground 파일을 읽을 수 없다: $g"
  sc_writer_begin "$SC_ARG_ACTOR" '열지 않음' || return
  sc_decide "$SC_D" "$SC_SESSION" "$SC_ACTOR" '열지 않음' '' '' '채점 결론 — 열지 않음' "$(cat "$g")" null || rc=$?
  sc_release "$SC_D" "$SC_CLAIM_N"
  return "$rc"
}

sc_cmd_ask() {
  local qf="$1" qj rc=0
  [ -r "$qf" ] || sc_usage "--question 파일을 읽을 수 없다: $qf"
  qj=$(sc_questions < "$qf")
  [ "$(printf '%s' "$qj" | jq 'length')" -gt 0 ] || sc_usage "--question 파일에 대기 줄이 없다: $qf"
  sc_writer_begin "$SC_ARG_ACTOR" '대기 중' || return
  sc_decide "$SC_D" "$SC_SESSION" "$SC_ACTOR" '대기 중' '사람 답' '' '' '' "$qj" || rc=$?
  sc_release "$SC_D" "$SC_CLAIM_N"
  return "$rc"
}

sc_cmd_release() {
  # A marker this session made and never opened is settled as `동결 중단`, also
  # over a record that still reads `열었음` for the follow-up it replaced: left
  # as it is, that record would name a follow-up nobody starts any more.
  local n succ st rc=0
  sc_identity "$SC_D" "$SC_ARG_ACTOR"
  n=$(sc_own_claim "$SC_D" "$SC_SESSION") || { sc_log "이 세션이 쥔 선점이 없다"; return 0; }
  SC_CLAIM_N=$n
  st=$(sc_rec_get "$SC_SRC" 상태)
  if succ=$(sc_own_commit "$SC_D" "$SC_SESSION") \
    && { [ "$st" != "열었음" ] || sc_replaces_opened "$SC_D" "$SC_SESSION"; }; then
    sc_decide "$SC_D" "$SC_SESSION" "$SC_ACTOR" '열지 않음' '' '' '동결 중단' '' null \
      '. + {"후속": $succ}' --arg succ "$succ" || rc=$?
  fi
  sc_release "$SC_D" "$n"
  return "$rc"
}

sc_cmd_commit() {
  # A person's next marker needs every earlier one's follow-up never started,
  # not the largest one's alone: a marker left by a take-over that stopped would
  # otherwise hide a started follow-up behind it.
  local new="$1" m prev rc=0
  sc_valid_id "$new" || sc_usage "--successor 가 런 id 가 아니다: $new"
  sc_identity "$SC_D" "$SC_ARG_ACTOR"
  SC_CLAIM_N=$(sc_own_claim "$SC_D" "$SC_SESSION") || { sc_log "이 세션이 쥔 선점이 없다 — 개설 표지를 만들지 않는다"; return 3; }
  m=$(sc_max_n "$SC_D" commit)
  if [ "$SC_ACTOR" != "사람" ]; then
    [ "$m" = "0" ] || return 3
  elif prev=$(sc_started_followup "$SC_D" "$SC_BASE"); then
    sc_log "앞 개설 표지의 후속 $prev 이 이미 기동됐다 — 새 표지를 만들지 않는다"
    return 3
  fi
  sc_link_next "$SC_D" commit $((m + 1)) "$(printf '후속\t%s\n행위자\t%s\n세션\t%s\n시각\t%s\n' \
    "$new" "$SC_ACTOR" "$SC_SESSION" "$(sc_iso "$(sc_now)")")" || rc=$?
  return "$rc"
}

sc_cmd_opened() {
  local g="$1" succ rc=0
  [ -r "$g" ] || sc_usage "--ground 파일을 읽을 수 없다: $g"
  sc_identity "$SC_D" "$SC_ARG_ACTOR"
  SC_CLAIM_N=$(sc_own_claim "$SC_D" "$SC_SESSION") || { sc_log "이 세션이 쥔 선점이 없다"; return 3; }
  succ=$(sc_own_commit "$SC_D" "$SC_SESSION") || { sc_log "이 세션이 만든 개설 표지가 없다"; return 1; }
  if [ "$(sc_rec_get "$SC_SRC" 상태)" = "열었음" ] && ! sc_replaces_opened "$SC_D" "$SC_SESSION"; then
    sc_log "기록은 이미 열었음이고 $succ 은 그것을 대체하지 못한다 — 기록을 바꾸지 않는다"
    return 1
  fi
  sc_decide "$SC_D" "$SC_SESSION" "$SC_ACTOR" '열었음' '' '' '' "$(cat "$g")" null \
    '. + {"후속": $succ, "기동": "대기"}' --arg succ "$succ" || rc=$?
  sc_release "$SC_D" "$SC_CLAIM_N"
  return "$rc"
}

sc_cmd_started() {
  # sc_cmd_started <follow-up id> — turn `기동` to `예`, once. Under
  # the claim, a record that already reads `예`, or that names another
  # follow-up than the one the caller started, is refused with 3 and left as
  # it is: a second starter, or one that read `후속` before a person's
  # re-kickoff replaced it, marks nothing. A follow-up a larger commit marker
  # replaced is refused the same way, before the record names the new one.
  local want="$1" rc=0 cur
  [ "$(sc_rec_get "$SC_SRC" 상태)" = "열었음" ] || { sc_log "기록이 열었음이 아니다"; return 1; }
  sc_writer_begin "$SC_ARG_ACTOR" 기동 || return
  cur=$(sc_rec_get "$SC_SRC" 후속)
  if [ "$(sc_rec_get "$SC_SRC" 기동)" = "예" ]; then
    sc_log "후속 $cur 은 이미 기동으로 표시됐다 — 다시 표시하지 않는다"
    sc_release "$SC_D" "$SC_CLAIM_N"
    return 3
  fi
  if [ "$cur" != "$want" ]; then
    sc_log "기록의 후속은 $cur 이고 기동한 것은 $want 이다 — 표시하지 않는다"
    sc_release "$SC_D" "$SC_CLAIM_N"
    return 3
  fi
  if ! sc_current_successor "$SC_D" "$want"; then
    sc_log "후속 $want 은 더 새 개설 표지로 대체됐다 — 표시하지 않는다"
    sc_release "$SC_D" "$SC_CLAIM_N"
    return 3
  fi
  sc_put "$SC_D" "$SC_SESSION" '. + {"기동": "예"}' || rc=$?
  sc_release "$SC_D" "$SC_CLAIM_N"
  return "$rc"
}

# ---------------------------------------------------------------------------
# scan — the host tick's model-free pass.
# ---------------------------------------------------------------------------

sc_scan_lock() {
  # sc_scan_lock — become the one scan of this host, or return 1. Taken over only
  # from a dead owner, never by age: a scan may run for `SC_SCAN_SECONDS`. A lock
  # with no owner line is being taken this instant, unless it has stood so for
  # the grace.
  local lk="$SC_SCAN_LOCK" own="" was="" at fp
  fp=$(cc_proc_fingerprint "$$" 2>/dev/null)
  mkdir -p "$SC_ROOT" 2>/dev/null || return 1
  if ! mkdir "$lk" 2>/dev/null; then
    { IFS= read -r own < "$lk/owner"; } 2>/dev/null || true
    if [ -n "$own" ]; then
      cc_holder_is_live "${own%% *}" "${own#* }" && return 1
    else
      at=$(date -u -r "$lk" +%s 2>/dev/null) || return 1
      [ $(( $(date -u +%s) - at )) -ge "$SC_SCAN_LOCK_GRACE" ] || return 1
    fi
    mv "$lk" "$lk.stale.$$" 2>/dev/null || return 1
    { IFS= read -r was < "$lk.stale.$$/owner"; } 2>/dev/null || true
    if [ "$was" != "$own" ]; then
      # Another scan took the dead one's place between the reading and the move.
      [ -e "$lk" ] || mv "$lk.stale.$$" "$lk" 2>/dev/null
      return 1
    fi
    rm -rf "$lk.stale.$$"
    mkdir "$lk" 2>/dev/null || return 1
  fi
  SC_SCAN_LOCKED=1
  printf '%s %s\n' "$$" "$fp" > "$lk/owner" 2>/dev/null
  return 0
}

sc_scan_unlock() {
  [ -n "$SC_SCAN_LOCKED" ] || return 0
  SC_SCAN_LOCKED=""
  rm -rf "$SC_SCAN_LOCK"
}

sc_scan_recent() {
  # sc_scan_recent <now> — the last scan ended within the interval. A time ahead
  # of now, or one that cannot be read, is not recent.
  local v
  v=$(sc_epoch "$(sed -n '1p' "$SC_ROOT/last-scan" 2>/dev/null)")
  [ -n "$v" ] && [ "$v" -le "$1" ] && [ $(($1 - v)) -lt "$SC_SCAN_INTERVAL" ]
}

sc_stat_files() {
  # sc_stat_files <path>... — SC_STAT[i] is `<size> <mtime>` of the i-th path, or
  # `없음`, by one `stat` for them all in the BSD spelling and, when that fails,
  # the GNU one. 1 when they could not be measured.
  local p l out i=0 n=0
  local -a have=() got=()
  SC_STAT=()
  for p in "$@"; do
    [ ! -e "$p" ] || have[${#have[@]}]=$p
  done
  if [ "${#have[@]}" -gt 0 ]; then
    out=$(stat -L -f '%z %m %N' -- "${have[@]}" 2>/dev/null) \
      || out=$(stat -L -c '%s %Y %n' -- "${have[@]}" 2>/dev/null) \
      || return 1
    while IFS= read -r l; do got[${#got[@]}]=$l; done <<EOF
$out
EOF
    [ "${#got[@]}" -eq "${#have[@]}" ] || return 1
  fi
  for p in "$@"; do
    if [ "$n" -lt "${#have[@]}" ] && [ "${have[$n]}" = "$p" ]; then
      case "${got[$n]}" in *" $p") ;; *) return 1 ;; esac
      SC_STAT[$i]=${got[$n]%" $p"}
      n=$((n + 1))
    else
      SC_STAT[$i]='없음'
    fi
    i=$((i + 1))
  done
  return 0
}

sc_skip_flush() {
  # sc_skip_flush — of the runs `sc_scan_due` gathered, add to SC_DUE those with
  # a line that no longer holds; all of them when nothing could be measured.
  local r=0 k ok=1 same
  [ "${#SC_SKR[@]}" -gt 0 ] || return 0
  sc_stat_files "${SC_SKP[@]}" || ok=0
  while [ "$r" -lt "${#SC_SKR[@]}" ]; do
    same=$ok; k=${SC_SKB[$r]}
    while [ "$same" = 1 ] && [ "$k" -lt "${SC_SKE[$r]}" ]; do
      [ "${SC_STAT[$k]}" = "${SC_SKW[$k]}" ] || same=0
      k=$((k + 1))
    done
    [ "$same" = 1 ] || SC_DUE[${#SC_DUE[@]}]=${SC_SKR[$r]}
    r=$((r + 1))
  done
  SC_SKR=(); SC_SKB=(); SC_SKE=(); SC_SKP=(); SC_SKW=()
}

sc_scan_due() {
  # sc_scan_due — SC_DUE: the run directories to judge, which is all but those
  # whose skip record still holds. The records are read by builtins, so a run
  # that is skipped costs no process of its own.
  local rd l b
  SC_DUE=(); SC_SKR=(); SC_SKB=(); SC_SKE=(); SC_SKP=(); SC_SKW=()
  for rd in "$SC_RUN_ROOT"/*; do
    [ -d "$rd" ] || continue
    b=${#SC_SKP[@]}
    if [ -f "$rd/$SC_SKIP_FILE" ]; then
      while IFS= read -r l; do
        case "$l" in *"$TAB"/*) ;; *) continue ;; esac
        SC_SKW[${#SC_SKW[@]}]=${l%%"$TAB"*}
        SC_SKP[${#SC_SKP[@]}]=${l#*"$TAB"}
      done 2>/dev/null < "$rd/$SC_SKIP_FILE"
    fi
    # Fewer lines than a whole record holds is a record that says nothing.
    if [ $((${#SC_SKP[@]} - b)) -lt 5 ]; then
      SC_DUE[${#SC_DUE[@]}]=$rd
      continue
    fi
    SC_SKR[${#SC_SKR[@]}]=$rd
    SC_SKB[${#SC_SKB[@]}]=$b
    SC_SKE[${#SC_SKE[@]}]=${#SC_SKP[@]}
    [ "${#SC_SKR[@]}" -lt "$SC_SKIP_BATCH" ] || sc_skip_flush
  done
  sc_skip_flush
}

sc_skip_put() {
  # sc_skip_put <run dir> <when the scan began> — record the files the current
  # target was judged by. Nothing is written when one of them changed since
  # shortly before the scan began: the judgment may have read it before the
  # change, and a rewrite within the same second shows in no whole-second time.
  local rd="$1" i=0 t m
  local -a f
  f=("$rd/done" "$rd/ledger-path" "$SC_MAN" "$(sc_rec "$SC_SRC")" "$SC_ROOT/applied-at")
  [ -d "$rd/${SC_SKIP_FILE%/*}" ] || return 0
  sc_stat_files "${f[@]}" || return 0
  t="$rd/${SC_SKIP_FILE%/*}/.${SC_SKIP_FILE##*/}.$$"
  while [ "$i" -lt "${#f[@]}" ]; do
    m=${SC_STAT[$i]#* }
    [ "${SC_STAT[$i]}" = '없음' ] || [ "$m" -lt $(($2 - SC_SKIP_SETTLE_SECONDS)) ] || return 0
    i=$((i + 1))
  done
  i=0
  {
    while [ "$i" -lt "${#f[@]}" ]; do
      printf '%s\t%s\n' "${SC_STAT[$i]}" "${f[$i]}"
      i=$((i + 1))
    done > "$t" && mv -f "$t" "$rd/$SC_SKIP_FILE"
  } 2>/dev/null || rm -f "$t" 2>/dev/null
  return 0
}

sc_scan_target() {
  # sc_scan_target <run dir> <applied epoch> — the run ended after the
  # application time with the consent row, and its record is not of an unknown
  # schema. Sets the SC_* paths and SC_SCAN_DONE (when it ended), and
  # SC_SCAN_FINAL when it is no target until one of its files changes.
  local rd="$1" id base
  id=$(basename "$rd")
  sc_valid_id "$id" || return 1
  [ -e "$rd/done" ] || return 1
  base=$(sc_base_of_ledger "$(sed -n '1p' "$rd/ledger-path" 2>/dev/null)") || return 1
  sc_paths "$id" "$base"
  SC_SCAN_DONE=$(sc_done_epoch "$rd" 2>/dev/null || true)
  [ -n "$SC_SCAN_DONE" ] || return 1
  [ "$SC_SCAN_DONE" -ge "$2" ] || { SC_SCAN_FINAL=1; return 1; }
  if ! sc_consented "$SC_MAN"; then
    # A manifest that is there and cannot be read says nothing about consent.
    if [ -r "$SC_MAN" ] || [ ! -e "$SC_MAN" ]; then SC_SCAN_FINAL=1; fi
    return 1
  fi
  sc_schema_ok "$id"
}

sc_scan_act() {
  # sc_scan_act <now> — what the host does with the current target, from the
  # record as it stands: SC_SCAN_ACT is `판정`, or the reason of the
  # `판정 누락` to write. 1 when there is nothing to do, with SC_SCAN_FINAL set
  # when the record is settled: only a change of it can bring work back.
  local now="$1" id="$SC_SRC" st wk seat ae
  SC_SCAN_ACT=""
  st=$(sc_rec_get "$id" 상태); wk=$(sc_rec_get "$id" '대기 종류')
  case "$st" in
    '') ;;
    '대기 중')
      case "$wk" in
        '종료 정착') ;;
        '시작 하한')
          ae=$(sc_epoch "$(sc_rec_get "$id" '다시 볼 시각')")
          [ -n "$ae" ] && [ "$now" -lt "$ae" ] && ! sc_wait_cut "$id" "$now" && return 1 ;;
        '세션 판단')
          # Every session the host may start was started and the record is still
          # unsettled: a child that gave the claim back, or a session cut with
          # its tick, counted no attempt.
          if [ "$(sc_line_count "$SC_D/session.launches")" -ge "$SC_LAUNCH_MAX" ]; then
            SC_SCAN_ACT='판정 세션 실패'
            return 0
          fi
          sc_wait_cut "$id" "$now" || return 1 ;;
        *) return 1 ;;
      esac ;;
    *) SC_SCAN_FINAL=1; return 1 ;;
  esac
  seat=$(sc_seat_state "$SC_RD")
  if [ "$seat" = "없음" ]; then
    [ "$wk" != "세션 판단" ] || return 1
    SC_SCAN_ACT='판정'
    return 0
  fi
  [ $((now - SC_SCAN_DONE)) -ge "$SC_MISS_SECONDS" ] || return 1
  sc_knows_record "$SC_RD" || return 1
  if [ "$st" = "대기 중" ]; then
    sc_wait_cut "$id" "$now" || return 1
    SC_SCAN_ACT='대기 끊김'
  elif [ "$seat" = "미상" ]; then SC_SCAN_ACT='좌석 생존 미상'
  else SC_SCAN_ACT='좌석 생존'
  fi
  return 0
}

sc_scan_one() {
  # sc_scan_one <run dir> <now> <applied epoch>
  local rc
  sc_scan_target "$1" "$3" || return 0
  sc_claim_held "$SC_D" && return 0
  sc_scan_act "$2" || return 0
  if [ "$SC_SCAN_ACT" = "판정" ]; then
    [ "$SC_RK_CALLS" -lt "$SC_SCAN_JUDGE_MAX" ] || return 0
    # Written before the judgment and outside the record: one that fails, or is
    # cut with its tick, leaves no record to say it was tried.
    { mkdir -p "$SC_D" && printf '%s\n' "$(sc_iso "$2")" > "$SC_D/last-try"; } 2>/dev/null || true
    rc=0; SC_FROM_SCAN=1 sc_cmd_judge 호스트 "" >/dev/null < /dev/null || rc=$?
    sc_log "scan: $SC_SRC 판정 (종료 $rc) — $(sc_rec_get "$SC_SRC" 상태) $(sc_rec_get "$SC_SRC" '대기 종류')"
    return 0
  fi
  SC_SESSION="${SC_HOST_SESSION:-$(sc_uuid)}"; SC_ACTOR=호스트
  sc_take "$SC_D" 호스트 "$SC_SESSION" "$$" || return 0
  # Read again under the claim: the seat may have refreshed its wait, or judged.
  if sc_scan_act "$2" && [ "$SC_SCAN_ACT" != "판정" ]; then
    sc_decide "$SC_D" "$SC_SESSION" 호스트 '판정 누락' '' '' "$SC_SCAN_ACT" '' null >/dev/null || true
    sc_log "scan: $SC_SRC 판정 누락 — $SC_SCAN_ACT"
  fi
  sc_release "$SC_D" "$SC_CLAIM_N"
}

sc_cmd_scan() {
  # Every ended run, whichever account it ran on: no model is called here. The
  # one whose record was refreshed the longest ago comes first — a run with no
  # record by when it ended — and what the two caps leave is the next tick's. A
  # run tried since then stands at its last try, so runs whose judgment keeps
  # failing do not take the whole cap from the others on every tick.
  #
  # Every account's tick calls this, and it covers them all, so one runs at a
  # time and none starts within the interval of the last one's end.
  if [ -e "$SC_OFF" ]; then
    sc_log "scan: successor.off 가 있어 호스트 자동 판정을 하지 않는다"
    return 0
  fi
  sc_scan_lock || return 0
  trap sc_scan_unlock EXIT
  sc_scan_recent "$(sc_now)" || sc_scan_sweep
  sc_scan_unlock
  return 0
}

sc_scan_sweep() {
  # sc_scan_sweep — the scan itself, under the host's scan lock.
  local now ap rd key try rows="" t0 t i=0
  now=$(sc_now); t0=$(date -u +%s)
  ap=$(sc_applied_epoch) || { sc_log "scan: applied-at 을 읽지 못했다"; return 0; }
  sc_scan_due
  while [ "$i" -lt "${#SC_DUE[@]}" ]; do
    rd=${SC_DUE[$i]}; i=$((i + 1))
    SC_SCAN_FINAL=0
    if ! sc_scan_target "$rd" "$ap" || ! sc_scan_act "$now"; then
      [ "$SC_SCAN_FINAL" = 0 ] || sc_skip_put "$rd" "$t0"
      continue
    fi
    key=$(sc_epoch "$(sc_rec_get "$SC_SRC" '갱신 시각')")
    key=${key:-$SC_SCAN_DONE}
    try=$(sc_epoch "$(sed -n '1p' "$SC_D/last-try" 2>/dev/null)")
    if [ -n "$try" ] && [ "$try" -gt "$key" ]; then key=$try; fi
    rows="$rows$key$TAB$rd
"
  done
  while IFS="$TAB" read -r key rd <&3; do
    [ -n "$rd" ] || continue
    if [ $(( $(date -u +%s) - t0 )) -ge "$SC_SCAN_SECONDS" ]; then
      sc_log "scan: 시작한 지 ${SC_SCAN_SECONDS}초가 지나 남은 런은 다음 틱이 잇는다"
      break
    fi
    sc_scan_one "$rd" "$now" "$ap"
  done 3<<EOF
$(printf '%s' "$rows" | sort -n -k1,1)
EOF
  t="$SC_ROOT/.last-scan.$$"
  { printf '%s\n' "$(sc_iso "$(sc_now)")" > "$t" && mv -f "$t" "$SC_ROOT/last-scan"; } 2>/dev/null
  rm -f "$t" 2>/dev/null
  return 0
}

# ---------------------------------------------------------------------------
# session — one headless judgment session.
# ---------------------------------------------------------------------------

sc_cmd_session() {
  # Exit 1 when nothing was started (the switch, a record that is not
  # `세션 판단`, CI without a CLI), 3 or 4 from the claim; once the child ran,
  # 0 — or the record write's own exit when the attempt could not be written.
  local sid rc=0 cfg bin child t0 n st succ tries kill_at
  if [ -e "$SC_OFF" ]; then sc_log "session: successor.off 가 있어 판정 세션을 띄우지 않는다"; return 1; fi
  [ "$(sc_rec_get "$SC_SRC" 상태)" = "대기 중" ] && [ "$(sc_rec_get "$SC_SRC" '대기 종류')" = "세션 판단" ] \
    || { sc_log "session: $SC_SRC 의 기록이 세션 판단이 아니다"; return 1; }
  if [ -n "${CI:-}" ] && [ -z "${CC_CLAUDE_BIN:-}" ]; then
    sc_log "session: CI 에서는 실제 CLI 를 부르지 않는다"
    return 1
  fi
  sid=$(sc_uuid)
  SC_ACTOR=호스트; SC_SESSION="$sid"
  sc_take "$SC_D" 호스트 "$sid" "$$" || return
  if [ "$(sc_rec_get "$SC_SRC" 상태)" != "대기 중" ] || [ "$(sc_rec_get "$SC_SRC" '대기 종류')" != "세션 판단" ]; then
    sc_log "session: 선점하는 사이 $SC_SRC 의 기록이 세션 판단이 아니게 됐다"
    sc_release "$SC_D" "$SC_CLAIM_N"
    return 1
  fi
  # One line per launch, outside the record: a child that gave the claim back
  # with the record still unsettled counts no attempt, so the host reads this
  # file too and starts no third session on the source.
  printf '%s\t%s\n' "$sid" "$(sc_iso "$(sc_now)")" >> "$SC_D/session.launches" 2>/dev/null || true
  cfg=$(sed -n '1p' "$SC_RD/config-dir" 2>/dev/null); cfg=${cfg%/}
  bin="${CC_CLAUDE_BIN:-claude}"
  (
    cd "$SC_BASE" || exit 1
    for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
    [ -z "$cfg" ] || export CLAUDE_CONFIG_DIR="$cfg"
    export CLAUDE_CODE_SESSION_ID="$sid"
    # With no pipeline variable the session's hooks read it as a seat, and a
    # host job raises no banner.
    export CC_CMDS_SESSION_NOTIFY=0
    exec "$bin" -p "/cc-cmds:autopilot --successor $SC_SRC" --session-id "$sid"
  ) > "$SC_D/session.log" 2>&1 < /dev/null &
  child=$!
  t0=$(date -u +%s); kill_at=""
  while kill -0 "$child" 2>/dev/null; do
    if [ -z "$kill_at" ] && [ $(( $(date -u +%s) - t0 )) -ge "$SC_SESSION_SECONDS" ]; then
      kill -TERM "$child" 2>/dev/null
      kill_at=$(( $(date -u +%s) + SC_KILL_GRACE_SECONDS ))
    elif [ -n "$kill_at" ] && [ "$(date -u +%s)" -ge "$kill_at" ]; then
      kill -KILL "$child" 2>/dev/null
    fi
    sleep 1
  done
  wait "$child" 2>/dev/null || true
  n=$(sc_own_claim "$SC_D" "$sid") || return 0
  SC_CLAIM_N=$n
  st=$(sc_rec_get "$SC_SRC" 상태)
  if succ=$(sc_own_commit "$SC_D" "$sid"); then
    if [ "$st" != "열었음" ]; then
      sc_decide "$SC_D" "$sid" 호스트 '열지 않음' '' '' '동결 중단' '' null \
        '. + {"후속": $succ}' --arg succ "$succ" || rc=$?
    fi
  elif [ "$st" = "대기 중" ] && [ "$(sc_rec_get "$SC_SRC" '대기 종류')" = "세션 판단" ]; then
    tries=$(sc_rec_get "$SC_SRC" 시도); tries=$(( ${tries:-0} + 1 ))
    if [ "$tries" -ge 2 ]; then
      sc_decide "$SC_D" "$sid" 호스트 '판정 누락' '' '' '판정 세션 실패' '' null \
        '. + {"시도": $n}' --argjson n "$tries" || rc=$?
    else
      sc_put "$SC_D" "$sid" '. + {"시도": $n}' --argjson n "$tries" || rc=$?
    fi
  fi
  sc_release "$SC_D" "$n"
  return "$rc"
}

# ---------------------------------------------------------------------------
# report, followup and pending — the first two write nothing at all, `pending`
# nothing but a missing `applied-at`.
# ---------------------------------------------------------------------------

sc_ledger_end_epoch() {
  # sc_ledger_end_epoch <ledger> — when the gate ended the run, from the ledger
  # of a run whose directory was reclaimed. The ending row carries no time, so
  # it is the file's modification time. 1 without an ending row.
  grep -qE '^- `자율 승인` .*\| 결정=종료 \|' "$1" 2>/dev/null || return 1
  cc_mtime "$1"
}

sc_reason_text() {
  # The reason as one line per item: `금지선<TAB>L7<TAB>…` reads `L7 …`.
  printf '%s\n' "$1" | awk -F '\t' 'NF == 0 { next } $1 == "금지선" { $1 = ""; sub(/^\t/, ""); gsub(/\t/, " "); print; next } { print }' OFS='\t'
}

sc_first_line() {
  # sc_first_line <source> <ledger> <run dir> <now> — the report's first line,
  # then any further reason lines. Prints nothing for a run it cannot place.
  local id="$1" ledger="$2" rd="$3" now="$4" f st wk q nq why err off="" de="" ap man succ who go ended=0 scan
  f=$(sc_rec "$id")
  [ -e "$SC_OFF" ] && off=" (호스트 자동 판정 꺼짐)"
  err=$(sed -n '1p' "$SC_ROOT/$id/error" 2>/dev/null)
  if [ -f "$f" ]; then
    st=$(sc_rec_get "$id" 상태); wk=$(sc_rec_get "$id" '대기 종류')
    case "$st" in
      열었음)
        succ=$(sc_rec_get "$id" 후속); who=$(sc_rec_get "$id" 담당); go=$(sc_rec_get "$id" 기동)
        if [ "$go" = "대기" ]; then why="대기($(sc_rec_get "$id" '갱신 시각')부터)"
        elif sc_successor_started "$(sc_rec_get "$id" 베이스)" "$succ"; then why="$go"
        else why="$go(교대 기동 없음 · 시도 $(sc_start_count "$id" "$succ")회)"
        fi
        printf '후속 판정: 열었음 — 후속 %s · 담당 %s · 기동 %s' "$succ" "$who" "$why"
        # A follow-up a newer marker replaced waits for a start that never comes.
        if [ "$go" = "대기" ] && ! sc_current_successor "$SC_ROOT/$id" "$succ"; then
          printf ' (더 새 개설 표지로 대체됨 — 기동하지 않음)'
        elif [ "$go" = "대기" ]; then
          printf '%s' "$off"
        fi
        printf '\n' ;;
      '열지 않음')
        why=$(sc_reason_text "$(jq -r '.["사유"] // ""' "$f")")
        printf '후속 판정: 열지 않음 — %s\n' "$(printf '%s\n' "$why" | sed -n '1p')"
        printf '%s\n' "$why" | sed -n '2,$p' | sed 's/^/  /' ;;
      '대기 중')
        if sc_wait_cut "$id" "$now"; then
          printf '후속 판정: 대기 끊김 — %s · 마지막 갱신 %s%s\n' "$wk" "$(sc_rec_get "$id" '갱신 시각')" "$off"
        elif [ "$wk" = "사람 답" ]; then
          q=$(jq -r '.["질문"][0]["질문"] // ""' "$f"); nq=$(jq -r '(.["질문"] // []) | length' "$f")
          printf '후속 판정: 대기 중 — 사람 답 · %s' "$q"
          [ "$nq" -gt 1 ] && printf ' 외 %s건' $((nq - 1))
          printf '\n'
        elif [ "$wk" = "시작 하한" ]; then
          printf '후속 판정: 대기 중 — 시작 하한 · %s%s\n' "$(sc_rec_get "$id" '다시 볼 시각')" "$off"
        else
          printf '후속 판정: 대기 중 — %s · 갱신 %s%s\n' "$wk" "$(sc_rec_get "$id" '갱신 시각')" "$off"
        fi ;;
      '판정 누락')
        why=$(sc_rec_get "$id" 사유)
        printf '후속 판정: 판정 누락 — %s%s\n' "$why" "${err:+ · $err}" ;;
      *) printf '후속 판정: 판정 누락 — 기록을 읽지 못함\n' ;;
    esac
    return 0
  fi
  if [ -d "$rd" ]; then
    [ ! -e "$rd/done" ] || { ended=1; de=$(sc_done_epoch "$rd" 2>/dev/null || true); }
  elif de=$(sc_ledger_end_epoch "$ledger" 2>/dev/null); then ended=1
  fi
  if [ "$ended" = "0" ]; then
    printf '후속 판정: 대상 아님 — 게이트가 끝낸 런이 아님\n'; return 0
  fi
  man="${ledger%.md}.plan.md"
  if ! sc_consented "$man"; then
    printf '후속 판정: 대상 아님 — 재킥오프 동의 없음\n'; return 0
  fi
  ap=$(sc_applied_epoch 2>/dev/null || true)
  if [ -z "$ap" ] || { [ -n "$de" ] && [ "$de" -lt "$ap" ]; }; then
    printf '후속 판정: 대상 아님 — 적용 전에 끝남\n'; return 0
  fi
  if [ -d "$rd" ] && ! sc_knows_record "$rd" && [ "$(sc_seat_state "$rd")" != "없음" ]; then
    printf '후속 판정: 대상 아님 — 이 판정을 모르는 버전으로 시작함\n'; return 0
  fi
  if [ -n "$de" ] && [ $((now - de)) -lt "$SC_MISS_SECONDS" ]; then
    printf '후속 판정: 판정 전 — 종료 뒤 10분이 지나지 않음\n'; return 0
  fi
  scan=$(sed -n '1p' "$SC_ROOT/last-scan" 2>/dev/null)
  printf '후속 판정: 판정 누락 — 판정 기록 없음 · 마지막 훑기 %s%s%s\n' "${scan:-없음}" "${err:+ · $err}" "$off"
}

sc_cmd_report() {
  local ledger="$1" id="$2"
  sc_valid_id "$id" || sc_usage "런 id 가 아니다: $id"
  sc_first_line "$id" "$ledger" "$SC_RUN_ROOT/$id" "$(sc_now)"
}

sc_cmd_followup() {
  # The run to re-kick instead of a source whose follow-up started, and nothing
  # when none did.
  local c
  c=$(sc_followup_chain "$SC_SRC" "$SC_BASE") || return 0
  printf '%s\n' "$c"
}

sc_reopen_hint() {
  # sc_reopen_hint <run id> <base> — the tail of a `pending` line whose source
  # has a started follow-up: a re-kickoff of the source is refused, one of the
  # last run is not.
  local c
  c=$(sc_followup_chain "$1" "$2") || return 0
  printf ' · 다시 열려면 「다시 %s」' "${c#*"$TAB"}"
}

sc_cmd_pending() {
  local base="${1%/}" now ap rows="" id f b rd ledger line grp key de why seen=" "
  now=$(sc_now)
  ap=$(sc_applied_epoch 2>/dev/null || true)
  for f in "$SC_ROOT"/*/record.json; do
    [ -f "$f" ] || continue
    b=$(jq -r '.["베이스"] // empty' "$f" 2>/dev/null); [ "${b%/}" = "$base" ] || continue
    id=$(jq -r '.["원천"] // empty' "$f"); sc_valid_id "$id" || continue
    key=$(sc_epoch "$(jq -r '.["처음 시각"] // empty' "$f")"); [ -n "$key" ] || continue
    [ $((now - key)) -le $((SC_PENDING_DAYS * 86400)) ] || continue
    if [ "$(jq -r '.["상태"]' "$f")" = "열지 않음" ]; then
      why=$(jq -r '.["사유"] // ""' "$f")
      printf '%s\n' "$why" | grep -qE "^금지선${TAB}(L2|L3)${TAB}" && continue
    fi
    ledger=$(jq -r '.["원장"] // empty' "$f")
    line=$(sc_first_line "$id" "$ledger" "$SC_RUN_ROOT/$id" "$now" | sed -n '1p')
    seen="$seen$id "
    case "$line" in
      '후속 판정: 판정 누락'*) grp=0 ;;
      '후속 판정: 대기 중 — 사람 답'*) grp=1 ;;
      '후속 판정: 대기 끊김'*) grp=2 ;;
      *) grp=3 ;;
    esac
    rows="$rows$grp$TAB$key$TAB$id$TAB${line#후속 판정: }$(sc_reopen_hint "$id" "$base")
"
  done
  for rd in "$SC_RUN_ROOT"/*; do
    [ -e "$rd/done" ] || continue
    id=$(basename "$rd")
    case "$seen" in *" $id "*) continue ;; esac
    ledger=$(sed -n '1p' "$rd/ledger-path" 2>/dev/null)
    b=$(sc_base_of_ledger "$ledger") || continue
    [ "$b" = "$base" ] || continue
    de=$(sc_done_epoch "$rd" 2>/dev/null || true); [ -n "$de" ] || continue
    [ $((now - de)) -le $((SC_PENDING_DAYS * 86400)) ] || continue
    [ -n "$ap" ] && [ "$de" -lt "$ap" ] && continue
    line=$(sc_first_line "$id" "$ledger" "$rd" "$now" | sed -n '1p')
    case "$line" in '후속 판정: 판정 누락'*) ;; *) continue ;; esac
    rows="${rows}0$TAB$de$TAB$id$TAB${line#후속 판정: }$(sc_reopen_hint "$id" "$base")
"
  done
  [ -n "$rows" ] || return 0
  printf '%s' "$rows" | sort -t "$TAB" -k1,1n -k2,2nr \
    | awk -F '\t' -v max="$SC_PENDING_MAX" '
        { n++; l[n] = "- " $3 " — " $4 }
        END {
          if (n <= max) { for (i = 1; i <= n; i++) print l[i]; exit }
          for (i = 1; i < max; i++) print l[i]
          printf "외 %d건\n", n - (max - 1)
        }'
}

# ---------------------------------------------------------------------------
# Entry.
# ---------------------------------------------------------------------------

[ "${SUCCESSOR_SOURCE_ONLY:-0}" = "1" ] && return 0 2>/dev/null

sc_main() {
  local cmd="${1:-}" src="" base="" actor="" asked="" timeout="" ground="" question="" succ="" over=0
  [ -n "$cmd" ] || sc_usage "명령이 없다"
  shift
  case "$cmd" in report|followup) ;; *) sc_applied ;; esac
  case "$cmd" in
    report)
      [ $# -eq 2 ] || sc_usage "report <원장> <런 id>"
      sc_cmd_report "$1" "$2"; return ;;
  esac
  while [ $# -gt 0 ]; do
    if [ "$1" = "--take-over" ]; then over=1; shift; continue; fi
    [ $# -ge 2 ] || sc_usage "$1 에 값이 없다"
    case "$1" in
      --source) src="$2" ;;
      --base) base="$2" ;;
      --actor) actor="$2" ;;
      --asked) asked="$2" ;;
      --timeout) timeout="$2" ;;
      --ground) ground="$2" ;;
      --question) question="$2" ;;
      --successor) succ="$2" ;;
      *) sc_usage "알 수 없는 인자: $1" ;;
    esac
    shift 2
  done
  SC_ARG_ACTOR="$actor"
  [ "$over" = "0" ] || { [ "$cmd" = "judge" ] && [ "$actor" = "사람" ]; } \
    || sc_usage "--take-over 는 judge --actor 사람 에만 쓴다"
  case "$cmd" in
    scan) sc_cmd_scan; return ;;
    pending) [ -n "$base" ] || sc_usage "pending --base <base>"; sc_cmd_pending "$base"; return ;;
  esac
  sc_valid_id "$src" || sc_usage "--source 가 런 id 가 아니다: $src"
  if [ -n "$base" ]; then sc_paths "$src" "$base"
  elif sc_paths_from_record "$src"; then :
  elif base=$(sc_base_of_ledger "$(sed -n '1p' "$SC_RUN_ROOT/$src/ledger-path" 2>/dev/null)"); then
    # No record yet: the base the run's own `ledger-path` names.
    sc_paths "$src" "$base"
  else
    sc_usage "$cmd 에는 --base 가 필요하다 (기록도 런의 ledger-path 도 없다)"
  fi
  case "$cmd" in
    judge)
      case "$actor" in 좌석|호스트|사람) ;; *) sc_usage "judge --actor 는 좌석·호스트·사람 중 하나다" ;; esac
      sc_cmd_judge "$actor" "$asked" "$over" ;;
    await)
      case "$timeout" in ''|*[!0-9]*) sc_usage "await --timeout <초>" ;; esac
      sc_cmd_await "$timeout" ;;
    hold) sc_cmd_hold ;;
    decline) sc_cmd_decline "$ground" ;;
    ask) sc_cmd_ask "$question" ;;
    release) sc_cmd_release ;;
    commit) sc_cmd_commit "$succ" ;;
    opened) sc_cmd_opened "$ground" ;;
    started)
      [ -n "$succ" ] || sc_usage "started 에는 --successor 가 필요하다"
      sc_valid_id "$succ" || sc_usage "--successor 가 런 id 가 아니다: $succ"
      sc_cmd_started "$succ" ;;
    session) sc_cmd_session ;;
    followup) sc_cmd_followup ;;
    *) sc_usage "알 수 없는 명령: $cmd" ;;
  esac
}

sc_main "$@"
