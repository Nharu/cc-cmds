# Helpers shared by scripts/test-reader-model-pair-audit.sh,
# scripts/test-reader-model-pair-audit-part2.sh and
# scripts/test-reader-model-pair-audit-part3.sh. Sourced, never run: each suite
# sets up its own environment (work directory, variables, cleanup trap) before
# sourcing this file, and defines `repo_root`, `runner` and `tmp`. The
# functions read and set the suite's globals (`passed`, `failures`, `main`,
# `main7`, `sc`, `rc`, `saw3`).

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

TIER="plugins/cc-cmds/skills/_common/team-model-tier.md"

# claude_standin — a CLI stand-in that must never be called, first on PATH and
# in CC_CLAUDE_BIN, which the gate reads before PATH and a pipeline stage
# exports as the real CLI.
claude_standin() {
  mkdir -p "$tmp/bin"
  cat > "$tmp/bin/claude" <<EOF
#!/usr/bin/env bash
echo "claude \$*" >> "$tmp/claude.called"
exit 1
EOF
  chmod +x "$tmp/bin/claude"
  export PATH="$tmp/bin:$PATH"
  export CC_CLAUDE_BIN="$tmp/bin/claude"
}

FB='<!-- cc-design-audit-disclosure v1 begin -->'
FE='<!-- /cc-design-audit-disclosure v1 end -->'
SB='<!-- cc-design-audit-skeletal v1 begin -->'
SE='<!-- /cc-design-audit-skeletal v1 end -->'

# mk_report <file> <owner-doc> <frozen at> <unique> [<model>] [double|nofence]
mk_report() {
  local f="$1" owner="$2" at="$3" u="$4" model="${5:-opus}" shape="${6:-}" block
  block="${FB}
**동결 문서 sha256**: 0000000000000000000000000000000000000000000000000000000000000000
**동결 문서 바이트**: 2048
**동결 시각**: ${at}
**리뷰어 수**: 3
**고유 결함 수**: ${u}
**미보강 잔여 수**: 0
**라우팅 — 기각**: 0
${FE}"
  {
    echo "# 설계 감사 — ${owner}"
    echo "<!-- cc-design-audit v1; writer=design-audit; reader=design-audit; owner-doc=${owner}; origin-worktree=${main}; NOT a design doc; mechanism-local, never staged by a skill -->"
    echo
    echo "## 감사 개시"
    echo "- 대상: ${main}/${owner}"
    echo "- frozen-at: ${at}"
    echo "- reader-model: ${model}"
    echo
    if [[ "$shape" != "nofence" ]]; then
      echo "$block"
      [[ "$shape" != "double" ]] || echo "$block"
      printf '%s\n**골격급 수**: 0\n**합성 요구 골격급 수**: 0\n%s\n' "$SB" "$SE"
    fi
  } > "$f"
}

# mk_run <run id> <owner-doc> <kickoff> <base>
mk_run() {
  local rid="$1" owner="$2" ko="$3" b="$4" pr="$main/docs/pipeline-run"
  cat > "$pr/$rid.plan.md" <<EOF
# 파이프라인 런 매니페스트 — ${rid}
<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=${rid};
     anchor-kind=intent; anchor-key=x;
     owner-doc=${owner}; origin-worktree=${main};
     NOT a design doc; mechanism-local, never staged by a skill -->

## 런 정체
**킥오프 일시**: ${ko}
**런 id**: ${rid}
EOF
  cat > "$pr/$rid.md" <<EOF
# 파이프라인 런 보고서 — ${rid}
- \`run\` | 교대=0 | run-id=${rid} | 판본=${b} | prev=0
- \`stage-result\` | 교대=1 | 세그먼트=- | 스테이지=D1 | 종류=design | 종료 코드=0 | 종단 부류=정상 완료 | prev=1
EOF
}

# mk_doc <owner-doc> <tree commit> [<frozen lines>]
mk_doc() {
  mkdir -p "$(dirname "$main/$1")"
  {
    printf '# 설계 — %s\n' "$1"
    local i
    for i in $(seq 1 "${3:-1}"); do printf '**상태**: 동결됨\n'; done
    printf '**기준 트리**: %s master %s (v2.80.0)\n' "$main" "${2:0:8}"
  } > "$main/$1"
}

# build_main — the synthetic main repository under $tmp/main: commit C carries
# copies of this checkout's plugins/cc-cmds/orchestrator/, skills/ and hooks/,
# so the branch clones' own run.sh performs the real manifest check. Sets main,
# base, C, C_OPUS, other and dar.
build_main() {
  main="$tmp/main"
  mkdir -p "$main"
  (
    cd "$main"
    git init -q -b master
    git config user.email t@example.invalid; git config user.name t
    echo base > README; git add README; git commit -q -m base
  )
  base=$(cd "$main" && git rev-parse HEAD)
  mkdir -p "$main/plugins/cc-cmds"
  cp -R "$repo_root/plugins/cc-cmds/orchestrator" "$repo_root/plugins/cc-cmds/skills" "$repo_root/plugins/cc-cmds/hooks" "$main/plugins/cc-cmds/"
  ( cd "$main" && git add plugins && git commit -q -m "plugin at C" )
  C=$(cd "$main" && git rev-parse HEAD)
  # A later commit whose row is opus: a --ref there is refused.
  awk 'index($0, "| `audit-reader` |") == 1 { n = split($0, c, "|"); c[n-1] = " opus "; s = ""; for (i = 1; i < n; i++) s = s c[i] "|"; print s; next } { print }' \
    "$main/$TIER" > "$main/$TIER.new" && mv "$main/$TIER.new" "$main/$TIER"
  ( cd "$main" && git commit -q -am "row opus" )
  C_OPUS=$(cd "$main" && git rev-parse HEAD)
  ( cd "$main" && git checkout -q "$C" -- "$TIER" && git commit -q -am "row sonnet again" )
  other="ffffffffffffffffffffffffffffffffffffffff"
  mkdir -p "$main/docs/design-audit" "$main/docs/pipeline-run"

  dar="$main/docs/design-audit"
  # Candidates: unique 2 4 6 8 10 12 → ranks 0 1 3 4 5 pick c1 c2 c4 c5 c6.
  local s
  for s in 1 2 3 4 5 6; do
    mk_doc "docs/c$s.md" "$base"; mk_run "20261011-00000c${s}1" "docs/c$s.md" 2026-10-11T00:00:00Z "$base"
    mk_report "$dar/docs-c$s.md" "docs/c$s.md" 2026-10-13T00:00:00Z $((s * 2))
  done
  mk_report "$dar/docs-c1.A1-3.md" docs/c1.md 2026-10-14T00:00:00Z 7
  mk_report "$dar/docs-c1.reader-1.md" docs/c1.md 2026-10-13T00:00:00Z 40
  mk_report "$dar/docs-c1.reader-2.fanout.md" docs/c1.md 2026-10-13T00:00:00Z 40
  # Excluded, each for one reason.
  mk_doc docs/s1.md "$base"; mk_run 20261011-00000a11 docs/s1.md 2026-10-11T00:00:00Z "$base"
  mk_report "$dar/docs-s1.md" docs/s1.md 2026-10-13T00:00:00Z 3 sonnet
  mk_doc docs/nf.md "$base"; mk_run 20261011-00000a21 docs/nf.md 2026-10-11T00:00:00Z "$base"
  mk_report "$dar/docs-nf.md" docs/nf.md 2026-10-13T00:00:00Z 3 opus nofence
  mk_doc docs/db.md "$base"; mk_run 20261011-00000a31 docs/db.md 2026-10-11T00:00:00Z "$base"
  mk_report "$dar/docs-db.md" docs/db.md 2026-10-13T00:00:00Z 3 opus double
  mk_run 20261011-00000a41 docs/md.md 2026-10-11T00:00:00Z "$base"
  mk_report "$dar/docs-md.md" docs/md.md 2026-10-13T00:00:00Z 3
  mk_doc docs/fz.md "$base" 2; mk_run 20261011-00000a51 docs/fz.md 2026-10-11T00:00:00Z "$base"
  mk_report "$dar/docs-fz.md" docs/fz.md 2026-10-13T00:00:00Z 3
  mk_doc docs/nr.md "$base"
  mk_report "$dar/docs-nr.md" docs/nr.md 2026-10-13T00:00:00Z 3
  mk_doc docs/g1.md "$C"; mk_run 20261011-00000a61 docs/g1.md 2026-10-11T00:00:00Z "$base"
  mk_report "$dar/docs-g1.md" docs/g1.md 2026-10-13T00:00:00Z 3
  mk_doc docs/nb.md "$other"; mk_run 20261011-00000a71 docs/nb.md 2026-10-11T00:00:00Z "$other"
  mk_report "$dar/docs-nb.md" docs/nb.md 2026-10-13T00:00:00Z 3
  # A lead report whose slug carries `reader-`: in the population, not a copy.
  mk_doc docs/reader-x.md "$base"
  mk_report "$dar/docs-reader-x.md" docs/reader-x.md 2026-10-13T00:00:00Z 3
}

# scenario <name> — fresh state for one experiment.
scenario() {
  sc="$tmp/sc-$1"
  mkdir -p "$sc"
  export XDG_STATE_HOME="$sc/xdg" READER_EXP_STATE_ROOT="$sc/state" CLAUDE_CONFIG_DIR="$sc/cfg" STUB_STATE_ROOT="$sc/state"
}
xp() { bash "$runner" --repo "$main" "$@"; }
bstate() { awk -F'\t' -v k="$4" '$1 == k { print substr($0, length(k) + 2); exit }' "$READER_EXP_STATE_ROOT/$1/doc-$2/$3.state"; }

# ---- unattended runs through a stub gate ------------------------------------
#
# READER_EXP_GATE puts tests/fixtures/reader-model-pair-audit/gate-stub.sh in
# place of every branch gate, so `run --budget-usd` seats real manifests with
# no stage launched. A seventh candidate (unique 14) makes seven: the picks are
# ranks 0 2 3 5 6 (c1 c3 c4 c6 c7), c2 is `예비 1-1` and c5 `예비 3-1`, and
# slots 2, 4 and 5 have no reserve.

# stub_env — the copy main7 of the main repository with the seventh candidate,
# the stub gate in place, and a fresh cumulative record of the calls.
stub_env() {
  main7="$tmp/main7"
  cp -R "$main" "$main7"
  rm -rf "$main7/docs/reader-model-pair-audit"
  local main_keep="$main"
  main="$main7"
  mk_doc docs/c7.md "$base"; mk_run 20261011-00000c71 docs/c7.md 2026-10-11T00:00:00Z "$base"
  mk_report "$main7/docs/design-audit/docs-c7.md" docs/c7.md 2026-10-13T00:00:00Z 14
  main="$main_keep"
  export READER_EXP_GATE="$repo_root/tests/fixtures/reader-model-pair-audit/gate-stub.sh"
  saw3=0
  : > "$tmp/all.out"
}
# stub_sc <name> — scenario plus a fresh stub gate log and no stub mode.
stub_sc() {
  scenario "$1"
  export STUB_GATE_LOG="$sc/gate.log" STUB_ENV_LOG="$sc/env.log"
  : > "$STUB_GATE_LOG"; : > "$STUB_ENV_LOG"
  unset STUB_GATE_MODE STUB_HANDOFF STUB_HALT STUB_HALT_ANSWER_RC STUB_ONLY_DOC STUB_UNIQUE STUB_RUN_COST CC_CMDS_AUTOPILOT_AUTO_RESOLVE
}
# xr <args> — one call on main7: rc, $sc/out, exit 3 remembered.
xr() {
  rc=0; bash "$runner" --repo "$main7" "$@" > "$sc/out" 2>&1 || rc=$?
  cat "$sc/out" >> "$tmp/all.out"
  [[ "$rc" != "3" ]] || saw3=1
}
x7() { printf '%s' "$main7/docs/reader-model-pair-audit/$1"; }
# dcol <exp id> <n> <column> — one column of document n's docs.tsv row.
dcol() { awk -F'\t' -v n="$2" -v c="$3" 'NR > 1 && $1 == n { print $c; exit }' "$(x7 "$1")/docs.tsv" 2>/dev/null || true; }
# att <exp id> <n> <column> — one column of slot n's first attempts.tsv line
# (1 n, 2 attempt, 3 sample, 4 owner-doc, 5 reason, 6 kept path).
att() { awk -F'\t' -v n="$2" -v c="$3" '$1 == n { print $c; exit }' "$(x7 "$1")/attempts.tsv" 2>/dev/null || true; }
verdict7() { tail -n 1 "$(x7 "$1")/report.md" 2>/dev/null || true; }
gacts() { grep -c '^act ' "$STUB_GATE_LOG" || true; }
all_valid() {
  local n
  for n in 1 2 3 4 5; do [[ "$(dcol "$1" "$n" 4)$(dcol "$1" "$n" 5)$(dcol "$1" "$n" 6)" == "유효유효유효" ]] || return 1; done
}

# nothing_billed_or_waiting — what "nothing billed and nothing waits on a
# person" checks over this suite's own calls: the claude stand-in never
# called, no exit 3, nothing left for a person. Returns non-zero when one was.
nothing_billed_or_waiting() {
  [[ ! -e "$tmp/claude.called" ]] && (( saw3 == 0 )) && ! grep -qF '사람 대기' "$tmp/all.out" \
    && ! grep -qF "'답한 주체=사람' '근거=<why>'" "$tmp/all.out"
}
