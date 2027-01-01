---
name: review-unattended
---

# Fixture review lead

## Control-Flow Invariants

After any compaction, no piece you Read before it counts as Read, whatever your summary says. Before you act in a phase — the one you are in, one you go back to, or the next one — Read in one response that phase's pieces as the last `[cc-lead-read]` block lists them, once per compaction: before round 1 is dispatched, `파견전`; while the witnesses of a dispatched round are still coming in, `재진입`; when you judge witness bodies, dispatch a later round or judge convergence, `라운드2+`, and then the parts Step 4's **After a compaction, Read the round rules again** bullet lists; before you dispatch or resume a reviewer once round 1 is out, `트리거:재파견`; from synthesis until `report-check` ends, `합성`, and `재진입` as well while a member you spawned has not returned its witness; at clean-up, `트리거:정리`; at any point, the pieces of a trigger that has fired and is still in use. Read with them this file's section for the step you are in, by the line range that block gives — the range of Step 4's `#### ` heading only when there is a P0 candidate — and no other part of this skill's own files; the `구성원공용` piece is for members and you do not Read it. When there is no `[cc-lead-read]` block or it is the `생략` line, find the same rows in `## Lead read set` and Read them one by one.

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
