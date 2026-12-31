#!/usr/bin/env bash
# Executable specification of plugins/cc-cmds/orchestrator/visual-check.sh.
#
# Cases:
#   scan V11   the 55-line labelled colour/spacing sample: every V line is a
#              token-color finding, no C line is, every S line is a
#              token-space finding, no s line is. The CSS lines sit inside
#              <style> blocks and the markup lines (and the body sentence) sit
#              outside, so the comment line and the body sentence are no
#              longer findings.
#   scan V32   the 20-line script sample: 10 V lines found, 8 C lines not
#   scan refs  external-ref: http:, https:, //, an IP literal and a relative
#              path are found; ./support.js, a data: URI, a fragment, mailto:
#              and a body sentence are not; a commented-out reference is not
#   scan bans  the seed's 마크업 items and a 스크립트 item are found under their
#              own ids; a **금지 해제** id is skipped and named in the header;
#              a malformed ban line is a usage error. Its N lines are read
#              apart from token-undefined, which the fixture's undefined
#              custom properties draw
#   scan intents  every seed item carries a mark; a **의도 표현** line lets a
#              표현 item pass and nothing else (a 결함 item, an unmarked item
#              outside the seed, an id not in the list, a third source, a
#              malformed or repeated line are reported as ignored); a host line
#              of a seed id takes the seed's mark; the replaced pill-button
#              pattern runs as the current one and an edited one is kept; with
#              no intent line the output is the same bytes; an unreadable seed
#              is exit 2
#   scan tokens the token block and undefined custom properties:
#              1 a screen with no block draws token-undefined once per name,
#                without --tokens (the undefined.txt sample: every U line,
#                no D line), exit 1
#              2 a screen whose block equals tokens.css is clean with
#                --tokens (exit 0) and draws token-color on its block lines
#                without it
#              3 one byte changed in the block → token-block on the opening
#                line and the block lines' token-color back
#              4 two blocks, no block, and an opening line whose `</style>`
#                is glued to text → one token-block each; with two blocks no
#                block line is exempt
#              5 a tokens file with `url(https://…)` → external-ref stays
#                although the block matches
#              6 a tokens file holding `</style`, a missing tokens file, and a
#                screen whose opening line is never followed by `</style` →
#                exit 2 with the reason
#              7 a name defined only through setProperty('--x', …) is not
#                found; an undefined `var(--y, #fff)` draws token-undefined
#                and token-color together
#              8 the third header line in both forms
#   scan fonts  a screen and design system without fonts give a fixed output
#              byte for byte; the font block against the fingerprint line —
#              equal, absent, different, unexpected, two blocks — with the line
#              of each font-block finding; a finding inside a differing block
#              prints no base64; the chosen serif and mono families pass their
#              bans and every other name, a generic name alone and a mixed line
#              do not; the font header line; without --tokens nothing of this
#              runs; an unparsable screen is named by its own path and a broken
#              fonts.json is exit 2
#   scan leak  a `/*` inside a script or CSS string, a template string whose
#              `${…}` holds another template, a script regex literal or
#              a `//` comment glued to the token before it, a `</script>`
#              inside a `//` comment, and an apostrophe inside an unquoted
#              attribute value leave every later line scanned; a screen that
#              ends inside a comment, a tag, a template string or an unclosed
#              <style>/<script>, or whose block comment or template string is
#              still open at its closing tag or attribute quote, is exit 2 with
#              the reason, for scan and size
#   scan hangul  Hangul in script and CSS strings and comments, a style
#              attribute and body text, under a UTF-8 locale: scan is exit 1
#              with an empty stderr, every later line is scanned and the
#              finding text keeps its bytes; size is exit 0
#   size      the start-tag count leaves comments and script out
#   approval   no sidecar, state not 발행됨, no approval line, one screen byte
#              changed, valid — and bundle --lines prints the bundle text; the
#              `**문서 반영**` line in each of its values with and without the
#              tail, repeated, misplaced or malformed; a document that does not
#              call `support.js` keeps its approval over a runtime change and
#              one that calls it loses it; a line of the older definition is
#              valid again for a candidate runtime from `(없음)`, the current
#              runtime or a 64-hex line of `support.history`, and void without.
#              These read the older document-level `**구현 승인**` line
#   per-screen approval  on a document of four screens: bundle --screen; the
#              `**화면 승인**` and `**화면 반영**` lines in each form; one
#              screen's change leaves the others' verdicts; the older form is
#              every screen's approval and void beside the new one;
#              screen-states, next-batch, drift --screens; approval-migrate
#              carries a valid or waiting older approval, deletes any other and
#              writes nothing on a mismatch; since-approval, system-users,
#              reuse, runtime-users and runtime-repin read the per-screen lines
#   runtime-users  only other documents that call the runtime, with their
#              approval verdict and the runs without `done` whose grant
#              `owner-doc=` equals the key; a key holding `,` or ` — ` and a
#              missing sidecar are exit 1
#   drift     count and digest of the block up to the next `### ` heading and
#              up to the end of the file, `없음`, no block (1), and lines whose
#              title or document text is not found (2); the sidecar placed by
#              hand through `대기` → `완료` and `대기` → `실패`
#   binding    equal to the driver's binding_digest on a document without a
#              `## 시각 정합 기준` section, blind to that section where it is
#   reuse      a 검토 통과 and a 발행됨 sidecar where every condition holds
#              are reusable, each condition broken once is not, a published
#              artifact line and an older sidecar's whole-file hash still are,
#              a changed tokens line, tokens.css, ban lift or source line is
#              not, argument errors are 2, and no sidecar, record, screen,
#              system.md or tokens.css byte moves
#   pin        the copy's bytes are the binding digest's input with its final
#              newline, the printed digest is binding's, and a missing
#              document, an unresolved base and an unwritable directory exit 2
#              with no digest
#   reuse transcription  a moved digest passes with the line to pin again for
#              blank lines only and for an added line that wraps a screen text
#              with blank lines around it; a changed line, an added line
#              without screen text (the list cut at 20 lines), a drift block
#              without screen text, no copy and a copy the digest does not
#              match fail with the changed lines or the reason; a sidecar
#              without an approval line is read the same way, and a differing
#              record or design system is followed by the same lines
#   since-approval  the four notice lines and `해당 없음`
#   approval-standing  each verdict from the sidecar and from the answers of a
#              chain of runs: the canvas URL against the screen bundle, a later
#              answer over an earlier one, per-screen verdicts, the revision
#              requests oldest first and once each, what cannot be read, the
#              binding text line, argument errors as 2, and no write
#   answer-current  a record's canvas URL and screen bundle against the sidecar:
#              only both differing is an earlier design (1)
#   system    the normalized digest of a file without a final newline equals
#              a fixed constant, the artifact line is put back to unpublished,
#              a file without one hashes whole, no system.md prints (없음);
#              --owner is 0 for this document's sidecar whatever its record
#              and 1 for each reason, and argument errors are 2; adding or
#              updating an account canvas line moves neither the normalized
#              digest nor the confirm reading
#   system --form  no `**화면 형식**` line, two lines, another value, a line
#              only inside the first `### ` block and an indented, quoted,
#              bulleted or space-before-colon line read 일반; one DC line,
#              surrounding whitespace included, reads DC, whatever the header
#              or owner-doc (0); no sidecar is 사이드카 없음 (1); 일반 over a
#              screen holding an `x-dc` opening tag — any case, the name ending
#              at `>`, `/` or the line end — is 형식 어긋남 with that screen's
#              path (1), while one DC line, a tag only in a comment or a script,
#              `<x-dcfoo>` and a missing screen file are not; an unparsable
#              screen and --form with --owner are 2; the field leaves the
#              flagless and --owner outputs as they were
#   direction  each record state prints its fixed lines and exits 0; a wrong
#              header, owner, state or candidate id, an empty axis, two equal
#              구성 values, two candidates apart in fewer than two axes (색
#              성격 left out for an existing design system) and a selection
#              line or file that does not stand are 형식 오류; only standing
#              files of the current round are listed, a candidate taken from
#              the canvas in place of its base; --input compares the eight
#              requirement lines with the 의도한 표현 and 레퍼런스 blocks, or
#              the whole answer file, and the design system apart (신규 counts
#              as 기존 when the design system is this document's), and does
#              not compare an interview record with an attended selection; the
#              run lines read the latest or carried record and count without
#              the records named by 입력 없음 or 후보 생성 실패 and with the
#              selections named by 고치기로 셈; --chosen prints the chosen
#              files only (1 without one); usage errors are 2; the other
#              subcommands print the same beside the candidates and with a
#              `**방향**` line in the sidecar
#   scan assets an expanded asset region equal to its asset file's render
#              drops the token-color inside it and keeps external-ref and the
#              findings outside it; a region with other bytes, a start line
#              whose sha256 no asset file of the screen's slug has, a start
#              line with no end and a collapsed marker left in the screen are
#              each one asset-region finding on the start line
#   scan dc-skeleton  --form DC on a whole Design Component skeleton is clean
#              (exit 0), also with a single-quoted src, an opening tag over two
#              lines and `</x-dc>` glued to the block; each break of the four
#              items is one finding on its line — no support.js call, no
#              `</head>` before it, no wrapper, no block or no `extends
#              DCLogic` on line 1; a second call, wrapper or block on its own
#              line; a closing wrapper before the opening one on the closing
#              line; a block before `</x-dc>` on the block's line; a hole
#              inside the wrapper, an inline script there included, an
#              attribute named sc-for, sc-if or data-props (valueless or on
#              the second line of a tag, which is the tag-name line) and an
#              x-import tag (a lone closing one included) there, on its line,
#              and not outside it; a class name, selector, other attribute
#              name or attribute value that only contains those letters is
#              no finding.
#              Without --form, a broken screen included, and with --form
#              일반 the rule never runs; a value other than DC and 일반, and a
#              missing value, are usage errors (exit 2)
#   form text  the sidecar reference names the `**화면 형식**` field and its
#              example carries it; every `visual-check.sh scan <…>` call form
#              in the two unattended skills passes --form, and the publish
#              stage names dc-skeleton wherever it names token-undefined in
#              the approval block set; its `approval-rescan` call form passes
#              --form too, since that helper holds the set for the approval
#              branch's re-scan
#   stopped   no sidecar, no stop block and another owner-doc print nothing
#              (0); the stop block's screen ids come once each in order; a
#              line with another reason, an empty place, no `- ` or a bad id,
#              two blocks and an empty block are 정지 판독 실패 (1)
#   no screen  a 검토 통과 sidecar with no screen block reads as 상태가
#              발행됨이 아니다 for approval and 사이드카에 화면이 없다 for reuse,
#              and stopped still prints its stopped screens
#   grammar   the sidecar and ban-lift grammar examples of
#              plugins/cc-cmds/skills/visual/references/ read as the helpers
#              expect, the sidecar example carries an asset block and a stop
#              block stopped reads, and the candidate record example is no
#              형식 오류 to direction; the references must exist
#
# The fixtures store `label|content` lines: the content becomes the screen
# file and the label is the expectation for that same line number. A `-` label
# is a structural line with no expectation.
#
# Usage:
#   bash scripts/test-visual-check.sh
#
# Exit codes:
#   0 — every case passed
#   1 — at least one case failed
#   2 — the suite could not run (missing helper or fixtures)
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike.

set -euo pipefail

# THE RUN NOTIFIER IS OFF FOR THIS WHOLE PROCESS. The binding case sources the
# driver to compare against its own digest, so the census counts this file as
# a gate-family caller and demands these exports of it.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
# The dashboard server is off for the same reason.
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
# And it clears the inherited pipeline names, for the same reason.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
CHECK="$repo_root/plugins/cc-cmds/orchestrator/visual-check.sh"
CONFIG="$repo_root/plugins/cc-cmds/orchestrator/visual-config.sh"
SEED="$repo_root/plugins/cc-cmds/orchestrator/visual-bans.seed"
fixtures="$repo_root/tests/fixtures/visual-check"
REFS="$repo_root/plugins/cc-cmds/skills/visual/references/sidecar.md"

for need in "$CHECK" "$CONFIG" "$SEED" "$fixtures/v11.txt" "$fixtures/v32.txt" "$fixtures/refs.txt" "$fixtures/bans.txt" "$fixtures/leak.txt" "$fixtures/hangul.txt" "$fixtures/tokens.css" "$fixtures/undefined.txt"; do
  if [[ ! -f "$need" ]]; then
    echo "test-visual-check: missing $need" >&2
    exit 2
  fi
done

passed=0
failures=0
pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/test-visual-check.XXXXXX")
trap 'rm -rf "$T"' EXIT

# materialize <fixture> <html out> <labels out>
materialize() {
  local line
  : > "$2"; : > "$3"
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "${line#*|}" >> "$2"
    printf '%s\n' "${line%%|*}" >> "$3"
  done < "$1"
}

# lines_of <rule> <scan output> — the line numbers carrying that rule.
lines_of() {
  { grep -E "^$1 " "$2" || true; } | sed -E 's/^[^ ]+ [^ ]*:([0-9]+) .*$/\1/' | sort -n -u
}

# tally <labels> <hit lines file> <label> — "<total> <hit>" for that label.
tally() {
  awk -v want="$3" -v hits="$2" '
    BEGIN { while ((getline l < hits) > 0) h[l] = 1 }
    $0 == want { t++; if (NR in h) n++ }
    END { printf "%d %d\n", t, n }
  ' "$1"
}

run_scan() { # <out> <args...> — prints rc
  local out=$1 rc=0
  shift
  bash "$CHECK" scan "$@" > "$out" 2> "$out.err" || rc=$?
  echo "$rc"
}

# --- scan V11 -----------------------------------------------------------------
materialize "$fixtures/v11.txt" "$T/v11.html" "$T/v11.labels"
rc=$(run_scan "$T/v11.out" "$T/v11.html")
[ "$rc" = 1 ] && pass "V11 scan 은 발견이 있어 종료 1" || fail "V11 scan 종료 ${rc} (기대 1)"
lines_of token-color "$T/v11.out" > "$T/v11.color"
lines_of token-space "$T/v11.out" > "$T/v11.space"
got=$(tally "$T/v11.labels" "$T/v11.color" V)
[ "$got" = "22 22" ] && pass "V11 V=22 hit=22" || fail "V11 V 줄 (전체 적중) = ${got}, 기대 22 22"
got=$(tally "$T/v11.labels" "$T/v11.color" C)
[ "$got" = "19 0" ] && pass "V11 C=19 false-positive=0" || fail "V11 C 줄 (전체 오탐) = ${got}, 기대 19 0"
got=$(tally "$T/v11.labels" "$T/v11.space" S)
[ "$got" = "3 3" ] && pass "V11 S=3 hit=3" || fail "V11 S 줄 (전체 적중) = ${got}, 기대 3 3"
got=$(tally "$T/v11.labels" "$T/v11.space" s)
[ "$got" = "4 0" ] && pass "V11 s=4 false-positive=0" || fail "V11 s 줄 (전체 오탐) = ${got}, 기대 4 0"
for pat in '/\* old: #fff \*/' 'Use #fff for white text'; do
  if grep -qE "^token-color .*${pat}" "$T/v11.out"; then
    fail "V11 주석·본문 문장 줄이 잡혔다: ${pat}"
  else
    pass "V11 주석·본문 문장 줄은 잡히지 않는다: ${pat}"
  fi
done
if grep -qE '^token-color .*var\(--color-surface, #fff\)' "$T/v11.out"; then
  pass "V11 var() 대체값의 리터럴은 위반으로 잡힌다"
else
  fail "V11 var() 대체값의 리터럴이 잡히지 않았다"
fi
grep -qxF '# 검사 밖: 계산된 색(스크립트가 실행 중에 값을 이어 만드는 색)은 이 검사가 보지 못한다' "$T/v11.out" \
  && pass "보고 머리에 계산된 색이 검사 밖이라고 적는다" || fail "보고 머리에 계산된 색 줄이 없다"
grep -qxF '# 금지 해제: 없음' "$T/v11.out" \
  && pass "해제가 없으면 머리에 '없음' 을 적는다" || fail "보고 머리에 '# 금지 해제: 없음' 이 없다"
v11_rows=$(grep -vE '^# ' "$T/v11.out" || true)
if [ -n "$v11_rows" ] && grep -qvE '^[a-z0-9-]+ [^ ]+:[0-9]+ ' <<EOF
$v11_rows
EOF
then
  fail "발견 줄이 '<규칙 id> <파일>:<줄> <문면>' 꼴이 아니다"
else
  pass "발견 줄은 '<규칙 id> <파일>:<줄> <문면>' 꼴이다"
fi

# --- scan V32 -----------------------------------------------------------------
materialize "$fixtures/v32.txt" "$T/v32.html" "$T/v32.labels"
rc=$(run_scan "$T/v32.out" "$T/v32.html")
lines_of token-color "$T/v32.out" > "$T/v32.color"
got=$(tally "$T/v32.labels" "$T/v32.color" V)
[ "$got" = "10 10" ] && pass "V32 스크립트 묶음 적중 10" || fail "V32 V 줄 (전체 적중) = ${got}, 기대 10 10"
got=$(tally "$T/v32.labels" "$T/v32.color" C)
[ "$got" = "8 0" ] && pass "V32 스크립트 묶음 오탐 0" || fail "V32 C 줄 (전체 오탐) = ${got}, 기대 8 0"

# --- scan refs ----------------------------------------------------------------
materialize "$fixtures/refs.txt" "$T/refs.html" "$T/refs.labels"
rc=$(run_scan "$T/refs.out" "$T/refs.html")
lines_of external-ref "$T/refs.out" > "$T/refs.hit"
got=$(tally "$T/refs.labels" "$T/refs.hit" R)
[ "$got" = "8 8" ] && pass "external-ref 적중 8 (http·https·//·IP·상대 경로·url()·@import·스크립트 URL)" \
  || fail "external-ref R 줄 (전체 적중) = ${got}, 기대 8 8"
got=$(tally "$T/refs.labels" "$T/refs.hit" N)
[ "$got" = "7 0" ] && pass "external-ref 비적중 7 (./support.js·data:·조각·mailto:·본문 문장·스크립트 조각)" \
  || fail "external-ref N 줄 (전체 오탐) = ${got}, 기대 7 0"
if grep -q 'comment.example.com' "$T/refs.out"; then
  fail "주석 안의 참조가 잡혔다"
else
  pass "주석 안의 참조는 잡히지 않는다"
fi

# --- scan bans ----------------------------------------------------------------
materialize "$fixtures/bans.txt" "$T/bans.html" "$T/bans.labels"
cp "$SEED" "$T/bans.list"
printf '%s\n' 'local-storage | 스크립트 | 브라우저 저장소에 상태를 둔다 | localStorage\.' >> "$T/bans.list"
rc=$(run_scan "$T/bans.out" "$T/bans.html" --bans "$T/bans.list")
[ "$rc" = 1 ] && pass "금지 목록 적중이 있으면 종료 1" || fail "금지 목록 scan 종료 ${rc} (기대 1)"
# The fixture's N lines reference custom properties it never defines; that
# rule is the scan tokens case's to judge, so the N lines are read without it.
{ grep -vE '^token-undefined ' "$T/bans.out" || true; } > "$T/bans.nontu"
n=0
while IFS= read -r label; do
  n=$((n + 1))
  case "$label" in
    -) ;;
    N)
      if grep -qE "^[^ ]+ [^ ]*:${n} " "$T/bans.nontu"; then fail "금지 목록 비적중 줄 ${n} 이 잡혔다"; else pass "금지 목록 비적중 줄 ${n}"; fi
      ;;
    *)
      if grep -qE "^${label} [^ ]*:${n} " "$T/bans.out"; then pass "금지 항목 ${label} 이 줄 ${n} 에서 잡힌다"; else fail "금지 항목 ${label} 이 줄 ${n} 에서 잡히지 않았다"; fi
      ;;
  esac
done < "$T/bans.labels"
printf '%s\n' '# 디자인 시스템' '' '**금지 해제**: glassmorphism — 이 제품의 유리 카드는 정체성이다' > "$T/system.md"
rc=$(run_scan "$T/lift.out" "$T/bans.html" --bans "$T/bans.list" --lifts "$T/system.md")
if grep -qE '^glassmorphism ' "$T/lift.out"; then fail "해제된 id 가 잡혔다"; else pass "해제된 id 는 건너뛴다"; fi
grep -qE '^pill-button ' "$T/lift.out" && pass "해제되지 않은 id 는 그대로 잡힌다" || fail "해제와 무관한 id 가 사라졌다"
grep -qxF '# 금지 해제: glassmorphism' "$T/lift.out" && pass "건너뛴 id 를 보고 머리에 적는다" || fail "보고 머리에 해제 id 가 없다"
printf '%s\n' 'bad line without separators' > "$T/bad.list"
rc=$(run_scan "$T/bad.out" "$T/bans.html" --bans "$T/bad.list")
[ "$rc" = 2 ] && pass "꼴이 틀린 금지 목록은 종료 2" || fail "꼴이 틀린 금지 목록 종료 ${rc} (기대 2)"
printf '%s\n' 'broken | 마크업 | 깨진 패턴 | (unclosed' > "$T/bad2.list"
rc=$(run_scan "$T/bad2.out" "$T/bans.html" --bans "$T/bad2.list")
[ "$rc" = 2 ] && pass "grep -E 로 읽히지 않는 패턴은 종료 2" || fail "깨진 패턴 종료 ${rc} (기대 2)"
rc=0; bash "$CHECK" scan >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "화면 없는 scan 은 사용 오류 2" || fail "인자 없는 scan 종료 ${rc} (기대 2)"
printf '%s\n' '<!doctype html>' '<p>plain</p>' > "$T/clean.html"
rc=$(run_scan "$T/clean.out" "$T/clean.html")
[ "$rc" = 0 ] && pass "발견이 없으면 종료 0" || fail "발견 없는 화면 종료 ${rc} (기대 0)"

# --- scan intents -------------------------------------------------------------
n=$(grep -vcE '^(#|$)' "$SEED" || true)
m=$(grep -cE '^[a-z0-9-]+ \| (마크업|스크립트|판단) \| \[(표현|결함)\] [^ ]' "$SEED" || true)
[ "$n" -ge 1 ] && [ "$n" = "$m" ] && pass "씨앗의 항목 ${n}개 모두 설명 앞에 성격 표시가 있다" || fail "씨앗 항목 ${n}개 가운데 표시 있는 것 ${m}개"
{ cat "$T/bans.list"
  printf '%s\n' 'broken-step | 마크업 | [결함] 단계 번호가 줄에서 떨어진다 | class="step"' \
    'plain-count | 마크업 | 표시 없는 항목 | class="count"' \
    'own-look | 마크업 | [표현] 따로 승인한 겉모습 | class="(step|count)"'
} > "$T/int.list"
# iscan <ban list> <system.md line>... — scan bans.html, setting $rc and $T/int.out
iscan() {
  local list=$1
  shift
  printf '%s\n' '# 디자인 시스템' '' "$@" > "$T/intent.md"
  rc=$(run_scan "$T/int.out" "$T/bans.html" --bans "$list" --lifts "$T/intent.md")
}
has_id() { grep -qE "^$1 " "$T/int.out"; }
head_is() { # <label> <line>
  grep -qxF -- "$2" "$T/int.out" && pass "$1" || fail "$1 — 기대 「$2」, 실제: $(grep -E '^# 의도' "$T/int.out" || echo 없음)"
}
iscan "$T/int.list" '**의도 표현**: pill-button — 손에 쥐는 물건처럼 보이게 한다 — 사람' \
  '**의도 표현**: own-look — 번호표가 특징이다 — 가게의 번호표 — 저자 제안' \
  '**의도 표현**: cream-background — 종이 질감 — 저자 제안'
if has_id pill-button || has_id own-look; then fail "의도한 표현 항목이 잡혔다"; else pass "의도한 표현 항목은 통과한다"; fi
has_id glassmorphism && pass "의도하지 않은 표현 항목은 그대로 막힌다" || fail "의도와 무관한 표현 항목이 사라졌다"
[ "$rc" = 1 ] && pass "의도가 있어도 남은 발견은 종료 1" || fail "의도 scan 종료 ${rc} (기대 1)"
head_is "통과한 id 를 출처와 함께 적고 판단 항목도 싣는다" '# 의도 통과: pill-button(사람), own-look(저자 제안), cream-background(저자 제안)'
head_is "무시한 의도가 없으면 없음" '# 의도 무시: 없음'
iscan "$T/int.list" '**의도 표현**: broken-step — 일부러 띄웠다 — 사람' \
  '**의도 표현**: plain-count — 수를 앞세운다 — 사람' '**의도 표현**: no-such — 이유 — 사람' \
  '**의도 표현**: pill-button — 이유 — 화면 저자' '**의도 표현**: glassmorphism — 사람' \
  '**의도 표현** gradient-text — 이유 — 사람'
for id in broken-step plain-count pill-button glassmorphism gradient-text; do
  has_id "$id" && pass "의도로 통과하지 않는다: ${id}" || fail "의도로 통과하면 안 되는 ${id} 이 사라졌다"
done
head_is "통과한 의도가 없으면 없음" '# 의도 통과: 없음'
head_is "결함·표시 없음·목록 밖·출처 밖·꼴 오류는 무시에 적는다" '# 의도 무시: broken-step(결함), plain-count(결함), no-such(목록에 없음), 6번 줄(꼴 오류), 7번 줄(꼴 오류), 8번 줄(꼴 오류)'
iscan "$T/int.list" '**의도 표현**: pill-button — 첫 이유 — 사람' '**의도 표현**: pill-button — 둘째 이유 — 저자 제안' \
  '**의도 표현**: glassmorphism — 유리 — 사람' '**금지 해제**: glassmorphism — 정체성이다'
head_is "같은 id 의 둘째 줄은 꼴 오류이고 해제와 겹친 id 는 의도에 적지 않는다" '# 의도 통과: pill-button(사람)'
head_is "둘째 줄의 줄 번호를 적는다" '# 의도 무시: 4번 줄(꼴 오류)'
head_is "해제와 겹친 id 는 해제로 적는다" '# 금지 해제: glassmorphism'
OLDPILL='border-radius[[:space:]]*:[^;}]*([^0-9.]|^)[1-9][0-9]{2,}px'
printf '%s\n' "pill-button | 마크업 | 알약 버튼 | ${OLDPILL}" > "$T/host.list"
iscan "$T/host.list" '**의도 표현**: pill-button — 이유 — 사람'
has_id pill-button && fail "표시 없는 호스트 줄이 씨앗의 성격을 따르지 않는다" || pass "표시 없는 호스트 줄은 씨앗의 성격을 따른다"
printf '%s\n' "pill-button | 마크업 | [결함] 알약 버튼 | ${OLDPILL}" > "$T/host2.list"
iscan "$T/host2.list" '**의도 표현**: pill-button — 이유 — 사람'
has_id pill-button && fail "씨앗 id 에 붙은 호스트의 결함 표시가 쓰였다" || pass "씨앗 id 에 붙은 호스트의 결함 표시는 보지 않는다"
head_is "그 id 는 통과로 적힌다" '# 의도 통과: pill-button(사람)'
printf '%s\n' '<!doctype html>' '<style>' '.a{border-radius:999px}' '.b{border-radius: 9999px}' '.c{border-radius:12px 999px}' \
  '.d{border-radius:12px}' '.e{border-radius:0.100px}' '.f{border-radius: 1.500px}' '.g{border-radius:99px}' \
  '.h{border-radius:12px;width:400px}' '.i{border-radius :100px}' '</style>' > "$T/pill.html"
for l in "$SEED" "$T/host.list"; do
  rc=$(run_scan "$T/pill.out" "$T/pill.html" --bans "$l")
  got=$(lines_of pill-button "$T/pill.out" | tr '\n' ' ')
  [ "$got" = "3 4 5 11 " ] && pass "공백 없는 알약 버튼을 잡고 작은 값·소수는 잡지 않는다 ($(basename "$l"))" || fail "알약 버튼 줄 ($(basename "$l")) = ${got}, 기대 3 4 5 11"
done
printf '%s\n' 'pill-button | 마크업 | 알약 버튼 | border-radius[[:space:]]*:[^;}]*9999px' > "$T/host3.list"
rc=$(run_scan "$T/pill.out" "$T/pill.html" --bans "$T/host3.list")
got=$(lines_of pill-button "$T/pill.out" | tr '\n' ' ')
[ "$got" = "4 " ] && pass "사람이 고친 패턴은 그대로 쓴다" || fail "고친 패턴의 알약 버튼 줄 = ${got}, 기대 4"
rc=$(run_scan "$T/int.base" "$T/bans.html" --bans "$T/int.list")
iscan "$T/int.list" '**특징**: 번호표처럼 순서가 보인다 — 사람' '본문 가운데의 **의도 표현**: pill-button — 이유 — 사람'
cmp -s "$T/int.base" "$T/int.out" && [ "$(grep -c '^# ' "$T/int.out")" = 3 ] \
  && pass "의도 줄이 없으면 출력이 바이트로 같고 머리는 세 줄이다" || fail "의도 줄이 없는데 출력이 달라졌다"
printf '%s\n' '**의도 표현**: pill-button — 이유 — 사람' > "$T/intent.md"
rc=$(run_scan "$T/int.out" "$T/bans.html" --lifts "$T/intent.md")
[ "$(grep -c '^# ' "$T/int.out")" = 3 ] && pass "--bans 없이 부르면 의도 줄을 읽지 않는다" || fail "--bans 없는 scan 이 의도 머리를 냈다"
iscan "$T/int.list" '**의도 표현**: cream-background — 이유 — 사람'
rc=0; got=$(bash "$CHECK" scan-new "$T/int.base" "$T/int.out" "$T" "$T" 2>&1) || rc=$?
[ "$rc:$got" = "0:" ] && pass "scan-new 는 의도 머리 줄을 새 발견으로 세지 않는다" || fail "scan-new 의도 머리 = ${rc} ${got}"
mkdir -p "$T/noseed"
cp "$CHECK" "$T/noseed/visual-check.sh"
rc=0; bash "$T/noseed/visual-check.sh" scan "$T/clean.html" --bans "$T/int.list" > "$T/noseed.out" 2>&1 || rc=$?
[ "$rc" = 2 ] && grep -qF '금지 목록 씨앗을 읽을 수 없다' "$T/noseed.out" && pass "씨앗을 읽을 수 없으면 종료 2 와 사유" || fail "씨앗 없는 scan 종료 ${rc} $(cat "$T/noseed.out")"
rc=0; bash "$T/noseed/visual-check.sh" scan "$T/clean.html" > /dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "--bans 없는 scan 은 씨앗을 보지 않는다" || fail "씨앗 없는 --bans 없는 scan 종료 ${rc}"

# --- scan tokens --------------------------------------------------------------
TOK="$fixtures/tokens.css"
# line_set <rule> <scan output> — the rule's line numbers on one line.
line_set() { lines_of "$1" "$2" | tr '\n' ' ' | sed 's/ $//'; }
rows_of() { { grep -E "^$1 " "$2" || true; } | grep -c . || true; }
# tok_screen <out> <tokens file> <mode> — a screen whose head holds the token
# block as <mode> says (one, two, changed, glued, noclose, none), then the
# screen's own style that only uses var(--…). With the fixture tokens file a
# one-block screen has the block on lines 3–16.
tok_screen() {
  local out=$1 tok=$2 mode=$3
  {
    echo '<!doctype html>'
    echo '<html><head>'
    case "$mode" in
      one|two) echo '<style data-cc-tokens>'; cat "$tok"; echo '</style>' ;;
      changed) echo '<style data-cc-tokens>'; sed 's/#123456/#123457/' "$tok"; echo '</style>' ;;
      glued) echo '<style data-cc-tokens>'; echo ':root { --color-bg: #123456; --color-fg: #f5f7fa; }</style>' ;;
      noclose) echo '<style data-cc-tokens>'; cat "$tok" ;;
    esac
    if [ "$mode" = two ]; then echo '<style data-cc-tokens>'; cat "$tok"; echo '</style>'; fi
    if [ "$mode" = glued ]; then
      echo '<style>body { margin: 0; background: var(--color-bg); } p { color: var(--color-fg); }</style>'
    elif [ "$mode" != noclose ]; then
      echo '<style>'
      echo 'body { margin: 0; background: var(--color-bg); }'
      echo 'p { color: var(--color-fg); }'
      echo '.x { background: var(--color-bg); }'
      echo '</style>'
    fi
    echo '</head><body><p>x</p></body></html>'
  } > "$out"
}
# 1 — the observed defect: no block, only var(--…) uses.
materialize "$fixtures/undefined.txt" "$T/undef.html" "$T/undef.labels"
rc=$(run_scan "$T/undef.out" "$T/undef.html")
[ "$rc" = 1 ] && pass "tokens 1: 정의 없는 변수가 있으면 --tokens 없이도 종료 1" || fail "tokens 1: undefined.txt scan 종료 ${rc} (기대 1)"
lines_of token-undefined "$T/undef.out" > "$T/undef.hit"
got=$(tally "$T/undef.labels" "$T/undef.hit" U)
[ "$got" = "5 5" ] && pass "tokens 1: 정의 없는 이름을 처음 참조한 줄마다 token-undefined (5)" || fail "tokens 1: U 줄 (전체 적중) = ${got}, 기대 5 5"
got=$(tally "$T/undef.labels" "$T/undef.hit" D)
[ "$got" = "7 0" ] && pass "tokens 1: 정의된 이름·둘째 이후 참조·마크업 속성·setProperty 정의는 지적하지 않는다 (7)" || fail "tokens 1: D 줄 (전체 오탐) = ${got}, 기대 7 0"
tok_screen "$T/tk-none.html" "$TOK" none
rc=$(run_scan "$T/tk-none.out" "$T/tk-none.html")
got=$(line_set token-undefined "$T/tk-none.out")
[ "$rc:$got" = "1:4 5" ] && pass "tokens 1: 블록 없는 화면은 이름마다 한 건 (줄 4·5, 종료 1)" || fail "tokens 1: 블록 없는 화면 = ${rc}:${got} (기대 1:4 5)"
# 2 — the block filled from tokens.css.
tok_screen "$T/tk-one.html" "$TOK" one
rc=$(run_scan "$T/tk-one.out" "$T/tk-one.html" --tokens "$TOK")
rows=$(grep -cvE '^# ' "$T/tk-one.out" || true)
[ "$rc:$rows" = "0:0" ] && pass "tokens 2: 일치하는 블록을 담은 화면은 --tokens 로 발견 0, 종료 0" || fail "tokens 2: --tokens = ${rc}, 발견 ${rows}: $(grep -vE '^# ' "$T/tk-one.out" | head -n 3)"
rc=$(run_scan "$T/tk-one.bare" "$T/tk-one.html")
got=$(line_set token-color "$T/tk-one.bare")
[ "$rc:$got" = "1:5 6 7 13 14" ] && pass "tokens 2: --tokens 없으면 블록 줄이 token-color 로 지적된다" || fail "tokens 2: --tokens 없음 = ${rc}:${got} (기대 1:5 6 7 13 14)"
[ "$(rows_of token-undefined "$T/tk-one.bare")" = 0 ] && pass "tokens 2: 블록이 정의하므로 token-undefined 는 없다" || fail "tokens 2: 블록 있는 화면에 token-undefined"
# 3 — one byte changed in the block.
tok_screen "$T/tk-chg.html" "$TOK" changed
rc=$(run_scan "$T/tk-chg.out" "$T/tk-chg.html" --tokens "$TOK")
[ "$rc:$(line_set token-block "$T/tk-chg.out")" = "1:3" ] && pass "tokens 3: 한 바이트 다른 블록은 여는 줄에 token-block" || fail "tokens 3: token-block = ${rc}:$(line_set token-block "$T/tk-chg.out") (기대 1:3)"
[ "$(line_set token-color "$T/tk-chg.out")" = "5 6 7 13 14" ] && pass "tokens 3: 다른 블록의 줄은 면제되지 않는다" || fail "tokens 3: token-color = $(line_set token-color "$T/tk-chg.out")"
# 4 — two blocks, no block, an opening line with no closing line.
tok_screen "$T/tk-two.html" "$TOK" two
rc=$(run_scan "$T/tk-two.out" "$T/tk-two.html" --tokens "$TOK")
[ "$(rows_of token-block "$T/tk-two.out"):$(line_set token-block "$T/tk-two.out")" = "1:17" ] && pass "tokens 4: 블록 둘은 둘째 여는 줄에 token-block 한 건" || fail "tokens 4: 블록 둘 = $(line_set token-block "$T/tk-two.out") (기대 17)"
[ "$(line_set token-color "$T/tk-two.out")" = "5 6 7 13 14 19 20 21 27 28" ] && pass "tokens 4: 블록이 둘이면 어느 블록 줄도 면제되지 않는다" || fail "tokens 4: 블록 둘 token-color = $(line_set token-color "$T/tk-two.out")"
rc=$(run_scan "$T/tk-none.tok" "$T/tk-none.html" --tokens "$TOK")
[ "$(rows_of token-block "$T/tk-none.tok"):$(line_set token-block "$T/tk-none.tok")" = "1:1" ] && pass "tokens 4: 블록 없는 화면은 1행에 token-block 한 건" || fail "tokens 4: 블록 없음 = $(line_set token-block "$T/tk-none.tok") (기대 1)"
tok_screen "$T/tk-glued.html" "$TOK" glued
rc=$(run_scan "$T/tk-glued.out" "$T/tk-glued.html" --tokens "$TOK")
[ "$(rows_of token-block "$T/tk-glued.out"):$(line_set token-block "$T/tk-glued.out")" = "1:1" ] && pass "tokens 4: 닫는 줄 없는 여는 줄은 블록이 아니다 (1행에 token-block 한 건)" || fail "tokens 4: 붙은 닫는 태그 = $(line_set token-block "$T/tk-glued.out") (기대 1)"
# 5 — an outside reference in the tokens file stays a finding.
{ cat "$TOK"; echo ':root { --img-hero: url(https://cdn.example.com/a.png); }'; } > "$T/tok-url.css"
tok_screen "$T/tk-url.html" "$T/tok-url.css" one
rc=$(run_scan "$T/tk-url.out" "$T/tk-url.html" --tokens "$T/tok-url.css")
[ "$rc:$(rows_of token-block "$T/tk-url.out"):$(line_set external-ref "$T/tk-url.out")" = "1:0:16" ] && pass "tokens 5: 블록이 일치해도 토큰 파일의 url() 은 external-ref" || fail "tokens 5: = ${rc}:$(rows_of token-block "$T/tk-url.out"):$(line_set external-ref "$T/tk-url.out") (기대 1:0:16)"
# 6 — input errors are exit 2 with the reason.
{ cat "$TOK"; echo '/* </STYLE> */'; } > "$T/tok-bad.css"
rc=$(run_scan "$T/tk-bad.out" "$T/tk-one.html" --tokens "$T/tok-bad.css")
[ "$rc" = 2 ] && grep -qF '</style 를 담아' "$T/tk-bad.out.err" && pass "tokens 6: </style 를 담은 토큰 파일은 종료 2 와 사유" || fail "tokens 6: </style 토큰 파일 = ${rc} $(cat "$T/tk-bad.out.err")"
rc=$(run_scan "$T/tk-miss.out" "$T/tk-one.html" --tokens "$T/no-such-tokens.css")
[ "$rc" = 2 ] && grep -qF '토큰 파일이 없다' "$T/tk-miss.out.err" && pass "tokens 6: 없는 토큰 파일은 종료 2 와 사유" || fail "tokens 6: 없는 토큰 파일 = ${rc} $(cat "$T/tk-miss.out.err")"
tok_screen "$T/tk-open.html" "$TOK" noclose
rc=$(run_scan "$T/tk-open.out" "$T/tk-open.html" --tokens "$TOK")
[ "$rc" = 2 ] && grep -qF '<style> 이 닫히지 않았다' "$T/tk-open.out.err" && pass "tokens 6: 여는 줄 뒤에 </style 이 없는 화면은 종료 2 와 사유" || fail "tokens 6: 닫히지 않은 블록 = ${rc} $(cat "$T/tk-open.out.err")"
# 7 — setProperty defines; a fallback does not.
printf '%s\n' '<!doctype html>' '<style>.a { background: var(--x); }' '.b { color: var(--y, #fff); }' '</style>' \
  "<script>document.documentElement.style.setProperty('--x', v);</script>" > "$T/tk-js.html"
rc=$(run_scan "$T/tk-js.out" "$T/tk-js.html")
[ "$(line_set token-undefined "$T/tk-js.out")" = 3 ] && pass "tokens 7: setProperty 로 정한 이름은 지적하지 않고, 대체값 있는 정의 없는 이름은 지적한다" || fail "tokens 7: token-undefined = $(line_set token-undefined "$T/tk-js.out") (기대 3)"
grep -qE '^token-color [^ ]*:3 ' "$T/tk-js.out" && pass "tokens 7: 같은 줄의 대체값 리터럴은 token-color 로도 나온다" || fail "tokens 7: 3행 token-color 가 없다"
# 8 — the third header line.
grep -qxF "# 토큰 블록: $TOK 와 대조" "$T/tk-one.out" && pass "tokens 8: --tokens 가 있으면 대조한 토큰 파일을 머리에 적는다" || fail "tokens 8: 머리 셋째 줄 = $(sed -n 3p "$T/tk-one.out")"
grep -qxF '# 토큰 블록: 대조 안 함 (--tokens 없음)' "$T/tk-none.out" && pass "tokens 8: --tokens 가 없으면 대조 안 함을 머리에 적는다" || fail "tokens 8: 머리 셋째 줄 = $(sed -n 3p "$T/tk-none.out")"
[ "$(sed -n 3p "$T/tk-none.out")" = '# 토큰 블록: 대조 안 함 (--tokens 없음)' ] && pass "tokens 8: 토큰 블록 줄은 머리 셋째 줄이다" || fail "tokens 8: 셋째 줄이 토큰 블록 줄이 아니다"

# --- scan fonts ---------------------------------------------------------------
FONTS="$repo_root/plugins/cc-cmds/orchestrator/visual-fonts.py"
grep '^serif-display ' "$SEED" > "$T/serif.bans"
# A screen and a design system without fonts: the whole output, byte for byte.
printf '%s\n' ':root { --font-title: "Gowun Batang", serif; --color-ink: #123456; }' > "$T/fb.css"
printf '%s\n' '<!doctype html>' '<html><head>' '<style data-cc-tokens>' "$(cat "$T/fb.css")" '</style>' '<style>' \
  '.a { font-family: Georgia, serif; }' '.b { font: 700 16px/1.4 "Gowun Batang", serif; color: #654321; }' \
  '.c { color: var(--nope); }' '</style>' '</head><body><p style="font-family: serif">가</p></body></html>' > "$T/fb.html"
rc=$(run_scan "$T/fb.out" "$T/fb.html" --bans "$T/serif.bans" --tokens "$T/fb.css")
cat > "$T/fb.want" <<EOF
# 검사 밖: 계산된 색(스크립트가 실행 중에 값을 이어 만드는 색)은 이 검사가 보지 못한다
# 금지 해제: 없음
# 토큰 블록: $T/fb.css 와 대조
serif-display $T/fb.html:7 .a { font-family: Georgia, serif; }
serif-display $T/fb.html:8 .b { font: 700 16px/1.4 "Gowun Batang", serif; color: #654321; }
token-color $T/fb.html:8 .b { font: 700 16px/1.4 "Gowun Batang", serif; color: #654321; }
token-undefined $T/fb.html:9 .c { color: var(--nope); }
serif-display $T/fb.html:11 </head><body><p style="font-family: serif">가</p></body></html>
EOF
[ "$rc" = 1 ] && cmp -s "$T/fb.out" "$T/fb.want" && pass "fonts: 글꼴이 없는 화면의 출력은 정해 둔 바이트 그대로다" \
  || fail "fonts: 글꼴 없는 화면 = ${rc} $(diff "$T/fb.want" "$T/fb.out" | sed -n '1,5p')"

# A design system that carries one font file and chose a serif and a mono family.
mkdir -p "$T/fs/fonts"
printf 'wOF2QUJDREVG' > "$T/fs/fonts/gb.woff2"
fsha=$(shasum -a 256 "$T/fs/fonts/gb.woff2" | awk '{print $1}')
fchoice() { printf '{"family":"%s","kind":"%s","weight":"%s","style":"normal","source":"google"}' "$1" "$2" "$3"; }
printf '{"version":1,"choices":[%s,%s,%s,%s],"fonts":[{"family":"Gowun Batang","weight":"400","style":"normal","file":"fonts/gb.woff2","sha256":"%s","source":"google","license":"OFL"}],"missing":[]}\n' \
  "$(fchoice 'Gowun Batang' 세리프 400)" "$(fchoice 'Gowun Batang' 세리프 700)" "$(fchoice 'JetBrains Mono' 고정폭 400)" "$(fchoice Pretendard 산세리프 400)" "$fsha" > "$T/fs/fonts.json"
python3 "$FONTS" css "$T/fs" > "$T/fs.body"
FTOK="$T/fs/tokens.css"
{ cat "$T/fb.css"; echo "/* cc-fonts sha256=$(shasum -a 256 "$T/fs.body" | awk '{print $1}') */"; } > "$FTOK"
mkdir -p "$T/fn"; cat "$T/fb.css" > "$T/fn/tokens.css"; echo '/* 글꼴 없음 */' >> "$T/fn/tokens.css"
printf '%s\n' '@font-face{font-family:Georgia;src:url(data:font/woff2;base64,QUJDREVGR0hJ) format("woff2")}' > "$T/fs.other"
b64=$(base64 < "$T/fs/fonts/gb.woff2" | tr -d '\n')
grep -qF "$b64" "$T/fs.body" && pass "fonts: 픽스처의 글꼴 블록은 base64 를 담는다" || fail "fonts: 픽스처 블록에 base64 가 없다"
# font_screen <out> <tokens file> <font block bodies, comma-separated, or -> <line>...
# The token block is lines 3-6, the first font block lines 7-9, and the lines
# given start on line 10 (line 7 with no font block).
font_screen() {
  local out=$1 tok=$2 bodies=$3 b
  shift 3
  {
    printf '%s\n' '<!doctype html>' '<html><head>' '<style data-cc-tokens>'
    cat "$tok"
    echo '</style>'
    if [ "$bodies" != - ]; then
      for b in $(printf '%s' "$bodies" | tr ',' ' '); do echo '<style data-cc-fonts>'; cat "$b"; echo '</style>'; done
    fi
    [ $# -eq 0 ] || printf '%s\n' "$@"
    echo '</head><body><p>가</p></body></html>'
  } > "$out"
}
# font_case <name> <tokens file> <bodies> <want rc> <want font-block lines>
font_case() {
  font_screen "$T/fc.html" "$2" "$3"
  rc=$(run_scan "$T/fc.out" "$T/fc.html" --tokens "$2")
  local got; got=$(line_set font-block "$T/fc.out")
  [ "$rc:$got:$(rows_of font-block "$T/fc.out")" = "$4:$5:$([ -z "$5" ] && echo 0 || echo 1)" ] && pass "fonts: $1" \
    || fail "fonts: $1 = ${rc}:${got} (기대 $4:$5) $(grep -vE '^# ' "$T/fc.out" | head -n 3; cat "$T/fc.out.err")"
}
font_case "지문과 같은 블록은 발견이 없다" "$FTOK" "$T/fs.body" 0 ""
if grep -qF 'data:font' "$T/fc.out"; then fail "fonts: 같은 블록의 본문이 출력에 있다"; else pass "fonts: 같은 블록의 본문은 출력에 없다"; fi
font_case "지문이 있는데 블록이 없으면 1행" "$FTOK" - 1 1
font_case "지문과 다른 블록은 여는 줄" "$FTOK" "$T/fs.other" 1 7
font_case "지문이 없는데 블록이 있으면 여는 줄" "$T/fn/tokens.css" "$T/fs.body" 1 7
font_case "지문도 블록도 없으면 발견이 없다" "$T/fn/tokens.css" - 0 ""
font_case "블록 둘은 둘째 여는 줄" "$FTOK" "$T/fs.body,$T/fs.body" 1 10
font_case "지문이 없어도 블록 둘은 둘째 여는 줄" "$T/fn/tokens.css" "$T/fs.body,$T/fs.body" 1 10
font_screen "$T/fc.html" "$FTOK" "$T/fs.body"
rc=$(run_scan "$T/fc.out" "$T/fc.html")
[ "$(rows_of font-block "$T/fc.out")" = 0 ] && ! grep -qE '^# 글꼴:' "$T/fc.out" && pass "fonts: --tokens 없는 scan 은 font-block 도 글꼴 머리도 내지 않는다" || fail "fonts: --tokens 없는 scan = $(cat "$T/fc.out")"
# A finding inside a differing block names the declaration without the bytes.
font_screen "$T/fc.html" "$FTOK" "$T/fs.other"
rc=$(run_scan "$T/fc.out" "$T/fc.html" --bans "$T/serif.bans" --tokens "$FTOK")
[ "$(line_set serif-display "$T/fc.out")" = 8 ] && ! grep -qF 'QUJDREVG' "$T/fc.out" && pass "fonts: 다른 블록의 선언은 계속 지적하고 출력에 base64 가 없다" \
  || fail "fonts: 다른 블록의 지적 = $(grep -vE '^# ' "$T/fc.out")"

# The two bans let the chosen families through and nothing else.
printf '%s\n' 'mono-label | 마크업 | 고정폭 라벨 | font(-family)?[[:space:]]*:[^;}]*(Menlo|Courier|monospace)' > "$T/mono.bans"
cat "$T/serif.bans" "$T/mono.bans" > "$T/both.bans"
font_screen "$T/fk.html" "$FTOK" "$T/fs.body" '<style>' \
  '.a { font-family: "Gowun Batang", serif; }' \
  '.b { font-family: serif; }' \
  '.c { font-family: "Gowun Batang", Georgia, serif; }' \
  '.d { font-family: "Gowun Batang", serif; } .e { font-family: serif; }' \
  '.f { font: 700 16px/1.4 "gowun batang", serif; }' \
  '.g { font-family: "Gowun Batang Pro", serif; }' \
  '.h { font-family: "Gowun Batang", serif !important; }' \
  '.i { font-family: "JetBrains Mono", monospace; }' \
  '.j { font-family: monospace; }' \
  '.k { font-family: "JetBrains Mono", Menlo, monospace; }' \
  '.l { font-family: "JetBrains Mono", serif; }' '</style>' \
  "<p style=\"font-family: 'Gowun Batang', serif\">가</p>" \
  "<p style=\"font-family: 'Gowun Batang', serif\">가</p><p style=\"font-family: serif\">나</p>"
rc=$(run_scan "$T/fk.out" "$T/fk.html" --bans "$T/both.bans" --tokens "$FTOK")
got=$(line_set serif-display "$T/fk.out")
[ "$got" = "12 13 14 16 21 24" ] && pass "fonts: 고른 세리프만 통과한다 (다른 이름·총칭만·섞인 선언·접두가 같은 이름은 지적)" || fail "fonts: serif-display 줄 = ${got} (기대 12 13 14 16 21 24)"
got=$(line_set mono-label "$T/fk.out")
[ "$got" = "19 20" ] && pass "fonts: 고른 고정폭만 통과한다" || fail "fonts: mono-label 줄 = ${got} (기대 19 20)"
[ "$(grep -E '^# ' "$T/fk.out" | tail -n 1)" = '# 글꼴: Gowun Batang(세리프), JetBrains Mono(고정폭), Pretendard(산세리프)' ] \
  && [ "$(sed -n 3p "$T/fk.out")" = "# 토큰 블록: $FTOK 와 대조" ] \
  && pass "fonts: 고른 글꼴을 머리의 끝에 한 번씩 적는다" || fail "fonts: 머리 = $(grep -E '^# ' "$T/fk.out")"
rc=$(run_scan "$T/fk.bare" "$T/fk.html" --bans "$T/both.bans")
got="$(line_set serif-display "$T/fk.bare")/$(line_set mono-label "$T/fk.bare")"
[ "$got" = "11 12 13 14 15 16 17 21 23 24/18 19 20" ] && ! grep -qE '^# 글꼴:' "$T/fk.bare" && pass "fonts: --tokens 없는 scan 은 고른 글꼴도 지적한다" \
  || fail "fonts: --tokens 없는 scan 줄 = ${got}"

# A screen that cannot be parsed is named by its own path; a broken record stops.
font_screen "$T/fp.html" "$FTOK" "$T/fs.body" '<style>' '.a { color: var(--color-ink); }'
rc=$(run_scan "$T/fp.out" "$T/fp.html" --tokens "$FTOK")
[ "$rc" = 2 ] && grep -qF "$T/fp.html" "$T/fp.out.err" && pass "fonts: 읽지 못한 화면은 제 경로로 알린다" || fail "fonts: 읽지 못한 화면 = ${rc} $(cat "$T/fp.out.err")"
mkdir -p "$T/fx"; cp "$FTOK" "$T/fx/tokens.css"; echo '{broken' > "$T/fx/fonts.json"
rc=$(run_scan "$T/fx.out" "$T/fk.html" --tokens "$T/fx/tokens.css")
[ "$rc" = 2 ] && grep -qF '고른 글꼴을 읽을 수 없다' "$T/fx.out.err" && pass "fonts: 깨진 fonts.json 은 종료 2 와 사유" || fail "fonts: 깨진 fonts.json = ${rc} $(cat "$T/fx.out.err")"
rc=0; got=$(bash "$CHECK" size "$T/fk.html" 2>&1) || rc=$?
[ "$rc" = 0 ] && pass "fonts: 글꼴 블록이 있는 화면의 size 는 종료 0" || fail "fonts: size = ${rc} ${got}"

# --- scan leak ----------------------------------------------------------------
materialize "$fixtures/leak.txt" "$T/leak.html" "$T/leak.labels"
rc=$(run_scan "$T/leak.out" "$T/leak.html")
[ "$rc" = 1 ] && pass "문자열 안의 /* 뒤에도 발견이 있어 종료 1" || fail "leak scan 종료 ${rc} (기대 1)"
lines_of token-color "$T/leak.out" > "$T/leak.color"
lines_of external-ref "$T/leak.out" > "$T/leak.ref"
got=$(tally "$T/leak.labels" "$T/leak.color" V)
[ "$got" = "18 18" ] && pass "문자열·중첩 템플릿·정규식·붙여 쓴 줄 주석 안의 /* 와 </script>, 따옴표 없는 속성값의 아포스트로피, 다음 줄로 넘어간 여는 태그 속성, 이름이 다른 태그와 닫는 태그 뒤의 색이 모두 잡힌다 (18)" \
  || fail "leak V 줄 (전체 적중) = ${got}, 기대 18 18"
[ ! -s "$T/leak.out.err" ] && pass "leak scan 의 stderr 는 비어 있다" \
  || fail "leak scan stderr: $(head -n 1 "$T/leak.out.err")"
got=$(tally "$T/leak.labels" "$T/leak.ref" R)
[ "$got" = "5 5" ] && pass "닫는 태그·정규식·중첩 템플릿 뒤와 다음 줄로 넘어간 여는 태그 속성 뒤의 외부 참조가 모두 잡힌다 (5)" \
  || fail "leak R 줄 (전체 적중) = ${got}, 기대 5 5"
# eof_case <name> <expected stderr reason> <screen lines...> — scan and size
# both refuse a screen whose parse ends open, with exit 2 and the reason.
eof_case() {
  local name=$1 why=$2 rc
  shift 2
  printf '%s\n' "$@" > "$T/eof.html"
  rc=$(run_scan "$T/eof.out" "$T/eof.html")
  if [ "$rc" = 2 ] && grep -qF "파싱을 잃었다 — ${why}" "$T/eof.out.err"; then
    pass "scan: ${name} 은 종료 2 와 이유"
  else
    fail "scan: ${name} 종료 ${rc} (기대 2, 이유 '${why}')"
  fi
  rc=0; bash "$CHECK" size "$T/eof.html" >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && pass "size: ${name} 은 종료 2" || fail "size: ${name} 종료 ${rc} (기대 2)"
}
eof_case "열린 CSS 주석" "CSS 주석이 닫히지 않았다" '<style>.a { color: red; } /* open' '<p style="color: #fff">x</p>'
eof_case "열린 스크립트 주석" "스크립트 주석이 닫히지 않았다" '<script>var a = 1; /* open' 'var b = "#fff";'
eof_case "닫히지 않은 <script>" "<script> 가 닫히지 않았다" '<script>var a = 1;' 'var b = "#fff";'
eof_case "닫히지 않은 <style>" "<style> 이 닫히지 않았다" '<style>.a { color: #fff; }'
eof_case "열린 HTML 주석" "HTML 주석이 닫히지 않았다" '<p>a</p>' '<!-- open' '<p style="color: #fff">x</p>'
eof_case "열린 템플릿 문자열" "스크립트 템플릿 문자열이 닫히지 않았다" '<script>var t = `open' 'var b = "#fff";'
eof_case "열린 템플릿 치환" "스크립트 템플릿 문자열이 닫히지 않았다" '<script>var t = `a ${f({k: 1})' 'var b = "#fff";'
eof_case "</script> 앞에서 열린 템플릿 문자열" "스크립트 템플릿 문자열이 </script> 앞에서 닫히지 않았다" '<script>var t = `open' '</script>' '<p style="color: #fff">x</p>'
eof_case "닫히지 않은 태그" "태그가 닫히지 않았다" '<p>a</p>' '<img src="https://cdn.example.com/a.png'
eof_case "</script> 앞에서 열린 스크립트 주석" "스크립트 주석이 </script> 앞에서 닫히지 않았다" '<script>var a = 1; /* open' '</script>' '<p style="color: #fff">x</p>'
eof_case "</style> 앞에서 열린 CSS 주석" "CSS 주석이 </style> 앞에서 닫히지 않았다" '<style>.a { color: red; } /* open' '</style>' '<p style="color: #fff">x</p>'
eof_case "닫는 따옴표 앞에서 열린 style 속성 주석" "style 속성의 CSS 주석이 닫히지 않았다" '<p style="color: red; /* open">x</p>' '<p style="color: #fff">y</p>'
# A quote inside an unquoted attribute value is text: the screen is scanned,
# not refused, and the finding on the next line is kept.
printf '%s\n' "<p title=don't>hi</p>" '<p style="color: #fff">x</p>' > "$T/unq.html"
rc=$(run_scan "$T/unq.out" "$T/unq.html")
if [ "$rc" = 1 ] && [ ! -s "$T/unq.out.err" ] && [ "$(lines_of token-color "$T/unq.out")" = 2 ]; then
  pass "따옴표 없는 속성값의 아포스트로피는 텍스트다 (종료 1, 다음 줄 발견)"
else
  fail "따옴표 없는 속성값의 아포스트로피 scan 종료 ${rc} (기대 1, 빈 stderr, 2행 발견)"
fi

# --- scan hangul --------------------------------------------------------------
# Hangul in a script string or comment, a CSS string or comment, a style
# attribute and body text is parsed, not refused, under a UTF-8 locale — the
# locale where a byte-wise awk cuts a character in half.
utf8=$(locale -a 2>/dev/null | grep -ixE 'en_US\.utf-?8|c\.utf-?8' | sed -n '1p' || true)
if [ -z "$utf8" ]; then
  fail "UTF-8 로캘이 없어 한글 화면을 잴 수 없다"
else
  materialize "$fixtures/hangul.txt" "$T/hangul.html" "$T/hangul.labels"
  rc=0; LANG="$utf8" LC_ALL="$utf8" bash "$CHECK" scan "$T/hangul.html" > "$T/hangul.out" 2> "$T/hangul.out.err" || rc=$?
  if [ "$rc" = 1 ] && [ ! -s "$T/hangul.out.err" ]; then
    pass "한글 화면 scan 은 종료 1 이고 stderr 가 비어 있다 (${utf8})"
  else
    fail "한글 화면 scan 종료 ${rc} (기대 1, 빈 stderr): $(head -n 1 "$T/hangul.out.err")"
  fi
  lines_of token-color "$T/hangul.out" > "$T/hangul.color"
  lines_of external-ref "$T/hangul.out" > "$T/hangul.ref"
  got=$(tally "$T/hangul.labels" "$T/hangul.color" V)
  [ "$got" = "5 5" ] && pass "한글 문자열·주석 뒤의 색이 모두 잡힌다 (5)" || fail "hangul V 줄 (전체 적중) = ${got}, 기대 5 5"
  got=$(tally "$T/hangul.labels" "$T/hangul.ref" R)
  [ "$got" = "1 1" ] && pass "한글 주석 뒤의 스크립트 외부 참조가 잡힌다" || fail "hangul R 줄 (전체 적중) = ${got}, 기대 1 1"
  grep -qF '본문의 한글 문장' "$T/hangul.html" && ! grep -q '본문의' "$T/hangul.out" \
    && pass "한글 본문 문장은 발견이 아니다" || fail "한글 본문 문장이 발견으로 잡혔다"
  grep -qE "^token-color [^ ]*:15 <p style=\"content:'안내'; color: red\">한글</p>$" "$T/hangul.out" \
    && pass "발견 줄의 한글 문면이 바이트 그대로 보존된다" || fail "발견 줄의 한글 문면이 원문과 다르다"
  rc=0; got=$(LANG="$utf8" LC_ALL="$utf8" bash "$CHECK" size "$T/hangul.html" 2> "$T/hangul.size.err") || rc=$?
  [ "$rc:$got" = "0:5" ] && [ ! -s "$T/hangul.size.err" ] && pass "한글 화면 size 는 종료 0 (5)" \
    || fail "한글 화면 size = ${rc}:${got} (기대 0:5): $(head -n 1 "$T/hangul.size.err")"
fi

# --- size ---------------------------------------------------------------------
printf '%s\n' '<!doctype html>' '<html><body>' '<!-- <div><div><div> -->' '<div><p>a</p><p>b</p></div>' \
  '<script>if (a<b) { x = "<span>"; }</script>' '</body></html>' > "$T/size.html"
got=$(bash "$CHECK" size "$T/size.html")
[ "$got" = 6 ] && pass "size 는 주석·스크립트 밖의 시작 태그 수 (6)" || fail "size = ${got}, 기대 6"

# --- scan dc-skeleton ---------------------------------------------------------
# The good skeleton below is clean under every other rule (no literal colour or
# spacing, its one custom property defined), so a finding is dc-skeleton's own.
printf '%s\n' '<!doctype html>' '<html lang="ko">' '<head>' '<meta charset="utf-8">' \
  '<style data-cc-tokens>' ':root { --w: bold; }' '</style>' '<script src="./support.js"></script>' \
  '<style>' 'p { font-weight: var(--w); }' '</style>' '</head>' '<body>' '<x-dc>' '<p>안녕</p>' \
  '</x-dc>' '<script type="text/x-dc" data-dc-script>' 'class Component extends DCLogic {}' \
  '</script>' '</body>' '</html>' > "$T/dc.html"
# dc_with <out> <n=text>… — the good skeleton with line n replaced by text.
dc_with() {
  local out=$1 i=0 line e
  shift
  : > "$out"
  while IFS= read -r line || [ -n "$line" ]; do
    i=$((i + 1))
    for e in "$@"; do [ "${e%%=*}" = "$i" ] && line=${e#*=}; done
    printf '%s\n' "$line" >> "$out"
  done < "$T/dc.html"
}
dc_case() { # <label> <want lines, space-separated, empty for none> <edits...>
  local label=$1 want=$2 rc got wrc=0
  shift 2
  [ -z "$want" ] || wrc=1
  dc_with "$T/dcv.html" "$@"
  rc=$(run_scan "$T/dcv.out" "$T/dcv.html" --form DC)
  got=$(lines_of dc-skeleton "$T/dcv.out" | tr '\n' ' ' | sed 's/ $//')
  [ "$rc:$got" = "$wrc:$want" ] && pass "dc-skeleton: ${label}" \
    || fail "dc-skeleton ${label} = ${rc}:${got} (기대 ${wrc}:${want}): $(grep -v '^# ' "$T/dcv.out" | head -n 3 | tr '\n' ' ')"
}
dc_case "온전한 골격은 발견 없음 (종료 0)" ""
dc_case "작은따옴표 src 도 런타임 호출" "" "8=<script src='./support.js'></script>"
dc_case "여러 줄에 걸친 블록 여는 태그" "" '17=<script' '18=type="text/x-dc" data-dc-script>class Component extends DCLogic {}'
dc_case "</x-dc> 와 블록이 한 줄" "" '16=</x-dc><script type="text/x-dc" data-dc-script>class Component extends DCLogic {}</script>' '17=' '18=' '19='
dc_case "support.js 호출 없음은 줄 1" "1" '8='
dc_case "support.js 호출이 </head> 뒤면 </head> 줄" "12" '8=' '13=<body><script src="./support.js"></script>'
dc_case "support.js 호출 둘이면 둘째 줄" "8" '4=<script src="./support.js"></script>'
dc_case "</head> 가 없으면 줄 1" "1" '12='
dc_case "<x-dc> 가 없으면 줄 1" "1" '14=' '16='
dc_case "<x-dc> 둘이면 둘째 여는 줄과 둘째 닫는 줄" "15 16" '15=<x-dc><p>안녕</p></x-dc>'
dc_case "닫는 태그가 앞이면 닫는 줄" "14" '14=</x-dc>' '16=<x-dc>'
dc_case "블록이 없으면 줄 1" "1" '17=<script>'
dc_case "블록 둘이면 둘째 줄" "19" '19=</script><script type="text/x-dc" data-dc-script>class Component extends DCLogic {}</script>'
dc_case "블록이 </x-dc> 앞이면 블록 줄" "15" '15=<script type="text/x-dc" data-dc-script>class Component extends DCLogic {}</script>' '17=<script>' '18=var a = 1;'
dc_case "블록에 extends DCLogic 이 없으면 줄 1" "1" '18=class Component {}'
dc_case "data-dc-script 없는 text/x-dc 는 블록이 아니다" "1" '17=<script type="text/x-dc">'
for bad in '<p>{{name}}</p>' '<li sc-for="i in xs">a</li>' '<p sc-if="x">a</p>' '<x-import name="card"></x-import>' '<div data-props="{}">a</div>'; do
  dc_case "<x-dc> 안의 ${bad} 는 그 줄" "15" "15=${bad}"
done
dc_case "</x-dc> 만 없어도 줄 1" "1" '16='
dc_case "<x-dc> 안 인라인 스크립트의 {{ 는 그 줄" "15" '15=<script>var t = "{{x}}";</script>'
dc_case "<x-dc> 밖의 data-props 는 보지 않는다" "" '13=<body data-props="x">'
dc_case "값 없는 sc-if 속성은 그 줄" "15" '15=<p sc-if>a</p>'
dc_case "여러 줄 여는 태그의 둘째 줄 sc-for 는 태그 이름 줄" "14" '14=<x-dc><p' '15=sc-for="i in xs">a</p>'
dc_case "닫는 </x-import> 만 있어도 그 줄" "15" '15=</x-import>'
dc_case "<x-dc> 여는 태그 자신의 data-props 속성은 그 줄" "14" '14=<x-dc data-props="{}">'
dc_case "따옴표 없는 값 안의 = 뒤 sc-if 속성은 그 줄" "15" '15=<p title=a=b sc-if>a</p>'
dc_case "x-import 를 접두로만 담은 태그 이름은 발견 없음" "" '15=<x-importer>a</x-importer>'
for ok in '<p class="desc-form">a</p>' '<style>.desc-format { font-weight: var(--w); }</style>' \
  '<div data-props-count="2">a</div>' '<script>var e = document.querySelector(".desc-form");</script>' \
  '<p title="sc-if sc-for data-props">a</p>' '<p title=sc-if>a</p>'; do
  dc_case "<x-dc> 안의 ${ok} 는 금지어가 이름의 일부·값일 뿐이라 발견 없음" "" "15=${ok}"
done
dc_with "$T/dcv.html" '8=' '15=<p>{{name}}</p>'
rc=$(run_scan "$T/dcv.out" "$T/dcv.html")
[ "$rc" = 0 ] && ! grep -q '^dc-skeleton' "$T/dcv.out" && pass "--form 없으면 골격이 어긋난 화면에도 dc-skeleton 을 내지 않는다" || fail "--form 없음 어긋난 화면 = ${rc}: $(cat "$T/dcv.out")"
dc_with "$T/dcv.html" '15=<div data-props="{}">a</div>'
rc=$(run_scan "$T/dcv.out" "$T/dcv.html" --form DC)
grep -qE "^dc-skeleton $T/dcv.html:15 <div data-props=\"\\{\\}\">a</div>\$" "$T/dcv.out" \
  && pass "dc-skeleton 발견 줄은 '<규칙 id> <파일>:<줄> <문면>' 꼴" || fail "dc-skeleton 발견 줄 꼴 = $(grep '^dc-skeleton' "$T/dcv.out")"
printf '%s\n' '<!doctype html>' '<html><head>' '<style data-cc-tokens>' ':root { --w: bold; }' '</style>' \
  '</head><body><p style="font-weight: var(--w)">a</p></body></html>' > "$T/plain.html"
rc=$(run_scan "$T/plain.out" "$T/plain.html")
[ "$rc" = 0 ] && ! grep -q '^dc-skeleton' "$T/plain.out" && pass "--form 없으면 dc-skeleton 을 돌리지 않는다" || fail "--form 없음 = ${rc}: $(cat "$T/plain.out")"
rc=$(run_scan "$T/plain.out" "$T/plain.html" --form 일반)
[ "$rc" = 0 ] && ! grep -q '^dc-skeleton' "$T/plain.out" && pass "--form 일반 도 dc-skeleton 을 돌리지 않는다" || fail "--form 일반 = ${rc}: $(cat "$T/plain.out")"
rc=$(run_scan "$T/plain.out" "$T/plain.html" --form DC)
[ "$rc:$(lines_of dc-skeleton "$T/plain.out" | tr '\n' ' ')" = "1:1 " ] && pass "--form DC 의 일반 화면은 줄 1 의 dc-skeleton" || fail "일반 화면 --form DC = ${rc}: $(cat "$T/plain.out")"
for badform in dc 'DC ' ''; do
  rc=$(run_scan "$T/plain.out" "$T/plain.html" --form "$badform")
  [ "$rc" = 2 ] && pass "--form 「${badform}」 는 사용법 오류 (종료 2)" || fail "--form 「${badform}」 종료 ${rc} (기대 2)"
done
rc=$(run_scan "$T/plain.out" "$T/plain.html" --form)
[ "$rc" = 2 ] && pass "--form 값이 없으면 사용법 오류 (종료 2)" || fail "--form 값 없음 종료 ${rc} (기대 2)"

# --- form text ----------------------------------------------------------------
SKU="$repo_root/plugins/cc-cmds/skills/visual-unattended/SKILL.md"
SKP="$repo_root/plugins/cc-cmds/skills/visual-publish-unattended/SKILL.md"
grep -qF '**화면 형식**: DC | 일반' "$REFS" && pass "sidecar.md 필드 틀에 **화면 형식** 줄" || fail "sidecar.md 필드 틀에 **화면 형식**: DC | 일반 이 없다"
awk '/^### 사이드카 예시/ { on = 1 } on && /^\*\*화면 형식\*\*: DC$/ { f = 1 } END { exit !f }' "$REFS" \
  && pass "sidecar.md 예시에 **화면 형식**: DC" || fail "sidecar.md 예시에 **화면 형식**: DC 가 없다"
for sk in "$SKU" "$SKP"; do
  n=$(grep -cF 'visual-check.sh scan <' "$sk" || true)
  m=$(grep -F 'visual-check.sh scan <' "$sk" | grep -cF -- '--form <' || true)
  [ "$n" -ge 1 ] && [ "$n" = "$m" ] && pass "$(basename "$(dirname "$sk")"): scan 호출 꼴 ${n}곳 모두 --form" \
    || fail "$(basename "$(dirname "$sk")"): scan 호출 꼴 ${n}곳 가운데 --form ${m}곳"
done
n=$(grep -cF 'visual-check.sh approval-rescan <' "$SKP" || true)
m=$(grep -F 'visual-check.sh approval-rescan <' "$SKP" | grep -cF -- '--form <' || true)
[ "$n" -ge 1 ] && [ "$n" = "$m" ] && pass "visual-publish-unattended: approval-rescan 호출 꼴 ${n}곳 모두 --form" \
  || fail "visual-publish-unattended: approval-rescan 호출 꼴 ${n}곳 가운데 --form ${m}곳"
n=$(grep -cF '`token-undefined`' "$SKP" || true)
m=$(grep -F '`token-undefined`' "$SKP" | grep -cF '`dc-skeleton`' || true)
[ "$n" -ge 4 ] && [ "$n" = "$m" ] && pass "visual-publish-unattended: 승인 차단 집합 ${n}곳 모두 dc-skeleton" \
  || fail "visual-publish-unattended: token-undefined ${n}곳 가운데 dc-skeleton ${m}곳"
# The read rule lives in `system --form` alone: both skills call it, route its
# mismatch line to an existing halt site, and no prose reads the field itself.
CTR="$repo_root/plugins/cc-cmds/skills/visual/references/contract.md"
has_text() { # <file> <label> <literal>
  grep -qF -- "$3" "$1" && pass "$2" || fail "$2 — 「$3」 가 없다"
}
has_text "$SKU" "visual-unattended: system --form 을 부른다" 'visual-check.sh system <document> --form'
has_text "$SKP" "visual-publish-unattended: system --form 을 부른다" 'visual-check.sh system <document> --form'
has_text "$SKU" "visual-unattended: output-present 의 형식 어긋남 경우 행" '| `output-present` | `형식 어긋남` |'
has_text "$SKU" "visual-unattended: 형식 어긋남은 output-present 로 정지" 'halt at `output-present` (`경우=형식 어긋남`)'
has_text "$SKU" "visual-unattended: 그 밖의 끝은 tool-load 로 정지" 'any other end (a usage error or a read failure, exit 2) → make no screen, write no sidecar and halt at `tool-load`'
n=$(grep -F '| `tool-load` |' "$SKU" | grep -cF 'system <문서> --form' || true)
[ "$n" = 1 ] && pass "visual-unattended: tool-load 조건 칸에 system --form" || fail "visual-unattended: tool-load 조건 칸에 system --form 이 없다"
n=$(grep -F '| `전제-불일치` |' "$SKP" | grep -F 'system <문서> --form' | grep -cF '형식 어긋남 ' || true)
[ "$n" = 1 ] && pass "visual-publish-unattended: 전제-불일치 조건 칸에 형식 어긋남" || fail "visual-publish-unattended: 전제-불일치 조건 칸에 형식 어긋남이 없다"
has_text "$SKP" "visual-publish-unattended: 형식을 읽지 못하면 scan 없이 전제-불일치" 'run no `scan` and halt at `전제-불일치`'
has_text "$SKP" "visual-publish-unattended: 다른 scan 자리도 같은 --form 값" 'takes this call form, `--form` included'
n=$(grep -F '`처음부터 다시 생성`(화면은' "$SKP" | grep -cF 'system <문서> --form' || true)
[ "$n" = 1 ] && pass "visual-publish-unattended: Step 2a 4 행이 system --form 값을 쓴다" || fail "visual-publish-unattended: Step 2a 4 행에 system --form 이 없다"
has_text "$REFS" "sidecar.md: 읽기 규칙의 코드는 system --form 하나" '이 읽기 규칙을 코드로 가진 것은 `visual-check.sh system <설계 문서> --form` 하나'
n=$(grep -cF 'visual-check.sh system <설계 문서> --form` 이 낸 값을 `--form` 으로 넘기' "$CTR" || true)
[ "$n" = 2 ] && pass "contract.md: scan --form 두 자리가 system --form 값" || fail "contract.md: system --form 값을 넘기는 자리 ${n}곳 (기대 2)"
for f in "$SKU" "$SKP" "$CTR"; do
  if grep -qF -e 'anything else `일반`' -e '의 읽기 규칙)을 `--form`' -e '읽기 규칙으로 읽은 형식' "$f"; then
    fail "$(basename "$(dirname "$f")")/$(basename "$f"): 형식을 스스로 읽는 문면이 남았다"
  else
    pass "$(basename "$(dirname "$f")")/$(basename "$f"): 형식을 스스로 읽는 문면이 없다"
  fi
done

# --- intent text --------------------------------------------------------------
# What a model reads, not code, carries these rules, so their wording is pinned.
SKV="$repo_root/plugins/cc-cmds/skills/visual/SKILL.md"
PSC="$repo_root/plugins/cc-cmds/skills/_common/pipeline-sidecar.md"
APS="$repo_root/plugins/cc-cmds/skills/autopilot/SKILL.md"
APB="$repo_root/plugins/cc-cmds/skills/autopilot/references/boundaries.md"
awk '/^\*\*톤\*\*: / { t = NR } /^\*\*특징\*\*: <한 줄> \| 저자 제안$/ && NR == t + 1 { f = 1 } END { exit !f }' "$PSC" \
  && pass "pipeline-sidecar.md: 시각 방향의 톤 다음에 특징 줄" || fail "pipeline-sidecar.md: 톤 다음에 **특징**: <한 줄> | 저자 제안 이 없다"
awk '/^### 의도한 표현$/ { i = NR } /^### Recraft 자리$/ && i { f = 1 } END { exit !f }' "$PSC" \
  && pass "pipeline-sidecar.md: Recraft 자리 앞에 의도한 표현 블록" || fail "pipeline-sidecar.md: ### Recraft 자리 앞에 ### 의도한 표현 이 없다"
has_text "$PSC" "pipeline-sidecar.md: 두 자리의 부재 기본값" 'A record without the line or the block reads as'
has_text "$REFS" "sidecar.md: 두 자리의 부재 기본값" '두 자리가 없는 기록은 특징 `저자 제안`, 의도한 표현 `없음` 으로 읽는다'
has_text "$APS" "autopilot: 말하지 않은 id 를 적지 않는다" 'Write no id the person did not speak of'
has_text "$APS" "autopilot: 옮긴 결과를 확인 문항에서 보인다" "Show the mapping — the person's words, the id, the reason — in the confirming question"
has_text "$APB" "boundaries.md: 의도한 표현 블록의 자리" '`### 의도한 표현` sub-block, before `### Recraft 자리`'
has_text "$REFS" "sidecar.md: system.md 틀에 특징 줄" '**특징**: <한 줄> — 사람|저자 제안'
has_text "$REFS" "sidecar.md: system.md 틀에 의도 표현 줄" '**의도 표현**: <id> — <이유> — 사람|저자 제안'
has_text "$CTR" "contract.md: 겉모습은 특징에서 고른다" '**겉모습은 `system.md` 의 `**특징**` 에서 고른다.**'
has_text "$CTR" "contract.md: 특징 축의 두 등급" '특징에 어긋나면 `주요`, 특징이 화면에 드러나지 않으면 `사소` 다'
has_text "$CTR" "contract.md: 특징 줄이 없으면 판정하지 않는다" '`**특징**` 줄이 없으면 특징은 판정하지 않는다'
has_text "$CTR" "contract.md: 표시가 없으면 결함이다" '표시가 없으면 결함이다'
has_text "$CTR" "contract.md: 후보의 성격 표시" '후보의 설명은 `[표현] ` 이나 `[결함] ` 으로 시작한다'
grep -qE '^ *특징 제안$' "$CTR" && pass "contract.md: 특징 제안 봉투의 첫 줄" || fail "contract.md: 특징 제안 봉투의 첫 줄이 없다"
has_text "$CTR" "contract.md: 제안의 거절 조건" '부모는 표현이 아닌 id(결함, 목록에 없음)의 줄, 특징과의 관계를 적지 않은 줄, 3줄을 넘는 줄을 거절하고 보고한다'
has_text "$CTR" "contract.md: 화면이 있으면 제안을 거절한다" '이 문서의 화면이 하나라도 이미 있으면 제안 전체를 거절하고 보고한다'
has_text "$CTR" "contract.md: 다른 봉투는 특징·의도 줄을 담을 수 없다" '화면 저자, 다듬기 저자, 검토자의 봉투는 이 줄을 담을 수 없다'
for sk in "$SKV" "$SKU"; do
  name=$(basename "$(dirname "$sk")")
  has_text "$sk" "${name}: 화면 전에 특징과 의도를 정한다" 'Before any screen is made, settle the `**특징**` and `**의도 표현**` lines'
  has_text "$sk" "${name}: 이 문서의 화면이 있으면 묻지 않는다" 'When this document already has a screen'
  has_text "$sk" "${name}: 저자 제안의 봉투" '`특징 제안` envelope (`contract.md` §6)'
done
has_text "$SKP" "visual-publish-unattended: 화면이 없을 때만 제안을 바꾼다" 'The author may change the feature proposal only while this document has no screen'
n=$(grep -E '^- \*\*`(시각|디자인-시스템)-판정`\*\* carries' "$SKP" | grep -cF '`**특징**` and `**의도 표현**` lines of system.md verbatim with their sources (`특징: 없음`' || true)
[ "$n" = 2 ] && pass "visual-publish-unattended: 두 판정의 질문 문면에 특징과 의도" || fail "visual-publish-unattended: 특징과 의도를 싣는 판정 기록 ${n}곳 (기대 2)"
n=$(grep -E '^- \*\*`(시각|디자인-시스템)-판정`\*\* carries' "$SKP" | grep -cF 'each as a list item (`- **특징**: …`, `- **의도 표현**: …`)' || true)
[ "$n" = 2 ] && pass "visual-publish-unattended: 두 판정의 특징과 의도 줄은 목록 항목" || fail "visual-publish-unattended: 특징과 의도 줄을 목록 항목으로 싣는 판정 기록 ${n}곳 (기대 2)"
# A design system revision makes the tokens again and may publish nothing; a
# screen revision leaves the tokens alone and still publishes a new version.
same_tokens='with no new version when the tokens come back the same'
n=$(grep -E '^- \*\*`디자인-시스템-판정`\*\* carries' "$SKP" | grep -cF "$same_tokens" || true)
[ "$n" = 1 ] && pass "visual-publish-unattended: 디자인 시스템 수정 요청은 토큰이 같으면 새 버전이 없다고 말한다" || fail "visual-publish-unattended: 디자인-시스템-판정 에 토큰이 같을 때의 문구가 없다"
n=$(grep -E '^- \*\*`시각-판정`\*\* carries' "$SKP" | grep -F 'publishes a new version on the same URL and asks again' | grep -vcF "$same_tokens" || true)
[ "$n" = 1 ] && pass "visual-publish-unattended: 화면 수정 요청은 새 버전을 토큰에 걸지 않는다" || fail "visual-publish-unattended: 시각-판정 의 수정 요청이 새 버전을 토큰에 건다"
# The question a person sees is cut at a line in the bare field form, so the
# list-item form is run through the reader: what follows the two lines stays.
halt_question() { # <prefix of the two lines> — the question the seat shows
  {
    printf '%s\n' '**스킬**: visual-publish-unattended' '**스텝**: 시각-판정' '**질문 문면**: 화면을 승인할지 고르세요.'
    printf '%s%s\n' "$1" '**특징**: 넓은 여백과 큰 숫자 — 저자 제안' "$1" '**의도 표현**: pill-button — 특징의 둥근 형태 — 사람'
    printf '%s\n' '캔버스: https://example.com/canvas' '**선택지**:' '- `승인` — 승인합니다' '- `거부` — 거부합니다' '<!-- /cc-pipeline-halt v1 -->'
  } > "$T/halt-question.md"
  bash "$repo_root/plugins/cc-cmds/orchestrator/halt-question.sh" render --record "$T/halt-question.md" | jq -r '.question, (.options | length)'
}
got=$(halt_question '- ')
case "$got" in
  *'**특징**: 넓은 여백과 큰 숫자 — 저자 제안'*'**의도 표현**: pill-button'*'https://example.com/canvas'*$'\n'2)
    pass "halt-question.sh: 목록 항목인 특징과 의도 뒤의 URL 이 질문에 남고 선택지는 둘" ;;
  *) fail "halt-question.sh: 목록 항목인 특징과 의도 뒤가 질문에서 잘렸다: $got" ;;
esac
got=$(halt_question '')
case "$got" in
  *'https://example.com/canvas'*) fail "halt-question.sh: 필드 줄 꼴 뒤가 남아 위 사례가 잘림을 가리지 못한다: $got" ;;
  '화면을 승인할지 고르세요.'*) pass "halt-question.sh: 필드 줄 꼴은 질문을 끝낸다" ;;
  *) fail "halt-question.sh: 필드 줄 꼴 앞의 질문이 남지 않았다: $got" ;;
esac
has_text "$SKP" "visual-publish-unattended: 바뀐 줄의 전후 문면도 목록 항목" 'as list items (`- 전: …`, `- 후: …`), never at a line head in the bare `**…**:` field form'
has_text "$SKP" "visual-publish-unattended: 같은 값 판정은 토큰과 제안을 함께 본다" '**The same value returned** is judged on the tokens and the accepted proposal together'
has_text "$SKP" "visual-publish-unattended: 토큰이 같고 제안만 바뀌면 그 줄만 쓴다" 'publish nothing, write those system.md lines alone in one same-directory atomic replace'
n=$(grep -E '^\| 8 \| ' "$SKP" | grep -cF '받아들인 `특징 제안` 이 system.md 의 줄을 바꿀 때는 발행 없이 그 줄만 쓰고 정지' || true)
[ "$n" = 1 ] && pass "visual-publish-unattended: Step 2a 8 행이 제안만 바뀐 경우를 싣는다" || fail "visual-publish-unattended: Step 2a 8 행에 제안만 바뀐 경우가 없다"
has_text "$SKV" "visual: 구현 승인에 특징과 의도를 보인다" 'show the `**특징**` and `**의도 표현**` lines of `system.md` verbatim'
for sk in "$SKV" "$SKP"; do
  has_text "$sk" "$(basename "$(dirname "$sk")"): 표시 없는 후보의 성격 문면" '성격: 표시 없음 — 결함으로 다룸'
done

# --- approval -----------------------------------------------------------------
R="$T/repo"
mkdir -p "$R/docs/visual" "$R/docs/visual-system"
(cd "$R" && git init -q && git config user.email t@example.com && git config user.name t)
printf '%s\n' '# 설계' > "$R/docs/feature.md"
printf '%s\n' '<!doctype html><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
printf '%s\n' '<!doctype html><p>list</p>' > "$R/docs/visual/docs-feature.list.html"
printf '%s\n' '/* runtime */' > "$R/docs/visual/support.js"
printf '%s\n' ':root { --c: #000; }' > "$R/docs/visual-system/tokens.css"
DOC="$R/docs/feature.md"
SC="$R/docs/visual/docs-feature.md"
write_sidecar() { # <state> <approval line or ->
  {
    echo "# 시각 디자인 연결 — docs/feature.md"
    echo "<!-- cc-visual v1; writer=visual|visual-unattended; reader=implement,implement-unattended; owner-doc=docs/feature.md; origin-worktree=$R; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: $1"
    [ "$2" = - ] || echo "$2"
    echo
    echo "### 화면 list"
    echo "**대상 경로**: src/list.html"
    echo
    echo "### 화면 home"
    echo "**대상 경로**: src/home.html"
  } > "$SC"
}
approval() { local rc=0; bash "$CHECK" approval "$DOC" > "$T/ap.out" 2>&1 || rc=$?; echo "$rc $(head -n 1 "$T/ap.out")"; }

got=$(approval)
case "$got" in "1 승인 없음 — 사이드카 없음"*) pass "approval: 사이드카 없음" ;; *) fail "approval 사이드카 없음 = ${got}" ;; esac
write_sidecar '검토 통과' -
got=$(approval)
case "$got" in "1 승인 없음 — 상태가 발행됨이 아니다"*) pass "approval: 상태가 발행됨 아님" ;; *) fail "approval 상태 = ${got}" ;; esac
write_sidecar 발행됨 -
got=$(approval)
[ "$got" = "1 승인 없음 — 화면 home 의 화면 승인 줄 없음" ] && pass "approval: 승인 줄 없음" || fail "approval 승인 줄 없음 = ${got}"

bash "$CHECK" bundle "$DOC" --lines > "$T/bundle.txt"
{
  printf 'home %s\n' "$(shasum -a 256 "$R/docs/visual/docs-feature.home.html" | awk '{print $1}')"
  printf 'list %s\n' "$(shasum -a 256 "$R/docs/visual/docs-feature.list.html" | awk '{print $1}')"
  printf 'runtime (부르지 않음)\n'
  printf 'tokens %s\n' "$(shasum -a 256 "$R/docs/visual-system/tokens.css" | awk '{print $1}')"
} > "$T/bundle.want"
cmp -s "$T/bundle.txt" "$T/bundle.want" && pass "bundle --lines 는 화면 id 순 줄과 runtime·tokens 줄 (런타임을 부르지 않는 문서는 runtime (부르지 않음))" || fail "bundle --lines 문면이 기대와 다르다: $(cat "$T/bundle.txt")"
B=$(bash "$CHECK" bundle "$DOC")
[ "$B" = "$(shasum -a 256 < "$T/bundle.want" | awk '{print $1}')" ] && pass "bundle 은 묶음 문면의 sha256" || fail "bundle 다이제스트가 문면의 sha256 이 아니다"
BANSHA=$(shasum -a 256 "$SEED" | awk '{print $1}')
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${B} — 금지 목록 ${BANSHA} — 기계 검사 수용 token-space, pill-button"
got=$(approval)
[ "$got" = "0 승인 유효 ${B:0:12}" ] && pass "approval: 유효" || fail "approval 유효 = ${got}"
[ "$(wc -l < "$T/ap.out" | tr -d ' ')" = "1" ] && pass "approval: 출처 꼬리 없는 줄은 한 줄만 찍는다" || fail "approval 꼬리 없음 출력 = $(cat "$T/ap.out")"
# The provenance tail ` — 사람 답 <file name>`: a valid line keeps its first
# line and prints the record's name on a second.
APL="**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${B} — 금지 목록 ${BANSHA} — 기계 검사 수용 없음"
write_sidecar 발행됨 "${APL} — 사람 답 S2P#3.md"
got=$(approval)
[ "$got" = "0 승인 유효 ${B:0:12}" ] && pass "approval: 출처 꼬리 달린 줄도 유효" || fail "approval 꼬리 유효 = ${got}"
[ "$(sed -n 2p "$T/ap.out")" = "출처 사람 답 S2P#3.md" ] && pass "approval: 꼬리가 있으면 둘째 줄에 출처 사람 답" || fail "approval 둘째 줄 = $(sed -n 2p "$T/ap.out")"
for badtail in ' — 사람 답 S2P #3.md' ' — 사람 답 halt/S2P#3.md' ' — 사람 답 S2P#3' ' — 사람 답 '; do
  write_sidecar 발행됨 "${APL}${badtail}"
  got=$(approval)
  case "$got" in "1 승인 무효 — 구현 승인 줄의 형식이 틀렸다"*) pass "approval: 잘못된 꼬리 「${badtail}」 는 형식 무효" ;; *) fail "approval 잘못된 꼬리 「${badtail}」 = ${got}" ;; esac
done
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${B} — 금지 목록 ${BANSHA} — 기계 검사 수용 token-space, pill-button"
printf '%s\n' '<!doctype html><p>home!</p>' > "$R/docs/visual/docs-feature.home.html"
got=$(approval)
case "$got" in "1 승인 무효 — 입력 묶음이 달라졌다"*) pass "approval: 화면 한 바이트가 바뀌면 다이제스트 불일치" ;; *) fail "approval 다이제스트 불일치 = ${got}" ;; esac
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${B} — 금지 목록 ${BANSHA}"
got=$(approval)
case "$got" in "1 승인 무효 — 구현 승인 줄의 형식이 틀렸다"*) pass "approval: 형식이 틀린 줄은 무효" ;; *) fail "approval 형식 = ${got}" ;; esac

# --- approval: the `**문서 반영**` line ----------------------------------------
# Read only after the six checks pass: no line, `불요` and `완료` keep the
# approval valid, `대기` and `실패` hold it, and a repeated, misplaced or
# malformed line voids it — each value with and without the provenance tail.
printf '%s\n' '<!doctype html><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
SHA64=$(printf 'x' | shasum -a 256 | awk '{print $1}')
refl_case() { # <label> <want: "rc first line"> <lines under the approval line>
  write_sidecar 발행됨 "$(printf '%s\n%s' "$APL" "$3")"
  got=$(approval)
  [ "$got" = "$2" ] && pass "approval 문서 반영: $1" || fail "approval 문서 반영 $1 = ${got} (기대 $2)"
}
VALID="0 승인 유효 ${B:0:12}"
write_sidecar 발행됨 "$APL"
got=$(approval)
[ "$got" = "$VALID" ] && pass "approval 문서 반영: 줄이 없으면 기존대로 유효" || fail "approval 문서 반영 줄 없음 = ${got}"
refl_case "불요" "$VALID" "**문서 반영**: 불요"
refl_case "불요 + 꼬리" "$VALID" "**문서 반영**: 불요 — 사람 답 S2P#3.md"
refl_case "완료" "$VALID" "**문서 반영**: 완료 — 문서 sha256 ${SHA64}"
refl_case "완료 + 꼬리" "$VALID" "**문서 반영**: 완료 — 문서 sha256 ${SHA64} — 사람 답 S2P#3.md"
refl_case "대기" "1 승인 보류 — 설계 문서 반영 대기" "**문서 반영**: 대기 — 어긋남 2건"
refl_case "대기 + 꼬리" "1 승인 보류 — 설계 문서 반영 대기" "**문서 반영**: 대기 — 어긋남 2건 — 사람 답 S2P#3.md"
refl_case "실패" "1 승인 보류 — 설계 문서 반영 실패 — 다른 구속 결정과 충돌" "**문서 반영**: 실패 — 다른 구속 결정과 충돌"
refl_case "실패 + 꼬리" "1 승인 보류 — 설계 문서 반영 실패 — 다른 구속 결정과 충돌" "**문서 반영**: 실패 — 다른 구속 결정과 충돌 — 사람 답 S2P#3.md"
BADFORM="1 승인 무효 — 문서 반영 줄 형식 오류"
refl_case "두 줄은 형식 오류" "$BADFORM" "$(printf '%s\n%s' '**문서 반영**: 불요' '**문서 반영**: 불요')"
refl_case "승인 줄 바로 아래가 아니면 형식 오류" "$BADFORM" "$(printf '%s\n%s' '' '**문서 반영**: 불요')"
refl_case "모르는 값은 형식 오류" "$BADFORM" "**문서 반영**: 보류 — 사람 답 S2P#3.md"
refl_case "완료의 해시가 64 hex 가 아니면 형식 오류" "$BADFORM" "**문서 반영**: 완료 — 문서 sha256 abc"
refl_case "대기의 건수가 없으면 형식 오류" "$BADFORM" "**문서 반영**: 대기 — 어긋남 건"
refl_case "꼬리의 파일 이름에 경로가 있으면 형식 오류" "$BADFORM" "**문서 반영**: 불요 — 사람 답 halt/S2P#3.md"
refl_case "실패 사유가 꼬리를 담으면 형식 오류" "$BADFORM" "**문서 반영**: 실패 — 충돌 — 사람 답 S2P#2.md — 사람 답 S2P#3.md"
refl_case "실패 사유가 비면 형식 오류" "$BADFORM" "**문서 반영**: 실패 — "
printf '%s\n' '<!doctype html><p>home!</p>' > "$R/docs/visual/docs-feature.home.html"
refl_case "기존 검사가 먼저 — 묶음이 다르면 반영 줄보다 묶음 불일치" "1 승인 무효 — 입력 묶음이 달라졌다 (줄 ${B:0:12}, 지금 $(bash "$CHECK" bundle "$DOC" | cut -c1-12))" "**문서 반영**: 대기 — 어긋남 1건"
printf '%s\n' '<!doctype html><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
# The `**화면 형식**` line is outside the input bundle: adding it moves neither
# the bundle nor the approval verdict.
write_sidecar 발행됨 "$(printf '%s\n%s' '**화면 형식**: DC' "$APL")"
[ "$(bash "$CHECK" bundle "$DOC")" = "$B" ] && pass "**화면 형식** 줄은 입력 묶음을 바꾸지 않는다" || fail "**화면 형식** 줄이 입력 묶음을 바꿨다"
got=$(approval)
[ "$got" = "$VALID" ] && pass "approval: **화면 형식** 줄이 있어도 승인 유효" || fail "approval **화면 형식** = ${got}"

# --- approval: the runtime line follows whether the document calls it --------
# A document none of whose screens holds `support.js` keeps its approval when
# only the runtime changes; a document whose screen calls `./support.js` loses
# it. A line written under the older definition (a runtime line in every
# bundle) is measured again for a non-calling document with the candidates
# `(없음)`, the current runtime and each 64-hex line of `support.history`.
RTJS="$R/docs/visual/support.js"
HIST="$R/docs/visual/support.history"
rt_sha() { shasum -a 256 "$RTJS" | awk '{print $1}'; }
write_sidecar 발행됨 "$APL"
printf '%s\n' '/* runtime v2 */' > "$RTJS"
got=$(approval)
[ "$got" = "$VALID" ] && pass "approval 런타임: 부르지 않는 문서는 support.js 만 바뀌면 승인 유효" || fail "approval 런타임 부르지 않음 = ${got}"
printf '%s\n' '<!doctype html><script src="./support.js"></script><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
bash "$CHECK" bundle "$DOC" --lines > "$T/bundle.calls"
[ "$(sed -n 3p "$T/bundle.calls")" = "runtime $(rt_sha)" ] && pass "bundle --lines: 부르는 문서의 runtime 줄은 support.js sha256" || fail "bundle 부르는 문서 runtime 줄 = $(sed -n 3p "$T/bundle.calls")"
BC=$(bash "$CHECK" bundle "$DOC")
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${BC} — 금지 목록 ${BANSHA} — 기계 검사 수용 없음"
got=$(approval)
[ "$got" = "0 승인 유효 ${BC:0:12}" ] && pass "approval 런타임: 부르는 문서도 런타임이 그대로면 유효" || fail "approval 런타임 부르는 문서 유효 = ${got}"
V2=$(rt_sha)
printf '%s\n' '/* runtime v3 */' > "$RTJS"
got=$(approval)
case "$got" in "1 승인 무효 — 입력 묶음이 달라졌다"*) pass "approval 런타임: 부르는 문서는 support.js 가 바뀌면 승인 무효" ;; *) fail "approval 런타임 부르는 문서 무효 = ${got}" ;; esac
# The line's own runtime value in the history would match under the older
# definition; a calling document is never measured that way.
printf '%s\n' "$V2" > "$HIST"
got=$(approval)
case "$got" in "1 승인 무효 — 입력 묶음이 달라졌다"*) pass "approval 런타임: 부르는 문서는 이력에 값이 있어도 다시 재지 않는다" ;; *) fail "approval 런타임 부르는 문서 이력 = ${got}" ;; esac
printf '%s\n' '<!doctype html><!-- SUPPORT.JS 언급 --><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
[ "$(bash "$CHECK" bundle "$DOC" --lines | sed -n 3p)" = "runtime $(rt_sha)" ] && pass "bundle: support.js 판정은 대소문자를 가리지 않는 바이트 검사" || fail "bundle 대소문자 판정 = $(bash "$CHECK" bundle "$DOC" --lines | sed -n 3p)"
# A DC skeleton screen calls the runtime: its bundle carries the runtime line,
# so replacing support.js voids its approval as for any calling screen.
cp "$T/dc.html" "$R/docs/visual/docs-feature.home.html"
[ "$(bash "$CHECK" bundle "$DOC" --lines | sed -n 3p)" = "runtime $(rt_sha)" ] && pass "bundle: DC 골격 화면은 런타임을 부르는 문서" || fail "bundle DC 골격 runtime 줄 = $(bash "$CHECK" bundle "$DOC" --lines | sed -n 3p)"
BDC=$(bash "$CHECK" bundle "$DOC")
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${BDC} — 금지 목록 ${BANSHA} — 기계 검사 수용 없음"
printf '%s\n' '/* runtime v4 */' > "$RTJS"
got=$(approval)
case "$got" in "1 승인 무효 — 입력 묶음이 달라졌다"*) pass "approval: DC 골격 화면은 support.js 가 바뀌면 승인 무효" ;; *) fail "approval DC 골격 런타임 = ${got}" ;; esac
printf '%s\n' '/* runtime v3 */' > "$RTJS"
write_sidecar 발행됨 "$APL"
printf '%s\n' '<!doctype html><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
rm -f "$HIST"
# The older definition: the same screen and tokens lines with `runtime <value>`.
legacy_bundle() { # <runtime value>
  {
    printf 'home %s\n' "$(shasum -a 256 "$R/docs/visual/docs-feature.home.html" | awk '{print $1}')"
    printf 'list %s\n' "$(shasum -a 256 "$R/docs/visual/docs-feature.list.html" | awk '{print $1}')"
    printf 'runtime %s\n' "$1"
    printf 'tokens %s\n' "$(shasum -a 256 "$R/docs/visual-system/tokens.css" | awk '{print $1}')"
  } | shasum -a 256 | awk '{print $1}'
}
OLDRT=$(printf '/* runtime v1 */\n' | shasum -a 256 | awk '{print $1}')
LEG=$(legacy_bundle "$OLDRT")
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${LEG} — 금지 목록 ${BANSHA} — 기계 검사 수용 없음"
got=$(approval)
case "$got" in "1 승인 무효 — 입력 묶음이 달라졌다 (줄 ${LEG:0:12}, 지금 ${B:0:12})") pass "approval 옛 정의: 교체 전 값이 이력에 없으면 무효 (지금 값은 새 정의)" ;; *) fail "approval 옛 정의 이력 없음 = ${got}" ;; esac
printf '%s\n' 'not a hash' "$(printf '%s' "$OLDRT" | tr 'a-f' 'A-F')" " ${OLDRT}" > "$HIST"
got=$(approval)
case "$got" in "1 승인 무효 — 입력 묶음이 달라졌다"*) pass "approval 옛 정의: 64자리 소문자 16진수가 아닌 이력 줄은 건너뛴다" ;; *) fail "approval 옛 정의 이력 형식 = ${got}" ;; esac
printf '%s\n' "$OLDRT" >> "$HIST"
got=$(approval)
[ "$got" = "0 승인 유효 ${LEG:0:12}" ] && pass "approval 옛 정의: 교체 전 값이 이력에 있으면 승인 유효 (줄 값의 앞 12자)" || fail "approval 옛 정의 이력 있음 = ${got}"
rm -f "$HIST"
LEGNOW=$(legacy_bundle "$(rt_sha)")
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${LEGNOW} — 금지 목록 ${BANSHA} — 기계 검사 수용 없음"
got=$(approval)
[ "$got" = "0 승인 유효 ${LEGNOW:0:12}" ] && pass "approval 옛 정의: 지금 support.js 값도 후보" || fail "approval 옛 정의 지금 값 = ${got}"
LEGNONE=$(legacy_bundle '(없음)')
write_sidecar 발행됨 "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${LEGNONE} — 금지 목록 ${BANSHA} — 기계 검사 수용 없음"
got=$(approval)
[ "$got" = "0 승인 유효 ${LEGNONE:0:12}" ] && pass "approval 옛 정의: (없음) 도 후보" || fail "approval 옛 정의 (없음) = ${got}"
printf '%s\n' '/* runtime */' > "$RTJS"

# --- runtime-users --------------------------------------------------------------
# The other documents whose screens call the runtime, each with the first line
# of its approval verdict and the runs that lean on it: the `## 인가` blocks of
# the grant records whose `owner-doc=` equals the key, without a `done` file.
ru_sidecar() { # <slug> <owner> <screen body>
  {
    echo "# 시각 디자인 연결 — $2"
    echo "<!-- cc-visual v1; writer=visual; reader=implement; owner-doc=$2; origin-worktree=$R; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: 발행됨"
    echo
    echo "### 화면 home"
  } > "$R/docs/visual/$1.md"
  printf '%s\n' "$3" > "$R/docs/visual/$1.home.html"
}
ru() { local rc=0 out; out=$(XDG_STATE_HOME="$T/xdg" bash "$CHECK" runtime-users "$@" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
write_sidecar 발행됨 "$APL"
got=$(ru "$DOC")
[ "$got" = "0 런타임 사용 문서 0" ] && pass "runtime-users: 부르는 다른 문서가 없으면 0" || fail "runtime-users 0 = ${got}"
printf '%s\n' '# c' > "$R/docs/c.md"
ru_sidecar docs-c docs/c.md '<!doctype html><script src="./support.js"></script>'
ru_sidecar docs-d docs/d.md '<!doctype html><p>d</p>'
ru_sidecar docs-b docs/b.md '<!doctype html><script src="./Support.JS"></script>'
# This document's own screen calls the runtime too; it is never listed.
printf '%s\n' '<!doctype html><script src="./support.js"></script>' > "$R/docs/visual/docs-feature.home.html"
mkdir -p "$R/docs/pipeline-grant" "$T/xdg/cc-cmds/run/R1" "$T/xdg/cc-cmds/run/R2"
: > "$T/xdg/cc-cmds/run/R1/done"
for g in R1 R2 R3; do
  owner=docs/c.md
  [ "$g" != R3 ] || owner=Users/x/docs/c.md
  printf '# 인가\n<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=%s; NOT a design doc -->\n\n## 인가 %s\n' "$owner" "$g" > "$R/docs/pipeline-grant/$g.md"
done
printf '# 인가\n<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=docs/c.md; NOT a design doc -->\n\n## 인가 R0\n' > "$R/docs/pipeline-grant/R0.md"
got=$(ru "$DOC")
[ "$got" = "0 런타임 사용 문서 2
docs/b.md — 승인 없음 — 설계 문서가 없다 — 기대는 런 없음
docs/c.md — 승인 없음 — 화면 home 의 화면 승인 줄 없음 — 기대는 런 R0, R2" ] && pass "runtime-users: 부르는 문서만 키 순으로, 승인 판정 첫 줄과 done 없는 런 (owner-doc 바이트 일치만)" || fail "runtime-users = ${got}"
ru_sidecar 'docs-x,y' 'docs/x,y.md' '<!doctype html><script src="./support.js"></script>'
got=$(ru "$DOC")
case "$got" in "1 런타임 사용 문서 판독 불가 — "*) pass "runtime-users: 쉼표를 담는 문서 키는 목록을 모르는 것으로 종료 1" ;; *) fail "runtime-users 모호한 키 = ${got}" ;; esac
rm -f "$R/docs/visual/docs-x,y.md" "$R/docs/visual/docs-x,y.home.html"
ru_sidecar 'docs-x — y' 'docs/x — y.md' '<!doctype html><script src="./support.js"></script>'
got=$(ru "$DOC")
case "$got" in "1 런타임 사용 문서 판독 불가 — "*) pass "runtime-users: 「 — 」 를 담는 문서 키도 종료 1" ;; *) fail "runtime-users 대시 키 = ${got}" ;; esac
rm -f "$R/docs/visual/docs-x — y.md" "$R/docs/visual/docs-x — y.home.html"
printf '%s\n' '# none' > "$R/docs/none.md"
got=$(ru "$R/docs/none.md")
case "$got" in "1 런타임 사용 문서 없음 — 사이드카 없음"*) pass "runtime-users: 이 문서의 사이드카가 없으면 종료 1" ;; *) fail "runtime-users 사이드카 없음 = ${got}" ;; esac
rm -rf "$R/docs/pipeline-grant" "$R/docs/none.md" "$R/docs/c.md"
rm -f "$R/docs/visual/docs-b.md" "$R/docs/visual/docs-b.home.html" "$R/docs/visual/docs-c.md" "$R/docs/visual/docs-c.home.html" "$R/docs/visual/docs-d.md" "$R/docs/visual/docs-d.home.html"
printf '%s\n' '<!doctype html><p>home</p>' > "$R/docs/visual/docs-feature.home.html"

# --- runtime-repin ------------------------------------------------------------
# The two pieces a `시각-판정` record carries, and the judgment that an approval
# answer differing only in the runtime may go on: the record's screen bundle,
# scan and drift pieces equal what is measured now, and no other document's
# approval is voided by replacing the runtime. Only `**관측 상세**` is read.
rp() { local rc=0 out; out=$(XDG_STATE_HOME="$T/xdg" bash "$CHECK" runtime-repin "$@" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
rp_piece() { XDG_STATE_HOME="$T/xdg" bash "$CHECK" runtime-repin "$DOC" --scan "$T/rp.scan" | sed -nE "s/^$1=//p"; }
rp_record() { # <screen bundle piece> <scan piece> <drift piece>
  {
    echo "# 시각-판정"
    echo "**스텝**: 시각-판정"
    echo "**질문 문면**: 화면 묶음 sha256=${SHA64} · 기계 검사 sha256=${SHA64}"
    echo "**관측 상세**: 설계 문서 어긋남=$3"
    echo "화면 묶음 sha256=$1 / 기계 검사 sha256=$2"
    echo "**선택지**:"
    echo '- `승인` — 승인한다'
  } > "$T/rp.rec"
}
{ write_sidecar 발행됨 "$APL"; { echo; echo "### 설계 문서 어긋남"; echo "없음"; } >> "$SC"; }
printf '%s\n' '<!doctype html><script src="./support.js"></script><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
printf '%s\n' 'token-space docs/visual/docs-feature.home.html:1 margin: 3px' > "$T/rp.scan"
got=$(rp "$DOC" --scan "$T/rp.scan")
want_screens=$(bash "$CHECK" bundle "$DOC" --lines | grep -v '^runtime ' | shasum -a 256 | awk '{print $1}')
want_scan=$(shasum -a 256 "$T/rp.scan" | awk '{print $1}')
[ "$got" = "0 화면 묶음 sha256=${want_screens}
기계 검사 sha256=${want_scan}" ] && pass "runtime-repin: 조각 모드는 runtime 줄을 뺀 묶음과 scan 파일의 sha256 두 줄" || fail "runtime-repin 조각 = ${got}"
printf '%s\n' '/* runtime repin */' > "$RTJS"
[ "$(rp "$DOC" --scan "$T/rp.scan")" = "$got" ] && pass "runtime-repin: support.js 만 바꾸면 두 조각은 그대로" || fail "runtime-repin 조각이 런타임을 따라 움직였다"
printf '%s' "$(cat "$T/rp.scan")" > "$T/rp.scan.nonl"
if cmp -s "$T/rp.scan" "$T/rp.scan.nonl"; then
  fail "runtime-repin: 마지막 줄바꿈을 뺀 사본이 원본과 같은 바이트다 (아래가 공허하다)"
else
  [ "$(rp "$DOC" --scan "$T/rp.scan.nonl")" = "$got" ] && pass "runtime-repin: 마지막 줄바꿈만 빠진 scan 사본은 원본과 같은 두 조각" || fail "runtime-repin 줄바꿈 없는 사본 = $(rp "$DOC" --scan "$T/rp.scan.nonl")"
fi
rm -f "$T/rp.scan.nonl"
printf '%s\n' '/* runtime */' > "$RTJS"
RPS=$(rp_piece '화면 묶음 sha256'); RPC=$(rp_piece '기계 검사 sha256')
RPD=$(bash "$CHECK" drift "$DOC" | sed 's/^어긋남 //')
rp_record "$RPS" "$RPC" "$RPD"
printf '%s\n' '# c' > "$R/docs/c.md"
ru_sidecar docs-c docs/c.md '<!doctype html><script src="./support.js"></script>'
printf '%s\n' '/* runtime repin */' > "$RTJS"
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")
[ "$got" = "0 재고정 가능 — 런타임만 다르다" ] && pass "runtime-repin: 화면·검사·어긋남이 같고 부르는 다른 문서가 승인 없이만 있으면 support.js 가 바뀌어도 재고정 가능" || fail "runtime-repin 재고정 = ${got}"
printf '%s\n' '/* runtime */' > "$RTJS"
BCC=$(bash "$CHECK" bundle "$R/docs/c.md")
ru_sidecar docs-c docs/c.md '<!doctype html><script src="./support.js"></script>'
{ sed -n '1,3p' "$R/docs/visual/docs-c.md"; echo "**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 ${BCC} — 금지 목록 ${BANSHA} — 기계 검사 수용 없음"; sed '1,3d' "$R/docs/visual/docs-c.md"; } > "$T/rp.c" && mv "$T/rp.c" "$R/docs/visual/docs-c.md"
case "$(bash "$CHECK" approval "$R/docs/c.md" | sed -n 1p)" in '승인 유효'*) pass "runtime-repin: 픽스처의 다른 문서 승인이 유효로 읽힌다 (아래가 공허하지 않다)" ;; *) fail "runtime-repin 다른 문서 승인 = $(bash "$CHECK" approval "$R/docs/c.md")" ;; esac
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")
[ "$got" = "1 다시 묻기 — 런타임 무효 대상 docs/c.md" ] && pass "runtime-repin: 부르는 다른 문서가 승인 유효면 무효 대상을 들어 다시 묻기" || fail "runtime-repin 무효 대상 = ${got}"
ru_sidecar docs-c docs/c.md '<!doctype html><script src="./support.js"></script>'
ru_sidecar 'docs-x,y' 'docs/x,y.md' '<!doctype html><script src="./support.js"></script>'
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")
case "$got" in "1 다시 묻기 — 런타임 무효 대상 판독 불가 — 런타임 사용 문서 판독 불가 — "*) pass "runtime-repin: runtime-users 가 종료 1 이면 판독 불가로 다시 묻기" ;; *) fail "runtime-repin 판독 불가 = ${got}" ;; esac
rm -f "$R/docs/visual/docs-x,y.md" "$R/docs/visual/docs-x,y.home.html"
printf '%s\n' '<!doctype html><script src="./support.js"></script><p>home!</p>' > "$R/docs/visual/docs-feature.home.html"
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")
[ "$got" = "1 다시 묻기 — 화면이 다르다" ] && pass "runtime-repin: 화면 파일 한 바이트가 바뀌면 화면이 다르다" || fail "runtime-repin 화면 = ${got}"
printf '%s\n' '<!doctype html><script src="./support.js"></script><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
printf '%s\n' ':root { --c: #111; }' > "$R/docs/visual-system/tokens.css"
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")
[ "$got" = "1 다시 묻기 — 화면이 다르다" ] && pass "runtime-repin: tokens.css 가 바뀌어도 화면이 다르다" || fail "runtime-repin tokens = ${got}"
printf '%s\n' ':root { --c: #000; }' > "$R/docs/visual-system/tokens.css"
printf '%s\n' 'token-space docs/visual/docs-feature.home.html:1 margin: 4px' > "$T/rp.scan2"
got=$(rp "$DOC" --scan "$T/rp.scan2" --record "$T/rp.rec")
[ "$got" = "1 다시 묻기 — 기계 검사 결과가 다르다" ] && pass "runtime-repin: scan 파일이 다르면 기계 검사 결과가 다르다" || fail "runtime-repin 검사 = ${got}"
RPDOC=$(cat "$DOC")
printf '# 설계\n\n## 합의된 아키텍처\n\n### 흐름\n\n첫 화면.\n' > "$DOC"
{ write_sidecar 발행됨 "$APL"; { echo; echo "### 설계 문서 어긋남"; echo '- home · 흐름 · 「(없음)」 → 「새 문장」'; } >> "$SC"; }
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")
[ "$got" = "1 다시 묻기 — 어긋남 목록이 다르다" ] && pass "runtime-repin: 어긋남 블록이 달라지면 어긋남 목록이 다르다" || fail "runtime-repin 어긋남 = ${got}"
printf '%s\n' "$RPDOC" > "$DOC"
{ write_sidecar 발행됨 "$APL"; { echo; echo "### 설계 문서 어긋남"; echo "없음"; } >> "$SC"; }
[ "$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")" = "0 재고정 가능 — 런타임만 다르다" ] && pass "runtime-repin: 픽스처를 되돌리면 다시 재고정 가능 (위 실패들이 공허하지 않다)" || fail "runtime-repin 복원 = $(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.rec")"
printf '# 시각-판정\n**관측 상세**: 설계 문서 어긋남=%s\n**선택지**:\n' "$RPD" > "$T/rp.old"
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.old")
[ "$got" = "1 다시 묻기 — 기록에 화면 묶음 조각 없음" ] && pass "runtime-repin: 두 조각이 없는 옛 기록은 다시 묻기" || fail "runtime-repin 옛 기록 = ${got}"
got=$(rp "$DOC" --scan "$T/rp.scan" --record "$T/rp.none")
case "$got" in "2 "*) pass "runtime-repin: 기록 파일이 없으면 종료 2" ;; *) fail "runtime-repin 기록 없음 = ${got}" ;; esac
got=$(rp "$DOC" --record "$T/rp.rec")
case "$got" in "2 "*) pass "runtime-repin: --scan 이 빠지면 종료 2" ;; *) fail "runtime-repin --scan 없음 = ${got}" ;; esac
rm -f "$R/docs/c.md" "$R/docs/visual/docs-c.md" "$R/docs/visual/docs-c.home.html" "$T/rp.scan" "$T/rp.scan2" "$T/rp.rec" "$T/rp.old"
printf '%s\n' '<!doctype html><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
write_sidecar 발행됨 "$APL"

# --- approval-rescan ----------------------------------------------------------
# Whether an approval answer still stands once the ban list may have changed:
# the helper reads the list once into its own copy, scans with that copy, and
# compares the scan output's sha256 with the record's `기계 검사 sha256=` piece.
# A list that only gains lines the screen never meets, or `판단` lines, leaves
# the output and the answer as they were; a line that meets the screen asks
# again.
ar() { local rc=0 out; out=$(bash "$CHECK" approval-rescan "$@" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
ar_out() { # <out> <args...> — standard output to <out>, prints rc
  local out=$1 rc=0
  shift
  bash "$CHECK" approval-rescan "$@" > "$out" 2> "$out.err" || rc=$?
  echo "$rc"
}
ar_record() { # <scan piece> <record file>
  {
    echo "# 시각-판정"
    echo "**스텝**: 시각-판정"
    echo "**질문 문면**: 기계 검사 sha256=${SHA64}"
    echo "**관측 상세**: 설계 문서 어긋남=0건 · sha256 ${SHA64}"
    echo "화면 묶음 sha256=${SHA64} / 기계 검사 sha256=$1"
    echo "**선택지**:"
    echo '- `승인` — 승인한다'
  } > "$2"
}
printf '%s\n' '<!doctype html>' '<p class="greet">hello there</p>' > "$T/ar.html"
printf '%s\n' 'never-here | 마크업 | 화면에 없는 꼴 | zzz-never-here' > "$T/ar.L0"
rc=$(run_scan "$T/ar.base" "$T/ar.html" --bans "$T/ar.L0")
ar_record "$(shasum -a 256 "$T/ar.base" | awk '{print $1}')" "$T/ar.rec"
rc=$(ar_out "$T/ar.o0" "$T/ar.html" --bans "$T/ar.L0" --record "$T/ar.rec")
[ "$rc" = 0 ] && [ "$(sed -n 1p "$T/ar.o0")" = "승인 가능 — 기계 검사 결과가 기록과 같다" ] \
  && pass "approval-rescan: 기록과 같은 목록은 승인 가능" || fail "approval-rescan L0 = ${rc} $(cat "$T/ar.o0" "$T/ar.o0.err")"
sed '1,3d' "$T/ar.o0" > "$T/ar.o0.tail"
cmp -s "$T/ar.o0.tail" "$T/ar.base" \
  && pass "approval-rescan: 4줄부터가 같은 인자의 scan 출력과 바이트가 같다" || fail "approval-rescan 4줄부터가 scan 출력과 다르다"
[ "$(sed -n 3p "$T/ar.o0")" = "기계 검사 sha256=$(shasum -a 256 "$T/ar.base" | awk '{print $1}')" ] \
  && pass "approval-rescan: 3줄은 검사 출력 바이트의 sha256" || fail "approval-rescan 3줄 = $(sed -n 3p "$T/ar.o0")"

# The record's piece is measured by `runtime-repin` from a copy a stage wrote.
# A copy that lost its final newline, or gained one more, still approves; a
# copy carrying one more line (a gate line copied in) asks again.
printf '%s' "$(cat "$T/ar.base")" > "$T/ar.copy1"
{ cat "$T/ar.base"; echo; } > "$T/ar.copy2"
{ cat "$T/ar.base"; echo '[gate-digest] H=x actor=A#1'; } > "$T/ar.copy3"
for c in copy1:0 copy2:0 copy3:1; do
  cf="$T/ar.${c%%:*}"; want_rc=${c#*:}
  if cmp -s "$cf" "$T/ar.base"; then
    fail "approval-rescan: ${c%%:*} 가 원본과 같은 바이트다 (공허하다)"; continue
  fi
  piece=$(XDG_STATE_HOME="$T/xdg" bash "$CHECK" runtime-repin "$DOC" --scan "$cf" | sed -nE 's/^기계 검사 sha256=//p')
  ar_record "$piece" "$T/ar.crec"
  rc=$(ar_out "$T/ar.oc" "$T/ar.html" --bans "$T/ar.L0" --record "$T/ar.crec")
  if [ "$want_rc" = 0 ]; then
    [ "$rc" = 0 ] && [ "$(sed -n 1p "$T/ar.oc")" = "승인 가능 — 기계 검사 결과가 기록과 같다" ] \
      && pass "approval-rescan: 끝 줄바꿈만 다른 사본(${c%%:*})으로 잰 기록 조각은 승인 가능" || fail "approval-rescan ${c%%:*} = ${rc} $(cat "$T/ar.oc" "$T/ar.oc.err")"
  else
    [ "$rc" = 1 ] && [ "$(sed -n 1p "$T/ar.oc")" = "다시 묻기 — 기계 검사 결과가 다르다" ] \
      && pass "approval-rescan: 게이트 줄이 섞인 사본으로 잰 기록 조각은 다시 묻기" || fail "approval-rescan ${c%%:*} = ${rc} $(cat "$T/ar.oc" "$T/ar.oc.err")"
  fi
done

# 1 — another run appended a markup line the screen never meets.
{ cat "$T/ar.L0"; printf '%s\n' 'other-run | 마크업 | 다른 런이 더한 꼴 | qqq-absent-token'; } > "$T/ar.L1"
rc=$(ar_out "$T/ar.o1" "$T/ar.html" --bans "$T/ar.L1" --record "$T/ar.rec")
[ "$rc" = 0 ] && [ "$(sed -n 1p "$T/ar.o1")" = "승인 가능 — 기계 검사 결과가 기록과 같다" ] \
  && pass "approval-rescan: 화면에 걸리지 않는 마크업 줄이 더해진 목록은 승인 가능" || fail "approval-rescan L1 = ${rc} $(cat "$T/ar.o1" "$T/ar.o1.err")"
[ "$(sed -n 2p "$T/ar.o1")" = "금지 목록 sha256=$(shasum -a 256 "$T/ar.L1" | awk '{print $1}')" ] \
  && pass "approval-rescan: 2줄은 검사에 쓴 목록의 sha256" || fail "approval-rescan 2줄 = $(sed -n 2p "$T/ar.o1")"

# 2 — only a `판단` line was added.
{ cat "$T/ar.L0"; printf '%s\n' 'judge-only | 판단 | 사람이 보는 꼴 | hello'; } > "$T/ar.L2"
rc=$(ar_out "$T/ar.o2" "$T/ar.html" --bans "$T/ar.L2" --record "$T/ar.rec")
[ "$rc" = 0 ] && [ "$(sed -n 1p "$T/ar.o2")" = "승인 가능 — 기계 검사 결과가 기록과 같다" ] \
  && pass "approval-rescan: 판단 줄만 더해진 목록은 승인 가능" || fail "approval-rescan L2 = ${rc} $(cat "$T/ar.o2" "$T/ar.o2.err")"

# 3 — a markup line that meets the screen.
{ cat "$T/ar.L0"; printf '%s\n' 'greet-word | 마크업 | 인사말 | hello'; } > "$T/ar.L3"
rc=$(ar_out "$T/ar.o3" "$T/ar.html" --bans "$T/ar.L3" --record "$T/ar.rec")
[ "$rc" = 1 ] && [ "$(sed -n 1p "$T/ar.o3")" = "다시 묻기 — 기계 검사 결과가 다르다" ] \
  && pass "approval-rescan: 화면에 걸리는 마크업 줄이 더해진 목록은 다시 묻기" || fail "approval-rescan L3 = ${rc} $(cat "$T/ar.o3" "$T/ar.o3.err")"
sed '1,3d' "$T/ar.o3" > "$T/ar.o3.tail"
grep -qE '^greet-word [^ ]*:2 ' "$T/ar.o3.tail" \
  && pass "approval-rescan: 4줄부터에 새 규칙의 발견이 있다" || fail "approval-rescan 4줄부터에 greet-word 발견이 없다"

# Boundaries.
printf '# 시각-판정\n**관측 상세**: 화면 묶음 sha256=%s\n**선택지**:\n' "$SHA64" > "$T/ar.old"
rc=$(ar_out "$T/ar.o4" "$T/ar.html" --bans "$T/ar.L0" --record "$T/ar.old")
[ "$rc" = 1 ] && [ "$(sed -n 1p "$T/ar.o4")" = "다시 묻기 — 기록에 기계 검사 조각 없음" ] \
  && pass "approval-rescan: 기계 검사 조각 없는 기록은 다시 묻기" || fail "approval-rescan 조각 없음 = ${rc} $(cat "$T/ar.o4")"
printf '%s\n' '<!doctype html>' '<img src="https://example.com/a.png">' > "$T/ar.ext.html"
rc=$(run_scan "$T/ar.ext.base" "$T/ar.ext.html" --bans "$T/ar.L0")
ar_record "$(shasum -a 256 "$T/ar.ext.base" | awk '{print $1}')" "$T/ar.ext.rec"
rc=$(ar_out "$T/ar.o5" "$T/ar.ext.html" --bans "$T/ar.L0" --record "$T/ar.ext.rec")
[ "$rc" = 1 ] && [ "$(sed -n 1p "$T/ar.o5")" = "다시 묻기 — 승인이 받지 않는 발견 external-ref" ] \
  && pass "approval-rescan: 기록과 같아도 external-ref 발견은 다시 묻기" || fail "approval-rescan external-ref = ${rc} $(cat "$T/ar.o5")"
rc=$(run_scan "$T/ar.dc.base" "$T/ar.html" --bans "$T/ar.L0" --form DC)
ar_record "$(shasum -a 256 "$T/ar.dc.base" | awk '{print $1}')" "$T/ar.dc.rec"
rc=$(ar_out "$T/ar.o5d" "$T/ar.html" --bans "$T/ar.L0" --record "$T/ar.dc.rec" --form DC)
[ "$rc" = 1 ] && [ "$(sed -n 1p "$T/ar.o5d")" = "다시 묻기 — 승인이 받지 않는 발견 dc-skeleton" ] \
  && pass "approval-rescan: --form DC 를 scan 에 넘기고 기록과 같아도 dc-skeleton 발견은 다시 묻기" || fail "approval-rescan --form DC = ${rc} $(cat "$T/ar.o5d" "$T/ar.o5d.err")"
sed -n '4,$p' "$T/ar.o5d" | cmp -s - "$T/ar.dc.base" \
  && pass "approval-rescan: --form DC 의 4줄부터가 같은 인자의 scan 출력과 바이트가 같다" || fail "approval-rescan --form DC 4줄부터가 scan --form DC 출력과 다르다"
font_screen "$T/ar.font.html" "$FTOK" -
rc=$(run_scan "$T/ar.font.base" "$T/ar.font.html" --bans "$T/ar.L0" --tokens "$FTOK")
ar_record "$(shasum -a 256 "$T/ar.font.base" | awk '{print $1}')" "$T/ar.font.rec"
rc=$(ar_out "$T/ar.o5f" "$T/ar.font.html" --bans "$T/ar.L0" --record "$T/ar.font.rec" --tokens "$FTOK")
[ "$rc" = 1 ] && [ "$(sed -n 1p "$T/ar.o5f")" = "다시 묻기 — 승인이 받지 않는 발견 font-block" ] \
  && pass "approval-rescan: 기록과 같아도 font-block 발견은 다시 묻기" || fail "approval-rescan font-block = ${rc} $(cat "$T/ar.o5f" "$T/ar.o5f.err")"
font_screen "$T/ar.font.html" "$T/fn/tokens.css" -
rc=$(run_scan "$T/ar.font.base" "$T/ar.font.html" --bans "$T/ar.L0" --tokens "$T/fn/tokens.css")
ar_record "$(shasum -a 256 "$T/ar.font.base" | awk '{print $1}')" "$T/ar.font.rec"
rc=$(ar_out "$T/ar.o5n" "$T/ar.font.html" --bans "$T/ar.L0" --record "$T/ar.font.rec" --tokens "$T/fn/tokens.css")
[ "$rc" = 0 ] && [ "$(sed -n 1p "$T/ar.o5n")" = "승인 가능 — 기계 검사 결과가 기록과 같다" ] \
  && pass "approval-rescan: 글꼴이 없는 화면은 --tokens 로도 승인 가능" || fail "approval-rescan 글꼴 없음 = ${rc} $(cat "$T/ar.o5n" "$T/ar.o5n.err")"
printf '%s\n' 'bad line without separators' > "$T/ar.bad"
got=$(ar "$T/ar.html" --bans "$T/ar.bad" --record "$T/ar.rec")
rc=$(ar_out "$T/ar.o6" "$T/ar.html" --bans "$T/ar.bad" --record "$T/ar.rec")
[ "$rc" = 2 ] && [ ! -s "$T/ar.o6" ] && case "$got" in "2 visual-check.sh approval-rescan: scan 실패 — "*) true ;; *) false ;; esac \
  && pass "approval-rescan: 꼴이 틀린 목록은 표준 출력 없이 종료 2 와 scan 의 오류 한 줄" || fail "approval-rescan 꼴 틀림 = ${got}"
got=$(ar "$T/ar.html" --bans "$T/ar.L0")
case "$got" in "2 "*) pass "approval-rescan: --record 가 빠지면 종료 2" ;; *) fail "approval-rescan --record 없음 = ${got}" ;; esac
got=$(ar "$T/ar.html" --bans "$T/ar.L0" --record "$T/ar.none")
case "$got" in "2 visual-check.sh approval-rescan: 기록 파일이 없다: "*) pass "approval-rescan: 없는 기록은 종료 2" ;; *) fail "approval-rescan 없는 기록 = ${got}" ;; esac
rm -f "$T"/ar.*

# --- drift --------------------------------------------------------------------
# The block's count and digest (the body up to the next `### ` heading or the
# end of the file, normalized as the binding digest is), its absence (exit 1),
# and the check that each line's document side is in the document (exit 2).
DFEAT=$(cat "$DOC")
{
  printf '# 설계\n\n## 합의된 아키텍처\n\n### 흐름\n\n첫 화면은 목록을 보인다.\n\n#### 세부\n\n세부 문장 하나.\n\n'
  printf '```text\n울타리 안 문장\n# 울타리 안 제목\n```\n\n### 다른 절\n\n다른 문장.\n\n### 중복\n\n하나\n\n## 주요 결정사항과 근거\n\n### 중복\n\n둘\n'
} > "$DOC"
drift_sidecar() { # <block body> <end|mid>
  write_sidecar 발행됨 "$APL"
  if [ "$2" = mid ]; then
    { echo; echo "### 설계 문서 어긋남"; printf '%s\n' "$1"; echo "### 금지 후보"; echo "- \`x\` | 판단 | y | - — 1회 home"; } >> "$SC"
  else
    { echo; echo "### 설계 문서 어긋남"; printf '%s' "$1"; } >> "$SC"
  fi
}
drift() { local rc=0; bash "$CHECK" drift "$DOC" > "$T/dr.out" 2>&1 || rc=$?; echo "$rc"; }
GOODL1='- home · 흐름 · 「첫 화면은 목록을 보인다.」 → 「첫 화면은 카드를 보인다.」'
GOODL2='- home · 흐름 · 「세부 문장 하나.」 → (삭제)'
GOODL3='- list · 흐름 · 「울타리 안 문장」 → 「울타리 밖 문장」'
GOODL4='- list · 다른 절 · 「(없음)」 → 「새 문장」'
GOOD=$(printf '%s\n%s\n%s\n%s' "$GOODL1" "$GOODL2" "$GOODL3" "$GOODL4")
GOODSHA=$(printf '%s\n' "$GOOD" | shasum -a 256 | awk '{print $1}')
drift_sidecar "$(printf '\n\n%s   \n%s\n%s\n%s\n\n' "$GOODL1" "$GOODL2" "$GOODL3" "$GOODL4")" mid
rc=$(drift)
[ "$rc:$(cat "$T/dr.out")" = "0:어긋남 4건 · sha256 ${GOODSHA}" ] && pass "drift: 하위 제목 본문·코드 울타리 안 문면·「(없음)」 을 지나 건수와 정규화한 본문의 해시" || fail "drift 통과 = ${rc} $(cat "$T/dr.out")"
drift_sidecar "$(printf '%s\r\n\n' "$GOOD")" end
rc=$(drift)
[ "$rc:$(cat "$T/dr.out")" = "0:어긋남 4건 · sha256 ${GOODSHA}" ] && pass "drift: 파일 끝에서 끝나는 블록도 같은 해시 (CR·끝 빈 줄 정규화)" || fail "drift 파일 끝 = ${rc} $(cat "$T/dr.out")"
drift_sidecar "없음" mid
rc=$(drift)
[ "$rc:$(cat "$T/dr.out")" = "0:어긋남 0건 · sha256 $(printf '없음\n' | shasum -a 256 | awk '{print $1}')" ] && pass "drift: 본문이 없음 한 줄이면 0건" || fail "drift 없음 = ${rc} $(cat "$T/dr.out")"
write_sidecar 발행됨 "$APL"
rc=$(drift)
[ "$rc" = 1 ] && pass "drift: 블록이 없으면 종료 1" || fail "drift 블록 없음 = ${rc} $(cat "$T/dr.out")"
for badl in '- list · 없는 절 · 「다른 문장.」 → 「b」' '- list · 중복 · 「하나」 → 「b」' \
  '- list · 다른 절 · 「첫 화면은 목록을 보인다.」 → 「b」' '- home · 흐름 · 「다른 문장.」 → 「b」' \
  '- list · 울타리 안 제목 · 「(없음)」 → 「b」' '- list · 흐름 「세부 문장 하나.」 → 「b」'; do
  drift_sidecar "$(printf '%s\n%s' "$GOODL1" "$badl")" mid
  rc=$(drift)
  [ "$rc:$(cat "$T/dr.out")" = "2:${badl}" ] && pass "drift: 「${badl}」 는 찾지 못해 그 줄을 찍고 종료 2" || fail "drift 「${badl}」 = ${rc} $(cat "$T/dr.out")"
done

# --- reflection transitions ---------------------------------------------------
# The sidecar placed by hand through `대기` → `완료` and `대기` → `실패`: the
# predicate holds while waiting and after a failure, and is valid again once
# the edited document's hash is on the `완료` line.
drift_sidecar "$GOOD" mid
cp "$SC" "$T/sc.wait"
DSHA0=$(shasum -a 256 "$DOC" | awk '{print $1}')
awk -v l="**문서 반영**: 대기 — 어긋남 4건 — 사람 답 S2P#3.md" '{ print } index($0, "**구현 승인**:") == 1 { print l }' "$T/sc.wait" > "$SC"
got=$(approval)
[ "$got" = "1 승인 보류 — 설계 문서 반영 대기" ] && pass "전이: 대기 동안 승인 보류" || fail "전이 대기 = ${got}"
cp "$SC" "$T/sc.wait2"
awk '{ sub(/첫 화면은 목록을 보인다\./, "첫 화면은 카드를 보인다.") } { print }' "$DOC" > "$T/doc.new" && mv "$T/doc.new" "$DOC"
DSHA1=$(shasum -a 256 "$DOC" | awk '{print $1}')
[ "$DSHA0" != "$DSHA1" ] && pass "전이: 반영 뒤 문서 해시가 바뀐다" || fail "전이: 반영 뒤에도 문서 해시가 같다"
awk -v l="**문서 반영**: 완료 — 문서 sha256 ${DSHA1} — 사람 답 S2P#3.md" 'index($0, "**문서 반영**:") == 1 { print l; next } { print }' "$T/sc.wait2" > "$SC"
got=$(approval)
[ "$got" = "$VALID" ] && pass "전이: 대기 → 완료 뒤 승인 유효" || fail "전이 완료 = ${got}"
awk -v l="**문서 반영**: 실패 — 다른 구속 결정과 충돌 — 사람 답 S2P#3.md" 'index($0, "**문서 반영**:") == 1 { print l; next } { print }' "$T/sc.wait2" > "$SC"
got=$(approval)
[ "$got" = "1 승인 보류 — 설계 문서 반영 실패 — 다른 구속 결정과 충돌" ] && pass "전이: 대기 → 실패 뒤 승인 보류" || fail "전이 실패 = ${got}"
printf '%s\n' "$DFEAT" > "$DOC"

# --- binding ------------------------------------------------------------------
# The digest the sidecar carries is the driver's `binding_digest` with the
# `## 시각 정합 기준` section dropped: equal to the driver's value on a document
# without that section, and blind to that section where it is present.
DRIVER="$repo_root/plugins/cc-cmds/orchestrator/run.sh"
RR="$T/rrepo"
mkdir -p "$RR/docs/visual" "$RR/docs/visual-system" "$RR/docs/pipeline-run"
(cd "$RR" && git init -q)
RDOC="$RR/docs/reuse.md"
{
  printf '# 재사용 설계\n\n**상태**: 동결됨\n\n## 합의된 아키텍처\n\n본문   \n\n\n'
  printf '## 구현 시 검증 항목\n\n### R1. 항목\n**검증 등급**: 구현 시 검증\n- 검증 등급: 구현 시 검증\n'
} > "$RDOC"
drv_binding() {
  (cd "$RR" && CC_ORCH_SOURCE_ONLY=1 bash -c 'd=$1; m=$2; set --; . "$d" >/dev/null 2>&1; set +e; DOC=$m; binding_digest' _ "$DRIVER" "$1" 2>/dev/null)
}
rc=0; VB=$(bash "$CHECK" binding "$RDOC" 2>/dev/null) || rc=$?
DB=$(drv_binding "$RDOC")
if [ "$rc" = 0 ] && [[ "$VB" =~ ^[0-9a-f]{64}$ ]] && [ "$VB" = "$DB" ]; then
  pass "binding: 시각 정합 기준 절이 없는 문서에서 드라이버 binding_digest 와 같다"
else
  fail "binding = ${rc} ${VB}, 드라이버 ${DB}"
fi
cp "$RDOC" "$T/rdoc.save"
printf '\n## 시각 정합 기준\n\n- 화면 home 은 시안과 같다\n\n## 맺음\n\n끝\n' >> "$RDOC"
VB2=$(bash "$CHECK" binding "$RDOC")
{ cat "$T/rdoc.save"; printf '\n## 맺음\n\n끝\n'; } > "$T/rdoc.novis.md"
cp "$T/rdoc.novis.md" "$RR/docs/novis.md"
VB3=$(bash "$CHECK" binding "$RR/docs/novis.md")
[ "$VB2" = "$VB3" ] && pass "binding: 시각 정합 기준 절은 값에 들지 않는다" || fail "binding: 시각 정합 기준 절이 값을 바꿨다 (${VB2} ≠ ${VB3})"
[ "$VB2" != "$(drv_binding "$RDOC")" ] && pass "binding: 그 절이 있으면 드라이버 값과는 다르다 (위 단언이 공허하지 않다)" || fail "binding: 시각 정합 기준 절이 있는데도 드라이버 값과 같다"
rm -f "$RR/docs/novis.md"
rc=0; bash "$CHECK" binding > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "binding: 인자가 없으면 2" || fail "binding 인자 없음 = ${rc}"

# --- reuse --------------------------------------------------------------------
# Each condition broken once against a sidecar where all hold, and no byte of
# the sidecar, the record, a screen file, system.md or tokens.css moves in any
# case.
RSC="$RR/docs/visual/docs-reuse.md"
REC="$RR/docs/pipeline-run/RUN2.interview.md"
RSYS="$RR/docs/visual-system/system.md"
RTOK="$RR/docs/visual-system/tokens.css"
printf '# 파이프라인 런 인터뷰 기록 — RUN1\n\n원천 기록\n' > "$REC"
printf '%s\n' '<!doctype html><p>home</p>' > "$RR/docs/visual/docs-reuse.home.html"
printf '%s\n' '<!doctype html><p>list</p>' > "$RR/docs/visual/docs-reuse.list.html"
printf '%s\n' ':root { --c: #111; }' > "$RTOK"
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }
# write_system [<line>=<value>] — system.md as the generation stage writes it,
# unpublished, with one line replaced when given (`art`, `src`, `tok`), or a
# `**금지 해제**` line added (`lift`).
write_system() {
  local kv="${1:-}" k v art src tok
  k=${kv%%=*}; v=${kv#*=}
  art='(미발행)'; src='신규'; tok=$(sha_of "$RTOK")
  case "$k" in art) art=$v ;; src) src=$v ;; tok) tok=$v ;; esac
  {
    printf '# 디자인 시스템 연결 — %s\n' "$RR"
    echo "<!-- cc-visual-system v1; writer=visual-unattended; reader=visual; owner-doc=(없음); owner-repo=$RR; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**아티팩트**: $art"
    echo "**출처**: $src"
    [ "$k" != conf ] || printf '%s\n' "$v"
    echo "**tokens.css sha256**: $tok"
    [ "$k" != lift ] || echo "**금지 해제**: $v"
  } > "$RSYS"
}
write_system
RB=$(bash "$CHECK" binding "$RDOC")
# write_reuse <state> [<field>=<value>] — the sidecar with every field matching,
# one field replaced when given (`head`, `owner`, `rec`, `bind`, `sys`, `home`).
write_reuse() {
  local st="$1" kv="${2:-}" k v head owner rec bind sys home
  k=${kv%%=*}; v=${kv#*=}
  head='cc-visual v1'; owner='docs/reuse.md'
  rec="docs/pipeline-run/RUN1.interview.md (sha256 $(sha_of "$REC"))"
  bind=$RB; sys=$(bash "$CHECK" system "$RDOC"); home=$(sha_of "$RR/docs/visual/docs-reuse.home.html")
  case "$k" in
    head) head=$v ;; owner) owner=$v ;; rec) rec=$v ;; bind) bind=$v ;; sys) sys=$v ;; home) home=$v ;;
  esac
  {
    echo "# 시각 디자인 연결 — docs/reuse.md"
    echo "<!-- ${head}; writer=visual-unattended; reader=visual; owner-doc=${owner}; origin-worktree=$RR; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: $st"
    echo "**기록**: $rec"
    echo "**설계 문서 구속 다이제스트**: $bind"
    echo "**디자인 시스템 sha256**: $sys"
    echo
    echo "### 화면 home"
    echo "**대상 경로**: docs/visual/docs-reuse.home.html"
    echo "**sha256**: $home"
    echo
    echo "### 화면 list"
    echo "**대상 경로**: docs/visual/docs-reuse.list.html"
    echo "**sha256**: $(sha_of "$RR/docs/visual/docs-reuse.list.html")"
    echo
    echo "### 금지 후보"
  } > "$RSC"
}
reuse_sums() { for f in "$RSC" "$REC" "$RR/docs/visual/docs-reuse.home.html" "$RR/docs/visual/docs-reuse.list.html" "$RSYS" "$RTOK"; do [ -f "$f" ] && sha_of "$f" || echo 없음; done; }
# reuse_case <label> <want rc> <want first line prefix> — runs reuse and checks
# the answer and that no file it reads moved.
reuse_case() {
  local before after rc=0 out
  before=$(reuse_sums)
  out=$(bash "$CHECK" reuse "$RDOC" --record "$REC" 2>&1) || rc=$?
  after=$(reuse_sums)
  case "$rc $out" in "$2 $3"*) pass "reuse: $1" ;; *) fail "reuse $1 = ${rc} ${out}" ;; esac
  [ "$before" = "$after" ] && pass "reuse: $1 — 사이드카·기록·화면 파일이 그대로다" || fail "reuse: $1 — 파일이 바뀌었다"
}
reuse_case "사이드카가 없으면 재사용 불가" 1 "재사용 불가 — 사이드카 없음"
write_reuse '검토 통과'
reuse_case "모두 맞는 검토 통과 사이드카는 재사용" 0 "재사용 검토 통과"
write_reuse 발행됨
reuse_case "모두 맞는 발행됨 사이드카는 재사용" 0 "재사용 발행됨"
write_reuse 발행됨 'head=cc-visual v2'
reuse_case "머리가 cc-visual v1 이 아니면 재사용 불가" 1 "재사용 불가 — 사이드카 머리가 cc-visual v1 이 아니다"
write_reuse 발행됨 'owner=docs/other.md'
reuse_case "owner-doc 이 다른 문서면 재사용 불가" 1 "재사용 불가 — 사이드카의 owner-doc 이 이 문서가 아니다"
write_reuse '로컬 초안'
reuse_case "상태가 로컬 초안이면 재사용 불가" 1 "재사용 불가 — 상태가 검토 통과·발행됨이 아니다 (로컬 초안)"
write_reuse 발행됨 "rec=docs/pipeline-run/RUN2.interview.md (sha256 $(printf 'x' | shasum -a 256 | awk '{print $1}'))"
reuse_case "기록 sha256 이 다르면 재사용 불가 (경로가 새 런과 같아도)" 1 "재사용 불가 — 기록의 sha256 이 다르다"
write_reuse 발행됨 'rec=(없음)'
reuse_case "기록이 (없음)이면 재사용 불가" 1 "재사용 불가 — 사이드카의 기록 필드에 sha256 이 없다"
write_reuse 발행됨 "bind=$DB"
[ "$DB" != "$RB" ] || fail "reuse: 드라이버 값과 binding 값이 같아 다음 단언이 공허하다"
reuse_case "구속 다이제스트가 binding 값과 다르면 재사용 불가" 1 "재사용 불가 — 설계 문서 구속 다이제스트가 다르다"
write_reuse 발행됨 'sys=(없음)'
reuse_case "system.md 가 있는데 (없음)이면 재사용 불가" 1 "재사용 불가 — 디자인 시스템 sha256 이 다르다"
write_reuse 발행됨 "home=$(printf 'y' | shasum -a 256 | awk '{print $1}')"
reuse_case "화면 블록의 sha256 이 파일과 다르면 재사용 불가" 1 "재사용 불가 — 화면 home 의 sha256 이 다르다"
write_reuse 발행됨
mv "$RR/docs/visual/docs-reuse.list.html" "$T/list.save"
reuse_case "화면 파일이 없으면 재사용 불가" 1 "재사용 불가 — 화면 파일 없음 (list)"
mv "$T/list.save" "$RR/docs/visual/docs-reuse.list.html"
mv "$RR/docs/visual-system/system.md" "$T/system.save"
write_reuse 발행됨 'sys=(없음)'
reuse_case "system.md 가 없고 (없음)이면 재사용" 0 "재사용 발행됨"
mv "$T/system.save" "$RR/docs/visual-system/system.md"
# Publishing moves only the artifact line, so the pinned value still holds.
write_system; write_reuse 발행됨; write_system 'art=https://claude.ai/design/p/0000-ds'
reuse_case "아티팩트 줄만 발행으로 바뀌면 재사용" 0 "재사용 발행됨"
write_system; write_reuse 발행됨; write_system "tok=$(printf 'z' | shasum -a 256 | awk '{print $1}')"
reuse_case "tokens.css sha256 줄이 바뀌면 재사용 불가" 1 "재사용 불가 — 디자인 시스템 sha256 이 다르다"
write_system; write_reuse 발행됨; write_system 'lift=glassmorphism — 이 제품의 유리 카드는 정체성이다'
reuse_case "금지 해제 줄이 더해지면 재사용 불가" 1 "재사용 불가 — 디자인 시스템 sha256 이 다르다"
write_system; write_reuse 발행됨; write_system 'src=레포 기존'
reuse_case "출처 줄이 바뀌면 재사용 불가" 1 "재사용 불가 — 디자인 시스템 sha256 이 다르다"
write_system; write_reuse 발행됨
cp "$RTOK" "$T/tokens.save"; printf '%s\n' ':root { --c: #222; }' > "$RTOK"
reuse_case "tokens.css 바이트가 system.md 의 토큰 줄과 다르면 재사용 불가" 1 "재사용 불가 — tokens.css 가 system.md 의 tokens.css sha256 줄과 다르다"
mv "$T/tokens.save" "$RTOK"
write_system 'tok='; write_reuse 발행됨
reuse_case "system.md 의 토큰 줄이 비면 재사용 불가" 1 "재사용 불가 — tokens.css 가 system.md 의 tokens.css sha256 줄과 다르다"
# A sidecar pinned before the normalized digest carries the whole-file hash.
write_system 'art=https://claude.ai/design/p/0000-ds'
[ "$(sha_of "$RSYS")" != "$(bash "$CHECK" system "$RDOC")" ] \
  || fail "reuse: 발행된 system.md 의 전체 해시와 정규화 다이제스트가 같아 다음 단언이 공허하다"
write_reuse 발행됨 "sys=$(sha_of "$RSYS")"
reuse_case "옛 사이드카의 값이 발행된 system.md 의 전체 해시면 재사용" 0 "재사용 발행됨"
write_system

# --- pin ----------------------------------------------------------------------
# The copy holds the bytes the binding digest hashes, final newline included,
# and the digest pin prints is the one binding prints; a failure prints no
# digest and exits 2.
RCOPY="$RR/docs/visual/binding/docs-reuse.txt"
cp "$RDOC" "$T/rdoc.keep"
TRBASE='# 재사용 설계

**상태**: 동결됨

## 합의된 아키텍처

첫 줄
둘째 줄'
printf '%s\n' "$TRBASE" > "$RDOC"
rc=0; P0=$(bash "$CHECK" pin "$RDOC" 2>/dev/null) || rc=$?
[ "$rc" = 0 ] && [ "$P0" = "$(bash "$CHECK" binding "$RDOC")" ] \
  && pass "pin: binding 과 같은 다이제스트를 찍는다" || fail "pin = ${rc} ${P0}"
[ -f "$RCOPY" ] && [ "$(sha_of "$RCOPY")" = "$P0" ] \
  && pass "pin: 사본 바이트가 구속 다이제스트의 입력과 같다" || fail "pin: 사본이 없거나 sha256 이 다르다"
[ "$(tail -c 1 "$RCOPY" | od -An -c | tr -d ' ')" = '\n' ] \
  && pass "pin: 사본이 끝 개행을 지닌다" || fail "pin: 사본의 끝 개행이 없다"
rc=0; out=$(bash "$CHECK" pin "$T/nope.md" 2>/dev/null) || rc=$?
[ "$rc" = 2 ] && [ -z "$out" ] && pass "pin: 문서가 없으면 다이제스트 없이 2" || fail "pin 문서 없음 = ${rc} ${out}"
printf '# 밖\n' > "$T/outside.md"
rc=0; out=$(bash "$CHECK" pin "$T/outside.md" 2>/dev/null) || rc=$?
[ "$rc" = 2 ] && [ -z "$out" ] && pass "pin: 베이스를 정하지 못하면 다이제스트 없이 2" || fail "pin git 밖 = ${rc} ${out}"
mv "$RR/docs/visual/binding" "$T/binding.save"
printf 'x\n' > "$RR/docs/visual/binding"
rc=0; out=$(bash "$CHECK" pin "$RDOC" 2>/dev/null) || rc=$?
[ "$rc" = 2 ] && [ -z "$out" ] && pass "pin: 사본 디렉터리를 만들지 못하면 다이제스트 없이 2" || fail "pin 디렉터리 실패 = ${rc} ${out}"
rm -f "$RR/docs/visual/binding"; mv "$T/binding.save" "$RR/docs/visual/binding"
for args in "" "$RDOC $RDOC"; do
  rc=0
  # shellcheck disable=SC2086
  bash "$CHECK" pin $args > /dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && pass "pin: 인자 「${args}」 는 2" || fail "pin 인자 「${args}」 = ${rc}"
done

# --- reuse: transcription ----------------------------------------------------
# A digest that moved since the pin: blank lines only and lines that wrap an
# approved screen text pass with the line to pin again; a changed or other
# added line, a missing copy, a copy the digest does not match and a drift
# block without screen text do not. A sidecar without an approval line is read
# the same way.
APPL="**구현 승인**: 발행됨 — 입력 묶음 $(printf 'a' | shasum -a 256 | awk '{print $1}') — 금지 목록 $(printf 'b' | shasum -a 256 | awk '{print $1}') — 기계 검사 수용 없음"
# write_tr [noappr] [noscreens] — the approved sidecar pinned on the base text.
write_tr() {
  write_reuse 발행됨 "bind=$P0"
  {
    case " $* " in *' noappr '*) ;; *) printf '%s\n' "$APPL" ;; esac
    echo
    echo "### 설계 문서 어긋남"
    case " $* " in
      *' noscreens '*) echo "없음" ;;
      *)
        echo "- home · 합의된 아키텍처 · 「(없음)」 → 「카드 목록을 보인다」"
        echo "- list · 합의된 아키텍처 · 「셋째 줄」 → (삭제)"
        ;;
    esac
  } >> "$RSC"
}
# tr_doc <extra text> — the base document with text appended.
tr_doc() { printf '%s\n%s\n' "$TRBASE" "$1" > "$RDOC"; }
# tr_case <label> <want rc> <want text> — reuse's output holds the text.
tr_case() {
  local rc=0 out
  out=$(bash "$CHECK" reuse "$RDOC" --record "$REC" 2>&1) || rc=$?
  case "$rc" in "$2") ;; *) fail "reuse 옮겨 적기 $1 = ${rc} ${out}"; return ;; esac
  case "$out" in *"$3"*) pass "reuse 옮겨 적기: $1" ;; *) fail "reuse 옮겨 적기 $1 = ${rc} ${out}" ;; esac
}
write_tr
printf '%s\n' "$TRBASE" | awk '{ print } $0 == "첫 줄" { print "" }' > "$RDOC"
tr_case "빈 줄만 더하면 통과하고 다시 고정 줄을 찍는다" 0 "재사용 발행됨
다시 고정 구속 다이제스트 $(bash "$CHECK" binding "$RDOC") — 승인 화면 문면 옮김 0줄"
tr_doc '

설명 글 — 승인 화면대로 카드 목록을 보인다.
'
tr_case "화면 문면을 설명 글로 감싸 앞뒤 빈 줄과 함께 더하면 통과한다" 0 "재사용 발행됨
다시 고정 구속 다이제스트 $(bash "$CHECK" binding "$RDOC") — 승인 화면 문면 옮김 1줄"
printf '%s\n' "$TRBASE" | sed 's/^둘째 줄$/둘째 줄 바뀜/' > "$RDOC"
tr_case "바뀐 줄은 실패하고 목록을 보인다" 1 "재사용 불가 — 설계 문서 구속 다이제스트가 다르다"
tr_case "바뀐 줄의 목록" 1 "바뀐 줄 +1줄 -1줄
+ 둘째 줄 바뀜
- 둘째 줄"
tr_doc '화면 문면 없는 새 줄'
tr_case "화면 문면이 없는 더한 줄은 실패한다" 1 "바뀐 줄 +1줄 -0줄
+ 화면 문면 없는 새 줄"
printf '%s\n' "$TRBASE" | grep -vx '둘째 줄' > "$RDOC"
tr_case "사본 줄을 지운 편집은 다른 편집이다" 1 "바뀐 줄 +0줄 -1줄
- 둘째 줄"
printf '%s\n' "$TRBASE" | awk '$0 == "둘째 줄" { print "설명 글 — 승인 화면대로 카드 목록을 보인다."; next } { print }' > "$RDOC"
tr_case "사본 줄을 화면 문면이 든 줄로 고친 편집은 다른 편집이다" 1 "바뀐 줄 +1줄 -1줄
+ 설명 글 — 승인 화면대로 카드 목록을 보인다.
- 둘째 줄"
tr_doc "$(i=1; while [ $i -le 25 ]; do echo "추가 $i"; i=$((i + 1)); done)"
rc=0; out=$(bash "$CHECK" reuse "$RDOC" --record "$REC" 2>&1) || rc=$?
n=$(printf '%s\n' "$out" | grep -c '^+ ' || true)
case "$out" in *'… 외 5줄'*) cut=1 ;; *) cut=0 ;; esac
[ "$rc" = 1 ] && [ "$n" = 20 ] && [ "$cut" = 1 ] \
  && pass "reuse 옮겨 적기: 바뀐 줄 목록은 20줄에서 자르고 남은 수를 적는다" || fail "reuse 20줄 상한 = ${rc} ${n} ${out}"
write_tr noscreens
tr_doc '설명 글 — 승인 화면대로 카드 목록을 보인다.'
tr_case "어긋남 블록에 화면 문면이 없으면 다른 편집이다" 1 "바뀐 줄 +1줄 -0줄"
write_tr noappr
tr_case "승인 줄이 없어도 화면 문면을 옮겨 적은 줄은 통과한다" 0 "재사용 발행됨
다시 고정 구속 다이제스트 $(bash "$CHECK" binding "$RDOC") — 승인 화면 문면 옮김 1줄"
printf '%s\n' "$TRBASE" | awk '{ print } $0 == "첫 줄" { print "" }' > "$RDOC"
tr_case "승인 줄이 없어도 빈 줄만 더하면 통과한다" 0 "승인 화면 문면 옮김 0줄"
printf '%s\n' "$TRBASE" | sed 's/^둘째 줄$/둘째 줄 바뀜/' > "$RDOC"
tr_case "승인 줄이 없어도 바뀐 줄을 낸다" 1 "바뀐 줄 +1줄 -1줄
+ 둘째 줄 바뀜
- 둘째 줄"
write_tr
mv "$RCOPY" "$T/copy.save"
tr_case "사본이 없으면 비교 기준 없음" 1 "바뀐 줄 비교 기준 없음 — 구속 문면 사본 없음"
printf '다른 사본\n' > "$RCOPY"
tr_case "사본 sha256 이 사이드카 다이제스트와 다르면 비교 기준 없음" 1 "바뀐 줄 비교 기준 없음 — 사본 sha256 이 사이드카 다이제스트와 다르다"
mv "$T/copy.save" "$RCOPY"
before=$(sha_of "$RCOPY"); bash "$CHECK" reuse "$RDOC" --record "$REC" > /dev/null 2>&1 || true
[ "$before" = "$(sha_of "$RCOPY")" ] && pass "reuse 옮겨 적기: 사본을 쓰지 않는다" || fail "reuse 가 사본을 바꿨다"

# --- since-approval -----------------------------------------------------------
# One notice line, exit 0, for each verdict, and `해당 없음` without a sidecar
# or an approval line.
sa_case() {
  local rc=0 out
  out=$(bash "$CHECK" since-approval "$RDOC" 2>&1) || rc=$?
  case "$rc $out" in "0 $2"*) pass "since-approval: $1" ;; *) fail "since-approval $1 = ${rc} ${out}" ;; esac
}
write_tr
printf '%s\n' "$TRBASE" > "$RDOC"
sa_case "다이제스트가 같으면 변경 없음" "승인 뒤 문서 변경 없음"
tr_doc '설명 글 — 승인 화면대로 카드 목록을 보인다.'
sa_case "화면 문면만 옮겼으면 다시 고정" "승인 뒤 문서 바뀜 — 승인 화면 문면만 옮김 1줄, 다음 시각 단계가 다이제스트를 다시 고정합니다"
printf '%s\n' "$TRBASE" | sed 's/^둘째 줄$/둘째 줄 바뀜/' > "$RDOC"
sa_case "다른 편집이면 승인 화면을 잃을 수 있다" "승인 뒤 문서 바뀜 — 다른 편집 있음 (+1줄 -1줄), 다음 시각 단계가 재사용과 다시 생성을 묻고 다시 생성을 고르면 승인한 화면을 잃습니다"
mv "$RCOPY" "$T/copy.save"
sa_case "사본이 없으면 비교 기준 없음" "승인 뒤 문서 바뀜 — 비교 기준 없음, 다음 시각 단계가 재사용과 다시 생성을 묻고 다시 생성을 고르면 승인한 화면을 잃습니다"
mv "$T/copy.save" "$RCOPY"
write_tr noappr
sa_case "구현 승인 줄이 없으면 해당 없음" "해당 없음 — 구현 승인 줄 없음"
rm -f "$RSC"
sa_case "사이드카가 없으면 해당 없음" "해당 없음 — 사이드카 없음"
# --- approval-standing, answer-current ----------------------------------------
# A chain of runs whose answers are read against the canvases as they stand:
# run directories under $SR, ledgers and manifests under $SL.
SR="$T/st-runs"; SL="$T/st-ledgers"
UH='https://claude.ai/artifact/HOMEaaaaaaaaaaaaaaaa1'
UL='https://claude.ai/artifact/LISTaaaaaaaaaaaaaaaa1'
UX='https://claude.ai/artifact/OLDaaaaaaaaaaaaaaaaa1'
# st_sidecar <state> [<home url> <list url>] — the sidecar pinned on the base
# text, each screen block naming its canvas.
st_sidecar() {
  write_reuse "$1" "bind=$P0"
  awk -v h="${2:-$UH}" -v l="${3:-$UL}" '
    { print }
    $0 == "### 화면 home" { print "**아티팩트**: " h }
    $0 == "### 화면 list" { print "**아티팩트**: " l }
  ' "$RSC" > "$T/st.sc" && mv "$T/st.sc" "$RSC"
}
# st_line <screen> <line>... — lines written into one screen's block.
st_line() {
  local id="$1"; shift
  printf '%s\n' "$@" > "$T/st.lines"
  awk -v h="### 화면 $id" -v f="$T/st.lines" '{ print } $0 == h { while ((getline l < f) > 0) print l }' \
    "$RSC" > "$T/st.sc" && mv "$T/st.sc" "$RSC"
}
# st_approve <screen> [<reflection>] — a valid `**화면 승인**` line for it.
st_approve() {
  local z; z=$(printf 'z' | shasum -a 256 | awk '{print $1}')
  st_line "$1" "**화면 승인**: 2026-12-01T00:00:00Z — 화면 입력 $(bash "$CHECK" bundle "$RDOC" --screen "$1") — 금지 목록 ${z} — 기계 검사 수용 없음" \
    ${2:+"**화면 반영**: $2"}
}
st_reset() { rm -rf "$SR" "$SL"; mkdir -p "$SR" "$SL"; }
# st_run <run id> [<earlier run id>] [<document>] — one run of the chain.
st_run() {
  mkdir -p "$SR/$1/halt"
  printf '%s\n' "$SL/$1.md" > "$SR/$1/ledger-path"
  printf '# 원장 %s\n' "$1" > "$SL/$1.md"
  {
    printf '# 매니페스트\n\n## 요소\n\n**설계 문서**: %s\n\n## 사전 인가\n\n' "${3:-/x/docs/reuse.md}"
    [ -z "${2:-}" ] || printf -- '- `사전 인가` | 이어받은 런=%s | 사유=후속\n' "$2"
    echo '- `사전 인가` | 형태=x | 사유=이어받은 런=zz 는 첫 필드가 아니다'
  } > "$SL/$1.plan.md"
}
# st_rec <run id> <file> <url|-> <bundle sha|-> [<targets|->] [<step>] — a halt record.
st_rec() {
  {
    echo '<!-- cc-pipeline-halt v1; writer=test -->'
    echo "**스텝**: ${6:-시각-판정}"
    echo "**질문 문면**: 화면을 봅니다"
    [ "$3" = - ] || echo "- 화면 home: $3"
    [ "${5:-home, list}" = - ] || echo "**대상 화면**: ${5:-home, list}"
    echo '**선택지**:'
    for o in 승인 '수정 요청' 거부 '화면별 판정' '옛 코멘트 없이 수정' '디자인 시스템 다시 열기'; do echo "- \`$o\` — 설명"; done
    if [ "$4" = - ]; then echo '**관측 상세**: 조각 없음'; else echo "**관측 상세**: 화면 묶음 sha256=$4 / 화면 수=2"; fi
    echo '<!-- /cc-pipeline-halt v1 -->'
  } > "$SR/$1/halt/$2"
}
# st_ans <run id> <file> <option> [<attachment text>] [<화면 판정>] [<more fields>]
# — a person's answer row, the attachment written beside the record.
st_ans() {
  local r="$SR/$1/halt/$2" a='' row
  row="- \`중단 답\` | 세그먼트=S2P | 중단 기록=$r | 선택지=$3 | 답한 주체=사람 | 근거=x"
  [ -z "${5:-}" ] || row="$row | 화면 판정=$5"
  row="$row | 기록 다이제스트=$(sha_of "$r")"
  if [ -n "${4:-}" ]; then
    a="${r%.md}.answer.md"; printf '%s\n' "$4" > "$a"
    row="$row | 첨부=$a | 첨부 다이제스트=$(sha_of "$a")"
  fi
  printf '%s\n' "$row${6:+ | $6} | 기록 시각=2026-12-01T00:00:00Z" >> "$SL/$1.md"
}
# st_go <run id> — run the judge from that run; $out and $rc.
st_go() {
  rc=0
  out=$(bash "$CHECK" approval-standing "$RDOC" --run-dir "$SR/$1" --ledger "$SL/$1.md" --manifest "$SL/$1.plan.md" 2>&1) || rc=$?
}
# st_is <label> <line>... — the last output exits 0 and holds each whole line.
st_is() {
  local label="$1" l bad=''; shift
  [ "$rc" = 0 ] || bad="종료 ${rc}"
  for l in "$@"; do
    grep -qxF -- "$l" <<< "$out" || bad="${bad} 없음「${l}」"
  done
  [ -z "$bad" ] && pass "approval-standing: ${label}" || fail "approval-standing ${label}:${bad} — ${out}"
}
# st_not <label> <text> — no line of the last output holds the text.
st_not() {
  if [ "$rc" = 0 ] && ! grep -qF -- "$2" <<< "$out"; then pass "approval-standing: $1"; else fail "approval-standing $1 = ${rc} ${out}"; fi
}
# st_reqs <label> <expected 요청 lines, in order>
st_reqs() {
  local got; got=$(printf '%s\n' "$out" | grep '^요청 ' || true)
  [ "$rc" = 0 ] && [ "$got" = "$2" ] && pass "approval-standing: $1" || fail "approval-standing $1 = ${rc} ${out}"
}
printf '%s\n' "$TRBASE" > "$RDOC"
st_sidecar 발행됨
: > "$T/st.scan"
SB=$(bash "$CHECK" runtime-repin "$RDOC" --scan "$T/st.scan" | sed -n 's/^화면 묶음 sha256=//p')
SO=$(printf 'old' | shasum -a 256 | awk '{print $1}')
[ -n "$SB" ] || fail "approval-standing: 화면 묶음 값을 얻지 못했다"

st_reset; st_run r1
st_go r1
st_is "답이 없으면 승인 없음" "판정 승인 없음" "화면 없음" "근거 없음" "구속 문면 같음"
[ "$(printf '%s\n' "$out" | sed 's/ .*//' | tr '\n' ' ')" = '판정 화면 근거 구속 ' ] \
  && pass "approval-standing: 까닭·요청 이 없으면 네 줄만 낸다" || fail "approval-standing 줄 순서 = ${out}"

# The carried approval, two runs back, with the document changed since.
st_run r2 r1; st_run r3 r2
st_rec r1 'S2P#1.md' "$UH" "$SB"; st_ans r1 'S2P#1.md' '화면별 판정' '## 화면 판정
- 화면 home — 승인
- 화면 list — 수정 요청
  - 목록 간격을 넓힌다
  이어지는 줄

  둘째 문단
## 첨부 결정' 'home:승인,list:수정 요청'
printf '%s\n' "$TRBASE" | sed 's/^둘째 줄$/둘째 줄 바뀜/' > "$RDOC"
before=$(sha_of "$RSC")
st_go r3
st_is "두 단 앞 런의 승인을 화면별로 읽는다" "판정 이월 승인" "화면 home" "근거 런 r1 기록 S2P#1.md" "구속 문면 바뀜 +1 -1"
st_reqs "화면별 판정의 요청을 항목마다 한 줄로 낸다" "요청 list · 런 r1 · S2P#1.md · 목록 간격을 넓힌다 이어지는 줄
요청 list · 런 r1 · S2P#1.md · 둘째 문단"
[ "$before" = "$(sha_of "$RSC")" ] && pass "approval-standing: 사이드카를 쓰지 않는다" || fail "approval-standing 이 사이드카를 바꿨다"
tr_doc '설명 글 — 승인 화면대로 카드 목록을 보인다.'
printf '\n### 설계 문서 어긋남\n- home · 합의된 아키텍처 · 「(없음)」 → 「카드 목록을 보인다」\n' >> "$RSC"
st_go r3; st_is "화면 문면을 옮겨 적은 변경은 옮겨 적기" "구속 문면 옮겨 적기 1"
printf '%s\n' "$TRBASE" > "$RDOC"; mv "$RCOPY" "$T/copy.save"
st_go r3; st_is "문서가 그대로면 사본이 없어도 같음" "구속 문면 같음"
printf '%s\n' "$TRBASE" | sed 's/^둘째 줄$/둘째 줄 바뀜/' > "$RDOC"
st_go r3; case "$out" in *'구속 문면 비교 기준 없음 — 구속 문면 사본 없음'*) pass "approval-standing: 문서가 바뀌고 사본이 없으면 비교 기준 없음" ;; *) fail "approval-standing 사본 없음 = ${out}" ;; esac
mv "$T/copy.save" "$RCOPY"; printf '%s\n' "$TRBASE" > "$RDOC"

# What the sidecar itself says comes first; the chain is still read for requests.
st_sidecar 발행됨; st_approve list
st_go r3; st_is "사이드카의 승인이 먼저다" "판정 승인 있음" "화면 list" "근거 사이드카" "요청 list · 런 r1 · S2P#1.md · 둘째 문단"
st_sidecar 발행됨; st_approve list '대기 — 어긋남 1건'
st_go r3; st_is "반영이 남은 승인은 승인 보류" "판정 승인 보류" "화면 list" "근거 사이드카"
mv "$SL/r1.md" "$T/r1.save"
st_go r3; st_is "사이드카로 정해져도 읽지 못한 것은 까닭에 남는다" "판정 승인 보류"
grep -q '^까닭 .*런 r1' <<< "$out" && pass "approval-standing: 까닭이 읽지 못한 런을 적는다" || fail "approval-standing 까닭 = ${out}"
mv "$T/r1.save" "$SL/r1.md"
st_sidecar 발행됨; st_approve list
sed 's/화면 입력 [0-9a-f]*/화면 입력 '"$SO"'/' "$RSC" > "$T/st.sc" && mv "$T/st.sc" "$RSC"
st_reset; st_run r1
st_go r1; st_is "사이드카의 무효 승인은 승인 무효" "판정 승인 무효" "화면 list" "근거 사이드카"
st_sidecar '검토 통과'; st_rec r1 'S2P#1.md' "$UH" "$SB"; st_ans r1 'S2P#1.md' 승인
st_go r1; st_is "발행되지 않은 시안은 연쇄를 읽지 않는다" "판정 승인 없음" "화면 없음"

# The table of canvas URL against screen bundle.
st_sidecar 발행됨
# st_tab <url> <bundle> <option> [<attachment>] — one answer in one run.
st_tab() { st_reset; st_run r1; st_rec r1 'S2P#1.md' "$1" "$2"; st_ans r1 'S2P#1.md' "$3" "${4:-}"; st_go r1; }
st_tab "$UX" "$SB" 승인; st_is "URL 이 달라도 묶음이 같으면 승인이 선다" "판정 이월 승인" "화면 home, list"
st_tab "$UH" "$SO" 승인; st_is "URL 이 겹치고 묶음이 다르면 승인 무효" "판정 승인 무효" "화면 home, list" "근거 런 r1 기록 S2P#1.md"
st_tab "$UX" "$SO" 승인; st_is "옛 시안의 승인은 무시한다" "판정 승인 없음"
st_tab "$UH" - 승인; st_is "묶음 값이 없으면 모름" "판정 모름" "화면 home, list"
st_tab - - 승인; st_is "URL 과 묶음 값이 모두 없으면 모름" "판정 모름"
st_tab "$UH" "$SO" '수정 요청' '색을 바꾼다'; st_reqs "묶음이 달라도 URL 이 겹치면 요청이 선다" "요청 home · 런 r1 · S2P#1.md · 색을 바꾼다
요청 list · 런 r1 · S2P#1.md · 색을 바꾼다"
st_tab "$UX" "$SB" '수정 요청' '색을 바꾼다'; st_reqs "캔버스만 옮긴 시안의 요청은 선다" "요청 home · 런 r1 · S2P#1.md · 색을 바꾼다
요청 list · 런 r1 · S2P#1.md · 색을 바꾼다"
st_not "선 요청은 이어받지 못했다고 하지 않는다" '이어받지 못했다'
# A canvas move and a screen change after the answer leave a record like one of
# an earlier design: no request line, but the reason names what was left out.
LOST='에 남긴 수정 요청은 이어받지 못했다 — 기록의 캔버스 URL 과 화면 묶음 값이 지금 시안과 다르다'
st_tab "$UX" "$SO" '수정 요청' '색을 바꾼다'; st_reqs "옛 시안의 요청은 내지 않는다" ''
st_is "URL 과 묶음이 모두 바뀌어 빠진 요청을 까닭이 적는다" "판정 승인 없음" "까닭 런 r1 의 기록 S2P#1.md 이 화면 home, list ${LOST}"
st_tab "$UX" "$SO" 승인; st_not "옛 시안의 승인은 빠진 요청이 아니다" '까닭'
st_tab "$UX" "$SO" 거부; st_not "옛 시안의 거부는 빠진 요청이 아니다" '까닭'
st_reset; st_run r1; st_rec r1 'S2P#1.md' "$UX" "$SO"
st_ans r1 'S2P#1.md' '화면별 판정' '## 화면 판정
- 화면 home — 승인
- 화면 list — 수정 요청
  - 간격을 넓힌다' 'home:승인,list:수정 요청'
st_go r1; st_is "화면별 판정에서는 수정 요청을 받은 화면만 적는다" "까닭 런 r1 의 기록 S2P#1.md 이 화면 list ${LOST}"
printf '\n### 이어받은 수정 요청\n- list · 런 r1 · S2P#1.md · 간격을 넓힌다\n' >> "$RSC"
st_go r1; st_not "블록에 이미 있는 요청은 빠졌다고 하지 않는다" '까닭'
st_ans r1 'S2P#1.md' '옛 코멘트 없이 수정' '간격을 넓힌다'
st_go r1; st_is "블록에 없는 화면의 요청만 적는다" "까닭 런 r1 의 기록 S2P#1.md 이 화면 home ${LOST}"
st_sidecar 발행됨
st_tab - - '수정 요청'; st_reqs "대조할 값이 없는 요청은 서고 첨부가 없으면 첨부 없음" "요청 home · 런 r1 · S2P#1.md · 첨부 없음
요청 list · 런 r1 · S2P#1.md · 첨부 없음"
st_sidecar 발행됨 '(미발행)' '(미발행)'
st_tab '(미발행)' "$SO" 승인; st_is "사이드카 URL 이 모두 (미발행) 이면 겹치지 않는다" "판정 승인 없음"
st_sidecar 발행됨

# Later answers over earlier ones.
# st_two <option> <url> <bundle> [<field>] [<attachment>] — run r1 approves, r2 answers so.
st_two() {
  st_reset; st_run r1; st_run r2 r1
  st_rec r1 'S2P#1.md' "$UH" "$SB"; st_ans r1 'S2P#1.md' 승인
  st_rec r2 'S2P#4.md' "$2" "$3"; st_ans r2 'S2P#4.md' "$1" "${5:-}" "${4:-}"
  st_go r2
}
st_two 거부 "$UH" "$SO"; st_is "뒤 런의 거부가 앞 승인을 가린다" "판정 승인 없음"; st_reqs "거부는 요청을 내지 않는다" ''
st_two '수정 요청' "$UH" "$SO"; st_is "뒤 런의 수정 요청이 앞 승인을 가린다" "판정 승인 없음"
st_two 거부 "$UX" "$SO"; st_is "옛 시안의 거부는 앞 승인을 가리지 않는다" "판정 이월 승인" "근거 런 r1 기록 S2P#1.md"
st_two 거부 - -; st_is "대조할 값이 없는 거부는 앞 승인을 가리지 않는다" "판정 이월 승인"
st_two 승인 "$UX" "$SO"; st_is "옛 시안의 답보다 앞선 답이 선다" "판정 이월 승인" "근거 런 r1 기록 S2P#1.md"
st_two 거부 "$UH" "$SB" 'home:거부,list:거부'; st_is "묶음이 같은 거부도 가린다" "판정 승인 없음"
st_two 거부 "$UH" "$SB" 'home:거부,list:수정 요청' '화면 list: 여백을 줄인다'
st_reqs "거부 답이 다른 화면에 준 수정 요청은 그 화면의 요청이다" "요청 list · 런 r2 · S2P#4.md · 여백을 줄인다"
st_two '디자인 시스템 다시 열기' "$UH" "$SB"; st_is "디자인 시스템 다시 열기는 승인도 요청도 아니다" "판정 이월 승인"

# Requests: oldest first, applied or not, an imported copy once under its source.
st_reset; st_run r1; st_run r2 r1; st_run r3 r2
st_rec r1 'S2P#1.md' "$UH" "$SO"; st_ans r1 'S2P#1.md' '수정 요청' '첫 요청'
st_rec r1 'S2P#2.md' "$UH" "$SO" home '시각-판정 — 수정 1회'; st_ans r1 'S2P#2.md' '수정 요청' '버린 답' 'home:수정 요청'
st_ans r1 'S2P#2.md' '수정 요청' '- 둘째 요청
화면 list: 목록만 고친다
## 첨부 결정
- 후보
문서대로 둠' 'home:수정 요청,list:수정 요청'
st_rec r2 'S2P#1.md' "$UH" "$SO" home; cp "$SR/r1/halt/S2P#2.md" "$SR/r2/halt/S2P#1.md"
st_ans r2 'S2P#1.md' '수정 요청' "$(cat "$SR/r1/halt/S2P#2.answer.md")" 'home:수정 요청,list:수정 요청' '출처 런=r1 | 출처 기록=r1/halt/S2P#2.md'
st_rec r3 'S2P#1.md' "$UH" "$SB"; st_ans r3 'S2P#1.md' 승인
printf '%s\n' '- 옛 코멘트 하나' '  이어짐' '' '문단 둘' > "$T/oc"; mkdir -p "$RR/docs/visual-move"
cp "$T/oc" "$RR/docs/visual-move/docs-reuse.코멘트.home.txt"
echo '- list · 이전 x' > "$RR/docs/visual-move/docs-reuse.못읽음.list.txt"
st_go r3
st_is "꼬리가 붙은 스텝도 세고 뒤 승인이 선다" "판정 이월 승인" "화면 home, list" "근거 런 r3 기록 S2P#1.md"
st_reqs "옛 코멘트가 먼저, 그 뒤로 승인한 화면의 앞 요청까지 오래된 순서로 한 번씩 낸다" "요청 home · 옛 코멘트 · docs-reuse.코멘트.home.txt · 옛 코멘트 하나 이어짐
요청 home · 옛 코멘트 · docs-reuse.코멘트.home.txt · 문단 둘
요청 list · 옛 코멘트 · docs-reuse.못읽음.list.txt · 읽지 못함
요청 home · 런 r1 · S2P#1.md · 첫 요청
요청 list · 런 r1 · S2P#1.md · 첫 요청
요청 home · 런 r1 · S2P#2.md · 둘째 요청
요청 list · 런 r1 · S2P#2.md · 목록만 고친다"
[ -f "$RR/docs/visual-move/docs-reuse.코멘트.home.txt" ] && [ -f "$RR/docs/visual-move/docs-reuse.못읽음.list.txt" ] \
  && pass "approval-standing: 사본과 표지를 지우지 않는다" || fail "approval-standing 이 사본이나 표지를 지웠다"
rm -rf "$RR/docs/visual-move"
mv "$SR/r1/halt/S2P#1.md" "$T/rec.save"
st_go r3; st_is "모든 화면의 답이 정해진 뒤 읽지 못한 기록은 까닭에만 나온다" "판정 이월 승인"
grep -q '^까닭 .*S2P#1.md' <<< "$out" && pass "approval-standing: 그 기록을 까닭이 적는다" || fail "approval-standing 까닭 기록 = ${out}"
st_tab "$UH" "$SB" 승인
st_rec r1 'S2P#3.md' "$UH" "$SB" 'home, list'; st_ans r1 'S2P#3.md' '옛 코멘트 없이 수정' '머리를 줄인다
화면 extra: 푸터를 고친다' 'extra:수정 요청'
st_go r1
st_is "옛 코멘트 없이 수정은 앞 승인을 가린다" "판정 승인 없음"
st_reqs "옛 코멘트 없이 수정은 필드가 있어도 대상 화면 전체의 요청이다" "요청 home · 런 r1 · S2P#3.md · 머리를 줄인다
요청 list · 런 r1 · S2P#3.md · 머리를 줄인다
요청 extra · 런 r1 · S2P#3.md · 푸터를 고친다"

# What cannot be read.
st_tab "$UH" "$SB" 승인; printf '\n끝에 붙인 줄\n' >> "$SR/r1/halt/S2P#1.md"
st_go r1; st_is "답한 뒤 바뀐 기록은 모름" "판정 모름" "화면 home, list"
st_tab "$UH" "$SB" 승인 '첨부'; printf '바뀜\n' > "$SR/r1/halt/S2P#1.answer.md"
st_go r1; st_is "첨부가 바뀌면 모름" "판정 모름"
st_tab "$UH" "$SB" 승인; rm "$SR/r1/halt/S2P#1.md"
st_go r1; st_is "기록이 없으면 모름" "판정 모름"
st_tab "$UH" "$SB" '다시 발행'; rm "$SR/r1/halt/S2P#1.md"
st_go r1; st_is "화면 판정이 아닌 답의 기록이 없는 것은 모름이 아니다" "판정 승인 없음"
st_tab "$UH" "$SB" 승인; st_rec r1 'S2P#1.md' "$UH" "$SB" 'home, list' 금지-후보
st_go r1; st_is "다른 스텝의 승인은 세지 않는다" "판정 승인 없음"
st_reset; st_run r1; st_run r2 r1; rm "$SL/r1.md"
st_go r2; st_is "앞 런의 원장이 없으면 모름" "판정 모름" "화면 home, list" "근거 없음"
st_reset; st_run r2 r1
st_go r2; st_is "앞 런이 통째로 없으면 모름" "판정 모름"
st_reset; st_run r1 r2; st_run r2 r1
st_go r2; st_is "연쇄가 순환하면 모름" "판정 모름"
grep -q '^까닭 .*순환' <<< "$out" && pass "approval-standing: 순환을 까닭이 적는다" || fail "approval-standing 순환 까닭 = ${out}"
st_reset; st_run r1; st_run r2 r1 /x/docs/other.md; st_run r3 r2
st_rec r1 'S2P#1.md' "$UH" "$SB" home; st_ans r1 'S2P#1.md' 승인
st_rec r2 'S2P#1.md' "$UH" "$SB"; st_ans r2 'S2P#1.md' 거부
st_go r3; st_is "설계 문서가 다른 앞 런의 답은 건너뛰고 더 올라간다" "판정 이월 승인" "화면 home" "근거 런 r1 기록 S2P#1.md"
sed 's/답한 주체=사람/답한 주체=좌석/' "$SL/r1.md" > "$T/st.led" && mv "$T/st.led" "$SL/r1.md"
st_go r3; st_is "사람의 답만 센다" "판정 승인 없음"
for args in "" "$RDOC" "$RDOC --run-dir $SR/r3 --ledger $SL/r3.md"; do
  rc=0
  # shellcheck disable=SC2086
  bash "$CHECK" approval-standing $args > /dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && pass "approval-standing: 모자란 인자는 2" || fail "approval-standing 인자 「${args}」 = ${rc}"
done
rc=0; bash "$CHECK" approval-standing "$T/nope.md" --run-dir "$SR/r3" --ledger "$SL/r3.md" --manifest "$SL/r3.plan.md" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "approval-standing: 읽을 수 없는 설계 문서는 2" || fail "approval-standing 문서 없음 = ${rc}"

# ac_case <label> <url> <bundle> <want rc> <want prefix>
st_reset; st_run r1
ac_case() {
  local rc=0 out
  st_rec r1 'S2P#1.md' "$2" "$3"
  out=$(bash "$CHECK" answer-current "$RDOC" --record "$SR/r1/halt/S2P#1.md" 2>&1) || rc=$?
  case "$rc $out" in "$4 $5"*) pass "answer-current: $1" ;; *) fail "answer-current $1 = ${rc} ${out}" ;; esac
}
ac_case "URL 이 겹치고 묶음이 같다" "$UH" "$SB" 0 "지금 시안"
ac_case "URL 이 다르고 묶음이 같다" "$UX" "$SB" 0 "지금 시안"
ac_case "URL 이 겹치고 묶음이 다르다" "$UH" "$SO" 0 "지금 시안"
ac_case "URL 이 다르고 묶음이 다르다" "$UX" "$SO" 1 "옛 시안 — "
ac_case "묶음 값이 없다" "$UX" - 0 "가릴 수 없음 — "
mv "$RSC" "$T/st.keep"
ac_case "사이드카가 없다" "$UX" "$SO" 0 "가릴 수 없음 — "
mv "$T/st.keep" "$RSC"
st_sidecar '검토 통과' '(미발행)' '(미발행)'
ac_case "발행 전인 새 시안에 옛 시안의 답" "$UH" "$SO" 1 "옛 시안 — "
rc=0; bash "$CHECK" answer-current "$RDOC" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "answer-current: --record 가 없으면 2" || fail "answer-current 인자 없음 = ${rc}"

# --- reuse: the binding text after another failure -----------------------------
# A record or design system that differs is still the first line; the lines the
# document changed follow it.
RBAD="rec=docs/x.md (sha256 $SO)"
# rl_case <label> <field> <text after the first line>
rl_case() {
  local rc=0 out
  write_reuse 발행됨 "$2"
  sed "s/^\(\*\*설계 문서 구속 다이제스트\*\*: \).*/\1$P0/" "$RSC" > "$T/st.sc" && mv "$T/st.sc" "$RSC"
  [ -z "${4:-}" ] || printf '\n### 설계 문서 어긋남\n%s\n' "$4" >> "$RSC"
  out=$(bash "$CHECK" reuse "$RDOC" --record "$REC" 2>&1) || rc=$?
  case "$rc $(printf '%s\n' "$out" | sed -n 1p)" in
    '1 재사용 불가 — 기록의 sha256 이 다르다'*|'1 재사용 불가 — 디자인 시스템 sha256 이 다르다'*) ;;
    *) fail "reuse 뒤 줄 $1 = ${rc} ${out}"; return ;;
  esac
  case "$(printf '%s\n' "$out" | sed 1d)" in "$3"*) pass "reuse: $1" ;; *) fail "reuse 뒤 줄 $1 = ${out}" ;; esac
}
printf '%s\n' "$TRBASE" > "$RDOC"
rl_case "기록이 다르고 문서가 같으면 바뀐 줄 없음" "$RBAD" "바뀐 줄 없음"
rl_case "디자인 시스템이 다르고 문서가 같으면 바뀐 줄 없음" "sys=$SO" "바뀐 줄 없음"
mv "$RCOPY" "$T/copy.save"
rl_case "문서가 같으면 사본이 없어도 바뀐 줄 없음" "$RBAD" "바뀐 줄 없음"
printf '%s\n' "$TRBASE" | sed 's/^둘째 줄$/둘째 줄 바뀜/' > "$RDOC"
rl_case "기록이 다르고 사본이 없으면 비교 기준 없음" "$RBAD" "바뀐 줄 비교 기준 없음 — 구속 문면 사본 없음"
mv "$T/copy.save" "$RCOPY"
rl_case "기록이 달라도 바뀐 줄과 목록을 낸다" "$RBAD" "바뀐 줄 +1줄 -1줄
+ 둘째 줄 바뀜
- 둘째 줄"
tr_doc '설명 글 — 승인 화면대로 카드 목록을 보인다.'
rl_case "기록이 다르고 옮겨 적기면 그 줄 수를 낸다" "$RBAD" "바뀐 줄 옮겨 적기 1줄" "- home · 합의된 아키텍처 · 「(없음)」 → 「카드 목록을 보인다」"
cp "$T/rdoc.keep" "$RDOC"
rm -rf "$RR/docs/visual/binding"
write_reuse 발행됨

# --- system -------------------------------------------------------------------
# The normalized digest reproduces the final newline or its absence, so the
# value of a file without one is a fixed constant on BSD and GNU hosts alike.
printf '# DS\n**아티팩트**: https://claude.ai/design/p/0000-ds' > "$RSYS"
rc=0; out=$(bash "$CHECK" system "$RDOC" 2>&1) || rc=$?
[ "$rc $out" = "0 17267f540e667a9bf5ca9248080dfddf5f0f8c39041ea8bfb59e63a7864476f2" ] \
  && pass "system: 끝 개행 없는 system.md 의 정규화 다이제스트가 기대 상수와 같다" \
  || fail "system 끝 개행 없음 = ${rc} ${out}"
printf '# DS\n**아티팩트**: https://claude.ai/design/p/0000-ds\n' > "$RSYS"
want=$(printf '# DS\n**아티팩트**: (미발행)\n' | shasum -a 256 | awk '{print $1}')
rc=0; out=$(bash "$CHECK" system "$RDOC" 2>&1) || rc=$?
[ "$rc $out" = "0 $want" ] && pass "system: 아티팩트 줄을 미발행으로 되돌린 문면의 sha256 을 찍는다" || fail "system = ${rc} ${out}, 기대 ${want}"
printf '# DS\n' > "$RSYS"
rc=0; out=$(bash "$CHECK" system "$RDOC" 2>&1) || rc=$?
[ "$rc $out" = "0 $(sha_of "$RSYS")" ] && pass "system: 아티팩트 줄이 없으면 전체 해시와 같다" || fail "system 아티팩트 줄 없음 = ${rc} ${out}"
mv "$RSYS" "$T/system.save"
rc=0; out=$(bash "$CHECK" system "$RDOC" 2>&1) || rc=$?
[ "$rc $out" = "0 (없음)" ] && pass "system: system.md 가 없으면 (없음)" || fail "system 없음 = ${rc} ${out}"
mv "$T/system.save" "$RSYS"
for args in "" "--owner" "$RDOC --frob" "$T/nope.md"; do
  rc=0
  # shellcheck disable=SC2086
  bash "$CHECK" system $args > /dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && pass "system: 인자 「${args}」 는 2" || fail "system 인자 「${args}」 = ${rc}"
done
# owner_case <label> <want rc> <want line> — runs system --owner, checks the
# answer and that no file it reads moved.
owner_case() {
  local before after rc=0 out
  before=$(reuse_sums)
  out=$(bash "$CHECK" system "$RDOC" --owner 2>&1) || rc=$?
  after=$(reuse_sums)
  [ "$rc $out" = "$2 $3" ] && pass "system --owner: $1" || fail "system --owner $1 = ${rc} ${out}"
  [ "$before" = "$after" ] && pass "system --owner: $1 — 읽는 파일이 그대로다" || fail "system --owner: $1 — 파일이 바뀌었다"
}
write_system; write_reuse 발행됨
owner_case "이 문서 사이드카가 지금 값을 고정했으면 0" 0 "이 문서의 디자인 시스템"
write_system 'art=https://claude.ai/design/p/0000-ds'
owner_case "발행으로 아티팩트 줄만 바뀌어도 0" 0 "이 문서의 디자인 시스템"
write_reuse 발행됨 "sys=$(sha_of "$RSYS")"
owner_case "사이드카 값이 전체 해시여도 0" 0 "이 문서의 디자인 시스템"
write_system
write_reuse '로컬 초안' "rec=docs/pipeline-run/RUN9.interview.md (sha256 $(printf 'w' | shasum -a 256 | awk '{print $1}'))"
owner_case "기록 sha256 이 다른 같은 문서의 사이드카여도 0" 0 "이 문서의 디자인 시스템"
write_reuse 발행됨 'owner=docs/other.md'
owner_case "다른 문서의 사이드카면 1" 1 "이 문서의 디자인 시스템 아님 — 사이드카의 owner-doc 이 이 문서가 아니다"
write_reuse 발행됨 'head=cc-visual v2'
owner_case "사이드카 머리가 cc-visual v1 이 아니면 1" 1 "이 문서의 디자인 시스템 아님 — 사이드카 머리가 cc-visual v1 이 아니다"
write_reuse 발행됨 'sys=(없음)'
owner_case "사이드카 값이 지금 다이제스트와 다르면 1" 1 "이 문서의 디자인 시스템 아님 — 디자인 시스템 다이제스트가 다르다"
write_reuse 발행됨
cp "$RTOK" "$T/tokens.save"; printf '%s\n' ':root { --c: #333; }' > "$RTOK"
owner_case "토큰 줄이 tokens.css 와 다르면 1" 1 "이 문서의 디자인 시스템 아님 — tokens.css sha256 줄이 실제 tokens.css 와 다르다"
mv "$T/tokens.save" "$RTOK"
rm -f "$RSC"
owner_case "사이드카가 없으면 1" 1 "이 문서의 디자인 시스템 아님 — 사이드카 없음"
mv "$RSYS" "$T/system.save"
owner_case "system.md 가 없으면 1" 1 "이 문서의 디자인 시스템 아님 — system.md 없음"
mv "$T/system.save" "$RSYS"
for args in "" "$RDOC" "--record $REC" "$RDOC --record" "$RDOC --record $T/nope.md"; do
  rc=0
  # shellcheck disable=SC2086
  bash "$CHECK" reuse $args > /dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && pass "reuse: 인자 「${args}」 는 2" || fail "reuse 인자 「${args}」 = ${rc}"
done

# --- system --form ------------------------------------------------------------
# form_sc <header> <document-level lines or empty> [<line in the home block>] —
# a sidecar of docs/reuse.md naming the screens home and list.
form_sc() {
  {
    echo "# 시각 디자인 연결 — docs/reuse.md"
    echo "<!-- $1; writer=visual-unattended; reader=visual; owner-doc=docs/reuse.md; origin-worktree=$RR; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: 발행됨"
    [ -z "$2" ] || printf '%s\n' "$2"
    echo
    echo "### 화면 home"
    echo "**대상 경로**: docs/visual/docs-reuse.home.html"
    [ -z "${3:-}" ] || printf '%s\n' "$3"
    echo
    echo "### 화면 list"
    echo "**대상 경로**: docs/visual/docs-reuse.list.html"
  } > "$RSC"
}
FHOME="$RR/docs/visual/docs-reuse.home.html"
FLIST="$RR/docs/visual/docs-reuse.list.html"
cp "$FHOME" "$T/fhome.keep"; cp "$FLIST" "$T/flist.keep"
# form_case <label> <want rc> <want line, a glob> — runs system --form, checks
# the answer and that no file it reads moved.
form_case() {
  local before after rc=0 out
  before=$(reuse_sums)
  out=$(bash "$CHECK" system "$RDOC" --form 2>&1) || rc=$?
  after=$(reuse_sums)
  # shellcheck disable=SC2254
  case "$rc $out" in "$2 "$3) pass "system --form: $1" ;; *) fail "system --form $1 = ${rc} ${out} (기대 $2 $3)" ;; esac
  [ "$before" = "$after" ] && pass "system --form: $1 — 읽는 파일이 그대로다" || fail "system --form: $1 — 파일이 바뀌었다"
}
V1='cc-visual v1'
form_sc "$V1" ''
form_case "화면 형식 줄이 없으면 일반" 0 '일반'
form_sc "$V1" '**화면 형식**: DC'
form_case "DC 한 줄이면 DC" 0 'DC'
form_sc "$V1" '**화면 형식**: 일반'
form_case "일반 한 줄이면 일반" 0 '일반'
form_sc "$V1" "$(printf '%s\n%s' '**화면 형식**: DC' '**화면 형식**: DC')"
form_case "줄 둘이면 일반" 0 '일반'
for v in dc 'D C' DCX '일반 DC'; do
  form_sc "$V1" "**화면 형식**: ${v}"
  form_case "값 「${v}」 는 일반" 0 '일반'
done
form_sc "$V1" "$(printf '**화면 형식**:  \tDC \t')"
form_case "앞뒤 공백이 붙은 DC 는 DC" 0 'DC'
form_sc "$V1" '' '**화면 형식**: DC'
form_case "첫 ### 블록 안에만 있는 줄은 일반" 0 '일반'
for v in '  **화면 형식**: DC' '> **화면 형식**: DC' '- **화면 형식**: DC' '**화면 형식** : DC'; do
  form_sc "$V1" "$v"
  form_case "필드 줄 꼴이 아닌 「${v}」 만 있으면 일반" 0 '일반'
done
form_sc 'cc-visual v2' '**화면 형식**: DC'
form_case "머리가 cc-visual v1 이 아니어도 필드만 읽는다" 0 'DC'
sed 's/owner-doc=docs\/reuse\.md/owner-doc=docs\/other.md/' "$RSC" > "$T/fsc" && mv "$T/fsc" "$RSC"
form_case "owner-doc 이 다른 문서여도 필드만 읽는다" 0 'DC'
form_sc "$V1" ''
printf '%s\n' '<!doctype html>' '<body>' '<x-dc>' '<p>home</p>' '</x-dc>' '</body>' > "$FHOME"
form_case "줄 없음인데 화면에 <x-dc> 가 있으면 형식 어긋남" 1 "형식 어긋남 */docs/visual/docs-reuse.home.html"
form_sc "$V1" '**화면 형식**: dc'
form_case "다른 값인데 화면에 <x-dc> 가 있으면 형식 어긋남" 1 "형식 어긋남 */docs/visual/docs-reuse.home.html"
form_sc "$V1" '**화면 형식**: DC'
form_case "DC 한 줄이면 <x-dc> 화면이어도 DC" 0 'DC'
form_sc "$V1" ''
cp "$T/fhome.keep" "$FHOME"
printf '%s\n' '<!doctype html>' '<body><X-DC class="a">' '<p>list</p>' '</X-DC></body>' > "$FLIST"
form_case "대문자 <X-DC> 도 형식 어긋남이고 그 화면 파일을 적는다" 1 "형식 어긋남 */docs/visual/docs-reuse.list.html"
printf '%s\n' '<!doctype html>' '<body><x-dc' 'class="a">' '<p>list</p>' '</x-dc></body>' > "$FLIST"
form_case "줄 끝에서 이름이 끝나는 여는 태그도 형식 어긋남" 1 "형식 어긋남 */docs/visual/docs-reuse.list.html"
printf '%s\n' '<!doctype html>' '<body><x-dc/>' '</body>' > "$FLIST"
form_case "/ 로 이름이 끝나는 여는 태그도 형식 어긋남" 1 "형식 어긋남 */docs/visual/docs-reuse.list.html"
printf '%s\n' '<!doctype html>' '<body><!-- <x-dc> -->' '<p>list</p>' '</body>' > "$FLIST"
form_case "HTML 주석 안의 <x-dc> 는 일반" 0 '일반'
printf '%s\n' '<!doctype html>' '<body><script>var s = "<x-dc>";</script>' '<p>list</p>' '</body>' > "$FLIST"
form_case "인라인 스크립트 안의 <x-dc> 는 일반" 0 '일반'
printf '%s\n' '<!doctype html>' '<body><x-dcfoo>a</x-dcfoo>' '</body>' > "$FLIST"
form_case "<x-dcfoo> 는 다른 태그라 일반" 0 '일반'
printf '%s\n' '<!doctype html>' '<body><x-dc>' '<p>list</p>' '</x-dc></body>' > "$FLIST"
mv "$FLIST" "$T/flist.moved"
form_case "<x-dc> 를 담은 화면 파일이 없으면 판정에 들지 않아 일반" 0 '일반'
printf '%s\n' '<!doctype html>' '<body><!-- 닫히지 않은 주석' > "$FLIST"
form_case "읽을 수 없는 화면 파일은 2" 2 '*'
cp "$T/flist.keep" "$FLIST"; rm -f "$T/flist.moved"
rm -f "$RSC"
form_case "사이드카가 없으면 1" 1 '사이드카 없음'
for args in "$RDOC --form --owner" "$RDOC --owner --form" "--form"; do
  rc=0
  # shellcheck disable=SC2086
  bash "$CHECK" system $args > /dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && pass "system: 인자 「${args}」 는 2" || fail "system 인자 「${args}」 = ${rc}"
done
# The field leaves the flagless and --owner outputs as they were.
write_reuse 발행됨
plain_before=$(bash "$CHECK" system "$RDOC" 2>&1; echo "rc=$?")
owner_before=$(bash "$CHECK" system "$RDOC" --owner 2>&1; echo "rc=$?")
awk '{ print } /^\*\*상태\*\*:/ { print "**화면 형식**: DC" }' "$RSC" > "$T/fsc" && mv "$T/fsc" "$RSC"
plain_after=$(bash "$CHECK" system "$RDOC" 2>&1; echo "rc=$?")
owner_after=$(bash "$CHECK" system "$RDOC" --owner 2>&1; echo "rc=$?")
[ "$plain_before" = "$plain_after" ] && [ "$owner_before" = "$owner_after" ] \
  && pass "system: 화면 형식 줄이 있어도 플래그 없는 출력과 --owner 출력이 그대로다" \
  || fail "system 출력이 바뀌었다: 「${plain_before}」→「${plain_after}」, 「${owner_before}」→「${owner_after}」"
rm -f "$RSC"

# --- confirm ------------------------------------------------------------------
# The confirmation line sits right after `**출처**`; removing it in the
# normalized digest leaves the bytes of the same file without it, so writing
# or changing it moves no sidecar's pinned value.
TOKSHA=$(sha_of "$RTOK")
WAITL='**확인**: 대기 — 문서 docs/reuse.md — 런 20261104-aaaaaaaa'
OKL="**확인**: 사람 승인 — 문서 docs/reuse.md — tokens.css sha256 ${TOKSHA} — 사람 답 S2P#2.md — 런 20261104-aaaaaaaa — 2026-11-04T09:00:00Z"
OTHERL="**확인**: 사람 승인 — 문서 docs/other.md — tokens.css sha256 ${TOKSHA} — 사람 답 S2P#2.md — 런 20261104-aaaaaaaa — 2026-11-04T09:00:00Z"
write_system; plain=$(bash "$CHECK" system "$RDOC")
write_system "conf=${WAITL}"; withw=$(bash "$CHECK" system "$RDOC")
write_system "conf=${OKL}"; witho=$(bash "$CHECK" system "$RDOC")
[ "$plain" = "$withw" ] && [ "$plain" = "$witho" ] \
  && pass "system: 출처 다음 확인 줄은 정규화 다이제스트를 바꾸지 않는다" \
  || fail "system: 확인 줄이 정규화 다이제스트를 바꿨다 (${plain:0:12} / ${withw:0:12} / ${witho:0:12})"
write_system; cp "$RSYS" "$T/sys.plain"
write_system "conf=${WAITL}"
nl_plain=$(LC_ALL=C awk '{ if (w > 0) printf "\n"; printf "%s", $0; w++ } END { if (w > 0) printf "\n" }' "$T/sys.plain" | shasum -a 256 | awk '{print $1}')
nl_conf=$(LC_ALL=C awk 'index($0, "**확인**: ") == 1 { next } { if (w > 0) printf "\n"; printf "%s", $0; w++ } END { if (w > 0) printf "\n" }' "$RSYS" | shasum -a 256 | awk '{print $1}')
[ "$nl_plain" = "$nl_conf" ] && [ "$nl_plain" = "$(sha_of "$T/sys.plain")" ] \
  && pass "system: 출처 다음 확인 줄을 지운 바이트는 줄 없는 같은 파일의 바이트와 같다" \
  || fail "system: 확인 줄을 지운 바이트가 줄 없는 파일과 다르다"
printf '**확인**: 대기 — 문서 docs/reuse.md — 런 R1\n# DS\n' > "$RSYS"
first=$(bash "$CHECK" system "$RDOC"); printf '# DS\n' > "$RSYS"
[ "$first" = "$(sha_of "$RSYS")" ] && pass "system: 1행 확인 줄을 지워도 앞에 개행이 남지 않는다" || fail "system: 1행 확인 줄 제거가 바이트를 바꿨다"
confirm_case() { # <label> <want>
  local rc=0 out
  out=$(bash "$CHECK" confirm "$RDOC" 2>&1) || rc=$?
  [ "$rc $out" = "0 $2" ] && pass "confirm: $1" || fail "confirm $1 = ${rc} ${out}"
}
# Account canvas lines sit after `**tokens.css sha256**`; the normalized
# digest drops them and the confirmation reading never looks at them, so
# adding or updating one moves neither.
add_canvas() { # <line> — insert after the tokens line of system.md
  LC_ALL=C awk -v l="$1" '{ print } index($0, "**tokens.css sha256**: ") == 1 { print l }' "$RSYS" > "$RSYS.new"
  mv "$RSYS.new" "$RSYS"
}
CANVA="**계정 캔버스**: a.user@example.com · https://claude.ai/design/p/0000-ds-a · tokens.css sha256 ${TOKSHA}"
write_system "conf=${OKL}"; base_norm=$(bash "$CHECK" system "$RDOC"); base_conf=$(bash "$CHECK" confirm "$RDOC")
add_canvas "$CANVA"
grep -qxF "$CANVA" "$RSYS" || fail "system: 계정 캔버스 줄 픽스처가 써지지 않았다"
add_norm=$(bash "$CHECK" system "$RDOC"); add_conf=$(bash "$CHECK" confirm "$RDOC")
add_canvas "**계정 캔버스**: b.user@example.com · https://claude.ai/design/p/0000-ds-b · tokens.css sha256 $(printf '%064d' 0)"
two_norm=$(bash "$CHECK" system "$RDOC"); two_conf=$(bash "$CHECK" confirm "$RDOC")
[ "$base_norm" = "$add_norm" ] && [ "$base_norm" = "$two_norm" ] \
  && pass "system: 계정 캔버스 줄을 더하거나 고쳐도 정규화 다이제스트가 그대로다" \
  || fail "system: 계정 캔버스 줄이 정규화 다이제스트를 바꿨다 (${base_norm:0:12} / ${add_norm:0:12} / ${two_norm:0:12})"
[ "$base_conf" = '사람 승인 — 문서 docs/reuse.md' ] && [ "$add_conf" = "$base_conf" ] && [ "$two_conf" = "$base_conf" ] \
  && pass "confirm: 계정 캔버스 줄을 더하거나 고쳐도 확인 판독이 그대로다" \
  || fail "confirm: 계정 캔버스 줄이 확인 판독을 바꿨다 (${base_conf} / ${add_conf} / ${two_conf})"
# The feature and intent lines are dropped the same way; a lift line is not.
write_system "conf=${OKL}"
add_canvas "**의도 표현**: pill-button — 손에 쥐는 물건처럼 — 사람"
add_canvas "**특징**: 순서가 한눈에 보인다 — 저자 제안"
one_norm=$(bash "$CHECK" system "$RDOC")
write_system "conf=${OKL}"
add_canvas "**특징**: 다른 특징 — 사람"
alt_norm=$(bash "$CHECK" system "$RDOC"); alt_conf=$(bash "$CHECK" confirm "$RDOC")
[ "$base_norm" = "$one_norm" ] && [ "$base_norm" = "$alt_norm" ] && [ "$base_conf" = "$alt_conf" ] \
  && pass "system: 특징·의도 표현 줄을 더하거나 고쳐도 정규화 다이제스트와 확인 판독이 그대로다" \
  || fail "system: 특징·의도 표현 줄이 다이제스트를 바꿨다 (${base_norm:0:12} / ${one_norm:0:12} / ${alt_norm:0:12})"
add_canvas "**금지 해제**: gradient-text — 로고"
[ "$base_norm" != "$(bash "$CHECK" system "$RDOC")" ] \
  && pass "system: 다른 줄을 더하면 정규화 다이제스트가 달라진다" || fail "system: 금지 해제 줄을 더해도 다이제스트가 같다"
write_system
confirm_case "확인 줄이 없으면 확인 없음" "확인 없음"
write_system "conf=${WAITL}"
confirm_case "대기 줄" "확인 대기 — 문서 docs/reuse.md"
write_system "conf=${OKL}"
confirm_case "사람 승인 줄" "사람 승인 — 문서 docs/reuse.md"
write_system "conf=**확인**: 사람 승인 — 문서 docs/reuse.md"
confirm_case "꼬리 없는 사람 승인 줄은 형식 오류" "확인 형식 오류"
write_system "conf=**확인**: 됨"
confirm_case "두 꼴 밖의 줄은 형식 오류" "확인 형식 오류"
write_system "conf=${WAITL}
${OKL}"
confirm_case "확인 줄이 둘이면 형식 오류" "확인 형식 오류"
write_system "conf=- ${WAITL}"
confirm_case "글머리표를 단 확인 줄은 형식 오류" "확인 형식 오류"
write_system "conf=  ${WAITL}"
confirm_case "앞에 공백을 둔 확인 줄은 형식 오류" "확인 형식 오류"
write_system "conf=**확인**:대기 — 문서 docs/reuse.md — 런 20261104-aaaaaaaa"
confirm_case "콜론 뒤 공백이 없는 확인 줄은 형식 오류" "확인 형식 오류"
write_system "conf=${OKL}"
cp "$RTOK" "$T/tokens.save"; printf '%s\n' ':root { --c: #555; }' > "$RTOK"
confirm_case "승인 줄의 tokens.css 값이 실제 파일과 다르면 확인 대기" "확인 대기 — 문서 docs/reuse.md"
rm -f "$RTOK"
confirm_case "승인 줄이 있어도 tokens.css 가 없으면 확인 대기" "확인 대기 — 문서 docs/reuse.md"
mv "$T/tokens.save" "$RTOK"
mv "$RSYS" "$T/system.save"
confirm_case "system.md 가 없으면 확인 없음" "확인 없음"
mv "$T/system.save" "$RSYS"
rc=0; bash "$CHECK" confirm > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "confirm: 인자가 없으면 2" || fail "confirm 인자 없음 = ${rc}"
# A reusable design system still waits when its line says so.
write_system; write_reuse 발행됨; write_system "conf=${WAITL}"
reuse_case "대기 줄이 있어도 재사용 판정은 그대로" 0 "재사용 발행됨"
confirm_case "재사용이 성립하는 디자인 시스템에서도 대기 줄이면 확인 대기" "확인 대기 — 문서 docs/reuse.md"

# --- system --owner widened by the confirmation line ---------------------------
write_system; write_reuse 발행됨 'sys=(없음)'; write_system "conf=${OKL}"
owner_case "사람 승인 줄이 이 문서면 옛 디자인 시스템을 고정한 사이드카여도 0" 0 "이 문서의 디자인 시스템 — 사람 확인"
write_system "conf=${OTHERL}"
owner_case "사람 승인 줄이 다른 문서면 같은 사이드카에서 1" 1 "이 문서의 디자인 시스템 아님 — 디자인 시스템 다이제스트가 다르다"
rm -f "$RSC"
write_system "conf=${WAITL}"
owner_case "대기 줄이 이 문서여도 사이드카 판정을 따른다" 1 "이 문서의 디자인 시스템 아님 — 사이드카 없음"
write_system "conf=${OKL}"
owner_case "사람 승인 줄이 이 문서면 사이드카가 없어도 0" 0 "이 문서의 디자인 시스템 — 사람 확인"
write_system "conf=${OTHERL}"
owner_case "다른 문서 키면 사이드카 없음으로 1" 1 "이 문서의 디자인 시스템 아님 — 사이드카 없음"
write_system "conf=${OKL}"
cp "$RTOK" "$T/tokens.save"; printf '%s\n' ':root { --c: #444; }' > "$RTOK"
owner_case "승인 줄의 tokens.css 값과 실제 파일이 다르면 넓히지 않고 사이드카 판정으로 1" 1 "이 문서의 디자인 시스템 아님 — 사이드카 없음"
mv "$T/tokens.save" "$RTOK"

# --- system-users -------------------------------------------------------------
# Other documents' sidecars pinning the current design system, or the --also
# digest; this document's own sidecar is never listed.
write_system
CUR=$(bash "$CHECK" system "$RDOC")
OLD=$(printf 'old' | shasum -a 256 | awk '{print $1}')
write_user() { # <slug> <owner> <state> <sys> [approval]
  {
    echo "# 시각 디자인 연결 — $2"
    echo "<!-- cc-visual v1; writer=visual-unattended; reader=visual; owner-doc=$2; origin-worktree=$RR; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: $3"
    echo "**디자인 시스템 sha256**: $4"
    [ -z "${5:-}" ] || echo "**구현 승인**: $5"
  } > "$RR/docs/visual/$1.md"
}
users() { local rc=0 out; out=$(bash "$CHECK" system-users "$RDOC" "$@" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
got=$(users)
[ "$got" = "0 없음" ] && pass "system-users: 다른 문서 사이드카가 없으면 없음" || fail "system-users 없음 = ${got}"
write_reuse 발행됨
write_user docs-a docs/a.md 발행됨 "$CUR" "2026-11-04T00:00:00Z — 입력 묶음 x"
write_user docs-b docs/b.md '검토 통과' "$OLD"
got=$(users)
[ "$got" = "0 docs/a.md — 상태 발행됨 — 구현 승인 있음" ] && pass "system-users: 지금 값을 고정한 다른 문서만 찍고 이 문서는 뺀다" || fail "system-users = ${got}"
got=$(users --also "$OLD")
[ "$got" = "0 docs/a.md — 상태 발행됨 — 구현 승인 있음
docs/b.md — 상태 검토 통과 — 구현 승인 없음" ] && pass "system-users: --also 값을 고정한 문서도 찍는다" || fail "system-users --also = ${got}"
rc=0; bash "$CHECK" system-users "$RDOC" --also nothex > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "system-users: --also 가 16진수가 아니면 2" || fail "system-users --also 형식 = ${rc}"
rm -f "$RR/docs/visual/docs-a.md" "$RR/docs/visual/docs-b.md"

# --- approval never reads the confirmation line --------------------------------
# The interactive skill keeps working over a waiting design system; only the
# unattended consumers apply the waiting verdict.
printf '**확인**: 대기 — 문서 docs/other.md — 런 R1\n' > "$R/docs/visual-system/system.md"
printf '%s\n' '<!doctype html><p>home</p>' > "$R/docs/visual/docs-feature.home.html"
write_sidecar 발행됨 "${APL}"
got=$(approval)
[ "$got" = "0 승인 유효 ${B:0:12}" ] && pass "approval: 대기 줄이 있어도 묶음이 같으면 유효" || fail "approval 대기 = ${got}"
printf '**확인**: 엉망\n' > "$R/docs/visual-system/system.md"
got=$(approval)
[ "$got" = "0 승인 유효 ${B:0:12}" ] && pass "approval: 확인 형식 오류도 판정에 쓰지 않는다" || fail "approval 형식 오류 = ${got}"
rm -f "$R/docs/visual-system/system.md"
got=$(approval)
[ "$got" = "0 승인 유효 ${B:0:12}" ] && pass "approval: 확인 줄이 없으면 그대로 유효" || fail "approval 확인 없음 = ${got}"

# --- run-state -----------------------------------------------------------------
RS_RID=20261104-bbbbbbbb
RS_DIR="$T/run/$RS_RID"; mkdir -p "$RS_DIR/halt"
RS_LED="$T/ledger/$RS_RID.md"; mkdir -p "$T/ledger"
RS_MAN="$T/manifest.md"
rs_manifest() { # <skill of the second step>
  {
    echo '## 실행 계획'
    echo '```json'
    printf '{"steps":[{"id":"S2V","skill":"visual"},{"id":"S2P","skill":"%s"}]}\n' "$1"
    echo '```'
  } > "$RS_MAN"
}
rs_halt() { # <attempt> <step> [extra line]
  {
    echo "**스텝**: $2"
    [ -z "${3:-}" ] || echo "$3"
  } > "$RS_DIR/halt/S2P#$1.md"
}
rs_answer() { # <attempt> <by> <option>
  echo "- \`중단 답\` | 중단 기록=$RS_DIR/halt/S2P#$1.md | 답한 주체=$2 | 선택지=$3" >> "$RS_LED"
}
run_state() { local rc=0 out; out=$(bash "$CHECK" run-state "$RDOC" --run-dir "$RS_DIR" --ledger "$RS_LED" --manifest "$RS_MAN" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
write_system
rs_manifest visual; : > "$RS_LED"
got=$(run_state)
[ "$got" = "0 S2P 없음
디자인-시스템-판정 기록 없음
디자인-시스템-판정 사람 답 없음
시각-판정 기록 없음
시각-판정 사람 답 없음
수정 횟수 0
확인 확인 없음" ] && pass "run-state: 기록이 없으면 일곱 줄 모두 없음" || fail "run-state 빈 런 = ${got}"
rs_manifest visual-publish
rs_halt 1 '디자인-시스템-판정 — 제시'
rs_answer 1 사람 '수정 요청'
rs_halt 2 '디자인-시스템-판정 — 제시' '- 입력 없음=S2P#1.md'
rs_answer 2 사람 '수정 요청'
rs_halt 3 '디자인-시스템-판정 — 제시'
rs_answer 3 좌석 '승인'
rs_halt 4 '시각-판정'
rs_answer 4 사람 '디자인 시스템 다시 열기'
write_system "conf=${WAITL}"
got=$(run_state)
[ "$got" = "0 S2P 있음
디자인-시스템-판정 기록 S2P#3.md
디자인-시스템-판정 사람 답 없음
시각-판정 기록 S2P#4.md
시각-판정 사람 답 디자인 시스템 다시 열기
수정 횟수 2
확인 확인 대기 — 문서 docs/reuse.md" ] && pass "run-state: 최신 기록·사람 답·입력 없음을 뺀 수정 횟수·확인 상태" || fail "run-state = ${got}"
mkdir -p "$T/ledger2"; RS_OTHER="$T/ledger2/other.md"; cp "$RS_LED" "$RS_OTHER"
got=$(bash "$CHECK" run-state "$RDOC" --run-dir "$RS_DIR" --ledger "$RS_OTHER" --manifest "$RS_MAN" 2>&1 | sed -n 6p)
[ "$got" = "수정 횟수 0" ] && pass "run-state: 이 런의 원장이 아니면 답 행을 읽지 않는다" || fail "run-state 다른 원장 = ${got}"
rc=0; bash "$CHECK" run-state "$RDOC" --run-dir "$RS_DIR" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "run-state: 인자가 모자라면 2" || fail "run-state 인자 = ${rc}"
write_system

# --- direction -----------------------------------------------------------------
# The candidate record of the direction phase, in the same repository as the
# cases above. `DV_*` shape the record `write_dir` writes; `dir_reset` puts
# them back to a clean three-candidate round.
DV="$RR/docs/visual-direction"; mkdir -p "$DV"
DVR="$DV/docs-reuse.md"
DV_ID=20261105-cccccccc
dv_files() { # <id> [notok] — the candidate's files
  printf '<!doctype html><p>%s</p>\n' "$1" > "$DV/docs-reuse.$1.html"
  [ -z "${2:-}" ] || return 0
  printf ':root { --k: "%s"; }\n' "$1" > "$DV/docs-reuse.$1.tokens.css"
  printf '# %s\n' "$1" > "$DV/docs-reuse.$1.tokens.md"
}
dv_sha() { if [ -f "$DV/docs-reuse.$1" ]; then sha_of "$DV/docs-reuse.$1"; else echo "$2"; fi; }
dv_block() { # <id> <구성> <밀도> <위계> <색 성격> [바탕]
  echo
  echo "### 후보 $1"
  echo "**한 줄 설명**: 후보 $1"
  echo "**구성**: $2"
  echo "**밀도**: $3"
  echo "**위계**: $4"
  echo "**색 성격**: $5"
  echo "**바탕**: ${6:-없음}"
  echo "**화면 sha256**: $(dv_sha "$1.html" '(없음)')"
  echo "**tokens.css sha256**: $(dv_sha "$1.tokens.css" 없음)"
  echo "**tokens.md sha256**: $(dv_sha "$1.tokens.md" 없음)"
  echo "**남은 발견**: 없음"
}
dv_select() { # <id> [answer] [run]
  echo "**선택**: 후보 $1 — 화면 sha256 $(dv_sha "$1.html" 없음) — tokens.css sha256 $(dv_sha "$1.tokens.css" 없음) — 사람 답 ${2:-S2P#1.md} — 런 ${3:-$DV_ID} — 2026-11-05T01:02:03Z"
}
dir_reset() {
  rm -f "$DV"/*
  DV_KIND=cc-visual-direction; DV_OWNER=docs/reuse.md; DV_STATE=대기; DV_RUN=$DV_ID
  DV_IN=$(printf 'x' | shasum -a 256 | awk '{print $1}'); DV_DS=신규; DV_SEL=''
  DV_REP='home — 오래 머무는 화면'; DV_PRIOR=없음
  dv_files 1-A; dv_files 1-B; dv_files 1-C
  DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 파랑; dv_block 1-B 한단 느슨 사진 초록; dv_block 1-C 단계 한묶음 제목 노랑)
}
write_dir() {
  {
    echo "<!-- ${DV_KIND} v1; writer=visual; reader=visual; owner-doc=${DV_OWNER}; origin-worktree=$RR; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: ${DV_STATE}"
    echo "**런**: ${DV_RUN}"
    echo "**입력 sha256**: ${DV_IN}"
    echo "**입력 디자인 시스템**: ${DV_DS}"
    echo "**화면 목록**: home, list"
    echo "**화면 형식**: DC"
    echo "**대표 화면**: ${DV_REP}"
    echo "**디자인 시스템 처분**: 새로 만든다"
    echo "**앞선 정지 답**: ${DV_PRIOR}"
    echo "**아티팩트**: (미발행)"
    echo "**반영한 답**: 없음"
    [ -z "$DV_SEL" ] || printf '%s\n' "$DV_SEL"
    printf '%s\n' "$DV_BLOCKS"
  } > "$DVR"
}
direction() { local rc=0 out; out=$(bash "$CHECK" direction "$RDOC" "$@" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
dir_line() { bash "$CHECK" direction "$RDOC" "${@:2}" 2>&1 | sed -n "$1p"; }
dir_state_case() { # <name> <expected first line>
  local got; write_dir; got=$(direction | sed -n 1p)
  [ "$got" = "0 후보 상태 $2" ] && pass "direction: $1" || fail "direction $1 = ${got}"
}

dir_reset
DV_NONE='런 없음
입력 안 봄
회차 없음
후보 없음
선택 없음
선택 화면 없음
선택 tokens.css 없음
선택 사람 답 없음
선택 런 없음'
got=$(direction)
[ "$got" = "0 후보 상태 없음
${DV_NONE}" ] && pass "direction: 기록이 없으면 열 줄 모두 없음" || fail "direction 기록 없음 = ${got}"
write_dir
got=$(direction)
[ "$got" = "0 후보 상태 대기
런 ${DV_ID}
입력 안 봄
회차 1
후보 1-A, 1-B, 1-C
선택 없음
선택 화면 없음
선택 tokens.css 없음
선택 사람 답 없음
선택 런 없음" ] && pass "direction: 대기 기록의 열 줄" || fail "direction 대기 = ${got}"
rm -f "$DV"/docs-reuse.1-*
DV_STATE='만드는 중'
DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 파랑; dv_block 1-B 한단 느슨 사진 초록; dv_block 1-C 단계 한묶음 제목 노랑)
write_dir
[ "$(direction | sed -n 1p)|$(dir_line 5)" = "0 후보 상태 만드는 중|후보 없음" ] && pass "direction: 저자를 띄우기 전의 방향 설명만으로도 형식이 선다" || fail "direction 만드는 중 = $(direction)"
# A round opened with its head alone: the earlier round's standing candidates are
# not its own, and the design system value on the head is not theirs either.
opened_case() { # <name> <회차>
  local got; write_dir; got="$(dir_line 1)|$(dir_line 4)|$(dir_line 5)|$(dir_line 6)"
  [ "$got" = "후보 상태 만드는 중|회차 $2|후보 없음|선택 없음" ] && pass "direction: $1" || fail "direction $1 = ${got}"
}
dir_reset; DV_STATE='만드는 중'; DV_REP='(미정)'
opened_case "머리만 쓴 새 회차는 다음 번호이고 앞 회차의 후보를 내지 않는다" 2
DV_DS=기존; DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 파랑; dv_block 1-B 한단 촘촘 금액 초록; dv_block 1-C 단계 한묶음 제목 노랑)
opened_case "머리만 쓴 기존 회차가 앞 신규 회차의 축을 형식 오류로 만들지 않는다" 2
DV_BLOCKS=''
opened_case "앞 회차가 없으면 머리만 쓴 회차는 1" 1
dir_reset; DV_STATE='만드는 중'; write_dir
[ "$(dir_line 4)|$(dir_line 5)" = "회차 1|후보 1-A, 1-B, 1-C" ] && pass "direction: 대표 화면을 적은 만드는 중 회차는 제 후보를 낸다" || fail "direction 만드는 중 후보 = $(direction)"
dir_reset; DV_STATE=선택됨; DV_SEL=$(dv_select 1-B); write_dir
got=$(direction)
[ "$got" = "0 후보 상태 선택됨
런 ${DV_ID}
입력 안 봄
회차 1
후보 1-A, 1-B, 1-C
선택 1-B
선택 화면 $(sha_of "$DV/docs-reuse.1-B.html")
선택 tokens.css $(sha_of "$DV/docs-reuse.1-B.tokens.css")
선택 사람 답 S2P#1.md
선택 런 ${DV_ID}" ] && pass "direction: 선택됨 기록의 선택 줄" || fail "direction 선택됨 = ${got}"
got=$(direction --chosen)
[ "$got" = "0 $(cd "$DV" && pwd -P)/docs-reuse.1-B.html
$(cd "$DV" && pwd -P)/docs-reuse.1-B.tokens.css
$(cd "$DV" && pwd -P)/docs-reuse.1-B.tokens.md" ] && pass "direction --chosen: 고른 후보의 세 파일만 낸다" || fail "direction --chosen = ${got}"
DV_RUN=대화형; DV_SEL=$(dv_select 1-B 대화형 대화형); write_dir
[ "$(dir_line 2)|$(dir_line 9)|$(dir_line 10)" = "런 대화형|선택 사람 답 대화형|선택 런 대화형" ] && pass "direction: 대화형 선택" || fail "direction 대화형 = $(direction)"

# Candidates of an existing design system carry no token files.
dir_reset; rm -f "$DV"/*.tokens.*; DV_DS=기존
DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 '기존 토큰 그대로'; dv_block 1-B 한단 느슨 사진 '기존 토큰 그대로'; dv_block 1-C 단계 한묶음 제목 '기존 토큰 그대로')
DV_STATE=선택됨; DV_SEL=$(dv_select 1-A); write_dir
[ "$(dir_line 1)|$(dir_line 8)" = "후보 상태 선택됨|선택 tokens.css 없음" ] && pass "direction: 기존 디자인 시스템의 후보는 토큰 없이 선다" || fail "direction 기존 = $(direction)"
got=$(direction --chosen)
[ "$got" = "0 $(cd "$DV" && pwd -P)/docs-reuse.1-A.html" ] && pass "direction --chosen: 토큰 초안이 없으면 화면만 낸다" || fail "direction --chosen 기존 = ${got}"

# Malformed records: the reason is on the first line, the exit code stays 0 and
# every other line reads as nothing.
dir_reset; DV_KIND=cc-visual; dir_state_case "머리 종류가 다르면 형식 오류" "형식 오류 — 머리가 cc-visual-direction v1 이 아니다"
got=$(direction | sed 1d)
[ "$got" = "$DV_NONE" ] && pass "direction: 형식 오류면 나머지 줄은 없음" || fail "direction 형식 오류의 나머지 줄 = ${got}"
dir_reset; DV_OWNER=docs/other.md; dir_state_case "소유 문서가 다르면 형식 오류" "형식 오류 — owner-doc 이 이 문서가 아니다"
dir_reset; DV_STATE=끝남; dir_state_case "모르는 상태는 형식 오류" "형식 오류 — 상태 값이 아니다: 끝남"
dir_reset; DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 파랑; dv_block 1-B 한단 '' 사진 초록)
dir_state_case "빈 축은 형식 오류" "형식 오류 — 후보 1-B 의 방향 설명 축이 비었다: 밀도"
dir_reset; DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 파랑; dv_block 1-B 한단 느슨 사진 초록; dv_block 1-C 두단 한묶음 제목 노랑)
dir_state_case "구성이 같은 두 후보는 형식 오류" "형식 오류 — 후보 1-A 와 1-C 의 구성이 같다"
dir_reset; DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 파랑; dv_block 1-B 한단 촘촘 금액 파랑; dv_block 1-C 단계 한묶음 제목 노랑)
dir_state_case "한 축만 다른 두 후보는 형식 오류" "형식 오류 — 후보 1-A 와 1-B 가 두 축 이상에서 다르지 않다"
dir_reset; DV_BLOCKS=$(dv_block 1-A 두단 촘촘 금액 파랑; dv_block 1-B 한단 촘촘 금액 초록; dv_block 1-C 단계 한묶음 제목 노랑)
dir_state_case "새 디자인 시스템에서는 색 성격도 다른 축으로 센다" "대기"
DV_DS=기존
dir_state_case "기존 디자인 시스템에서는 색 성격을 세지 않는다" "형식 오류 — 후보 1-A 와 1-B 가 두 축 이상에서 다르지 않다"
dir_reset; DV_BLOCKS="${DV_BLOCKS}
$(dv_block 1-D 두단 촘촘 금액 파랑 '후보 1-A')"
dir_state_case "고친 후보는 바탕과 같은 축이어도 된다" "대기"
dv_looks() { # <line>... — put the lines under every 색 성격 line of the blocks
  DV_BLOCKS=$(printf '%s\n' "$DV_BLOCKS" | DV_LOOKS=$(printf '%s\n' "$@") awk '{ print } /^\*\*색 성격\*\*:/ { print ENVIRON["DV_LOOKS"] }')
}
dir_reset; dv_looks '**특징**: 번호표처럼 순서가 보인다 — 저자 제안' '**의도 표현**: pill-button — 번호표의 둥근 형태 — 사람' '**의도 표현**: own-look — 순서를 잇는다 — 저자 제안'
dir_state_case "특징과 의도 표현 줄이 있어도 형식이 선다" "대기"
[ "$(dir_line 5)" = "후보 1-A, 1-B, 1-C" ] && pass "direction: 두 줄이 있어도 뒤 필드를 그대로 읽는다" || fail "direction 두 줄 뒤 필드 = $(dir_line 5)"
dir_reset; dv_looks '**특징**:' '**의도 표현**: 꼴이 틀린 줄'
dir_state_case "특징과 의도 표현 줄의 꼴은 형식 오류가 아니다" "대기"
dir_reset; DV_BLOCKS=$(dv_block 1-a 두단 촘촘 금액 파랑)
dir_state_case "후보 id 꼴이 틀리면 형식 오류" "형식 오류 — 후보 id 가 <회차>-<글자> 꼴이 아니다: 1-a"
dir_reset; DV_BLOCKS="${DV_BLOCKS}
$(dv_block 1-A 네단 촘촘 금액 파랑)"
dir_state_case "후보 id 가 겹치면 형식 오류" "형식 오류 — 후보 id 가 두 번 나온다: 1-A"
dir_reset; DV_SEL=$(dv_select 1-A)
dir_state_case "선택됨이 아닌데 선택 줄이 있으면 형식 오류" "형식 오류 — 선택됨이 아닌데 선택 줄이 있다"
dir_reset; DV_STATE=선택됨
dir_state_case "선택됨인데 선택 줄이 없으면 형식 오류" "형식 오류 — 선택됨인데 선택 줄이 하나가 아니다"
DV_SEL="$(dv_select 1-A)
$(dv_select 1-B)"
dir_state_case "선택 줄이 둘이면 형식 오류" "형식 오류 — 선택됨인데 선택 줄이 하나가 아니다"
DV_SEL='**선택**: 후보 1-A'
dir_state_case "선택 줄의 꼴이 틀리면 형식 오류" "형식 오류 — 선택 줄의 꼴이 틀리다"
DV_SEL=$(dv_select 1-A | sed 's/후보 1-A/후보 2-A/')
dir_state_case "선택한 후보의 블록이 없으면 형식 오류" "형식 오류 — 선택한 후보의 블록이 없다"
DV_SEL=$(dv_select 1-A); write_dir; rm -f "$DV/docs-reuse.1-A.html"
got=$(direction | sed -n 1p)
[ "$got" = "0 후보 상태 형식 오류 — 선택한 후보의 파일이 없거나 sha256 이 다르다" ] && pass "direction: 선택한 후보의 화면이 없으면 형식 오류" || fail "direction 선택 화면 없음 = ${got}"
rc=0; got=$(bash "$CHECK" direction "$RDOC" --chosen 2>/dev/null) || rc=$?
[ "$rc:$got" = "1:" ] && pass "direction --chosen: 형식 오류면 아무것도 내지 않고 1" || fail "direction --chosen 형식 오류 = ${rc} ${got}"
dir_reset; DV_STATE=선택됨; DV_SEL=$(dv_select 1-A); write_dir; echo '/* x */' >> "$DV/docs-reuse.1-A.tokens.css"
got=$(direction | sed -n 1p)
[ "$got" = "0 후보 상태 형식 오류 — 선택한 후보의 파일이 없거나 sha256 이 다르다" ] && pass "direction: 선택한 후보의 토큰이 바뀌면 형식 오류" || fail "direction 선택 토큰 = ${got}"

# What a person can be shown: standing files of the current round only.
dir_reset; write_dir; echo x >> "$DV/docs-reuse.1-B.html"; rm -f "$DV/docs-reuse.1-C.tokens.md"
[ "$(dir_line 5)" = "후보 1-A" ] && pass "direction: 파일이 없거나 바뀐 후보는 내지 않는다" || fail "direction 후보 파일 = $(dir_line 5)"
dir_reset; dv_files 1-D; dv_files 1-E
DV_BLOCKS="${DV_BLOCKS}
$(dv_block 1-D 두단 느슨 금액 파랑 '후보 1-A, 1-B')
$(dv_block 1-E 한단 느슨 사진 초록 '받아 옴 — 후보 1-B')"
write_dir
[ "$(dir_line 5)" = "후보 1-A, 1-C, 1-D, 1-E" ] && pass "direction: 받아 온 후보는 바탕을 대신하고 고친 후보는 바탕과 나란히 선다" || fail "direction 받아 옴 = $(dir_line 5)"
rm -f "$DV/docs-reuse.1-E.html"
[ "$(dir_line 5)" = "후보 1-A, 1-B, 1-C, 1-D" ] && pass "direction: 받아 온 후보의 파일이 없으면 바탕이 남는다" || fail "direction 받아 옴 파일 없음 = $(dir_line 5)"
dir_reset; dv_files 10-A; dv_files 10-B; dv_files 10-C; dv_files 9-A
DV_BLOCKS="${DV_BLOCKS}
$(dv_block 9-A 아홉 느슨 표 흰색)
$(dv_block 10-A 지도 촘촘 위치 회색; dv_block 10-B 달력 느슨 날짜 분홍; dv_block 10-C 대화 한묶음 말 검정)"
write_dir
[ "$(dir_line 4)|$(dir_line 5)" = "회차 10|후보 10-A, 10-B, 10-C" ] && pass "direction: 회차는 수로 견준 가장 큰 번호이고 그 회차만 낸다" || fail "direction 회차 = $(direction)"

# --- direction --input ----------------------------------------------------------
DV_REC="$T/dv.interview.md"
# The 특징 value and the bodies of three sub-blocks; an empty value leaves the
# line or the block out. The 자리 body stands between the two compared blocks
# and holds a heading inside its fence.
dv_req_reset() {
  DV_FEAT='번호표처럼 순서가 보인다'; DV_LOOK='- pill-button — 번호표의 둥근 형태'
  DV_REFS='- 1 | 이미지 없음 | - | sha256=- | 동네 은행의 번호표'; DV_SEAT='## 펜스 안의 줄'
}
dv_sub() { [ -z "$2" ] || { echo; echo "### $1"; echo; echo '```'; printf '%s\n' "$2"; echo '```'; }; }
dv_record() { # <design system> <brand> <model value> <ban>
  {
    echo '## 요구'; echo '**브랜드**: 다른 절의 줄'
    echo '## 시각 방향'
    echo "**브랜드**: $2"; echo '**톤**: 차분함'
    [ -z "$DV_FEAT" ] || echo "**특징**: $DV_FEAT"
    echo '**레퍼런스**: 없음'
    echo "**디자인 시스템**: $1"; echo '**대상 화면**: home, list'
    echo '**플랫폼·뷰포트**: 웹 1440'; echo '**테마**: 라이트'; echo '**문구 언어**: 한국어'
    echo '**Recraft 상한**: 0장'
    dv_sub '의도한 표현' "$DV_LOOK"; dv_sub 'Recraft 자리' "$DV_SEAT"; dv_sub '레퍼런스' "$DV_REFS"
    echo; echo '### 모델값'; echo '```'; echo "ds-generate = $3 | 기본값"; echo '```'
    echo; echo '### 금지 목록'; echo '```'; echo "$4"; echo '```'
    echo '## 끝'; echo '**톤**: 다른 절의 줄'
  } > "$DV_REC"
}
DV_REQ=$(printf '%s\n' '**브랜드**: 나루' '**톤**: 차분함' '**특징**: 번호표처럼 순서가 보인다' '**레퍼런스**: 없음' '**대상 화면**: home, list' '**플랫폼·뷰포트**: 웹 1440' '**테마**: 라이트' '**문구 언어**: 한국어' \
  '### 의도한 표현' '- pill-button — 번호표의 둥근 형태' '### 레퍼런스' '- 1 | 이미지 없음 | - | sha256=- | 동네 은행의 번호표' | shasum -a 256 | awk '{print $1}')
DV_OLD_REQ=$(printf '%s\n' '**브랜드**: 나루' '**톤**: 차분함' '**레퍼런스**: 없음' '**대상 화면**: home, list' '**플랫폼·뷰포트**: 웹 1440' '**테마**: 라이트' '**문구 언어**: 한국어' | shasum -a 256 | awk '{print $1}')
input_case() { # <name> <expected>
  local got; got=$(dir_line 3 --input "$DV_REC")
  [ "$got" = "입력 $2" ] && pass "direction --input: $1" || fail "direction --input $1 = ${got}"
}
# Without system.md no design system is this document's.
rm -f "$RSYS"
dv_req_reset; dir_reset; DV_IN=$DV_REQ; write_dir
dv_record 신규 나루 fable '# 씨앗'; input_case "여덟 줄과 두 블록이 같으면 일치" 일치
dv_record 신규 나루 opus 'cream | 판단 | 크림 | -'; input_case "모델값과 금지 목록만 바뀌면 일치" 일치
dv_record 신규 다루 fable '# 씨앗'; input_case "브랜드가 바뀌면 다름" 다름
DV_FEAT='큰 숫자가 앞선다'; dv_record 신규 나루 fable '# 씨앗'; input_case "특징이 바뀌면 다름" 다름
dv_req_reset; DV_LOOK='없음'; dv_record 신규 나루 fable '# 씨앗'; input_case "의도한 표현 블록이 바뀌면 다름" 다름
dv_req_reset; DV_REFS='없음'; dv_record 신규 나루 fable '# 씨앗'; input_case "레퍼런스 블록이 바뀌면 다름" 다름
dv_req_reset; DV_SEAT='- home · 아이콘 · 번호표'; dv_record 신규 나루 fable '# 씨앗'; input_case "다른 하위 블록만 바뀌면 일치" 일치
DV_FEAT=''; DV_LOOK=''; DV_REFS=''; DV_IN=$DV_OLD_REQ; write_dir
dv_record 신규 나루 fable '# 씨앗'; input_case "없는 줄과 블록은 건너뛴다" 일치
dv_req_reset; DV_IN=$DV_REQ; write_dir
write_system
dv_record '레포 기존' 나루 fable '# 씨앗'; input_case "신규 후보에 기존 기록이고 선택이 없으면 다름" 다름
DV_STATE=선택됨; DV_SEL=$(dv_select 1-A); write_dir
input_case "선택이 있어도 디자인 시스템이 고른 것이 아니면 다름" 다름
write_system "conf=${OKL}"; input_case "선택이 있고 이 문서의 사람 승인이면 일치" 일치
write_system "conf=${OTHERL}"; input_case "다른 문서의 사람 승인이면 다름" 다름
write_system
cp "$RTOK" "$T/tokens.save"; cp "$DV/docs-reuse.1-A.tokens.css" "$RTOK"
input_case "지금 tokens.css 가 고른 후보의 것이면 일치" 일치
mv "$T/tokens.save" "$RTOK"
# An interview record that says 신규 over a design system `system --owner` gives
# to this document is compared as 기존.
dv_record 신규 나루 fable '# 씨앗'; rm -f "$RSC"
input_case "신규 후보의 선택에 신규 기록이고 이 문서의 디자인 시스템이 없으면 일치" 일치
write_system; write_reuse '검토 통과'
input_case "신규 기록이어도 이 문서의 디자인 시스템이 고른 것이 아니면 다름" 다름
write_system "conf=${OKL}"; input_case "신규 기록이고 이 문서의 사람 승인이면 일치" 일치
cp "$RTOK" "$T/tokens.save"; cp "$DV/docs-reuse.1-A.tokens.css" "$RTOK"
write_system; write_reuse '검토 통과'
input_case "신규 기록이고 이 문서의 tokens.css 가 고른 후보의 것이면 일치" 일치
mv "$T/tokens.save" "$RTOK"; write_system
dir_reset; DV_IN=$DV_REQ; DV_DS=기존; write_dir
dv_record '레포 기존' 나루 fable '# 씨앗'; input_case "기존 후보에 기존 기록이면 일치" 일치
rm -f "$RSC"
dv_record 신규 나루 fable '# 씨앗'; input_case "이 문서의 디자인 시스템이 아니면 기존 후보에 신규 기록은 다름" 다름
write_reuse '검토 통과'
input_case "이 문서의 디자인 시스템이면 기존 후보에 신규 기록도 일치" 일치
# A person's earlier stop answer decides this run's value while its case holds.
A_NEW='system-mismatch · 경우=기존·파일 없음 · 신규로 만든다 · 기록=S2V#1.md'
A_OVER='system-mismatch · 경우=owner-repo 불일치 · 새로 만들어 덮는다 · 기록=S2V#1.md'
A_USE='system-mismatch · 경우=신규·다른 문서 · 있는 디자인 시스템을 쓴다 · 기록=S2V#2.md'
A_OTHER='system-mismatch · 경우=신규·다른 문서 · 새로 만들어 덮는다 · 기록=S2V#1.md'
A_WAIT='system-mismatch · 경우=디자인 시스템 확인 대기 · 확인 대기인 채 화면을 만든다 · 기록=S2V#1.md'
prior_case() { # <name> <record's value> <interview's value> <answers> <expected>
  dir_reset; DV_IN=$DV_REQ; DV_DS=$2; DV_PRIOR=$4; write_dir
  dv_record "$3" 나루 fable '# 씨앗'; input_case "$1" "$5"
}
rm -f "$RSYS" "$RSC"
prior_case "파일이 없어 신규로 만든다고 답했으면 신규 후보에 기존 기록도 일치" 신규 '레포 기존' "$A_NEW" 일치
prior_case "claude.ai 기존도 같은 답이면 일치" 신규 'claude.ai 기존' "$A_NEW" 일치
prior_case "파일이 없어도 답이 없으면 신규 후보에 기존 기록은 다름" 신규 '레포 기존' 없음 다름
prior_case "다른 경우의 답은 파일 없음에 쓰지 않는다" 신규 '레포 기존' "$A_OVER" 다름
prior_case "있는 디자인 시스템을 쓴다는 답도 파일이 없어졌으면 쓰지 않는다" 기존 신규 "$A_USE" 다름
write_system
prior_case "신규로 만든다는 답은 system.md 가 생기면 쓰지 않는다" 신규 '레포 기존' "$A_NEW" 다름
prior_case "다른 문서의 것을 쓴다고 답했으면 기존 후보에 신규 기록도 일치" 기존 신규 "$A_USE" 일치
prior_case "여러 답 가운데 그 경우의 답을 읽는다" 기존 신규 "${A_WAIT}; ${A_USE}" 일치
prior_case "다른 문서의 것을 덮는다고 답했으면 기존 후보에 신규 기록은 다름" 기존 신규 "$A_OTHER" 다름
prior_case "같은 경우의 답이 둘이면 뒤의 것을 쓴다" 기존 신규 "${A_OTHER}; ${A_USE}" 일치
prior_case "이 레포의 system.md 에는 owner-repo 답을 쓰지 않는다" 신규 '레포 기존' "$A_OVER" 다름
mkdir -p "$T/other-repo"
awk -v r="$T/other-repo" 'NR == 2 { sub(/owner-repo=[^;]*;/, "owner-repo=" r ";") } { print }' "$RSYS" > "$T/rsys.other" && cp "$T/rsys.other" "$RSYS"
prior_case "다른 레포의 것을 덮는다고 답했으면 신규 후보에 기존 기록도 일치" 신규 '레포 기존' "$A_OVER" 일치
prior_case "다른 레포의 것에 답이 없으면 신규 후보에 기존 기록은 다름" 신규 '레포 기존' 없음 다름
prior_case "다른 레포의 것에는 다른 문서 경우의 답을 쓰지 않는다" 기존 신규 "$A_USE" 다름
write_system; write_reuse '검토 통과'
prior_case "이 문서의 것이 된 디자인 시스템은 덮는다는 답과 상관없이 기존" 기존 신규 "$A_OTHER" 일치
# A selection made in an attended call has an input of another shape.
dir_reset; DV_IN=$DV_REQ; DV_RUN=대화형; DV_STATE=선택됨; DV_SEL=$(dv_select 1-A 대화형 대화형); write_dir
input_case "대화형에서 고른 선택은 인터뷰 기록과 견주지 않는다" '안 봄'
dv_record 신규 다루 fable '# 씨앗'; input_case "대화형 선택은 기록이 달라도 안 봄" '안 봄'
printf '차분하게\n\n**대상 화면**: home, list\n' > "$DV/docs-reuse.input.md"
DV_IN=$(sha_of "$DV/docs-reuse.input.md"); write_dir
[ "$(dir_line 3 --input "$DV/docs-reuse.input.md")" = "입력 일치" ] && pass "direction --input: 대화형 선택도 방향 답 파일과는 견준다" || fail "direction 대화형 선택의 답 파일 = $(dir_line 3 --input "$DV/docs-reuse.input.md")"
echo '더' >> "$DV/docs-reuse.input.md"
[ "$(dir_line 3 --input "$DV/docs-reuse.input.md")" = "입력 다름" ] && pass "direction --input: 대화형 선택의 답 파일이 바뀌면 다름" || fail "direction 대화형 선택의 답 파일 변경"
dir_reset; printf '차분하게\n\n**대상 화면**: home, list\n' > "$DV/docs-reuse.input.md"
DV_IN=$(sha_of "$DV/docs-reuse.input.md"); DV_RUN=대화형; write_dir
[ "$(dir_line 3 --input "$DV/docs-reuse.input.md")" = "입력 일치" ] && pass "direction --input: 방향 답 파일은 전체로 견준다" || fail "direction 답 파일 = $(dir_line 3 --input "$DV/docs-reuse.input.md")"
echo '더' >> "$DV/docs-reuse.input.md"
[ "$(dir_line 3 --input "$DV/docs-reuse.input.md")" = "입력 다름" ] && pass "direction --input: 방향 답이 바뀌면 다름" || fail "direction 답 파일 변경"

# --- direction --run-dir ---------------------------------------------------------
DV_RUND="$T/run/$DV_ID"; mkdir -p "$DV_RUND/halt"
DV_LED="$T/ledger/$DV_ID.md"; : > "$DV_LED"
dv_halt() { # <attempt> <step> [extra line]
  { echo "**스텝**: $2"; [ -z "${3:-}" ] || echo "$3"; } > "$DV_RUND/halt/S2P#$1.md"
}
dv_answer() { echo "- \`중단 답\` | 중단 기록=$DV_RUND/halt/S2P#$1.md | 답한 주체=$2 | 선택지=$3" >> "$DV_LED"; }
dir_run() { bash "$CHECK" direction "$RDOC" --run-dir "$DV_RUND" --ledger "$DV_LED" 2>&1 | sed 1,10d; }
dir_reset; write_dir
[ "$(dir_run)" = "방향-판정 기록 없음
방향-판정 사람 답 없음
고치기 횟수 0
새 후보 횟수 0" ] && pass "direction: 런에 방향-판정 기록이 없으면 네 줄 모두 비었다" || fail "direction 빈 런 = $(dir_run)"
dv_halt chained-20261101-aaaaaaaa '방향-판정 — 제시'
[ "$(dir_run | sed -n 1p)" = "방향-판정 기록 없음" ] && pass "direction: 답이 넘어오지 않은 사본은 읽지 않는다" || fail "direction 답 없는 사본 = $(dir_run)"
dv_answer chained-20261101-aaaaaaaa 사람 '고치거나 섞기'
[ "$(dir_run)" = "방향-판정 기록 S2P#chained-20261101-aaaaaaaa.md
방향-판정 사람 답 고치거나 섞기
고치기 횟수 1
새 후보 횟수 0" ] && pass "direction: 앞 런에서 넘어온 사본을 읽고 횟수에도 넣는다" || fail "direction 사본 = $(dir_run)"
dv_halt 1 '방향-판정 — 제시'; dv_answer 1 사람 '후보 1-A'; dv_answer 1 사람 '새 후보'
dv_halt 2 '방향-판정 — 제시'; dv_answer 2 사람 '고치거나 섞기'
dv_halt 3 '방향-판정 — 다시 묻기' '- 입력 없음=S2P#2.md'; dv_answer 3 사람 '고치거나 섞기'
dv_halt 4 '시각-판정'; dv_answer 4 사람 '새 후보'
dv_halt 10 '방향-판정 — 제시'; dv_answer 10 좌석 '새 후보'
[ "$(dir_run)" = "방향-판정 기록 S2P#10.md
방향-판정 사람 답 없음
고치기 횟수 2
새 후보 횟수 1" ] && pass "direction: 번호가 가장 큰 기록, 마지막 사람 답, 입력 없음을 뺀 두 횟수" || fail "direction 런 = $(dir_run)"
count_case() { # <name> <고치기> <새 후보>
  local got; got=$(dir_run | sed -n 3,4p)
  [ "$got" = "고치기 횟수 $2
새 후보 횟수 $3" ] && pass "direction 횟수: $1" || fail "direction 횟수 $1 = ${got}"
}
count_reset() { rm -f "$DV_RUND"/halt/*; : > "$DV_LED"; }
count_reset
dv_halt 1 '방향-판정 — 제시'; dv_answer 1 사람 '고치거나 섞기'
dv_halt 2 '방향-판정 — 다시 묻기' '- 후보 생성 실패=S2P#1.md'; dv_answer 2 사람 '새 후보'
count_case "만들지 못한 고치기는 뺀다" 0 1
dv_halt 3 '방향-판정 — 다시 묻기' '- 후보 생성 실패=S2P#2.md'
count_case "만들지 못한 새 후보도 뺀다" 0 0
count_reset
dv_halt 1 '방향-판정 — 제시'; dv_answer 1 사람 '후보 1-A'; dv_halt 2 '방향-판정 — 제시'
count_case "고칠 점이 없는 선택은 세지 않는다" 0 0
dv_halt 2 '방향-판정 — 제시' '- 고치기로 셈=S2P#1.md'
count_case "고칠 점이 붙은 선택은 고치기로 센다" 1 0
dv_halt 3 '방향-판정 — 다시 묻기' '- 후보 생성 실패=S2P#1.md'
count_case "고치기로 셈과 후보 생성 실패가 겹치면 세지 않는다" 0 0
dv_halt 3 '방향-판정 — 다시 묻기' '- 입력 없음=S2P#1.md'
count_case "고치기로 셈과 입력 없음이 겹치면 세지 않는다" 0 0
count_reset
dv_halt 1 '방향-판정 — 제시'; dv_answer 1 사람 '거부'
dv_halt 2 '방향-판정 — 제시' '- 고치기로 셈=S2P#1.md'; dv_answer 2 사람 '고치거나 섞기'
dv_halt 3 '방향-판정 — 제시' '- 고치기로 셈=S2P#2.md'
count_case "고치기로 셈은 후보 선택에만 더하고 고치기를 두 번 세지 않는다" 1 0
count_reset
dv_halt 1 '방향-판정 — 제시'; dv_answer 1 사람 '고치거나 섞기'
dv_halt 2 '방향-판정 — 제시'; dv_answer 2 사람 '새 후보'
dv_halt 3 '방향-판정 — 제시'; dv_answer 3 사람 '후보 1-A'
dv_halt chained-20261101-aaaaaaaa '방향-판정 — 제시' '- 입력 없음=S2P#1.md / 후보 생성 실패=S2P#2.md / 고치기로 셈=S2P#3.md'
dv_answer chained-20261101-aaaaaaaa 사람 '고치거나 섞기'
count_case "넘어온 사본 안의 이름은 이 런의 기록으로 읽지 않는다" 2 1

# --- direction usage, and the other subcommands beside the candidates -----------
dir_usage() { # <name> <args…>
  local rc=0 name=$1; shift
  bash "$CHECK" direction "$@" > /dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] && pass "direction: ${name} 2" || fail "direction ${name} = ${rc}"
}
dir_usage "인자가 없으면"
dir_usage "문서가 없으면" "$RR/docs/none.md"
dir_usage "모르는 인자는" "$RDOC" --nope
dir_usage "--run-dir 만 주면" "$RDOC" --run-dir "$DV_RUND"
dir_usage "--ledger 만 주면" "$RDOC" --ledger "$DV_LED"
dir_usage "--input 파일이 없으면" "$RDOC" --input "$T/none.md"
dir_usage "--chosen 을 --input 과 함께 주면" "$RDOC" --chosen --input "$DV_REC"
rc=0; got=$(bash "$CHECK" direction "$RDOC" --chosen 2>/dev/null) || rc=$?
[ "$rc:$got" = "1:" ] && pass "direction --chosen: 선택이 없으면 아무것도 내지 않고 1" || fail "direction --chosen 선택 없음 = ${rc} ${got}"
write_reuse 발행됨
others() {
  local c rc
  for c in system confirm bundle system-users runtime-users approval stopped screen-states; do
    rc=0; echo "== $c"; bash "$CHECK" "$c" "$RDOC" 2>&1 || rc=$?; echo "rc=$rc"
  done
  run_state
}
others > "$T/dv.with"
mv "$DV" "$T/dv.keep"; others > "$T/dv.without"
if cmp -s "$T/dv.with" "$T/dv.without"; then pass "direction: 후보 디렉터리가 있어도 다른 하위 명령의 출력이 같다"; else fail "후보 디렉터리가 다른 하위 명령의 출력을 바꿨다: $(diff "$T/dv.without" "$T/dv.with" | sed -n 1,5p)"; fi
awk '/^\*\*상태\*\*/ { print; print "**방향**: 후보 1-A — 사람 답 S2P#1.md"; next } { print }' "$RSC" > "$T/rsc.dir" && cp "$T/rsc.dir" "$RSC"
others > "$T/dv.field"
if cmp -s "$T/dv.without" "$T/dv.field"; then pass "사이드카의 방향 줄은 승인과 입력 묶음을 바꾸지 않는다"; else fail "방향 줄이 출력을 바꿨다: $(diff "$T/dv.without" "$T/dv.field" | sed -n 1,5p)"; fi
write_reuse 발행됨
write_system

# --- drift-disposition ----------------------------------------------------------
# One line per drift line: a forbidden section, wording a screen-less slice
# planned or merged (only with the three run inputs and a ledger row), the
# requirement-decision section by heading or by verbatim wording, and the rest.
DD="$T/ddrepo"
mkdir -p "$DD/docs/visual"
(cd "$DD" && git init -q && git config user.email t@example.com && git config user.name t)
DDDOC="$DD/docs/dd.md"
DDSC="$DD/docs/visual/docs-dd.md"
{
  printf '# 설계\n\n## 팀이 정한 요구 결정\n\n### 요구 결정 1. 목록\n**정한 것**: 요구 문장 하나.\n\n'
  printf '## 합의된 아키텍처\n\n### 흐름\n\n첫 화면은 목록을 보인다.\n요구 문장 하나.\n슬라이스 문장.\n\n'
  printf '## 검증 기록\n\n### V1. 확인\n검증 문장.\n\n'
  printf '## 구현 슬라이싱\n\n### 슬라이스 B — 서버\n**화면**: 없음\n슬라이스 문장.\n\n### 슬라이스 C — 화면\n**화면**: home\n'
} > "$DDDOC"
DDL1='home · 흐름 · 「첫 화면은 목록을 보인다.」 → 「카드를 보인다.」'
DDL2='home · V1. 확인 · 「검증 문장.」 → 「x」'
DDL3='home · 흐름 · 「슬라이스 문장.」 → 「y」'
DDL4='home · 요구 결정 1. 목록 · 「(없음)」 → 「z」'
DDL5='home · 흐름 · 「요구 문장 하나.」 → 「w」'
DDL6='home · 구현 슬라이싱 · 「(없음)」 → 「q」'
dd_sidecar() { # <block body>
  {
    echo "# 시각 디자인 연결 — docs/dd.md"
    echo "<!-- cc-visual v1; writer=visual|visual-unattended; reader=implement,implement-unattended; owner-doc=docs/dd.md; origin-worktree=$DD; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: 발행됨"
    echo
    echo "### 화면 home"
    echo "**대상 경로**: src/home.html"
    echo
    echo "### 설계 문서 어긋남"
    printf '%s\n' "$1"
    echo "### 금지 후보"
  } > "$DDSC"
}
dd_sidecar "$(printf -- '- %s   \n- %s\n- %s\n- %s\n- %s\n- %s' "$DDL1" "$DDL2" "$DDL3" "$DDL4" "$DDL5" "$DDL6")"
DD_RID=20261130-dddddddd
DD_DIR="$T/ddrun/$DD_RID"; mkdir -p "$DD_DIR/halt"
DD_LED="$T/ddled/$DD_RID.md"; mkdir -p "$T/ddled"
dd_disp() { local rc=0 out; out=$(bash "$CHECK" drift-disposition "$DDDOC" "$@" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
TAB=$(printf '\t')
dd_want() { # <disposition of line 3>
  printf '0 1%s수정가능%s%s\n2%s금지 절 — 검증 기록%s%s\n3%s%s%s%s\n4%s요구 결정 절%s%s\n5%s요구 결정 절%s%s\n6%s금지 절 — 구현 슬라이싱%s%s' \
    "$TAB" "$TAB" "$DDL1" "$TAB" "$TAB" "$DDL2" "$TAB" "$1" "$TAB" "$DDL3" "$TAB" "$TAB" "$DDL4" \
    "$TAB" "$TAB" "$DDL5" "$TAB" "$TAB" "$DDL6"
}
got=$(dd_disp)
[ "$got" = "$(dd_want 수정가능)" ] && pass "drift-disposition: 런 인자 없이 금지 절·요구 결정 절(제목·축자)·수정가능을 가르고 줄 끝 공백을 뗀다" || fail "drift-disposition 대화형 = ${got}"
: > "$DD_LED"
got=$(dd_disp --run-dir "$DD_DIR" --ledger "$DD_LED" --manifest "$RS_MAN")
[ "$got" = "$(dd_want 수정가능)" ] && pass "drift-disposition: 원장에 계획·머지 행이 없으면 화면 없는 슬라이스 문면도 수정가능" || fail "drift-disposition 행 없음 = ${got}"
echo "- \`stage-result\` | 교대=1 | 세그먼트=C | 종류=implement | plan_sha256=$(printf 'c%.0s' $(seq 64))" >> "$DD_LED"
got=$(dd_disp --run-dir "$DD_DIR" --ledger "$DD_LED" --manifest "$RS_MAN")
[ "$got" = "$(dd_want 수정가능)" ] && pass "drift-disposition: 화면 슬라이스의 계획 행은 실패 4 를 만들지 않는다" || fail "drift-disposition 화면 슬라이스 = ${got}"
echo "- \`stage-result\` | 교대=2 | 세그먼트=B | 종류=implement | plan_sha256=$(printf 'b%.0s' $(seq 64)) | 종단 부류=정상 완료" >> "$DD_LED"
got=$(dd_disp --run-dir "$DD_DIR" --ledger "$DD_LED" --manifest "$RS_MAN")
[ "$got" = "$(dd_want '화면 없는 슬라이스 문면 — 슬라이스 B')" ] && pass "drift-disposition: 화면 없는 슬라이스의 계획 행이 있으면 그 슬라이스 본문의 문면을 가른다" || fail "drift-disposition 계획 행 = ${got}"
echo "- \`segment\` | 교대=3 | id=B | id=B | 상태=머지됨" > "$DD_LED"
got=$(dd_disp --run-dir "$DD_DIR" --ledger "$DD_LED" --manifest "$RS_MAN")
[ "$got" = "$(dd_want '화면 없는 슬라이스 문면 — 슬라이스 B')" ] && pass "drift-disposition: 머지 행만 있어도 화면 없는 슬라이스 문면" || fail "drift-disposition 머지 행 = ${got}"
dd_sidecar 없음
got=$(dd_disp)
[ "$got" = "0 " ] && pass "drift-disposition: 블록이 없음 이면 출력 없이 0" || fail "drift-disposition 없음 = ${got}"
rc=0; bash "$CHECK" drift-disposition "$DDDOC" --run-dir "$DD_DIR" > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "drift-disposition: 런 인자가 일부만 있으면 2" || fail "drift-disposition 인자 = ${rc}"

# --- scan: asset regions --------------------------------------------------------
# An expanded asset region whose bytes equal its asset file's render drops the
# token findings inside it and keeps the rest; any other asset marker is an
# `asset-region` finding.
AD="$T/assets"
mkdir -p "$AD"
cat > "$AD/docs-x.asset-home-1.svg" <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4">
<path fill="#123456" d="M0 0h4v4z"/>
<image href="https://evil.example/x.png"/>
</svg>
EOF
ASHA=$(sha_of "$AD/docs-x.asset-home-1.svg")
# asset_screen <out> <body lines between the markers file> [start sha]
asset_screen() {
  {
    echo '<!doctype html><html><head><style>.a { color: #fedcba; }</style></head><body>'
    echo "<!-- cc-asset:home-1 시작 sha256=${3:-$ASHA} -->"
    cat "$2"
    echo '<!-- cc-asset:home-1 끝 -->'
    echo '</body></html>'
  } > "$1"
}
asset_screen "$AD/docs-x.home.html" "$AD/docs-x.asset-home-1.svg"
rc=$(run_scan "$AD/ok.out" "$AD/docs-x.home.html")
inside=$(lines_of token-color "$AD/ok.out" | awk '$1 >= 2 && $1 <= 7' | tr '\n' ' ')
outside=$(lines_of token-color "$AD/ok.out" | awk '$1 == 1' | tr '\n' ' ')
[ -z "$inside" ] && pass "scan 자산 영역: 같은 바이트의 영역 안 token-color 를 버린다" || fail "scan 자산 영역 안 token-color 줄 ${inside}"
[ -n "$outside" ] && pass "scan 자산 영역: 영역 밖 token-color 는 남는다" || fail "scan 자산 영역 밖 token-color 가 사라졌다"
grep -qE '^external-ref [^ ]*:5 ' "$AD/ok.out" && pass "scan 자산 영역: 영역 안 external-ref 는 남는다" || fail "scan 자산 영역 external-ref 가 사라졌다: $(cat "$AD/ok.out")"
grep -qE '^asset-region ' "$AD/ok.out" && fail "scan 자산 영역: 맞는 영역에 asset-region" || pass "scan 자산 영역: 맞는 영역은 asset-region 이 없다"

sed 's/#123456/#654321/' "$AD/docs-x.asset-home-1.svg" > "$AD/drift.body"
asset_screen "$AD/docs-x.home.html" "$AD/drift.body"
rc=$(run_scan "$AD/drift.out" "$AD/docs-x.home.html")
if [ "$(lines_of asset-region "$AD/drift.out")" = 2 ] && [ -n "$(lines_of token-color "$AD/drift.out" | awk '$1 == 4')" ]; then
  pass "scan 자산 영역: 바이트가 다른 영역은 asset-region 이고 면제하지 않는다"
else
  fail "scan 자산 영역 다른 바이트: $(grep -E '^(asset-region|token-color) ' "$AD/drift.out" | tr '\n' ' ')"
fi
asset_screen "$AD/docs-x.home.html" "$AD/docs-x.asset-home-1.svg" 0000000000000000000000000000000000000000000000000000000000000000
rc=$(run_scan "$AD/sha.out" "$AD/docs-x.home.html")
[ "$(lines_of asset-region "$AD/sha.out")" = 2 ] && pass "scan 자산 영역: sha256 이 맞는 원본이 없으면 asset-region" || fail "scan 자산 영역 sha256: $(cat "$AD/sha.out")"
cp "$AD/docs-x.home.html" "$AD/other.home.html"
asset_screen "$AD/other.home.html" "$AD/docs-x.asset-home-1.svg"
rc=$(run_scan "$AD/slug.out" "$AD/other.home.html")
[ "$(lines_of asset-region "$AD/slug.out")" = 2 ] && pass "scan 자산 영역: 다른 슬러그의 원본은 쓰지 않는다" || fail "scan 자산 영역 슬러그: $(cat "$AD/slug.out")"
{ echo '<!doctype html><body>'; echo "<!-- cc-asset:home-1 시작 sha256=${ASHA} -->"; cat "$AD/docs-x.asset-home-1.svg"; echo '</body>'; } > "$AD/docs-x.open.html"
rc=$(run_scan "$AD/open.out" "$AD/docs-x.open.html")
[ "$(lines_of asset-region "$AD/open.out")" = 2 ] && pass "scan 자산 영역: 끝 없는 시작 표지는 asset-region" || fail "scan 자산 영역 끝 없음: $(cat "$AD/open.out")"
printf '%s\n' '<!doctype html><body>' '  <!-- cc-asset:home-1 -->' '</body>' > "$AD/docs-x.folded.html"
rc=$(run_scan "$AD/folded.out" "$AD/docs-x.folded.html")
[ "$(lines_of asset-region "$AD/folded.out")" = 2 ] && pass "scan 자산 영역: 남은 접힌 표지는 asset-region" || fail "scan 자산 영역 접힌 표지: $(cat "$AD/folded.out")"

# --- stopped ------------------------------------------------------------------
stopped() { local rc=0 out; out=$(bash "$CHECK" stopped "$DOC" 2>&1) || rc=$?; printf '%s %s' "$rc" "$(printf '%s' "$out" | tr '\n' ',')"; }
rm -f "$SC"
got=$(stopped)
[ "$got" = "0 " ] && pass "stopped: 사이드카가 없으면 빈 출력 0" || fail "stopped 사이드카 없음 = ${got}"
write_sidecar '검토 통과' -
got=$(stopped)
[ "$got" = "0 " ] && pass "stopped: 정지 블록이 없으면 빈 출력 0" || fail "stopped 블록 없음 = ${got}"
{
  echo
  echo "### 자산 정지"
  echo "- pay · 크레딧 소진 · 결제 완료 일러스트 · 잔여 2 크레딧"
  echo "- cart · 자산 거절 · 머리줄 로고 · 자산 거절 — HTTP 404"
  echo "- pay · 상한 도달 · 영수증 아이콘 · 상한 3장"
  echo
  echo "### 금지 후보"
} >> "$SC"
got=$(stopped)
[ "$got" = "0 pay,cart" ] && pass "stopped: 정지 화면 id 를 처음 나온 순서로 겹치지 않게 낸다" || fail "stopped 정상 = ${got}"
cp "$SC" "$T/stopped.ok"
for bad in "- pay · 잠깐 멈춤 · 일러스트 · 관측" "- pay · 장애 ·  · 관측" "pay · 장애 · 일러스트 · 관측" "- Pay · 장애 · 일러스트 · 관측"; do
  { cat "$T/stopped.ok"; echo; echo "### 자산 정지"; echo "$bad"; } > "$SC"
  awk 'BEGIN { n = 0 } /^### 자산 정지$/ { n++; if (n == 1) { skip = 1; next } } skip && /^### / { skip = 0 } !skip' "$SC" > "$SC.tmp" && mv "$SC.tmp" "$SC"
  got=$(stopped)
  case "$got" in "1 정지 판독 실패 — "*) pass "stopped: 꼴이 틀린 줄 「${bad}」 은 판독 실패 1" ;; *) fail "stopped 꼴 오류 「${bad}」 = ${got}" ;; esac
done
{ cat "$T/stopped.ok"; echo; echo "### 자산 정지"; echo "- list · 장애 · 목록 일러스트 · 503"; } > "$SC"
got=$(stopped)
case "$got" in "1 정지 판독 실패 — "*) pass "stopped: 정지 블록이 둘이면 판독 실패 1" ;; *) fail "stopped 두 블록 = ${got}" ;; esac
{ cat "$T/stopped.ok" | awk '/^### 자산 정지$/ { print; skip = 1; next } skip && /^### / { skip = 0 } !skip'; } > "$SC"
got=$(stopped)
case "$got" in "1 정지 판독 실패 — "*) pass "stopped: 빈 정지 블록은 판독 실패 1" ;; *) fail "stopped 빈 블록 = ${got}" ;; esac
sed 's#owner-doc=docs/feature.md#owner-doc=docs/other.md#' "$T/stopped.ok" > "$SC"
got=$(stopped)
[ "$got" = "0 " ] && pass "stopped: owner-doc 이 다른 사이드카는 빈 출력 0" || fail "stopped owner-doc = ${got}"

# --- a review-passed sidecar with no screen block --------------------------------
# Every target screen stopped: the sidecar keeps its head and the stop block,
# and the approval and reuse predicates read it as they are.
awk '/^### 화면 / { skip = 1; next } skip && /^### / { skip = 0 } !skip' "$T/stopped.ok" > "$SC"
got=$(approval)
case "$got" in "1 승인 없음 — 상태가 발행됨이 아니다 (검토 통과)"*) pass "approval: 화면 블록 없는 검토 통과 사이드카는 상태 갈래로 읽힌다" ;; *) fail "approval 화면 없음 = ${got}" ;; esac
got=$(stopped)
[ "$got" = "0 pay,cart" ] && pass "stopped: 화면 블록 없는 사이드카에서도 정지 화면을 낸다" || fail "stopped 화면 없음 = ${got}"
cp "$RSC" "$T/rsc.keep"
write_reuse '검토 통과'
awk '/^### 화면 / { skip = 1; next } skip && /^### / { skip = 0 } !skip' "$RSC" > "$RSC.tmp" && mv "$RSC.tmp" "$RSC"
{ echo; echo "### 자산 정지"; echo "- home · 도구 없음 · 머리줄 로고 · 도구 목록에 없다"; } >> "$RSC"
reuse_case "화면 블록 없는 검토 통과 사이드카는 재사용 불가" 1 "재사용 불가 — 사이드카에 화면이 없다"
cp "$T/rsc.keep" "$RSC"

# --- grammar examples of the shared contract ----------------------------------
# Print the first fenced block under `### <heading>` of the references file.
example_block() {
  awk -v want="### $2" '
    /^```/ { if (infence) { if (grab) { done = 1; exit } ; infence = 0; next }
             infence = 1; if (armed) { grab = 1; armed = 0 } ; next }
    infence { if (grab) print; next }
    /^### / { armed = ($0 == want); next }
    END { if (!done) exit 3 }
  ' "$1"
}
if [[ ! -f "$REFS" ]]; then
  fail "공유 계약 파일이 없다: $REFS"
else
  if example_block "$REFS" '사이드카 예시' > "$T/ex.sidecar"; then
    pass "공유 계약에 사이드카 예시가 있다"
    G="$T/grepo"
    mkdir -p "$G/docs/visual"
    (cd "$G" && git init -q)
    key=$(sed -n '2p' "$T/ex.sidecar" | sed -nE 's/^<!-- cc-visual v1;.*owner-doc=([^;]*);.*$/\1/p')
    h1=$(sed -n '1p' "$T/ex.sidecar")
    case "$h1" in
      '# 시각 디자인 연결 — '*) pass "사이드카 예시의 1행은 사람이 읽는 H1" ;;
      *) fail "사이드카 예시의 1행이 H1 이 아니다" ;;
    esac
    if [ -z "$key" ]; then
      fail "사이드카 예시의 2행 기계 머리에서 owner-doc 을 읽지 못했다"
    else
      mkdir -p "$G/$(dirname "$key")"
      printf '%s\n' '# 예시 설계' > "$G/$key"
      gslug=$(printf '%s' "${key%.md}" | tr '/' '-')
      for id in $(sed -nE 's/^### 화면 ([^[:space:]]+)[[:space:]]*$/\1/p' "$T/ex.sidecar"); do
        printf '<!doctype html><p>%s</p>\n' "$id" > "$G/docs/visual/${gslug}.${id}.html"
      done
      cp "$T/ex.sidecar" "$G/docs/visual/${gslug}.md"
      rc=0; bash "$CHECK" approval "$G/$key" > "$T/ex.ap" 2>&1 || rc=$?
      case "$(head -n 1 "$T/ex.ap")" in
        "승인 무효 — 입력 묶음이 달라졌다 (화면 "*) pass "사이드카 예시의 화면 승인 줄은 형식 검사를 지나 화면 입력 대조까지 간다" ;;
        *) fail "사이드카 예시의 approval = $(head -n 1 "$T/ex.ap")" ;;
      esac
      for id in $(sed -nE 's/^### 화면 ([^[:space:]]+)[[:space:]]*$/\1/p' "$T/ex.sidecar"); do
        GB=$(bash "$CHECK" bundle "$G/$key" --screen "$id")
        awk -v h="### 화면 $id" -v v=" — 화면 입력 ${GB} — " '
          /^### / { on = ($0 == h) }
          on { sub(/ — 화면 입력 [0-9a-f]+ — /, v) }
          { print }
        ' "$G/docs/visual/${gslug}.md" > "$T/ex.fit" && cp "$T/ex.fit" "$G/docs/visual/${gslug}.md"
      done
      rc=0; got=$(bash "$CHECK" approval "$G/$key" 2>&1) || rc=$?
      case "$rc:$got" in "0:승인 유효 "*) pass "사이드카 예시는 화면 입력을 맞추면 승인 유효로 읽힌다" ;; *) fail "맞춘 사이드카 예시의 approval = ${rc} ${got}" ;; esac
      if grep -qE '^### 자산 [a-z0-9-]+$' "$T/ex.sidecar"; then
        pass "사이드카 예시에 자산 블록이 있다"
      else
        fail "사이드카 예시에 ### 자산 <자산 id> 블록이 없다"
      fi
      ex_stop=$(sed -nE 's/^- ([a-z0-9-]+) · .*$/\1/p' "$T/ex.sidecar" | sed -n '1p')
      rc=0; got=$(bash "$CHECK" stopped "$G/$key" 2>&1) || rc=$?
      [ -n "$ex_stop" ] && [ "$rc:$got" = "0:${ex_stop}" ] && pass "사이드카 예시의 자산 정지 블록을 stopped 가 읽는다 (${got})" || fail "사이드카 예시의 stopped = ${rc} ${got}"
      cand=$(grep -E '^- `' "$T/ex.sidecar" | sed -n '1p' || true)
      if [ -z "$cand" ]; then
        fail "사이드카 예시에 금지 후보 줄이 없다"
      else
        mkdir -p "$T/xdg/cc-cmds"
        cp "$SEED" "$T/xdg/cc-cmds/visual-bans"
        rc=0; env -u CC_PIPELINE_RUN_ID XDG_CONFIG_HOME="$T/xdg" bash "$CONFIG" append "$cand" > "$T/ex.append" 2>&1 || rc=$?
        [ "$rc" = 0 ] && pass "사이드카 예시의 금지 후보 줄을 visual-config.sh append 가 받는다" || fail "금지 후보 예시 append 종료 ${rc}: $(cat "$T/ex.append")"
      fi
    fi
  else
    fail "공유 계약에 '### 사이드카 예시' 아래 코드 블록이 없다"
  fi
  if example_block "$REFS" '금지 해제 예시' > "$T/ex.lift"; then
    lid=$(sed -nE 's/^\*\*금지 해제\*\*:[[:space:]]*([a-z0-9-]+)[[:space:]]+—.*$/\1/p' "$T/ex.lift" | sed -n '1p')
    rc=$(run_scan "$T/ex.lift.out" "$T/bans.html" --bans "$T/bans.list" --lifts "$T/ex.lift")
    if [ -n "$lid" ] && grep -qxF "# 금지 해제: ${lid}" "$T/ex.lift.out"; then
      pass "금지 해제 예시를 scan --lifts 가 읽는다 (${lid})"
    else
      fail "금지 해제 예시를 scan --lifts 가 읽지 못했다"
    fi
    iid=$(sed -nE 's/^\*\*의도 표현\*\*: ([a-z0-9-]+) — .* — (사람|저자 제안)$/\1(\2)/p' "$T/ex.lift" | sed -n '1p')
    if [ -n "$iid" ] && grep -qxF "# 의도 통과: ${iid}" "$T/ex.lift.out" && grep -qxF '# 의도 무시: 없음' "$T/ex.lift.out"; then
      pass "같은 예시의 의도 표현 줄을 scan --lifts 가 읽는다 (${iid})"
    else
      fail "예시의 의도 표현 줄을 scan --lifts 가 읽지 못했다"
    fi
    grep -qE '^\*\*특징\*\*: .+ — (사람|저자 제안)$' "$T/ex.lift" && pass "같은 예시에 특징 줄이 있다" || fail "예시에 특징 줄이 없다"
  else
    fail "공유 계약에 '### 금지 해제 예시' 아래 코드 블록이 없다"
  fi
  if example_block "$REFS" '후보 기록 예시' > "$T/ex.dir"; then
    G="$T/grepo"
    key=$(sed -n '1p' "$T/ex.dir" | sed -nE 's/^<!-- cc-visual-direction v1;.*owner-doc=([^;]*);.*$/\1/p')
    if [ -z "$key" ]; then
      fail "후보 기록 예시의 1행 기계 머리에서 owner-doc 을 읽지 못했다"
    else
      mkdir -p "$G/$(dirname "$key")" "$G/docs/visual-direction"
      [ -d "$G/.git" ] || (cd "$G" && git init -q)
      [ -f "$G/$key" ] || printf '%s\n' '# 예시 설계' > "$G/$key"
      cp "$T/ex.dir" "$G/docs/visual-direction/$(printf '%s' "${key%.md}" | tr '/' '-').md"
      got=$(bash "$CHECK" direction "$G/$key" 2>&1 | sed -n '1,4p')
      [ "$got" = "후보 상태 대기
런 20261011-0a1b2c3d
입력 안 봄
회차 1" ] && pass "후보 기록 예시를 direction 이 형식 오류 없이 읽는다" || fail "후보 기록 예시의 direction = ${got}"
    fi
  else
    fail "공유 계약에 '### 후보 기록 예시' 아래 코드 블록이 없다"
  fi
fi

# --- scan-new -----------------------------------------------------------------
# The candidate findings a baseline scan does not have: keyed by rule id, the
# screen file's base name and the line text, paired by rule id inside a diff
# hunk of the two screen files, and taken off a multiset outside one.
SN="$T/scannew"
mkdir -p "$SN/b" "$SN/c" "$SN/other"
snew() { # <out> <args...> — prints rc
  local out=$1 rc=0
  shift
  bash "$CHECK" scan-new "$@" > "$out" 2> "$out.err" || rc=$?
  echo "$rc"
}
# sn_files <baseline screen lines> <candidate screen lines> — home.html in b/ and c/.
sn_files() { printf '%s\n' "$1" > "$SN/b/home.html"; printf '%s\n' "$2" > "$SN/c/home.html"; }
SNH='# 검사 밖: 계산된 색(스크립트가 실행 중에 값을 이어 만드는 색)은 이 검사가 보지 못한다
# 금지 해제: 없음
# 토큰 블록: 대조 안 함 (--tokens 없음)'
SNSCREEN='<!doctype html>
<style>
p { color: #fff; }
.q { margin: 4px; }
</style>
<p>x</p>'
sn_files "$SNSCREEN" "$SNSCREEN"
printf '%s\n%s\n' "$SNH" "token-color $SN/b/home.html:3 p { color: #fff; }" > "$SN/same.b"
printf '%s\n%s\n' "$SNH" "token-color $SN/c/home.html:3 p { color: #fff; }" > "$SN/same.c"
rc=$(snew "$SN/same.out" "$SN/same.b" "$SN/same.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ ! -s "$SN/same.out" ] && pass "scan-new: 같은 결과 두 개는 빈 출력이고 종료 0" || fail "scan-new 같은 결과: rc=$rc $(cat "$SN/same.out")"
printf '%s\n%s\n' "$SNH" "token-color /elsewhere/dir/home.html:3 p { color: #fff; }" > "$SN/dir.b"
rc=$(snew "$SN/dir.out" "$SN/dir.b" "$SN/same.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ ! -s "$SN/dir.out" ] && pass "scan-new: 디렉터리가 달라도 파일 이름이 같으면 맞춰진다" || fail "scan-new 디렉터리: rc=$rc $(cat "$SN/dir.out")"
printf '%s\n%s\n' "$SNH" "token-color $SN/c/home.html:3 p { color: #fff; }" | sed 's/^# 금지 해제: 없음$/# 금지 해제: x-ban/' > "$SN/head.c"
rc=$(snew "$SN/head.out" "$SN/same.b" "$SN/head.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ ! -s "$SN/head.out" ] && pass "scan-new: # 머리 줄의 차이는 영향이 없다" || fail "scan-new 머리 줄: rc=$rc $(cat "$SN/head.out")"
printf '%s\n%s\n%s\n' "$SNH" "token-color $SN/c/home.html:3 p { color: #fff; }" "token-color $SN/c/home.html:3 p { color: #fff; }" > "$SN/more.c"
rc=$(snew "$SN/more.out" "$SN/same.b" "$SN/more.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ "$(grep -c . "$SN/more.out")" = 1 ] && pass "scan-new: 같은 열쇠가 기준선보다 하나 많으면 한 줄이 나온다" || fail "scan-new 하나 많음: rc=$rc $(cat "$SN/more.out")"
printf '%s\n%s\n%s\n' "$SNH" "token-color $SN/c/home.html:3 p { color: #fff; }" "token-space $SN/c/home.html:4 .q { margin: 4px; }" > "$SN/new.c"
rc=$(snew "$SN/new.out" "$SN/same.b" "$SN/new.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ "$(cat "$SN/new.out")" = "token-space $SN/c/home.html:4 .q { margin: 4px; }" ] && pass "scan-new: 새 문면의 발견은 그 줄이 나온다" || fail "scan-new 새 문면: rc=$rc $(cat "$SN/new.out")"

# Line numbers only: a line inserted above moves the finding from 3 to 4.
sn_files "$SNSCREEN" "<!-- top -->
$SNSCREEN"
printf '%s\n%s\n' "$SNH" "token-color $SN/c/home.html:4 p { color: #fff; }" > "$SN/shift.c"
rc=$(snew "$SN/shift.out" "$SN/same.b" "$SN/shift.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ ! -s "$SN/shift.out" ] && pass "scan-new: 줄 번호만 다른 같은 발견은 빈 출력이다" || fail "scan-new 줄 번호: rc=$rc $(cat "$SN/shift.out")"

for a in "" "$SN/same.b" "$SN/same.b $SN/same.c" "$SN/same.b $SN/same.c $SN/b"; do
  # shellcheck disable=SC2086
  rc=$(snew "$SN/arg.out" $a)
  [ "$rc" = 2 ] || fail "scan-new 인자 ${a:-없음}: rc=$rc (기대 2)"
done
rc=$(snew "$SN/arg.out" "$SN/same.b" "$SN/same.c" "$SN/b" "$SN/c" extra)
[ "$rc" = 2 ] && pass "scan-new: 인자 수가 틀리면 종료 2" || fail "scan-new 인자 다섯: rc=$rc (기대 2)"
rc=$(snew "$SN/nofile.out" "$SN/none.b" "$SN/same.c" "$SN/b" "$SN/c")
[ "$rc" = 2 ] && pass "scan-new: 검사 파일이 없으면 종료 2" || fail "scan-new 검사 파일 없음: rc=$rc"
rc=$(snew "$SN/noscreen.out" "$SN/same.b" "$SN/same.c" "$SN/b" "$SN/other")
[ "$rc" = 2 ] && pass "scan-new: 비교할 화면 파일이 없으면 종료 2" || fail "scan-new 화면 파일 없음: rc=$rc $(cat "$SN/noscreen.out")"

# Edit units: the hunks of diff <baseline> <candidate>.
sn_files '<!doctype html>
<body>
<p style="color: #fff">안녕</p>
<p>둘</p>
</body>' '<!doctype html>
<body>
<p style="color: #fff">반가워</p>
<p>둘</p>
</body>'
printf '%s\n%s\n' "$SNH" "token-color $SN/b/home.html:3 <p style=\"color: #fff\">안녕</p>" > "$SN/word.b"
printf '%s\n%s\n' "$SNH" "token-color $SN/c/home.html:3 <p style=\"color: #fff\">반가워</p>" > "$SN/word.c"
rc=$(snew "$SN/word.out" "$SN/word.b" "$SN/word.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ ! -s "$SN/word.out" ] && pass "scan-new: 낱말만 바꾼 줄의 같은 규칙 발견은 빈 출력이다" || fail "scan-new 낱말 교체: rc=$rc $(cat "$SN/word.out")"

sn_files '<!doctype html>
<body>
<p style="color: #fff">안녕</p>
<p>둘</p>
</body>' '<!doctype html>
<body>
<p style="color: #fff">반가워</p>
<p style="color: #000">둘</p>
</body>'
printf '%s\n%s\n%s\n' "$SNH" "token-color $SN/c/home.html:3 <p style=\"color: #fff\">반가워</p>" "token-color $SN/c/home.html:4 <p style=\"color: #000\">둘</p>" > "$SN/plus.c"
rc=$(snew "$SN/plus.out" "$SN/word.b" "$SN/plus.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ "$(cat "$SN/plus.out")" = "token-color $SN/c/home.html:4 <p style=\"color: #000\">둘</p>" ] && pass "scan-new: 바꾼 줄에 같은 규칙 발견이 하나 많으면 한 줄이 나온다" || fail "scan-new 같은 규칙 하나 많음: rc=$rc $(cat "$SN/plus.out")"

sn_files '<!doctype html>
<body>
<p style="color: #fff">안녕</p>
<p>둘</p>
</body>' '<!doctype html>
<body>
<p style="color: #fff; margin: 4px">반가워</p>
<p>둘</p>
<img src="https://x.example/a.png">
</body>'
printf '%s\n%s\n%s\n%s\n' "$SNH" "token-color $SN/c/home.html:3 <p style=\"color: #fff; margin: 4px\">반가워</p>" "token-space $SN/c/home.html:3 <p style=\"color: #fff; margin: 4px\">반가워</p>" "external-ref $SN/c/home.html:5 <img src=\"https://x.example/a.png\">" > "$SN/other.c"
rc=$(snew "$SN/otherrule.out" "$SN/word.b" "$SN/other.c" "$SN/b" "$SN/c")
if [ "$rc" = 0 ] && [ "$(grep -c . "$SN/otherrule.out")" = 2 ] && grep -q '^token-space ' "$SN/otherrule.out" && grep -q '^external-ref ' "$SN/otherrule.out"; then
  pass "scan-new: 바꾼 줄의 다른 규칙 새 발견과 삽입된 줄의 발견은 나온다"
else
  fail "scan-new 다른 규칙·삽입: rc=$rc $(cat "$SN/otherrule.out")"
fi

# A baseline finding inside a hunk whose key reappears outside every hunk.
sn_files '<style>
p { color: var(--zz); }
.a { margin: 0; }
p { color: var(--zz); }
</style>' '<style>
p { font-weight: 700; }
.a { margin: 0; }
p { color: var(--zz); }
</style>'
printf '%s\n%s\n' "$SNH" "token-undefined $SN/b/home.html:2 p { color: var(--zz); }" > "$SN/move.b"
printf '%s\n%s\n' "$SNH" "token-undefined $SN/c/home.html:4 p { color: var(--zz); }" > "$SN/move.c"
rc=$(snew "$SN/move.out" "$SN/move.b" "$SN/move.c" "$SN/b" "$SN/c")
[ "$rc" = 0 ] && [ ! -s "$SN/move.out" ] && pass "scan-new: 덩어리 밖으로 옮겨진 같은 열쇠의 발견은 나오지 않는다" || fail "scan-new 덩어리 밖 이동: rc=$rc $(cat "$SN/move.out")"

# The same-condition case: a candidate no edit pair touched, measured by the
# round's own procedure — screens copied under their original names into a
# baseline and a candidate directory beside their asset files, one screen
# from a regeneration copy `<s>.<screen file name>`, both sides scanned with
# the same tokens file — has no new machine finding.
SC="$T/samecond"
mkdir -p "$SC/docs/visual" "$SC/run/visual-migration" "$SC/round/base" "$SC/round/cand"
cp "$AD/docs-x.asset-home-1.svg" "$SC/docs/visual/docs-x.asset-home-1.svg"
asset_screen "$SC/docs/visual/docs-x.home.html" "$SC/docs/visual/docs-x.asset-home-1.svg"
tok_screen "$SC/run/visual-migration/S2.docs-x.list.html" "$TOK" changed
for d in base cand; do
  cp "$SC/docs/visual/docs-x.home.html" "$SC/docs/visual/docs-x.asset-home-1.svg" "$SC/round/$d/"
  cp "$SC/run/visual-migration/S2.docs-x.list.html" "$SC/round/$d/docs-x.list.html"
done
rcb=$(run_scan "$SC/base.scan" "$SC/round/base/docs-x.home.html" "$SC/round/base/docs-x.list.html" --tokens "$TOK")
rcc=$(run_scan "$SC/cand.scan" "$SC/round/cand/docs-x.home.html" "$SC/round/cand/docs-x.list.html" --tokens "$TOK")
rc=$(snew "$SC/new.out" "$SC/base.scan" "$SC/cand.scan" "$SC/round/base" "$SC/round/cand")
if [ "$rcb" = 1 ] && [ "$rcc" = 1 ] && grep -q '^token-block ' "$SC/base.scan" && grep -q '^external-ref ' "$SC/base.scan" \
   && ! grep -q '^asset-region ' "$SC/base.scan" && [ "$rc" = 0 ] && [ ! -s "$SC/new.out" ]; then
  pass "scan-new: 편집 쌍이 없는 후보를 회차 절차대로 측정하면 새 기계 발견이 0건이다"
else
  fail "scan-new 같은 조건: base=$rcb cand=$rcc new=$rc $(cat "$SC/new.out") | $(cat "$SC/base.scan" "$SC/new.out.err" 2>/dev/null)"
fi

# --- per-screen approval --------------------------------------------------------
# A document of four screens whose sidecar is built from parts: the lines above
# the first block, each screen's own lines under its fields, and the blocks
# after the screens. The slicing section names pay and home, so cart and list
# come after them.
PR="$T/psrepo"
PV="$PR/docs/visual"
PD="$PR/docs/multi.md"
PS="$PV/docs-multi.md"
PP="$T/psparts"
mkdir -p "$PV" "$PR/docs/visual-system" "$PP"
(cd "$PR" && git init -q)
cat > "$PD" <<'EOF'
# 설계

## 합의된 아키텍처

### 흐름

첫 문장. 둘째 문장. 셋째 문장.

## 구현 슬라이싱

```
### 슬라이스 Z — 울타리 안
**화면**: cart
```

### 슬라이스 A — 바탕
**화면**: 없음

### 슬라이스 B — 결제
**화면**: pay, home

### 슬라이스 C — 나머지
**화면**: ghost, home
EOF
ps_reset() {
  local id
  rm -f "$PP"/*
  for id in cart home list pay; do printf '<!doctype html><p>%s</p>\n' "$id" > "$PV/docs-multi.$id.html"; done
  printf '%s\n' '/* runtime */' > "$PV/support.js"
  printf '%s\n' ':root { --c: #000; }' > "$PR/docs/visual-system/tokens.css"
}
ps_write() { # [state] [owner]
  local id
  {
    echo "# 시각 디자인 연결 — docs/multi.md"
    echo "<!-- cc-visual v1; writer=visual; reader=implement; owner-doc=${2:-docs/multi.md}; origin-worktree=$PR; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo "**상태**: ${1:-발행됨}"
    [ ! -f "$PP/doc" ] || cat "$PP/doc"
    for id in pay home cart list; do
      echo
      echo "### 화면 $id"
      echo "**대상 경로**: docs/visual/docs-multi.$id.html"
      echo "**동기 시각**: 2026-10-12T09:10:00Z"
      [ ! -f "$PP/$id" ] || cat "$PP/$id"
    done
    [ ! -f "$PP/after" ] || { echo; cat "$PP/after"; }
  } > "$PS"
}
ps_in() { bash "$CHECK" bundle "$PD" --screen "$1"; }
ps_line() { # <id> [tail file]
  printf '**화면 승인**: 2026-10-12T09:00:00Z — 화면 입력 %s — 금지 목록 %s — 기계 검사 수용 token-space%s\n' "$(ps_in "$1")" "$BANSHA" "${2:+ — 사람 답 $2}"
}
ps_want() { # <id>... — the verdict's 12 hex measured by hand
  local id
  for id in "$@"; do printf '%s %s\n' "$id" "$(ps_in "$id")"; done | shasum -a 256 | cut -c1-12
}
ps_run() { local rc=0 out; out=$(bash "$CHECK" "$@" 2>&1) || rc=$?; printf '%s %s' "$rc" "$out"; }
ps_is() { # <label> <want> <got>
  [ "$3" = "$2" ] && pass "$1" || fail "$1 = $3 (기대 $2)"
}
psha() { shasum -a 256 "$1" | awk '{print $1}'; }

# bundle --screen
ps_reset; ps_write
ps_is "bundle --screen --lines: 그 화면·runtime·tokens 세 줄" "0 home $(psha "$PV/docs-multi.home.html")
runtime (부르지 않음)
tokens $(psha "$PR/docs/visual-system/tokens.css")" "$(ps_run bundle "$PD" --screen home --lines)"
ps_is "bundle --screen 은 세 줄의 sha256" "$(bash "$CHECK" bundle "$PD" --screen home --lines | shasum -a 256 | awk '{print $1}')" "$(ps_in home)"
PWHOLE=$(bash "$CHECK" bundle "$PD" --lines)
printf '%s\n' '<script src="./Support.JS"></script>' > "$PV/docs-multi.cart.html"
ps_is "bundle --screen: 부르는 화면은 support.js sha256" "runtime $(psha "$PV/support.js")" "$(bash "$CHECK" bundle "$PD" --screen cart --lines | sed -n 2p)"
ps_is "bundle --screen: 다른 화면이 불러도 부르지 않는 화면은 그대로" "runtime (부르지 않음)" "$(bash "$CHECK" bundle "$PD" --screen home --lines | sed -n 2p)"
rm -f "$PV/support.js" "$PR/docs/visual-system/tokens.css"
ps_is "bundle --screen: 없는 런타임과 토큰은 (없음)" "runtime (없음)
tokens (없음)" "$(bash "$CHECK" bundle "$PD" --screen cart --lines | sed 1d)"
ps_is "bundle --screen: 사이드카에 없는 화면은 종료 1" "1 입력 묶음 없음 — 사이드카에 없는 화면 (ghost)" "$(ps_run bundle "$PD" --screen ghost)"
ps_reset
ps_is "bundle: --screen 이 없으면 문서 전체의 묶음" "$PWHOLE" "$(bash "$CHECK" bundle "$PD" --lines)"
ps_is "bundle 전체는 화면 넷과 runtime·tokens 줄" 6 "$(printf '%s\n' "$PWHOLE" | grep -c .)"

# approval: per-screen lines
ps_line home > "$PP/home"; ps_line pay > "$PP/pay"; ps_write
ps_is "화면 승인: 물은 화면이 모두 승인이면 유효 (12 hex 는 <id> <화면 입력> 줄의 sha256)" "0 승인 유효 $(ps_want home pay)" "$(ps_run approval "$PD" --screens pay,home)"
ps_is "화면 승인: --screens 는 공백과 겹침을 받는다" "0 승인 유효 $(ps_want home pay)" "$(ps_run approval "$PD" --screens 'pay, home,pay')"
ps_is "화면 승인: 전체로 물으면 줄 없는 첫 화면이 걸린다" "1 승인 없음 — 화면 cart 의 화면 승인 줄 없음" "$(ps_run approval "$PD")"
ps_is "화면 승인: 사이드카에 없는 화면은 무효" "1 승인 무효 — 사이드카에 없는 화면 (ghost)" "$(ps_run approval "$PD" --screens home,ghost)"
for bad in '' 'home,' 'Home' 'home;pay'; do
  rc=0; bash "$CHECK" approval "$PD" --screens "$bad" > /dev/null 2>&1 || rc=$?
  ps_is "화면 승인: --screens 「${bad}」 는 종료 2" 2 "$rc"
done
ps_line cart 'S2P#3.md' > "$PP/cart"; ps_line home 'S2P#9.md' > "$PP/home"; ps_line list 'S2P#3.md' > "$PP/list"; ps_write
ps_is "화면 승인: 서로 다른 출처 꼬리를 화면 순서로 한 줄씩" "0 승인 유효 $(ps_want cart home list pay)
출처 사람 답 S2P#3.md
출처 사람 답 S2P#9.md" "$(ps_run approval "$PD")"
{ ps_line home; ps_line home; } > "$PP/home"; ps_write
ps_is "화면 승인: 두 줄은 무효" "1 승인 무효 — 화면 home 의 화면 승인 줄이 2개다" "$(ps_run approval "$PD")"
ps_is "화면 승인: 다른 화면의 잘못된 줄은 묻지 않은 판정에 들지 않는다" "0 승인 유효 $(ps_want pay)" "$(ps_run approval "$PD" --screens pay)"
for bad in "s/ — 기계 검사 수용 .*//" "s/화면 입력/입력 묶음/" "s/\$/ — 사람 답 halt\/a.md/"; do
  ps_line home | sed "$bad" > "$PP/home"; ps_write
  ps_is "화면 승인: 형식이 틀린 줄(${bad})은 무효" "1 승인 무효 — 화면 home 의 화면 승인 줄의 형식이 틀렸다" "$(ps_run approval "$PD" --screens home)"
done
rm -f "$PP/home"
{ echo "### 자산 home-1"; echo "**화면**: home"; ps_line home; } > "$PP/after"; ps_write
ps_is "화면 승인: 자산 블록의 줄은 화면 것으로 읽지 않는다" "1 승인 없음 — 화면 home 의 화면 승인 줄 없음" "$(ps_run approval "$PD" --screens home)"
rm -f "$PP/after"; ps_line home > "$PP/home"; ps_write '검토 통과'
ps_is "화면 승인: 상태가 발행됨이 아니면 승인 없음" "1 승인 없음 — 상태가 발행됨이 아니다 (검토 통과)" "$(ps_run approval "$PD" --screens home)"
ps_write; rm -f "$PV/docs-multi.list.html"
ps_is "화면 승인: 묻지 않은 화면의 파일이 없어도 무효" "1 승인 무효 — 화면 파일 없음 (list)" "$(ps_run approval "$PD" --screens home)"

# independence of the screens
ps_all() { local id; for id in cart home list pay; do ps_line "$id" > "$PP/$id"; done; ps_write; }
ps_reset; ps_write; ps_all
HOLD=$(ps_in home)
printf '<!doctype html><p>home!</p>\n' > "$PV/docs-multi.home.html"
ps_is "독립성: 바뀐 화면만 무효" "1 승인 무효 — 입력 묶음이 달라졌다 (화면 home, 줄 ${HOLD:0:12}, 지금 $(ps_in home | cut -c1-12))" "$(ps_run approval "$PD")"
ps_is "독립성: 한 화면의 변경이 다른 화면의 승인을 지우지 않는다" "0 승인 유효 $(ps_want cart list pay)" "$(ps_run approval "$PD" --screens cart,list,pay)"
printf '<script src="./support.js"></script>\n' > "$PV/docs-multi.home.html"
ps_is "독립성: 한 화면이 런타임을 부르기 시작해도 다른 화면은 유효" "0 승인 유효 $(ps_want cart list pay)" "$(ps_run approval "$PD" --screens cart,list,pay)"
ps_all; printf '%s\n' '/* v2 */' > "$PV/support.js"
ps_is "독립성: 런타임 교체는 부르는 화면만 무효로 한다" "cart 승인
home 승인 무효
list 승인
pay 승인" "$(bash "$CHECK" screen-states "$PD")"
ps_all; printf '%s\n' ':root { --c: #111; }' > "$PR/docs/visual-system/tokens.css"
ps_is "독립성: tokens.css 변경은 모든 화면을 무효로 한다" "cart 승인 무효
home 승인 무효
list 승인 무효
pay 승인 무효" "$(bash "$CHECK" screen-states "$PD")"

# the `**화면 반영**` line
ps_reset; ps_write
PVALID="0 승인 유효 $(ps_want home)"
PBAD="1 승인 무효 — 화면 home 의 화면 반영 줄 형식 오류"
ps_refl() { # <label> <want> <lines under the approval line>
  { ps_line home; printf '%s\n' "$3"; } > "$PP/home"; ps_write
  ps_is "화면 반영: $1" "$2" "$(ps_run approval "$PD" --screens home)"
}
for tail in '' ' — 사람 답 S2P#3.md'; do
  ps_refl "불요${tail}" "$PVALID" "**화면 반영**: 불요${tail}"
  ps_refl "완료${tail}" "$PVALID" "**화면 반영**: 완료 — 문서 sha256 ${SHA64}${tail}"
  ps_refl "대기${tail}" "1 승인 보류 — 설계 문서 반영 대기 (화면 home)" "**화면 반영**: 대기 — 어긋남 2건${tail}"
  ps_refl "실패${tail}" "1 승인 보류 — 설계 문서 반영 실패 — 충돌 (화면 home)" "**화면 반영**: 실패 — 충돌${tail}"
done
ps_refl "두 줄은 형식 오류" "$PBAD" "**화면 반영**: 불요
**화면 반영**: 불요"
ps_refl "승인 줄 바로 아래가 아니면 형식 오류" "$PBAD" "
**화면 반영**: 불요"
ps_refl "모르는 값은 형식 오류" "$PBAD" "**화면 반영**: 보류"
ps_refl "꼬리의 꼴이 틀리면 형식 오류" "$PBAD" "**화면 반영**: 불요 — 사람 답 halt/a.md"
ps_refl "어긋남 예외 줄은 판정에 쓰지 않는다" "$PVALID" "**화면 반영**: 불요
**어긋남 예외**: 엉망"

# the older document-level form
ps_old() { # [tail] — the older approval line for the files as they are
  printf '**구현 승인**: 2026-10-12T09:00:00Z — 입력 묶음 %s — 금지 목록 %s — 기계 검사 수용 token-space%s\n' "$(bash "$CHECK" bundle "$PD")" "$BANSHA" "${1:-}"
}
ps_reset; ps_write; ps_old ' — 사람 답 S2P#3.md' > "$PP/doc"; ps_write
got=$(ps_run approval "$PD")
ps_is "옛 꼴: 모든 화면의 승인으로 읽는다" "0 승인 유효 $(bash "$CHECK" bundle "$PD" | cut -c1-12)
출처 사람 답 S2P#3.md" "$got"
ps_is "옛 꼴: --screens 로 물어도 출력이 같다" "$got" "$(ps_run approval "$PD" --screens home)"
ps_is "옛 꼴: 모든 화면이 승인 상태" "cart 승인
home 승인
list 승인
pay 승인" "$(bash "$CHECK" screen-states "$PD")"
ps_line home > "$PP/home"; ps_write
ps_is "두 꼴이 함께 있으면 무효" "1 승인 무효 — 옛 구현 승인 줄과 화면 승인 줄이 함께 있다" "$(ps_run approval "$PD" --screens home)"

# screen-states and next-batch
ps_reset; ps_write
ps_is "next-batch: 슬라이싱 순서 뒤에 나머지를 C 순서로, 최대 셋 (울타리 안은 읽지 않는다)" "0 pay
home
cart" "$(ps_run next-batch "$PD")"
ps_is "next-batch: 제외한 화면을 빼고 모르는 id 는 무시한다" "0 home
cart
list" "$(ps_run next-batch "$PD" --exclude pay,ghost)"
ps_is "next-batch: 빈 제외 목록은 제외 없음" "$(ps_run next-batch "$PD")" "$(ps_run next-batch "$PD" --exclude '')"
ps_line home > "$PP/home"
{ ps_line cart; echo "**화면 반영**: 대기 — 어긋남 1건"; } > "$PP/cart"
{ ps_line list; echo "**화면 반영**: 실패 — 충돌"; } > "$PP/list"
ps_write
ps_is "screen-states: 승인·승인 없음·반영 대기·반영 실패" "0 cart 반영 대기
home 승인
list 반영 실패
pay 승인 없음" "$(ps_run screen-states "$PD")"
ps_is "next-batch: 승인·반영 대기·반영 실패 화면은 고르지 않는다" "0 pay" "$(ps_run next-batch "$PD")"
printf '<!doctype html><p>home!</p>\n' > "$PV/docs-multi.home.html"
ps_is "next-batch: 무효가 된 화면은 다시 고른다" "0 pay
home" "$(ps_run next-batch "$PD")"
ps_is "next-batch: 고를 것이 없으면 빈 출력과 종료 0" "0 " "$(ps_run next-batch "$PD" --exclude pay,home)"
for sub in screen-states next-batch; do
  ps_write 발행됨 docs/other.md
  rc=0; out=$(bash "$CHECK" "$sub" "$PD" 2>/dev/null) || rc=$?
  ps_is "${sub}: owner-doc 이 다르면 표준 출력 없이 종료 1" "1:" "$rc:$out"
  mv "$PS" "$T/ps.keep"
  rc=0; out=$(bash "$CHECK" "$sub" "$PD" 2>/dev/null) || rc=$?
  ps_is "${sub}: 사이드카가 없으면 표준 출력 없이 종료 1" "1:" "$rc:$out"
done

# drift --screens
PL1='- home · 흐름 · 「첫 문장.」 → 「새 첫 문장.」'
PL2='- pay · 흐름 · 「없는 문면」 → (삭제)'
PL3='- home · 흐름 · 「(없음)」 → 「더한 문장」'
PL4='- cart · 흐름 · 「둘째 문장.」 → (삭제)'
ps_reset
printf '%s\n' "### 설계 문서 어긋남" "$PL1" "$PL2" "$PL3" "$PL4" > "$PP/after"; ps_write
ps_is "drift --screens: 고른 화면의 줄만 블록 순서로" "0 $PL1
$PL3
$PL4" "$(ps_run drift "$PD" --screens cart,home)"
ps_is "drift --screens: 줄이 없는 화면은 빈 출력과 종료 0" "0 " "$(ps_run drift "$PD" --screens list)"
ps_is "drift --screens: 고른 화면의 찾지 못한 줄만 내고 종료 2" "2 $PL2" "$(ps_run drift "$PD" --screens home,pay)"
ps_is "drift: 인자가 없으면 블록 전체를 본다" "2 $PL2" "$(ps_run drift "$PD")"
ps_is "drift --screens: 사이드카에 없는 화면은 종료 1" "1 어긋남 줄 없음 — 사이드카에 없는 화면 (ghost)" "$(ps_run drift "$PD" --screens ghost)"
# The completeness findings left stand right before the drift block, their
# lines opening with a screen id as drift lines do.
ps_left_views() { ps_run drift "$PD"; echo; ps_run drift "$PD" --screens cart,home; echo; ps_run bundle "$PD" --screen home --lines; }
PNOLEFT=$(ps_left_views)
printf '%s\n' "### 남은 완성도 발견" "- home · 정렬 · 첫 화면 카드 세 장 — 금액 칸의 시작선이 다르다" "- cart · 위계 · 첫 화면 머리 — 제목과 라벨의 크기가 같다" "" "### 설계 문서 어긋남" "$PL1" "$PL2" "$PL3" "$PL4" > "$PP/after"; ps_write
ps_is "남은 완성도 발견 블록이 있어도 drift 와 bundle --screen 의 출력이 같다" "$PNOLEFT" "$(ps_left_views)"
rm -f "$PP/after"; ps_write
case "$(ps_run drift "$PD" --screens home)" in "1 어긋남 블록 없음 — "*) pass "drift --screens: 블록이 없으면 종료 1" ;; *) fail "drift --screens 블록 없음 = $(ps_run drift "$PD" --screens home)" ;; esac

# approval-migrate
ps_block() { printf '%s\n' "### 설계 문서 어긋남" "$PL1" "$PL4" "$PL3" > "$PP/after"; }
ps_field() { # <id> — the migrated lines of one screen block
  awk -v h="### 화면 $1" '/^### / { on = ($0 == h); next } on && /^\*\*(화면 승인|화면 반영|어긋남 예외)\*\*:/' "$PS"
}
ps_left() { find "$PV" -name '.docs-multi.*' | grep -c . || true; }
ps_migrate() { # <lines under the older approval line> [tail]
  ps_reset; ps_block; ps_write
  { ps_old "${2:-}"; [ -z "$1" ] || printf '%s\n' "$1"; } > "$PP/doc"; ps_write
  cp "$PS" "$T/ps.before"
}
ps_migrate '' ' — 사람 답 S2P#3.md'
ps_is "approval-migrate: 유효한 옛 승인을 화면마다 옮긴다" "0 옮김 4화면" "$(ps_run approval-migrate "$PD")"
ps_is "approval-migrate: 시각·금지 목록·수용·꼬리를 잇고 반영 줄이 없으면 적지 않는다" "$(ps_line home 'S2P#3.md')" "$(ps_field home)"
ps_is "approval-migrate: 마지막 필드 바로 아래에 적는다" "**동기 시각**: 2026-10-12T09:10:00Z" "$(awk '/^### 화면 list$/ { on = 1 } on && /^\*\*화면 승인\*\*:/ { print p; exit } { p = $0 }' "$PS")"
ps_is "approval-migrate: 옮긴 뒤 승인 유효" "0 승인 유효 $(ps_want cart home list pay)
출처 사람 답 S2P#3.md" "$(ps_run approval "$PD")"
ps_is "approval-migrate: 옮긴 줄과 옛 줄 말고는 바이트가 같다" "$(grep -v '^\*\*구현 승인\*\*:' "$T/ps.before")" "$(grep -v '^\*\*화면 승인\*\*:' "$PS")"
cp "$PS" "$T/ps.before"
ps_is "approval-migrate: 두 번째 호출은 옮길 것 없음" "0 옮길 것 없음" "$(ps_run approval-migrate "$PD")"
cmp -s "$PS" "$T/ps.before" && pass "approval-migrate: 옮길 것이 없으면 바이트 그대로" || fail "approval-migrate 가 옮길 것 없는 사이드카를 바꿨다"
ps_migrate "**문서 반영**: 대기 — 어긋남 3건 — 사람 답 S2P#3.md
**어긋남 예외**: 줄 2, 줄 3" ' — 사람 답 S2P#3.md'
ps_is "approval-migrate: 반영 대기인 옛 승인도 옮긴다" "0 옮김 4화면" "$(ps_run approval-migrate "$PD")"
ps_is "approval-migrate: 대기는 그 화면의 줄 수, 예외는 그 화면 안의 순번" "$(ps_line home 'S2P#3.md')
**화면 반영**: 대기 — 어긋남 2건 — 사람 답 S2P#3.md
**어긋남 예외**: 줄 2" "$(ps_field home)"
ps_is "approval-migrate: 블록의 둘째 줄은 cart 의 첫 줄" "**어긋남 예외**: 줄 1" "$(ps_field cart | sed -n 3p)"
ps_is "approval-migrate: 어긋남이 없는 화면은 불요이고 예외를 적지 않는다" "$(ps_line pay 'S2P#3.md')
**화면 반영**: 불요 — 사람 답 S2P#3.md" "$(ps_field pay)"
ps_is "approval-migrate: 옮긴 뒤 화면마다 반영 대기와 승인이 갈린다" "cart 반영 대기
home 반영 대기
list 승인
pay 승인" "$(bash "$CHECK" screen-states "$PD")"
ps_is "approval-migrate: 문서 수준의 옛 세 줄은 남지 않는다" "" "$(sed '/^### /,$d' "$PS" | grep -E '^\*\*(구현 승인|문서 반영|어긋남 예외)\*\*:' || true)"
ps_migrate "**문서 반영**: 대기 — 어긋남 3건
**어긋남 예외**: 줄 1"
ps_run approval-migrate "$PD" > /dev/null
ps_is "approval-migrate: 예외에 걸린 줄이 없는 화면은 없음" "**어긋남 예외**: 없음" "$(ps_field cart | sed -n 3p)"
for v in "완료 — 문서 sha256 ${SHA64}" "실패 — 충돌 — 사람 답 S2P#3.md" "불요"; do
  ps_migrate "**문서 반영**: $v"
  ps_run approval-migrate "$PD" > /dev/null
  ps_is "approval-migrate: 반영 값 「${v}」 는 그대로 잇는다" "**화면 반영**: $v" "$(ps_field list | sed -n 2p)"
done
ps_migrate "**문서 반영**: 대기 — 어긋남 3건
**어긋남 예외**: 없음"
printf '<!doctype html><p>home!</p>\n' > "$PV/docs-multi.home.html"
ps_is "approval-migrate: 무효한 옛 승인은 지운다" "0 지움 — 무효한 옛 승인" "$(ps_run approval-migrate "$PD")"
ps_is "approval-migrate: 지울 때 화면 블록과 어긋남 블록은 그대로" "$(grep -vE '^\*\*(구현 승인|문서 반영|어긋남 예외)\*\*:' "$T/ps.before")" "$(cat "$PS")"
ps_reset; ps_write; ps_old > "$PP/doc"
{ ps_line home; echo "**화면 반영**: 불요"; echo "**어긋남 예외**: 없음"; } > "$PP/home"; ps_write
ps_is "approval-migrate: 두 꼴이 함께면 옛 줄만 지운다" "0 지움 — 무효한 옛 승인" "$(ps_run approval-migrate "$PD")"
ps_is "approval-migrate: 화면 블록의 세 줄은 남는다" "$(cat "$PP/home")" "$(ps_field home)"
ps_mig2() { # <label> — exit 2, nothing written
  cp "$PS" "$T/ps.before"
  local rc=0 out
  out=$(bash "$CHECK" approval-migrate "$PD" 2>/dev/null) || rc=$?
  [ "$rc:$out" = "2:" ] && cmp -s "$PS" "$T/ps.before" && pass "approval-migrate: $1 은 종료 2 이고 바이트 그대로" || fail "approval-migrate $1 = ${rc} ${out}"
}
ps_migrate "**문서 반영**: 대기 — 어긋남 2건"; ps_mig2 "건수 불일치"
for bad in '줄 4' '줄 0' '1, 2' '줄 1,줄 2'; do
  ps_migrate "**문서 반영**: 대기 — 어긋남 3건
**어긋남 예외**: $bad"; ps_mig2 "맞지 않는 예외 「${bad}」"
done
ps_migrate ''; ps_write 발행됨 docs/other.md; ps_mig2 "owner-doc 불일치"
ps_is "approval-migrate: 임시 파일이 남지 않는다" 0 "$(ps_left)"
rm -f "$PS"
rc=0; bash "$CHECK" approval-migrate "$PD" > /dev/null 2>&1 || rc=$?
ps_is "approval-migrate: 사이드카가 없으면 종료 2" 2 "$rc"

# the subcommands that only ask whether there is an approval line
write_tr noappr
awk -v l="**화면 승인**: x" '{ print } /^\*\*sha256\*\*:/ && !d { print l; d = 1 }' "$RSC" > "$T/rsc.ps" && cp "$T/rsc.ps" "$RSC"
printf '%s\n' "$TRBASE" | awk '{ print } $0 == "첫 줄" { print "" }' > "$RDOC"
RR_PIN=$(bash "$CHECK" pin "$RDOC")
tr_doc '설명 글 — 승인 화면대로 카드 목록을 보인다.'
awk -v d="$RR_PIN" 'index($0, "**설계 문서 구속 다이제스트**:") == 1 { $0 = "**설계 문서 구속 다이제스트**: " d } { print }' "$RSC" > "$T/rsc.ps" && cp "$T/rsc.ps" "$RSC"
sa_case "화면 승인 줄만 있어도 승인으로 본다" "승인 뒤 문서 바뀜 — 승인 화면 문면만 옮김 1줄"
tr_case "화면 승인 줄만 있어도 옮겨 적기를 잰다" 0 "다시 고정 구속 다이제스트"
write_system
write_user docs-a docs/a.md 발행됨 "$(bash "$CHECK" system "$RDOC")"
printf '\n### 화면 home\n**화면 승인**: x\n' >> "$RR/docs/visual/docs-a.md"
ps_is "system-users: 화면 승인 줄만 있어도 구현 승인 있음" "0 docs/a.md — 상태 발행됨 — 구현 승인 있음" "$(users)"
rm -f "$RR/docs/visual/docs-a.md"

# runtime-users and runtime-repin over a document approved in part
ps_reset
printf '<script src="./support.js"></script>\n' > "$PV/docs-multi.home.html"
printf '<script src="./support.js"></script>\n' > "$PV/docs-multi.cart.html"
ps_write; ps_line home > "$PP/home"; ps_line pay > "$PP/pay"; ps_write
printf '# 나\n' > "$PR/docs/me.md"
{
  echo "# 시각 디자인 연결 — docs/me.md"
  echo "<!-- cc-visual v1; writer=visual; reader=implement; owner-doc=docs/me.md; origin-worktree=$PR; NOT a design doc; mechanism-local, never staged by a skill -->"
  echo "**상태**: 발행됨"
  echo
  echo "### 화면 one"
  echo
  echo "### 설계 문서 어긋남"
  echo "없음"
} > "$PV/docs-me.md"
printf '<p>one</p>\n' > "$PV/docs-me.one.html"
got=$(ru "$PR/docs/me.md")
ps_is "runtime-users: 일부만 승인된 문서는 부르는 승인 화면의 판정을 싣는다" "0 런타임 사용 문서 1
docs/multi.md — 승인 유효 $(ps_want home) — 기대는 런 없음" "$got"
printf 'x\n' > "$T/ps.scan"
{
  echo "**관측 상세**: $(bash "$CHECK" runtime-repin "$PR/docs/me.md" --scan "$T/ps.scan" | paste -sd '/' -)"
  echo "설계 문서 어긋남=$(bash "$CHECK" drift "$PR/docs/me.md" | sed 's/^어긋남 //')"
  echo "**선택지**:"
} > "$T/ps.rec"
ps_is "runtime-repin: 일부만 승인된 문서도 무효 대상이다" "1 다시 묻기 — 런타임 무효 대상 docs/multi.md" "$(rp "$PR/docs/me.md" --scan "$T/ps.scan" --record "$T/ps.rec")"
{ ps_line home; echo "**화면 반영**: 대기 — 어긋남 1건"; } > "$PP/home"; ps_write
ps_is "runtime-users: 반영 대기 화면도 싣는다" "0 런타임 사용 문서 1
docs/multi.md — 승인 보류 — 설계 문서 반영 대기 (화면 home) — 기대는 런 없음" "$(ru "$PR/docs/me.md")"
rm -f "$PP/home"; ps_write
ps_is "runtime-users: 부르는 승인 화면이 없으면 문서 전체를 묻는다" "0 런타임 사용 문서 1
docs/multi.md — 승인 없음 — 화면 cart 의 화면 승인 줄 없음 — 기대는 런 없음" "$(ru "$PR/docs/me.md")"
ps_is "runtime-repin: 부르는 화면이 승인되지 않은 문서는 무효 대상이 아니다" "0 재고정 가능 — 런타임만 다르다" "$(rp "$PR/docs/me.md" --scan "$T/ps.scan" --record "$T/ps.rec")"

echo
echo "passed=${passed} failures=${failures}"
[ "$failures" = 0 ] || exit 1
