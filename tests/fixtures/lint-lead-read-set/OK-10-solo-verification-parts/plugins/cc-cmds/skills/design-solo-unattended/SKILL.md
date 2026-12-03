---
name: design-solo-unattended
---

# Fixture solo lead

## Control-Flow Invariants

These rules stay near the top. After any compaction, re-Read `## Lead read set`, then its `재진입` rows, then the rows of the phase you are in.

## Lead read set

Rows are Read on entering their phase, never before. The rows of `_common/verification.md` cover that file once, split across two phases.

**파견전 상한**: 20000 바이트

| 단계 | 디스패치 | 파일 | 부분 | 범위 |
|---|---|---|---|---|
| 파견전 | 드라이버 | `_common/verification.md` | `# Verification contract` | 본문만 |
| 파견전 | 드라이버 | `_common/sidecar.md` | `### 1.1 Path` | 절 |
| 정합 | 드라이버 | `_common/verification.md` | `## 3. Vocabulary` | 절 |
| 정합 | 드라이버 | `_common/sidecar.md` | `### 1.2 Header` | 절 |

## Dispatcher

The driver dispatches this lead.

### Step 7U: Re-read, slicing self-check, requirement list, residual ladder, freeze

Freeze the document.
