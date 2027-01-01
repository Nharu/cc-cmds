#!/usr/bin/env bash
# Test the SessionStart hook that hands an unattended stage its pipeline
# values (`plugins/cc-cmds/hooks/stage-values-sessionstart.sh`).
#
# WHAT IT HOLDS THE HOOK TO. Silence outside a pipeline; inside one, exactly one
# JSON object whose context carries every allow-listed name and the three
# derived values, and nothing else from the environment — the grant path and
# the token names and values above all. The registration itself is asserted by
# `scripts/test-statusline-hook.sh`, which owns the `SessionStart` key.
#
# Usage: bash scripts/test-stage-values-hook.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
HOOK="$repo_root/plugins/cc-cmds/hooks/stage-values-sessionstart.sh"

# THIS SUITE IS RUN FROM INSIDE PIPELINE STAGES TOO, so every variable the hook
# reads is cleared first and each case sets exactly what it means to.
for v in $(compgen -e); do
  case "$v" in CC_PIPELINE_*) unset "$v" ;; esac
done
unset CLAUDE_PLUGIN_ROOT GH_TOKEN GITHUB_TOKEN

# The fixture root is spelled without a doubled slash, so S3 can tell a `//`
# the hook made from one the host's TMPDIR brought in.
tbase="${TMPDIR:-/tmp}"
tbase="${tbase%/}"
d=$(mktemp -d "$tbase/cc-stage-values-test.XXXXXX")
trap 'rm -rf "$d"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
has()  { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' 없음" ;; esac; }
hasnt(){ case "$2" in *"$3"*) bad "$1" "'$3' 가 있음" ;; *) ok "$1" ;; esac; }

NAMES="CC_PIPELINE_RUN_ID CC_PIPELINE_RUN_DIR CC_PIPELINE_MANIFEST CC_PIPELINE_LEDGER CC_PIPELINE_GATE CC_PIPELINE_TARGET CC_PIPELINE_SEGMENT CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID CC_PIPELINE_HALT_ANSWER CC_PIPELINE_REENTRY_CARD CC_PIPELINE_AUDIT_PASS"
RID=20991231-0badf00d
RUN_DIR="$d/run/$RID"
mkdir -p "$RUN_DIR" "$d/tmp"

# full_env — the environment of a stage: every allow-listed name, the grant
# path and the token variables, each holding a value no other variable shares.
full_env() {
  env -i PATH="$PATH" HOME="$d" TMPDIR="$d/tmp" \
    CC_PIPELINE_RUN_ID="$RID" \
    CC_PIPELINE_RUN_DIR="$RUN_DIR" \
    CC_PIPELINE_MANIFEST="$d/manifest.md" \
    CC_PIPELINE_LEDGER="$d/ledger.md" \
    CC_PIPELINE_GATE="$d/plugin/orchestrator/gate.sh" \
    CC_PIPELINE_TARGET=cc-cmds \
    CC_PIPELINE_SEGMENT=A \
    CC_PIPELINE_STAGE_ID='A#2' \
    CC_PIPELINE_SHIFT_ID= \
    CC_PIPELINE_HALT_ANSWER="$d/answer.md" \
    CC_PIPELINE_REENTRY_CARD= \
    CC_PIPELINE_AUDIT_PASS=2 \
    CC_PIPELINE_GRANT="$d/GRANT-MARKER-grant.md" \
    GH_TOKEN=TOKEN-MARKER-gh \
    GITHUB_TOKEN=TOKEN-MARKER-github \
    CLAUDE_PLUGIN_ROOT="$d/plugin" \
    "$@"
}

ctx_of() { jq -r '.hookSpecificOutput.additionalContext' <<< "$1" 2>/dev/null; }
line_of() { printf '%s\n' "$1" | grep -E "^$2=" | sed -n '1p'; }

# --- S1 outside a pipeline ------------------------------------------------
out=$(env -i PATH="$PATH" HOME="$d" bash "$HOOK" < /dev/null); rc=$?
check "S1 파이프라인 밖에서 rc 0" "$rc" "0"
check "S1 파이프라인 밖에서 출력 없음" "$out" ""
out=$(env -i PATH="$PATH" HOME="$d" CC_PIPELINE_RUN_ID= CC_PIPELINE_STAGE_ID='A#1' bash "$HOOK" < /dev/null); rc=$?
check "S1 빈 런 id 도 rc 0" "$rc" "0"
check "S1 빈 런 id 도 출력 없음" "$out" ""

# --- S2 a stage -------------------------------------------------------------
out=$(printf '{"hook_event_name":"SessionStart","source":"startup"}' | full_env bash "$HOOK"); rc=$?
check "S2 스테이지 환경에서 rc 0" "$rc" "0"
check "S2 출력이 JSON 한 개다" "$(jq -s 'length' <<< "$out" 2>/dev/null)" "1"
check "S2 hookEventName 이 SessionStart 다" \
  "$(jq -r '.hookSpecificOutput.hookEventName' <<< "$out" 2>/dev/null)" "SessionStart"
ctx=$(ctx_of "$out")
first=$(printf '%s\n' "$ctx" | sed -n '1p')
case "$first" in
  '[cc-stage-values] '*) ok "S2 첫 줄이 [cc-stage-values] 표지로 시작한다" ;;
  *) bad "S2 첫 줄이 [cc-stage-values] 표지로 시작한다" "$first" ;;
esac
has "S2 첫 줄이 스테이지 id 를 싣는다" "$first" "(A#2, 세션 시작 시점)"
has "S2 첫 줄이 마지막 블록을 쓰라고 한다" "$first" "블록이 여럿이면 마지막 블록을 쓴다"
missing=0
for n in $NAMES; do
  [ -n "$(line_of "$ctx" "$n")" ] || { missing=$((missing + 1)); printf '  빠진 이름: %s\n' "$n" >&2; }
done
check "S2 허용 목록 이름 열둘이 모두 있다" "$missing" "0"
check "S2 런 id 값" "$(line_of "$ctx" CC_PIPELINE_RUN_ID)" "CC_PIPELINE_RUN_ID=$RID"
check "S2 런 디렉터리 값" "$(line_of "$ctx" CC_PIPELINE_RUN_DIR)" "CC_PIPELINE_RUN_DIR=$RUN_DIR"
check "S2 빈 이름은 (없음)" "$(line_of "$ctx" CC_PIPELINE_SHIFT_ID)" "CC_PIPELINE_SHIFT_ID=(없음)"
check "S2 빈 재진입 카드도 (없음)" "$(line_of "$ctx" CC_PIPELINE_REENTRY_CARD)" "CC_PIPELINE_REENTRY_CARD=(없음)"
hasnt "S2 GRANT 이름이 없다" "$ctx" "CC_PIPELINE_GRANT"
hasnt "S2 GRANT 값이 없다" "$out" "GRANT-MARKER"
hasnt "S2 토큰 값이 없다" "$out" "TOKEN-MARKER"
hasnt "S2 GH_TOKEN 이름이 없다" "$ctx" "GH_TOKEN"
hasnt "S2 GITHUB_TOKEN 이름이 없다" "$ctx" "GITHUB_TOKEN"
check "S2 이름=값 줄은 허용 목록과 파생값 셋뿐이다" \
  "$(printf '%s\n' "$ctx" | sed -n '2,$p' | wc -l | tr -d ' ')" "15"
check "S2 플러그인 루트" "$(line_of "$ctx" CLAUDE_PLUGIN_ROOT)" "CLAUDE_PLUGIN_ROOT=$d/plugin"
check "S2 스테이지 키" "$(line_of "$ctx" 'stage key')" "stage key=A-2"
check "S2 작업 사본 접두" "$(line_of "$ctx" 'working-copy prefix')" \
  "working-copy prefix=$d/tmp/cc-proto-$RID-A-2."

# --- S3 a trailing slash on TMPDIR -----------------------------------------
out=$(full_env TMPDIR="$d/tmp/" bash "$HOOK" < /dev/null)
p=$(line_of "$(ctx_of "$out")" 'working-copy prefix')
hasnt "S3 끝 / 가 붙은 TMPDIR 에서도 접두에 // 가 없다" "$p" "//"
check "S3 그 접두는 / 없는 TMPDIR 의 접두와 같다" "$p" \
  "working-copy prefix=$d/tmp/cc-proto-$RID-A-2."

# --- S4 a routing shift (no stage id) ---------------------------------------
out=$(full_env CC_PIPELINE_STAGE_ID= CC_PIPELINE_SHIFT_ID=shift-7 bash "$HOOK" < /dev/null)
ctx=$(ctx_of "$out")
has "S4 시프트는 첫 줄에 시프트 id 를 싣는다" "$(printf '%s\n' "$ctx" | sed -n '1p')" "(shift-7, 세션 시작 시점)"
check "S4 스테이지 id 는 (없음)" "$(line_of "$ctx" CC_PIPELINE_STAGE_ID)" "CC_PIPELINE_STAGE_ID=(없음)"
check "S4 스테이지 키는 (없음)" "$(line_of "$ctx" 'stage key')" "stage key=(없음)"
check "S4 작업 사본 접두는 (없음)" "$(line_of "$ctx" 'working-copy prefix')" "working-copy prefix=(없음)"

# --- S5 no plugin root ------------------------------------------------------
out=$(full_env CLAUDE_PLUGIN_ROOT= bash "$HOOK" < /dev/null)
check "S5 플러그인 루트가 없으면 (없음)" \
  "$(line_of "$(ctx_of "$out")" CLAUDE_PLUGIN_ROOT)" "CLAUDE_PLUGIN_ROOT=(없음)"

# --- S7 the discuss lead's [cc-lead-read] block ------------------------------
# A bundle directory under the run directory for stage key A-2, as the bundle
# helper writes it: pieces opening with the v2 header, `근거.md` beside them
# and the sibling `.boundary/` directory. The hook reads the step ranges from
# the repository's discuss SKILL.md beside it.
DISCUSS_SKILL="$repo_root/plugins/cc-cmds/skills/design-discuss-unattended/SKILL.md"
bundle="$RUN_DIR/lead-read/A-2"
# piece <file> <lead> <phase> <k> <N> — a piece with the v2 header and one row.
piece() {
  printf '<!-- cc-lead-read v2; lead=%s; dispatch=드라이버; stage=%s; part=%s/%s -->\nrow body\n' \
    "$2" "$3" "$4" "$5" > "$bundle/$1"
}
reset_bundle() { rm -rf "$bundle" "$bundle.boundary"; mkdir -p "$bundle" "$bundle.boundary"; }
plain=$(full_env bash "$HOOK" < /dev/null)
plain_ctx=$(ctx_of "$plain")

reset_bundle
piece 파견전.md design-discuss-unattended 파견전 1 3
piece 파견전-2.md design-discuss-unattended 파견전 2 3
piece 파견전-10.md design-discuss-unattended 파견전 3 3
piece 합성.md design-discuss-unattended 합성 1 1
piece 트리거-정지기록.md design-discuss-unattended 트리거:정지기록 1 1
printf '<!-- cc-lead-read-evidence v1; -->\n' > "$bundle/근거.md"
printf 'boundary\n' > "$bundle.boundary/경계기준.md"
out=$(printf '{"hook_event_name":"SessionStart","source":"compact"}' | full_env bash "$HOOK"); rc=$?
ctx=$(ctx_of "$out")
check "S7 토론 번들에서 rc 0" "$rc" "0"
check "S7 출력이 JSON 한 개다" "$(jq -s 'length' <<< "$out" 2>/dev/null)" "1"
check "S7 스테이지 값 블록이 그대로 앞에 있다" "${ctx:0:${#plain_ctx}}" "$plain_ctx"
lead_part="${ctx:${#plain_ctx}}"
check "S7 스테이지 값 블록 바로 뒤가 [cc-lead-read] 블록이다" \
  "$(printf '%s\n' "$lead_part" | sed -n '2p' | cut -c1-14)" "[cc-lead-read]"
check "S7 파견전 줄이 part 순서다" "$(printf '%s\n' "$lead_part" | grep -E '^파견전: ')" \
  "파견전: $bundle/파견전.md, $bundle/파견전-2.md, $bundle/파견전-10.md"
check "S7 단계 줄이 바이트 순이다" \
  "$(printf '%s\n' "$lead_part" | grep -E '^[^ ]+: /' | cut -d: -f1 | tr '\n' ' ')" "트리거 파견전 합성 "
check "S7 트리거 단계 줄" "$(printf '%s\n' "$lead_part" | grep -E '^트리거:정지기록: ')" \
  "트리거:정지기록: $bundle/트리거-정지기록.md"
hasnt "S7 근거.md 가 목록에 없다" "$lead_part" "근거.md"
hasnt "S7 .boundary 가 목록에 없다" "$lead_part" ".boundary"
has "S7 복구 규칙 줄이 있다" "$lead_part" \
  "복구 규칙: After any compaction, Read in one response every piece of the phase you are in as the last"
has "S7 복구 규칙은 토론 SKILL.md 의 섹션을 가리킨다" "$lead_part" "the design-discuss-unattended SKILL.md's section"
ranges=$(printf '%s\n' "$lead_part" | grep -E '^SKILL.md 섹션 줄 범위: ' | sed 's/^SKILL.md 섹션 줄 범위: //')
steps_in_skill=$(grep -c -E '^### Step' "$DISCUSS_SKILL" | tr -d ' ')
steps_in_ranges=$(printf '%s' "$ranges" | awk -F '; ' '{ print NF }')
check "S7 범위 줄이 ### Step 표제마다 하나다" "$steps_in_ranges" "$steps_in_skill"
bad_start=""
while IFS= read -r hl; do
  n="${hl%%:*}"; h="${hl#*:}"
  case "; $ranges" in
    *"; $h=$n-"*) ;;
    *) bad_start="$bad_start [$h@$n]" ;;
  esac
done < <(grep -n -E '^### Step' "$DISCUSS_SKILL")
check "S7 범위의 시작이 표제 줄 번호와 같다" "$bad_start" ""

# A bundle of the solo lead only: the output is the plain output.
reset_bundle
piece 파견전.md design-solo-unattended 파견전 1 1
out=$(full_env bash "$HOOK" < /dev/null)
check "S7 단독 번들만 있으면 출력이 번들 없는 출력과 같다" "$out" "$plain"

# A discuss bundle with one broken header: the output is the plain output.
reset_bundle
piece 파견전.md design-discuss-unattended 파견전 1 1
printf 'not a header\n' > "$bundle/합성.md"
out=$(full_env bash "$HOOK" < /dev/null)
check "S7 머리가 깨진 조각이 있으면 출력이 번들 없는 출력과 같다" "$out" "$plain"

# Enough pieces to pass 9,000 bytes: the stage values whole, then one line.
reset_bundle
i=1
while [ "$i" -le 120 ]; do
  piece "합성-$i.md" design-discuss-unattended 합성 "$i" 120
  i=$((i + 1))
done
out=$(full_env bash "$HOOK" < /dev/null); rc=$?
ctx=$(ctx_of "$out")
check "S7 상한을 넘어도 rc 0" "$rc" "0"
check "S7 상한을 넘으면 스테이지 값 블록 뒤에 생략 한 줄만 있다" "$ctx" \
  "$plain_ctx
[cc-lead-read] 생략 — 출력 상한"

# --- S8 the review lead's [cc-lead-read] block -------------------------------
# The same directory with the review lead's phases: the block names that lead,
# takes the section ranges from its SKILL.md (its fix record, lead-fix and
# re-check sections besides the steps, and the `#### ` part of Step 4 by
# itself) and carries its own recovery rule.
REVIEW_SKILL="$repo_root/plugins/cc-cmds/skills/review-unattended/SKILL.md"
review_heads='^(### Step|#### Lead reproduction run and the refusal and check table$|## The fix record and its path|## Lead-fix mode|## Re-check of the cap cycle)'
reset_bundle
i=1
while [ "$i" -le 4 ]; do
  if [ "$i" -eq 1 ]; then f=파견전.md; else f="파견전-$i.md"; fi
  piece "$f" review-unattended 파견전 "$i" 4
  i=$((i + 1))
done
piece 라운드2+.md review-unattended 라운드2+ 1 1
piece 재진입.md review-unattended 재진입 1 2
piece 재진입-2.md review-unattended 재진입 2 2
piece 합성.md review-unattended 합성 1 2
piece 합성-2.md review-unattended 합성 2 2
for t in P0재현 재확인 복구 리드수정 정지기록 무응답 재파견 델타 비PR P1항목 집계밖 저장 정리; do
  piece "트리거-$t.md" review-unattended "트리거:$t" 1 1
done
piece 구성원공용.md review-unattended 구성원공용 1 1
out=$(full_env bash "$HOOK" < /dev/null); rc=$?
ctx=$(ctx_of "$out")
check "S8 리뷰 번들에서 rc 0" "$rc" "0"
check "S8 스테이지 값 블록이 그대로 앞에 있다" "${ctx:0:${#plain_ctx}}" "$plain_ctx"
lead_part="${ctx:${#plain_ctx}}"
has "S8 블록이 리뷰 리드의 것이다" "$(printf '%s\n' "$lead_part" | sed -n '2p')" "[cc-lead-read] 리뷰 리드 번들 조각"
hasnt "S8 보통 크기의 블록은 출력 상한 안이다" "$lead_part" "생략 — 출력 상한"
ctx_bytes=$(printf '%s' "$ctx" | LC_ALL=C wc -c | tr -d ' ')
check "S8 모든 트리거를 넣은 출력이 9,000 바이트 이하다($ctx_bytes)" \
  "$([ "$ctx_bytes" -le 9000 ] && echo 예 || echo 아니오)" "예"
check "S8 파견전 줄이 part 순서다" "$(printf '%s\n' "$lead_part" | grep -E '^파견전: ')" \
  "파견전: $bundle/파견전.md, $bundle/파견전-2.md, $bundle/파견전-3.md, $bundle/파견전-4.md"
check "S8 구성원공용 줄이 있다" "$(printf '%s\n' "$lead_part" | grep -E '^구성원공용: ')" \
  "구성원공용: $bundle/구성원공용.md"
# The phases a compacted lead goes back to or enters next.
check "S8 재진입 줄이 part 순서다" "$(printf '%s\n' "$lead_part" | grep -E '^재진입: ')" \
  "재진입: $bundle/재진입.md, $bundle/재진입-2.md"
check "S8 라운드2+ 줄이 있다" "$(printf '%s\n' "$lead_part" | grep -E '^라운드2\+: ')" \
  "라운드2+: $bundle/라운드2+.md"
check "S8 트리거:재파견 줄이 있다" "$(printf '%s\n' "$lead_part" | grep -E '^트리거:재파견: ')" \
  "트리거:재파견: $bundle/트리거-재파견.md"
ranges=$(printf '%s\n' "$lead_part" | grep -E '^SKILL.md 섹션 줄 범위: ' | sed 's/^SKILL.md 섹션 줄 범위: //')
bad_range=""; nheads=0
while IFS= read -r hl; do
  n="${hl%%:*}"; h="${hl#*:}"; nheads=$((nheads + 1))
  # Step 4 also ends at a `#### ` heading; the other steps keep theirs inside.
  case "$h" in "### Step 4: "*|"#### "*) sub4=1 ;; *) sub4=0 ;; esac
  e=$(LC_ALL=C awk -v s="$n" -v sub4="$sub4" '
    /^(```|~~~)/ { f = !f; next }
    !f && NR > s && (/^##(#)? / || (sub4 && /^#### /)) { print NR - 1; d = 1; exit }
    END { if (!d) print NR }' "$REVIEW_SKILL")
  case "; $ranges; " in
    *"; $h=$n-$e; "*) ;;
    *) bad_range="$bad_range [$h@$n-$e]" ;;
  esac
done < <(grep -n -E "$review_heads" "$REVIEW_SKILL")
check "S8 범위의 시작과 끝이 실제 표제와 맞는다" "$bad_range" ""
check "S8 스텝 밖 세 섹션이 범위 줄에 있다" \
  "$(printf '%s' "$ranges" | awk -F '; ' '{ for (i = 1; i <= NF; i++) if ($i ~ /^## /) c++; print c + 0 }')" "3"
check "S8 Step 4 의 재현 실행 부분이 제 범위를 하나 가진다" \
  "$(printf '%s' "$ranges" | awk -F '; ' '{ for (i = 1; i <= NF; i++) if ($i ~ /^#### /) c++; print c + 0 }')" "1"
check "S8 범위 수가 표제 수와 같다" \
  "$(printf '%s' "$ranges" | awk '{ print gsub(/=[0-9]+-[0-9]+(; |$)/, "") }')" "$nheads"
# The rule is the SKILL.md's own pointer sentence up to its no-block clause,
# with `this file's` spelled as that SKILL.md, then the paragraph on the
# dispatches that spawn no review team. Without that paragraph a lead fix or a
# recovery, whose round 1 never comes, would read the `파견전` pieces again
# after every compaction.
ptr=$(grep -E '^After any compaction, ' "$REVIEW_SKILL")
ptr="${ptr%% When there is no \`\[cc-lead-read\]\`*}"
ptr="${ptr%%"this file's"*}the review-unattended SKILL.md's${ptr#*"this file's"}"
noteam=$(grep -E '^\*\*A dispatch that spawns no review team has no round 1, ' "$REVIEW_SKILL")
check "S8 팀 없는 디스패치 단락이 SKILL.md 에 한 줄 있다" \
  "$(printf '%s\n' "$noteam" | grep -c . | tr -d ' ')" "1"
for m in --lead-fix --recover; do
  has "S8 그 단락이 $m 을 이름한다" "$noteam" "Under \`$m\`"
done
check "S8 복구 규칙이 SKILL.md 의 포인터 문장과 팀 없는 디스패치 단락이다" \
  "$(printf '%s\n' "$lead_part" | grep -E '^복구 규칙: ')" "복구 규칙: $ptr $noteam"

# Pieces of both leads: the lead of the first piece in name order is kept.
piece 가.md design-discuss-unattended 파견전 1 1
out=$(full_env bash "$HOOK" < /dev/null)
lead_part=$(ctx_of "$out")
has "S8 두 리드가 섞이면 이름순 첫 조각의 리드로 싣는다" "$lead_part" "[cc-lead-read] 토론 리드"
hasnt "S8 두 리드가 섞이면 다른 리드의 조각은 싣지 않는다" "$lead_part" "$bundle/합성.md"

reset_bundle
piece 파견전.md design-audit-unattended 파견전 1 1
out=$(full_env bash "$HOOK" < /dev/null)
check "S8 감사 번들만 있으면 출력이 번들 없는 출력과 같다" "$out" "$plain"

reset_bundle
i=1
while [ "$i" -le 120 ]; do
  piece "합성-$i.md" review-unattended 합성 "$i" 120
  i=$((i + 1))
done
out=$(full_env bash "$HOOK" < /dev/null)
check "S8 상한을 넘으면 스테이지 값 블록 뒤에 생략 한 줄만 있다" "$(ctx_of "$out")" \
  "$plain_ctx
[cc-lead-read] 생략 — 출력 상한"
rm -rf "$bundle" "$bundle.boundary"

# --- S6 structure: the names are a fixed list ------------------------------
# Comment lines are left out: the header explains what is kept out by name.
code=$(grep -v -E '^[[:space:]]*#' "$HOOK")
check "S6 (구조) 훅이 환경 전체를 훑지 않는다" \
  "$(printf '%s\n' "$code" | grep -c -E 'compgen|declare -p|export -p|\$\((env|printenv)|^[[:space:]]*(env|printenv)([[:space:]]|$)' | tr -d ' ')" "0"
check "S6 (구조) 훅 코드에 GRANT 이름이 없다" "$(printf '%s\n' "$code" | grep -c 'GRANT' | tr -d ' ')" "0"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
