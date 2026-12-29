#!/usr/bin/env bash
# statusline.sh — the one line the harness renders for this session.
#
# TOTALITY IS THE CONTRACT, not a nicety. This runs on every render in whatever
# directory the user happens to be in, so there is no failure it may propagate:
# a missing `jq`, a truncated stdin, an unreadable run directory and an absent
# sibling library all have to come out as a valid line and `exit 0`. `set -e` is
# deliberately absent for the same reason — an unguarded non-zero from any of
# the dozen reads below would otherwise leave the harness with no line at all.
#
# THE SIBLING SOURCE IS THE HOLE THE INSTALLED GUARD CANNOT SEE. The command in
# `settings.json` tests `[ -x statusline.sh ]`, which passes on a partial
# checkout that has this file and not `liveness.sh`; the source then fails and
# without the guard below there would be neither output nor fallback. Every
# caller EXECUTES this file — the agreement suite runs it as `bash "$SL"` — and
# none sources it; one could not, because stdin is read before the sibling
# source. The resolution still uses `$BASH_SOURCE` rather than `$0`, which costs
# nothing and names this file under either seam.
#
# DRAWING WRITES NOTHING. No state the line is drawn from is written here. What
# this file writes is all in the observer's own directory. When 30 seconds have
# passed since the last one, a background shell takes the turn to start the
# observer through `observer-turn.sh`, which touches `ensure.at` and its claim
# file; and a line drawn from the observer's block marks its session as seen.
# Asked for them by the observer, it also writes the pane's rows to the file the
# observer names.
#
# Every run predicate comes from `liveness.sh`, which
# exists so that this file, the watcher and the gate answer "is this run still
# going?" with one implementation instead of three that drift. The one verdict
# that does not is the borrow segment's: it is a jq-free mirror of
# `rt_borrow_read` in `route.sh`, and the suite's live route equivalence cases
# are what tie the two together.
#
# A FINISHED RUN THAT CANNOT WIN IS NOT JUDGED, AND THAT IS COMPUTED, NOT
# CACHED. The selection below screens out dormant runs — no pid that answers,
# no ledger or heartbeat inside the dormancy window, no account wait still
# ahead — from the records, the file times and the process table on every call,
# and judges one only when it could still take the line. Nothing is kept between calls, so a ledger that grows again puts its
# run back into the judgement on the next render.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`, no `wait -n`.
# No `date -r` or `date -d` either: the two date implementations disagree on
# both, so the one epoch this file formats goes through the shell arithmetic of
# `display-tz.sh`, in the display zone the pane and the feed also use.

set -uo pipefail

# The "no run" line and the fallback line are THE SAME BYTES ON A MACHINE WHERE
# THE APPLY FOUND A COMMAND TO REPLACE, deliberately, and that scope is part of
# the claim rather than a caveat on it. There the replaced command becomes the
# wrapper's `||` fallback, so a session with no run of its own renders exactly
# what was on screen before this script was ever installed — installing it is
# invisible until it has something to say, and every degraded path lands on that
# one shape rather than on a second, subtly different one a reader would have to
# learn.
#
# ON A MACHINE THAT HAD NO STATUS LINE THE TWO ARE NOT THE SAME BYTES, and that
# difference is accepted rather than repaired. The fallback there is `true` and
# emits nothing while this line emits its glyph, so the two branches of the
# installed guard are separable by output alone — which is exactly what lets the
# installer's pre-commit verify run tell a live guard from a dead one, and that
# first install is the only path it still runs on. Matching the bytes would buy
# an invisibility nobody on that machine can observe, since there was no previous
# line to be invisible against, and would pay for it with the one check that
# catches a guard installed permanently false.
#
# THAT PROMISE IS SCOPED TO "NO BORROW TO SHOW". When the borrow verdict below
# is "nothing", every path prints today's bytes exactly. Otherwise the output is
# today's output with exactly the borrow segment appended — with one exception:
# the 도는중 arm may drop more of its run slots so that the borrow mark fits.
#
# THE FORMAT STRING IS COPIED FROM THE COMMAND THIS REPLACES, escapes included.
# The colour is not decoration: for the population above, a version of this line
# without the escapes gives "nothing to say" two different renderings — the
# second shape the first paragraph exists to prevent, reintroduced by the very
# function meant to prevent it. The suite reads the reference out of the install
# target and runs it rather than transcribing the bytes, because a transcription
# is how the escapes went missing here while every case stayed green.
#
# No trailing newline: the command this replaces ends its format string at `%s`,
# and the suite asserts byte-identity against that output. The installer's verify
# run asserts nothing of the kind — its five conditions ask whether a line can be
# rendered at all, not whether it matches a particular one.
emit_fallback() {
  printf '\033[36m[cc🎨]\033[0m %s' "${PWD##*/}"
}

# A whole-slot budget, because there is no width to measure against: `$COLUMNS`
# is not exported into a child and `tput cols` answers a wrong number with a
# success code. Overflow drops low-priority slots ENTIRELY — a glyph cut in half
# is worse than a fact omitted. The order is the borrow detail first (its clock
# or its gloss), then the 도는중 kind, then the elapsed; the borrow MARK is never
# dropped, so a line may run past the budget. Every judgement is the one sum
# `${#line} + ${#SL_BORROW_SEG}`, and the watcher slot is not in it — the
# undercount is at most ` · 워처 미기동`. Defined up here because the fallback
# exits below already measure against it.
CC_SL_BUDGET=72

# ---------------------------------------------------------------------------
# The borrow segment.
# ---------------------------------------------------------------------------
#
# A SUFFIX AND NOTHING ELSE. While cc-lane has lent this lane another account,
# every line this script prints — the fallback, the no-run line, every run arm —
# gets ` · <mark>[<detail>]` after the bytes it prints today; with nothing to
# show the segment is the empty string and the output is today's to the byte.
# It is computed once, before the first exit, because the two exits just below
# fire before the sibling source — and for the same reason nothing here comes
# from `liveness.sh`, so a partial checkout still shows it.
#
# THE READER MIRRORS `rt_borrow_read` IN route.sh, WITHOUT jq. Spawning
# `route.sh borrow-read` costs jq and route.sh every ten seconds and breaks the
# no-jq property the suite pins. The mirror is SOUND on every input: whenever it
# shows a segment, `borrow-read` names the same state and the same donor. It is
# complete only over the grammar cc-lane writes. Outside it — over 64 KiB, raw
# tabs or a CRLF layout, a backslash in one of the five verdict strings,
# surrogate escapes, numbers only jq accepts, nesting past 32 — it shows nothing
# where route may say borrowing, and the suite pins each of those as a one-way
# row. The direction of error is always "show nothing".

SL_BORROW_SCHEMA='"cc-lane-borrow v1"'
# One alternative per JSON token, the last one a single stray byte, so that
# anything outside the grammar becomes a junk token the walker refuses.
SL_BORROW_TOK='"([^"\\]|\\["\\/bfnrt]|\\u[0-9a-fA-F]{4})*"|-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?|true|false|null|[^[:space:]]'
# Raw C0 bytes other than LF. grep does not decode octal escapes, so the class is
# built by the shell.
SL_BORROW_C0=$'[\001-\011\013-\037]'

sl_borrow_path() {
  # sl_borrow_path — SL_BFILE is the record's absolute path, by the rule of
  # `route__borrow_path`: a non-empty `XDG_STATE_HOME`, else a non-empty `HOME`
  # under `.local/state`, and only when that base is absolute. The `:-` idiom the
  # run index uses below is NOT reused: it accepts a relative XDG and turns an
  # empty `HOME` into `/.local/state`.
  SL_BFILE=
  local base
  if [ -n "${XDG_STATE_HOME:-}" ]; then
    base="$XDG_STATE_HOME"
  elif [ -n "${HOME:-}" ]; then
    base="$HOME"
  else
    return 1
  fi
  case "$base" in
    /*) ;;
    *) return 1 ;;
  esac
  if [ -z "${XDG_STATE_HOME:-}" ]; then base="$base/.local/state"; fi
  SL_BFILE="$base/cc-lane/borrow.json"
}

sl_borrow_key() {
  # sl_borrow_key <key token> — SL_BKEY is the key as the walker's paths spell it.
  #
  # jq decodes keys, so a key that spells one of its letters as a unicode escape
  # IS that key to route, and a later duplicate spelled that way would override
  # the verdict behind this reader's back. So a
  # key carrying an escape is decoded just far enough to tell whether it names a
  # field the verdict reads. Every such field is spelled in `[a-z_]`; an escape
  # decoding to anything else becomes `#`, which none of them contains.
  local k="$1" out="" c h i=0 n code
  local lower=abcdefghijklmnopqrstuvwxyz
  case "$k" in
    *\\*) ;;
    *) SL_BKEY="$k"; return 0 ;;
  esac
  k=${k#\"}; k=${k%\"}
  n=${#k}
  while [ "$i" -lt "$n" ]; do
    c=${k:$i:1}
    if [ "$c" != '\' ]; then
      out="$out$c"; i=$((i + 1)); continue
    fi
    if [ "${k:$((i + 1)):1}" = u ]; then
      h=${k:$((i + 2)):4}
      code=$((16#$h))
      if [ "$code" -eq 95 ]; then out="${out}_"
      elif [ "$code" -ge 97 ] && [ "$code" -le 122 ]; then out="$out${lower:$((code - 97)):1}"
      else out="${out}#"; fi
      i=$((i + 6))
    else
      out="${out}#"; i=$((i + 2))
    fi
  done
  SL_BKEY="\"$out\""
}

sl_borrow_walk() {
  # sl_borrow_walk — the grammar, over the caller's `toks`, filling the caller's
  # `s_*` and `donor_obj`. A frame stack of indexed arrays, one top-level object,
  # nothing after it, depth at most 32. Leaves are recorded by key path; a
  # duplicate key's last value wins and a value that starts again clears what was
  # recorded under it, both as jq does. Returns 1 on the first token the grammar
  # refuses.
  #
  # Array elements are always read as `${a[i]-}`: under `set -u` a missing one is
  # an "unbound variable" that ends this script with no line and rc 1, which the
  # totality contract above forbids.
  local tok IFS=$'\n'
  for tok in $toks; do
    case "$exp" in
      DONE) return 1 ;;
      V|VE)
        if [ "$exp" = VE ] && [ "$tok" = ']' ]; then
          d=$((d - 1))
          if [ "$d" -eq 0 ]; then exp=DONE; else exp=CE; fi
          continue
        fi
        if [ "$d" -eq 0 ] && [ "$tok" != '{' ]; then return 1; fi
        case "$vpath" in
          '."schema"') s_schema= ;;
          '."state"') s_state= ;;
          '."lane_config_dir"') s_lane= ;;
          '."donor"') s_did=; s_ddir=; donor_obj=0 ;;
          '."donor"."id"') s_did= ;;
          '."donor"."config_dir"') s_ddir= ;;
          '."trigger_window"') s_tw= ;;
          '."home_windows"') s_r5=; s_r7= ;;
          '."home_windows"."five_hour"'|'."home_windows"."five_hour"."resets_at_epoch"') s_r5= ;;
          '."home_windows"."seven_day"'|'."home_windows"."seven_day"."resets_at_epoch"') s_r7= ;;
        esac
        case "$tok" in
          '{')
            d=$((d + 1)); [ "$d" -le 32 ] || return 1
            ST_T[$d]=o; ST_P[$d]="$vpath"; ST_K[$d]=
            if [ "$vpath" = '."donor"' ] && [ "$d" -eq 2 ]; then donor_obj=1; fi
            exp=KE
            continue
            ;;
          '[')
            d=$((d + 1)); [ "$d" -le 32 ] || return 1
            ST_T[$d]=a; ST_P[$d]="$vpath"; ST_K[$d]=
            vpath="$vpath[]"
            exp=VE
            continue
            ;;
          # A multi-byte token starting with a digit or `-` can only be the
          # number alternative's, so its shape is already the grammar's; a single
          # stray `-` is not.
          '"'*'"'|true|false|null|[0123456789]|[-0123456789]?*) ;;
          *) return 1 ;;
        esac
        case "$vpath" in
          '."schema"') s_schema="$tok" ;;
          '."state"') s_state="$tok" ;;
          '."lane_config_dir"') s_lane="$tok" ;;
          '."donor"."id"') s_did="$tok" ;;
          '."donor"."config_dir"') s_ddir="$tok" ;;
          '."trigger_window"') s_tw="$tok" ;;
          '."home_windows"."five_hour"."resets_at_epoch"') s_r5="$tok" ;;
          '."home_windows"."seven_day"."resets_at_epoch"') s_r7="$tok" ;;
        esac
        if [ "$d" -eq 0 ]; then exp=DONE; else exp=CE; fi
        ;;
      KE|K)
        if [ "$exp" = KE ] && [ "$tok" = '}' ]; then
          d=$((d - 1))
          if [ "$d" -eq 0 ]; then exp=DONE; else exp=CE; fi
          continue
        fi
        case "$tok" in
          '"'*'"') sl_borrow_key "$tok"; ST_K[$d]="$SL_BKEY"; exp=C ;;
          *) return 1 ;;
        esac
        ;;
      C)
        [ "$tok" = ':' ] || return 1
        vpath="${ST_P[$d]-}.${ST_K[$d]-}"
        exp=V
        ;;
      CE)
        case "$tok" in
          ',')
            if [ "${ST_T[$d]-}" = o ]; then exp=K; else exp=V; vpath="${ST_P[$d]-}[]"; fi
            ;;
          '}')
            [ "${ST_T[$d]-}" = o ] || return 1
            d=$((d - 1))
            if [ "$d" -eq 0 ]; then exp=DONE; else exp=CE; fi
            ;;
          ']')
            [ "${ST_T[$d]-}" = a ] || return 1
            d=$((d - 1))
            if [ "$d" -eq 0 ]; then exp=DONE; else exp=CE; fi
            ;;
          *) return 1 ;;
        esac
        ;;
      *) return 1 ;;
    esac
  done
  [ "$exp" = DONE ] && [ "$d" -eq 0 ]
}

sl_borrow_read() {
  # sl_borrow_read <file> — the verdict on an already-guarded record. Returns 0
  # and sets SL_B_STATE (intent, borrowed or returning), SL_B_LANE, SL_B_DID,
  # SL_B_DDIR and SL_B_RESET (an epoch, or empty) when route would call the
  # record borrowing; returns 1 with all five empty otherwise.
  SL_B_STATE=; SL_B_LANE=; SL_B_DID=; SL_B_DDIR=; SL_B_RESET=
  local f="$1" toks rc exp=V d=0 vpath="" k
  local s_schema="" s_state="" s_lane="" s_did="" s_ddir="" s_tw="" s_r5="" s_r7="" donor_obj=0
  local -a ST_T ST_P ST_K
  ST_T=(); ST_P=(); ST_K=()
  # Byte refusals over the whole file: raw C0 other than LF, and a surrogate
  # escape. jq takes a tab or a CR as whitespace; this reader does not, which is
  # one of the named one-way rows.
  if LC_ALL=C grep -q -e "$SL_BORROW_C0" -e '\\u[dD][89a-fA-F]' "$f" 2>/dev/null; then
    return 1
  fi
  toks=$(LC_ALL=C grep -o -E "$SL_BORROW_TOK" "$f" 2>/dev/null) || return 1
  [ -n "$toks" ] || return 1
  # The walker splits on newlines with globbing off: `*` is a junk token the
  # grammar must see as itself, not as the working directory.
  set -f
  sl_borrow_walk; rc=$?
  set +f
  [ "$rc" -eq 0 ] || return 1
  # The predicate, on raw tokens. The three strings used as values must carry no
  # backslash: decoding them would buy nothing cc-lane writes, and a quote or a
  # backslash could not pass the id check anyway. schema and state are compared
  # with exact literals, so an escape there already fails.
  [ "$s_schema" = "$SL_BORROW_SCHEMA" ] || return 1
  case "$s_state" in
    '"intent"'|'"borrowed"'|'"returning"') ;;
    *) return 1 ;;
  esac
  [ "$donor_obj" = 1 ] || return 1
  for k in "$s_lane" "$s_did" "$s_ddir"; do
    case "$k" in
      *\\*|'""') return 1 ;;
      '"'*'"') ;;
      *) return 1 ;;
    esac
  done
  SL_B_STATE=${s_state//\"/}
  SL_B_LANE=${s_lane#\"}; SL_B_LANE=${SL_B_LANE%\"}
  SL_B_DID=${s_did#\"}; SL_B_DID=${SL_B_DID%\"}
  SL_B_DDIR=${s_ddir#\"}; SL_B_DDIR=${SL_B_DDIR%\"}
  # The reset is the epoch of the window the trigger names, and only a plain
  # integer of at most twelve digits. Any other trigger, or any other value, is
  # "no value": the clock goes and the mark stays.
  case "$s_tw" in
    '"five_hour"') k="$s_r5" ;;
    '"seven_day"') k="$s_r7" ;;
    *) k="" ;;
  esac
  case "$k" in
    ''|*[!0123456789]*) ;;
    *) [ "${#k}" -le 12 ] && SL_B_RESET="$k" ;;
  esac
  return 0
}

sl_borrow_clock() {
  # sl_borrow_clock — SL_BORROW_CLOCK for the lane view of `borrowed`, or empty.
  # The time is in the display zone (`CC_CMDS_AUTOPILOT_TZ`, KST by default) and
  # carries no zone label — the line's width budget is tight. The host `TZ` has
  # no say, so this clock and the pane agree for one setting. Output of any
  # other shape is no clock. With no helper loaded (`SL_DTZ` unset) the clock is
  # empty and the rest of the segment still draws. "Within 24 hours" is strict:
  # exactly 86400 seconds out as `HH:MM` would read as now.
  #
  # The two inputs the clock is drawn from are kept as well, for the facts block:
  # SL_BORROW_RESET is the epoch whenever a clock was asked for, and
  # SL_BORROW_MDHM the formatted date when it had the shape drawn below. The
  # fast path draws the same clock from them and its own current time.
  SL_BORROW_CLOCK=; SL_BORROW_RESET=; SL_BORROW_MDHM=
  local e="$SL_B_RESET" now out
  [ -n "$e" ] || return 0
  [ "${SL_DTZ:-0}" = 1 ] || return 0
  now=$(date -u +%s)
  case "$now" in
    ''|*[!0123456789]*) return 0 ;;
  esac
  SL_BORROW_RESET=$e
  if [ "$e" -le "$now" ]; then
    SL_BORROW_CLOCK="홈 리셋 지남"
    return 0
  fi
  out=$(cc_display_mdhm "$e" 2>/dev/null)
  case "$out" in
    [0-9][0-9]/[0-9][0-9]\ [0-9][0-9]:[0-9][0-9])
      SL_BORROW_MDHM=$out
      if [ $((e - now)) -lt 86400 ]; then
        SL_BORROW_CLOCK="홈 ${out#* }"
      else
        SL_BORROW_CLOCK="홈 $out"
      fi
      ;;
  esac
}

sl_json_str_into() {
  # sl_json_str_into <key> <var> — sets <var> to the string value of "<key>" in
  # `stdin_json`, or to empty. It is the value
  # `sed -n 's/.*"<key>"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1`
  # gives, without its three processes: the first line that matches, and on that
  # line the last occurrence, because the leading `.*` is the longest one and
  # the trailing `.*` makes the whole line the match, as it is for sed. The
  # lines are split on newlines with globbing off, not read from a here-document,
  # which bash 3.2 backs with a temporary file. The pattern sits in a variable
  # and is used unquoted, the one spelling bash 3.2 and later read alike.
  local re line IFS=$'\n'
  re='^.*"'"$1"'"[[:space:]]*:[[:space:]]*"([^"]*)".*$'
  printf -v "$2" '%s' ''
  set -f
  for line in $stdin_json; do
    if [[ $line =~ $re ]]; then
      printf -v "$2" '%s' "${BASH_REMATCH[1]}"
      break
    fi
  done
  set +f
}

sl_borrow_compute() {
  # sl_borrow_compute — SL_BORROW_SEG (the full segment) and SL_BORROW_SHORT (the
  # same with its detail dropped), both empty when there is nothing to show.
  #
  # WHOSE SESSION THIS IS. A non-empty `CLAUDE_CONFIG_DIR` is the session's
  # config directory; otherwise `transcript_path` on stdin names it when it
  # starts with one of the record's two directories plus `/projects/`. Both
  # compares are exact strings — no trailing-slash trim, no realpath — as route's
  # own mark is. The lane view wins when both match. Only `donor.config_dir` is
  # the donor: the record's `donor.group` names accounts that lent nothing.
  #
  # A session with no record pays two tests and no fork; the transcript is read
  # only past the file guard for that reason.
  SL_BORROW_SEG=; SL_BORROW_SHORT=; SL_BORROW_RESET=; SL_BORROW_MDHM=; SL_BORROW_CLK=0
  local f n cfg="${CLAUDE_CONFIG_DIR-}" tp="" view="" id mark="" detail=""
  sl_borrow_path || return 0
  f="$SL_BFILE"
  # Before opening: a symlink is nothing, and so is anything not a readable
  # regular file — a FIFO is never opened. The size bounds the parse.
  [ -L "$f" ] && return 0
  { [ -f "$f" ] && [ -r "$f" ]; } || return 0
  n=$(( $( { wc -c < "$f"; } 2>/dev/null ) ))
  { [ "$n" -ge 1 ] && [ "$n" -le 65536 ]; } || return 0
  if [ -n "$cfg" ]; then
    # A substring prefilter, deliberately unquoted: it cannot reject a record the
    # exact compare below would accept.
    grep -qF -- "$cfg" "$f" 2>/dev/null || return 0
  else
    sl_json_str_into transcript_path tp
    [ -n "$tp" ] || return 0
  fi
  sl_borrow_read "$f" || return 0
  if [ -n "$cfg" ]; then
    if [ "$cfg" = "$SL_B_LANE" ]; then view=lane
    elif [ "$cfg" = "$SL_B_DDIR" ]; then view=donor
    fi
  else
    case "$tp" in
      "$SL_B_LANE"/projects/*) view=lane ;;
      "$SL_B_DDIR"/projects/*) view=donor ;;
    esac
  fi
  [ -n "$view" ] || return 0
  # The donor id goes on the terminal only in a shape that cannot carry an
  # escape or a control byte. The class is spelled out rather than ranged, since
  # a range in a UTF-8 locale follows collation and can admit other letters.
  id="$SL_B_DID"
  case "$id" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) id='?' ;;
  esac
  [ "${#id}" -le 32 ] || id='?'
  if [ "$view" = lane ]; then
    case "$SL_B_STATE" in
      intent) mark="cc→${id}?"; detail=" (차용 확인 중)" ;;
      borrowed)
        mark="cc→${id}"
        SL_BORROW_CLK=1
        sl_borrow_clock
        if [ -n "$SL_BORROW_CLOCK" ]; then detail=" · ${SL_BORROW_CLOCK}"; fi
        ;;
      returning) mark="cc←${id}"; detail=" (반환 중)" ;;
    esac
  else
    case "$SL_B_STATE" in
      intent) mark="빌려 줌→cc?"; detail=" (차용 확인 중)" ;;
      borrowed) mark="빌려 줌→cc" ;;
      returning) mark="빌려 줌←cc"; detail=" (반환 중)" ;;
    esac
  fi
  [ -n "$mark" ] || return 0
  SL_BORROW_SHORT=" · ${mark}"
  SL_BORROW_SEG="${SL_BORROW_SHORT}${detail}"
}

sl_exit_fallback() {
  # sl_exit_fallback — every early exit, so the fallback carries the segment too.
  # The width judged is the fallback's visible text; its two escapes print
  # nothing.
  #
  # In the facts mode the same exits mean "no run line to precompute": the
  # observer reads `dormant` and drops this session's registration.
  if [ "${CC_SL_FACTS_OUT:-}" = 1 ]; then
    printf 'cc-sl-facts 1\ndormant\t1\n'; exit 0
  fi
  local fb="[cc🎨] ${PWD##*/}"
  if [ $(( ${#fb} + ${#SL_BORROW_SEG} )) -gt "$CC_SL_BUDGET" ]; then
    SL_BORROW_SEG="$SL_BORROW_SHORT"
  fi
  emit_fallback; printf '%s' "$SL_BORROW_SEG"; exit 0
}

# The staleness mark, and why it is not the watcher's.
#
# 180 seconds is now the ORDER BOUNDARY, and it stopped being free to get wrong.
# It separates rank 3 from rank 4 — a run whose ledger moved inside the mark
# stands above one that did not, and BOTH of them stand above every finished run
# in this session. What getting it wrong costs is therefore no longer the
# screen: it is the order and the glyph among the runs that are still going.
# `CC_SL_ABANDON` is the mark that hands the line to a finished run, and this
# one is not.
#
# The watcher's stall arm still sits at 1200 because what IT writes is a ledger
# row that only a person's resolving row takes back. Two different costs, two
# constants; pinning them to each other is the one change this file must never
# accept, and the boundary above makes that more true rather than less.
CC_SL_STALL=180

# Past this, a quiet run is not stalled but abandoned. It is the render boundary
# AND the order boundary: 정지경고 ranks above 종단 and 버려짐 ranks below it, so
# crossing this mark is precisely what drops a quiet run beneath every finished
# run in the session. Passed explicitly on every call so this consumer and the
# watcher cannot grade one run by two thresholds; the default lives beside
# `cc_run_state` in `liveness.sh` and is the same number.
#
# Not finely tuned, and it must not be read as if it were. Sweeping the
# threshold from 300 to 86400 moved the abandoned count on this host from 73 to
# 71 — under a day's idle tops out at 82804s and over a day's starts at
# 145549s, so the whole range between them is empty. Any value above the 900s
# floor (below it, an existing case that pins a 900s-idle run to 정지경고 goes
# red) gives the same verdicts here.
CC_SL_ABANDON=3600

# Twice the watcher's pinned `--interval`. The launch line fixes that value at
# 60 precisely so this threshold can be read off a contract instead of guessed.
CC_SL_HEARTBEAT_STALE=120

age_phrase() {
  # age_phrase <seconds> — SL_AGE is a short human duration.
  local s="$1"
  if   [ "$s" -lt 60 ];   then printf -v SL_AGE '%s초 전' "$s"
  elif [ "$s" -lt 3600 ]; then printf -v SL_AGE '%s분 전' "$((s / 60))"
  else                         printf -v SL_AGE '%s시간 전' "$((s / 3600))"
  fi
}

# ---------------------------------------------------------------------------
# Drawing, shared by both paths.
# ---------------------------------------------------------------------------
#
# THE LINE IS DRAWN FROM FACTS AND A CLOCK, AND FROM NOTHING ELSE. What the
# selection below settles — the run, its token, the approvals it waits on, the
# stage that is up and its kind — is a fact that holds until a file changes or a
# threshold passes. What moves every second — the ledger age, the watcher
# verdict, the stage's elapsed time and the borrow clock's "within a day" — is
# computed here against `now`. The direct path sets the facts itself and calls
# this in the same process; the fast path reads the same facts from the block the
# observer precomputed. One function draws both, so the bytes cannot drift.

sl_etime_secs_into() {
  # sl_etime_secs_into <etime> <var> — sets <var> to the seconds an `etime` of
  # the shape `[[D-]HH:]MM:SS` names, or to empty for any other shape.
  local e="$1" d=0 h=0 m s
  printf -v "$2" '%s' ''
  case "$e" in
    *-*)
      d=${e%%-*}; e=${e#*-}
      case "$d" in ''|*[!0123456789]*) return 1 ;; esac
      ;;
  esac
  case "$e" in
    [0123456789][0123456789]:[0123456789][0123456789]:[0123456789][0123456789])
      h=${e:0:2}; m=${e:3:2}; s=${e:6:2} ;;
    [0123456789][0123456789]:[0123456789][0123456789])
      [ "$d" = 0 ] || return 1
      m=${e:0:2}; s=${e:3:2} ;;
    *) return 1 ;;
  esac
  printf -v "$2" '%s' "$(( ((10#$d * 24 + 10#$h) * 60 + 10#$m) * 60 + 10#$s ))"
}

sl_elapsed_into() {
  # sl_elapsed_into <seconds> <var> — the `ps -o etime=` spelling of a duration.
  local t="$1" d h m s
  [ "$t" -ge 0 ] || t=0
  d=$((t / 86400)); h=$((t % 86400 / 3600)); m=$((t % 3600 / 60)); s=$((t % 60))
  if   [ "$d" -gt 0 ]; then printf -v "$2" '%d-%02d:%02d:%02d' "$d" "$h" "$m" "$s"
  elif [ "$h" -gt 0 ]; then printf -v "$2" '%02d:%02d:%02d' "$h" "$m" "$s"
  else                      printf -v "$2" '%02d:%02d' "$m" "$s"
  fi
}

sl_render() {
  # sl_render — prints the line from the facts in `best_rid`, `best_state`,
  # `best_wait`, `best_live`, `grew`, `hb`, `sl_wpid`, `pend`, `w`, `seg`,
  # `kind`, `elapsed`, `sl_stale_mark` and the borrow segment, judged against
  # `now`.
  local a line arm age_slot wait_slot watch_slot watch_v
  # The ledger's age comes from the watcher's heartbeat when there is one, and
  # from the ledger's own mtime when there is not. Measured 2026-09-07: 61 of 62
  # runs in flight published no `마지막성장`, so on the heartbeat alone this slot
  # was empty for almost every run that needed it — and an age-less line reads as
  # "just started" on a run that has been quiet for a day. Reading an mtime is
  # still not a write, so the property this file rests on is untouched. An absent
  # value on BOTH means nothing has been recorded at all, which is why every use
  # below is guarded rather than defaulted to zero.
  age_slot=""
  if [ -n "$grew" ]; then
    # CLAMPED, AND CLAMPED HERE RATHER THAN AT THE SOURCE. A ledger mtime in the
    # future is not hypothetical — one run on this host measured 28 seconds ahead
    # — and the mtime fallback above put a `grew` on far more runs than the
    # heartbeat field ever did, so the exposure grew with it. Without this the
    # line says `원장 -72초 전` while `cc_run_state`, which clamps the very same
    # value, calls the run 진행중: two axes disagreeing about one run's sign. The
    # slot is shared, so this one place covers 승인대기, 정지경고, 버려짐, 진행중
    # and the 도는중 else branch. Clamping inside `cc_ledger_growth_at` would let
    # both consumers inherit it, but that function has no `now` and would spend a
    # `date` fork per call — once per indexed run per ten-second tick, twelve of
    # them on a twelve-run session. Measure that before moving it.
    a=$((now - grew))
    [ "$a" -lt 0 ] && a=0
    age_phrase "$a"
    age_slot=" · 원장 $SL_AGE"
  fi

  # What holds a run that has no stage up: `cc_run_state` names it, and this
  # line only repeats the word.
  wait_slot=""; [ -n "$best_wait" ] && wait_slot=" · $best_wait"

  # `watch.pid` is what keeps "has not come up yet" from collapsing into "died".
  # Without it both render as silence, and silence from a watcher that was never
  # started means something different to the person reading this at 3am.
  #
  # `watch_v` is the same verdict as a word for the pane's field row, set beside
  # each slot so the two cannot be judged twice.
  watch_slot=""; watch_v=ok
  if [ -z "$hb" ]; then
    if [ "$sl_wpid" = 1 ]; then watch_slot=" · 워처 없음"; watch_v=stale
    else                        watch_slot=" · 워처 미기동"; watch_v=unstarted; fi
  elif [ "$((now - hb))" -gt "$CC_SL_HEARTBEAT_STALE" ]; then
    watch_slot=" · 워처 없음"; watch_v=stale
  fi

  # The arms' reasons are written beside the token case further down, where
  # each arm's facts are gathered; this case only spells the line.
  case "$best_state" in
    종단)
      line="✓ ${best_rid} 종료"
      watch_slot=""; watch_v=none
      arm=종료
      ;;
    승인대기)
      line="⏸ ${best_rid} 승인 대기 ${pend}건${age_slot}"
      arm=승인대기
      ;;
    정지경고)
      line="⚠ ${best_rid} 스테이지 0${age_slot}"
      arm=정지경고
      ;;
    버려짐)
      line="⊘ ${best_rid} ${w}${age_slot}"
      watch_slot=""; watch_v=none
      arm=$w
      ;;
    도는중)
      if [ -n "$seg" ]; then
        line="⟳ ${best_rid} ${seg}"
        [ -n "$kind" ]    && line="$line ${kind}"
        [ -n "$elapsed" ] && line="$line ${elapsed}"
        # Drop whole slots, lowest priority first, until it fits — the borrow
        # detail before anything of the run's own, so that it goes first here as
        # it does on every other arm. With no segment each sum below is the
        # `${#line}` this arm always compared.
        if [ $(( ${#line} + ${#SL_BORROW_SEG} )) -gt "$CC_SL_BUDGET" ]; then
          SL_BORROW_SEG="$SL_BORROW_SHORT"
        fi
        if [ $(( ${#line} + ${#SL_BORROW_SEG} )) -gt "$CC_SL_BUDGET" ] && [ -n "$kind" ]; then
          line="⟳ ${best_rid} ${seg}"
          [ -n "$elapsed" ] && line="$line ${elapsed}"
        fi
        [ $(( ${#line} + ${#SL_BORROW_SEG} )) -gt "$CC_SL_BUDGET" ] && line="⟳ ${best_rid} ${seg}"
      else
        line="⟳ ${best_rid}${age_slot}"
      fi
      arm=도는중
      ;;
    진행중)
      line="⟳ ${best_rid} 스테이지 0${wait_slot}${age_slot}"
      arm=진행중
      ;;
    정산중)
      line="⟳ ${best_rid} 정산 중${wait_slot}${age_slot}"
      arm=정산중
      ;;
    *)
      return 1
      ;;
  esac

  # The observer mark takes the watcher slot's place, and only an empty one: a
  # watcher that is missing or never started is the more urgent fact, and the
  # mark is exactly as long as ` · 워처 미기동`, so the budget above, which
  # leaves the watcher slot out, still holds. The two arms that suppress the
  # watcher slot suppress this too.
  if [ -n "$sl_stale_mark" ] && [ -z "$watch_slot" ]; then
    case "$arm" in
      진행중|정지경고|도는중|승인대기|정산중) watch_slot="$sl_stale_mark" ;;
    esac
  fi

  # The borrow detail goes here on every arm that is still too wide, once; an
  # already-short segment is left as it is.
  if [ $(( ${#line} + ${#SL_BORROW_SEG} )) -gt "$CC_SL_BUDGET" ]; then
    SL_BORROW_SEG="$SL_BORROW_SHORT"
  fi
  printf '%s%s%s' "$line" "$watch_slot" "$SL_BORROW_SEG"

  # THE PANE'S FIELD ROW, and only when it asks. `run-pane.sh` sets
  # `CC_SL_PANE_FIELDS=1` and splits at the first newline; the engine's call does
  # not set it, so the line above stays the whole output, byte for byte. The row
  # carries the values this one evaluation judged with — the token, the arm's
  # word, the clock, the ledger growth the `원장` slot used, the heartbeat mtime
  # the watcher verdict read, that verdict, and what the state judgement found
  # alive (`-` when the token was settled before it asked) — so the pane shows
  # no word the status line did not judge and copies no threshold. Only a run
  # line gets one; the no-run paths exit before reaching here.
  if [ "${CC_SL_PANE_FIELDS:-}" = "1" ]; then
    printf '\ncc-sl\t1\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$best_rid" "$best_state" "$arm" \
      "$now" "${grew:--}" "${hb:--}" "$watch_v" "${best_live:--}"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# The fast path.
# ---------------------------------------------------------------------------
#
# WHEN THE OBSERVER HAS PRECOMPUTED THIS SESSION, DRAWING COSTS NO PROCESS. The
# observer (`observer.py`) runs this same script with `CC_SL_FACTS_OUT=1` and
# keeps its output as `observer/sl/<sid>.facts`. That block is used only when
# its first line is `cc-sl-facts 1`, every key it names is one this reader
# knows, every input key — this script's path as invoked, the session id, the
# transcript path and the environment values that change what the selection
# sees — equals this call's, the observer's pid answers, and the clock is
# before its `expires`. Anything else falls through to the direct path with the
# stdin already read, so a missing or stale block costs this call nothing but
# the reads. The block is read with the `read` builtin; the clock is
# `EPOCHSECONDS`, else `printf '%(%s)T'`, and only bash 3.2, which has neither,
# spends a `date`. The one thing this path writes is one character into
# `observer/sl/<sid>.seen`, with the shell's own `printf`, so that the observer
# can tell a session somebody still looks at; a write that fails changes nothing
# about the line.
#
# `wait`, `live` and `next` are the keys a block may lack. Without either of the
# first two the line is drawn without that word; `next` is the observer's, and
# only its shape is checked here. Every other key is required.
#
# THE TRIM ORDER IS PART OF THE BLOCK. A block computed by a script whose drop
# order differs from this one's would draw a different line, so the order it
# was computed for is written into it and must equal the one below.
SL_FACTS_TRIM="bdetail kind elapsed"

sl_fact_env() {
  # sl_fact_env <name> <var> — the facts encoding of an input variable: `=` and
  # its value when it is set, empty when it is not, so that "set to empty" and
  # "unset" stay two keys.
  case "$1" in
    CLAUDE_CONFIG_DIR)    printf -v "$2" '%s' "${CLAUDE_CONFIG_DIR+=$CLAUDE_CONFIG_DIR}" ;;
    XDG_STATE_HOME)       printf -v "$2" '%s' "${XDG_STATE_HOME+=$XDG_STATE_HOME}" ;;
    HOME)                 printf -v "$2" '%s' "${HOME+=$HOME}" ;;
    CC_CMDS_AUTOPILOT_TZ) printf -v "$2" '%s' "${CC_CMDS_AUTOPILOT_TZ+=$CC_CMDS_AUTOPILOT_TZ}" ;;
    CC_SL_SCREEN)         printf -v "$2" '%s' "${CC_SL_SCREEN+=$CC_SL_SCREEN}" ;;
    CC_SL_PANE_FIELDS)    printf -v "$2" '%s' "${CC_SL_PANE_FIELDS+=$CC_SL_PANE_FIELDS}" ;;
    CC_SL_TRACE)          printf -v "$2" '%s' "${CC_SL_TRACE+=$CC_SL_TRACE}" ;;
  esac
}
SL_FACT_ENVS="CLAUDE_CONFIG_DIR XDG_STATE_HOME HOME CC_CMDS_AUTOPILOT_TZ CC_SL_SCREEN CC_SL_PANE_FIELDS CC_SL_TRACE"

sl_obs_dir_into() {
  # sl_obs_dir_into <var> — the observer's state directory, by the rule the
  # observer itself uses, or empty when there is no base to put it under.
  local base=""
  if [ -n "${XDG_STATE_HOME:-}" ]; then base=$XDG_STATE_HOME
  elif [ -n "${HOME:-}" ]; then base="$HOME/.local/state"
  fi
  if [ -n "$base" ]; then printf -v "$1" '%s' "$base/cc-cmds/observer"
  else printf -v "$1" '%s' ''
  fi
}

sl_observer_answers() {
  # sl_observer_answers <pid> — succeeds when the observer's recorded pid
  # answers. The fast path runs before `liveness.sh` is sourced, so it cannot
  # reach `cc_pid_exists`; this is the one existence test the file keeps, it is
  # asked of `observer.pid` only and never of a stage or a run, and the
  # agreement suite pins it to that one use.
  kill -0 "$1" 2>/dev/null
}

sl_fast() {
  # sl_fast — draws the line from this session's facts block and succeeds, or
  # fails having printed nothing.
  [ "${CC_SL_FACTS_OUT:-}" = 1 ] && return 1
  [ -z "${CC_PANE_FACTS_OUT:-}" ] || return 1
  [ "${CC_CMDS_OBSERVER:-}" = off ] && return 1
  [ -z "${CI:-}" ] || return 1
  local sid tp od f k v cur head="" p="" seen=0 bit detail
  local f_expires="" f_next="" f_start="" f_bdetail="" f_breset="" f_bmdhm=""
  sl_json_str_into session_id sid
  case "$sid" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) return 1 ;;
  esac
  case "$sid" in *[!.]*) ;; *) return 1 ;; esac
  sl_json_str_into transcript_path tp
  sl_obs_dir_into od
  [ -n "$od" ] || return 1
  f="$od/sl/$sid.facts"
  { [ -f "$f" ] && [ -r "$f" ]; } || return 1
  best_rid=""; best_state=""; best_wait=""; best_live=""
  grew=""; hb=""; sl_wpid=0; pend=""; w=""; seg=""; kind=""
  {
    IFS= read -r head || return 1
    [ "$head" = "cc-sl-facts 1" ] || return 1
    while IFS=$'\t' read -r k v || [ -n "$k" ]; do
      case "$k" in
        key.script)          bit=1;         [ "$v" = "${BASH_SOURCE[0]}" ] || return 1 ;;
        key.sid)             bit=2;         [ "$v" = "$sid" ] || return 1 ;;
        key.transcript_path) bit=4;         [ "$v" = "$tp" ] || return 1 ;;
        key.CLAUDE_CONFIG_DIR|key.XDG_STATE_HOME|key.HOME|key.CC_CMDS_AUTOPILOT_TZ|key.CC_SL_SCREEN|key.CC_SL_PANE_FIELDS|key.CC_SL_TRACE)
          case "$k" in
            key.CLAUDE_CONFIG_DIR) bit=8 ;; key.XDG_STATE_HOME) bit=16 ;; key.HOME) bit=32 ;;
            key.CC_CMDS_AUTOPILOT_TZ) bit=64 ;; key.CC_SL_SCREEN) bit=128 ;;
            key.CC_SL_PANE_FIELDS) bit=256 ;; *) bit=512 ;;
          esac
          sl_fact_env "${k#key.}" cur
          [ "$v" = "$cur" ] || return 1
          ;;
        computed) bit=1024 ;;
        expires)  bit=2048;      f_expires=$v ;;
        dormant)  bit=4096;      [ "$v" = 0 ] || return 1 ;;
        trim)     bit=8192;      [ "$v" = "$SL_FACTS_TRIM" ] || return 1 ;;
        rid)      bit=16384;     best_rid=$v ;;
        state)    bit=32768;     best_state=$v ;;
        pend)     bit=65536;     pend=$v ;;
        w)        bit=131072;    w=$v ;;
        seg)      bit=262144;    seg=$v ;;
        kind)     bit=524288;    kind=$v ;;
        start)    bit=1048576;   f_start=$v ;;
        grew)     bit=2097152;   grew=$v ;;
        hb)       bit=4194304;   hb=$v ;;
        wpid)     bit=8388608;   sl_wpid=$v ;;
        bshort)   bit=16777216;  SL_BORROW_SHORT=$v ;;
        bdetail)  bit=33554432;  f_bdetail=$v ;;
        breset)   bit=67108864;  f_breset=$v ;;
        bmdhm)    bit=134217728; f_bmdhm=$v ;;
        wait)     bit=268435456; best_wait=$v ;;
        live)     bit=536870912; best_live=$v ;;
        next)     bit=1073741824; f_next=$v; [ -n "$v" ] || return 1 ;;
        *) return 1 ;;
      esac
      [ $((seen & bit)) = 0 ] || return 1
      seen=$((seen | bit))
      k=""; v=""
    done
  } 2>/dev/null < "$f" || return 1
  [ $((seen & 268435455)) = 268435455 ] || return 1
  for v in "$f_expires" "$f_next" "$grew" "$hb" "$f_start" "$f_breset"; do
    case "$v" in *[!0123456789]*) return 1 ;; esac
  done
  [ -n "$f_expires" ] && [ -n "$best_rid" ] || return 1
  case "$sl_wpid" in 0|1) ;; *) return 1 ;; esac

  { IFS= read -r p || [ -n "$p" ]; } 2>/dev/null < "$od/observer.pid" || return 1
  case "$p" in ''|*[!0123456789]*) return 1 ;; esac
  sl_observer_answers "$p" || return 1

  now=""
  if [ -n "${EPOCHSECONDS:-}" ]; then
    now=$EPOCHSECONDS
  else
    printf -v now '%(%s)T' -1 2>/dev/null || now=""
    # `exec` keeps this to one process: bash 3.2 forks once more for a command
    # substitution whose command carries a redirection, unless it execs.
    case "$now" in ''|*[!0123456789]*) now=$(exec date -u +%s 2>/dev/null) ;; esac
  fi
  case "$now" in ''|*[!0123456789]*) return 1 ;; esac
  [ "$now" -lt "$f_expires" ] || return 1

  elapsed=""
  [ -n "$f_start" ] && sl_elapsed_into "$((now - f_start))" elapsed
  # The borrow clock, as `sl_borrow_clock` draws it from the same two inputs.
  detail=$f_bdetail
  if [ -n "$f_breset" ]; then
    if [ "$f_breset" -le "$now" ]; then
      detail=" · 홈 리셋 지남"
    elif [ -n "$f_bmdhm" ]; then
      if [ $((f_breset - now)) -lt 86400 ]; then detail=" · 홈 ${f_bmdhm#* }"
      else detail=" · 홈 $f_bmdhm"
      fi
    fi
  fi
  SL_BORROW_SEG=""
  [ -n "$SL_BORROW_SHORT" ] && SL_BORROW_SEG="${SL_BORROW_SHORT}${detail}"
  sl_stale_mark=""
  { printf 1 > "$od/sl/$sid.seen"; } 2>/dev/null || :
  sl_render
}

# Read here, before the sibling source, so that the two exits just below can
# still carry the segment. Every caller hands this script a closed stdin, which
# the render path already depended on at its old place further down. The
# `read` builtin takes it whole; the trailing newlines go, as a command
# substitution would drop them.
stdin_json=""
IFS= read -r -d '' stdin_json 2>/dev/null || true
while [ "${stdin_json%$'\n'}" != "$stdin_json" ]; do stdin_json=${stdin_json%$'\n'}; done
sl_stale_mark=""; sl_wpid=0; pend=""; w=""; seg=""; kind=""; elapsed=""
best_wait=""; best_live=""
SL_BORROW_SEG=""; SL_BORROW_SHORT=""
sl_fast && exit 0
sl_borrow_compute

sl_dirname_into() {
  # sl_dirname_into <path> <var> — sets <var> to what `dirname <path>` prints:
  # trailing slashes go, then the last component and the slashes before it; a
  # path with no slash is `.`, and one that leaves nothing is `/`.
  local p="$1"
  while [ "${p%/}" != "$p" ] && [ -n "${p%/}" ]; do p=${p%/}; done
  case "$p" in
    */*)
      p=${p%/*}
      while [ "${p%/}" != "$p" ] && [ -n "${p%/}" ]; do p=${p%/}; done
      [ -n "$p" ] || p=/
      ;;
    *) p=. ;;
  esac
  printf -v "$2" '%s' "$p"
}

# The outer `$( )` stays: `cd` inside it leaves this shell's `PWD` alone.
sl_dirname_into "${BASH_SOURCE[0]:-$0}" sl_src_dir
CC_SL_DIR=$(cd "$sl_src_dir" 2>/dev/null && pwd) \
  || sl_exit_fallback
# The display zone for the borrow clock, sourced beside `liveness.sh` and ahead
# of it so that its fallback exit still carries the clock. A failed source
# empties that clock and nothing else, so it does not fall back. The segment
# was computed before the directory was known, so a session with a segment
# computes it once more now that the clock can be drawn.
SL_DTZ=0
# shellcheck source=./display-tz.sh
if . "$CC_SL_DIR/display-tz.sh" 2>/dev/null; then
  cc_display_tz_load && SL_DTZ=1
  [ -n "$SL_BORROW_SEG" ] && sl_borrow_compute
fi
# shellcheck source=./liveness.sh
. "$CC_SL_DIR/liveness.sh" 2>/dev/null || sl_exit_fallback
# One process-table read answers every pid fingerprint this invocation asks
# for, so judging more runs costs no more `ps` calls.
cc_proc_memo_enable

sl_read_value_into() {
  # sl_read_value_into <file> <var> — sets <var> to the value `$(cat <file>)`
  # gives, read with the `read` builtin when the file is one line, with or
  # without its final newline. A file with a second line, or one that cannot be
  # opened as a regular readable file, keeps the `cat` value.
  local l1="" l2=""
  if [ -f "$1" ] && [ -r "$1" ]; then
    { if IFS= read -r l1; then
        if IFS= read -r l2 || [ -n "$l2" ]; then l2=more; fi
      fi; } 2>/dev/null < "$1"
  else
    l2=more
  fi
  if [ -n "$l2" ]; then
    l1=$(cat "$1" 2>/dev/null || true)
  fi
  printf -v "$2" '%s' "$l1"
}

newest_stage_pid() {
  # newest_stage_pid <run-dir> — SL_SLOT is "<segment> <pid>" for the most
  # recently recorded stage that is STILL RUNNING, or empty.
  #
  # A LABEL IS STILL A CLAIM. Picking on mtime alone was defended as "only a
  # name, not a judgement", but a name beside a spinning glyph reads as "this
  # one is running" to the person at 3am, and mtime picks the wrong one in the
  # ordinary case: the stage that just ENDED owns the newest pid file. `date -r`
  # also has one-second resolution, so ties are common and the glob order — not
  # the clock — decided them.
  #
  # Filtering here adds no second copy of the predicate. `cc_stage_is_live` is
  # what `cc_live_stages` counts with, asked about one pid instead of all of
  # them, so the name on the line and the count behind it come from one
  # implementation rather than two that agree today.
  local run_dir="$1" f seg t best_t=-1 best="" p
  SL_SLOT=""
  for f in "$run_dir"/*.pid; do
    [ -f "$f" ] || continue
    seg=${f##*/}; seg=${seg%.pid}
    # `watch.pid` shares the glob and is not a stage.
    [ "$seg" = "watch" ] && continue
    cc_stage_is_live "$run_dir" "$seg" || continue
    t=$(cc_mtime "$f"); [ -n "$t" ] || t=0
    if [ "$t" -gt "$best_t" ]; then best_t=$t; best=$seg; fi
  done
  [ -n "$best" ] || return 0
  sl_read_value_into "$run_dir/$best.pid" p
  SL_SLOT="$best $p"
}

# ---------------------------------------------------------------------------
# Resolve this session's run.
# ---------------------------------------------------------------------------

# A shell match, not `jq`. The field is one flat string, this runs every ten
# seconds, and a scenario in which `jq` is absent must still resolve the run
# rather than merely avoid crashing — spending a process on a lookup a
# substring answers would buy nothing and lose that.
sl_json_str_into session_id sid
[ -n "$sid" ] || sl_exit_fallback

CC_SL_STATE="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds"
idx="$CC_SL_STATE/session/$sid"
[ -f "$idx" ] || sl_exit_fallback

# The index is a LIST — one run id per line, appended and deduped by the gate.
# A session holds several runs across a night, and the order is a SIX-RANK
# GRADE rather than the two classes this comment used to describe. It ranked on
# "shows no sign of having finished", which sounds like liveness and is not: a
# run that never opened a segment can never satisfy the derived terminal test
# and has no `done` file either, so it was permanently non-terminal and held its
# session forever. `cc_run_grade` ranks on evidence instead — live stage, then
# waiting approval, then a ledger that moved inside `CC_SL_STALL`, then one that
# passed `CC_SL_STALL` but not `CC_SL_ABANDON`, then finished, then gone quiet
# past `CC_SL_ABANDON`. Recency is the tie-break INSIDE a rank and never
# across two. Entries whose directory is gone are skipped HERE rather than
# pruned, because drawing writes nothing by contract; the pruning belongs to
# the gate, which does it on a sparse cycle beside the reclamation that removed
# those directories in the first place.
#
# A DORMANT RUN IS NOT JUDGED UNLESS IT COULD WIN, and nothing about that is
# remembered. Judging a run spawns several processes that read its ledger, so a
# session that had piled up finished runs paid for every one of them on every
# render — measured, a 24-run session under heavy load took the pane helper 40
# seconds against its 8-second limit. A run is DORMANT when all seven of these
# hold, and then `cc_run_state` can only give it rank 5 or 6:
#
#   1. no `*.pid` in its directory (any name, `watch.pid` included) names a pid
#      that answers `kill -0` — no fingerprint, so a reused pid only costs a
#      judgement;
#   2. no `*.waiting` marker's last `보유자=` pid answers `kill -0`;
#   3. neither the shift nor the launcher `shift.live` names answers, nor the
#      relay `relay.live` names;
#   4. no supervisor pid in the directory (`*.sup`), under `apply/` or under
#      `clause-exec/` answers, and neither of those two holds a launch token
#      nobody has consumed;
#   5. no fleet run marker that carries the run's id names a pid that answers;
#   6. the ledger and `watch.heartbeat`, whichever exist, are both older than the
#      dormancy window: `CC_SL_ABANDON` rounded up to minutes, plus one;
#   7. the ledger's last account failover is not a wait whose resume time is
#      still ahead.
#
# Every rank-4-or-better arm of `cc_run_state` needs one of those: a live stage
# or a fresh waiter for 도는중, a live shift for a settling `done`, any live
# record or a wait still ahead for a quiet 진행중 or 정산중, a heartbeat inside 120
# seconds for rank 2, and a growth time inside `CC_SL_ABANDON` for the rest — and
# the heartbeat's `마지막성장` is written before the heartbeat file, so it is
# never later than that file's mtime. The test is conservative: a run it fails
# to call dormant is judged as before, at a cost and never a wrong line.
# Conditions 1-5 use shell builtins only, condition 6 is one `find` over the
# whole index, and condition 7 is one `grep` over the ledgers still dormant after
# it, then one read of each that has a failover row; so the screening costs a
# near-constant number of processes. A file dated in the future is inside the
# window and so not dormant.
#
# THE ORDER THEN KEEPS THE RESULT THAT OF JUDGING EVERY RUN. Non-dormant runs are
# judged first, in index order. If the best of them has rank 4 or better no
# dormant run can beat it and none is judged. Otherwise the dormant runs are
# walked newest clock first (`done`, else the ledger — one `ls -t`), and the walk
# stops at the first whose clock is older than the best so far once that best
# has rank 5 or better: a terminal run there loses on time, and anything else on
# rank. Equal clocks keep walking, because the index order still decides them.
# A `find`, `grep` or `ls` that fails turns the shortcut off for this render.
#
# Two read-only knobs, read like `CC_SL_PANE_FIELDS`: `CC_SL_SCREEN=0` turns the
# screening off (every run is judged), which is what the suite compares the
# default output against; `CC_SL_TRACE=1` writes `cc-sl-derive <run id>` to
# stderr each time a run is judged, which is what it counts.
sl_screen=1; [ "${CC_SL_SCREEN:-}" = "0" ] && sl_screen=0
sl_trace=0; [ "${CC_SL_TRACE:-}" = "1" ] && sl_trace=1
best_rd=""; best_rid=""; best_state=""; best_ledger=""; best_t=-1; best_rank=9; best_i=-1
now=$(date -u +%s)

# WHAT ONE RENDER ASKS TWICE IT ASKS ONCE. The grade of a token, the mtime of a
# path and the ledger growth of an index position are kept in indexed arrays
# for the rest of this process and nowhere else, so nothing outlives the
# render and the contract above stands. The grade table itself stays in
# `liveness.sh`; these arrays hold its answers, not a copy of it.
#
# `sl_fo` marks the index positions whose judgement found an account-failover
# wait still ahead, so that `next` reads the resume time of those runs only.
sl_gk=(); sl_gv=(); sl_mk=(); sl_mv=(); sl_gw=(); sl_gws=(); sl_fo=()

sl_grade_into() {
  # sl_grade_into <token> <var> — sets <var> to `cc_run_grade <token>`.
  local j=0 v
  while [ "$j" -lt "${#sl_gk[@]}" ]; do
    if [ "${sl_gk[$j]}" = "$1" ]; then printf -v "$2" '%s' "${sl_gv[$j]}"; return 0; fi
    j=$((j + 1))
  done
  v=$(cc_run_grade "$1" 2>/dev/null || true)
  sl_gk[${#sl_gk[@]}]=$1; sl_gv[${#sl_gv[@]}]=$v
  printf -v "$2" '%s' "$v"
}

sl_mtime_into() {
  # sl_mtime_into <path> <var> — sets <var> to `cc_mtime <path>`, from the
  # mtime memo Pass 2 loads when it holds the path. A path that is not a
  # regular file is empty without a fork, as `cc_mtime` answers it.
  local j=0 v=""
  while [ "$j" -lt "${#sl_mk[@]}" ]; do
    if [ "${sl_mk[$j]}" = "$1" ]; then printf -v "$2" '%s' "${sl_mv[$j]}"; return 0; fi
    j=$((j + 1))
  done
  cc_mtime_into v "$1"
  sl_mk[${#sl_mk[@]}]=$1; sl_mv[${#sl_mv[@]}]=$v
  printf -v "$2" '%s' "$v"
}

sl_growth_into() {
  # sl_growth_into <index position> <var> — sets <var> to
  # `cc_ledger_growth_at` of that run, computed once per position.
  local i="$1" v
  if [ "${sl_gws[$i]-}" = 1 ]; then printf -v "$2" '%s' "${sl_gw[$i]-}"; return 0; fi
  cc_ledger_growth_at_into v "${sl_rd[$i]}" "${sl_led[$i]}"
  sl_gw[$i]=$v; sl_gws[$i]=1
  printf -v "$2" '%s' "$v"
}

sl_judge() {
  # sl_judge <index position> — judges that run and keeps it if it beats the
  # best so far: a lower rank, else a later time, else an earlier index line.
  # The last clause is what lets the dormant walk visit runs out of index order
  # and still pick the run a walk in index order would.
  local i="$1" rd rid ledger st rank hb_t g t
  rid="${sl_rid[$i]}"; rd="${sl_rd[$i]}"; ledger="${sl_led[$i]}"
  [ "$sl_trace" = 1 ] && printf 'cc-sl-derive %s\n' "$rid" >&2
  # The token is judged in this shell, not through `$( )`, so a run costs no
  # fork for the substitution; `set -u` is lifted around it so an unset name
  # inside the judgement leaves the token empty instead of ending the line.
  # Being in this shell is also what makes the two values the judgement leaves
  # beside its token readable here: `CC_RUN_STATE_WAIT`, what holds a run with
  # no stage, and `CC__RL_VERDICT`, what it found alive. Both are this run's
  # own, so they are cleared first and kept only with the run that wins.
  st=""; CC_RUN_STATE_WAIT=""; CC__RL_VERDICT=""; CC__RL_BASIS=""
  set +u
  cc_run_state_into st "$rd" "$ledger" "$CC_SL_STALL" "$CC_SL_ABANDON" "$now" 2>/dev/null
  set -u
  [ "$CC__RL_BASIS" = failover ] && sl_fo[$i]=1
  [ -n "$st" ] || return 0
  sl_grade_into "$st" rank
  [ -n "$rank" ] || rank=9
  # A WAITING APPROVAL HOLDS ITS RANK ONLY WHILE A WATCHER CAN STILL DELIVER IT.
  # `cc_run_state` returns 승인대기 for any open approval however long the ledger
  # has been quiet, and that is right for the token: the watcher's terminal
  # banner keys on it and must not change. But as a RANK it let a run whose
  # watcher died with one approval open hold every later run's session forever —
  # measured, a run past its deadline and taken over by a successor held the
  # line 102 hours after its last row, over the run that replaced it. So with no
  # fresh heartbeat the approval stops counting and the run is ranked on the
  # same idle ladder as a run without one. The token, and so the glyph when it
  # is still the only run, stays 승인대기; only the order changes.
  if [ "$st" = "승인대기" ]; then
    sl_mtime_into "$rd/watch.heartbeat" hb_t
    if [ -z "$hb_t" ] || [ "$((now - hb_t))" -gt "$CC_SL_HEARTBEAT_STALE" ]; then
      sl_growth_into "$i" g
      if [ -z "$g" ] || [ "$((now - g))" -ge "$CC_SL_ABANDON" ]; then
        sl_grade_into 버려짐 rank
      elif [ "$((now - g))" -ge "$CC_SL_STALL" ]; then
        sl_grade_into 정지경고 rank
      fi
    fi
  fi
  if [ "$st" = "종단" ]; then
    # WHERE A TERMINAL TIME COMES FROM, once, for both paths. `done` carries an
    # ISO stamp but only a handful of runs ever reach the verb that writes it,
    # and a derived termination has no stamp at all — so ordering on the stamp
    # would order two populations by two different clocks. The file mtime is one
    # clock: `done`'s when it exists, the ledger's last movement otherwise.
    sl_mtime_into "$rd/done" t; [ -n "$t" ] || sl_mtime_into "$ledger" t
  else
    sl_mtime_into "$ledger" t
  fi
  [ -n "$t" ] || t=0
  if [ -z "$best_rd" ] || [ "$rank" -lt "$best_rank" ] \
     || { [ "$rank" -eq "$best_rank" ] && [ "$t" -gt "$best_t" ]; } \
     || { [ "$rank" -eq "$best_rank" ] && [ "$t" -eq "$best_t" ] && [ "$i" -lt "$best_i" ]; }; then
    best_rd=$rd; best_rid=$rid; best_state=$st; best_ledger=$ledger
    best_t=$t; best_rank=$rank; best_i=$i
    best_wait=$CC_RUN_STATE_WAIT; best_live=$CC__RL_VERDICT
  fi
  return 0
}

sl_pid_answers() {
  # sl_pid_answers <file> — succeeds when the file's first line, blanks
  # removed, is a pid some process holds. The existence test is
  # `cc_pid_exists` from `liveness.sh`, so this file keeps no liveness
  # judgement of its own; a reused pid only costs a judgement here.
  local p=""
  IFS= read -r p < "$1" || [ -n "$p" ] || return 1
  p=${p//[[:space:]]/}
  cc_pid_exists "$p"
}

sl_awake_by_pid() {
  # sl_awake_by_pid <run-dir> — succeeds when screening conditions 1-5 find a
  # pid that answers, or a file they could not read (which is not evidence of
  # dormancy). `.launch` holds no pid: while it stands, somebody may be starting.
  local rd="$1" f l h
  case "$sl_busy" in *$'\n'"${rd##*/}"$'\n'*) return 0 ;; esac
  for f in "$rd"/apply/*.launch "$rd"/clause-exec/*.launch; do
    [ -f "$f" ] && return 0
  done
  for f in "$rd"/*.pid "$rd"/*.sup "$rd"/apply/*.sup "$rd"/apply/*.sup.self \
           "$rd"/clause-exec/*.sup "$rd"/clause-exec/*.sup.self "$rd/relay.live"; do
    [ -f "$f" ] || continue
    [ -r "$f" ] || return 0
    sl_pid_answers "$f" && return 0
  done
  for f in "$rd"/*.waiting; do
    [ -f "$f" ] || continue
    [ -r "$f" ] || return 0
    h=""
    while IFS= read -r l || [ -n "$l" ]; do
      case "$l" in 보유자=*) h=${l#보유자=} ;; esac
      l=""
    done < "$f"
    h=${h//[[:space:]]/}
    cc_pid_exists "$h" && return 0
  done
  if [ -f "$rd/shift.live" ]; then
    [ -r "$rd/shift.live" ] || return 0
    sl_pid_answers "$rd/shift.live" && return 0
    # The launcher's pid is the third line.
    h=""
    { IFS= read -r l; IFS= read -r l; IFS= read -r h; } < "$rd/shift.live"
    h=${h//[[:space:]]/}
    cc_pid_exists "$h" && return 0
  fi
  return 1
}

# The run ids of the fleet run markers whose pid answers, one per line with a
# newline at both ends. Read once for the whole index: the markers are the
# host's, not a run's. A marker's first three lines are the pid, the start
# fingerprint and the run id, and the directory is resolved as
# `cc_fleet_busy_is_live` resolves it.
sl_busy=$'\n'
if [ "$sl_screen" = 1 ]; then
  for f in "${FLEET_PACE_ROOT:-${XDG_STATE_HOME:-${HOME:-}/.local/state}/cc-cmds/pace}/busy"/*; do
    [ -f "$f" ] && [ -r "$f" ] || continue
    p=""; l=""; h=""
    { IFS= read -r p; IFS= read -r l; IFS= read -r h; } 2>/dev/null < "$f"
    p=${p//[[:space:]]/}; h=${h//[[:space:]]/}
    [ -n "$h" ] && cc_pid_exists "$p" && sl_busy="$sl_busy$h"$'\n'
  done
fi

sl_split_lines() {
  # sl_split_lines <text> — sl_lines holds its non-empty lines. Word splitting
  # on newlines with globbing off, not a here-document: bash 3.2 backs a
  # here-document with a temporary file, and drawing writes nothing.
  local IFS=$'\n' x
  sl_lines=()
  set -f
  for x in $1; do sl_lines[${#sl_lines[@]}]=$x; done
  set +f
}

sl_find_arg_ok() {
  # sl_find_arg_ok <path> — a path `find` would read as an operand rather than
  # as part of its expression.
  case "$1" in
    ''|-*|'('*|')'*|'!'*) return 1 ;;
  esac
  return 0
}

# Pass 1: walk the index once. Indexed arrays, never associative ones, and
# every expansion is guarded by its length first: bash 3.2 under `set -u`
# treats an empty "${a[@]}" as unbound.
sl_n=0
sl_rid=(); sl_rd=(); sl_led=(); sl_hb=(); sl_clk=(); sl_dorm=(); sl_paths=()
while IFS= read -r rid; do
  [ -n "$rid" ] || continue
  rd="$CC_SL_STATE/run/$rid"
  # Readability is tested alongside existence. A directory that is there but
  # cannot be opened yields empty reads all the way down, and empty reads look
  # exactly like a quiet run — so without this the line would confidently
  # describe a run it never managed to read.
  [ -d "$rd" ] && [ -r "$rd" ] || continue
  # The ledger path is read with the `read` builtin rather than `cat`. For a
  # one-line file, with or without its final newline, that is the value
  # `$(cat …)` gives; a file with a second line keeps the `cat` value and the
  # run is not dormant.
  dorm=$sl_screen; ledger=""
  if [ -e "$rd/ledger-path" ]; then
    l1=""; l2=""
    if [ -f "$rd/ledger-path" ] && [ -r "$rd/ledger-path" ]; then
      { if IFS= read -r l1; then
          if IFS= read -r l2 || [ -n "$l2" ]; then l2=more; fi
        fi; } 2>/dev/null < "$rd/ledger-path"
    else
      l2=more
    fi
    if [ -n "$l2" ]; then
      ledger=$(cat "$rd/ledger-path" 2>/dev/null || true); dorm=0
    else
      ledger=$l1
    fi
  fi
  hbp="$rd/watch.heartbeat"
  if [ "$dorm" = 1 ] && sl_awake_by_pid "$rd"; then dorm=0; fi
  if [ "$dorm" = 1 ]; then
    for p in "$ledger" "$hbp"; do
      [ -n "$p" ] && [ -f "$p" ] || continue
      if sl_find_arg_ok "$p"; then sl_paths[${#sl_paths[@]}]=$p; else dorm=0; fi
    done
  fi
  if [ -f "$rd/done" ]; then clk="$rd/done"
  elif [ -n "$ledger" ] && [ -f "$ledger" ]; then clk=$ledger
  else clk=""
  fi
  sl_rid[$sl_n]=$rid; sl_rd[$sl_n]=$rd; sl_led[$sl_n]=$ledger; sl_hb[$sl_n]=$hbp
  sl_clk[$sl_n]=$clk; sl_dorm[$sl_n]=$dorm
  sl_n=$((sl_n + 1))
done < "$idx"

# Condition 6, for the whole index at once. A path `find` prints is inside the
# window, and every run holding that path as its ledger or heartbeat is awake —
# two runs sharing one ledger (a successor run) both are. `-L` follows a link
# to the file's own time, as `cc_mtime` does.
if [ "$sl_screen" = 1 ] && [ "${#sl_paths[@]}" -gt 0 ]; then
  sl_win=$(( (CC_SL_ABANDON + 59) / 60 + 1 ))
  if sl_fresh=$(find -L "${sl_paths[@]}" -prune -mmin "-$sl_win" -print 2>/dev/null); then
    sl_split_lines "$sl_fresh"
    j=0
    while [ "$j" -lt "${#sl_lines[@]}" ]; do
      p=${sl_lines[$j]}
      i=0
      while [ "$i" -lt "$sl_n" ]; do
        if [ "${sl_led[$i]}" = "$p" ] || [ "${sl_hb[$i]}" = "$p" ]; then sl_dorm[$i]=0; fi
        i=$((i + 1))
      done
      j=$((j + 1))
    done
  else
    i=0
    while [ "$i" -lt "$sl_n" ]; do sl_dorm[$i]=0; i=$((i + 1)); done
  fi
fi

# Condition 7, only for the runs still dormant. One `grep` names the ledgers that
# hold a failover row at all, and only those are asked whether the wait stands.
sl_files=()
i=0
while [ "$i" -lt "$sl_n" ]; do
  if [ "${sl_dorm[$i]}" = 1 ] && [ -n "${sl_led[$i]}" ] && [ -f "${sl_led[$i]}" ]; then
    sl_files[${#sl_files[@]}]=${sl_led[$i]}
  fi
  i=$((i + 1))
done
if [ "${#sl_files[@]}" -gt 0 ]; then
  sl_moved=$(LC_ALL=C grep -l '^- `계정 이전` ' "${sl_files[@]}" 2>/dev/null); sl_rc=$?
  sl_split_lines "$sl_moved"
  i=0
  while [ "$i" -lt "$sl_n" ]; do
    if [ "${sl_dorm[$i]}" = 1 ]; then
      if [ "$sl_rc" -gt 1 ]; then sl_dorm[$i]=0
      else
        j=0
        while [ "$j" -lt "${#sl_lines[@]}" ]; do
          if [ "${sl_lines[$j]}" = "${sl_led[$i]}" ]; then
            cc_failover_waiting_now "${sl_led[$i]}" "$now" 2>/dev/null && sl_dorm[$i]=0
            break
          fi
          j=$((j + 1))
        done
      fi
    fi
    i=$((i + 1))
  done
fi

# The files Pass 2 and the chosen run's facts read a time from, loaded into the
# mtime memo with one `stat`, so the number of runs judged adds no `date` per
# file.
sl_mpaths=()
i=0
while [ "$i" -lt "$sl_n" ]; do
  if [ "${sl_dorm[$i]}" != 1 ]; then
    for p in "${sl_led[$i]}" "${sl_hb[$i]}" "${sl_rd[$i]}/done"; do
      [ -n "$p" ] && sl_mpaths[${#sl_mpaths[@]}]=$p
    done
  fi
  i=$((i + 1))
done
[ "${#sl_mpaths[@]}" -gt 0 ] && cc_mtime_memo_load "${sl_mpaths[@]}"

# Pass 2: every run that is not dormant, in index order.
i=0
while [ "$i" -lt "$sl_n" ]; do
  [ "${sl_dorm[$i]}" = 1 ] || sl_judge "$i"
  i=$((i + 1))
done

# Pass 3: the dormant runs, only when the best so far is rank 5 or worse.
if [ "$best_rank" -gt 4 ]; then
  sl_order=(); sl_files=()
  i=0
  while [ "$i" -lt "$sl_n" ]; do
    if [ "${sl_dorm[$i]}" = 1 ] && [ -n "${sl_clk[$i]}" ]; then
      dup=0; j=0
      while [ "$j" -lt "${#sl_files[@]}" ]; do
        [ "${sl_files[$j]}" = "${sl_clk[$i]}" ] && { dup=1; break; }
        j=$((j + 1))
      done
      [ "$dup" = 1 ] || sl_files[${#sl_files[@]}]=${sl_clk[$i]}
    fi
    i=$((i + 1))
  done
  sl_walk_stops=1
  if [ "${#sl_files[@]}" -gt 0 ]; then
    if sl_sorted=$(ls -1tL -- "${sl_files[@]}" 2>/dev/null); then
      sl_split_lines "$sl_sorted"
      j=0
      while [ "$j" -lt "${#sl_lines[@]}" ]; do
        p=${sl_lines[$j]}
        i=0
        while [ "$i" -lt "$sl_n" ]; do
          if [ "${sl_dorm[$i]}" = 1 ] && [ "${sl_clk[$i]}" = "$p" ]; then
            sl_order[${#sl_order[@]}]=$i
          fi
          i=$((i + 1))
        done
        j=$((j + 1))
      done
    else
      sl_walk_stops=0
    fi
  fi
  if [ "$sl_walk_stops" = 1 ]; then
    # The runs with no clock file go last, in index order.
    i=0
    while [ "$i" -lt "$sl_n" ]; do
      if [ "${sl_dorm[$i]}" = 1 ] && [ -z "${sl_clk[$i]}" ]; then sl_order[${#sl_order[@]}]=$i; fi
      i=$((i + 1))
    done
  else
    sl_order=()
    i=0
    while [ "$i" -lt "$sl_n" ]; do
      [ "${sl_dorm[$i]}" = 1 ] && sl_order[${#sl_order[@]}]=$i
      i=$((i + 1))
    done
  fi
  k=0
  while [ "$k" -lt "${#sl_order[@]}" ]; do
    i=${sl_order[$k]}
    if [ "$sl_walk_stops" = 1 ] && [ -n "$best_rd" ] && [ "$best_rank" -le 5 ]; then
      c=""
      [ -n "${sl_clk[$i]}" ] && sl_mtime_into "${sl_clk[$i]}" c
      [ -n "$c" ] || c=0
      [ "$c" -lt "$best_t" ] && break
    fi
    sl_judge "$i"
    k=$((k + 1))
  done
fi

[ -n "$best_rd" ] || sl_exit_fallback

# ---------------------------------------------------------------------------
# The facts of the chosen run.
# ---------------------------------------------------------------------------

# `now` was read once before the selection loop, so the rank and the slots
# below are judged against one clock.
sl_growth_into "$best_i" grew
sl_mtime_into "$best_rd/watch.heartbeat" hb
sl_wpid=0; [ -f "$best_rd/watch.pid" ] && sl_wpid=1
pend=""; w=""; seg=""; kind=""; elapsed=""

case "$best_state" in
  종단)
    # TERMINAL IS JUDGED BEFORE THE STALL WARNING — a test order, not a rank. A
    # finished run has no live stage and a ledger that stopped growing, which is
    # also the exact shape of a stalled one; judged the other way round, every
    # clean finish would show as a warning from the moment it ended and never
    # stop. In the GRADE the direction is the opposite: 정지경고 outranks 종단,
    # because a run between two stages is still a run.
    #
    # The watcher exits when the run ends, so a stale heartbeat here is the
    # normal shape of a finish, not a missing watcher; the drawing drops the slot.
    ;;
  승인대기)
    cc_open_approvals_into pend "$best_ledger"
    ;;
  정지경고)
    # NOTHING OF THE RUN IS ALIVE, or it waits for a person and its ledger is
    # past `CC_SL_STALL`; a run with a live process never lands here, however
    # quiet its ledger. `CC_SL_ABANDON` is what separates this arm from the one
    # below, and it is a SELECTION boundary too: this arm ranks above 종단 and the
    # one below ranks beneath it, so which side of the mark a quiet run falls on
    # decides whether it holds the line at all.
    ;;
  버려짐)
    # THREE THINGS MADE THE OLD LINE READ AS ACTIVE, and all three are fixed
    # here rather than in the ordering. `⟳` was the same glyph a genuinely
    # running stage gets; the age slot was empty because the heartbeat field was
    # usually missing; and `· 워처 미기동` reads as "has not started yet" on a
    # run that has been quiet for a day. So: a glyph that does not read as
    # motion and is distinct from the other four, an age that now falls back to
    # the ledger mtime, and no watcher slot at all.
    #
    # SUPPRESSING THE WATCHER SLOT IS ALLOWED, NOT REQUIRED ELSEWHERE. The
    # contract permits a heartbeat to show in the wording; it does not oblige
    # it. On an abandoned run the slot answers a question nobody is asking and
    # is the specific phrase that misled a reader, so it goes.
    #
    # NEVER `emit_fallback` FROM HERE, and never `sl_exit_fallback` either —
    # going through the wrapper does not change what its bytes say. They are the
    # "this session has no run" line, so routing an abandoned run there would be
    # silently legal — every assertion in the suite stays green and only the
    # meaning is wrong.
    #
    # NO NEW SLOT AFTER THE AGE. Three cases in the suite compare by stripping a
    # trailing digit run off the end of the line; anything appended past the age
    # breaks them one time in seven, which is worse than breaking them cleanly.
    # The one exception is the borrow segment, which follows every line. Those
    # cases run with no borrow record, and none may run with one: a `홈 HH:MM`
    # clock at the end is exactly what the strip removes.
    #
    # NO BUDGET TRIM ON THIS ARM, and that asymmetry is deliberate but not free.
    # Trimming of the run's slots lives only on the 도는중 arm. The longest run
    # id on this host is 24 characters, which puts this line inside 30, so the
    # cap is unreachable today — "unreachable" and "the width is managed" are
    # different claims, and a longer id would expose this arm first. Dropping
    # the borrow detail is not a run slot and applies to every arm, this one
    # included.
    # Any non-empty line of the reader's output is a standing block, which is
    # what counting them used to decide; the command substitution drops the
    # trailing empty lines, so a non-empty value holds at least one.
    cc_unresolved_blocked_into blocked_out "$best_ledger" 2>/dev/null || true
    if [ -n "$blocked_out" ]; then w=차단; else w=방치; fi
    ;;
  도는중)
    newest_stage_pid "$best_rd"; slot=$SL_SLOT
    seg=${slot%% *}; pid=${slot#* }
    if [ -n "$slot" ] && [ -n "$seg" ]; then
      # The kind comes from `liveness.sh`, the source the pane reads too. A
      # segment on its first driver attempt has none and the slot is dropped.
      kind=$(cc_stage_kind "$best_rd" "$best_ledger" "$seg")
      elapsed=$(ps -o etime= -p "$pid" 2>/dev/null); elapsed=${elapsed// /}
      # THE PID IS ALREADY IDENTITY-CHECKED by the time it reaches here, and
      # that is what makes this number meaningful: measured on an unfiltered
      # pid, `ps` answers empty for a dead one and — after a reuse — the elapsed
      # time of an unrelated process, which is worse than no slot at all.
      #
      # Elapsed comes from `ps`, never from `started-at` or `.start`. The former
      # is rewritten on every gate call and is not the run's start time; the
      # latter is a formatted date string that no portable arithmetic accepts —
      # and reading it would mean branching on the two incompatible date flags.
    else
      seg=""
    fi
    ;;
  진행중)
    # NOT THE RUNNING ROW: the run is in flight but no stage is up at this
    # instant. Something else holds it — a shift, a detached run, a driver, a
    # wait for an account or for CI — and `best_wait` names which; or nothing
    # does, it waits for a person, and its ledger is still inside `CC_SL_STALL`,
    # and then the line carries no such word. It outranks a finished run, and so
    # does the stall row.
    # It says `스테이지 0` for the same reason the stall row does, because that is
    # the true and load-bearing fact: a pid file whose process died, or whose pid
    # was reused, must never render as a stage that is up.
    ;;
  정산중)
    # EVERY SEGMENT HAS ENDED BUT THE RUN HAS NOT. A run carrying the
    # `ends-on-done` marker settles its exit clauses after the last segment and
    # ends on `done`; until then it is in flight, so it keeps the running glyph
    # and the watcher slot as 진행중 does, and the word for what holds it. A
    # settlement nothing holds leaves this arm through the same 정지경고 and 버려짐
    # ladder, so no second threshold lives here.
    ;;
  *)
    sl_exit_fallback
    ;;
esac

# ---------------------------------------------------------------------------
# The facts block, when the observer asks for it.
# ---------------------------------------------------------------------------
#
# `expires` is the earliest instant at which one of the thresholds the
# selection judged with could flip a verdict — a ledger growth passing
# `CC_SL_STALL` or `CC_SL_ABANDON`, a heartbeat passing `CC_SL_HEARTBEAT_STALE`
# — for every run that was judged, and never more than 60 seconds out. A file
# changing under a run is the observer's to notice; this only covers the clock.
# A value holding a tab or a newline cannot be carried, so then nothing is
# printed and the observer keeps no block for this session.
sl_expires_into() {
  # sl_expires_into <var> — the `expires` described above.
  local sl_ex_v=$((now + 60)) i g t
  i=0
  while [ "$i" -lt "$sl_n" ]; do
    if [ "${sl_dorm[$i]}" != 1 ]; then
      sl_growth_into "$i" g
      if [ -n "$g" ]; then
        for t in $((g + CC_SL_STALL)) $((g + CC_SL_ABANDON)); do
          [ "$t" -gt "$now" ] && [ "$t" -lt "$sl_ex_v" ] && sl_ex_v=$t
        done
      fi
      sl_mtime_into "${sl_hb[$i]}" g
      if [ -n "$g" ]; then
        t=$((g + CC_SL_HEARTBEAT_STALE + 1))
        [ "$t" -gt "$now" ] && [ "$t" -lt "$sl_ex_v" ] && sl_ex_v=$t
      fi
    fi
    i=$((i + 1))
  done
  printf -v "$1" '%s' "$sl_ex_v"
}

# `next` is the earliest instant at which the line could change with no input
# changing, and the block carries it only when the caller asks with
# `CC_FACTS_NEXT=1`. An observer that is given it renews a block in place
# instead of computing it again. Only instants that pass once are in it: a
# launch token and a settling mark 60 seconds after their file's time, the
# ledger growth passing `CC_SL_STALL` and `CC_SL_ABANDON`, a limit reset plus the
# relay's grace, the resume time of an account failover, and the clocks of a CI
# wait a live relay stands on. The freshness of what is rewritten all the time —
# a heartbeat, `relay.live`, a waiting marker — is the observer's to watch.
# With no such instant the value is `9999999999` rather than no key, because an
# observer that finds no `next` computes again at every expiry.
#
# A RUN THAT HAS NONE OF THOSE FILES COSTS NO PROCESS HERE. The files are found
# by the shell's own globbing and read with `read`; a `date` is spent per file
# whose time is needed, and the CI clocks, which cost several processes, are read
# only for a segment that the `ci=` of an answering relay names.
sl_next_take() {
  # sl_next_take <epoch> — keeps it in `sl_nx` when it lies ahead of `now` and is
  # the earliest so far. Anything that is not a number is passed over.
  case "$1" in ''|*[!0123456789]*) return 0 ;; esac
  [ "$1" -gt "$now" ] && [ "$1" -lt "$sl_nx" ] && sl_nx=$1
  return 0
}

sl_next_ci() {
  # sl_next_ci <run-dir> <ledger> <segment> — the clocks of that segment's CI
  # wait: the unregistered grace after each of the wait and progress clocks, and
  # the wait's deadline. The head and the round are found as
  # `cc_ci_relay_condition` finds them.
  local wt h g clk pg c e
  wt=$(cc_ci_segment_row_field "$2" "$3" '워크트리')
  h=$(cc_ci_worktree_head "$wt")
  if [ -z "$h" ]; then
    h=$(cc_ci_records "$1" "$2" "$3" | awk 'NF > 0' | tail -1)
    h=${h%%$'\t'*}
  fi
  [ -n "$h" ] || return 0
  g=$(cc_ci_round_get "$(cc_ci_round "$2" "$3" "$h")" g)
  clk=$(cc_ci_wait_clock "$1" "$2" "$3" "$h" "${g:-0}" "$wt"); clk=${clk%%$'\t'*}
  [ -n "$clk" ] || return 0
  pg=$(cc_ci_progress_clock "$1" "$2" "$3" "$h" "${g:-0}"); pg=${pg%%$'\t'*}
  for c in "$clk" "$pg"; do
    e=""
    [ -n "$c" ] && cc_iso_to_epoch_into e "$c"
    [ -n "$e" ] && sl_next_take $((e + CC_CI_UNREGISTERED_GRACE_SECONDS))
  done
  sl_next_take "$(cc_ci_wait_deadline "$clk" "$pg")"
}

sl_next_into() {
  # sl_next_into <var> — the `next` described above.
  local sl_nx=9999999999 i rd f l t reset resume ci grace=""
  i=0
  while [ "$i" -lt "$sl_n" ]; do
    rd=${sl_rd[$i]}
    for f in "$rd"/*.launch "$rd"/apply/*.launch "$rd"/clause-exec/*.launch "$rd"/*.pid.settling*; do
      [ -f "$f" ] || continue
      sl_mtime_into "$f" t
      [ -n "$t" ] || continue
      # Both hold through their 60th second and end after it, so a block
      # computed in that second is already due.
      if [ "$((t + 60))" -eq "$now" ]; then sl_nx=$now; else sl_next_take $((t + 60)); fi
    done
    if [ "${sl_dorm[$i]}" != 1 ]; then
      sl_growth_into "$i" t
      if [ -n "$t" ]; then
        sl_next_take $((t + CC_SL_STALL)); sl_next_take $((t + CC_SL_ABANDON))
      fi
      if [ "${sl_fo[$i]-}" = 1 ]; then
        t=""; cc_failover_wait_resume_into t "${sl_led[$i]}"
        sl_next_take "$t"
      fi
      if [ -f "$rd/relay.live" ] && [ -r "$rd/relay.live" ]; then
        reset=""; resume=""; ci=""
        while IFS= read -r l || [ -n "$l" ]; do
          case "$l" in
            reset=*)  reset=${l#reset=} ;;
            resume=*) resume=${l#resume=} ;;
            ci=*)     ci=${l#ci=} ;;
          esac
          l=""
        done 2>/dev/null < "$rd/relay.live"
        sl_next_take "$resume"
        # `<key>:<epoch>` entries, comma-joined.
        while [ -n "$reset" ]; do
          t=${reset%%,*}
          case "$reset" in *,*) reset=${reset#*,} ;; *) reset="" ;; esac
          case "$t" in *:*) t=${t##*:} ;; *) continue ;; esac
          case "$t" in ''|*[!0123456789]*) continue ;; esac
          [ -n "$grace" ] || grace=$(cc_reset_grace)
          sl_next_take $((t + grace))
        done
        [ "$ci" = "-" ] && ci=""
        if [ -n "$ci" ] && sl_pid_answers "$rd/relay.live"; then
          set +u
          while [ -n "$ci" ]; do
            t=${ci%%,*}
            case "$ci" in *,*) ci=${ci#*,} ;; *) ci="" ;; esac
            [ -n "$t" ] && [ "$t" != "-" ] && sl_next_ci "$rd" "${sl_led[$i]}" "$t" 2>/dev/null
          done
          set -u
        fi
      fi
    fi
    i=$((i + 1))
  done
  printf -v "$1" '%s' "$sl_nx"
}

sl_facts_emit() {
  local exp i t v start="" sid tp cur out bdetail breset bmdhm n lines=30 next
  sl_expires_into exp
  if [ -n "$elapsed" ]; then
    sl_etime_secs_into "$elapsed" t || return 0
    sl_elapsed_into "$t" v
    # A spelling the drawing would not give back cannot be precomputed.
    [ "$v" = "$elapsed" ] || return 0
    start=$((now - t))
  fi
  bdetail=${SL_BORROW_SEG#"$SL_BORROW_SHORT"}; breset=""; bmdhm=""
  if [ "${SL_BORROW_CLK:-0}" = 1 ]; then
    bdetail=""; breset=$SL_BORROW_RESET; bmdhm=$SL_BORROW_MDHM
  fi
  sl_json_str_into session_id sid
  sl_json_str_into transcript_path tp
  out="cc-sl-facts 1"
  out="$out"$'\n'"key.script"$'\t'"${BASH_SOURCE[0]}"
  out="$out"$'\n'"key.sid"$'\t'"$sid"
  out="$out"$'\n'"key.transcript_path"$'\t'"$tp"
  for n in $SL_FACT_ENVS; do
    sl_fact_env "$n" cur
    out="$out"$'\n'"key.$n"$'\t'"$cur"
  done
  sl_fx_add() { out="$out"$'\n'"$1"$'\t'"$2"; }
  sl_fx_add computed "$now";    sl_fx_add expires "$exp"
  if [ "${CC_FACTS_NEXT:-}" = 1 ]; then
    sl_next_into next
    sl_fx_add next "$next"; lines=31
  fi
  sl_fx_add dormant 0;          sl_fx_add trim "$SL_FACTS_TRIM"
  sl_fx_add rid "$best_rid";    sl_fx_add state "$best_state"
  sl_fx_add pend "$pend";       sl_fx_add w "$w"
  sl_fx_add seg "$seg";         sl_fx_add kind "$kind"
  sl_fx_add start "$start";     sl_fx_add grew "$grew"
  sl_fx_add hb "$hb";           sl_fx_add wpid "$sl_wpid"
  sl_fx_add bshort "$SL_BORROW_SHORT"; sl_fx_add bdetail "$bdetail"
  sl_fx_add breset "$breset";   sl_fx_add bmdhm "$bmdhm"
  sl_fx_add wait "$best_wait";  sl_fx_add live "$best_live"
  # Every line is one key and one value: a second tab or any newline beyond the
  # ones written above would be read as something else.
  n=0; v=$out
  while [ "${v#*$'\n'}" != "$v" ]; do v=${v#*$'\n'}; n=$((n + 1)); done
  [ "$n" = "$lines" ] || return 0
  v=$out
  while [ -n "$v" ]; do
    t=${v%%$'\n'*}
    case "$t" in *$'\t'*$'\t'*) return 0 ;; esac
    [ "$t" = "$v" ] && break
    v=${v#*$'\n'}
  done
  printf '%s\n' "$out"
}

sl_pane_rows() {
  # sl_pane_rows — the three lines the pane takes from this script: the line as
  # a person reads it, its field row, and `cc-sl-expires <epoch>`.
  local exp
  sl_render || return 1
  sl_expires_into exp
  printf '\ncc-sl-expires\t%s' "$exp"
}

sl_pane_rows_file() {
  # sl_pane_rows_file <file> — writes those three lines to the file, byte for
  # byte what a call from the pane prints. That call's stdin names the session
  # alone, so the borrow segment is built again without a transcript path; and
  # the field row is asked for only here, after the block, whose keys carry the
  # caller's own `CC_SL_PANE_FIELDS`.
  local sid CC_SL_PANE_FIELDS=1
  sl_json_str_into session_id sid
  stdin_json="{\"session_id\":\"$sid\"}"
  sl_borrow_compute
  { sl_pane_rows; } 2>/dev/null > "$1"
}

# `CC_SL_PANE_ROWS_OUT` names a file for the pane's three lines, so that one
# computation serves both of a session's blocks: the observer hands the file to
# `run-pane.sh`, which then has no reason to run this script again. A session
# with no run to show left above and writes no file.
if [ "${CC_SL_FACTS_OUT:-}" = 1 ]; then
  if [ "${sl_dorm[$best_i]}" = 1 ] && [ "${CC_FACTS_NEXT:-}" != 1 ]; then
    # An observer that does not ask for `next` computes a block again at every
    # expiry, which a run nobody is moving is not worth.
    printf 'cc-sl-facts 1\ndormant\t1\n'
  else
    sl_facts_emit
  fi
  [ -z "${CC_SL_PANE_ROWS_OUT:-}" ] || sl_pane_rows_file "$CC_SL_PANE_ROWS_OUT" 2>/dev/null
  exit 0
fi

# ---------------------------------------------------------------------------
# The observer: the mark that it is missing, and starting it.
# ---------------------------------------------------------------------------
#
# ONLY WHERE AN OBSERVER SHOULD BE RUNNING. Four conditions, all of them: the
# switch is on (`CC_CMDS_OBSERVER` is not `off` and `CI` is empty), python3 is
# there, the chosen run's pinned copy carries `observer-protocol` — a run of a
# version the observer serves — and the observer is absent (no `observer.pid`,
# or its pid does not answer) or stale (its `heartbeat` epoch more than 30
# seconds old). Then ` · 관측기 낡음` takes an empty watcher slot.
#
# `ensure` is started on the first three conditions, at most every 30 seconds
# across every session on the machine, and it carries this session's
# registration. The epoch in `ensure.at` is only looked at here; when it is 30
# seconds old, one background shell takes the turn with `cc_observer_turn` and
# becomes `ensure` only if it got it. It is detached with every stream closed,
# so neither the turn nor the start delays this line or reaches it. Without
# `observer-turn.sh` nothing is started. A dormant run registers like any other,
# since the observer keeps a block for it too, but never carries the mark: its
# line says nobody is moving it, and a missing observer adds nothing to that.
# With the switch off neither happens, and this path's output and processes are
# what they were without an observer.
#
# A CALL FROM THE PANE (`CC_SL_PANE_FIELDS`) DOES NEITHER. The pane registers
# its own session and starts `ensure` itself once it has drawn; a start from
# here would take the turn first and hold the pane's registration back for
# 30 seconds. Its field row carries no mark either: the pane draws its own rows.
# When the pane is computing its own facts block (`CC_PANE_FACTS_OUT=1`), the
# field row is followed by `cc-sl-expires <epoch>`, so the pane's block expires
# by this selection's thresholds rather than by a copy of them, and with
# `CC_FACTS_NEXT=1` by `cc-sl-next <epoch>` for the same reason.
if [ "${CC_SL_PANE_FIELDS:-}" = "1" ] && [ "${CC_PANE_FACTS_OUT:-}" = 1 ]; then
  sl_pane_rows || sl_exit_fallback
  if [ "${CC_FACTS_NEXT:-}" = 1 ]; then
    sl_next_into sl_next
    printf '\ncc-sl-next\t%s' "$sl_next"
  fi
  exit 0
fi
sl_obs_on=0
if [ "${CC_CMDS_OBSERVER:-}" != off ] && [ -z "${CI:-}" ] && [ -z "${CC_SL_PANE_FIELDS:-}" ]; then
  if type -P python3 >/dev/null 2>&1; then sl_obs_on=1
  elif [ -x /usr/bin/python3 ]; then sl_obs_on=2
  fi
fi
if [ "$sl_obs_on" != 0 ] && [ -f "$CC_SL_DIR/observer.py" ]; then
  sl_obs_dir_into sl_od
  if [ -n "$sl_od" ]; then
    sl_at=""
    { IFS= read -r sl_at || [ -n "$sl_at" ]; } 2>/dev/null < "$sl_od/ensure.at" || sl_at=""
    case "$sl_at" in ''|*[!0123456789]*) sl_at=0 ;; esac
    if [ $((now - sl_at)) -ge 30 ] || [ "$sl_at" -gt "$now" ]; then
      sl_json_str_into session_id sl_sid
      sl_json_str_into transcript_path sl_tp
      sl_self=${BASH_SOURCE[0]}
      case "$sl_self" in /*) ;; *) sl_self="$CC_SL_DIR/statusline.sh" ;; esac
      # shellcheck source=./observer-turn.sh
      { . "$CC_SL_DIR/observer-turn.sh" && cc_observer_turn "$sl_od" || exit 0
        [ "$sl_obs_on" = 1 ] || export PATH="/usr/bin:$PATH"
        exec python3 "$CC_SL_DIR/observer.py" ensure --sl-session "$sl_sid" \
          --sl-script "$sl_self" --sl-transcript "$sl_tp"
      } </dev/null >/dev/null 2>&1 &
    fi
    if [ "${sl_dorm[$best_i]}" != 1 ]; then
      if [ -f "$best_rd/plugin/cc-cmds/orchestrator/observer-protocol" ]; then
        sl_p=""; sl_hbe=""
        { IFS= read -r sl_p || [ -n "$sl_p" ]; } 2>/dev/null < "$sl_od/observer.pid" || sl_p=""
        case "$sl_p" in ''|*[!0123456789]*) sl_p="" ;; esac
        if [ -z "$sl_p" ] || ! cc_pid_exists "$sl_p"; then
          sl_stale_mark=" · 관측기 낡음"
        else
          { IFS= read -r sl_hbe || [ -n "$sl_hbe" ]; } 2>/dev/null < "$sl_od/heartbeat" || sl_hbe=""
          case "$sl_hbe" in ''|*[!0123456789]*) sl_hbe=0 ;; esac
          [ $((now - sl_hbe)) -gt 30 ] && sl_stale_mark=" · 관측기 낡음"
        fi
      fi
    fi
  fi
fi

sl_render || sl_exit_fallback
exit 0
