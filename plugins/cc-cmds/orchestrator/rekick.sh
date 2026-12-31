#!/usr/bin/env bash
#
# rekick.sh — the autopilot kickoff's reader of a previous run, for a re-kickoff.
#
# When the same session calls the kickoff again after a run it opened has
# stopped, the kickoff may carry that run's answers into a new run instead of
# asking them again. This program finds that run, decides whether it may be
# carried, checks that its frozen files are intact, removes the steps the
# ledger proves finished, and renders the new manifest draft and the checks the
# draft must pass. It decides nothing a person has to answer: every value it
# renders is either byte-identical to the previous run, byte-identical to the
# interview record of the nearest ancestor the `이어받은 런` hash chain proves
# (only when the previous run holds no interview row or record), re-derived
# here, or an answer the kickoff passes in.
#
# IT WRITES NOTHING. Not into the previous run's directory, not into its ledger,
# not under `<base>`. The only files it makes are private copies in `TMPDIR`
# (mode 600, removed on exit), and every read of a previous run's — or a lineage
# ancestor's — manifest, authorization record and interview record is of such a
# copy — so the bytes it measured are the bytes it reads. THE EXCEPTIONS ARE
# THREE, each writing exactly one file through a temp file beside it:
# `mark-urgent` writes the named run directory's `urgent` marker, moved in
# without overwriting; `judge --basis-out` writes the file the caller names,
# never one under the source's run directory or its `docs/pipeline-run/`; and
# `stub-basis` writes the report stub of the NEW run, before its first ledger
# row.
#
# `adopt`, `render-manifest` AND `verify-subset` READ THE DISK AND THE REMOTE.
# Whether an unlanded segment of the previous run may be adopted is read at the
# call: the segment's worktree and its git state on this machine, and its branch
# tip and pull request on GitHub, with the credentials of the calling shell.
# Those reads change nothing either — every git read here is
# `git --no-optional-locks`, and no gate function that writes a ledger row is
# called — so the sentence above stays true. `detect` reads no network.
#
# ONLY THE KICKOFF AND THE SEAT CALL THIS — except `mark-urgent`, which only a
# person's interactive `autopilot --urgent <run id>` calls. Inside a pipeline run
# (`CC_PIPELINE_RUN_ID`, `CC_PIPELINE_STAGE_ID`, `CC_PIPELINE_SHIFT_ID` or
# `CC_PIPELINE_REENTRY` set) every mode, `judge` and `mark-urgent` included,
# refuses with exit 3 and an empty stdout before it reads anything; the gate
# refuses a stage's or a routing shift's `mark-urgent` call that unsets those.
#
# THE GATE IS NEVER SOURCED INTO THIS SHELL. `gate.sh` sources `run.sh` again,
# and `run.sh`'s top-level `readonly` lines die on a second source in a shell
# that already has them; a `( )` subshell inherits the attribute and does not
# help. The two gate functions this program asks — whether the gate ended the
# run, and whether the authorization record passes the gate's own check — run in
# a separate `bash` that sources only the gate through its definitions-only
# seam, the shape `run_gate_call` uses. That child compares the return with the
# gate's own `GATE_EXIT_RULE`, so the number is not written here. A child that
# cannot source the gate, or a return that is neither 0 nor that value, is "not
# decidable" and the run is reported `진행 중`.
#
# ONE LIVENESS, THE CLOSING VERB'S. `detect` asks the four predicates
# `gate.sh end-abandoned` refuses on — a live stage, a fresh waiting stage, a
# live shift, a live relay — so a run it offers for adoption is one the close
# at the end of the re-kickoff accepts. A run the gate has not ended and in
# which none of the four is alive is `대기`: it waits on something (an
# approval, a halt record, a usage limit) or on nothing, and the re-kickoff
# adopts it and closes it `이어받음`. Only the person's interactive re-kickoff
# reaches that: the kickoff and the seat call this program, the chain does not,
# and the seat's `judge` refuses an un-ended run.
#
# AN ENDED RUN WITH SOMETHING STILL RUNNING IS `끝남 대기`, NOT `진행 중`. A
# boundary end (deadline, ceiling, no progress) writes a non-empty `done` without
# waiting for a live stage: the gate refuses that stage's next act and the stage
# ends its turn, so its `stage-result` row lands a little after the end. When the run directory holds a non-empty `done` (`-s`, the reading the
# candidate state uses) and the waiting predicate holds, `detect` prints
# `판정 끝남 대기 <id>`, one `남은 프로세스` line per live process and one notice,
# and ends. The waiting predicate is `rk_await_live`: the four predicates above,
# or a non-empty `cc_relay_wait_stages` — the stages, their supervisors and the
# detached apply supervisors a relay waits on. The supervisor writes the
# `stage-result` row after the stage CLI exits and only then removes its files,
# so the four alone would let a run read as idle before its last result row is
# written. `await` polls the same predicate. A run with no `done`, or an empty
# one, goes on to the four predicates and `진행 중` as before.
#
# ONLY A RE-KICKOFF WORD ADOPTS AN UN-ENDED RUN. The close that follows an
# adoption cannot be undone, and an empty argument or a resume word (`이어서`,
# `재개`, `계속`, `resume`) is how a person comes back to a run that was cut. So
# those, and the intent verbatim, report such a run `진행 중` with what it waits
# on, and only `다시`, `재킥오프`, `다시 킥오프`, `rekick`, `again` or `retry`
# report it `대기`. A run the gate ended is a re-kickoff whatever the argument.
#
# A RUN ID ARGUMENT JUDGES THAT RUN ALONE. When the argument's last
# whitespace-separated token has the run id shape `<8 digits>-<8 hex>` and what
# stands before it is empty, a resume word or a re-kickoff word, `detect` reads
# that one run: it must be in this session's index, have its run directory,
# carry this session in its `session-lineage`, hold a `ledger-path` of that id's
# shape and a readable manifest, or the verdict is `지정 불가 <id>` with the
# reason on one `고지` line. The run passes on to the eligibility below with no
# intent comparison, so `새 런` never comes of it; the word before the id is
# what decides `대기` against `진행 중`. The seat passes its own run id this way.
#
# SEVERAL UN-ENDED RUNS ARE OFFERED, NOT FOLDED. Without a run id, the latest
# run of the session's lineage is always a candidate, and each other run the
# lineage loop accepts is one unless it is ended: a non-empty `done` (read
# before any gate child), a `run_profile: reviewer` manifest, every termination
# clause met, a forced surface move's invalidation, or the gate's own `끝남`. A
# live run is `살아 있음`, a quiet run the gate has not ended whose ledger is a
# regular file is `대기` with its wait cause, and any other is `판정불가` — shown,
# not hidden. With the latest run alone, every verdict and notice is the one a
# single-run session has always had. With more, an empty argument or a word is
# the `후보 <n>` verdict; any other text that equals exactly one candidate's
# intent picks that run, more than one is `후보 <n>`, and none is `새 런` with
# the other candidates named. A run picked by id or by intent ends its `진행 중`
# wait notice with the id form 「다시 <id>」.
#
# Usage
#
#   rekick.sh detect --arg <인자>            (<인자> may end in a run id: `[다시|재개|…] <런 id>`)
#   rekick.sh await --arg <런 id> --timeout <초>   (<초> 1 to 570)
#   rekick.sh judge --prev <id> --base <base> [--asked <파일>] [--claim <선점 파일>]
#                   [--basis-out <파일>]
#   rekick.sh stub-basis --basis <파일> --report <파일>
#   rekick.sh hold --prev <id> --base <base>
#   rekick.sh verify --prev <id> --base <base>
#   rekick.sh graph --prev <id> --base <base> [--expect-sha256 <hex>] [--accepted <별칭,…>]
#   rekick.sh render-manifest --prev <id> --base <base> --run-id <new> --kickoff-at <ISO8601>
#                             --deadline <ISO8601> --expect-sha256 <hex> --expect-grant-sha256 <hex>
#                             [--arg <인자>] [--asked <TSV>] [--visual-marker <값>]
#                             [--targets <파일>] [--rows <파일>] [--rule <키>=<켬|끔>]…
#                             [--bind-base <hex>] [--set <범위>:<키>=<값>]… [--auto [--check-draft]] [--no-adopt]
#   rekick.sh adopt --prev <id> --base <base> --expect-sha256 <hex> [--targets <파일>] [--auto]
#   rekick.sh render-interview --prev <id> --base <base> [--expect-sha256 <hex>]
#   rekick.sh verify-subset <초안> <이전 매니페스트> --expect-sha256 <hex>
#                           --expect-grant-sha256 <hex> --asked <TSV> [--grant <블록 파일>]
#                           [--set <범위>:<키>=<값>]… [--blank-rows <파일>] [--auto]
#
# `judge` is the seat's verdict on a run that just ended, read-only toward the
# source and reading neither the terminal nor stdin. It evaluates every
# prohibition line (L14 L1 L2 L3 L6 L7 L15 L16 L10 L11 L12 L13 L17) and
# prints each that fires; its waits are the two questions `verify` asks and one
# question per record the source still waits on — each open approval
# (`원천승인 <승인 id>`) and each unanswered halt record (`원천중단 <기록 이름>`),
# carrying that record's own question text — and a wait whose key the
# `--asked` file already holds is not printed — the answer
# is not read here, `verify-subset` measures what it allows. A budget end with
# nothing moved is such a wait too (`진전없음`, key `진전 없음`): whether to
# spend again is a person's call, so it no longer fires a prohibition. It never decides
# a deadline: that is the kickoff helper's `--carry --auto`. L13 reads only
# the manifests under this `<base>`; a source carried on from another base is
# not seen.
#
# `judge --basis-out <파일>` also leaves the `사실  원인 해소 근거` lines in that
# file, byte for byte as they go to stdout. The file is removed first and written
# when the judgment is done, empty when there is no such line, so it never holds
# an earlier judgment's lines. A path that may not or cannot be written gives one
# stderr line; stdout, the verdict and the exit code are the same with the
# argument, without it, and when the write fails. The seat judges through
# `successor.sh judge`, which takes no such argument and hands its environment
# on, so `CC_REKICK_BASIS_OUT=<absolute path>` gives `judge` the same value; the
# argument wins, and every other mode ignores the variable.
#
# `stub-basis` puts those lines into the new run's report stub, right below its
# one `좌석 재킥오프 근거: ` line and in the judge's order, each as
# `좌석 재킥오프 원인 근거: 기록=… · 확인 명령=… · 워크트리=… · 결과=…`. The stub
# is the run's ledger and its rows are chained, so a file that already holds a
# row is refused. An empty basis file leaves the report unopened, and a report
# that already holds exactly these lines there is left as it is.
#
# `미룸` PUTS THE FOLLOW-UP RUN OFF. When the source's ending row carries a
# `재킥 하한` (the gate writes it on a `마감` ending held by bound-resume
# cones) and no prohibition or wait fires, the floor past now plus W gives
# `판정 미룸` with the floor and the start floor S = floor − W, and `hold`
# sleeps toward S. W is the `<간격 초>` of the `마감 ok` line the kickoff
# helper prints for `--carry <private copy> --kickoff-at <now, host offset>
# --expect-sha256 <the copy's hash> --auto`: the interval the follow-up run
# would be given. That call is read-only and on the copy this program made, so
# the deadline is still the helper's alone; a call that fails, refuses (inside
# a pipeline run) or answers anything but `ok` gives no W, and the judgment
# stays what it was. A floor more than seven days past the judgment is L17. The
# order is 금지 > 대기 > 미룸 > 허용.
#
# `hold` reads S again by the same rule, sleeps until S or `RK_HOLD_CAP`
# seconds (at most and by default 3300), and prints whether S has come. It
# writes nothing; the seat runs it as a tracked background task and judges
# again when it ends.
#
# `--auto` is the seat's link. `render-manifest --auto` fixes the approval text
# to `좌석 재킥오프` and the confirmation text to `좌석 재킥오프 <원천 id>`, each
# answer and each `--set` entry, takes no `--accepted` and no `--set` key but
# `런:apply-check`, `런:apply-probe-codes` and `런:apply-probe`, and adds
# `좌석 연쇄=<k> | 뿌리 런=<id> | 원인=<종료 토큰>` to the provenance row; a k
# past the consent row's `연쇄 상한`, and a graph `graph` would call changed,
# are refused with 3. A `종료 절` row with no disposition field and no post-run
# text reading is carried only on the seat's `5x <절 id>` answer `사람이 확인`,
# which appends `근거 처분=사람 확인`; each such row with no answer is printed as
# `처분 없는 절<TAB><절 id>` on stderr, nothing is drawn on stdout, and the exit
# is 3 — after the shape, chain and `강제 표면` refusals, which win.
# `--check-draft` (with `--auto` only, never with `--set 런:apply-check`) draws
# the draft the seat measures its apply check on: it skips only the refusal of
# a pipeline-run draft with no check row and the removal's manifest check, and
# prints `점검 대상<TAB><별칭><TAB><메인 워크트리>` on stderr — the alias is the
# source `적용 점검` row's `대상`, else the source's home target (rk_check_alias,
# the one choice verify-subset compares with), and the worktree is that alias's
# row in the draft; a draft without it is refused with 3. A source with one
# apply per target has no one target to check on, so the seat checks none:
# `--check-draft` refuses it as the plain render does, naming the targets that
# lack a check row, and `verify-subset --auto` refuses any `런:apply-check` there.
# `verify-subset --auto` wants that seven-field row exactly, the previous
# `재킥오프` row byte for byte, a deadline that keeps either the previous
# interval or the consent row's `길이` from the draft's kickoff, the two fixed
# texts built again here, a plan that passes the shape check and, when the
# draft adopts nothing, a draft that passes the driver's manifest check (an
# adopting draft is put through it by the `입양` check). Its
# `--set 런:apply-probe-codes` and `런:apply-probe` stand on this call's `5c` and
# `5c 프로브` answers, and its `--set 런:apply-check` on a `결과=통과` row whose
# command and probe hashes are the source row's — or, with no source row, the
# source's `적용 지점` and `적용 프로브` measured — with the probe the
# `런:apply-probe` value when there is one, whose entry hash is the source row's
# or the one `5c 점검 승인 진입` recorded under the answer `점검 다시 돌려 넘기기`,
# and whose `대상` is rk_check_alias. Without `--auto` nothing of this changes:
# the four-field row only.
#
# `adopt` lists, for each segment of the previous run the gate's landing walk
# finds unlanded, whether this re-kickoff may adopt it: `입양후보` with the
# branch, worktree, pull request and head the adoption row will carry, or
# `입양불가` with the first condition that failed. The conditions are read in a
# fixed order — the ledger and the frozen document first, then the worktree,
# the remote tip, the pull request, and the gate's own planning-time adoption
# and halt-answer checks — and are the same for a person and the seat, except
# that the seat (`--auto`) does not adopt a segment whose last row is a `park`
# it never landed from, nor one whose open halt answer the gate would not carry:
# for a person that answer is a tail cell the question names, as the gate's
# planning act only warns of it, and the seat has no one to tell. `render-manifest` writes a `세그먼트 입양` row inside
# `## 인가` for each candidate a person answered `이어받기` (`--asked` key
# `입양 <세그먼트>`), or under `--auto` for every candidate; it never copies the
# previous run's own adoption rows, and `--no-adopt` writes none. `verify-subset`
# derives the candidates again on the same branch and checks the rows against
# them (check `입양`). `detect` reads the ledger only and says, per unlanded
# segment, whether it is a candidate or why it is not.
#
# `--set` carries a value 5o confirmed for a `빈칸` row of `--carry`: `<범위>`
# is that row's scope (`런`, or a target named by its alias or by the remote
# slug `--carry` labels it with) and `<키>` its key, one of
# ladder-rungs · stagnation-bound · cost-ceiling · decision-confirm · apply-probe · apply-actor ·
# apply-probe-codes (scope `런`) or cutpoint · review-ceiling · terminal-cap · dev-ids ·
# deploy-triggers (a target). The previous manifest must hold no value
# there; anything else is refused, except `apply-probe` when the previous
# probe is bound to a run (`apply_probe_run_bound`): 5c asked for a new probe,
# recorded under `5c 프로브`, and its one-line value replaces the old one,
# backticked as the probe line was. That value is given without wrapping
# backticks: one that starts or ends with a backtick is refused, because the
# driver strips one from each end and would run another probe than the one the
# new mapping row is hashed on. `render-manifest` writes the value into the
# draft and `verify-subset` takes the same `--set` list, so the draft's value is
# compared with the confirmed one rather than exempted.
#
# The `적용 프로브 코드` row of `## 인가` is bound to the probe's hash, so
# `render-manifest` copies it byte for byte with the rest of the section and
# `verify-subset` refuses a draft whose row differs from the previous one —
# added, dropped or changed. The one exception is a previous manifest whose
# pipeline-run probe has no row, a row carrying 2, or a probe bound to a run
# (`apply_code_row_reask`): with no row only 불필요=0 is defined, a row with 2
# is refused by the manifest check, and a bound probe answers only for the run
# it names, so 5c is asked again — for a bound probe, for the probe as well,
# and a draft without `--set 런:apply-probe` is refused. Then `render-manifest` drops the row,
# `--set 런:apply-probe-codes=<불필요>/<필요>` writes the confirmed mapping as a
# new row bound to the draft's probe bytes, and `verify-subset` accepts a row
# that differs from the previous one only as that `--set` value, and refuses a
# draft with no such value. The value is a `빈칸` row 5o confirmed, or — when
# `--carry` had no file value and named the key `다시 물음` — 5c's answer,
# recorded under `5c`. Nothing here writes the previous run's pinned plugin copy or its
# pin record; the draft is the only file this mode makes.
#
# The `적용 점검` row of `## 인가` is never carried: it is evidence measured on
# the previous run's base commit. `--set 런:apply-check=<행>` gives the `행`
# line of the `kickoff-defaults.sh --apply-check` 5c ran again on the new
# base, recorded under `5c 점검` in `--asked`; `render-manifest` writes it as
# the draft's row, and `verify-subset` holds the draft's row, that value and
# the `5c 점검` answer equal. A draft whose apply actor is the pipeline and
# that has no such value is refused — by `render-manifest --auto` and
# `verify-subset` before either runs the manifest check — with 「원천의 적용
# 점검 행을 이어받을 수 없어 5c 로 다시 돌린 점검(--set 런:apply-check)이
# 필요합니다」 (not under `--check-draft`). The seat gets that value from its own
# check: on the `--check-draft` draft it measures the entry script on the new
# base (`kickoff-defaults.sh --measure-entry`, on the worktree the `점검 대상`
# line names) and runs `--apply-check --expect-entry <measured>` only when the
# measured hash equals the source's entry, or the one a person approved under
# `5c 점검 승인`.
# `graph`'s judgment copy keeps the source row.
#
# A SOURCE WITH ONE APPLY PER TARGET — its `**적용 지점**` and `**적용 프로브**`
# are both `(대상별)` — is judged alias by alias, over every target that deploys
# or has a probe line. Its `**적용 지점@<별칭>**` and `**적용 프로브@<별칭>**`
# lines carry byte for byte. `apply-probe` and `apply-probe-codes` then take
# the target as their scope (`--set <별칭>:apply-probe=…`) and not `런`; in the
# one-line form it is the other way round. The answers are recorded per alias
# as `5c 프로브 <별칭>` and `5c 대응 <별칭>`. `--set 런:apply-check=<행>` is
# given once per deploying target, recorded as `5c 점검 <별칭>`; the row names
# its own `대상`, and two rows of one target are refused. A draft in which a
# deploying target has no row of its own is refused with that target named.
#
# `--blank-rows` is the `--carry` output 5o showed, saved byte for byte. It is
# required with `--set` in `verify-subset`: each entry must equal one of its
# `빈칸` rows in scope, key and value, so a value moved to another target or
# typed differently from the row the person confirmed does not pass. A row's
# scope is resolved against the previous manifest by the rule `--set` uses.
# `verify-subset --auto` whose `--set` keys are all among the seat's three
# needs none: each of those stands on this call's own answers. It
# is required too when the draft holds a `플러그인 허용` row the previous run
# does not carry.
#
# THE `플러그인 허용` ROWS CARRY, judged again at each call. `render-manifest`
# and `graph` keep each previous row in place, byte for byte, unless its key is
# now in the seed beside this file or judged not installed in the account
# directories the kickoff reads; a row whose key cannot be judged, because an
# account file did not read, is carried, and `render-manifest` names each such
# row on stderr as `플러그인 알림<TAB>판정 불가 이월<TAB><키><TAB><경로>`.
# `--rows` may add rows for the plugin defaults 5o confirmed for a blank,
# `- \`플러그인 허용\` | 플러그인=<키> | 사유=킥오프 기본값`, written before the
# provenance row; a row of another shape, any such row under `--auto`, and a
# key given twice or already carried are refused. Any `--rows` still replaces
# every previous shape and auto-adoption row with its own, so a file that holds
# plugin rows alone drops them: it carries the previous rows it keeps.
# `verify-subset` checks them as `플러그인`: a person's draft holds every
# previous row whose key is on or cannot be judged now, and each other row is a
# confirmed default — that row shape, a `빈칸` row of `--blank-rows` for the
# key, the `--asked` key `5o <범위>:plugin-allow=<키>`, the answer
# `<범위>:plugin-allow=<키>` in the confirmation text, and the key on now. The
# seat's draft passes where a change of the account set between the two calls
# explains the difference, each named on stderr as `플러그인 알림<TAB>초안에
# 남은 미설치 행<TAB><키>`, `플러그인 알림<TAB>초안에서 빠진 켬 행<TAB><키>` or
# `플러그인 알림<TAB>초안에서 빠진 판정 불가 행<TAB><키><TAB><경로>`; a row
# that differs from every previous row, or whose key is in the seed, fails.
#
# THE `계정 이전 허용` ROWS CARRY by the same path, byte for byte, with
# nothing judged again. `--rows` may add rows for the account defaults 5o
# confirmed for a blank, `- \`계정 이전 허용\` | 계정=<id> | 사유=킥오프 기본값`,
# refused on the same terms as a plugin row. `verify-subset` checks them as
# `계정 이전`: a person's draft holds every previous row, and each other row is
# a confirmed default with its `빈칸` row, `--asked` key
# `5o <범위>:account-failover=<id>` and answer in the confirmation text; the
# seat's draft holds the previous rows exactly.
#
# `detect` takes no `<base>`: the kickoff resolves its own `<base>` only after
# the targets are settled, and this step runs before that. Each candidate's
# `<base>` comes from its run directory's `ledger-path`, and the `재킥오프`
# verdict carries it for the modes that follow.
#
# Output is TAB-separated and starts with the line `cc-rekick v1`, except
# `render-manifest` (the draft's bytes) and `render-interview` (the record's
# bytes), which print nothing else.
#
#   detect         판정  재킥오프|대기|새 런|없음|진행 중|끝남 대기|완료|지정 불가  [<id>  [<base>]]
#                  판정  후속 있음  <id>  <이어진 마지막 런>
#                  판정  후보  <n>
#                  남은 프로세스  스테이지|감독자|적용|교대|중계|대기 스테이지  <세그먼트|개수|->
#                  후보  <id>  최신|-  살아 있음|대기|끝남|완료|무효화|판정불가  <대기 원인|->  <킥오프 일시>  <의도 첫 줄>
#                  갈래  게이트 종료|강제 표면 이동 무효화|대기 이어받기|완료 런 입양
#                  대기 원인  승인 대기|사람 대기|한도 대기|무기록|멈춤
#                  킥오프  <이전 킥오프 일시>
#                  종료 표시  <게이트가 남긴 종료 표시>
#                  고지  <한 줄>          굵게  <굵게 보일 한 줄>
#   judge          판정  허용|대기|금지|미룸
#                  금지선  <L>  <사유>
#                  대기  베이스설계|어휘|원천승인|원천중단|원인해소|진전없음  <--asked 키>  <질문 문면>
#                  사실  종료 토큰|연쇄|진전|열린 승인|미답 중단|종료 절|남은 단계  <값>
#                  사실  원인 해소  <풀린 수>/<원인 수>|-   (`-` unless the end is
#                        `해당없음` with `종료 부류=이어감`, and when a
#                        person's last answer on a clause gave that run up)
#                  사실  원인 해소 근거  <기록 이름>  <확인 명령|->  <워크트리|->  일치|사람 답
#                        (one per resolved cause of such a run, for the seat's report;
#                        `--basis-out` leaves the same lines in a file)
#                  사실  재킥 하한|시작 하한  <ISO 8601>   (only on `미룸`)
#   stub-basis     근거  <줄 수>   (the cause lines the stub holds; 0 for an empty basis file)
#   hold           보류  이어짐|도래  <시작 하한 ISO 8601|->   (`-` when it could not be read)
#   verify        검사  다이제스트|인터뷰|인가|머리  통과|실패  <사유>
#                  해시  매니페스트|인가 기록|인터뷰  <hex|->
#                  계보  인터뷰  <조상 id>  <대수>   (only when the record was found up the lineage)
#                  베이스설계  <문서>  <행 sha256>  <지금 sha256|->
#                  질문  베이스설계  <문서>  <행 sha256>  <지금 sha256>
#                  값  <이름>  <값>        대상  <대상 행>
#                  판정  통과|실패  [<실패한 검사, …>]
#   graph          범위  single|base       설계|감사  뺌|남음|없음  <근거>
#                  건너뜀  <id>  <skill>  <근거>     남음  <id>  <skill>  <depends_on|->
#                  계획  <JSON 한 줄>      문서해시  <hex|->
#                  대상추가  <별칭>  <원격 슬러그>  <메인 워크트리>  <공통 git 디렉터리>  <베이스 브랜치>
#                  그래프  순수 | 바뀜  <사유>
#   verify-subset  검사  <이름>  통과|실패  <사유>
#                  판정  통과|실패  [<실패한 검사, …>]
#   adopt          입양후보  <세그먼트>  <브랜치>  <워크트리>  <PR 번호|->  <HEAD 40자>  [<꼬리 칸>…]
#                  (`-` when the anchor recorded no pull request: the segment
#                  stopped before one, and the new run starts it with an
#                  implement stage)
#                  머지입양후보  <세그먼트>  <PR 번호>  <머지 커밋 40자>  <PR 헤드 40자>  [<수정 브랜치 워크트리>]
#                  입양불가  <세그먼트>  <PR 번호|->  <사유 토큰>  [미입양=PR들여오기]
#   await          대기 결과  끝남|상한  <경과 초>
#                  남은 프로세스  <종류>  <이름>   (only after `상한`)
#                  (a run id it cannot pick prints detect's `판정 지정 불가` and
#                  `고지` lines instead, and no `대기 결과` line)
#   mark-urgent    판정  표시함|이미|거부  <id>
#                  고지  <한 줄>
#                  (exit 0 for every verdict; `거부` and `이미` write nothing)
#
# An `입양후보` line's tail cells, each only when it applies and in this order:
# `마지막행=park` (a person's branch, the segment's last row is `park`), then
# one `원인=<행 종류>:<원장 줄>` per cause row the ledger holds for that park
# (`원인=없음` when none), `중단기록=<기록 이름,…>` (the previous run's
# unanswered halt records of that segment) and `이월=재수렴` (the gate would
# carry the source's open answer into the new run — a `재수렴`, an answer an
# `이월` row names, an answer whose carrying attempt the run's end stopped, or a
# seat-run answer a later deadline row left unspent; the token keeps its first name) or `이월=불가` (the source holds an
# open answer the gate would not carry, which stays with the source), then `미입양=PR들여오기` — on an
# `입양불가` line too, after its reason — when the frozen document declares the
# slice `절단점: PR` and the latest landing any run of the document left for it
# (past a trailing `park`) is a `완료` carrying `PR` and `커밋` only — on an
# `입양후보` line, a `PR` and `커밋` equal to the line's PR and HEAD: a new run
# that does not adopt it brings that open pull request in as done while its
# head is that `커밋`, so the person's second answer is `그대로 두기`, not
# `다시 하기`. A row naming another PR, open at its `커밋` or merged from its
# `브랜치` (a segment branch of the slice) into the target's base branch, gives
# an `입양후보` line the cell followed by `들여올PR=<번호>`. The reason tokens: park,
# 설계재실행, 문서바뀜, 슬라이스다름, 워크트리없음, PR기록없음, PR닫힘, HEAD불일치,
# 브랜치다름, 작업트리변경, PR판독불가, PR불일치, 포크PR, 베이스다름, 착지됨,
# 라이브, 원장없음, 중단답이월불가 (the seat's only), 머지입양미리뷰 (the fix branch of
# a merged request no review of the source read on the adoption line — its
# obligation open or never issued, and the first `cycle` row after the
# obligation not carrying `입양 줄=예`), and 판정불가 when the gate child could
# not answer. A `머지입양후보` line comes from a `머지 입양` row of the previous
# manifest whose review the previous run left open (`rk_merge_adopt_candidates`),
# and such a row that cannot be adopted gives an `입양불가` line with
# 머지입양다름 (the request is no longer merged at the row's merge commit and
# head), 머지입양판독불가 (the request could not be read) or 슬라이스다름.
# A segment with a `머지 입양` row whose fix branch fails the checks above gives
# that branch's `입양불가` line only when the previous run recorded a pull
# request of its own for the fix (`rk_merge_fix_silent`); the line then stands
# beside the segment's `머지입양후보` line, naming the fix pull request and why
# it is not taken over.
#
# The `--asked` file lists the questions this re-kickoff actually asked, one
# `<키><TAB><답 축자>` per line. The keys the checks read: `대상확인 <별칭>`,
# `대상추가 <별칭>`, `5p`, `5q`, `5u <별칭> <체크>`, `5x <절 id>`, `5e`, `5e 값`, `5l`,
# `5o <범위>:<키>`, `7.7 절단점 <별칭>`, `7.7 룰 <키>`, `7.7 자동채택`, `7.8`,
# `입양 <세그먼트>`, `원천승인 <승인 id>`, `원천중단 <기록 이름>` (these two
# pass only when their answer is 「원천에 두고 새 런 열기」), `원인해소 <기록 이름>`,
# `원인해소 세그먼트 <키>` and `원인해소 원인 미상` (these three pass only when
# their answer is 「원인이 풀렸음 — 새 런 열기」), `진전 없음` (passes
# only on 「후속 런 열기」), and on the seat's link `5c`, `5c 프로브` and
# `5c 점검`, each the source of one `--set` key, and `5c 점검 승인` (passes only
# on 「점검 다시 돌려 넘기기」) with `5c 점검 승인 진입`, the entry hash that
# answer lets through. `5x <절 id>` is the
# disposition of a carried `종료 절` row that has none, one line per option the
# person chose — a multiple choice repeats the key, and so does a 「CI 결과」
# choice of several checks, one line per check — and its answers map to the
# fields appended to that row (`rk_clause_disposition_suffix`). Every line of
# that key counts, so a 5x asked again for the same clause replaces its earlier
# lines in the file rather than adding to them. Any other key covers
# nothing, and every answer, whatever its key, must stand verbatim in the
# draft's `사용자 확인 문면`. `5e` is the person's answer as given — a relative
# form such as `+8h` included — and `5e 값` the absolute instant the kickoff
# resolved it to once; the deadline check compares the draft with the latter as
# an instant. A key asked twice counts by its last line.
#
# Exit codes: 0 read (a `verify` or `verify-subset` that passed) · 1 a check
# failed (`verify`, `verify-subset`, `render-interview`, a hash that does not
# match) · 2 usage, or a `stub-basis` whose basis file or report does not have
# the form it needs, the report left as it was · 3 refused (inside a run, or a `render-manifest --auto`
# link the chain or the graph does not allow) or the driver's vocabulary could not be read. On 2 and 3, and on 1 from `render-manifest`, `render-interview`,
# `graph` and `adopt`, stdout is empty and stderr carries one line. `adopt` exits
# 0 when it lists no candidate, and `hold` exits 0 whatever it read.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`. Time is
# computed with jq only.

set -uo pipefail

RK_PROG='rekick.sh'
# How many links back `rk_iv_resolve` walks for an interview record; the
# source itself is link 0.
RK_IV_DEPTH_MAX=8
# How far past the judgment a `재킥 하한` may lie and still put the follow-up
# run off (`미룸`), in seconds: seven days, the longest a weekly limit resets
# in. A floor beyond it is prohibition L17.
RK_DEFER_MAX=604800
RK_IVANC=""
RK_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)

rk_refuse() { printf '%s: %s\n' "$RK_PROG" "$1" >&2; exit 3; }
rk_usage()  { printf '%s: %s\n' "$RK_PROG" "$1" >&2; exit 2; }
rk_fail()   { printf '%s: %s\n' "$RK_PROG" "$1" >&2; exit 1; }

for rk_v in CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID CC_PIPELINE_REENTRY; do
  eval "rk_val=\${$rk_v:-}"
  if [ -n "$rk_val" ]; then
    rk_refuse "파이프라인 런 안에서는 읽지 않습니다 — 재킥오프는 킥오프와 좌석만 읽습니다 ($rk_v 가 설정돼 있습니다)"
  fi
done

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------
RK_MODE="${1:-}"
[ $# -gt 0 ] && shift
RK_ARG=""; RK_ARG_GIVEN=0; RK_PREV=""; RK_BASE=""; RK_XSHA=""; RK_XGSHA=""
RK_ACCEPTED=""; RK_NEWID=""; RK_KAT=""; RK_DEADLINE=""; RK_ASKED=""
RK_VISUAL=""; RK_TARGETS=""; RK_ROWS=""; RK_RULES=""; RK_BIND=""; RK_GRANT_BLOCK=""
RK_POS1=""; RK_POS2=""; RK_SETS=""; RK_BLANKS=""; RK_AUTO=0; RK_NOADOPT=0; RK_CHECKDRAFT=0
RK_MARK_RUN=""; RK_MARK_GIVEN=0; RK_TIMEOUT=""; RK_TIMEOUT_GIVEN=0; RK_CLAIM=""
RK_BASIS_OUT=""; RK_BASIS=""; RK_REPORT=""

rk_need() { [ $# -ge 2 ] || rk_usage "$1 에 값이 없습니다"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --arg)                 rk_need "$@"; RK_ARG="$2"; RK_ARG_GIVEN=1; shift 2 ;;
    --prev)                rk_need "$@"; RK_PREV="$2"; shift 2 ;;
    --base)                rk_need "$@"; RK_BASE="$2"; shift 2 ;;
    --expect-sha256)       rk_need "$@"; RK_XSHA="$2"; shift 2 ;;
    --expect-grant-sha256) rk_need "$@"; RK_XGSHA="$2"; shift 2 ;;
    --accepted)            rk_need "$@"; RK_ACCEPTED="$2"; shift 2 ;;
    --run-id)              rk_need "$@"; RK_NEWID="$2"; shift 2 ;;
    --run)                 rk_need "$@"; RK_MARK_RUN="$2"; RK_MARK_GIVEN=1; shift 2 ;;
    --timeout)             rk_need "$@"; RK_TIMEOUT="$2"; RK_TIMEOUT_GIVEN=1; shift 2 ;;
    --kickoff-at)          rk_need "$@"; RK_KAT="$2"; shift 2 ;;
    --deadline)            rk_need "$@"; RK_DEADLINE="$2"; shift 2 ;;
    --asked)               rk_need "$@"; RK_ASKED="$2"; shift 2 ;;
    --claim)               rk_need "$@"; RK_CLAIM="$2"; shift 2 ;;
    --basis-out)          rk_need "$@"; [ -n "$2" ] || rk_usage "--basis-out 이 비었습니다"; RK_BASIS_OUT="$2"; shift 2 ;;
    --basis)               rk_need "$@"; [ -n "$2" ] || rk_usage "--basis 가 비었습니다"; RK_BASIS="$2"; shift 2 ;;
    --report)              rk_need "$@"; [ -n "$2" ] || rk_usage "--report 가 비었습니다"; RK_REPORT="$2"; shift 2 ;;
    --visual-marker)       rk_need "$@"; RK_VISUAL="$2"; shift 2 ;;
    --targets)             rk_need "$@"; RK_TARGETS="$2"; shift 2 ;;
    --rows)                rk_need "$@"; RK_ROWS="$2"; shift 2 ;;
    --rule)                rk_need "$@"
                           case "$2" in
                             *=켬|*=끔) ;;
                             *) rk_usage "--rule 은 <키>=<켬|끔> 입니다: '$2'" ;;
                           esac
                           RK_RULES="${RK_RULES}${2}
"; shift 2 ;;
    --bind-base)           rk_need "$@"; RK_BIND="$2"; shift 2 ;;
    --grant)               rk_need "$@"; RK_GRANT_BLOCK="$2"; shift 2 ;;
    --blank-rows)          rk_need "$@"; RK_BLANKS="$2"; shift 2 ;;
    --auto)                RK_AUTO=1; shift ;;
    --no-adopt)            RK_NOADOPT=1; shift ;;
    --check-draft)         RK_CHECKDRAFT=1; shift ;;
    --set)               rk_need "$@"
                           case "$2" in
                             *"$(printf '\t')"*|*'
'*) rk_usage "--set 값에 탭이나 줄바꿈이 있습니다" ;;
                             ?*:?*=?*) ;;
                             *) rk_usage "--set 은 <범위>:<키>=<값> 입니다: '$2'" ;;
                           esac
                           RK_SETS="${RK_SETS}${2}
"; shift 2 ;;
    --*)                  rk_usage "알 수 없는 인자입니다: $1" ;;
    *)
      if [ -z "$RK_POS1" ]; then RK_POS1="$1"
      elif [ -z "$RK_POS2" ]; then RK_POS2="$1"
      else rk_usage "위치 인자가 너무 많습니다: $1"; fi
      shift ;;
  esac
done

rk_hex64() { case "$1" in *[!0-9a-f]*|'') return 1 ;; esac; [ "${#1}" = "64" ]; }
rk_id_ok() {
  case "$1" in ''|.|..|*/*|*[!A-Za-z0-9._-]*) return 1 ;; esac
  return 0
}
rk_need_prev() {
  rk_id_ok "$RK_PREV" || rk_usage "--prev 는 런 id 하나여야 합니다: '$RK_PREV'"
  case "$RK_BASE" in /*) ;; *) rk_usage "--base 는 절대 경로여야 합니다: '$RK_BASE'" ;; esac
}

case "$RK_MODE" in
  detect)
    [ "$RK_ARG_GIVEN" = "1" ] || rk_usage "detect 에는 --arg 가 필요합니다 (빈 인자는 --arg '')" ;;
  await)
    [ "$RK_ARG_GIVEN" = "1" ] || rk_usage "await 에는 --arg <런 id> 가 필요합니다"
    [ "$RK_TIMEOUT_GIVEN" = "1" ] || rk_usage "await 에는 --timeout <초> 가 필요합니다"
    case "$RK_TIMEOUT" in
      ''|*[!0-9]*) rk_usage "--timeout 은 1 이상 570 이하의 정수입니다: '$RK_TIMEOUT'" ;;
    esac
    { [ "${#RK_TIMEOUT}" -le 3 ] && [ "$RK_TIMEOUT" -ge 1 ] && [ "$RK_TIMEOUT" -le 570 ]; } \
      || rk_usage "--timeout 은 1 이상 570 이하의 정수입니다: '$RK_TIMEOUT'" ;;
  verify|render-interview|judge|hold)
    rk_need_prev ;;
  graph)
    rk_need_prev
    [ -z "$RK_XSHA" ] || rk_hex64 "$RK_XSHA" || rk_usage "--expect-sha256 은 64자리 소문자 16진수입니다" ;;
  render-manifest)
    rk_need_prev
    rk_id_ok "$RK_NEWID" || rk_usage "--run-id 는 런 id 하나여야 합니다: '$RK_NEWID'"
    [ "$RK_NEWID" != "$RK_PREV" ] || rk_usage "--run-id 가 --prev 와 같습니다"
    [ -n "$RK_KAT" ] || rk_usage "render-manifest 에는 --kickoff-at 이 필요합니다"
    [ -n "$RK_DEADLINE" ] || rk_usage "render-manifest 에는 --deadline 이 필요합니다"
    rk_hex64 "$RK_XSHA" || rk_usage "--expect-sha256 은 64자리 소문자 16진수입니다"
    rk_hex64 "$RK_XGSHA" || rk_usage "--expect-grant-sha256 은 64자리 소문자 16진수입니다"
    [ -z "$RK_BIND" ] || rk_hex64 "$RK_BIND" || rk_usage "--bind-base 는 64자리 소문자 16진수입니다" ;;
  verify-subset)
    [ -n "$RK_POS1" ] && [ -n "$RK_POS2" ] || rk_usage "verify-subset 에는 <초안> 과 <이전 매니페스트> 가 필요합니다"
    rk_hex64 "$RK_XSHA" || rk_usage "--expect-sha256 은 64자리 소문자 16진수입니다"
    rk_hex64 "$RK_XGSHA" || rk_usage "--expect-grant-sha256 은 64자리 소문자 16진수입니다"
    [ -n "$RK_ASKED" ] || rk_usage "verify-subset 에는 --asked 가 필요합니다 (물은 것이 없으면 빈 파일)" ;;
  adopt)
    rk_need_prev
    rk_hex64 "$RK_XSHA" || rk_usage "--expect-sha256 은 64자리 소문자 16진수입니다" ;;
  mark-urgent)
    [ "$RK_MARK_GIVEN" = "1" ] || rk_usage "mark-urgent 에는 --run <런 id> 가 필요합니다" ;;
  stub-basis)
    [ -n "$RK_BASIS" ] || rk_usage "stub-basis 에는 --basis <파일> 이 필요합니다"
    [ -n "$RK_REPORT" ] || rk_usage "stub-basis 에는 --report <파일> 이 필요합니다" ;;
  '') rk_usage "모드가 없습니다 — detect | await | judge | stub-basis | hold | verify | graph | render-manifest | render-interview | verify-subset | adopt | mark-urgent" ;;
  *)  rk_usage "알 수 없는 모드입니다: $RK_MODE" ;;
esac
[ -z "$RK_BASIS_OUT" ] || [ "$RK_MODE" = "judge" ] || rk_usage "--basis-out 은 judge 에만 씁니다"
# A caller that reaches `judge` through `successor.sh` names the file here. Unset
# after the read, so no command the judge runs inherits it.
[ "$RK_MODE" != "judge" ] || [ -n "$RK_BASIS_OUT" ] || RK_BASIS_OUT="${CC_REKICK_BASIS_OUT:-}"
unset CC_REKICK_BASIS_OUT
[ -z "$RK_BASIS$RK_REPORT" ] || [ "$RK_MODE" = "stub-basis" ] || rk_usage "--basis 와 --report 는 stub-basis 에만 씁니다"
[ "$RK_TIMEOUT_GIVEN" = "0" ] || [ "$RK_MODE" = "await" ] || rk_usage "--timeout 은 await 에만 씁니다"
[ "$RK_NOADOPT" = "0" ] || [ "$RK_MODE" = "render-manifest" ] || rk_usage "--no-adopt 는 render-manifest 에만 씁니다"
[ -z "$RK_CLAIM" ] || [ "$RK_MODE" = "judge" ] || rk_usage "--claim 은 judge 에만 씁니다"
if [ "$RK_AUTO" = "1" ]; then
  case "$RK_MODE" in
    render-manifest|verify-subset|adopt) ;;
    *) rk_usage "--auto 는 render-manifest·verify-subset·adopt 에만 씁니다" ;;
  esac
  # The seat carries only the three run-scope keys its own questions and its
  # own apply check give; every other blank keeps the previous value.
  while IFS= read -r rk_se; do
    [ -n "$rk_se" ] || continue
    case "$rk_se" in
      런:apply-check=*|런:apply-probe-codes=*|런:apply-probe=*) ;;
      *) rk_usage "--auto 의 --set 은 런:apply-check·런:apply-probe-codes·런:apply-probe 만 받습니다" ;;
    esac
  done <<EOF
$RK_SETS
EOF
  [ -z "$RK_ACCEPTED" ] || rk_usage "--auto 에는 --accepted 를 넘기지 않습니다 — 좌석은 대상을 더하지 않습니다"
fi
# `--check-draft` is the draft the seat measures and checks against before it
# has a check row, so it goes with the seat's render only and never with one.
if [ "$RK_CHECKDRAFT" = "1" ]; then
  [ "$RK_MODE" = "render-manifest" ] && [ "$RK_AUTO" = "1" ] \
    || rk_usage "--check-draft 는 render-manifest --auto 에만 씁니다"
  case "
$RK_SETS" in
    *"
런:apply-check="*) rk_usage "--check-draft 는 --set 런:apply-check 와 함께 쓰지 않습니다" ;;
  esac
fi
[ -z "$RK_ASKED" ] || [ -r "$RK_ASKED" ] || rk_usage "--asked 파일을 읽을 수 없습니다: $RK_ASKED"
[ -z "$RK_TARGETS" ] || [ -r "$RK_TARGETS" ] || rk_usage "--targets 파일을 읽을 수 없습니다: $RK_TARGETS"
[ -z "$RK_ROWS" ] || [ -r "$RK_ROWS" ] || rk_usage "--rows 파일을 읽을 수 없습니다: $RK_ROWS"
[ -z "$RK_GRANT_BLOCK" ] || [ -r "$RK_GRANT_BLOCK" ] || rk_usage "--grant 파일을 읽을 수 없습니다: $RK_GRANT_BLOCK"

# ---------------------------------------------------------------------------
# Vocabulary and readers — sourced from the driver, never copied.
# ---------------------------------------------------------------------------
[ -r "$RK_DIR/run.sh" ] || rk_refuse "run.sh 를 읽을 수 없습니다: $RK_DIR/run.sh"
# shellcheck disable=SC1091
CC_ORCH_SOURCE_ONLY=1 . "$RK_DIR/run.sh" >/dev/null 2>&1 || rk_refuse "run.sh 를 들여오지 못했습니다"
set +e +u
set +o pipefail
[ -n "${CUTPOINTS:-}" ] || rk_refuse "run.sh 에서 절단점 어휘를 읽지 못했습니다"
for rk_f in manifest_field manifest_hdr_field manifest_row_fields manifest_plan_json manifest_plan_field \
            manifest_targets manifest_rule_lines manifest_preauth_rows manifest_autoadopt_rows_anywhere \
            manifest_design_roster_rows_anywhere manifest_clause_rows_raw manifest_base_design_rows \
            manifest_design_scope manifest_split_run manifest_design_delivery manifest_source_ticket_rows \
            manifest_apply_code_rows manifest_apply_check_rows apply_probe_sha apply_unquote \
            target_field target_aliases home_alias canonical_targets binding_set_bytes \
            apply_manifest_form apply_manifest_value apply_alias_lines apply_rows_of apply_check_row \
            apply_deploy_aliases apply_is_deploy_alias apply_code_value_ok apply_code_row_reask apply_probe_run_bound \
            doc_size_verdict doc_size_threshold \
            check_manifest clause_disposition_check clause_postrun_text_basis \
            rundir_of_run_id deadline_instant cutpoint_index cutpoint_token \
            judgment_class_ok judgment_class_forbidden \
            cc_live_stages cc_shift_is_live cc_relay_is_live cc_waiting_fresh_count cc_unanswered_halts cc_halt_answered cc_halt_load_wait \
            cc_stage_is_live cc_supervisor_is_live cc_relay_wait_stages \
            cc_unresolved_blocked cc_open_approval_rows cc_segment_states \
            dr_duration_seconds manifest_rekick_rows manifest_adoption_rows manifest_surface_approval_rows \
            manifest_plugin_allow_rows manifest_failover_allow_rows manifest_urgent_rows run_urgent_source slice_ids \
            wait_epoch_iso; do  command -v "$rk_f" >/dev/null 2>&1 || rk_refuse "run.sh 에 $rk_f 가 없습니다"
done

# The plugin judgment — the functions the kickoff judges its plugin defaults
# with, over the seed copy beside this file. Every judgment reads account files
# through jq, so without jq there is no judgment to carry rows by.
[ -r "$RK_DIR/plugin-isolation.sh" ] || rk_refuse "plugin-isolation.sh 를 읽을 수 없습니다: $RK_DIR/plugin-isolation.sh"
# shellcheck disable=SC1091
. "$RK_DIR/plugin-isolation.sh" >/dev/null 2>&1 || rk_refuse "plugin-isolation.sh 를 들여오지 못했습니다"
for rk_f in pi_kickoff_account_dirs pi_key_state pi_judge pi_seed_keys pi_kickoff_user_keys pi_kickoff_read_fail; do
  command -v "$rk_f" >/dev/null 2>&1 || rk_refuse "plugin-isolation.sh 에 $rk_f 가 없습니다"
done
command -v jq >/dev/null 2>&1 || rk_refuse "jq 가 없습니다 — 플러그인 허용 행의 설치 여부를 판정하지 못합니다"
RK_PI_SEED="$RK_DIR/plugin-allow.seed"

RK_TMP=$(mktemp -d "${TMPDIR:-/tmp}/cc-rekick.XXXXXX" 2>/dev/null) || rk_refuse "개인 임시 디렉터리를 만들지 못했습니다"
chmod 700 "$RK_TMP" 2>/dev/null || rk_refuse "개인 임시 디렉터리의 권한을 700 으로 두지 못했습니다"
trap 'rm -rf "$RK_TMP"' EXIT

TAB=$(printf '\t')

rk_sha() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" 2>/dev/null | awk '{ print $1 }'
  else
    sha256sum "$1" 2>/dev/null | awk '{ print $1 }'
  fi
}
rk_sha_stdin() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 | awk '{ print $1 }'
  else sha256sum | awk '{ print $1 }'; fi
}

# rk_copy <source> <name> — the private copy's path, or nothing. Mode 600.
rk_copy() {
  local dst="$RK_TMP/$2"
  [ -f "$1" ] && [ -r "$1" ] || return 1
  ( umask 077; cat -- "$1" > "$dst" ) 2>/dev/null || return 1
  chmod 600 "$dst" 2>/dev/null || return 1
  printf '%s' "$dst"
}

# rk_not_reviewer — refuse (exit 3) when the source manifest in `MANIFEST` is
# a reviewer run's. That run posted reviews on pull requests other people
# wrote, against heads and an account frozen at its kickoff; a follow-up run
# would carry those over to pull requests that have moved on, so a reviewer
# run is started again by a new kickoff. Every mode that reads the source
# manifest calls this right after loading it.
rk_not_reviewer() {
  [ "$(manifest_plan_field '.run_profile // "standard"' 2>/dev/null || true)" != 'reviewer' ] \
    || rk_refuse "리뷰어 런은 새 킥오프로 시작합니다 — 원천 런의 매니페스트가 run_profile: reviewer 입니다"
}

# rk_doc_path <key> — the design document a manifest's `설계 문서` key names.
# The key is repo-relative when the document's repository contains it, and
# otherwise the absolute path with its leading separator removed; the two read
# alike, so the driver tells them apart by what exists, in this order, and this
# file must land on the same file the driver does (run.sh, the `DOC` fold).
rk_doc_path() {
  if [ -f "$RK_BASE/$1" ]; then printf '%s' "$RK_BASE/$1"
  elif [ -f "/$1" ]; then printf '%s' "/$1"
  elif [ -d "$RK_BASE/$(dirname "$1")" ]; then printf '%s' "$RK_BASE/$1"
  elif [ -d "/$(dirname "$1")" ]; then printf '%s' "/$1"
  else printf '%s' "$RK_BASE/$1"
  fi
}

# rk_visual_notice — one `고지` line saying whether the design document moved
# since its screens were approved, from the sibling visual-check.sh. A document
# without a visual sidecar or an approval line (`해당 없음`), a missing document
# and a failing check print nothing: the notice only speaks about an approval.
# On `해당 없음` the approval may still stand in an answer of the previous run or
# of a run it follows, so `approval-standing` is asked from the previous run:
# a carried approval under a document that changed beyond blank lines and
# transcribed screen text gives the line, and every other verdict is silent.
rk_visual_notice() {
  local key doc line out chg base ids
  key=$(manifest_field '요소' '설계 문서')
  case "$key" in ''|'(없음)') return 0 ;; esac
  doc=$(rk_doc_path "$key")
  [ -f "$doc" ] && [ -r "$RK_DIR/visual-check.sh" ] || return 0
  line=$(bash "$RK_DIR/visual-check.sh" since-approval "$doc" < /dev/null 2>/dev/null) || return 0
  line=$(printf '%s\n' "$line" | head -n 1)
  case "$line" in
    '') return 0 ;;
    '해당 없음'*) ;;
    *) printf '고지\t%s\n' "$line"; return 0 ;;
  esac
  [ -n "${RK_PRD:-}" ] || return 0
  out=$(bash "$RK_DIR/visual-check.sh" approval-standing "$doc" --run-dir "$RK_PRD" \
    --ledger "$RK_PL" --manifest "$RK_PM" < /dev/null 2>/dev/null) || return 0
  [ "$(head -n 1 <<< "$out")" = '판정 이월 승인' ] || return 0
  chg=$(sed -n 's/^구속 문면 //p' <<< "$out")
  case "$chg" in
    '바뀜 '*) chg=${chg#'바뀜 '}; chg="${chg%% *}줄 ${chg#* }줄" ;;
    '비교 기준 없음'*) chg='비교 기준 없음' ;;
    *) return 0 ;;
  esac
  ids=$(sed -n 's/^화면 //p' <<< "$out")
  # The run ids of `근거 런 <id> 기록 <file>[, 런 <id> 기록 <file>]`, each once.
  base=$(sed -n 's/^근거 //p' <<< "$out" | awk '{
    n = split($0, p, ", ")
    for (i = 1; i <= n; i++) { split(p[i], w, " "); if (!seen[w[2]]++) printf "%s%s", (k++ ? ", " : ""), w[2] }
  }')
  printf '고지\t이전 런 %s 의 화면 승인(%s) 뒤 설계 문서가 바뀌었습니다 (%s) — 다음 시각 생성 단계가 재사용과 다시 생성을 묻습니다\n' \
    "$base" "$ids" "$chg"
}

# rk_approval_carry_notice — one `고지` line per approval a person gave in the
# previous run, or in a run behind it, that the new run cannot bring in, with
# the gate's reason (`gate_chain_approval_lineage`), and one per class whose
# search stopped at a link that does not hold. An approval that comes over is
# not named, and
# a gate child that could not answer prints nothing: the re-kickoff goes on
# either way, and the new run's gate judges again.
rk_approval_carry_notice() {
  local key out res cls rec why from _
  key=$(manifest_field '요소' '설계 문서')
  case "$key" in ''|'(없음)') return 0 ;; esac
  out=$(rk_gate approval-source "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$RK_TMP/approval.err" \
        "$RK_PREV" "$(rk_doc_path "$key")" -)
  while IFS="$TAB" read -r res cls rec why from _; do
    [ "$res" = '못 들임' ] || continue
    case "$rec:$why" in
      '-:계보 '*)
        printf '고지\t이전 런 %s 앞의 계보를 따라가지 못해 %s 승인을 더 찾지 않았습니다 — %s\n' "$from" "$cls" "$why"
        continue ;;
    esac
    rec=${rec##*/}
    if [ "$rec" = "-" ]; then rec=''; else rec="($rec)"; fi
    printf '고지\t이전 런 %s 의 %s 승인%s은 새 런으로 이어받지 못합니다 — %s\n' "$from" "$cls" "$rec" "$why"
  done <<EOF
$out
EOF
  return 0
}

# rk_wide_instant <value> — epoch seconds, or nothing. A trailing `Z` and a
# trailing `±HHMM` are rewritten to `±HH:MM` first, and the driver's own reader
# decides the rest: it renders the value back to itself and refuses an offset
# beyond ±14:00, so no instant the gate would refuse is read here.
rk_wide_instant() {
  local s
  s=$(jq -rn --arg s "$1" '$s | sub("Z$"; "+00:00") | sub("(?<g>[+-])(?<h>[0-9]{2})(?<m>[0-9]{2})$"; "\(.g)\(.h):\(.m)")' 2>/dev/null) || s=''
  [ -n "$s" ] || return 0
  deadline_instant "$s"
}

rk_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# rk_intent — the fenced text under `## 의도`, whole, of the current MANIFEST.
rk_intent() {
  awk '
    $0 == "## 의도" { inb = 1; next }
    inb && /^## / { exit }
    inb && /^```/ { if (fence) exit; fence = 1; next }
    inb && fence { print }
  ' "$MANIFEST"
}

# rk_prev_paths — the previous run's files, from its id and `<base>`.
rk_prev_paths() {
  RK_PM="$RK_BASE/docs/pipeline-run/$RK_PREV.plan.md"
  RK_PG="$RK_BASE/docs/pipeline-grant/$RK_PREV.md"
  RK_PL="$RK_BASE/docs/pipeline-run/$RK_PREV.md"
  RK_PRD=$(rundir_of_run_id "$RK_PREV" 2>/dev/null) || RK_PRD=""
}

# rk_interview_rows — the interview rows of the current MANIFEST.
rk_interview_rows() { manifest_preauth_rows | grep -E '^- `사전 인가` \| 인터뷰 기록=' || true; }
# rk_carry_rows — the provenance rows (first field `이어받은 런=`).
rk_carry_rows() { manifest_preauth_rows | grep -E '^- `사전 인가` \| 이어받은 런=' || true; }
# rk_shape_rows — the `사전 인가` rows that carry a shape.
rk_shape_rows() { manifest_preauth_rows | grep -E '^- `사전 인가` \| 형태=' || true; }

# rk_cut_max <rows…> — the highest cutpoint token over the given target rows,
# or nothing when none of them carries a token in the vocabulary.
rk_cut_max() {
  local row tok i best=0 besttok=""
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    tok=$(manifest_row_fields "$row" '절단점')
    i=$(cutpoint_index "$tok" 2>/dev/null) || continue
    if [ "$i" -gt "$best" ]; then best=$i; besttok=$tok; fi
  done <<EOF
$1
EOF
  printf '%s' "$besttok"
}

# ---------------------------------------------------------------------------
# The gate child. rk_gate <mode> <manifest> <run id> <run dir> <ledger> <grant>
# <stderr file> [<value>…] — prints one fixed token, or one value of a fixed
# shape.
#
#   ended · grant                     끝남|안끝남 · 통과|실패
#   landed <seg>                      착지됨|미착지 — the gate's landing walk
#                                     over the ledger's rows of that id
#   adopt-check <seg> <alias> <row>   통과|라이브|워크트리없음|브랜치다름|원장없음|착지됨
#                                     — the planning-time adoption check, its
#                                     warning mapped to a token
#   pr-import <doc> <seg> <doc key>   들여오기<TAB><PR><TAB><커밋><TAB><브랜치>|아님 —
#                                     들여오기 when the document declares the
#                                     slice `절단점: PR` and the gate's own
#                                     prior-run lookup, over every ledger of
#                                     that document beside the given one,
#                                     picks a `완료` by its pull request
#                                     cutpoint arm and not as a run-outside
#                                     merge, with that row's `PR`, `커밋` and
#                                     `브랜치`, `-` standing for an absent one:
#                                     the planning act of a run that does not
#                                     adopt the segment brings it in while
#                                     that pull request is open at that commit,
#                                     and a merged one only from that `브랜치`
#   halt-source <seg>                 이월|없음|불가 — the halt-answer carry check
#   tip-of <dir> <slug> <branch>      <40 hex>|없음|미상
#   pr-of <dir> <slug> <branch> <head>
#                                     <번호>\t<OPEN|MERGED>\t<40 hex>, or the
#                                     three cells all 없음, 불일치 or 미상
#   pr-view <번호> <slug>             <state>\t<head branch>\t<head 40 hex>\t
#                                     <true|false>\t<owner>\t<base branch>, or 미상
#   sa-ledger <seg>                   the ledger's standing `강제 표면 승인` rows of
#                                     that segment, one per line and as the
#                                     ledger holds them — the gate's own reader,
#                                     so a row whose `중단 답` is missing is not
#                                     among them — or 판정불가 when any line is
#                                     not such a row of that segment
#   sa-verdict <path> <eh> <eb> <em> [<row>]
#                                     the gate's one path verdict: 양쪽 변경,
#                                     통과, 경로 문자, 승인 가능, or given a row
#                                     승인 가능<TAB>맞음 | 승인 가능<TAB>내용 다름
#   confirm-probe <record path>       일치 | 불일치<TAB><bytes> | 없음 | 거부<TAB><사유> |
#                                     판정불가<TAB><사유> — the gate's
#                                     `gate_confirm_probe` on a finished run's
#                                     record, run in the main worktree the
#                                     manifest's target row names for the
#                                     record key's target; a key whose target
#                                     alias cannot be read is 판정불가 with
#                                     `대상 별칭 없음`. It writes nothing into
#                                     the run directory or the ledger
#   dep-park <seg>                    <unmet predecessor keys, space-joined> |
#                                     아님 — `gate_segment_dep_park_unmet`:
#                                     the keys when the segment's last
#                                     `blocked` row is a dependency park
#   cone-dep-park <seg>               <predecessor keys, space-joined> | 아님 |
#                                     미상 — `gate_segment_cone_dep_park_unmet`:
#                                     the keys when the segment's own cone row
#                                     of a router run names the predecessors it
#                                     waits on in `미완 선행`; 미상 when the gate
#                                     could not tell, a segment only a
#                                     predecessor's cone holds included
#   target-of <seg>                  <target alias> | 미상 —
#                                     `gate_segment_target_alias`
#   settle-answers                    per clause whose last `종료 절` row is
#                                     `불가능`, one line
#                                     <절 id><TAB><선택지|-><TAB><shift/기록 이름|-><TAB><기록 다이제스트|->
#                                     — the person's last answer on that
#                                     clause, the gate's
#                                     `gate_clause_settle_answer_row`. The
#                                     record is keyed on a declared clause, not
#                                     always on this one: a request that asks
#                                     about several clauses together is named
#                                     after the first, so several lines may
#                                     name one record. Nothing when there is no
#                                     such clause, and 판정불가 when any line
#                                     is not of that shape or its record is
#                                     keyed on no declared clause. A digest
#                                     that is not 64 hex is `-`
#   approval-source <run id> <doc> <step id|->
#                                     per approval a person gave in that run or
#                                     a run behind it, one line of seven cells —
#                                     들임|못 들임<TAB><부류><TAB><출처 기록|->
#                                     <TAB><출처 줄 or 까닭><TAB><출처 런><TAB>
#                                     <화면 목록|-><TAB><경유 기록|->, the gate's
#                                     `gate_chain_approval_lineage` with no hash
#                                     to hold that run itself to;
#                                     nothing when there is none, and 판정불가
#                                     when any line is not of that shape. The
#                                     manifest is that run's own, never the
#                                     one-row copy: the check reads its design
#                                     document field
#
# The context is the caller's to choose and the gate functions trust it: for
# `adopt-check` and `halt-source` the manifest is a private copy holding only
# the candidate's adoption row, and the run id, run directory, ledger and grant
# are the previous run's. Nothing outside a mode's tokens or shape passes: a
# token mode gives 판정불가, a value mode 미상. No mode calls a gate function
# that writes a ledger row.
# ---------------------------------------------------------------------------
rk_gate() {
  local g="$RK_DIR/gate.sh" out='' mode="$1" a b c d x sa_seg="${8:-}" sa_l sa_bad sa_out
  [ -r "$g" ] && out=$(CC_GATE_SOURCE_ONLY=1 bash -c '
    g=$1; mode=$2; mf=$3; rid=$4; rd=$5; led=$6; gr=$7; err=$8
    shift 8
    a1=${1:-}; a2=${2:-}; a3=${3:-}; a4=${4:-}; a5=${5:-}
    set --
    . "$g" >/dev/null 2>&1 || { printf "판정불가"; exit 0; }
    set +e
    unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
    MANIFEST=$mf; RUN_ID=$rid; RUN_DIR=$rd; LEDGER=$led; GRANT=$gr
    case "${GATE_EXIT_RULE:-}" in ""|*[!0-9]*) printf "판정불가"; exit 0 ;; esac
    rc=0
    case "$mode" in
      ended)
        gate_run_ended_ok skill - 2>"$err" || rc=$?
        if [ "$rc" = "0" ]; then printf "안끝남"
        elif [ "$rc" = "$GATE_EXIT_RULE" ]; then printf "끝남"
        else printf "판정불가"; fi ;;
      grant)
        gate_check_grant 2>"$err" || rc=$?
        if [ "$rc" = "0" ]; then printf "통과"; else printf "실패"; fi ;;
      landed)
        if gate_landing_walk gate_adoption_row_landed <<ROWS
$( { grep -E "^- \`segment\` " "$led" 2>/dev/null || true; } | { grep -F "| id=$a1 |" || true; })
ROWS
        then printf "착지됨"; else printf "미착지"; fi ;;
      pr-import)
        c=$(slice_field "$a1" "$a2" "절단점" 2>/dev/null | tr -d "\`" | sed "s/^[[:space:]]*//; s/[[:space:]]*\$//")
        [ "$(cutpoint_token "$c" 2>/dev/null || true)" = "PR" ] || { printf "아님"; exit 0; }
        DOC=$a1; DOC_KEY=$a3; LEDGER="$(dirname "$led")/rk-pr-import-probe.md"
        if gate_prior_run_landed "$a2" 2>"$err" && [ -z "$GATE_PRIOR_OUTSIDE" ] && [ "$GATE_PRIOR_KIND" = "PR" ] \
           && [ "$(gate_row_field "$GATE_PRIOR_ROW" "상태")" = "완료" ]; then
          pc=$(gate_row_field "$GATE_PRIOR_ROW" "커밋"); pb=$(gate_row_field "$GATE_PRIOR_ROW" "브랜치")
          printf "들여오기\t%s\t%s\t%s" "$(gate_row_field "$GATE_PRIOR_ROW" "PR")" "${pc:--}" "${pb:--}"
        else printf "아님"; fi ;;
      adopt-check)
        gate_adoption_check "$a1" "$a2" "$a3" 2>"$err" || rc=$?
        if [ "$rc" = "0" ]; then printf "통과"; exit 0; fi
        w=$(cat "$err" 2>/dev/null)
        case "$w" in
          *"의 출처 런 원장이 없습니다"*) printf "원장없음" ;;
          *"착지한 세그먼트는 입양하지 않습니다"*) printf "착지됨" ;;
          *"의 스테이지가 아직 살아 있습니다"*) printf "라이브" ;;
          *"체크아웃된 브랜치가"*) printf "브랜치다름" ;;
          *"의 워크트리가 없습니다"*|*"의 레포가 아닙니다"*) printf "워크트리없음" ;;
          *) printf "판정불가" ;;
        esac ;;
      halt-source)
        gate_adoption_halt_source "$a1" 2>"$err" || rc=$?
        case "$rc" in 0) printf "이월" ;; 1) printf "없음" ;; 2) printf "불가" ;; *) printf "판정불가" ;; esac ;;
      tip-of)
        gate_remote_tip_of "$a2" "$a3" "$a1" 2>"$err" ;;
      pr-of)
        gate_remote_pr_of "$a2" "$a3" "$a1" "$a4" 2>"$err" ;;
      pr-view)
        gh=$(gate_remote_gh)
        json=$(GH_PROMPT_DISABLED=1 "$gh" pr view "$a1" -R "$a2" \
                 --json state,headRefName,headRefOid,isCrossRepository,headRepositoryOwner,baseRefName 2>"$err") \
          || { printf "미상"; exit 0; }
        printf "%s" "$json" | jq -r "
          if type != \"object\" then \"미상\" else
            [ (.state // \"\" | tostring), (.headRefName // \"\" | tostring), (.headRefOid // \"\" | tostring),
              (.isCrossRepository | tostring),
              (.headRepositoryOwner | if type == \"object\" then (.login // \"\") else (. // \"\" | tostring) end),
              (.baseRefName // \"\" | tostring) ] | join(\"\t\")
          end" 2>/dev/null || printf "미상" ;;
      pr-merge)
        gh=$(gate_remote_gh)
        json=$(GH_PROMPT_DISABLED=1 "$gh" pr view "$a1" -R "$a2" --json state,mergeCommit,headRefOid 2>"$err") \
          || { printf "미상"; exit 0; }
        printf "%s" "$json" | jq -r "
          if type != \"object\" then \"미상\" else
            [ (.state // \"\" | tostring), (.mergeCommit.oid // \"-\" | tostring), (.headRefOid // \"\" | tostring) ] | join(\"\t\")
          end" 2>/dev/null || printf "미상" ;;
      sa-ledger)
        printf "sa-ledger\n"
        [ -f "$led" ] || exit 0
        gate_surface_approval_ledger_rows "$a1" 2>"$err" ;;
      sa-verdict)
        gate_surface_path_verdict "$a1" "$a2" "$a3" "$a4" "$a5" 2>"$err" ;;
      confirm-probe)
        if ! gate_halt_confirm_record "$a1" 2>"$err"; then printf "없음"; exit 0; fi
        k=${a1##*/}; k=${k%.md}; k=${k%#*}
        al=$(gate_segment_target_alias "$k" 2>"$err")
        [ -n "$al" ] || { printf "판정불가\t대상 별칭 없음"; exit 0; }
        wd=$(target_field "$al" "메인 워크트리" 2>"$err") || wd=""
        gate_confirm_probe "$a1" "$wd" 2>"$err" ;;
      dep-park)
        v=$(gate_segment_dep_park_unmet "$a1" 2>"$err") || rc=$?
        case "$rc" in 0) printf "%s" "$v" ;; 1) printf "아님" ;; *) printf "미상" ;; esac ;;
      cone-dep-park)
        v=$(gate_segment_cone_dep_park_unmet "$a1" 2>"$err") || rc=$?
        case "$rc" in 0) printf "%s" "$v" ;; 1) printf "아님" ;; *) printf "미상" ;; esac ;;
      target-of)
        v=$(gate_segment_target_alias "$a1" 2>"$err")
        if [ -n "$v" ]; then printf "%s" "$v"; else printf "미상"; fi ;;
      settle-answers)
        printf "settle-answers\n"
        [ -f "$led" ] || exit 0
        for k in $(gate_impossible_clause_ids 2>"$err"); do
          o=""; r=""; d=""
          v=$(gate_clause_settle_answer_row "$k" 2>"$err")
          if [ -n "$v" ]; then
            o=$(gate_row_field "$v" "선택지")
            r=$(gate_row_field "$v" "중단 기록"); r="shift/${r##*/}"
            c=${r#shift/clause-}; c=${c%#*}
            case " $(gate_clause_ids | tr "\n" " ") " in *" $c "*) ;; *) r="선언되지 않은 절" ;; esac
            d=$(gate_row_field "$v" "기록 다이제스트")
          fi
          printf "%s\t%s\t%s\t%s\n" "$k" "${o:--}" "${r:--}" "${d:--}"
        done ;;
      approval-source)
        printf "approval-source\n"
        gate_chain_approval_lineage "$a1" - - "$a2" "$a3" 2>"$err" ;;
    esac
  ' _ "$g" "$@" 2>/dev/null)
  case "$mode" in
    ended|grant)
      case "$out" in 끝남|안끝남|통과|실패) ;; *) out='판정불가' ;; esac ;;
    landed)
      case "$out" in 착지됨|미착지) ;; *) out='판정불가' ;; esac ;;
    pr-import)
      IFS="$TAB" read -r a b c d x <<EOF
$out
EOF
      # A branch that is no branch name binds no merged request, as the
      # planning act reads it, and leaves the open-request arms as they are.
      case "$d" in ''|*[!A-Za-z0-9._/-]*) d='-' ;; esac
      if [ "$a" = "들여오기" ] && [ -z "$x" ] && rk_num "$b" \
         && { [ "$c" = "-" ] || { [ -n "$c" ] && case "$c" in *[!0-9a-f]*) false ;; esac; }; }; then
        out="들여오기${TAB}${b}${TAB}${c}${TAB}${d}"
      elif [ "$out" != "아님" ]; then out='판정불가'; fi ;;
    adopt-check)
      case "$out" in 통과|라이브|워크트리없음|브랜치다름|원장없음|착지됨) ;; *) out='판정불가' ;; esac ;;
    halt-source)
      case "$out" in 이월|없음|불가) ;; *) out='판정불가' ;; esac ;;
    tip-of)
      case "$out" in 없음|미상) ;; *) rk_sha40 "$out" || out='미상' ;; esac ;;
    pr-of)
      IFS="$TAB" read -r a b c x <<EOF
$out
EOF
      if [ -n "$x" ]; then out="미상${TAB}미상${TAB}미상"
      elif [ "$a" = "$b" ] && [ "$b" = "$c" ] && { [ "$a" = 없음 ] || [ "$a" = 불일치 ] || [ "$a" = 미상 ]; }; then :
      elif rk_num "$a" && { [ "$b" = OPEN ] || [ "$b" = MERGED ]; } && rk_sha40 "$c"; then :
      else out="미상${TAB}미상${TAB}미상"; fi ;;
    pr-view)
      rk_prview_ok "$out" || out='미상' ;;
    pr-merge)
      # A state word, a merge commit (`-` when none) and a 40-hex head.
      IFS="$TAB" read -r a b c x <<EOF
$out
EOF
      if [ -n "$x" ] || ! rk_sha40 "$c" || { [ "$b" != "-" ] && ! rk_sha40 "$b"; }; then out='미상'
      else case "$a" in ''|*[!A-Z]*) out='미상' ;; esac; fi ;;
    sa-ledger)
      # The header proves the child ran to the reader; every line after it is
      # one row of that segment, or the whole answer is refused — a row half
      # read is never carried.
      case "$out" in
        sa-ledger) out='' ;;
        sa-ledger$'\n'*)
          out=${out#sa-ledger$'\n'}; sa_bad=''
          while IFS= read -r sa_l; do
            case "$sa_l" in
              *[[:cntrl:]]*) sa_bad=1 ;;
              '- `강제 표면 승인` | '*)
                [ "$(manifest_row_fields "$sa_l" '세그먼트')" = "$sa_seg" ] || sa_bad=1 ;;
              *) sa_bad=1 ;;
            esac
          done <<EOF
$out
EOF
          [ -z "$sa_bad" ] || out='판정불가' ;;
        *) out='판정불가' ;;
      esac ;;
    sa-verdict)
      case "$out" in
        '양쪽 변경'|'통과'|'경로 문자'|'승인 가능'|"승인 가능${TAB}맞음"|"승인 가능${TAB}내용 다름") ;;
        *) out='판정불가' ;;
      esac ;;
    confirm-probe)
      # One line of the probe's five shapes; a reason is kept only when it is
      # one line with no control character.
      case "$out" in
        일치|없음) ;;
        "불일치${TAB}"*)
          rk_num "${out#"불일치${TAB}"}" || out='판정불가' ;;
        "거부${TAB}"*|"판정불가${TAB}"*)
          case "${out#*"$TAB"}" in
            ''|*[[:cntrl:]]*) out='판정불가' ;;
          esac ;;
        *) out='판정불가' ;;
      esac ;;
    dep-park|cone-dep-park)
      # `아님`, or the unmet predecessors' keys joined by single spaces.
      case "$out" in
        아님) ;;
        ''|' '*|*' '|*'  '*|*[!A-Za-z0-9._\ -]*) out='미상' ;;
      esac ;;
    target-of)
      case "$out" in ''|*[!A-Za-z0-9._-]*) out='미상' ;; esac ;;
    settle-answers)
      # The header proves the child ran to the reader. Every line after it is
      # one clause's four cells, or the whole answer is refused. The child
      # writes no `shift/` name for a record keyed on an undeclared clause.
      case "$out" in
        settle-answers) out='' ;;
        settle-answers$'\n'*)
          out=${out#settle-answers$'\n'}; sa_out=''; sa_bad=''
          while IFS= read -r sa_l; do
            x=${sa_l//"$TAB"/}
            [ $((${#sa_l} - ${#x})) -eq 3 ] || { sa_bad=1; break; }
            case "$x" in *[[:cntrl:]]*) sa_bad=1; break ;; esac
            IFS="$TAB" read -r a b c d <<EOF
$sa_l
EOF
            [ -n "$a" ] && [ -n "$b" ] && [ -n "$d" ] || { sa_bad=1; break; }
            case "$c" in
              -) ;;
              shift/*/*) sa_bad=1; break ;;
              shift/clause-?*'#'*) ;;
              *) sa_bad=1; break ;;
            esac
            case "$d" in *[!0-9a-f]*) d='-' ;; esac
            [ "${#d}" -eq 64 ] || d='-'
            sa_out="${sa_out}${a}${TAB}${b}${TAB}${c}${TAB}${d}
"
          done <<EOF
$out
EOF
          if [ -n "$sa_bad" ]; then out='판정불가'; else out=$sa_out; fi ;;
        *) out='판정불가' ;;
      esac ;;
    approval-source)
      # As above: the header, then lines of seven cells, none empty, whose first
      # is one of the two results, or the whole answer is refused.
      case "$out" in
        approval-source) out='' ;;
        approval-source$'\n'*)
          out=${out#approval-source$'\n'}; sa_bad=''
          while IFS= read -r sa_l; do
            x=${sa_l//"$TAB"/}
            [ $((${#sa_l} - ${#x})) -eq 6 ] || { sa_bad=1; break; }
            case "$x" in *[[:cntrl:]]*) sa_bad=1; break ;; esac
            case "$TAB$sa_l$TAB" in *"$TAB$TAB"*) sa_bad=1; break ;; esac
            case "$sa_l" in 들임"$TAB"*|'못 들임'"$TAB"*) ;; *) sa_bad=1; break ;; esac
          done <<EOF
$out
EOF
          [ -z "$sa_bad" ] || out='판정불가' ;;
        *) out='판정불가' ;;
      esac ;;
    *) out='판정불가' ;;
  esac
  printf '%s' "$out"
}

rk_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
rk_sha40() { case "$1" in ''|*[!0-9a-f]*) return 1 ;; esac; [ "${#1}" = "40" ]; }
# rk_prview_ok <line> — six TAB cells: a state word, a branch, a 40-hex head,
# true|false, an owner and a base branch, none empty and none with a space.
rk_prview_ok() {
  local s br h cr ow bs x
  case "$1" in *' '*|'') return 1 ;; esac
  IFS="$TAB" read -r s br h cr ow bs x <<EOF
$1
EOF
  [ -z "$x" ] && [ -n "$bs" ] && [ -n "$br" ] && [ -n "$ow" ] || return 1
  case "$s" in *[!A-Z]*) return 1 ;; esac
  rk_sha40 "$h" || return 1
  case "$cr" in true|false) return 0 ;; esac
  return 1
}

# rk_end_mark <stderr file> — the mark between the gate's fixed prefix and fixed
# suffix. The mark itself carries parentheses, so it is never cut at a bracket;
# a mark of several lines yields its first line.
rk_end_mark() {
  local line m pre='the run has already terminated (' suf=') — no new stage is launched'
  line=$(grep -F "$pre" "$1" 2>/dev/null | head -n 1)
  [ -n "$line" ] || return 0
  m=${line#*"$pre"}
  case "$m" in *"$suf"*) m=${m%"$suf"*} ;; esac
  printf '%s' "$m"
}

# rk_ledger_last <ledger> <series> <field> <value> — the last row of that
# series whose field is exactly that value.
rk_ledger_last() {
  local row hit=""
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "$(manifest_row_fields "$row" "$3" | head -n 1)" = "$4" ] && hit=$row
  done <<EOF
$(grep -E "^- \`$2\`" "$1" 2>/dev/null || true)
EOF
  printf '%s' "$hit"
}

# rk_clause_states <ledger> — `<id><TAB><상태|-><TAB><근거>` for each `종료 절`
# id of the current MANIFEST, from the last ledger row of that id.
rk_clause_states() {
  local row cid last st ev
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    cid=$(manifest_row_fields "$row" 'id' | head -n 1)
    [ -n "$cid" ] || continue
    last=$(rk_ledger_last "$1" '종료 절' 'id' "$cid")
    st=$(manifest_row_fields "$last" '상태' | head -n 1)
    ev=$(manifest_row_fields "$last" '근거' | head -n 1)
    printf '%s\t%s\t%s\n' "$cid" "${st:--}" "$ev"
  done <<EOF
$(manifest_clause_rows_raw)
EOF
}

# ---------------------------------------------------------------------------
# Shared predicates — `detect` and `judge` ask the same functions, over the run
# RK_PREV / RK_BASE / MANIFEST name, so the two never disagree on a run.
# ---------------------------------------------------------------------------

# rk_is_live — 0 when any of the four predicates `gate_verb_end_abandoned`
# refuses on holds, so nothing judged adoptable here is refused by the close. A
# count that is not a number reads as alive: a run that cannot be shown idle is
# not taken over.
rk_is_live() {
  local nlive="" nwait=""
  # The counts are taken into variables, not through `$( )`: `await` asks this
  # once per turn of its wait, and a substitution is a fork per question.
  cc_live_stages_into nlive "$RK_PRD" 2>/dev/null
  case "$nlive" in 0) ;; *) return 0 ;; esac
  cc_waiting_fresh_count_into nwait "$RK_PRD" "$RK_PL" 2>/dev/null
  case "$nwait" in 0) ;; *) return 0 ;; esac
  if cc_shift_is_live "$RK_PRD" 2>/dev/null; then return 0; fi
  if cc_relay_is_live "$RK_PRD" 2>/dev/null; then return 0; fi
  return 1
}

# rk_await_live — the waiting predicate `detect`'s `끝남 대기` and `await` share:
# `rk_is_live`, or a non-empty `cc_relay_wait_stages` — a stage whose CLI has
# exited while its supervisor has not yet written the `stage-result` row, and a
# detached apply supervisor, are waited on too.
rk_await_live() {
  rk_is_live && return 0
  [ -n "$(cc_relay_wait_stages "$RK_PRD" 2>/dev/null)" ]
}

# rk_remaining_lines — one `남은 프로세스<TAB><종류><TAB><이름>` line per live
# process of the run RK_PRD names: a stage (`*.pid` whose stage is live), a
# supervisor (`*.sup` whose stage is not live but whose supervisor is), a
# detached apply (`apply:<seg>` of `cc_relay_wait_stages`), a detached clause
# execution (`cx:<clause id>#<round>`, the same enumeration), the shift, the
# relay, and the fresh waiting stages by count.
rk_remaining_lines() {
  local f k seen=" " keys nwait
  for f in "$RK_PRD"/*.pid "$RK_PRD"/*.sup; do
    [ -f "$f" ] || continue
    k=${f##*/}
    case "$k" in *.pid) k=${k%.pid} ;; *.sup) k=${k%.sup} ;; esac
    case "$k" in ''|watch|checks) continue ;; esac
    case "$seen" in *" $k "*) continue ;; esac
    seen="$seen$k "
    if cc_stage_is_live "$RK_PRD" "$k" 2>/dev/null; then
      printf '남은 프로세스\t스테이지\t%s\n' "$k"
    elif cc_supervisor_is_live "$RK_PRD" "$k" 2>/dev/null; then
      printf '남은 프로세스\t감독자\t%s\n' "$k"
    fi
  done
  keys=$(cc_relay_wait_stages "$RK_PRD" 2>/dev/null)
  printf '%s\n' "$keys" | tr ',' '\n' | while IFS= read -r k; do
    case "$k" in
      apply:?*) printf '남은 프로세스\t적용\t%s\n' "${k#apply:}" ;;
      cx:?*) printf '남은 프로세스\t종료 절 분리 실행\t%s\n' "${k#cx:}" ;;
    esac
  done
  if cc_shift_is_live "$RK_PRD" 2>/dev/null; then printf '남은 프로세스\t교대\t-\n'; fi
  if cc_relay_is_live "$RK_PRD" 2>/dev/null; then printf '남은 프로세스\t중계\t-\n'; fi
  nwait=$(cc_waiting_fresh_count "$RK_PRD" "$RK_PL" 2>/dev/null)
  case "$nwait" in 0) ;; *) printf '남은 프로세스\t대기 스테이지\t%s\n' "${nwait:--}" ;; esac
  return 0
}

# rk_clauses_all_met <states> — 0 when the manifest declares at least one
# `종료 절` and the ledger left every one of them `충족` or `이관` (a clause
# whose evidence exists only after the run ends, its material handed over to
# the morning report).
rk_clauses_all_met() {
  local nclause=0 nmet=0 cid cst cev
  while IFS="$TAB" read -r cid cst cev; do
    [ -n "$cid" ] || continue
    nclause=$((nclause + 1))
    case "$cst" in 충족|이관) nmet=$((nmet + 1)) ;; esac
  done <<EOF
$1
EOF
  [ "$nclause" -ge 1 ] && [ "$nclause" = "$nmet" ]
}

# rk_invalidated <unresolved blocked> — 0 when a forced surface move left the
# run's run-scope block `무효화`.
rk_invalidated() {
  printf '%s\n' "$1" | awk -F '\t' '$1 == "무효화" && $2 == "강제 표면 이동" { f = 1 } END { exit !f }'
}

# rk_gate_ended <stderr file> — 끝남 | 안끝남 | 판정불가, the gate's own word.
rk_gate_ended() {
  rk_gate ended "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$1"
}

# ---------------------------------------------------------------------------
# Adoption — which unlanded segments of the previous run (RK_PREV / RK_BASE,
# MANIFEST its private copy, RK_PL its ledger, RK_PRD its run directory) the new
# run may adopt. One function decides, for `adopt`, `render-manifest`,
# `verify-subset` and, through its offline layer only, `detect`.
# ---------------------------------------------------------------------------

# rk_adopt_row <segment> <branch> <worktree> <PR> — the `세그먼트 입양` row,
# naming the previous run as its source.
rk_adopt_row() {
  printf -- '- `세그먼트 입양` | 세그먼트=%s | 브랜치=%s | 워크트리=%s | 출처 런=%s | PR=%s' "$1" "$2" "$3" "$RK_PREV" "$4"
}

# rk_adopt_take_label / rk_adopt_redo_label / rk_adopt_keep_label <segment>
# <PR> [<branch> <head>] — the answers a person may give to the adoption
# question: take, and either redo or, for a candidate carrying
# `미입양=PR들여오기`, keep. A PR cell of `-` reads `PR 없음`.
rk_adopt_pr_label() { if [ "$1" = "-" ]; then printf 'PR 없음'; else printf 'PR #%s' "$1"; fi; }
rk_adopt_take_label() { printf '이어받기 — %s · %s · %s · %s' "$1" "$(rk_adopt_pr_label "$2")" "$3" "$(printf '%s' "$4" | cut -c1-12)"; }
rk_adopt_redo_label() { printf '다시 하기 — %s · %s' "$1" "$(rk_adopt_pr_label "$2")"; }
rk_adopt_keep_label() { printf '그대로 두기 — %s · %s' "$1" "$(rk_adopt_pr_label "$2")"; }

# rk_merge_adopt_row <segment> <alias> <PR> <merge commit> <PR head> — the
# `머지 입양` row, naming the previous run as its source.
rk_merge_adopt_row() {
  printf -- '- `머지 입양` | 세그먼트=%s | 대상=%s | PR=%s | 머지 커밋=%s | PR 헤드=%s | 출처 런=%s' "$1" "$2" "$3" "$4" "$5" "$RK_PREV"
}

# rk_merge_adopt_take_label <segment> <PR> <merge commit> — the take answer of
# a merged pull request with no fix pull request of its own: the adoption
# question's take label with `머지됨` where the branch stands.
rk_merge_adopt_take_label() { rk_adopt_take_label "$1" "$2" '머지됨' "$3"; }

# rk_merge_src_row <segment> — the MANIFEST's `머지 입양` row of that segment.
rk_merge_src_row() {
  { grep -E '^- `머지 입양`' "$MANIFEST" 2>/dev/null || true; } | { grep -F -- "| 세그먼트=$1 |" || true; } | head -n 1
}

# rk_merge_fix_silent <segment> <PR|-> — 0 when the fix-branch check's
# `입양불가` line of a segment is left out: the segment has a `머지 입양` row and
# the previous run recorded no pull request of its own for it (no number, or
# the merged request's own number). Such a line would only say there is no fix
# to take over, and the segment's `머지입양후보` line speaks for it. A fix branch
# that carries a pull request of its own keeps its `입양불가` line with its
# cause, so a fix pull request the new run does not take over — left open on
# the remote — is reported beside the merged request's line.
rk_merge_fix_silent() {
  local mrow mpr
  mrow=$(rk_merge_src_row "$1")
  [ -n "$mrow" ] || return 1
  rk_num "$2" || return 0
  mpr=$(manifest_row_fields "$mrow" 'PR' | head -n 1)
  [ "$2" = "$mpr" ]
}

# rk_merge_open_obligations <segment> [전체] — how many `리뷰 의무` ids of that
# segment the previous ledger leaves `미이행` (each id read by its last row), or,
# with `전체`, how many it issued at all. The keys are cut with
# `length("<key>") + 1`, so a byte-counting awk reads the Korean keys as a
# character-counting one does.
rk_merge_open_obligations() {
  RM_K="$1" RM_W="${2:-미이행}" awk '
    index($0, "- `리뷰 의무` | ") != 1 { next }
    {
      n = split($0, a, / \| /); id = ""; sg = ""; st = ""
      for (i = 2; i <= n; i++) {
        s = a[i]; sub(/[[:space:]]+$/, "", s)
        if (index(s, "의무 id=") == 1) id = substr(s, length("의무 id=") + 1)
        else if (index(s, "세그먼트=") == 1) sg = substr(s, length("세그먼트=") + 1)
        else if (index(s, "상태=") == 1) st = substr(s, length("상태=") + 1)
      }
      if (sg == ENVIRON["RM_K"] && id != "") last[id] = st
    }
    END { c = 0; for (k in last) if (ENVIRON["RM_W"] == "전체" || last[k] == "미이행") c++; print c }
  ' "$RK_PL" 2>/dev/null || printf '0'
}

# rk_merge_unread <segment> — 0 when the segment has a `머지 입양` row and the
# previous run left no evidence that any review read the merged request: its
# issued obligations are not all fulfilled, and the first `cycle` row of the
# segment after the obligation's issuing row (`상태=미이행`, the first one) is
# missing or does not carry `입양 줄=예`. The new run's gate exempts a segment
# paired with a `세그먼트 입양` row from that very check, and its first review
# of the fix branch reads base...fix branch, which leaves the merge commit's
# own changes out — so such a segment's fix branch is never paired, and the
# new run reviews the merged request again on the adoption line. A source that
# was itself paired records no `입양 줄`, so unless its obligation was
# fulfilled it is not paired again either: a second review of the merged
# request is the cost, never a merge nobody read.
rk_merge_unread() {
  [ -n "$(rk_merge_src_row "$1")" ] || return 1
  if [ "$(rk_merge_open_obligations "$1" 전체)" != "0" ] && [ "$(rk_merge_open_obligations "$1")" = "0" ]; then
    return 1
  fi
  # A ledger awk cannot read prints nothing, which reads as unread.
  [ "$(RM_K="$1" awk '
    # The last field of a key wins, as the gate reads a row.
    function fld(name,   n, i, a, s, v) {
      n = split($0, a, / \| /); v = ""
      for (i = 2; i <= n; i++) {
        s = a[i]; sub(/[[:space:]]+$/, "", s)
        if (index(s, name "=") == 1) v = substr(s, length(name "=") + 1)
      }
      return v
    }
    !iss && index($0, "- `리뷰 의무` | ") == 1 && fld("세그먼트") == ENVIRON["RM_K"] && fld("상태") == "미이행" { iss = 1; next }
    iss && index($0, "- `cycle` | ") == 1 && fld("세그먼트") == ENVIRON["RM_K"] { seen = (fld("입양 줄") == "예"); exit }
    END { print (seen ? "읽음" : "안읽음") }
  ' "$RK_PL" 2>/dev/null)" != "읽음" ]
}

# rk_ledger_seg_rows <key> — the ledger's `segment` rows of that id, in order.
rk_ledger_seg_rows() {
  { grep -E '^- `segment` ' "$RK_PL" 2>/dev/null || true; } | { grep -F "| id=$1 |" || true; }
}

# rk_rows_last_field <rows> <field> — the last non-empty value of that field.
rk_rows_last_field() {
  local row v hit=""
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    v=$(manifest_row_fields "$row" "$2" | head -n 1)
    [ -n "$v" ] && hit=$v
  done <<EOF
$1
EOF
  printf '%s' "$hit"
}

# rk_adopt_manifest <row> <out> — the current MANIFEST with every
# `세그먼트 입양` row removed and this one row written at the end of `## 인가`.
# A source that adopted the segment itself carries its own adoption row, and
# the gate reads the first row of a segment only, so the old one must go. Every
# `강제 표면 승인` row goes with them: such a row stands under an adoption row,
# and one left behind with no adoption row is a manifest the check refuses.
rk_adopt_manifest() {
  ( umask 077; RA_ROW="$1" awk '
      function put() { if (!done && sec == "## 인가") { print ENVIRON["RA_ROW"]; done = 1 } }
      /^- `세그먼트 입양`/ { next }
      /^- `머지 입양`/ { next }
      /^- `강제 표면 승인`/ { next }
      /^## / { put(); for (i = 1; i <= nb; i++) print ""; nb = 0; sec = $0; print; next }
      /^$/ { nb++; next }
      { for (i = 1; i <= nb; i++) print ""; nb = 0; print }
      END { put(); for (i = 1; i <= nb; i++) print "" }
    ' "$MANIFEST" > "$2" ) 2>/dev/null || return 1
  chmod 600 "$2" 2>/dev/null
}

# rk_adopt_causes <key> — the cause cells of a parked segment: one
# `원인=<행 종류>:<줄>` per `blocked` row anchored on it, `중단 답` row
# answering `세그먼트 park` on it, and `자율 승인` row consuming a refusal on
# it, in ledger order; `원인=없음` when there is none.
rk_adopt_causes() {
  local out
  out=$(RC_K="$1" awk '
    function fld(name,   n, i, a, s) {
      n = split($0, a, / \| /)
      for (i = 2; i <= n; i++) { s = a[i]; sub(/[[:space:]]+$/, "", s); if (s == name) return 1 }
      return 0
    }
    index($0, "- `blocked` | ") == 1 && fld("앵커 세그먼트=" ENVIRON["RC_K"]) { printf "\t원인=blocked:%d", NR }
    index($0, "- `중단 답` | ") == 1 && fld("세그먼트=" ENVIRON["RC_K"]) && fld("선택지=세그먼트 park") { printf "\t원인=중단 답:%d", NR }
    index($0, "- `자율 승인` | ") == 1 && fld("세그먼트=" ENVIRON["RC_K"]) && fld("결정=거절 소비") { printf "\t원인=자율 승인:%d", NR }
  ' "$RK_PL" 2>/dev/null)
  [ -n "$out" ] || out="${TAB}원인=없음"
  printf '%s' "$out"
}

# rk_adopt_halts <key> — the previous run's unanswered halt records whose stage
# the ledger's `stage-result` rows put on this segment, comma-joined. A record
# whose stage no row names stays with the run-wide count only.
rk_adopt_halts() {
  local name stage seg hits="" rest
  rk_unanswered_halt_names "$RK_PRD" "$RK_PL"
  rest="$RK_HALT_LIST"
  while [ -n "$rest" ]; do
    name=${rest%%, *}
    case "$rest" in *', '*) rest=${rest#*, } ;; *) rest='' ;; esac
    case "$name" in shift/*|'') continue ;; esac
    stage=${name%.md}; stage=${stage%%#*}
    seg=$(rk_rows_last_field "$( { grep -E '^- `stage-result` ' "$RK_PL" 2>/dev/null || true; } | { grep -F "| 스테이지=$stage |" || true; })" '세그먼트')
    [ "$seg" = "$1" ] && hits="${hits:+$hits,}$name"
  done
  printf '%s' "$hits"
}

# rk_adopt_candidates <target rows> <full|offline> — one line per segment of the
# previous ledger the gate's landing walk finds unlanded:
#   입양후보<TAB><seg><TAB><B><TAB><W><TAB><PR><TAB><HEAD>[<TAB><꼬리>…]
#   입양불가<TAB><seg><TAB><PR|-><TAB><사유>[<TAB>미입양=PR들여오기]
# `offline` reads the ledger only (conditions 3 and 4) and is what `detect`
# asks; `full` reads the graph values (G_DESIGN_PLANNED, G_DESIGN_OUT,
# G_DOC_SHA, G_DOC_NOW, G_PLAN, set before), the worktree and the remote too. The first condition that fails
# names the reason. RK_AUTO selects the seat's branch. Both layers end a line
# with `미입양=PR들여오기` when the gate child's `pr-import` answers 들여오기
# over the document at `<base>`, read without the network — an `입양후보` line
# only when the answer's `PR` and `커밋` are the line's PR and HEAD, or, in the
# full layer, when the answer names another PR that is open at that `커밋` or
# merged from the answer's `브랜치` (a `seg/*-<seg>` branch) into the target's
# base branch, followed then by `들여올PR=<번호>`.
rk_adopt_candidates() {
  local trows="$1" layer="$2" key keys rows last W B anchor n h wh rt ph ab slug al row tal
  local cg tcg tbase cur hd st tip prl pn ps ph2 pv vs vb vh vc vo vbase tail tok mcopy err doc docf dcopy first pre halts
  local pdoc pim pip pic pibr cim nopr
  RK_CAND_KW=''
  keys=$( { grep -E '^- `segment` ' "$RK_PL" 2>/dev/null || true; } | while IFS= read -r row; do manifest_row_fields "$row" 'id' | head -n 1; printf '\n'; done | awk 'NF && !seen[$0]++')
  err="$RK_TMP/adopt.err"
  pdoc=$(rk_copy "$(rk_doc_path "$(manifest_field '요소' '설계 문서')")" adopt-prdoc.md) || pdoc=''
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    [ "$(rk_gate landed "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$key")" = "미착지" ] || continue
    # The pull request cutpoint cell: a segment the new run does not adopt may
    # be brought in by its planning act as done, so its second answer is to
    # leave it, not to do it again. A child that cannot answer adds no cell.
    # The planning act brings an open pull request in only at the `커밋` of the
    # row the lookup picked, so a candidate carries the cell only when its pull
    # request and head are that row's, or when the row names another request
    # the full layer reads, just before the line is printed, as open at that
    # `커밋` or merged from the row's `브랜치` into the target's base branch;
    # an `입양불가` line, whose head nobody
    # read, carries it whenever the lookup picked such a row, and item 8's
    # screen states that condition for it.
    pim=''; pip=''; pic=''; pibr=''
    if [ -n "$pdoc" ]; then
      IFS="$TAB" read -r pim pip pic pibr <<EOF
$(rk_gate pr-import "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$pdoc" "$key" "$(manifest_field '요소' '설계 문서')")
EOF
    fi
    [ "$pic" != "-" ] || pic=''
    [ "$pibr" != "-" ] || pibr=''
    if [ "$pim" = "들여오기" ]; then pim="${TAB}미입양=PR들여오기"; else pim=''; pip=''; pic=''; pibr=''; fi
    rows=$(rk_ledger_seg_rows "$key")
    last=$(printf '%s\n' "$rows" | tail -n 1)
    anchor=$( { grep -E '^- `원격 판독` ' "$RK_PL" 2>/dev/null || true; } | { grep -F "| 세그먼트=$key |" || true; } \
              | { grep -vF '| 원격 팁=미상 |' || true; } | tail -n 1)
    # An anchor whose `PR`, `PR 상태` and `PR HEAD` all read `없음` is a
    # segment stopped before its pull request: its PR cell is `-`, never the
    # number an earlier `segment` row may carry.
    nopr=0
    if [ -n "$anchor" ] && [ "$(manifest_row_fields "$anchor" 'PR' | head -n 1)" = "없음" ] \
       && [ "$(manifest_row_fields "$anchor" 'PR 상태' | head -n 1)" = "없음" ] \
       && [ "$(manifest_row_fields "$anchor" 'PR HEAD' | head -n 1)" = "없음" ]; then
      nopr=1
    fi
    n=$(manifest_row_fields "$anchor" 'PR' | head -n 1)
    if [ "$nopr" = "1" ]; then n='-'
    else
      rk_num "$n" || n=$(rk_rows_last_field "$rows" 'PR')
      rk_num "$n" || n='-'
    fi
    tok=''
    # 0 — the fix branch of a merged request carries no pull request of its
    # own: it is not taken over, and `rk_merge_fix_silent` leaves its line
    # out. The new run reviews the merged request again from a worktree of
    # its own, and the old commits stay where they are.
    if [ "$nopr" = "1" ] && [ -n "$(rk_merge_src_row "$key")" ]; then tok='PR기록없음'; fi
    # 1 — the seat does not adopt a segment it last parked.
    if [ "$layer" = "full" ] && [ "$RK_AUTO" = "1" ] && [ "$(manifest_row_fields "$last" '상태' | head -n 1)" = "park" ]; then
      tok='park'
    fi
    # 2 — the new run does not design again, and the key is a slice of the
    # document the graph measured (or the plan's implement step, with no
    # slicing section). Three cases, in order:
    #   the remaining plan runs a design step       → 설계재실행;
    #   the graph took the design step out          → the document copy must be
    #     the frozen one it measured, else 설계재실행;
    #   the plan never had a design step            → a document the manifest
    #     names must be the one the graph measured, else 문서바뀜; with no
    #     document only the implement step is compared.
    if [ -z "$tok" ] && [ "$layer" = "full" ]; then
      dcopy=''
      if [ "$G_DESIGN_PLANNED" = "1" ]; then tok='설계재실행'
      elif [ "$G_DESIGN_OUT" = "1" ]; then
        doc=$(manifest_field '요소' '설계 문서'); docf=$(rk_doc_path "$doc")
        dcopy=$(rk_copy "$docf" adopt-doc.md) || dcopy=''
        if [ -z "$dcopy" ] || [ "$(rk_sha "$dcopy")" != "$G_DOC_SHA" ]; then tok='설계재실행'; fi
      else
        doc=$(manifest_field '요소' '설계 문서')
        case "$doc" in
          ''|'(없음)') ;;
          *)
            docf=$(rk_doc_path "$doc")
            dcopy=$(rk_copy "$docf" adopt-doc.md) || dcopy=''
            if [ -z "$dcopy" ] || [ "$(rk_sha "$dcopy")" != "$G_DOC_NOW" ]; then tok='문서바뀜'; fi
            ;;
        esac
      fi
      if [ -z "$tok" ]; then
        if [ -n "$dcopy" ] && grep -qxF '## 구현 슬라이싱' "$dcopy"; then
          slice_ids "$dcopy" | grep -qxF -- "$key" || tok='슬라이스다름'
        else
          first=$(printf '%s' "$G_PLAN" | jq -r '[.steps[]? | select(type == "object" and .skill == "implement") | .id // empty][0] // empty' 2>/dev/null)
          [ -n "$first" ] && [ "$first" = "$key" ] || tok='슬라이스다름'
        fi
      fi
    fi
    # 3 — the worktree and branch the segment's rows recorded.
    W=$(rk_rows_last_field "$rows" '워크트리')
    B=$(rk_rows_last_field "$rows" '브랜치')
    ab=$(manifest_row_fields "$anchor" '브랜치' | head -n 1)
    [ -n "$B" ] || B=$ab
    [ -n "$tok" ] || [ -n "$W" ] || tok='워크트리없음'
    # 4 — the anchor: the gate's last readable `원격 판독` row of that key.
    if [ -z "$tok" ]; then
      wh=$(manifest_row_fields "$anchor" '워크트리 HEAD' | head -n 1)
      rt=$(manifest_row_fields "$anchor" '원격 팁' | head -n 1)
      ph=$(manifest_row_fields "$anchor" 'PR HEAD' | head -n 1)
      # A pull-request-less anchor: its worktree HEAD is a full sha and the
      # remote tip is absent or that HEAD.
      if [ "$nopr" = "1" ]; then
        if ! rk_sha40 "$wh" || { [ "$rt" != "없음" ] && [ "$rt" != "$wh" ]; }; then tok='HEAD불일치'
        elif [ "$ab" != "$B" ]; then tok='브랜치다름'
        fi
      elif [ -z "$anchor" ] || ! rk_num "$(manifest_row_fields "$anchor" 'PR' | head -n 1)"; then tok='PR기록없음'
      elif [ "$(manifest_row_fields "$anchor" 'PR 상태' | head -n 1)" != "OPEN" ]; then tok='PR닫힘'
      elif ! rk_sha40 "$wh" || [ "$wh" != "$rt" ] || [ "$wh" != "$ph" ]; then tok='HEAD불일치'
      elif [ "$ab" != "$B" ]; then tok='브랜치다름'
      fi
    fi
    # 4b — the fix branch of a merged request no review of the previous run
    # read on the adoption line is not taken over (`rk_merge_unread`): its
    # segment's `머지입양후보` line then carries no worktree, and the new run
    # reviews the merged request again.
    if [ -z "$tok" ] && rk_merge_unread "$key"; then tok='머지입양미리뷰'; fi
    h=$wh
    if [ -n "$tok" ]; then rk_merge_fix_silent "$key" "$n" || printf '입양불가\t%s\t%s\t%s%s\n' "$key" "$n" "$tok" "$pim"; continue; fi
    cim=$pim
    { [ "$pip" = "$n" ] && [ "$pic" = "$h" ]; } || cim=''
    if [ "$layer" != "full" ]; then
      printf '입양후보\t%s\t%s\t%s\t%s\t%s%s\n' "$key" "$B" "$W" "$n" "$h" "$cim"
      RK_CAND_KW="${RK_CAND_KW}${key}${TAB}${W}"$'\n'
      continue
    fi

    # 5 — the worktree belongs to the segment's target and has B checked out.
    slug=$(rk_rows_last_field "$rows" '레포')
    al=''; tcg=''; tbase=''
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      [ -n "$slug" ] && [ "$(manifest_row_fields "$row" '원격 슬러그' | head -n 1)" = "$slug" ] || continue
      al=$(manifest_row_fields "$row" '별칭' | head -n 1)
      tcg=$(manifest_row_fields "$row" '공통 git 디렉터리' | head -n 1)
      tbase=$(manifest_row_fields "$row" '베이스 브랜치' | head -n 1)
      break
    done <<EOF
$trows
EOF
    cg=''; cur=''; hd=''; st=''
    if [ -d "$W" ]; then
      cg=$( { cd "$W" && git --no-optional-locks rev-parse --path-format=absolute --git-common-dir; } 2>/dev/null)
      cur=$( { cd "$W" && git --no-optional-locks symbolic-ref --quiet --short HEAD; } 2>/dev/null)
      hd=$( { cd "$W" && git --no-optional-locks rev-parse HEAD; } 2>/dev/null)
      st=$( { cd "$W" && git --no-optional-locks status --porcelain --untracked-files=all; } 2>/dev/null || printf '읽지 못함')
    fi
    if [ -z "$al" ] || [ ! -d "$W" ] || [ -z "$cg" ] || [ "$cg" != "$tcg" ]; then tok='워크트리없음'
    elif [ "$cur" != "$B" ]; then tok='브랜치다름'
    # 6 — its HEAD is the anchor's, and nothing is uncommitted.
    elif [ "$hd" != "$h" ]; then tok='HEAD불일치'
    elif [ -n "$st" ]; then tok='작업트리변경'
    fi
    # 7 — the remote tip of B.
    if [ -z "$tok" ]; then
      tip=$(rk_gate tip-of "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$W" "$slug" "$B")
      case "$tip" in
        미상) tok='PR판독불가' ;;
        "$h") ;;
        없음) [ "$nopr" = "1" ] || tok='HEAD불일치' ;;
        *) tok='HEAD불일치' ;;
      esac
    fi
    # 8 — the gate's pull request of B: one open, the anchor's number; none at
    # all for a pull-request-less anchor, where a request opened after it is
    # one this check did not compare.
    if [ -z "$tok" ]; then
      prl=$(rk_gate pr-of "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$W" "$slug" "$B" "$h")
      IFS="$TAB" read -r pn ps ph2 <<EOF
$prl
EOF
      if [ "$nopr" = "1" ]; then
        case "$pn" in
          미상) tok='PR판독불가' ;;
          없음) ;;
          불일치) tok='PR불일치' ;;
          *) if [ "$ps" = "MERGED" ]; then tok='PR닫힘'; else tok='PR불일치'; fi ;;
        esac
      else
        case "$pn" in
          미상) tok='PR판독불가' ;;
          불일치) tok='PR불일치' ;;
          없음) tok='PR닫힘' ;;
          *) if [ "$ps" = "MERGED" ]; then tok='PR닫힘'; elif [ "$pn" != "$n" ]; then tok='PR불일치'; fi ;;
        esac
      fi
    fi
    # 9 — the pull request itself: open, from the target's own repository, on
    # B at h, against the target's base branch. A pull-request-less anchor has
    # none to view.
    if [ -z "$tok" ] && [ "$nopr" != "1" ]; then
      pv=$(rk_gate pr-view "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$n" "$slug")
      if [ "$pv" = "미상" ]; then tok='PR판독불가'
      else
        IFS="$TAB" read -r vs vb vh vc vo vbase <<EOF
$pv
EOF
        if [ "$vs" != "OPEN" ]; then tok='PR닫힘'
        elif [ "$vb" != "$B" ]; then tok='PR불일치'
        elif [ "$vh" != "$h" ]; then tok='HEAD불일치'
        elif [ "$vc" != "false" ] || [ "$vo" != "${slug%%/*}" ]; then tok='포크PR'
        elif [ "$vbase" != "$tbase" ]; then tok='베이스다름'
        fi
      fi
    fi
    # 10 — the landing walk again, then the gate's planning-time adoption check
    # on a private copy carrying this one adoption row.
    row=$(rk_adopt_row "$key" "$B" "$W" "$n")
    mcopy="$RK_TMP/adopt.$key.plan.md"
    if [ -z "$tok" ]; then
      case "$(rk_gate landed "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$key")" in
        미착지) ;;
        착지됨) tok='착지됨' ;;
        *) tok='판정불가' ;;
      esac
    fi
    if [ -z "$tok" ]; then
      rk_adopt_manifest "$row" "$mcopy" || tok='판정불가'
    fi
    if [ -z "$tok" ]; then
      tal=$(rk_gate adopt-check "$mcopy" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$key" "$al" "$row")
      [ "$tal" = "통과" ] || tok=$tal
    fi
    # 11 — the gate's halt-answer carry check on the same copy.
    tail=''
    if [ -z "$tok" ]; then
      case "$(rk_gate halt-source "$mcopy" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$key")" in
        불가) if [ "$RK_AUTO" = "1" ]; then tok='중단답이월불가'; else tail="${TAB}이월=불가"; fi ;;
        이월) tail="${TAB}이월=재수렴" ;;
        없음) ;;
        *) tok='판정불가' ;;
      esac
    fi
    rm -f "$mcopy"
    if [ -n "$tok" ]; then rk_merge_fix_silent "$key" "$n" || printf '입양불가\t%s\t%s\t%s%s\n' "$key" "$n" "$tok" "$pim"; continue; fi
    pre=''
    if [ "$RK_AUTO" != "1" ] && [ "$(manifest_row_fields "$last" '상태' | head -n 1)" = "park" ]; then
      pre="${TAB}마지막행=park$(rk_adopt_causes "$key")"
    fi
    halts=$(rk_adopt_halts "$key")
    [ -z "$halts" ] || pre="${pre}${TAB}중단기록=$halts"
    # A row naming another pull request than the candidate's — a slice done
    # again on a new request — is brought in when that request is open at the
    # row's `커밋`, or merged from the row's `브랜치` (a segment branch of this
    # slice, which a row written before the driver recorded `브랜치` lacks)
    # into the target's base branch, so the cell then names it. Whether the
    # merge commit is on that base the planning act decides with a fetch, which
    # this read-only call does not make.
    if [ -n "$pim" ] && [ -z "$cim" ] && rk_num "$pip" && [ "$pip" != "$n" ]; then
      IFS="$TAB" read -r vs vb vh vc vo vbase <<EOF
$(rk_gate pr-view "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$err" "$pip" "$slug")
EOF
      if { [ "$vs" = "MERGED" ] && [ -n "$pibr" ] && [ "$vb" = "$pibr" ] && [ -n "$tbase" ] && [ "$vbase" = "$tbase" ] \
             && case "$pibr" in seg/*-"$key") true ;; *) false ;; esac; } \
         || { [ "$vs" = "OPEN" ] && [ -n "$pic" ] && [ "$vh" = "$pic" ]; }; then
        cim="${pim}${TAB}들여올PR=${pip}"
      fi
    fi
    printf '입양후보\t%s\t%s\t%s\t%s\t%s%s%s%s\n' "$key" "$B" "$W" "$n" "$h" "$pre" "$tail" "$cim"
    RK_CAND_KW="${RK_CAND_KW}${key}${TAB}${W}"$'\n'
  done <<EOF
$keys
EOF
  rk_merge_adopt_candidates "$trows" "$layer"
  return 0
}

# rk_merge_adopt_candidates <target rows> <full|offline> — one line per
# `머지 입양` row of the previous manifest whose review the previous run left
# open:
#   머지입양후보<TAB><seg><TAB><PR><TAB><M><TAB><PR 헤드>[<TAB><수정 브랜치 워크트리>]
#   입양불가<TAB><seg><TAB><PR><TAB><사유>
# Three cases, from the previous ledger and, in the full layer, the remote:
#   the segment's last row is `완료`, or the `머지됨` a merged fix ended on, and
#     its issued obligations are all fulfilled — no line;
#   the segment's fix branch is itself a candidate above (an open fix pull
#     request) — the line carries that worktree, and the new run takes both rows;
#     a fix branch whose merged request no review of the source read on the
#     adoption line is never such a candidate (`rk_merge_unread`), so its
#     segment falls to the next case;
#   otherwise — the line alone, and the new run reviews the merged request again
#     from its own derived worktree; fix commits with no open pull request stay
#     in the old worktree.
# The full layer also asks that the key be one of the plan's implement steps
# (a run with no design document), and that the request still be merged at the
# row's merge commit and head: `머지입양다름` otherwise, `머지입양판독불가` when
# it cannot be read. Run after `rk_adopt_candidates`'s own loop, whose
# candidate worktrees it reads from RK_CAND_KW.
rk_merge_adopt_candidates() {
  local trows="$1" layer="$2" mrow mseg mal mpr mm mh mtok mslug row ids out ms mmc mhd mw
  while IFS= read -r mrow; do
    [ -n "$mrow" ] || continue
    mseg=$(manifest_row_fields "$mrow" '세그먼트' | head -n 1)
    mal=$(manifest_row_fields "$mrow" '대상' | head -n 1)
    mpr=$(manifest_row_fields "$mrow" 'PR' | head -n 1)
    mm=$(manifest_row_fields "$mrow" '머지 커밋' | head -n 1)
    mh=$(manifest_row_fields "$mrow" 'PR 헤드' | head -n 1)
    # A segment that ended on its fulfilled obligations is not a candidate: its
    # last row is `완료`, or the `머지됨` a merged fix ended on. One whose run
    # stopped elsewhere (a `park`, a fix pull request still open) stays one,
    # so the next run sees it even when its fix cannot be taken over.
    case "$(manifest_row_fields "$(rk_ledger_seg_rows "$mseg" | tail -n 1)" '상태' | head -n 1)" in
      완료|머지됨)
        if [ "$(rk_merge_open_obligations "$mseg" 전체)" != "0" ] \
           && [ "$(rk_merge_open_obligations "$mseg")" = "0" ]; then
          continue
        fi ;;
    esac
    mtok=''
    if [ "$layer" = "full" ]; then
      ids=$(printf '%s' "$G_PLAN" | jq -r '.steps[]? | select(type == "object" and .skill == "implement") | .id // empty' 2>/dev/null)
      printf '%s\n' "$ids" | grep -qxF -- "$mseg" || mtok='슬라이스다름'
      if [ -z "$mtok" ]; then
        mslug=''
        while IFS= read -r row; do
          [ -n "$row" ] || continue
          [ "$(manifest_row_fields "$row" '별칭' | head -n 1)" = "$mal" ] || continue
          mslug=$(manifest_row_fields "$row" '원격 슬러그' | head -n 1)
          break
        done <<EOF
$trows
EOF
        out=''
        [ -z "$mslug" ] || out=$(rk_gate pr-merge "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$RK_TMP/adopt.err" "$mpr" "$mslug")
        if [ -z "$out" ] || [ "$out" = "미상" ]; then mtok='머지입양판독불가'
        else
          IFS="$TAB" read -r ms mmc mhd <<EOF
$out
EOF
          { [ "$ms" = "MERGED" ] && [ "$mmc" = "$mm" ] && [ "$mhd" = "$mh" ]; } || mtok='머지입양다름'
        fi
      fi
    fi
    if [ -n "$mtok" ]; then printf '입양불가\t%s\t%s\t%s\n' "$mseg" "$mpr" "$mtok"; continue; fi
    mw=$(printf '%s' "$RK_CAND_KW" | awk -F '\t' -v k="$mseg" '$1 == k { print $2; exit }')
    printf '머지입양후보\t%s\t%s\t%s\t%s%s\n' "$mseg" "$mpr" "$mm" "$mh" "${mw:+$TAB$mw}"
  done <<EOF
$( { grep -E '^- `머지 입양`' "$MANIFEST" 2>/dev/null || true; } )
EOF
  return 0
}

# ---------------------------------------------------------------------------
# Enforcement-surface approvals of an adopted segment. A person approved a
# path's bytes once — at a kickoff (a manifest row) or at the shift halt of a
# run (a ledger row the gate wrote after that person's answer) — and the
# approval travels with the adoption, never wider: the new run's provenance
# check lets the path through only while the base entry and the branch entry
# are still the approved ones. Whether they are is the gate's path verdict,
# never a comparison written here.
# ---------------------------------------------------------------------------

# rk_sa_base_ref <seg> <worktree> <target rows> — the ref the base end is read
# at, by the gate's own rule: the target's base branch under
# `refs/remotes/origin/` when the worktree has an `origin` remote, under
# `refs/heads/` otherwise. The target is the one the candidate check finds,
# by the remote slug the segment's ledger rows record. Returns 1 for none.
rk_sa_base_ref() {
  local slug row tbase=''
  slug=$(rk_rows_last_field "$(rk_ledger_seg_rows "$1")" '레포')
  [ -n "$slug" ] || return 1
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "$(manifest_row_fields "$row" '원격 슬러그' | head -n 1)" = "$slug" ] || continue
    tbase=$(manifest_row_fields "$row" '베이스 브랜치' | head -n 1)
    break
  done <<EOF
$3
EOF
  [ -n "$tbase" ] || return 1
  if ( cd "$2" && git --no-optional-locks remote get-url origin ) >/dev/null 2>&1; then
    printf 'refs/remotes/origin/%s' "$tbase"
  else
    printf 'refs/heads/%s' "$tbase"
  fi
}

# rk_sa_row_ok <row> — the shape the driver's manifest check admits.
rk_sa_row_ok() {
  printf '%s\n' "$1" | grep -qE '^- `강제 표면 승인` \| 세그먼트=[A-Za-z0-9_.-]+ \| 브랜치=[^ |]+ \| 경로=[^ |]([^|]*[^ |])? \| 분류=(프로젝트설정|트랜스크립트|규칙카탈로그|지침파일) \| 베이스 항목=([0-7]{6} [0-9a-f]{40}|없음) \| 승인 항목=([0-7]{6} [0-9a-f]{40}|없음) \| 근거=[^ |]([^|]*[^ |])?$'
}

# rk_sa_rows <seg> <branch> <worktree> <head> <target rows> <out> <notes> — the
# `강제 표면 승인` rows the new manifest writes right under this segment's
# adoption row, appended to <out>, and one notice line per carried row
# appended to <notes>. Reads the current MANIFEST (the previous run's copy),
# RK_PREV, RK_PL and the `--asked` file. Three sources, in this order:
#   (가) the previous manifest's rows of this segment and branch, byte for byte;
#   (나) the previous ledger's standing rows of this segment on this branch —
#        the gate's reader leaves out a row whose `중단 답` is not there —
#        rewritten as manifest rows with `근거=이월 <run> 원장 <line>`, the
#        last row of a path when there are several;
#   (다) on a person's re-kickoff only, the listing rows of a `승인 <sha256>`
#        answer to `강제 표면 <seg>`, with `근거=킥오프 확인`, written only
#        when the listing made again here is the one that answer saw.
# One row per path: a later source replaces an earlier one, since its answer
# is the later person's. Returns 1 with RK_SA_WHY set when a row cannot be
# derived; nothing is written to <out> then.
rk_sa_rows() {
  local seg="$1" br="$2" wt="$3" hd="$4" trows="$5" out="$6" notes="$7"
  local lst="$RK_TMP/sa.$seg.list" lrc=0 bref led r p ln ans rows v ent kind
  RK_SA_WHY=''
  : > "$lst"
  if bref=$(rk_sa_base_ref "$seg" "$wt" "$trows"); then
    bash "$RK_DIR/enforcement-surface-screen.sh" --between "$wt" "$bref" "$hd" < /dev/null > "$lst" 2>/dev/null || lrc=$?
  else
    lrc=2
  fi
  [ "$lrc" = 0 ] || : > "$lst"
  # (가)
  : > "$RK_TMP/sa.a"
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    [ "$(manifest_row_fields "$r" '세그먼트')" = "$seg" ] && [ "$(manifest_row_fields "$r" '브랜치')" = "$br" ] || continue
    printf '%s\t%s\n' "$(manifest_row_fields "$r" '경로')" "$r" >> "$RK_TMP/sa.a"
  done <<EOF
$(manifest_surface_approval_rows)
EOF
  # (나)
  : > "$RK_TMP/sa.b0"
  led=$(rk_gate sa-ledger "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$RK_TMP/sa.err" "$seg")
  if [ "$led" = '판정불가' ]; then
    RK_SA_WHY="세그먼트 $seg 의 원천 원장 강제 표면 승인 행을 읽지 못했습니다"
    return 1
  fi
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    [ "$(manifest_row_fields "$r" '브랜치')" = "$br" ] || continue
    ln=$(grep -nxF -- "$r" "$RK_PL" 2>/dev/null | tail -n 1 | cut -d: -f1)
    rk_num "$ln" || { RK_SA_WHY="세그먼트 $seg 의 원장 강제 표면 승인 행의 줄을 원천 원장에서 찾지 못했습니다"; return 1; }
    p=$(manifest_row_fields "$r" '경로')
    v=$(printf -- '- `강제 표면 승인` | 세그먼트=%s | 브랜치=%s | 경로=%s | 분류=%s | 베이스 항목=%s | 승인 항목=%s | 근거=이월 %s 원장 %s' \
          "$seg" "$br" "$p" "$(manifest_row_fields "$r" '분류')" "$(manifest_row_fields "$r" '베이스 항목')" \
          "$(manifest_row_fields "$r" '승인 항목')" "$RK_PREV" "$ln")
    rk_sa_row_ok "$v" || { RK_SA_WHY="세그먼트 $seg 의 원장 강제 표면 승인 행(원장 $ln 줄)을 매니페스트 행으로 옮길 수 없습니다"; return 1; }
    printf '%s\t%s\n' "$p" "$v" >> "$RK_TMP/sa.b0"
  done <<EOF
$led
EOF
  awk -F '\t' '{ r[NR] = $0; k[NR] = $1; last[$1] = NR } END { for (i = 1; i <= NR; i++) if (last[k[i]] == i) print r[i] }' \
    "$RK_TMP/sa.b0" > "$RK_TMP/sa.b"
  # (다)
  : > "$RK_TMP/sa.c"
  if [ "$RK_AUTO" != "1" ]; then
    ans=$(rk_asked_answer "강제 표면 $seg")
    if printf '%s\n' "$ans" | grep -qxE '승인 [0-9a-f]{64}'; then
      [ "$lrc" = 0 ] \
        || { RK_SA_WHY="세그먼트 $seg 의 강제 표면 목록을 다시 만들지 못했습니다 — 승인 답을 행으로 옮기지 않습니다"; return 1; }
      [ "$(rk_sha "$lst")" = "${ans#승인 }" ] \
        || { RK_SA_WHY="세그먼트 $seg 의 강제 표면 목록이 질문 때 보인 것과 다릅니다 — 강제 표면 $seg 를 다시 묻습니다"; return 1; }
      awk -F '\t' -v s="$seg" -v b="$br" '$5 == "승인 가능" {
          printf "%s\t- `강제 표면 승인` | 세그먼트=%s | 브랜치=%s | 경로=%s | 분류=%s | 베이스 항목=%s | 승인 항목=%s | 근거=킥오프 확인\n", $1, s, b, $1, $2, $3, $4
        }' "$lst" > "$RK_TMP/sa.c"
    fi
  fi
  # One row per path, the later source first.
  rows=$(awk -F '\t' '
      FILENAME == ARGV[3] { c[$1] = 1; out3[++n3] = $0; next }
      FILENAME == ARGV[2] { b[$1] = 1; out2[++n2] = $0; next }
      { out1[++n1] = $0 }
      END {
        for (i = 1; i <= n1; i++) { split(out1[i], f, "\t"); if (!(f[1] in b) && !(f[1] in c)) print "1\t" out1[i] }
        for (i = 1; i <= n2; i++) { split(out2[i], f, "\t"); if (!(f[1] in c)) print "2\t" out2[i] }
        for (i = 1; i <= n3; i++) print "3\t" out3[i]
      }' "$RK_TMP/sa.a" "$RK_TMP/sa.b" "$RK_TMP/sa.c")
  while IFS="$TAB" read -r kind p r; do
    [ -n "$kind" ] || continue
    printf '%s\n' "$r" >> "$out"
    [ "$kind" = 3 ] && continue
    # The notice for a carried row: the listing made here says whether the
    # branch and the base still hold the approved bytes, judged by the gate.
    if [ "$lrc" != 0 ]; then v='판정 불가'
    else
      ent=$(awk -F '\t' -v p="$p" '$1 == p' "$lst" | head -n 1)
      if [ -z "$ent" ]; then v='이어받음'
      else
        case "$(printf '%s' "$ent" | cut -f5)" in
          '승인 가능')
            case "$(rk_gate sa-verdict "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$RK_TMP/sa.err" \
                      "$p" "$(printf '%s' "$ent" | cut -f4)" "$(printf '%s' "$ent" | cut -f3)" "$(printf '%s' "$ent" | cut -f3)" "$r")" in
              "승인 가능${TAB}맞음") v='이어받음' ;;
              판정불가) v='판정 불가' ;;
              *) v='내용 다름' ;;
            esac ;;
          *) v='내용 다름' ;;
        esac
      fi
    fi
    printf '강제 표면 승인 알림\t%s\t%s\t%s\n' "$v" "$seg" "$p" >> "$notes"
  done <<EOF
$rows
EOF
  return 0
}

# ---------------------------------------------------------------------------
# detect
# ---------------------------------------------------------------------------
# rk_arg_norm <text> — the argument as the word comparison reads it: trimmed,
# lower-cased, ASCII punctuation removed, one polite tail dropped, trimmed again.
rk_arg_norm() {
  local n t
  n=$(rk_trim "$1")
  n=$(printf '%s' "$n" | LC_ALL=C tr 'A-Z' 'a-z' | LC_ALL=C tr -d '[:punct:]')
  for t in '해 주세요' '해줘' '하자' 'please'; do
    case "$n" in *"$t") n=${n%"$t"}; break ;; esac
  done
  rk_trim "$n"
}

# rk_arg_word <normalized> — rekick (a re-kickoff word), resume (empty or a
# resume word) or other.
rk_arg_word() {
  case "$1" in
    다시|재킥오프|'다시 킥오프'|rekick|again|retry) printf 'rekick' ;;
    ''|이어서|재개|계속|resume) printf 'resume' ;;
    *) printf 'other' ;;
  esac
}

# rk_arg_run_id <trimmed argument> — 0, with RK_ARG_ID and RK_ARG_WORD set, when
# the last whitespace-separated token is a run id (`<8 digits>-<8 hex>`) and
# what stands before it normalizes to empty, a resume word or a re-kickoff word.
# The id is taken from the argument before normalizing, which would drop its `-`.
rk_arg_run_id() {
  local tok head re='^[0-9]{8}-[0-9a-f]{8}$'
  RK_ARG_ID=""; RK_ARG_WORD=""
  tok=${1##*[[:space:]]}
  [[ $tok =~ $re ]] || return 1
  head=${1%"$tok"}
  RK_ARG_WORD=$(rk_arg_word "$(rk_arg_norm "$head")")
  [ "$RK_ARG_WORD" != "other" ] || return 1
  RK_ARG_ID=$tok
}

# rk_detect_pick <session> <index> <id> — set RK_PREV, RK_BASE, the paths and
# MANIFEST for the run a run id argument names, with the checks the candidate
# loop applies to every run. A run that fails one is `지정 불가`, and the
# program ends there.
rk_detect_pick() {
  local sid="$1" idx="$2" id="$3" rd lp b="" why=""
  if [ ! -f "$idx" ] || ! grep -qxF -- "$id" "$idx" 2>/dev/null; then
    why='이 세션의 색인에 없습니다'
  elif ! rd=$(rundir_of_run_id "$id" 2>/dev/null) || [ ! -d "$rd" ]; then
    why='런 디렉터리가 없습니다'
  elif ! grep -qxF -- "$sid" "$rd/session-lineage" 2>/dev/null; then
    why='계보에 이 세션이 없습니다'
  else
    lp=$(head -n 1 "$rd/ledger-path" 2>/dev/null) || lp=""
    case "$lp" in
      /*/docs/pipeline-run/"$id".md) b=${lp%/docs/pipeline-run/"$id".md} ;;
      *) why='ledger-path 가 이 런 id 의 꼴이 아닙니다' ;;
    esac
    if [ -z "$why" ]; then
      RK_PREV=$id; RK_BASE=$b
      rk_prev_paths
      MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || why='매니페스트를 읽지 못했습니다'
    fi
  fi
  [ -n "$why" ] || return 0
  printf '판정\t지정 불가\t%s\n' "$id"
  printf '고지\t런 %s 은 이 세션에서 고를 수 없습니다(%s) — 이 세션이 연 런의 id 인지 확인하세요\n' "$id" "$why"
  exit 0
}

# rk_cand_state <id> <base> <latest 0|1> — a candidate's state as
# `<상태><TAB><대기 원인|->`, or `제외` for a run that is not the latest and is
# not offered. Called inside `$( … )`: the candidate's globals are set in that
# subshell only, and its private copy is `cand-<id>.plan.md`. A non-empty
# `done` is read first, so a run the gate ended on a chain costs no gate child.
rk_cand_state() {
  local id="$1" latest="$3" states ub cause
  RK_PREV=$id; RK_BASE=$2
  rk_prev_paths
  MANIFEST=$(rk_copy "$RK_PM" "cand-$id.plan.md") || { printf '판정불가\t-'; return 0; }
  if [ -n "$RK_PRD" ] && [ -s "$RK_PRD/done" ]; then
    if [ "$latest" = "1" ]; then printf '끝남\t-'; else printf '제외'; fi
    return 0
  fi
  if [ "$latest" = "0" ] && [ "$(manifest_plan_field '.run_profile // "standard"' 2>/dev/null || true)" = 'reviewer' ]; then
    printf '제외'; return 0
  fi
  if rk_is_live; then printf '살아 있음\t-'; return 0; fi
  states=$(rk_clause_states "$RK_PL")
  if rk_clauses_all_met "$states"; then
    if [ "$latest" = "1" ]; then printf '완료\t-'; else printf '제외'; fi
    return 0
  fi
  ub=$(cc_unresolved_blocked "$RK_PL" 2>/dev/null) || ub=""
  if rk_invalidated "$ub"; then
    if [ "$latest" = "1" ]; then printf '무효화\t-'; else printf '제외'; fi
    return 0
  fi
  case "$(rk_gate_ended "$RK_TMP/cand-$id.err")" in
    끝남)
      if [ "$latest" = "1" ]; then printf '끝남\t-'; else printf '제외'; fi ;;
    안끝남)
      if [ -f "$RK_PL" ] && [ -r "$RK_PL" ]; then
        rk_open_approvals "$RK_PL"
        rk_unanswered_halt_names "$RK_PRD" "$RK_PL"
        cause=$(rk_wait_cause "$RK_PL")
        printf '대기\t%s' "${cause:--}"
      else
        printf '판정불가\t-'
      fi ;;
    *) printf '판정불가\t-' ;;
  esac
  return 0
}

# rk_cand_intent <manifest copy> — the candidate's intent, trimmed.
rk_cand_intent() {
  ( MANIFEST=$1; rk_trim "$(rk_intent 2>/dev/null)" )
}

# rk_cand_line <id> <최신|-> <state> <kickoff> <intent> — one `후보` line.
rk_cand_line() {
  local first
  first=$(printf '%s\n' "$5" | head -n 1 | tr '\t' ' ')
  printf '후보\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:--}" "${first:--}"
}

# rk_detect_choose <accepted runs> <raw argument> <word> — after the latest run
# is set, the session's other runs: each one the loop accepted is given a state,
# and those not `제외` are candidates beside the latest. With no such run this
# returns and the single-run flow goes on unchanged. Otherwise an empty
# argument or a word is the `후보` verdict, and any other text is compared with
# every candidate's intent verbatim: one match is the run picked (RK_PICKED=1,
# its globals set), several are the `후보` verdict, none is `새 런`.
rk_detect_choose() {
  local accepted="$1" raw="$2" word="$3" others ce cid cb ckat st lines="" nk=0 kept_ids=""
  local lkat lst cin nmatch=0 mid="" mbase="" mcopy=""
  others=$(printf '%s\n' "$accepted" | awk -F '\t' -v best="$RK_PREV" 'NF >= 3 && $2 != best' | sort -t "$TAB" -s -k1,1nr)
  while IFS="$TAB" read -r ce cid cb ckat; do
    [ -n "$cid" ] || continue
    st=$(rk_cand_state "$cid" "$cb" 0)
    [ "$st" != "제외" ] || continue
    nk=$((nk + 1))
    kept_ids="${kept_ids:+$kept_ids, }$cid"
    cin=$(rk_cand_intent "$RK_TMP/cand-$cid.plan.md")
    lines="$lines$(rk_cand_line "$cid" - "$st" "$ckat" "$cin")
"
    if [ -n "$cin" ] && [ "$raw" = "$cin" ]; then
      nmatch=$((nmatch + 1)); mid=$cid; mbase=$cb; mcopy="$RK_TMP/cand-$cid.plan.md"
    fi
  done <<EOF
$others
EOF
  [ "$nk" -gt 0 ] || return 0

  lkat=$(printf '%s\n' "$accepted" | awk -F '\t' -v best="$RK_PREV" '$2 == best { print $4; exit }')
  lst=$(rk_cand_state "$RK_PREV" "$RK_BASE" 1)
  cin=$(rk_cand_intent "$MANIFEST")
  lines="$(rk_cand_line "$RK_PREV" 최신 "$lst" "$lkat" "$cin")
$lines"
  if [ "$word" = "other" ]; then
    if [ -n "$cin" ] && [ "$raw" = "$cin" ]; then
      nmatch=$((nmatch + 1)); mid=$RK_PREV; mbase=$RK_BASE; mcopy=$MANIFEST
    fi
    if [ "$nmatch" -eq 0 ]; then
      printf '판정\t새 런\t%s\n' "$RK_PREV"
      printf '고지\t이 세션이 연 런(%s)과 이 세션의 끝나지 않은 다른 런(%s)과 다른 의도로 보고 새 런으로 시작합니다 — 이어받으려면 인자 없이 다시 불러 런을 고르거나 「다시 <런 id>」 로 부르세요\n' \
        "$RK_PREV" "$kept_ids"
      exit 0
    fi
    if [ "$nmatch" -eq 1 ]; then
      RK_PREV=$mid; RK_BASE=$mbase
      rk_prev_paths
      MANIFEST=$mcopy
      rk_not_reviewer
      RK_PICKED=1
      return 0
    fi
  fi
  printf '판정\t후보\t%s\n' "$((nk + 1))"
  printf '%s' "$lines"
  printf '고지\t이 세션에 이어받거나 재개할 수 있는 런이 %s개 있습니다 — 런 id 를 붙여 다시 부르면 그 런 하나로 판정합니다(「다시 <런 id>」 는 이어받기, 「<런 id>」 는 재개)\n' "$((nk + 1))"
  exit 0
}

# rk_locate_run_id <session> <index> <trimmed argument> — 1 when the argument
# does not end in a run id (`rk_arg_run_id`); otherwise the run it names is
# picked with `rk_detect_pick` (which ends the program with `지정 불가` when it
# cannot be) and checked with `rk_not_reviewer`, and 0 is returned with
# RK_PREV, RK_BASE, the paths and MANIFEST set. `detect` and `await` share it.
rk_locate_run_id() {
  rk_arg_run_id "$3" || return 1
  rk_detect_pick "$1" "$2" "$RK_ARG_ID"
  rk_not_reviewer
  return 0
}

rk_detect() {
  local sid="${CLAUDE_CODE_SESSION_ID:-}" idx id rd lp b kat e best_id="" best_e="" best_base="" accepted=""
  printf 'cc-rekick v1\n'
  case "$sid" in ''|.|..|*/*) rk_detect_none ;; esac
  idx="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session/$sid"

  # The argument.
  local raw n intent word rekick_word=0
  RK_PICKED=0
  raw=$(rk_trim "$RK_ARG")
  n=$(rk_arg_norm "$raw")
  word=$(rk_arg_word "$n")

  # A run id argument judges that run alone: no candidates, no intent.
  if rk_locate_run_id "$sid" "$idx" "$raw"; then
    [ "$RK_ARG_WORD" != "rekick" ] || rekick_word=1
    RK_PICKED=1
    rk_detect_judge "$rekick_word"
  fi

  [ -f "$idx" ] || rk_detect_none
  while IFS= read -r id; do
    rk_id_ok "$id" || continue
    rd=$(rundir_of_run_id "$id" 2>/dev/null) || continue
    [ -d "$rd" ] || continue
    grep -qxF -- "$sid" "$rd/session-lineage" 2>/dev/null || continue
    # The candidate's `<base>` is its ledger path's, and nothing else: a path of
    # any other shape, or none, leaves the latest run undecidable.
    lp=$(head -n 1 "$rd/ledger-path" 2>/dev/null) || lp=""
    case "$lp" in
      /*/docs/pipeline-run/"$id".md) b=${lp%/docs/pipeline-run/"$id".md} ;;
      *) rk_detect_none ;;
    esac
    [ -f "$b/docs/pipeline-run/$id.plan.md" ] || continue
    kat=$(MANIFEST="$b/docs/pipeline-run/$id.plan.md" manifest_field '런 정체' '킥오프 일시')
    e=$(rk_wide_instant "$kat")
    case "$e" in ''|*[!0-9-]*) rk_detect_none ;; esac
    if [ -z "$best_e" ] || [ "$e" -ge "$best_e" ]; then
      best_id=$id; best_e=$e; best_base=$b
    fi
    accepted="$accepted$e$TAB$id$TAB$b$TAB$kat
"
  done <<EOF
$(awk '!seen[$0]++' "$idx" 2>/dev/null)
EOF
  [ -n "$best_id" ] || rk_detect_none
  RK_PREV=$best_id; RK_BASE=$best_base
  rk_prev_paths
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || rk_detect_none
  rk_not_reviewer

  # The session's other un-ended runs, when there are any.
  rk_detect_choose "$accepted" "$raw" "$word"
  if [ "$RK_PICKED" = "0" ]; then
    intent=$(rk_trim "$(rk_intent)")
    case "$word" in
      rekick) rekick_word=1 ;;
      resume) ;;
      *)
        if [ -z "$intent" ] || [ "$raw" != "$intent" ]; then
          printf '판정\t새 런\t%s\n' "$RK_PREV"
          printf '고지\t이 세션이 연 런(%s)과 다른 의도로 보고 새 런으로 시작합니다 — 이어받으려면 인자 없이 다시 부르세요\n' "$RK_PREV"
          exit 0
        fi ;;
    esac
  fi
  rk_detect_judge "$rekick_word"
}

# rk_detect_followup — ends the program with `후속 있음` when a follow-up of
# RK_PREV has already started, naming the last run of that line: the last write
# of a re-kickoff refuses a second one, so the person is told before anything is
# asked. The sibling successor.sh reads it (`followup`, which writes nothing). A
# call that fails, or an answer of another shape, says nothing and the judgment
# goes on.
rk_detect_followup() {
  local out next last sid="${CLAUDE_CODE_SESSION_ID:-}" idx tail=''
  out=$(bash "$RK_DIR/successor.sh" followup --source "$RK_PREV" --base "$RK_BASE" < /dev/null 2>/dev/null) || return 0
  [ -n "$out" ] || return 0
  next=${out%%"$TAB"*}; last=${out#*"$TAB"}
  [ "$out" = "$next$TAB$last" ] && rk_id_ok "$next" && rk_id_ok "$last" || return 0
  idx="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session/$sid"
  if [ -z "$sid" ] || ! grep -qxF -- "$last" "$idx" 2>/dev/null; then
    tail='. 그 런을 연 세션에서 부르세요'
  fi
  printf '판정\t후속 있음\t%s\t%s\n' "$RK_PREV" "$last"
  if [ "$next" = "$last" ]; then
    printf '고지\t런 %s 의 후속 %s 가 이미 기동됐습니다. 「다시 %s」 으로 부르세요%s\n' "$RK_PREV" "$next" "$last" "$tail"
  else
    printf '고지\t런 %s 의 후속 %s 가 이미 기동됐고 마지막으로 이어진 런은 %s 입니다. 「다시 %s」 으로 부르세요%s\n' \
      "$RK_PREV" "$next" "$last" "$last" "$tail"
  fi
  exit 0
}

# rk_detect_judge <rekick word 0|1> — the eligibility of the run RK_PREV,
# RK_BASE and MANIFEST name, once one run is decided; every branch ends the
# program.
rk_detect_judge() {
  local rekick_word="$1"
  # Eligibility, in order; the first branch that applies decides.
  local ub inv=0 gate_tok mark err states
  # A run that wrote a non-empty `done` while a process of it still runs ended
  # by a boundary that does not wait for its stages: it is waited on, not
  # resumed.
  if [ -n "$RK_PRD" ] && [ -s "$RK_PRD/done" ] && rk_await_live; then rk_detect_ended_wait; fi
  if rk_is_live; then rk_detect_open running; fi
  rk_detect_followup

  # A run that met every termination clause is done, unless a segment it left
  # unmerged still has the open pull request its ledger recorded: that segment
  # is adopted by a re-kickoff and reviewed from its pull request, and the run
  # goes on to the eligibility below as an ended one would. The candidates are
  # the offline layer's, so this reads no network either.
  local done_adopt=0 dcands dkind dseg df3 df4 dn nadopt=0 adopt_segs=""
  states=$(rk_clause_states "$RK_PL")
  if rk_clauses_all_met "$states"; then
    dcands=$(rk_adopt_candidates "$(manifest_targets)" offline)
    # A `머지입양후보` line counts once: one carrying a fix worktree shares its
    # segment with an `입양후보` line already counted. A candidate with no
    # pull request (PR cell `-`) does not reopen a run that met every clause:
    # there is no open request to review from.
    while IFS="$TAB" read -r dkind dseg df3 df4 df5 dn; do
      case "$dkind" in
        입양후보) [ "$df5" != "-" ] || continue ;;
        머지입양후보) [ -z "$dn" ] || continue ;;
        *) continue ;;
      esac
      nadopt=$((nadopt + 1)); adopt_segs="${adopt_segs:+$adopt_segs, }$dseg"
    done <<EOF
$dcands
EOF
    if [ "$nadopt" -eq 0 ]; then
      printf '판정\t완료\t%s\n' "$RK_PREV"
      printf '고지\t이전 런 %s 은 완료 기준을 모두 채웠습니다 — 이어받을 남은 단계가 없습니다\n' "$RK_PREV"
      while IFS="$TAB" read -r dkind dseg df3 df4 _; do
        [ "$dkind" = "입양불가" ] || continue
        dn=$df3; [ "$dn" != "-" ] || dn='없음'
        # Only a head that moved leaves the person something to do with the
        # request itself; every other reason keeps the adoption line.
        if [ "$df4" != 'HEAD불일치' ]; then
          printf '고지\t이전 런의 머지되지 않은 작업(%s PR %s)은 이어받지 않습니다(%s) — 이어받으려면 의도를 적어 새 킥오프에서 입양하세요\n' "$dseg" "$dn" "$df4"
        elif [ "$dn" = '없음' ]; then
          printf '고지\t이전 런의 머지되지 않은 작업(%s PR %s)은 이어받지 않습니다(%s) — 의도를 적어 새 킥오프로 그 세그먼트를 다시 하세요\n' "$dseg" "$dn" "$df4"
        else
          printf '고지\t이전 런의 머지되지 않은 작업(%s PR %s)은 이어받지 않습니다(%s) — 그 PR 을 직접 리뷰해 머지하거나, PR 을 닫고 의도를 적어 새 킥오프로 그 세그먼트를 다시 하세요\n' "$dseg" "$dn" "$df4"
        fi
      done <<EOF
$dcands
EOF
      printf '고지\t이어받지 않고 처음부터 묻게 하려면 의도를 적어 다시 부르세요\n'
      exit 0
    fi
    done_adopt=1
  fi

  ub=$(cc_unresolved_blocked "$RK_PL" 2>/dev/null) || ub=""
  if rk_invalidated "$ub"; then inv=1; fi
  err="$RK_TMP/gate.err"
  if [ "$inv" = "0" ]; then
    gate_tok=$(rk_gate_ended "$err")
    case "$gate_tok" in
      끝남) ;;
      # Not ended and nothing alive: adopted on a re-kickoff word, and held for
      # resuming on any other argument, provided the ledger the causes are read
      # from is a regular file. Any other ledger, or a gate that could not
      # answer, is not a run this program can show to be idle.
      안끝남)
        if [ -f "$RK_PL" ] && [ -r "$RK_PL" ]; then
          if [ "$rekick_word" = "1" ]; then rk_detect_wait "$states"; fi
          rk_detect_held
        fi
        rk_detect_open stopped ;;
      *) rk_detect_open stopped ;;
    esac
    mark=$(rk_end_mark "$err")
  fi

  printf '판정\t재킥오프\t%s\t%s\n' "$RK_PREV" "$RK_BASE"
  if [ "$inv" = "1" ]; then printf '갈래\t강제 표면 이동 무효화\n'
  elif [ "$done_adopt" = "1" ]; then printf '갈래\t완료 런 입양\n'
  else printf '갈래\t게이트 종료\n'; fi
  printf '킥오프\t%s\n' "$(manifest_field '런 정체' '킥오프 일시')"
  if [ "$inv" = "1" ]; then
    printf '굵게\t이전 런 %s 은 집행 표면이 옮겨져 무효화됐습니다 — 그 런은 재개하지 않습니다\n' "$RK_PREV"
  else
    printf '종료 표시\t%s\n' "$mark"
    # The limit sentence only when a budget boundary ended the source: a run
    # ended by anything else would meet nothing that runs out again.
    local etok
    etok=$(rk_end_token "$RK_PL")
    if [ -z "$etok" ]; then
      case "$mark" in '벽시계 마감 경과'*) etok='마감' ;; esac
    fi
    if [ "$done_adopt" = "1" ]; then
      printf '굵게\t이전 런 %s 은 완료 기준을 모두 채웠습니다 — 머지되지 않은 세그먼트 %s건(%s)을 열린 PR 과 함께 이어받아 그 PR 의 리뷰부터 다시 시작합니다\n' \
        "$RK_PREV" "$nadopt" "$adopt_segs"
    elif rk_budget_token "$etok"; then
      printf '굵게\t이전 런 %s 을 끝낸 경계는 같은 값으로 다시 주어집니다 (%s) — 같은 한도가 다시 바닥날 수 있습니다\n' "$RK_PREV" "$mark"
    else
      printf '굵게\t이전 런 %s 을 끝낸 경계는 같은 값으로 다시 주어집니다 (%s)\n' "$RK_PREV" "$mark"
    fi
    # An approval the source left waiting is listed, never closed or moved: the
    # answer belongs to the source's tree.
    rk_open_approvals "$RK_PL"
    [ "$RK_AP_N" -eq 0 ] || printf '굵게\t이전 런 %s 의 열린 승인 %s건(%s)은 닫거나 옮기지 않습니다 — 그 답은 원천 런에 남고, 이 새 런이 같은 자리에 이르면 다시 묻습니다\n' \
      "$RK_PREV" "$RK_AP_N" "$RK_AP_LIST"
    rk_deferred_halt_names "$RK_PL"
    rk_deferred_line 고지
    rk_visual_notice
    rk_approval_carry_notice
    # An `이월` row is a block too, but what it holds comes over: it is named
    # above, never among the parks that do not.
    local parks np=0 why reasons=""
    parks=$(printf '%s\n' "$ub" | awk -F '\t' 'NF >= 2 && $2 != "" && index($2, "중단 답 이월 — ") != 1 { print $2 }')
    while IFS= read -r why; do
      [ -n "$why" ] || continue
      np=$((np + 1)); reasons="${reasons:+$reasons, }$why"
    done <<EOF
$parks
EOF
    if [ "$np" -gt 0 ]; then
      printf '굵게\t이전 런 %s 은 시스템이 끝냈습니다 (%s) — 남은 정박 %s건(%s)은 넘어오지 않고, 이 새 런이 해당 단계를 처음부터 다시 만납니다\n' \
        "$RK_PREV" "$mark" "$np" "$reasons"
    fi
  fi
  rk_clause_lines "$states"
  rk_detect_tail
}

# rk_clause_lines <states> — the `굵게` lines for termination clauses the source
# left `불가능` or `보류`.
rk_clause_lines() {
  local cid cst cev imp_ids="" imp_ev="" hold_ids=""
  while IFS="$TAB" read -r cid cst cev; do
    [ -n "$cid" ] || continue
    case "$cst" in
      불가능) imp_ids="${imp_ids:+$imp_ids, }$cid"; imp_ev="${imp_ev:+$imp_ev; }${cev%%\\n*}" ;;
      보류)   hold_ids="${hold_ids:+$hold_ids, }$cid" ;;
    esac
  done <<EOF
$1
EOF
  [ -z "$imp_ids" ] || printf '굵게\t이전 런 %s 은 종료 절 %s 를 불가능으로 끝냈습니다(%s) — 같은 조건이면 이 새 런도 같은 곳에서 멈출 수 있습니다\n' \
    "$RK_PREV" "$imp_ids" "$imp_ev"
  [ -z "$hold_ids" ] || printf '굵게\t이전 런 %s 의 종료 절 %s 는 보류(사람의 답 대기)로 끝났습니다 — 그 답은 이어받지 않으며 이 새 런이 다시 묻습니다\n' \
    "$RK_PREV" "$hold_ids"
  return 0
}

# rk_detect_tail — the unlanded-work notice and the way out, then exit 0. Every
# adopting verdict ends with these two lines.
rk_detect_tail() {
  # One line per segment the gate's landing walk finds unlanded, from the
  # ledger alone: no network is read here, so a segment passing these
  # conditions is only a candidate the re-kickoff reads again.
  local kind seg f3 f4 f5 n
  while IFS="$TAB" read -r kind seg f3 f4 f5 _; do
    case "$kind" in
      입양후보)
        n=$f5; [ "$n" != "-" ] || n='없음'
        printf '고지\t이전 런의 머지되지 않은 작업(%s PR %s)은 입양 후보입니다 — 재킥오프가 디스크와 원격을 다시 확인합니다\n' "$seg" "$n" ;;
      머지입양후보)
        printf '고지\t이전 런이 사후 리뷰를 끝내지 않은 머지된 PR(%s PR %s)은 입양 후보입니다 — 재킥오프가 원격을 다시 확인합니다\n' "$seg" "$f3" ;;
      입양불가)
        n=$f3; [ "$n" != "-" ] || n='없음'
        if [ "$f5" = "미입양=PR들여오기" ]; then
          printf '고지\t이전 런의 머지되지 않은 작업(%s PR %s)은 이어받지 않습니다(%s) — PR 이 열려 있고 head 가 행의 커밋과 같거나 PR 이 머지됐으면 새 런이 끝난 것으로 들여오고, 아니면 다시 합니다\n' "$seg" "$n" "$f4"
        else
          printf '고지\t이전 런의 머지되지 않은 작업(%s PR %s)은 이어받지 않습니다(%s) — 새 런이 그 세그먼트를 다시 하고 옛 PR 은 그대로 둡니다\n' "$seg" "$n" "$f4"
        fi ;;
    esac
  done <<EOF
$(rk_adopt_candidates "$(manifest_targets)" offline)
EOF
  printf '고지\t이어받지 않고 처음부터 묻게 하려면 의도를 적어 다시 부르세요\n'
  exit 0
}

rk_detect_none() {
  printf '판정\t없음\n'
  printf '고지\t이 세션이 연 런을 찾지 못했습니다 — 처음 킥오프처럼 묻습니다\n'
  exit 0
}

# rk_detect_open <running|stopped> — the `진행 중` verdict: shown, not adopted.
# `running` is a run with something alive in it; `stopped` is one the gate could
# not answer for, or whose ledger is not a regular file.
rk_detect_open() {
  printf '판정\t진행 중\t%s\n' "$RK_PREV"
  if [ "$1" = "running" ]; then
    printf '고지\t이전 런 %s 은 아직 돌고 있습니다\n' "$RK_PREV"
  else
    printf '고지\t이전 런 %s 은 멈춰 있지만 게이트에서 종료 여부를 판정하지 못했습니다 — 그 런을 재개해 끝내면 다음 호출에서 이어받습니다. 지금 처음부터 시작하려면 의도를 적어 부르세요\n' "$RK_PREV"
  fi
  # A resume command a still-open block left is quoted verbatim, after the
  # sentence that names both ways out.
  rk_resume_quotes
  exit 0
}

# rk_detect_ended_wait — the `끝남 대기` verdict: the run ended (a non-empty
# `done`) and something of it still runs. Nothing is adopted; the seat waits
# with `await` and detects again, and a person is shown the lines and stops.
rk_detect_ended_wait() {
  printf '판정\t끝남 대기\t%s\n' "$RK_PREV"
  rk_remaining_lines
  printf '고지\t이전 런 %s 은 끝났지만 아직 도는 프로세스가 있습니다 — 끝난 뒤 판정합니다\n' "$RK_PREV"
  exit 0
}

# rk_await — poll the waiting predicate of the run a run id argument names,
# every `min(10, 남은 초)` seconds, until it is false (`끝남`) or `--timeout`
# seconds have passed (`상한`, followed by the `남은 프로세스` lines). It writes
# nothing and reads no network; a run it cannot pick ends as `detect` does,
# with `지정 불가`.
#
# THE ELAPSED TIME IS THE SHELL'S `SECONDS`, NOT A `date` PER TURN. `SECONDS` is
# the wall clock in whole seconds since the shell started, so the difference of
# two readings is the difference two `date +%s` readings gave: the timeout falls
# on the same turn and the `대기 결과` line carries the same kind of count, with
# no fork. Nothing in this process assigns `SECONDS`, which would move its base.
rk_await() {
  local sid="${CLAUDE_CODE_SESSION_ID:-}" idx raw start elapsed left nap
  raw=$(rk_trim "$RK_ARG")
  rk_arg_run_id "$raw" || rk_usage "await 의 --arg 는 런 id 하나여야 합니다: '$RK_ARG'"
  [ "$raw" = "$RK_ARG_ID" ] || rk_usage "await 의 --arg 는 런 id 하나여야 합니다: '$RK_ARG'"
  case "$sid" in ''|.|..|*/*) idx="" ;; *) idx="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/session/$sid" ;; esac
  printf 'cc-rekick v1\n'
  rk_locate_run_id "$sid" "$idx" "$raw" || exit 0
  start=$SECONDS
  while :; do
    elapsed=$((SECONDS - start))
    if ! rk_await_live; then
      printf '대기 결과\t끝남\t%s\n' "$elapsed"
      exit 0
    fi
    left=$((RK_TIMEOUT - elapsed))
    if [ "$left" -le 0 ]; then
      printf '대기 결과\t상한\t%s\n' "$elapsed"
      rk_remaining_lines
      exit 0
    fi
    nap=10
    [ "$left" -ge "$nap" ] || nap=$left
    sleep "$nap"
  done
}

# rk_detect_held — the `진행 중` verdict for a run `rk_detect_wait` would adopt,
# called with an argument that is not a re-kickoff word: what it waits on is
# named, nothing is adopted, and the way to adopt it is said.
rk_detect_held() {
  local cause way='다시'
  # A run picked by its id or by its intent among several is reached again only
  # by the id form; a bare `다시` would land on the candidate question.
  [ "${RK_PICKED:-0}" = "0" ] || way="다시 $RK_PREV"
  rk_open_approvals "$RK_PL"
  rk_unanswered_halt_names "$RK_PRD" "$RK_PL"
  cause=$(rk_wait_cause "$RK_PL")
  printf '판정\t진행 중\t%s\n' "$RK_PREV"
  printf '대기 원인\t%s\n' "$cause"
  printf '고지\t이전 런 %s 은 끝나지 않은 채 멈춰 있습니다(%s) — 이 호출은 재개로 보고 이어받지 않습니다. 그 런을 재개해 끝내거나, 새 런이 이어받고 원천을 이어받음으로 닫게 하려면 인자 「%s」 로 부르세요\n' "$RK_PREV" "$cause" "$way"
  [ "$RK_AP_N" -eq 0 ] || printf '고지\t이전 런 %s 의 열린 승인 %s건(%s)에 답하면 그 런이 이어집니다\n' \
    "$RK_PREV" "$RK_AP_N" "$RK_AP_LIST"
  [ "$RK_HALT_N" -eq 0 ] || printf '고지\t이전 런 %s 의 답 없는 정지 기록 %s건(%s)에 답하면 그 런이 이어집니다\n' \
    "$RK_PREV" "$RK_HALT_N" "$RK_HALT_LIST"
  # The carried-over answers are named for the adoption the way out offers.
  rk_deferred_halt_names "$RK_PL"
  rk_deferred_line 고지
  rk_resume_quotes
  exit 0
}

# rk_detect_wait <states> — the `대기` verdict: a run the gate has not ended,
# with nothing alive in it. The re-kickoff adopts it and closes it `이어받음`;
# nothing of it is carried, so what it waits on is named and left where it is.
rk_detect_wait() {
  local cause
  rk_open_approvals "$RK_PL"
  rk_unanswered_halt_names "$RK_PRD" "$RK_PL"
  cause=$(rk_wait_cause "$RK_PL")
  printf '판정\t대기\t%s\t%s\n' "$RK_PREV" "$RK_BASE"
  printf '갈래\t대기 이어받기\n'
  printf '대기 원인\t%s\n' "$cause"
  printf '킥오프\t%s\n' "$(manifest_field '런 정체' '킥오프 일시')"
  printf '굵게\t이전 런 %s 은 끝나지 않은 채 멈춰 있습니다(%s) — 이 새 런이 이어받고, 원천 런은 이어받음으로 닫습니다\n' "$RK_PREV" "$cause"
  case "$cause" in
    '한도 대기')
      printf '굵게\t이전 런 %s 은 사용 한도를 기다리며 멈췄습니다 — 같은 한도가 다시 바닥날 수 있습니다\n' "$RK_PREV" ;;
    무기록)
      printf '굵게\t이전 런 %s 의 마지막 교대가 인계 없이 끝났습니다 — 그 교대가 하던 일은 이 새 런이 처음부터 다시 만납니다\n' "$RK_PREV" ;;
    멈춤)
      if rk_last_handoff_waited "$RK_PL"; then
        printf '굵게\t이전 런 %s 의 마지막 교대는 스테이지·CI 결과를 기다리며 끝났고, 그 대기를 이어 갈 중계가 없습니다 — 남은 단계는 이 새 런이 이어 갑니다\n' "$RK_PREV"
      else
        printf '굵게\t이전 런 %s 은 기다리는 것 없이 멈췄습니다 — 남은 단계는 이 새 런이 이어 갑니다\n' "$RK_PREV"
      fi ;;
  esac
  [ "$RK_AP_N" -eq 0 ] || printf '굵게\t이전 런 %s 의 열린 승인 %s건(%s)은 옮기지 않습니다 — 그 답은 원천 런에 남고, 이 새 런이 같은 자리에 이르면 다시 묻습니다\n' \
    "$RK_PREV" "$RK_AP_N" "$RK_AP_LIST"
  [ "$RK_HALT_N" -eq 0 ] || printf '굵게\t이전 런 %s 의 답 없는 정지 기록 %s건(%s)은 옮기지 않습니다 — 그 기록은 원천 런에 남고, 이 새 런이 같은 자리에 이르면 다시 묻습니다\n' \
    "$RK_PREV" "$RK_HALT_N" "$RK_HALT_LIST"
  rk_deferred_halt_names "$RK_PL"
  rk_deferred_line 고지
  rk_visual_notice
  rk_approval_carry_notice
  rk_clause_lines "$1"
  rk_resume_quotes
  rk_detect_tail
}

# rk_resume_quotes — one `고지` line per distinct resume command an unresolved
# block of the source left, verbatim.
rk_resume_quotes() {
  local ub cmds="" cmd why last
  ub=$(cc_unresolved_blocked "$RK_PL" 2>/dev/null) || ub=""
  while IFS="$TAB" read -r _ why; do
    [ -n "$why" ] || continue
    last=$(rk_ledger_last "$RK_PL" blocked '사유' "$why")
    cmd=$(manifest_row_fields "$last" '재개 명령' | tail -n 1)
    case "$cmd" in ''|'(없음)') continue ;; esac
    case "$cmds" in *"$TAB$cmd$TAB"*) continue ;; esac
    cmds="$cmds$TAB$cmd$TAB"
    printf '고지\t(이전 런이 남긴 재개 명령: %s)\n' "$cmd"
  done <<EOF
$ub
EOF
  return 0
}

# rk_open_approvals <ledger> — sets RK_AP_N and RK_AP_LIST: how many approvals
# still wait, and each one's question text (its id when the row has none), read
# off that id's last `승인` row.
rk_open_approvals() {
  local ap aid acut last q
  RK_AP_N=0; RK_AP_LIST=""
  ap=$(cc_open_approval_rows "$1" 2>/dev/null) || ap=""
  while IFS="$TAB" read -r aid acut; do
    [ -n "$aid" ] || continue
    RK_AP_N=$((RK_AP_N + 1))
    last=$( { grep -E '^- `승인`' "$1" 2>/dev/null | grep -F "| 승인 id=$aid |" || true; } | tail -n 1)
    q=$(manifest_row_fields "$last" '질문 문면' | tail -n 1)
    RK_AP_LIST="${RK_AP_LIST:+$RK_AP_LIST, }${q:-$aid}"
  done <<EOF
$ap
EOF
  return 0
}

# rk_unanswered_halt_names <run dir> <ledger> — sets RK_HALT_N and RK_HALT_LIST:
# the halt records no `중단 답` row names, or whose answer was returned to a
# person, by their name under `halt/`. The selection is `cc_unanswered_halts`'s
# — answer attachments skipped, `halt/shift/` scanned, the `중단 기록=` field
# matched on its tail from the run directory's name down, and the answered
# test `cc_halt_answered` itself — so the count here is that function's.
rk_unanswered_halt_names() {
  local rd="${1%/}" led="$2" f name rel tail
  RK_HALT_N=0; RK_HALT_LIST=""
  [ -n "$rd" ] && [ -d "$rd/halt" ] || return 0
  for f in "$rd"/halt/*.md "$rd"/halt/shift/*.md; do
    [ -f "$f" ] || continue
    case "$f" in *.answer.md) continue ;; esac
    name=${f##*/}
    case "$f" in
      "$rd"/halt/shift/*) rel="shift/$name" ;;
      *) rel="$name" ;;
    esac
    tail="/${rd##*/}/halt/$rel"
    if [ -n "$led" ] && cc_halt_answered "$led" "$tail" "$f"; then
      continue
    fi
    RK_HALT_N=$((RK_HALT_N + 1))
    RK_HALT_LIST="${RK_HALT_LIST:+$RK_HALT_LIST, }$rel"
  done
  return 0
}

# rk_open_record_pairs <run dir> <ledger> — one `<키><TAB><질문>` line per
# record the source still waits on, chosen as `rk_open_approvals` and
# `rk_unanswered_halt_names` choose them: `원천승인 <승인 id>` with the question
# text of that id's last `승인` row, then `원천중단 <기록 이름>` (the name under
# `halt/`, `shift/<이름>` for one under `halt/shift/`) with the value of the
# record's first `**질문 문면**:` line. A text that cannot be read is
# 「(질문 문면을 읽지 못했습니다)」. Every question ends with the sentence that
# the record stays with the source.
rk_open_record_pairs() {
  local rd="${1%/}" led="$2" ap aid acut last q f name rel tail
  local stay=' — 이 기록은 원천에 남고, 새 런이 같은 자리에 이르면 다시 묻습니다'
  local unread='(질문 문면을 읽지 못했습니다)'
  ap=$(cc_open_approval_rows "$led" 2>/dev/null) || ap=""
  while IFS="$TAB" read -r aid acut; do
    [ -n "$aid" ] || continue
    last=$( { grep -E '^- `승인`' "$led" 2>/dev/null | grep -F "| 승인 id=$aid |" || true; } | tail -n 1)
    q=$(manifest_row_fields "$last" '질문 문면' | tail -n 1 | tr '\t' ' ')
    printf '원천승인 %s\t%s%s\n' "$aid" "${q:-$unread}" "$stay"
  done <<EOF
$ap
EOF
  [ -n "$rd" ] && [ -d "$rd/halt" ] || return 0
  for f in "$rd"/halt/*.md "$rd"/halt/shift/*.md; do
    [ -f "$f" ] || continue
    case "$f" in *.answer.md) continue ;; esac
    name=${f##*/}
    case "$f" in
      "$rd"/halt/shift/*) rel="shift/$name" ;;
      *) rel="$name" ;;
    esac
    tail="/${rd##*/}/halt/$rel"
    if [ -n "$led" ] && cc_halt_answered "$led" "$tail" "$f"; then
      continue
    fi
    q=$( { grep -m 1 -E '^\*\*질문 문면\*\*:' "$f" 2>/dev/null || true; } | sed -E 's/^\*\*질문 문면\*\*:[[:space:]]*//' | tr '\t' ' ')
    printf '원천중단 %s\t%s%s\n' "$rel" "${q:-$unread}" "$stay"
  done
  return 0
}

# rk_deferred_halt_names <ledger> — sets RK_DEF_N and RK_DEF_LIST: the answers
# the source carried over to the next run, one per `중단 답` line an `이월` row
# (`blocked` with `사유=중단 답 이월 — …`) names or an attempt the source's end
# stopped was carrying (`stage-result` with `런 종료 멈춤` and `답 운반`), as
# `<record under halt/>: <option>` — the gate's `gate_halt_answer_deferred`.
# A stopped attempt's answer is listed only while it is its key's last one: the
# gate reads no other, and names an older one in a warning instead. These are
# answered records, so `rk_unanswered_halt_names` does not count them and the
# wait cause never reads them as waiting on a person: the follow-up run brings
# each one in the first time it dispatches that step, and its routing shift
# hands it on with a carry act instead of asking again.
rk_deferred_halt_names() {
  local led="$1" r ln row rec opt key last seen=" "
  RK_DEF_N=0; RK_DEF_LIST=""
  [ -f "$led" ] || return 0
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    case "$r" in
      '- `stage-result` '*) ln=$(manifest_row_fields "$r" '답 운반' | tail -n 1) ;;
      *) ln=$(manifest_row_fields "$r" '중단 답 줄' | tail -n 1) ;;
    esac
    rk_num "$ln" || continue
    case "$seen" in *" $ln "*) continue ;; esac
    row=$(sed -n "${ln}p" "$led")
    case "$row" in '- `중단 답` '*) ;; *) continue ;; esac
    case "$r" in
      '- `stage-result` '*)
        key=$(manifest_row_fields "$row" '세그먼트' | tail -n 1)
        last=$( { grep -n '^- `중단 답` ' "$led" || true; } | { grep -F "| 세그먼트=$key |" || true; } | tail -n 1)
        [ "${last%%:*}" = "$ln" ] || continue ;;
    esac
    seen="$seen$ln "
    rec=$(manifest_row_fields "$row" '중단 기록' | tail -n 1)
    opt=$(manifest_row_fields "$row" '선택지' | tail -n 1)
    RK_DEF_N=$((RK_DEF_N + 1))
    RK_DEF_LIST="${RK_DEF_LIST:+$RK_DEF_LIST, }${rec##*/halt/}: ${opt:--}"
  done <<EOF
$( { grep '^- `blocked` ' "$led" 2>/dev/null || true; } | { grep -F '| 사유=중단 답 이월 — ' || true; }
   { grep '^- `stage-result` ' "$led" 2>/dev/null || true; } | { grep -F '| 런 종료 멈춤=' || true; } | { grep -F '| 답 운반=' || true; })
EOF
  return 0
}

# rk_deferred_line <kind> — the line naming the source's carried-over answers,
# after `rk_deferred_halt_names`; nothing when there are none.
rk_deferred_line() {
  [ "$RK_DEF_N" -eq 0 ] || printf '%s\t이전 런 %s 의 이월된 중단 답 %s건(%s)은 이 새 런이 같은 스텝을 처음 파견할 때 운반으로 이어받습니다 — 다시 묻지 않습니다. 다만 그 전에 시안이 새로 만들어지면 화면 판정은 다시 묻습니다\n' \
    "$1" "$RK_PREV" "$RK_DEF_N" "$RK_DEF_LIST"
}

# rk_wait_cause <ledger> — what an un-ended quiet run waits on, the first that
# holds: an open approval, an unanswered halt record (RK_AP_N and RK_HALT_N are
# set before), a usage limit, a shift lost without a handoff, nothing. Rows are
# compared on whole fields between ` | ` separators, never as substrings.
#
# A usage limit is read only off a stage cut by it — the last `stage-result`
# whose `종단 부류` is `한도 종료` or `한도-형상 회수` with no `한도 해제` or
# `교대 기동` row after it. A `handoff 사유=대기` is not one: a shift writes it
# when all that is left is a live stage's result or a CI verdict, so a run idle
# after it waited on those, never on a limit.
rk_wait_cause() {
  if [ "$RK_AP_N" -gt 0 ]; then printf '승인 대기'; return 0; fi
  if [ "$RK_HALT_N" -gt 0 ]; then printf '사람 대기'; return 0; fi
  awk '
    function fld(name,   i, s) {
      for (i = 2; i <= nf; i++) {
        s = f[i]; sub(/[[:space:]]+$/, "", s)
        if (index(s, name "=") == 1) return substr(s, length(name) + 2)
      }
      return ""
    }
    { nf = split($0, f, / \| /) }
    index($0, "- `handoff` | ") == 1      { lh = NR; lhw = fld("사유") }
    index($0, "- `stage-result` | ") == 1 { ls = NR; lsk = fld("종단 부류") }
    index($0, "- `한도 해제` | ") == 1 || index($0, "- `교대 기동` | ") == 1 { lr = NR }
    END {
      if (ls && (lsk == "한도 종료" || lsk == "한도-형상 회수") && lr < ls) { printf "한도 대기"; exit }
      if (lh && lhw == "무기록") { printf "무기록"; exit }
      printf "멈춤"
    }' "$1" 2>/dev/null || printf '멈춤'
}

# rk_last_handoff_waited <ledger> — succeeds when the ledger's last `handoff`
# carries `사유=대기` or `사유=이월` as a whole field. `이월` waits too: the
# seat call's relay holds it until one second past the deadline, and the shift
# it then launches ends the run.
rk_last_handoff_waited() {
  awk '
    index($0, "- `handoff` | ") == 1 {
      w = 0; n = split($0, f, / \| /)
      for (i = 2; i <= n; i++) { s = f[i]; sub(/[[:space:]]+$/, "", s); if (s == "사유=대기" || s == "사유=이월") w = 1 }
    }
    END { exit !w }' "$1" 2>/dev/null
}

# rk_end_select <ledger> — the row the gate reads the end token from: the first
# ending row (`자율 승인` with `결정=종료`) or run-scope `blocked` row carrying
# `재킥 원인`, skipping the two causes that park a slice and do not end the
# run. The selection is `gate_end_token_row`'s; the earliest row wins, as
# there. rk_end_token, rk_end_row and rk_rekick_floor read this one row.
rk_end_select() {
  awk '
    (index($0, "- `자율 승인` | ") == 1 && index($0, " | 결정=종료 | ") > 0) ||
    (index($0, "- `blocked` | ") == 1 && index($0, " | 스코프=run | ") > 0) {
      blk = (index($0, "- `blocked` | ") == 1)
      n = split($0, f, / \| /); v = ""; hit = 0
      for (i = 2; i <= n; i++) {
        s = f[i]; sub(/[[:space:]]+$/, "", s)
        if (index(s, "재킥 원인=") == 1) { v = substr(s, length("재킥 원인=") + 1); hit = 1; break }
      }
      if (!hit) next
      if (blk && (v == "대상미선언" || v == "슬라이싱")) next
      print; exit
    }' "$1" 2>/dev/null || true
}

# rk_end_field <row> <key> — the value of the row's first `<key>=` field, its
# trailing space trimmed; nothing when absent.
rk_end_field() {
  printf '%s\n' "$1" | awk -v k="$2=" '
    { n = split($0, f, / \| /)
      for (i = 2; i <= n; i++) {
        s = f[i]; sub(/[[:space:]]+$/, "", s)
        if (index(s, k) == 1) { print substr(s, length(k) + 1); exit }
      } }'
}

# rk_end_token <ledger> — the end token the gate reads: `재킥 원인` of the row
# rk_end_select picks.
rk_end_token() {
  local row
  row=$(rk_end_select "$1")
  [ -n "$row" ] || return 0
  rk_end_field "$row" '재킥 원인'
}

# rk_end_row <ledger> — `<재킥 원인><TAB><종료 부류>` of the row rk_end_select
# picks, each empty when absent.
rk_end_row() {
  local row
  row=$(rk_end_select "$1")
  [ -n "$row" ] || return 0
  printf '%s\t%s\n' "$(rk_end_field "$row" '재킥 원인')" "$(rk_end_field "$row" '종료 부류')"
}

# rk_rekick_floor <ledger> — the `재킥 하한` of the row rk_end_select picks: the
# earliest instant the gate judged a follow-up run could finish the keys held
# by a bound-resume reset past the deadline. Nothing when the row has none, and
# nothing for a run-scope `blocked` row, which never carries one.
rk_rekick_floor() {
  local row
  row=$(rk_end_select "$1")
  case "$row" in '- `자율 승인` | '*) ;; *) return 0 ;; esac
  rk_end_field "$row" '재킥 하한'
}

# rk_carry_window — W, the interval the kickoff helper's `--carry --auto` would
# give a follow-up run kicked off now: the `<간격 초>` of its `마감 ok` line.
# The helper is called read-only on the private copy in MANIFEST, hashed here,
# so the bytes it reads are the bytes measured. Nothing when it cannot be
# called, exits other than 0 (inside a pipeline run it refuses), or answers
# anything but `ok` — a judgment without W stays the one it was.
rk_carry_window() {
  local now kat sha out w
  [ -r "$RK_DIR/kickoff-defaults.sh" ] && [ -n "${MANIFEST:-}" ] && [ -f "$MANIFEST" ] || return 0
  now=$(date -u +%s)
  kat=$(jq -nr --argjson e "$now" --argjson now "$now" "$DR_JQ_TIME"' render($e)' 2>/dev/null) || kat=''
  sha=$(rk_sha "$MANIFEST")
  [ -n "$kat" ] && rk_hex64 "$sha" || return 0
  out=$(bash "$RK_DIR/kickoff-defaults.sh" --carry "$MANIFEST" --kickoff-at "$kat" \
          --expect-sha256 "$sha" --auto < /dev/null 2>/dev/null) || return 0
  w=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "마감" && $2 == "ok" { print $4; exit }')
  case "$w" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s' "$w"
}

# rk_hold_start — `<floor epoch><TAB><start epoch>` for the source run: the
# floor its ending row carries, and S = floor − W. Nothing when either cannot
# be read. MANIFEST must hold the private copy.
rk_hold_start() {
  local fl fe w
  fl=$(rk_rekick_floor "$RK_PL")
  [ -n "$fl" ] || return 0
  fe=$(rk_wide_instant "$fl")
  case "$fe" in ''|*[!0-9]*) return 0 ;; esac
  w=$(rk_carry_window)
  [ -n "$w" ] || return 0
  printf '%s\t%s\n' "$fe" "$((fe - w))"
}

# The longest one `hold` sleeps, in seconds. RK_HOLD_CAP may lower it; a value
# that is not a positive integer reads as the default, and one above it is
# held to it, so the seat's task timeout (the default plus 300 seconds) always
# outlasts a sleep.
RK_HOLD_CAP_MAX=3300
rk_hold_cap() {
  local c="${RK_HOLD_CAP:-}"
  case "$c" in ''|*[!0-9]*|0) printf '%s' "$RK_HOLD_CAP_MAX"; return 0 ;; esac
  c=$((10#$c))
  [ "$c" -gt 0 ] && [ "$c" -le "$RK_HOLD_CAP_MAX" ] || c=$RK_HOLD_CAP_MAX
  printf '%s' "$c"
}

# ---------------------------------------------------------------------------
# hold — the seat's wait for a `미룸` source run. Read-only; sleeps until S or
# the cap, whichever comes first, and says which.
# ---------------------------------------------------------------------------
rk_hold() {
  local se s now left cap
  rk_prev_paths
  printf 'cc-rekick v1\n'
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || { printf '보류\t도래\t-\n'; exit 0; }
  se=$(rk_hold_start)
  if [ -z "$se" ]; then printf '보류\t도래\t-\n'; exit 0; fi
  s=${se#*"$TAB"}
  now=$(date -u +%s)
  left=$((s - now)); cap=$(rk_hold_cap)
  [ "$left" -le "$cap" ] || left=$cap
  [ "$left" -le 0 ] || sleep "$left"
  now=$(date -u +%s)
  if [ "$now" -lt "$s" ]; then
    printf '보류\t이어짐\t%s\n' "$(wait_epoch_iso "$s")"
  else
    printf '보류\t도래\t%s\n' "$(wait_epoch_iso "$s")"
  fi
  exit 0
}

# rk_progress_rows <ledger> — the rows that show a run moved: a `종료 절` met or
# handed over (`이관`), a segment merged or done, any `cycle`, and a normal completion of a design or
# design-audit stage. A row carrying `출처=` is a copy from elsewhere and does
# not count.
rk_progress_rows() {
  grep -E '^- `(종료 절|segment|cycle|stage-result)` \| ' "$1" 2>/dev/null \
    | grep -v ' | 출처=' \
    | awk '
        index($0, "- `종료 절` | ") == 1 { if ($0 ~ / \| 상태=(충족|이관)( \||$)/) print; next }
        index($0, "- `segment` | ") == 1 { if ($0 ~ / \| 상태=(머지됨|완료)( \||$)/) print; next }
        index($0, "- `cycle` | ") == 1 { print; next }
        index($0, "- `stage-result` | ") == 1 {
          if ($0 ~ / \| 종단 부류=정상 완료( \||$)/ &&
              $0 ~ / \| (스테이지=(S1design|S2)|종류=(design|design-audit))( \||$)/) print
          next
        }' || true
}

# rk_chain <source manifest> <source ledger> <source id> — the seat chain the
# next link would carry. Sets RK_CH_K (the next link's count, empty when the
# source's provenance row is malformed), RK_CH_ROOT, RK_CH_CAUSE (the source's
# end token), RK_CH_PREVCAUSE (the `원인=` the source's own row carries, if
# any), RK_CH_CAP (`연쇄 상한` of the consent row, empty without one) and
# RK_CH_WHY (why the provenance row could not be read).
#
# A source without a provenance row, or with the four-field row a person's
# re-kickoff writes, starts the count: the next link is 1. A seven-field row
# carries the count on.
rk_chain() {
  local mf="$1" led="$2" sid="$3" rows n row rk
  RK_CH_K=""; RK_CH_ROOT="$sid"; RK_CH_CAUSE=""; RK_CH_PREVCAUSE=""; RK_CH_CAP=""; RK_CH_WHY=""
  RK_CH_CAUSE=$(rk_end_token "$led")
  rk=$(MANIFEST="$mf" manifest_rekick_rows | head -n 1)
  [ -z "$rk" ] || RK_CH_CAP=$(manifest_row_fields "$rk" '연쇄 상한' | head -n 1)
  case "$RK_CH_CAP" in ''|*[!0-9]*) RK_CH_CAP="" ;; esac
  rows=$(MANIFEST="$mf" rk_carry_rows)
  n=$(printf '%s' "$rows" | grep -c . || true)
  case "${n:-0}" in
    0) RK_CH_K=1; return 0 ;;
    1) row=$rows ;;
    *) RK_CH_WHY="원천 출처 행이 ${n}개입니다"; return 0 ;;
  esac
  local out
  out=$(printf '%s\n' "$row" | rk_carry_parse chain)
  case "$out" in
    ok"$TAB"*)
      local seat root pc
      IFS="$TAB" read -r _ seat root pc <<EOF
$out
EOF
      RK_CH_K=$((seat + 1))
      [ -z "$root" ] || RK_CH_ROOT=$root
      RK_CH_PREVCAUSE=$pc ;;
    *) RK_CH_WHY=${out#bad"$TAB"} ;;
  esac
  [ -n "$RK_CH_K" ] || [ -n "$RK_CH_WHY" ] || RK_CH_WHY="출처 행을 읽지 못했습니다"
  return 0
}

# rk_carry_parse <chain|link> — reads one provenance row on stdin, the
# four-field row a person's re-kickoff writes or the seven-field row of the
# seat's link, and checks its head, field names and order, the run id and the
# two hashes. `chain` prints `ok<TAB>seat count<TAB>root run<TAB>cause` (count 0
# and the other two empty for a four-field row); `link` prints
# `ok<TAB>carried run<TAB>manifest sha256<TAB>authorization record sha256`.
# Either prints `bad<TAB><reason>` for a row it cannot read. The seven-field
# checks are the same for both, so a seat's row in the middle of a lineage is
# read by the standard `rk_chain` reads it by.
rk_carry_parse() {
  awk -v mode="$1" '
    function hex(v) { return v ~ /^[0-9a-f]+$/ && length(v) == 64 }
    function idok(v) { return v ~ /^[A-Za-z0-9._-]+$/ && v != "." && v != ".." }
    {
      n = split($0, f, / \| /)
      if (n != 4 && n != 7) { print "bad\t출처 행의 필드 수가 맞지 않습니다"; exit }
      if (f[1] != "- `사전 인가`") { print "bad\t출처 행의 머리가 다릅니다"; exit }
      split("이어받은 런,매니페스트 sha256,인가 기록 sha256,좌석 연쇄,뿌리 런,원인", want, ",")
      for (i = 2; i <= n; i++) {
        p = index(f[i], "=")
        if (p == 0 || substr(f[i], 1, p - 1) != want[i - 1]) { print "bad\t출처 행의 필드 이름이나 순서가 다릅니다"; exit }
        v[i - 1] = substr(f[i], p + 1)
      }
      if (!idok(v[1]) || !hex(v[2]) || !hex(v[3])) { print "bad\t출처 행의 런 id 나 해시가 형식에 맞지 않습니다"; exit }
      if (n == 7) {
        if (v[4] !~ /^[1-9][0-9]*$/) { print "bad\t출처 행의 좌석 연쇄가 양의 정수가 아닙니다"; exit }
        if (!idok(v[5])) { print "bad\t출처 행의 뿌리 런이 런 id 가 아닙니다"; exit }
        if (v[6] == "" || v[6] ~ /[ \t]/) { print "bad\t출처 행의 원인이 비었거나 형식에 맞지 않습니다"; exit }
      }
      if (mode == "link") { printf "ok\t%s\t%s\t%s\n", v[1], v[2], v[3]; exit }
      if (n == 4) { print "ok\t0\t\t"; exit }
      printf "ok\t%s\t%s\t%s\n", v[4], v[5], v[6]
    }'
}

# rk_upper_lineage_holds — 0 when the base document moved since the current
# MANIFEST's `베이스 설계` row and only this run's own lineage moved it, so the
# row may take the document's present hash without a question. Sets RK_UL_NOW to
# that hash. The lineage is MANIFEST's run and every run its `이어받은 런` rows
# reach while each link's manifest matches the hash the row carries. An entry of
# `## 개정 이력` counts as after the row when it is dated on or after the day
# before the source's kickoff: entries hold a date with no zone, and the row
# matched the document when that kickoff froze it. An earlier foreign entry on
# that day therefore refuses too, which only sends the re-kickoff down the path
# it takes without this function. No such entry, or any entry from outside the
# lineage, returns 1.
rk_upper_lineage_holds() {
  RK_UL_NOW=""
  local row doc sha now epoch since runs cur rows n out a msha gsha amf depth=0 e seen=0
  row=$(manifest_base_design_rows | head -n 1)
  [ -n "$row" ] || return 1
  doc=$(manifest_row_fields "$row" '문서' | head -n 1)
  sha=$(manifest_row_fields "$row" 'sha256' | head -n 1)
  now=$(rk_sha "$RK_BASE/$doc")
  [ -n "$now" ] && [ "$now" != "$sha" ] || return 1
  epoch=$(rk_wide_instant "$(manifest_field '런 정체' '킥오프 일시')")
  rk_num "$epoch" || return 1
  since=$(jq -nr --argjson e "$((epoch - 86400))" '$e | gmtime | strftime("%Y-%m-%d")' 2>/dev/null)
  [ -n "$since" ] || return 1

  runs=" $(manifest_hdr_field 'run-id') "; cur=$MANIFEST
  while [ "$depth" -lt "$RK_IV_DEPTH_MAX" ]; do
    rows=$(MANIFEST="$cur" rk_carry_rows); n=$(printf '%s' "$rows" | grep -c . || true)
    [ "${n:-0}" = "1" ] || break
    out=$(printf '%s\n' "$rows" | rk_carry_parse link)
    case "$out" in ok"$TAB"*) ;; *) break ;; esac
    IFS="$TAB" read -r _ a msha gsha <<EOF
$out
EOF
    case "$runs" in *" $a "*) break ;; esac
    depth=$((depth + 1))
    amf=$(rk_copy "$RK_BASE/docs/pipeline-run/$a.plan.md" "lineage.$depth.plan.md") || break
    [ "$(rk_sha "$amf")" = "$msha" ] || break
    runs="$runs$a "; cur=$amf
  done

  while IFS= read -r e; do
    [ -n "$e" ] || continue
    case "$runs" in *" $e "*) seen=1 ;; *) return 1 ;; esac
  done <<EOF
$(awk -v since="$since" '
    /^## / { insec = ($0 == "## 개정 이력"); next }
    !insec || !/^### / { next }
    {
      if ($0 !~ /^### 개정 [0-9]+ — [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] · 런 [^ ]+ · 티켓 T[0-9]+$/) { print "?"; next }
      split($0, f, " · ")
      d = f[1]; sub(/^.* — /, "", d)
      if (d >= since) { r = f[2]; sub(/^런 /, "", r); print r }
    }' "$RK_BASE/$doc" 2>/dev/null)
EOF
  [ "$seen" = 1 ] || return 1
  RK_UL_NOW=$now
}

# rk_iv_resolve <keep> — where the new run's interview record comes from. The
# argument is the count of remaining `design`/`visual` steps (`G_IV_KEEP`, or
# check 8's `hasiv`). Reads the current MANIFEST (the previous run's copy),
# RK_BASE and RK_PREV, writes nothing outside RK_TMP and never changes MANIFEST:
# an ancestor's manifest is read through a `MANIFEST=<copy>` prefix on that one
# call. Sets, always and first:
#   RK_IV_ROW   — the interview row to carry, its path not yet moved;
#   RK_IV_FROM  — the run that holds that row (RK_PREV for the source itself);
#   RK_IV_DEPTH — how many links back it was found, 0 for the source;
#   RK_IV_COPY · RK_IV_SHA — the ancestor record's private copy and its sha256,
#                 set only at depth 1 or more;
#   RK_IV_WHY   — the one line that stops the walk, empty when nothing did.
# A source with exactly one row returns it at depth 0, and a source with two or
# more rows, or with no row but a record file at the conventional path, returns
# with nothing set: each mode checks those as it always has. Only a source with
# neither, and a keep of 1 or more, walks the `이어받은 런` rows back to the
# nearest ancestor holding a row, matching each link's manifest and
# authorization record against the hashes the row carries, and the record
# against the ancestor's row. The first link that does not hold stops the walk;
# no farther ancestor is tried.
rk_iv_resolve() {
  RK_IV_ROW=""; RK_IV_FROM=""; RK_IV_DEPTH=0; RK_IV_COPY=""; RK_IV_SHA=""; RK_IV_WHY=""
  local keep="${1:-0}" rows n
  rows=$(rk_interview_rows); n=$(printf '%s' "$rows" | grep -c . || true)
  if [ "${n:-0}" = "1" ]; then RK_IV_ROW=$rows; RK_IV_FROM=$RK_PREV; return 0; fi
  [ "${n:-0}" = "0" ] || return 0
  [ ! -e "$RK_BASE/docs/pipeline-run/$RK_PREV.interview.md" ] || return 0
  rk_num "$keep" || return 0
  [ "$keep" -ge 1 ] || return 0

  local c="$RK_PREV" cur="$MANIFEST" seen=" $RK_PREV " depth=0 out a msha gsha
  local amf agr link hr br arows an apath asha acopy
  while :; do
    rows=$(MANIFEST="$cur" rk_carry_rows); n=$(printf '%s' "$rows" | grep -c . || true)
    case "${n:-0}" in
      0) RK_IV_WHY="계보 $c: 뿌리 런까지 인터뷰 행이 없습니다"; return 0 ;;
      1) ;;
      *) RK_IV_WHY="계보 $c: 출처 행이 ${n}개입니다"; return 0 ;;
    esac
    out=$(printf '%s\n' "$rows" | rk_carry_parse link)
    case "$out" in
      ok"$TAB"*) ;;
      *) RK_IV_WHY="계보 $c: 출처 행을 읽지 못했습니다 — ${out#bad"$TAB"}"; return 0 ;;
    esac
    IFS="$TAB" read -r _ a msha gsha <<EOF
$out
EOF
    link="계보 고리 $c → $a"
    case "$seen" in *" $a "*) RK_IV_WHY="$link: 순환합니다 — $a 을 이미 지났습니다"; return 0 ;; esac
    depth=$((depth + 1))
    [ "$depth" -le "$RK_IV_DEPTH_MAX" ] || { RK_IV_WHY="$link: ${RK_IV_DEPTH_MAX}대를 넘습니다"; return 0; }
    amf=$(rk_copy "$RK_BASE/docs/pipeline-run/$a.plan.md" "anc.$depth.plan.md") \
      || { RK_IV_WHY="$link: 조상 매니페스트가 없습니다: $RK_BASE/docs/pipeline-run/$a.plan.md"; return 0; }
    [ "$(rk_sha "$amf")" = "$msha" ] || { RK_IV_WHY="$link: 조상 매니페스트 sha256 이 이어받은 런 행과 다릅니다"; return 0; }
    hr=$(MANIFEST="$amf" manifest_hdr_field 'run-id'); br=$(MANIFEST="$amf" manifest_field '런 정체' '런 id')
    if [ "$hr" != "$a" ] || [ "$br" != "$a" ]; then
      RK_IV_WHY="$link: 조상 매니페스트의 run-id 가 맞지 않습니다 — 머리 run-id=$hr · 본문 런 id=$br"; return 0
    fi
    agr=$(rk_copy "$RK_BASE/docs/pipeline-grant/$a.md" "anc.$depth.grant.md") \
      || { RK_IV_WHY="$link: 조상 인가 기록이 없습니다"; return 0; }
    [ "$(rk_sha "$agr")" = "$gsha" ] || { RK_IV_WHY="$link: 조상 인가 기록 sha256 이 이어받은 런 행과 다릅니다"; return 0; }
    arows=$(MANIFEST="$amf" rk_interview_rows); an=$(printf '%s' "$arows" | grep -c . || true)
    if [ "${an:-0}" -gt 1 ]; then RK_IV_WHY="$link: 조상 인터뷰 행이 ${an}개입니다"; return 0; fi
    if [ "${an:-0}" = "1" ]; then
      apath=$(manifest_row_fields "$arows" '인터뷰 기록' | head -n 1)
      asha=$(manifest_row_fields "$arows" 'sha256' | head -n 1)
      [ "$apath" = "docs/pipeline-run/$a.interview.md" ] \
        || { RK_IV_WHY="$link: 조상 인터뷰 행의 경로가 docs/pipeline-run/$a.interview.md 가 아닙니다: $apath"; return 0; }
      acopy=$(rk_copy "$RK_BASE/$apath" "anc.$depth.interview.md") \
        || { RK_IV_WHY="$link: 조상 인터뷰 기록 파일이 없습니다: $apath"; return 0; }
      [ "$(rk_sha "$acopy")" = "$asha" ] || { RK_IV_WHY="$link: 조상 인터뷰 기록 sha256 이 조상 행과 다릅니다"; return 0; }
      RK_IV_ROW=$arows; RK_IV_FROM=$a; RK_IV_DEPTH=$depth; RK_IV_COPY=$acopy; RK_IV_SHA=$asha
      return 0
    fi
    [ ! -e "$RK_BASE/docs/pipeline-run/$a.interview.md" ] \
      || { RK_IV_WHY="$link: 조상에 인터뷰 기록 파일은 있는데 인터뷰 행이 없습니다"; return 0; }
    c=$a; cur=$amf; seen="$seen$a "
  done
}

# rk_seat_token <token> — succeeds for the end tokens a seat may carry on: the
# budget a new link is handed again.
rk_seat_token() {
  case "$1" in 마감|천장|무진전) return 0 ;; esac
  return 1
}

# rk_host_claim_ok <session id> — `--claim` names the host's live, unreleased,
# largest judgment claim on the source run, and that claim is this session's.
# The claim file is `<pace root>/successor/<source run id>/claim.<n>`, lines
# `<key><TAB><value>`; it is only read here. The session id is the one the
# host made and handed to its session, so a model cannot pick it.
rk_host_claim_ok() {
  local sid="$1" f="$RK_CLAIM" dir base n max m g a s p fp
  [ -n "$sid" ] && [ -n "$f" ] && [ -f "$f" ] || return 1
  dir=$(cd "$(dirname "$f")" 2>/dev/null && pwd -P) || return 1
  [ "$(basename "$dir")" = "$RK_PREV" ] || return 1
  base=$(basename "$f")
  n=${base#claim.}
  case "$base" in claim.*) ;; *) return 1 ;; esac
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  max=0
  for g in "$dir"/claim.*; do
    [ -e "$g" ] || continue
    m=${g##*.}
    case "$m" in ''|*[!0-9]*) continue ;; esac
    [ "$m" -gt "$max" ] && max=$m
  done
  [ "$n" = "$max" ] || return 1
  [ ! -e "$dir/release.$n" ] || return 1
  a=$(awk -F '\t' '$1 == "행위자" { print $2; exit }' "$f")
  s=$(awk -F '\t' '$1 == "세션" { print $2; exit }' "$f")
  p=$(awk -F '\t' '$1 == "pid" { print $2; exit }' "$f")
  fp=$(awk -F '\t' '$1 == "지문" { sub(/^[^\t]*\t/, ""); print; exit }' "$f")
  [ "$a" = "호스트" ] && [ "$s" = "$sid" ] || return 1
  cc_holder_is_live "$p" "$fp"
}

# rk_seg_last_state <key> — the `상태` of the source ledger's last `segment`
# row of that id, or nothing.
rk_seg_last_state() {
  manifest_row_fields "$(rk_ledger_seg_rows "$1" | tail -n 1)" '상태' | head -n 1
}

# rk_park_answer_records <key> — the records the person's `세그먼트 park`
# answers of a parked segment name, one `<이름><TAB><기록 다이제스트|->` per
# line in ledger order: the name under `halt/` (`<이름>`, or `shift/<이름>` for
# a record under `halt/shift/`), and the sha256 the last such answer on that
# record was given to, `-` when its row carries none. Only an
# answer standing inside the segment's last park stretch counts: after its
# last `segment` row that is not `park`, and before the first `park` row
# after that one. An answer from an earlier park the person lifted, or a
# record answered another way before a gate rule parked the segment, is not
# this park's cause. The fields are matched as `rk_adopt_causes` matches them.
rk_park_answer_records() {
  RC_K="$1" awk '
    function fld(name,   n, i, a, s) {
      n = split($0, a, / \| /)
      for (i = 2; i <= n; i++) { s = a[i]; sub(/[[:space:]]+$/, "", s); if (s == name) return 1 }
      return 0
    }
    function val(name,   n, i, a, s) {
      n = split($0, a, / \| /)
      for (i = 2; i <= n; i++) { s = a[i]; sub(/[[:space:]]+$/, "", s); if (index(s, name "=") == 1) return substr(s, length(name) + 2) }
      return ""
    }
    index($0, "- `segment` | ") == 1 && fld("id=" ENVIRON["RC_K"]) {
      if (val("상태") == "park") { if (!inpark) { tr = NR; inpark = 1 } }
      else { np = NR; inpark = 0; tr = 0 }
      next
    }
    index($0, "- `중단 답` | ") == 1 && fld("세그먼트=" ENVIRON["RC_K"]) && fld("선택지=세그먼트 park") {
      na++; at[na] = NR; rec[na] = val("중단 기록"); dg[na] = val("기록 다이제스트")
      if (length(dg[na]) != 64 || dg[na] ~ /[^0-9a-f]/) dg[na] = "-"
    }
    END {
      if (!inpark) exit
      for (i = 1; i <= na; i++) {
        if (at[i] <= np || at[i] >= tr) continue
        r = rec[i]; p = index(r, "/halt/")
        while (p > 0) { r = substr(r, p + 6); p = index(r, "/halt/") }
        if (r == "") continue
        if (!(r in last)) ord[++no] = r
        last[r] = dg[i]
      }
      for (i = 1; i <= no; i++) printf "%s\t%s\n", ord[i], last[ord[i]]
    }' "$RK_PL" 2>/dev/null || true
}

# rk_continue_settle_records <settle-answers output> — the evidence-request
# records of the clauses whose last answer by a person is `불가능으로 정산하고
# 이어 가기`, one `shift/<이름><TAB><기록 다이제스트|->` per line.
rk_continue_settle_records() {
  awk -F '\t' '$2 == "불가능으로 정산하고 이어 가기" && $3 != "-" { printf "%s\t%s\n", $3, $4 }' <<<"$1"
}

# rk_dep_preds <key> <err file> — the predecessor keys a parked segment's
# dependency park waits on (space-joined), `아님` when its park is its own, or
# `미상`. The driver's dependency park (`dep-park`) is asked first and answers
# when it is not `아님`. A `세그먼트 park` answer inside the segment's last park
# stretch is a cause of its own, so it gives `아님` before a router run's cone
# rows are read (`cone-dep-park`): a predecessor's cone may hold a segment whose
# park has nothing to do with it. The cone reading itself gives `아님` for every
# other answer by a person that may have parked the segment — to a question on
# it, an act's approval included, or to its halt (`보류`, `파킹`, `런 밖에서
# 처리`, a `외부-보류` route) — by the same gate judgment the segment and cone
# rows are refused on, and for an act-scope `blocked` row that names the
# segment. It gives `미상` for a segment only a predecessor's cone holds, with
# no cone row of its own.
rk_dep_preds() {
  local v
  v=$(rk_gate dep-park "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$2" "$1")
  if [ "$v" != "아님" ]; then printf '%s' "$v"; return 0; fi
  if [ -n "$(rk_park_answer_records "$1")" ]; then printf '아님'; return 0; fi
  rk_gate cone-dep-park "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$2" "$1"
}

# rk_cause_records <settle-answers output> — the causes a `종료 부류=이어감`
# run stopped on, one `<종류><TAB><값><TAB><다이제스트|->` line each, each value
# once. The digest is the sha256 a record had when the person answered it; `-`
# on every other kind, on an answer that carries none, and on a record whose
# answers carry different ones:
#   기록<TAB><기록 이름>     a record whose cause must be gone (`<이름>` under
#                            `halt/`, `shift/<이름>` under `halt/shift/`);
#   세그먼트<TAB><키>        a parked segment with no such record, asked of a
#                            person: no `세그먼트 park` answer inside its last
#                            park stretch, or a dependency park one of whose
#                            predecessors (followed back) is not parked, or
#                            none of whose predecessors gives a cause of its
#                            own — parks that wait on each other;
#   미상<TAB><키>            a parked segment the gate could not tell a
#                            dependency park from another, asked of a person.
# A parked segment is one whose last `segment` row is `park`. Its cause is the
# record its person's `세그먼트 park` answer names (`rk_park_answer_records`);
# a dependency park (`rk_dep_preds`) has none of its own and stands for its
# predecessors', which are parked segments counted themselves. A park a
# person's answer may have caused is never one. A dependency
# park is the driver's (`dep-park`), or a router run's (`cone-dep-park`): the
# segment's own cone names the parked predecessor in `미완 선행`. One a
# predecessor's cone holds without such a row is `미상`. With no
# parked segment, the causes are the evidence-request records of the clauses
# a person last answered `불가능으로 정산하고 이어 가기`; with one, those
# records are not causes. Nothing printed means the ledger shows no cause, and
# the caller asks a person about that.
rk_cause_records() {
  local keys key parked="" err="$RK_TMP/cause.err" dp q d seen walk nonpark given r got out=""
  keys=$( { grep -E '^- `segment` ' "$RK_PL" 2>/dev/null || true; } \
    | while IFS= read -r r; do manifest_row_fields "$r" 'id' | head -n 1; printf '\n'; done | awk 'NF && !s[$0]++')
  for key in $keys; do
    [ "$(rk_seg_last_state "$key")" = "park" ] && parked="$parked $key"
  done
  if [ -z "$parked" ]; then
    while IFS= read -r r; do
      [ -n "$r" ] && out="${out}기록${TAB}${r}
"
    done <<EOF
$(rk_continue_settle_records "$1")
EOF
    rk_cause_uniq "$out"
    return 0
  fi
  for key in $parked; do
    dp=$(rk_dep_preds "$key" "$err")
    case "$dp" in
      아님)
        got=$(rk_park_answer_records "$key")
        if [ -n "$got" ]; then
          while IFS= read -r r; do
            [ -n "$r" ] && out="${out}기록${TAB}${r}
"
          done <<EOF
$got
EOF
        else
          out="${out}세그먼트${TAB}${key}${TAB}-
"
        fi ;;
      미상)
        out="${out}미상${TAB}${key}${TAB}-
" ;;
      *)
        # Follow the predecessors back. A predecessor that is not parked is a
        # cause nobody recorded. One parked for its own reason is a cause
        # counted on its own; when the walk meets neither, the parks wait on
        # each other and no line would stand for this one.
        q=$dp; seen=" $key "; nonpark=""; given=""
        while [ -n "$q" ]; do
          walk=$q; q=""
          for d in $walk; do
            case "$seen" in *" $d "*) continue ;; esac
            seen="$seen$d "
            if [ "$(rk_seg_last_state "$d")" != "park" ]; then nonpark=1; continue; fi
            r=$(rk_dep_preds "$d" "$err")
            case "$r" in
              아님|미상) given=1 ;;
              *) q="$q $r" ;;
            esac
          done
          q=${q# }
        done
        if [ -n "$nonpark" ] || [ -z "$given" ]; then
          out="${out}세그먼트${TAB}${key}${TAB}-
"
        fi ;;
    esac
  done
  rk_cause_uniq "$out"
}

# rk_cause_uniq <lines> — one line per kind and value, in first-seen order; a
# value whose lines carry different digests gets `-`.
rk_cause_uniq() {
  awk -F '\t' '
    !NF { next }
    { k = $1 "\t" $2 }
    !(k in dg) { ord[++n] = k; dg[k] = $3; next }
    dg[k] != $3 { dg[k] = "-" }
    END { for (i = 1; i <= n; i++) printf "%s\t%s\n", ord[i], dg[ord[i]] }' <<<"$1"
}

# rk_record_confirm_field <record> <field> — the backquoted value of the
# record's `**해소 확인 명령**` or `**해소 기대 출력**` line, or nothing.
rk_record_confirm_field() {
  sed -n "s/^\*\*$2\*\*: \`\(.*\)\`\$/\1/p" "$1" 2>/dev/null | sed -n '1p'
}

# The total time one judgment may spend running confirmation commands. The
# seat's judgment call runs under a 600-second limit, and each command under
# the gate's own 60, so the last one started stays inside the call.
RK_CAUSE_CAP=420

# rk_basis_open — settles where `--basis-out` is written and removes the file an
# earlier judgment left there. RK_BASIS_DIR stays empty when nothing is to be
# written: no argument, a directory that cannot be entered, or a path under the
# source's run directory or its `docs/pipeline-run/`, compared with symlinks
# resolved. Every refusal is one stderr line and never ends the judgment.
rk_basis_open() {
  local d root
  RK_BASIS_DIR=""; RK_BASIS_NAME=""
  [ -n "$RK_BASIS_OUT" ] || return 0
  RK_BASIS_NAME=${RK_BASIS_OUT##*/}
  case "$RK_BASIS_OUT" in
    /*) d=${RK_BASIS_OUT%/*}/ ;;
    */*) d="./${RK_BASIS_OUT%/*}" ;;
    *) d=. ;;
  esac
  d=$(cd "$d" 2>/dev/null && pwd -P) || d=""
  if [ -z "$d" ] || [ -z "$RK_BASIS_NAME" ] || { [ -d "$RK_BASIS_OUT" ] && [ ! -L "$RK_BASIS_OUT" ]; }; then
    printf '%s: 원인 해소 근거 파일을 쓸 수 없는 경로입니다: %s\n' "$RK_PROG" "$RK_BASIS_OUT" >&2
    return 0
  fi
  for root in "$RK_PRD" "$RK_BASE/docs/pipeline-run"; do
    [ -n "$root" ] || continue
    root=$(cd "$root" 2>/dev/null && pwd -P) || continue
    case "$d/" in
      "$root"/*)
        printf '%s: 원천 런의 자리에는 원인 해소 근거 파일을 쓰지 않습니다: %s\n' "$RK_PROG" "$RK_BASIS_OUT" >&2
        return 0 ;;
    esac
  done
  if ! rm -f "$d/$RK_BASIS_NAME" 2>/dev/null; then
    printf '%s: 앞 판정의 원인 해소 근거 파일을 지우지 못했습니다: %s\n' "$RK_PROG" "$RK_BASIS_OUT" >&2
    return 0
  fi
  RK_BASIS_DIR="$d"
}

# rk_basis_write <lines> — the judge's cause lines into the `--basis-out` file.
rk_basis_write() {
  local tmp
  [ -n "$RK_BASIS_DIR" ] || return 0
  if tmp=$(mktemp "$RK_BASIS_DIR/.cc-rekick-basis.XXXXXX" 2>/dev/null); then
    if printf '%s' "$1" 2>/dev/null > "$tmp" && mv -f "$tmp" "$RK_BASIS_DIR/$RK_BASIS_NAME" 2>/dev/null; then return 0; fi
    rm -f "$tmp" 2>/dev/null
  fi
  printf '%s: 원인 해소 근거 파일을 쓰지 못했습니다: %s\n' "$RK_PROG" "$RK_BASIS_OUT" >&2
}

# ---------------------------------------------------------------------------
# judge — the seat's verdict on the run it just saw end. Every prohibition is
# evaluated and printed; nothing is asked, and nothing is written but the
# `--basis-out` file.
# ---------------------------------------------------------------------------
rk_judge() {
  local sid="${CLAUDE_CODE_SESSION_ID:-}" lines="" waits="" ub gate_tok states
  local endrow etok ekind nprog nclause=0 nmet=0 cid cst cev remain
  rk_prev_paths
  rk_basis_open
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || rk_fail "원천 매니페스트를 읽을 수 없습니다: $RK_PM"
  rk_not_reviewer
  rk_fire() { lines="${lines}금지선${TAB}$1${TAB}$2
"; }

  # L14 — the run belongs to this session's lineage, or this session holds the
  # host's judgment claim on it (`--claim`, made by the successor helper).
  if [ -z "$sid" ] || [ -z "$RK_PRD" ] || ! grep -qxF -- "$sid" "$RK_PRD/session-lineage" 2>/dev/null; then
    if ! rk_host_claim_ok "$sid"; then
      rk_fire L14 "이 세션은 원천 런 $RK_PREV 의 계보에 없습니다"
    fi
  fi

  # L1 — the run ended. An invalidated run is L10's, not this line's.
  ub=$(cc_unresolved_blocked "$RK_PL" 2>/dev/null) || ub=""
  if rk_is_live; then
    rk_fire L1 "원천 런 $RK_PREV 은 아직 살아 있습니다"
  elif ! rk_invalidated "$ub"; then
    gate_tok=$(rk_gate_ended "$RK_TMP/judge-gate.err")
    case "$gate_tok" in
      끝남) ;;
      안끝남) rk_fire L1 "원천 런 $RK_PREV 은 게이트가 끝내지 않았습니다 (보류·대기)" ;;
      *) rk_fire L1 "원천 런 $RK_PREV 의 종료를 게이트에서 판정하지 못했습니다" ;;
    esac
  fi

  # L2 — the run completed.
  endrow=$(rk_end_row "$RK_PL")
  etok=${endrow%%"$TAB"*}; ekind=${endrow#*"$TAB"}
  [ -n "$endrow" ] || { etok=""; ekind=""; }
  states=$(rk_clause_states "$RK_PL")
  while IFS="$TAB" read -r cid cst cev; do
    [ -n "$cid" ] || continue
    nclause=$((nclause + 1))
    case "$cst" in 충족|이관) nmet=$((nmet + 1)) ;; esac
  done <<EOF
$states
EOF
  if rk_clauses_all_met "$states"; then
    rk_fire L2 "원천 런 $RK_PREV 은 종료 절을 모두 채웠습니다"
  elif [ "$etok" = "해당없음" ] && [ "$ekind" = "완료" ]; then
    rk_fire L2 "원천 런 $RK_PREV 은 정상 완료로 끝났습니다"
  fi

  # L3 — a person gave it up, or another run took it over. The cause block
  # below fires it too, on a clause whose last answer gives the run up.
  case "$ekind" in
    포기|이어받음) rk_fire L3 "원천 런 $RK_PREV 의 종료 부류가 $ekind 입니다" ;;
  esac

  # What the source still waits on is asked, one record at a time: each open
  # approval and each unanswered halt record is a wait carrying that record's
  # own question. The record stays with the source; the answer only says
  # whether to open the successor run without it.
  rk_open_approvals "$RK_PL"
  rk_unanswered_halt_names "$RK_PRD" "$RK_PL"
  local rkey rq
  while IFS="$TAB" read -r rkey rq; do
    [ -n "$rkey" ] || continue
    rk_judge_asked "$rkey" && continue
    waits="${waits}대기${TAB}${rkey%% *}${TAB}${rkey}${TAB}${rq}
"
  done <<EOF
$(rk_open_record_pairs "$RK_PRD" "$RK_PL")
EOF

  # The causes of a run a person chose to continue. Only a void ending with
  # `종료 부류=이어감` reaches here; each cause either has its record's
  # confirmation command match now, or is a wait a person answers. Nothing is
  # written to the source: the probe keeps no count, no match file and no log.
  #
  # The person's last answer on each impossible clause is read first. One that
  # reads `불가능으로 정산` closed the run's goal after the choice to go on, so
  # L3 stands whatever the ending row says and no command is run. Answers that
  # could not be read, an answer that is neither settle option, and a ledger
  # that shows no cause at all each leave the cause unknown, which is one wait
  # of its own: a run with nothing to check is not a run whose causes are gone.
  local ncause=0 nres=0 cfacts="" ck cv cdig cnow ckey cf cq csent cpr ccmd cwant cal cwd cstart ccap
  local csettle="" cgave="" ccont="" cunknown="" ccauses
  if [ "$etok" = "해당없음" ] && [ "$ekind" = "이어감" ]; then
    ccont=1
    csettle=$(rk_gate settle-answers "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$RK_TMP/cause.err")
    if [ "$csettle" = "판정불가" ]; then
      cunknown=1; csettle=""
    else
      while IFS="$TAB" read -r cid cv ck cdig; do
        [ -n "$cid" ] || continue
        case "$cv" in
          '불가능으로 정산')
            cgave=1
            rk_fire L3 "원천 런 $RK_PREV 의 종료 절 $cid 에 사람이 마지막으로 준 답이 \`불가능으로 정산\` 입니다" ;;
          '불가능으로 정산하고 이어 가기') ;;
          *) cunknown=1 ;;
        esac
      done <<EOF
$csettle
EOF
    fi
  fi
  if [ -n "$ccont" ] && [ -z "$cgave" ]; then
    ccauses=$(rk_cause_records "$csettle")
    if [ -n "$cunknown" ] || [ -z "$ccauses" ]; then
      ccauses="${ccauses:+$ccauses
}원인미상${TAB}원인 미상${TAB}-"
    fi
    ccap=$RK_CAUSE_CAP
    case "${CC_REKICK_CAUSE_CAP_TEST_SECONDS:-}" in
      ''|*[!0-9]*) ;;
      *) [ "$CC_REKICK_CAUSE_CAP_TEST_SECONDS" -lt "$ccap" ] && ccap=$CC_REKICK_CAUSE_CAP_TEST_SECONDS ;;
    esac
    cstart=$(date -u +%s)
    while IFS="$TAB" read -r ck cv cdig; do
      [ -n "$ck" ] || continue
      ncause=$((ncause + 1))
      case "$ck" in
        기록|원인미상) ckey="원인해소 $cv" ;;
        *) ckey="원인해소 세그먼트 $cv" ;;
      esac
      if rk_judge_asked "$ckey"; then
        nres=$((nres + 1))
        cfacts="${cfacts}사실${TAB}원인 해소 근거${TAB}${cv}${TAB}-${TAB}-${TAB}사람 답
"
        continue
      fi
      case "$ck" in
        세그먼트)
          waits="${waits}대기${TAB}원인해소${TAB}${ckey}${TAB}세그먼트 \`$cv\` 는 \`세그먼트 park\` 답 없이 park 되었습니다 — 원인이 풀렸는지 확인해 주세요
"
          continue ;;
        미상)
          waits="${waits}대기${TAB}원인해소${TAB}${ckey}${TAB}세그먼트 \`$cv\` 가 의존 park 인지 판별하지 못했습니다 — 원인이 풀렸는지 확인해 주세요
"
          continue ;;
        원인미상)
          waits="${waits}대기${TAB}원인해소${TAB}${ckey}${TAB}이 런이 멈춘 원인을 원장에서 확인하지 못했습니다 — 원인이 풀렸는지 확인해 주세요
"
          continue ;;
      esac
      cf="$RK_PRD/halt/$cv"
      cq=""; csent=""
      cnow=$(rk_sha "$cf" 2>/dev/null) || cnow=""
      if [ ! -f "$cf" ] || [ ! -r "$cf" ]; then
        csent='해소 확인 명령을 실행할 수 없습니다(기록을 읽지 못함)'
      elif [ "$cdig" = "-" ]; then
        # Neither the command nor the question of a record that may have
        # changed since the answer is used: both are the new text's.
        csent='답한 뒤 기록이 바뀌었습니다(답 행에 기록 다이제스트가 없어 같은 기록인지 확인하지 못함) — 원인이 풀렸는지 확인해 주세요'
      elif [ "$cnow" != "$cdig" ]; then
        csent="답한 뒤 기록이 바뀌었습니다(답한 때 $(printf '%.12s' "$cdig"), 지금 $(printf '%.12s' "$cnow")) — 원인이 풀렸는지 확인해 주세요"
      else
        cq=$( { grep -m 1 -E '^\*\*질문 문면\*\*:' "$cf" 2>/dev/null || true; } | sed -E 's/^\*\*질문 문면\*\*:[[:space:]]*//' | tr '\t' ' ')
        if [ $(( $(date -u +%s) - cstart )) -ge "$ccap" ]; then
          csent='해소 확인 명령을 실행할 수 없습니다(판정 시간 상한)'
        else
          cpr=$(rk_gate confirm-probe "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$RK_TMP/cause.err" "$cf")
          ccmd=$(rk_record_confirm_field "$cf" '해소 확인 명령' | tr '\t' ' ')
          cwant=$(rk_record_confirm_field "$cf" '해소 기대 출력' | tr '\t' ' ')
          case "$cpr" in
            일치)
              nres=$((nres + 1))
              cal=${cv##*/}; cal=${cal%.md}; cal=${cal%#*}
              cal=$(rk_gate target-of "$MANIFEST" "$RK_PREV" "$RK_PRD" "$RK_PL" "$RK_PG" "$RK_TMP/cause.err" "$cal")
              cwd='-'
              case "$cal" in 미상) ;; *) cwd=$(target_field "$cal" '메인 워크트리' 2>/dev/null) || cwd='-' ;; esac
              cfacts="${cfacts}사실${TAB}원인 해소 근거${TAB}${cv}${TAB}${ccmd:--}${TAB}${cwd:--}${TAB}일치
"
              continue ;;
            "불일치${TAB}"*)
              csent="해소 확인 명령 \`$ccmd\` 의 출력이 기대 출력 \`$cwant\` 와 다릅니다(출력 ${cpr#*"$TAB"} 바이트)" ;;
            없음)
              csent='이 기록에는 해소 확인 명령이 없습니다 — 원인이 풀렸는지 확인해 주세요' ;;
            "거부${TAB}"*|"판정불가${TAB}"*)
              csent="해소 확인 명령을 실행할 수 없습니다(${cpr#*"$TAB"})" ;;
            *)
              csent='해소 확인 명령을 실행할 수 없습니다(판정불가)' ;;
          esac
        fi
      fi
      waits="${waits}대기${TAB}원인해소${TAB}${ckey}${TAB}${cq:+$cq — }${csent}
"
    done <<EOF
$ccauses
EOF
  fi

  # L6 · L7 — the chain's count against the consent row's cap, and the row.
  rk_chain "$MANIFEST" "$RK_PL" "$RK_PREV"
  if [ -n "$RK_CH_WHY" ]; then
    rk_fire L6 "연쇄 수를 낼 수 없습니다 — $RK_CH_WHY"
  elif [ -n "$RK_CH_CAP" ] && [ "$RK_CH_K" -gt "$RK_CH_CAP" ]; then
    rk_fire L6 "좌석 연쇄 $RK_CH_K 가 연쇄 상한 $RK_CH_CAP 을 넘습니다"
  fi
  [ -n "$(manifest_rekick_rows)" ] || rk_fire L7 "원천 매니페스트에 재킥오프 동의 행이 없습니다"

  # L9 — a budget end with nothing moved. Whether to spend again is a person's
  # call, so it is a wait under the key `진전 없음`, not a prohibition; its kind
  # is given apart from the key, whose first word is not the kind.
  nprog=$(rk_progress_rows "$RK_PL" | grep -c . || true)
  if rk_seat_token "$etok" && [ "${nprog:-0}" = "0" ] && ! rk_judge_asked '진전 없음'; then
    waits="${waits}대기${TAB}진전없음${TAB}진전 없음${TAB}원천 런 $RK_PREV 은 진전 없이 $etok 로 끝났습니다. 후속 런을 열까요?
"
  fi

  # L15 — no progress twice in a row inside the seat chain.
  if [ "$etok" = "무진전" ] && [ "$RK_CH_PREVCAUSE" = "무진전" ]; then
    rk_fire L15 "좌석 연쇄 안에서 무진전이 두 번 연속입니다"
  fi

  # L16 — the source's design document is at the lowest size threshold or
  # above, so the re-kicked run's first audit, re-convergence or implement
  # dispatch would be blocked before it starts. It stands with no halt record in
  # the source. An unreadable document does not fire it: that run's first
  # dispatch blocks on the unreadable document itself.
  local szdoc szf szb szt szk szv
  szdoc=$(manifest_field '요소' '설계 문서')
  case "$szdoc" in ''|'(없음)') szf="" ;; *) szf=$(rk_doc_path "$szdoc") ;; esac
  if [ -n "$szf" ] && [ -f "$szf" ] && [ -r "$szf" ]; then
    szt=""
    for szk in audit reconverge implement; do
      szv=$(doc_size_threshold "$szk" | cut -f1)
      [ -n "$szv" ] || continue
      if [ -z "$szt" ] || [ "$szv" -lt "$szt" ]; then szt=$szv; fi
    done
    szb=$(wc -c < "$szf" | tr -d ' ')
    if [ -n "$szt" ] && [ -n "$szb" ] && [ "$szb" -ge "$szt" ]; then
      rk_fire L16 "원천 매니페스트의 설계 문서가 $szb 바이트로 문턱 $szt 를 넘습니다"
    fi
  fi

  # L10 · L11 — the end token.
  if [ "$etok" = "표면이동" ] || rk_invalidated "$ub"; then
    rk_fire L10 "원천 런 $RK_PREV 은 집행 표면 이동으로 끝났습니다"
  elif ! rk_seat_token "$etok"; then
    # A void ending a person chose to continue is the seat's to open too, once
    # every cause is gone — the cause waits above decide that, not this line.
    if [ "$etok" = "해당없음" ] && { [ "$ekind" = "완료" ] || [ "$ekind" = "이어감" ]; }; then :
    else rk_fire L11 "종료 토큰 '${etok:-}' 은 좌석이 이어 가는 끝(마감·천장·무진전)이 아닙니다"; fi
  fi

  # L12 — the source's frozen files, through `verify`. Its two questions are
  # waits too, beside the open records' above.
  ( rk_verify ) > "$RK_TMP/judge-verify.out" 2>/dev/null
  local ivwhy
  ivwhy=$(awk -F '\t' '$1 == "검사" && $2 == "인터뷰" && $3 == "실패" && index($4, "계보") == 1 { print $4; exit }' "$RK_TMP/judge-verify.out")
  if awk -F '\t' '$1 == "판정" && $2 == "실패" { f = 1 } END { exit !f }' "$RK_TMP/judge-verify.out" && [ -n "$ivwhy" ]; then
    # A broken lineage link is named on the seat's line verbatim.
    rk_fire L12 "verify 가 실패했습니다 ($(awk -F '\t' '$1 == "판정" { sub(/(, )?인터뷰$/, "", $3); sub(/인터뷰, /, "", $3); if ($3 != "") printf "%s; ", $3; exit }' "$RK_TMP/judge-verify.out")인터뷰 — $ivwhy)"
  elif awk -F '\t' '$1 == "판정" && $2 == "실패" { f = 1 } END { exit !f }' "$RK_TMP/judge-verify.out"; then
    rk_fire L12 "verify 가 실패했습니다 ($(awk -F '\t' '$1 == "판정" { print $3; exit }' "$RK_TMP/judge-verify.out"))"
  elif ! grep -q "^판정${TAB}통과" "$RK_TMP/judge-verify.out"; then
    rk_fire L12 "verify 의 판정을 읽지 못했습니다"
  fi
  local qk qkind qa qb qc qd
  while IFS="$TAB" read -r qk qkind qa qb qc qd; do
    [ "$qk" = "질문" ] || continue
    case "$qkind" in
      베이스설계)
        rk_judge_asked '7.8' && continue
        waits="${waits}대기${TAB}베이스설계${TAB}7.8${TAB}베이스 설계 문서 $qa 이 원천을 얼린 뒤 바뀌었습니다 (행 sha256 $(printf '%.12s' "$qb") → 지금 $(printf '%.12s' "$qc")) — 지금 해시로 묶을까요?
" ;;
      자동채택)
        rk_judge_asked '7.7 자동채택' && continue
        waits="${waits}대기${TAB}어휘${TAB}7.7 자동채택${TAB}이 자동 채택 행의 판단 부류는 지금 어휘가 받지 않습니다: $qa — 어떻게 할까요?
" ;;
    esac
  done < "$RK_TMP/judge-verify.out"

  # L13 — another manifest under this base already carried the source on.
  local m
  for m in "$RK_BASE"/docs/pipeline-run/*.plan.md; do
    [ -f "$m" ] || continue
    [ "$m" = "$RK_PM" ] && continue
    if grep -E '^- `사전 인가` \| ' "$m" 2>/dev/null | awk -v p="이어받은 런=$RK_PREV" '
         { n = split($0, f, / \| /); for (i = 2; i <= n; i++) { s = f[i]; sub(/[[:space:]]+$/, "", s); if (s == p) h = 1 } }
         END { exit !h }'; then
      rk_fire L13 "다른 매니페스트가 이미 원천 런 $RK_PREV 을 이어받았습니다: ${m#"$RK_BASE"/}"
    fi
  done

  # L17 · 미룸 — the floor the source's ending row carries. Past the judgment
  # plus seven days it is a prohibition, left to a person's re-kickoff; past
  # now plus W (the interval the kickoff helper would give a run opened now) it
  # puts the follow-up run off until S = floor − W. A floor that cannot be read,
  # or no W, leaves the judgment as it was.
  local floor fle jnow w defer=""
  floor=$(rk_rekick_floor "$RK_PL")
  fle=""; [ -z "$floor" ] || fle=$(rk_wide_instant "$floor")
  case "$fle" in
    ''|*[!0-9]*) ;;
    *)
      jnow=$(date -u +%s)
      if [ "$fle" -gt $((jnow + RK_DEFER_MAX)) ]; then
        rk_fire L17 "재킥 하한 $floor 이 판정 시각에서 ${RK_DEFER_MAX}초 밖입니다 — 후속 런은 사람의 재킥오프로 엽니다"
      elif [ -z "$lines" ] && [ -z "$waits" ]; then
        w=$(rk_carry_window)
        if [ -n "$w" ] && [ "$fle" -gt $((jnow + w)) ]; then
          defer="$(wait_epoch_iso $((fle - w)))"
        fi
      fi ;;
  esac

  rk_graph_compute
  remain=$(printf '%s' "$G_PLAN" | jq -r '[.steps[]? | select(type == "object") | .id] | join(",")' 2>/dev/null)

  rk_basis_write "$cfacts"
  printf 'cc-rekick v1\n'
  if [ -n "$lines" ]; then printf '판정\t금지\n'
  elif [ -n "$waits" ]; then printf '판정\t대기\n'
  elif [ -n "$defer" ]; then printf '판정\t미룸\n'
  else printf '판정\t허용\n'; fi
  printf '%s' "$lines"
  printf '%s' "$waits"
  printf '사실\t종료 토큰\t%s\n' "${etok:--}"
  printf '사실\t연쇄\t%s/%s\n' "${RK_CH_K:--}" "${RK_CH_CAP:--}"
  printf '사실\t진전\t%s\n' "${nprog:-0}"
  printf '사실\t열린 승인\t%s\n' "$RK_AP_N"
  printf '사실\t미답 중단\t%s\n' "$RK_HALT_N"
  printf '사실\t종료 절\t%s/%s\n' "$nmet" "$nclause"
  printf '사실\t남은 단계\t%s\n' "${remain:--}"
  if [ -n "$ccont" ] && [ -z "$cgave" ]; then
    printf '사실\t원인 해소\t%s/%s\n' "$nres" "$ncause"
    printf '%s' "$cfacts"
  else
    printf '사실\t원인 해소\t-\n'
  fi
  if [ -z "$lines" ] && [ -z "$waits" ] && [ -n "$defer" ]; then
    printf '사실\t재킥 하한\t%s\n' "$floor"
    printf '사실\t시작 하한\t%s\n' "$defer"
  fi
  exit 0
}

# ---------------------------------------------------------------------------
# stub-basis — the judge's cause lines into the new run's report stub.
# ---------------------------------------------------------------------------
rk_stub_basis() {
  local in="$RK_TMP/stub.basis" want="$RK_TMP/stub.want" now="$RK_TMP/stub.now" n have tmp
  { [ -f "$RK_BASIS" ] && cat -- "$RK_BASIS" > "$in"; } 2>/dev/null \
    || rk_usage "근거 파일을 읽을 수 없습니다: $RK_BASIS"
  if [ ! -s "$in" ]; then printf 'cc-rekick v1\n근거\t0\n'; exit 0; fi
  LC_ALL=C awk -F '\t' '
    NF != 6 || $1 != "사실" || $2 != "원인 해소 근거" || ($6 != "일치" && $6 != "사람 답") { bad = 1; exit }
    { printf "좌석 재킥오프 원인 근거: 기록=%s · 확인 명령=%s · 워크트리=%s · 결과=%s\n", $3, $4, $5, $6 }
    END { exit bad }' "$in" > "$want" \
    || rk_usage "근거 파일의 줄이 원인 해소 근거 줄의 형식이 아닙니다: $RK_BASIS"
  n=$(awk 'END { print NR }' "$want")

  [ -f "$RK_REPORT" ] && [ -r "$RK_REPORT" ] || rk_usage "리포트를 읽을 수 없습니다: $RK_REPORT"
  [ "$(LC_ALL=C grep -c '^좌석 재킥오프 근거: ' "$RK_REPORT")" = "1" ] \
    || rk_usage "리포트에 좌석 재킥오프 근거 줄이 정확히 하나 있지 않습니다: $RK_REPORT"
  ! LC_ALL=C grep -q '^- `' "$RK_REPORT" \
    || rk_usage "리포트에 이미 원장 행이 있습니다: $RK_REPORT"

  have=$(LC_ALL=C grep -c '^좌석 재킥오프 원인 근거: ' "$RK_REPORT")
  if [ "$have" != "0" ]; then
    LC_ALL=C awk -v n="$n" '
      index($0, "좌석 재킥오프 근거: ") == 1 { at = NR; next }
      at && NR <= at + n { print }' "$RK_REPORT" > "$now"
    { [ "$have" = "$n" ] && cmp -s "$want" "$now"; } \
      || rk_usage "리포트에 다른 좌석 재킥오프 원인 근거 줄이 이미 있습니다: $RK_REPORT"
    printf 'cc-rekick v1\n근거\t%s\n' "$n"
    exit 0
  fi

  # `cp -p` first, so the stub keeps its mode through the move.
  tmp=$(mktemp "$(dirname "$RK_REPORT")/.cc-rekick-stub.XXXXXX" 2>/dev/null) \
    || rk_usage "리포트 옆에 임시 파일을 만들지 못했습니다: $RK_REPORT"
  if cp -p "$RK_REPORT" "$tmp" 2>/dev/null \
     && LC_ALL=C awk '
          NR == FNR { add = add $0 "\n"; next }
          { print }
          index($0, "좌석 재킥오프 근거: ") == 1 { printf "%s", add }' "$want" "$RK_REPORT" 2>/dev/null > "$tmp" \
     && mv -f "$tmp" "$RK_REPORT" 2>/dev/null; then
    printf 'cc-rekick v1\n근거\t%s\n' "$n"
    exit 0
  fi
  rm -f "$tmp" 2>/dev/null
  rk_usage "리포트를 쓰지 못했습니다: $RK_REPORT"
}

# rk_judge_asked <key> — the seat's `--asked` file has a line with that key.
# The answer itself is not read: verify-subset reads it again — `7.8` and
# `7.7 자동채택` in the rows they cover, and the source record keys
# (`원천승인`, `원천중단`) in its `원천기록` check, which passes only
# 「원천에 두고 새 런 열기」, `진전 없음` there too, which passes only
# 「후속 런 열기」, `5c 점검 승인` there too, which passes only 「점검 다시 돌려
# 넘기기」, and the cause keys (`원인해소 …`) in its `원인해소` check, which
# passes only 「원인이 풀렸음 — 새 런 열기」.
rk_judge_asked() {
  [ -n "$RK_ASKED" ] || return 1
  awk -F '\t' -v k="$1" '$1 == k { f = 1 } END { exit !f }' "$RK_ASKED"
}

# rk_budget_token <token> — succeeds for an end token that a budget ran out on,
# the ones a new run handed the same values can meet again.
rk_budget_token() {
  case "$1" in
    마감|천장|무진전|사이클예산|연기마감|말단상한) return 0 ;;
  esac
  return 1
}

# ---------------------------------------------------------------------------
# verify
# ---------------------------------------------------------------------------
rk_verify() {
  local failed="" pm_sha pg_sha iv_sha="-" iv_line="" why
  rk_prev_paths
  printf 'cc-rekick v1\n'
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || {
    printf '검사\t다이제스트\t실패\t원천 매니페스트를 읽을 수 없습니다\n판정\t실패\t다이제스트\n'; exit 1; }
  rk_not_reviewer
  pm_sha=$(rk_sha "$MANIFEST")

  # (a) the two digests, re-derived.
  local tdig bdig td bd
  td=$(manifest_field '대상' '대상 맵 다이제스트'); bd=$(manifest_field '인가' '구속 다이제스트')
  tdig=$(canonical_targets | rk_sha_stdin); bdig=$(binding_set_bytes | rk_sha_stdin)
  if [ -z "$td" ] || [ "$td" != "$tdig" ]; then why="대상 맵 다이제스트가 대상 행과 다릅니다"
  elif [ -z "$bd" ]; then why="구속 다이제스트가 없습니다"
  elif [ "$bd" != "$bdig" ]; then why="구속 다이제스트가 얼린 집합과 다릅니다"
  else why=""; fi
  if [ -z "$why" ]; then printf '검사\t다이제스트\t통과\t-\n'
  else printf '검사\t다이제스트\t실패\t%s\n' "$why"; failed="${failed:+$failed, }다이제스트"; fi

  # (b) the interview record against its row.
  local irows nir ipath isha icopy
  irows=$(rk_interview_rows); nir=$(printf '%s' "$irows" | grep -c . || true)
  why=""
  if [ "${nir:-0}" -gt 1 ]; then why="인터뷰 행이 ${nir}개입니다"
  elif [ "${nir:-0}" = "1" ]; then
    ipath=$(manifest_row_fields "$irows" '인터뷰 기록' | head -n 1)
    isha=$(manifest_row_fields "$irows" 'sha256' | head -n 1)
    case "$ipath" in /*|*..*|'') why="인터뷰 행의 경로가 base 기준 경로가 아닙니다: $ipath" ;; esac
    if [ -z "$why" ]; then
      if icopy=$(rk_copy "$RK_BASE/$ipath" prev.interview.md); then
        iv_sha=$(rk_sha "$icopy")
        [ "$iv_sha" = "$isha" ] || why="인터뷰 기록의 sha256 이 행과 다릅니다"
      else
        why="인터뷰 행은 있는데 기록 파일이 없습니다: $ipath"
      fi
    fi
  else
    if [ -e "$RK_BASE/docs/pipeline-run/$RK_PREV.interview.md" ]; then
      why="인터뷰 기록 파일은 있는데 매니페스트에 인터뷰 행이 없습니다"
    else
      # Neither a row nor a file: when the remaining plan still reads the
      # record, the nearest ancestor holding one is found through the chain.
      rk_graph_compute
      rk_iv_resolve "$G_IV_KEEP"
      if [ -n "$RK_IV_WHY" ]; then why=$RK_IV_WHY
      elif [ "$RK_IV_DEPTH" -ge 1 ]; then iv_sha=$RK_IV_SHA; iv_line="계보${TAB}인터뷰${TAB}${RK_IV_FROM}${TAB}${RK_IV_DEPTH}"
      fi
    fi
  fi
  if [ -z "$why" ]; then printf '검사\t인터뷰\t통과\t-\n'
  else printf '검사\t인터뷰\t실패\t%s\n' "$why"; failed="${failed:+$failed, }인터뷰"; fi

  # (c) the authorization record, through the gate's own check.
  local gcopy tok
  if gcopy=$(rk_copy "$RK_PG" prev.grant.md); then
    pg_sha=$(rk_sha "$gcopy")
    tok=$(rk_gate grant "$MANIFEST" "$RK_PREV" "${RK_PRD:-$RK_TMP/no-run-dir}" "$RK_PL" "$gcopy" "$RK_TMP/grant.err")
    if [ "$tok" = "통과" ]; then printf '검사\t인가\t통과\t-\n'
    else
      why=$(sed -n 's/.*\[warn\] //p' "$RK_TMP/grant.err" 2>/dev/null | head -n 1)
      printf '검사\t인가\t실패\t%s\n' "${why:-게이트의 인가 검사가 통과하지 않았습니다 ($tok)}"
      failed="${failed:+$failed, }인가"
    fi
  else
    pg_sha="-"
    printf '검사\t인가\t실패\t원천 인가 기록이 없습니다\n'; failed="${failed:+$failed, }인가"
  fi

  # (d) the header's run id against the body's, and against the id asked for.
  local hr br
  hr=$(manifest_hdr_field 'run-id'); br=$(manifest_field '런 정체' '런 id')
  if [ -n "$hr" ] && [ "$hr" = "$br" ] && [ "$hr" = "$RK_PREV" ]; then printf '검사\t머리\t통과\t-\n'
  else printf '검사\t머리\t실패\t머리 run-id=%s · 본문 런 id=%s · 요청 %s\n' "$hr" "$br" "$RK_PREV"; failed="${failed:+$failed, }머리"; fi

  printf '해시\t매니페스트\t%s\n해시\t인가 기록\t%s\n해시\t인터뷰\t%s\n' "$pm_sha" "$pg_sha" "$iv_sha"
  [ -z "$iv_line" ] || printf '%s\n' "$iv_line"

  # A base binding whose document moved is a question, not a failure — unless
  # only this run's own lineage moved it, and the render then rebinds it.
  local bdrow bdoc bsha bnow
  bdrow=$(manifest_base_design_rows | head -n 1)
  if [ -n "$bdrow" ]; then
    bdoc=$(manifest_row_fields "$bdrow" '문서' | head -n 1)
    bsha=$(manifest_row_fields "$bdrow" 'sha256' | head -n 1)
    bnow=$(rk_sha "$RK_BASE/$bdoc"); [ -n "$bnow" ] || bnow="-"
    printf '베이스설계\t%s\t%s\t%s\n' "$bdoc" "$bsha" "$bnow"
    [ "$bnow" = "$bsha" ] || rk_upper_lineage_holds \
      || printf '질문\t베이스설계\t%s\t%s\t%s\n' "$bdoc" "$bsha" "$bnow"
  fi

  # An auto-adoption row whose class the driver no longer accepts is neither
  # carried nor dropped: the manifest check would refuse it at freeze time, and
  # dropping it silently would narrow what the person answered. It is a question.
  local cls row
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    cls=$(manifest_row_fields "$row" '판단 부류' | head -n 1)
    if judgment_class_forbidden "$cls" || ! judgment_class_ok "$cls"; then
      printf '질문\t자동채택\t%s\n' "$row"
    fi
  done <<EOF
$(manifest_autoadopt_rows_anywhere)
EOF

  # The values the one screen shows, so the kickoff never reads them itself.
  local ncl
  ncl=$(manifest_clause_rows_raw | grep -c . || true)
  printf '값\t의도\t%s\n' "$(rk_intent | awk 'NF { print; exit }')"
  printf '값\t킥오프 일시\t%s\n' "$(manifest_field '런 정체' '킥오프 일시')"
  printf '값\t종료 지점\t%s\n' "$(manifest_field '인가' '종료 지점')"
  printf '값\t종료 절 수\t%s\n' "${ncl:-0}"
  printf '값\t벽시계 마감\t%s\n' "$(manifest_field '인가' '벽시계 마감')"
  printf '값\t미선언 상황 처분\t%s\n' "$(manifest_field '인가' '미선언 상황 처분')"
  local rkdc
  rkdc=$(manifest_field '인가' '결정 수거 확정')
  printf '값\t결정 수거 확정\t%s\n' "${rkdc:-수동}"
  printf '값\t시각 정합 마커\t%s\n' "$(manifest_field '인가' '시각 정합 마커')"
  printf '값\t설계 문서\t%s\n' "$(manifest_field '요소' '설계 문서')"
  while IFS= read -r row; do
    [ -n "$row" ] && printf '대상\t%s\n' "$row"
  done <<EOF
$(manifest_targets)
EOF
  while IFS= read -r row; do
    [ -n "$row" ] && printf '로스터\t%s\n' "$row"
  done <<EOF
$(manifest_design_roster_rows_anywhere)
EOF

  if [ -z "$failed" ]; then printf '판정\t통과\n'; exit 0; fi
  printf '판정\t실패\t%s\n' "$failed"
  exit 1
}

# ---------------------------------------------------------------------------
# graph — which steps the ledger proves finished, and the plan without them.
# Sets G_PLAN (compact JSON), G_REMOVED, G_SKIPS, G_DESIGN_OUT, G_DOC_SHA,
# G_DESIGN_PLANNED, G_DOC_NOW, G_IV_KEEP, G_DESIGN_NOTE, G_AUDIT_NOTE, G_SCOPE.
# Reads the current MANIFEST (a copy).
# G_DESIGN_OUT says the graph took the design step out, and drives what the
# remaining plan says of the design (`design_required`, the design roster, the
# document's whole sha256). The other three answer other questions:
#   G_DESIGN_PLANNED — 1 when the remaining plan still runs a design step;
#   G_DOC_NOW        — the design document's sha256 measured here, `-` when
#                      there is no document, whether or not a design step is;
#   G_IV_KEEP        — 1 when the remaining plan holds a `design` or `visual`
#                      step, the stages that read the interview record.
# ---------------------------------------------------------------------------
rk_graph_compute() {
  local plan doc docf docsha did aid lastn hashrow hsha frozen
  plan=$(manifest_plan_json)
  G_SCOPE=$(manifest_design_scope)
  if manifest_split_run; then G_SPLIT=true; else G_SPLIT=false; fi
  G_REMOVED=""; G_SKIPS=""; G_DESIGN_OUT=0; G_DOC_SHA="-"
  G_DESIGN_PLANNED=0; G_DOC_NOW="-"; G_IV_KEEP=0
  G_DESIGN_NOTE="없음${TAB}계획에 설계 단계가 없습니다"; G_AUDIT_NOTE="없음${TAB}계획에 감사 단계가 없습니다"
  doc=$(manifest_field '요소' '설계 문서')
  case "$doc" in ''|'(없음)') docf="" ;; *) docf=$(rk_doc_path "$doc") ;; esac
  docsha=""; [ -n "$docf" ] && docsha=$(rk_sha "$docf")
  [ -n "$docsha" ] && G_DOC_NOW=$docsha
  did=$(printf '%s' "$plan" | jq -r '[.steps[]? | select(type == "object" and .skill == "design") | .id // empty] | if length == 1 then .[0] else empty end' 2>/dev/null)
  aid=$(printf '%s' "$plan" | jq -r '[.steps[]? | select(type == "object" and .skill == "design-audit") | .id // empty] | if length == 1 then .[0] else empty end' 2>/dev/null)

  if [ "$G_SPLIT" = true ]; then
    local keepword='base 범위'
    [ "$G_SCOPE" = "base" ] || keepword='티켓 배달'
    [ -z "$did" ] || G_DESIGN_NOTE="남음${TAB}${keepword} 런의 그래프는 빼지 않습니다"
    [ -z "$aid" ] || G_AUDIT_NOTE="남음${TAB}${keepword} 런의 그래프는 빼지 않습니다"
    G_PLAN=$(printf '%s' "$plan" | jq -c . 2>/dev/null)
    rk_graph_derived "$did"
    return 0
  fi

  # The design: the frozen line, exactly once.
  if [ -n "$did" ]; then
    if [ -n "$docf" ] && [ -f "$docf" ]; then
      frozen=$(grep -cxF '**상태**: 동결됨' "$docf" 2>/dev/null || true)
    else
      frozen=0
    fi
    if [ "${frozen:-0}" = "1" ]; then
      G_REMOVED="$did"; G_DESIGN_OUT=1; G_DOC_SHA="$docsha"
      G_DESIGN_NOTE="뺌${TAB}설계 문서에 **상태**: 동결됨 줄이 정확히 하나입니다"
      G_SKIPS="${G_SKIPS}${did}${TAB}design${TAB}설계 문서 $doc 에 **상태**: 동결됨 줄이 정확히 하나입니다
"
    else
      G_DESIGN_NOTE="남음${TAB}설계 문서에 동결 줄이 정확히 하나가 아닙니다 (${frozen:-0}개)"
    fi
  fi

  # The audit: a normal completion of that step, and the latest document hash
  # recorded before the last such completion equal to the document now. That
  # last completion must have concluded — one that asked for its skeletal
  # re-convergence (`재수렴 요청=예`), or one a re-convergence on the key came
  # after, leaves the step in, as the gate reads it before it plans segments.
  # An audit row that ended another way after it changes nothing. This file
  # does not source the gate, so the conditions are spelled here. Only
  # after the design is out — an audit of a design that runs again proves
  # nothing about the document that design will write.
  if [ -n "$aid" ]; then
    if [ -n "$did" ] && [ "$G_DESIGN_OUT" != "1" ]; then
      G_AUDIT_NOTE="남음${TAB}설계 단계가 남아 감사도 다시 돕니다"
    elif [ -z "$docsha" ]; then
      G_AUDIT_NOTE="남음${TAB}설계 문서를 읽을 수 없습니다"
    else
      lastn=$(awk -v aid="$aid" '
        function fld(line, name,   n, i, a, s, v) {
          n = split(line, a, /\|/); v = ""
          for (i = 2; i <= n; i++) {
            s = a[i]; sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s)
            if (index(s, name "=") == 1) { v = substr(s, length(name) + 2) }
          }
          return v
        }
        /^- `stage-result`/ && fld($0, "스테이지") == aid && fld($0, "관측") != "스폰 전 대기 중" {
          k = fld($0, "종류")
          if (k == "reconverge") last = "-"
          if (k == "audit" && fld($0, "종단 부류") == "정상 완료") {
            seen = 1
            last = (fld($0, "재수렴 요청") != "예") ? NR : "-"
          }
        }
        END { if (seen) print last }' "$RK_PL" 2>/dev/null)
      if [ "$lastn" = "-" ]; then
        G_AUDIT_NOTE="남음${TAB}감사 단계 $aid 의 마지막 행이 결론 난 감사가 아닙니다 (재수렴 요청 또는 그 뒤 재수렴)"
      elif [ -z "$lastn" ]; then
        G_AUDIT_NOTE="남음${TAB}감사 단계 $aid 의 정상 완료 행이 없습니다"
      else
        hashrow=$(awk -v aid="$aid 이후" -v lim="$lastn" '
          function fld(line, name,   n, i, a, s, v) {
            n = split(line, a, /\|/); v = ""
            for (i = 2; i <= n; i++) {
              s = a[i]; sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s)
              if (index(s, name "=") == 1) { v = substr(s, length(name) + 2) }
            }
            return v
          }
          NR >= lim { exit }
          /^- `문서 해시`/ && fld($0, "스테이지") == aid { h = fld($0, "sha256") }
          END { print h }' "$RK_PL" 2>/dev/null)
        hsha=$hashrow
        if [ -n "$hsha" ] && [ "$hsha" = "$docsha" ]; then
          G_REMOVED="${G_REMOVED:+$G_REMOVED }$aid"
          G_AUDIT_NOTE="뺌${TAB}감사 정상 완료 앞의 문서 해시가 지금 문서와 같습니다"
          G_SKIPS="${G_SKIPS}${aid}${TAB}design-audit${TAB}정상 완료 앞의 문서 해시 ${hsha%"${hsha#????????????}"} 가 지금 문서와 같습니다
"
        else
          G_AUDIT_NOTE="남음${TAB}감사가 본 문서 해시와 지금 문서 해시가 다릅니다"
        fi
      fi
    fi
  fi

  G_PLAN=$(printf '%s' "$plan" | jq -c --arg rm "$G_REMOVED" --arg dout "$G_DESIGN_OUT" '
    ($rm | split(" ") | map(select(. != ""))) as $r
    | if ($r | length) == 0 then . else
        .steps = [ .steps[]?
                   | select(((type == "object") and ((.id // "") as $i | ([$r[] | select(. == $i)] | length) > 0)) | not)
                   | if type == "object" then .depends_on = ([(.depends_on // [])[] | select(. as $d | ([$r[] | select(. == $d)] | length) == 0)]) else . end ]
        | (if (.steps | length) > 0 then .entry_skill = (.steps[0] | if type == "object" then .skill else . end) else . end)
        | (if $dout == "1" then .design_required = false else . end)
      end' 2>/dev/null)
  rk_graph_derived "$did"
}

# rk_graph_derived <design step id> — G_DESIGN_PLANNED and G_IV_KEEP from the
# pruned G_PLAN and G_DESIGN_OUT, for both returns of rk_graph_compute.
rk_graph_derived() {
  local n
  if [ -n "$1" ] && [ "$G_DESIGN_OUT" != "1" ]; then G_DESIGN_PLANNED=1; else G_DESIGN_PLANNED=0; fi
  n=$(printf '%s' "$G_PLAN" | jq -r '[.steps[]? | select(type == "object" and (.skill == "design" or .skill == "visual"))] | length' 2>/dev/null)
  if [ "${n:-0}" -ge 1 ] 2>/dev/null; then G_IV_KEEP=1; else G_IV_KEEP=0; fi
}

# rk_plan_shape <json> <split run: true|false> — the step-graph shape the
# kickoff checks before it writes: ids present and unique, every dependency names
# a step that is there, at most one design step, and a `split` step only in a run
# that ends at the split.
rk_plan_shape() {
  printf '%s' "$1" | jq -e --argjson split_run "$2" '
    [.steps[]? | select(type == "object")] as $s
    | ([$s[].id // ""] | map(select(. == "")) | length) == 0
    and ([$s[].id] | unique | length) == ($s | length)
    and ([$s[] | (.depends_on // [])[]] - [$s[].id] | length) == 0
    and ([$s[] | select(.skill == "design")] | length) <= 1
    and ($split_run or ([$s[] | select(.skill == "split")] | length) == 0)
  ' >/dev/null 2>&1
}

rk_added_targets() {
  # The ledger's `대상 추가` rows, one per alias, as the fields a question needs.
  local row al rows
  rows=$(grep -F -- '- `대상 추가`' "$RK_PL" 2>/dev/null | awk '!seen[$0]++')
  while IFS= read -r row; do
    case "$row" in '- `대상 추가`'*) ;; *) continue ;; esac
    al=$(manifest_row_fields "$row" '별칭' | head -n 1)
    [ -n "$al" ] || continue
    printf '대상추가\t%s\t%s\t%s\t%s\t%s\n' "$al" \
      "$(manifest_row_fields "$row" '원격 슬러그' | head -n 1)" \
      "$(manifest_row_fields "$row" '메인 워크트리' | head -n 1)" \
      "$(manifest_row_fields "$row" '공통 git 디렉터리' | head -n 1)" \
      "$(manifest_row_fields "$row" '베이스 브랜치' | head -n 1)"
  done <<EOF
$rows
EOF
}

rk_graph() {
  rk_prev_paths
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || rk_fail "원천 매니페스트를 읽을 수 없습니다: $RK_PM"
  rk_not_reviewer
  if [ -n "$RK_XSHA" ] && [ "$(rk_sha "$MANIFEST")" != "$RK_XSHA" ]; then
    rk_fail "원천 매니페스트가 검증한 해시와 다릅니다 — 검증 뒤에 바뀐 파일은 이어받지 않습니다"
  fi
  rk_graph_compute
  [ -n "$G_PLAN" ] || rk_fail "원천 매니페스트의 실행 계획을 읽지 못했습니다"
  local line id sk deps why shape_ok=1
  {
    printf 'cc-rekick v1\n'
    printf '범위\t%s\n' "$G_SCOPE"
    printf '설계\t%s\n감사\t%s\n' "$G_DESIGN_NOTE" "$G_AUDIT_NOTE"
    printf '%s' "$G_SKIPS" | while IFS= read -r line; do [ -n "$line" ] && printf '건너뜀\t%s\n' "$line"; done
    printf '%s' "$G_PLAN" | jq -r '.steps[]? | select(type == "object") | "남음\t\(.id)\t\(.skill)\t\(if ((.depends_on // []) | length) == 0 then "-" else ((.depends_on // []) | join(",")) end)"' 2>/dev/null
    printf '계획\t%s\n' "$G_PLAN"
    printf '문서해시\t%s\n' "$G_DOC_SHA"
    rk_added_targets
  } > "$RK_TMP/graph.out"

  why=""
  rk_plan_shape "$G_PLAN" "$G_SPLIT" || why="빼고 난 그래프가 모양 검사를 통과하지 않습니다"
  if [ -z "$why" ] && [ -n "$G_REMOVED" ]; then
    # The manifest the removal would freeze, with this run's own identity, put
    # through the driver's own manifest check.
    RK_GRAPH_JUDGE=1 rk_render "$RK_TMP/graph-draft.md" "$RK_PREV" \
      "$(manifest_field '런 정체' '킥오프 일시')" "$(manifest_field '인가' '벽시계 마감')" \
      "$(manifest_field '런 정체' '사용자 확인 문면')" "$(manifest_field '실행 계획' '승인 문면')" \
      "$(rk_sha "$MANIFEST")" "-" \
      || why="빼고 난 매니페스트를 그리지 못했습니다"
    if [ -z "$why" ]; then rk_check_manifest "$RK_TMP/graph-draft.md" || why="빼고 난 매니페스트가 매니페스트 검사를 통과하지 않습니다"; fi
  fi
  if [ -z "$why" ] && [ -n "$RK_ACCEPTED" ]; then why="받아들인 대상 추가가 있습니다 ($RK_ACCEPTED)"; fi
  cat "$RK_TMP/graph.out"
  if [ -z "$why" ]; then printf '그래프\t순수\n'; else printf '그래프\t바뀜\t%s\n' "$why"; fi
  exit 0
}

# rk_check_manifest <file> — the driver's `check_manifest`, in a subshell, from
# the worktree the manifest names as its origin.
rk_check_manifest() {
  local m="$1" ow
  ow=$(MANIFEST="$m" manifest_hdr_field 'origin-worktree')
  ( [ -n "$ow" ] && cd "$ow" 2>/dev/null; MANIFEST="$m"; check_manifest ) >/dev/null 2>"$RK_TMP/check.err"
}

# ---------------------------------------------------------------------------
# Plugin rows. A previous `플러그인 허용` row is carried byte for byte unless its
# key is now in the seed or judged not installed; a row whose key cannot be
# judged, because an account file did not read, is carried too. The judgment
# reads the account directories of this call, so `verify-subset` derives it
# again instead of taking the render's.
# ---------------------------------------------------------------------------
rk_pa_key() { manifest_row_fields "$1" '플러그인' | head -n 1; }

# rk_pa_judge — reads the seed and the account set once, for rk_pa_state.
rk_pa_judge() {
  RK_PA_SEEDK=$(pi_seed_keys "$RK_PI_SEED")
  RK_PA_USERK=$(pi_kickoff_user_keys)
  RK_PA_FAIL=$(pi_kickoff_read_fail)
}
# rk_pa_state <key> — `시드`, `켬`, `미설치` or `판정 불가<TAB><경로>`.
rk_pa_state() { pi_judge "$RK_PA_SEEDK" "$RK_PA_USERK" "$RK_PA_FAIL" "$1"; }

# rk_plugin_carry — over the current MANIFEST's rows: RK_PA_KEPT the rows that
# carry, RK_PA_DROP the keys whose rows do not, and RK_PA_UNSURE one
# `<키><TAB><경로>` per row carried because its key cannot be judged; each
# newline-separated.
rk_plugin_carry() {
  local r k st
  RK_PA_KEPT=''; RK_PA_DROP=''; RK_PA_UNSURE=''
  rk_pa_judge
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    k=$(rk_pa_key "$r"); st=$(rk_pa_state "$k")
    case "$st" in
      시드|미설치) RK_PA_DROP="$RK_PA_DROP$k
" ;;
      *)
        RK_PA_KEPT="$RK_PA_KEPT$r
"
        case "$st" in '판정 불가'*) RK_PA_UNSURE="$RK_PA_UNSURE$k$TAB${st#*"$TAB"}
" ;; esac ;;
    esac
  done <<EOF
$(manifest_plugin_allow_rows)
EOF
}

# rk_plugin_rows <out> — the `플러그인 허용` rows of `--rows`, written to <out>
# in order; each one is a row a person confirmed at 5o for a blank `--carry`
# showed. Prints the first refusal and returns 1 for a row of another shape, a
# row under `--auto` (the seat confirms nothing), and a key given twice or
# already carried. Reads RK_PA_KEPT.
rk_plugin_rows() {
  local out="$1" r k seen=''
  : > "$out"
  [ -n "$RK_ROWS" ] || return 0
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    [ "$RK_AUTO" != "1" ] || { printf '%s' "--auto 의 --rows 에 플러그인 허용 행이 있습니다 — 좌석은 기본값을 확정하지 않습니다: $r"; return 1; }
    printf '%s\n' "$r" | grep -qE '^- `플러그인 허용` \| 플러그인=[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+ \| 사유=[^|]*[^ |]$' \
      || { printf '%s' "--rows 의 플러그인 허용 행 형식이 어긋났습니다: $r"; return 1; }
    k=$(rk_pa_key "$r")
    case "$k" in *@inline|*@builtin) printf '%s' "--rows 의 플러그인 허용 행이 $k 를 켭니다 — @inline·@builtin 키는 허용 행으로 다루지 않습니다"; return 1 ;; esac
    case "$seen" in *" $k "*) printf '%s' "--rows 에 플러그인 $k 의 행이 둘 이상입니다"; return 1 ;; esac
    seen="$seen $k "
    printf '%s' "$RK_PA_KEPT" | while IFS= read -r kr; do [ -n "$kr" ] && rk_pa_key "$kr" && printf '\n'; done \
      | grep -qxF -- "$k" && { printf '%s' "--rows 의 플러그인 $k 는 앞선 런에서 이어 쓰는 행이 이미 있습니다"; return 1; }
    printf '%s\n' "$r" >> "$out"
  done <<EOF
$(grep -E '^- `플러그인 허용`' "$RK_ROWS" 2>/dev/null || true)
EOF
  return 0
}

# ---------------------------------------------------------------------------
# Account rows. Every previous `계정 이전 허용` row is carried in place, byte
# for byte, and nothing is judged again: an account the lane inventory no
# longer enables shows at launch as `인벤토리 밖` on the `후보=` field.
# ---------------------------------------------------------------------------
rk_fa_key() { manifest_row_fields "$1" '계정' | head -n 1; }

# rk_failover_rows <out> — the `계정 이전 허용` rows of `--rows`, written to
# <out> in order; each one is a row a person confirmed at 5o for a blank
# `--carry` showed. Prints the first refusal and returns 1 for a row of
# another shape, a row under `--auto` (the seat confirms nothing), and an
# account given twice or already carried.
rk_failover_rows() {
  local out="$1" r k seen='' carried
  : > "$out"
  [ -n "$RK_ROWS" ] || return 0
  carried=$(manifest_failover_allow_rows | while IFS= read -r kr; do [ -n "$kr" ] && rk_fa_key "$kr" && printf '\n'; done)
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    [ "$RK_AUTO" != "1" ] || { printf '%s' "--auto 의 --rows 에 계정 이전 허용 행이 있습니다 — 좌석은 기본값을 확정하지 않습니다: $r"; return 1; }
    printf '%s\n' "$r" | grep -qE '^- `계정 이전 허용` \| 계정=[a-z0-9-]+ \| 사유=[^|]*[^ |]$' \
      || { printf '%s' "--rows 의 계정 이전 허용 행 형식이 어긋났습니다: $r"; return 1; }
    k=$(rk_fa_key "$r")
    case "$seen" in *" $k "*) printf '%s' "--rows 에 계정 $k 의 행이 둘 이상입니다"; return 1 ;; esac
    seen="$seen $k "
    printf '%s\n' "$carried" | grep -qxF -- "$k" \
      && { printf '%s' "--rows 의 계정 $k 는 앞선 런에서 이어 쓰는 행이 이미 있습니다"; return 1; }
    printf '%s\n' "$r" >> "$out"
  done <<EOF
$(grep -E '^- `계정 이전 허용`' "$RK_ROWS" 2>/dev/null || true)
EOF
  return 0
}

# rk_apply_scopes — the scopes the apply probe and its mapping are judged over
# in the current MANIFEST, one per line: `런` in the one-line form, and in the
# per-target form the alias of every target that deploys or has a probe line.
rk_apply_scopes() {
  local al
  if [ "$(apply_manifest_form)" = "한줄" ]; then printf '런\n'; return 0; fi
  while IFS= read -r al; do
    [ -n "$al" ] || continue
    if apply_is_deploy_alias "$al" || apply_manifest_value "$al" '적용 프로브' >/dev/null; then printf '%s\n' "$al"; fi
  done <<EOF
$(target_aliases)
EOF
}

# rk_scope_alias <scope> — the alias an apply reader takes for a scope: none
# for `런`.
rk_scope_alias() { [ "$1" = "런" ] || printf '%s' "$1"; }

# rk_set_of <sets.tsv> <scope> <key> — the value a `--set` entry gives there,
# one line per entry, or nothing.
rk_set_of() {
  [ -r "$1" ] || return 0
  RSO_S="$2" RSO_K="$3" awk -F '\t' '$1 == ENVIRON["RSO_S"] && $5 == ENVIRON["RSO_K"] { print $4 }' "$1"
}

# rk_check_need <draft> <sets.tsv> — status 0 when the draft's pipeline apply
# still lacks a row of the check 5c ran again, printing in the per-target form
# which deploying targets lack one. Status 1 when nothing is lacking.
rk_check_need() {
  local MANIFEST="$1" al rows row have="" miss="" deploys
  [ "$(manifest_field '요소' '적용 주체')" = "파이프라인" ] || return 1
  rows=$(rk_set_of "$2" 런 apply-check)
  if [ "$(apply_manifest_form)" != "대상별" ]; then [ -z "$rows" ]; return; fi
  deploys=$(apply_deploy_aliases) || { printf ' — 설계 문서의 구현 슬라이싱 선언을 읽을 수 없어 절단점이 배포인 대상을 셀 수 없습니다'; return 0; }
  have=$(while IFS= read -r row; do
    [ -z "$row" ] || printf '%s\n' "$(manifest_row_fields "$row" '대상' 1)"
  done <<EOF
$rows
EOF
)
  while IFS= read -r al; do
    [ -n "$al" ] || continue
    vs_in "$al" "$have" || miss="${miss:+$miss, }$al"
  done <<EOF
$deploys
EOF
  if [ -n "$miss" ]; then printf ' — 행이 없는 대상: %s' "$miss"; return 0; fi
  [ -z "$rows" ]
}

# ---------------------------------------------------------------------------
# The draft. rk_render <out> <new id> <kickoff at> <deadline> <confirmation>
# <approval> <previous manifest sha256> <previous grant sha256> — reads the
# current MANIFEST (the previous run's copy) and the G_* graph values, and the
# RK_TARGETS / RK_ROWS / RK_RULES / RK_BIND / RK_VISUAL options. The two
# digests are derived last, by the driver's own serializers, over the draft.
# ---------------------------------------------------------------------------
rk_render() {
  local out="$1" newid="$2" kat="$3" dl="$4" confirm="$5" approval="$6" pmsha="$7" pgsha="$8"
  local trows maxcut planf="" prov tdig bdig
  if [ -n "$RK_TARGETS" ]; then trows=$(grep -E '^- `target`' "$RK_TARGETS" 2>/dev/null || true); else trows=$(manifest_targets); fi
  maxcut=$(rk_cut_max "$trows")
  [ -n "$maxcut" ] || maxcut=$(manifest_field '인가' '런 최대 절단점')
  if [ -n "$G_REMOVED" ]; then
    planf="$RK_TMP/plan.json"
    printf '%s' "$G_PLAN" | jq . > "$planf" 2>/dev/null || return 1
  fi
  prov="- \`사전 인가\` | 이어받은 런=$RK_PREV | 매니페스트 sha256=$pmsha | 인가 기록 sha256=$pgsha${RK_PROV_SEAT:-}"
  printf '%s' "$trows" > "$RK_TMP/targets.rows"
  # Whenever `--rows` is given, its shape and auto-adoption rows replace the
  # previous ones, none included: the file is the whole set the person kept.
  if [ -n "$RK_ROWS" ]; then
    grep -E '^- `(사전 인가` \| 형태=|자동 채택`|라벨 인정`)' "$RK_ROWS" > "$RK_TMP/shape.rows" 2>/dev/null || : > "$RK_TMP/shape.rows"
  fi
  rk_plugin_carry
  printf '%s' "$RK_PA_DROP" > "$RK_TMP/plugin.drop"
  RK_RENDER_WHY=$(rk_plugin_rows "$RK_TMP/plugin.rows") || return 1
  RK_RENDER_WHY=$(rk_failover_rows "$RK_TMP/failover.rows") || return 1
  printf '%s' "$RK_RULES" > "$RK_TMP/rules.kv"
  [ -f "$RK_TMP/sets.tsv" ] || : > "$RK_TMP/sets.tsv"
  # The disposition given in 5x to a carried `종료 절` row that has none:
  # `<id><TAB><appended fields>`, one line per such row. On the seat's link
  # render-manifest has already held every 5x answer to `사람이 확인` on a row
  # rk_seat_bare_clauses names, so the same mapping appends `근거 처분=사람 확인`.
  local crow csfx
  : > "$RK_TMP/clause.sfx"
  while IFS= read -r crow; do
    [ -n "$crow" ] || continue
    rk_clause_bare "$crow" || continue
    csfx=$(rk_clause_disposition_suffix "$(rk_clause_id "$crow")") \
      || { RK_RENDER_WHY="5x 답이 처분 선택지(사전 인가 행 추가 — <형태>[ · 변경 범위 <pathspec …>]·CI 결과 — <별칭> · <체크>·사람이 확인·런 안 사실·외부 조회·외부 쓰기 — <형태>·종단 뒤) 밖이거나 서로 맞지 않습니다:절 $(rk_clause_id "$crow")"; return 1; }
    [ -n "$csfx" ] || continue
    printf '%s\t%s\n' "$(rk_clause_id "$crow")" "$csfx" >> "$RK_TMP/clause.sfx"
  done <<EOF
$(manifest_clause_rows_raw)
EOF
  # Urgency. A previous `급한 런` row carries in place, byte for byte. A previous
  # run a person marked urgent mid-run (its run directory's marker says
  # `출처=사람`) and whose manifest holds no row gives the successor one row
  # with the source `이어받음`.
  local urgrow="" prd
  if [ -z "$(manifest_urgent_rows)" ]; then
    prd=$(rundir_of_run_id "$RK_PREV" 2>/dev/null) || prd=""
    if [ -n "$prd" ] && [ "$(run_urgent_source "$prd")" = "사람" ]; then
      urgrow="- \`급한 런\` | 출처=이어받음 | 사유=$RK_PREV 에 사람이 도중에 단 급함"
    fi
  fi
  # A mapping row that cannot be carried is dropped, and a confirmed mapping is
  # written as a new row bound to the probe the draft will carry: the confirmed
  # `apply-probe` when one is set, the previous value otherwise. In the
  # per-target form each alias is judged on its own, so one target's dropped
  # row leaves the others' rows where they are: `acdrop` is then the list of
  # those aliases.
  local acdrop="" acrow="" acv acprobe bindsha="$RK_BIND" probebt="" acform acsc acal
  if [ -z "$bindsha" ] && rk_upper_lineage_holds; then bindsha=$RK_UL_NOW; fi
  acform=$(apply_manifest_form)
  while IFS= read -r acsc; do
    [ -n "$acsc" ] || continue
    acal=$(rk_scope_alias "$acsc")
    if [ "$acform" = "한줄" ] && apply_probe_run_bound >/dev/null; then probebt=1; fi
    apply_code_row_reask "$acal" || continue
    if [ "$acform" = "한줄" ]; then acdrop=1; else acdrop="${acdrop:+$acdrop
}$acal"; fi
    acv=$(rk_set_of "$RK_TMP/sets.tsv" "$acsc" apply-probe-codes)
    [ -n "$acv" ] || continue
    acprobe=$(rk_set_of "$RK_TMP/sets.tsv" "$acsc" apply-probe)
    [ -n "$acprobe" ] || acprobe=$(apply_manifest_value "$acal" '적용 프로브')
    acrow="${acrow:+$acrow
}- \`적용 프로브 코드\` | ${acal:+대상=$acal | }불필요=${acv%%/*} | 필요=${acv#*/} | 프로브 sha256=$(apply_probe_sha "$(apply_unquote "$acprobe")")"
  done <<EOF
$(rk_apply_scopes)
EOF
  # THE APPLY CHECK ROW IS NOT CARRIED: its evidence was measured on the
  # previous run's base commit. The draft carries the row 5c's check gave on
  # the new base (`--set 런:apply-check`), or none. The graph's judgment copy
  # is not a new run's draft, so it keeps the source row; a source with none
  # and a pipeline-run apply gets a stand-in row the manifest check accepts —
  # the check reads only the row's form, and a missing row alone is no change
  # of the graph. The stand-in is one row of the first target in the one-line
  # form, and one row per deploying target in the per-target form.
  local ackrow="" ackkeep="" ackal
  ackrow=$(rk_set_of "$RK_TMP/sets.tsv" 런 apply-check)
  if [ "${RK_GRAPH_JUDGE:-}" = "1" ]; then
    ackkeep=1; ackrow=""
    if [ -z "$(manifest_apply_check_rows)" ] && [ "$(manifest_field '요소' '적용 주체')" = "파이프라인" ]; then
      while IFS= read -r ackal; do
        [ -n "$ackal" ] || continue
        ackrow="${ackrow:+$ackrow
}- \`적용 점검\` | 결과=통과 | 명령 sha256=$(apply_probe_sha "$(apply_unquote "$(apply_manifest_value "$ackal" '적용 지점')")") | 프로브 sha256=$(apply_probe_sha "$(apply_unquote "$(apply_manifest_value "$ackal" '적용 프로브')")") | 진입 sha256=0000000000000000000000000000000000000000000000000000000000000000 | 대상=$ackal | 기준 커밋=0000000000000000000000000000000000000000 | 미룸=0"
      done <<EOF
$(if [ "$acform" = "한줄" ]; then target_aliases | head -n 1; else apply_deploy_aliases; fi)
EOF
    fi
  fi
  R_ACKROW="$ackrow" R_ACKKEEP="$ackkeep" \
  R_ACFORM="$acform" R_ACDROP="$acdrop" R_ACROW="$acrow" R_PROBEBT="$probebt" \
  R_SETS="$RK_TMP/sets.tsv" R_NEWID="$newid" R_KAT="$kat" R_DL="$dl" R_CONFIRM="$confirm" R_APPROVAL="$approval" \
  R_MAXCUT="$maxcut" R_VISUAL="$RK_VISUAL" R_DOUT="$G_DESIGN_OUT" R_IVKEEP="$G_IV_KEEP" R_DOCSHA="$G_DOC_SHA" \
  R_PLANF="$planf" R_PROV="$prov" R_TFILE="$( [ -n "$RK_TARGETS" ] && printf '%s' "$RK_TMP/targets.rows")" \
  R_RFILE="$( [ -n "$RK_ROWS" ] && printf '%s' "$RK_TMP/shape.rows")" R_RULES="$RK_TMP/rules.kv" \
  R_PADROP="$RK_TMP/plugin.drop" R_PFILE="$( [ -s "$RK_TMP/plugin.rows" ] && printf '%s' "$RK_TMP/plugin.rows")" \
  R_FFILE="$( [ -s "$RK_TMP/failover.rows" ] && printf '%s' "$RK_TMP/failover.rows")" R_URGROW="$urgrow" \
  R_BIND="$bindsha" R_IVPATH="docs/pipeline-run/$newid.interview.md" R_ADOPT="${RK_ADOPT_ROWS:-}" R_IVANC="$RK_IVANC" \
  R_CLSFX="$RK_TMP/clause.sfx" \
  awk '
    function field(line,   p) { p = index(line, "**: "); return substr(line, 3, p - 3) }
    # The probe of one target is written in one pair of backticks.
    function setval(f, v) { return (index(f, "적용 프로브@") == 1) ? "`" v "`" : v }
    # Whether a mapping row is one 5c answers again: every row in the one-line
    # form, the rows of the listed aliases in the per-target form.
    function code_dropped(line,   n, c, i, v) {
      if (ENVIRON["R_ACFORM"] == "한줄") return ENVIRON["R_ACDROP"] == "1"
      n = split(line, c, /[ \t]*\|[ \t]*/); v = ""
      for (i = 2; i <= n; i++) if (index(c[i], "대상=") == 1) { v = substr(c[i], length("대상=") + 1); break }
      sub(/[ \t]+$/, "", v)
      return (v in acdrop)
    }
    # What a section must still carry is written when it closes, before the
    # blank lines that separate it from the next one.
    function close_sec(   key, a) {
      # A confirmed blank whose line the previous manifest did not carry at all.
      for (key in rset) {
        split(key, a, SUBSEP)
        if (("## " a[1]) == sec && !(key in rdone)) { print "**" a[2] "**: " setval(a[2], rset[key]); rdone[key] = 1 }
      }
      if (sec == "## 인가") {
        if (!rows_done && rfile != "") { while ((getline l < rfile) > 0) print l; close(rfile); rows_done = 1 }
        if (!adopt_done && ENVIRON["R_ADOPT"] != "") { while ((getline l < ENVIRON["R_ADOPT"]) > 0) print l; close(ENVIRON["R_ADOPT"]); adopt_done = 1 }
        if (!acrow_done && ENVIRON["R_ACROW"] != "") { print ENVIRON["R_ACROW"]; acrow_done = 1 }
        if (!ackrow_done && ENVIRON["R_ACKROW"] != "") { print ENVIRON["R_ACKROW"]; ackrow_done = 1 }
        if (!plugin_done && pfile != "") { while ((getline l < pfile) > 0) print l; close(pfile); plugin_done = 1 }
        if (!failover_done && ENVIRON["R_FFILE"] != "") { while ((getline l < ENVIRON["R_FFILE"]) > 0) print l; close(ENVIRON["R_FFILE"]); failover_done = 1 }
        if (!urgrow_done && ENVIRON["R_URGROW"] != "") { print ENVIRON["R_URGROW"]; urgrow_done = 1 }
        # An interview row found up the lineage, its path moved to the new run.
        if (!ivanc_done && ENVIRON["R_IVANC"] != "") {
          line = ENVIRON["R_IVANC"]; sub(/인터뷰 기록=[^|]*\|/, "인터뷰 기록=" ENVIRON["R_IVPATH"] " |", line); print line; ivanc_done = 1
        }
        if (!prov_done) { print ENVIRON["R_PROV"]; prov_done = 1 }
      }
      if (sec == "## 요소" && ENVIRON["R_DOUT"] == "1" && !docsha_done) {
        print "**설계 문서 전체 sha256**: " ENVIRON["R_DOCSHA"]; docsha_done = 1
      }
    }
    function flush_blank() { for (i = 1; i <= nblank; i++) print ""; nblank = 0 }
    # A target row with the confirmed blanks of its alias written in: an empty
    # field takes the value, an absent one is appended.
    function tapply(line,   al, key, a, pat, p) {
      if (!match(line, /별칭=[^ |]*/)) return line
      al = substr(line, RSTART + length("별칭="), RLENGTH - length("별칭="))
      for (key in tset) {
        split(key, a, SUBSEP)
        if (a[1] != al) continue
        pat = "| " a[2] "="
        if ((p = index(line, pat " |")) > 0) { line = substr(line, 1, p + length(pat) - 1) tset[key] substr(line, p + length(pat)) }
        else if (substr(line, length(line) - length(pat) + 1) == pat) { line = line tset[key] }
        else line = line " | " a[2] "=" tset[key]
      }
      return line
    }
    BEGIN {
      newid = ENVIRON["R_NEWID"]; tfile = ENVIRON["R_TFILE"]; rfile = ENVIRON["R_RFILE"]
      planf = ENVIRON["R_PLANF"]; pfile = ENVIRON["R_PFILE"]; hdr = 1
      while ((getline l < ENVIRON["R_PADROP"]) > 0) if (l != "") padrop[l] = 1
      close(ENVIRON["R_PADROP"])
      while ((getline l < ENVIRON["R_RULES"]) > 0) { p = index(l, "="); if (p) rule[substr(l, 1, p - 1)] = substr(l, p + 1) }
      close(ENVIRON["R_RULES"])
      while ((getline l < ENVIRON["R_SETS"]) > 0) {
        n = split(l, s, "\t"); if (n < 4) continue
        if (s[2] == "대상") tset[s[1], s[3]] = s[4]; else rset[s[2], s[3]] = s[4]
      }
      close(ENVIRON["R_SETS"])
      while ((getline l < ENVIRON["R_CLSFX"]) > 0) { p = index(l, "\t"); if (p) clsfx[substr(l, 1, p - 1)] = substr(l, p + 1) }
      close(ENVIRON["R_CLSFX"])
      n = split(ENVIRON["R_ACDROP"], s, "\n"); for (i = 1; i <= n; i++) if (s[i] != "") acdrop[s[i]] = 1
    }
    NR == 1 { print "# 파이프라인 런 매니페스트 — " newid; next }
    hdr {
      line = $0
      if (match(line, /run-id=[^;]*;/)) line = substr(line, 1, RSTART - 1) "run-id=" newid ";" substr(line, RSTART + RLENGTH)
      print line
      if (index($0, "-->")) hdr = 0
      next
    }
    fence {
      if (/^```/) { fence = 0; if (skipjson) { skipjson = 0 } ; print; next }
      if (!skipjson) print
      next
    }
    /^```/ {
      fence = 1
      if (sec == "## 실행 계획" && planf != "" && /^```json/) {
        print; while ((getline l < planf) > 0) print l; close(planf); skipjson = 1; next
      }
      print; next
    }
    /^## / { close_sec(); flush_blank(); sec = $0; print; next }
    /^$/ { nblank++; next }
    nblank > 0 { flush_blank() }
    /^- `사전 인가` \| 이어받은 런=/ { next }
    # The adoption rows of the previous run are never carried: an adoption row
    # of this run is one derived again at this call, written when the section
    # closes. The `강제 표면 승인` rows go with them and are written again under
    # the adoption rows they belong to, so a segment not adopted keeps none.
    /^- `세그먼트 입양`/ { next }
    /^- `머지 입양`/ { next }
    /^- `강제 표면 승인`/ { next }
    # The plugin rows of the previous run are carried in place, byte for byte,
    # except a row whose key is now in the seed or judged not installed.
    # Dropping a row only narrows the successor.
    /^- `플러그인 허용`/ {
      if (match($0, /플러그인=[^ |]*/) && (substr($0, RSTART + length("플러그인="), RLENGTH - length("플러그인=")) in padrop)) next
      print; next
    }
    # The account rows of the previous run are carried in place, byte for
    # byte, with nothing judged again.
    /^- `계정 이전 허용`/ { print; next }
    # The `급한 런` row of the previous run is carried in place, byte for byte.
    /^- `급한 런`/ { print; next }
    # A mapping row the pipeline cannot run on is not carried; 5c answers it
    # again and the confirmed row is written when the section closes.
    /^- `적용 프로브 코드`/ { if (code_dropped($0)) next; print; next }
    # The apply check row is never carried; the judgment copy keeps it.
    /^- `적용 점검`/ { if (ENVIRON["R_ACKKEEP"] == "1") print; next }
    # The interview row stays, its path moved to the new run, while the
    # remaining plan holds a design or a visual step — the stages that read it.
    /^- `사전 인가` \| 인터뷰 기록=/ {
      if (ENVIRON["R_IVKEEP"] != "1") next
      line = $0; sub(/인터뷰 기록=[^|]*\|/, "인터뷰 기록=" ENVIRON["R_IVPATH"] " |", line); print line; next
    }
    /^- `설계 로스터`/ { if (ENVIRON["R_DOUT"] == "1") next; print; next }
    # A `종료 절` row is carried byte for byte, with the fields of its 5x
    # answers appended when it had no disposition.
    /^- `종료 절`/ {
      if (match($0, /id=[^ |]*/) && (substr($0, RSTART + 3, RLENGTH - 3) in clsfx)) { print $0 clsfx[substr($0, RSTART + 3, RLENGTH - 3)]; next }
      print; next
    }
    /^- `(사전 인가` \| 형태=|자동 채택`|라벨 인정`)/ {
      if (rfile == "") { print; next }
      if (!rows_done) { while ((getline l < rfile) > 0) print l; close(rfile); rows_done = 1 }
      next
    }
    /^- `베이스 설계`/ {
      line = $0
      if (ENVIRON["R_BIND"] != "") sub(/sha256=[0-9a-f]+/, "sha256=" ENVIRON["R_BIND"], line)
      print line; next
    }
    /^- `target`/ {
      if (tfile == "") { print tapply($0); next }
      if (!targets_done) { while ((getline l < tfile) > 0) print tapply(l); close(tfile); targets_done = 1 }
      next
    }
    /^\*\*[^*]+\*\*: / {
      f = field($0)
      if (sec == "## 런 정체" && f == "킥오프 일시") { print "**킥오프 일시**: " ENVIRON["R_KAT"]; next }
      if (sec == "## 런 정체" && f == "런 id") { print "**런 id**: " newid; next }
      if (sec == "## 런 정체" && f == "사용자 확인 문면") { print "**사용자 확인 문면**: " ENVIRON["R_CONFIRM"]; next }
      if (sec == "## 대상" && f == "대상 맵 다이제스트") { print "**대상 맵 다이제스트**: @RK_TDIG@"; next }
      if (sec == "## 요소" && f == "설계 문서 전체 sha256" && ENVIRON["R_DOUT"] == "1") { print "**설계 문서 전체 sha256**: " ENVIRON["R_DOCSHA"]; docsha_done = 1; next }
      if (sec == "## 실행 계획" && f == "승인 문면") { print "**승인 문면**: " ENVIRON["R_APPROVAL"]; next }
      if (sec == "## 인가" && f == "구속 다이제스트") { print "**구속 다이제스트**: @RK_BDIG@"; next }
      if (sec == "## 인가" && f == "런 최대 절단점") { print "**런 최대 절단점**: " ENVIRON["R_MAXCUT"]; next }
      if (sec == "## 인가" && f == "벽시계 마감") { print "**벽시계 마감**: " ENVIRON["R_DL"]; next }
      if (sec == "## 인가" && f == "시각 정합 마커" && ENVIRON["R_VISUAL"] != "") { print "**시각 정합 마커**: " ENVIRON["R_VISUAL"]; next }
      if ((f in rule) && $0 ~ /\*\*: (켬|끔)$/) { print "**" f "**: " rule[f]; next }
      # A source probe bound to a run is overwritten by the confirmed probe, in
      # the backticked form the probe line already had.
      if (sec == "## 요소" && f == "적용 프로브" && ENVIRON["R_PROBEBT"] == "1" && (("요소", f) in rset)) {
        print "**" f "**: `" rset["요소", f] "`"; rdone["요소", f] = 1; next
      }
      if ((substr(sec, 4), f) in rset) { print "**" f "**: " setval(f, rset[substr(sec, 4), f]); rdone[substr(sec, 4), f] = 1; next }
      print; next
    }
    { print }
    END { close_sec(); flush_blank() }
  ' "$MANIFEST" > "$out.tmp" || return 1
  local saved="$MANIFEST"
  MANIFEST="$out.tmp"
  tdig=$(canonical_targets | rk_sha_stdin)
  bdig=$(binding_set_bytes | rk_sha_stdin)
  MANIFEST="$saved"
  sed -e "s/@RK_TDIG@/$tdig/" -e "s/@RK_BDIG@/$bdig/" "$out.tmp" > "$out" || return 1
  rm -f "$out.tmp"
}

# rk_confirm_text — the new `사용자 확인 문면`: this call's argument verbatim
# (`/cc-cmds:autopilot` when it was empty), then each answer this re-kickoff
# asked, then each `--set` entry as given, joined with ` / `. The 5o answer
# itself is 「이대로」, so the confirmed values are written beside it. Built from
# this call's own `--set` list, the text proves nothing about that list; it is
# what `verify-subset` compares a second, independent `--set` list with, and
# the `빈칸` rows are what that list is bound to.
rk_confirm_text() {
  local s k a e
  s=$(rk_trim "$RK_ARG"); [ -n "$s" ] || s='/cc-cmds:autopilot'
  if [ -n "$RK_ASKED" ]; then
    while IFS="$TAB" read -r k a || [ -n "$k" ]; do
      [ -n "$k" ] || continue
      s="$s / $a"
    done < "$RK_ASKED"
  fi
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    s="$s / $e"
  done <<EOF
$RK_SETS
EOF
  printf '%s' "$s"
}

# rk_seat_confirm_text <source id> — the seat link's `사용자 확인 문면`:
# `좌석 재킥오프 <source id>`, then each answer the seat asked, joined with
# ` / `, then each `--set` entry the same way. The seat's own words never
# stand where a person's approval would.
rk_seat_confirm_text() {
  local s="좌석 재킥오프 $1" k a e
  if [ -n "$RK_ASKED" ]; then
    while IFS="$TAB" read -r k a || [ -n "$k" ]; do
      [ -n "$k" ] || continue
      s="$s / $a"
    done < "$RK_ASKED"
  fi
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    s="$s / $e"
  done <<EOF
$RK_SETS
EOF
  printf '%s' "$s"
}

rk_asked_answer() {
  # rk_asked_answer <key> — the answer recorded for that key, the last one.
  [ -n "$RK_ASKED" ] || return 0
  awk -F '\t' -v k="$1" '$1 == k { a = substr($0, length($1) + 2) } END { if (a != "") print a }' "$RK_ASKED"
}

# rk_clause_bare <종료 절 row> — exit 0 when the row carries no disposition
# field (`근거 실행`, `근거 시점`, `근거 처분`). Fields only: the wording a
# post-run text reading would count is not looked at here, because a 5x answer
# is what the person gave for the row as it stands.
rk_clause_bare() {
  case "$1" in *"| 근거 실행="*|*"| 근거 시점="*|*"| 근거 처분="*) return 1 ;; esac
  return 0
}

# rk_clause_answer_label <답> — a `5x` answer with the kickoff's trailing
# ` ← 기본값` mark taken off, so the shape the default option names reads as the
# shape the person picked. Check 7's `a5x` read takes the mark off the same way.
rk_clause_answer_label() {
  local m=' ← 기본값'
  printf '%s' "${1%"$m"}"
}

# rk_clause_disposition_suffix <절 id> — the fields the `5x <절 id>` answers
# append to a carried `종료 절` row, in the order the answers were recorded:
# 「사전 인가 행 추가 — <형태>」 → ` | 근거 실행=<형태>`, 「사람이 확인」 →
# ` | 근거 처분=사람 확인`, 「런 안 사실」 → ` | 근거 처분=런 안 사실`, 「종단 뒤」
# → ` | 근거 시점=종단 뒤`, 「사전 인가 행 추가 — <형태> · 변경 범위 <pathspec …>」 →
# ` | 근거 실행=<형태> | 변경 범위=<pathspec …>`, 「CI 결과 — <별칭> · <체크>」 →
# ` | 근거 처분=CI 결과 | 근거 대상=<별칭> | 근거 체크=<체크>`, 「외부 조회」 →
# ` | 근거 처분=외부 조회`, and 「외부 쓰기 — <형태>」 → ` | 근거 처분=외부 쓰기` (the
# shape is a `사전 인가` row's `형태`, carried by the draft check below, not a
# field of the clause row). Nothing when there is no such answer. Exit 1 on an
# answer outside those eight, so a draft built on it
# is refused, not guessed at. Render and verify-subset both build the row
# through this one function.
#
# A clause bound to several checks has one 「CI 결과」 line per check: the lines
# after the first add their `근거 체크` alone, the same check once, and one that
# names another alias is refused. The alias ends at the first ` · `; any later
# ` · ` or ` — ` is part of the check's name.
#
# The answer is the option label as the kickoff showed it, so its display tails
# are read off: a trailing ` ← 기본값` mark (`rk_clause_answer_label`), and the
# 「사람이 확인」 option's ` — <설명>` tail. A shape still holding ` ← ` after the
# mark is gone is refused. The same shape chosen twice adds one `근거 실행`; the
# same shape with another `변경 범위`, or with none, is refused.
rk_clause_disposition_suffix() {
  [ -n "$RK_ASKED" ] || return 0
  local k a v f ci="" s=""
  while IFS="$TAB" read -r k a || [ -n "$k" ]; do
    [ "$k" = "5x $1" ] || continue
    a=$(rk_clause_answer_label "$a")
    case "$a" in
      '사전 인가 행 추가 — '?*)
        v=${a#'사전 인가 행 추가 — '}
        case "$v" in *' ← '*) return 1 ;; esac
        f=${v%%' · 변경 범위 '*}
        [ -n "$f" ] || return 1
        if [ "$f" != "$v" ]; then
          v=${v#*' · 변경 범위 '}
          [ -n "$v" ] || return 1
          v="$f | 변경 범위=$v"
        fi
        case "$s |" in
          *" | 근거 실행=$f | 변경 범위="*) case "$s |" in *" | 근거 실행=$v |"*) ;; *) return 1 ;; esac
            [ "$f" != "$v" ] || return 1
            continue ;;
          *" | 근거 실행=$f |"*) [ "$f" = "$v" ] || return 1; continue ;;
        esac
        s="$s | 근거 실행=$v" ;;
      'CI 결과 — '?*' · '?*)
        v=${a#'CI 결과 — '}
        f=${v%%' · '*}; v=${v#*' · '}
        [ -n "$f" ] && [ -n "$v" ] || return 1
        case "$v" in *' ← '*) return 1 ;; esac
        if [ -z "$ci" ]; then
          ci="$f"
          s="$s | 근거 처분=CI 결과 | 근거 대상=$f"
        fi
        [ "$f" = "$ci" ] || return 1
        case "$s |" in *" | 근거 체크=$v |"*) continue ;; esac
        s="$s | 근거 체크=$v" ;;
      '사람이 확인'|'사람이 확인 — '?*) s="$s | 근거 처분=사람 확인" ;;
      '런 안 사실')  s="$s | 근거 처분=런 안 사실" ;;
      '외부 조회')   s="$s | 근거 처분=외부 조회" ;;
      '외부 쓰기 — '?*)
        v=${a#'외부 쓰기 — '}
        case "$v" in *' ← '*) return 1 ;; esac
        case "$s |" in *" | 근거 처분=외부 쓰기 |"*) continue ;; esac
        s="$s | 근거 처분=외부 쓰기" ;;
      '종단 뒤')     s="$s | 근거 시점=종단 뒤" ;;
      *) return 1 ;;
    esac
  done < "$RK_ASKED"
  printf '%s' "$s"
}

# rk_clause_id <종료 절 row> — the row's `id`.
rk_clause_id() { manifest_row_fields "$1" 'id' | head -n 1; }

# rk_seat_bare_clauses — the ids, one per line, of the current MANIFEST's
# `종료 절` rows that carry no disposition field and that no post-run text
# reading counts: the rows a seat carries only with a `5x <id>` answer of
# exactly `사람이 확인`. Render and verify-subset both read this one predicate.
rk_seat_bare_clauses() {
  local crow
  while IFS= read -r crow; do
    [ -n "$crow" ] || continue
    rk_clause_bare "$crow" || continue
    [ -z "$(clause_postrun_text_basis "$crow")" ] || continue
    rk_clause_id "$crow"
  done <<EOF
$(manifest_clause_rows_raw)
EOF
}

# rk_seat_clause_why — the first reason the seat's `5x` answers do not fit the
# current MANIFEST: a key for a row rk_seat_bare_clauses does not name, a key
# recorded twice, or an answer other than `사람이 확인`. Prints nothing when
# they fit.
rk_seat_clause_why() {
  [ -n "$RK_ASKED" ] || return 0
  local bare k a id seen=""
  bare=$(rk_seat_bare_clauses)
  while IFS="$TAB" read -r k a || [ -n "$k" ]; do
    case "$k" in '5x '*) ;; *) continue ;; esac
    id=${k#'5x '}
    if ! vs_in "$id" "$bare"; then
      printf '%s' "좌석의 5x 는 처분 없는 종료 절에만 답합니다 — 절 $id"; return 0
    fi
    case "$seen" in *"$TAB$id$TAB"*) printf '%s' "좌석의 5x 답이 절 $id 에 둘 이상입니다"; return 0 ;; esac
    seen="$seen$TAB$id$TAB"
    if [ "$a" != '사람이 확인' ]; then
      printf '%s' "좌석의 5x 답은 사람이 확인 하나뿐입니다 — 절 $id: $a"; return 0
    fi
  done < "$RK_ASKED"
}

# rk_clause_expected <prev manifest> — the `종료 절` rows a person's draft must
# carry: each source row, with the fields its `5x` answers map to appended when
# the source row has no disposition. Exit 1 when an answer is outside the
# mapping.
rk_clause_expected() {
  local row sfx
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    sfx=""
    if rk_clause_bare "$row"; then
      sfx=$(rk_clause_disposition_suffix "$(rk_clause_id "$row")") || return 1
    fi
    printf '%s%s\n' "$row" "$sfx"
  done <<EOF
$(MANIFEST="$1" manifest_clause_rows_raw)
EOF
}

# rk_set_field <key> [<alias>] — where a `--set` key lands:
# `<section><TAB><field>`. The alias is given for the apply keys of the
# per-target form alone, whose probe sits in that target's own line.
rk_set_field() {
  case "$1" in
    ladder-rungs)     printf '인가\t사다리 가용 단 수' ;;
    stagnation-bound) printf '인가\t무진전 상한' ;;
    cost-ceiling)     printf '인가\t비용 천장' ;;
    decision-confirm) printf '인가\t결정 수거 확정' ;;
    apply-probe)      printf '요소\t적용 프로브%s' "${2:+@$2}" ;;
    apply-probe-codes) printf '인가 행\t적용 프로브 코드' ;;
    apply-actor)      printf '요소\t적용 주체' ;;
    cutpoint)         printf '대상\t절단점' ;;
    review-ceiling)   printf '대상\t리뷰 정책 상한' ;;
    terminal-cap)     printf '대상\t말단 행위 상한' ;;
    dev-ids)          printf '대상\tdev 식별자' ;;
    deploy-triggers)  printf '대상\t배포트리거 식별자' ;;
    *) return 1 ;;
  esac
}

# rk_target_of <label> — the alias of the target a scope label names in the
# current MANIFEST. `--carry` labels a target by its remote slug when it has
# one, so a 5o row carried verbatim names the slug; it stands for the one
# target that declares it, and a slug no target or several targets declare is
# refused rather than guessed. Returns 1 for none and 2 for several.
rk_target_of() {
  local al hit=""
  if target_aliases | grep -qxF -- "$1"; then printf '%s' "$1"; return 0; fi
  for al in $(target_aliases); do
    [ "$(target_field "$al" '원격 슬러그')" = "$1" ] || continue
    [ -z "$hit" ] || return 2
    hit=$al
  done
  [ -n "$hit" ] || return 1
  printf '%s' "$hit"
}

# rk_set_target <label> — the alias a `--set` scope names, or the refusal text
# and status 1.
rk_set_target() {
  local hit
  hit=$(rk_target_of "$1"); case $? in
    0) printf '%s' "$hit" ;;
    2) printf '%s' "--set 의 대상 $1 를 원격 슬러그로 선언한 대상이 여럿입니다"; return 1 ;;
    *) printf '%s' "--set 의 대상 $1 가 원천 매니페스트에 없습니다"; return 1 ;;
  esac
}

# rk_sets_resolve <out> — reads RK_SETS against the current MANIFEST (the
# previous run's copy) and writes
# `<범위><TAB><섹션><TAB><필드><TAB><값><TAB><키><TAB><적힌 범위>` per entry —
# `<범위>` is the target's alias even when the entry named its remote slug, and
# `<적힌 범위>` is the scope as the entry wrote it, which is what the user
# confirmation line repeats. Prints the first refusal and returns 1 when an
# entry names an unknown key, a scope that does not fit it, a target the previous manifest
# does not hold, a value the previous manifest already has, a value a target
# row cannot carry, or the same place twice. `런:apply-check` alone may repeat
# in the per-target form, once per `대상` its rows name.
rk_sets_resolve() {
  local out="$1" e sc rest k v loc sec f pv hit rsc form al row
  : > "$out"
  form=$(apply_manifest_form)
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    sc=${e%%:*}; rest=${e#*:}; k=${rest%%=*}; v=${rest#*=}; rsc=$sc
    # The mapping is a row, not a field: it is a blank only where the previous
    # row cannot be carried, and its value is held to the manifest check's rule.
    # The apply check row is never carried, so it is no blank of the previous
    # manifest: its value is the `행` line of the `--apply-check` 5c ran again,
    # whole, and the manifest check holds the row to its rule.
    if [ "$k" = "apply-check" ]; then
      [ "$sc" = "런" ] || { printf '%s' "--set $k 의 범위는 런입니다"; return 1; }
      case "$v" in
        '- `적용 점검` | '*) ;;
        *) printf '%s' "--set 런:$k 의 값은 --apply-check 가 낸 행 줄(- \`적용 점검\` | …) 그대로입니다: $v"; return 1 ;;
      esac
      if [ "$form" = "한줄" ]; then
        [ -z "$(rk_set_of "$out" 런 "$k")" ] \
          || { printf '%s' "--set 런:$k 가 두 번 주어졌습니다"; return 1; }
      else
        al=$(manifest_row_fields "$v" '대상' 1)
        [ -n "$al" ] || { printf '%s' "--set 런:$k 의 행에 대상이 없습니다 — 원천의 적용 지점과 적용 프로브가 대상별이라 행마다 대상=<별칭> 이 있어야 합니다: $v"; return 1; }
        while IFS= read -r row; do
          [ -n "$row" ] && [ "$(manifest_row_fields "$row" '대상' 1)" = "$al" ] \
            && { printf '%s' "--set 런:$k 가 대상 $al 로 두 번 주어졌습니다"; return 1; }
        done <<RKROWS
$(rk_set_of "$out" 런 "$k")
RKROWS
      fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sc" '인가 행' '적용 점검' "$v" "$k" "$rsc" >> "$out"
      continue
    fi
    # The probe and its mapping: one per run in the one-line form, one per
    # target in the per-target form, and the scope has to say which.
    al=""
    case "$k" in apply-probe|apply-probe-codes)
      if [ "$form" = "한줄" ]; then
        [ "$sc" = "런" ] || { printf '%s' "--set $k 의 범위는 런입니다"; return 1; }
      else
        [ "$sc" != "런" ] || { printf '%s' "--set $k 의 범위는 대상 별칭입니다 — 원천의 적용 지점과 적용 프로브가 대상별입니다"; return 1; }
        hit=$(rk_set_target "$sc") || { printf '%s' "$hit"; return 1; }
        sc=$hit; al=$hit
      fi ;;
    esac
    loc=$(rk_set_field "$k" "$al") || { printf '%s' "--set 의 키를 모릅니다: $k"; return 1; }
    sec=${loc%%"$TAB"*}; f=${loc#*"$TAB"}
    if [ "$k" = "apply-probe-codes" ]; then
      apply_code_value_ok "${v%%/*}" && apply_code_value_ok "${v#*/}" && [ "${v%%/*}" != "${v#*/}" ] \
        && [ "${v%%/*}/${v#*/}" = "$v" ] \
        || { printf '%s' "--set $sc:$k 의 값은 <불필요>/<필요> 이고, 두 값은 0–125 의 서로 다른 정수이며 1·2 가 아닙니다: $v"; return 1; }
      apply_code_row_reask "$al" \
        || { printf '%s' "--set $sc:$k — 원천 매니페스트의 적용 프로브 코드 행을 그대로 이어받으므로 빈칸이 아닙니다"; return 1; }
      [ -z "$(rk_set_of "$out" "$sc" "$k")" ] \
        || { printf '%s' "--set $sc:$k 가 두 번 주어졌습니다"; return 1; }
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sc" "$sec" "$f" "$v" "$k" "$rsc" >> "$out"
      continue
    fi
    if [ "$sec" = "대상" ]; then
      [ "$sc" != "런" ] || { printf '%s' "--set $k 의 범위는 대상 별칭입니다"; return 1; }
      hit=$(rk_set_target "$sc") || { printf '%s' "$hit"; return 1; }
      sc=$hit
      case "$v" in *'|'*) printf '%s' "--set $sc:$k 값에 | 가 있습니다"; return 1 ;; esac
      pv=$(target_field "$sc" "$f")
    elif [ -n "$al" ]; then
      pv=$(apply_manifest_value "$al" '적용 프로브')
    else
      [ "$sc" = "런" ] || { printf '%s' "--set $k 의 범위는 런입니다"; return 1; }
      pv=$(manifest_field "$sec" "$f")
    fi
    # A PROBE BOUND TO A RUN IS THE ONE FILLED VALUE A `--set` REPLACES. The
    # source probe names a run id (`apply_probe_run_bound`), so 5c was asked
    # again and its answer overwrites the line. Argument parsing has already
    # refused a value with a tab or newline, so the line stays one line. The
    # render wraps the value in one pair of backticks and the driver strips
    # exactly one from each end, so a value that itself starts or ends with a
    # backtick would run as a different probe from the one hashed into the new
    # mapping row: it is refused, and the person gives it without wrapping
    # backticks, writing a trailing command substitution as `$(…)`. The render
    # writes a target's own probe line the same way whether or not it held a
    # value.
    if [ "$k" = "apply-probe" ] \
       && { [ -n "$al" ] && [ -z "$pv" ] || { [ -n "$pv" ] && apply_probe_run_bound "$al" >/dev/null; }; }; then
      case "$v" in
        '`'*|*'`') printf '%s' "--set $sc:$k — 값이 백틱으로 시작하거나 끝납니다. 감싸는 백틱 없이 주고, 끝의 명령 치환은 \$(…) 로 씁니다: $v"; return 1 ;;
      esac
      pv=''
    fi
    [ -z "$pv" ] || { printf '%s' "--set $sc:$k — 원천 매니페스트에 이미 값이 있어 빈칸이 아닙니다"; return 1; }
    # A previous manifest without the line was read as `수동`; a blank there
    # never widens the follow-up run.
    if [ "$k" = "decision-confirm" ] && [ "$v" != "수동" ]; then
      printf '%s' "--set $sc:$k — 원천 매니페스트에 줄이 없어 수동으로 읽혔으므로 이어받는 값은 수동입니다: $v"; return 1
    fi
    awk -F '\t' -v s="$sc" -v f="$f" '$1 == s && $3 == f { d = 1 } END { exit !d }' "$out" \
      && { printf '%s' "--set $sc:$k 가 두 번 주어졌습니다"; return 1; }
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sc" "$sec" "$f" "$v" "$k" "$rsc" >> "$out"
  done <<EOF
$RK_SETS
EOF
  # A mapping confirmed for a bound probe without the new probe would bind the
  # new row to the old run's probe.
  local rbtok
  while IFS= read -r sc; do
    [ -n "$sc" ] || continue
    if rbtok=$(apply_probe_run_bound "$(rk_scope_alias "$sc")") \
       && [ -z "$(rk_set_of "$out" "$sc" apply-probe)" ]; then
      printf '%s' "--set $sc:apply-probe-codes — 원천 적용 프로브가 런 id $rbtok 를 담고 있어, 5c 로 다시 물은 새 프로브(--set $sc:apply-probe)도 함께 주어야 합니다"
      return 1
    fi
  done <<EOF
$(awk -F '\t' '$5 == "apply-probe-codes" { print $1 }' "$out")
EOF
  return 0
}

# rk_check_alias <source manifest> — the target the seat's apply check runs on:
# the source's first `적용 점검` row's `대상`, else the source's home target. The
# seat's render names it on its `점검 대상` line and verify-subset holds the
# check row's `대상` to it, so the seat never picks the target itself.
rk_check_alias() {
  local r
  r=$(MANIFEST="$1" manifest_apply_check_rows | head -n 1)
  if [ -n "$r" ]; then
    manifest_row_fields "$r" '대상' | head -n 1
  else
    MANIFEST="$1" home_alias
  fi
}

rk_render_manifest() {
  rk_prev_paths
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || rk_fail "원천 매니페스트를 읽을 수 없습니다: $RK_PM"
  rk_not_reviewer
  [ "$(rk_sha "$MANIFEST")" = "$RK_XSHA" ] \
    || rk_fail "원천 매니페스트가 검증한 해시와 다릅니다 — 검증 뒤에 바뀐 파일은 이어받지 않습니다"
  local gcopy
  gcopy=$(rk_copy "$RK_PG" prev.grant.md) || rk_fail "원천 인가 기록을 읽을 수 없습니다: $RK_PG"
  [ "$(rk_sha "$gcopy")" = "$RK_XGSHA" ] \
    || rk_fail "원천 인가 기록이 검증한 해시와 다릅니다 — 검증 뒤에 바뀐 파일은 이어받지 않습니다"
  [ -n "$(rk_wide_instant "$RK_DEADLINE")" ] || rk_fail "--deadline 을 시각으로 읽지 못했습니다: '$RK_DEADLINE'"
  local setwhy
  setwhy=$(rk_sets_resolve "$RK_TMP/sets.tsv") || rk_fail "$setwhy"
  rk_graph_compute
  [ -n "$G_PLAN" ] || rk_fail "원천 매니페스트의 실행 계획을 읽지 못했습니다"
  # The interview record's source, judged as `verify` judged it: a row found
  # up the lineage is written into the draft, a broken link draws nothing.
  rk_iv_resolve "$G_IV_KEEP"
  [ -z "$RK_IV_WHY" ] || rk_fail "$RK_IV_WHY"
  [ "$RK_IV_DEPTH" -lt 1 ] || RK_IVANC=$RK_IV_ROW
  local confirm approval
  if [ "$RK_AUTO" = "1" ]; then
    # The seat's link: the texts are fixed here, not written by the seat, and
    # the provenance row carries the chain on. A link past the consent row's
    # cap is refused before anything is drawn.
    rk_chain "$MANIFEST" "$RK_PL" "$RK_PREV"
    [ -z "$RK_CH_WHY" ] || rk_refuse "좌석 연쇄를 낼 수 없습니다 — $RK_CH_WHY"
    [ -n "$RK_CH_CAP" ] || rk_refuse "원천 매니페스트에 재킥오프 동의 행이 없습니다"
    [ "$RK_CH_K" -le "$RK_CH_CAP" ] || rk_refuse "좌석 연쇄 $RK_CH_K 가 연쇄 상한 $RK_CH_CAP 을 넘습니다"
    [ -n "$RK_CH_CAUSE" ] || rk_refuse "원천 런의 종료 토큰을 읽지 못했습니다"
    # The graph `graph` calls changed has no approval a seat may give: a plan
    # that fails the shape check is refused here, as the removal's manifest
    # check is after the draft is drawn.
    rk_plan_shape "$G_PLAN" "$G_SPLIT" || rk_refuse "빼고 난 그래프가 모양 검사를 통과하지 않습니다 — 좌석은 바뀐 그래프를 승인하지 않습니다"
    RK_PROV_SEAT=" | 좌석 연쇄=$RK_CH_K | 뿌리 런=$RK_CH_ROOT | 원인=$RK_CH_CAUSE"
    local sw
    sw=$(rk_seat_clause_why)
    [ -z "$sw" ] || rk_refuse "$sw"
    confirm=$(rk_seat_confirm_text "$RK_PREV")
    approval='좌석 재킥오프'
  else
    confirm=$(rk_confirm_text)
    approval=$(rk_asked_answer '5l')
    if [ -z "$approval" ]; then approval=$(rk_trim "$RK_ARG"); [ -n "$approval" ] || approval='/cc-cmds:autopilot'; fi
  fi
  # The seat never asks the enforcement-surface approval, so such an answer on
  # its link is one nobody gave.
  if [ "$RK_AUTO" = "1" ] && [ -n "$RK_ASKED" ] && awk -F '\t' '$1 ~ /^강제 표면 / { f = 1 } END { exit !f }' "$RK_ASKED"; then
    rk_refuse "좌석은 강제 표면 승인을 묻지 않습니다 — --asked 에 강제 표면 키가 있습니다"
  fi
  # A `종료 절` row with no disposition is carried only on the seat's own
  # `5x <id>` answer `사람이 확인`. Each such row with no answer yet is named on
  # a `처분 없는 절` line on stderr and nothing is drawn, so the seat asks, records
  # the answer and renders again; the refusals above come first.
  if [ "$RK_AUTO" = "1" ]; then
    local sid smiss=""
    while IFS= read -r sid; do
      [ -n "$sid" ] || continue
      [ -n "$(rk_asked_answer "5x $sid")" ] || smiss="${smiss}처분 없는 절${TAB}${sid}
"
    done <<EOF
$(rk_seat_bare_clauses)
EOF
    if [ -n "$smiss" ]; then printf '%s' "$smiss" >&2; exit 3; fi
  fi
  # The adoption rows, derived again here over the targets the draft carries:
  # every candidate on the seat's link, and each candidate a person answered
  # `이어받기` otherwise. Right under each one, the `강제 표면 승인` rows that
  # segment carries (rk_sa_rows).
  : > "$RK_TMP/sa.notes"
  if [ "$RK_NOADOPT" != "1" ]; then
    local trows kind seg cb cw cn ch
    if [ -n "$RK_TARGETS" ]; then trows=$(grep -E '^- `target`' "$RK_TARGETS" 2>/dev/null || true); else trows=$(manifest_targets); fi
    RK_ADOPT_ROWS="$RK_TMP/adopt.rows"
    : > "$RK_ADOPT_ROWS"
    # A `머지 입양` row goes right after the `세그먼트 입양` row of its segment
    # when its fix branch is adopted too, and before that segment's
    # `강제 표면 승인` rows; one with no fix branch is taken on its own answer,
    # after every pair.
    local acands mline mpr mm mh
    acands=$(rk_adopt_candidates "$trows" full)
    while IFS="$TAB" read -r kind seg cb cw cn ch _; do
      [ "$kind" = "입양후보" ] || continue
      if [ "$RK_AUTO" != "1" ] && [ "$(rk_asked_answer "입양 $seg")" != "$(rk_adopt_take_label "$seg" "$cn" "$cb" "$ch")" ]; then
        continue
      fi
      { rk_adopt_row "$seg" "$cb" "$cw" "$cn"; printf '\n'; } >> "$RK_ADOPT_ROWS"
      mline=$(printf '%s\n' "$acands" | awk -F '\t' -v k="$seg" '$1 == "머지입양후보" && $2 == k && NF == 6')
      if [ -n "$mline" ]; then
        IFS="$TAB" read -r _ _ mpr mm mh _ <<EOF
$mline
EOF
        { rk_merge_adopt_row "$seg" "$(manifest_row_fields "$(rk_merge_src_row "$seg")" '대상' | head -n 1)" "$mpr" "$mm" "$mh"; printf '\n'; } >> "$RK_ADOPT_ROWS"
      fi
      rk_sa_rows "$seg" "$cb" "$cw" "$ch" "$trows" "$RK_ADOPT_ROWS" "$RK_TMP/sa.notes" || rk_fail "$RK_SA_WHY"
    done <<EOF
$acands
EOF
    while IFS="$TAB" read -r kind seg mpr mm mh cw; do
      [ "$kind" = "머지입양후보" ] && [ -z "$cw" ] || continue
      if [ "$RK_AUTO" != "1" ] && [ "$(rk_asked_answer "입양 $seg")" != "$(rk_merge_adopt_take_label "$seg" "$mpr" "$mm")" ]; then
        continue
      fi
      { rk_merge_adopt_row "$seg" "$(manifest_row_fields "$(rk_merge_src_row "$seg")" '대상' | head -n 1)" "$mpr" "$mm" "$mh"; printf '\n'; } >> "$RK_ADOPT_ROWS"
    done <<EOF
$acands
EOF
  fi
  RK_RENDER_WHY=''
  rk_render "$RK_TMP/draft.md" "$RK_NEWID" "$RK_KAT" "$RK_DEADLINE" "$confirm" "$approval" "$RK_XSHA" "$RK_XGSHA" \
    || rk_fail "${RK_RENDER_WHY:-매니페스트 초안을 그리지 못했습니다}"
  # Without a check draft, a seat's link has no check row only when it skipped
  # the check; it stops here, before the manifest check, so this reason and not
  # a generic one is shown. A source with one apply per target has no one target
  # the seat may check on, so its check draft stops here too.
  local ackneed
  if [ "$RK_AUTO" = "1" ] && { [ "$RK_CHECKDRAFT" != "1" ] || [ "$(apply_manifest_form)" != "한줄" ]; } \
     && ackneed=$(rk_check_need "$RK_TMP/draft.md" "$RK_TMP/sets.tsv"); then
    rk_fail "원천의 적용 점검 행을 이어받을 수 없어 5c 로 다시 돌린 점검(--set 런:apply-check)이 필요합니다$ackneed"
  # The check draft is what the seat measures and checks on, so it carries no
  # check row yet: it names the target the check runs on and is not refused for
  # the missing row nor put through the manifest check that row would fail.
  elif [ "$RK_CHECKDRAFT" = "1" ]; then
    local cal cwt
    cal=$(rk_check_alias "$MANIFEST")
    cwt=''
    [ -z "$cal" ] || cwt=$(MANIFEST="$RK_TMP/draft.md" target_field "$cal" '메인 워크트리' | head -n 1)
    [ -n "$cwt" ] || rk_refuse "점검할 대상 ${cal:-(없음)} 이 초안의 ## 대상 에 없습니다"
    printf '점검 대상\t%s\t%s\n' "$cal" "$cwt" >&2
  fi
  if [ "$RK_AUTO" = "1" ] && [ "$RK_CHECKDRAFT" != "1" ] && [ -n "$G_REMOVED" ]; then
    rk_check_manifest "$RK_TMP/draft.md" \
      || rk_refuse "빼고 난 매니페스트가 매니페스트 검사를 통과하지 않습니다 — 좌석은 바뀐 그래프를 승인하지 않습니다"
  fi
  # One fixed-head line on stderr per row carried because its key could not be
  # judged, so the kickoff can show what it carried blind and why.
  local pn_k pn_p
  while IFS="$TAB" read -r pn_k pn_p; do
    [ -n "$pn_k" ] || continue
    printf '플러그인 알림\t판정 불가 이월\t%s\t%s\n' "$pn_k" "$pn_p" >&2
  done <<EOF
$RK_PA_UNSURE
EOF
  # One line per carried `강제 표면 승인` row: `이어받음` when the new run's
  # check will let it through, `내용 다름` when the branch or the base no longer
  # holds the approved bytes (the row is carried and lets nothing through), and
  # `판정 불가` when the listing could not be made.
  cat "$RK_TMP/sa.notes" >&2
  cat "$RK_TMP/draft.md"
  exit 0
}

# ---------------------------------------------------------------------------
# render-interview — the previous record's bytes, after the row's hash.
# ---------------------------------------------------------------------------
rk_render_interview() {
  rk_prev_paths
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || rk_fail "원천 매니페스트를 읽을 수 없습니다: $RK_PM"
  rk_not_reviewer
  if [ -n "$RK_XSHA" ] && [ "$(rk_sha "$MANIFEST")" != "$RK_XSHA" ]; then
    rk_fail "원천 매니페스트가 검증한 해시와 다릅니다 — 검증 뒤에 바뀐 파일은 이어받지 않습니다"
  fi
  local irows nir ipath isha icopy
  irows=$(rk_interview_rows); nir=$(printf '%s' "$irows" | grep -c . || true)
  # Neither a row nor a file at the source: the record comes from the nearest
  # ancestor the lineage proves, or the walk's line stops the copy.
  if [ "${nir:-0}" = "0" ] && [ ! -e "$RK_BASE/docs/pipeline-run/$RK_PREV.interview.md" ]; then
    rk_graph_compute
    rk_iv_resolve "$G_IV_KEEP"
    [ -z "$RK_IV_WHY" ] || rk_fail "$RK_IV_WHY"
    if [ "$RK_IV_DEPTH" -ge 1 ]; then cat "$RK_IV_COPY"; exit 0; fi
  fi
  [ "${nir:-0}" = "1" ] || rk_fail "원천 매니페스트의 인터뷰 행이 ${nir:-0}개입니다 — 정확히 하나여야 복사합니다"
  ipath=$(manifest_row_fields "$irows" '인터뷰 기록' | head -n 1)
  isha=$(manifest_row_fields "$irows" 'sha256' | head -n 1)
  case "$ipath" in /*|*..*|'') rk_fail "인터뷰 행의 경로가 base 기준 경로가 아닙니다: $ipath" ;; esac
  icopy=$(rk_copy "$RK_BASE/$ipath" prev.interview.md) || rk_fail "원천 인터뷰 기록을 읽을 수 없습니다: $ipath"
  [ "$(rk_sha "$icopy")" = "$isha" ] || rk_fail "원천 인터뷰 기록의 sha256 이 행과 다릅니다 — 복사하지 않습니다"
  cat "$icopy"
  exit 0
}

# ---------------------------------------------------------------------------
# verify-subset — the draft widens nothing the previous run froze.
# ---------------------------------------------------------------------------
VS_FAILED=""
vs_check() {
  # vs_check <name> <reason|empty>
  if [ -z "$2" ]; then printf '검사\t%s\t통과\t-\n' "$1"
  else printf '검사\t%s\t실패\t%s\n' "$1" "$2"; VS_FAILED="${VS_FAILED:+$VS_FAILED, }$1"; fi
}

# vs_in <needle> <haystack lines> — the needle is one whole line of the list.
vs_in() { printf '%s\n' "$2" | grep -qxF -- "$1"; }

# vs_sorted <lines> — the lines in sorted order, to compare two lists as sets.
vs_sorted() {
  sort <<EOF
$1
EOF
}

# vs_set_is <scope> <field> <draft value> — a `--set` entry names this place,
# and the draft carries exactly its value. That the entry is one 5o confirmed
# is check 2b's to show, not this exemption's. The three values reach awk
# through the environment, which awk reads as bytes; `-v` would undo backslash
# escapes and refuse a value with a backslash as different from itself.
VS_SETS=""
vs_set_is() {
  [ -n "$VS_SETS" ] && [ -s "$VS_SETS" ] || return 1
  VSI_S="$1" VSI_F="$2" VSI_D="$3" awk -F '\t' '$1 == ENVIRON["VSI_S"] && $3 == ENVIRON["VSI_F"] { ok = ($4 == ENVIRON["VSI_D"]); hit = 1 } END { exit !(hit && ok) }' "$VS_SETS"
}

# vs_blank_has <alias|런> <key> <value> — a `빈칸` row of the saved 5o output
# has this key and value, and its scope cell resolves in the current MANIFEST
# to this scope. Key and value compare as bytes.
VS_BLANKS=""
# vs_load_blanks <what needs them> — copies `--blank-rows` to blanks.tsv and
# checks its head line. Prints why and returns 1 when it cannot; the caller
# sets VS_BLANKS, since this runs in a command substitution.
vs_load_blanks() {
  if [ -z "$RK_BLANKS" ]; then printf '%s' "$1 에는 5o 에서 확인한 빈칸 행(--blank-rows)이 필요합니다"; return 1; fi
  local b
  b=$(rk_copy "$RK_BLANKS" blanks.tsv) || { printf '%s' "빈칸 행 파일을 읽을 수 없습니다: $RK_BLANKS"; return 1; }
  [ "$(head -n 1 "$b")" = "cc-kickoff-defaults v1" ] || { printf '%s' "빈칸 행 파일의 머리가 cc-kickoff-defaults v1 이 아닙니다"; return 1; }
  return 0
}
vs_blank_has() {
  local lsc al
  while IFS= read -r lsc; do
    [ -n "$lsc" ] || continue
    al=$lsc
    if [ "$lsc" != "런" ]; then al=$(rk_target_of "$lsc") || continue; fi
    [ "$al" = "$1" ] && return 0
  done <<EOF
$(VB_K="$2" VB_V="$3" awk -F '\t' '$1 == "빈칸" && $3 == ENVIRON["VB_K"] && $4 == ENVIRON["VB_V"] { print $2 }' "$VS_BLANKS")
EOF
  return 1
}

rk_verify_subset() {
  local draft prev pbase pid pgrant why
  draft=$(rk_copy "$RK_POS1" draft.md) || rk_fail "초안을 읽을 수 없습니다: $RK_POS1"
  prev=$(rk_copy "$RK_POS2" prev.plan.md) || rk_fail "이전 매니페스트를 읽을 수 없습니다: $RK_POS2"
  printf 'cc-rekick v1\n'
  if [ "$(rk_sha "$prev")" != "$RK_XSHA" ]; then
    vs_check 원천해시 "이전 매니페스트가 검증한 해시와 다릅니다"
    printf '판정\t실패\t%s\n' "$VS_FAILED"; exit 1
  fi
  pid=$(MANIFEST="$prev" manifest_hdr_field 'run-id')
  pbase=$(cd "$(dirname "$RK_POS2")/../.." 2>/dev/null && pwd)
  pgrant="$pbase/docs/pipeline-grant/$pid.md"
  RK_BASE="$pbase"; RK_PREV="$pid"
  local setwhy
  VS_SETS="$RK_TMP/vsets.tsv"
  setwhy=$(MANIFEST="$prev" rk_sets_resolve "$VS_SETS") || : > "$VS_SETS"

  # Values read from both files.
  local D_ID D_KAT D_DL D_CONFIRM P_KAT P_DL
  D_ID=$(MANIFEST="$draft" manifest_field '런 정체' '런 id')
  D_KAT=$(MANIFEST="$draft" manifest_field '런 정체' '킥오프 일시')
  D_DL=$(MANIFEST="$draft" manifest_field '인가' '벽시계 마감')
  D_CONFIRM=$(MANIFEST="$draft" manifest_field '런 정체' '사용자 확인 문면')
  P_KAT=$(MANIFEST="$prev" manifest_field '런 정체' '킥오프 일시')
  P_DL=$(MANIFEST="$prev" manifest_field '인가' '벽시계 마감')

  # 1 — the target rows.
  local prow drow al dal paliases daliases f pv dv cutans
  why=""
  paliases=$(MANIFEST="$prev" target_aliases | sort)
  daliases=$(MANIFEST="$draft" target_aliases | sort)
  while IFS= read -r al; do
    [ -n "$al" ] || continue
    vs_in "$al" "$paliases" && continue
    [ -n "$(rk_asked_answer "대상추가 $al")" ] || why="${why:+$why; }대상 $al 은 원천에 없고 확인된 대상 추가가 아닙니다"
  done <<EOF
$daliases
EOF
  while IFS= read -r al; do
    [ -n "$al" ] || continue
    vs_in "$al" "$daliases" || { why="${why:+$why; }원천 대상 $al 이 초안에 없습니다"; continue; }
    prow=$(MANIFEST="$prev" manifest_targets | grep -F "별칭=$al " | head -n 1)
    drow=$(MANIFEST="$draft" manifest_targets | grep -F "별칭=$al " | head -n 1)
    [ "$prow" = "$drow" ] && continue
    cutans=$(rk_asked_answer "7.7 절단점 $al")
    for f in 별칭 홈 절단점 '리뷰 정책 상한' '말단 행위 상한' 'dev 식별자' '배포트리거 식별자' '실행 준비' '실행 복사'; do
      pv=$(manifest_row_fields "$prow" "$f" | head -n 1); dv=$(manifest_row_fields "$drow" "$f" | head -n 1)
      [ "$pv" = "$dv" ] && continue
      if [ "$f" = "절단점" ] && [ -n "$cutans" ] && [ "$dv" = "$cutans" ]; then continue; fi
      if [ -z "$pv" ] && vs_set_is "$al" "$f" "$dv"; then continue; fi
      why="${why:+$why; }대상 $al 의 $f 가 원천과 다릅니다"
    done
    if [ -z "$(rk_asked_answer "대상확인 $al")" ]; then
      for f in '메인 워크트리' '공통 git 디렉터리' '베이스 브랜치' '원격 슬러그' '실행 워크트리'; do
        pv=$(manifest_row_fields "$prow" "$f" | head -n 1); dv=$(manifest_row_fields "$drow" "$f" | head -n 1)
        [ "$pv" = "$dv" ] || why="${why:+$why; }대상 $al 의 $f 가 다시 확인 없이 바뀌었습니다"
      done
    fi
  done <<EOF
$paliases
EOF
  vs_check 대상 "$why"

  # 2 — values that are byte-identical to the previous run.
  local k pval dval ks
  why=""
  [ "$(MANIFEST="$prev" rk_intent)" = "$(MANIFEST="$draft" rk_intent)" ] || why="${why:+$why; }## 의도 가 다릅니다"
  [ "$(MANIFEST="$prev" manifest_field '인가' '종료 지점')" = "$(MANIFEST="$draft" manifest_field '인가' '종료 지점')" ] \
    || why="${why:+$why; }종료 지점이 다릅니다"
  # A source row with no disposition may differ only by the fields its 5x
  # answers map to; every other row is byte for byte. The seat answers 5x only
  # with `사람이 확인`, and only for a row rk_seat_bare_clauses names; such a row
  # with no answer stops its link here, since the successor would carry a
  # clause no one gave a disposition.
  local cexp crow sw
  if [ "$RK_AUTO" = "1" ]; then
    sw=$(MANIFEST="$prev" rk_seat_clause_why)
    [ -z "$sw" ] || why="${why:+$why; }$sw"
    while IFS= read -r crow; do
      [ -n "$crow" ] || continue
      [ -n "$(rk_asked_answer "5x $crow")" ] \
        || why="${why:+$why; }좌석은 처분 없는 종료 절을 이어받지 않습니다 — 사람의 재킥오프가 5x 로 처분을 정합니다: 절 $crow"
    done <<EOF
$(MANIFEST="$prev" rk_seat_bare_clauses)
EOF
  fi
  if [ "$RK_AUTO" = "1" ] && [ -n "$sw" ]; then :
  elif cexp=$(rk_clause_expected "$prev"); then
    [ "$cexp" = "$(MANIFEST="$draft" manifest_clause_rows_raw)" ] \
      || why="${why:+$why; }종료 절 행이 다릅니다"
  else
    why="${why:+$why; }5x 답이 처분 선택지(사전 인가 행 추가 — <형태>[ · 변경 범위 <pathspec …>]·CI 결과 — <별칭> · <체크>·사람이 확인·런 안 사실·외부 조회·외부 쓰기 — <형태>·종단 뒤) 밖이거나 서로 맞지 않습니다"
  fi
  # The final draft carries a disposition on every `종료 절` row, on both paths
  # and whatever else was asked: the three `rk_check_manifest` calls each sit
  # under a condition, so none of them reaches every draft.
  local dow
  dow=$(MANIFEST="$draft" manifest_hdr_field 'origin-worktree')
  if ! ( [ -n "$dow" ] && cd "$dow" 2>/dev/null; MANIFEST="$draft"; clause_disposition_check ) >/dev/null 2>"$RK_TMP/disp.err"; then
    why="${why:+$why; }초안의 종료 절 처분 검사가 거절했습니다: $(tail -n 1 "$RK_TMP/disp.err" | sed 's/^.*\[run\]\[stop\] //')"
  fi
  # A field the previous run left empty may differ only by the value 5o
  # confirmed for it (`--set`); the draft is compared with that value. A
  # source probe bound to a run may differ only by the probe 5c was asked
  # again for, which the draft carries backticked.
  local pbound
  pbound=$(MANIFEST="$prev" apply_probe_run_bound) || pbound=''
  for ks in '인가:비용 천장' '인가:무진전 상한' '인가:사다리 가용 단 수' '인가:미선언 상황 처분' \
            '인가:결정 수거 확정' '요소:적용 지점' '요소:적용 프로브' '요소:적용 주체'; do
    k=${ks#*:}
    pval=$(MANIFEST="$prev" manifest_field "${ks%%:*}" "$k"); dval=$(MANIFEST="$draft" manifest_field "${ks%%:*}" "$k")
    [ "$pval" = "$dval" ] && continue
    # A previous manifest without the line reads as `수동`, the value carried.
    if [ "$k" = '결정 수거 확정' ] && [ -z "$pval" ] && [ "$dval" = '수동' ]; then continue; fi
    if [ -z "$pval" ] && vs_set_is 런 "$k" "$dval"; then continue; fi
    if [ "$k" = "적용 프로브" ] && [ -n "$pbound" ] && vs_set_is 런 "$k" "$(apply_unquote "$dval")"; then continue; fi
    why="${why:+$why; }$k 가 원천과 다릅니다"
  done
  # Every target's own apply line, in either file, is held to the same rule: a
  # probe bound to a run, or one the previous run left empty, may differ only
  # by the probe confirmed for that target, which the draft carries backticked.
  local lk
  while IFS= read -r lk; do
    [ -n "$lk" ] || continue
    k=${lk%%@*}; al=${lk#*@}
    pval=$(MANIFEST="$prev" apply_manifest_value "$al" "$k"); dval=$(MANIFEST="$draft" apply_manifest_value "$al" "$k")
    [ "$pval" = "$dval" ] && continue
    if [ "$k" = "적용 프로브" ] && vs_set_is "$al" "$lk" "$(apply_unquote "$dval")" \
       && { [ -z "$pval" ] || MANIFEST="$prev" apply_probe_run_bound "$al" >/dev/null; }; then continue; fi
    why="${why:+$why; }$lk 가 원천과 다릅니다"
  done <<EOF
$( { MANIFEST="$prev" apply_alias_lines; MANIFEST="$draft" apply_alias_lines; } | sort -u)
EOF
  # A per-target source carries its per-target lines whole, and no `--set` scope
  # opens a line for a target the source does not deploy. So a target that
  # deploys only in the draft — added at 6.2 or raised at 7.7 — could never get
  # its own command and probe: it is refused here by name, and the person takes
  # it at a cutpoint below 배포 or starts with a first kickoff.
  local nal
  if [ "$(MANIFEST="$prev" apply_manifest_form)" = "대상별" ]; then
    while IFS= read -r nal; do
      [ -n "$nal" ] || continue
      MANIFEST="$prev" apply_manifest_value "$nal" '적용 지점' >/dev/null && continue
      why="${why:+$why; }대상 $nal 은 원천에서 배포 대상이 아니라 적용 지점@$nal 줄이 없습니다 — 대상별 원천의 재킥오프는 배포 대상을 새로 더하지 못하므로 배포보다 낮은 절단점으로 받거나 첫 킥오프로 시작합니다"
    done <<EOF
$(MANIFEST="$draft" apply_deploy_aliases 2>/dev/null || true)
EOF
  fi
  # The apply mapping row is the previous row, or none — except where the
  # previous row cannot be carried, and then the draft's row is 5c's answer,
  # compared with the confirmed `--set` value. A draft there with no such value
  # is refused: it would freeze with only 불필요=0 defined, and every needed
  # apply of the new run would stop before its command. The per-target form is
  # judged target by target, each text naming its target.
  local acset dac pac asc aal aat acout acscopes
  acscopes=$(MANIFEST="$prev" rk_apply_scopes)
  while IFS= read -r asc; do
    [ -n "$asc" ] || continue
    aal=$(rk_scope_alias "$asc"); aat="${aal:+대상 $aal: }"
    dac=$(MANIFEST="$draft" apply_rows_of manifest_apply_code_rows "$aal")
    if MANIFEST="$prev" apply_code_row_reask "$aal"; then
      # A probe bound to a run needs the new probe 5c was asked again for, not
      # only a new mapping, whether a person or the seat asked it.
      pbound=$(MANIFEST="$prev" apply_probe_run_bound "$aal") || pbound=''
      if [ -n "$pbound" ] && [ -z "$(rk_set_of "$VS_SETS" "$asc" apply-probe)" ]; then
        why="${why:+$why; }${aat}원천의 적용 프로브가 런 id $pbound 를 담고 있어 5c 로 다시 물은 새 프로브(--set $asc:apply-probe)가 필요합니다"
      fi
      acset=$(rk_set_of "$VS_SETS" "$asc" apply-probe-codes)
      if [ -n "$acset" ]; then
        [ -n "$dac" ] && [ "$(manifest_row_fields "$dac" '불필요' 1 | head -1)/$(manifest_row_fields "$dac" '필요' 1 | head -1)" = "$acset" ] \
          || why="${why:+$why; }${aat}적용 프로브 코드 행이 확인한 대응 $acset 과 다릅니다"
      else
        why="${why:+$why; }${aat}원천의 적용 프로브 코드 행을 이어받을 수 없어 5c 로 다시 물은 대응(--set $asc:apply-probe-codes)이 필요합니다"
      fi
    else
      [ "$(MANIFEST="$prev" apply_rows_of manifest_apply_code_rows "$aal")" = "$dac" ] \
        || why="${why:+$why; }${aat}적용 프로브 코드 행이 원천과 다릅니다"
    fi
  done <<EOF
$acscopes
EOF
  # A mapping row of no judged target is one the previous manifest also held.
  if [ "$(MANIFEST="$prev" apply_manifest_form)" != "한줄" ]; then
    pac=$(MANIFEST="$prev" manifest_apply_code_rows)
    while IFS= read -r dac; do
      [ -n "$dac" ] || continue
      acout=$(manifest_row_fields "$dac" '대상' 1)
      [ -n "$acout" ] && vs_in "$acout" "$acscopes" && continue
      vs_in "$dac" "$pac" || why="${why:+$why; }적용 프로브 코드 행이 원천에 없습니다: $dac"
    done <<EOF
$(MANIFEST="$draft" manifest_apply_code_rows)
EOF
  fi
  # The apply check row is never the previous one: the draft carries the row
  # 5c's check gave on the new base, equal to the `--set` value, or none. The
  # per-target form holds one per deploying target, compared as a set.
  local ackset dack ackneed
  ackset=$(rk_set_of "$VS_SETS" 런 apply-check)
  dack=$(MANIFEST="$draft" manifest_apply_check_rows)
  if [ -n "$ackset" ] && [ "$(vs_sorted "$dack")" != "$(vs_sorted "$ackset")" ]; then
    why="${why:+$why; }적용 점검 행이 확인한 점검 행과 다릅니다"
  elif ackneed=$(rk_check_need "$draft" "$VS_SETS"); then
    why="${why:+$why; }원천의 적용 점검 행을 이어받을 수 없어 5c 로 다시 돌린 점검(--set 런:apply-check)이 필요합니다$ackneed"
  elif [ -z "$ackset" ] && [ -n "$dack" ]; then
    why="${why:+$why; }적용 점검 행이 확인 값(--set 런:apply-check) 없이 초안에 있습니다"
  fi
  local prules drules rl rk rv
  prules=$(MANIFEST="$prev" manifest_rule_lines | sort); drules=$(MANIFEST="$draft" manifest_rule_lines | sort)
  if [ "$prules" != "$drules" ]; then
    while IFS= read -r rl; do
      [ -n "$rl" ] || continue
      vs_in "$rl" "$prules" && continue
      rk=${rl#\*\*}; rk=${rk%%\*\**}; rv=${rl##*: }
      [ "$(rk_asked_answer "7.7 룰 $rk")" = "$rv" ] && continue
      why="${why:+$why; }룰 설정 줄이 원천과 다릅니다: $rl"
    done <<EOF
$drules
EOF
    while IFS= read -r rl; do
      [ -n "$rl" ] || continue
      vs_in "$rl" "$drules" && continue
      rk=${rl#\*\*}; rk=${rk%%\*\**}
      [ -n "$(rk_asked_answer "7.7 룰 $rk")" ] && continue
      why="${why:+$why; }원천 룰 설정 줄이 빠졌습니다: $rl"
    done <<EOF
$prules
EOF
  fi
  vs_check 고정값 "$why"

  # 2b — each value 5o confirmed: the same scope, key and value as one `빈칸`
  # row 5o showed, asked at 5o for that scope, written whole beside the answers,
  # and carried by the draft where the previous run had none.
  local ssc ssec sf sv sk sdv srsc sal sq
  why="$setwhy"
  # The seat's three run-scope keys each have their source in its own asked
  # answers or its own apply check, so a seat list holding only those keys
  # needs no `빈칸` rows.
  local vs_seat_only=0
  if [ "$RK_AUTO" = "1" ] && ! awk -F '\t' '$5 != "apply-check" && $5 != "apply-probe-codes" && $5 != "apply-probe" { o = 1 } END { exit !o }' "$VS_SETS"; then
    vs_seat_only=1
  fi
  if [ -z "$why" ] && [ -s "$VS_SETS" ] && [ "$vs_seat_only" = "0" ]; then
    why=$(vs_load_blanks '--set') || :
    [ -n "$why" ] || VS_BLANKS="$RK_TMP/blanks.tsv"
  fi
  local ackform pack ack_cmd ack_probe ack_entry ack_np ack_got ack_appr
  ackform=$(MANIFEST="$prev" apply_manifest_form)
  pack=$(MANIFEST="$prev" manifest_apply_check_rows | head -n 1)
  if [ -z "$why" ]; then
    while IFS="$TAB" read -r ssc ssec sf sv sk srsc; do
      [ -n "$ssc" ] || continue
      # The mapping has a second source: where 5o offered no `빈칸` row for it
      # (no file value, so `--carry` named the key `다시 물음`) or the person did
      # not confirm the offered one, 5c is asked and its answer, recorded under
      # `5c`, is the value — the same one `--set` carries.
      # The apply check row has no `빈칸` row at all: its one source is the
      # check 5c ran again, its `행` line recorded under `5c 점검`. In the
      # per-target form 5c is asked per target and each key ends in its alias:
      # `5c 대응 <별칭>`, `5c 프로브 <별칭>`, `5c 점검 <별칭>`.
      sal=$(rk_scope_alias "$ssc")
      if [ "$sk" = "apply-check" ] && [ "$ackform" != "한줄" ]; then
        sal=$(manifest_row_fields "$sv" '대상' 1)
      fi
      sq='5c'; [ -z "$sal" ] || sq="5c 대응 $sal"
      # The seat has no 5o, so its mapping and its probe stand only on the
      # answer it asked this time.
      if [ "$RK_AUTO" = "1" ] && [ "$sk" = "apply-probe-codes" ] && [ -z "$(rk_asked_answer "$sq")" ]; then
        why="${why:+$why; }좌석의 --set 런:$sk 는 이번에 물은 5c 답이 있어야 합니다"
      elif [ "$RK_AUTO" = "1" ] && [ "$sk" = "apply-probe" ] && [ -z "$(rk_asked_answer "5c 프로브${sal:+ $sal}")" ]; then
        why="${why:+$why; }좌석의 --set 런:$sk 는 이번에 물은 5c 프로브 답이 있어야 합니다"
      elif [ "$sk" = "apply-check" ]; then
        # The seat runs the check on the source's own command and probe — the
        # source row's hashes, or with no row the source's lines measured —
        # with the new probe 5c was asked for in place of a bound one, on the
        # target rk_check_alias names, and carries the row only when it passed.
        # Its entry is the source row's, or the one a person let through under
        # `5c 점검 승인`; an unmeasured or empty value equals nothing. A source
        # with one apply per target has no such one target, so the seat's row
        # is refused whatever it holds.
        if [ "$RK_AUTO" = "1" ] && [ "$ackform" != "한줄" ]; then
          why="${why:+$why; }좌석은 적용이 대상별인 원천을 점검하지 않아 --set 런:$sk 를 싣지 못합니다${sal:+ (대상 $sal)}"
        elif [ "$RK_AUTO" = "1" ]; then
          [ "$(manifest_row_fields "$sv" '결과' | head -n 1)" = "통과" ] \
            || why="${why:+$why; }좌석의 --set 런:$sk 의 결과가 통과가 아닙니다"
          if [ -n "$pack" ]; then
            ack_cmd=$(manifest_row_fields "$pack" '명령 sha256' | head -n 1)
            ack_probe=$(manifest_row_fields "$pack" '프로브 sha256' | head -n 1)
            ack_entry=$(manifest_row_fields "$pack" '진입 sha256' | head -n 1)
          else
            ack_cmd=$(apply_probe_sha "$(apply_unquote "$(MANIFEST="$prev" manifest_field '요소' '적용 지점')")")
            ack_probe=$(apply_probe_sha "$(apply_unquote "$(MANIFEST="$prev" manifest_field '요소' '적용 프로브')")")
            ack_entry=''
          fi
          ack_np=$(awk -F '\t' '$5 == "apply-probe" { print $4 }' "$VS_SETS")
          [ -z "$ack_np" ] || ack_probe=$(apply_probe_sha "$ack_np")
          [ "$(manifest_row_fields "$sv" '명령 sha256' | head -n 1)" = "$ack_cmd" ] \
            || why="${why:+$why; }좌석의 --set 런:$sk 의 명령 sha256 이 원천의 적용 지점과 다릅니다"
          [ "$(manifest_row_fields "$sv" '프로브 sha256' | head -n 1)" = "$ack_probe" ] \
            || why="${why:+$why; }좌석의 --set 런:$sk 의 프로브 sha256 이 점검해야 할 프로브와 다릅니다"
          ack_got=$(manifest_row_fields "$sv" '진입 sha256' | head -n 1)
          ack_appr=$(rk_asked_answer '5c 점검 승인 진입')
          if [ -n "$ack_entry" ] && [ "$ack_got" = "$ack_entry" ]; then :
          elif [ "$(rk_asked_answer '5c 점검 승인')" = '점검 다시 돌려 넘기기' ] && rk_hex64 "$ack_appr" && [ "$ack_got" = "$ack_appr" ]; then :
          else
            why="${why:+$why; }좌석의 --set 런:$sk 의 진입 sha256 이 원천의 진입도 5c 점검 승인으로 넘긴 진입도 아닙니다"
          fi
          [ "$(manifest_row_fields "$sv" '대상' | head -n 1)" = "$(rk_check_alias "$prev")" ] \
            || why="${why:+$why; }좌석의 --set 런:$sk 의 대상이 점검할 대상 $(rk_check_alias "$prev") 이 아닙니다"
        fi
        sq="5c 점검${sal:+ $sal}"
        [ "$(rk_asked_answer "$sq")" = "$sv" ] || why="${why:+$why; }$srsc:$sk 의 확정값이 $sq 답과 다릅니다"
      elif [ "$sk" = "apply-probe-codes" ] && [ -n "$(rk_asked_answer "$sq")" ]; then
        [ "$(rk_asked_answer "$sq")" = "$sv" ] || why="${why:+$why; }$srsc:$sk 의 확정값이 $sq 답과 다릅니다"
      # The probe has the same second source when the source probe was bound
      # to a run: 5c asked for a new one, recorded under `5c 프로브`.
      elif [ "$sk" = "apply-probe" ] && [ -n "$(rk_asked_answer "5c 프로브${sal:+ $sal}")" ]; then
        sq="5c 프로브${sal:+ $sal}"
        [ "$(rk_asked_answer "$sq")" = "$sv" ] || why="${why:+$why; }$srsc:$sk 의 확정값이 $sq 답과 다릅니다"
      else
        MANIFEST="$prev" vs_blank_has "$ssc" "$sk" "$sv" \
          || why="${why:+$why; }$srsc:$sk 의 확정값이 5o 에서 확인한 빈칸 행과 다릅니다"
        [ -n "$(rk_asked_answer "5o $srsc:$sk")" ] || why="${why:+$why; }$srsc:$sk 는 5o 에서 묻지 않은 값입니다"
      fi
      case " / $D_CONFIRM / " in *" / $srsc:$sk=$sv / "*) ;; *) why="${why:+$why; }$ssc:$sk 의 확정값이 사용자 확인 문면에 없습니다" ;; esac
      if [ "$ssec" = "대상" ]; then sdv=$(MANIFEST="$draft" target_field "$ssc" "$sf")
      elif [ "$sk" = "apply-check" ]; then sdv=$(MANIFEST="$draft" apply_check_row "$sal")
      elif [ "$sk" = "apply-probe-codes" ]; then
        dac=$(MANIFEST="$draft" apply_rows_of manifest_apply_code_rows "$sal" | head -n 1)
        sdv="$(manifest_row_fields "$dac" '불필요' 1 | head -1)/$(manifest_row_fields "$dac" '필요' 1 | head -1)"
      elif [ "$sk" = "apply-probe" ]; then sdv=$(apply_unquote "$(MANIFEST="$draft" apply_manifest_value "$sal" '적용 프로브')")
      else sdv=$(MANIFEST="$draft" manifest_field "$ssec" "$sf"); fi
      [ "$sdv" = "$sv" ] || why="${why:+$why; }초안의 $ssc:$sk 가 확정값이 아닙니다"
    done < "$VS_SETS"
  fi
  vs_check 확정값 "$why"

  # 3 — exactly one provenance row, naming the previous run and its hashes.
  # Under `--auto` the row is the seven-field one recomputed here from the
  # previous manifest and its ledger; without it, only the four-field row.
  local crow ncr wantrow
  crow=$(MANIFEST="$draft" rk_carry_rows); ncr=$(printf '%s' "$crow" | grep -c . || true)
  wantrow="- \`사전 인가\` | 이어받은 런=$pid | 매니페스트 sha256=$RK_XSHA | 인가 기록 sha256=$RK_XGSHA"
  why=""
  if [ "$RK_AUTO" = "1" ]; then
    rk_chain "$prev" "$pbase/docs/pipeline-run/$pid.md" "$pid"
    if [ -n "$RK_CH_WHY" ]; then why="좌석 연쇄를 다시 낼 수 없습니다 — $RK_CH_WHY"
    elif [ -z "$RK_CH_CAUSE" ]; then why="원천 런의 종료 토큰을 읽지 못했습니다"
    else wantrow="$wantrow | 좌석 연쇄=$RK_CH_K | 뿌리 런=$RK_CH_ROOT | 원인=$RK_CH_CAUSE"; fi
  fi
  if [ -n "$why" ]; then :
  elif [ "${ncr:-0}" != "1" ]; then why="출처 행이 ${ncr:-0}개입니다"
  elif [ "$crow" != "$wantrow" ]; then
    why="출처 행이 이전 런과 그 해시를 가리키지 않습니다"
  fi
  vs_check 출처 "$why"

  # 3b — the consent row is the previous one, byte for byte, so neither the cap
  # nor the length widens along the seat's chain.
  if [ "$RK_AUTO" = "1" ]; then
    why=""
    [ "$(MANIFEST="$prev" manifest_rekick_rows)" = "$(MANIFEST="$draft" manifest_rekick_rows)" ] \
      || why="재킥오프 동의 행이 원천과 다릅니다"
    vs_check 동의 "$why"

    # 3c — the texts render-manifest fixes on the seat's link, built again here
    # by the same function, and the draft put through the plan's shape check
    # always and the driver's manifest check when it adopts nothing, so a seat
    # draft that did not come from render-manifest is not taken. An adopting
    # draft goes through that same manifest check in the adoption check (13),
    # so a failure there is reported once, as `입양`, and a `--no-adopt` draft
    # is still the way out.
    local dplan dsplit
    why=""
    [ "$(MANIFEST="$draft" manifest_field '실행 계획' '승인 문면')" = "좌석 재킥오프" ] \
      || why="${why:+$why; }승인 문면이 좌석 재킥오프 가 아닙니다"
    [ "$D_CONFIRM" = "$(rk_seat_confirm_text "$pid")" ] \
      || why="${why:+$why; }사용자 확인 문면이 좌석의 고정 문면과 다릅니다"
    dplan=$(MANIFEST="$draft" manifest_plan_json)
    if MANIFEST="$draft" manifest_split_run; then dsplit=true; else dsplit=false; fi
    rk_plan_shape "$dplan" "$dsplit" || why="${why:+$why; }초안의 실행 계획이 모양 검사를 통과하지 않습니다"
    if [ -z "$(MANIFEST="$draft" manifest_adoption_rows)$(MANIFEST="$draft" manifest_merge_adoption_rows)" ]; then
      rk_check_manifest "$draft" \
        || why="${why:+$why; }초안이 드라이버의 매니페스트 검사를 통과하지 않습니다 — $(sed -n 's/^.*\[run\]\[stop\] //p' "$RK_TMP/check.err" | tail -n 1)"
    fi
    vs_check 좌석고정 "$why"
  fi

  # 4 — the base binding.
  local pbd dbd bind bdoc bnow
  pbd=$(MANIFEST="$prev" manifest_base_design_rows); dbd=$(MANIFEST="$draft" manifest_base_design_rows)
  why=""
  if [ "$pbd" != "$dbd" ]; then
    bind=$(rk_asked_answer '7.8')
    bdoc=$(manifest_row_fields "$pbd" '문서' | head -n 1)
    bnow=""; [ -n "$bdoc" ] && bnow=$(rk_sha "$pbase/$bdoc")
    if MANIFEST="$prev" rk_upper_lineage_holds \
       && [ "$(printf '%s' "$pbd" | sed "s/sha256=[0-9a-f]*/sha256=$RK_UL_NOW/")" = "$dbd" ]; then
      :
    else
      case "$bind" in
        묶는다*)
          [ -n "$bnow" ] && [ "$(printf '%s' "$pbd" | sed "s/sha256=[0-9a-f]*/sha256=$bnow/")" = "$dbd" ] \
            || why="베이스 설계 행이 지금 해시로 묶은 것과 다릅니다" ;;
        *) why="베이스 설계 행이 원천과 다릅니다" ;;
      esac
    fi
  fi
  vs_check 베이스설계 "$why"

  # 4b — the source-ticket rows, as a set.
  why=""
  [ "$(MANIFEST="$prev" manifest_source_ticket_rows | sort)" = "$(MANIFEST="$draft" manifest_source_ticket_rows | sort)" ] \
    || why="출처 티켓 행이 원천과 다릅니다"
  vs_check 출처티켓 "$why"

  # 4b2 — the `확인 스크립트` rows, as a set, carried byte for byte: their paths
  # keep the previous run's `.verify/` directory, whose files stay where they
  # are. The kickoff helper's `--probe-check` then reads the draft again, so a
  # script whose bytes moved since the previous kickoff, or a bound form no
  # longer paired with its row, is asked again where a person is. Neither check
  # is printed for a run with no such row on either side.
  local pvs dvs kpc
  pvs=$(MANIFEST="$prev" manifest_verify_script_rows | sort)
  dvs=$(MANIFEST="$draft" manifest_verify_script_rows | sort)
  if [ -n "$pvs$dvs" ]; then
    why=""
    [ "$pvs" = "$dvs" ] || why="확인 스크립트 행이 원천과 다릅니다"
    vs_check 확인스크립트 "$why"
    why=""
    if [ ! -r "$RK_DIR/kickoff-defaults.sh" ]; then
      why="kickoff-defaults.sh 를 읽을 수 없어 확인 스크립트를 다시 대조하지 못했습니다"
    # The helper refuses inside a pipeline run; `--probe-check` reads only the
    # draft and the targets' worktrees, so the run's names are left out of its
    # environment when a seat calls this.
    elif ! kpc=$(env -u CC_PIPELINE_RUN_ID -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID \
                   bash "$RK_DIR/kickoff-defaults.sh" --probe-check "$draft" 2>/dev/null); then
      why="kickoff-defaults.sh --probe-check 가 초안을 읽지 못했습니다"
    else
      why=$(printf '%s\n' "$kpc" | awk -F '\t' '$1 == "어긋남" && index($2, "스크립트 ") == 1 { printf "%s%s %s — %s", s, $2, $3, $4; s = "; " }')
    fi
    vs_check 확인스크립트대조 "$why"
  fi

  # 4c — a source record's wait (`원천승인 <승인 id>`, `원천중단 <기록 이름>`)
  # lets the successor run open only on 「원천에 두고 새 런 열기」: judge
  # counts the key as answered whatever its answer, so a person's
  # 「후속 런을 열지 않음」, or any other answer, is refused here.
  local rkey rans
  why=""
  while IFS= read -r rkey; do
    [ -n "$rkey" ] || continue
    rans=$(rk_asked_answer "$rkey")
    [ "$rans" = "원천에 두고 새 런 열기" ] \
      || why="${why:+$why; }$rkey 의 답이 「원천에 두고 새 런 열기」 가 아닙니다"
  done <<EOF
$(awk -F '\t' '(index($1, "원천승인 ") == 1 || index($1, "원천중단 ") == 1) && !s[$1]++ { print $1 }' "$RK_ASKED")
EOF
  # The budget end with nothing moved (judge's `진전없음` wait, key
  # `진전 없음`) opens the successor only on 「후속 런 열기」.
  if rk_judge_asked '진전 없음'; then
    [ "$(rk_asked_answer '진전 없음')" = "후속 런 열기" ] \
      || why="${why:+$why; }진전 없음 의 답이 「후속 런 열기」 가 아닙니다"
  fi
  # A check whose entry script moved runs on the new entry only on a person's
  # 「점검 다시 돌려 넘기기」 under `5c 점검 승인`.
  if rk_judge_asked '5c 점검 승인'; then
    [ "$(rk_asked_answer '5c 점검 승인')" = "점검 다시 돌려 넘기기" ] \
      || why="${why:+$why; }5c 점검 승인 의 답이 「점검 다시 돌려 넘기기」 가 아닙니다"
  fi
  vs_check 원천기록 "$why"

  # 4d — a cause wait of a continued void run (`원인해소 <기록 이름>`,
  # `원인해소 세그먼트 <키>`, `원인해소 원인 미상`) lets the successor run open only on
  # 「원인이 풀렸음 — 새 런 열기」: judge counts the key as resolved whatever
  # its answer, so 「후속 런을 열지 않음」, or any other answer, is refused here.
  why=""
  while IFS= read -r rkey; do
    [ -n "$rkey" ] || continue
    rans=$(rk_asked_answer "$rkey")
    [ "$rans" = "원인이 풀렸음 — 새 런 열기" ] \
      || why="${why:+$why; }$rkey 의 답이 「원인이 풀렸음 — 새 런 열기」 가 아닙니다"
  done <<EOF
$(awk -F '\t' 'index($1, "원인해소 ") == 1 && !s[$1]++ { print $1 }' "$RK_ASKED")
EOF
  vs_check 원인해소 "$why"

  # 5 — every answer stands verbatim in the confirmation text.
  local qk qa
  why=""
  while IFS="$TAB" read -r qk qa || [ -n "$qk" ]; do
    [ -n "$qk" ] || continue
    case "$D_CONFIRM" in *"$qa"*) ;; *) why="${why:+$why; }$qk 의 답이 사용자 확인 문면에 없습니다" ;; esac
  done < "$RK_ASKED"
  vs_check 확인문면 "$why"

  # 6 — the roster is a subset of the previous one.
  local prost row
  prost=$(MANIFEST="$prev" manifest_design_roster_rows_anywhere)
  why=""
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    vs_in "$row" "$prost" || why="${why:+$why; }원천에 없는 설계 로스터 행: $row"
  done <<EOF
$(MANIFEST="$draft" manifest_design_roster_rows_anywhere)
EOF
  vs_check 로스터 "$why"

  # 7 — `사전 인가`, `자동 채택` and `라벨 인정` rows are the previous ones, or
  # covered. 5u is one question per (target, check) pair and its answer is the
  # option label, so a `라벨 인정` row is covered by the last answer recorded
  # under its own pair key, `5u <별칭> <체크>`, reading 「인정함」.
  # A 5x answer covers the `사전 인가` row whose `형태` is, byte for byte, the
  # shape it chose, read with the trailing ` ← 기본값` mark taken off as
  # `rk_clause_answer_label` takes it off and up to ` · 변경 범위 `: the changed
  # files follow the shape in the command and are no part of the row's `형태`.
  # The 「외부 쓰기 — <형태>」 answer covers the row of that shape the same way.
  local prows a5p a5q a77 tail la_key a5x pshape
  prows=$( { MANIFEST="$prev" rk_shape_rows; MANIFEST="$prev" manifest_autoadopt_rows_anywhere; MANIFEST="$prev" manifest_label_ack_rows; } )
  a5p=$(awk -F '\t' '$1 == "5p" { print substr($0, 4) }' "$RK_ASKED")
  a5q=$(awk -F '\t' '$1 == "5q" { print substr($0, 4) }' "$RK_ASKED")
  a5x=$(awk -F '\t' 'index($1, "5x ") == 1 { a = substr($0, length($1) + 2); m = " ← 기본값"; if (length(a) > length(m) && substr(a, length(a) - length(m) + 1) == m) a = substr(a, 1, length(a) - length(m)); p = "사전 인가 행 추가 — "; if (index(a, p) == 1) { v = substr(a, length(p) + 1); i = index(v, " · 변경 범위 "); print (i > 0 ? substr(v, 1, i - 1) : v) } q = "외부 쓰기 — "; if (index(a, q) == 1) print substr(a, length(q) + 1) }' "$RK_ASKED")
  a77=$(awk -F '\t' '$1 == "7.7 자동채택" { print substr($0, length($1) + 2) }' "$RK_ASKED")
  why=""
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    vs_in "$row" "$prows" && continue
    tail=${row#*\` | }
    case "$row" in
      '- `사전 인가`'*)
        [ -n "$a5p" ] && case "$a5p" in *"$tail"*) true ;; *) false ;; esac && continue
        pshape=$(manifest_row_fields "$row" '형태' | head -n 1)
        [ -n "$pshape" ] && [ -n "$a5x" ] && vs_in "$pshape" "$a5x" && continue ;;
      '- `자동 채택`'*)
        { [ -n "$a5q" ] && case "$a5q" in *"$tail"*) true ;; *) false ;; esac; } && continue
        { [ -n "$a77" ] && case "$a77" in *"$tail"*) true ;; *) false ;; esac; } && continue ;;
      '- `라벨 인정`'*)
        la_key="5u $(manifest_row_fields "$row" '대상' | head -n 1) $(manifest_row_fields "$row" '체크' | head -n 1)"
        [ "$(rk_asked_answer "$la_key")" = "인정함" ] && continue ;;
    esac
    why="${why:+$why; }원천에 없고 답으로 덮이지 않은 행: $row"
  done <<EOF
$( { MANIFEST="$draft" rk_shape_rows; MANIFEST="$draft" manifest_autoadopt_rows_anywhere; MANIFEST="$draft" manifest_label_ack_rows; } )
EOF
  # The seat neither asks 5u nor adds a `라벨 인정` row: a row is a
  # pre-authorization that opens the label act with no person, so in seat mode
  # a 5u key of its own is refused and the draft's rows are the previous ones
  # byte for byte, in order.
  if [ "$RK_AUTO" = "1" ]; then
    [ -n "$RK_ASKED" ] && awk -F '\t' '$1 ~ /^5u / { f = 1 } END { exit !f }' "$RK_ASKED" \
      && why="${why:+$why; }좌석은 5u 를 묻지 않습니다 — --asked 에 5u 키가 있습니다"
    [ "$(MANIFEST="$draft" manifest_label_ack_rows)" = "$(MANIFEST="$prev" manifest_label_ack_rows)" ] \
      || why="${why:+$why; }좌석은 라벨 인정 행을 바꾸지 않습니다 — 초안의 라벨 인정 행이 원천과 바이트 단위로 다릅니다"
  fi
  vs_check 행 "$why"

  # 7b — the `플러그인 허용` rows. P is the previous rows whose key is on or
  # cannot be judged now, derived again here from this call's own reading of
  # the account set; D is the draft's rows. A person's draft holds every row of
  # P byte for byte, and any other row is a default 5o confirmed for a blank.
  # The seat's draft may differ from P only where a change of the account set
  # between the render and this call explains it: each such row is named on
  # stderr and passes, and any other difference fails.
  local pa_prev pa_p pa_d pa_k pa_st pa_sc pa_dups pa_bwhy=''
  why=""
  rk_pa_judge
  pa_prev=$(MANIFEST="$prev" manifest_plugin_allow_rows)
  pa_d=$(MANIFEST="$draft" manifest_plugin_allow_rows)
  pa_p=''
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    case "$(rk_pa_state "$(rk_pa_key "$row")")" in 켬|'판정 불가'*) pa_p="$pa_p$row
" ;; esac
  done <<EOF
$pa_prev
EOF
  pa_dups=$(printf '%s\n' "$pa_d" | while IFS= read -r row; do [ -n "$row" ] && rk_pa_key "$row" && printf '\n'; done | sort | uniq -d | paste -sd, -)
  [ -z "$pa_dups" ] || why="${why:+$why; }초안에 같은 플러그인의 행이 둘 이상입니다: $pa_dups"
  if [ "$RK_AUTO" = "1" ]; then
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      vs_in "$row" "$pa_p" && continue
      pa_k=$(rk_pa_key "$row"); pa_st=$(rk_pa_state "$pa_k")
      if vs_in "$row" "$pa_prev" && [ "$pa_st" = "미설치" ]; then
        printf '플러그인 알림\t초안에 남은 미설치 행\t%s\n' "$pa_k" >&2
      else
        why="${why:+$why; }앞선 런의 행을 다시 판정한 결과로 설명되지 않는 행입니다 (지금 ${pa_st%%"$TAB"*}): $row"
      fi
    done <<EOF
$pa_d
EOF
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      vs_in "$row" "$pa_d" && continue
      pa_k=$(rk_pa_key "$row"); pa_st=$(rk_pa_state "$pa_k")
      case "$pa_st" in
        켬) printf '플러그인 알림\t초안에서 빠진 켬 행\t%s\n' "$pa_k" >&2 ;;
        *)  printf '플러그인 알림\t초안에서 빠진 판정 불가 행\t%s\t%s\n' "$pa_k" "${pa_st#*"$TAB"}" >&2 ;;
      esac
    done <<EOF
$pa_p
EOF
  else
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      vs_in "$row" "$pa_d" || why="${why:+$why; }앞선 런에서 이어 써야 할 행이 초안에 없습니다: $row"
    done <<EOF
$pa_p
EOF
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      vs_in "$row" "$pa_p" && continue
      pa_k=$(rk_pa_key "$row")
      if [ "$row" != "- \`플러그인 허용\` | 플러그인=$pa_k | 사유=킥오프 기본값" ]; then
        why="${why:+$why; }앞선 런에 없고 5o 에서 확정한 기본값의 행 모양이 아닙니다: $row"; continue
      fi
      if [ -z "$VS_BLANKS" ] && [ -z "$pa_bwhy" ]; then
        pa_bwhy=$(vs_load_blanks '앞선 런에 없는 플러그인 허용 행') || :
        if [ -n "$pa_bwhy" ]; then why="${why:+$why; }$pa_bwhy"; else VS_BLANKS="$RK_TMP/blanks.tsv"; fi
      fi
      [ -n "$VS_BLANKS" ] || continue
      pa_sc=$(PK="$pa_k" awk -F '\t' '$1 == "빈칸" && $3 == "plugin-allow" && $4 == ENVIRON["PK"] { print $2; exit }' "$VS_BLANKS")
      if [ -z "$pa_sc" ]; then why="${why:+$why; }플러그인 $pa_k 는 5o 가 보인 빈칸 행이 아닙니다"; continue; fi
      [ -n "$(rk_asked_answer "5o $pa_sc:plugin-allow=$pa_k")" ] || why="${why:+$why; }$pa_sc:plugin-allow=$pa_k 는 5o 에서 묻지 않은 값입니다"
      case " / $D_CONFIRM / " in *" / $pa_sc:plugin-allow=$pa_k / "*) ;; *) why="${why:+$why; }$pa_sc:plugin-allow=$pa_k 가 사용자 확인 문면에 없습니다" ;; esac
      pa_st=$(rk_pa_state "$pa_k")
      [ "$pa_st" = "켬" ] || why="${why:+$why; }플러그인 $pa_k 가 지금 켬이 아닙니다 (${pa_st%%"$TAB"*})"
    done <<EOF
$pa_d
EOF
  fi
  vs_check 플러그인 "$why"

  # 7c — the `계정 이전 허용` rows. Nothing is judged again, so a person's
  # draft holds every previous row byte for byte, and any other row is a
  # default 5o confirmed for a blank: that row shape, a `빈칸` row of
  # `--blank-rows` for the account, its `--asked` key and its answer in the
  # confirmation text. The seat's draft holds the previous rows exactly.
  local fa_prev fa_d fa_k fa_sc fa_dups fa_bwhy=''
  why=""
  fa_prev=$(MANIFEST="$prev" manifest_failover_allow_rows)
  fa_d=$(MANIFEST="$draft" manifest_failover_allow_rows)
  fa_dups=$(printf '%s\n' "$fa_d" | while IFS= read -r row; do [ -n "$row" ] && rk_fa_key "$row" && printf '\n'; done | sort | uniq -d | paste -sd, -)
  [ -z "$fa_dups" ] || why="${why:+$why; }초안에 같은 계정의 계정 이전 허용 행이 둘 이상입니다: $fa_dups"
  if [ "$RK_AUTO" = "1" ]; then
    [ "$fa_d" = "$fa_prev" ] \
      || why="${why:+$why; }좌석은 계정 이전 허용 행을 바꾸지 않습니다 — 초안의 행이 앞선 런과 바이트 단위로 다릅니다"
  else
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      vs_in "$row" "$fa_d" || why="${why:+$why; }앞선 런에서 이어 써야 할 계정 이전 허용 행이 초안에 없습니다: $row"
    done <<EOF
$fa_prev
EOF
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      vs_in "$row" "$fa_prev" && continue
      fa_k=$(rk_fa_key "$row")
      if [ "$row" != "- \`계정 이전 허용\` | 계정=$fa_k | 사유=킥오프 기본값" ]; then
        why="${why:+$why; }앞선 런에 없고 5o 에서 확정한 기본값의 행 모양이 아닙니다: $row"; continue
      fi
      if [ -z "$VS_BLANKS" ] && [ -z "$fa_bwhy" ]; then
        fa_bwhy=$(vs_load_blanks '앞선 런에 없는 계정 이전 허용 행') || :
        if [ -n "$fa_bwhy" ]; then why="${why:+$why; }$fa_bwhy"; else VS_BLANKS="$RK_TMP/blanks.tsv"; fi
      fi
      [ -n "$VS_BLANKS" ] || continue
      fa_sc=$(FK="$fa_k" awk -F '\t' '$1 == "빈칸" && $3 == "account-failover" && $4 == ENVIRON["FK"] { print $2; exit }' "$VS_BLANKS")
      if [ -z "$fa_sc" ]; then why="${why:+$why; }계정 $fa_k 는 5o 가 보인 빈칸 행이 아닙니다"; continue; fi
      [ -n "$(rk_asked_answer "5o $fa_sc:account-failover=$fa_k")" ] || why="${why:+$why; }$fa_sc:account-failover=$fa_k 는 5o 에서 묻지 않은 값입니다"
      case " / $D_CONFIRM / " in *" / $fa_sc:account-failover=$fa_k / "*) ;; *) why="${why:+$why; }$fa_sc:account-failover=$fa_k 가 사용자 확인 문면에 없습니다" ;; esac
    done <<EOF
$fa_d
EOF
  fi
  vs_check '계정 이전' "$why"

  # 7d — the `급한 런` row. A successor is urgent only by inheritance: a draft
  # row is taken when the previous manifest holds that same row, or when the
  # previous run's directory holds a valid urgency marker (a person's mid-run
  # mark, which the renderer turns into a row with the source `이어받음`).
  local ur_prev ur_d ur_prd
  why=""
  ur_prev=$(MANIFEST="$prev" manifest_urgent_rows)
  ur_d=$(MANIFEST="$draft" manifest_urgent_rows)
  if [ -n "$ur_d" ] && [ "$ur_d" != "$ur_prev" ]; then
    ur_prd=$(rundir_of_run_id "$RK_PREV" 2>/dev/null) || ur_prd=""
    if [ -z "$ur_prd" ] || [ -z "$(run_urgent_source "$ur_prd")" ]; then
      why="초안의 급한 런 행이 앞선 런에 없고, 앞선 런 디렉터리에 유효한 급함 표지 파일도 없습니다: $ur_d"
    fi
  fi
  vs_check '급한 런' "$why"

  # 8 — the interview row: exactly one when the draft plan holds a design or a
  # visual step (the stages that read the record), none when both are out, and
  # the previous row with only its path renamed.
  local dplan hasd hasiv piv div want niv
  dplan=$(MANIFEST="$draft" manifest_plan_json)
  hasd=$(printf '%s' "$dplan" | jq -r '[.steps[]? | select(type == "object" and .skill == "design")] | length' 2>/dev/null)
  hasiv=$(printf '%s' "$dplan" | jq -r '[.steps[]? | select(type == "object" and (.skill == "design" or .skill == "visual"))] | length' 2>/dev/null)
  piv=$(MANIFEST="$prev" rk_interview_rows); div=$(MANIFEST="$draft" rk_interview_rows)
  niv=$(printf '%s' "$div" | grep -c . || true)
  why=""
  if [ "${hasiv:-0}" -ge 1 ]; then
    # A previous manifest with neither a row nor a file judges its lineage
    # again, so a link that changed after the draft was drawn fails here.
    if [ -z "$piv" ] && [ ! -e "$pbase/docs/pipeline-run/$pid.interview.md" ]; then
      MANIFEST="$prev" RK_BASE="$pbase" RK_PREV="$pid" rk_iv_resolve "$hasiv"
      [ -z "$RK_IV_WHY" ] || why=$RK_IV_WHY
      piv=$RK_IV_ROW
    fi
    if [ -n "$why" ]; then :
    elif [ "${niv:-0}" != "1" ]; then why="설계나 시각 단계가 남는데 인터뷰 행이 ${niv:-0}개입니다"
    else
      want=$(printf '%s' "$piv" | awk -v p="docs/pipeline-run/$D_ID.interview.md" '{ sub(/인터뷰 기록=[^|]*\|/, "인터뷰 기록=" p " |"); print }')
      [ -n "$piv" ] && [ "$div" = "$want" ] || why="인터뷰 행이 원천 행에서 경로만 새 런으로 바꾼 것이 아닙니다"
    fi
  else
    [ "${niv:-0}" = "0" ] || why="설계·시각 단계가 모두 빠졌는데 인터뷰 행이 남았습니다"
  fi
  vs_check 인터뷰 "$why"

  # 9 — re-asked pre-authorization belongs to a confirmed added target.
  why=""
  if [ -n "$a5p$a5q" ] && ! awk -F '\t' '$1 ~ /^대상추가 / { f = 1 } END { exit !f }' "$RK_ASKED"; then
    why="5p·5q 답이 있는데 확인된 대상 추가가 없습니다"
  fi
  # A 5u answer is asked again for an added target or for a target whose
  # cutpoint 7.7 raised to a merge or above, and for nothing else: every
  # `5u <별칭> <체크>` key needs a `대상추가 <별칭>` or `7.7 절단점 <별칭>` key
  # for the same alias, compared whole.
  local la_bare=""
  [ -n "$RK_ASKED" ] && la_bare=$(awk -F '\t' '
    $1 ~ /^(대상추가|7\.7 절단점) / { a = $1; sub(/^(대상추가|7\.7 절단점) /, "", a); ok[a] = 1; next }
    $1 ~ /^5u / { a = substr($1, 4); sub(/ .*/, "", a); n++; t[n] = a }
    END { for (i = 1; i <= n; i++) if (!(t[i] in ok)) print t[i] }' "$RK_ASKED" | sort -u | tr '\n' ' ')
  if [ -n "$la_bare" ]; then
    why="${why:+$why; }5u 답이 있는데 그 대상의 확인된 대상 추가도 7.7 절단점 답도 없습니다: ${la_bare% }"
  fi
  vs_check 대상추가 "$why"

  # 10 — the deadline keeps the interval, unless 5e was asked. Then the draft's
  # deadline is the instant the answer was resolved to (`5e 값`), compared as an
  # instant: the answer itself may be a relative form no draft can equal.
  local a5e v5e pe pk de dk ve
  a5e=$(rk_asked_answer '5e'); v5e=$(rk_asked_answer '5e 값')
  why=""
  if [ -n "$a5e" ] || [ -n "$v5e" ]; then
    de=$(rk_wide_instant "$D_DL"); ve=$(rk_wide_instant "$v5e")
    if [ -z "$a5e" ]; then why="5e 값은 있는데 5e 답이 없습니다"
    elif [ -z "$v5e" ]; then why="5e 를 물었는데 해석한 마감(5e 값)이 없습니다"
    elif [ -z "$de" ] || [ -z "$ve" ]; then why="마감이나 5e 값을 시각으로 읽지 못했습니다"
    elif [ "$de" != "$ve" ]; then why="5e 를 물었는데 마감이 그 답을 해석한 시각이 아닙니다"
    fi
  elif [ "$RK_AUTO" = "1" ]; then
    # The seat's deadline is the previous interval, or the consent row's
    # length — what the kickoff helper's `--carry --auto` falls back to — both
    # measured from the draft's kickoff. A previous deadline the reader cannot
    # place does not fail first: the length still decides.
    local plen lsec
    pe=$(rk_wide_instant "$P_DL"); pk=$(rk_wide_instant "$P_KAT")
    de=$(rk_wide_instant "$D_DL"); dk=$(rk_wide_instant "$D_KAT")
    plen=$(MANIFEST="$prev" manifest_rekick_rows | head -n 1)
    plen=$(manifest_row_fields "$plen" '길이' | head -n 1)
    lsec=""; [ -n "$plen" ] && lsec=$(dr_duration_seconds "$plen" 2>/dev/null)
    if [ -z "$de" ] || [ -z "$dk" ]; then why="초안의 마감이나 킥오프 일시를 시각으로 읽지 못했습니다"
    elif [ -n "$pe" ] && [ -n "$pk" ] && [ $((de - dk)) = $((pe - pk)) ]; then :
    elif [ -n "$lsec" ] && [ $((de - dk)) = "$lsec" ]; then :
    else why="마감 간격이 원천 간격과도 재킥오프 행의 길이와도 다릅니다 ($((de - dk)))"
    fi
  else
    pe=$(rk_wide_instant "$P_DL"); pk=$(rk_wide_instant "$P_KAT")
    de=$(rk_wide_instant "$D_DL"); dk=$(rk_wide_instant "$D_KAT")
    if [ -z "$pe" ] || [ -z "$pk" ] || [ -z "$de" ] || [ -z "$dk" ]; then why="마감이나 킥오프 일시를 시각으로 읽지 못했습니다"
    elif [ $((de - dk)) != $((pe - pk)) ]; then why="마감 간격이 원천과 다릅니다 ($((de - dk)) ≠ $((pe - pk)))"
    fi
  fi
  vs_check 마감 "$why"

  # 11·12 — no design step means no design required; no broken dependency.
  why=""
  if [ "${hasd:-0}" = "0" ] && [ "$(printf '%s' "$dplan" | jq -r '.design_required' 2>/dev/null)" = "true" ]; then
    why="설계 단계가 없는데 design_required 가 true 입니다"
  fi
  vs_check 설계 "$why"
  why=""
  printf '%s' "$dplan" | jq -e '[.steps[]? | select(type == "object")] as $s | ([$s[] | (.depends_on // [])[]] - [$s[].id] | length) == 0' >/dev/null 2>&1 \
    || why="지운 단계를 가리키는 depends_on 이 있습니다"
  vs_check 의존 "$why"

  # The new authorization block, when given.
  if [ -n "$RK_GRANT_BLOCK" ]; then
    local gid gcut dmax gf gv
    gid=$(sed -n 's/^## 인가 //p' "$RK_GRANT_BLOCK" | head -n 1 | sed 's/[[:space:]]*$//')
    why=""
    [ "$gid" = "$D_ID" ] || why="${why:+$why; }블록 id($gid)가 새 런 id($D_ID)가 아닙니다"
    for gf in '인가 일시' '종료 지점' '권한 절단점' '말단 행위 상한' '직렬 웨이브 고지' \
              '시각 정합 마커' '사용자 확인 문면' '설계 문서 전체 sha256' '보고서'; do
      gv=$(awk -v k="$gf" 'index($0, "**" k "**: ") == 1 { print substr($0, length(k) + 7); exit }' "$RK_GRANT_BLOCK")
      [ -n "$gv" ] || why="${why:+$why; }블록에 $gf 가 없습니다"
    done
    gcut=$(awk 'index($0, "**권한 절단점**: ") == 1 { print substr($0, length("권한 절단점") + 7); exit }' "$RK_GRANT_BLOCK")
    dmax=$(rk_cut_max "$(MANIFEST="$draft" manifest_targets)")
    [ -n "$gcut" ] && [ "$gcut" = "$(MANIFEST="$draft" manifest_field '인가' '런 최대 절단점')" ] && [ "$gcut" = "$dmax" ] \
      || why="${why:+$why; }권한 절단점이 초안의 런 최대 절단점·대상 절단점의 최댓값과 다릅니다"
    for gf in '종료 지점:인가' '사용자 확인 문면:런 정체' '설계 문서 전체 sha256:요소'; do
      gv=$(awk -v k="${gf%%:*}" 'index($0, "**" k "**: ") == 1 { print substr($0, length(k) + 7); exit }' "$RK_GRANT_BLOCK")
      [ "$gv" = "$(MANIFEST="$draft" manifest_field "${gf#*:}" "${gf%%:*}")" ] \
        || why="${why:+$why; }${gf%%:*} 가 초안과 다릅니다"
    done
    vs_check 인가블록 "$why"
  fi

  # 13 — the adoption rows: inside `## 인가`, one per segment, naming the
  # previous run, and each the row a candidate derived again here, on the same
  # branch and over the draft's targets, would make. A person answered each
  # candidate with one of its two labels and the row stands exactly where the
  # answer took it — `이어받기 — …` and `다시 하기 — …`, or for a candidate
  # carrying `미입양=PR들여오기` `이어받기 — …` and `그대로 두기 — …`, a redo
  # answer refused; the seat asked no adoption question and wrote a subset of
  # the candidates.
  local arows ain aout cands akey arow cline cb cw cn ch aans take redo
  why=""
  arows=$(MANIFEST="$draft" manifest_adoption_rows)
  ain=$(awk '/^## / { sec = $0; next } sec == "## 인가" && /^- `세그먼트 입양`/' "$draft")
  [ "$arows" = "$ain" ] || why="${why:+$why; }## 인가 밖에 세그먼트 입양 행이 있습니다"
  rk_prev_paths
  cands=$(MANIFEST="$prev"; rk_graph_compute; rk_adopt_candidates "$(MANIFEST="$draft" manifest_targets)" full)
  while IFS= read -r arow; do
    [ -n "$arow" ] || continue
    akey=$(manifest_row_fields "$arow" '세그먼트' | head -n 1)
    [ "$(printf '%s\n' "$arows" | { grep -F -- "| 세그먼트=$akey |" || true; } | grep -c .)" = "1" ] \
      || why="${why:+$why; }세그먼트 $akey 의 입양 행이 하나가 아닙니다"
    [ "$(manifest_row_fields "$arow" '출처 런' | head -n 1)" = "$pid" ] \
      || why="${why:+$why; }세그먼트 $akey 의 입양 행이 원천 런 $pid 를 출처로 적지 않습니다"
    cline=$(printf '%s\n' "$cands" | awk -F '\t' -v k="$akey" '$1 == "입양후보" && $2 == k')
    if [ -z "$cline" ]; then why="${why:+$why; }세그먼트 $akey 는 지금 다시 유도한 입양 후보가 아닙니다"; continue; fi
    IFS="$TAB" read -r _ _ cb cw cn ch _ <<EOF
$cline
EOF
    [ "$arow" = "$(RK_PREV=$pid rk_adopt_row "$akey" "$cb" "$cw" "$cn")" ] \
      || why="${why:+$why; }세그먼트 $akey 의 입양 행이 다시 유도한 행과 다릅니다"
  done <<EOF
$arows
EOF
  # The `머지 입양` rows, on the same terms by kind: inside `## 인가`, one per
  # segment, naming the previous run, and each the row a `머지입양후보` line
  # derived again here makes. One whose candidate carries a fix worktree
  # stands only beside that segment's `세그먼트 입양` row, and one whose
  # candidate carries none stands only without it. The target it names keeps,
  # in the draft, what the driver's manifest check takes for such a row: a
  # `리뷰 정책 상한` other than `리뷰없음`, and a cutpoint of `머지`, `배포` or
  # `머지후착수`. A person's re-kickoff may lower a carried cutpoint at the hook
  # check, or fill a ceiling the source left empty with `리뷰없음` from a
  # confirmed blank row, and this check is the last one before the source is
  # closed in favour of a run that check would refuse. The rest of what that
  # check reads off adoption rows is left to the check itself, run over the
  # whole draft below.
  local mrows min mrow mkey mline mpr mm mh mw mt mcut mceil
  mrows=$(MANIFEST="$draft" manifest_merge_adoption_rows)
  min=$(awk '/^## / { sec = $0; next } sec == "## 인가" && /^- `머지 입양`/' "$draft")
  [ "$mrows" = "$min" ] || why="${why:+$why; }## 인가 밖에 머지 입양 행이 있습니다"
  while IFS= read -r mrow; do
    [ -n "$mrow" ] || continue
    mkey=$(manifest_row_fields "$mrow" '세그먼트' | head -n 1)
    [ "$(printf '%s\n' "$mrows" | { grep -F -- "| 세그먼트=$mkey |" || true; } | grep -c .)" = "1" ] \
      || why="${why:+$why; }세그먼트 $mkey 의 머지 입양 행이 하나가 아닙니다"
    [ "$(manifest_row_fields "$mrow" '출처 런' | head -n 1)" = "$pid" ] \
      || why="${why:+$why; }세그먼트 $mkey 의 머지 입양 행이 원천 런 $pid 를 출처로 적지 않습니다"
    mt=$(manifest_row_fields "$mrow" '대상' | head -n 1)
    mceil=$(MANIFEST="$draft" target_field "$mt" '리뷰 정책 상한')
    [ "$mceil" != "리뷰없음" ] \
      || why="${why:+$why; }세그먼트 $mkey 의 머지 입양 대상 $mt 의 리뷰 정책 상한이 「리뷰없음」입니다 — 입양 세그먼트는 선리뷰후머지로 풀리므로 그 대상에는 둘 수 없습니다"
    mcut=$(MANIFEST="$draft" target_field "$mt" '절단점')
    case "$(cutpoint_token "$mcut" 2>/dev/null || true)" in
      머지|배포|머지후착수) : ;;
      *) why="${why:+$why; }세그먼트 $mkey 의 머지 입양 대상 $mt 의 절단점이 「${mcut}」입니다 — 머지 입양은 절단점이 「머지」·「배포」·「머지후착수」 인 대상에만 둡니다" ;;
    esac
    mline=$(printf '%s\n' "$cands" | awk -F '\t' -v k="$mkey" '$1 == "머지입양후보" && $2 == k')
    if [ -z "$mline" ]; then why="${why:+$why; }세그먼트 $mkey 는 지금 다시 유도한 머지 입양 후보가 아닙니다"; continue; fi
    IFS="$TAB" read -r _ _ mpr mm mh mw <<EOF
$mline
EOF
    [ "$mrow" = "$(RK_PREV=$pid MANIFEST="$prev" rk_merge_adopt_row "$mkey" "$(MANIFEST="$prev" manifest_row_fields "$(MANIFEST="$prev" rk_merge_src_row "$mkey")" '대상' | head -n 1)" "$mpr" "$mm" "$mh")" ] \
      || why="${why:+$why; }세그먼트 $mkey 의 머지 입양 행이 다시 유도한 행과 다릅니다"
    if [ -n "$mw" ]; then
      printf '%s\n' "$arows" | { grep -F -- "| 세그먼트=$mkey |" || true; } | grep -q . \
        || why="${why:+$why; }세그먼트 $mkey 의 머지 입양 행은 수정 브랜치 입양 행 없이 설 수 없습니다"
    else
      ! printf '%s\n' "$arows" | { grep -F -- "| 세그먼트=$mkey |" || true; } | grep -q . \
        || why="${why:+$why; }세그먼트 $mkey 의 머지 입양 후보에는 수정 브랜치가 없는데 세그먼트 입양 행이 있습니다"
    fi
  done <<EOF
$mrows
EOF
  # A fix branch taken over beside a merged request carries its `머지 입양` row.
  while IFS="$TAB" read -r _ mkey _ _ _ mw; do
    [ -n "$mkey" ] && [ -n "$mw" ] || continue
    if printf '%s\n' "$arows" | { grep -F -- "| 세그먼트=$mkey |" || true; } | grep -q . \
       && ! printf '%s\n' "$mrows" | { grep -F -- "| 세그먼트=$mkey |" || true; } | grep -q .; then
      why="${why:+$why; }세그먼트 $mkey 의 수정 브랜치 입양 행 옆에 머지 입양 행이 없습니다"
    fi
  done <<EOF
$(printf '%s\n' "$cands" | awk -F '\t' '$1 == "머지입양후보"')
EOF
  # A source that met every termination clause is re-kicked only to adopt a
  # segment it left unmerged: a draft that adopts none of its segments would
  # run the remaining graph of a finished run again.
  if rk_clauses_all_met "$(MANIFEST="$prev" rk_clause_states "$RK_PL")" \
    && ! printf '%s\n%s\n' "$arows" "$mrows" | awk -v p="$pid" '
        { n = split($0, a, / [|] /); for (i = 2; i <= n; i++) if (a[i] == "출처 런=" p) f = 1 }
        END { exit !f }'; then
    why="${why:+$why; }원천 런 $pid 은 완료 기준을 모두 채웠습니다 — 이어받는 세그먼트가 없는 초안은 받지 않습니다"
  fi
  if [ "$RK_AUTO" = "1" ]; then
    awk -F '\t' '$1 ~ /^입양 / { f = 1 } END { exit !f }' "$RK_ASKED" \
      && why="${why:+$why; }좌석은 입양을 묻지 않습니다 — --asked 에 입양 키가 있습니다"
  else
    local atail keep
    while IFS="$TAB" read -r _ akey cb cw cn ch atail; do
      [ -n "$akey" ] || continue
      take=$(rk_adopt_take_label "$akey" "$cn" "$cb" "$ch"); redo=$(rk_adopt_redo_label "$akey" "$cn")
      # A candidate the new run's planning act would bring in as done is not
      # done again: its second answer is to leave it, and a redo is refused.
      keep=''
      case "$TAB$atail$TAB" in *"${TAB}미입양=PR들여오기${TAB}"*) keep=$(rk_adopt_keep_label "$akey" "$cn") ;; esac
      aans=$(rk_asked_answer "입양 $akey")
      arow=$(printf '%s\n' "$arows" | { grep -F -- "| 세그먼트=$akey |" || true; } | head -n 1)
      if [ -z "$aans" ]; then why="${why:+$why; }입양 후보 $akey 에 답이 없습니다"
      elif [ "$aans" = "$take" ]; then [ -n "$arow" ] || why="${why:+$why; }입양 $akey 의 답이 이어받기인데 입양 행이 없습니다"
      elif [ -n "$keep" ] && [ "$aans" = "$redo" ]; then why="${why:+$why; }입양 $akey 는 PR 절단점의 열린 PR 이라 다시 하기를 받지 않습니다 — 이어받기 또는 그대로 두기"
      elif [ -n "$keep" ] && [ "$aans" = "$keep" ]; then [ -z "$arow" ] || why="${why:+$why; }입양 $akey 의 답이 그대로 두기인데 입양 행이 있습니다"
      elif [ -z "$keep" ] && [ "$aans" = "$redo" ]; then [ -z "$arow" ] || why="${why:+$why; }입양 $akey 의 답이 다시 하기인데 입양 행이 있습니다"
      else why="${why:+$why; }입양 $akey 의 답이 두 라벨 어느 것과도 같지 않습니다"
      fi
    done <<EOF
$(printf '%s\n' "$cands" | awk -F '\t' '$1 == "입양후보"')
EOF
    # A merged request with no fix branch is asked on its own: take or redo.
    # One with a fix branch rides the answer to that branch's question above.
    while IFS="$TAB" read -r _ akey cn mm _ mw; do
      [ -n "$akey" ] && [ -z "$mw" ] || continue
      take=$(rk_merge_adopt_take_label "$akey" "$cn" "$mm"); redo=$(rk_adopt_redo_label "$akey" "$cn")
      aans=$(rk_asked_answer "입양 $akey")
      arow=$(printf '%s\n' "$mrows" | { grep -F -- "| 세그먼트=$akey |" || true; } | head -n 1)
      if [ -z "$aans" ]; then why="${why:+$why; }입양 후보 $akey 에 답이 없습니다"
      elif [ "$aans" = "$take" ]; then [ -n "$arow" ] || why="${why:+$why; }입양 $akey 의 답이 이어받기인데 머지 입양 행이 없습니다"
      elif [ "$aans" = "$redo" ]; then [ -z "$arow" ] || why="${why:+$why; }입양 $akey 의 답이 다시 하기인데 머지 입양 행이 있습니다"
      else why="${why:+$why; }입양 $akey 의 답이 두 라벨 어느 것과도 같지 않습니다"
      fi
    done <<EOF
$(printf '%s\n' "$cands" | awk -F '\t' '$1 == "머지입양후보"')
EOF
    while IFS= read -r akey; do
      [ -n "$akey" ] || continue
      printf '%s\n' "$cands" | awk -F '\t' -v k="$akey" '($1 == "입양후보" || $1 == "머지입양후보") && $2 == k { f = 1 } END { exit !f }' \
        || why="${why:+$why; }입양 $akey 는 입양 후보가 아닌 세그먼트의 키입니다"
    done <<EOF
$(awk -F '\t' '$1 ~ /^입양 / { print substr($1, length("입양 ") + 1) }' "$RK_ASKED" | awk '!seen[$0]++')
EOF
  fi
  # A draft that carries an adoption row goes through the driver's own manifest
  # check as a whole, on both paths. The clauses above only name the common
  # refusals; the driver reads adoption rows against the rest of the manifest
  # too — with no design document, every implementation step but one must be
  # named by an adoption row — and a draft that loses a row here, because its
  # segment derived no candidate or was answered `다시 하기`, would otherwise
  # pass this last check before 7.8 and be refused on the new run's first gate
  # call.
  if [ -n "$arows$mrows" ]; then
    rk_check_manifest "$draft" \
      || why="${why:+$why; }입양 행을 실은 초안이 드라이버의 매니페스트 검사를 통과하지 않습니다 — $(sed -n 's/^.*\[run\]\[stop\] //p' "$RK_TMP/check.err" | tail -n 1)"
  fi
  vs_check 입양 "$why"

  # 13b — the `강제 표면 승인` rows: right under the adoption row of their
  # segment and nowhere else, and under each adoption row exactly the rows
  # rk_sa_rows derives again here over the previous manifest, the previous
  # ledger and this call's `--asked` file. A row only the draft holds is
  # refused — a new approval stands only on a person's `강제 표면 <seg>`
  # answer, which the seat's link never carries.
  local sa_all sa_blk sa_exp sa_act sa_saved
  why=""
  if [ "$RK_AUTO" = "1" ]; then
    awk -F '\t' '$1 ~ /^강제 표면 / { f = 1 } END { exit !f }' "$RK_ASKED" \
      && why="${why:+$why; }좌석은 강제 표면 승인을 묻지 않습니다 — --asked 에 강제 표면 키가 있습니다"
  else
    while IFS= read -r akey; do
      [ -n "$akey" ] || continue
      printf '%s\n' "$arows" | { grep -F -- "| 세그먼트=$akey |" || true; } | grep -q . \
        || why="${why:+$why; }강제 표면 $akey 는 입양 행이 없는 세그먼트의 키입니다"
    done <<EOF
$(awk -F '\t' '$1 ~ /^강제 표면 / { print substr($1, length("강제 표면 ") + 1) }' "$RK_ASKED" | awk '!seen[$0]++')
EOF
  fi
  sa_all=$(MANIFEST="$draft" manifest_surface_approval_rows)
  # A `머지 입양` row between an adoption row and its approvals keeps the block.
  sa_blk=$(awk '
      /^## / { sec = $0; inb = 0; next }
      sec == "## 인가" && /^- `세그먼트 입양`/ { inb = 1; next }
      sec == "## 인가" && inb && /^- `머지 입양`/ { next }
      sec == "## 인가" && inb && /^- `강제 표면 승인`/ { print; next }
      { inb = 0 }' "$draft")
  [ "$sa_all" = "$sa_blk" ] || why="${why:+$why; }입양 행 바로 아래가 아닌 강제 표면 승인 행이 있습니다"
  sa_saved="${MANIFEST:-}"
  MANIFEST="$prev"
  while IFS= read -r arow; do
    [ -n "$arow" ] || continue
    akey=$(manifest_row_fields "$arow" '세그먼트' | head -n 1)
    : > "$RK_TMP/vs.sa.exp"
    cline=$(printf '%s\n' "$cands" | awk -F '\t' -v k="$akey" '$1 == "입양후보" && $2 == k')
    if [ -n "$cline" ]; then
      IFS="$TAB" read -r _ _ cb cw cn ch _ <<EOF
$cline
EOF
      if ! rk_sa_rows "$akey" "$cb" "$cw" "$ch" "$(MANIFEST="$draft" manifest_targets)" "$RK_TMP/vs.sa.exp" "$RK_TMP/vs.sa.notes"; then
        why="${why:+$why; }$RK_SA_WHY"; continue
      fi
    fi
    sa_exp=$(cat "$RK_TMP/vs.sa.exp")
    sa_act=$(RA_ROW="$arow" awk '
        /^## / { sec = $0; inb = 0; next }
        sec == "## 인가" && $0 == ENVIRON["RA_ROW"] { inb = 1; next }
        sec == "## 인가" && inb && /^- `머지 입양`/ { next }
        sec == "## 인가" && inb && /^- `강제 표면 승인`/ { print; next }
        { inb = 0 }' "$draft")
    [ "$sa_act" = "$sa_exp" ] \
      || why="${why:+$why; }세그먼트 $akey 의 강제 표면 승인 행이 다시 유도한 행과 다릅니다"
  done <<EOF
$arows
EOF
  MANIFEST="$sa_saved"
  vs_check 강제표면 "$why"

  # Last — the previous files measured again, against the provenance row.
  why=""
  [ "$(rk_sha "$RK_POS2")" = "$RK_XSHA" ] || why="${why:+$why; }이전 매니페스트가 바뀌었습니다"
  [ "$(rk_sha "$pgrant")" = "$RK_XGSHA" ] || why="${why:+$why; }이전 인가 기록이 바뀌었습니다"
  vs_check 원천해시 "$why"

  if [ -z "$VS_FAILED" ]; then printf '판정\t통과\n'; exit 0; fi
  printf '판정\t실패\t%s\n' "$VS_FAILED"
  exit 1
}

# ---------------------------------------------------------------------------
# adopt — the candidate lines, read-only.
# ---------------------------------------------------------------------------
rk_adopt() {
  rk_prev_paths
  MANIFEST=$(rk_copy "$RK_PM" prev.plan.md) || rk_fail "원천 매니페스트를 읽을 수 없습니다: $RK_PM"
  rk_not_reviewer
  [ "$(rk_sha "$MANIFEST")" = "$RK_XSHA" ] \
    || rk_fail "원천 매니페스트가 검증한 해시와 다릅니다 — 검증 뒤에 바뀐 파일은 이어받지 않습니다"
  rk_graph_compute
  [ -n "$G_PLAN" ] || rk_fail "원천 매니페스트의 실행 계획을 읽지 못했습니다"
  local trows
  if [ -n "$RK_TARGETS" ]; then trows=$(grep -E '^- `target`' "$RK_TARGETS" 2>/dev/null || true); else trows=$(manifest_targets); fi
  rk_adopt_candidates "$trows" full > "$RK_TMP/adopt.out"
  printf 'cc-rekick v1\n'
  cat "$RK_TMP/adopt.out"
  exit 0
}

# ---------------------------------------------------------------------------
# mark-urgent — writes a running run's urgency marker.
# ---------------------------------------------------------------------------
# rk_mark_say <판정> <id> [<고지>...] — the verdict line and its notice lines.
rk_mark_say() {
  local v="$1" id="$2" n
  shift 2
  printf 'cc-rekick v1\n판정\t%s\t%s\n' "$v" "$id"
  for n in "$@"; do printf '고지\t%s\n' "$n"; done
  exit 0
}

# rk_mark_existing <id> <marker> — the verdict for a marker that is already
# there: `이미` with its source when it reads as urgent, else `거부` with its
# path, so a person removes it and calls again.
rk_mark_existing() {
  local id="$1" f="$2" src
  src=$(run_urgent_source "$(dirname "$f")")
  if [ -n "$src" ]; then
    rk_mark_say 이미 "$id" "이 런은 이미 급한 런입니다(출처=${src})"
  fi
  rk_mark_say 거부 "$id" "급함 표지 자리에 급함으로 읽히지 않는 파일이 있습니다 — 그 파일을 지우고 다시 부르십시오: $f"
}

rk_mark_urgent() {
  # mark-urgent --run <id> — mark a running run urgent from a person's
  # interactive session. The run directory is found by `rundir_of_run_id`
  # alone (the session index and `session-lineage` are not read: a run waiting
  # on a usage limit is usually one another session opened). Refused, writing
  # nothing, when the id is not `<8 digits>-<8 hex>`, its directory is missing,
  # its `done` is non-empty, or its pinned router copy predates urgency (no
  # line starting with `def rt_urgent(`) — a mark such a run never reads is not
  # reported as made. An existing marker is classified, never overwritten. The
  # marker is written to a temp file and moved without overwriting; a move that
  # lost to an earlier writer classifies that writer's file.
  local id="$RK_MARK_RUN" rd f pin tmp
  printf '%s' "$id" | grep -qE '^[0-9]{8}-[0-9a-f]{8}$' \
    || rk_mark_say 거부 "$id" "런 id 의 꼴이 아닙니다 — <8자리 날짜>-<16진 8자리> 입니다"
  rd=$(rundir_of_run_id "$id" 2>/dev/null) || rd=""
  [ -n "$rd" ] && [ -d "$rd" ] || rk_mark_say 거부 "$id" "그 런의 런 디렉터리가 없습니다: ${rd:--}"
  [ ! -s "$rd/done" ] || rk_mark_say 거부 "$id" "그 런은 이미 끝났습니다(done 이 있습니다): $rd/done"
  pin="$rd/plugin/cc-cmds/orchestrator/route.sh"
  if [ ! -f "$pin" ] || ! grep -q '^def rt_urgent(' "$pin" 2>/dev/null; then
    rk_mark_say 거부 "$id" "이 런은 급함을 읽지 않는 이전 플러그인 사본으로 돌아 표시가 효과를 내지 않습니다: $pin"
  fi
  f="$rd/urgent"
  if [ -e "$f" ] || [ -L "$f" ]; then rk_mark_existing "$id" "$f"; fi
  tmp="$rd/urgent.tmp.$$"
  printf 'cc-run-urgent v1\n출처=사람\n시각=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$tmp" 2>/dev/null \
    || { rm -f "$tmp" 2>/dev/null; rk_mark_say 거부 "$id" "급함 표지의 임시 파일을 쓰지 못했습니다: $tmp"; }
  mv -n "$tmp" "$f" 2>/dev/null || :
  if [ -e "$tmp" ]; then
    rm -f "$tmp" 2>/dev/null || :
    [ -e "$f" ] || [ -L "$f" ] || rk_mark_say 거부 "$id" "급함 표지를 제자리로 옮기지 못했습니다: $f"
    rk_mark_existing "$id" "$f"
  fi
  rk_mark_say 표시함 "$id" "이 런의 다음 라우터 판정부터 급한 런으로 판정합니다: $f"
}

case "$RK_MODE" in
  mark-urgent)      rk_mark_urgent ;;
  adopt)            rk_adopt ;;
  detect)           rk_detect ;;
  await)            rk_await ;;
  judge)            rk_judge ;;
  stub-basis)       rk_stub_basis ;;
  hold)             rk_hold ;;
  verify)           rk_verify ;;
  graph)            rk_graph ;;
  render-manifest)  rk_render_manifest ;;
  render-interview) rk_render_interview ;;
  verify-subset)    rk_verify_subset ;;
esac
