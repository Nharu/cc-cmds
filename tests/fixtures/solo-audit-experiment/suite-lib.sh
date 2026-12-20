# Helpers shared by scripts/test-solo-audit-experiment.sh and
# scripts/test-solo-audit-experiment-part2.sh. Sourced, never run: each suite
# sets up its own environment (work directory, variables, stubs, cleanup trap)
# before sourcing this file, and defines `repo_root`, `fixtures`, `exp_sh` and
# `tmp`. The functions read and set the suite's globals (`passed`, `failures`,
# `main`, `sc`, `rc`, `saw3`).

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

FB='<!-- cc-design-audit-disclosure v1 begin -->'
FE='<!-- /cc-design-audit-disclosure v1 end -->'

# mk_report <file> <owner-doc> <frozen at> <bytes> <unremedied> <total> <skeletal> [<ambiguous>]
# Rows D1..: skeletal ones, ambiguous ones, local ones, and the last one 기각.
mk_report() {
  local f="$1" owner="$2" at="$3" bytes="$4" unrem="$5" total="$6" sk="$7" amb="${8:-0}"
  local i rows="" adj=0 rej=0 rt cl
  for i in $(seq 1 "$total"); do
    if (( i == total && total >= 2 )); then rt="기각"; cl="제외"; rej=$((rej + 1))
    elif (( i <= sk )); then rt="조정 패스 적용"; cl="골격급"; adj=$((adj + 1))
    elif (( i <= sk + amb )); then rt="조정 패스 적용"; cl="애매"; adj=$((adj + 1))
    else rt="조정 패스 적용"; cl="비골격"; adj=$((adj + 1)); fi
    rows="${rows}| D${i} | ${rt} | ${cl} |
"
  done
  cat > "$f" <<EOF
# 설계 감사 — ${owner} (${total}건)
<!-- cc-design-audit v1; writer=design-audit; reader=design-audit; owner-doc=${owner}; origin-worktree=${main}; NOT a design doc; mechanism-local, never staged by a skill -->

## 감사 개시
- 대상: ${main}/${owner}
- frozen-at: ${at}
**고유 결함 수**: 99

## 결정론적 검사
- 앵커 검사 통과

## 고유 결함
| id | 라우팅 | 분류 단서 |
| --- | --- | --- |
${rows}
${FB}
**동결 문서 sha256**: 0000000000000000000000000000000000000000000000000000000000000000
**동결 문서 바이트**: ${bytes}
**동결 시각**: ${at}
**리뷰어 수**: 4
**원시 발견 수**: $((total * 2))
**고유 결함 수**: ${total}
**미보강 잔여 수**: ${unrem}
**라우팅 — 조정 패스 적용**: ${adj}
**라우팅 — 미해결 이슈**: 0
**라우팅 — implement 사전 게이트**: 0
**라우팅 — design-conformance**: 0
**라우팅 — 기각**: ${rej}
**하류 흡수 가정**: 없음
**조정 패스 시작**: ${at}
**조정 패스 종료**: ${at}
${FE}
EOF
}

# mk_run <run id> <owner-doc> <kickoff> <tier> <scope> <base> [hash-mismatch]
mk_run() {
  local rid="$1" owner="$2" ko="$3" tier="$4" scope="$5" b="$6" bad="${7:-}"
  local pr="$main/docs/pipeline-run" ip="docs/pipeline-run/$1.interview.md" sha
  {
    echo "# 인터뷰 기록 — $rid"
    echo "<!-- cc-run-interview v2; writer=autopilot; reader=orchestrator; run-id=$rid; NOT a design doc -->"
    echo
    echo "문 1. ${owner} 를 설계한다."
  } > "$main/$ip"
  sha=$(shasum -a 256 "$main/$ip" | cut -d' ' -f1)
  [[ -z "$bad" ]] || sha="1111111111111111111111111111111111111111111111111111111111111111"
  cat > "$pr/$rid.plan.md" <<EOF
# 파이프라인 런 매니페스트 — ${rid}
<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=${rid};
     anchor-kind=intent; anchor-key=x;
     owner-doc=${owner}; origin-worktree=${main};
     NOT a design doc; mechanism-local, never staged by a skill -->

## 런 정체
**킥오프 일시**: ${ko}
**런 id**: ${rid}

## 의도
\`\`\`text
${owner} 를 설계한다
\`\`\`

## 실행 계획
**승인 문면**: 예
\`\`\`json
{"design_tier": "${tier}", "design_scope": "${scope}"}
\`\`\`

## 인가
- \`사전 인가\` | 인터뷰 기록=${ip} | sha256=${sha}
EOF
  cat > "$pr/$rid.md" <<EOF
# 파이프라인 런 보고서 — ${rid}
- \`run\` | 교대=0 | run-id=${rid} | 판본=${b} | prev=0
- \`stage-result\` | 교대=1 | 세그먼트=- | 스테이지=D1 | 종류=design | 종료 코드=0 | 종단 부류=정상 완료 | prev=1
EOF
}

# mk_teamdoc <owner-doc> <tree commit>
mk_teamdoc() {
  printf '# 팀 설계 — %s\n**상태**: 동결됨\n**기준 트리**: %s master %s (v2.80.0)\n' "$1" "$main" "${2:0:8}" > "$main/$1"
}

# build_main — the synthetic main repository under $tmp/main and the solo
# reports the stub gate's audit run drops in. Sets main, base, head_, other,
# solo_src and dar.
build_main() {
  main="$tmp/main"
  mkdir -p "$main"
  (
    cd "$main"
    git init -q -b master
    git config user.email t@example.invalid; git config user.name t
    echo base > README; git add README; git commit -q -m base
    echo next >> README; git commit -q -am next
  )
  base=$(cd "$main" && git rev-list --max-parents=0 HEAD)
  head_=$(cd "$main" && git rev-parse HEAD)
  other="ffffffffffffffffffffffffffffffffffffffff"
  mkdir -p "$main/docs/design-audit" "$main/docs/pipeline-run"
  solo_src="$tmp/solo-reports"
  mkdir -p "$solo_src"

  dar="$main/docs/design-audit"
  # Candidates: unique 2 4 6 8 10 12 → ranks 0 1 3 4 5 pick c1 c2 c4 c5 c6.
  mk_teamdoc docs/c1.md "$base"; mk_run 20261011-00000c11 docs/c1.md 2026-10-11T00:00:00Z team-4 single "$base"
  mk_report "$dar/docs-c1.md" docs/c1.md 2026-10-12T10:00:00+09:00 2000 0 2 1
  # A re-audit of c1, frozen later: the first audit is the one kept.
  mk_report "$dar/docs-c1.A1-3.md" docs/c1.md 2026-10-14T00:00:00Z 1000 0 1 0
  # n1's first audit parked without the block; its re-audit is still not the
  # first audit and must not become a candidate.
  mk_teamdoc docs/n1.md "$base"; mk_run 20261011-00000f11 docs/n1.md 2026-10-11T00:00:00Z team-4 single "$base"
  mk_report "$dar/docs-n1.md" docs/n1.md 2026-10-12T00:00:00Z 1000 0 3 1
  awk -v b="$FB" -v e="$FE" 'index($0, b) == 1 { s = 1; next } index($0, e) == 1 { s = 0; next } !s' "$dar/docs-n1.md" > "$dar/docs-n1.md.t"
  mv "$dar/docs-n1.md.t" "$dar/docs-n1.md"
  mk_report "$dar/docs-n1.A1-3.md" docs/n1.md 2026-10-14T00:00:00Z 3000 0 3 1
  # n2's first report has neither the block nor a frozen-at line: with no time
  # to compare, its plain name still marks it as the first audit.
  mk_report "$dar/docs-n2.md" docs/n2.md 2026-10-12T00:00:00Z 1000 0 3 1
  awk -v b="$FB" -v e="$FE" 'index($0, b) == 1 { s = 1; next } index($0, e) == 1 { s = 0; next } !s && index($0, "- frozen-at: ") != 1' "$dar/docs-n2.md" > "$dar/docs-n2.md.t"
  mv "$dar/docs-n2.md.t" "$dar/docs-n2.md"
  mk_report "$dar/docs-n2.A1-3.md" docs/n2.md 2026-10-14T00:00:00Z 3000 0 3 1

  mk_teamdoc docs/c2.md "$base"
  # Three runs on c2: the latest kickoff before the freeze is the team-4 one.
  mk_run 20261011-00000c21 docs/c2.md 2026-10-11T00:00:00Z solo single "$other"
  mk_run 20261012-00000c22 docs/c2.md 2026-10-12T00:00:00Z team-4 single "$base"
  mk_run 20261014-00000c23 docs/c2.md 2026-10-14T00:00:00Z solo single "$other"
  mk_report "$dar/docs-c2.md" docs/c2.md 2026-10-13T00:00:00Z 4000 0 4 1

  local s
  for s in 3 4 5; do
    mk_teamdoc "docs/c$s.md" "$base"; mk_run "20261011-00000c${s}1" "docs/c$s.md" 2026-10-11T00:00:00Z team-2 single "$base"
  done
  # c3's first audit was moved aside to .prior-<hash> and its re-audit took the
  # plain name: the earlier freeze, not the name, makes the first audit.
  mk_report "$dar/docs-c3.prior-0000c3c3.md" docs/c3.md 2026-10-13T00:00:00Z 6000 0 6 1
  mk_report "$dar/docs-c3.md" docs/c3.md 2026-10-15T00:00:00Z 6000 0 7 1
  mk_report "$dar/docs-c4.md" docs/c4.md 2026-10-13T00:00:00Z 8000 0 8 1
  mk_report "$dar/docs-c5.md" docs/c5.md 2026-10-13T00:00:00Z 10000 0 10 1
  # Frozen 2026-10-17 08:00 +09:00 is 2026-10-16 23:00 UTC: inside the window.
  mk_teamdoc docs/c6.md "$base"; mk_run 20261011-00000c61 docs/c6.md 2026-10-11T00:00:00Z team-4 single "$base"
  mk_report "$dar/docs-c6.md" docs/c6.md 2026-10-17T08:00:00+09:00 12000 0 12 1

  # Excluded.
  mk_report "$dar/docs-w1.md" docs/w1.md 2026-10-10T08:30:00+09:00 1000 0 3 1    # 10-09 23:30 UTC
  mk_report "$dar/docs-w2.md" docs/w2.md 2026-10-17T00:30:00+00:00 1000 0 3 1    # 10-17 UTC
  mk_teamdoc docs/t1.md "$base"; mk_run 20261011-00000a11 docs/t1.md 2026-10-11T00:00:00Z solo single "$base"
  mk_report "$dar/docs-t1.md" docs/t1.md 2026-10-13T00:00:00Z 1000 0 3 1
  mk_teamdoc docs/b1.md "$base"; mk_run 20261011-00000b11 docs/b1.md 2026-10-11T00:00:00Z team-4 base "$base"
  mk_report "$dar/docs-b1.md" docs/b1.md 2026-10-13T00:00:00Z 1000 0 3 1
  mk_teamdoc docs/g1.md "$head_"; mk_run 20261011-00000d11 docs/g1.md 2026-10-11T00:00:00Z team-4 single "$base"
  mk_report "$dar/docs-g1.md" docs/g1.md 2026-10-13T00:00:00Z 1000 0 3 1
  mk_teamdoc docs/h1.md "$base"; mk_run 20261011-00000e11 docs/h1.md 2026-10-11T00:00:00Z team-4 single "$base" bad
  mk_report "$dar/docs-h1.md" docs/h1.md 2026-10-13T00:00:00Z 1000 0 3 1
  mk_report "$dar/docs-reader-c1.md" docs/c1.md 2026-10-12T00:00:00Z 1000 0 3 1

  # Solo reports the stub gate's audit run drops in. Solo densities against a
  # team density of 1.0: c1 1.0, c2 1.0, c4 1.5, c5 2.0, c6 2.0 → median 1.5 → ≈.
  # c2's solo report carries one ambiguous defect. c3, slot 2's reserve, gives
  # 1.0 too, so a slot 2 replaced by it keeps the median and has no blank.
  mk_report "$solo_src/docs-c1.md" docs/c1.md 2026-10-17T01:00:00Z 2000 0 2 1
  mk_report "$solo_src/docs-c2.md" docs/c2.md 2026-10-17T01:00:00Z 4000 0 4 1 1
  mk_report "$solo_src/docs-c3.md" docs/c3.md 2026-10-17T01:00:00Z 6000 0 6 1
  mk_report "$solo_src/docs-c4.md" docs/c4.md 2026-10-17T01:00:00Z 4000 0 6 1
  mk_report "$solo_src/docs-c5.md" docs/c5.md 2026-10-17T01:00:00Z 2000 0 4 1
  mk_report "$solo_src/docs-c6.md" docs/c6.md 2026-10-17T01:00:00Z 2000 0 4 1
}

# exp_env — the environment every experiment call runs in.
exp_env() {
  export SOLO_EXP_GATE="$fixtures/gate-stub.sh"
  export SOLO_EXP_CLAUDE_BIN="$fixtures/claude-stub.sh"
  export STUB_SOLO_REPORTS="$solo_src"
  export CC_GATE_PIN_DISABLE=1
}

# scenario <name> — fresh state for one experiment.
scenario() {
  sc="$tmp/sc-$1"
  mkdir -p "$sc"
  export XDG_STATE_HOME="$sc/xdg" SOLO_EXP_STATE_ROOT="$sc/state" CLAUDE_CONFIG_DIR="$sc/cfg"
  export STUB_GATE_LOG="$sc/gate.log" STUB_CLI_LOG="$sc/cli.log" STUB_ENV_LOG="$sc/env.log"
  : > "$STUB_GATE_LOG"; : > "$STUB_CLI_LOG"; : > "$STUB_ENV_LOG"
  unset STUB_GATE_MODE STUB_NO_FREEZE STUB_CONTAM STUB_CLI_DROP STUB_HANDOFF STUB_HALT STUB_HALT_ANSWER_RC \
    STUB_ONLY_DOC STUB_DEADLINE_PARK STUB_RUN_COST CC_CMDS_AUTOPILOT_AUTO_RESOLVE
}
# use_sc <name> — the state of an earlier scenario again, its logs kept.
use_sc() {
  sc="$tmp/sc-$1"
  export XDG_STATE_HOME="$sc/xdg" SOLO_EXP_STATE_ROOT="$sc/state" CLAUDE_CONFIG_DIR="$sc/cfg"
  export STUB_GATE_LOG="$sc/gate.log" STUB_CLI_LOG="$sc/cli.log" STUB_ENV_LOG="$sc/env.log"
  unset STUB_GATE_MODE STUB_NO_FREEZE STUB_CONTAM STUB_CLI_DROP STUB_HANDOFF STUB_HALT STUB_HALT_ANSWER_RC \
    STUB_ONLY_DOC STUB_DEADLINE_PARK STUB_RUN_COST CC_CMDS_AUTOPILOT_AUTO_RESOLVE
}
xp() { bash "$exp_sh" --repo "$main" "$@"; }

# xr <args> — one experiment call: its exit status in rc, its output in
# $sc/out and appended to $tmp/all.out; an exit 3 anywhere is remembered.
xr() {
  rc=0; xp "$@" > "$sc/out" 2>&1 || rc=$?
  cat "$sc/out" >> "$tmp/all.out"
  [[ "$rc" != "3" ]] || saw3=1
}
acts() { grep -c '^act ' "$STUB_GATE_LOG" || true; }
calls() { grep -c '^call' "$STUB_CLI_LOG" || true; }
answers() { grep -c -- '--kind halt-answer' "$STUB_GATE_LOG" || true; }
pstate() { awk -F'\t' -v k="$3" '$1 == k { print substr($0, length(k) + 2); exit }' "$SOLO_EXP_STATE_ROOT/$1/pair-$2/pair.state"; }
# ptsv <exp id> <n> <key> — one value of pairs/<n>/pair.tsv.
ptsv() { awk -F'\t' -v k="$3" '$1 == k { print substr($0, length(k) + 2); exit }' "$main/docs/solo-audit-experiment/$1/pairs/$2/pair.tsv" 2>/dev/null || true; }
# attempt <exp id> <n> <field> — one field of the slot's first attempt line
# (1 attempt, 2 sample, 3 owner-doc, 4 reason, 5 kept path).
attempt() { awk -F'\t' -v f="$3" 'NR == 1 { print $f }' "$main/docs/solo-audit-experiment/$1/pairs/$2/attempts.tsv" 2>/dev/null || true; }
verdict() { tail -n 1 "$main/docs/solo-audit-experiment/$1/report.md" 2>/dev/null || true; }

# no_person_wait — what "nothing waits on a person" checks over this suite's
# own calls: no exit 3, no pair left 사람 대기, no halt-answer command printed
# for a person. Returns non-zero when one did.
no_person_wait() {
  (( saw3 == 0 )) && ! grep -qF '사람 대기' "$tmp/all.out" && ! grep -qF "'답한 주체=사람' '근거=<why>'" "$tmp/all.out" \
    && [[ -z "$(grep -rlF '사람 대기' "$tmp"/sc-*/state 2>/dev/null || true)" ]]
}
