---
name: review-lite
description: 2인 팀을 활용한 경량 코드 리뷰
when_to_use: 빠른 코드 리뷰가 목적이고 다관점 심층 분석이 불필요할 때 (큰 PR coverage gap, 미묘한 race condition·authn bypass 검출률 약화 가능)
disable-model-invocation: true
usage: "/cc-cmds:review-lite [<target>] [--base-sha <sha>] [--declared-files <csv>] [--expand <분야>[,<분야>]]"
options:
    - name: "<target>"
      kind: positional
      required: false
      summary: "리뷰 대상 (PR 번호/URL, 브랜치, 파일/디렉토리, 또는 생략 시 현재 브랜치 자동 감지). PR 크기 무관 — 큰 PR 은 report 의 *리뷰 범위* 섹션에 미커버 영역 명시."
    - name: "--base-sha <sha>"
      kind: flag
      default: "off (`gh pr view … baseRefName` 또는 기본 브랜치에서 base 를 스스로 유도)"
      summary: "diff 의 base 를 호출자가 지정. 넘겨받은 값은 `git merge-base --is-ancestor` 로 검증하며, 실패하면 기존 유도로 폴백하고 그 사실을 리포트 개요에 남긴다. lite 에서도 동일하다."
      parse_note: "`--base-sha` 다음 토큰을 값으로 취한다. 값이 없으면 플래그를 무시하고 기존 유도를 쓴다."
    - name: "--declared-files <csv>"
      kind: flag
      default: "off (변경 파일 집합을 diff 에서만 유도)"
      summary: "이 변경이 건드리기로 선언된 파일 집합(쉼표 구분). diff 는 무엇이 바뀌었는지만 말하므로, 선언 밖 파일을 지목할 수 있게 한다."
      parse_note: "`--declared-files` 다음 토큰을 값으로 취한다. 쉼표·공백을 포함할 수 있으므로 인용 부호로 감싸 넘긴다."
    - name: "--expand <분야>[,<분야>]"
      kind: flag
      default: "off (기술 분야만 리뷰 — 추정한 요구 지적과 문서 표현 다듬기는 등급 없이 `## 범위 밖 관찰` 절에만 남는다)"
      summary: "기본에서 빠진 리뷰 분야를 연다. 값은 `요구`와 `문서표현` 둘이며, 고정 2인 가운데 코드 품질·로직 리뷰어가 맡는다. lite 는 문서를 받는 길이 없어 기획서는 늘 없음이다 — 기획서와 대조하려면 /cc-cmds:review 를 쓴다."
      parse_note: "`--expand` 다음 토큰을 값으로 취해 쉼표로 나눈다. 두 번 주면 합집합이고, 모르는 값은 경고 한 줄과 함께 버리며, 남은 값이 없으면 플래그를 주지 않은 것과 같다. 이 토큰과 값은 대상 뒤 여분 토큰 판정 전에 인자열에서 제거된다."
---

Conduct a lightweight code review using a fixed 2-member sonnet agent team for the given task.
All team discussions and inter-agent communication should be in English to optimize token usage.
User-facing communication and saved documentation should be in Korean.

This skill is the lightweight sibling of `review`. It trades depth for predictable token cost: a fixed 2-member sonnet team (Security reviewer + Code-quality/Logic reviewer) replaces the dynamic risk-indicator-driven composition, the discussion runs a single round + one cross-validation round (no follow-ups), the Explore subagent is skipped (the lead explores directly with `grep` + `Read`), and the second-positional `<directive>` argument is dropped. Use `review` when subtle invariants — concurrency, authn bypass — or large-PR depth-driven scope splitting matter more than speed.

## Input

> _Consistency Note: README의 user-facing 요약은 frontmatter `options[]`에서 자동 생성됨. 본 섹션은 runtime-agent 작동 규약이며, 변경 시 frontmatter도 함께 갱신._

`$ARGUMENTS` can be: a PR URL (`https://github.com/.../pull/N`), a PR number, a branch name, a file/directory path, or empty (auto-detect from current branch). The base `review` skill's second positional `<directive>` is **not supported** in lite — see Step 1a for the dropped-token warning.

## Workflow

### Step 0: Tool Loading

Load deferred tools via ToolSearch before any other step (`Agent` is built-in — do not load it):
- `ToolSearch("select:AskUserQuestion,mcp__cc-cmds__question_form")` — MUST load before Step 1 (the form's schema missing from the result means the form is unavailable)
- `ToolSearch("select:SendMessage")`
- `ToolSearch("select:TaskStop")`

**Before calling AskUserQuestion, Read `${CLAUDE_SKILL_DIR}/../_common/askuserquestion.md`.** Apply the hard constraints from that file to every AskUserQuestion call in this skill.

**Read `${CLAUDE_SKILL_DIR}/../_common/agent-team-protocol.md` here, not at Step 4.** It carries the spawn / ledger / dispatch+convergence / escalation contract and the task-assignment header. Reading the dispatch contract in the same place as the tools it governs is the placement the sibling skills take. This moves where the file is read and nothing else — lite's deliberate carve-out from the protocol's `### Round budget` stays stated at Step 4, where it binds and where its number belongs.

---

### Step 1: PR Detection & Scope Confirmation (Korean)

#### Pre-validation: gh CLI status check

When `$ARGUMENTS` is not a file path, verify gh CLI before auto-detect:
1. `command -v gh` — if not installed, install gh and ask user to run `gh auth login`
2. `gh auth status` — if not authenticated, ask user to run `gh auth login`
3. `gh api repos/{owner}/{repo}` — if no access, ask user to switch to the correct account

Proceed to 1a after pre-validation passes.

#### 1a: Input parsing & target detection

Parse `$ARGUMENTS`:

- **PR URL** (`https://github.com/.../pull/N`) → extract PR number → `gh pr view {number}`
- **Number** → treat as PR number → `gh pr view {number}`
- **Branch name pattern** → `gh pr list --head {branch} --json number,title --jq '.[0]'`
- **File path** → scoped file review (inform user: "파일 경로 기반 리뷰입니다. PR 기반 리뷰 시 추가 컨텍스트(PR 댓글, CI 상태 등)를 활용할 수 있습니다.")
- **`--base-sha <sha>` and `--declared-files <csv>`** → scope hints from a caller that already knows both. Each takes the **next token** as its value, and both the flag and its value are removed from the argument string before the remainder is judged below. `--base-sha` names the commit the change branched from — verified in 1b, never trusted. `--declared-files` is the comma-separated set the change was supposed to touch; quote it. A flag whose value is missing is dropped along with the flag rather than consuming the following token.
- **`--expand <분야>[,<분야>]`** → opens fields the default leaves closed (item 14's Field scope of `../review/references/01-reviewer-context-package.md`). It takes the **next token** as its value, and both the flag and its value are removed from the argument string before the remainder is judged below — otherwise the value would be read as an extra token after the target and draw the directive warning. Split the value on commas; the known values are `요구` and `문서표현`. Given twice, the open fields are the union. An unknown value is discarded with one Korean warning naming it; when nothing is left, it is as if the flag were not given. A flag whose value is missing is dropped along with the flag, without consuming the next token. The directive is still discarded as below; only this flag opens a field.
- **Any other token beginning with `--`** → not a directive and not silently absorbed. Emit one Korean warning naming the token and discard it, the same disposition the bullet below takes. The two bullets differ only in what they name: this one exists because an unrecognized flag reaching the discard path as prose would be reported as a rejected *directive*, which sends the reader looking for a directive nobody wrote.
- **Mixed input with extra tokens after the target** (e.g., "PR #42 보안 중심으로"): extract the target only. Emit one Korean warning and discard the remainder: *"리뷰 지시문은 review-lite에서 지원하지 않아 무시합니다. 가중치 분석이 필요하면 /cc-cmds:review 를 사용하세요."* Do NOT propagate the directive to team composition, context package, or the report.
- **Ambiguous input** → clarify with AskUserQuestion

When `$ARGUMENTS` is empty, run auto-detect chain:

1. `gh pr view --json number,title,url,state,isDraft,baseRefName,additions,deletions,changedFiles` → success: PR review
2. Failure: `gh repo view --json defaultBranchRef --jq '.defaultBranchRef.name'` → `git diff {DEFAULT_BRANCH}...HEAD --stat` → if diff exists: local diff review
3. No diff: AskUserQuestion to request review target

**If target is a non-PR (local diff or file path)**, Read `${CLAUDE_SKILL_DIR}/../review/references/03-non-pr-mode.md` to apply adaptations to Steps 2-5 (context package items 2/5, document header, checklist focus).

#### 1b: Context collection

**For PR targets:**

```bash
# Repository slug (used in subsequent gh api calls)
REPO=$(gh repo view --json nameWithOwner --jq '.nameWithOwner')

# PR metadata (latestReviews = current state snapshot per reviewer; full history via gh api .../reviews below)
gh pr view $PR_NUMBER --json number,title,body,state,isDraft,labels,milestone,\
  assignees,reviewRequests,latestReviews,headRefName,baseRefName,url,createdAt,\
  additions,deletions,changedFiles

# Changed files with per-file statistics (path, additions, deletions; '.[] | .path' for path-only)
gh pr view $PR_NUMBER --json files --jq '[.files[] | {path,additions,deletions}]'

# Full diff
gh pr diff $PR_NUMBER

# Existing inline review comments
gh api --paginate "repos/$REPO/pulls/$PR_NUMBER/comments" | \
  jq '[.[] | {author: .user.login, file: .path, line: .line, body: .body, \
  created_at: .created_at, resolved: (.resolved // false)}]' | \
  jq -s 'add'

# Review decisions
gh api --paginate "repos/$REPO/pulls/$PR_NUMBER/reviews" | \
  jq '[.[] | {author: .user.login, state: .state, body: .body, \
  submitted_at: .submitted_at}]' | \
  jq -s 'add'

# General PR comments
gh pr view $PR_NUMBER --json comments \
  --jq '[.comments[] | {author: .author.login, body: .body, createdAt: .createdAt}]'

# CI check status
gh pr checks $PR_NUMBER --json name,state,bucket 2>/dev/null || echo "[]"
```

**For local diff targets:**

```bash
git diff {DEFAULT_BRANCH}...HEAD        # full diff
git log {DEFAULT_BRANCH}..HEAD --oneline  # commit history
```

**A supplied `--base-sha` is verified, never trusted — and lite is no different.** Run `git merge-base --is-ancestor <supplied base> <target head>`. `<target head>` is this review's target named explicitly — the branch, or the PR's head — and never the bare `HEAD` of whatever directory the command runs in; binding to the ambient head makes the guard depend on the caller's working directory, which is the same class of failure the flag exists to close. The substitution replaces the base derivation only; a PR target still collects its metadata and comments as before. On success take the diff against that base in either mode:


**On failure fall back** to the derivation this step already has — `gh pr view … baseRefName` for a PR, `{DEFAULT_BRANCH}` for a local diff — and record one line in the report overview naming the rejected value and the base actually used. A base that is not an ancestor of `<target head>` produces a diff of a tree nobody wrote, and the report reads exactly as it would have, so nothing else surfaces the mistake. This costs one command and lite does not economize on it: the saving would be a review of the wrong change.

#### 1c: Scope confirmation

**A supplied `--declared-files` is compared against what actually changed.** List the changed paths for the diff just resolved and set them against the declared set. Name in the report's overview any changed path that is **outside** the declaration, and any declared path with **no** change. Neither is an error and neither narrows the review — the whole diff is reviewed either way — but the two lists are the only place the run says whether the change that landed is the change that was declared. Git can say which files moved; only the declaration says which ones were meant to. With no flag, skip this and say nothing.

Present to user (in Korean):
- Review target type (PR / local diff / user-specified)
- PR title/number/URL (if PR)
- Change statistics (file count, additions, deletions)
- Key changed files/modules
- Existing PR review comment summary (if any)
- CI status (highlight failed checks if any)

**No large-PR gate**: PR size is not a lite-savings axis. Proceed regardless of size; the Step 5 *리뷰 범위* section will explicitly disclose any context-window-driven coverage gap. Proceed after user confirmation.

#### 1d: Edge case handling

| Case | Handling |
|------|----------|
| Draft PR | Proceed with review, mark draft status in report header |
| Closed/Merged PR | AskUserQuestion to confirm whether to continue |
| Multiple PRs on same branch | List all, let user choose |
| Fork PR | `gh pr view` handles normally |
| No GitHub remote | Skip all gh commands, switch to local diff mode |
| gh CLI not installed | Install gh, then ask user to run `gh auth login`. gh is required |
| gh auth failure | Ask user to run `gh auth login`. Retry after authentication |

---

### Step 2: Codebase Exploration (lead-direct)

The `Explore` subagent is not used in lite — the lead explores directly with `grep` + `Read`.

Explore based on the changed file list:
- Related modules and dependencies (callers, importers) — `grep -r` from project root, scoped to changed files' siblings.
- Related test files — `grep -r` for the changed module names + project test directory conventions.
- Existing patterns and conventions in the affected area — `Read` representative neighbours.
- Architectural context — `Read` top-level structure files (e.g., index/router/manifest).

This exploration output is the key input for Step 3 reviewer context packages.

**Read each source file once** — the per-stage read cache in `## Constraints` binds here, and it binds hardest here: lite's lead explores directly rather than through an `Explore` subagent, so every re-read of an unchanged file is spent out of the lead's own context.

---

### Step 3: Team Composition Announcement (Korean)

**No proposal cycle.** The team composition is fixed and announced to the user with a single Y/N gate.

Announcement template (Korean):

```
**리뷰 팀 구성** (review-lite 고정 2인):
- 리뷰 분야: 기술(기본)
- 기획서: 없음

| 역할 | 모델 | 담당 범위 |
|------|------|-----------|
| 보안 전담 리뷰어 | sonnet | 위협 모델, 인증·인가, 입력 검증, 시크릿/크레덴셜, 암호 사용, 세션·토큰 처리, 의존성 취약점 |
| 코드 품질·로직 리뷰어 | sonnet | 로직 정확성, API 계약, 가독성·유지보수성, 테스트, 성능 |

이 구성으로 진행할까요?
```

The `리뷰 분야` line is `기술(기본)`, or `기술 + ` followed by the fields `--expand` opened in the order 「요구, 문서표현」. The `기획서` line is always `없음`: lite has no way to take a document, and a review against a spec is `/cc-cmds:review`'s, as the directive warning in Step 1a already says. **An open field adds no seat.** Both `요구` and `문서표현` join the `담당 범위` of the 코드 품질·로직 리뷰어, and each reviewer's context package carries the field line item 14's Field scope asks for.

Branch on user response:
- **Approve** → proceed to Step 4 (spawn the team)
- **Reject/abort** → end review

The split is structural (path-agnostic): the security reviewer covers any security-sensitive change regardless of file path or keyword pattern. There is no path-regex gate — `crypto/`, `signing/`, `jwt-validator.ts`, `csrf.ts`, `rate-limit/` etc. are all caught structurally by the dedicated security reviewer. There is also no `Scope Coordinator` role; the 2-member team self-divides scope, and any uncovered area is explicitly disclosed in the Step 5 report.

**Review slug** (names the review-report doc + keys the ledger; it is no longer a harness team name):
- PR review: `review-lite-pr{NUMBER}` (e.g., `review-lite-pr42`)
- Local diff: `review-lite-{branch-name}` (e.g., `review-lite-feat-auth`)
- File path: `review-lite-{short-slug}` (e.g., `review-lite-auth-module`)

---

### Step 4: Parallel Review (English, team internal)

The spawn / ledger / dispatch+convergence / escalation contract and the task-assignment header come from `${CLAUDE_SKILL_DIR}/../_common/agent-team-protocol.md`, **read in Step 0**. Reviewers are **nameless background tasks** (`Agent` with `subagent_type:"claude"`, `run_in_background:true`, **no `name`**), one fresh dispatch per `(role, round/phase)` key and resumed by `agentId` only inside that key, self-terminating on return — each reviewer's result is delivered by its **witness file**, and the return text is only an early-wake hint (see the protocol's witness contract and `witness_present` completion predicate). There is no `TeamCreate`/named-teammate/DM machinery.

**Before building each reviewer's context package, Read `${CLAUDE_SKILL_DIR}/../review/references/01-reviewer-context-package.md`** for the 17-item package contents, role-specific checklists, review protocol rounds, and review-specific facilitator additions.

- **Early-stub the review-report doc** at spawn time (the report doc does not exist until Step 5, so pre-create the stub so the ledger has a home — no TMPDIR fallback). Write `docs/reviews/{slug}.md` (the Step 3 review slug) as: an H1 title, then a `<!-- cc-design-ledger v3 … -->` HTML-comment block (after the H1, before the first `##`). Entry schema — the column list, the `state` domain, the per-row transient set and its terminal-strip rule (including the `epoch` exemption) — is defined once in `_common/agent-team-protocol.md`'s Role↔agentId ledger v3 and is not restated here. `scratchDir` = the reviewer's out-of-tree witness dir, recorded at spawn. Before the first spawn run the protocol's `## Spawn` command — `<plugin root>/orchestrator/cc-team-witness-init.sh <the Step 3 review slug>` (no `bash` in front — see the protocol's note) — and record the **printed path, literally** (not `$WITNESS_DIR`) as each reviewer's `scratchDir`; both Step-4 review rounds are witnessed (`{role-slug}.round-N.md`, sentinel/nonce per the protocol). Follow-up is disabled, so there are no later witnessed phases. **Re-read the ledger from disk before any dispatch or resume**; if the block is missing or unparseable — **or a `state=running` row carries no `witnessNonce`, or the non-aborted rows are in partial `epoch` presence** — **fail closed via `AskUserQuestion`** (never silent-skip; the nonce-absence and partial-`epoch` conditions mirror the protocol's derive-from-ledger fail-close so a legacy pre-v3 ledger has a local safety net — uniform `epoch` absence is **not** a fail-close, it is this skill's normal single-team shape routed to the epoch-agnostic roster).
- **Spawn the fixed 2-member sonnet team** (Security reviewer + Code-quality/Logic reviewer, both pinned to model `"sonnet"`) as nameless background tasks: for each call `Agent({ subagent_type: "claude", run_in_background: true, prompt: <self-contained assignment> })`. Embed the **task-assignment header** (from the protocol) verbatim atop each spawn prompt, followed by the reviewer's self-contained context package (a task does not share the lead's conversation). Record each returned `agentId` in the ledger immediately (`state=running`, round 1). **Stamp the round-1 `witnessNonce`** on every one of its rows in the same at-spawn recording window as `agentId`/`scratchDir`, per the protocol Spawn section — no `epoch` stamp, since a single-team skill is uniform-`epoch`-absence handled by the roster's mode-(ii) epoch-agnostic path. Update the ledger on every state change.
- **Progress checkpoint — this skill opts in.** Append the protocol's checkpoint clause verbatim after the task-assignment header in every reviewer dispatch and resume prompt (`## Per-skill parameter seam` → **Parameter — progress checkpoint**), substituting the same five tokens the header substitutes, `{WITNESS_DRAFT}` among them. Reviewers write their checkpoints with the Write tool under `${scratchDir}/partial/`; the lead reads no checkpoint in a live run.
- **Re-entry notes — this skill opts in.** Append the protocol's re-entry notes clause (`## Per-skill parameter seam` → **Parameter — re-entry notes**) verbatim after the task-assignment header in every reviewer prompt:

**Re-entry notes (MUST)**: directly above your `peer-read:` lines (directly above your sentinel when you have none), put a section that starts with the heading `## Re-entry notes`, at most 20 lines and 2,000 bytes, one entry per line — `path:line — why` for a place you would open first if you came back to this work, or one command you would re-run. No findings and no verdicts in it. The next dispatch of your role reads it as the starting point of its re-exploration.

- All team-internal discussion in English.
- NO code modifications allowed. Review only.
- **The lead acts as a facilitator** driving the rounds within lite's own round cap — the deliberate carve-out recorded under **Round structure** below.

#### Round structure (fixed — round hard-cap = 2)

1. **Round 1 — Initial Review**: each reviewer independently produces findings within their scope (per the role-specific checklist from `01-reviewer-context-package.md`). A reviewer's findings are delivered by its **witness** (`{role-slug}.round-1.md`) — confirm each reviewer's round-1 witness via `witness_present`, then read the witness (never the return), before proceeding.
2. **Round 2 — Cross-Validation**: dispatch each reviewer's role afresh for round 2 (the task-assignment header + its own round-1 witness and the peer's round-1 witness, each named **by path** as Round-2 input, per `_common/agent-team-protocol.md` `## Multi-round`) for one cross-check pass (severity disagreements, missed cross-domain issues such as a security finding that also has performance implications, blind-spot disclosure). Confirm both round-2 witnesses via `witness_present` and read them. This convergence-by-witness-collection round IS the cross-validation; when both witnesses are `witness_present` and their bodies say "no further input" the team has converged.

**No further rounds.** No follow-up or refinement cycle. **Total team-internal rounds = 2** (Round 1 + Round 2) — this is lite's round hard-cap; round 2 is one new dispatch per reviewer (the dispatch is the unit of lite's predictable cost — a dispatch-budget soft-cap under the round hard-cap; the in-round resumes of a send-back are not counted against it).

**Deliberate carve-out from the shared Round budget.** The lite family keeps its own hard cap of 2 rather than adopting the cap in `_common/agent-team-protocol.md`'s `### Round budget`, because predictable token cost is the reason this skill exists and the shared cap would raise its round allowance — this divergence is intent, not drift.

**Escalation** (per the protocol's reconcile ladder + failure phenotypes): **Case 1 — thin/empty witness** (counter) → re-scope + resume once; 2nd consecutive → `AskUserQuestion` (proceed without this reviewer / re-scope once more / abort); route an excluded reviewer through the protocol's Case-1 terminal disposition (`_common/agent-team-protocol.md` §Escalation Case 1 — the SOT for the ledger `state=aborted` stamp and the report-metadata exclusion mark) rather than re-specifying it here. **Case 2 — never-returns** → the protocol's reconcile-ladder death verdict fires → `TaskStop` + **same-round respawn** (new `agentId`, with the ledger row's `agentId` / `outputFile` updated and its `stallMark` reset per the protocol); if the respawn also dies → `AskUserQuestion`. **Case 3 — non-conforming witness** (routing rule) → re-assign once; a recurrence feeds the Case 1 counter.

---

### Step 5: Result Synthesis & Documentation (Korean)

**Before synthesizing review results, Read `${CLAUDE_SKILL_DIR}/../review/references/02-review-report-template.md`** for the severity system (P0~P3), merge rules, document structure template, and file naming/version conventions.

The lead synthesizes all review results into a Korean document under `docs/reviews/` following the template. Report length is unconstrained (length is not a lite-savings axis); structure is the floor — P0~P3 severity tags and the structured finding list MUST be preserved.

**P1 classification.** Write it exactly as the template's `### P1 분류 기준` and "P1 Classification Grammar" sections spell it — they own the grammar, so it is not restated here:

- the `- **P1 분류**: 차단 N건 | 이월 가능 N건` line directly after `발견 요약`, always present — `차단 0건 | 이월 가능 0건` when there is no P1;
- on every P1 item, exactly one `**[차단]**` or `**[이월 가능]**` tag and a `분류 근거` sub-bullet, and on every `**[이월 가능]**` item an `이월 제목` and an `이월 본문`;
- the overview line `- **슬라이스 범위**: 적용 안 됨 — 인자 없음`, because this skill takes no `--slice` and so never applies a slice scope; there is no `다른 슬라이스 몫` line and no `## 다른 슬라이스 몫 (집계 제외)` section.

This skill registers no issue. Whether a report reading "이월 후 머지 가능" sends its carryable items to follow-up issues and merges is the person's decision.

**Field lines and the out-of-scope section.** The overview carries `- **리뷰 분야**:` as announced in Step 3 and `- **기획서**: 없음`, directly after `변경 규모`. Carry each reviewer's `[범위 밖:<분야>]` line into `## 범위 밖 관찰` as the template's "Out-of-scope observations section" spells it, and leave the section out when there is none. That section is not `## 리뷰 범위` below, whose name and meaning are unchanged.

**Mandatory section — `## 리뷰 범위`** (coverage-gap explicit disclosure):

Every review-lite report MUST include this section so the user is never silently misled about uncovered files when a PR exceeds context-window throughput.

```markdown
## 리뷰 범위

- 보안 전담 리뷰어 분담: <files>
- 코드 품질·로직 리뷰어 분담: <files>
- 미커버 영역: <context window 한계로 분담 못 된 files; 없으면 "없음">
- 관점 한계: 2인 로스터 고정 — 보안·코드 품질·로직 외 관점(성능·동시성·API 계약·설계 정합 등)은 전담 리뷰어가 없습니다. 해당 축이 중요하면 /cc-cmds:review 를 사용하세요.
```

For small PRs the *미커버 영역* line is typically *"없음"*. For large PRs that exceeded coverage during Round 1, list the uncovered files explicitly so the user can decide whether to re-run with `/cc-cmds:review` for full coverage.

After saving the report:

- Notify the user in Korean: *"리뷰 보고서 저장을 완료했습니다. 팀을 정리한 뒤 결과를 공유드리겠습니다."*
- **Read `${CLAUDE_SKILL_DIR}/../_common/team-cleanup.md`** and follow it **in full** — its four bullets are the process side (every reviewer self-terminated the moment it returned, so `TaskStop` is only for a wedged one), ledger hygiene, and removal of the team's witness directory. Do not summarize it here: the summary that used to sit on this line carried only the first two, and the witness directory was never removed.
- Present the report summary to the user in Korean.
- Emit the lite-redirect footer (single line, every invocation):

```
ℹ️ 보안 민감 PR, deep audit, 큰 PR 의 정밀 분담, 또는 미묘한 동시성 검증이 필요한 경우 /cc-cmds:review 권장.
```

---

### Step 6: Review Discussion & Follow-up (Korean, lead-only)

After presenting the review report, discuss with the user.

#### Lead direct handling (no team needed)

- Detailed explanation of specific findings
- Code section re-check (using `grep` + `Read` directly)
- Severity re-assessment when user provides new context (e.g., "이 코드 경로는 내부 전용입니다")
- Explanation of why a specific finding was not included

#### No follow-up reviewer spawning

Follow-up reviewer spawning is **disabled in lite**. If the user requests comprehensive analysis of areas not covered, severity-dispute independent re-evaluation, multi-perspective architectural follow-up, or blind-spot deep-dive, do NOT spawn new reviewer tasks (nameless background sub-agents). Instead emit in Korean: *"더 깊은 분석이 필요하면 `/cc-cmds:review` 를 사용해주세요."* and continue lead-only refinement of the existing report. Step 6 stays lead-only.

#### Document update rules

Refer to `${CLAUDE_SKILL_DIR}/../review/references/02-review-report-template.md` "Document Update Rules (Step 6)" section for the 개정 이력 / 철회된 항목 update conventions.

Repeat until user is satisfied.

---

## Constraints

- **No code modifications.** Review only.
- **Source files are read once per review stage.** Within one stage, a source file already read is not read again. **A turn yield is not an invalidation point** — nothing about the file changed because the model stopped and resumed, and treating a yield as one is what turns a long review into repeated reads of the same unchanged bytes. There are exactly three invalidation points: this session wrote to that path with `Edit`/`Write`; a git operation moved `HEAD` or the working tree (`checkout`, `rebase`, `merge`, `stash`, `pull`); or a new stage was entered. **A compaction is not a fourth one, but it drops the text you read** — after one, read again only what the step you are in needs: of this skill's own instruction files, the sections that step uses, found by their headings and not the whole file; where the skill names what to read after a compaction, exactly that. **Four things this cache never covers, and each for its own reason** — the **run ledger**, whose contract deliberately produces an under-claim that a stale read inverts into an over-claim; **witness files**, where there is no invalidation event the lead can observe at all, so the cache has nothing to key on; the reviewer **`output_file`**, which a cached read reports as byte-stable and therefore as WEDGED when it is being written normally; and the **gate snapshot**, whose whole purpose is to be re-derived. Those four are re-read every time they are consulted.
- **Inter-agent communication must be in English.** User-facing communication and saved documents in Korean.
- **Sonnet pin**: every reviewer uses model `"sonnet"`. Haiku is forbidden; opus is out of scope (use `/cc-cmds:review` if opus depth is required). Both of `/cc-cmds:review-upgrade`'s reinforcement axes are out of scope here — opus upgrade violates the sonnet pin, and reviewer add/split (and the Scope Coordinator add) mutates the fixed 2-member roster (run `/cc-cmds:review-upgrade` against a base `/cc-cmds:review` run instead).
- **Nameless background sub-agents**: reviewers ARE `Agent({ subagent_type: "claude", run_in_background: true })` sub-agents, one fresh dispatch per `(role, round/phase)` key and resumed by `agentId` (`SendMessage` to the agentId) only inside that key. The **cross-review through witnesses on disk is required** — round 2's dispatch reads the reviewer's own round-1 witness and its peer's by path; a dispatch that reads no peer witness is not a team.
- **Deferred tool loading**: Before using AskUserQuestion, SendMessage, or TaskStop, you MUST first load them via ToolSearch (see Step 0; `Agent` is built-in — do not load it). AskUserQuestion MUST be loaded before Step 1.
- **PR comment dedup required**: when existing PR comments/reviews exist, always provide them as context to reviewers. Filter or flag findings that duplicate existing comments.
- **Fix suggestion inclusion**: include fix direction when clear. Judgment-based — decide based on issue type and complexity.
- **CI failure routing**: when CI has failed checks, mention them in Step 1c. Add "CI failure priority check area: [failed check name and related files]" to the relevant reviewer's context package — security-sensitive failures (auth, secrets) route to the security reviewer; logic/build/test failures route to the code-quality/logic reviewer.

Task: $ARGUMENTS
