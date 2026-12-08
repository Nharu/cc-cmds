# Active Notify (Shared Procedure)

Model-invoked best-effort macOS notification helper.
Single (mode=single), per-turn repeat (mode=repeat) or until-done
(mode=until-done: a fire for each event the person has to act on, closed
by the `--final` fire when the work is done) lifecycle.
ARM → FIRE-NOW(s) → CANCEL/consume.

## §1 Preconditions (guard chain — all checked before fire)
  1. ARM flag absent → silent no-op (fire-now without prior ARM blocked).
  2. Corrupt-flag cleanup: schema≠3 strict equality (stale v1.x schema:1
     or schema:2 OR any future schema≥4 — clean break, no mid-version
     compat) OR mode field empty/invalid (`mode` not in {single, repeat,
     until-done}) OR mode-specific field-shape mismatch (single:
     `fire_count` / `arm_count` missing or non-numeric; repeat and
     until-done: `fire_count` / `last_fire_at` missing or malformed) →
     stderr hint + flag delete + exit 0. User re-arms naturally via the
     next first-person notification request. The field-shape check stands
     where the mode puts it: for repeat and an until-done fire without
     `--final` it runs after guards 3 and 4, so a non-Darwin host or a
     missing notifier leaves such a flag untouched; for the until-done
     `--final` fire it runs before guards 3 and 4, so the flag is deleted
     on every host with no remote attention event.
  3. Host OS ≠ Darwin → silent skip. Single armCount=1 / single final
     fire (intermediate threshold reached): consume flag (1-shot intent —
     cycle terminates even when notifier did not fire). Single
     intermediate fire (armCount>1, fire_count < arm_count): preserve
     intermediate-incremented flag so the next fire-now finds it. Repeat-
     mode, and an until-done fire without `--final`: preserve flag (user
     may retry from a Darwin host on a subsequent turn). The until-done
     `--final` fire: consume flag (the cycle must not outlive the work).
     Implementation: `host_os="${CC_CMDS_NOTIFY_HOST_OS:-$(uname -s)}"` —
     `CC_CMDS_NOTIFY_HOST_OS` is the test-injection seam (positive
     injection: `=Darwin` or `=Linux`); default `uname -s` covers normal
     use.
  4. `terminal-notifier` missing → once-per-TMPDIR-lifetime stderr hint
     via `${TMPDIR}/cc-cmds-notify-hint` sentinel, then silent skip.
     Same fire-position-aware flag-handling as guard 3 (single final fire
     and until-done `--final` fire consume; intermediate / repeat /
     until-done without `--final` preserve).
     # Rationale: single's consume-on-skip asymmetry for final fire is
     # intentional — "ARM → one final FIRE → cycle ends" is the lifecycle
     # contract. On setup error the user notices via missing banner and
     # re-ARMs to resume. Repeat is inherently multi-turn so preserve is
     # the natural fit. Intermediate fires also preserve so multi-event
     # cycles survive transient non-Darwin / missing-notifier states.

## §2 Notification fire
  fire-now is the **only** dispatch surface — model-driven, called at
  each sub-event observation point.
  The moment the model observes an armed milestone complete, fire-now is
  its next tool call — ahead of any verification, which could suspend
  the turn on a permission dialog and strand the notification (SKILL.md
  §4.5); when unsure an ARM is live, it fires regardless, since the
  dispatcher silently no-ops an absent flag (SKILL.md §4.6).
  An `active-notify` banner's copy is supplied verbatim via the
  `<workflow>` and `<summary>` positional arguments — for this helper
  there is no transcript scrape, no marker mechanism, no Bash-tool-result
  fallback, no fresh verification call. (The ordinary session's hook
  seats are a separate system that does read a marker; they state their
  own sourcing rule and none of this binds them.) The summary is
  synthesized from the completion signal already in the model's context
  (exit code, output tail). A banner that fires beats a precise banner
  that never fires.

    Banner title is `cc-cmds ${workflow}` and body is `${summary}`.

  `<sid>` below is the session id with every character outside
  `A-Za-z0-9_.-` replaced by `_`; `<armed_at>` is the ARM's epoch second.

  Every mode below also passes `-sound default`: each fire tells a new
  event, so each banner makes one sound — the armCount=1 fire that
  replaces the session's slot included.

  mode=single, armCount=1: terminal-notifier invoked with
    `-group "cc-cmds-active-notify-<sid>"` (the session's own slot: the
    banner replaces this session's previous one-shot banner and never
    another session's) and `-execute "$click"` (the click target
    `notify-focus.sh exec-arg` built — see §4 invariant 2). Flag is
    consumed atomically via `mv -n` on the (only) fire.
  mode=single, armCount=N (N>1): terminal-notifier invoked with
    `-group "cc-cmds-active-notify-<sid>@<armed_at>.<n>"`, `<n>` the
    fire's count — a group of its own per fire, so each named sub-event
    banner persists independently in Notification Center (armCount>1
    expresses N distinct events that must not replace each other).
    Intermediate fires increment `fire_count` and update `last_fire_at`
    via temp-write → mv rename; final fire (fire_count + 1 == arm_count)
    atomically consumes via `mv -n`.
  mode=repeat: terminal-notifier invoked with
    `-group "cc-cmds-active-notify-<sid>@<armed_at>.<fire_count>"`, a
    group of its own per fire (intentional pile-up; dynamic-trust
    anti-spam — user perceives spam → CANCEL).
    `fire_count` is incremented and `last_fire_at` updated atomically
    via temp-write → mv rename; the flag is preserved until explicit
    CANCEL. `arm_count` field is stored verbatim at ARM time but
    ignored at runtime (mode-asymmetric semantics).
  mode=until-done, fire without `--final`: exactly the repeat fire —
    `-group "cc-cmds-active-notify-<sid>@<armed_at>.<fire_count>"`,
    `fire_count` and `last_fire_at` updated, flag preserved, `arm_count`
    stored and ignored.
  mode=until-done, fire with `--final` (`notify.sh fire-now <workflow>
    <summary> --final`; the marker is read at any position and taken out
    before the two positional arguments are read): the last fire of the
    cycle. Inside the lock the flag is atomically consumed via `mv -n`,
    the same way as the single final fire, and the banner and the remote
    attention event carry `-group
    "cc-cmds-active-notify-<sid>@<armed_at>.<fire_count + 1>"`. The flag
    is consumed on a non-Darwin host and without terminal-notifier too.
    A later fire finds no flag and is a silent no-op. Two `--final`
    fires at once raise one banner: the lock lets one consume, and the
    other finds no flag. `--final` on a single or repeat flag is ignored
    and the fire runs as it does without it.

  The `@` keeps one session's groups from being a prefix of another
  session's slot, which is what lets `notify.sh dismiss <sid>` find a
  session's banners from `terminal-notifier -list ALL` alone. Only the
  §7 permission-test bypass keeps the global `cc-cmds-active-notify`.

## §3 Failure handling
  The firing notify.sh surfaces (`arm`, `fire-now`, `cancel`) are
  model-side Bash dispatches; `dismiss` is called only by the plugin's
  return hook and raises no banner. When the attention spool root exists,
  `dismiss` also leaves that session's pair of active-notify handled
  markers (cause `return`). Silent skip with respect to the user-visible response
  stream is the default contract — `AskUserQuestion` is never called,
  no user-addressed narration, no assistant response stream logging.

  Stderr-only diagnostic hints follow two distinct dedup policies:

  - **terminal-notifier missing** → sentinel-guarded once-per-TMPDIR-
    lifetime via `${TMPDIR}/cc-cmds-notify-hint`.
  - **Corrupt-flag** (schema/mode/field-shape mismatch) → once-per-
    corrupt-event, self-healed via `rm -f flag` so the trigger condition
    never repeats for the same flag (no sentinel needed). Four mutually
    exclusive messages per the guard pipeline: `stale flag (schema=N;
    v2.0.0+ requires schema=3 — re-ARM to resume)` / `invalid mode (X)`
    (any mode outside single, repeat and until-done) / `corrupt flag
    (fire_count/arm_count missing or malformed)` (single) / `corrupt flag
    (fire_count/last_fire_at missing or malformed)` (repeat and
    until-done, with or without `--final`).

  Neither stderr hint is ever surfaced to the user.

  Permission-test bypass path (model-direct `terminal-notifier`
  invocation per SKILL.md body §7) is governed by a separate user-
  narration contract — this §3 scope does not extend to the bypass
  path. Bypass path contract: precondition fail → user-visible Korean
  guidance message via combined-Bash stdout (first-run UX immediate-
  feedback requirement).

## §4 Control-Flow Invariants
  1. **Preconditions fail-open.** ARM flag absent, corrupt-flag
     (schema≠3 strict equality / mode outside {single, repeat,
     until-done} / mode-specific field-shape mismatch), Host OS ≠ Darwin,
     and `terminal-notifier` missing
     all silent-skip. terminal-notifier-missing emits a once-per-TMPDIR-
     lifetime stderr install hint via the TMPDIR sentinel; the path
     never transitions to silent failure. Corrupt-flag emits an stderr
     audit hint + flag `rm` + exit 0 (auto-cleanup; self-heals on the
     first hit so no sentinel is needed). The schema check is strict
     equality — stale `schema:1`/`schema:2` and future `schema:4+` flags
     all fall through to the cleanup branch (clean break, no mid-version
     syntax compatibility). v1.x users with live ARM at upgrade time
     experience silent flag loss on first fire-now and re-ARM naturally
     on the next notification request (documented in CHANGELOG).
     PATH prepend (`/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:
     $PATH`) precedes this invariant chain as an implicit prerequisite
     so `terminal-notifier` discovery is consistent across Apple Silicon
     and Intel Homebrew layouts.
  2. **terminal-notifier invocation is fire-and-forget.** The shell call
     is wrapped in `2>/dev/null || true`. The caller does not inspect
     exit code, does not await OS-level delivery, does not retry on
     failure. Missed notification is acceptable; a halted workflow is
     not. Every line that raises a banner carries `-execute`. Its value
     is what `notify-focus.sh exec-arg` built: `:`, or
     `/bin/bash '<handler>' focus '<socket>' '<pid>' '<pane>'`. When no
     value can be built it falls back to `:`, and there is no path that
     drops `-execute` — without it, macOS Notification Center's click
     would hand focus to whatever the notifier activates by default.
     A click on a banner raised inside a tmux pane in iTerm2 therefore
     selects that tmux window and pane and that iTerm2 tab and session,
     under iTerm2's tmux integration (`tmux -CC`) and under plain tmux
     in an iTerm2 tab alike. It brings that window forward, Space and
     all, only when the helper below raised it; without the grant,
     without the helper, or when the window does not answer the
     Accessibility API in time, it only selects, and a window on
     another Space stays where it is. Outside tmux, in another terminal, or
     once the pane is closed, the click does nothing. The first click
     makes macOS ask whether iTerm2 may be controlled; refusing leaves
     the click doing nothing, and the choice is reverted under System
     Settings → Privacy & Security → Automation.
     When the window is on another Space (a full-screen window, say),
     the click raises that window through the Accessibility API and
     then activates iTerm2, so macOS switches to that Space. That needs
     the notifier itself in System Settings → Privacy & Security →
     Accessibility — the click runs as the notifier's child, so the
     grant is the notifier's, and it lets that app control the
     computer. The grant is to the app, not to a banner: it applies to
     the click command of every banner that notifier raises, whoever
     raised it. Without it the click still selects the tab and session,
     and one guide banner (`cc-cmds · 배너 클릭 설정이 필요합니다`) names
     the app to add; it comes back only after a day or once the
     notifier's path changes (`brew upgrade` re-signs it and drops the
     grant). The raising helper is compiled from Swift on first use,
     so it needs the Command Line Tools or Xcode; with neither, one
     guide banner says `xcode-select --install` and the click selects
     only. A build that fails raises no guide: the click selects only,
     and the same build is not tried again for a day. Its build, a
     per-pane window lookup the banner starts in the background, and a
     one-line failure log live under
     `$(getconf DARWIN_USER_CACHE_DIR)cc-cmds/notify-focus`; deleting
     that directory is always safe. The fundamental "no button" path is
     tracked as a roadmap item (custom UN-API binary).
  3. **Single dispatch surface — model-driven, no Stop hook.** This
     holds for `active-notify`, not for the plugin as a whole — the
     ordinary session's banner seats are hooks, and a separate system.
     The subcommands that fire (ARM, fire-now and CANCEL) are called
     only by the model; `dismiss` is a clear-only subcommand called
     only by the return hook, and it raises no banner. When the attention
     spool root exists it also leaves that session's pair of
     active-notify handled markers (cause `return`). That does not
     break the model-invocable helper convention, which forbids a
     harness-driven turn-end path that fires, and `dismiss` fires
     nothing. `active-notify` has no hook-driven turn-end auto-fire.
     fire-now is
     called at each sub-event observation point as the model evaluates
     §4 of SKILL.md (when-to-invoke criteria). Single mode is armCount-
     aware: intermediate fires (fire_count + 1 < arm_count) increment
     and preserve; final fire (fire_count + 1 == arm_count) atomically
     consumes via `mv -n`. Single + arm_count == 1 uses the session
     slot `-group "cc-cmds-active-notify-<sid>"` (banner replace
     semantics within the session); every other fire uses its own
     `<slot>@<armed_at>.<n>` group, and only the §7 bypass keeps the
     global `cc-cmds-active-notify`. Every fire, and the §7 bypass,
     carries `-sound default`. Repeat is unbounded — preserves
     flag and increments `fire_count` on every fire-now, terminates
     only on user-issued CANCEL (no anti-spam guard — dynamic-trust
     model). Until-done fires as repeat does and terminates on the
     `--final` fire, which consumes the flag via `mv -n` inside the lock
     with group `<slot>@<armed_at>.<fire_count + 1>`, or on CANCEL. ARM
     and CANCEL are local-disk file ops only and naturally
     non-blocking. The permission-test bypass path invokes
     `terminal-notifier` directly (not via `notify.sh`); the same
     fire-and-forget contract applies, with user-visible Korean
     guidance via combined-Bash stdout as a deliberate exception per
     SKILL.md §7.
