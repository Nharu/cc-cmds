---
name: design-solo-unattended
description: 리드 단독 설계의 무인 팔 — autopilot 이 `solo` 티어 런과 `team-4` 단일 설계의 `solo-audit` 경로 런의 설계 단계로 파견하면 리드 혼자 요약을 쓰고 동결한다 (팀 없음, 질문은 정지 기록으로)
when_to_use: 사람이 직접 부르지 않는다. autopilot 드라이버·게이트가 선택 함수가 이 스킬을 고른 런 — `solo` 티어이거나 `team-4` 이고 `design_path` 가 `solo-audit` 이며 `design_required` 인 런 — 의 설계 스테이지로 파견한다
disable-model-invocation: true
usage: "/cc-cmds:design-solo-unattended <doc-path> [<task-sentence>]"
options:
    - name: "<doc-path>"
      kind: positional
      required: true
      summary: "설계 문서 경로(메인 워크트리 절대 경로, 드라이버가 준다 — 아직 없을 수 있다)."
      parse_note: "`$ARGUMENTS`의 첫 `.md` 토큰. 드라이버 파견 전용이라 `CC_PIPELINE_RUN_ID` 가 비어 있으면 아무것도 쓰지 않고 끝난다."
    - name: "<task-sentence>"
      kind: positional
      required: false
      summary: "매니페스트 `## 의도` 의 첫 줄. 인터뷰 기록이 없을 때 과제 문면이 되는 한 문장."
      parse_note: "첫 `.md` 토큰 이후의 모든 내용."
notes: "팀을 띄우지 않고 5U·6U 를 돌지 않는다. 멈춤 자리는 닫힌 넷(`document-present`·`ledger-missing`·`slicing-unknown`·`ladder-unsettled`)이고, 종단은 동결 문면·문서 경로·sha256 이다."
---

Run the light design stage of an autopilot run in a headless session, **without ever asking a human and without a team**. The lead alone reads the interview record and the tree, writes a design summary under the headings implementation already reads, and freezes it; on a `solo` plan the run then goes to implementation without a design audit, and on a `team-4` plan whose `design_path` is `solo-audit` the run's design audit reads it next.
Everything written for a person — the saved document and a halt record — is Korean.

This file is a separate arm so that "it has no human-question surface" is a whole-file predicate `scripts/lint-unattended-surfaces.sh` can check. It is **dispatched by the driver or the gate only**, for a run whose plan reads `design_required` true and for which the selection function `manifest_design_skill` gives `design-solo-unattended` — `design_tier: solo`, or `design_tier: team-4` with `design_path: solo-audit`; there is no seat-dispatch branch. **Read only the parts of `${CLAUDE_SKILL_DIR}/../design-discuss-unattended/SKILL.md` listed below, each at the time its phase in `## Lead read set` names** — the `파견전` parts in response 3, the `호출출력` part with the bundle call's output, the `정합` parts in the response before the document Write — and follow their driver-dispatch path, with only the steps below replaced. A part named by a heading runs from that heading to the next heading of the same or a higher level; a part named by a list item's text is that item with its indented lines. The rest of that file is the team's and the seat's, and this arm does not Read it: every other mention of the discuss arm below restates what this arm needs from it. When the pieces of a phase of `## Lead read set` below exist, Reading them is Reading that phase's parts.

Discuss-arm parts this arm reads:

- `## Halt record (driver dispatch)`
- `### Step 1: Read the brief and guard it`
- `6. (driver dispatch only) the interview record governs, and what the team decides in its place is listed:`
- `### Step 7U: Coherence, slicing self-check, residual ladder, freeze (driver dispatch)`
- `### Ticket delivery (driver dispatch)`
- `### The requirement-decision list (driver dispatch)`
- `- **Research.** Research is open:`

## Control-Flow Invariants

These rules MUST stay near the top of this file: post-compaction reattaches only the first ~5K tokens with priority. After any compaction, re-Read `## Lead read set`, then its `재진입` rows, then the rows of the phase you are in.

### CFI-U0 — There is no human-question surface

The question tool is absent from the Step 0 roster and from every step below. Reaching a point that would have asked is a **halt**, never an improvised answer and never a silent default. This substitution is total and covers every shared file this arm Reads: wherever `design-discuss-unattended/SKILL.md`, `design/SKILL.md` or `_common/agent-team-protocol.md` terminate in a question to the user, **this arm resolves that terminus to `park`**. None of those files is forked or edited; this sentence is the substitution rule. Here `park` is always the halt record of `## Halt record` below, at one of its four sites.

### CFI-L1 — The one wait is the delegation's completion notice

The discuss arm's CFI-L1 times a halt to the end of a team round. This arm spawns no team and runs no round; what it waits for is the completion notice of the one exploration delegation of Step 3. While that notice is outstanding, a halt site reached is written after the notice arrives. Any other halt is written as soon as its site is reached, and the stage stops there.

### CFI-L2 — The exit is the freeze literal

The discuss arm's CFI-L2 governs the seat's leg (`presentation.md`, a resumed coherence turn), and this arm has no seat dispatch, so it does not apply. The terminal is Step 7U's freeze output below, and nothing else ends a normal run.

### CFI-L3 — No notification, no sidecar, a halt record only

Unchanged from the discuss arm. This arm never reaches a notification tool or script, never writes `pipeline-grant` or `pipeline-run`, and its only channels toward a person are the halt record and its terminal message.

### CFI-L4 — No team, no drop, one destination

From the discuss arm's CFI-L4: **(b)** no team is composed; the only agent is the one background read-only exploration delegation of Step 3, spawned by this lead, and `SendMessage` is not used — a read-only delegation leaves no witness; **(c)** nothing is dropped — an item that cannot be settled is written at `상태: 보류` with its reason; **(d)** the stage ends by emitting the freeze literal, the document path and its whole-file `sha256`, and names no next stage. **(a)** (the walkthrough transition and its pre-image) has no place here, because Step 5U does not run.

## Lead read set

What this lead Reads of other files, and when: a row names a file under `plugins/cc-cmds/skills/` (or a run input `입력:<이름>`), a part of it — a verbatim heading, or the verbatim start of a line — and how far the part reaches: `절` to the next heading of the same or a higher level, `본문만` to the next heading of any level, `항목` the list item with its indented continuation (a paragraph: to the next blank line), `` 끝:`<line start>` `` to the line before that one, `전체` the whole file. `파견전` rows are Read before the first spawn, by the dispatcher in `디스패치` (`공통` is both); each later phase's rows are Read on entering that phase, never before. `팀원:` rows are the parts a member prompt names, not the lead's reads.

**The rows arrive bundled, in pieces per phase.** Response 1 of the stage sends `<gate> snapshot --manifest "$CC_PIPELINE_MANIFEST" --fields H` verbatim, `<gate>` being the absolute path of the stage value `CC_PIPELINE_GATE=`, and Reads the manifest and, when one exists, the interview record. Response 2 sends one call, verbatim, `<H>` being the H response 1's snapshot printed:

```
<gate> exec --manifest "$CC_PIPELINE_MANIFEST" --target "$CC_PIPELINE_TARGET" --segment "$CC_PIPELINE_SEGMENT" --cutpoint 커밋 --surface 트리밖쓰기 --reach 런로컬 --snapshot-digest <H> --emit-digest --rationale '<이유>' -- <plugin root>/orchestrator/lead-read-set.sh bundle --lead design-solo-unattended --dispatch 드라이버
```

The helper's argv0 is that absolute path with no interpreter in front, `<plugin root>` is the `CLAUDE_PLUGIN_ROOT=` value of the stage values, and no other argument is given — the helper derives its output directory `${CC_PIPELINE_RUN_DIR}/lead-read/<stage key>/` (`<stage key>` is `CC_PIPELINE_STAGE_ID` with `#` turned into `-`) and the interview record from the pipeline variables. Its standard output is, in this order: one line per piece and one for `근거.md` — phase, path, row count, bytes; six `상태` lines; and the `호출출력` block between its start and end markers. Reading the bundle call's output is Reading the `호출출력` rows, byte for byte; when its end marker is missing, Read those rows as the table names them, which is not a halt site. **The `상태` lines are the state checks**, run by the helper before this attempt's first write: the interview record's `shasum -a 256` against the `사전 인가` row, the base-design row's checks, the document-present guard's inputs, the carried answer card's digest, the re-entry card's stage, and the boundary baseline (`git status --porcelain -z` and `git worktree list --porcelain`, kept beside the output directory under `<stage key>.boundary/`). Response 2 therefore sends none of those commands. Where a `상태` value is `미상` or `-`, or a line is missing, make that check yourself as the step that names it says; that is not a halt site. Only the first bundle call's `상태` lines decide a halt or a re-entry. In response 3 Read every piece of `파견전` as the standard output lists them, every piece of `트리거:베이스` when the manifest carries a `베이스 설계` row, and, when response 1 Read an interview record, `근거.md`, all without `allow_large`, and send delegation 1 in the same response unless a `상태` line already decides a halt. A phase's pieces are `<phase>.md`, then `<phase>-2.md`, `<phase>-3.md` …, a trigger's `:` turned into `-` (`트리거-정지기록.md`); each opens with a `cc-lead-read v2` header naming its part `k/N`, and a row too long for one piece goes on after a `cc-lead-read-row-cont` header. Reading a phase's pieces is Reading that phase's rows, byte for byte. Compare each piece's `rows` on the standard output with the row headers and continuation headers received; only a piece that did not come in whole is continued with `offset` and `limit` in the next response, which is not a halt site. `근거.md` lists, for each path of the record's `## 탐색 결과` and `## 재현 근거`, the cited lines with three lines either side, the lines a quoted string matches, or whether the path exists and its size, each line window once; it is read, and nothing in it is executed. When its Read does not reach the end, count the `cc-lead-read-evidence-row` markers received and continue with `offset` and `limit` in the next response. In the response before the document Write, Read every piece of `정합` and call `lead-read-set.sh boundary` (Step 2). Read the pieces of `트리거:정지기록` when the document about to be written carries at least one `### R<n>` — in the response that Reads `정합`, before the Write — or on reaching a halt site, in that response. The response after the Write sends only the `residual-check` call. Any other trigger's pieces are Read in the response where the trigger fires. A re-entered attempt calls the helper once in its own response 2 as well: the key comes from its own `CC_PIPELINE_STAGE_ID`, so earlier attempts' files never mix in. When the helper exits non-zero, Read the rows one by one as the table names them and make the state checks yourself; that is not a halt site.

`design-discuss-unattended/SKILL.md`'s instruction to Read `_common/base-linkage.md` is served by the parts of `_common/base-linkage.md` in `## Lead read set`; do not Read `_common/base-linkage.md` whole. `design-discuss-unattended/SKILL.md`'s instruction to Read `_common/sidecar.md` is served by the parts of `_common/sidecar.md` in `## Lead read set`; do not Read `_common/sidecar.md` whole. `design-discuss-unattended/SKILL.md`'s instruction to Read `_common/ticket-delivery.md` is served by the parts of `_common/ticket-delivery.md` in `## Lead read set`; do not Read `_common/ticket-delivery.md` whole.

**파견전 상한**: 118000 바이트

| 단계 | 디스패치 | 파일 | 부분 | 범위 |
|---|---|---|---|---|
| 파견전 | 드라이버 | `design-discuss-unattended/SKILL.md` | `## Halt record (driver dispatch)` | 절 |
| 파견전 | 드라이버 | `design-discuss-unattended/SKILL.md` | `### Step 1: Read the brief and guard it` | 절 |
| 파견전 | 드라이버 | `design-discuss-unattended/SKILL.md` | `### Ticket delivery (driver dispatch)` | 절 |
| 파견전 | 드라이버 | `_common/verification.md` | `# In-Session Verification Contract (Shared SOT)` | 본문만 |
| 파견전 | 드라이버 | `_common/verification.md` | `## 1. Claim taxonomy (5 categories)` | 절 |
| 파견전 | 드라이버 | `_common/verification.md` | `## 2. The two tests: severity pre-filter, then filter test` | 절 |
| 파견전 | 드라이버 | `_common/verification.md` | `## 6. Observation & verification carve-out (running + experimenting ≠ modifying)` | 절 |
| 파견전 | 드라이버 | `_common/verification.md` | `## 8. Transformation move (in-session-unverifiable → R-item)` | 절 |
| 파견전 | 드라이버 | `_common/verification.md` | `## 9. Recipe self-containment rules (manual discipline)` | 절 |
| 파견전 | 드라이버 | `_common/sidecar.md` | `### 1.1 Path and slug derivation` | 절 |
| 파견전 | 드라이버 | `입력:매니페스트` | — | 전체 |
| 파견전 | 드라이버 | `입력:인터뷰기록` | — | 전체 |
| 호출출력 | 드라이버 | `design-discuss-unattended/SKILL.md` | `- **Research.** Research is open:` | 항목 |
| 정합 | 드라이버 | `design-discuss-unattended/SKILL.md` | `6. (driver dispatch only) the interview record governs, and what the team decides in its place is listed:` | 항목 |
| 정합 | 드라이버 | `design-discuss-unattended/SKILL.md` | `### Step 7U: Coherence, slicing self-check, residual ladder, freeze (driver dispatch)` | 절 |
| 정합 | 드라이버 | `design-discuss-unattended/SKILL.md` | `### The requirement-decision list (driver dispatch)` | 절 |
| 정합 | 드라이버 | `_common/verification.md` | `## 3. Frozen vocabulary (the verdict/residual token table)` | 절 |
| 정합 | 드라이버 | `_common/verification.md` | `` ## 4. Verification ledger schema — `## 검증 기록` `` | 절 |
| 정합 | 드라이버 | `_common/verification.md` | `` ## 5. Residual-item contract — `## 구현 시 검증 항목` `` | 절 |
| 정합 | 드라이버 | `_common/verification.md` | `## 7. Drift ladder (3-rung + flake pre-classification)` | 절 |
| 정합 | 드라이버 | `_common/verification.md` | `## 10. Pre-save sweep pass conditions (shared predicate)` | 절 |
| 정합 | 드라이버 | `_common/unresolved-closure.md` | `## 값 고르는 기준` | 절 |
| 정합 | 드라이버 | `_common/unresolved-closure.md` | `## 작성자 꼴` | 절 |
| 정합 | 드라이버 | `design/SKILL.md` | `` - **`## 구현 슬라이싱` section** `` | 항목 |
| 정합 | 드라이버 | `design/SKILL.md` | `8. **Slicing self-check` | 항목 |
| 트리거:정지기록 | 드라이버 | `_common/pipeline-sidecar.md` | `` ## 4. `cc-pipeline-halt v1` — the halt record (not a sidecar) `` | 절 |
| 트리거:정지기록 | 드라이버 | `_common/sidecar.md` | `### 1.3 Atomic write` | 절 |
| 트리거:W3 | 드라이버 | `implement-unattended/SKILL.md` | `## W3 — the unattended design arm's write form (defined here, never written by this arm)` | 절 |
| 트리거:W3 | 드라이버 | `implement-unattended/SKILL.md` | `- **diff gate**` | 항목 |
| 트리거:베이스 | 드라이버 | `_common/base-linkage.md` | `` ## 2. 무인 하위 런 — `베이스 설계` 행 `` | 절 |
| 트리거:베이스 | 드라이버 | `_common/base-linkage.md` | `` ## 4. 묶기 — `## 베이스 제약` `` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/base-design.md` | `## 1. 베이스 문서의 문법` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/ticket-delivery.md` | `## 1. 상위 문서의 꼴` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/ticket-delivery.md` | `## 2. 점검 술어 — 티켓 배달 종류의 추가 검사` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/ticket-delivery.md` | `### 설계를 덧붙이는 하위 런` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/ticket-delivery.md` | `## 4. 상위와 하위 사이의 전달 표` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/ticket-delivery.md` | `## 5. 착수 행과 상위 개정` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/ticket-delivery.md` | `` ## 6. 울타리 — `fence-check` `` | 절 |
| 트리거:티켓배달 | 드라이버 | `_common/ticket-delivery.md` | `## 7. 앞 티켓의 결함` | 절 |

## Dispatcher

Read `CC_PIPELINE_RUN_ID` from the last `[cc-stage-values]` block in the conversation (`(없음)` reads as empty); only with no block, or no such line in it, read it by name (`printenv CC_PIPELINE_RUN_ID`, never bare `env`). Empty or unset → this arm has no seat-dispatch branch: write nothing, print one line saying that `design-solo-unattended` is dispatched by the autopilot driver only, and end the turn. Non-empty → take `CC_PIPELINE_RUN_DIR`, `CC_PIPELINE_STAGE_ID` and `CC_PIPELINE_MANIFEST` the same way and continue.

## Halt record

Follow `## Halt record (driver dispatch)` of the discuss arm as written: schema `cc-pipeline-halt v1` of `${CLAUDE_SKILL_DIR}/../_common/pipeline-sidecar.md` §4, path `${CC_PIPELINE_RUN_DIR}/halt/${CC_PIPELINE_STAGE_ID}.md`, the ten fields, the atomic form, the closing fence as terminator, the question and every option label and description verbatim, `재호출 명령` recorded and never executed, and the site's id in `스텝` after the step identifier (`Step 7U / ladder-unsettled`). **Every halt writes `문서 사전 sha256=<값>` in its `관측 상세`** — the `shasum -a 256` of the document at the document path as it stands when the record is written, `없음` when no file is there — so a fresh session handed the answer can tell the saved document is this attempt's own (Step 0's document-present guard). **Residual item check before a halt record**: at `slicing-unknown` and `ladder-unsettled`, where this stage's saved document exists, call `gate.sh residual-check --manifest "$CC_PIPELINE_MANIFEST" --document <문서>` (`${CLAUDE_SKILL_DIR}/../../orchestrator/gate.sh`, through `gate.sh exec` with `--surface 읽기`) before writing the record and before taking `문서 사전 sha256`, repair each printed violation in place, and call again until it exits 0; exit 2 is read by `${CLAUDE_SKILL_DIR}/../_common/verification.md` 「기계 검사」. `document-present` and `ledger-missing` do not check: the first refuses a document this stage does not work from, the second halts before any document of this stage is saved. Then take no further step and end the turn. The one exception is a `ladder-unsettled` record recommending `잔여로 두고 동결`: the discuss arm's stage–gate `halt-answer` call contract (its Step 7U job 4, items 2–6) and Step 7U job 5 follow it in the same session.

**The sites are a closed set of four**, all first-failure sites:

- `document-present` — a saved document already exists at the document path (Step 0);
- `ledger-missing` — the interview record or the base-design row fails its check, or a file the redesign input names does not exist (Step 1);
- `slicing-unknown` — the slicing self-check cannot be repaired without a decision nobody made (Step 7U);
- `ladder-unsettled` — residual items no rung of the ladder settles (Step 7U); a `설계-골격` judgment only when its `**추천**` is `(없음)`, and a `등급 0` halt when the ladder's writing rules let it carry a recommendation — this stage registers that answer itself through the gate when it is `잔여로 두고 동결`, and the seat answers it when the gate refuses.

The discuss arm's other sites are never reached here: the nine park sites other than `ledger-missing` all wait on a team, `roster-missing` reads a roster this arm never instantiates, and `skeleton`, `step5-zero-section` and `step7-coherence-conflict` belong to Step 5U and to the team coherence pass, neither of which runs. Adding a site takes on the discuss arm's closed-set duty.

**`**추천**` and `**추천 근거**`**, after the option lines and before `**하네스 오류**`: at `ladder-unsettled` the discuss arm's ladder writing rules in its Step 7U job 4 decide the line, the `**잔여 판정**` line and the fixed step, classification and option labels with it. At the other three sites the discuss arm's general rules decide. **A halt with options also carries `**선택지 리스크**`** after `**추천 근거**`, by the discuss arm's rules for it, which follow `_common/pipeline-sidecar.md` §4 (the bullet on `**선택지 리스크**`): at `ladder-unsettled` the fixed sentences of that arm's Step 7U, elsewhere one risk per option from the site's facts.

### Per-grade disposition

The attended skill marks its ask points with a judgment grade (`${CLAUDE_SKILL_DIR}/../_common/judgment-grade.md`); this arm's disposition is per grade:

- **`등급 0`** — no disposition is needed; an already-written rule determines the answer.
- **`등급 1`** — no site of this arm reaches it. The discuss arm's only `등급 1` class is a Step 5U disposition, and Step 5U does not run here, so this arm emits no judgment markers.
- **`등급 2`** — write the halt record and stop.

## Workflow

### Step 0: Tools and the document-present guard

Load no deferred tool: `Agent` is built-in and this arm uses it only for the one exploration delegation of Step 3; it never uses `SendMessage`, and the question tool is absent as in every headless process. There is no roster check and no ledger stub.

**Document-present guard → `document-present`.** If a file exists at the document path and its body carries at least one line beginning with `## `, it is a saved document: halt with `분류: precondition-failed`, putting the path, its byte count, its mtime and the first such line in `관측 상세`. Whether the file carries a design-ledger comment block is not part of the test — a light document has none, and asking for one would read a saved light document as neither saved nor a stub. A file with no `## ` line holds nothing saved, and Step 3's Write replaces it. **A re-entry is exempt**: when `CC_PIPELINE_HALT_ANSWER` names a card and the `문서 사전 sha256` in the `관측 상세` of the record the card names equals the `shasum -a 256` of the document now, the saved document is the halted attempt's own — do not halt; enter the halted step as **Re-entered with a carried answer** below says. A card whose record carries no `문서 사전 sha256`, or one that differs, gets the guard as written. **A re-entry card is exempt too**: when `CC_PIPELINE_REENTRY_CARD` names a card whose `**스테이지**` equals this stage's `CC_PIPELINE_STAGE_ID`, do not halt; go on as **Re-entered on a re-entry card** below says.

**Re-entered with a carried answer.** A fresh session can be handed a person's answer to an earlier attempt's halt: the routing shift's carry act writes an answer card and starts this stage with `CC_PIPELINE_HALT_ANSWER` set to its path and the ordinary design dispatch prompt. When it is set, after the guard above:

1. **Read the card and check the digest.** Its `**중단 기록**` is the earlier attempt's halt record and `**기록 다이제스트**` that record's sha256. Compute `shasum -a 256` of the record and compare; a difference is a halt with `분류: precondition-failed` naming both values — the answer was given to other bytes.
2. **Enter at the step the record names**, from what is on disk — the document at the document path and the record — and apply the card's option there as the answer to the record's `**질문 문면**`, as **Resumed turns** below says for that option. Do not ask that question again.
3. **If the question computed there is not the record's**, do not apply the answer: write a new halt record for the question computed now, with the card's path in its `관측 상세`.
4. **Never rewrite the carried record** — the card's `**중단 기록**` belongs to the earlier attempt, and the answer is bound to its digest.
5. **A fixed answer is not an option.** When the card's label is `원인 해소 후 재개` and the carried record has no option line in its `**선택지**:` block, do not apply it as an option: follow the sentence on that fixed answer in the resume paragraph of `${CLAUDE_SKILL_DIR}/../_common/pipeline-sidecar.md` §4, which comes before items 2 and 3.

**Re-entered on a re-entry card.** The gate moved a resume whose bound account ran out to this new session on another account and left a card (`${CLAUDE_SKILL_DIR}/../_common/pipeline-sidecar.md` §4.2). Read it once, at entry, and only when its `**스테이지**` equals `CC_PIPELINE_STAGE_ID`; otherwise this is an ordinary dispatch. An answer card set too comes first, and the re-entry card only confirms the cut session and the cause. Read nothing but the document, the run directory and the tree — no transcript. Where to go on follows the document:

- **No `## ` line** (or no file) — the cut session wrote nothing saved. Run Step 1 and Step 2 again and continue from Step 3. Step 1's baseline is taken again by this session before any write; the cut session's baseline is not inherited. Both steps only read and derive paths, so running them again repeats no finished work.
- **`**상태**: 초안`** — continue from Step 7U's first job. A job that adds to the document skips what the document already holds: the requirement-decision entries and the `### 확인된 요구와의 대응` block of job 3 are not written again when they are there, and job 4's W3 line is not written again for an item that already carries it. Jobs 1 and 2 re-read and repair in place, so running them again gives the same document.
- **`**상태**: 동결됨`** — the freeze was the last edit. Emit the freeze literal, the document path, its whole-file `sha256` and the `강제 표면:` line as job 5 says, and end the turn.

### Step 1: Inputs and baseline

Follow the discuss arm's Step 1 under driver dispatch as written: the interview record by path convention with its version token and its hash against the manifest's `사전 인가` row, the rules of `Reading the record.`, and the base-design row when the manifest carries one. Every failure there is `ledger-missing` with `분류: precondition-failed`, exactly as in that arm. Its branch for a ledger stub that cannot be created does not apply. The baseline is the two files the first bundle call's `상태` line `경계기준` names, which the helper took before any write; only when that line is missing, take the baseline (`git status --porcelain` + `git worktree list --porcelain`) yourself now, before any write.

### Step 2: State root

`STATE="${CC_PIPELINE_RUN_DIR}/design/{slug}"`, with `{slug}` from the document path per `${CLAUDE_SKILL_DIR}/../_common/sidecar.md` §1.1, and the document itself as the only exempt path of the boundary gate. This arm performs `_common/verification.md` §6's two observations and their comparison with `lead-read-set.sh boundary`, through `gate.sh exec` with `--surface 읽기`; exit 3 is a mismatch, and exit 1 or 2 means the lead performs them as §6 states. This arm creates no worktree, so it passes no `--record` and no `--owner`, and passes the document path as `--exempt`.

### Step 3 · Step 4 (replaced): The lead writes the summary

The lead alone reads the interview record (or, without one, the task sentence and the manifest's `## 의도`) and the tree, and writes the summary. Every claim of the record's `## 탐색 결과` and `## 재현 근거` that the design rests on is checked again against the current tree; the rest of the tree is read as the design needs it.

**Exploration delegation.** The lead writes its tree questions down before it sees any tree output and hands them to one background `Agent` call (`subagent_type: "Explore"`, `run_in_background: true`, both written out): delegation 1 in response 3, beside the `파견전` Reads. It is the stage's only delegation — no supplement call follows it, a finished agent is never resumed, and a question a report returns as `미정` the lead answers by reading the tree itself. The lead Reads the tree itself only for a span it will quote in the document that neither the report's `## 창` nor `근거.md` holds, all such spans in one response, and runs the procedures of its `### V<n>` entries itself. What is checked does not change; who reads it does.

**The brief.** The lead writes it, at most 4096 bytes without its `## Research` block, as six sections in this order, each heading at the start of its line:

- `## 값` — three lines the lead fills: `H=<the H of the last [gate-digest] line of response 2>`, `plugin root=<the CLAUDE_PLUGIN_ROOT= value of the stage values>`, `절단점=커밋`.
- `## 질문` — one line per question: `<n>. <질문> — 답의 꼴: <한 줄> — 기대 결과(관측 전): <한 줄>`.
- `## 인용 대상` — the files the document will quote or change, one repository-relative path per line, written before the lead sees any tree output. This section counts within the 4096 bytes.
- `## 규칙` — the fixed rules paragraph below, verbatim.
- `## Research` — the `호출출력` block of the bundle call's standard output, verbatim.
- `## 반환 계약` — the fixed return paragraph below, verbatim.

The lead fills `## 값`, `## 질문` and `## 인용 대상` only and changes neither fixed paragraph. An agent the `Agent` tool spawns receives the member instruction files from the harness, so the brief does not carry the stage policy or the repository instructions again; the acts no agent is handed (push, commit, merge, pull request or issue, deletion, external write, an edit under the Claude configuration home) are covered by the first rule below and the stage policy the harness delivers.

The fixed rules paragraph:

- 읽기 전용입니다. 이 스테이지를 움직이는 스킬 문서, `lead-read/` 번들, 설계 문서는 읽지 않습니다(`근거.md` 는 브리프가 경로를 줄 때만 읽습니다). `## 인용 대상` 이 지목한 파일은 스킬 문서라도 읽습니다. 가설의 결론을 내리지 않고 관측만 돌려줍니다. `## Research` 블록 가운데 이 에이전트가 쓰는 것은 WebFetch·WebSearch 와 `--surface 읽기` 게이트 호출뿐이고, 스크립트·과금 실험·프로토타입은 돌리지 않습니다.
- `AskUserQuestion` is absent from the Step 0 roster and from every step below. Reaching a point that would have asked is a **halt**, never an improvised answer and never a silent default. This substitution is total and covers the shared team protocol: wherever `_common/agent-team-protocol.md`'s reconcile ladder or its escalation cases terminate in `AskUserQuestion`, **this arm resolves that terminus to `park`**. The protocol file is neither forked nor edited; this sentence is the substitution rule. Here a halt is the park record above, and its `자리 id` is one of the closed nine. Under driver dispatch `park` is realized as the halt record of `## Halt record (driver dispatch)`, and the site is one of the nine or one of the seven.
- A member never emits a banner by any route — not a notification tool, not a script, not by asking someone else to emit one on its behalf — and reports completion and blockage to its spawner by witness file and return value only.
- 게이트 호출은 하위 명령을 가리지 않고 모두 합쳐 8회 이하입니다. 첫 게이트 호출이 찍은 `[run]` 시각에서 100초가 지나면 새 게이트 호출을 하지 않습니다 — 게이트가 호출마다 시각을 찍으므로 시계 도구는 쓰지 않습니다.
- 응답은 5개 이하입니다. 서로 기대지 않는 호출은 한 응답에 모두 싣습니다. 게이트 호출은 4개까지 브리프가 준 `--snapshot-digest <H>` 하나를 함께 쓰고(exit 4 면 거절이 준 H 로 다시), Read 는 개수 제한이 없습니다.
- 게이트를 거치지 않는 `Read`(`offset`·`limit`)를 게이트 검색보다 먼저 고릅니다. 검색이 필요하면 `grep`·`git grep` 한 호출에 여러 `-e` 와 경로를 싣고, 게이트는 파이프·리다이렉션을 받지 않으므로 명령 출력은 명령 자체의 제한 인자(`grep -m`, `git grep --max-count`, `git log -n`)로 줄입니다.
- 게이트 호출이나 응답의 예산에 닿으면 남은 질문을 `미정` 과 다음에 읽었을 경로로 돌려줍니다.
- 게이트 호출 꼴(축자): `<plugin root>/orchestrator/gate.sh exec --manifest "$CC_PIPELINE_MANIFEST" --target "$CC_PIPELINE_TARGET" --segment "$CC_PIPELINE_SEGMENT" --cutpoint <절단점> --surface 읽기 --snapshot-digest <H> --emit-digest --rationale '<이유>' -- <명령>`. `<H>`·`<plugin root>`·`<절단점>` 은 브리프 `## 값` 의 값으로 바꿔 씁니다.

The fixed return paragraph:

- 보고 전체는 16,384 바이트 이하이고, 질문마다 `## Q<n>` 하나를 둡니다. 그 아래 줄은 `답: <한 줄>`, `근거: <저장소 상대 경로>:<line> 「<축자 3줄 이하>」 @<HEAD 짧은 sha>`(여러 줄 가능), `판정: 확인|반증|미정` 이고, `판정: 미정` 인 질문에는 `다음 경로: <저장소 상대 경로>` 줄을 더합니다. 마지막 질문 뒤에 `## 읽은 경로` 와 `## 게이트 거절` 을 두고, 보고의 마지막 절로 `## 창` 을 둡니다. 표제는 줄 처음에서 시작합니다.
- `## 창` 은 `## 인용 대상` 의 파일에서 질문에 답한 범위를 담습니다. 창 하나는 `### <저장소 상대 경로>:<시작줄>-<끝줄> @<HEAD 짧은 sha>` 표제 다음에 축자 줄을 펜스 블록으로 싣고 40줄 이하입니다. 상한에 닿으면 `## Q<n>`·`## 읽은 경로`·`## 게이트 거절` 을 먼저 다 싣고, 창은 `## 인용 대상` 순서로 상한 안에 드는 만큼만 싣습니다. 싣지 못한 파일은 `## 창` 끝에 경로만 한 줄씩 적습니다.
- 근거의 경로는 저장소 상대 경로로, 줄 번호와 축자 3줄 이하를 함께 적고, 예산에 닿아 보지 못한 질문은 `판정: 미정` 으로 둡니다.
- `판정` 은 그 질문의 `기대 결과(관측 전)` 와 근거 축자의 대조입니다. 같으면 `확인`, 다르면 `반증`, 근거를 찾지 못했거나 예산에 닿았으면 `미정` 이고, 설계 결론이 아닙니다.

**While the delegation runs.** After sending it, the lead does only work unrelated to the delegation's questions — the `파견전` pieces, sorting the evidence, Reading paths `## 탐색 결과` already names — and does it with `Read` alone, never through the gate: gate calls queue run-wide, so a lead gate call would stand ahead of the delegation's and shrink what its 100 seconds can ask. A decision that rests on a delegated question, and the document's writing, wait for the completion notice. When no such work is left, the lead ends its response with no tool call; the completion notice opens the next request. A notice that arrives without a report is answered by the lead reading those questions itself, and the delegation is not started again. There is no lead-side rule for a notice that never comes: a lead that ended its response cannot wake without one, so such a stage is left to the existing stage watch's stall handling.

The lead's rules for the reports: the lead grades `검증 등급` itself; a read a report already carries is not repeated; a window's lines are quoted in the document as they stand only when the `@<HEAD 짧은 sha>` of its heading equals the HEAD of the tree the lead reads — otherwise the lead Reads that span itself — and a copying error is left to the following audit's anchor check; a file listed by path alone at the end of `## 창` the lead Reads itself; delegation goes only through the lead's own direct `Agent` call, and `Explore` has no `Agent` tool, so nothing nests.

- **Verification.** `${CLAUDE_SKILL_DIR}/../_common/verification.md` applies as written: a claim settled against the tree goes to `## 검증 기록`, a claim that cannot be settled now goes to `## 구현 시 검증 항목` as an `### R<n>` with its required fields, and the pre-save sweep's four conditions hold before the Write. Right after the Write, call `gate.sh residual-check --manifest "$CC_PIPELINE_MANIFEST" --document <문서>` through `gate.sh exec` with `--surface 읽기`, repair each printed violation in place, and call again until it exits 0 (exit 2 is read by `_common/verification.md` 「기계 검사」).
- **Substitution 6** of the discuss arm's `### Step 3 · Step 4: Interim body` (the listed item, not the rest of that section) applies as written: the record governs, a requirement-level choice the record left open is decided and listed in `## 팀이 정한 요구 결정` in the form of `### The requirement-decision list (driver dispatch)`, and a verified base-design row brings `## 베이스 제약` with its fixed first sentence in `## 합의된 아키텍처`.
- **Headings, in this order:** the H1; the document status line; `## 팀이 정한 요구 결정`; `## 베이스 제약` (only with a base-design row); `## 합의된 아키텍처`; `## 주요 결정사항과 근거`; `## 검증 기록` (when a claim was settled); `## 미해결 이슈 / 트레이드오프` (its entries at `상태: 보류`, or the single line `없음`); `## 구현 시 검증 항목` (when an item exists); `## 구현 슬라이싱` (always on any other run, in the declaration form `design/SKILL.md` defines). On a plan reading `design_delivery` `tickets`, the line `**문서 종류**: 티켓 배달 설계` follows the status line and `## 티켓 간 계약`, `## 티켓 분할` and `## 개정 이력` stand in the place of `## 구현 슬라이싱`, as `### Ticket delivery (driver dispatch)` of the discuss arm says. Implementation binds by section identity, so no other heading is invented to carry a decision.
- **Every `상태: 보류` entry carries `**구현 처분**`** and its companion field, chosen and written by `${CLAUDE_SKILL_DIR}/../_common/unresolved-closure.md` (`## 값 고르는 기준`, `## 작성자 꼴`). An entry whose `사유` is `베이스 계약 변경 필요` is `구현 전 결정`. Such an entry is closed only by `${CLAUDE_SKILL_DIR}/../_common/unresolved-closure.md`, `## 사유 거둠`, and this stage never closes it.
- **A hotfix run's slices merge first.** When the plan in the manifest's `## 실행 계획` carries `run_profile` `hotfix`, every implementation slice of `## 구현 슬라이싱` declares `**리뷰 정책**: 선머지후리뷰`, which is the run's frozen review policy ceiling. The number of slices follows the slicing rules as written.
- **The document status line before the freeze is `**상태**: 초안`**, on its own line below the H1. That value is this arm's own: no other skill defines a pre-freeze document status, and it overlaps none of the item status values (`대기`·`조사중`·`결정대기`·`해결`·`보류`), so the freeze Edit matches exactly one line.
- **Save** the complete document with **one Write**. No design-ledger comment block, no hidden temporary file, no `mv`, no spawn-time stub. "One page" is the target length, not a check.

### Steps 5U · 6U: not run

There is no walkthrough and no pass-through refinement. An entry that cannot be decided is written at save time as `상태: 보류` with its `사유`, and goes to the router's redesign rung or to the morning. **The stage does not move itself to the heavy path** when the work looks heavier than expected: it writes the summary and freezes it.

### Step 7U: Re-read, slicing self-check, requirement list, residual ladder, freeze

Read the discuss arm's Step 7U and follow its five jobs in order, with the first replaced:

1. **Re-read against the requirements.** The lead re-reads the whole document against the record's `## 확인된 요구` and fixes it in place. A finding that departs from a recorded answer does not halt: it is listed by job 3 as `벗어남 — 문 <n>`. There is no team to resume and no team cleanup.
2. **Slicing self-check** — unchanged; a repair that needs a decision nobody made → halt `slicing-unknown`. Read item `8. **Slicing self-check` of `${CLAUDE_SKILL_DIR}/../design/SKILL.md` with its indented lines: rules (f) and (g), their baseline and their counting are defined there and nowhere in this arm. Neither split rule ever reaches `slicing-unknown`: a split nobody decided is not made, and the reason field is written instead. When the `정합` pieces of `## Lead read set` exist, Reading them is Reading this item. An upper run's `BS check` and a child run's `BS fence-check` are inherited from the discuss arm's `### Ticket delivery (driver dispatch)`, and so are a child run's copies and its revision steps; this arm does not fix a child run's `design_path`.
3. **Requirement-decision list** — unchanged.
4. **Residual ladder** — unchanged, W3 included, and it opens with the same residual item check: call `gate.sh residual-check --manifest "$CC_PIPELINE_MANIFEST" --document <문서>` with `--surface 읽기`, repair each printed violation in place, and call again until it exits 0, so the edits of jobs 1–3 cannot leave an item the seat's answer refuses. An item no rung settles → halt `ladder-unsettled`, after every item has been walked. When the record recommends `잔여로 두고 동결`, follow the discuss arm's stage–gate `halt-answer` call contract (its Step 7U job 4) verbatim: call it, go to job 5 on exit 0, and otherwise take the contract's check after a non-zero end, which goes to job 5 or ends on the record. A session that carries an earlier attempt's conversation makes that check first, before calling (the contract's item 1): the check reads the rows of every attempt of this stage, not only this attempt's record.
5. **Freeze.** When this freeze follows an answer to this stage's `ladder-unsettled` halt — the seat's, a person's, or this stage's own answer the gate accepted — first write the `**잔여 동결**` line directly below the status line, in the discuss arm's Step 7U job 5 form (`<좌석|사람|스테이지>`). Then one Edit that replaces the single line `**상태**: 초안` with `**상태**: 동결됨`; this is the last document edit. Then emit, in the terminal message, the freeze literal *"설계 문서를 동결했습니다."* on its own line, followed by the document path and its whole-file `sha256`, then the discuss arm's `강제 표면:` line from job 2's screen when the document has `## 구현 슬라이싱`. No judgment markers follow. Name no next step. End the turn.

## Constraints

- NO code modifications. The observation and verification carve-out of the base skill's `## Constraints` applies verbatim.
- Every Bash command goes through `gate.sh exec`, with the `--reach` discipline of `implement-unattended`'s CFI-U7. The lead's own read call is, verbatim: `<gate> exec --manifest "$CC_PIPELINE_MANIFEST" --target "$CC_PIPELINE_TARGET" --segment "$CC_PIPELINE_SEGMENT" --cutpoint 커밋 --surface 읽기 --snapshot-digest <H> --emit-digest --rationale '<이유>' -- <명령>`. Every lead call carries `--cutpoint 커밋`: never pass the run manifest's cutpoint (such as `머지`), and never leave `--cutpoint` out. The one exception is the call contract's `act --kind halt-answer` (item 3), which calls the gate directly; its ledger read (item 6) still goes through `gate.sh exec`. Call external commands directly, never inside `bash -c`; read pipeline variables by name, never with bare `env`.
- **Never reach a notification surface** and **never write a pipeline sidecar** (CFI-L3).
- **Research** follows the research paragraph of the discuss arm's `## Constraints` as written.
- **The design document's only writes** are: the Step 3 Write, Step 7U's in-place fixes, slicing repair, the residual item check's repair (잔여 검사 수리), a child run's re-copy of `## 베이스 제약` after a passed `revise`, requirement-decision entries and `### 확인된 요구와의 대응` block, W3 lines (with the `**검증 시점**` revert W3 entails), the `**잔여 동결**` line, and the freeze Edit.

## Resumed turns

This arm resumes only on an answer to its own `/ ladder-unsettled` halt:

- **`잔여로 두고 동결`** — continue after the ladder: write the `**잔여 동결**` line, then freeze (Step 7U job 5). This stage's own accepted answer is not a resumption: it goes on to job 5 in the same session.
- **`골격 재검토`** — do not redesign in this session: write the `**잔여 동결**` line with the label `골격 재검토`, then freeze. The redesign is design re-convergence's, which the routing shift dispatches after this freeze.

In both branches the terminal message is the freeze literal, the path and the `sha256`, unchanged.

Task: $ARGUMENTS
