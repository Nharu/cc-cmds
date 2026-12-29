#!/usr/bin/env bash
# observer-turn.sh — which draw may start `observer.py ensure`.
#
# A SOURCED LIBRARY. The status line and the status pane source it, in the
# background, once `ensure.at` looks 30 seconds old, and start `ensure` only
# when `cc_observer_turn` succeeds. Sourcing defines functions and one constant,
# prints nothing, sources nothing and is safe under the caller's `set -u`.
#
# WHY THE SHELL TAKES THE TURN. python3 can take many seconds to come up on a
# loaded host, and several sessions draw at once. A start recorded by the
# process that was started leaves all that time for other draws to start one
# more each. Here the epoch is on disk before anything is started.
#
# TWO FILES, both in the observer's state directory:
#
#   ensure.at             the epoch of the last turn, one line
#   ensure.turn.<at>.<k>  a claim: the claimant's epoch, one line. <at> is the
#                         `ensure.at` it read (0 when absent or not a number)
#                         and <k> is how many whole 30-second windows have
#                         passed since then
#
# A claim becomes `ensure.at` by rename, so none is left on the ordinary path.
# The name carries the turn it follows, so the name of a finished turn is never
# used again and removing somebody else's claim can only stop its owner from
# starting, never let a second one start.
#
# THE ORDER OF THE STEPS IS WHAT MAKES THE TURN EXCLUSIVE. Do not reorder them.
#
#   1. The clock is read afresh, after `ensure.at`. The caller's own clock was
#      read when its draw began, and an `ensure.at` written during the draw
#      would look like a time in the future and count as due.
#   2. The claim is created exclusively (`set -C`), so one shell per <at> and
#      window gets it. It is a shell builtin: a loser spends no process on it.
#   3. The other claims on the same <at> are looked at AFTER creating one's own.
#      Two shells on either side of a window boundary create different names, and
#      because each looks only once its own exists, at least one sees the other.
#      Both may give way; the next draw tries again.
#   4. A claim 30 seconds old is removed and passed over, so a shell that died
#      holding one blocks nothing for longer. If its owner was alive after all,
#      the owner's rename fails and it starts nothing. An EMPTY claim — its
#      owner died between opening the file and writing the line — has no epoch
#      to age it by, so it is passed over once it is two windows behind, which
#      is 30 to 60 seconds.
#   5. `ensure.at` is read again before the rename, so a shell that was held up
#      for long cannot take a turn that has already been taken.
#   6. Only the shell whose rename succeeds starts `ensure`. The claim goes and
#      `ensure.at` changes in one step, so nobody reads it empty or half
#      written.
#
# A start that fails or dies is tried again by the first draw 30 seconds after
# its turn. Where the directory cannot be written there is no turn and no start;
# `ensure` could do nothing there either.
#
# Compatibility: bash 3.2.

CC_OBSERVER_TURN_S=30

cc_observer_epoch_into() {
  # cc_observer_epoch_into <var> — the current epoch, or empty. Only bash 3.2,
  # which has neither builtin clock, spends a `date`.
  local e=""
  if [ -n "${EPOCHSECONDS:-}" ]; then e=$EPOCHSECONDS
  else
    printf -v e '%(%s)T' -1 2>/dev/null || e=""
    case "$e" in ''|*[!0123456789]*) e=$(exec date -u +%s 2>/dev/null) ;; esac
  fi
  case "$e" in ''|*[!0123456789]*) e="" ;; esac
  printf -v "$1" '%s' "$e"
}

cc_observer_num_into() {
  # cc_observer_num_into <file> <var> — the number on the file's first line, or
  # empty when the file is absent, empty or holds anything else.
  local n=""
  { IFS= read -r n || [ -n "$n" ]; } 2>/dev/null < "$1" || n=""
  case "$n" in *[!0123456789]*) n="" ;; esac
  printf -v "$2" '%s' "$n"
}

cc_observer_turn() {
  # cc_observer_turn <observer state directory> — succeeds when this shell has
  # taken the turn and is the one to start `ensure`.
  local d="$1" at t k f p mine again
  # `ensure` does nothing in a pipeline stage's environment, so a stage's draw
  # must not spend the turn another session would register with.
  [ -z "${CC_PIPELINE_SEGMENT:-}${CC_PIPELINE_STAGE_ID:-}" ] || return 1
  cc_observer_num_into "$d/ensure.at" at; at=${at:-0}
  cc_observer_epoch_into t; [ -n "$t" ] || return 1
  [ $((t - at)) -ge "$CC_OBSERVER_TURN_S" ] || [ "$at" -gt "$t" ] || return 1
  [ -d "$d" ] || ( umask 077; mkdir -p "$d" ) 2>/dev/null || return 1
  k=$(( (t - at) / CC_OBSERVER_TURN_S ))
  mine="$d/ensure.turn.$at.$k"
  ( umask 077; set -C; printf '%s\n' "$t" > "$mine" ) 2>/dev/null || return 1
  for f in "$d/ensure.turn.$at."*; do
    [ "$f" = "$mine" ] && continue
    [ -e "$f" ] || continue
    cc_observer_num_into "$f" p
    if [ -n "$p" ]; then
      if [ $((t - p)) -ge "$CC_OBSERVER_TURN_S" ]; then rm -f "$f"; continue; fi
    elif [ "${f##*.}" -le $((k - 2)) ]; then rm -f "$f"; continue
    fi
    rm -f "$mine"; return 1
  done
  cc_observer_num_into "$d/ensure.at" again; again=${again:-0}
  if [ "$again" != "$at" ]; then rm -f "$mine"; return 1; fi
  mv -f "$mine" "$d/ensure.at" 2>/dev/null || return 1
}
