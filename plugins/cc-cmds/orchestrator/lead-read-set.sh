#!/usr/bin/env bash
# Bundle what an unattended design lead Reads, in pieces per phase, and check
# the boundary the lead's verification contract defines.
#
# A design lead's `## Lead read set` table names, row by row, the parts of
# other skill files it Reads and the phase it Reads them in. Reading those
# rows one Read at a time costs one request each; this helper resolves the
# rows of one phase and writes their spans into pieces, so the lead Reads
# every piece of a phase in one response instead.
#
# Three uses:
#
#   LEAD_READ_SET_SOURCE_ONLY=1 . lead-read-set.sh
#     Defines the parser — the fence tracker, the span resolver and the table
#     reader (`FENCE_AWK`, `RESOLVE_AWK`, `TABLE_AWK`), the phase list
#     `STAGES`, the piece size `LEAD_READ_PIECE_BYTES` and the piece header
#     spellings — and returns. Nothing else runs: no shell option and no
#     `LC_ALL` is set in the caller. `scripts/lint-lead-read-set.sh` sources it
#     this way, so the bytes the lint measures and the bytes a bundle carries
#     come from the same programs.
#
#   lead-read-set.sh bundle --lead <skill> --dispatch <드라이버|시트> [--root <repo top>]
#     Writes the pieces of every phase of the lead's table under
#     `${CC_PIPELINE_RUN_DIR}/lead-read/<stage key>/`, where `<stage key>` is
#     `CC_PIPELINE_STAGE_ID` with `#` turned into `-`. A phase's first piece is
#     `<phase>.md` and the next ones `<phase>-2.md`, `<phase>-3.md` …, where
#     `<phase>` is the phase name with `:` turned into `-`. A phase holds the
#     `공통` rows and the rows of the given dispatcher; `입력:` rows (run inputs
#     the lead Reads itself) and `팀원:` rows (a member's reads) are left out,
#     and a row whose (file, part, range) repeats one earlier in the same phase
#     is written once. `구성원공용` rows are written like any other phase's,
#     the lead's own SKILL.md included: the lead does not Read that piece, it
#     hands its path to every member it spawns.
#
#     Pieces. Every piece starts with
#       <!-- cc-lead-read v2; lead=<skill>; dispatch=<d>; stage=<phase>; part=<k>/<N> -->
#     and is at most `LEAD_READ_PIECE_BYTES` bytes (`LC_ALL=C`), that line
#     included. Each row is a header comment naming the file, the part, the
#     range, the line span, its bytes and the source file's sha256, followed
#     by the span's bytes verbatim. Rows go in table order; a row that does not
#     fit in what is left of a piece starts the next piece. Only a row larger
#     than a whole piece is split, at line boundaries, and each piece that
#     carries on such a row holds, after its first line,
#       <!-- cc-lead-read-row-cont: <the row header's fields>; part=<j> -->
#     A line that does not fit even in an empty piece is a row that does not
#     resolve (the lint keeps every line below that size).
#
#     The `호출출력` phase is never written to a file: its rows go to standard
#     output between two markers, below.
#
#     Standard output carries three blocks, in this order:
#       1. one line per piece: `<phase><TAB><path><TAB><rows><TAB><bytes>`,
#          where rows counts the row headers and continuation headers in that
#          piece and bytes the span bytes it carries; `근거.md` gets one line
#          too, its rows column `-` and its bytes the file size;
#       2. six `상태` lines — the checks the lead would otherwise run before
#          its first write, done here:
#            상태 인터뷰기록 <path|-> <sha256|-> <manifest 사전 인가 sha256|-> 일치|불일치|행없음|파일없음
#            상태 베이스설계 <doc path|-> <row sha256|-> <observed sha256|파일없음|-> <registry token|없음|미상|-> 일치|불일치|행없음|행오류|개정기록
#            상태 문서 <path|미상> 있음|없음 <bytes|-> <mtime UTC|-> <sha256|-> <first `## ` line|->
#            상태 답카드 <path|-> <recorded digest|-> <computed sha256|-> 일치|불일치|없음
#            상태 재진입카드 <path|-> <stage value|-> 일치|불일치|없음
#            상태 경계기준 <dir>/경계기준.status.z <dir>/경계기준.worktrees <top> <HEAD sha> 새로잼|유지|미상
#          (columns tab-separated). The interview record row is the manifest
#          `## 인가` row `사전 인가` carrying `인터뷰 기록=`; the base row is
#          `베이스 설계` with `문서=`, `sha256=` and `티켓=`, its document and its
#          registry `docs/design-base/<slug>.tickets.md` taken in the main
#          worktree. When the observed base hash differs from the row and a
#          `${CC_PIPELINE_RUN_DIR}/design/*/upper-revision.md` carries the
#          observed hash, the verdict is `개정기록`: the lead compares by the
#          base-linkage rule itself. The document is the manifest's single
#          `**설계 문서**:` line, in the main worktree; without exactly one such
#          line it is `미상`.
#       3. the `호출출력` rows:
#            <!-- cc-lead-read-stdout v1; stage=호출출력; rows=<n>; bytes=<b> -->
#            <row header and span bytes, for each row>
#            <!-- cc-lead-read-stdout end -->
#
#     Boundary baseline. The first bundle call of a stage key records, in the
#     working directory the call runs in, `git status --porcelain -z` and
#     `git worktree list --porcelain` verbatim, with `git rev-parse
#     --show-toplevel` and `HEAD`, in the sibling directory
#     `lead-read/<stage key>.boundary/` (`경계기준.status.z`,
#     `경계기준.worktrees`, `경계기준.top`, `경계기준.head`). A later call with the
#     same key leaves that directory as it is and reports `유지`; the output
#     directory being replaced, or a call that writes nothing because a row
#     did not resolve, never touches it. When git fails at the first call the
#     directory holds `경계기준.실패` only and the line reads `미상`.
#
#     When `<dir of CC_PIPELINE_MANIFEST>/<CC_PIPELINE_RUN_ID>.interview.md`
#     exists, `근거.md` is written too: the paths, line numbers and 「」
#     quotes of the record's `## 탐색 결과` and `## 재현 근거` expanded from the
#     current tree under `--root` (default: `git rev-parse --show-toplevel` of
#     the working directory). A (path, line window) is written once, with the
#     quotes that match inside it named on its header; a line whose body is
#     already in the file is listed as such and not repeated. Nothing in the
#     record is executed, and a path whose physical location is outside
#     `--root` is listed as out of scope and not read. `근거.md` is not split.
#
#     The output and record paths are computed here, not passed in: the gate's
#     write guards look at an act's arguments, and a path computed inside a
#     script is the run directory's own. The skills root is `SKILLS_ROOT` when
#     set, else `../skills` beside this file — inside a run, the run's plugin
#     copy, the same bytes the lead Reads.
#
#     The output directory is replaced whole: the new one is built in a fresh
#     directory under the same parent, the old one (if any) is moved aside,
#     the new one is moved in and the old one removed. Nothing is renamed onto
#     a non-empty directory. A row that does not resolve is printed on
#     standard error and the fresh directory is removed, leaving the old
#     output as it was. Nothing is written in the repository.
#
#   lead-read-set.sh boundary [--record <creation record>]… [--owner <token>]… [--exempt <path>]…
#     Takes the two observations of the verification contract's boundary gate
#     again in the working directory and compares them with the stage key's
#     baseline. Writes nothing. Lines (tab-separated):
#       경계 일치|불일치
#       1 통과|실패 <violating paths>          then `1-경로 <path>` per path
#       2a 통과|실패 <record paths still listed> then `2a-경로 <path>` per path
#       2b 통과|실패 worktree|branch|HEAD-tree <baseline> <now>   (three lines)
#       2c 통과|실패|해당없음 <count of entries carrying an owner token|->
#       진단 HEAD <baseline sha> <now sha>
#     Assertion 1 takes the entries present in one observation and absent
#     from the other, drops a `??` arrival at `docs/` or below, collects the
#     paths of what is left (both paths of a rename) and drops the `--exempt`
#     paths (repository-relative, or absolute under the top; one ending in `/`
#     covers what is beneath it). 2a: every worktree path a creation record
#     line names (its first field starting with `/`) is absent from the list
#     now; no record means an empty record. 2b: the entry whose `worktree` is
#     the top keeps its `worktree` line, its `branch`/`detached` line and the
#     tree its HEAD resolves to; HEAD itself is the diagnostic line, never
#     compared. 2c: with owner tokens, no entry's path carries
#     `cc-design-exp-<token>-`; without, `해당없음`.
#
# Exit codes, bundle:
#   0 — every piece written
#   1 — a row did not resolve, the lead's file is missing, or
#       CC_PIPELINE_RUN_DIR / CC_PIPELINE_STAGE_ID is empty (nothing written)
#   2 — usage error
# Exit codes, boundary:
#   0 — match
#   3 — mismatch
#   1 — cannot compare: no baseline, a named record file missing, the top is
#       not the baseline's, a git call failed, or CC_PIPELINE_RUN_DIR /
#       CC_PIPELINE_STAGE_ID is empty
#   2 — usage error
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`.
# Every awk call is prefixed with `LC_ALL=C`, so lengths are bytes.
#
# Text that carries backslashes (parts, fixed sentences) reaches awk through
# ENVIRON, never `-v`: `-v` expands escape sequences and would compare a
# different string.

# --- parser (shared with scripts/lint-lead-read-set.sh) ----------------------

STAGES='파견전 호출출력 경계 라운드2+ 재진입 합성 워크스루 정합 감사:Step4 감사:Step5 감사:Step6 감사:Step7 구성원공용 팀원:verification 팀원:verification-실험 팀원:도메인'

# Largest piece file, header line included, in LC_ALL=C bytes. Overridable so
# a small fixture can force a split.
LEAD_READ_PIECE_BYTES="${LEAD_READ_PIECE_BYTES:-40000}"

# Piece header: PIECE_HEAD_PRE <lead> PIECE_HEAD_DISP <dispatch> PIECE_HEAD_STAGE
# <phase> PIECE_HEAD_PART <k>/<N> PIECE_HEAD_END. Continuation header:
# CONT_HEAD_PRE <row header fields> CONT_HEAD_PART <j> PIECE_HEAD_END.
PIECE_HEAD_PRE='<!-- cc-lead-read v2; lead='
PIECE_HEAD_DISP='; dispatch='
PIECE_HEAD_STAGE='; stage='
PIECE_HEAD_PART='; part='
PIECE_HEAD_END=' -->'
CONT_HEAD_PRE='<!-- cc-lead-read-row-cont: '
CONT_HEAD_PART='; part='
ROW_HEAD_PRE='<!-- cc-lead-read-row: '

# Shared fence tracker: F[i] is 1 for a fence line or a line inside a fence.
# A fence closes on a line of the same character at least as long, so a
# four-backtick block may hold three-backtick lines.
FENCE_AWK='
function lstrip(s) { sub(/^[ \t]+/, "", s); return s }
function track(raw,   s, c, k) {
  s = lstrip(raw)
  if (fch == "") {
    if (s ~ /^```/ || s ~ /^~~~/) {
      c = substr(s, 1, 1); k = 0
      while (substr(s, k + 1, 1) == c) k++
      fch = c; flen = k
      return 1
    }
    return 0
  }
  k = 0
  while (substr(s, k + 1, 1) == fch) k++
  if (k >= flen && substr(s, k + 1) ~ /^[ \t]*$/) { fch = ""; flen = 0 }
  return 1
}
function hlevel(s,   t) { if (s !~ /^#+ /) return 0; t = s; sub(/ .*/, "", t); return length(t) }
'

# Resolve one part: prints "OK <bytes> <start> <end>" or "ERR <message>".
RESOLVE_AWK="$FENCE_AWK"'
function indent(s,   t) { t = s; sub(/[^ \t].*$/, "", t); return length(t) }
BEGIN { part = ENVIRON["LRS_PART"]; kind = ENVIRON["LRS_KIND"]; endp = ENVIRON["LRS_ENDP"] }
{ n++; L[n] = $0; B[n] = length($0) + 1; F[n] = track($0) }
END {
  if (kind == "전체") { t = 0; for (i = 1; i <= n; i++) t += B[i]; print "OK", t, 1, n; exit }
  heading = (part ~ /^#/)
  m = 0
  for (i = 1; i <= n; i++) {
    if (F[i]) continue
    if (heading) { if (L[i] == part) { m++; at = i } }
    else if (index(lstrip(L[i]), part) == 1) { m++; at = i }
  }
  if (m != 1) { print "ERR 부분이 울타리 밖에서 " m "줄에 맞는다(정확히 1줄이어야 한다)"; exit }
  st = at; en = n
  if (kind == "절" || kind == "본문만") {
    if (!heading) { print "ERR 범위 " kind " 는 표제 부분에만 쓴다"; exit }
    lv = hlevel(L[at])
    for (j = at + 1; j <= n; j++) {
      if (F[j]) continue
      h = hlevel(L[j])
      if (h > 0 && (kind == "본문만" || h <= lv)) { en = j - 1; break }
    }
  } else if (kind == "항목") {
    s = lstrip(L[at])
    en = at
    if (s ~ /^([-*+]|[0-9]+[.)])[ \t]/) {
      ind = indent(L[at])
      for (j = at + 1; j <= n; j++) {
        if (L[j] ~ /^[ \t]*$/) continue
        if (indent(L[j]) > ind) en = j; else break
      }
    } else {
      for (j = at + 1; j <= n; j++) { if (L[j] ~ /^[ \t]*$/) break; en = j }
    }
  } else if (kind == "끝") {
    m2 = 0
    for (j = at + 1; j <= n; j++) {
      if (F[j]) continue
      if (index(lstrip(L[j]), endp) == 1) { m2++; if (m2 == 1) e1 = j }
    }
    if (m2 != 1) { print "ERR 끝 표지가 부분 줄 뒤에서 " m2 "줄에 맞는다(정확히 1줄이어야 한다)"; exit }
    en = e1 - 1
  }
  t = 0
  for (i = st; i <= en; i++) t += B[i]
  print "OK", t, st, en
}
'

# Read the lead file's structure and its table. Tab-separated records:
#   NSEC <count>, PREV <heading>, NEXT <heading>, CEIL <count> <value>,
#   CFI <start> <end>, WF <start> <end>, BND <line>, PTR <count>,
#   ROW <line> <stage> <dispatch> <file> <part> <kind> <endp>, BAD <line> <msg>
TABLE_AWK="$FENCE_AWK"'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function unwrap(c) {
  if (c ~ /^`` .+ ``$/) return substr(c, 4, length(c) - 6)
  if (c ~ /^`[^`]+`$/) return substr(c, 2, length(c) - 2)
  return "\002"
}
function instage(s,   k) {
  if (s ~ /^트리거:/) { k = s; sub(/^트리거:/, "", k); return (k != "" && k !~ /·/ && k !~ /\|/) }
  return (index(" " stages " ", " " s " ") > 0)
}
BEGIN { ptr = ENVIRON["LRS_PTR"]; bnd = ENVIRON["LRS_BND"] }
{ n++; L[n] = $0; F[n] = track($0) }
END {
  OFS = "\t"
  nsec = 0
  for (i = 1; i <= n; i++) {
    if (F[i]) continue
    if (L[i] ~ /^## /) { H2[++nh] = i }
    if (L[i] == "## Lead read set") { nsec++; if (nsec == 1) sec = i }
    if (L[i] == "## Control-Flow Invariants" && !cfi) cfi = i
    if (L[i] == "## Workflow" && !wf) wf = i
    if (L[i] == bnd && !bl) bl = i
  }
  print "NSEC", nsec
  # section ends: next ## heading after a start
  for (k = 1; k <= nh; k++) NX[H2[k]] = (k < nh ? H2[k + 1] - 1 : n)
  if (cfi) {
    print "CFI", cfi, NX[cfi]
    p = 0
    for (i = cfi; i <= NX[cfi]; i++) if (index(L[i], ptr) > 0) p++
    print "PTR", p
  } else print "CFI", 0, 0
  if (wf) print "WF", wf, NX[wf]; else print "WF", 0, 0
  print "BND", (bl ? bl : 0)
  if (!sec) exit
  prev = ""; nxt = ""
  for (k = 1; k <= nh; k++) if (H2[k] == sec) { if (k > 1) prev = L[H2[k - 1]]; if (k < nh) nxt = L[H2[k + 1]] }
  print "PREV", prev
  print "NEXT", nxt
  ce = 0; cv = ""
  for (i = sec; i <= NX[sec]; i++) {
    if (L[i] ~ /^\*\*파견전 상한\*\*: [0-9]+ 바이트$/) { ce++; cv = L[i]; sub(/^\*\*파견전 상한\*\*: /, "", cv); sub(/ 바이트$/, "", cv) }
  }
  print "CEIL", ce, cv
  state = 0
  for (i = sec + 1; i <= NX[sec]; i++) {
    if (F[i]) continue
    line = L[i]
    if (state == 0) {
      if (line ~ /^\|/) {
        if (line != "| 단계 | 디스패치 | 파일 | 부분 | 범위 |") { print "BAD", i, "표의 머리줄이 「| 단계 | 디스패치 | 파일 | 부분 | 범위 |」가 아니다"; exit }
        state = 1
      }
      continue
    }
    if (state == 1) {
      if (line !~ /^\|( *:?-+:? *\|){5}$/) { print "BAD", i, "표의 구분줄이 다섯 칸이 아니다"; exit }
      state = 2; continue
    }
    if (line !~ /^\|/) break
    work = line
    gsub(/\\\|/, "\001", work)
    nf = split(work, C, "|")
    if (nf != 7 || trim(C[1]) != "" || trim(C[7]) != "") { print "BAD", i, "행의 칸이 다섯이 아니다"; continue }
    for (k = 2; k <= 6; k++) { C[k] = trim(C[k]); gsub(/\001/, "|", C[k]) }
    stage = C[2]; disp = C[3]; file = C[4]; part = C[5]; rng = C[6]
    if (!instage(stage)) { print "BAD", i, "모르는 단계: " stage; continue }
    if (index(" " dispset " ", " " disp " ") == 0) { print "BAD", i, "이 리드가 쓰지 않는 디스패치: " disp; continue }
    f = unwrap(file)
    if (f == "\002") { print "BAD", i, "파일 칸이 백틱으로 싸여 있지 않다: " file; continue }
    if (part == "—") pp = "—"
    else { pp = unwrap(part); if (pp == "\002") { print "BAD", i, "부분 칸이 백틱으로 싸여 있지 않다: " part; continue } }
    endp = ""
    if (rng == "절" || rng == "본문만" || rng == "항목" || rng == "전체") kd = rng
    else {
      r = rng
      if (r ~ /^`` .+ ``$/) r = substr(r, 4, length(r) - 6)
      if (r ~ /^끝:`.+`$/) { kd = "끝"; endp = r; sub(/^끝:`/, "", endp); sub(/`$/, "", endp) }
      else { print "BAD", i, "모르는 범위: " rng; continue }
    }
    isin = (f ~ /^입력:/)
    if (isin && kd != "전체") { print "BAD", i, "입력: 행의 범위는 전체다: " rng; continue }
    if ((kd == "전체") != (pp == "—")) { print "BAD", i, "부분 — 는 범위 전체에만, 전체는 부분 — 에만 쓴다"; continue }
    if (isin && f == "입력:") { print "BAD", i, "입력: 뒤에 이름이 없다"; continue }
    print "ROW", i, stage, disp, f, pp, kd, endp
  }
}
'

if [[ "${LEAD_READ_SET_SOURCE_ONLY:-}" == 1 ]]; then
  return 0 2>/dev/null || exit 0
fi

# --- common ------------------------------------------------------------------

set -euo pipefail

lrs_usage() {
  echo "usage: lead-read-set.sh bundle --lead <skill> --dispatch <드라이버|시트> [--root <repo top>]" >&2
  echo "       lead-read-set.sh boundary [--record <creation record>]… [--owner <token>]… [--exempt <path>]…" >&2
  exit 2
}

lrs_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  else
    sha256sum "$1" | awk '{ print $1 }'
  fi
}

# Physical path of an existing path, symlinks followed; fails when absent.
lrs_physical() {
  local p="$1" t d n=0
  while [[ -L "$p" ]]; do
    n=$((n + 1)); (( n > 40 )) && return 1
    t=$(readlink "$p") || return 1
    case "$t" in
      /*) p="$t" ;;
      *)  p="$(dirname "$p")/$t" ;;
    esac
  done
  [[ -e "$p" ]] || return 1
  if [[ -d "$p" ]]; then
    (cd "$p" 2>/dev/null && pwd -P)
    return
  fi
  d=$(cd "$(dirname "$p")" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s\n' "$d" "$(basename "$p")"
}

# Modification time of a file in UTC, `-` when it cannot be read.
lrs_mtime_utc() {
  local s
  if s=$(stat -c %Y "$1" 2>/dev/null) && [[ "$s" =~ ^[0-9]+$ ]]; then :   # lint-bash-portability: disable=stat -c
  elif s=$(stat -f %m "$1" 2>/dev/null) && [[ "$s" =~ ^[0-9]+$ ]]; then :   # lint-bash-portability: disable=stat -f
  else echo -; return 0
  fi
  date -u -r "$s" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
    || date -u -d "@$s" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
    || echo -
}

# Value of a `**<name>**: <value>` line in a card, backticks and blanks
# trimmed; empty when absent.
lrs_card_field() {
  LC_ALL=C LRS_NAME="**$2**:" awk '
    BEGIN { name = ENVIRON["LRS_NAME"] }
    index($0, name) == 1 {
      v = substr($0, length(name) + 1)
      gsub(/`/, "", v); sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
      print v; exit
    }' "$1"
}

# The manifest's `## 인가` rows of one kind: prints each row's text.
lrs_manifest_rows() {
  LC_ALL=C LRS_KIND="- \`$2\` |" awk '
    BEGIN { kind = ENVIRON["LRS_KIND"] }
    /^## / { insec = ($0 == "## 인가"); next }
    insec && index($0, kind) == 1 { print }' "$1"
}

# One `name=value` field of a manifest row, empty when absent.
lrs_row_field() {
  LC_ALL=C LRS_NAME="$2=" awk '
    BEGIN { name = ENVIRON["LRS_NAME"] }
    {
      n = split($0, P, / \| /)
      for (i = 2; i <= n; i++) {
        f = P[i]; sub(/^[ \t]+/, "", f); sub(/[ \t]+$/, "", f)
        if (index(f, name) == 1) { print substr(f, length(name) + 1); exit }
      }
    }' <<< "$1"
}

lrs_stage_env() {
  run_dir="${CC_PIPELINE_RUN_DIR:-}"
  stage_id="${CC_PIPELINE_STAGE_ID:-}"
  if [[ -z "$run_dir" || -z "$stage_id" ]]; then
    echo "lead-read-set: CC_PIPELINE_RUN_DIR 와 CC_PIPELINE_STAGE_ID 가 모두 있어야 한다 — 아무것도 쓰지 않았다" >&2
    exit 1
  fi
  stage_key="${stage_id//#/-}"
  case "$stage_key" in
    ''|.|..|*/*) echo "lead-read-set: 스테이지 키로 쓸 수 없는 CC_PIPELINE_STAGE_ID: $stage_id" >&2; exit 1 ;;
  esac
  bdir="$run_dir/lead-read/$stage_key.boundary"
}

# --- boundary ----------------------------------------------------------------

# Assertion 1 over two NUL-separated porcelain observations turned into
# newline-separated text. Prints one violating path per line.
BOUNDARY1_AWK='
function load(f, E, N,   l, xy, p, ent, n) {
  n = 0
  while ((getline l < f) > 0) {
    if (l == "") continue
    xy = substr(l, 1, 2); p = substr(l, 4); ent = l
    if (xy ~ /[RC]/) { if ((getline l < f) > 0) ent = ent "\t" l }
    E[ent] = 1; n++
  }
  close(f)
  return n
}
function under(p, d) { return (p == d || index(p, d) == 1) }
function exempted(p,   i) {
  for (i = 1; i <= nex; i++) {
    if (p == EX[i]) return 1
    if (EX[i] ~ /\/$/ && index(p, EX[i]) == 1) return 1
  }
  return 0
}
function add(ent,   k, P, m) {
  m = split(substr(ent, 4), P, "\t")
  for (k = 1; k <= m; k++) if (P[k] != "" && !exempted(P[k])) V[P[k]] = 1
}
BEGIN {
  nex = split(ENVIRON["LRS_EXEMPT"], EX, "\n")
  load(ARGV[1], BASE); load(ARGV[2], NOW)
  for (e in BASE) if (!(e in NOW)) add(e)
  for (e in NOW) if (!(e in BASE)) {
    if (substr(e, 1, 3) == "?? " && under(substr(e, 4), "docs/")) continue
    add(e)
  }
  for (p in V) print p
  exit
}
'

# One worktree entry of a `git worktree list --porcelain` text: prints
# `<branch line>` of the entry whose worktree is LRS_WT, then its HEAD, or
# nothing.
WT_ENTRY_AWK='
BEGIN { wt = ENVIRON["LRS_WT"] }
/^worktree / { cur = substr($0, 10); hd = ""; br = ""; next }
cur == wt && /^HEAD / { hd = substr($0, 6) }
cur == wt && /^branch / { br = substr($0, 8) }
cur == wt && /^detached$/ { br = "detached" }
/^$/ { if (cur == wt && !done) { print br; print hd; done = 1 } cur = "" }
END { if (cur == wt && !done) { print br; print hd } }
'

boundary_main() {
  local records=() owners=() exempts=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --record) [[ $# -ge 2 && -n "$2" ]] || lrs_usage; records+=("$2"); shift 2 ;;
      --owner)  [[ $# -ge 2 && -n "$2" ]] || lrs_usage; owners+=("$2"); shift 2 ;;
      --exempt) [[ $# -ge 2 && -n "$2" ]] || lrs_usage; exempts+=("$2"); shift 2 ;;
      *) lrs_usage ;;
    esac
  done
  lrs_stage_env

  local f
  for f in 경계기준.status.z 경계기준.worktrees 경계기준.top 경계기준.head; do
    if [[ ! -f "$bdir/$f" ]]; then
      echo "lead-read-set: 경계 기준이 없다: $bdir/$f" >&2
      exit 1
    fi
  done
  if [[ ${#records[@]} -gt 0 ]]; then
    for f in "${records[@]}"; do
      if [[ ! -f "$f" ]]; then
        echo "lead-read-set: 이름 받은 생성 기록 파일이 없다: $f" >&2
        exit 1
      fi
    done
  fi

  local top_base top_now head_base head_now
  top_base=$(cat "$bdir/경계기준.top")
  head_base=$(cat "$bdir/경계기준.head")
  if ! top_now=$(git rev-parse --show-toplevel 2>/dev/null); then
    echo "lead-read-set: git rev-parse --show-toplevel 실패" >&2
    exit 1
  fi
  if [[ "$top_now" != "$top_base" ]]; then
    echo "lead-read-set: 저장소 최상위가 기준과 다르다 — 기준 $top_base, 지금 $top_now" >&2
    exit 1
  fi
  local wt_now
  if ! git status --porcelain -z >/dev/null 2>&1 || ! wt_now=$(git worktree list --porcelain 2>/dev/null); then
    echo "lead-read-set: git status 또는 git worktree list 실패" >&2
    exit 1
  fi
  head_now=$(git rev-parse HEAD 2>/dev/null) || head_now="-"

  # Assertion 1.
  local ex_list="" e rel v1
  if [[ ${#exempts[@]} -gt 0 ]]; then
    for e in "${exempts[@]}"; do
      rel="$e"
      case "$e" in
        "$top_now"/*) rel="${e#"$top_now"/}" ;;
      esac
      ex_list="$ex_list$rel"$'\n'
    done
  fi
  v1=$(LC_ALL=C LRS_EXEMPT="$ex_list" awk "$BOUNDARY1_AWK" \
        <(tr '\000' '\n' < "$bdir/경계기준.status.z") \
        <(git status --porcelain -z | tr '\000' '\n') | LC_ALL=C sort)

  # Assertion 2a.
  local listed rec_paths="" p n2a=0 a2_lines=""
  listed=$(LC_ALL=C awk '/^worktree / { print substr($0, 10) }' <<< "$wt_now")
  if [[ ${#records[@]} -gt 0 ]]; then
    rec_paths=$(LC_ALL=C awk '{ for (i = 1; i <= NF; i++) if (substr($i, 1, 1) == "/") { print $i; break } }' "${records[@]}" | LC_ALL=C sort -u)
  fi
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    if grep -q -x -F -- "$p" <<< "$listed"; then
      n2a=$((n2a + 1)); a2_lines="$a2_lines"$'2a-경로\t'"$p"$'\n'
    fi
  done <<< "$rec_paths"

  # Assertion 2b.
  local base_entry now_entry br_base br_now hd_entry_base hd_entry_now tree_base tree_now wt_base_seen wt_now_seen
  base_entry=$(LC_ALL=C LRS_WT="$top_base" awk "$WT_ENTRY_AWK" "$bdir/경계기준.worktrees")
  now_entry=$(LC_ALL=C LRS_WT="$top_now" awk "$WT_ENTRY_AWK" <<< "$wt_now")
  wt_base_seen="없음"; [[ -n "$base_entry" ]] && wt_base_seen="$top_base"
  wt_now_seen="없음"; [[ -n "$now_entry" ]] && wt_now_seen="$top_now"
  br_base=$(sed -n 1p <<< "$base_entry"); hd_entry_base=$(sed -n 2p <<< "$base_entry")
  br_now=$(sed -n 1p <<< "$now_entry"); hd_entry_now=$(sed -n 2p <<< "$now_entry")
  [[ -n "$br_base" ]] || br_base="없음"
  [[ -n "$br_now" ]] || br_now="없음"
  tree_base="없음"; tree_now="없음"
  if [[ -n "$hd_entry_base" ]]; then
    if ! tree_base=$(git rev-parse "$hd_entry_base^{tree}" 2>/dev/null); then
      echo "lead-read-set: 기준 HEAD 의 트리를 풀지 못했다: $hd_entry_base" >&2
      exit 1
    fi
  fi
  if [[ -n "$hd_entry_now" ]]; then
    if ! tree_now=$(git rev-parse "$hd_entry_now^{tree}" 2>/dev/null); then
      echo "lead-read-set: 지금 HEAD 의 트리를 풀지 못했다: $hd_entry_now" >&2
      exit 1
    fi
  fi

  # Assertion 2c.
  local c2="해당없음" n2c="-" o
  if [[ ${#owners[@]} -gt 0 ]]; then
    n2c=0
    while IFS= read -r p; do
      [[ -n "$p" ]] || continue
      for o in "${owners[@]}"; do
        case "$p" in
          *"cc-design-exp-$o-"*) n2c=$((n2c + 1)); break ;;
        esac
      done
    done <<< "$listed"
    if [[ "$n2c" -eq 0 ]]; then c2="통과"; else c2="실패"; fi
  fi

  local ok=1 n1=0 r1="통과" r2a="통과" rw="통과" rb="통과" rt="통과" body=""
  if [[ -n "$v1" ]]; then n1=$(printf '%s\n' "$v1" | wc -l | tr -d ' '); r1="실패"; ok=0; fi
  [[ "$n2a" -eq 0 ]] || { r2a="실패"; ok=0; }
  [[ "$wt_base_seen" == "$wt_now_seen" && "$wt_now_seen" != 없음 ]] || { rw="실패"; ok=0; }
  [[ "$br_base" == "$br_now" ]] || { rb="실패"; ok=0; }
  [[ "$tree_base" == "$tree_now" && "$tree_now" != 없음 ]] || { rt="실패"; ok=0; }
  [[ "$c2" != 실패 ]] || ok=0

  body="1"$'\t'"$r1"$'\t'"$n1"$'\n'
  if [[ -n "$v1" ]]; then
    while IFS= read -r p; do body="$body"$'1-경로\t'"$p"$'\n'; done <<< "$v1"
  fi
  body="$body"$'2a\t'"$r2a"$'\t'"$n2a"$'\n'"$a2_lines"
  body="$body"$'2b\t'"$rw"$'\tworktree\t'"$wt_base_seen"$'\t'"$wt_now_seen"$'\n'
  body="$body"$'2b\t'"$rb"$'\tbranch\t'"$br_base"$'\t'"$br_now"$'\n'
  body="$body"$'2b\t'"$rt"$'\tHEAD-tree\t'"$tree_base"$'\t'"$tree_now"$'\n'
  body="$body"$'2c\t'"$c2"$'\t'"$n2c"$'\n'
  body="$body"$'진단\tHEAD\t'"$head_base"$'\t'"$head_now"$'\n'
  if [[ "$ok" -eq 1 ]]; then
    printf '경계\t일치\n%s' "$body"
    exit 0
  fi
  printf '경계\t불일치\n%s' "$body"
  exit 3
}

# --- bundle ------------------------------------------------------------------

# Lay one phase's rows out in pieces and write them. Input: one row per line,
# `<row header fields>\037<source file>\037<start>\037<end>`. Prints, per
# piece, `<k>\t<file name>\t<rows>\t<bytes>`, or `ERR <message>`.
LAYOUT_AWK='
function dg(x) { return length(x "") }
function lay(d,   r, i, used, k, j, sz, hb, ll) {
  hb = length(pre) + 2 * d + 1 + length(post) + 1
  k = 1; used = hb
  for (r = 1; r <= nr; r++) {
    sz = HL[r]; for (i = FI[r]; i <= LA[r]; i++) sz += length(T[i]) + 1
    if (used + sz > B && used > hb) { k++; used = hb }
    PR[r] = k
    if (used + sz <= B) {
      used += sz
      for (i = FI[r]; i <= LA[r]; i++) { LP[i] = k; CT[i] = 0 }
      continue
    }
    if (used + HL[r] > B) { err = "행 머리가 조각에 들어가지 않는다: " HF[r]; return 0 }
    used += HL[r]; j = 1
    for (i = FI[r]; i <= LA[r]; i++) {
      ll = length(T[i]) + 1; CT[i] = 0
      if (used + ll > B) {
        k++; j++
        used = hb + length(cpre HF[r] cpart j post) + 1
        if (used + ll > B) { err = "줄 하나가 빈 조각에도 들어가지 않는다: " HF[r] " 의 " (SS[r] + i - FI[r]) "번째 줄"; return 0 }
        CT[i] = j
      }
      LP[i] = k; used += ll
    }
  }
  return k
}
BEGIN {
  FS = "\037"
  B = ENVIRON["LRS_B"] + 0
  pre = ENVIRON["LRS_PRE"]; post = ENVIRON["LRS_POST"]
  rpre = ENVIRON["LRS_RPRE"]; cpre = ENVIRON["LRS_CPRE"]; cpart = ENVIRON["LRS_CPART"]
  outdir = ENVIRON["LRS_DIR"]; base = ENVIRON["LRS_BASE"]
}
{
  nr++; HF[nr] = $1; S = $3 + 0; E = $4 + 0; SS[nr] = S
  HL[nr] = length(rpre $1 post) + 1
  FI[nr] = nl + 1
  c = 0
  while ((getline ln < $2) > 0) {
    c++
    if (c >= S && c <= E) { nl++; T[nl] = ln }
    if (c >= E) break
  }
  close($2)
  LA[nr] = nl
}
END {
  if (nr == 0) exit
  d = 1
  while (1) {
    N = lay(d)
    if (N == 0) { print "ERR " err; exit 1 }
    if (dg(N) <= d) break
    d = dg(N)
  }
  for (k = 1; k <= N; k++) {
    FN[k] = (k == 1 ? base ".md" : base "-" k ".md")
    printf "%s%d/%d%s\n", pre, k, N, post > (outdir "/" FN[k])
    RC[k] = 0; BY[k] = 0
  }
  for (r = 1; r <= nr; r++) {
    f = outdir "/" FN[PR[r]]
    print rpre HF[r] post > f
    RC[PR[r]]++
    for (i = FI[r]; i <= LA[r]; i++) {
      f = outdir "/" FN[LP[i]]
      if (CT[i]) { print cpre HF[r] cpart CT[i] post > f; RC[LP[i]]++ }
      print T[i] > f
      BY[LP[i]] += length(T[i]) + 1
    }
  }
  for (k = 1; k <= N; k++) { close(outdir "/" FN[k]); printf "%d\t%s\t%d\t%d\n", k, FN[k], RC[k], BY[k] }
}
'

bundle_main() {
  local lead="" dispatch="" root=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --lead)     [[ $# -ge 2 ]] || lrs_usage; lead="$2"; shift 2 ;;
      --dispatch) [[ $# -ge 2 ]] || lrs_usage; dispatch="$2"; shift 2 ;;
      --root)     [[ $# -ge 2 ]] || lrs_usage; root="$2"; shift 2 ;;
      *) lrs_usage ;;
    esac
  done
  [[ -n "$lead" && "$lead" != */* && "$lead" != .* ]] || lrs_usage
  case "$dispatch" in 드라이버|시트) ;; *) lrs_usage ;; esac
  lrs_stage_env

  local self_dir skills_root lead_file
  self_dir=$(cd "$(dirname "$0")" && pwd)
  skills_root="${SKILLS_ROOT:-$self_dir/../skills}"
  while [[ "$skills_root" == */ && "$skills_root" != "/" ]]; do
    skills_root="${skills_root%/}"
  done
  lead_file="$skills_root/$lead/SKILL.md"
  if [[ ! -f "$lead_file" ]]; then
    echo "lead-read-set: 리드 파일이 없다: $lead_file" >&2
    exit 1
  fi

  local parent out
  parent="$run_dir/lead-read"
  out="$parent/$stage_key"
  mkdir -p "$parent"

  # The boundary baseline: first call of this stage key only, before any
  # other step can fail.
  # `mkdir` is the claim: whoever creates the directory measures, and a
  # directory that already exists is never written again.
  local b_state b_top="-" b_head="-"
  if ! mkdir "$bdir" 2>/dev/null; then
    b_state="유지"
  elif b_top=$(git rev-parse --show-toplevel 2>/dev/null) \
       && git status --porcelain -z > "$bdir/경계기준.status.z" 2>/dev/null \
       && git worktree list --porcelain > "$bdir/경계기준.worktrees" 2>/dev/null \
       && b_head=$(git rev-parse HEAD 2>/dev/null); then
    printf '%s\n' "$b_top" > "$bdir/경계기준.top"
    printf '%s\n' "$b_head" > "$bdir/경계기준.head"
    b_state="새로잼"
  else
    rm -f "$bdir"/경계기준.*
    : > "$bdir/경계기준.실패"
    b_top="-"; b_head="-"
    b_state="미상"
  fi
  if [[ "$b_state" == 유지 ]]; then
    if [[ -f "$bdir/경계기준.top" && -f "$bdir/경계기준.head" ]]; then
      b_top=$(cat "$bdir/경계기준.top"); b_head=$(cat "$bdir/경계기준.head")
    else
      b_state="미상"
    fi
  fi

  work=$(mktemp -d "$parent/.new.$stage_key.XXXXXX")
  # The trap keeps the exit status: bash 3.2 otherwise leaves the trap's own
  # status when an expansion error ends the script.
  trap 'lrs_rc=$?; if [[ -n "${work:-}" ]]; then rm -rf "$work"; fi; exit "$lrs_rc"' EXIT

  # Resolve the table.
  LC_ALL=C LRS_PTR="" LRS_BND="" awk -v stages="$STAGES" -v dispset="공통 드라이버 시트" \
    "$TABLE_AWK" "$lead_file" > "$work/.struct"

  local bad=0 ln msg stage disp file part kind endp res
  if [[ $(LC_ALL=C awk -F '\t' '$1 == "NSEC" { print $2; exit }' "$work/.struct") != 1 ]]; then
    echo "lead-read-set: $lead — 울타리 밖 '## Lead read set' 이 정확히 1개가 아니다" >&2
    exit 1
  fi
  while IFS=$'\t' read -r _ ln msg; do
    echo "lead-read-set: $lead — :$ln $msg" >&2
    bad=1
  done < <(LC_ALL=C awk -F '\t' '$1 == "BAD"' "$work/.struct")

  : > "$work/.rows"
  while IFS=$'\t' read -r _ ln stage disp file part kind endp; do
    case "$stage" in 팀원:*) continue ;; esac
    case "$file" in 입력:*) continue ;; esac
    [[ "$disp" == 공통 || "$disp" == "$dispatch" ]] || continue
    if [[ "$file" == /* || "$file" == *..* || ! -f "$skills_root/$file" ]]; then
      echo "lead-read-set: $lead — :$ln 행의 파일이 스킬 루트 아래에 없다: $file" >&2
      bad=1; continue
    fi
    res=$(LC_ALL=C LRS_PART="$part" LRS_KIND="$kind" LRS_ENDP="$endp" awk "$RESOLVE_AWK" "$skills_root/$file")
    case "$res" in
      OK\ *)
        set -- $res
        printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n' "$ln" "$stage" "$file" "$part" "$kind" "$endp" "$2" "$3" "$4" >> "$work/.rows" ;;
      *)
        echo "lead-read-set: $lead — :$ln $file 「${part}」: ${res#ERR }" >&2
        bad=1 ;;
    esac
  done < <(LC_ALL=C awk -F '\t' '$1 == "ROW"' "$work/.struct")

  if [[ "$bad" -ne 0 ]]; then
    echo "lead-read-set: 해석되지 않은 행이 있어 아무것도 쓰지 않았다" >&2
    exit 1
  fi

  # Phases in the order the table first names them.
  local stages_seen report="" callout="" call_rows=0 call_bytes=0
  local s e bytes key rng sha name k fname nrow nby lay
  stages_seen=$(LC_ALL=C awk -F '\037' '!($2 in s) { s[$2] = 1; print $2 }' "$work/.rows")
  while IFS= read -r stage; do
    [[ -n "$stage" ]] || continue
    : > "$work/.seen"
    : > "$work/.srows"
    # \037 rather than a tab: a tab is IFS whitespace, so an empty field (the
    # end marker of every range but `끝`) would fold into its neighbour.
    while IFS=$'\037' read -r ln st file part kind endp bytes s e; do
      [[ "$st" == "$stage" ]] || continue
      key="$file"$'\t'"$part"$'\t'"$kind"
      if grep -q -x -F -- "$key" "$work/.seen"; then continue; fi
      printf '%s\n' "$key" >> "$work/.seen"
      rng="$kind"
      [[ "$kind" == 끝 ]] && rng="끝:\`$endp\`"
      sha=$(lrs_sha256 "$skills_root/$file")
      if [[ "$stage" == 호출출력 ]]; then
        callout="$callout$ROW_HEAD_PRE$file | $part | $rng | 줄 $s-$e | $bytes 바이트 | sha256=$sha$PIECE_HEAD_END"$'\n'
        callout="$callout$(LC_ALL=C awk -v s="$s" -v e="$e" 'NR >= s && NR <= e { print } NR > e { exit }' "$skills_root/$file"; printf x)"
        callout="${callout%x}"
        call_rows=$((call_rows + 1)); call_bytes=$((call_bytes + bytes))
        continue
      fi
      printf '%s | %s | %s | 줄 %s-%s | %s 바이트 | sha256=%s\037%s\037%s\037%s\n' \
        "$file" "$part" "$rng" "$s" "$e" "$bytes" "$sha" "$skills_root/$file" "$s" "$e" >> "$work/.srows"
    done < "$work/.rows"
    [[ "$stage" == 호출출력 ]] && continue
    name="${stage//:/-}"
    lay=$(LC_ALL=C LRS_B="$LEAD_READ_PIECE_BYTES" \
      LRS_PRE="$PIECE_HEAD_PRE$lead$PIECE_HEAD_DISP$dispatch$PIECE_HEAD_STAGE$stage$PIECE_HEAD_PART" \
      LRS_POST="$PIECE_HEAD_END" LRS_RPRE="$ROW_HEAD_PRE" LRS_CPRE="$CONT_HEAD_PRE" LRS_CPART="$CONT_HEAD_PART" \
      LRS_DIR="$work" LRS_BASE="$name" awk "$LAYOUT_AWK" "$work/.srows") || {
      echo "lead-read-set: $lead — 단계 $stage 를 조각으로 나누지 못했다: ${lay#ERR }" >&2
      echo "lead-read-set: 해석되지 않은 행이 있어 아무것도 쓰지 않았다" >&2
      exit 1
    }
    while IFS=$'\t' read -r k fname nrow nby; do
      [[ -n "$fname" ]] || continue
      report="$report$stage"$'\t'"$out/$fname"$'\t'"$nrow"$'\t'"$nby"$'\n'
    done <<< "$lay"
  done <<< "$stages_seen"

  # The evidence file.
  if [[ -z "$root" ]]; then
    root=$(git rev-parse --show-toplevel 2>/dev/null) || root=""
  fi
  local root_phys=""
  [[ -n "$root" ]] && root_phys=$(lrs_physical "$root" 2>/dev/null) || true

  local record=""
  if [[ -n "${CC_PIPELINE_MANIFEST:-}" && -n "${CC_PIPELINE_RUN_ID:-}" ]]; then
    local cand
    cand="$(dirname "$CC_PIPELINE_MANIFEST")/${CC_PIPELINE_RUN_ID}.interview.md"
    [[ -f "$cand" ]] && record="$cand"
  fi
  if [[ -n "$record" ]]; then
    lrs_evidence "$lead" "$record" "$root_phys" "$work"
    report="${report}근거"$'\t'"$out/근거.md"$'\t'"-"$'\t'"$(wc -c < "$work/근거.md" | tr -d ' ')"$'\n'
  fi

  local status
  status=$(lrs_status_lines "$record" "$b_state" "$b_top" "$b_head")

  rm -f "$work/.struct" "$work/.rows" "$work/.seen" "$work/.srows" "$work/.tokens" "$work/.evseen" "$work/.evlines"

  # Replace the output directory whole.
  local old=""
  if [[ -e "$out" ]]; then
    old="$parent/.old.$stage_key.$$.$RANDOM"
    while [[ -e "$old" ]]; do old="$parent/.old.$stage_key.$$.$RANDOM"; done
    mv "$out" "$old"
  fi
  mv "$work" "$out"
  work=""
  if [[ -n "$old" ]]; then rm -rf "$old"; fi

  printf '%s' "$report"
  printf '%s\n' "$status"
  printf '<!-- cc-lead-read-stdout v1; stage=호출출력; rows=%s; bytes=%s -->\n' "$call_rows" "$call_bytes"
  printf '%s' "$callout"
  printf '<!-- cc-lead-read-stdout end -->\n'
  exit 0
}

# The six `상태` lines. Uses run_dir, bdir and the pipeline variables.
lrs_status_lines() {
  local record="$1" b_state="$2" b_top="$3" b_head="$4"
  local T=$'\t' manifest="${CC_PIPELINE_MANIFEST:-}" main_wt="" rows n

  # The listing's first `worktree ` line is the main worktree. awk reads the
  # whole listing: under pipefail a reader that stops early makes git fail with
  # SIGPIPE once the listing outgrows the pipe, and the path would be dropped.
  main_wt=$(git worktree list --porcelain 2>/dev/null | LC_ALL=C awk '/^worktree / && !d { print substr($0, 10); d = 1 }') || main_wt=""
  [[ -n "$main_wt" ]] || main_wt=$(git rev-parse --show-toplevel 2>/dev/null) || main_wt=""

  # 인터뷰기록
  local r_sha="-" row_sha="-" verdict
  if [[ -n "$manifest" && -f "$manifest" ]]; then
    rows=$(lrs_manifest_rows "$manifest" "사전 인가" | grep -F '인터뷰 기록=' || true)
  else
    rows=""
  fi
  n=0; [[ -n "$rows" ]] && n=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
  if [[ "$n" -eq 1 ]]; then
    row_sha=$(lrs_row_field "$rows" sha256); [[ -n "$row_sha" ]] || row_sha="-"
  fi
  if [[ -z "$record" ]]; then
    verdict="파일없음"
  else
    r_sha=$(lrs_sha256 "$record")
    if [[ "$n" -eq 0 ]]; then verdict="행없음"
    elif [[ "$row_sha" == "$r_sha" ]]; then verdict="일치"
    else verdict="불일치"
    fi
  fi
  printf '상태%s인터뷰기록%s%s%s%s%s%s%s%s\n' "$T" "$T" "${record:--}" "$T" "$r_sha" "$T" "$row_sha" "$T" "$verdict"

  # 베이스설계
  local b_doc="-" b_rsha="-" b_obs="-" b_tok="-" b_ver bpath ticket slug reg
  if [[ -n "$manifest" && -f "$manifest" ]]; then
    rows=$(lrs_manifest_rows "$manifest" "베이스 설계")
  else
    rows=""
  fi
  n=0; [[ -n "$rows" ]] && n=$(printf '%s\n' "$rows" | wc -l | tr -d ' ')
  if [[ "$n" -eq 0 ]]; then
    b_ver="행없음"
  elif [[ "$n" -gt 1 ]]; then
    b_ver="행오류"
  else
    bpath=$(lrs_row_field "$rows" 문서)
    b_rsha=$(lrs_row_field "$rows" sha256)
    ticket=$(lrs_row_field "$rows" 티켓)
    if [[ -z "$bpath" || -z "$b_rsha" || -z "$ticket" || -z "$main_wt" ]]; then
      b_ver="행오류"; [[ -n "$b_rsha" ]] || b_rsha="-"
    else
      b_doc="$main_wt/$bpath"
      slug=$(basename "$bpath" .md)
      reg="$main_wt/docs/design-base/$slug.tickets.md"
      if [[ -f "$reg" ]]; then
        b_tok=$(LC_ALL=C awk 'NR == 1 { if (match($0, /cc-design-base-tickets v[0-9]+/)) print substr($0, RSTART, RLENGTH); else print "미상"; exit }' "$reg")
        [[ -n "$b_tok" ]] || b_tok="미상"
      else
        b_tok="없음"
      fi
      if [[ -f "$b_doc" ]]; then
        b_obs=$(lrs_sha256 "$b_doc")
        if [[ "$b_obs" == "$b_rsha" ]]; then b_ver="일치"
        elif grep -q -F -- "$b_obs" "$run_dir"/design/*/upper-revision.md 2>/dev/null; then b_ver="개정기록"
        else b_ver="불일치"
        fi
        if [[ "$b_ver" == 일치 && "$b_tok" != 없음 && "$b_tok" != "cc-design-base-tickets v1" ]]; then b_ver="불일치"; fi
      else
        b_obs="파일없음"; b_ver="불일치"
      fi
    fi
  fi
  printf '상태%s베이스설계%s%s%s%s%s%s%s%s%s%s\n' "$T" "$T" "$b_doc" "$T" "$b_rsha" "$T" "$b_obs" "$T" "$b_tok" "$T" "$b_ver"

  # 문서
  local d_path="미상" d_has="없음" d_bytes="-" d_mtime="-" d_sha="-" d_h2="-" dl
  if [[ -n "$manifest" && -f "$manifest" && -n "$main_wt" ]]; then
    dl=$(LC_ALL=C awk 'index($0, "**설계 문서**: ") == 1 { print substr($0, length("**설계 문서**: ") + 1) }' "$manifest")
    n=0; [[ -n "$dl" ]] && n=$(printf '%s\n' "$dl" | wc -l | tr -d ' ')
    if [[ "$n" -eq 1 ]]; then
      dl="${dl//\`/}"
      case "$dl" in
        /*) d_path="$dl" ;;
        *)  d_path="$main_wt/$dl" ;;
      esac
    fi
  fi
  if [[ "$d_path" != 미상 && -f "$d_path" ]]; then
    d_has="있음"
    d_bytes=$(wc -c < "$d_path" | tr -d ' ')
    d_mtime=$(lrs_mtime_utc "$d_path")
    d_sha=$(lrs_sha256 "$d_path")
    d_h2=$(LC_ALL=C awk '/^## / { print; exit }' "$d_path" | tr '\t' ' ')
    [[ -n "$d_h2" ]] || d_h2="-"
  fi
  printf '상태%s문서%s%s%s%s%s%s%s%s%s%s%s%s\n' "$T" "$T" "$d_path" "$T" "$d_has" "$T" "$d_bytes" "$T" "$d_mtime" "$T" "$d_sha" "$T" "$d_h2"

  # 답카드
  local card="${CC_PIPELINE_HALT_ANSWER:-}" c_dig="-" c_calc="-" c_ver="없음" c_rec
  if [[ -n "$card" && "$card" != "(없음)" ]]; then
    c_ver="불일치"
    if [[ -f "$card" ]]; then
      c_dig=$(lrs_card_field "$card" "기록 다이제스트"); [[ -n "$c_dig" ]] || c_dig="-"
      c_rec=$(lrs_card_field "$card" "중단 기록")
      if [[ -n "$c_rec" && -f "$c_rec" ]]; then
        c_calc=$(lrs_sha256 "$c_rec")
        [[ "$c_calc" == "$c_dig" ]] && c_ver="일치"
      fi
    fi
  else
    card="-"
  fi
  printf '상태%s답카드%s%s%s%s%s%s%s%s\n' "$T" "$T" "$card" "$T" "$c_dig" "$T" "$c_calc" "$T" "$c_ver"

  # 재진입카드
  local rcard="${CC_PIPELINE_REENTRY_CARD:-}" r_stage="-" r_ver="없음"
  if [[ -n "$rcard" && "$rcard" != "(없음)" ]]; then
    r_ver="불일치"
    if [[ -f "$rcard" ]]; then
      r_stage=$(lrs_card_field "$rcard" "스테이지"); [[ -n "$r_stage" ]] || r_stage="-"
      [[ "$r_stage" == "${CC_PIPELINE_STAGE_ID:-}" ]] && r_ver="일치"
    fi
  else
    rcard="-"
  fi
  printf '상태%s재진입카드%s%s%s%s%s%s\n' "$T" "$T" "$rcard" "$T" "$r_stage" "$T" "$r_ver"

  # 경계기준
  printf '상태%s경계기준%s%s%s%s%s%s%s%s%s%s' "$T" "$T" "$bdir/경계기준.status.z" "$T" "$bdir/경계기준.worktrees" "$T" "$b_top" "$T" "$b_head" "$T" "$b_state"
}

# Write `<work>/근거.md` from the interview record.
lrs_evidence() {
  local lead="$1" record="$2" root_phys="$3" work="$4"
  local ev="$work/근거.md"
  printf '<!-- cc-lead-read-evidence v1; lead=%s; record=%s; root=%s -->\n' "$lead" "$record" "${root_phys:-없음}" > "$ev"

  # One record line per token: "<record line>\037<token>\037<lines>\037<quotes>"
  # where <lines> is a comma list of line numbers and <quotes> the 「」 texts
  # (separated by \001) that follow the token on the same line.
  LC_ALL=C awk '
    /^## / { insec = ($0 == "## 탐색 결과" || $0 == "## 재현 근거"); next }
    !insec { next }
    {
      line = $0; out = ""
      # Collect quotes with their positions.
      nq = 0; rest = line; off = 0
      while ((p = index(rest, "「")) > 0) {
        r2 = substr(rest, p + length("「"))
        q = index(r2, "」")
        if (q == 0) break
        nq++; QP[nq] = off + p; QT[nq] = substr(r2, 1, q - 1)
        adv = p + length("「") + q - 1 + length("」") - 1
        off += adv; rest = substr(rest, adv + 1)
      }
      # Collect path tokens with their positions.
      nt = 0; rest = line; off = 0
      while (match(rest, /[$A-Za-z0-9_.~\/+-]*\/[$A-Za-z0-9_.~\/+-]*/)) {
        ms = RSTART; ml = RLENGTH
        tok = substr(rest, ms, ml); pos = off + ms
        after = substr(rest, ms + ml)
        sub(/[.,;)]+$/, "", tok)
        nums = ""
        if (match(after, /^:[0-9]+/)) {
          nums = substr(after, 2, RLENGTH - 1); after = substr(after, RLENGTH + 1)
          while (match(after, /^, *:[0-9]+/)) {
            s = substr(after, 1, RLENGTH); sub(/^, *:/, "", s)
            nums = nums "," s; after = substr(after, RLENGTH + 1)
          }
        }
        if (tok ~ /\// && tok != "/") { nt++; TP[nt] = pos; TT[nt] = tok; TN[nt] = nums }
        adv = ms + ml - 1
        off += adv; rest = substr(rest, adv + 1)
      }
      for (k = 1; k <= nt; k++) {
        qs = ""
        for (j = 1; j <= nq; j++) {
          if (QP[j] > TP[k] && (k == nt || QP[j] < TP[k + 1])) qs = qs (qs == "" ? "" : "\001") QT[j]
        }
        printf "%d\037%s\037%s\037%s\n", NR, TT[k], TN[k], qs
      }
    }
  ' "$record" > "$work/.tokens"

  : > "$work/.evseen"
  : > "$work/.evlines"
  local rln tok nums quotes scope phys key total l s e q hits cnt i hl qmatch
  local -a lns qtext qhits
  while IFS=$'\037' read -r rln tok nums quotes; do
    [[ -n "$tok" ]] || continue
    # Scope: an absolute path, a home path, a path through a shell variable
    # or one climbing out is never read.
    scope=in
    case "$tok" in
      /*|'~'*|*'$'*) scope=out ;;
    esac
    case "/$tok/" in */../*) scope=out ;; esac
    phys=""
    if [[ "$scope" == in && -n "$root_phys" ]]; then
      if phys=$(lrs_physical "$root_phys/$tok" 2>/dev/null); then
        case "$phys" in
          "$root_phys"|"$root_phys"/*) ;;
          *) scope=out ;;
        esac
      else
        phys=""
      fi
    elif [[ -z "$root_phys" ]]; then
      scope=out
    fi
    if [[ "$scope" == out ]]; then
      key="out"$'\t'"$tok"
      grep -q -x -F -- "$key" "$work/.evseen" && continue
      printf '%s\n' "$key" >> "$work/.evseen"
      printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 범위 밖 -->\n' "$rln" "$tok" >> "$ev"
      continue
    fi
    if [[ -z "$phys" ]]; then
      key="none"$'\t'"$tok"
      grep -q -x -F -- "$key" "$work/.evseen" && continue
      printf '%s\n' "$key" >> "$work/.evseen"
      printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 없음 -->\n' "$rln" "$tok" >> "$ev"
      continue
    fi
    if [[ -d "$phys" ]]; then
      key="dir"$'\t'"$tok"
      grep -q -x -F -- "$key" "$work/.evseen" && continue
      printf '%s\n' "$key" >> "$work/.evseen"
      printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 있음(디렉터리) -->\n' "$rln" "$tok" >> "$ev"
      continue
    fi
    total=$(LC_ALL=C awk 'END { print NR }' "$phys")
    if [[ -z "$nums" && -z "$quotes" ]]; then
      key="file"$'\t'"$tok"
      grep -q -x -F -- "$key" "$work/.evseen" && continue
      printf '%s\n' "$key" >> "$work/.evseen"
      printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 있음 | %s 바이트 | %s 줄 -->\n' \
        "$rln" "$tok" "$(wc -c < "$phys" | tr -d ' ')" "$total" >> "$ev"
      continue
    fi
    # The quotes' hit lines first, so a line window can name the quotes that
    # match inside it.
    qtext=(); qhits=()
    if [[ -n "$quotes" ]]; then
      while IFS= read -r q; do
        [[ -n "$q" ]] || continue
        qtext+=("$q")
        qhits+=("$(grep -n -F -- "$q" "$phys" | head -n 5 | cut -d: -f1 | tr '\n' ' ' || true)")
      done < <(printf '%s\n' "$quotes" | tr '\001' '\n')
    fi
    if [[ -n "$nums" ]]; then
      IFS=, read -r -a lns <<< "$nums"
      for l in "${lns[@]}"; do
        s=$((l - 3)); (( s < 1 )) && s=1
        e=$((l + 3)); (( e > total )) && e=$total
        key="win"$'\t'"$phys"$'\t'"$s"$'\t'"$e"
        grep -q -x -F -- "$key" "$work/.evseen" && continue
        printf '%s\n' "$key" >> "$work/.evseen"
        qmatch=""
        i=0
        while [[ $i -lt ${#qtext[@]} ]]; do
          for hl in ${qhits[$i]}; do
            if (( hl >= s && hl <= e )); then qmatch="${qmatch}「${qtext[$i]}」"; break; fi
          done
          i=$((i + 1))
        done
        [[ -n "$qmatch" ]] && qmatch=" | 맞는 인용 $qmatch"
        printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 줄 %s | 앞뒤 3줄 %s-%s%s -->\n' "$rln" "$tok" "$l" "$s" "$e" "$qmatch" >> "$ev"
        if (( l >= 1 && l <= total )); then
          lrs_evidence_lines "$phys" "$work" "$s" "$e" >> "$ev"
        else
          printf '(줄 %s 은 파일의 %s 줄 밖)\n' "$l" "$total" >> "$ev"
        fi
      done
    fi
    i=0
    while [[ $i -lt ${#qtext[@]} ]]; do
      q="${qtext[$i]}"; hits="${qhits[$i]}"
      i=$((i + 1))
      key="quote"$'\t'"$phys"$'\t'"$q"
      grep -q -x -F -- "$key" "$work/.evseen" && continue
      printf '%s\n' "$key" >> "$work/.evseen"
      cnt=$(grep -c -F -- "$q" "$phys" || true)
      printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 인용 「%s」 | 일치 %s줄 -->\n' "$rln" "$tok" "$q" "${cnt:-0}" >> "$ev"
      for hl in $hits; do
        lrs_evidence_lines "$phys" "$work" "$hl" "$hl" >> "$ev"
      done
    done
  done < "$work/.tokens"
}

# Lines s..e of a file as `<n>: <text>`; a line already in 근거.md is listed
# as `<n>: (본문은 앞에 실음)` instead, and the rest are recorded as written.
lrs_evidence_lines() {
  local phys="$1" work="$2" s="$3" e="$4" done_list
  done_list=$(LC_ALL=C LRS_P="$phys" awk -F '\037' 'BEGIN { p = ENVIRON["LRS_P"] } $1 == p { printf ",%s", $2 }' "$work/.evlines")
  LC_ALL=C LRS_DONE="$done_list," awk -v s="$s" -v e="$e" '
    BEGIN { d = ENVIRON["LRS_DONE"] }
    NR >= s && NR <= e {
      if (index(d, "," NR ",") > 0) printf "%d: (본문은 앞에 실음)\n", NR
      else printf "%d: %s\n", NR, $0
    }
    NR > e { exit }' "$phys"
  LC_ALL=C LRS_P="$phys" LRS_DONE="$done_list," awk -v s="$s" -v e="$e" '
    BEGIN { d = ENVIRON["LRS_DONE"]; p = ENVIRON["LRS_P"] }
    NR >= s && NR <= e && index(d, "," NR ",") == 0 { printf "%s\037%d\n", p, NR }
    NR > e { exit }' "$phys" >> "$work/.evlines"
}

[[ $# -ge 1 ]] || lrs_usage
sub="$1"; shift
case "$sub" in
  bundle)   bundle_main "$@" ;;
  boundary) boundary_main "$@" ;;
  *)        lrs_usage ;;
esac
