#!/usr/bin/env bash
#
# session-permission-notify.sh — the permission prompt seat.
#
# WHAT IT IS FOR. A permission dialog stops the session until a person answers,
# so this seat leaves a `permission` attention event — the tool name and a
# readable summary of its input, uncut — and the remote side can show what is
# waiting. It raises a local banner for ONE dialog only, the one that asks to
# read every canvas comment (`read_all_comments`); for every other dialog it
# calls no notifier, and what the person sees at the machine is the dialog.
#
# THE COMMENT READ BANNER. Its token is `session-comment-read`, one slot per
# session, and its body is a fixed sentence: no comment text and no tool input
# goes into it. `banner.<fp>` marks a dialog whose banner was raised. The
# detached job raises it after the event and after the move to `open.<fp>`,
# waits for the notifier, and looks at `open.<fp>` again: a dialog that closed
# meanwhile has its banner taken down there. Every closing role takes the banner
# down only when it removed a `banner.*` file itself and none is left, so a
# dialog that raised none never reaches the notifier, and of two open dialogs
# the first to close leaves the banner up.
#
# ONE SCRIPT, SEVEN ROLES, NINE hooks.json ENTRIES. The role is the first
# argument, so the cheap path is chosen before any payload is parsed:
#   request      PermissionRequest            — the main seat
#   notification Notification(permission_prompt) — the fallback signal
#   settle       PostToolUse / PostToolUseFailure / PermissionDenied (`*`)
#   agent-start  SubagentStart
#   agent-stop   SubagentStop
#   stop         Stop                         — the turn ended
#   prompt       UserPromptSubmit             — the person came back
# The writer and the reader of the state files live in this one file so that
# the paths and the fingerprint move together. The contract is the
# "The permission prompt seat" section of README.md next door.
#
# ONE SLOT PER DIALOG. The slot is `cc-cmds-permission-<sid>@<fingerprint>`,
# the fingerprint being the first 16 hex digits of the sha256 of
# `{tool_name, tool_input}` as key-sorted compact JSON. A handled marker matches
# by slot and time alone, so one slot per session would let the result of one
# parallel call close another dialog that is still open. The fallback signal's
# event uses `…@notification`, and the turn end and the return close the whole
# session with the prefix marker `cc-cmds-permission-<sid>@`.
#
# THE EVENT IS WRITTEN DETACHED. The dialog appears only once this hook has
# returned, so the synchronous part does the seat checks, records the time,
# computes the fingerprint and creates `pending.<fp>`; the summary, the
# redaction and the event go to a detached job. `CC_CMDS_NOTIFY_PERMISSION_SYNC=1`
# runs that job in the foreground, for tests only.
#
# ANSWERABLE ONLY WHERE A REMOTE DECISION CAN LAND. The request's event carries
# `actionable: true` only when `CC_CMDS_REMOTE_PERMISSION_DECISION` is exactly
# `1`, `CLAUDE_CODE_ENTRYPOINT` is `cli` (any other value, empty included, is
# read as a non-interactive session), none of the five pipeline markers is set
# and no `agent.*` marker of the session exists. Otherwise it is `false`, with
# the same reply target for display. The decision itself is taken by the
# remote-reply mod's PermissionRequest hook and `session-permission-decide.sh`,
# never by this seat.
#
# THE MARKER NAMES ITS DIALOG. `pending.<fp>` (and `open.<fp>` after the move,
# which keeps the bytes) holds one line `<fp> <normalized key>`. The decision
# helper re-serializes the tool input it was handed, so its fingerprint bytes
# may differ from this seat's; it finds the marker by the normalized key, whose
# numbers are rewritten by jq arithmetic first, and takes the fingerprint the
# marker names.
#
# PENDING, THEN OPEN, SO A MARKER NEVER PRECEDES ITS EVENT. A settle signal can
# arrive before the detached job wrote the event. A marker written then would
# carry an earlier time than the event and close nothing. So a settle that
# finds `pending.<fp>` only removes it, and the detached job, whose move to
# `open.<fp>` then fails, writes the exact marker itself after the event. The
# move happens once, so every interleaving leaves exactly one marker.
#
# WHY `set -uo pipefail` AND NOT `-e`: the same reasons as the banner seats
# (see session-ask-notify.sh). `cc_notify_session_enabled` and
# `cc_caller_is_router` answer a normal false with status 1, and both are
# called inside `if !`. Every path exits 0 with nothing on stdout or stderr: a
# PermissionRequest hook's stdout is a decision channel, so a stray byte could
# change the permission flow, and this seat never answers the dialog.
#
# WHY THE SUBAGENT GATE READS `agent_id` AND NOT `agent_type`: `agent_type` is
# also present on a main thread started with `--agent`; only `agent_id` marks a
# spawned agent. Every `jq` call drops its stderr.
set -uo pipefail

role="${1:-}"
case "$role" in
  request|notification|settle|agent-start|agent-stop|stop|prompt) ;;
  *) exit 0 ;;
esac

base="${TMPDIR:-/tmp}"
base="${base%/}/cc-cmds-permission"

# The cheap path. Every tool call of every session reaches `settle`, so when no
# dialog is open anywhere one glob is the whole cost: no jq, no sourcing, and
# stdin is left unread. A `banner.*` left without its `open.*` counts as open, so
# the turn end or the return still takes that banner down.
any_exists() {
  local f
  for f in "$@"; do
    if [ -e "$f" ]; then return 0; fi
  done
  return 1
}
case "$role" in
  settle|stop|prompt)
    if ! any_exists "$base"/*/open.* "$base"/*/pending.* "$base"/*/banner.*; then exit 0; fi
    ;;
esac

# Same PATH prepend and seam as the banner seats, so `jq` is found whatever
# PATH the harness hands down and a test can shadow the binaries.
if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)

plugin_root="${CLAUDE_PLUGIN_ROOT:-}"
if [ -z "$plugin_root" ]; then
  plugin_root=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd) || exit 0
fi
emitter="$plugin_root/orchestrator/notify-run.sh"
tap="$plugin_root/orchestrator/attention.sh"
[ -f "$emitter" ] || exit 0
[ -f "$tap" ] || exit 0
# shellcheck source=/dev/null
. "$emitter" >/dev/null 2>&1 || exit 0

# The session banner switch: a person who switched the session banners off gets
# no remote copy of a prompt either.
if ! cc_notify_session_enabled; then exit 0; fi
# A pipeline stage session has nobody at the dialog's other end.
if ! cc_caller_is_router; then exit 0; fi

# The session id goes into the slot and the state path as is, so it must
# already be in the `safe_sid` alphabet; `.` and `..` would name another path.
sid=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)
[[ $sid =~ ^[A-Za-z0-9_.-]+$ ]] || exit 0
case "$sid" in
  .|..) exit 0 ;;
esac

umask 077
dir="$base/$sid"
slot_prefix="cc-cmds-permission-$sid@"

agent_id=$(printf '%s' "$input" | jq -r '.agent_id // empty' 2>/dev/null)

now_ms() {
  local ms
  ms=$(/usr/bin/perl -MTime::HiRes=time -e 'printf "%d\n", time() * 1000' 2>/dev/null) || ms=""
  case "$ms" in
    ''|*[!0123456789]*) ms="$(date +%s 2>/dev/null)000" ;;
  esac
  printf '%s' "$ms"
}

# The first 16 hex digits of the sha256 of `{tool_name, tool_input}` as
# key-sorted compact JSON. `request` and `settle` call this one function, so the
# two sides cannot disagree on the bytes hashed.
fingerprint() {
  hash16 '{tool_name, tool_input}'
}

# The normalized key: the same object with every number rewritten by jq
# arithmetic (`.+0`), so `1`, `1.0` and `1e0` — and a large integer the hook
# above re-serialized as a double — all hash alike. The decision helper computes
# this key from its own input and finds the dialog's marker by it; the marker
# then names the fingerprint, so the slot stays the one this seat wrote.
normkey() {
  hash16 '{tool_name, tool_input} | walk(if type == "number" then . + 0 else . end)'
}

# hash16 <jq filter> — the first 16 hex digits of the sha256 of the filter's
# key-sorted compact output on the payload, followed by a newline.
hash16() {
  local canon sum
  canon=$(printf '%s' "$input" | jq -cS "$1" 2>/dev/null) || return 1
  [ -n "$canon" ] || return 1
  if command -v shasum >/dev/null 2>&1; then
    sum=$(printf '%s\n' "$canon" | shasum -a 256 2>/dev/null) || return 1
  elif command -v sha256sum >/dev/null 2>&1; then
    sum=$(printf '%s\n' "$canon" | sha256sum 2>/dev/null) || return 1
  else
    return 1
  fi
  sum="${sum%% *}"
  sum="${sum:0:16}"
  case "$sum" in
    *[!0123456789abcdef]*) return 1 ;;
  esac
  [ "${#sum}" -eq 16 ] || return 1
  printf '%s' "$sum"
}

title_for() {
  local t
  t=$(cc_notify_session_title_read "$sid" 2>/dev/null) || t=""
  if [ -n "$t" ]; then
    printf 'cc-cmds · %s · 권한 확인을 기다립니다' "$t"
  else
    printf 'cc-cmds · 권한 확인을 기다립니다'
  fi
}

# The redaction, applied inside jq so the raw value never passes through a
# shell variable on its way to the attachment. Each shape is replaced by
# `[가림]`; for an assignment, a header, a flag and a URL only the value goes.
# A flag's value is found after `=` or blanks (the flag quoted or not), after a backslash line
# continuation, on the next YAML list item, and after a comma as the next element
# of a list, quoted or not and whatever quote the flag carries (`"--secret", "v"`,
# `['--token', 'v']`, `[--token, v]`, `"--token", 'v'`); an unquoted value ends at
# a blank, `,`, `]` or `}`, never starts with `[` (so `[가림]` is not taken again),
# and is never the next flag (`--token, --secret`) or a YAML item's lone `-`; a
# lone backslash is never taken as the value.
# shellcheck disable=SC2016
redact_defs='
def red:
  gsub("-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z ]*PRIVATE KEY-----"; "[가림]")
  | gsub("(?<k>authorization[ \\t]*:[ \\t]*)[^\\n\\r\"'"'"']+"; "\(.k)[가림]"; "i")
  | gsub("\\b(?<k>bearer|basic)[ \\t]+[A-Za-z0-9._~+/=-]+"; "\(.k) [가림]"; "i")
  | gsub("(?<k>[A-Za-z][A-Za-z0-9+.-]*://[^\\s:/@]+:)[^\\s/@]+@"; "\(.k)[가림]@")
  | gsub("(?<k>--(?:token|password|secret|api-key)(?:[ \\t]*\\\\\\r?\\n[ \\t]*|[\"'"'"']?[ \\t]*\\r?\\n[ \\t]*-[ \\t]+|=|[\"'"'"']?[ \\t]+))(?:\"[^\"]*\"|'"'"'[^'"'"']*'"'"'|(?!\\\\(?:\\s|$)|,)[^\\s]+)"; "\(.k)[가림]"; "i")
  | gsub("(?<k>--(?:token|password|secret|api-key)\\\\?[\"'"'"']?\\s*,\\s*\\\\?\")(?:[^\"\\\\\\n]|\\\\[^\"])*"; "\(.k)[가림]"; "i")
  | gsub("(?<k>--(?:token|password|secret|api-key)\\\\?[\"'"'"']?\\s*,\\s*\\\\?'"'"')(?:[^'"'"'\\\\\\n]|\\\\[^'"'"'])*"; "\(.k)[가림]"; "i")
  | gsub("(?<k>--(?:token|password|secret|api-key)\\\\?[\"'"'"']?\\s*,\\s*)(?!--|-(?:\\s|$))[^\\s,\\]}\"'"'"'\\\\\\[][^\\s,\\]}\"'"'"']*"; "\(.k)[가림]"; "i")
  | gsub("\\b(?<k>(?:token|secret|password|passwd|pwd|api_key|api-key|apikey|access_key|private_key|credential|auth)[A-Za-z0-9_.-]*[\"'"'"']?)(?<s>[ \\t]*[:=][ \\t]*)(?:\"[^\"]*\"|'"'"'[^'"'"']*'"'"'|[^\\s\"'"'"',;&]+)"; "\(.k)\(.s)[가림]"; "i")
  | gsub("\\b(?:gh[pousr]_[A-Za-z0-9]+|github_pat_[A-Za-z0-9_]+|sk-[A-Za-z0-9_-]+|xox[abprs]-[A-Za-z0-9-]+|AKIA[A-Z0-9]{16}|AIza[A-Za-z0-9_-]+|pk_[0-9]+_[A-Za-z0-9]+)"; "[가림]")
  | gsub("(?<![0-9])[0-9]{8,10}:[A-Za-z0-9_-]{35}(?![A-Za-z0-9_-])"; "[가림]")
  | gsub("\\beyJ[A-Za-z0-9_-]*\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+"; "[가림]");
# The same redaction on a value before it is rendered. Once a string is drawn
# as JSON its line breaks and quotes are escaped, and `\nghp_…` or
# `password=\"v\"` no longer match, so every string is redacted where it still
# holds its own bytes. Two shapes exist only in the structure: the value of an
# object key that starts like a secret key name, and the array element after a
# `--token`-style flag.
def redin:
  walk(
    if type == "string" then red
    elif type == "object" then
      with_entries(
        if (.key | test("^(?:token|secret|password|passwd|pwd|api_key|api-key|apikey|access_key|private_key|credential|auth)"; "i"))
           and ((.value | type) | . != "null" and . != "boolean")
        then .value = "[가림]" else . end)
    elif type == "array" then
      . as $a
      | [range(0; length) as $i
         | if $i > 0 and ($a[$i - 1] | type) == "string"
              and ($a[$i - 1] | test("^--(?:token|password|secret|api-key)$"; "i"))
              and (($a[$i] | type) == "string" or ($a[$i] | type) == "number")
           then "[가림]" else $a[$i] end]
    else . end);
'

# The per-tool summary and the attachment, in one jq call that writes the
# attachment file itself. A known tool shows its fields uncut, and the input
# keys it did not show follow on one `기타 입력:` line, so nothing is dropped
# silently. An unknown tool, or a known one without its key field, shows the
# whole `tool_input` as indented JSON.
# shellcheck disable=SC2016
request_prog="$redact_defs"'
def pp($i):
  if type == "object" then
    if length == 0 then "{}"
    else "{\n" + ([to_entries[] | $i + "  " + (.key | tojson) + ": " + (.value | pp($i + "  "))] | join(",\n")) + "\n" + $i + "}" end
  elif type == "array" then
    if length == 0 then "[]"
    else "[\n" + ([.[] | $i + "  " + pp($i + "  ")] | join(",\n")) + "\n" + $i + "]" end
  else tojson end;
def str: if type == "string" then . elif . == null then "" else tojson end;
def core: {Bash: ["command"], Edit: ["file_path"], MultiEdit: ["file_path", "edits"],
           Write: ["file_path"], NotebookEdit: ["notebook_path"], Read: ["file_path"],
           WebFetch: ["url"], WebSearch: ["query"], Glob: ["pattern"], Grep: ["pattern"]};
def known($t; $o):
  if $t == "Bash" then
    {used: ["command", "description"],
     lines: [($o.command | str) + (if (($o.description // "") | str) != "" then " — " + ($o.description | str) else "" end)]}
  elif $t == "Edit" then
    {used: ["file_path", "old_string", "new_string"],
     lines: ["경로: " + ($o.file_path | str), "바꿀 문자열:", ($o.old_string | str), "새 문자열:", ($o.new_string | str)]}
  elif $t == "MultiEdit" then
    {used: ["file_path", "edits"],
     lines: (["경로: " + ($o.file_path | str)]
       + [ ($o.edits | if type == "array" then to_entries[] else empty end)
           | (.key + 1 | tostring) as $n
           | .value as $e
           | if ($e | type) == "object" then
               ("편집 " + $n + " — 바꿀 문자열:"), ($e.old_string | str),
               ("편집 " + $n + " — 새 문자열:"), ($e.new_string | str),
               (($e | del(.old_string, .new_string)) as $r
                | if ($r | length) > 0 then "편집 " + $n + " — 기타 입력: " + ($r | tojson) else empty end)
             else "편집 " + $n + ": " + ($e | tojson) end ])}
  elif $t == "Write" then
    {used: ["file_path", "content"], lines: ["경로: " + ($o.file_path | str), "내용:", ($o.content | str)]}
  elif $t == "NotebookEdit" then
    {used: ["notebook_path", "new_source"], lines: ["노트북 경로: " + ($o.notebook_path | str), "새 소스:", ($o.new_source | str)]}
  elif $t == "Read" then
    {used: ["file_path"], lines: ["경로: " + ($o.file_path | str)]}
  elif $t == "WebFetch" then
    {used: ["url"], lines: ["URL: " + ($o.url | str)]}
  elif $t == "WebSearch" then
    {used: ["query"], lines: ["질의: " + ($o.query | str)]}
  else
    {used: ["pattern", "path"],
     lines: (["패턴: " + ($o.pattern | str)] + (if ($o | has("path")) then ["경로: " + ($o.path | str)] else [] end))}
  end;

((.tool_name // "") | str) as $t
| (.tool_input | redin) as $in
| (if ($in | type) == "object" and (core | has($t)) and all((core | .[$t])[]; . as $k | $in | has($k)) then
     known($t; $in) as $r
     | ($in | delpaths([$r.used[] | [.]])) as $rest
     | ($r.lines + (if ($rest | length) > 0 then ["기타 입력: " + ($rest | tojson)] else [] end)) | join("\n")
   else ($in | pp("")) end) as $summary0
| ($summary0 | red) as $summary
| {kind: "permission", actionable: $act,
   reply: {surface: "permission", session_id: $sid, tool_name: $t, input_summary: $summary},
   body: ($t + "\n" + $summary)}
'

# shellcheck disable=SC2016
notification_prog="$redact_defs"'
{kind: "permission", actionable: false, reply: null,
 body: ("도구를 알 수 없는 권한 확인이 열렸습니다" + "\n" + ((.message // "") | redin | if type == "string" then . else tojson end | red))}
'

# answerable — whether the request's event may be answered remotely: the
# remote decision switch is on, the session is interactive, no pipeline marker
# is set and no subagent of the session is running. Anything else leaves the
# reply target for display only.
answerable() {
  [ "${CC_CMDS_REMOTE_PERMISSION_DECISION:-}" = "1" ] || return 1
  [ "${CLAUDE_CODE_ENTRYPOINT:-}" = "cli" ] || return 1
  [ -z "${CC_PIPELINE_SEGMENT:-}" ] || return 1
  [ -z "${CC_PIPELINE_STAGE_ID:-}" ] || return 1
  [ -z "${CC_PIPELINE_SHIFT_ID:-}" ] || return 1
  [ -z "${CC_PIPELINE_RUN_ID:-}" ] || return 1
  [ -z "${CC_PIPELINE_REENTRY:-}" ] || return 1
  if any_exists "$dir"/agent.*; then return 1; fi
  return 0
}

# write_event <slot> <jq program> [<act>] — build the attachment with jq
# straight into a `cc-attention-detail.*` file and hand it to the tap. `<act>`
# is the JSON boolean the request program reads as `$act`. Returns 1 when no
# attachment could be built.
write_event() {
  local slot="$1" prog="$2" act="${3:-false}" tmp title
  tmp=$(mktemp "${TMPDIR:-/tmp}/cc-attention-detail.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s' "$input" | jq -c --arg sid "$sid" --argjson act "$act" "$prog" > "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  if [ ! -s "$tmp" ]; then
    rm -f "$tmp" 2>/dev/null
    return 1
  fi
  title=$(title_for)
  # shellcheck source=/dev/null
  . "$tap" >/dev/null 2>&1 || { rm -f "$tmp" 2>/dev/null; return 1; }
  CC_NOTIFY_SESSION_ID="$sid" cc_attention_emit permission "$slot" "$title" "" "$tmp"
  rm -f "$tmp" 2>/dev/null
  return 0
}

mark_exact() {
  # shellcheck source=/dev/null
  . "$tap" >/dev/null 2>&1 || return 0
  cc_attention_handled "$1" permission-settled
  return 0
}

# comment_read_dialog — whether the dialog asks to read every canvas comment:
# the tool is `read_all_comments` (an MCP server's prefix allowed), or it is
# `ArtifactComments` and a top-level string of its input is `read_all_comments`.
# A nested value is not looked at, and an unreadable input is not such a dialog.
comment_read_dialog() {
  case "${tool:-}" in
    read_all_comments|*__read_all_comments) return 0 ;;
    ArtifactComments)
      printf '%s' "$input" | jq -e \
        '(.tool_input | type) == "object" and any(.tool_input[]; . == "read_all_comments")' >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

clear_comment_banner() {
  if any_exists "$dir"/banner.*; then return 0; fi
  CC_NOTIFY_SESSION_ID="$sid" cc_notify_clear session-comment-read >/dev/null 2>&1
  return 0
}

# raise_comment_banner <fp> — the mark, the banner, then a second look at the
# dialog. The notifier is a child of this shell, so `wait` ends only after the
# banner is up; without it the removal below could run before the raising.
raise_comment_banner() {
  local title
  : > "$dir/banner.$1" 2>/dev/null || return 0
  title=$(cc_notify_session_title_read "$sid" 2>/dev/null) || title=""
  CC_NOTIFY_SESSION_ID="$sid" CC_NOTIFY_SESSION_TITLE="$title" \
    cc_notify_fire session-comment-read "캔버스 코멘트를 모두 읽으려고 허락을 기다립니다" >/dev/null 2>&1
  wait
  if [ ! -e "$dir/open.$1" ]; then
    rm -f "$dir/banner.$1" 2>/dev/null
    clear_comment_banner
  fi
  return 0
}

# The detached half of `request`: the event, then pending → open, then the
# banner of a comment read. A failed move means a settle signal took the pending
# file meanwhile, so the exact marker is written here, after the event, and no
# banner is raised for a dialog that is already closed.
emit_request() {
  local fp="$1" act="$2" slot="$slot_prefix$1"
  write_event "$slot" "$request_prog" "$act" || { rm -f "$dir/pending.$fp" 2>/dev/null; return 0; }
  if ! mv "$dir/pending.$fp" "$dir/open.$fp" 2>/dev/null; then
    mark_exact "$slot"
  elif comment_read_dialog; then
    raise_comment_banner "$fp"
  fi
  return 0
}

case "$role" in
  request)
    mkdir -p "$dir" 2>/dev/null || exit 0
    # The time is recorded for a subagent's request too: the fallback signal
    # carries no `agent_id`, so it must be held back after either kind.
    now=$(now_ms)
    if printf '%s\n' "$now" > "$dir/.seen.$$" 2>/dev/null; then
      mv -f "$dir/.seen.$$" "$dir/seen" 2>/dev/null || rm -f "$dir/.seen.$$" 2>/dev/null
    else
      rm -f "$dir/.seen.$$" 2>/dev/null
    fi
    find "$base" -mindepth 2 -maxdepth 2 -type f -mmin +1440 -exec rm -f {} + >/dev/null 2>&1
    [ -z "$agent_id" ] || exit 0
    # The permission dialog of AskUserQuestion is the question screen itself,
    # and the question seat already left its event when that screen opened.
    # This seat keeps only the `seen` time written above, which holds back the
    # fallback signal that follows the dialog, and leaves nothing else.
    tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)
    case "$tool" in
      AskUserQuestion) exit 0 ;;
    esac
    fp=$(fingerprint) || exit 0
    nk=$(normkey) || exit 0
    if answerable; then act=true; else act=false; fi
    printf '%s %s\n' "$fp" "$nk" > "$dir/pending.$fp" 2>/dev/null || exit 0
    if [ "${CC_CMDS_NOTIFY_PERMISSION_SYNC:-}" = "1" ]; then
      emit_request "$fp" "$act" </dev/null >/dev/null 2>&1
    else
      { emit_request "$fp" "$act"; } </dev/null >/dev/null 2>&1 &
    fi
    ;;
  settle)
    [ -z "$agent_id" ] || exit 0
    [ -d "$dir" ] || exit 0
    fp=$(fingerprint) || exit 0
    if rm "$dir/open.$fp" 2>/dev/null; then
      mark_exact "$slot_prefix$fp"
    elif rm "$dir/pending.$fp" 2>/dev/null; then
      :
    elif rm "$dir/open.$fp" 2>/dev/null; then
      mark_exact "$slot_prefix$fp"
    fi
    if rm "$dir/banner.$fp" 2>/dev/null; then clear_comment_banner; fi
    ;;
  stop|prompt)
    [ -z "$agent_id" ] || exit 0
    [ -d "$dir" ] || exit 0
    found=0
    for f in "$dir"/open.* "$dir"/pending.*; do
      if [ -e "$f" ]; then
        rm -f "$f" 2>/dev/null
        found=1
      fi
    done
    if [ "$found" = 1 ]; then
      if [ "$role" = stop ]; then cause=permission-settled; else cause=return; fi
      # shellcheck source=/dev/null
      if . "$tap" >/dev/null 2>&1; then
        cc_attention_handled "$slot_prefix" "$cause" prefix
      fi
    fi
    found=0
    for f in "$dir"/banner.*; do
      if [ -e "$f" ] && rm "$f" 2>/dev/null; then found=1; fi
    done
    if [ "$found" = 1 ]; then clear_comment_banner; fi
    ;;
  notification)
    nt=$(printf '%s' "$input" | jq -r '.notification_type // empty' 2>/dev/null)
    [ "$nt" = permission_prompt ] || exit 0
    if [ -f "$dir/seen" ]; then
      seen=""
      IFS= read -r seen < "$dir/seen" 2>/dev/null || true
      case "$seen" in
        ''|*[!0123456789]*) ;;
        *)
          now=$(now_ms)
          if [ $((now - seen)) -lt 10000 ]; then exit 0; fi
          ;;
      esac
    fi
    if any_exists "$dir"/agent.*; then exit 0; fi
    mkdir -p "$dir" 2>/dev/null || exit 0
    write_event "${slot_prefix}notification" "$notification_prog" || exit 0
    : > "$dir/open.notification" 2>/dev/null
    ;;
  agent-start|agent-stop)
    [[ $agent_id =~ ^[A-Za-z0-9_.-]+$ ]] || exit 0
    case "$agent_id" in
      .|..) exit 0 ;;
    esac
    if [ "$role" = agent-start ]; then
      mkdir -p "$dir" 2>/dev/null || exit 0
      : > "$dir/agent.$agent_id" 2>/dev/null
    else
      rm -f "$dir/agent.$agent_id" 2>/dev/null
    fi
    ;;
esac
exit 0
