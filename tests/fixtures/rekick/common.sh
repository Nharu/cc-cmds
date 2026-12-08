# shellcheck shell=bash
# Helpers shared by scripts/test-rekick.sh, scripts/test-rekick-part2.sh and
# scripts/test-rekick-adopt.sh:
# the pass and fail counters and the assertions, the writers of a previous
# run's files (manifest, authorization record, ledger, run directory), the
# helper's callers, and the seat's render-and-verify path. A suite sources this
# after it has set up its own environment. Every function reads the suite's
# globals (WORK, BASE, WT, CG, RK, KD, DRIVER, DOC, DOCSHA and the P_* knobs)
# when it is called, not when it is defined.

passed=0
failed=0

ok()    { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' 가 없다: $(printf '%s' "$2" | tr '\n' ' ' | cut -c1-400)" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1" "'$3' 가 있다" ;; *) ok "$1" ;; esac; }

sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1; }

# drv <manifest> <function> — one driver function over a manifest, through the
# definitions-only seam, from inside the fixture repository.
drv() {
  ( cd "$WT" && CC_ORCH_SOURCE_ONLY=1 bash -c 'd="$1"; m="$2"; f="$3"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; "$f"' \
      _ "$DRIVER" "$1" "$2" 2>/dev/null )
}
# seal <manifest> — fill both digests from the driver's own serializers.
seal() {
  local td bd
  td=$(drv "$1" canonical_targets | shasum -a 256 | cut -d' ' -f1)
  bd=$(drv "$1" binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
  sed -e "s/@TD@/$td/" -e "s/@BD@/$bd/" "$1" > "$1.t" && mv "$1.t" "$1"
}
# mf_check <manifest> — the driver's `check_manifest`, the second of the two
# steps of the defaults suite's `mf_run` (the digests are already derived).
mf_check() {
  ( cd "$WT" && CC_ORCH_SOURCE_ONLY=1 \
    bash -c 'd="$1"; m="$2"; e="$3"; set --; . "$d" >/dev/null 2>&1; set +e; MANIFEST="$m"; ( check_manifest ) >/dev/null 2>"$e"' \
      _ "$DRIVER" "$1" "$WORK/check.err" )
}

# write_manifest <path> <id> — the previous run's manifest. Knobs (all optional):
#   P_KAT P_DL P_PLAN P_DOC P_CUT P_AXES P_RULES P_EXTRA P_NOIV P_INTENT P_PROBE
#   P_AA (the apply actor, with an apply point beside it) P_AUTOADOPT (the auto-adoption row's class)
#   P_NOROSTER (no design roster row, as a solo-audit plan has none)
#   P_DOCSHA (the frozen document hash line, as a kickoff whose graph keeps the design writes it)
write_manifest() {
  local m="$1" id="$2" doc="${P_DOC:-$DOC}" cut="${P_CUT:-머지}" ivsha
  ivsha=$(sha "$BASE/docs/pipeline-run/$id.interview.md")
  {
    printf '# 파이프라인 런 매니페스트 — %s\n' "$id"
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$id"
    printf '     anchor-kind=repo; anchor-key=t/rk;\n'
    printf '     owner-doc=%s; origin-worktree=%s;\n' "$doc" "$WT"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: %s\n**런 id**: %s\n' "${P_KAT:-$KAT0}" "$id"
    printf '**앵커 종류**: repo\n**앵커 키**: t/rk\n**사용자 확인 문면**: 재킥오프 픽스처\n\n'
    printf '## 의도\n```text\n%s\n```\n\n' "${P_INTENT:-$INTENT}"
    printf '## 대상\n**대상 맵 다이제스트**: @TD@\n'
    printf -- '- `target` | 별칭=rk | 메인 워크트리=%s | 공통 git 디렉터리=%s | 베이스 브랜치=main | 홈=예 | 원격 슬러그=t/rk | 절단점=%s | 말단 행위 상한=없음\n\n' "$WT" "$CG" "$cut"
    printf '## 요소\n**설계 문서**: %s\n' "$doc"
    [ -z "${P_DOCSHA:-}" ] || printf '**설계 문서 전체 sha256**: %s\n' "$P_DOCSHA"
    [ -z "${P_PROBE:-}" ] || printf '**적용 프로브**: %s\n' "$P_PROBE"
    [ -z "${P_AA:-}" ] || printf '**적용 지점**: `%s`\n' "$ACK_CMD"
    printf '**적용 주체**: %s\n\n' "${P_AA:-(해당 없음)}"
    printf '## 실행 계획\n**승인 문면**: 진행\n```json\n%s\n```\n\n' "${P_PLAN:-$PLAN4}"
    if [ -n "${P_RULES:-}" ]; then printf '## 룰 설정\n%s\n\n' "$P_RULES"; fi
    printf '## 인가\n**구속 다이제스트**: @BD@\n**런 최대 절단점**: %s\n**종료 지점**: 픽스처가 끝나면\n' "$cut"
    printf '**벽시계 마감**: %s\n**시각 정합 마커**: 없음\n' "${P_DL:-$DL0}"
    [ -z "${P_AXES:-}" ] || printf '%s\n' "$P_AXES"
    printf '**사다리 가용 단 수**: 4\n**미선언 상황 처분**: park\n'
    # P_CLSFX set to empty leaves the clause row without a disposition.
    printf -- '- `종료 절` | id=C1 | 문면=픽스처 절%s\n' "${P_CLSFX- | 근거 처분=런 안 사실}"
    printf -- '- `사전 인가` | 형태=git worktree | 사유=픽스처\n'
    printf -- '- `자동 채택` | 판단 부류=%s | 상한=없음 | 심각도 상한=minor | 사유=픽스처\n' "${P_AUTOADOPT:-스테이지-재시도}"
    if [ -z "${P_NOIV:-}" ]; then
      printf -- '- `사전 인가` | 인터뷰 기록=docs/pipeline-run/%s.interview.md | sha256=%s\n' "$id" "${ivsha:-0000000000000000000000000000000000000000000000000000000000000000}"
    fi
    [ -n "${P_NOROSTER:-}" ] || printf -- '- `설계 로스터` | 역할=architecture | 범위=구조 | 모델=opus\n'
    [ -z "${P_EXTRA:-}" ] || printf '%s\n' "$P_EXTRA"
    if [ "${P_AA:-}" = "파이프라인" ]; then ack_row "${P_PROBE:-}"; fi
  } > "$m"
  seal "$m"
}

# The apply command a pipeline-apply fixture names: a repository path, so the
# manifest check leaves the entry bytes to the pre-apply check.
ACK_CMD='bash deploy/apply.sh'
# ack_row <probe line value> — the `적용 점검` row the kickoff's check would
# print for ACK_CMD and that probe (backticks stripped as the driver strips
# them), with a fixed entry hash and base commit.
ack_row() {
  local probe="${1#\`}"; probe="${probe%\`}"
  printf -- '- `적용 점검` | 결과=통과 | 명령 sha256=%s | 프로브 sha256=%s | 진입 sha256=%s | 대상=rk | 기준 커밋=%s | 미룸=0\n' \
    "$(printf '%s' "$ACK_CMD" | shasum -a 256 | cut -d' ' -f1)" "$(printf '%s' "$probe" | shasum -a 256 | cut -d' ' -f1)" \
    "$(printf 'fixture entry\n' | shasum -a 256 | cut -d' ' -f1)" 0000000000000000000000000000000000000000
}
# ack_add <draft> — what 5c does on a re-kickoff whose draft dropped the
# previous `적용 점검` row: add a fresh row under the binding digest line and
# fill that digest again.
ack_add() {
  local row bd
  row=$(ack_row "$(awk -F'\\*\\*: ' '$1 == "**적용 프로브" { print $2; exit }' "$1")")
  awk -v r="$row" '{ print } /^\*\*구속 다이제스트\*\*: / { print r }' "$1" > "$1.t" && mv "$1.t" "$1"
  bd=$(drv "$1" binding_set_bytes | shasum -a 256 | cut -d' ' -f1)
  awk -v d="$bd" '/^\*\*구속 다이제스트\*\*: / { print "**구속 다이제스트**: " d; next } { print }' "$1" > "$1.t" && mv "$1.t" "$1"
}

# grant_block <id> <cut> [종료 지점] [사용자 확인 문면] [설계 문서 전체 sha256]
grant_block() {
  printf '## 인가 %s\n**인가 일시**: 2026-10-01T00:00:00Z\n**종료 지점**: %s\n' "$1" "${3:-픽스처가 끝나면}"
  printf '**권한 절단점**: %s\n**말단 행위 상한**: 없음\n**직렬 웨이브 고지**: 해당 없음\n' "$2"
  printf '**시각 정합 마커**: 없음\n**사용자 확인 문면**: %s\n' "${4:-재킥오프 픽스처}"
  printf '**설계 문서 전체 sha256**: %s\n**보고서**: %s/docs/pipeline-run/%s.md\n' "${5:-(해당 없음)}" "$BASE" "$1"
}
# write_grant <id> <owner-doc> <block file|-> — the record, header and blocks.
write_grant() {
  {
    printf '# 파이프라인 인가 기록 — %s\n' "$1"
    printf '<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=%s; origin-worktree=%s; NOT a design doc; mechanism-local, never staged by a skill -->\n\n' "$2" "$WT"
    if [ "$3" = "-" ]; then grant_block "$1" "${P_GCUT:-머지}"; else cat "$3"; fi
  } > "$BASE/docs/pipeline-grant/$1.md"
}

# mk_prev <id> — a stopped previous run in full: interview record, manifest,
# authorization record, an empty ledger at `<base>/docs/pipeline-run/<id>.md`,
# its run directory with `ledger-path` and a lineage naming the session `s-<id>`,
# and that session's index naming the run. Leaves FX_* on this run, so the
# fixture row writers append to its ledger.
mk_prev() {
  local id="$1"
  printf '# 파이프라인 런 인터뷰 기록 — %s\n\n픽스처 인터뷰 %s\n' "$id" "$id" > "$BASE/docs/pipeline-run/$id.interview.md"
  write_manifest "$BASE/docs/pipeline-run/$id.plan.md" "$id"
  write_grant "$id" "${P_DOC:-$DOC}" -
  fx_mkrun "$id"
  rm -f "$FX_LEDGER"
  FX_LEDGER="$BASE/docs/pipeline-run/$id.md"
  : > "$FX_LEDGER"
  export FX_LEDGER
  fx_ledger_path
  printf '%s\n' "s-$id" > "$FX_RUN_DIR/session-lineage"
  fx_session_index "s-$id" "$id"
}

# rk_as <sid> <args…> — the helper as a kickoff in that session, from a
# directory outside the fixture repository.
rk_as() {
  local sid="$1"; shift
  ( cd "$WORK" && CLAUDE_CODE_SESSION_ID="$sid" "$BASH" "$RK" "$@" 2>"$WORK/rk.err" )
}
rk() { ( cd "$WORK" && "$BASH" "$RK" "$@" 2>"$WORK/rk.err" ); }
# col <output> <key> [n] — column n (default 2) of the first line keyed <key>.
col() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" -v c="${3:-2}" '$1 == k { print $c; exit }'; }
cnt() { printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { n++ } END { print n + 0 }'; }

# vs <label> <want 통과|실패> <draft> <asked> [want check name] [--grant file]
# — verify-subset of the draft against VS_PREV (sealed by VS_PMSHA and
# VS_PGSHA), asserted under the `7:` label prefix. The call's standard output is
# kept in $WORK/vs.out, so an assertion that needs the same call again — same
# draft, same arguments, nothing changed in between — reads it with vs_again
# instead of calling verify-subset twice.
vs() {
  local label="$1" want="$2" d="$3" a="$4" name="${5:-}"
  shift 5 2>/dev/null || shift $#
  rk verify-subset "$d" "$VS_PREV" --expect-sha256 "$VS_PMSHA" --expect-grant-sha256 "$VS_PGSHA" --asked "$a" "$@" > "$WORK/vs.out"
  vs_again "$label" "$want" "$name"
}
# vs_again <label> <want 통과|실패> [want check name] — vs's assertions over the
# output the last vs call kept.
vs_again() {
  local label="$1" want="$2" name="${3:-}" o
  o=$(cat "$WORK/vs.out")
  check "7: $label" "$(col "$o" 판정)" "$want"
  [ "$(col "$o" 판정)" = "$want" ] || printf '%s\n' "$o" | grep -E '^(판정|불일치)' >&2
  if [ -n "$name" ]; then has "7: $label — 실패한 검사는 $name 이다" "$(col "$o" 판정 3)" "$name"; fi
}

# src_sum <id> — one hash over everything a detection must leave alone.
src_sum() {
  local id="$1" rd="$XDG_STATE_HOME/cc-cmds/run/$1" f
  {
    for f in "$BASE/docs/pipeline-run/$id.plan.md" "$BASE/docs/pipeline-grant/$id.md" \
             "$BASE/docs/pipeline-run/$id.md" "$BASE/docs/pipeline-run/$id.interview.md"; do
      printf '%s %s\n' "$f" "$(sha "$f")"
    done
    find "$rd" "$XDG_STATE_HOME/cc-cmds/session" -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s %s\n' "$f" "$(sha "$f")"
    done
  } | shasum -a 256 | cut -d' ' -f1
}

# blanks <out> <scope<TAB>key<TAB>value>… — a saved 5o output holding `빈칸` rows.
blanks() {
  local out="$1"; shift
  { printf 'cc-kickoff-defaults v1\n'
    for r in "$@"; do printf '빈칸\t%s\t기본값 파일\t0\t효과\n' "$r"; done; } > "$out"
}

# seat_end <token> [종료 부류] — progress (unless SEAT_NOPROG), the end row, done.
seat_end() {
  [ -n "${SEAT_NOPROG:-}" ] || fx_row 'cycle' "id=1" "상태=완료"
  if [ -n "${2:-}" ]; then
    fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=$1" "종료 부류=$2" "근거=픽스처"
  else
    fx_row '자율 승인' "kind=boundary" "결정=종료" "대상=-" "기준=픽스처" "재킥 원인=$1" "근거=픽스처"
  fi
  fx_done
}

# seat_link <src> <new> [render args…] — items 2, 5 and 7.1–7.5 of the seat's
# path; SL_AUTO empty takes the person's path instead. Sets SL_RC (render),
# SL_VS (verify-subset verdict), SL_VSN (its failed check names), SL_OUT (the draft, written only on 0). SL_DOC
# and SL_DOCSHA name the design document of a source that is not on DOC. The
# stderr of the render and of verify-subset land in sl.rerr and sl.verr; SL_MID
# names a function run between the two calls.
seat_link() {
  local src="$1" new="$2" auto="${SL_AUTO---auto}" v c conf; shift 2
  : > "$WORK/sl.rerr"; : > "$WORK/sl.verr"
  local pm="$BASE/docs/pipeline-run/$src.plan.md"
  v=$(rk verify --prev "$src" --base "$BASE")
  SL_PMS=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "매니페스트" { print $3 }')
  SL_PGS=$(printf '%s\n' "$v" | awk -F'\t' '$1 == "해시" && $2 == "인가 기록" { print $3 }')
  SL_KAT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # shellcheck disable=SC2086
  c=$("$BASH" "$KD" --carry "$pm" --kickoff-at "$SL_KAT" --expect-sha256 "$SL_PMS" $auto 2>/dev/null)
  SL_DL=$(printf '%s\n' "$c" | awk -F'\t' '$1 == "마감" && $2 == "ok" { print $3 }')
  [ -f "${SL_ASKED:-}" ] || { SL_ASKED="$WORK/asked-seat"; : > "$SL_ASKED"; }
  SL_OUT="$BASE/docs/pipeline-run/$new.plan.md"; SL_VS=""; SL_VSN=""
  # shellcheck disable=SC2086
  rk render-manifest $auto --prev "$src" --base "$BASE" --run-id "$new" --kickoff-at "$SL_KAT" --deadline "$SL_DL" \
     --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" --asked "$SL_ASKED" "$@" > "$WORK/sl.draft"; SL_RC=$?
  cp "$WORK/rk.err" "$WORK/sl.rerr"
  [ "$SL_RC" = 0 ] && [ -s "$WORK/sl.draft" ] || return 0
  cp "$WORK/sl.draft" "$SL_OUT"
  if grep -q '^- `사전 인가` | 인터뷰 기록=' "$SL_OUT"; then
    rk render-interview --prev "$src" --base "$BASE" --expect-sha256 "$SL_PMS" > "$BASE/docs/pipeline-run/$new.interview.md"
  fi
  conf=$(awk -F': ' '$1 == "**사용자 확인 문면**" { print $2 }' "$SL_OUT")
  grant_block "$new" "${P_GCUT:-머지}" '픽스처가 끝나면' "$conf" "${SL_DOCSHA:-$DOCSHA}" > "$WORK/sl.block"
  [ -z "${SL_MID:-}" ] || "$SL_MID"
  # shellcheck disable=SC2086
  v=$(rk verify-subset "$SL_OUT" "$pm" --expect-sha256 "$SL_PMS" --expect-grant-sha256 "$SL_PGS" \
        --asked "$SL_ASKED" --grant "$WORK/sl.block" $auto)
  SL_VS=$(col "$v" 판정); SL_VSN=$(col "$v" 판정 3)
  cp "$WORK/rk.err" "$WORK/sl.verr"
  write_grant "$new" "${SL_DOC:-$DOC}" "$WORK/sl.block"
}
