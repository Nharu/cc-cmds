# Approval reflection — bringing an approved screen into the design document

The one source for how a person's approval of screens whose wording or structure
differs from the frozen design document moves the document toward those screens.
Two writers read it: the unattended re-convergence `design-reconverge` on the
scope `승인 화면 반영 <시각-판정 중단 기록 절대 경로>`, and the interactive
`/cc-cmds:visual <문서> 구현 승인` phase in the same call that approves. They
point here by path and section heading; they do not copy its text.

After a reflection ends `완료`, the design document is again the one binding
source: the implementation follows the document, and nothing compares the build
with the approved screens as a second truth.

## 입력

- **The drift block.** The sidecar `<base>/docs/visual/{slug}.md` carries one
  `### 설계 문서 어긋남` block, after the `### 화면 <id>` blocks and before
  `### 금지 후보` (`plugins/cc-cmds/skills/visual/references/sidecar.md` §2).
  One line is one difference:
  - `- <화면 id> · <문서 절 제목 축자> · 「<문서 문면 축자>」 → 「<화면 문면>」`
  - a wording the screen removed: `… · 「<문서 문면 축자>」 → (삭제)`
  - a wording the screen added that the document lacks: `… · 「(없음)」 → 「<화면 문면>」`
  - no difference: the body is the one line `없음`.

  Sample data (fake names, numbers, dates) is not wording and is never a line.
- **The measure.** `visual-check.sh drift <설계 문서>` prints
  `어긋남 <n>건 · sha256 <hex>` and exits 0 when the block exists, exits 1 when
  it does not, and exits 2 — printing each such line — when a line's section
  heading is not exactly one heading of the document or its document wording is
  not verbatim inside that section (`「(없음)」` excepted). The helper is called
  by its absolute path as the first word of a `gate.sh exec`, declared
  `--surface 읽기`.
- **The binding between the two.** The unattended path starts only when the
  `**관측 상세**` of the `시각-판정` record the scope names carries
  `설계 문서 어긋남=<n>건 · sha256 <hex>` and `drift` prints the same count and
  the same sha256 now. A difference is a halt with `분류: precondition-failed`
  naming both values: the list the person approved is not the list on disk, and
  a reflection that read it would edit outside what the person approved. An
  exit 2 prints no count line, so it is read against the block: when the
  block's lines are, in number and verbatim, the lines the record quotes, and
  every printed line is one of them, it is not that halt — the block is the
  approved one, and the lines `drift` prints are lines that cannot be applied
  (`## 실패로 보는 경우`), which stay as the document has them. A sidecar
  approved per screen binds by the evidence rule of `## 화면별 승인` instead,
  over the scope screens' lines. The interactive path computes the block, shows it and asks in the same call, so
  the list shown is the list written.
- **The exception list.** The person decides every line in the approval
  itself: the lines they keep as the document has them are the exception list,
  every other line is written as the screen has it. Unattended, the list is the
  attachment of the `승인` answer that opened the reflection: in the run ledger,
  the last `중단 답` row whose `중단 기록` is the record the scope names — a
  copied record's row included, the gate's copy of an earlier run's record —
  read for `첨부=` and `첨부 다이제스트=`; the file's `shasum -a 256` must equal
  the digest, and a difference is a halt with `분류: precondition-failed` naming
  both values. The gate makes two copies. The row of `<스텝>#chained-<런>.md` is
  a `중단 답` row; the row of `<스텝>#approved-<런>-v.md`, or of
  `<스텝>#approved-<런>-v-<n>.md` for an older record, is the `승인 이월` row
  with `결과=들임` whose `중단 기록` is that copy, and it carries the same
  `선택지`, `화면 판정`, `첨부` and `첨부 다이제스트` fields. For a record so
  named, that row is the answer row wherever this file says the answer's
  `중단 답` row. When a `승인` or `화면별 판정` answer opened the reflection, a
  record with a row in neither series is a halt with
  `분류: precondition-failed`, never an empty exception list; a carried
  `결정 첨부 후 다시 반영` takes its list from the card's attachment instead
  (`## 운반 답 재진입`). Each `- <line>` of the file with `문서대로 둠` under it
  is one exception. A row with no `첨부=` means no exception, and so does a
  `승인` row whose record carries no `**어긋남 예외 후보**` field or reads `없음` —
  a record written before the field — even when a carried or copied row holds
  an attachment. Interactive, the list is
  the sidecar's `**어긋남 예외**` line (`sidecar.md` §2): `줄 <k>` numbers into
  the block, or `없음`; no line means no exception. Neither seat reads the
  other's source: an unattended reflection never reads an `**어긋남 예외**`
  line, and an interactive one never reads an answer's attachment.
- **What `<k>` counts.** In a halt record (`**어긋남 예외 후보**`, the marker
  lines) and in the reflection record, `<k>` is the line's number in the whole
  drift block, counted from 1. In a screen's own `**어긋남 예외**` line it is
  the number among that screen's drift lines alone. The attachment carries no
  number: its lines are matched by their verbatim text.
- **Kept-line answers.** Every surface that asks which lines stay as the
  document has them — the question form's second question, the seat's plain
  input on its fallback, and the interactive approval's step 6 — reads the
  answer by one rule. An empty answer is no answer: ask again. `고를 줄 없음`
  chosen together with a line, a number that is not a candidate's `<k>`, or
  free text that is neither numbers nor `없음` is asked again too, saying why.
  Only `고를 줄 없음` alone, or `없음`, means no exception: every drift line is
  written into the design document as the screen has it. A number input is
  asked with the candidates' `줄 <k> — <줄 축자>` lines shown right before it.
  The same answer gives the same exception list on every surface.
- **The machine judgment.** Which lines a section rule or a screen-less
  slice's planned wording holds as the document has them is
  `visual-check.sh drift-disposition <설계 문서>` 's to say, never this
  writer's: one line per drift line, `<k>\t<처분>\t<줄 축자>`, `<처분>` one of
  `금지 절 — <절 제목>`, `화면 없는 슬라이스 문면 — 슬라이스 <id>`,
  `요구 결정 절` and `수정가능`. Unattended, call it with
  `--run-dir <RUN_DIR> --ledger <the run ledger> --manifest <the manifest>` so
  it can read failure 4; interactive, without them. Called through the gate,
  `--surface 읽기`.
- **The scope is the block's lines and nothing wider.** A difference the block
  does not list is not reflected; the unattended implementation's binding-tier
  stop catches what is left. That the list is complete rests on the publishing
  stage's judgment and on the person who read it at `시각-판정` — a known limit,
  since nothing extracts the differences between a screen and the document
  mechanically.

## 화면별 승인

A sidecar whose `### 화면 <id>` blocks carry `**화면 승인**` lines — and no
document-level `**구현 승인**` — is approved per screen, and a reflection
reflects per screen:

- **The scope is screens.** The screens in scope are those the answer that
  opened the reflection approved — the `화면 판정` field of its `중단 답` row,
  or its `선택지=승인` given to every target screen of its record when the row
  has no field — whose `**화면 반영**` reads `대기`. On a carried
  `결정 첨부 후 다시 반영` answer, the screens are read from the answer row of
  the `시각-판정` record its stop record's scope names, and a screen reading
  `실패` is in scope too. No screen in scope means nothing to reflect.
- **The lines are the scope screens' lines.** Only drift lines whose first
  field is a scope screen are reflected; another screen's line is left alone.
  Unattended, the exception list is the `## 첨부 결정` lines of the answer's
  attachment that name a scope screen, and nothing else; interactive, it is
  each scope screen's own `**어긋남 예외**` line, and nothing else (`## 입력`).
- **The evidence is the scope screens' lines, verbatim.** The record's
  `설계 문서 어긋남=<n>건 · sha256 <hex>` piece, left out when another screen's
  reflected line no longer stands in the document, measured the whole block, and a
  later record of the same run rewrites the block for its own target screens —
  the revision of another screen the same answer asked for included — so no
  rule of this file compares that piece on this sidecar. Run
  `visual-check.sh drift <설계 문서> --screens <the scope screens>` through the
  gate (`--surface 읽기`) instead: it prints the scope screens' lines and exits
  0, prints only those of them it could not find and exits 2, or exits 1.
  - Exit 0 → the printed lines are, in number and verbatim, the drift lines of
    the scope screens that the record's `**질문 문면**` quotes, and each scope
    screen whose `**화면 반영**` reads `대기 — 어긋남 <n>건` has `<n>` of them.
    Anything else is a halt with `분류: precondition-failed` naming both lists:
    the lines the person approved are not the lines on disk.
  - Exit 2 → read the block's lines of the scope screens instead. When they
    are, in number and verbatim, the lines the record quotes for those screens
    and every printed line is one of them, the printed lines are lines that
    cannot be applied, carried to the Edit step as an exit 2 is under
    `## 재수렴 범위`. Otherwise the same halt.
  - Exit 1 → the same halt.
- **The end is written per screen.** Each scope screen's `**화면 반영**` takes
  `완료` or `실패 — <사유>` in place of `**문서 반영**`; other screens keep theirs.
- **The predicate is the scope screens'.** Every check this file makes with
  `visual-check.sh approval` is made with `--screens <the scope screens>`.

A sidecar with only a document-level `**구현 승인**` line is reflected as the
rest of this file says.

## 고칠 수 있는 절

A line is reflected by rewriting its document wording to the screen wording, and
only inside these sections:

- `## 합의된 아키텍처`;
- the decision sentences of `## 주요 결정사항과 근거`;
- the entries of `## 미해결 이슈 / 트레이드오프` whose `상태` is `해결`.

A decision sentence that changes keeps the superseded sentence in the same
place, as the re-convergence's Step 3 does on every scope that records one, so a
citation aimed at the old wording still lands. A `→ (삭제)` line removes the
wording from its sentence; a `「(없음)」` line adds the screen wording to the
section the line names.

**`## 팀이 정한 요구 결정` opens to a line read `화면대로 고침` only.** A line
of the two classes the person may keep — a line that touches the
requirement-decision section (failure 5) and a collision with another binding
decision (failure 2) — that the exception list does not keep may change that
section too, in these forms and no other:

- **A sentence that changes.** Rewrite the colliding binding sentence — in that
  section or in one of the three above — to read with the screen wording, and
  end it with ` (대체된 문장: "<원래 문장>")`, the original sentence verbatim
  inside the double quotes.
- **A `「(없음)」` line.** Add a new item `### 요구 결정 <n>. 승인 화면 <화면 id> 반영`
  carrying the four fields of a requirement-decision item. `<n>` is the largest
  existing `### 요구 결정 <n>.` number of the section plus one; the item goes
  right before the `### 확인된 요구와의 대응` block, or at the end of the section
  when there is no such block. `**정한 것**` holds the screen wording verbatim;
  `**기록과의 관계**` reads `승인 화면 — <화면 id>`; `**근거**` names the approved
  screen id and the approval that decided the line (the answered `시각-판정`
  record's name, the interactive approval line's time, or, for a record an
  earlier attempt left, the attachment's or the stop record's name); `**버린 대안**` reads
  `반영 전 문서 문면 — 사람이 화면 문면을 골랐다`. Lines of one screen may share
  one item.

A colliding sentence that stands in a forbidden section (`## 구현 슬라이싱`,
`## 구현 시 검증 항목`, `## 베이스 제약`, `## 시각 정합 기준`, `## 검증 기록`)
makes the line one of failure 3, kept `문서대로 둠 — 금지 절`. Never touch
`## 팀이 정한 요구 결정` but by the exception above, and never touch
`## 시각 정합 기준`, `## 검증 기록` or any other section outside the three.

## 실패로 보는 경우

Every one of these is judged on the working copy, before anything is published.
**None of them stops the reflection: each one says how a line is disposed.**
Failures 3 and 4 and a line that cannot be applied keep the line as the
document has it, with that reason. Failures 2 and 5 write the line as the
screen has it, by the exception of `## 고칠 수 있는 절`, unless the person kept
it. Failure 1 (S1–S4) is no reason to stop a line that is written as the screen
has it: the person decided that line in the approval. The checks on the whole
document — the binding of `## 입력`, the document hash, the lock, a card's
digest — still stop the attempt before the publish, as `precondition-failed`.
The next attempt still does not start from an earlier stop record's
`사전 sha256`: a screen-less slice's implementation stage may write the same
document meanwhile, so a carried answer measures its baselines again
(`## 운반 답 재진입`, step 2).

1. **S1–S4 unmet** — the adoption criteria of `design-reconverge` Step 3.
2. **A collision with another binding decision** — the screen wording would make
   another binding sentence of the same document read otherwise.
3. **A forbidden section** — the line can be reflected only by changing
   `## 구현 슬라이싱`, `## 구현 시 검증 항목`, `## 베이스 제약`,
   `## 시각 정합 기준` or `## 검증 기록`.
4. **Wording a screen-less slice planned or merged** — the line's document
   wording is quoted verbatim in the slice body (that slice's section of
   `## 구현 슬라이싱`) of a segment with no screens that holds a `plan_sha256`
   row or a merge row in the run ledger. The ledger row says which segment
   planned or merged; the verbatim quote in the plan's input says which wording
   is that segment's.
5. **A line that touches the requirement-decision section** — any one of: (가)
   the line's section heading is `팀이 정한 요구 결정` or a subheading under that
   section; (나) the line's document wording stands verbatim inside the
   `## 팀이 정한 요구 결정` section; (다) reflecting the line would make a
   sentence of that section read otherwise, so the document contradicts itself
   unless that sentence changes. A line the person did not keep is reflected
   by the exception of `## 고칠 수 있는 절`, the replaced sentence kept beside
   it.

Failure 2 goes the same way: a collision line the person did not keep is
reflected together with the sentence it collides with (`## 고칠 수 있는 절`),
unless that sentence stands in a forbidden section.

**A line that cannot be applied**: before editing a line, check that its
document wording stands verbatim inside one of the sections it may change. It
does not when the wording sits in a section that cannot be changed (such as
`## 시각 정합 기준`), or when another write removed it from the document after
the approval.

**The order of a line's disposition.** Each drift line takes the first of
these that holds:

1. `drift-disposition` prints `금지 절 — …` or `화면 없는 슬라이스 문면 — …` for
   it, it cannot be applied, or writing it reveals a colliding sentence in a
   forbidden section → `문서대로 둠 — 금지 절`, `문서대로 둠 — 화면 없는 슬라이스 문면`
   or `문서대로 둠 — 적용할 수 없는 줄`. This comes first so a line the
   machine holds keeps its own reason even when the person also kept it.
2. The exception list names it → `문서대로 둠 — 사람 예외`.
3. Otherwise → `화면대로 고침`, inside the sections `## 고칠 수 있는 절` lists
   and, for a line of failure 2 or 5, by its exception.

Lines whose verbatim text is the same take one disposition, the first line's.
Never drop a line of the approved list silently — a line kept as the document
has it is named with its reason in the reflection record (`## 반영 기록`) —
and never edit a section the list may not change to make a line fit.

## 첨부 결정

The decision rides the `승인` answer. Its attachment names the lines the
person keeps as the document has them; every line it does not name reads
`화면대로 고침` and takes the order of `## 실패로 보는 경우` — failures 2 and 5
included, which are written by the exception of `## 고칠 수 있는 절`.

- `문서대로 둠` — the line leaves the reflection; the implementation builds it
  as the document has it and stops for nothing.
- `화면대로 고침` — the line is reflected, inside the sections it may change.

**The attachment's form.** `첨부=<기록>.answer.md` — the answered `시각-판정`
record's path with `.md` replaced by `.answer.md` — holding `## 첨부 결정` and
then, for each kept line, the line `- <줄 축자>` and under it `문서대로 둠`. The
gate takes it only when every line is one of the record's
`**어긋남 예외 후보**` and every decision `문서대로 둠`, and takes none for a
record with no candidate. A `승인` with no attachment keeps no line. On a
record that names its `**대상 화면**`, lines `화면 <id>: <요청 문면>` may stand
before `## 첨부 결정`: each sends another approved screen back to the publish
stage, and the reflection reads none of them as a kept line.

**A record an earlier attempt left.** Earlier reflections stopped on a record
only a person answers, `결정 첨부 후 다시 반영`, whose attachment named the
block's lines each with `문서대로 둠` or `화면대로 고침`. When such an answer is
carried, its `문서대로 둠` lines are the exception list and every other line
takes the order above; the attachment is read at step 4 of
`## 운반 답 재진입`.

## 쓰기 순서

1. **Working copy.** Every edit rides one working copy of the document.
2. **Publish.**
   - Unattended: the re-convergence's working copy and its `doc-tidy.py
     publish` under the document lock (`design-reconverge` Step 3), its hash
     checks included.
   - Interactive: compare the document's `shasum -a 256` before taking the copy
     and again right before publishing; a difference stops the reflection
     without writing `실패` and leaves the sidecar as it is. While an unattended run on the same document is alive, do not reflect
     interactively at all — the run's re-convergence is that document's
     reflection: show the run id and stop before taking the working copy, the
     document unedited and the sidecar as the approval write left it. Alive
     is one signal: among the authorization records under
     `<base>/docs/pipeline-grant/` whose header `owner-doc=` is this document's
     key, take the latest `## 인가 <run-id>` block; its run is alive while its
     run directory `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/<run-id>`
     holds no `done` file yet. Never read it from the sidecar's
     ` — 사람 답` tail, which an ended run leaves behind. An abandoned run with
     no `done` reads as alive too; whether to end it is a person's call. The
     interactive publish takes no `lockf` of the unattended side — a known
     limit. The comparison is the one the unattended path makes, so it adds
     no new rule and keeps one writer from overwriting another.
3. **Sidecar, once.** Rewrite `**문서 반영**` to
   `완료 — 문서 sha256 <사후 64 hex>` — unattended with the tail
   ` — 사람 답 <기록 파일 이름>` of the `시각-판정` record the scope names,
   interactive with no tail — and `**설계 문서 구속 다이제스트**` to the value
   `visual-check.sh pin <설계 문서>` prints over the published document. `pin`
   writes the binding copy `<base>/docs/visual/binding/{slug}.txt` and prints
   its digest in one step; the old digest would read the approved screens as
   stale. When `pin` exits 2 it prints no digest: write no sidecar, and leave the
   attempt as a sidecar write failure (「A cut after the publish is not a
   failure.」 below). Write the sidecar in its atomic form: a temporary file in
   the same directory, then one whole-file replace. No other byte of the sidecar
   changes.
4. **No failure line.** A reflection writes no `실패` line: a line it cannot
   write is kept as the document has it and named in the reflection record.
   When every line is kept, publish nothing and write step 3 with the
   document's hash as it stands. `실패 — <사유 한 줄>` is a value an earlier
   attempt wrote, still read; its reason never contains ` — 사람 답 `,
   because readers read the tail from the line's last ` — 사람 답 `.

**A cut after the publish is not a failure.** When the session ends after the
document was published and before the sidecar was written, or the sidecar write
fails, every session that comes back on this scope — a re-attached one, one
started on a re-entry card, a new session the gate let in again under its entry
predicate's condition 4, and one carrying an answer — compares the reflection
record's `사후 sha256` with the document now before it reflects anything. Equal → write only step 3 to the sidecar. Different → it is not this
reflection's document any more; follow the re-convergence's ordinary re-entry
rules. This comparison comes before the re-convergence's re-entry rule that stops
when the document moved after the attempt began.

## 반영 기록

One record per reflection, one line per drift line, `<k>` its number in the
block:

```text
- 줄 <k> — 화면대로 고침 — <고친 절 제목 축자> · 「<이전 문면>」 → 「<새 문면>」
- 줄 <k> — 문서대로 둠 — <사람 예외|금지 절|화면 없는 슬라이스 문면|적용할 수 없는 줄>
```

and two lines at the end, `사전 sha256: <64 hex>` and `사후 sha256: <64 hex>`.
A record an earlier attempt wrote has the form
`- <고친 절 제목 축자> · 「<이전 문면>」 → 「<새 문면>」`, with a bare `문서대로 둠`
in place of the arrow; its readers read both forms.

The record is written once the working copy's checks have passed, right before
the publish, and its `사후 sha256` is the working copy's: the publish copies the
working copy as it is, so that value is the published document's hash. An
attempt that stops before the publish leaves its record behind, but the hash
does not match the document, so the recovery comparison does not hold and the
next attempt reflects from the start and overwrites the record.

- Unattended: `${CC_PIPELINE_RUN_DIR}/design/{slug}/approval-reflection-<기록 파일 이름>.md`,
  `<기록 파일 이름>` the `시각-판정` record's file name. The morning report reads
  this file.
- Interactive: `<base>/docs/visual/reflection/{slug}.md`. It sits in a
  subdirectory because every `*.md` directly under `docs/visual/` is enumerated
  as a sidecar, and a document whose key ends in `.reflection` would collide
  with that name.

Writes of the record and of the sidecar are declared like the document publish,
`--surface 트리밖쓰기 --reach 런로컬`.

## 운반 답 재진입

A reflection that comes back to the re-convergence on a carried
`결정 첨부 후 다시 반영` — the answer to a stop record an earlier reflection
attempt left — follows this one procedure, in order. It takes the place
of the re-convergence's 「Re-entered with a carried answer」 items, of the
expected hash of its working copy's `checkout --expect` and of the before side of its
Step 4 digest comparison, on this scope only. A carried answer the gate lets
in again under its entry predicate's condition 4 follows it too; a `승인`
answer carries no card and does not — its attachment is read from the
`중단 답` row as `## 입력` gives it.

1. **Card check.** Compare the card's `**기록 다이제스트**` with the sha256 of its
   `**중단 기록**`; a difference is a halt with `분류: precondition-failed`
   naming both values.
2. **Baselines.** Run the recovery comparison of `## 쓰기 순서` first (the
   reflection record's `사후 sha256` against the document now). When it does
   not hold, measure the document's `shasum -a 256` and the gate's
   `binding-digest` now and take them as this attempt's `사전 sha256` and
   `사전 구속 표면 다이제스트`. Never take the stop record's baselines, and never
   refuse the answer because the document moved after the stop: a screen-less
   slice writing the same document meanwhile is the ordinary flow. The hash the
   working copy's `checkout --expect` takes, the digest Step 4 compares and the
   baselines a stop record of this attempt carries are all these values. What
   keeps another write from overwriting a line the person saw is not the whole
   document's hash but the per-line verbatim check (`## 실패로 보는 경우`, a line
   that cannot be applied) and the working copy's hash checks and its
   `doc-tidy.py publish`, which measures the document again inside the lock.
3. **Question comparison.** The question is the same when the `시각-판정` record
   that the stop record's `범위=승인 화면 반영 <기록>` names is still the latest
   `시각-판정 기록` that `visual-check.sh run-state --run-dir <dir>` prints over
   the run directory of the run the answer was given in — the earlier run's
   when the answer was brought over, as the gate's entry predicate reads it —
   and the
   `sha256 <hex>` that `visual-check.sh drift <설계 문서>` prints for the sidecar
   block now equals the one in that `시각-판정` record's
   `설계 문서 어긋남=<n>건 · sha256 <hex>` piece. When `drift` exits 2 it prints
   no sha256, so compare the block as `## 입력` reads an exit 2:
   an exit 2 is the same question when the block's lines are, in number and verbatim, the drift lines that `시각-판정` record's `**질문 문면**` quotes and the piece's `<n>`, and every printed line is one of them.
   On a sidecar approved per screen, the second half of this comparison is the evidence rule of `## 화면별 승인` over the scope screens, in place of the piece.
   A line another write removed from the document after the approval exits 2 this
   way, and the reflection keeps it as `문서대로 둠 — 적용할 수 없는 줄`. When the question is
   the same, apply the answer, even when a recomputed reason or line list reads otherwise than the
   stop record's `**질문 문면**`. Otherwise do not apply it: halt with
   `분류: precondition-failed`, the card's path in its `관측 상세`.
4. **Attachment.** Read `첨부=<기록>.answer.md`: its `문서대로 둠` lines are the
   exception list, and every other line — a `화면대로 고침` line, a line it does
   not name — takes the order of `## 실패로 보는 경우` (`## 첨부 결정`). With no
   attachment there is no exception.
5. **Reflection.** At the step the record names (`Step 3 승인 화면 반영`), run
   working copy → publish → sidecar in the order of `## 쓰기 순서`. Never rewrite
   the carried record.

## 재수렴 범위

`design-reconverge` reads this section from its Step 2 bullet for the scope
`승인 화면 반영 <시각-판정 중단 기록 절대 경로>`. There is no carrier block: the
evidence is the sidecar's `### 설계 문서 어긋남` block. On this scope the rules
below come before the re-convergence's own halt-step rule, its decision-draft
rule, its write constraints (CFI-6 and Constraints), the hash its working
copy's `checkout --expect` takes, the before side of its Step 4 digest comparison and the
place its Step 5 verdict returns to. The same skill's sub-case for a
kept-drift stop reads `## 사람 둔 어긋남 재수렴` below instead. On a sidecar
approved per screen, `## 화면별 승인` narrows every rule below to the scope
screens: their drift lines alone, the evidence rule of that section in place
of the Evidence bullet's comparison with the record's piece, and their
`**화면 반영**` lines in place of `**문서 반영**`.

- **Evidence.** The record's `**관측 상세**` carries `설계 문서 어긋남=<n>건 · sha256 <hex>`. Run `visual-check.sh drift <document>` through the gate (`--surface 읽기`); when its count or sha256 differs from the record's piece, or it exits 1, halt with `분류: precondition-failed` naming both values. An exit 2 prints only the lines it could not find and no count line, so read the block instead: when the block's `- ` lines are, in number and verbatim, the drift lines the record's `**질문 문면**` quotes and the piece's `<n>`, and every printed line is one of them, that exit 2 is not that halt — the block is the one the person approved, and the lines it prints are lines that cannot be applied — the wording left the document, or its heading did not hold — so carry them to the Edit step below, which keeps them as `문서대로 둠 — 적용할 수 없는 줄`. An exit 2 repeats on every attempt over the same document, so a `precondition-failed` here would stop every attempt on a line the reflection can keep. **The scope is the block's lines and nothing wider**.
- **Exceptions and the machine judgment.** Before the working copy, read the exception list from the ledger's `중단 답` row and its attachment, and run `drift-disposition` with the run's three arguments, as `## 입력` gives them. When `drift-disposition` exits non-zero, read no line as held by it; every line takes the rest of the order.
- **Edit.** In the re-convergence's Step 3 working copy, take each line's disposition by the order of `## 실패로 보는 경우`. Before editing a line read `화면대로 고침`, check that its document wording stands verbatim inside a section `## 고칠 수 있는 절` lists; then rewrite it to the screen wording there, keeping the superseded decision sentence in place as Step 3 does. The re-convergence's Step 3 S1–S4 is not a reason to stop such a line: the person decided it in the approval. The cases of `## 실패로 보는 경우` and a line that cannot be applied are judged on the working copy, before the publish, and each one only disposes its line; when no line is read `화면대로 고침`, publish nothing.
- **Recovery comparison first.** Every entry on this scope — a re-attached session, one started on a re-entry card, a new session the gate let in again under its entry predicate's condition 4, and a carried answer — compares the reflection record's `사후 sha256` with the document now before it reflects anything, as `## 쓰기 순서` (「A cut after the publish is not a failure.」) gives it; equal means the reflection was published and only the sidecar's two lines are left. On a re-entry card this comes before its item 3: when the reflection record (`${CC_PIPELINE_RUN_DIR}/design/{slug}/approval-reflection-<기록 파일 이름>.md`) exists and its `사후 sha256` equals the document's `shasum -a 256` now, write only the sidecar's two lines as `## 쓰기 순서` step 3 gives them, then go to Step 5 with `판정: 재설계 필요`. Only when they differ, or the record is absent, does item 3 halt.
- **The reflection record goes right before the publish, the sidecar after it.** Once the working copy's checks pass, write the reflection record with the working copy's sha256 as its `사후 sha256`, then publish, then write the sidecar's two lines, as `## 쓰기 순서` and `## 반영 기록` give them, the tail ` — 사람 답 <the record's file name>`. The sidecar is the visual sidecar `<base>/docs/visual/{slug}.md`, written in its atomic form.
- **Writes outside the document.** This scope writes three more things, and only these: the visual sidecar's `**문서 반영**` and `**설계 문서 구속 다이제스트**` lines, the binding copy `<base>/docs/visual/binding/{slug}.txt` that `visual-check.sh pin` writes with that digest, and the reflection record — declared `--surface 트리밖쓰기 --reach 런로컬` like the document publish, `pin` called by its absolute path as the first word of the `gate.sh exec`.
- **A reflection now writes no reflection stop and no `실패` line.** Its only stops on this scope are the `precondition-failed` ones before the publish (`## 종단`). The bullets below describe the stop record an earlier reflection attempt left — the record the gate, the routers and the morning report still read, and the answer `## 운반 답 재진입` takes.
- **The reflection stop, a record an earlier attempt left.** Whichever case stopped such an attempt — S1–S4 unmet, a collision with another binding decision, a forbidden section, wording a screen-less slice planned or merged, a line that touches the requirement-decision section, or a line that cannot be applied — its `**스텝**` is not the re-convergence's fixed `Step 3 S<n>` but the one below, and the case goes into the reason. On a failure, the attempt first rewrote the sidecar's `**문서 반영**` to `실패 — <사유 한 줄> — 사람 답 <the record's file name>` (the reason names the case and, for a line that cannot be applied, the line; it never contains ` — 사람 답 `), then wrote the halt record: `**스텝**: Step 3 승인 화면 반영 — 충돌`, `**분류**: gate-unanswerable`, `**질문 문면**` quoting every failed drift line verbatim with its case — and, when a line of failure 2 or 5 is among them, saying that each such line may be answered `화면대로 고침` in the attachment and that only the lines so answered are reflected, into `## 팀이 정한 요구 결정` as well — and one option only:

    ```text
    - `결정 첨부 후 다시 반영` — 사람이 충돌을 푸는 결정을 첨부에 붙이면 같은 런의 라우터 교대가 같은 범위로 반영을 한 번 더 파견한다. 첨부는 어긋남 줄마다 그 줄을 축자로 옮기고 `문서대로 둠` 또는 `화면대로 고침` 을 고른다
    ```

    then, fixed:

    ```text
    **추천**: (없음) — 충돌을 푸는 결정은 사람만 안다
    **추천 근거**: (없음)
    **선택지 리스크**: `결정 첨부 후 다시 반영` — 답이 오기 전까지 화면 슬라이스가 이 런에서 서 있고, `문서대로 둠` 으로 뺀 줄의 남은 차이는 구현 단계의 구속 티어 이탈 정지로 다시 사람에게 온다
    ```

    `**관측 상세**` carries `범위=승인 화면 반영 <the record's absolute path>`, `사전 sha256=` and `사전 구속 표면 다이제스트=` (the re-convergence's 「A halt carries the scope and the Step 1 baselines」), so the carry rules move the scope as it is. There is no hold option: a record left unanswered is the hold. No `**결정 초안**`: only a person answers it, and the decision that resolves its collision is one only a person knows.
- **A failed attempt the carried-answer branch let in, a record an earlier attempt left.** The exception to the one option above. When the scope's record is not a `<S2P 스텝>#<숫자>.md` directly under the attempting run's `halt/` — the copy `<스텝>#chained-<런>.md` the gate made in this run's `halt/` for a carried `승인`, the copy `<스텝>#approved-<런>-v.md` or `<스텝>#approved-<런>-v-<n>.md` it made there for an approval a `승인 이월` row names, or the earlier run's `시각-판정` record for a carried `결정 첨부 후 다시 반영` — and the attempt stops on one of the five failures or a line that cannot be applied, the stop carries the same `**스텝**`, `**분류**` and `**관측 상세**`, but writes `**선택지**: (없음)` and no `**추천**`, `**추천 근거**` or `**선택지 리스크**` line. A person's answer to that record passes the entry predicate in no run: answered in this run, the `결정 첨부 후 다시 반영` branch refuses it because the record's name is not `<스텝>#<숫자>.md` (the copy) or the record is not under the answering run's `halt/` (the earlier run's record), and past those two checks the `run-state` latest-record check of its condition 1 refuses it; carried to the next run, it is refused at the same places. `**질문 문면**` gives the failure's reason and says that this record cannot take an answer: once the run has ended, running `/cc-cmds:visual <문서> 구현 승인` again continues the interactive reflection from the document edit. The sidecar's `실패` line was written before the stop, as above.
- **Re-entered with the answer.** A carried `결정 첨부 후 다시 반영` card follows `## 운반 답 재진입`: the card check, the baselines measured now after the recovery comparison, the question comparison, the attachment and the reflection, in that order. The attachment is read there and nowhere else, and a choice is never taken from the answer's `근거`. When no line is read `화면대로 고침`, publish nothing, write `완료 — 문서 sha256 <the document's hash as it stands>` with the tail, and end with the verdict Step 4 computes.
- **Ends outside a normal end and the reflection stop.** A `precondition-failed` before the publish (a moved document hash, `lockf` 75) and an end with no halt record are let in once more on the same answer by the gate. The same end the second time changes nothing this session writes: it does not touch the sidecar, which stays `대기`, it writes no `실패` line and no reflection stop, and a `precondition-failed` before the publish writes only its own record with no option, as the first time did. The gate refuses a third attempt, and the morning report shows `대기 — 반영 재시도 소진` (`## 종단`). This session cannot tell the first such end from the second, so it never writes as if it were the second.
- **The verdict.** A normal reflection ends with `판정: 재설계 필요` and the terminal literal: it is dispatched only on `대기` (one difference or more) and, unless every line is kept as the document has it, rewrites decision sentences or resolved entries, so Step 4's binding-surface digest moves. When every line is kept, nothing is published, the sidecar reads `완료` with the document's hash as it stands, and the run ends with the verdict Step 4 computes. Step 4's rule is unchanged for this scope; what differs is where the verdict returns. The row sits under the visual publishing step's key, not a segment's, so the verdict returns the run to the visual wait, not to segment planning: `판정: 재설계 필요` there voids no segment's plan, the plans of segments without screens stay alive, and the next routing shift reads the approval predicate again and plans the screen slices once it reads `승인 유효`. **The carrier is not written on this path**, and the terminal predicate is the second shape's.

## 사람 둔 어긋남 재수렴

`design-reconverge` reads this section from the sub-case of its `구속 티어 이탈`
scope whose record is a kept-drift stop. The implementation stage no longer
writes such a stop — it builds a kept line as the document has it — so this
section reads a record an earlier implementation attempt left.
Remove every whitespace character from the record's first `**스텝**` value and turn each of `—`, `–`, `‒`, `―` and `−` into `-`; the record is a kept-drift stop when what is left contains `CFI-U3BT-STOP` and, after it, `사람둔어긋남`.
A person chose `재수렴` on drift lines they had left `문서대로 둠`. **The scope
is the lines the record's `**질문 문면**` quotes, nothing wider.** Write each by
the `화면대로 고침` rules of `## 고칠 수 있는 절` — the write may reach
`## 팀이 정한 요구 결정` — without the re-convergence's Step 3 S1–S4.
A line a forbidden section holds (`## 구현 슬라이싱`, `## 구현 시 검증 항목`, `## 베이스 제약`, `## 시각 정합 기준`, `## 검증 기록`), or whose colliding binding sentence stands in one of those sections, is not written: name it and the section that holds it or its colliding sentence in the result; the next implement attempt does not stop on it, but builds it as the document has it and reports it as `문서대로 구현`.
Write nothing to the visual sidecar.

## 종단

How a reflection attempt ends, and what each end leaves, is a closed table: the
sidecar value, the stop record and its option, who writes them, the way the
attempt is let in again and who dispatches that attempt, the document hash the
next attempt starts from, and the morning report line. The writers, the gate,
the routers and the morning report follow it; an end the table does not hold is
not made. A value that is not empty or 「없음」 always names its writer.

「지금 문서로 다시 잰 값」 is the baseline of `## 운반 답 재진입` step 2: the
recovery comparison first, then the document's sha256 and the gate's
`binding-digest` measured now. 「대화형 기준」 is the document sha256 the
interactive reflection measures before it takes its working copy.

The rows 「실패 다섯, 적용할 수 없는 줄」 and 「운반 답 갈래로 들인 시도의
실패」 are ends of an earlier reflection attempt. A reflection now has neither
end — it keeps such a line as the document has it and names it in the
reflection record — and the two rows stay for the records those attempts left,
which a carried answer may still bring.

The row 「실패 다섯, 적용할 수 없는 줄」 is the end of an attempt the entry
predicate let in outside the carried-answer branch (the scope's record a
`<S2P 스텝>#<숫자>.md` directly under the attempting run's `halt/`). An attempt
the carried-answer branch let in that stops on the same cases ends on the row
「운반 답 갈래로 들인 시도의 실패」.

| 종단 | `**문서 반영**` | 정지 기록 | 쓰는 쪽 | 다시 들이는 길 | 다시 파견하는 쪽 | 다음 시도의 기준 해시 | 아침 보고 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 정상 완료 | `완료 — 문서 sha256 <사후>` | 없음 | 반영 재수렴 세션(사이드카 두 줄) | 들이지 않는다 — 술어가 `승인 유효` 로 돌아와 화면 슬라이스가 계획·파견된다 | 없음 | 해당 없음 | `완료`, 어긋남 건수, 반영 기록 경로 |
| 실패 다섯, 적용할 수 없는 줄 | `실패 — <사유>` | `Step 3 승인 화면 반영 — 충돌`, 선택지 `결정 첨부 후 다시 반영` | 반영 재수렴 세션(사이드카 `실패` 줄을 쓴 뒤 정지 기록) | 사람 답 — 같은 런은 `재부착` 라우트의 운반, 앞선 런은 진입 술어의 운반 답 갈래 | 라우터 교대 — 사람 답의 운반(`--carry-answer`) | 지금 문서로 다시 잰 값 | `실패 — <사유>`, 정지 기록, 선택지 `결정 첨부 후 다시 반영`, 답이 없으면 화면 슬라이스가 보류로 서 있음 |
| 운반 답 갈래로 들인 시도의 실패(위 실패 행의 경우) | `실패 — <사유>` | `Step 3 승인 화면 반영 — 충돌`, `**선택지**: (없음)` | 반영 재수렴 세션(사이드카 `실패` 줄을 쓴 뒤 정지 기록) | 들이지 않는다 — 그 기록에 대한 답은 어느 런에서도 진입 술어를 지나지 못한다. 런이 끝난 뒤 `/cc-cmds:visual <문서> 구현 승인` 을 다시 실행하면 대화형 반영이 문서 고침부터 이어진다 | 없음 — 사람의 대화형 다시 실행 | 대화형 기준 | `실패 — <사유>`, 정지 기록, 그 기록에 답하지 말고 런이 끝난 뒤 다시 실행하라는 안내, 화면 슬라이스가 이 런에서 서 있음 |
| 게시 전 `precondition-failed`(원인과 관계없이 분류만 본다 — 문서 해시 다름, `lockf` 75, 카드 다이제스트 다름 등), 첫 번째 | `대기` 그대로(운반 답의 시도면 `실패` 그대로) | 재수렴의 `precondition-failed` 정지(선택지 없음). 사람에게 묻는 기록으로 보고하지 않는다 — 라우터 교대의 반영 분기가 이 기록을 재파견으로 처리한다 | 반영 재수렴 세션(정지 기록만, 사이드카 줄은 쓰지 않음) | 진입 술어 조건 4 를 이 종단에서만 풀어 같은 답으로 한 번 더 | 라우터 교대 — 반영 분기. 운반 답의 시도였으면 같은 답의 운반 | 지금 문서로 다시 잰 값 | `대기`, 다시 들임 |
| 정지 기록 없는 비정상 종료(시간 초과·예산 소진 등), 첫 번째 | `대기` 그대로(운반 답의 시도면 `실패` 그대로) | 없음 | 없음 — 쓰는 세션이 없다 | 위와 같음 | 위와 같음 | 위와 같음 | `대기`, 다시 들임 |
| 위 두 종단의 두 번째 | `대기` 그대로 | 게시 전 `precondition-failed` 이면 재수렴의 그 정지(선택지 없음) — 이 기록도 사람에게 묻는 기록으로 보고하지 않고 재시도 소진으로 보고한다, 비정상 종료면 없음. 사이드카 줄과 사람 전용 정지를 새로 쓰는 쪽은 없다 | 게시 전 `precondition-failed` 이면 반영 재수렴 세션(정지 기록만), 비정상 종료면 없음 | 들이지 않는다 — 진입 술어가 세 번째 시도를 거절한다. 런이 끝난 뒤 `/cc-cmds:visual <문서> 구현 승인` 을 다시 실행하면 대화형 반영이 문서 고침부터 이어진다 | 없음 — 사람의 대화형 다시 실행 | 대화형 기준 | `대기 — 반영 재시도 소진`, 다시 실행 안내 |
| 다른 분류의 정지 기록(반영 정지·`precondition-failed` 밖, 예: `tool-unavailable`) | 직전 값(`대기` 또는 `실패`) 그대로 | 반영 재수렴 세션이 남긴 그 기록 | 반영 재수렴 세션(정지 기록만, 사이드카 줄은 쓰지 않음) | 들이지 않는다 — 진입 술어의 재시도 판정이 분류가 `precondition-failed` 가 아닌 기록에 열리지 않는다. 런이 끝난 뒤 대화형 다시 실행 | 없음 — 사람의 대화형 다시 실행 | 대화형 기준 | `대기 — 반영 중단(<분류>)`, 정지 기록 경로, 다시 실행 안내 |
| 정상 완료인데 사이드카가 `완료` 가 아님 | 직전 값 그대로 | 없음 | 없음 — 세션은 끝났고 게이트는 거절만 한다 | 들이지 않는다 — 진입 술어의 재시도 판정은 정상 종료에 열리지 않는다. 런이 끝난 뒤 대화형 다시 실행 | 없음 — 사람의 대화형 다시 실행 | 대화형 기준 | `대기 — 반영 완료 미기록`, 반영 기록 경로와 그 `사후 sha256`, 지금 문서 sha256, 다시 실행 안내. 두 해시가 같으면 반영은 이미 게시되었으므로 대화형 다시 실행의 `drift` 가 그 줄을 적용할 수 없는 줄로 읽을 수 있다는 것도 적는다 |
| 대화형 반영이 승인 줄을 쓴 뒤(`visual` Step 5 의 6) 사이드카 쓰기(같은 Step 의 8) 전에 멈춤 | `대기 — 어긋남 <n>건`(꼬리 없음) | 없음 | 대화형 세션이 승인 줄과 함께 쓴 `대기` 뿐이고, 그 뒤 쓰는 쪽은 없다 | 무인 쪽은 들이지 않는다 — 진입 술어 조건 1 과 라우터 반영 분기의 꼬리 조건이 꼬리 없는 `대기` 를 거른다. `/cc-cmds:visual <문서> 구현 승인` 을 다시 실행하면 대화형 반영이 문서 고침부터 이어진다 | 없음 — 사람의 대화형 다시 실행 | 대화형 기준 | 라우터 교대가 있는 런은 `대기 — 대화형 반영 중단`, 라우터 교대가 없거나 계획에 시각 발행 스텝이 없는 런은 `대기 — 반영 미파견`. 어느 쪽이든 다시 실행 안내 |
| 반영을 파견할 자리가 없는 런(라우터 교대가 없는 런, 계획에 시각 발행 스텝이 없는 런) | `대기` 그대로 | 없음 | 없음 | `/cc-cmds:visual <문서> 구현 승인` 을 다시 실행하면 대화형 반영이 문서 고침부터 이어진다 | 없음 — 사람의 대화형 다시 실행 | 대화형 기준 | `대기 — 반영 미파견`, 다시 실행 안내 |
| 앞선 런에서 가져온 답 | 앞선 런이 남긴 값(`대기` 또는 `실패`) | 게이트가 이 런 `halt/` 로 복사한 앞선 런의 기록 — 이월한 답이면 `<스텝>#chained-<런>.md`, 근거로만 들인 승인이면 `<스텝>#approved-<런>-v.md`(옛 기록이면 `-v-<n>.md`) | 게이트(기록 복사와 이 런의 `중단 답` 행, `#approved-` 사본이면 `승인 이월` 행). 사이드카는 쓰지 않는다 | 진입 술어의 운반 답 갈래, `#approved-` 사본이면 진입 술어의 `승인 이월` 행 갈래 | 라우터 교대 — 거절된 첫 런 범위 파견이 내준 `--carry-answer <line>` 으로 운반, `#approved-` 사본이면 운반 없이 `승인 근거` 경고로 거절된 같은 파견을 다시 냄 | 지금 문서로 다시 잰 값 | 그 시도의 종단에 맞는 위 행 |
| 앞선 런에서 가져온 답, 운반 거절(종료 코드 18) | 앞선 런이 남긴 값 그대로 | 게이트가 복사한 앞선 런의 기록(답한 채 남음) | 게이트(`blocked` 행). 사이드카와 새 정지 기록은 없다 | 들이지 않는다 — 이 런에서는 시도가 없고, 교대는 `handoff 사유=중단` 으로 끝난다. 화면 슬라이스는 서 있다 | 없음 | 해당 없음 | `blocked` 행의 사유와 그 기록, 화면 슬라이스가 서 있음 |

A second end of the same kind is not a failure of `## 실패로 보는 경우` and is
not asked of a person: the sidecar stays `대기`, nobody writes a `실패` line or a
person-only stop for it, and the morning report shows the spent retry.

The stop record of a reflection never offers a `보류` option: a record left
unanswered is the hold — the screen slices stand in this run, and the record
waits for a person in the morning report.
