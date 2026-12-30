#!/usr/bin/env bash
# Executable specification of plugins/cc-cmds/orchestrator/visual-config.sh.
#
# Every case runs with XDG_CONFIG_HOME and XDG_STATE_HOME pointed into a
# scratch directory and a fake `claude` first on PATH, so no host file is read
# or written.
#
# Cases:
#   account    the verdicts of a new document against the allow list (same
#              address, another address, no claude-design, the fake claude
#              exiting 1 or printing broken JSON); the log line carries no
#              domain; a missing document argument or one that does not resolve
#              is a usage error
#   run guard  account, record, seed, assign and append refuse while
#              CC_PIPELINE_RUN_ID is set; the publish stage's marker
#              CC_PIPELINE_VISUAL_PUBLISH=1 lifts it for account, record and
#              append, never for seed or assign, and only for the copy beside
#              CC_PIPELINE_GATE
#   rule       the five rows of the expected-account rule in order: the
#              run-local record first, the account record (and its three broken
#              forms, and a disagreement with the migration record), the
#              document-level migration record, a published sidecar with no
#              record (미지정), a new document (허용 / 미설정); `expect` prints
#              each kind
#   allowed    the union of `allow` lines and the last `account`, case-folded
#              duplicates and bad values dropped, an empty list exits 1
#   record     each branch, the link race lost to an equal or a different
#              record
#   assign     outside the allow list, an equal record writes nothing, a
#              different record needs --replace, a migration record's account
#              cannot be replaced
#   move       refused inside a run; refused for a document not published, with
#              no account record (미지정, or an account from the
#              document-level migration record, which names the assign to run
#              first), a broken record, an address outside the allow list or
#              equal to the expected account; with an inventory, no lane logged
#              in as the address writes nothing, and an unreadable inventory is
#              refused; with no inventory the account record is written with
#              no lane pin and a rerun writes nothing; a record that changes between the first read and
#              the write is refused; the three account record lines, the
#              document-level record re-pinned to the address's lane, a rerun
#              that only writes the pin, a second move keeping `이전`, --login
#   moved      refused inside a run; the move line removed with `출처: 이동`,
#              the progress file removed, a marker per `못 읽음` and per
#              `보낸 것 없음` screen and none for `코멘트 없음`, the comment
#              copies kept; nothing to close exits 0; a changed record
#              is refused
#   account    the `이동 대기` line before the basis line on 일치 too, and the
#              `이동 가능` line on 불일치 with each of its five conditions;
#              `expect --move` and a broken move line read as 손상; assign
#              points at move; lane `-` exits 1 without the host `lane`
#   lane      the pinned lane from claude-design, read inside a run too; no
#              key or no file is an empty output and exit 1
#   run record the run-local migration record `${CC_PIPELINE_RUN_DIR}/visual-lane`
#              replaces the host `lane` and the allow list (an inheriting
#              `**승계**` record included); a broken record is 판독실패 for
#              account and exit 1 for lane, never the host file
#   expect     the expected account by the rule `account` uses: the allow
#              list, a record's `**계정**`, `손상` for a broken record, `미설정`
#              with no value; allowed inside a run with no marker
#   share      not a subcommand: a usage error (exit 2) even with a `share =`
#              line in claude-design
#   canvas     the account canvas lines of system.md: the first canvas, an
#              unpublished file, another account's line naming the artifact
#              URL, 일치 and 뒤처짐 (tokens.css changed or gone); --pin adds a
#              line in place, updates the sha256 of the same URL, refuses
#              another URL (캔버스 이미 있음) and another account's URL;
#              addresses compare case-insensitively; two lines for one account
#              or one URL, a line outside the form, an unreadable login, a
#              foreign owner-repo and a missing system.md exit 1; no output
#              carries `@`; inside a run the read form runs with no marker and
#              --pin only with the marker and the copy beside the gate
#   models     defaults, overrides, an out-of-vocabulary value and an unknown
#              key reported
#   seed       copies only when the host file is absent; writes nothing when
#              it exists
#   bans       without a host file prints the seed verbatim under
#              `# 호스트 파일 없음 — 씨앗 사용` and creates no file
#   append     a ban line and a sidecar candidate line are accepted; a
#              duplicate id, a bad kind and a missing host file are refused; a
#              candidate line whole, without its `- ` and without its backticks
#              gives the same ban line; --from also removes the candidate from
#              the document's sidecar (the heading with the last one, no other
#              byte), only that when the same line is already listed, and exits
#              3 when the sidecar is another document's
#   snapshot   hash match, hash mismatch, no row, no section, and a row whose
#              `인터뷰 기록=` names another file (whose hash does match)
#   references  `snapshot --part refs` prints every state and exits 0 on a
#              missing or changed file, prints `없음` without the block, and
#              leaves the form with no part unchanged; `refs-check` passes a
#              right block and a `없음` value and names the item of a missing or
#              changed file; each way a block can be outside its form is a
#              mismatch for the one and a violation for the other
#
# Usage:
#   bash scripts/test-visual-config.sh
#
# Exit codes:
#   0 — every case passed
#   1 — at least one case failed
#   2 — the suite could not run (missing helper or seed)
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
CONFIG="$repo_root/plugins/cc-cmds/orchestrator/visual-config.sh"
SEED="$repo_root/plugins/cc-cmds/orchestrator/visual-bans.seed"

for need in "$CONFIG" "$SEED"; do
  if [[ ! -f "$need" ]]; then
    echo "test-visual-config: missing $need" >&2
    exit 2
  fi
done

passed=0
failures=0
pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/test-visual-config.XXXXXX")
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/bin"
cat > "$T/bin/claude" <<'STUB'
#!/usr/bin/env bash
# A config directory holding `fake-email` is logged in as that address (the
# lanes of a cc-lane inventory); otherwise FAKE_CLAUDE_EMAIL answers.
if [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ -f "$CLAUDE_CONFIG_DIR/fake-email" ]; then
  FAKE_CLAUDE_EMAIL=$(cat "$CLAUDE_CONFIG_DIR/fake-email")
fi
case "${FAKE_CLAUDE_MODE:-ok}" in
  ok) printf '{\n  "loggedIn": true,\n  "email": "%s",\n  "subscriptionType": "max"\n}\n' "${FAKE_CLAUDE_EMAIL:-}" ;;
  fail) echo "not logged in" >&2; exit 1 ;;
  broken) printf '{ "email": "%s", \n' "${FAKE_CLAUDE_EMAIL:-}" ;;
esac
STUB
chmod +x "$T/bin/claude"

# vc <home> [VAR=value...] -- <args...> — run the helper under a scratch home;
# stdout and stderr land in $T/out and $T/err, the exit status in $RC.
RC=0
vc() {
  local home=$1
  shift
  local -a envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  RC=0
  env -u CC_PIPELINE_RUN_ID -u CC_PIPELINE_MANIFEST -u CC_PIPELINE_GATE -u CC_PIPELINE_VISUAL_PUBLISH \
    -u CC_PIPELINE_RUN_DIR \
    PATH="$T/bin:$PATH" \
    XDG_CONFIG_HOME="$home/config" XDG_STATE_HOME="$home/state" ${envs[@]+"${envs[@]}"} \
    bash "${VC_HELPER:-$CONFIG}" "$@" > "$T/out" 2> "$T/err" || RC=$?
}

# A design document in a scratch repository: the account record, the
# document-level migration record and the sidecar sit under its base.
DR="$T/drepo"
mkdir -p "$DR/docs"
(cd "$DR" && git init -q)
DOC="$DR/docs/feature.md"
printf '%s\n' '# 기능 설계' > "$DOC"
DRP=$(cd "$DR" && pwd -P)
ACCT="$DRP/docs/visual-account/docs-feature.md"
DLANE="$DRP/docs/visual-lane/docs-feature.md"
SIDE="$DRP/docs/visual/docs-feature.md"
acct_head() { # <owner-doc>
  printf '<!-- cc-visual-account v1; writer=visual-config.sh|gate; reader=visual-config.sh,gate.sh,visual,visual-publish-unattended; owner-doc=%s -->\n' "$1"
}
write_acct() { # <address> [owner-doc]
  mkdir -p "$(dirname "$ACCT")"
  { acct_head "${2:-docs/feature.md}"; printf '**계정**: %s\n' "$1"; printf '**출처**: 지정 · 2026-11-17T00:00:00Z\n'; } > "$ACCT"
}
write_dlane() { # <address>
  mkdir -p "$(dirname "$DLANE")"
  printf '%s\n' '<!-- cc-visual-lane-doc v1; writer=gate; reader=run.sh,visual-config.sh -->' \
    '**레인**: u3' "**계정**: $1" '**출처**: 20261101-00000000 · 이관 1 · 2026-11-07T00:00:00Z' > "$DLANE"
}
write_side() { # <artifact value> [owner-doc]
  mkdir -p "$(dirname "$SIDE")"
  printf '%s\n' '# 시각 사이드카' "<!-- cc-visual v1; writer=visual; owner-doc=${2:-docs/feature.md}; reader=implement -->" \
    '**상태**: 발행됨' '' '### 화면 home' "**아티팩트**: $1" > "$SIDE"
}
clear_doc_state() { rm -rf "$DRP/docs/visual-account" "$DRP/docs/visual-lane" "$DRP/docs/visual"; }

# --- account ------------------------------------------------------------------
H="$T/h-account"
mkdir -p "$H/config/cc-cmds"
printf '%s\n' '# 고정 좌석' 'account = Design.Owner@example.com' > "$H/config/cc-cmds/claude-design"
LOG="$H/state/cc-cmds/claude-design-account.log"

vc "$H" FAKE_CLAUDE_EMAIL=design.owner@example.com -- account
[ "$RC" = 2 ] && [ ! -e "$LOG" ] && pass "account: 문서 인자가 없으면 사용법 오류 (종료 2)" || fail "account 인자 없음 = ${RC}"
vc "$H" FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$T/no-such.md"
[ "$RC" = 2 ] && [ ! -e "$LOG" ] && pass "account: 없는 문서는 사용법 오류 (종료 2)" || fail "account 없는 문서 = ${RC}"
printf '%s\n' '# 밖' > "$T/outside.md"
vc "$H" FAKE_CLAUDE_EMAIL=design.owner@example.com -- expect "$T/outside.md"
[ "$RC" = 2 ] && [ ! -s "$T/out" ] && pass "expect: git 밖 문서는 사용법 오류 (종료 2)" || fail "expect git 밖 = ${RC} $(cat "$T/out")"
vc "$H" FAKE_CLAUDE_EMAIL=design.owner@EXAMPLE.com -- account "$DOC"
[ "$RC" = 0 ] && grep -q '계정 판정: 일치 (판독 design.owner, 기대 허용 목록)' "$T/out" && grep -qxF "기준: 허용 목록 $H/config/cc-cmds/claude-design" "$T/out" \
  && pass "account: 새 문서는 허용 목록 판정, 같은 주소(대소문자 무시)는 일치, 종료 0" || fail "account 일치 = ${RC} $(cat "$T/out")"
vc "$H" FAKE_CLAUDE_EMAIL=someone.else@example.com -- account "$DOC"
[ "$RC" = 1 ] && grep -q '계정 판정: 불일치' "$T/out" && grep -q '로그인 계정이 허용 목록에 없다' "$T/out" \
  && pass "account: 목록 밖 주소는 불일치, 종료 1" || fail "account 불일치 = ${RC} $(cat "$T/out")"
grep -q '고칠 길' "$T/out" && grep -qF "$LOG" "$T/out" && pass "account: 멈춤 문면에 로그 경로와 고칠 길이 있다" || fail "account 멈춤 문면에 로그 경로·고칠 길이 없다"
vc "$H" FAKE_CLAUDE_MODE=fail FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$DOC"
[ "$RC" = 1 ] && grep -q '계정 판정: 판독실패' "$T/out" && pass "account: 가짜 claude 종료 1 은 판독실패" || fail "account 종료 1 = ${RC} $(cat "$T/out")"
vc "$H" FAKE_CLAUDE_MODE=broken FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$DOC"
[ "$RC" = 1 ] && grep -q '계정 판정: 판독실패' "$T/out" && pass "account: 깨진 JSON 은 판독실패" || fail "account 깨진 JSON = ${RC} $(cat "$T/out")"
H2="$T/h-unset"
mkdir -p "$H2/config"
vc "$H2" FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$DOC"
[ "$RC" = 1 ] && grep -q '계정 판정: 미설정' "$T/out" && grep -q "'allow = <주소>'" "$T/out" \
  && pass "account: claude-design 없음은 미설정이고 allow 줄을 말한다" || fail "account 미설정 = ${RC} $(cat "$T/out")"
if [ -f "$LOG" ] && [ "$(grep -c . "$LOG")" = 4 ]; then
  pass "account: 판독마다 로그 한 줄"
else
  fail "account 로그 줄 수가 4 가 아니다"
fi
if grep -q '@' "$LOG" || grep -qi 'example\.com' "$LOG" || grep -q '@' "$T/out"; then
  fail "account 로그나 출력에 도메인이 남았다"
else
  pass "account: 로그와 출력에 @ 뒤 도메인이 없다"
fi
grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z 불일치 판독=someone\.else 기대=허용목록$' "$LOG" \
  && pass "account: 로그 줄은 시각·판정·로컬 부분" || fail "account 로그 줄 꼴이 틀렸다: $(sed -n 2p "$LOG")"

# --- run guard ----------------------------------------------------------------
for sub in "account $DOC" "record $DOC" seed "assign $DOC design.owner@example.com" "append x"; do
  # shellcheck disable=SC2086
  vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef -- $sub
  [ "$RC" = 2 ] && grep -q '런 안에서는 거절한다' "$T/err" && pass "런 안에서 ${sub%% *} 는 거절 (종료 2)" || fail "런 안 ${sub%% *} = ${RC}"
done
[ ! -e "$ACCT" ] && pass "런 안에서 거절된 record·assign 은 계정 기록을 만들지 않는다" || fail "런 안 거절이 계정 기록을 만들었다"
# The publish stage's marker lifts the guard for account, record and append
# only, and only for the copy beside the gate the stage was launched with.
GATE_BESIDE="$(dirname "$CONFIG")/gate.sh"
vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$DOC"
[ "$RC" = 0 ] && grep -q '계정 판정: 일치' "$T/out" && pass "발행 표지가 있으면 런 안에서도 account 를 판독한다" || fail "발행 표지 account = ${RC} $(cat "$T/err")"
vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" -- append x
[ "$RC" != 2 ] && ! grep -q '런 안에서는 거절한다' "$T/err" && pass "발행 표지가 있으면 런 안에서도 append 가 줄 검사까지 간다" || fail "발행 표지 append = ${RC} $(cat "$T/err")"
vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" -- assign "$DOC" design.owner@example.com
[ "$RC" = 2 ] && grep -q '런 안에서는 거절한다' "$T/err" && [ ! -e "$ACCT" ] \
  && pass "발행 표지가 있어도 assign 은 런 안에서 거절 (종료 2)" || fail "발행 표지 assign = ${RC}"
vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" FAKE_CLAUDE_EMAIL=design.owner@example.com -- record "$DOC"
[ "$RC" = 0 ] && [ -f "$ACCT" ] && grep -qxF '**계정**: design.owner@example.com' "$ACCT" \
  && pass "발행 표지가 있으면 런 안에서도 record 가 로그인 계정을 쓴다" || fail "발행 표지 record = ${RC} $(cat "$T/err")"
clear_doc_state
# A copy of the helper that is not beside the stage's gate stays refused under
# the marker: the run's source checkout or a worktree copy, and a marker with no
# gate at all.
mkdir -p "$T/other-copy"
cp "$CONFIG" "$SEED" "$T/other-copy/"
for sub in "account $DOC" "record $DOC" "append x"; do
  # shellcheck disable=SC2086
  VC_HELPER="$T/other-copy/visual-config.sh" vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" FAKE_CLAUDE_EMAIL=design.owner@example.com -- $sub
  [ "$RC" = 2 ] && grep -q '런 안에서는 거절한다' "$T/err" && pass "게이트 옆이 아닌 사본은 발행 표지가 있어도 ${sub%% *} 를 거절 (종료 2)" || fail "다른 사본 ${sub%% *} = ${RC}"
  # shellcheck disable=SC2086
  vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 FAKE_CLAUDE_EMAIL=design.owner@example.com -- $sub
  [ "$RC" = 2 ] && grep -q '런 안에서는 거절한다' "$T/err" && pass "스테이지 게이트 경로 없이 발행 표지만 있으면 ${sub%% *} 를 거절 (종료 2)" || fail "게이트 경로 없는 표지 ${sub%% *} = ${RC}"
done
vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" -- seed
[ "$RC" = 2 ] && grep -q '런 안에서는 거절한다' "$T/err" && pass "발행 표지가 있어도 seed 는 런 안에서 거절 (종료 2)" || fail "발행 표지 seed = ${RC}"
vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=0 -- account "$DOC"
[ "$RC" = 2 ] && pass "표지 값이 1 이 아니면 account 는 그대로 거절" || fail "표지 0 account = ${RC}"
[ ! -e "$ACCT" ] && pass "다른 사본·표지 없는 record 는 계정 기록을 만들지 않는다" || fail "거절된 record 가 계정 기록을 만들었다"

# --- the expected-account rule ------------------------------------------------
# Rows in order: run-local record, account record, document-level migration
# record, a published sidecar (미지정), a new document (허용 / 미설정).
HD="$T/h-rule"
mkdir -p "$HD/config/cc-cmds" "$HD/run"
printf '%s\n' 'allow = first@example.com' 'account = second@example.com' > "$HD/config/cc-cmds/claude-design"
clear_doc_state
vc "$HD" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = '허용 first@example.com second@example.com' ] \
  && pass "rule 5: 새 문서는 허용 목록 (expect: 허용 …)" || fail "rule 5 허용 = ${RC} $(cat "$T/out")"
vc "$T/h-unset" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = '미설정' ] && pass "rule 5: 목록이 비면 미설정" || fail "rule 5 미설정 = ${RC} $(cat "$T/out")"
write_side '(미발행)'
vc "$HD" -- expect "$DOC"
[ "$(cat "$T/out")" = '허용 first@example.com second@example.com' ] && pass "rule 4: 아티팩트가 (미발행) 뿐이면 새 문서" || fail "rule 4 미발행 = $(cat "$T/out")"
write_side 'https://claude.ai/design/p/0000-home' 'docs/other.md'
vc "$HD" -- expect "$DOC"
[ "$(cat "$T/out")" = '허용 first@example.com second@example.com' ] && pass "rule 4: 다른 문서의 사이드카는 이 문서의 발행이 아니다" || fail "rule 4 다른 owner = $(cat "$T/out")"
write_side 'https://claude.ai/design/p/0000-home'
vc "$HD" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "미지정 $SIDE" ] && pass "rule 4: 발행된 사이드카에 기록이 없으면 미지정" || fail "rule 4 미지정 = ${RC} $(cat "$T/out")"
vc "$HD" FAKE_CLAUDE_EMAIL=first@example.com -- account "$DOC"
[ "$RC" = 1 ] && grep -q '계정 판정: 미지정' "$T/out" && grep -qF "visual-config.sh assign $DOC <주소>" "$T/out" && grep -q "allow' 줄을 먼저 더한다" "$T/out" \
  && pass "account: 미지정은 assign 과 allow 줄을 밝히고 멈춘다" || fail "account 미지정 = ${RC} $(cat "$T/out")"
write_dlane third@example.com
vc "$HD" -- expect "$DOC"
[ "$(cat "$T/out")" = '기록 third@example.com 문서이관' ] && pass "rule 3: 문서 이관 기록이 사이드카보다 앞선다" || fail "rule 3 = $(cat "$T/out")"
printf '%s\n' '<!-- other -->' '**계정**: third@example.com' > "$DLANE"
vc "$HD" -- expect "$DOC"
[ "$(cat "$T/out")" = "미지정 $SIDE" ] && pass "rule 3: 읽히지 않는 이관 기록은 없는 것" || fail "rule 3 손상 = $(cat "$T/out")"
write_dlane third@example.com
write_acct Third@Example.com
vc "$HD" -- expect "$DOC"
[ "$(cat "$T/out")" = '기록 Third@Example.com 문서기록' ] && pass "rule 2: 계정 기록이 이관 기록보다 앞서고 대소문자만 다르면 같은 계정" || fail "rule 2 = $(cat "$T/out")"
vc "$HD" FAKE_CLAUDE_EMAIL=someone@example.com -- account "$DOC"
[ "$RC" = 1 ] && grep -q '계정 판정: 불일치 (판독 someone, 기대 Third)' "$T/out" && grep -qxF "기준: 문서 계정 기록 $ACCT" "$T/out" \
  && grep -qF "멈춤 — 이 문서는 Third 의 캔버스다 (기록 $ACCT) — 그 계정으로 로그인해 다시 실행한다" "$T/out" \
  && pass "account: 기록 불일치는 기록 계정의 로컬부와 경로를 밝힌다" || fail "account 기록 불일치 = ${RC} $(cat "$T/out")"
grep -q 'example\.com' "$T/out" && fail "account 기록 불일치 문면에 도메인이 있다" || pass "account: 기록 불일치 문면에 도메인이 없다"
vc "$HD" FAKE_CLAUDE_EMAIL=third@example.com -- account "$DOC"
[ "$RC" = 0 ] && grep -q '계정 판정: 일치' "$T/out" && pass "account: 기록과 같은 로그인은 일치" || fail "account 기록 일치 = ${RC} $(cat "$T/out")"
write_acct fourth@example.com
vc "$HD" -- expect "$DOC"
[ "$(cat "$T/out")" = "손상 $ACCT" ] && pass "rule 2: 계정 기록과 이관 기록의 계정이 다르면 손상" || fail "rule 2 어긋남 = $(cat "$T/out")"
rm -f "$DLANE"
for broken in head owner empty; do
  case "$broken" in
    head) printf '%s\n' '<!-- other v1 -->' '**계정**: fourth@example.com' > "$ACCT" ;;
    owner) write_acct fourth@example.com docs/other.md ;;
    empty) { acct_head docs/feature.md; printf '**계정**: \n'; } > "$ACCT" ;;
  esac
  vc "$HD" -- expect "$DOC"
  [ "$RC" = 0 ] && [ "$(cat "$T/out")" = "손상 $ACCT" ] && pass "rule 2: 계정 기록 손상(${broken}) 은 손상이고 다음 줄로 넘어가지 않는다" || fail "rule 2 손상(${broken}) = ${RC} $(cat "$T/out")"
  vc "$HD" FAKE_CLAUDE_EMAIL=first@example.com -- account "$DOC"
  [ "$RC" = 1 ] && grep -q '계정 판정: 판독실패' "$T/out" && grep -qF "$ACCT" "$T/out" \
    && pass "account: 계정 기록 손상(${broken}) 은 판독실패이고 기록 경로를 싣는다" || fail "account 손상(${broken}) = ${RC} $(cat "$T/out")"
done
write_acct fourth@example.com
printf '%s\n' '<!-- cc-visual-lane v1; writer=gate -->' '**레인**: u9' '**계정**: nine@example.com' > "$HD/run/visual-lane"
vc "$HD" CC_PIPELINE_RUN_DIR="$HD/run" -- expect "$DOC"
[ "$(cat "$T/out")" = '기록 nine@example.com 런이관' ] && pass "rule 1: 런 지역 이관 기록이 맨 앞" || fail "rule 1 = $(cat "$T/out")"
vc "$HD" CC_PIPELINE_RUN_DIR="$HD/run" FAKE_CLAUDE_EMAIL=nine@example.com -- account "$DOC"
[ "$RC" = 0 ] && grep -qxF "기준: 런 이관 기록 $HD/run/visual-lane" "$T/out" && pass "account: 런 이관 기록 기준 일치" || fail "account 런이관 = ${RC} $(cat "$T/out")"
vc "$HD" CC_PIPELINE_RUN_DIR="$HD/run" CC_PIPELINE_RUN_ID=20261012-deadbeef -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = '기록 nine@example.com 런이관' ] && pass "expect <문서>: 런 안에서도 허용" || fail "expect 런 안 = ${RC} $(cat "$T/err")"
rm -f "$HD/run/visual-lane"

# --- allowed ------------------------------------------------------------------
HA="$T/h-allowed"
mkdir -p "$HA/config/cc-cmds"
printf '%s\n' 'account = old@example.com' 'allow =  One@example.com ' 'allow = one@EXAMPLE.com' 'allow = ' \
  'allow = two words@example.com' 'allow = a,b@example.com' 'account = Last@example.com' 'allow = three@example.com' 'lane = u1' \
  > "$HA/config/cc-cmds/claude-design"
vc "$HA" CC_PIPELINE_RUN_ID=20261012-deadbeef -- allowed
printf '%s\n' 'One@example.com' 'Last@example.com' 'three@example.com' > "$T/allowed.want"
[ "$RC" = 0 ] && cmp -s "$T/out" "$T/allowed.want" \
  && pass "allowed: allow 줄과 마지막 account 의 합집합, 중복·잘못된 값 제외, 런 안에서도" || fail "allowed = ${RC} $(cat "$T/out")"
vc "$T/h-unset" -- allowed
[ "$RC" = 1 ] && [ ! -s "$T/out" ] && pass "allowed: 목록이 비면 종료 1" || fail "allowed 빈 목록 = ${RC}"
vc "$H" -- allowed
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = 'Design.Owner@example.com' ] && pass "allowed: account 한 줄 파일은 그 계정 하나" || fail "allowed account 한 줄 = $(cat "$T/out")"
vc "$HA" -- allowed extra
[ "$RC" = 2 ] && pass "allowed: 인자가 있으면 사용법 오류" || fail "allowed 인자 = ${RC}"

# --- record -------------------------------------------------------------------
clear_doc_state
vc "$HD" FAKE_CLAUDE_EMAIL=Second@Example.com -- record "$DOC"
[ "$RC" = 0 ] && [ "$(sed -n 1p "$ACCT")" = "$(acct_head docs/feature.md)" ] && grep -qxF '**계정**: Second@Example.com' "$ACCT" \
  && grep -qE '^\*\*출처\*\*: 발행 · [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$ACCT" \
  && pass "record: 새 문서의 목록 안 로그인을 출처 발행으로 쓴다(표기는 로그인 값)" || fail "record 허용 = ${RC} $(cat "$T/err")"
perm=$(ls -l "$ACCT" | cut -c1-10)
[ "$perm" = -rw-r--r-- ] && pass "record: 기록 파일은 644" || fail "record 권한 = ${perm}"
listing=$(ls -A "$(dirname "$ACCT")")
case "$listing" in .visual-account.*|*"
".visual-account.*) fail "record 임시 파일이 남았다" ;; *) pass "record: 임시 파일을 남기지 않는다" ;; esac
grep -qE ' 기록 판독=Second 기대=허용목록$' "$HD/state/cc-cmds/claude-design-account.log" && pass "record: 로그에 판정 기록 한 줄" || fail "record 로그 = $(cat "$HD/state/cc-cmds/claude-design-account.log" 2>/dev/null)"
before=$(cat "$ACCT")
vc "$HD" FAKE_CLAUDE_EMAIL=second@example.com -- record "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$ACCT")" = "$before" ] && pass "record: 같은 계정의 기록이 있으면 쓰지 않고 종료 0" || fail "record 같은 기록 = ${RC}"
vc "$HD" FAKE_CLAUDE_EMAIL=first@example.com -- record "$DOC"
[ "$RC" = 1 ] && [ "$(cat "$ACCT")" = "$before" ] && pass "record: 다른 계정의 기록은 덮지 않고 종료 1" || fail "record 다른 기록 = ${RC}"
clear_doc_state
vc "$HD" FAKE_CLAUDE_EMAIL=outsider@example.com -- record "$DOC"
[ "$RC" = 1 ] && [ ! -e "$ACCT" ] && pass "record: 목록 밖 로그인은 쓰지 않고 종료 1" || fail "record 목록 밖 = ${RC}"
vc "$HD" FAKE_CLAUDE_MODE=fail -- record "$DOC"
[ "$RC" = 1 ] && [ ! -e "$ACCT" ] && pass "record: 로그인을 읽지 못하면 종료 1" || fail "record 판독 실패 = ${RC}"
vc "$T/h-unset" FAKE_CLAUDE_EMAIL=first@example.com -- record "$DOC"
[ "$RC" = 1 ] && [ ! -e "$ACCT" ] && pass "record: 미설정이면 쓰지 않고 종료 1" || fail "record 미설정 = ${RC}"
write_side 'https://claude.ai/design/p/0000-home'
vc "$HD" FAKE_CLAUDE_EMAIL=first@example.com -- record "$DOC"
[ "$RC" = 1 ] && [ ! -e "$ACCT" ] && pass "record: 미지정(발행된 문서)이면 쓰지 않고 종료 1" || fail "record 미지정 = ${RC}"
write_dlane third@example.com
vc "$HD" FAKE_CLAUDE_EMAIL=Third@example.com -- record "$DOC"
[ "$RC" = 0 ] && [ ! -e "$ACCT" ] && pass "record: 문서 이관 기록과 같은 로그인은 종료 0" || fail "record 문서이관 같음 = ${RC}"
vc "$HD" FAKE_CLAUDE_EMAIL=first@example.com -- record "$DOC"
[ "$RC" = 1 ] && [ ! -e "$ACCT" ] && pass "record: 문서 이관 기록과 다른 로그인은 종료 1" || fail "record 문서이관 다름 = ${RC}"
write_acct fourth@example.com
vc "$HD" FAKE_CLAUDE_EMAIL=first@example.com -- record "$DOC"
[ "$RC" = 1 ] && grep -qxF '**계정**: fourth@example.com' "$ACCT" && pass "record: 손상(두 기록 어긋남)이면 쓰지 않고 종료 1" || fail "record 손상 = ${RC}"
clear_doc_state
printf '%s\n' '<!-- cc-visual-lane v1; writer=gate -->' '**레인**: u9' '**계정**: nine@example.com' > "$HD/run/visual-lane"
vc "$HD" CC_PIPELINE_RUN_DIR="$HD/run" FAKE_CLAUDE_EMAIL=first@example.com -- record "$DOC"
[ "$RC" = 0 ] && [ ! -e "$ACCT" ] && grep -q '런 이관 기록' "$T/out" && pass "record: 런 지역 이관 기록이면 쓰지 않고 종료 0" || fail "record 런이관 = ${RC} $(cat "$T/out")"
rm -f "$HD/run/visual-lane"
# The link race: another writer's record appears between the rule and the link.
# A fake `ln` that writes the winner first stands in for that writer.
mkdir -p "$T/race-bin"
cat > "$T/race-bin/ln" <<STUB
#!/usr/bin/env bash
mkdir -p "$(dirname "$ACCT")"
{ printf '%s\n' '$(acct_head docs/feature.md)'; printf '**계정**: %s\n' "\${RACE_WINNER}"; printf '**출처**: 발행 · 2026-11-17T00:00:00Z\n'; } > "$ACCT"
exec /bin/ln "\$@"
STUB
chmod +x "$T/race-bin/ln"
for winner in First@example.com second@example.com; do
  clear_doc_state
  RC=0
  env -u CC_PIPELINE_RUN_ID -u CC_PIPELINE_RUN_DIR PATH="$T/race-bin:$T/bin:$PATH" RACE_WINNER="$winner" \
    XDG_CONFIG_HOME="$HD/config" XDG_STATE_HOME="$HD/state" FAKE_CLAUDE_EMAIL=first@example.com \
    bash "$CONFIG" record "$DOC" > "$T/out" 2> "$T/err" || RC=$?
  case "$winner" in
    First*) [ "$RC" = 0 ] && grep -qxF "**계정**: $winner" "$ACCT" && pass "record: 경쟁에서 져도 같은 계정이면 종료 0" || fail "record 경쟁 같음 = ${RC} $(cat "$T/err")" ;;
    *) [ "$RC" = 1 ] && grep -qxF "**계정**: $winner" "$ACCT" && pass "record: 경쟁에서 진 다른 계정은 덮지 않고 종료 1" || fail "record 경쟁 다름 = ${RC} $(cat "$T/err")" ;;
  esac
  listing=$(ls -A "$(dirname "$ACCT")")
  case "$listing" in .visual-account.*|*"
".visual-account.*) fail "record 경쟁 뒤 임시 파일이 남았다(${winner})" ;; *) pass "record: 경쟁 뒤에도 임시 파일을 남기지 않는다(${winner})" ;; esac
done
vc "$HD" -- record
[ "$RC" = 2 ] && pass "record: 문서 인자가 없으면 사용법 오류" || fail "record 인자 없음 = ${RC}"

# --- assign -------------------------------------------------------------------
clear_doc_state
vc "$HD" -- assign "$DOC" outsider@example.com
[ "$RC" = 1 ] && [ ! -e "$ACCT" ] && pass "assign: 허용 목록 밖 주소는 거절" || fail "assign 목록 밖 = ${RC}"
vc "$HD" -- assign "$DOC" FIRST@example.com
[ "$RC" = 0 ] && grep -qxF '**계정**: FIRST@example.com' "$ACCT" && grep -qE '^\*\*출처\*\*: 지정 · [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$ACCT" \
  && [ "$(sed -n 1p "$ACCT")" = "$(acct_head docs/feature.md)" ] \
  && pass "assign: 목록 안 주소를 인자 표기 그대로 출처 지정으로 쓴다" || fail "assign 쓰기 = ${RC} $(cat "$T/err")"
before=$(cat "$ACCT")
sleep 1
vc "$HD" -- assign "$DOC" first@example.com
[ "$RC" = 0 ] && [ "$(cat "$ACCT")" = "$before" ] && pass "assign: 같은 값이면 아무것도 쓰지 않고 성공" || fail "assign 같은 값 = ${RC}"
vc "$HD" -- assign "$DOC" second@example.com
[ "$RC" = 1 ] && [ "$(cat "$ACCT")" = "$before" ] && pass "assign: 다른 값은 --replace 없이 거절" || fail "assign 다른 값 = ${RC}"
vc "$HD" -- assign "$DOC" second@example.com --replace
[ "$RC" = 0 ] && grep -qxF '**계정**: second@example.com' "$ACCT" && pass "assign --replace: 다른 값을 덮는다" || fail "assign --replace = ${RC}"
printf '%s\n' '<!-- other -->' > "$ACCT"
vc "$HD" -- assign "$DOC" first@example.com
[ "$RC" = 1 ] && pass "assign: 손상 기록은 --replace 없이 거절" || fail "assign 손상 = ${RC}"
vc "$HD" -- assign "$DOC" first@example.com --replace
[ "$RC" = 0 ] && grep -qxF '**계정**: first@example.com' "$ACCT" && pass "assign --replace: 손상 기록을 덮는다" || fail "assign 손상 --replace = ${RC}"
printf '%s\n' 'allow = third@example.com' >> "$HD/config/cc-cmds/claude-design"
write_dlane third@example.com
vc "$HD" -- assign "$DOC" second@example.com --replace
[ "$RC" = 1 ] && grep -qxF '**계정**: first@example.com' "$ACCT" && pass "assign: 이관 기록과 다른 값은 --replace 로도 거절" || fail "assign 이관 다름 = ${RC}"
vc "$HD" -- assign "$DOC" third@example.com --replace
[ "$RC" = 0 ] && grep -qxF '**계정**: third@example.com' "$ACCT" && pass "assign --replace: 이관 기록의 계정으로 맞춘다" || fail "assign 이관 같음 = ${RC}"
vc "$HD" -- expect "$DOC"
[ "$(cat "$T/out")" = '기록 third@example.com 문서기록' ] && pass "assign 뒤 두 기록이 같아 손상이 풀린다" || fail "assign 뒤 expect = $(cat "$T/out")"
vc "$HD" -- assign "$DOC" third@example.com --force
[ "$RC" = 2 ] && pass "assign: 셋째 인자가 --replace 가 아니면 사용법 오류" || fail "assign 셋째 인자 = ${RC}"
vc "$HD" -- assign "$T/outside.md" first@example.com
[ "$RC" = 2 ] && pass "assign: git 밖 문서는 사용법 오류" || fail "assign git 밖 = ${RC}"
clear_doc_state

# --- move / moved ---------------------------------------------------------------
# A host with three allowed accounts and a cc-lane inventory of two lanes, each
# config directory logged in through its `fake-email`.
HM="$T/h-move"
mkdir -p "$HM/config/cc-cmds" "$HM/config/cc-lane" "$HM/lane-a" "$HM/lane-b"
printf '%s\n' 'allow = old@example.com' 'allow = new@example.com' 'allow = third@example.com' > "$HM/config/cc-cmds/claude-design"
printf '%s\n' old@example.com > "$HM/lane-a/fake-email"
printf '%s\n' new@example.com > "$HM/lane-b/fake-email"
printf '{"schema":"cc-lane-accounts v1","accounts":[{"id":"la","config_dir":"%s","label":"la"},{"id":"lb","config_dir":"%s","label":"lb"}]}\n' \
  "$HM/lane-a" "$HM/lane-b" > "$HM/config/cc-lane/accounts.json"
MOVEDIR="$DRP/docs/visual-move"
TSRE='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z'

clear_doc_state
write_side https://claude.ai/design/p/one
write_acct old@example.com
before=$(cat "$ACCT")
for sub in "move $DOC new@example.com" "moved $DOC"; do
  # shellcheck disable=SC2086
  vc "$HM" CC_PIPELINE_RUN_ID=20261012-deadbeef -- $sub
  [ "$RC" = 2 ] && [ "$(cat "$ACCT")" = "$before" ] && [ ! -e "$DLANE" ] \
    && pass "${sub%% *}: 런 안에서는 거절 (종료 2), 아무것도 쓰지 않는다" || fail "${sub%% *} 런 안 = ${RC}"
done
vc "$HM" -- move "$DOC" new@example.com extra
[ "$RC" = 2 ] && pass "move: 인자 셋은 사용법 오류" || fail "move 인자 셋 = ${RC}"

rm -rf "$DRP/docs/visual"
vc "$HM" -- move "$DOC" new@example.com
[ "$RC" = 1 ] && grep -q '발행되지 않은 문서다' "$T/err" && grep -qF "visual-config.sh assign $DOC <주소>" "$T/err" \
  && [ "$(cat "$ACCT")" = "$before" ] && pass "move: 발행 전 문서는 assign 을 안내하고 거절" || fail "move 발행 전 = ${RC} $(cat "$T/err")"
clear_doc_state
write_side https://claude.ai/design/p/one
vc "$HM" -- move "$DOC" new@example.com
[ "$RC" = 1 ] && grep -q '계정 기록이 없다 (판정 미지정)' "$T/err" && grep -qF 'visual-config.sh assign' "$T/err" && [ ! -e "$ACCT" ] \
  && pass "move: 미지정은 assign 을 안내하고 거절" || fail "move 미지정 = ${RC} $(cat "$T/err")"
write_dlane old@example.com
vc "$HM" -- move "$DOC" new@example.com
[ "$RC" = 1 ] && grep -qF "visual-config.sh assign $DOC old@example.com' 로 계정 기록을 만든 뒤" "$T/err" && [ ! -e "$ACCT" ] \
  && grep -qxF '**계정**: old@example.com' "$DLANE" && pass "move: 문서 이관 기록에서 온 계정은 그 계정의 assign 을 안내하고 거절" || fail "move 문서이관 = ${RC} $(cat "$T/err")"
write_acct new@example.com
vc "$HM" -- move "$DOC" third@example.com
[ "$RC" = 1 ] && grep -q '계정 기록 .* 을 읽지 못했다' "$T/err" && pass "move: 손상 판정은 손상 안내로 거절" || fail "move 손상 = ${RC} $(cat "$T/err")"
write_acct old@example.com
before=$(cat "$ACCT")
vc "$HM" -- move "$DOC" outsider@example.com
[ "$RC" = 1 ] && grep -q '허용 목록에 없다' "$T/err" && [ "$(cat "$ACCT")" = "$before" ] && pass "move: 허용 목록 밖 주소는 거절" || fail "move 목록 밖 = ${RC}"
vc "$HM" -- move "$DOC" OLD@example.com
[ "$RC" = 1 ] && grep -q '이미 old 이다' "$T/err" && [ "$(cat "$ACCT")" = "$before" ] && pass "move: 기대 계정과 같은 주소는 거절 (대소문자 무시)" || fail "move 같은 주소 = ${RC} $(cat "$T/err")"
vc "$HM" -- move "$DOC" third@example.com
[ "$RC" = 1 ] && grep -q 'third 로 로그인된 레인이 없다' "$T/err" && grep -q '고칠 길: 레인 하나를 그 계정으로 로그인한 뒤' "$T/err" \
  && [ "$(cat "$ACCT")" = "$before" ] && grep -qxF '**계정**: old@example.com' "$DLANE" \
  && pass "move: 레인 목록이 있는데 그 주소로 로그인된 레인이 없으면 아무것도 쓰지 않고 레인 로그인을 안내" || fail "move 레인 없음 = ${RC} $(cat "$T/err")"

# The race: the record changes between the first read and the write.
mkdir -p "$T/racebin"
cat > "$T/racebin/shasum" <<'STUB'
#!/usr/bin/env bash
n=$(cat "$RACE_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$RACE_COUNT"
printf '%064d  %s\n' "$n" "${@: -1}"
STUB
chmod +x "$T/racebin/shasum"
rm -f "$T/race-count"
vc "$HM" PATH="$T/racebin:$T/bin:$PATH" RACE_COUNT="$T/race-count" -- move "$DOC" new@example.com
[ "$RC" = 1 ] && grep -q '읽은 뒤 바뀌었다' "$T/err" && [ "$(cat "$ACCT")" = "$before" ] \
  && pass "move: 쓰기 바로 앞 재판독의 바이트가 다르면 계정 기록을 쓰지 않고 거절" || fail "move 재판독 = ${RC} $(cat "$T/err")"
write_dlane old@example.com

vc "$HM" -- move "$DOC" new@example.com
[ "$RC" = 0 ] && [ "$(sed -n 1p "$ACCT")" = "$(acct_head docs/feature.md)" ] && grep -qxF '**계정**: new@example.com' "$ACCT" \
  && grep -qE "^\*\*출처\*\*: 이동 · ${TSRE}$" "$ACCT" && grep -qxF '**이동**: 대기 · 이전 old@example.com' "$ACCT" \
  && pass "move: 계정 기록을 새 계정·출처 이동·이동 대기 세 줄로 쓴다" || fail "move 계정 기록 = ${RC} $(cat "$T/err") $(cat "$ACCT")"
grep -qxF '**레인**: lb' "$DLANE" && grep -qxF '**계정**: new@example.com' "$DLANE" && grep -qE "^\*\*출처\*\*: 이동 · ${TSRE}$" "$DLANE" \
  && grep -q '^<!-- cc-visual-lane-doc v1;' "$DLANE" \
  && pass "move: 다른 계정의 문서 이관 기록을 지우고 그 주소로 로그인된 레인으로 다시 고정" || fail "move 레인 고정 = $(cat "$DLANE")"
grep -q 'old → new, 레인 lb' "$T/out" && grep -q '/cc-cmds:visual' "$T/out" && grep -q "'다시 발행'" "$T/out" && grep -q '다시 파견' "$T/out" \
  && ! grep -q '@' "$T/out" && pass "move: 출력은 새 계정과 다음 할 일 셋, 주소의 도메인 없음" || fail "move 출력 = $(cat "$T/out")"
vc "$HM" -- expect "$DOC"
[ "$(cat "$T/out")" = '기록 new@example.com 문서기록' ] && pass "move 뒤 기대 계정은 새 계정" || fail "move 뒤 expect = $(cat "$T/out")"
vc "$HM" -- expect "$DOC" --move
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = '대기 new@example.com old@example.com' ] && pass "expect --move: 대기 중 이동의 계정과 이전 주소" || fail "expect --move = $(cat "$T/out")"
before=$(cat "$ACCT")
rm -f "$DLANE"
vc "$HM" -- move "$DOC" new@example.com
[ "$RC" = 0 ] && [ "$(cat "$ACCT")" = "$before" ] && grep -q '레인 고정만' "$T/out" && grep -qxF '**레인**: lb' "$DLANE" \
  && pass "move: 이동 대기 중 같은 주소의 재실행은 레인 고정만 마저 쓴다" || fail "move 재실행 = ${RC} $(cat "$T/err")"
mkdir -p "$HM/lane-c"
printf '%s\n' third@example.com > "$HM/lane-c/fake-email"
printf '{"schema":"cc-lane-accounts v1","accounts":[{"id":"la","config_dir":"%s"},{"id":"lb","config_dir":"%s"},{"id":"lc","config_dir":"%s"}]}\n' \
  "$HM/lane-a" "$HM/lane-b" "$HM/lane-c" > "$HM/config/cc-lane/accounts.json"
vc "$HM" -- move "$DOC" third@example.com
[ "$RC" = 0 ] && grep -qxF '**계정**: third@example.com' "$ACCT" && grep -qxF '**이동**: 대기 · 이전 old@example.com' "$ACCT" \
  && grep -qxF '**레인**: lc' "$DLANE" && pass "move: 이동 대기 중 다른 주소로 옮기면 이전은 캔버스를 가진 옛 주소 그대로" || fail "move 대기 중 다른 주소 = ${RC} $(cat "$ACCT")"
vc "$HM" FAKE_CLAUDE_EMAIL=new@example.com -- move "$DOC" --login
[ "$RC" = 0 ] && grep -qxF '**계정**: new@example.com' "$ACCT" && grep -qxF '**레인**: lb' "$DLANE" \
  && pass "move --login: 이 좌석의 로그인 주소로 옮긴다" || fail "move --login = ${RC} $(cat "$T/err")"
vc "$HM" FAKE_CLAUDE_MODE=fail -- move "$DOC" --login
[ "$RC" = 1 ] && grep -q 'email 을 읽지 못했다' "$T/err" && pass "move --login: 로그인을 읽지 못하면 거절" || fail "move --login 판독 실패 = ${RC}"

# account: the move lines sit between the verdict and the basis line.
vc "$HM" FAKE_CLAUDE_EMAIL=new@example.com -- account "$DOC"
[ "$RC" = 0 ] && [ "$(sed -n 2p "$T/out")" = '이동 대기: 이전 old' ] && case "$(sed -n 3p "$T/out")" in '기준: 문서 계정 기록'*) true ;; *) false ;; esac \
  && ! grep -q '^이동 가능' "$T/out" && pass "account: 일치여도 판정 줄 다음·기준 줄 앞에 이동 대기 줄" || fail "account 이동 대기 = $(cat "$T/out")"
vc "$HM" FAKE_CLAUDE_EMAIL=old@example.com -- account "$DOC"
[ "$RC" = 1 ] && [ "$(sed -n 2p "$T/out")" = '이동 대기: 이전 old' ] && [ "$(sed -n 3p "$T/out")" = '이동 가능: 예' ] \
  && case "$(sed -n 4p "$T/out")" in '기준: '*) true ;; *) false ;; esac && pass "account: 불일치에 이동 가능 줄이 기준 줄 앞에 온다" || fail "account 이동 가능 = $(cat "$T/out")"
vc "$HM" FAKE_CLAUDE_EMAIL=outsider@example.com -- account "$DOC"
grep -qxF '이동 가능: 아니오' "$T/out" && pass "account 이동 가능: 로그인 주소가 허용 목록 밖이면 아니오" || fail "이동 가능 목록 밖 = $(cat "$T/out")"
printf '%s\n' 'allow = third@other.org' >> "$HM/config/cc-cmds/claude-design"
vc "$HM" FAKE_CLAUDE_EMAIL=third@example.com -- account "$DOC"
grep -qxF '이동 가능: 아니오' "$T/out" && pass "account 이동 가능: 로컬 부분이 같은 다른 허용 주소가 있으면 아니오" || fail "이동 가능 로컬 부분 = $(cat "$T/out")"
vc "$HM" FAKE_CLAUDE_EMAIL=old@example.com -- account "$DOC"
grep -qxF '이동 가능: 예' "$T/out" && pass "account 이동 가능: 다섯 조건이 서면 예 (레인 목록에 그 로그인의 레인이 있다)" || fail "이동 가능 예 = $(cat "$T/out")"
rm -rf "$DRP/docs/visual"
vc "$HM" FAKE_CLAUDE_EMAIL=old@example.com -- account "$DOC"
grep -qxF '이동 가능: 아니오' "$T/out" && pass "account 이동 가능: 발행 전 문서면 아니오" || fail "이동 가능 발행 전 = $(cat "$T/out")"
write_side https://claude.ai/design/p/one
saved=$(cat "$ACCT")
rm -f "$ACCT"
vc "$HM" FAKE_CLAUDE_EMAIL=old@example.com -- account "$DOC"
grep -q '기준: 문서 이관 기록' "$T/out" && grep -qxF '이동 가능: 아니오' "$T/out" && ! grep -q '^이동 대기' "$T/out" \
  && pass "account 이동 가능: 기대 계정이 문서 이관 기록에서 오면 아니오" || fail "이동 가능 문서이관 = $(cat "$T/out")"
printf '%s\n' "$saved" > "$ACCT"
printf '%s\n' '**이동**: 대기 · 이전 x@example.com' >> "$ACCT"
vc "$HM" -- expect "$DOC" --move
[ "$(cat "$T/out")" = "손상 $ACCT" ] && pass "expect --move: 이동 줄이 둘이면 손상" || fail "expect --move 손상 = $(cat "$T/out")"
vc "$HM" -- expect "$DOC"
[ "$(cat "$T/out")" = "손상 $ACCT" ] && pass "expect: 이동 줄이 꼴에 맞지 않는 계정 기록은 손상" || fail "expect 이동 손상 = $(cat "$T/out")"
printf '%s\n' "$saved" > "$ACCT"

# assign points at move for a published document with a record.
vc "$HM" -- assign "$DOC" old@example.com
[ "$RC" = 1 ] && grep -qF "visual-config.sh move $DOC old@example.com" "$T/err" && pass "assign: 발행된 문서의 다른 계정 지정은 move 를 안내" || fail "assign move 안내 = ${RC} $(cat "$T/err")"

# moved
before=$(cat "$ACCT")
mkdir -p "$MOVEDIR"
printf '%s\n' '<!-- cc-visual-migration v1 -->' \
  '- home · 이전 https://claude.ai/design/p/one · 이전 sha256 aa · 새 https://claude.ai/design/p/two · 코멘트 못 읽음 · 직접 편집 확인 못 함' \
  '- list · 이전 https://claude.ai/design/p/three · 이전 sha256 bb · 새 https://claude.ai/design/p/four · 코멘트 2건 · 직접 편집 없음' \
  '- detail · 이전 https://claude.ai/design/p/five · 이전 sha256 cc · 새 https://claude.ai/design/p/six · 코멘트 보낸 것 없음 · 직접 편집 없음' \
  '- search · 이전 https://claude.ai/design/p/seven · 이전 sha256 dd · 새 https://claude.ai/design/p/eight · 코멘트 없음 · 직접 편집 없음' \
  '**완료**: 예' > "$MOVEDIR/docs-feature.md"
printf '%s\n' '코멘트 사본' > "$MOVEDIR/docs-feature.코멘트.list.txt"
vc "$HM" -- moved "$DOC"
[ "$RC" = 0 ] && ! grep -q '^\*\*이동\*\*' "$ACCT" && grep -qE "^\*\*출처\*\*: 이동 · ${TSRE}$" "$ACCT" && grep -qxF '**계정**: new@example.com' "$ACCT" \
  && [ ! -e "$MOVEDIR/docs-feature.md" ] && pass "moved: 이동 줄을 빼고 출처 이동을 남기며 진행 파일을 지운다" || fail "moved = ${RC} $(cat "$T/err") $(cat "$ACCT")"
[ -f "$MOVEDIR/docs-feature.코멘트.list.txt" ] && grep -q '· 코멘트 못 읽음' "$MOVEDIR/docs-feature.못읽음.home.txt" 2>/dev/null \
  && [ ! -e "$MOVEDIR/docs-feature.못읽음.list.txt" ] && pass "moved: 코멘트 사본은 남기고 못 읽음 줄은 표지 파일로 남긴다" || fail "moved 표지 = $(ls "$MOVEDIR")"
grep -q '· 코멘트 보낸 것 없음' "$MOVEDIR/docs-feature.못읽음.detail.txt" 2>/dev/null && [ ! -e "$MOVEDIR/docs-feature.못읽음.search.txt" ] \
  && pass "moved: 보낸 것 없음 줄도 표지 파일로 남기고 코멘트 없음 줄은 남기지 않는다" || fail "moved 보낸 것 없음 표지 = $(ls "$MOVEDIR")"
before=$(cat "$ACCT")
vc "$HM" -- moved "$DOC"
[ "$RC" = 0 ] && grep -q '마감할 이동 없음' "$T/out" && [ "$(cat "$ACCT")" = "$before" ] && pass "moved: 이동 줄이 없으면 쓰지 않고 알린 뒤 종료 0" || fail "moved 무이동 = ${RC}"
printf '%s\n' '**이동**: 대기 · 이전 old@example.com' >> "$ACCT"
rm -f "$T/race-count"
vc "$HM" PATH="$T/racebin:$T/bin:$PATH" RACE_COUNT="$T/race-count" -- moved "$DOC"
[ "$RC" = 1 ] && grep -q '읽은 뒤 바뀌었다' "$T/err" && grep -q '^\*\*이동\*\*' "$ACCT" && pass "moved: 재판독의 바이트가 다르면 쓰지 않고 거절" || fail "moved 재판독 = ${RC}"

# lane: a run-local record whose lane is `-` decides, and has no lane.
mkdir -p "$HM/run"
printf '%s\n' '<!-- cc-visual-lane v1; writer=gate; reader=run.sh,visual-config.sh,visual-publish-unattended -->' \
  '**레인**: -' '**계정**: new@example.com' '**이관**: 1 · - → - · 이동 · 2026-12-01T00:00:00Z' > "$HM/run/visual-lane"
printf '%s\n' 'lane = la' >> "$HM/config/cc-cmds/claude-design"
vc "$HM" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_RUN_DIR="$HM/run" -- lane
[ "$RC" = 1 ] && [ ! -s "$T/out" ] && pass "lane: 런 지역 기록의 레인 - 는 종료 1, 호스트 lane 으로 떨어지지 않는다" || fail "lane - = ${RC} $(cat "$T/out")"
vc "$HM" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_RUN_DIR="$HM/run" -- expect "$DOC"
[ "$(cat "$T/out")" = '기록 new@example.com 런이관' ] && pass "expect: 레인 - 인 런 지역 기록도 정상 기록" || fail "expect 레인 - = $(cat "$T/out")"
clear_doc_state
rm -rf "$MOVEDIR"

# The lane rule follows the inventory file: none → move writes no pin and
# `이동 가능` does not ask for a lane; one that does not read → refused and 아니오;
# one with no lane logged in as the login → 아니오.
HN="$T/h-move-nolist"
mkdir -p "$HN/config/cc-cmds" "$HN/lane-x"
printf '%s\n' 'allow = old@example.com' 'allow = new@example.com' > "$HN/config/cc-cmds/claude-design"
printf '%s\n' old@example.com > "$HN/lane-x/fake-email"
write_side https://claude.ai/design/p/one
write_acct old@example.com
write_dlane old@example.com
vc "$HN" FAKE_CLAUDE_EMAIL=new@example.com -- account "$DOC"
grep -qxF '이동 가능: 예' "$T/out" && pass "account 이동 가능: 레인 목록 파일이 없으면 레인 조건 없이 예" || fail "이동 가능 목록 없음 = $(cat "$T/out")"
mkdir -p "$HN/config/cc-lane"
printf '{"schema":"cc-lane-accounts v1","accounts":[{"id":"lx","config_dir":"%s"}]}\n' "$HN/lane-x" > "$HN/config/cc-lane/accounts.json"
vc "$HN" FAKE_CLAUDE_EMAIL=new@example.com -- account "$DOC"
grep -qxF '이동 가능: 아니오' "$T/out" && pass "account 이동 가능: 레인 목록에 그 로그인의 레인이 없으면 아니오" || fail "이동 가능 레인 없음 = $(cat "$T/out")"
printf '%s\n' 'not json' > "$HN/config/cc-lane/accounts.json"
vc "$HN" FAKE_CLAUDE_EMAIL=new@example.com -- account "$DOC"
grep -qxF '이동 가능: 아니오' "$T/out" && pass "account 이동 가능: 레인 목록을 읽지 못하면 아니오" || fail "이동 가능 목록 판독 불가 = $(cat "$T/out")"
before=$(cat "$ACCT")
dbefore=$(cat "$DLANE")
vc "$HN" -- move "$DOC" new@example.com
[ "$RC" = 1 ] && grep -q '레인 목록 .* 을 읽지 못했다' "$T/err" && [ "$(cat "$ACCT")" = "$before" ] && [ "$(cat "$DLANE")" = "$dbefore" ] \
  && pass "move: 레인 목록을 읽지 못하면 아무것도 쓰지 않고 거절" || fail "move 목록 판독 불가 = ${RC} $(cat "$T/err")"
rm -f "$HN/config/cc-lane/accounts.json"
ln -s "$HN/no-such-inventory.json" "$HN/config/cc-lane/accounts.json"
vc "$HN" FAKE_CLAUDE_EMAIL=new@example.com -- account "$DOC"
grep -qxF '이동 가능: 아니오' "$T/out" && pass "account 이동 가능: 레인 목록이 끊어진 링크면 없음으로 읽지 않고 아니오" || fail "이동 가능 끊어진 링크 = $(cat "$T/out")"
vc "$HN" -- move "$DOC" new@example.com
[ "$RC" = 1 ] && grep -q '끊어진 링크다' "$T/err" && [ "$(cat "$ACCT")" = "$before" ] && [ "$(cat "$DLANE")" = "$dbefore" ] \
  && pass "move: 레인 목록이 끊어진 링크면 아무것도 쓰지 않고 거절" || fail "move 끊어진 링크 = ${RC} $(cat "$T/err")"
rm -rf "$HN/config/cc-lane"
vc "$HN" -- move "$DOC" new@example.com
[ "$RC" = 0 ] && grep -qxF '**계정**: new@example.com' "$ACCT" && grep -qxF '**이동**: 대기 · 이전 old@example.com' "$ACCT" \
  && [ ! -e "$DLANE" ] && grep -q '레인 고정 없음' "$T/out" \
  && pass "move: 레인 목록 파일이 없으면 계정 기록만 쓰고 다른 계정의 문서 이관 기록은 지우며 레인을 고정하지 않는다" || fail "move 목록 없음 = ${RC} $(cat "$T/err") $(cat "$T/out")"
before=$(cat "$ACCT")
vc "$HN" -- move "$DOC" new@example.com
[ "$RC" = 0 ] && [ "$(cat "$ACCT")" = "$before" ] && [ ! -e "$DLANE" ] && grep -q '옮길 것이 없다' "$T/out" \
  && pass "move: 레인 목록이 없는 호스트에서 이동 대기 중 같은 주소의 재실행은 아무것도 쓰지 않고 종료 0" || fail "move 목록 없음 재실행 = ${RC} $(cat "$T/out")"
clear_doc_state

# --- lane ---------------------------------------------------------------------
HL="$T/h-lane"
mkdir -p "$HL/config/cc-cmds"
printf '%s\n' '# 고정 좌석' 'account = design.owner@example.com' > "$HL/config/cc-cmds/claude-design"
vc "$HL" CC_PIPELINE_RUN_ID=20261012-deadbeef -- lane
[ "$RC" = 1 ] && [ ! -s "$T/out" ] && pass "lane: 키가 없으면 빈 출력과 종료 1" || fail "lane 없음 = ${RC} $(cat "$T/out")"
printf '%s\n' '  lane =  u2  ' >> "$HL/config/cc-cmds/claude-design"
vc "$HL" CC_PIPELINE_RUN_ID=20261012-deadbeef -- lane
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "u2" ] && pass "lane: 런 안에서도 읽고 앞뒤 공백을 다듬는다" || fail "lane 판독 = ${RC} $(cat "$T/out")"
printf '%s\n' 'lane = u3' >> "$HL/config/cc-cmds/claude-design"
vc "$HL" -- lane
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "u3" ] && pass "lane: 여러 줄이면 마지막 줄" || fail "lane 마지막 줄 = ${RC} $(cat "$T/out")"
vc "$T/h-unset" -- lane
[ "$RC" = 1 ] && [ ! -s "$T/out" ] && pass "lane: 호스트 파일이 없으면 종료 1" || fail "lane 파일 없음 = ${RC}"

# --- run-local migration record -----------------------------------------------
# The gate's record `${CC_PIPELINE_RUN_DIR}/visual-lane` replaces the host
# file's `lane` and `account`; a broken record never falls back to the host.
HR="$T/h-record"
mkdir -p "$HR/config/cc-cmds" "$HR/run"
printf '%s\n' 'account = design.owner@example.com' 'lane = pub' > "$HR/config/cc-cmds/claude-design"
RECF="$HR/run/visual-lane"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" -- lane
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = pub ] && pass "이관 기록: 기록이 없으면 lane 은 호스트 파일" || fail "기록 없음 lane = ${RC} $(cat "$T/out")"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$DOC"
[ "$RC" = 0 ] && grep -q '계정 판정: 일치' "$T/out" && pass "이관 기록: 기록이 없으면 account 는 호스트 파일" || fail "기록 없음 account = ${RC} $(cat "$T/out")"
printf '%s\n' '<!-- cc-visual-lane v1; writer=gate; reader=run.sh,visual-config.sh,visual-publish-unattended -->' \
  '**레인**: u3' '**계정**: unattended.three@example.com' \
  '**이관**: 1 · pub → u3 · reserve · 2026-11-07T00:00:00Z' > "$RECF"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" -- lane
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = u3 ] && pass "이관 기록: lane 은 기록의 **레인**" || fail "기록 lane = ${RC} $(cat "$T/out")"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" FAKE_CLAUDE_EMAIL=unattended.three@example.com -- account "$DOC"
[ "$RC" = 0 ] && grep -q '계정 판정: 일치 (판독 unattended.three, 기대 unattended.three)' "$T/out" \
  && pass "이관 기록: account 의 기대 계정은 기록의 **계정**" || fail "기록 account = ${RC} $(cat "$T/out")"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$DOC"
[ "$RC" = 1 ] && grep -q '계정 판정: 불일치' "$T/out" && pass "이관 기록: 호스트 계정은 기록이 있으면 불일치" || fail "기록 있음 호스트 계정 = ${RC} $(cat "$T/out")"
printf '%s\n' '<!-- cc-visual-lane v1; writer=gate; reader=run.sh,visual-config.sh,visual-publish-unattended -->' \
  '**레인**: u5' '**계정**: unattended.five@example.com' \
  '**승계**: /base/docs/visual-lane/doc.md · 20261101-00000000 · 2026-11-07T00:00:00Z' > "$RECF"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" -- lane
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = u5 ] && pass "이관 기록: **승계** 줄 기록에서도 lane 은 **레인**" || fail "승계 기록 lane = ${RC} $(cat "$T/out")"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" FAKE_CLAUDE_EMAIL=unattended.five@example.com -- account "$DOC"
[ "$RC" = 0 ] && grep -q '계정 판정: 일치' "$T/out" && pass "이관 기록: **승계** 줄 기록에서도 account 는 **계정**" || fail "승계 기록 account = ${RC} $(cat "$T/out")"
for broken in head nolane emptyacct; do
  case "$broken" in
    head) printf '%s\n' '<!-- other v1 -->' '**레인**: u3' '**계정**: unattended.three@example.com' > "$RECF" ;;
    nolane) printf '%s\n' '<!-- cc-visual-lane v1; writer=gate -->' '**계정**: unattended.three@example.com' > "$RECF" ;;
    emptyacct) printf '%s\n' '<!-- cc-visual-lane v1; writer=gate -->' '**레인**: u3' '**계정**: ' > "$RECF" ;;
  esac
  vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" FAKE_CLAUDE_EMAIL=design.owner@example.com -- account "$DOC"
  [ "$RC" = 1 ] && grep -q '계정 판정: 판독실패' "$T/out" && grep -qF "$RECF" "$T/out" \
    && pass "이관 기록 손상(${broken}): account 는 판독실패이고 기록 경로를 싣는다(호스트로 떨어지지 않음)" \
    || fail "손상 기록(${broken}) account = ${RC} $(cat "$T/out")"
  vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" -- lane
  [ "$RC" = 1 ] && [ ! -s "$T/out" ] && pass "이관 기록 손상(${broken}): lane 은 빈 출력과 종료 1" || fail "손상 기록(${broken}) lane = ${RC} $(cat "$T/out")"
done

# --- expect -------------------------------------------------------------------
# The expected account by the rule `account` uses, printed for the gate's
# pre-launch check: the allow list, else a `정상` record's `**계정**`; a broken
# record never falls back to the host value.
vc "$H" -- expect
[ "$RC" = 2 ] && [ ! -s "$T/out" ] && pass "expect: 문서 인자가 없으면 사용법 오류 (종료 2)" || fail "expect 인자 없음 = ${RC} $(cat "$T/out")"
vc "$H" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "허용 Design.Owner@example.com" ] \
  && pass "expect: 기록이 없으면 허용 목록을 한 줄로, 종료 0" || fail "expect 호스트 = ${RC} $(cat "$T/out")"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "손상 $RECF" ] \
  && pass "expect: 손상된 이관 기록은 손상과 그 경로 (호스트로 떨어지지 않음)" || fail "expect 손상 기록 = ${RC} $(cat "$T/out")"
printf '%s\n' '<!-- cc-visual-lane v1; writer=gate; reader=run.sh,visual-config.sh,visual-publish-unattended -->' \
  '**레인**: u3' '**계정**: unattended.three@example.com' \
  '**이관**: 1 · pub → u3 · reserve · 2026-11-07T00:00:00Z' > "$RECF"
vc "$HR" CC_PIPELINE_RUN_DIR="$HR/run" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "기록 unattended.three@example.com 런이관" ] \
  && pass "expect: 정상 이관 기록이 있으면 기록의 **계정**" || fail "expect 기록 = ${RC} $(cat "$T/out")"
vc "$T/h-unset" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = 미설정 ] && pass "expect: 호스트 파일도 기록도 없으면 미설정" || fail "expect 없음 = ${RC} $(cat "$T/out")"
HE="$T/h-expect-noacct"
mkdir -p "$HE/config/cc-cmds"
printf '%s\n' 'lane = pub' > "$HE/config/cc-cmds/claude-design"
vc "$HE" -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = 미설정 ] && pass "expect: 호스트 파일에 allow·account 줄이 없으면 미설정" || fail "expect account 없음 = ${RC} $(cat "$T/out")"
vc "$H" CC_PIPELINE_RUN_ID=20261012-deadbeef -- expect "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "허용 Design.Owner@example.com" ] && ! grep -q '런 안에서는 거절한다' "$T/err" \
  && pass "expect: 발행 표지 없이 런 안에서도 허용" || fail "expect 런 안 = ${RC} $(cat "$T/err")"

# --- share is not a subcommand -------------------------------------------------
# A `share =` line a person left in claude-design is read by no subcommand, and
# `share` itself is an unknown subcommand.
HS="$T/h-share"
mkdir -p "$HS/config/cc-cmds"
printf '%s\n' 'account = design.owner@example.com' 'share = human.cc@example.com' > "$HS/config/cc-cmds/claude-design"
vc "$HS" CC_PIPELINE_RUN_ID=20261012-deadbeef -- share
[ "$RC" = 2 ] && [ ! -s "$T/out" ] && pass "share: 알 수 없는 부속 명령이라 사용법 오류 (종료 2)" || fail "share = ${RC} $(cat "$T/out")"

# --- canvas -------------------------------------------------------------------
# The account canvas lines of the repository's system.md: this login's line
# is read and pinned; another account's line and the first canvas
# (`**아티팩트**`) are told apart; no output carries an address.
HC="$T/h-canvas"
mkdir -p "$HC/config/cc-cmds"
SYSD="$DRP/docs/visual-system"
SYS="$SYSD/system.md"
URL_B='https://claude.ai/design/p/0000-ds-b'
URL_A='https://claude.ai/design/p/0000-ds-a'
write_sys() { # <artifact value> [extra line...]
  mkdir -p "$SYSD"
  local art=$1
  shift
  {
    printf '# 디자인 시스템 연결 — %s\n' "$DRP"
    printf '<!-- cc-visual-system v1; writer=visual; reader=visual; owner-doc=(없음); owner-repo=%s; NOT a design doc -->\n' "$DRP"
    printf '**아티팩트**: %s\n' "$art"
    printf '**출처**: 신규\n'
    printf '**tokens.css sha256**: %s\n' "$(shasum -a 256 "$SYSD/tokens.css" | awk '{print $1}')"
    [ $# = 0 ] || printf '%s\n' "$@"
    printf '**금지 해제**: gradient-text — 로고\n'
  } > "$SYS"
}
mkdir -p "$SYSD"
printf '%s\n' ':root { --ink: #111; }' > "$SYSD/tokens.css"
TOK=$(shasum -a 256 "$SYSD/tokens.css" | awk '{print $1}')
cv() { # <email> [args...]
  local em=$1
  shift
  vc "$HC" FAKE_CLAUDE_EMAIL="$em" -- canvas "$DOC" "$@"
}
canvas_outputs=''
note_out() { canvas_outputs="$canvas_outputs$(cat "$T/out" "$T/err")"; }

write_sys "$URL_B"
cv a.user@example.com; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 없음 — 첫 캔버스 $URL_B" ] \
  && pass "canvas: 계정 줄 없이 아티팩트만 있으면 첫 캔버스" || fail "canvas 첫 캔버스 = ${RC} $(cat "$T/out")"
write_sys '(미발행)'
cv a.user@example.com; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = '캔버스 없음' ] && pass "canvas: 미발행이면 캔버스 없음" || fail "canvas 미발행 = ${RC} $(cat "$T/out")"
write_sys "$URL_B" "**계정 캔버스**: b.user@example.com · $URL_B · tokens.css sha256 $TOK"
cv a.user@example.com; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = '캔버스 없음' ] \
  && pass "canvas: 다른 계정 줄이 아티팩트 URL 을 적었으면 캔버스 없음" || fail "canvas 다른 계정 아티팩트 = ${RC} $(cat "$T/out")"
write_sys "$URL_B" "**계정 캔버스**: c.user@example.com · $URL_A · tokens.css sha256 $TOK"
cv a.user@example.com; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 없음 — 첫 캔버스 $URL_B 뒤처짐" ] && ! grep -qF "$URL_A" "$T/out" \
  && pass "canvas: 다른 계정 줄이 다른 URL 을 적었으면 첫 캔버스는 뒤처짐이고 그 URL 은 찍지 않는다" || fail "canvas 첫 캔버스 뒤처짐 = ${RC} $(cat "$T/out")"
write_sys "$URL_B" "**계정 캔버스**: b.user@example.com · $URL_B · tokens.css sha256 $TOK"
cv B.User@Example.COM; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 $URL_B 일치" ] \
  && pass "canvas: 이 계정 줄의 sha256 이 같으면 일치(주소 대소문자 무시)" || fail "canvas 일치 = ${RC} $(cat "$T/out")"
printf '%s\n' ':root { --ink: #222; }' > "$SYSD/tokens.css"
cv b.user@example.com; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 $URL_B 뒤처짐" ] && pass "canvas: tokens.css 가 바뀌면 뒤처짐" || fail "canvas 뒤처짐 = ${RC} $(cat "$T/out")"
mv "$SYSD/tokens.css" "$SYSD/tokens.css.off"
cv b.user@example.com; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 $URL_B 뒤처짐" ] && pass "canvas: tokens.css 가 없어도 뒤처짐" || fail "canvas tokens 없음 = ${RC} $(cat "$T/out")"
mv "$SYSD/tokens.css.off" "$SYSD/tokens.css"
TOK2=$(shasum -a 256 "$SYSD/tokens.css" | awk '{print $1}')
cv b.user@example.com --pin "$URL_B"; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 $URL_B 일치" ] \
  && grep -qxF "**계정 캔버스**: b.user@example.com · $URL_B · tokens.css sha256 $TOK2" "$SYS" \
  && [ "$(grep -c '^\*\*계정 캔버스\*\*' "$SYS")" = 1 ] \
  && pass "canvas --pin: 같은 URL 이면 sha256 만 고친다" || fail "canvas --pin 갱신 = ${RC} $(cat "$T/out") $(cat "$SYS")"
cv a.user@example.com --pin "$URL_A"; note_out
want_order=$(printf '%s\n' '**tokens.css sha256**' '**계정 캔버스**: b.user' '**계정 캔버스**: a.user' '**금지 해제**')
got_order=$(grep -oE '^(\*\*tokens\.css sha256\*\*|\*\*계정 캔버스\*\*: [a-z.]+|\*\*금지 해제\*\*)' "$SYS" | sed -E 's/@.*//')
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 $URL_A 일치" ] && [ "$got_order" = "$want_order" ] \
  && grep -qxF "**계정 캔버스**: a.user@example.com · $URL_A · tokens.css sha256 $TOK2" "$SYS" \
  && grep -qxF "**아티팩트**: $URL_B" "$SYS" \
  && pass "canvas --pin: 이 계정 줄을 마지막 계정 캔버스 줄 뒤에 더하고 아티팩트는 그대로" || fail "canvas --pin 추가 = ${RC} $(cat "$T/out") / ${got_order}"
cv a.user@example.com; note_out
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 $URL_A 일치" ] && pass "canvas: 고정한 뒤 읽으면 일치" || fail "canvas 고정 뒤 = ${RC} $(cat "$T/out")"
before=$(cat "$SYS")
cv A.User@example.com --pin 'https://claude.ai/design/p/0000-ds-c'; note_out
[ "$RC" = 1 ] && [ "$(cat "$T/out")" = "캔버스 이미 있음 $URL_A" ] && [ "$(cat "$SYS")" = "$before" ] \
  && pass "canvas --pin: 이 계정 줄이 다른 URL 이면 캔버스 이미 있음, 종료 1" || fail "canvas --pin 다른 URL = ${RC} $(cat "$T/out")"
cv c.user@example.com --pin "$URL_A"; note_out
[ "$RC" = 1 ] && [ "$(cat "$SYS")" = "$before" ] \
  && pass "canvas --pin: 다른 계정 줄의 URL 은 쓰지 않고 종료 1" || fail "canvas --pin 다른 계정 URL = ${RC} $(cat "$T/out")"
write_sys "$URL_B"
cv a.user@example.com --pin "$URL_A"; note_out
got_order=$(grep -oE '^(\*\*tokens\.css sha256\*\*|\*\*계정 캔버스\*\*|\*\*금지 해제\*\*)' "$SYS" | tr '\n' ' ')
[ "$RC" = 0 ] && [ "$got_order" = '**tokens.css sha256** **계정 캔버스** **금지 해제** ' ] \
  && pass "canvas --pin: 첫 줄은 tokens.css sha256 줄 다음, 금지 해제 앞" || fail "canvas --pin 첫 줄 위치 = ${RC} ${got_order}"
listing=$(ls -A "$SYSD")
case "$listing" in *.system.*) fail "canvas --pin 이 임시 파일을 남겼다" ;; *) pass "canvas --pin: 임시 파일을 남기지 않는다" ;; esac
write_sys "$URL_B" "**계정 캔버스**: a.user@example.com · $URL_A · tokens.css sha256 $TOK2" "**계정 캔버스**: A.USER@example.com · https://claude.ai/design/p/0000-ds-c · tokens.css sha256 $TOK2"
cv a.user@example.com; note_out
[ "$RC" = 1 ] && grep -q '^캔버스 판독 실패 — 한 계정의 계정 캔버스 줄이 둘이다' "$T/out" \
  && pass "canvas: 같은 계정 두 줄은 형식 오류, 종료 1" || fail "canvas 같은 계정 두 줄 = ${RC} $(cat "$T/out")"
write_sys "$URL_B" "**계정 캔버스**: a.user@example.com · $URL_A · tokens.css sha256 $TOK2" "**계정 캔버스**: b.user@example.com · $URL_A · tokens.css sha256 $TOK2"
cv a.user@example.com; note_out
[ "$RC" = 1 ] && grep -q '^캔버스 판독 실패 — 한 URL 의 계정 캔버스 줄이 둘이다' "$T/out" \
  && pass "canvas: 같은 URL 두 줄은 형식 오류, 종료 1" || fail "canvas 같은 URL 두 줄 = ${RC} $(cat "$T/out")"
write_sys "$URL_B" "- **계정 캔버스**: a.user@example.com · $URL_A"
cv a.user@example.com; note_out
[ "$RC" = 1 ] && grep -q '^캔버스 판독 실패 — 계정 캔버스 줄이 꼴 밖이다' "$T/out" \
  && pass "canvas: 꼴 밖의 계정 캔버스 줄은 형식 오류, 종료 1" || fail "canvas 꼴 밖 = ${RC} $(cat "$T/out")"
write_sys "$URL_B"
vc "$HC" FAKE_CLAUDE_MODE=fail -- canvas "$DOC"; note_out
[ "$RC" = 1 ] && grep -q '^캔버스 판독 실패 — ' "$T/out" && pass "canvas: 로그인 판독 실패는 종료 1" || fail "canvas 로그인 실패 = ${RC} $(cat "$T/out")"
vc "$HC" FAKE_CLAUDE_MODE=fail -- canvas "$DOC" --pin "$URL_A"; note_out
[ "$RC" = 1 ] && ! grep -q '계정 캔버스' "$SYS" && pass "canvas --pin: 로그인 판독 실패는 쓰지 않고 종료 1" || fail "canvas --pin 로그인 실패 = ${RC}"
sed -e "s|owner-repo=$DRP;|owner-repo=$T/elsewhere;|" "$SYS" > "$SYS.new" && mv "$SYS.new" "$SYS"
cv a.user@example.com; note_out
[ "$RC" = 1 ] && grep -q 'owner-repo= 가 이 레포가 아니다' "$T/out" && pass "canvas: owner-repo 가 이 레포가 아니면 종료 1" || fail "canvas owner-repo = ${RC} $(cat "$T/out")"
rm -f "$SYS"
cv a.user@example.com; note_out
[ "$RC" = 1 ] && grep -q 'system.md 가 없다' "$T/out" && pass "canvas: system.md 가 없으면 종료 1" || fail "canvas system.md 없음 = ${RC} $(cat "$T/out")"
vc "$HC" FAKE_CLAUDE_EMAIL=a.user@example.com -- canvas "$T/outside.md"
[ "$RC" = 2 ] && pass "canvas: git 밖 문서는 사용법 오류" || fail "canvas git 밖 = ${RC}"
vc "$HC" FAKE_CLAUDE_EMAIL=a.user@example.com -- canvas "$DOC" --pinned "$URL_A"
[ "$RC" = 2 ] && pass "canvas: 둘째 인자가 --pin 이 아니면 사용법 오류" || fail "canvas 둘째 인자 = ${RC}"
case "$canvas_outputs" in *@*) fail "canvas 출력에 주소가 있다" ;; *) pass "canvas: 어느 출력에도 @ 가 없다" ;; esac
[ ! -e "$HC/state/cc-cmds/claude-design-account.log" ] && pass "canvas: 호스트 로그에 적지 않는다" || fail "canvas 가 호스트 로그에 적었다"
# Inside a run: the read form runs with no marker; the pin form only with the
# publish marker and the copy beside the stage's gate.
write_sys "$URL_B"
vc "$HC" CC_PIPELINE_RUN_ID=20261012-deadbeef FAKE_CLAUDE_EMAIL=a.user@example.com -- canvas "$DOC"
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = "캔버스 없음 — 첫 캔버스 $URL_B" ] \
  && pass "런 안에서도 canvas 읽기 꼴은 표지 없이 돈다" || fail "런 안 canvas 읽기 = ${RC} $(cat "$T/err")"
vc "$HC" CC_PIPELINE_RUN_ID=20261012-deadbeef FAKE_CLAUDE_EMAIL=a.user@example.com -- canvas "$DOC" --pin "$URL_A"
[ "$RC" = 2 ] && grep -q '런 안에서는 거절한다' "$T/err" && ! grep -q '계정 캔버스' "$SYS" \
  && pass "런 안에서 canvas --pin 은 표지 없이 거절 (종료 2)" || fail "런 안 canvas --pin = ${RC}"
VC_HELPER="$T/other-copy/visual-config.sh" vc "$HC" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" FAKE_CLAUDE_EMAIL=a.user@example.com -- canvas "$DOC" --pin "$URL_A"
[ "$RC" = 2 ] && grep -q '런 안에서는 거절한다' "$T/err" && ! grep -q '계정 캔버스' "$SYS" \
  && pass "게이트 옆이 아닌 사본은 발행 표지가 있어도 canvas --pin 을 거절 (종료 2)" || fail "다른 사본 canvas --pin = ${RC}"
vc "$HC" CC_PIPELINE_RUN_ID=20261012-deadbeef CC_PIPELINE_VISUAL_PUBLISH=1 CC_PIPELINE_GATE="$GATE_BESIDE" FAKE_CLAUDE_EMAIL=a.user@example.com -- canvas "$DOC" --pin "$URL_A"
[ "$RC" = 0 ] && grep -qxF "**계정 캔버스**: a.user@example.com · $URL_A · tokens.css sha256 $TOK2" "$SYS" \
  && pass "발행 표지와 게이트 옆 사본이면 런 안에서도 canvas --pin 이 쓴다" || fail "발행 표지 canvas --pin = ${RC} $(cat "$T/err")"
rm -rf "$SYSD"

# --- models -------------------------------------------------------------------
H="$T/h-models"
mkdir -p "$H/config"
vc "$H" -- models
cat > "$T/models.want" <<'EOF'
ds-generate = fable | 기본값
screen-generate = opus | 기본값
polish = fable | 기본값
implement-large = fable | 기본값
implement-large-threshold = 300 | 기본값
EOF
[ "$RC" = 0 ] && cmp -s "$T/out" "$T/models.want" && pass "models: 파일이 없으면 기본값 다섯 줄" || fail "models 기본값 출력이 다르다: $(cat "$T/out")"
mkdir -p "$H/config/cc-cmds"
printf '%s\n' '# 호스트' 'screen-generate = sonnet' 'polish = gpt-9' 'implement-large-threshold = 450' 'colour = red' > "$H/config/cc-cmds/visual-models"
vc "$H" -- models
grep -qxF 'screen-generate = sonnet | 호스트 설정' "$T/out" && pass "models: 어휘 안 덮어쓰기" || fail "models 덮어쓰기 = $(cat "$T/out")"
grep -qxF 'implement-large-threshold = 450 | 호스트 설정' "$T/out" && pass "models: 문턱 덮어쓰기" || fail "models 문턱 = $(cat "$T/out")"
grep -qxF 'polish = fable | 기본값' "$T/out" && grep -q "polish 의 값 'gpt-9' 는 어휘 밖" "$T/err" \
  && pass "models: 어휘 밖 값은 기본값 + 보고" || fail "models 어휘 밖 = $(cat "$T/out") / $(cat "$T/err")"
grep -q "모르는 키 'colour'" "$T/err" && pass "models: 모르는 키 보고" || fail "models 모르는 키 보고가 없다: $(cat "$T/err")"

# --- bans and seed ------------------------------------------------------------
H="$T/h-bans"
mkdir -p "$H/config"
vc "$H" -- bans
{ echo '# 호스트 파일 없음 — 씨앗 사용'; cat "$SEED"; } > "$T/bans.want"
[ "$RC" = 0 ] && cmp -s "$T/out" "$T/bans.want" && pass "bans: 호스트 파일이 없으면 씨앗 그대로 + 보고" || fail "bans 씨앗 출력이 다르다"
[ ! -e "$H/config/cc-cmds" ] && pass "bans: 설정 디렉터리에 아무것도 생기지 않는다" || fail "bans 가 설정 디렉터리를 만들었다"
vc "$H" -- seed
BF="$H/config/cc-cmds/visual-bans"
[ "$RC" = 0 ] && cmp -s "$BF" "$SEED" && pass "seed: 호스트 파일이 없으면 씨앗을 복사" || fail "seed 복사 = ${RC}"
perm=$(ls -ld "$H/config/cc-cmds" | cut -c1-10)
[ "$perm" = drwx------ ] && pass "seed: 새 디렉터리는 700" || fail "seed 디렉터리 권한 = ${perm}"
perm=$(ls -l "$BF" | cut -c1-10)
[ "$perm" = -rw-r--r-- ] && pass "seed: 파일은 644" || fail "seed 파일 권한 = ${perm}"
printf '%s\n' 'mine | 판단 | 사람이 고친 줄 | -' > "$BF"
vc "$H" -- seed
[ "$RC" = 0 ] && [ "$(cat "$BF")" = 'mine | 판단 | 사람이 고친 줄 | -' ] && pass "seed: 파일이 있으면 아무것도 쓰지 않는다" || fail "seed 가 기존 파일을 건드렸다"
vc "$H" -- bans
[ "$(head -n 1 "$T/out")" = '# 출처: 호스트 파일' ] && grep -qxF 'mine | 판단 | 사람이 고친 줄 | -' "$T/out" \
  && pass "bans: 호스트 파일이 있으면 그것을 낸다" || fail "bans 호스트 출력 = $(cat "$T/out")"

# --- append -------------------------------------------------------------------
vc "$H" -- append 'heavy-shadow | 마크업 | 큰 그림자 | box-shadow[[:space:]]*:[^;]*[4-9][0-9]px'
[ "$RC" = 0 ] && grep -qxF 'heavy-shadow | 마크업 | 큰 그림자 | box-shadow[[:space:]]*:[^;]*[4-9][0-9]px' "$BF" \
  && pass "append: 금지 줄을 덧붙인다" || fail "append 금지 줄 = ${RC} $(cat "$T/err")"
vc "$H" -- append '- `ticker-tape` | 판단 | 흐르는 띠 장식 | - — 2회 home'
[ "$RC" = 0 ] && grep -qxF 'ticker-tape | 판단 | 흐르는 띠 장식 | -' "$BF" \
  && pass "append: 사이드카 금지 후보 줄을 금지 줄로 바꿔 덧붙인다" || fail "append 후보 줄 = ${RC} $(cat "$T/err")"
vc "$H" -- append '- `tilt-card` | 판단 | [표현] 카드를 기울인다 | - — 1회 home'
[ "$RC" = 0 ] && grep -qxF 'tilt-card | 판단 | [표현] 카드를 기울인다 | -' "$BF" \
  && pass "append: 성격 표시가 붙은 후보 줄의 표시를 그대로 덧붙인다" || fail "append 표시 있는 후보 = ${RC} $(cat "$T/err")"
vc "$H" -- append 'heavy-shadow | 판단 | 다시 | -'
[ "$RC" = 1 ] && grep -q "이미 있다" "$T/err" && pass "append: 같은 id 는 거절" || fail "append 중복 = ${RC}"
vc "$H" -- append 'x-y | 색 | 종류가 틀림 | -'
[ "$RC" = 1 ] && pass "append: 종류 밖은 거절" || fail "append 종류 밖 = ${RC}"
vc "$H" -- append 'judge | 판단 | 패턴이 붙은 판단 | foo'
[ "$RC" = 1 ] && pass "append: 판단 항목에 패턴이 있으면 거절" || fail "append 판단+패턴 = ${RC}"
vc "$H" -- append 'brk | 마크업 | 깨진 패턴 | (oops'
[ "$RC" = 1 ] && pass "append: grep -E 로 읽히지 않는 패턴은 거절" || fail "append 깨진 패턴 = ${RC}"
H3="$T/h-nohost"
mkdir -p "$H3/config"
vc "$H3" -- append 'fresh | 판단 | 새 항목 | -'
[ "$RC" = 1 ] && grep -q '먼저 visual-config.sh seed' "$T/err" && [ ! -e "$H3/config/cc-cmds" ] \
  && pass "append: 호스트 파일이 없으면 거절하고 아무것도 만들지 않는다" || fail "append 호스트 없음 = ${RC}"

# A candidate line handed over whole, without its `- `, and without its `- `
# and backticks but with the source tail still on: all three are one ban line.
BAN='spin-badge | 마크업 | 도는 배지 | animation:[^;]*spin'
CAND='- `spin-badge` | 마크업 | 도는 배지 | animation:[^;]*spin — 2회 home'
CAND2='- `ticker` | 판단 | 흐르는 띠 | - — 1회 list'
write_bans() { printf '%s\n' 'mine | 판단 | 사람이 고친 줄 | -' "$@" > "$BF"; }
write_cands() { # <owner-doc> <candidate line...>
  local owner=$1
  shift
  write_side '(미발행)' "$owner"
  # The same wording above the block is not a candidate line.
  { printf '%s\n' "$CAND" '' '### 금지 후보' '' "$@"; } >> "$SIDE"
}
clear_doc_state
for form in "$CAND" "${CAND#- }" 'spin-badge | 마크업 | 도는 배지 | animation:[^;]*spin — 2회 home'; do
  write_bans
  write_cands docs/feature.md "$CAND" "$CAND2"
  cp "$SIDE" "$T/side.before"
  vc "$H" -- append "$form"
  [ "$RC" = 0 ] && [ "$(sed -n 2p "$BF")" = "$BAN" ] && cmp -s "$SIDE" "$T/side.before" \
    && pass "append: '${form%% | *}' 꼴이 같은 금지 줄로 덧붙고 사이드카는 그대로다" || fail "append 꼴 '${form%% | *}' = ${RC} $(cat "$T/err")"
  write_bans
  vc "$H" -- append --from "$DOC" "$form"
  [ "$RC" = 0 ] && grep -qxF '덧붙였다 — spin-badge' "$T/out" && [ "$(sed -n 2p "$BF")" = "$BAN" ] && [ "$(grep -c . "$BF")" = 2 ] \
    && pass "append --from: '${form%% | *}' 꼴이 같은 금지 줄로 덧붙는다" || fail "append --from 꼴 '${form%% | *}' = ${RC} $(cat "$T/err")"
  { write_side '(미발행)'; cat "$SIDE"; printf '%s\n' "$CAND" '' '### 금지 후보' '' "$CAND2"; } > "$T/side.want"
  write_cands docs/feature.md "$CAND" "$CAND2"
  write_bans
  vc "$H" -- append --from "$DOC" "$form"
  [ "$RC" = 0 ] && cmp -s "$SIDE" "$T/side.want" \
    && pass "append --from: '${form%% | *}' 꼴이 그 후보 줄만 지우고 다른 바이트는 그대로 둔다" || fail "append --from 사이드카 '${form%% | *}' = ${RC} $(diff "$T/side.want" "$SIDE" || true)"
done
{ write_side '(미발행)'; cat "$SIDE"; printf '%s\n' "$CAND" '' ''; } > "$T/side.want"
write_cands docs/feature.md "$CAND2"
perm=$(ls -l "$SIDE" | cut -c1-10)
write_bans
vc "$H" -- append --from "$DOC" "$CAND2"
[ "$RC" = 0 ] && cmp -s "$SIDE" "$T/side.want" && [ "$(ls -l "$SIDE" | cut -c1-10)" = "$perm" ] \
  && pass "append --from: 마지막 후보를 지우면 표제도 지운다" || fail "append --from 표제 = ${RC} $(diff "$T/side.want" "$SIDE" || true)"
# A block followed by another heading, and no newline at the end of the file.
{ write_side '(미발행)'; cat "$SIDE"; printf '%s\n' "$CAND" '' ''; printf '## 뒤 섹션\n%s' "$CAND"; } > "$T/side.want"
write_cands docs/feature.md "$CAND"
printf '## 뒤 섹션\n%s' "$CAND" >> "$SIDE"
write_bans
vc "$H" -- append --from "$DOC" "$CAND"
[ "$RC" = 0 ] && cmp -s "$SIDE" "$T/side.want" \
  && pass "append --from: 다음 표제 뒤의 같은 문면과 없는 마지막 개행은 그대로다" || fail "append --from 블록 경계 = ${RC} $(diff "$T/side.want" "$SIDE" || true)"

write_bans "$BAN"
cp "$BF" "$T/bans.before"
write_cands docs/feature.md "$CAND"
vc "$H" -- append --from "$DOC" "$CAND"
[ "$RC" = 0 ] && cmp -s "$BF" "$T/bans.before" && ! grep -qxF '### 금지 후보' "$SIDE" && grep -q '이미 있다' "$T/out" \
  && pass "append --from: 같은 줄이 이미 있으면 목록은 그대로 두고 사이드카 줄만 지운다" || fail "append --from 같은 줄 = ${RC} $(cat "$T/out" "$T/err")"
vc "$H" -- append --from "$DOC" "$CAND"
[ "$RC" = 0 ] && cmp -s "$BF" "$T/bans.before" && ! grep -q '지웠다' "$T/out" \
  && pass "append --from: 사이드카에 그 줄이 없으면 지울 것 없이 종료 0" || fail "append --from 지울 것 없음 = ${RC} $(cat "$T/out" "$T/err")"
vc "$H" -- append "$CAND"
[ "$RC" = 1 ] && grep -q '이미 있다' "$T/err" && pass "append: --from 이 없으면 같은 줄도 거절" || fail "append 같은 줄 = ${RC}"
write_bans 'spin-badge | 판단 | 다른 설명 | -'
cp "$BF" "$T/bans.before"
write_cands docs/feature.md "$CAND"
cp "$SIDE" "$T/side.before"
vc "$H" -- append --from "$DOC" "$CAND"
[ "$RC" = 1 ] && cmp -s "$BF" "$T/bans.before" && cmp -s "$SIDE" "$T/side.before" \
  && pass "append --from: 같은 id 의 다른 줄이면 거절하고 사이드카도 그대로다" || fail "append --from 다른 줄 = ${RC}"

write_bans
write_cands docs-feature.md "$CAND"
cp "$SIDE" "$T/side.before"
vc "$H" -- append --from "$DOC" "$CAND"
[ "$RC" = 3 ] && grep -q 'owner-doc' "$T/err" && grep -qxF "$BAN" "$BF" && cmp -s "$SIDE" "$T/side.before" \
  && pass "append --from: 다른 문서의 사이드카면 덧붙인 줄을 두고 종료 3 과 사유" || fail "append --from owner-doc = ${RC} $(cat "$T/err")"
[ -z "$(find "$(dirname "$SIDE")" -name '.visual.*')" ] && pass "append --from: 임시 파일을 남기지 않는다" || fail "append --from 임시 파일이 남았다"

write_bans
cp "$BF" "$T/bans.before"
vc "$H" -- append --from "$T/no-such.md" "$CAND"
[ "$RC" = 2 ] && cmp -s "$BF" "$T/bans.before" && pass "append --from: 풀리지 않는 문서는 종료 2 이고 목록은 그대로다" || fail "append --from 없는 문서 = ${RC}"
for args in 1 2 4; do
  case "$args" in
    1) vc "$H" -- append --from ;;
    2) vc "$H" -- append --from "$DOC" ;;
    4) vc "$H" -- append --from "$DOC" "$CAND" "$CAND" ;;
  esac
  [ "$RC" = 2 ] && grep -q '^사용법' "$T/err" && cmp -s "$BF" "$T/bans.before" \
    && pass "append --from: 인자 ${args}개는 사용법 오류" || fail "append --from 인자 ${args}개 = ${RC}"
done

write_bans
vc "$H" -- append 'tick | 마크업 | 글 속 `code` 장식 | `[a-z]+`'
[ "$RC" = 0 ] && grep -qxF 'tick | 마크업 | 글 속 `code` 장식 | `[a-z]+`' "$BF" \
  && pass "append: 설명과 패턴 안의 백틱은 남는다" || fail "append 백틱 = ${RC} $(cat "$BF")"
vc "$H" -- append '- `tick-two` | 마크업 | 글 속 `code` 장식 | `[a-z]+` — 3회 home'
[ "$RC" = 0 ] && grep -qxF 'tick-two | 마크업 | 글 속 `code` 장식 | `[a-z]+`' "$BF" \
  && pass "append: 후보 줄은 id 의 백틱 한 쌍만 떼인다" || fail "append 후보 백틱 = ${RC} $(cat "$BF")"
clear_doc_state

# --- snapshot -----------------------------------------------------------------
R="$T/repo"
mkdir -p "$R/docs/pipeline-run"
(cd "$R" && git init -q)
RUN=20261012-0badc0de
MAN="$R/docs/pipeline-run/${RUN}.md"
REC="$R/docs/pipeline-run/${RUN}.interview.md"
cat > "$REC" <<'EOF'
# 인터뷰 기록

## 시각 방향

방향 문면.

### 모델값

```
screen-generate = opus
polish = fable
```

### 금지 목록

```
pill-button | 마크업 | 알약 버튼 | border-radius[[:space:]]*:[^;}]*9999px
cream-background | 판단 | [표현] 크림 바탕 | -
```

## 다른 절

```
### 모델값
가짜
```
EOF
cp "$REC" "$R/docs/pipeline-run/other.interview.md"
write_manifest() { # <rel path> <sha>
  printf '%s\n' '# 매니페스트' '' '## 인가' '' "- \`사전 인가\` | 인터뷰 기록=$1 | sha256=$2" > "$MAN"
}
snap() {
  RC=0
  env -u CC_PIPELINE_RUN_ID PATH="$T/bin:$PATH" XDG_CONFIG_HOME="$T/none/config" \
    CC_PIPELINE_MANIFEST="$MAN" CC_PIPELINE_RUN_ID="$RUN" bash "$CONFIG" snapshot "$@" > "$T/out" 2> "$T/err" || RC=$?
}
SHA=$(shasum -a 256 "$REC" | awk '{print $1}')
write_manifest "docs/pipeline-run/${RUN}.interview.md" "$SHA"
snap
cat > "$T/snap.want" <<'EOF'
### 모델값
screen-generate = opus
polish = fable
### 금지 목록
pill-button | 마크업 | 알약 버튼 | border-radius[[:space:]]*:[^;}]*9999px
cream-background | 판단 | [표현] 크림 바탕 | -
EOF
[ "$RC" = 0 ] && cmp -s "$T/out" "$T/snap.want" && pass "snapshot: 해시가 맞으면 두 하위 블록 사본" || fail "snapshot 일치 = ${RC} $(cat "$T/out")"
snap --part bans
[ "$RC" = 0 ] && [ "$(head -n 1 "$T/out")" = 'pill-button | 마크업 | 알약 버튼 | border-radius[[:space:]]*:[^;}]*9999px' ] \
  && pass "snapshot --part bans 는 금지 목록만" || fail "snapshot --part bans = $(cat "$T/out")"
grep -qxF 'cream-background | 판단 | [표현] 크림 바탕 | -' "$T/out" \
  && pass "snapshot --part bans 는 성격 표시를 그대로 낸다" || fail "snapshot --part bans 의 표시 = $(cat "$T/out")"
write_manifest "docs/pipeline-run/${RUN}.interview.md" "$(printf '%064d' 0)"
snap
[ "$RC" = 1 ] && grep -q '^시각 설정 사본 불일치 — 기록의 sha256' "$T/out" && pass "snapshot: 해시 불일치" || fail "snapshot 해시 불일치 = ${RC} $(cat "$T/out")"
printf '%s\n' '# 매니페스트' '' '## 인가' > "$MAN"
snap
[ "$RC" = 1 ] && grep -q '사전 인가 행이 없다' "$T/out" && pass "snapshot: 행 없음" || fail "snapshot 행 없음 = ${RC} $(cat "$T/out")"
write_manifest "docs/pipeline-run/other.interview.md" "$SHA"
snap
[ "$RC" = 1 ] && grep -q '경로 관례의 기록과 다른 파일' "$T/out" && pass "snapshot: 다른 파일을 가리키는 행은 해시가 맞아도 불일치" || fail "snapshot 다른 파일 = ${RC} $(cat "$T/out")"
printf '%s\n' '# 인터뷰 기록' '' '## 다른 절' > "$REC"
write_manifest "docs/pipeline-run/${RUN}.interview.md" "$(shasum -a 256 "$REC" | awk '{print $1}')"
snap
[ "$RC" = 1 ] && grep -q '## 시각 방향 절이 없다' "$T/out" && pass "snapshot: 절 없음" || fail "snapshot 절 없음 = ${RC} $(cat "$T/out")"

# --- references ---------------------------------------------------------------
RP=$(cd "$R" && pwd -P)
mkdir -p "$R/docs/visual" "$R/src"
printf 'one' > "$R/docs/visual/feature.ref-1.png"
printf 'five' > "$R/docs/visual/feature.ref-5.webp"
printf 'card' > "$R/src/card.tsx"
ONE=$(shasum -a 256 "$R/docs/visual/feature.ref-1.png" | awk '{print $1}')
ZERO=$(printf '%064d' 0)
GOOD_REFS="- 1 | 이미지 | docs/visual/feature.ref-1.png | sha256=${ONE} | https://example.com/a | b
  가져올 점: 카드 간격
  제외할 점: 없음
- 2 | 소스 | src/card.tsx | sha256=- | src/card.tsx
  가져올 점: 카드 구조
  제외할 점: 따로 정하지 않음
- 3 | 이미지 없음 | - | sha256=- | https://example.com/c
  가져올 점: 색
  제외할 점: 배경"
# ref_record <reference value> [block body] — the run's record with that
# `**레퍼런스**` value and, when a second argument is given, a `### 레퍼런스`
# block; the manifest row follows its hash.
ref_record() {
  {
    printf '%s\n' '# 인터뷰 기록' '' '## 시각 방향' '**브랜드**: 없음' "**레퍼런스**: $1" '' \
      '### 모델값' '```' 'polish = fable' '```' '### 금지 목록' '```' 'cream | 판단 | 크림 바탕 | -' '```'
    if [ $# -ge 2 ]; then printf '%s\n' '### 레퍼런스' '```'; [ -z "$2" ] || printf '%s\n' "$2"; printf '%s\n' '```'; fi
    printf '%s\n' '' '## 로스터' '없음'
  } > "$REC"
  write_manifest "docs/pipeline-run/${RUN}.interview.md" "$(shasum -a 256 "$REC" | awk '{print $1}')"
}
refs_check() { vc "$T/none" -- refs-check "$REC" --base "$R"; }

ref_record 'example.com 두 곳' "$GOOD_REFS"
snap --part refs
cat > "$T/refs.want" <<EOF
- 1 | 이미지 | 사용 | ${RP}/docs/visual/feature.ref-1.png | https://example.com/a | b
  가져올 점: 카드 간격
  제외할 점: 없음
- 2 | 소스 | 사용 | ${RP}/src/card.tsx | src/card.tsx
  가져올 점: 카드 구조
  제외할 점: 따로 정하지 않음
- 3 | 이미지 없음 | 글로만(이미지 없음) | - | https://example.com/c
  가져올 점: 색
  제외할 점: 배경
EOF
[ "$RC" = 0 ] && cmp -s "$T/out" "$T/refs.want" && pass "snapshot --part refs: 이미지·소스·이미지 없음" || fail "snapshot --part refs = ${RC} $(cat "$T/out" "$T/err")"
refs_check
[ "$RC" = 0 ] && [ ! -s "$T/out" ] && [ ! -s "$T/err" ] && pass "refs-check: 맞는 블록은 말없이 통과" || fail "refs-check 통과 = ${RC} $(cat "$T/out" "$T/err")"
snap
printf '%s\n' '### 모델값' 'polish = fable' '### 금지 목록' 'cream | 판단 | 크림 바탕 | -' > "$T/snap.want"
[ "$RC" = 0 ] && cmp -s "$T/out" "$T/snap.want" && pass "snapshot: 레퍼런스 블록이 있어도 인자 없는 출력은 두 블록 그대로" || fail "레퍼런스 있는 snapshot = ${RC} $(cat "$T/out")"

ref_record 'example.com' "- 4 | 이미지 | docs/visual/feature.ref-4.png | sha256=${ONE} | https://example.com/d
  가져올 점: 가
  제외할 점: 나
- 5 | 이미지 | docs/visual/feature.ref-5.webp | sha256=${ZERO} | https://example.com/e
  가져올 점: 가
  제외할 점: 나
- 6 | 소스 | src/gone.tsx | sha256=- | src/gone.tsx
  가져올 점: 가
  제외할 점: 나"
snap --part refs
[ "$RC" = 0 ] && grep -qF -- '- 4 | 이미지 | 글로만(파일 없음) | ' "$T/out" && grep -qF -- '- 5 | 이미지 | 글로만(sha256 다름) | ' "$T/out" \
  && grep -qF -- '- 6 | 소스 | 글로만(파일 없음) | ' "$T/out" && pass "snapshot --part refs: 파일 문제는 종료 0 과 글로만 상태" || fail "refs 파일 문제 = ${RC} $(cat "$T/out")"
refs_check
[ "$RC" = 1 ] && grep -qF '항목 4: 이미지 파일이 없다' "$T/err" && grep -qF '항목 5: 이미지의 sha256 이 기록과 다르다' "$T/err" \
  && grep -qF '항목 6: 소스 파일이 없다' "$T/err" && pass "refs-check: 파일 없음과 sha256 다름을 항목 번호로 댄다" || fail "refs-check 파일 문제 = ${RC} $(cat "$T/err")"

ref_record 'example.com'
snap --part refs
[ "$RC" = 0 ] && [ "$(cat "$T/out")" = '없음' ] && pass "snapshot --part refs: 블록이 없으면 없음" || fail "refs 블록 없음 = ${RC} $(cat "$T/out")"
refs_check
[ "$RC" = 1 ] && grep -qF '하위 블록이 없다' "$T/err" && pass "refs-check: 값이 있는데 블록이 없으면 위반" || fail "refs-check 블록 없음 = ${RC} $(cat "$T/err")"
ref_record '없음 — 사람이 정하지 않음'
refs_check
[ "$RC" = 0 ] && pass "refs-check: 값이 없음이면 블록이 없어도 통과" || fail "refs-check 없음 = ${RC} $(cat "$T/err")"

# bad_refs <case> <block body> <reason> — outside the form: a snapshot mismatch
# and a refs-check violation, with the same reason
bad_refs() {
  local snap_ok=0
  ref_record 'example.com' "$2"
  snap --part refs
  [ "$RC" = 1 ] && grep -q '^시각 설정 사본 불일치 — ' "$T/out" && grep -qF -- "$3" "$T/out" && snap_ok=1
  refs_check
  if [ "$snap_ok" = 1 ] && [ "$RC" = 1 ] && grep -qF -- "$3" "$T/err"; then
    pass "틀린 꼴: $1"
  else
    fail "틀린 꼴: $1 = ${RC} $(cat "$T/out" "$T/err")"
  fi
}
points='
  가져올 점: 가
  제외할 점: 나'
img() { printf '%s' "- $1 | 이미지 | $2 | sha256=$3 | https://example.com/a${points}"; }
good_path=docs/visual/feature.ref-1.png
bad_refs "빈 블록" '' '비었다'
bad_refs "번호가 0" "$(img 0 docs/visual/feature.ref-0.png "$ONE")" '양의 정수가 아니다'
bad_refs "번호 겹침" "$(img 1 "$good_path" "$ONE")
$(img 1 "$good_path" "$ONE")" '겹친다'
bad_refs "경로 번호가 항목과 다름" "$(img 2 "$good_path" "$ONE")" '꼴이 아니다'
bad_refs "이미지 자리 밖" "$(img 1 src/feature.ref-1.png "$ONE")" '꼴이 아니다'
bad_refs "모르는 확장자" "$(img 1 docs/visual/feature.ref-1.gif "$ONE")" '꼴이 아니다'
bad_refs "이미지 경로의 .." "$(img 1 docs/visual/../x.ref-1.png "$ONE")" '.. 를 담는다'
bad_refs "대문자 sha256" "$(img 1 "$good_path" "$(printf '%064d' 0 | tr 0 A)")" '16진수가 아니다'
bad_refs "이미지의 sha256=-" "$(img 1 "$good_path" -)" '16진수가 아니다'
bad_refs "소스의 절대 경로" "- 1 | 소스 | /etc/hosts | sha256=- | a${points}" '상대 경로가 아니거나'
bad_refs "소스의 .." "- 1 | 소스 | ../a.tsx | sha256=- | a${points}" '상대 경로가 아니거나'
bad_refs "소스의 sha256" "- 1 | 소스 | src/card.tsx | sha256=${ONE} | a${points}" 'sha256 이 - 가 아니다'
bad_refs "이미지 없음의 경로" "- 1 | 이미지 없음 | src/card.tsx | sha256=- | a${points}" '이미지 없음인데'
bad_refs "모르는 종류" "- 1 | 영상 | - | sha256=- | a${points}" '종류를 모른다'
bad_refs "빈 원본" "- 1 | 이미지 없음 | - | sha256=- | ${points}" '원본이 비었다'
bad_refs "모자란 칸" "- 1 | 이미지 없음 | - | sha256=-${points}" '칸이 모자란다'
blank=' '
bad_refs "빈 가져올 점" "- 1 | 이미지 없음 | - | sha256=- | a
  가져올 점:${blank}
  제외할 점: 나" '값이 비었다'
bad_refs "순서가 바뀐 두 줄" "- 1 | 이미지 없음 | - | sha256=- | a
  제외할 점: 나
  가져올 점: 가" '제자리에 없다'
bad_refs "모자란 줄" "- 1 | 이미지 없음 | - | sha256=- | a
  가져올 점: 가" '줄이 모자란다'
bad_refs "남는 줄" "- 1 | 이미지 없음 | - | sha256=- | a${points}
덧붙인 말" '항목의 첫 줄이 아니다'
ref_record 'example.com' "$GOOD_REFS"
vc "$T/none" -- refs-check "$REC"
[ "$RC" = 2 ] && pass "refs-check: --base 없는 호출은 사용 오류" || fail "refs-check --base 없음 = ${RC}"
vc "$T/none" -- refs-check "$T/no-record.md" --base "$R"
[ "$RC" = 2 ] && pass "refs-check: 읽을 수 없는 기록은 종료 2" || fail "refs-check 기록 없음 = ${RC}"

echo
echo "passed=${passed} failures=${failures}"
[ "$failures" = 0 ] || exit 1
