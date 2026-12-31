# Fix cycle

**What binds.** This file binds the two unattended stages that fix a review's findings: an `implement-unattended` turn dispatched to fix a review report, and a `review-unattended` lead fix (`--lead-fix`). Each host skill points here and keeps only what is its own — where its invariants sit, where the steps below fall inside its workflow, and the lines it alone writes. Nothing here asks a person and nothing here notifies anyone: a point this file cannot settle is the host skill's halt, under the host skill's rules.

## Start condition

An unattended implementation stage runs a fix cycle when either holds:

1. the stage prompt's scope directive carries `수정 대상: <report absolute path> 의 P0·P1`;
2. the directive does not, and all three hold: the admitted plan's `Scope:` line carries the same shape, the run ledger holds at least one `cycle` row of this segment, and that plan's row stands later in the ledger than this segment's last `cycle` row.

When (1) and (2) name different reports, (1) wins. A turn dispatched with `베이스 해소:` is not a fix cycle. An unattended review stage runs a fix cycle when it is called with `--lead-fix <report>`.

Recognise the shape by its two fixed pieces alone — `수정 대상: ` and ` 의 P0·P1` — and never by the path between them or by a `(사이클 n)`, `(사이클 n 재시도)` or `(사이클 n 한도-형상 회수 후 재파견)` part around them.

A fix cycle that runs as process A — its plan was voided by a re-convergence or a `재계획` row — edits nothing, as every process A. The fix check and the end-of-turn lines below belong to the process B that follows it, which is a fix cycle by condition (2).

## Fix brief

Before the first edit, read four things.

- **(가) Every P0 and P1 item of the target report.** Number them in report order as `P0-<k>` and `P1-<k>`, and check the count against the report's `발견 요약`. Items under `## 다른 슬라이스 몫 (집계 제외)` are not part of (가) and get no number. A count that does not match is a halt with `분류: precondition-failed` naming both counts: an item dropped here is a known finding nobody fixes and nobody records. **Each `CI 합류: <sha>` piece in the scope directive adds one more target, `CI-1`** — the pull request's check that failed again after its rerun on that head. It is numbered apart from `P0-<k>` and `P1-<k>` and is not counted against `발견 요약`. Find its cause from the failed jobs' logs, read through the gate (`gh run view <run id> --log-failed`, a read), with the `실패 체크` and `PR` the directive names beside it.
- **(나) Items of another severity in the same report that point at the same file or the same function.** They are not targets. Read them as facts the fix rests on.
- **(다) Items of this segment's earlier reports that point at the same file, with their `기준 사이클 재판정` verdicts.** The earlier reports are the `리포트 경로` values of this segment's `cycle` rows in the run ledger. A host that has no view of the ledger does not read (다); its own section says so.
- **(라) A `💡 수정 제안` is a hypothesis.** Write down every fact the suggestion rests on — a rule of another section or another file, the behaviour of an external tool — and confirm each before applying it. A premise that cannot be confirmed is not applied, and the item is recorded as `수정 불가 — <reason>`.

(나) and (다) never add targets.

## Fix check

Run after the last fix commit and before the turn ends. It has two branches.

**Branch choice.** A diff that changes any shell script (`*.sh`) takes branch 1; any other diff takes branch 2.

**Branch 1 — one fresh checker, once.** Spawn one new read-only subagent, in the foreground, once. No team, no rounds. Pass `model: "opus"` explicitly — the model a seat that fits no class of the team model tier receives. Its prompt carries, verbatim, the host skill's invariant that there is no human-question surface and the host skill's research paragraph: in `implement-unattended`, `CFI-U1` and the standalone paragraph that begins `Research is open:`; in `review-unattended`, `CFI-U0` and the whole common `CFI-U8` paragraph, the one that begins `**CFI-U8 — `, because that skill's research sentences sit inside it rather than in a paragraph of their own; the `CFI-U8` paragraph for the lead only is not passed on. This file names the passages and holds no copy of either.

**Branch 2 — the fixer checks directly.** The fixer answers the same five questions from the same inputs itself. No subagent is spawned.

**Inputs, both branches.**

1. `git log --first-parent --no-merges -p <리뷰 HEAD>..HEAD`, with `<리뷰 HEAD>` the target report's own `리뷰 HEAD` line.
2. The brief's item text, the `💡` and the (나) items included.
3. For every changed literal, identifier, predicate name and rule wording, one repository-wide `grep`, listed as `path:line` with the diff's own hunks left out. Thirty entries in total at most; whatever is past thirty is named only, under `grep 초과`.
4. The names of the external tools the changed lines drive.

**The five questions.**

1) Is each item's defect closed in every spelling and every copy?
2) Did every other copy of a changed rule, predicate, reader or literal, and every reader of its value, change with it — and where one did not, is there a reason it need not? For every changed value set (a list of runners, spellings or states), compare it with the other lists of the same concept and name each element that is in another list and not in this one.
3) What does each external tool actually do with this spelling? For every normalisation, exclusion or literal a `💡` fixed, state what the tool accepts in the part removed or excluded. Where macOS and Linux differ, state both. Open a tool's documentation at most once.
4) Does each new regression test feed the input that triggers the defect, and does it avoid asserting the defect as the correct result?
5) Does any changed hunk carry a defect of P0 or P1 grade, by the review report template's severity system?

**What the check finds.** The same for both branches.

- On a changed hunk, or on another copy of a changed rule: fix it in this turn, whatever grade the check gave it, once, as one commit.
- On untouched existing code: record it on the `**자체 점검**` line only.
- Where the fix would land outside the declared files: do not fix it; record it on the `**자체 점검**` line as `선언 밖`.
- Do not check again after that fix.
- The check writes no report, no `cycle` row and no count. It dismisses no review finding and changes no severity.
- Nothing the check finds is a reason to halt.

**A turn that made no commit** — every item fixed outside the tree (a pull request body, say) or recorded `수정 불가` — runs neither the fix check nor the pre-push check below. Its `**자체 점검**` line reads `점검 없음 — 수정 커밋 없음`, and an item fixed outside the tree reads `P?-<k> 수정됨 — <the artefact fixed>` on the `**수정 항목**` line.

**Bounds.** The bound is kept by count: one check, one commit for what it found, thirty `grep` entries, one documentation read per external tool. The minutes these counts aim at are +12 for branch 1 and +5 for branch 2 on an implementation fix cycle, and +8 for branch 1 and +5 for branch 2 on a lead fix. The stage keeps no clock.

## Tests of a fix cycle

Run the repository's pre-push check, as its own instructions name it, once after the last commit, and hand it the test sections the diff reaches, chosen the way the repository's instructions choose sections (cc-cmds: `make check-push CHECK_PUSH_SECTIONS=…`). Do not run the sections handed to it a second time beside it; while fixing, run only the sections that failed. In a repository whose pre-push check takes no sections, run them once beside it, on this host. A section that runs a path differently on macOS runs whole all the same. Do not run a full test-gate pass.

When the repository's section selector takes `--estimate` (cc-cmds' `scripts/test-gate.sh`), size each narrowed run before starting it; a repository whose selector does not keeps the rules above as they are. Run the selector with the same arguments and `--estimate` first, and start the run as a harness-tracked background task with the recommended limit it printed. Finish the independent work left, then end the turn and let the completion notice resume you. Never hold the turn to wait — no foreground `sleep`, `tail`, wait script or loop; to wait on an outside state, start an until-loop as a background task too. When the limit cuts the run, read the last progress line of its output (`test-gate: 진행 — 절 <id> <초>초째(예상 <e>초) · …`): elapsed within three times the estimate, or no estimate, is not a stall, so start the same set once more with twice the limit (at most 7200000), never dropping or splitting a section, and not at all when the recommended limit was already 7200000. Past three times, write `멈춤 의심 — 절 <id>, <경과>초(예상 <e>초)` on the `**시험 범위**` line. `백그라운드 제한에 잘림 — 판정 없음` is only for a second run that was cut too, and for a run started at 7200000 that was cut. check-push starts at 7200000: on `미완`, or when that limit cut it before any `실패 확정` line that a `무관` verdict does not answer, read the cause first (**How the pre-push check ended** below); unless it is the load or the run checked nothing, fetch the base and run the same command again until the `코드=` count reaches its cap — at most three runs a commit, cut ones counted, where the repository's check prints no such count. Its `CI 몫 — <목표>` lines go onto the `**시험 범위**` line, and how it ends is read by **How the pre-push check ended** below.

A narrowed run that ends with `test-gate: 판정=부하통과` passed. Its `test-gate: 부하 실패 —` lines name load-marked wall-clock assertions that failed and then passed when their section ran again alone; they are not a regression and not a reason to run anything again. Carry each such section id onto the `**시험 범위**` line as `부하 실패 <절 id>`. A `test-gate: 회귀 —` line, and a load-marked failure in a full run, are ordinary failures.

The `**시험 범위**` line names the sections run and the regression tests question 4 answered for. When the repository's instructions name no pre-push check, run none and write `push 전 검사 없음 — 레포 지침에 없음` on that line. When they carry no section-selection rule, choose the suites that test the files the diff changed, and say on the same line why.

**How the pre-push check ended.** This paragraph, the halt record and the answers below bind a fix cycle, a first implementation and a base resolution's merge alike; a CI fix takes a first implementation's rules.

**Read the cause first.** After every end that is not a pass, a cut run included, call the repository's cause command (cc-cmds: `make check-push-cause`) and read `마지막=` on its `원인 셈 — …` line. Its `코드=<n>/<max>` and `부하=<n>/<max>` count this commit's attempts in this run, each against its own cap, and its `원인 — <항목>: …` lines give each item's cause.

- **A run that checked nothing, whatever `마지막=` reads** — the base could not be fetched, the clone or the tested tree could not be made, the call was refused, or the run was cut before it began (cc-cmds: an output with no `check-push: 시험 트리 — ` line, or make's last line `Error 2` or `Error 4`, never make's own exit code). It says nothing about the commit or the load, so write no load wait record. Correct a refused call, otherwise fetch the base, and run the check once more. When that run checks nothing either, do not push: write the halt record of a check that still fails (`분류: precondition-failed`), with `검사 시작 못 함` as its `<항목>`.
- **`마지막=코드`, `마지막=없음`, `마지막=도는 중`, or a repository whose check has no such command** — the rules below, as they stand. An item whose own `원인` line reads `부하` is not this change's failure there either.
- **`마지막=부하`, and the `부하=` count below its cap** — the host was saturated, so this run says nothing about the commit. Do not run the check again in this session, fix nothing and revert nothing. Write the load wait record below and end the turn: the run checks the same commit again once the load has fallen.
- **`마지막=부하`, and the `부하=` count at or past its cap** — do not push. Write the halt record of a check that still fails.

**One exception, once a stage.** A first implementation or a base resolution that can quote one line of the failing output and one line of its own change and explain the defect with the two may fix it inside the declared files although the cause reads `부하`, and check the new commit. It is not for an assertion on elapsed time or on order. When the new commit's check ends on `부하` too, fix nothing more and write the load wait record. A stage dispatched with `재검사:` does not use it.

- **Exit 0 with `부하 실패 뒤 통과 — <항목>` lines** — an earlier check of this commit failed on that item under load, and this one passed it. Copy each such line verbatim onto the `**시험 범위**` line, then push. `부하 실패 <절 id>` on the same line is another thing: a section that failed and then passed alone inside one test-gate run (`판정=부하통과`).
- **Exit 0 with `무관 실패 — …` lines** — the base gives the same failures and the pull request's CI runs those checks again. Copy each such line onto the `**시험 범위**` line and go on to the push. Revert nothing for them.
- **Exit 1, or a cut run whose output has a `실패 확정` line for an item with no `무관` verdict** — do not run the check again on the same commit; an item cut before its verdict is judged from the output. Read its `무관 판정 — <항목>: …` lines. An item that reads `미확인 · 베이스 통과 · 재실행 실패` is this change's failure when its cause reads `코드` or the check prints none: a first implementation or a base resolution fixes it inside the declared files and checks the new commit; a fix cycle takes the one revert below. In a repository whose check prints no such line, write `무관 판정 없음 — 이 레포의 검사가 내지 않음` where a verdict line is asked for, and judge from the output whether the change made the failure.
- **A failure left after that, an `앞선 실패 — …` line no person's answer covers, or a run that did not finish (`미완`, or cut) with the `코드=` count at its cap** — the third such run where the check prints no count — do not push. Write the halt record below. A pass that carries an `앞선 실패` line is not a pass: the same commit failed there before, and only a person settles that.

**The one revert of a fix cycle.** When the pre-push check or a chosen section fails and the failure narrows to one item's fix commit, undo that commit with one `git revert` commit, record the item as `수정 불가 — push 전 검사 실패: <check name>`, and run the failed check once more on the new commit. This revert commit is not the one commit the fix check allows. Do not fix the failure and run again. When the failure does not narrow to one item, or the second run fails too, write the halt record.

**The load wait record.** Its path and envelope are every halt record's; these fields are fixed, because the gate reads them:

- `**분류**: precondition-failed`; `**스텝**` is `push 전 검사 부하 대기 — <항목 또는 미완>`, beginning with that literal.
- `**질문 문면**` says that the same commit is checked again once the host's load has fallen.
- `**관측 상세**` is, one to a line, `커밋=<40-hex sha of HEAD>`, `이어 갈 일=<첫 구현|수정 사이클|베이스 해소|CI 수정|리드 수정>`, `절=<id,…|없음>`, `목표=<이름,…|없음>` — the sections and goals this check was handed — then the `원인 셈` line and the `원인` lines verbatim. A lead fix adds its per-item result lines (`review-unattended`, the lead fix mode). A stage dispatched with `재검사:` copies `이어 갈 일`, `절`, `목표` and the per-item lines of the record it was handed. It writes no plan, edits no design document and runs no start disposition or end obligation, and a halt on a HEAD, tree or record it cannot take puts what it read in `**관측 상세**`.
- `**선택지**: (없음)` and `**추천**: (없음)`, exactly so; no `**추천 근거**`, no `**선택지 리스크**` and neither confirmation field, since the gate measures the load itself.

Nobody is asked: the routing shift dispatches the check again (`recheck_next[]`). In a fixed-graph run, which has no shift, a person answers the record with `원인 해소 후 재개`, and the session it is re-attached to runs the check once on the same commit and reads its end by this section.

**The halt record of a check that still fails.**

- `**분류**: precondition-failed`; `**스텝**` is `push 전 검사 실패 — <항목>`, beginning with that literal.
- `**질문 문면**` names the failed or unfinished items and quotes the tail of their output.
- `**관측 상세**` is `커밋=<40-hex sha of HEAD>`, then the `무관 판정`, `앞선 실패`, `미완` and `원인 셈` lines verbatim.
- `**선택지**:` is followed by these four lines, verbatim:

```
- `원인 해소 후 다시 검사` — 같은 커밋에서 push 전 검사를 다시 돌리고, 통과하면 push 로 이어 갑니다.
- `이 세그먼트에서 고친다` — 멈춘 세션이 선언 파일 안에서 실패를 고쳐 새 커밋으로 다시 검사합니다.
- `무관으로 보고 push` — 위험 수용: 실패를 남긴 채 이 커밋을 push 하고 PR 의 CI 결과로 판단합니다. 사람만 고를 수 있습니다.
- `세그먼트 park` — 이 세그먼트를 런 끝까지 내려놓습니다.
```

- `**추천**` is `` `이 세그먼트에서 고친다` `` when any item left reads `베이스 통과 · 재실행 실패`, and `` `원인 해소 후 다시 검사` `` otherwise and whenever the record stands on the `부하=` cap. `**추천 근거**` is `기기 사실:` followed by that item's line, verbatim.
- The risk line is fixed: ``**선택지 리스크**: `원인 해소 후 다시 검사` — 원인이 남아 있으면 같은 실패로 다시 멈춘다 / `이 세그먼트에서 고친다` — 원인이 변경 밖이면 세그먼트와 상관없는 수정이 섞인다 / `무관으로 보고 push` — 실패가 가리키는 결함이 PR 에 들어가고 CI 가 그 검사를 돌리지 않으면 머지까지 드러나지 않는다 / `세그먼트 park` — 이 세그먼트의 변경이 이 런에서 착지하지 않는다``.

Only a person answers this record. The commits stay, so no uncommitted path is left behind, and the `**시험 범위**` line names the failed check and the reverted commit, when there is one.

**Re-attached with a person's answer to it.**

- `원인 해소 후 다시 검사` → fetch the base and run the pre-push check again on the same commit. The answer covers the `앞선 실패` lines of that run, so a pass that carries them is a pass: copy them onto the `**시험 범위**` line and push. One answer buys one check: a failure is read as above, and one that ends on `부하` again is past the cap already, so it writes this same record anew.
- `이 세그먼트에서 고친다` → fix the failure inside the declared files in a new commit, a fix cycle included, and run the pre-push check on it.
- `무관으로 보고 push` → compare HEAD with the record's `커밋=`. When they are equal, push that one commit without a stamp, do not ask `make check-push-verify` to pass, and write `사람 수용 — <항목>` on the `**시험 범위**` line. When they differ, push nothing and write a new halt record.
- `세그먼트 park` → the shift parks the segment and does not re-attach this session.

## Rule D — a root cause outside the declared files

When an item's root cause lies outside the declared files, do not fix around it inside them. An implementation stage first fixes and commits the other items and finishes the fix check and the tests, then stops on that item with a CFI-U3 BT-STOP, naming the file and the evidence in `**질문 문면**`. A lead fix records the item as `수정 불가 — 근본 원인이 선언 파일 밖 <file>`. **`CI-1` is the exception**: a CI failure whose cause lies outside the declared files is not fixed and not a stop — record it as `CI-1 수정 불가 — 원인이 선언 파일 밖 <file>` and go on with the review's items, which keep this rule.

## End-of-turn lines

Every terminal message of a fix cycle — a normal end and a halt alike — carries two lines of their own beside `**시험 범위**`.

- `**수정 항목**` — per item, one of `P?-<k> 수정됨`, `P?-<k> 수정됨 — <the out-of-tree artefact fixed>` or `P?-<k> 수정 불가 — <reason>`; and, per hunk that touches no item, `범위 밖: <file:range> — <why>`. A hunk that makes the same fix on another copy of a changed rule counts as touching that item. `CI-1` reads `CI-1 수정됨` or `CI-1 수정 불가 — 원인이 선언 파일 밖 <file>`, and a hunk that fixes it touches an item, so it is not `범위 밖:`.
- `**자체 점검**` — the branch run, what was fixed, what was not (`선언 밖` included) and `grep 초과`.

The three marks are different things: `범위 밖:` is a fix hunk that touches no item, `선언 밖` is a check finding not fixed because it lies outside the declared files, and `grep 초과` is a place past the thirty-entry list. The driver and the gate read no value from either line. The lead fix's `.lead-fix.md` record keeps its shape.
