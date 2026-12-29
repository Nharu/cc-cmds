#!/usr/bin/env bash
# lint-bash-portability: self-skip
# One fixture, four consumers, one answer.
#
# WHY THIS SUITE EXISTS SEPARATELY. Each consumer's own suite isolates it, and
# four isolated suites can all be green while the four answers disagree — that
# is not hypothetical, it is what was measured before the shared predicate
# existed: 21 pid files, 5 live processes, and a render reporting a live stage
# for a run whose recorded pid was dead. Agreement is a property OF THE SET, so
# it needs an assertion that holds the set.
#
# THE CONSUMERS ARE FOUR, NOT THREE. `snapshot --render`, termination condition
# 7, the status line, and the watcher's `live_stages()`. The fourth is the one
# the shared predicate was modelled on, so leaving it out would exempt the very
# implementation that set the standard.
#
# Usage: bash scripts/test-liveness-agreement.sh

set -uo pipefail

# THE RUN NOTIFIER IS OFF FOR THIS WHOLE PROCESS. The gate, the driver and the
# watcher all raise real banners, and their fire path prepends the Homebrew
# directories to PATH itself — so a stub this suite puts on PATH is shadowed by
# whatever is really installed, and an ordinary `make test` reaches the user.
# Measured on this tree: two banners arrived from a test run, one with sound.
#
# Exported rather than set per call, because the call sites cannot be made
# exhaustive — a new invocation is a normal thing to write and would silently
# not carry the guard. This suite asserts nothing about banner content, so
# turning the channel off costs it nothing.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
# The dashboard server is off for the same reason: the gate's run-open branch
# starts one, and nothing in this suite stops it.
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
# A suite started inside a pipeline stage inherits the run's `CC_PIPELINE_*`
# names, and the gate calls below would read that run's manifest and ledger.
# Cleared by prefix, so a name the gate starts exporting later goes too.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done


script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
LIVENESS="$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"
GATE="$repo_root/plugins/cc-cmds/orchestrator/gate.sh"
WATCH="$repo_root/plugins/cc-cmds/orchestrator/watch.sh"
SL="$repo_root/plugins/cc-cmds/orchestrator/statusline.sh"
PANE="$repo_root/plugins/cc-cmds/orchestrator/run-pane.sh"
COLLECT="$repo_root/plugins/cc-cmds/orchestrator/collect-run-metrics.sh"
CHECKS="$repo_root/plugins/cc-cmds/orchestrator/checks.sh"
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-liveness-agree.XXXXXX")
XDG_STATE_HOME="$WORK/state"
export XDG_STATE_HOME
mkdir -p "$XDG_STATE_HOME"
trap 'fx_reap; rm -rf "$WORK"' EXIT

# The watcher's banners must not reach a person from a test run.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/terminal-notifier" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$WORK/bin/terminal-notifier"
PATH="$WORK/bin:$PATH"
CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1
export PATH CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# --- the four readings ------------------------------------------------------

read_shared() {
  # The predicate itself — the number the other three are supposed to equal.
  CC_RD="$1" bash -c '. "$0"; cc_live_stages "$CC_RD"' "$LIVENESS"
}

read_condition7() {
  # Termination condition 7, run as the gate's own source text. Extracting the
  # function is what lets this be a RUNTIME reading rather than a claim about
  # the file: driving the real verb would need a manifest and an origin
  # worktree, and neither is what this suite is asking about.
  local fn
  fn=$(sed -n '/^gate_live_stages() {/,/^}/p' "$GATE")
  [ -n "$fn" ] || { printf 'EXTRACT-FAILED'; return 0; }
  RUN_DIR="$1" CC_LIV="$LIVENESS" CC_FN="$fn" \
    bash -c '. "$CC_LIV"; eval "$CC_FN"; gate_live_stages'
}

read_watcher() {
  # The watcher publishes its count in the heartbeat, every pass, even on the
  # passes where an arm fires.
  bash "$WATCH" --run-dir "$1" --ledger "$2" --once >/dev/null 2>&1
  sed -n 's/.*스테이지 \([0-9][0-9]*\)개.*/\1/p' "$1/watch.heartbeat" 2>/dev/null | sed -n '1p'
}

read_statusline() {
  # The status line does not print a count — it prints ONE NAME, the segment it
  # sets beside the glyph, so the observable to read back is that name and the
  # question to ask of it is whether it belongs to a stage the predicate counts.
  #
  # Folding the output to `0` / `1+` and comparing against a literal was worse
  # than weak, it was green on the wrong answer: a row naming a segment whose
  # process had died still started with the glyph, so it folded to `1+` and
  # passed. Reading the name is what makes this consumer's reading say the same
  # thing as the other three instead of merely not contradicting them.
  #
  # THE SETTLING LINE SHARES THE GLYPH. `⟳ <rid> 정산 중` puts a word where the
  # segment name sits, so reading the token after the run id would report a
  # segment called 「정산」. That line is read back as the state token it stands
  # for, and so is the finished line, so the settlement fixtures below can be
  # compared against the readers that answer with a token.
  local sid="$1" out rest
  out=$(fx_statusline_stdin "$sid" | bash "$SL")
  case "$out" in
    *"스테이지 0"*) printf '0' ;;
    "⟳"*)
      rest=${out#⟳ }        # the glyph
      rest=${rest#* }       # the run id
      case "$rest" in
        "정산 중"*) printf '정산중' ;;
        *)          printf '%s' "${rest%% *}" ;;
      esac
      ;;
    "✓ "*" 종료"*) printf '종단' ;;
    *)             printf 'other:%s' "$out" ;;
  esac
}

read_pane() {
  # The status pane's helper takes its run from the status line's fields row,
  # so the two can only disagree if that borrowing breaks. Its head row carries
  # the run id in the fourth field.
  bash "$PANE" "$1" | sed -n '1p' | cut -f4
}

read_statusline_rid() {
  # The status line's second token, read the way the pane's contract names it.
  fx_statusline_stdin "$1" | bash "$SL" | cut -d' ' -f2
}

# ---------------------------------------------------------------------------
# Fixture A — one live stage among a dead one and a reused pid.
#
# All three shapes in ONE directory on purpose: a consumer that tests only
# `kill -0` counts 2 here, one that counts pid files counts 3, and the correct
# answer is 1. Split across three fixtures, each wrong consumer would still be
# right about one of them.
# ---------------------------------------------------------------------------
fx_mkrun agree-a; fx_ledger_path; fx_session_index sess-a agree-a
fx_segment S1 실행중
fx_stage_live S1
fx_stage_dead S2
fx_stage_reused S3
# THE LIVE STAGE IS DELIBERATELY THE OLDEST. The status line picks the newest
# pid file among the stages the predicate counts, and the three files above are
# written inside one epoch second — `date -r` has no finer resolution, so all
# three tie and the strict `>` leaves the FIRST glob entry standing. That entry
# is `S1`, which is the right answer arrived at by glob order rather than by the
# filter, and the assertion below therefore passes just as well with the filter
# deleted. Ageing the live one puts the dead stage and the reused pid strictly
# ahead of it, so an unfiltered pick names one of THEM and the assertion fails.
fx_age_file "$FX_RUN_DIR/S1.pid" 5
fx_heartbeat 0 5
RD_A="$FX_RUN_DIR"; LG_A="$FX_LEDGER"

n=$(read_shared "$RD_A")
check "A 공용 술어 — 셋 중 하나만 살아 있다" "$n" "1"
check "A 종료 조건 7 이 같은 수를 본다" "$(read_condition7 "$RD_A")" "$n"
check "A 워처가 같은 수를 본다" "$(read_watcher "$RD_A" "$LG_A")" "$n"
# The other three answer with a number; this one answers with the name it is
# about to show a person. Naming S2 or S3 here would be the same disagreement
# the numbers are checked for, wearing a different type.
check "A 상태줄이 도는 중으로 싣는 이름이 그 살아 있는 하나다" "$(read_statusline sess-a)" "S1"

# ---------------------------------------------------------------------------
# Fixture B — the same directory minus the live stage. Every consumer must flip
# together; a reading that is right about A and wrong about B is a reading that
# happened to agree once.
# ---------------------------------------------------------------------------
fx_mkrun agree-b; fx_ledger_path; fx_session_index sess-b agree-b
fx_segment S1 실행중
fx_stage_dead S2
fx_stage_reused S3
fx_heartbeat 0 5
RD_B="$FX_RUN_DIR"; LG_B="$FX_LEDGER"

n=$(read_shared "$RD_B")
check "B 공용 술어 — 죽은 pid 와 재사용 pid 는 0 이다" "$n" "0"
check "B 종료 조건 7 이 같은 수를 본다" "$(read_condition7 "$RD_B")" "$n"
check "B 워처가 같은 수를 본다" "$(read_watcher "$RD_B" "$LG_B")" "$n"
check "B 상태줄이 같은 수를 본다" "$(read_statusline sess-b)" "0"

# ---------------------------------------------------------------------------
# The status pane names the same run as the status line, on every fixture here
# that a session index points at. Each is pinned to its run id as well, so a
# pair that both fell back to "no run" cannot agree its way to green.
# ---------------------------------------------------------------------------
for _pr in sess-a:agree-a sess-b:agree-b; do
  _ps=${_pr%%:*}; _pw=${_pr#*:}
  check "패널이 상태 표시줄과 같은 런을 고른다 ($_ps)" "$(read_pane "$_ps")" "$(read_statusline_rid "$_ps")"
  check "그 런이 픽스처의 런이다 ($_ps)" "$(read_pane "$_ps")" "$_pw"
done

# And the same KIND for the running stage: the status line's kind slot and the
# pane's running detail both read `cc_stage_kind`. One fixture has a `.kind`
# that differs from the last stage-result, the other has none, so each source
# of the kind is the answer once. Each is pinned to its expected kind as well.
read_sl_kind() {
  # The token after the segment on the `⟳ <rid> <seg> <kind> <elapsed>` line.
  fx_statusline_stdin "$1" | bash "$SL" | cut -d' ' -f4
}
read_pane_kind() {
  # The first word of the running segment's detail row.
  bash "$PANE" "$1" | awk -F'\t' '$1 == "seg-detail" { s = $4; sub(/^ +/, "", s); split(s, w, " "); print w[1]; exit }'
}
fx_mkrun agree-kind1; fx_ledger_path; fx_session_index sess-k1 agree-kind1
fx_segment S1 실행중
fx_row 'stage-result' "세그먼트=S1" "스테이지=S1" "종류=review" "종료 코드=0" "실행 버전=1"
fx_stage_live S1; fx_stage_meta S1 implement 2
fx_heartbeat 0 5
fx_mkrun agree-kind2; fx_ledger_path; fx_session_index sess-k2 agree-kind2
fx_segment S1 실행중
fx_row 'stage-result' "세그먼트=S1" "스테이지=S1" "종류=review" "종료 코드=0" "실행 버전=1"
fx_stage_live S1
fx_heartbeat 0 5
for _pk in sess-k1:implement sess-k2:review; do
  _ps=${_pk%%:*}; _pw=${_pk#*:}
  check "패널의 종류가 상태 표시줄의 종류와 같다 ($_ps)" "$(read_pane_kind "$_ps")" "$(read_sl_kind "$_ps")"
  check "그 종류가 기대한 출처의 것이다 ($_ps)" "$(read_pane_kind "$_ps")" "$_pw"
done

# ---------------------------------------------------------------------------
# The pane's row functions number what the run verdict counts.
#
# Each fixture holds the case where a reader that took a shortcut would come
# apart from the count, and the shortcut's answer is asserted to differ — so the
# equality cannot hold merely because the fixture was too plain to separate
# anything.
# ---------------------------------------------------------------------------
fx_mkrun agree-rows
fx_segment S1 실행중
# A merge that still owes its apply: terminal by its 상태 field, in flight by
# the count. Read off the second field, this is the case a reader gets wrong.
fx_row 'segment' "id=S2" "상태=머지됨" "적용=대기" "워크트리=$FX_RUN_DIR"
fx_segment S3 완료
fx_segment S4 park
# `A1` resolved and `A10` still waiting: a substring match on the id makes the
# resolution of one the last row of the other.
fx_approval A1 대기
fx_approval A10 대기
fx_approval A1 승인
fx_approval A2 대기
LG_R="$FX_LEDGER"
. "$LIVENESS"
n_open=$( { cc_segment_states "$LG_R" || true; } | awk -F'\t' '$3 == "open"' | grep -c . || true)
check "cc_segment_states 의 open 줄 수가 cc_nonterminal_segments 와 같다" "$n_open" "$(cc_nonterminal_segments "$LG_R")"
check "그 수가 머지됨+적용=대기 를 센다 (둘)" "$n_open" "2"
# A function rather than an inline loop: bash 3.2 cannot parse a `case` arm's
# `)` inside a command substitution.
count_by_state_field() {
  local _i _s _v
  while IFS="$(printf '\t')" read -r _i _s _v; do
    case " $TERMINAL_SEGMENT_STATES " in
      *" $_s "*) ;;
      *) printf '%s\n' "$_i" ;;
    esac
  done
}
n_by_state=$( { cc_segment_states "$LG_R" || true; } | count_by_state_field | grep -c . || true)
if [ "$n_by_state" != "$n_open" ]; then
  ok "대조 — 상태 칸으로 세면 이 픽스처에서 수가 갈라진다 (${n_by_state} ≠ ${n_open})"
else
  bad "대조 픽스처" "상태 칸으로 센 수가 같다 — 픽스처가 셋째 칸의 판정을 시험하지 못한다"
fi
n_rows=$( { cc_open_approval_rows "$LG_R" || true; } | grep -c . || true)
check "cc_open_approval_rows 의 줄 수가 cc_open_approvals 와 같다" "$n_rows" "$(cc_open_approvals "$LG_R")"
check "그 줄이 A10 과 A2 다" "$( { cc_open_approval_rows "$LG_R" || true; } | cut -f1 | LC_ALL=C sort | paste -sd, -)" "A10,A2"
n_naive=$(grep -E '^- `승인`' "$LG_R" | grep -c '상태=대기' || true)
if [ "$n_naive" != "$n_rows" ]; then
  ok "대조 — 대기 행을 그대로 세면 수가 갈라진다 (${n_naive} ≠ ${n_rows})"
else
  bad "대조 픽스처" "대기 행 수가 같다 — 픽스처가 id 별 마지막 행 규칙을 시험하지 못한다"
fi

# ---------------------------------------------------------------------------
# The render's reading, which cannot be driven without a manifest.
#
# Asserted on the call site rather than on a run, and the difference is stated
# plainly: this shows the render DELEGATES, not that it agrees at runtime. The
# two other gate readings above are runtime, and the delegation is a single
# line, so what is left uncovered is that one line.
# ---------------------------------------------------------------------------
if grep -qF 'n_live=$(cc_live_stages "$RUN_DIR")' "$GATE"; then
  ok "snapshot --render 가 공용 술어에 위임한다"
else
  bad "render 위임" "호출부가 바뀌었다 — 사본이 생겼는지 확인할 것"
fi

# ---------------------------------------------------------------------------
# No consumer keeps a predicate of its own. This is what makes the agreement
# above durable rather than a coincidence of today's code: a second `kill -0`
# in any of these files is a fourth answer waiting to happen.
# ---------------------------------------------------------------------------
# Comments are stripped first, and that is not a convenience: all three files
# EXPLAIN why `kill -0` on its own is not enough, so a naive count finds the
# prose that documents the absence and reports it as the thing it documents.
# Cutting at the first `#` keeps every executable occurrence — a real call with
# a trailing comment still survives the cut — so the strictness is unchanged.
#
# ONE NAMED EXCEPTION, AND IT IS PINNED TO WHAT IT ASKS. The status line's fast
# path runs before `liveness.sh` is sourced and asks one question no predicate
# there answers for it: whether the observer's recorded pid answers. That test
# lives in `sl_observer_answers` alone, its body is cut before the count, and the
# assertions after the loop hold it to its one use — a single call, on the pid
# read from `observer.pid` — so a stage or run judgement routed through it is a
# red here rather than a quiet fourth answer.
for f in "$GATE" "$WATCH" "$SL"; do
  n=$(sed 's/#.*//' "$f" | awk '/^sl_observer_answers\(\) \{/ { skip = 1 } !skip { print } skip && /^}/ { skip = 0 }' \
    | grep -c 'kill -0' || true)
  check "$(basename "$f") 는 자기 라이브니스 판정을 갖지 않는다" "$n" "0"
done
check "statusline.sh 의 관측기 존재 검사는 kill -0 한 줄뿐이다" \
  "$(sed -n '/^sl_observer_answers() {/,/^}/p' "$SL" | sed 's/#.*//' | grep -c 'kill -0' || true)" 1
check "statusline.sh 의 관측기 존재 검사는 한 곳에서만 불린다" \
  "$(sed 's/#.*//' "$SL" | grep -v '^sl_observer_answers() {' | grep -c 'sl_observer_answers' || true)" 1
check "그 한 곳은 observer.pid 에서 읽은 pid 를 묻는다" \
  "$(sed 's/#.*//' "$SL" | grep -B2 'sl_observer_answers "\$p"' | grep -c 'observer.pid' || true)" 1

# ---------------------------------------------------------------------------
# The run-scope block census is a SET operation, so it carries the same
# collation hazard as the fingerprint — and it is worse when it folds.
#
# `사유` is Korean free text by contract. Under `en_US.UTF-8` every Hangul
# syllable weighs the same, so two reasons with the same non-Hangul shape and
# the same syllable counts compare equal and `sort -u` keeps only whichever came
# first in the ledger.
#
# BOTH VALUES BELOW ARE ONES THIS FIELD IS ACTUALLY WRITTEN WITH — the gate's
# surface check writes `사유=강제 표면 이동` and the driver's adoption floor
# writes `자동 채택 미달` — and they collide because each is two spaces and
# 2-2-2 syllables. An invented pair would demonstrate the collation and not the
# hazard; the hazard is that the vocabulary this field already carries holds a
# colliding pair, so the fold is reachable without anybody adding a word.
#
# What makes it a merge blocker rather than a display bug is WHICH one survives.
# The resolved block is written first, so it is the one kept, and the strongest
# block this system has — the one raised when a file the boundary rests on was
# edited — is counted as zero. The run becomes eligible to propose an ending
# with that block still open, and nothing reports anything.
#
# Asserted under `en_US.UTF-8` explicitly rather than under whatever this runner
# has, because a suite that happens to run under C would pass with the pin gone.
FX_BLK="$WORK/blocked-census.md"
{
  printf -- '- `blocked` | 스코프=run | 원인=불명 | 사유=자동 채택 미달 | prev=x\n'
  printf -- '- `blocked` | 스코프=run | 원인=해소 | 사유=자동 채택 미달 | prev=x\n'
  printf -- '- `blocked` | 스코프=run | 원인=불명 | 사유=강제 표면 이동 | prev=x\n'
} > "$FX_BLK"
n=$(LC_ALL=en_US.UTF-8 bash -c '. "$1"; cc_unresolved_blocked "$2" | grep -c .' \
      _ "$LIVENESS" "$FX_BLK" || true)
check "해소된 블록이 미해소 블록을 가리지 않는다 (en_US 콜레이션)" "$n" "1"
got=$(LC_ALL=en_US.UTF-8 bash -c '. "$1"; cc_unresolved_blocked "$2"' \
        _ "$LIVENESS" "$FX_BLK" | sed -n 's/.*\t//p')
check "남는 것이 강제 표면 이동이다" "$got" "강제 표면 이동"

# AND THE PAIR IS REQUIRED TO BE REAL VOCABULARY OF THIS FIELD, not said to be.
# The paragraph above is the whole difference between this fixture reporting a
# hazard and it demonstrating a collation rule, and a paragraph is exactly the
# part that stays behind when the vocabulary moves: the pair this one replaced
# named a string that turns up only as a park's 관측, and every assertion here
# stayed green while the sentence underneath them was false.
#
# A BARE SUBSTRING SEARCH DOES NOT SEPARATE THOSE TWO, so it was still the wrong
# question one layer down. Measured: put the discarded value back into the
# fixture and into the search and this suite stays green — it does occur, just
# as a park's fifth argument rather than its fourth. The search is therefore
# anchored on the FIELD, in the two spellings the product writes it in: `사유=`
# where a row is appended by name, and the fourth positional of a `park` where
# the driver calls one. A value that only ever occupies some other argument
# matches neither. Comments are cut first because one of these files carries the
# paragraph that names both values.
for _sy in '자동 채택 미달' '강제 표면 이동'; do
  _sy_n=$(sed 's/#.*//' \
        "$repo_root/plugins/cc-cmds/orchestrator/gate.sh" \
        "$repo_root/plugins/cc-cmds/orchestrator/run.sh" \
      | grep -cE "(사유=|park([[:space:]]+[^[:space:]]+){3}[[:space:]]+\")$_sy" || true)
  if [ "${_sy_n:-0}" -gt 0 ]; then
    ok "'$_sy' 는 제품이 이 필드에 실제로 쓰는 값이다 (${_sy_n}곳)"
  else
    bad "충돌쌍 어휘" "'$_sy' 를 사유 자리에 쓰는 곳이 코드에 없다 — 이 쌍은 콜레이션만 보이고 위험은 보이지 않는다"
  fi
done

# ---------------------------------------------------------------------------
# Agreement across LOCALES, not just across consumers.
#
# The four consumers share one predicate, so they cannot disagree about code —
# but they are four processes with four environments, and the fingerprint they
# compare is a date that `ps` localises. Measured: a stage recorded from a shell
# exporting `LC_ALL=ko_KR.UTF-8` wrote `2026년 9월 4일 금요일 00시 35분 25초`,
# and a reader that had cleared `LC_ALL` computed `Fri Sep 4 00:35:25 2026` for
# the same process, so the compare failed and a running stage read as dead. The
# driver clears `LC_ALL` at startup and the watcher does not, which is exactly a
# writer and a reader that disagree.
#
# Nothing errors when this breaks — it UNDER-counts, and an under-count lets a
# run declare itself finished while a stage is still running. The consumer-level
# assertions above cannot see it: they run in one process, so both sides of the
# compare fold the same way and agree on a wrong answer.
#
# Written across a real process boundary with a real locale on each side, since
# reading the pin out of the source would only re-assert the line that was
# already there and wrong.
fx_mkrun agree-loc
fx_stage_live S1
RD_L="$FX_RUN_DIR"
for lc in ko_KR.UTF-8 en_US.UTF-8 C; do
  got=$(LC_ALL="$lc" bash -c '. "$1"; cc_live_stages "$2"' _ "$LIVENESS" "$RD_L")
  check "지문이 로케일에 불변이다 (읽는 쪽 LC_ALL=$lc)" "$got" "1"
done
# The loop above varies the READER. The WRITER needs its own assertion, and the
# first version of it was hollow in two ways at once — it is kept described here
# because the shape is easy to write again.
#
# It read the fixture's own recorded byte and asked whether they were ASCII. But
# (1) the bytes it measured came from the FIXTURE's capture, not from either of
# the product's two, so reverting both product captures left it green; and (2)
# it never varied the writer's locale, so an unpinned capture also produces
# ASCII whenever the suite happens to run somewhere the date is spelled in
# ASCII. Under mutation it passed. That is the tell, and it was visible in the
# mutation output at the time: an assertion that survives the removal of the
# thing it exists to check is not weak, it is absent.
#
# Replaced by two assertions that can fail. The first runs the fixture capture
# in a subprocess under a locale that spells dates in Hangul, so an unpinned
# capture produces non-ASCII there and is caught wherever this suite runs.
w=$(LC_ALL=ko_KR.UTF-8 bash -c '
  . "$1"; FX_RUN_DIR=$2; export FX_RUN_DIR
  fx_stage_live W >/dev/null 2>&1
  cat "$FX_RUN_DIR/W.start"
  kill "$(cat "$FX_RUN_DIR/W.pid")" 2>/dev/null
' _ "$repo_root/scripts/run-fixture.sh" "$RD_L")
# WHAT IS BEING MEASURED HAS TO BE SHOWN TO EXIST FIRST. `grep -c` over an
# empty input answers 0, so a capture that produced nothing passes the ASCII
# assertion by having nothing that could be non-ASCII — and everything that
# would make it produce nothing is an ordinary edit: the fixture function
# renamed, the spawner no longer writing `.start`, the sourcing failing. That
# is the same hollow shape the paragraph above says this assertion replaced.
# A fingerprint is a `ps -o lstart=` line and carries digits in every locale,
# so asking for one digit separates "ASCII" from "absent" without re-pinning
# the spelling this assertion is about.
case "$w" in
  *[0-9]*) ok "쓰는 쪽 픽스처가 실제로 지문을 남겼다 (빈 캡처가 ASCII 로 통과하지 않는다)" ;;
  *) bad "쓰는 쪽 픽스처 캡처" "W.start 에서 시각 지문을 읽지 못했다 — 이 자리가 비면 아래 단언이 잴 것이 없어진다" ;;
esac
nonascii=$(printf '%s' "$w" | LC_ALL=C grep -c '[^ -~]' || true)
check "한글 날짜 로케일에서 캡처해도 지문이 ASCII 다 (쓰는 쪽 픽스처)" "$nonascii" "0"

# The second covers what no fixture can reach: the product's own two captures
# live inside a stage spawn and a driver spawn, neither of which this suite can
# drive. So they are asserted on the source. A structural check is weaker than a
# behavioural one and is used here only because the alternative was the hollow
# assertion above — and unlike that one, this fails the moment either capture
# goes back to a variable that `LC_ALL` outranks.
lc_census() {
  # lc_census <파일> <패턴> — count the CODE lines that match. Comments are cut
  # first, the same treatment the `kill -0` census above applies and for the same
  # reason: all four files this is pointed at EXPLAIN why `LC_TIME` was not
  # enough, and quoting the rejected spelling inside that prose is the ordinary
  # way to write it. Counted naively the sentence documenting the absence is
  # reported as the thing it documents, and the error runs the other way too —
  # a capture demoted into a comment would still be counted as present.
  sed 's/#.*//' "$1" | grep -c "$2" || true
}

# THE CUT IS DRIVEN ON A FILE BUILT TO CARRY BOTH HAZARDS, because none of the
# four carries either one today: the cut can be deleted with all eight counts
# below unchanged and this suite green. That is the same shape as the hollow
# assertion this section replaced, one layer down — a guard whose only evidence
# is inputs that never exercise it.
_lc_fx="$WORK/lc-census-fixture.sh"
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' '# 이 파일의 핀은 `LC_ALL=C ps -o lstart=` 이며 `LC_TIME=C ps -o lstart=` 이 아니다.'
  printf '%s\n' 'LC_ALL=C ps -o lstart= -p "$1"'
  printf '%s\n' '# LC_ALL=C ps -o lstart= -p "$2"   — 주석으로 내려간 캡처'
} > "$_lc_fx"
check "부재를 설명하는 주석이 부재의 반대로 보고되지 않는다" \
  "$(lc_census "$_lc_fx" 'LC_TIME=C ps -o lstart=')" "0"
check "주석으로 내려간 캡처는 살아 있는 캡처로 세어지지 않는다" \
  "$(lc_census "$_lc_fx" 'LC_ALL=C ps -o lstart=')" "1"

# THE EXPECTED COUNT IS NOW ZERO FOR THE GATE AND THE DRIVER, and that is the
# assertion rather than a relaxation. Both re-spelled the capture inline beside
# `cc_proc_fingerprint`, so one rule had three spellings that matched by luck;
# `.start` is written through the function in both files now, so the capture
# exists in exactly ONE place. `run-fixture.sh` keeps its own — it is a fixture
# writing what the product would have written, deliberately independent so a
# broken product spelling cannot make the fixture agree with it.
lc_expected() {
  case "$(basename "$1")" in
    gate.sh|run.sh) printf '0' ;;
    *)              printf '1' ;;
  esac
}
for f in "$GATE" "$repo_root/plugins/cc-cmds/orchestrator/run.sh" "$LIVENESS" \
         "$repo_root/scripts/run-fixture.sh"; do
  n=$(lc_census "$f" 'LC_ALL=C ps -o lstart=')
  bad_n=$(lc_census "$f" 'LC_TIME=C ps -o lstart=')
  check "$(basename "$f") 의 지문 캡처 수가 기대와 같다 (게이트·드라이버는 liveness.sh 한 곳으로 접혔다)" "$n" "$(lc_expected "$f")"
  check "$(basename "$f") 에 LC_TIME 만 건 캡처가 남아 있지 않다" "$bad_n" "0"
done
# AND THE TWO THAT DROPPED TO ZERO CALL THE FUNCTION INSTEAD. A count of zero
# is also what deleting the write would produce, so the positive half has to be
# asserted beside it.
for f in "$GATE" "$repo_root/plugins/cc-cmds/orchestrator/run.sh"; do
  check "$(basename "$f") 가 지문을 cc_proc_fingerprint 로 쓴다" \
    "$( [ "$(lc_census "$f" 'cc_proc_fingerprint "\$[a-z]*" > "\$RUN_DIR')" -ge 1 ] && printf 'yes' || printf 'no' )" "yes"
done

# ---------------------------------------------------------------------------
# The fifth reader — the snapshot's `live_stages[]`.
#
# The census answers HOW MANY and could not answer WHICH, so a successor shift
# had no way to learn the segment it should `wait` on. `cc_live_stage_records`
# is the census returning names, and this is the assertion that the two cannot
# come apart: the list's length is the census.
# ---------------------------------------------------------------------------
# Its own run directory, carrying the same three shapes Fixture A carries, so a
# reader that counted pid files or trusted `kill -0` alone would disagree here.
. "$LIVENESS"
fx_mkrun agree-records
fx_stage_live   LR1
fx_stage_dead   LR2
fx_stage_reused LR3
check "live_stages 레코드 수가 census 와 같다" \
  "$( { cc_live_stage_records "$FX_RUN_DIR" || true; } | grep -c . || true)" "$(cc_live_stages "$FX_RUN_DIR")"
check "그 census 가 실제로 하나를 센다 (위 단언이 0=0 으로 공허하지 않다)" "$(cc_live_stages "$FX_RUN_DIR")" "1"
check "레코드가 이름 대는 세그먼트가 살아 있는 그 스테이지다" \
  "$( { cc_live_stage_records "$FX_RUN_DIR" || true; } | cut -f1 | paste -sd, -)" "LR1"

# AND A LIVE SHIFT IS NOT A STAGE. `shift.live` sits outside the `*.pid` glob,
# so the guarantee is structural rather than a sibling-file check — but a
# structural guarantee that nothing measures is one an innocent rename breaks.
sl_before=$(cc_live_stages "$FX_RUN_DIR")
printf '%s\n%s\n' "$$" "$(cc_proc_fingerprint "$$")" > "$FX_RUN_DIR/shift.live"
check "shift.live 를 심어도 스테이지 census 가 움직이지 않는다" "$(cc_live_stages "$FX_RUN_DIR")" "$sl_before"
check "그 shift.live 는 살아 있는 교대로 읽힌다 (검사가 공허하지 않다)" \
  "$( cc_shift_is_live "$FX_RUN_DIR" && printf 'live' || printf 'dead' )" "live"
printf '%s\n%s\n' "$$" "Mon Jan  1 00:00:00 2001" > "$FX_RUN_DIR/shift.live"
check "지문이 어긋난 shift.live 는 살아 있는 교대가 아니다" \
  "$( cc_shift_is_live "$FX_RUN_DIR" && printf 'live' || printf 'dead' )" "dead"
# LINES 3–4 ARE THE LAUNCHER, and the shift's own answer reads lines 1–2 only:
# a four-line file answers exactly as the two-line file with the same head, both
# ways round — a dead launcher does not kill a live shift, and a live launcher
# does not revive a dead one.
printf '%s\n%s\n%s\n%s\n' "$$" "$(cc_proc_fingerprint "$$")" "999999" "Mon Jan  1 00:00:00 2001" \
  > "$FX_RUN_DIR/shift.live"
check "실행기 줄이 붙은 shift.live 도 앞 두 줄로 살아 있는 교대다" \
  "$( cc_shift_is_live "$FX_RUN_DIR" && printf 'live' || printf 'dead' )" "live"
printf '%s\n%s\n%s\n%s\n' "$$" "Mon Jan  1 00:00:00 2001" "$$" "$(cc_proc_fingerprint "$$")" \
  > "$FX_RUN_DIR/shift.live"
check "산 실행기 줄이 지문이 어긋난 교대를 살리지 않는다" \
  "$( cc_shift_is_live "$FX_RUN_DIR" && printf 'live' || printf 'dead' )" "dead"
rm -f "$FX_RUN_DIR/shift.live"
RD_R="$FX_RUN_DIR"

# ---------------------------------------------------------------------------
# The sixth reader — the dashboard's port of these predicates.
#
# The dashboard cannot call this file: one run takes about a tenth of a second
# through `cc_run_state`, and a host carries hundreds of run directories. So
# `dashboard_read.py` carries a port, and a port is a second implementation —
# exactly the shape this suite exists to hold to one answer. It joins the
# census readings above as a sixth participant, on the same three fixtures.
#
# Called with `PYTHONDONTWRITEBYTECODE=1`, because only `dashboard.py` turns the
# bytecode cache off for itself; importing the module any other way leaves a
# `__pycache__` inside the plugin tree.
# ---------------------------------------------------------------------------
PORT_PY="$repo_root/plugins/cc-cmds/orchestrator/dashboard_read.py"
port() { PYTHONDONTWRITEBYTECODE=1 python3 "$PORT_PY" "$@"; }
shell_state() { bash -c '. "$1"; cc_run_state "$2" "$3"' _ "$LIVENESS" "$1" "$2"; }
shell_grade() { bash -c '. "$1"; cc_run_grade "$2"' _ "$LIVENESS" "$1"; }

if ! command -v python3 >/dev/null 2>&1; then
  bad "포트 참가자" "python3 를 찾지 못했다 — 여섯째 읽기와 상태·등급 대조가 한 줄도 돌지 않는다"
else
  check "A 포트가 같은 수를 본다" "$(port live-stages "$RD_A")" "$(read_shared "$RD_A")"
  check "A 포트가 이름 대는 스테이지가 살아 있는 그 하나다" "$(port live-names "$RD_A")" "S1"
  check "B 포트가 같은 수를 본다" "$(port live-stages "$RD_B")" "$(read_shared "$RD_B")"
  check "레코드 픽스처에서 포트의 이름이 레코드의 이름과 같다" \
    "$(port live-names "$RD_R")" \
    "$( { cc_live_stage_records "$RD_R" || true; } | cut -f1 | paste -sd, -)"
  for lc in ko_KR.UTF-8 C; do
    check "포트의 지문 비교가 로케일에 불변이다 (LC_ALL=$lc)" \
      "$(LC_ALL="$lc" port live-stages "$RD_L")" "1"
  done

  # STATE AND GRADE HAVE NO EXISTING PARTICIPANT TO JOIN. Nothing above derives
  # a state token, and the grade has one consumer, the status line. So these
  # are two-participant comparisons — the port against the shell function — on
  # a fixture built for each branch. Each case also asserts the token it was
  # built for: a comparison that agrees on the wrong branch would be green while
  # the branch it names went untested.
  st_case() {
    # st_case <설명> <기대 토큰> — compare the current fixture through both.
    #
    # THE PORT IS READ TWICE. `port state` is the command line's path, a ledger
    # read whole and the clock re-derived; the server never takes it. It takes
    # discovery, `Ledger` and `Model.evaluate`, which keep their own growth
    # clock and override a clockless run on their own, so `port model-state`
    # is that path over the same directory. Discovery needs `ledger-path`, which
    # every real run directory carries.
    local want="$2" sh py pm
    [ -f "$FX_RUN_DIR/ledger-path" ] || fx_ledger_path
    sh=$(shell_state "$FX_RUN_DIR" "$FX_LEDGER")
    py=$(port state "$FX_RUN_DIR" "$FX_LEDGER")
    pm=$(port model-state "$FX_RUN_DIR")
    check "상태 갈래 $1 — 셸이 의도한 토큰을 낸다" "$sh" "$want"
    check "상태 갈래 $1 — 포트가 셸과 같은 토큰을 낸다" "$py" "$sh"
    check "상태 갈래 $1 — 서버 경로(Model.evaluate)가 셸과 같은 토큰을 낸다" "$pm" "$sh"
  }

  fx_mkrun st-live; fx_segment S1 실행중; fx_stage_live S1; fx_heartbeat 0 5
  st_case "살아 있는 스테이지" "도는중"
  fx_mkrun st-pend; fx_segment S1 실행중; fx_approval A1 대기; fx_heartbeat 0 5
  st_case "열린 승인" "승인대기"
  fx_mkrun st-pend-closed; fx_segment S1 실행중; fx_approval A1 대기; fx_approval A1 승인
  fx_heartbeat 0 5
  st_case "닫힌 승인은 대기로 세지 않는다" "정지경고"
  fx_mkrun st-done; fx_segment S1 실행중; fx_done
  st_case "done 파일" "종단"
  fx_mkrun st-segs; fx_segment S1 실행중; fx_segment S1 머지됨; fx_segment S2 완료
  fx_segment S3 park
  st_case "모든 세그먼트가 종단" "종단"
  fx_mkrun st-blocked; fx_segment S1 머지됨; fx_done
  fx_blocked '강제 표면 이동' 불명; fx_heartbeat 0 5
  st_case "미해소 런 막힘이 done 을 이긴다" "정지경고"
  fx_mkrun st-unblocked; fx_segment S1 머지됨
  fx_blocked '자동 채택 미달' 불명; fx_blocked '자동 채택 미달' 해소
  st_case "해소된 막힘은 종단을 막지 않는다" "종단"
  fx_mkrun st-going; fx_segment S1 실행중; fx_heartbeat 0 5
  st_case "산 증거 없이 하트비트만 성장 안" "정지경고"
  fx_mkrun st-stall; fx_segment S1 실행중; fx_heartbeat 0 600
  st_case "정지 임계 너머" "정지경고"
  fx_mkrun st-abandon; fx_segment S1 실행중; fx_heartbeat 0 7200
  st_case "포기 임계 너머" "버려짐"
  fx_mkrun st-mtime; fx_segment S1 실행중; fx_age_file "$FX_LEDGER" 600
  st_case "하트비트 없이 원장 mtime" "정지경고"
  fx_mkrun st-noclock; rm -f "$FX_LEDGER"
  st_case "시계가 하나도 없다" "버려짐"
  # A merge that still owes its apply is in flight, so the run is not over;
  # the same row with the apply done is the control.
  fx_mkrun st-apply-wait
  fx_row 'segment' "id=S1" "상태=머지됨" "적용=대기" "워크트리=$FX_RUN_DIR"
  fx_heartbeat 0 5
  st_case "머지됨이지만 적용=대기" "정지경고"
  fx_mkrun st-apply-done
  fx_row 'segment' "id=S1" "상태=머지됨" "적용=완료" "워크트리=$FX_RUN_DIR"
  fx_heartbeat 0 5
  st_case "머지됨이고 적용=완료" "종단"

  # A STAGE WAITING FOR AN ACCOUNT HAS NO PID FILE, only `<key>.waiting`, and
  # `cc_run_state` folds a fresh one into its live count. Each case below sits
  # on a ledger whose growth clock is past the stall threshold, so a port that
  # skips the waiter answers something else where the shell answers 도는중. A
  # marker that only stopped refreshing still names a live holder, and that run
  # is 진행중; one whose attempt the ledger already settled is no evidence. The wake
  # reading is taken off the host seam: on a machine that woke a minute ago the
  # stale marker would be fresh by its wake time, and the case would stop
  # testing what its name says.
  ag_waiter() {
    # ag_waiter <key> <갱신 age> <시도> <계보> — a marker held by a live process.
    local pid fp
    wait_holder >/dev/null 2>&1 &
    pid=$!
    FX_PIDS="${FX_PIDS:-}$pid "
    fp=$(LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')
    printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=%s\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=%s\n' \
      "$pid" "$fp" "$4" "$(( $(date -u +%s) - $2 ))" "$3" > "$FX_RUN_DIR/$1.waiting"
  }
  ag_host_saved=${ORCH_HOST_OS-}
  ORCH_HOST_OS=Linux; export ORCH_HOST_OS
  fx_mkrun st-wait-fresh; fx_segment W1 실행중; fx_heartbeat 0 600
  ag_waiter W1 5 1 'B:W1#1'
  st_case "신선한 대기자" "도는중"
  fx_mkrun st-wait-stale; fx_segment W1 실행중; fx_heartbeat 0 600
  ag_waiter W1 100000 1 'B:W1#1'
  st_case "갱신이 멈춘 대기자는 신선하지 않고, 살아 있는 보유자가 런을 진행중으로 둔다" "진행중"
  fx_mkrun st-wait-result; fx_segment W1 실행중; fx_heartbeat 0 600
  fx_row 'stage-result' "세그먼트=W1" "스테이지=W1" "종류=implement" "종료 코드=0" "실행 버전=1"
  ag_waiter W1 5 1 'B:W1#1'
  st_case "그 시도의 stage-result 가 있으면 대기자도 산 증거도 아니다" "정지경고"
  fx_mkrun st-wait-blocked; fx_segment W1 실행중; fx_heartbeat 0 600
  fx_row 'blocked' "대상=-" "스코프=act" "원인=불명" "사유=픽스처" "계보=B:W1#1"
  ag_waiter W1 5 1 'B:W1#1'
  st_case "같은 계보의 blocked 행이 있으면 대기자도 산 증거도 아니다" "정지경고"
  fx_mkrun st-wait-lin-prefix; fx_segment W1 실행중; fx_heartbeat 0 600
  fx_row 'blocked' "대상=-" "스코프=act" "원인=불명" "사유=픽스처" "계보=B:W1#10"
  ag_waiter W1 5 1 'B:W1#1'
  st_case "B:W1#10 은 B:W1#1 을 이름 대지 않는다" "도는중"
  if [ -n "$ag_host_saved" ]; then ORCH_HOST_OS=$ag_host_saved; else unset ORCH_HOST_OS; fi

  # A RELAY WAITING ON A CONFIRMATION RUNS NO STAGE AND GROWS NO LEDGER, so
  # every case below sits past the abandon threshold: a port that skips the
  # relay answers something else where the shell answers 도는중. The no-clock case has
  # no heartbeat and no ledger, so the server path's post-hoc 버려짐 override is
  # crossed too. The stopped and the overdue relay are not effective, but their
  # process is alive, so the run reads 진행중; only the dead one reads 버려짐.
  ag_relay() {
    # ag_relay <refreshed age> <stages> [fingerprint override] — a relay record
    # held by a live process, in the gate's line order.
    local pid fp now
    wait_holder >/dev/null 2>&1 &
    pid=$!
    FX_PIDS="${FX_PIDS:-}$pid "
    fp=$(LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')
    [ -z "${3:-}" ] || fp=$3
    now=$(date -u +%s)
    printf '%s\n%s\nrefreshed=%s\nstarted=%s\nstages=%s\nci=-\nreset=-\ndefer=\nresume=\n' \
      "$pid" "$fp" "$((now - $1))" "$((now - 4000))" "$2" > "$FX_RUN_DIR/relay.live"
  }
  fx_mkrun st-relay-live; fx_segment S1 실행중; fx_heartbeat 0 7200
  ag_relay 5 -
  st_case "신선한 릴레이" "도는중"
  fx_mkrun st-relay-stale; fx_segment S1 실행중; fx_heartbeat 0 7200
  ag_relay 1000 -
  st_case "갱신이 멈춘 릴레이는 도는중으로 접히지 않고, 살아 있으므로 진행중이다" "진행중"
  fx_mkrun st-relay-dead; fx_segment S1 실행중; fx_heartbeat 0 7200
  ag_relay 5 - "Mon Jan  1 00:00:00 2001"
  st_case "지문이 어긋난 릴레이는 유효하지 않다" "버려짐"
  fx_mkrun st-relay-unseen; fx_segment S1 실행중; fx_heartbeat 0 7200
  ag_relay 5 S9
  st_case "아직 보지 못한 깨움 조건은 기한을 넘지 않았다" "도는중"
  fx_mkrun st-relay-overdue; fx_segment S1 실행중; fx_heartbeat 0 7200
  ag_relay 5 S9
  printf '%s\tst:S9\t%s\n' "$(sed -n 's/^started=//p' "$FX_RUN_DIR/relay.live")" \
    "$(( $(date -u +%s) - 1000 ))" > "$FX_RUN_DIR/watch.relay-seen"
  st_case "후속 없이 오래 선 깨움 조건이 있으면 도는중으로 접히지 않고, 살아 있으므로 진행중이다" "진행중"
  fx_mkrun st-relay-noclock; fx_segment S1 실행중; ag_relay 5 -
  rm -f "$FX_LEDGER"
  st_case "시계가 없어도 유효한 릴레이는 덮어쓰기를 지난다" "도는중"

  # THE WATCHER KEEPS ITS OWN DEFAULTS for the two relay thresholds, and the
  # shell and the port read liveness.sh's declarations. Read off the watcher's
  # default assignment line, never sourced or run.
  for _rv in SILENCE:CC_RELAY_SILENCE_SECONDS AFTER_STAGE:CC_RELAY_AFTER_STAGE_SECONDS; do
    _wn=${_rv%%:*}; _ln=${_rv#*:}
    _wv=$(grep -E '^RUN_DIR=""; ' "$WATCH" | sed -n -E "s/.*[; ]${_wn}=([0-9]+).*/\\1/p" | sed -n '1p')
    _lv=$(sed -n -E "s/^${_ln}=([0-9]+)\$/\\1/p" "$LIVENESS")
    if [ -n "$_wv" ] && [ "$_wv" = "$_lv" ]; then
      ok "워처의 $_wn 기본값이 liveness.sh 의 $_ln 과 같다 ($_wv)"
    else
      bad "릴레이 임계 동기" "워처 $_wn='$_wv' · liveness.sh $_ln='$_lv'"
    fi
  done

  # THE BLOCKED FOLD'S INPUT SHAPES. A design step has no segment row, so a cone
  # row anchored on one holds the whole run; a later attempt of the same key is
  # what releases it, and an equal attempt is not. A `스코프=run` quoted inside
  # another field is not the scope, and `사유=막힘` is not `사유=막힘 추가`.
  fx_mkrun st-cone-step; fx_segment S1 머지됨
  fx_row 'blocked' "대상=cc-cmds" "스코프=cone" "원인=불명" "사유=마감 정지" \
    "근거=계보=B:STEP1#1 마감" "앵커 세그먼트=STEP1"
  fx_heartbeat 0 5
  st_case "스텝 앵커 cone 막힘이 종단을 막는다" "정지경고"
  fx_mkrun st-cone-released; fx_segment S1 머지됨
  fx_row 'blocked' "대상=cc-cmds" "스코프=cone" "원인=불명" "사유=마감 정지" \
    "근거=계보=B:STEP1#1 마감" "앵커 세그먼트=STEP1"
  fx_row 'stage-wait' "교대=1" "계보=B:STEP1#2" "그룹=-" "근거=fifo-yield"
  fx_heartbeat 0 5
  st_case "같은 키의 더 큰 시도가 스텝 cone 을 푼다" "종단"
  fx_mkrun st-cone-same; fx_segment S1 머지됨
  fx_row 'blocked' "대상=cc-cmds" "스코프=cone" "원인=불명" "사유=마감 정지" \
    "근거=계보=B:STEP1#1 마감" "앵커 세그먼트=STEP1"
  fx_row 'stage-wait' "교대=1" "계보=B:STEP1#1" "그룹=-" "근거=fifo-yield"
  fx_heartbeat 0 5
  st_case "같은 시도는 스텝 cone 을 풀지 않는다" "정지경고"
  # A termination clause's evidence request anchors its cone on `clause-<id>`,
  # which names no segment and no step: it waits on a person for one clause,
  # and the run is held by that unsettled clause, not by the fold.
  fx_mkrun st-cone-clause; fx_segment S1 머지됨
  fx_row 'blocked' "대상=cc-cmds" "스코프=cone" "원인=불명" "사유=교대 정지 — 종료 절 근거" \
    "앵커 세그먼트=clause-C2" "중단 기록=$FX_RUN_DIR/halt/shift/clause-C2#1.md"
  fx_heartbeat 0 5
  check "절 키 cone 막힘은 cc_unresolved_blocked 에 나오지 않는다" \
    "$(cc_unresolved_blocked "$FX_LEDGER")" ""
  st_case "절 키 cone 막힘은 종단을 막지 않는다" "종단"
  # The base-move check's target key `베이스-<별칭>` names no segment and no
  # step either: the target latch and its record hold the run, and the
  # `재시도` release writes a row of another `사유`, so a fold over this key
  # would never see it resolved.
  fx_mkrun st-cone-basekey; fx_segment S1 머지됨
  fx_row 'blocked' "대상=cc-cmds" "스코프=cone" "원인=막힘" "사유=교대 정지 — 베이스 이동" \
    "앵커 세그먼트=베이스-cc-cmds" "중단 기록=$FX_RUN_DIR/halt/shift/베이스-cc-cmds#1.md"
  fx_row 'blocked' "대상=cc-cmds" "스코프=cone" "원인=해소" "사유=베이스 이동 — 재시도 답으로 걸쇠 해제" \
    "앵커 세그먼트=베이스-cc-cmds" "중단 기록=$FX_RUN_DIR/halt/shift/베이스-cc-cmds#1.md"
  fx_heartbeat 0 5
  check "대상 키 cone 막힘은 재시도 해제 뒤 cc_unresolved_blocked 에 나오지 않는다" \
    "$(cc_unresolved_blocked "$FX_LEDGER")" ""
  st_case "대상 키 cone 막힘은 재시도 해제 뒤 종단을 막지 않는다" "종단"
  fx_mkrun st-scope-quoted; fx_segment S1 머지됨
  fx_row 'blocked' "대상=-" "스코프=act" "원인=불명" "사유=인용" "근거='스코프=run'"
  st_case "다른 필드 안의 스코프=run 은 범위가 아니다" "종단"
  fx_mkrun st-reason-prefix; fx_segment S1 머지됨
  fx_blocked '막힘' 불명; fx_blocked '막힘 추가' 해소
  fx_heartbeat 0 5
  st_case "사유 막힘 추가의 해소가 막힘을 풀지 않는다" "정지경고"

  # THE GRADE TOKENS ARE READ OFF `cc_run_grade`, not listed here. A list
  # written by hand is complete on the day it is written: it missed 정산중,
  # where the shell answers 3 and a port without the arm answers 9, and
  # nothing failed. The unknown token is added because no arm names it.
  gr_toks=$(sed -n '/^cc_run_grade() {/,/^}/p' "$LIVENESS" \
              | sed -n -E 's/^ *([^ ()*#]+)\).*/\1/p' | tr '\n' ' ')
  case " $gr_toks " in
    *"("*) bad "등급 토큰 유도" "함수 머리줄이 토큰으로 섞였다: '$gr_toks'" ;;
    *" 정산중 "*) ok "등급 토큰 목록을 cc_run_grade 에서 유도했다 ($gr_toks)" ;;
    *) bad "등급 토큰 유도" "cc_run_grade 에서 뽑은 목록이 비었거나 정산중을 담지 않는다: '$gr_toks'" ;;
  esac
  for tok in $gr_toks 미지의토큰; do
    check "등급 갈래 $tok — 포트가 셸과 같은 등급을 낸다" "$(port grade "$tok")" "$(shell_grade "$tok")"
  done
fi

# ---------------------------------------------------------------------------
# The run's STATE, read by every consumer that acts on it.
#
# The readings above compare a count of live stages. A run that ends on `done`
# adds a state between "segments all terminal" and "ended" — 정산중 — and four
# more consumers act on the state token rather than on a count: the reaper,
# the metrics collector's population, the CI poller's exit test and the status
# line. Each answers in its own form, so each is read in that form and the
# expected values are written per reader rather than forced into one token:
# the collector says open or closed, the poller says ended or not.
#
# THE POLLER IS ALLOWED TO DISAGREE ON THE DONE-TAIL, and that is asserted
# rather than tolerated. It tests `done` before it reads any state, so a run
# whose shift is still alive after writing `done` has ended for the poller
# while every other reader still says 정산중. Pinning that answer keeps a later
# edit from quietly changing the poller's order in either direction.
# ---------------------------------------------------------------------------
read_reaper() {
  # The reaper's call shape, thresholds and all.
  CC_RD="$1" CC_LG="$2" bash -c '. "$0"; cc_run_state "$CC_RD" "$CC_LG" 180 3600' "$LIVENESS"
}

read_metrics() {
  # The collector's population function, run as its own source text against a
  # ledger directory holding only this run. The script runs its main on load,
  # so the function is extracted rather than sourced — the same treatment
  # `read_condition7` gives the gate.
  local rd="$1" lg="$2" rid fn ldir state
  rid=$(basename "$rd")
  fn=$(sed -n '/^cm_population() {/,/^}/p' "$COLLECT")
  [ -n "$fn" ] || { printf 'EXTRACT-FAILED'; return 0; }
  ldir="$WORK/metrics-ledgers/$rid"
  mkdir -p "$ldir"
  cp -p "$lg" "$ldir/$rid.md"
  state=$(CM_LEDGER_DIR="$ldir" CM_STATE_ROOT="$(dirname "$(dirname "$rd")")" \
          CC_LIV="$LIVENESS" CC_FN="$fn" \
          bash -c '. "$CC_LIV"; eval "$CC_FN"; cm_population' | cut -f2)
  # The collector's closed set, asserted against its source below so this copy
  # cannot drift from it unseen.
  case "$state" in
    '')          printf 'NOT-IN-POPULATION' ;;
    종단|버려짐) printf '닫힌 런' ;;
    *)           printf '열린 런' ;;
  esac
}

read_poller() {
  # The CI poller's exit test, run as its own source text: `done` first, then
  # the shared state.
  local fn
  fn=$(sed -n '/^run_is_over() {/,/^}/p' "$CHECKS")
  [ -n "$fn" ] || { printf 'EXTRACT-FAILED'; return 0; }
  RUN_DIR="$1" LEDGER="$2" CC_LIV="$LIVENESS" CC_FN="$fn" \
    bash -c '. "$CC_LIV"; eval "$CC_FN"; if run_is_over; then printf "끝남"; else printf "끝나지 않음"; fi'
}

if grep -qE '^[[:space:]]*종단\|버려짐\) ;;$' "$COLLECT"; then
  ok "지표 수집기의 닫힌 집합이 독자의 사본과 같다 (종단|버려짐)"
else
  bad "지표 독자" "수집기의 모집단 필터가 바뀌었다 — read_metrics 의 닫힌 집합을 다시 맞출 것"
fi

ag_shift_live() {
  # ag_shift_live <run-dir> [pid] — a live shift record. The pid is spawned
  # unless one is passed, so a table of fixtures can share one process. The
  # fingerprint is captured here rather than through the product's function,
  # for the reason `run-fixture.sh` keeps its own capture.
  local rd="$1" pid="${2:-}"
  if [ -z "$pid" ]; then
    wait_holder >/dev/null 2>&1 & pid=$!
    FX_PIDS="${FX_PIDS:-}$pid "; export FX_PIDS
  fi
  { printf '%s\n' "$pid"
    LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//'
  } > "$rd/shift.live"
  AG_SHIFT_PID="$pid"
}

# Fixture C — the settlement window: marker, one merged segment, no `done`, and
# the shift that settles it alive.
fx_mkrun 20261010-0000000c; fx_ledger_path; fx_session_index sess-c 20261010-0000000c
fx_segment S1 머지됨
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
ag_shift_live "$FX_RUN_DIR"
fx_heartbeat 0 5
RD_C="$FX_RUN_DIR"; LG_C="$FX_LEDGER"
check "C 상태 독자 — 정산 창은 정산중이다" "$(read_statusline sess-c)" "정산중"
check "C 리퍼 독자 — 정산중이다" "$(read_reaper "$RD_C" "$LG_C")" "정산중"
check "C 지표 독자 — 열린 런이다" "$(read_metrics "$RD_C" "$LG_C")" "열린 런"
check "C 폴러 독자 — 끝나지 않았다" "$(read_poller "$RD_C" "$LG_C")" "끝나지 않음"
# The dashboard reads the same window through its port, on the command line's
# path and on the server's. Its absence was not visible to any reader above.
if command -v python3 >/dev/null 2>&1; then
  check "C 포트 독자 — 정산중이다" "$(port state "$RD_C" "$LG_C")" "정산중"
  check "C 모델 독자 — 정산중이다" "$(port model-state "$RD_C")" "정산중"
fi

# Fixture D — the done-tail: marker, `done`, and the shift that wrote it still
# alive.
fx_mkrun 20261010-0000000d; fx_ledger_path; fx_session_index sess-d 20261010-0000000d
fx_segment S1 머지됨
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
fx_done
ag_shift_live "$FX_RUN_DIR"
fx_heartbeat 0 5
RD_D="$FX_RUN_DIR"; LG_D="$FX_LEDGER"
check "D 상태 독자 — done 꼬리는 정산중이다" "$(read_statusline sess-d)" "정산중"
check "D 리퍼 독자 — 정산중이다" "$(read_reaper "$RD_D" "$LG_D")" "정산중"
check "D 지표 독자 — 열린 런이다" "$(read_metrics "$RD_D" "$LG_D")" "열린 런"
check "D 폴러 독자 — done 을 먼저 보므로 끝났다" "$(read_poller "$RD_D" "$LG_D")" "끝남"
if command -v python3 >/dev/null 2>&1; then
  check "D 포트 독자 — 정산중이다" "$(port state "$RD_D" "$LG_D")" "정산중"
  check "D 모델 독자 — 정산중이다" "$(port model-state "$RD_D")" "정산중"
fi

# And every reader flips together when the shift goes, so the agreement above
# is not one fixture's coincidence.
kill "$AG_SHIFT_PID" 2>/dev/null; wait "$AG_SHIFT_PID" 2>/dev/null
check "D′ 상태 독자 — 교대가 끝나면 종단이다" "$(read_statusline sess-d)" "종단"
check "D′ 리퍼 독자 — 종단이다" "$(read_reaper "$RD_D" "$LG_D")" "종단"
check "D′ 지표 독자 — 닫힌 런이다" "$(read_metrics "$RD_D" "$LG_D")" "닫힌 런"
check "D′ 폴러 독자 — 끝났다" "$(read_poller "$RD_D" "$LG_D")" "끝남"
if command -v python3 >/dev/null 2>&1; then
  check "D′ 포트 독자 — 종단이다" "$(port state "$RD_D" "$LG_D")" "종단"
  check "D′ 모델 독자 — 종단이다" "$(port model-state "$RD_D")" "종단"
fi

# ---------------------------------------------------------------------------
# The state table: marker × done × shift × nonterminal segment × ledger age ×
# run-scope block, read in the reaper's shape (180 3600) and the watcher's
# (`--stall 1200`, default abandon).
#
# THE EXPECTED VALUE IS WRITTEN FROM THE RULE, not from the function. Without
# the marker every shape reads as it did before the marker existed: the derived
# conjunction or `done` ends the run. With the marker, `done` ends it only once
# no shift is alive, and the derived conjunction opens the settlement window. A
# run-scope block keeps every shape open. An open run whose shift is alive reads
# 진행중, or 정산중 in the window, at any age; one with nothing alive reads 버려짐
# from the abandon threshold on and 정지경고 before it, however lately the ledger
# grew, so the stall threshold changes no answer here.
# ---------------------------------------------------------------------------
st_expect() {
  # st_expect <marker y|n> <done y|n> <shift y|n> <nonterm 0|1> <age> <blocked y|n>
  local working=진행중
  if [ "$6" = n ]; then
    if [ "$1" = n ]; then
      if [ "$2" = y ] || [ "$4" = 0 ]; then printf '종단'; return 0; fi
    else
      if [ "$2" = y ]; then
        if [ "$3" = y ]; then printf '정산중'; else printf '종단'; fi
        return 0
      fi
      [ "$4" = 0 ] && working=정산중
    fi
  fi
  if [ "$3" = y ]; then printf '%s' "$working"
  elif [ "$5" -ge 3600 ]; then printf '버려짐'
  else printf '정지경고'; fi
}

wait_holder >/dev/null 2>&1 & ST_PID=$!
FX_PIDS="${FX_PIDS:-}$ST_PID "; export FX_PIDS
# The dashboard's port reads every case in both call shapes as well. The table
# holds the marker, `done` and a live shift in every combination, which is the
# set of branches the port once lacked while every fixture above agreed.
st_port=no
command -v python3 >/dev/null 2>&1 && st_port=yes
st_i=0; st_bad=0; st_pbad=0; st_pn=0
for st_m in n y; do for st_d in n y; do for st_s in n y; do for st_n in 0 1; do
for st_a in 0 200 4000; do for st_b in n y; do
  st_i=$((st_i + 1))
  fx_mkrun "st-$st_i"
  fx_segment S1 머지됨
  [ "$st_n" = 1 ] && fx_segment S2 실행중
  [ "$st_b" = y ] && fx_blocked '자동 채택 미달' 불명
  [ "$st_m" = y ] && printf '1\n' > "$FX_RUN_DIR/ends-on-done"
  [ "$st_d" = y ] && fx_done
  [ "$st_s" = y ] && ag_shift_live "$FX_RUN_DIR" "$ST_PID"
  fx_heartbeat 0 "$st_a"
  st_case="표지=$st_m done=$st_d 교대=$st_s 비종단=$st_n 나이=$st_a 막힘=$st_b"
  st_got=$(cc_run_state "$FX_RUN_DIR" "$FX_LEDGER" 180 3600)
  st_want=$(st_expect "$st_m" "$st_d" "$st_s" "$st_n" "$st_a" "$st_b")
  [ "$st_got" = "$st_want" ] || { st_bad=$((st_bad + 1)); bad "상태표 (180 3600) $st_case" "got '$st_got', want '$st_want'"; }
  if [ "$st_port" = yes ]; then
    st_pn=$((st_pn + 1))
    st_py=$(port state "$FX_RUN_DIR" "$FX_LEDGER" 180 3600)
    [ "$st_py" = "$st_got" ] || { st_pbad=$((st_pbad + 1)); bad "상태표 포트 (180 3600) $st_case" "port '$st_py', shell '$st_got'"; }
  fi
  st_got=$(cc_run_state "$FX_RUN_DIR" "$FX_LEDGER" 1200)
  st_want=$(st_expect "$st_m" "$st_d" "$st_s" "$st_n" "$st_a" "$st_b")
  [ "$st_got" = "$st_want" ] || { st_bad=$((st_bad + 1)); bad "상태표 (1200) $st_case" "got '$st_got', want '$st_want'"; }
  if [ "$st_port" = yes ]; then
    st_pn=$((st_pn + 1))
    st_py=$(port state "$FX_RUN_DIR" "$FX_LEDGER" 1200 3600)
    [ "$st_py" = "$st_got" ] || { st_pbad=$((st_pbad + 1)); bad "상태표 포트 (1200) $st_case" "port '$st_py', shell '$st_got'"; }
  fi
done; done; done; done; done; done
check "상태표 96 사례가 두 호출 꼴 모두에서 규칙과 같다" "$st_bad" "0"
check "상태표가 실제로 96 사례를 돌았다" "$st_i" "96"
if [ "$st_port" = yes ]; then
  check "상태표 192 판독에서 포트가 셸과 어긋난 수" "$st_pbad" "0"
  check "포트가 상태표의 판독 192 개를 실제로 돌았다" "$st_pn" "192"
fi

# ---------------------------------------------------------------------------
# The shared verdict on every surface that shows it, one fixture per basis.
#
# FIVE READINGS OF ONE RUN: `cc_run_liveness`, its port, the state token in the
# shell and in the port, the last column of the status line's field row, and the
# `생존=` field of the watcher's heartbeat. Every ledger here last grew 5000
# seconds ago, past both thresholds, so a surface that judged by the clock would
# call a working run stopped or abandoned.
#
# THE FIELD COLUMN IS `-` WHERE THE TOKEN IS SETTLED BEFORE ANYTHING IS ASKED
# ABOUT WHAT IS ALIVE — a counted stage, a fresh waiter and an effective relay
# are folded into 도는중 there, and 종단 and 승인대기 come before the question.
# The stale relays below are refreshed long ago, so they are not folded.
# ---------------------------------------------------------------------------
FLEET_PACE_ROOT="$WORK/pace"; export FLEET_PACE_ROOT
mkdir -p "$FLEET_PACE_ROOT/busy"
LV_HOST_SAVED=${ORCH_HOST_OS-}
ORCH_HOST_OS=Linux; export ORCH_HOST_OS
LV_FP=$(cc_proc_fingerprint "$ST_PID")
LV_OLD_FP='Mon Jan 1 00:00:00 2001'
LV_DEAD=$(fx_dead_pid)
lv_relay() {
  # lv_relay <refreshed age> <line>... — a relay record held by a live process.
  local now; now=$(date -u +%s)
  { printf '%s\n%s\nrefreshed=%s\nstarted=%s\n' "$ST_PID" "$LV_FP" "$((now - $1))" "$((now - 9000))"
    shift; [ "$#" -eq 0 ] || printf '%s\n' "$@"; } > "$FX_RUN_DIR/relay.live"
}
lv_waiter() {
  # lv_waiter <갱신 age> — S1 waits for an account, held by a live process.
  printf '보유자=%s\n지문=%s\n기록자=게이트\n계보=B:S1#1\n그룹=-\n까지=-\n갱신=%s\n종류=implement\n시도=1\n' \
    "$ST_PID" "$LV_FP" "$(( $(date -u +%s) - $1 ))" > "$FX_RUN_DIR/S1.waiting"
}
lv_i=0
lv_new() {
  lv_i=$((lv_i + 1))
  LV_RID=$(printf '20261013-%08x' "$lv_i"); LV_SID="sess-lv-$lv_i"
  fx_mkrun "$LV_RID"; fx_ledger_path; fx_session_index "$LV_SID" "$LV_RID"
  fx_segment S1 실행중
}
lv_case() {
  # lv_case <verdict> <basis> <state> <field column> — ages the current
  # fixture's ledger and reads it on every surface. The watcher goes last: its
  # pass writes the heartbeat and may add a row.
  local name="$2" out line row
  fx_age_file "$FX_LEDGER" 5000
  fx_heartbeat 0 5000
  out=$(cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER")
  check "근거 $name — 셸 판별" "$(printf '%s' "$out" | cut -f1,2)" "$1$TAB$2"
  check "근거 $name — 셸 상태 토큰" "$(shell_state "$FX_RUN_DIR" "$FX_LEDGER")" "$3"
  out=$(fx_statusline_stdin "$LV_SID" | CC_SL_PANE_FIELDS=1 bash "$SL")
  line=$(printf '%s\n' "$out" | sed -n '1p')
  row=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "cc-sl" { print $4 "/" $NF; exit }')
  check "근거 $name — 상태줄 필드 행의 상태와 생존" "$row" "$3/$4"
  case "$1" in
    스테이지|직접작업|할당량대기|CI대기)
      case "$line" in
        *⚠*|*⊘*) bad "근거 $name — 조용해도 상태줄이 멈춤으로 그리지 않는다" "'$line'" ;;
        *) ok "근거 $name — 조용해도 상태줄이 멈춤으로 그리지 않는다" ;;
      esac ;;
  esac
  if command -v python3 >/dev/null 2>&1; then
    check "근거 $name — 포트 판별" "$(port port liveness "$FX_RUN_DIR" "$FX_LEDGER" "$(date -u +%s)")" "$1$TAB$2"
    check "근거 $name — 포트 상태 토큰" "$(port state "$FX_RUN_DIR" "$FX_LEDGER")" "$3"
    check "근거 $name — 서버 경로 상태 토큰" "$(port model-state "$FX_RUN_DIR")" "$3"
  fi
  rm -f "$FX_RUN_DIR/watch.heartbeat"
  bash "$WATCH" --run-dir "$FX_RUN_DIR" --ledger "$FX_LEDGER" --once >/dev/null 2>&1
  check "근거 $name — 하트비트의 생존" \
    "$(sed -n 's/.* 생존=\([^ ]*\) .*/\1/p' "$FX_RUN_DIR/watch.heartbeat" 2>/dev/null | tail -1)" "$1"
}
TAB=$(printf '\t')

lv_new; fx_stage_live S1;                     lv_case 스테이지 stage 도는중 -
lv_new; fx_supervisor_live S1;                lv_case 스테이지 supervisor 도는중 스테이지
lv_new; printf '%s\n' "$ST_PID" > "$FX_RUN_DIR/S1.pid"
lv_case 스테이지 stage:unpaired 도는중 스테이지
lv_new; ag_shift_live "$FX_RUN_DIR" "$ST_PID"; lv_case 직접작업 shift.live 진행중 직접작업
lv_new; printf '%s\n' "$ST_PID" > "$FX_RUN_DIR/shift.live"
lv_case 직접작업 shift.live:unpaired 진행중 직접작업
lv_new; printf '%s\n%s\n%s\n%s\n' "$LV_DEAD" "$LV_OLD_FP" "$ST_PID" "$LV_FP" > "$FX_RUN_DIR/shift.live"
lv_case 직접작업 shift.launcher 진행중 직접작업
lv_new; mkdir -p "$FX_RUN_DIR/apply"; fx_supervisor_live apply/S1
lv_case 직접작업 supervised 진행중 직접작업
lv_new; printf '%s\n%s\n%s\n' "$ST_PID" "$(TZ=UTC0 cc_proc_fingerprint "$ST_PID")" "$LV_RID" > "$FLEET_PACE_ROOT/busy/fx"
lv_case 직접작업 busy 진행중 직접작업
rm -f "$FLEET_PACE_ROOT/busy/fx"
lv_new; lv_relay 5000 stages=S9;              lv_case 직접작업 relay:stages 진행중 직접작업
lv_new; lv_relay 5000 defer=9;                lv_case 직접작업 relay:defer 진행중 직접작업
lv_new; lv_relay 5000;                        lv_case 직접작업 relay:없음 진행중 직접작업
lv_new; lv_relay 5;                           lv_case 직접작업 relay:없음 도는중 -
lv_new; printf '%s\n\nci=12\n' "$ST_PID" > "$FX_RUN_DIR/relay.live"
lv_case 직접작업 relay:unpaired 진행중 직접작업
lv_new; lv_waiter 100000;                     lv_case 직접작업 waiting:holder 진행중 직접작업
lv_new; lv_waiter 5;                          lv_case 할당량대기 waiting 도는중 -
lv_new; fx_row '계정 이전' "기록=픽스처" "결과=대기" "재개 시각=2099-01-01T00:00:00Z"
lv_case 할당량대기 failover 진행중 할당량대기
lv_new; lv_relay 5000 reset=5;                lv_case 할당량대기 relay:reset 진행중 할당량대기
lv_new; lv_relay 5000 resume=7;               lv_case 할당량대기 relay:resume 진행중 할당량대기
lv_new; lv_relay 5000 ci=12;                  lv_case CI대기 relay:ci 진행중 CI대기
lv_new; fx_approval A1 대기;                  lv_case 사람대기 승인:1 승인대기 -
lv_new; mkdir -p "$FX_RUN_DIR/halt"; printf '**분류**: gate-unanswerable\n' > "$FX_RUN_DIR/halt/S1#1.md"
lv_case 사람대기 정지기록:1 버려짐 사람대기
lv_new;                                       lv_case 죽음 없음 버려짐 죽음
lv_new; fx_done;                              lv_case 종단 'done' 종단 -
check "근거마다 픽스처를 하나씩 돌았다" "$lv_i" "23"

# A ledger that cannot be read: no surface may turn it into an ending.
lv_new; rm -f "$FX_LEDGER"
check "근거 원장없음 — 셸 판별" "$(cc_run_liveness "$FX_RUN_DIR" "$FX_LEDGER" | cut -f1,2)" "불명${TAB}원장없음"
if command -v python3 >/dev/null 2>&1; then
  check "근거 원장없음 — 포트 판별" "$(port port liveness "$FX_RUN_DIR" "$FX_LEDGER" "$(date -u +%s)")" "불명${TAB}원장없음"
fi
if [ -n "$LV_HOST_SAVED" ]; then ORCH_HOST_OS=$LV_HOST_SAVED; else unset ORCH_HOST_OS; fi

# The effective deadline: the manifest's own, moved by a launch record, and no
# answer rather than the manifest's when that record cannot be read.
if command -v python3 >/dev/null 2>&1; then
  lv_new
  dl_m="$WORK/dl-manifest.md"
  dl_launch() {
    printf 'schema=cc-run-launch v1\nauthorized_at=2026-10-13T00:00:00Z\nlaunched_at=2026-10-13T01:00:00Z\nshift_s=%s\nclass=무인\n' "$1" > "$FX_RUN_DIR/launch"
  }
  dl_case() {
    # dl_case <name> <있음|답 없음> — the shell's epoch or its exit 1, and the port's.
    local sh py st
    if sh=$(cc_run_deadline_epoch "$FX_RUN_DIR" "$dl_m" 2>/dev/null); then st=있음; else st='답 없음'; fi
    check "마감 $1 — 셸" "$st" "$2"
    py=$(port port deadline "$FX_RUN_DIR" "$dl_m")
    if [ "$st" = 있음 ]; then check "마감 $1 — 포트가 같은 시각을 낸다" "$py" "있음$TAB$sh"
    else
      case "$py" in
        # A deadline that did not read carries the text it was read from.
        "없음$TAB-"|"판독실패$TAB"*) ok "마감 $1 — 포트도 시각을 내지 않는다" ;;
        *) bad "마감 $1 — 포트도 시각을 내지 않는다" "'$py'" ;;
      esac
    fi
  }
  printf '# 매니페스트\n\n## 인가\n**벽시계 마감**: 2026-10-14T00:00:00Z\n' > "$dl_m"
  dl_case "기동 기록 없음" 있음
  dl_plain=$(cc_run_deadline_epoch "$FX_RUN_DIR" "$dl_m")
  dl_launch 3600; dl_case "기동 기록이 한 시간 늦춤" 있음
  check "마감 기동 기록이 한 시간 늦춤 — 매니페스트보다 3600초 뒤다" \
    "$(( $(cc_run_deadline_epoch "$FX_RUN_DIR" "$dl_m") - dl_plain ))" "3600"
  dl_launch 한시간; dl_case "읽을 수 없는 기동 기록" '답 없음'
  rm -f "$FX_RUN_DIR/launch"
  # dl_text <deadline text> <있음|답 없음> — one spelling of the manifest's deadline.
  dl_text() { printf '# 매니페스트\n\n## 인가\n**벽시계 마감**: %s\n' "$1" > "$dl_m"; dl_case "$1" "$2"; }
  dl_text 2026-10-14T09:00:00+09:00 있음
  dl_text 2026-10-13T19:30:00-04:30 있음
  dl_text 2026-10-14T00:00:00+14:00 있음
  dl_text 2026-10-14T00:00:00+14:30 '답 없음'
  dl_text 2026-10-14T00:00:00+09:60 '답 없음'
  dl_text 2026-10-14T00:00:00+0900 '답 없음'
  dl_text 2026-10-14T00:00:00 '답 없음'
  dl_text 2026-09-31T00:00:00Z '답 없음'
  dl_text 2026-10-14T24:00:00Z '답 없음'
  printf '# 매니페스트\n\n## 인가\n**벽시계 마감**: 내일\n' > "$dl_m"
  dl_case "읽을 수 없는 매니페스트 마감" '답 없음'
  printf '# 매니페스트\n\n## 인가\n' > "$dl_m"
  dl_case "마감 없는 매니페스트" '답 없음'
  rm -f "$dl_m"
  dl_case "매니페스트 없음" '답 없음'
fi

# ---------------------------------------------------------------------------
# The watchers' idle self-exit, `cc_run_idle_exit`, and the poller reading it.
#
# EVERY FIXTURE HERE IS 버려짐 TO THE STATE TABLE, and that is the point. The
# ledger last grew 25 hours ago and a segment is still open, so `cc_run_state`
# says 버려짐 for all of them; the idle predicate has to tell apart the run that
# waits on a person — an unanswered halt record, an open approval — from the run
# that waits on nobody. A predicate that reused 버려짐 would pass the first
# fixture and take the progress channel away from a person's open question.
# ---------------------------------------------------------------------------
idle_of() {
  # idle_of <run-dir> <ledger> [T] — the predicate's answer as a word, with the
  # ledger's mtime moved back to the fixture's growth age first. The predicate
  # takes the later of the heartbeat field and the mtime, and a fixture row
  # appended a moment ago would otherwise be the growth every case reads.
  fx_age_file "$2" "$ID_AGE"
  if cc_run_idle_exit "$1" "${3:-}" "$2"; then printf '유휴'; else printf '유휴 아님'; fi
}
id_mkrun() {
  # id_mkrun <run-id> <growth-age> — an open run whose ledger last grew that long ago.
  fx_mkrun "$1"
  fx_segment S1 실행중
  fx_heartbeat 0 "$2"
  ID_AGE="$2"
}
ua_case() {
  # ua_case <설명> <기대 수> [<ledger>] — the dashboard's port of
  # `cc_unanswered_halts` against the shell's, and the shell's against the
  # count the fixture was built for, so the two cannot agree on a wrong count.
  # The port reads the ledger through `Ledger`, the line numbers the dashboard
  # keys a returned answer on.
  local led="${3-$FX_LEDGER}" sh
  sh=$(cc_unanswered_halts "$FX_RUN_DIR" "$led")
  check "$1 — 포트의 답 없는 기록 수가 셸과 같다" "$(port unanswered-halts "$FX_RUN_DIR" "$led")" "$sh"
  check "$1 — 답 없는 기록 수가 $2 다" "$sh" "$2"
}

id_mkrun 20261012-0000000a 90000
mkdir -p "$FX_RUN_DIR/halt"
printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/S1.md"
check "유휴 A — 상태표는 이 런을 버려짐 으로 읽는다 (아래 단언이 공허하지 않다)" \
  "$(cc_run_state "$FX_RUN_DIR" "$FX_LEDGER" 1200)" "버려짐"
check "유휴 A — 답 없는 중단 기록이 있으면 25시간 조용해도 유휴가 아니다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
check "유휴 A 폴러 — 끝나지 않았다" "$(read_poller "$FX_RUN_DIR" "$FX_LEDGER")" "끝나지 않음"
ua_case "유휴 A 이식" 1
printf '답\n' > "$FX_RUN_DIR/halt/S1.answer.md"
check "유휴 A — 답 첨부 파일은 원장의 답 행이 아니다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
ua_case "유휴 A 이식 (답 첨부만)" 1
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/S1.md" "답=좌석 실행"
check "유휴 A′ — 그 기록을 원장의 중단 답 행이 가리키면 유휴다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴"
check "유휴 A′ 폴러 — 끝났다" "$(read_poller "$FX_RUN_DIR" "$FX_LEDGER")" "끝남"
ua_case "유휴 A′ 이식" 0
ua_case "유휴 A′ 이식 (빈 원장 인자는 모든 기록을 답 없음으로 센다)" 1 ""

id_mkrun 20261012-0000000b 90000
mkdir -p "$FX_RUN_DIR/halt"
printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/S1.md"
fx_row '중단 답' "중단 기록=/elsewhere/20261012-0000000a/halt/S1.md" "답=좌석 실행"
check "유휴 B — 다른 런의 같은 이름 기록을 가리키는 답은 이 기록의 답이 아니다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
ua_case "유휴 B 이식" 1

# The port matches every `중단 기록=` field of a row, as the shell's awk does,
# and skips a dot-named record, as the shell's glob does.
id_mkrun 20261012-00000012 90000
mkdir -p "$FX_RUN_DIR/halt"
printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/S1.md"
ua_case "이식 — 같은 키 두 번 행 앞" 1
fx_row '중단 답' "중단 기록=/elsewhere/20261012-00000012/halt/S2.md" "중단 기록=$FX_RUN_DIR/halt/S1.md" "선택지=보류"
ua_case "이식 — 중단 기록= 이 두 번 나오는 행의 둘째 값이 그 기록을 가리키면 답이다" 0
id_mkrun 20261012-00000013 90000
mkdir -p "$FX_RUN_DIR/halt/shift"
printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/.S1.md"
printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/shift/.S1#1.md"
ua_case "이식 — 점으로 시작하는 기록 파일은 세지 않는다" 0

# AN APPROVAL BROUGHT IN FROM THE EARLIER RUN IS ANSWERED. The copy a `승인
# 이월` row names with `결과=들임` is an answered record, and a row that brought
# nothing in answers none, in the shell and in the port alike.
id_mkrun 20261012-00000017 90000
mkdir -p "$FX_RUN_DIR/halt"
for h in 'S2P#approved-x-v' 'S2P#1'; do printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/$h.md"; done
ua_case "승인 이월 — 행 앞에는 둘 다 답 없음" 2
fx_row '승인 이월' "세그먼트=-" "스테이지=S2P" "판정 부류=디자인-시스템-판정" "결과=못 들임" "까닭=다이제스트 다름" \
  "출처 런=x" "출처 기록=x/halt/S2P#1.md"
ua_case "승인 이월 — 못 들임 행은 어느 기록의 답도 아니다" 2
check "승인 이월 — 못 들임 행만 있는 기록은 없음 이다" \
  "$(cc__halt_answer_state "$FX_LEDGER" "/${FX_RUN_DIR##*/}/halt/S2P#1.md")" "없음"
fx_row '승인 이월' "세그먼트=-" "스테이지=S2P" "판정 부류=시각-판정" "결과=들임" \
  "중단 기록=$FX_RUN_DIR/halt/S2P#approved-x-v.md" "선택지=승인" "답한 주체=사람" "출처 런=x" "출처 기록=x/halt/S2P#2.md"
ua_case "승인 이월 — 들임 행이 가리키는 사본은 답한 기록이다" 1
check "승인 이월 — 들임 행이 가리키는 사본은 답함 이다" \
  "$(cc__halt_answer_state "$FX_LEDGER" "/${FX_RUN_DIR##*/}/halt/S2P#approved-x-v.md")" "답함"

# A SHIFT'S STOP IS A QUESTION TOO. Its record sits one level down, under
# `halt/shift/`, and a run whose only open question is one of those still waits
# on a person.
id_mkrun 20261012-00000010 90000
mkdir -p "$FX_RUN_DIR/halt/shift"
printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/shift/S1#1.md"
check "유휴 G — 교대 정지 기록만 있어도 답이 없으면 유휴가 아니다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
ua_case "유휴 G 이식" 1
fx_row '중단 답' "중단 기록=/elsewhere/20261012-00000010/halt/S1#1.md" "답=재시도"
check "유휴 G — halt/ 의 같은 이름을 가리키는 답은 교대 기록의 답이 아니다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
ua_case "유휴 G 이식 (halt/ 의 같은 이름을 가리키는 답)" 1
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/shift/S1#1.md" "답=재시도"
check "유휴 G′ — 그 교대 기록을 원장의 중단 답 행이 가리키면 유휴다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴"
ua_case "유휴 G′ 이식" 0

# AN ANSWER THE SHIFT HANDED BACK IS A QUESTION AGAIN. The routing shift could
# not carry it out and wrote a block the gate stamped with the answer's line;
# until a new answer names the record, the run waits on a person.
id_mkrun 20261012-00000011 90000
mkdir -p "$FX_RUN_DIR/halt"
printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/S1#1.md"
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/S1#1.md" "선택지=재수렴"
id_ret_ln=$(grep -n '^- `중단 답` ' "$FX_LEDGER" | tail -1 | cut -d: -f1)
fx_row 'blocked' "스코프=cone" "원인=막힘" "앵커 세그먼트=S1" "사유=중단 답 라우팅 — S1#1.md — 갈래 없음" \
  "근거=중단 답 줄 $id_ret_ln" "막힌 답 줄=$id_ret_ln"
check "유휴 H — 되돌려진 기록이 기다리는 동안 유휴 종료하지 않는다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
ua_case "유휴 H 이식 (되돌림)" 1
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/S1#1.md" "선택지=보류"
check "유휴 H′ — 그 기록에 사람의 새 답이 서면 유휴다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴"
ua_case "유휴 H′ 이식" 0

# A STAGE RECORD THAT POINTS AT THE GATE'S RECORD IS ANSWERED WITH IT. The
# base-move check stops the act and writes its own record; the stage then
# writes one with no options whose `**관측 상세**` names the gate's as
# `게이트 기록=<경로>`. A person answers the gate's record only, and that one
# answer takes both out of the count, in the shell and in the port alike.
id_mkrun 20261012-00000014 90000
mkdir -p "$FX_RUN_DIR/halt/shift"
printf '# 중단 기록\n**관측 상세**: 기지값=a / 지금=b / 자리=들머리 / 행위 종료 코드=수행 안 함 / 동시 행위·사람 커밋 구분 안 함\n' \
  > "$FX_RUN_DIR/halt/shift/S1#1.md"
printf '# 중단 기록\n**분류**: precondition-failed\n**관측 상세**: 게이트가 베이스 이동으로 멈춤 / 게이트 기록=%s\n' \
  "$FX_RUN_DIR/halt/shift/S1#1.md" > "$FX_RUN_DIR/halt/S1#2.md"
check "유휴 I — 게이트 기록과 그것을 가리키는 스테이지 기록이 둘 다 답 없으면 유휴가 아니다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
ua_case "유휴 I 이식 (둘 다 답 없음)" 2
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/shift/S1#1.md" "선택지=재시도"
check "유휴 I′ — 게이트 기록에 답이 서면 그것을 가리키는 스테이지 기록도 답한 것이다" \
  "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴"
ua_case "유휴 I′ 이식 (게이트 기록의 답 하나로 둘 다)" 0
printf '# 중단 기록\n**관측 상세**: 게이트 기록=%s\n' "$FX_RUN_DIR/halt/S1#2.md" > "$FX_RUN_DIR/halt/S1#3.md"
ua_case "유휴 I″ 이식 (가리키는 것은 한 단계뿐 — 스테이지 기록을 가리키는 기록은 답 없음)" 1
# The stage writes the token as its instructions show it: wrapped in backticks,
# or closing the sentence. Neither the backtick nor the `.`/`,` after the path
# is part of the path, so both records are answered with the gate's.
printf '# 중단 기록\n**분류**: precondition-failed\n**관측 상세**: 게이트가 베이스 이동으로 멈춤 / `게이트 기록=%s`.\n' \
  "$FX_RUN_DIR/halt/shift/S1#1.md" > "$FX_RUN_DIR/halt/S1#4.md"
printf '# 중단 기록\n**분류**: precondition-failed\n**관측 상세**: 게이트 기록=%s, 그 기록에 답한다.\n' \
  "$FX_RUN_DIR/halt/shift/S1#1.md" > "$FX_RUN_DIR/halt/S1#5.md"
ua_case "유휴 I‴ 이식 (백틱으로 감싼 포인터와 쉼표로 끝나는 포인터도 게이트 기록의 답으로 닫힘)" 1

# AN EVIDENCE REQUEST ABOUT A PARKED SEGMENT'S CLAUSES IS WITHDRAWN WHEN THE
# SEGMENT RESUMES. The vouching row names the segment; the first later
# `segment` row of it with a `상태` other than `park` takes the question back,
# for the shell and the port alike. A row with no `상태` resumes nothing, a
# later park does not bring the question back, a request naming no segment is
# never withdrawn, and an answered one stays answered.
id_mkrun 20261012-00000018 90000
mkdir -p "$FX_RUN_DIR/halt/shift"
wd_req() {  # wd_req <record name> [field…] — a shift's request and its vouching row
  local r="$FX_RUN_DIR/halt/shift/$1.md"; shift
  printf '# 중단 기록\n' > "$r"
  fx_row 'blocked' "대상=cc" "스코프=cone" "원인=막힘" "앵커 세그먼트=clause-C1" "사유=교대 정지 — 종료 절 근거" \
    "중단 기록=$r" "기록 다이제스트=abc" "자리=종료 절 근거" "$@"
}
wd_state() { cc__halt_answer_state "$FX_LEDGER" "/${FX_RUN_DIR##*/}/halt/shift/$1.md"; }
fx_segment S1 park
wd_req 'clause-C1#1' "묶인 절=C1,C2" "park 세그먼트=S1"
wd_req 'clause-C3#1'
fx_row 'segment' "id=S1" "PR=7"
fx_segment S10 실행중
ua_case "유휴 J 이식 (상태 없는 행과 다른 세그먼트의 재개는 요청을 거두지 않는다)" 2
fx_segment S1 실행중
check "유휴 J — 재개된 세그먼트의 요청은 거둠 이고 세그먼트를 싣지 않은 요청은 없음 이다" \
  "$(wd_state 'clause-C1#1')/$(wd_state 'clause-C3#1')" "거둠/없음"
ua_case "유휴 J 이식 (재개가 요청을 거둔다)" 1
fx_segment S1 park
ua_case "유휴 J 이식 (다시 park 해도 되살아나지 않는다)" 1
wd_req 'clause-C1#2' "묶인 절=C1,C2" "park 세그먼트=S1"
ua_case "유휴 J 이식 (새 요청은 앞의 재개로 거둬지지 않는다)" 2
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/shift/clause-C1#2.md" "선택지=불가능으로 정산"
fx_segment S1 실행중
check "유휴 J′ — 답한 요청은 세그먼트가 재개된 뒤에도 답함 이다" "$(wd_state 'clause-C1#2')" "답함"
wd_req 'clause-C1#3' "묶인 절=C1,C2" "park 세그먼트=S1"
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/shift/clause-C1#3.md" "선택지=불가능으로 정산"
wd_ln=$(grep -n '^- `중단 답` ' "$FX_LEDGER" | tail -1 | cut -d: -f1)
fx_row 'blocked' "스코프=cone" "원인=막힘" "앵커 세그먼트=clause-C1" "사유=중단 답 라우팅 — clause-C1#3.md — 갈래 없음" \
  "근거=중단 답 줄 $wd_ln" "막힌 답 줄=$wd_ln"
ua_case "유휴 J″ 이식 (되돌려진 답은 다시 기다린다)" 2
fx_segment S1 실행중
check "유휴 J″ — 되돌려진 요청도 재개가 거둔다" "$(wd_state 'clause-C1#3')" "거둠"
ua_case "유휴 J″ 이식 (되돌려진 요청의 거둠)" 1

# A RECORD A LATER ATTEMPT OF ITS KEY PASSED NO LONGER WAITS, AND A STALL
# OBSERVATION PROGRESS CONTRADICTS NO LONGER HOLDS THE RUN. One ledger shaped
# like the run that showed both: A#6 passed by A#7's launch evidence, A#1 and
# A#10 answered, B#2 followed only by rows that are not evidence (a lease, a
# wait, a death before the session, a row with no session, a crash, an external
# end, an attempt the run's own end stopped), a colon key `S4:A:0#1` passed by its next attempt, and `S5.md` with no
# attempt number, which nothing passes. On the block side, a `라이브니스 침묵`
# released by the progress after it, and three that progress does not release:
# a `원인=막힘` row, a `원인=불명` row that names its target, and a stall
# observation followed only by a park segment row, a wait and a shift launch.
id_mkrun 20261012-00000015 90000
mkdir -p "$FX_RUN_DIR/halt"
for h in 'A#1' 'A#6' 'A#10' 'B#2' 'S4:A:0#1' 'S5'; do
  printf '# 중단 기록\n' > "$FX_RUN_DIR/halt/$h.md"
done
fx_blocked '라이브니스 침묵' 불명
fx_blocked '픽스처 막힘' 막힘
fx_row 'blocked' "대상=S1" "스코프=run" "원인=불명" "사유=적용 불명"
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/A#1.md" "선택지=재시도"
fx_row 'stage-result' "스테이지=A" "실행 버전=7" "종류=implement" "세션 id=sess-a7" "종단 부류=정상 완료"
fx_row '중단 답' "중단 기록=$FX_RUN_DIR/halt/A#10.md" "선택지=보류"
fx_row 'stage-lease' "계보=B:B#3"
fx_row 'stage-wait' "계보=B:B#3"
fx_row 'stage-result' "스테이지=B" "실행 버전=3" "세션 id=미상" "답 운반=있음" "종단 부류=정상 완료"
fx_row 'stage-result' "스테이지=B" "실행 버전=4" "세션 id=-" "차단=파견 전" "종단 부류=정상 완료"
fx_row 'stage-result' "스테이지=B" "실행 버전=5" "세션 id=sess-b5" "관측=스폰 전 대기 중 — 픽스처" "종단 부류=정상 완료"
fx_row 'stage-result' "스테이지=B" "실행 버전=6" "세션 id=sess-b6" "종단 부류=크래시"
fx_row 'stage-result' "스테이지=B" "실행 버전=7" "세션 id=sess-b7" "종단 부류=외부 종료"
fx_row 'stage-result' "스테이지=B" "실행 버전=8" "세션 id=sess-b8" "종단 부류=의도된 park" "런 종료 멈춤=마감"
fx_row 'stage-result' "스테이지=S4:A:0" "실행 버전=2" "세션 id=sess-s4" "종단 부류=의도된 park"
fx_row 'stage-result' "스테이지=S5" "실행 버전=2" "세션 id=sess-s5" "종단 부류=정상 완료"
fx_blocked '세그먼트 미개시' 불명
fx_segment S1 park
fx_row 'stage-wait' "계보=B:B#8"
fx_row '교대 기동' "교대=2"
ua_case "자동 처리 — 다음 시도의 기동 증거가 지난 기록과 답한 기록은 빠지고 B#2·S5 만 남는다" 2
check "자동 처리 — 자동 처리된 기록 목록" \
  "$(cc_auto_handled_halts "$FX_RUN_DIR" "$FX_LEDGER" | LC_ALL=C sort | tr '\t\n' ' |')" \
  "A#6 A#7 implement|S4:A:0#1 S4:A:0#2 -|"
check "자동 처리 — 답한 기록은 다음 시도가 있어도 답함이다" \
  "$(cc__halt_answer_state "$FX_LEDGER" "/${FX_RUN_DIR##*/}/halt/A#1.md")" "답함"
ab_sh=$(cc_unresolved_blocked "$FX_LEDGER")
check "진행 풀림 — 포트의 미해소 막힘이 셸과 같다" "$(port unresolved-blocked "$FX_LEDGER")" "$ab_sh"
check "진행 풀림 — 진행이 뒤따른 라이브니스 침묵만 풀리고 셋이 남는다" \
  "$(printf '%s\n' "$ab_sh" | cut -f2 | tr '\n' '|')" "세그먼트 미개시|적용 불명|픽스처 막힘|"
le_sh=$(cc__launch_evidence_rows < "$FX_LEDGER" | tr -d '\n')
check "기동 증거 — 포트의 행별 판정이 셸과 같다" "$(port launch-evidence-rows < "$FX_LEDGER" | tr -d '\n')" "$le_sh"
check "기동 증거 — A#7·S4:A:0#2·S5#2 세 행만 증거다" "$(printf '%s' "$le_sh" | tr -cd 1 | wc -c | tr -d ' ')" "3"

# A RECORD THAT PUTS OPTIONS BEFORE A PERSON IS NOT PASSED BY THE NEXT ATTEMPT.
# A visual step stopped on a record with two options and was dispatched again:
# the second attempt's launch evidence leaves that record waiting, in the shell
# and in the port alike. A refutation stop's options are answered from the
# design document, so the same evidence still passes it.
id_mkrun 20261012-00000016 90000
mkdir -p "$FX_RUN_DIR/halt"
{ printf '<!-- cc-pipeline-halt v1; writer=visual-unattended; reader=orchestrator; stage=S2V#1; run=x -->\n'
  printf '**스텝**: Step 2 화면 재사용 — 픽스처\n**선택지**:\n'
  printf '%s\n' '- `재사용으로 진행` — 이전 화면을 그대로 쓴다' '- `다시 생성` — 화면을 새로 만든다'
  printf '<!-- /cc-pipeline-halt v1 -->\n'; } > "$FX_RUN_DIR/halt/S2V#1.md"
{ printf '<!-- cc-pipeline-halt v1; writer=implement-unattended; reader=orchestrator; stage=S2#1; run=x -->\n'
  printf '**스텝**: Step 3 구현 결함 반증 — 픽스처\n**선택지**:\n'
  printf '%s\n' '- `구현 수정` — 같은 런의 교대가 이 기록을 수정 대상으로 구현을 다시 파견한다'
  printf '<!-- /cc-pipeline-halt v1 -->\n'; } > "$FX_RUN_DIR/halt/S2#1.md"
fx_row 'stage-result' "스테이지=S2V" "실행 버전=2" "세션 id=sess-v2" "종단 부류=정상 완료"
fx_row 'stage-result' "스테이지=S2" "실행 버전=2" "세션 id=sess-s2" "종단 부류=정상 완료"
ua_case "사람 선택지 기록 — 뒤 시도의 기동 증거가 있어도 선택지 기록은 남고 반증 기록은 빠진다" 1
check "사람 선택지 기록 — 자동 처리된 기록 목록에 반증 기록만 있다" \
  "$(cc_auto_handled_halts "$FX_RUN_DIR" "$FX_LEDGER" | cut -f1 | tr '\n' '|')" "S2#1|"

# A RECORD `halt-answer` WOULD REFUSE IS NOT HELD. An option record left without
# its closing fence or its opening header by an attempt that exited non-zero is
# never moved aside as malformed, and the gate's `중단 답` refuses it, so no
# answer could release a key held on it. The next attempt passes it, in the
# shell and in the port alike, and the complete option record above still waits.
{ printf '<!-- cc-pipeline-halt v1; writer=visual-unattended; reader=orchestrator; stage=S3V#1; run=x -->\n'
  printf '**스텝**: Step 2 화면 재사용 — 펜스 없음\n**선택지**:\n'
  printf '%s\n' '- `재사용으로 진행` — 이전 화면을 그대로 쓴다' '- `다시 생성` — 화면을 새로 만든다'
} > "$FX_RUN_DIR/halt/S3V#1.md"
{ printf '**스텝**: Step 2 화면 재사용 — 머리줄 없음\n**선택지**:\n'
  printf '%s\n' '- `재사용으로 진행` — 이전 화면을 그대로 쓴다' '- `다시 생성` — 화면을 새로 만든다'
  printf '<!-- /cc-pipeline-halt v1 -->\n'; } > "$FX_RUN_DIR/halt/S4V#1.md"
fx_row 'stage-result' "스테이지=S3V" "실행 버전=2" "세션 id=sess-v3" "종단 부류=정상 완료"
fx_row 'stage-result' "스테이지=S4V" "실행 버전=2" "세션 id=sess-v4" "종단 부류=정상 완료"
check "불완전한 선택지 기록 — 셸은 펜스나 머리줄이 없는 기록을 사람 대기로 묶지 않는다" \
  "$(cc_halt_person_held "$FX_RUN_DIR/halt/S3V#1.md" && printf 묶음 || printf 안묶음)/$(cc_halt_person_held "$FX_RUN_DIR/halt/S4V#1.md" && printf 묶음 || printf 안묶음)/$(cc_halt_person_held "$FX_RUN_DIR/halt/S2V#1.md" && printf 묶음 || printf 안묶음)" \
  "안묶음/안묶음/묶음"
ua_case "불완전한 선택지 기록 — 뒤 시도의 기동 증거로 빠지고 완결된 선택지 기록만 남는다" 1
check "불완전한 선택지 기록 — 자동 처리된 기록 목록에 두 불완전 기록과 반증 기록이 있다" \
  "$(cc_auto_handled_halts "$FX_RUN_DIR" "$FX_LEDGER" | cut -f1 | LC_ALL=C sort | tr '\n' '|')" "S2#1|S3V#1|S4V#1|"

id_mkrun 20261012-0000000c 90000
fx_approval A1 대기
check "유휴 C — 대기 중인 승인이 있으면 유휴가 아니다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
fx_approval A1 승인됨
check "유휴 C′ — 그 승인이 풀리면 유휴다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴"

id_mkrun 20261012-0000000d 90000
check "유휴 D — 아무도 기다리지 않는 런은 유휴다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴"
check "유휴 D 폴러 — done 없이도 끝났다" "$(read_poller "$FX_RUN_DIR" "$FX_LEDGER")" "끝남"
check "유휴 D — 술어는 done 을 쓰지 않는다" "$( [ -e "$FX_RUN_DIR/done" ] && printf 있음 || printf 없음 )" "없음"
ag_shift_live "$FX_RUN_DIR" "$ST_PID"
check "유휴 D′ — 살아 있는 교대가 있으면 유휴가 아니다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
rm -f "$FX_RUN_DIR/shift.live"
fx_stage_live S9
check "유휴 D″ — 살아 있는 스테이지가 있으면 유휴가 아니다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"

id_mkrun 20261012-0000000e 4000
check "유휴 E — 기본 임계(24시간) 안에서는 유휴가 아니다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER")" "유휴 아님"
check "유휴 E — 임계를 인자로 줄이면 같은 런이 유휴다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER" 3600)" "유휴"
check "유휴 E — 숫자 아닌 임계는 유휴가 아니다" "$(idle_of "$FX_RUN_DIR" "$FX_LEDGER" 1h)" "유휴 아님"
check "기본 임계는 24시간이다" "$CC_RUN_IDLE_EXIT_SECONDS" "86400"

# A watcher started again on a run its predecessor left as idle. The heartbeat's
# `마지막성장` stays a day old once that watcher is gone, so the clock has to come
# from somewhere it does not reach. F′ is F with the ledger aged back, so the
# appended row is what F's answer rests on; F″ is F′ with a caller that started
# watching just now, so the start epoch is what F″'s answer rests on.
id_mkrun 20261012-0000000f 90000
fx_row 'handoff' "사유=중단"
check "유휴 F — 묵은 하트비트가 있어도 원장에 방금 행이 붙었으면 유휴가 아니다" \
  "$(cc_run_idle_exit "$FX_RUN_DIR" "" "$FX_LEDGER" && printf '유휴' || printf '유휴 아님')" "유휴 아님"
fx_age_file "$FX_LEDGER" 90000
check "유휴 F′ — 원장도 하루 넘게 조용하면 유휴다" \
  "$(cc_run_idle_exit "$FX_RUN_DIR" "" "$FX_LEDGER" && printf '유휴' || printf '유휴 아님')" "유휴"
check "유휴 F″ — 같은 런이라도 방금 지켜보기 시작한 호출자에게는 유휴가 아니다" \
  "$(cc_run_idle_exit "$FX_RUN_DIR" "" "$FX_LEDGER" "$(date -u +%s)" && printf '유휴' || printf '유휴 아님')" "유휴 아님"
check "유휴 F‴ — 임계보다 오래 지켜본 호출자에게는 유휴다" \
  "$(cc_run_idle_exit "$FX_RUN_DIR" "" "$FX_LEDGER" "$(( $(date -u +%s) - 90000 ))" && printf '유휴' || printf '유휴 아님')" "유휴"

# ---------------------------------------------------------------------------
# The ledger readers' one-pass tables against the per-id pipelines they replaced.
#
# THE ORACLE IS THE OLD CODE, RUN. The approval and segment readers, and the
# watcher's `open_approval_ids`, answer from one `awk` table now; their output
# bytes and exit codes have to be the old pipelines', because the gate sources
# the same readers. The oracle is the base commit's own `liveness.sh` and
# `watch.sh` when this clone holds that commit; a shallow clone does not, and
# there the oracle is the current file with the table turned off, which runs
# the per-id pipeline each reader keeps beside its table. The label names which
# oracle ran.
#
# EACH LEDGER LANDS ON AN EDGE: ids that overlap as prefixes and substrings, an
# id quoted inside another approval's question, an id in the last field, one
# with trailing blanks, a reopened id, segment ids after a later `id=`, merged
# segments whose apply is still owed, an empty and a missing ledger, a last line
# without a newline — and the ledgers the table must decline: glob characters
# and blanks in an id, a Unicode blank after a value, a row that is not UTF-8.
# Each is read in the C locale, a UTF-8 one and the ambient one, from a
# directory where a glob id has something to expand to.
# ---------------------------------------------------------------------------
EQ_BASE=6968d458990d51326d7094dc20747f16562e8315
EQ_DIR="$WORK/eq"
mkdir -p "$EQ_DIR/cwd" "$EQ_DIR/out"
: > "$EQ_DIR/cwd/G1"; : > "$EQ_DIR/cwd/Gx"
if ( cd "$repo_root" && git cat-file -e "$EQ_BASE:plugins/cc-cmds/orchestrator/liveness.sh" ) 2>/dev/null; then
  ( cd "$repo_root" && git show "$EQ_BASE:plugins/cc-cmds/orchestrator/liveness.sh" ) > "$EQ_DIR/oracle-liveness.sh"
  ( cd "$repo_root" && git show "$EQ_BASE:plugins/cc-cmds/orchestrator/watch.sh" ) \
    | sed -n '/^open_approval_ids() {/,/^}/p' > "$EQ_DIR/oracle-oai.sh"
  EQ_KIND="베이스 ${EQ_BASE%"${EQ_BASE#????????}"}"
  EQ_OFF=":"
else
  cp "$LIVENESS" "$EQ_DIR/oracle-liveness.sh"
  sed -n '/^open_approval_ids() {/,/^}/p' "$WATCH" > "$EQ_DIR/oracle-oai.sh"
  EQ_KIND="표를 끈 현재 판"
  EQ_OFF='cc__table_into() { return 1; }'
fi
sed -n '/^open_approval_ids() {/,/^}/p' "$WATCH" > "$EQ_DIR/new-oai.sh"
check "동치 — 오라클의 open_approval_ids 를 꺼냈다" "$( [ -s "$EQ_DIR/oracle-oai.sh" ] && printf 있음 || printf 없음 )" "있음"
check "동치 — 새 open_approval_ids 를 꺼냈다" "$( [ -s "$EQ_DIR/new-oai.sh" ] && printf 있음 || printf 없음 )" "있음"

eq_run() {
  # eq_run <liveness> <prelude> <oai file> <function> <ledger> <locale> <out>
  # — runs one reader under `set -euo pipefail` and prints its exit code.
  local rc=0
  ( cd "$EQ_DIR/cwd" || exit 97
    if [ -n "$6" ]; then LC_ALL=$6; export LC_ALL; fi
    CC_EQ_L="$1" CC_EQ_P="$2" CC_EQ_O="$3" LEDGER="$5" \
      bash -c 'set -euo pipefail; . "$CC_EQ_L"; eval "$(cat "$CC_EQ_O")"; eval "$CC_EQ_P"; "$1" "$2"' eq "$4" "$5"
  ) > "$7" 2>/dev/null || rc=$?
  printf '%s' "$rc"
}

EQ_L="$EQ_DIR/ledgers"; mkdir -p "$EQ_L"
printf '%s\n' \
  '- `run` | 시작=2026-11-10T00:00:00Z' \
  '- `승인` | 승인 id=A1 | 상태=대기 | 절단점=경계 | 질문=첫째' \
  '- `승인` | 승인 id=A10 | 상태=대기 | 절단점=커밋' \
  '- `승인` | 승인 id=A10x | 상태=대기' \
  '- `승인` | 승인 id=A1 | 상태=승인' \
  '- `승인` | 승인 id=B2 | 상태=대기 | 질문=승인 id=A10 을 보고 | 절단점=-' \
  '- `승인` | 승인 id=C3 | 상태=승인 | 질문=앞서 | 승인 id=A10x | 를 다시' \
  '- `승인` | 승인 id=Z9  | 상태=대기 ' \
  '- `승인` | 승인 id=Q1 | 상태=대기 | 상태=거부 | 상태=대기 |' \
  '- `승인` | 승인 id=A1 | 상태=대기 | 절단점=경계  ' \
  '- `blocked` | 승인 id=X1 | 상태=대기 |' \
  '- `승인`  | 승인 id=D4 | 상태=대기 |' > "$EQ_L/appr"
printf '%s' '- `승인` | 상태=대기 | 승인 id=L1' >> "$EQ_L/appr"
printf '%s\n' \
  '- `segment` | id=S1 | 상태=실행중' \
  '- `segment` | id=S10 | 상태=머지됨' \
  '- `segment` | id=S1 | 상태=머지됨 | 적용=대기' \
  '- `segment` | id=S2 | 상태=머지됨 | 적용=미정산' \
  '- `segment` | id=S3 | 상태=머지됨 | 적용=대기' \
  '- `segment` | id=S3 | 상태=park | 적용=불명' \
  '- `segment` | id=S4 | 상태=완료 | 메모=xid=S9 ' \
  '- `segment` | id=S5  | 상태=실행중' \
  '- `segment` | 앵커 id=S6|상태=완료' \
  '- `segment` | id=S7 | 상태=머지됨 | 상태=park ' \
  '- `segment` | id=S8 | 상태=' > "$EQ_L/seg"
printf '%s' '- `segment` | id=S11 | 상태=완료' >> "$EQ_L/seg"
cat "$EQ_L/appr" > "$EQ_L/both"; printf '\n' >> "$EQ_L/both"; cat "$EQ_L/seg" >> "$EQ_L/both"
: > "$EQ_L/empty"
printf '%s\n' '- `run` | 시작=2026-11-10T00:00:00Z' > "$EQ_L/norows"
printf '%s\n' '- `승인` | 승인 id=G* | 상태=대기 |' '- `승인` | 승인 id=a b | 상태=대기 |' \
  '- `승인` | 승인 id=[x] | 상태=대기 |' > "$EQ_L/glob"
printf '%s\n' '- `segment` | id=G* | 상태=실행중' >> "$EQ_L/glob"
printf '%s\n' '- `승인` | 승인 id=U1 | 상태=대기　|' '- `승인` | 승인 id=U2 | 상태=대기'$'\xc2\xa0''|' > "$EQ_L/ublank"
printf '%s\n' '- `segment` | id=U3 | 상태=완료'$'\xe3\x80\x80' >> "$EQ_L/ublank"
printf '%s\n' '- `승인` | 승인 id=V1 | 상태=대기 | 질문='$'\xff''x |' > "$EQ_L/badutf8"
printf '%s\n' '- `segment` | id=V2 | 상태=완료 | '$'\xfe' >> "$EQ_L/badutf8"

eq_utf8=$(locale -a 2>/dev/null | grep -i -m1 -E '^(en_US|C|ko_KR)\.utf-?8$' || true)
eq_n=0; eq_bad=0; eq_detail=""
for eq_led in appr seg both empty norows glob ublank badutf8 missing; do
  eq_path="$EQ_L/$eq_led"
  for eq_loc in "" C ${eq_utf8:+"$eq_utf8"}; do
    for eq_fn in cc_open_approvals cc_open_approval_rows cc_nonterminal_segments cc_segment_states cc_segment_count open_approval_ids; do
      eq_tag="$eq_led.${eq_loc:-ambient}.$eq_fn"
      eq_ro=$(eq_run "$EQ_DIR/oracle-liveness.sh" "$EQ_OFF" "$EQ_DIR/oracle-oai.sh" "$eq_fn" "$eq_path" "$eq_loc" "$EQ_DIR/out/$eq_tag.old")
      eq_rn=$(eq_run "$LIVENESS" ":" "$EQ_DIR/new-oai.sh" "$eq_fn" "$eq_path" "$eq_loc" "$EQ_DIR/out/$eq_tag.new")
      eq_n=$((eq_n + 1))
      if [ "$eq_ro" != "$eq_rn" ] || ! cmp -s "$EQ_DIR/out/$eq_tag.old" "$EQ_DIR/out/$eq_tag.new"; then
        eq_bad=$((eq_bad + 1)); eq_detail="$eq_detail $eq_tag(rc $eq_ro/$eq_rn)"
      fi
    done
  done
done
check "동치 ($EQ_KIND) — 원장 판독 여섯 개가 옛 파이프라인과 출력·종료 코드가 다른 경우의 수${eq_detail:+ —$eq_detail}" "$eq_bad" "0"
check "동치 — 비교가 공허하지 않다 (원장 9 × 로캘 × 판독 6 이상)" "$( [ "$eq_n" -ge 108 ] && printf 예 || printf "아니오 ($eq_n)" )" "예"
check "동치 — 여섯 판독이 쓸 답을 실제로 냈다 (A1·A10·B2·Q1·D4 가 열림)" \
  "$(tr '\n' ' ' < "$EQ_DIR/out/appr.C.open_approval_ids.new")" "A1 A10 B2 D4 Q1 "

eq_tbl() { ( cd "$EQ_DIR/cwd" && bash -c '. "$1"; "$2" "$3" | { IFS= read -r l; printf "%s" "$l"; cat >/dev/null; }' eq "$LIVENESS" "$1" "$2" ); }
check "동치 — 안전한 원장에서는 승인 표가 실제로 쓰인다" \
  "$( [ "$(eq_tbl cc__approval_table "$EQ_L/appr")" != F ] && printf 표 || printf 물러남 )" "표"
check "동치 — 안전한 원장에서는 세그먼트 표가 실제로 쓰인다" \
  "$( [ "$(eq_tbl cc__segment_table "$EQ_L/seg")" != F ] && printf 표 || printf 물러남 )" "표"
for eq_led in glob ublank badutf8; do
  check "동치 — $eq_led 원장에서는 승인 표가 물러난다" "$(eq_tbl cc__approval_table "$EQ_L/$eq_led")" "F"
  check "동치 — $eq_led 원장에서는 세그먼트 표가 물러난다" "$(eq_tbl cc__segment_table "$EQ_L/$eq_led")" "F"
done
check "동치 — 기본이 아닌 IFS 에서는 표를 쓰지 않는다" \
  "$(bash -c '. "$1"; IFS=$'"'"'\n'"'"'; if cc__table_into t cc__approval_table "$2"; then printf 표; else printf 물러남; fi' eq "$LIVENESS" "$EQ_L/appr")" "물러남"

# The fingerprint and the epoch conversion now set a variable rather than
# print; the printing forms wrap them and must print what they printed.
eq_dead=$(bash -c 'echo $$')
for eq_pid in "$$" "$eq_dead"; do
  eq_old=$( { LC_ALL=C ps -o lstart= -p "$eq_pid" 2>/dev/null || true; } | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//' | od -c)
  eq_new=$(bash -c '. "$1"; cc_proc_fingerprint "$2"' eq "$LIVENESS" "$eq_pid" | od -c)
  check "지문 — 감싼 cc_proc_fingerprint 가 옛 ps|sed 와 같은 바이트를 낸다 (pid $eq_pid)" "$eq_new" "$eq_old"
done
check "지문 — 살아 있는 pid 의 지문이 비어 있지 않다" \
  "$( [ -n "$(bash -c '. "$1"; cc_proc_fingerprint $$' eq "$LIVENESS")" ] && printf 있음 || printf 없음 )" "있음"
for eq_iso in 1970-01-01T00:00:00Z 2000-02-29T23:59:59Z 2026-11-10T12:34:56Z; do
  check "시각 — cc_epoch_to_iso 가 cc_iso_to_epoch 의 역이다 ($eq_iso)" \
    "$(bash -c '. "$1"; cc_epoch_to_iso "$(cc_iso_to_epoch "$2")"' eq "$LIVENESS" "$eq_iso")" "$eq_iso"
done
check "시각 — 정수가 아닌 epoch 은 빈 답이다" "$(bash -c '. "$1"; cc_epoch_to_iso 1x' eq "$LIVENESS")" ""

# The two forms of the ISO-to-epoch conversion are two bodies, not a wrapper
# and its core: the printing one stays self-contained because a test lifts it
# on its own source text. So they are held to one answer over stamps that parse,
# stamps that do not, and the edges where the digit extraction differs — extra
# digits, digits outside the ASCII range, a leading-zero month and an empty input.
for eq_iso in 1970-01-01T00:00:00Z 2000-02-29T23:59:59Z 2026-11-10T12:34:56Z 2099-12-31T23:59:59Z \
              2024-01-08T09:08:07Z 20261110T123456Z 2026-11-10T12:34:56.789Z 1969-12-31T23:59:59Z \
              2026-13-01T00:00:00Z 2026-11-32T00:00:00Z 2026-11-10 '' 'x' '２０２６-11-10T12:34:56Z'; do
  check "시각 — cc_iso_to_epoch_into 가 cc_iso_to_epoch 와 같은 답을 낸다 ('$eq_iso')" \
    "$(bash -c '. "$1"; cc_iso_to_epoch_into v "$2"; printf "%s" "$v"' eq "$LIVENESS" "$eq_iso")" \
    "$(bash -c '. "$1"; cc_iso_to_epoch "$2"' eq "$LIVENESS" "$eq_iso")"
done

# ---------------------------------------------------------------------------
# The observer as the run's watcher
# ---------------------------------------------------------------------------
# When the observer holds a run's watcher job, `watch.pid` names the observer's
# own pid and the observer rewrites `watch.heartbeat`. The status line, the pane
# and `liveness.sh` must read that as a watcher that is alive — the same as the
# loop it stands in for — and `liveness.sh` must not count that pid as a stage.
# The job here is a fixture module in a copy of the observer's tree, the only
# place modules are loaded from; it writes the heartbeat in the watcher's field
# order every second. The observer is started in this suite's own state root
# with the switch on and the stage's names dropped, and stopped on the way out.
if command -v python3 >/dev/null 2>&1; then
  OW_TREE="$WORK/obtree"
  OW_PY="$OW_TREE/orchestrator/observer.py"
  mkdir -p "$OW_TREE/.claude-plugin" "$OW_TREE/orchestrator"
  cp "$repo_root/plugins/cc-cmds/orchestrator/observer.py" \
     "$repo_root/plugins/cc-cmds/orchestrator/observer-protocol" "$OW_TREE/orchestrator/"
  cp "$repo_root/plugins/cc-cmds/.claude-plugin/plugin.json" "$OW_TREE/.claude-plugin/"
  cat > "$OW_TREE/orchestrator/observer_watchfx.py" <<'PY'
import os
import time

JOB = "watchfx"
PID_FILE = "watch.pid"


def probes(run):
    return []


def tick(ctx, run, changed, now):
    t = int(time.time())
    tmp = os.path.join(run, ".watch.heartbeat.tmp")
    with open(tmp, "w") as f:
        f.write("관측기 원장 0초 전 갱신 · 스테이지 0개 · 대기 승인 0건 · 비종단 세그먼트 1개"
                " · 생존=- · 원장크기=1 · 마지막성장=%d\n" % t)
    os.rename(tmp, os.path.join(run, "watch.heartbeat"))
    return now + 1
PY
  trap 'XDG_STATE_HOME="$WORK/state" python3 "$OW_PY" stop >/dev/null 2>&1; fx_reap; rm -rf "$WORK"' EXIT
  fx_mkrun run-obw; fx_ledger_path; fx_session_index sess-obw run-obw
  fx_segment S1 실행중
  mkdir -p "$FX_RUN_DIR/plugin/cc-cmds/orchestrator"
  cp "$repo_root/plugins/cc-cmds/orchestrator/observer-protocol" "$FX_RUN_DIR/plugin/cc-cmds/orchestrator/"
  ow_rc=0
  env -u CI -u CC_CMDS_OBSERVER -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID \
    python3 "$OW_PY" adopt --run-dir "$FX_RUN_DIR" --job watchfx </dev/null >/dev/null 2>"$WORK/ow.err" || ow_rc=$?
  check "OW 관측기가 감시기 작업을 맡는다 (adopt 종료 코드)" "$ow_rc" 0
  wait_until [ -s "$FX_RUN_DIR/watch.heartbeat" ]
  ow_pid=$(tr -d '[:space:]' < "$XDG_STATE_HOME/cc-cmds/observer/observer.pid" 2>/dev/null)
  check "OW watch.pid 가 관측기의 pid 다" "$(tr -d '[:space:]' < "$FX_RUN_DIR/watch.pid" 2>/dev/null)" "${ow_pid:-없음}"
  if [ -s "$FX_RUN_DIR/watch.heartbeat" ]; then ok "OW 관측기가 watch.heartbeat 를 쓴다"
  else bad "OW 관측기가 watch.heartbeat 를 쓴다" "기다림 상한 안에 생기지 않았다 — $(cat "$WORK/ow.err" 2>/dev/null)"; fi
  ow_grew=$(sed -n 's/.*마지막성장=\([0-9][0-9]*\).*/\1/p' "$FX_RUN_DIR/watch.heartbeat" 2>/dev/null)
  ow_sl=$(fx_statusline_stdin sess-obw | bash "$SL")
  check "OW 상태줄 — 그 런을 그린다" "$(printf '%s' "$ow_sl" | cut -d' ' -f2)" run-obw
  case "$ow_sl" in
    *워처*) bad "OW 상태줄 — 관측기가 맡은 감시기를 살아 있는 감시기로 읽는다" "'$ow_sl'" ;;
    *)      ok "OW 상태줄 — 관측기가 맡은 감시기를 살아 있는 감시기로 읽는다" ;;
  esac
  ow_row=$(fx_statusline_stdin sess-obw | CC_SL_PANE_FIELDS=1 bash "$SL" | awk -F'\t' '$1 == "cc-sl" { print; exit }')
  ow_pane=$(bash "$PANE" sess-obw)
  check "OW 실행 판 — 그 런을 그린다" "$(printf '%s\n' "$ow_pane" | sed -n '1p' | cut -f4)" run-obw
  case "$ow_pane" in
    *"워처 없음"*|*"워처 미기동"*) bad "OW 실행 판 — 관측기가 맡은 감시기를 살아 있는 감시기로 읽는다" "$(printf '%s\n' "$ow_pane" | sed -n '2,4p')" ;;
    *) ok "OW 실행 판 — 관측기가 맡은 감시기를 살아 있는 감시기로 읽는다" ;;
  esac
  check "OW 상태줄 필드 행 — 감시기 판정이 ok 다" "$(printf '%s' "$ow_row" | cut -f9)" ok
  check "OW liveness — 관측기의 watch.pid 는 스테이지로 세지 않는다" "$(read_shared "$FX_RUN_DIR")" 0
  check "OW liveness — 관측기의 watch.pid 는 고아 스테이지가 아니다" \
    "$(CC_RD="$FX_RUN_DIR" bash -c '. "$0"; cc_orphan_stages "$CC_RD"' "$LIVENESS")" ""
  check "OW liveness — 원장 성장 시각은 관측기가 쓴 하트비트의 값이다" \
    "$(CC_RD="$FX_RUN_DIR" bash -c '. "$0"; cc_ledger_growth_at "$CC_RD"' "$LIVENESS")" "${ow_grew:-없음}"
  python3 "$OW_PY" stop >/dev/null 2>&1
  wait_until test ! -e "$XDG_STATE_HOME/cc-cmds/observer/observer.pid"
  check "OW stop 뒤에 observer.pid 가 남지 않는다" \
    "$([ -e "$XDG_STATE_HOME/cc-cmds/observer/observer.pid" ] && echo 남음 || echo 없음)" 없음
else
  printf 'SKIP: OW python3 이 없어 관측기 감시기 사례를 건너뛴다\n'
fi

printf '\n통과 %s · 실패 %s\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
