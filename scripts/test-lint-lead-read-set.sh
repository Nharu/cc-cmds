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

  set +e
  out=$(LEAD_READ_SET_CEILING="$ceiling" SKILLS_ROOT="$fixture/plugins/cc-cmds/skills" \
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
# does not lower, so its violation needs a pre-document read past 196000 bytes.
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

# --- the bundle helper -------------------------------------------------------
#
# `lead-read-set.sh bundle` writes, one file per phase, the spans the lint
# measures. The cases below hold it to that on the real tree and check how it
# writes, re-writes and refuses. Every run directory is a mktemp directory
# under $scratch.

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
    SKILLS_ROOT="$sr" bash "$helper" "$@"
}

# Rebuild a phase file from its row headers and the source files: its first
# line, then each header followed by lines <s>..<e> of the header's file. A
# phase file equal to its rebuild carries each span verbatim and nothing else.
# Prints the sum of the headers' byte counts; fails when a header's count is
# not the size of its span.
row_re='^<!-- cc-lead-read-row: ([^ ]+) \| .* \| 줄 ([0-9]+)-([0-9]+) \| ([0-9]+) 바이트 \| sha256=[0-9a-f]+ -->$'
span_of() { LC_ALL=C awk -v s="$2" -v e="$3" 'NR >= s && NR <= e { print } NR > e { exit }' "$1"; }
rebuild_phase() {
  local pf="$1" sr="$2" rebuilt="$3" line f s e b got sum=0
  head -n 1 "$pf" > "$rebuilt"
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

# (가) On the real tree, the bytes a `파견전` file's headers name add up to the
# lint's pre-dispatch sum less the lead's own SKILL.md, and the body is the
# spans themselves. No interview record is given, so no `근거.md` is written.
set +e
lint_real=$(bash "$script_dir/lint-lead-read-set.sh" 2>&1)
set -e
lint_sum() {
  awk -v l="OK:   $1 — " -v d=" $2=" '
    index($0, l) == 1 { p = index($0, d); if (p) { s = substr($0, p + length(d)); sub(/[^0-9].*/, "", s); print s; exit } }
  ' <<< "$lint_real"
}
for spec in "design-solo-unattended 드라이버 solo" "design-discuss-unattended 드라이버 discuss-d" "design-discuss-unattended 시트 discuss-s"; do
  read -r lead disp key <<< "$spec"
  name="bundle-matches-lint ($lead, $disp)"
  ls_sum=$(lint_sum "$lead" "$disp")
  if [[ -z "$ls_sum" ]]; then
    fail_case "$name — the lint printed no pre-dispatch sum for this lead and dispatcher"
    printf '%s\n' "$lint_real" >&2
    continue
  fi
  rd=$(mktemp -d "$scratch/r2.XXXXXX")
  if ! hout=$(run_helper "$rd" "$key" "$real_skills" bundle --lead "$lead" --dispatch "$disp" 2>&1); then
    fail_case "$name — the helper failed"
    printf '%s\n' "$hout" >&2
    continue
  fi
  pf="$rd/lead-read/$key/파견전.md"
  want=$((ls_sum - $(wc -c < "$real_skills/$lead/SKILL.md")))
  if ! got=$(rebuild_phase "$pf" "$real_skills" "$rd/rebuilt"); then
    fail_case "$name — a row header's byte count is not the size of its span"
  elif [[ "$got" != "$want" ]]; then
    fail_case "$name — headers sum to $got bytes, the lint's sum less SKILL.md is $want"
  elif ! cmp -s "$pf" "$rd/rebuilt"; then
    fail_case "$name — the phase file is not its headers and spans verbatim"
  elif [[ -e "$rd/lead-read/$key/근거.md" ]]; then
    fail_case "$name — 근거.md was written with no interview record"
  else
    pass_case "$name ($got bytes)"
  fi
done

# (나) Calling again with the same input writes the same bytes and replaces the
# old directory whole, leaving no work or set-aside directory behind. The
# stage id's `#` becomes `-` in the directory name.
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
  entries=$(ls -A "$rd/lead-read")
  if [[ "$rc2" == 0 ]] && diff -r "$rd/first" "$rd/lead-read/A-1" > /dev/null && cmp -s "$rd/out1" "$rd/out2" \
     && [[ "$entries" == A-1 ]]; then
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
  entries=$(ls -A "$rd/lead-read")
  if [[ "$rc3" == 1 && "$entries" == A-1 && "$err" == *'### Nowhere'* ]] && diff -r "$rd/first" "$rd/lead-read/A-1" > /dev/null; then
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

# (바) A subcommand other than `bundle`, or none: exit 2.
set +e
run_helper "$rd" ev "$fsr" list --lead design-discuss-unattended --dispatch 드라이버 > /dev/null 2>&1
rc_u1=$?
run_helper "$rd" ev "$fsr" > /dev/null 2>&1
rc_u2=$?
set -e
if [[ "$rc_u1" == 2 && "$rc_u2" == 2 ]]; then
  pass_case "bundle-usage"
else
  fail_case "bundle-usage (other subcommand exit=$rc_u1, none exit=$rc_u2)"
fi

echo "test-lint-lead-read-set: $passed passed, $failures failed"

if (( failures > 0 )); then
  exit 1
fi
exit 0
