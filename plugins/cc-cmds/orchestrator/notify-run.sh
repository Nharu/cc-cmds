#!/usr/bin/env bash
#
# notify-run.sh — the one place the title, group and sound are chosen for the
# banners of an unattended run and of an ordinary session's hook seats. Every
# process raising one of those sources this file: the run's liveness watcher and
# adjudication gate, the session hooks, and the banner click handler
# (`notify-focus.sh`), which raises the `focus-guide` banner from a click.
# (`active-notify` has its own dispatcher and raises no banner through here; it
# sources this file in a subshell only to call `cc_caller_is_router` for its
# remote-seat check.)
#
# WHY A SHARED FILE AND NOT A CONVENTION. Two processes raise banners for this
# pipeline, and they have to agree on the group string, because a group is a
# SLOT: the notifier replaces whatever occupies it. The last time two callers
# spelled a group differently, two concurrent runs erased each other's notices
# and the erased one's condition reached nobody at all. One file makes "they
# cannot disagree" structural instead of a habit two maintainers keep.
#
# ONE TOKEN CHOOSES TITLE AND GROUP; THE SOUND IS A CONSTANT. A caller passes a
# class token and a body; this file decides the title and the group, and every
# banner carries a sound. Handing title and group separately opens exactly one
# typo per call site — a "직접 손대세요" notice landing in the replace slot arrives
# with well-formed arguments and silently erases another summons, which is the
# same class of defect this seat exists to remove.
#
# THE SOUND STOPPED BEING AN AXIS once re-firing was counted across every status
# firing point: none of them repeats, because each is held by a once-marker or by
# a ledger row and speaks a single time. "Re-firing into a replace slot is free,
# so a sound there would repeat the same fact all night" was a precaution rather
# than an observation, and the count refuted it.
#
# FIVE RESPONSIBILITIES, each a measured failure if dropped:
#   1  never change the caller's exit status. The gate runs under an exit-on-
#      error shell option and a banner sits on the critical path of an act, so
#      every path here returns 0 AND every call site swallows. Either one alone
#      is not enough.
#   2  never write a byte to stdout. The gate's snapshot emits one JSON object
#      and that object is the router's entire declared input, so a single stray
#      line breaks it. Diagnostics go to stderr without exception.
#   3  never block. The notifier is launched detached and its status is not
#      asked — it was never an observable value, since a zero return says
#      nothing about whether anything appeared on a screen.
#   4  stay testable. The Homebrew PATH prepend is skippable and the host check
#      is seamed. Without both, a stub placed first on PATH is shadowed by the
#      real binary and no assertion about these arguments can stand.
#   5  record first, raise second. This seat has no delivery confirmation, so a
#      banner written before the report can end up the only trace of an event
#      nobody ever saw.
#
# Compatibility: bash 3.2 (macOS stock) — no associative arrays, no `mapfile`,
# no case-modification expansions.

# The kill switch, named once so the lint that compares this name against the
# kickoff's own prose has a single place to read it.
#
# NEITHER EXISTING FAMILY WOULD HAVE TOLD THE TRUTH. `CC_PIPELINE_*` is what the
# gate exports INTO a stage, so a name there would claim a scope this variable
# does not have; `CC_CMDS_NOTIFY_*` is the notification helper's family of test
# seams, and this is not one of those. A public variable a user is told to type
# has to say what it governs. (One name in that family is not a seam:
# `CC_CMDS_NOTIFY_FOCUS_PRIME`, which this file passes to the click handler as
# part of their contract — see `cc_notify_seat_state`.)
CC_NOTIFY_ENV_NAME=CC_CMDS_AUTOPILOT_NOTIFY

# The session seats' switch, named here for the same reason and read by
# `cc_notify_session_enabled` below.
#
# WHY A SECOND SWITCH AND NOT A SECOND MEANING FOR THE FIRST. Wanting the
# session banners while wanting an unattended run's banners silenced — or the
# reverse — is a real state, and one variable cannot express it.
#
# IT IS A SECOND SWITCH, NOT A SECOND GRAMMAR. The value vocabulary is the
# autopilot one exactly, because otherwise the way a user learned to switch one
# of these off would quietly not work on the other.
CC_NOTIFY_SESSION_ENV_NAME=CC_CMDS_SESSION_NOTIFY

# The return hook's switch, read by `cc_notify_dismiss_enabled` below. A third
# switch rather than the seats' one: someone who silenced the session banners
# would otherwise lose the dismissal of the active-notify banners as well, and
# the dismissal alone could not be switched off. Same value grammar again.
CC_NOTIFY_DISMISS_ENV_NAME=CC_CMDS_SESSION_DISMISS

# The stacking cap. Above it, individual notices collapse into one slot carrying
# a count — see `cc_notify_stack_admit`.
CC_NOTIFY_STACK_CAP=8

# The click handler, a sibling of this file. It is run as its own process and
# never sourced, so the set of files the watcher sources does not grow. The
# other direction exists: the handler sources this file to raise its guide.
case "${BASH_SOURCE[0]:-}" in
  */*) CC_NOTIFY_FOCUS="${BASH_SOURCE[0]%/*}/notify-focus.sh" ;;
  *)   CC_NOTIFY_FOCUS=notify-focus.sh ;;
esac

# The attention tap, a sibling of this file, which lets the banner function and
# the clearing function below leave the remote copy of what they raise and
# clear. Only its path is kept here, resolved the way the click handler's is
# just above: the file is never read at the top level. `cc_notify_attention_tap`
# reads it inside a child shell for each tap call, so none of its top-level
# names lands in the gate's, the watcher's or a hook's shell, and a copy of
# this file without it raises and clears banners exactly as before.
case "${BASH_SOURCE[0]:-}" in
  */*) cc_notify_attention_lib="${BASH_SOURCE[0]%/*}/attention.sh" ;;
  *)   cc_notify_attention_lib=attention.sh ;;
esac

# The session join library, a sibling of this file, kept by path for the same
# reason: `cc_notify_session_adopt` reads it inside a child shell for each call,
# so its names never land in the shells that source this file.
case "${BASH_SOURCE[0]:-}" in
  */*) cc_notify_session_adopt_lib="${BASH_SOURCE[0]%/*}/session-adopt.sh" ;;
  *)   cc_notify_session_adopt_lib=session-adopt.sh ;;
esac

cc_notify_host_os() {
  # Seamed so the non-Darwin leg can still drive the Darwin branch. Without the
  # seam every banner assertion is unreachable there, and an unreachable path
  # that is skipped rather than run is how a platform-specific hole stays
  # invisible for as long as nobody is looking at the other platform.
  if [ -n "${CC_CMDS_NOTIFY_HOST_OS:-}" ]; then
    printf '%s' "$CC_CMDS_NOTIFY_HOST_OS"
    return 0
  fi
  uname -s 2>/dev/null || printf 'unknown'
}

cc_notify_warn_unrecognized() {
  # cc_notify_warn_unrecognized <value>
  #
  # ONCE PER RUN, ON STDERR. The gate is a new process for every act, so a
  # per-call warning becomes hundreds of lines overnight, interleaved with the
  # refusal text the router actually has to read. The once-guard is a file
  # because the two processes that could warn share no environment — an exported
  # variable does not survive from one gate invocation to the next.
  local m
  if [ -n "${RUN_DIR:-}" ] && [ -d "${RUN_DIR:-}" ]; then
    m="$RUN_DIR/notify.warned-killswitch"
    if [ -f "$m" ]; then
      return 0
    fi
    : > "$m" 2>/dev/null || true
  fi
  printf 'notify: %s 의 값 「%s」 을 알아보지 못했습니다 — 켜짐으로 읽습니다 (끄는 값: 0 off false no)\n' \
    "$CC_NOTIFY_ENV_NAME" "$1" >&2
  return 0
}

cc_notify_enabled() {
  # Default ON, and the off set is deliberately wide: someone who typed `false`
  # meant to turn it off, and there is no read that becomes dangerous by
  # honouring that. The original objection to a wide set — that two processes
  # would grow two grammars — died when this file became the only parser.
  #
  # A BRACKET ENUMERATION rather than a case-folding expansion or a `tr`
  # subshell. The folding forms need a newer interpreter than this repo's floor,
  # and a subshell here would run on every act of every run.
  #
  # An unrecognized value still reads as ON — but not silently, because a value
  # that was an honest attempt to switch this off would otherwise leave the user
  # believing the banners were stopped while they kept arriving.
  local v="${CC_CMDS_AUTOPILOT_NOTIFY:-}"
  case "$v" in
    '') return 0 ;;
    0|[Oo][Ff][Ff]|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]) return 1 ;;
    1|[Oo][Nn]|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]) return 0 ;;
  esac
  cc_notify_warn_unrecognized "$v"
  return 0
}

cc_notify_session_enabled() {
  # The session seats' half of the switch. Same value grammar as the function
  # above, deliberately — see `CC_NOTIFY_SESSION_ENV_NAME`.
  #
  # IT DOES NOT WARN ON AN UNRECOGNIZED VALUE, and that is a decision rather than
  # an omission. The warning goes to stderr, the session hooks may not put a byte
  # there, and the once-guard the autopilot warning uses is a marker file under
  # `RUN_DIR` — which a session has none of, so the guard would degenerate and
  # the warning would repeat on every firing.
  #
  # THE COST IS REAL AND REACHES THE USER: a typo here leaves the banners on
  # while the person believes they switched them off, and nothing says so. The
  # opposite polarity — reading an unrecognized value as OFF — was rejected
  # because then a typo silently removes the banners instead, which is the worse
  # of the two silences and also splits the grammar the line above keeps whole.
  local v="${CC_CMDS_SESSION_NOTIFY:-}"
  case "$v" in
    '') return 0 ;;
    0|[Oo][Ff][Ff]|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]) return 1 ;;
    1|[Oo][Nn]|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]) return 0 ;;
  esac
  return 0
}

cc_notify_dismiss_enabled() {
  # The return hook's switch — see `CC_NOTIFY_DISMISS_ENV_NAME`. Same grammar as
  # `cc_notify_session_enabled`, and silent on an unrecognized value for the same
  # reason: the hook may not write a byte to stderr, and there is no `RUN_DIR`
  # for a once-guard. Off stops both the recording and the dismissal.
  local v="${CC_CMDS_SESSION_DISMISS:-}"
  case "$v" in
    '') return 0 ;;
    0|[Oo][Ff][Ff]|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]) return 1 ;;
    1|[Oo][Nn]|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]) return 0 ;;
  esac
  return 0
}

cc_notify_scope_enabled() {
  # cc_notify_scope_enabled <token> — send a token to its own scope's switch.
  #
  # THE DISPATCH IS A NEW FUNCTION AND NOT AN ARGUMENT ON `cc_notify_enabled`.
  # Three call sites reach that one with no argument, so an added parameter would
  # leave whichever site was missed running on the default — the autopilot switch
  # — while every test stayed green. A separate verb cannot be half-adopted: a
  # site either calls it or does not.
  #
  # WITHOUT THIS THE AUTOPILOT SWITCH IS THE MASTER OF THE SESSION BANNERS.
  # Measured: with the session tokens added but the firing gate still calling
  # `cc_notify_enabled`, `CC_CMDS_AUTOPILOT_NOTIFY=0` and `=off` each stopped a
  # session firing. That makes the one combination the second switch exists for
  # — silence the unattended run, keep the session banners — inexpressible.
  #
  # IT ALSO KEEPS THE SESSION PATH AWAY FROM `cc_notify_warn_unrecognized`. That
  # warning's once-guard marker lives under `RUN_DIR`, which a session has none
  # of, so a typo in the AUTOPILOT switch would otherwise put bytes on the
  # session hook's stderr on every single firing — and the seat contract forbids
  # the hooks any stderr at all.
  #
  # `focus-guide` READS NEITHER SWITCH. Only the click handler raises it, from a
  # click on a banner that was raised because its own switch was on, and the
  # click process inherits no switch value worth trusting.
  #
  # `approval-ask` IS A SESSION BANNER. It is the session ask seat's first ask of
  # a gate approval, raised from the session that asks, so it reads the session
  # switch like `session-ask`. The seat checks the autopilot switch itself before
  # choosing it: with the autopilot banners off there was no first banner to
  # rewrite, and the seat raises `session-ask` instead.
  case "$1" in
    session-ask|session-turn|session-comment-read|approval-ask) cc_notify_session_enabled ;;
    focus-guide)              return 0 ;;
    *)                        cc_notify_enabled ;;
  esac
}

cc_caller_is_router() {
  # ALL FOUR variables must be empty. The gate is called by the router, by a
  # launched STAGE and by a routing SHARD, and only the router may decide that a
  # banner reaches the user.
  #
  # THIS FUNCTION HAS AN OWNER FOR A REASON. Two existing checks in the gate each
  # read ONE of these variables, which is exactly the shape this replaces: a
  # copy that reads a single variable passes every test written against the
  # other one, and a stage call then raises a banner while the rest of the suite
  # stays green.
  #
  # THE SHARD'S MARKER IS OWNED HERE TOO, and it arrived late in a way that
  # proves the paragraph above rather than repeating it. It was added to the
  # gate's own wrapper instead of to this predicate, and a wrapper covers only
  # the direction that goes through it: firing does, while clearing calls this
  # predicate directly. So a shard was refused a banner and was still allowed to
  # take one down — the seat question answered two different ways in two files.
  # A marker added to one file and not the other splits them again, which is why
  # all of them live here and the gate holds none.
  #
  # The asymmetry sets the direction. Judging a stage to be the router breaks
  # the operating rule outright; judging the router to be a stage costs one
  # watcher period of delay.
  if [ -n "${CC_PIPELINE_SEGMENT:-}" ]; then return 1; fi
  if [ -n "${CC_PIPELINE_STAGE_ID:-}" ]; then return 1; fi
  if [ -n "${CC_PIPELINE_SHIFT_ID:-}" ]; then return 1; fi
  # THE FOURTH MARKER, and it lives here for the reason the paragraph above
  # gives. A boot-time re-entry calls the gate the way the seat does — no
  # segment, stage or shift marker — from a launchd job with no person and no
  # terminal behind it, so without this line every banner and every clearing
  # site would take it for the seat. It exports `CC_PIPELINE_REENTRY` for the
  # whole call, and the gate blanks it in the successor shift's environment.
  # Read with `-n`, so an empty value is the same as none.
  if [ -n "${CC_PIPELINE_REENTRY:-}" ]; then return 1; fi
  return 0
}

cc_caller_may_banner() {
  # May this caller put a banner of the run up, or take one down. The router
  # may, and so may the fleet's launch executor for a run a person asked for:
  # that run waited in the queue and started with nobody at a terminal, so its
  # banners are the only thing that reaches the person. The executor marks its
  # gate calls `CC_PIPELINE_REENTRY=<run id>@admitted`, and the run's `launch`
  # record says whose run it is; an unattended run and a run with no record stay
  # silent.
  #
  # ONLY THE SITES THAT RAISE OR CLEAR A BANNER ASK THIS. Everything else that
  # asks for the seat — the run's waiting list, the records only a seat writes —
  # asks `cc_caller_is_router`, which this marker does not pass.
  cc_caller_is_router && return 0
  if [ -n "${CC_PIPELINE_SEGMENT:-}${CC_PIPELINE_STAGE_ID:-}${CC_PIPELINE_SHIFT_ID:-}" ]; then return 1; fi
  if [ -z "${RUN_DIR:-}" ] || [ "${CC_PIPELINE_REENTRY:-}" != "${RUN_DIR##*/}@admitted" ]; then return 1; fi
  case "$(sed -n 's/^class=//p' "$RUN_DIR/launch" 2>/dev/null | sed -n '1p')" in
    사람|급함) return 0 ;;
  esac
  return 1
}

cc_caller_is_stage() {
  # A STAGE, and only a stage. `cc_caller_is_router` answers the banner question
  # — may a banner reach the user — and refuses a routing shard along with a
  # stage. The judgment predicate in the gate asks a different question: is
  # this call the ROUTER judging? A shard IS the router, so its marker is
  # deliberately not read here; either of the two markers the stage launcher
  # exports names a stage.
  #
  # OWNED HERE for the reason the predicate above gives: a copy that reads one
  # variable passes every test written against the other one. The gate's own
  # comment says the marker reads belong to this file, not to it.
  if [ -n "${CC_PIPELINE_SEGMENT:-}" ]; then return 0; fi
  if [ -n "${CC_PIPELINE_STAGE_ID:-}" ]; then return 0; fi
  return 1
}

cc_notify_session_title_read() {
  # cc_notify_session_title_read <session-id> — print the session's title cut to
  # 24 display columns, or nothing.
  #
  # THE VALUE COMES FROM ONE FILE AND NOWHERE ELSE. The session title hook keeps
  # `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session-title-now/<sid>`: line
  # 1 is `cc-session-title-now v1`, line 2 the title. Neither seat's payload
  # carries `session_title`, so this file is the only source; there is no
  # transcript fallback, and this function neither writes nor removes the file.
  # It does not read `CC_CMDS_SESSION_TITLE` either: that switch stops the hook
  # from writing, and a file written before the switch was set is still a value.
  #
  # THIS IS THE FIRST jq CALL IN THIS FILE, and a missing jq means an empty value
  # rather than an error: the seats already return early without jq, but the
  # function does not lean on that. So does every other failure — an id outside
  # `^[A-Za-z0-9-]+$` (the shape the hook writes under), no `HOME` and no
  # `XDG_STATE_HOME` (the question form hands the seat `CLAUDE_PLUGIN_ROOT`
  # only, and the seats run under `set -u`), a missing or unreadable file, a
  # first line that is not the schema line byte for byte, an empty second line.
  # Every error goes to /dev/null and the status is always 0, so this is not a
  # predicate that answers with its status; the empty value is the answer, and
  # the title table then keeps today's wording.
  #
  # The second line may end without a newline and is still a value; lines after
  # it are ignored, and no line is trimmed.
  local sid="${1:-}" root f schema='' title=''
  [[ $sid =~ ^[A-Za-z0-9-]+$ ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  root="${XDG_STATE_HOME:-${HOME:-}/.local/state}"
  case "$root" in ''|/.local/state) return 0 ;; esac
  f="$root/cc-cmds/session-title-now/$sid"
  [ -f "$f" ] || return 0
  { IFS= read -r schema || true; IFS= read -r title || true; } 2>/dev/null <"$f" || return 0
  [ "$schema" = 'cc-session-title-now v1' ] || return 0
  [ -n "$title" ] || return 0
  cc_notify_cut24 "$title"
  return 0
}

cc_notify_cut24() {
  # cc_notify_cut24 <text> — the text cut to 24 display columns, with a
  # trailing run of white space and `·` removed; nothing when jq is missing.
  #
  # ONE CUT FOR EVERY NAME A TITLE CARRIES. The session title and the run name
  # sit in the same middle slot of a title, so they are cut by the same rule —
  # one copy here rather than one per reader.
  #
  # `cw` and `cut` stay one line each starting at column 0, byte for byte the
  # session title hook's own copies — a test compares the two files' lines, and
  # it expects exactly one of each in this file.
  local prog
  command -v jq >/dev/null 2>&1 || return 0
  prog='
def cw: if (. >= 4352 and . <= 4447) or (. >= 11904 and . <= 42191 and . != 12351) or (. >= 44032 and . <= 55203) or (. >= 63744 and . <= 64255) or (. >= 65040 and . <= 65049) or (. >= 65072 and . <= 65135) or (. >= 65280 and . <= 65376) or (. >= 65504 and . <= 65510) or (. >= 127744 and . <= 129791) or (. >= 131072 and . <= 262141) then 2 else 1 end;
def cut($n): reduce explode[] as $c ({o: [], w: 0, stop: false}; if .stop then . elif .w + ($c|cw) <= $n then .o += [$c] | .w += ($c|cw) else .stop = true end) | .o | implode | sub("[\\s·]+$"; "");
$t | cut(24)'
  jq -nr --arg t "${1:-}" "$prog" 2>/dev/null || true
  return 0
}

cc_notify_run_label_read() {
  # cc_notify_run_label_read <run-dir> — print the run's name cut to 24 display
  # columns, or nothing.
  #
  # The name is the manifest's anchor key, which the gate writes as the one
  # line of `<run-dir>/notify.label` on every entry, so a reader here never
  # opens the manifest. It is cut like the session title, because it sits in
  # the same slot of a title. Every failure — no directory, no file, an empty
  # first line, no jq — is an empty value, and the title table then keeps
  # today's wording. Status always 0, nothing on stderr.
  local d="${1:-}" label=''
  [ -n "$d" ] || return 0
  [ -f "$d/notify.label" ] || return 0
  { IFS= read -r label || true; } 2>/dev/null <"$d/notify.label" || return 0
  [ -n "$label" ] || return 0
  cc_notify_cut24 "$label"
  return 0
}

cc_notify_wait_link() {
  # cc_notify_wait_link <hook-input-json> — print
  # `<run id>\t<run dir>\t<key> [<key>…]` for the one run whose waiting items a
  # session question or form stands in for, or nothing.
  #
  # THE SEAT ASKS A RUN'S WAITING ITEMS IN ITS OWN DIALOG, and both session hooks
  # read this one answer: the question hook to raise the ask into the run's
  # slot, the return hook to take the asked items off the run's waiting list
  # when the answer comes back. One copy here keeps the two from linking a
  # question to different runs.
  #
  # THE CALL is `AskUserQuestion`, or the question form
  # (`mcp__cc-cmds__question_form`, whose mod calls the question hook with that
  # tool name when it opens a new form and the return hook with it when the
  # form's answer is delivered), with any number of questions. Each question is
  # linked on its own, against every run in this session's index that has not
  # ended (no `done`): an ended run waits on nobody, and the index keeps a run
  # until it is reaped, so its old records would otherwise match the questions
  # of the run asking now.
  #   - AN APPROVAL. Its text begins with the gate's canonical prefix
  #     `승인 <id> — `, else its `header` has the id's shape (`<name>-<8 hex>`)
  #     in at most 12 code points, the width the dialog keeps. The run links it
  #     when its `watch.announced-approvals` or its waiting list
  #     (`notify.run-wait`) holds the id as a key. The key is the id.
  #   - A SHIFT HALT RECORD. Its `header` equals the first 12 code points of the
  #     name of one record `halt/shift/<name>.md` of that run, and no other
  #     record of the run matches: the seat builds a shift halt question's header
  #     that way. An answer attachment `<name>.answer.md` is not a record. The
  #     records the watcher listed as waiting — named in
  #     `watch.announced-shift-halts` or keyed on the waiting list — are matched
  #     first, across the runs: a record names repeat from run to run (`A#1`)
  #     and an answered attempt stays on disk beside the one waiting now, so a
  #     header that matches a listed record links to it alone. Only when no
  #     run's listed record matches are all records matched, because the seat
  #     can ask before the watcher lists the record. The key is
  #     `shift-halt-<name>`. An id-shaped header no run holds as an approval is
  #     tried this way.
  # A question nothing links is skipped. When the linked items all belong to one
  # run, that run is printed with every key it linked; when none links, or the
  # links span two or more runs, nothing is printed, and the hooks keep the
  # session's own banner.
  #
  # The session index is `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session/
  # <session id>`, one run id per line, written by the gate. Every failure —
  # no jq, a payload that does not parse, no index, a run id of another shape —
  # is an empty value. Status always 0, nothing on stderr.
  #
  # A DERIVED SESSION IS JOINED FIRST. Right before the index is read, the same
  # input's `.transcript_path` goes to `cc_session_adopt`, so a session forked
  # or copied from a run's seat finds its parent's runs in its own index on its
  # first question.
  local input="${1:-}" got rest sid tp qs root rid d f names listed held one runs='' seen=' '
  command -v jq >/dev/null 2>&1 || return 0
  got=$(printf '%s' "$input" | jq -r '
    def pre: (.question // "" | tostring)
      | (capture("^승인 (?<i>[A-Za-z0-9_-]{1,55}-[0-9a-f]{8}) — ") | .i) // "";
    def idhdr: (.header // "" | tostring) as $h
      | if ($h | test("^[A-Za-z0-9_-]+-[0-9a-f]{8}$")) and ($h | length) <= 12
        then $h else "" end;
    if (.tool_name == "AskUserQuestion" or .tool_name == "mcp__cc-cmds__question_form")
      and ((.tool_input.questions // []) | length) >= 1
    then (.session_id // "" | tostring),
      (.transcript_path // "" | tostring | gsub("[\t\n\r]"; " ")),
      (.tool_input.questions[]
        | (pre) as $p
        | (if $p != "" then $p else idhdr end) as $i
        | (.header // "" | tostring | gsub("[\t\n\r]"; " ")) as $h
        | if $i != "" or $h != "" then "q\t\($i)\t\($h)" else empty end)
    else empty end' 2>/dev/null) || return 0
  [ -n "$got" ] || return 0
  sid=${got%%$'\n'*}
  rest=${got#*$'\n'}
  [ "$rest" != "$got" ] || return 0
  tp=${rest%%$'\n'*}
  qs=${rest#*$'\n'}
  [ "$qs" != "$rest" ] || return 0
  [[ $sid =~ ^[A-Za-z0-9-]+$ ]] || return 0
  root="${XDG_STATE_HOME:-${HOME:-}/.local/state}"
  case "$root" in ''|/.local/state) return 0 ;; esac
  [ -z "$tp" ] || cc_notify_session_adopt "$sid" "$tp"
  [ -f "$root/cc-cmds/session/$sid" ] || return 0
  while IFS= read -r rid || [ -n "$rid" ]; do
    [[ $rid =~ ^[A-Za-z0-9_-]+$ ]] || continue
    case "$seen" in *" $rid "*) continue ;; esac
    seen="$seen$rid "
    d="$root/cc-cmds/run/$rid"
    [ -d "$d" ] || continue
    [ ! -e "$d/done" ] || continue
    names=''
    for f in "$d"/halt/shift/*.md; do
      [ -f "$f" ] || continue
      case "$f" in *.answer.md) continue ;; esac
      f=${f##*/}
      names="$names${f%.md}"$'\n'
    done
    listed=$({ cat "$d/watch.announced-shift-halts"
               awk -F '\t' 'index($1, "shift-halt-") == 1 { print substr($1, 12) }' "$d/notify.run-wait"; } 2>/dev/null)
    held=$({ cat "$d/watch.announced-approvals"; awk -F '\t' '{ print $1 }' "$d/notify.run-wait"; } 2>/dev/null)
    one=$(jq -cn --arg rid "$rid" --arg d "$d" --arg ns "$names" --arg ls "$listed" --arg held "$held" '
      def lines: split("\n") | map(select(length > 0));
      ($ns | lines) as $n
      | {rid: $rid, d: $d, n: $n, a: ($held | lines),
         l: [($ls | lines)[] | . as $x | select(any($n[]; . == $x))] | unique}' 2>/dev/null) || continue
    runs="$runs$one"$'\n'
  done <"$root/cc-cmds/session/$sid" 2>/dev/null
  [ -n "$runs" ] || return 0
  printf '%s' "$runs" | jq -rs --arg qs "$qs" '. as $R
    | [ $qs | split("\n")[] | select(length > 0) | split("\t") | {i: (.[1] // ""), h: (.[2] // "")} as $q
        | if $q.i != "" and any($R[]; any(.a[]; . == $q.i)) then
            $R[] | select(any(.a[]; . == $q.i)) | {rid, d, k: $q.i}
          elif $q.h == "" then empty
          else
            [ $R[] | {rid, d, m: [.l[] | select(.[0:12] == $q.h)]} | select((.m | length) > 0) ] as $L
            | (if ($L | length) > 0 then $L[]
               else $R[] | {rid, d, m: [.n[] | select(.[0:12] == $q.h)]} end)
            | select((.m | length) == 1) | {rid, d, k: ("shift-halt-" + .m[0])}
          end ]
    | group_by(.rid)
    | if length == 1 then .[0] | "\(.[0].rid)\t\(.[0].d)\t\([.[].k] | unique | join(" "))" else empty end' \
    2>/dev/null || true
  return 0
}

# THE RUN'S WAITING LIST AND ITS ONE SLOT.
#
# Every item a run waits on a person for — an open approval, keyed by its id, and
# a shift halt record, keyed `shift-halt-<record name>` — is one line of
# `${RUN_DIR}/notify.run-wait`: three tab-separated fields `<key>`, `<state>`,
# `<question>`. The state is `대기` (not asked yet) or `물음` (the seat asked it in
# a dialog); an answered item's line is removed. The lines keep the order the
# items arrived in, and the last `대기` line's question is the one the banner
# shows. A file left empty is removed.
#
# ALL OF A RUN'S WAITING NOTICES SHARE ONE SLOT, `cc-cmds-autopilot-<run>-답`:
# the run banner (`answer-run`) and the seat's dialog banner (`approval-ask`).
# Banners in one slot replace each other, so a run shows at most one, whoever
# raised it. The watcher, the gate and the session hooks all draw that slot from
# this one file with the one rule in `cc_notify_wait__draw`, so the same state
# gives the same banner whoever draws it.
#
# EVERY CHANGE TAKES `notify.run-wait.lock` (a `mkdir` claim, the pattern of
# `cc_notify_claim_ended`), writes a new file beside the list and renames it
# over, and draws the slot before letting go, so two processes changing the list
# together cannot leave two remote events open in the slot. A lock held longer
# than a minute was left by a process that died, and is broken.
#
# ONLY THE ROUTER CHANGES THE LIST. A stage or a shift calling the gate returns at
# once, as it would for a banner (`cc_caller_is_router`); the watcher's
# reconciliation at the end of every pass takes off what was answered or closed
# by such a route. It only removes: an open item reaches the list through the
# watcher's own arms, which list every approval and record they have not
# announced yet.
#
# THE REMOTE COPY KEEPS ONE OPEN EVENT IN THE SLOT. Remote events never replace
# each other, so every raise first writes a `clear` handled marker into the slot
# to close the event before it. A marker closes only events created before its
# time, and not one with the same time, so the marker and the new event take one
# time `t` from `notify.run-wait.ms`, strictly later than the time the slot used
# before; `t` reaches the attention tap as `CC_ATTENTION_MS`.
#
# Every function returns 0 and writes nothing to stdout or stderr.

cc_notify_wait__ready() {
  # 0 when this caller may change the run's waiting list. A predicate.
  [ -n "${RUN_DIR:-}" ] && [ -d "${RUN_DIR:-}" ] || return 1
  cc_caller_is_router
}

cc_notify_wait__lock() {
  # Claim `notify.run-wait.lock`; 1 when it could not be claimed in about five
  # seconds. A predicate. A claim older than a minute is broken first.
  local l="$RUN_DIR/notify.run-wait.lock" i=0
  while ! mkdir "$l" 2>/dev/null; do
    i=$((i + 1))
    [ "$i" -le 100 ] || return 1
    if [ -n "$(find "$l" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
      rmdir "$l" 2>/dev/null || true
      continue
    fi
    sleep 0.05
  done
  return 0
}

cc_notify_wait__unlock() {
  rmdir "$RUN_DIR/notify.run-wait.lock" 2>/dev/null || true
  return 0
}

cc_notify_wait__tick() {
  # Print the slot's next time in epoch milliseconds: now, or one past the time
  # the slot last used when now is not later. Records it. Under the lock.
  local f="$RUN_DIR/notify.run-wait.ms" now last=''
  now=$(/usr/bin/perl -MTime::HiRes=time -e 'printf "%d\n", time() * 1000' 2>/dev/null) || now=''
  case "$now" in ''|*[!0-9]*) now="$(date +%s 2>/dev/null)000" ;; esac
  if [ -f "$f" ]; then
    IFS= read -r last < "$f" 2>/dev/null || true
  fi
  case "$last" in
    ''|*[!0-9]*) : ;;
    *) if [ "$now" -le "$last" ]; then now=$((last + 1)); fi ;;
  esac
  printf '%s\n' "$now" > "$f" 2>/dev/null || true
  printf '%s' "$now"
}

cc_notify_wait__mark() {
  # cc_notify_wait__mark <token> <cause> — the handled marker alone, in the run's
  # slot, at `CC_ATTENTION_MS`, when a banner of that token could be raised: its
  # switch is on and the host is the one banners go up on.
  cc_notify_scope_enabled "${1:-}" || return 0
  [ "$(cc_notify_host_os)" = "Darwin" ] || return 0
  cc_notify_attention_tap cc_attention_handled "$(cc_notify_group answer-run)" "${2:-clear}" || true
  return 0
}

cc_notify_wait__write() {
  # cc_notify_wait__write <content> — replace the list with the content, or
  # remove it when the content is empty. Under the lock.
  local f="$RUN_DIR/notify.run-wait"
  if [ -z "${1:-}" ]; then
    rm -f "$f" 2>/dev/null || true
    return 0
  fi
  if printf '%s\n' "$1" > "$f.$$" 2>/dev/null; then
    mv -f "$f.$$" "$f" 2>/dev/null || rm -f "$f.$$" 2>/dev/null || true
  else
    rm -f "$f.$$" 2>/dev/null || true
  fi
  return 0
}

cc_notify_wait__draw() {
  # cc_notify_wait__draw <ring|quiet> — draw the run's slot from the list. Under
  # the lock. The one rule:
  #   1. a `대기` line exists: raise `answer-run`, body
  #      `런이 사람을 기다립니다 — 대기 <N>건 · 「<question>」`, N counting `대기`
  #      and `물음` lines, the question the last `대기` line's. A run that started
  #      from the queue holds `seat-session`, the session that asked for it, and
  #      its body begins `세션 <session id> · 런 <run id> — `: that session is
  #      where the answer goes. It stands before the question because a long body
  #      is cut at the end;
  #   2. no `대기` line and a `물음` line: leave the slot — the seat's dialog
  #      banner holds it;
  #   3. neither: clear the slot, and release its ring mark so the next banner
  #      rings.
  local f="$RUN_DIR/notify.run-wait" w=0 a=0 rep='' k s q t seat=''
  local CC_ATTENTION_MS CC_NOTIFY_WAIT_SOUND="${1:-quiet}"
  if [ -f "$f" ]; then
    while IFS=$'\t' read -r k s q; do
      [ -n "$k" ] || continue
      case "$s" in
        대기) w=$((w + 1)); rep="$q" ;;
        물음) a=$((a + 1)) ;;
      esac
    done < "$f"
  fi
  if [ "$w" -gt 0 ]; then
    t=$(cc_notify_wait__tick)
    CC_ATTENTION_MS="$t"
    cc_notify_wait__mark answer-run clear
    if [ -f "$RUN_DIR/seat-session" ]; then
      IFS= read -r seat < "$RUN_DIR/seat-session" 2>/dev/null || true
    fi
    [ -z "$seat" ] || seat="세션 $seat · 런 ${RUN_DIR##*/} — "
    CC_NOTIFY_ATTENTION_DETAIL= cc_notify_fire answer-run "${seat}런이 사람을 기다립니다 — 대기 $((w + a))건 · 「${rep}」" || true
  elif [ "$a" -eq 0 ]; then
    t=$(cc_notify_wait__tick)
    CC_ATTENTION_MS="$t"
    cc_notify_clear answer-run || true
    rmdir "$RUN_DIR/notify.rang/답" 2>/dev/null || true
  fi
  return 0
}

cc_notify_wait_add() {
  # cc_notify_wait_add <key> <question> — put the item on the list as `대기` and
  # draw the slot with a sound. A key already on the list, in either state,
  # changes nothing.
  local key="${1:-}" q="${2:-}" f cur
  [ -n "$key" ] || return 0
  case "$key" in *$'\t'*|*$'\n'*) return 0 ;; esac
  cc_notify_wait__ready || return 0
  q=$(printf '%s' "$q" | tr '\t\n' '  ')
  cc_notify_wait__lock || return 0
  f="$RUN_DIR/notify.run-wait"
  if ! K="$key" awk -F '\t' '$1 == ENVIRON["K"] { f = 1 } END { exit !f }' "$f" 2>/dev/null; then
    cur=$(cat "$f" 2>/dev/null || true)
    if [ -n "$cur" ]; then
      cc_notify_wait__write "$cur"$'\n'"$key"$'\t'"대기"$'\t'"$q"
    else
      cc_notify_wait__write "$key"$'\t'"대기"$'\t'"$q"
    fi
    cc_notify_wait__draw ring
  fi
  cc_notify_wait__unlock
  return 0
}

cc_notify_wait_drop() {
  # cc_notify_wait_drop <key> — take the item off the list and draw the slot
  # without a sound. A key not on the list changes nothing.
  local key="${1:-}" f cur new
  [ -n "$key" ] || return 0
  cc_notify_wait__ready || return 0
  cc_notify_wait__lock || return 0
  f="$RUN_DIR/notify.run-wait"
  if [ -f "$f" ]; then
    cur=$(cat "$f" 2>/dev/null || true)
    new=$(printf '%s\n' "$cur" | K="$key" awk -F '\t' '$1 != ENVIRON["K"] && NF > 0' 2>/dev/null || true)
    if [ "$new" != "$cur" ]; then
      cc_notify_wait__write "$new"
      cc_notify_wait__draw quiet
    fi
  fi
  cc_notify_wait__unlock
  return 0
}

cc_notify_wait_keys() {
  # cc_notify_wait_keys — print the keys on the run's waiting list, one per line.
  # A read: the list is replaced whole by a rename, so no lock is taken.
  [ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/notify.run-wait" ] || return 0
  awk -F '\t' 'NF > 0 { print $1 }' "$RUN_DIR/notify.run-wait" 2>/dev/null || true
  return 0
}

cc_notify_wait_reconcile() {
  # cc_notify_wait_reconcile <before> <keep> — take off the list every item
  # whose key is in <before> and not in <keep>, both newline-separated key
  # lists, and draw the slot without a sound when a line was removed. The
  # watcher calls it at the end of every pass: <before> is what
  # `cc_notify_wait_keys` printed at the head of the pass, before the pass read
  # the ledger, and <keep> is what waits by that read.
  #
  # ONLY A KEY LISTED BEFORE THE READ IS TAKEN OFF. The pass reads a copy of the
  # ledger taken at its head, and the seat keeps changing the list while the
  # pass runs: its question hook puts what it asks on the list as `물음`, after
  # the approval's ledger row was written (the watcher's own pass is the one
  # that lists an approval as `대기`). A key that
  # reached the list after <before> was taken is absent from the copy for that
  # reason alone, not because it closed, so it stays; the next pass reads it.
  # A key already on the list before the read was put there after its ledger
  # row was written, so the read sees that row and <keep> holds the key while
  # it is still open.
  local before="${1:-}" keep="${2:-}" f cur new
  cc_notify_wait__ready || return 0
  f="$RUN_DIR/notify.run-wait"
  [ -f "$f" ] || return 0
  [ -n "$before" ] || return 0
  cc_notify_wait__lock || return 0
  if [ -f "$f" ]; then
    cur=$(cat "$f" 2>/dev/null || true)
    new=$(printf '%s\n' "$cur" | BEFORE="$before" KEEP="$keep" awk -F '\t' '
      BEGIN {
        n = split(ENVIRON["KEEP"], ks, "\n"); for (i = 1; i <= n; i++) if (ks[i] != "") k[ks[i]] = 1
        n = split(ENVIRON["BEFORE"], bs, "\n"); for (i = 1; i <= n; i++) if (bs[i] != "") b[bs[i]] = 1
      }
      NF > 0 && (($1 in k) || !($1 in b))' 2>/dev/null || true)
    if [ "$new" != "$cur" ]; then
      cc_notify_wait__write "$new"
      cc_notify_wait__draw quiet
    fi
  fi
  cc_notify_wait__unlock
  return 0
}

cc_notify_wait_ask() {
  # cc_notify_wait_ask <body> <key>… — the seat asked these items: mark them
  # `물음` (an item not on the list yet goes on it as `물음`, with the body as its
  # question — the seat can ask before the watcher lists it) and raise
  # `approval-ask` with the body into the run's slot. It sounds only when the
  # slot has not rung since it was last cleared. A funnel attachment in
  # `CC_NOTIFY_ATTENTION_DETAIL` goes with the banner, or is dropped.
  #
  # AN APPROVAL KEY MARKED HERE IS ALSO WRITTEN TO `watch.listed-approvals`, the
  # watcher's record of approvals that were on the list. The watcher never
  # lists such an approval as `대기` again, so an approval the seat asked and
  # got an answer to stays quiet while it is still open — even when the ask and
  # the answer both fall between two watcher passes, and the watcher never saw
  # the `물음` line. A shift halt record key (`shift-halt-*`) is the watcher's
  # other marker's and is not written.
  local body="${1:-}" detail="${CC_NOTIFY_ATTENTION_DETAIL:-}" f cur new keys q t k
  local CC_ATTENTION_MS CC_NOTIFY_WAIT_SOUND=once
  shift || true
  if [ "$#" -eq 0 ] || ! cc_notify_wait__ready; then
    cc_attention_detail_drop "$detail"
    return 0
  fi
  keys=$(printf '%s\n' "$@")
  q=$(printf '%s' "$body" | tr '\t\n' '  ')
  if ! cc_notify_wait__lock; then
    cc_attention_detail_drop "$detail"
    return 0
  fi
  f="$RUN_DIR/notify.run-wait"
  cur=$(cat "$f" 2>/dev/null || true)
  new=$(printf '%s\n' "$cur" | KEYS="$keys" Q="$q" awk -F '\t' -v OFS='\t' '
    BEGIN { n = split(ENVIRON["KEYS"], ks, "\n"); for (i = 1; i <= n; i++) if (ks[i] != "") { k[ks[i]] = 1; o[++m] = ks[i] } }
    NF > 0 { if ($1 in k) { $2 = "물음"; seen[$1] = 1 } print }
    END { for (i = 1; i <= m; i++) if (!(o[i] in seen)) { print o[i], "물음", ENVIRON["Q"]; seen[o[i]] = 1 } }' 2>/dev/null || true)
  cc_notify_wait__write "$new"
  for k in "$@"; do
    case "$k" in ''|shift-halt-*) continue ;; esac
    grep -qxF -- "$k" "$RUN_DIR/watch.listed-approvals" 2>/dev/null \
      || printf '%s\n' "$k" >> "$RUN_DIR/watch.listed-approvals" 2>/dev/null || true
  done
  t=$(cc_notify_wait__tick)
  CC_ATTENTION_MS="$t"
  cc_notify_wait__mark approval-ask clear
  CC_NOTIFY_ATTENTION_DETAIL="$detail" cc_notify_fire approval-ask "$body" || true
  cc_notify_wait__unlock
  return 0
}

cc_notify_wait_return() {
  # cc_notify_wait_return <key>… — the seat's answer to these items came back:
  # take their lines off the list. When one of them was `물음`, the dialog banner
  # in the slot is done, so a `return` handled marker closes its remote event;
  # then a remaining `대기` item raises the run banner again with a sound, and
  # with nothing left the slot is cleared. Keys not on the list change nothing.
  local f cur new keys asked t w a
  local CC_ATTENTION_MS
  [ "$#" -gt 0 ] || return 0
  cc_notify_wait__ready || return 0
  keys=$(printf '%s\n' "$@")
  cc_notify_wait__lock || return 0
  f="$RUN_DIR/notify.run-wait"
  if [ -f "$f" ]; then
    cur=$(cat "$f" 2>/dev/null || true)
    new=$(printf '%s\n' "$cur" | KEYS="$keys" awk -F '\t' '
      BEGIN { n = split(ENVIRON["KEYS"], ks, "\n"); for (i = 1; i <= n; i++) if (ks[i] != "") k[ks[i]] = 1 }
      NF > 0 && !($1 in k)' 2>/dev/null || true)
    if [ "$new" != "$cur" ]; then
      asked=$(printf '%s\n' "$cur" | KEYS="$keys" awk -F '\t' '
        BEGIN { n = split(ENVIRON["KEYS"], ks, "\n"); for (i = 1; i <= n; i++) if (ks[i] != "") k[ks[i]] = 1 }
        ($1 in k) && $2 == "물음" { f = 1 } END { print f + 0 }' 2>/dev/null || true)
      cc_notify_wait__write "$new"
      w=$(printf '%s\n' "$new" | awk -F '\t' '$2 == "대기" { n++ } END { print n + 0 }' 2>/dev/null || true)
      a=$(printf '%s\n' "$new" | awk -F '\t' '$2 == "물음" { n++ } END { print n + 0 }' 2>/dev/null || true)
      case "$w" in ''|*[!0-9]*) w=0 ;; esac
      case "$a" in ''|*[!0-9]*) a=0 ;; esac
      if [ "$asked" = "1" ] && [ "$w" -eq 0 ] && [ "$a" -eq 0 ]; then
        t=$(cc_notify_wait__tick)
        CC_ATTENTION_MS="$t"
        cc_notify_clear approval-ask || true
        rmdir "$RUN_DIR/notify.rang/답" 2>/dev/null || true
      elif [ "$asked" = "1" ] && [ "$w" -gt 0 ]; then
        # The dialog's event is closed as a return; the local banner is not
        # removed, because the run banner raised next replaces it in the slot
        # and a detached removal could land after that raise.
        t=$(cc_notify_wait__tick)
        CC_ATTENTION_MS="$t"
        cc_notify_wait__mark approval-ask return
        cc_notify_wait__draw ring
      elif [ "$asked" != "1" ]; then
        cc_notify_wait__draw quiet
      fi
    fi
  fi
  cc_notify_wait__unlock
  return 0
}

cc_notify_wait_purge() {
  # cc_notify_wait_purge — the run ended: remove the list and clear the slot.
  local t
  local CC_ATTENTION_MS
  cc_notify_wait__ready || return 0
  [ -f "$RUN_DIR/notify.run-wait" ] || return 0
  cc_notify_wait__lock || return 0
  if [ -f "$RUN_DIR/notify.run-wait" ]; then
    rm -f "$RUN_DIR/notify.run-wait" 2>/dev/null || true
    t=$(cc_notify_wait__tick)
    CC_ATTENTION_MS="$t"
    cc_notify_clear answer-run || true
    rmdir "$RUN_DIR/notify.rang/답" 2>/dev/null || true
  fi
  cc_notify_wait__unlock
  return 0
}

cc_notify_title() {
  # NO TITLE MAY BEGIN WITH ONE OF SIX CHARACTERS — `[ ( { < " -`. The notifier's
  # argument parser swallows such a value whole: the banner still appears, but
  # with the application's own name where the title was. Every arm here used to
  # carry a `[cc-cmds] ` prefix, so EVERY banner this system has ever raised
  # arrived with no title at all and the distinction these tokens draw has never
  # once reached a screen. Closing brackets pass. A leading space is no shield
  # for five of the six — the value parser strips whitespace before it judges —
  # while `-` is swallowed for the other reason, that the word looks like an
  # option, so a space in front does save that one.
  #
  # There is no way to change the application name (`-sender` and `-appIcon` are
  # discontinued), so the title is the only marker of where a notice came from,
  # and it was the one thing being dropped.
  #
  # THE TITLE CARRIES THE ACTION. The previous vocabulary had five tokens sharing
  # three strings, so the pairs that demand different actions — answer a question,
  # versus go and do something by hand, versus open a fresh run — arrived wearing
  # the same words once the prefix was removed. Twelve tokens is not the cost it
  # looks like: a call site's typo surface is "picked the wrong token" whatever
  # the count, and the real protection is the closed set below plus the refusal of
  # an unknown token. Collapsing them is what would hurt — three different
  # instructions under one title is a banner that cannot say what to do.
  #
  # IMPERATIVE ONLY WHEN THE BANNER AND THE ACTION MEET. When the banner is
  # raised at the same moment the thing it asks for is on the screen, the title
  # may be an instruction; when the gap between the two can grow without bound,
  # the title states a condition instead. `session-ask` fires while its dialog
  # is already open, so it is imperative. `answer` and `answer-run` are
  # statements, because the process that raises them is not the one that asks:
  # the gate opens an approval and fires, and the router puts the question up on
  # its next turn.
  # Someone who returns inside that gap finds nothing to answer, and an
  # imperative title then contradicts the screen. Moving the seat does not close
  # it — the gate knows it opened an approval, not when the router will ask — so
  # the words are what change: "there is something to answer" is true at both
  # ends of the gap.
  #
  # `overflow` IS WORDED RELATIVE TO `answer` — its "more" is measured against
  # that title's noun phrase. Whoever rewords `answer` again rechecks `overflow`.
  #
  # `cc-cmds` STAYS IN FRONT because the application name is permanently
  # `Terminal`, so the title is the only marker of origin, and a value starting
  # with `c` was measured safe against the swallowing set above.
  #
  # THE THREE SESSION ARMS CARRY THE SESSION TITLE BETWEEN ORIGIN AND ACTION when
  # the seat handed one over in `CC_NOTIFY_SESSION_TITLE` (see
  # `cc_notify_session_title_read`). The action stays last and the title is cut
  # to 24 columns before it arrives, so a banner cut at its end loses title
  # before it loses the action. The title never comes first, so the swallowing
  # set above does not apply to it. An empty value is today's wording.
  #
  # `answer` AND `approval-ask` CARRY THE RUN'S NAME IN THE SAME PLACE, from
  # `CC_NOTIFY_RUN_LABEL` (see `cc_notify_run_label_read`), so a person can tell
  # from the banner alone which run an approval belongs to. `cc_notify_fire`
  # reads it from the run directory when the caller did not hand one over, so
  # the gate's and the watcher's `answer` sites carry the same title. An empty
  # value is today's wording. `answer-run` keeps its title: it is the run-level
  # summary, and its body already says the run is waiting.
  #
  # `approval-ask` IS IMPERATIVE for the reason `session-ask` is: it is raised
  # while the seat's dialog for that approval is open. `session-comment-read` is
  # imperative for the same reason: the permission dialog it names is open.
  case "$1" in
    answer)
      if [ -n "${CC_NOTIFY_RUN_LABEL:-}" ]; then
        printf 'cc-cmds · %s · 답할 것이 생겼습니다' "$CC_NOTIFY_RUN_LABEL"
      else
        printf 'cc-cmds · 답할 것이 생겼습니다'
      fi ;;
    approval-ask)
      if [ -n "${CC_NOTIFY_RUN_LABEL:-}" ]; then
        printf 'cc-cmds · %s · 답하세요' "$CC_NOTIFY_RUN_LABEL"
      else
        printf 'cc-cmds · 답하세요'
      fi ;;
    answer-run) printf 'cc-cmds · 답할 것이 생겼습니다' ;;
    overflow)   printf 'cc-cmds · 답할 것이 더 있습니다' ;;
    hands)      printf 'cc-cmds · 직접 손대세요' ;;
    resume)     printf 'cc-cmds · 세션으로 돌아가세요' ;;
    rekick)     printf 'cc-cmds · 새 런을 여세요' ;;
    ended)      printf 'cc-cmds · 결과를 확인하세요' ;;
    session-ask)
      if [ -n "${CC_NOTIFY_SESSION_TITLE:-}" ]; then
        printf 'cc-cmds · %s · 답하세요' "$CC_NOTIFY_SESSION_TITLE"
      else
        printf 'cc-cmds · 답하세요'
      fi ;;
    session-turn)
      if [ -n "${CC_NOTIFY_SESSION_TITLE:-}" ]; then
        printf 'cc-cmds · %s · 차례가 넘어왔습니다' "$CC_NOTIFY_SESSION_TITLE"
      else
        printf 'cc-cmds · 차례가 넘어왔습니다'
      fi ;;
    session-comment-read)
      if [ -n "${CC_NOTIFY_SESSION_TITLE:-}" ]; then
        printf 'cc-cmds · %s · 코멘트 읽기를 허용하세요' "$CC_NOTIFY_SESSION_TITLE"
      else
        printf 'cc-cmds · 코멘트 읽기를 허용하세요'
      fi ;;
    focus-guide)  printf 'cc-cmds · 배너 클릭 설정이 필요합니다' ;;
  esac
}

cc_notify_group() {
  # cc_notify_group <token> <item-key>
  #
  # THE RUN ID COMES FIRST, ALWAYS. An approval id already hashes the run id and
  # is therefore run-unique, but a segment id is not — two concurrent runs each
  # parking `S1` would write the same key and erase each other's summons. That
  # is the measured regression which made this group per-run in the first place,
  # revived in the very channel that was added to prevent it.
  # THE RUN SLOT IS SHARED BY THE LIFECYCLE THREE AND BY NOBODY ELSE. `resume`,
  # `rekick` and `ended` are mutually exclusive states of one run — it cannot be
  # both waiting for a session and finished — so one slot is right and the later
  # notice erasing the earlier one is the correct behaviour. `answer-run` is NOT
  # in that set: a run can hold open approvals at the same time as any of the
  # three, so sharing would let "세션으로 돌아가세요" erase "답할 것이 생겼습니다" or the other
  # way round, and the person would be told whichever arrived last regardless of
  # what is actually outstanding. It gets its own suffix instead, which keeps
  # per-run replacement intact without the collision.
  #
  # The suffix must not collide with the overflow one, so it is `답` and not
  # `대기`.
  #
  # THE SESSION ARM EXISTS BECAUSE THE DEFAULT ARM IS A TRAP. `*)` catches
  # anything unlisted, so leaving the session tokens out does not fail — it
  # collapses them onto `cc-cmds-autopilot-<rid>`, and with no run in scope that
  # is the literal `cc-cmds-autopilot-미상`, which is the slot `resume`, `rekick`
  # and `ended` already write to. The title would be right, the status zero and
  # nothing would warn. That is why the tokens carry a `session-` prefix instead
  # of being bare `ask` and `turn`, and why the test asserts the ABSENCE of the
  # autopilot prefix rather than an equality — a collapse produces a well-formed
  # value, so only a negative assertion catches it.
  #
  # THE SESSION ID COMES FROM THE ENVIRONMENT AND NOT FROM `$2`. This arm ignores
  # the item key on purpose: one slot per session is the whole of the session
  # decision, and an arm that cannot read a key is an arm no call site can split
  # the slot with. Taking the id as an argument turns that structural guarantee
  # back into a promise written in prose.
  #
  # THE NAME IS `CC_NOTIFY_*` AND NOT `CC_CMDS_*` DELIBERATELY. The latter family
  # is the set of switches a user types, and the lint that guards those names
  # reads exactly that prefix; this value is an internal hand-off nobody types,
  # so registering it there would be a false entry rather than an honest one.
  # `CC_NOTIFY_SESSION_TITLE`, which the title table reads, is the same kind of
  # hand-off and is named the same way for the same reason.
  #
  # An empty id is NOT defaulted here. Every session would then share one slot
  # and erase each other's banners, with a prefix correct enough to pass the
  # negative assertion above — so the hook refuses to fire before it reaches
  # this function, which is the only place that failure can be caught.
  #
  # `approval-ask` TAKES THE RUN'S WAITING SLOT, the one `answer-run` is raised
  # in, and that is its whole purpose: every waiting notice of a run — the run
  # banner and the seat's dialog banner for the run's waiting items — shares one
  # group, so a run shows at most one of them (see `cc_notify_wait_link` and the
  # waiting-list functions). The seat sets `RUN_ID` to the run it linked the
  # question to; the item key is not part of the group.
  #
  # `session-comment-read` HAS A SLOT OF ITS OWN beside the session's. It is
  # taken down when its permission dialog closes, and in the shared slot that
  # removal would take a question's or a turn's banner with it.
  local rid="${RUN_ID:-미상}"
  local sid="${CC_NOTIFY_SESSION_ID:-}"
  case "$1" in
    answer|hands) printf 'cc-cmds-autopilot-%s-%s' "$rid" "$2" ;;
    answer-run|approval-ask) printf 'cc-cmds-autopilot-%s-답' "$rid" ;;
    overflow)     printf 'cc-cmds-autopilot-%s-대기' "$rid" ;;
    session-ask|session-turn) printf 'cc-cmds-session-%s' "$sid" ;;
    session-comment-read) printf 'cc-cmds-session-%s-comment-read' "$sid" ;;
    focus-guide)  printf 'cc-cmds-notify-focus-guide' ;;
    *)            printf 'cc-cmds-autopilot-%s' "$rid" ;;
  esac
}

cc_notify_sound() {
  # cc_notify_sound <token> [item-key]
  #
  # EVERY BANNER MAKES ONE SOUND. The value is `default` for every token, and
  # the approval slot alone can print nothing: one banner, one sound. It stays a
  # function so the one place that names it is still one place — a caller
  # reading a literal out of this file would be the drift the shared emitter
  # exists to prevent.
  #
  # AN `answer` SLOT RINGS ONCE WHILE IT IS HELD: the directory
  # `notify.rang/<key>` under the run directory is its mark. The process whose
  # `mkdir` of it succeeds rings; every later banner into the slot replaces the
  # one that rang and prints nothing here. `mkdir` is the claim for the reason
  # `cc_notify_claim_ended` gives: asking "did it ring" and writing "it rang"
  # must be one atomic act, or two racing raisers both ring. The parent is made
  # first and its failure ignored; the leaf is made without `-p`, so an existing
  # mark fails the claim.
  #
  # THE RUN'S WAITING SLOT (`answer-run` and `approval-ask`) HAS ONE MARK,
  # `notify.rang/답`, and the waiting-list functions say per raise what the
  # sound is, in `CC_NOTIFY_WAIT_SOUND`: `ring` sounds and takes the mark (a new
  # waiting item, or items left after an answer), `quiet` is silent (the list
  # only shrank), and `once` sounds only when it takes the mark — the seat's
  # dialog banner, which is silent when the slot already rang. Clearing the slot
  # releases the mark. Unset, `approval-ask` reads as `once` and `answer-run`
  # as a plain sound.
  #
  # `hands` STAYS OUTSIDE THE MARK. Its `park-<segment>` key is raised again as a
  # new event by a second park of the same segment and is never released, so a
  # mark there would silence a new event.
  #
  # NO RUN DIRECTORY, OR A KEY THAT IS NOT ONE PATH COMPONENT, READS AS THE FIRST
  # BANNER. With nothing to record the ring in there is no way to know a banner
  # is being replaced, and a silent new banner is the worse failure.
  #
  # WHY IT IS NO LONGER AN AXIS. The old split gave sound only to the stacking
  # buckets, on the ground that re-firing into a replace slot is free and a sound
  # there would repeat the same fact all night. Counting every status firing point
  # refuted it: all of them are held by a once-marker or by a ledger row and speak
  # exactly once, including the stall arm, whose window closes because the gate
  # empties the stall file only after transcribing it.
  #
  # THE CONSTANT MAY NOT SHIP WITHOUT SLOT RECLAMATION, and that ordering is why
  # this line is safe to write today: without reclamation the cap is a lifetime
  # rather than a concurrency, and the overflow body would count items answered
  # hours ago — a sound announcing a wait that is not happening. Reclamation
  # landed first.
  local key="${2:-}" mode="${CC_NOTIFY_WAIT_SOUND:-}"
  case "${1:-}" in
    answer)
      if [ -n "${RUN_DIR:-}" ] && [ -d "${RUN_DIR:-}" ] && cc_notify_rang_key_ok "$key"; then
        mkdir "$RUN_DIR/notify.rang" 2>/dev/null || true
        if ! mkdir "$RUN_DIR/notify.rang/$key" 2>/dev/null; then
          return 0
        fi
      fi
      ;;
    answer-run|approval-ask)
      if [ -z "$mode" ] && [ "$1" = approval-ask ]; then mode=once; fi
      case "$mode" in
        quiet) return 0 ;;
        ring|once)
          if [ -n "${RUN_DIR:-}" ] && [ -d "${RUN_DIR:-}" ]; then
            mkdir "$RUN_DIR/notify.rang" 2>/dev/null || true
            if ! mkdir "$RUN_DIR/notify.rang/답" 2>/dev/null && [ "$mode" = once ]; then
              return 0
            fi
          fi
          ;;
      esac
      ;;
  esac
  printf 'default'
}

cc_notify_rang_key_ok() {
  # cc_notify_rang_key_ok <item-key> — 0 when the key names one directory under
  # `notify.rang`: not empty, no `/`, and neither `.` nor `..`. A predicate, so
  # it may return 1; every caller puts it in a condition.
  case "${1:-}" in
    ''|.|..|*/*) return 1 ;;
  esac
  return 0
}

cc_notify_body() {
  # Strings pulled from the ledger — a stall reason, a boundary approval's
  # question — are generated sentences and can be long, so they are cut.
  #
  # THE SWALLOWING SET IS SIX CHARACTERS — `[ ( { < " -` — AND STRIPPING IS THE
  # WRONG CURE. A value beginning with any of them is dropped by the notifier's
  # argument parser. The previous form stripped a leading `[` and stated the rule
  # as "must not begin with a bracket", which is half of the truth; that same
  # asymmetry is why the title carried a bracketed prefix for as long as it did.
  #
  # Widening the strip to all six would trade a lost body for a distorted one:
  # `-p 를 빠뜨렸습니다` loses its subject the moment the `-` goes. The body is the
  # only channel a caller's specifics travel on — a stage's halt question, a
  # stall reason — so it is QUOTED instead, losslessly: escape the inner `\` and
  # `"`, then wrap both ends in `"`.
  #
  # Leading WHITESPACE is still dropped: it carries no meaning, and for five of
  # the six the parser strips it before judging anyway. Dropping it loses nothing
  # on the sixth either — a leading space is the one thing that saves a `-`, and
  # once the space is gone the value is quoted like any other, so the set that
  # survives is the same either way.
  #
  # THE CUT COMES BEFORE THE QUOTING. Cutting afterwards would take the closing
  # quote off the end and hand the parser an unterminated string.
  #
  # Bash substring expansion rather than `cut -c` or an `awk` substr: those two
  # differ across the BSD and GNU builds this repo runs on, and the exact
  # boundary is not a property anything asserts — what matters is that the value
  # is bounded and survives the parser intact.
  #
  # THE CUT'S UNIT WAS THE CALLER'S LOCALE, AND THAT IS THE DEFECT BEING FIXED.
  # `${s:0:200}` counts characters under a UTF-8 locale and bytes under
  # `LC_ALL=C`, and the second one lands inside a multi-byte sequence. Measured
  # on this file before the pin below: 66 Korean characters came out at 198 bytes
  # and valid, and 67, 120 and 200 all came out at 200 bytes and INVALID UTF-8,
  # while the same inputs under `ko_KR.UTF-8` were valid at 198, 201, 360 and 600
  # bytes. So the old form was neither bounded in bytes nor safe — it was one or
  # the other depending on who called it. This is not a defence against an
  # imagined environment: 120 characters is a length already observed in a real
  # payload, and this repo's own CI has a leg with no locale set.
  #
  # PINNING TO `C` MAKES THE UNIT THE SAME EVERYWHERE and the trim below is what
  # makes the result valid. The pin is a local, so it is undone on return and no
  # caller's locale is disturbed.
  #
  # The escaping is two parameter expansions rather than a `sed` call: this sits
  # on the critical path of every act and the expansions need no subshell.
  local s
  local LC_ALL=C
  s=$(printf '%s' "${1:-}" | tr '\n\t' '  ')
  while :; do
    case "$s" in
      ' '*) s="${s#?}" ;;
      *) break ;;
    esac
  done
  s="${s:0:200}"
  # DROP A TRAILING PARTIAL UTF-8 SEQUENCE. A lead byte announces how many
  # continuation bytes follow it, and a byte cut can land inside that run. The
  # three arms are the only shapes a cut can leave behind — a lead byte with
  # nothing after it, a three- or four-byte lead holding one continuation, and a
  # four-byte lead holding two. Every other tail the cut can produce was already
  # a whole character.
  #
  # BYTE RANGES RATHER THAN CHARACTER CLASSES, which is what the `C` above buys:
  # under it a bracket range is a range of byte values and means the same thing
  # on every host. The patterns are held in variables because a `case` pattern is
  # expanded before it is matched, so this is the way to write a byte range once
  # and use it in three arms.
  local u_lead=$'[\xC0-\xF7]' u_lead34=$'[\xE0-\xF7]' u_lead4=$'[\xF0-\xF7]'
  local u_cont=$'[\x80-\xBF]'
  case "$s" in
    *$u_lead)                s="${s%?}" ;;
    *$u_lead34$u_cont)       s="${s%??}" ;;
    *$u_lead4$u_cont$u_cont) s="${s%???}" ;;
  esac
  case "$s" in
    '['*|'('*|'{'*|'<'*|'"'*|'-'*)
      s="${s//\\/\\\\}"
      s="${s//\"/\\\"}"
      s="\"${s}\""
      ;;
  esac
  printf '%s' "$s"
}

cc_notify_stack_admit() {
  # cc_notify_stack_admit <item-key> — 0 to keep its own slot, 1 to overflow.
  #
  # THE CAP IS ON THE STACKING BUCKET ALONE. The replace bucket re-fires into one
  # slot, so its volume never grows however often it is raised; only the stacking
  # side can pile up, and only it needs a bound.
  #
  # A key that already holds a slot is re-admitted rather than counted twice: it
  # is the same item being raised again, and the group is what makes that a
  # replacement rather than a duplicate.
  local key="$1" f o n
  if [ -z "${RUN_DIR:-}" ] || [ ! -d "${RUN_DIR:-}" ]; then
    return 0
  fi
  f="$RUN_DIR/notify.stack"
  o="$RUN_DIR/notify.overflow"
  # No `-f` guard before the membership test: `grep` against a file that is not
  # there already answers "not a member", and the extra test would only add an
  # `||` right in front of a `grep -q` — the shape the early-exit scanner reads.
  if grep -qxF "$key" "$f" 2>/dev/null; then
    return 0
  fi
  n=$(grep -c . "$f" 2>/dev/null || true)
  if [ "${n:-0}" -lt "$CC_NOTIFY_STACK_CAP" ]; then
    printf '%s\n' "$key" >> "$f" 2>/dev/null || true
    return 0
  fi
  if ! grep -qxF "$key" "$o" 2>/dev/null; then
    printf '%s\n' "$key" >> "$o" 2>/dev/null || true
  fi
  return 1
}

cc_notify_stack_release() {
  # cc_notify_stack_release <item-key>
  #
  # WITHOUT THIS THE CAP IS A LIFETIME RATHER THAN A CONCURRENCY. Nothing in the
  # run removed a line from the stack file, so the eight individual slots were
  # spent over the whole night instead of being held by the eight items actually
  # waiting — and the ninth arrival collapsed into the overflow slot while eight
  # keys answered hours earlier still occupied their seats.
  #
  # WHY NO CALLER GUARD HERE, WHEN CLEARING A BANNER WOULD NEED ONE. The
  # discriminator is whether the act itself calls the notifier at that moment.
  # This one erases a line in a file and calls nothing: it can neither raise a
  # banner nor suppress one, because a shorter stack moves admission only TOWARD
  # the individual slot. It is idempotent, it converges, and the decision to fire
  # stays exactly where it already is — at the call sites the router guard
  # covers. Clearing a banner is the opposite: it changes what is on a person's
  # screen right now, so the guard is a genuine precondition there.
  #
  # Putting the same guard on a site that delivers nothing would cost more than
  # the two lines it saves. Every guarded site today shares one property — it
  # hands an event to a person — and a guard on a site that hands over nothing
  # kills that property as a MARKER. Whoever comes next could no longer tell the
  # two kinds apart by whether a guard is present, and a banner clear added later
  # without one would not stand out.
  #
  # IT ALSO RELEASES THE SLOT'S RING MARK (`cc_notify_sound`), whether or not a
  # stack file exists, for the same reason it needs no guard: removing the mark
  # calls nothing and changes no screen. Every caller clears the slot's banner
  # beside this call, so the mark lives exactly as long as the slot is held, and
  # the slot's next banner rings again. Putting the removal beside the banner
  # clear instead would put it behind that clear's router guard, and a guarded
  # call would leave the mark to silence the next event.
  local key="$1" f t
  if [ -z "${RUN_DIR:-}" ] || [ ! -d "${RUN_DIR:-}" ]; then
    return 0
  fi
  if cc_notify_rang_key_ok "$key"; then
    rmdir "$RUN_DIR/notify.rang/$key" 2>/dev/null || true
  fi
  f="$RUN_DIR/notify.stack"
  [ -f "$f" ] || return 0
  # Same directory, so the rename stays inside one filesystem and is atomic.
  t="$f.$$"
  # `grep -v` exits 1 when it filters everything away, and an empty stack is a
  # normal state rather than a failure — so the status is swallowed and the
  # emptiness is written through. Responsibility 1: every path returns 0.
  { grep -vxF "$key" "$f" || true; } > "$t" 2>/dev/null \
    || { rm -f "$t" 2>/dev/null || true; return 0; }
  mv "$t" "$f" 2>/dev/null || rm -f "$t" 2>/dev/null || true
  return 0
}

cc_notify_overflow_count() {
  local o n
  o="${RUN_DIR:-}/notify.overflow"
  n=$(grep -c . "$o" 2>/dev/null || true)
  printf '%s' "${n:-0}"
}

cc_notify_seat_state() {
  # THE DURABLE HALF, and the reason it is a file rather than a direct append.
  #
  # Days later, a person reading the report cannot tell "nothing happened" from
  # "the banners were switched off" — the kickoff says the resolved state out
  # loud, and that utterance scrolls away with the session. So the emitter
  # records its own active state once per run, where the morning already looks.
  #
  # BOTH SEATS WRITE HERE AND NEITHER APPENDS TO THE REPORT. The prose line
  # itself is invisible to the ledger's hash chain, which hashes only rows — but
  # that is not the reason for the indirection. The gate takes a lock for its
  # writes and the watcher takes none, so two unlocked appends to one file
  # interleave, and what breaks is the ledger ROW beside the prose. The gate
  # transcribes this file on its next call, exactly as the watcher's stall
  # observations already travel.
  # cc_notify_seat_state [follow] — the gate passes `follow`; the watcher's pass
  # and the banner path pass nothing.
  local f state verb="" t seat="" cur=""
  if [ "${1:-}" = follow ]; then verb=follow; fi
  if [ -z "${RUN_DIR:-}" ] || [ ! -d "${RUN_DIR:-}" ]; then
    return 0
  fi
  # WHERE A RUN BANNER'S CLICK LANDS is recorded here. It is created by the
  # first router caller that has a tmux pane — at kickoff that is the watcher's
  # first pass or the seat's own first `plan`/`act`/`exec`, both carrying the
  # seat's environment. It is moved only by the gate's call, which passes
  # `follow`: the seat calls the gate from the pane it sits in now, so a seat
  # that came back on another tmux server or in another pane takes the record
  # with it. The watcher's pass and the banner path only create it, never move
  # it, because a watcher runs with the environment it was started with and
  # more than one may run for a run — one started from the old pane would move
  # the record back on every pass. A stage or a shift is not the router and
  # never writes it. The conditions are judged in the shell first, so a run
  # whose record already names this pane spawns nothing on every later call;
  # the handler compares again before it writes, so a wrong shell judgment
  # costs one process and never a wrong record. It sits ahead of the kill
  # switch's use: the record is a location, not a banner, and is written
  # whatever the switch says.
  #
  # THE KILL SWITCH IS READ BEFORE THE ONCE-GUARD BELOW, and the order is the
  # whole point. The near-miss warning carries its own marker, so making it wait
  # behind this file's existence silences it on every run that had already raised
  # one banner — and a value typed to switch the banners off, on a run where one
  # has already gone out, is precisely the case that warning exists for.
  #
  # IT IS READ ONCE, ABOVE `record`, because `record` also starts the seat
  # pane's background resolution for the click, and a run whose banners are off
  # will have no click: `CC_CMDS_NOTIFY_FOCUS_PRIME=off` tells the handler so.
  # The handler never reads the switch itself — this file is its only parser —
  # and one read keeps the state line and that hand-off from disagreeing.
  if cc_notify_enabled; then state='켬'; else state='끔'; fi
  case "${TMUX_PANE:-}" in
    %|%*[!0-9]*) : ;;
    %*)
      if [ "$verb" = follow ]; then
        if cc_caller_is_router; then
          case "${TMUX:-}" in
            *,*,*)
              t=${TMUX%,*}
              seat=$(printf '%s\t%s\t%s' "${t%,*}" "${t##*,}" "$TMUX_PANE")
              ;;
          esac
          if [ -f "$RUN_DIR/notify.seat" ]; then
            IFS= read -r cur < "$RUN_DIR/notify.seat" 2>/dev/null || true
          fi
          if [ -z "$seat" ] || [ "$cur" != "$seat" ]; then
            if [ "$state" = '끔' ]; then
              CC_CMDS_NOTIFY_FOCUS_PRIME=off /bin/bash "$CC_NOTIFY_FOCUS" follow "$RUN_DIR" >/dev/null 2>&1 || true
            else
              /bin/bash "$CC_NOTIFY_FOCUS" follow "$RUN_DIR" >/dev/null 2>&1 || true
            fi
          fi
        fi
      elif cc_caller_is_router && [ ! -e "$RUN_DIR/notify.seat" ]; then
        if [ "$state" = '끔' ]; then
          CC_CMDS_NOTIFY_FOCUS_PRIME=off /bin/bash "$CC_NOTIFY_FOCUS" record "$RUN_DIR" >/dev/null 2>&1 || true
        else
          /bin/bash "$CC_NOTIFY_FOCUS" record "$RUN_DIR" >/dev/null 2>&1 || true
        fi
      fi
      ;;
  esac
  f="$RUN_DIR/notify.state"
  if [ -f "$f" ]; then
    return 0
  fi
  printf '배너 %s (%s)\n' "$state" "$CC_NOTIFY_ENV_NAME" > "$f" 2>/dev/null || true
  return 0
}

cc_notify_click() {
  # cc_notify_click <token> — the `-execute` value for one banner.
  #
  # A session banner is raised by the process sitting in the pane it belongs
  # to, so its own TMUX/TMUX_PANE say where the click goes. A run banner is
  # raised by the gate or the watcher, which do not know the seat's pane, so it
  # reads the record the seat left in the run directory. The demoted `overflow`
  # is a run banner like the rest. The guide has nowhere to go: a click on it
  # does nothing. `approval-ask` is raised by the session that asks, from its
  # own pane, so its click goes to that session like the session tokens.
  local v
  case "${1:-}" in
    focus-guide)
      printf ':'
      return 0 ;;
    session-ask|session-turn|session-comment-read|approval-ask)
      v=$(/bin/bash "$CC_NOTIFY_FOCUS" exec-arg 2>/dev/null) || v=':' ;;
    *)
      v=$(/bin/bash "$CC_NOTIFY_FOCUS" exec-arg --seat-file "${RUN_DIR:-}/notify.seat" 2>/dev/null) || v=':' ;;
  esac
  case "$v" in
    /*) printf '%s' "$v" ;;
    *)  printf ':' ;;
  esac
}

cc_attention_detail_make() {
  # cc_attention_detail_make <json> — write a funnel attachment and print its path.
  #
  # A seat that has to tell the attention tap more than the banner arguments
  # carry — the event kind, the full text, the reply target — writes that JSON
  # here, right before its banner call, and hands the path to that one call as
  # `CC_NOTIFY_ATTENTION_DETAIL`. The banner function then either passes it to
  # the tap, which reads and removes it, or removes it itself on every path that
  # returns before the tap.
  #
  # ONE PLACE FOR THE NAME AND THE MODE. The tap accepts only a regular file of
  # the current user whose name begins with `cc-attention-detail.`; three seats
  # each spelling their own `mktemp` would be three places for that to drift.
  #
  # Status 0 always; prints the path, or nothing when the file could not be
  # written — the seat then calls the banner function without an attachment, so
  # the local banner is unchanged and only the remote copy is missing. Nothing
  # goes to stderr.
  local json="${1:-}" f
  f=$(mktemp "${TMPDIR:-/tmp}/cc-attention-detail.XXXXXX" 2>/dev/null) || return 0
  [ -n "$f" ] || return 0
  if ! printf '%s' "$json" > "$f" 2>/dev/null; then
    rm -f "$f" 2>/dev/null || true
    return 0
  fi
  printf '%s\n' "$f"
  return 0
}

cc_attention_detail_drop() {
  # cc_attention_detail_drop <path> — remove an attachment the tap will not read.
  #
  # Only a path the make helper could have produced is removed: a name beginning
  # with `cc-attention-detail.`, a regular file, not a symbolic link, owned by
  # the current user. The checks are the tap's own, so the banner function's
  # early returns cannot be turned into a way of deleting some other file.
  # Status 0 always, no output.
  local f="${1:-}"
  [ -n "$f" ] || return 0
  case "${f##*/}" in
    cc-attention-detail.*) : ;;
    *) return 0 ;;
  esac
  if [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ]; then
    rm -f "$f" 2>/dev/null || true
  fi
  return 0
}

cc_notify_attention_tap() {
  # cc_notify_attention_tap <tap function> [<arg>…] — run one attention tap.
  #
  # The tap library is read here, inside a child shell, and nowhere else: this
  # file is sourced by the gate, the watcher and the session hooks, and a
  # top-level name of the library must not land in their shells. The Homebrew
  # prepend applies inside the same child shell, under the same off value as
  # the banner below, because the tap looks `jq` up on PATH; the caller's PATH
  # is the same before and after. The child's stdout and stderr are discarded.
  # Status is not 0 when the library could not be read or does not define the
  # tap function; the caller decides what that means.
  (
    [ -f "$cc_notify_attention_lib" ] && [ -r "$cc_notify_attention_lib" ] || exit 2
    # shellcheck source=/dev/null
    . "$cc_notify_attention_lib" || exit 2  # lint-harness-global-collisions: child-shell
    [ "$(type -t "${1:-}" 2>/dev/null)" = function ] || exit 2
    if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
      PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
    fi
    "$@"
  ) >/dev/null 2>&1
}

cc_notify_session_adopt() {
  # cc_notify_session_adopt <sid> <transcript> — join a derived session to its
  # parent's runs before its index is read. The join library is read here,
  # inside a child shell, for the reason the attention tap reads its own: this
  # file is sourced by the gate, the watcher and the session hooks, and none of
  # the library's names may land in their shells. The join writes only files,
  # so running it in a child changes nothing about its result. Without the
  # library nothing is joined and the caller reads the index as before. Status
  # is always 0 and the child's output is discarded.
  (
    [ -f "$cc_notify_session_adopt_lib" ] && [ -r "$cc_notify_session_adopt_lib" ] || exit 0
    # shellcheck source=/dev/null
    . "$cc_notify_session_adopt_lib" || exit 0  # lint-harness-global-collisions: child-shell
    [ "$(type -t cc_session_adopt 2>/dev/null)" = function ] || exit 0
    cc_session_adopt "$@"
  ) >/dev/null 2>&1
  return 0
}

cc_notify_fire() {
  # cc_notify_fire <token> <message> [item-key]
  #
  # The token is one of twelve and the set is closed: an unrecognized one raises
  # nothing and says so. Falling back to the quietest token would be the
  # characteristic failure of a table like this — an unclassified condition
  # would reach the user as a status report, or not at all.
  #
  # A seat may hand this one call a funnel attachment in
  # `CC_NOTIFY_ATTENTION_DETAIL` (see `cc_attention_detail_make`). It is taken
  # into a local on entry, and every path that returns before the attention tap
  # below removes it; the tap reads and removes it otherwise.
  #
  # THE RUN NAME IN AN APPROVAL'S TITLE is read here, from the run's
  # `notify.label`, for the two tokens whose title carries it. A caller that
  # already set `CC_NOTIFY_RUN_LABEL` keeps its value; the local keeps the read
  # from leaking into the caller's shell.
  local token="${1:-}" body="${2:-}" key="${3:-}" title group sound click n detail="${CC_NOTIFY_ATTENTION_DETAIL:-}"
  local tap_key
  local CC_NOTIFY_RUN_LABEL="${CC_NOTIFY_RUN_LABEL:-}"
  case "$token" in
    answer|answer-run|overflow|hands|resume|rekick|ended) : ;;
    session-ask|session-turn|session-comment-read|focus-guide|approval-ask) : ;;
    *)
      printf 'notify: 알 수 없는 부류 토큰 「%s」 — 배너를 올리지 않습니다\n' "$token" >&2
      cc_attention_detail_drop "$detail"
      return 0 ;;
  esac

  # Responsibility 5: the record goes down before anything is attempted, so a
  # failure past this point still leaves the run's banner state on disk.
  #
  # THIS IS THE ONLY L3 FUNCTION A SESSION SEAT REACHES, and it is harmless
  # there: with no `RUN_DIR` it returns before it consults a switch or writes a
  # byte. `cc_notify_stack_admit` is harmless for a different reason — the arm
  # that calls it is `answer|hands`, and the session tokens are deliberately not
  # in it. Recording those two as one fact would say the session tokens pass
  # through that arm, which is the arrangement this file forbids just below.
  cc_notify_seat_state

  # THE SWITCH IS CHOSEN BY THE TOKEN, and this call sits ABOVE the overflow
  # demotion below, so `$token` here is still the one the caller passed.
  #
  # IT ALSO SITS ABOVE `cc_notify_click`, and that order is a contract with the
  # click handler: computing a session banner's click value starts that pane's
  # background resolution, so a switched-off seat must return before it.
  if ! cc_notify_scope_enabled "$token"; then
    cc_attention_detail_drop "$detail"
    return 0
  fi
  if [ "$(cc_notify_host_os)" != "Darwin" ]; then
    cc_attention_detail_drop "$detail"
    return 0
  fi
  case "$token" in
    answer|approval-ask)
      if [ -z "$CC_NOTIFY_RUN_LABEL" ] && [ -n "${RUN_DIR:-}" ]; then
        CC_NOTIFY_RUN_LABEL=$(cc_notify_run_label_read "$RUN_DIR")
      fi
      ;;
  esac

  # THE ATTENTION TAP. The seat decided to raise this banner before calling, so
  # the remote copy is left here, after the switch and the host check and above
  # the overflow demotion and the notifier check: a demoted approval keeps its
  # own event, and a host without the notifier still records one. The tap does
  # not judge the caller and writes nothing to stdout or stderr.
  #
  # Slot and title use the token the caller passed, before any demotion, and the
  # slot key is defaulted here the way the demotion arm below defaults `key`,
  # without touching `key`. The body is the caller's, before the cut. The click
  # value is not computed here: computing it starts a session banner's pane
  # resolution, which has to run once, for the banner itself.
  #
  # The tap runs through `cc_notify_attention_tap`, in a child shell that reads
  # the library and applies the Homebrew prepend there, so this function's PATH
  # is the same before and after. Slot and title are computed here, in this
  # shell, as the arguments. When the helper fails — the library is missing or
  # unreadable, or does not define the tap — the attachment is dropped; one the
  # tap already read and removed leaves the drop nothing to do. Which tokens
  # leave an event is the tap's own table.
  tap_key="$key"
  case "$token" in
    answer|hands|approval-ask) if [ -z "$tap_key" ]; then tap_key="$token"; fi ;;
  esac
  if ! cc_notify_attention_tap cc_attention_emit "$token" \
      "$(cc_notify_group "$token" "$tap_key")" "$(cc_notify_title "$token")" \
      "$body" "$detail"; then
    cc_attention_detail_drop "$detail"
  fi

  # ONLY THE STACKING TOKENS ARE ADMITTED AGAINST THE CAP. `answer-run` says the
  # whole run is waiting and occupies a per-run replace slot, so counting it
  # against the eight individual seats would let one run-level banner eat a seat
  # an individually identified approval needs.
  #
  # THE SESSION TOKENS ARE DELIBERATELY OUTSIDE THIS ARM. Putting them in passes
  # today — `cc_notify_stack_admit` returns before it touches anything when there
  # is no `RUN_DIR`, measured as `fire rc=0` with zero files created — and that
  # is the reason to keep them out rather than a reason to relax. The right
  # outcome would be coming from a fallback that exists for a different purpose
  # entirely, so an implementer who tries it, sees nothing happen and drops the
  # constraint would be reading a coincidence as a guarantee.
  case "$token" in
    answer|hands)
      if [ -z "$key" ]; then key="$token"; fi
      if ! cc_notify_stack_admit "$key"; then
        n=$(cc_notify_overflow_count)
        token=overflow
        body="답을 기다리는 항목이 ${n}건 더 있습니다 — 빠짐없는 목록은 아침 보고서에 있습니다"
      fi
      ;;
  esac

  title=$(cc_notify_title "$token")
  group=$(cc_notify_group "$token" "$key")
  click=$(cc_notify_click "$token")
  body=$(cc_notify_body "$body")

  # Responsibility 4. The prepend is what makes this path untestable otherwise:
  # a stub placed first on PATH is shadowed by whatever is really installed in
  # the Homebrew directories, so no assertion about these arguments could stand.
  if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
    PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
  fi
  if ! command -v terminal-notifier >/dev/null 2>&1; then
    return 0
  fi

  # THE SOUND IS DECIDED HERE, after the notifier check and right before the
  # fire, because for an approval's slot deciding it takes the slot's ring mark:
  # a call that cannot raise a banner must not leave a mark that would silence
  # the next one. It also comes after the cap's demotion above, so an `answer`
  # demoted to `overflow` takes no mark and the approval's slot stays unrung.
  sound=$(cc_notify_sound "$token" "$key")

  # EVERY LINE THAT RAISES A BANNER CARRIES `-execute`. Its value is what
  # `notify-focus.sh exec-arg` built: `:`, or
  # `/bin/bash '<handler>' focus '<socket>' '<pid>' '<pane>'`. When no value can
  # be built it falls back to `:`, and there is no path that drops `-execute` —
  # without it, clicking the notice pulls focus to whatever the notifier decides
  # to activate, behaviour this tree has already fixed once.
  #
  # Responsibility 3: launched detached, status never asked.
  #
  # ONE LINE, NOT TWO. `cc_notify_sound` prints nothing only for a banner that
  # replaces one which already rang in its slot (an `answer` whose ring mark was
  # taken) or one the run's waiting list raises without a sound (`answer-run`
  # and `approval-ask`, see `cc_notify_sound`), so `-sound` is an argument pair
  # that is present or absent rather than a second firing line — a second line
  # is a second place `-execute` could be dropped from. The `+` expansion keeps
  # an empty pair from tripping `set -u` on bash 3.2.
  local sound_arg=()
  if [ -n "$sound" ]; then sound_arg=(-sound "$sound"); fi
  { terminal-notifier -title "$title" -message "$body" -group "$group" \
      ${sound_arg[@]+"${sound_arg[@]}"} -execute "$click" >/dev/null 2>&1 & } 2>/dev/null || true
  return 0
}

cc_notify_claim_ended() {
  # cc_notify_claim_ended — 0 for the one process that takes the run's `ended`
  # banner, 1 for every other.
  #
  # ONE RUN, ONE `ended`, WHOEVER GETS THERE FIRST. The gate raises it at four
  # sites and the watcher at two, and in a run that ends on `done` the shift's
  # return, the seat's own `propose-done` and the watcher's loop exit can all
  # see the same finished run. `mkdir` is the claim because it is atomic on
  # every filesystem this runs on and answers "already there" without a race,
  # and a directory leaves room for the `fired` mark beside the claim.
  #
  # A PREDICATE, NOT AN ACT, so it may return 1 — every caller puts it in an
  # `if` condition, where the status cannot trip an exit-on-error shell.
  [ -n "${RUN_DIR:-}" ] && [ -d "${RUN_DIR:-}" ] || return 1
  mkdir "$RUN_DIR/notify.ended" 2>/dev/null
}

cc_notify_mark_ended_fired() {
  # cc_notify_mark_ended_fired — written after the fire returns, so a reader
  # that saw the claim can tell "raised" from "claimed and still raising". The
  # watcher's loop exit waits on it before its `rekick`, so `ended` is not
  # replaced in the shared slot before it was raised.
  [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR/notify.ended" ] || return 0
  : > "$RUN_DIR/notify.ended/fired" 2>/dev/null || true
  return 0
}

cc_notify_ended_once() {
  # cc_notify_ended_once <message> — claim, fire, mark. The watcher's form; the
  # gate's sites keep their fire line in place and claim in their own `if`,
  # because a source-level table counts the fire lines at fixed distances from
  # their anchors.
  if cc_notify_claim_ended; then
    cc_notify_fire ended "${1:-}" || true
    cc_notify_mark_ended_fired
  fi
  return 0
}

cc_notify_ended_text() {
  # cc_notify_ended_text <run-dir> — the `ended` body for the way the run ended,
  # chosen from the first line of `done` among the three the gate already raises.
  #
  # NO NEW WORDING. A run that ends on `done` hands every way of ending — a
  # boundary crossed inside the shift, an invalidation inside it, a clean
  # finish — to one site, the shift's return. A fixed sentence there would
  # announce a boundary or an invalidation as a clean finish, so the sentence is
  # read back from what the gate wrote. A first line this does not recognise —
  # a residual-query ending, the exit clauses holding, or anything unreadable —
  # gets the clean-finish sentence, which is what those sites raise today.
  local line name
  line=$(head -n 1 "${1:-}/done" 2>/dev/null || true)
  case "$line" in
    *"종단 — 경계 "*" · "*)
      name=${line#*종단 — 경계 }
      name=${name%% · *}
      printf '경계 %s 이 런을 끝냈습니다 — 아침 보고서를 확인하세요' "$name"
      ;;
    *"종단 — 무효화"*)
      printf '런이 무효화된 채로 종료됐습니다 — 아침 보고서를 확인하세요'
      ;;
    *)
      printf '런이 종단했습니다 — 아침 보고서를 확인하세요'
      ;;
  esac
  return 0
}

cc_notify_clear() {
  # cc_notify_clear <token> [item-key]
  #
  # Take a banner off the screen by addressing its group. A group is a SLOT and
  # also an ADDRESS: without one a notice can never be removed, counted or
  # queried, so in the morning an approval that was answered and one that was not
  # look identical. Keys landed first because a banner that already went out
  # without one is unaddressable forever; removal is the half that could wait, and
  # this is it arriving.
  #
  # THE SEAT GUARD IS INSIDE THIS VERB, NOT AT ITS CALL SITES. Every firing point
  # in the gate carries its own copy of the guard, and that copy is exactly the
  # shape the shared emitter was created to end — a guard that does not inherit is
  # a guard one new call site can be written without. Clearing changes what is on
  # a person's screen right now, which is the property the guard is a genuine
  # precondition for, so it lives where it cannot be forgotten.
  #
  # THE CONTRAST WITH RECLAIMING A SLOT IS THE POINT, and it is the reason
  # `cc_notify_stack_release` deliberately carries no guard: that one erases a
  # line in a file and calls nothing, so it can neither raise a banner nor
  # suppress one. Guarded sites all share the property of handing an event to a
  # person; putting a guard on one that hands over nothing would kill that
  # property as a marker, and then a clear added later without a guard would not
  # stand out.
  #
  # Same four gates as firing — kill switch, host, PATH prepend, exit status
  # untouched — because this reaches the same binary and sits on the same
  # critical path.
  local token="${1:-}" key="${2:-}" group
  case "$token" in
    answer|answer-run|overflow|hands|resume|rekick|ended) : ;;
    session-ask|session-turn|session-comment-read|focus-guide|approval-ask) : ;;
    *)
      printf 'notify: 알 수 없는 부류 토큰 「%s」 — 배너를 지우지 않습니다\n' "$token" >&2
      return 0 ;;
  esac
  if ! cc_caller_may_banner; then return 0; fi
  if ! cc_notify_scope_enabled "$token"; then return 0; fi
  if [ "$(cc_notify_host_os)" != "Darwin" ]; then return 0; fi

  if [ -z "$key" ]; then key="$token"; fi
  group=$(cc_notify_group "$token" "$key")

  if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
    PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
  fi

  # THE HANDLED TAP, after the seat guard, the switch, the host check and the
  # group, and above the notifier check, so a host without the notifier records
  # the clearing as it records the raising. The cause follows the token: the
  # session tokens are a return to the session, `answer` is cleared only where an
  # approval closes, and anything else is a plain clear. `session-comment-read`
  # leaves no marker: it raises no event of its own, and the `permission` event
  # of the same dialog is closed by the permission hook's own marker when the
  # dialog settles. The session group is
  # one per session whatever the key, so one clearing closes that session's
  # question and turn events together. `approval-ask` is cleared when the seat's
  # answer returns, so it is a return too, in the run's waiting slot. The tap
  # runs through `cc_notify_attention_tap`, and a failure of the helper changes
  # nothing below.
  case "$token" in
    session-ask|session-turn|focus-guide|approval-ask) cc_notify_attention_tap cc_attention_handled "$group" return || true ;;
    answer) cc_notify_attention_tap cc_attention_handled "$group" approval-closed || true ;;
    session-comment-read) : ;;
    *) cc_notify_attention_tap cc_attention_handled "$group" clear || true ;;
  esac

  if ! command -v terminal-notifier >/dev/null 2>&1; then
    return 0
  fi
  { terminal-notifier -remove "$group" >/dev/null 2>&1 & } 2>/dev/null || true
  return 0
}
