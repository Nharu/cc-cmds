#!/usr/bin/env python3
"""Measure how much of an unattended stage lead's read-only request chains could
have been batched into fewer requests.

    measure-read-chains.py --runs-root DIR [--since YYYY-MM-DD] [--until YYYY-MM-DD]
                           [--min-plugin-version X.Y.Z] [--max-plugin-version X.Y.Z]
                           [--names-file FILE] [--audit-findings FILE ...]
                           [--baseline-write solo|discuss=FILE]
                           [--json [--sample N --seed S] [--out FILE]]
    measure-read-chains.py --runs-root DIR --judge [--window CHANGE=FILE ...]
                           [--baseline FILE] [--audit-findings FILE ...]
                           [--released discuss-lead=X.Y.Z@YYYY-MM-DD]
                           [--as-of YYYY-MM-DD] [--json [--out FILE]]
    measure-read-chains.py --runs-root DIR --min-plugin-version X.Y.Z
                           --window-write solo-read-v3=FILE
    measure-read-chains.py --render FILE [--samples]
    measure-read-chains.py --agreement VERDICTS FILE [FILE ...]

This is NOT a gate. Nothing here passes or fails a change; the output is a
measurement a person reads to decide whether stage leads should be told to
batch their independent reads. `make test` runs this script against synthetic
fixtures only, never against real run history.

What it reads, under `--runs-root` (REQUIRED, no default pointing at a real
home directory — a default would let the fixture test pass on a machine that
happens to hold run history):

  run directory    every directory directly under the root that holds both a
                   `ledger-path` file and a `log/` directory; any other entry
                   is skipped and counted. `started-at` (epoch seconds) gives
                   the run's UTC date for `--since` and `--until` (both
                   inclusive); a run without a readable one is skipped by
                   either. `plugin/cc-cmds/.claude-plugin/plugin.json` gives the
                   plugin version for `--min-plugin-version` (that version and
                   above) and `--max-plugin-version` (below that version, the
                   version itself excluded); a run without one is skipped by
                   either. `--names-file` names the runs to read,
                   one directory name per line (surrounding whitespace and
                   blank lines ignored); every other run is skipped and
                   counted, and it narrows the other filters, never widens
                   them. A name with no directory under the root is a usage
                   error. `dispatch-prompt/` gives a design stage its arm:
                   the run's files there naming `design-solo-unattended` only
                   make it `design/solo`, naming `design-discuss-unattended`
                   only make it `design/discuss`, and naming both or neither
                   make it `design/미상`.
  attempt log      `log/<stage>#<attempt>.json`, the stage session's stream
                   (one JSON object per line). Routing-shift logs
                   (`shift-<n>.json`) are not stage attempts and are not read.
  run ledger       the file `ledger-path` names. Its `- `stage-result`` rows
                   give each `세션 id` its `종류`. A log is joined to a row by
                   the `session_id` its stream carries; when one session id has
                   rows of several kinds, the row whose `스테이지` and `실행
                   버전` match the log's name decides. A log with no row is
                   counted under `unclassified`. The same rows give each
                   attempt its `종단 부류` (below, distributions).
  manifest         `<run directory name>.plan.md` beside the ledger; its
                   `**설계 문서**:` line names the design document the audit
                   findings are mapped by.
  halt records     every file under the run's `halt/` and its subdirectories.

Requests, calls and chains. Only the lead's records count — a record without a
`parent_tool_use_id`; a member's records enter no chain figure and no source
text. They enter the delegate figures below and nothing else.

  request          a distinct assistant `message.id` of the lead, ordered by
                   the line its id first appears on. Its calls are the
                   `tool_use` blocks of every record carrying that id.
  read-only call   a `Read`, `Grep` or `Glob` call; or a `Bash` call whose
                   command, split with `shlex.split`, has a first word ending
                   in `/orchestrator/gate.sh` and either the second word `exec`
                   with `--surface 읽기` (or `--surface=읽기`) before the first
                   `--`, or the second word `snapshot`; or a gate `exec`
                   whose first word after the first `--` ends in
                   `/orchestrator/lead-read-set.sh` and whose next word is
                   `bundle`, whatever its surface — the lead read set helper
                   only writes the lead's phase files under the run directory,
                   so its call counts as a read. A command that cannot be
                   split is not read-only.
  read-only request  a request with at least one call, every one read-only. A
                   request with no call, or with any other call, breaks a
                   chain.
  chain            a maximal run of consecutive read-only requests, counted
                   only when it is at least 3 long.

Dependency (mechanical). Every call of the second and later requests of a
chain is judged; the first request's calls are not.

  tokens           `Read`: `file_path` (path) and, when the integer `offset` is
                   above 1, a line range carrying that `file_path` — `offset`
                   to `offset + limit - 1` when `limit` is a positive integer,
                   else the one line `offset`. `Grep`: `pattern` and `glob`
                   (string) and `path` (path). `Glob`: `pattern` (string) and
                   `path` (path). A gate `exec` read: the words after the
                   first `--` except the first of them and those starting with
                   `-` — a word holding `/` is a path, any other a string;
                   when the last path element of that first word is `git` or
                   `gh`, up to two words right after it made of ASCII
                   lowercase letters only are its subcommand (`worktree list`,
                   `pr view`) and are not tokens, the first other word ending
                   the subcommand. A gate `snapshot` has none. A string or
                   path token shorter than 3 characters is dropped; a line
                   range has no such floor.
  sub-token        a string token is also split at `|`, whitespace and the
                   characters ( ) [ ] { } ^ $ * + ? \\ ' " = < > & ! ; , : —
                   each piece of 3 or more characters that is not made of
                   ASCII lowercase letters only is a string token of its own
                   (`HEAD` and `Step` of `리뷰 HEAD|### Step 5`, `15728` of
                   `NR == 15728`). Path tokens are not split.
  source text      the text of the lead's user records — string content,
                   `text` blocks and `tool_result` content (a string or its
                   `text` blocks) — in record order. Assistant text and
                   thinking are not sources.
  match            a string token matches as a substring. A path token matches
                   when the token itself, or — when it has two or more path
                   elements — its last two elements joined with `/`, appears
                   as a substring. A line range matches when a line number
                   marker `m` inside the range is attached to the range's
                   file. A marker is a place matching `(^|[^0-9])m[:-]`
                   (multiline; `grep -n` and `grep -A` output) or a line head
                   `^[ \\t]*m(\\t|→)` (`Read` output). It is attached when the
                   file's path token matches on the marker's own line, or when
                   the marker is in the result of a call holding a path token
                   for the same file (the same path, or two paths of two or
                   more elements each whose last two elements are equal).
                   Source text before the chain is read the same way piece by
                   piece: a `tool_result` piece by both ways, with the call its
                   `tool_use_id` names; any other user text by the same-line
                   way only.
  rule             the call `c` of the chain's request `i` (i >= 2) depends on
                   the earlier request `j` of the same chain when a token of
                   `c` matches the result of a call of `j` and matches no
                   source text that comes before the chain's first request.
                   A call with any dependency is `의존`; one with none is
                   `독립` (it could have been batched).
  depth            the first request has depth 1; request `i` has 1 plus the
                   largest depth of the requests its calls depend on (1 with
                   none). A chain's reducible requests are its length minus its
                   largest depth.

Figures per kind (and for `unclassified`, and `total`, which adds the
classified kinds only):

  stages                    attempt logs joined to the kind
  lead_requests             lead requests
  single_tool_pct           requests with exactly one call / lead_requests
  read_only_pct             read-only requests / lead_requests
  chains                    chains of length 3 or more
  chain_requests            requests inside those chains
  chain_requests_pct        chain_requests / lead_requests
  judged_calls              calls judged
  batchable_calls           judged calls found `독립`
  batchable_call_pct        batchable_calls / judged_calls
  reducible_requests        the sum of the chains' reducible requests
  reducible_pct             reducible_requests / chain_requests
  exec_reads                gate `exec` read calls (inside chains or not)
  dedicated_reads           `Read`, `Grep` and `Glob` calls
  snapshot_calls            gate `snapshot` calls
  exec_read_wait_h          the sum over gate `exec` read calls of the result
                            record's timestamp minus the timestamp of the
                            assistant record carrying the call, in hours
  chain_wall_h              the sum over chain requests of the first call
                            record's timestamp to the last result record's
                            timestamp, in hours
  untimed_calls             calls left out of either wait because a timestamp
                            was missing or unreadable
  chain_cache_read_tokens   the sum over chain requests of
                            `usage.cache_read_input_tokens`, taking for each
                            message id the value of its last record
  reducible_cache_read_est  reducible_requests * (chain_cache_read_tokens /
                            chain_requests)
  chain_requests_median     the median over the kind's attempt logs of each
                            log's chain_requests, logs with 0 included
  skill_read_requests       lead requests carrying at least one skill or
                            shared document Read: a `Read` whose `file_path`
                            is under the attempt's own `<run directory>/plugin/`
                            with `skills/` in its path and ending in `.md`, or
                            holds `/lead-read/`. A target repository's own
                            `plugins/cc-cmds/skills/*.md` is not one.
  skill_read_requests_per_stage  skill_read_requests / stages
  skill_read_requests_median     the median over the kind's attempt logs of
                            each log's skill_read_requests, logs with 0
                            included

The `design/solo` row alone — in the `arms` output, in the baseline file's
`solo` row and in the judgment's `solo-read-v3` window row — also carries:

  chain_requests_per_stage           chain_requests / stages
  chain_cache_read_tokens_per_stage  chain_cache_read_tokens / stages

Lead and delegate cache. A delegate is the agent of one `parent_tool_use_id`:
its records are the assistant records carrying that id, its requests their
distinct `message.id`s, and each request's cache values those of its last
record, as for the lead.

  lead_all_cache_read_tokens       the sum over every lead request, inside
                                   chains or not, of its cache read
  lead_cache_creation_tokens       the same for `cache_creation_input_tokens`
  delegate_requests                delegate requests
  delegate_cache_read_tokens       the sum over delegate requests of their
                                   cache read
  delegate_cache_creation_tokens   the same for cache creation
  summed_cache_read_tokens         lead_all_cache_read_tokens +
                                   delegate_cache_read_tokens
  summed_cache_creation_tokens     lead_cache_creation_tokens +
                                   delegate_cache_creation_tokens
  summed_weighted_cache_units      0.1 * summed_cache_read_tokens + 1.25 *
                                   summed_cache_creation_tokens
  summed_*_per_stage               each of the three above / stages
  agent_calls                      the lead's `Agent` calls
  delegate_models                  the sorted `message.model` values of the
                                   delegate records (JSON only)
  delegate_calls                   one entry per delegate, in the order of its
                                   first record (JSON only): `id`
                                   (`<run name>/<stage>#<attempt>/<parent
                                   id>`), `subagent_type` of the lead call
                                   that id names, `requests`, `tool_calls`
                                   (its `tool_use` blocks), `cache_read`,
                                   `cache_creation`, `wall_seconds` (that
                                   call's record to its result record),
                                   `next_lead_cache_creation` (the cache
                                   creation of the first lead request after
                                   the result) and `rho_est` (requests /
                                   (tool_calls / 2.741), 2.741 being the
                                   calls per chain request of the frozen
                                   design window), with the fields below

The two medians take the same attempt logs as the averages' denominator.

Delegate return. A delegate's return point is the first lead record (no
`parent_tool_use_id`) of type `system`, subtype `task_notification`, whose
`tool_use_id` is the delegate's `Agent` call id; its time is the record's
`timestamp`, else its `written_at`. Without one, a background delegate returns
at its own last record (`parent_tool_use_id` the call id) and a foreground one
at the call's result. A background Bash notification, and the second
notification of a `SendMessage` resume (another `tool_use_id`), name no `Agent`
call and are no return point. A delegate is background when its call's input
has `run_in_background: true` or its result starts `Async agent launched`. Each
delegate entry also carries:

  background                       as above
  return_source                    `notification`, `delegate-end`, `tool_result`,
                                   or null with no return point
  wall_seconds                     the notification's `usage.duration_ms` /
                                   1000, else the return point's time minus the
                                   call record's time
  idle_seconds                     the first record time of the first lead
                                   request after the return point minus that of
                                   the lead request before it
  gate_calls                       the delegate's `Bash` calls whose first word
                                   ends in `/orchestrator/gate.sh` and that have
                                   a second word, whatever the subcommand
                                   (`bash <path>/gate.sh ...` is not one)
  gate_seconds                     the sum over those calls of their result
                                   record's time minus the call record's time
  next_lead_cache_creation         the cache creation of the first lead request
                                   whose first record comes after the return
                                   point's line
  next_lead_cache_creation_at_result  the same after the call's result line
  undecided_count                  the lines starting with `미정` in the report
                                   body: the first lead user text after the
                                   call's result (foreground) or after the
                                   delegate's notification (background); null
                                   when there is none
  post_return_lead_read_requests   the read-only lead requests from the return
                                   point up to the next lead request that is
                                   not read-only

Return figures per row, over the `Explore` and `web-fetch` delegates:

  cold_return_n                    those with a return point
  cold_returns, cold_return_pct    those whose next_lead_cache_creation is above
                                   60,000, as a count and over cold_return_n
  cold_returns_at_result, cold_return_pct_at_result
                                   the same with
                                   next_lead_cache_creation_at_result
  cold_return_pct_background, cold_return_pct_foreground
                                   cold_return_pct split by mode
  rho_est_median                   the median of their rho_est
  delegate_wall_seconds_p90        the nearest-rank 90th percentile of their
                                   wall_seconds
  delegate_wall_over_240_pct       those with wall_seconds above 240 over those
                                   with one

Absorption, start chains, compactions and skill reads per row:

  absorbed_chain_share             A / (chain_requests + A), A the tool calls
                                   of the `Explore` and `web-fetch` delegates /
                                   2.741, background or foreground alike
  absorbed_call_share              those delegate tool calls / (those calls +
                                   the lead calls of chain requests)
  no_start_chain_stage_pct         stages whose first chain starts after the
                                   third lead request (index above 2), a stage
                                   without a chain included, over stages
  lead_weighted_cache_units_per_stage  0.1 * lead cache read + 1.25 * lead
                                   cache creation, per stage
  compactions_per_stage            lead `system` / `compact_boundary` records
                                   per stage
  skill_read_requests_entry        skill read requests carrying a skill read of
                                   a file the attempt had not read before, per
                                   stage (a request with a first read and a
                                   re-read is entry)
  skill_read_requests_recovery     the other skill read requests, per stage;
                                   entry + recovery is
                                   skill_read_requests_per_stage
  skill_read_chars_entry, skill_read_chars_recovery
                                   the result characters of those requests'
                                   skill reads, per stage
  skill_read_requests_max          the largest skill_read_requests of a stage
  recovery_requests_per_compaction recovery requests / compactions (null with
                                   none)
  eligible_stages                  attempt logs with 60 or more lead requests

Gate waits and missed cache rewrites per row. A record's time is its
`timestamp`, else its `written_at`. A lead request's start is the time of the
last lead user or `task_notification` record at or before its first record
(its first record's time when there is none), moved up to the previous
request's last record when it is earlier; its context is the `cache_read`,
`cache_creation` and `input_tokens` of its latest record carrying a cache read.

  lead_gate_calls                  the lead's `Bash` calls whose command's first
                                   word (split at the first space) ends in
                                   `gate.sh`
  lead_gate3plus_responses         lead requests carrying 3 or more of them
  lead_gate_latency_p50_s, lead_gate_latency_p90_s, lead_gate_latency_p99_s
                                   `sorted[int(n * q)]` over every gate call's
                                   latency: its first lead result record's time
                                   minus that of the same request's previous
                                   gate call (the request's last record for the
                                   first); a call without both times has none
  lead_miss_rewrite_<cause>        the previous request's context minus a
                                   request's cache read, summed over requests
                                   where it is 5,000 or more and both requests
                                   have a start and the previous one an end.
                                   The cause is the first that holds:
                                   `within_ttl` (start minus the previous start
                                   below 300 s), `wait_notification` (the
                                   previous request has no call), `slow_tool`
                                   (start minus the previous end 300 s or
                                   more), `long_generation` (the previous end
                                   minus its start 300 s or more),
                                   `gen_plus_tool`
  *_per_stage                      each count above / stages

Distributions per row:

  abnormal_terminal_share         attempts whose ledger row is neither `정상
                                   완료` nor an `의도된 park` followed by a row
                                   of the same kind and `스테이지` with a larger
                                   `실행 버전` ending `정상 완료`, over the
                                   attempts with a row (`_n`; `_count` the
                                   numerator). The row is paired by
                                   (`스테이지`, `실행 버전`), never by session
                                   id; a later attempt only settles a park.
  ladder_unsettled_per_stage, ladder_unsettled_open_share
                                   the same count, over the same attempts:
                                   those that wrote a halt record whose
                                   `**스텝**` holds `ladder-unsettled` and whose
                                   `종단 부류` is not `정상 완료` (`_n`, `_count`).
                                   A halt record is a file under `halt/` ending
                                   `.md` whose first line is the
                                   `cc-pipeline-halt v1` header with a writer
                                   other than `gate`; its `stage=<stage>#<n>`
                                   pairs it with the ledger row of `스테이지`
                                   <stage> and `실행 버전` <n>. Unpaired records
                                   and records renamed `*.malformed` are not
                                   counted; their counts are in the scope. The
                                   record path is one per attempt, so a later
                                   halt of the same attempt hides an earlier one.
  audit_findings_mean, audit_findings_max
                                   over the distinct runs of the row's attempts
                                   that map to an audit finding count (`_n`):
                                   the manifest's `설계 문서` value becomes the
                                   document key — the value itself when it does
                                   not start with `/`, else the path relative to
                                   the nearest directory above it holding
                                   `.git`, or the path without its leading `/`
                                   — and its slug (`.md` stripped, `/` replaced
                                   by `-`) is matched with the report names of
                                   every `--audit-findings` file (the output of
                                   `scripts/measure-audit-findings.sh`) less
                                   `.md` and a trailing `.<run id>`. The report
                                   carrying the run's own id wins, then the one
                                   without an id, then the latest other id. A
                                   missing-fence report or no report maps to no
                                   value; with no `--audit-findings` both are
                                   null.

Judgment. `--judge` reads the runs the `--window` lists name (narrowed by the
other filters) and prints every id of the threshold table with `id`, `change`,
`row`, `field`, `comparator`, `threshold`, `value`, `n` and `verdict` (`통과`,
`넘음`, `샘플부족`, `판정불가`, `산출불가`), the per-row diagnostics (M1, M2, K
and the delegate diagnostics, no verdict), the counts of unpaired and renamed
halt records, and the note that the price-weighted units are comparison units,
not dollars. `--window delegation-v2=FILE` judges the `design/solo` attempts of
the listed runs, `--window discuss-lead=FILE` the `design/discuss` attempts of
them with 60 or more lead requests; a list is a run name file as for
`--names-file`, and an attempt's arm is its run's. The targets' `design` row is
the union of the attempts the given windows keep. A change is `샘플부족` with
no window, or below 50 solo stages and 60 delegates with a return point
(`delegation-v2`) or 5 eligible discuss stages (`discuss-lead`); the targets
follow their row's change, the `design` row every given window. With
`--released discuss-lead=V@D` and `--as-of D2`, a short discuss window is
`판정불가` from the 61st day after D; without `--as-of` it stays `샘플부족`.
`--window solo-read-v3=FILE` judges the `design/solo` attempts of the listed
runs for the seven `읽기3-` ids, which read that window's row and no other; its
floor is 50 solo stages alone, and it does not enter the `design` row's union.
Its seven ids, its `windows` key and its `solo-read-v3` diagnostics key are
printed only when that window is given, so a judgment without it prints what
it printed before the change was added. `목표3-단독` reads the `delegation-v2`
window's row in every call.
The `design/discuss` skill reads (`skill_read_requests_per_stage` and
`skill_read_requests_max`) have no threshold: the discuss change was expected to
leave about 12 to 19 skill read requests per eligible stage and no measured
means reaches 3, so they are printed among the diagnostics and judge nothing.
A value or a threshold that cannot be computed is `산출불가`. Thresholds are
the table in the code: fixed values for the targets, 기준 1-4, DC1 and DC2, and
for G1-G3 and DC3-DC5 a formula over the `--baseline` object's `solo` or
`discuss` row (DC4 falls back to 34 when that row has no audit_findings_max).
The judgment exits 0.

Baseline file. `--baseline-write solo=FILE` writes the `design/solo` row of the
run's range, `--baseline-write discuss=FILE` the row of the eligible
`design/discuss` attempts, in the `--json` row form, at that name of a JSON
object in FILE, keeping the other name (an empty FILE, such as one `mktemp`
made, holds no name yet); the normal output is printed as well.
`--baseline FILE` reads that object.

Window list. `--window-write solo-read-v3=FILE` needs `--min-plugin-version`
and takes no other run filter, no output option, no `--audit-findings` and no
judgment or baseline option. It orders the runs of that version and above that
hold an attempt log by their `started-at` epoch seconds, then by run name, and
counts each run's `design/solo` attempt logs — the unit the judgment compares
with the floor. A run without a numeric `started-at` is left out, and the
count of such runs goes to standard error. The runs up to the first one whose
running total reaches or passes 50 go to FILE whole, one name per line as
`--window` reads them, so the window may hold more than 50; standard output
gets one line with the run count, the solo stage total and FILE. Below 50 (no
run included) FILE is not written and the total goes to standard error.

Judgment inputs, made in this order (the fixture case of the test follows it):
(1) 런 루트는 런 디렉터리들의 부모 `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run`
    이고, 원장은 각 런 디렉터리의 `ledger-path` 가 적는 파일, 매니페스트는 그
    원장과 같은 디렉터리의 `<런 id>.plan.md`, 정지 기록은 런 디렉터리의 `halt/`
    와 그 하위 디렉터리다.
(2) 판정 창 목록은 그 슬라이스가 실린 플러그인 버전 이상의 런 이름을 날짜 순으로
    적어, 거름 뒤 값이 샘플 하한에 닿을 때까지 변경마다 한 파일로 만든다.
(3) 감사 지적 파일은 판정 창과 기준 런의 매니페스트가 가리키는 설계 문서마다 그
    문서의 `<base>` 아래 `docs/design-audit` 을 `scripts/measure-audit-findings.sh`
    에 주어 낸다. `<base>` 는 문서가 레포 안에 있으면 그 레포의 메인 워크트리
    루트, 아니면 문서의 디렉터리다.
(4) 기준선 파일은 `--baseline-write` 로 `solo`(`--min-plugin-version 3.76.0
    --max-plugin-version 3.80.1`)와 `discuss`(세 기준 런의 이름 목록
    `--names-file`)를 두 번 써 만들고, PR 본문 값과 같은지 본다.
(5) `python3 scripts/measure-read-chains.py --runs-root <런 루트> --window
    <변경>=<목록 파일> --judge --baseline <기준선 파일> --audit-findings <감사
    지적 파일>...` 을 돌리고, 토론 판정에는 `--released discuss-lead=<버전>@<날짜>
    --as-of <날짜>` 를 더한다. park 와 재진입의 짝은 입력 파일이 아니라 원장에서
    스크립트가 짓는다.

A value that cannot be computed is null in JSON and `-` in the table.

Arms. `arms` holds the rows `design/solo`, `design/discuss` and `design/미상`:
the `design` stages split by their run's arm. `total` does not add them, since
`design` already holds them. `design_fixed_mix` weights the per-stage values
of the solo and discuss rows by the frozen window's stage shares, 52/55 and
3/55: `chain_requests_pct` is the weighted chain requests per stage over the
weighted lead requests per stage, and `skill_read_requests_per_stage`,
`summed_cache_read_tokens_per_stage` and `summed_weighted_cache_units_per_stage`
are weighted means. `design/미상` stages enter none of them and are counted as
`unknown_stages`. With no solo or no discuss stage the weighted values are
null. Medians are not weighted.

Output. By default a table: a first line naming the runs root and the
filters, a second line with the scope counts, then a markdown table (header
line, `--- | ...` separator line, rows: the kinds, the three arms, the
unclassified row and the total). `--json` prints one object holding `scope`,
`kinds`, `arms`, `design_fixed_mix`, `unclassified` and `total`; `--out FILE`
writes that object to FILE instead of stdout. With `--sample N --seed S` it
also holds `samples`: N judged calls of the window drawn with
`random.Random(S).sample` from all of them ordered by (run name, log name,
request order, call order), or all of them when there are fewer than N.
`--sample` or `--out` without `--json` is a usage error.

  sample           `id` (`<run name>/<stage>#<attempt>/<tool_use id>`), the kind, the
                   position in the chain, the call's tool and input, the
                   mechanical verdict and its evidence (each matched token —
                   a line range as `<first>-<last>` with its file — and the
                   chain request whose result held it), for up to four
                   nearest earlier requests of the chain every call's input
                   and the first 800 characters of its result, and for every
                   token the 120 characters around its first match in the
                   source text before the chain and in the chain's earlier
                   results (`없음` when there is none).

`--render FILE` reads an object `--json` printed and prints its table, or with
`--samples` the sample list — number, id, position, call, earlier-request
excerpts and token excerpts, without the mechanical verdict or its evidence,
so the reader judging the samples does not see it. `--agreement VERDICTS FILE
[FILE ...]` reads a verdict file — one `<id><TAB><독립|의존>` line per sample of
the given objects, blank lines and lines starting with `#` skipped — and prints
per object and in total the samples, the agreements, the agreement rate, and
the counts of `기계 독립·리드 의존` and `기계 의존·리드 독립`. A missing,
duplicate or unknown id, or any other value, is a usage error. Neither reads
run history.

Exit codes: 0 when at least one run was read, or `--judge`, `--render` or
`--agreement` finished, or `--window-write` wrote its file, 1 when no run was
read (the table or object is still printed) or `--window-write` counted fewer
than 50 solo stages, 2 for a usage error. It creates no file except the ones
`--out`, `--baseline-write` and `--window-write` name.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import bisect  # noqa: E402
import datetime  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import random  # noqa: E402
import re  # noqa: E402
import shlex  # noqa: E402
from collections import OrderedDict  # noqa: E402

KINDS = ["design", "audit", "reconverge", "implement", "review", "lead-fix"]
# Delegate kinds whose return the cold-return and absorbed-share figures read.
EXPLORE_TYPES = ("Explore", "web-fetch")
# A lead request is cold when its cache creation is above this many tokens.
COLD_CREATION = 60000
# A discuss attempt log is eligible from this many lead requests.
ELIGIBLE_LEAD_REQUESTS = 60
WALL_LIMIT = 240
ASYNC_PREFIX = "Async agent launched"
UNDECIDED = "미정"
LADDER = "ladder-unsettled"
NORMAL_END = "정상 완료"
PARK_END = "의도된 park"
HALT_RE = re.compile(r"^<!-- cc-pipeline-halt v1;(.*?)-->\s*$")
MALFORMED_RE = re.compile(r"\.malformed(-\d+)?$")
RUN_ID_RE = re.compile(r"^\d{8}-[0-9a-f]{8}$")
DESIGN_DOC_PREFIX = "**설계 문서**:"
READ3 = "solo-read-v3"
# The changes whose windows make up the targets' `design` row.
DESIGN_CHANGES = ("delegation-v2", "discuss-lead")
WINDOW_CHANGES = DESIGN_CHANGES + (READ3,)
WRITE_WINDOWS = (READ3,)
BASELINE_NAMES = ("solo", "discuss")
# Sample floors: solo stages and returned delegates of the delegation window,
# eligible discuss stages of the discuss window, and the days after the discuss
# release up to which a short window is still `샘플부족`.
SOLO_STAGE_FLOOR = 50
DELEGATE_FLOOR = 60
DISCUSS_STAGE_FLOOR = 5
DISCUSS_DAYS = 60
UNIT_NOTE = ("가격 가중 단위(읽기 0.1, 5분 쓰기 1.25)는 비교 단위이며 달러가 아니다")
LADDER_LIMIT = ("정지 기록 경로가 시도마다 하나라, 같은 시도의 뒤 정지가 앞 기록을 덮으면 "
                "앞 정지는 세지 못한다")
PASS, OVER, SHORT, UNDECIDABLE, UNCOMPUTABLE = "통과", "넘음", "샘플부족", "판정불가", "산출불가"
DEDICATED = {"Read", "Grep", "Glob"}
ROW_PREFIX = "- `stage-result`"
LOG_RE = re.compile(r"^(.+)#(\d+)\.json$")
TS_RE = re.compile(r"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)?$")
MIN_TOKEN = 3
SPLIT_RE = re.compile(r"[|\s()\[\]{}^$*+?\\'\"=<>&!;,:]+")
LOWER_RE = re.compile(r"^[a-z]+$")
MARK_RE = re.compile(r"(?<![0-9])([0-9]+)[:-]")
HEAD_RE = re.compile(r"^[ \t]*([0-9]+)(?:\t|→)", re.M)
SUBCOMMAND_TOOLS = {"git", "gh"}
CHAIN_MIN = 3
NEAREST = 4
HEAD = 800
AROUND = 120
NONE = "없음"
INDEPENDENT = "독립"
DEPENDENT = "의존"
VERDICTS = (INDEPENDENT, DEPENDENT)
# The causes a missed cache rewrite is split by, in the order they are tested.
MISS_CAUSES = ["within_ttl", "wait_notification", "slow_tool", "long_generation", "gen_plus_tool"]
MISS_FIELDS = ["lead_miss_rewrite_" + cause for cause in MISS_CAUSES]

FIELDS = ["stages", "lead_requests", "single_tool_pct", "read_only_pct", "chains",
          "chain_requests", "chain_requests_pct", "judged_calls", "batchable_calls",
          "batchable_call_pct", "reducible_requests", "reducible_pct", "exec_reads",
          "dedicated_reads", "snapshot_calls", "exec_read_wait_h", "chain_wall_h",
          "untimed_calls", "chain_cache_read_tokens", "reducible_cache_read_est",
          "chain_requests_median", "skill_read_requests", "skill_read_requests_per_stage",
          "skill_read_requests_median", "lead_all_cache_read_tokens",
          "lead_cache_creation_tokens", "delegate_requests", "delegate_cache_read_tokens",
          "delegate_cache_creation_tokens", "summed_cache_read_tokens",
          "summed_cache_creation_tokens", "summed_weighted_cache_units",
          "summed_cache_read_tokens_per_stage", "summed_cache_creation_tokens_per_stage",
          "summed_weighted_cache_units_per_stage", "agent_calls", "lead_gate_calls",
          "lead_gate3plus_responses", "lead_gate_latency_p50_s", "lead_gate_latency_p90_s",
          "lead_gate_latency_p99_s"] + [f + "_per_stage" for f in MISS_FIELDS]
PCT_FIELDS = {"single_tool_pct", "read_only_pct", "chain_requests_pct",
              "batchable_call_pct", "reducible_pct"}
HOUR_FIELDS = {"exec_read_wait_h", "chain_wall_h"}
COUNTS = ["stages", "lead_requests", "single", "read_only", "chains", "chain_requests",
          "judged_calls", "batchable_calls", "reducible_requests", "exec_reads",
          "dedicated_reads", "snapshot_calls", "exec_wait_s", "chain_wall_s",
          "untimed_calls", "chain_cache_read_tokens", "skill_read_requests",
          "lead_all_cache_read_tokens", "lead_cache_creation_tokens", "delegate_requests",
          "delegate_cache_read_tokens", "delegate_cache_creation_tokens", "agent_calls",
          "chain_calls", "no_start", "compactions", "skill_entry", "skill_recovery",
          "skill_entry_chars", "skill_recovery_chars", "eligible", "absorbed_tool_calls",
          "term_n", "abnormal", "ladder_open", "lead_gate_calls",
          "lead_gate3plus_responses"] + MISS_FIELDS
# The prompt cache lifetime in seconds, the smallest missed rewrite counted, and
# the gate calls a response carries from which it counts as a gate bundle.
CACHE_TTL = 300
MISS_MIN = 5000
GATE_BUNDLE = 3
GATE_QUANTILES = [("p50", 0.5), ("p90", 0.9), ("p99", 0.99)]
# Per-attempt values kept for the medians: (list key, count key).
PER_LOG = [("chain_list", "chain_requests"), ("skill_list", "skill_read_requests")]
# Lists every attempt extends: the delegate entries, the delegate models and
# the (run name, audit finding count) pairs of the attempt's run.
LISTS = ["delegate_call_list", "delegate_model_list", "audit_list", "lead_gate_latency_s"]
BUNDLE_HELPER = "/orchestrator/lead-read-set.sh"
AGENT_TOOL = "Agent"
# Calls per chain request of the frozen design window (3,300 / 1,204): the
# divisor that turns a delegate's tool calls into the lead requests it replaced.
CALLS_PER_CHAIN_REQUEST = 2.741
# Input price ratios of cache read and cache creation.
READ_WEIGHT = 0.1
CREATION_WEIGHT = 1.25
SOLO, DISCUSS, UNKNOWN_ARM = "design/solo", "design/discuss", "design/미상"
ARMS = [SOLO, DISCUSS, UNKNOWN_ARM]
ARM_SKILLS = [(SOLO, "design-solo-unattended"), (DISCUSS, "design-discuss-unattended")]
# Stage counts of the frozen design window by arm, the fixed mix's weights.
FIXED_MIX = [(SOLO, 52), (DISCUSS, 3)]
DESIGN_ROW = "design"
# The judgment thresholds, one per id: (id, change, row, field, comparator,
# threshold). A number is fixed; a tuple (op, baseline row, baseline field,
# constant) is a formula over the baseline object — `max` takes the larger of
# the baseline value and the constant, `times` multiplies, `plus` adds, and
# `or` takes the baseline value, or the constant when that value is null.
THRESHOLDS = [
    ("목표1", "targets", DESIGN_ROW, "chain_requests_pct", ">", 40.0),
    ("목표2", "targets", DESIGN_ROW, "chain_requests_median", ">", 18),
    ("목표3-단독", "targets", SOLO, "skill_read_requests_per_stage", ">", 3),
    ("기준1", "delegation-v2", SOLO, "rho_est_median", ">", 1.3),
    ("기준2", "delegation-v2", SOLO, "cold_return_pct", ">", 10.0),
    ("기준3", "delegation-v2", SOLO, "summed_weighted_cache_units_per_stage", ">", 1164000),
    ("기준4", "delegation-v2", SOLO, "summed_cache_read_tokens_per_stage", ">=", 5716000),
    ("G1", "delegation-v2", SOLO, "abnormal_terminal_share", ">",
     ("max", "solo", "abnormal_terminal_share", 0.05)),
    ("G2", "delegation-v2", SOLO, "audit_findings_mean", ">",
     ("times", "solo", "audit_findings_mean", 1.2)),
    ("G3", "delegation-v2", SOLO, "ladder_unsettled_per_stage", ">",
     ("plus", "solo", "ladder_unsettled_per_stage", 0.02)),
    ("DC1", "discuss-lead", DISCUSS, "summed_weighted_cache_units_per_stage", ">", 21600000),
    ("DC2", "discuss-lead", DISCUSS, "compactions_per_stage", ">", 10.6),
    ("DC3", "discuss-lead", DISCUSS, "abnormal_terminal_share", ">",
     ("max", "discuss", "abnormal_terminal_share", 0.2)),
    ("DC4", "discuss-lead", DISCUSS, "audit_findings_mean", ">",
     ("or", "discuss", "audit_findings_max", 34)),
    ("DC5", "discuss-lead", DISCUSS, "ladder_unsettled_open_share", ">",
     ("max", "discuss", "ladder_unsettled_open_share", 0.2)),
    ("읽기3-목표1", READ3, SOLO, "chain_requests_per_stage", ">", 9.5),
    ("읽기3-목표2", READ3, SOLO, "chain_cache_read_tokens_per_stage", ">", 1344855),
    ("읽기3-보조", READ3, SOLO, "chain_requests_pct", ">", 40.0),
    ("읽기3-G1", READ3, SOLO, "abnormal_terminal_share", ">",
     ("max", "solo", "abnormal_terminal_share", 0.05)),
    ("읽기3-G2", READ3, SOLO, "audit_findings_mean", ">",
     ("times", "solo", "audit_findings_mean", 1.2)),
    ("읽기3-G3", READ3, SOLO, "ladder_unsettled_per_stage", ">",
     ("plus", "solo", "ladder_unsettled_per_stage", 0.02)),
    ("읽기3-비용", READ3, SOLO, "summed_weighted_cache_units_per_stage", ">", 1039941),
]
# The denominator a judged field reports as `n`; any other field reports stages.
ITEM_N = {"cold_return_pct": "cold_return_n",
          "abnormal_terminal_share": "abnormal_terminal_share_n",
          "audit_findings_mean": "audit_findings_mean_n",
          "ladder_unsettled_per_stage": "ladder_unsettled_per_stage_n",
          "ladder_unsettled_open_share": "ladder_unsettled_open_share_n"}
# Diagnostics the judgment prints per judged row, without a verdict.
DIAGNOSTICS = ["absorbed_chain_share", "absorbed_call_share", "no_start_chain_stage_pct",
               "cold_return_pct_at_result", "cold_return_pct_background",
               "cold_return_pct_foreground", "delegate_wall_seconds_p90",
               "delegate_wall_over_240_pct", "lead_weighted_cache_units_per_stage",
               "skill_read_requests_per_stage", "skill_read_requests_max",
               "skill_read_requests_entry", "skill_read_requests_recovery",
               "skill_read_chars_entry", "skill_read_chars_recovery",
               "recovery_requests_per_compaction", "eligible_stages",
               "ladder_unsettled_per_stage_count", "ladder_unsettled_open_share_count"]


class UsageError(Exception):
    pass


def date_arg(s):
    try:
        return datetime.datetime.strptime(s, "%Y-%m-%d").date()
    except ValueError:
        raise argparse.ArgumentTypeError("expected YYYY-MM-DD, got %r" % s)


def version_tuple(s):
    if not isinstance(s, str) or not re.match(r"^\d+\.\d+\.\d+$", s):
        return None
    return tuple(int(x) for x in s.split("."))


def version_arg(s):
    v = version_tuple(s)
    if v is None:
        raise argparse.ArgumentTypeError("expected X.Y.Z, got %r" % s)
    return v


def count_arg(s):
    try:
        n = int(s)
    except ValueError:
        n = -1
    if n < 0:
        raise argparse.ArgumentTypeError("expected a non-negative integer, got %r" % s)
    return n


def read_file(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def run_date(run):
    s = (read_file(os.path.join(run, "started-at")) or "").strip()
    if not s.isdigit():
        return None
    return datetime.datetime.fromtimestamp(int(s), datetime.timezone.utc).date()


def run_started(run):
    """The run's `started-at` epoch seconds as an integer, or None."""
    s = (read_file(os.path.join(run, "started-at")) or "").strip()
    return int(s) if s.isdigit() else None


def plugin_version(run):
    s = read_file(os.path.join(run, "plugin", "cc-cmds", ".claude-plugin", "plugin.json"))
    try:
        return version_tuple(json.loads(s).get("version")) if s else None
    except (ValueError, AttributeError):
        return None


def ledger_rows(path):
    """The fields of every `stage-result` row carrying a `종류`, in ledger order.
    A row without one (the driver's own rows, a park before dispatch) is not read."""
    out = []
    text = read_file(path) if path else None
    for line in (text or "").splitlines():
        if not line.startswith(ROW_PREFIX):
            continue
        fl = {}
        for p in line.split(" | ")[1:]:
            if "=" in p:
                k, v = p.split("=", 1)
                fl[k.strip()] = v.strip()
        if fl.get("종류"):
            out.append(fl)
    return out


def read_ledger(path, rows=None):
    """Session id -> [(kind, stage, attempt)] from the `stage-result` rows."""
    by_sid = {}
    for fl in ledger_rows(path) if rows is None else rows:
        sid = fl.get("세션 id")
        if sid:
            by_sid.setdefault(sid, []).append((fl["종류"], fl.get("스테이지"), fl.get("실행 버전")))
    return by_sid


def attempt_number(s):
    return int(s) if isinstance(s, str) and s.isdigit() else None


def terminal_of(rows, kind, stage, attempt):
    """(terminal class, settled) of an attempt from its ledger row — the row of
    the same kind whose `스테이지` and `실행 버전` are the attempt's. Settled is
    true for `정상 완료`, and for `의도된 park` when a row of the same kind and
    stage with a larger `실행 버전` is `정상 완료`. (None, None) with no row."""
    mine = [r for r in rows if r.get("종류") == kind and r.get("스테이지") == stage
            and r.get("실행 버전") == attempt]
    if not mine:
        return None, None
    term = mine[-1].get("종단 부류")
    settled = term == NORMAL_END
    if term == PARK_END:
        n = attempt_number(attempt)
        settled = n is not None and any(
            r.get("종류") == kind and r.get("스테이지") == stage
            and (attempt_number(r.get("실행 버전")) or 0) > n and r.get("종단 부류") == NORMAL_END
            for r in rows)
    return term, settled


def read_halts(run):
    """The halt records under the run's `halt/` and its subdirectories whose
    first line is the `cc-pipeline-halt v1` header and whose writer is not the
    gate: [(stage, attempt, ladder)], ladder true when a `**스텝**` line holds
    `ladder-unsettled`. Also the count of records renamed as malformed."""
    recs, malformed = [], 0
    for dirpath, dirnames, files in os.walk(os.path.join(run, "halt")):
        dirnames.sort()
        for f in sorted(files):
            if MALFORMED_RE.search(f):
                malformed += 1
                continue
            if not f.endswith(".md"):
                continue
            text = read_file(os.path.join(dirpath, f)) or ""
            m = HALT_RE.match(text.split("\n", 1)[0])
            if not m:
                continue
            fields = {}
            for p in m.group(1).split(";"):
                if "=" in p:
                    k, v = p.split("=", 1)
                    fields[k.strip()] = v.strip()
            if fields.get("writer") == "gate":
                continue
            sm = re.match(r"^(.+)#(\d+)$", fields.get("stage") or "")
            ladder = any(line.startswith("**스텝**") and LADDER in line for line in text.splitlines())
            recs.append((sm.group(1) if sm else None, sm.group(2) if sm else None, ladder))
    return recs, malformed


def doc_slug(value, manifest_dir):
    """The slug of a manifest's `설계 문서` value: the document key with `.md`
    stripped and every `/` replaced by `-`. The value is already the key when it
    does not start with `/`; an absolute path becomes the path relative to the
    nearest enclosing directory holding `.git`, or the path without its leading
    `/` when there is none."""
    key = value
    if value.startswith("/"):
        key = value[1:]
        d = os.path.dirname(value)
        while d and d != "/":
            if os.path.exists(os.path.join(d, ".git")):
                key = os.path.relpath(value, d)
                break
            d = os.path.dirname(d)
    if key.endswith(".md"):
        key = key[:-3]
    return key.replace("/", "-")


def run_slug(ledger_path, run_id):
    """The design document slug the run's manifest names, or None. The manifest
    is `<run id>.plan.md` beside the ledger."""
    if not ledger_path:
        return None
    mdir = os.path.dirname(ledger_path)
    for line in (read_file(os.path.join(mdir, run_id + ".plan.md")) or "").splitlines():
        if line.startswith(DESIGN_DOC_PREFIX):
            value = line[len(DESIGN_DOC_PREFIX):].strip().strip("`").strip()
            return doc_slug(value, mdir) if value else None
    return None


def read_audit_findings(paths):
    """Slug -> {run id or None: unique defect count or None} from the outputs of
    `scripts/measure-audit-findings.sh`. A report name loses `.md` and a trailing
    `.<run id>`; None as the key is a report without that suffix, and None as
    the value is a report on the missing-fence list. A later file wins."""
    index = {}

    def put(name, value):
        base = name[:-3] if name.endswith(".md") else name
        rid = None
        head, dot, tail = base.rpartition(".")
        if dot and RUN_ID_RE.match(tail):
            base, rid = head, tail
        index.setdefault(base, {})[rid] = value

    for path in paths:
        text = read_file(path)
        if text is None:
            raise UsageError("cannot read the audit findings file: %s" % path)
        part = None
        for line in text.splitlines():
            if line.startswith("doc\t"):
                part = "rows"
                continue
            if line.startswith("# missing-fence"):
                part = "missing"
                continue
            if line.startswith("#") or not line.strip():
                continue
            if part == "rows":
                cells = line.split("\t")
                put(cells[0], int(cells[1]) if len(cells) > 1 and cells[1].isdigit() else None)
            elif part == "missing":
                put(line.strip(), None)
    return index


def audit_value(index, slug, run_id):
    """The unique defect count of the run's report: the report carrying the
    run's own id first, then the one without a run id, then the latest one
    carrying another run id. None when no report maps or it lacks the fence."""
    reports = index.get(slug) if slug else None
    if not reports:
        return None
    if run_id in reports:
        return reports[run_id]
    if None in reports:
        return reports[None]
    return reports[sorted(reports)[-1]]


def kind_of(rows, sid, stage, attempt):
    cands = rows.get(sid) or []
    kinds = []
    for k, _, _ in cands:
        if k not in kinds:
            kinds.append(k)
    if len(kinds) == 1:
        return kinds[0]
    for k, st, at in cands:
        if st == stage and at == attempt:
            return k
    return kinds[0] if kinds else None


def result_text(content):
    if isinstance(content, str):
        return content
    out = []
    for b in content or []:
        if isinstance(b, dict) and b.get("type") == "text":
            out.append(b.get("text") or "")
    return "\n".join(out)


def record_time(o):
    """Epoch seconds of a record's `timestamp`, else of its `written_at`, or None."""
    t = timestamp(o)
    return t if t is not None else timestamp(o, "written_at")


def number(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def timestamp(o, key="timestamp"):
    """Epoch seconds of a record's `timestamp` (or the field `key`), or None."""
    s = o.get(key)
    m = TS_RE.match(s) if isinstance(s, str) else None
    if not m:
        return None
    try:
        dt = datetime.datetime(*(int(m.group(i)) for i in range(1, 7)), tzinfo=datetime.timezone.utc)
    except ValueError:
        return None
    secs = dt.timestamp() + (float(m.group(7)) if m.group(7) else 0.0)
    tz = m.group(8)
    if tz and tz != "Z":
        sign = 1 if tz[0] == "+" else -1
        secs -= sign * (int(tz[1:3]) * 3600 + int(tz[4:6]) * 60)
    return secs


def gate_argv(command):
    """The split command when it calls the gate, else None."""
    if not isinstance(command, str):
        return None
    try:
        argv = shlex.split(command, posix=True)
    except ValueError:
        return None
    if len(argv) < 2 or not argv[0].endswith("/orchestrator/gate.sh"):
        return None
    return argv


def classify(name, inp):
    """`dedicated`, `exec_read`, `snapshot` or `other`."""
    if name in DEDICATED:
        return "dedicated"
    if name != "Bash":
        return "other"
    argv = gate_argv(inp.get("command"))
    if argv is None:
        return "other"
    if argv[1] == "snapshot":
        return "snapshot"
    if argv[1] != "exec":
        return "other"
    if "--" in argv:
        rest = argv[argv.index("--") + 1:]
        if len(rest) >= 2 and rest[0].endswith(BUNDLE_HELPER) and rest[1] == "bundle":
            return "exec_read"
    pre = argv[:argv.index("--")] if "--" in argv else argv
    for i, w in enumerate(pre):
        if w == "--surface=읽기" or (w == "--surface" and i + 1 < len(pre) and pre[i + 1] == "읽기"):
            return "exec_read"
    return "other"


def int_arg(v):
    if isinstance(v, str) and v.isdigit():
        v = int(v)
    return v if isinstance(v, int) and not isinstance(v, bool) else None


def call_tokens(call):
    """[token] of a call: (`str` | `path`, value), or (`range`, "<first>-<last>",
    file path, first, last) for a `Read` line range."""
    if "tokens" in call:
        return call["tokens"]
    inp, out = call["input"], []

    def add(t, v):
        if isinstance(v, str) and len(v) >= MIN_TOKEN and (t, v) not in out:
            out.append((t, v))

    def add_str(v):
        add("str", v)
        if isinstance(v, str):
            for piece in SPLIT_RE.split(v):
                if len(piece) >= MIN_TOKEN and not LOWER_RE.match(piece):
                    add("str", piece)

    name, cls = call["name"], call["cls"]
    if name == "Read":
        path = inp.get("file_path")
        add("path", path)
        off, lim = int_arg(inp.get("offset")), int_arg(inp.get("limit"))
        if isinstance(path, str) and off is not None and off > 1:
            last = off + lim - 1 if lim is not None and lim > 0 else off
            tok = ("range", "%d-%d" % (off, last), path, off, last)
            if tok not in out:
                out.append(tok)
    elif name == "Grep":
        add_str(inp.get("pattern"))
        add_str(inp.get("glob"))
        add("path", inp.get("path"))
    elif name == "Glob":
        add_str(inp.get("pattern"))
        add("path", inp.get("path"))
    elif cls == "exec_read":
        argv = gate_argv(inp.get("command")) or []
        rest = argv[argv.index("--") + 1:] if "--" in argv else []
        skip = 0
        if rest and rest[0].split("/")[-1] in SUBCOMMAND_TOOLS:
            for w in rest[1:3]:
                if not LOWER_RE.match(w):
                    break
                skip += 1
        for w in rest[1 + skip:]:
            if not w.startswith("-"):
                if "/" in w:
                    add("path", w)
                else:
                    add_str(w)
    call["tokens"] = out
    return out


def call_paths(call):
    return [tok[1] for tok in call_tokens(call) if tok[0] == "path"]


def elements(path):
    return [e for e in path.split("/") if e]


def same_file(a, b):
    if a == b:
        return True
    ea, eb = elements(a), elements(b)
    return len(ea) >= 2 and len(eb) >= 2 and ea[-2:] == eb[-2:]


def find(tok, text, end=None):
    """Index of a string or path token's first match in text[:end], or -1."""
    t, v = tok[0], tok[1]
    if end is None:
        end = len(text)
    hits = [text.find(v, 0, end)]
    if t == "path":
        elems = elements(v)
        if len(elems) >= 2:
            hits.append(text.find("/".join(elems[-2:]), 0, end))
    hits = [h for h in hits if h >= 0]
    return min(hits) if hits else -1


def find_range(tok, text, paths):
    """Index of the first line number marker inside the range that is attached
    to the range's file, or -1. `paths` are the path tokens of the call whose
    result `text` is, or None when `text` is no call's result."""
    path, first, last = tok[2], tok[3], tok[4]
    whole = paths is not None and any(same_file(path, p) for p in paths)
    if not whole and find(("path", path), text) < 0:
        return -1
    best = -1
    for rx in (MARK_RE, HEAD_RE):
        for m in rx.finditer(text):
            if best >= 0 and m.start(1) >= best:
                break
            if not first <= int(m.group(1)) <= last:
                continue
            p = m.start(1)
            if not whole:
                ls = text.rfind("\n", 0, p) + 1
                le = text.find("\n", p)
                if find(("path", path), text[ls:le if le >= 0 else len(text)]) < 0:
                    continue
            best = p
            break
    return best


def find_in(tok, pieces):
    """(text, index) of the token's first match over [(text, paths)], or None."""
    for text, paths in pieces:
        p = find_range(tok, text, paths) if tok[0] == "range" else find(tok, text)
        if p >= 0:
            return text, p
    return None


def around(tok, hit):
    """The characters around a (text, index) match, or None for no match."""
    if hit is None:
        return None
    text, p = hit
    return text[max(0, p - AROUND):p + len(tok[1]) + AROUND]


def fold_usage(r, msg):
    """Keep the cache values of a request's latest record that carries them."""
    usage = msg.get("usage") if isinstance(msg.get("usage"), dict) else {}
    if isinstance(usage.get("cache_read_input_tokens"), int):
        r["cache"] = usage["cache_read_input_tokens"]
    if isinstance(usage.get("cache_creation_input_tokens"), int):
        r["creation"] = usage["cache_creation_input_tokens"]


def parse_log(path):
    """The lead's requests, results and source text of one attempt log, and
    its delegates' requests."""
    sid = None
    reqs = OrderedDict()   # message id -> request
    results = {}           # tool_use id -> (text, timestamp)
    result_ords = {}       # tool_use id -> line of its first result
    delegates = OrderedDict()  # parent tool_use id -> delegate
    notifs = {}            # tool_use id -> its first lead `task_notification`
    compacts = []          # lines of the lead's `compact_boundary` records
    user_texts = []        # (line, text) of the lead's user records holding text
    parent_last = {}       # parent tool_use id -> (line, time) of its last record
    dgates = {}            # parent tool_use id -> {"calls": {id: time}, "results": {id: time}}
    events = []            # times of the lead's user and `task_notification` records
    result_times = {}      # tool_use id -> time of its first lead result record carrying one
    parts, pieces, src_ords, src_ends, size = [], [], [], [], 0
    with open(path, encoding="utf-8", errors="replace") as f:
        for n, line in enumerate(f):
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if not isinstance(o, dict):
                continue
            if sid is None and isinstance(o.get("session_id"), str):
                sid = o["session_id"]
            msg = o.get("message") if isinstance(o.get("message"), dict) else {}
            parent = o.get("parent_tool_use_id")
            if parent:
                parent_last[parent] = (n, record_time(o))
                g = dgates.setdefault(parent, {"calls": {}, "results": {}})
                for b in msg.get("content") if isinstance(msg.get("content"), list) else []:
                    if not isinstance(b, dict):
                        continue
                    if (o.get("type") == "assistant" and b.get("type") == "tool_use"
                            and b.get("name") == "Bash" and isinstance(b.get("input"), dict)
                            and gate_argv(b["input"].get("command")) is not None):
                        g["calls"][b.get("id")] = timestamp(o)
                    elif o.get("type") == "user" and b.get("type") == "tool_result":
                        g["results"].setdefault(b.get("tool_use_id"), timestamp(o))
                if o.get("type") == "assistant" and msg.get("id"):
                    d = delegates.get(parent)
                    if d is None:
                        d = delegates[parent] = {"msgs": OrderedDict(), "tool_calls": 0, "models": []}
                    r = d["msgs"].get(msg["id"])
                    if r is None:
                        r = d["msgs"][msg["id"]] = {"cache": None, "creation": None}
                    fold_usage(r, msg)
                    d["tool_calls"] += sum(1 for b in msg.get("content") or []
                                           if isinstance(b, dict) and b.get("type") == "tool_use")
                    if isinstance(msg.get("model"), str) and msg["model"] not in d["models"]:
                        d["models"].append(msg["model"])
                continue
            if o.get("type") == "system":
                if o.get("subtype") == "task_notification":
                    tuid = o.get("tool_use_id")
                    if isinstance(tuid, str) and tuid and tuid not in notifs:
                        usage = o.get("usage") if isinstance(o.get("usage"), dict) else {}
                        notifs[tuid] = {"ord": n, "status": o.get("status"),
                                        "duration_ms": number(usage.get("duration_ms")),
                                        "tool_uses": int_arg(usage.get("tool_uses")),
                                        "ts": record_time(o)}
                    if record_time(o) is not None:
                        events.append(record_time(o))
                elif o.get("subtype") == "compact_boundary":
                    compacts.append(n)
                continue
            ts = timestamp(o)
            rt = record_time(o)
            if o.get("type") == "assistant" and msg.get("id"):
                r = reqs.get(msg["id"])
                if r is None:
                    r = reqs[msg["id"]] = {"ord": n, "ts": ts, "calls": [], "cache": None,
                                           "creation": None, "first": rt, "end": rt,
                                           "context_usage": None}
                if rt is not None:
                    r["end"] = rt
                fold_usage(r, msg)
                usage = msg.get("usage") if isinstance(msg.get("usage"), dict) else {}
                if isinstance(usage.get("cache_read_input_tokens"), int):
                    r["context_usage"] = usage
                for b in msg.get("content") or []:
                    if not isinstance(b, dict) or b.get("type") != "tool_use":
                        continue
                    inp = b.get("input") if isinstance(b.get("input"), dict) else {}
                    r["calls"].append({"id": b.get("id"), "name": b.get("name"), "input": inp,
                                       "ts": ts, "cls": classify(b.get("name"), inp)})
            elif o.get("type") == "user":
                cont = msg.get("content")
                texts = []
                if rt is not None:
                    events.append(rt)
                if isinstance(cont, str):
                    texts.append((cont, None))
                for b in cont if isinstance(cont, list) else []:
                    if not isinstance(b, dict):
                        continue
                    if b.get("type") == "text":
                        texts.append((b.get("text") or "", None))
                    elif b.get("type") == "tool_result":
                        t = result_text(b.get("content"))
                        texts.append((t, b.get("tool_use_id") or ""))
                        if rt is not None:
                            result_times.setdefault(b.get("tool_use_id"), rt)
                        if b.get("tool_use_id") not in results:
                            results[b.get("tool_use_id")] = (t, ts)
                            result_ords[b.get("tool_use_id")] = n
                for t, tuid in texts:
                    parts.append(t)
                    pieces.append((t, tuid))
                    size += len(t) + 1
                    src_ords.append(n)
                    src_ends.append(size)
                plain = [t for t, tuid in texts if tuid is None]
                if plain:
                    user_texts.append((n, "\n".join(plain)))
    reqs = list(reqs.values())
    calls = dict((c["id"], c) for r in reqs for c in r["calls"] if c["id"])
    return {"sid": sid, "reqs": reqs, "results": results, "calls": calls,
            "src": "\n".join(parts) + ("\n" if parts else ""), "src_pieces": pieces,
            "src_ords": src_ords, "src_ends": src_ends, "result_ords": result_ords,
            "delegates": delegates, "notifs": notifs, "compacts": compacts,
            "user_texts": user_texts, "parent_last": parent_last, "dgates": dgates,
            "events": sorted(events), "result_times": result_times}


def source_hit(tok, log, k, end):
    """(text, index) of the token's first match in the source text before the
    chain — the first `k` pieces, `end` characters of the joined text — or None."""
    if tok[0] != "range":
        p = find(tok, log["src"], end)
        return (log["src"], p) if p >= 0 else None
    for n in range(k):
        text, tuid = log["src_pieces"][n]
        if tuid is None:
            paths = None
        else:
            call = log["calls"].get(tuid)
            paths = call_paths(call) if call is not None else []
        p = find_range(tok, text, paths)
        if p >= 0:
            return text, p
    return None


def read_only(req):
    return bool(req["calls"]) and all(c["cls"] != "other" for c in req["calls"])


def chains_of(log):
    """Every chain: its first request index, length, judged calls and depth."""
    reqs, results, out = log["reqs"], log["results"], []
    spans, start = [], None
    for i, r in enumerate(reqs + [None]):
        if r is not None and read_only(r):
            if start is None:
                start = i
            continue
        if start is not None and i - start >= CHAIN_MIN:
            spans.append((start, i - start))
        start = None
    for start, length in spans:
        k = bisect.bisect_left(log["src_ords"], reqs[start]["ord"])
        end = log["src_ends"][k - 1] if k else 0
        rcalls = [None] + [[(results[c["id"]][0], call_paths(c)) for c in reqs[start + p]["calls"]
                            if c["id"] in results] for p in range(length)]
        depth, judged = [None, 1], []
        for i in range(2, length + 1):
            deps_of_req = set()
            for ci, c in enumerate(reqs[start + i - 1]["calls"]):
                toks, evidence = call_tokens(c), []
                for tok in toks:
                    hits = [j for j in range(1, i) if find_in(tok, rcalls[j]) is not None]
                    if hits and source_hit(tok, log, k, end) is None:
                        evidence += [token_ref(tok, request=j) for j in hits]
                deps_of_req.update(e["request"] for e in evidence)
                judged.append({"req": start + i - 1, "call": ci, "request_in_chain": i,
                               "tokens": toks, "evidence": evidence,
                               "verdict": DEPENDENT if evidence else INDEPENDENT})
            depth.append(1 + max([depth[j] for j in deps_of_req] or [0]))
        out.append({"start": start, "length": length, "judged": judged, "k": k, "end": end,
                    "rcalls": rcalls, "max_depth": max(depth[1:])})
    return out


def token_ref(tok, **more):
    """A token as JSON: its value, and the file of a line range."""
    ref = OrderedDict([("token", tok[1])])
    if tok[0] == "range":
        ref["file"] = tok[2]
    ref.update(more)
    return ref


def empty():
    d = dict((k, 0) for k in COUNTS)
    for key, _ in PER_LOG:
        d[key] = []
    for key in LISTS:
        d[key] = []
    return d


def skill_read(call, run):
    """Whether a call Reads a skill or shared document of the run's plugin copy,
    or a lead read set phase file."""
    path = call["input"].get("file_path") if call["name"] == "Read" else None
    if not isinstance(path, str):
        return False
    if "/lead-read/" in path:
        return True
    if run is None or not path.endswith(".md"):
        return False
    path = os.path.normpath(path)
    for base in (os.path.abspath(run), os.path.realpath(run)):
        prefix = base.rstrip("/") + "/plugin/"
        if path.startswith(prefix) and "skills/" in path[len(prefix):]:
            return True
    return False


def median(values):
    if not values:
        return None
    s = sorted(values)
    n = len(s)
    if n % 2:
        return s[n // 2]
    return (s[n // 2 - 1] + s[n // 2]) / 2.0


def return_point(log, parent, call, background):
    """(line, time, source) of a delegate's return, or (None, None, None): the
    first lead `task_notification` naming the call, else for a background
    delegate its last record, for a foreground one the call's result."""
    notif = log["notifs"].get(parent)
    if notif is not None:
        return notif["ord"], notif["ts"], "notification"
    if background and parent in log["parent_last"]:
        line, t = log["parent_last"][parent]
        return line, t, "delegate-end"
    if not background and parent in log["result_ords"]:
        return log["result_ords"][parent], log["results"][parent][1], "tool_result"
    return None, None, None


def undecided_count(log, anchor):
    """The lines starting with `미정` in the first lead user text after the line
    `anchor`, or None when there is no anchor or no such text."""
    if anchor is None:
        return None
    for line, text in log["user_texts"]:
        if line > anchor:
            return sum(1 for ln in text.splitlines() if ln.lstrip().startswith(UNDECIDED))
    return None


def delegate_calls(log, c, label):
    """Add the log's delegates to the counts and their entries to the list."""
    reqs, results = log["reqs"], log["results"]
    ords = [r["ord"] for r in reqs]

    def next_request(line):
        """Index of the first lead request whose first record is after `line`."""
        if line is None:
            return None
        i = bisect.bisect_right(ords, line)
        return i if i < len(reqs) else None

    for parent, d in log["delegates"].items():
        msgs = list(d["msgs"].values())
        read = sum(m["cache"] for m in msgs if m["cache"] is not None)
        creation = sum(m["creation"] for m in msgs if m["creation"] is not None)
        c["delegate_requests"] += len(msgs)
        c["delegate_cache_read_tokens"] += read
        c["delegate_cache_creation_tokens"] += creation
        for model in d["models"]:
            if model not in c["delegate_model_list"]:
                c["delegate_model_list"].append(model)
        call = log["calls"].get(parent)
        sub = call["input"].get("subagent_type") if call is not None else None
        sub = sub if isinstance(sub, str) else None
        res_text, res_ts = results.get(parent, (None, None))
        background = call is not None and (
            call["input"].get("run_in_background") is True
            or (isinstance(res_text, str) and res_text.startswith(ASYNC_PREFIX)))
        ret_line, ret_ts, source = return_point(log, parent, call, background)
        notif = log["notifs"].get(parent)
        if notif is not None and notif["duration_ms"] is not None:
            wall = notif["duration_ms"] / 1000.0
        elif ret_ts is not None and call is not None and call["ts"] is not None:
            wall = ret_ts - call["ts"]
        else:
            wall = None
        i = next_request(ret_line)
        nxt = reqs[i]["creation"] if i is not None else None
        idle = (reqs[i]["ts"] - reqs[i - 1]["ts"]
                if i and reqs[i]["ts"] is not None and reqs[i - 1]["ts"] is not None else None)
        post = None
        if ret_line is not None:
            post = 0
            k = i if i is not None else len(reqs)
            while k < len(reqs) and read_only(reqs[k]):
                post += 1
                k += 1
        j = next_request(log["result_ords"].get(parent))
        nxt_at = reqs[j]["creation"] if j is not None else None
        g = log["dgates"].get(parent, {"calls": {}, "results": {}})
        gate_seconds = sum(g["results"][t] - s for t, s in g["calls"].items()
                           if s is not None and g["results"].get(t) is not None)
        anchor = notif["ord"] if background and notif is not None else (
            None if background else log["result_ords"].get(parent))
        tool_calls = d["tool_calls"]
        if sub in EXPLORE_TYPES:
            c["absorbed_tool_calls"] += tool_calls
        c["delegate_call_list"].append(OrderedDict([
            ("id", "%s/%s" % (label, parent) if label else parent),
            ("subagent_type", sub), ("background", background), ("return_source", source),
            ("requests", len(msgs)), ("tool_calls", tool_calls),
            ("cache_read", read), ("cache_creation", creation),
            ("wall_seconds", wall), ("idle_seconds", idle),
            ("gate_calls", len(g["calls"])), ("gate_seconds", gate_seconds),
            ("next_lead_cache_creation", nxt), ("next_lead_cache_creation_at_result", nxt_at),
            ("undecided_count", undecided_count(log, anchor)),
            ("post_return_lead_read_requests", post),
            ("rho_est", float(len(msgs)) / (tool_calls / CALLS_PER_CHAIN_REQUEST)
             if tool_calls else None)]))


def lead_gate_call(call):
    """Whether a lead call is a `Bash` call whose command's first word, split at
    the first space, ends in `gate.sh`."""
    cmd = call["input"].get("command") if call["name"] == "Bash" else None
    return isinstance(cmd, str) and cmd.split(" ", 1)[0].endswith("gate.sh")


def gate_waits(log, c):
    """Add the log's lead gate calls, gate bundles, gate latencies and missed
    cache rewrites by cause to the counts."""
    events, rtimes = log["events"], log["result_times"]
    prev = None
    for r in log["reqs"]:
        gates = [call["id"] for call in r["calls"] if lead_gate_call(call)]
        c["lead_gate_calls"] += len(gates)
        if len(gates) >= GATE_BUNDLE:
            c["lead_gate3plus_responses"] += 1
        usage = r["context_usage"] or {}
        read = usage.get("cache_read_input_tokens") or 0
        context = (read + (usage.get("cache_creation_input_tokens") or 0)
                   + (usage.get("input_tokens") or 0))
        k = bisect.bisect_right(events, r["first"]) if r["first"] is not None else 0
        start = events[k - 1] if k else r["first"]
        if (prev is not None and start is not None and prev["end"] is not None
                and start < prev["end"]):
            start = prev["end"]
        last = r["end"]
        for gid in gates:
            at = rtimes.get(gid)
            if at is not None and last is not None:
                c["lead_gate_latency_s"].append(at - last)
                last = at
        if prev is not None:
            missed = max(0, prev["context"] - read)
            if missed >= MISS_MIN and None not in (start, prev["start"], prev["end"]):
                gap, wait = start - prev["start"], start - prev["end"]
                gen = prev["end"] - prev["start"]
                if gap < CACHE_TTL:
                    cause = "within_ttl"
                elif not prev["tools"]:
                    cause = "wait_notification"
                elif wait >= CACHE_TTL:
                    cause = "slow_tool"
                elif gen >= CACHE_TTL:
                    cause = "long_generation"
                else:
                    cause = "gen_plus_tool"
                c["lead_miss_rewrite_" + cause] += missed
        prev = {"context": context, "start": start, "end": r["end"], "tools": len(r["calls"])}


def measure(log, run=None, label=None):
    """The per-log counts and the judged calls' (request, call) indices. `run`
    is the attempt's run directory, whose plugin copy holds its skill files;
    `label` (`<run name>/<stage>#<attempt>`) prefixes the delegate entry ids."""
    c = empty()
    reqs, results = log["reqs"], log["results"]
    untimed = set()
    c["lead_requests"] = len(reqs)
    c["eligible"] = 1 if len(reqs) >= ELIGIBLE_LEAD_REQUESTS else 0
    c["compactions"] = len(log["compacts"])
    delegate_calls(log, c, label)
    gate_waits(log, c)
    seen = set()
    for r in reqs:
        skill = [call for call in r["calls"] if skill_read(call, run)]
        if not skill:
            continue
        paths = [os.path.normpath(call["input"]["file_path"]) for call in skill]
        chars = sum(len(results.get(call["id"], ("", None))[0] or "") for call in skill)
        part = "skill_entry" if any(p not in seen for p in paths) else "skill_recovery"
        seen.update(paths)
        c[part] += 1
        c[part + "_chars"] += chars
    for r in reqs:
        if r["cache"] is not None:
            c["lead_all_cache_read_tokens"] += r["cache"]
        if r["creation"] is not None:
            c["lead_cache_creation_tokens"] += r["creation"]
        c["agent_calls"] += sum(1 for call in r["calls"] if call["name"] == AGENT_TOOL)
        if any(skill_read(call, run) for call in r["calls"]):
            c["skill_read_requests"] += 1
        if len(r["calls"]) == 1:
            c["single"] += 1
        if read_only(r):
            c["read_only"] += 1
        for call in r["calls"]:
            if call["cls"] == "dedicated":
                c["dedicated_reads"] += 1
            elif call["cls"] == "snapshot":
                c["snapshot_calls"] += 1
            elif call["cls"] == "exec_read":
                c["exec_reads"] += 1
                rt = results.get(call["id"], (None, None))[1]
                if call["ts"] is None or rt is None:
                    untimed.add(id(call))
                else:
                    c["exec_wait_s"] += rt - call["ts"]
    chains = chains_of(log)
    c["no_start"] = 1 if not chains or chains[0]["start"] > 2 else 0
    judged = []
    for ch in chains:
        c["chains"] += 1
        c["chain_requests"] += ch["length"]
        c["reducible_requests"] += ch["length"] - ch["max_depth"]
        for r in reqs[ch["start"]:ch["start"] + ch["length"]]:
            c["chain_calls"] += len(r["calls"])
            if r["cache"] is not None:
                c["chain_cache_read_tokens"] += r["cache"]
            timed = []
            for call in r["calls"]:
                rt = results.get(call["id"], (None, None))[1]
                if call["ts"] is None or rt is None:
                    untimed.add(id(call))
                else:
                    timed.append((call["ts"], rt))
            if timed:
                c["chain_wall_s"] += max(t for _, t in timed) - min(t for t, _ in timed)
        for j in ch["judged"]:
            c["judged_calls"] += 1
            if j["verdict"] == INDEPENDENT:
                c["batchable_calls"] += 1
            judged.append((j["req"], j["call"]))
    c["untimed_calls"] = len(untimed)
    return c, judged


def add(acc, c):
    acc["stages"] += 1
    for key in COUNTS[1:]:
        acc[key] += c[key]
    for key, count in PER_LOG:
        acc[key].append(c[count])
    for key in LISTS:
        acc[key] += c[key]


def pct(x, n):
    return 100.0 * x / n if n else None


def per_stage(x, a):
    return float(x) / a["stages"] if a["stages"] else None


def summed_read(a):
    return a["lead_all_cache_read_tokens"] + a["delegate_cache_read_tokens"]


def summed_creation(a):
    return a["lead_cache_creation_tokens"] + a["delegate_cache_creation_tokens"]


def weighted_units(a):
    return READ_WEIGHT * summed_read(a) + CREATION_WEIGHT * summed_creation(a)


def finish(a):
    k = OrderedDict()
    k["stages"] = a["stages"]
    k["lead_requests"] = a["lead_requests"]
    k["single_tool_pct"] = pct(a["single"], a["lead_requests"])
    k["read_only_pct"] = pct(a["read_only"], a["lead_requests"])
    k["chains"] = a["chains"]
    k["chain_requests"] = a["chain_requests"]
    k["chain_requests_pct"] = pct(a["chain_requests"], a["lead_requests"])
    k["judged_calls"] = a["judged_calls"]
    k["batchable_calls"] = a["batchable_calls"]
    k["batchable_call_pct"] = pct(a["batchable_calls"], a["judged_calls"])
    k["reducible_requests"] = a["reducible_requests"]
    k["reducible_pct"] = pct(a["reducible_requests"], a["chain_requests"])
    k["exec_reads"] = a["exec_reads"]
    k["dedicated_reads"] = a["dedicated_reads"]
    k["snapshot_calls"] = a["snapshot_calls"]
    k["exec_read_wait_h"] = a["exec_wait_s"] / 3600.0
    k["chain_wall_h"] = a["chain_wall_s"] / 3600.0
    k["untimed_calls"] = a["untimed_calls"]
    k["chain_cache_read_tokens"] = a["chain_cache_read_tokens"]
    k["reducible_cache_read_est"] = (float(a["reducible_requests"]) * a["chain_cache_read_tokens"]
                                     / a["chain_requests"] if a["chain_requests"] else None)
    k["chain_requests_median"] = median(a["chain_list"])
    k["skill_read_requests"] = a["skill_read_requests"]
    k["skill_read_requests_per_stage"] = (float(a["skill_read_requests"]) / a["stages"]
                                          if a["stages"] else None)
    k["skill_read_requests_median"] = median(a["skill_list"])
    for key in ("lead_all_cache_read_tokens", "lead_cache_creation_tokens", "delegate_requests",
                "delegate_cache_read_tokens", "delegate_cache_creation_tokens"):
        k[key] = a[key]
    k["summed_cache_read_tokens"] = summed_read(a)
    k["summed_cache_creation_tokens"] = summed_creation(a)
    k["summed_weighted_cache_units"] = weighted_units(a)
    k["summed_cache_read_tokens_per_stage"] = per_stage(summed_read(a), a)
    k["summed_cache_creation_tokens_per_stage"] = per_stage(summed_creation(a), a)
    k["summed_weighted_cache_units_per_stage"] = per_stage(weighted_units(a), a)
    k["agent_calls"] = a["agent_calls"]
    stages = a["stages"]
    explore = [d for d in a["delegate_call_list"] if d["subagent_type"] in EXPLORE_TYPES]
    returned = [d for d in explore if d["return_source"] is not None]

    def cold(ds, field="next_lead_cache_creation"):
        return sum(1 for d in ds if (d[field] or 0) > COLD_CREATION)

    k["cold_return_n"] = len(returned)
    k["cold_returns"] = cold(returned)
    k["cold_return_pct"] = pct(cold(returned), len(returned))
    k["cold_returns_at_result"] = cold(returned, "next_lead_cache_creation_at_result")
    k["cold_return_pct_at_result"] = pct(k["cold_returns_at_result"], len(returned))
    for mode, flag in (("background", True), ("foreground", False)):
        ds = [d for d in returned if d["background"] is flag]
        k["cold_return_pct_" + mode] = pct(cold(ds), len(ds))
    k["rho_est_median"] = median([d["rho_est"] for d in explore if d["rho_est"] is not None])
    walls = sorted(d["wall_seconds"] for d in explore if d["wall_seconds"] is not None)
    k["delegate_wall_seconds_p90"] = (walls[max(0, -(-len(walls) * 9 // 10) - 1)]
                                      if walls else None)
    k["delegate_wall_over_240_pct"] = pct(sum(1 for w in walls if w > WALL_LIMIT), len(walls))
    absorbed = a["absorbed_tool_calls"] / CALLS_PER_CHAIN_REQUEST
    k["absorbed_chain_share"] = (absorbed / (a["chain_requests"] + absorbed)
                                 if a["chain_requests"] + absorbed else None)
    k["absorbed_call_share"] = (float(a["absorbed_tool_calls"])
                                / (a["absorbed_tool_calls"] + a["chain_calls"])
                                if a["absorbed_tool_calls"] + a["chain_calls"] else None)
    k["no_start_chain_stage_pct"] = pct(a["no_start"], stages)
    k["lead_weighted_cache_units_per_stage"] = per_stage(
        READ_WEIGHT * a["lead_all_cache_read_tokens"]
        + CREATION_WEIGHT * a["lead_cache_creation_tokens"], a)
    k["compactions_per_stage"] = per_stage(a["compactions"], a)
    k["skill_read_requests_entry"] = per_stage(a["skill_entry"], a)
    k["skill_read_requests_recovery"] = per_stage(a["skill_recovery"], a)
    k["skill_read_chars_entry"] = per_stage(a["skill_entry_chars"], a)
    k["skill_read_chars_recovery"] = per_stage(a["skill_recovery_chars"], a)
    k["skill_read_requests_max"] = max(a["skill_list"]) if a["skill_list"] else None
    k["recovery_requests_per_compaction"] = (float(a["skill_recovery"]) / a["compactions"]
                                             if a["compactions"] else None)
    k["eligible_stages"] = a["eligible"]
    n = a["term_n"]
    k["abnormal_terminal_share"] = float(a["abnormal"]) / n if n else None
    k["abnormal_terminal_share_n"] = n
    k["abnormal_terminal_count"] = a["abnormal"]
    audits = OrderedDict()
    for run_name, value in a["audit_list"]:
        audits[run_name] = value
    values = [v for v in audits.values() if v is not None]
    k["audit_findings_mean"] = float(sum(values)) / len(values) if values else None
    k["audit_findings_max"] = max(values) if values else None
    k["audit_findings_mean_n"] = k["audit_findings_max_n"] = len(values)
    for field in ("ladder_unsettled_per_stage", "ladder_unsettled_open_share"):
        k[field] = float(a["ladder_open"]) / n if n else None
        k[field + "_n"] = n
        k[field + "_count"] = a["ladder_open"]
    for key in ["lead_gate_calls", "lead_gate3plus_responses"] + MISS_FIELDS:
        k[key] = a[key]
        k[key + "_per_stage"] = per_stage(a[key], a)
    lat = sorted(a["lead_gate_latency_s"])
    for name, q in GATE_QUANTILES:
        k["lead_gate_latency_%s_s" % name] = lat[int(len(lat) * q)] if lat else None
    k["delegate_models"] = sorted(set(a["delegate_model_list"]))
    k["delegate_calls"] = list(a["delegate_call_list"])
    return k


def solo_row(a):
    """A `design/solo` row: the common row and the two per-stage chain fields
    no other row carries."""
    k = finish(a)
    k["chain_requests_per_stage"] = per_stage(a["chain_requests"], a)
    k["chain_cache_read_tokens_per_stage"] = per_stage(a["chain_cache_read_tokens"], a)
    return k


def fixed_mix(arms):
    """The solo and discuss rows' per-stage values weighted by the frozen
    window's stage shares."""
    total = float(sum(n for _, n in FIXED_MIX))
    weights = [(arms[arm], n / total) for arm, n in FIXED_MIX]
    mix = OrderedDict([("weights", OrderedDict((arm, n / total) for arm, n in FIXED_MIX))])
    ready = all(a["stages"] for a, _ in weights)

    def mean(value):
        return sum(w * per_stage(value(a), a) for a, w in weights) if ready else None

    chain, lead = mean(lambda a: a["chain_requests"]), mean(lambda a: a["lead_requests"])
    mix["chain_requests_pct"] = pct(chain, lead) if ready else None
    mix["skill_read_requests_per_stage"] = mean(lambda a: a["skill_read_requests"])
    mix["summed_cache_read_tokens_per_stage"] = mean(summed_read)
    mix["summed_weighted_cache_units_per_stage"] = mean(weighted_units)
    mix["unknown_stages"] = arms[UNKNOWN_ARM]["stages"]
    return mix


def fmt(v, digits=1, pct_=False):
    if v is None:
        return "-"
    s = ("{:,.%df}" % digits).format(v) if isinstance(v, float) else "{:,}".format(v)
    return s + ("%" if pct_ else "")


def cell(field, v):
    if field in PCT_FIELDS:
        return fmt(v, pct_=True)
    if field in HOUR_FIELDS:
        return fmt(v, digits=2)
    if field == "reducible_cache_read_est":
        return fmt(v, digits=0)
    return fmt(v)


def render_table(doc):
    sc = doc["scope"]
    head = "measure-read-chains: 런 루트 %s" % sc.get("runs_root")
    if sc.get("since"):
        head += " · 시작일 %s 이후" % sc["since"]
    if sc.get("until"):
        head += " · 시작일 %s 까지" % sc["until"]
    if sc.get("min_plugin_version"):
        head += " · 플러그인 %s 이상" % sc["min_plugin_version"]
    if sc.get("max_plugin_version"):
        head += " · 플러그인 %s 미만" % sc["max_plugin_version"]
    if sc.get("names_file"):
        head += " · 이름 파일 %s" % sc["names_file"]
    scope_line = ("적용 범위: 읽은 런 %d · ledger-path 나 log/ 가 없어 건너뜀 %d · 시작일로 건너뜀 %d · "
                  "플러그인 판으로 건너뜀 %d · 시도 로그 %d · 미분류 %d" % (
                      sc["runs"], sc["skipped_incomplete"], sc["skipped_since"],
                      sc["skipped_version"], sc["attempt_logs"], sc["unclassified_logs"]))
    if sc.get("names_file"):
        scope_line += " · 이름 파일로 건너뜀 %d" % sc.get("skipped_names", 0)
    lines = [head, scope_line]
    lines.append(" | ".join(["종류"] + FIELDS))
    lines.append(" | ".join(["---"] * (len(FIELDS) + 1)))
    body = (list(doc["kinds"].items()) + list((doc.get("arms") or {}).items())
            + [("미분류", doc["unclassified"]), ("합계", doc["total"])])
    for name, k in body:
        lines.append(" | ".join([name] + [cell(f, k.get(f)) for f in FIELDS]))
    return "\n".join(lines)


def j1(v):
    return json.dumps(v, ensure_ascii=False, sort_keys=True)


def render_samples(doc):
    samples = doc.get("samples")
    if not isinstance(samples, list):
        raise UsageError("the object holds no samples (run --json with --sample N --seed S)")
    lines = ["measure-read-chains: 표본 %d개 — 기계 판정과 그 근거는 싣지 않는다" % len(samples)]
    for n, s in enumerate(samples, 1):
        p = s["position"]
        lines.append("")
        lines.append("## %d. %s" % (n, s["id"]))
        lines.append("- 종류: %s" % (s.get("kind") or "미분류"))
        lines.append("- 위치: 로그의 %d 번째 요청에서 시작한 길이 %d 연쇄의 %d 번째 요청, 그 요청의 %d 번째 호출" % (
            p["chain_first_request"], p["chain_length"], p["request_in_chain"], p["call_in_request"]))
        lines.append("- 호출: %s %s" % (s["tool"], j1(s["input"])))
        for prev in s["previous"]:
            lines.append("- 앞 요청 %d:" % prev["request_in_chain"])
            for c in prev["calls"]:
                lines.append("  - %s %s" % (c["tool"], j1(c["input"])))
                lines.append("    결과 앞 %d자: %s" % (HEAD, j1(c["result_head"])))
        if not s["tokens"]:
            lines.append("- 토큰: %s" % NONE)
        for t in s["tokens"]:
            lines.append("- 토큰 %s %s%s:" % (t["type"], j1(t["token"]),
                                            " 파일 %s" % j1(t["file"]) if "file" in t else ""))
            lines.append("  - 연쇄 앞 원천 글: %s" % (t["before_chain"] if t["before_chain"] == NONE
                                                 else j1(t["before_chain"])))
            lines.append("  - 연쇄 결과: %s" % (t["chain_results"] if t["chain_results"] == NONE
                                             else j1(t["chain_results"])))
    return "\n".join(lines)


def build_samples(population, n, seed):
    """Draw N judged calls and describe each from a second read of its log."""
    picked = sorted(random.Random(seed).sample(range(len(population)), min(n, len(population))))
    by_log = OrderedDict()
    for i in picked:
        by_log.setdefault(population[i][2], []).append(population[i])
    out = []
    for path, refs in by_log.items():
        log = parse_log(path)
        reqs, results = log["reqs"], log["results"]
        index = {}
        for ch in chains_of(log):
            for j in ch["judged"]:
                index[(j["req"], j["call"])] = (ch, j)
        for run, logname, _, kind, ri, ci in refs:
            ch, j = index[(ri, ci)]
            call, i = reqs[ri]["calls"][ci], j["request_in_chain"]
            prev = []
            for pj in range(max(1, i - NEAREST), i):
                prev.append({"request_in_chain": pj, "calls": [
                    {"tool": c["name"], "input": c["input"],
                     "result_head": results.get(c["id"], ("", None))[0][:HEAD]}
                    for c in reqs[ch["start"] + pj - 1]["calls"]]})
            toks = []
            for tok in j["tokens"]:
                before = around(tok, source_hit(tok, log, ch["k"], ch["end"]))
                found = None
                for pj in range(1, i):
                    found = around(tok, find_in(tok, ch["rcalls"][pj]))
                    if found is not None:
                        break
                ref = token_ref(tok, before_chain=NONE if before is None else before,
                                chain_results=NONE if found is None else found)
                ref["type"] = tok[0]
                ref.move_to_end("type", last=False)
                toks.append(ref)
            out.append(OrderedDict([
                ("id", "%s/%s/%s" % (run, logname[:-len(".json")], call["id"])), ("kind", kind),
                ("position", OrderedDict([("chain_first_request", ch["start"] + 1),
                                          ("chain_length", ch["length"]),
                                          ("request_in_chain", i), ("call_in_request", ci + 1)])),
                ("tool", call["name"]), ("input", call["input"]),
                ("verdict", j["verdict"]), ("evidence", j["evidence"]),
                ("previous", prev), ("tokens", toks)]))
    return out


def load_object(path):
    text = read_file(path)
    try:
        doc = json.loads(text) if text is not None else None
    except ValueError:
        doc = None
    if not isinstance(doc, dict):
        raise UsageError("not an object --json printed: %s" % path)
    return doc


def agreement(vpath, paths):
    objs = []
    machine = {}
    for p in paths:
        doc = load_object(p)
        if not isinstance(doc.get("samples"), list):
            raise UsageError("the object holds no samples: %s" % p)
        ids = []
        for s in doc["samples"]:
            machine[s["id"]] = s["verdict"]
            ids.append(s["id"])
        objs.append((p, ids))
    text = read_file(vpath)
    if text is None:
        raise UsageError("cannot read the verdict file: %s" % vpath)
    lead = {}
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 2:
            raise UsageError("line %d: expected <id><TAB><verdict>" % n)
        sid, v = parts[0], parts[1].strip()
        if v not in VERDICTS:
            raise UsageError("line %d: unknown verdict %r" % (n, v))
        if sid not in machine:
            raise UsageError("line %d: no sample has the id %r" % (n, sid))
        if sid in lead:
            raise UsageError("line %d: the id %r appears twice" % (n, sid))
        lead[sid] = v
    missing = [i for i in machine if i not in lead]
    if missing:
        raise UsageError("no verdict for %d sample(s), first %r" % (len(missing), missing[0]))

    def row(name, ids):
        agree = sum(1 for i in ids if machine[i] == lead[i])
        mi = sum(1 for i in ids if machine[i] == INDEPENDENT and lead[i] == DEPENDENT)
        md = sum(1 for i in ids if machine[i] == DEPENDENT and lead[i] == INDEPENDENT)
        return "%s | %d | %d | %s | %d | %d" % (name, len(ids), agree,
                                               fmt(pct(agree, len(ids)), pct_=True), mi, md)

    lines = ["measure-read-chains: 일치율 — 판정 파일 %s" % vpath,
             "객체 | 표본 | 일치 | 일치율 | 기계 독립·리드 의존 | 기계 의존·리드 독립",
             " | ".join(["---"] * 6)]
    for p, ids in objs:
        lines.append(row(p, ids))
    lines.append(row("합계", [i for _, ids in objs for i in ids]))
    return "\n".join(lines)


def arm_of(run):
    """The design arm the run's dispatch prompts name, or `design/미상`."""
    d = os.path.join(run, "dispatch-prompt")
    try:
        names = sorted(os.listdir(d))
    except OSError:
        names = []
    found = set()
    for n in names:
        p = os.path.join(d, n)
        text = read_file(p) if os.path.isfile(p) else None
        for arm, skill in ARM_SKILLS:
            if text and skill in text:
                found.add(arm)
    return found.pop() if len(found) == 1 else UNKNOWN_ARM


def read_names(path):
    """The run names of a names file, or None when it cannot be read."""
    text = read_file(path)
    if text is None:
        return None
    return [s.strip() for s in text.splitlines() if s.strip()]


def collect(args, names=None, audit=None):
    """Read the runs: the scope counts, one entry per attempt log (`name`,
    `log`, `kind`, `arm`, `c` — the arm only for a design log), and the judged
    calls for the sample."""
    scope = OrderedDict([
        ("runs_root", args.runs_root),
        ("since", args.since.isoformat() if args.since else None),
        ("until", args.until.isoformat() if args.until else None),
        ("min_plugin_version", ".".join(map(str, args.min_plugin_version))
         if args.min_plugin_version else None),
        ("max_plugin_version", ".".join(map(str, args.max_plugin_version))
         if args.max_plugin_version else None),
        ("names_file", args.names_file),
        ("audit_findings", list(args.audit_findings or [])),
        ("runs", 0), ("skipped_incomplete", 0), ("skipped_since", 0),
        ("skipped_version", 0), ("skipped_names", 0), ("attempt_logs", 0),
        ("unclassified_logs", 0), ("halts_read", 0), ("halts_unpaired", 0),
        ("halts_malformed", 0), ("runs_audit_mapped", 0)])
    attempts, population = [], []
    for name in sorted(os.listdir(args.runs_root)):
        run = os.path.join(args.runs_root, name)
        if not os.path.isdir(run):
            continue
        if names is not None and name not in names:
            scope["skipped_names"] += 1
            continue
        arm = None
        logdir = os.path.join(run, "log")
        if not os.path.isfile(os.path.join(run, "ledger-path")) or not os.path.isdir(logdir):
            scope["skipped_incomplete"] += 1
            continue
        if args.since is not None or args.until is not None:
            d = run_date(run)
            if d is None or (args.since and d < args.since) or (args.until and d > args.until):
                scope["skipped_since"] += 1
                continue
        if args.min_plugin_version is not None or args.max_plugin_version is not None:
            v = plugin_version(run)
            if (v is None or (args.min_plugin_version and v < args.min_plugin_version)
                    or (args.max_plugin_version and v >= args.max_plugin_version)):
                scope["skipped_version"] += 1
                continue
        scope["runs"] += 1
        ledger = (read_file(os.path.join(run, "ledger-path")) or "").strip()
        lrows = ledger_rows(ledger)
        rows = read_ledger(ledger, lrows)
        keys = set((r.get("스테이지"), r.get("실행 버전")) for r in lrows)
        halts, malformed = read_halts(run)
        scope["halts_read"] += len(halts)
        scope["halts_malformed"] += malformed
        ladder = set()
        for stage, n, flag in halts:
            if (stage, n) not in keys:
                scope["halts_unpaired"] += 1
            elif flag:
                ladder.add((stage, n))
        found = audit_value(audit, run_slug(ledger, name), name) if audit is not None else None
        if found is not None:
            scope["runs_audit_mapped"] += 1
        for logname in sorted(os.listdir(logdir)):
            m = LOG_RE.match(logname)
            if not m:
                continue
            scope["attempt_logs"] += 1
            path = os.path.join(logdir, logname)
            log = parse_log(path)
            c, judged = measure(log, run, "%s/%s" % (name, logname[:-len(".json")]))
            kind = kind_of(rows, log["sid"], m.group(1), m.group(2)) if log["sid"] else None
            if kind is None:
                scope["unclassified_logs"] += 1
            else:
                term, settled = terminal_of(lrows, kind, m.group(1), m.group(2))
                if term is not None:
                    c["term_n"] = 1
                    c["abnormal"] = 0 if settled else 1
                    c["ladder_open"] = (1 if (m.group(1), m.group(2)) in ladder
                                        and term != NORMAL_END else 0)
            c["audit_list"] = [(name, found)]
            if kind == "design" and arm is None:
                arm = arm_of(run)
            attempts.append({"name": name, "log": logname, "kind": kind,
                             "arm": arm if kind == "design" else None, "c": c})
            if args.sample is not None:
                population += [(name, logname, path, kind, ri, ci) for ri, ci in judged]
    return scope, attempts, population


def eligible_discuss(e):
    return e["arm"] == DISCUSS and e["c"]["lead_requests"] >= ELIGIBLE_LEAD_REQUESTS


def acc_of(attempts, keep):
    a = empty()
    for e in attempts:
        if keep(e):
            add(a, e["c"])
    return a


def measure_runs(args, names=None, audit=None, collected=None):
    scope, attempts, population = collected or collect(args, names, audit)
    accs = OrderedDict((k, empty()) for k in KINDS)
    arms = OrderedDict((a, empty()) for a in ARMS)
    unclassified = empty()
    for e in attempts:
        if e["kind"] is None:
            add(unclassified, e["c"])
        else:
            add(accs.setdefault(e["kind"], empty()), e["c"])
        if e["kind"] == "design":
            add(arms[e["arm"]], e["c"])

    total = empty()
    for acc in accs.values():
        for key in total:
            total[key] += acc[key]
    doc = OrderedDict([("scope", scope),
                       ("kinds", OrderedDict((k, finish(a)) for k, a in accs.items())),
                       ("arms", OrderedDict((k, solo_row(a) if k == SOLO else finish(a))
                                            for k, a in arms.items())),
                       ("design_fixed_mix", fixed_mix(arms)),
                       ("unclassified", finish(unclassified)), ("total", finish(total))])
    if args.sample is not None:
        doc["samples"] = build_samples(population, args.sample, args.seed)
    return doc


def baseline_rows(attempts):
    """The two rows a baseline object names: `solo` the `design/solo` attempts,
    `discuss` the eligible `design/discuss` attempts."""
    return OrderedDict([("solo", solo_row(acc_of(attempts, lambda e: e["arm"] == SOLO))),
                        ("discuss", finish(acc_of(attempts, eligible_discuss)))])


def write_baseline(name, path, row):
    """Put the row at the name of the baseline file, keeping every other name.
    An empty file, such as one `mktemp` made, reads as an object with no
    names."""
    doc = OrderedDict()
    if os.path.exists(path):
        text = read_file(path)
        if text is None or text.strip():
            doc = load_object(path)
    doc[name] = row
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(json.dumps(doc, ensure_ascii=False, indent=2) + "\n")
    os.replace(path + ".tmp", path)


def write_window(args, path):
    """Write the `solo-read-v3` window list: the runs in `started-at` order up
    to the first whose running `design/solo` stage total reaches the floor.
    Returns the exit code."""
    _, attempts, _ = collect(args)
    counts = OrderedDict()
    for e in attempts:
        counts[e["name"]] = counts.get(e["name"], 0) + (1 if e["arm"] == SOLO else 0)
    order, unstarted = [], 0
    for name in counts:
        started = run_started(os.path.join(args.runs_root, name))
        if started is None:
            unstarted += 1
        else:
            order.append((started, name))
    order.sort()
    if unstarted:
        sys.stderr.write("measure-read-chains.py: %d run(s) without a numeric started-at "
                         "left out\n" % unstarted)
    chosen, total = [], 0
    for _, name in order:
        chosen.append(name)
        total += counts[name]
        if total >= SOLO_STAGE_FLOOR:
            break
    if total < SOLO_STAGE_FLOOR:
        sys.stderr.write("measure-read-chains.py: %d solo stage(s) in %d run(s), below %d; "
                         "%s not written\n" % (total, len(chosen), SOLO_STAGE_FLOOR, path))
        return 1
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write("".join(n + "\n" for n in chosen))
    os.replace(path + ".tmp", path)
    print("measure-read-chains: 판정 창 목록 %s — 런 %d · 단독 스테이지 %d · %s" % (
        READ3, len(chosen), total, path))
    return 0


def threshold_of(spec, baseline):
    """The threshold a table entry gives, or None when its baseline value is
    missing."""
    if not isinstance(spec, tuple):
        return spec
    op, row, field, const = spec
    base = (baseline or {}).get(row) or {}
    v = base.get(field) if isinstance(base, dict) else None
    v = number(v)
    if op == "or":
        return const if v is None else v
    if v is None:
        return None
    if op == "max":
        return max(v, const)
    if op == "times":
        return v * const
    return v + const


def judge(args, scope, attempts, windows, baseline):
    """The judgment object: every id of the threshold table with its verdict."""
    rows, state = OrderedDict(), OrderedDict()
    keep = {"delegation-v2": lambda e: e["name"] in windows["delegation-v2"] and e["arm"] == SOLO,
            "discuss-lead": lambda e: e["name"] in windows["discuss-lead"] and eligible_discuss(e),
            READ3: lambda e: e["name"] in windows[READ3] and e["arm"] == SOLO}
    late = False
    if args.released and args.as_of:
        late = (args.as_of - args.released[1]).days > DISCUSS_DAYS
    for change in WINDOW_CHANGES:
        if change not in windows:
            rows[change] = None
            state[change] = UNDECIDABLE if change == "discuss-lead" and late else SHORT
            continue
        acc = acc_of(attempts, keep[change])
        row = solo_row(acc) if change == READ3 else finish(acc)
        rows[change] = row
        if change == "delegation-v2":
            ok = row["stages"] >= SOLO_STAGE_FLOOR and row["cold_return_n"] >= DELEGATE_FLOOR
        elif change == READ3:
            ok = row["stages"] >= SOLO_STAGE_FLOOR
        else:
            ok = row["stages"] >= DISCUSS_STAGE_FLOOR
        state[change] = None if ok else (UNDECIDABLE if change == "discuss-lead" and late else SHORT)
    read3 = READ3 in windows
    given = [ch for ch in DESIGN_CHANGES if ch in windows]
    union = None
    if given:
        union = finish(acc_of(attempts, lambda e: any(keep[ch](e) for ch in given)))
    if not given:
        target_state = SHORT
    else:
        bad = [state[ch] for ch in given if state[ch] is not None]
        target_state = (UNDECIDABLE if UNDECIDABLE in bad else SHORT) if bad else None
    row_of = {DESIGN_ROW: (union, target_state),
              SOLO: (rows["delegation-v2"], state["delegation-v2"]),
              DISCUSS: (rows["discuss-lead"], state["discuss-lead"])}
    items = []
    for iid, change, row_name, field, comp, spec in THRESHOLDS:
        if change == READ3:
            if not read3:
                continue
            row, st = rows[READ3], state[READ3]
        else:
            row, st = row_of[row_name]
        value = row.get(field) if row else None
        threshold = threshold_of(spec, baseline)
        n = row.get(ITEM_N.get(field, "stages")) if row else 0
        if st is not None:
            verdict = st
        elif value is None or threshold is None:
            verdict = UNCOMPUTABLE
        elif value > threshold or (comp == ">=" and value == threshold):
            verdict = OVER
        else:
            verdict = PASS
        items.append(OrderedDict([("id", iid), ("change", change),
                                  ("row", row_name if row_name != DISCUSS else DISCUSS + " (적격)"),
                                  ("field", field), ("comparator", comp),
                                  ("threshold", threshold), ("value", value), ("n", n),
                                  ("verdict", verdict)]))
    diag = OrderedDict()
    for name, (row, _) in row_of.items():
        diag[name] = (OrderedDict((f, row.get(f)) for f in DIAGNOSTICS) if row else None)
    if read3:
        diag[READ3] = OrderedDict((f, rows[READ3].get(f)) for f in DIAGNOSTICS)
    win = OrderedDict()
    for change in WINDOW_CHANGES:
        if change == READ3 and not read3:
            continue
        row = rows[change]
        win[change] = OrderedDict([
            ("list", args.window_files.get(change)),
            ("runs", len(windows[change]) if change in windows else 0),
            ("stages", row["stages"] if row else 0),
            ("returned_delegates", row["cold_return_n"] if row else 0),
            ("sample", state[change] or "충족")])
    return OrderedDict([
        ("note", UNIT_NOTE), ("scope", scope),
        ("released", "discuss-lead=%s@%s" % (".".join(map(str, args.released[0])),
                                              args.released[1].isoformat())
         if args.released else None),
        ("as_of", args.as_of.isoformat() if args.as_of else None),
        ("baseline", args.baseline), ("windows", win), ("items", items),
        ("diagnostics", diag),
        ("report", OrderedDict([("halts_unpaired", scope["halts_unpaired"]),
                                ("halts_malformed", scope["halts_malformed"]),
                                ("ladder_limit", LADDER_LIMIT)]))])


def render_judge(doc):
    lines = ["measure-read-chains: 판정 — %s" % doc["note"]]
    for change, w in doc["windows"].items():
        lines.append("판정 창 %s: 목록 %s · 런 %d · 스테이지 %d · 반환 있는 위임 %d · 샘플 %s" % (
            change, w["list"] or "없음", w["runs"], w["stages"], w["returned_delegates"],
            w["sample"]))
    head = ["id", "change", "row", "field", "comparator", "threshold", "value", "n", "verdict"]
    lines.append(" | ".join(head))
    lines.append(" | ".join(["---"] * len(head)))
    for it in doc["items"]:
        lines.append(" | ".join(fmt(it[k], digits=4) if isinstance(it[k], float)
                                else ("-" if it[k] is None else str(it[k])) for k in head))
    r = doc["report"]
    lines.append("원장 행과 짝이 없는 정지 기록 %d · 형식 불량으로 이름이 바뀐 정지 기록 %d · %s" % (
        r["halts_unpaired"], r["halts_malformed"], r["ladder_limit"]))
    return "\n".join(lines)


def pair_arg(s):
    if "=" not in s:
        raise argparse.ArgumentTypeError("expected NAME=VALUE, got %r" % s)
    return tuple(s.split("=", 1))


def released_arg(s):
    change, _, rest = s.partition("=")
    ver, _, day = rest.partition("@")
    if change != "discuss-lead" or version_tuple(ver) is None:
        raise argparse.ArgumentTypeError("expected discuss-lead=X.Y.Z@YYYY-MM-DD, got %r" % s)
    return (version_tuple(ver), date_arg(day))


def read_window_names(ap, args, path, label):
    names = read_names(path)
    if names is None:
        ap.error("cannot read the %s file: %s" % (label, path))
    missing = [n for n in names if not os.path.isdir(os.path.join(args.runs_root, n))]
    if missing:
        sys.stderr.write("measure-read-chains.py: error: %d name(s) of the %s file have no "
                         "run under the runs root: %s\n" % (len(missing), label, " ".join(missing)))
        return None
    return set(names)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="measure-read-chains.py", allow_abbrev=False,
                                 description="Measure batchable read-only chains of unattended stage leads.")
    ap.add_argument("--runs-root")
    ap.add_argument("--since", type=date_arg)
    ap.add_argument("--until", type=date_arg)
    ap.add_argument("--min-plugin-version", type=version_arg)
    ap.add_argument("--max-plugin-version", type=version_arg)
    ap.add_argument("--names-file", metavar="FILE")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--out", metavar="FILE")
    ap.add_argument("--sample", type=count_arg)
    ap.add_argument("--seed", type=int)
    ap.add_argument("--audit-findings", action="append", metavar="FILE")
    ap.add_argument("--judge", action="store_true")
    ap.add_argument("--window", action="append", type=pair_arg, metavar="CHANGE=FILE")
    ap.add_argument("--released", type=released_arg, metavar="discuss-lead=VERSION@DATE")
    ap.add_argument("--as-of", type=date_arg)
    ap.add_argument("--baseline", metavar="FILE")
    ap.add_argument("--baseline-write", type=pair_arg, metavar="NAME=FILE")
    ap.add_argument("--window-write", type=pair_arg, metavar="NAME=FILE")
    ap.add_argument("--render", metavar="FILE")
    ap.add_argument("--samples", action="store_true")
    ap.add_argument("--agreement", nargs="+", metavar="FILE")
    args = ap.parse_args(argv)

    judging = (args.window is not None or args.released is not None or args.as_of is not None
               or args.baseline is not None)
    measuring = (args.runs_root is not None or args.since is not None or args.until is not None
                 or args.min_plugin_version is not None or args.max_plugin_version is not None
                 or args.json or args.sample is not None
                 or args.seed is not None or args.names_file is not None
                 or args.out is not None or args.audit_findings is not None or args.judge
                 or judging or args.baseline_write is not None
                 or args.window_write is not None)
    if args.window_write is not None:
        if args.window_write[0] not in WRITE_WINDOWS:
            ap.error("--window-write expects solo-read-v3=FILE")
        if args.min_plugin_version is None:
            ap.error("--window-write needs --min-plugin-version")
        others = [opt for opt, given in (
            ("--judge", args.judge), ("--baseline-write", args.baseline_write is not None),
            ("--window", args.window is not None), ("--released", args.released is not None),
            ("--as-of", args.as_of is not None), ("--baseline", args.baseline is not None),
            ("--since", args.since is not None), ("--until", args.until is not None),
            ("--max-plugin-version", args.max_plugin_version is not None),
            ("--names-file", args.names_file is not None), ("--json", args.json),
            ("--out", args.out is not None), ("--sample", args.sample is not None),
            ("--seed", args.seed is not None),
            ("--audit-findings", args.audit_findings is not None)) if given]
        if others:
            ap.error("--window-write takes no %s" % ", ".join(others))
    if judging and not args.judge:
        ap.error("--window, --released, --as-of and --baseline need --judge")
    if args.judge and (args.sample is not None or args.baseline_write is not None):
        ap.error("--judge takes neither --sample nor --baseline-write")
    if args.baseline_write is not None and args.baseline_write[0] not in BASELINE_NAMES:
        ap.error("--baseline-write expects solo=FILE or discuss=FILE")
    args.window_files = OrderedDict()
    for change, path in args.window or []:
        if change not in WINDOW_CHANGES:
            ap.error("--window expects delegation-v2=FILE, discuss-lead=FILE or "
                     "solo-read-v3=FILE, got %r" % change)
        if change in args.window_files:
            ap.error("--window %s given twice" % change)
        args.window_files[change] = path
    modes = [m for m in (args.runs_root is not None, args.render is not None,
                         args.agreement is not None) if m]
    if len(modes) != 1:
        ap.error("give exactly one of --runs-root, --render, --agreement")
    if args.samples and args.render is None:
        ap.error("--samples needs --render")
    if args.render is not None or args.agreement is not None:
        if measuring:
            ap.error("--render and --agreement take no measuring option")
    if args.sample is not None and not args.json:
        ap.error("--sample needs --json")
    if args.out is not None and not args.json:
        ap.error("--out needs --json")
    if args.sample is not None and args.seed is None:
        ap.error("--sample needs --seed")
    if args.seed is not None and args.sample is None:
        ap.error("--seed needs --sample")
    if args.agreement is not None and len(args.agreement) < 2:
        ap.error("--agreement needs VERDICTS and at least one FILE")

    try:
        if args.render is not None:
            doc = load_object(args.render)
            print(render_samples(doc) if args.samples else render_table(doc))
            return 0
        if args.agreement is not None:
            print(agreement(args.agreement[0], args.agreement[1:]))
            return 0
    except (UsageError, KeyError, TypeError) as e:
        sys.stderr.write("measure-read-chains.py: error: %s\n" % e)
        return 2

    if not os.path.isdir(args.runs_root):
        ap.error("not a directory: %s" % args.runs_root)
    if args.window_write is not None:
        try:
            return write_window(args, args.window_write[1])
        except (UsageError, OSError) as e:
            sys.stderr.write("measure-read-chains.py: error: %s\n" % e)
            return 2
    names = None
    if args.names_file is not None:
        names = read_names(args.names_file)
        if names is None:
            ap.error("cannot read the names file: %s" % args.names_file)
        missing = [n for n in names if not os.path.isdir(os.path.join(args.runs_root, n))]
        if missing:
            sys.stderr.write("measure-read-chains.py: error: %d name(s) of the names file have no "
                             "run under the runs root: %s\n" % (len(missing), " ".join(missing)))
            return 2
        names = set(names)
    windows = OrderedDict()
    for change, path in args.window_files.items():
        listed = read_window_names(ap, args, path, "--window " + change)
        if listed is None:
            return 2
        windows[change] = listed
    try:
        audit = read_audit_findings(args.audit_findings) if args.audit_findings else None
        baseline = load_object(args.baseline) if args.baseline is not None else None
        if args.judge:
            wanted = set().union(*windows.values()) if windows else set()
            collected = collect(args, wanted if names is None else wanted & names, audit)
            doc = judge(args, collected[0], collected[1], windows, baseline)
            text = json.dumps(doc, ensure_ascii=False, indent=2) if args.json else render_judge(doc)
        else:
            collected = collect(args, names, audit)
            doc = measure_runs(args, names, audit, collected)
            if args.baseline_write is not None:
                name, path = args.baseline_write
                write_baseline(name, path, baseline_rows(collected[1])[name])
            text = json.dumps(doc, ensure_ascii=False, indent=2) if args.json else render_table(doc)
    except (UsageError, OSError) as e:
        sys.stderr.write("measure-read-chains.py: error: %s\n" % e)
        return 2
    if args.out is not None:
        try:
            with open(args.out, "w", encoding="utf-8") as f:
                f.write(text + "\n")
        except OSError as e:
            sys.stderr.write("measure-read-chains.py: error: cannot write %s: %s\n" % (args.out, e))
            return 2
    else:
        print(text)
    return 0 if args.judge or doc["scope"]["runs"] else 1


if __name__ == "__main__":
    sys.exit(main())
