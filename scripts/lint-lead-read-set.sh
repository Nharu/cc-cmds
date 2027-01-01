#!/usr/bin/env bash
# Pin what the unattended discuss, audit and solo design leads and the
# unattended review lead Read before they dispatch.
#
# A lead that Reads whole shared contracts (`design/SKILL.md`'s Step 3 and
# Step 4 span, `_common/agent-team-protocol.md`, `_common/verification.md`, the
# review report template) before its first spawn Reads them again after every
# compaction. Each lead therefore declares,
# in one `## Lead read set` table, the parts it Reads and the phase it Reads
# them in. The source files are not edited: a row names a verbatim heading or
# line start in its source, so a retitle or duplicate there fails here
# instead of leaving the lead reading nothing.
#
#   Rule 1 (presence and place) — exactly one `## Lead read set` outside code
#     fences, its preceding `##` heading `## Control-Flow Invariants` and its
#     following one `## Workflow` (`## Dispatcher` for the solo lead); at
#     least one `파견전` lead row; one
#     `**파견전 상한**` line; the lead's own compaction pointer sentence
#     (`lead_pointer`) once inside the CFI section.
#   Rule 2 (row grammar) — five cells, each from its closed set.
#   Rule 3 (resolution) — a file row names a file under the skills root; a
#     heading part equals exactly one whole line outside fences, any other part
#     starts exactly one line outside fences (leading whitespace ignored); an
#     `끝:` marker resolves to exactly one line after the part; no row names the
#     declaring lead's own files, except in the `구성원공용` phase, whose piece
#     hands members the lead's own rules verbatim.
#   Rule 4 (spans) — each row's span is measured in `LC_ALL=C` bytes.
#   Rule 5 (direct coverage) — every Read directive in the lead naming
#     `${CLAUDE_SKILL_DIR}/../<file>.md` has a row for that file; one inside
#     `## Workflow` above the lead's boundary heading needs a `파견전` row.
#     A path mentioned with no Read verb, a path outside the skills root and a
#     non-`.md` path are not directives. A `팀원:` or `구성원공용` row covers no
#     directive: the lead does not Read it.
#   Rule 6 (transitive coverage) — a Read directive line inside a span the lead
#     itself Reads (prefixed or bare `_common/…`, `references/…`) names a file that has
#     a row; when that file has no `전체` row, the (span file, named file) pair
#     is one of the lead's override pairs and its override sentence is in the
#     lead verbatim. Only directive lines count: a path mentioned in prose
#     inside a span is not one.
#   Rule 7 (ceiling) — for each dispatcher, the lead's SKILL.md bytes plus the
#     `파견전` and `호출출력` spans of `공통` and that dispatcher are at most the
#     lead's constant, and the declared `**파견전 상한**` equals the constant.
#     Run inputs (`입력:`) are outside the sum and only printed.
#   Rule 8 (no whole reads) — no `전체` row for a forbidden file; a Read
#     directive below the CFI heading naming one carries a part, `§` or the
#     fixed tail on its line; every `입력:` row is `전체`. The solo lead may
#     Read `_common/verification.md` whole: it follows that file as written.
#   Rule 9 (audit whole read) — exactly one line of the audit lead's
#     `### Step 1: Resolve, validate, FREEZE` starts with
#     `2. **Read the whole document.**`: the deterministic checks take the
#     whole audited document as their input.
#   Rule 10 (skip) — a lead whose SKILL.md is absent is SKIPped.
#   Rule 11 (document size table) — for the audit, the re-convergence and the
#     implementation, the lead's reads before the design document are at most
#     run.sh's ceiling for that kind, and the kind's threshold and warning
#     threshold equal this script's literals. A kind whose SKILL.md is absent
#     has its first check SKIPped; the other two still run.
#   Rule 12 (call output) — `호출출력` rows appear in the solo lead's table
#     only, and together carry at most 16,000 bytes: the bundle call prints
#     them on its standard output instead of writing a piece.
#   Rule 13 (solo verification cover) — the solo lead's `_common/verification.md`
#     rows are one `전체` row, or part rows that cover lines 1..n of the file
#     exactly once, with no overlap and no gap.
#   Rule 14 (piece room) — every line of every bundled span, its newline
#     included, is at most `LEAD_READ_PIECE_BYTES` less the longest piece
#     header the lead can get (its name, its longest dispatcher and phase, and
#     `part=` digits bounded by the lead's total span bytes), less the row's
#     continuation header, less two newlines; so the helper's split never meets
#     a line it cannot place.
#   Rule 15 (member piece) — the `구성원공용` rows, with the piece header and
#     their row headers, fit in one piece of `LEAD_READ_PIECE_BYTES`: a member
#     is handed that one path.
#   Rule 16 (member size) — the spans of the review lead's `구성원공용` rows,
#     headers left out, are at most MEMBER_SPAN_MAX bytes together: every member
#     of every round Reads that piece, so each byte is paid once per member.
#
# Text that carries backslashes (parts, fixed sentences) reaches awk through
# ENVIRON, never `-v`: `-v` expands escape sequences and would compare a
# different string.
#
# What this does not check: that a row is the RIGHT part for an obligation.
# That correspondence is the design's obligation table, read by hand.
#
# Usage:
#   bash scripts/lint-lead-read-set.sh
#   SKILLS_ROOT=<dir> bash scripts/lint-lead-read-set.sh            # fixture test
#   LEAD_READ_SET_CEILING=<bytes> SKILLS_ROOT=<dir> bash …           # fixture ceiling
#
# LEAD_READ_SET_CEILING replaces every lead's constant, so a fixture tree of a
# few kilobytes can exercise the ceiling rule; the real tree runs with the
# constants below.
#
# Exit codes:
#   0 — every present lead passes
#   1 — at least one violation
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
skills_root="${SKILLS_ROOT:-$repo_root/plugins/cc-cmds/skills}"
while [[ "$skills_root" == */ && "$skills_root" != "/" ]]; do
  skills_root="${skills_root%/}"
done

export LC_ALL=C

LEADS=(design-discuss-unattended design-audit-unattended design-solo-unattended review-unattended)

# --- constants ---------------------------------------------------------------

# The orchestrator's design document size table, read once from run.sh in a
# subshell so its shell options and variables stay out of this script. One
# line per kind: `<kind> <ceiling> <threshold> <warning threshold>`. A failed
# read leaves it empty, and the lint fails rather than falling back to a
# constant.
size_table=$( (
  CC_ORCH_SOURCE_ONLY=1 . "$repo_root/plugins/cc-cmds/orchestrator/run.sh" >/dev/null 2>&1 || exit 1
  for k in audit reconverge implement; do
    c=$(doc_size_ceiling "$k") || exit 1
    tw=$(doc_size_threshold "$k") || exit 1
    printf '%s %s %s %s\n' "$k" "$c" "$(printf '%s' "$tw" | cut -f1)" "$(printf '%s' "$tw" | cut -f2)"
  done
) 2>/dev/null || true)
if [[ $(printf '%s\n' "$size_table" | awk 'NF == 4 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/' | wc -l | tr -d ' ') != 3 ]]; then
  echo "FAIL: run.sh 의 문서 크기 표(doc_size_ceiling·doc_size_threshold)를 읽지 못했다" >&2
  exit 1
fi
size_field() { printf '%s\n' "$size_table" | awk -v k="$1" -v c="$2" '$1 == k { print $c; exit }'; }

# Measured sum + at most 5%, rounded up to the next 1,000. The audit lead's
# is the size table's audit ceiling. The solo lead's is the smaller of its own
# measured sum + 5% and the discuss lead's, so a lighter arm never gets a
# larger read budget than the heavy one.
lead_ceiling() {
  case "$1" in
    design-discuss-unattended) echo 199000 ;;
    design-audit-unattended)   size_field audit 2 ;;
    design-solo-unattended)    echo 118000 ;;
    review-unattended)         echo 222000 ;;
  esac
}

# Rule 11's kinds, the skill each one dispatches, and the thresholds the size
# table must give: literals, never recomputed from the table, so a change of
# the budget, the band or a ceiling fails here until these move with it.
SIZE_KINDS="audit:design-audit-unattended:319000:295000 reconverge:design-reconverge:285000:261000 implement:implement-unattended:299000:275000"

# The heading below which a Workflow directive is no longer pre-dispatch.
lead_boundary() {
  case "$1" in
    design-discuss-unattended) echo '### Step 5: `presentation.md` (seat dispatch only)' ;;
    design-audit-unattended)   echo '### Step 4: Witness collection (no resume)' ;;
    design-solo-unattended)    echo '### Step 7U: Re-read, slicing self-check, requirement list, residual ladder, freeze' ;;
    review-unattended)         echo '### Step 5: Result Synthesis & Documentation (Korean) — the terminal step' ;;
  esac
}

lead_dispatchers() {
  case "$1" in
    design-discuss-unattended) echo '드라이버 시트' ;;
    design-audit-unattended)   echo '공통' ;;
    design-solo-unattended)    echo '드라이버' ;;
    review-unattended)         echo '드라이버' ;;
  esac
}

lead_dispatch_set() {
  case "$1" in
    design-discuss-unattended) echo '공통 드라이버 시트' ;;
    design-audit-unattended)   echo '공통' ;;
    design-solo-unattended)    echo '드라이버' ;;
    review-unattended)         echo '드라이버' ;;
  esac
}

# The `##` headings directly before and after `## Lead read set`. The solo
# lead's `## Dispatcher` follows its CFI section, and the table sits between
# them so the post-compaction reattachment still reaches it.
lead_neighbours() {
  case "$1" in
    design-solo-unattended) printf '%s\t%s\n' '## Control-Flow Invariants' '## Dispatcher' ;;
    *)                      printf '%s\t%s\n' '## Control-Flow Invariants' '## Workflow' ;;
  esac
}

# A forbidden file a lead may still Read whole: the solo lead follows
# `_common/verification.md` as written, with no team seat to split it across.
lead_whole_exempt() {
  case "$1|$2" in
    "design-solo-unattended|_common/verification.md") return 0 ;;
  esac
  return 1
}

# The most bytes the solo lead's `호출출력` rows may carry together: they reach
# the lead on the bundle call's standard output, not in a piece.
CALL_OUTPUT_MAX=16000

# The most bytes the review lead's `구성원공용` spans may carry together.
MEMBER_SPAN_MAX=15230

FORBIDDEN_WHOLE=(
  "design/SKILL.md"
  "_common/agent-team-protocol.md"
  "_common/verification.md"
  "_common/sidecar.md"
  "_common/pipeline-sidecar.md"
  "review/references/02-review-report-template.md"
)

# Literal text is read from a quoted heredoc with `read`, never `$(cat <<…)`:
# bash 3.2 parses a heredoc inside `$( )` for parentheses and quotes, and the
# fixed sentences carry quotes.
literal() {
  IFS= read -r -d '' "$1" || true
  printf -v "$1" '%s' "${!1%$'\n'}"
}

literal POINTER_TABLE <<'EOF'
After any compaction, re-Read `## Lead read set`, then its `재진입` rows, then the rows of the phase you are in.
EOF

literal POINTER_BLOCK <<'EOF'
After any compaction, Read in one response every piece of the phase you are in as the last `[cc-lead-read]` block lists them, together with this file's section for the step you are in, read by the line range that block gives for that step's heading, and the `재진입` pieces as well while a member you spawned has not returned its witness; when there is no `[cc-lead-read]` block or it is the `생략` line, re-Read `## Lead read set`, then its `재진입` rows, then the rows of the phase you are in.
EOF

literal POINTER_REVIEW <<'EOF'
After any compaction, no piece you Read before it counts as Read, whatever your summary says. Before you act in a phase — the one you are in, one you go back to, or the next one — Read in one response that phase's pieces as the last `[cc-lead-read]` block lists them, once per compaction: before round 1 is dispatched, `파견전`; while the witnesses of a dispatched round are still coming in, `재진입`; when you judge witness bodies, dispatch a later round or judge convergence, `라운드2+`, and then the parts Step 4's **After a compaction, Read the round rules again** bullet lists; before you dispatch or resume a reviewer once round 1 is out, `트리거:재파견`; from synthesis until `report-check` ends, `합성`, and `재진입` as well while a member you spawned has not returned its witness; at clean-up, `트리거:정리`; at any point, the pieces of a trigger that has fired and is still in use. Read with them this file's section for the step you are in, by the line range that block gives — the range of Step 4's `#### ` heading only when there is a P0 candidate — and no other part of this skill's own files; the `구성원공용` piece is for members and you do not Read it. When there is no `[cc-lead-read]` block or it is the `생략` line, find the same rows in `## Lead read set` and Read them one by one.
EOF

# The compaction pointer sentence each lead carries in its CFI section. The
# discuss and review leads recover from the `[cc-lead-read]` block the stage
# values hook appends, and fall back to the table only without it; the audit
# and solo leads re-Read the table.
lead_pointer() {
  case "$1" in
    design-discuss-unattended) printf '%s' "$POINTER_BLOCK" ;;
    review-unattended)         printf '%s' "$POINTER_REVIEW" ;;
    *)                         printf '%s' "$POINTER_TABLE" ;;
  esac
}

literal TAIL <<'EOF'
 — the parts listed in `## Lead read set` —
EOF

# Override pairs: "<lead>|<span file>|<named file>|<sentence>".
literal OVERRIDES <<'EOF'
design-discuss-unattended|design/SKILL.md|_common/agent-team-protocol.md|`design/SKILL.md`'s instruction to Read `_common/agent-team-protocol.md` is served by the parts of `_common/agent-team-protocol.md` in `## Lead read set`; do not Read `_common/agent-team-protocol.md` whole.
design-discuss-unattended|design/SKILL.md|_common/verification.md|`design/SKILL.md`'s instruction to Read `_common/verification.md` is served by the parts of `_common/verification.md` in `## Lead read set`; do not Read `_common/verification.md` whole.
design-solo-unattended|design-discuss-unattended/SKILL.md|_common/base-linkage.md|`design-discuss-unattended/SKILL.md`'s instruction to Read `_common/base-linkage.md` is served by the parts of `_common/base-linkage.md` in `## Lead read set`; do not Read `_common/base-linkage.md` whole.
design-solo-unattended|design-discuss-unattended/SKILL.md|_common/sidecar.md|`design-discuss-unattended/SKILL.md`'s instruction to Read `_common/sidecar.md` is served by the parts of `_common/sidecar.md` in `## Lead read set`; do not Read `_common/sidecar.md` whole.
design-solo-unattended|design-discuss-unattended/SKILL.md|_common/ticket-delivery.md|`design-discuss-unattended/SKILL.md`'s instruction to Read `_common/ticket-delivery.md` is served by the parts of `_common/ticket-delivery.md` in `## Lead read set`; do not Read `_common/ticket-delivery.md` whole.
design-audit-unattended|design-audit/references/02-deterministic-checks.md|_common/verification.md|`02-deterministic-checks.md`'s instruction to Read `_common/verification.md` is served by the rows of `## Lead read set`; that file is not Read whole.
review-unattended|review/references/01-reviewer-context-package.md|_common/agent-team-protocol.md|`01-reviewer-context-package.md`'s instruction to Read `_common/agent-team-protocol.md` is served by the parts of `_common/agent-team-protocol.md` in `## Lead read set`; do not Read `_common/agent-team-protocol.md` whole.
EOF

AUDIT_LEAD='design-audit-unattended'
AUDIT_STEP='### Step 1: Resolve, validate, FREEZE'
literal AUDIT_WHOLE_READ <<'EOF'
2. **Read the whole document.**
EOF

# The three directive forms of Rule 5. The class is [^`], never [^.]: a
# sentence break between `Read` and the path is no reason to miss it.
DIRECTIVE_RE='Read[^`]{0,40}`\$\{CLAUDE_SKILL_DIR\}/\.\./[^`]+`|`\$\{CLAUDE_SKILL_DIR\}/\.\./[^`]+`[^`]{0,30}\(Read|Read `[^`]+` of `\$\{CLAUDE_SKILL_DIR\}/\.\./[^`]+`'
# Rule 6 adds the bare form; the path itself is narrowed to `_common/` and
# `references/`, which is where a borrowed span sends its reader.
T_PATH='(\$\{CLAUDE_SKILL_DIR\}/\.\./)?(_common|references)/[A-Za-z0-9_-]+\.md'
TRANSITIVE_RE="Read[^\`]{0,40}\`${T_PATH}|\`${T_PATH}\`[^\`]{0,30}\\(Read|Read \`[^\`]+\` of \`${T_PATH}"

# --- awk programs ------------------------------------------------------------

# The fence tracker, the span resolver, the table reader, the phase list, the
# piece size and the piece header spellings (`FENCE_AWK`, `RESOLVE_AWK`,
# `TABLE_AWK`, `STAGES`, `LEAD_READ_PIECE_BYTES`, `PIECE_HEAD_*`,
# `CONT_HEAD_*`) live in the bundle helper, which the leads call to receive
# the same spans in pieces per phase. One parser means the bytes measured here
# are the bytes a bundle carries.
LEAD_READ_SET_SOURCE_ONLY=1 . "$repo_root/plugins/cc-cmds/orchestrator/lead-read-set.sh"

# Print the file with every fenced line blanked, keeping line numbers.
BLANK_AWK="$FENCE_AWK"'
{ if (track($0)) print ""; else print }
'

# The lines of one section (heading through the next heading of the same or a
# higher level), fence-aware for the heading scan.
SECTION_AWK="$FENCE_AWK"'
{ n++; L[n] = $0; F[n] = track($0) }
END {
  for (i = 1; i <= n; i++) if (!F[i] && L[i] == head) { at = i; break }
  if (!at) exit
  lv = hlevel(head); en = n
  for (j = at + 1; j <= n; j++) { if (F[j]) continue; h = hlevel(L[j]); if (h > 0 && h <= lv) { en = j - 1; break } }
  for (i = at; i <= en; i++) print L[i]
}
'

# --- helpers -----------------------------------------------------------------

tmp=$(mktemp -d "${TMPDIR:-/tmp}/lint-lead-read-set.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

blanked() {
  # Fence-blanked copy of a file under the skills root, cached by path.
  local rel="$1" key
  key=$(printf '%s' "$rel" | tr '/' '_')
  if [[ ! -f "$tmp/blank.$key" ]]; then
    awk "$BLANK_AWK" "$skills_root/$rel" > "$tmp/blank.$key"
  fi
  printf '%s\n' "$tmp/blank.$key"
}

is_forbidden() {
  local f
  for f in "${FORBIDDEN_WHOLE[@]}"; do
    [[ "$1" == "$f" ]] && return 0
  done
  return 1
}

fail=0
checked=0
skipped=0
rows_total=0
banner_sums=""
audit_read_sum=0

for lead in "${LEADS[@]}"; do
  lf="$skills_root/$lead/SKILL.md"
  if [[ ! -f "$lf" ]]; then
    echo "SKIP: $lead — SKILL.md 없음"
    skipped=$((skipped + 1))
    continue
  fi
  checked=$((checked + 1))
  lead_fail=0
  ceiling="${LEAD_READ_SET_CEILING:-$(lead_ceiling "$lead")}"
  bnd=$(lead_boundary "$lead")
  dispset=$(lead_dispatch_set "$lead")

  LRS_PTR="$(lead_pointer "$lead")" LRS_BND="$bnd" awk -v stages="$STAGES" -v dispset="$dispset" \
    "$TABLE_AWK" "$lf" > "$tmp/struct"

  field() { awk -F '\t' -v k="$1" -v c="$2" '$1 == k { print $c; exit }' "$tmp/struct"; }

  # Rule 1 — presence and place.
  nsec=$(field NSEC 2)
  if [[ "$nsec" != "1" ]]; then
    echo "FAIL: $lead — 울타리 밖 '## Lead read set' 이 ${nsec}개다(정확히 1개여야 한다)" >&2
    fail=1
    continue
  fi
  prev=$(field PREV 2)
  next_h=$(field NEXT 2)
  nb=$(lead_neighbours "$lead")
  want_prev="${nb%%$'\t'*}"
  want_next="${nb#*$'\t'}"
  if [[ "$prev" != "$want_prev" || "$next_h" != "$want_next" ]]; then
    echo "FAIL: $lead — '## Lead read set' 은 '$want_prev' 와 '$want_next' 사이에 있어야 한다(앞: '$prev', 뒤: '$next_h')" >&2
    lead_fail=1
  fi
  ceil_count=$(field CEIL 2)
  ceil_value=$(field CEIL 3)
  if [[ "$ceil_count" != "1" ]]; then
    echo "FAIL: $lead — '**파견전 상한**: <N> 바이트' 줄이 ${ceil_count}개다(정확히 1개여야 한다)" >&2
    lead_fail=1
  elif [[ "$ceil_value" != "$ceiling" ]]; then
    echo "FAIL: $lead — 선언된 파견전 상한 $ceil_value 이 린트 상수 $ceiling 과 다르다" >&2
    lead_fail=1
  fi
  cfi_start=$(field CFI 2)
  if [[ "$cfi_start" == "0" ]]; then
    echo "FAIL: $lead — '## Control-Flow Invariants' 절이 없다" >&2
    lead_fail=1
  else
    ptr_count=$(field PTR 2)
    if [[ "$ptr_count" != "1" ]]; then
      echo "FAIL: $lead — CFI 절 안의 압축 포인터 문장이 ${ptr_count}번이다(정확히 1번이어야 한다)" >&2
      lead_fail=1
    fi
  fi
  wf_start=$(field WF 2)
  wf_end=$(field WF 3)
  bnd_line=$(field BND 2)
  if [[ "$bnd_line" == "0" ]]; then
    echo "FAIL: $lead — 경계 표제가 없다: $bnd" >&2
    lead_fail=1
  fi

  # Rule 2 — row grammar.
  bad=$(awk -F '\t' '$1 == "BAD" { print "       :" $2 " " $3 }' "$tmp/struct")
  if [[ -n "$bad" ]]; then
    echo "FAIL: $lead — 표의 행 문법 위반" >&2
    printf '%s\n' "$bad" >&2
    lead_fail=1
  fi
  awk -F '\t' '$1 == "ROW"' "$tmp/struct" > "$tmp/rows"
  nrows=0
  [[ -s "$tmp/rows" ]] && nrows=$(awk 'END { print NR }' "$tmp/rows")
  if [[ "$nrows" == "0" ]]; then
    echo "FAIL: $lead — '## Lead read set' 의 표에 행이 없다" >&2
    fail=1
    continue
  fi
  pre_rows=$(awk -F '\t' '$3 == "파견전" && $5 !~ /^입력:/ { c++ } END { print c + 0 }' "$tmp/rows")
  if [[ "$pre_rows" == "0" ]]; then
    echo "FAIL: $lead — 파견전 리드 행이 없다" >&2
    lead_fail=1
  fi

  # Rules 3, 4, 8 — resolve every row; record spans.
  : > "$tmp/resolved"
  inputs=""
  while IFS=$'\t' read -r _ ln stage disp file part kind endp; do
    rows_total=$((rows_total + 1))
    case "$file" in
      "$lead"/*)
        if [[ "$stage" != 구성원공용 ]]; then
          echo "FAIL: $lead — :$ln 행이 선언하는 갈래 자신의 파일을 이름한다: $file" >&2
          lead_fail=1; continue
        fi ;;
      입력:*)
        # Rule 8: the grammar already refused an `입력:` row that is not `전체`.
        inputs="$inputs $file($stage/$disp/$kind)"
        continue ;;
    esac
    if [[ "$file" == /* || "$file" == *..* || ! -f "$skills_root/$file" ]]; then
      echo "FAIL: $lead — :$ln 행의 파일이 스킬 루트 아래에 없다: $file" >&2
      lead_fail=1; continue
    fi
    if [[ "$kind" == "전체" ]] && is_forbidden "$file" && ! lead_whole_exempt "$lead" "$file"; then
      echo "FAIL: $lead — :$ln 금지 파일을 전체로 읽는 행: $file" >&2
      lead_fail=1; continue
    fi
    res=$(LRS_PART="$part" LRS_KIND="$kind" LRS_ENDP="$endp" awk "$RESOLVE_AWK" "$skills_root/$file")
    case "$res" in
      OK\ *)
        set -- $res
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$ln" "$stage" "$disp" "$file" "$part" "$kind" "$2" "$3 $4" "$endp" >> "$tmp/resolved" ;;
      *)
        echo "FAIL: $lead — :$ln $file 「${part}」: ${res#ERR }" >&2
        lead_fail=1 ;;
    esac
  done < "$tmp/rows"

  has_row() {
    # A lead row (not a member row) for file $1; with $2, only that stage.
    awk -F '\t' -v f="$1" -v s="${2:-}" '$4 == f && $2 !~ /^팀원:/ && $2 != "구성원공용" && (s == "" || $2 == s) { c++ } END { exit !(c > 0) }' "$tmp/resolved"
  }
  has_whole() {
    awk -F '\t' -v f="$1" '$4 == f && $6 == "전체" && $2 !~ /^팀원:/ && $2 != "구성원공용" { c++ } END { exit !(c > 0) }' "$tmp/resolved"
  }

  # Rules 5 and 8 — directives in the lead itself.
  lb=$(blanked "$lead/SKILL.md")
  grep -n -o -E "$DIRECTIVE_RE" "$lb" > "$tmp/directives" || true
  while IFS= read -r hit; do
    [[ -n "$hit" ]] || continue
    ln="${hit%%:*}"
    path=$(printf '%s\n' "$hit" | sed -E 's/.*\$\{CLAUDE_SKILL_DIR\}\/\.\.\/([^`]*).*/\1/')
    case "$path" in
      ../*) continue ;;
      *.md) ;;
      *) continue ;;
    esac
    if [[ "$wf_start" != "0" && "$ln" -gt "$wf_start" && "$ln" -le "$wf_end" && "$bnd_line" != "0" && "$ln" -lt "$bnd_line" ]]; then
      if ! has_row "$path" "파견전"; then
        echo "FAIL: $lead — :$ln 경계 표제 위 Read 지시가 파견전 행이 없는 파일을 이름한다: $path" >&2
        lead_fail=1
      fi
    elif ! has_row "$path"; then
      echo "FAIL: $lead — :$ln Read 지시가 행이 없는 파일을 이름한다: $path" >&2
      lead_fail=1
    fi
    if [[ "$cfi_start" != "0" && "$ln" -gt "$cfi_start" ]] && is_forbidden "$path" && ! lead_whole_exempt "$lead" "$path"; then
      text=$(sed -n "${ln}p" "$lb")
      if [[ "$text" != *'`#'* && "$text" != *'§'* && "$text" != *"$TAIL"* ]]; then
        echo "FAIL: $lead — :$ln 금지 파일 Read 지시에 부분·§·고정 꼬리가 없다: $path" >&2
        lead_fail=1
      fi
    fi
  done < "$tmp/directives"

  # Rule 6 — directives inside declared spans.
  : > "$tmp/seen"
  while IFS=$'\t' read -r ln stage disp file part kind bytes span _endp; do
    case "$stage" in 팀원:*|구성원공용) continue ;; esac
    st="${span% *}"; en="${span#* }"
    sb=$(blanked "$file")
    sed -n "${st},${en}p" "$sb" | grep -o -E "$TRANSITIVE_RE" > "$tmp/thits" || true
    while IFS= read -r th; do
      [[ -n "$th" ]] || continue
      name=$(printf '%s\n' "$th" | sed -E 's/.*(_common|references)\/([A-Za-z0-9_-]+\.md).*/\1\/\2/')
      case "$name" in
        references/*) target="${file%%/*}/$name" ;;
        *) target="$name" ;;
      esac
      [[ "$target" == "$file" ]] && continue
      pair="$file|$target"
      if grep -q -x -F -- "$pair" "$tmp/seen"; then continue; fi
      printf '%s\n' "$pair" >> "$tmp/seen"
      if ! has_row "$target"; then
        echo "FAIL: $lead — $file 의 선언 구간 안 Read 지시가 행이 없는 파일을 이름한다: $target" >&2
        lead_fail=1
        continue
      fi
      has_whole "$target" && continue
      sentence=$(printf '%s\n' "$OVERRIDES" | awk -F '|' -v l="$lead" -v s="$file" -v t="$target" '$1 == l && $2 == s && $3 == t { sub(/^[^|]*\|[^|]*\|[^|]*\|/, ""); print; exit }')
      if [[ -z "$sentence" ]]; then
        echo "FAIL: $lead — $file 가 $target 을 Read 하라는데 전체 행도 덮어쓰기 쌍도 없다" >&2
        lead_fail=1
      else
        sc=$(grep -c -F -- "$sentence" "$lf" || true)
        if [[ "${sc:-0}" == "0" ]]; then
          echo "FAIL: $lead — ($file → $target) 덮어쓰기 문장이 본문에 없다: $sentence" >&2
          lead_fail=1
        fi
      fi
    done < "$tmp/thits"
  done < "$tmp/resolved"

  # Rule 9 — the audit lead Reads the audited document whole in Step 1.
  if [[ "$lead" == "$AUDIT_LEAD" ]]; then
    awk -v head="$AUDIT_STEP" "$SECTION_AWK" "$lf" > "$tmp/step1"
    if [[ ! -s "$tmp/step1" ]]; then
      echo "FAIL: $lead — '$AUDIT_STEP' 절이 없다" >&2
      lead_fail=1
    else
      cnt=$(LRS_LIT="$AUDIT_WHOLE_READ" awk '{ s = $0; sub(/^[ \t]+/, "", s); if (index(s, ENVIRON["LRS_LIT"]) == 1) c++ } END { print c + 0 }' "$tmp/step1")
      if [[ "$cnt" != "1" ]]; then
        echo "FAIL: $lead — Step 1 에서 '$AUDIT_WHOLE_READ' 로 시작하는 줄이 ${cnt}개다(정확히 1개여야 한다)" >&2
        lead_fail=1
      fi
    fi
  fi

  # Rule 12 — the `호출출력` phase: solo lead only, its rows at most
  # CALL_OUTPUT_MAX bytes together.
  call_rows=$(awk -F '\t' '$2 == "호출출력" { c++ } END { print c + 0 }' "$tmp/resolved")
  if [[ "$call_rows" != "0" ]]; then
    if [[ "$lead" != "design-solo-unattended" ]]; then
      awk -F '\t' '$2 == "호출출력" { print $1 }' "$tmp/resolved" | while IFS= read -r ln; do
        echo "FAIL: $lead — :$ln 호출출력 행은 단독 갈래 표에만 둔다" >&2
      done
      lead_fail=1
    else
      call_bytes=$(awk -F '\t' '$2 == "호출출력" { k = $4 "\t" $5 "\t" $6; if (!(k in seen)) { seen[k] = 1; t += $7 } } END { print t + 0 }' "$tmp/resolved")
      if (( call_bytes > CALL_OUTPUT_MAX )); then
        echo "FAIL: $lead — 호출출력 행 합 $call_bytes 바이트가 상한 $CALL_OUTPUT_MAX 을 넘는다" >&2
        lead_fail=1
      fi
    fi
  fi

  # Rule 13 — the solo lead's `_common/verification.md` rows: one `전체` row,
  # or part rows that cover lines 1..n exactly once.
  if [[ "$lead" == "design-solo-unattended" ]]; then
    vrows=$(awk -F '\t' '$4 == "_common/verification.md" && $2 !~ /^팀원:/' "$tmp/resolved")
    if [[ -n "$vrows" ]]; then
      vtotal=$(awk 'END { print NR }' "$skills_root/_common/verification.md")
      # At most five findings; awk counts them itself, since a reader that
      # stops early on the right of a pipe fails the pipeline under pipefail.
      vmsg=$(printf '%s\n' "$vrows" | awk -F '\t' -v n="$vtotal" '
        function say(m) { if (k < 5) print m; k++ }
        { r++; if ($6 == "전체") w++; split($8, S, " "); st[r] = S[1]; en[r] = S[2]; at[r] = $1 }
        END {
          if (w > 0) { if (r != 1) say("전체 행이 다른 행과 함께 있다"); exit }
          for (i = 1; i <= r; i++) for (l = st[i]; l <= en[i]; l++) { c[l]++; if (c[l] == 2) say("줄 " l " 을 두 행이 덮는다(:" at[i] ")") }
          for (l = 1; l <= n; l++) if (!(l in c)) { say("줄 " l " 을 덮는 행이 없다"); break }
        }')
      if [[ -n "$vmsg" ]]; then
        while IFS= read -r m; do
          echo "FAIL: $lead — _common/verification.md 행이 1..$vtotal 줄을 정확히 한 번씩 덮지 않는다: $m" >&2
        done <<< "$vmsg"
        lead_fail=1
      fi
    fi
  fi

  # Rule 14 — every line of a bundled span fits in a piece that also carries
  # the longest piece header and the row's continuation header, so the
  # helper's split cannot fail.
  span_total=$(awk -F '\t' '{ t += $7 } END { print t + 0 }' "$tmp/resolved")
  pdig=${#span_total}
  maxd=0
  for d in $(lead_dispatchers "$lead"); do
    [[ "$d" == 공통 ]] && d=드라이버
    (( ${#d} > maxd )) && maxd=${#d}
  done
  maxs=$(awk -F '\t' '$2 !~ /^팀원:/ && $2 != "호출출력" { if (length($2) > m) m = length($2) } END { print m + 0 }' "$tmp/resolved")
  member_stage=구성원공용
  member_rows=0
  member_spans=0
  member_bytes=$(( ${#PIECE_HEAD_PRE} + ${#lead} + ${#PIECE_HEAD_DISP} + maxd + ${#PIECE_HEAD_STAGE} + ${#member_stage} + ${#PIECE_HEAD_PART} + 3 + ${#PIECE_HEAD_END} + 1 ))
  hlen=$(( ${#PIECE_HEAD_PRE} + ${#lead} + ${#PIECE_HEAD_DISP} + maxd + ${#PIECE_HEAD_STAGE} + maxs + ${#PIECE_HEAD_PART} + 2 * pdig + 1 + ${#PIECE_HEAD_END} ))
  while IFS=$'\t' read -r ln stage disp file part kind bytes span endp; do
    case "$stage" in 팀원:*|호출출력) continue ;; esac
    st="${span% *}"; en="${span#* }"
    rng="$kind"; [[ "$kind" == 끝 ]] && rng="끝:\`x\`"
    # The header fields as the helper writes them; the end marker and the
    # sha256 are counted at their full length below.
    fields="$file | $part | $rng | 줄 $st-$en | $bytes 바이트 | sha256="
    clen=$(( ${#CONT_HEAD_PRE} + ${#fields} + 64 + ${#CONT_HEAD_PART} + pdig + ${#PIECE_HEAD_END} ))
    [[ "$kind" == 끝 ]] && clen=$(( clen + $(LRS_E="$endp" awk 'BEGIN { print length(ENVIRON["LRS_E"]) }') - 1 ))
    if [[ "$stage" == "$member_stage" ]]; then
      member_rows=$((member_rows + 1))
      member_spans=$((member_spans + bytes))
      member_bytes=$(( member_bytes + ${#ROW_HEAD_PRE} + ${#fields} + 64 + ${#PIECE_HEAD_END} + 1 + bytes ))
    fi
    room=$(( LEAD_READ_PIECE_BYTES - hlen - clen - 2 ))
    longest=$(awk -v s="$st" -v e="$en" 'NR >= s && NR <= e { l = length($0) + 1; if (l > m) { m = l; at = NR } } NR > e { exit } END { print m + 0, at + 0 }' "$skills_root/$file")
    if (( ${longest% *} > room )); then
      echo "FAIL: $lead — :$ln $file 의 $((${longest#* }))번 줄(${longest% *} 바이트)이 조각 여유 $room 바이트를 넘는다" >&2
      lead_fail=1
    fi
  done < "$tmp/resolved"

  # Rule 15 — the member phase is one piece.
  if (( member_rows > 0 && member_bytes > LEAD_READ_PIECE_BYTES )); then
    echo "FAIL: $lead — 구성원공용 조각 $member_bytes 바이트가 조각 하나의 상한 $LEAD_READ_PIECE_BYTES 을 넘는다" >&2
    lead_fail=1
  fi

  # Rule 16 — the member spans of the review lead.
  if [[ "$lead" == "review-unattended" ]] && (( member_spans > MEMBER_SPAN_MAX )); then
    echo "FAIL: $lead — 구성원공용 구간 합 $member_spans 바이트가 상한 $MEMBER_SPAN_MAX 을 넘는다" >&2
    lead_fail=1
  fi

  # Rule 7 — ceiling per dispatcher.
  skill_bytes=$(wc -c < "$lf" | tr -d ' ')
  sums=""
  for d in $(lead_dispatchers "$lead"); do
    spans=$(awk -F '\t' -v d="$d" '($2 == "파견전" || $2 == "호출출력") && ($3 == "공통" || $3 == d) { k = $2 "\t" $4 "\t" $5 "\t" $6; if (!(k in seen)) { seen[k] = 1; t += $7 } } END { print t + 0 }' "$tmp/resolved")
    total=$((skill_bytes + spans))
    sums="$sums $d=$total"
    if [[ "$lead" == "design-audit-unattended" ]] && (( total > audit_read_sum )); then
      audit_read_sum=$total
    fi
    if (( total > ceiling )); then
      echo "FAIL: $lead — 파견전 합($d) $total 바이트(SKILL.md $skill_bytes + 구간 $spans)가 상한 $ceiling 을 넘는다" >&2
      lead_fail=1
    fi
  done
  [[ -n "$inputs" ]] && echo "입력: $lead —$inputs (크기는 런마다 달라 상한 밖)"

  if [[ "$lead_fail" -ne 0 ]]; then
    fail=1
  else
    ndir=0; ntrans=0
    [[ -s "$tmp/directives" ]] && ndir=$(awk 'END { print NR }' "$tmp/directives")
    [[ -s "$tmp/seen" ]] && ntrans=$(awk 'END { print NR }' "$tmp/seen")
    echo "OK:   $lead — ${nrows} row(s) resolved, ${ndir} directive(s), ${ntrans} transitive pair(s), 파견전 합${sums} / 상한 $ceiling"
  fi
  banner_sums="$banner_sums $lead(${sums# }/$ceiling)"
done

# Rule 11 — the design document size table. For each kind the table holds:
# what the kind's lead reads before the document is at most the kind's
# ceiling, and the threshold and warning threshold equal the literals above.
# The audit's sum is Rule 7's; a re-convergence's or an implementation's is
# its SKILL.md plus what the Read directives inside `## Workflow` above
# `### Step 2` name — a part resolved to the one line starting with it, else
# the whole file, so an error lands on the ceiling's side.
SPAN_AWK='
{ L[NR] = $0; F[NR] = track($0) }
END {
  p = ENVIRON["LRS_P"]; n = NR; tot = 0
  for (i = 1; i <= n; i++) tot += length(L[i]) + 1
  if (p == "*") { print tot; exit }
  m = 0
  for (i = 1; i <= n; i++) {
    if (F[i]) continue
    if (L[i] == p || (index(L[i], p) == 1 && substr(L[i], length(p) + 1, 1) !~ /[A-Za-z0-9]/)) { m++; s = i }
  }
  if (m != 1) { print tot; exit }
  lv = hlevel(p); t = 0
  for (i = s; i <= n; i++) {
    if (i > s && !F[i] && hlevel(L[i]) > 0 && hlevel(L[i]) <= lv) break
    t += length(L[i]) + 1
  }
  print t
}'

pre_step2_sum() {
  local lf="$skills_root/$1/SKILL.md" total line rel parts p span
  total=$(wc -c < "$lf" | tr -d ' ')
  : > "$tmp/r11.seen"
  awk '$0 == "## Workflow" { w = 1; next } w && index($0, "### Step 2") == 1 { exit } w' "$(blanked "$1/SKILL.md")" \
    | { grep -E "$DIRECTIVE_RE" || true; } > "$tmp/r11.lines"
  while IFS= read -r line; do
    rel=$(printf '%s' "$line" | { grep -oE '`\$\{CLAUDE_SKILL_DIR\}/\.\./[^`]+\.md`' || true; } | sed -n '1p')
    rel=${rel#\`\$\{CLAUDE_SKILL_DIR\}/../}
    rel=${rel%\`}
    [[ -n "$rel" && -f "$skills_root/$rel" ]] || continue
    parts=$(printf '%s' "${line#*"$rel"}" | { grep -oE '`#+ [^`]+`' || true; } | tr -d '`')
    [[ -n "$parts" ]] || parts='*'
    while IFS= read -r p; do
      grep -qxF -- "$rel|$p" "$tmp/r11.seen" && continue
      printf '%s|%s\n' "$rel" "$p" >> "$tmp/r11.seen"
      span=$(LRS_P="$p" awk "$FENCE_AWK$SPAN_AWK" "$skills_root/$rel")
      total=$((total + span))
    done <<< "$parts"
  done < "$tmp/r11.lines"
  echo "$total"
}

for entry in $SIZE_KINDS; do
  IFS=: read -r sk_kind sk_skill sk_t sk_w <<< "$entry"
  sk_ceil=$(size_field "$sk_kind" 2)
  have_t=$(size_field "$sk_kind" 3)
  have_w=$(size_field "$sk_kind" 4)
  if [[ "$have_t" != "$sk_t" ]]; then
    echo "FAIL: 규칙 11 — $sk_kind 의 문턱 $have_t 이 기대값 $sk_t 과 다르다(예산·폭·상한을 바꿨으면 기대값도 함께 고친다)" >&2
    fail=1
  fi
  if [[ "$have_w" != "$sk_w" ]]; then
    echo "FAIL: 규칙 11 — $sk_kind 의 경고 문턱 $have_w 이 기대값 $sk_w 과 다르다" >&2
    fail=1
  fi
  if [[ ! -f "$skills_root/$sk_skill/SKILL.md" ]]; then
    echo "SKIP: 규칙 11 — $sk_kind ($sk_skill) SKILL.md 없음"
    continue
  fi
  if [[ "$sk_kind" == "audit" ]]; then
    sk_sum=$audit_read_sum
  else
    sk_sum=$(pre_step2_sum "$sk_skill")
  fi
  if (( sk_sum > sk_ceil )); then
    echo "FAIL: 규칙 11 — $sk_kind ($sk_skill) 의 문서 전 읽기 합 $sk_sum 바이트가 상한 $sk_ceil 을 넘는다" >&2
    fail=1
  else
    echo "OK:   규칙 11 — $sk_kind ($sk_skill) 문서 전 읽기 합 $sk_sum / 상한 $sk_ceil, 문턱 $have_t, 경고 문턱 $have_w"
  fi
done

if [[ "$fail" -ne 0 ]]; then
  echo "lint-lead-read-set: violations found" >&2
  exit 1
fi

echo "lint-lead-read-set: OK — ${checked} lead(s) checked, ${skipped} absent, ${rows_total} row(s);${banner_sums}"
exit 0
