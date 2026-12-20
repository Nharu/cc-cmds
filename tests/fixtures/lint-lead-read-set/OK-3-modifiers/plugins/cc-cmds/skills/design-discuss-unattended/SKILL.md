---
name: design-discuss-unattended
---

# Fixture discuss lead

## Control-Flow Invariants

These rules stay near the top. After any compaction, Read in one response every piece of the phase you are in as the last `[cc-lead-read]` block lists them, together with this file's section for the step you are in, read by the line range that block gives for that step's heading, and the `재진입` pieces as well while a member you spawned has not returned its witness; when there is no `[cc-lead-read]` block or it is the `생략` line, re-Read `## Lead read set`, then its `재진입` rows, then the rows of the phase you are in.

## Lead read set

Rows are Read on entering their phase, never before.

**파견전 상한**: 20000 바이트

| 단계 | 디스패치 | 파일 | 부분 | 범위 |
|---|---|---|---|---|
| 파견전 | 공통 | `design/SKILL.md` | `### Step 3: Discussion` | 절 |
| 파견전 | 공통 | `_common/agent-team-protocol.md` | `## Spawn` | 본문만 |
| 파견전 | 드라이버 | `_common/sidecar.md` | `### 1.1 Path` | 절 |
| 파견전 | 드라이버 | `입력:인터뷰기록` | — | 전체 |
| 재진입 | 공통 | `_common/agent-team-protocol.md` | `## Reconcile` | 절 |
| 합성 | 공통 | `design/SKILL.md` | `### Step 4: Synthesis` | 절 |
| 합성 | 공통 | `_common/agent-team-protocol.md` | `- **List item**` | 항목 |
| 합성 | 공통 | `_common/agent-team-protocol.md` | `Paragraph start` | 항목 |
| 합성 | 공통 | `_common/agent-team-protocol.md` | `` ## Ticked `code` heading `` | `` 끝:`End marker` `` |
| 합성 | 시트 | `_common/team-cleanup.md` | — | 전체 |
| 합성 | 공통 | `_common/unresolved-closure.md` | `## 값 고르는 기준` | 절 |
| 합성 | 공통 | `_common/unresolved-closure.md` | `## 작성자 꼴` | 절 |
| 워크스루 | 드라이버 | `_common/unresolved-closure.md` | `## 값 고르는 기준` | 절 |
| 워크스루 | 드라이버 | `_common/unresolved-closure.md` | `## 작성자 꼴` | 절 |
| 트리거:중단 | 공통 | `_common/agent-team-protocol.md` | `Pipe a \| b line` | 항목 |
| 트리거:정지기록 | 공통 | `_common/pipeline-sidecar.md` | `` **The ladder record's `**잔여 판정**` line and the scope string that undoes `` | 항목 |
| 팀원:도메인 | 공통 | `_common/verification.md` | `## 3. Vocabulary` | 본문만 |

## Workflow

### Step 1: Read the brief

Read `${CLAUDE_SKILL_DIR}/../_common/sidecar.md` `### 1.1 Path` and derive the slug.

### Step 3 · Step 4: Interim body

**Read Step 3 and Step 4 of `${CLAUDE_SKILL_DIR}/../design/SKILL.md`** — the parts listed in `## Lead read set` — and follow it.

`design/SKILL.md`'s instruction to Read `_common/agent-team-protocol.md` is served by the parts of `_common/agent-team-protocol.md` in `## Lead read set`; do not Read `_common/agent-team-protocol.md` whole.

### Step 5: `presentation.md` (seat dispatch only)

Write the presentation.
