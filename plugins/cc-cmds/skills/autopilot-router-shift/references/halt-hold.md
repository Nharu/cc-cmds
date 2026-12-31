### Holding a key whose stage halt waits for a person

**`awaiting_halts[]` lists the stage halt records a person has to answer.** Each element — `키`, `기록` (relative to the run directory) and `스텝` — is a complete record (its opening header and closing fence, as `중단 답` requires) directly under `halt/` that offers at least one option, has no `중단 답` row yet, and is not a refutation stop (`Step 1.5d`, `Step 3 구현 중 반증`, `Step 3 구현 결함 반증`), whose route the design document carries. A later attempt's evidence never settles such a record.

1. **Dispatch no skill on an element's `키`** — not the same step, a fresh attempt or another stage kind. The gate refuses it with exit 3, writes no row and names the record; do not reissue it. **One exception**: while every unanswered record of the visual publish step's key is a `금지-후보` one, dispatch an approved screen's reflection, its `--resume` included, when its own conditions hold (`references/visual-dispatch.md`).
2. **Route every other key as usual.** The held key holds nothing else.
3. **When the held keys are all that is left**, dispatch the reflection item 1 excepts if one is due; otherwise end the shift with `사유=중단` and put each element's absolute record path (`$CC_PIPELINE_RUN_DIR/<기록>`) in `막힌 지점`. The gate adds them to the `handoff` row as `답 대기 기록`.
4. **The answer releases the key.** Once a `중단 답` row names the record, the element leaves `awaiting_halts[]` for `answered_halts[]`, and 「Handing on a person's answer to a halt」 carries it out — a re-dispatch carries the answer with it.
