#!/usr/bin/env bash
# lint-bash-portability: self-skip
# Test scripts/lint-lead-read-set.sh against tests/fixtures/lint-lead-read-set/.
#
# OK-1-both-leads is a complete minimal tree: `plugins/cc-cmds/skills/`, which
# is handed to the lint as SKILLS_ROOT, and a `ceiling` file whose number is
# handed to it as LEAD_READ_SET_CEILING, so that a tree of a few kilobytes can
# exercise the ceiling rule. Every other case holds only the files it changes:
# the case's tree is OK-1 copied into a scratch directory with the case's files
# laid over it, and an `absent` file, when present, names skill directories to
# remove from that tree. A FAIL case therefore differs from a passing tree in
# exactly the files it carries, and cannot fail for another reason.
#
# The directory name encodes the expected exit code:
#   OK-*   → expected exit 0
#   FAIL-* → expected exit 1
#
# A case may carry a `piece` file whose number is handed to the lint as
# LEAD_READ_PIECE_BYTES. FAIL-30 (call output over its ceiling) is built in
# this script, like FAIL-26, because it needs a source file of 16 KB, and so
# is FAIL-34 (the solo lead's body over its ceiling), because it needs a body
# as long as the fixture's ceiling. FAIL-35 to FAIL-39 and FAIL-42 are built
# here as well, each a passing tree with one sentence swapped or one row added,
# and so are OK-40 and FAIL-41, the member spans at their ceiling and one byte
# over it.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
fixtures="$repo_root/tests/fixtures/lint-lead-read-set"

if [[ ! -d "$fixtures" ]]; then
  echo "FAIL: fixtures root missing: $fixtures" >&2
  exit 2
fi

base="$fixtures/OK-1-both-leads"
if [[ ! -d "$base/plugins/cc-cmds/skills" ]]; then
  echo "FAIL: base fixture missing: $base" >&2
  exit 2
fi

scratch=$(mktemp -d "${TMPDIR:-/tmp}/test-lint-lead-read-set.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

passed=0
failures=0

for case_dir in "$fixtures"/*/; do
  case_dir="${case_dir%/}"
  fixture_name=$(basename "$case_dir")
  fixture="$scratch/$fixture_name"
  mkdir -p "$fixture"
  cp -R "$base/." "$fixture/"
  if [[ "$case_dir" != "$base" ]]; then
    cp -R "$case_dir/." "$fixture/"
  fi
  if [[ -f "$fixture/absent" ]]; then
    while IFS= read -r gone; do
      [[ -n "$gone" ]] && rm -rf "${fixture:?}/plugins/cc-cmds/skills/$gone"
    done < "$fixture/absent"
  fi
  case "$fixture_name" in
    OK-*)   want=0 ;;
    FAIL-*) want=1 ;;
    *)
      echo "test-lint-lead-read-set: fixture '$fixture_name' has unrecognized prefix" >&2
      failures=$((failures + 1))
      continue
      ;;
  esac

  if [[ ! -f "$fixture/ceiling" ]]; then
    echo "FAIL: $fixture_name (no ceiling file)" >&2
    failures=$((failures + 1))
    continue
  fi
  ceiling=$(tr -d ' \n' < "$fixture/ceiling")
  # A `piece` file sets LEAD_READ_PIECE_BYTES, so a case can make the piece
  # room smaller than the fixture's lines.
  piece=40000
  [[ -f "$fixture/piece" ]] && piece=$(tr -d ' \n' < "$fixture/piece")

  set +e
  out=$(LEAD_READ_SET_CEILING="$ceiling" LEAD_READ_PIECE_BYTES="$piece" SKILLS_ROOT="$fixture/plugins/cc-cmds/skills" \
    bash "$script_dir/lint-lead-read-set.sh" 2>&1)
  ec=$?
  set -e

  # The exit code alone cannot tell a verdict from a crash: a lint aborted by
  # `set -e` mid-report also exits non-zero. Every run that reaches its verdict
  # prints a terminal banner, so its presence is asserted as well. The match
  # is a bash regex rather than a pipe into `grep -q`, whose early exit would
  # SIGPIPE the writer and, under `pipefail`, invert the result on a match.
  case "$want" in
    0) banner='lint-lead-read-set: OK — ' ;;
    1) banner='lint-lead-read-set: violations found' ;;
  esac
  banner_re=$'\n'"$banner"
  has_banner=0
  if [[ $'\n'"$out" =~ $banner_re ]]; then
    has_banner=1
  fi

  if [[ "$ec" == "$want" && "$has_banner" == 1 ]]; then
    passed=$((passed + 1))
    echo "PASS: $fixture_name (exit=$ec, expected=$want)"
    # TEST_LINT_VERBOSE=1 prints each verdict, to read that a FAIL case names
    # only the rule it is for.
    if [[ "${TEST_LINT_VERBOSE:-0}" == 1 ]]; then
      printf '%s\n' "$out" | sed 's/^/    /'
    fi
  elif [[ "$ec" != "$want" ]]; then
    failures=$((failures + 1))
    echo "FAIL: $fixture_name (exit=$ec, expected=$want)" >&2
    printf '%s\n' "$out" >&2
  else
    failures=$((failures + 1))
    echo "FAIL: $fixture_name (exit=$ec as expected, but the terminal banner /^${banner}/ is missing — the lint stopped before its verdict)" >&2
    printf '%s\n' "$out" >&2
  fi
done

# Rule 11 reads its ceiling from run.sh's size table, which LEAD_READ_SET_CEILING
# does not lower, so its violation needs a pre-document read past 200000 bytes.
# That case is built here, on the base tree, rather than kept as a fixture of
# that size: a re-convergence lead whose Workflow Reads a generated 205000-byte
# file before `### Step 2`.
r11="$scratch/FAIL-26-rule11-reconverge-over-ceiling"
mkdir -p "$r11"
cp -R "$base/." "$r11/"
mkdir -p "$r11/plugins/cc-cmds/skills/design-reconverge" "$r11/plugins/cc-cmds/skills/_common"
awk 'BEGIN { l = sprintf("%099d", 0); for (i = 0; i < 2050; i++) print l }' \
  > "$r11/plugins/cc-cmds/skills/_common/pad.md"
cat > "$r11/plugins/cc-cmds/skills/design-reconverge/SKILL.md" <<'EOF'
# design-reconverge (generated case)

## Workflow

### Step 1: Load

**Read `${CLAUDE_SKILL_DIR}/../_common/pad.md`** before the document.

### Step 2: Re-converge

Nothing below this heading counts toward the sum.
EOF
set +e
out=$(LEAD_READ_SET_CEILING="$(tr -d ' \n' < "$r11/ceiling")" SKILLS_ROOT="$r11/plugins/cc-cmds/skills" \
  bash "$script_dir/lint-lead-read-set.sh" 2>&1)
ec=$?
set -e
r11_re=$'\n''FAIL: 규칙 11 — reconverge \(design-reconverge\) 의 문서 전 읽기 합 [0-9]+ 바이트가 상한 [0-9]+ 을 넘는다'
if [[ "$ec" == 1 && $'\n'"$out" =~ $r11_re ]]; then
  passed=$((passed + 1))
  echo "PASS: FAIL-26-rule11-reconverge-over-ceiling (exit=$ec, expected=1)"
else
  failures=$((failures + 1))
  echo "FAIL: FAIL-26-rule11-reconverge-over-ceiling (exit=$ec, expected=1 with the rule 11 ceiling line)" >&2
  printf '%s\n' "$out" >&2
fi

# Rule 12 caps the solo lead's `호출출력` rows at 16000 bytes together. That
# case is built here on the OK-11 tree: a `호출출력` row reading a generated
# 17000-byte file whole.
r12="$scratch/FAIL-30-call-output-over-cap"
mkdir -p "$r12"
cp -R "$base/." "$r12/"
cp -R "$fixtures/OK-11-solo-call-output/." "$r12/"
awk 'BEGIN { l = sprintf("%099d", 0); for (i = 0; i < 170; i++) print l }' \
  > "$r12/plugins/cc-cmds/skills/_common/pad.md"
r12_skill="$r12/plugins/cc-cmds/skills/design-solo-unattended/SKILL.md"
awk '{ print } /^\| 호출출력 \|/ && !done { print "| 호출출력 | 드라이버 | `_common/pad.md` | — | 전체 |"; done = 1 }' \
  "$r12_skill" > "$r12_skill.new"
mv "$r12_skill.new" "$r12_skill"
set +e
out=$(LEAD_READ_SET_CEILING="$(tr -d ' \n' < "$r12/ceiling")" SKILLS_ROOT="$r12/plugins/cc-cmds/skills" \
  bash "$script_dir/lint-lead-read-set.sh" 2>&1)
ec=$?
set -e
r12_re=$'\n''FAIL: design-solo-unattended — 호출출력 행 합 [0-9]+ 바이트가 상한 16000 을 넘는다'
if [[ "$ec" == 1 && $'\n'"$out" =~ $r12_re ]]; then
  passed=$((passed + 1))
  echo "PASS: FAIL-30-call-output-over-cap (exit=$ec, expected=1)"
else
  failures=$((failures + 1))
  echo "FAIL: FAIL-30-call-output-over-cap (exit=$ec, expected=1 with the rule 12 cap line)" >&2
  printf '%s\n' "$out" >&2
fi

# The solo lead's own SKILL.md bytes count toward its pre-dispatch sum, so a
# body grown past the ceiling is refused. That case is built here on the OK-11
# tree: the solo SKILL.md with a paragraph as long as the fixture's ceiling
# appended.
r7s="$scratch/FAIL-34-solo-body-over-ceiling"
mkdir -p "$r7s"
cp -R "$base/." "$r7s/"
cp -R "$fixtures/OK-11-solo-call-output/." "$r7s/"
r7s_ceiling=$(tr -d ' \n' < "$r7s/ceiling")
r7s_skill="$r7s/plugins/cc-cmds/skills/design-solo-unattended/SKILL.md"
awk -v n="$r7s_ceiling" 'BEGIN { print ""; l = sprintf("%099d", 0); for (i = 0; i <= n / 100; i++) print l }' \
  >> "$r7s_skill"
set +e
out=$(LEAD_READ_SET_CEILING="$r7s_ceiling" SKILLS_ROOT="$r7s/plugins/cc-cmds/skills" \
  bash "$script_dir/lint-lead-read-set.sh" 2>&1)
ec=$?
set -e
r7s_re=$'\n''FAIL: design-solo-unattended — 파견전 합\(드라이버\) [0-9]+ 바이트\(SKILL.md [0-9]+ \+ 구간 [0-9]+\)가 상한 [0-9]+ 을 넘는다'
if [[ "$ec" == 1 && $'\n'"$out" =~ $r7s_re ]]; then
  passed=$((passed + 1))
  echo "PASS: FAIL-34-solo-body-over-ceiling (exit=$ec, expected=1)"
else
  failures=$((failures + 1))
  echo "FAIL: FAIL-34-solo-body-over-ceiling (exit=$ec, expected=1 with the solo pre-dispatch sum line)" >&2
  printf '%s\n' "$out" >&2
fi

# Each lead carries its own compaction pointer sentence: the discuss lead the
# one that recovers from the `[cc-lead-read]` block, the audit and solo leads
# the one that re-Reads the table, and the review lead its own. The refusals are
# built here by swapping the sentence in a passing tree: the discuss lead of the
# base tree given the table sentence, the solo lead of the OK-11 tree given the
# block one, and the review lead of the OK-12 tree given the table one. The
# review lead's sentence is taken from that tree.
IFS= read -r -d '' PTR_TABLE <<'EOF' || true
After any compaction, re-Read `## Lead read set`, then its `재진입` rows, then the rows of the phase you are in.
EOF
PTR_TABLE="${PTR_TABLE%$'\n'}"
IFS= read -r -d '' PTR_BLOCK <<'EOF' || true
After any compaction, Read in one response every piece of the phase you are in as the last `[cc-lead-read]` block lists them, together with this file's section for the step you are in, read by the line range that block gives for that step's heading, and the `재진입` pieces as well while a member you spawned has not returned its witness; when there is no `[cc-lead-read]` block or it is the `생략` line, re-Read `## Lead read set`, then its `재진입` rows, then the rows of the phase you are in.
EOF
PTR_BLOCK="${PTR_BLOCK%$'\n'}"
PTR_REVIEW=$(grep '^After any compaction, ' "$fixtures/OK-12-review-lead/plugins/cc-cmds/skills/review-unattended/SKILL.md")
# Replace the first occurrence of $2 with $3 in file $1; fail when it is absent.
swap_sentence() {
  SW_FROM="$2" SW_TO="$3" LC_ALL=C awk '
    !done && (p = index($0, ENVIRON["SW_FROM"])) > 0 {
      $0 = substr($0, 1, p - 1) ENVIRON["SW_TO"] substr($0, p + length(ENVIRON["SW_FROM"])); done = 1
    }
    { print }
    END { exit !done }' "$1" > "$1.new" && mv "$1.new" "$1"
}
for spec in \
  "FAIL-35-discuss-table-pointer|design-discuss-unattended|PTR_BLOCK|PTR_TABLE|" \
  "FAIL-36-solo-block-pointer|design-solo-unattended|PTR_TABLE|PTR_BLOCK|OK-11-solo-call-output" \
  "FAIL-42-review-table-pointer|review-unattended|PTR_REVIEW|PTR_TABLE|OK-12-review-lead"; do
  IFS='|' read -r pname plead pfrom pto pover <<< "$spec"
  pt="$scratch/$pname"
  mkdir -p "$pt"
  cp -R "$base/." "$pt/"
  [[ -n "$pover" ]] && cp -R "$fixtures/$pover/." "$pt/"
  if ! swap_sentence "$pt/plugins/cc-cmds/skills/$plead/SKILL.md" "${!pfrom}" "${!pto}"; then
    failures=$((failures + 1))
    echo "FAIL: $pname (the passing tree does not carry the sentence to swap)" >&2
    continue
  fi
  set +e
  out=$(LEAD_READ_SET_CEILING="$(tr -d ' \n' < "$pt/ceiling")" SKILLS_ROOT="$pt/plugins/cc-cmds/skills" \
    bash "$script_dir/lint-lead-read-set.sh" 2>&1)
  ec=$?
  set -e
  p_re=$'\n'"FAIL: $plead — CFI 절 안의 압축 포인터 문장이 0번이다"
  if [[ "$ec" == 1 && $'\n'"$out" =~ $p_re ]]; then
    passed=$((passed + 1))
    echo "PASS: $pname (exit=$ec, expected=1)"
  else
    failures=$((failures + 1))
    echo "FAIL: $pname (exit=$ec, expected=1 with the pointer count line for $plead)" >&2
    printf '%s\n' "$out" >&2
  fi
done

# The review lead's own refusals, each built here by adding one row to the
# passing OK-12 tree and matched on the line it must print: the report template
# Read whole, its own SKILL.md named by a row outside `구성원공용`, and a
# `구성원공용` phase over one piece. The generated file of the last case has
# short lines, so the only other rule that refuses it is the smaller ceiling on
# the member spans, and that case prints two lines.
for spec in \
  '37|review-template-whole|| 합성 | 드라이버 | `review/references/02-review-report-template.md` | — | 전체 ||:[0-9]+ 금지 파일을 전체로 읽는 행: review/references/02-review-report-template.md' \
  '38|review-own-file-row|| 합성 | 드라이버 | `review-unattended/SKILL.md` | `**CFI-U0 — ` | 항목 ||:[0-9]+ 행이 선언하는 갈래 자신의 파일을 이름한다: review-unattended/SKILL.md' \
  '39|review-member-over-piece|| 구성원공용 | 드라이버 | `review/references/pad.md` | — | 전체 ||구성원공용 조각 [0-9]+ 바이트가 조각 하나의 상한 40000 을 넘는다'; do
  num="${spec%%|*}"; rest="${spec#*|}"
  rname="FAIL-$num-${rest%%|*}"; rest="${rest#*|}"
  rrow="${rest%||*}|"; rline="${rest##*||}"
  rt="$scratch/$rname"
  mkdir -p "$rt"
  cp -R "$base/." "$rt/"
  cp -R "$fixtures/OK-12-review-lead/." "$rt/"
  rt_skill="$rt/plugins/cc-cmds/skills/review-unattended/SKILL.md"
  awk 'BEGIN { l = sprintf("%099d", 0); for (i = 0; i < 410; i++) print l }' \
    > "$rt/plugins/cc-cmds/skills/review/references/pad.md"
  RT_ROW="$rrow" awk '{ print } /^\| 합성 \|/ && !done { print ENVIRON["RT_ROW"]; done = 1 }' "$rt_skill" > "$rt_skill.new"
  mv "$rt_skill.new" "$rt_skill"
  set +e
  out=$(LEAD_READ_SET_CEILING="$(tr -d ' \n' < "$rt/ceiling")" LEAD_READ_PIECE_BYTES=40000 \
    SKILLS_ROOT="$rt/plugins/cc-cmds/skills" bash "$script_dir/lint-lead-read-set.sh" 2>&1)
  ec=$?
  set -e
  r_re=$'\n'"FAIL: review-unattended — $rline"
  nfail=$(grep -c '^FAIL: ' <<< "$out" || true)
  wfail=1
  [[ "$num" == 39 ]] && wfail=2
  if [[ "$ec" == 1 && "$nfail" == "$wfail" && $'\n'"$out" =~ $r_re ]]; then
    passed=$((passed + 1))
    echo "PASS: $rname (exit=$ec, expected=1)"
  else
    failures=$((failures + 1))
    echo "FAIL: $rname (exit=$ec, $nfail FAIL line(s); expected exit 1 with $wfail line(s), one of them '$rline')" >&2
    printf '%s\n' "$out" >&2
  fi
done

# Rule 16 caps the review lead's `구성원공용` spans at 15230 bytes together. Both
# sides of that ceiling are built here on the OK-12 tree, its member rows
# replaced by one row that reads a generated file whole, so the sum is that
# file's size: 152 lines of 100 bytes and one of 30, then one byte more.
for spec in 'OK-40-review-member-at-ceiling|29|0' 'FAIL-41-review-member-over-ceiling|30|1'; do
  IFS='|' read -r mname mlast mwant <<< "$spec"
  mt="$scratch/$mname"
  mkdir -p "$mt"
  cp -R "$base/." "$mt/"
  cp -R "$fixtures/OK-12-review-lead/." "$mt/"
  mt_skill="$mt/plugins/cc-cmds/skills/review-unattended/SKILL.md"
  awk -v n="$mlast" 'BEGIN { l = sprintf("%099d", 0); for (i = 0; i < 152; i++) print l; print substr(l, 1, n) }' \
    > "$mt/plugins/cc-cmds/skills/review/references/pad.md"
  awk '/^\| 구성원공용 \|/ { if (!done) print "| 구성원공용 | 드라이버 | `review/references/pad.md` | — | 전체 |"; done = 1; next } { print }' \
    "$mt_skill" > "$mt_skill.new"
  mv "$mt_skill.new" "$mt_skill"
  set +e
  out=$(LEAD_READ_SET_CEILING="$(tr -d ' \n' < "$mt/ceiling")" LEAD_READ_PIECE_BYTES=40000 \
    SKILLS_ROOT="$mt/plugins/cc-cmds/skills" bash "$script_dir/lint-lead-read-set.sh" 2>&1)
  ec=$?
  set -e
  if [[ "$mwant" == 0 ]]; then
    m_re=$'\n''OK:   review-unattended — '
  else
    m_re=$'\n''FAIL: review-unattended — 구성원공용 구간 합 15231 바이트가 상한 15230 을 넘는다'
  fi
  nfail=$(grep -c '^FAIL: ' <<< "$out" || true)
  if [[ "$ec" == "$mwant" && "$nfail" == "$mwant" && $'\n'"$out" =~ $m_re ]]; then
    passed=$((passed + 1))
    echo "PASS: $mname (exit=$ec, expected=$mwant)"
  else
    failures=$((failures + 1))
    echo "FAIL: $mname (exit=$ec, $nfail FAIL line(s); expected exit $mwant with $mwant FAIL line(s))" >&2
    printf '%s\n' "$out" >&2
  fi
done

# --- the helper ----------------------------------------------------------------
#
# `lead-read-set.sh bundle` writes, in pieces per phase, the spans the lint
# measures, prints six `상태` lines and the `호출출력` rows, and records the
# boundary baseline; `lead-read-set.sh boundary` compares the tree with that
# baseline. The cases below hold the pieces to the lint on the real tree,
# check how the helper writes, re-writes and refuses, and check the `상태`
# lines and `boundary` against the checks they stand in for. Every run
# directory and git repository is a mktemp directory under $scratch.
#
# Case table. Each `상태` line and `boundary` replace a check the lead would
# otherwise run as its contracts state; the inputs and the verdict of each case
# come from that text, not from the helper.
#
#   Boundary gate (the verification contract's two observations, assertions
#   1, 2a, 2b, 2c, and its rule for new untracked entries under docs/):
#     B1  nothing changed                                 → 경계 일치, exit 0
#     B2  `??` arrival outside docs/                      → 1 실패, its path, exit 3
#     B3  `??` arrival under docs/                        → dropped, exit 0
#     B4  tracked file changed, named by --exempt (repository-relative, and
#         absolute under the top)                         → exit 0
#     B5  a creation record names a worktree still listed → 2a 실패 1, its path, exit 3
#     B6  a worktree nobody's record claims, no --record  → 2a 통과 0, exit 0
#     B7  two records, one path removed, one still listed → 2a 실패 1, exit 3
#     B8  --record naming a file that does not exist      → exit 1
#     B9  branch switched, same tree                      → 2b branch 실패, exit 3
#     B9b HEAD moved by an empty commit, same tree        → exit 0, 진단 shows both shas
#     B10 no --owner                                      → 2c 해당없음;
#         --owner whose token a listed worktree carries   → 2c 실패, exit 3
#     B11 called in another repository                    → exit 1
#     B12 an unknown argument, a flag without its value   → exit 2
#     B13 no baseline for the stage key                   → exit 1
#     B14 an untracked entry under docs/ disappears       → 1 실패, exit 3
#   Interview record hash against the manifest's `사전 인가` row:
#     S1  equal → 일치; different → 불일치; no row → 행없음; no record → 파일없음
#   Base design row (`베이스 설계`) against the document in the main worktree,
#   and the re-entry rule that also takes the post-revision hash recorded in
#   `upper-revision.md`:
#     S2  equal → 일치; different, the observed hash in an upper-revision
#         record → 개정기록; different otherwise → 불일치; no row → 행없음;
#         two rows → 행오류
#   Document-present guard inputs (path, bytes, mtime, sha256, first `## `):
#     S3  document present → 있음 with its sha256 and first `## ` line;
#         absent → 없음
#   Carried answer digest (`**기록 다이제스트**` against the record's sha256):
#     S4  equal → 일치; different → 불일치; no card → 없음
#   Re-entry card (`**스테이지**` against CC_PIPELINE_STAGE_ID):
#     S5  equal → 일치
#   Boundary baseline taken before the first write:
#     S6  first call 새로잼; a second call 유지, the baseline files unchanged
#         after a call that replaces the output and after one that refuses an
#         unresolved row

helper="$repo_root/plugins/cc-cmds/orchestrator/lead-read-set.sh"
real_skills="$repo_root/plugins/cc-cmds/skills"

pass_case() { passed=$((passed + 1)); echo "PASS: $1"; }
fail_case() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

# Run the helper with only the pipeline variables a case gives it: a stage
# session exports CC_PIPELINE_* of its own, which must not reach the helper.
# $1 run dir, $2 stage id, $3 skills root; the rest are the helper's arguments.
run_helper() {
  local rd="$1" sid="$2" sr="$3"
  shift 3
  CC_PIPELINE_RUN_DIR="$rd" CC_PIPELINE_STAGE_ID="$sid" \
    CC_PIPELINE_MANIFEST="${LRS_T_MANIFEST:-}" CC_PIPELINE_RUN_ID="${LRS_T_RUN_ID:-}" \
    CC_PIPELINE_HALT_ANSWER="${LRS_T_ANSWER:-}" CC_PIPELINE_REENTRY_CARD="${LRS_T_REENTRY:-}" \
    SKILLS_ROOT="$sr" bash "$helper" "$@"
}

# The pieces of one phase: checks each is at most $3 bytes and starts with the
# v2 header naming part k/N in order, and writes to $4 the pieces' lines with
# each first line and each continuation header dropped — the phase's rows as
# one stream. Prints N.
piece_re='^<!-- cc-lead-read v2; lead=[^;]+; dispatch=[^;]+; stage=[^;]+; part=([0-9]+)/([0-9]+) -->$'
cont_re='^<!-- cc-lead-read-row-cont: .+; part=[0-9]+ -->$'
read_pieces() {
  local d="$1" nm="$2" lim="$3" st="$4" k=1 f n="" first size
  : > "$st"
  while :; do
    if (( k == 1 )); then f="$d/$nm.md"; else f="$d/$nm-$k.md"; fi
    [[ -f "$f" ]] || break
    size=$(wc -c < "$f" | tr -d ' ')
    (( size <= lim )) || { echo "piece $f is $size bytes, over $lim" >&2; return 1; }
    first=$(head -n 1 "$f")
    [[ "$first" =~ $piece_re && "${BASH_REMATCH[1]}" == "$k" ]] || { echo "piece $f header: $first" >&2; return 1; }
    n="${BASH_REMATCH[2]}"
    LC_ALL=C awk 'NR == 1 { next } NR == 2 && index($0, "<!-- cc-lead-read-row-cont: ") == 1 { next } { print }' "$f" >> "$st"
    k=$((k + 1))
  done
  [[ -n "$n" && $((k - 1)) == "$n" ]] || { echo "phase $nm: $((k - 1)) pieces, header says ${n:-none}" >&2; return 1; }
  echo "$n"
}

# Rebuild a stream of rows from its row headers and the source files: each
# header followed by lines <s>..<e> of the header's file. A stream equal to its
# rebuild carries each span verbatim and nothing else. Prints the sum of the
# headers' byte counts; fails when a header's count is not the size of its
# span.
row_re='^<!-- cc-lead-read-row: ([^ ]+) \| .* \| 줄 ([0-9]+)-([0-9]+) \| ([0-9]+) 바이트 \| sha256=[0-9a-f]+ -->$'
span_of() { LC_ALL=C awk -v s="$2" -v e="$3" 'NR >= s && NR <= e { print } NR > e { exit }' "$1"; }
rebuild_phase() {
  local pf="$1" sr="$2" rebuilt="$3" line f s e b got sum=0
  : > "$rebuilt"
  while IFS= read -r line; do
    [[ "$line" =~ $row_re ]] || continue
    f="${BASH_REMATCH[1]}"; s="${BASH_REMATCH[2]}"; e="${BASH_REMATCH[3]}"; b="${BASH_REMATCH[4]}"
    printf '%s\n' "$line" >> "$rebuilt"
    span_of "$sr/$f" "$s" "$e" > "$rebuilt.span"
    got=$(wc -c < "$rebuilt.span" | tr -d ' ')
    [[ "$got" == "$b" ]] || return 1
    cat "$rebuilt.span" >> "$rebuilt"
    sum=$((sum + b))
  done < "$pf"
  rm -f "$rebuilt.span"
  echo "$sum"
}

# (가) On the real tree, every `파견전` piece is at most LEAD_READ_PIECE_BYTES
# with its v2 header, the bytes the pieces' row headers name add up to the
# lint's pre-dispatch sum less the lead's own SKILL.md and the `호출출력`
# bytes, and the pieces joined, without their first lines and continuation
# headers, are the spans themselves. No interview record is given, so no
# `근거.md` is written. For the solo lead the `호출출력` block on standard
# output is checked too: both markers, `bytes=` at most 16000, and between
# them each row header followed by its span.
piece_limit=$(LEAD_READ_SET_SOURCE_ONLY=1 bash -c '. "$1"; echo "$LEAD_READ_PIECE_BYTES"' _ "$helper")
call_block() {
  LC_ALL=C awk '
    index($0, "<!-- cc-lead-read-stdout v1; stage=호출출력; ") == 1 { on = 1; next }
    $0 == "<!-- cc-lead-read-stdout end -->" { on = 0; done = 1; next }
    on { print }
    END { exit !done }' "$1"
}
set +e
lint_real=$(bash "$script_dir/lint-lead-read-set.sh" 2>&1)
set -e
lint_sum() {
  awk -v l="OK:   $1 — " -v d=" $2=" '
    index($0, l) == 1 { p = index($0, d); if (p) { s = substr($0, p + length(d)); sub(/[^0-9].*/, "", s); print s; exit } }
  ' <<< "$lint_real"
}
for spec in "design-solo-unattended 드라이버 solo" "design-discuss-unattended 드라이버 discuss-d" "design-discuss-unattended 시트 discuss-s" "review-unattended 드라이버 review"; do
  read -r lead disp key <<< "$spec"
  name="bundle-matches-lint ($lead, $disp)"
  ls_sum=$(lint_sum "$lead" "$disp")
  if [[ -z "$ls_sum" ]]; then
    fail_case "$name — the lint printed no pre-dispatch sum for this lead and dispatcher"
    printf '%s\n' "$lint_real" >&2
    continue
  fi
  rd=$(mktemp -d "$scratch/r2.XXXXXX")
  if ! run_helper "$rd" "$key" "$real_skills" bundle --lead "$lead" --dispatch "$disp" > "$rd/stdout" 2> "$rd/stderr"; then
    fail_case "$name — the helper failed"
    cat "$rd/stderr" >&2
    continue
  fi
  call_bytes=$(LC_ALL=C sed -n 's/^<!-- cc-lead-read-stdout v1; stage=호출출력; rows=[0-9]*; bytes=\([0-9]*\) -->$/\1/p' "$rd/stdout")
  want=$((ls_sum - $(wc -c < "$real_skills/$lead/SKILL.md") - ${call_bytes:-0}))
  if ! npieces=$(read_pieces "$rd/lead-read/$key" 파견전 "$piece_limit" "$rd/stream" 2>&1); then
    fail_case "$name — the pieces are not well formed: $npieces"
  elif ! got=$(rebuild_phase "$rd/stream" "$real_skills" "$rd/rebuilt"); then
    fail_case "$name — a row header's byte count is not the size of its span"
  elif [[ "$got" != "$want" ]]; then
    fail_case "$name — headers sum to $got bytes, the lint's sum less SKILL.md and 호출출력 is $want"
  elif ! cmp -s "$rd/stream" "$rd/rebuilt"; then
    fail_case "$name — the pieces are not their headers and spans verbatim"
  elif [[ -e "$rd/lead-read/$key/근거.md" ]]; then
    fail_case "$name — 근거.md was written with no interview record"
  elif ! call_block "$rd/stdout" > "$rd/call"; then
    fail_case "$name — the 호출출력 block's markers are missing"
  elif [[ "$lead" == design-solo-unattended ]] && ! { [[ -s "$rd/call" && "${call_bytes:-0}" -le 16000 ]] \
         && cb=$(rebuild_phase "$rd/call" "$real_skills" "$rd/call.rebuilt") && [[ "$cb" == "$call_bytes" ]] && cmp -s "$rd/call" "$rd/call.rebuilt"; }; then
    fail_case "$name — the 호출출력 block is empty, over 16000 bytes (bytes=${call_bytes:-none}) or not its headers and spans"
  else
    pass_case "$name ($got bytes in $npieces piece(s), 호출출력 ${call_bytes:-0} bytes)"
  fi
done

# (가-1) On the real tree the review lead's `구성원공용` phase is one piece, it
# carries every `구성원공용` row of the table, and each row is its source span
# byte for byte: members are handed this file in place of the text itself.
name="bundle-member-piece-verbatim (review-unattended)"
rd=$(mktemp -d "$scratch/member.XXXXXX")
if ! run_helper "$rd" review "$real_skills" bundle --lead review-unattended --dispatch 드라이버 > "$rd/stdout" 2> "$rd/stderr"; then
  fail_case "$name — the helper failed"
  cat "$rd/stderr" >&2
elif ! npieces=$(read_pieces "$rd/lead-read/review" 구성원공용 "$piece_limit" "$rd/stream" 2>&1); then
  fail_case "$name — the piece is not well formed: $npieces"
else
  want=$(grep -c '^| 구성원공용 |' "$real_skills/review-unattended/SKILL.md" || true)
  got=$(grep -c -E "$row_re" "$rd/stream" || true)
  if [[ "$npieces" != 1 ]]; then
    fail_case "$name — $npieces pieces, want 1"
  elif [[ "$want" == 0 || "$got" != "$want" ]]; then
    fail_case "$name — the piece carries $got row(s), the table has $want"
  elif ! rebuild_phase "$rd/stream" "$real_skills" "$rd/rebuilt" > /dev/null || ! cmp -s "$rd/stream" "$rd/rebuilt"; then
    fail_case "$name — the piece is not its headers and spans verbatim"
  else
    pass_case "$name ($got rows)"
  fi
fi

# (가-1a) On the real tree the review lead's `트리거:재파견` phase is one piece
# that carries, verbatim, every text a compacted lead needs to dispatch or
# resume a reviewer. The expected texts are cut from their source files here,
# not by the table's rows, so a wrong row shows as a missing text: the
# task-assignment header section, the section of every parameter Step 4 of the
# review SKILL.md turns on, the write-discipline, draft-token and nonce items,
# and the seat class table. A parameter turned on later is checked as well.
redispatch_proto=_common/agent-team-protocol.md
# The section of heading $2 in file $1, up to the next heading of the same or a
# higher level outside a code fence.
md_section() {
  MS_HEAD="$2" LC_ALL=C awk '
    function level(s) { match(s, /^#+/); return RLENGTH }
    /^(```|~~~)/ { fence = !fence }
    on && !fence && /^#+ / && level($0) <= lv { exit }
    !on && !fence && $0 == ENVIRON["MS_HEAD"] { on = 1; lv = level($0) }
    on { print }' "$1"
}
# The top-level list item of file $1 that starts with $2, up to the next bold
# list item.
md_item() {
  MI_HEAD="$2" LC_ALL=C awk '
    on && /^- \*\*/ { exit }
    !on && index($0, ENVIRON["MI_HEAD"]) == 1 { on = 1 }
    on { print }' "$1"
}
# The labels, one per line, of the re-dispatch texts of skills root $1 that the
# stream $2 does not carry; nothing when it carries them all.
redispatch_missing() {
  local sr="$1" stream names pname text
  stream=$(cat "$2")
  need() { [[ -n "$2" && "$stream" == *"$2"* ]] || echo "$1"; }
  need header "$(md_section "$sr/$redispatch_proto" '## Task-assignment header (embed verbatim)')"
  names=$(awk '/^### Step 4: / { p = 1; print; next } p && /^##(#)? / { exit } p' "$sr/review-unattended/SKILL.md" \
    | grep -o -E '\*\*Parameter — [^*]+\*\*' | sed -e 's/^\*\*Parameter — //' -e 's/\*\*$//' | sort -u || true)
  [[ -n "$names" ]] || echo "parameter: no name found in Step 4"
  while IFS= read -r pname; do
    [[ -n "$pname" ]] || continue
    need "parameter: $pname" "$(md_section "$sr/$redispatch_proto" "### Parameter — $pname (opt-in)")"
  done <<< "$names"
  for text in 'Write discipline' 'Draft token' 'Nonce issue'; do
    need "item: $text" "$(md_item "$sr/$redispatch_proto" "- **$text")"
  done
  need tier "$(awk '/^## Record syntax — review report$/ { exit } { print }' "$sr/_common/team-model-tier.md")"
}
# Bundle skills root $1 in run directory $2 and leave the phase's stream at
# $2/stream. Prints the piece count; fails with the reason on standard output.
redispatch_stream() {
  run_helper "$2" review "$1" bundle --lead review-unattended --dispatch 드라이버 > "$2/stdout" 2> "$2/stderr" \
    || { echo "the helper failed: $(cat "$2/stderr")"; return 1; }
  read_pieces "$2/lead-read/review" '트리거-재파견' "$piece_limit" "$2/stream" 2>&1
}
name="bundle-redispatch-piece-complete (review-unattended)"
rd=$(mktemp -d "$scratch/redispatch.XXXXXX")
if ! npieces=$(redispatch_stream "$real_skills" "$rd"); then
  fail_case "$name — $npieces"
elif [[ "$npieces" != 1 ]]; then
  fail_case "$name — $npieces pieces, want 1"
elif ! rebuild_phase "$rd/stream" "$real_skills" "$rd/rebuilt" > /dev/null || ! cmp -s "$rd/stream" "$rd/rebuilt"; then
  fail_case "$name — the piece is not its headers and spans verbatim"
else
  missing=$(redispatch_missing "$real_skills" "$rd/stream")
  if [[ -z "$missing" ]]; then
    pass_case "$name"
  else
    fail_case "$name — missing: $(tr '\n' ';' <<< "$missing")"
  fi
fi

# Each of the phase's rows is needed: a copy of the tree without one of them
# still bundles, and the check above then names a text that row carried. The
# copies are independent, so they run at the same time.
redispatch_labels=('item: Write discipline' 'header' 'parameter: ' 'tier')
nrows=$(grep -c '^| 트리거:재파견 |' "$real_skills/review-unattended/SKILL.md" || true)
if [[ "$nrows" != "${#redispatch_labels[@]}" ]]; then
  fail_case "bundle-redispatch-row-removed — the table has $nrows 트리거:재파견 row(s), want ${#redispatch_labels[@]}"
else
  rdm=$(mktemp -d "$scratch/redispatch-cut.XXXXXX")
  for k in 1 2 3 4; do
    (
      mkdir -p "$rdm/$k/run"
      cp -R "$real_skills" "$rdm/$k/skills"
      awk -v k="$k" '/^\| 트리거:재파견 \|/ && ++n == k { next } { print }' \
        "$real_skills/review-unattended/SKILL.md" > "$rdm/$k/skills/review-unattended/SKILL.md"
      if out=$(redispatch_stream "$rdm/$k/skills" "$rdm/$k/run"); then
        redispatch_missing "$rdm/$k/skills" "$rdm/$k/run/stream" > "$rdm/$k/missing"
      else
        printf '%s\n' "$out" > "$rdm/$k/error"
      fi
    ) &
  done
  wait
  for k in 1 2 3 4; do
    name="bundle-redispatch-row-removed (row $k)"
    label="${redispatch_labels[$((k - 1))]}"
    if [[ ! -f "$rdm/$k/missing" ]]; then
      fail_case "$name — the copy did not bundle: $(cat "$rdm/$k/error" 2>/dev/null || true)"
    elif [[ $'\n'"$(cat "$rdm/$k/missing")" == *$'\n'"$label"* ]]; then
      pass_case "$name"
    else
      fail_case "$name — the check did not miss '$label' (missed: $(tr '\n' ';' < "$rdm/$k/missing"))"
    fi
  done
fi

# (가-1b) The review lead's compaction sentence and its table name the same
# phases: every phase with rows, apart from the triggers and the members'
# piece, is named in the sentence before `Read with them`, and every phase or
# trigger named there has a row.
name="review-pointer-phases-match-table"
review_skill="$real_skills/review-unattended/SKILL.md"
sentence=$(grep '^After any compaction, ' "$review_skill" || true)
named=""
if [[ "$sentence" == *' Read with them '* ]]; then
  named=$(grep -o '`[^`]*`' <<< "${sentence%% Read with them *}" | tr -d '`' | grep -v -x -F -e '[cc-lead-read]' -e 'report-check' | sort -u || true)
fi
tabled=$(awk -F ' [|] ' '/^## / { on = ($0 == "## Lead read set") } on && /^\| / && $2 ~ /^(드라이버|시트|공통)$/ { sub(/^\| /, "", $1); print $1 }' "$review_skill" | sort -u)
phases=$(grep -v -e '^트리거:' -e '^구성원공용$' <<< "$tabled" || true)
if [[ -z "$named" || -z "$phases" ]]; then
  fail_case "$name — no phase read from the sentence or from the table"
else
  unpaired=""
  while IFS= read -r p; do
    [[ $'\n'"$named"$'\n' == *$'\n'"$p"$'\n'* ]] || unpaired="$unpaired [$p: not in the sentence]"
  done <<< "$phases"
  while IFS= read -r p; do
    [[ $'\n'"$tabled"$'\n' == *$'\n'"$p"$'\n'* ]] || unpaired="$unpaired [$p: no row]"
  done <<< "$named"
  if [[ -z "$unpaired" ]]; then
    pass_case "$name ($(tr '\n' ' ' <<< "$named"))"
  else
    fail_case "$name —$unpaired"
  fi
fi

# (가-2) A small piece size splits rows: on the fixture tree with
# LEAD_READ_PIECE_BYTES=600, a phase has a second piece `<phase>-2.md`, every
# piece is at most 600 bytes, a row larger than a piece is carried on by a
# continuation header, each piece's `rows` on standard output counts its row
# and continuation headers, and the pieces joined are the spans verbatim.
fx2="$scratch/piece-fixture"
mkdir -p "$fx2"
cp -R "$base/." "$fx2/"
awk '{ print } $0 == "Derive the slug." { for (i = 1; i <= 30; i++) printf "line %02d of a long section that does not fit in one small piece\n", i }' \
  "$base/plugins/cc-cmds/skills/_common/sidecar.md" > "$fx2/plugins/cc-cmds/skills/_common/sidecar.md"
rd=$(mktemp -d "$scratch/piece.XXXXXX")
name="bundle-pieces-split"
set +e
LEAD_READ_PIECE_BYTES=600 run_helper "$rd" P "$fx2/plugins/cc-cmds/skills" bundle --lead design-discuss-unattended --dispatch 드라이버 > "$rd/stdout" 2> "$rd/stderr"
rc_p=$?
set -e
pd="$rd/lead-read/P"
if [[ "$rc_p" != 0 ]]; then
  fail_case "$name — the helper failed (exit=$rc_p)"
  cat "$rd/stderr" >&2
elif ! np=$(read_pieces "$pd" 파견전 600 "$rd/stream" 2>&1); then
  fail_case "$name — the pieces are not well formed: $np"
elif [[ "$np" -lt 2 || ! -f "$pd/파견전-2.md" ]] || ! grep -q -E "$cont_re" "$pd"/파견전-*.md; then
  fail_case "$name — expected a second piece and a continuation header ($np piece(s))"
elif ! rebuild_phase "$rd/stream" "$fx2/plugins/cc-cmds/skills" "$rd/rebuilt" > /dev/null || ! cmp -s "$rd/stream" "$rd/rebuilt"; then
  fail_case "$name — the pieces joined are not the spans verbatim"
else
  bad_rows=""
  while IFS=$'\t' read -r st path rows _; do
    [[ "$st" == 파견전 ]] || continue
    have=$(grep -c -E '^<!-- cc-lead-read-row(-cont)?: ' "$path" || true)
    [[ "$have" == "$rows" ]] || bad_rows="$bad_rows $(basename "$path")($rows≠$have)"
  done < "$rd/stdout"
  if [[ -z "$bad_rows" ]]; then
    pass_case "$name ($np pieces)"
  else
    fail_case "$name — rows column does not count the headers:$bad_rows"
  fi
fi

# (나) Calling again with the same input writes the same bytes and replaces the
# old directory whole, leaving no work or set-aside directory behind: the run
# directory holds the output and its boundary baseline beside it, nothing
# else. The stage id's `#` becomes `-` in the directory name. The second
# call's standard output differs from the first only on the `경계기준` line,
# which reads `유지` where the first read `새로잼`.
fx="$scratch/helper-fixture"
mkdir -p "$fx"
cp -R "$base/." "$fx/"
fsr="$fx/plugins/cc-cmds/skills"
rd=$(mktemp -d "$scratch/rerun.XXXXXX")
set +e
run_helper "$rd" 'A#1' "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 > "$rd/out1" 2>&1
rc1=$?
set -e
name="bundle-rerun-replaces"
if [[ "$rc1" != 0 || ! -f "$rd/lead-read/A-1/파견전.md" ]]; then
  fail_case "$name — the first call failed (exit=$rc1)"
  cat "$rd/out1" >&2
else
  cp -R "$rd/lead-read/A-1" "$rd/first"
  : > "$rd/lead-read/A-1/stale"
  set +e
  run_helper "$rd" 'A#1' "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 > "$rd/out2" 2>&1
  rc2=$?
  set -e
  entries=$(ls -A "$rd/lead-read" | tr '\n' ' ')
  awk -F '\t' -v OFS='\t' '$1 == "상태" && $2 == "경계기준" && $NF == "새로잼" { $NF = "유지" } { print }' "$rd/out1" > "$rd/out1.kept"
  if [[ "$rc2" == 0 ]] && diff -r "$rd/first" "$rd/lead-read/A-1" > /dev/null && cmp -s "$rd/out1.kept" "$rd/out2" \
     && ! cmp -s "$rd/out1" "$rd/out2" && [[ "$entries" == 'A-1 A-1.boundary ' ]]; then
    pass_case "$name"
  else
    fail_case "$name (exit=$rc2, lead-read holds: $(printf '%s' "$entries" | tr '\n' ' '))"
    diff -r "$rd/first" "$rd/lead-read/A-1" >&2 || true
  fi

  # (다) A row that does not resolve: exit 1, no new file, the old output as
  # it was.
  name="bundle-unresolved-row-keeps-old"
  awk '{ print } /^\| 합성 \|/ { print "| 합성 | 공통 | `design/SKILL.md` | `### Nowhere` | 절 |" }' \
    "$fsr/design-discuss-unattended/SKILL.md" > "$fx/broken.md"
  cat "$fx/broken.md" > "$fsr/design-discuss-unattended/SKILL.md"
  set +e
  err=$(run_helper "$rd" 'A#1' "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 2>&1 >/dev/null)
  rc3=$?
  set -e
  entries=$(ls -A "$rd/lead-read" | tr '\n' ' ')
  if [[ "$rc3" == 1 && "$entries" == 'A-1 A-1.boundary ' && "$err" == *'### Nowhere'* ]] && diff -r "$rd/first" "$rd/lead-read/A-1" > /dev/null; then
    pass_case "$name"
  else
    fail_case "$name (exit=$rc3, lead-read holds: $(printf '%s' "$entries" | tr '\n' ' '))"
    printf '%s\n' "$err" >&2
  fi
fi

# (라) An empty CC_PIPELINE_RUN_DIR or CC_PIPELINE_STAGE_ID: exit 1, nothing
# written.
cp -R "$base/." "$fx/"
rd=$(mktemp -d "$scratch/empty.XXXXXX")
set +e
run_helper "" 'A#1' "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 > /dev/null 2>&1
rc_a=$?
run_helper "$rd" "" "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 > /dev/null 2>&1
rc_b=$?
set -e
if [[ "$rc_a" == 1 && "$rc_b" == 1 && -z "$(ls -A "$rd")" ]]; then
  pass_case "bundle-empty-pipeline-variables"
else
  fail_case "bundle-empty-pipeline-variables (empty run dir exit=$rc_a, empty stage id exit=$rc_b, run dir holds: $(ls -A "$rd" | tr '\n' ' '))"
fi

# (마) `근거.md`: the interview record's `## 탐색 결과` and `## 재현 근거`
# expanded from the tree under --root. Line tokens bring their lines, 「」
# quotes their matching lines; an absolute path, a home path, a path climbing
# out and a path through a link leading out are listed as out of scope and
# not read; a token in another section is not expanded.
er="$scratch/evidence-root"
mkdir -p "$er/a" "$scratch/outside"
awk 'BEGIN { for (i = 1; i <= 10; i++) print "line " i }' > "$er/a/b.txt"
printf 'outside\n' > "$scratch/outside/f.txt"
ln -s "$scratch/outside" "$er/lnk"
md=$(mktemp -d "$scratch/manifest.XXXXXX")
cat > "$md/rid.interview.md" <<'EOF'
# 인터뷰 기록

## 탐색 결과

- a/b.txt:5 를 봤다
- a/b.txt 「line 7」
- /etc/hosts
- ~/x/y
- a/../../z/w
- lnk/f.txt
- a/missing.txt

## 기타

- a/b.txt:2
EOF
rd=$(mktemp -d "$scratch/evidence.XXXXXX")
set +e
eout=$(LRS_T_MANIFEST="$md/m.plan.md" LRS_T_RUN_ID=rid run_helper "$rd" ev "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 --root "$er" 2>&1)
rc_e=$?
set -e
ev="$rd/lead-read/ev/근거.md"
name="bundle-evidence"
missing=""
if [[ "$rc_e" != 0 || ! -f "$ev" ]]; then
  fail_case "$name (exit=$rc_e, no 근거.md)"
  printf '%s\n' "$eout" >&2
else
  for want_line in \
    '| a/b.txt | 줄 5 | 앞뒤 3줄 2-8 -->' \
    '5: line 5' \
    '| a/b.txt | 인용 「line 7」 | 일치 1줄 -->' \
    '7: line 7' \
    '| /etc/hosts | 범위 밖 -->' \
    '| ~/x/y | 범위 밖 -->' \
    '| a/../../z/w | 범위 밖 -->' \
    '| lnk/f.txt | 범위 밖 -->' \
    '| a/missing.txt | 없음 -->'; do
    grep -q -F -- "$want_line" "$ev" || missing="$missing [$want_line]"
  done
  if grep -q -F -- '| 줄 2 |' "$ev"; then
    missing="$missing [a token outside the two sections was expanded]"
  fi
  if grep -q -x -F -- 'outside' "$ev"; then
    missing="$missing [a file outside the root was read]"
  fi
  if [[ "$eout" != *$'\n근거\t'* && "$eout" != 근거$'\t'* ]]; then
    missing="$missing [no 근거 line on standard output]"
  fi
  if [[ -z "$missing" ]]; then
    pass_case "$name"
  else
    fail_case "$name — missing or wrong:$missing"
    cat "$ev" >&2
  fi
fi

# A record without the two sections gives a header-only `근거.md`.
cat > "$md/rid.interview.md" <<'EOF'
# 인터뷰 기록

## 기타

- a/b.txt:5
EOF
rd=$(mktemp -d "$scratch/evidence.XXXXXX")
set +e
LRS_T_MANIFEST="$md/m.plan.md" LRS_T_RUN_ID=rid run_helper "$rd" ev "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 --root "$er" > /dev/null 2>&1
rc_h=$?
set -e
ev="$rd/lead-read/ev/근거.md"
if [[ "$rc_h" == 0 && -f "$ev" && "$(awk 'END { print NR }' "$ev")" == 1 ]] && grep -q '^<!-- cc-lead-read-evidence v1; ' "$ev"; then
  pass_case "bundle-evidence-header-only"
else
  fail_case "bundle-evidence-header-only (exit=$rc_h)"
  [[ -f "$ev" ]] && cat "$ev" >&2
fi

# A (path, line window) is written once: two record lines naming the same
# line give one window, the window's header names the quote that matches
# inside it, and the quote's own row lists that line without repeating it.
cat > "$md/rid.interview.md" <<'EOF'
# 인터뷰 기록

## 탐색 결과

- a/b.txt:5 「line 6」
- a/b.txt:5 를 다시 봤다
EOF
rd=$(mktemp -d "$scratch/evidence.XXXXXX")
set +e
dout=$(LRS_T_MANIFEST="$md/m.plan.md" LRS_T_RUN_ID=rid run_helper "$rd" ev "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 --root "$er" 2>&1)
rc_d=$?
set -e
ev="$rd/lead-read/ev/근거.md"
name="bundle-evidence-window-once"
if [[ "$rc_d" != 0 || ! -f "$ev" ]]; then
  fail_case "$name (exit=$rc_d, no 근거.md)"
  printf '%s\n' "$dout" >&2
  ls -R "$rd" >&2
else
  nwin=$(grep -c -F -- '| 앞뒤 3줄 2-8' "$ev" || true)
  nl5=$(grep -c -x -F -- '5: line 5' "$ev" || true)
  nl6=$(grep -c -x -F -- '6: line 6' "$ev" || true)
  if [[ "$nwin" == 1 && "$nl5" == 1 && "$nl6" == 1 ]] \
     && grep -q -F -- '| 앞뒤 3줄 2-8 | 맞는 인용 「line 6」 -->' "$ev" \
     && grep -q -x -F -- '6: (본문은 앞에 실음)' "$ev"; then
    pass_case "$name"
  else
    fail_case "$name (windows=$nwin, '5: line 5' lines=$nl5, '6: line 6' lines=$nl6)"
    cat "$ev" >&2
  fi
fi

# --- the `상태` lines and `boundary`, in git repositories made here ----------

sha_of() {
  if command -v shasum > /dev/null 2>&1; then shasum -a 256 "$1" | awk '{ print $1 }'; else sha256sum "$1" | awk '{ print $1 }'; fi
}
gcommit() { git -c user.name=t -c user.email=t@example.invalid commit -q "$@"; }

g="$scratch/git-a"
mkdir -p "$g/docs"
(
  cd "$g"
  git init -q
  printf 'one\n' > a.txt
  printf 'kept\n' > docs/kept.md
  git add a.txt docs/kept.md
  gcommit -m init
)
gtop=$(cd "$g" && git rev-parse --show-toplevel)
brd=$(mktemp -d "$scratch/boundary-run.XXXXXX")

# A bundle call in $g for stage $1 takes that stage's baseline.
bnd_base() { (cd "$g" && run_helper "$brd" "$1" "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 > /dev/null 2>&1); }
# `boundary` in $g (or $BND_DIR) for stage $1; sets bout and brc.
bnd() {
  local sid="$1"; shift
  set +e
  bout=$(cd "${BND_DIR:-$g}" && run_helper "$brd" "$sid" "$fsr" boundary "$@" 2>&1)
  brc=$?
  set -e
}
# Every argument is a line bout must hold, tab-separated fields written `|`.
has_lines() {
  local l miss=""
  for l in "$@"; do
    l="${l//|/$'\t'}"
    [[ $'\n'"$bout"$'\n' == *$'\n'"$l"$'\n'* ]] || miss="$miss [$l]"
  done
  printf '%s' "$miss"
}
bcase() {
  local nm="$1" want_rc="$2" miss
  shift 2
  miss=$(has_lines "$@")
  if [[ "$brc" == "$want_rc" && -z "$miss" ]]; then
    pass_case "boundary $nm"
  else
    fail_case "boundary $nm (exit=$brc, expected=$want_rc; missing:${miss:- none})"
    printf '%s\n' "$bout" | sed 's/^/    /' >&2
  fi
}
listed_path() { (cd "$g" && git worktree list --porcelain) | awk -v t="$1" '/^worktree / && !d { p = substr($0, 10); if (index(p, t) > 0) { print p; d = 1 } }'; }

bnd_base B1; bnd B1
bcase 'B1 nothing changed' 0 '경계|일치' '1|통과|0' '2a|통과|0' '2c|해당없음|-'

bnd_base B2; : > "$g/x.txt"; bnd B2; rm -f "$g/x.txt"
bcase 'B2 untracked arrival outside docs/' 3 '경계|불일치' '1|실패|1' '1-경로|x.txt'

bnd_base B3; : > "$g/docs/new.md"; bnd B3; rm -f "$g/docs/new.md"
bcase 'B3 untracked arrival under docs/' 0 '경계|일치' '1|통과|0'

: > "$g/docs/tmp.md"; bnd_base B14; rm -f "$g/docs/tmp.md"; bnd B14
bcase 'B14 untracked entry under docs/ disappears' 3 '1|실패|1' '1-경로|docs/tmp.md'

bnd_base B4; printf 'two\n' >> "$g/a.txt"
bnd B4 --exempt a.txt
bcase 'B4 exempt path (relative)' 0 '경계|일치' '1|통과|0'
bnd B4 --exempt "$gtop/a.txt"
bcase 'B4 exempt path (absolute)' 0 '경계|일치'
bnd B4
bcase 'B4 same change, not exempt' 3 '1|실패|1' '1-경로|a.txt'
(cd "$g" && git checkout -q -- a.txt)

bnd_base B5
wt5=$(mktemp -d "$scratch/wt5.XXXXXX"); rmdir "$wt5"
(cd "$g" && git worktree add -q --detach "$wt5" HEAD)
p5=$(listed_path "$(basename "$wt5")")
printf '%s\ttok5\t2026-01-01T00:00:00Z\n' "$p5" > "$scratch/rec5"
bnd B5 --record "$scratch/rec5"
bcase 'B5 record path still listed' 3 '2a|실패|1' "2a-경로|$p5"
bnd B5
bcase 'B6 unclaimed worktree, no record' 0 '경계|일치' '2a|통과|0'
wt7=$(mktemp -d "$scratch/wt7.XXXXXX"); rmdir "$wt7"
(cd "$g" && git worktree add -q --detach "$wt7" HEAD)
p7=$(listed_path "$(basename "$wt7")")
printf '%s tok7 2026-01-01T00:00:00Z\n' "$p7" > "$scratch/rec7"
(cd "$g" && git worktree remove --force "$wt7")
bnd B5 --record "$scratch/rec7" --record "$scratch/rec5"
bcase 'B7 two records, one path still listed' 3 '2a|실패|1' "2a-경로|$p5"
bnd B5 --record "$scratch/rec7"
bcase 'B7 a record whose path is gone' 0 '2a|통과|0'
bnd B5 --record "$scratch/no-such-record"
bcase 'B8 named record file missing' 1
wt10=$(mktemp -d "$scratch/cc-design-exp-tokx-s.XXXXXX"); rmdir "$wt10"
(cd "$g" && git worktree add -q --detach "$wt10" HEAD)
bnd B5
bcase 'B10 no owner token' 0 '2c|해당없음|-'
bnd B5 --owner tokx
bcase 'B10 owner token carried by a listed worktree' 3 '2c|실패|1'
bnd B5 --owner toky
bcase 'B10 owner token carried by none' 0 '2c|통과|0'
(cd "$g" && git worktree remove --force "$wt10" && git worktree remove --force "$wt5")

bnd_base B9
orig_br=$(cd "$g" && git symbolic-ref --short HEAD)
(cd "$g" && git checkout -q -b other)
bnd B9
bcase 'B9 branch switched, same tree' 3 "2b|실패|branch|refs/heads/$orig_br|refs/heads/other" '2b|통과|worktree|'"$gtop|$gtop"
(cd "$g" && git checkout -q "$orig_br" && git branch -q -D other)

bnd_base B9b
h0=$(cd "$g" && git rev-parse HEAD)
(cd "$g" && gcommit --allow-empty -m empty)
h1=$(cd "$g" && git rev-parse HEAD)
bnd B9b
bcase 'B9b HEAD moved, same tree' 0 '경계|일치' "진단|HEAD|$h0|$h1"

g2="$scratch/git-b"
mkdir -p "$g2"
(cd "$g2" && git init -q && printf 'x\n' > f && git add f && gcommit -m init)
BND_DIR="$g2" bnd B1
bcase 'B11 another repository' 1

bnd B1 --bogus
bcase 'B12 unknown argument' 2
bnd B1 --record
bcase 'B12 flag without its value' 2

bnd NOBASE
bcase 'B13 no baseline' 1

# S6 — the baseline is taken once per stage key and nothing replaces it.
fx3="$scratch/s6-fixture"
mkdir -p "$fx3"
cp -R "$base/." "$fx3/"
rd6=$(mktemp -d "$scratch/s6.XXXXXX")
name="상태 S6 경계기준 once"
set +e
o1=$(cd "$g" && run_helper "$rd6" S6 "$fx3/plugins/cc-cmds/skills" bundle --lead design-discuss-unattended --dispatch 드라이버 2>&1)
cp -R "$rd6/lead-read/S6.boundary" "$rd6/b0"
: > "$g/y.txt"
o2=$(cd "$g" && run_helper "$rd6" S6 "$fx3/plugins/cc-cmds/skills" bundle --lead design-discuss-unattended --dispatch 드라이버 2>&1)
awk '{ print } /^\| 합성 \|/ { print "| 합성 | 공통 | `design/SKILL.md` | `### Nowhere` | 절 |" }' \
  "$base/plugins/cc-cmds/skills/design-discuss-unattended/SKILL.md" > "$fx3/plugins/cc-cmds/skills/design-discuss-unattended/SKILL.md"
(cd "$g" && run_helper "$rd6" S6 "$fx3/plugins/cc-cmds/skills" bundle --lead design-discuss-unattended --dispatch 드라이버 > /dev/null 2>&1)
rc63=$?
set -e
rm -f "$g/y.txt"
b1=$'\n'"상태"$'\t'"경계기준"$'\t'"$rd6/lead-read/S6.boundary/경계기준.status.z"$'\t'"$rd6/lead-read/S6.boundary/경계기준.worktrees"$'\t'"$gtop"$'\t'"$h1"$'\t'
if [[ $'\n'"$o1" == *"$b1"새로잼* && $'\n'"$o2" == *"$b1"유지* && "$rc63" == 1 ]] && diff -r "$rd6/b0" "$rd6/lead-read/S6.boundary" > /dev/null; then
  pass_case "$name"
else
  fail_case "$name (third call exit=$rc63)"
  printf '%s\n--\n%s\n' "$o1" "$o2" >&2
  diff -r "$rd6/b0" "$rd6/lead-read/S6.boundary" >&2 || true
fi

# S1–S5 — the other five `상태` lines, from a manifest, an interview record,
# cards and documents made here; the main worktree is $g.
sm=$(mktemp -d "$scratch/status-manifest.XXXXXX")
printf '# 인터뷰 기록\n\n## 탐색 결과\n\n- 없음\n' > "$sm/rid.interview.md"
rec_sha=$(sha_of "$sm/rid.interview.md")
printf '# Base\n\n## 티켓 분할\n' > "$g/docs/base.md"
base_sha=$(sha_of "$g/docs/base.md")
printf '# Doc\n\n## 첫 절\n\nbody\n' > "$g/docs/design-x.md"
doc_sha=$(sha_of "$g/docs/design-x.md")
zero=0000000000000000000000000000000000000000000000000000000000000000
# $1 the 사전 인가 sha256 (empty: no row), $2 base row sha256 (empty: no row,
# `two`: two rows).
mk_manifest() {
  {
    printf '# Manifest\n\n## 요소\n**설계 문서**: docs/design-x.md\n\n## 인가\n'
    [[ -n "$1" ]] && printf -- '- `사전 인가` | 인터뷰 기록=docs/pipeline-run/rid.interview.md | sha256=%s\n' "$1"
    case "$2" in
      '') ;;
      two) printf -- '- `베이스 설계` | 문서=docs/base.md | sha256=%s | 티켓=T1\n' "$base_sha" "$base_sha" ;;
      *) printf -- '- `베이스 설계` | 문서=docs/base.md | sha256=%s | 티켓=T1\n' "$2" ;;
    esac
    printf '\n## 끝\n'
  } > "$sm/m.plan.md"
}
# Run a bundle in $g (or $ST_DIR) with the status manifest; sets sout.
st_run() {
  local rdx
  rdx=$(mktemp -d "$scratch/status-run.XXXXXX")
  [[ -n "${1:-}" ]] && { mkdir -p "$rdx/design/x"; printf '개정 전 %s\n개정 후 %s\n' "$zero" "$1" > "$rdx/design/x/upper-revision.md"; }
  set +e
  sout=$(cd "${ST_DIR:-$g}" && LRS_T_MANIFEST="$sm/m.plan.md" LRS_T_RUN_ID="${ST_RUN_ID:-rid}" run_helper "$rdx" "${ST_STAGE:-S#1}" "$fsr" bundle --lead design-discuss-unattended --dispatch 드라이버 2>&1)
  set -e
}
st_field() { printf '%s\n' "$sout" | awk -F '\t' -v k="$1" -v c="$2" '$1 == "상태" && $2 == k { print $c; exit }'; }
scase() {
  local nm="$1" key="$2" col="$3" want="$4" got
  got=$(st_field "$key" "$col")
  if [[ "$got" == "$want" ]]; then pass_case "상태 $nm"; else fail_case "상태 $nm ($key column $col: got '$got', want '$want')"; printf '%s\n' "$sout" | grep '^상태' >&2 || true; fi
}

mk_manifest "$rec_sha" "$base_sha"
st_run
shape=$(printf '%s\n' "$sout" | awk -F '\t' '$1 == "상태" { n++; w[$2] = NF } END { printf "%d %s %s %s %s %s %s", n, w["인터뷰기록"], w["베이스설계"], w["문서"], w["답카드"], w["재진입카드"], w["경계기준"] }')
if [[ "$shape" == '6 6 7 8 6 5 7' ]]; then pass_case "상태 six lines and their columns"; else fail_case "상태 six lines and their columns (got: $shape, want: 6 6 7 8 6 5 7)"; fi
scase 'S1 record hash equal' 인터뷰기록 6 일치
scase 'S1 record sha256 column' 인터뷰기록 4 "$rec_sha"
scase 'S2 base hash equal' 베이스설계 7 일치
scase 'S2 base registry absent' 베이스설계 6 없음
scase 'S3 document present' 문서 4 있음
scase 'S3 document sha256' 문서 7 "$doc_sha"
scase 'S3 document first ## line' 문서 8 '## 첫 절'
scase 'S4 no answer card' 답카드 6 없음
scase 'S5 no re-entry card' 재진입카드 5 없음

mk_manifest "$zero" "$zero"
st_run
scase 'S1 record hash different' 인터뷰기록 6 불일치
scase 'S2 base hash different' 베이스설계 7 불일치
st_run "$base_sha"
scase 'S2 base hash in an upper-revision record' 베이스설계 7 개정기록

mk_manifest "" two
st_run
scase 'S1 no 사전 인가 row' 인터뷰기록 6 행없음
scase 'S2 two base rows' 베이스설계 7 행오류
mk_manifest "$rec_sha" ""
st_run
scase 'S2 no base row' 베이스설계 7 행없음
ST_RUN_ID=other st_run
scase 'S1 no interview record' 인터뷰기록 6 파일없음

rm -f "$g/docs/design-x.md"
st_run
scase 'S3 document absent' 문서 4 없음

printf 'halt record\n' > "$sm/halt.md"
printf '**중단 기록**: `%s`\n**기록 다이제스트**: %s\n' "$sm/halt.md" "$(sha_of "$sm/halt.md")" > "$sm/answer.md"
LRS_T_ANSWER="$sm/answer.md" st_run
scase 'S4 answer card digest equal' 답카드 6 일치
printf '**중단 기록**: %s\n**기록 다이제스트**: %s\n' "$sm/halt.md" "$zero" > "$sm/answer-bad.md"
LRS_T_ANSWER="$sm/answer-bad.md" st_run
scase 'S4 answer card digest different' 답카드 6 불일치
printf '**스테이지**: S#1\n' > "$sm/reentry.md"
LRS_T_REENTRY="$sm/reentry.md" st_run
scase 'S5 re-entry card stage equal' 재진입카드 5 일치

# S7 — a bundle called in a linked worktree takes the document and the base
# document from the main worktree even when `git worktree list --porcelain`
# is larger than a pipe holds: a `git` on PATH pads that listing past 300 KB,
# so a reader that stops after the first line would make git fail with
# SIGPIPE under pipefail. Both documents exist only in the main worktree.
printf '# Doc\n\n## 첫 절\n\nbody\n' > "$g/docs/design-x.md"
lwt="$scratch/git-a-linked"
(cd "$g" && git worktree add -q -b status-linked "$lwt")
main_listed=$( (cd "$g" && git worktree list --porcelain) | awk '/^worktree / && !d { print substr($0, 10); d = 1 }')
lwt_top=$(cd "$lwt" && git rev-parse --show-toplevel)
shim="$scratch/git-shim"
mkdir -p "$shim"
{
  printf '#!/bin/bash\n'
  printf 'real=%q\n' "$(command -v git)"
  printf '%s\n' 'if [[ "$#" -eq 3 && "$1" == worktree && "$2" == list && "$3" == --porcelain ]]; then'
  printf '%s\n' '  "$real" "$@" || exit'
  printf '%s\n' '  i=0; while (( i < 4000 )); do printf "worktree /nonexistent/pad-%05d\nHEAD 0000000000000000000000000000000000000000\nbranch refs/heads/pad\n\n" "$i"; i=$((i + 1)); done'
  printf '%s\n' '  exit 0'
  printf '%s\n' 'fi'
  printf '%s\n' 'exec "$real" "$@"'
} > "$shim/git"
chmod +x "$shim/git"
mk_manifest "$rec_sha" "$base_sha"
ST_DIR="$lwt" PATH="$shim:$PATH" st_run
if [[ -n "$main_listed" && "$main_listed" != "$lwt_top" ]]; then
  scase 'S7 linked worktree, large listing: document path' 문서 3 "$main_listed/docs/design-x.md"
  scase 'S7 linked worktree, large listing: document present' 문서 4 있음
  scase 'S7 linked worktree, large listing: base path' 베이스설계 3 "$main_listed/docs/base.md"
  scase 'S7 linked worktree, large listing: base hash equal' 베이스설계 7 일치
else
  fail_case "상태 S7 setup (main worktree '$main_listed', linked worktree top '$lwt_top')"
fi
(cd "$g" && git worktree remove --force "$lwt" && git branch -q -D status-linked)

# (바) A subcommand other than `bundle` or `boundary`, or none: exit 2.
set +e
run_helper "$rd" ev "$fsr" list --lead design-discuss-unattended --dispatch 드라이버 > /dev/null 2>&1
rc_u1=$?
run_helper "$rd" ev "$fsr" > /dev/null 2>&1
rc_u2=$?
set -e
if [[ "$rc_u1" == 2 && "$rc_u2" == 2 ]]; then
  pass_case "helper-usage"
else
  fail_case "helper-usage (other subcommand exit=$rc_u1, none exit=$rc_u2)"
fi

echo "test-lint-lead-read-set: $passed passed, $failures failed"

if (( failures > 0 )); then
  exit 1
fi
exit 0
