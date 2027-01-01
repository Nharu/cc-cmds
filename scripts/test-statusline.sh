#!/usr/bin/env bash
# lint-bash-portability: self-skip
# Test the status line, the shared wrapper grammar, and the apply path that
# installs it.
#
# TWO GUARANTEES THAT DO NOT COVER EACH OTHER. The apply proves the settings
# file ends up correct and no worse than it started; this suite proves the
# script is TOTAL — that every degraded input still yields one valid line and
# exit 0. The apply's own verify run only happens on a first install now, and
# even there it exercises whichever branch the installed path reaches on that
# machine, so it can never stand in for the cases below.
#
# WHAT THE ISOLATION HIDES. Every case here sets `XDG_STATE_HOME`, so the real
# environment's branch — the variable unset, falling back to `$HOME/.local/state`
# — is never executed for the run index. That shape is pinned by a separate
# textual assertion rather than left to the fixture, which by construction cannot
# reach it. The borrow record's path is the exception: SB05 renders with the
# variable unset and `HOME` pointed at a fixture, so its fallback branch runs.
#
# THE HAND-WRITTEN COPY OF THE WRAPPER GRAMMAR LIVES HERE, and this is one of
# exactly two files allowed to hold one. A suite that sourced the implementation
# it is testing would turn every comparison into a tautology.
# `scripts/lint-statusline-wrapper-pins.sh` pins both production rules against
# this file and asserts that no third file carries the literal.
#
# Usage: bash scripts/test-statusline.sh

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

# AND THE STAGE GUARD IS CLEARED FOR THIS WHOLE PROCESS. The hook exits
# immediately when it sees a pipeline stage session, and this suite is run from
# one — inside a stage every case that drives the hook would observe a silent
# rc 0 and read it as the behaviour under test. The guard itself is exercised by
# the hook suite, which sets the variable deliberately.
unset CC_PIPELINE_STAGE_ID


script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
SL="$repo_root/plugins/cc-cmds/orchestrator/statusline.sh"
APPLY="$repo_root/plugins/cc-cmds/orchestrator/apply-statusline.sh"
CMDLIB="$repo_root/plugins/cc-cmds/orchestrator/statusline-command.sh"
LIVENESS="$repo_root/plugins/cc-cmds/orchestrator/liveness.sh"
HOOK="$repo_root/plugins/cc-cmds/hooks/statusline-sessionstart.sh"
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-statusline-test.XXXXXX")
XDG_STATE_HOME="$WORK/state"
export XDG_STATE_HOME
mkdir -p "$XDG_STATE_HOME"
# The session's config directory decides whose view of a borrow the line shows,
# and a stage running this suite carries its own. Unset, every case below that
# does not name one sees what a session with none would.
unset CLAUDE_CONFIG_DIR
trap 'fx_reap; chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

# THE APPLY CASES INSTALL FROM A COPY, NOT FROM THIS CHECKOUT. `--plugin-dir`
# parks on a linked git worktree, and this suite is run from one about as often
# as from a clone — pointing the apply at its own tree would make every case
# below pass or park depending on where somebody happened to check the
# repository out. The copy is made here rather than carried in the repository so
# it cannot drift from the files it is a copy of.
#
# THE SHARED GRAMMAR FILE IS PART OF THE COPY. The installer sources it out of
# `--plugin-dir`, so a plugin tree without it is a partial checkout.
#
# AND SO IS THE INSTALLER ITSELF, because the hook resolves it out of the same
# `--plugin-dir` rather than being told where it is. A tree without it makes
# every hook-driven case end at an exit code outside the verdict band, which
# looks exactly like a hook that decided to do nothing.
APLUG="$WORK/plugin"
mkdir -p "$APLUG/orchestrator"
cp "$SL" "$LIVENESS" "$CMDLIB" "$APPLY" "$APLUG/orchestrator/"
chmod +x "$APLUG/orchestrator/statusline.sh"

# A plugin directory that does NOT exist, standing in for the older cache
# version an installed wrapper points at after a marketplace update. It is never
# created: the recogniser must not stat the path it recognises.
OLDPLUG="$WORK/oldplug"
OLDSL="$OLDPLUG/orchestrator/statusline.sh"

passed=0; failed=0; skipped=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
skip() { skipped=$((skipped + 1)); printf 'SKIP: %s — %s\n' "$1" "${2:-}"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
differ(){ if [ "$2" != "$3" ]; then ok "$1"; else bad "$1" "두 값이 같다: '$2'"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$2' 에 '$3' 없음" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1" "'$2' 에 '$3' 가 있음" ;; *) ok "$1" ;; esac; }

# TWO RENDERS TAKEN A MOMENT APART ARE NOT ONE OBSERVATION. A case that compares
# one render against another is asking which script produced the bytes, but the
# line carries two slots no script owns: the elapsed a live stage gets from
# `ps -o etime=` and the ledger age computed against a wall clock, both at
# one-second resolution. A second boundary falling between the two command
# substitutions turns one fact into two strings — measured as a red suite in
# roughly one run of seven, at three different cases. Stripping the slots from
# BOTH sides costs those assertions nothing, because neither slot names a script.
#
# NO COMPARISON THROUGH THIS FUNCTION RUNS WITH A BORROW RECORD PRESENT. The
# borrow segment can end the line in a `홈 HH:MM` clock, which is exactly the
# trailing digit run the first expression removes, so the SB cases compare
# literals and never call it.
#
# THE ELAPSED IS NOT ALWAYS LAST. A run whose watcher heartbeat is missing or
# stale, or whose observer is stale, gets its watcher slot appended after the
# elapsed (`⟳ run-live S1 00:01 · 워처 없음`), so the trailing-digit expression
# finds nothing to remove and the clock survives into the comparison. The
# first expression takes the elapsed out from in front of that slot and keeps
# the slot, which does name a fact both sides must agree on.
strip_clock() {
  sed -E -e 's/ [0-9][0-9:-]*( · (워처 [^ ]+|관측기 낡음))$/\1/' \
    -e 's/ [0-9][0-9:-]*$//' -e 's/원장 [0-9][^ ]* 전/원장 N/'
}

# AND THE STRIPPING IS PINNED HERE, BECAUSE NOWHERE ELSE CAN PIN IT. Turned into
# a no-op this function fails none of the three cases that call it — it only
# makes them disagree when a second boundary falls between their two command
# substitutions, which is a red about one run in seven and a green the rest, so
# the suite reports the defect as flake rather than as a broken scrubber.
# Measured: with the body replaced by `cat` this suite is 100 green.
#
# The pair below differs in the two slots and in nothing else, so it has to
# collapse to one line — and it has to have been two lines to begin with, or it
# would prove nothing about what was removed.
#
# AND THE LINE IT COLLAPSES TO IS SPELLED OUT, rather than compared against the
# other side. Both sides are outputs of this function, so a body that emits
# NOTHING satisfies them — `"" = ""` — and an empty scrubber is what a `sed`
# typo, a deleted function and a missing `sed` all produce. Measured: with the
# body replaced by one that writes nothing, this suite stayed at its baseline
# green. Every other reading of this function in this file is stripped-against-
# stripped too, and so is the real-render case below, which a `stripped` that is
# empty also satisfies — so this is the one place the direction can be closed.
# A literal on the right cannot be produced by an absent scrubber, and it is
# still wrong for a scrubber that does nothing, so one assertion closes both.
_sc_a='⟳ run-live S1 · 원장 5초 전 00:03'
_sc_b='⟳ run-live S1 · 원장 6초 전 00:04'
_sc_want='⟳ run-live S1 · 원장 N'
if [ "$_sc_a" != "$_sc_b" ]; then
  ok "시계 슬롯 대조쌍이 벗기기 전에는 서로 다르다"
else
  bad "시계 슬롯 대조쌍" "두 줄이 이미 같다 — 이 쌍은 벗기기를 재지 못한다"
fi
check "시계 슬롯을 벗기면 앞 시점이 알려진 한 줄이 된다" \
  "$(printf '%s\n' "$_sc_a" | strip_clock)" "$_sc_want"
check "시계 슬롯을 벗기면 뒤 시점이 같은 그 한 줄이 된다" \
  "$(printf '%s\n' "$_sc_b" | strip_clock)" "$_sc_want"

# The same pair with the watcher slot after the elapsed, the shape a live stage
# renders when its run has no watcher heartbeat. The slot must survive: it is
# not a clock, and a scrubber that ate it would hide a watcher verdict.
_sc_wa='⟳ run-live S1 00:01 · 워처 없음'
_sc_wb='⟳ run-live S1 00:02 · 워처 없음'
_sc_wwant='⟳ run-live S1 · 워처 없음'
differ "워처 칸 대조쌍이 벗기기 전에는 서로 다르다" "$_sc_wa" "$_sc_wb"
check "워처 칸 앞의 경과를 벗기면 앞 시점이 알려진 한 줄이 된다" \
  "$(printf '%s\n' "$_sc_wa" | strip_clock)" "$_sc_wwant"
check "워처 칸 앞의 경과를 벗기면 뒤 시점이 같은 그 한 줄이 된다" \
  "$(printf '%s\n' "$_sc_wb" | strip_clock)" "$_sc_wwant"
check "관측기 낡음 칸 앞의 경과도 벗기고 칸은 남긴다" \
  "$(printf '%s\n' '⟳ run-live S1 00:07 · 관측기 낡음' | strip_clock)" '⟳ run-live S1 · 관측기 낡음'

# The "no run" line. Byte-identical to every degraded path's output when no
# borrow record is present, which is the property cases 10-13 exist to hold in
# place.
#
# THIS IDENTITY IS ABOUT THE DEGRADED PATHS OF `statusline.sh`, NOT ABOUT THE
# INSTALLED WRAPPER'S TWO BRANCHES. On a machine that already had a status line
# the wrapper's fallback is the user's previous command and the identity holds
# there too; on a machine that had none the fallback is `true` and emits
# nothing, which is exactly the difference the first install's verify run is
# still there to see.
#
# THE REFERENCE IS IN THE REPOSITORY, and it is executed on every run. Taken
# only from the install target it is absent on the CI runner, where the
# reference then degrades to the script's OWN no-run output and every case below
# compares the script against itself — a tautology that passes green on exactly
# the defect these cases exist to catch. Measured: the ANSI escapes stripped
# from `emit_fallback` fail six cases against a real reference and zero against
# the degraded one.
#
# A constant typed inline here is what let the escapes go missing before; a
# committed file whose only content is the command is not that, because changing
# it is a diff somebody has to justify. What guards it against drifting away
# from the machine it describes is the case laid on top of it, just below.
REF_CMD_FIXTURE="$repo_root/scripts/statusline-pre-apply-command.sh"
FALLBACK=$(bash "$REF_CMD_FIXTURE" </dev/null)
check "폴백이 적용 전 명령의 출력과 바이트 동일" "$(bash "$SL" </dev/null)" "$FALLBACK"

# The same comparison against what is ACTUALLY installed, wherever there is
# something installed to read. On top of the reference above rather than in
# place of it: this is the reading that would notice the fixture drifting, and
# it is the one that cannot run on CI.
#
# `</dev/null` IS NOT OPTIONAL. Reading the session JSON off stdin is what a
# status line command normally does — this repository's own begins with `cat` —
# so a reference command that inherits this suite's stdin waits for an EOF that
# never arrives, and the whole run hangs with no diagnostic printed.
REF_SETTINGS="${CC_SL_REF_SETTINGS:-$HOME/.claude-cc/settings.json}"
ref_cmd=$(jq -r '.statusLine.command // ""' "$REF_SETTINGS" 2>/dev/null || true)
case "$ref_cmd" in "[ -x "*) ref_cmd=${ref_cmd#*" || "} ;; esac
if [ -n "$ref_cmd" ] && [ "$ref_cmd" != "true" ]; then
  check "설치 대상의 적용 전 명령도 같은 바이트를 낸다" \
    "$(sh -c "$ref_cmd" </dev/null 2>/dev/null)" "$FALLBACK"
else
  skip "설치 대상의 적용 전 명령과 대조" "$REF_SETTINGS 에서 기준 명령을 읽을 수 없다"
fi

# THE FAST PATH IS COMPARED AGAINST THE DIRECT PATH AT EVERY RENDER BELOW. The
# observer keeps a facts block per session and the status line draws from it
# without reading a run; the two must give the same bytes. `sl`, `slp`,
# `dm_line` and `slb` each render once as the case asks, and `slcmp` then takes
# the same input four more times: the direct path, the facts block
# (`CC_SL_FACTS_OUT=1`), the block with its `next` (`CC_FACTS_NEXT=1` besides),
# and the fast path over that last block with the switch on, an `observer.pid`
# that answers (this suite's own pid) and the session index moved aside — so a
# miss on the fast path draws the no-run line and cannot be mistaken for a hit.
# The two blocks must be the same bytes but for the one `next` line. A dormant
# run is the exception: without `CC_FACTS_NEXT` its block says `dormant 1`, and
# with it the block is whole and is drawn like any other; those are counted too.
# The fast draw must also have left its `.seen` mark, which is removed again.
#
# ONE CLOCK AND ONE ETIME FOR THE FOUR. They run under `/bin/bash`, where 3.2
# has neither `EPOCHSECONDS` nor `printf '%(%s)T'`, so every reading of the
# clock is `date -u +%s`, which the stub below answers with one fixed epoch;
# `ps -o etime= -p <pid>` answers its first reading again for the same pid. A
# `/bin/bash` of 4 or later takes the clock from the shell itself, which no
# stub reaches, so there the comparison is not run and says so once. python3 is
# a stub that writes its arguments, so a miss on the fast path, whose direct
# path would start `ensure`, starts nothing.
#
# TWO SWITCHES THE OBSERVER CASES (OB7) USE, both absent everywhere else. With
# `OB_DATE_ONCE` naming a file that exists, the first fixed clock reading is five
# seconds early and removes the file. `OB_STUB=slow` makes python3 a start that
# hangs: it writes its arguments and its pid, lets go of descriptor 9 — the one
# `ob_settled` waits on — and sleeps. `OB_STUB=fail` makes it a start that fails.
SLCMP_BIN="$WORK/slcmp-bin"; SLCMP_PSC="$WORK/slcmp-ps"
SLCMP_N="$WORK/slcmp.n"; SLCMP_D="$WORK/slcmp.dormant"; SLCMP_X="$WORK/slcmp.nofacts"
SLCMP_PY="$WORK/slcmp.python3"; SLCMP_BAD="$WORK/slcmp.bad"
mkdir -p "$SLCMP_BIN"; : > "$SLCMP_BAD"; : > "$SLCMP_N"; : > "$SLCMP_D"; : > "$SLCMP_X"; : > "$SLCMP_PY"
SLCMP_REAL_DATE=$(command -v date); SLCMP_REAL_PS=$(command -v ps)
# By its path, because one case below puts a poisoned `jq` first on PATH.
SLCMP_REAL_JQ=$(command -v jq)
cat > "$SLCMP_BIN/date" <<STUB
#!/bin/sh
if [ "\$#" -eq 2 ] && [ "\$1" = "-u" ] && [ "\$2" = "+%s" ] && [ -n "\${SLCMP_NOW:-}" ]; then
  if [ -n "\${OB_DATE_ONCE:-}" ] && [ -e "\$OB_DATE_ONCE" ]; then
    rm -f "\$OB_DATE_ONCE"; echo \$((SLCMP_NOW - 5)); exit 0
  fi
  printf '%s\n' "\$SLCMP_NOW"; exit 0
fi
exec "$SLCMP_REAL_DATE" "\$@"
STUB
cat > "$SLCMP_BIN/ps" <<STUB
#!/bin/sh
if [ "\$#" -eq 4 ] && [ "\$1" = "-o" ] && [ "\$2" = "etime=" ] && [ "\$3" = "-p" ] && [ -n "\${SLCMP_PSC:-}" ]; then
  if [ -f "\$SLCMP_PSC/\$4" ]; then cat "\$SLCMP_PSC/\$4"; exit 0; fi
  "$SLCMP_REAL_PS" "\$@" > "\$SLCMP_PSC/\$4.tmp"; rc=\$?
  mv "\$SLCMP_PSC/\$4.tmp" "\$SLCMP_PSC/\$4"; cat "\$SLCMP_PSC/\$4"; exit \$rc
fi
exec "$SLCMP_REAL_PS" "\$@"
STUB
cat > "$SLCMP_BIN/python3" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >> "$SLCMP_PY"
case "\${OB_STUB:-}" in
  slow) echo "\$\$" >> "$SLCMP_PY.pids"; exec 9>&-; exec sleep 600 ;;
  fail) exit 1 ;;
esac
exit 0
STUB
chmod +x "$SLCMP_BIN/date" "$SLCMP_BIN/ps" "$SLCMP_BIN/python3"
SLCMP_ON=0
if [ "$(/bin/bash -c 'printf %s "${BASH_VERSINFO[0]}"' 2>/dev/null)" = 3 ]; then SLCMP_ON=1; fi

slcmp() {
  # slcmp <stdin JSON> [env(1) options and assignments...] — the comparison
  # above for one input, under `$XDG_STATE_HOME` as it is now. Prints nothing; a
  # difference is a FAIL naming the session, and every comparison is a line of
  # `$SLCMP_N`; a difference is also a line of `$SLCMP_BAD`.
  [ "$SLCMP_ON" = 1 ] || return 0
  local in="$1" sid od idx now a f fn nx b moved=0
  shift
  sid=$(printf '%s' "$in" | "$SLCMP_REAL_JQ" -r '.session_id // empty' 2>/dev/null)
  case "$sid" in ''|*[!A-Za-z0-9._-]*) return 0 ;; esac
  od="$XDG_STATE_HOME/cc-cmds/observer"
  idx="$XDG_STATE_HOME/cc-cmds/session/$sid"
  now=$("$SLCMP_REAL_DATE" -u +%s)
  rm -rf "$SLCMP_PSC"; mkdir -p "$SLCMP_PSC"
  a=$(printf '%s' "$in" | env "$@" PATH="$SLCMP_BIN:$PATH" SLCMP_NOW="$now" SLCMP_PSC="$SLCMP_PSC" /bin/bash "$SL" 2>/dev/null)
  f=$(printf '%s' "$in" | env "$@" PATH="$SLCMP_BIN:$PATH" SLCMP_NOW="$now" SLCMP_PSC="$SLCMP_PSC" CC_SL_FACTS_OUT=1 /bin/bash "$SL" 2>/dev/null)
  fn=$(printf '%s' "$in" | env "$@" PATH="$SLCMP_BIN:$PATH" SLCMP_NOW="$now" SLCMP_PSC="$SLCMP_PSC" CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 /bin/bash "$SL" 2>/dev/null)
  case "$fn" in
    "cc-sl-facts 1${NL_}dormant${TAB_}1")
      # No run to show: both blocks say so, and there is nothing to draw from.
      [ "$f" = "$fn" ] || slcmp_differs "$sid" "런이 없는 블록이 다르다 — $f"
      return 0 ;;
    "cc-sl-facts 1${NL_}"*) ;;
    *) printf '%s\n' "$sid" >> "$SLCMP_X"; return 0 ;;
  esac
  nx=${fn#*"${NL_}next${TAB_}"}; nx=${nx%%"$NL_"*}
  case "$nx" in ''|*[!0-9]*) slcmp_differs "$sid" "next 줄이 없거나 숫자가 아니다" ;; esac
  case "$f" in
    "cc-sl-facts 1${NL_}dormant${TAB_}1") printf '%s\n' "$sid" >> "$SLCMP_D" ;;
    *) [ "${fn/"${NL_}next${TAB_}$nx"/}" = "$f" ] || slcmp_differs "$sid" "next 줄 말고도 블록이 다르다" ;;
  esac
  mkdir -p "$od/sl"
  printf '%s\n' "$fn" > "$od/sl/$sid.facts"
  printf '%d\n' "$$" > "$od/observer.pid"
  if [ -e "$idx" ]; then mv "$idx" "$idx.slcmp"; moved=1; fi
  b=$(printf '%s' "$in" | env -u CI -u CC_CMDS_OBSERVER "$@" PATH="$SLCMP_BIN:$PATH" SLCMP_NOW="$now" SLCMP_PSC="$SLCMP_PSC" /bin/bash "$SL" 2>/dev/null)
  [ "$moved" = 1 ] && mv "$idx.slcmp" "$idx"
  [ "$(cat "$od/sl/$sid.seen" 2>/dev/null)" = 1 ] || slcmp_differs "$sid" "빠른 경로가 .seen 을 남기지 않았다"
  rm -f "$od/sl/$sid.facts" "$od/sl/$sid.seen" "$od/observer.pid"
  printf '%s\n' "$sid" >> "$SLCMP_N"
  [ "$a" = "$b" ] || slcmp_differs "$sid" "($*) — 직접 $a, 빠른 $b"
}
slcmp_differs() {
  # slcmp_differs <sid> <what> — the render may run inside a command
  # substitution, so a difference is kept in a file and counted at the end
  # rather than through `bad`.
  printf '%s\n' "$1" >> "$SLCMP_BAD"
  printf 'FAIL: R2 직접·빠른 경로가 다르다 — %s — %s\n' "$1" "$2" >&2
}
NL_=$'\n'; TAB_=$'\t'

slrows() {
  # slrows <label> <stdin JSON> [env(1) options and assignments...] — the file
  # `CC_SL_PANE_ROWS_OUT` names holds, byte for byte, what the pane's own call
  # of this script prints for that session, and asking for the file changes
  # nothing in the block. Leaves the file at `$WORK/slrows.out`.
  local label="$1" in="$2" sid now f g
  shift 2
  sid=$(printf '%s' "$in" | jq -r '.session_id')
  now=$("$SLCMP_REAL_DATE" -u +%s); rm -rf "$SLCMP_PSC"; mkdir -p "$SLCMP_PSC"
  rm -f "$WORK/slrows.out"
  f=$(printf '%s' "$in" | env "$@" PATH="$SLCMP_BIN:$PATH" SLCMP_NOW="$now" SLCMP_PSC="$SLCMP_PSC" CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 bash "$SL" 2>/dev/null)
  g=$(printf '%s' "$in" | env "$@" PATH="$SLCMP_BIN:$PATH" SLCMP_NOW="$now" SLCMP_PSC="$SLCMP_PSC" CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 CC_SL_PANE_ROWS_OUT="$WORK/slrows.out" bash "$SL" 2>/dev/null)
  check "$label — 세 줄 파일을 함께 내도 사실 블록이 같다" "$g" "$f"
  printf '{"session_id":"%s"}' "$sid" | env "$@" PATH="$SLCMP_BIN:$PATH" SLCMP_NOW="$now" SLCMP_PSC="$SLCMP_PSC" CC_SL_PANE_FIELDS=1 CC_PANE_FACTS_OUT=1 bash "$SL" > "$WORK/slrows.want" 2>/dev/null
  if cmp -s "$WORK/slrows.want" "$WORK/slrows.out"; then ok "$label — 세 줄 파일이 패널이 부른 출력과 바이트까지 같다"
  else bad "$label — 세 줄 파일이 패널이 부른 출력과 바이트까지 같다" "'$(cat "$WORK/slrows.out" 2>/dev/null)' 과 '$(cat "$WORK/slrows.want")'"; fi
}

sl() {
  local rc
  fx_statusline_stdin "$1" | bash "$SL"; rc=$?
  slcmp "$(fx_statusline_stdin "$1")"
  return "$rc"
}

# AN AGE A CASE EXPECTS TO BE YOUNG IS STAMPED AGAIN JUST BEFORE THE RENDER. A
# session built in one block and drawn hundreds of lines later carries the ages
# of the moment it was built, and a loaded host can spend the minutes between
# that moment and the render: a heartbeat stamped "now" reads as stale past 120
# seconds, a ledger that grew 5 seconds ago reads as stalled past 180, and the
# stand-in stage holds for 120 seconds and then shows `스테이지 0`. So a case that
# expects a fresh watcher, a running arm or a live stage stamps those three
# again at the render, with the `fx_*` helpers that built them. Every age the
# cases use sits at least 60 seconds from the threshold on the side where
# ageing cannot carry it across.
#
# sl_restamp <run-id> <heartbeat-age> <growth-age> [<segment>] — rewrite the
# run's heartbeat with those two ages and, with a segment, start its live stage
# again.
sl_restamp() {
  local keep=$FX_RUN_DIR
  FX_RUN_DIR="$XDG_STATE_HOME/cc-cmds/run/$1"
  fx_heartbeat "$2" "$3"
  [ -z "${4:-}" ] || fx_stage_live "$4"
  FX_RUN_DIR=$keep
}

# ONE ELAPSED FOR BOTH RENDERS OF A PAIR. `strip_clock` takes the elapsed slot
# out of both sides, and this takes the elapsed itself out of the reading: under
# `pinned`, `ps -o etime= -p <pid>` stores its first answer and exit status for
# that pid in `$PIN_PSC` and gives them again on every later reading, and every
# other `ps` call goes to the real one. `pin_pair` empties the store, so each
# compared pair starts from its own first reading. Only `ps` is in the
# directory; the clock and python3 stay real, unlike the stubs `slcmp` uses.
PIN_BIN="$WORK/pin-bin"; PIN_PSC="$WORK/pin-ps"
mkdir -p "$PIN_BIN" "$PIN_PSC"
cat > "$PIN_BIN/ps" <<STUB
#!/bin/sh
if [ "\$#" -eq 4 ] && [ "\$1" = "-o" ] && [ "\$2" = "etime=" ] && [ "\$3" = "-p" ]; then
  if [ -f "$PIN_PSC/\$4" ]; then cat "$PIN_PSC/\$4"; exit "\$(cat "$PIN_PSC/\$4.rc")"; fi
  "$SLCMP_REAL_PS" "\$@" > "$PIN_PSC/\$4.tmp"; rc=\$?
  printf '%s\n' "\$rc" > "$PIN_PSC/\$4.rc"
  mv "$PIN_PSC/\$4.tmp" "$PIN_PSC/\$4"; cat "$PIN_PSC/\$4"; exit \$rc
fi
exec "$SLCMP_REAL_PS" "\$@"
STUB
chmod +x "$PIN_BIN/ps"
pin_pair() { rm -rf "$PIN_PSC"; mkdir -p "$PIN_PSC"; }
pinned()   { ( PATH="$PIN_BIN:$PATH"; export PATH; "$@" ); }

# ---------------------------------------------------------------------------
# 1-2. No run for this session
# ---------------------------------------------------------------------------
check "1 이 세션의 런 없음 — 적용 전과 같은 한 줄" "$(sl sess-none)" "$FALLBACK"

fx_session_index sess-ghost "런이-없는-id"
check "2 색인은 있으나 런 디렉터리가 없음 — 훑지 않고 폴백" "$(sl sess-ghost)" "$FALLBACK"

# ---------------------------------------------------------------------------
# 3-5. The three stage states the liveness predicate separates
# ---------------------------------------------------------------------------
fx_mkrun run-live; fx_ledger_path; fx_session_index sess-live run-live
fx_segment S1 실행중
fx_stage_live S1
fx_heartbeat 0 5
out=$(sl sess-live)
has "3 살아 있는 pid + 지문 일치 — 도는 중 형태" "$out" "⟳"
has "3 살아 있는 pid + 지문 일치 — 세그먼트 id 를 싣는다" "$out" "S1"

fx_mkrun run-dead; fx_ledger_path; fx_session_index sess-dead run-dead
fx_segment S1 실행중
fx_stage_dead S1
fx_heartbeat 0 5
out=$(sl sess-dead)
has "4 pid 파일은 있으나 프로세스가 죽음 — 살아 있는 스테이지로 세지 않는다" "$out" "스테이지 0"
hasnt "4 죽은 스테이지를 세그먼트 슬롯에 싣지 않는다" "$out" "run-dead S1"

fx_mkrun run-reused; fx_ledger_path; fx_session_index sess-reused run-reused
fx_segment S1 실행중
fx_stage_reused S1
fx_heartbeat 0 5
out=$(sl sess-reused)
has "5 pid 재사용(지문 불일치) — 살아 있는 스테이지로 세지 않는다" "$out" "스테이지 0"

# ---------------------------------------------------------------------------
# 6. Approvals
# ---------------------------------------------------------------------------
fx_mkrun run-appr; fx_ledger_path; fx_session_index sess-appr run-appr
fx_segment S1 실행중
fx_approval A1 대기
fx_approval A2 대기
fx_heartbeat 0 5
has "6 대기 승인 2건" "$(sl sess-appr)" "⏸"
has "6 대기 승인 건수를 싣는다" "$(sl sess-appr)" "승인 대기 2건"

# ---------------------------------------------------------------------------
# 7. The staleness mark
# ---------------------------------------------------------------------------
fx_mkrun run-7a; fx_ledger_path; fx_session_index sess-7a run-7a
fx_segment S1 실행중
fx_heartbeat 0 200
out_7a=$(sl sess-7a)
has "7a 원장 미성장 200초 — 정지 경고" "$out_7a" "⚠"

# The kind of work that keeps the run going stands right before the ledger's age.
fx_mkrun run-7b; fx_ledger_path; fx_session_index sess-7b run-7b
fx_segment S1 실행중
fx_shift_live
fx_heartbeat 0 100
out=$(sl sess-7b)
hasnt "7b 원장 미성장 100초·살아 있는 교대 — 정지 경고 아님" "$out" "⚠"
has "7b 원장 나이 앞에 무엇이 살아 있는지 싣는다" "$out" " · 직접작업 · 원장 "

# The confirmed wording draws no line between a park and a stall, so the
# implementation does not invent one.
fx_mkrun run-7c; fx_ledger_path; fx_session_index sess-7c run-7c
fx_segment S2 실행중
fx_segment S1 park
fx_heartbeat 0 200
out_7c=$(sl sess-7c)
check "7c 마지막 행이 park 여도 7a 와 같은 표시" \
  "$(printf '%s' "$out_7c" | sed 's/run-7c/RID/')" \
  "$(printf '%s' "$out_7a" | sed 's/run-7a/RID/')"

# Nothing alive is a stall however recently the ledger grew.
fx_mkrun run-7e; fx_ledger_path; fx_session_index sess-7e run-7e
fx_segment S1 실행중
fx_heartbeat 0 5
out=$(sl sess-7e)
has "7e 살아 있는 것이 없으면 원장이 막 자랐어도 정지 경고" "$out" "⚠ run-7e"
hasnt "7e 정지 경고 줄에는 살아 있는 것의 이름이 없다" "$out" "죽음"

# `n_seg ≥ 1` is written into the predicate but until now nothing proved it: on
# an empty set "every segment is terminal" is vacuously true.
fx_mkrun run-7d; fx_ledger_path; fx_session_index sess-7d run-7d
fx_heartbeat 0 200
hasnt "7d 세그먼트 행이 0개인 갓 킥오프된 런 — 종료로 접히지 않는다" "$(sl sess-7d)" "✓"

# ---------------------------------------------------------------------------
# 8. Terminal
# ---------------------------------------------------------------------------
fx_mkrun run-8a; fx_ledger_path; fx_session_index sess-8a run-8a
fx_segment S1 실행중
fx_done
fx_heartbeat 0 900
has "8a done 존재 — 종료" "$(sl sess-8a)" "✓"
hasnt "8a done 이 있으면 원장이 멎어도 정지 경고가 아니다" "$(sl sess-8a)" "⚠"

fx_mkrun run-8b; fx_ledger_path; fx_session_index sess-8b run-8b
fx_segment S1 머지됨
fx_heartbeat 0 900
has "8b done 없이 유도 종단 술어만으로 종료" "$(sl sess-8b)" "✓"

fx_mkrun run-8c; fx_ledger_path; fx_session_index sess-8c run-8c
fx_segment S1 실행중
fx_heartbeat 0 900
out=$(sl sess-8c)
hasnt "8c 유도 술어 불성립 — 종료 아님" "$out" "✓"
has "8c 유도 술어 불성립인데 원장만 오래됨 — 정지 경고" "$out" "⚠"

# A run a person has to touch does not quietly become "finished".
fx_mkrun run-8d; fx_ledger_path; fx_session_index sess-8d run-8d
fx_segment S1 머지됨
fx_blocked "라이브니스 침묵" 불명
fx_heartbeat 0 900
hasnt "8d 미해소 런 스코프 blocked 가 있으면 종료가 아니다" "$(sl sess-8d)" "✓"

fx_mkrun run-8e; fx_ledger_path; fx_session_index sess-8e run-8e
fx_segment S1 머지됨
fx_blocked "라이브니스 침묵" 불명
fx_blocked "라이브니스 침묵" 해소
fx_heartbeat 0 900
has "8e 사람이 해소한 뒤에는 게이트와 같이 종료로 판정한다" "$(sl sess-8e)" "✓"

# The watcher exits when the run ends, so a finished run's heartbeat goes stale
# by design. Reporting that as a missing watcher reads a clean finish as a fault.
fx_mkrun run-8f; fx_ledger_path; fx_session_index sess-8f run-8f
fx_segment S1 머지됨
fx_done
fx_heartbeat 300 900
fx_watch_pid dead
out=$(sl sess-8f)
has "8f 종료한 런 — 하트비트가 노후해도 종료로 보인다" "$out" "✓"
hasnt "8f 종료한 런에는 워처 접미사가 붙지 않는다" "$out" "워처"

fx_mkrun run-8g; fx_ledger_path; fx_session_index sess-8g run-8g
fx_segment S1 머지됨
fx_done
out=$(sl sess-8g)
has "8g 하트비트도 pid 도 없는 종료 런 — 종료로 보인다" "$out" "✓"
hasnt "8g 종료한 런에는 미기동 접미사도 붙지 않는다" "$out" "워처"

# ---------------------------------------------------------------------------
# 8h-8m. Settlement — a run carrying `ends-on-done` ends on `done` only
# ---------------------------------------------------------------------------
# The marker is what the gate writes when the seat launches a shift. Such a run
# settles its exit clauses after the last segment, so "every segment merged"
# opens a settlement window instead of ending it, and `done` with a shift still
# alive is the done-tail. Both read as `⟳ <rid> 정산 중`.
#
# A LIVE SHIFT IS ITS OWN HANDLE, not a stage pid: `shift.live` (`fx_shift_live`)
# carries the pid and its start fingerprint, and the name is outside the `*.pid`
# glob.
fx_mkrun run-8h; fx_ledger_path; fx_session_index sess-8h run-8h
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
fx_segment S1 머지됨
fx_shift_live
fx_heartbeat 0 5
out=$(sl sess-8h)
has "8h 표지·머지된 세그먼트·done 없음·살아 있는 교대 — 정산 중과 그 근거의 판별" "$out" "⟳ run-8h 정산 중 · 직접작업"
hasnt "8h 정산 창은 종료가 아니다" "$out" "✓"

fx_mkrun run-8i; fx_ledger_path; fx_session_index sess-8i run-8i
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
fx_segment S1 머지됨
fx_done
fx_shift_live
fx_heartbeat 0 900
out=$(sl sess-8i)
has "8i 표지·done·살아 있는 교대 — 정산 중(나이 사다리 없음)" "$out" "⟳ run-8i 정산 중"
hasnt "8i done 꼬리에는 워처 접미사가 없다(갓 쓴 하트비트)" "$out" "워처"

# THE WATCHER SLOT FOLLOWS THE HEARTBEAT ON THIS ARM, as it does on 진행중: a
# live watcher keeps beating through the done-tail, and a dead one shows.
fx_mkrun run-8j; fx_ledger_path; fx_session_index sess-8j run-8j
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
fx_segment S1 머지됨
fx_done
fx_shift_live
fx_heartbeat 300 900
fx_watch_pid dead
out=$(sl sess-8j)
has "8j done 꼬리·낡은 하트비트 — 정산 중" "$out" "⟳ run-8j 정산 중"
has "8j done 꼬리·낡은 하트비트 — 워처 없음" "$out" "· 워처 없음"

fx_mkrun run-8k; fx_ledger_path; fx_session_index sess-8k run-8k
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
fx_segment S1 머지됨
fx_done
fx_heartbeat 0 900
has "8k 표지·done·교대 없음 — 종료" "$(sl sess-8k)" "✓ run-8k 종료"

fx_mkrun run-8l; fx_ledger_path; fx_session_index sess-8l run-8l
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
fx_segment S1 머지됨
fx_heartbeat 0 200
has "8l 표지·정산 창·원장 200초 — 정지 경고" "$(sl sess-8l)" "⚠ run-8l"

fx_mkrun run-8m; fx_ledger_path; fx_session_index sess-8m run-8m
printf '1\n' > "$FX_RUN_DIR/ends-on-done"
fx_segment S1 머지됨
fx_heartbeat 0 4000
has "8m 표지·정산 창·원장 4000초 — 방치" "$(sl sess-8m)" "⊘ run-8m 방치"

# ---------------------------------------------------------------------------
# 9. Watcher freshness — twice the pinned `--interval`
# ---------------------------------------------------------------------------
fx_mkrun run-9; fx_ledger_path; fx_session_index sess-9 run-9
fx_segment S1 실행중
fx_shift_live
fx_heartbeat 300 5
fx_watch_pid dead
has "9 하트비트 노후 — 워처 없음" "$(sl sess-9)" "· 워처 없음"

fx_mkrun run-9b; fx_ledger_path; fx_session_index sess-9b run-9b
fx_segment S1 실행중
fx_shift_live
fx_heartbeat 30 5
hasnt "9b 임계 미만의 하트비트에는 접미사가 붙지 않는다" "$(sl sess-9b)" "워처"

# `watch.pid` is the handle that keeps these two apart; without it both are
# silence, and silence from a watcher that never started means something else.
fx_mkrun run-9c; fx_ledger_path; fx_session_index sess-9c run-9c
fx_segment S1 실행중
fx_shift_live
has "9c 하트비트도 pid 도 없음 — 미기동" "$(sl sess-9c)" "· 워처 미기동"

# ---------------------------------------------------------------------------
# 10-13. The degraded paths — all four land on the same bytes
# ---------------------------------------------------------------------------
out=$(printf '%s' '{"cwd":"/tmp","session_i' | bash "$SL"); rc=$?
check "10 깨진 stdin JSON — exit 0" "$rc" "0"
check "10 깨진 stdin JSON — 폴백과 바이트 동일" "$out" "$FALLBACK"

# Truncated AFTER the field is a different case from truncated before it, and
# worth pinning separately: the id is still recoverable, so the line resolves
# the run rather than degrading. Both must exit 0 — that is what the scenario
# is about — but only the unrecoverable one owes a fallback.
sl_restamp run-live 0 5 S1
out=$(printf '%s' '{"session_id": "sess-live", broken' | bash "$SL"); rc=$?
check "10b session_id 뒤에서 끊긴 JSON — exit 0" "$rc" "0"
has "10b session_id 가 살아 있으면 런을 해소한다" "$out" "⟳"

# `jq` is not merely absent here — it is present and poisonous. If the script
# reached for it the output would be wrong rather than missing, which is a
# stronger statement than an empty PATH can make.
mkdir -p "$WORK/poison"
cat > "$WORK/poison/jq" <<'STUB'
#!/usr/bin/env bash
printf 'JQ-WAS-CALLED\n'; exit 1
STUB
chmod +x "$WORK/poison/jq"
sl_restamp run-live 0 5 S1
out=$(PATH="$WORK/poison:$PATH" sl sess-live)
has "11 jq 부재 — 크래시 없이 유효한 출력" "$out" "⟳"
hasnt "11 상태줄은 jq 를 부르지 않는다" "$out" "JQ-WAS-CALLED"

if [ "$(id -u)" = "0" ]; then
  skip "12 런 디렉터리 읽기 실패" "root 로는 권한 비트가 강제되지 않는다"
else
  fx_mkrun run-12; fx_ledger_path; fx_session_index sess-12 run-12
  fx_segment S1 실행중
  chmod 000 "$FX_RUN_DIR"
  out=$(sl sess-12); rc=$?
  chmod u+rwx "$FX_RUN_DIR"
  check "12 런 디렉터리 읽기 실패 — exit 0" "$rc" "0"
  check "12 런 디렉터리 읽기 실패 — 폴백" "$out" "$FALLBACK"
fi

# The hole the installed `[ -x statusline.sh ]` guard cannot see.
mkdir -p "$WORK/partial"
cp "$SL" "$WORK/partial/statusline.sh"
out=$(fx_statusline_stdin sess-live | bash "$WORK/partial/statusline.sh"); rc=$?
check "13 liveness.sh 부재, statusline.sh 존재 — exit 0" "$rc" "0"
check "13 liveness.sh 부재 — 한 줄 폴백" "$out" "$FALLBACK"

# ---------------------------------------------------------------------------
# 14-17. The index is a list
# ---------------------------------------------------------------------------
fx_mkrun run-14; fx_ledger_path
fx_segment S1 실행중
fx_heartbeat 0 5
fx_session_index sess-14-a run-14
fx_session_index sess-14-b run-14
sl_restamp run-14 0 5; pin_pair
check "14 --resume 으로 갈린 세션 id 둘이 같은 런으로 해소된다" \
  "$(pinned sl sess-14-a | strip_clock)" "$(pinned sl sess-14-b | strip_clock)"

fx_mkrun run-15-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_mkrun run-15-live; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 5
fx_session_index sess-15 run-15-term run-15-live
out=$(sl sess-15)
has "15 같은 세션의 런 둘 중 비종단을 표시한다" "$out" "run-15-live"
hasnt "15 종단한 쪽을 표시하지 않는다" "$out" "run-15-term"

fx_mkrun run-16-old; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 3600
fx_mkrun run-16-new; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-16 run-16-old run-16-new
out=$(sl sess-16)
has "16 둘 다 종단이면 더 최근에 종단한 쪽" "$out" "run-16-new"
hasnt "16 더 오래된 종단을 표시하지 않는다" "$out" "run-16-old"

# The decoy is recent, non-terminal and belongs to somebody else.
fx_mkrun run-17-decoy; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 5
out=$(sl sess-17-empty)
check "17 미끼가 있어도 런 없는 세션은 폴백 형태" "$out" "$FALLBACK"
hasnt "17 미끼를 절대 언급하지 않는다" "$out" "run-17-decoy"

# ---------------------------------------------------------------------------
# E1-E2. Terminal renders, and stays
# ---------------------------------------------------------------------------
fx_mkrun run-e1; fx_ledger_path; fx_session_index sess-e1 run-e1
fx_segment S1 머지됨
fx_heartbeat 0 5
before=$(sl sess-e1)
has "E1 종단한 런 하나 — 종료가 렌더된다" "$before" "✓"
fx_age_file "$FX_LEDGER" 7200
fx_heartbeat 0 7200
check "E1 픽스처 시계를 진행시켜도 바뀌지 않는다" "$(sl sess-e1)" "$before"

fx_mkrun run-e2-old; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-e2-new; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-e2 run-e2-old run-e2-new
out=$(sl sess-e2)
has "E2 둘 다 종단 — 더 최근 쪽의 종료가 남는다" "$out" "✓ run-e2-new 종료"

# ---------------------------------------------------------------------------
# A1-A11. The six-rank grade, and the render for the bottom rank
# ---------------------------------------------------------------------------
#
# THE AXIS THESE CASES PIN IS EVIDENCE, NOT ABSENCE. Selection used to rank on
# "shows no sign of having finished", so a run that never opened a segment —
# which can satisfy neither the derived terminal test nor the `done` shortcut —
# was permanently non-terminal and permanently first. Every case below fixes one
# rank boundary or one tie-break inside a rank; recency is only ever allowed to
# decide between two runs of the SAME rank.

# A1. The repro's own shape: no segment row, no live stage, no approval, no
# `done`, and a ledger that stopped moving. It loses to a finished run. This
# takes a different arm from case 15 — `n_seg = 0` there, `nonterm > 0` here —
# so without it the zero-segment arm is the one the suite never walks.
fx_mkrun run-a1-orphan; fx_ledger_path
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a1-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a1 run-a1-orphan run-a1-term
out=$(sl sess-a1)
has "A1 세그먼트 0개에 원장이 멎은 런은 종단 런에게 진다" "$out" "run-a1-term"
hasnt "A1 그 런을 표시하지 않는다" "$out" "run-a1-orphan"

# A2. Three ranks in one session, indexed against the grade order, so a loop
# that picked on position rather than on rank would pick a different one.
fx_mkrun run-a2-live; fx_ledger_path; fx_stage_live S1; fx_heartbeat 0 5
fx_mkrun run-a2-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_mkrun run-a2-pend; fx_ledger_path; fx_approval A1 대기; fx_heartbeat 0 5
fx_session_index sess-a2 run-a2-live run-a2-term run-a2-pend
out=$(sl sess-a2)
has "A2 라이브 · 승인대기 · 종단 중 라이브가 선택된다" "$out" "run-a2-live"
hasnt "A2 종단을 표시하지 않는다" "$out" "run-a2-term"
hasnt "A2 승인대기를 표시하지 않는다" "$out" "run-a2-pend"

# A3. Rank beats recency. Case 15's non-terminal run has no live pid, so nothing
# until now asserted that a genuinely running stage outranks a MORE RECENT
# finish.
fx_mkrun run-a3-live; fx_ledger_path; fx_stage_live S1; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a3-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a3 run-a3-live run-a3-term
out=$(sl sess-a3)
has "A3 라이브 스테이지가 더 최근의 종단 런을 이긴다" "$out" "run-a3-live"
hasnt "A3 더 최근이어도 종단을 표시하지 않는다" "$out" "run-a3-term"

# A4. Recency still decides INSIDE a rank. Case 16 already covers the terminal
# rank, so it is cited rather than re-derived; these are the two ranks it does
# not reach.
fx_mkrun run-a4-pend-old; fx_ledger_path; fx_approval A1 대기; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a4-pend-new; fx_ledger_path; fx_approval A1 대기; fx_heartbeat 0 5
fx_session_index sess-a4p run-a4-pend-old run-a4-pend-new
out=$(sl sess-a4p)
has "A4 승인대기 둘 중 더 최근" "$out" "run-a4-pend-new"
hasnt "A4 승인대기 둘 중 더 오래된 쪽은 아니다" "$out" "run-a4-pend-old"

fx_mkrun run-a4-live-old; fx_ledger_path; fx_stage_live S1; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a4-live-new; fx_ledger_path; fx_stage_live S1; fx_heartbeat 0 5
fx_session_index sess-a4l run-a4-live-old run-a4-live-new
out=$(sl sess-a4l)
has "A4 살아있음 둘 중 더 최근" "$out" "run-a4-live-new"
hasnt "A4 살아있음 둘 중 더 오래된 쪽은 아니다" "$out" "run-a4-live-old"

# A5. The refuted claim, guarded. A watcher beating every few seconds over a
# ledger that has not moved in over an hour was observed on this host with zero
# live stages and no `done` — so heartbeat freshness is not an input to the
# grade, and this run must lose to a finished one.
fx_mkrun run-a5-guard; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 4000
fx_mkrun run-a5-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a5 run-a5-guard run-a5-term
out=$(sl sess-a5)
has "A5 신선한 하트비트 + 노후한 원장 성장 — 종단 런이 이긴다" "$out" "run-a5-term"
hasnt "A5 하트비트 신선도는 등급의 입력이 아니다" "$out" "run-a5-guard"

# A6. A3's other direction. An off-by-one in the rank numbers shows up in one of
# the two and not both.
fx_mkrun run-a6-pend; fx_ledger_path; fx_approval A1 대기; fx_heartbeat 0 5
fx_mkrun run-a6-live; fx_ledger_path; fx_stage_live S1; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 7200
fx_session_index sess-a6 run-a6-pend run-a6-live
out=$(sl sess-a6)
has "A6 살아있음이 더 최근의 승인대기를 이긴다" "$out" "run-a6-live"
hasnt "A6 더 최근이어도 승인대기를 표시하지 않는다" "$out" "run-a6-pend"

# A7. Case 8a's sibling — the placement invariant's regression test. The 버려짐
# arms sit below the terminal block, so a finished run never becomes abandoned;
# put the other way round, the watcher's `= "종단"` compare would stop
# announcing finished runs.
fx_mkrun run-a7-aband; fx_ledger_path; fx_segment S1 실행중
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a7-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a7 run-a7-aband run-a7-term
out=$(sl sess-a7)
has "A7 종단이 버려짐보다 앞선다" "$out" "run-a7-term"
hasnt "A7 버려진 런을 표시하지 않는다" "$out" "run-a7-aband"

# And the render for that bottom rank, on a session where there is nothing to
# outrank — which is the half the ordering cannot reach at all. Measured on this
# host: 20 single-run sessions hold exactly one abandoned run.
fx_session_index sess-a7-solo run-a7-aband
out=$(sl sess-a7-solo)
has "A7 버려진 런 하나뿐인 세션 — 움직이지 않는 글리프" "$out" "⊘"
has "A7 버려진 런 — 방치로 읽힌다" "$out" "방치"
hasnt "A7 버려진 팔은 도는 글리프를 쓰지 않는다" "$out" "⟳"
hasnt "A7 버려진 팔에서는 워처 슬롯이 억제된다" "$out" "워처"
# NOT `emit_fallback`. Routing this arm there is byte-legal — those are the
# "this session has no run" bytes — so every other assertion in this suite would
# stay green while the line said the opposite of what it means.
if [ "$out" = "$FALLBACK" ]; then
  bad "A7 버려진 팔이 폴백으로 새지 않는다" "런 없음 줄과 바이트 동일"
else
  ok "A7 버려진 팔이 폴백으로 새지 않는다"
fi

fx_mkrun run-a7-blocked; fx_ledger_path; fx_segment S1 실행중
fx_blocked "픽스처 차단" 불명
fx_age_file "$FX_LEDGER" 7200
fx_session_index sess-a7-blocked run-a7-blocked
out=$(sl sess-a7-blocked)
has "A7 미해소 run 스코프 blocked 가 있는 버려진 런 — 같은 글리프" "$out" "⊘"
has "A7 그 런은 방치가 아니라 차단으로 읽힌다" "$out" "차단"
hasnt "A7 차단 줄에 방치가 함께 실리지 않는다" "$out" "방치"

# And the arm one step further down: a run with NO CLOCK AT ALL. Every 버려짐
# run above reaches that token the other way — A1, A5 and A7 all carry a
# `ledger-path` and an old-but-present ledger, so they enter through
# `idle ≥ abandon`. The arm that returns 버려짐 because NEITHER the heartbeat
# field NOR a ledger file exists is the one the design calls the strongest idle
# signal and the one whose own comment reads `EMPTY IS STILL A VERDICT`, and
# until now no assertion walked it: regress it or reorder it and every A7
# assertion above still passes. Measured on this host, 55 runs have no
# `ledger-path` at all, so this is not a corner.
#
# The last assertion is the observation that tells this arm apart from A7's.
# With no clock `age_slot` stays empty, so the line has no `· 원장 …` slot —
# a distinct render shape that nothing in this suite had ever seen.
fx_mkrun run-a7-noclock
fx_session_index sess-a7-noclock run-a7-noclock
out=$(sl sess-a7-noclock)
has   "A7 판정할 시계가 없는 런 — 같은 글리프" "$out" "⊘"
has   "A7 판정할 시계가 없는 런 — 방치로 읽힌다" "$out" "방치"
hasnt "A7 시계가 없으면 나이 슬롯이 통째로 빠진다" "$out" "원장"
# Worth more here than on A7's line, not less: with no age slot either, this
# line is one step CLOSER to the fallback bytes.
if [ "$out" = "$FALLBACK" ]; then
  bad "A7 시계 없는 팔이 폴백으로 새지 않는다" "런 없음 줄과 바이트 동일"
else
  ok "A7 시계 없는 팔이 폴백으로 새지 않는다"
fi

# A8. The fifth rank's whole reason for existing. Between two stages there is no
# live pid for an instant, and a literal four-rank grade drops that run to the
# bottom — handing the screen to a run that finished yesterday. The signal here
# is WHAT IS STILL ALIVE — here the shift — not the watcher's pulse, which is why
# A5 above does not cover this: nothing in A5's run is alive.
fx_mkrun run-a8-fresh; fx_ledger_path; fx_segment S1 실행중; fx_shift_live; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a8-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a8 run-a8-fresh run-a8-term
out=$(sl sess-a8)
has "A8 신선 단이 더 최근의 종단 단을 이긴다" "$out" "run-a8-fresh"
hasnt "A8 더 최근이어도 종단을 표시하지 않는다" "$out" "run-a8-term"

# A9. And recency decides inside that new rank too.
fx_mkrun run-a9-old; fx_ledger_path; fx_segment S1 실행중; fx_shift_live; fx_heartbeat 0 5
fx_age_file "$FX_LEDGER" 1800
fx_mkrun run-a9-new; fx_ledger_path; fx_segment S1 실행중; fx_shift_live; fx_heartbeat 0 5
fx_session_index sess-a9 run-a9-old run-a9-new
out=$(sl sess-a9)
has "A9 신선 둘 중 더 최근" "$out" "run-a9-new"
hasnt "A9 신선 둘 중 더 오래된 쪽은 아니다" "$out" "run-a9-old"

# A10. The boundary itself. Idle exactly at the mark falls on the stall side,
# and the assertion survives a second boundary crossing between the fixture and
# the render because elapsing time only pushes idle further past the mark.
#
# THAT IS A SAFETY PROPERTY AND NOT A DISCRIMINATION ONE, and the difference is
# the known limit of this case. The fixture writes growth at `T − 180` and the
# predicate reads its own `now = T + δ`, so idle is `180 + δ` where δ counts the
# second boundaries crossed in between — and the moment idle is 181 this case
# tests "past the mark" rather than "at" it, which is exactly what it was
# written to pin. Measured over 200 dense repetitions: δ=1 about 10% of the time
# on the solo render and about 25% on the second one below, and two reviewers
# detected an inverted comparison in 15 of 16 runs. The decay is green-only, so
# it cannot make this suite flake — it quietly costs sensitivity instead, and
# more of it the slower the runner. Pinning the boundary by CONSTRUCTION means
# calling the predicate directly with a measured elapsed passed as the threshold
# argument, which needs this suite to `source` liveness.sh rather than copy it;
# the design put predicate-level tests in another slice, so that is a follow-up.
# Adding a 179 twin instead is the obvious move and is WRONG: at δ=1 its idle
# becomes 180, it goes red, and a quiet loss of sensitivity turns into a real
# flake.
fx_mkrun run-a10; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 180
fx_session_index sess-a10-solo run-a10
has "A10 원장 유휴가 정확히 stall — 정지 경고 쪽" "$(sl sess-a10-solo)" "⚠"

# AND THE SECOND BLOCK READS THE BOUNDARY'S OTHER SIDE. It used to assert that
# the run at the mark lost to a finished one; 정지경고 now outranks 종단, so it
# asserts the win instead. The discrimination is the glyph and the ABSENCE of the
# loser's id — `has … "run-a10"` would be satisfied by `run-a10-term`, which
# contains it, so the losing run would pass this case by winning it.
fx_mkrun run-a10-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a10 run-a10 run-a10-term
out=$(sl sess-a10)
has "A10 경계의 정지경고 런이 종단 런을 이긴다" "$out" "⚠"
hasnt "A10 더 최근이어도 종단을 표시하지 않는다" "$out" "run-a10-term"

# A11. Issue 825's own shape, and the rank boundary A8 cannot reach. Between two
# stages the ledger goes quiet, and a gap longer than `CC_SL_STALL` is ordinary
# rather than a sign the run died — A8 measures INSIDE the mark (진행중), so the
# band this measures, past `CC_SL_STALL` and short of `CC_SL_ABANDON`, was the
# one no case walked. While 정지경고 ranked below 종단 a run in that band handed
# the line to a run that finished yesterday.
fx_mkrun run-a11-stall; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 900
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a11-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a11 run-a11-stall run-a11-term
out=$(sl sess-a11)
has   "A11 스테이지 사이에서 멎은 정지경고 런이 더 최근의 종단 런을 이긴다" "$out" "run-a11-stall"
hasnt "A11 더 최근이어도 종단을 표시하지 않는다" "$out" "run-a11-term"
has   "A11 그 런은 정지 경고 글리프로 렌더된다" "$out" "⚠"

# A12. Issue 723's shape. A run whose watcher died with an approval open held
# rank 2 however long its ledger had been quiet, so it hid every later run in
# the session. With no fresh heartbeat the approval stops counting toward the
# rank and the run goes on the idle ladder like any other quiet run.
fx_mkrun run-a12-dead; fx_ledger_path; fx_segment S1 실행중; fx_approval A1 대기
fx_heartbeat 4000 7200; fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a12-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a12 run-a12-dead run-a12-term
out=$(sl sess-a12)
has   "A12 워처 없이 멎은 승인대기 런은 종단 런에게 진다" "$out" "run-a12-term"
hasnt "A12 그 승인대기 런을 표시하지 않는다" "$out" "run-a12-dead"

# Inside the stall band it ranks as 정지경고, so a run still moving beats it
# well before the abandon mark — the 19-minute shape the issue measured.
fx_mkrun run-a12-band; fx_ledger_path; fx_segment S1 실행중; fx_approval A1 대기
fx_heartbeat 4000 1140; fx_age_file "$FX_LEDGER" 1140
fx_mkrun run-a12-live; fx_ledger_path; fx_segment S1 실행중; fx_shift_live; fx_heartbeat 0 5
fx_session_index sess-a12b run-a12-band run-a12-live
out=$(sl sess-a12b)
has   "A12 워처 없는 승인대기 런이 원장이 움직이는 런에게 진다" "$out" "run-a12-live"
hasnt "A12 그 승인대기 런을 표시하지 않는다(정지 구간)" "$out" "run-a12-band"

# The other direction: a watcher still beating keeps an approval at rank 2 over
# a quiet ledger, because a person may answer it in the morning.
fx_mkrun run-a12-wait; fx_ledger_path; fx_segment S1 실행중; fx_approval A1 대기
fx_heartbeat 0 7200; fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a12-term2; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a12c run-a12-wait run-a12-term2
out=$(sl sess-a12c)
has   "A12 워처가 살아 있는 승인대기 런은 원장이 오래 멎어도 종단 런을 이긴다" "$out" "run-a12-wait"
has   "A12 그 런은 승인 대기로 렌더된다" "$out" "⏸"

# And alone in its session the demoted run still renders as what it is.
fx_session_index sess-a12d run-a12-dead
has   "A12 홀로 남은 워처 없는 승인대기 런은 여전히 승인 대기로 렌더된다" "$(sl sess-a12d)" "⏸"

# A13. Both quiet runs keep the line over a run that finished more recently: one
# with nothing alive as 정지경고, and one whose shift is alive as 진행중 however
# long its ledger has been quiet — past `CC_SL_ABANDON` here.
fx_mkrun run-a13-dead; fx_ledger_path; fx_segment S1 실행중; fx_heartbeat 0 900
fx_age_file "$FX_LEDGER" 900
fx_mkrun run-a13-live; fx_ledger_path; fx_segment S1 실행중; fx_shift_live; fx_heartbeat 0 7200
fx_age_file "$FX_LEDGER" 7200
fx_mkrun run-a13-term; fx_ledger_path; fx_segment S1 머지됨; fx_heartbeat 0 5
fx_session_index sess-a13-dead run-a13-dead run-a13-term
has "A13 살아 있는 것이 없는 조용한 런은 정지경고로 종단 런을 이긴다" "$(sl sess-a13-dead)" "⚠ run-a13-dead"
fx_session_index sess-a13-live run-a13-live run-a13-term
has "A13 교대가 살아 있는 조용한 런은 원장이 두 시간 멎어도 진행중으로 종단 런을 이긴다" \
  "$(sl sess-a13-live)" "⟳ run-a13-live"
fx_session_index sess-a13-both run-a13-dead run-a13-live run-a13-term
has "A13 둘이 함께 있으면 살아 있는 쪽이 앞선다" "$(sl sess-a13-both)" "⟳ run-a13-live"

# ---------------------------------------------------------------------------
# P1-P4. The pane's field row
# ---------------------------------------------------------------------------
#
# THE ROW IS FOR THE PANE AND NOTHING ELSE. With the variable unset the status
# line still prints the one line it always did, so every case above keeps its
# meaning; with it set, the first line has to be the same bytes and the field
# row comes second. Both renders go through `strip_clock`, because the running
# arm's elapsed can tick between them.
slp() {
  local rc
  fx_statusline_stdin "$1" | CC_SL_PANE_FIELDS=1 bash "$SL"; rc=$?
  slcmp "$(fx_statusline_stdin "$1")" CC_SL_PANE_FIELDS=1
  return "$rc"
}
first_of() { printf '%s\n' "$1" | sed -n 1p; }
row_of()   { printf '%s\n' "$1" | sed -n 2p; }
fld()      { printf '%s\n' "$2" | cut -f"$1"; }
nlines()   { printf '%s\n' "$1" | grep -c ''; }

# P1. Every arm, and the watcher's four verdicts, on sessions built above. The
# last cell is the liveness verdict the state was derived from, or `-` when the
# state was settled before anything was asked about liveness.
for p in "sess-live:도는중:도는중:ok:-" "sess-7b:진행중:진행중:ok:직접작업" \
         "sess-7a:정지경고:정지경고:ok:죽음" "sess-appr:승인대기:승인대기:ok:-" \
         "sess-8a:종단:종료:none:-" "sess-8h:정산중:정산중:ok:직접작업" \
         "sess-a7-solo:버려짐:방치:none:죽음" \
         "sess-a7-blocked:버려짐:차단:none:죽음" "sess-9:진행중:진행중:stale:직접작업" \
         "sess-9c:진행중:진행중:unstarted:직접작업"; do
  s=${p%%:*}; rest=${p#*:}; tok=${rest%%:*}; rest=${rest#*:}
  word=${rest%%:*}; rest=${rest#*:}; verdict=${rest%%:*}; alive=${rest#*:}
  case "$s" in
    sess-live) sl_restamp run-live 0 5 S1 ;;
    sess-7b)   sl_restamp run-7b 0 100 ;;
    sess-7a)   sl_restamp run-7a 0 200 ;;
    sess-appr) sl_restamp run-appr 0 5 ;;
    sess-8h)   sl_restamp run-8h 0 5 ;;
    sess-9)    sl_restamp run-9 300 5 ;;
  esac
  pin_pair
  plain=$(pinned sl "$s"); with=$(pinned slp "$s")
  check "P1 $s — 변수가 없으면 한 줄" "$(nlines "$plain")" "1"
  check "P1 $s — 변수가 있으면 두 줄" "$(nlines "$with")" "2"
  check "P1 $s — 변수 유무와 상관없이 첫 줄이 같다" \
    "$(first_of "$with" | strip_clock)" "$(printf '%s\n' "$plain" | strip_clock)"
  r=$(row_of "$with")
  check "P1 $s — 필드 행은 열 칸" "$(printf '%s\n' "$r" | awk -F'\t' '{print NF}')" "10"
  check "P1 $s — 머리 두 칸" "$(fld 1 "$r") $(fld 2 "$r")" "cc-sl 1"
  check "P1 $s — 상태 토큰" "$(fld 4 "$r")" "$tok"
  check "P1 $s — 갈래 단어" "$(fld 5 "$r")" "$word"
  check "P1 $s — 워처 판정" "$(fld 9 "$r")" "$verdict"
  check "P1 $s — 생존 컬럼" "$(fld 10 "$r")" "$alive"
  case "$(fld 6 "$r")" in
    ''|*[!0-9]*) bad "P1 $s — <now> 는 에포크 초" "'$(fld 6 "$r")'" ;;
    *) ok "P1 $s — <now> 는 에포크 초" ;;
  esac
  case "$(fld 3 "$r")" in
    run-*) ok "P1 $s — 런 id 칸" ;;
    *) bad "P1 $s — 런 id 칸" "'$(fld 3 "$r")'" ;;
  esac
done

# P2. No run: the field row is not invented, and the line stays the fallback.
out=$(slp sess-none)
check "P2 런 없음 — 변수가 있어도 한 줄" "$(nlines "$out")" "1"
check "P2 런 없음 — 폴백과 바이트 동일" "$out" "$FALLBACK"

# P3. `<hb>` is the heartbeat mtime the watcher verdict read, and `-` when there
# is no heartbeat at all. The expected value comes from the same function the
# script calls, so this pins the slot, not a second reading of the clock.
fx_mkrun run-p3; fx_ledger_path; fx_session_index sess-p3 run-p3
fx_segment S1 실행중
fx_heartbeat 30 5
want_hb=$( . "$LIVENESS"; cc_mtime "$FX_RUN_DIR/watch.heartbeat" )
r=$(row_of "$(slp sess-p3)")
check "P3 <hb> 는 watch.heartbeat 의 mtime" "$(fld 8 "$r")" "$want_hb"
check "P3 <grew> 는 하트비트의 마지막성장" "$(fld 7 "$r")" \
  "$(sed -n 's/.*마지막성장=\([0-9]*\).*/\1/p' "$FX_RUN_DIR/watch.heartbeat")"
r=$(row_of "$(slp sess-a7-noclock)")
check "P3 하트비트가 없으면 <hb> 는 -" "$(fld 8 "$r")" "-"

# ---------------------------------------------------------------------------
# K1-K3. The kind on the running arm comes from `cc_stage_kind`
# ---------------------------------------------------------------------------
#
# The gate leaves `<seg>.kind` beside a stage it launched, so the running row
# names what is running rather than what last finished. An empty record falls
# back to the ledger, and a ledger row that merely QUOTES a stage result — an
# autonomous approval's argv — is not one.
fx_mkrun run-k1; fx_ledger_path; fx_session_index sess-k1 run-k1
fx_segment B 실행중
fx_row 'stage-result' "세그먼트=B" "종류=review" "종료 코드=0"
fx_stage_live B
fx_stage_meta B implement 2
fx_heartbeat 0 5
out=$(sl sess-k1)
has   "K1 .kind 가 마지막 stage-result 와 다르면 .kind 를 쓴다" "$out" "B implement"
hasnt "K1 끝난 종류를 싣지 않는다" "$out" "review"
check "K1 공유 함수도 같은 종류" \
  "$( . "$LIVENESS"; cc_stage_kind "$FX_RUN_DIR" "$FX_LEDGER" B )" "implement"

fx_mkrun run-k2; fx_ledger_path; fx_session_index sess-k2 run-k2
fx_segment B 실행중
fx_row 'stage-result' "세그먼트=B" "종류=review" "종료 코드=0"
fx_stage_live B
fx_stage_meta B "" 2
fx_heartbeat 0 5
has "K2 빈 .kind 는 마지막 stage-result 의 종류로 내려간다" "$(sl sess-k2)" "B review"

fx_mkrun run-k3; fx_ledger_path; fx_session_index sess-k3 run-k3
fx_segment B 실행중
fx_row 'stage-result' "세그먼트=B" "종류=review" "종료 코드=0"
fx_row '자율 승인' "argv=- \`stage-result\` | 세그먼트=B | 종류=decoy" "등급=1"
fx_stage_live B
fx_heartbeat 0 5
out=$(sl sess-k3)
has   "K3 argv 에 stage-result 를 담은 자율 승인 행이 마지막이어도 진짜 행의 종류" "$out" "B review"
hasnt "K3 자율 승인 행의 미끼 종류를 싣지 않는다" "$out" "decoy"

# ---------------------------------------------------------------------------
# The branch the isolation cannot reach
# ---------------------------------------------------------------------------
if grep -qF '${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds' "$SL"; then
  ok "미설정 XDG_STATE_HOME 의 폴백 형태가 고정돼 있다 (픽스처가 태울 수 없는 경로)"
else
  bad "XDG_STATE_HOME 폴백" "관용구가 없다"
fi

# The pair pinned next to the definition is a shape typed by hand, and it stays
# true no matter what the renderer does. What it cannot see is the slot moving:
# a rendered line whose elapsed field is spelled differently, or dropped, leaves
# the scrubber matching nothing, and the comparisons below quietly go back to
# being decided by a clock. So the live render is required to actually lose
# something here.
sl_restamp run-live 0 5 S1
sl_live_raw=$(sl sess-live)
if [ "$sl_live_raw" != "$(printf '%s\n' "$sl_live_raw" | strip_clock)" ]; then
  ok "실제 렌더에도 시계 슬롯이 실려 있다 (벗기기가 공회전이 아니다)"
else
  bad "시계 슬롯 대조" "'$sl_live_raw' 에서 벗겨지는 것이 없다 — 슬롯 형태가 바뀌었다"
fi

# ---------------------------------------------------------------------------
# F1-F2. The defensive command that gets installed
# ---------------------------------------------------------------------------
# THE EXECUTABLE BIT IS LOAD-BEARING and is not a packaging detail. The command
# that gets installed guards on `[ -x ]`, so a status line shipped without the
# bit makes that guard permanently false: every render takes the fallback, and
# on a machine that already had a status line nothing downstream notices.
# Losing the bit is silent everywhere except here.
if [ -x "$SL" ]; then ok "statusline.sh 에 실행 비트가 있다 (설치되는 가드가 -x 를 본다)"
else bad "statusline.sh 실행 비트" "가드가 영구히 거짓이 된다"; fi

mkdir -p "$WORK/absent"
f1_cmd="[ -x \"$SL\" ] && exec bash \"$SL\" || printf 'PRE-APPLY-LITERAL'"
f2_cmd="[ -x \"$WORK/absent/orchestrator/statusline.sh\" ] && exec bash \"$WORK/absent/orchestrator/statusline.sh\" || printf 'PRE-APPLY-LITERAL'"
sl_restamp run-live 0 5 S1; pin_pair
check "F1 플러그인 경로가 실행 가능하면 그 스크립트가 불린다" \
  "$(fx_statusline_stdin sess-live | pinned sh -c "$f1_cmd" | strip_clock)" \
  "$(pinned sl sess-live | strip_clock)"
check "F2 플러그인 경로 부재 — 적용 전 리터럴과 바이트 동일" \
  "$(fx_statusline_stdin sess-live | sh -c "$f2_cmd")" "PRE-APPLY-LITERAL"

# ===========================================================================
# The apply path.
#
# A fixture settings file throughout — the real one is never touched.
# ===========================================================================

mk_settings() {
  # mk_settings <path> [command] — a settings file shaped like the real one:
  # several unrelated keys around the one this design owns.
  #
  # ITS VALUE IS FOREIGN UNDER THE PARK PREDICATE, AND IT STAYS THAT WAY. This
  # is the fixture every pre-write park case stands on, and it is the only thing
  # that separates "the four pre-write checks run BEFORE the value is
  # classified" from "they run after": on a writable fixture both orders pass.
  local p="$1" c="${2:-printf 'PRE-APPLY-LITERAL'}"
  jq -n --arg c "$c" \
    '{theme: "dark", model: "opus", statusLine: {type: "command", command: $c}, cleanupPeriodDays: 30}' \
    > "$p"
}

mk_settings_empty() {
  # mk_settings_empty <path> — the same unrelated keys, and NO `statusLine` key
  # at all. Classified empty; a successful apply against it is rc 10.
  jq -n '{theme: "dark", model: "opus", cleanupPeriodDays: 30}' > "$1"
}

mk_settings_ours() {
  # mk_settings_ours <path> [fallback] — a guarded wrapper aimed at an OLDER
  # plugin path, with a named fallback behind it. Classified ours; a successful
  # apply against it is rc 11, and the fallback has to survive the re-point.
  local p="$1" fb="${2:-printf 'USER-CMD'}"
  jq -n --arg c "[ -x \"$OLDSL\" ] && exec bash \"$OLDSL\" || $fb" \
    '{theme: "dark", model: "opus", statusLine: {type: "command", command: $c}, cleanupPeriodDays: 30}' \
    > "$p"
}

mk_fake_plugin() {
  # mk_fake_plugin <dir> <printf-format> — a plugin tree whose status line emits
  # exactly the given bytes. The shared grammar file goes in too: the installer
  # sources it out of `--plugin-dir`.
  local d="$1" fmt="$2"
  mkdir -p "$d/orchestrator"
  cp "$CMDLIB" "$APPLY" "$d/orchestrator/"
  printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf %s\n' "'$fmt'" \
    > "$d/orchestrator/statusline.sh"
  chmod +x "$d/orchestrator/statusline.sh"
}

sha_of()   { shasum -a 256 "$1" | cut -d' ' -f1; }
mtime_of() { perl -e 'print((stat($ARGV[0]))[9])' "$1" 2>/dev/null; }
cmd_of()   { jq -r '.statusLine.command' "$1" 2>/dev/null; }
nglob()    { ls -d "$@" 2>/dev/null | grep -c . || true; }

apply() {
  # apply <settings> <plugin-dir> <require-state> — run the installer and echo
  # its exit code. `2>/dev/null`, NOT `2>&1`: the diagnostics belong on stderr
  # and the cases that assert an empty stdout would otherwise be asserting an
  # empty stderr as well, which would break every case that reads a park reason.
  local s="$1" p="$2" st="$3"
  bash "$APPLY" --apply --settings "$s" --plugin-dir "$p" --require-state "$st" >/dev/null 2>/dev/null
  printf '%s' "$?"
}

probe() {
  local s="$1" p="$2"
  bash "$APPLY" --probe --settings "$s" --plugin-dir "$p" >/dev/null 2>/dev/null
  printf '%s' "$?"
}

drift() {
  # drift <settings> — re-aim the installed wrapper at an older plugin path so
  # the next apply owes a real write. This is the shape a marketplace update
  # leaves behind.
  local s="$1" tmp="$1.drift"
  jq --arg c "[ -x \"$OLDSL\" ] && exec bash \"$OLDSL\" || $(cmd_of "$s" | sed 's/.*|| //')" \
    '.statusLine.command = $c' "$s" > "$tmp" && mv "$tmp" "$s"
}

# ---------------------------------------------------------------------------
# A — the first install, and the argument contract
# ---------------------------------------------------------------------------
A1="$WORK/a1.json"; mk_settings_empty "$A1"
A1_PRE=$(sha_of "$A1")
out=$(bash "$APPLY" --apply --settings "$A1" --plugin-dir "$APLUG" --require-state empty 2>/dev/null); rc=$?
check "A1 statusLine 키 부재 — 최초 설치로 진행한다" "$rc" "10"
check "A8 성공 종단의 stdout 이 정확히 0바이트다" "$(printf '%s' "$out" | wc -c | tr -d ' ')" "0"
has "A3 설치된 명령이 방어적 가드다" "$(cmd_of "$A1")" "[ -x \"$APLUG/orchestrator/statusline.sh\" ]"
has "A4 exec bash 이지 exec <경로> 가 아니다" "$(cmd_of "$A1")" "exec bash \"$APLUG/orchestrator/statusline.sh\""
has "A5 상태줄이 없던 기기의 폴백은 true 다" "$(cmd_of "$A1")" "|| true"
check "A2 무관한 키가 보존된다" "$(jq -r '.theme + "/" + .model' "$A1")" "dark/opus"
check "A2b 키 수가 늘지 않는다" "$(jq -r '[keys[]] | length' "$A1")" "4"

# A8b. THE DISK, NOT THE STDOUT. The two assertions this replaces read a merged
# capture for a substring, so they stayed green for a script that printed
# `백업:` and made no backup at all, and they would have stayed green for one
# that merely moved the same four lines to stderr.
if [ -s "$A1.orig" ]; then ok "A8b 첫 쓰기 스냅숏 슬롯이 대상 파일 옆에 있고 비어 있지 않다"
else bad "A8b 첫 쓰기 스냅숏 슬롯" "$A1.orig 이 없거나 0바이트다"; fi
differ "A8b 설정 파일의 바이트가 실제로 바뀌었다" "$(sha_of "$A1")" "$A1_PRE"
check "A8b 첫 쓰기 스냅숏은 쓰기 이전 바이트를 담는다" "$(sha_of "$A1.orig")" "$A1_PRE"

# The three other shapes of "empty".
for shape in null:'.statusLine = null' emptyobj:'.statusLine = {}' \
             blankcmd:'.statusLine = {type:"command", command:"   "}' \
             nullcmd:'.statusLine = {type:"command", command:null}'; do
  tag=${shape%%:*}; prog=${shape#*:}
  f="$WORK/a1-$tag.json"; mk_settings_empty "$f"
  jq "$prog" "$f" > "$f.t" && mv "$f.t" "$f"
  check "A1 빈 상태의 변형 ($tag) — park 하지 않고 진행한다" "$(apply "$f" "$APLUG" empty)" "10"
done

# A2c. THE POSITIVE HALF STANDS ON A FIXTURE THAT IS ACTUALLY WRITABLE. Left on
# the shared foreign fixture this case parks, and an assertion named "the value
# is installed" that parks is green for the wrong reason.
A2C="$WORK/a2c.json"; mk_settings_empty "$A2C"
check "A2c WRITABLE 픽스처 위에서 값이 그대로 설치된다" "$(apply "$A2C" "$APLUG" empty)" "10"
check "A12 --require-state empty 를 EMPTY 픽스처에 주면 진행한다" "$(cmd_of "$A2C" | grep -c 'exec bash')" "1"

# A2b's negative half. "The unrelated keys are preserved" and "the key count did
# not grow" are both satisfied by an apply that did nothing at all, so each owes
# a park-side reading that separates "the write preserved them" from "there was
# no write".
A2N="$WORK/a2n.json"; mk_settings "$A2N"
check "A2 음성 짝 — park 실행 뒤에도 같은 두 키" "$(apply "$A2N" "$APLUG" empty)" "20"
check "A2 음성 짝 — park 은 무관한 키를 보존하지만 쓰지도 않는다" "$(jq -r '.theme + "/" + .model' "$A2N")" "dark/opus"
check "A2b 음성 짝 — park 실행 뒤 키 수도 그대로" "$(jq -r '[keys[]] | length' "$A2N")" "4"

# A2c-b. The assertion that used to cover three cases covers two: the third is
# now an argument rejection rather than a park, and it has its own case.
A2CB="$WORK/a2cb.json"; mk_settings "$A2CB"; B=$(sha_of "$A2CB")
check "A2c-b 빈 --plugin-dir 은 쓰기 전에 park 한다" "$(apply "$A2CB" "" empty)" "26"
check "A2c-b 상대경로 --plugin-dir 은 쓰기 전에 park 한다" "$(apply "$A2CB" "relative/path" empty)" "26"
check "A2c-b park 한 두 경우 모두 파일을 건드리지 않았다" "$(sha_of "$A2CB")" "$B"

# A9. STRUCTURE, BECAUSE BEHAVIOUR ONLY SEES THE PATHS IT WALKS. `--apply`
# landing with an empty stdout says nothing about a code path this suite has not
# reached, and the whole point of deleting the four success lines is that the
# installer's legal stdout is now the empty string and nothing else.
a9_hits=$(grep -vE '^[[:space:]]*#' "$APPLY" | grep -nE 'printf|echo' | grep -vc '>&2' || true)
check "A9 설치기 안에 >&2 로 리디렉션되지 않은 배출이 0 건이다 (구조)" "$a9_hits" "0"

# A10. STRUCTURE ONLY, AND DELIBERATELY SO. Burning this guard behaviourally
# needs a `--settings` with no slash in it, which the absolute-path requirement
# rejects at the argument parser — so the only way to write that case is to
# weaken the requirement, which is the very change this guard exists to survive.
if grep -qF 'DIR="${SETTINGS%/*}"' "$APPLY" \
   && grep -qE '^[[:space:]]*if \[ -n "\$DIR" \] && \[ "\$DIR" != "\$SETTINGS" \]; then' "$APPLY" \
   && grep -qE '^[[:space:]]*mkdir -p "\$DIR"' "$APPLY"; then
  ok "A10 설정 디렉터리 생성이 두 조건 가드 안에 있다 (구조)"
else
  bad "A10 설정 디렉터리 가드" "무가드 mkdir -p 는 설정 파일 자리에 디렉터리를 만들고 rc 0 으로 끝난다"
fi

# A11. The flag is gone from the tree, and passing it is refused. The structural
# half is what makes the deletion real: a `case` arm left in place with only the
# required-ness check removed would pass the behavioural half.
#
# THE SCAN IS THE FILES THAT TALK TO THE INSTALLER. Other tools in the tree own
# flags of the same spelling (`--expect-sha256`, a tree-hash `--expect`) that
# have nothing to do with this one, so the scan is every file outside this suite
# that names the installer, and the flag is matched as a whole word.
a11_tree=0
for f in $(grep -rlF -- 'apply-statusline' "$repo_root/plugins" "$repo_root/scripts" "$repo_root/Makefile" 2>/dev/null); do
  [ "$f" = "$script_dir/test-statusline.sh" ] && continue
  grep -qE -- '--expect([^-A-Za-z0-9_]|$)' "$f" && a11_tree=$((a11_tree + 1))
done
check "A11 --expect 가 설치기와 그 호출자들에서 0 건이다 (구조)" "$a11_tree" "0"
A11="$WORK/a11.json"; mk_settings_empty "$A11"
bash "$APPLY" --apply --settings "$A11" --plugin-dir "$APLUG" --expect deadbeef >/dev/null 2>/dev/null
check "A11 --expect 를 넘기면 알 수 없는 인자로 거절한다" "$?" "1"

# ---------------------------------------------------------------------------
# B — park
# ---------------------------------------------------------------------------
B1="$WORK/b1.json"; mk_settings "$B1"; B1S=$(sha_of "$B1")
check "B1 제삼자 값에 park 한다" "$(apply "$B1" "$APLUG" empty)" "20"
check "B1 park 뒤 파일이 바이트 동일" "$(sha_of "$B1")" "$B1S"
check "B2 park 에서는 refreshInterval 이 생기지 않는다" "$(jq -r '.statusLine | has("refreshInterval")' "$B1")" "false"
check "B2 park 에서는 설치 이력도 남지 않는다" "$([ -e "$B1.cc-statusline-owned" ] && printf y || printf n)" "n"
check "B3 프로브 — 제삼자 값이면 1(park)" "$(probe "$B1" "$APLUG")" "1"

# B4. THE REVERSE-MIXED WRAPPER — the guard tests OUR path while the exec target
# is somebody else's binary. Dropping the "both P are the same" conjunct accepts
# exactly this value and nothing else, so this case alone holds that conjunct in
# place; a starship-shaped value parks either way.
B4="$WORK/b4.json"
mk_settings "$B4" "[ -x \"$OLDSL\" ] && exec bash \"/usr/local/bin/starship\" || true"
B4S=$(sha_of "$B4")
check "B4 역혼합 래퍼는 우리 것으로 오인되지 않는다" "$(apply "$B4" "$APLUG" ours)" "20"
check "B4 역혼합 래퍼 — 파일이 바이트 동일" "$(sha_of "$B4")" "$B4S"

B5="$WORK/b5.json"
mk_settings "$B5" "[ -x \"/usr/local/bin/starship\" ] && exec bash \"/usr/local/bin/starship\" || true"
check "B5 두 자리 모두 제삼자인 값도 park 한다" "$(apply "$B5" "$APLUG" empty)" "20"

# B6. THE FOUR PRE-WRITE CHECKS RUN BEFORE THE VALUE IS CLASSIFIED, and this is
# the only case that can tell. The fixture is FOREIGN, so if the order were
# reversed every one of these would answer 20 instead of its own code. Reading
# "it parked" would not separate them; reading WHICH REASON does.
mkdir -p "$WORK/b6-partial/orchestrator"
mkdir -p "$WORK/b6-nobit/orchestrator"
cp "$SL" "$LIVENESS" "$CMDLIB" "$APPLY" "$WORK/b6-nobit/orchestrator/"
chmod -x "$WORK/b6-nobit/orchestrator/statusline.sh"
mkdir -p "$WORK/b6-reeval/plug\$d/orchestrator"
cp "$SL" "$LIVENESS" "$CMDLIB" "$APPLY" "$WORK/b6-reeval/plug\$d/orchestrator/"
chmod +x "$WORK/b6-reeval/plug\$d/orchestrator/statusline.sh"
B6="$WORK/b6.json"; mk_settings "$B6"; B6S=$(sha_of "$B6")
for shape in "empty::26" "relative/x::26" "$APLUG/::26" "$WORK/b6-missing::24" \
             "$WORK/b6-partial::24" "$WORK/b6-nobit::24" "$WORK/b6-reeval/plug\$d::25"; do
  dir=${shape%::*}; want=${shape##*::}
  [ "$dir" = "empty" ] && dir=""
  got=$(apply "$B6" "$dir" empty)
  check "B6 사전 park 가 값 분류보다 먼저다 ($want: ${dir:-빈 값})" "$got" "$want"
  differ "B6 그 park 는 foreign 코드가 아니다 (${dir:-빈 값})" "$got" "20"
done
check "B6 일곱 모양 모두 파일을 건드리지 않았다" "$(sha_of "$B6")" "$B6S"

# B7. The window between the hook's classification and the installer's snapshot.
B7="$WORK/b7.json"; mk_settings_empty "$B7"; B7S=$(sha_of "$B7"); B7M=$(mtime_of "$B7")
check "B7 넘긴 상태와 스냅숏 분류가 어긋나면 park 한다" "$(apply "$B7" "$APLUG" ours)" "21"
check "B7 상태 불일치 park — 바이트가 그대로다" "$(sha_of "$B7")" "$B7S"
check "B7 상태 불일치 park — mtime 도 그대로다" "$(mtime_of "$B7")" "$B7M"
check "B7 상태 불일치 park — 소유 비트가 생기지 않는다" "$([ -e "$B7.cc-statusline-owned" ] && printf y || printf n)" "n"

# B8. A trailing slash still resolves to the same directory, so every other
# check passes it. Only this case catches an installer that quietly normalises.
B8="$WORK/b8.json"; mk_settings_empty "$B8"
check "B8 --plugin-dir 에 후행 슬래시가 남아 있으면 park 한다" "$(apply "$B8" "$APLUG/" empty)" "26"
check "B8 후행 슬래시 park — 아무것도 쓰지 않았다" "$(jq -r 'has("statusLine")' "$B8")" "false"

# B9. A SETTINGS FILE MANAGED THROUGH A LINK IS NOT WRITTEN. The commit is a
# rename, which replaces the name rather than the file it points at: a symbolic
# link would become a plain file while its source kept the old bytes, and a hard
# link would split into two inodes. Every fixture holds the same writable value
# (empty), so only the shape of the target can be what parks it — and the plain
# single-link pair at the end is what fails an installer that parks everything.
#
# THE SOURCES ARE AGED FIRST. mtime has a one-second grain, so a write in the
# same second as the fixture would read as "untouched"; a source dated years ago
# cannot.
b9_dir="$WORK/b9"; mkdir -p "$b9_dir"
b9_islink()  { [ -L "$1" ] && printf y || printf n; }
b9_multi()   { [ -n "$(find "$1" -maxdepth 0 -links +1 2>/dev/null)" ] && printf y || printf n; }
b9_leftover() { nglob "$1".cc-statusline.lock "$1".cc-statusline.tmp.* "$1".cc-statusline.bak-tmp.*; }

mk_settings_empty "$b9_dir/sym-src.json"; touch -t 202001010000 "$b9_dir/sym-src.json"
ln -s "$b9_dir/sym-src.json" "$b9_dir/sym.json"
b9_sym_sha=$(sha_of "$b9_dir/sym-src.json"); b9_sym_m=$(mtime_of "$b9_dir/sym-src.json")
check "B9 심볼릭 링크 설정 파일 — rc 27 로 park 한다" "$(apply "$b9_dir/sym.json" "$APLUG" empty)" "27"
check "B9 심볼릭 링크 — 실행 뒤에도 링크다" "$(b9_islink "$b9_dir/sym.json")" "y"
check "B9 심볼릭 링크 — 원본 바이트가 그대로다" "$(sha_of "$b9_dir/sym-src.json")" "$b9_sym_sha"
check "B9 심볼릭 링크 — 원본 mtime 이 그대로다" "$(mtime_of "$b9_dir/sym-src.json")" "$b9_sym_m"
check "B9 심볼릭 링크 — 락도 임시 파일도 남지 않는다" "$(b9_leftover "$b9_dir/sym.json")" "0"
check "B9 심볼릭 링크 — 소유 비트가 생기지 않는다" "$([ -e "$b9_dir/sym.json.cc-statusline-owned" ] && printf y || printf n)" "n"
check "B9 심볼릭 링크 — probe 도 park(1) 다" "$(probe "$b9_dir/sym.json" "$APLUG")" "1"

mk_settings_empty "$b9_dir/hard-a.json"; touch -t 202001010000 "$b9_dir/hard-a.json"
ln "$b9_dir/hard-a.json" "$b9_dir/hard-b.json"
b9_hard_sha=$(sha_of "$b9_dir/hard-a.json"); b9_hard_m=$(mtime_of "$b9_dir/hard-a.json")
check "B9 하드 링크 전제 — 링크 수가 2 이상이다" "$(b9_multi "$b9_dir/hard-a.json")" "y"
check "B9 하드 링크 설정 파일 — rc 27 로 park 한다" "$(apply "$b9_dir/hard-a.json" "$APLUG" empty)" "27"
check "B9 하드 링크 — 실행 뒤에도 링크 수가 2 이상이다" "$(b9_multi "$b9_dir/hard-a.json")" "y"
check "B9 하드 링크 — 두 이름이 여전히 같은 파일이다" "$([ "$b9_dir/hard-a.json" -ef "$b9_dir/hard-b.json" ] && printf y || printf n)" "y"
check "B9 하드 링크 — 실행한 이름의 바이트가 그대로다" "$(sha_of "$b9_dir/hard-a.json")" "$b9_hard_sha"
check "B9 하드 링크 — 다른 이름의 바이트도 그대로다" "$(sha_of "$b9_dir/hard-b.json")" "$b9_hard_sha"
check "B9 하드 링크 — mtime 이 그대로다" "$(mtime_of "$b9_dir/hard-a.json")" "$b9_hard_m"
check "B9 하드 링크 — 락도 임시 파일도 남지 않는다" "$(b9_leftover "$b9_dir/hard-a.json")" "0"

# A dangling link fails `[ -e ]`, so the snapshot copy fails and the create path
# would be next — where `ln` refuses the existing link name and the run ends
# rc 31, outside the verdict band and retried every session. Only `[ -L ]` sees
# it, and it must park before the lock as the live link does.
ln -s "$b9_dir/nowhere.json" "$b9_dir/dangling.json"
check "B9 끊어진 심볼릭 링크 — rc 27 로 park 한다" "$(apply "$b9_dir/dangling.json" "$APLUG" empty)" "27"
check "B9 끊어진 심볼릭 링크 — 실행 뒤에도 링크다" "$(b9_islink "$b9_dir/dangling.json")" "y"
check "B9 끊어진 심볼릭 링크 — 링크가 가리키던 자리에 파일이 생기지 않는다" "$([ -e "$b9_dir/nowhere.json" ] && printf y || printf n)" "n"
check "B9 끊어진 심볼릭 링크 — 락도 임시 파일도 남지 않는다" "$(b9_leftover "$b9_dir/dangling.json")" "0"

mk_settings_empty "$b9_dir/plain.json"
check "B9 짝 — 링크 하나짜리 일반 파일 전제" "$(b9_islink "$b9_dir/plain.json")$(b9_multi "$b9_dir/plain.json")" "nn"
check "B9 짝 — probe 는 WRITABLE(2) 이다" "$(probe "$b9_dir/plain.json" "$APLUG")" "2"
check "B9 짝 — 같은 값의 일반 파일은 park 하지 않고 설치한다" "$(apply "$b9_dir/plain.json" "$APLUG" empty)" "10"

# ---------------------------------------------------------------------------
# C — convergence, idempotence and the sibling files
# ---------------------------------------------------------------------------
C1="$WORK/c1.json"; mk_settings_empty "$C1"
check "C1 최초 설치" "$(apply "$C1" "$APLUG" empty)" "10"
C1S=$(sha_of "$C1"); C1PREV=$(sha_of "$C1.prev"); C1PREVM=$(mtime_of "$C1.prev")
check "C1 재적용은 수렴이고 쓰지 않는다" "$(apply "$C1" "$APLUG" ours)" "0"
check "C1 재적용해도 파일이 바이트 동일" "$(sha_of "$C1")" "$C1S"
check "C2 수렴한 재적용은 직전 스냅숏 슬롯의 내용을 바꾸지 않는다" "$(sha_of "$C1.prev")" "$C1PREV"
check "C2 수렴한 재적용은 직전 스냅숏 슬롯의 mtime 도 바꾸지 않는다" "$(mtime_of "$C1.prev")" "$C1PREVM"
check "C1 재적용 뒤에도 exec bash 가 한 번뿐이다" "$(cmd_of "$C1" | grep -c 'exec bash')" "1"

C3="$WORK/c3.json"; mk_settings_empty "$C3"
jq '.statusLine = {type:"command", command:"", refreshInterval: 5}' "$C3" > "$C3.t" && mv "$C3.t" "$C3"
check "C3 기존 refreshInterval 이 있는 빈 명령 — 설치된다" "$(apply "$C3" "$APLUG" empty)" "10"
check "C3 기존 refreshInterval 값이 그대로다" "$(jq -r '.statusLine.refreshInterval' "$C3")" "5"

# C4. FOUR PARTS, NOT ONE NUMBER. "no more than four siblings" was green while
# seeing none of (b), (c) or (d): a leaked temporary, a stale lock directory and
# a deleted legacy backup all passed it.
C4="$WORK/c4.json"; mk_settings_empty "$C4"
: > "$C4.pre-statusline-1700000000"
: > "$C4.pre-statusline-1700000001"
printf 'legacy-a' > "$C4.pre-statusline-1700000000"
printf 'legacy-b' > "$C4.pre-statusline-1700000001"
C4LEG=$(sha_of "$C4.pre-statusline-1700000000")$(sha_of "$C4.pre-statusline-1700000001")
C4LEGM=$(mtime_of "$C4.pre-statusline-1700000000")
check "C4 12회 실쓰기 — 첫 설치" "$(apply "$C4" "$APLUG" empty)" "10"
i=1
while [ "$i" -lt 12 ]; do
  drift "$C4"
  check "C4 12회 실쓰기 — 재지정 $i" "$(apply "$C4" "$APLUG" ours)" "11"
  i=$((i + 1))
done
c4_persist=0
for name in "$C4.cc-statusline" "$C4.cc-statusline-owned" "$C4.orig" "$C4.prev"; do
  [ -e "$name" ] && c4_persist=$((c4_persist + 1))
done
check "C4 (a) 이 설계의 영속 산출물은 정확히 넷 중 설치기 몫 셋이다" "$c4_persist" "3"
check "C4 (b) 임시 산출물이 0개다" "$(nglob "$C4".cc-statusline.tmp.* "$C4".cc-statusline.bak-tmp.* "$C4".cc-statusline.mk-tmp.*)" "0"
check "C4 (c) 락 디렉터리가 남지 않았다" "$([ -d "$C4.cc-statusline.lock" ] && printf y || printf n)" "n"
check "C4 (d) 레거시 접두 백업의 개수가 변하지 않았다" "$(nglob "$C4".pre-statusline-*)" "2"

# C5. The legacy backups are untouched in BOTH directions. Counting alone passes
# an implementation that deletes and recreates them; a structural grep alone
# passes one that assembles the name indirectly.
check "C5 (구조) 레거시 접두가 파일명을 조립하는 자리에 0 건이다" \
  "$(grep -c 'pre-statusline-' "$APPLY" || true)" "0"
check "C5 (구조) 레거시 접두가 rm·unlink·mv 의 대상으로도 0 건이다" \
  "$(grep -E '(rm|unlink|mv)[^\n]*pre-statusline' "$APPLY" | grep -c . || true)" "0"
check "C5 (행동) 12회 쓰기 뒤 레거시 백업의 바이트가 그대로다" \
  "$(sha_of "$C4.pre-statusline-1700000000")$(sha_of "$C4.pre-statusline-1700000001")" "$C4LEG"
check "C5 (행동) 12회 쓰기 뒤 레거시 백업의 mtime 도 그대로다" \
  "$(mtime_of "$C4.pre-statusline-1700000000")" "$C4LEGM"

# C4b. WHAT A KILLED RUN LEAVES BEHIND MUST BE COVERED BY THE CLEANUP THIS
# DESIGN PUBLISHES. Two lines are published — `rmdir` on the lock first, then
# `rm -f` over the `…cc-statusline*` glob — plus the two backup names, which are
# recovery snapshots and deliberately outside that glob.
C4B="$WORK/c4b.json"; mk_settings_empty "$C4B"
apply "$C4B" "$APLUG" empty >/dev/null
i=0
while [ "$i" -lt 20 ]; do
  drift "$C4B"
  bash "$APPLY" --apply --settings "$C4B" --plugin-dir "$APLUG" --require-state ours >/dev/null 2>/dev/null &
  kp=$!
  kill -9 "$kp" 2>/dev/null
  wait "$kp" 2>/dev/null
  i=$((i + 1))
done
c4b_uncovered=0
for f in "$WORK"/c4b.json*; do
  base=${f##*/}
  case "$base" in
    c4b.json|c4b.json.cc-statusline*|c4b.json.orig|c4b.json.prev) ;;
    *) c4b_uncovered=$((c4b_uncovered + 1)); printf '  c4b: 계약 밖 이름 %s\n' "$base" >&2 ;;
  esac
done
check "C4b SIGKILL 잔재 중 발행된 정리 절차에 잡히지 않는 이름이 0 개다" "$c4b_uncovered" "0"
rmdir "$C4B.cc-statusline.lock" 2>/dev/null
rm -f "$C4B".cc-statusline.tmp.* "$C4B".cc-statusline.bak-tmp.* 2>/dev/null

# ---------------------------------------------------------------------------
# D — refreshInterval
# ---------------------------------------------------------------------------
D1="$WORK/d1.json"; mk_settings_empty "$D1"
apply "$D1" "$APLUG" empty >/dev/null
check "D1 키가 없으면 10 이 들어간다" "$(jq -r '.statusLine.refreshInterval' "$D1")" "10"

D2="$WORK/d2.json"; mk_settings_ours "$D2"
jq '.statusLine.refreshInterval = 5' "$D2" > "$D2.t" && mv "$D2.t" "$D2"
apply "$D2" "$APLUG" ours >/dev/null
check "D2 기존 값 5 는 보존된다" "$(jq -r '.statusLine.refreshInterval' "$D2")" "5"

# `//=` and `// 10` both overwrite this one, and both look right everywhere else.
D3="$WORK/d3.json"; mk_settings_ours "$D3"
jq '.statusLine.refreshInterval = 0' "$D3" > "$D3.t" && mv "$D3.t" "$D3"
apply "$D3" "$APLUG" ours >/dev/null
check "D3 명시적 0 도 「존재」로 보존된다" "$(jq -r '.statusLine.refreshInterval' "$D3")" "0"

D4="$WORK/d4.json"; mk_settings_empty "$D4"
jq '.statusLine = {type:"command", command:"", padding: 1, hideVimModeIndicator: true}' "$D4" > "$D4.t" && mv "$D4.t" "$D4"
apply "$D4" "$APLUG" empty >/dev/null
check "D4 statusLine 안의 형제 키가 보존된다" \
  "$(jq -r '(.statusLine.padding|tostring) + "/" + (.statusLine.hideVimModeIndicator|tostring)' "$D4")" "1/true"

# ---------------------------------------------------------------------------
# E — nesting
# ---------------------------------------------------------------------------
E1="$WORK/e1.json"; mk_settings_ours "$E1"
apply "$E1" "$APLUG" ours >/dev/null
check "E1 경로 갱신 후 exec bash 가 정확히 한 번" "$(cmd_of "$E1" | grep -c 'exec bash')" "1"
has "E2 폴백이 옛 래퍼가 아니라 사용자의 원래 명령이다" "$(cmd_of "$E1")" "|| printf 'USER-CMD'"
drift "$E1"
apply "$E1" "$APLUG" ours >/dev/null
check "E3 연속 두 번 갱신에도 한 겹이다" "$(cmd_of "$E1" | grep -c 'exec bash')" "1"

nest_value() {
  # nest_value <depth> — a value nested <depth> times over the user's command.
  local d="$1" v="printf 'USER-CMD'" i=0
  while [ "$i" -lt "$d" ]; do
    v="[ -x \"$OLDSL\" ] && exec bash \"$OLDSL\" || $v"
    i=$((i + 1))
  done
  printf '%s' "$v"
}

for depth in 2 3; do
  f="$WORK/e-$depth.json"; mk_settings "$f" "$(nest_value "$depth")"
  apply "$f" "$APLUG" ours >/dev/null
  check "E4~E5 ${depth}중 중첩에서 시작해도 한 겹으로 접힌다" "$(cmd_of "$f" | grep -c 'exec bash')" "1"
  has "E4~E5 ${depth}중 중첩 — 사용자 명령이 폴백으로 회수된다" "$(cmd_of "$f")" "|| printf 'USER-CMD'"
done

E6A="$WORK/e6a.json"; mk_settings "$E6A" "$(nest_value 8)"
apply "$E6A" "$APLUG" ours >/dev/null
check "E6 상한 8 에서는 완전히 붕괴한다" "$(cmd_of "$E6A" | grep -c 'exec bash')" "1"
E6B="$WORK/e6b.json"; mk_settings "$E6B" "$(nest_value 9)"
apply "$E6B" "$APLUG" ours >/dev/null
n=$(cmd_of "$E6B" | grep -o 'exec bash' | grep -c . || true)
if [ "$n" -ge 2 ]; then ok "E6 9단에서는 남은 꼬리가 그대로 폴백이 된다 (수용된 결과)"
else bad "E6 9단 중첩" "exec bash 가 $n 개 — 상한에서 park 하거나 꼬리를 잃었다"; fi

E7="$WORK/e7.json"; mk_settings_empty "$E7"
apply "$E7" "$APLUG" empty >/dev/null
e7_len=$(cmd_of "$E7" | wc -c | tr -d ' ')
i=0
while [ "$i" -lt 5 ]; do
  drift "$E7"
  apply "$E7" "$APLUG" ours >/dev/null
  i=$((i + 1))
done
check "E7 5회 연속 드리프트에도 명령 길이가 증가하지 않는다" "$(cmd_of "$E7" | wc -c | tr -d ' ')" "$e7_len"

# ---------------------------------------------------------------------------
# F — the front gate
#
# The gate lives in the hook, and it is read here through an isolated-sourcing
# seam: the region between two marker comments is extracted and sourced on its
# own, so what these cases exercise is the code itself rather than a copy of it.
# The precedent is `scripts/test-liveness-agreement.sh`, which pulls functions
# out of `gate.sh` the same way.
# ---------------------------------------------------------------------------
GATE_BEGIN='# >>> cc-statusline gate region begin'
GATE_END='# <<< cc-statusline gate region end'
GATE_REGION="$WORK/gate-region.sh"
awk -v b="$GATE_BEGIN" -v e="$GATE_END" \
  '$0 == b {inr = 1; next} $0 == e {inr = 0} inr {print}' "$HOOK" > "$GATE_REGION" 2>/dev/null

if [ ! -s "$GATE_REGION" ]; then
  bad "F 앞단 게이트 격리 소싱" "$HOOK 에서 게이트 영역을 뽑을 수 없다 (마커 주석 부재)"
else
  gate_verdict() {
    # gate_verdict <plugin-dir> <config-dir> — the gate's own return code, run
    # with nothing else of the hook around it. An early `exit 0` inside the
    # region ends the subshell, and the empty answer that leaves is observable.
    (
      CLAUDE_CONFIG_DIR="$2"
      export CLAUDE_CONFIG_DIR
      set -uo pipefail
      # shellcheck disable=SC1090
      . "$GATE_REGION" --plugin-dir "$1"
      sl_gate_converged
      printf '%s' "$?"
    ) 2>/dev/null
  }

  # A converged machine: marker present, settings older than it, path and length
  # both agreeing.
  FCFG="$WORK/fcfg"; mkdir -p "$FCFG"
  FSET="$FCFG/settings.json"; mk_settings_empty "$FSET"
  apply "$FSET" "$APLUG" empty >/dev/null
  flen=$(wc -c < "$FSET" | tr -d ' ')
  printf 'schema=1|path=%s/orchestrator/statusline.sh|len=%s|lastAt=0|verdict=installed|reason=|\n' \
    "$APLUG" "$flen" > "$FSET.cc-statusline"
  fx_age_file "$FSET" 5

  check "F10 네 조건이 전부 참일 때만 건너뛴다" "$(gate_verdict "$APLUG" "$FCFG")" "0"

  mv "$FSET.cc-statusline" "$WORK/f-marker.bak"
  check "F6 조건 1 — 마커 부재면 느린 경로" "$(gate_verdict "$APLUG" "$FCFG")" "1"
  mv "$WORK/f-marker.bak" "$FSET.cc-statusline"

  fx_age_file "$FSET.cc-statusline" 5
  touch "$FSET"
  check "F7 조건 2 — 마지막 판정 뒤 설정이 건드려졌으면 느린 경로" "$(gate_verdict "$APLUG" "$FCFG")" "1"
  fx_age_file "$FSET" 5

  check "F8 조건 3 — 플러그인 경로가 움직였으면 느린 경로" "$(gate_verdict "$WORK/moved-plugin" "$FCFG")" "1"

  printf 'schema=1|path=%s/orchestrator/statusline.sh|len=999999|lastAt=0|verdict=installed|reason=|\n' \
    "$APLUG" > "$FSET.cc-statusline"
  fx_age_file "$FSET.cc-statusline" 0
  fx_age_file "$FSET" 5
  check "F9 조건 4 — 같은 초 안의 길이 변경이면 느린 경로" "$(gate_verdict "$APLUG" "$FCFG")" "1"

  # F4. THE FORK COUNT IS A STRUCTURAL ASSERTION, and it covers the PROLOGUE as
  # well as the gate body — the derivation of the target path runs on every
  # startup too, so a command substitution there costs the dominant path a fork
  # while every behavioural case stays green.
  #
  # Membership is decided by asking the shell, not by an enumeration: a word is
  # allowed when `type -t` calls it a builtin or a reserved word, or when the
  # region itself defines it as a function. An enumeration would go stale the
  # first time the prologue grew a line.
  f4_subst=$( { grep -cE '\$\(|`' "$GATE_REGION" || true; } )
  check "F4 격리 영역에 명령 치환과 백틱이 0 건이다 (구조)" "$f4_subst" "0"

  region_funcs=$(grep -oE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$GATE_REGION" | sed 's/()$//' | tr '\n' ' ')
  f4_external=0
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    case " $region_funcs " in *" $w "*) continue ;; esac
    t=$(type -t "$w" 2>/dev/null)
    case "$t" in
      builtin|keyword) ;;
      *) f4_external=$((f4_external + 1)); printf '  F4: 빌트인이 아닌 명령어 %s (%s)\n' "$w" "${t:-미정의}" >&2 ;;
    esac
  done <<EOF
$(awk '
  {
    line = $0
    if (line ~ /^[[:space:]]*#/) next
    out = ""; q = ""; n = length(line)
    for (i = 1; i <= n; i++) {
      c = substr(line, i, 1)
      if (q != "") { if (c == q) q = ""; out = out "x"; continue }
      if (c == "\"" || c == "\047") { q = c; out = out "x"; continue }
      out = out c
    }
    gsub(/&&|\|\||\|/, "\n", out)
    gsub(/;;|;/, "\n", out)
    m = split(out, parts, "\n")
    for (j = 1; j <= m; j++) {
      w = parts[j]
      gsub(/^[[:space:]]+/, "", w)
      gsub(/[[:space:]]+$/, "", w)
      if (w == "") continue
      k = split(w, f, /[[:space:]]+/)
      idx = 1
      while (idx <= k && f[idx] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) idx++
      if (idx > k) continue
      first = f[idx]
      if (first ~ /\)$/) continue
      if (first ~ /\(\)$/) continue
      print first
    }
  }' "$GATE_REGION")
EOF
  check "F4 격리 영역의 모든 명령어가 빌트인이거나 예약어다 (구조)" "$f4_external" "0"

  # F11. The positive half of the same property: the length is taken with the
  # builtin form rather than with a process.
  if grep -qF '${#buf}' "$GATE_REGION"; then
    ok "F11 길이 계산이 빌트인 경로다 (구조)"
  else
    bad "F11 길이 계산" "\${#buf} 형태가 격리 영역에 없다"
  fi

  # F2/F3. NOT "IT DECIDED TO SKIP" BUT "HAVING SKIPPED, IT DID NOTHING". The
  # architecture's axiom that the gate only ever exits early does not stand in
  # for these: a gate that skipped and still took the lock would satisfy the
  # axiom and fail here.
  F23CFG="$WORK/f23cfg"; mkdir -p "$F23CFG"
  F23SET="$F23CFG/settings.json"; mk_settings_empty "$F23SET"
  CLAUDE_CONFIG_DIR="$F23CFG" bash "$HOOK" --plugin-dir "$APLUG" >/dev/null 2>/dev/null
  f23_sha=$(sha_of "$F23SET"); f23_mtime=$(mtime_of "$F23SET")
  CLAUDE_CONFIG_DIR="$F23CFG" bash "$HOOK" --plugin-dir "$APLUG" >/dev/null 2>/dev/null
  check "F2 수렴한 기동은 설정 파일에 쓰지 않는다" "$(sha_of "$F23SET")" "$f23_sha"
  check "F2 수렴한 기동은 설정 파일의 mtime 도 건드리지 않는다" "$(mtime_of "$F23SET")" "$f23_mtime"
  check "F3 수렴한 기동은 잠금 디렉터리를 만들지도 않는다" "$([ -d "$F23SET.cc-statusline.lock" ] && printf y || printf n)" "n"
fi

# ---------------------------------------------------------------------------
# G — the lock and the work directory
# ---------------------------------------------------------------------------
check "G6 (구조) 락 디렉터리 안에 무언가를 쓰는 자리가 0 건이다" \
  "$(grep -E '>[[:space:]]*"?\$LOCK|\$LOCK/' "$APPLY" | grep -c . || true)" "0"

G1="$WORK/g1.json"; mk_settings_empty "$G1"
apply "$G1" "$APLUG" empty >/dev/null
mkdir "$G1.cc-statusline.lock"
drift "$G1"
check "G 보유 중이면 즉시 포기하고 대기하지 않는다" "$(apply "$G1" "$APLUG" ours)" "30"
check "G6 (행동) 락 디렉터리 안이 비어 있다" "$(ls -A "$G1.cc-statusline.lock" | grep -c . || true)" "0"
check "G11 probe 는 자기가 잡은 적 없는 락을 지우지 않는다 — 먼저 probe" "$(probe "$G1" "$APLUG")" "2"
check "G11 probe 뒤에도 남의 락이 살아 있다" "$([ -d "$G1.cc-statusline.lock" ] && printf y || printf n)" "y"

# H3 rides the same fixture: five minutes older is the stale threshold, and a
# bare `rmdir` is the whole reclaim.
fx_age_file "$G1.cc-statusline.lock" 400
check "H3 5분 넘은 스테일 락은 회수되지만 이번 세션은 포기한다" "$(apply "$G1" "$APLUG" ours)" "30"
check "H3 회수된 락은 사라졌다" "$([ -d "$G1.cc-statusline.lock" ] && printf y || printf n)" "n"
check "H3 회수 다음 실행은 정상 진행한다" "$(apply "$G1" "$APLUG" ours)" "11"

# G7/G7b. The verify run is the first install's, and only the first install's.
mk_fake_plugin "$WORK/p-2nl" 'LINE ONE\nLINE TWO\n'
G7="$WORK/g7.json"; mk_settings_ours "$G7"
check "G7 재지정 경로는 verify 를 건너뛴다" "$(apply "$G7" "$WORK/p-2nl" ours)" "11"
check "G7 재지정 뒤 락이 정상 해제됐다" "$([ -d "$G7.cc-statusline.lock" ] && printf y || printf n)" "n"
G7B="$WORK/g7b.json"; mk_settings_empty "$G7B"
check "G7b EMPTY 경로는 verify 를 수행한다" "$(apply "$G7B" "$WORK/p-2nl" empty)" "40"

# G8. The poll cap moved from three seconds to one, and a status line that takes
# longer than a second has already failed. The slow status line sleeps 1200 s,
# so an installer that waits for it instead of capping the poll is caught by the
# shared wait ceiling, never by a short sleep running out first; which cap ended
# it is read from the installer's own reason line, not from a clock. The stub
# records its pid and `exec`s the sleep, so the process the installer kills is
# the sleep itself, and the pid is on the reap list in case it is not.
mkdir -p "$WORK/p-slow/orchestrator"
cp "$CMDLIB" "$WORK/p-slow/orchestrator/"
printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf %%s "$$" > %s\nexec sleep 1200\n' "'$WORK/g8-stub.pid'" \
  > "$WORK/p-slow/orchestrator/statusline.sh"
chmod +x "$WORK/p-slow/orchestrator/statusline.sh"
G8="$WORK/g8.json"; mk_settings_empty "$G8"
_g8_gone() { ! kill -0 "$1" 2>/dev/null; }
bash "$APPLY" --apply --settings "$G8" --plugin-dir "$WORK/p-slow" --require-state empty >/dev/null 2>"$WORK/g8.err" &
g8_pid=$!
FX_PIDS="${FX_PIDS:-}$g8_pid "
if wait_until _g8_gone "$g8_pid"; then
  g8_rc=0; wait "$g8_pid" || g8_rc=$?
else
  kill "$g8_pid" 2>/dev/null; wait "$g8_pid" 2>/dev/null; g8_rc=상한
fi
[ -s "$WORK/g8-stub.pid" ] && FX_PIDS="${FX_PIDS:-}$(cat "$WORK/g8-stub.pid") "
check "G8 느린 상태줄은 verify 에서 실패한다" "$g8_rc" "40"
check "G8 폴링 상한이 1초다: 1초를 넘겨 실패했다고 말한다" \
  "$(grep -c '^검증 실패: 1초를 넘겼습니다$' "$WORK/g8.err" || true)" "1"

# G9/G9b. THE WORK DIRECTORY IS CREATED ONLY AFTER THE LOCK ATTEMPT RESOLVES.
# G9b is what fixes the decision: an early `mktemp -d` with a trap passes G9 and
# fails here, because SIGKILL does not run traps.
#
# EACH OF G9, G9b AND G10 COUNTS IN A `TMPDIR` OF ITS OWN. The shared `$TMPDIR`
# also holds the work directories of other suites running on the host, so a
# count there taken before and after moves with them. The runs here get an
# empty directory under `$WORK` as `TMPDIR`, and what is left in it afterwards
# must be nothing. That only reads the installer's work directory if the
# installer makes it under `$TMPDIR`, so the line that makes it is pinned here.
if grep -qF 'mktemp -d "${TMPDIR:-/tmp}/cc-apply-statusline.XXXXXX"' "$APPLY"; then
  ok "G9 전제 — 적용 스크립트가 작업 디렉터리를 TMPDIR 아래에 만든다"
else
  bad "G9 전제 — 적용 스크립트가 작업 디렉터리를 TMPDIR 아래에 만든다" "'$APPLY' 에 mktemp -d \"\${TMPDIR:-/tmp}/cc-apply-statusline.XXXXXX\" 줄이 없다"
fi
G9T="$WORK/g9-tmp"; G9BT="$WORK/g9b-tmp"; G10T="$WORK/g10-tmp"
mkdir -p "$G9T" "$G9BT" "$G10T"
G9="$WORK/g9.json"; mk_settings_empty "$G9"; mkdir "$G9.cc-statusline.lock"
i=0
while [ "$i" -lt 20 ]; do
  TMPDIR="$G9T" apply "$G9" "$APLUG" empty >/dev/null
  i=$((i + 1))
done
check "G9 경합 20회 뒤 이 단언의 TMPDIR 에 임시 디렉터리가 없다" "$(nglob "$G9T"/cc-apply-statusline.*)" "0"
check "G9 미리 만들어 둔 락이 살아 있다" "$([ -d "$G9.cc-statusline.lock" ] && printf y || printf n)" "y"
i=0
while [ "$i" -lt 10 ]; do
  TMPDIR="$G9BT" bash "$APPLY" --apply --settings "$G9" --plugin-dir "$APLUG" --require-state empty >/dev/null 2>/dev/null &
  kp=$!
  kill -9 "$kp" 2>/dev/null
  wait "$kp" 2>/dev/null
  i=$((i + 1))
done
check "G9b trap 이 돌기 전 SIGKILL 에도 이 단언의 TMPDIR 에 임시 디렉터리가 없다" "$(nglob "$G9BT"/cc-apply-statusline.*)" "0"
rmdir "$G9.cc-statusline.lock"

# G10/G12. THE SAME EIGHT TERMINALS, TWO DIFFERENT COLUMNS. G10 reads the work
# directory under `$TMPDIR`; G12 reads the temporary files beside the settings
# file. The compare-and-swap loss must be in the list: it is the only terminal
# that ends with `$T` in existence, so it is the one place the trap's `rm -f`
# does any work.
drive_terminal() {
  # drive_terminal <name> <settings> — drive one of the eight terminals that end
  # with a work directory in existence.
  local name="$1" s="$2"
  case "$name" in
    probe)        probe "$s" "$APLUG" >/dev/null ;;
    foreign)      mk_settings "$s";       apply "$s" "$APLUG" empty >/dev/null ;;
    requirestate) mk_settings_empty "$s"; apply "$s" "$APLUG" ours >/dev/null ;;
    verifyfail)   mk_settings_empty "$s"; apply "$s" "$WORK/p-2nl" empty >/dev/null ;;
    renderfail)   printf '{ this is not json' > "$s"; apply "$s" "$APLUG" empty >/dev/null ;;
    caslost)      cas_race "$s" ;;
    converged)    mk_settings_empty "$s"; apply "$s" "$APLUG" empty >/dev/null
                  apply "$s" "$APLUG" ours >/dev/null ;;
    success)      mk_settings_empty "$s"; apply "$s" "$APLUG" empty >/dev/null ;;
  esac
}

cas_race() {
  # cas_race <settings> — lose the compare-and-swap deterministically. The first
  # install polls its verify run, and that poll is the window: the file is
  # rewritten while the installer is inside it, so the compare finds a different
  # file than the snapshot and nothing is written. The verify stub leaves a
  # sentinel and then holds until the rewrite is done, and the rewrite waits
  # for that sentinel rather than a fixed delay: the snapshot precedes the
  # verify run, so the sentinel proves the snapshot is already taken, and the
  # release file proves the rewrite landed before the verify run answered,
  # however loaded the machine is.
  local s="$1" started="$WORK/p-half/verify-started" release="$WORK/p-half/verify-release"
  mk_settings_empty "$s"
  mkdir -p "$WORK/p-half/orchestrator"
  cp "$CMDLIB" "$WORK/p-half/orchestrator/"
  rm -f "$started" "$release"
  printf '#!/usr/bin/env bash\ncat >/dev/null\n: > "%s"\nwhile [ ! -e "%s" ]; do sleep 0.05; done\nprintf ONE-LINE\n' \
    "$started" "$release" > "$WORK/p-half/orchestrator/statusline.sh"
  chmod +x "$WORK/p-half/orchestrator/statusline.sh"
  bash "$APPLY" --apply --settings "$s" --plugin-dir "$WORK/p-half" --require-state empty >/dev/null 2>/dev/null &
  local ap=$!
  wait_until test -e "$started"
  jq '.theme = "moved-under-the-installer"' "$s" > "$s.race" 2>/dev/null && mv "$s.race" "$s"
  : > "$release"
  wait "$ap"
  CAS_RC=$?
}

CAS_RC=0
cas_race "$WORK/cas-probe.json"
check "G10/G12 전제 — 전체 파일 CAS 패배를 결정적으로 몬다" "$CAS_RC" "31"

for term in probe foreign requirestate verifyfail renderfail caslost converged success; do
  tf="$WORK/g10-$term.json"
  [ "$term" = probe ] && mk_settings_empty "$tf"
  ( TMPDIR="$G10T"; export TMPDIR; drive_terminal "$term" "$tf" )
  check "G10 종단 $term — 이 단언의 TMPDIR 에 작업 디렉터리가 없다" \
    "$(nglob "$G10T"/cc-apply-statusline.*)" "0"
  check "G12 종단 $term — 설정 디렉터리의 임시 파일 수가 실행 전후로 같다" \
    "$(nglob "$tf".cc-statusline.tmp.* "$tf".cc-statusline.bak-tmp.*)" "0"
done

# ---------------------------------------------------------------------------
# H — the atomic write
# ---------------------------------------------------------------------------
if grep -qF 'T=$(mktemp "$SETTINGS.cc-statusline.tmp.XXXXXX")' "$APPLY"; then
  ok "H1 임시 파일이 대상과 같은 디렉터리에서 만들어진다 (구조)"
else
  bad "H1 임시 파일 위치" "다른 파일시스템에서는 mv 가 복사-삭제로 degrade 한다"
fi

# H2. Killed mid-apply, the settings file is one of the two whole states and
# never a third.
H2="$WORK/h2.json"; mk_settings_empty "$H2"
H2_ORIG=$(sha_of "$H2")
apply "$H2" "$APLUG" empty >/dev/null
H2_DONE=$(sha_of "$H2")
h2_bad=0
i=0
while [ "$i" -lt 15 ]; do
  f="$WORK/h2-$i.json"; mk_settings_empty "$f"
  bash "$APPLY" --apply --settings "$f" --plugin-dir "$APLUG" --require-state empty >/dev/null 2>/dev/null &
  kp=$!
  kill -9 "$kp" 2>/dev/null
  wait "$kp" 2>/dev/null
  s=$(sha_of "$f")
  if [ "$s" != "$H2_ORIG" ] && [ "$s" != "$H2_DONE" ]; then
    h2_bad=$((h2_bad + 1))
  fi
  i=$((i + 1))
done
check "H2 적용 도중 SIGKILL — 원본이 온전하거나 완전히 쓰였거나 둘 중 하나다" "$h2_bad" "0"

# H4. BOTH CALLERS SOURCE ONE FILE. A private copy in either of them is the
# failure this design exists to remove, and it is invisible until the two
# recognisers disagree.
check "H4 설치기가 공유 파일을 소스한다" \
  "$(grep -E '^[^#]*(^|[[:space:]&;])\. "\$SL_CMD_LIB"' "$APPLY" | grep -c . || true)" "1"
if [ -f "$HOOK" ]; then
  check "H4 훅도 같은 공유 파일을 소스한다" \
    "$(grep -c 'statusline-command\.sh' "$HOOK" || true)" "1"
else
  bad "H4 훅의 소싱" "$HOOK 이 없다"
fi

# H5. BSD `mv -n` answers rc 0 whether it moved the file or refused to, which
# loses the whole distinction the create path's compare-and-swap is made of.
#
# COMMENT LINES ARE EXCLUDED FROM THE SECOND HALF, because the reason `ln` is
# there is worth writing down next to it and naming the rejected form is how you
# write it down. A check that forbids the spelling everywhere makes the file
# choose between being correct and saying why, and it is not the spelling that
# is dangerous — it is the call.
H5_MVN=$(grep -vE '^[[:space:]]*#' "$APPLY" | grep -cF 'mv -n' || true)
if grep -qE '^[[:space:]]*if ! ln "\$T" "\$SETTINGS"' "$APPLY" && [ "$H5_MVN" = "0" ]; then
  ok "H5 생성 경로가 mv -n 이 아니라 ln 이다 (구조)"
else
  bad "H5 생성 경로의 CAS" "mv -n 은 이미 있는 대상에 rc 0 을 낸다"
fi

# H6. The three-line publication is what makes a slot's replacement atomic; a
# direct `cp` onto a slot has no such property and is invisible until a copy is
# interrupted.
check "H6 (구조) 백업 슬롯을 직접 겨냥한 cp 가 0 건이다" \
  "$(grep -E 'cp[^\n]*"\$SETTINGS\.(orig|prev)"' "$APPLY" | grep -c . || true)" "0"
if grep -qF 'TB=$(mktemp "$SETTINGS.cc-statusline.bak-tmp.XXXXXX")' "$APPLY" \
   && grep -qF 'cp "$WORK/pre" "$TB"' "$APPLY" \
   && grep -qF 'mv "$TB" "$slot"' "$APPLY"; then
  ok "H6 (구조) 슬롯 발행이 mktemp→cp→mv 세 줄 형태다"
else
  bad "H6 슬롯 발행 형태" "임시 파일을 거치지 않으면 파일시스템 경계에서 원자성이 사라진다"
fi

# H7. Each slot is old bytes or new bytes, never something in between.
H7="$WORK/h7.json"; mk_settings_empty "$H7"
apply "$H7" "$APLUG" empty >/dev/null
h7_orig_sha=$(sha_of "$H7.orig")
h7_bad=0
i=0
while [ "$i" -lt 15 ]; do
  drift "$H7"
  h7_prev_before=$(sha_of "$H7.prev")
  h7_expect_new=$(sha_of "$H7")
  bash "$APPLY" --apply --settings "$H7" --plugin-dir "$APLUG" --require-state ours >/dev/null 2>/dev/null &
  kp=$!
  kill -9 "$kp" 2>/dev/null
  wait "$kp" 2>/dev/null
  s=$(sha_of "$H7.prev")
  if [ "$s" != "$h7_prev_before" ] && [ "$s" != "$h7_expect_new" ]; then
    h7_bad=$((h7_bad + 1))
  fi
  i=$((i + 1))
done
check "H7 슬롯 발행 중 SIGKILL — 슬롯이 옛 바이트거나 새 바이트다" "$h7_bad" "0"
check "H7 첫 쓰기 스냅숏은 그 사이에도 바뀌지 않는다" "$(sha_of "$H7.orig")" "$h7_orig_sha"
rmdir "$H7.cc-statusline.lock" 2>/dev/null
rm -f "$H7".cc-statusline.tmp.* "$H7".cc-statusline.bak-tmp.* 2>/dev/null

# ---------------------------------------------------------------------------
# I — the pre-commit verify
#
# THE HEAD ASSERTION IS mtime, NOT BYTES. A byte comparison cannot separate
# "never written" from "written and put back", so it is green under both orders
# and cannot falsify the one this design chose.
# ---------------------------------------------------------------------------
mk_fake_plugin "$WORK/p-empty" ''

I1="$WORK/i1.json"; mk_settings_empty "$I1"
apply "$I1" "$APLUG" empty >/dev/null
i1_orig_sha=$(sha_of "$I1.orig"); i1_orig_m=$(mtime_of "$I1.orig")
i1_prev_sha=$(sha_of "$I1.prev"); i1_prev_m=$(mtime_of "$I1.prev")
i1_set_sha=$(sha_of "$I1");       i1_set_m=$(mtime_of "$I1")
fx_age_file "$I1.orig" 5; fx_age_file "$I1.prev" 5; fx_age_file "$I1" 5
i1_orig_m=$(mtime_of "$I1.orig"); i1_prev_m=$(mtime_of "$I1.prev"); i1_set_m=$(mtime_of "$I1")
# Make the next run a first install again on a machine that already has slots.
jq 'del(.statusLine)' "$I1" > "$I1.t" && mv "$I1.t" "$I1"
fx_age_file "$I1" 5
i1_set_sha=$(sha_of "$I1"); i1_set_m=$(mtime_of "$I1")
check "I1 사전 verify 실패 실행" "$(apply "$I1" "$WORK/p-empty" empty)" "40"
check "I1 앞선 성공이 만든 .orig 이 바이트로 건드려지지 않는다" "$(sha_of "$I1.orig")" "$i1_orig_sha"
check "I1 앞선 성공이 만든 .orig 이 mtime 으로도 건드려지지 않는다" "$(mtime_of "$I1.orig")" "$i1_orig_m"
check "I1b .prev 는 사전 verify 실패 실행에서 갱신되지 않는다 (음성)" "$(mtime_of "$I1.prev")" "$i1_prev_m"
check "I1b .prev 의 바이트도 그대로다 (음성)" "$(sha_of "$I1.prev")" "$i1_prev_sha"
check "I2b 교체 경로 — 설정 파일의 바이트가 그대로다" "$(sha_of "$I1")" "$i1_set_sha"
check "I2b 교체 경로 — 설정 파일의 mtime 도 그대로다" "$(mtime_of "$I1")" "$i1_set_m"

# I1b's POSITIVE half. Without it an implementation that never updates `.prev`
# at all passes the negative one.
check "I1b 실쓰기가 있었던 실행에서는 .prev 가 갱신된다 (양성)" "$(apply "$I1" "$APLUG" empty)" "10"
differ "I1b 실쓰기 뒤 .prev 의 mtime 이 실제로 움직였다" "$(mtime_of "$I1.prev")" "$i1_prev_m"

# I2b's create half: a failing verify leaves NO settings file behind.
I2="$WORK/i2nested/settings.json"
check "I2b 생성 경로 — 사전 verify 실패" "$(apply "$I2" "$WORK/p-empty" empty)" "40"
check "I2b 생성 경로 — 설정 파일이 만들어지지 않았다" "$([ -e "$I2" ] && printf y || printf n)" "n"
check "I2b 생성 경로 — 소유 비트도 생기지 않았다" "$([ -e "$I2.cc-statusline-owned" ] && printf y || printf n)" "n"

# I1c. A publication that fails leaves the slot at its old bytes, which a direct
# copy onto the slot cannot promise.
I1C="$WORK/i1c.json"; mk_settings_empty "$I1C"
apply "$I1C" "$APLUG" empty >/dev/null
i1c_prev=$(sha_of "$I1C.prev")
drift "$I1C"
chmod 500 "$WORK" 2>/dev/null
apply "$I1C" "$APLUG" ours >/dev/null
chmod 700 "$WORK" 2>/dev/null
check "I1c 발행이 실패해도 슬롯이 옛 바이트로 남는다" "$(sha_of "$I1C.prev")" "$i1c_prev"

# I3. THE TWO WRITERS POINT IN OPPOSITE DIRECTIONS, and that is the whole case.
# The marker is never written by the installer — not on failure and not on
# success, or an implementation that kept the marker step on the success path
# would pass. The ownership bit is the mirror image: absent on a failed verify,
# a park and a lost compare-and-swap, and PRESENT on rc 0, 10 and 11.
check "I3 (구조) 설치기 안에 마커 줄을 쓰는 자리가 0 건이다" \
  "$(grep -E '\.cc-statusline"' "$APPLY" | grep -c . || true)" "0"
I3="$WORK/i3.json"; mk_settings_empty "$I3"
apply "$I3" "$WORK/p-empty" empty >/dev/null
check "I3 사전 verify 실패 — 마커가 없다" "$([ -e "$I3.cc-statusline" ] && printf y || printf n)" "n"
check "I3 사전 verify 실패 — 소유 비트도 없다" "$([ -e "$I3.cc-statusline-owned" ] && printf y || printf n)" "n"
apply "$I3" "$APLUG" empty >/dev/null
check "I3 성공 경로 — 설치기는 마커를 만들지 않는다" "$([ -e "$I3.cc-statusline" ] && printf y || printf n)" "n"
check "I3 성공 경로(rc 10) — 소유 비트는 만든다" "$([ -e "$I3.cc-statusline-owned" ] && printf y || printf n)" "y"
I3B="$WORK/i3b.json"; mk_settings_ours "$I3B"
apply "$I3B" "$APLUG" ours >/dev/null
check "I3 rc 11 — 소유 비트를 만든다" "$([ -e "$I3B.cc-statusline-owned" ] && printf y || printf n)" "y"
rm -f "$I3B.cc-statusline-owned"
apply "$I3B" "$APLUG" ours >/dev/null
check "I3 rc 0(수렴) — 소유 비트를 만든다" "$([ -e "$I3B.cc-statusline-owned" ] && printf y || printf n)" "y"
I3C="$WORK/i3c.json"
cas_race "$I3C"
check "I3 CAS 패배 — 소유 비트를 만들지 않는다" "$([ -e "$I3C.cc-statusline-owned" ] && printf y || printf n)" "n"

# ---------------------------------------------------------------------------
# J — the install history
# ---------------------------------------------------------------------------
# J2. Adoption: a machine whose status line is already ours but which has no
# history — the entire installed base at the moment this ships.
J2="$WORK/j2.json"; mk_settings_ours "$J2"
check "J2 이력 없는 ours — 채택하며 재지정한다" "$(apply "$J2" "$APLUG" ours)" "11"
check "J2 채택이 소유 비트를 만든다" "$([ -e "$J2.cc-statusline-owned" ] && printf y || printf n)" "y"

# J2b. The end state is reached by walking the real order, not by writing it.
J2B="$WORK/j2b.json"; mk_settings_empty "$J2B"
apply "$J2B" "$APLUG" empty >/dev/null
jq 'del(.statusLine)' "$J2B" > "$J2B.t" && mv "$J2B.t" "$J2B"
check "J2b 채택 후 사용자가 지우면 최초 설치로 분류되지 않는다" "$(apply "$J2B" "$APLUG" empty)" "10"
check "J2b 그 판정은 훅이 짧게 끊어야 하는 자리다 — 비트가 남아 있다" \
  "$([ -e "$J2B.cc-statusline-owned" ] && printf y || printf n)" "y"

# J7. Two settings files, two histories. A single global marker fails here.
J7A="$WORK/j7a.json"; J7B="$WORK/j7b.json"
mk_settings_empty "$J7A"; mk_settings_empty "$J7B"
apply "$J7A" "$APLUG" empty >/dev/null
check "J7 이력이 설정 파일 경로별로 독립이다 — 다른 파일에는 비트가 없다" \
  "$([ -e "$J7B.cc-statusline-owned" ] && printf y || printf n)" "n"
check "J7 다른 파일도 스스로 최초 설치가 된다" "$(apply "$J7B" "$APLUG" empty)" "10"

# J8. Not making the bit and not writing the marker line are different acts on
# different files; the hook writes the line even here, and without it a machine
# with a broken status line pays the poll on every startup forever.
J8="$WORK/j8.json"; mk_settings_empty "$J8"; j8_sha=$(sha_of "$J8")
fx_age_file "$J8" 5; j8_m=$(mtime_of "$J8")
check "J8 사전 verify 실패 — rc 40" "$(apply "$J8" "$WORK/p-empty" empty)" "40"
check "J8 사전 verify 실패 — 소유 비트를 만들지 않는다" "$([ -e "$J8.cc-statusline-owned" ] && printf y || printf n)" "n"
check "J8 사전 verify 실패 — 바이트가 그대로다" "$(sha_of "$J8")" "$j8_sha"
check "J8 사전 verify 실패 — mtime 도 그대로다" "$(mtime_of "$J8")" "$j8_m"

# J9. FOUR LEGS. The behavioural one walks the real order; the two structural
# ones are where monotonicity actually hangs; the byte one is taken at EVERY
# step, because an end-state reading passes an implementation that deletes the
# bit and makes it again.
J9="$WORK/j9.json"; mk_settings_empty "$J9"
j9_steps_ok=1
apply "$J9" "$APLUG" empty >/dev/null
[ -e "$J9.cc-statusline-owned" ] && [ ! -s "$J9.cc-statusline-owned" ] || j9_steps_ok=0
jq '.statusLine.command = "printf '"'"'SOMEBODY-ELSE'"'"'"' "$J9" > "$J9.t" && mv "$J9.t" "$J9"
apply "$J9" "$APLUG" ours >/dev/null
[ -e "$J9.cc-statusline-owned" ] && [ ! -s "$J9.cc-statusline-owned" ] || j9_steps_ok=0
jq 'del(.statusLine)' "$J9" > "$J9.t" && mv "$J9.t" "$J9"
j9_last=$(apply "$J9" "$APLUG" empty)
[ -e "$J9.cc-statusline-owned" ] && [ ! -s "$J9.cc-statusline-owned" ] || j9_steps_ok=0
check "J9 (1) 설치 → park → 삭제 순서를 실제로 몬다" "$j9_last" "10"
check "J9 (4) 각 단계 뒤에 소유 비트가 존재하고 크기가 0 이다" "$j9_steps_ok" "1"
check "J9 (2) 트리 전체에서 …-owned 에 가해지는 연산이 만들기 하나뿐이다" \
  "$(grep -rE '(rm|unlink|mv|>)[^\n]*cc-statusline-owned' "$repo_root/plugins" "$repo_root/scripts" 2>/dev/null | grep -v ':[[:space:]]*#' | grep -vc 'cc-statusline-owned" \]' || true)" "1"
check "J9 (3) 마커 줄을 쓰는 자리가 apply-statusline.sh 안에 0 건이다" \
  "$(grep -E 'cc-statusline"' "$APPLY" | grep -c . || true)" "0"

# J10. Five parks in a row after an install leave the bit exactly as it was.
J10="$WORK/j10.json"; mk_settings_empty "$J10"
apply "$J10" "$APLUG" empty >/dev/null
j10_m=$(mtime_of "$J10.cc-statusline-owned")
jq '.statusLine.command = "printf '"'"'SOMEBODY-ELSE'"'"'"' "$J10" > "$J10.t" && mv "$J10.t" "$J10"
i=0
while [ "$i" -lt 5 ]; do
  apply "$J10" "$APLUG" empty >/dev/null
  i=$((i + 1))
done
check "J10 설치 뒤 park 를 다섯 번 몰아도 소유 비트가 그대로다" "$(mtime_of "$J10.cc-statusline-owned")" "$j10_m"

# J12. SET EQUALITY, NOT CONTAINMENT. "everything observed is inside the
# vocabulary" is true of an implementation that only ever produces three of the
# verdicts, so a subset check stays green on exactly the regression this case
# exists to catch. Requiring equality turns an unreachable verdict into a
# failure, and it makes visible WHICH verdicts no scenario can reach.
#
# TWO OF THEM CANNOT BE REACHED END TO END, AND THAT IS A FINDING RATHER THAN A
# GAP. `reason=require-state` needs the value to change between the hook's
# classification and the installer's snapshot, which is a race and not a
# scenario; `reason=plugin-dir` needs the installer to receive a trailing slash,
# which the hook normalises away before it ever calls. Both are driven at the
# installer instead, and their names are then taken from the hook's own mapping
# rather than typed here — so the two halves cannot drift.
VERDICT_BEGIN='# >>> cc-statusline verdict region begin'
VERDICT_END='# <<< cc-statusline verdict region end'
VERDICT_REGION="$WORK/verdict-region.sh"
awk -v b="$VERDICT_BEGIN" -v e="$VERDICT_END" \
  '$0 == b {inr = 1; next} $0 == e {inr = 0} inr {print}' "$HOOK" > "$VERDICT_REGION" 2>/dev/null

if [ ! -s "$VERDICT_REGION" ]; then
  bad "J12 판정 어휘" "$HOOK 에서 판정 조립 영역을 뽑을 수 없다 (마커 주석 부재)"
else
  j12_dir="$WORK/j12"
  mkdir -p "$j12_dir"
  j12_obs_v="$WORK/j12-verdicts"
  j12_obs_r="$WORK/j12-reasons"
  : > "$j12_obs_v"; : > "$j12_obs_r"

  j12_run() {
    # j12_run <tag> <plugin-dir> — one startup of the hook against its own
    # configuration directory, then the marker it left.
    # THE DIRECTORY IS BUILT ON THE LINE AFTER THE DECLARATION. `local` is a
    # command, so every one of its arguments is expanded before it runs — a
    # `cfg="$j12_dir/$tag"` in the same statement reads whatever `tag` held
    # OUTSIDE this function, and this suite has such a global. Every scenario
    # then drives the hook against one shared directory and the verdicts collapse
    # to whatever that directory happens to be in.
    local tag="$1" plug="$2" mk cfg
    cfg="$j12_dir/$tag"
    CLAUDE_CONFIG_DIR="$cfg" bash "$HOOK" --plugin-dir "$plug" >/dev/null 2>/dev/null
    mk="$cfg/settings.json.cc-statusline"
    [ -f "$mk" ] || return 1
    sed -e 's/.*|verdict=//' -e 's/|.*//' "$mk" >> "$j12_obs_v"
    sed -e 's/.*|reason=//' -e 's/|.*//' "$mk" | sed 's/^$/-/' >> "$j12_obs_r"
    return 0
  }

  j12_new() { mkdir -p "$j12_dir/$1"; mk_settings_empty "$j12_dir/$1/settings.json"; }

  # THE MARKER IS CLEARED BETWEEN THESE RUNS ON PURPOSE. Left in place the front
  # gate skips the whole slow path — correctly, that is the design — and the
  # marker still holds the PREVIOUS verdict, so a scenario meant to produce a new
  # one silently re-reads the old one. Removing it is what forces the decision to
  # be taken again; the ownership bit is what separates the two verdicts.
  j12_new installed;  j12_run installed "$APLUG"
  rm -f "$j12_dir/installed/settings.json.cc-statusline"
  j12_run installed "$APLUG"                                  # converged
  rm -f "$j12_dir/installed/settings.json.cc-statusline-owned"
  rm -f "$j12_dir/installed/settings.json.cc-statusline"
  j12_run installed "$APLUG"                                  # adopted

  mkdir -p "$j12_dir/adoptrepoint"
  mk_settings_ours "$j12_dir/adoptrepoint/settings.json"
  j12_run adoptrepoint "$APLUG"                               # adopt-repoint

  j12_new driftrepair; j12_run driftrepair "$APLUG"
  drift "$j12_dir/driftrepair/settings.json"
  rm -f "$j12_dir/driftrepair/settings.json.cc-statusline"
  j12_run driftrepair "$APLUG"                                # drift-repair

  j12_new deleted; j12_run deleted "$APLUG"
  jq 'del(.statusLine)' "$j12_dir/deleted/settings.json" > "$j12_dir/deleted/s.t" \
    && mv "$j12_dir/deleted/s.t" "$j12_dir/deleted/settings.json"
  rm -f "$j12_dir/deleted/settings.json.cc-statusline"
  j12_run deleted "$APLUG"                                    # deleted

  mkdir -p "$j12_dir/foreign"; mk_settings "$j12_dir/foreign/settings.json"
  j12_run foreign "$APLUG"                                    # park / foreign

  # THE PLUGIN TREE HAS TO EXIST FOR THE HOOK TO GET THAT FAR. A directory that
  # is not there has no shared grammar file either, so the hook stops at its own
  # source guard and never reaches the installer — and `sl-missing` would then be
  # a verdict no scenario produces. `b6-nobit` is the shape that separates the
  # two: everything present, the status line script without its executable bit.
  j12_new slmissing;  j12_run slmissing "$WORK/b6-nobit"
  j12_new guardreeval; j12_run guardreeval "$WORK/b6-reeval/plug\$d"
  j12_new verifyfail;  j12_run verifyfail "$WORK/p-empty"

  # A settings file managed through a symbolic link: the hook reaches the
  # installer, gets rc 27 back and names it — the source holds a writable value,
  # so nothing but the link can be what parks it.
  mkdir -p "$j12_dir/linked"
  mk_settings_empty "$j12_dir/linked/settings-src.json"
  ln -s "$j12_dir/linked/settings-src.json" "$j12_dir/linked/settings.json"
  j12_run linked "$APLUG"                                     # park / linked

  if [ -n "${WT_LINKED_PLUG:-}" ] && [ -x "${WT_LINKED_PLUG:-}/orchestrator/statusline.sh" ]; then
    j12_new worktree; j12_run worktree "$WT_LINKED_PLUG"
  else
    # The worktree verdict is driven at the installer and named through the
    # hook's own mapping, exactly like the two below.
    printf 'park\n' >> "$j12_obs_v"; printf 'worktree\n' >> "$j12_obs_r"
  fi

  j12_map() {
    # j12_map <rc> <had-bit> — the hook's own naming, applied to a return code
    # no hook-driven scenario can produce.
    ( set -uo pipefail; . "$VERDICT_REGION"; verdict_name "$1" "$2" ) 2>/dev/null
  }
  j12_rs="$WORK/j12-rs.json"; mk_settings_empty "$j12_rs"
  j12_rs_rc=$(apply "$j12_rs" "$APLUG" ours)
  check "J12 전제 — 설치기가 상태 불일치를 rc 21 로 낸다" "$j12_rs_rc" "21"
  j12_pd="$WORK/j12-pd.json"; mk_settings_empty "$j12_pd"
  j12_pd_rc=$(apply "$j12_pd" "$APLUG/" empty)
  check "J12 전제 — 설치기가 후행 슬래시를 rc 26 으로 낸다" "$j12_pd_rc" "26"
  for pair in "$j12_rs_rc" "$j12_pd_rc"; do
    m=$(j12_map "$pair" n)
    printf '%s\n' "${m%%|*}" >> "$j12_obs_v"
    printf '%s\n' "${m##*|}" >> "$j12_obs_r"
  done

  j12_seen_v=$(sort -u "$j12_obs_v" | tr '\n' ' ')
  j12_seen_r=$(sort -u "$j12_obs_r" | tr '\n' ' ')
  j12_want_v=$(printf '%s\n' adopt-repoint adopted converged deleted drift-repair installed park verify-failed | sort -u | tr '\n' ' ')
  j12_want_r=$(printf '%s\n' - foreign guard-reeval linked plugin-dir require-state sl-missing verify worktree | sort -u | tr '\n' ' ')
  check "J12 관측한 판정 이름의 집합이 닫힌 집합과 상등하다" "$j12_seen_v" "$j12_want_v"
  check "J12 관측한 사유 토큰의 집합이 닫힌 집합과 상등하다" "$j12_seen_r" "$j12_want_r"
fi

# ---------------------------------------------------------------------------
# K — broken input and the argument contract
# ---------------------------------------------------------------------------
K1="$WORK/k1.json"; printf '{ this is not json' > "$K1"; K1S=$(sha_of "$K1")
check "K1 깨진 JSON — 쓰기 전에 중단한다" "$(apply "$K1" "$APLUG" empty)" "1"
check "K1 깨진 JSON — 파일이 그대로다" "$(sha_of "$K1")" "$K1S"
check "K1 깨진 JSON — 락을 남기지 않는다" "$([ -d "$K1.cc-statusline.lock" ] && printf y || printf n)" "n"
check "K1 깨진 JSON — 백업도 만들지 않는다" "$(nglob "$K1".orig "$K1".prev)" "0"

# The interpreter is named absolutely: a PATH with nothing on it cannot resolve
# `bash` either, and a 127 from the lookup would look like the script's own
# verdict while proving nothing about it.
K2="$WORK/k2.json"; mk_settings_empty "$K2"; K2S=$(sha_of "$K2")
mkdir -p "$WORK/nojq"
PATH="$WORK/nojq" /bin/bash "$APPLY" --apply --settings "$K2" --plugin-dir "$APLUG" --require-state empty >/dev/null 2>/dev/null
check "K2 jq 부재 — 실패하고 아무것도 쓰지 않는다" "$?" "1"
check "K2 jq 부재 — 파일이 그대로다" "$(sha_of "$K2")" "$K2S"

# K3. THE TWO CODES BOTH MEAN FAILURE, so a loose "not zero" check passes the
# very implementation this leg exists to reject — the one that folds an unknown
# spelling into "mismatch" and has the hook remember it as a park.
K3="$WORK/k3.json"; mk_settings_empty "$K3"
k3_rc=$(apply "$K3" "$APLUG" ALREADY-OURS)
check "K3 어휘 밖 철자는 rc 1 이다" "$k3_rc" "1"
differ "K3 그리고 rc 21 이 아니다" "$k3_rc" "21"
k3b_rc=$(apply "$K3" "$APLUG" EMPTY)
check "K3 대문자 술어 이름도 rc 1 이다" "$k3b_rc" "1"
differ "K3 대문자 술어 이름도 rc 21 이 아니다" "$k3b_rc" "21"

bash "$APPLY" --apply --settings "$K3" --plugin-dir "$APLUG" >/dev/null 2>/dev/null
check "K4 --apply 를 필수 상태 인자 없이 부르면 오류다" "$?" "1"
bash "$APPLY" --probe --settings "$K3" --plugin-dir "$APLUG" --require-state empty >/dev/null 2>/dev/null
check "K5 probe 모드에 그 인자를 동반하면 오류다" "$?" "1"
bash "$APPLY" --apply --settings "relative/settings.json" --plugin-dir "$APLUG" --require-state empty >/dev/null 2>/dev/null
check "K --settings 가 상대경로면 오류다" "$?" "1"

# ---------------------------------------------------------------------------
# M — the guardless value is adopted, not parked
#
# The park predicate exists to avoid overwriting SOMEBODY ELSE'S status line,
# and a value that names our script is not somebody else's. The observability
# document guided exactly this shape of hand installation, which is where the
# population comes from.
# ---------------------------------------------------------------------------
M1="$WORK/m1.json"; mk_settings "$M1" "bash $OLDSL"
check "M1 무가드 맨 호출은 park 하지 않는다" "$(apply "$M1" "$APLUG" ours)" "11"
has "M1 가드 래퍼로 재지정된다" "$(cmd_of "$M1")" "[ -x \"$APLUG/orchestrator/statusline.sh\" ]"
has "M1 무가드 값을 채택하면 폴백이 true 다" "$(cmd_of "$M1")" "|| true"

m2_i=0
for v in "\"$OLDSL\"" "bash \"$OLDSL\"" "sh $OLDSL" "exec bash $OLDSL" "$OLDSL"; do
  m2_i=$((m2_i + 1))
  f="$WORK/m2-$m2_i.json"; mk_settings "$f" "$v"
  check "M2 무가드 변형 $m2_i — M1 과 같은 결과" "$(apply "$f" "$APLUG" ours)" "11"
  has "M2 무가드 변형 $m2_i — 폴백이 true" "$(cmd_of "$f")" "|| true"
done

M3="$WORK/m3.json"; mk_settings "$M3" "  bash $OLDSL  "
check "M3 앞뒤 공백·탭이 붙은 무가드 값도 같은 결과" "$(apply "$M3" "$APLUG" ours)" "11"

# M4. The residue is a guardless call of ours, so the fallback is EMPTIED rather
# than carried — a dead pointer riding behind a guard that is true is invisible.
M4="$WORK/m4.json"
mk_settings "$M4" "[ -x \"$OLDSL\" ] && exec bash \"$OLDSL\" || bash $OLDSL"
check "M4 나머지가 무가드 우리 값인 가드 래퍼 — 한 겹 벗겨진다" "$(apply "$M4" "$APLUG" ours)" "11"
check "M4 폴백이 비워진다 — 죽은 옛 포인터가 남지 않는다" "$(cmd_of "$M4" | grep -c "|| true$")" "1"
hasnt "M4 옛 경로가 명령에 남아 있지 않다" "$(cmd_of "$M4")" "$OLDSL"

# M5. The suffix is two segments, and this is the only case that holds it there.
# The harness documents `~/.claude/statusline.sh` as where a hand-written status
# line goes, so one segment would adopt and overwrite the user's own script.
M5="$WORK/m5.json"; mk_settings "$M5" "bash $WORK/home/.claude/statusline.sh"; M5S=$(sha_of "$M5")
check "M5 한 세그먼트 접미사는 우리 것이 아니다 — park" "$(apply "$M5" "$APLUG" ours)" "20"
check "M5 park — 파일이 바이트 동일" "$(sha_of "$M5")" "$M5S"

m6_i=0
for v in "bash $OLDSL | cat" "bash $OLDSL --flag" "bash $OLDSL && echo hi" "FOO=1 bash $OLDSL"; do
  m6_i=$((m6_i + 1))
  f="$WORK/m6-$m6_i.json"; mk_settings "$f" "$v"
  check "M6 장식이 붙은 무가드 값 $m6_i — park" "$(apply "$f" "$APLUG" ours)" "20"
done

m7_i=0
for v in "bash \$HOME/orchestrator/statusline.sh" "bash \`pwd\`/orchestrator/statusline.sh" "bash rel/orchestrator/statusline.sh"; do
  m7_i=$((m7_i + 1))
  f="$WORK/m7-$m7_i.json"; mk_settings "$f" "$v"
  check "M7 \$·백틱·상대경로가 든 값 $m7_i — park" "$(apply "$f" "$APLUG" ours)" "20"
done

# B10. The operators M6 surrounds with spaces, written without them. The value
# still starts with an absolute path and still ends in our suffix, so only the
# characters in between say it runs somebody else's program first — and adopting
# it would drop that program from the fallback for good.
b10_i=0
for v in "/usr/bin/true;$OLDSL" "/opt/a/bin/x|$OLDSL" "/opt/a&&$OLDSL" "/opt/setup.sh
$OLDSL"; do
  b10_i=$((b10_i + 1))
  f="$WORK/b10-$b10_i.json"; mk_settings "$f" "$v"; b10_sha=$(sha_of "$f")
  check "B10 공백 없는 연산자·줄바꿈으로 이은 값 $b10_i — park" "$(apply "$f" "$APLUG" ours)" "20"
  check "B10 park — 파일이 바이트 동일 $b10_i" "$(sha_of "$f")" "$b10_sha"
done

M8="$WORK/m8.json"; mk_settings "$M8" "bash $OLDSL"
apply "$M8" "$APLUG" ours >/dev/null
M8S=$(sha_of "$M8")
apply "$M8" "$APLUG" ours >/dev/null
check "M8 M1 적용 뒤 재적용이 바이트 동일" "$(sha_of "$M8")" "$M8S"

# M9. THE FILE CANNOT TELL THESE TWO APART. A park leaves the file alone and so
# does a converged apply, so M8's byte identity is satisfied by an
# implementation whose own output it then classifies as foreign — which would
# make the machine alternate between re-pointing and parking forever. The probe
# reports the verdict, and that is what separates them.
check "M9 M1 적용 결과물에 probe 를 돌리면 park(1) 가 아니라 수렴(0) 이다" "$(probe "$M8" "$APLUG")" "0"

# ---------------------------------------------------------------------------
# The settings file that does not exist yet
# ---------------------------------------------------------------------------
S6F="$WORK/nested/settings-new.json"
check "대상 파일 부재 — 사전 프로브는 2(진행)" "$(probe "$S6F" "$APLUG")" "2"
check "대상 파일 부재 — 최소 파일을 만든다" "$(apply "$S6F" "$APLUG" empty)" "10"
check "새로 만든 파일은 키 하나뿐이다" "$(jq -r '[keys[]] | join(",")' "$S6F")" "statusLine"
check "새로 만든 뒤 사후 프로브 — 0(수렴)" "$(probe "$S6F" "$APLUG")" "0"
check "생성 경로에는 백업이 없다" "$(nglob "$S6F".orig "$S6F".prev)" "0"

# ---------------------------------------------------------------------------
# The absolute paths that are still wrong, and the ones that only look wrong
# ---------------------------------------------------------------------------
SREF="$WORK/settings-reeval.json"; mk_settings "$SREF"
BREF=$(sha_of "$SREF")

# THE FOURTH NAME PINS THE STRATEGY, NOT A CHARACTER. The three before it are
# the characters a reader would enumerate, so a pre-evaluation rewritten as
# "reject `$`, `"` and a backtick" keeps all three of them red — and installs a
# dead status line for the fourth. Two backslashes pass such an enumeration
# untouched and still collapse to one at the render's second evaluation.
mkdir -p "$WORK/reeval"
for bad_name in 'plug$dollar' 'plug"quote' 'plug`tick`' 'plug\\double'; do
  bad_plug="$WORK/reeval/$bad_name"
  mkdir -p "$bad_plug/orchestrator"
  cp "$SL" "$LIVENESS" "$CMDLIB" "$bad_plug/orchestrator/"
  chmod +x "$bad_plug/orchestrator/statusline.sh"
  check "재평가에서 해석되는 문자가 든 절대경로 ($bad_name) — 쓰기 전에 park 한다" \
    "$(apply "$SREF" "$bad_plug" empty)" "25"
done
check "재평가로 park 한 네 경우 모두 파일을 건드리지 않았다" "$(sha_of "$SREF")" "$BREF"

reeval_ok_case() {
  # reeval_ok_case <tag> <label> <plugin-dir> — a path whose characters survive
  # the render's second evaluation. Two assertions, because a successful apply
  # is not evidence that the guard was true: on this fixture the fallback branch
  # emits the pre-apply literal and would pass a weaker reading. Comparing the
  # installed command's render against the live one separates the branches.
  local tag="$1" label="$2" dir="$3" sf
  mkdir -p "$dir/orchestrator"
  cp "$SL" "$LIVENESS" "$CMDLIB" "$dir/orchestrator/"
  chmod +x "$dir/orchestrator/statusline.sh"
  sf="$WORK/settings-reeval-$tag.json"; mk_settings_empty "$sf"
  check "$label — 적용이 성공한다" "$(apply "$sf" "$dir" empty)" "10"
  sl_restamp run-live 0 5 S1; pin_pair
  check "$label — 설치된 명령이 폴백이 아니라 그 스크립트를 부른다" \
    "$(fx_statusline_stdin sess-live | pinned sh -c "$(cmd_of "$sf")" | strip_clock)" \
    "$(pinned sl sess-live | strip_clock)"
}

# `$(printf ...)` is how the newline gets into the name at all — a literal one
# cannot be written into the word list above without ending it.
reeval_ok_case bs "백슬래시가 든 절대경로" "$WORK/reeval/plug\\back"
reeval_ok_case nl "개행이 든 절대경로" "$(printf '%s/reeval/plug\nnewline' "$WORK")"

# The space that made the installed `[` fail with too many arguments.
SPACED="$WORK/plugin with space"
mkdir -p "$SPACED/orchestrator"
cp "$SL" "$LIVENESS" "$CMDLIB" "$SPACED/orchestrator/"
chmod +x "$SPACED/orchestrator/statusline.sh"
S9F="$WORK/settings-spaced.json"; mk_settings_empty "$S9F"
check "공백이 든 절대경로 — 적용이 성공한다" "$(apply "$S9F" "$SPACED" empty)" "10"
sl_restamp run-live 0 5 S1; pin_pair
check "공백이 든 절대경로 — 설치된 명령이 폴백이 아니라 그 스크립트를 부른다" \
  "$(fx_statusline_stdin sess-live | pinned sh -c "$(cmd_of "$S9F")" | strip_clock)" \
  "$(pinned sl sess-live | strip_clock)"

# The throwaway worktree — the one shape that passes all three checks above and
# is gone seconds later. Its sibling assertion matters as much: an ordinary
# checkout must NOT park, and the two differ only in how git answers about them.
if command -v git >/dev/null 2>&1; then
  # EVERY PATH BELOW REACHES THE CHECKOUT THROUGH A SYMLINK, and the plugin
  # directory is a SUBDIRECTORY of it. Together those two are the shape
  # `--plugin-dir` actually has, and the only shape in which the two git answers
  # differ as strings while naming one directory.
  mkdir -p "$WORK/wt-real"
  ln -s "$WORK/wt-real" "$WORK/wt-via"
  WT_MAIN="$WORK/wt-via/main"
  WT_MAIN_PLUG="$WT_MAIN/plugins/cc-cmds"
  mkdir -p "$WT_MAIN_PLUG/orchestrator"
  cp "$SL" "$LIVENESS" "$CMDLIB" "$WT_MAIN_PLUG/orchestrator/"
  chmod +x "$WT_MAIN_PLUG/orchestrator/statusline.sh"
  (
    cd "$WT_MAIN" || exit 1
    git init -q .
    git add -A
    git -c user.email=fixture@example.invalid -c user.name=fixture commit -q -m fixture
    git worktree add -q --detach "$WORK/wt-via/linked" HEAD
  ) >/dev/null 2>&1
  WT_LINKED_PLUG="$WORK/wt-via/linked/plugins/cc-cmds"
  if [ -x "$WT_LINKED_PLUG/orchestrator/statusline.sh" ]; then
    S8F="$WORK/settings-wt.json"; mk_settings "$S8F"
    B8S=$(sha_of "$S8F")
    check "임시 워크트리를 가리키는 --plugin-dir — 쓰기 전에 park 한다" \
      "$(apply "$S8F" "$WT_LINKED_PLUG" empty)" "23"
    check "워크트리로 park — 파일을 건드리지 않았다" "$(sha_of "$S8F")" "$B8S"
    S8G="$WORK/settings-wt-main.json"; mk_settings_empty "$S8G"
    check "심링크를 경유한 본 체크아웃의 하위 디렉터리는 park 하지 않는다" \
      "$(apply "$S8G" "$WT_MAIN_PLUG" empty)" "10"
  else
    skip "임시 워크트리 park" "git worktree 를 만들 수 없다"
  fi
else
  skip "임시 워크트리 park" "git 이 없다"
fi

# ---------------------------------------------------------------------------
# 상태 루트 아래를 가리키는 --plugin-dir — 런의 고정 사본이다
# ---------------------------------------------------------------------------
# 고정 런의 apply 스테이지는 `--plugin-dir` 을 `GATE_DIR` 에서 파생하는데, hop 뒤의
# 그 값은 런 디렉터리 안 사본이다. 사본은 존재하고 스크립트를 담고 실행 비트도
# 서 있어 아래 모든 검사를 통과하지만, 리퍼가 런 디렉터리를 걷어 가는 순간 설치된
# 가드는 영구히 거짓이 된다 — 임시 워크트리 케이스와 같은 부류이고, 같은 자리에서
# 같은 방식으로 막아야 한다.
SLST="$WORK/xstate"
SLST_PLUG="$SLST/cc-cmds/run/R/plugin/cc-cmds"
mk_fake_plugin "$SLST_PLUG" 'SLST-LINE'
SSTF="$WORK/settings-state-root.json"
mk_settings_empty "$SSTF"
SST_BEFORE=$(shasum -a 256 "$SSTF" | cut -d' ' -f1)
sl_state_out=$(XDG_STATE_HOME="$SLST" bash "$APPLY" --apply --settings "$SSTF" \
  --plugin-dir "$SLST_PLUG" --require-state empty 2>&1)
check "상태 루트 아래를 가리키는 --plugin-dir — 쓰기 전에 park 한다" "$?" "1"
check "그때 설정 파일은 한 바이트도 바뀌지 않는다" \
  "$(shasum -a 256 "$SSTF" | cut -d' ' -f1)" "$SST_BEFORE"
case "$sl_state_out" in
  *'상태 루트'*) ok "문면이 상태 루트를 지목한다" ;;
  *) bad "문면이 상태 루트를 지목한다" "$sl_state_out" ;;
esac
# 음성 대조군 — 상태 루트를 다른 곳으로 옮기면 같은 디렉터리가 통과한다. 없으면
# 위 단언이 「그 경로는 원래 통과하지 않는다」와 구별되지 않는다.
mk_settings_empty "$SSTF"
XDG_STATE_HOME="$WORK/elsewhere" bash "$APPLY" --apply --settings "$SSTF" \
  --plugin-dir "$SLST_PLUG" --require-state empty >/dev/null 2>&1
check "음성 대조군 — 상태 루트 밖이면 같은 디렉터리가 설치된다" "$?" "10"

# ---------------------------------------------------------------------------
# DM1-DM7. Dormant screening — a finished run that cannot win is not judged
# ---------------------------------------------------------------------------
#
# NO OPERATING-SYSTEM SKIP. The screening leans on `find -L … -mmin` and
# `ls -1tL`, whose BSD and GNU builds could disagree on a boundary or an order,
# so these cases run on the macOS host and on the Linux CI shard alike.
#
# EVERY CLOCK IS STAMPED FROM ONE EPOCH, and each dormant run gets its own
# second: the dormant walk keeps going while clocks are equal, so a fixture made
# within one second would have every run judged and count nothing. `dm_stamp`
# sets an absolute time in one `utime`, so two files meant to share a second do.
DM_NOW=$(date -u +%s)
dm_stamp() {
  # dm_stamp <seconds-ago> <file>... — those files' mtimes set to DM_NOW minus it.
  perl -e 'my $t = shift; utime $t, $t, @ARGV or die "utime: $!";' "$((DM_NOW - $1))" "$@"
}
dm_run() {
  # dm_run <run-id> <term|aband|appr> <seconds-ago> — a quiet run with no pid,
  # no heartbeat, and its ledger (and `done`) that old: finished, abandoned, or
  # holding an open approval.
  fx_mkrun "$1"; fx_ledger_path
  case "$2" in
    term)  fx_segment S1 머지됨; fx_done ;;
    aband) fx_segment S1 실행중 ;;
    appr)  fx_segment S1 실행중; fx_approval A1 대기 ;;
  esac
  if [ -f "$FX_RUN_DIR/done" ]; then dm_stamp "$3" "$FX_LEDGER" "$FX_RUN_DIR/done"
  else dm_stamp "$3" "$FX_LEDGER"; fi
}
dm_live() {
  # dm_live <run-id> — a run with a stage that is up.
  fx_mkrun "$1"; fx_ledger_path; fx_segment S1 실행중; fx_stage_live S1; fx_heartbeat 0 5
}
# The run ids `cc_run_state` was called on, one per line, in call order.
dm_derived() { fx_statusline_stdin "$1" | CC_SL_TRACE=1 bash "$SL" 2>&1 >/dev/null | grep '^cc-sl-derive ' | sed 's/^cc-sl-derive //'; }
dm_count() { dm_derived "$1" | grep -c . ; }
dm_line() {
  local rc
  fx_statusline_stdin "$1" | bash "$SL" 2>/dev/null; rc=$?
  slcmp "$(fx_statusline_stdin "$1")"
  return "$rc"
}

# Thirty dormant finished runs, dm-t01 oldest and dm-t30 newest, two hours and
# more in the past, ten seconds apart.
dm_all=""
for k in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
  dm_run "dm-t$k" term $((7200 + (31 - 10#$k) * 10))
  dm_all="$dm_all dm-t$k"
done
# shellcheck disable=SC2086
set -- $dm_all

# DM1. A run in flight is the only one judged, whatever piles up behind it.
dm_live dm-live
fx_session_index sess-dm1-1 dm-t01 dm-live
fx_session_index sess-dm1-30 "$@" dm-live
check "DM1 진행 중 런 + 휴면 종단 1개 — 판정은 진행 중 런 하나" "$(dm_count sess-dm1-1)" "1"
check "DM1 진행 중 런 + 휴면 종단 30개 — 판정 수가 같다" "$(dm_count sess-dm1-30)" "1"
has "DM1 진행 중 런 + 휴면 종단 30개 — 진행 중 런을 고른다" "$(dm_line sess-dm1-30)" "⟳ dm-live"

# DM2. Runs that finished inside the window are judged, and only they: their
# number does not move with the dormant ones'.
for k in 1 2 3; do dm_run "dm-w$k" term 600; done
fx_session_index sess-dm2-1 dm-t01 dm-w1 dm-w2 dm-w3 dm-live
fx_session_index sess-dm2-30 "$@" dm-w1 dm-w2 dm-w3 dm-live
check "DM2 창 안의 끝난 런 3개 + 휴면 1개 — 판정 4줄" "$(dm_count sess-dm2-1)" "4"
check "DM2 창 안의 끝난 런 3개 + 휴면 30개 — 판정 4줄" "$(dm_count sess-dm2-30)" "4"
has "DM2 창 안의 끝난 런이 있어도 진행 중 런을 고른다" "$(dm_line sess-dm2-30)" "⟳ dm-live"

# DM3. A finished run whose `watch.pid` names a process that answers is not
# dormant — no fingerprint is read, so a reused pid costs a judgement and
# nothing else.
dm_run dm-p1 term 7000; fx_watch_pid live
fx_session_index sess-dm3-1 dm-t01 dm-p1 dm-live
fx_session_index sess-dm3-30 "$@" dm-p1 dm-live
check "DM3 응답하는 watch.pid 를 가진 끝난 런 — 판정 한 줄 증가(휴면 1개)" "$(dm_count sess-dm3-1)" "2"
check "DM3 응답하는 watch.pid 를 가진 끝난 런 — 판정 한 줄 증가(휴면 30개)" "$(dm_count sess-dm3-30)" "2"
has "DM3 그래도 진행 중 런을 고른다" "$(dm_line sess-dm3-30)" "⟳ dm-live"

# DM4. No run in flight: the dormant runs are walked newest first and the walk
# stops at the first one older than a finished run already in hand.
fx_session_index sess-dm4-30 "$@"
check "DM4 휴면 종단 30개 — 판정 1줄" "$(dm_count sess-dm4-30)" "1"
check "DM4 휴면 종단 30개 — 가장 최근 종단 런" "$(dm_line sess-dm4-30)" "✓ dm-t30 종료"

dm_run dm-a1 aband 4000; dm_run dm-a2 aband 4010
fx_session_index sess-dm4-ab dm-t29 dm-a1 dm-t30 dm-a2
check "DM4 최근 버려짐 2 + 더 오래된 종단 — 판정 3줄" "$(dm_count sess-dm4-ab)" "3"
check "DM4 최근 버려짐 2 + 더 오래된 종단 — 종단 런을 보인다" "$(dm_line sess-dm4-ab)" "✓ dm-t30 종료"

# Two finished runs on one second: both are judged, and the earlier index line
# wins as it does when every run is judged.
dm_run dm-sa term 5000; dm_run dm-sb term 7000
dm_stamp 5000 "$XDG_STATE_HOME/cc-cmds/run/dm-sa/fixture-ledger.md" "$XDG_STATE_HOME/cc-cmds/run/dm-sa/done" \
  "$XDG_STATE_HOME/cc-cmds/run/dm-sb/fixture-ledger.md" "$XDG_STATE_HOME/cc-cmds/run/dm-sb/done"
fx_session_index sess-dm4-tie dm-sb dm-t30 dm-sa
check "DM4 같은 초의 종단 둘 — 판정 2줄" "$(dm_count sess-dm4-tie)" "2"
check "DM4 같은 초의 종단 둘 — 색인에서 앞선 런" "$(dm_line sess-dm4-tie)" "✓ dm-sb 종료"

dm_run dm-q1 appr 4000
fx_session_index sess-dm4-q dm-t29 dm-q1 dm-t30
check "DM4 최근 휴면 승인대기 + 오래된 종단 — 판정 2줄" "$(dm_count sess-dm4-q)" "2"
check "DM4 최근 휴면 승인대기 + 오래된 종단 — 종단 런을 보인다" "$(dm_line sess-dm4-q)" "✓ dm-t30 종료"
fx_session_index sess-dm4-qonly dm-q1
check "DM4 휴면 승인대기 하나만 — 선별을 끈 출력과 같다" "$(dm_line sess-dm4-qonly)" \
  "$(fx_statusline_stdin sess-dm4-qonly | CC_SL_SCREEN=0 bash "$SL" 2>/dev/null)"

# A linked clock is read through the link. The link is new and its target is
# older than dm-t30, so `ls -t` without `-L` would walk it first and judge both.
dm_run dm-ln term 9000
mv "$FX_LEDGER" "$FX_RUN_DIR/target-ledger.md"; ln -s "$FX_RUN_DIR/target-ledger.md" "$FX_LEDGER"; rm -f "$FX_RUN_DIR/done"
fx_session_index sess-dm4-ln dm-ln dm-t30
check "DM4 링크된 원장 — 링크 대상의 시각으로 걷는다(판정 1줄)" "$(dm_count sess-dm4-ln)" "1"
check "DM4 링크된 원장 — 더 최근의 종단 런" "$(dm_line sess-dm4-ln)" "✓ dm-t30 종료"

# DM5. Screening boundaries. Each run is judged beside a run in flight (it is
# not dormant), and where its clock is older than the dormant finished run dm-x
# it still wins over it — a run screened out by mistake would lose there,
# because the walk would stop at dm-x before reaching it.
dm_run dm-x term 4000
dm_awake() {
  # dm_awake <label> <run-id> [want-line] — judged beside dm-live, and, given a
  # line, that line is what it shows beside dm-x alone.
  fx_session_index "sess-dm5-$2-live" "$2" dm-live
  case "$(dm_derived "sess-dm5-$2-live")" in
    *"$2"*) ok "DM5 $1 — 휴면이 아니다(판정된다)" ;;
    *) bad "DM5 $1 — 휴면이 아니다(판정된다)" "판정 줄에 $2 없음" ;;
  esac
  if [ -n "${3:-}" ]; then
    fx_session_index "sess-dm5-$2-x" dm-x "$2"
    has "DM5 $1 — 휴면 종단 런을 이긴다" "$(dm_line "sess-dm5-$2-x")" "$3"
  fi
}
dm_run dm-b1 appr 7200; fx_heartbeat 0 7200
dm_awake "창 밖 원장 + 신선한 심장박동 승인대기" dm-b1 "⏸ dm-b1"
dm_run dm-b2 aband 7200; fx_stage_live S1
dm_awake "창 밖 원장 + 응답하는 스테이지 pid" dm-b2 "⟳ dm-b2"
dm_run dm-b3 term 7200; printf '1\n' > "$FX_RUN_DIR/ends-on-done"; fx_shift_live
dm_awake "done + 살아 있는 shift.live(정산중)" dm-b3 "⟳ dm-b3 정산 중"
dm_run dm-b4 aband 0; dm_stamp -600 "$FX_LEDGER"
dm_awake "미래 시각 원장" dm-b4 "dm-b4"
dm_run dm-b5 aband 7200
wait_holder >/dev/null 2>&1 & dm_b5_pid=$!; FX_PIDS="${FX_PIDS:-}$dm_b5_pid "
printf '보유자=%s\n갱신=%s\n' "$dm_b5_pid" "$DM_NOW" > "$FX_RUN_DIR/S1.waiting"
dm_awake "살아 있는 보유자의 *.waiting" dm-b5 "⟳ dm-b5"
dm_run dm-b6 aband 1800
dm_awake "원장 30분 전(정지경고)" dm-b6 "⚠ dm-b6"
dm_run dm-b7 aband 3540
# 3540 seconds is the one age here that sits below a threshold it must not
# reach, and `DM_NOW` was read when this block began, so the ledger is stamped
# again from the present just before the renders that expect it inside
# `CC_SL_ABANDON`.
fx_age_file "$FX_LEDGER" 3540
dm_awake "원장 59분 전(CC_SL_ABANDON 안)" dm-b7 "⚠ dm-b7"
dm_run dm-b8 aband 1800
mv "$FX_LEDGER" "$FX_RUN_DIR/target-ledger.md"; ln -s "$FX_RUN_DIR/target-ledger.md" "$FX_LEDGER"
dm_stamp 1800 "$FX_RUN_DIR/target-ledger.md"
dm_awake "링크된 원장(대상 30분 전)" dm-b8 "⚠ dm-b8"
# Every other record that keeps a run going, each beside a ledger two hours old.
# A run screened out on one of these would hand the line to dm-x.
dm_holder() { fx_stage_live dm-holder; rm -f "$FX_RUN_DIR/dm-holder.pid"; }
dm_run dm-c1 aband 7200; dm_holder
{ printf '%s\n' "$FX_LAST_PID"; cat "$FX_RUN_DIR/dm-holder.start"
  printf '\nrefreshed=%s\nstarted=%s\nstages=S1\nci=-\n' "$DM_NOW" "$DM_NOW"; } > "$FX_RUN_DIR/relay.live"
rm -f "$FX_RUN_DIR/dm-holder.start"
dm_awake "살아 있는 릴레이" dm-c1 "⟳ dm-c1"
dm_run dm-c2 aband 7200; dm_holder
{ printf '\n\n%s\n' "$FX_LAST_PID"; cat "$FX_RUN_DIR/dm-holder.start"; printf '\n'; } > "$FX_RUN_DIR/shift.live"
rm -f "$FX_RUN_DIR/dm-holder.start"
dm_awake "교대 없는 shift.live 의 살아 있는 기동자" dm-c2 "⟳ dm-c2"
dm_run dm-c3 aband 7200; fx_supervisor_live S1
dm_awake "살아 있는 스테이지 감독자" dm-c3 "⟳ dm-c3"
dm_run dm-c4 aband 7200; mkdir -p "$FX_RUN_DIR/apply"; fx_supervisor_live apply/S1
dm_awake "살아 있는 분리 적용 감독자" dm-c4 "⟳ dm-c4"
dm_run dm-c5 aband 7200; mkdir -p "$FX_RUN_DIR/clause-exec"; fx_supervisor_live 'clause-exec/C1#1'
dm_awake "살아 있는 분리 절 실행 감독자" dm-c5 "⟳ dm-c5"
dm_run dm-c6 aband 7200; dm_holder; rm -f "$FX_RUN_DIR/dm-holder.start"
dm_busy="${FLEET_PACE_ROOT:-$XDG_STATE_HOME/cc-cmds/pace}/busy"; mkdir -p "$dm_busy"
printf '%s\n%s\ndm-c6\n' "$FX_LAST_PID" \
  "$(TZ=UTC0 LC_ALL=C ps -o lstart= -p "$FX_LAST_PID" | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//')" > "$dm_busy/dm-c6"
dm_awake "이 런의 살아 있는 고정 그래프 표지" dm-c6 "⟳ dm-c6"
dm_run dm-c7 aband 7200
fx_row '계정 이전' "기록=픽스처" "결과=대기" \
  "재개 시각=$(perl -MPOSIX -e 'print strftime("%Y-%m-%dT%H:%M:%SZ", gmtime(time + 7200))')"
dm_stamp 7200 "$FX_LEDGER"
dm_awake "재개 시각이 남은 계정 이전 대기" dm-c7 "⟳ dm-c7"
# One minute past the dormancy window: dormant, and an abandoned run loses.
dm_run dm-b9 aband $(( ((3600 + 59) / 60 + 1 + 1) * 60 ))
fx_session_index sess-dm5-b9-live dm-b9 dm-live
case "$(dm_derived sess-dm5-b9-live)" in
  *dm-b9*) bad "DM5 휴면 창보다 1분 더 오래된 런 — 휴면이다" "판정 줄에 dm-b9 있음" ;;
  *) ok "DM5 휴면 창보다 1분 더 오래된 런 — 휴면이다(판정되지 않는다)" ;;
esac
fx_session_index sess-dm5-b9-x dm-b9 dm-x
check "DM5 휴면 창보다 1분 더 오래된 버려짐 런 — 휴면 종단 런에 진다" "$(dm_line sess-dm5-b9-x)" "✓ dm-x 종료"

# DM7. Invalidation: a dormant finished run whose ledger moves to now is judged
# again on the very next render — nothing about the earlier verdict is kept.
dm_run dm-i1 term 7400
fx_session_index sess-dm7 dm-i1 dm-live
hasnt "DM7 휴면 종단 런은 진행 중 런 옆에서 판정되지 않는다" "$(dm_derived sess-dm7)" "dm-i1"
dm_stamp 0 "$FX_LEDGER"
has "DM7 원장 시각을 지금으로 옮기면 다시 판정된다" "$(dm_derived sess-dm7)" "dm-i1"

# DM6. Equality: on every session this suite has built, the line and the pane's
# field row are the same bytes with the screening on and off.
#
# BOTH RENDERS READ ONE PINNED CLOCK. A 30-run session takes about a second and
# a half to render with the screening off, so two renders never fit in one
# second and a compare-when-the-second-holds loop failed on every such session.
# A `date` stand-in at the front of both calls' PATH answers exactly `-u +%s`
# with a value read from the real clock once per pair, and hands every other
# argument list (`cc_mtime`'s `-u -r <file> +%s`) to the real `date`. The status
# line and `liveness.sh` read the current time only as `date -u +%s` through
# PATH, so every clock read of both calls gets that value, and a pair is
# compared once with no retry. The field row's clock (the sixth cell of the
# `cc-sl` row) proves the stand-in was the one called. `find -mmin` and
# `ls -t` still read the real clock; the pinned value trails it by one pair's
# run time, far inside the one minute the dormancy window keeps over
# `CC_SL_ABANDON`.
#
# EVERY FIXTURE PROCESS IS REAPED FIRST. The fixtures' live pids are two-minute
# sleeps, and one that ran out between the two renders of a pair turned a run
# in flight into a quiet one under the second render only. With all of them
# gone and waited for, no pid changes state inside the loop.
dm_eq_ln() {
  # The ledger-path shapes the `read` builtin must reproduce, a session with no
  # dormant run, and a one-line index.
  dm_run dm-nl term 7300; printf '%s' "$FX_LEDGER" > "$FX_RUN_DIR/ledger-path"
  dm_run dm-2l term 7310; printf '%s\n%s\n' "$FX_LEDGER" "둘째 줄" > "$FX_RUN_DIR/ledger-path"
  fx_session_index sess-dm6-nl dm-nl dm-t01
  fx_session_index sess-dm6-2l dm-2l dm-t01
  fx_session_index sess-dm6-awake dm-w1 dm-live
  fx_session_index sess-dm6-one dm-t30
}
dm_eq_ln
dm_eq_pids=${FX_PIDS:-}
fx_reap
for p in $dm_eq_pids; do wait "$p" 2>/dev/null; done
DM_REAL_DATE=$(command -v date)
mkdir -p "$WORK/dm-clock"
cat > "$WORK/dm-clock/date" <<STUB
#!/usr/bin/env bash
if [ "\$#" -eq 2 ] && [ "\$1" = "-u" ] && [ "\$2" = "+%s" ]; then
  printf '%s\n' "\$DM_EQ_NOW"; exit 0
fi
exec "$DM_REAL_DATE" "\$@"
STUB
chmod +x "$WORK/dm-clock/date"
dm_eq_bad=""; dm_eq_n=0
for f in "$XDG_STATE_HOME/cc-cmds/session/"*; do
  [ -f "$f" ] || continue
  s=${f##*/}
  for pf in "" 1; do
    dm_eq_now=$("$DM_REAL_DATE" -u +%s)
    a=$(fx_statusline_stdin "$s" | PATH="$WORK/dm-clock:$PATH" DM_EQ_NOW=$dm_eq_now CC_SL_PANE_FIELDS=$pf bash "$SL" 2>/dev/null)
    b=$(fx_statusline_stdin "$s" | PATH="$WORK/dm-clock:$PATH" DM_EQ_NOW=$dm_eq_now CC_SL_PANE_FIELDS=$pf CC_SL_SCREEN=0 bash "$SL" 2>/dev/null)
    [ "$a" = "$b" ] || dm_eq_bad="$dm_eq_bad $s(필드=${pf:-0})"
    case "$a" in
      *"$(printf '\ncc-sl\t')"*)
        dm_eq_clk=$(printf '%s' "$a" | awk -F '\t' '$1 == "cc-sl" { print $6 }')
        [ "$dm_eq_clk" = "$dm_eq_now" ] || dm_eq_bad="$dm_eq_bad $s(필드=${pf:-0}:시계 칸 ${dm_eq_clk:-없음}≠$dm_eq_now)"
        ;;
    esac
    dm_eq_n=$((dm_eq_n + 1))
  done
done
check "DM6 고정물 세션 ${dm_eq_n}쌍 — 선별을 켠 출력과 끈 출력이 바이트로 같다" "${dm_eq_bad:-없음}" "없음"

# ---------------------------------------------------------------------------
# SB01-SB20. The borrow segment
# ---------------------------------------------------------------------------
#
# A RECORD OF ITS OWN STATE ROOT, AND A DIRECTORY WITH A SHORT NAME. Every render
# below starts in `$BW`, so its fallback line is the known `BFALL` and the
# segment's width is the only thing that moves. Records are written with `printf`
# and heredocs rather than jq, so case 11's poison cannot reach them. Every
# expectation is a literal and never goes through `strip_clock`: the line may end
# in a `홈 HH:MM` clock, which is exactly what that function removes.
XDG_STATE_HOME="$WORK/bstate"
export XDG_STATE_HOME
mkdir -p "$XDG_STATE_HOME"
BREC_DIR="$XDG_STATE_HOME/cc-lane"
BREC="$BREC_DIR/borrow.json"
LANE="$WORK/cfg/lane"; DONOR="$WORK/cfg/u3"; G4="$WORK/cfg/u4"; OTHER="$WORK/cfg/u5"
mkdir -p "$LANE" "$DONOR" "$G4" "$OTHER"
BW="$WORK/bw"; mkdir -p "$BW"
BFALL=$(cd "$BW" && bash "$REF_CMD_FIXTURE" </dev/null)
ROUTE="$repo_root/plugins/cc-cmds/orchestrator/route.sh"
# A backslash built by the shell, so that no editor or document tool can decode
# the unicode escapes written with it.
BS=$'\\'
NOW=$(date -u +%s)

bcanon() {
  # bcanon <state> <trigger> <five_hour epoch> [seven_day epoch] [stage] — the
  # record in cc-lane's pretty form, with `donor.group` naming u3 and u4. The
  # trigger and the epochs are JSON exactly as written into the record.
  cat <<EOF
{
  "schema": "cc-lane-borrow v1",
  "state": "$1",
  "lane_config_dir": "$LANE",
  "donor": {
    "id": "u3",
    "config_dir": "$DONOR",
    "group": [
      {
        "id": "u3",
        "config_dir": "$DONOR"
      },
      {
        "id": "u4",
        "config_dir": "$G4"
      }
    ]
  },
  "trigger_window": $2,
  "home_windows": {
    "five_hour": {
      "utilization_bp": 9100,
      "resets_at_epoch": $3
    },
    "seven_day": {
      "utilization_bp": null,
      "resets_at_epoch": ${4:-null}
    }
  },
  "since_epoch": 1790990000,
  "nonce": "ab12",
  "written_at_epoch": 1790990001,
  "home": "cc",
  "stage": "${5:-$1/steady}",
  "not_before_epoch": null,
  "attempt": 0
}
EOF
}
bclear() { chmod -R u+rwX "$BREC_DIR" 2>/dev/null; rm -rf "$BREC_DIR"; }
# The heredoc ends in a newline and cc-lane's emitter does not; the command
# substitution is what drops it.
bput()  { bclear; mkdir -p "$BREC_DIR"; printf '%s' "$(bcanon "$@")" > "$BREC"; }
bputf() { bclear; mkdir -p "$BREC_DIR"; printf '%s' "$1" > "$BREC"; }
bflat() {
  # bflat <state> <donor id> <five_hour epoch> — the compact form, lane and donor
  # directories the fixed ones.
  printf '{"schema":"cc-lane-borrow v1","state":"%s","lane_config_dir":"%s","donor":{"id":"%s","config_dir":"%s"},"trigger_window":"five_hour","home_windows":{"five_hour":{"resets_at_epoch":%s}}}' \
    "$1" "$LANE" "$2" "$DONOR" "$3"
}

slb() {
  # slb <config dir|-> <session id|stdin JSON> — one render from `$SLB_DIR`
  # (default `$BW`) of `$SLB_SL` (default this checkout's script), with `TZ` at
  # `$SLB_TZ` (default UTC0), `CC_CMDS_AUTOPILOT_TZ` at `$SLB_DTZ` (default
  # unset, so the display zone is KST) and `CLAUDE_CONFIG_DIR` set to the first
  # argument or, for `-`, unset — for this one command only.
  local in="$2" dir="${SLB_DIR:-$BW}"
  case "$in" in
    '{'*) ;;
    *) in=$(fx_statusline_stdin "$2" "$dir") ;;
  esac
  # The comparison runs for this checkout's script only, from the same
  # directory and with the same variables.
  if [ "$1" = - ]; then
    (cd "$dir" && { printf '%s' "$in" | env -u CLAUDE_CONFIG_DIR -u CC_CMDS_AUTOPILOT_TZ \
      ${SLB_DTZ:+"CC_CMDS_AUTOPILOT_TZ=$SLB_DTZ"} TZ="${SLB_TZ:-UTC0}" bash "${SLB_SL:-$SL}"; rc=$?
      [ -n "${SLB_SL:-}" ] || slcmp "$in" -u CLAUDE_CONFIG_DIR -u CC_CMDS_AUTOPILOT_TZ \
        ${SLB_DTZ:+"CC_CMDS_AUTOPILOT_TZ=$SLB_DTZ"} TZ="${SLB_TZ:-UTC0}"
      exit "$rc"; })
  else
    (cd "$dir" && { printf '%s' "$in" | env -u CC_CMDS_AUTOPILOT_TZ \
      ${SLB_DTZ:+"CC_CMDS_AUTOPILOT_TZ=$SLB_DTZ"} CLAUDE_CONFIG_DIR="$1" TZ="${SLB_TZ:-UTC0}" bash "${SLB_SL:-$SL}"; rc=$?
      [ -n "${SLB_SL:-}" ] || slcmp "$in" -u CC_CMDS_AUTOPILOT_TZ \
        ${SLB_DTZ:+"CC_CMDS_AUTOPILOT_TZ=$SLB_DTZ"} CLAUDE_CONFIG_DIR="$1" TZ="${SLB_TZ:-UTC0}"
      exit "$rc"; })
  fi
}
sb_in() { printf '{"session_id":"%s","transcript_path":"%s","cwd":"%s"}' "$1" "$2" "$BW"; }
# The clock oracle is jq's over epoch + 9 hours, the default display zone —
# independent of the formatter under test.
sb_hm()   { jq -rn --argjson e "$(( $1 + 32400 ))" '$e | strftime("%H:%M")'; }
sb_mdhm() { jq -rn --argjson e "$(( $1 + 32400 ))" '$e | strftime("%m/%d %H:%M")'; }
sb_pad()  { local s="$1"; while [ "${#s}" -lt "$2" ]; do s="${s}x"; done; printf '%s' "$s"; }

E=$((NOW + 7200))
E_HM=$(sb_hm "$E")
SEG_LANE=" · cc→u3 · 홈 $E_HM"

# SB01. No record.
check "SB01 cc-lane 디렉터리 없음 — 대체 줄 그대로" "$(slb "$LANE" sess-none)" "$BFALL"
mkdir -p "$BREC_DIR"
check "SB01 cc-lane 디렉터리만 있고 기록 없음 — 대체 줄 그대로" "$(slb "$LANE" sess-none)" "$BFALL"

# SB02. `none`.
bputf '{"schema":"cc-lane-borrow v1","state":"none"}'
check "SB02 최소형 none — 대체 줄 그대로" "$(slb "$LANE" sess-none)" "$BFALL"
bputf "{\"schema\":\"cc-lane-borrow v1\",\"state\":\"none\",\"lane_config_dir\":\"$LANE\",\"donor\":{\"id\":\"u3\",\"config_dir\":\"$DONOR\"}}"
check "SB02 기증자 필드가 남은 none — 대체 줄 그대로" "$(slb "$LANE" sess-none)" "$BFALL"
bputf "{\"schema\":\"cc-lane-borrow v1\",\"state\":\"borrowed\",\"lane_config_dir\":\"$LANE\",\"donor\":{\"id\":\"u3\",\"config_dir\":\"$DONOR\"},\"state\":\"none\"}"
check "SB02 마지막이 none 인 중복 state — 대체 줄 그대로" "$(slb "$LANE" sess-none)" "$BFALL"

# The content fixtures SB03 and SB18 share. Each is the record's bytes, installed
# with `cp` so that a trailing newline survives.
BFX="$WORK/bfx"; mkdir -p "$BFX"
sbf() { printf '%s' "$2" > "$BFX/$1"; }
OKB='"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}'
sbf corrupt_garbage 'not json'
sbf corrupt_truncated '{"schema":"cc-lane-borrow v1","state":"borr'
: > "$BFX/corrupt_empty"
sbf corrupt_trailing_comma '{"schema":"cc-lane-borrow v1","state":"none",}'
sbf corrupt_trailing_garbage '{"schema":"cc-lane-borrow v1","state":"none"} x'
sbf corrupt_two_docs '{"schema":"cc-lane-borrow v1","state":"none"}{"schema":"cc-lane-borrow v1","state":"none"}'
sbf corrupt_toplevel_array '[{"schema":"cc-lane-borrow v1","state":"none"}]'
sbf corrupt_schema_v2 '{"schema":"cc-lane-borrow v2","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf none_wrong_schema '{"schema":"cc-lane-borrow v2","state":"none"}'
sbf corrupt_schema_missing '{"state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_state_missing '{"schema":"cc-lane-borrow v1","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_state_unknown '{"schema":"cc-lane-borrow v1","state":"pending","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_state_number '{"schema":"cc-lane-borrow v1","state":3,"lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_state_case '{"schema":"cc-lane-borrow v1","state":"Borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_lane_missing '{"schema":"cc-lane-borrow v1","state":"borrowed","donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_lane_empty '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"","donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_lane_number '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":7,"donor":{"id":"u3","config_dir":"/b"}}'
sbf corrupt_donor_null '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":null}'
sbf corrupt_donor_string '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":"u3"}'
sbf corrupt_donor_id_missing '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"config_dir":"/b"}}'
sbf corrupt_donor_id_empty '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"","config_dir":"/b"}}'
sbf corrupt_donor_id_number '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":3,"config_dir":"/b"}}'
sbf corrupt_donor_dir_missing '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3"}}'
sbf corrupt_donor_dir_empty '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":""}}'
sbf corrupt_decoy_group_id '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"config_dir":"/b","group":[{"id":"u3","config_dir":"/b"}]}}'
sbf corrupt_dup_donor_stale '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"},"donor":{"config_dir":"/c"}}'
sbf corrupt_bad_literal '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"},"x":tru}'
sbf corrupt_bom $'\xef\xbb\xbf{"schema":"cc-lane-borrow v1","state":"none"}'
sbf corrupt_nan '{"schema":"cc-lane-borrow v1","state":"none","x":NaN}'
sbf x_tab_unrelated "{$OKB,\"x\":\"a"$'\t'"b\"}"
sbf x_lone_surrogate "{$OKB,\"x\":\"${BS}ud800\"}"
SB_CORRUPT="corrupt_garbage corrupt_truncated corrupt_empty corrupt_trailing_comma
corrupt_trailing_garbage corrupt_two_docs corrupt_toplevel_array corrupt_schema_v2
none_wrong_schema corrupt_schema_missing corrupt_state_missing corrupt_state_unknown
corrupt_state_number corrupt_state_case corrupt_lane_missing corrupt_lane_empty
corrupt_lane_number corrupt_donor_null corrupt_donor_string corrupt_donor_id_missing
corrupt_donor_id_empty corrupt_donor_id_number corrupt_donor_dir_missing
corrupt_donor_dir_empty corrupt_decoy_group_id corrupt_dup_donor_stale
corrupt_bad_literal corrupt_bom corrupt_nan x_tab_unrelated x_lone_surrogate"

# Records the reader shows: the writer's grammar and its neighbours.
printf '%s' "$(bcanon intent '"five_hour"' 1791000000 '' intent/admit)" > "$BFX/canon_intent"
printf '%s' "$(bcanon borrowed '"five_hour"' 1791000000)" > "$BFX/canon_borrowed"
printf '%s' "$(bcanon returning '"seven_day"' null '' returning/settle)" > "$BFX/canon_returning"
printf '%s' "$(bcanon borrowed '"rejected"' null)" > "$BFX/canon_rejected"
printf '%s' "$(bcanon borrowed null 1791000000)" > "$BFX/canon_trigger_null"
printf '%s' "$(bcanon borrowed '"five_hour"' 1791000000 '' returning/settle)" > "$BFX/canon_stage_mismatch"
sbf borrowed_compact '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/Users/ian/.claude-cc","donor":{"id":"u3","config_dir":"/Users/ian/.claude-u3"},"trigger_window":"five_hour","home_windows":{"five_hour":{"utilization_bp":9100,"resets_at_epoch":1791000000},"seven_day":{"utilization_bp":null,"resets_at_epoch":null}}}'
sbf borrowed_reordered '{"donor":{"config_dir":"/Users/ian/.claude-u3","id":"u3"},"state":"borrowed","lane_config_dir":"/Users/ian/.claude-cc","schema":"cc-lane-borrow v1"}'
sbf borrowed_minimal_no_windows '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
# The compact form route's own suite writes with `jq -c`, newline included.
sbf rb1_compact $'{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/lane","donor":{"id":"u3","config_dir":"/h/.claude-u3"},"since_epoch":1}\n'
sbf none_min '{"schema":"cc-lane-borrow v1","state":"none"}'
sbf none_junk_donor '{"schema":"cc-lane-borrow v1","state":"none","donor":"x","lane_config_dir":5}'
sbf dup_state_last_none '{"schema":"cc-lane-borrow v1","state":"borrowed","state":"none"}'
sbf dup_state_last_borrowed '{"schema":"cc-lane-borrow v1","state":"none","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf x_raw_tab_in_id $'{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u\t3","config_dir":"/b"}}'
sbf x_raw_cr_in_id $'{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u\r3","config_dir":"/b"}}'
sbf x_raw_esc_in_id $'{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u\033[31m","config_dir":"/b"}}'
sbf x_raw_del_in_id $'{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u\177","config_dir":"/b"}}'
sbf x_bad_escape '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"},"x":"\x"}'
sbf x_nul_escape "{$OKB,\"x\":\"${BS}u0000\"}"
sbf x_minus_only "{$OKB,\"n\":-}"
sbf x_ndjson $'{"schema":"cc-lane-borrow v1","state":"none"}\n{"schema":"cc-lane-borrow v1","state":"none"}\n'
sbf x_depth_20 "{$OKB,\"d\":$(printf '[%.0s' $(seq 1 20))1$(printf ']%.0s' $(seq 1 20))}"
sbf x_missing_comma '{"schema":"cc-lane-borrow v1" "state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf x_missing_colon '{"schema" "cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"}}'
sbf x_colon_in_array "{$OKB,\"x\":[1:2]}"
sbf x_key_not_string "{$OKB,1:2}"
sbf x_mismatched_close '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"],"x":1}'
sbf x_extra_close "{$OKB}}"
sbf x_donor_nested_decoy '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","x":{"donor":{"id":"u9","config_dir":"/z"}},"donor":{"id":"u3","config_dir":"/b"}}'
sbf x_id_in_nested_array_first '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"group":[{"id":"u9","config_dir":"/z"}],"id":"u3","config_dir":"/b"}}'
sbf x_dup_lane_second_empty '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","lane_config_dir":"","donor":{"id":"u3","config_dir":"/b"}}'
sbf x_dup_donor_object_then_null "{$OKB,\"donor\":null}"
sbf x_dup_state_object_second "{$OKB,\"state\":{}}"
sbf x_u2028_hangul $'{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/\xed\x99\x88","donor":{"id":"u3","config_dir":"/b\xe2\x80\xa8"}}'
sbf x_huge_exponent "{$OKB,\"n\":1e999}"
sbf x_slash_escape_unrelated "{$OKB,\"y\":\"${BS}/\"}"
sbf x_value_missing '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":}}'
sbf x_only_open_brace '{'
sbf x_empty_object '{}'
sbf x_true_top 'true'
sbf x_string_top '"x"'
SB_SHOWN="canon_intent canon_borrowed canon_returning canon_rejected canon_trigger_null
canon_stage_mismatch borrowed_compact borrowed_reordered borrowed_minimal_no_windows
rb1_compact none_min none_junk_donor dup_state_last_none dup_state_last_borrowed
x_raw_tab_in_id x_raw_cr_in_id x_raw_esc_in_id x_raw_del_in_id x_bad_escape
x_nul_escape x_minus_only x_ndjson x_depth_20 x_missing_comma x_missing_colon
x_colon_in_array x_key_not_string x_mismatched_close x_extra_close
x_donor_nested_decoy x_id_in_nested_array_first x_dup_lane_second_empty
x_dup_donor_object_then_null x_dup_state_object_second x_u2028_hangul
x_huge_exponent x_slash_escape_unrelated x_value_missing x_only_open_brace
x_empty_object x_true_top x_string_top"

# The declared one-way rows: route says borrowing and the reader shows nothing.
{ printf '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"},"pad":"'
  head -c 70000 /dev/zero | tr '\0' 'a'; printf '"}'; } > "$BFX/oversize"
sbf borrowed_ws_noise $'  \n{ "schema" : "cc-lane-borrow v1" ,\t"state"\n:\n"borrowed" , "lane_config_dir":"/a","donor":{"id":"u3","config_dir":"/b"} }\n\n'
sbf borrowed_id_escape "{\"schema\":\"cc-lane-borrow v1\",\"state\":\"borrowed\",\"lane_config_dir\":\"/a\",\"donor\":{\"id\":\"u${BS}u0033\",\"config_dir\":\"/b\"}}"
sbf borrowed_escaped_slash '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"\/Users\/ian\/.claude-cc","donor":{"id":"u3","config_dir":"\/Users\/ian\/.claude-u3"}}'
sbf x_quote_in_id '{"schema":"cc-lane-borrow v1","state":"borrowed","lane_config_dir":"/a","donor":{"id":"u\"3","config_dir":"/b"}}'
sbf x_id_u001b "{\"schema\":\"cc-lane-borrow v1\",\"state\":\"borrowed\",\"lane_config_dir\":\"/a\",\"donor\":{\"id\":\"u${BS}u001b[31m\",\"config_dir\":\"/b\"}}"
sbf x_crlf_layout $'{\r\n  "schema": "cc-lane-borrow v1",\r\n  "state": "borrowed",\r\n  "lane_config_dir": "/a",\r\n  "donor": {"id": "u3", "config_dir": "/b"}\r\n}'
sbf x_tab_indent $'{\n\t"schema": "cc-lane-borrow v1",\n\t"state": "borrowed",\n\t"lane_config_dir": "/a",\n\t"donor": {"id": "u3", "config_dir": "/b"}\n}'
sbf x_leading_zero "{$OKB,\"n\":01}"
sbf x_number_dot "{$OKB,\"n\":1.}"
sbf x_depth_40 "{$OKB,\"d\":$(printf '[%.0s' $(seq 1 40))1$(printf ']%.0s' $(seq 1 40))}"
sbf x_paired_surrogate "{$OKB,\"x\":\"${BS}ud83d${BS}ude00\"}"
sbf x_schema_u_escape "{\"schema\":\"cc-lane-borrow v${BS}u0031\",\"state\":\"borrowed\",\"lane_config_dir\":\"/a\",\"donor\":{\"id\":\"u3\",\"config_dir\":\"/b\"}}"
sbf x_state_u_escape "{\"schema\":\"cc-lane-borrow v1\",\"state\":\"borrow${BS}u0065d\",\"lane_config_dir\":\"/a\",\"donor\":{\"id\":\"u3\",\"config_dir\":\"/b\"}}"
SB_DECLINE="oversize borrowed_ws_noise borrowed_id_escape borrowed_escaped_slash
x_quote_in_id x_id_u001b x_crlf_layout x_tab_indent x_leading_zero x_number_dot
x_depth_40 x_paired_surrogate x_schema_u_escape x_state_u_escape"

sb_install() { bclear; mkdir -p "$BREC_DIR"; cp "$BFX/$1" "$BREC"; }
sb_cfg_of() {
  # sb_cfg_of <record> — the record's own lane directory as jq reads it, so the
  # view matches whenever the reader accepts it; `$LANE` when jq refuses.
  local v
  v=$(jq -r 'if (.lane_config_dir | type) == "string" and .lane_config_dir != "" then .lane_config_dir else empty end' \
        "$1" 2>/dev/null | sed -n '1p')
  printf '%s' "${v:-$LANE}"
}

# SB03. Document-level corruption, in the lane view the record itself names.
for n in $SB_CORRUPT; do
  sb_install "$n"
  check "SB03 문서 수준 손상 ($n) — 대체 줄 그대로" "$(slb "$(sb_cfg_of "$BREC")" sess-none)" "$BFALL"
done

# SB04. The shell layer: nothing here is opened as a record.
bclear; mkdir -p "$BREC"
out=$(slb "$LANE" sess-none); rc=$?
check "SB04 경로가 디렉터리 — 대체 줄, rc 0" "$rc|$out" "0|$BFALL"
bclear; mkdir -p "$BREC_DIR"; ln -s "$BFX/canon_borrowed" "$BREC"
out=$(slb "$LANE" sess-none); rc=$?
check "SB04 유효 기록으로의 심볼릭 링크 — 대체 줄, rc 0" "$rc|$out" "0|$BFALL"
bclear; mkdir -p "$BREC_DIR"; ln -s "$BFX/missing" "$BREC"
out=$(slb "$LANE" sess-none); rc=$?
check "SB04 끊어진 심볼릭 링크 — 대체 줄, rc 0" "$rc|$out" "0|$BFALL"
# A FIFO blocks whoever opens it, and nothing ever writes this one, so a render
# that opened it would not come back before the shared ceiling.
bclear; mkdir -p "$BREC_DIR"; mkfifo "$BREC"
slb "$LANE" sess-none > "$WORK/sb04-fifo.out" 2>/dev/null &
p=$!
sb04_gone() { ! kill -0 "$p" 2>/dev/null; }
if wait_until sb04_gone; then
  rc=0; wait "$p" || rc=$?
else
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; rc=상한
fi
check "SB04 FIFO 는 열지 않고 감시견보다 먼저 대체 줄" "$rc|$(cat "$WORK/sb04-fifo.out")" "0|$BFALL"
if [ "$(id -u)" = "0" ]; then
  skip "SB04 권한 000 기록" "root 로는 권한 비트가 강제되지 않는다"
  skip "SB04 탐색할 수 없는 상위" "root 로는 권한 비트가 강제되지 않는다"
else
  sb_install canon_borrowed; chmod 000 "$BREC"
  out=$(slb "$LANE" sess-none); rc=$?
  check "SB04 권한 000 기록 — 대체 줄, rc 0" "$rc|$out" "0|$BFALL"
  sb_install canon_borrowed; chmod 000 "$BREC_DIR"
  out=$(slb "$LANE" sess-none); rc=$?
  chmod u+rwx "$BREC_DIR"
  check "SB04 탐색할 수 없는 상위 — 대체 줄, rc 0" "$rc|$out" "0|$BFALL"
fi

# SB05. The path rule. A relative state root, and an empty one beside an empty
# `HOME`, both derive no path; with the variable unset the record under
# `$HOME/.local/state` is found.
bclear
mkdir -p "$BW/rel/cc-lane"; cp "$BFX/canon_borrowed" "$BW/rel/cc-lane/borrow.json"
out=$(cd "$BW" && fx_statusline_stdin sess-none "$BW" \
      | env CLAUDE_CONFIG_DIR="$LANE" XDG_STATE_HOME=rel TZ=UTC0 bash "$SL")
check "SB05 상대 XDG_STATE_HOME — 대체 줄 그대로" "$out" "$BFALL"
out=$(cd "$BW" && fx_statusline_stdin sess-none "$BW" \
      | env CLAUDE_CONFIG_DIR="$LANE" XDG_STATE_HOME= HOME= TZ=UTC0 bash "$SL")
check "SB05 빈 XDG_STATE_HOME 과 빈 HOME — 대체 줄 그대로" "$out" "$BFALL"
SBH="$WORK/sbhome"
mkdir -p "$SBH/.local/state/cc-lane"
printf '%s' "$(bcanon borrowed '"five_hour"' "$E")" > "$SBH/.local/state/cc-lane/borrow.json"
out=$(cd "$BW" && fx_statusline_stdin sess-none "$BW" \
      | env -u XDG_STATE_HOME CLAUDE_CONFIG_DIR="$LANE" HOME="$SBH" TZ=UTC0 bash "$SL")
check "SB05 XDG 없이 HOME 아래 차용 기록 — 구간이 붙는다" "$out" "$BFALL$SEG_LANE"
if grep -qF 'if [ -z "${XDG_STATE_HOME:-}" ]; then base="$base/.local/state"; fi' "$SL" \
   && grep -qF 'SL_BFILE="$base/cc-lane/borrow.json"' "$SL"; then
  ok "SB05 차용 기록 경로 규칙의 문면이 고정돼 있다"
else
  bad "SB05 차용 기록 경로 규칙" "route__borrow_path 에서 옮겨 온 문면이 없다"
fi

# SB06. The lane view of `borrowed`, a five-hour reset two hours out.
bput borrowed '"five_hour"' "$E"
check "SB06 레인 보기 borrowed — 홈 리셋 시각" "$(slb "$LANE" sess-none)" "$BFALL$SEG_LANE"

# SB07. The clock's branches.
e=$((NOW + 3 * 86400)); bput borrowed '"five_hour"' "$e"
check "SB07a 사흘 뒤 — 날짜 꼴" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 $(sb_mdhm "$e")"
bput borrowed '"five_hour"' "$((NOW - 60))"
check "SB07b 지난 리셋 — 리셋 지남" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 리셋 지남"
# The script reads its own `now` a moment after this one, so each side of the
# 24-hour mark keeps two minutes of room.
e=$((NOW + 86400 - 120)); bput borrowed '"five_hour"' "$e"
check "SB07c 24시간 안쪽 — 시각 꼴" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 $(sb_hm "$e")"
e=$((NOW + 86400 + 120)); bput borrowed '"five_hour"' "$e"
check "SB07c 24시간 바깥 — 날짜 꼴" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 $(sb_mdhm "$e")"
bput borrowed '"five_hour"' null
check "SB07d 리셋 null — 시각 없는 구간" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3"
e=$((NOW + 5 * 86400)); bput borrowed '"seven_day"' "$((NOW + 3600))" "$e"
check "SB07e seven_day 트리거는 seven_day 의 epoch 을 고른다" \
  "$(slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 $(sb_mdhm "$e")"
for t in '"manual"' '"rejected"' null; do
  bput borrowed "$t" "$E"
  check "SB07f 트리거 $t — 시각 없음" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3"
done
for v in "\"$E\"" "$E.5" -60 1791000000000; do
  bput borrowed '"five_hour"' "$v"
  check "SB07g epoch $v — 시각 없는 구간" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3"
done

# SB08. The host `TZ` no longer moves the clock: under a daylight-saving rule
# string both seasons still read KST (2100-01-15T10:20Z and 2100-07-15T10:20Z
# plus nine hours). `CC_CMDS_AUTOPILOT_TZ` is what moves it.
bput borrowed '"five_hour"' 4103691600
check "SB08 TZ 가 일광 절약 규칙이어도 1월은 KST" \
  "$(SLB_TZ='EST5EDT,M3.2.0,M11.1.0' slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 01/15 19:20"
check "SB08 CC_CMDS_AUTOPILOT_TZ=-05:00 이면 1월은 05:20" \
  "$(SLB_DTZ=-05:00 slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 01/15 05:20"
bput borrowed '"five_hour"' 4119330000
check "SB08 TZ 가 일광 절약 규칙이어도 7월은 KST" \
  "$(SLB_TZ='EST5EDT,M3.2.0,M11.1.0' slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 07/15 19:20"
check "SB08 CC_CMDS_AUTOPILOT_TZ=-05:00 이면 7월도 05:20 (서머타임 없음)" \
  "$(SLB_DTZ=-05:00 slb "$LANE" sess-none)" "$BFALL · cc→u3 · 홈 07/15 05:20"

# SB09. `intent` and `returning` carry no clock even with a valid epoch.
bput intent '"five_hour"' "$E" '' intent/admit
check "SB09 레인 보기 intent" "$(slb "$LANE" sess-none)" "$BFALL · cc→u3? (차용 확인 중)"
bput returning '"five_hour"' "$E" '' returning/settle
check "SB09 레인 보기 returning — 반환 중" "$(slb "$LANE" sess-none)" "$BFALL · cc←u3 (반환 중)"

# SB10. The donor view, from the donor account's own directory.
bput intent '"five_hour"' "$E" '' intent/admit
check "SB10 기증자 보기 intent" "$(slb "$DONOR" sess-none)" "$BFALL · 빌려 줌→cc? (차용 확인 중)"
bput borrowed '"five_hour"' "$E"
check "SB10 기증자 보기 borrowed — 시각 없음" "$(slb "$DONOR" sess-none)" "$BFALL · 빌려 줌→cc"
bput returning '"five_hour"' "$E" '' returning/settle
check "SB10 기증자 보기 returning" "$(slb "$DONOR" sess-none)" "$BFALL · 빌려 줌←cc (반환 중)"

# SB11. Whose session this is. Compares are exact strings; the environment beats
# the transcript; a group member lent nothing.
bput borrowed '"five_hour"' "$E"
check "SB11a 무관한 계정 디렉터리 — 대체 줄 그대로" "$(slb "$OTHER" sess-none)" "$BFALL"
check "SB11b donor.group 구성원 — 대체 줄 그대로" "$(slb "$G4" sess-none)" "$BFALL"
check "SB11c 끝 슬래시가 붙은 레인 디렉터리 — 대체 줄 그대로" "$(slb "$LANE/" sess-none)" "$BFALL"
check "SB11d 환경 없음 + 레인 transcript_path — 레인 보기" \
  "$(slb - "$(sb_in sess-none "$LANE/projects/x/s.jsonl")")" "$BFALL$SEG_LANE"
check "SB11e 환경 없음 + 기증자 transcript_path — 기증자 보기" \
  "$(slb - "$(sb_in sess-none "$DONOR/projects/x/s.jsonl")")" "$BFALL · 빌려 줌→cc"
check "SB11f 무관한 환경 + 레인 transcript_path — 환경이 이긴다" \
  "$(slb "$OTHER" "$(sb_in sess-none "$LANE/projects/x/s.jsonl")")" "$BFALL"
check "SB11g 환경 없음 + transcript_path /dev/null — 대체 줄 그대로" "$(slb - sess-none)" "$BFALL"
check "SB11h 환경 없음 + 접두 함정 transcript_path — 대체 줄 그대로" \
  "$(slb - "$(sb_in sess-none "${LANE}2/projects/x/s.jsonl")")" "$BFALL"

# SB12. Case 11's poisoned jq on PATH. The oracle was computed before it.
out=$(PATH="$WORK/poison:$PATH" slb "$LANE" sess-none)
check "SB12 jq 독 아래에서도 구간이 그대로" "$out" "$BFALL$SEG_LANE"
hasnt "SB12 차용 구간은 jq 를 부르지 않는다" "$out" "JQ-WAS-CALLED"

# SB13. The clock is shell arithmetic, so a broken `perl` on the PATH of the one
# render under test changes nothing. The fallback itself carries escapes, so "no
# ESC in the output" would always fail; the literal compare is what shows the
# stub's bytes did not leak.
mkdir -p "$WORK/perl127" "$WORK/perlesc"
printf '#!/bin/sh\nexit 127\n' > "$WORK/perl127/perl"
printf '#!/bin/sh\nprintf '"'"'\\033[31mX'"'"'\n' > "$WORK/perlesc/perl"
chmod +x "$WORK/perl127/perl" "$WORK/perlesc/perl"
out=$(PATH="$WORK/perl127:$PATH" slb "$LANE" sess-none); rc=$?
check "SB13a perl 이 127 이어도 시각을 그대로 그린다" "$rc|$out" "0|$BFALL$SEG_LANE"
out=$(PATH="$WORK/perlesc:$PATH" slb "$LANE" sess-none); rc=$?
check "SB13b perl 이 이스케이프를 내도 시각을 그대로 그리고 새지 않는다" "$rc|$out" "0|$BFALL$SEG_LANE"
# Without `display-tz.sh` beside the script the clock goes and the rest of the
# segment stays: a failed source is not a fallback.
mkdir -p "$WORK/nodtz"
cp "$SL" "$repo_root/plugins/cc-cmds/orchestrator/liveness.sh" "$WORK/nodtz/"
out=$(SLB_SL="$WORK/nodtz/statusline.sh" slb "$LANE" sess-none); rc=$?
check "SB13c display-tz.sh 없음 — 시각만 빠지고 대체 줄로 떨어지지 않는다" "$rc|$out" "0|$BFALL · cc→u3"

# SB14. On a run line the segment is a pure suffix, after the watcher slot too.
# A finished run carries no watcher slot, so the slot case is an approval line.
# That line also carries the ledger age, which can tick between two renders, so
# it is checked by what follows the slot rather than against an earlier render.
bclear
fx_mkrun run-sb14; fx_ledger_path; fx_segment S1 실행중; fx_approval A1 대기
fx_session_index sess-sb14 run-sb14
base14=$(slb "$LANE" sess-sb14)
fx_mkrun run-sb14-nc
fx_session_index sess-sb14-nc run-sb14-nc
base14nc=$(slb "$LANE" sess-sb14-nc)
has "SB14 전제 — 승인 대기 줄" "$base14" "⏸ run-sb14 승인 대기 1건"
check "SB14 전제 — 그 줄이 워처 슬롯으로 끝난다" "${base14##*" · 워처 미기동"}" ""
has "SB14 전제 — 시계 없는 버려짐 줄" "$base14nc" "⊘ run-sb14-nc 방치"
bput borrowed '"five_hour"' "$E"
out14=$(slb "$LANE" sess-sb14)
has "SB14 승인 대기 줄 — 구간을 붙여도 줄은 그대로" "$out14" "⏸ run-sb14 승인 대기 1건"
check "SB14 승인 대기 줄 — 워처 슬롯 바로 뒤에 구간" "${out14##*" · 워처 미기동"}" "$SEG_LANE"
check "SB14 시계 없는 버려짐 줄 — 줄 끝에 구간" "$(slb "$LANE" sess-sb14-nc)" "$base14nc$SEG_LANE"
# The run line drawn without `display-tz.sh`: still the run line, not the
# fallback, with only the clock gone from the segment.
check "SB14 display-tz.sh 없음 — 런 줄 그대로, 시계 없는 구간" \
  "$(SLB_SL="$WORK/nodtz/statusline.sh" slb "$LANE" sess-sb14-nc)" "$base14nc · cc→u3"

# SB15. The width budget. This suite pins no locale, so `${#…}` counts
# characters or bytes depending on the shell that started it, and every length
# below is chosen so that each has/hasnt holds under both counts. The segment
# with its clock is 18 characters / 24 bytes; without it 8 / 11. The 도는중 line
# `⟳ <id> S1 implement MM:SS` is id+21 characters / id+23 bytes, and without its
# kind id+11 / id+13.
sb_run15() {
  # sb_run15 <run id> — a run whose live stage S1 has a recorded kind.
  #
  # The fingerprint is a local start time and `slb` renders under UTC0, so it is
  # recorded under UTC0 too; captured in this shell's zone it would not match,
  # and the stage would quietly not count as live.
  fx_mkrun "$1"; fx_ledger_path; fx_segment S1 실행중
  fx_row 'stage-result' "세그먼트=S1" "종류=implement"
  TZ=UTC0 fx_stage_live S1; fx_heartbeat 0 5
  fx_session_index "sess-$1" "$1"
}
bput borrowed '"five_hour"' "$E"
# (a) id 35: with the detail 74 / 82, over; without it 64 / 69, inside — so the
# detail goes and the kind stays.
rid=$(sb_pad run-sb15a- 35); sb_run15 "$rid"
out=$(slb "$LANE" "sess-$rid")
has   "SB15a 전제 — 스테이지 슬롯이 있는 도는중 줄" "$out" "⟳ $rid S1"
has   "SB15a 세부만 버리면 맞는 도는중 — MARK 가 남는다" "$out" "cc→u3"
hasnt "SB15a 세부가 먼저 버려진다" "$out" "홈 "
has   "SB15a 종류는 남는다" "$out" "implement"
# (b) id 46: the short segment with the kind 75 / 80, over; without the kind
# 65 / 70, inside.
rid=$(sb_pad run-sb15b- 46); sb_run15 "$rid"
out=$(slb "$LANE" "sess-$rid")
has   "SB15b 전제 — 스테이지 슬롯이 있는 도는중 줄" "$out" "⟳ $rid S1"
has   "SB15b 종류까지 버려야 하는 도는중 — MARK 가 남는다" "$out" "cc→u3"
hasnt "SB15b 종류가 버려진다" "$out" "implement"
# (c) id 80: nothing fits, and the mark still stays.
rid=$(sb_pad run-sb15c- 80); sb_run15 "$rid"
has "SB15c 예산을 넘는 극단적인 id 에서도 MARK 가 남는다" "$(slb "$LANE" "sess-$rid")" "cc→u3"
# (d) a fallback line from a directory named with 55 characters: `[cc🎨] <name>`
# is 61 characters / 64 bytes, with the segment 79 / 88.
SBLONG="$WORK/$(sb_pad d 55)"; mkdir -p "$SBLONG"
out=$(SLB_DIR="$SBLONG" slb "$LANE" sess-none)
hasnt "SB15d 긴 이름 디렉터리의 대체 줄 — 세부가 버려진다" "$out" "홈 "
has   "SB15d 긴 이름 디렉터리의 대체 줄 — MARK 가 남는다" "$out" "cc→u3"
# (e) the same fallback with `intent`, whose gloss is 19 characters / 32 bytes
# with its mark: 80 / 96.
bput intent '"five_hour"' "$E" '' intent/admit
out=$(SLB_DIR="$SBLONG" slb "$LANE" sess-none)
hasnt "SB15e intent 의 풀이도 같은 방식으로 버려진다" "$out" "확인 중"
has   "SB15e intent 의 MARK 는 남는다" "$out" "cc→u3?"
# (f) a 도는중 line with no stage slot — the only live pid is the watcher's,
# which the count takes and the slot does not — so the line is
# `⟳ <id> · 원장 N초 전`: id 50 is 62 characters / 73 bytes, with the segment
# 80 / 97. Only the judgement after the arms can drop the detail here.
bput borrowed '"five_hour"' "$E"
rid=$(sb_pad run-sb15f- 50)
fx_mkrun "$rid"; fx_ledger_path; fx_segment S1 실행중
TZ=UTC0 fx_stage_live watch; fx_heartbeat 0 5
fx_session_index "sess-$rid" "$rid"
out=$(slb "$LANE" "sess-$rid")
has   "SB15f 전제 — 슬롯 없는 도는중 줄" "$out" "⟳ $rid · 원장"
has   "SB15f 슬롯 없는 도는중 — MARK 가 남는다" "$out" "cc→u3"
hasnt "SB15f 슬롯 없는 도는중 — 세부가 버려진다" "$out" "홈 "

# SB16. A partial checkout: case 13's copy, with no `liveness.sh` beside it. It
# has no `display-tz.sh` either, so the segment comes without its clock; a copy
# that does have the helper keeps the clock on the fallback line.
bput borrowed '"five_hour"' "$E"
check "SB16 liveness.sh 없는 사본에서도 구간이 붙는다 (도우미도 없어 시계는 없다)" \
  "$(SLB_SL="$WORK/partial/statusline.sh" slb "$LANE" sess-none)" "$BFALL · cc→u3"
mkdir -p "$WORK/partial-dtz"
cp "$WORK/partial/statusline.sh" "$repo_root/plugins/cc-cmds/orchestrator/display-tz.sh" "$WORK/partial-dtz/"
check "SB16 liveness.sh 없고 도우미만 있는 사본은 시계까지 붙는다" \
  "$(SLB_SL="$WORK/partial-dtz/statusline.sh" slb "$LANE" sess-none)" "$BFALL$SEG_LANE"

# SB19. Ids the terminal must not see. Written raw, each is a valid record route
# calls borrowing; the line shows the mark with `?` in the id's place.
for id in 'u 3' 'u$3' '가' "$(sb_pad u 40)"; do
  bputf "$(bflat borrowed "$id" "$E")"
  check "SB19 표시할 수 없는 id ($id) — ? 로 바뀐다" "$(slb "$LANE" sess-none)" "$BFALL · cc→? · 홈 $E_HM"
  if command -v jq >/dev/null 2>&1; then
    check "SB19 그 기록을 route 는 여전히 차용 중으로 본다 ($id)" \
      "$(bash "$ROUTE" borrow-read "$BREC" | jq -r '.state')" "borrowed"
  else
    skip "SB19 route 판정 ($id)" "jq 가 없다"
  fi
done

# SB20. The vocabulary is route's. Read as file text, not run as jq.
n=$(grep -c '^def rt_borrowing:' "$ROUTE")
if [ "$n" = "1" ]; then
  ok "SB20 route.sh 의 rt_borrowing 정의는 정확히 하나다"
  lits=$(grep '^def rt_borrowing:' "$ROUTE" | grep -o '"[a-z]*"')
  check "SB20 rt_borrowing 의 상태 리터럴은 셋이다" "$(printf '%s\n' "$lits" | grep -c .)" "3"
  for lit in $lits; do
    st=${lit//\"/}
    bput "$st" '"five_hour"' "$E" '' "$st/steady"
    has "SB20 route 의 차용 상태 $st 에 구간이 있다" "$(slb "$LANE" sess-none)" "$BFALL · cc"
  done
else
  bad "SB20 route.sh 의 rt_borrowing 정의" "^def rt_borrowing: 줄이 ${n}개다"
fi

# SB18. LIVE equivalence with `route.sh borrow-read`, one check per fixture.
# Soundness always: no segment unless route says borrowing. Everywhere outside
# the declared one-way rows the two agree on showing; on those rows route says
# borrowing and the line shows nothing. A displayable id is route's donor.
sb18_verdict() {
  # sb18_verdict <decline|agree> <route output> <render> <render rc>
  local cls="$1" r="$2" out="$3" rc="$4" st rd rb=0 shown=0 id="" disp=1
  st=$(printf '%s' "$r" | jq -r '.state' 2>/dev/null)
  rd=$(printf '%s' "$r" | jq -r '.donor // ""' 2>/dev/null)
  case "$st" in intent|borrowed|returning) rb=1 ;; esac
  [ "$out" = "$BFALL" ] || shown=1
  case "$out" in
    "$BFALL · cc→"*) id=${out#"$BFALL · cc→"} ;;
    "$BFALL · cc←"*) id=${out#"$BFALL · cc←"} ;;
  esac
  id=${id%%[? ]*}
  case "$rd" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) disp=0 ;;
  esac
  [ "${#rd}" -le 32 ] || disp=0
  if [ "$rc" != "0" ]; then printf 'rc=%s' "$rc"
  elif [ "$out" != "${out%$'\n'*}" ]; then printf '여러 줄'
  elif [ "$rb" = 0 ] && [ "$shown" = 1 ]; then printf '건전성 위반: route=%s 인데 구간' "$st"
  elif [ "$cls" = decline ] && { [ "$rb" = 0 ] || [ "$shown" = 1 ]; }; then
    printf '선언된 거절이 아님: route=%s 구간=%s' "$st" "$shown"
  elif [ "$cls" = agree ] && [ "$rb" != "$shown" ]; then printf '불일치: route=%s 구간=%s' "$st" "$shown"
  elif [ "$shown" = 1 ] && [ "$disp" = 1 ] && [ "$id" != "$rd" ]; then
    printf 'id 불일치: 보임=%s route=%s' "$id" "$rd"
  else printf ok
  fi
}
if command -v jq >/dev/null 2>&1; then
  for n in $SB_CORRUPT $SB_SHOWN $SB_DECLINE; do
    cls=agree
    case " $(printf '%s' "$SB_DECLINE" | tr '\n' ' ') " in *" $n "*) cls=decline ;; esac
    sb_install "$n"
    out=$(slb "$(sb_cfg_of "$BREC")" sess-none); rc=$?
    check "SB18 route 동치 ($n)" \
      "$(sb18_verdict "$cls" "$(bash "$ROUTE" borrow-read "$BREC")" "$out" "$rc")" ok
  done

  # The shell layer, in the file-argument form.
  bclear; mkdir -p "$BREC"
  out=$(slb "$LANE" sess-none); rc=$?
  check "SB18 route 동치 (디렉터리)" "$(sb18_verdict agree "$(bash "$ROUTE" borrow-read "$BREC")" "$out" "$rc")" ok
  bclear; mkdir -p "$BREC_DIR"; ln -s "$BFX/canon_borrowed" "$BREC"
  out=$(slb "$LANE" sess-none); rc=$?
  check "SB18 route 동치 (심볼릭 링크)" "$(sb18_verdict agree "$(bash "$ROUTE" borrow-read "$BREC")" "$out" "$rc")" ok
  bclear; mkdir -p "$BREC_DIR"; ln -s "$BFX/missing" "$BREC"
  out=$(slb "$LANE" sess-none); rc=$?
  check "SB18 route 동치 (끊어진 심볼릭 링크)" "$(sb18_verdict agree "$(bash "$ROUTE" borrow-read "$BREC")" "$out" "$rc")" ok
  bclear; mkdir -p "$BREC_DIR"; mkfifo "$BREC"
  check "SB18 route 동치 (FIFO)" \
    "$(sb18_verdict agree "$(bash "$ROUTE" borrow-read "$BREC")" "$(cat "$WORK/sb04-fifo.out")" 0)" ok
  if [ "$(id -u)" != "0" ]; then
    sb_install canon_borrowed; chmod 000 "$BREC"
    out=$(slb "$LANE" sess-none); rc=$?
    check "SB18 route 동치 (권한 000)" "$(sb18_verdict agree "$(bash "$ROUTE" borrow-read "$BREC")" "$out" "$rc")" ok
    sb_install canon_borrowed; chmod 000 "$BREC_DIR"
    out=$(slb "$LANE" sess-none); rc=$?
    r=$(bash "$ROUTE" borrow-read "$BREC"); chmod u+rwx "$BREC_DIR"
    check "SB18 route 동치 (탐색할 수 없는 상위)" "$(sb18_verdict agree "$r" "$out" "$rc")" ok
  fi

  # Path derivation, in the argument-less form under the render's own
  # environment: the file-argument form never derives a path.
  bclear
  out=$(slb "$LANE" sess-none); rc=$?
  check "SB18 route 동치 (기록 디렉터리 없음)" "$(sb18_verdict agree "$(bash "$ROUTE" borrow-read)" "$out" "$rc")" ok
  mkdir -p "$BREC_DIR"
  out=$(slb "$LANE" sess-none); rc=$?
  check "SB18 route 동치 (기록 없음)" "$(sb18_verdict agree "$(bash "$ROUTE" borrow-read)" "$out" "$rc")" ok
  out=$(cd "$BW" && fx_statusline_stdin sess-none "$BW" \
        | env CLAUDE_CONFIG_DIR="$LANE" XDG_STATE_HOME=rel TZ=UTC0 bash "$SL"); rc=$?
  r=$(cd "$BW" && env XDG_STATE_HOME=rel bash "$ROUTE" borrow-read)
  check "SB18 route 동치 (상대 XDG_STATE_HOME)" "$(sb18_verdict agree "$r" "$out" "$rc")" ok
  out=$(cd "$BW" && fx_statusline_stdin sess-none "$BW" \
        | env CLAUDE_CONFIG_DIR="$LANE" XDG_STATE_HOME= HOME= TZ=UTC0 bash "$SL"); rc=$?
  r=$(env XDG_STATE_HOME= HOME= bash "$ROUTE" borrow-read)
  check "SB18 route 동치 (빈 XDG_STATE_HOME 과 빈 HOME)" "$(sb18_verdict agree "$r" "$out" "$rc")" ok
  out=$(cd "$BW" && fx_statusline_stdin sess-none "$BW" \
        | env -u XDG_STATE_HOME CLAUDE_CONFIG_DIR="$LANE" HOME="$SBH" TZ=UTC0 bash "$SL"); rc=$?
  r=$(env -u XDG_STATE_HOME HOME="$SBH" bash "$ROUTE" borrow-read)
  check "SB18 route 동치 (XDG 없이 HOME)" "$(sb18_verdict agree "$r" "$out" "$rc")" ok
else
  skip "SB18 route 동치" "jq 가 없다"
fi
rm -rf "$BW/rel"

# SB17. The segment writes nothing: the renders SB06, SB09, SB10, SB14 and SB16
# make leave every file under the state root and the config directories as they
# were, and every one of them exits 0.
sb_sums() { find "$WORK/bstate" "$WORK/cfg" -type f -exec cksum {} + 2>/dev/null | LC_ALL=C sort; }
sb17_ok=1
for st in intent borrowed returning; do
  bput "$st" '"five_hour"' "$E" '' "$st/steady"
  before=$(sb_sums)
  for args in "$LANE sess-none" "$DONOR sess-none" "$LANE sess-sb14"; do
    set -- $args
    slb "$1" "$2" >/dev/null || sb17_ok=0
  done
  SLB_SL="$WORK/partial/statusline.sh" slb "$LANE" sess-none >/dev/null || sb17_ok=0
  [ "$(sb_sums)" = "$before" ] || sb17_ok=0
done
check "SB17 렌더는 상태 루트와 설정 디렉터리에 아무것도 쓰지 않고 모두 rc 0" "$sb17_ok" "1"

# SB19. The transcript names the lane for the line but not for the pane, whose
# call carries the session id alone, so the three lines written beside a block
# that has the borrow segment do not have it.
bput borrowed '"five_hour"' "$E"
slrows "SB19 transcript 로 정한 차용" "$(sb_in sess-sb14 "$LANE/projects/p/s.jsonl")" -u CLAUDE_CONFIG_DIR
has "SB19 상태줄은 차용 칸을 그린다 (전제)" "$(slb - "$(sb_in sess-sb14 "$LANE/projects/p/s.jsonl")")" "cc→u3"
hasnt "SB19 세 줄 파일에는 차용 칸이 없다" "$(cat "$WORK/slrows.out")" "cc→u3"
slrows "SB19 환경으로 정한 차용" "$(sb_in sess-sb14 /dev/null)" CLAUDE_CONFIG_DIR="$LANE"
has "SB19 환경으로 정한 차용은 세 줄 파일에도 있다" "$(cat "$WORK/slrows.out")" "cc→u3"
bclear

# JX. The shell match that reads `session_id` and `transcript_path` out of stdin
# gives the value the replaced `sed -n 's/…/\1/p' | head -1` gave, on every
# input below and in two locales. The old pipeline is the oracle, written out
# here; the function under test is lifted out of the script by its own lines,
# so nothing else of the script runs.
jx_def=$(sed -n '/^sl_json_str_into() {/,/^}/p' "$SL")
if [ -n "$jx_def" ]; then
  eval "$jx_def"
  # The old pipeline ended in `| head -1`; its first line is taken here by
  # expansion instead, so the oracle reads every line sed prints.
  jx_oracle() {
    local jx_all
    jx_all=$(printf '%s' "$stdin_json" \
      | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p")
    printf '%s\n' "${jx_all%%$'\n'*}"
  }
  jx_inputs=(
    '{"K":"a","x":{"K":"b"}}'
    $'{\n  "other": 1,\n  "K": "first",\n  "K":"second"\n}'
    $'{"K" \t: \t"spaced"}'
    '{"K":""}'
    '{"other":"K"}'
    ''
    '{"K":"세션-é값"}'
    '{"K":"a\"b","y":2}'
    $'{"K":"x"}\n{"K":"y"}\n'
    '{"K":"*"}'
    '{"K":1,"K":"late"}'
  )
  for jx_loc in C en_US.UTF-8; do
    for jx_key in session_id transcript_path; do
      jx_ok=1; jx_n=0; jx_bad=""
      for stdin_json in "${jx_inputs[@]}"; do
        stdin_json=${stdin_json//\"K\"/\"$jx_key\"}
        jx_want=$(export LC_ALL="$jx_loc"; jx_oracle "$jx_key")
        jx_got=$(export LC_ALL="$jx_loc"; sl_json_str_into "$jx_key" jx_v; printf '%s' "$jx_v")
        jx_n=$((jx_n + 1))
        [ "$jx_got" = "$jx_want" ] || { jx_ok=0; jx_bad="$jx_bad [$jx_n: '$jx_got' != '$jx_want']"; }
      done
      check "JX $jx_key 추출이 옛 sed|head 와 같다 (LC_ALL=$jx_loc, 입력 ${jx_n}개)${jx_bad}" "$jx_ok" 1
    done
  done
  unset stdin_json
else
  bad "JX sl_json_str_into 정의를 statusline.sh 에서 찾지 못했다"
fi

# ---------------------------------------------------------------------------
# OB1-OB11. The observer: the comparison's count, the missing-observer mark,
# when `ensure` is started, the call from the pane, the fast path's processes,
# the one start per 30 seconds, a dormant run, the block's `next`, the pane's
# three lines, and what the fast path takes
# ---------------------------------------------------------------------------
if [ "$SLCMP_ON" = 1 ]; then
  slcmp_n=$(wc -l < "$SLCMP_N" | tr -d ' ')
  slcmp_bad=$(wc -l < "$SLCMP_BAD" | tr -d ' ')
  slcmp_d=$(wc -l < "$SLCMP_D" | tr -d ' ')
  slcmp_x=$(sort -u "$SLCMP_X" | tr '\n' ' ')
  check "OB1 R2 직접·빠른 경로 비교 ${slcmp_n}건 (휴면 ${slcmp_d}건 포함) — 다른 렌더가 없다" "$slcmp_bad" 0
  if [ "$slcmp_d" -ge 1 ]; then ok "OB1 휴면 런의 온전한 블록도 비교했다 (${slcmp_d}건)"
  else bad "OB1 휴면 런의 온전한 블록도 비교했다" "한 건도 없다"; fi
  if [ "$slcmp_n" -ge 50 ]; then ok "OB1 R2 비교가 실제로 돌았다 (${slcmp_n}건)"
  else bad "OB1 R2 비교가 실제로 돌았다" "${slcmp_n}건뿐이다"; fi
  check "OB1 사실 블록을 내지 않은 세션이 없다" "${slcmp_x:-없음}" "없음"
else
  skip "OB1 R2 직접·빠른 경로 비교" "/bin/bash 가 3.2 가 아니라 시계를 스텁으로 고정할 수 없다"
fi

# One run in flight with a fresh heartbeat, so the watcher slot is empty, and a
# pinned copy that serves the observer. Every render here has the switch on and
# the python3 stub first on PATH, so nothing is really started.
XDG_STATE_HOME="$WORK/obstate"; export XDG_STATE_HOME; mkdir -p "$XDG_STATE_HOME"
OBD="$XDG_STATE_HOME/cc-cmds/observer"
fx_mkrun run-ob; fx_ledger_path; fx_session_index sess-ob run-ob
fx_segment S1 실행중
fx_heartbeat 0 5
OB_PROTO="$FX_RUN_DIR/plugin/cc-cmds/orchestrator/observer-protocol"
mkdir -p "${OB_PROTO%/*}"; printf '1\n' > "$OB_PROTO"
obr() { fx_statusline_stdin sess-ob | env -u CI -u CC_CMDS_OBSERVER -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID "$@" PATH="$SLCMP_BIN:$PATH" bash "$SL" 2>/dev/null; }
ob_fresh() { mkdir -p "$OBD"; date -u +%s > "$OBD/ensure.at"; }
ob_calls() { grep -c 'ensure --sl-session sess-ob ' "$SLCMP_PY" 2>/dev/null || true; }
ob_calls_at_least() { [ "$(ob_calls)" -ge "$1" ]; }
ob_wait_calls() {
  # ob_wait_calls <n> — wait for the detached stub to have written n calls,
  # then print the count.
  wait_until ob_calls_at_least "$1"
  ob_calls
}
MARK=" · 관측기 낡음"

ob_fresh; rm -f "$OBD/observer.pid" "$OBD/heartbeat"
has "OB2 네 조건이 모두 서면 — 관측기 낡음 표지" "$(obr)" "$MARK"
hasnt "OB2 스위치를 끄면 표지가 없다" "$(obr CC_CMDS_OBSERVER=off)" "$MARK"
hasnt "OB2 CI 이면 표지가 없다" "$(obr CI=1)" "$MARK"
rm -f "$OB_PROTO"
hasnt "OB2 고정 사본에 observer-protocol 이 없으면 표지가 없다" "$(obr)" "$MARK"
printf '1\n' > "$OB_PROTO"
printf '%d\n' "$$" > "$OBD/observer.pid"; date -u +%s > "$OBD/heartbeat"
hasnt "OB2 관측기가 살아 있고 하트비트가 새로우면 표지가 없다" "$(obr)" "$MARK"
printf '%d\n' $(( $(date -u +%s) - 31 )) > "$OBD/heartbeat"
has "OB2 하트비트가 31초 묵으면 표지" "$(obr)" "$MARK"
true & ob_dead=$!; wait "$ob_dead" 2>/dev/null
printf '%d\n' "$ob_dead" > "$OBD/observer.pid"; date -u +%s > "$OBD/heartbeat"
if kill -0 "$ob_dead" 2>/dev/null; then
  skip "OB2 pid 가 답하지 않으면 표지" "끝난 pid $ob_dead 가 그새 다시 쓰였다"
else
  has "OB2 pid 가 답하지 않으면 표지" "$(obr)" "$MARK"
fi
if [ -x /usr/bin/python3 ]; then
  skip "OB2 python3 이 없으면 표지가 없다" "/usr/bin/python3 가 있어 python3 없는 호스트를 만들 수 없다"
else
  hasnt "OB2 python3 이 없으면 표지가 없다" \
    "$(fx_statusline_stdin sess-ob | env -u CI -u CC_CMDS_OBSERVER PATH="$(dirname "$(command -v jq)"):/bin:/usr/bin" bash "$SL" 2>/dev/null)" "$MARK"
fi
rm -f "$OBD/observer.pid" "$OBD/heartbeat"

# `ensure` at most every 30 seconds, by the epoch in `ensure.at`, which the shell
# that takes the turn writes before it starts anything.
: > "$SLCMP_PY"; ob_fresh
obr >/dev/null; obr >/dev/null; sleep 0.5
check "OB3 ensure.at 이 방금이면 두 번 그려도 ensure 를 띄우지 않는다" "$(ob_calls)" 0
printf '%d\n' $(( $(date -u +%s) - 31 )) > "$OBD/ensure.at"
obr >/dev/null
check "OB3 ensure.at 이 31초 묵으면 ensure 를 한 번 띄운다" "$(ob_wait_calls 1)" 1
rm -f "$OBD/ensure.at"; : > "$SLCMP_PY"
obr >/dev/null
check "OB3 ensure.at 이 없으면 ensure 를 띄운다" "$(ob_wait_calls 1)" 1
printf '%d\n' $(( $(date -u +%s) + 600 )) > "$OBD/ensure.at"; : > "$SLCMP_PY"
obr >/dev/null
check "OB3 ensure.at 이 미래면 ensure 를 띄운다" "$(ob_wait_calls 1)" 1
check "OB3 ensure 인자는 세션·이 스크립트의 절대 경로·대화록이다" \
  "$(grep -m1 'ensure --sl-session sess-ob ' "$SLCMP_PY")" \
  "$repo_root/plugins/cc-cmds/orchestrator/observer.py ensure --sl-session sess-ob --sl-script $SL --sl-transcript /dev/null"
rm -f "$OBD/ensure.at"; : > "$SLCMP_PY"
obr CC_CMDS_OBSERVER=off >/dev/null; obr CI=1 >/dev/null; sleep 0.5
check "OB3 스위치를 끄거나 CI 면 ensure 를 띄우지 않는다" "$(ob_calls)" 0

rm -f "$OBD/ensure.at"; : > "$SLCMP_PY"
ob_pf=$(obr CC_SL_PANE_FIELDS=1); sleep 0.5
check "OB4 패널이 부른 상태줄은 ensure 를 띄우지 않는다" "$(ob_calls)" 0
check "OB4 패널이 부른 상태줄은 등록하지 않는다 (ensure.at 없음)" "$([ -e "$OBD/ensure.at" ] && echo 있음 || echo 없음)" 없음
hasnt "OB4 패널이 부른 상태줄의 줄에는 표지가 없다" "$ob_pf" "$MARK"
check "OB4 CC_SL_PANE_FIELDS 는 등록 인자에 실리지 않는다" \
  "$(grep -c 'PANE_FIELDS' "$SLCMP_PY" 2>/dev/null || true)" 0

# OB8. A run nobody is moving registers like any other, and never carries the
# missing-observer mark although no observer is up.
fx_mkrun run-obd; fx_ledger_path; fx_session_index sess-obd run-obd
fx_segment S1 머지됨; fx_done
OBD_AT=$(( $(date -u +%s) - 7200 ))
perl -e 'my $t = shift; utime $t, $t, @ARGV or die "utime: $!";' "$OBD_AT" "$FX_LEDGER" "$FX_RUN_DIR/done"
mkdir -p "$FX_RUN_DIR/plugin/cc-cmds/orchestrator"; printf '1\n' > "$FX_RUN_DIR/plugin/cc-cmds/orchestrator/observer-protocol"
rm -f "$OBD/ensure.at" "$OBD/observer.pid"; : > "$SLCMP_PY"
obd_line=$(fx_statusline_stdin sess-obd | env -u CI -u CC_CMDS_OBSERVER -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID PATH="$SLCMP_BIN:$PATH" bash "$SL" 2>/dev/null)
obd_called() { grep -q 'ensure --sl-session sess-obd ' "$SLCMP_PY"; }
wait_until obd_called
check "OB8 휴면 런을 그린 상태줄도 ensure 를 한 번 띄운다" "$(grep -c 'ensure --sl-session sess-obd ' "$SLCMP_PY" || true)" 1
check "OB8 휴면 런의 줄에는 관측기 표지가 없다" "$obd_line" "✓ run-obd 종료"
check "OB8 next 를 묻지 않으면 휴면 런은 dormant 블록이다" \
  "$(fx_statusline_stdin sess-obd | CC_SL_FACTS_OUT=1 bash "$SL" 2>/dev/null)" "cc-sl-facts 1${NL_}dormant${TAB_}1"
check "OB8 휴면 런의 next 는 없음을 뜻하는 큰 값이다" \
  "$(fx_statusline_stdin sess-obd | CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 bash "$SL" 2>/dev/null | sed -n "s/^next${TAB_}//p")" 9999999999
rm -f "$OBD"/ensure.*; : > "$SLCMP_PY"

# OB9. `next`, one candidate at a time. The clock is the `date` stub's epoch;
# the ledger growth is 5 seconds old, so its first threshold is 175 seconds out,
# and every other candidate is put nearer than that.
nx_iso() { perl -MPOSIX -e 'print strftime("%Y-%m-%dT%H:%M:%SZ", gmtime($ARGV[0]))' "$1"; }
nx_stamp() { perl -e 'my $t = shift; utime $t, $t, @ARGV or die "utime: $!";' "$@"; }
nx_run() {
  # nx_run — a fresh run in flight with no stage. Sets NX_NOW and NX_G, its
  # ledger growth.
  rm -rf "$XDG_STATE_HOME/cc-cmds/run/run-nx"
  fx_mkrun run-nx; fx_ledger_path; fx_session_index sess-nx run-nx
  fx_segment S1 실행중; fx_heartbeat 0 5
  NX_NOW=$(date -u +%s); NX_G=$(nx_fact grew)
}
nx_fact() {
  # nx_fact <key> [<epoch>] — that key of the block computed at the epoch,
  # NX_NOW without one.
  fx_statusline_stdin sess-nx | env SLCMP_NOW="${2:-$NX_NOW}" PATH="$SLCMP_BIN:$PATH" CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 bash "$SL" 2>/dev/null | sed -n "s/^$1${TAB_}//p"
}
nx_run
check "OB9 성장 — 첫 후보는 성장+180" "$(nx_fact next)" "$((NX_G + 180))"
check "OB9 성장 — 180초를 넘으면 성장+3600" "$(nx_fact next $((NX_G + 180)))" "$((NX_G + 3600))"
check "OB9 성장 — 3600초를 넘으면 후보가 없다" "$(nx_fact next $((NX_G + 3600)))" 9999999999
mkdir -p "$FX_RUN_DIR/apply" "$FX_RUN_DIR/clause-exec"
for f in S1.launch apply/S1.launch clause-exec/C1.launch S1.pid.settling.77; do
  : > "$FX_RUN_DIR/$f"; nx_stamp $((NX_NOW - 10)) "$FX_RUN_DIR/$f"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
  check "OB9 $f — 그 시각+60" "$(nx_fact next)" "$((NX_NOW + 50))"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
  check "OB9 $f — 60초째에는 아직 그 순간이다" "$(nx_fact next $((NX_NOW + 50)))" "$((NX_NOW + 50))"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
  check "OB9 $f — 지나면 다음 후보로 넘어간다" "$(nx_fact next $((NX_NOW + 51)))" "$((NX_G + 180))"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
  rm -f "$FX_RUN_DIR/$f"
done
printf '%s\nx\nrefreshed=%s\nci=-\nreset=S1:%s,S2:%s\ndefer=\nresume=\n' "$$" "$NX_NOW" $((NX_NOW + 20)) $((NX_NOW - 40)) > "$FX_RUN_DIR/relay.live"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
check "OB9 한도 재설정 — 가장 이른 시각+유예" "$(nx_fact next)" "$((NX_NOW + 20))"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
check "OB9 한도 재설정 — 하나가 지나면 다음 것" "$(nx_fact next $((NX_NOW + 20)))" "$((NX_NOW + 80))"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
printf '%s\nx\nrefreshed=%s\nci=-\nreset=-\ndefer=\nresume=%s\n' "$$" "$NX_NOW" $((NX_NOW + 30)) > "$FX_RUN_DIR/relay.live"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
check "OB9 릴레이가 적은 재개 시각" "$(nx_fact next)" "$((NX_NOW + 30))"  # lint-test-clock: disable=clock-margin the date stub injects NX_NOW, so nothing here races the clock
rm -f "$FX_RUN_DIR/relay.live"
fx_row '계정 이전' "기록=픽스처" "결과=대기" "재개 시각=$(nx_iso $((NX_NOW + 70)))"
check "OB9 계정 이전 — 원장의 재개 시각" "$(nx_fact next)" "$((NX_NOW + 70))"

nx_ci() {
  # nx_ci <pid> <observed-at> — a relay of that pid waiting on S1's CI, whose
  # one verdict was observed then.
  printf '%s\tS1\t7\tabc123\t대기\t0\t2\t-\t-\n' "$(nx_iso "$2")" > "$FX_RUN_DIR/checks.observed"
  printf '%s\nx\nrefreshed=%s\nci=S1\nreset=-\ndefer=\nresume=\n' "$1" "$NX_NOW" > "$FX_RUN_DIR/relay.live"
}
nx_run
nx_ci "$$" $((NX_NOW - 200))
check "OB9 CI — 대기 시계+300" "$(nx_fact next)" "$((NX_NOW + 100))"
nx_ci "$$" $((NX_NOW - 5300))
check "OB9 CI — 진전 없음 한도 5400" "$(nx_fact next)" "$((NX_NOW + 100))"
printf '%s\tS1\t7\tabc123\t대기\t0\t1\t-\t-\n' "$(nx_iso $((NX_NOW - 1000)))" >> "$FX_RUN_DIR/checks.observed"
check "OB9 CI — 진전이 있으면 그 시계로 센다" "$(nx_fact next)" "$((NX_G + 180))"
nx_ci "$$" $((NX_NOW - 14300))
printf '%s\tS1\t7\tabc123\t대기\t0\t1\t-\t-\n' "$(nx_iso $((NX_NOW - 1000)))" >> "$FX_RUN_DIR/checks.observed"
check "OB9 CI — 전체 상한 14400" "$(nx_fact next)" "$((NX_NOW + 100))"
true & nx_dead=$!; wait "$nx_dead" 2>/dev/null
if kill -0 "$nx_dead" 2>/dev/null; then
  skip "OB9 CI — 답하지 않는 릴레이" "끝난 pid $nx_dead 가 그새 다시 쓰였다"
else
  nx_ci "$nx_dead" $((NX_NOW - 200))
  check "OB9 CI — 답하지 않는 릴레이의 CI 시계는 읽지 않는다" "$(nx_fact next)" "$((NX_G + 180))"
fi

# OB10. The pane's three lines, and `next` for the pane's own call.
nx_run
slrows "OB10 진행 중 런" "$(fx_statusline_stdin sess-nx)"
slrows "OB10 휴면 런" "$(fx_statusline_stdin sess-obd)"
check "OB10 세 줄 파일은 정확히 세 줄이고 끝 개행이 없다" "$(wc -l < "$WORK/slrows.out" | tr -d ' ')" 2
rm -f "$WORK/slrows.none"
fx_statusline_stdin sess-no-such | CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 CC_SL_PANE_ROWS_OUT="$WORK/slrows.none" bash "$SL" >/dev/null 2>&1
check "OB10 그릴 런이 없으면 세 줄 파일을 만들지 않는다" "$([ -e "$WORK/slrows.none" ] && echo 있음 || echo 없음)" 없음
nx_child() { printf '{"session_id":"sess-nx"}' | env "$@" SLCMP_NOW="$NX_NOW" PATH="$SLCMP_BIN:$PATH" CC_SL_PANE_FIELDS=1 CC_PANE_FACTS_OUT=1 bash "$SL" 2>/dev/null; }
check "OB10 패널이 next 를 물으면 넷째 줄로 cc-sl-next 를 낸다" \
  "$(nx_child CC_FACTS_NEXT=1)" "$(nx_child A=1)${NL_}cc-sl-next${TAB_}$((NX_G + 180))"

# OB11. What the fast path takes and refuses. The index is moved aside, so a
# refused block draws the no-run line.
nx_draw() {
  # nx_draw <block> — the line drawn with that block standing.
  mkdir -p "$OBD/sl"; rm -rf "$OBD/sl/sess-nx.seen"
  printf '%s\n' "$1" > "$OBD/sl/sess-nx.facts"; printf '%d\n' "$$" > "$OBD/observer.pid"
  [ -z "${NX_PRE:-}" ] || "$NX_PRE"
  mv "$XDG_STATE_HOME/cc-cmds/session/sess-nx" "$WORK/sess-nx.aside"
  fx_statusline_stdin sess-nx | env -u CI -u CC_CMDS_OBSERVER PATH="$SLCMP_BIN:$PATH" bash "$SL" 2>"$WORK/nx.err"
  mv "$WORK/sess-nx.aside" "$XDG_STATE_HOME/cc-cmds/session/sess-nx"
  rm -f "$OBD/sl/sess-nx.facts" "$OBD/observer.pid"
}
ob_fresh
nx_block=$(fx_statusline_stdin sess-nx | CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 bash "$SL" 2>/dev/null)
nx_old=$(printf '%s\n' "$nx_block" | grep -v "^next${TAB_}")
has "OB11 next 가 있는 블록으로 그린다" "$(nx_draw "$nx_block")" "run-nx"
check "OB11 빠른 경로가 .seen 에 한 글자를 쓴다" "$(cat "$OBD/sl/sess-nx.seen" 2>/dev/null)" 1
has "OB11 next 가 없는 블록으로도 그린다" "$(nx_draw "$nx_old")" "run-nx"
hasnt "OB11 숫자가 아닌 next 는 거절한다" "$(nx_draw "$nx_old${NL_}next${TAB_}soon")" "run-nx"
check "OB11 거절한 그리기는 .seen 을 쓰지 않는다" "$([ -e "$OBD/sl/sess-nx.seen" ] && echo 있음 || echo 없음)" 없음
hasnt "OB11 빈 next 는 거절한다" "$(nx_draw "$nx_old${NL_}next${TAB_}")" "run-nx"
hasnt "OB11 두 번 나온 next 는 거절한다" "$(nx_draw "$nx_block${NL_}next${TAB_}9999999999")" "run-nx"
hasnt "OB11 모르는 키는 거절한다" "$(nx_draw "$nx_block${NL_}later${TAB_}1")" "run-nx"
nx_seen_dir() { mkdir -p "$OBD/sl/sess-nx.seen"; }
has "OB11 .seen 을 쓸 수 없어도 그린다" "$(NX_PRE=nx_seen_dir nx_draw "$nx_block")" "run-nx"
check "OB11 그때도 표준 오류가 비어 있다" "$(cat "$WORK/nx.err")" ""
rm -rf "$OBD/sl"; rm -f "$OBD"/ensure.*; : > "$SLCMP_PY"

# OB7. ONE START PER 30 SECONDS ON THE WHOLE MACHINE, however slow python3 is
# to come up and however many sessions draw at once. The stub never writes
# `ensure.at`, so a start that relied on python3 to record itself is repeated by
# every draw here.
#
# COUNTED WHEN EVERYTHING HAS SETTLED, NOT AFTER A NAP. `ob_settled` hands
# descriptor 9 of a command substitution to the draws; their background shells
# inherit it, and the substitution ends when the last holder is gone. A stub
# that sleeps closes it first.
#
# THE CLOCK STANDS STILL at the epoch `ob_at` took. On a loaded host ten draws
# can take more than 30 seconds, and a second start is then correct. The `date`
# stub answers that epoch, and where `/bin/bash` is 3.2 the draws run under it
# and read no other clock. A later bash reads `EPOCHSECONDS` first, so there
# `BASH_ENV` names a file that unsets it, which makes it an ordinary variable,
# and gives it the same epoch.
ob_settled() { local _s; _s=$( "$@" 9>&1 >/dev/null ); }
OB_BASH=bash; OB_CLOCK="$WORK/ob-clock"
[ "$SLCMP_ON" = 1 ] && { OB_BASH=/bin/bash; OB_CLOCK=""; }
obs() {
  # obs <sid> [env(1) assignments...] — one draw of that session.
  local s="$1"; shift
  [ -z "$OB_CLOCK" ] || printf 'unset EPOCHSECONDS; EPOCHSECONDS=%s\n' "$OB_NOW" > "$OB_CLOCK.$s"
  fx_statusline_stdin "$s" | env -u CI -u CC_CMDS_OBSERVER -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID "$@" SLCMP_NOW="$OB_NOW" BASH_ENV="${OB_CLOCK:+$OB_CLOCK.$s}" PATH="$SLCMP_BIN:$PATH" "$OB_BASH" "$SL" 2>/dev/null
}
ob_starts() { grep -c 'observer.py ensure --sl-session ' "$SLCMP_PY" 2>/dev/null || true; }
ob_claims() { ls -A "$OBD" 2>/dev/null | grep -c '^ensure\.turn\.' || true; }
ob_at() {
  # ob_at <age> — a clean slate with `ensure.at` that many seconds old. Sets
  # OB_NOW and OB_AT.
  mkdir -p "$OBD"; rm -f "$OBD"/ensure.*; : > "$SLCMP_PY"
  OB_NOW=$(date -u +%s); OB_AT=$((OB_NOW - $1)); printf '%d\n' "$OB_AT" > "$OBD/ensure.at"
}
ob_reap_slow() {
  FX_PIDS="${FX_PIDS:-}$(tr '\n' ' ' < "$SLCMP_PY.pids" 2>/dev/null)"
  fx_reap; : > "$SLCMP_PY.pids"
}
OB_SIDS="sess-ob1 sess-ob2 sess-ob3 sess-ob4 sess-ob5"
for s in $OB_SIDS; do fx_session_index "$s" run-ob; done
ob_in_turn() { local s; for s in $OB_SIDS; do obs "$s" "$@"; done; }
ob_together() { local s; for s in $OB_SIDS; do obs "$s" "$@" & done; wait; }

ob_at 31
ob_settled ob_in_turn OB_STUB=slow; ob_settled ob_in_turn OB_STUB=slow
check "OB7 python3 기동이 느려도 다섯 세션이 두 번씩 그려 ensure 는 한 번이다" "$(ob_starts)" 1
ob_reap_slow

ob_rounds=""
for r in 1 2 3 4 5 6 7 8; do
  ob_at 31; ob_settled ob_together; ob_rounds="$ob_rounds$(ob_starts)/$(ob_claims) "
done
check "OB7 다섯 세션이 함께 그려도 라운드마다 기동 1·남은 표시 0" "$ob_rounds" "1/0 1/0 1/0 1/0 1/0 1/0 1/0 1/0 "

ob_at 31
ob_settled obs sess-ob1 OB_STUB=fail
check "OB7 기동이 실패해도 한 번 띄운 것으로 센다" "$(ob_starts)" 1
ob_settled obs sess-ob2 OB_STUB=fail
check "OB7 실패한 뒤 바로 다시 그려도 늘지 않는다" "$(ob_starts)" 1
# lint-test-clock: disable=clock-margin the draws read the fixed epoch OB_NOW
printf '%d\n' $((OB_NOW - 31)) > "$OBD/ensure.at"
ob_settled obs sess-ob3 OB_STUB=fail
check "OB7 실패하고 30초가 지나면 다시 띄운다" "$(ob_starts)" 2

# A claim left behind. `ensure.at` is aged to the middle of a window, so the
# draw stays in the window the names below count from.
# lint-test-clock: disable=clock-margin the draws read the fixed epoch OB_NOW
ob_at 45; printf '%d\n' $((OB_NOW - 5)) > "$OBD/ensure.turn.$OB_AT.1"
ob_settled obs sess-ob1
check "OB7 같은 창에 5초 된 표시가 있으면 띄우지 않는다" "$(ob_starts)/$(ob_claims)" 0/1
# lint-test-clock: disable=clock-margin the draws read the fixed epoch OB_NOW
ob_at 45; printf '%d\n' $((OB_NOW - 5)) > "$OBD/ensure.turn.$OB_AT.0"
ob_settled obs sess-ob1
check "OB7 옆 창에 5초 된 표시가 있으면 띄우지 않고 제 표시를 거둔다" "$(ob_starts)/$(ob_claims)" 0/1
# lint-test-clock: disable=clock-margin the draws read the fixed epoch OB_NOW
ob_at 45; printf '%d\n' $((OB_NOW - 31)) > "$OBD/ensure.turn.$OB_AT.0"
ob_settled obs sess-ob1
check "OB7 31초 묵은 표시는 넘겨받아 띄우고 표시가 남지 않는다" "$(ob_starts)/$(ob_claims)" 1/0
ob_at 75; : > "$OBD/ensure.turn.$OB_AT.1"
ob_settled obs sess-ob1
check "OB7 바로 앞 창의 빈 표시가 있으면 띄우지 않는다" "$(ob_starts)/$(ob_claims)" 0/1
ob_at 75; : > "$OBD/ensure.turn.$OB_AT.0"
ob_settled obs sess-ob1
check "OB7 두 창 앞의 빈 표시는 넘겨받아 띄운다" "$(ob_starts)/$(ob_claims)" 1/0

# The draw reads its clock first; another session's turn lands before it looks
# at `ensure.at`, which then lies in this draw's future.
if [ "$SLCMP_ON" = 1 ]; then
  ob_at 0; : > "$WORK/ob-date-once"
  ob_settled obs sess-ob1 OB_DATE_ONCE="$WORK/ob-date-once"
  check "OB7 이른 시각을 실제로 읽었다 (전제)" "$([ -e "$WORK/ob-date-once" ] && echo 아니오 || echo 예)" 예
  check "OB7 그리는 사이에 쓰인 ensure.at 은 미래로 보여도 띄우지 않는다" "$(ob_starts)" 0
  check "OB7 그때 ensure.at 은 바뀌지 않는다" "$(cat "$OBD/ensure.at")" "$OB_AT"
else
  skip "OB7 그리는 사이에 쓰인 ensure.at" "/bin/bash 가 3.2 가 아니라 첫 시계 읽기만 이르게 할 수 없다"
fi

for v in CC_PIPELINE_SEGMENT CC_PIPELINE_STAGE_ID; do
  ob_at 31
  ob_settled obs sess-ob1 "$v=S1"
  check "OB7 $v 가 있으면 띄우지 않고 차례도 쓰지 않는다" \
    "$(ob_starts)/$(ob_claims)/$(cat "$OBD/ensure.at")" "0/0/$OB_AT"
done

# A draw whose turn has not come spends no `mkdir`, `mv` or `rm`. The stubs
# record their name and run the real command, so the control below is a real turn.
OBW="$WORK/ob-write-bin"; OBWLOG="$WORK/ob-write.log"; mkdir -p "$OBW"
for c in mkdir mv rm; do
  printf '#!/bin/sh\necho "%s" >> "%s"\nexec "%s" "$@"\n' "$c" "$OBWLOG" "$(command -v "$c")" > "$OBW/$c"
  chmod +x "$OBW/$c"
done
ob_at 0; : > "$OBWLOG"; ob_ls=$(ls -A "$OBD")
PATH="$OBW:$PATH" ob_settled obs sess-ob1
check "OB7 차례가 아닌 그리기는 mkdir·mv·rm 을 부르지 않는다" "$(tr '\n' ' ' < "$OBWLOG")" ""
check "OB7 차례가 아닌 그리기는 관측기 디렉터리를 바꾸지 않는다" \
  "$(ls -A "$OBD") $(cat "$OBD/ensure.at")" "$ob_ls $OB_AT"
ob_at 31; : > "$OBWLOG"
PATH="$OBW:$PATH" ob_settled obs sess-ob1
check "OB7 차례를 얻은 그리기는 mv 하나만 부른다 (대조)" "$(tr '\n' ' ' < "$OBWLOG")" "mv "

# A checkout without `observer-turn.sh`; with it, the same copy starts one.
OBCP="$WORK/ob-copy"; mkdir -p "$OBCP"
cp "$SL" "$LIVENESS" "${SL%/*}/display-tz.sh" "${SL%/*}/observer.py" "$OBCP/"
ob_at 31
has "OB7 observer-turn.sh 가 없어도 줄을 그린다" "$(SL="$OBCP/statusline.sh" obs sess-ob1)" "run-ob"
SL="$OBCP/statusline.sh" ob_settled obs sess-ob1
check "OB7 observer-turn.sh 가 없으면 띄우지 않는다" "$(ob_starts)" 0
cp "${SL%/*}/observer-turn.sh" "$OBCP/"
SL="$OBCP/statusline.sh" ob_settled obs sess-ob1
check "OB7 같은 사본에 observer-turn.sh 를 더하면 띄운다 (대조)" "$(ob_starts)" 1
rm -f "$OBD"/ensure.*; : > "$SLCMP_PY"

# R1. Under a bash 5 the fast path starts no process: PATH is a directory of
# stubs that write their own name, and a command not among them is a `command
# not found` on standard error, which is checked too.
ob_b5=""
for c in /opt/homebrew/bin/bash /usr/local/bin/bash /bin/bash /usr/bin/bash; do
  [ -x "$c" ] || continue
  if [ "$("$c" -c 'printf %s "${BASH_VERSINFO[0]}"' 2>/dev/null)" -ge 5 ] 2>/dev/null; then ob_b5=$c; break; fi
done
if [ -n "$ob_b5" ]; then
  OBLOG="$WORK/ob-exec.log"; : > "$OBLOG"; OBBIN="$WORK/ob-exec-bin"; mkdir -p "$OBBIN"
  for c in date ps jq awk sed cat stat grep tr wc head tail cut sort ls python3 dirname basename find mkdir mv rm env printf sleep; do
    printf '#!/bin/sh\nprintf "%%s\\n" "%s" >> "%s"\nexit 0\n' "$c" "$OBLOG" > "$OBBIN/$c"
    chmod +x "$OBBIN/$c"
  done
  ob_in=$(fx_statusline_stdin sess-ob)
  ob_f=$(printf '%s' "$ob_in" | CC_FACTS_NEXT=1 CC_SL_FACTS_OUT=1 bash "$SL" 2>/dev/null)
  mkdir -p "$OBD/sl"; printf '%s\n' "$ob_f" > "$OBD/sl/sess-ob.facts"
  printf '%d\n' "$$" > "$OBD/observer.pid"; date -u +%s > "$OBD/heartbeat"
  ob_err="$WORK/ob-exec.err"
  ob_out=$(printf '%s' "$ob_in" | env -u CI -u CC_CMDS_OBSERVER PATH="$OBBIN" "$ob_b5" "$SL" 2>"$ob_err")
  has "OB5 bash 5 빠른 경로가 런을 그린다 ($ob_b5)" "$ob_out" "run-ob"
  check "OB5 bash 5 빠른 경로는 외부 명령을 하나도 부르지 않는다" "$(wc -l < "$OBLOG" | tr -d ' ')" 0
  check "OB5 bash 5 빠른 경로의 표준 오류가 비어 있다" "$(cat "$ob_err")" ""
  check "OB5 bash 5 빠른 경로가 프로세스 없이 .seen 을 쓴다" "$(cat "$OBD/sl/sess-ob.seen" 2>/dev/null)" 1
  rm -f "$OBD/sl/sess-ob.facts" "$OBD/sl/sess-ob.seen" "$OBD/observer.pid" "$OBD/heartbeat"
else
  printf 'SKIP: OB5 bash 5 가 없어 빠른 경로 0 프로세스 단언을 건너뛴다\n'
  skipped=$((skipped + 1))
fi

# A real observer, in this state root only: started by `ensure` as the status
# line starts it, it computes the facts block and the next render takes the fast
# path. Stopped on the way out whatever happens.
if command -v python3 >/dev/null 2>&1; then
  OBPY="$repo_root/plugins/cc-cmds/orchestrator/observer.py"
  trap 'XDG_STATE_HOME="$WORK/obstate" python3 "$OBPY" stop >/dev/null 2>&1; fx_reap; chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
  rm -rf "$OBD"
  # The observer starts nothing from a pipeline stage's environment, and this
  # suite is run from one, so the start drops the stage's names too.
  env -u CI -u CC_CMDS_OBSERVER -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID \
    python3 "$OBPY" ensure --sl-session sess-ob --sl-script "$SL" \
    --sl-transcript /dev/null </dev/null >/dev/null 2>&1
  wait_until test -s "$OBD/sl/sess-ob.facts"
  if [ -s "$OBD/sl/sess-ob.facts" ]; then
    ok "OB6 실제 관측기가 이 세션의 사실 블록을 쓴다"
    check "OB6 사실 블록의 첫 줄" "$(head -1 "$OBD/sl/sess-ob.facts")" "cc-sl-facts 1"
    ob_direct=$(fx_statusline_stdin sess-ob | bash "$SL" 2>/dev/null)
    mv "$XDG_STATE_HOME/cc-cmds/session/sess-ob" "$WORK/sess-ob.aside"
    ob_fast=$(fx_statusline_stdin sess-ob | env -u CI -u CC_CMDS_OBSERVER PATH="$SLCMP_BIN:$PATH" bash "$SL" 2>/dev/null)
    mv "$WORK/sess-ob.aside" "$XDG_STATE_HOME/cc-cmds/session/sess-ob"
    check "OB6 실제 관측기의 사실 블록으로 그린 줄이 직접 경로와 같다 (시계 칸 제외)" \
      "$(printf '%s\n' "$ob_fast" | strip_clock)" "$(printf '%s\n' "$ob_direct" | strip_clock)"
  else
    bad "OB6 실제 관측기가 이 세션의 사실 블록을 쓴다" "공용 상한 안에 $OBD/sl/sess-ob.facts 가 생기지 않았다"
  fi
  python3 "$OBPY" stop >/dev/null 2>&1
  wait_until test ! -e "$OBD/observer.pid"
  check "OB6 stop 뒤에 observer.pid 가 남지 않는다" "$([ -e "$OBD/observer.pid" ] && echo 남음 || echo 없음)" 없음
else
  skip "OB6 실제 관측기" "python3 이 없다"
fi
XDG_STATE_HOME="$WORK/state"; export XDG_STATE_HOME

printf '\n통과 %s · 실패 %s · 건너뜀 %s\n' "$passed" "$failed" "$skipped"
[ "$failed" -eq 0 ]
