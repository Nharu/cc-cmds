#### Reviewing pull requests on a reviewer run

A reviewer run reviews pull requests other people wrote and posts one review on each. It never writes the author's branch: the gate refuses (exit 3) a `git push` or `git commit` on a review-only segment, an `implement` dispatch, a lead fix or `--lead-fix` review, a merge and `gh pr create`. Do not re-dispatch anything to fix a finding — the review's findings go to the author through the posted review and nowhere else.

The snapshot's `리뷰 세그먼트[]` is the read: one element per `리뷰 PR` row, in row order, with `id` (`P<k>`), `대상`, `PR`, `슬러그`, `베이스`, `워크트리` and `상태` (`미계획` before its planning act). **Plan every `미계획` element in this shift, in order, with three calls**, and dispatch its review at once — reviews of different pull requests run side by side within the lane bound:

1. `gate.sh exec … --target <대상> --surface 워크트리쓰기 --reach 협업 -- git fetch origin +refs/pull/<PR>/head:refs/cc-review/<run id>/<id> +refs/heads/<베이스>:refs/cc-review/<run id>/<id>-base`. **When it exits non-zero, try the pull request's head branch before parking** — a remote may not advertise `refs/pull/<PR>/head` for an open pull request:
   - 1a. `gate.sh exec … --target <대상> --surface 읽기 --reach 협업 -- gh pr view <PR> -R <슬러그> --json state,isCrossRepository,headRefName,headRefOid`, with `<슬러그>` the element's `슬러그`.
   - 1b. Only when 1a reads `state` `OPEN` and `isCrossRepository` `false`: `gate.sh exec … --target <대상> --surface 워크트리쓰기 --reach 협업 -- git fetch origin +refs/heads/<헤드브랜치>:refs/cc-review/<run id>/<id> +refs/heads/<베이스>:refs/cc-review/<run id>/<id>-base`, with `<헤드브랜치>` 1a's `headRefName`. On exit 0 go on to call 2.
   - Anything else — 1a fails, a state other than `OPEN`, a pull request from a fork, or 1b fails — parks the segment (below). A fork's head branch lives in another repository, so there is no other ref to fetch it by.
   - 1c. Only after call 3 refuses with the stale-ref wording (below): `gate.sh exec … --target <대상> --surface 워크트리쓰기 --reach 협업 -- git fetch origin +<커밋 id>:refs/cc-review/<run id>/<id> +refs/heads/<베이스>:refs/cc-review/<run id>/<id>-base`, with `<커밋 id>` the metadata head the refusal names (`커밋 id <sha> 로 다시 받습니다`). It fetches that commit itself, so what lands is the head the gate read, for a pull request from a fork too.
2. Read `gate.sh exec … --target <대상> --surface 읽기 -- git worktree list --porcelain` first. When it has the line `worktree <워크트리>` — the element's `워크트리` as it is — remove that worktree with `gate.sh exec … --target <대상> --surface 워크트리쓰기 --destructive -- git worktree remove --force <워크트리>`: an earlier shift ended between calls 2 and 3, or the head moved, and no review has started there. Then `gate.sh exec … --target <대상> --surface 워크트리쓰기 -- git worktree add --detach <워크트리> refs/cc-review/<run id>/<id>`. When the list has no such line and call 2 still fails because a directory sits at that path, park the segment, say so in the `blocked` row, and leave the directory where it is.
3. The plan row, which pins the pull request's head:

   ```
   gate.sh act --manifest <매니페스트> --kind segment --target <대상> --segment <id> \
     --cutpoint 커밋 --surface 읽기 --snapshot-digest <H> --review-pr \
     -- 상태=계획됨 워크트리=<워크트리>
   ```

   The gate reads the pull request's current head from GitHub's pull request metadata (`headRefOid`) and uses `refs/pull/<PR>/head` only to judge whether that ref is stale. It writes `종류=리뷰전용 고정 헤드=<sha> 베이스 sha=<sha>` only when the metadata head equals the worktree's HEAD, with `헤드 출처` (`PR ref`, `헤드 브랜치` or `PR 메타`), `PR 메타 헤드` and `PR ref 헤드` beside them. **On exit 3 saying the head moved (「현재 헤드 <sha> 가 워크트리 HEAD … 와 다릅니다」), take calls 1, 2 and 3 again once, in that order**: call 1 in the form that succeeded in this shift (the pull request ref, 1b, or 1c), then call 2 — whose list read finds the worktree and removes it — then call 3. **On exit 3 saying the pull request ref is stale (「refs/pull/<PR>/head <sha> 가 PR 메타 headRefOid <sha> 보다 낡았습니다」), take 1c once with the commit id that refusal names, then calls 2 and 3.** The two retries are counted apart: a stale-ref refusal after the head-moved retry still takes its one 1c. The fetch moves `refs/cc-review/<run id>/<id>`, and the worktree is made again at it rather than moved: until the plan row is written the segment has no row, so the gate runs every call in the target's main worktree, a `--segment` call included, and a checkout issued there moves the person's main checkout instead of the review worktree. **A segment that cannot be planned is parked, not halted** — a second head-moved refusal, a 1c that fails or a call 3 that refuses again after it, any other exit 3 of call 3, or a call 1, 1b or 2 that fails: write `act --kind segment --target <대상> --segment <id> -- 상태=park 워크트리=<워크트리> 선행=없음` and a `blocked` row whose `사유` names what was observed, by the first of these that applies:
   - 1a read a state other than `OPEN`: `PR 상태 <state> — 리뷰하지 않음`;
   - 1a read a pull request from a fork: `포크 PR 이고 refs/pull/<PR>/head 를 가져오지 못함(rc=<n>) — 대체 경로 없음`;
   - 1a failed: `refs/pull/<PR>/head fetch 실패(rc=<n>) · PR 메타 판독 실패(rc=<n>)`;
   - 1b failed: `refs/pull/<PR>/head 와 refs/heads/<헤드브랜치> fetch 모두 실패(rc=<n>, rc=<n>)`;
   - 1c failed: `refs/pull/<PR>/head 가 PR 메타 헤드 <sha> 보다 낡았고 커밋 id fetch 실패(rc=<n>)`;
   - call 3 refused again after 1c: `커밋 id 로 다시 받은 뒤의 계획 거절 — <거절 첫 줄>`;
   - call 2 or call 3 failed: that call, its exit code and the first line of the gate's refusal.

   Its `근거` carries the first error line of the command that failed and 1a's answer when one came back. Write only what a call showed: a cause no call observed — a closed or deleted pull request, a deleted branch — is not a reason. The gate takes a `park` as the first row of a `리뷰 PR` segment that has no planning row, and `shift-halt` cannot stop a segment that has no row at all.

**Dispatch the review from `gate.sh review-line` unchanged** (「Spelling a review dispatch」), with `--trigger '첫 리뷰'`. For a review-only segment the line names the pull request's URL instead of a branch and carries `--base-sha <베이스 sha> --pr-head <고정 헤드> --depth <깊이> --post-ready`; the stage's session starts in the target's main worktree, and it reads the detached worktree through acts carrying `--segment`, which run there. Record its `cycle` row as for any review. A review that ended `정상 완료` stays in the snapshot's `cycle_due[]` until that row lands, and the gate refuses the segment's next review dispatch (exit 3) meanwhile (「Routing a segment after its review ends `정상 완료`」).

**When `다음` reads `게시`, post the review** — the one value `review_next[]` has for a review-only segment whose review ended `정상 완료`:

```
gate.sh act --manifest <매니페스트> --kind review-post --target <대상> --segment <id> \
  --cutpoint 커밋 --surface 외부상태변경 --snapshot-digest <H> -- 게시
```

The gate renders the review from the report's `## 게시 항목` and the run's wording file, posts it once as the frozen `리뷰 게시` row says (`보류` leaves it pending for a person to submit; `직접` submits it), reads it back and writes the `리뷰 게시` row. **After `대조=일치`, write `act --kind segment --segment <id> -- 상태=완료 워크트리=<워크트리> 선행=없음`.** With no dedicated write credential the gate posts under this host's `gh` login, still checks it against the frozen account, and records `게시 자격=주변` on its rows. On exit 3 the refusal names one of three sites — `리뷰 게시 거절` (no write credential and no readable `gh` login, a login other than the frozen account, a 4xx, or an unknown outcome; the refusal line says which), `게시 대조`, `보류 리뷰 선점` — so stop the segment there with `shift-halt` (「Stopping one segment for a person」) and go on with the others; never post the review another way, and never edit or delete a posted one.

**An exit 3 saying the head moved since the review (「현재 헤드 <sha> 가 리뷰한 고정 헤드 <sha> 와 다릅니다(<원인>) — 게시하지 않습니다. 처분=<처분>」) names no site and takes no `shift-halt`.** The gate posted nothing and wrote a `리뷰 헤드 어긋남` row; the refusal's `처분` decides:
- `처분=재리뷰` → take calls 1, 2 and 3 again — call 1 in the form that succeeded in this shift (the pull request ref, 1b, or 1c with the new metadata head the stale-ref refusal names) — and dispatch the review again from `gate.sh review-line` unchanged with `--trigger '첫 리뷰'`. The gate plans the segment a second time only after this refusal, and the new pin's review reads as the first.
- `처분=park` → write `act --kind segment --target <대상> --segment <id> -- 상태=park 워크트리=<워크트리> 선행=없음` and a `blocked` row whose `사유` is `헤드가 다시 움직임 — 고정 헤드 <a> · 현재 헤드 <b>`, with the two shas of the refusal, then clean up as below.

**Clean up once the segment is `완료` or `park`**: read the worktree list as call 2 does, and when it has the line `worktree <워크트리>`, `gate.sh exec … --target <대상> --surface 워크트리쓰기 --destructive -- git worktree remove --force <워크트리>`; when it has none, skip the removal, which would fail on the missing path. Which call failed does not decide this: a segment parked after call 2 has a worktree whatever failed next. Then take `git update-ref -d refs/cc-review/<run id>/<id>` and `git update-ref -d refs/cc-review/<run id>/<id>-base` the same way (`워크트리쓰기`) every time; they pass on a ref that is not there. The gate takes `propose-done` on a reviewer run only when every `P<k>` segment's last row is `완료` or `park`; settle the clauses as 「Settling the termination clauses and proposing done」 says, citing each segment's `리뷰 게시` row as `리뷰 id=<id>`.

