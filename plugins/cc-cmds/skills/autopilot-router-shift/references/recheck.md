#### Checking a commit again after its check ended on load

A stage whose check before the push failed, or did not finish, while the host was saturated leaves its commit on the segment branch, writes a halt record whose step is `push 전 검사 부하 대기`, and ends `의도된 park`. Nobody is asked about that record: the run checks the same commit again once the load has fallen. The snapshot's `recheck_next[]` carries one element per segment waiting this way, keyed `세그먼트`, `종류`, `기록`, `커밋`, `이어 갈 일`, `부하 셈`, `다음` and `사유`, until a new attempt of the segment starts or a later `stage-result` row lands. `recheck` here is the check before the push run once more — never the review's re-check of a cap cycle's items (`--recheck`).

**The element comes before every other value of its segment.** Do not route on the segment's `review_next[]`, `implement_next[]` or `원격 단계` while it stands: the gate refuses with exit 3 a review, an implementation or a lead fix that carries no `재검사:` line, and the segment's merge, and that refusal is no reason to park the segment. **Never push the branch yourself, even when `원격 단계` reads `push 필요`** — the commit has not passed its check, and its push belongs to the stage that checks it again. Then branch on `다음`:

- **`재검사`** → dispatch it before any other segment's work, because the low-load mark behind the value goes stale after 600 seconds. Use the element's `종류` as the stage kind and copy `커밋`, `이어 갈 일` and `기록` byte for byte. It spends no cycle budget and carries neither `· 선언 파일:` nor `CI 합류:`. For `implement`:

  ```
  gate.sh act --manifest <매니페스트> --kind skill --target <alias> --segment <seg> \
    --cutpoint <token> --surface 워크트리쓰기 --snapshot-digest <H> --emit-digest \
    -- implement -p "/cc-cmds:implement-unattended <문서 인자> \"재검사: <커밋> · 이어 갈 일: <값> · 기록: <기록>\""
  ```

  For `lead-fix`, the lead fix's own prompt with the same line added, `<리포트 경로>` being the segment's last `cycles[]` element's:

  ```
    -- lead-fix -p '/cc-cmds:review-unattended <브랜치> --lead-fix <리포트 경로> "설계는 <문서 인자>" "재검사: <커밋> · 이어 갈 일: 리드 수정 · 기록: <기록>"'
  ```

  Exit 3 → read the snapshot again and take the element's `다음` as it reads then. Once the stage ends, its row is routed like any implementation's or lead fix's; when it ended on load again, a new element stands.
- **`대기`** → the load has not been seen low three times in a row yet. Route the other segments first. When waiting is all that is left, end with `사유=대기` carrying `'재검사 대기=<세그먼트>[,<세그먼트>…]'`. **Add the field as well when you end to wait on a live stage or on CI**: the gate measures the load only for the segments the field names, so an element left out of it waits without anyone measuring.
- **`판정 불가`** → the record names no commit, or the worktree HEAD is no longer that commit. Dispatch nothing on the segment. Unless `cone_blocks[]` already holds it, hand it to a person with `act --kind blocked -- 스코프=cone 원인=막힘 '앵커 세그먼트=<세그먼트>' '사유=push 전 재검사 판정 불가' '근거=<기록> · <사유>'`, and go on with the other segments. When nothing else is left, end with `사유=중단` naming the record in `막힌 지점`.

The load's cap is not yours to count: at the cap the stage writes the `push 전 검사 실패` record instead, which a person answers like any other.

