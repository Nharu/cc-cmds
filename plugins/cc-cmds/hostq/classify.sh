#!/usr/bin/env bash
# Host queue classifier. A function file, sourced by the queue engine
# (hostq.sh), the runner hooks and the session hook; it runs nothing when
# sourced. It decides whether a command is a test or build run the host queue
# must admit.
#
#   hq_classify <command line> [cwd]         one line for the whole command line
#   hq_classify_pieces <command line> [cwd]  one verdict line per piece; the
#                                            text of piece i as written is
#                                            HQ_RAW[i]
#   hq_classify_argv <cwd> <argv...>         one line for an argv already split
#
# A verdict is `queued <weight key> <device key|->` or `pass`. The weight key is
# the repository and the stripped argv joined by single spaces, with `%`,
# space, tab and newline percent-encoded so it stays one word; the engine
# encodes `/` when it names a file after it. The repository is the git top
# level, and for a linked worktree the top level of its main checkout, so the
# same command has one key in every worktree. After a queued verdict HQ_V_WEIGHT
# holds its declared weight (empty: none): the repository's `weight` line, else
# 1 for a package install (`npm|pnpm|yarn ci|install|i`), and
# HQ_V_ROLE the role the command's shape gives it: `serve` for a dev server
# (`npm|pnpm|yarn run|run-script dev*`, `pnpm|yarn dev`, `next dev` bare or
# after `npx`/`pnpm exec`), `client` for `playwright test` (bare or after
# `npx`/`pnpm exec`), empty for anything else. The role follows the shape
# whichever way the piece came to be queued (the built-in list, a repository
# `queued` line or a device); a `pass` verdict, an `exclude` included, has none.
#
# A whole command line or `bash -c` string with several queued pieces gets one
# verdict: the weight key of the heaviest (the first of equals), its weight, and
# the device keys of all of them, joined by commas, since the run may use any of
# those devices. A piece with no declared weight counts as heavier than any
# number, and leaves the verdict's weight empty for the engine to find by that
# piece's key; a device operation with no declared weight counts as 1. The
# verdict's role is empty: a client joins a server's lease without a lease of
# its own, so another heavy piece on the same line must not ride along.
#
# HQ_V_DEVOP is 1 when every queued piece is a device operation, else empty: an
# `adb` piece that holds a device, or `xcrun simctl boot|install|launch`, that no
# repository `weight` declaration matches. Such a run takes the command default
# weight 1 in the engine until a measured weight exists.
#
# HQ_V_MULTI is 1 when a whole command line or `bash -c` string holds two or
# more queued pieces, else empty. The key of such a run names only one of its
# pieces, so the engine does not take the run for a short one by that key.
#
# HQ_V_MASKED is 1 when an exit status of 0 from the line or `bash -c` string
# does not say that every piece ran and succeeded, else empty: a separator other
# than `&&` stands in it, a piece starts with `!`, a piece before the last holds
# the word `exit` or `exec`, it cannot be split, or it holds a `bash -c` string
# too deep to be read. It is set for a `pass` verdict
# too. An argv that is not a `bash -c` string has it empty.
#
# A command line is split at unquoted `&&`, `||`, `;`, `|`, `&`, `(`, `)` and
# newlines. Quotes are removed from the words; separators inside quotes and
# here-doc bodies do not split, here-doc bodies are not classified, and a line
# that cannot be split (an unclosed quote) is `pass`. Each piece is stripped of
# leading `NAME=value` assignments, shell keywords and the wrappers env, time,
# nice, command, nohup, exec, stdbuf and timeout; a `bash -c`/`sh -c` string is
# split and classified once more. A piece starting with the queue wrapper
# (.../hostq/hostq.sh) or the gate (.../orchestrator/gate.sh) is `pass`.
#
# The repository declaration is `.cc-hostq` at the git top level of the cwd:
#   queued <glob>          exclude <glob>
#   weight <glob> <n>      device <glob> <device key>
# A glob is matched as a shell `case` pattern against the whole stripped argv
# joined by single spaces. `exclude` comes first, then the repository's
# `queued`, then the built-in list; `weight` and `device` set the weight and
# the device of a queued piece they match. A `make` piece with several targets
# is matched once per target, against the argv without the other targets, for
# everything but `device`: it is queued when any target is, and its weight is
# the heaviest queued target's by the rule for several pieces.

HQ_US=$'\037'

# --- splitting -----------------------------------------------------------------------

# Ends the word being read: a here-doc delimiter, a dropped redirection target,
# or a word of the current piece.
_hq_endword() {
  [ "$_hq_inword" = 1 ] || return 0
  if [ "$_hq_hdnext" = 1 ]; then
    _hq_hds="$_hq_hds$_hq_hdstrip$_hq_word$HQ_US"
    _hq_hdnext=0
  elif [ "$_hq_drop" = 1 ]; then
    _hq_drop=0
  else
    _hq_cur="$_hq_cur$_hq_word$HQ_US"
  fi
  _hq_word=""
  _hq_inword=0
}

# Ends the piece at offset $1 whose separator is $2 characters long.
_hq_endpiece() {
  local raw
  case "${_hq_s:$1:$2}" in ''|'&&') ;; *) HQ_OTHERSEP=1 ;; esac
  raw=${_hq_s:_hq_ps:$1-_hq_ps}
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  if [ -n "$_hq_cur" ]; then
    HQ_RAW[HQ_N]=$raw
    HQ_WORDS[HQ_N]=${_hq_cur%"$HQ_US"}
    HQ_N=$((HQ_N + 1))
  fi
  _hq_cur=""
  _hq_drop=0
  _hq_hdnext=0
  _hq_ps=$(($1 + $2))
}

# Skips the here-doc bodies pending after the newline at offset _hq_i.
_hq_skip_heredocs() {
  local pos=$((_hq_i + 1)) list=$_hq_hds ent strip delim rest line
  _hq_hds=""
  while [ -n "$list" ]; do
    ent=${list%%"$HQ_US"*}
    list=${list#*"$HQ_US"}
    strip=${ent:0:1}
    delim=${ent:1}
    while [ "$pos" -lt "$_hq_n" ]; do
      rest=${_hq_s:pos}
      line=${rest%%$'\n'*}
      pos=$((pos + ${#line} + 1))
      if [ "$strip" = 1 ]; then
        line="${line#"${line%%[!	]*}"}"
      fi
      [ "$line" != "$delim" ] || break
    done
  done
  _hq_i=$((pos - 1))
  _hq_ps=$pos
}

# hq_split <text>: splits a command line into pieces. Sets HQ_N, HQ_RAW (each
# piece's text as written) and HQ_WORDS (each piece's words, unquoted, joined
# by HQ_US), and HQ_OTHERSEP to 1 when a separator is not `&&`, else to 0. 1 when
# the line cannot be split.
hq_split() {
  local LC_ALL=C
  local _hq_s="$1" _hq_n _hq_i=0 _hq_q="" _hq_word="" _hq_inword=0 _hq_cur="" _hq_ps=0
  local _hq_drop=0 _hq_hdnext=0 _hq_hdstrip=0 _hq_hds="" c nx j depth rest com
  _hq_n=${#_hq_s}
  HQ_N=0
  HQ_OTHERSEP=0
  HQ_RAW=()
  HQ_WORDS=()
  while [ "$_hq_i" -lt "$_hq_n" ]; do
    c=${_hq_s:_hq_i:1}
    if [ "$_hq_q" = s ]; then
      if [ "$c" = "'" ]; then _hq_q=""; else _hq_word="$_hq_word$c"; fi
      _hq_i=$((_hq_i + 1))
      continue
    fi
    nx=${_hq_s:_hq_i+1:1}
    if [ "$_hq_q" = d ]; then
      case "$c" in
        '"') _hq_q="" ;;
        '\')
          case "$nx" in
            '$'|'`'|'"'|'\') _hq_word="$_hq_word$nx"; _hq_i=$((_hq_i + 1)) ;;
            $'\n') _hq_i=$((_hq_i + 1)) ;;
            *) _hq_word="$_hq_word$c" ;;
          esac
          ;;
        *) _hq_word="$_hq_word$c" ;;
      esac
      _hq_i=$((_hq_i + 1))
      continue
    fi
    case "$c" in
      "'") _hq_q=s; _hq_inword=1 ;;
      '"') _hq_q=d; _hq_inword=1 ;;
      '\')
        if [ "$nx" != $'\n' ]; then _hq_word="$_hq_word$nx"; _hq_inword=1; fi
        _hq_i=$((_hq_i + 1))
        ;;
      ' '|$'\t') _hq_endword ;;
      '#')
        if [ "$_hq_inword" = 1 ]; then
          _hq_word="$_hq_word$c"
        else
          rest=${_hq_s:_hq_i}
          com=${rest%%$'\n'*}
          _hq_i=$((_hq_i + ${#com} - 1))
        fi
        ;;
      $'\n')
        _hq_endword
        _hq_endpiece "$_hq_i" 1
        [ -z "$_hq_hds" ] || _hq_skip_heredocs
        ;;
      ';') _hq_endword; _hq_endpiece "$_hq_i" 1 ;;
      '&')
        if [ "$nx" = '>' ]; then
          _hq_endword
          _hq_i=$((_hq_i + 1))
          while [ "${_hq_s:_hq_i+1:1}" = '>' ]; do _hq_i=$((_hq_i + 1)); done
          _hq_drop=1
        elif [ "$nx" = '&' ]; then
          _hq_endword; _hq_endpiece "$_hq_i" 2; _hq_i=$((_hq_i + 1))
        else
          _hq_endword; _hq_endpiece "$_hq_i" 1
        fi
        ;;
      '|')
        _hq_endword
        if [ "$nx" = '|' ] || [ "$nx" = '&' ]; then
          _hq_endpiece "$_hq_i" 2; _hq_i=$((_hq_i + 1))
        else
          _hq_endpiece "$_hq_i" 1
        fi
        ;;
      '(')
        if [ "$_hq_inword" = 1 ]; then
          _hq_word="$_hq_word$c"
        else
          _hq_endpiece "$_hq_i" 1
        fi
        ;;
      ')')
        # A `)` closes the word only when the word opened no `(` of its own
        # (`$(`, `a=(`): `(cd web && npm test)` ends its last piece at `test`.
        rest=${_hq_word//[!(]/}
        com=${_hq_word//[!)]/}
        if [ "$_hq_inword" = 1 ] && [ "${#rest}" -gt "${#com}" ]; then
          _hq_word="$_hq_word$c"
        else
          _hq_endword
          _hq_endpiece "$_hq_i" 1
        fi
        ;;
      '<'|'>')
        # A word of digits right before the operator is its descriptor.
        if [ "$_hq_inword" = 1 ]; then
          case "$_hq_word" in
            *[!0-9]*) _hq_endword ;;
            *) _hq_word=""; _hq_inword=0 ;;
          esac
        fi
        if [ "$c" = '<' ] && [ "$nx" = '<' ]; then
          if [ "${_hq_s:_hq_i+2:1}" = '<' ]; then
            _hq_i=$((_hq_i + 2))
            _hq_drop=1
          else
            _hq_i=$((_hq_i + 1))
            _hq_hdstrip=0
            if [ "${_hq_s:_hq_i+1:1}" = '-' ]; then _hq_i=$((_hq_i + 1)); _hq_hdstrip=1; fi
            _hq_hdnext=1
          fi
        else
          while :; do
            case "${_hq_s:_hq_i+1:1}" in
              '<'|'>'|'|') _hq_i=$((_hq_i + 1)) ;;
              *) break ;;
            esac
          done
          if [ "${_hq_s:_hq_i+1:1}" = '&' ]; then _hq_i=$((_hq_i + 1)); fi
          _hq_drop=1
        fi
        ;;
      '$')
        if [ "$nx" = '(' ]; then
          depth=0
          j=$_hq_i
          while [ "$j" -lt "$_hq_n" ]; do
            case "${_hq_s:j:1}" in
              '(') depth=$((depth + 1)) ;;
              ')') depth=$((depth - 1)); [ "$depth" -gt 0 ] || break ;;
            esac
            j=$((j + 1))
          done
          [ "$j" -lt "$_hq_n" ] || return 1
          _hq_word="$_hq_word${_hq_s:_hq_i:j-_hq_i+1}"
          _hq_inword=1
          _hq_i=$j
        else
          _hq_word="$_hq_word$c"
          _hq_inword=1
        fi
        ;;
      '`')
        rest=${_hq_s:_hq_i+1}
        case "$rest" in *'`'*) ;; *) return 1 ;; esac
        com=${rest%%'`'*}
        _hq_word="$_hq_word\`$com\`"
        _hq_inword=1
        _hq_i=$((_hq_i + ${#com} + 1))
        ;;
      *) _hq_word="$_hq_word$c"; _hq_inword=1 ;;
    esac
    _hq_i=$((_hq_i + 1))
  done
  [ -z "$_hq_q" ] || return 1
  _hq_endword
  _hq_endpiece "$_hq_n" 0
  return 0
}

# Loads the words of piece $1 into HQ_W.
_hq_load_words() {
  local rest="${HQ_WORDS[$1]}$HQ_US"
  HQ_W=()
  while [ -n "$rest" ]; do
    HQ_W+=("${rest%%"$HQ_US"*}")
    rest=${rest#*"$HQ_US"}
  done
}

# --- stripping -----------------------------------------------------------------------

_hq_shift() {
  local k=$1
  while [ "$k" -gt 0 ] && [ "${#HQ_W[@]}" -gt 0 ]; do
    HQ_W=("${HQ_W[@]:1}")
    k=$((k - 1))
  done
}

# Strips what runs the command rather than being it from HQ_W. An
# ANDROID_SERIAL assignment is kept in HQ_SERIAL, and HQ_NEG is 1 when a `!` was
# stripped, else 0.
hq_strip() {
  local w
  HQ_SERIAL=""
  HQ_NEG=0
  while [ "${#HQ_W[@]}" -gt 0 ]; do
    w=${HQ_W[0]}
    case "$w" in
      [A-Za-z_]*=*)
        case "${w%%=*}" in *[!A-Za-z0-9_]*) return 0 ;; esac
        [ "${w%%=*}" != ANDROID_SERIAL ] || HQ_SERIAL=${w#*=}
        _hq_shift 1
        continue
        ;;
      '!') HQ_NEG=1; _hq_shift 1; continue ;;
      if|then|else|elif|do|while|until|'{') _hq_shift 1; continue ;;
    esac
    case "${w##*/}" in
      env)
        _hq_shift 1
        while [ "${#HQ_W[@]}" -gt 0 ]; do
          case "${HQ_W[0]}" in
            -u|--unset|-C|--chdir) _hq_shift 2 ;;
            -*) _hq_shift 1 ;;
            *) break ;;
          esac
        done
        ;;
      time)
        _hq_shift 1
        while [ "${#HQ_W[@]}" -gt 0 ]; do
          case "${HQ_W[0]}" in -*) _hq_shift 1 ;; *) break ;; esac
        done
        ;;
      nice)
        _hq_shift 1
        case "${HQ_W[0]:-}" in
          -n|--adjustment) _hq_shift 2 ;;
          -*) _hq_shift 1 ;;
        esac
        ;;
      command)
        _hq_shift 1
        case "${HQ_W[0]:-}" in
          -v|-V) HQ_W=(); return 0 ;;
          -p) _hq_shift 1 ;;
        esac
        ;;
      exec)
        _hq_shift 1
        while [ "${#HQ_W[@]}" -gt 0 ]; do
          case "${HQ_W[0]}" in -a) _hq_shift 2 ;; -*) _hq_shift 1 ;; *) break ;; esac
        done
        ;;
      nohup) _hq_shift 1 ;;
      stdbuf)
        _hq_shift 1
        while [ "${#HQ_W[@]}" -gt 0 ]; do
          case "${HQ_W[0]}" in
            -i|-o|-e) _hq_shift 2 ;;
            -*) _hq_shift 1 ;;
            *) break ;;
          esac
        done
        ;;
      timeout)
        _hq_shift 1
        while [ "${#HQ_W[@]}" -gt 0 ]; do
          case "${HQ_W[0]}" in
            -s|-k|--signal|--kill-after) _hq_shift 2 ;;
            -*) _hq_shift 1 ;;
            *) break ;;
          esac
        done
        _hq_shift 1
        ;;
      *) return 0 ;;
    esac
  done
  return 0
}

# --- the built-in list -----------------------------------------------------------------

# The first word of HQ_W from index $1 on that is not an option, skipping the
# value of each option named in $2 (a space-separated list); its index is
# HQ_SUBI (the word count when there is none).
_hq_sub() {
  local i=$1 opts=" $2 " w
  HQ_SUB=""
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    w=${HQ_W[$i]}
    case "$w" in
      -*)
        case "$opts" in *" $w "*) i=$((i + 2)) ;; *) i=$((i + 1)) ;; esac
        ;;
      *) HQ_SUB=$w; HQ_SUBI=$i; return 0 ;;
    esac
  done
  HQ_SUBI=$i
  return 0
}

# 0 when the runner named at index $1 of HQ_W is jest, vitest, tsc,
# `playwright test` or `next dev`.
_hq_runner_at() {
  case "${HQ_W[$1]:-}" in
    jest|vitest|tsc) return 0 ;;
    playwright) [ "${HQ_W[$(($1 + 1))]:-}" = test ] ;;
    next) [ "${HQ_W[$(($1 + 1))]:-}" = dev ] ;;
    *) return 1 ;;
  esac
}

# 0 when the runner named at index $1 of HQ_W runs in watch mode, which lives
# until someone stops it and is left off the built-in list: `tsc` with `-w` or
# `--watch`, `jest` with `--watch` or `--watchAll`, `vitest` whose first word
# after it is `watch` or `dev`, or with `-w` or `--watch`.
_hq_watch_at() {
  local r=${HQ_W[$1]:-} i=$(($1 + 1)) w
  r=${r##*/}
  case "$r" in tsc|jest|vitest) ;; *) return 1 ;; esac
  if [ "$r" = vitest ]; then
    case "${HQ_W[$i]:-}" in watch|dev) return 0 ;; esac
  fi
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    w=${HQ_W[$i]}
    i=$((i + 1))
    case "$r:$w" in
      tsc:-w|tsc:--watch|tsc:--watch=true) return 0 ;;
      jest:--watch|jest:--watchAll|jest:--watch=true|jest:--watchAll=true) return 0 ;;
      vitest:-w|vitest:--watch|vitest:--watch=true) return 0 ;;
    esac
  done
  return 1
}

# The role of the runner named at index $1 of HQ_W, in HQ_V_ROLE: `serve` for
# `next dev`, `client` for `playwright test`, else unchanged.
_hq_role_at() {
  case "${HQ_W[$1]:-}" in
    next) [ "${HQ_W[$(($1 + 1))]:-}" != dev ] || HQ_V_ROLE=serve ;;
    playwright) [ "${HQ_W[$(($1 + 1))]:-}" != test ] || HQ_V_ROLE=client ;;
  esac
  return 0
}

# The role of the words in HQ_W by their shape alone, in HQ_V_ROLE (see the
# head of this file).
_hq_role_of() {
  local b
  HQ_V_ROLE=""
  b=${HQ_W[0]##*/}
  case "$b" in
    npm|pnpm|yarn)
      if [ "$b" = pnpm ] && [ "${HQ_W[1]:-}" = exec ]; then
        _hq_sub 2 ""
        [ -z "$HQ_SUB" ] || _hq_role_at "$HQ_SUBI"
        return 0
      fi
      _hq_sub 1 "--prefix -C --dir --filter -F --workspace -w"
      case "$HQ_SUB" in
        run|run-script)
          _hq_sub $((HQ_SUBI + 1)) ""
          case "$HQ_SUB" in dev*) HQ_V_ROLE=serve ;; esac
          ;;
        dev) [ "$b" = npm ] || HQ_V_ROLE=serve ;;
      esac
      ;;
    npx)
      _hq_sub 1 "-p --package -c --call"
      [ -z "$HQ_SUB" ] || _hq_role_at "$HQ_SUBI"
      ;;
    next|playwright) _hq_role_at 0 ;;
  esac
  return 0
}

# Sets HQ_MT to the indexes in HQ_W of the targets of a `make` command.
_hq_make_targets() {
  local w i=1
  HQ_MT=()
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    w=${HQ_W[$i]}
    i=$((i + 1))
    case "$w" in
      -C|-f|-I|-o|-W|--directory|--file|--makefile|--include-dir|--old-file|--what-if) i=$((i + 1)) ;;
      -j|-l)
        case "${HQ_W[$i]:-}" in ''|*[!0-9.]*) ;; *) i=$((i + 1)) ;; esac
        ;;
      -*) ;;
      *=*) ;;
      *) HQ_MT+=("$((i - 1))") ;;
    esac
  done
}

# 0 when make target $1 is on the built-in list.
_hq_make_heavy() {
  case "$1" in test*|check*|build*) return 0 ;; esac
  return 1
}

# 0 when HQ_W is `npm|pnpm|yarn ci|install|i`. For these three commands it
# leaves HQ_SUB and HQ_SUBI on the subcommand, except for `pnpm exec`, whose
# words after `exec` name a command of its own.
_hq_install_sub() {
  local b=${HQ_W[0]##*/}
  case "$b" in npm|pnpm|yarn) ;; *) return 1 ;; esac
  if [ "$b" = pnpm ] && [ "${HQ_W[1]:-}" = exec ]; then return 1; fi
  _hq_sub 1 "--prefix -C --dir --filter -F --workspace -w"
  case "$HQ_SUB" in ci|install|i) return 0 ;; esac
  return 1
}

# 0 when HQ_W is on the built-in list of test and build commands.
hq_default_match() {
  local b w i
  b=${HQ_W[0]##*/}
  case "$b" in
    make|gmake)
      _hq_make_targets
      [ "${#HQ_MT[@]}" -gt 0 ] || return 0
      i=0
      while [ "$i" -lt "${#HQ_MT[@]}" ]; do
        if _hq_make_heavy "${HQ_W[${HQ_MT[$i]}]}"; then return 0; fi
        i=$((i + 1))
      done
      return 1
      ;;
    npm|pnpm|yarn)
      if [ "$b" = pnpm ] && [ "${HQ_W[1]:-}" = exec ]; then
        _hq_sub 2 ""
        [ -n "$HQ_SUB" ] && _hq_runner_at "$HQ_SUBI" && ! _hq_watch_at "$HQ_SUBI"
        return
      fi
      if _hq_install_sub; then return 0; fi
      case "$HQ_SUB" in
        test|build) return 0 ;;
        dev) [ "$b" != npm ]; return ;;
        run|run-script)
          _hq_sub $((HQ_SUBI + 1)) ""
          case "$HQ_SUB" in test*|build*|dev*) return 0 ;; esac
          ;;
      esac
      return 1
      ;;
    npx)
      _hq_sub 1 "-p --package -c --call"
      [ -n "$HQ_SUB" ] && _hq_runner_at "$HQ_SUBI" && ! _hq_watch_at "$HQ_SUBI"
      return
      ;;
    jest|vitest|tsc) ! _hq_watch_at 0; return ;;
    pytest|xcodebuild) return 0 ;;
    playwright) [ "${HQ_W[1]:-}" = test ]; return ;;
    next) [ "${HQ_W[1]:-}" = dev ]; return ;;
    python|python3|python3.*|python2|python2.*)
      [ "${HQ_W[1]:-}" = -m ] && [ "${HQ_W[2]:-}" = pytest ]
      return
      ;;
    go|cargo)
      _hq_sub 1 ""
      case "$HQ_SUB" in test|build) return 0 ;; esac
      return 1
      ;;
    swift)
      case "${HQ_W[1]:-}" in build|test) return 0 ;; esac
      return 1
      ;;
    gradle|gradlew)
      i=1
      while [ "$i" -lt "${#HQ_W[@]}" ]; do
        w=${HQ_W[$i]}
        i=$((i + 1))
        case "$w" in
          -*) ;;
          *build*|*test*|*Test*|*assemble*|*check*|*Check*|*connected*) return 0 ;;
        esac
      done
      return 1
      ;;
    maestro)
      _hq_sub 1 "--device --udid -p --platform --host --port"
      [ "$HQ_SUB" = test ]
      return
      ;;
    flutter)
      _hq_sub 1 "-d --device-id"
      case "$HQ_SUB" in test|build|drive) return 0 ;; esac
      return 1
      ;;
  esac
  return 1
}

# --- devices -------------------------------------------------------------------------

# The platform of device id $1: ios for a UDID, else android.
_hq_platform_of() {
  if [[ "$1" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4,} ]]; then printf ios; else printf android; fi
}

# The value of option $1 (or `$1=value`) in HQ_W, else empty.
_hq_opt() {
  local i=0 w
  HQ_OPT=""
  while [ "$i" -lt "${#HQ_W[@]}" ]; do
    w=${HQ_W[$i]}
    if [ "$w" = "$1" ]; then HQ_OPT=${HQ_W[$((i + 1))]:-}; return 0; fi
    case "$w" in "$1"=*) HQ_OPT=${w#*=}; return 0 ;; esac
    i=$((i + 1))
  done
  return 0
}

# Sets HQ_DEV to the device key HQ_W holds exclusively, else empty: one device
# when the command names its identifier, the whole platform (`*`) when not.
hq_device() {
  local b id plat w i
  HQ_DEV=""
  b=${HQ_W[0]##*/}
  case "$b" in
    adb)
      id=""
      i=1
      while [ "$i" -lt "${#HQ_W[@]}" ]; do
        w=${HQ_W[$i]}
        case "$w" in
          -s) id=${HQ_W[$((i + 1))]:-}; i=$((i + 2)) ;;
          -t|-P|-H|-L) i=$((i + 2)) ;;
          -*) i=$((i + 1)) ;;
          *) break ;;
        esac
      done
      case "${HQ_W[$i]:-}" in
        ''|devices|version|start-server|kill-server|help|logcat) return 0 ;;
        shell|exec-out)
          # An observation that runs until stopped holds no device: holding it
          # would keep a command started beside it on the same device waiting.
          i=$((i + 1))
          while [ "$i" -lt "${#HQ_W[@]}" ]; do
            case "${HQ_W[$i]}" in -*) i=$((i + 1)) ;; *) break ;; esac
          done
          w=${HQ_W[$i]:-}
          case "${w%% *}" in logcat|screenrecord) return 0 ;; esac
          ;;
      esac
      [ -n "$id" ] || id=$HQ_SERIAL
      HQ_DEV="device:android:${id:-*}"
      ;;
    maestro)
      _hq_sub 1 "--device --udid -p --platform --host --port"
      [ "$HQ_SUB" = test ] || return 0
      _hq_opt --device
      id=$HQ_OPT
      if [ -z "$id" ]; then _hq_opt --udid; id=$HQ_OPT; fi
      _hq_opt --platform
      plat=$HQ_OPT
      if [ -z "$plat" ]; then _hq_opt -p; plat=$HQ_OPT; fi
      case "$plat" in
        [Ii][Oo][Ss]) plat=ios ;;
        [Aa]ndroid|ANDROID) plat=android ;;
        *) if [ -n "$id" ]; then plat=$(_hq_platform_of "$id"); else plat=android; fi ;;
      esac
      HQ_DEV="device:$plat:${id:-*}"
      ;;
    flutter)
      _hq_sub 1 "-d --device-id"
      case "$HQ_SUB" in
        drive) ;;
        test)
          i=$((HQ_SUBI + 1))
          w=""
          while [ "$i" -lt "${#HQ_W[@]}" ]; do
            case "${HQ_W[$i]}" in integration_test*) w=1 ;; esac
            i=$((i + 1))
          done
          [ -n "$w" ] || return 0
          ;;
        *) return 0 ;;
      esac
      _hq_opt -d
      id=$HQ_OPT
      if [ -z "$id" ]; then _hq_opt --device-id; id=$HQ_OPT; fi
      if [ -n "$id" ]; then plat=$(_hq_platform_of "$id"); else plat=android; fi
      HQ_DEV="device:$plat:${id:-*}"
      ;;
    gradle|gradlew)
      i=1
      while [ "$i" -lt "${#HQ_W[@]}" ]; do
        case "${HQ_W[$i]}" in -*) ;; *connected*) HQ_DEV="device:android:${HQ_SERIAL:-*}"; return 0 ;; esac
        i=$((i + 1))
      done
      ;;
    xcodebuild)
      i=1
      w=""
      while [ "$i" -lt "${#HQ_W[@]}" ]; do
        case "${HQ_W[$i]}" in test|test-without-building) w=1 ;; esac
        i=$((i + 1))
      done
      [ -n "$w" ] || return 0
      _hq_opt -destination
      id=""
      case ",$HQ_OPT," in
        *,id=*) id=${HQ_OPT#*id=}; id=${id%%,*} ;;
      esac
      HQ_DEV="device:ios:${id:-*}"
      ;;
    xcrun)
      [ "${HQ_W[1]:-}" = simctl ] || return 0
      # `io` (screenshot, recordVideo) only observes, so it holds no device.
      case "${HQ_W[2]:-}" in boot|install|launch) ;; *) return 0 ;; esac
      id=${HQ_W[3]:-}
      case "$id" in ''|booted|-*) id="" ;; esac
      HQ_DEV="device:ios:${id:-*}"
      ;;
  esac
  return 0
}

# --- the repository declaration --------------------------------------------------------

# Sets HQ_TOP to the git top level of directory $1 (empty: none).
hq_toplevel() {
  local d=${1:-$PWD}
  case "$d" in /*) ;; *) d="$PWD/$d" ;; esac
  d=${d%/}
  while :; do
    if [ -e "$d/.git" ]; then HQ_TOP=${d:-/}; return 0; fi
    [ -n "$d" ] || break
    d=${d%/*}
  done
  HQ_TOP=""
  return 1
}

_hq_trim() {
  local v=$1
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  HQ_TRIM=$v
}

# Loads the `.cc-hostq` of top level $1 into HQ_DK (verb), HQ_DG (glob) and
# HQ_DV (value); a top level already loaded is kept.
hq_decl_load() {
  local top=$1 line verb rest val g
  [ "${HQ_DECL_TOP-}" != "$top" ] || [ -z "${HQ_DECL_SET-}" ] || return 0
  HQ_DECL_TOP=$top
  HQ_DECL_SET=1
  HQ_DK=()
  HQ_DG=()
  HQ_DV=()
  [ -n "$top" ] && [ -r "$top/.cc-hostq" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    _hq_trim "$line"
    line=$HQ_TRIM
    case "$line" in ''|'#'*) continue ;; esac
    verb=${line%%[[:space:]]*}
    _hq_trim "${line#"$verb"}"
    rest=$HQ_TRIM
    [ -n "$rest" ] || continue
    case "$verb" in
      queued|exclude)
        HQ_DK+=("$verb"); HQ_DG+=("$rest"); HQ_DV+=("")
        ;;
      weight|device)
        val=${rest##*[[:space:]]}
        _hq_trim "${rest%"$val"}"
        g=$HQ_TRIM
        [ -n "$g" ] || continue
        if [ "$verb" = weight ]; then
          case "$val" in ''|*[!0-9]*) continue ;; esac
          [ "${#val}" -le 6 ] && [ "$((10#$val))" -ge 1 ] || continue
          val=$((10#$val))
        fi
        HQ_DK+=("$verb"); HQ_DG+=("$g"); HQ_DV+=("$val")
        ;;
    esac
  done < "$top/.cc-hostq"
  return 0
}

# The index of the first declaration of verb $1 whose glob matches $2, in
# HQ_DI; 1 when none does.
_hq_decl_match() {
  local i=0 g
  while [ "$i" -lt "${#HQ_DK[@]}" ]; do
    if [ "${HQ_DK[$i]}" = "$1" ]; then
      g=${HQ_DG[$i]}
      # shellcheck disable=SC2254
      case "$2" in $g) HQ_DI=$i; return 0 ;; esac
    fi
    i=$((i + 1))
  done
  return 1
}

# Sets HQ_REPO to the path that stands for the repository of top level $1 in a
# weight key. A linked worktree's `.git` is a file that reads
# `gitdir: <common>/worktrees/<name>`: its repository is <common> less a
# trailing `/.git`, the main checkout's own top level, and a relative <common>
# is read from $1. Any other top level (a main checkout, a submodule, a `.git`
# file that cannot be read) stands for itself. Runs no git.
hq_repo() {
  local line="" common name
  HQ_REPO=$1
  [ -n "$1" ] && [ -f "$1/.git" ] && [ -r "$1/.git" ] || return 0
  IFS= read -r line < "$1/.git" 2>/dev/null || true
  case "$line" in "gitdir: "*/worktrees/*) ;; *) return 0 ;; esac
  name=${line##*/worktrees/}
  case "$name" in ''|*/*) return 0 ;; esac
  common=${line#gitdir: }
  common=${common%/worktrees/*}
  case "$common" in
    /*) ;;
    *) common=$(cd "$1/$common" 2>/dev/null && pwd) || return 0 ;;
  esac
  case "$common" in */.git) common=${common%/.git} ;; esac
  HQ_REPO=${common:-/}
}

# Sets HQ_KEY to the weight key of top level $1 and joined argv $2.
hq_key() {
  local k sum
  hq_repo "$1"
  k="${HQ_REPO:--}|$2"
  k=${k//[%]/%25}
  k=${k//[ ]/%20}
  k=${k//$'\t'/%09}
  k=${k//$'\n'/%0A}
  if [ "${#k}" -gt 180 ]; then
    sum=$(printf '%s' "$k" | cksum)
    k="${k:0:120}~${sum%% *}"
  fi
  HQ_KEY=$k
}

# --- verdicts --------------------------------------------------------------------------

# The rank of a queued piece with no declared weight: above every weight a
# declaration can give, which has six digits at most.
HQ_RANK_UNKNOWN=1000000

# Sets HQ_RANK to how heavy a queued piece counts, from its declared weight $1
# and its device-operation mark $2.
_hq_rank() {
  if [ -n "$1" ]; then
    HQ_RANK=$1
  elif [ "$2" = 1 ]; then
    HQ_RANK=1
  else
    HQ_RANK=$HQ_RANK_UNKNOWN
  fi
}

# 0 when any target of the `make` command in HQ_W, whose targets are at the
# indexes in HQ_MT, is queued. Each target is matched against the declarations
# and the built-in list as the argv without the other targets. HQ_V_WEIGHT gets
# the weight of the heaviest queued target.
_hq_make_verdict() {
  local t i j skip words line weight best=0
  local IFS=' '
  for t in "${HQ_MT[@]}"; do
    words=()
    i=0
    while [ "$i" -lt "${#HQ_W[@]}" ]; do
      skip=0
      for j in "${HQ_MT[@]}"; do
        if [ "$j" = "$i" ] && [ "$j" != "$t" ]; then skip=1; fi
      done
      [ "$skip" = 1 ] || words+=("${HQ_W[$i]}")
      i=$((i + 1))
    done
    line="${words[*]}"
    if _hq_decl_match exclude "$line"; then continue; fi
    _hq_decl_match queued "$line" || _hq_make_heavy "${HQ_W[$t]}" || continue
    weight=""
    if _hq_decl_match weight "$line"; then weight=${HQ_DV[$HQ_DI]}; fi
    _hq_rank "$weight" ""
    if [ "$HQ_RANK" -gt "$best" ]; then
      best=$HQ_RANK
      HQ_V_WEIGHT=$weight
    fi
  done
  [ "$best" -gt 0 ]
}

# The verdict of the words in HQ_W run from directory $1, at `bash -c` depth
# $2, in HQ_V; HQ_V_WEIGHT, HQ_V_ROLE, HQ_V_DEVOP, HQ_V_MULTI and HQ_V_MASKED as
# above.
_hq_verdict() {
  local cwd=$1 depth=$2 w0 b i w str="" found=0 out rest joined queued=0 devop="" nt=0
  HQ_V=pass
  HQ_V_WEIGHT=""
  HQ_V_ROLE=""
  HQ_V_DEVOP=""
  HQ_V_MULTI=""
  HQ_V_MASKED=""
  hq_strip
  [ "${#HQ_W[@]}" -gt 0 ] || return 0
  w0=${HQ_W[0]}
  b=${w0##*/}
  case "$w0" in */hostq/hostq.sh|hostq/hostq.sh|*/orchestrator/gate.sh|orchestrator/gate.sh) return 0 ;; esac
  case "$b" in
    bash|sh|zsh|dash|ksh)
      case "${HQ_W[1]:-}" in */hostq/hostq.sh|hostq/hostq.sh|*/orchestrator/gate.sh|orchestrator/gate.sh) return 0 ;; esac
      i=1
      while [ "$i" -lt "${#HQ_W[@]}" ]; do
        w=${HQ_W[$i]}
        case "$w" in
          --*) i=$((i + 1)) ;;
          -o|+o|-O|+O) i=$((i + 2)) ;;
          -*c*) str=${HQ_W[$((i + 1))]:-}; found=1; break ;;
          -*) i=$((i + 1)) ;;
          *) break ;;
        esac
      done
      if [ "$found" = 1 ]; then
        if [ "$depth" -ge 1 ]; then HQ_V_MASKED=1; return 0; fi
        # The `w=`, `r=`, `d=`, `m=` and `k=` marks keep the line breaks when
        # the weight, the role, the device-operation mark, the several-pieces
        # mark or the masked mark is empty; a command substitution drops
        # trailing ones.
        out=$(_hq_text_verdict "$str" "$cwd" $((depth + 1)); printf '%s\nw=%s\nr=%s\nd=%s\nm=%s\nk=%s' "$HQ_V" "$HQ_V_WEIGHT" "$HQ_V_ROLE" "$HQ_V_DEVOP" "$HQ_V_MULTI" "$HQ_V_MASKED")
        HQ_V=${out%%$'\n'*}
        rest=${out#*$'\n'w=}
        HQ_V_WEIGHT=${rest%%$'\n'r=*}
        rest=${rest#*$'\n'r=}
        HQ_V_ROLE=${rest%%$'\n'd=*}
        rest=${rest#*$'\n'd=}
        HQ_V_DEVOP=${rest%%$'\n'm=*}
        rest=${rest#*$'\n'm=}
        HQ_V_MULTI=${rest%%$'\n'k=*}
        HQ_V_MASKED=${rest##*$'\n'k=}
        return 0
      fi
      ;;
  esac
  local IFS=' '
  joined="${HQ_W[*]}"
  unset IFS
  hq_toplevel "$cwd" || true
  hq_decl_load "$HQ_TOP"
  case "$b" in make|gmake) _hq_make_targets; nt=${#HQ_MT[@]} ;; esac
  if [ "$nt" -gt 1 ]; then
    _hq_make_verdict || return 0
    queued=1
  else
    if _hq_decl_match exclude "$joined"; then return 0; fi
    if _hq_decl_match queued "$joined" || hq_default_match; then queued=1; fi
  fi
  hq_device
  if [ -n "$HQ_DEV" ]; then
    queued=1
    # hq_device holds a device for `xcrun` only on simctl boot|install|launch.
    case "$b" in adb|xcrun) devop=1 ;; esac
  fi
  [ "$queued" = 1 ] || return 0
  if _hq_decl_match device "$joined"; then HQ_DEV=${HQ_DV[$HQ_DI]}; fi
  [ "$HQ_DEV" != - ] || HQ_DEV=""
  if [ "$nt" -gt 1 ]; then
    :
  elif _hq_decl_match weight "$joined"; then
    HQ_V_WEIGHT=${HQ_DV[$HQ_DI]}
    devop=""
  elif _hq_install_sub; then
    HQ_V_WEIGHT=1
  fi
  HQ_V_DEVOP=$devop
  hq_key "$HQ_TOP" "$joined"
  HQ_V="queued $HQ_KEY ${HQ_DEV:--}"
  _hq_role_of
  return 0
}

# The verdict of command line $1 run as one, in HQ_V: the weight key of its
# heaviest queued piece (the first of equals), the devices of all its queued
# pieces, and the role of its queued piece when it has exactly one. HQ_V_WEIGHT
# is that piece's rank, or empty when the piece has no declared weight.
# HQ_V_DEVOP is 1, and the weight empty, only when every queued piece is a
# device operation. HQ_V_MULTI is 1 when two or more pieces are queued, or when
# one of them is a `bash -c` string that holds as many. HQ_V_MASKED is 1 when a
# status of 0 does not say that every piece, queued or not, ran and succeeded.
_hq_text_verdict() {
  local text=$1 cwd=$2 depth=$3 i=0 key="" rank=0 role="" nq=0 devs="" rest d allop=1 multi="" masked=""
  HQ_V=pass
  HQ_V_WEIGHT=""
  HQ_V_ROLE=""
  HQ_V_DEVOP=""
  HQ_V_MULTI=""
  HQ_V_MASKED=1
  hq_split "$text" || return 0
  [ "$HQ_OTHERSEP" = 0 ] || masked=1
  while [ "$i" -lt "$HQ_N" ]; do
    _hq_load_words "$i"
    _hq_verdict "$cwd" "$depth"
    if [ "$HQ_NEG" = 1 ] || [ "$HQ_V_MASKED" = 1 ]; then masked=1; fi
    # The shell runs nothing after `exit` or `exec`.
    if [ $((i + 1)) -lt "$HQ_N" ]; then
      case "$HQ_US${HQ_WORDS[$i]}$HQ_US" in
        *"${HQ_US}exit$HQ_US"*|*"${HQ_US}exec$HQ_US"*) masked=1 ;;
      esac
    fi
    case "$HQ_V" in
      queued\ *)
        rest=${HQ_V#queued }
        d=${rest#* }
        _hq_rank "$HQ_V_WEIGHT" "$HQ_V_DEVOP"
        if [ "$HQ_RANK" -gt "$rank" ]; then
          key=${rest%% *}
          rank=$HQ_RANK
          role=$HQ_V_ROLE
        fi
        [ "$HQ_V_DEVOP" = 1 ] || allop=0
        nq=$((nq + 1))
        if [ "$nq" -gt 1 ] || [ "$HQ_V_MULTI" = 1 ]; then multi=1; fi
        case ",$devs,-," in *",$d,"*) ;; *) devs="${devs:+$devs,}$d" ;; esac
        ;;
    esac
    i=$((i + 1))
  done
  HQ_V=pass
  HQ_V_WEIGHT=""
  HQ_V_ROLE=""
  [ "$nq" != 1 ] || HQ_V_ROLE=$role
  HQ_V_DEVOP=""
  HQ_V_MULTI=""
  HQ_V_MASKED=$masked
  [ -n "$key" ] || return 0
  HQ_V="queued $key ${devs:--}"
  HQ_V_MULTI=$multi
  if [ "$allop" = 1 ]; then
    HQ_V_DEVOP=1
  elif [ "$rank" != "$HQ_RANK_UNKNOWN" ]; then
    HQ_V_WEIGHT=$rank
  fi
  return 0
}

hq_classify() {
  _hq_text_verdict "$1" "${2:-$PWD}" 0
  printf '%s\n' "$HQ_V"
}

hq_classify_pieces() {
  local text=$1 cwd=${2:-$PWD} i=0
  if ! hq_split "$text"; then
    HQ_N=0
    printf 'pass\n'
    return 0
  fi
  while [ "$i" -lt "$HQ_N" ]; do
    _hq_load_words "$i"
    _hq_verdict "$cwd" 0
    printf '%s\n' "$HQ_V"
    i=$((i + 1))
  done
}

hq_classify_argv() {
  local cwd=$1
  shift
  HQ_W=("$@")
  _hq_verdict "$cwd" 0
  printf '%s\n' "$HQ_V"
}
