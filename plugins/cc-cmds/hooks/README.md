# The general-session banner seats

Three hooks in this directory raise a desktop banner when a general Claude Code
session needs the person back: two seats that do nothing else, and the
permission hook for one dialog. They are a different system from the unattended
pipeline's banners, they are switched independently, and this file is the
contract all of them are written against.

It lives here, beside the scripts, for three reasons: an implementer looking for
the seats finds it without being told where to look; it ships with the plugin,
which `docs/` does not, because that directory is gitignored in this repo; and a
lint can scan it, which is what makes the kill-switch sentence at the bottom an
anchor rather than a good intention.

The two banner seats are not the only hooks in this directory.
`active-notify-pretool.sh` belongs to the `active-notify` skill (its output is
described under "The active-notify self-approve hook" below),
`session-return-dismiss.sh` closes a session's banners when the person comes
back to it, `session-title.sh` names a session after the slash command it is
running, `session-permission-notify.sh` leaves a remote attention event when a
permission dialog opens (and raises one banner, for the dialog that asks to read
every canvas comment), `stage-rules-edit.sh` shows the stage rules status after an
edit of the user-scope `CLAUDE.md`, `stage-values-sessionstart.sh` hands an
unattended stage its pipeline values at session start,
`session-status-snapshot.sh` leaves each session's state and recent output in
the attention spool, `bg-reclaim-hook.sh` puts a CPU-time limit on the
background processes a session's Bash tool started,
`stage-foreground-wait-pretool.sh` refuses a long foreground Bash call of an
implementation lead, `process-kill-pretool.sh` refuses a command that ends
processes by name when it would reach processes of others, and
`stage-cache-keepalive.sh` wakes a waiting implementation lead so that its
prompt cache stays alive; the last ten have their
contracts in later sections of this file. `autopilot-status.tsx` is not a command hook at all but a plugin
module, listed under `"modules"`; its section is the last one. Of the twelve only
`session-permission-notify.sh` raises a session banner, and only for that one
dialog; its rules are in "The permission prompt seat" below, and the
rules from here to there are written for the two seats alone. The question form under
`question-form/` is a sub-mod: `autopilot-status.tsx` is the one entry listed
under `"modules"`, and its `register` hands `register(on, options)` on to the
form as well. The form raises no banner of its own and reaches seat 1 instead,
as the next section says.

`gate-pretool.sh` belongs to the unattended pipeline: a run installs it through
its own settings, never through `hooks.json`. `enforcement-surfaces.sh` beside
it is the classifier of the enforcement surfaces that hook refuses to edit
(project settings, transcripts, the rule catalog, instruction files). The hook
only picks a refusal message per class it returns, and the gate, the driver and
the screening tool classify a path with the same file, so they cannot disagree
with the hook. A hook copy whose directory lacks the classifier refuses every
edit, because a path it cannot classify is not one it may allow. Neither file
raises a banner.

## The hooks that raise a banner, and there are only three

| Hook | Event | Matcher | What it reads | Token |
|---|---|---|---|---|
| seat 1 | `PreToolUse` | literal `AskUserQuestion` | all of `.tool_input.questions[]` | `session-ask` |
| seat 2 | `Stop` | (none) | the marker line in `.last_assistant_message` | `session-turn` |
| the permission hook | `PermissionRequest` | (none) | `.tool_name`, and for `ArtifactComments` the top-level strings of `.tool_input` | `session-comment-read` |

The third is not a new seat. It is the permission hook that already leaves a
remote event for every dialog, and it raises a banner on one condition: the
dialog asks to read every canvas comment (`read_all_comments`). Any other
permission dialog raises none. "The permission prompt seat" below holds the
condition and the order of raising and removing. "The two seats" in this file
are seats 1 and 2.

Seat 1 has a second caller that is not a hook entry. The question form's mod
(`question-form/`) runs the same `session-ask-notify.sh` through `$.process.run`
when it opens a new form, with a stdin it builds in the `PreToolUse` shape —
`session_id`, `tool_name` set to `mcp__cc-cmds__question_form`, and
`tool_input.questions[]` holding each question's `header` and `question`. The
script reads `tool_name` only for the approval link below, which takes both tool
names; the body, the group and the gate are the ones written below. The mod sends no `agent_id`, because it registers its tool only in
the main session, and it does not register at all where a pipeline marker is set.

The form passes one argument besides that stdin: a JSON object with the form's
`form_id` and, for each question, its `id`, `header`, `question`, `kind`,
`conditional` (whether the question has a `when` clause) and the option labels.
The banner body and group never read it. The script reads it only to build the
attention attachment below, and a form with a missing or unparsable argument
still raises the same banner.

**Seat 1 also hands the attention funnel an attachment.** Before it fires, the
script writes one JSON file named `cc-attention-detail.*` under `TMPDIR` and
points `CC_NOTIFY_ATTENTION_DETAIL` at it; `cc_notify_fire` records the event in
the attention spool (`orchestrator/attention.sh`) with that attachment and
removes the file. The attachment carries `kind` (`auq` or `question-form`), the
joined `<header> — <question>` body, `actionable`, and a `reply` block — the
session id, the tool use id or form id, and each question's options — that a
remote answer needs. `actionable` is false when any question is a pipeline
approval question (`승인 <id> — …`), and for a form also when a question is not a
single choice or is conditional. The banner itself is unchanged by the
attachment: the terminal-notifier argv is the same with or without a spool.

**Seat 1 raises the seat's ask of a run's waiting items in the run's one
slot.** A run keeps every item it waits on a person for — an open approval,
keyed by its id, and a shift halt record, keyed `shift-halt-<record name>` — on
its waiting list `notify.run-wait`, and shows them in one banner, `answer-run`,
in the slot `cc-cmds-autopilot-<run id>-답`. An autopilot seat asks those items
in its own `AskUserQuestion` or question form; without a link the person would
see the run's banner and the seat's banner for the same decisions. So seat 1
links each question of the call on its own, any number of questions:
- an approval, when the question begins with the canonical prefix
  `승인 <id> — `, or else its `header` is an approval id (`<name>-<8 hex>`, at
  most 12 code points — the seat puts the id there for a visual approval's halt
  question with `halt-question.sh render --approval <id>`, and in the input
  `halt-question.sh form --approval <id>` builds for the question form), and the
  run's `watch.announced-approvals` or its waiting list holds that id;
- a shift halt record, when the question's `header` equals the first 12 code
  points of the name of exactly one record `halt/shift/<name>.md` of the run.
  An answer attachment `<name>.answer.md` is not a record. The records the
  watcher listed as waiting (`watch.announced-shift-halts`, or a
  `shift-halt-<name>` key on the waiting list) are matched first, across the
  runs; only when none of them matches are all of a run's records matched,
  because the seat can ask a record before the watcher lists it. Record names
  repeat from run to run and an answered attempt stays on disk, so matching
  every record first would find the one waiting now twice.

A question nothing links is skipped. The runs are those of the session index
(`${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session/<session id>`) that have
not ended (no `done` in the run directory), and the links must all fall in one
run. The call is an `AskUserQuestion` or the question
form's (`tool_name` `mcp__cc-cmds__question_form`, from the mod's stdin above);
the conditions are the same for both. The link is `cc_notify_wait_link` in
`orchestrator/notify-run.sh`, shared with the return hook below. When it holds
and the autopilot switch is on as well, seat 1 marks the linked items `물음` on
that run's waiting list (an item the watcher has not listed yet goes on it as
`물음`) and raises `approval-ask` instead of `session-ask`, with `RUN_DIR` and
`RUN_ID` naming the linked run for that one call (`cc_notify_wait_ask`):

| Field | `approval-ask` |
|---|---|
| Group | the run's waiting slot `cc-cmds-autopilot-<run id>-답`, so it replaces the run's banner |
| Sound | none when the run's slot already rang (the line carries no `-sound`), `default` otherwise — the slot's one ring mark `notify.rang/답` in the run directory decides |
| Click | this session's pane, like `session-ask` |
| Title | `cc-cmds · <run name> · 답하세요`, or `cc-cmds · 답하세요` with no run name |
| Body | the `session-ask` body above |
| Switch | the session switch, and seat 1 checks the autopilot switch before choosing it |
| Attention | `auq`, or `question-form` for a form, in the run's slot, with the attachment above |

The run's slot rings once until it is cleared: `answer-run` and `approval-ask`
share the mark, so the ask replaces a banner that already rang without a sound.
While an item is `물음` and none is waiting unasked, the run banner stays down
and the seat's banner holds the slot; an item that starts waiting meanwhile
raises the run banner again over it. Asking the same items again replaces the
seat's banner in the same slot. A call with no link raises `session-ask` as
before. The run name is the run's `notify.label`, which the gate writes; the
run's own banner carries it too, as `cc-cmds · <run name> · 답할 것이 생겼습니다`.

Seat 1 is structurally irreplaceable for `AskUserQuestion`: the hook fires at the
moment the dialog opens and it is the only event that carries the question text.
Two alternatives were measured and rejected — a permission notice arrives 6.03 s
late with a fixed message and no body, and an idle notice does not fire at all
while a dialog is on the screen. The question form needs no event for this: the
mod holds the questions itself at the moment it opens the pane.

The two seats cannot erase each other. `Stop` does not fire while a dialog is
open; it arrives after the person has answered and the turn has genuinely ended,
and the last message at that point carries no marker. The question form is
different: the turn that opens it ends at once while the form stays up, so a
seat-1 banner from the form and a seat-2 banner from that turn's marker can both
be waiting. Both land in the same session group, so the later one replaces the
earlier rather than stacking.

**Seat 1's body is split by question count.** One observed payload carried three
questions, every `header` was ten characters or fewer, and the first `question`
was 120. The body is cut, so carrying only the first question would leave no
trace that the others exist.

| Count | Body |
|---|---|
| 1 | `<header> — <question>` |
| 2 or more | `질문 N건 — <header1> · <header2> · …` — the `question` text is dropped |
| 0 | `답을 기다리는 질문이 있습니다` |

## The marker syntax — this file is the canonical copy

Seat 2 fires on a line the model writes. The syntax is exactly this:

```
**cc-cmds 차례 넘김**: <한 줄 이유>
```

It is anchored at the **start of the last non-empty line** of the assistant's
message. Six false-positive shapes fall out of that definition without needing
rules of their own — no marker, a marker inside a `> ` quote, a marker on a `- `
bullet, an indented marker, a marker inside a fenced block (the closing fence is
then the last non-empty line), and a marker spliced into the middle of a line.
A marker followed by one or more blank lines **does** fire, which also follows
from the definition; implementing the opposite loses a large share of the true
positives and loses them silently.

**Three copies of this string exist and one of them cannot be linted.** The
canonical copy is the block above. The hook script `session-turn-notify.sh`
carries an anchor string that is a copy of it. The third copy is the line a user
puts into their own global `CLAUDE.md`, which is what actually causes a model to
write the marker at all — nothing in this repo writes that file, so if the
canonical copy is ever edited the user has to be told again. One character of
drift in any copy makes seat 2 permanently silent, and that silence is
indistinguishable from nobody having marked a turn. The question form's banner
does not depend on this string: it is raised through seat 1 when the form opens,
so drift here silences seat 2 alone.

## The firing gate

Written as a firing predicate, not as a suppression:

```
.agent_id is absent      AND      cc_caller_is_router is true
```

| Conjunct | What it separates | Why it is needed |
|---|---|---|
| `.agent_id` absent | subagent vs. main thread | only an unspawned seat may raise a banner |
| `cc_caller_is_router` true | router session vs. stage session | the unattended run raises its own banners |

The two do different jobs, so neither can stand in for the other and dropping
either lets one of the two cases through. Stating the pair as a suppression
inverts the first conjunct, after which a subagent is not filtered at all.

`agent_id` is present **only inside a subagent**. The gate reads it and not
`agent_type`, and the schema says so in as many words: *Use this field (not
agent_type) to distinguish subagent calls from main-thread calls.* `agent_type`
is also present on a main thread started with `--agent`, so gating on it kills
both seats in an ordinary session with a person in front of it — and it fails in
the direction where no banner appears, which cannot be told apart from an absent
marker.

## Where the banner text comes from

**The body comes only from what the harness handed over.** Seat 1 reads
`.tool_input.questions[]` out of the `PreToolUse` payload — for the question
form, the payload the mod built from the tool input the harness handed it;
seat 2 reads `.last_assistant_message` out of the `Stop` payload. Neither re-reads the
conversation to reconstruct it — there is no path in either seat that opens a
transcript file. **The only change that can break this property is adding a
transcript fallback**, and it is named here so that a later finding about how
often the message field is absent does not become a reason to add one. That
fallback also re-fires markers that already fired, because a turn whose last
message has no text block makes the walk pick up the message before it.

**The session title in the title line comes only from the current title file
the session title hook writes.** Both seats read
`${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session-title-now/<session_id>`
through `cc_notify_session_title_read` in `notify-run.sh`, after every gate, and
the title table then reads `cc-cmds · <title> · 답하세요` and
`cc-cmds · <title> · 차례가 넘어왔습니다`, the title cut to 24 display columns
with the hook's own `cw`/`cut` definitions so the action at the end survives.
This value does not open a transcript either. When the file is missing,
unreadable, has a different first line or an empty second line, or when the id,
`jq` or the state root is missing, the title line is today's wording. Neither
the seats nor the emitter read the title switch `CC_CMDS_SESSION_TITLE`: a file
written before that switch was set is still read.

## The eight rules the scripts are written against

1. **Every path exits 0.** A `Stop` hook that exits 2 stops the turn from ending;
   a banner hook that dies with 2 puts the session in a loop.
2. **Not one byte on stdout.** A hook's stdout is the harness's control channel.
3. **Not one byte on stderr either.** A non-zero exit plus stderr leaves a line
   in the interactive transcript, and a user who switched the banners OFF
   receiving an error line in their place is the worst shape this can take.
4. **`set -uo pipefail`, never `-e`, and the reason goes in the script header.**
   The two sibling hooks in this directory disagree, and the one that sorts first
   alphabetically is the dangerous one to copy.
5. **No status-answering predicate is called bare.** There are two of them —
   `cc_notify_session_enabled`, which says 1 to the user who switched the banners
   off, and `cc_caller_is_router`, which says 1 in a stage session. For both, a
   normal false is status 1, so under `-e` the hook dies exactly for the person
   or the environment that produced that false. Rule 4 prevents it and the `if !`
   wrapping handles it; **both** calls are wrapped, because wrapping only the
   kill switch leaves the failure reachable from a stage session alone, where
   every general-session test stays green and the break costs one unattended
   night to observe.
6. **An empty session id does nothing and exits 0.** An empty id makes every
   session share one group string, and the prefix is still correct, so no
   negative assertion downstream can catch it. The hook is the only place it can
   be caught.
7. **The gate reads `agent_id`, not `agent_type`** — see the firing gate above.
   The reason is repeated in each script header, because without it the next
   reader concludes that reading both fields is safer.
8. **A missing `jq` exits 0, silently.** Both seats parse JSON on stdin, so `jq`
   is a hard runtime dependency, and the PATH a hook process inherits is not a
   value this design measured. Without the guard the shell writes
   `command not found` to stderr and rule 3 breaks for users who never switched
   anything off. The sibling hook's two-line defence is transplanted unchanged:
   prepend the Homebrew paths, then `command -v jq >/dev/null 2>&1 || exit 0`.

**The scripts source the emitter rather than calling the notifier.** The title,
the group and the firing line all live in
`../orchestrator/notify-run.sh`, and keeping the firing line shared is what keeps
`-execute` on every banner this tree raises — a firing point that assembles its
own argv is how that argument was dropped once already. Its value is what
`notify-focus.sh exec-arg` built: `:`, or
`/bin/bash '<handler>' focus '<socket>' '<pid>' '<pane>'`. When no value can be
built it falls back to `:`, and there is no path that drops `-execute`. A hook
inherits the session's `TMUX`/`TMUX_PANE`, so its banner's click selects the
pane the session runs in and its iTerm2 tab and session. Bringing that window
forward, and reaching it on another Space, happens only when the click's helper
raised it; that needs the notifier app in System Settings → Privacy & Security
→ Accessibility, a Swift compiler (Command Line Tools or Xcode), and a window
that answers the Accessibility API in time. With that grant, when iTerm2 hands
the key window back to the window the person left within a few seconds of the
switch, the click sets the target window as the key window again. The grant is
the app's, so it applies to the click command of every banner the notifier
raises, not only to the ones these hooks raise.

**Building the value also starts a background resolution for that pane.**
`exec-arg` detaches a `prime` that finds the iTerm2 window holding the pane and
caches it, so a click a minute later goes straight there instead of walking
every window. The prime is detached the same way the click is, it writes only
under the per-user cache directory
(`$(getconf DARWIN_USER_CACHE_DIR)cc-cmds/notify-focus`), and it never raises a
banner — the hook's five-second budget is not spent on it. It asks iTerm2
nothing unless Apple events to iTerm2 are already allowed, so it cannot bring
up a permission prompt. A hook whose session switch is off starts none, because
the emitter checks the switch before it builds the value.

**Thirty-four `hooks.json` entries pin `"timeout": 5`: the two seats' entries, the
return hook's three** (`UserPromptSubmit`, `PostToolUse` with the matcher
`AskUserQuestion`, and `Stop`), **the session title hook's
`UserPromptSubmit` entry, the permission prompt seat's nine, the session
status snapshot hook's seven, the session adopt hook's two (`UserPromptSubmit`
and `Stop`), and one each for the stage read batch hook, the witness-write
`PreToolUse` hook, the remote reply `PreToolUse` and `PostToolUse` hooks, the
stage values hook, the test-gate full-run hook, the host queue hook and the
stage foreground wait hook (`stage-foreground-wait-pretool.sh`), and the
background task reclaim hook's two (`UserPromptSubmit` and `PostToolBatch`)**. Of
the five `Bash` entries under `PreToolUse`, the active-notify one has no
timeout, the test-gate full-run, host queue and stage foreground wait ones
have 5, and the process kill one has 10; the
`Edit|Write|MultiEdit` entry and the status line `SessionStart` entry have 10,
and the reclaim hook's `Stop` entry and the stage cache keepalive hook's run
with `"asyncRewake": true` and `"timeout": 86400` and `600`, so "every entry"
would be wrong. All of these events block, and the default is long, so an emitter that
stalls for any reason would stall the session with it. Nothing in the design
depends on the number: the measured worst case for a hook body is 84 ms
synchronous and 23 ms detached, and a stubbed notifier measured 62.6 ms — five
seconds is two orders of magnitude of headroom either way.

**Seat 1 is a sibling entry under `PreToolUse`, seat 2 is an entry under the
top-level `Stop` key.** The existing `Bash` entry is left alone and the matchers
are not merged into `"Bash|AskUserQuestion"`: merging would make the sibling
hook's `non-Bash matcher slip → noop` line a permanently active path instead of
the defence it is. Putting the `Stop` entry into the `PreToolUse` array instead
of its own key is a silent failure — the harness passes it over on a matcher miss
and seat 2 simply never runs.

**The return hook adds three entries.** A new top-level `UserPromptSubmit` key
(the session title hook's entry is a sibling in that same array, after this
one, with no matcher); a
sibling entry under `PostToolUse` with the matcher `AskUserQuestion`, not merged
into the `Edit|Write|MultiEdit` entry; and a sibling entry under `Stop`, leaving
seat 2's entry byte for byte as it was. The `PostToolUse` entry has to keep its
matcher: without it every tool call of the session would reach the hook. The
script checks `.tool_name` itself as well, so a lost matcher or an entry placed
in the wrong array still closes nothing on an ordinary tool call — that would
turn "the person came back" into "the session did anything".

## Switching the banners off

The session seats have their own switch, independent of the unattended pipeline's
`CC_CMDS_AUTOPILOT_NOTIFY`. Wanting one of the two kinds of banner without the
other is a real state and one variable cannot express it. The value grammar is
the same for both — `0`, `off`, `false` and `no` switch them off, case
insensitively, and an unrecognized value reads as ON.

- 「이 머신의 일반 세션 배너를 끄시려면 세션을 띄우기 전에 `CC_CMDS_SESSION_NOTIFY=0` 을 걸어 주세요 — `off`·`false`·`no` 도 대소문자 구분 없이 같게 읽습니다.」

Closing the banners on return has a third switch of its own, with the same
grammar. Switching it off stops both the record the `Stop` entry keeps and the
closing; the banners themselves still appear.

- 「이 머신에서 귀환 때 배너 닫기를 끄시려면 세션을 띄우기 전에 `CC_CMDS_SESSION_DISMISS=0` 을 걸어 주세요 — `off`·`false`·`no` 도 대소문자 구분 없이 같게 읽습니다.」

**A typo in that value is silent, on purpose.** The unattended switch warns on an
unrecognized value; the session switch cannot, because the warning goes to stderr
and rule 3 forbids it, and because the once-guard that keeps that warning to one
line per run is a file under the run directory, which a session does not have.
The cost is real and reaches the user: `CC_CMDS_SESSION_NOTIFY=flase` leaves the
banners on while the person believes they are off. The opposite polarity was
rejected because a typo would then remove the banners silently, which is the
worse of the two silences.

## Joining a derived session to its run

`session-adopt.sh`, under `UserPromptSubmit` and `Stop`, and the turn hook and
the approval question link before they read the session index, call
`cc_session_adopt` (`orchestrator/session-adopt.sh`). A session whose
transcript carries a top-level `forkedFrom` in its first 200 lines — a fork, or
a copy into another account's configuration home — is joined to every run whose
`session-lineage` holds one of its parents: its id is appended to that lineage,
the run id to `session/<sid>`, and its transcript path is recorded as
`<run dir>/session-transcript/<sid>`, which the gate reads when the session's
transcript is not in its own configuration home. A session with a
`subprocess` derived row, a stage, a shift, a segment session and a boot-time
re-entry are never joined. The verdict is kept as `session-adopt/<sid>` under
the state root's `cc-cmds` directory, and a session with a marker is not
judged again; the reaper removes an `adopted` marker once every run it names is
gone and any other marker after a day.

The switch has the same grammar as the banner switches:

- 「이 머신에서 파생 세션을 런에 잇는 동작을 끄시려면 세션을 띄우기 전에 `CC_CMDS_SESSION_ADOPT=0` 을 걸어 주세요 — `off`·`false`·`no` 도 대소문자 구분 없이 같게 읽습니다.」

To undo a wrong join, start the session with the switch off, then remove the
session id from four places under `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds`:

1. its line in `run/<rid>/session-lineage`;
2. the line `<rid>` in `session/<sid>`;
3. `run/<rid>/session-transcript/<sid>`;
4. the marker `session-adopt/<sid>`.

A session whose marker is gone is judged again at its next hook, so keep the
switch off until the cause of the wrong join is fixed.

## Reach

These hooks run only in a session that loaded this plugin, and this plugin is
loaded with `--plugin-dir` rather than from a marketplace install. The flag is
added by shell functions that are **not in this repo**, so the reach is "sessions
started on this machine through those functions" and the file that draws that
boundary is outside version control. The checkable form of the boundary is: do
those shell function definitions still carry `--plugin-dir`?

Where the reach does not extend, the seats do not exist, and their absence shows
up on no screen at all. This design does not guarantee that a banner appears. It
guarantees that a banner never blocks anything.

## The active-notify self-approve hook

`active-notify-pretool.sh` is a `PreToolUse` hook on the Bash tool. It answers
two kinds of command and leaves every other command to the default permission
gate.

- **The permission-test bypass** (`terminal-notifier … -group
  'cc-cmds-active-notify'` with no dispatcher call) is allowed with a
  session-persistent rule, `applyPermissionRules`, and is not rewritten. It
  goes past the dispatcher, so it leaves no attention event.
- **A dispatcher call** (`active-notify/scripts/notify.sh` `arm`, `fire-now` or
  `cancel`) is allowed with `permissionDecision: "allow"` on every call and no
  permission rule. A `PreToolUse` hook runs before every tool call, so no rule
  is needed to keep the dialog away, and a rule matching `notify.sh` would also
  match the `fire-now` calls this hook has to see.

**The seat prefix.** A `fire-now` call gets
`CC_CMDS_ACTIVE_NOTIFY_SEAT_TICKET=<name> ` in front of the command. When the
payload's `agent_id` is empty (the main session) `<name>` is a one-shot ticket:
32 lowercase hex characters naming a file the hook writes under
`$HOME/.local/state/cc-cmds/active-notify-seat/`, holding the issue time in
epoch seconds. The directory is made with `umask 077` when missing, and each
issue removes the files in it older than ten minutes. The dispatcher claims the
file by renaming it, removes it, and treats the call as the seat only when the
ticket is at most 60 seconds old; only such a call, from the router seat, leaves
a remote attention event. With an `agent_id` (a spawned agent or in-process
teammate) the value is empty and no ticket is written. The hook's assignment
comes first, so an inherited value is overridden, and a value the model wrote
later in the command names no live ticket.

**The session id prefix.** With `CC_CMDS_NOTIFY_INJECT_SID=1` every dispatcher
call also gets `CLAUDE_CODE_SESSION_ID=<session_id> `, after the seat prefix.

**When no prefix is attached.** Prefixes go in front of the command with its
leading whitespace removed, and only when the command starts with a simple
command that can take an assignment: its first word starts with a letter, a
digit or one of `_ . / ~ - " ' $`, is not a shell reserved word, holds none of
`( ) { } ; & | < >`, and is not followed by `(`. The rewritten command is then
parsed, not run, by the shell `$SHELL` names (`zsh -f -n -c`, or `bash -n -c`
with an empty `BASH_ENV`); an empty, missing or other shell counts as a failed
check. A command that fails either test is allowed unchanged, with no prefix
of either kind, and a ticket issued for it is removed. That fire still raises
its local banner and leaves no remote event.

**What is rewritten.** When a prefix is attached, `updatedInput` is the whole
`tool_input` with only `command` replaced, so `description` and `timeout`
survive. With no prefix there is no `updatedInput`.

## The witness write hook

`witness-write-pretool.sh` is a `PreToolUse` hook on the Write tool. An
agent-team member writes its round's witness to a draft name with the Write
tool and its progress checkpoints under `partial/`, then publishes the draft
with one helper call. Outside a pipeline run each of those Writes would raise a
permission dialog in the middle of a member's round; this hook answers them with
`permissionDecision: "allow"` and leaves every other Write to the default
permission gate. It prints nothing for a Write it does not recognise and never
exits 2, so it allows calls and never blocks one.

A Write is allowed only when all of these hold:

- `CC_PIPELINE_RUN_DIR` is unset, and `XDG_STATE_HOME`, when set, is absolute.
- `file_path` is absolute and has no `..` component.
- Its parent, resolved to the physical path, is a witness directory
  `<root>/cc-team-witness-<id>` or that directory's `partial`, where `<root>` is
  `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/design` resolved the same way.
- The leaf is a draft `.{role}.{round}.<16 hex>` in the witness directory, or a
  checkpoint `{role}.{round}.seq-<n>.<16 hex>.md` in `partial`, with role and
  round tokens in `A-Za-z0-9_-`.
- Neither the witness directory nor `partial`, as written, is a symbolic link;
  the leaf is not one, and an existing leaf is a regular file with link count 1.

The role brief `prompt/{role-slug}.md`, the published witness itself and any
other name get no decision.

**Why it is silent inside a run.** In a pipeline session the gate decides every
act and its witness root is the run directory, not `<root>`; a second decision
here would sit beside the gate's. The hook therefore gives no decision whenever
`CC_PIPELINE_RUN_DIR` is set.

**Where it does not stand.** The review seat promotion runner starts its
sessions with settings whose `enabledPlugins` turns every account plugin off and
keeps only its own `--plugin-dir` copy with its own witness hook, so this hook
does not run there.

## The test-gate full-run hook

`test-gate-full-pretool.sh` is a second `PreToolUse` entry with the matcher
`Bash`. It asks a person before a command runs the whole test-gate suite, which
`scripts/test-gate.sh --full` runs serially for hours.

**What it reads.** The command in `tool_input.command` is split into words on
whitespace and on `( ) { } ; & | < >` — the same boundaries the active-notify
hook uses for a command's first word — plus the backtick, with quote characters
removed. When a word ending in `test-gate.sh` is later followed by the word
`--full`, the hook prints one line,
`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"전량 test-gate 는 직렬로 수 시간 걸립니다 — 사람 승인이 필요합니다"}}`;
otherwise it prints nothing. So
`make check GATE_SUITE_CMD='bash scripts/test-gate.sh --full'`,
`(bash scripts/test-gate.sh --full)` and a command substitution ask, and
`grep -n -- '--full' scripts/test-gate.sh` does not.

**What it does not see.** A script path or `--full` hidden behind a variable or
a glob, or a copy of the script under another name, is not caught: the hook
asks about the plain spelling of a full run, it does not stop a call written to
go around it. A commit message or heredoc that carries the two words in that
order, or a `--full` belonging to a command after a pipe, also asks; that false
ask is accepted.

**In an unattended stage.** When `CC_PIPELINE_RUN_ID` is set the hook prints
nothing and exits 0 before reading the command. There test-gate refuses
`--full` itself with exit 2, and an `ask` that no person answers would only
stop the stage. A missing `jq` or an unreadable `tool_input.command` also
prints nothing; every path exits 0. `scripts/test-test-gate-full-pretool-hook.sh`
checks the cases.

## The host queue hook

`hostq-pretool.sh` is a third `PreToolUse` entry with the matcher `Bash`. It
keeps the test and build runs of an interactive session in the host queue
(`plugins/cc-cmds/hostq/`), which admits every test and build run of this host
by weight.

**What it reads.** `tool_input.command`, `tool_input.run_in_background`,
`tool_input.timeout`, `cwd` and `agent_id`. The command is split into pieces
and each piece is classified by `hostq/classify.sh`, with the repository's
`.cc-hostq` read from the git top level of `cwd`. A piece that starts with
`.../hostq/hostq.sh run` is wrapped; so is a gate `exec` piece whose argv after
`--` is queued, since the gate puts that argv in the queue itself.

**What it decides.**

- A queued piece that is not wrapped is denied. The reason carries the whole
  command with that piece replaced in place by
  `bash "<plugin root>/hostq/hostq.sh" run -- <piece>`: leading `VAR=value`
  assignments, shell keywords (`do`, `if`, `!`, `time` and the like), `command`
  and `exec` stay in front of `bash`, and connectors, a leading `cd` piece and
  redirections stay where they were. The name of each assignment left in front
  goes into the wrapper, so `FOO=1 npm test` becomes
  `FOO=1 bash "<plugin root>/hostq/hostq.sh" run --front FOO -- npm test`: the
  queue sees only the words after `--`, and a run with a variable it cannot
  hand on has to stay on this host. A piece found inside a `bash -c` string
  is wrapped as the whole `bash -c ...` text. The reason asks for
  `run_in_background` true and `timeout` 7200000, or, in a subagent's call
  (`agent_id` present), for `timeout` 600000. When every queued piece is a
  short run (below), a call that is not a subagent's is told instead that a
  foreground call will do.
- A wrapped piece with an assignment in front that no `--front` names is
  denied, with the missing `--front <name>` put in right after `run`. The
  assignments of an `env` in front count too. A command with both this and an
  unwrapped piece gets one corrected command for all of it. Any engine whose
  file knows `--front` is held to this, whatever its path, and the corrected
  command keeps the path as called. An engine the hook cannot find from the
  command is let through: a path with a shell variable, a relative path after a
  `cd` that cannot be followed or behind `env -C`, and a file that is not there.
- A gate `exec` or `act` of a queued argv with an assignment in front of the
  gate is denied; the reason names every variable and says to write
  `env <name>=<value> ... <command>` after `--`. When one of the names looks
  like it holds a secret (the patterns of `spot.sh`: `TOKEN`, `SECRET`, `KEY`
  and the like), the reason says instead to call the queue directly, without the
  gate, with the assignments in front and one `--front` each. The values are
  never printed; a command that also has a piece to correct gets no corrected
  command until the gate call is changed. `CC_PIPELINE_*` and `CC_CMDS_*` are
  the gate's own and are left alone. A gate call whose argv is not queued is not
  looked at, nor is an `act --kind clause-exec`, which the gate does not queue.
  An `act` is not held to the background and `timeout` values below.
- The queue's own `CC_HOSTQ_*` and `HOSTQ_*` count in none of these cases. All
  of the denials above hold for a subagent's call as well.
- When every queued piece is wrapped and the call is not a subagent's, a call
  whose `run_in_background` is not true or whose `timeout` is not 7200000 is
  denied with both values in the reason. The queue waits without a limit, and
  the Bash tool stops a foreground call after 10 minutes and a background call
  at its `timeout`. A subagent's call is not held to this: it must have its
  result in the same turn, and a call that waits and runs past its 10-minute
  limit may be stopped. Nor is a call whose queued pieces are all short runs.
- Anything else prints nothing.

**Short runs.** A command whose last five recorded runs have a median under 10
seconds is a short run: the queue admits it as a light run and it seldom waits
long. The hook asks the engine about each queued piece (`hostq.sh short`, with
the piece's own options and argv) and takes every answer but 0 as no. The
answer depends on the directory, so it is asked in `cwd` moved by the plain
`cd <directory>` pieces before the piece. A `cd` of another form (`cd -`, an
option, a directory that is not there, `pushd`), or one joined by anything but
`&&`, `;` or a newline, makes the piece not short. A gate `exec` piece is never
short.

**`hook.log`.** A key missing from `tool_input` skips only that key's check and
leaves a line naming the key; a command that cannot be split (an unclosed
quote) is let through with a line. The file lives in the queue store
(`CC_HOSTQ_DIR`, else `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/host-queue`),
is written only when that directory already exists, and is renamed to
`hook.log.1` once it passes 1 MiB.

**In an unattended stage.** When `CC_PIPELINE_RUN_ID` is set the hook prints
nothing and exits 0 before reading the command: there the gate wraps a queued
`exec` or `act` argv itself. A missing `jq` or classifier also prints nothing;
every path exits 0. `scripts/test-host-queue.sh` checks the cases.

## The return hook

`session-return-dismiss.sh` closes the banners a session raised once the person
is back in that session: its slot under `cc-cmds-session-<sid>` and every
`active-notify` banner it raised. It raises nothing, and it calls no notifier
itself — a detached job clears the session slot through `cc_notify_clear
session-ask` first and then runs `notify.sh dismiss <sid>`, which reads
`terminal-notifier -list ALL` once and removes the rows whose group is
`cc-cmds-active-notify-<sid>` or starts with `cc-cmds-active-notify-<sid>@`.
Before that, when the attention spool root exists, `dismiss` leaves the pair of
handled markers for that session's active-notify events — the exact slot and
the `@` prefix, cause `return` — on any host and with or without
terminal-notifier.
The session id is the payload's `.session_id`, the same value the firing side
puts in the group. The session slot is cleared first so that a question raised
right after an answer has the shortest possible window to be erased by a late
clear.

**An answer to linked waiting items also takes them off the run's list.** On a
`PostToolUse` answer the hook computes seat 1's link (`cc_notify_wait_link`)
from the same payload. When it holds, the same detached job runs
`cc_notify_wait_return <key>…` with `RUN_DIR` and `RUN_ID` naming that run: the
linked items leave the waiting list. When one of them was `물음` and nothing is
left, the run's slot is cleared — a handled marker with cause `return` on it,
and `terminal-notifier -remove` of its group; when an item is still waiting, the
seat's banner is closed as a return and the run banner goes up again in the
same slot with a sound. The gate still takes an approval off the list when it
closes, and the watcher's pass drops a shift halt record once it is answered;
taking a key already gone changes nothing. A `UserPromptSubmit` return has no
question and changes no run's list.

**A delivered question form answer takes its items off the list too.** The
question form's answer arrives as a submitted message, not as a tool result, so
no `PostToolUse` hook fires for it. Instead the mod's `deliver`, once the engine
took the answer bundle (`제출` or `취소` alike, never a dropped one), runs this
script through `$.process.run` with a `PostToolUse`-shaped stdin that `returnCall`
in `question-form/banner.ts` builds: `session_id`, `tool_name` set to
`mcp__cc-cmds__question_form` and `tool_input.questions[]` with each question's
`header` and `question`. With that tool name the script takes the linked items
off the run's list only, by the same link and the same detached job; it leaves
the session slot and active-notify alone, because the answer message's own
`UserPromptSubmit` return closes those. The mod makes the call whatever the
number of questions, and the link decides.

**What counts as a return.** Two events close: answering an `AskUserQuestion`
(`PostToolUse`, always a return) and submitting a message (`UserPromptSubmit`,
after the classifier below). A delivered question form answer changes the run's
waiting list alone, as the paragraph above says. `Stop` closes nothing; it only keeps the record the
classifier reads. A permission prompt answer is not a return — no hook event can
tell it apart from an ordinary tool call.

**The classifier, in this order.** A `UserPromptSubmit` also fires when no person
is there, and its payload carries no field that tells the two apart.

1. **A recorded scheduled task is not a return.** If the prompt is byte for byte
   one of the texts the last `Stop` recorded, or a recorded text ends in the
   truncation mark (`… [+N chars]` or `... [+N chars]`) and the prompt starts
   with its head, a `/loop` repeat or a `ScheduleWakeup` wake-up is arriving.
2. **A prompt whose first line is the remote-input line is not a return.** The
   line is `[cc-cmds 원격 입력] 발신=<sender>` with the sender grammar the remote
   reply seam accepts, and it is the whole first line (no leading space). The
   remote reply mode submitted an instruction someone sent from elsewhere; nobody
   came back to this session.
3. **A prompt that opens with an XML-shaped element is not a return.** Leading
   whitespace is allowed; the pattern is tested with `[[ =~ ]]` on the whole
   prompt, so `^` binds to the very start and a tag on the second line does not
   count. A background agent's `<task-notification>` arrives in this form.
   `<pasted_content …>` is the exception and is a return, because it is the
   wrapper around text the person pasted.
4. **Everything else is a return**, including a message typed while the model is
   still working. No time window is used.

The scheduled-task check comes before the envelope check, so a scheduled text
that itself starts with `<` is still recognised as a scheduled task.

**The state file and its life.** `${TMPDIR:-/tmp}/cc-cmds-session-return/<sid>.crons`,
the sid sanitised by the same expression as `notify.sh` uses, in a sibling of
the `active-notify` flag directory rather than inside it. It holds one compact
JSON array, `[.session_crons[]?.prompt | strings]`, because a scheduled text may
contain newlines. Every `Stop` that carries `session_crons` rewrites it whole
(`umask 077`, a `mktemp` sibling, `mv -f`), and an empty array removes it. A
`Stop` without the key leaves it alone: the key is documented as present when
the task registry is reachable, so its absence means "could not read", not
"nothing pending". The reader never writes it. A session that ends with a task
still pending leaves one small file behind, read only by that sid.

**Why there is no `agent_id` gate.** A successful `PostToolUse(AskUserQuestion)`
means a person answered, whoever asked; a subagent's tool events carry the
parent's `session_id`, and `UserPromptSubmit` has no subagent form. The seats'
gate exists because only the main thread may raise a banner; closing on a
person's answer has no such reason. The other gates are kept, in this order:
`jq`, sourcing the emitter, the switch below, `cc_caller_is_router`, and a
non-empty session id. A stage session therefore neither records nor closes.

**The misses it accepts.** Each fails in the direction where a banner stays up:

- A question closed with Esc raises no hook event, so its banner stays until the
  person's next message or answer.
- A return that only runs a local slash command such as `/context` raises no
  `UserPromptSubmit` and closes nothing. A slash command that invokes a skill
  does, and closes like any message.
- Typing a message byte for byte equal to a pending scheduled task's text closes
  nothing; the two payloads are identical.
- Typed text that opens with markup (`<div>…`, `<br/>`) reads as an envelope and
  closes nothing. Missing a machine envelope would close banners nobody saw, so
  the broad rule was chosen.

Apart from that marker pair, it touches nothing else: no `active-notify` flag or lock, no `cc-cmds-autopilot-*`
banner, no banner without a group, and not the permission-test bypass banner
under the global `cc-cmds-active-notify`. Banners raised before the upgrade —
under that global group, or without a group — are not reached either and stay
until removed by hand. Of the eight rules above, every one but the seventh
applies to it unchanged, and rule 5 covers its own switch the same way.

## The session title hook

`session-title.sh` names a session after the slash command it is running. It
is the second entry of the `UserPromptSubmit` array, a sibling after the return
hook's, with no matcher and `"timeout": 5`; `SessionStart` is not used, because
a session is not named when it starts. It raises no banner, sources nothing
from `../orchestrator/`, and reads no `CC_PIPELINE_*` variable,
`.transcript_path` or `.agent_type`.

**What it emits.** On the one path that titles the session it writes exactly
one line to stdout,
`{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"…"}}`,
and nothing on any other path. The harness stores that title where `/rename`
stores a name, so it shows in the `cc -r` picker, the prompt box and the
terminal title. The title is `<label>·<summary>`:

- The label is the command name without its namespace: `/cc-cmds:review 1085`
  gives `review`. Only the first line of the prompt is read, and it must start
  with `/`. A namespaced name always counts; a bare name counts only when it
  resolves in one of five places — the plugin's `skills/<name>/SKILL.md`, the
  configuration home's `skills/<name>/SKILL.md` or `commands/<name>.md`, or the
  same two under `<cwd>/.claude/`, `<cwd>` being the payload's `.cwd`. A plain prompt, a pasted path
  and a built-in command are not titled.
- The summary is built from the arguments: quoted arguments stay one piece and
  lose their quotes, `--flag value` and `--flag=value` are dropped, a
  pull or issue URL becomes `#N`, a path or `.md` file becomes its base name
  without `.md`, a `YYYYMMDD-<8 hex>` run id becomes the hex part, and a leading
  bare number becomes `#N`. `/cc-cmds:review 1085` gives `review·#1085`; with
  no summary the title is the label alone.
- **The width is 38 display cells**, measured and cut inside the one `jq`
  program by the same `cw`/`cut` definitions the banner emitter carries (a test
  compares the copies byte for byte). A label wider than 38 is cut alone.
- **Normalisation follows the harness's.** C0 and C1 controls, the line and
  paragraph separators, every Unicode 17.0 `Cf` code point and the spaces
  JavaScript `trim` removes are compared by code point, so the hook's idea of
  "the same title" is the one the harness applies when it stores it.

**It never overwrites a name a person gave.** The harness does not protect a
`/rename` name from a hook title, and the payload carries no field saying who
set the current title. So the hook remembers what it emitted, per session, and
acts only when the current `.session_title` is empty or one of its own — equal
to a remembered title, or one with the harness's uniqueness suffix
`-<adjective>-<noun>[-N]` (lowercase only). The first time it sees a title it
did not emit, it marks the session released and never titles that session
again. After `/clear` — a new session id carrying the old title — the title is
adopted when it is the last title another session's file recorded. The same
title again, with or without that suffix, is not emitted: the harness skips
the first itself, and the second may come back without the suffix after a
resume.

**The ownership state file.**
`${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session-title/<sid>`, the sid
accepted only when it matches `^[A-Za-z0-9-]+$`. Line 1 is the schema line
`cc-session-title v1`; the rest is either up to the four newest titles, oldest
first, or the single line `!released`. It is written through a `mktemp`
sibling and `mv -f`. A title that could not be remembered is not emitted,
because next time it would read as a person's name and stop that session's
titling for good. The directory holds this one format only, because the
`/clear` lookup reads every file in it.

**The current title file.**
`${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session-title-now/<sid>` holds
the session's title as it stands, whoever set it: two lines, the schema line
`cc-session-title-now v1` and the title. Every prompt that gets past the
session id check sets it once, before the stdout line — on a plain prompt, on
a released session, on someone else's title, on a repeat, on a failed state
write and on an emitted title alike. The value is the emitted title, or else
`.session_title` with each run of control characters turned into one space. A
different value is written through a `mktemp` sibling and `mv -f`; an empty
value removes the file; an equal value leaves it alone, mtime and all. A
failure here changes neither the output nor the ownership state. It lives in
its own directory so that the ownership directory keeps one format.

What a reader of that file must do:

- Read it and nothing else: take line 1 as the schema check and line 2 as the
  title, without trimming. Never fall back to the transcript.
- Do not read the switch below. A file written before the switch was set stays
  where it is and is still read; switching the hook off stops the updates, not
  the file.
- Never write it.

**Old files go after 30 days.** When a call wrote or removed a file in either
directory, it then runs `find <dir> -type f -mtime +30 -exec rm -f {} +` over
both directories; a call that wrote nothing sweeps nothing. Reverting the
plugin removes the hook that sweeps, so whatever is in
`~/.local/state/cc-cmds/session-title/` and
`~/.local/state/cc-cmds/session-title-now/` (or the same two under
`$XDG_STATE_HOME/cc-cmds/`) is left behind until removed by hand.

**Which of the eight rules apply.** Five apply as written: every path exits 0
(rule 1; exit 2 on this event blocks the prompt), nothing reaches stderr
(rule 3), `set -uo pipefail` and never `-e` with the reason in the script
header (rule 4), the subagent gate reads `agent_id` and not `agent_type`
(rule 7; this event's payload carries no `agent_id` today, so the branch is a
defence), and a missing `jq` exits 0 silently after the same Homebrew PATH
prepend (rule 8). **Rule 2 does not apply**: this hook answers through stdout,
so it writes the one JSON object there on the titling path. A
`UserPromptSubmit` hook's plain stdout is added to the model's context, so no
diagnostic is ever written there.

**There is no pipeline-marker check, on purpose.** Unattended stage sessions
get their titles by the same rules. Copying the stage check of a sibling hook
here would make stage titles disappear without a sound.

**Switching it off.** The value grammar is the one the banner switches use, and
an off value exits before stdin is read, so neither file is written or removed.

- 「세션 제목 훅을 끄시려면 세션을 띄우기 전에 `CC_CMDS_SESSION_TITLE=0` 을 걸어 주세요 — `off`·`false`·`no` 도 대소문자 구분 없이 같게 읽습니다.」

**Where the title shows.** A user-defined title, whoever set it, is used by the
`cc -r` picker and its search, the prompt box and the terminal title. The
terminal title gets a two-cell status glyph in front (`✳ <title>` inside tmux
while the harness keeps a static glyph there, a spinning one otherwise; two
cells either way) and becomes the tmux `pane_title`. With
`terminalTitleFromRename: false` in the settings, or
`CLAUDE_CODE_DISABLE_TERMINAL_TITLE` in the environment, it does not reach the
terminal title at all. The tmux status line is drawn by tmux outside the Claude
Code screen, so it stays visible while an `AskUserQuestion` dialog covers the
prompt box. The recommended `~/.tmux.conf` block widens the title to 40 cells
and, if wanted, mirrors it to the outer terminal's tab and window title:

```tmux
set -g status-right-length 60
set -g status-right '#{?window_bigger,[#{window_offset_x}#,#{window_offset_y}] ,}"#{=40:pane_title}" %H:%M %d-%b-%y'
# optional: mirror the pane title to the iTerm2 tab/window title
set -g set-titles on
set -g set-titles-string '#{pane_title}'
```

The two quotes, 40 title cells, the time and the date come to 58 cells, inside
60; only while `window_bigger` adds its prefix can the end of the date be cut.
The two `set-titles` lines are optional: with them a tab that is asking shows
it in its tab title while another tab is in front. `window-status-format` and
`automatic-rename` are not recommended, because each Claude Code instance has
its own tmux session and the window name is tied to the version number.
Whether tmux redraws the status line as soon as the title changes or waits for
`status-interval` has not been measured; only the delay depends on it. The
block is applied by a person, not by this plugin.

## The permission prompt seat

`session-permission-notify.sh` leaves a `permission` attention event — the
tool name and an uncut summary of its input — when a permission dialog opens,
so the remote side can show what the session is waiting for. It raises a local
banner for the `read_all_comments` dialog alone and calls no notifier for any
other. It answers no dialog: every path exits 0 with
nothing on stdout or stderr, so a `PermissionRequest` gets no decision object
and the permission flow is unchanged. The permission mode is not read; a
dialog in bypass mode is recorded like any other.

**Nine entries, one script, a role argument.** Every entry has
`"timeout": 5` and the command
`bash "${CLAUDE_PLUGIN_ROOT}/hooks/session-permission-notify.sh" <role>`:

| Event | Matcher | Role |
|---|---|---|
| `PermissionRequest` (new key) | (none) | `request` |
| `Notification` (new key) | `permission_prompt` | `notification` |
| `PostToolUse` (sibling element) | `*` | `settle` |
| `PostToolUseFailure` (new key) | `*` | `settle` |
| `PermissionDenied` (new key) | `*` | `settle` |
| `SubagentStart` (new key) | (none) | `agent-start` |
| `SubagentStop` (new key) | (none) | `agent-stop` |
| `Stop` (sibling element) | (none) | `stop` |
| `UserPromptSubmit` (sibling element) | (none) | `prompt` |

The `PostToolUse` element spells the matcher `*` because no matcher-less
element may sit in that array; `*` and no matcher mean the same. The hooks of
one event run in parallel, so nothing depends on the order of the siblings.

**The gates, in order.** For `settle`, `stop` and `prompt` a cheap path comes
first: when no `open.*`, `pending.*` or `banner.*` file exists under any
session's state directory, one shell glob ends the call before stdin is read, `jq` runs or the
emitter is sourced — every tool call of every session passes here. Then a
missing `jq` exits, the emitter is sourced, `cc_notify_session_enabled` (the
session banner switch `CC_CMDS_SESSION_NOTIFY`) and `cc_caller_is_router`
must both be true, and the session id must be non-empty and inside
`[A-Za-z0-9_.-]`, so it is used as is in the slot and the state path. The roles
that act for the main session alone (`request`, `settle`, `stop`, `prompt`)
then end on a present `agent_id`. `request` then ends, after `seen` is
written, when the tool is `AskUserQuestion`.

**The state files.** Under `${TMPDIR:-/tmp}/cc-cmds-permission/<sid>/`, with
`umask 077`:

- `seen` — the epoch milliseconds of the session's last `PermissionRequest`,
  a subagent's included;
- `pending.<fp>` — made in the synchronous part of `request`, moved to
  `open.<fp>` once the event is written; both hold one line
  `<fp> <normalized key>`, by which the decision helper finds its dialog;
- `open.<fp>`, `open.notification` — a dialog whose event is written and not
  yet closed;
- `banner.<fp>` — an empty mark: this dialog raised the comment read banner;
- `agent.<agent_id>` — a running subagent.

`request` removes state files older than 24 hours. A stale `agent.*` only holds
the fallback signal back, which errs on the closed side.

**One slot per dialog.** The slot is `cc-cmds-permission-<sid>@<fp>`, `<fp>`
being the first 16 hex digits of the sha256 of `{tool_name, tool_input}` as
key-sorted compact JSON. A handled marker matches by slot and time alone, so a
single slot per session would let one parallel call's result close another
dialog that is still open.

**`request`.** It records `seen` (before the `agent_id` check). When the tool
is `AskUserQuestion` it stops there and writes nothing else: that dialog is the
question screen itself, the question seat already left its event at the moment
the screen opened, and the `seen` time is what holds back the fallback signal
that arrives about six seconds later. For any other tool it computes the
fingerprint, creates `pending.<fp>`, and detaches the rest: one `jq` call
builds the per-tool summary, redacts it and writes the attachment straight to
a `cc-attention-detail.*` file; the title is `cc-cmds · <session title> ·
권한 확인을 기다립니다`, or `cc-cmds · 권한 확인을 기다립니다` without a title;
`cc_attention_emit permission <slot> <title> "" <attachment>` writes the
event. Then `pending.<fp>` moves to `open.<fp>`; when that move fails, a settle
signal took the pending file meanwhile, and the exact marker is written there,
after the event. The dialog appears only once the hook has returned, which is
why the heavy part is detached.

**The comment read banner.** A dialog asks to read every canvas comment when
`tool_name` is `read_all_comments` or ends with `__read_all_comments`, or when
it is `ArtifactComments` and a top-level string value of `tool_input` is
`read_all_comments`. For that dialog the detached job goes on after the move to
`open.<fp>`: it makes `banner.<fp>` and raises the token `session-comment-read`
through `cc_notify_fire`. A failed event or a failed move raises nothing.

| Field | `session-comment-read` |
|---|---|
| Group | `cc-cmds-session-<sid>-comment-read`, a slot of its own beside the session's |
| Sound | `default` |
| Click | like `session-ask` |
| Title | `cc-cmds · <session title> · 코멘트 읽기를 허용하세요`, or `cc-cmds · 코멘트 읽기를 허용하세요` without a title |
| Body | `캔버스 코멘트를 모두 읽으려고 허락을 기다립니다`, never a comment's text |
| Switch | the session switch |
| Attention | none: the dialog's `permission` event is already out, and its marker closes it |

The job waits for the notifier to end and then looks at `open.<fp>` again. When
it is gone, the dialog closed meanwhile, so the job removes `banner.<fp>` and,
with no `banner.*` left in the session, the banner. `settle` removes the banner
only when it removed its own `banner.<fp>` and none is left; `stop` and `prompt`
only when they removed at least one. So whichever side ends first, a closed
dialog leaves no banner, one of two open dialogs closing keeps it, and a dialog
that raised none never calls the notifier.

**Answerable or not.** The request's event carries `actionable: true` and
`accepts: ["permission-decision"]` only when the remote decision switch
`CC_CMDS_REMOTE_PERMISSION_DECISION` is exactly `1`, `CLAUDE_CODE_ENTRYPOINT`
is `cli` (any other value, empty included, counts as a non-interactive
session), none of the five pipeline markers is set and no `agent.*` marker of
the session exists. Otherwise it carries `actionable: false` and `accepts: []`
with the same reply target, for display only. The fallback signal's event is
always `actionable: false` with a null reply. The seat itself still answers no
dialog; the decision is taken by the hook of "The remote permission decision"
below.

**The summary.** Bash shows the command and, when present, `— <description>`;
Edit the path and the old and new strings; MultiEdit the path and every edit;
Write the path and the content; NotebookEdit the notebook path and the new
source; Read the path; WebFetch the URL; WebSearch the query; Glob and Grep the
pattern and the path. The input keys a known tool does not show follow on one
`기타 입력: <compact JSON>` line. An unknown tool, or a known one whose key
field is missing, shows the whole `tool_input` as indented JSON. Nothing is
cut.

**The redaction.** Inside the same `jq` call, before anything is written,
`[가림]` replaces: token prefixes (`ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_`,
`github_pat_`, `sk-`, `xox[abprs]-`, `AKIA` and 16 characters, `AIza`,
`pk_<digits>_`), a Telegram bot token, a JWT, the value of an `Authorization:`
header and the value after `Bearer` or `Basic`, a whole PEM private key block,
the value assigned with `=` or `:` to a key starting with `token`, `secret`,
`password`, `passwd`, `pwd`, `api_key`, `api-key`, `apikey`, `access_key`,
`private_key`, `credential` or `auth` (any case; the key stays), the password
in a URL's user information, and the value of `--token`, `--password`,
`--secret` and `--api-key` — after `=` or blanks (`"--token" "v"` too), after a backslash line
continuation, on the next YAML list item, or after a comma as the next element
of a list, quoted or not and whatever quote the flag carries (`"--secret", "v"`,
`['--token', 'v']`, `[--token, v]`, `"--token", 'v'`); a lone backslash is never
taken as the value. Every string of the input is redacted before the
summary is drawn — a string drawn as JSON has its line breaks and quotes
escaped, and the patterns would no longer meet it — and the drawn summary is
redacted once more. Two shapes exist only in the input's structure and are
replaced there: the value of an object key starting with one of the key names
above (a string, a number, or a whole nested object or array), and the string
or number right after one of the flags above in an array.

**What closes an event.**

- `settle` — a `PostToolUse`, `PostToolUseFailure` or `PermissionDenied` of
  the same session with the same fingerprint. It removes `open.<fp>` and
  writes the exact marker (cause `permission-settled`); when it finds
  `pending.<fp>` instead it removes that, and the detached writer then writes
  the marker after its event. The move from pending to open happens once, so
  every interleaving leaves exactly one marker, never before its event.
- `stop` and `prompt` — when the session has an `open.*` or `pending.*`, all of
  them are removed and one prefix marker `cc-cmds-permission-<sid>@` is
  written, cause `permission-settled` on `Stop` and `return` on
  `UserPromptSubmit`. `Stop` does not fire while a dialog is open, so a turn
  end closes only dialogs that are already gone.
- A dialog answered "No" by hand raises no tool event; it closes at the turn
  end, the return or the relay's expiry. The seat writes no expiry marker.

**The fallback signal.** `Notification` with `permission_prompt` carries no
tool and no `agent_id`, and arrives about six seconds after the dialog. It
leaves an event only when the session's `seen` is not within the last 10 000
ms and no `agent.*` exists: then the slot is
`cc-cmds-permission-<sid>@notification`, the body is
`도구를 알 수 없는 권한 확인이 열렸습니다` and the notice's message, the reply is
null, and `open.notification` is created. Only the prefix marker of `stop` or
`prompt` closes it.

**The test seam.** `CC_CMDS_NOTIFY_PERMISSION_SYNC=1` runs the detached part of
`request` in the foreground. It is read in this file only and is not a switch;
the suite is `scripts/test-session-permission-notify.sh`.

## The stage rules edit hook

`stage-rules-edit.sh` is registered under a top-level `PostToolUse` key with
the matcher `Edit|Write|MultiEdit` and `"timeout": 10`. It does not raise a
banner. It exists because the bullets of the user-scope `CLAUDE.md` tagged
`[무인]` become, at each run's open, the `# Personal rules` block every
unattended stage reads, and the session that just edited that file is the one
that can show the person what the edit did to the block. A bullet with a scope
tag (`[무인:구현,리뷰]`) goes only into the block of the stage kinds its tokens
name. `stage-rules.sh scope-propose` writes a proposal file of such tags and
never edits the source; inside a run it refuses.

**When it acts.** Only when `.tool_input.file_path` is the user-scope
`CLAUDE.md` (`${CLAUDE_CONFIG_DIR:-$HOME/.claude}/CLAUDE.md`). Both sides are
compared with their directory resolved by `pwd -P`, so a path that came in
through a linked settings directory is the same file. Any other `CLAUDE.md` —
a repository's, the workspace file — and every other edit ends after one `jq`
call: the stages read those through the instruction chain, not through tags.

**What it does.** It runs `../orchestrator/stage-rules.sh status --source
<file>` and writes one object to stdout:
`{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"…"}}`.
The context, cut at 6000 bytes, says the file is the source of the personal
rules block and that the next run picks the edit up, tells the session to show
the person the status and leave tagging to them, and carries the status
itself: counts and bytes per tag, the bytes each stage kind carries, the
untagged and malformed bullets, the 24576-byte alert on the largest of those
blocks, the host map, and the next steps. Past the cap the status is
cut at a line boundary and ends in
`[truncated: run bash "<helper>" status for the full status]`.

**The enforcement notice.** After the status comes a block starting
`Rule enforcement check:` when the edit left a rule uncovered. For an `Edit`
or `MultiEdit`, the lines the edit brought in, and the line of any enforcement
marker it deleted, go to `../orchestrator/stage-rules.sh enforcement
--notice-for -`; the rules it prints — not covered on every path they need by a
live enforcement means, or carrying a dead one — are listed one per line with
the reason, and the block asks the session to put to the person whether a
higher layer could block each one. The marker (`강제: ...` or `산문: <reason>`)
is the person's to add, never the session's. A `Write` replaces the whole file,
so its block carries only the number of such rules in the file. An edit that
leaves no such rule adds nothing: the context is byte for byte the status
alone. Nothing is ever blocked.

The block is held to 2000 bytes: target lines are taken whole from the front,
and the rest is replaced by `[and <n> more: run bash "<helper>" enforcement]`.
Inside the 6000-byte budget the status gets what the block leaves, so the
status is cut first and the block never is. `make rule-enforcement` prints the
full table for the user-scope file by hand.

**Why stdout is used here.** The banner seats keep stdout empty because it is
the harness's control channel. For a `PostToolUse` hook that channel is exactly
how text reaches the model, so this hook writes to it on the one path that has
something to say and on no other.

**Unattended runs are left alone.** With `CC_PIPELINE_RUN_ID` set the hook does
nothing: nobody reads the status there, and a run's block was fixed when it
opened.

**Every path exits 0 and nothing reaches stderr.** It runs under
`set -uo pipefail`, never `-e`. The helper's stderr goes to `/dev/null`, and a
missing `jq` exits 0 after the same Homebrew PATH prepend the banner seats use.

## The stage values hook

`stage-values-sessionstart.sh` is registered under the top-level
`SessionStart` key as the second entry (`[1]`, after the status line's
`startup` entry) with the matcher `startup|resume|compact` and
`"timeout": 5`. It does not raise a banner. It exists because every Bash call
of an unattended stage goes through `gate.sh exec`, so reading a pipeline value
with `printenv` costs a model request and a ledger row per value, while the
values themselves are fixed for the life of a stage attempt.

**When it acts.** Only when `CC_PIPELINE_RUN_ID` is set and not empty. A
general session gets nothing on stdout and exit 0.

**What it does.** It writes one object to stdout:
`{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"…"}}`.
The context starts with the fixed ASCII marker `[cc-stage-values]`, the stage
id (the shift id in a routing shift) and a sentence telling the lead to use
these values instead of `printenv` and to take the last block when there are
several. Then come one `NAME=value` line per name of a fixed allow-list —
`CC_PIPELINE_RUN_ID`, `_RUN_DIR`, `_MANIFEST`, `_LEDGER`, `_GATE`, `_TARGET`,
`_SEGMENT`, `_STAGE_ID`, `_SHIFT_ID`, `_HALT_ANSWER`, `_REENTRY_CARD` and
`_AUDIT_PASS` — and three derived values: the plugin root
(`CLAUDE_PLUGIN_ROOT`), the stage key (the stage id with `#` spelled `-`) and
the working-copy prefix `${TMPDIR:-/tmp}/cc-proto-<run id>-<stage key>.`, the
temporary directory taken with its trailing slashes removed, as the gate's
run-local proof spells it. An empty value reads `(없음)`; a routing shift has
no stage id, so its stage key and prefix read `(없음)` too. The stage policy's
`## Pipeline variables` section points the lead at the last block and keeps
`printenv` for a name the block lacks.

**The discuss and review leads' `[cc-lead-read]` block.** When the stage has a stage key
and `${CC_PIPELINE_RUN_DIR}/lead-read/<stage key>/` is a directory, the hook
reads the first line of every `*.md` directly under it except `근거.md`; the
sibling `<stage key>.boundary/` is not read. Each such line must be a
`<!-- cc-lead-read v2; lead=<skill>; dispatch=<d>; stage=<phase>; part=<k>/<N> -->`
header. When every header is whole and at least one names
`lead=design-discuss-unattended` or `lead=review-unattended`, a second block
follows the stage values after one newline. A stage has one lead, so a bundle
holds one lead's pieces; should both names be there, the block is that of the
first piece in name order, and the other lead's pieces are left out:

- the marker line `[cc-lead-read] …`, naming the lead as `토론` or `리뷰`;
- one line per phase, `<phase>: <piece path>, <piece path>`, the absolute
  paths of that phase's pieces in `part` order, the phase lines in `LC_ALL=C`
  byte order of the phase name — the review lead's `구성원공용` line among
  them, whose path the lead hands to members and does not Read;
- one line `SKILL.md 섹션 줄 범위: <heading>=<start>-<end>; …`, one entry per
  `### Step` heading of `../skills/<lead>/SKILL.md` beside this hook, from the
  heading line to the line before the next `## ` or `### ` heading, or to the
  end of the file; for the review lead also one per heading that starts with
  `## The fix record and its path`, `## Lead-fix mode` or
  `## Re-check of the cap cycle`, and one for the `#### ` heading inside its
  `### Step 4`, whose range starts there and closes Step 4's own, so a
  compacted lead Reads that part only when there is a P0 candidate;
- one line `복구 규칙: …`, the lead's compaction sentence up to where it says
  what to do with no block (`; when there is no` for the discuss lead,
  ` When there is no` for the review lead), with `this file's` read as
  `the <lead> SKILL.md's`; for the review lead the SKILL.md paragraph on the
  dispatches that spawn no review team (`--lead-fix`, `--recover`) follows
  after one space, verbatim, so they do not wait for a round 1 that never
  comes and read the `파견전` pieces again. The review lead's sentence names
  the pieces by the phase the lead is about to act in, the one it is in, one it
  goes back to or the next one, and has it Read each phase's pieces once per
  compaction: `재진입` while witnesses are coming in, `라운드2+` when it judges
  them, sends a later round or judges convergence, `트리거:재파견` right before
  it dispatches or resumes a reviewer once round 1 is out, `합성` from
  synthesis until `report-check` ends, `트리거:정리` at clean-up.

A broken or unreadable header, a SKILL.md the hook cannot read, or a bundle
with no piece of either lead (the solo or audit lead's) adds nothing, so the output
is the stage values alone, byte for byte. When the stage values, the newline
and the block together pass 9,000 bytes counted in `LC_ALL=C`, the block is
replaced by the one line `[cc-lead-read] 생략 — 출력 상한`, and the stage values
stay whole. The lead's compaction sentence falls back to re-Reading its
`## Lead read set` when there is no block or it is that line.

**What it never prints.** The names are a list in the script, never a scan of
the environment. `CC_PIPELINE_GRANT`, the pipeline token and every other
variable stay out whatever the environment holds.

**Why the matcher is wide.** A resume starts the session again with a new
attempt's environment, so the stage id moves, and a compaction drops the
earlier block from the context. Printing again on both is the point, unlike the
status line entry, whose narrow matcher keeps a long run from repeating its
install decision.

**Every path exits 0 and nothing reaches stderr.** It runs under
`set -uo pipefail`, never `-e`, reads and drops the event payload, and a
missing `jq` exits 0 after the same Homebrew PATH prepend the other hooks use.

## The session status snapshot hook

`session-status-snapshot.sh` keeps one file per session,
`status/<safe_sid>.json` under the attention spool root, saying what the
session is doing and what it last said, for a read-only session view outside
this machine. It raises no banner, calls no notifier and no attention tap, and
changes nothing the session does.

**Seven entries, one script.** Each is a new object at the end of its event's
array, with `"timeout": 5`; the script branches on `hook_event_name`.

| Event | Matcher | What it writes |
| --- | --- | --- |
| `PreToolUse` | `AskUserQuestion` | `waiting-question`; the questions and labels |
| `PostToolUse` | `AskUserQuestion` | `working`; the previous excerpt |
| `PostToolBatch` | none | `waiting-question` and the one-shot marker when the batch opened the question form; nothing otherwise |
| `Stop` | none | with the marker present, removes the marker and leaves the file; otherwise `idle` with `last_assistant_message` |
| `UserPromptSubmit` | none | `working`; the previous excerpt |
| `PermissionRequest` | none | `waiting-permission`; the tool name and an input summary (not for `AskUserQuestion` or the question form) |
| `SessionEnd` | none | removes the snapshot and the marker, whatever the `reason` |

The question form gets no `PreToolUse` matcher: its mod answers the call in
place of `next`, so a classic `PreToolUse` never runs for that tool, and the
batch event after it is where the opening shows.

**The write gate.** In order, and any false step writes and removes nothing:
`jq` is found; a `PostToolBatch` whose raw input does not contain
`mcp__cc-cmds__question_form` ends on a shell `case` before anything is sourced
(the event fires after every tool batch); `cc_caller_is_router` is true; the
input has no `agent_id`; `session_id` is not empty; `attention.sh`'s
`cc_attention__root` returns a root, which is never created. The banner switch
`CC_CMDS_SESSION_NOTIFY` is not read: the snapshot is written with the banners
off. The root, the host id and the time come from `attention.sh`'s helpers, so
the test seat of the root is read in that file only.

**The record.** Exactly nine keys, built by one `jq -cn`: `schema` (1),
`host` (the host id, `local` without a valid `host-id` file), `session_id`,
`config_dir` (`${CLAUDE_CONFIG_DIR:-$HOME/.claude}`), `cwd` (the input's `cwd`,
else `PWD`, else `null`), `repo`, `state` (`working`, `waiting-question`,
`waiting-permission` or `idle`), `last_activity_ms` (epoch milliseconds at the
write) and `excerpt`. `repo` is the last two path parts of the working
directory's `git config --get remote.origin.url`, without `.git`, when they
pass the attention record's `origin.repo` check, and `null` otherwise.

**The excerpt** comes only from what the harness handed over; the transcript
is never opened. A turn's end gives `last_assistant_message` and keeps the
tail. A question gives one `<header> — <question>` line per question (`질문`
without a header) and one `- <label>` line per option, after the form's title
for the question form, and keeps the head. A permission gives the tool name,
then `tool_input.command`, else `tool_input.file_path`, else the compact
`tool_input`, and keeps the head. `working` carries the previous file's excerpt
over, or the empty string. The cut is at most 4096 UTF-8 bytes on line
boundaries, taken from the kept side; when the one line on that side alone is
over the limit it is cut on a character boundary instead. A turn that ends in
the turn handoff marker is `idle` like any other, and the marker line stays as
the excerpt's last line: this hook holds no copy of the marker.

**The one-shot marker.** `${TMPDIR:-/tmp}/cc-cmds-session-status/<safe_sid>.form`.
The turn that opens the question form ends at once with the form still up, so
its `Stop` would overwrite the question with `idle`. The `PostToolBatch` that
saw a `QUESTION_FORM_OPEN ` result (a copy of the form's result token) makes
the marker; the `Stop` that finds it removes it and leaves the file. Every
other write and `SessionEnd` removes it, so the next turn's end is `idle`
again. A prompt typed while the form is still up makes the session `working`,
and that turn ends `idle`. An answered permission is not written as `working`:
`waiting-permission` stays until the next write.

**Writing.** `status/` is made with `umask 077` and `mkdir -m 700` when it is
missing, a lost race to make it being no failure; the record goes to the dot
file `status/.<safe_sid>.<pid>.tmp` and is moved over `status/<safe_sid>.json`
with `mv -f` — the file is rewritten, unlike an event record, which is created
once — and the temporary file is removed on every path. Readers skip names that
start with a dot. Every path exits 0 with nothing on stdout or stderr, under
`set -uo pipefail`.

**A file can outlive its session.** `SessionEnd` does not run for a killed
process, so a consumer reads `last_activity_ms` as well as `state`.

## The stage read batch hook

`stage-read-batch.sh` is registered as the last entry of the top-level
`PostToolBatch` array, with no matcher and `"timeout": 5`, after the session
status snapshot entry, which stays as it is. It does not raise a banner and
blocks nothing. `PostToolBatch` fires once after every call of a response has
resolved, before the next model request, and its input carries that response's
calls as `tool_calls[]`, so it is the one place that knows how many calls a
response carried. The stage policy's `## Turn economy` section holds the rule;
this hook tells a stage lead, at the point it chooses its next response, that
it has been sending reads one at a time.

**When it acts.** Only when `CC_PIPELINE_STAGE_ID` is set and not empty (a
routing shift and a general session have none), the input's `hook_event_name`
is `PostToolBatch` and the input has no `agent_id` (a team member or a
subagent). Otherwise it reads the input, writes nothing and exits 0, as it
does when `jq` is not found after the Homebrew PATH prepend and the
`CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND` test seam the other hooks use, and when
the input is not a JSON object or has an empty `session_id`.

**The verdict.** A response is a single-read response when `tool_calls` holds
exactly one call and that call is read-only as `scripts/measure-read-chains.py`
defines it: `Read`, `Grep` or `Glob`, or a `Bash` call whose first word ends in
`/orchestrator/gate.sh` and whose second word is `snapshot`, or `exec` with
`--surface 읽기` (or `--surface=읽기`) before the first `--`. The words come
from a whitespace split with surrounding quotes dropped, a jq approximation of
the script's `shlex` split; since the hint blocks nothing, a misjudged edge
case only adds or drops one hint.

**The count and when the hint goes out.** The session's state file
`${TMPDIR:-/tmp}/cc-cmds-read-batch/<safe_sid>` holds how many single-read
responses came in a row; `<safe_sid>` is the session id with every byte outside
`[A-Za-z0-9_.-]` spelled `_`, as the snapshot hook spells it. A single-read
response adds 1 and any other response (two or more calls, or one write or act
call) puts it back to 0. The new count goes to a dot file in the same
directory and is moved over the state file with `mv -f`. The hint goes out
only when the count is 2, 6, 10, … (the count mod 4 is 2): right after the
second single-read response, to stop a third, and then once every four
responses so a long chain does not pile hints into the context. A state file
that cannot be read or written ends the hook with nothing printed.

**The output.** One object on stdout,
`{"hookSpecificOutput":{"hookEventName":"PostToolBatch","additionalContext":"…"}}`,
whose context is one ASCII line: `[cc-batch-hint] The last <n> responses each
carried a single read-only call. If the reads you plan next do not depend on a
result you have not seen, issue them together in one response (stage policy,
Turn economy).` Nothing reaches stderr.

**Every path exits 0.** It runs under `set -uo pipefail`, never `-e`: an exit
2 from `PostToolBatch` stops the agent loop. It writes no ledger row, calls no
notifier and makes no gate call.

## The background task reclaim hook

`bg-reclaim-hook.sh` puts a CPU-time limit on the background processes an
interactive session's Bash tool started, warns the session when one passes it
and terminates the process when the warning goes unanswered. The watcher, the
control command and the functions they share are under `bg-reclaim/`
(`watch.sh`, `ctl.sh`, `lib.sh`).

**Registrations.** Three entries without a matcher, each the last of its array
but for `Stop`, where the stage cache keepalive entry follows:
`UserPromptSubmit` runs `bg-reclaim-hook.sh prompt` and `PostToolBatch` runs `bg-reclaim-hook.sh batch`, both with `"timeout": 5`; `Stop` runs
`bg-reclaim-hook.sh stop-wait` with `"asyncRewake": true` and
`"timeout": 86400`.

**Every subcommand first** reads its input (only `batch` looks at it), and steps aside — exit 0,
nothing printed — when `CC_PIPELINE_RUN_ID` is not empty: an unattended stage
is bounded by its own budget. Then it finds the claude it runs under
(`CC_BG_RECLAIM_CLAUDE_PID` when set, else `$PPID` and up to seven ancestors
whose executable name is `claude`; none found ends it), records that claude
with its start time in `claudes/<pid>`, and starts the watcher when no live one
holds `watch.lock/`.

**State directory.** `${CC_BG_RECLAIM_DIR:-${TMPDIR:-/tmp}/cc-cmds-bg-reclaim}`,
made with umask 077. It is used only when it is a directory, not a symbolic
link, owned by this user with mode 0700; otherwise the hook and the watcher
step aside and `ctl.sh` refuses, because under a shared `/tmp` another account
could make it first. The watcher skips a record whose key, pid or group field
is not a number. Every record is written through a dot file `mktemp` makes and
`mv -f`:
`claudes/<pid>`, `turn/<claude>` (the epoch of its last prompt),
`procs/<pid>` (one tracked process: pid, start time, claude, limit in seconds,
group, deadline, job shell pid, command head), `limits/<pid>` (a raised
limit), `events/<claude>/pending/` and `delivered/`, `waiter/<claude>` and
`watch.lock/` (`pid` and `owner`, each a pid and its start time). The lock
is live while the process its `pid` file names is; before that file exists,
while the hook its `owner` file names is; with neither file, until `find -mmin +1`
reads it as older than a minute (one to two minutes after it was made, by the
platform's rounding). Any other lock is dead and the next hook replaces it.

**What is tracked.** A direct child of a registered claude whose executable is
`zsh`, `bash` or `sh` and whose command line holds `/shell-snapshots/snapshot-`
after ` -c ` — the shape of a Bash tool shell — and every process whose parent
is tracked, except one whose executable is `claude` and the watcher's own
children. A process stays tracked while its pid and start time hold, also
after its parent has gone and it was reparented. A process the watcher never
saw while its parent was tracked is not tracked.

**The limit.** Each job shell takes its limit from a `CC_BG_CPU_LIMIT=<n>`
marker in its command line — `<n>` minutes, or `<n>m` / `<n>h` — and its
descendants inherit it. No marker, `0` or a malformed value gives the default,
`CC_BG_RECLAIM_DEFAULT_CPU_SEC` seconds (3600); more than 24 hours gives 24
hours. The limit is CPU time, not wall time, so a `sleep` or a server waiting
on a socket never reaches it.

**One watcher cycle**, every `CC_BG_RECLAIM_POLL_SEC` seconds (15), reads `ps -A`
three times (pid, parent, group, CPU and elapsed time and command line; the
executable name; the start time, all under `LC_ALL=C`), drops a claude that is
gone or whose start time changed together with its turn, waiter and events, and
compares each tracked process's CPU time with its limit:

- over it for the first time: a warning event and a deadline of now plus
  `CC_BG_RECLAIM_GRACE_SEC` seconds (600);
- past the deadline and still over: it checks the start time again and sends
  `TERM`, and `KILL` 5 seconds later when the process is still there; then a
  reclaim event;
- under a raised limit: the warning and the deadline are cleared;
- over a limit changed since the last cycle (a raise the process used up
  before the watcher read it): a new warning and a new deadline.

`TERM` and `KILL` go to the job shell's process group only when the job shell
leads it, the process is still in it, and it is neither the watcher's group nor
the claude's; otherwise to the process alone. The watcher exits when no
registered claude is alive and nothing is tracked, after it has released the
lock and found no claude registered meanwhile.

**Delivery.** Events are claimed by moving them from `pending/` to
`delivered/`, so each reaches the session once:

- `prompt` writes `turn/<claude>` and prints the session's tracked processes
  (at most 20 lines, highest CPU first: pid, CPU, limit, elapsed time, state,
  command head) with its pending warning and reclaim events as
  `UserPromptSubmit` `additionalContext`;
- `batch` prints the pending warnings as `PostToolBatch` `additionalContext`,
  and only when its input has no `agent_id`: a subagent's tool batch runs the
  hook under the same claude, and a warning it claimed would reach only the
  subagent;
- `stop-wait` returns at once when the session tracks nothing. Otherwise it
  writes a token to `waiter/<claude>` and polls: a pending warning goes to
  stderr with exit 2, which wakes the idle session; it exits 0 when a newer
  `stop-wait` replaced its token, when a prompt came after it started, when the
  claude is gone or tracks nothing, or after 86,000 seconds.

The context is cut to 9,500 characters. Every path of `prompt` and `batch`
exits 0, as does every path of `stop-wait` but the warning.

**Raising a limit.** `bash bg-reclaim/ctl.sh extend <pid> <minutes>` writes
`limits/<pid>` for a tracked live process; `<minutes>` is the new total limit
(at most 1440), not an addition. The watcher applies it on its next cycle and
forgets it when the process is gone. A pid that is not tracked, minutes that
are not a positive integer, and a limit at or below the CPU the process has
already used (the watcher would keep its deadline) exit 1 with a reason on
stderr. `bash bg-reclaim/ctl.sh list [<claude pid>]` prints the
tracked processes. Every warning names both commands, and `kill <pid>`.

**Not covered.** A process that left the tracked tree before the watcher saw
it, a process another session or a terminal started, and a storm of short
processes each below the limit.

## The stage foreground wait hook

`stage-foreground-wait-pretool.sh` is a `PreToolUse` entry with the matcher
`Bash` and `"timeout": 5`, right after the host queue hook. It does not raise a
banner. The prompt cache lives 5 minutes, and an implementation lead that holds
its turn on one foreground call longer than that writes its whole context to
the cache again on the next request. A foreground call ends at its declared
`timeout` (120 seconds when none is given) or is moved to the background, so
holding the turn that long takes a long declared `timeout`; the hook reads that
value alone, not the shape of the command, so a wait script of any name, a
loop, a test and a build are all caught the same way.

**When it acts.** Only when `CC_PIPELINE_CACHE_KEEPALIVE` is `1`, the marker
that also turns on the cache keepalive hook below: ending the turn to wait pays
only while that hook keeps the cache alive, so `CC_ORCH_CACHE_KEEPALIVE=off`
turns both off. A call with `agent_id` (a subagent's) passes.

**What it decides.** A call whose `tool_input.run_in_background` is not true
and whose `tool_input.timeout` is above 180000 ms gets one line of JSON with
`permissionDecision: "deny"`. Its reason, starting with `[cc-foreground-wait]`,
says how many seconds the call could hold the turn, to run the same command
with `run_in_background: true` and end the turn when it is a test, a build or a
wait, to run nothing and end the turn when the wait is for a task already
running, and to run it again without `timeout` when it ends quickly. Every other
call prints nothing: a missing `timeout`, one that is not a number, input that
is not a JSON object, and a missing `jq` included. When another `PreToolUse`
hook, the gate's included, allows the same call, the deny still wins. Every
path exits 0.

**Not covered.** A foreground subagent call, several calls of one response that
together run past 5 minutes, and a short call slowed down by load.

## The process kill hook

`process-kill-pretool.sh` is a `PreToolUse` entry with the matcher `Bash` and
`"timeout": 10`, right after the stage foreground wait hook. It does not raise a
banner. `pkill`, `killall` and a `pgrep` whose result goes to `kill` pick
processes by name, so one command can end other Claude sessions, an unattended
run or a launchd agent. On macOS these programs also stop reading options at the
first pattern: in `pkill -f <pattern> -u $USER -n` the words after the pattern
are three more patterns, and the command matches nearly every process of the
user.

**When it acts.** On every Bash call whose command names one of the three
programs, in interactive sessions and unattended stages, subagents included. It
reads the command text, with `bash -c` strings, command substitutions and the
argv behind `gate.sh exec … --` and `hostq.sh run … --`. A `pgrep` counts only
when its result reaches `kill`: inside the arguments of `kill`, through
`| xargs kill`, or through a variable, a `for` or a `while read`. A `kill` with
written pids, `$!` or `$$`, `kill -0`, and a `pgrep` alone pass without a lookup.

**What it decides.** Two checks, each answering with one line of JSON with
`permissionDecision: "deny"` and a reason starting with `[cc-process-kill]`.
First, a word starting with `-` after the first pattern or name is denied on
every OS, a leading `--` or signal 0 notwithstanding, and the reason gives the
command with its options in front; no process is looked up for this verdict.
Second, `pgrep` lists what the command would reach, and the call is denied when
one of the matches is a script that drives an unattended run, a Claude process
(one this session started included), a process of another session, or, on macOS,
a launchd agent or its descendant (apps opened from the screen, labelled
`application.*`, are left out). A process of another session is told by
`CLAUDE_CODE_SESSION_ID` in its environment or by its nearest Claude ancestor.
The reason names up to five of them by kind, pid and program name, and offers
`kill <pid …>` for this session's own matches when there are any. Matches that
are this session's own or whose owner cannot be told pass. A variable set in the
same command, and `USER`, `LOGNAME`, `HOME`, `UID`, `PWD` and `TMPDIR`, are
replaced by their values; an unquoted `~/` is read as `$HOME/`, and `~user` as an
unknown value. Any other expansion in a pattern is looked up as `.*`, an unknown
`-u`, `-U`, `-G` or `-t` value is left out of the lookup, and `-n` and `-o` are
left out with either, so `pkill -u $(id -u)` is judged by every process. An
unknown value that narrows by `-P`, `-F`, `-g` or `-s` passes.

The hook never runs `pkill` or `killall`. The environment of other processes
holds credentials: two variables are picked out of a pipe, and neither the
environment nor a command line reaches a file or the reason. A missing `jq` or
`pgrep`, input that is not a JSON object, a command that cannot be split and a
failed lookup print nothing. When another `PreToolUse` hook, the gate's
included, allows the same call, the deny still wins. Every path exits 0.

**Not covered.** Commands inside a script file; `ssh`, `adb` and `docker exec`;
`xargs pkill`, `find -exec`, `eval` and `trap` strings;
`ps | grep | awk | xargs kill` and `lsof -t | xargs kill`; and a process that
starts between the lookup and the command. After `/clear` the session id
changes, so a process started before it reads as another session's; its pid is
in the reason.

## The stage cache keepalive hook

`stage-cache-keepalive.sh` is registered as the last entry of the top-level
`Stop` array, with no matcher, `"asyncRewake": true` and `"timeout": 600`. It
does not raise a banner. The prompt cache lives 5 minutes, and an
implementation lead that ends its turn to wait for a background task longer
than that writes its whole context to the cache again on the next request. This
hook wakes the waiting lead every 240 seconds for one short turn, whose request
reads the context from the cache and starts its lifetime again.

**Exit 2 is the point here.** In a synchronous `Stop` hook an exit 2 would be a
fault that keeps a session from stopping. Under `asyncRewake` the turn has
already ended, and exit 2 opens a new one with the hook's stderr line, as the
reclaim hook's warning does.

**When it acts.** Only when all of these hold; otherwise it prints nothing and
exits 0, as it does without `jq` and on input that is not a JSON object:

- `CC_PIPELINE_CACHE_KEEPALIVE` is `1` and `CC_PIPELINE_STAGE_ID` and
  `CC_PIPELINE_RUN_DIR` are set. The driver and the gate set the marker for an
  implementation and a lead-fix stage alone (`stage_cache_keepalive_env` in
  `orchestrator/run.sh`) and remove it from every other launch;
  `CC_ORCH_CACHE_KEEPALIVE=off` removes it from those two as well;
- the event is `Stop` and the input has no `agent_id`;
- `background_tasks` holds at least one task whose `status` is `running`, of
  any type;
- the stage has not ended: it has no `halt/<stage id>.md`, and no line of
  `last_assistant_message` starts with `**시험 범위**` or `**plan_sha256**`. A
  wake after that would put an answer about waiting in the place of the stage's
  result;
- fewer than 30 wakes came in a row. `stop_hook_active` `false` starts the
  count again. So does a woken turn that started a background task, a resumed
  agent included: the stage log gained a `task_started` line after the wake, and
  its `task_id` is running in this `Stop` input. A task that started and ended
  within that turn does not count, because the lead still waits for the older
  one.

**How the wait ends.** It looks every 2 seconds. A look that finds nothing new
starts no process: the pause is a timed `read` on a pipe nobody writes to
(`sleep` when the pipe cannot be made), and the stage log is read only when it is
not older than `.look.<pid>.tmp`, a file the hook stamps right before each
reading. A log written in the second of the stamp counts as changed, so no
completion line is missed:

| End | Exit | Word in the record |
|---|---|---|
| A newer `Stop` of the same session started its own wait | 0 | `교체` |
| The stage log gained a completion of a task it saw running, or the start of a scheduled wake-up turn, or, before the hook started, held that task's completion notice with no later start line of the same task | 0 | `완료` |
| 240 seconds passed | 2 | `깨움` |
| 30 wakes in a row had already come (no wait starts) | 0 | `상한` |

The stage log is read because the CLI holds a completion notice back until the
hook ends. When the hook starts it splits the log at the end of its last
complete line. Before that offset it looks once, at the last `task_started` or
`task_notification` line of each `task_id` that is running. Where that line is
the `task_notification`, the task ended before the hook started, and the wait
ends at once with `완료`. Where it is the `task_started`, the task is running:
an agent resumed after its completion notice starts again under the same id.
After the offset a completion is a complete
line that is a `task_notification` or a `command_lifecycle` whose `task_id` was
running, so a completion line still being written when the hook started is
read once it is whole.
A completion of another task is passed over: it opens no lead turn, so ending
there would stop the wakes with no new `Stop` to start them again. A
`command_lifecycle` without a `task_id` belongs to a scheduled wake-up, not to
a task. Its `started` ends the wait, because the turn it opens has a `Stop` of
its own; any other state, `completed` included, is passed over, because the
task still runs after that turn.

**The wake's words.** The stderr line first tells the lead to handle a
completion notice or a result it holds and has not handled, and only otherwise
to call no tool, answer with one word and end the turn. A task that ends
between the hook's last look and the wake can reach the lead in the same turn,
and the lead then handles the result instead of ending the turn without it.

**The cap of the CLI.** The CLI lets `Stop` hooks continue a turn 8 times in a
row by default. The launcher sets `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=31` together
with the marker, so the hook's own cap of 30 comes first.

**State and record.** `${TMPDIR:-/tmp}/cc-cmds-cache-keepalive/<safe_sid>/`
holds `wakes`, the count in a row, `waiter`, the token of the newest wait, and
`mark`, the byte count of the log's complete lines at the last wake;
`<safe_sid>` is spelled as the hooks above spell it. Each wait also keeps its own
`.look.<pid>.tmp` and a piece of the log there and removes them when it ends;
the pipe loses its name as soon as it is open. The next hook that reaches
the state directory reads `mark` once and removes it, and looks for new start
lines from there. With no `mark`, or one that is not a number or lies past the
end of the log's complete lines, the count goes on. Without a writable state
it exits 0. Each end of the table adds one line to
`log/<stage id>.keepalive.tsv` of the run directory: the UTC time, the word and
the wake count, tab-separated. A record that cannot be written changes nothing.
`scripts/measure-wait-rewrite.py` reads these files. It writes no ledger row,
calls no notifier and makes no gate call.

**Test seams.** `CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS` (240),
`CC_CMDS_CACHE_KEEPALIVE_POLL_SECS` (2) and `CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES`
(30); a value that is not a positive integer leaves the default. A cap above 30
also needs a higher cap of the CLI.

## The run-status pane module

`autopilot-status.tsx` is a plugin module (`"modules"` in `hooks.json`), not a
command hook. It is the plugin's only module entry, and its `register` also
hands `register(on, options)` on to the question form under `question-form/`
and then to the remote reply mode under `remote-reply/` (see the next section). In an interactive fullscreen session it docks, in a pane titled
`autopilot`, the state of the one run the status line picked for this session:
a title, the run's head line and its details, every segment with a detail line,
the gate group (approvals, run-scope and cone-scope blocks with their full
reason, cone blocks with no owner, orphaned stages), and the most recent events.

**The module decides when, the shell decides what.** Every line, its order, its
tone, the run's class (`live`, `ended`, `none`), the line budget and the refresh
period come from `../orchestrator/run-pane.sh <session id> [--cols N] [--rows N]`.
The helper calls `statusline.sh` with `CC_SL_PANE_FIELDS=1`, which adds one
field row after the human line, so the pane and the status line name the same
run, state word and watcher verdict from one evaluation. The helper reads the
ledger, the run directory, the run manifest and the session's current title
file only, never calls `jq`, always exits 0, and writes nothing.

**The rows.** The first row is
`cc-pane<TAB>2<TAB><class><TAB><run id|-><TAB><session index path|-><TAB><refresh ms>`.
Every row after it is
`<bundle><TAB><cut|wrap><TAB><tone><TAB><text>[<TAB><tone><TAB><text>]…`:

- The bundle is one of a closed set — `none`, `title`, `session-title`, `head`,
  `head-detail`, `gap`, `seg-heading`, `seg`, `seg-detail`, `seg-folded`,
  `gate-none`, `approval`, `block-heading`, `block-reason`, `cone-unresolved`,
  `orphan`, `halt-auto`, `event-heading`, `event`. The module drops a row whose
  bundle it does not know. `halt-auto` is a dim line per halt record a later
  attempt of its key passed without an answer
  (`자동 처리됨 · 중단 <키>#<N> → <키>#<M> <종류>`); it counts toward no waiting
  figure, and the reduction drops it right after the events.
- `cut` draws the line truncated at its end; `wrap` lets the engine wrap it and
  is used only by `block-reason`, so a block's reason is shown in full.
- A line is one or more tone/text parts drawn in one outer `Text`, so the parts
  wrap or truncate together. A tone is `normal`, `dim`, `ok`, `warn`, `error`
  or `accent`, optionally with `.b` for bold; they map to theme keys (`ok`
  success, `warn` warning, `error` error, `accent` suggestion, `dim` dim), and
  any other tone is drawn plain.

The module checks `cc-pane` and the schema `2` exactly (`1` and `3` are both
refused); on a failure it keeps the last good lines, adds one warning line, and
opens nothing. The warning line has two forms. When the helper call is rejected
after at least the pane's limit less 500 ms (`HELPER_TIMEOUT_MS`, 8 seconds, so
7.5 seconds) on the module clock, it reads `⚠ 런 상태 갱신이 8초 시한을 넘겼다`.
Every other failure reads `⚠ 런 상태를 읽지 못했다 (<reason>)`: a rejection
sooner than that (`실행하지 못함`), a non-zero exit (`종료 코드 N`), or a schema
or head mismatch (the mismatch itself). The runtime reports a timeout and a
command that could not start alike, as a rejection whose message is not part of
its contract, so the module tells them apart by elapsed time and never reads
the message. Both forms end with how old the screen still shown is,
` · <age> 화면`, counted from the start of the last successful call to the
moment this failure arrived, as `N초 전`, `N분 전` or `N시간 전` on the status
line's boundaries; with no successful call and no lines it ends
` · 이전 화면 없음` instead. The age is fixed when the failure arrives, and the
next due call rewrites the line. The warning line wraps rather than truncating,
so the age stays visible in the 44-column dock.

The lines live in the session state key `paneLines`, as
`{ lines, warning, okAt }`: `okAt` is the module clock at the start of the last
successful helper call, `null` before the first. A value a module that did not
know the field saved lacks it, so the module reads it as `okAt ?? null`; such a
value with lines and no `okAt` gets no age on its warning line, because when
those lines were drawn is not known.

**The session title line.** When the session has a current title (see the
current title file under the session title hook), the pane shows it as one
`session-title` line, `세션 ` dimmed and then the title, right under the first
line: under `autopilot <run id>` when there is a run, and under `연결된 런 없음`
when there is none. The helper reads the file only for a session id of
`^[A-Za-z0-9-]+$` — narrower than its own id check, which takes dots and
underscores — takes the first two lines untrimmed with the shell's `read` (a
title line without its newline counts, later lines are ignored), and turns a
TAB in the title into a space. A missing or unreadable file, another schema
line or an empty title gives no line, and the output is then byte for byte what
it is without the file. A `/rename` reaches the file only with the next prompt,
so the pane shows it on the first refresh after that prompt.

**The line budget.** The budget is `min(24, dock rows)`, computed and kept by
the helper. The title, the session title line, the head line and its details,
every approval, every block heading and reason line, the cone-without-owner
line, the orphan lines and the line of a segment holding a cone block are
protected and stay even over the budget. Over it, the helper removes, in order, until its estimate fits:
the oldest events (then the event heading and its gap), the details of finished
segments, the finished segments themselves (folded into one
`끝난 세그먼트 N개` line), the remaining segment details (the running
segment's last), the gaps, and finally the open segments without a block
(folded into one `끝나지 않은 세그먼트 N개` line). A `cut` line counts as one
line; a `wrap` line is estimated from its bytes against the dock width. The
dock scrolls whatever does not fit, so the budget decides what is seen first,
not what is lost.

**No value changes every second.** A running stage shows its start time
`<HH:MM> 시작` (now minus the process's `etime`), and ledger and watcher ages
are minutes (`1분 안`, `N분 전`, `N시간 전`), all made by the shell. Events
show their `HH:MM` under a `최근 이벤트 <zone>` heading. Both clocks are in the
display zone; ages do not depend on it. The status line keeps its `mm:ss`
elapsed, and the two cannot disagree because the start time is defined from it.

**Display zone.** `CC_CMDS_AUTOPILOT_TZ` picks the zone of every clock a person
reads; the records on disk stay UTC `Z`. Unset or empty means KST (UTC+09:00).
`UTC` or `Z` (any case) means UTC, and `+HH:MM` / `-HH:MM` within -12:00..+14:00
means that offset, labelled `KST` at `+09:00`, `UTC` at `+00:00` and
`UTC±HH:MM` otherwise. Any other value, including a zone name such as
`Asia/Seoul`, falls back to KST without a warning. The progress feed
(`feed.sh`) and the status line's borrowed segment clock follow the same
variable through the same helper, `orchestrator/display-tz.sh`; an install that
lacks the helper keeps the pane on UTC and leaves the status line clock empty.

**When the helper runs.** A ten-second clock checks the session id, the module's
panes and the session index file's mtime without starting a process. A tick
records the time it read first as the helper's start, and runs the helper when
the session id changed, the index changed or appeared, the pane has just become
placed, or the period passed with half a tick of slack
(`now - lastRunAt >= period - 5 s`). The period is the helper's: ten seconds
for a placed pane on a live run, sixty for an ended run or a pane that is not
placed. So a placed live pane refreshes every tick even when the helper takes
seconds. One run at a time, eight seconds at most. Once a dock has been drawn,
the next run passes its body width and rows as `--cols` and `--rows`; before
that the helper's defaults (44, 24) apply. If the command or a pane close finds
that no tick has run for more than three ticks, it cancels and re-arms the
clock — only in a session whose `session.start` armed it.

**Layout.** A hook on the band above the prompt draws nothing and records the
viewport's `isFullscreen`; the command records the same from its own
presentation. The pane never opens by itself until a band render has shown the
session is fullscreen. A pane that was docked and is now drawn inline, because
the terminal narrowed, shows one dim line instead of its body:
`autopilot 패널은 전체 화면(110칸 이상)에서만 보입니다`.

**Opening and closing.** The pane opens by itself once per live run: only when
the session is known to be fullscreen, the run is `live`, the module has not
opened it for that run before, nobody closed it for that run, and the pane is
not already open (placed or waiting for width). It asks for 44 columns. It never
closes by itself; a finished run leaves its last lines up. `/autopilot-status`
works in this order: a placed pane is closed and its run recorded as dismissed,
whatever the layout; otherwise, if the session is not fullscreen or narrower
than 110 columns, it shows a toast
`autopilot 패널은 전체 화면(110칸 이상)에서만 보입니다 — plugins/cc-cmds/hooks/README.md`
and opens nothing (the toast touches neither the transcript nor the model's
context); otherwise it opens the pane and runs the helper once. A pane the
person closes records its run as dismissed; a pane dropped by an unload records
nothing. These records live in the session's `$.state`, declared in
`../types/index.d.ts`, so a module reload does not forget them; the layout, the
dock size and the clock bookkeeping are module variables and start over.

**Getting a fullscreen session.** The pane is only seen docked, and docking
needs fullscreen:

- Inside tmux control mode (`tmux -CC`) the session is
  fullscreen only with `CLAUDE_CODE_NO_FLICKER=1` in the environment. The
  setting `tui: "fullscreen"` and `/tui fullscreen` do not override the `-CC`
  detection — observed on engine 2.1.295.
- `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN`, or `CLAUDE_CODE_NO_FLICKER=0`, pins
  the session to the main screen, and the pane does not dock.
- The pane docks from 110 columns. Opened without being asked, it is placed
  from 144 columns; once opened by hand it is placed from 110.
- A changed setting or variable applies from a new session.

**Nothing happens outside an interactive session.** The first statement of the
`session.start` hook returns when the session is not interactive, and the next
returns when any of `CC_PIPELINE_SEGMENT`, `CC_PIPELINE_RUN_ID`,
`CC_PIPELINE_STAGE_ID`, `CC_PIPELINE_SHIFT_ID` or `CC_PIPELINE_REENTRY` is non-empty. Only after both does the module register the
command or start its clock, so a stage, a shift or a `-p` run gets no command,
no process and no pane.

## The remote reply seam

`remote-reply/` puts an option or text answer the relay left in the attention
spool's mailbox into this session's open question or question form, submits a
new instruction to an idle session whose last turn handed over, and picks up a
run-address approval answer for the autopilot router seat. The formats
(envelope, mailbox, pick-up marker, acceptance conditions, apply order, answer
strings, wake literal, applied record) are fixed in
`../skills/_common/remote-reply.md` and `../skills/_common/attention-event.md`;
this section says which file moves them.

| File | Role |
| --- | --- |
| `remote-reply/index.tsx` | The mode, registered by the run-status pane module right after the question form. Activation, the open-question race, the mailbox and watch clocks, the question-form apply, the idle check, the new-instruction submit and the wake prompt |
| `remote-reply/seam.sh` | Every read and write of the spool, as subcommands: `wait`, `commit`, `sat`, `scan`, `form-pick`, `form-unpick`, `form-record`, `turn-pick`, `turn-unpick`, `turn-record`, `mark-take`, `post-replay`, `wake-mark`, `cleanup` |
| `remote-reply/pretool.sh` | The `PreToolUse(AskUserQuestion)` entry, the third for that matcher, `"timeout": 5`; it runs `seam.sh sat` |
| `remote-reply/posttool.sh` | The `PostToolUse(AskUserQuestion)` entry, after the return hook and the status snapshot, `"timeout": 5`; it runs `seam.sh mark-take`. After a remote win the harness does not run it; `seam.sh post-replay` does |

**Only the shell writes.** The mode looks at names with `$.fs` (the spool root
`$HOME/.local/state/cc-cmds/attention`, the forward index, the mailboxes) and
hands everything else to `seam.sh`, which sources `attention.sh` for the root,
the host id and the time. Neither shell names the root's test seat. A rejection
writes nothing, prints nothing and exits 0; nothing is shown on a screen.

**Activation.** The mode turns on at an interactive `session.start` when the
five pipeline markers (`CC_PIPELINE_SEGMENT`, `CC_PIPELINE_STAGE_ID`,
`CC_PIPELINE_SHIFT_ID`, `CC_PIPELINE_RUN_ID`, `CC_PIPELINE_REENTRY`) are all
empty and `HOME` is set, so the person's router seat has it and a stage, a
shift or a boot re-entry does not. Every hook passes a call with `agentId` on.
While the spool root is not a directory the mode is asleep: a tick lists that
one path and starts no process. Each shell entry sources `notify-run.sh` first
and ends with rc 0 and no output when `cc_caller_is_router` is false;
`pretool.sh` does the same for an input with `agent_id`.

**The open question.** The mode's `tool.call` on `AskUserQuestion` starts the
local dialog (`next(e)`) and one `seam.sh wait` child, which looks once a
second for an envelope of this call and prints `<address> <reply_id>`. If the
local dialog has ended by then, its result stands and nothing is written.
Otherwise `seam.sh commit` checks the acceptance conditions, writes the pick-up
marker (where it applies), claims the target cell, writes and reads back the
applied record and leaves a handled marker with the cause `reply-applied`, and
prints the answer map. Because the mode answers the call itself, the tool
never runs and the harness runs no `PostToolUse` hook for it, so the mode then
runs `seam.sh post-replay` with the call and the answer map. It builds the
input the harness would have given (`hook_event_name`, `session_id`,
`tool_name`, `tool_use_id`, `tool_input`, `tool_response`; no `agent_id`, no
`cwd`), runs the four `PostToolUse` hooks that match `AskUserQuestion` in
`hooks.json` order (the return dismiss, the status snapshot, `posttool.sh`,
`session-permission-notify.sh settle`), and prints a one-line JSON array of
every non-empty `additionalContext` they gave; it always exits 0. The mode
returns `{ result: { questions, answers }, context }` when that array is not
empty and `{ result: { questions, answers } }` otherwise — a non-zero exit, a
refused call or output that is not a JSON array counts as empty, and the remote
win stands. A refused commit adds the reply id to the child's skip list and starts the
child again. A call whose input already has `answers` is passed on untouched.

**The pre-tool entry.** For one question opening with `승인 <approval_id> — `,
`seam.sh sat` looks in each run mailbox of the forward index for a picked-up
envelope of that approval that this session holds or inherits through the run's
lineage, applies it with the same functions, and prints
`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"answers":…}}}`.
Anything else exits 0 with no output; it never waits.

**The question form.** On a tick where this session's form is open and its own
mailbox holds an envelope, `seam.sh scan` returns at most one acceptable form
envelope. When the form has no draft at all (no choice, no free text, no note),
the mode makes the pick-up marker with `form-pick`, then calls the question
form's `applyRemote`, which checks open, id and no draft, applies `choose` per
question and `submit` in one state update and, when it consumed the record,
sends the bundle as the submit button does. The submitted text goes to
`form-record`, which reads the event without the handled filter: the submit
has already run the prompt hooks, whose return hook may have marked the event
handled, and for a form envelope the applied record decides the result. When
nothing was consumed, or the engine dropped the submit (a standing Stop, a host
limit, a hook's refusal), `form-unpick` removes the marker and no record is
written. On a dropped submit the question form leaves its pane and status line
as they were, shows no sent toast, and puts the open record it consumed back,
with its stored copy, when no other record has taken its place, so a person can
still answer the same form by hand and a later tick can target it again. The
return hook may already have marked the event handled during that submit; the
envelope is then refused at the next `form-pick`, and the event carries a
`return` marker with no applied record and no answer delivered.

**Text envelopes.** A `text` envelope answers the same targets with a sender
registered for `text`, under the text rules of the envelope document; the
acceptance reads the event with the envelope's own kind, so an event whose
`accepts` lacks `text` (an approval, a router seat's turn) takes none. In an
AskUserQuestion answer a single-select text is the answer string itself and a
multi-select text follows the chosen labels after `, `. `commit` of a text
envelope also writes
`${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/remote-reply/mark/<sha256>`
(keyed like a target cell, holding the sender id); when the call's tool use
ends, `posttool.sh` runs `mark-take`, which prints the remote-input line
`[cc-cmds 원격 입력] 발신=<sender>` as additional context and removes the file.
On a call the mode won, that hook runs inside `post-replay`, and the line
reaches the model as the call result's `context`.
A question form applied from a text envelope types each text into its question
with the same transition a person's typing uses, and its submitted bundle ends
with a line feed and the remote-input line; the applied record hashes those
bytes.

**New instructions.** On an idle tick with an envelope in this session's own
mailbox, the mode asks `scan` with `turn: true`, and `scan` returns at most one
`turn` envelope as `{reply_id, text, sender, created_at_ms}`. A turn envelope
is accepted only when the session's forward index names no run with a run
directory. The mode takes it only when the last person input is older than the
event; it makes the pick-up marker with `turn-pick`, builds the submit text
(the remote-input line, an empty line, the envelope text), passes those bytes
to `turn-record`, which writes the applied record (the event id is its target
cell) and the `reply-applied` marker, and then submits the text as the person
(`asUser`). A failed record removes the marker with `turn-unpick` and submits
nothing. A prompt whose first line is the remote-input line is not a person's
input to the mode, and the return hook does not read it as the person coming
back.

**Handled markers.** Every acceptance reads the spool's handled markers by the
shared reader rules. The marker files reach one `jq` through a pipe, one line
per file, never as arguments, so their number is not bounded by the argument
limit; a file that does not parse is skipped. When the listing or the read of
any marker file fails (a file removed mid-read, a permission error), the
envelope is refused, since the unread marker may be the one that closes it.

**Run-address pick-up and wake.** `scan` also picks up run-address envelopes
for runs whose lineage lists this session and returns the approvals still to
answer. The seat is idle when no main-loop turn is running and 45 seconds have
passed since the last person input (a composer edit, a history recall or undo,
a composer or bridge prompt; activation counts as one). On an idle tick the
mode asks `wake-mark` to mark one envelope woken, checks the printed line
against the wake literal's pattern and submits it as a plugin prompt. The
literal starts with a tag, so the return hook does not read it as the person
coming back.

**Clocks.** A 15-second mailbox clock and a 40-second watch clock run together.
The watch re-arms the mailbox clock when its last tick is more than 45 seconds
old, the mailbox clock re-arms the watch past 120 seconds, and every event the
mode hears applies the same checks. A tick skips while one is running, starts
no process when no mailbox holds a `.json`, and does not call `scan` again
within 60 seconds when the names, the open form id and the idle state are the
same as the last call's. `seam.sh cleanup` runs right after activation and
every 80 ticks; it removes pick-up markers, applied records and target cell
files whose envelope is gone, as well as mark files more than 24 hours old; it
never removes an envelope, an event or a handled marker.

**Target cells.** `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/remote-reply/target/<sha256>`
holds the reply id that owns one cell (the call's `tool_use_id` or the form id),
keyed by the spool root and the cell, so test spools and the real one never
mix. It is how a cell finds its applied record.

## The remote permission decision

A `permission-decision` envelope the relay left in this session's mailbox
answers the open permission dialog with allow or deny. The envelope, its
acceptance conditions and its apply order are fixed in
`../skills/_common/remote-reply.md` (`## 결정 봉투`); this section says which
file moves them.

| File | Role |
| --- | --- |
| `remote-reply/index.tsx` | The mode's `classic.PermissionRequest` hook: the gate, and the race between the dialog and the decision helper |
| `session-permission-decide.sh` | Every read and write of the spool and the seat state for a decision, as subcommands: `wait`, `commit`, `note`, and `key` for the tests |

**The switch.** Nothing happens unless `CC_CMDS_REMOTE_PERMISSION_DECISION`
is exactly `1` in the environment Claude Code starts with — export it in the
shell that launches `claude`, or set it in the `env` block of a settings file.
The permission seat (through the shell) and the mode (through `$.env.get`) read
this one value; there is no spool file for it. It ships off. Turn it on only
after these were seen in a real interactive session: the hook waits for
minutes with the dialog on screen and an allow and a deny each take effect
once; a local answer given first ends the wait and leaves no applied record;
a subagent's dialog takes no remote decision.

**The gate.** The hook returns `next(e)` untouched when the mode is not active
(see "The remote reply seam"), the input has `agent_id`, the tool is
`AskUserQuestion` or not a string, the switch is off, the session id is
missing, or the spool root is not a directory. The helper repeats the shell
side: `jq`, `cc_caller_is_router`, the spool root.

**The race.** Otherwise the hook starts the dialog (`next(e)`, "below") and one
`wait` child with `{session_id, tool_name, tool_input, tmpdir, rejected}`;
`tmpdir` is the mode's `TMPDIR`. The child looks once a second and prints
`<address> <reply_id>` for the first candidate, or ends with no output when
the seat's marker is gone (or never appeared within 30 seconds), an `agent.*`
marker exists, its parent is gone, or the latest event of the slot is handled.
When below ends with a decision, or `next.signal` aborts (the person answered,
a hook above settled first), the child is stopped and below stands. A below
that ends without a decision does not stop the wait. A candidate goes to
`commit`; a refused commit adds the reply id to `rejected` and starts the child
again. After a commit that printed a decision the hook looks at below and the
signal once more; if the local side won meanwhile, below stands even though
the applied record is written. Otherwise allow returns
`{ decision: { behavior: 'allow' } }` and deny returns
`{ decision: { behavior: 'deny', message: '원격 거부 — 발신=<sender>' } }`.

**Which dialog.** The helper finds the seat's `pending.<fp>` or `open.<fp>` by
the normalized key in it (the mode re-serializes the tool input, so the bytes
can differ from the seat's) and uses the fingerprint that marker names for the
slot `cc-cmds-permission-<sid>@<fp>`. Of the `permission` events of that slot
only the latest (largest `created_at_ms`, then id) is this call's; an envelope
for an earlier event of the same slot answers a call that already ended and is
refused.

**What `commit` checks and writes.** The envelope's keys and types, its
`event_id` host prefix and the host, the expiry, the marker still present and
no `agent.*` marker, the event's `accepts` holding `permission-decision`, the
slot, the latest event and not handled, the reply target equal to the event's,
no applied record or pick-up marker of that reply id, and the sender listed in
`remote-senders.json` with `permission-decision`. Then it writes the pick-up
marker, claims the target cell, writes the applied record and the
`reply-applied` handled marker with the seam's own functions, so the seam's
`cleanup` removes these files as its own. A deny also removes the call's
`pending.<fp>` / `open.<fp>`, since a denied call raises no tool event. It
prints `{"behavior":…,"sender":…}`. The seam never applies a decision
envelope, and its mailbox clock does not call `scan` for a mailbox that holds
only decision envelopes.

**The diagnostic log.** Every ending that applies nothing leaves one line in
`decide.log` of the seat state directory, `<UTC ISO time> <event id or -> <reason>`,
never the envelope or the command. The reasons:
`근거없음-agent표지`, `표지없음-30초`, `표지사라짐`, `사건처리됨`, `부모소멸`,
`발신자불허`, `만료`, `호스트불일치`, `대상불일치`, `슬롯불일치`, `늦은사건`,
`이미적용`, `꼴위반`, `확정실패`, `로컬먼저`, `중단신호`, `확정뒤로컬먼저`,
`훅실패`.

**The limits it accepts.**

- A process of the same user that reads a registered sender id and copies an
  open event's reply target can approve its own dialog. Such a process can
  already edit the settings or type into the terminal, so the envelope does
  not widen that boundary.
- An applied record cannot be taken back: when the local answer lands after
  `commit` wrote the record and before the hook returned, or the helper or the
  mode stops there, the record and the actual outcome can disagree.
- Of parallel calls with the same input, the remote decision applies to the
  one that commits first; the others stay local dialogs.
- The main session is read from two absences: no `agent_id` in the input and
  no `agent.*` marker. When the `SubagentStart` hook times out or fails, a
  subagent's dialog can take a remote decision.

**Tests.** `scripts/test-session-permission-decide.sh` runs the helper against
the real seat and seam (including a byte comparison of the functions copied
from the seam); `remote-reply/index.test.ts` covers the hook's branches with
`claude plugin test`.
