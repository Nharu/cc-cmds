#!/usr/bin/env bash
# The gate's load set: the gate and every file it sources, cut into one core
# file and one file per function.
#
#   load-set.sh build <orchestrator dir>
#
# writes `<orchestrator dir>/load-set.d/` and prints its identifier. When no set
# can be made it leaves no directory behind, prints one line saying why, and
# exits 1.
#
#   load-set.d/core      every top-level statement in the order the gate runs
#                        it, with a one-line stand-in where a function was
#   load-set.d/f/<name>  one function, its source lines as they are; a name
#                        defined again with another body gets `<name>.<n>`
#   load-set.d/id        sha256 over the other files
#
# WHY. A gate call parses more than a hundred thousand lines and runs a small
# part of them. With the set it parses the core, and a function's text only when
# that function is first called.
#
# WHO USES IT. `pin.sh` builds the set inside a copy it has just taken, and the
# head of `gate.sh` reads it when `id` equals the `load-set` value of that
# copy's record. Everywhere else the gate reads its sources whole.
#
# NOTHING HERE GUESSES. A source line, a top-level `return` or a `BASH_SOURCE`
# form this file does not know refuses the set, and a finished set is loaded
# beside the original in a second shell: when the functions or the variables of
# the two differ by a byte the set is thrown away.
#
# Compatibility: bash 3.2 and any POSIX awk.

LOAD_SET_AWK='
function refuse(msg) {
  if (why == "") { why = msg; print msg > (work "/reason") }
  exit 3
}
# The place a file finds itself by. `src` is a variable of the shell that loads
# the set, so the text of the set does not name the directory it was built in.
function own_place(line, file,   out, i, rest, src) {
  src = "${GATE_LOAD_SET_SRC}"
  out = ""; rest = line
  while ((i = index(rest, "${BASH_SOURCE[0]")) > 0) {
    out = out substr(rest, 1, i - 1)
    rest = substr(rest, i + 16)
    if (index(rest, ":-$0}") == 1)      { out = out src "/" file; rest = substr(rest, 6) }
    else if (index(rest, ":-}") == 1)   { out = out src "/" file; rest = substr(rest, 4) }
    else if (index(rest, "%/*}") == 1)  { out = out src;          rest = substr(rest, 5) }
    else if (index(rest, "}") == 1)     { out = out src "/" file; rest = substr(rest, 2) }
    else refuse("모르는 BASH_SOURCE 형태: " file)
  }
  out = out rest
  if (index(out, "BASH_SOURCE") > 0) refuse("모르는 BASH_SOURCE 형태: " file)
  return out
}
# Single quotes that open or close a string: one held in double quotes does not.
function quotes(line,   t) { t = line; gsub(/"\047"/, "", t); return gsub(/\047/, "", t) }
function heredoc_word(line,   t, w) {
  t = line
  gsub(/<<</, "", t)
  if (!match(t, /<<-?[ \t]*["\047\\]?[A-Za-z_][A-Za-z0-9_]*/)) return ""
  w = substr(t, RSTART, RLENGTH)
  here_tabs = (index(w, "<<-") == 1)
  sub(/^<<-?[ \t]*["\047\\]?/, "", w)
  return w
}
function note_trap(line,   t, n, i, w) {
  if (!match(line, /(^|[^A-Za-z0-9_])trap[ \t]/)) return
  t = substr(line, RSTART + RLENGTH)
  gsub(/[^A-Za-z0-9_]+/, " ", t)
  n = split(t, w, " ")
  for (i = 1; i <= n; i++) in_trap[w[i]] = 1
}
function add_top(line) { nitem++; item[nitem] = line; item_fn[nitem] = "" }
function add_fn(name, text, early) {
  nitem++; item[nitem] = text; item_fn[nitem] = name
  if (early) reads_status[name] = 1
}
function scan(file,   path, line, rc, code, mir, off, infn, name, buf, body, closer, word, instr, nstmt, early, tail, direct, nline, split_exp, t) {
  if (file in active) refuse("소스가 서로를 부릅니다: " file)
  active[file] = 1
  path = dir "/" file
  mir = (file in mirrored) ? "" : (work "/src/" file)
  mirrored[file] = 1
  off = 0; infn = 0; word = ""; instr = 0; skipping = 0; tail = ""
  while ((rc = (getline line < path)) > 0) {
    nline++
    if (off) {
      if (mir != "") print line > mir
      if (line !~ /^[ \t]*(#|$)/) tail = tail line "\n"
      continue
    }
    if (!infn && !instr && line == "# load-set: begin") { skipping = 1; continue }
    if (skipping) { if (line == "# load-set: end") skipping = 0; continue }
    # What a file does when it is run by its own name is never reached here:
    # the running script is the gate.
    if (!infn && !instr && line == "if [ \"${BASH_SOURCE[0]}\" = \"$0\" ]; then") direct = 1
    code = (line !~ /^[ \t]*#/)
    if (code && index(line, "BASH_SOURCE") > 0) line = own_place(line, file)
    if (mir != "") print line > mir
    if (direct) { if (line == "fi") direct = 0; continue }
    if (code && index(line, "trap") > 0) note_trap(line)

    if (infn) {
      buf = buf "\n" line
      if (length(buf) > 4000) { body = body buf; buf = "" }
      if (word != "") {
        t = line; if (here_tabs) sub(/^\t+/, "", t)
        if (t == word) word = ""
        continue
      }
      if (code && nstmt < 3 && line !~ /^[ \t]*$/) {
        nstmt++
        if (index(line, "$?") > 0 || index(line, "PIPESTATUS") > 0) early = 1
        if (line ~ /^[ \t]*local[ \t]/) nstmt--
      }
      # `${x#*` broken across lines closes with a brace in the first column too.
      if (split_exp) { split_exp = (line !~ /\}/) || (line ~ /\$\{[^}]*$/); continue }
      if (code && line ~ /\$\{[^}]*$/) { split_exp = 1; continue }
      if (substr(line, 1, 1) == closer && substr(line, 2) ~ /^[ \t]*(#.*)?$|^[ \t]+[0-9]*[<>]/) {
        add_fn(name, body buf, early); infn = 0
        continue
      }
      if (code && index(line, "<<") > 0) word = heredoc_word(line)
      continue
    }

    if (instr) {
      add_top(line)
      if (quotes(line) % 2 == 1) instr = 0
      continue
    }
    if (line ~ /^[A-Za-z_][A-Za-z0-9_]*\(\)[ \t]*[{(]/) {
      name = line; sub(/\(.*$/, "", name)
      t = line; sub(/^[A-Za-z_][A-Za-z0-9_]*\(\)[ \t]*/, "", t)
      closer = (substr(t, 1, 1) == "(") ? ")" : "}"
      early = (index(line, "$?") > 0)
      if ((closer == "}" && t ~ /;[ \t]*\}[ \t]*(#.*)?$/) || (closer == ")" && t ~ /\)[ \t]*(#.*)?$/)) {
        add_fn(name, line, early)
        continue
      }
      infn = 1; body = ""; buf = line; nstmt = 0; word = ""; split_exp = 0
      continue
    }
    if (line ~ /^#/) continue
    if (line == "if [ \"${CC_ORCH_SOURCE_ONLY:-0}\" = \"1\" ]; then" && file != "gate.sh") { off = 1; continue }
    if (line == "if [ \"${CC_GATE_SOURCE_ONLY:-0}\" = \"1\" ]; then" && file == "gate.sh") { off = 1; continue }
    if (line ~ /^(readonly[ \t]+)?[A-Za-z_][A-Za-z0-9_]*=\047/ && quotes(line) % 2 == 1) {
      add_top(line); instr = 1
      continue
    }
    if (line ~ /^[ \t]*(\.|source)[ \t]/) {
      t = line
      if (t !~ /^\. "\$(GATE_DIR|ORCH_DIR)\/[A-Za-z0-9_-]+\.sh"[ \t]*$/) refuse("모르는 소스 줄: " file)
      sub(/^\. "\$[A-Z_]+\//, "", t); sub(/"[ \t]*$/, "", t)
      scan(t)
      continue
    }
    if (line ~ /^[ \t]*return([ \t;]|$)/ || line ~ /^exit([ \t;]|$)/) refuse("모르는 최상위 return·exit: " file ":" nline)
    add_top(line)
  }
  if (rc < 0) refuse("소스를 읽지 못했습니다: " file)
  close(path)
  if (mir != "") close(mir)
  if (infn || instr || skipping || direct) refuse("함수나 문자열의 끝을 찾지 못했습니다: " file)
  if (off && index(tail, "  return 0 2>/dev/null || exit 0\nfi\n") != 1) refuse("모르는 소스 가드: " file)
  if (file == "gate.sh" && tail != "  return 0 2>/dev/null || exit 0\nfi\ngate_main \"$@\"\nexit\n")
    refuse("모르는 끝맺음: " file)
  delete active[file]
}
BEGIN {
  core = out "/core"; order = work "/order"
  scan("gate.sh")
  print "gate_load_set_fail() { printf \"[run][stop] 적재 세트의 함수 파일을 읽지 못했습니다: %s\\n\" \"$1\" >&2; exit 1; }" > core
  for (i = 1; i <= nitem; i++) {
    name = item_fn[i]
    if (name == "" || (name in in_trap) || (name in reads_status)) { print item[i] > core; continue }
    if (!(name in last) || last[name] != item[i]) {
      # Two names that differ only in case are one name on a case-folding disk.
      k = ++used[tolower(name)]
      place[name] = (k == 1) ? name : (name "." k)
      last[name] = item[i]
      f = out "/f/" place[name]
      print item[i] > f
      close(f)
    }
    print place[name] > order
    print name "() { unset -f " name "; . \"$GATE_LOAD_SET_DIR/f/" place[name] "\" || gate_load_set_fail " name "; " name " \"$@\"; }" > core
  }
  exit 0
}
'

# What a shell holds after loading: every function, and every variable but the
# ones bash itself moves and the set's own. $1 is the file the shell sources;
# $2, when given, is the list of function files to unfold over the stand-ins.
# shellcheck disable=SC2016
LOAD_SET_DUMP='
CC_GATE_SOURCE_ONLY=1
. "$1" || exit 9
set +eu
if [ -n "${2:-}" ]; then
  while IFS= read -r GATE_LOAD_SET_F; do . "$GATE_LOAD_SET_DIR/f/$GATE_LOAD_SET_F" || exit 9; done < "$2"
  unset -f gate_load_set_fail
fi
declare -f
for GATE_LOAD_SET_V in $(compgen -v); do
  case "$GATE_LOAD_SET_V" in
    BASH|BASH_*|BASHOPTS|BASHPID|DIRSTACK|EPOCH*|FUNCNAME|GROUPS|HISTCMD|LINENO|PIPESTATUS|PPID|RANDOM|SECONDS|SRANDOM|_|GATE_LOAD_SET_*) ;;
    *) declare -p "$GATE_LOAD_SET_V" ;;
  esac
done
exit 0
'

load_set_dump() {
  # load_set_dump <work> <set> <file to source> <order file or ''>. The shell
  # starts from an empty environment, so no value the caller exported — a token
  # among them — is written to the dump.
  env -i HOME="${HOME:-/}" PATH="$PATH" TMPDIR="${TMPDIR:-/tmp}" \
    GATE_LOAD_SET_SRC="$1/src" GATE_LOAD_SET_DIR="$2" \
    "${BASH:-/bin/bash}" -c "$LOAD_SET_DUMP" load-set "$3" "$4" </dev/null
}

load_set_make() {
  # load_set_make <orchestrator dir> <work dir> — prints the identifier, or a
  # reason with a non-zero status. The caller removes both directories.
  local dir="$1" work="$2" set="$1/load-set.d" pid rc=0 id
  mkdir -p "$set/f" "$work/src" || { printf '디렉터리를 만들지 못했습니다'; return 1; }
  LC_ALL=C awk -v dir="$dir" -v out="$set" -v work="$work" "$LOAD_SET_AWK" </dev/null 2>"$work/awk.err" || rc=$?
  if [ "$rc" != 0 ]; then
    cat "$work/reason" 2>/dev/null || printf '소스를 자르지 못했습니다'
    return 1
  fi
  load_set_dump "$work" "$set" "$work/src/gate.sh" '' >"$work/whole" 2>"$work/whole.err" &
  pid=$!
  load_set_dump "$work" "$set" "$set/core" "$work/order" >"$work/cut" 2>"$work/cut.err" || rc=$?
  wait "$pid" || { printf '원본을 읽지 못했습니다'; return 1; }
  [ "$rc" = 0 ] && [ -s "$work/cut" ] || { printf '세트를 읽지 못했습니다'; return 1; }
  cmp -s "$work/whole" "$work/cut" || { printf '함수나 변수가 원본과 다릅니다'; return 1; }
  id=$( cd "$set" && find . -type f ! -path ./id | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 ) || id=""
  id=${id%% *}
  case "$id" in ''|*[!0-9a-f]*) printf '식별자를 계산하지 못했습니다'; return 1 ;; esac
  printf '%s\n' "$id" >"$set/id" || { printf '식별자를 쓰지 못했습니다'; return 1; }
  printf '%s' "$id"
}

load_set_build() {
  # A directory of that name already in the copy came from the source tree. The
  # content digest leaves it out, so it is removed before anything is written.
  local dir="$1" work say rc=0
  [ -f "$dir/gate.sh" ] || { printf 'gate.sh 가 없습니다\n'; return 1; }
  rm -rf "$dir/load-set.d"
  work=$(mktemp -d "${TMPDIR:-/tmp}/cc-load-set.XXXXXX") || { printf '임시 디렉터리를 만들지 못했습니다\n'; return 1; }
  say=$(load_set_make "$dir" "$work") || rc=$?
  rm -rf "$work"
  [ "$rc" = 0 ] || rm -rf "$dir/load-set.d"
  printf '%s\n' "$say"
  return "$rc"
}

case "${1:-}" in
  build)
    [ "$#" = 2 ] || { printf 'usage: load-set.sh build <orchestrator dir>\n' >&2; exit 2; }
    load_set_build "$2" ;;
  *) printf 'usage: load-set.sh build <orchestrator dir>\n' >&2; exit 2 ;;
esac
