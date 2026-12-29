### Stopping one segment for a person

**A stop that belongs to one segment does not end the shift.** At each site the table below names, the segment needs a person and its siblings do not: instead of ending the shift with a `사유=중단` handoff, stop that one segment with a halt record the gate writes, and go on routing the others. A stage that stopped on its own record with options for a person is already held the same way, through `awaiting_halts[]` rather than `shift_halts[]`: write no shift stop for it (「Holding a key whose stage halt waits for a person」).

```
gate.sh act --manifest <매니페스트> --kind shift-halt --target <alias> --segment <id> \
  --cutpoint <token> --surface 읽기 --snapshot-digest <H> --site '<자리>' \
  -- '질문=<사람에게 물을 것, 한 줄>' '관측=<본 것 — 줄 번호, 종료 코드, 게이트 문면>' \
     ['추천=<재시도 | 세그먼트 park | 근거 제출>' '추천 근거=<종류>:<인용>[ / <종류>:<인용>]'] \
     ['귀결 절=<절 id>,<절 id>']
```

`근거 제출` is the recommendation of `종료 절 근거` alone; every other site whose recommendation reads `allowed` takes `재시도` or `세그먼트 park`.

**Name the clauses the park would settle with `'귀결 절=<id>,<id>'`.** Add it when the segment is not merged and a `미정산` termination clause in `clauses[]` cannot be met once this segment is put down — its `문면` asks for this segment's change, or for a stage or execution only this segment leads to. When you are unsure whether a clause leans on the segment, leave it out: a clause left out is asked again later as an evidence request, while a clause put in wrongly is settled `불가능` by the person's park answer. The gate checks every id — a declared clause, not settled, not `"종단 뒤"`, with no open evidence request — and refuses with exit 3 and nothing written when one fails; call again without the field. It refuses the field with exit 2 at `종료 조건 11 판독 불가`, `적용 정산`, `들여온 적용 정산` and `종료 절 근거`, and on a segment whose `segment` row reads `상태=머지됨`. With the field the record gains a `**park 귀결 절**` line, the `세그먼트 park` option and its risk say that the answer settles those clauses `불가능`, and the gate writes one `park 귀결` row for the record last; when that row cannot be written the record stands without it and one warning line says so. A person's `세그먼트 park` answer then carries `귀결 절`, and the settling order closes those clauses on it.

**Hold a key whose stage halt record waits for a person with `park-consequence`.** For each record in `awaiting_halts[]` that has no `park 귀결` row yet, read the record file — `$CC_PIPELINE_RUN_DIR/` before the element's `기록` — and look at its option labels. When one of them is `세그먼트 park`, `보류`, `파킹` or `런 밖에서 처리`, choose the `미정산` clauses that lean on that segment by the rule above, and before the shift ends issue once:

```
gate.sh act --manifest <매니페스트> --kind park-consequence --target <alias> --segment <키> \
  --cutpoint <token> --surface 읽기 --snapshot-digest <H> \
  -- '중단 기록=<그 기록의 절대 경로>' '절=<id>,<id>'
```

Issue nothing when no clause leans on it, or when the record file cannot be read. The gate takes it only from a routing shift, only for a record a person still has to answer that no `중단 답` row names yet, on a key with a `segment` row, and only when exactly one of the record's labels is one it reads as the segment's park; it writes that label into the row as `park 라벨`, and the seat's question shows the consequence on that option. Exit 3 writes nothing: do not issue it again for that record in this shift — a later shift may issue it once more — and its clauses go to evidence requests as before. Exit 2 is your argv.

**At `강제 표면 승인` the gate measures before it writes.** It runs the provenance check itself and writes the record only when the check refuses and every refused path is one an approval can let through; the record then carries one `**승인 대상**: <경로> | <분류> | <베이스 항목> | <승인 항목>` line per path. A path changed on both the base and the branch, a path name no approval row can carry, a check that cannot decide, or an unanswered `강제 표면 승인` record already on the segment is refused with exit 3 and nothing written — then take the refusal's own path (the block row it wrote, or `병합 거절` for a merge) and route the others. Only a person answers `승인`: the seat asks with the question line `surface-approval-preview` prints, the gate checks the shown paths against a fresh measurement and writes the approval rows with the answer.

| `자리` | where it arises | recommendation |
|---|---|---|
| `적용 전제 거부` | 「Merging and applying a segment」: an apply precondition refusal other than the stale remote ref | allowed |
| `병합 거절` | 「Merging and applying a segment」: any other cause of a refused merge; `다음` reads `CI 기존 실패` or `CI 수정 한도`. When the segment already had its one GitHub-grounded rejoin (a `CI 처분` row `처분=재합류`) and the latest `베이스 판정` row still reads `GitHub 상태=DIRTY` at the worktree HEAD, the gate writes the recommendation itself — `세그먼트 park`, on that ledger fact — and adds what it observed to the end of `**관측 상세**`, whatever recommendation the shift passed. When `다음` reads `CI 기존 실패` or `CI 수정 한도`, the record carries a third option, `실패 수용 후 머지`, and a `**CI 수정 head**` line; its `재시도` opens a whole-run rerun round and so spends CI time once more | allowed |
| `push원격불일치` | exit 11 on a push of the segment's branch whose remote disagrees with the worktree | never |
| `도달 거부` | exit 11 on any other act of the segment the segment cannot do without; exit 11 on `act --kind ci-rerun` or `act --kind label-ack` — never a dispatch whose `11` left a `차단=파견 전` row | never |
| `베이스 해소 한도` | the segment's base cannot be resolved within its bound | never |
| `워크트리 기록 없음` | 「Merging a segment and recording it」: no recorded worktree, or one the segment did not work in | allowed |
| `종료 조건 11 판독 불가` | termination condition 11 with the merged tip unreadable, or with a covering review the gate cannot build (`review-line` exit 3). Refused with exit 3 and nothing written once a person's `세그먼트 park` answer and its `park` row stand — condition 11 no longer holds the segment, so go on to the rest of the end procedure | never; a person answers `세그먼트 park` |
| `대상 훅 거절` | 「Pushing and opening a pull request」: the target's own Bash hook refuses an act the segment cannot do without, and the refusal is not one a commit, a remote read or another spelling moves | never |
| `master 수리 불가` | `references/review-next-2.md`: `다음` reads `master 수리 불가` — the segment waits on a base-branch failure no repair run could be started for, and holds that event's representative marker | never |
| `적용 정산` | 「Merging and applying a segment」: `act --kind apply-settle` ended in `park … 정산 판정=필요` or `측정 실패` — on a `적용 준비` no supervisor finished, a `park 적용=불명`, or a `park 적용=사전 실패` carrying `점검=` (the pre-apply check refused the command); the gate may write its own `재실행` recommendation there | never |
| `들여온 적용 정산` | 「Merging and applying a segment」: the segment is in the snapshot's `apply_imported` | never |
| `종료 절 근거` | 「Settling the termination clauses and proposing done」: a termination clause whose evidence neither a read nor a `clause-exec` of this run produced, a `"CI 결과"` clause whose `충족` the gate refused with a line beginning `CI 근거 `, an `"외부 조회"` clause whose `external-read` failed twice, an `"외부 쓰기"` clause whose write ended `종료 코드=1` or whose `재조회` is not `일치`, or a clause on the run's paid-call total while the snapshot's `spend` is `null`, or a paid-call-total clause whose anchor the gate refused as not the last row in two consecutive shifts. A clause whose `근거 시점` is `"종단 뒤"` does not come here: it is settled `이관`, and the gate refuses this site for it with exit 3 | `근거 제출` only; a person answers |
| `리뷰 게시 거절` | `act --kind review-post` exit 3: there is no dedicated write credential and this host's `gh` login could not be read either (not logged in, or expired), the posting account is not the frozen one, the review was already posted and matched, GitHub refused the post (a 4xx), or the post's outcome is unknown (no status line, a 5xx) and no post row was written — the gate's refusal line carried in `관측` says which | never |
| `게시 대조` | `act --kind review-post` exit 3: the review GitHub holds after the post does not match the rendered request, or cannot be read | never |
| `보류 리뷰 선점` | `act --kind review-post` exit 3: the posting account already holds a pending review on the pull request | never |
| `베이스 이동` | written by the gate's base move check alone, never by `act --kind shift-halt` (which refuses the site): the base of a target with no remote moved before or during an act of the segment, standard error holds a line containing `[run][warn] 베이스 이동 — `, and the exit is 11. A stop on the target key `베이스-<별칭>` — the segment record could not be written, or the act named no segment — offers `재시도` alone | never |
| `강제 표면 승인` | a review dispatch or the merge act exit 3 whose refusal names the enforcement-surface provenance check (`강제 표면이 좌석 적용 밖에서 바뀜`) — the segment branch changed a rule file, an instruction file, a hook or a project setting outside a seat apply, and no `강제 표면 승인` row lets it through. Use it instead of `병합 거절` for such a merge refusal | never; a person answers |

**The gate writes the record, and its options are the table's.** It writes `"$CC_PIPELINE_RUN_DIR/halt/shift/<id>#<n>.md"` with two options at every site, `재시도` and `세그먼트 park`, and at the two settlement sites the extra ones — `재실행` and `사람 확인 정산` at `적용 정산`, `사람 확인 정산` at `들여온 적용 정산` — and `승인` at `강제 표면 승인`, `실패 수용 후 머지` at `병합 거절` when the segment's `다음` reads `CI 기존 실패` or `CI 수정 한도` — the gate reads `다음` again as it writes, and that record's `재시도` reads `다음` again to take the `CI 재실행` branch instead of sending the merge, while `실패 수용 후 머지` (a person's only) sends the merge for the gate to judge by the accepted checks — and a cone `blocked` row anchored on the segment that carries the record's path and digest and lists the segments that depend on it. The gate does not refuse acts on that cone — you hold it — except at site `베이스 이동`, where the gate holds a latch and refuses every act of that segment (every act on the target, when the stopped act named no segment) with exit 11 until the answer comes; its `재시도` answer releases the latch. Either way the snapshot tells every later shift what to hold: `shift_halts[]` has one element per shift stop no answer has reached yet, with its `세그먼트`, `자리`, `기록` and `보류` (the segments its cone holds now). Dispatch, merge or apply nothing on an element's `세그먼트` or on a segment in its `보류` until the answer comes back — the element then leaves `shift_halts[]` and the answer appears in `answered_halts[]` — and route every other segment as usual. Do not write a `park` row or a separate cone block for the same stop — the answer decides between those. A run-scope stop is not in the table: exit 7, a lane or limit wait, the design step's stop and a structural refusal still end the shift with `사유=중단`. The one exception is `종료 절 근거`, which stops no segment: it asks a person for one termination clause's evidence, and the paragraph on asking at that site, further down this file, gives its form.

**Recommend only from what a file says.** Pass `추천` with `추천 근거` only when the interview record (`인터뷰 기록`), the manifest's authorization (`매니페스트 인가`) or the target's `CLAUDE.md` (`상시 지침`) settles the choice, each part quoting that file verbatim; the gate looks each quote up with a fixed-string search and refuses the act with exit 3 when one is not there, and it refuses `기기 사실` and any kind it does not know. On that exit 3 call again without the two fields. At a site whose recommendation reads `never`, the gate drops whatever you pass and the record reads `(없음)`. `종료 조건 11 판독 불가` is one of them: its `세그먼트 park` accepts a merge no review covered, so only a person gives it. At `종료 절 근거` the gate takes `근거 제출` and nothing else, and it refuses every answer to that record whose answerer is not a person — the recommendation tells the person which way the evidence points, and never lets the seat answer. Without a recommendation the seat asks a person.

**When the gate cannot write the record** — exit 3 because `halt/shift` is not a real directory at its place, or because a file already sits at the name — write `act --kind blocked -- 스코프=cone 원인=막힘 '앵커 세그먼트=<id>' '사유=교대 정지 기록 불가 — <자리>' '근거=<게이트 문면>'` and go on: that row is in `shift_halts[]` with an empty `기록`, so it is held as above for the rest of the run, and the seat finds the stop in the ledger. Exit 2 is your argv (an unknown site, a missing `질문` or `관측`, a field the gate writes itself); fix it and call once more. Never pass `중단 기록`, `기록 다이제스트`, `자리` or `교대` on a `blocked` row — those are the gate's, and the row is refused with exit 2.

**End the shift only when nothing is left.** After the act, read the snapshot again and route every other segment as usual. When no act remains to dispatch, end with `사유=중단` and put each record's absolute path in `막힌 지점`. The answer comes back as an `answered_halts[]` element and 「Handing on a person's answer to a halt」 item 6 carries it out.

**Ask with `shift-halt` at site `종료 절 근거`**, which stops no segment: pass `--segment -` and name the clause in `절`.

```
gate.sh act --manifest <매니페스트> --kind shift-halt --target <alias> --segment - \
  --cutpoint <token> --surface 읽기 --snapshot-digest <H> --site '종료 절 근거' \
  -- '절=<절 id>' ['실행=A-<8 hex>' | '명령 초안=<argv>' '기대 결과=<한 줄>'] \
     '질문=<그 절이 요구하는 실행·확인, 한 줄>' '관측=<읽은 것과 왜 근거가 되지 않는가>'
```

The gate makes the key `clause-<id>`, writes `"$CC_PIPELINE_RUN_DIR/halt/shift/clause-<id>#<n>.md"` with the options `근거 제출`, `불가능으로 정산` and `불가능으로 정산하고 이어 가기`, and a cone `blocked` row on that key alone, which holds no segment. It refuses with exit 3 a clause whose last `종료 절` row reads `충족`, `불가능` or `이관`, a clause whose `근거 시점` is `"종단 뒤"` (its refusal points at `act --kind clause -- id=<id> 상태=이관`), a second request on a clause whose earlier request still waits for its answer to be carried out, a clause whose `park 귀결` is not `null` (its refusal points at the `park 귀결 — 중단 답 줄 <n>` settling), and a clause a record's `park 귀결` row names while that record waits for its answer or a person's park answer naming it waits for the `상태=park` row; `절` at any other site, or a segment on this one, is exit 2. The element's `요청` names the open record, and 「Handing on a person's answer to a halt」 item 6 carries out its answer.

**Ask about the clauses a parked segment leaves unmet in one request.** When a segment is parked without a merge — the run parked it, or a person's park answer carried no `귀결 절` for the clause — list every clause that park leaves unmet in one call, with one clause too:

```
gate.sh act --manifest <매니페스트> --kind shift-halt --target <alias> --segment - \
  --cutpoint <token> --surface 읽기 --snapshot-digest <H> --site '종료 절 근거' \
  -- '절=<절 id>,<절 id>' 'park 세그먼트=<세그먼트 id>' \
     '질문=<그 세그먼트 없이 이 절들의 결과를 남길 수 있는가, 한 줄>' '관측=<park 의 까닭과 읽은 것>'
```

- **Which clauses.** Those whose `문면` asks for that segment's change, or for a stage or execution only that segment leads to. When you are unsure whether a clause leans on the segment, leave it out and ask about it alone, with no `park 세그먼트`. A clause two parked segments leave unmet goes into the request of the one the ledger parked first.
- **What the gate does.** It keys the record `clause-<id>` on the first of the clauses in the manifest's order, whatever order you wrote, and puts every clause's id and `문면` in the record; the answer applies to all of them. It checks each clause as above, and one that fails refuses the whole call with exit 3 and nothing written, naming the clause: leave that clause out and call once more. It also refuses with exit 3 a segment that is merged or whose last `상태` is not `park`, and a list too long for one row — split that list into two calls. A list without `park 세그먼트`, an empty item or a clause named twice is exit 2.
- **A segment that resumes withdraws the request.** Once a later `segment` row gives the segment a `상태` other than `park`, the clauses read `미정산` with `요청` empty, the seat no longer asks, and the gate refuses a late answer. Parking it again does not bring the request back: ask anew when the settling order comes to those clauses. A clause that another segment, still parked, also leaves unmet is asked about once more, in that segment's request.

**A clause bound to `근거 실행=bash scripts/test-gate.sh --sections` lets the suite pick its own sections**, for that shape's execution only; any other shape in the same `근거 실행 목록` runs as bound. Do not run the selector yourself: take `<before>`, the full 40-hex first parent of the merge commit the clause judges (the last merge `clause-exec` checks out when the segment's tree is not fixed), and issue once `act --kind clause-exec --segment - … -- 절=<id> 분리=예 bash scripts/test-gate.sh --sections 선택=<before>`. The checked-out tree's selector picks the sections — all, in lanes, on `전량` or when it cannot judge. Settle `충족` with `근거=실행 A-…` when the row reads `종료 코드=0` and its output holds `test-gate: 선택기 판정 — 돌릴 절 없음` or a total line `test-gate: <n> passed, 0 failed` with `<n>` above 0; a `종료 코드=0` row holding neither does not match: take way 2 of `references/termination.md`.

**A clause whose `변경 범위` is not `null` runs its bound shape on the files the merges changed.** For every merge of the clause's target the ledger records (a `segment` row reading `머지됨` or `완료` with a `머지 커밋`), run the command below through `exec … --surface 읽기`, one `':(glob)<pathspec>'` per word of `변경 범위`. Sort the union with `LC_ALL=C sort -u`, append the paths after the bound shape, and issue `clause-exec` with `분리=예` and no `트리=`.

```
git -c core.quotePath=false diff --name-only --diff-filter=d <머지 커밋>^1 <머지 커밋> -- ':(glob)<pathspec>' …
```

A refusal beginning `변경 범위 불일치 — ` prints the list the gate expects on stderr, one path per line: issue the same shape once more with exactly those paths. A second such refusal, and every refusal beginning `변경 범위 거절 — `, goes through way 3 of `references/termination.md`.

**A clause bound to the older row `형태=bash scripts/test-gate.sh` runs that shape with the merge's first parent as `CC_GATE_SELECT_BASE`.** A pass that ran no section — the line `바뀐 축의 절 없음` with exit 0 — is not evidence for the clause: ask through way 3 of `references/termination.md` rather than settling it `충족`.

**The arguments of an external read and an external write.** `조회` takes `clickup-task <티켓 id>`, `clickup-comments <티켓 id>`, `jenkins-build --cred <파일> <잡 경로> [<번호>|lastSuccessfulBuild]`, `github-issue <owner/repo> <번호> [--comments]` or `http-get <https URL>` (no `?`, no credential). The body of a `쓰기 clickup-comment` is one single-quoted argument, a `'` inside it written `'\''`; no pipe, redirection, heredoc, `$'…'` or `$( )`.

