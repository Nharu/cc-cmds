#!/usr/bin/env bash
# test-stale-run-cleanup.sh — `stale-run-cleanup.sh`, the one-time cleanup of
# runs without a `done` and of the worktrees left behind.
#
# WHAT IS ASSERTED: that `list` changes nothing and sorts every run and worktree
# into the right file, and that `apply` closes and removes exactly the lines that
# still hold. The judgements themselves belong to `test-run-liveness.sh`. The
# gate and `gh` are stubs; the gate stub records its arguments, its directory and
# its umask, and writes `done`.
#
# Compatibility: bash 3.2.

set -uo pipefail

export CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_DASHBOARD=off
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
# shellcheck source=run-fixture.sh
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-stale-run-cleanup.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
TREE="$WORK/tree"
export XDG_STATE_HOME="$TREE/state"
export FLEET_PACE_ROOT="$TREE/pace"
export CC_SYSCTL_TEST_VALUES="kern.waketime=1797000000"
trap 'fx_reap; rm -rf "$WORK"' EXIT
fx_require_isolated_state

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf 'PASS: %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1"; [ -z "${2:-}" ] || printf '    %s\n' "$2"; }
check() {
  # check <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "기대 '$3', 관측 '$2'"; fi
}
has() {
  # has <name> <text> <part>
  case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' 이 없음 — 관측 '$2'" ;; esac
}
tree_list() { find "$TREE" -print | LC_ALL=C sort; find "$TREE" -type f -exec cksum {} + | LC_ALL=C sort; }
tool() {
  # tool <arg>... — stdout in $WORK/out, stderr in $WORK/err, status in RC.
  RC=0
  ( cd "$WORK" && "$BASH" "$ORCH/stale-run-cleanup.sh" "$@" ) > "$WORK/out" 2> "$WORK/err" || RC=$?
}

ROOT="$XDG_STATE_HOME/cc-cmds/run"
REPO="$TREE/repo"
DOCS="$REPO/docs/pipeline-run"
BADREPO="$TREE/other"
PAST=2020-01-01T00:00:00Z
FUTURE=2099-01-01T00:00:00Z
TAB=$(printf '\t')
mkdir -p "$ROOT" "$DOCS" "$BADREPO" "$FLEET_PACE_ROOT" "$WORK/bin"

# --- 스텁 --------------------------------------------------------------------
cat > "$WORK/gate.sh" <<'EOF'
printf '%s\n' "$*" >> "$STUB_LOG/gate.log"
id=${3##*/}; id=${id%.plan.md}
printf '%s\t%s\t%s\n' "$id" "$(pwd -P)" "$(umask)" >> "$STUB_LOG/gate.env"
[ "$id" != "$STUB_GATE_FAILS" ] || exit 5
printf 'gate stub\n' > "$XDG_STATE_HOME/cc-cmds/run/$id/done"
EOF
cat > "$WORK/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG/gh.log"
case " $* " in
  *' -R o/good '*) cat "$STUB_LOG/prs.json" ;;
  *) printf 'https://x:SECRETTOKEN@github.com\n' >&2; exit 4 ;;
esac
EOF
# Another writer's `done` appears between the judgement and the link.
cat > "$WORK/bin/ln" <<'EOF'
#!/usr/bin/env bash
case "$2" in */"$STUB_LN_LOSES"/done) printf 'first writer\n' > "$2" ;; esac
exec "$STUB_REAL_LN" "$@"
EOF
chmod +x "$WORK/bin/gh" "$WORK/bin/ln"
export STUB_LOG="$WORK" STUB_REAL_LN STUB_GATE_FAILS STUB_LN_LOSES
STUB_REAL_LN=$(command -v ln)
export CC_REMOTE_GH="$WORK/bin/gh" CC_STALE_CLEANUP_GATE="$WORK/gate.sh"
: > "$WORK/gate.log"; : > "$WORK/gh.log"

# --- 레포 --------------------------------------------------------------------
new_repo() {
  # new_repo <dir> <origin>
  ( cd "$1" && git init -q -b master . && printf 'ig/\ndocs/\n' > .gitignore && printf 'a\n' > f \
    && git add .gitignore f && git commit -qm c1 && git config remote.origin.url "$2" )
}
new_repo "$REPO" https://x:SECRETTOKEN@github.com/o/good.git
new_repo "$BADREPO" git@github.com:o/bad.git

wt() {
  # wt <run id> <suffix> [<main>] — a worktree on its own branch; its path in WT.
  local main="${3:-$REPO}"
  WT="$main-run-$1-$2"
  ( cd "$main" && git worktree add -q -b "seg/$1-$2" "$WT" )
}
wt_detached() {
  WT="$REPO-run-$1-$2"
  ( cd "$REPO" && git worktree add -q --detach "$WT" )
}

# --- 런 ----------------------------------------------------------------------
manifest() {
  # manifest <file> <run id> <deadline> [<origin worktree, or - for none>]
  local origin="origin-worktree=${4:-$REPO}; "
  [ "${4:-}" != - ] || origin=""
  { printf '# 파이프라인 런 매니페스트 — %s\n' "$2"
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$2"
    printf '     owner-doc=(없음); %sNOT a design doc -->\n\n## 대상\n' "$origin"
    printf -- '- `target` | 별칭=good | 메인 워크트리=%s | 베이스 브랜치=master\n' "$REPO"
    printf -- '- `target` | 별칭=bad | 메인 워크트리=%s | 베이스 브랜치=master\n' "$BADREPO"
    printf -- '- `target` | 별칭=gone | 메인 워크트리=%s | 베이스 브랜치=master\n' "$TREE/no-such-repo"
    printf '\n## 인가\n**벽시계 마감**: %s\n' "$3"; } > "$1"
}
run() {
  # run <id> [<deadline>] [<segment state>]
  fx_mkrun "$1"
  rm -f "$FX_LEDGER"
  FX_LEDGER="$DOCS/$1.md"
  : > "$FX_LEDGER"
  fx_row run "id=$1"
  fx_segment S1 "${3:-구현중}"
  fx_ledger_path
  manifest "$DOCS/$1.plan.md" "$1" "${2:-$PAST}"
}
pin() {
  # pin <gate text> — the run's pinned copy of the plugin.
  mkdir -p "$FX_RUN_DIR/plugin/cc-cmds/orchestrator"
  printf 'x\n' > "$FX_RUN_DIR/plugin-pin"
  printf '%s\n' "$1" > "$FX_RUN_DIR/plugin/cc-cmds/orchestrator/gate.sh"
}

CLOSE=20200101-00000001;  run "$CLOSE"; wt "$CLOSE" A; WT_CLOSE=$WT
NOVERB=20200101-00000002; run "$NOVERB"; pin 'gate_verb_propose_done() {'; wt "$NOVERB" A; WT_NOVERB=$WT
VERB=20200101-00000003;   run "$VERB"; pin 'gate_verb_end_abandoned() {'
APPROVAL=20200101-00000004; run "$APPROVAL"; fx_approval a1 대기; wt "$APPROVAL" A; WT_APPROVAL=$WT
HALT=20200101-00000005;   run "$HALT"; mkdir "$FX_RUN_DIR/halt"; printf 'x\n' > "$FX_RUN_DIR/halt/S1#1.md"
UNREAD=20200101-00000006; fx_mkrun "$UNREAD"; manifest "$DOCS/$UNREAD.plan.md" "$UNREAD" "$PAST"
printf 'manifest=%s\n' "$DOCS/$UNREAD.plan.md" > "$FX_RUN_DIR/seat-call"
LOST=20200101-00000007;   fx_mkrun "$LOST"
NODL=20200101-00000008;   run "$NODL" 없음
BEFORE=20200101-00000009; run "$BEFORE" "$FUTURE"; wt "$BEFORE" A; WT_BEFORE=$WT; printf 'x\n' > "$WT/new"
ALIVE=20200101-0000000a;  run "$ALIVE"; fx_stage_live S1
TERM_RUN=20200101-0000000b; run "$TERM_RUN" "$PAST" 머지됨; wt "$TERM_RUN" A; WT_TERM=$WT
GATEFAIL=20200101-0000000c; run "$GATEFAIL"; wt "$GATEFAIL" A; WT_GATEFAIL=$WT
CHANGED=20200101-0000000d; run "$CHANGED"
DROPPED=20200101-0000000e; run "$DROPPED"; wt "$DROPPED" A; WT_DROPPED=$WT
LATER=20200101-0000000f;  run "$LATER"
LOSES=20200101-00000010;  fx_mkrun "$LOSES"; manifest "$DOCS/$LOSES.plan.md" "$LOSES" "$PAST"
printf 'manifest=%s\n' "$DOCS/$LOSES.plan.md" > "$FX_RUN_DIR/seat-call"
HOMELESS=20200101-00000012; run "$HOMELESS"
# Runs of another repository, of no named one, and of one that is not there.
manifest "$DOCS/$VERB.plan.md" "$VERB" "$PAST" "$BADREPO"
manifest "$DOCS/$APPROVAL.plan.md" "$APPROVAL" "$PAST" -
manifest "$DOCS/$HOMELESS.plan.md" "$HOMELESS" "$PAST" "$TREE/moved-home"
STUB_GATE_FAILS=$GATEFAIL STUB_LN_LOSES=$LOSES

# A run directory that is gone; the ledger is what is left of it.
reclaimed() { run "$1"; rm -rf "$FX_RUN_DIR"; wt "$1" A; }
GONE=20200102-00000001;   reclaimed "$GONE"; WT_GONE=$WT
GONE_END=20200102-00000002; reclaimed "$GONE_END"; WT_GONE_END=$WT; fx_row '자율 승인' 결정=종료 '재킥 원인=해당없음'
GONE_ALL=20200102-00000003; wt "$GONE_ALL" A; WT_GONE_ALL=$WT

DONE=20200103-00000001; run "$DONE"; fx_done
wt "$DONE" clean;     WT_CLEAN=$WT
wt "$DONE" ignored;   WT_IGNORED=$WT; mkdir "$WT/ig"; printf 'x\n' > "$WT/ig/x"
wt "$DONE" modified;  WT_MODIFIED=$WT; printf 'b\n' >> "$WT/f"
wt "$DONE" untracked; WT_UNTRACKED=$WT; printf 'x\n' > "$WT/new"
wt "$DONE" pr;        WT_PR=$WT
wt "$DONE" prup;      WT_PRUP=$WT
( cd "$REPO" && git config "branch.seg/$DONE-prup.remote" origin \
  && git config "branch.seg/$DONE-prup.merge" refs/heads/renamed-upstream \
  && git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*' )
wt "$DONE" prhead;    WT_PRHEAD=$WT; ( cd "$WT" && git commit -q --allow-empty -m prhead )
wt "$DONE" locked;    WT_LOCKED=$WT; ( cd "$REPO" && git worktree lock "$WT_LOCKED" )
wt "$DONE" claimed;   WT_CLAIMED=$WT
wt_detached "$DONE" reached; WT_REACHED=$WT
wt_detached "$DONE" loose;   WT_LOOSE=$WT; ( cd "$WT" && git commit -q --allow-empty -m loose )
wt "$DONE" moved;     WT_MOVED=$WT
wt "$DONE" gone;      WT_FOLDER=$WT; rm -rf "$WT"
wt_detached "$DONE" "tab${TAB}x"
wt "$DONE" A "$BADREPO"; WT_UNKNOWN=$WT
wt_detached "${DONE}-run-$CLOSE" x; WT_TWO=$WT
# The claim is spelled through a link: the two spellings are one worktree.
/bin/ln -s "$TREE" "$WORK/link"
CLAIMER=20200101-00000011; run "$CLAIMER" "$FUTURE"
fx_row segment id=S2 상태=구현중 "워크트리=$WORK/link/${WT_CLAIMED##*/}"
printf '[{"headRefName":"seg/%s-pr","headRefOid":"%040d"},{"headRefName":"renamed-upstream","headRefOid":"%040d"},{"headRefName":"fork","headRefOid":"%s"}]\n' \
  "$DONE" 1 2 "$(cd "$WT_PRHEAD" && git rev-parse HEAD)" > "$WORK/prs.json"

# --- 목록 --------------------------------------------------------------------
OUT="$WORK/result"
before=$(tree_list)
tool list --out "$OUT"
check '목록: 종료 0' "$RC" 0
check '목록: 표준 오류가 비어 있음' "$(cat "$WORK/err")" ''
check '목록 전후로 런 root 와 레포의 목록과 내용이 같음' "$(tree_list)" "$before"
check '목록은 게이트를 부르지 않음' "$(cat "$WORK/gate.log")" ''
LIST=$(cat "$OUT/list.txt")

section_of() {
  # section_of <run id> — the verdict heading the run's line stands under.
  awk -v id="- $1 ·" '/^## / { h = $0 } h ~ /^## 판정 / && index($0, id) == 1 { split(h, a, " "); print a[3] }' "$OUT/list.txt"
}
for pair in "$CLOSE:닫음" "$NOVERB:닫음" "$VERB:닫음" "$APPROVAL:승인대기" "$HALT:정지기록대기" \
            "$UNREAD:판독불가" "$LOST:판독불가" "$NODL:판독불가" "$BEFORE:마감전" "$ALIVE:살아있음" "$TERM_RUN:종단"; do
  check "목록: ${pair%:*} 의 판정" "$(section_of "${pair%:*}")" "${pair##*:}"
done
check '목록: done 이 있는 런은 판정별 런에 없음' "$(section_of "$DONE")" ''
has '목록: 런 줄의 유휴와 마감' "$(grep "^- $CLOSE · 판정" "$OUT/list.txt")" ' · 마감 2020-01-01T00:00:00Z · 적용 파일에 있음'
has '목록: 원장도 매니페스트도 없는 런과 디렉터리' "$LIST" "- $LOST · 원장과 매니페스트 없음 · $ROOT/$LOST"
has '목록: 원장만 없는 런' "$LIST" "- $UNREAD · 원장 없음 · $ROOT/$UNREAD"
has '목록: 동사를 모르는 사본의 수' "$LIST" "## 고정 사본이 닫는 동사를 모르는 런 (1)
- $NOVERB · 판정 닫음"
has '목록: 매니페스트가 없어 닫지 않는 런' "$LIST" "- $LOST · 매니페스트를 찾지 못함"
has '목록: 마감이 없어 닫지 않는 런' "$LIST" "- $NODL · 벽시계 마감이 없음으로 정해진 런"
has '목록: 보존 회수 안내 1' "$LIST" '닫힌 런의 런 디렉터리는 기존 보존 회수가 마지막 게이트 진입 30일 뒤 지운다.'
has '목록: 보존 회수 안내 2' "$LIST" '런 범위 blocked 행이 풀리지 않은 채 닫힌 런은 정산 멈춤일 때만 회수된다.'
has '목록: 사라진 레포' "$LIST" "- $TREE/no-such-repo — 폴더가 없음"
has '목록: 찾지 못하는 범위' "$LIST" '모든 런 디렉터리가 이미 회수된 레포는 찾지 못한다.'
has '목록: 이름 형식이 다른 워크트리' "$(sed -n '/^## 이름에 런 id/,/^## 보존/p' "$OUT/list.txt")" "- $WT_TWO"
check '목록: PR 은 레포마다 한 번' "$(sort "$WORK/gh.log")" \
  "pr list -R o/bad --state open --limit 1000 --json headRefName,headRefOid
pr list -R o/good --state open --limit 1000 --json headRefName,headRefOid"
check '원격 URL 의 자격 증명이 어디에도 없음' "$(cat "$WORK/out" "$WORK/err" "$OUT"/* | grep -c SECRETTOKEN)" 0

why_of() { P="- $1 · " awk 'index($0, ENVIRON["P"]) == 1 { print; exit }' "$OUT/list.txt"; }
keeps() { has "목록: 남김 — $1" "$(why_of "$2")" " · $3"; }
keeps '런이 종단이 아니면 변경이 있어도 그 이유' "$WT_BEFORE" '런이 종단이 아님(마감전)'
keeps '원장도 없는 회수' "$WT_GONE_ALL" '런 디렉터리가 없고 run 행이 있는 원장도 찾지 못함'
keeps '추적 변경' "$WT_MODIFIED" '커밋되지 않은 변경 1건(f)'
keeps '추적되지 않은 파일' "$WT_UNTRACKED" '커밋되지 않은 변경 1건(new)'
keeps '열린 PR 의 브랜치' "$WT_PR" '열린 PR 있음'
keeps '열린 PR 의 상류 브랜치' "$WT_PRUP" '열린 PR 있음'
keeps '열린 PR 의 커밋' "$WT_PRHEAD" '열린 PR 있음'
keeps 'PR 확인 불가' "$WT_UNKNOWN" 'PR 확인 불가(gh 종료 4)'
keeps '잠김' "$WT_LOCKED" '잠김'
keeps '다른 열린 런의 지목' "$WT_CLAIMED" "다른 열린 런 $CLAIMER 의 원장이 이 경로를 씀"
keeps '어느 ref 에도 없는 분리 HEAD' "$WT_LOOSE" '분리된 HEAD 의 커밋이 어느 ref 에도 없음'
keeps '폴더 없음' "$WT_FOLDER" '폴더 없음'
has '목록: 탭이 든 경로는 이유와 함께 남김' "$LIST" '경로에 탭이나 줄바꿈이 있어'
has '목록: 무시된 항목의 수와 이름' "$(why_of "$WT_IGNORED")" '무시된 항목 1개(ig/)'
has '목록: 회수됨, 종료 행 없음' "$(why_of "$WT_GONE")" '회수됨, 종료 행 없음'
has '목록: 회수됨, 종료 행 있음' "$(why_of "$WT_GONE_END")" '회수됨, 종료 행 있음'

# --- 두 파일의 나뉨 ------------------------------------------------------------
lines_of() { awk -F'\t' -v k="$2" '$1 == k { print (k == "런") ? $2 ":" $3 : $3 ":" $4 }' "$1" | LC_ALL=C sort; }
sorted() { printf '%s\n' "$@" | LC_ALL=C sort; }
check '적용 파일의 런은 동사로 닫을 수 있는 닫음뿐' "$(lines_of "$OUT/apply.tsv" 런)" \
  "$(sorted "$CLOSE:닫음" "$VERB:닫음" "$GATEFAIL:닫음" "$CHANGED:닫음" "$DROPPED:닫음" "$LATER:닫음" \
     "$HOMELESS:닫음")"
check '적용 파일의 워크트리' "$(lines_of "$OUT/apply.tsv" 워크트리)" \
  "$(sorted "done:$WT_CLEAN" "done:$WT_IGNORED" "done:$WT_REACHED" "done:$WT_MOVED" "종단판정:$WT_TERM" \
     "회수:$WT_GONE" "회수:$WT_GONE_END" "닫은뒤:$WT_CLOSE" "닫은뒤:$WT_GATEFAIL" "닫은뒤:$WT_DROPPED")"
check '후보 파일의 런' "$(lines_of "$OUT/candidates.tsv" 런)" \
  "$(sorted "$NOVERB:닫음" "$APPROVAL:승인대기" "$HALT:정지기록대기" "$UNREAD:판독불가" "$LOSES:판독불가")"
check '후보 파일의 워크트리' "$(lines_of "$OUT/candidates.tsv" 워크트리)" \
  "$(sorted "닫은뒤:$WT_NOVERB" "닫은뒤:$WT_APPROVAL")"
check '두 파일의 머리줄' "$(head -1 "$OUT/apply.tsv" | cut -f1,3)$(head -1 "$OUT/candidates.tsv" | cut -f1,3)" \
  "cc-stale-run-cleanup-apply v1$TAB${ROOT}cc-stale-run-cleanup-apply v1$TAB$ROOT"
has '표준 출력의 요약' "$(cat "$WORK/out")" '워크트리: 지울 수 있음 7 · 닫힌 뒤 지울 수 있음 5 · 남김 '
has '표준 출력의 적용 파일 경로' "$(cat "$WORK/out")" "적용 파일: $OUT/apply.tsv"

# --- 거절: 아무것도 바꾸지 않음 --------------------------------------------------
before=$(tree_list)
head -1 "$OUT/apply.tsv" > "$WORK/head"
run_line=$(awk -F'\t' '$1 == "런" { print; exit }' "$OUT/apply.tsv")
wt_line=$(awk -F'\t' '$1 == "워크트리" { print; exit }' "$OUT/apply.tsv")
refuses() {
  # refuses <name> <line>... — an apply file of the header and those lines.
  local name="$1"; shift
  { cat "$WORK/head"; printf '%s\n' "$@"; } > "$WORK/bad.tsv"
  tool apply "$WORK/bad.tsv"
  check "형식 오류는 종료 2 — $name" "$RC:$(cat "$WORK/out")" 2:
}
swap() { printf '%s\n' "$1" | N="$2" V="$3" awk -F'\t' 'BEGIN { OFS = "\t" } { $(ENVIRON["N"] + 0) = ENVIRON["V"]; print }'; }
refuses '모르는 줄' "x${TAB}y"
refuses '런 줄의 필드 수' "$run_line${TAB}x"
refuses '워크트리 줄의 필드 수' "${wt_line%"$TAB"*}"
refuses '런 id' "$(swap "$run_line" 2 ../x)"
refuses '모르는 판정' "$(swap "$run_line" 3 아무거나)"
refuses '마감' "$(swap "$run_line" 4 soon)"
refuses '런 디렉터리' "$(swap "$run_line" 5 "$TREE")"
refuses '상대 경로 원장' "$(swap "$run_line" 6 a.md)"
refuses '같은 런이 두 번' "$run_line" "$run_line"
refuses '모르는 근거' "$(swap "$wt_line" 3 그냥)"
refuses '상대 경로 워크트리' "$(swap "$wt_line" 4 x)"
refuses 'HEAD' "$(swap "$wt_line" 6 HEAD)"
refuses '브랜치 ref' "$(swap "$wt_line" 7 master)"
refuses '같은 워크트리가 두 번' "$wt_line" "$wt_line"
printf '%s\n' "$run_line" > "$WORK/head.bad"; tool apply "$WORK/head.bad"; check '머리줄이 없으면 종료 2' "$RC" 2
swap "$(cat "$WORK/head")" 1 'cc-stale-run-cleanup-apply v2' > "$WORK/head.bad"
tool apply "$WORK/head.bad"; check '다른 버전이면 종료 2' "$RC" 2
swap "$(cat "$WORK/head")" 3 /elsewhere > "$WORK/head.bad"
tool apply "$WORK/head.bad"; check '다른 run root 면 종료 2' "$RC" 2
: > "$WORK/head.bad"; tool apply "$WORK/head.bad"; check '빈 파일이면 종료 2' "$RC" 2
tool apply "$WORK/none.tsv"; check '없는 파일이면 종료 2' "$RC" 2
tool apply; check '파일을 주지 않으면 종료 2' "$RC" 2
tool; check '명령이 없으면 종료 2' "$RC" 2
tool list --now 1x; check '정수가 아닌 --now 는 종료 2' "$RC" 2
tool list --all; check '모르는 인자는 종료 2' "$RC" 2
for v in CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID; do
  export "$v=x"
  tool apply "$OUT/apply.tsv"
  check "파이프라인 환경의 apply 는 종료 3 — $v" "$RC:$(cat "$WORK/out")" 3:
  unset "$v"
done
check '거절된 apply 는 아무것도 바꾸지 않음' "$(tree_list)" "$before"
check '거절된 apply 는 게이트를 부르지 않음' "$(cat "$WORK/gate.log")" ''
CC_PIPELINE_RUN_ID=x tool list --out "$WORK/inside"
check '파이프라인 환경에서도 list 는 돎' "$RC" 0

# --- 적용 --------------------------------------------------------------------
# What a person does: one run line dropped, the candidates moved in, and lines
# written by hand for runs and worktrees that must not be touched.
from_census() {
  # from_census <run id> <verdict to claim> — a run line for a run of the census.
  "$BASH" "$ORCH/fleet-census.sh" | awk -F'\t' -v id="$1" -v v="$2" \
    'BEGIN { OFS = "\t" } $1 == id { print "런", $1, v, $5, $9, $7, $8 }'
}
wt_by_hand() {
  # wt_by_hand <run id> <path> <main>
  printf '워크트리\t%s\tdone\t%s\t%s\t%s\t%s\t-\t-\n' "$1" "$2" "$3" \
    "$(cd "$2" && git rev-parse HEAD)" "$(cd "$2" && git symbolic-ref -q HEAD || printf -- -)"
}
APPLY="$OUT/apply.tsv"
{ awk -F'\t' -v d="$DROPPED" '!($1 == "런" && $2 == d)' "$APPLY"
  printf '\n# 사람이 옮긴 줄\n'
  tail -n +2 "$OUT/candidates.tsv"
  from_census "$NODL" 판독불가
  from_census "$BEFORE" 마감전
  from_census "$ALIVE" 닫음
  from_census "$TERM_RUN" 종단
  wt_by_hand "$DONE" "$WT_UNKNOWN" "$BADREPO"
  wt_by_hand "$DONE" "$WT_MODIFIED" "$REPO"
  wt_by_hand "$DONE" "$WT_UNTRACKED" "$REPO"
  wt_by_hand "$DONE" "$WT_PR" "$REPO"
  wt_by_hand "$DONE" "$WT_LOCKED" "$REPO"
  wt_by_hand "$DONE" "$WT_CLAIMED" "$REPO"
  wt_by_hand "$DONE" "$WT_LOOSE" "$REPO"
  # An open run's worktree under the id of a finished one.
  wt_by_hand "$DONE" "$WT_BEFORE" "$REPO"
} > "$WORK/apply.new"
mv "$WORK/apply.new" "$APPLY"
# What happens between the list and the apply.
FX_LEDGER="$DOCS/$CHANGED.md"; fx_approval late 대기
printf 'earlier end\n' > "$ROOT/$LATER/done"
( cd "$WT_MOVED" && git commit -q --allow-empty -m moved )

ledgers() { cksum "$DOCS"/*.md; }
ledgers_before=$(ledgers)
branches() { ( cd "$1" && git for-each-ref '--format=%(refname)' refs/heads ); }
branches_before=$(branches "$REPO"; branches "$BADREPO")
umask_before=$(umask)
umask 027
PATH="$WORK/bin:$PATH" tool apply "$APPLY"
umask "$umask_before"
cp "$WORK/out" "$WORK/applied"
check '적용: 게이트가 실패한 런이 있으면 종료 1' "$RC" 1
result() { P="$2" K="$1" awk -F'\t' '$1 == ENVIRON["K"] && ($2 == ENVIRON["P"] || $3 == ENVIRON["P"]) { print $4 ":" $5 }' "$WORK/applied"; }

check '게이트를 부른 인자' "$(LC_ALL=C sort "$WORK/gate.log")" \
  "$(for v in "$CLOSE" "$VERB" "$APPROVAL" "$HALT" "$GATEFAIL"; do
       printf 'end-abandoned --manifest %s --cause 포기\n' "$DOCS/$v.plan.md"; done | LC_ALL=C sort)"
check '게이트는 런의 레포에서, 부른 셸의 umask 로 돎' "$(LC_ALL=C sort "$WORK/gate.env")" \
  "$(sorted "$CLOSE$TAB$REPO${TAB}0027" "$VERB$TAB$BADREPO${TAB}0027" "$APPROVAL$TAB$WORK${TAB}0027" \
     "$HALT$TAB$REPO${TAB}0027" "$GATEFAIL$TAB$REPO${TAB}0027")"
check '런의 레포로 옮길 수 없으면 게이트를 부르지 않고 실패' "$(result 런 "$HOMELESS")" \
  '실패:매니페스트의 origin-worktree 로 옮기지 못함'
for v in "$CLOSE" "$VERB" "$APPROVAL" "$HALT"; do
  check "게이트로 닫힘 — $v" "$(result 런 "$v")" '닫힘:게이트 동사'
done
for v in "$UNREAD" "$NOVERB"; do
  check "done 한 줄로 닫힘 — $v" "$(result 런 "$v")" '닫힘:done 한 줄'
  if [ "$(grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z 종단 — 경계 포기 · 근거 사람이 정리 목록에서 이 런을 포기했다$' "$ROOT/$v/done")" = 1 ] \
     && [ "$(grep -c '' "$ROOT/$v/done")" = 1 ]; then ok "done 의 문구 — $v"
  else bad "done 의 문구 — $v" "$(cat "$ROOT/$v/done" 2>/dev/null)"; fi
done
check '도구는 원장에 쓰지 않음' "$(ledgers)" "$ledgers_before"
check '런 디렉터리에 임시 파일이 남지 않음' "$(find "$ROOT" -name 'done.*')" ''
has '판정이 바뀐 런은 닫지 않음' "$(result 런 "$CHANGED")" '건너뜀:판정이 바뀜(목록 닫음, 지금 승인대기)'
check '유효 마감을 읽을 수 없는 런은 닫지 않음' "$(result 런 "$NODL")" '건너뜀:유효 마감을 읽을 수 없음'
check '마감전 런은 닫지 않음' "$(result 런 "$BEFORE")" '건너뜀:닫지 않는 판정(마감전)'
check '살아 있는 런은 판정을 고쳐 적어도 닫지 않음' "$(result 런 "$ALIVE")" '건너뜀:닫지 않는 판정(살아있음)'
check '종단 런은 닫지 않음' "$(result 런 "$TERM_RUN")" '건너뜀:닫지 않는 판정(종단)'
check '게이트가 실패한 런' "$(result 런 "$GATEFAIL")" '실패:게이트 종료 5'
for v in "$CHANGED" "$NODL" "$BEFORE" "$ALIVE" "$TERM_RUN" "$GATEFAIL" "$DROPPED" "$LOST" "$HOMELESS"; do
  if [ -e "$ROOT/$v/done" ]; then bad "done 이 생기지 않음 — $v"; else ok "done 이 생기지 않음 — $v"; fi
done
check '목록 뒤 끝난 런' "$(result 런 "$LATER"):$(cat "$ROOT/$LATER/done")" '건너뜀:이미 닫힘:earlier end'
check '먼저 쓴 done 이 이김' "$(result 런 "$LOSES"):$(cat "$ROOT/$LOSES/done")" '건너뜀:먼저 닫힘:first writer'

for v in "$WT_CLEAN" "$WT_IGNORED" "$WT_REACHED" "$WT_TERM" "$WT_GONE" "$WT_GONE_END" "$WT_CLOSE" "$WT_NOVERB" "$WT_APPROVAL"; do
  case "$(result 워크트리 "$v")" in
    지움:*) if [ -e "$v" ]; then bad "지워짐 — ${v##*/}" '폴더가 남음'; else ok "지워짐 — ${v##*/}"; fi ;;
    *) bad "지워짐 — ${v##*/}" "관측 '$(result 워크트리 "$v")'" ;;
  esac
done
check '브랜치는 모두 남음' "$(branches "$REPO"; branches "$BADREPO")" "$branches_before"
stays() {
  # stays <name> <path> <why>
  if [ -d "$2" ]; then has "남음 — $1" "$(result 워크트리 "$2")" "건너뜀:$3"; else bad "남음 — $1" '폴더가 지워짐'; fi
}
stays '런 줄을 뺀 닫은뒤 워크트리' "$WT_DROPPED" '런이 종단이 아님(닫음)'
stays '게이트가 실패한 런의 워크트리' "$WT_GATEFAIL" '런이 종단이 아님(닫음)'
stays '목록 뒤 옮겨진 HEAD' "$WT_MOVED" 'HEAD 나 브랜치가 목록과 다름'
stays 'PR 확인 불가' "$WT_UNKNOWN" 'PR 확인 불가'
stays '추적 변경' "$WT_MODIFIED" '커밋되지 않은 변경'
stays '추적되지 않은 파일' "$WT_UNTRACKED" '커밋되지 않은 변경'
stays '열린 PR' "$WT_PR" '열린 PR 있음'
stays '잠김' "$WT_LOCKED" '잠김'
stays '다른 열린 런의 지목' "$WT_CLAIMED" "다른 열린 런 $CLAIMER"
stays '어느 ref 에도 없는 분리 HEAD' "$WT_LOOSE" '분리된 HEAD'
stays '다른 런의 id 를 적은 줄' "$WT_BEFORE" '폴더 이름의 런 id 가 줄과 다름'
result_file=$(find "$OUT" -name 'result-*.tsv')
check '결과 파일은 표준 출력의 줄과 같음' "$(cat "$result_file")" "$(grep -v '^결과: ' "$WORK/applied")"
check '적용의 출력에 자격 증명이 없음' "$(cat "$WORK/out" "$WORK/err" "$result_file" | grep -c SECRETTOKEN)" 0

# --- 다시 적용 ----------------------------------------------------------------
STUB_GATE_FAILS=none
git init -q "$TREE/moved-home"
: > "$WORK/gate.log"
# The state home is relative to the directory `tool` runs in.
XDG_STATE_HOME=tree/state PATH="$WORK/bin:$PATH" tool apply "$APPLY"
cp "$WORK/out" "$WORK/applied"
check '다시 적용하면 남은 런만 닫고 종료 0' "$RC:$(cat "$WORK/gate.log")" \
  "0:end-abandoned --manifest $DOCS/$GATEFAIL.plan.md --cause 포기
end-abandoned --manifest $DOCS/$HOMELESS.plan.md --cause 포기"
check '닫힌 런은 건너뜀' "$(result 런 "$CLOSE")" '건너뜀:이미 닫힘'
check '지운 워크트리는 건너뜀' "$(result 워크트리 "$WT_CLEAN")" '건너뜀:폴더 없음'
has '이번에 닫은 런의 워크트리는 지움' "$(result 워크트리 "$WT_GATEFAIL")" '지움:'

# --- 현재 디렉터리, 기본 위치, 실패 ----------------------------------------------
( cd "$WT_MOVED" && "$BASH" "$ORCH/stale-run-cleanup.sh" list ) > "$WORK/out" 2>/dev/null
RC=$?
OUT=$(sed -n 's/^목록: \(.*\)\/list\.txt$/\1/p' "$WORK/out")
case "$RC:$OUT" in
  "0:$XDG_STATE_HOME/cc-cmds/stale-run-cleanup/"[0-9]*Z) ok '기본 결과 디렉터리' ;;
  *) bad '기본 결과 디렉터리' "관측 '$RC:$OUT'" ;;
esac
keeps '현재 디렉터리를 담은 워크트리' "$WT_MOVED" '현재 디렉터리가 이 안에 있음'
tool list --run-root "$WORK/none" --out "$WORK/never"
check '인구 조사를 할 수 없으면 종료 1 이고 결과가 없음' "$RC:$(ls "$WORK/never" 2>/dev/null)" 1:
printf 'x\n' > "$WORK/plain"
tool list --out "$WORK/plain/sub"
check '결과 디렉터리를 만들 수 없으면 종료 1' "$RC" 1

# --- 스텁이 대신한 실제 게이트 ---------------------------------------------------
check '옆의 게이트에 포기 종료 동사가 있음' "$(grep -c '^gate_verb_end_abandoned()' "$ORCH/gate.sh")" 1
if grep -qE '^[[:space:]]*end-abandoned\)' "$ORCH/gate.sh"; then ok '옆의 게이트가 end-abandoned 를 받음'
else bad '옆의 게이트가 end-abandoned 를 받음'; fi

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
