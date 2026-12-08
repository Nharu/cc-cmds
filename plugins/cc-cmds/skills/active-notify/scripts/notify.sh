#!/usr/bin/env bash
# notify.sh {arm|fire-now|cancel|dismiss} [args]
# arm       <request_text> <context_hint> [mode] [--count=N]   mode: "single"|"repeat"|"until-done" (default "single"); --count default 1, normalize to 1 if invalid or >16
# fire-now  <workflow> <summary> [--final]                      model-driven dispatch — sub-event observation point;
#                                                               --final (read at any position) closes an until-done
#                                                               cycle and is ignored by single and repeat
# cancel                                                        deletes flag regardless of mode
# dismiss   <session_id>                                        hook-only: leaves that session's handled markers (cause
#                                                               `return`) in the attention spool when it exists, removes
#                                                               its banners, raises none, touches no flag
#                                                               (called by hooks/session-return-dismiss.sh)
set -euo pipefail
# Prepend brew install paths so terminal-notifier is discoverable in fire branch
# regardless of caller PATH (Apple Silicon /opt/homebrew/bin, Intel /usr/local/bin).
# Tests that need to exercise the "binary missing" branch on a host that has
# terminal-notifier installed can set CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1
# to skip the prepend and fully control PATH from the fixture.
if [[ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]]; then
  export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi

# Host-OS injection seam — tests inject CC_CMDS_NOTIFY_HOST_OS to drive the
# Darwin-vs-non-Darwin branches uniformly across CI legs (positive injection
# rather than a negative-framed bypass). Default = uname -s for normal use.
host_os="${CC_CMDS_NOTIFY_HOST_OS:-$(uname -s)}"

# This script's directory, canonical — the click handler is found from it.
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || script_dir=""

subcommand="${1:-}"; shift || true

flag_dir="${TMPDIR:-/tmp}/cc-cmds-active-notify"
# Session ID — empirically PPID is stable across Bash tool calls (= claude process PID),
# host-environment invariant — Bash tool subshells share claude process as parent across calls.
session_id="${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-claude-pid-$PPID}}"
# Filesystem-safe sanitizer — strip everything outside [A-Za-z0-9_.-]. The
# banner groups are built from the same value, and `@` lies outside this set,
# so `cc-cmds-active-notify-<safe_sid>@…` can never extend another session's
# slot. hooks/session-return-dismiss.sh keeps a copy of this expression for its
# state-file path; change the two together.
an_safe_sid() {
  local sid="$1"
  printf '%s' "${sid//[^A-Za-z0-9_.-]/_}"
}
safe_sid=$(an_safe_sid "$session_id")
flag_file="${flag_dir}/pending-${safe_sid}.flag"

# JSON string-value escape (BSD sed compatible) — handles \ and " in user phrases.
_json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# Shared dispatcher invoked by the `fire-now` case branch. Caller branch
# owns the preamble: declaring consuming/tmp/lockdir in enclosing scope,
# registering the EXIT trap, and running the ARM-existence pre-check
# ([[ -f "$flag_file" ]]). Inside this function only `workflow`/`summary`
# are `local` — trap-target variables MUST stay in branch scope so the EXIT
# trap can clean them up on any exit path.
dispatch_notifier() {
  # THE FAILURE IS REPORTED, and it used to be swallowed twice over — stderr to
  # /dev/null and the status to `|| true`. The asymmetry was the trap: the
  # "binary missing" branch above prints a hint, so a caller learned about that
  # failure and about no other. A dispatch that ran and was refused looked
  # exactly like one that worked, and the model reporting to the user read the
  # silence as success and said the notification had been sent.
  #
  # Measured: `Could not request notification permission: Notifications are not
  # allowed for this application`, exit 3, four times in a row, with nothing
  # reaching the caller. The cause was outside this repository — an upgraded
  # Homebrew bundle that Launch Services had not registered — but the diagnosis
  # took three wrong guesses precisely because the message existed and was
  # being discarded.
  #
  # Still non-fatal: a failed banner must not fail the caller's work. What
  # changes is only that it says so.
  local err rc=0
  err=$(terminal-notifier "$@" 2>&1) || rc=$?
  if [[ $rc -ne 0 ]]; then
    printf '[cc-cmds] 알림 배너 발사 실패 (rc=%s): %s\n' "$rc" "${err:-무출력}" >&2
    return "$rc"
  fi
  return 0
}

# The flag's `armed_at`, read the same way as the counters. It only names the
# banner group of a piled-up fire, so an unreadable value is `0` rather than a
# reason to clear the flag.
read_armed_at() {
  local raw
  raw=$(grep -oE '"armed_at":[0-9]+' "$flag_file" | head -1 || true)
  if [[ -n "$raw" ]]; then
    printf '%s' "${raw##*:}"
  else
    printf '0'
  fi
}

# an_seat_claim — claim the one-shot seat ticket the PreToolUse hook issued for
# this call (hooks/active-notify-pretool.sh) and set seat_claimed to 1 only when
# it was a live ticket: a regular file owned by this user, not a symbolic link,
# moved away by this process, holding an issue time at most 60 seconds old.
# The ticket is consumed on every path that reaches it. Prints nothing and
# never fails.
seat_claimed=0
an_seat_claim() {
  local name="${CC_CMDS_ACTIVE_NOTIFY_SEAT_TICKET:-}" f c content now
  seat_claimed=0
  [[ "$name" =~ ^[0-9a-f]{32}$ ]] || return 0
  f="${HOME:-}/.local/state/cc-cmds/active-notify-seat/${name}"
  if [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ]; then
    :
  else
    return 0
  fi
  c="$f.claimed.$$"
  mv "$f" "$c" >/dev/null 2>&1 || return 0
  if [ -L "$c" ]; then
    rm -f "$c" >/dev/null 2>&1 || :
    return 0
  fi
  content=$(cat "$c" 2>/dev/null) || content=''
  rm -f "$c" >/dev/null 2>&1 || :
  # Shape first, arithmetic second, so a malformed value cannot reach `$(( ))`.
  [[ "$content" =~ ^[0-9]{1,12}$ ]] || return 0
  now=$(date +%s 2>/dev/null) || return 0
  [[ "$now" =~ ^[0-9]{1,12}$ ]] || return 0
  if (( 10#$now - 10#$content >= 0 && 10#$now - 10#$content <= 60 )); then
    seat_claimed=1
  fi
  return 0
}

# an_remote_seat_ok — a remote copy is left only for a claimed ticket from the
# router seat. The seat predicate is not copied: its owner file is sourced in a
# subshell that discards all output, so nothing it defines reaches this process
# and no shared banner function is called.
an_remote_seat_ok() {
  [[ "$seat_claimed" == "1" ]] || return 1
  ( . "$script_dir/../../../orchestrator/notify-run.sh" && cc_caller_is_router ) </dev/null >/dev/null 2>&1
}

# an_source_tap — source the attention tap library; false when it cannot be.
an_source_tap() {
  local f="$script_dir/../../../orchestrator/attention.sh"
  [ -f "$f" ] || return 1
  . "$f" >/dev/null 2>&1 || return 1
  declare -F cc_attention_emit >/dev/null 2>&1 || return 1
  declare -F cc_attention_handled >/dev/null 2>&1 || return 1
}

# an_emit_completion <slot> <title> <body> — leave one active-notify event in
# the attention spool, record first and banner second. The slot is the group
# the fire's banner carries (or would carry on a host that cannot raise one).
# The event belongs to this session and not to a run, so the origin fields are
# set for this one call: the dispatcher's own session id, and no run or repo.
# Never changes this script's status or output.
an_emit_completion() {
  an_remote_seat_ok || return 0
  an_source_tap || return 0
  CC_NOTIFY_SESSION_ID="$session_id" RUN_ID= CC_NOTIFY_REPO= \
    cc_attention_emit active-notify "$1" "$2" "$3" >/dev/null 2>&1 || true
  return 0
}

# repeat_unraised_exit <workflow> <summary> — the repeat fire that cannot raise
# a banner (non-macOS host, or terminal-notifier missing). The flag is left as
# it is, so the slot is the group the next raised fire would carry. Called with
# the lock held; a corrupt fire_count ends without an event and without
# touching the flag.
repeat_unraised_exit() {
  local raw n a
  raw=$(grep -oE '"fire_count":[0-9]+' "$flag_file" | head -1 || true)
  [[ -n "$raw" ]] || exit 0
  n="${raw##*:}"
  a=$(read_armed_at)
  rmdir "$lockdir" 2>/dev/null || :
  an_emit_completion "cc-cmds-active-notify-${safe_sid}@${a}.$(( 10#$n + 1 ))" "cc-cmds ${1}" "${2}"
  exit 0
}

dispatch_fire() {
  local workflow="$1" summary="$2" final="${3:-0}" group ud_final=0

  # === Acquire fire-branch lock (POSIX-atomic mkdir, no external dep) ===
  # Covers schema/mode check + read-modify-write + mv. Prevents chain-reaction
  # race where one process's corrupt-flag cleanup makes other processes see
  # flag absent and silent-skip. Concurrent fires (multi-session, parallel
  # fire-now calls for armCount>1 sub-events) are serialized here.
  lock_wait=0
  while ! mkdir "$lockdir" 2>/dev/null; do
    sleep 0.001
    lock_wait=$(( lock_wait + 1 ))
    # 10s timeout — dogfood scope race is rare; longer wait suggests stuck lock.
    # No force-clean: it caused chain-reaction by stealing another process's
    # lock under contention. Silent skip is acceptable trade-off.
    [[ $lock_wait -gt 10000 ]] && exit 0
  done

  # Re-check flag presence after lock acquisition (predecessor may have consumed)
  [[ -f "$flag_file" ]] || exit 0

  # Schema strict-equality — rejects v1.x (schema=1/2) AND future (schema>=4).
  # schema=2 was the v1.5 shape; v2.0.0+ uses schema=3 with the arm_count field.
  schema=$(grep -oE '"schema":[0-9]+' "$flag_file" | head -1 | sed 's/.*:\([0-9][0-9]*\)/\1/' || true)
  if [[ "${schema:-0}" != "3" ]]; then
    printf '[cc-cmds] active-notify: cleared stale flag (schema=%s; v2.0.0+ requires schema=3 — re-ARM to resume).\n' "${schema:-?}" >&2
    rm -f "$flag_file"; exit 0
  fi

  # Mode-validity guard — corrupt mode values (uppercase REPEAT, garbage) must
  # fail-closed at this gate to prevent fall-through into the repeat branch
  # via the != "single" comparison (would otherwise yield unbounded fire).
  # Extraction is broad ([^"]*) so corrupt values surface in stderr audit.
  flag_mode=$(grep -oE '"mode":"[^"]*"' "$flag_file" | head -1 | sed 's/.*"\([^"]*\)"$/\1/' || true)
  if [[ "$flag_mode" != "single" && "$flag_mode" != "repeat" && "$flag_mode" != "until-done" ]]; then
    printf '[cc-cmds] active-notify: cleared flag with invalid mode (%s).\n' "${flag_mode:-<missing>}" >&2
    rm -f "$flag_file"; exit 0
  fi
  # The closing marker means something only to an until-done flag; single and
  # repeat fire exactly as they do without it.
  if [[ "$flag_mode" == "until-done" && "$final" == "1" ]]; then
    ud_final=1
  fi

  # === Mode-specific state mutation (lock-protected) ===
  # single contract: armCount-aware — intermediate fires increment fire_count
  #                  and preserve the flag (sed update); final fire (when
  #                  new_count reaches arm_count) consumes the flag (mv -n).
  # repeat contract: terminal-notifier missing → preserve flag (no mutation)
  #                  so subsequent turns can fire once binary is installed.
  # until-done contract: a fire without --final is a repeat fire. A fire with
  #                  --final is the last one: it consumes the flag (mv -n) on
  #                  every host, with or without terminal-notifier, because a
  #                  cycle left open after the work is done would ring for the
  #                  next run's events.
  if [[ "$flag_mode" == "single" ]]; then
    raw_count=$(grep -oE '"fire_count":[0-9]+' "$flag_file" | head -1 || true)
    raw_armcount=$(grep -oE '"arm_count":[0-9]+' "$flag_file" | head -1 || true)
    if [[ -z "$raw_count" || -z "$raw_armcount" ]]; then
      printf '[cc-cmds] active-notify: cleared corrupt flag (fire_count/arm_count missing or malformed).\n' >&2
      rm -f "$flag_file"; exit 0
    fi
    fire_count=$(printf '%s' "$raw_count" | sed 's/.*:\([0-9][0-9]*\)/\1/')
    arm_count=$(printf '%s' "$raw_armcount" | sed 's/.*:\([0-9][0-9]*\)/\1/')
    armed_at=$(read_armed_at)
    new_count=$(( fire_count + 1 ))
    ts=$(date -u +%s)

    if [[ "$new_count" -ge "$arm_count" ]]; then
      # Final fire — atomic consume (mv -n) ends the lifecycle.
      consuming="${flag_file}.consuming-$$"
      mv -n "$flag_file" "$consuming" 2>/dev/null || exit 0
    else
      # Intermediate fire — increment fire_count + last_fire_at, preserve flag.
      tmp="${flag_file}.tmp-$$"
      sed -E -e "s/\"fire_count\":[0-9]+/\"fire_count\":${new_count}/" \
             -e "s/\"last_fire_at\":(null|[0-9]+)/\"last_fire_at\":${ts}/" \
             "$flag_file" > "$tmp"
      mv "$tmp" "$flag_file"
      tmp=""
    fi
  elif [[ "$ud_final" == "1" ]]; then
    # until-done --final — the field check comes before the host and tool
    # checks: the event slot "<slot>@<armed_at>.<fire_count + 1>" cannot be
    # built without fire_count, and the cycle must not outlive the work, so a
    # flag missing either field is cleared on every host, with no event.
    raw_count=$(grep -oE '"fire_count":[0-9]+' "$flag_file" | head -1 || true)
    raw_last=$(grep -oE '"last_fire_at":(null|[0-9]+)' "$flag_file" | head -1 || true)
    if [[ -z "$raw_count" || -z "$raw_last" ]]; then
      printf '[cc-cmds] active-notify: cleared corrupt flag (fire_count/last_fire_at missing or malformed).\n' >&2
      rm -f "$flag_file"; exit 0
    fi
    fire_count=$(printf '%s' "$raw_count" | sed 's/.*:\([0-9][0-9]*\)/\1/')
    armed_at=$(read_armed_at)
    fire_count=$(( fire_count + 1 ))
    consuming="${flag_file}.consuming-$$"
    mv -n "$flag_file" "$consuming" 2>/dev/null || exit 0
  else
    # repeat, and until-done without --final — preserves the flag indefinitely
    # (until CANCEL, or for until-done the --final fire). arm_count is
    # stored verbatim but ignored at runtime (storage shape mode-uniform,
    # runtime semantics mode-asymmetric).
    if [[ "$host_os" != "Darwin" ]]; then
      repeat_unraised_exit "$workflow" "$summary"   # preserve flag (non-macOS host)
    fi
    if ! command -v terminal-notifier >/dev/null 2>&1; then
      hint="${TMPDIR:-/tmp}/cc-cmds-notify-hint"
      [[ -f "$hint" ]] || { printf '[cc-cmds] install terminal-notifier for desktop notifications\n' >&2; touch "$hint"; }
      repeat_unraised_exit "$workflow" "$summary"   # preserve flag for next turn
    fi
    raw_count=$(grep -oE '"fire_count":[0-9]+' "$flag_file" | head -1 || true)
    raw_last=$(grep -oE '"last_fire_at":(null|[0-9]+)' "$flag_file" | head -1 || true)
    if [[ -z "$raw_count" || -z "$raw_last" ]]; then
      printf '[cc-cmds] active-notify: cleared corrupt flag (fire_count/last_fire_at missing or malformed).\n' >&2
      rm -f "$flag_file"; exit 0
    fi
    fire_count=$(printf '%s' "$raw_count" | sed 's/.*:\([0-9][0-9]*\)/\1/')
    armed_at=$(read_armed_at)
    fire_count=$(( fire_count + 1 ))
    ts=$(date -u +%s)
    tmp="${flag_file}.tmp-$$"
    sed -E -e "s/\"fire_count\":[0-9]+/\"fire_count\":${fire_count}/" \
           -e "s/\"last_fire_at\":(null|[0-9]+)/\"last_fire_at\":${ts}/" \
           "$flag_file" > "$tmp"
    mv "$tmp" "$flag_file"
    tmp=""
  fi

  # === Release lock BEFORE terminal-notifier (minimize hold time) ===
  rmdir "$lockdir" 2>/dev/null || :

  # === Banner group, computed once ===
  # The same string names the banner's group and the attention event's slot,
  # so the two are equal by construction.
  # single, arm_count == 1 ↔ classic 1-shot ARM: the per-session slot
  # "cc-cmds-active-notify-<safe_sid>", so a new banner replaces this session's
  # previous one and never another session's. armCount > 1 gives every
  # sub-event its own group "<slot>@<armed_at>.<n>", so the banners pile up in
  # Notification Center and the return hook can still find and remove them.
  # repeat and until-done — a different group on every fire
  # ("<slot>@<armed_at>.<fire_count>"), so the banners pile up (dynamic-trust
  # anti-spam) the same way; the until-done --final fire takes the next number,
  # since its fire_count was counted up above before the flag was consumed.
  if [[ "$flag_mode" == "single" ]]; then
    if [[ "$arm_count" -eq 1 ]]; then
      group="cc-cmds-active-notify-${safe_sid}"
    else
      group="cc-cmds-active-notify-${safe_sid}@${armed_at}.${new_count}"
    fi
  else
    group="cc-cmds-active-notify-${safe_sid}@${armed_at}.${fire_count}"
  fi

  # === Remote attention event — before any banner branch ===
  # Every fire that got this far leaves it, whether or not a banner can be
  # raised or succeeds.
  an_emit_completion "$group" "cc-cmds ${workflow}" "${summary}"

  # === Click value ===
  # Every banner carries `-execute`: the handler's focus command for the tmux
  # pane this process runs in, or `:` when there is none. Built after the flag
  # is already changed, so a failure here must not end the script — the final
  # fire has consumed the flag and would otherwise lose its banner and return
  # non-zero to the caller.
  click=$(/bin/bash "$script_dir/../../../orchestrator/notify-focus.sh" exec-arg 2>/dev/null) || click=':'
  [[ "$click" == /* ]] || click=':'

  # === terminal-notifier dispatch ===
  # The until-done --final fire takes the single path: it holds $consuming and
  # removes it whether or not a banner can be raised.
  if [[ "$flag_mode" == "single" || "$ud_final" == "1" ]]; then
    if [[ "$host_os" != "Darwin" ]]; then
      # Final-fire path has $consuming set; intermediate path has $consuming=""
      # (declared in outer case branch). `rm -f ""` is a safe no-op so the
      # intermediate flag mutation persists for the next fire-now call.
      rm -f "$consuming"
      exit 0
    fi
    if ! command -v terminal-notifier >/dev/null 2>&1; then
      hint="${TMPDIR:-/tmp}/cc-cmds-notify-hint"
      [[ -f "$hint" ]] || { printf '[cc-cmds] install terminal-notifier for desktop notifications\n' >&2; touch "$hint"; }
      rm -f "$consuming"
      exit 0
    fi
    # NO LEADING BRACKET IN A TITLE. terminal-notifier swallows a title whose
    # first character is one of `[ ( { < " -` — the banner still appears, but
    # with the application's own name in place of the title, so a bracketed
    # source marker erased the very thing it was there to mark. Measured against
    # the real binary: `cc-cmds 손 필요` renders as itself, `[cc-cmds] 손 필요`
    # renders as `Terminal`. The bare marker is kept because there is no way to
    # change the application name (`-sender` and `-appIcon` are discontinued), so
    # the title is the only place provenance can live.
    #
    # EVERY FIRE MAKES A SOUND. `-sound default` rides on every mode: a banner is
    # one event told to a person, and each fire tells a new one. That holds for
    # the single one-shot fire too, which reuses the session's slot — the earlier
    # ARM's banner belongs to an event already over, and terminal-notifier
    # removes the delivered notification of that group before it adds the new
    # request with its sound, so the sound plays once per fire.
    notifier_args=( -title "cc-cmds ${workflow}" -message "${summary}" -execute "$click" -group "$group" -sound default )
    dispatch_notifier "${notifier_args[@]}" || true
  else
    # repeat and until-done without --final — same swallowing rule and the same
    # sound as the single-mode dispatch above; each fire has its own group, so
    # its own banner.
    dispatch_notifier \
      -title "cc-cmds ${workflow}" \
      -message "${summary}" \
      -execute "$click" \
      -group "$group" \
      -sound default || true
  fi
}

case "$subcommand" in
  arm)
    request_text="${1:-}"; context_hint="${2:-}"; notify_mode="${3:-single}"
    [[ "$notify_mode" == "single" || "$notify_mode" == "repeat" || "$notify_mode" == "until-done" ]] || notify_mode="single"
    # --count=N — parse-anywhere flag so existing call shapes
    # (arm <r> <c>, arm <r> <c> single, arm <r> <c> repeat) stay backward compat.
    # repeat and until-done store it and never read it.
    # Out-of-bounds normalization mirrors mode normalize-to-single: invalid
    # input → default (1), no error surfaced. >16 cap stops accidental spray.
    arm_count=1
    for arg in "$@"; do
      case "$arg" in
        --count=*) arm_count="${arg#--count=}" ;;
      esac
    done
    if ! [[ "$arm_count" =~ ^[0-9]+$ ]] || [[ "$arm_count" -lt 1 || "$arm_count" -gt 16 ]]; then
      arm_count=1
    fi
    mkdir -p "$flag_dir"
    ts=$(date -u +%s)
    esc_req=$(_json_escape "$request_text")
    esc_ctx=$(_json_escape "$context_hint")
    esc_sid=$(_json_escape "$session_id")
    # Idempotent overwrite — schema:3 fresh write every ARM call. Compact JSON
    # (no whitespace after `:` or `,`) is the dispatcher's grep -oE field-read
    # assumption — hand-baked fixture flags MUST follow the same shape.
    printf '{"schema":3,"armed_at":%s,"session_id":"%s","request_text":"%s","context_hint":"%s","mode":"%s","arm_count":%s,"fire_count":0,"last_fire_at":null}\n' \
      "$ts" "$esc_sid" "$esc_req" "$esc_ctx" "$notify_mode" "$arm_count" > "$flag_file"
    exit 0
    ;;

  fire-now)
    # --final is taken out wherever it stands, before the two positional
    # arguments are read, so `fire-now --final <w> <s>` names the same workflow
    # and summary as `fire-now <w> <s> --final`.
    final=0; positional=()
    for arg in "$@"; do
      if [[ "$arg" == "--final" ]]; then final=1; else positional+=("$arg"); fi
    done
    workflow="${positional[0]:-notify}"; summary="${positional[1]:-완료}"
    # Branch-local outer scope: trap-target variables MUST stay declared here
    # (not inside dispatch_fire) — `local` inside the function would put them
    # out of scope at trap-firing time. Trap commands suffix `|| :` to swallow
    # non-zero exits under `set -euo pipefail`.
    consuming=""; tmp=""; lockdir="${flag_file}.lockdir"
    trap 'rmdir "$lockdir" 2>/dev/null || :; rm -f "${consuming:-}" "${tmp:-}" 2>/dev/null || :' EXIT
    # The seat ticket is claimed before every other check, so a call that ends
    # early (no flag, a stage seat) still leaves no ticket behind.
    an_seat_claim
    [[ -f "$flag_file" ]] || exit 0
    dispatch_fire "$workflow" "$summary" "$final"
    exit 0
    ;;

  cancel)
    rm -f "$flag_file"
    exit 0
    ;;

  dismiss)
    # Called only by hooks/session-return-dismiss.sh when the person returns to
    # a session, after its switch and router-seat checks — so the seat is not
    # judged again here. First it leaves the handled-marker pair for that
    # session's active-notify events (the exact slot and the "<slot>@" prefix,
    # cause `return`) when the attention spool exists, on any host and with or
    # without terminal-notifier. Then it removes that session's slot and every
    # "<slot>@…" pile-up group; the global "cc-cmds-active-notify" of the
    # permission-test bypass matches neither shape. Raises no banner, touches no
    # flag or lock, prints nothing.
    target_sid="${1:-}"
    [[ -n "$target_sid" ]] || exit 0
    slot="cc-cmds-active-notify-$(an_safe_sid "$target_sid")"
    if an_source_tap; then
      cc_attention_handled "$slot" return </dev/null >/dev/null 2>&1 || true
      cc_attention_handled "$slot@" return prefix </dev/null >/dev/null 2>&1 || true
    fi
    [[ "$host_os" == "Darwin" ]] || exit 0
    command -v terminal-notifier >/dev/null 2>&1 || exit 0
    listing=$(terminal-notifier -list ALL 2>/dev/null) || exit 0
    first=1
    while IFS= read -r line; do
      if [[ $first -eq 1 ]]; then first=0; continue; fi
      g="${line%%$'\t'*}"
      if [[ "$g" == "$slot" || "$g" == "$slot@"* ]]; then
        terminal-notifier -remove "$g" >/dev/null 2>&1 || :
      fi
    done <<< "$listing"
    exit 0
    ;;

  *)
    printf 'notify.sh: unknown subcommand "%s" (arm|fire-now|cancel|dismiss)\n' "$subcommand" >&2
    exit 1
    ;;
esac
