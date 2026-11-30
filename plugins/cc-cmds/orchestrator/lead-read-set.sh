#!/usr/bin/env bash
# Bundle what an unattended design lead Reads, one file per phase.
#
# A design lead's `## Lead read set` table names, row by row, the parts of
# other skill files it Reads and the phase it Reads them in. Reading those
# rows one Read at a time costs one request each; this helper resolves the
# rows of one phase and writes their spans into one file, so the lead Reads
# one file per phase instead.
#
# Two uses:
#
#   LEAD_READ_SET_SOURCE_ONLY=1 . lead-read-set.sh
#     Defines the parser — the fence tracker, the span resolver and the table
#     reader (`FENCE_AWK`, `RESOLVE_AWK`, `TABLE_AWK`) and the phase list
#     `STAGES` — and returns. Nothing else runs: no shell option and no
#     `LC_ALL` is set in the caller. `scripts/lint-lead-read-set.sh` sources it
#     this way, so the bytes the lint measures and the bytes a bundle carries
#     come from the same programs.
#
#   lead-read-set.sh bundle --lead <skill> --dispatch <드라이버|시트> [--root <repo top>]
#     Writes `${CC_PIPELINE_RUN_DIR}/lead-read/<stage key>/<phase>.md` for
#     every phase of the lead's table, where `<stage key>` is
#     `CC_PIPELINE_STAGE_ID` with `#` turned into `-` and `<phase>` is the
#     phase name with `:` turned into `-`. A phase file holds the `공통` rows
#     and the rows of the given dispatcher; `입력:` rows (run inputs the lead
#     Reads itself) and `팀원:` rows (a member's reads) are left out, and a row
#     whose (file, part, range) repeats one earlier in the same phase is
#     written once. Each row is a header comment naming the file, the part,
#     the range, the line span, its bytes and the source file's sha256,
#     followed by the span's bytes verbatim. Standard output carries one line
#     per phase file: `<phase><TAB><path><TAB><rows><TAB><bytes>`.
#
#     When `<dir of CC_PIPELINE_MANIFEST>/<CC_PIPELINE_RUN_ID>.interview.md`
#     exists, `근거.md` is written too: the paths, line numbers and 「」
#     quotes of the record's `## 탐색 결과` and `## 재현 근거` expanded from the
#     current tree under `--root` (default: `git rev-parse --show-toplevel` of
#     the working directory). Nothing in the record is executed, and a path
#     whose physical location is outside `--root` is listed as out of scope
#     and not read.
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
# Exit codes (bundle):
#   0 — every phase file written
#   1 — a row did not resolve, the lead's file is missing, or
#       CC_PIPELINE_RUN_DIR / CC_PIPELINE_STAGE_ID is empty (nothing written)
#   2 — usage error
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`.
# Every awk call is prefixed with `LC_ALL=C`, so lengths are bytes.
#
# Text that carries backslashes (parts, fixed sentences) reaches awk through
# ENVIRON, never `-v`: `-v` expands escape sequences and would compare a
# different string.

# --- parser (shared with scripts/lint-lead-read-set.sh) ----------------------

STAGES='파견전 경계 라운드2+ 재진입 합성 워크스루 정합 감사:Step4 감사:Step5 감사:Step6 감사:Step7 팀원:verification 팀원:verification-실험 팀원:도메인'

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

# --- bundle ------------------------------------------------------------------

set -euo pipefail

lrs_usage() {
  echo "usage: lead-read-set.sh bundle --lead <skill> --dispatch <드라이버|시트> [--root <repo top>]" >&2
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

[[ $# -ge 1 ]] || lrs_usage
sub="$1"; shift
[[ "$sub" == bundle ]] || lrs_usage

lead=""; dispatch=""; root=""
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

record=""
if [[ -n "${CC_PIPELINE_MANIFEST:-}" && -n "${CC_PIPELINE_RUN_ID:-}" ]]; then
  cand="$(dirname "$CC_PIPELINE_MANIFEST")/${CC_PIPELINE_RUN_ID}.interview.md"
  [[ -f "$cand" ]] && record="$cand"
fi

parent="$run_dir/lead-read"
out="$parent/$stage_key"
mkdir -p "$parent"
work=$(mktemp -d "$parent/.new.$stage_key.XXXXXX")
cleanup_work() { if [[ -n "${work:-}" ]]; then rm -rf "$work"; fi; }
trap cleanup_work EXIT

# Resolve the table.
LC_ALL=C LRS_PTR="" LRS_BND="" awk -v stages="$STAGES" -v dispset="공통 드라이버 시트" \
  "$TABLE_AWK" "$lead_file" > "$work/.struct"

bad=0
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
stages_seen=$(LC_ALL=C awk -F '\037' '!($2 in s) { s[$2] = 1; print $2 }' "$work/.rows")
report=""
while IFS= read -r stage; do
  [[ -n "$stage" ]] || continue
  name="${stage//:/-}.md"
  f="$work/$name"
  printf '<!-- cc-lead-read v1; lead=%s; dispatch=%s; stage=%s -->\n' "$lead" "$dispatch" "$stage" > "$f"
  nrow=0; nbytes=0
  : > "$work/.seen"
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
    printf '<!-- cc-lead-read-row: %s | %s | %s | 줄 %s-%s | %s 바이트 | sha256=%s -->\n' \
      "$file" "$part" "$rng" "$s" "$e" "$bytes" "$sha" >> "$f"
    LC_ALL=C awk -v s="$s" -v e="$e" 'NR >= s && NR <= e { print } NR > e { exit }' "$skills_root/$file" >> "$f"
    nrow=$((nrow + 1)); nbytes=$((nbytes + bytes))
  done < "$work/.rows"
  report="$report$stage"$'\t'"$out/$name"$'\t'"$nrow"$'\t'"$nbytes"$'\n'
done <<< "$stages_seen"

# The evidence file.
if [[ -n "$record" ]]; then
  if [[ -z "$root" ]]; then
    root=$(git rev-parse --show-toplevel 2>/dev/null) || root=""
  fi
  root_phys=""
  [[ -n "$root" ]] && root_phys=$(lrs_physical "$root" 2>/dev/null) || true
  ev="$work/근거.md"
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
    if [[ -n "$nums" ]]; then
      IFS=, read -r -a lns <<< "$nums"
      for l in "${lns[@]}"; do
        key="line"$'\t'"$tok"$'\t'"$l"
        grep -q -x -F -- "$key" "$work/.evseen" && continue
        printf '%s\n' "$key" >> "$work/.evseen"
        s=$((l - 3)); (( s < 1 )) && s=1
        e=$((l + 3)); (( e > total )) && e=$total
        printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 줄 %s | 앞뒤 3줄 %s-%s -->\n' "$rln" "$tok" "$l" "$s" "$e" >> "$ev"
        if (( l >= 1 && l <= total )); then
          LC_ALL=C awk -v s="$s" -v e="$e" 'NR >= s && NR <= e { printf "%d: %s\n", NR, $0 } NR > e { exit }' "$phys" >> "$ev"
        else
          printf '(줄 %s 은 파일의 %s 줄 밖)\n' "$l" "$total" >> "$ev"
        fi
      done
    fi
    if [[ -n "$quotes" ]]; then
      while IFS= read -r q; do
        [[ -n "$q" ]] || continue
        key="quote"$'\t'"$tok"$'\t'"$q"
        grep -q -x -F -- "$key" "$work/.evseen" && continue
        printf '%s\n' "$key" >> "$work/.evseen"
        hits=$(grep -n -F -- "$q" "$phys" | head -n 5 || true)
        cnt=$(grep -c -F -- "$q" "$phys" || true)
        printf '\n<!-- cc-lead-read-evidence-row: 기록 줄 %s | %s | 인용 「%s」 | 일치 %s줄 -->\n' "$rln" "$tok" "$q" "${cnt:-0}" >> "$ev"
        [[ -n "$hits" ]] && printf '%s\n' "$hits" | sed 's/^\([0-9]*\):/\1: /' >> "$ev"
      done < <(printf '%s\n' "$quotes" | tr '\001' '\n')
    fi
  done < "$work/.tokens"
  report="${report}근거"$'\t'"$out/근거.md"$'\t'"-"$'\t'"$(wc -c < "$ev" | tr -d ' ')"$'\n'
fi

rm -f "$work/.struct" "$work/.rows" "$work/.seen" "$work/.tokens" "$work/.evseen"

# Replace the output directory whole.
old=""
if [[ -e "$out" ]]; then
  old="$parent/.old.$stage_key.$$.$RANDOM"
  while [[ -e "$old" ]]; do old="$parent/.old.$stage_key.$$.$RANDOM"; done
  mv "$out" "$old"
fi
mv "$work" "$out"
work=""
if [[ -n "$old" ]]; then rm -rf "$old"; fi

printf '%s' "$report"
exit 0
