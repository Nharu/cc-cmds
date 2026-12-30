#!/usr/bin/env bash
# pin.sh — pin a run to ONE version of the orchestrator, and tell every entry
# point where that version lives.
#
# THE PROBLEM THIS SOLVES. The plugin checkout is shared and moves while runs
# are open: a deploy lands, a `git pull` fast-forwards, a sibling run's apply
# stage rewrites a rule. A run that started on one version therefore finishes on
# another, and nothing records which code actually enforced it. Pinning copies
# the whole plugin root into the run's own directory once, at run open, and
# every later gate call, watcher and feed `exec`s into that copy (the "hop").
#
# WHY INSIDE THE RUN DIRECTORY. The run directory is already a place stages may
# not write — the hook's allow-list refuses every name there but `halt/<id>.md`
# and `<segment>.plan.md`, and `gate_rundir_write_guard` refuses the same set on
# the Bash path. A copy placed anywhere else would be writable by the very
# stages it enforces. Its lifetime is the run's, so the existing reaper collects
# it with everything else.
#
# TWO WAYS TO TAKE THE COPY, AND THE CHOICE IS NOT STYLISTIC. A subtree whose
# tracked files match HEAD is taken with `git archive <tree>`: a tree object is
# atomic, so a concurrent checkout in the source cannot hand back a
# half-updated copy. Untracked entries do not make a subtree dirty — they are in
# no tree and no archive. A subtree with changed tracked files has no tree
# object to name, so it is taken with `cp -R` inside a bracket that checks
# `index.lock` absence and HEAD stability on both sides and throws the copy away
# when either moved; the copy's tracked entries are then renamed to the index's
# spelling (`pin__copy_index_names`), because `cp -R` carries the disk's name
# bytes and a Korean name on this host is stored decomposed (NFD) while the
# index holds it composed (NFC). The gate normalises rule names before it
# compares them, so a name that still arrives decomposed is not a silent
# mismatch either; the rename keeps the two ways of taking a copy byte-equal in
# names. `tar -c` IS NEVER USED: on this host it rewrites Korean file names into
# NFD on its own. `tar -x` on the receiving end of `git archive` is fine — it
# only writes the names it was given.
#
# EVERY GIT READ CARRIES `--no-optional-locks`. A plain `git status` rewrites the
# index and holds `index.lock` for a quarter of a second, and the command this
# pinning races against is the one that applies this very design: a concurrent
# `git pull --ff-only` fails outright while that lock is held.
#
# THE PIN IS PUBLISHED ATOMICALLY because run open is not single-entry: the
# seat's `snapshot` and a hook-routed call can both find "no pin". Both build a
# copy under a private name, then race a single `link(2)` to publish
# `plugin-pin`. The loser throws its copy away and waits for the winner's copy to
# appear; exactly one copy and one pin survive.
#
# NO `set -e` AND NO TRAILING CALL. This file is sourced by `gate.sh`, `watch.sh`
# and `feed.sh` for its definitions only; the sourcing scripts own their own
# shell options.
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`.
# `scripts/lint-bash-portability.sh` scans this directory at maxdepth 1, so this
# file is linted on arrival.

pin_file() {
  # pin_file <run-dir> — the pin's path. One spelling, so the writer and the
  # three readers cannot disagree about where it is.
  printf '%s' "$1/plugin-pin"
}

pin_read() {
  # pin_read <run-dir> <key> — the value of that `키<TAB>값` line, or empty.
  # An absent pin, an absent key and an empty value are all the same answer at
  # rc 0: every caller here treats "no value" as "not pinned", and an error
  # status would only give them a second way to say it.
  local f v
  f=$(pin_file "$1")
  [ -f "$f" ] || return 0
  v=$(awk -v k="$2" -F'\t' '$1 == k { print $2; exit }' "$f" 2>/dev/null) || v=""
  printf '%s' "$v"
}

pin_plugin_dir() {
  # pin_plugin_dir <run-dir> — the pinned plugin root, or empty.
  pin_read "$1" 'plugin-dir'
}

# ---------------------------------------------------------------------------
# GENERATIONS. The first copy `<run-dir>/plugin/cc-cmds` and its `plugin-pin`
# never change for the life of the run: that is generation 1. A run that moves
# to a newer release takes each later copy at `<run-dir>/plugin.g<N>/cc-cmds`
# (N from 2), and `plugin-generation` names the copy that is current now. It has
# the pin's `키<TAB>값` shape and is replaced whole by a rename, so a reader sees
# either the old record or the new one.
#
# WHY A SECOND FILE AND NOT AN EDITED PIN. An installed gate that predates
# generations reads `plugin-pin` and refuses any copy but the literal first one;
# leaving the pin alone lets such a caller hop into generation 1, whose code
# then hops on into the current generation.
#
# The run files the move keeps beside them — `settings-generation`,
# `settings-journal`, `repin.live`, `repin.failures`, `repin.asked`,
# `repin.state` — are written the same way: a temporary file in the run
# directory, then `mv -f`.

pin_gen_file() {
  # pin_gen_file <run-dir> — the generation record's path.
  printf '%s' "$1/plugin-generation"
}

pin__kv_get_into() {
  # pin__kv_get_into <file> <key> — PIN_KV gets the value of that `키<TAB>값`
  # line, or empty. Shell builtins only and no output: the long-running loops
  # call it on every cycle, and a command substitution there is a process.
  local f="$1" k="$2" line
  PIN_KV=""
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "${k}	"*) PIN_KV="${line#*	}"; return 0 ;;
    esac
  done < "$f"
  return 0
}

pin__kv_get() {
  # pin__kv_get <file> <key> — the value of that `키<TAB>값` line, or empty.
  pin__kv_get_into "$1" "$2"
  printf '%s' "$PIN_KV"
}

pin__kv_write() {
  # pin__kv_write <file> <key> <value> [<key> <value> ...] — replace <file> with
  # those lines. A tab or a newline inside a value would split the record, so
  # both become a space.
  local f="$1" tmp k v
  shift
  tmp="$f.tmp.$$"
  : > "$tmp" || { rm -f "$tmp"; return 1; }
  while [ $# -ge 2 ]; do
    k="$1"; v="$2"; shift 2
    v=$(printf '%s' "$v" | tr '\t\n' '  ')
    printf '%s\t%s\n' "$k" "$v" >> "$tmp" || { rm -f "$tmp"; return 1; }
  done
  mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

pin__line_write() {
  # pin__line_write <file> <line>... — replace <file> with one line per argument.
  local f="$1" tmp
  shift
  tmp="$f.tmp.$$"
  printf '%s\n' "$@" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}

pin__first_line() {
  # pin__first_line <file> — the file's first line, or empty. Builtins only.
  local line=""
  [ -f "$1" ] || return 0
  IFS= read -r line < "$1" || true
  printf '%s' "$line"
}

pin_gen_read() {
  # pin_gen_read <run-dir> <key> — a value of `plugin-generation`, or empty.
  pin__kv_get "$(pin_gen_file "$1")" "$2"
}

pin__generation_set() {
  # pin__generation_set <run-dir> — PIN_GEN gets the current generation number:
  # the record's `generation`, or 1 when there is no record or it does not hold
  # a number. Builtins only, for the loops' cycle.
  pin__kv_get_into "$1/plugin-generation" 'generation'
  case "$PIN_KV" in
    ''|*[!0-9]*|0*) PIN_GEN=1 ;;
    *) PIN_GEN="$PIN_KV" ;;
  esac
}

pin_generation() {
  # pin_generation <run-dir> — the current generation number, on stdout.
  pin__generation_set "$1"
  printf '%s' "$PIN_GEN"
}

pin_current_read() {
  # pin_current_read <run-dir> <key> — the current generation's value of a key
  # both records carry (`commit`, `tree`, `digest`, `version`, `plugin-dir`):
  # from `plugin-generation` when there is one, else from `plugin-pin`.
  if [ -f "$(pin_gen_file "$1")" ]; then
    pin_gen_read "$1" "$2"
  else
    pin_read "$1" "$2"
  fi
}

pin__dir_generation_set() {
  # pin__dir_generation_set <run-dir> <dir> — PIN_DIR_GEN gets which
  # generation's copy <dir> is: 1 for `<run-dir>/plugin/cc-cmds` and anything
  # under it, N for `<run-dir>/plugin.g<N>/cc-cmds` and anything under it, empty
  # for a directory that is not this run's copy. A spelling comparison with
  # builtins only, so a loop may call it on every cycle; the caller passes the
  # run directory the same way it spelled <dir>.
  local rd="$1" d="$2" rest n
  PIN_DIR_GEN=""
  case "$d" in
    "$rd/plugin/cc-cmds"|"$rd/plugin/cc-cmds/"*) PIN_DIR_GEN=1; return 0 ;;
    "$rd/plugin.g"*) ;;
    *) return 0 ;;
  esac
  rest="${d#"$rd/plugin.g"}"
  n="${rest%%/*}"
  case "$n" in ''|*[!0-9]*|0*|1) return 0 ;; esac
  case "${rest#"$n"}" in
    /cc-cmds|/cc-cmds/*) PIN_DIR_GEN="$n" ;;
  esac
  return 0
}

pin_dir_generation() {
  # pin_dir_generation <run-dir> <dir> — the same answer, on stdout.
  pin__dir_generation_set "$1" "$2"
  printf '%s' "$PIN_DIR_GEN"
}

PIN__OWN_KEY=""
PIN_OWN_GEN=""
pin__own_generation_set() {
  # pin__own_generation_set <run-dir> <orchestrator-dir> — PIN_OWN_GEN gets
  # which generation's copy the script in <orchestrator-dir> runs from: 1 for
  # `<run-dir>/plugin/cc-cmds/orchestrator`, N for
  # `<run-dir>/plugin.g<N>/cc-cmds/orchestrator`, empty for any other directory.
  #
  # BOTH SIDES ARE COMPARED PHYSICALLY. A script spells its own directory
  # through `cd && pwd` and the run directory comes from the state root, so under
  # a symlinked root the two spellings of one copy differ and a comparison of
  # the text would call the run's own copy a stranger. Where a process runs from
  # does not change, so the answer is kept for the pair it was asked about and a
  # loop pays for it once.
  local rdp hp
  [ "$PIN__OWN_KEY" != "$1"$'\n'"$2" ] || return 0
  PIN_OWN_GEN=""
  rdp=$(cd "$1" 2>/dev/null && pwd -P) || rdp=""
  hp=$(cd "$2" 2>/dev/null && pwd -P) || hp=""
  if [ -n "$rdp" ] && [ -n "$hp" ]; then
    pin__dir_generation_set "$rdp" "$hp"
    case "$PIN_DIR_GEN" in
      '') ;;
      1) [ "$hp" != "$rdp/plugin/cc-cmds/orchestrator" ] || PIN_OWN_GEN=1 ;;
      *) [ "$hp" != "$rdp/plugin.g$PIN_DIR_GEN/cc-cmds/orchestrator" ] || PIN_OWN_GEN="$PIN_DIR_GEN" ;;
    esac
  fi
  PIN__OWN_KEY="$1"$'\n'"$2"
}

pin_own_generation() {
  # pin_own_generation <run-dir> <orchestrator-dir> — the same answer, on stdout.
  pin__own_generation_set "$1" "$2"
  printf '%s' "$PIN_OWN_GEN"
}

pin_loop_target() {
  # pin_loop_target <run-dir> <this-orchestrator-dir> <script> — for a
  # long-running loop at the head of a cycle: the current generation's copy of
  # <script> when this loop runs another generation's copy, in PIN_LOOP_TARGET.
  #
  #   rc 0  PIN_LOOP_TARGET holds the script's path; the loop cleans up and
  #         `exec`s into it
  #   rc 1  nothing to do — this copy is current, or it is not one of the run's
  #         copies (the startup hop already decided that case)
  #   rc 2  the current copy cannot be read; the loop goes on and says so once
  #
  # The caller calls it directly, never inside a command substitution: which
  # copy the loop runs from is settled in the first cycle, and every ordinary
  # cycle after it is builtins only and starts no process, which the loops'
  # per-cycle process count holds them to. The hop target is resolved, with
  # its processes, only when the generations differ.
  local rd="$1" here="$2" s="$3" mine t
  PIN_LOOP_TARGET=""
  [ -f "$rd/plugin-pin" ] || return 1
  pin__own_generation_set "$rd" "$here"
  mine="$PIN_OWN_GEN"
  [ -n "$mine" ] || return 1
  pin__generation_set "$rd"
  [ "$PIN_GEN" != "$mine" ] || return 1
  t=$(pin_hop_target "$rd" "$here") || return 2
  [ -r "$t/$s" ] || return 2
  PIN_LOOP_TARGET="$t/$s"
}

pin_version_gt() {
  # pin_version_gt <a> <b> — rc 0 when version <a> is higher than <b>. Each is
  # three dot-separated numbers compared from the left as numbers, so `3.86.16`
  # is higher than `3.86.9`. Anything that is not that shape is never higher,
  # on either side. `10#` keeps a leading zero from reading as octal.
  local a="$1" b="$2" a1 a2 a3 b1 b2 b3 v
  case "$a" in *[!0-9.]*|.*|*.|*..*) return 1 ;; *.*.*) ;; *) return 1 ;; esac
  case "$b" in *[!0-9.]*|.*|*.|*..*) return 1 ;; *.*.*) ;; *) return 1 ;; esac
  a1="${a%%.*}"; a2="${a#*.}"; a3="${a2#*.}"; a2="${a2%%.*}"
  b1="${b%%.*}"; b2="${b#*.}"; b3="${b2#*.}"; b2="${b2%%.*}"
  case "$a3" in *.*) return 1 ;; esac
  case "$b3" in *.*) return 1 ;; esac
  for v in "$a1" "$a2" "$a3" "$b1" "$b2" "$b3"; do
    case "$v" in ''|*[!0-9]*) return 1 ;; esac
  done
  if [ "$((10#$a1))" -ne "$((10#$b1))" ]; then [ "$((10#$a1))" -gt "$((10#$b1))" ]; return; fi
  if [ "$((10#$a2))" -ne "$((10#$b2))" ]; then [ "$((10#$a2))" -gt "$((10#$b2))" ]; return; fi
  [ "$((10#$a3))" -gt "$((10#$b3))" ]
}

pin__git_obj() {
  # pin__git_obj <git 인자…> — git, reading objects as their shas name them.
  #
  # THE SOURCE CHECKOUT'S REF SPACE AND COMMON DIRECTORY ARE SHARED with every
  # linked worktree of it, a stage's segment worktree among them. Two of git's
  # history rewrites live there: `refs/replace/<sha>` makes a read of <sha>
  # return another object, and `<common-dir>/info/grafts` gives a commit other
  # parents. Either one puts code nobody reviewed under a sha that was. Every
  # git call that reads the objects a pin or a move copies, compares or merges
  # goes through here: `--no-replace-objects` turns off the first, and an empty
  # graft file the second (`--no-replace-objects` does not).
  #
  # The commit-graph file in the shared objects directory is a third: with it
  # on, git takes a commit's parents and root tree from the graph instead of
  # from the commit object, so a forged graph walks `log --first-parent` and
  # `merge-base` onto another commit. `core.commitGraph=false` reads the objects
  # themselves. Whether an object is the one its sha names is a separate
  # question git does not ask on a read: a move hashes again every object it
  # walks or copies (`pin__release_objs_verified`, `pin__tree_matches`).
  GIT_GRAFT_FILE=/dev/null git --no-optional-locks --no-replace-objects -c core.commitGraph=false "$@"
}

pin_origin_url() {
  # pin_origin_url <top> — the URL `origin` resolves to in <top>, or `-` when
  # <top> is empty, git is missing, or there is no `origin` remote (git then
  # echoes the name back).
  #
  # A URL THAT STARTS WITH `-` IS NOT A URL. The remote's configuration is shared
  # with every linked worktree of the checkout, so a stage can set `origin` to
  # `--upload-pack=<command>`; recorded and later handed to git, that value is
  # read as an option and the command runs inside the gate. It is recorded as
  # `-`, which follows nothing.
  local top="$1" u
  [ -n "$top" ] && command -v git >/dev/null 2>&1 || { printf -- '-'; return 0; }
  u=$(cd "$top" 2>/dev/null && git --no-optional-locks ls-remote --get-url origin 2>/dev/null) || u=""
  case "$u" in ''|origin|-*|*'
'*) printf -- '-' ;; *) printf '%s' "$u" ;; esac
}

pin__origin_same() {
  # pin__origin_same <top> <url> — rc 0 when <top>'s `origin` still resolves to
  # <url> and <url> itself resolves to <url> (no `insteadOf` rule redirects a
  # fetch of it elsewhere). Sets PIN_REL_DETAIL on a mismatch.
  local top="$1" url="$2" now lit
  now=$(pin_origin_url "$top")
  lit=$(cd "$top" 2>/dev/null && git --no-optional-locks ls-remote --get-url -- "$url" 2>/dev/null) || lit=""
  if [ "$now" != "$url" ]; then PIN_REL_DETAIL="origin 이 다른 곳을 가리킴"; return 1; fi
  if [ "$lit" != "$url" ]; then PIN_REL_DETAIL="고정한 URL 이 다른 곳으로 바뀌어 읽힘"; return 1; fi
  return 0
}

pin__transport_key() {
  # pin__transport_key <top> — the first configuration key of the repository at
  # <top> itself that decides how a fetch is carried, or empty. rc 1 when the
  # configuration cannot be read.
  #
  # THE REPOSITORY'S OWN FILES ONLY (`local` and `worktree` scope, with what
  # they include). They are shared with every linked worktree of the checkout,
  # so a stage can write them, and git runs what `core.sshCommand`,
  # `credential.helper` or `remote.<name>.uploadpack` names; a proxy or a
  # certificate setting decides who answers for the pinned URL. The person's
  # user and system configuration is theirs, and applies as it does to their
  # own git.
  local top="$1" all
  all=$(cd "$top" 2>/dev/null && git --no-optional-locks config --list --includes --show-scope --name-only 2>/dev/null) || return 1
  printf '%s\n' "$all" | awk -F'\t' '
    f || ($1 != "local" && $1 != "worktree") { next }
    { k = substr($0, length($1) + 2) }
    k ~ /^core\.(sshcommand|gitproxy|askpass|alternaterefscommand)$/ \
      || k ~ /^(credential|protocol)\./ \
      || k ~ /^remote\..*\.(uploadpack|vcs|proxy)$/ \
      || k ~ /^http\.(.*\.)?(proxy|sslverify|sslcainfo|sslcapath)$/ { print k; f = 1 }'
}

pin_release_find() {
  # pin_release_find <run-dir> — the newest release of this run's source, read
  # from its remote base branch. Results in globals, because the caller needs
  # several of them:
  #
  #   PIN_REL_STATE    `있음`, `fetch 실패` (the remote could not be asked or
  #                    fetched in time, the source's `origin` no longer resolves
  #                    to the URL the pin recorded, its configuration names a
  #                    transport command, or an object is not the one its sha
  #                    names) or `없음` (no source, no base, no recorded origin
  #                    URL, or no release commit on the remote branch)
  #   PIN_REL_DETAIL   for a `fetch 실패` that is not the remote's: what was wrong
  #   PIN_REL_TOP      the source repository's top level, which the release was
  #                    fetched into and is read from
  #   PIN_REL_COMMIT   the release commit
  #   PIN_REL_TREE     that commit's plugin subtree
  #   PIN_REL_VERSION  the version that subtree's `plugin.json` declares
  #
  # THE RELEASE COMMIT, NOT THE BRANCH TIP. The tip can carry merges no release
  # has taken yet, and a commit that touches `plugin.json` for another reason is
  # no release either; the last commit on the first-parent line that touched
  # `plugin.json` under a `chore(release): v…` title is the one whose version
  # number names its code. Only the
  # remote-tracking ref is moved — the person's checkout is not touched.
  #
  # THE PINNED ORIGIN ONLY. The fetch names the URL the pin recorded, never the
  # remote's name, and `origin` is checked against that URL before and after
  # it: a remote re-pointed at another repository is refused rather than
  # followed. The tip is the sha the pinned URL itself names for the branch
  # (`ls-remote`, before the fetch), never the remote-tracking ref: that ref is
  # shared with every linked worktree of the checkout, so any of them could move
  # it between the fetch and the read. A sha is a content address, but git does
  # not hash an object again when it reads one, and replace refs and grafts in
  # that same shared space make a read of the remote's sha return other
  # history. So every object read here and in `pin__archive_extract` goes
  # through `pin__git_obj`, and every one the choice rests on is hashed again.
  #
  # TWENTY SECONDS FOR THE WHOLE SEARCH. The `ls-remote` and the fetch share the
  # one limit, the fetch getting what is left of it (one second at least): the
  # caller is a boundary of the run, and a remote that hangs holds it up once.
  #
  # NO COMMAND THE CHECKOUT'S OWN CONFIGURATION NAMES RUNS. Hooks are turned off
  # for the fetch, and a transport command is refused (`pin__transport_key`).
  #
  # A recorded URL that starts with `-` is refused before any git call sees it
  # (see `pin_origin_url`), and every call that takes the URL puts `--` before it.
  local rd="$1" src b top prefix pj url tip key start limit=20
  PIN_REL_STATE='없음'; PIN_REL_DETAIL=''; PIN_REL_TOP=''; PIN_REL_COMMIT=''; PIN_REL_TREE=''; PIN_REL_VERSION=''
  src=$(pin_read "$rd" 'source')
  b=$(pin_read "$rd" 'base-branch')
  url=$(pin_read "$rd" 'origin-url')
  [ -n "$src" ] && [ -n "$b" ] && [ "$b" != '-' ] || return 0
  [ -n "$url" ] && [ "$url" != '-' ] || return 0
  case "$url" in
    -*) PIN_REL_STATE='fetch 실패'; PIN_REL_DETAIL='고정한 URL 이 옵션 모양'; return 0 ;;
  esac
  command -v git >/dev/null 2>&1 || return 0
  top=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-toplevel 2>/dev/null) || top=""
  [ -n "$top" ] || return 0
  prefix=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-prefix 2>/dev/null) || prefix=""
  if ! pin__origin_same "$top" "$url"; then
    PIN_REL_STATE='fetch 실패'
    return 0
  fi
  key=$(pin__transport_key "$top") || key='(설정을 읽지 못함)'
  if [ -n "$key" ]; then
    PIN_REL_STATE='fetch 실패'
    PIN_REL_DETAIL="소스 레포의 설정이 전송 방식을 정함: $key"
    return 0
  fi
  start=$SECONDS
  tip=$(pin__remote_sha_bounded "$top" "$url" "$b" "$limit")
  case "$tip" in
    '') PIN_REL_STATE='fetch 실패'; return 0 ;;
    -) return 0 ;;
  esac
  limit=$((limit - (SECONDS - start)))
  [ "$limit" -ge 1 ] || limit=1
  if ! pin__fetch_bounded "$top" "$b" "$url" "$limit" \
     || ! ( cd "$top" 2>/dev/null && pin__git_obj cat-file -e "$tip^{commit}" ) >/dev/null 2>&1; then
    PIN_REL_STATE='fetch 실패'
    return 0
  fi
  if ! pin__origin_same "$top" "$url"; then
    PIN_REL_STATE='fetch 실패'
    return 0
  fi
  pj="${prefix}.claude-plugin/plugin.json"
  # `--grep` matches any line of a message, so the title is asked again.
  # `--no-show-signature`: `log.showSignature` in the shared configuration would
  # run the `gpg.program` it names.
  PIN_REL_COMMIT=$(cd "$top" 2>/dev/null && pin__git_obj log --no-show-signature --first-parent --basic-regexp --grep='^chore(release): v' --format='%H %s' "$tip" -- "$pj" 2>/dev/null \
    | awk '!d && index($0, $1 " chore(release): v") == 1 { print $1; d = 1 }') || PIN_REL_COMMIT=""
  [ -n "$PIN_REL_COMMIT" ] || return 0
  # The release commit is on the tip's own history, read from the objects.
  if ! ( cd "$top" 2>/dev/null && pin__git_obj merge-base --is-ancestor "$PIN_REL_COMMIT" "$tip" ) >/dev/null 2>&1; then
    PIN_REL_COMMIT=''
    return 0
  fi
  if [ -n "$prefix" ]; then
    PIN_REL_TREE=$(cd "$top" 2>/dev/null && pin__git_obj rev-parse --verify --quiet "$PIN_REL_COMMIT:${prefix%/}" 2>/dev/null) || PIN_REL_TREE=""
  else
    PIN_REL_TREE=$(cd "$top" 2>/dev/null && pin__git_obj rev-parse --verify --quiet "$PIN_REL_COMMIT^{tree}" 2>/dev/null) || PIN_REL_TREE=""
  fi
  [ -n "$PIN_REL_TREE" ] || { PIN_REL_COMMIT=''; return 0; }
  # EVERY COMMIT THE WALK COULD READ, AND THE OBJECTS ON THE WAY TO THE SUBTREE
  # AND `plugin.json`, HASHED AGAIN. The objects directory is shared with the
  # checkout's linked worktrees, and a fetch does not receive an object whose
  # sha is already there, so another commit written under the release's sha
  # would be read as the release. An object that does not hash to its sha is
  # `fetch 실패`, not a candidate. All of the tip's history is checked, not the
  # part since the current pin: which commits that part holds is itself read
  # from the same objects.
  if ! pin__release_objs_verified "$top" "$tip" "$PIN_REL_COMMIT" "$prefix" "$pj"; then
    PIN_REL_COMMIT=''; PIN_REL_TREE=''
    PIN_REL_STATE='fetch 실패'
    PIN_REL_DETAIL='소스 레포의 객체가 제 sha 와 다름'
    return 0
  fi
  # `cat-file blob` and not `show`, which runs a `diff.<name>.textconv` command.
  PIN_REL_VERSION=$(cd "$top" 2>/dev/null && pin__git_obj cat-file blob "$PIN_REL_COMMIT:$pj" 2>/dev/null \
    | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n '1p') || PIN_REL_VERSION=""
  PIN_REL_TOP="$top"
  PIN_REL_STATE='있음'
}

pin__release_objs_verified() {
  # pin__release_objs_verified <top> <tip> <commit> <prefix> <plugin.json path>
  # — rc 0 when every commit reachable from <tip>, <commit>'s root tree, each
  # tree on <prefix>, the `.claude-plugin` tree under it and the `plugin.json`
  # blob are present in the repository at <top> and hash to the sha they are
  # read under.
  local repo="$1" tip="$2" c="$3" prefix="$4" pj="$5" names out want rest p comp rc=1
  names=$(mktemp "${TMPDIR:-/tmp}/cc-pin-objs.XXXXXX") || return 1
  out=$(mktemp "${TMPDIR:-/tmp}/cc-pin-objb.XXXXXX") || { rm -f "$names"; return 1; }
  if ( cd "$repo" 2>/dev/null && pin__git_obj rev-list "$tip" ) >"$names" 2>/dev/null; then
    {
      printf '%s^{tree}\n' "$c"
      rest="${prefix%/}"; p=""
      while [ -n "$rest" ]; do
        comp="${rest%%/*}"
        p="${p:+$p/}$comp"
        printf '%s:%s\n' "$c" "$p"
        if [ "$rest" = "$comp" ]; then rest=""; else rest="${rest#*/}"; fi
      done
      printf '%s:%s\n' "$c" "${prefix}.claude-plugin" "$c" "$pj"
    } >>"$names"
    want=$(wc -l <"$names" | tr -d ' ')
    if ( cd "$repo" 2>/dev/null && pin__git_obj cat-file --batch ) <"$names" >"$out" 2>/dev/null \
       && perl -e '
         use strict; use warnings; use Digest::SHA;
         my $want = shift; my $k = 0; binmode STDIN;
         while (defined(my $h = <STDIN>)) {
           $h =~ /\A([0-9a-f]+) (blob|tree|commit|tag) ([0-9]+)\n\z/ or exit 1;
           my ($oid, $t, $n) = ($1, $2, $3); my $body = "";
           while (length($body) < $n) {
             my $r = read(STDIN, $body, $n - length($body), length($body));
             exit 1 unless $r;
           }
           my $nl = ""; read(STDIN, $nl, 1) == 1 && $nl eq "\n" or exit 1;
           my $d = Digest::SHA->new(length($oid) == 64 ? 256 : 1);
           $d->add("$t $n\0"); $d->add($body);
           $d->hexdigest eq $oid or exit 1;
           $k++;
         }
         exit($k == $want && $k > 1 ? 0 : 1);
       ' "$want" <"$out" 2>/dev/null; then
      rc=0
    fi
  fi
  rm -f "$names" "$out"
  return "$rc"
}

pin_follow_of() {
  # pin_follow_of <src-plugin-dir> <base-branch> — `<follow><TAB><reason>` for a
  # pin taken from <src-plugin-dir>, decided once at pin time.
  #
  # `릴리스` ONLY FOR THE MAIN CHECKOUT ON A BRANCH OF A KNOWN BASE. A linked
  # worktree and a separate clone with no known base are the two shapes the
  # experimental runs pinned from; a source that is not git (another run's copy
  # among them) and a detached HEAD name no branch a release could follow. An
  # uncommitted change in the checkout is not asked about: it does not make the
  # run an experiment. The test seam pins with base `-`, so it is `고정` too.
  local src="$1" b="$2" gd cd gdp cdp
  if ! command -v git >/dev/null 2>&1; then printf '고정\t비git'; return 0; fi
  gd=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --path-format=absolute --git-dir 2>/dev/null) || gd=""
  if [ -z "$gd" ]; then printf '고정\t비git'; return 0; fi
  cd=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || cd=""
  gdp=$(cd "$gd" 2>/dev/null && pwd -P) || gdp=""
  cdp=$(cd "$cd" 2>/dev/null && pwd -P) || cdp=""
  if [ -z "$gdp" ] || [ "$gdp" != "$cdp" ]; then printf '고정\t링크된 워크트리'; return 0; fi
  if [ -z "$b" ] || [ "$b" = '-' ]; then printf '고정\t베이스 미상'; return 0; fi
  if ! ( cd "$src" 2>/dev/null && git --no-optional-locks symbolic-ref -q HEAD ) >/dev/null 2>&1; then
    printf '고정\t떨어진 HEAD'; return 0
  fi
  printf '릴리스\t메인 워크트리'
}

pin__archive_extract() {
  # pin__archive_extract <top> <tree> <dst> — unpack tree object <tree> of the
  # repository at <top> into <dst> with `git archive`. Fails when either side of
  # the pipe fails or when nothing came out.
  #
  # RUN FROM THE TOP LEVEL, NOT FROM THE SUBTREE. `git archive` applies the
  # current directory's path prefix to whatever tree it is given, so the same
  # command run from `plugins/cc-cmds` looks for `plugins/cc-cmds/` INSIDE that
  # subtree's own tree object and matches nothing. The result was an empty
  # archive, an empty copy, and a pin whose digest agreed with it — a
  # self-consistent record of nothing, which no comparison catches. The
  # emptiness check is the second half of that repair.
  #
  # NO COMMAND THE CHECKOUT'S CONFIGURATION NAMES RUNS HERE
  # (`pin__conversions_off`), and `pin__git_obj` keeps a replace ref in the
  # checkout's shared ref space from swapping <tree> for another one. What a
  # stage can still change is what comes out: `<common-dir>/info/attributes`
  # may leave a file out or rewrite its bytes. A move compares the result with
  # the tree (`pin__tree_matches`); a run being opened does not.
  local top="$1" tree="$2" dst="$3" st
  case "$tree" in ''|*[!0-9a-f]*) return 1 ;; esac
  mkdir -p "$dst" || return 1
  ( cd "$top" 2>/dev/null && pin__conversions_off && pin__git_obj archive --format=tar "$tree" ) 2>/dev/null \
    | tar -xf - -C "$dst" 2>/dev/null && st="${PIPESTATUS[*]}" || st="${PIPESTATUS[*]}"
  [ "$st" = '0 0' ] && [ -n "$(ls -A "$dst" 2>/dev/null)" ]
}

pin__conversions_off() {
  # pin__conversions_off — for the subshell that is about to run `git archive`
  # in the current repository: configuration, exported to that git alone, that
  # turns off the conversions a checkout passes each file through.
  #
  # `git archive` runs a `filter.<name>.smudge` or `.process` command on every
  # file an attribute sends it, and both the command and the attribute come from
  # files in the checkout's shared `.git`, which a stage can write. The command
  # would run in the gate. So every filter the configuration names gets empty
  # commands and is not required, the attribute file it names is dropped, and
  # no line ending is converted.
  #
  # THE ENVIRONMENT AND NOT `-c`: a filter's name may hold `=`, where `-c` would
  # cut the key. The entries go after any the caller's environment already has.
  local n="${GIT_CONFIG_COUNT:-0}" names k name rc=0
  case "$n" in *[!0-9]*) n=0 ;; esac
  names=$(git --no-optional-locks config --name-only --get-regexp '^filter\.' 2>/dev/null) || rc=$?
  # 1 is git's answer for "no such key"; anything else is a failed reading.
  [ "$rc" -le 1 ] || return 1
  export GIT_CONFIG_KEY_$n='core.attributesFile' GIT_CONFIG_VALUE_$n='/dev/null'; n=$((n + 1))
  export GIT_CONFIG_KEY_$n='core.autocrlf' GIT_CONFIG_VALUE_$n='false'; n=$((n + 1))
  export GIT_CONFIG_KEY_$n='core.eol' GIT_CONFIG_VALUE_$n='lf'; n=$((n + 1))
  while IFS= read -r k; do
    case "$k" in filter.*.*) name="${k%.*}" ;; *) continue ;; esac
    export "GIT_CONFIG_KEY_$n=$name.smudge" "GIT_CONFIG_VALUE_$n="; n=$((n + 1))
    export "GIT_CONFIG_KEY_$n=$name.process" "GIT_CONFIG_VALUE_$n="; n=$((n + 1))
    export "GIT_CONFIG_KEY_$n=$name.required" "GIT_CONFIG_VALUE_$n=false"; n=$((n + 1))
  done <<EOF
$names
EOF
  export GIT_CONFIG_COUNT="$n"
}

pin__tree_matches() {
  # pin__tree_matches <top> <tree> <dir> — rc 0 when <dir> holds exactly tree
  # object <tree> of the repository at <top>: the same names, each file's bytes
  # and executable bit, each link's target, and nothing besides.
  #
  # EVERY TREE AND BLOB IS HASHED AGAIN FIRST, <tree> itself included. The
  # checkout's objects directory is shared with its linked worktrees and git
  # does not hash an object it reads, so an object file rewritten in place would
  # otherwise agree with the copy taken from it. Modes are `100644` and
  # `100755` files and `120000` links; a submodule entry is an empty directory.
  local top="$1" tree="$2" dst="$3" lst blobs rc=1
  case "$tree" in ''|*[!0-9a-f]*) return 1 ;; esac
  [ -d "$dst" ] || return 1
  lst=$(mktemp "${TMPDIR:-/tmp}/cc-pin-tree.XXXXXX") || return 1
  blobs=$(mktemp "${TMPDIR:-/tmp}/cc-pin-blobs.XXXXXX") || { rm -f "$lst"; return 1; }
  # `--full-tree`: `ls-tree` applies the current directory's path prefix too.
  if ( cd "$top" 2>/dev/null && pin__git_obj ls-tree -r -t -z --full-tree "$tree" ) >"$lst" 2>/dev/null \
     && { printf '%s\n' "$tree"; perl -0ne 'print "$1\n" if /^[0-7]+ (?:blob|tree) ([0-9a-f]+)\t/' "$lst"; } \
        | ( cd "$top" 2>/dev/null && pin__git_obj cat-file --batch ) >"$blobs" 2>/dev/null \
     && perl -e '
       use strict; use warnings; use Digest::SHA;
       my ($lst, $blobs, $dst, $root) = @ARGV;
       my %want;
       open(my $L, "<", $lst) or exit 1; binmode $L;
       my @e = do { local $/ = "\0"; <$L> }; close $L;
       open(my $B, "<", $blobs) or exit 1; binmode $B;
       sub obj {
         my ($oid, $t) = @_;
         my $h = do { local $/ = "\n"; <$B> };
         defined $h && $h =~ /\A([0-9a-f]+) (\w+) ([0-9]+)\n\z/ && $1 eq $oid && $2 eq $t or exit 1;
         my $n = $3; my $body = "";
         while (length($body) < $n) {
           my $r = read($B, $body, $n - length($body), length($body));
           exit 1 unless $r;
         }
         my $nl = ""; read($B, $nl, 1) == 1 && $nl eq "\n" or exit 1;
         my $d = Digest::SHA->new(length($oid) == 64 ? 256 : 1);
         $d->add("$t $n\0"); $d->add($body);
         $d->hexdigest eq $oid or exit 1;
         return $body;
       }
       obj($root, "tree");
       for my $e (@e) {
         $e =~ s/\0\z//;
         $e =~ /\A([0-7]+) (\w+) ([0-9a-f]+)\t(.+)\z/s or exit 1;
         my ($mode, $type, $oid, $path) = ($1, $2, $3, $4);
         for my $c (split m{/}, $path, -1) { exit 1 if $c eq "" || $c eq "." || $c eq ".."; }
         my $abs = "$dst/$path";
         $want{$path} = 1;
         if ($type eq "commit" || $type eq "tree") {
           obj($oid, "tree") if $type eq "tree";
           exit 1 unless -d $abs && !-l $abs;
           next;
         }
         exit 1 unless $type eq "blob";
         my $body = obj($oid, "blob");
         if ($mode eq "120000") {
           exit 1 unless -l $abs && readlink($abs) eq $body;
           next;
         }
         exit 1 unless $mode eq "100644" || $mode eq "100755";
         exit 1 unless !-l $abs && -f $abs;
         my @st = stat($abs) or exit 1;
         exit 1 unless !!($st[2] & 0100) == !!($mode eq "100755");
         open(my $F, "<", $abs) or exit 1; binmode $F;
         my $got = do { local $/; <$F> }; close $F;
         $got = "" unless defined $got;
         exit 1 unless $got eq $body;
       }
       exit 1 unless eof($B);
       my @dirs = ("");
       while (defined(my $d = shift @dirs)) {
         opendir(my $D, $d eq "" ? $dst : "$dst/$d") or exit 1;
         for my $n (readdir $D) {
           next if $n eq "." || $n eq "..";
           my $p = $d eq "" ? $n : "$d/$n";
           exit 1 unless $want{$p};
           push @dirs, $p if -d "$dst/$p" && !-l "$dst/$p";
         }
         closedir $D;
       }
     ' "$lst" "$blobs" "$dst" "$tree" 2>/dev/null; then
    rc=0
  fi
  rm -f "$lst" "$blobs"
  return "$rc"
}

pin_state_write() {
  # pin_state_write <run-dir> <result> <candidate-version> <reason> — the last
  # outcome a boundary reached, for `pins.sh` and the morning. <result> is
  # `이동` or `보류`. <reason> is one word of the hold vocabulary and nothing
  # else: a reason the ledger's `버전 이동` row carries, or `fetch 실패`,
  # `산 실행` or `원장 변동`, which are written here only. What lay behind it
  # goes to a warning.
  pin__kv_write "$1/repin.state" 'result' "$2" 'candidate-version' "${3:--}" \
    'reason' "${4:--}" 'at' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}

pin_digest() {
  # pin_digest <dir> — a content digest over every regular file: the per-file
  # digests (which carry the names, so a rename is a change) in `LC_ALL=C` order,
  # hashed again.
  #
  # THE SAME FUNCTION IS USED BY THE WRITER AND BY ANYONE VERIFYING A RESTORE.
  # A second spelling of "hash this tree" is a value that disagrees with the one
  # recorded, and the recorded one is what a restore is checked against.
  #
  # The load set is left out: it is built inside the copy from the copy's own
  # files, no source tree carries it, and the pin records its identifier apart.
  local d="$1"
  [ -d "$d" ] || return 0
  ( cd "$d" 2>/dev/null || exit 0
    find . -path ./orchestrator/load-set.d -prune -o -type f -print | LC_ALL=C sort \
      | while IFS= read -r f; do shasum -a 256 "$f"; done \
      | shasum -a 256 | cut -d' ' -f1 )
}

PIN_LOAD_SET='-'
PIN_LOAD_SET_REASON='-'
pin_load_set_make() {
  # pin_load_set_make <plugin dir> — build the copy's load set with the copy's
  # own `load-set.sh`, which is the one that knows what the copy's `gate.sh`
  # reads. PIN_LOAD_SET is the set's identifier, or `-` with one line in
  # PIN_LOAD_SET_REASON. Always 0: a copy without a set is read whole.
  #
  # Called after the digest and after any comparison with the source's tree, both
  # of which are about the files the source carries.
  local d="$1/orchestrator" say rc=0
  PIN_LOAD_SET='-' PIN_LOAD_SET_REASON='-'
  if [ ! -f "$d/load-set.sh" ]; then
    rm -rf "$d/load-set.d"
    PIN_LOAD_SET_REASON='이 버전에는 적재 세트를 만드는 파일이 없습니다'
    return 0
  fi
  say=$("${BASH:-/bin/bash}" "$d/load-set.sh" build "$d" 2>/dev/null </dev/null) || rc=$?
  say=${say%%$'\n'*}
  if [ "$rc" = 0 ] && [ -n "$say" ]; then
    PIN_LOAD_SET=$say
  else
    rm -rf "$d/load-set.d"
    say=${say//$'\t'/ }
    PIN_LOAD_SET_REASON=${say:-적재 세트를 만들지 못했습니다}
  fi
  return 0
}

pin__first_copy_confined() {
  # pin__first_copy_confined <run-dir> <plugin-dir> — 0 when the pin's
  # `plugin-dir` names this run's first copy, 1 when it names anything else.
  # `pin_hop_target` says why the spelling and the physical path are both asked.
  local rd="$1" pd="$2" ep pp epp rdp
  ep="$rd/plugin/cc-cmds"
  if [ "$pd" != "$ep" ]; then
    pp=$(cd "$pd" 2>/dev/null && pwd -P) || pp=""
    epp=$(cd "$ep" 2>/dev/null && pwd -P) || epp=""
    if [ -z "$pp" ] || [ -z "$epp" ] || [ "$pp" != "$epp" ]; then return 1; fi
  fi
  # THE CONFINEMENT ALSO HOLDS WHEN THE SPELLING IS RIGHT, and that is the branch
  # it was missing. The block above runs only when the pin's text already DIFFERS
  # from the expected literal, so a pin that writes `<run-dir>/plugin/cc-cmds`
  # exactly asked the filesystem nothing — and `<run-dir>/plugin` being a symlink
  # to an outside tree was enough to make a `cd` follow it, find a `gate.sh`
  # beyond the link, and accept bytes that live nowhere near this run. The check
  # was weakest against the attacker it exists to stop: the one who spells the
  # pin correctly.
  #
  # RESOLVING BOTH SIDES WOULD NOT CATCH IT — `pd` and `ep` are the SAME STRING
  # there, so resolving each gives the same answer whatever the link does. The
  # property that actually has to hold is CONTAINMENT: the pin's target must
  # resolve to the run directory's own physical path plus the literal tail. That
  # is derived from `$rd` here rather than from `$ep`, because `$ep` is exactly
  # the path the link diverts.
  #
  # AN ABSENT COPY PASSES. `pp` is empty when the target does not exist, and that
  # state is the distinct, recoverable one `pin_hop_target` answers with rc 2 —
  # refusing it here would change what the refusal tells the reader to do.
  rdp=$(cd "$rd" 2>/dev/null && pwd -P) || rdp=""
  [ -n "$rdp" ] || rdp="$rd"
  pp=$(cd "$pd" 2>/dev/null && pwd -P) || pp=""
  [ -z "$pp" ] || [ "$pp" = "$rdp/plugin/cc-cmds" ]
}

pin_hop_refusal() {
  # pin_hop_refusal <run-dir> <2|3> [<speaker>] — the sentence for that answer of
  # `pin_hop_target`, naming the file that caused it and how to get past it.
  # Without a speaker it is what the gate stops with; with one it is the warning
  # of a loop that goes on from the installed code.
  #
  # TWO FILES CAN CAUSE EITHER ANSWER, and the way out differs. Removing
  # `plugin-generation` puts the run back on its first copy; removing
  # `plugin-pin` when only the later copy is wrong would drop the whole pin.
  local rd="$1" rc="$2" who="${3:-}" f gn=""
  f="$rd/plugin-pin"
  if [ -f "$rd/plugin-generation" ] && pin__first_copy_confined "$rd" "$(pin_plugin_dir "$rd")"; then
    f="$rd/plugin-generation"
    gn=$(pin_gen_read "$rd" 'generation')
  fi
  case "${who:+말}:$rc:${f##*/}" in
    :2:plugin-pin) printf 'plugin-pin is present but the copy is not: %s — recovery: rm "%s"' "$f" "$f" ;;
    :3:plugin-pin) printf "plugin-pin points at something that is not this run's copy: %s — it is not a pin this run published, so nothing is executed" "$f" ;;
    :2:*) printf 'plugin-generation names generation %s but that copy is not there: %s — recovery: rm "%s" (the run goes back to its first copy)' "${gn:--}" "$f" "$f" ;;
    :3:*) printf "plugin-generation names generation %s, which is not this run's copy of it: %s — nothing is executed; recovery: rm \"%s\" (the run goes back to its first copy)" "${gn:--}" "$f" "$f" ;;
    *:2:plugin-pin) printf '%s: plugin-pin 은 있는데 사본이 없습니다: %s — 설치본 코드로 계속합니다' "$who" "$f" ;;
    *:3:plugin-pin) printf '%s: plugin-pin 이 이 런의 사본이 아닌 곳을 가리킵니다: %s — 설치본 코드로 계속합니다' "$who" "$f" ;;
    *:2:*) printf '%s: plugin-generation 이 가리키는 세대 %s 의 사본이 없습니다: %s (첫 사본으로 되돌리려면 rm "%s") — 설치본 코드로 계속합니다' "$who" "${gn:--}" "$f" "$f" ;;
    *) printf '%s: plugin-generation 의 세대 %s 이 이 런의 사본이 아닌 곳을 가리킵니다: %s (첫 사본으로 되돌리려면 rm "%s") — 설치본 코드로 계속합니다' "$who" "${gn:--}" "$f" "$f" ;;
  esac
}

pin_hop_target() {
  # pin_hop_target <run-dir> <this-orchestrator-dir> — the orchestrator
  # directory to hop into, on stdout.
  #
  #   rc 0  print the target; the caller `exec`s into it
  #   rc 1  nothing to do — no pin, or this process is ALREADY the copy
  #   rc 2  the pin names a copy that is not there; the caller stops
  #   rc 3  the pin names somewhere that is not this run's copy; the caller stops
  #
  # THE PIN MAY ONLY NAME THIS RUN'S OWN COPY, AND THAT IS A CONFINEMENT AND NOT
  # A TIDINESS CHECK. This function chooses which `gate.sh` executes, and it is
  # consulted before the manifest is validated, before the paths are derived and
  # before the grant is checked — so a pin planted anywhere a caller can point a
  # run directory at would replace the very program that performs all of those
  # checks, and the ledger row, the grading and the cutpoint comparison would go
  # with it. `pin_take` always writes the literal `<run-dir>/plugin/cc-cmds`, so
  # requiring that value back is the whole of the check.
  #
  # SPELLING IS A FAST REFUSAL; THE PHYSICAL CHECK IS UNCONDITIONAL. A pin whose
  # text differs from the expected literal is answered by the spelling comparison
  # and, failing that, by resolving both sides. But a pin whose text is RIGHT
  # still has to be confined, because the path it names can be diverted by a
  # symlink under the run directory — so the target is resolved and required to
  # sit at the run directory's own physical path in every branch. The physical
  # comparison needs the target to exist, and "the copy is gone" is the state rc 2
  # already names; that state is therefore left to rc 2 rather than folded in
  # here, which would change what the refusal tells the reader to do.
  #
  # THE LOOP GUARD IS rc 1 AND NOT AN ERROR. The copy's own gate re-enters this
  # function on every call, and a target equal to where we already are would be
  # an `exec` into ourselves forever. Compared physically: the run directory sits
  # under `/var` on this platform, which is a symlink, so the two spellings of
  # one directory are different strings.
  local rd="$1" here="$2" pd tp hp rdp
  [ -f "$(pin_file "$rd")" ] || return 1
  pd=$(pin_plugin_dir "$rd")
  [ -n "$pd" ] || return 1
  pin__first_copy_confined "$rd" "$pd" || return 3
  rdp=$(cd "$rd" 2>/dev/null && pwd -P) || rdp=""
  [ -n "$rdp" ] || rdp="$rd"
  # THE CURRENT GENERATION REPLACES THE TARGET BEFORE THE LAST TWO QUESTIONS.
  # "Am I already the copy?" and "is the copy there?" are asked of the final
  # target. Asked of generation 1 first, a generation-1 process would never see
  # the record, and a later generation's process would hop back to 1 and
  # `exec` round and round. The one accepted spelling is
  # `<run-dir>/plugin.g<N>/cc-cmds` with N the record's own `generation`, and
  # it is confined to the run directory's physical path like the pin is.
  if [ -f "$(pin_gen_file "$rd")" ]; then
    local gn gd gp
    gn=$(pin_gen_read "$rd" 'generation')
    gd=$(pin_gen_read "$rd" 'plugin-dir')
    case "$gn" in ''|*[!0-9]*|0*|1) return 3 ;; esac
    if [ "$gd" != "$rd/plugin.g$gn/cc-cmds" ]; then
      gp=$(cd "$gd" 2>/dev/null && pwd -P) || gp=""
      [ -n "$gp" ] && [ "$gp" = "$rdp/plugin.g$gn/cc-cmds" ] || return 3
    fi
    gp=$(cd "$gd" 2>/dev/null && pwd -P) || gp=""
    if [ -n "$gp" ] && [ "$gp" != "$rdp/plugin.g$gn/cc-cmds" ]; then return 3; fi
    pd="$gd"
  fi
  tp=$(cd "$pd/orchestrator" 2>/dev/null && pwd -P) || tp=""
  hp=$(cd "$here" 2>/dev/null && pwd -P) || hp="$here"
  if [ -n "$tp" ] && [ "$tp" = "$hp" ]; then return 1; fi
  if [ ! -f "$pd/orchestrator/gate.sh" ]; then return 2; fi
  printf '%s' "$pd/orchestrator"
  return 0
}

pin__copy_bracket() {
  # pin__copy_bracket <src> <dst> — `cp -R` between two checks that the source
  # did not move: `index.lock` absent and HEAD unchanged, before and after.
  #
  # Three attempts, then failure. A torn copy is never accepted — measured over
  # 800 concurrent-checkout trials, the bracket admitted 169 copies and none of
  # them were torn — but a fast enough checkout loop can burn all three
  # attempts, and the caller treats that as a hard stop rather than taking the
  # third copy on faith.
  local src="$1" dst="$2" i=0 lock h1 h2 ok
  lock=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --git-path index.lock 2>/dev/null) || lock=""
  if [ -n "$lock" ]; then
    case "$lock" in
      /*) ;;
      *) lock="$src/$lock" ;;
    esac
  fi
  while [ "$i" -lt 3 ]; do
    i=$((i + 1))
    if [ -n "$lock" ] && [ -e "$lock" ]; then
      sleep 1
      continue
    fi
    h1=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse HEAD 2>/dev/null) || h1=""
    rm -rf "$dst"
    mkdir -p "$dst" || return 1
    ok=1
    cp -R "$src/." "$dst/" 2>/dev/null || ok=0
    if [ "$ok" = 1 ] && [ -n "$lock" ] && [ -e "$lock" ]; then ok=0; fi
    if [ "$ok" = 1 ]; then
      h2=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse HEAD 2>/dev/null) || h2=""
      [ "$h1" = "$h2" ] || ok=0
    fi
    if [ "$ok" = 1 ]; then return 0; fi
    rm -rf "$dst"
  done
  return 1
}

pin__tracked_dirty() {
  # pin__tracked_dirty <src> — how many tracked paths under the subtree differ
  # from HEAD (staged or not), as one number; empty when <src> is not inside a
  # git work tree or git fails.
  #
  # UNTRACKED ENTRIES DO NOT COUNT. A tool's output directory left in the
  # subtree (`.playwright-cli/` from a browser session is the observed one) is
  # not part of any commit, and `git archive` would leave it out anyway, so it
  # says nothing about whether the committed tree names the bytes being pinned.
  # Counting it sent every pin down the copy path for as long as the directory
  # existed.
  #
  # Kept free of `run.sh` helpers: this file is sourced on its own by entry
  # points that never load `run.sh`.
  local out
  command -v git >/dev/null 2>&1 || return 0
  out=$(cd "$1" 2>/dev/null && git --no-optional-locks status --porcelain --untracked-files=no -- . 2>/dev/null) || return 0
  if [ -z "$out" ]; then
    printf '0'
  else
    printf '%s\n' "$out" | awk 'END { printf "%d", NR }'
  fi
}

pin__copy_index_names() {
  # pin__copy_index_names <src> <dst> — rename every entry of the copy <dst> whose
  # name differs from the index's spelling of the same path only in Unicode
  # normalisation, so the copy carries the names `git archive` would have
  # written. Prints `<renamed> <unmatched>`, or `미상 미상` when the names could
  # not be read or compared.
  #
  # WHY THE COPY NEEDS THIS. `cp -R` writes the names it reads from disk, and a
  # Korean file name created on this host is stored decomposed (NFD) while the
  # index — and every tree object — holds it composed (NFC). A pin taken by
  # `cp -R` therefore differed in name bytes from a pin of the same commit taken
  # by `git archive`, and the copy's file names disagreed with every NFC literal
  # that refers to them.
  #
  # The map is keyed by the NFC form of each path, built from the index paths
  # and every parent directory of them. The walk goes top down and renames a
  # directory before it descends, so a child is looked up under its parent's
  # final name. A rename goes through a temporary name in the same directory,
  # because on a normalisation-insensitive file system the target name already
  # resolves to the entry being renamed and a direct `rename(2)` does nothing.
  # A name that is not valid UTF-8 is keyed by its own bytes. An entry the map
  # does not hold (an untracked file) is never touched. When the target name is
  # already taken by a different entry, or a rename fails, the entry keeps its
  # name and counts as unmatched. Nothing here fails the pin.
  local src="$1" dst="$2" res
  command -v perl >/dev/null 2>&1 || { printf '미상 미상'; return 0; }
  res=$(cd "$src" 2>/dev/null && perl -MUnicode::Normalize -MEncode -e '
    use strict; use warnings;
    my $dst = shift @ARGV;
    sub canon {
      my $b = shift;
      my $s = eval { Encode::decode("UTF-8", $b, Encode::FB_CROAK() | Encode::LEAVE_SRC()) };
      return $b unless defined $s;
      return Encode::encode("UTF-8", Unicode::Normalize::NFC($s));
    }
    open(my $ls, "-|", "git", "--no-optional-locks", "ls-files", "-z", "--", ".") or exit 0;
    local $/; my $all = <$ls>; close($ls) or exit 0;
    $all = "" unless defined $all;
    my %want;
    for my $p (split /\0/, $all) {
      next if $p eq "";
      my @parts = split m{/}, $p;
      my $k = "";
      for my $c (@parts) {
        $k = $k eq "" ? canon($c) : "$k/" . canon($c);
        $want{$k} = $c unless exists $want{$k};
      }
    }
    my ($renamed, $unmatched, $seq) = (0, 0, 0);
    my $walk;
    $walk = sub {
      my ($abs, $key) = @_;
      opendir(my $dh, $abs) or return;
      my @names = grep { $_ ne "." && $_ ne ".." } readdir($dh);
      closedir($dh);
      for my $n (@names) {
        my $k = $key eq "" ? canon($n) : "$key/" . canon($n);
        next unless exists $want{$k};
        my $name = $n;
        my $w = $want{$k};
        if ($w ne $n) {
          my @from = lstat("$abs/$n");
          my @to = lstat("$abs/$w");
          if (@to && (!@from || $to[0] != $from[0] || $to[1] != $from[1])) {
            $unmatched++;
          } else {
            my $tmp = "$abs/.cc-pin-rename.$$." . $seq++;
            if (rename("$abs/$n", $tmp)) {
              if (rename($tmp, "$abs/$w")) { $renamed++; $name = $w; }
              else { rename($tmp, "$abs/$n"); $unmatched++; }
            } else {
              $unmatched++;
            }
          }
        }
        $walk->("$abs/$name", $k) if -d "$abs/$name" && !-l "$abs/$name";
      }
    };
    $walk->($dst, "");
    print "$renamed $unmatched";
  ' "$dst" 2>/dev/null) || res=""
  case "$res" in
    [0-9]*' '[0-9]*) printf '%s' "$res" ;;
    *) printf '미상 미상' ;;
  esac
}

pin__fetch_bounded() {
  # pin__fetch_bounded <top> <branch> [<from>] [<seconds>] — fetch one branch of
  # `origin` into its remote-tracking ref, killed after <seconds> (20 when not
  # given). rc 0 only when the fetch itself succeeded in time. <from> names
  # where the branch comes from (a URL); it defaults to the remote `origin`,
  # whose configured URL is then read at fetch time.
  #
  # A SHELL WATCHDOG, NOT `timeout(1)`: stock macOS does not ship it. The fetch
  # runs in the background as an `exec`ed subshell, so `$!` is git's own pid; the
  # watchdog sleeps, then sends TERM to git's direct children (the transport
  # helper or ssh a hanging remote is stuck in) and to git. A fetch that ends
  # first has its watchdog taken down with the watchdog's own sleep, so no
  # sleeper outlives the call.
  #
  # NO REPLACE REF AND NO GRAFT, for `pin__git_obj`'s reason: with either, git
  # may take an object the remote offers for one it already has and never
  # receive it. The environment and not that function, because `exec` needs the
  # program itself.
  local top="$1" b="$2" from="${3:-origin}" fpid wpid rc limit="${4:-20}"
  ( cd "$top" 2>/dev/null || exit 1
    GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null \
      exec git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.commitGraph=false \
      fetch --quiet --no-tags -- "$from" "+refs/heads/$b:refs/remotes/origin/$b" ) </dev/null >/dev/null 2>&1 &
  fpid=$!
  ( s=""
    trap 'if [ -n "$s" ]; then kill "$s" 2>/dev/null; fi; exit 0' TERM
    sleep "$limit" &
    s=$!
    wait "$s"
    pkill -TERM -P "$fpid" 2>/dev/null
    kill -TERM "$fpid" 2>/dev/null
    exit 0 ) </dev/null >/dev/null 2>&1 &
  wpid=$!
  rc=0
  wait "$fpid" 2>/dev/null || rc=$?
  kill -TERM "$wpid" 2>/dev/null
  wait "$wpid" 2>/dev/null
  return "$rc"
}

pin__remote_sha_bounded() {
  # pin__remote_sha_bounded <top> <url> <branch> [<seconds>] — the commit <url>
  # names for `refs/heads/<branch>`, asked of the remote itself with the same
  # watchdog `pin__fetch_bounded` uses (20 seconds when not given). Prints the
  # sha; `-` when the remote answered and has no such branch; nothing when it
  # could not be asked.
  local top="$1" url="$2" b="$3" out fpid wpid rc limit="${4:-20}" l sha=""
  out=$(mktemp "${TMPDIR:-/tmp}/cc-pin-lsr.XXXXXX") || return 0
  ( cd "$top" 2>/dev/null || exit 1
    GIT_TERMINAL_PROMPT=0 exec git -c core.hooksPath=/dev/null -c core.fsmonitor=false \
      ls-remote -- "$url" "refs/heads/$b" ) </dev/null >"$out" 2>/dev/null &
  fpid=$!
  ( s=""
    trap 'if [ -n "$s" ]; then kill "$s" 2>/dev/null; fi; exit 0' TERM
    sleep "$limit" &
    s=$!
    wait "$s"
    pkill -TERM -P "$fpid" 2>/dev/null
    kill -TERM "$fpid" 2>/dev/null
    exit 0 ) </dev/null >/dev/null 2>&1 &
  wpid=$!
  rc=0
  wait "$fpid" 2>/dev/null || rc=$?
  kill -TERM "$wpid" 2>/dev/null
  wait "$wpid" 2>/dev/null
  if [ "$rc" = 0 ]; then
    while IFS= read -r l; do
      [ "${l#*	}" = "refs/heads/$b" ] || continue
      sha="${l%%	*}"
    done < "$out"
    case "$sha" in
      '') sha='-' ;;
      *[!0-9a-f]*) sha='' ;;
    esac
  fi
  rm -f "$out"
  printf '%s' "$sha"
}

pin__overlap() {
  # pin__overlap <top> <branch> — rc 0 when a local change of the working tree
  # (tracked or untracked, anywhere in the repository) is a path the fast-forward
  # to `origin/<branch>` would write. Both sides of a rename are compared, on the
  # status side and on the diff side, so a moved file cannot slip between them.
  #
  # AN IGNORED FILE IS A LOCAL CHANGE TOO. `git status` does not list it, and
  # `git merge` overwrites it without refusing when the merge starts tracking
  # its path; it lives in no object store, so nothing could bring it back. This
  # repository ignores `/docs/`, where uncommitted design documents live. So
  # every path the merge would add is checked for something already on disk
  # there — which also covers an untracked file, whatever the ignore rules say.
  local top="$1" b="$2" mine theirs p
  theirs=$(cd "$top" 2>/dev/null && pin__git_obj diff --no-renames --name-only -z HEAD "refs/remotes/origin/$b" 2>/dev/null \
    | tr '\0' '\n') || theirs=""
  [ -n "$theirs" ] || return 1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ -e "$top/$p" ] || [ -L "$top/$p" ]; then
      return 0
    fi
  done <<EOF
$(cd "$top" 2>/dev/null && pin__git_obj diff --no-renames --diff-filter=A --name-only -z HEAD "refs/remotes/origin/$b" 2>/dev/null | tr '\0' '\n')
EOF
  mine=$(cd "$top" 2>/dev/null && git --no-optional-locks status --porcelain -z --untracked-files=all 2>/dev/null \
    | tr '\0' '\n' \
    | awk 'skip { print; skip = 0; next } { xy = substr($0, 1, 2); print substr($0, 4); if (xy ~ /[RC]/) skip = 1 }') || mine=""
  [ -n "$mine" ] || return 1
  # One stream, the merge's paths first and then a separator no path can be,
  # so the comparison needs neither a temporary file nor a second descriptor.
  { printf '%s\n' "$theirs"; printf '\001\n'; printf '%s\n' "$mine"; } \
    | awk 'sep { if ($0 in t) hit = 1; next } $0 == "\001" { sep = 1; next } { t[$0] = 1 } END { exit hit ? 0 : 1 }'
}

pin_sync() {
  # pin_sync <src-plugin-dir> [<targets>] — bring the pin's source up to its
  # remote before the copy is taken. <targets> holds one line per declared
  # target, `<common git dir><TAB><base branch>`. Results are left in globals,
  # because `pin_take` reads several of them and a function cannot return more
  # than a status:
  #
  #   PIN_SYNC_ORIGIN    the `origin-sync` value
  #   PIN_SYNC_BASE      the base branch, or `-`
  #   PIN_SYNC_OCOMMIT   `origin/<base>` after the fetch, or `-`
  #   PIN_SYNC_REFUSED   why the checkout was not fast-forwarded, or `-`
  #   PIN_SYNC_DIFFERS   whether the subtree differed from the remote before the
  #                      fast-forward (`예` / `아니오`), or `-`
  #   PIN_SYNC_REMOTE    1 when the caller must pin the remote tip tree instead of
  #                      the checkout
  #
  # NO BRANCH OF THIS FUNCTION FAILS THE PIN AND NONE OF THEM RETRIES. A failed
  # or slow fetch falls back to pinning the local HEAD, and a fast-forward that
  # cannot be made falls back to pinning the remote tip tree; the run opens
  # either way and the record says which happened. The only ways `pin_take`
  # itself fails are still the copy bracket and the publication.
  #
  # TWO RUNS OPENING AT ONCE DO NOT QUEUE HERE. git's ref and index locks fail at
  # once instead of waiting, so the loser of a ref-lock race lands on `fetch 실패`
  # and the loser of an index-lock race on `ff-refused=ff 실패`. No lock of our
  # own is added: both fallbacks are correct pins.
  #
  # THE FAST-FORWARD NEVER DISCARDS A PERSON'S WORK. It runs only on the base
  # branch, only when HEAD is an ancestor of the remote, only with `--ff-only`,
  # and only when no local change sits on a path the merge would write; that
  # overlap is measured before the merge rather than read back from git's refusal
  # text, so an overwrite refusal (`충돌 변경`) and a lock race (`ff 실패`) are
  # told apart. An ignored file counts as a local change in that measure, and
  # the merge itself runs with `--no-overwrite-ignore`, because git's default is
  # to overwrite ignored files silently.
  #
  # `CC_GATE_PIN_SYNC_DISABLE=1` IS A TEST SEAM. A test harness opens runs with
  # the repository's own gate, and without the seam every such run would fetch
  # the real `origin` and might pin the remote tip — testing code that is not the
  # checkout. With it set, nothing below runs: no fetch, no fast-forward, no
  # remote pin, and the pin is taken from the checkout as before.
  local src="$1" targets="${2:-}" top prefix cg cgp line tcg tb tcgp b cur
  PIN_SYNC_ORIGIN='-'; PIN_SYNC_BASE='-'; PIN_SYNC_OCOMMIT='-'
  PIN_SYNC_REFUSED='-'; PIN_SYNC_DIFFERS='-'; PIN_SYNC_REMOTE=0
  if [ "${CC_GATE_PIN_SYNC_DISABLE:-0}" = "1" ]; then
    PIN_SYNC_ORIGIN='시험 봉합'
    return 0
  fi

  top=""
  if command -v git >/dev/null 2>&1; then
    top=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-toplevel 2>/dev/null) || top=""
  fi
  if [ -z "$top" ]; then
    PIN_SYNC_ORIGIN='비git'
    return 0
  fi
  prefix=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-prefix 2>/dev/null) || prefix=""

  # The base branch: the declared one when this repository is a declared
  # target, compared by physical path because git prints the common directory
  # as it stored it; otherwise whatever `origin/HEAD` names.
  b=""
  cg=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || cg=""
  cgp=$(cd "$cg" 2>/dev/null && pwd -P) || cgp=""
  if [ -n "$cgp" ] && [ -n "$targets" ]; then
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      tcg=$(printf '%s' "$line" | cut -f1)
      tb=$(printf '%s' "$line" | cut -f2)
      case "$tb" in ''|'(없음)') continue ;; esac
      tcgp=$(cd "$tcg" 2>/dev/null && pwd -P) || tcgp=""
      if [ "$tcg" = "$cg" ] || { [ -n "$tcgp" ] && [ "$tcgp" = "$cgp" ]; }; then
        b="$tb"
        break
      fi
    done <<EOF
$targets
EOF
  fi
  if [ -z "$b" ]; then
    b=$(cd "$top" 2>/dev/null && git --no-optional-locks symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null) || b=""
    b="${b#refs/remotes/origin/}"
  fi
  if [ -z "$b" ]; then
    PIN_SYNC_ORIGIN='베이스 미상'
    return 0
  fi
  PIN_SYNC_BASE="$b"

  if ! pin__fetch_bounded "$top" "$b"; then
    PIN_SYNC_ORIGIN='fetch 실패'
    return 0
  fi
  PIN_SYNC_OCOMMIT=$(cd "$top" 2>/dev/null && git --no-optional-locks rev-parse --verify --quiet "refs/remotes/origin/$b^{commit}" 2>/dev/null) || PIN_SYNC_OCOMMIT=""
  if [ -z "$PIN_SYNC_OCOMMIT" ]; then
    PIN_SYNC_OCOMMIT='-'
    PIN_SYNC_ORIGIN='fetch 실패'
    return 0
  fi
  # The #752 measure: did the bytes this pin copies differ from the remote,
  # taken before the fast-forward can make them equal.
  if ( cd "$top" 2>/dev/null && pin__git_obj diff --quiet HEAD "refs/remotes/origin/$b" -- ${prefix:+"$prefix"} ) >/dev/null 2>&1; then
    PIN_SYNC_DIFFERS='아니오'
  else
    PIN_SYNC_DIFFERS='예'
  fi

  cur=$(cd "$top" 2>/dev/null && git --no-optional-locks symbolic-ref --quiet --short HEAD 2>/dev/null) || cur=""
  if [ "$cur" != "$b" ]; then
    PIN_SYNC_REFUSED='다른 브랜치'
  elif [ "$(cd "$top" 2>/dev/null && git --no-optional-locks rev-parse HEAD 2>/dev/null)" = "$PIN_SYNC_OCOMMIT" ]; then
    PIN_SYNC_ORIGIN='최신'
    return 0
  elif ! ( cd "$top" 2>/dev/null && pin__git_obj merge-base --is-ancestor HEAD "refs/remotes/origin/$b" ) >/dev/null 2>&1; then
    PIN_SYNC_REFUSED='로컬 커밋'
  elif pin__overlap "$top" "$b"; then
    PIN_SYNC_REFUSED='충돌 변경'
  elif ( cd "$top" 2>/dev/null && GIT_TERMINAL_PROMPT=0 pin__git_obj merge --ff-only --no-overwrite-ignore --quiet "refs/remotes/origin/$b" ) </dev/null >/dev/null 2>&1; then
    PIN_SYNC_ORIGIN='ff'
    return 0
  else
    PIN_SYNC_REFUSED='ff 실패'
  fi
  PIN_SYNC_ORIGIN='원격 끝'
  PIN_SYNC_REMOTE=1
  return 0
}

pin_take() {
  # pin_take <run-dir> <src-plugin-dir> [<targets>] — copy the plugin root into
  # the run directory and publish the pin. rc 0 when this run is pinned (by us or
  # by the process that won the race), rc 1 when no untorn copy could be taken.
  # <targets> is passed through to `pin_sync`, which runs once, before the copy.
  local rd="$1" src="$2" targets="${3:-}"
  local tmpdir="$rd/plugin.$$" tmppin="$rd/plugin-pin.$$" dst
  local method commit tree dirty digest ver onorigin top prefix ref waited
  local dirtyn irenamed iunmatched inames follow ourl
  dst="$tmpdir/cc-cmds"

  mkdir -p "$rd" || return 1
  rm -rf "$tmpdir" "$tmppin"

  method=copy; commit='(미상)'; tree='(미상)'; dirty='미상'; onorigin='미상'
  dirtyn='-'; irenamed='-'; iunmatched='-'
  top=""; prefix=""
  if command -v git >/dev/null 2>&1; then
    top=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-toplevel 2>/dev/null) || top=""
  fi
  # THE ORIGIN THE RUN WAS PINNED AGAINST. A later re-pin fetches releases from
  # this URL and from no other, so a remote renamed or re-pointed mid-run cannot
  # hand the run code from a source nobody pinned. `-` when there is no origin.
  ourl=$(pin_origin_url "$top")
  pin_sync "$src" "$targets"
  if [ -n "$top" ] && [ "$PIN_SYNC_REMOTE" = 1 ]; then
    # THE REMOTE TIP TREE, TAKEN WITHOUT TOUCHING THE CHECKOUT. The checkout could
    # not be fast-forwarded, so the pin names the remote's commit and the
    # remote's subtree, and the bytes are exactly that tree object — the morning
    # report's `git archive <판본 트리>` reproduces them as it does for `archive`.
    # The checkout's own HEAD went into nothing, so no key carries it;
    # `ff-refused` says why.
    prefix=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-prefix 2>/dev/null) || prefix=""
    if [ -n "$prefix" ]; then ref="refs/remotes/origin/$PIN_SYNC_BASE:${prefix%/}"; else ref="refs/remotes/origin/$PIN_SYNC_BASE^{tree}"; fi
    tree=$(cd "$top" 2>/dev/null && pin__git_obj rev-parse --verify --quiet "$ref" 2>/dev/null) || tree=""
    if [ -n "$tree" ]; then
      if pin__archive_extract "$top" "$tree" "$dst"; then
        method=archive-remote; commit="$PIN_SYNC_OCOMMIT"; dirty='아니오'; onorigin='예'
      else
        rm -rf "$dst"
        tree=""
      fi
    fi
    if [ -z "$tree" ]; then
      # The remote tip has no such subtree, or it could not be extracted: the
      # pin falls back to the local HEAD exactly as a failed fetch does, and is
      # recorded as one.
      tree='(미상)'
      PIN_SYNC_ORIGIN='fetch 실패'; PIN_SYNC_REMOTE=0
    fi
  fi
  if [ -n "$top" ] && [ "$method" != archive-remote ]; then
    prefix=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-prefix 2>/dev/null) || prefix=""
    commit=$(cd "$src" 2>/dev/null && git --no-optional-locks rev-parse HEAD 2>/dev/null) || commit=""
    [ -n "$commit" ] || commit='(미상)'
    # `-- .` SCOPES THE QUESTION TO THE SUBTREE BEING COPIED. A dirty file
    # elsewhere in the repository says nothing about the bytes going into the
    # copy, and treating it as dirty would push every pin onto the slower path.
    # `--untracked-files=no` (inside `pin__tracked_dirty`) scopes it to tracked
    # files for the same reason: an untracked entry is in no commit and no
    # archive, so it cannot make the committed tree the wrong answer.
    dirtyn=$(pin__tracked_dirty "$src")
    case "$dirtyn" in
      0) dirty='아니오' ;;
      '') dirty='미상'; dirtyn='미상' ;;
      *) dirty='예' ;;
    esac
    if [ "$commit" != '(미상)' ]; then
      if [ -n "$(cd "$src" 2>/dev/null && git --no-optional-locks branch -r --contains HEAD 2>/dev/null)" ]; then
        onorigin='예'
      else
        onorigin='아니오'
      fi
    fi
    if [ "$dirty" = '아니오' ] && [ "$commit" != '(미상)' ]; then
      if [ -n "$prefix" ]; then ref="HEAD:${prefix%/}"; else ref="HEAD^{tree}"; fi
      tree=$(cd "$src" 2>/dev/null && pin__git_obj rev-parse "$ref" 2>/dev/null) || tree=""
      if [ -n "$tree" ]; then
        if pin__archive_extract "$top" "$tree" "$dst"; then
          method=archive
        else
          rm -rf "$dst"
          tree='(미상)'
        fi
      else
        tree='(미상)'
      fi
    fi
  fi
  if [ "$method" = copy ]; then
    # A dirty subtree has no tree object naming the bytes we copied, so the
    # field stays `(미상)` rather than pointing at a HEAD the copy is not.
    tree='(미상)'
    if ! pin__copy_bracket "$src" "$dst"; then
      rm -rf "$tmpdir"
      return 1
    fi
    # The copy carries the disk's name bytes; give its tracked entries the
    # index's spelling before the digest is taken, so the digest and every name
    # comparison see what `git archive` of the same commit would have written.
    if [ -n "$top" ]; then
      inames=$(pin__copy_index_names "$src" "$dst")
      irenamed="${inames%% *}"; iunmatched="${inames#* }"
    else
      dirtyn='-'
    fi
  fi

  digest=$(pin_digest "$dst")
  pin_load_set_make "$dst"
  ver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$dst/.claude-plugin/plugin.json" 2>/dev/null | sed -n '1p') || ver=""
  [ -n "$ver" ] || ver='(미상)'
  follow=$(pin_follow_of "$src" "$PIN_SYNC_BASE")

  {
    printf 'schema\t1\n'
    printf 'plugin-dir\t%s\n' "$rd/plugin/cc-cmds"
    printf 'source\t%s\n' "$( (cd "$src" 2>/dev/null && pwd -P) || printf '%s' "$src" )"
    printf 'method\t%s\n' "$method"
    printf 'commit\t%s\n' "$commit"
    printf 'tree\t%s\n' "$tree"
    printf 'dirty\t%s\n' "$dirty"
    printf 'digest\t%s\n' "$digest"
    printf 'version\t%s\n' "$ver"
    printf 'pinned-at\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'commit-on-origin\t%s\n' "$onorigin"
    printf 'origin-sync\t%s\n' "$PIN_SYNC_ORIGIN"
    printf 'base-branch\t%s\n' "$PIN_SYNC_BASE"
    printf 'origin-commit\t%s\n' "$PIN_SYNC_OCOMMIT"
    printf 'ff-refused\t%s\n' "$PIN_SYNC_REFUSED"
    printf 'subtree-differs\t%s\n' "$PIN_SYNC_DIFFERS"
    printf 'dirty-paths\t%s\n' "$dirtyn"
    printf 'index-renamed\t%s\n' "$irenamed"
    printf 'index-unmatched\t%s\n' "$iunmatched"
    printf 'follow\t%s\n' "${follow%%	*}"
    printf 'follow-reason\t%s\n' "${follow#*	}"
    printf 'origin-url\t%s\n' "$ourl"
    printf 'load-set\t%s\n' "$PIN_LOAD_SET"
    printf 'load-set-reason\t%s\n' "$PIN_LOAD_SET_REASON"
  } > "$tmppin" || { rm -rf "$tmpdir" "$tmppin"; return 1; }

  # THE PUBLICATION. A single `link(2)` — the same idiom `gate_end_run` uses to
  # publish `done` — so exactly one of any number of simultaneous openers wins.
  if ln "$tmppin" "$(pin_file "$rd")" 2>/dev/null; then
    # A `plugin/` left by an interrupted open is unreferenced by construction:
    # we just published the only pin, so nothing was hopping into it.
    if [ -e "$rd/plugin" ]; then rm -rf "$rd/plugin"; fi
    mv "$tmpdir" "$rd/plugin" || { rm -rf "$tmpdir"; rm -f "$tmppin"; return 1; }
    rm -f "$tmppin"
    return 0
  fi

  # The losing side. Its copy is complete and correct but unreferenced, so it
  # goes; then it waits for the winner to finish its rename. The wait is what
  # keeps the loser from reporting "pinned, copy missing" during the winner's
  # publish-then-rename window.
  rm -rf "$tmpdir"
  rm -f "$tmppin"
  waited=0
  while [ "$waited" -lt 100 ]; do
    if [ -f "$(pin_plugin_dir "$rd")/orchestrator/gate.sh" ]; then return 0; fi
    sleep 0.1
    waited=$((waited + 1))
  done
  return 1
}
