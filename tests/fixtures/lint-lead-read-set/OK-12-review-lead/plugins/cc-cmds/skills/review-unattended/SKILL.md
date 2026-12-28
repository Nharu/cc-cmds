---
name: review-unattended
---

# Fixture review lead

## Control-Flow Invariants

After any compaction, Read in one response what the last `[cc-lead-read]` block lists for where you are: before round 1 is dispatched, the `파견전` pieces; from then until synthesis, the `재진입` pieces, and the `라운드2+` pieces as well when a later round is about to be dispatched or is out; in synthesis, the `합성` pieces, and the `재진입` pieces as well while a member you spawned has not returned its witness; at any point, the pieces of a trigger that has fired and is still in use. Read with them this file's section for the step you are in, by the line range that block gives, and no other part of this skill's own files; the `구성원공용` piece is for members and you do not Read it. When there is no `[cc-lead-read]` block or it is the `생략` line, find the same rows in `## Lead read set` and Read them one by one.

**CFI-U0 — No question is asked.** Members get this paragraph verbatim.

## Lead read set

Rows are Read on entering their phase, never before. The `구성원공용` rows are handed to members by path.

**파견전 상한**: 20000 바이트

| 단계 | 디스패치 | 파일 | 부분 | 범위 |
|---|---|---|---|---|
| 파견전 | 드라이버 | `_common/agent-team-protocol.md` | `## Spawn` | 본문만 |
| 재진입 | 드라이버 | `_common/agent-team-protocol.md` | `## Reconcile` | 절 |
| 합성 | 드라이버 | `review/references/02-review-report-template.md` | `## Merge Rules` | 절 |
| 구성원공용 | 드라이버 | `review/references/02-review-report-template.md` | `## Severity` | 절 |
| 구성원공용 | 드라이버 | `review-unattended/SKILL.md` | `**CFI-U0 — ` | 항목 |

## Workflow

### Step 0: Load

**Read `${CLAUDE_SKILL_DIR}/../_common/agent-team-protocol.md` — the parts listed in `## Lead read set` — here.**

### Step 5: Result Synthesis & Documentation (Korean) — the terminal step

**Read `${CLAUDE_SKILL_DIR}/../review/references/02-review-report-template.md`** — the parts listed in `## Lead read set` — and write the report.
