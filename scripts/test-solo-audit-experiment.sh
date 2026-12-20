#!/usr/bin/env bash
# Test scripts/solo-audit-experiment.sh and scripts/solo-audit-compare.sh
# against tests/fixtures/solo-audit-experiment/.
#
# The real corpus (audit reports, run manifests, ledgers, interview records)
# lives under `docs/`, which is not tracked, so every input here is synthetic:
# a small git repository built under `mktemp -d` stands in for the main
# repository, the gate and the CLI are stubs swapped in by SOLO_EXP_GATE and
# SOLO_EXP_CLAUDE_BIN, and only the manifest check is real — the experiment
# script sources this checkout's plugins/cc-cmds/orchestrator/run.sh.
#
# The verdict rule is pinned by golden files: a threshold changed after the
# experiment breaks a golden instead of passing in silence. Regenerate the
# goldens only for an intended rule change: SOLO_EXP_UPDATE_GOLDEN=1.
#
# The experiment scenarios are shared with
# scripts/test-solo-audit-experiment-part2.sh, which runs the halt outside the
# policy table, the slot replacements, contamination, the classification
# cross-check, the solo side's parked first audit, the arm-word leak and the
# pair reruns. The helpers both files use are in
# tests/fixtures/solo-audit-experiment/suite-lib.sh.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
fixtures="$repo_root/tests/fixtures/solo-audit-experiment"
exp_sh="$script_dir/solo-audit-experiment.sh"
compare="$script_dir/solo-audit-compare.sh"

failures=0
passed=0

for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

# The real gate snapshot and run.sh below would reach the user's screen and
# leave a dashboard server behind; this suite asserts neither, so both are off.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD

tmp=$(mktemp -d "${TMPDIR:-/tmp}/tsae.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

# shellcheck source=../tests/fixtures/solo-audit-experiment/suite-lib.sh
. "$fixtures/suite-lib.sh"

# ---- compare: build an experiment directory from a spec ----------------------

# build_compare <spec> <dir> — pair records and classification results.
build_compare() {
  local spec="$1" d="$2"
  rm -rf "$d"; mkdir -p "$d/classify"
  awk -F'\t' -v d="$d" '
    function defects(f, u, sk,   i, sep) {
      printf "{\"defects\":[" > f
      for (i = 1; i <= u; i++) {
        printf "%s{\"id\":\"D%d\",\"routing\":\"조정 패스 적용\",\"class\":\"%s\",\"reason\":\"-\"}", (i > 1 ? "," : ""), i, (i <= sk ? "골격급" : "비골격") > f
      }
      printf "]}\n" > f
      close(f)
    }
    /^#/ || NF == 0 { next }
    $1 == "pair" {
      p = d "/pairs/" $2; system("mkdir -p \"" p "\"")
      f = p "/pair.tsv"
      printf "status\t유효\nteam_label\tt%s\nsolo_label\ts%s\n", $2, $2 > f
      printf "team_unique\t%s\nteam_bytes\t%s\nteam_unremedied\t%s\nteam_reviewers\t4\nteam_plugin\t2.80.0@aaaaaaaaaaaa\n", $3, $4, $5 > f
      printf "solo_unique\t%s\nsolo_bytes\t%s\nsolo_unremedied\t%s\nsolo_reviewers\t4\nsolo_plugin\t2.83.1@bbbbbbbbbbbb\n", $7, $8, $9 > f
      close(f)
      defects(d "/classify/t" $2 ".json", $3, $6)
      defects(d "/classify/s" $2 ".json", $7, $10)
    }
    $1 == "invalid" {
      p = d "/pairs/" $2; system("mkdir -p \"" p "\"")
      printf "status\t무효\ninvalid_reason\t%s\n", $3 > (p "/pair.tsv"); close(p "/pair.tsv")
    }
    $1 == "review" { rv[++nr] = $2 "\t" $3 "\t조정 패스 적용\t경계\t" ($4 == "-" ? "" : $4) }
    END {
      if (nr) { f = d "/classify/review.tsv"; print "표지\tid\t라우팅\t모델 사유\t사람 판정" > f; for (i = 1; i <= nr; i++) print rv[i] > f }
    }' "$spec"
  # An ambiguous defect is one more entry in its report's result.
  local l id
  while IFS='	' read -r l id; do
    jq --arg i "$id" '.defects += [{id: $i, routing: "조정 패스 적용", class: "애매", reason: "-"}]' "$d/classify/$l.json" > "$d/classify/$l.json.tmp"
    mv "$d/classify/$l.json.tmp" "$d/classify/$l.json"
  done < <(awk -F'\t' '$1 == "amb" { print $2 "\t" $3 }' "$spec")
}

# ---- compare: golden verdicts ----------------------------------------------

for c in approx ratio-ne veto invalid review-blank; do
  d="$tmp/compare/$c"
  build_compare "$fixtures/compare/$c.spec" "$d"
  if [[ "${SOLO_EXP_UPDATE_GOLDEN:-0}" == "1" ]]; then
    bash "$compare" --exp "$d" --out "$fixtures/compare/$c.expected.md"
  fi
  if bash "$compare" --exp "$d" --out - > "$tmp/out.md" 2>"$tmp/err"; then
    if diff -u "$fixtures/compare/$c.expected.md" "$tmp/out.md" > "$tmp/diff"; then
      pass "compare golden: $c ($(tail -n 1 "$tmp/out.md"))"
    else
      fail "compare golden diff: $c"; cat "$tmp/diff" >&2
    fi
  else
    fail "compare exited non-zero on $c"; cat "$tmp/err" >&2
  fi
done

want_verdict() {
  local c="$1" v="$2" got
  got=$(tail -n 1 "$fixtures/compare/$c.expected.md")
  [[ "$got" == "# verdict: $v" ]] && pass "golden $c carries verdict $v" || fail "golden $c carries '$got', not $v"
}
want_verdict approx "≈"
want_verdict ratio-ne "≠"
want_verdict veto "≠"
want_verdict invalid "판정 불가"
want_verdict review-blank "판정 불가"
grep -qF -- '- 발동: 예' "$fixtures/compare/veto.expected.md" && pass "veto golden: the veto decided it" || fail "veto golden: veto not fired"
grep -qF -- '- 발동: 아니오' "$fixtures/compare/ratio-ne.expected.md" && pass "ratio-ne golden: the ratio decided it" || fail "ratio-ne golden: the veto fired"

# ---- compare: mutation — one fence value changed flips the verdict -----------
#
# pair.tsv carries the disclosure-block values as read. Raising pair 3's solo
# unique-defect count from 6 to 7 moves the density median from 1.5 to 1.75.

d="$tmp/compare/approx"
awk -F'\t' 'BEGIN { OFS = "\t" } $1 == "solo_unique" { $2 = 7 } { print }' "$d/pairs/3/pair.tsv" > "$d/pairs/3/pair.tsv.m"
mv "$d/pairs/3/pair.tsv.m" "$d/pairs/3/pair.tsv"
jq '.defects += [{id: "D7", routing: "조정 패스 적용", class: "비골격", reason: "-"}]' "$d/classify/s3.json" > "$d/classify/s3.m"
mv "$d/classify/s3.m" "$d/classify/s3.json"
bash "$compare" --exp "$d" --out - > "$tmp/out.md" 2>/dev/null || true
if diff -q "$fixtures/compare/approx.expected.md" "$tmp/out.md" >/dev/null; then
  fail "mutation (pair 3 solo 6 -> 7) still matches the golden"
elif [[ "$(tail -n 1 "$tmp/out.md")" == "# verdict: ≠" ]] && grep -qF '결함/KB 비 S/T 중앙값: 1.750' "$tmp/out.md"; then
  pass "mutation (pair 3 solo 6 -> 7) moves the median to 1.750 and the verdict to ≠"
else
  fail "mutation changed the output but not as expected"; cat "$tmp/out.md" >&2
fi

# ---- compare: input defects ------------------------------------------------

d="$tmp/compare/bad"
build_compare "$fixtures/compare/approx.spec" "$d"
awk -F'\t' 'BEGIN { OFS = "\t" } $1 == "team_bytes" { $2 = "많음" } { print }' "$d/pairs/2/pair.tsv" > "$d/p" && mv "$d/p" "$d/pairs/2/pair.tsv"
rc=0; bash "$compare" --exp "$d" --out - >/dev/null 2>&1 || rc=$?
[[ "$rc" == "1" ]] && pass "compare: non-numeric value → exit 1" || fail "compare: non-numeric value gave exit $rc"
build_compare "$fixtures/compare/approx.spec" "$d"
rm -f "$d/classify/s4.json"
rc=0; bash "$compare" --exp "$d" --out - >/dev/null 2>&1 || rc=$?
[[ "$rc" == "1" ]] && pass "compare: missing classification → exit 1" || fail "compare: missing classification gave exit $rc"
rc=0; bash "$compare" --exp "$tmp/nowhere" >/dev/null 2>&1 || rc=$?
[[ "$rc" == "2" ]] && pass "compare: missing directory → exit 2" || fail "compare: missing directory gave exit $rc"
build_compare "$fixtures/compare/veto.spec" "$d"
awk -F'\t' 'BEGIN { OFS = "\t" } NR > 1 && $2 == "D9" && $1 == "s4" { $5 = "글쎄" } { print }' "$d/classify/review.tsv" > "$d/r" && mv "$d/r" "$d/classify/review.tsv"
bash "$compare" --exp "$d" --out - > "$tmp/out.md" 2>/dev/null || true
if [[ "$(tail -n 1 "$tmp/out.md")" == "# verdict: 판정 불가" ]] && grep -qF '골격급·비골격 밖의 값' "$tmp/out.md"; then
  pass "compare: a judgment outside 골격급·비골격 → 판정 불가"
else
  fail "compare: an out-of-vocabulary judgment was accepted"
fi

# ---- the synthetic main repository and the experiment environment ----------

build_main
exp_env

# ---- the candidate surface ------------------------------------------------------

protocol="$repo_root/scripts/prompt-change-protocol.md"
FORBIDDEN=$(sed -n 's/^\*\*금지어\*\*: //p' "$protocol")
ARMS="solo team 단독 팀"
# hits <text> <words> — the words of the list the text holds: an ASCII word in
# any case between characters outside [A-Za-z0-9_], any other as a substring.
hits() {
  local w out=""
  for w in $2; do
    if [[ "$w" =~ ^[A-Za-z0-9_]+$ ]]; then
      printf '%s\n' "$1" | LC_ALL=C grep -qiE "(^|[^A-Za-z0-9_])${w}([^A-Za-z0-9_]|\$)" && out="${out} ${w}"
    else
      printf '%s\n' "$1" | LC_ALL=C grep -qF -- "$w" && out="${out} ${w}"
    fi
  done
  printf '%s' "$out"
}
# run_surface <manifest> <grant> <owner-doc> — what a stage reads of one run
# that the runner wrote, the document path replaced by <DOC>.
run_surface() {
  {
    grep -m 1 -E '^- `target` ' "$1"
    grep -hE '^(\*\*(사용자 확인 문면|승인 문면|종료 지점|보고서)\*\*: |- `종료 절` )' "$1" "$2"
    awk '/^## 의도$/ { on = 1; next } on && /^## / { exit } on' "$1"
    awk '/^```json$/ { on = 1; next } on && /^```$/ { exit } on' "$1" \
      | jq -r '[.entry_rationale, .design_rationale, .design_tier_rationale, .design_scope_rationale, .work_class_rationale, .notes, (.targets[]?.why), (.steps[]?.summary)] | .[] | strings'
  } | awk -v d="$3" '{ s = $0; o = ""; while ((i = index(s, d)) > 0) { o = o substr(s, 1, i - 1) "<DOC>"; s = substr(s, i + length(d)) } print o s }'
}

want=$(sed -n 's/^FORBIDDEN_WORDS="\(.*\)"$/\1/p' "$exp_sh")
[[ -n "$FORBIDDEN" && "$want" == "$FORBIDDEN" ]] \
  && pass "surface: the runner's forbidden words are the protocol's 금지어 line, byte for byte" \
  || fail "surface: the runner's forbidden words '$want' differ from the protocol's '$FORBIDDEN'"
[[ "$(sed -n 's/^ARM_WORDS="\(.*\)"$/\1/p' "$exp_sh")" == "$ARMS" ]] \
  && pass "surface: the runner's arm names are solo, team, 단독 and 팀" || fail "surface: the runner's arm names differ"
grep -qxF '# Protocol: scripts/prompt-change-protocol.md' "$exp_sh" \
  && pass "surface: the runner's header carries the protocol block" || fail "surface: no protocol block in the runner's header"
got=$(hits "$(cat "$script_dir/solo-audit-classify.md")" "$ARMS")
[[ -z "$got" ]] && pass "surface: the classification prompt names neither arm" || fail "surface: the classification prompt carries${got}"
saw3=0
: > "$tmp/all.out"

# ---- usage and the cost guard ----------------------------------------------

scenario usage
rc=0; xp run --exp-id 20261017-0000000a >/dev/null 2>&1 || rc=$?
[[ "$rc" == "2" ]] && pass "usage: billed call without --budget-usd → exit 2" || fail "usage: no --budget-usd gave exit $rc"
rc=0; xp run --exp-id 2026-bad --budget-usd 9 >/dev/null 2>&1 || rc=$?
[[ "$rc" == "2" ]] && pass "usage: malformed --exp-id → exit 2" || fail "usage: malformed --exp-id gave exit $rc"
rc=0; xp --rerun-pair 1 --exp-id 20261017-0000000a >/dev/null 2>&1 || rc=$?
[[ "$rc" == "2" ]] && pass "usage: --rerun-pair without --budget-usd → exit 2" || fail "usage: --rerun-pair without budget gave exit $rc"
[[ ! -e "$main/docs/solo-audit-experiment/20261017-0000000a" ]] && pass "usage: a refused call writes no experiment directory" || fail "usage: a refused call wrote the experiment directory"

# ---- selection and preparation (dry run) -----------------------------------

scenario dry
E1=20261017-000000d1
rc=0; xp run --dry-run --exp-id "$E1" --budget-usd 1 > "$sc/out" 2>&1 || rc=$?
if [[ "$rc" == "0" ]]; then pass "dry run exits 0"; else fail "dry run gave exit $rc"; cat "$sc/out" >&2; fi
[[ "$(acts)" == "0" && "$(calls)" == "0" ]] && pass "dry run: no router-shift and no CLI call" || fail "dry run: $(acts) act / $(calls) CLI calls"
sel="$main/docs/solo-audit-experiment/$E1/selection.tsv"
disp() { awk -F'\t' -v r="$1" '$1 == r { print $7 "|" $8 }' "$sel"; }
got=$(awk -F'\t' '$7 ~ /^선정 / { print $7 "=" $1 }' "$sel" | LC_ALL=C sort | tr '\n' ' ')
[[ "$got" == "선정 1=docs-c1.md 선정 2=docs-c2.md 선정 3=docs-c4.md 선정 4=docs-c5.md 선정 5=docs-c6.md " ]] \
  && pass "selection: quantile ranks 0 1 3 4 5 of six candidates" || fail "selection: picked '$got'"
[[ "$(disp docs-c3.prior-0000c3c3.md)" == "예비 2-1|-" ]] \
  && pass "selection: rank 2, as far from position 1 as from position 3, is the reserve of the smaller slot (예비 2-1)" \
  || fail "selection: c3 prior is '$(disp docs-c3.prior-0000c3c3.md)'"
[[ "$(awk -F'\t' '$7 ~ /^예비 / { n++ } END { print n + 0 }' "$sel")" == "1" ]] \
  && pass "selection: the one unpicked candidate is the only reserve" || fail "selection: reserve rows differ"
case "$(disp docs-c3.md)" in "제외|같은 owner-doc 의 첫 감사 보고서 docs-c3.prior-0000c3c3.md 가 따로 있다 (재감사)") pass "selection: a re-audit under the plain name is excluded when the first audit was moved to .prior" ;; *) fail "selection: c3 re-audit is '$(disp docs-c3.md)'" ;; esac
case "$(disp docs-w1.md)" in "제외|창 밖 (UTC 2026-10-09)") pass "window: +09:00 freeze on 10-10 is 10-09 UTC → out" ;; *) fail "window: w1 is '$(disp docs-w1.md)'" ;; esac
case "$(disp docs-w2.md)" in "제외|창 밖 (UTC 2026-10-17)") pass "window: 10-17 00:30 UTC → out" ;; *) fail "window: w2 is '$(disp docs-w2.md)'" ;; esac
[[ "$(disp docs-c6.md)" == "선정 5|-" ]] && pass "window: +09:00 freeze on 10-17 is 10-16 UTC → in" || fail "window: c6 is '$(disp docs-c6.md)'"
case "$(disp docs-t1.md)" in "제외|팀 티어가 아니다"*) pass "selection: solo-tier original run excluded" ;; *) fail "selection: t1 is '$(disp docs-t1.md)'" ;; esac
case "$(disp docs-b1.md)" in "제외|design_scope 가 base 다") pass "selection: base scope excluded" ;; *) fail "selection: b1 is '$(disp docs-b1.md)'" ;; esac
case "$(disp docs-c1.A1-3.md)" in "제외|같은 owner-doc 의 첫 감사 보고서 docs-c1.md 가 따로 있다 (재감사)") pass "selection: the first audit per owner-doc is kept" ;; *) fail "selection: re-audit is '$(disp docs-c1.A1-3.md)'" ;; esac
case "$(disp docs-n1.A1-3.md)" in "제외|같은 owner-doc 의 첫 감사 보고서 docs-n1.md 가 따로 있다 (재감사)") pass "selection: a re-audit is excluded when the first audit has no block" ;; *) fail "selection: n1 re-audit is '$(disp docs-n1.A1-3.md)'" ;; esac
case "$(disp docs-n2.A1-3.md)" in "제외|같은 owner-doc 의 첫 감사 보고서 docs-n2.md 가 따로 있다 (재감사)") pass "selection: with no readable freeze time on the plain-named report, the name marks the first audit" ;; *) fail "selection: n2 re-audit is '$(disp docs-n2.A1-3.md)'" ;; esac
[[ "$(disp docs-n1.md)" == "제외|공시 블록이 없다" ]] && pass "selection: a report without the block is recorded as 제외" || fail "selection: n1 is '$(disp docs-n1.md)'"
case "$(disp docs-g1.md)" in "제외|기준 트리"*) pass "selection: 기준 트리 ≠ 판본= excluded" ;; *) fail "selection: g1 is '$(disp docs-g1.md)'" ;; esac
case "$(disp docs-h1.md)" in "제외|인터뷰 기록 해시"*) pass "selection: interview hash mismatch excluded" ;; *) fail "selection: h1 is '$(disp docs-h1.md)'" ;; esac
[[ -z "$(disp docs-reader-c1.md)" ]] && pass "selection: reader- files are not in the population" || fail "selection: reader file listed"
[[ "$(awk -F'\t' '$1 == "docs-c2.md" { print $5 }' "$sel")" == "20261012-00000c22" ]] \
  && pass "selection: of three runs, the latest kickoff before the freeze is the original" || fail "selection: c2's original run is wrong"
[[ "$(awk -F'\t' '$1 == "docs-c6.md" { print $3 }' "$sel")" == "2026-10-16T23:00:00Z" ]] \
  && pass "selection: freeze time rendered in UTC" || fail "selection: c6 freeze column wrong"

scenario dry2
E2=20261017-000000d2
xp run --dry-run --exp-id "$E2" >/dev/null 2>&1 || true
if diff -q "$sel" "$main/docs/solo-audit-experiment/$E2/selection.tsv" >/dev/null; then
  pass "selection: the same input gives the same selection"
else
  fail "selection: two runs disagree"
fi

# Preparation of the dry run.
ST1="$tmp/sc-dry/state"
SOLO_EXP_STATE_ROOT="$ST1"
c1clone=$(pstate "$E1" 1 clone)
[[ "$(cd "$c1clone" && git rev-parse HEAD)" == "$base" ]] && pass "prepare: the clone's HEAD is the base commit" || fail "prepare: clone HEAD is not the base commit"
[[ "$(cd "$c1clone" && git rev-parse --abbrev-ref HEAD)" == "base" ]] && pass "prepare: branch base" || fail "prepare: not on base"
[[ "$(cd "$c1clone" && git for-each-ref --format='%(refname)')" == "refs/heads/base" && -z "$(cd "$c1clone" && git remote)" ]] \
  && pass "prepare: the clone keeps only the base branch and no remote" || fail "prepare: the clone keeps other refs or a remote"
( cd "$main" && git cat-file -e "${head_}^{commit}" ) || fail "prepare: the commit past the base is missing from the main repository"
if ( cd "$c1clone" && git cat-file -e "${head_}^{commit}" ) 2>/dev/null; then
  fail "prepare: a commit past the base is still readable in the clone"
else
  pass "prepare: no commit past the base is readable in the clone"
fi
drid=$(pstate "$E1" 1 design_run)
if cmp -s "$main/docs/pipeline-run/20261011-00000c11.interview.md" "$c1clone/docs/pipeline-run/$drid.interview.md"; then
  pass "prepare: the interview copy is byte-identical"
else
  fail "prepare: the interview copy differs"
fi
dm=$(pstate "$E1" 1 design_manifest)
isha=$(shasum -a 256 "$c1clone/docs/pipeline-run/$drid.interview.md" | cut -d' ' -f1)
grep -qxF -- "- \`사전 인가\` | 인터뷰 기록=docs/pipeline-run/$drid.interview.md | sha256=$isha" "$dm" \
  && pass "prepare: the 사전 인가 row binds the copy's hash" || fail "prepare: 사전 인가 row missing or wrong"
grep -qF '"design_tier": "solo"' "$dm" && grep -qF '"entry_skill": "design"' "$dm" && ! grep -q '^- `재킥오프`' "$dm" \
  && pass "prepare: solo design plan, no 재킥오프 row" || fail "prepare: the design plan is not the solo one"
am=$(pstate "$E1" 1 audit_manifest)
grep -qF '"entry_skill": "design-audit"' "$am" && grep -qF 'anchor-kind=doc; anchor-key=docs/c1.md;' "$am" \
  && pass "prepare: the audit manifest anchors the document" || fail "prepare: audit manifest wrong"
# The check itself is the driver's, not a stub: re-run it here on every
# manifest, then take the real gate's snapshot of it.
ok=1; snap=1
for n in 1 2 3 4 5; do
  for k in design audit; do
    m=$(pstate "$E1" "$n" "${k}_manifest"); cl=$(pstate "$E1" "$n" clone)
    ( cd "$cl" && CC_ORCH_SOURCE_ONLY=1 && . "$repo_root/plugins/cc-cmds/orchestrator/run.sh" && MANIFEST="$m" && check_manifest ) >/dev/null 2>"$sc/check.err" || { ok=0; echo "check_manifest failed: $m" >&2; cat "$sc/check.err" >&2; }
    ( cd "$cl" && bash "$repo_root/plugins/cc-cmds/orchestrator/gate.sh" snapshot --manifest "$m" --fields H ) >"$sc/snap.out" 2>"$sc/snap.err" \
      && [[ -s "$sc/snap.out" ]] || { snap=0; echo "gate snapshot failed: $m" >&2; cat "$sc/snap.err" >&2; }
  done
done
(( ok == 1 )) && pass "prepare: all ten manifests pass the real check_manifest" || fail "prepare: a manifest fails check_manifest"
(( snap == 1 )) && pass "prepare: the real gate snapshot exits 0 on all ten manifests" || fail "prepare: gate snapshot fails on a manifest"
# A broken manifest is refused by the same check.
cp "$dm" "$sc/broken.plan.md"
sed 's/^\*\*구속 다이제스트\*\*: .*/**구속 다이제스트**: 0000/' "$sc/broken.plan.md" > "$dm.broken"
if ( cd "$c1clone" && CC_ORCH_SOURCE_ONLY=1 && . "$repo_root/plugins/cc-cmds/orchestrator/run.sh" && MANIFEST="$dm.broken" && check_manifest ) >/dev/null 2>&1; then
  fail "prepare: check_manifest accepted a wrong binding digest (the check is not biting)"
else
  pass "prepare: check_manifest refuses a wrong binding digest"
fi
rm -f "$dm.broken"

# What a stage of these runs can read: every clone a random name under the work
# root, and no forbidden word or arm name in a clone path or in what the runner
# wrote into the runs.
wr=$(cd "$tmp/sc-dry/xdg/cc-cmds/work" && pwd -P)
ok=1; seen=""
for n in 1 2 3 4 5; do
  cl=$(pstate "$E1" "$n" clone); doc=$(pstate "$E1" "$n" doc)
  [[ "$cl" =~ ^${wr}/[0-9a-f]{12}$ ]] || { ok=0; echo "pair $n: clone $cl is not a random name under $wr" >&2; }
  case "$seen" in *"$cl"*) ok=0; echo "pair $n: clone $cl used twice" >&2 ;; esac
  seen="${seen}${cl}
"
  got=$(hits "$cl" "$FORBIDDEN $ARMS")
  [[ -z "$got" ]] || { ok=0; echo "pair $n: clone path carries${got}" >&2; }
  got=$(hits "$(cd "$cl" && git for-each-ref --format='%(refname)')" "$FORBIDDEN $ARMS")
  [[ -z "$got" ]] || { ok=0; echo "pair $n: a branch name carries${got}" >&2; }
  for k in design audit; do
    m=$(pstate "$E1" "$n" "${k}_manifest")
    got=$(hits "$(run_surface "$m" "$cl/docs/pipeline-grant/$(pstate "$E1" "$n" "${k}_run").md" "$doc")" "$FORBIDDEN $ARMS")
    [[ -z "$got" ]] || { ok=0; echo "pair $n $k: the run's texts carry${got}" >&2; }
  done
done
(( ok == 1 )) && pass "surface: every clone is a distinct random name under the work root, and no clone path, branch or run text carries a forbidden word or arm name" \
  || fail "surface: a clone path or a run text exposes the harness"

# A work root whose path carries a forbidden word is refused before any act.
scenario surface
export SOLO_EXP_WORK_ROOT="$sc/experiment-work"
xr run --exp-id 20261017-000000d3 --budget-usd 1000
unset SOLO_EXP_WORK_ROOT
if [[ "$rc" == "1" && "$(acts)" == "0" && "$(calls)" == "0" ]] && grep -qF "surface check: 'experiment' in " "$sc/out"; then
  pass "surface: a work root that carries 'experiment' → exit 1 naming the word, no gate act and no CLI call"
else
  fail "surface: the forbidden work root gave exit $rc with $(acts) acts"; cat "$sc/out" >&2
fi

# ---- candidate shortage ----------------------------------------------------

scenario short
short="$tmp/short"
cp -R "$main" "$short"
rm -f "$short/docs/design-audit/docs-c5.md" "$short/docs/design-audit/docs-c6.md"
rm -rf "$short/docs/solo-audit-experiment"
rc=0; bash "$exp_sh" --repo "$short" run --exp-id 20261017-000000e1 --budget-usd 1000 >/dev/null 2>&1 || rc=$?
rep="$short/docs/solo-audit-experiment/20261017-000000e1/report.md"
if [[ "$rc" == "0" && "$(tail -n 1 "$rep" 2>/dev/null)" == "# verdict: 판정 불가" ]] && grep -qF '후보 부족' "$rep" && [[ "$(acts)" == "0" ]]; then
  pass "selection: four candidates → 판정 불가 (후보 부족), exit 0, nothing started"
else
  fail "selection: shortage gave exit $rc"
fi

# ---- the full chain ---------------------------------------------------------

scenario full
EF=20261017-000000f1
xr run --exp-id "$EF" --budget-usd 1000
EXPF="$main/docs/solo-audit-experiment/$EF"
if [[ "$rc" == "0" && "$(verdict "$EF")" == "# verdict: 판정 불가" ]]; then
  pass "full: a blank judgment does not stop the call — exit 0 with a 판정 불가 verdict"
else
  fail "full: first call gave exit $rc / $(verdict "$EF")"; cat "$sc/out" >&2
fi
[[ "$(acts)" == "20" ]] && pass "full: the seat called router-shift until done (2 calls × 10 runs)" || fail "full: $(acts) act calls"
grep -q -- '--kind router-shift --target work --cutpoint 커밋 --surface 워크트리쓰기 --snapshot-digest stub-h -- 상한 -p /cc-cmds:autopilot-router-shift ' "$STUB_GATE_LOG" \
  && pass "full: router-shift in the seat's call form" || fail "full: act argv differs from the seat's form"
[[ "$(calls)" == "10" ]] && pass "full: one classification call per report" || fail "full: $(calls) CLI calls"
grep -qE '^call .*--output-format json --strict-mcp-config --tools  --no-session-persistence --max-budget-usd 3$' "$STUB_CLI_LOG" \
  && pass "full: the classification call carries --no-session-persistence and --max-budget-usd 3" || fail "full: CLI flags $(head -n 1 "$STUB_CLI_LOG")"
[[ "$(grep -c '^call --model opus ' "$STUB_CLI_LOG" || true)" == "10" ]] \
  && pass "full: every classification call pins its model with --model opus" || fail "full: CLI flags $(head -n 1 "$STUB_CLI_LOG")"
[[ ! -e "$EXPF/classify/leak.tsv" ]] && ! grep -qF 'carries arm words' "$sc/out" \
  && pass "full: reports without an arm word leave no leak.tsv" || fail "full: a leak row without an arm word"
if [[ -s "$STUB_ENV_LOG" ]] && grep -qx 'STUB_GATE_LOG' "$STUB_ENV_LOG" && ! grep -q '^SOLO_EXP_' "$STUB_ENV_LOG"; then
  pass "surface: no SOLO_EXP_* variable reaches the gate or the classification CLI"
else
  fail "surface: $(grep -c '^SOLO_EXP_' "$STUB_ENV_LOG" || true) SOLO_EXP_* name(s) reached a child"
fi
rv="$EXPF/classify/review.tsv"
[[ "$(awk -F'\t' 'NR > 1' "$rv" | wc -l | tr -d ' ')" == "1" ]] && awk -F'\t' 'NR == 2 && $2 == "D2" && $5 == "" { f = 1 } END { exit !f }' "$rv" \
  && pass "full: the ambiguous defect lands in review.tsv with a blank judgment" || fail "full: review.tsv wrong"
grep -qF "1 ambiguous defect(s) have a blank 사람 판정 (골격급 or 비골격) in $rv" "$sc/out" \
  && grep -qF '`review.tsv` 를 채우고 같은 명령을 다시 부르면 새 과금 없이 다시 판정한다' "$sc/out" \
  && pass "full: prints the blank count and that filling review.tsv judges again without billing" || { fail "full: no blank-count guidance"; cat "$sc/out" >&2; }
p1="$EXPF/pairs/1/pair.tsv"
[[ "$(awk -F'\t' '$1 == "team_unique" { print $2 }' "$p1")" == "2" ]] && pass "collect: reads the fence, not the prose decoy" || fail "collect: team_unique of pair 1 is not 2"
[[ "$(awk -F'\t' '$1 == "solo_plugin" { print $2 }' "$p1")" == "9.9.9@0123456789ab" ]] && pass "collect: records the audit run's plugin pin" || fail "collect: solo plugin pin missing"
in1=$(sed -n 's/^\*\*고유 결함 수\*\*: //p' "$EXPF/classify/$(awk -F'\t' '$1 == "team_label" { print $2 }' "$p1").json" 2>/dev/null || true)
[[ -z "$in1" ]] && pass "classify: stores the structured output only" || fail "classify: result file carries report text"
# Fill the judgment and call again: resumes to the verdict, no new run, no new call.
awk -F'\t' 'BEGIN { OFS = "\t" } NR > 1 && $5 == "" { $5 = "비골격" } { print }' "$rv" > "$rv.t" && mv "$rv.t" "$rv"
xr run --exp-id "$EF" --budget-usd 1000
if [[ "$rc" == "0" && "$(tail -n 1 "$EXPF/report.md")" == "# verdict: ≈" ]]; then
  pass "full: after the judgment, the same command reaches the verdict ≈"
else
  fail "full: second call gave exit $rc / $(tail -n 1 "$EXPF/report.md" 2>/dev/null)"; cat "$sc/out" >&2
fi
[[ "$(acts)" == "20" && "$(calls)" == "10" ]] && pass "full: the resumed call starts nothing again" || fail "full: resume re-ran $(acts) acts / $(calls) calls"
xp status --exp-id "$EF" > "$sc/status" 2>&1 || true
grep -qF 'pair 5: 수집 완료' "$sc/status" && grep -qF '# verdict: ≈' "$sc/status" && grep -qF 'spent usd: 22.5000' "$sc/status" \
  && pass "status: pair states, spent amount and verdict" || { fail "status output"; cat "$sc/status" >&2; }

# ---- the cost guard ---------------------------------------------------------

scenario budget
xr run --exp-id 20261017-000000b1 --budget-usd 100
case "$(ptsv 20261017-000000b1 1 invalid_reason)" in
  "예산 상한 — budget guard — spent 0.0000 + reserve 150 > budget 100; not starting the design run of pair 1") bud1=1 ;;
  *) bud1=0 ;;
esac
[[ "$rc" == "4" && "$(acts)" == "0" && "$bud1" == "1" && "$(verdict 20261017-000000b1)" == "# verdict: 판정 불가" ]] \
  && pass "budget: 0 + 150 > 100 → every slot 예산 상한, a 판정 불가 verdict, exit 4, no run" \
  || { fail "budget: gave exit $rc with $(acts) acts, pair 1 '$(ptsv 20261017-000000b1 1 invalid_reason)'"; cat "$sc/out" >&2; }
scenario budget2
EB=20261017-000000b2
xr run --exp-id "$EB" --budget-usd 153
nm=$(sed -n 's/.*--manifest \([^ ]*\) .*/\1/p' "$STUB_GATE_LOG" | sort -u | wc -l | tr -d ' ')
[[ "$rc" == "4" && "$nm" == "2" && -f "$main/docs/solo-audit-experiment/$EB/report.md" ]] \
  && pass "budget: spent 4.5 + 150 > 153 closes before the third run and writes the verdict" || fail "budget: gave exit $rc after $nm runs"
[[ "$(ptsv "$EB" 1 status)" == "유효" ]] && case "$(ptsv "$EB" 2 invalid_reason)$(ptsv "$EB" 5 invalid_reason)" in
  "예산 상한 — budget guard — "*"예산 상한 — budget guard — "*) true ;; *) false ;; esac \
  && pass "budget: the finished slot stays valid, the slots not finished are 예산 상한" || fail "budget: slot states after the close are wrong"
xr run --exp-id "$EB" --budget-usd 1000
[[ "$rc" == "0" && "$(acts)" == "20" && "$(ptsv "$EB" 2 status)" == "유효" && "$(ptsv "$EB" 5 status)" == "유효" && -z "$(pstate "$EB" 2 budget_stop)" ]] \
  && case "$(verdict "$EB")" in "# verdict: "*) true ;; *) false ;; esac \
  && pass "budget: a larger budget restores the closed slots and carries them on to a verdict" \
  || { fail "budget: resume after the close gave exit $rc with $(acts) acts"; cat "$sc/out" >&2; }
# An opened run that stopped is resumed only while spent is below the budget.
scenario budget3
export STUB_GATE_MODE=failopen STUB_RUN_COST=200
xr run --exp-id 20261017-000000b3 --budget-usd 1000
unset STUB_GATE_MODE
[[ "$rc" == "1" && "$(acts)" == "1" ]] || fail "budget: the opened run's first call gave exit $rc with $(acts) acts"
xr run --exp-id 20261017-000000b3 --budget-usd 200
[[ "$rc" == "4" && "$(acts)" == "1" ]] && pass "budget: spent 200 ≥ 200 → exit 4 before resuming an opened run" || fail "budget: resume gave exit $rc with $(acts) acts"
xr run --exp-id 20261017-000000b3 --budget-usd 201
[[ "$rc" == "4" && "$(acts)" == "3" ]] && pass "budget: spent 200 < 201 resumes the opened run, then stops before the next" || fail "budget: resume under budget gave exit $rc with $(acts) acts"
unset STUB_RUN_COST

# ---- the seat loop's stops --------------------------------------------------
#
# Nothing waits on a person: a stop makes the pair invalid, and its slot runs
# again on the next reserve. Only slot 2 has one (c3), so a stop on every run
# uses up all five slots after six design runs.

scenario wait
export STUB_GATE_MODE=wait
xr run --exp-id 20261017-000000a1 --budget-usd 1000
[[ "$rc" == "0" && "$(ptsv 20261017-000000a1 1 invalid_reason)" == "승인 대기 — 예비 소진" && "$(acts)" == "6" && "$(verdict 20261017-000000a1)" == "# verdict: 판정 불가" ]] \
  && pass "seat: gate exit 5 → 승인 대기 invalid, reserves used up, 판정 불가 with exit 0" || { fail "seat: exit 5 gave exit $rc with $(acts) acts"; cat "$sc/out" >&2; }
scenario failgate
export STUB_GATE_MODE=fail
xr run --exp-id 20261017-000000a2 --budget-usd 1000
[[ "$rc" == "1" && "$(pstate 20261017-000000a2 1 status)" == "실패" ]] && pass "seat: other gate exit → pair 실패, exit 1" || fail "seat: exit 7 gave exit $rc"
# A shift that handed off with 승인 or 중단 and left nothing to answer makes
# the pair invalid: the seat sends no 대기 after it.
for h in 승인 중단; do
  scenario "handoff-$h"
  export STUB_GATE_MODE=handoff STUB_HANDOFF="$h"
  xr run --exp-id 20261017-000000a4 --budget-usd 1000
  if [[ "$h" == "승인" ]]; then want="승인 대기 — 예비 소진"; else want="중단 — 답할 중단 기록이 없다 — 예비 소진"; fi
  [[ "$rc" == "0" && "$(ptsv 20261017-000000a4 1 invalid_reason)" == "$want" && "$(acts)" == "6" ]] && ! grep -q -- ' -- 대기 ' "$STUB_GATE_LOG" \
    && pass "seat: a ${h} handoff → pair invalid (${want}), exit 0, no 대기 call" || fail "seat: ${h} handoff gave exit $rc with $(acts) acts, '$(ptsv 20261017-000000a4 1 invalid_reason)'"
done

# A 중단 handoff whose halt record carries a recommendation is answered by the
# seat, which then relaunches with 중단 and carries the run on.
scenario halt-rec
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=rec
xr run --exp-id 20261017-000000a5 --budget-usd 1000
ha=$(answers)
first_ha=$(grep -n -- '--kind halt-answer' "$STUB_GATE_LOG" | sed -n '1p' | cut -d: -f1)
after=$(sed -n "$((first_ha + 1))p" "$STUB_GATE_LOG")
# Every run finishes, so the call goes on to classification and ends on its
# ambiguous defect, as the full scenario's first call does.
[[ "$rc" == "0" && "$ha" == "10" ]] && grep -q 'ambiguous defect(s) have a blank' "$sc/out" \
  && pass "seat: a recommended halt is answered on every run and the experiment reaches classification" || { fail "seat: recommended halt gave exit $rc with $ha answers"; cat "$sc/out" >&2; }
first_ha_line=$(grep -- '--kind halt-answer' "$STUB_GATE_LOG" | sed -n '1p' || true)
case "$first_ha_line" in
  *'답한 주체=좌석 근거=중단 기록의 추천을 받았다 — 근거 종류 인터뷰 기록,상시 지침 첨부='*)
    pass "seat: the answer is a seat answer naming the grounds' kinds" ;;
  *) fail "seat: the answer argv is $first_ha_line" ;;
esac
[[ "$after" == *"--kind router-shift"*" -- 중단 -p "* ]] \
  && pass "seat: after the answer the seat relaunches with 중단" || fail "seat: the call after the answer is $after"
ans=$(ls "$sc"/xdg/cc-cmds/run/*/halt/D1#1.answer.md 2>/dev/null | sed -n '1p')
[[ -n "$ans" ]] && grep -q '^- 인터뷰 기록:첫째로 한다$' "$ans" && grep -q '^되돌리는 법: ' "$ans" \
  && pass "seat: the attachment carries each ground and how to take the answer back" || fail "seat: the attachment is missing or incomplete"

# The fixed policy answers a record with no recommendation as `사람`, saying
# in its grounds and attachment that it is the experiment's policy.
scenario policy
EP=20261017-000000a9
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=policy
xr run --exp-id "$EP" --budget-usd 1000
pha=$(grep -- '--kind halt-answer' "$STUB_GATE_LOG" | awk 'NR == 1')
case "$pha" in
  *"--segment A1 "*"선택지=record in the unresolved-issues section 답한 주체=사람 근거=고정 정책 — "*"; 사람이 이 기록을 읽고 답한 것이 아니다 첨부="*"/halt/A1#1.answer.md") pok=1 ;;
  *) pok=0 ;;
esac
[[ "$rc" == "0" && "$(answers)" == "5" && "$pok" == "1" ]] \
  && pass "policy: every audit run's CFI-3b halt is answered by the policy label as 사람 with the policy's grounds" || { fail "policy: exit $rc, $(answers) answers, first '$pha'"; cat "$sc/out" >&2; }
pans=$(ls "$sc"/xdg/cc-cmds/run/*/halt/A1#1.answer.md 2>/dev/null | awk 'NR == 1')
[[ -n "$pans" ]] && grep -qxF -- '- 스킬: design-audit-unattended' "$pans" && grep -qxF -- '- 스텝: Step 6 합성 질문(CFI-3b)' "$pans" \
  && grep -qxF -- '- 라벨: record in the unresolved-issues section' "$pans" && grep -q '^- 이유: ' "$pans" && grep -q '^되돌리는 법: ' "$pans" \
  && pass "policy: the attachment quotes the policy row and how to take the answer back" || fail "policy: the attachment is missing or incomplete"
okp=1; for n in 1 2 3 4 5; do [[ "$(ptsv "$EP" "$n" status)" == "유효" ]] || okp=0; done
(( okp == 1 )) && case "$(verdict "$EP")" in "# verdict: "*) true ;; *) false ;; esac \
  && pass "policy: all five pairs valid and a verdict line written" || fail "policy: pairs or verdict wrong"
scenario ladder
export STUB_GATE_MODE=handoff STUB_HANDOFF=중단 STUB_HALT=ladder
xr run --exp-id 20261017-000000aa --budget-usd 1000
okl=1; for n in 1 2 3 4 5; do [[ "$(ptsv 20261017-000000aa "$n" status)" == "유효" ]] || okl=0; done
[[ "$rc" == "0" && "$(answers)" == "5" && "$okl" == "1" ]] && grep -q -- '--kind halt-answer.*--segment D1 .*선택지=잔여로 두고 동결 답한 주체=사람 ' "$STUB_GATE_LOG" \
  && pass "policy: every design run's ladder halt is answered with 잔여로 두고 동결 and the pairs are valid" || { fail "policy: ladder gave exit $rc with $(answers) answers"; cat "$sc/out" >&2; }

# A run the wall-clock deadline closed is not a finished run.
scenario deadline
export STUB_GATE_MODE=deadline
xr run --exp-id 20261017-000000a8 --budget-usd 1000
[[ "$rc" == "0" && "$(ptsv 20261017-000000a8 1 invalid_reason)" == "벽시계 마감으로 닫힘 — 예비 소진" ]] \
  && pass "seat: a run closed by the deadline makes the pair invalid under that reason" || fail "seat: a deadline-closed run gave exit $rc"
# The run ended while the gate held the wait, so the gate refuses the seat's
# call with 3: the done file is the outcome, not a seat failure.
scenario ended
export STUB_GATE_MODE=ended
xr run --exp-id 20261017-000000ab --budget-usd 1000
[[ "$rc" == "0" && "$(ptsv 20261017-000000ab 1 invalid_reason)" == "벽시계 마감으로 닫힘 — 예비 소진" && "$(pstate 20261017-000000ab 1 status)" != "실패" ]] \
  && pass "seat: a refused call on a run that already ended reads its done → pair invalid, exit 0" || { fail "seat: a refused call on an ended run gave exit $rc"; cat "$sc/out" >&2; }

scenario nofreeze
export STUB_NO_FREEZE=1
xr run --exp-id 20261017-000000a3 --budget-usd 1000
[[ "$rc" == "0" && "$(ptsv 20261017-000000a3 1 invalid_reason)" == "동결 문서 없음 — 예비 소진" && "$(verdict 20261017-000000a3)" == "# verdict: 판정 불가" ]] \
  && pass "seat: no 동결됨 line → pair invalid, verdict 판정 불가" || fail "seat: no-freeze gave exit $rc"
[[ "$(acts)" == "12" ]] && pass "seat: an invalid pair does not start its audit run" || fail "seat: $(acts) acts with every design invalid"

# ---- the solo side's first audit -------------------------------------------

# The audit run moved its first report to .prior and a re-audit took the plain
# name: the earlier report is the one compared.
scenario soloprior
alt="$tmp/solo-prior"; rm -rf "$alt"; cp -R "$solo_src" "$alt"
cp "$solo_src/docs-c1.md" "$alt/docs-c1.prior-0000c1c1.md"
mk_report "$alt/docs-c1.md" docs/c1.md 2026-10-17T02:00:00Z 2000 0 3 1
export STUB_SOLO_REPORTS="$alt"
xr run --exp-id 20261017-000000e5 --budget-usd 1000
export STUB_SOLO_REPORTS="$solo_src"
[[ "$(basename "$(pstate 20261017-000000e5 1 solo_report)")" == "docs-c1.prior-0000c1c1.md" ]] \
  && pass "solo audit: the earlier-frozen .prior report is the solo first audit" || fail "solo audit: solo report is '$(pstate 20261017-000000e5 1 solo_report)'"

# ---- nothing waits on a person ---------------------------------------------
#
# The passing line of this check is printed by the second file over its own
# calls; here it only fails, over the calls of this file.

no_person_wait || fail "a call waited on a person (exit 3 seen: ${saw3})"

echo
echo "test-solo-audit-experiment: ${passed} passed, ${failures} failed"
(( failures == 0 )) || exit 1
