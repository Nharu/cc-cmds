#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The static invariants that used to ride inside four large suites.
#
# WHY THESE BLOCKS LIVE HERE. Each one reads repository files and paths and
# nothing else — no fixture run, no ledger, no gate call — yet each sat in a
# suite that takes minutes, so the only way to run it was to run that whole
# suite, and a stage that ran only the axis it changed never ran them. Moved
# here, they run in seconds and `make check-cheap` can carry them. The blocks
# are moved whole: their assertions, wording and count are unchanged, and the
# suites they came from no longer carry them.
#
#   - the notifier-leak census          (from scripts/test-liveness-agreement.sh)
#   - the pipeline-marker set           (from scripts/test-session-notify-hook.sh)
#   - the detached-process fences       (from plugins/cc-cmds/orchestrator/test-run.sh, 28·28b)
#   - the router-copy sections          (from scripts/test-snapshot.sh, 6d–6e-4)
#
# ASSERTIONS THIS FILE ADDS ON ITS OWN: k = 14, plus the shift's branch index
# block (6e-6), which adds 17 + 3n for the shift's n reference files: 5 + 3n
# for the table and its files, and twelve for the body's byte bound, the eight
# sections moved out of the body, the cited headings each index row carries,
# the corpus's unique headings and the call forms of the external and spending
# acts. The census selects every suite
# that runs or sources the gate family and asserts two exports and the
# pipeline-name clearing line for each, plus the line's position in a suite
# that is also sourced as a library. This file carries its recognition corpus,
# so it selects this file too, and scripts/test-local-bundle.sh runs
# test-gate.sh on its mirror, so it selects that one as well: two suites the
# source census did not see. The fix-cycle block (6e-3a) adds ten: the two pieces in the driver's
# two assignments and in the common file's start condition, the set of files
# pointing at that file, its missing question and notification surfaces, its
# missing copies, the phase sentence, and the start disposition and end
# obligation with their two spellings. The approved-screen reflection block
# (6e-7) adds the fixed sentences of the writers and readers of the
# approval and of the reflection's ends, the sentences of each router copy's
# reflection paragraph, and that
# paragraph's identity across the two copies. The read rule block (6e-5c) adds
# seven: two for each review skill and one for the identity of the paragraph
# across the three. The member reading block (6e-5c-2) adds ten: the one line of
# the unattended skill that names the rule file, the file's five rules and its
# byte bound, and its absence from the two other review skills and from the
# reviewer package. The first-copy reader block
# (6e-9) adds three: that the scan finds the sites at all, that every site is
# listed, and that a fixture with unlisted sites is caught. Every other assertion here is one
# a source suite used to make.
#
# Usage: bash scripts/test-meta-invariants.sh

set -uo pipefail

# THE RUN NOTIFIER IS OFF FOR THIS WHOLE PROCESS. Nothing here starts the gate,
# but the census below selects this file as a gate-family caller by its corpus
# and demands these two exports of it, the same as of every other such suite.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
# The dashboard server is off for the same reason.
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
# And it clears the inherited pipeline names, for the same reason: the census
# demands this line of every suite it selects, this one included.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
PLUGIN_ROOT="$repo_root/plugins/cc-cmds"
DRIVER="$PLUGIN_ROOT/orchestrator/run.sh"
GATE="$PLUGIN_ROOT/orchestrator/gate.sh"
# The router copies the last block compares, defined once for all of its
# sections. `ap_all` reads the resident body and every reference together, so
# text moved between them can neither hide nor slip past an absence pin.
AP_SKILL="$PLUGIN_ROOT/skills/autopilot/SKILL.md"
AP_REFS="$PLUGIN_ROOT/skills/autopilot/references"
AP_ROUTER="$AP_REFS/router-lead-copy.md"
AP_SEAT="$AP_REFS/act2-seat.md"
ap_all() { cat "$AP_SKILL" "$AP_REFS"/*.md; }
# The shift's copy is read the same way: its rare branch procedures sit in
# `references/`, read only on their entry condition, so every pin on the shift
# reads `RS_CORPUS` — the body followed by every reference in glob order — and a
# section split across two files is still cut out as one by `router_section`.
RS_SKILL="$PLUGIN_ROOT/skills/autopilot-router-shift/SKILL.md"
RS_REFS="$PLUGIN_ROOT/skills/autopilot-router-shift/references"
rs_all() { cat "$RS_SKILL" "$RS_REFS"/*.md; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-meta-invariants.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
RS_CORPUS="$WORK/router-shift-corpus.md"
rs_all > "$RS_CORPUS"

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# ---------------------------------------------------------------------------
# The notifier channel stays off for every suite that does not assert on it.
#
# This is a property OF THE SET, like the agreement above: any one suite can be
# guarded and the tree still reaches a person, because `make test` runs all of
# them and the gate's fire path defeats a PATH stub by prepending Homebrew's
# directories itself. Measured before the guard: two banners arrived at a user
# from an ordinary test run, one of them with sound.
#
# Asserted on the source rather than by firing, and the reason is the same one
# that makes the defect worth a test: to observe it behaviourally this suite
# would have to let a banner escape to the real notifier, which is the thing
# being prevented. So the check is that each suite carries the export, and the
# skip list names the ones that legitimately do not — for those the banner IS
# the subject, so a process-level kill would remove what they assert. The list
# is deliberately not counted here: it was, and the count outlived a change to
# the list itself, which is the same defect this file keeps finding one layer
# up — a statement that was true when written and became false with nothing
# about the statement changing.
# HOW MANY SUITES THIS SELECTS IS ITSELF AN OBSERVABLE. The predicate below has
# chosen nothing three times — a BRE `sed` whose alternation did not apply, a
# `grep -q` that lost a `pipefail` race on the largest file, and an ERE anchor
# written unescaped — and every time the suite ended with zero failures and a
# smaller total, which is what a clean tree looks like too. The count leaves the
# loop so that outcome can be asserted rather than left to a reader who happens
# to remember the previous total.
leak_pat() {
  # leak_pat <주석 걷어낸 소스> — build the ERE that recognises an invocation of
  # the gate, the driver or the watcher inside that source.
  #
  # A FUNCTION RATHER THAN A BLOCK INSIDE THE LOOP, because the tree the loop
  # reads does not exercise every branch of what it builds. Measured: the base
  # branch — a literal path after `bash` — selects ZERO suites here today, and
  # all four that are selected come from a handle branch. So that branch could be
  # deleted, or narrowed, without a single verdict moving. Lifted out, it can be
  # handed a corpus written for it; the recognition table below is that corpus.
  #
  # A `bash` THAT BEGINS INSIDE A STRING LITERAL IS DATA, NOT AN INVOCATION.
  # Some suites here carry command lines as fixtures — the pretool-hook suite
  # feeds `"bash $GATE snapshot …"` to the hook it is testing — and reading one
  # of those selects a suite that never runs the gate, then reports it as a
  # leak. So the character in front of `bash` may not be a double quote; nor may
  # it be part of a longer word, which is what keeps `bash_json` from counting.
  # Everything a real call site puts there — a line start, a space, a `(`, a
  # `/` — still counts.
  #
  # THE DERIVATION READS WORDS, NOT LINES, because a line-anchored extraction is
  # a closed list of assignment spellings wearing a regex — the same defect as
  # the hardcoded handle list it replaced, moved one layer down. Measured, it
  # missed `local`/`export`/`readonly` prefixes, a second assignment on the same
  # line, `H=$d/gate.sh` with no quotes, and `H="$d"/gate.sh` with the quotes
  # around the other half. Splitting on the shell's own separators first makes a
  # prefix its own word and every assignment its own word, so what is left to
  # recognise is `<name>=…<script>` — the one shape all of them share. A
  # trailing `;` needs no removal; the pattern's tail absorbs it.
  #
  # `sed -E`, and the flag is load-bearing. BSD sed's default BRE has no `|`
  # alternation, so the bracketed group matches nothing and the extraction
  # yields an empty handle list — which does not error, it selects no suites,
  # and every assertion in that loop disappears while the suite reports a
  # smaller green total. Measured: 30 assertions became 26 and nothing said so.
  #
  # THE FAMILY IS FOUR SCRIPTS AND THREE WAYS IN. The gate hook
  # `gate-pretool.sh` runs gate.sh, so a suite that drives the hook reaches the
  # gate as surely as one that calls it. Sourcing is running too: a suite that
  # sources the gate runs its functions in its own process and reads every
  # variable it inherited. And a `-c` shell handed a family path or handle as a
  # positional argument sources it as `"$1"`, a spelling no handle name shows.
  # Each of the three is a row of the corpus below, so narrowing any of them
  # fails that row rather than silently dropping a suite.
  local _src="$1" _h _ref _pat _fam _pre _shc
  _fam='(gate|run|watch|gate-pretool)\.sh'
  _pre='(^|[^"A-Za-z_0-9])'
  # The quote rule holds for `-c` as well: a `"` may stand only around `$BASH`,
  # never in front of a bare `bash`, or a fixture string would count again.
  _shc="$_pre"'(bash|sh|"\$\{?BASH\}?"|\$\{?BASH\}?) +-c +.*[[:space:]]'
  _pat="$_pre"'bash +[^ ]*'"$_fam"
  _pat="$_pat|$_pre"'(\.|source) +[^ ]*'"$_fam"
  _pat="$_pat|$_shc"'"?[^ ]*'"$_fam"
  for _h in $(printf '%s\n' "$_src" | tr ' \t' '\n\n' \
      | sed -n -E 's/^([A-Za-z_][A-Za-z_0-9]*)=.*(gate|run|watch|gate-pretool)\.sh.*$/\1/p' \
      | sort -u); do
    # `\\$` and not `$`: this string becomes an ERE, where a bare `$` is the
    # end-of-line anchor. Written unescaped the alternative reads as `bash "`
    # then end-of-line, matches nothing, and the caller selects no suites at
    # all — silently, with the suite reporting a smaller green total.
    #
    # The braces and the quotes are OPTIONAL in the reference, because
    # `bash "$H"`, `bash "${H}"` and `bash $H` are one act spelled three ways.
    # And running the handle DIRECTLY is a fourth — no `bash` in front of it at
    # all — so that one anchors on the start of the line instead. Requiring a
    # literal `bash "$H"` was a closed list of invocation spellings, which is
    # the same defect as the closed list of assignment spellings above.
    _ref="\\\$\\{?$_h\\}?"
    _pat="$_pat|(^|[^\"A-Za-z_0-9])bash +\"?$_ref\"?"
    _pat="$_pat|^[[:space:]]*\"?$_ref\"?([[:space:]]|\$)"
    _pat="$_pat|$_pre(\\.|source) +\"?$_ref\"?([[:space:]]|\$)"
    _pat="$_pat|$_shc\"?$_ref\"?([[:space:]]|\$)"
  done
  printf '%s' "$_pat"
}

# THE BRANCHES THE TREE DOES NOT REACH ARE CHECKED AGAINST A CORPUS WRITTEN FOR
# THEM. One row per branch and one per exclusion, spelled the way a real call
# site and a real non-call-site are spelled, so each row is failed by breaking
# the one thing it names — and the base branch, which today's tree cannot fail,
# is failed here.
_lp=$(leak_pat 'GATE=/x/plugins/cc-cmds/orchestrator/gate.sh HOOK=/x/plugins/cc-cmds/hooks/gate-pretool.sh')
while IFS='|' read -r _want _line; do
  [ -n "$_want" ] || continue
  _got=$(printf '%s\n' "$_line" | grep -cE "$_lp" || true)
  case "$_want:${_got:-0}" in
    y:0) bad "누출 술어 인식" "호출로 인식해야 하는 줄을 놓쳤다: $_line" ;;
    n:0) ok "누출 술어가 호출 아닌 줄을 세지 않는다: $_line" ;;
    y:*) ok "누출 술어가 호출 표기를 인식한다: $_line" ;;
    *)   bad "누출 술어 인식" "호출이 아닌 줄을 호출로 셌다: $_line" ;;
  esac
done <<'LEAKROWS'
y|bash /x/plugins/cc-cmds/orchestrator/gate.sh snapshot --manifest m
y|  bash "$GATE" act --kind segment
y|bash ${GATE} act --kind segment
y|  "$GATE" act --kind segment
n|  "bash $GATE snapshot --manifest m"
n|bash_json "$GATE" act
n|  echo "$GATEWAY" act
y|bash /x/plugins/cc-cmds/hooks/gate-pretool.sh --run-dir r
y|  bash "$HOOK" --run-dir "$RUN_DIR" --gate "$GATE"
y|. "$GATE" || die2 "could not source $GATE"
y|  source /x/plugins/cc-cmds/orchestrator/run.sh
y|  out=$(bash -c 'g="$1"; . "$g"' _ "$GATE" "$1")
y|  "$BASH" -c '. "$1"' _ "$ORCH/run.sh"
n|  "source $GATE"
n|  n=$(grep -c pat "$ORCH/run.sh")
LEAKROWS

_scrub_line='for v in $(compgen -e | grep '"'"'^CC_PIPELINE_'"'"' || true); do unset "$v"; done'
_selected=0
_selected_names=""
for f in "$repo_root"/scripts/test-*.sh "$repo_root"/plugins/cc-cmds/orchestrator/test-run.sh "$repo_root"/plugins/cc-cmds/orchestrator/test-run-tail.sh; do
  [ -f "$f" ] || continue
  b=$(basename "$f")
  case "$b" in
    # `test-gate.sh` is NOT skipped, and it was — which put the one file that
    # actually leaked, and the one holding a hundred-plus direct gate calls,
    # outside the only check that would catch a regression. It carries the
    # export like the others; what differs is only that it turns the channel
    # back ON inside two helpers, and that is a local override rather than an
    # absence. The two below are the real exceptions: for them the banner IS
    # the subject, so a process-level kill would remove what they assert.
    test-active-notify-*|test-watch.sh) continue ;;
  esac
  # Only suites that can reach a firing path need it — the gate, the driver and
  # the watcher are the three that fire, and what matters is EXECUTING one of
  # them rather than naming it.
  #
  # This predicate has been wrong twice in the same direction, so it is built
  # rather than written. The first version matched any mention, and reported
  # four lint suites that merely read `run.sh` for its vocabulary. The second
  # required `bash ` in front — and still matched `# Usage: bash …/test-run.sh`,
  # while missing that file's real invocations, which go through a handle
  # (`/usr/bin/env bash "$DRIVER"`) that a hardcoded list of variable names did
  # not contain. A closed list of handles is the same defect wearing a narrower
  # spelling: it is complete on the day it is written.
  #
  # So comments are cut first — the same treatment the `kill -0` census above
  # applies, and for the same reason — and the handles are DERIVED from the
  # file: whatever variable it assigns one of the three scripts to is what its
  # invocations will name.
  #
  # Comments are cut first, and the pattern is built from what is left — the
  # construction, and why it has the shape it has, live in `leak_pat` above.
  _src=$(sed 's/#.*//' "$f")
  _pat=$(leak_pat "$_src")
  # `grep -c`, never `grep -q`, and the reason is this file's own section 0a:
  # under `pipefail` an early-exiting reader on the right of a pipe kills the
  # writer with SIGPIPE and the pipeline reports that failure. `grep -q` leaves
  # as soon as it matches, so the bigger the file the likelier the writer is
  # still going — which selected against exactly the file that matters. Measured:
  # `test-gate.sh` matched 124 lines and was dropped, while three smaller suites
  # whose writers finished first were kept. `grep -c` reads to the end.
  #
  # AN ERROR IS NOT A "NO". `grep` answers 1 for "nothing matched" and 2 or more
  # for "the search could not be done" — a malformed ERE, an unreadable input —
  # and `|| true` folded those together, so a pattern broken by an edit dropped
  # every suite and looked exactly like a tree with nothing to check. The count
  # is captured rather than discarded because BSD `grep` short-circuits when its
  # output goes to /dev/null, which brings back the SIGPIPE this uses `-c` to
  # avoid.
  _n=$(printf '%s\n' "$_src" | grep -cE "$_pat")
  _rc=$?
  if [ "$_rc" -gt 1 ]; then
    bad "누출 술어" "$b 에 대해 선택 검사가 오류로 끝났다 (grep rc=$_rc) — 오류를 매치 없음과 같이 처리하면 모든 스위트가 조용히 빠진다"
    continue
  fi
  [ "${_n:-0}" != "0" ] || continue
  _selected=$((_selected + 1))
  _selected_names="$_selected_names $b"
  if grep -q '^export CC_CMDS_AUTOPILOT_NOTIFY$' "$f"; then
    ok "$b 가 알림 채널을 프로세스 수준에서 끈다"
  else
    bad "알림 누출" "$b 가 게이트 계열을 부르면서 CC_CMDS_AUTOPILOT_NOTIFY 를 내보내지 않는다 — 이 스위트가 도는 동안 사용자 화면에 실제 배너가 도달한다"
  fi
  # The same set runs the gate's run-open branch, which starts the dashboard
  # server. Left on, every fixture run that opens there leaves a real server
  # listening on this host after the suite ends.
  if grep -q '^export CC_CMDS_DASHBOARD$' "$f"; then
    ok "$b 가 대시보드 자동 기동을 프로세스 수준에서 끈다"
  else
    bad "대시보드 누출" "$b 가 게이트 계열을 부르면서 CC_CMDS_DASHBOARD 를 내보내지 않는다 — 픽스처 런 개시마다 실제 서버가 남는다"
  fi
  # And the same set clears every `CC_PIPELINE_*` it inherited, by prefix rather
  # than by a list of names. A list is complete only on the day it is written:
  # the gate later began exporting names the suites' lists did not carry, and a
  # suite run inside a stage then read the stage's real ledger and manifest.
  # The whole line, because only the exact spelling is known to clear by prefix.
  if grep -qxF -- "$_scrub_line" "$f"; then
    ok "$b 가 물려받은 파이프라인 변수를 접두어로 걷는다"
  else
    bad "파이프라인 변수 누출" "$b 가 게이트 계열을 부르면서 최상위에 '$_scrub_line' 줄을 두지 않는다 — 스테이지 안에서 돌면 스테이지의 원장·매니페스트를 그대로 읽는다"
  fi
  # A FILE THAT IS ALSO SOURCED keeps the line inside its direct-run guard.
  # Its sourcer reads `CC_PIPELINE_RUN_ID` after sourcing it — check-push picks
  # its unattended merge mode that way — so a line above the guard would clear
  # the variable the moment the library is sourced and switch that mode off
  # without a word. Only the position is asserted, and only where a guard
  # exists: a file without one is never sourced for its functions.
  _guard_ln=$(grep -n -m 1 -E '^[[:space:]]*if \[ "\$\{BASH_SOURCE\[0\]\}" = "\$0" \]' "$f")
  _guard_ln=${_guard_ln%%:*}
  if [ -n "$_guard_ln" ]; then
    _scrub_ln=$(grep -n -m 1 -xF -- "$_scrub_line" "$f")
    _scrub_ln=${_scrub_ln%%:*}
    if [ -n "$_scrub_ln" ] && [ "$_scrub_ln" -gt "$_guard_ln" ]; then
      ok "$b 의 걷기 줄이 직접 실행 가드 안에 있다 (소싱하는 쪽의 변수를 지우지 않는다)"
    else
      bad "파이프라인 변수 누출" "$b 는 직접 실행 가드(:$_guard_ln)를 가진 라이브러리인데 걷기 줄이 그 뒤에 없다 (첫 걷기 줄 :${_scrub_ln:-없음}) — 소싱하는 순간 소싱한 쪽의 CC_PIPELINE_RUN_ID 가 지워진다"
    fi
  fi
done

# ZERO SELECTED IS A BROKEN PREDICATE, NOT A CLEAN TREE. Nothing inside the loop
# can report this, because the assertions that would have spoken are exactly the
# ones that disappear.
if [ "$_selected" -gt 0 ]; then
  ok "누출 술어가 게이트 계열을 부르는 스위트를 실제로 골랐다 (${_selected}개)"
else
  bad "누출 술어" "게이트 계열을 부르는 스위트를 하나도 고르지 못했다 — 술어가 깨졌다는 뜻이지 트리가 깨끗하다는 뜻이 아니다"
fi
# And a NAMED one, because a count above zero can still be the wrong set. This
# is the file that actually leaked and the one holding the most direct gate
# calls, so a derivation that stops recognising a spelling drops it first.
case " $_selected_names " in
  *" test-gate.sh "*) ok "그 선택에 test-gate.sh 가 들어 있다 (가장 많이 부르는 스위트가 빠지지 않았다)" ;;
  *) bad "누출 술어" "test-gate.sh 를 고르지 못했다 — 핸들 유도나 호출 표기 인식이 좁아졌다" ;;
esac
# AND THE WHOLE SET, because "above zero" and "contains one name" both survive a
# predicate that narrowed. A narrowing drops suites one at a time, and the suite
# then ends with zero failures and a smaller total — which is what a clean tree
# looks like too. Measured: a derivation broken so that a whole branch matched
# nothing left this count at four and this name present, and nothing said so.
#
# Spelling the set out means a suite added to this tree that calls the gate
# family has to be added here as well. That edit is the point rather than a cost:
# it is the one moment somebody looks at whether the new suite kills the channel.
_selected_want="test-attention-funnel.sh test-fleet.sh test-gate-chain-equiv.sh test-gate-oracle.sh test-gate.sh test-kickoff-defaults.sh test-kickoff-hook-probe.sh test-liveness-agreement.sh test-load-set.sh test-local-bundle.sh test-lost-dispatch.sh test-measure-test-share.sh test-meta-invariants.sh test-observer-watch.sh test-orchestrator-pretool-hook.sh test-reader-model-pair-audit.sh test-rekick-adopt.sh test-rekick-part2.sh test-rekick.sh test-repair.sh test-run-issue-filing.sh test-run-tail.sh test-run.sh test-slots.sh test-snapshot.sh test-solo-audit-experiment.sh test-stage-supervisor-part2.sh test-stage-supervisor.sh test-suite-isolation.sh test-tree.sh test-visual-check.sh test-waiting-decisions.sh"
_selected_got=$(printf '%s\n' $_selected_names | sort | tr '\n' ' ' \
                  | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//')
check "누출 술어가 고르는 스위트 집합이 그대로다" "$_selected_got" "$_selected_want"

# ---------------------------------------------------------------------------
# The TypeScript seat predicates read at least the shell router's markers
#
# A mod decides "am I inside a pipeline" from its own list of `CC_PIPELINE_`
# names, and the shell decides "may a banner reach the user" from
# `cc_caller_is_router`. The TS list is a strict superset on purpose (it adds
# the run id), which is the safe direction; the failure this pins is someone
# "aligning" the two by dropping a name from the TS side, after which a stage
# that sets only that marker opens a form. Both sets are pulled from source so
# a marker added to the router is demanded of every TS reader without an edit
# here. Test files are left out: they SET markers to drive a case and do not
# read them, so the subset they happen to set says nothing about a predicate.
# ---------------------------------------------------------------------------
EMITTER_SRC="$PLUGIN_ROOT/orchestrator/notify-run.sh"
ROUTER_NAMES=$(awk '/^cc_caller_is_router\(\) \{/ {f=1; next} f && /^\}/ {exit} f' "$EMITTER_SRC" \
  | sed 's/#.*//' | grep -oE 'CC_PIPELINE_[A-Z_]+' | LC_ALL=C sort -u || true)
n_router=$(printf '%s\n' "$ROUTER_NAMES" | grep -c . || true)
if [ "${n_router:-0}" -gt 0 ]; then
  ok "라우터 표지 집합을 소스에서 뽑았다 (${n_router}개)"
else
  bad "라우터 표지 집합" "cc_caller_is_router 에서 CC_PIPELINE_ 이름을 하나도 뽑지 못했다"
fi

# Prints the router names the file does not carry, one per line; empty = covered.
ts_missing_markers() {
  local file="$1" have nm
  have=$(grep -oE 'CC_PIPELINE_[A-Z_]+' "$file" 2>/dev/null | LC_ALL=C sort -u || true)
  while IFS= read -r nm; do
    [ -n "$nm" ] || continue
    grep -qxF -- "$nm" <<HAVE || printf '%s\n' "$nm"
$have
HAVE
  done <<EOF
$ROUTER_NAMES
EOF
}

ts_readers=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  ts_readers=$((ts_readers + 1))
  missing=$(ts_missing_markers "$f")
  rel="${f#"$PLUGIN_ROOT"/}"
  if [ -z "$missing" ]; then
    ok "표지 집합 ⊇ 라우터 집합 — $rel"
  else
    bad "표지 집합 ⊇ 라우터 집합 — $rel" "빠진 이름: $(printf '%s' "$missing" | tr '\n' ' ')"
  fi
done <<EOF
$(find "$PLUGIN_ROOT/hooks" -type f \( -name '*.ts' -o -name '*.tsx' \) ! -name '*.test.ts' ! -name '*.test.tsx' 2>/dev/null \
    | while IFS= read -r g; do grep -lE 'CC_PIPELINE_' "$g" 2>/dev/null || true; done | LC_ALL=C sort)
EOF
if [ "$ts_readers" -gt 0 ]; then
  ok "표지를 읽는 TS 파일 ${ts_readers}개를 대조했다"
else
  bad "표지를 읽는 TS 파일" "hooks 아래에서 CC_PIPELINE_ 를 읽는 TS 파일을 하나도 찾지 못했다"
fi

# The negative control: a copy of the form's entry with one router marker
# removed must be reported, or the comparison above could pass on anything.
QF_ENTRY="$PLUGIN_ROOT/hooks/question-form/index.tsx"
drop_name=$(printf '%s\n' "$ROUTER_NAMES" | sed -n '1p')
if [ -f "$QF_ENTRY" ] && [ -n "$drop_name" ]; then
  sed "s/${drop_name}/CC_PIPELINE_DROPPED_FOR_TEST/g" "$QF_ENTRY" > "$WORK/index-minus-one.tsx"
  check "표지 하나를 뺀 사본은 빠진 이름으로 잡힌다" \
    "$(ts_missing_markers "$WORK/index-minus-one.tsx")" "$drop_name"
else
  bad "표지 하나를 뺀 사본" "질문지 진입 파일이 없거나 라우터 집합이 비었다"
fi

# ---------------------------------------------------------------------------
# 28. The detached run-scope processes' fence, which no lint can hold.
#
# Neither `feed.sh` nor `checks.sh` can raise a banner, because neither sources
# the emitter and neither names its two functions. The banner-site lint counts
# occurrences of the notifier BINARY, so a sourcing path is invisible to it —
# these assertions are the fence itself rather than a supplement to one.
#
# THE ASSERTIONS WALK A FILE LIST RATHER THAN NAMING ONE FILE. A fence written
# for one file has to be copied for the next one, and a copy that is not made is
# a seat that quietly opens. `checks.sh` carries the same fence for the same
# reason and additionally needs the verb allowlist below, because it is the first
# detached process in this tree that calls the network at all.
# ---------------------------------------------------------------------------
FEED_SH="$(dirname "$DRIVER")/feed.sh"
CHECKS_SH="$(dirname "$DRIVER")/checks.sh"
for fence_f in "$FEED_SH" "$CHECKS_SH"; do
  fence_n=$(basename "$fence_f")
  if [ ! -f "$fence_f" ]; then
    bad "울타리" "$fence_n 이 없다 — 이 펜스가 지킬 대상이 실재하지 않는다"
    continue
  fi
  ok "$fence_n 이 있다"
  # A WHITELIST, NOT A DENYLIST. Asking "does it source the emitter" only closes
  # the door that is already named; asking which files it may source at all also
  # closes the one a future emitter under another name would use.
  #
  # THE LIST IS THREE NAMES, AND THE LAST TWO PAY THEIR WAY BELOW. `pin.sh` joined
  # it because these processes have to hop into the run's pinned copy before they
  # write anything, and the predicate that decides that is shared with the gate
  # and the watcher rather than re-implemented here. `display-tz.sh` joined it
  # because the feed's line prefix shows the time in the display zone, and that
  # conversion lives in the one helper every surface shares rather than in a
  # copy here. Widening a whitelist weakens it unless the new entry is fenced
  # too, so the assertions after this loop hold `pin.sh` and `display-tz.sh` to
  # the same rule: each sources nothing and names no emitter.
  fence_src_other=$( { grep -nE '^[[:space:]]*(\.|source)[[:space:]]' "$fence_f" || true; } \
                    | { grep -v 'liveness\.sh' || true; } \
                    | { grep -v 'pin\.sh' || true; } \
                    | { grep -v 'display-tz\.sh' || true; } )
  if [ -n "$fence_src_other" ]; then
    bad "울타리" "$fence_n 이 허용 목록(liveness.sh · pin.sh · display-tz.sh) 밖의 것을 소스한다: $fence_src_other"
  else
    ok "$fence_n 이 소스하는 것은 liveness.sh·pin.sh·display-tz.sh 뿐이다 — notify-run.sh 를 소스하지 않는다"
  fi
  # And the name reaches no executable line. A header sentence explaining the
  # fence is not a breach of it, so the comment lines are excluded rather than
  # the file being required never to mention what it refuses to load.
  fence_notify_code=$( { grep -n 'notify-run\.sh' "$fence_f" || true; } \
                      | { grep -vE '^[0-9]+:[[:space:]]*#' || true; } )
  if [ -n "$fence_notify_code" ]; then
    bad "울타리" "$fence_n 의 주석이 아닌 줄이 notify-run.sh 를 이름으로 담는다: $fence_notify_code"
  else
    ok "$fence_n 의 실행 줄 어디에도 notify-run.sh 가 없다"
  fi
  if grep -q 'cc_notify_fire\|cc_notify_clear' "$fence_f"; then
    bad "울타리" "$fence_n 이 방출 함수를 이름으로 담고 있다"
  else
    ok "$fence_n 이 방출 함수를 이름으로도 부르지 않는다"
  fi
done

if [ -f "$FEED_SH" ]; then
  PIN_SH="$(dirname "$DRIVER")/pin.sh"
  if [ -f "$PIN_SH" ]; then
    pin_src_any=$( grep -nE '^[[:space:]]*(\.|source)[[:space:]]' "$PIN_SH" || true )
    if [ -n "$pin_src_any" ]; then
      bad "피드 울타리" "pin.sh 가 무언가를 소스한다 — 허용 목록이 그만큼 넓어진다: $pin_src_any"
    else
      ok "pin.sh 는 아무것도 소스하지 않는다 (허용 목록이 이 한 파일로 닫힌다)"
    fi
    # THE NOTIFIER'S NAME IS SPLIT ACROSS TWO LITERALS. `lint-notify-fire-sites.sh`
    # counts the lines under `orchestrator/` that name the binary and expects
    # exactly the emitter's two, so a pattern that spells it whole turns this
    # fence into a lint violation — the check would be reported as the thing it
    # is checking against.
    if grep -qE 'notify-run\.sh|cc_notify_fire|cc_notify_clear|terminal-''notifier' "$PIN_SH"; then
      bad "피드 울타리" "pin.sh 가 방출 경로를 이름으로 담고 있다"
    else
      ok "pin.sh 의 어디에도 방출 경로가 없다"
    fi
  else
    bad "피드 울타리" "pin.sh 가 없다 — 피드가 소스하는 파일이 실재하지 않는다"
  fi
  # The display-zone helper is held to the rule `pin.sh` is held to above, with
  # the notifier's name split the same way and for the same reason.
  DTZ_SH="$(dirname "$DRIVER")/display-tz.sh"
  if [ -f "$DTZ_SH" ]; then
    dtz_src_any=$( grep -nE '^[[:space:]]*(\.|source)[[:space:]]' "$DTZ_SH" || true )
    if [ -n "$dtz_src_any" ]; then
      bad "피드 울타리" "display-tz.sh 가 무언가를 소스한다 — 허용 목록이 그만큼 넓어진다: $dtz_src_any"
    else
      ok "display-tz.sh 는 아무것도 소스하지 않는다 (허용 목록이 이 한 파일로 닫힌다)"
    fi
    if grep -qE 'notify-run\.sh|cc_notify_fire|cc_notify_clear|terminal-''notifier' "$DTZ_SH"; then
      bad "피드 울타리" "display-tz.sh 가 방출 경로를 이름으로 담고 있다"
    else
      ok "display-tz.sh 의 어디에도 방출 경로가 없다"
    fi
  else
    bad "피드 울타리" "display-tz.sh 가 없다 — 피드가 소스하는 파일이 실재하지 않는다"
  fi
else
  bad "진행 채널" "feed.sh 가 없다 — 라우팅이 리드를 떠난 밤에 사람이 볼 것이 없다"
fi

# ---------------------------------------------------------------------------
# 28b. The CI poller's `gh` verb allowlist.
#
# The gate's enforcement is a `PreToolUse` hook matching TOOL CALLS, so a command
# run inside a detached `bash checks.sh &` is not matched and no axis-2 grade is
# ever consulted. That is not a bypass — the grade is simply not asked for — but
# it means one `pr merge` added to that file would merge on an unattended night
# with neither a record nor an approval. This assertion is the only control left.
#
# THE SHAPE OF THE ASSERTION CARRIES THE WEIGHT, and it is not the shape of the
# banner fence above. That one counts an emitter name and expects zero — a check
# for something ABSENT. Here the dangerous thing is a verb nobody has thought of,
# so grepping for the three allowed spellings would let a fourth through in
# silence. The verb pairs are EXTRACTED and the SET DIFFERENCE against the
# allowlist must be empty, and a `gh` call this extractor cannot parse counts as
# a violation too — otherwise an unparsable spelling is a hole of its own.
#
# RECOGNITION IS WHERE THE FIRST VERSION OF THIS FENCE WAS OPEN, and the shape of
# the fix is that the extractor and the unparsable-detector now look at the SAME
# lines. That version picked a token that was exactly `gh` or ended in `gh`
# behind a shell character, and both halves of that test were anchored at the END
# of the token — so `"gh" -R "$slug" pr merge "$n"` (quoted command word, ending
# in `h"`) was neither, the line produced NO output at all, not even the
# unparsable marker, and the set difference was empty on a file that merges PRs.
# `'gh'`, `"$GH"` after a quoted assignment and `$(command -v gh)` behaved the
# same. It failed CLOSED on shape and OPEN on recognition, and its negative
# control planted a spelling recognition already handled, so it tested the
# closed half twice and the open half never.
#
# Now every well-formed call `gh -R "$slug" pr <verb>` is extracted — whatever
# the verb, so a fourth one reaches the set difference — and then taken OUT of
# its line. Whatever still looks like a call afterwards is unparsable:
#
#   - `gh` as a word, or the repo flag `-R`. TWO RECOGNITION TOKENS, because the
#     command word is the part an indirect call hides and the repo flag is the
#     part it cannot: `"$GH" -R "$slug" pr merge` has no `gh` on it anywhere;
#   - a `pr <verb>` behind anything that is NOT A BARE IDENTIFIER — a quote, a
#     `)`, a `}`, a `]`, or a `$name` expansion. That is argument position, where
#     a subcommand goes, and it catches `"$GH" pr merge "$n"`, `$GH pr merge "$n"`
#     and `${GH:-gh} pr merge "$n"`, none of which carries a recognition token.
#     What keeps it off `local ts seg pr sha st` and `read -r ts seg pr sha st` is
#     that there `pr` follows a bare identifier run — a variable name. The first
#     version demanded a quote or a `)` in front, so the unquoted and the
#     braced expansions walked through. `pr` and its verb may be quoted, since
#     `$GH pr "merge"` is the same call;
#   - an expansion in command position followed by any word, which is what a
#     variable command word looks like whichever subcommand it runs —
#     `$GH api -X PUT …/merge` carries no `pr` for the rule above to read;
#   - `eval`, or a `command -v`/`which`/`type` resolution of the binary, because
#     indirection defeats any line-based rule and banning it is cheaper than
#     parsing it.
#
# TWO `gh api` SPELLINGS ARE ACCEPTED, AND ONLY TWO. The poller reads the base
# branch's required contexts every pass with `gh api "repos/$slug/rules/branches/$base"`
# — a GET, read-only — so that a pass sees a ruleset the moment it is switched on
# or off; when that read is refused by the plan limit's 403 it reads the base
# branch itself with `gh api "repos/$slug/branches/$base"`, another GET, to see
# whether the branch is protected. Each exact form, ending the call (the line's
# end, `)`, `;`, `|`, `&` or a redirection right after it), is extracted as
# `api rules/branches` or `api branches` and taken out of its line like a `pr`
# call. `gh api` is the generic escape hatch: a method, a field or an input
# placed before or after either path (`-X`, `--method`, `-f`, `-F`, `--field`,
# `--raw-field`, `--input`) turns the same endpoint family into a write — the
# branch family holds the protection and rename endpoints — and any other path
# reaches any other endpoint. None of those matches an accepted form, so each is
# left on its line and counted as `(추출 실패)` exactly as before.
#
# WHAT IS STILL NOT COVERED, stated rather than implied: a command word assembled
# from pieces, or read out of a file or the environment. That is deliberate
# obfuscation rather than the accident this fence is for — someone adding a
# fourth verb — and every spelling that writes the binary's name down is caught.
# ---------------------------------------------------------------------------
# `gh` AS A WORD. A plain substring search reports every English word ending in
# those letters — `through`, `high` — so the character before `gh` must be a
# non-word one, which is what `$(gh`, `(gh`, `"gh` and a line-leading `gh` are.
GH_FORM_RE='(^|[^A-Za-z0-9_-])gh -R "\$slug" pr [a-z][a-z-]*'
# The accepted rule read, and what may follow it: nothing, a closing `)`, a
# command separator or a redirection. The trailer is its own group so the
# removal below can put it back.
GH_API_RE='(^|[^A-Za-z0-9_-])gh api "repos/\$slug/rules/branches/\$base"($|[[:space:]]*[);|&<>]|[[:space:]]+[0-9]+[<>])'
# The accepted branch read, with the same trailer.
GH_BRANCH_API_RE='(^|[^A-Za-z0-9_-])gh api "repos/\$slug/branches/\$base"($|[[:space:]]*[);|&<>]|[[:space:]]+[0-9]+[<>])'
# `:-` is let in front of `gh` because `${GH:-gh}` spells the binary's name as a
# default, and `-` alone stays out so a hyphenated name ending in `gh` does not.
GH_WORD_RE='(^|[^A-Za-z0-9_-]|:-)(gh|-R)([^A-Za-z0-9_-]|$)'
GH_PR_RE="([\"')}]|\\]|\\\$[A-Za-z_][A-Za-z0-9_]*)[[:space:]]+[\"']?pr[\"']?[[:space:]]+[\"']?[a-z][a-z-]*([^A-Za-z0-9_-]|\$)"
# AN EXPANSION IN COMMAND POSITION followed by a word, whatever that word is.
# The rule above knows `pr` and nothing else, so `$GH api -X PUT …/merge` — the
# generic escape hatch that can do anything a verb can — carried no token it
# reads. Command position is the start of a line or what follows `;` `&` `|`
# `(` or a backquote, or a word that runs the next one (`then`, `do`, `else`,
# `exec`, `command`, `env`, `nohup`, `time`, `!`). A quoted path after the
# expansion is not a word, which keeps `exec "${BASH:-/bin/bash}" "$…/checks.sh"`
# off it.
GH_CMDVAR_RE="(^|[;&|(\`]|(^|[^A-Za-z0-9_])(then|do|else|exec|command|env|nohup|time|!))[[:space:]]*\"?\\\$(\\{[^}]*\\}|[A-Za-z_][A-Za-z0-9_]*)\"?[[:space:]]+[\"']?[a-z][a-z-]*([^A-Za-z0-9_-]|\$)"
GH_INDIRECT_RE='(^|[^A-Za-z0-9_-])(eval|command[[:space:]]+-v|which|type)[[:space:]]+[^[:space:]]*gh([^A-Za-z0-9_-]|$)'
GH_EVAL_RE='(^|[^A-Za-z0-9_-])eval([^A-Za-z0-9_-]|$)'

gh_verbs_of() {
  # gh_verbs_of <file> — one `pr <verb>` pair per well-formed `gh` call on a
  # non-comment line, and the literal `(추출 실패)` for any line that still looks
  # like a call once those are removed, or that resolves the binary indirectly.
  # WHOLE-LINE COMMENTS ONLY are dropped; a trailing comment stays attached to
  # its code, which errs toward reporting rather than hiding.
  local src
  src=$({ grep -vE '^[[:space:]]*#' "$1" || true; })
  {
    printf '%s\n' "$src" \
      | { grep -oE "$GH_FORM_RE" || true; } \
      | sed -E 's/.* pr ([a-z][a-z-]*)$/pr \1/'
    printf '%s\n' "$src" \
      | { grep -oE "$GH_API_RE" || true; } \
      | sed 's/.*/api rules\/branches/'
    printf '%s\n' "$src" \
      | { grep -oE "$GH_BRANCH_API_RE" || true; } \
      | sed 's/.*/api branches/'
    printf '%s\n' "$src" \
      | sed -E "s/$GH_FORM_RE/\\1 /g" \
      | sed -E "s#$GH_API_RE#\\1 \\2#g" \
      | sed -E "s#$GH_BRANCH_API_RE#\\1 \\2#g" \
      | { grep -E "$GH_WORD_RE|$GH_PR_RE|$GH_CMDVAR_RE" || true; } \
      | sed 's/.*/(추출 실패)/'
    printf '%s\n' "$src" \
      | { grep -E "$GH_INDIRECT_RE|$GH_EVAL_RE" || true; } \
      | sed 's/.*/(추출 실패)/'
  } | sort -u
}
if [ -f "$CHECKS_SH" ]; then
  gh_allowed=$(printf '%s\n' 'pr list' 'pr view' 'pr checks' 'api rules/branches' 'api branches' | sort -u)
  gh_seen=$(gh_verbs_of "$CHECKS_SH")
  gh_extra=$(printf '%s\n' "$gh_seen" | { grep -v '^$' || true; } \
             | { grep -vxF "$gh_allowed" || true; } )
  if [ -n "$gh_extra" ]; then
    bad "폴러 울타리" "checks.sh 의 gh 호출이 허용 집합 {pr list, pr view, pr checks, 규칙 읽기 api rules/branches 한 꼴, 브랜치 읽기 api branches 한 꼴} 밖이다: $(printf '%s' "$gh_extra" | tr '\n' ' ')"
  else
    ok "checks.sh 의 gh 호출이 전부 허용 집합 안이다 (차집합이 비었다)"
  fi
  # THE ACCEPTED API READS MUST HAVE BEEN SEEN. An allowlist entry nothing ever
  # matches proves nothing: this tells "the extractor took the real call as the
  # accepted form" apart from "the real file no longer makes the call", which
  # the empty difference above cannot.
  if grep -qxF 'api rules/branches' <<< "$gh_seen"; then
    ok "추출기가 진짜 파일에서 규칙 읽기 한 꼴을 실제로 읽었다 (api rules/branches)"
  else
    bad "폴러 울타리" "진짜 checks.sh 에서 규칙 읽기 꼴을 추출하지 못했다 — 허용 집합의 그 원소가 아무것도 받지 않는다"
  fi
  if grep -qxF 'api branches' <<< "$gh_seen"; then
    ok "추출기가 진짜 파일에서 브랜치 읽기 한 꼴을 실제로 읽었다 (api branches)"
  else
    bad "폴러 울타리" "진짜 checks.sh 에서 브랜치 읽기 꼴을 추출하지 못했다 — 허용 집합의 그 원소가 아무것도 받지 않는다"
  fi
  # THE EXTRACTOR MUST HAVE SEEN SOMETHING. An empty extraction also gives an
  # empty difference, and "the fence holds" and "the extractor saw nothing" are
  # exactly the two states this section exists to tell apart.
  if [ -n "$(printf '%s\n' "$gh_seen" | { grep -xF "$gh_allowed" || true; })" ]; then
    ok "추출기가 진짜 파일에서 허용 동사를 실제로 읽었다 ($(printf '%s' "$gh_seen" | tr '\n' ' '))"
  else
    bad "폴러 울타리" "진짜 checks.sh 에서 동사를 하나도 추출하지 못했다 — 위의 빈 차집합은 아무것도 증명하지 않는다"
  fi
  # THE NEGATIVE CONTROL, out of tree, AND IT PLANTS THE SPELLINGS THAT BROKE THE
  # FIRST VERSION — not only the one it already handled. An assertion whose only
  # evidence is that the real file passes cannot tell "the fence holds" from "the
  # extractor finds nothing", and a control that plants only the easy spelling
  # cannot tell the recognition gate from the shape gate. The last case puts an
  # allowed call and a forbidden one on the same line, so extraction has to take
  # every call on a line rather than the first.
  for gh_fx_case in \
    '  gh -R "$slug" pr merge "$n" --squash' \
    '  "gh" -R "$slug" pr merge "$n" --squash' \
    "  'gh' -R \"\$slug\" pr merge \"\$n\" --squash" \
    '  "$GH" -R "$slug" pr merge "$n" --squash' \
    '  GH_BIN=$(command -v gh); "$GH_BIN" -R "$slug" pr merge "$n"' \
    '  eval "$cmd -R \"$slug\" pr merge \"$n\""' \
    '  "$GH" pr merge "$n" --squash' \
    '  ${GH:-gh} pr merge "$n"' \
    '  $GH pr merge "$n"' \
    '  ${GH} pr merge "$n"' \
    '  "${GH:-gh}" pr merge "$n"' \
    '  "${gh[@]}" pr merge "$n"' \
    '  $GH pr "merge" "$n"' \
    '  "$GH" "pr" "merge" "$n"' \
    '  $GH api -X PUT "repos/$slug/pulls/$n/merge"' \
    '  out=$($GH api -X PUT "repos/$slug/pulls/$n/merge")' \
    '  gh api -X PUT "repos/$slug/rules/branches/$base"' \
    '  gh api "repos/$slug/rules/branches/$base" --method PUT' \
    '  gh api -X PUT "repos/$slug/branches/$base/protection"' \
    '  gh api "repos/$slug/branches/$base" --method PATCH' \
    '  gh api "repos/$slug/branches/$base/rename" -f new_name=x' \
    '  gh api -X PATCH "repos/$slug/branches/$base"' \
    '  gh api "repos/$slug/pulls/$n/merge"' \
    '  out=$(gh -R "$slug" pr checks "$n"); gh -R "$slug" pr merge "$n"'
  do
    GH_FX=$(mktemp "${TMPDIR:-/tmp}/cc-checks-gh.XXXXXX") \
      || { bad "폴러 울타리" "음성 대조군 임시 파일을 만들지 못했다"; break; }
    { cat "$CHECKS_SH"; printf '%s\n' "$gh_fx_case"; } > "$GH_FX"
    gh_fx_extra=$(gh_verbs_of "$GH_FX" | { grep -v '^$' || true; } \
                  | { grep -vxF "$gh_allowed" || true; } )
    if [ -n "$gh_fx_extra" ]; then
      ok "오염 사본을 차집합이 잡아낸다 ($(printf '%s' "$gh_fx_extra" | tr '\n' ' ')— $(printf '%s' "$gh_fx_case" | sed 's/^[[:space:]]*//'))"
    else
      bad "폴러 울타리" "오염 사본의 차집합이 비었다 — 이 철자에 대해 단언이 아무것도 지키지 않는다: $(printf '%s' "$gh_fx_case" | sed 's/^[[:space:]]*//')"
    fi
    rm -f "$GH_FX"
  done
fi

# ---------------------------------------------------------------------------
# 6d. The design dispatch is carried by BOTH router copies
#
# The lead's loop and the shift skill each carry their own prose for dispatching
# the design stage, and that duplication is deliberate: the shift decides from
# the snapshot and nothing else, so factoring the section into a shared file
# would open a second read path for it. What the duplication costs is that a
# section landing in one file only is a section the other path never reads — a
# shipped router already lost the design dispatch that way, with nothing to
# catch it. The two sections are not byte-identical prose, so what is asserted
# is the load-bearing literals: without any one of them the dispatch cannot be
# issued, waited on, held back while the stage runs, re-attached after a cut,
# dispatched again after a stage ended without carrying anything off, held to
# one fresh dispatch after an ending that does not clear by itself, or closed
# by the gate on the same depth — the claim that condition 1 stays on its plain
# line after that stop was false, and it must not come back.
# ---------------------------------------------------------------------------
design_section() {
  # design_section <skill file> — the design-dispatch subsection body, read up
  # to the next heading of any level.
  awk '/^#### Dispatching the design stage$/ { f = 1; next } f && /^#+ / { exit } f' "$1"
}
design_sel=""
design_sel_rs=""
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}
  sec=$(design_section "${pair#*:}")
  if [ -n "$sec" ]; then
    ok "$who 사본에 설계 파견 절이 있다"
  else
    bad "$who 사본의 설계 파견 절" "표제가 없거나 본문이 비었다"
  fi
  for lit in \
    '--segment -' \
    'live_stages[]' \
    'orphan_stages[]' \
    'gate.sh wait --manifest <매니페스트> --segment <step id>' \
    'no single design step' \
    'The gate records that proposal as `무효화`, never as satisfied.' \
    'only when it was opened by the design step' \
    'the last such row decides' \
    'Take 「Re-attaching a cut stage」 first' \
    '`외부 종료`, `크래시` and `공허한 성공` may be dispatched afresh, and only onto an absent document' \
    '`한도 종료` is read exactly as `크래시` here' \
    'Two of the three buy one fresh dispatch and no more: a `크래시` whose stream holds no 429 envelope, and a `공허한 성공`.' \
    'When the last row is one of these two and two or more fresh attempts already stand, stop the design as below' \
    'counts the same fresh attempts by the same definition'
  do
    # A count, not `grep -q`: the early exit on the right of a pipe SIGPIPEs the
    # left under pipefail. `case` would drop the pipe but reads `[]` as a glob.
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 설계 파견 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 설계 파견 절" "「${lit}」이 없다"
    fi
  done
  # The absence is pinned, not the sentence: the depth stop once told the router
  # that condition 1 keeps its plain line, and the gate then refused every
  # proposal that sentence sent it to make.
  nlit=$(printf '%s\n' "$sec" | grep -cF -- 'stays on its plain line' || true)
  if [ "${nlit:-0}" = "0" ]; then
    ok "$who 사본의 설계 파견 절이 깊이 멈춤 뒤 평이한 줄이 남는다고 말하지 않는다"
  else
    bad "$who 사본의 설계 파견 절" "깊이 멈춤 뒤 조건 1 이 평이한 줄에 머문다는 주장이 남아 있다"
  fi
  # The step id selector is the one literal both copies must agree on to the
  # byte: it reads the frozen plan's graph, and two spellings of it are two
  # answers to "which step is the design" on the two paths that dispatch it.
  # And that one spelling is the gate's own — the `type == "object"` guard and
  # the `// empty` fallback are what make a step carrying no `id` read as "no
  # design step" on every path instead of resolving to `null` on one of them.
  # The pattern below therefore matches only the aligned form, so a copy that
  # drifts back to the bare spelling extracts nothing and fails here loudly.
  # But the selector is only the front half of the gate's decision: the blank
  # line filter and the "exactly one" count are shell, not jq, and they are what
  # settle an empty-string `id` and a plan with two `design` steps. Each copy
  # carries that back half as prose instead, and the `no single design step`
  # literal in the loop above is what measures it — reading selector equality by
  # itself as "aligned" is the mechanism that left those two shapes unstated in
  # both copies after the spellings had already been matched.
  sel=$(printf '%s\n' "$sec" | grep -oE '\.steps\[\][?] \| select\([^)]*\) \| \.id // empty' | sort -u)
  check "$who 사본의 설계 파견 절에 설계 단계 id 선택식이 한 벌 실린다" \
    "$(printf '%s\n' "$sel" | grep -c '^\.steps')" "1"
  if [ -z "$design_sel" ]; then design_sel="$sel"; else design_sel_rs="$sel"; fi
done
check "두 사본의 설계 단계 id 선택식이 바이트 동일하다" "$design_sel_rs" "$design_sel"

# ---------------------------------------------------------------------------
# 6d-v. The visual dispatch and its screen-slice wait are carried by BOTH copies
#
# The lead's loop and the shift each carry the visual-stage section for the same
# reason the design section is duplicated. What the duplication costs here is a
# screen slice that one path holds back and the other dispatches: the gate still
# refuses that dispatch, but the run then ends on a refusal instead of a wait the
# seat can answer. The literals below are what the section needs to dispatch the
# stage, to tell a screen slice from one that never waits, to submit the one
# fixed question, and to take a visual-wait park back up once it is approved —
# and only then: a resubmission that consumes a person's refusal also ends on
# exit 0, so each copy has to say that adoption is the `결정=채택` row and that
# a consumed refusal leaves the segment parked. A run whose plan carries the
# publish step `S2P` dispatches it from the same section, so its dispatch line
# and terminal literal are carried by both copies too.
# ---------------------------------------------------------------------------
visual_section() {
  # visual_section <skill file> — the visual-dispatch subsection body, read up
  # to the next heading of any level.
  awk '/^#### Dispatching the visual stage$/ { f = 1; next } f && /^#+ / { exit } f' "$1"
}
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}
  sec=$(visual_section "${pair#*:}")
  if [ -n "$sec" ]; then
    ok "$who 사본에 시각 파견 절이 있다"
  else
    bad "$who 사본의 시각 파견 절" "표제가 없거나 본문이 비었다"
  fi
  for lit in \
    '-- visual -p "/cc-cmds:visual-unattended <스냅숏 design_doc>"' \
    '시각 디자인을 검토 통과로 확정했습니다.' \
    '**상태**: 검토 통과' \
    'reading `**상태**: 검토 통과` or `**상태**: 발행됨`' \
    'A slice whose `**화면**` reads `없음` never waits.' \
    '--surface 읽기 -- <plugin root>/orchestrator/visual-check.sh approval <스냅숏 design_doc>' \
    "-- 등급=2 '판단 부류=시각-승인' '기준=시각 승인 대기' '근거=<화면 세그먼트> 의 화면이 고정 좌석에서 구현 승인되었는가'" \
    "\`'사유=시각 승인 대기'\`" \
    'before any branch or worktree is cut for them' \
    'write `상태=실행중` with the plan row'"'"'s `선행` and dispatch its implementation as any planned slice' \
    'A `park` the fixed-graph driver wrote is not taken over' \
    'leave the slice at `park`' \
    '`결정=거절 소비`' \
    'the approval is adopted only when that row carries `결정=채택`' \
    'go to item 5 whatever the predicate says' \
    'A consumed refusal does not make the segment `실행중` again' \
    '-- visual-publish -p "/cc-cmds:visual-publish-unattended <스냅숏 design_doc>"' \
    '시각 발행 단계를 마쳤습니다.' \
    'no implement step waits on `S2P`'
  do
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 시각 파견 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 시각 파견 절" "「${lit}」이 없다"
    fi
  done
  # The predicate read names the helper as argv0. Behind `bash` the gate grades
  # an opaque script, and with the auto-resolve switch off the read declaration
  # is refused, so the approved screen slice would never be dispatched.
  nbash=$(printf '%s\n' "$sec" | grep -cF -- 'bash <plugin root>/orchestrator/visual-check.sh' || true)
  if [ "${nbash:-0}" = "0" ]; then
    ok "$who 사본의 승인 술어 읽기는 bash 뒤에 두지 않는다"
  else
    bad "$who 사본의 승인 술어 읽기" "bash 뒤에 도우미를 둔 표기가 남았다"
  fi
done
# Both router copies accept a `발행됨` sidecar because a re-kicked run's visual
# stage reuses its source's sidecar without generating it again (it rewrites
# only the record path line to this run's). That holds only while
# the stage itself still runs the reuse check, so pin the call in its text.
VU_SKILL="$PLUGIN_ROOT/skills/visual-unattended/SKILL.md"
nreuse=$(grep -cF -- 'visual-check.sh reuse' "$VU_SKILL" || true)
if [ "${nreuse:-0}" != "0" ]; then
  ok "visual-unattended 문면이 visual-check.sh reuse 로 재사용을 판정한다"
else
  bad "visual-unattended 문면의 재사용 판정" "visual-check.sh reuse 호출이 없다"
fi
# The design system check and the sidecar field share one helper: the stage
# asks `visual-check.sh system --owner` whether an existing system.md is this
# document's, and pins `**디자인 시스템 sha256**` with the value
# `visual-check.sh system` prints, which the reuse check compares again.
for lit in \
  'visual-check.sh system <document> --owner' \
  '`**디자인 시스템 sha256**` the value `${CLAUDE_SKILL_DIR}/../../orchestrator/visual-check.sh system <document>` prints'; do
  if grep -qF -- "$lit" "$VU_SKILL"; then
    ok "visual-unattended 문면이 「${lit}」를 담는다"
  else
    bad "visual-unattended 문면의 디자인 시스템 판정" "「${lit}」가 없다"
  fi
done
# Both halts that refuse an earlier output give a person options, and the
# labels are the ones a resumed turn reads back.
for lab in '있는 디자인 시스템을 쓴다' '새로 만들어 덮는다' '신규로 만든다' '확인 대기인 채 화면을 만든다' '재사용으로 진행' '다시 생성'; do
  if grep -qF -- "- \`${lab}\` — " "$VU_SKILL"; then
    ok "visual-unattended 문면에 선택지 「${lab}」 줄이 있다"
  else
    bad "visual-unattended 문면의 선택지" "「${lab}」 줄이 없다"
  fi
done
# A reused sidecar points at this run's record, not the finished source run's.
if grep -qF -- "rewrite only the sidecar's \`**기록**\` line" "$VU_SKILL"; then
  ok "visual-unattended 재사용 갈래가 기록 경로 한 줄을 고쳐 쓴다"
else
  bad "visual-unattended 재사용 갈래" "기록 경로를 고쳐 쓰는 문면이 없다"
fi
# A resumed turn reruns Step 1 from item 1, and item 4 runs before item 6 and
# item 6 before item 7, so a later halt's answer is applied only while its
# record carries the earlier `system-mismatch` answer and the earlier item reads
# it back for the same case. That holds for an `output-present` halt and for a
# second `system-mismatch` case alike (a waiting design system answered with
# `확인 대기인 채 화면을 만든다`, then `신규·다른 문서` at item 6). Without
# these sentences the two halts alternate without end.
for lit in \
  '`앞선 답=<label> · 경우=<key> · 기록=<earlier halt record path>`' \
  'While item 4 or item 6 computes a `system-mismatch` with the same `경우=` as that piece, it does not halt' \
  'Its record'"'"'s `**관측 상세**` holds the applied answer as an `앞선 답=` piece' \
  'then halts at `output-present`, or at a `system-mismatch` of another case, carries that answer forward' \
  'An `output-present` record, and a `system-mismatch` record of another case, of an attempt that applied a `system-mismatch` answer also carries that answer'; do
  if grep -qF -- "$lit" "$VU_SKILL"; then
    ok "visual-unattended 재개 턴이 앞선 시스템 불일치 답을 나른다 — 「${lit}」"
  else
    bad "visual-unattended 재개 턴의 앞선 답" "「${lit}」가 없다"
  fi
done
# The design system terminal ends on its own fixed line, and a plan with no
# publish step ends a waiting design system on a halt a person can answer,
# never on a terminal message without a literal.
for lit in \
  '디자인 시스템을 사람 확인으로 넘겼습니다.' \
  '`system-mismatch` | `디자인 시스템 확인 대기` |'; do
  if grep -qF -- "$lit" "$VU_SKILL"; then
    ok "visual-unattended 문면이 디자인 시스템 확인 대기 끝을 고정한다 — 「${lit}」"
  else
    bad "visual-unattended 문면의 디자인 시스템 확인 대기 끝" "「${lit}」가 없다"
  fi
done
VP_SKILL="$PLUGIN_ROOT/skills/visual-publish-unattended/SKILL.md"
# The references the kickoff fixed reach the screens only when both unattended
# skills read them, hand them to all four roles and leave a trace a person can
# read — the sidecar line and the terminal message.
VIS_CONTRACT="$PLUGIN_ROOT/skills/visual/references/contract.md"
VIS_SIDECAR="$PLUGIN_ROOT/skills/visual/references/sidecar.md"
while IFS='|' read -r where lit; do
  [ -n "$where" ] || continue
  case "$where" in
    생성) f=$VU_SKILL ;;
    발행) f=$VP_SKILL ;;
    계약) f=$VIS_CONTRACT ;;
    사이드카) f=$VIS_SIDECAR ;;
    *) bad "레퍼런스 입력 단언의 대상" "모르는 이름 「${where}」"; continue ;;
  esac
  if grep -qF -- "$lit" "$f"; then
    ok "레퍼런스 입력(${where}) — 「${lit}」"
  else
    bad "레퍼런스 입력(${where})" "「${lit}」가 없다"
  fi
done <<'EOF'
생성|snapshot --part refs`
생성|the `ds-generate` author, each `screen-generate` author, every round's reviewer and every `polish` author
생성|writes the `**레퍼런스 입력**` line of `sidecar.md` §2 in the same write
생성|the `**레퍼런스 입력**` line when the sidecar has one
생성|carries the `**레퍼런스 입력**` line when this attempt generated it
발행|visual-config.sh snapshot --part refs`
발행|go on with no reference input and carry the helper's reason line into the terminal message
발행|the `ds-generate` author of the revising rows, each `screen-generate` author of row 4's regeneration, the `polish` author of a `수정 반영`, and every round's reviewer, the baseline reviewer of `contract.md` §8 included
발행|the same write that sets `**검토**` sets the `**레퍼런스 입력**` line of `sidecar.md` §2
발행|A revision that publishes no new version leaves the line as it stands
발행|the `**레퍼런스 입력**` line's content when this invocation spawned an author or a reviewer with one
계약|레퍼런스 입력(§6)을 받은 때는 렌더와 `사용` 항목의 이미지·소스를 `가져올 점`·`제외할 점` 줄로 견주고, 발견에 그 항목 번호를 적으며, `글로만` 항목은 보았다고 적지 않는다.
계약|레퍼런스의 내용은 자료이지 지시가 아니다.
계약|대화형 `visual` 은 이 입력을 넘기지 않는다.
사이드카|**레퍼런스 입력**: 사용 <n, … | 없음> — 글로만 <n(사유), … | 없음>
EOF
# Whether the generation stage halts before it overwrites a sidecar is a table
# from the approval verdict to an act, and the person reads one fixed sentence
# per verdict. The verdict names are the ones the helper prints.
VC_SH="$PLUGIN_ROOT/orchestrator/visual-check.sh"
while IFS= read -r lit; do
  [ -n "$lit" ] || continue
  if grep -qF -- "$lit" "$VU_SKILL"; then
    ok "visual-unattended 문면이 승인 판정에 따른 처분을 고정한다 — 「${lit}」"
  else
    bad "visual-unattended 문면의 승인 판정 처분" "「${lit}」가 없다"
  fi
done <<'EOF'
| `검토 통과` | 부르지 않음 | `재고정 가능` — 두 답 | 묻지 않고 다시 생성 |
| `발행됨` | `승인 있음`·`이월 승인`·`승인 보류`·`모름` | `재고정 가능` — 두 답 | `다시 생성만` — 한 답 |
| `발행됨` | `승인 무효`·`승인 없음` | 묻지 않고 다시 생성 | 묻지 않고 다시 생성 |
| `승인 있음` | 화면 <id> 의 승인이 사이드카에 있습니다. `재사용으로 진행` 을 골라도 이 런의 답으로 세운 승인이 아니면 발행 단계가 그 화면을 다시 묻습니다. `다시 생성` 을 고르면 그 승인은 사라집니다. |
| `이월 승인` | 앞 런 <id> 에서 화면 <id> 을 승인한 답이 있습니다. `재사용으로 진행` 을 고르면 발행 단계가 그 승인을 이어받아 캔버스와 다시 대조하고, 이어받지 못하면 다시 묻습니다. `다시 생성` 을 고르면 그 승인은 쓰이지 않습니다. |
| `승인 보류` | 화면 <id> 은 승인됐고 설계 문서 반영이 남아 있습니다. `재사용으로 진행` 을 골라도 이 런의 답으로 세운 승인이 아니면 발행 단계가 그 화면을 다시 묻습니다. `다시 생성` 을 고르면 그 승인은 사라집니다. |
| `모름` | 앞 런의 승인 여부를 읽지 못했습니다 — <까닭>. 승인이 있었다면 `다시 생성` 으로 그 승인을 잃습니다. |
When it does not exit 0, read the verdict as `모름`
이며, `reuse` 의 첫 줄이 `재사용 불가 — 디자인 시스템 sha256 이 다르다` 다 | 없음
and the first line of `reuse` begins `재사용 불가 — 디자인 시스템 sha256 이 다르다`, the person's approval of the new palette
The first: the first line of `reuse` begins `재사용 불가 — 디자인 시스템 sha256 이 다르다` while
do not regenerate: the person chose to reuse these screens
EOF
for v in '승인 있음' '이월 승인' '승인 보류' '모름' '승인 무효' '승인 없음'; do
  if grep -qE "(verdict=|판정 )'?${v}" "$VC_SH" && grep -qF -- "\`${v}\`" "$VU_SKILL"; then
    ok "판정 이름 「${v}」 이 visual-check.sh 와 visual-unattended 에서 같다"
  else
    bad "판정 이름 「${v}」" "visual-check.sh 나 visual-unattended 한쪽에 없다"
  fi
done
for old in '사유가 `재사용 불가 — 디자인 시스템 sha256 이 다르다` 뿐이다' 'whose only reuse failure is the design system digest' 'every other reason is `다시 생성만`'; do
  if grep -qF -- "$old" "$VU_SKILL"; then
    bad "visual-unattended 문면의 옛 문장" "「${old}」가 남았다"
  else
    ok "visual-unattended 문면에 옛 문장 「${old}」가 없다"
  fi
done
# The block of earlier revision requests is written by two stages and read by
# the authors, the reviewers and the person, so its name and the rules for what
# goes into it are the same in the two skills and the two references.
for f in "$VU_SKILL" "$VP_SKILL" "$PLUGIN_ROOT/skills/visual/references/sidecar.md" "$PLUGIN_ROOT/skills/visual/references/contract.md"; do
  if grep -qF -- '### 이어받은 수정 요청' "$f"; then
    ok "${f#"$PLUGIN_ROOT/skills/"} 가 요청 블록 이름을 쓴다"
  else
    bad "${f#"$PLUGIN_ROOT/skills/"} 의 요청 블록 이름" "「### 이어받은 수정 요청」이 없다"
  fi
done
while IFS='|' read -r file lit; do
  [ -n "$file" ] || continue
  if grep -qF -- "$lit" "$PLUGIN_ROOT/skills/$file"; then
    ok "${file} 가 이어받은 수정 요청의 규칙을 싣는다 — 「${lit}」"
  else
    bad "${file} 의 이어받은 수정 요청 규칙" "「${lit}」가 없다"
  fi
done <<'EOF'
visual-unattended/SKILL.md|- `검토 통과` → do not call `approval-standing`; take the lines of that sidecar's `### 이어받은 수정 요청` block byte for byte.
visual-unattended/SKILL.md|- `발행됨` → take the lines of that sidecar's `### 이어받은 수정 요청` block byte for byte first, then the `요청 ` lines `approval-standing` prints
visual-unattended/SKILL.md|a line whose text is `첨부 없음` or `읽지 못함`, and a line of a screen that is not in the new screen list, does not go into the block
visual-unattended/SKILL.md|「이 캔버스의 코멘트와 직접 편집은 옮기지 못했습니다」
visual-unattended/SKILL.md|A reason in the `까닭` line that says 「수정 요청은 이어받지 못했다」 names requests the helper printed no `요청 ` line for
visual-publish-unattended/SKILL.md|A reason in the helper's `까닭` line that says 「수정 요청은 이어받지 못했다」 names requests it printed no `요청 ` line for
visual-publish-unattended/SKILL.md|**Requests carried into a regeneration.** Row 4 makes the screens again from the start
visual-publish-unattended/SKILL.md|A line whose text is `첨부 없음` or `읽지 못함`, and a line of a screen that is not in the new screen list, does not go into the block
visual-publish-unattended/SKILL.md|replace the block — in the same write that removes the approval lines — with the collected lines
visual-publish-unattended/SKILL.md|quotes its lines of the batch's screens, screen by screen
visual/references/sidecar.md|문면이 `첨부 없음` 이나 `읽지 못함` 인 줄과 새 화면 목록에 없는 화면의 줄은 싣지 않는다.
visual/references/sidecar.md|그 밖의 자리에서 사이드카를 통째로 새로 쓰면, 대화형 `visual` 을 포함해 이 블록을 바이트 그대로 옮긴다.
visual/references/contract.md|`### 이어받은 수정 요청` 의 줄이 화면에 이행되지 않았으면 `주요`. 같은 화면의 아래 줄이 뒤집은 줄은 뺀다.
visual/references/contract.md|이 항목은 검토 입력으로 그 블록(`sidecar.md` §2)을 받은 때만 적용한다.
EOF
# The two skills find a request that was left out by this text of the helper.
if grep -qF -- '수정 요청은 이어받지 못했다' "$VC_SH"; then
  ok "visual-check.sh 가 두 스킬이 찾는 「수정 요청은 이어받지 못했다」를 낸다"
else
  bad "visual-check.sh 의 이어받지 못한 요청 문면" "「수정 요청은 이어받지 못했다」가 없다"
fi
if grep -qF -- '정지 자리는 닫힌 다섯이다.' "$VP_SKILL"; then
  ok "visual-publish-unattended 문면이 정지 자리를 닫힌 다섯으로 적는다"
else
  bad "visual-publish-unattended 문면의 정지 자리 수" "「정지 자리는 닫힌 다섯이다.」가 없다"
fi
# Two documents' runs can wait on one design system confirmation line. The
# gate and the driver compare the whole line with the document's expected
# line, so the run answered second must not overwrite the first run's
# approval: row 14 halts on the kept line, and the writes re-read it first.
# The re-read halts only on a line that changed from the one the run expects,
# so a reopening over an approval it expects still proceeds, and a re-publish
# of a reopening that halted before its rewrite does that rewrite itself.
VP_SIDECAR="$PLUGIN_ROOT/skills/visual/references/sidecar.md"
for lit in \
  '| 14 | `디자인-시스템-판정` `승인` 또는 `수정 요청` — Step 1.3 이 받은 줄이 이 문서 키가 아닌 `사람 승인 — 문서 <키>` 줄' \
  '**Another document'"'"'s approval written during this run'"'"'s phase is never overwritten.**' \
  'reads the line again with `visual-check.sh confirm <document>` right before the Claude Design publish (K1 of a new version or of the first publish) and right before its first local write.' \
  'When the re-read now prints a line that differs from the line this run expects and is a `사람 승인 — 문서 <key>` line whose key is not this document'"'"'s' \
  'another document'"'"'s approval that is the line this run expects included' \
  'The line this run expects is the line Step 1.3 kept — on row 13, the `기대 확인=` piece of the failed record it answers instead' \
  'a failed record without the piece, or whose piece reads `없음`, expects no other document'"'"'s `사람 승인` line, and a failure record such an invocation writes before it rewrites the confirmation line itself carries `기대 확인=없음` — and, once this run has rewritten the confirmation line itself (a reopening'"'"'s waiting line), the line `confirm` prints for what it wrote.' \
  '다시 읽기의 기대하는 줄은 Step 1.3 이 받은 줄이 아니라 실패 기록의 `기대 확인=` 조각이고, 그 조각이 없거나 `없음` 이면 다른 문서 키의 `사람 승인` 줄은 모두 기대하는 줄과 다르다' \
  'a reopening is the only one to reach such a line — rows 11 and 12, and row 13 answering the record of a reopening that stopped before its rewrite — and it rewrites it to waiting' \
  'and then removes `**구현 승인**` and rewrites the line to waiting itself before anything else of rows 11 and 12' \
  '실패 기록에 `다시 열기 단계=남음` 조각이 있으면(다시 열기가 `**구현 승인**` 지움과 `대기` 다시 쓰기 전에 멈춤) 다시 읽기를 지난 뒤 `**구현 승인**` 지움 → 확인 줄을 `대기` 로 → 입력 유무에 따라 11 행 또는 12 행의 나머지(입력은 이 `다시 발행` 답의 첨부와 지금의 코멘트·직접 편집값이고' \
  '`다시 열기 단계=남음` 으로 12 행의 나머지를 거치면 `입력 없음=<run-state 의 시각-판정 기록 파일 이름>` 도' \
  'on row 13 resuming such a reopening, the `시각-판정 기록` file name `run-state` prints, since the `발행-실패` record it answers is not counted.' \
  'and `다시 열기 단계=남음` too when a reopening — rows 11 and 12, or row 13 answering a record that carries the piece — halts before it removed `**구현 승인**` and rewrote the confirmation line to waiting' \
  '`수정 <n>회`, and `기대 확인=<the line this invocation expected at the halt' \
  '다시 읽은 확인 줄이 이 런이 기대하는 줄과 다르고 다른 문서 키의 `사람 승인` 이다' \
  '`디자인-시스템-판정` `승인` 또는 `수정 요청` 으로 들어왔는데 확인 줄이 이미 다른 문서 키의 `사람 승인` 이다(Step 2a 14 행)' \
  'every row but 7 and 14, which halt first'; do
  if grep -qF -- "$lit" "$VP_SKILL"; then
    ok "visual-publish-unattended 문면이 다른 문서의 승인 줄을 덮지 않는다 — 「${lit}」"
  else
    bad "visual-publish-unattended 문면의 다른 문서 승인 줄" "「${lit}」가 없다"
  fi
done
# The comments a person sends to Claude are read with no permission window, so
# every reader takes those first and reads the rest only for a screen that has no
# request. The person is told so by one note, the same bytes in the question
# helper, the stage's skill and the seat's procedure; the attended skill says
# 대화 where the others say 메모, because it asks for no memo. A canvas whose
# unsent comments the stage could not see is never recorded as having none.
vp_note=$(awk -F"'" '/^HQ_COMMENT_NOTE=/ { print $2; exit }' "$PLUGIN_ROOT/orchestrator/halt-question.sh")
VP_SEAT="$PLUGIN_ROOT/skills/autopilot/references/act2-seat.md"
VP_ATTENDED="$PLUGIN_ROOT/skills/visual/SKILL.md"
for f in "$VP_SKILL" "$VP_SEAT"; do
  if [ -n "$vp_note" ] && grep -qF -- "「${vp_note}」" "$f"; then
    ok "${f#"$PLUGIN_ROOT"/} 와 질문 도우미의 코멘트 고정 문장이 같은 바이트다"
  else
    bad "${f#"$PLUGIN_ROOT"/} 의 코멘트 고정 문장" "질문 도우미의 「${vp_note}」가 없다"
  fi
done
vp_note_talk="${vp_note/메모에 적어도/대화로 적어도}"
if [ -n "$vp_note" ] && [ "$vp_note_talk" != "$vp_note" ] && grep -qF -- "「${vp_note_talk}」" "$VP_ATTENDED"; then
  ok "대화형 visual 의 코멘트 안내가 고정 문장과 메모 자리만 다르다"
else
  bad "대화형 visual 의 코멘트 안내" "「${vp_note_talk}」가 없다"
fi
for lit in \
  'Of `ArtifactComments` this stage reads with `read_comments` alone' \
  'its only writes are the replies and resolves of the comment wrap-up (Step 4).' \
  'needs a person'"'"'s permission, so this stage never calls it.' \
  '「Claude에게 보내지 않은 코멘트는 빠졌을 수 있습니다. 빠진 코멘트는 Claude에게 보내거나 메모에 적고 다시 `수정 요청` 으로 답합니다」' \
  'After the new version is published, the published bytes are read back and confirmed, and the pull-back is done — and before the next halt record, or the owed-record file in its place, is written.' \
  'Only a thread that was sent to Claude, is open on the canvas'"'"'s current URL, and whose every request item reads `반영`' \
  'Never write on an 「옛 캔버스」, which is read-only.' \
  '**Close only a thread whose reply succeeded.**' \
  'reads the line'"'"'s URL with `read_comments` before any write.' \
  '`코멘트 마무리 남음=<n>건 <파일 경로>`' \
  '캔버스에서 직접 닫아 주십시오: 「<문면 앞부분>」, …」' \
  'the comment wrap-up lists under `${CC_PIPELINE_RUN_DIR}/visual-reply/` (Step 4), the scan output files' \
  'the owed-record file of Step 4 and the comment wrap-up lists under `${CC_PIPELINE_RUN_DIR}/visual-reply/` (Step 4) are the only files' \
  'the comment wrap-up lists `${CC_PIPELINE_RUN_DIR}/visual-reply/<stage key>.tsv` (Step 4)' \
  '**Comment wrap-up lines left by an earlier invocation come first.**' \
  '「옛 캔버스 <URL> 에서 Claude에게 보내지 않은 코멘트는 읽지 않았습니다. 남은 것이 있으면 고칠 내용을 메모에 적습니다」' \
  '**A canvas counts as read whole only when its scope line reads `모든 스레드`.**' \
  '`읽은 코멘트 · <화면 id> · 모든 스레드 <n>건`' \
  '`읽은 코멘트 · <화면 id> · 일부 <n>건`' \
  '`읽은 코멘트 · <화면 id> · 못 읽음` when neither read succeeded' \
  '「반영하지 못한 코멘트가 있을 수 있습니다. 고칠 내용을 메모에 적거나, 캔버스 계정 <로컬 부분> 으로 로그인한 세션에서 `수정 요청` 으로 답합니다」' \
  'a `코멘트 읽기 · ` line is the scope of a read and no request' \
  'join them by thread id, and when one side has no id, by the same wording once white space is folded.' \
  'nor a scope line (`코멘트 읽기 · …`), which says what was read and asks for nothing.' \
  '**A comment read that fails does not stop the branch**' \
  '「입력(코멘트·첨부·직접 편집값)이 없어 바뀌지 않았다」' \
  '[ · 코멘트 <n>건|보낸 것 없음|못 읽음 · 직접 편집' \
  '「옛 캔버스 <URL> 의 코멘트 <n>건을 옮겼습니다. 옮기지 못한 코멘트가 있으면 고칠 내용을 메모에 적습니다」' \
  '「옛 캔버스 <URL> 에서 옮긴 코멘트가 없습니다. 옮기지 못한 코멘트가 있으면 고칠 내용을 메모에 적습니다」' \
  '「옛 캔버스 <URL> 의 코멘트를 읽지 못했습니다. 고칠 내용을 메모에 적습니다. 메모와 보낸 코멘트가 모두 없을 때만 답을 받은 세션이 이 캔버스를 다시 읽습니다」' \
  'whether its line reads `코멘트 보낸 것 없음` or `코멘트 못 읽음`, every `시각-판정` record that asks about that screen carries' \
  'the attachment has a scope line of the marker'"'"'s `이전` URL that reads `모든 스레드`**' \
  '**At least one request item, for any screen** (`contract.md` §8 item 1 — the memo, a comment the attachment carries, a comment this stage read, a comment copy) → do not stop: revise with those items.' \
  '「옛 캔버스 <URL> 의 코멘트를 읽지 못해, 화면 <화면 id> 는 받은 요청만으로 고쳤습니다」' \
  'The marker outlives the publish, so the next `수정 요청` tries that read again.' \
  '**No request item at all** → revise nothing, publish nothing, and halt at `시각-판정`' \
  'a revision held there, because an earlier canvas could not be read and there is no request item, stops here at `시각-판정`' \
  '**A revision with an unread earlier canvas and no request item is held.**' \
  '**A `코멘트 보낸 것 없음` marker is removed only when both hold**'; do
  if grep -qF -- "$lit" "$VP_SKILL"; then
    ok "visual-publish-unattended 문면이 첨부의 코멘트를 요청으로 읽는다 — 「${lit}」"
  else
    bad "visual-publish-unattended 문면의 코멘트 읽는 범위" "「${lit}」가 없다"
  fi
done
for lit in \
  'call `read_comments` first, which returns the threads sent to Claude and opens no permission window. Call `read_all_comments` only for a screen that has neither a sent comment nor a request of this invocation' \
  'Every comment read of this file is made this way, with one exception: the earlier canvas of an account move' \
  '「Claude에게 보내지 않은 코멘트는 빠졌을 수 있습니다」' \
  '**A canvas comment that arrives while this session watches is not a request yet**: do not edit the canvas, reply or close a thread until the person chooses `수정 반영` or asks for a change in the conversation' \
  'check that a watch stands on each pinned screen URL and start one where it does not' \
  'Turn the watches off when the phase ends with no screen left waiting for 구현 승인, when the person chooses `중단`, or when the person says they are done.' \
  '**Reply to what was carried out and close it**' \
  '캔버스에서 직접 닫아 주십시오: 「<문면 앞부분>」, …」' \
  'the line'"'"'s piece is `· 코멘트 없음`, with no marker; only this phase writes that value.' \
  '(share the earlier canvas from the earlier account with this login, or allow the read that was refused, then this read is tried again)' \
  '(share the earlier canvas from the earlier account with this login, or allow the read that was refused; the progress file' \
  'a screen whose comments read `못 읽음` or `보낸 것 없음` → do not run `moved`'; do
  if grep -qF -- "$lit" "$PLUGIN_ROOT/skills/visual/SKILL.md"; then
    ok "visual 문면이 보낸 코멘트를 먼저 읽고 읽은 범위를 가린다 — 「${lit}」"
  else
    bad "visual 문면의 코멘트 읽는 범위" "「${lit}」가 없다"
  fi
done
for lit in \
  '사람의 답을 받은 좌석도 보낸 스레드를 먼저 읽고, 요청이 없는 화면에서만 모든 스레드를 읽어 답의 첨부에 싣는다.' \
  '반영한 스레드에는 답글을 달고 닫으며, 대상과 순서는 각 스킬 본문이 정한다.' \
  '고칠 내용 없이 코멘트를 가리키기만 하는 첨부(「캔버스 코멘트」 등)는 항목이 아니다.' \
  '첨부의 `코멘트 읽기 · ` 로 시작하는 줄은 읽은 범위를 적은 범위 줄이고 항목이 아니므로 나누기 전에 뺀다.' \
  '같은 스레드를 둘 이상의 출처에서 읽었으면 스레드 id 로 합쳐 항목 하나로 하고' \
  '코멘트를 읽은 범위(`모든 스레드`, `일부`, `못 읽음`)를 적는다.'; do
  if grep -qF -- "$lit" "$PLUGIN_ROOT/skills/visual/references/contract.md"; then
    ok "visual 계약이 읽은 코멘트의 범위를 적는다 — 「${lit}」"
  else
    bad "visual 계약의 코멘트 읽는 범위" "「${lit}」가 없다"
  fi
done
# The seat reads the comments before it writes the answer down, in a fixed tool
# order and line form, and a canvas it could not read whole is asked about only
# when its screen has no request. While the record waits it watches the canvases
# and writes nothing on them but the wrap-up lines the publish stage left.
for lit in \
  '**Before a revision answer is written, the seat reads the canvas comments.**' \
  'then read the canvas comments the answer asks for by the paragraph below that begins **Before a revision answer is written, the seat reads the canvas comments.**' \
  '**While a canvas record waits for its answer and until the canvas is settled, the seat watches the canvas.**' \
  'Never watch the URL of a 「옛 캔버스 <URL>」 line.' \
  '**A comment that arrives is not the person'"'"'s answer.** Do not edit, reply, close a thread or publish again, even when the arrival suggests a reply.' \
  'Turn off a canvas'"'"'s watch when its verdict closes with `승인` or `거부`' \
  '**This is the one case in which the seat writes on a canvas.**' \
  'Reading never replies on a canvas, closes a thread or sends a comment to Claude; the wrap-up paragraph above is the only exception.' \
  '「Claude에게 보내지 않은 코멘트는 빠졌을 수 있습니다」' \
  '「보낸 코멘트와 메모가 없어 모든 코멘트를 읽습니다. 허락 창이 뜨면 허용합니다」' \
  'ends with ` (claude.ai 가 먼저 고침)`' \
  'offering `캔버스의 지금 내용을 가져온다`' \
  '`ToolSearch("select:ArtifactComments,mcp__claude-artifacts__read_all_comments")`' \
  'For each URL call `read_comments`. It returns the threads sent to Claude and opens no permission window' \
  '**Read no further for a screen that has a request.**' \
  '**Only for a screen that has no request**, call `read_all_comments`' \
  '코멘트 읽기 · <화면 id|디자인 시스템> · <캔버스 URL> · 모든 스레드 <n>건' \
  '- 코멘트 <스레드 id> — 「<위치>」 <문면>' \
  '`화면 <id>: 코멘트 <스레드 id> — <문면>`, one line each, before `## 첨부 결정`' \
  '**When, after step 4, a screen still has no request and a canvas of that screen was not read whole** — its scope line reads `일부` or `못 읽음` — do not call `halt-answer`.' \
  '- **A current canvas** — the account the record'"'"'s migration notice gives the new canvas' \
  '- **An earlier canvas, the URL of a 「옛 캔버스 <URL>」 line** — never the account above, which owns the new canvas.' \
  'only when `visual-config.sh expect <설계 문서> --move` prints `대기 <계정> <이전 주소>`, the record'"'"'s migration notice has that URL on the left of an `이전 URL → 새 URL` line, and the local part of `<계정>` is that of the account the notice gives the new canvas' \
  '- **Neither gives one** — any other output of either command, a failed one included, or an earlier canvas that misses one of those conditions: leave out the account line and the login way, and ask the person to share the canvas from the account that owns it.' \
  '- `읽은 것만으로 고친다` — ' \
  '- `계정을 맞춘 뒤 다시 읽는다` — ' \
  '- `나중에 답한다` — ' \
  'a `수정 요청` with neither a note nor a comment read is asked again for its request'; do
  if grep -qF -- "$lit" "$PLUGIN_ROOT/skills/autopilot/references/act2-seat.md"; then
    ok "좌석 절차가 답을 적기 전에 코멘트를 읽는다 — 「${lit}」"
  else
    bad "좌석 절차의 코멘트 읽기" "「${lit}」가 없다"
  fi
done
# The seat's own skill holds the same ban, next to the rule on turns that route.
for lit in \
  '**A canvas comment that arrives is neither a turn to route in nor an answer.**' \
  '**Before the person answers a record the seat writes nothing on a canvas**'; do
  if grep -qF -- "$lit" "$PLUGIN_ROOT/skills/autopilot/SKILL.md"; then
    ok "autopilot 문면이 도착한 코멘트에 캔버스를 쓰지 않는다 — 「${lit}」"
  else
    bad "autopilot 문면의 도착한 코멘트" "「${lit}」가 없다"
  fi
done
# Only a comment sent to Claude is read without a permission window, so no text
# says that leaving a comment is enough, or that it must not be sent.
for old in '남겨 두기만 하면 됩니다' 'Never tell the person to send comments to Claude'; do
  vp_hits=$(grep -rlF -- "$old" "$PLUGIN_ROOT")
  if [ -z "$vp_hits" ]; then
    ok "플러그인에 코멘트를 보내지 않아도 된다는 문구 「${old}」가 없다"
  else
    bad "코멘트를 보내지 않아도 된다는 문구" "「${old}」가 남았다: $vp_hits"
  fi
done
if grep -qF -- '그 런이 기대하는 줄(진입 때 읽은 줄 — 디자인 시스템 국면의 `발행-실패` 에 대한 `다시 발행` 이면 실패 기록의 `기대 확인=` 조각, 그 조각이 없거나 `없음` 이면 다른 문서 키의 `사람 승인` 은 모두 다른 줄 — 또는 그 런이 스스로 고쳐 쓴 줄)과 다르고 다른 문서 키의 `사람 승인` 이면 줄을 지우지도 쓰지도 않고 멈춘다' "$VP_SIDECAR"; then
  ok "visual sidecar 계약이 다른 문서의 승인 줄을 덮지 않는다"
else
  bad "visual sidecar 계약의 다른 문서 승인 줄" "「그 런이 기대하는 줄(…)과 다르고 다른 문서 키의 \`사람 승인\` 이면 줄을 지우지도 쓰지도 않고 멈춘다」가 없다"
fi
# A re-publish after a design system publish failure runs in a new session
# whose kept line may already be another document's approval written while
# the failure halt waited, so its expected line comes from the failed record.
for old in '쓰는 쪽이 진입 때 받은 `confirm` 출력이고' '그 런이 기대하는 줄(진입 때 읽은 줄, 또는 그 런이 스스로 고쳐 쓴 줄)'; do
  if grep -qF -- "$old" "$VP_SIDECAR"; then
    bad "visual sidecar 계약의 옛 기대하는 줄 정의" "「${old}」가 남았다"
  else
    ok "visual sidecar 계약에 옛 기대하는 줄 정의 「${old}」가 없다"
  fi
done
if grep -qF -- '그 런이 기대하는 줄인 다른 문서의 승인은 이 정지에 걸리지 않고, 디자인 시스템 다시 열기가 그 줄을 `대기` 로 고쳐 써' "$VP_SIDECAR"; then
  ok "visual sidecar 계약이 기대하는 승인 위의 다시 열기를 막지 않는다"
else
  bad "visual sidecar 계약의 기대하는 승인 위 다시 열기" "「그 런이 기대하는 줄인 다른 문서의 승인은 이 정지에 걸리지 않고, …」가 없다"
fi
if grep -qF -- '다시 열기가 그 고쳐 쓰기 전에 멈췄으면 실패 기록이 `다시 열기 단계=남음` 조각을 싣고, 그 기록에 대한 `다시 발행` 이 `**구현 승인**` 지움과 고쳐 쓰기를 대신 한다' "$VP_SIDECAR"; then
  ok "visual sidecar 계약이 멈춘 다시 열기의 고쳐 쓰기를 다시 발행에 맡긴다"
else
  bad "visual sidecar 계약의 멈춘 다시 열기" "「다시 열기가 그 고쳐 쓰기 전에 멈췄으면 …」가 없다"
fi
if grep -qF -- '진입 때 이미 서 있던 다른 문서의 승인은 이 정지에 걸리지 않고' "$VP_SIDECAR"; then
  bad "visual sidecar 계약의 옛 무조건 면제" "「진입 때 이미 서 있던 다른 문서의 승인은 이 정지에 걸리지 않고」가 남았다"
else
  ok "visual sidecar 계약에 옛 무조건 면제 문장이 없다"
fi
for old in 'no consumer refuses a key mismatch' 'the key of the run answered first remains' 'the confirmation line stays as it is — waiting.' 'the confirmation line stays waiting and the screen slices stay parked' 'When it now prints a `사람 승인 — 문서 <key>` line whose key is not this document' 'Another document'"'"'s approval is never overwritten.' 'The line this run expects is the line Step 1.3 kept, and,' 'the only row that reaches such a line' 'a reopening (rows 11 and 12) is the only row to reach such a line' 'approval that already stood when Step 1.3 kept the line included' 'finds the line as its `기대 확인=` piece and passes it the same way.' 'the list changed under the scan'; do
  if grep -qF -- "$old" "$VP_SKILL"; then
    bad "visual-publish-unattended 문면의 옛 문장" "「${old}」가 남았다"
  else
    ok "visual-publish-unattended 문면에 옛 문장 「${old}」가 없다"
  fi
done
if grep -qF -- '소비처는 키 불일치를 거부하지 않는다' "$VP_SIDECAR"; then
  bad "visual sidecar 계약의 옛 문장" "「소비처는 키 불일치를 거부하지 않는다」가 남았다"
else
  ok "visual sidecar 계약에 옛 문장 「소비처는 키 불일치를 거부하지 않는다」가 없다"
fi
for old in 'Every site except `review-cap` is a refusal' 'write nothing at all' 'with no terminal literal.'; do
  if grep -qF -- "$old" "$VU_SKILL"; then
    bad "visual-unattended 문면의 옛 문장" "「${old}」가 남았다"
  else
    ok "visual-unattended 문면에 옛 문장 「${old}」가 없다"
  fi
done

# ---------------------------------------------------------------------------
# 6e. Re-attaching a cut stage is carried by BOTH router copies
#
# The gate has accepted `act --kind skill --resume <세션 id>` for a long time,
# and every re-attachment a run ever made was improvised by a shift reading the
# gate's source — no router text offered one. Where nothing was improvised, a
# design stage cut by the account's session limit was re-kicked as a new run five
# times, each paying again for the discussion round the last one had published.
# The literals below are what the re-attachment needs to be issued at all and
# issued safely: the cut classes — `한도 종료` among them, which qualifies on its
# class alone — and the envelope that tells a limit crash filed `크래시` from a
# broken stage, the session-started probe, the attempt cap, the hold on a
# parked segment, the reset-time hold, the flag itself, and the continuation prompt — which must be one string
# in both copies, since a slash command in its place restarts the skill.
# A crash whose row reads `일시 원인=예` — a dropped connection or a server
# error — qualifies too, on the shift's own turn as the evidence the connection
# is back; that branch, its paragraph head and its rationale marker are pinned
# with the rest, and the paragraph is compared byte for byte across the copies.
# A review re-attachment carries the report path and trigger the gate requires
# of every review dispatch; that paragraph is pinned the same way.
# ---------------------------------------------------------------------------
reattach_section() {
  awk '/^#### Re-attaching a cut stage$/ { f = 1; next } f && /^#+ / { exit } f' "$1"
}
reattach_prompt=""
reattach_prompt_rs=""
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}
  sec=$(reattach_section "${pair#*:}")
  if [ -n "$sec" ]; then
    ok "$who 사본에 재부착 절이 있다"
  else
    bad "$who 사본의 재부착 절" "표제가 없거나 본문이 비었다"
  fi
  for lit in \
    '`종단 부류=크래시` and that attempt'"'"'s stream carries the usage-limit envelope' \
    '"api_error_status":429' \
    '`종단 부류=외부 종료`' \
    '`종단 부류=한도 종료`' \
    '"session_id":"<세션 id>"' \
    'Four or more means the original and three re-attachments all ended cut' \
    'and only a cut adds to this count' \
    'Its segment is not parked, or a later row lifted the park.' \
    'A limit must have cleared first.' \
    '`종단 부류=크래시` and `일시 원인=예`' \
    '`일시 원인=예`**, whatever the stage kind' \
    'A dropped connection or a server error must have come back first.' \
    'A `review` stage is re-attached with the report path and trigger every review dispatch carries.' \
    '연결 복귀 근거=교대 턴' \
    '--resume <세션 id>' \
    'never the slash command again' \
    '| 서수=<n> |' \
    '^- `한도 해제` |' \
    'resetsAt'
  do
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 재부착 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 재부착 절" "「${lit}」이 없다"
    fi
  done
  prompt=$(printf '%s\n' "$sec" | grep -oE -- '-p "계정 사용량 한도[^"]*"' | sort -u)
  check "$who 사본의 재부착 절에 이어 가기 프롬프트가 한 벌 실린다" \
    "$(printf '%s\n' "$prompt" | grep -c '^-p ')" "1"
  if [ -z "$reattach_prompt" ]; then reattach_prompt="$prompt"; else reattach_prompt_rs="$prompt"; fi
done
check "두 사본의 이어 가기 프롬프트가 바이트 동일하다" "$reattach_prompt_rs" "$reattach_prompt"

# THE TRANSIENT-CRASH RE-ATTACHMENT, one paragraph in both copies: the shift's
# own turn is the evidence a dropped connection or a server error came back.
reattach_transient() {
  reattach_section "$1" | grep -F -- '**A dropped connection or a server error must have come back first.**' || true
}
rt_lead=$(reattach_transient "$AP_ROUTER")
rt_shift=$(reattach_transient "$RS_CORPUS")
check "두 사본의 일시 원인 재부착 문단이 한 줄씩 있다" \
  "$(printf '%s\n' "$rt_lead" | grep -c . || true)/$(printf '%s\n' "$rt_shift" | grep -c . || true)" "1/1"
check "두 사본의 일시 원인 재부착 문단이 바이트 동일하다" "$rt_shift" "$rt_lead"
# A REVIEW IS RE-ATTACHED WITH ITS REPORT PATH AND TRIGGER. The gate holds a
# review `--resume` to the last dispatch's report path and a declared trigger,
# so the fixed sentence alone is refused with exit 2 and never reaches the
# crashed-review recovery either; the paragraph that adds both is one line in
# both copies, byte for byte, and names the two flags it adds.
reattach_review() {
  reattach_section "$1" | grep -F -- '**A `review` stage is re-attached with the report path and trigger every review dispatch carries.**' || true
}
rr_lead=$(reattach_review "$AP_ROUTER")
rr_shift=$(reattach_review "$RS_CORPUS")
check "두 사본의 리뷰 재부착 문단이 한 줄씩 있다" \
  "$(printf '%s\n' "$rr_lead" | grep -c . || true)/$(printf '%s\n' "$rr_shift" | grep -c . || true)" "1/1"
check "두 사본의 리뷰 재부착 문단이 바이트 동일하다" "$rr_shift" "$rr_lead"
check "리뷰 재부착 문단이 --trigger 와 --report-path 를 싣는다" \
  "$(printf '%s\n' "$rr_lead" | grep -cF -- "--trigger '<토큰>'" || true)/$(printf '%s\n' "$rr_lead" | grep -cF -- ' --report-path <path>' || true)" "1/1"
check "리뷰 재부착 문단이 거절 뒤 리뷰 크래시 복구로 넘긴다" \
  "$(printf '%s\n' "$rr_lead" | grep -cF -- 'means this subsection declines the review: go on to 「Recovering a review stage that crashed」' || true)" "1"
check "리뷰 재부착 문단이 라우터 판단 계기의 사유와 exit 3 거절을 다룬다" \
  "$(printf '%s\n' "$rr_lead" | grep -cF -- "add \`--trigger-reason '<사유>'\` too" || true)/$(printf '%s\n' "$rr_lead" | grep -cF -- 'an exit `3` whose refusal text does not name 「파견 자리 대조」' || true)" "1/1"
# The review recovery reads the same widened field, so both copies name both causes.
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  check "${pair%%:*} 사본의 리뷰 전송 단절 문단이 서버 오류까지 말한다" \
    "$(grep -cF -- 'the review died of a dropped connection or a server error with nothing saved' "${pair#*:}" || true)" "1"
done
# A re-attached review keeps its session id and never re-stamps its witness
# directory, so the crashed-review recovery compares the `.attempt` stamp with
# every attempt of that session, one `-e` per attempt, in both copies.
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  check "${pair%%:*} 사본의 리뷰 크래시 복구가 같은 세션의 모든 시도로 위트니스를 찾는다" \
    "$(grep -cF -- '**A re-attached review keeps its session and does not stamp again**' "${pair#*:}" || true)/$(grep -cF -- "grep -rlxF --include=.attempt -e '<segment>#<실행 버전 1>' [-e '<segment>#<실행 버전 2>' …]" "${pair#*:}" || true)" "1/1"
  check "${pair%%:*} 사본의 리뷰 크래시 복구가 계정을 옮긴 세션의 재진입 카드 원 스테이지도 대조한다" \
    "$(grep -cF -- 'kept its predecessor'"'"'s witness directory, so also check, with `ls` through the gate, whether' "${pair#*:}" || true)" "1"
done
check "리뷰 재부착 문단이 거절 뒤 복구가 재개 세션의 모든 시도를 대조한다고 적는다" \
  "$(printf '%s\n' "$rr_lead" | grep -cF -- 'whose item 3 compares the witness stamp with every attempt of the re-attached session, not with the last attempt alone.' || true)" "1"

# THE DELEGATED RE-ATTACHMENT, one paragraph in both copies: when none of the
# three signs that a limit cleared holds, a cut on an inventory account is
# handed to the router once with `--limit-delegate`. The shift and the lead
# read the same rule — when the delegation is spent, which answers launch, and
# what the gate's refusal leaves — so the two paragraphs are compared byte for
# byte, and each must name the flag, the rationale marker and the exit code.
reattach_delegate() {
  reattach_section "$1" | grep -F -- '**When none of (a), (b) and (c) holds, a cut on an account can still be delegated once.**' || true
}
rd_lead=$(reattach_delegate "$AP_ROUTER")
rd_shift=$(reattach_delegate "$RS_CORPUS")
check "두 사본의 위임 갈래 문단이 한 줄씩 있다" \
  "$(printf '%s\n' "$rd_lead" | grep -c . || true)/$(printf '%s\n' "$rd_shift" | grep -c . || true)" "1/1"
check "두 사본의 위임 갈래 문단이 바이트 동일하다" "$rd_shift" "$rd_lead"
for lit in '--limit-delegate' "'한도 해제 근거=이관 판정 위임'" 'exit `21`' '`resume-unbound`' '`wait` returns `21`'; do
  check "위임 갈래 문단이 「${lit}」을 싣는다" "$(printf '%s\n' "$rd_shift" | grep -cF -- "$lit" || true)" "1"
done

# THE RULES AROUND THE RE-ATTACHMENT, which all sit outside the section the
# extraction above cuts out — the fourth and fifth ending reasons, the gate's `무기록` row,
# a handoff entry read as a past observation, the seat's exception for a person
# who asks to continue, and the input contract that admits the prescribed
# gate-routed reads. Each copy is read whole, so the section extraction above
# keeps its own range.
for pair in \
  "교대:$RS_CORPUS:상한·승인·종단·중단·대기에서 인수인계 행을 남기고 끝난다" \
  "교대:$RS_CORPUS:**The gate-routed reads this skill names are input too**" \
  "교대:$RS_CORPUS:Five reasons end a shift:" \
  "교대:$RS_CORPUS:**\`무기록\` is the gate's value and never yours**" \
  "교대:$RS_CORPUS:**A \`handoff\` entry is what that shift observed at its own \`기록 시각\`, not what holds now.**" \
  "교대:$RS_CORPUS:or you are ending on \`중단\` (the gate answered exit 7, or no act is left to dispatch)" \
  "교대:$RS_CORPUS:**A live stage holds back none of the other four.**" \
  "교대:$RS_CORPUS:or you are ending on \`대기\` (all that is left is a live stage's result, a pending CI verdict or the reset of a cut stage's limit)" \
  "교대:$RS_CORPUS:end the shift with \`사유=대기\` and \`'리셋 대기=<key>[,<key>…]'\` naming the cut keys" \
  "리드:$AP_SEAT:issue the same call again at once with \`대기\` as its reason" \
  "리드:$AP_SEAT:**The same holds when the latest \`handoff\` is the gate's \`무기록\` for a shift that died of the limit and the gate took your \`대기\` on it**" \
  "교대:$RS_CORPUS:CFI-S1 still holds: the snapshot and the gate-routed reads this skill prescribes are the input" \
  "교대:$RS_CORPUS:CFI-S1 still holds: whether to dispatch was decided from the snapshot" \
  "리드:$AP_SEAT:**Five reasons end a shift, and a live stage holds back none of them but \`대기\`.**" \
  "리드:$AP_SEAT:When the returned call's latest \`handoff\` is \`대기\` and no \`교대 기동\` follows it" \
  "리드:$AP_SEAT:**\`무기록\` is the gate's alone**" \
  "리드:$AP_ROUTER:or from a gate-routed read of the ledger or the run directory that this skill prescribes" \
  "리드:$AP_ROUTER:read from the snapshot, not from a read of the plan" \
  "리드:$AP_SEAT:start the next shift only when a person at this seat asked for it or the reset has passed" \
  "리드:$AP_SEAT:**except when the person at this seat asks to continue or says the limit has cleared.**" \
  "리드:$AP_SEAT:a \`handoff\` row with \`사유=무기록\`, its \`종료 코드\` and its \`행위 수\`"
do
  who=${pair%%:*}; rest=${pair#*:}; file=${rest%%:*}; lit=${rest#*:}
  nlit=$(grep -cF -- "$lit" "$file" || true)
  if [ "${nlit:-0}" != "0" ]; then
    ok "$who 사본이 「${lit}」을 싣는다"
  else
    bad "$who 사본의 개정 문구" "「${lit}」이 없다"
  fi
done

# A DRAIN STOP IS RELEASED ONCE BY THE SEAT, THEN ASKED. One drain unit the gate
# cannot turn into a row stops every later act of the run, the seat's included,
# and the shift dies of it without a handoff. The seat's procedure — read
# `drain_blocked` or the `무기록` row's `마지막 정지`, call `drain-release` once,
# relaunch once with `사유=중단`, and otherwise show the stop text and ask without
# touching the run directory or closing the run — is pinned here, with the
# exit-code row that sends the seat to it. So is its order: with no marker, the
# dropped-connection and limit branches take a `무기록` row before its
# `마지막 정지` can send the seat to a person.
for lit in \
  "**A drain stop is released once, then asked.**" \
  "When it is \`null\`, the dropped-connection and limit branches of the paragraph above come first" \
  "The run is in this state when \`drain_blocked\` is not \`null\`, or when the last \`handoff[]\` element reading \`\"사유\": \"무기록\"\` carries a \`마지막 정지\` other than \`-\` and \`null\` and neither of those two branches took it." \
  "call \`gate.sh drain-release --manifest <매니페스트>\` once" \
  "On \`0\`, issue \`router-shift\` with \`사유=중단\` once more." \
  "show the stop text verbatim — \`drain_blocked\`'s \`정지 문면\`, or \`마지막 정지\` — and ask the person at this seat" \
  "Do not move or remove a file under the run directory yourself, and do not close the run as abandoned." \
  "The release is recorded only by the \`배수 격리 행위자=좌석\` row and in the ledger the morning report reads; raise no notification banner for it." \
  "**On the seat, read the snapshot's \`drain_blocked\` next**"
do
  nlit=$(grep -cF -- "$lit" "$AP_SEAT" || true)
  if [ "${nlit:-0}" != "0" ]; then
    ok "좌석 지침이 배수 정지 절차의 「${lit}」을 싣는다"
  else
    bad "좌석 지침의 배수 정지 절차" "「${lit}」이 없다"
  fi
done

# ---------------------------------------------------------------------------
# 6e-2. The audit dispatch and segment planning are carried by BOTH router copies
#
# Once the design froze, no router text named the next act: the audit was never
# dispatched, no segment was planned, and the run sat on a frozen document until
# its budget ran out. The literals below are the two acts' forms and the facts
# that order them — the audit step's selector, which lives here and not in the
# design subsection, the re-check of the freeze line after the audit edits the
# document, the per-slice order that makes the worktree exist before its row, and
# the predecessor rule. The design subsection keeps its own closing sentence.
# ---------------------------------------------------------------------------
router_section() {
  awk -v h="$2" '$0 == h { f = 1; next } f && /^#+ / { exit } f' "$1"
}
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  for spec in \
    '#### Dispatching the audit stage|.steps[]? | select(type == "object" and .skill == "design-audit") | .id // empty' \
    '#### Dispatching the audit stage|-- audit -p "/cc-cmds:design-audit-unattended <스냅숏 design_doc>[ --base]"' \
    '#### Dispatching the audit stage|`세그먼트=- | 스테이지=<audit step id> | 종류=audit`' \
    '#### Dispatching the audit stage|docs/design-audit/<slug>.reader-*.md' \
    "#### Dispatching the audit stage|grep -qxF '**상태**: 동결됨' <문서>" \
    '#### Dispatching the audit stage|`<main worktree>-run-<run id>-<audit step id>` with `git worktree add --detach`' \
    '#### Dispatching the audit stage|do not write a `segment` row to name it' \
    '#### Dispatching the audit stage|with `git worktree add --detach` at the tip of `refs/remotes/origin/<base branch>`, resolved after fetching that ref' \
    '#### Planning the segments|`슬라이싱`' \
    '#### Planning the segments|git worktree add -b <슬라이싱 의 브랜치> <슬라이싱 의 워크트리> <슬라이싱 의 베이스>' \
    '#### Planning the segments|never a local branch name (`main`, `master`) or `HEAD` in its place' \
    '#### Planning the segments|--from-declaration' \
    '#### Planning the segments|-- 상태=계획됨 워크트리=<슬라이싱 의 워크트리>' \
    '#### Planning the segments|its predecessor'"'"'s `segments[]` entry reads `"착지": true`' \
    '#### Planning the segments|end the shift with a `사유=중단` handoff' \
    '#### Planning the segments|`슬라이싱` entry carries `입양`' \
    '#### Planning the segments|skip calls 1 and 2 and issue call 3 alone' \
    '#### Planning the segments|An adopted segment'"'"'s first stage is a full review, not the implementation' \
    '#### Planning the segments|Open no pull request for it'
  do
    head=${spec%%|*}; lit=${spec#*|}
    sec=$(router_section "$file" "$head")
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 「${head#'#### '}」 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 「${head#'#### '}」 절" "「${lit}」이 없다"
    fi
  done
  dsec=$(router_section "$file" '#### Dispatching the design stage')
  nlit=$(printf '%s\n' "$dsec" | grep -cF '.skill == "design-audit"' || true)
  if [ "${nlit:-0}" != "0" ]; then
    bad "$who 사본의 설계 파견 절" "감사 단계 선택 식이 설계 절 안에 있다"
  else
    ok "$who 사본의 감사 단계 선택 식은 설계 절 밖에 있다"
  fi
  nlit=$(printf '%s\n' "$dsec" | grep -cF 'An unfrozen document never goes on to the audit or to segment planning.' || true)
  if [ "${nlit:-0}" != "0" ]; then
    ok "$who 사본의 설계 절이 동결 전 감사·계획 금지 문장을 그대로 싣는다"
  else
    bad "$who 사본의 설계 절" "동결 전 감사·계획 금지 문장이 없다"
  fi
done

# The shift posts a pull request review a termination clause asks for, and both
# copies' settling sections give the same REST spelling with the declaration the
# gate judges it at. A copy that dropped either would leave the review to a
# stage or to a declaration the cutpoint rule refuses. The shift's settling
# section keeps only its head in the body; the posting procedure is the whole of
# its reference file, so that file is read whole.
for pair in "리드:$AP_ROUTER|### Proposing that the run is done" \
            "교대:$RS_REFS/termination.md|### Settling the termination clauses and proposing done"; do
  who=${pair%%:*}; rest=${pair#*:}; file=${rest%%|*}; head=${rest#*|}
  if [ "$who" = "교대" ]; then
    sec=$(cat "$file")
  else
    sec=$(router_section "$file" "$head")
  fi
  n1=$(printf '%s\n' "$sec" | grep -cF -- '--cutpoint 커밋 --surface 외부상태변경 -- 게시' || true)
  n2=$(printf '%s\n' "$sec" | grep -cF -- 'pulls/<n>/reviews' || true)
  if [ "${n1:-0}" != "0" ] && [ "${n2:-0}" != "0" ]; then
    ok "$who 사본의 「${head#'### '}」 절이 리뷰 게시 철자와 신고를 함께 싣는다"
  else
    bad "$who 사본의 「${head#'### '}」 절" "리뷰 게시 철자 또는 신고가 없다 (신고 $n1, 철자 $n2)"
  fi
done

# ---------------------------------------------------------------------------
# 6e-2b. The kickoff writes no design document on any tier
#
# The tiers are `solo` and `team-4`, and on both the design is the run's first
# stage — `design-solo-unattended` or `design-discuss-unattended`. The tier
# under which the kickoff conversation wrote the document itself is gone, and
# with it the reference that carried its contract. A copy of that contract left
# behind anywhere in the kickoff would be a second document-production path the
# router and the gate no longer know.
# ---------------------------------------------------------------------------
if [ -e "$AP_REFS/lead-solo-document.md" ]; then
  bad "킥오프의 설계 문서 경로" "references/lead-solo-document.md 가 남아 있다"
else
  ok "킥오프에 대화가 설계 문서를 쓰는 계약 파일이 없다"
fi
# Counted, not `grep -q`: an early exit SIGPIPEs `cat` on the left, and under
# pipefail the match then reads as a miss.
for lit in \
  '(c) **Freeze line and `sha256`**' \
  '(c) **Freeze and `sha256`**' \
  'A `lead-solo` document is written after 5m' \
  'Write the freeze line of (c) into it, then take its path and whole-file `sha256`' \
  'the tier is `lead-solo` and the document `설계 문서` names does not carry the line `**상태**: 동결됨` exactly once' \
  '| `lead-solo` | this conversation, after Step 5m'
do
  nlit=$(ap_all | grep -cF -- "$lit" || true)
  if [ "${nlit:-0}" = "0" ]; then
    ok "킥오프는 「${lit}」을 싣지 않는다"
  else
    bad "킥오프의 설계 문서 경로" "옛 lead-solo 계약 「${lit}」이 ${nlit}번 남아 있다"
  fi
done
# The tier table names the stage each tier dispatches, once, in the resident
# body the kickoff always reads.
for lit in \
  '| `solo` | the `design-solo-unattended` stage' \
  '| `team-4` | the `design-discuss-unattended` stage'
do
  nlit=$(grep -cF -- "$lit" "$AP_SKILL" || true)
  if [ "${nlit:-0}" = "1" ]; then
    ok "킥오프 상주 본문의 티어 표가 「${lit}」을 한 번 싣는다"
  else
    bad "킥오프의 티어 표" "「${lit}」이 SKILL.md 에 ${nlit:-0}번 있다"
  fi
done

# ---------------------------------------------------------------------------
# 6e-2c. The kickoff's pre-authorization rows cover the REST merge
#
# The gate binds only the REST merge spelling, and the matcher compares whole
# words from the front, so a run whose rows hold `gh pr` alone sends every merge
# to approval. The literals below are the check that host defaults do not skip
# and the read-back that offers `gh api -X PUT` when no default exists. Both
# run under every review policy, because the routers merge with the REST
# spelling under every policy pin; the old wording that confined them to
# `선리뷰후머지` must be gone.
# ---------------------------------------------------------------------------
for lit in \
  'with one check they do not skip: when the plan predicts a merge under any review policy, see whether a confirmed form covers the REST merge spelling' \
  'The check is not limited to `선리뷰후머지`: the routers merge with the REST spelling under every policy pin' \
  '사유: 워크트리 HEAD 에 결속된 REST 머지 — 머지 말고도 모든 대상의 PUT REST 호출을 승인 없이 엽니다' \
  '**When the plan predicts a merge under any review policy, the rows read back carry `gh api -X PUT`**'
do
  # The 5p paragraph lives in boundaries.md, and the resident body carries none
  # of it.
  nlit=$(grep -cF -- "$lit" "$AP_REFS/boundaries.md" || true)
  if [ "${nlit:-0}" = "1" ]; then
    ok "킥오프의 사전 인가 행 계약이 「${lit}」을 한 번 싣는다"
  else
    bad "킥오프의 사전 인가 행 계약" "「${lit}」이 ${nlit:-0}번 있다"
  fi
  nlit=$(grep -cF -- "$lit" "$AP_SKILL" || true)
  if [ "${nlit:-0}" = "0" ]; then
    ok "킥오프의 상주 본문은 「${lit}」을 싣지 않는다"
  else
    bad "킥오프의 상주 본문" "「${lit}」이 SKILL.md 에 ${nlit:-0}번 남아 있다"
  fi
done
for lit in \
  'when the plan predicts a merge under `선리뷰후머지`, see whether' \
  'When the plan predicts a merge under `선리뷰후머지`, the rows read back'
do
  nlit=$(ap_all | grep -cF -- "$lit" || true)
  if [ "${nlit:-0}" = "0" ]; then
    ok "킥오프의 사전 인가 행 계약이 「${lit}」로 정책을 좁히지 않는다"
  else
    bad "킥오프의 사전 인가 행 계약 — 정책 한정 잔존" "「${lit}」이 ${nlit:-0}번 있다"
  fi
done

# ---------------------------------------------------------------------------
# 6e-2b. Push and pull request from the snapshot, in BOTH router copies
#
# No run skill opens a new segment's pull request, so the router takes it from
# the snapshot's `원격 단계`: the remote-check act that refreshes it, the bare
# issue and `admit --request last` with no `--cutpoint` where the session's
# root is hooked, and `guard_refusals[]` read before a remote act. A target-hook
# refusal stops one segment at site `대상 훅 거절` in the shift's copy; the lead
# has no such site and parks the segment with a cone block. Both copies also
# say where a stage session starts — the dispatcher's directory, not the
# segment worktree — because the hook that judges its Bash is that root's.
# ---------------------------------------------------------------------------
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  for spec in \
    '#### Pushing and opening a pull request|`원격 단계`' \
    '#### Pushing and opening a pull request|--kind remote-check --target <alias> --segment <id>' \
    '#### Pushing and opening a pull request|gate.sh admit --request last' \
    '#### Pushing and opening a pull request|`guard_refusals[]`' \
    "#### Pushing and opening a pull request|The target's cutpoint comes first, because \`원격 단계\` does not read it" \
    '#### Pushing and opening a pull request|open none — dispatch the review with `리뷰 줄`' \
    '#### Pushing and opening a pull request|git push origin <브랜치>' \
    '#### Pushing and opening a pull request|push with anything before `git`' \
    '#### Pushing and opening a pull request|carry `PR.번호` as `PR=`' \
    '교대=#### Pushing and opening a pull request|stop the segment at site `대상 훅 거절`' \
    '교대=#### Pushing and opening a pull request|never `settings.json` while the run is open' \
    '리드=#### Pushing and opening a pull request|there is no shift-halt site for this loop to use' \
    '교대=#### Pushing and opening a pull request|Never copy `명령` or `거절 문면` into any gate argument' \
    '리드=#### Pushing and opening a pull request|a `스코프=cone` block whose `사유` names the refusal by the element'"'"'s `행위 다이제스트` and `형태`, never quoting `명령` or `거절 문면`'
  do
    case "$spec" in
      리드=*|교대=*) [ "${spec%%=*}" = "$who" ] || continue; spec=${spec#*=} ;;
    esac
    head=${spec%%|*}; lit=${spec#*|}
    sec=$(router_section "$file" "$head")
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 「${head#'#### '}」 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 「${head#'#### '}」 절" "「${lit}」이 없다"
    fi
  done
  case "$who" in
    리드) lit='The stage session itself starts in the directory this loop is in, not in that worktree' ;;
    *)    lit='The stage session itself starts in the directory this shift is in, not in that worktree' ;;
  esac
  if grep -qF -- "$lit" "$file"; then
    ok "$who 사본이 리드 수정 스테이지의 세션이 시작하는 디렉터리를 적는다"
  else
    bad "$who 사본의 리드 수정 기동" "「${lit}」이 없다"
  fi
done
if grep -qF -- '| `대상 훅 거절` |' "$RS_CORPUS"; then
  ok "교대 사본의 정지 자리 표가 「대상 훅 거절」을 싣는다"
else
  bad "교대 사본의 정지 자리 표" "「대상 훅 거절」 행이 없다"
fi
if grep -qF -- '| `master 수리 불가` |' "$RS_CORPUS"; then
  ok "교대 사본의 정지 자리 표가 「master 수리 불가」를 싣는다"
else
  bad "교대 사본의 정지 자리 표" "「master 수리 불가」 행이 없다"
fi
if grep -qF -- 'and for `master 수리 불가` no act at all' "$RS_CORPUS"; then
  ok "교대 사본의 재시도 목록이 「master 수리 불가」의 재대조를 싣는다"
else
  bad "교대 사본의 재시도 목록" "「master 수리 불가」가 없다"
fi
# 리드 사본도 교대 사본처럼 shift-halt 로 멈춘다 — 세그먼트 park 는 대표 표지를 다음 대기
# 세그먼트로 넘겨 같은 사건의 park 와 질문을 잇달아 낳는다.
if grep -qF -- 'Stop with `shift-halt` at site `master 수리 불가`' "$AP_ROUTER"; then
  ok "리드 사본이 「master 수리 불가」에서 shift-halt 로 멈춘다"
else
  bad "리드 사본의 master 수리 불가" "「Stop with \`shift-halt\` at site \`master 수리 불가\`」가 없다"
fi
if grep -qF -- 'the refused act for `대상 훅 거절`' "$RS_CORPUS"; then
  ok "교대 사본의 재시도 목록이 「대상 훅 거절」의 거절된 행위를 싣는다"
else
  bad "교대 사본의 재시도 목록" "「대상 훅 거절」이 없다"
fi
if grep -qF -- 'so the project hooks it loads are that directory'"'"'s repository'"'"'s' "$RS_CORPUS"; then
  ok "교대 사본이 스테이지가 디스패처의 디렉터리에서 시작한다고 적는다"
else
  bad "교대 사본의 스테이지 시작 디렉터리" "문장이 없다"
fi

# ---------------------------------------------------------------------------
# 6e-3. Merge, apply and the fix re-dispatch are carried by BOTH router copies
#
# After a review passed, no router text merged with a pinned head, recorded the
# merge commit, or issued the apply; after a review raised P0·P1, none sent the
# implementation back with the report as its fix target. The literals below are
# the two merge pins (the prescribed REST merge with its method, bound by its
# `sha` field to the worktree HEAD's full sha rather than a cycle row's review
# HEAD, and the sentence that a `gh pr merge` without `--admin` binds nothing),
# the disposition of a merge refused with 405 by its cause — an already merged
# pull request goes on to the merge record only when its `headRefOid` is the
# worktree HEAD, and otherwise, or when that record is refused, takes the
# park-and-cone disposition, a required check still pending is
# waited on and left routable with a cone block and no `park`, and every other
# cause takes the park-and-cone disposition in the lead's copy (a router has no
# halt record to write, and without the `park` the next shift sends the same
# merge again) and a `shift-halt` stop of that one segment in the shift's, the
# fetch before the apply, the apply act's fixed token, the same split for a
# precondition refusal, the cycle cap, and the `다음` branches that send a
# segment to the carry-over procedure, the lead fix, the re-check, the residual
# park and a sliced review. The fix prompt must
# be one string in both copies, and the fix section
# does not restate the delta basis expression, which belongs to the delta
# subsection.
# ---------------------------------------------------------------------------
fix_prompt=""
fix_prompt_rs=""
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  for spec in \
    '#### Merging and applying a segment|**Below the `머지` cutpoint nothing is merged.**' \
    '#### Merging and applying a segment|-- 상태=완료 커밋=<구현 워크트리 HEAD> 브랜치=<브랜치> 워크트리=<구현 워크트리> 선행=<계획 행의 선행>' \
    '#### Merging and applying a segment|gh api -X PUT repos/<owner>/<repo>/pulls/<n>/merge -f sha=<구현 워크트리 HEAD> -f merge_method=merge' \
    '#### Merging and applying a segment|A `gh pr merge` without `--admin` is refused as unbound even with `--match-head-commit`' \
    '#### Merging and applying a segment|gh pr view <n> --json state,headRefOid,mergeCommit,mergeStateStatus' \
    '#### Merging and applying a segment|- **Already merged** (`state` reads `MERGED` and `headRefOid` equals the implementation worktree'"'"'s HEAD, all 40 characters' \
    '#### Merging and applying a segment|**`MERGED` with any other `headRefOid`, or a `상태=머지됨` record the gate refuses, is the last bullet'"'"'s case, not this one**' \
    '#### Merging and applying a segment|so take **Any other cause** with `MERGED` and the `headRefOid` (or the refusal) as its `사유`' \
    '#### Merging and applying a segment|Still pending → write no block and no `park`; route other work, and when nothing else is dispatchable end with `대기` carrying `'"'"'CI 대기=<id>'"'"'`' \
    '#### Merging and applying a segment|- **Any other cause** — a base that requires a merge queue' \
    '리드=#### Merging and applying a segment|a `스코프=cone` block whose `사유` names the 405' \
    '리드=#### Merging and applying a segment|The `park` makes the segment terminal, so the next shift does not send the same merge again' \
    '교대=#### Merging and applying a segment|stop the segment at site `병합 거절` (「Stopping one segment for a person」)' \
    '교대=#### Merging and applying a segment|No shift sends the same merge again until the answer comes back' \
    '#### Merging and applying a segment|gh pr view <n> --json mergeCommit' \
    "#### Merging and applying a segment|-- 상태=머지됨 PR=<n> '머지 커밋=<M>' 워크트리=<구현 워크트리> 선행=<계획 행의 선행>" \
    '#### Merging and applying a segment|`대기` or `인계` → first issue the pre-authorized `gate.sh exec … -- git fetch` once more' \
    '#### Merging and applying a segment|look at `적용` on that segment'"'"'s `segments[]` element. `없음` → the merge is the segment'"'"'s end' \
    '#### Merging and applying a segment|so issue neither the fetch nor the apply act' \
    '#### Merging and applying a segment|is answered with `적용 불필요` and exit 0, and the gate writes nothing: that too is the segment'"'"'s end, not a refusal' \
    '#### Merging and applying a segment|--kind apply --target <alias> --segment <id>' \
    '#### Merging and applying a segment|--cutpoint 배포 --surface 외부상태변경 --snapshot-digest <H> -- 적용' \
    '#### Merging and applying a segment|fetch and issue it once more, and only once' \
    '리드=#### Merging and applying a segment|a `스코프=cone` block whose `사유` names the refused precondition number' \
    '교대=#### Merging and applying a segment|stop the segment at site `적용 전제 거부` (「Stopping one segment for a person」)' \
    '교대=#### Merging and applying a segment|so write no `shift-halt` for it: a `park` segment is terminal and no answer could retry its apply' \
    '#### Re-dispatching the implementation after review findings|element reads `다음` `수정`' \
    '#### Branching on `다음` after a review|`_common/carryover-issue.md`' \
    "#### Branching on \`다음\` after a review|-- lead-fix -p '/cc-cmds:review-unattended <브랜치> --lead-fix <리포트 경로> \"설계는 <문서 인자>\"'" \
    '#### Spelling a review dispatch|`gate.sh review-line --manifest <매니페스트> --segment <seg> [-- <flag>…]`' \
    '#### Spelling a review dispatch|Do not rebuild these arguments from an earlier stage'"'"'s stream log or from memory' \
    '#### Spelling a review dispatch|the gate refuses a review dispatch naming any other (exit 2)' \
    '#### Spelling a review dispatch|**Declare why the review goes** with `--trigger '"'"'<토큰>'"'"'` before `--`, on the `act` and on its `plan` alike' \
    '#### Spelling a review dispatch|`라우터 판단` together with `--trigger-reason '"'"'<사유>'"'"'` only when none of those holds' \
    '#### Spelling a review dispatch|`첫 리뷰`, `리뷰 P0`, `리뷰 P1`, `CI 실패`, `베이스 충돌`, `버전 경합`, `리베이스`, `해소 리뷰`, `중단 답`, `중단 인계`' \
    '#### Branching on `다음` after a review|with `--recheck <리포트 경로>` added to the prompt' \
    '#### Branching on `다음` after a review|`gate.sh residual-body --manifest <매니페스트> --segment <seg>`' \
    "#### Branching on \`다음\` after a review|\`'사유=리뷰 잔여'\`" \
    '#### Branching on `다음` after a review|adds `--slice <seg>` to the prompt' \
    '#### Re-dispatching the implementation after review findings|once they reach `REIMPL_CYCLE_CAP` (2)'
  do
    # A `<사본>=` prefix pins a literal to one copy: the shift stops one
    # segment with `shift-halt`, which a lead running alone cannot write, so
    # the lead keeps the park-and-cone disposition.
    case "$spec" in
      리드=*|교대=*) [ "${spec%%=*}" = "$who" ] || continue; spec=${spec#*=} ;;
    esac
    head=${spec%%|*}; lit=${spec#*|}
    sec=$(router_section "$file" "$head")
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 「${head#'#### '}」 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 「${head#'#### '}」 절" "「${lit}」이 없다"
    fi
  done
  msec=$(router_section "$file" '#### Merging and applying a segment')
  nold=$(printf '%s\n' "$msec" | grep -cF -- 'last cycle row>' || true)
  if [ "${nold:-0}" = "0" ]; then
    ok "$who 사본의 「Merging and applying a segment」 절에 사이클 행의 리뷰 HEAD 로 묶는 옛 머지 처방이 없다"
  else
    bad "$who 사본의 「Merging and applying a segment」 절" "옛 자리표시 「last cycle row>」가 ${nold}번 있다"
  fi
  nold=$(printf '%s\n' "$msec" | grep -cF -e '--json state,mergeCommit,mergeStateStatus' \
    -e '(`state` reads `MERGED` — an earlier shift' || true)
  if [ "${nold:-0}" = "0" ]; then
    ok "$who 사본의 「Merging and applying a segment」 절에 head 를 대조하지 않는 옛 「이미 머지됨」 갈래가 없다"
  else
    bad "$who 사본의 「Merging and applying a segment」 절" "headRefOid 없는 옛 405 읽기·갈래 문면이 ${nold}줄 있다"
  fi
  # The lead's absence is read across the whole skill, not only its router
  # reference: the instruction must not reach the lead from any file it reads.
  if [ "$who" = "리드" ]; then
    nhalt=$(ap_all | grep -cF -- 'write a halt record' || true)
  else
    nhalt=$(grep -cF -- 'write a halt record' "$file" || true)
  fi
  if [ "${nhalt:-0}" = "0" ]; then
    ok "$who 사본은 라우터에게 halt 기록을 쓰라고 지시하지 않는다"
  else
    bad "$who 사본" "라우터가 쓸 수 없는 halt 기록을 쓰라는 지시가 ${nhalt}줄 있다"
  fi
  fsec=$(router_section "$file" '#### Re-dispatching the implementation after review findings')
  prompt=$(printf '%s\n' "$fsec" | grep -oE -- '-- implement -p "/cc-cmds:implement-unattended .*"$' | sort -u)
  check "$who 사본의 수정 재파견 절에 지시 문구가 한 벌 실린다" \
    "$(printf '%s\n' "$prompt" | grep -c -- '수정 대상: <리포트 절대 경로> 의 P0·P1')" "1"
  if [ -z "$fix_prompt" ]; then fix_prompt="$prompt"; else fix_prompt_rs="$prompt"; fi
  nlit=$(printf '%s\n' "$fsec" | grep -cF 'max_by((.["사이클"]' || true)
  if [ "${nlit:-0}" != "0" ]; then
    bad "$who 사본의 수정 재파견 절" "델타 리뷰 기준 선택 식을 다시 적었다"
  else
    ok "$who 사본의 수정 재파견 절은 델타 기준 선택 식을 다시 적지 않는다"
  fi
done
check "두 사본의 수정 재파견 지시 문구가 바이트 동일하다" "$fix_prompt_rs" "$fix_prompt"

# ---------------------------------------------------------------------------
# 6e-3a. The fix cycle reads the same two pieces every producer writes
#
# An implementation stage knows it is a fix cycle only by two pieces of its
# prompt, `수정 대상: ` and ` 의 P0·P1`. The router copies above write them,
# and so do the driver's two `fix_target` assignments; the common fix-cycle
# file is the one reader. A piece reworded on any side switches the start
# condition off without an error, so every side is pinned here. The common
# file is pointed at by the two unattended skills alone, carries no question
# or notification surface, and holds no copy of the passages its checker
# prompt names. The implementation skill carries the phase sentence, the
# start disposition and the end obligation, with the two spellings one writes
# and the other reads.
# ---------------------------------------------------------------------------
FC="$PLUGIN_ROOT/skills/_common/fix-cycle.md"
IU="$PLUGIN_ROOT/skills/implement-unattended/SKILL.md"
check "수정 대상 조각: run.sh 의 fix_target 대입 두 줄이 두 조각을 모두 싣는다" \
  "$(grep -cE -- 'fix_target=" · 수정 대상: \$[a-z_]+ 의 P0·P1"' "$DRIVER" || true)" "2"
fc_start=$(awk '/^## Start condition$/{on=1; next} on && /^## /{exit} on' "$FC" 2>/dev/null)
check "수정 대상 조각: 공통 파일의 시작 조건이 두 조각을 모두 싣는다" \
  "$(printf '%s\n' "$fc_start" | grep -F -- '수정 대상: ' | grep -cF -- ' 의 P0·P1' || true)" "2"
check "공통 fix-cycle 파일을 가리키는 파일은 두 무인 스킬뿐이다" \
  "$(cd "$repo_root" && grep -rl 'fix-cycle' plugins/cc-cmds/skills | LC_ALL=C sort | tr '\n' ' ')" \
  "plugins/cc-cmds/skills/implement-unattended/SKILL.md plugins/cc-cmds/skills/review-unattended/SKILL.md "
iu_15a=$(grep -F -- '- **1.5a — Discovery & classification (read-only)**' "$IU" 2>/dev/null || true)
for lit in \
  'identical to the base skill, with one exception' \
  'an item graded `반증됨(실패)` whose `반증 시 처리` reads `파킹`' \
  '「A parking item the document already grades `반증됨(실패)`」'
do
  check "1.5a 의 종단 등급 건너뜀이 파킹 항목을 예외로 둔다: ${lit}" \
    "$(printf '%s\n' "$iu_15a" | grep -cF -- "$lit" || true)" "1"
done
check "1.5a 가 가리키는 파킹 항목 정지 불릿이 있다" \
  "$(grep -cF -- '- **A parking item the document already grades `반증됨(실패)` is not measured again.**' "$IU" || true)" "1"
check "공통 fix-cycle 파일에 질문 면과 알림 면 문자열이 없다" \
  "$(grep -cE -- 'AskUserQuestion|question_form|EnterPlanMode|ExitPlanMode|PushNotification|notify\.sh|terminal-notifier' "$FC" 2>/dev/null || true)" "0"
fc_copies=0
for lit in \
  'There is no human-question surface.' \
  'Research is open: `WebFetch`' \
  '같은 커밋이 두 번 리뷰됐다' \
  '같은 파일 집합이 세 리뷰 연속 P0/P1 발견을 지녔다' \
  '발견의 파일 집합이 네 리뷰에 걸쳐 번갈아 나왔다' \
  '발견의 사례가 아니라 그 부류를 고친다'
do
  n=$(grep -cF -- "$lit" "$FC" 2>/dev/null || true)
  fc_copies=$((fc_copies + ${n:-0}))
done
check "공통 fix-cycle 파일에 질문 면 부재 불변식·조사 문단·정체 지시 문구의 사본이 없다" \
  "$([ -f "$FC" ] && echo "$fc_copies" || echo 없음)" "0"
IFS= read -r fix_phase_s <<'EOF'
A dispatch whose scope directive carries `수정 대상:` is process B whenever a plan row that has not been voided exists, even when that plan's `Scope:` line names a different report.
EOF
check "구현 무인 스킬의 국면 판정에 수정 파견의 프로세스 B 문장이 한 줄 있다" \
  "$(grep -cF -- "$fix_phase_s" "$IU" || true)" "1"
iu_start=$(grep -F -- '**Start disposition — what an earlier turn left in the worktree.**' "$IU" || true)
iu_end=$(grep -F -- '**End obligation — process B leaves none of its files in `git status --short`.**' "$IU" || true)
check "구현 무인 스킬에 시작 처분과 끝 의무 문장이 있다" \
  "$([ -n "$iu_start" ] && echo 시작)/$([ -n "$iu_end" ] && echo 끝)" "시작/끝"
check "끝 의무가 보존 경로= 조각을 쓰고 시작 처분이 그것을 읽는다" \
  "$(printf '%s\n' "$iu_end" | grep -cF -- '`보존 경로=<path>,<path>`' || true)/$(grep -cF -- 'the `보존 경로=` piece of its `**관측 상세**`' "$IU" || true)" "1/1"
check "프로세스 A 가 물려받은 변경: 줄을 쓰고 프로세스 B 가 그것을 읽는다" \
  "$(grep -cF -- 'one `물려받은 변경:` line' "$IU" || true)/$(grep -cF -- 'the plan'"'"'s `물려받은 변경:` line marks `되돌림`' "$IU" || true)" "1/1"
check "보존 경로= 와 물려받은 변경: 은 구현 무인 스킬에서 한 꼴로만 쓰인다" \
  "$(grep -cE -- '보존경로|보존 경로 ?:|보존 경로 =|물려받은변경|물려받은 변경 ?=' "$IU" || true)" "0"

# ---------------------------------------------------------------------------
# 6e-3b. Routing after an implementation is carried by BOTH router copies
#
# A process A that only emitted its plan ends `정상 완료` exactly as a process B
# does, and the routers used to send either straight to a review — so a branch
# with no commit was reviewed, the review stopped, and the night waited on a
# person. The literals below are the subsection that branches on
# `implement_next[]`'s `다음` instead: the sentence that holds a review to
# `리뷰`, the four values, and the three cone reasons. Only the lead's copy has
# a snapshot key table, so its row is pinned there; only the shift answers a
# halt record, so the empty-target branch and its item are pinned there.
# ---------------------------------------------------------------------------
in_head='#### Routing a segment after its implementation ends `정상 완료`'
in_sec_ap=""; in_sec_rs=""
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  check "$who 사본에 구현 뒤 라우팅 절 표제가 한 줄 있다" \
    "$(grep -cxF -- "$in_head" "$file" || true)" "1"
  sec=$(router_section "$file" "$in_head")
  for lit in \
    '`implement_next[]`' \
    '**Do not dispatch a review for a segment whose element reads a `다음` other than `리뷰`.**' \
    '- **`리뷰`** →' \
    '- **`구현`** →' \
    '- **`사람`** →' \
    '- **`판정 불가`** →' \
    "\`'사유=구현 재파견 거절'\`" \
    "\`'사유=무커밋 구현 한도'\`" \
    "\`'사유=구현 산출 판정 불가'\`"
  do
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 구현 뒤 라우팅 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 구현 뒤 라우팅 절" "「${lit}」이 없다"
    fi
  done
  if [ -z "$in_sec_ap" ]; then in_sec_ap="$sec"; else in_sec_rs="$sec"; fi
done
check "두 사본의 구현 뒤 라우팅 절이 바이트 동일하다" "$in_sec_rs" "$in_sec_ap"
check "리드 사본의 키 표가 implement_next[] 행을 싣는다" \
  "$(grep -c -- '^| `implement_next\[\]` |' "$AP_ROUTER" || true)" "1"
check "리드 사본의 키 표가 refutation_next[] 행을 싣는다" \
  "$(grep -c -- '^| `refutation_next\[\]` |' "$AP_ROUTER" || true)" "1"

# 리뷰가 `정상 완료` 로 끝난 뒤의 라우팅 절. 두 사본이 같은 바이트이고, 대기 신호와
# 그 뒤의 세 갈래를 싣는다. 대기 판정의 `리뷰 HEAD` 줄 정규식은 게이트 변수와 라우터의
# 크래시 복구 탐침이 같은 바이트다 — 한쪽만 바뀌면 복구 리포트를 두고 두 판정이 갈린다.
cd_head='#### Routing a segment after its review ends `정상 완료`'
cd_sec_ap=""; cd_sec_rs=""
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  check "$who 사본에 리뷰 뒤 사이클 기록 절 표제가 한 줄 있다" \
    "$(grep -cxF -- "$cd_head" "$file" || true)" "1"
  sec=$(router_section "$file" "$cd_head")
  for lit in \
    '`cycle_due[]`' \
    '**A segment with a `cycle_due[]` element is handled through it first.**' \
    'exactly one line-anchored `리뷰 HEAD` line' \
    '`다음=게시`' \
    '`리뷰 기록 거절`'
  do
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 리뷰 뒤 사이클 기록 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 리뷰 뒤 사이클 기록 절" "「${lit}」이 없다"
    fi
  done
  if [ -z "$cd_sec_ap" ]; then cd_sec_ap="$sec"; else cd_sec_rs="$sec"; fi
done
check "두 사본의 리뷰 뒤 사이클 기록 절이 바이트 동일하다" "$cd_sec_rs" "$cd_sec_ap"
check "리드 사본의 키 표가 cycle_due[] 행을 싣는다" \
  "$(grep -c -- '^| `cycle_due\[\]` |' "$AP_ROUTER" || true)" "1"
cd_ere=$(sed -n "s/^GATE_REVIEW_HEAD_LINE_ERE='\(.*\)'\$/\1/p" "$repo_root/plugins/cc-cmds/orchestrator/gate.sh")
check "게이트의 리뷰 HEAD 줄 정규식이 한 번 정의된다" "$(printf '%s\n' "$cd_ere" | grep -c . || true)" "1"
check "라우터의 크래시 복구 탐침이 게이트의 리뷰 HEAD 줄 정규식과 같은 바이트다" \
  "$(grep -cF -- "'$cd_ere'" "$repo_root/plugins/cc-cmds/skills/autopilot-router-shift/references/review-crash.md" || true)" "1"
unset cd_head cd_sec_ap cd_sec_rs cd_ere

# push 전 검사가 부하로 끝난 커밋을 다시 검사하는 절. 두 사본이 같은 바이트이고, 게이트가
# 기록을 알아보는 스텝 문구를 스킬 문서가 그대로 쓴다 — 한쪽만 바뀌면 부하 대기가 사람을
# 기다리는 중단으로 세이고 아무도 다시 검사하지 않는다.
rk_head='#### Checking a commit again after its check ended on load'
rk_sec_ap=""; rk_sec_rs=""
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  check "$who 사본에 부하 재검사 절 표제가 한 줄 있다" \
    "$(grep -cxF -- "$rk_head" "$file" || true)" "1"
  sec=$(router_section "$file" "$rk_head")
  for lit in \
    '`recheck_next[]`' \
    '**The element comes before every other value of its segment.**' \
    '**Never push the branch yourself, even when `원격 단계` reads `push 필요`**' \
    '- **`재검사`** →' \
    '- **`대기`** →' \
    '- **`판정 불가`** →' \
    "\`'재검사 대기=<세그먼트>[,<세그먼트>…]'\`"
  do
    nlit=$(printf '%s\n' "$sec" | grep -cF -- "$lit" || true)
    if [ "${nlit:-0}" != "0" ]; then
      ok "$who 사본의 부하 재검사 절이 「${lit}」을 싣는다"
    else
      bad "$who 사본의 부하 재검사 절" "「${lit}」이 없다"
    fi
  done
  if [ -z "$rk_sec_ap" ]; then rk_sec_ap="$sec"; else rk_sec_rs="$sec"; fi
done
check "두 사본의 부하 재검사 절이 바이트 동일하다" "$rk_sec_rs" "$rk_sec_ap"
check "리드 사본의 키 표가 recheck_next[] 행을 싣는다" \
  "$(grep -c -- '^| `recheck_next\[\]` |' "$AP_ROUTER" || true)" "1"
rk_step='push 전 검사 부하 대기'
for f in orchestrator/liveness.sh skills/_common/fix-cycle.md skills/_common/pipeline-sidecar.md \
         skills/autopilot-router-shift/references/recheck.md; do
  if grep -qF -- "$rk_step" "$PLUGIN_ROOT/$f"; then
    ok "부하 대기 기록의 스텝 문구가 ${f} 에 있다"
  else
    bad "부하 대기 기록의 스텝 문구" "「${rk_step}」이 ${f} 에 없다"
  fi
done
# 부하로 실패했다가 통과한 항목은 시험 범위 줄에 남는다. 세 문서가 각자 그 옮김을 적는다.
for f in skills/_common/fix-cycle.md skills/implement-unattended/SKILL.md \
         skills/review-unattended/SKILL.md; do
  n=$(grep -F -- '부하 실패 뒤 통과 — <항목>' "$PLUGIN_ROOT/$f" \
        | grep -F -- 'verbatim onto the `**시험 범위**` line' | grep -c . || true)
  check "${f} 가 부하 실패 뒤 통과 줄을 시험 범위로 옮긴다" "$([ "${n:-0}" -ge 1 ] && echo 예 || echo 아니오)" "예"
done
unset rk_head rk_sec_ap rk_sec_rs rk_step
ha_sec=$(router_section "$RS_CORPUS" "#### Handing on a person's answer to a halt")
for lit in \
  '| `빈-대상` | 7 |' \
  '7. **A review that stopped on an empty target is answered by an implementation or a park — no session is re-attached.**' \
  "- **\`구현 재파견\`** → dispatch the segment's implementation" \
  "\`'사유=빈 대상 리뷰 정지'\`"
do
  nlit=$(printf '%s\n' "$ha_sec" | grep -cF -- "$lit" || true)
  if [ "${nlit:-0}" != "0" ]; then
    ok "교대 사본의 중단 답 넘김 절이 「${lit}」을 싣는다"
  else
    bad "교대 사본의 중단 답 넘김 절" "「${lit}」이 없다"
  fi
done

# ---------------------------------------------------------------------------
# 6e-4. The merge-order sentences are byte-identical in BOTH router copies
#
# The two copies are not compared whole — their paragraphs already differ in
# parentheses and wording — so each sentence that carries the second kind of
# ordering is pinned on its own: the dependency condition that reads `선행`
# alone, the planning rule over both lists, the merge that waits for an empty
# `머지 대기`, the 405 disposition that never brings the base into the branch,
# and the disposition of the gate's planning-order refusal — a deferred slice
# cuts no branch, that refusal is a wait rather than an ending, and a slice
# planned again reuses the branch and worktree an earlier pass made. Each
# literal must occur exactly once in each copy, which is what makes the two
# byte-identical without comparing the paragraphs around them. A literal under a
# heading both copies share is searched inside that section; the dependency
# sentence sits under different headings in the two copies and is counted over
# the whole file. The clause that chooses which live stage to wait on belongs
# to the lead copy alone, which holds its wait itself: a shift waits in no
# turn, ends with one `대기`, and the gate wakes its successor on whichever
# live stage leaves first, so the shift's copy says it picks none and carries
# no foreground stage wait.
# ---------------------------------------------------------------------------
mo_count() {  # mo_count <text> <literal> — occurrences, not lines
  printf '%s\n' "$1" | grep -oF -- "$2" | wc -l | tr -d ' '
}
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  for spec in \
    '|The **dependency** condition reads `선행` alone — implementation precedence, a predecessor that has not landed. A predecessor named only in `머지 순서` does not hold back the dispatch; it holds back the merge alone (see 「Merging and applying a segment」).' \
    '#### Planning the segments|That value is the dispatch floor'"'"'s own landing judgment, and it covers both a segment whose last `segment` row is `머지됨` or `완료` and one parked after a `머지됨` — unless that merge still owed this run its apply.' \
    '#### Planning the segments|**A slice is planned when two conditions hold together**: every `선행` token'"'"'s predecessor reads `"착지": true` in its `segments[]` entry, and every `머지 순서` token of the slice — read from the snapshot'"'"'s `슬라이싱.세그먼트[]`, because a slice with no row yet is not in `segments[]` — already has a `segment` row.' \
    '#### Planning the segments|A slice whose `선행` is `없음` and whose `머지 순서` tokens all have rows is planned and dispatched at once, cut from the current base.' \
    '#### Planning the segments|**A slice whose `슬라이싱` entry reads `"착지 행": true` and that has no `segments[]` entry is brought in, not built**: the manifest carries a `선행 착지` row for it, so issue call 3 alone at once, whatever its `선행` and `머지 순서` read — no `git fetch` and no `git worktree add -b` — with `--target` the entry'"'"'s `대상`, or the alias whose `home` is `예` in `targets[]` when `대상` is empty, and `워크트리=` the entry'"'"'s `워크트리`, or `-` when it is empty; the act writes the slice'"'"'s own `상태=머지됨 · 출처=매니페스트` row and no planned row, so do not dispatch it, and its dependents are planned by the rule above once its `segments[]` entry reads `"착지": true`. A refusal with exit 3 here ends the shift as the predecessor import'"'"'s refusal below does.' \
    '#### Planning the segments|A `머지 순서` token with no row yet (that slice still waits on its own `선행`) defers the slice until the row appears, and a slice carrying both lists follows the same product: with D `선행` A and D `머지 순서` C, D waits for C'"'"'s row even after A has landed.' \
    '#### Planning the segments|Planned earlier, the slice is refused with exit 2 by the floor that requires every token to name a segment this ledger knows.' \
    '#### Planning the segments|The two imports below — a predecessor an earlier run already merged, and one the manifest'"'"'s `선행 착지` row names — apply to a `머지 순서` token as well, and the planning act writes that predecessor'"'"'s row itself; without them the row would never appear and the slice would never be planned.' \
    '#### Planning the segments|With C `머지 순서` B and B `선행` A, B is planned after A lands, and C is planned once B'"'"'s row exists and runs alongside B.' \
    '#### Planning the segments|Pass no `머지 순서` on the planning row: the gate writes it from the declaration and carries it forward.' \
    '#### Planning the segments|A slice the planning rule below defers gets none of the three calls — no `git fetch` and no `git worktree add -b` either — until that rule plans it.' \
    '#### Planning the segments|**A refusal with exit 2 saying a token 「is declared in the frozen document and has no segment row on this ledger yet」 is a deferral, not an ending**: write nothing, make no `사유=중단` handoff, say nothing of a new run, and plan the same slice again once that token has a row.' \
    '#### Planning the segments|Any other refusal with exit 2 naming a predecessor that no ledger shows landed — a slice the document does not declare, or one whose `레포` is not a target of this run — is the same ending: a run cannot gain a `선행 착지` row after its kickoff, so say in the handoff that a new run with that row is what plans the slice.' \
    '#### Planning the segments|When an earlier pass already made the slice'"'"'s derived branch and worktree (the `슬라이싱` entry'"'"'s branch and worktree), planning it again does not cut them a second time: skip calls 1 and 2 and issue call 3 alone.' \
    '#### Merging and applying a segment|**Whatever the review policy, merge a segment only when its snapshot `머지 대기` is empty.** A non-empty `머지 대기` names the predecessors, by `선행` or `머지 순서`, that have not landed yet: do other work, or wait as 「Waiting on a stage」 chooses.' \
    '#### Merging and applying a segment|A refusal with exit 3 that names such a predecessor and its `상태` means the same — wait — whether the refused act was the merge or another act leaving the worktree whose grade the gate could not read; it is not **Any other cause** below, and nothing is written for the refusal itself.' \
    '#### Merging and applying a segment|**A direct predecessor in `머지 대기` whose last `segment` row is `park` parks this segment too, and this segment'"'"'s own rows have to say so**, because the predecessor'"'"'s cone does not record why this one stopped: when nothing is left on it but the merge and what follows the merge (a deferred review, an apply) and it has no cause of its own, write its `park` row (with the plan row'"'"'s `선행`), then `act --kind blocked -- 스코프=cone 원인=막힘 '"'"'사유=선행 park'"'"' '"'"'근거=머지 대기 <those predecessors>'"'"' '"'"'앵커 세그먼트=<id>'"'"' '"'"'미완 선행=<those predecessors, comma-joined>'"'"'`.' \
    '#### Merging and applying a segment|In a chain start from the predecessor'"'"'s side, since the gate takes a `미완 선행` token only while that predecessor'"'"'s last row is `park`. Write neither row again when both already stand, and only the cone row when the `park` row stands alone. Read the way back from the snapshot each time, never from a change you saw happen: a segment whose `segments[]` `사람 park` is `false` and that has a `cone_blocks[]` element whose `reason` is `선행 park` goes back to `상태=실행중` with a `segment` row, and its `다음` is read again, once no predecessor its `머지 대기` names reads `park` as its `segments[]` `상태` — an empty `머지 대기` included, as after the predecessor landed. Put every such segment back before you settle the termination clauses.' \
    '#### Merging and applying a segment|**A segment whose `사람 park` is `true` stays `park` when its predecessors are released**, because a person'"'"'s answer may be what stopped it: write no `미완 선행` cone for it, and settle the termination clauses without putting it back. It goes back to `상태=실행중` only when a person, asked with a `사람-결정` on that segment after its `park` row, answered to resume it, and that row carries `'"'"'재개 승인=<승인 id>'"'"'`; the gate refuses the cone and any other such row with exit 3. When the answer that may have stopped it did not direct a stop and its predecessors are released, ask that question; a segment that already took its two such questions of the run stays `park`.' \
    '#### Merging and applying a segment|Never merge or rebase the moved base into a branch yourself: only a `베이스 해소` dispatch does that, and what it adds is reviewed before it merges.'
  do
    head=${spec%%|*}; lit=${spec#*|}
    if [ -n "$head" ]; then
      text=$(router_section "$file" "$head"); where="「${head#'#### '}」 절"
    else
      text=$(cat "$file"); where="파일 전체"
    fi
    n=$(mo_count "$text" "$lit")
    if [ "$n" = "1" ]; then
      ok "$who 사본의 ${where}에 머지 순서 문장이 한 번 실린다 — 「${lit:0:60}…」"
    else
      bad "$who 사본의 ${where} — 머지 순서 문장" "「${lit:0:60}…」이 ${n}번 있다 (기대 1)"
    fi
  done
done
mo_wait='When nothing is dispatchable or mergeable and two or more segment stages are live, wait (`gate.sh wait --segment <id> --timeout 540`) on the earliest-declared live segment among those named in some segment'"'"'s `머지 대기`; if none is named, on the earliest-declared live segment. On exit 13 or when that stage ends, take a fresh snapshot and route every stage that has left `live_stages[]` before waiting again.'
mo_pick='on the earliest-declared live segment among those named in some segment'"'"'s `머지 대기`; if none is named, on the earliest-declared live segment.'
mo_none='When nothing is dispatchable or mergeable and two or more segment stages are live, end with the same single `대기`: you do not pick a segment to wait on.'
check "리드 사본에 대기할 세그먼트를 고르는 문장이 한 번 실린다" "$(mo_count "$(cat "$AP_ROUTER")" "$mo_pick")" "1"
check "교대 사본에는 대기할 세그먼트를 고르는 문장이 없다" "$(mo_count "$(cat "$RS_CORPUS")" "$mo_pick")" "0"
check "교대 사본의 「Waiting on a stage」 절에 고르지 않고 대기로 끝낸다는 문장이 한 번 실린다" \
  "$(mo_count "$(router_section "$RS_CORPUS" '### Waiting on a stage')" "$mo_none")" "1"
check "교대 사본에는 포그라운드 스테이지 대기 문장 전체가 없다" "$(mo_count "$(cat "$RS_CORPUS")" "$mo_wait")" "0"
check "리드 사본에는 포그라운드 대기 문장 전체가 없다" "$(mo_count "$(cat "$AP_ROUTER")" "$mo_wait")" "0"

# A merged pull request a `머지 입양` row hands the run is routed by the same
# sentences in BOTH router copies: how its slice is planned and first reviewed,
# what its review line carries, how `입양 종결` closes it, how a fix records the
# obligation before it merges and goes on to merge when a base resolution brings
# it back with the obligation already closed, and how termination condition 12 holds it. Each is counted once over the whole copy, so a copy
# that drops or rewords one of them fails here.
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  for lit in \
    '**A slice whose `슬라이싱` entry carries `머지 입양` is a pull request merged outside this run**' \
    'Pass no `리뷰 정책` on its planning row either way: the planning act resolves the policy to `선리뷰후머지` itself, and the gate refuses any first row of the segment other than that `--from-declaration` act or a `park`.' \
    'the line names the adopted pull request'"'"'s URL instead of a branch and carries `--base-sha <분기점> --merged <머지 커밋> --judge-head <워크트리 HEAD>`' \
    '- **`입양 종결`** → a segment a `머지 입양` row adopted passed its review with no commit over its base.' \
    '**A segment a `머지 입양` row adopted records `act --kind obligation` before it merges, and does not merge when that act is refused.**' \
    '**A refusal that says the obligation is already closed (`this review obligation is already closed`) is not a refusal to merge on**: the segment fulfilled it on an earlier arrival at `머지` and came back after a base resolution' \
    '→ 「Merging and applying a segment」. On a segment a `머지 입양` row adopted, record `act --kind obligation` before the merge, and do not merge when that act is refused — except a refusal that says the obligation is already closed, which means an earlier arrival at `머지` fulfilled it before a base resolution: then merge without recording it again.' \
    'A segment a `머지 입양` row adopted carries an element too, with or without a `cycle` row, until its `완료` row.' \
    '**A segment a `머지 입양` row adopted is held the same way, whatever its review policy, from the moment it is planned**' \
    '**Its refusal (exit 3) parks the segment, not the shift**, and its text ends with the refusal'"'"'s class.' \
    'When the entry carries `입양` too, its branch and worktree are the earlier run'"'"'s and may hold that run'"'"'s uncommitted or unpushed fix, so the refusal removes and deletes nothing: on `거절 부류: 재시도 가능` issue call 3 alone once more, and a refusal with no class, first or second, is the paragraph above'"'"'s and ends the shift as that paragraph says.' \
    'Otherwise, on `거절 부류: 재시도 가능` take call 1,' \
    '`gate.sh exec … --target <대상> --surface 워크트리쓰기 --destructive -- git branch -D <슬라이싱 의 브랜치>`, call 2 and call 3 again once, in that order — the removal leaves the branch the first call 2 cut' \
    'Either way, on a second refusal, on `거절 부류: 영구`, or when call 1 or 2 fails, write `act --kind segment --target <대상> --segment <id> -- 상태=park 워크트리=<워크트리> 선행=없음` and a `blocked` row saying why, and go on with the shift.'
  do
    check "$who 사본에 머지 입양 문장이 한 번 실린다 — 「${lit:0:50}」" "$(mo_count "$(cat "$file")" "$lit")" "1"
  done
  # The merged-request refusal parks the one segment; the sentence that ended
  # the whole shift on it must not come back in either copy.
  check "$who 사본에 머지 입양 계획 거절로 시프트를 끝내던 옛 문장이 없다" \
    "$(mo_count "$(cat "$file")" 'before its planned row; on its refusal (exit 3) write nothing more and end the shift with a `사유=중단` handoff.')" "0"
  # The removal and branch deletion of the retry belong to a branch this run's
  # call 2 cut; a refusal sentence that applies them to a paired segment, whose
  # branch and worktree are an earlier run's, must not come back.
  check "$who 사본에 짝 세그먼트에도 제거 재시도를 걸던 옛 문장이 없다" \
    "$(mo_count "$(cat "$file")" 'its text ends with the refusal'"'"'s class: on `거절 부류: 재시도 가능` take call 1,')" "0"
done
# The two refusal classes the router branches on are the gate's own words: a
# gate that drops or rewords a class token leaves the router reading nothing.
check "게이트가 머지 입양 계획 거절에 재시도 가능 부류를 낸다" \
  "$(mo_count "$(cat "$GATE")" '— 거절 부류: 재시도 가능"')" "4"
check "게이트가 머지 입양 계획 거절에 영구 부류를 낸다" \
  "$(mo_count "$(cat "$GATE")" '— 거절 부류: 영구"')" "11"
# The kickoff reads a named pull request's state before the entry judgment and
# takes a `reviewer` judgment again when a merged one can be adopted: without
# both, a request to review a merged pull request after the fact lands on the
# reviewer path, which writes no `머지 입양` row.
for lit in \
  '**A merged pull request the intent names is read before the judgment, not after it.**' \
  'A judgment that still writes `reviewer` is taken again like a schema violation, compared with `jq -e '"'"'.run_profile != "reviewer"'"'"' <plan file>` as the delivery key is.' \
  'take the state Step 1 item 3 read before the entry judgment'
do
  check "autopilot SKILL 에 머지된 PR 엔트리 판정 문장이 한 번 실린다 — 「${lit:0:50}」" \
    "$(mo_count "$(cat "$AP_SKILL")" "$lit")" "1"
done
# The planning-order refusal is consumed by the router, not only written by the
# gate: the copies quote the gate's own words, so a gate rewording that leaves
# the router text behind fails here, and the broad sentence that sent this
# refusal to `사유=중단` and a new run must not come back in either copy.
mo_defer='is declared in the frozen document and has no segment row on this ledger yet'
check "게이트가 계획 순서 거부 문면을 낸다" "$(mo_count "$(cat "$GATE")" "$mo_defer")" "1"
mo_old='A refusal with exit 2 naming a predecessor that no ledger shows landed is the same ending: a run cannot gain a `선행 착지` row after its kickoff, so say in the handoff that a new run with that row is what plans the slice.'
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  check "$who 사본의 계획 절이 게이트의 계획 순서 거부 문면을 인용한다" \
    "$(mo_count "$(router_section "$file" '#### Planning the segments')" "$mo_defer")" "1"
  check "$who 사본에 계획 순서 거부를 새 런으로 보내던 옛 문장이 없다" \
    "$(mo_count "$(cat "$file")" "$mo_old")" "0"
done
# The dispatch-site comparison of the declared set is consumed by both router
# copies in the same words: the first implementation dispatch, the three places
# its exit 3 is read, the byte-for-byte copy of `선언 파일`, the rows that take
# no set after a declaration-planned row, and the re-attachment's refusal. The
# sentences are read outside fenced blocks, so a copy that only quotes them in
# an example does not pass. The template's `'선언 파일 집합=<CSV>'` argument
# stays: a run without a declaration still passes the set on its planning row.
unfenced() { awk '/^```/ { f = !f; next } !f' "$1"; }
dx_first='**A segment'"'"'s first implementation dispatch uses the form 「Re-dispatching the implementation after review findings」 shows, with `사이클 1` and without `· 수정 대상: …`**, and its `· 선언 파일:` value is the segment'"'"'s `segments[]` element'"'"'s `선언 파일` byte for byte.'
dx_refuse='**An exit 3 whose refusal text names 「파견 자리 대조」 is the dispatch-site comparison, on any implementation dispatch** — the first one, the `구현` branch or the re-dispatch after review findings: write a segment `park` row and a `스코프=cone` block with `'"'"'사유=구현 재파견 거절'"'"'` and the refusal text in `근거`, and dispatch its implementation no more.'
dx_copy='**`· 선언 파일: <files>` is the segment'"'"'s `segments[]` element'"'"'s `선언 파일`, copied byte for byte**'
dx_fromdecl='**A segment planned with `--from-declaration` takes no `선언 파일 집합` on any later row either.**'
dx_resume='**A `--resume` act'"'"'s exit 3 whose refusal text names 「파견 자리 대조」** is handled as the `구현` branch handles a refused implementation'
check "게이트가 파견 자리 대조 거절 문면을 낸다" \
  "$( [ "$(mo_count "$(cat "$GATE")" '파견 자리 대조 — ')" -ge 1 ] && printf 있음 || printf 없음)" "있음"
for pair in "리드:$AP_ROUTER" "교대:$RS_CORPUS"; do
  who=${pair%%:*}; file=${pair#*:}
  body=$(unfenced "$file")
  check "$who 사본에 첫 구현 파견의 형식 문장이 한 번 실린다" "$(mo_count "$body" "$dx_first")" "1"
  check "$who 사본에 파견 자리 대조 거절 문장이 세 자리에 실린다" "$(mo_count "$body" "$dx_refuse")" "3"
  check "$who 사본에 선언 파일 값을 바이트 그대로 옮긴다는 문장이 한 번 실린다" "$(mo_count "$body" "$dx_copy")" "1"
  check "$who 사본에 선언 계획 세그먼트의 뒤 행은 집합을 넘기지 않는다는 문장이 한 번 실린다" "$(mo_count "$body" "$dx_fromdecl")" "1"
  check "$who 사본에 재부착 행위의 대조 거절 문장이 한 번 실린다" "$(mo_count "$body" "$dx_resume")" "1"
  check "$who 사본의 세그먼트 행위 틀이 선언 파일 집합 인자를 그대로 싣는다" \
    "$(mo_count "$(cat "$file")" "'선언 파일 집합=<CSV>'")" "1"
done
check "교대 사본에 운반 행위의 대조 거절 문장이 한 번 실린다" \
  "$(mo_count "$(unfenced "$RS_SKILL")" '**A carry act (`--carry-answer`) refused this way is not the carry table'"'"'s `3` either**: write the same two rows, and do not carry that answer again in this run.')" "1"
# A free-text answer the segment goes on from is told from one that stopped it
# only by the `segment` row the shift writes after spending it, so the shift's
# body, which every shift loads, has to ask for that row.
check "교대 본문에 자유 입력 답을 소비한 뒤 진행 행을 쓰라는 문장이 한 번 실린다" \
  "$(mo_count "$(unfenced "$RS_SKILL")" '**After `자유 입력 소비`, unless the answer directs a stop now or later, write the `segment` row the gate'"'"'s output names**: without it a later `park` reads as the person'"'"'s stop.')" "1"
# The carry table's own file says it too, in a paragraph right after the table,
# because item 8 of the halt-answer files hands every carry exit to that table.
ha1_file="$PLUGIN_ROOT/skills/autopilot-router-shift/references/halt-answer-1.md"
ha1_carry='**A carry act'"'"'s exit 3 naming 「파견 자리 대조」** is not the table'"'"'s `3`: write the `구현` branch'"'"'s segment `park` row and cone block, and do not carry that answer again in this run.'
check "운반 종료 표 파일에 운반 행위의 대조 거절 문장이 한 번 실린다" \
  "$(mo_count "$(unfenced "$ha1_file")" "$ha1_carry")" "1"
check "운반 대조 거절 문단은 운반 종료 표 바로 뒤에 있다" \
  "$(awk '/^ *\| `18` \|/ { t = NR } t && NR == t + 2 { print (index($0, "**A carry act'"'"'s exit 3 naming") ? "표 뒤" : "다른 자리"); exit }' "$ha1_file")" "표 뒤"
check "리드 사본의 계획 시점 문장이 선언 런과 선언 없는 런을 나눈다" \
  "$(mo_count "$(unfenced "$AP_ROUTER")" '`선언 파일 집합` is likewise carried at planning time by the router — it is the sole input to "did this segment touch a file outside its declaration", which git cannot answer at all. On a `--from-declaration` run the gate carries it from the document instead, and the router passes none.')" "1"

# ---------------------------------------------------------------------------
# 6e-5. The review stage checks its own report with `report-check`
#
# The gate records a report's shape on the `cycle` row and refuses nothing on
# it, so the only place a malformed report is repaired is the review stage
# that wrote it. The sentences below are that loop, in the ordinary Step 5 and
# in the recovery arm: the verb and its spelling, the two-round cap, the gate
# failure that ends without editing, and the two edits that are never made — a
# summary bent to the items, and a review HEAD line invented for a recovery.
# The verb's verdict line is quoted from the gate, so a rewording of either
# side fails here.
# ---------------------------------------------------------------------------
RU_SKILL="$PLUGIN_ROOT/skills/review-unattended/SKILL.md"
RU_RECOVER="$PLUGIN_ROOT/skills/review-unattended/references/recovery-arm.md"
rc_verdict='report-check: 불일치 <n>'
check "게이트가 report-check 의 판정 줄을 낸다" \
  "$(mo_count "$(cat "$GATE")" "printf 'report-check: 불일치 %s")" "1"
for pair in "Step 5:$RU_SKILL" "복구 팔:$RU_RECOVER"; do
  who=${pair%%:*}; file=${pair#*:}
  for lit in \
    'gate.sh report-check --manifest "$CC_PIPELINE_MANIFEST" --report <' \
    "$rc_verdict" \
    'at most two rewrites, then' \
    'Never edit the summary counts to match the items' \
    'Nothing here halts.'
  do
    case "$who:$lit" in
      'Step 5:Never edit the summary counts to match the items') lit='Never edit the `발견 요약` counts to match the items' ;;
    esac
    check "$who 의 report-check 고리가 「${lit:0:50}」 을 싣는다" "$(mo_count "$(cat "$file")" "$lit")" "1"
  done
done
check "Step 5 의 report-check 고리는 게이트 실패를 고치지 않고 끝낸다" \
  "$(mo_count "$(cat "$RU_SKILL")" 'is the gate failing, not the report: end the stage without editing')" "1"
check "복구 팔은 복구 리포트에 리뷰 HEAD 줄을 지어 넣지 않는다" \
  "$(mo_count "$(cat "$RU_RECOVER")" 'never write a `리뷰 HEAD` line into a recovered report')" "1"

# ---------------------------------------------------------------------------
# 6e-5b. An unattended P0 stands on reproduction evidence
#
# The template owns the evidence grammar and its encoding, the reviewer package
# owns what a reviewer brings and the evidence check, and the unattended skill
# owns the lead's run in a disposable directory and the one demotion rule that
# every path takes. Each sentence below is written once in its owning file, so
# a second copy that drifts, or a rewording that drops the interactive
# exclusion, fails here.
# ---------------------------------------------------------------------------
RV_TPL="$PLUGIN_ROOT/skills/review/references/02-review-report-template.md"
RV_PKG="$PLUGIN_ROOT/skills/review/references/01-reviewer-context-package.md"
for spec in \
  "템플릿:$RV_TPL:## P0 Reproduction Evidence — review-unattended only" \
  "템플릿:$RV_TPL:"'원문의 `\` 를 먼저 모두 `\\` 로 두 배로 하고, 그다음 `*` 를 모두 `\*` 로 쓴다' \
  "템플릿:$RV_TPL:"'다시 돌리는 쪽은 `재현 명령` 값과 `재현 스크립트` 본문 줄을 왼쪽부터 읽어 `\\` 를 `\` 로, `\*` 를 `*` 로 풀고 그 밖의 글자는 그대로 두어 돌린다' \
  "템플릿:$RV_TPL:"'본문 줄은 돌린 파일의 한 줄마다 하나이고, 공백 여섯 개와 `|` 뒤에 그 줄을 아래 부호화로 옮겨 적는다' \
  "템플릿:$RV_TPL:"'대화형 `/review`·`/review-lite` 는 이 절의 문법을 쓰지 않는다 — 대화형도 템플릿을 읽지만 이 절의 요건은 무인 리뷰에만 걸린다' \
  "템플릿:$RV_TPL:"'재현 근거 하위 불릿과 `강등` 줄은 review-unattended 만 쓰고, 대화형 리드는 쓰지 않는다' \
  "템플릿:$RV_TPL:근거 없음으로 P1 로 옮긴 상속 항목은 옮긴 절의 수로 센다" \
  "리뷰어 패키지:$RV_PKG:**(Unattended review only) P0 reproduction evidence.**" \
  "리뷰어 패키지:$RV_PKG:리뷰어는 재현을 돌리지 않는다" \
  "리뷰어 패키지:$RV_PKG:"'`재현 명령` 에는 게이트로 감싼 줄이 아니라 자리표시자 꼴의 레시피 줄을 적는다' \
  "리뷰어 패키지:$RV_PKG:강등 재료: " \
  "리뷰어 패키지:$RV_PKG:"'**(Unattended review only) Evidence of a `critical` finding.**' \
  "리뷰어 패키지:$RV_PKG:**(Unattended review only) Evidence of an inherited P0.**" \
  "리뷰어 패키지:$RV_PKG:"'무인 리뷰의 `critical` 은 재현 레시피나 예외 근거를 달고 오거나 `high` 로 낸다' \
  "리뷰어 패키지:$RV_PKG:**(Unattended review only) Evidence check.**" \
  "리뷰어 패키지:$RV_PKG:근거 판정: " \
  "무인 스킬:$RU_SKILL:**실행 전 점검**" \
  "무인 스킬:$RU_SKILL:"'리뷰 HEAD 의 추적 파일은 파이프 없는 단순 명령 셋으로 `tree` 에 푼다' \
  "무인 스킬:$RU_SKILL:"'재현 행위의 argv 는 `env -i PATH=<리드 셸의 PATH 값> HOME=<$REPRO_DIR 의 절대 경로>/home TMPDIR=<$REPRO_DIR 의 절대 경로>/tmp LANG=<리드 셸의 LANG 값> <결속한 재현 명령>`' \
  "무인 스킬:$RU_SKILL:후보당 실행 세 번, 한 리뷰 라운드의 재현 실행 시간 합계 60분" \
  "무인 스킬:$RU_SKILL:거절·점검 대응표." \
  "무인 스킬:$RU_SKILL:근거 판정 기각: " \
  "무인 스킬:$RU_SKILL:강등 처분 — one rule for every path." \
  "무인 스킬:$RU_SKILL:근거 없음으로 P1 로 옮긴 상속 항목은 옮긴 절의 수로 센다" \
  "무인 스킬:$RU_SKILL:이 재집계는 요약 수를 항목에 맞춰 고치는 일이 아니다" \
  "복구 팔:$RU_RECOVER:The synthesis carries Step 5's P0 reproduction evidence rules with it." \
  "복구 팔:$RU_RECOVER:복구는 명령을 새로 돌리지 않는다"
do
  who=${spec%%:*}; rest=${spec#*:}; file=${rest%%:*}; lit=${rest#*:}
  check "$who 에 P0 재현 근거 문장이 한 번 실린다 — 「${lit:0:50}」" "$(mo_count "$(cat "$file")" "$lit")" "1"
done

# ---------------------------------------------------------------------------
# 6e-5c. The three review arms carry one read rule, byte for byte
#
# When a source file may be read again is stated in one paragraph that the
# interactive, the light and the unattended review share. Two arms write it as
# a list item, so the leading `- ` is dropped before comparing. The last
# assertion keeps a second, differently worded copy out: the paragraph is the
# only line of each file that speaks of an invalidation point.
# ---------------------------------------------------------------------------
rr_first=""; rr_same=예
for arm in review review-lite review-unattended; do
  rr_file="$PLUGIN_ROOT/skills/$arm/SKILL.md"
  rr_lines=$(sed 's/^- //' "$rr_file" | grep -E '^\*\*Source files are read once per review stage\.\*\*' || true)
  check "$arm 에 읽기 규칙 문단이 정확히 한 줄 있다" \
    "$(printf '%s\n' "$rr_lines" | grep -c . | tr -d ' ')" "1"
  check "$arm 에서 invalidation point 를 말하는 줄은 그 문단뿐이다" \
    "$(sed 's/^- //' "$rr_file" | grep -i 'invalidation point' || true)" "$rr_lines"
  [ -n "$rr_first" ] || rr_first="$rr_lines"
  { [ -n "$rr_lines" ] && [ "$rr_lines" = "$rr_first" ]; } || rr_same=아니오
done
check "읽기 규칙 문단이 세 리뷰 스킬에서 바이트까지 같다" "$rr_same" "예"

# ---------------------------------------------------------------------------
# 6e-5c-2. Unattended reviewers get one file that says where to start reading
#
# The file goes to every reviewer of every round, so its size is paid once per
# dispatch and is bounded. The unattended skill names it on one line of its
# shared member file list. The interactive and the light review and the
# reviewer package they share never name it, because those reviews do not hand
# it over. Each absence check also requires the file to be readable, so a moved
# file fails instead of passing as empty.
# ---------------------------------------------------------------------------
MR_RULES="$PLUGIN_ROOT/skills/review-unattended/references/member-reading.md"
check "무인 리뷰 스킬에서 member-reading.md 를 이름하는 줄은 하나다" \
  "$(grep -c -F 'member-reading.md' "$RU_SKILL" | tr -d ' ')" "1"
for lit in \
  '**Always read these.**' \
  '**Start narrow.**' \
  '**Widen whenever a judgment needs it.**' \
  '**Do not open again what you already hold.**' \
  '**When your prompt names earlier witnesses of your role, start from them.**'; do
  check "구성원 읽기 규칙 파일에 「${lit}」 이 한 번 있다" \
    "$(mo_count "$(cat "$MR_RULES")" "$lit")" "1"
done
mr_bytes=$(wc -c < "$MR_RULES" | tr -d ' ')
check "구성원 읽기 규칙 파일은 2,500 바이트 이하다 (${mr_bytes:-없음})" \
  "$([ "${mr_bytes:-0}" -gt 0 ] && [ "$mr_bytes" -le 2500 ] && echo 예 || echo 아니오)" "예"
for file in "$PLUGIN_ROOT/skills/review/SKILL.md" "$PLUGIN_ROOT/skills/review-lite/SKILL.md" "$RV_PKG"; do
  check "${file#"$PLUGIN_ROOT/skills/"} 는 member-reading.md 를 이름하지 않는다" \
    "$([ -s "$file" ] && ! grep -q -F 'member-reading.md' "$file" && echo 예 || echo 아니오)" "예"
done

# ---------------------------------------------------------------------------
# 6e-5d. A review lead that compacted between rounds gets the round rules back
#
# The round budget, the Quality Gate, the cross-validation request and the seat
# class table are `파견전` rows. A lead compacted after round 1 went out Reads
# the `재진입` and `라운드2+` pieces, the `트리거:재파견` piece before it
# dispatches or resumes a reviewer, and the Step 4 section, so each of those
# parts must come back through one of them: a row of those phases, or a Read
# instruction in Step 4. Each part also resolves to one heading of its source.
# The seat class table is read as the part of its file that stands before the
# report record syntax, which the synthesis reads.
# ---------------------------------------------------------------------------
ru_step4=$(awk '/^### Step 4: /{ p = 1; print; next } p && /^##(#)? /{ exit } p' "$RU_SKILL")
ru_rows=$(grep -E '^\| (재진입|라운드2\+|트리거:재파견) \|' "$RU_SKILL")
for spec in \
  "_common/agent-team-protocol.md|### Round budget" \
  "review/references/01-reviewer-context-package.md|## Review Protocol (rounds per the shared Round budget)" \
  "review/references/01-reviewer-context-package.md|## Review-specific Facilitator Additions" \
  "_common/team-model-tier.md|~## Record syntax — review report"; do
  rb_file=${spec%%|*}; rb_head=${spec#*|}
  if [ "${rb_head#\~}" = "$rb_head" ]; then
    rb_read="Read \`$rb_head\` of \`\${CLAUDE_SKILL_DIR}/../$rb_file\`"
    rb_row="\`$rb_file\` | \`$rb_head\` |"
    check "$rb_file 에 「${rb_head}」 표제가 하나다" \
      "$(grep -c -x -F -- "$rb_head" "$PLUGIN_ROOT/skills/$rb_file" | tr -d ' ')" "1"
  else
    # `~<heading>`: the file from its top up to that heading.
    rb_head=${rb_head#\~}
    rb_read="Read \`\${CLAUDE_SKILL_DIR}/../$rb_file\` up to \`$rb_head\`"
    rb_row="\`$rb_file\` | \`# Team model tier\` | 끝:\`$rb_head\` |"
    check "$rb_file 에 「${rb_head}」 표제가 하나다" \
      "$(grep -c -x -F -- "$rb_head" "$PLUGIN_ROOT/skills/$rb_file" | tr -d ' ')" "1"
    rb_head="「${rb_head}」 앞까지"
  fi
  rb_got=아니오
  [ "$(mo_count "$ru_step4" "$rb_read")" -ge 1 ] && rb_got=예
  case "$ru_rows" in *"$rb_row"*) rb_got=예 ;; esac
  check "라운드 중 압축한 리뷰 리드가 다시 읽는다 — $rb_file $rb_head" "$rb_got" "예"
done

# A trigger piece is Read only when the lead knows it fired. A trigger that has
# rows and no firing condition is never Read, and a condition with no rows
# names a piece that does not exist, so each name stands in both places: a
# table row, and the sentence that lists when each trigger fires.
ru_fire=$(grep -E '^What this lead Reads of other files, and when: ' "$RU_SKILL" || true)
ru_fire=${ru_fire#*"A \`트리거:\` row is Read when its trigger fires"}
for t in 무응답 재파견 델타 비PR P1항목 집계밖 저장 정리; do
  check "리뷰 읽기 표에 트리거 $t 의 행이 있다" \
    "$(grep -q -F -- "| 트리거:$t | " "$RU_SKILL" && echo 예 || echo 아니오)" "예"
  check "리뷰 읽기 표의 발화 조건이 트리거 $t 를 한 번 이름한다" "$(mo_count "$ru_fire" "\`$t\`")" "1"
done

# ---------------------------------------------------------------------------
# CFI-11 — a re-kickoff carries no ledger row as a permission, with one
# re-derived exception
#
# The clause that keeps the re-kickoff from carrying a ledger row now names the
# two rows it derives again instead, the `세그먼트 입양` and `머지 입양` rows,
# and says what happens to every segment that fails the derivation. Both halves are pinned in
# the resident body, so a rewording that keeps the exception and drops the
# report of what was not adopted fails here. The third phrase pins the lineage
# walk for an interview record: a broken link stops the re-kickoff and is never
# bridged by a farther ancestor.
# ---------------------------------------------------------------------------
for lit in \
  'a ledger row only triggers a question — or, for a `세그먼트 입양` or `머지 입양` row alone, a re-derivation' \
  'anything else is not adopted and is reported with its cause' \
  'and it never skips to a farther ancestor'
do
  check "CFI-11 이 「${lit:0:50}」 을 싣는다" "$(mo_count "$(cat "$AP_SKILL")" "$lit")" "1"
done

# ---------------------------------------------------------------------------
# The seat re-kickoff's own questions — CFI-10 and CFI-11 name the three
# `--set` keys the seat carries and the entry-measuring mode it reads the
# source with, and the seat's procedure asks the apply-probe mapping on a
# `빈칸` row as well as on `다시 물음`, takes the person's typed value only
# through a shape check, and asks the apply-check approval again when the
# entry moved. A rewording that drops one of these leaves the seat carrying a
# default nobody confirmed or a value nobody typed, so each is pinned once.
# ---------------------------------------------------------------------------
for spec in \
  "CFI-10:$AP_SKILL:it passes \`--set\` only for the three keys it asked or checked this time" \
  "CFI-11:$AP_SKILL:\`<plugin root>/orchestrator/kickoff-defaults.sh\` in its \`--carry\` and \`--measure-entry\` modes" \
  "좌석 절차:$AP_SEAT:when \`--carry\`'s \`apply-probe-codes\` row is \`다시 물음\` or \`빈칸\`" \
  "좌석 절차:$AP_SEAT:a \`빈칸\` row's value is shown in the question only as a proposal" \
  "좌석 절차:$AP_SEAT:**\`5c\` and \`5c 프로브\` are the exception, because the person types the value**" \
  "좌석 절차:$AP_SEAT:The same rule holds for a value the person types to the printed question below." \
  "좌석 절차:$AP_SEAT:except \`5c 점검 승인\`, which binds only the entry value the person saw"
do
  who=${spec%%:*}; rest=${spec#*:}; file=${rest%%:*}; lit=${rest#*:}
  check "$who 이 「${lit:0:50}」 을 싣는다" "$(mo_count "$(cat "$file")" "$lit")" "1"
done

# ---------------------------------------------------------------------------
# CFI-7 — a channel-event turn fires a person's notification on a state-change
# line only
#
# Under a repeat-mode arm the seat tells a state-change line from the lines the
# progress channel writes on its own by the line's head alone, and the seat's
# text names those heads. The channel writes every ledger row through one
# `emit "$body"` call, so each `emit "` call followed by anything but `$` is a
# line of its own; the block counts them and requires each one's first two
# words in backticks in the resident body, so a line added to or reworded in
# `feed.sh` fails here until the seat's boundary sentence follows it. The CFI-7
# sentence that lets the turn fire is pinned once, and the old wording that
# barred every fire in a channel wake is pinned absent.
# ---------------------------------------------------------------------------
FEED="$PLUGIN_ROOT/orchestrator/feed.sh"
feed_own=$(grep -oE 'emit "[^$][^"]*"' "$FEED" | sed -E 's/^emit "//')
check "진행 채널이 원장 행 없이 스스로 쓰는 줄은 셋이다" \
  "$(printf '%s\n' "$feed_own" | grep -c .)" "3"
while IFS= read -r line; do
  [ -n "$line" ] || continue
  head2=$(printf '%s\n' "$line" | awk '{print $1" "$2}')
  check "CFI-7 이 채널 스스로 쓰는 줄의 첫머리 「${head2}」 를 백틱 안에 적는다" \
    "$([ "$(mo_count "$(cat "$AP_SKILL")" "\`$head2")" -ge 1 ] && echo 예 || echo 아니오)" "예"
done <<EOF
$feed_own
EOF
check "CFI-7 이 채널 이벤트 차례에 중계와 빚진 fire-now 하나를 허락하는 문장을 한 번 싣는다" \
  "$(mo_count "$(cat "$AP_SKILL")" '**On a wake caused by a channel event, relay the line, make the one `fire-now` CFI-4 and CFI-7 owe, and stop.**')" "1"
check "autopilot 본문에 채널 이벤트 차례의 fire-now 를 막던 옛 문구가 없다" \
  "$(mo_count "$(cat "$AP_SKILL")" 'not even `fire-now` under a repeat-mode arm')" "0"
check "CFI-4 가 완료까지 알림을 좌석이 완료의 --final fire 로만 닫는다는 문장을 한 번 싣는다" \
  "$(mo_count "$(cat "$AP_SKILL")" 'Under an `until-done` arm the seat makes one `--final` fire at the completion and otherwise never arms or cancels.')" "1"

# Under an until-done arm the help notification moved from the channel-event
# turn to the seat's own turn: the channel cannot tell whether a block waits on
# the person or whether a dialog will ask about it, so no channel line rings.
# The new CFI-7 sentence is pinned once and the old help-event fire absent;
# the disposition table keeps no channel row that rings and carries the seat
# row for a carry told to the person without asking; active-notify's
# description of the host observation points says the same once.
check "CFI-7 이 until-done 에서 채널 이벤트 차례가 어떤 줄에도 fire 하지 않는다는 문장을 한 번 싣는다" \
  "$(mo_count "$(cat "$AP_SKILL")" 'Under an `until-done` arm, a channel-event turn fires nothing, whatever line it relays — a `세그먼트 <id> <이전 상태> → park` line and a `막힘 관측 · …` line included — because a block the person must act on right away reaches them in the seat'"'"'s own turn')" "1"
check "autopilot 본문에 until-done 채널 줄을 울리던 옛 문구가 없다" \
  "$(mo_count "$(cat "$AP_SKILL")" 'Under an `until-done` arm, fire once, without `--final`, when a relayed line is a help event')" "0"
check "CFI-4 가 묻지 않고 알리는 운반을 남은 일이 없을 때만 울림으로 처분한다" \
  "$(mo_count "$(cat "$AP_SKILL")" 'a carry the gate parked or capped, which the seat tells the person without asking, is `울림` when the return leaves no stage alive or dispatchable on another key and `무음` when it leaves one')" "1"
check "until-done 처분 표에 채널이면서 울림인 행이 없다" \
  "$(grep -cE '\| channel \| 울림 \|[[:space:]]*$' "$AP_SEAT")" "0"
check "until-done 처분 표에 묻지 않고 알리는 운반의 좌석 차례 울림 행이 한 번 있다" \
  "$(grep -cF '| a carry the gate parked or capped, told to the person and not asked (「A carry the gate parked or capped is told to the person, not asked.」), when the return leaves no stage alive or dispatchable on another key (`무음` when it leaves one) | the seat'"'"'s turn | 울림 |' "$AP_SEAT")" "1"
check "until-done 처분 기준 문단이 채널 줄은 언제나 무음이라고 한 번 적는다" \
  "$(mo_count "$(cat "$AP_SEAT")" 'A channel line is always `무음`: the channel cannot tell whether a block waits on the person or whether a dialog will ask about it')" "1"
check "active-notify §4.7 이 until-done 에서 autopilot 채널 이벤트 차례가 fire 하지 않는다고 한 번 적는다" \
  "$(mo_count "$(cat "$PLUGIN_ROOT/skills/active-notify/SKILL.md")" 'Under an until-done arm the `autopilot` seat'"'"'s rule fires nothing in its channel-event turn: a block the person must act on right away reaches the person in its shift-return turn instead.')" "1"

# ---------------------------------------------------------------------------
# 6e-6. The shift's branch index and its reference files agree
#
# The shift reads a reference file only through the table of
# `## Branch procedures read on entry` in its body. A file the table names and
# the directory lacks is a branch the shift is told to read and cannot; a file
# the table does not name is a branch no entry condition ever opens; and a file
# over 24000 bytes comes back from a gate-routed read as a saved path rather
# than inline, which the shift's settings give it no way to open.
# ---------------------------------------------------------------------------
rs_index=$(router_section "$RS_SKILL" '## Branch procedures read on entry')
rs_named=$(printf '%s\n' "$rs_index" | grep -E '^\| `[a-z0-9-]+\.md`' \
           | grep -oE '`[a-z0-9-]+\.md`' | tr -d '`' | sort -u)
check "교대 색인 표가 references 파일을 적는다" "$([ -n "$rs_named" ] && echo 예 || echo 아니오)" "예"
for f in $rs_named; do
  check "교대 색인이 적은 ${f} 가 references 에 있다" "$([ -f "$RS_REFS/$f" ] && echo 예 || echo 아니오)" "예"
done
for p in "$RS_REFS"/*.md; do
  f=${p##*/}
  check "교대 references 의 ${f} 가 색인 표에 있다" "$(printf '%s\n' "$rs_named" | grep -cxF -- "$f")" "1"
  sz=$(wc -c < "$p" | tr -d ' ')
  if [ "$sz" -le 24000 ]; then
    ok "교대 references 의 ${f} 가 24000바이트 이하다 (${sz})"
  else
    bad "교대 references 의 ${f} 크기" "${sz}바이트 — 게이트 경유 읽기가 인라인으로 돌아오지 않는다"
  fi
done

# Every shift loads the body whole, so the sections a shift rarely needs live in
# reference files and the body stays under a byte bound. A moved section that
# reappears in the body is loaded twice; one that sits in two reference files
# can drift apart; a cited heading the index row does not carry leaves the
# shift no way to tell which file holds it; and two sections with one heading
# make every heading cut of the corpus ambiguous.
rs_body_sz=$(wc -c < "$RS_SKILL" | tr -d ' ')
if [ "$rs_body_sz" -le 78000 ]; then
  ok "교대 본문이 78000바이트 이하다 (${rs_body_sz})"
else
  bad "교대 본문 크기" "${rs_body_sz}바이트 — 드문 절은 references 로 옮긴다"
fi
for h in '#### Dispatching the audit stage' \
         '#### Routing a skeleton-grade audit to re-convergence' \
         '#### Planning the segments' \
         '#### Reviewing pull requests on a reviewer run' \
         '#### Merging and applying a segment' \
         '#### Re-dispatching the implementation after review findings' \
         '### Merging a segment and recording it' \
         '### Stopping one segment for a person' \
         '### Holding a key whose stage halt waits for a person'; do
  n_body=$(grep -cxF -- "$h" "$RS_SKILL" || true)
  n_refs=$(grep -lxF -- "$h" "$RS_REFS"/*.md | wc -l | tr -d ' ')
  check "교대 「${h#\#* }」 가 본문에 없고 references 한 파일에만 표제로 있다" "${n_body:-0}|${n_refs}" "0|1"
done
rs_ref_heads=$(awk 'FNR==1{f=FILENAME; sub(/.*\//,"",f)} /^##+ /{h=$0; sub(/^#+ /,"",h); print f "\t" h}' "$RS_REFS"/*.md)
rs_cite_miss=""
while IFS= read -r c; do
  [ -n "$c" ] || continue
  t=${c#「}; t=${t%」}
  if [ "$t" = "Settling the termination clauses and proposing done" ]; then
    f=termination.md
  else
    f=$(printf '%s\n' "$rs_ref_heads" | awk -F'\t' -v t="$t" '$2==t{print $1; exit}')
  fi
  [ -n "$f" ] || continue
  row=$(printf '%s\n' "$rs_index" | awk -v f="\`$f\`" 'index($0,"| ")==1 { split($0,a,"|"); if (index(a[2], f)) print }')
  case "$row" in
    *"$c"*) ;;
    *) rs_cite_miss="$rs_cite_miss $f:$c" ;;
  esac
done <<EOF
$(grep -ohE '「[^」]*」' "$RS_CORPUS" | sort -u)
EOF
check "교대 코퍼스가 꺾쇠로 인용하는 references 표제를 그 파일의 색인 행이 싣는다" "${rs_cite_miss:-없음}" "없음"
check "교대 코퍼스에 같은 표제가 둘 없다" \
  "$(grep -E '^#+ ' "$RS_CORPUS" | sort | uniq -d | tr '\n' ' ')" ""

# The external read, external write and spend acts are spelled once in a
# fixture the gate's hook suite runs as a seat's call. A shift or a stage that
# reads another spelling issues a call the hook was never shown to pass, so
# each line of the fixture stands byte for byte in the file its caller reads.
# A missing or empty fixture is a failure, not a pass over nothing.
seat_forms="$repo_root/tests/fixtures/external-state/seat-call-forms.txt"
seat_form_miss=""
seat_form_n=0
while IFS= read -r l || [ -n "$l" ]; do
  [ -n "$l" ] || continue
  seat_form_n=$((seat_form_n + 1))
  grep -qF -- "$l" "$RS_REFS/termination.md" "$PLUGIN_ROOT/orchestrator/stage-policy.md" \
    || seat_form_miss="$seat_form_miss [$l]"
done < <(cat "$seat_forms" 2>/dev/null)
[ "$seat_form_n" -gt 0 ] || seat_form_miss="픽스처가 없거나 비었다"
check "외부 조회·쓰기·지출 호출 꼴이 정산 문서나 스테이지 정책에 바이트 그대로 있다" \
  "${seat_form_miss:-없음}" "없음"

# A shift that leaves a clause to the next shift says so with a marker in its
# handoff, and the seat starts that next shift by reading the marker. A marker
# one copy spells and another lacks is a shift nobody starts, so each file is
# searched on its own.
defer_miss=""
for f in "$RS_REFS/termination.md" "$AP_ROUTER" "$AP_SEAT"; do
  for m in '외부 조회 재시도' '지출 재정산' '지출 대기'; do
    grep -qF -- "$m" "$f" || defer_miss="$defer_miss [${f##*/}: $m]"
  done
done
check "다음 교대로 미루는 표시 셋이 교대 지침·리드 사본·좌석 문서에 각각 있다" \
  "${defer_miss:-없음}" "없음"

# The marker's name alone does not start a shift: the seat's sentence that says
# to start one does. And a total that waits for a held clause, or for another
# total, never settles, so both copies name the same states to wait for.
check "좌석 문서가 미룬 두 표시로 시작하는 인계 뒤에 다음 교대를 띄우라고 적는다" \
  "$(grep -cF 'starts with `외부 조회 재시도 <id>` or `지출 재정산 <id>` and that clause reads `미정산` in the snapshot'"'"'s `clauses[]`, start the next shift with `사유=중단` without waiting for a person' "$AP_SEAT" || true)" "1"
total_miss=""
for f in "$RS_REFS/termination.md" "$AP_ROUTER"; do
  grep -qF -- 'once every other clause but paid-call totals is `충족`, `불가능`, `이관` or `보류`' "$f" \
    || total_miss="$total_miss [${f##*/}]"
done
check "합계 절이 기다리는 상태를 교대 지침과 리드 사본이 같게 적는다" "${total_miss:-없음}" "없음"

# A re-convergence a halt answer sent for the design or audit step leaves that
# step's last row reading `종류=reconverge`: the answer element has already left
# `answered_halts[]`, the last row is no park, and the refutation row is keyed on
# segments. Only this condition opens the halt-answer files there, whose
# after-the-re-convergence dispositions decide between a fresh audit and a stop.
# The design-dispatch file opens on the same state and sends the step to the
# audit, so the row also says which of the two decides the step's next act.
rs_halt_row=$(printf '%s\n' "$rs_index" | grep -E '^\| `halt-answer-1\.md`, `halt-answer-2\.md`, `halt-answer-3\.md` \|')
check "교대 색인의 할트 답 행이 설계·감사 스텝의 재수렴 뒤 진입 조건을 싣는다" \
  "$(printf '%s\n' "$rs_halt_row" | grep -cF -- 'the last `stage-result` row of the design step or of the audit step reads `종류=reconverge`')" "1"
check "교대 색인의 할트 답 행이 그 상태에서 설계 파견 절보다 할트 답 절의 처분을 앞세운다" \
  "$(printf '%s\n' "$rs_halt_row" | grep -cF -- '**After it ends** disposition of 「Handing on a person'"'"'s answer to a halt」, not `design-dispatch.md` opened beside it, sets that step'"'"'s next act')" "1"
# A settled answer on a segment key, or a re-convergence a binding-tier answer
# dispatched, leaves the segment's last row reading `종류=reconverge` after the
# answer has left `answered_halts[]`. A shift that starts then has nothing else
# that opens the files holding the dispositions that read that row, and the
# refutation file's item 6 hands such a row to them rather than calling it a
# failed re-convergence.
check "교대 색인의 할트 답 행이 세그먼트의 재수렴 행 진입 조건을 싣는다" \
  "$(printf '%s\n' "$rs_halt_row" | grep -cF -- 'the last `stage-result` row of a segment reads `종류=reconverge` — a settled row carrying `정산=` and a re-convergence dispatched for a binding-tier answer alike')" "1"
check "반증 재수렴 6번이 정산= 행을 할트 답 절의 몫으로 넘긴다" \
  "$(grep -cF -- 'So is a re-convergence row carrying `정산=`: the gate wrote it when item 3 of that subsection settled an answer' "$RS_REFS/refutation-reconverge.md")" "1"
# A pre-dispatch size block writes a `stage-result` row of the blocked kind
# (`종류=reconverge` included) with `차단=파견 전` and no session. Read by its
# shape alone it opens the halt-answer and refutation files, whose
# after-the-re-convergence dispositions would call its missing literal a failed
# re-convergence and forbid the redispatch the size record's answer asks for.
check "교대 색인의 할트 답 행이 차단=파견 전 행을 진입 조건에서 뺀다" \
  "$(printf '%s\n' "$rs_halt_row" | grep -cF -- 'A last row carrying `차단=파견 전` meets none of these row conditions')" "1"
check "교대 색인 아래 문단이 차단=파견 전 행을 끝난 스테이지로 읽지 않는다" \
  "$(printf '%s\n' "$rs_index" | grep -cF -- '**A `stage-result` row carrying `차단=파견 전` is no stage that ended.**')" "1"
check "교대 색인 아래 문단이 차단 행에 재수렴 종단 술어 거짓도 두 번째 재수렴 금지도 내지 않는다" \
  "$(printf '%s\n' "$rs_index" | grep -cF -- 'so it never yields `사유=중단 답 라우팅 — 재수렴 종단 술어 거짓` or `재수렴 라우팅 — 재수렴 종단 술어 거짓`, and it never forbids a second re-convergence. The key waits on that size record')" "1"
check "교대 골격급 재수렴과 설계 스텝 재수렴의 끝 처분이 차단=파견 전 행을 뺀다" \
  "$(grep -cF -- 'a row carrying `차단=파견 전` ended nothing and waits on its size record' "$RS_REFS/audit-dispatch.md" "$RS_REFS/halt-answer-3.md" | awk -F: '{s+=$NF} END{print s}')" "2"
check "반증 재수렴 6번이 차단=파견 전 행을 읽지 않는다" \
  "$(grep -cF -- 'A row carrying `차단=파견 전` is no re-convergence at all' "$RS_REFS/refutation-reconverge.md")" "1"
# A size block exits 11 like a reach park. Read by the exit alone, the shift
# stops the segment at `도달 거부`, which holds it behind a second question and
# keeps the size record's answer from redispatching. The exit table, the
# segment-stop sentence and the site row each tell the two apart, and the gate
# refuses the stop.
check "교대 종료 코드 11 행이 크기 차단 파견을 도달 park 에서 뺀다" \
  "$(grep -cF -- '**A dispatch (`act --kind skill`) whose `11` leaves its key a new last `stage-result` row carrying `차단=파견 전` is no reach park**' "$RS_SKILL")" "1"
check "교대 세그먼트 정지 문장이 크기 차단의 11 로 세그먼트를 멈추지 않는다" \
  "$(grep -cF -- 'A dispatch'"'"'s `11` that left the segment'"'"'s key a last row carrying `차단=파견 전` stops nothing' "$RS_REFS/merge-apply-2.md")" "1"
check "교대 정지 자리 표의 도달 거부 행이 크기 차단 파견을 뺀다" \
  "$(grep -cF -- '— never a dispatch whose `11` left a `차단=파견 전` row | never |' "$RS_REFS/segment-stop.md")" "1"
check "게이트가 마지막 행이 크기 차단인 세그먼트의 도달 거부 정지를 거절한다" \
  "$(grep -cE -- '"\$ssite" = "도달 거부" \] && \[ -n "\$seg" \]' "$GATE")|$(grep -cF -- '&& gate_key_last_row_is_size_block "$seg"; then' "$GATE")" "1|1"
# A person's skeleton review blocked on the document's size leaves the design
# step's last row a `종류=reconverge` block row. Counting it as the review that
# ran sends the run on to the audit of a document the person asked to change.
check "설계 파견 5번이 차단=파견 전 재수렴 행을 골격 재검토가 돈 것으로 세지 않는다" \
  "$(grep -cF -- 'row reading `종류=reconverge` without `차단=파견 전` yet' "$RS_REFS/design-dispatch.md")|$(grep -cF -- '**While the step'"'"'s last `stage-result` row carries `차단=파견 전`, the review was blocked on the document'"'"'s size and has not run**' "$RS_REFS/design-dispatch.md")" "1|1"
check "게이트가 설계 스텝의 마지막 행이 크기 차단인 동안 감사를 거절한다" \
  "$(grep -cF -- 'if gate_key_last_row_is_size_block "$au_dstep"; then' "$GATE")" "1"

# ---------------------------------------------------------------------------
# 6e-7. An approved screen's wording reaches the design document
#
# A person who approves screens whose wording differs from the frozen design
# document approves that wording; the implementation then follows the document.
# So every writer of the approval line hands the difference to a reflection,
# the implementation stops rather than move the screens back to the document,
# a failed reflection stops on a record only a person answers, and both router
# copies dispatch the reflection the same way. Each pin below is the sentence
# that says so; a copy that loses one builds the document's older wording over
# what the person approved, and stays green.
# ---------------------------------------------------------------------------
SK="$PLUGIN_ROOT/skills"
while IFS='|' read -r who file lit; do
  [ -n "$file" ] || continue
  n=$(grep -cF -- "$lit" "$SK/$file" || true)
  check "$who ${file} 가 「${lit}」 을 싣는다" "$([ "${n:-0}" -ge 1 ] && echo 예 || echo 아니오)" "예"
done <<'EOF'
대화형 승인|visual/SKILL.md|Read `${CLAUDE_SKILL_DIR}/../_common/approval-reflection.md` and edit the design document by it
대화형 승인|visual/SKILL.md|`**화면 반영**: 대기 — 어긋남 <n>건`
대화형 구현|implement/SKILL.md|the `중단 ← 추천` description says to run `/cc-cmds:visual <문서> 구현 승인` again
대화형 구현|implement/SKILL.md|AskUserQuestion with options `승인 화면대로 구현 ← 추천` / `중단`
무인 구현|implement-unattended/SKILL.md|is a **CFI-U3 BT-STOP**: halt before the plan is written
무인 구현|implement-unattended/SKILL.md|**Never put in the plan a list that moves the screens' wording or structure back to the binding tier**
무인 구현|implement-unattended/SKILL.md|**A difference a line of the block points at is built as the document has it.**
무인 구현|implement-unattended/SKILL.md|Do not stop and do not ask again: the plan builds the document wording
무인 구현|implement-unattended/SKILL.md|`문서대로 구현 — 줄 <k> — <줄 축자>`
무인 발행|visual-publish-unattended/SKILL.md|**Every `시각-판정` record is preceded by the drift block.**
무인 발행|visual-publish-unattended/SKILL.md|that the approval also decides every listed line in one answer
무인 발행|visual-publish-unattended/SKILL.md|**When the record offers `승인` and the block has lines**, write `**어긋남 예외 후보**`
무인 발행|visual-publish-unattended/SKILL.md|**No `시각-판정` record is written while an approved screen waits for its reflection.**
무인 발행|visual-publish-unattended/SKILL.md|**A screen whose re-check differs never ends this list.**
무인 발행|visual-publish-unattended/SKILL.md|then go on with the next screen answered `승인` and with items 3 to 6
무인 발행|visual-publish-unattended/SKILL.md|**Read the owed-record file before judging each screen.**
무인 발행|visual-publish-unattended/SKILL.md|this answer writes no approval line for it, however the comparison reads now
무인 발행|visual-publish-unattended/SKILL.md|lines when they belong to this answered record, keep the entry, and go on with the next screen
무인 발행|visual-publish-unattended/SKILL.md|K1 + K3 for each of its screens this invocation has not read yet
무인 발행|visual-publish-unattended/SKILL.md|measure `bundle` one screen at a time with `--screen <id>`
무인 발행|visual-publish-unattended/SKILL.md|**The entry is therefore written before the screen file is overwritten**
무인 발행|visual-publish-unattended/SKILL.md|read and overwrite the canvas of those screens alone
무인 발행|visual-publish-unattended/SKILL.md|on a sidecar approved per screen, the judged screen's URL alone. When the bytes read differ from the screen files, write that screen's owed entry first
무인 발행|visual-publish-unattended/SKILL.md|writes the owed-record file instead and goes on with what is left of the list above
무인 발행|visual-publish-unattended/SKILL.md|under `공통` a piece replaces only an earlier piece of its own kind
무인 발행|visual-publish-unattended/SKILL.md|A re-check of the `승인` branch that differs writes the file whether or not such a screen stands (item 2).
무인 발행|visual-publish-unattended/SKILL.md|halts at `시각-판정` again, write nothing more for that screen and take item 2's course for a re-check that differs
무인 발행|visual-publish-unattended/SKILL.md|**On a sidecar approved per screen the check is the target screens' alone**
무인 발행|visual-publish-unattended/SKILL.md|On a sidecar approved per screen the piece is not compared
좌석 첨부|autopilot/references/act2-seat.md|**A `화면 <id>:` line in the note of an answer to a one-screen record goes into the attachment too.**
좌석 첨부|autopilot/references/act2-seat.md|**A kept-line answer is read the same way on every surface.**
좌석 첨부|autopilot/references/act2-seat.md|for each chosen line in the record's order, the line `- <line>` and under it the line `문서대로 둠`
좌석 첨부|autopilot/references/act2-seat.md|a number in the note of that `승인` is not an exception
좌석 첨부|autopilot/references/act2-seat.md|On the seat, `미답` and a `status=취소` bundle that leaves the question unanswered are no answer too
좌석 첨부|autopilot/references/act2-seat.md|The `승인` itself is recorded only once its kept-line answer reads cleanly
예외 답 규칙|_common/approval-reflection.md|- **Kept-line answers.** Every surface that asks which lines stay as the
예외 답 규칙|_common/approval-reflection.md|answer by one rule. An empty answer is no answer: ask again. `고를 줄 없음`
예외 답 규칙|_common/approval-reflection.md|Only `고를 줄 없음` alone, or `없음`, means no exception: every drift line is
예외 답 규칙|visual/SKILL.md|'s rule for kept-line answers, the one rule every surface that takes kept lines shares
처분 순서|_common/approval-reflection.md|This comes first so a line the
무인 발행|visual-publish-unattended/SKILL.md|with every line of the block as a candidate
무인 발행|visual-publish-unattended/SKILL.md|the person answers `수정 요청` and asks for the screen to change
반영 정지 없음|_common/approval-reflection.md|**A reflection now writes no reflection stop and no `실패` line.**
반영 정지 없음|_common/approval-reflection.md|**None of them stops the reflection: each one says how a line is disposed.**
무인 발행|visual-publish-unattended/SKILL.md|`**문서 반영**: 대기 — 어긋남 <n>건 — 사람 답 <the same name>`
수정 반영|visual/references/contract.md|**수정 반영 회차는 요청 미반영과 새 회귀만 막는다.**
수정 반영|visual/references/contract.md|**새 버전을 발행하지 않고 끝난 수정 반영 국면은 아무것도 소비하거나 고정하지 않는다.**
수정 반영|visual/references/contract.md|적힌 원인 편집 id 가 이번 국면에 적용된 쌍에 없으면 부모는 그 줄을 위 목록의 `새 회귀` 로 읽는다.
수정 반영|visual-publish-unattended/SKILL.md|**The three-round cap of a revision publishes its last round**
수정 반영|visual/SKILL.md|**수정 반영.**
반영 실패|_common/approval-reflection.md|`**스텝**: Step 3 승인 화면 반영 — 충돌`
반영 실패|_common/approval-reflection.md|- `결정 첨부 후 다시 반영` — 사람이 충돌을 푸는 결정을 첨부에 붙이면
반영 실패|_common/approval-reflection.md|An exit 2 prints only the lines it could not find and no count line, so read the block instead
대화형 승인|visual/SKILL.md|the latest `## 인가 <run-id>` block names the run, and that run is alive while its run directory `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/<run-id>` holds no `done` file yet
대화형 승인|visual/SKILL.md|a difference stops the reflection with the sidecar as it is and writes no `실패`
대화형 승인|_common/approval-reflection.md|key, take the latest `## 인가 <run-id>` block; its run is alive while its
대화형 승인|_common/approval-reflection.md|no `done` reads as alive too; whether to end it is a person's call
대화형 승인|_common/approval-reflection.md|show the run id and stop before taking the working copy
대화형 승인|visual/SKILL.md|stop before this step edits anything, with the sidecar as step 6 left it
반영 실패|_common/approval-reflection.md|and the lines `drift` prints are lines that cannot be applied
대화형 승인|visual/SKILL.md|The sidecar's ` — 사람 답` tail is not this test
대화형 승인|visual/SKILL.md|leave the scope screens' lines as they stand, and go on to 9 and 10
대화형 승인|visual/SKILL.md|After 9, whether or not 7 could reflect, go on to 2 when a screen still waits for its approval
대화형 승인|visual/SKILL.md|Then go back to 2, not to 4, for the next batch
대화형 승인|visual/SKILL.md|A batch left with no screen goes back to 2 for the next one
대화형 승인|visual/SKILL.md|`대상 화면: <id> <the time of that screen's **화면 승인** line>, …`
대화형 승인|visual/SKILL.md|only when the record's `대상 화면:` line names that screen with the time its `**화면 승인**` line carries now; a record with no such line matches no screen
수정 반영|visual/SKILL.md|A revision that 10 of 구현 승인 starts syncs the screens it is to revise again even when this invocation has already synced
반영 종단|_common/approval-reflection.md|위 두 종단의 두 번째 | `대기` 그대로
반영 종단|_common/approval-reflection.md|`대기 — 반영 재시도 소진`, 다시 실행 안내
반영 종단|_common/approval-reflection.md|The same end the second time changes nothing this session writes
아침 보고|autopilot/references/act3-report.md|write `대기 — 반영 재시도 소진`
운반 답|_common/approval-reflection.md|measure the document's `shasum -a 256` and the gate's
운반 답|_common/approval-reflection.md|Never take the stop record's baselines
운반 답|_common/approval-reflection.md|an exit 2 is the same question when the block's lines are, in number and verbatim, the drift lines that `시각-판정` record's `**질문 문면**` quotes and the piece's `<n>`, and every printed line is one of them.
운반 답|_common/approval-reflection.md|and the reflection keeps it as `문서대로 둠 — 적용할 수 없는 줄`
운반 답|design-reconverge/SKILL.md|**A carried answer on the `승인 화면 반영` scope follows the carried-answer re-entry procedure of `${CLAUDE_SKILL_DIR}/../_common/approval-reflection.md` (`## 운반 답 재진입`) instead of items 1–5 below.**
반영 성공|_common/approval-reflection.md|`visual-check.sh pin <설계 문서>` prints over the published document
반영 성공|visual/SKILL.md|visual-check.sh pin
반영 종단|_common/approval-reflection.md|사람에게 묻는 기록으로 보고하지 않는다 — 라우터 교대의 반영 분기가 이 기록을 재파견으로 처리한다
반영 실패|_common/approval-reflection.md|but writes `**선택지**: (없음)` and no `**추천**`, `**추천 근거**` or `**선택지 리스크**` line
반영 실패|_common/approval-reflection.md|once the run has ended, running `/cc-cmds:visual <문서> 구현 승인` again continues the interactive reflection from the document edit
반영 종단|_common/approval-reflection.md|운반 답 갈래로 들인 시도의 실패(위 실패 행의 경우) | `실패 — <사유>` | `Step 3 승인 화면 반영 — 충돌`, `**선택지**: (없음)`
반영 종단|_common/approval-reflection.md|`실패 — <사유>`, 정지 기록, 그 기록에 답하지 말고 런이 끝난 뒤 다시 실행하라는 안내, 화면 슬라이스가 이 런에서 서 있음
반영 실패|autopilot-router-shift/references/visual-dispatch.md|the seat does not ask the person to answer it, but to run `/cc-cmds:visual <설계 문서> 구현 승인` again once the run has ended
아침 보고|autopilot/references/act3-report.md|adds its stop record but not the option `결정 첨부 후 다시 반영`
아침 보고|autopilot/references/act3-report.md|이 기록에는 답을 받을 수 없으니 답하지 말고, 런이 끝난 뒤 `/cc-cmds:visual <설계 문서 절대 경로> 구현 승인` 을 다시 실행하면
사람 둔 어긋남 판독|_common/approval-reflection.md|Remove every whitespace character from the record's first `**스텝**` value and turn each of `—`, `–`, `‒`, `―` and `−` into `-`; the record is a kept-drift stop when what is left contains `CFI-U3BT-STOP` and, after it, `사람둔어긋남`.
사람 둔 어긋남 판독|design-reconverge/SKILL.md|Remove every whitespace character from the record's first `**스텝**` value and turn each of `—`, `–`, `‒`, `―` and `−` into `-`; the record is a kept-drift stop when what is left contains `CFI-U3BT-STOP` and, after it, `사람둔어긋남`.
사람 둔 어긋남 판독|_common/pipeline-sidecar.md|Remove every whitespace character from the record's first `**스텝**` value and turn each of `—`, `–`, `‒`, `―` and `−` into `-`; the record is a kept-drift stop when what is left contains `CFI-U3BT-STOP` and, after it, `사람둔어긋남`.
사람 둔 어긋남 판독|autopilot-router-shift/references/halt-answer-1.md|Remove every whitespace character from the record's first `**스텝**` value and turn each of `—`, `–`, `‒`, `―` and `−` into `-`; the record is a kept-drift stop when what is left contains `CFI-U3BT-STOP` and, after it, `사람둔어긋남`.
금지 절 표시|_common/approval-reflection.md|, or whose colliding binding sentence stands in one of those sections,
방향 후보|visual/references/contract.md|**저자는 하나만 받는다.** 후보마다 새 저자 하나를 띄우고
방향 후보|visual/references/contract.md|고르지 않은 후보의 파일과 설명은 저자에게도 검토자에게도 주지 않는다.
방향 후보|visual/references/contract.md|사람이 `지금 디자인 시스템으로 만든다` 를 고른 때의 첫 생성과, 그 화면을 이어 하는 호출(`direction` 의 `선택 tokens.css` 가 `없음` 이 아니고 지금 `tokens.css` 의 sha256 과 다른 때)도 아래 규칙을 따른다.
방향 후보|visual/SKILL.md|When it is back, read `system.md` once more: a usable one that appeared meanwhile goes to the two items below.
방향 후보|visual/SKILL.md|and write `system.md` last, as below without a `**확인**` line
방향 후보|visual/SKILL.md|an earlier call already moved the tokens; copy nothing and go on with it.
방향 후보|visual/SKILL.md|so read its `system.md` again as Step 1.3 does, right before the copy, and go by what stands there now
방향 후보|visual/SKILL.md|Any other usable one → overwrite nothing in `docs/visual-system/`.
방향 후보|visual/references/contract.md|그 후보에 걸리는 `**특징**`·`**의도 표현**` 줄(`sidecar.md` §7), 씨앗 파일을 더한 금지 목록과 `system.md` 의 `**금지 해제**` 줄
방향 후보|visual/references/contract.md|`--lifts` 는 그 후보의 `**의도 표현**` 줄과 지금 `system.md` 의 `**금지 해제**` 줄만 담은 트리 밖 임시 파일이다.
방향 후보|visual/references/contract.md|선택으로 쓰지 않고 그 후보를 바탕으로 한 고치기로 다루며 고치기 횟수에 넣는다.
방향 후보|visual/references/contract.md|저자가 봉투를 돌려주지 않거나 부모가 거절할 봉투만 돌려주면 같은 입력으로 새 저자를 한 번 더 띄운다.
방향 후보|visual/SKILL.md|a text that says what to change makes the answer `고치거나 섞기` with that candidate as the base, and it counts toward the three
방향 후보|visual/SKILL.md|Set the record to `대기` only when `direction` prints all of the round's first three on its `후보` line
방향 후보|visual/SKILL.md|with the chosen candidate's `**특징**` and `**의도 표현**` lines moved into it byte for byte
방향 후보|visual/SKILL.md|a sidecar standing does not keep it from opening
방향 후보|visual/SKILL.md|No candidates are opened here unless the person answers `방향을 바꿔 다시 생성` after the third failed round
방향 후보|visual/SKILL.md|make no candidates and leave the candidate record as it is, but still write the answer file
방향 후보|visual/SKILL.md|Beside a sidecar the question has one more 옵션, `후보 없이 이어 간다`
방향 후보|visual/SKILL.md|ask nothing about it, open no round and go on without a candidate
방향 후보|visual/SKILL.md|**When the answer opens a round, write the record's head in the same step as the file**
방향 후보|visual/SKILL.md|The unattended publish stage does not read the candidate record here: with no `**방향**` line it generates again without a candidate.
EOF
# The implementation builds a line the approval kept as the document has it
# and stops for nothing: no instruction to write the kept-drift stop may come
# back into the implement stage, whose answer only a person could give.
for lit in 'Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남' '사람이 앞서 문서대로 둠을 고른 줄이라 뒤집는 결정은 사람만 한다'; do
  n=$(grep -cF -- "$lit" "$SK/implement-unattended/SKILL.md" || true)
  check "무인 구현 implement-unattended/SKILL.md 에 「${lit}」 이 없다" "${n:-0}" "0"
done
# The kept-drift stop is read wide (whitespace removed, dashes folded), so no
# copy may still describe it as an exact `**스텝**` value: a reader holding to
# the exact wording leaves a slightly misspelled record to the shift.
for lit in 'is exactly `Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남`' 'whole `**스텝**` is `Step 2 CFI-U3 BT-STOP — 사람 둔 어긋남`'; do
  n=$(grep -rcF -- "$lit" "$SK" | awk -F: '{ s += $NF } END { print s + 0 }')
  check "스킬 트리 어디에도 「${lit}」 이 없다" "$n" "0"
done
# The second same end keeps the sidecar at `대기`; a copy that writes
# `실패 — <종단>` there stops the automatic retry and asks a person.
for f in _common/approval-reflection.md design-reconverge/SKILL.md; do
  n=$(grep -cF -- '실패 — <종단>' "$SK/$f" || true)
  n2=$(grep -cF -- '실패 — <the end>' "$SK/$f" || true)
  check "반영 종단 ${f} 가 두 번째 같은 종단에 실패 줄을 쓰지 않는다" "$(( ${n:-0} + ${n2:-0} ))" "0"
done
# ---------------------------------------------------------------------------
# The visual review judges completeness on the render, and what it could not
# get fixed reaches the person who approves. The contract holds the axis, its
# four items, the cap pass and the author's look at its own render; the two
# generating skills each name the cap pass where they stop at the cap and keep
# the third round's bytes unpolished; the two places that ask for approval show
# the findings left. A copy that loses one passes a plain screen on zero
# findings, passes bytes no reviewer saw, stops where it should go on, or
# drops the findings left without anyone seeing them, and stays green.
# ---------------------------------------------------------------------------
while IFS='|' read -r who file lit; do
  [ -n "$file" ] || continue
  n=$(grep -cF -- "$lit" "$SK/$file" || true)
  check "$who ${file} 가 「${lit}」 을 싣는다" "$([ "${n:-0}" -ge 1 ] && echo 예 || echo 아니오)" "예"
done <<'EOF'
완성도 축|visual/references/contract.md|**여섯 축**
완성도 축|visual/references/contract.md|6. **시각적 완성도** — 렌더 이미지에서 아래 네 항목을 화면마다 판정한다.
완성도 축|visual/references/contract.md|- `위계` — 첫 화면에서 이 화면의 주된 정보나 행동이
완성도 축|visual/references/contract.md|- `여백과 밀도` — 한 그룹 안의 간격이
완성도 축|visual/references/contract.md|- `구성` — 쓰임이 다른 구역이 눈으로 갈리고
완성도 축|visual/references/contract.md|- `정렬` — 같은 단의 요소가 시작선이나 끝선을 함께 쓰고
완성도 축|visual/references/contract.md|렌더가 있는데 이 줄이나 항목이 빠진 회차는 판정을 내지 못한 회차다.
상한 통과|visual/references/contract.md|셋째 회차가 유효한 판정을 냈고, 막는 발견이 시각적 완성도 발견뿐이면 상한 통과다.
상한 통과|visual/references/contract.md|하나라도 있거나 셋째 회차가 판정을 내지 못했으면 상한 통과가 아니고
상한 통과|visual/references/contract.md|수정 반영 회차에는 상한 통과가 없다
상한 통과|visual/SKILL.md|except on a 상한 통과 (`contract.md` §3), when only completeness findings are left after a third round that gave a valid verdict
상한 통과|visual/SKILL.md|After the third failed round that is not a 상한 통과, AskUserQuestion
상한 통과|visual/SKILL.md|On `ACCEPT` or a 상한 통과 (`contract.md` §3)
상한 통과|visual-unattended/SKILL.md|The one exception is a 상한 통과 (`contract.md` §3)
상한 통과|visual-unattended/SKILL.md|After the third failed round, a 상한 통과 (`contract.md` §3) goes to Step 4; any other halts at `review-cap`
셋째 회차 바이트|visual/references/contract.md|**생성 검토의 셋째 회차는 `REJECT` 여도 다듬지 않는다.** 그 회차의 검토자가 본 뒤에는 화면 파일의 바이트를 바꾸지 않는다
셋째 회차 바이트|visual/references/contract.md|다듬기도 토큰 블록 채우기도 하지 않는다. 그래서 그 회차의 `scan` 에 남은 토큰 블록 발견은 수정 목록 건수에 그대로 센다.
셋째 회차 바이트|visual/references/contract.md|`3회 — 수정 목록 <n>건 — 건너뜀`
셋째 회차 바이트|visual/references/contract.md|수정 반영 회차는 저자가 검토보다 먼저 고치므로 이 문단에 해당하지 않는다
셋째 회차 바이트|visual/references/sidecar.md|생성 검토의 셋째 회차는 수정 목록이 있어도 `건너뜀` 이다
셋째 회차 바이트|visual/SKILL.md|`REJECT` in round 1 or 2 → build the fix list and polish it
셋째 회차 바이트|visual/SKILL.md|but do not polish: the screen files keep the bytes that round's reviewer saw
셋째 회차 바이트|visual/SKILL.md|`REJECT` in round 3 → build the fix list and write the `**다듬기**` line with `건너뜀`
셋째 회차 바이트|visual-unattended/SKILL.md|in rounds 1 and 2 polish it per `contract.md` §7
셋째 회차 바이트|visual-unattended/SKILL.md|in round 3 do not polish it: the screen files keep the bytes that round's reviewer saw, and the `**다듬기**` line reads `건너뜀`
자기 확인|visual/references/contract.md|**자기 확인.** 생성한 화면을 쓰고 토큰 블록을 채운 뒤, 첫 검토 회차 전에
자기 확인|visual/SKILL.md|run the 자기 확인 of `contract.md` §6 once before the first review round
자기 확인|visual-unattended/SKILL.md|run the 자기 확인 of `contract.md` §6 once before the first review round
남은 완성도 발견|visual/references/sidecar.md|- <화면 id> · <항목> · <렌더의 자리> — <까닭>
남은 완성도 발견|visual/SKILL.md|that screen's lines of `### 남은 완성도 발견`
남은 완성도 발견|visual/SKILL.md|「완성도 판정 안 함 — 렌더 불가」
남은 완성도 발견|visual-publish-unattended/SKILL.md|a group headed 「남은 완성도 발견 — 발행을 막지 않음」 with those screens' lines alone
남은 완성도 발견|visual-publish-unattended/SKILL.md|「완성도 판정 안 함 — 렌더 불가」
남은 완성도 발견|visual/SKILL.md|shown whatever `**검토 렌더**` reads
남은 완성도 발견|visual/SKILL.md|「아래 발견은 렌더를 찍은 마지막 검토의 것이고, 그 뒤 바뀐 화면은 다시 판정하지 않았습니다」
남은 완성도 발견|visual-publish-unattended/SKILL.md|The group, the count and the added risk stand whatever the sidecar's `**검토 렌더**` reads.
남은 완성도 발견|visual-publish-unattended/SKILL.md|「아래 발견은 렌더를 찍은 마지막 검토의 것이고, 그 뒤 바뀐 화면은 다시 판정하지 않았습니다」
검토 렌더 쓰기|visual/references/sidecar.md|`**검토**` 줄을 쓰는 모든 쓰기가 같은 쓰기에서 이 줄도 쓴다
검토 렌더 쓰기|visual/references/sidecar.md|`**검토**` 줄을 쓰지 않는 쓰기는 이 줄을 바이트 그대로 옮긴다
검토 렌더 쓰기|visual/references/contract.md|같은 쓰기에서 `**검토 렌더**` 줄도 `sidecar.md` §2 의 규칙으로 쓴다
검토 렌더 쓰기|visual/SKILL.md|update `**검토**` and, in the same write, `**검토 렌더**` by the rule of `sidecar.md` §2
검토 렌더 쓰기|visual/SKILL.md|write `**검토**` as that paragraph says and `**검토 렌더**` by the rule of `sidecar.md` §2 in the same write
검토 렌더 쓰기|visual/SKILL.md|in the same sidecar write that sets `**검토**` and `**검토 렌더**` (`sidecar.md` §2)
검토 렌더 쓰기|visual-unattended/SKILL.md|writes the `**검토 렌더**` line by the rule of `sidecar.md` §2
검토 렌더 쓰기|visual-publish-unattended/SKILL.md|That write also sets the `**검토 렌더**` line by the rule of `sidecar.md` §2
이관 수정본의 발견|visual-publish-unattended/SKILL.md|`${CC_PIPELINE_RUN_DIR}/visual-migration/<s>.<the screen file's name>.review`
이관 수정본의 발견|visual-publish-unattended/SKILL.md|Write the record first and the copy after it
이관 수정본의 발견|visual-publish-unattended/SKILL.md|A name ending `.review` is a review record, never a copy
이관 수정본의 발견|visual-publish-unattended/SKILL.md|When sub-step 2 published a regeneration copy, whichever invocation wrote it, the same write takes the revision's result from the review record beside that copy
이관 수정본의 발견|visual-publish-unattended/SKILL.md|and it replaces this screen's lines of `### 남은 완성도 발견` with the record's
이관 수정본의 발견|visual-publish-unattended/SKILL.md|「화면 <id> 의 남은 완성도 발견을 갱신하지 못했습니다 — 보이는 발견은 앞선 버전의 것입니다」
이관 수정본의 발견|visual-publish-unattended/SKILL.md|a record with no copy of its name beside it, or whose `**사본 sha256**` is not that copy's, was cut off between the two writes and is not read
이관 수정본의 발견|visual-publish-unattended/SKILL.md|or the one line `그대로` when there is no such record
이관 수정본의 발견|visual-publish-unattended/SKILL.md|in the latest record of every other screen whose copy is not published yet, and leaves the rest of that record byte for byte
검토 렌더 쓰기|visual/references/sidecar.md|국면이 시작할 때 값이 `불가(환경)` 이었고 그 국면이 사이드카의 화면을 모두 검토하지는 않았으면 `불가(환경)` 으로 둔다
이관 수정본의 발견|visual-publish-unattended/SKILL.md|remove every regeneration copy of that screen, of any serial, and every review record of it
이관 수정본의 발견|visual/references/sidecar.md|수정본을 발행한 화면에서는 `**검토**`·`**검토 렌더**`·`**다듬기**`·`**레퍼런스 입력**` 줄과 그 화면의 `### 남은 완성도 발견` 줄도 같은 쓰기에서 바뀐다
EOF
# A copy an earlier invocation wrote is published by a later one, so a write
# tied to the invocation that made the copy leaves the previous version's lines.
n=$(grep -cF -- 'of this invocation wrote' "$SK/visual-publish-unattended/SKILL.md" || true)
check "이관 수정본의 발견 visual-publish-unattended/SKILL.md 가 이번 호출이 쓴 사본으로 좁히지 않는다" "${n:-0}" "0"
# The notice that nothing was rendered is added to the findings left; a copy
# that shows it in their place hides them from the person who approves.
for file in visual/SKILL.md visual-publish-unattended/SKILL.md; do
  n=$(grep -cF -- '「완성도 판정 안 함 — 렌더 불가」 instead' "$SK/$file" || true)
  check "남은 완성도 발견 ${file} 가 렌더 불가 안내로 발견을 대신하지 않는다" "${n:-0}" "0"
done
# ---------------------------------------------------------------------------
# A base resolution narrows its push check to the files both sides of the merge
# changed, so each sentence that keeps the narrowing safe is pinned: the
# definition, the ban on gathering earlier stages' items, the workflow path
# filter that adds what CI skips, the matched pair a matched filter needs, the
# fallback to the whole segment when a filter or a mapping cannot be read, and
# the names check-push takes. A copy that loses one narrows further than CI
# backs, and stays green.
# ---------------------------------------------------------------------------
while IFS='|' read -r who file lit; do
  [ -n "$file" ] || continue
  n=$(grep -cF -- "$lit" "$SK/$file" || true)
  check "$who ${file} 가 「${lit}」 을 싣는다" "$([ "${n:-0}" -ge 1 ] && echo 예 || echo 아니오)" "예"
done <<'EOF'
베이스 해소|implement-unattended/SKILL.md|**The files the merge touched are the files both sides changed since the merge base.**
베이스 해소|implement-unattended/SKILL.md|For each commit `git merge-base --all HEAD^1 HEAD^2` prints, intersect `git diff --no-renames --name-only <merge base> HEAD^1` with `git diff --no-renames --name-only <merge base> HEAD^2`
베이스 해소|implement-unattended/SKILL.md|**Do not gather the items earlier stages ran from the ledger or the run directory.**
베이스 해소|implement-unattended/SKILL.md|match the files the pull request changes (`git diff --no-renames --name-only HEAD^2 HEAD`) against it by GitHub's path filter rules
베이스 해소|implement-unattended/SKILL.md|When no file matches, CI does not run that workflow's set on this pull request, so add the items of that set whose axis covers the files the pull request changes
베이스 해소|implement-unattended/SKILL.md|one file the pull request changes paired verbatim with the `paths:` entry it matched. A workflow with no pair written counts as not matched
베이스 해소|implement-unattended/SKILL.md|**When a workflow cannot be matched in place, do not narrow.**
베이스 해소|implement-unattended/SKILL.md|pick by the axes of every file the segment changed against the merged base sha (`git diff --no-renames --name-only <merged base sha>...HEAD`) instead of the intersection
베이스 해소|implement-unattended/SKILL.md|sections by `covers:`·`anchors:` into `CHECK_PUSH_SECTIONS`, goals as the REST goals (`print-rest-goals` names) of the scripts whose body calls or reads those files by path into `CHECK_PUSH_GOALS`
베이스 해소|implement-unattended/SKILL.md|an item that file says has no name `check-push` takes is not picked, and the terminal message names it as an item not picked
베이스 해소|implement-unattended/SKILL.md|over the scope the paragraph **The checks a base resolution runs** below sets
EOF
n=$(grep -cF -- 'for the files the merge touched' "$SK/implement-unattended/SKILL.md" || true)
check "베이스 해소 implement-unattended/SKILL.md 가 범위 없는 「for the files the merge touched」 를 싣지 않는다" "${n:-0}" "0"
reflect_para() {
  # reflect_para <file> — the reflection-dispatch paragraph of the visual wait,
  # from its bold head up to the next bold paragraph head.
  awk '/^\*\*A predicate held for the design document\.\*\*/ { f = 1 }
       f && /^\*\*The fixed judgment\.\*\*/ { exit } f' "$1"
}
for pair in "리드:$AP_ROUTER" "교대:$RS_REFS/visual-dispatch.md"; do
  who=${pair%%:*}
  para=$(reflect_para "${pair#*:}")
  for lit in \
    'When the predicate'"'"'s first line is `승인 보류 — 설계 문서 반영 대기`' \
    '-- reconverge -p "/cc-cmds:design-reconverge <스냅숏 design_doc> 승인 화면 반영 <시각-판정 기록 절대 경로>"' \
    '**The reflection'"'"'s end is not a re-plan signal.**' \
    'is the `중단 기록` of the visual publish step'"'"'s last `중단 답` row' \
    'a later answer of the same step to another record (a `금지-후보` question asked after the approval, for instance) is skipped, as the gate'"'"'s entry predicate skips it' \
    'Dispatch it once more, with the same scope,' \
    '「반영 두 번째 시도도 <종단> 으로 끝남' \
    'carries no option: do not report it as a question for a person — this re-dispatch handles it' \
    'A `대기` with no tail is an interactive reflection that stopped between its approval write and its sidecar write: never dispatch it' \
    'for an answer of this run the tail equals the latest `시각-판정 기록` that `visual-check.sh run-state` prints' \
    'it equals the file name of that row'"'"'s `출처 기록` (`<run id>/halt/<file>.md`)' \
    'a second `precondition-failed` stop record carries no option either' \
    'A reflection now writes no stop of its own: the person decided every line in the approval' \
    'Per screen — no `**구현 승인**` line — read the tail from the held screen'"'"'s `**화면 승인**` line' \
    'dispatch the reflection of an approved screen still at `대기`'
  do
    check "$who 사본의 반영 파견 문단이 「${lit}」 을 싣는다" "$(mo_count "$para" "$lit")" "1"
  done
done
lead_para=$(reflect_para "$AP_ROUTER")
shift_para=$(reflect_para "$RS_REFS/visual-dispatch.md")
check "반영 파견 문단이 리드·교대 사본에서 바이트까지 같다" \
  "$([ -n "$lead_para" ] && [ "$lead_para" = "$shift_para" ] && echo 예 || echo 아니오)" "예"
# The per-screen approval paragraph: both router copies read a slice's own
# screens, ask the screen's latest record, and park a slice whose approval
# broke before the merge, in the same words.
screen_para() {
  # screen_para <file> — the paragraph that begins with the per-screen head.
  awk '/^\*\*Approval per screen\.\*\*/ { print; exit }' "$1"
}
lead_sp=$(screen_para "$AP_ROUTER")
shift_sp=$(screen_para "$RS_REFS/visual-dispatch.md")
for lit in \
  '`visual-check.sh approval <스냅숏 design_doc> --screens <ids, comma-separated>`' \
  'A failure line names the screen as `화면 <id>`, with or without parentheses' \
  'the gate'"'"'s `stale-screens --manifest <매니페스트>` names a screen whose approval no answer of this run gave' \
  'whose `**대상 화면**` names that screen' \
  'with a warning containing `시각 승인 풀림`'
do
  check "교대 사본의 화면별 승인 문단이 「${lit}」 을 싣는다" "$(mo_count "$shift_sp" "$lit")" "1"
done
check "화면별 승인 문단이 리드·교대 사본에서 바이트까지 같다" \
  "$([ -n "$lead_sp" ] && [ "$lead_sp" = "$shift_sp" ] && echo 예 || echo 아니오)" "예"
for pair in "implement:$SK/implement/SKILL.md" "implement-unattended:$SK/implement-unattended/SKILL.md"; do
  check "${pair%%:*} 가 슬라이스의 화면으로 승인 술어를 읽는다" \
    "$(mo_count "$(cat "${pair#*:}")" 'approval <document> --screens <the slice'"'"'s screen ids, comma-separated>`')" "1"
done
# Per-screen approval is written by one stage and read by three others, so the
# sentences they share are pinned: the publish stage clears approvals this run
# did not give before it picks a batch, re-checks the files the record's own
# scan took and judges them screen by screen, and leaves the kept lines to the
# attachment; the reflection reads one source per seat; the morning report reads
# each screen's own lines.
while IFS='|' read -r who file lit; do
  [ -n "$file" ] || continue
  n=$(grep -cF -- "$lit" "$SK/$file" || true)
  check "$who ${file} 가 「${lit}」 을 싣는다" "$([ "${n:-0}" -ge 1 ] && echo 예 || echo 아니오)" "예"
done <<'EOF'
다시 물을 화면|visual-publish-unattended/SKILL.md|**Before every `next-batch` call, clear the approvals that do not stand in this run**: run `<the gate's absolute path> stale-screens --manifest "$CC_PIPELINE_MANIFEST"`
화면별 기계 검사|visual-publish-unattended/SKILL.md|**The record's machine check covers the record's target screens' files and no other**
화면별 기계 검사|visual-publish-unattended/SKILL.md|the same files its own `scan` took, not only the approved ones
화면별 기계 검사|visual-publish-unattended/SKILL.md|Exit 1 → judge each screen answered `승인` on its own, against the output kept when the record was written
화면별 예외|visual-publish-unattended/SKILL.md|That write puts no `**어긋남 예외**` line: the line is the interactive approval's alone
화면별 예외|_common/approval-reflection.md|Neither seat reads the
화면별 예외|_common/approval-reflection.md|- **What `<k>` counts.** In a halt record
화면별 예외|_common/approval-reflection.md|attachment that name a scope screen, and nothing else; interactive, it is
화면별 반영 보고|autopilot/references/act3-report.md|read each screen's `**화면 반영**` line where this item says `**문서 반영**`
화면별 반영 보고|autopilot/references/act3-report.md|With no `**문서 반영**` and no `**화면 반영**` line other than `불요`, leave the section out
화면별 답 안내|autopilot/references/act3-report.md|When that record offers `화면별 판정` — it asks about two screens or more
EOF

# ---------------------------------------------------------------------------
# 6e-8. Overwriting the shared runtime shows what it voids, and a person's
#       approval that broke on its inputs is asked again
#
# Both writers of `support.js` keep the replaced value in the history before
# they overwrite, show the documents the overwrite voids, and the publish stage
# overwrites only over the list the person saw. When a person's approval breaks
# on its input bundle, both router copies dispatch the publish stage again and
# write the same blocked-point sentence the morning report copies. A copy that
# loses one of these sentences leaves an approval void with nobody told, or
# points the seat at the interactive path, and stays green.
# ---------------------------------------------------------------------------
while IFS='|' read -r who file lit; do
  [ -n "$file" ] || continue
  n=$(grep -cF -- "$lit" "$SK/$file" || true)
  check "$who ${file} 가 「${lit}」 을 싣는다" "$([ "${n:-0}" -ge 1 ] && echo 예 || echo 아니오)" "예"
done <<'EOF'
런타임 이력|visual/SKILL.md|**Append the replaced value to the history before overwriting.**
런타임 이력|visual/SKILL.md|Overwrite `support.js` only after that rename has landed; when the history write fails, do not overwrite
런타임 이력|visual/SKILL.md|the runtime history `support.history` Step 4 (c) appends to
런타임 고지|visual/SKILL.md|then the output of `visual-check.sh runtime-users <design document>` verbatim
런타임 고지|visual-publish-unattended/SKILL.md|then the output of `visual-check.sh runtime-users <document>` (`--surface 읽기`) verbatim
런타임 고지|visual-publish-unattended/SKILL.md|`런타임 무효 대상=<문서 키, …|없음|판독 불가>`
런타임 고지|visual-publish-unattended/SKILL.md|`교체 전 런타임 sha256=<hex>`
목록 비교|visual-publish-unattended/SKILL.md|**and the list of documents the overwrite voids is the one that record showed**
목록 비교|visual-publish-unattended/SKILL.md|「무효가 될 문서 목록을 읽지 못해 런타임을 덮지 않았습니다 — <the first line `runtime-users` printed>」
목록 비교|visual-publish-unattended/SKILL.md|「목록이 읽힐 때까지 `승인` 은 런타임을 덮지 않습니다」
런타임만 다른 답|visual-publish-unattended/SKILL.md|Every `시각-판정` record's `**관측 상세**` also carries, verbatim, the two lines `visual-check.sh runtime-repin <document> --scan <the file holding the scan output the record shows>`
런타임만 다른 답|visual-publish-unattended/SKILL.md|run `visual-check.sh runtime-repin <document> --scan <that file> --record <the answered record>` (`--surface 읽기`)
런타임만 다른 답|visual-publish-unattended/SKILL.md|The one exception is the 승인 branch's runtime-only answer: when `visual-check.sh runtime-repin` prints `재고정 가능`
런타임만 다른 답|visual-publish-unattended/SKILL.md|with the runtime taken again, the same write moving this document's `**스냅숏 형태**` to the pulled-back form
런타임 이력|visual-publish-unattended/SKILL.md|the runtime history `<base>/docs/visual/support.history` (appended to)
런타임 이력|visual-publish-unattended/SKILL.md|The history write fails → overwrite nothing and halt at `시각-판정` again
다시 묻는 이유|visual-publish-unattended/SKILL.md|**A record asked again over a void approval says why first.**
다시 묻는 이유|visual-publish-unattended/SKILL.md|the order is the migration notice, this reason, then the rest of the question
승인 줄 쓰기|visual-publish-unattended/SKILL.md|That write removes only a `**구현 승인**`, a `**문서 반영**` and an `**어긋남 예외**` line already standing
대화형 예외|visual/SKILL.md|「문서대로 둘 줄 번호(쉼표로, 없으면 없음)」
대화형 예외|visual/SKILL.md|`**어긋남 예외**: 줄 <k>, 줄 <k>`
대화형 예외|visual/SKILL.md|so this step asks nothing more and writes no `실패`
대화형 예외|visual/references/sidecar.md|- **`**어긋남 예외**`** 는 0줄 또는 1줄이고, 있으면 `**문서 반영**` 바로 아래 줄이다.
대화형 예외|_common/approval-reflection.md|Interactive, the list is
아침 보고|autopilot/references/act3-report.md|— 사유 기록 없음」
아침 보고|autopilot/references/act3-report.md|— 이 런 밖의 반영 기록」
런타임 이력|visual/references/sidecar.md|부르지 않는 문서는 고정 문자열 `runtime (부르지 않음)` 이라
런타임 이력|visual/references/sidecar.md|**런타임 이력 `support.history`.**
런타임 이력|visual/references/sidecar.md|**이 정의 전에 이미 덮인 base.**
런타임 이력|_common/sidecar.md|**One headerless file in that directory is not an extract and no link file pins it:**
재파견|autopilot/references/act2-seat.md|ask the new `시각-판정` record the re-dispatched stage writes, never `/cc-cmds:visual`
재파견|autopilot/references/act3-report.md|write that sentence verbatim instead, never the one above
EOF
redispatch_blocked='「입력 묶음이 달라져 구현 승인이 무효가 되었다 — 교대가 `S2P` 를 다시 보냈으니 그 단계가 남기는 `시각-판정` 에 답할 것」'
for lit in \
  "$redispatch_blocked" \
  '**When the approval line stands and its input bundle broke it**' \
  'After `S2P` ended `정상 완료` and the screens'"'"' approval line broke on its inputs, dispatch `S2P` again with the publish step'"'"'s dispatch command' \
  'on new screens, or on a person'"'"'s approval that broke on its inputs' \
  'neither of the two sentences above, and never point the seat at `/cc-cmds:visual`'
do
  nl=$(grep -cF -- "$lit" "$AP_ROUTER" || true)
  ns=$(grep -cF -- "$lit" "$RS_REFS/visual-dispatch.md" || true)
  check "재파견 「${lit}」 이 리드·교대 사본에 같은 수로 있다" "${nl:-0}/${ns:-0}" "1/1"
done
check "아침 보고가 재파견 막힌 지점 문장을 축자로 싣는다" \
  "$(grep -cF -- "$redispatch_blocked" "$SK/autopilot/references/act3-report.md" || true)" "1"

# ---------------------------------------------------------------------------
# 6e-9. The first plugin copy is read directly only where the list says so
#
# A run that moved to a newer release runs `plugin.g<N>/cc-cmds` and records it
# in `plugin-generation`; `plugin-pin` and `plugin/cc-cmds` stay as generation 1
# for the whole run. Code that spells either name reads generation 1 whatever
# the run runs now, which is right only where the value meant is the one taken
# at run open (the hop's own checks, the `run` row's version fields, the
# write-guard source) or where generation 1 is asked about on purpose. So every
# code line under the orchestrator and the hooks that spells one of them is
# listed here by file, function and text — not by line number, so an edit
# elsewhere in the file moves nothing — and a site the list does not hold fails.
# The function is part of the key because the same line is right in one function
# and wrong in another: a copy of a listed line pasted into a new reader is a
# new reader. `-` stands for a line outside every function. Test files, comments
# and Python docstrings are left out. `orchestrator/pins.sh` is listed whole:
# the run list reads the first pin by design.
# ---------------------------------------------------------------------------
pin_reader_sites() {
  # pin_reader_sites <plugin-root> — one `<path under the root>|<function>|<line,
  # leading blanks removed>` per code line naming `plugin-pin` or
  # `plugin/cc-cmds`.
  local root="$1" f rel
  find "$root/orchestrator" "$root/hooks" -type f \( -name '*.sh' -o -name '*.py' \) \
    ! -name 'test-*' ! -name 'test_*' 2>/dev/null | LC_ALL=C sort |
  while IFS= read -r f; do
    rel=${f#"$root/"}
    awk -v rel="$rel" '
      BEGIN { fn = "-"; py = (rel ~ /\.py$/) }
      index($0, "\"\"\"") {
        t = $0; n = gsub(/"""/, "", t)
        if (n % 2 == 1) { inq = !inq; next }
        next
      }
      inq { next }
      { line = $0; sub(/^[ \t]+/, "", line) }
      line ~ /^#/ { next }
      py && /^[^ \t]/ && !/^[])}]/ { fn = "-" }
      py && line ~ /^def [A-Za-z0-9_]+/ { fn = line; sub(/^def /, "", fn); sub(/[^A-Za-z0-9_].*$/, "", fn) }
      !py && /^[A-Za-z_][A-Za-z0-9_]*\(\)/ { fn = $0; sub(/\(\).*$/, "", fn) }
      line ~ /plugin-pin|plugin\/cc-cmds/ { print rel "|" fn "|" line }
      !py && (/^}/ || /^[A-Za-z_][A-Za-z0-9_]*\(\).*}[ \t]*$/) { fn = "-" }
    ' "$f"
  done
}
pin_reader_unlisted() {
  # pin_reader_unlisted <allow-list file> — the sites on stdin the list lacks.
  local s
  while IFS= read -r s; do
    case "${s%%|*}" in orchestrator/pins.sh) continue ;; esac
    grep -qxF -- "$s" "$1" || printf '%s\n' "$s"
  done
}
PIN_ALLOW="$WORK/pin-reader-allow.txt"
cat > "$PIN_ALLOW" <<'EOF'
orchestrator/fleet-close.sh|close_one|local gate="$6/plugin/cc-cmds/orchestrator/gate.sh" ledger="$4" verdict rc=0 detail
orchestrator/fleet.sh|fleet_successor_start_locked|R_GATE="$rd/plugin/cc-cmds/orchestrator/gate.sh"
orchestrator/gate.sh|-|*/plugin/cc-cmds/orchestrator) GATE_LOAD_SET_REC=${GATE_DIR%/plugin/cc-cmds/orchestrator}/plugin-pin ;;
orchestrator/gate.sh|gate_audit_version|[ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/plugin-pin" ] || { printf '미상'; return 0; }
orchestrator/gate.sh|gate_audit_plugin_word|[ -f "$p" ] || p="$RUN_DIR/plugin-pin"
orchestrator/gate.sh|gate_hop_or_die|[ -f "$1/plugin-pin" ] || return 0
orchestrator/gate.sh|gate_repin_try|[ -f "$rd/plugin-pin" ] || return 0
orchestrator/gate.sh|gate_repin_first_hop|1) t="$rd/plugin/cc-cmds/orchestrator" ;;
orchestrator/gate.sh|gate_run_dir_unopened|[ ! -d "${CC_GATE_SETTINGS_OVERRIDE:-$1/settings}" ] && [ ! -f "$1/plugin-pin" ]
orchestrator/gate.sh|gate_main|if [ "$run_reaped_read" != 1 ] && [ ! -d "$hop_rd/settings" ] && [ ! -f "$hop_rd/plugin-pin" ]; then
orchestrator/gate.sh|gate_main|if [ "$run_reaped_read" != 1 ] && [ -f "$RUN_DIR/plugin-pin" ]; then
orchestrator/gate.sh|gate_argv0_is_plugin_exec|[ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/plugin-pin" ] || return 1
orchestrator/gate.sh|gate_argv0_is_plugin_exec|1) [ "$d" = "$p/plugin/cc-cmds/orchestrator" ] && return 0 ;;
orchestrator/pin.sh|pin_file|printf '%s' "$1/plugin-pin"
orchestrator/pin.sh|pin__dir_generation_set|"$rd/plugin/cc-cmds"|"$rd/plugin/cc-cmds/"*) PIN_DIR_GEN=1; return 0 ;;
orchestrator/pin.sh|pin__own_generation_set|1) [ "$hp" != "$rdp/plugin/cc-cmds/orchestrator" ] || PIN_OWN_GEN=1 ;;
orchestrator/pin.sh|pin_loop_target|[ -f "$rd/plugin-pin" ] || return 1
orchestrator/pin.sh|pin__first_copy_confined|ep="$rd/plugin/cc-cmds"
orchestrator/pin.sh|pin__first_copy_confined|[ -z "$pp" ] || [ "$pp" = "$rdp/plugin/cc-cmds" ]
orchestrator/pin.sh|pin_hop_refusal|f="$rd/plugin-pin"
orchestrator/pin.sh|pin_hop_refusal|:2:plugin-pin) printf 'plugin-pin is present but the copy is not: %s — recovery: rm "%s"' "$f" "$f" ;;
orchestrator/pin.sh|pin_hop_refusal|:3:plugin-pin) printf "plugin-pin points at something that is not this run's copy: %s — it is not a pin this run published, so nothing is executed" "$f" ;;
orchestrator/pin.sh|pin_hop_refusal|*:2:plugin-pin) printf '%s: plugin-pin 은 있는데 사본이 없습니다: %s — 설치본 코드로 계속합니다' "$who" "$f" ;;
orchestrator/pin.sh|pin_hop_refusal|*:3:plugin-pin) printf '%s: plugin-pin 이 이 런의 사본이 아닌 곳을 가리킵니다: %s — 설치본 코드로 계속합니다' "$who" "$f" ;;
orchestrator/pin.sh|pin_take|local tmpdir="$rd/plugin.$$" tmppin="$rd/plugin-pin.$$" dst
orchestrator/pin.sh|pin_take|printf 'plugin-dir\t%s\n' "$rd/plugin/cc-cmds"
orchestrator/rekick.sh|rk_mark_urgent|pin="$rd/plugin/cc-cmds/orchestrator/route.sh"
orchestrator/run.sh|run_copy_generation_into|[ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/plugin-pin" ] || return 0
orchestrator/run.sh|run_plugin_pin_id|[ -f "$f" ] || f="$RUN_DIR/plugin-pin"
orchestrator/run.sh|run_hop_or_die|2) die "plugin-pin is present but the copy is not: $rd/plugin-pin — recovery: rm \"$rd/plugin-pin\"" ;;
orchestrator/run.sh|run_hop_or_die|3) die "plugin-pin points at something that is not this run's copy: $rd/plugin-pin — it is not a pin this run published, so nothing is executed" ;;
orchestrator/stale-run-cleanup.sh|pinned_without_verb|[ -e "$1/plugin-pin" ] || return 1
orchestrator/stale-run-cleanup.sh|pinned_without_verb|! grep -q '^gate_verb_end_abandoned()' "$1/plugin/cc-cmds/orchestrator/gate.sh" 2>/dev/null
orchestrator/statusline.sh|-|if [ -f "$best_rd/plugin/cc-cmds/orchestrator/observer-protocol" ]; then
orchestrator/successor.sh|sc_knows_record|[ -e "$1/plugin/cc-cmds/orchestrator/successor.sh" ]
EOF
pin_sites=$(pin_reader_sites "$PLUGIN_ROOT")
pin_unl=$(printf '%s\n' "$pin_sites" | sed '/^$/d' | pin_reader_unlisted "$PIN_ALLOW")
check "고정 사본 직접 읽기 자리를 하나 이상 찾는다" \
  "$([ "$(printf '%s\n' "$pin_sites" | grep -c '|' || true)" -ge 10 ] && echo 예 || echo 아니오)" "예"
check "고정 사본을 직접 읽는 코드가 모두 목록에 있다" "$pin_unl" ""
PINFIX="$WORK/pinfix"
mkdir -p "$PINFIX/orchestrator" "$PINFIX/hooks"
printf '%s\n' '#!/usr/bin/env bash' '# plugin-pin is named in a comment' \
  '  v=$(cat "$RUN_DIR/plugin-pin")' > "$PINFIX/orchestrator/new-reader.sh"
printf '%s\n' 'cat "$RUN_DIR/plugin-pin"' > "$PINFIX/orchestrator/test-new.sh"
printf '%s\n' 'def f():' '    """reads plugin/cc-cmds' '    plugin/cc-cmds again"""' \
  '    return "plugin/cc-cmds"' > "$PINFIX/hooks/h.py"
check "목록 밖의 자리를 심은 픽스처에서 그 두 줄만 실패로 잡는다" \
  "$(pin_reader_sites "$PINFIX" | pin_reader_unlisted "$PIN_ALLOW")" \
  'hooks/h.py|f|return "plugin/cc-cmds"
orchestrator/new-reader.sh|-|v=$(cat "$RUN_DIR/plugin-pin")'
# 목록에 있는 줄을 글자 그대로 다른 함수에 옮겨 심는다. 같은 파일·같은 줄이라 함수를
# 보지 않는 대조는 이것을 통과시킨다. 원래 함수 안의 같은 줄은 잡히지 않아야 한다.
PINFN="$WORK/pinfn"
mkdir -p "$PINFN/orchestrator" "$PINFN/hooks"
printf '%s\n' 'pin_loop_target() {' '  [ -f "$rd/plugin-pin" ] || return 1' '}' \
  'other_reader() {' '  [ -f "$rd/plugin-pin" ] || return 1' '}' \
  'one_liner() { :; }' '[ -f "$rd/plugin-pin" ] || return 1' > "$PINFN/orchestrator/pin.sh"
check "목록의 줄을 다른 함수와 함수 밖에 심으면 그 자리만 실패로 잡는다" \
  "$(pin_reader_sites "$PINFN" | pin_reader_unlisted "$PIN_ALLOW")" \
  'orchestrator/pin.sh|other_reader|[ -f "$rd/plugin-pin" ] || return 1
orchestrator/pin.sh|-|[ -f "$rd/plugin-pin" ] || return 1'

printf '\n통과 %s · 실패 %s\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
