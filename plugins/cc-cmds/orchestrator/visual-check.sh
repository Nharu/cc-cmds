#!/usr/bin/env bash
# Machine check, size measure and implementation-approval predicate of the
# visual design skills.
#
# Subcommands:
#   scan <screen file>... [--bans <file>] [--lifts <system.md>] [--tokens <tokens.css>] [--form DC|일반]
#       Print one finding per (rule, line) as `<rule id> <file>:<line> <text>`.
#       Comments (`<!-- -->`, `/* */`, a script's `//` line-end comment) are
#       stripped first — a `/*` or `//` inside a quoted string is not one,
#       `</style`/`</script` ends its block whatever comment or string is open,
#       and a quote in a tag opens a value only right after `=` — and every
#       file is split into three streams that keep its line numbers:
#         css     — `<style>` content and `style="…"` attribute values
#         markup  — everything outside `<script>` (style text included)
#         script  — `<script>` content
#       Built-in rules:
#         token-color  a literal colour — hex, a colour function or a named
#                      colour in CSS, a colour attribute's quoted value in
#                      markup, a quoted hex / colour function / colour name in
#                      script. A `var(--x, #fff)` fallback is a literal too.
#         token-space  a literal px/rem/em length on a spacing property (CSS)
#         external-ref anything the screen would fetch from outside itself:
#                      every src/href/action/poster/data/srcset/xlink:href/
#                      background value, `url(…)` and `@import` that is not a
#                      fragment, `data:`, `./support.js` or a non-fetching
#                      scheme, and every quoted absolute URL in script
#         token-undefined  a custom property referenced as `var(--x…)` in the
#                      css or script stream (not in a markup attribute value)
#                      that the file never defines — one finding per name, on
#                      the line that first references it. A definition is
#                      `--x` followed by optional whitespace and `:` in css
#                      (style attribute values included), `@property --x`, or
#                      a quoted `'--x'` / `"--x"` / `` `--x` `` in script (a
#                      value set at run time with setProperty is out of sight,
#                      so its name counts as defined). A `var(--x, …)` with a
#                      fallback is still a reference. Runs with or without
#                      --tokens.
#         token-block  (only with --tokens) the screen's token block — the
#                      raw line whose trimmed text is exactly
#                      `<style data-cc-tokens>` up to the first raw line after
#                      it whose trimmed text is exactly `</style>`; an opening
#                      line with no such line after it is no block — must be
#                      there exactly once with content equal, line by line and
#                      byte for byte, to the tokens file (a missing final
#                      newline of the tokens file is no difference). No block
#                      → a finding on line 1; two or more → one on the second
#                      opening line; different content → one on the opening
#                      line. Lines inside comments and script strings count;
#                      the position is not checked. Only when the block is
#                      there once and equal are the token-color and
#                      token-space findings on its content lines dropped;
#                      external-ref and ban item findings there stay.
#         font-block   (only with --tokens) the screen's font block, found by
#                      the token block's line rule with the opening line
#                      `<style data-cc-fonts>`, against the fingerprint line
#                      `/* cc-fonts sha256=<64 hex> */` that ends the tokens
#                      file when fonts are carried: the sha256 of the bytes
#                      between the two lines. Fingerprint and no block → a
#                      finding on line 1; other content, or a block with no
#                      fingerprint → one on the opening line; two or more
#                      blocks → one on the second opening line.
#       Every rule but token-block and asset-region reads the screen without
#       its font bytes — an equal font block as empty lines, any other with the
#       value after `base64,` dropped — and so does the text of a finding line.
#       size and system --form read it the same way.
#         asset-region an asset region of the screen that does not stand. An
#                      expanded region runs from the raw line whose trimmed
#                      text is `<!-- cc-asset:<id> 시작 sha256=<64 hex> -->`
#                      to the next one that is `<!-- cc-asset:<id> 끝 -->` with
#                      the same id. When the screen's directory holds a file
#                      `<prefix>.asset-<id>.<svg|webp|png|jpg>` (the screen's
#                      file name starts with `<prefix>.`) whose sha256 is the
#                      start line's, and the lines between the two markers
#                      equal, byte for byte, that file's `visual-asset.sh
#                      render` output (a missing final newline added), the
#                      token-color and token-space findings on those lines
#                      are dropped; external-ref, token-undefined and ban
#                      item findings there stay. A region with no such file
#                      or other bytes is a finding on its start line; a
#                      start line with no end, an end line with no start or
#                      another id, a collapsed marker line
#                      `<!-- cc-asset:<id> -->` left in the screen, and any
#                      other line whose trimmed text starts with
#                      `<!-- cc-asset:` are findings on their own lines.
#         dc-skeleton  (only with `--form DC`) the Design Component skeleton,
#                      read from the markup and script streams with tag and
#                      attribute names in the skeleton's lower-case spelling:
#                      (1) exactly one `<script>` whose src is `./support.js`,
#                      before `</head>`; (2) exactly one `<x-dc>` opening tag
#                      and one `</x-dc>` closing tag, the opening one first;
#                      (3) exactly one `<script>` carrying both
#                      `type="text/x-dc"` and `data-dc-script`, after
#                      `</x-dc>`, whose content holds `extends DCLogic`;
#                      (4) inside `<x-dc>`…`</x-dc>`, no `{{` in either
#                      stream, no tag with an attribute named exactly
#                      `sc-for`, `sc-if` or `data-props`, and no tag named
#                      `x-import` (a class name, selector or other attribute
#                      name that only contains those letters, such as
#                      `desc-form` or `data-props-count`, is no finding).
#                      A tag sits on the line holding its name, and
#                      two marks on one line are ordered by byte position. A
#                      missing mark (a missing `</head>` included) or missing
#                      content is a finding on line 1, a second one is a
#                      finding on its own line, and marks out of order are a
#                      finding on the line of the mark that should come later.
#                      Where the skeleton sits (right after the token block,
#                      inside `<body>`) is not checked. `--form` defaults to
#                      `일반`, which runs no skeleton rule; any other value is
#                      a usage error (exit 2).
#       Each `마크업` ban item runs on the markup stream and each `스크립트`
#       item on the script stream, under its own id. A `**금지 해제**: <id> —`
#       line of --lifts skips that id. The three header lines, prefixed `# `,
#       state what the check cannot see, which ids were lifted and which
#       tokens file the token block was compared with.
#       An item is 표현 (a common look) or 결함 (something that breaks). An id
#       of the shipped `visual-bans.seed` beside this script takes the seed's
#       `[표현] `/`[결함] ` mark at the start of its description, any other id
#       its own line's mark, and an unmarked one is 결함. With --bans and
#       --lifts together, a `**의도 표현**: <id> — <이유> — 사람|저자 제안`
#       line of --lifts skips a 표현 id the read list holds, and nothing else.
#       When --lifts holds at least one line that starts with `**의도 표현**`,
#       two more header lines follow: `# 의도 통과: <id>(<source>), … | 없음`
#       and `# 의도 무시: <id>(결함), <id>(목록에 없음), <n>번 줄(꼴 오류), … |
#       없음`; 판단 ids are reported there too, and an id that is also lifted
#       is reported as lifted only. A seed id whose pattern in the read list is
#       one the seed names on an `# 옛 패턴: <id> | <pattern>` line runs with
#       the seed's current pattern.
#       With --tokens, the fonts the design system chose are read from
#       `fonts.json` in the tokens file's directory (`visual-fonts.py
#       choices`); without --tokens or that file there are none. When there are
#       any, a last header line `# 글꼴: <family>(<kind>), …` follows, and the
#       `마크업` items `serif-display` and `mono-label` pass a declaration that
#       names a chosen serif (monospace) family, the generic `serif`
#       (`monospace`) after it included: a line is a finding only when it still
#       matches with those names masked inside that declaration.
#   size <screen file>
#       Print the number of start tags (`<` followed by a letter) outside
#       comments and script.
#   approval <design doc> [--screens <id>,<id>…]
#       The approval verdict of the named screens, or of every screen of the
#       sidecar. The sidecar must be `발행됨`, hold every named screen
#       (`승인 무효 — 사이드카에 없는 화면 (<id>)`) and have every screen file.
#       Each asked screen's block is then read in C-locale id order, and the
#       first screen that fails gives the verdict: exactly one well-formed
#       `**화면 승인**` line (`승인 없음 — 화면 <id> 의 화면 승인 줄 없음`, `승인
#       무효 — 화면 <id> 의 화면 승인 줄이 <n>개다`, `… 줄의 형식이 틀렸다`) whose
#       screen input equals `bundle --screen <id>` now (`승인 무효 — 입력 묶음이
#       달라졌다 (화면 <id>, 줄 <12>, 지금 <12>)`), then the `**화면 반영**` line
#       directly under it: none, `불요` or `완료` passes, `대기` prints `승인 보류
#       — 설계 문서 반영 대기 (화면 <id>)`, `실패` prints `승인 보류 — 설계 문서
#       반영 실패 — <사유> (화면 <id>)`, anything else `승인 무효 — 화면 <id> 의
#       화면 반영 줄 형식 오류`. When all pass, print `승인 유효 <12 hex>` — the
#       sha256 of the asked screens' `<id> <screen input>` lines — and one line
#       `출처 사람 답 <file name>` per distinct provenance tail, and exit 0;
#       otherwise exit 1.
#       A sidecar with the older document-level `**구현 승인**` line is read as
#       the approval of every screen whatever --screens names, and one that
#       also has a `**화면 승인**` line is void (`승인 무효 — 옛 구현 승인 줄과
#       화면 승인 줄이 함께 있다`). The older form:
#       print `승인 유효 <first 12 hex of the line's input bundle>` and exit 0
#       only when the document's sidecar is `발행됨`, carries exactly one
#       well-formed `**구현 승인**` line, and the input bundle measured from the
#       current files equals the line's value. When it does not and the
#       document does not call the runtime, the line is measured again under
#       the older definition, which carried a runtime line for every document:
#       `runtime <candidate>` for the candidates `(없음)`, the current
#       `support.js` sha256 and each 64-lowercase-hex line of
#       `docs/visual/support.history`; one match keeps the approval. A
#       document that calls the runtime is not measured again. A bundle that
#       still differs prints `승인 무효 — 입력 묶음이 달라졌다 (줄 <12>, 지금
#       <12 of the new definition>)`. Otherwise print `승인 없음 — <reason>` or
#       `승인 무효 — <reason>` and exit 1. The line may end in the provenance
#       tail ` — 사람 답 <file name>`, the name of the halt record under the
#       run's `halt/` whose person's answer the line was written on
#       (`[A-Za-z0-9._#-]+\.md`: no path separator, no space). When it does, a
#       valid approval prints a second line `출처 사람 답 <file name>`; whether
#       that record and its answer stand is the gate's to check, not this one's.
#       The `**확인**` line of `system.md` is not read here: an unattended
#       consumer reads `confirm` beside this verdict, an interactive one does
#       not. After those checks the `**문서 반영**` line is read (see
#       `reflection_verdict`): none, `불요` or `완료` keeps the approval valid,
#       `대기` prints `승인 보류 — 설계 문서 반영 대기`, `실패` prints
#       `승인 보류 — 설계 문서 반영 실패 — <사유>`, and a misplaced, repeated
#       or malformed line prints `승인 무효 — 문서 반영 줄 형식 오류`; those
#       three exit 1.
#   screen-states <design doc>
#       Print `<id> <state>` per screen in C-locale id order, the state being
#       that screen's `approval` verdict: `승인`, `승인 없음`, `승인 무효`,
#       `반영 대기` or `반영 실패`. No sidecar, another document's, or one with no
#       screen prints the reason on stderr and exits 1.
#   next-batch <design doc> [--exclude <id>,<id>…]
#       Print the screens to ask a person about next, one per line and at most
#       three: those whose state is `승인 없음` or `승인 무효` and that --exclude
#       does not name, in the order the `**화면**:` fields of the document's
#       `## 구현 슬라이싱` first name them, then the others in C-locale order.
#       An empty --exclude value excludes none. Nothing to ask prints nothing
#       and exits 0; an unreadable sidecar is `screen-states`'s exit 1.
#   approval-migrate <design doc>
#       Rewrite the older document-level `**구현 승인**`, `**문서 반영**` and
#       `**어긋남 예외**` lines as each screen's own lines, in one rename. A
#       valid or held older approval is carried to every screen and prints
#       `옮김 <n>화면`; any other is deleted and prints `지움 — 무효한 옛 승인`;
#       no older approval line prints `옮길 것 없음` and leaves the file as it is.
#       Exits 0, or 2 with nothing written when the document or its sidecar is
#       missing, the sidecar is another document's, the write fails, or the
#       older lines do not match the drift block (the waiting count, the
#       exception numbers).
#   drift <design doc> [--screens <id>,<id>…]
#       With --screens, print only the block lines of those screens, in block
#       order and checked as below, and exit 0 also when there is none; an id
#       that is not one of the sidecar's screens exits 1. Without it, print
#       `어긋남 <n>건 · sha256 <hex>` for the sidecar's
#       `### 설계 문서 어긋남` block: n is 0 for a body of the one line `없음`,
#       else the number of `- ` lines; the sha256 is over the body (the line
#       after the heading up to the next `### ` heading or the end of the file)
#       normalized as the binding digest is. Exit 1 when there is no block.
#       Each line `- <id> · <section title> · 「<document text>」 → 「…」` is
#       split at the first ` · `, the first ` · 「` and the first `」 → `; its
#       title must be a heading of the document exactly once and its document
#       text (not `(없음)`) must be inside that heading's section verbatim.
#       Lines that fail are printed and the exit code is 2.
#   bundle <design doc> [--screen <id>] [--lines]
#       With --screen, print the input of that one screen, the value its
#       `**화면 승인**` line carries: the sha256 of `<id> <sha256>`, a runtime
#       line that holds a value only when that screen file itself calls the
#       runtime, and the tokens line; an id that is not one of the sidecar's
#       screens prints `입력 묶음 없음 — 사이드카에 없는 화면 (<id>)` and exits
#       1. Without it, print the input bundle sha256 (with --lines, the bundle
#       text itself):
#       `<screen id> <sha256>` per screen in screen-id order, then the runtime
#       line and `tokens <tokens.css sha256>`, with `(없음)` for a file that
#       does not exist. The runtime line is `runtime <support.js sha256>` (or
#       `runtime (없음)`) for a document that calls the runtime — one of its
#       existing screen files holds `support.js` in its bytes, in any case —
#       and the fixed `runtime (부르지 않음)` for every other document.
#   binding <design doc>
#       Print the design document's binding digest the sidecar's
#       `**설계 문서 구속 다이제스트**` carries: the driver's `binding_digest`
#       filter (run.sh) with the `## 시각 정합 기준` section dropped besides.
#   system <design doc> [--owner | --form]
#       With --form, print the document's screen form, the only reader of the
#       sidecar's `**화면 형식**` field: `DC` when exactly one line above the
#       first `### ` block starts with the bytes `**화면 형식**:` and its value,
#       with surrounding whitespace removed, is exactly `DC`, and `일반`
#       otherwise (no such line, two or more, another value; an indented or
#       quoted line is not counted), exit 0. The sidecar's header and
#       `owner-doc` are not read. No sidecar prints `사이드카 없음` and exits 1.
#       When the field reads `일반` but a screen file the sidecar names holds an
#       `x-dc` opening tag in its comment-stripped markup stream (any case, the
#       name ending at `>`, whitespace, `/` or the line end), print
#       `형식 어긋남 <that screen file>` and exit 1; a screen file that does not
#       exist is left out. A consumer tells the two exit-1 lines apart by the
#       line, not the code. --form with --owner is a usage error (exit 2).
#       Without --owner or --form, print the normalized digest of the repository's
#       `system.md` — the sha256 of the file with every line that starts with
#       `**아티팩트**: ` replaced by `**아티팩트**: (미발행)`, every line that
#       starts with `**확인**: `, `**계정 캔버스**: `, `**특징**: ` or
#       `**의도 표현**: ` removed, and every other byte kept, the final newline
#       or its absence included — or `(없음)` when there is no `system.md`. A
#       file without an artifact line or any of those four has the same
#       normalized digest as its whole-file hash, and removing one of the four
#       leaves the bytes of the same file without it. This is the value a
#       sidecar's `**디자인 시스템 sha256**` carries.
#       With --owner, decide whether `system.md` is this document's. When
#       `confirm` reads `사람 승인 — 문서 <this document>`, print
#       `이 문서의 디자인 시스템 — 사람 확인` and exit 0 whatever the sidecar
#       holds, as long as the `**tokens.css sha256**` line equals the current
#       `tokens.css`. Otherwise (no line, a waiting or malformed line, another
#       document's key) print `이 문서의 디자인 시스템` and exit 0 when `system.md`
#       exists, the
#       document's sidecar exists with a `cc-visual v1` header whose
#       `owner-doc` is this document (any state, any `**기록**`), its
#       `**디자인 시스템 sha256**` equals the normalized digest or the
#       whole-file hash, and the `**tokens.css sha256**` line of `system.md`
#       equals the current `tokens.css`; otherwise print
#       `이 문서의 디자인 시스템 아님 — <reason>` for the first that fails and
#       exit 1. `owner-repo` is not compared here.
#   confirm <design doc>
#       Print the confirmation state of `system.md`: `확인 없음` (no file or
#       no `**확인**: ` line), `확인 대기 — 문서 <key>` for
#       `**확인**: 대기 — 문서 <key> — 런 <run id>`, `사람 승인 — 문서 <key>` for
#       `**확인**: 사람 승인 — 문서 <key> — tokens.css sha256 <hex> — 사람 답
#       <file name> — 런 <run id> — <ISO8601 UTC>` whose hash equals the
#       current `tokens.css` (`확인 대기 — 문서 <key>` when it differs), and
#       `확인 형식 오류` for two or more confirmation lines or one that fits
#       neither form. A consumer
#       reads a stop as output starting with `확인 대기 — 문서 ` or equal to
#       `확인 형식 오류`, and an approval by comparing the whole line with
#       `사람 승인 — 문서 <its key>`; it never splits the line on `—`. Exits 0.
#   system-users <design doc> [--also <hex>]
#       Print one line `<document key> — 상태 <state> — 구현 승인 있음|없음`
#       for every other document's sidecar under the same `docs/visual/`
#       whose `**디자인 시스템 sha256**` equals the current normalized digest
#       or whole-file hash of `system.md`, or the --also digest; `없음` when
#       there is none. `구현 승인 있음` is a `**화면 승인**` line or an older
#       `**구현 승인**` line. Exits 0.
#   runtime-users <design doc>
#       Print `런타임 사용 문서 <n>`, then one line
#       `<document key> — <first line of its approval verdict> — 기대는 런
#       <run-id>, <run-id> | 없음` for every other `cc-visual v1` sidecar under
#       the same `docs/visual/` whose document calls the runtime (its screen
#       paths built from that sidecar's own slug), in C-locale key order. The
#       verdict is the first line of a separate `approval <base>/<key>`
#       process, whatever its exit code; for a document approved screen by
#       screen it is asked with --screens for the screens that call the runtime
#       and stand approved or held, when there is one. The runs are the `## 인가 <run-id>`
#       blocks of every `<base>/docs/pipeline-grant/*.md` whose header
#       `owner-doc=` is byte-equal to the key, with no `done` file in
#       `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/<run-id>`. A reader
#       takes the key up to the first ` — ` and the verdict from there up to
#       the last ` — 기대는 런 `; the list `런타임 무효 대상=` is the keys of the
#       lines whose verdict starts with `승인 유효` or `승인 보류`, in C-locale
#       order, joined with `, `. Exits 0. A selected key holding ` — ` or `,`
#       prints `런타임 사용 문서 판독 불가 — <reason>` and exits 1; no sidecar
#       for this document prints `런타임 사용 문서 없음 — <reason>` and exits 1.
#       Exit 1 means the list is unknown, not empty.
#   runtime-repin <design doc> --scan <file> [--record <halt record>]
#       Without --record, print the two pieces a `시각-판정` record carries:
#       `화면 묶음 sha256=<hex>` (the `bundle --lines` text without its
#       `runtime ` line, so it moves with a screen file or `tokens.css` and not
#       with the runtime) and `기계 검사 sha256=<hex>` (the --scan file, the
#       `scan` output, byte for byte except that its trailing newlines are
#       folded to one, as `approval-rescan` measures), and exit 0. With
#       --record, decide
#       whether an approval answer whose only difference is the runtime may go
#       on without asking again: the record's `**관측 상세**` must carry the
#       two pieces with the values measured now, and the piece
#       `설계 문서 어긋남=<n>건 · sha256 <hex>` equal to what `drift` prints now,
#       and the `런타임 무효 대상=` list built from a `runtime-users` run now
#       (the `runtime-users` reader rule above) must be `없음`. Print
#       `재고정 가능 — 런타임만 다르다` and exit 0, or `다시 묻기 — <reason>` for
#       the first that fails and exit 1. A piece is found by the shape of the
#       value after its key, not by a separator. Writes nothing.
#   approval-rescan <screen>... --bans <file> --record <halt record>
#                   [--lifts <system.md>] [--tokens <tokens.css>]
#                   [--form DC|일반]
#       Decide whether an approval answer still stands when the ban list may
#       have changed since the answered record. Copy the --bans file once into
#       a temporary directory, run `scan` on the screens with that copy and the
#       given --lifts/--tokens/--form, and print the verdict line, then
#       `금지 목록 sha256=<hex>` (the copy), `기계 검사 sha256=<hex>` (the scan
#       output bytes, measured by the rule `runtime-repin` uses, so a stage's
#       copy of them that differs only in its trailing newlines gives the same
#       piece), then the scan output as it is. The verdict is the first
#       that holds: `다시 묻기 — 기록에 기계 검사 조각 없음` (the record's
#       `**관측 상세**` has no `기계 검사 sha256=` piece),
#       `다시 묻기 — 승인이 받지 않는 발견 <rule id>, …` (an `external-ref`,
#       `token-block`, `font-block`, `token-undefined` or `dc-skeleton`
#       finding),
#       `다시 묻기 — 기계 검사 결과가 다르다` (the scan output's sha256 is not
#       the piece), else `승인 가능 — 기계 검사 결과가 기록과 같다`. Exit 0
#       approvable, 1 ask again. Writes nothing outside its temporary
#       directory.
#   run-state <design doc> --run-dir <dir> --ledger <file> --manifest <file>
#       Print the run's design system phase state on seven fixed lines —
#       whether the plan has `S2P`, the latest `디자인-시스템-판정` and
#       `시각-판정` records with a person's last answer to each, the revision
#       count, and the `confirm` line (see `cmd_run_state`). The generation and
#       publish stages and the gate read the phase state here and nowhere
#       else. Exits 0.
#   direction <design doc> [--input <file>] [--run-dir <dir> --ledger <file>]
#       Print the state of the document's direction candidates on ten fixed
#       lines — the record's state, run, input match, round, showable candidates
#       and selection — and, with a run, four more on its `방향-판정` records
#       (see `cmd_direction`). `--input` is the interview record or the
#       direction answer file; an interview record is not compared with a
#       selection made in an attended call. A malformed record is a line, not an
#       exit code. Exits 0.
#   direction <design doc> --chosen
#       Print the paths of the chosen candidate's screen and token files, and
#       of no other candidate. Exit 1 when there is no standing selection.
#   approval-standing <design doc> --run-dir <dir> --ledger <file> --manifest <file>
#       Print whether a person's screen approval still stands on the canvases
#       of the sidecar. The answers are the sidecar's own approval lines and the
#       person's `시각-판정` answers in the ledger of the given run and of every
#       run it follows, through the manifest's `이어받은 런=` row; a run whose
#       manifest names another design document is passed over. The lines are
#       `판정 <verdict>` — `승인 있음`, `승인 보류`, `이월 승인`, `모름`, `승인 무효`
#       or `승인 없음`, the first that holds in this order — `화면 <ids>`,
#       `근거 <sources>`, a `까닭 <reasons>` line when something could not be
#       read or a revision request was left out because its record shares no
#       canvas URL and shows another screen bundle (a request the sidecar's
#       `### 이어받은 수정 요청` block already holds is not named),
#       `구속 문면 <같음 | 옮겨 적기 n | 바뀜 +a -d | 비교 기준 없음 — …>`,
#       and one line per revision request on those canvases, the oldest first:
#       `요청 <screen> · 런 <id> · <record file> · <text>` or
#       `요청 <screen> · 옛 코멘트 · <copy file> · <text>`. An answer belongs to
#       those canvases when its record shows the same screen bundle or names
#       one of their URLs. A sidecar that is not `발행됨` is `승인 없음` and no
#       answer is read. Exits 0, or 2 on a usage error or an unreadable
#       document. Writes nothing.
#   answer-current <design doc> --record <halt record>
#       Print whether an answer to that record is about the canvases the
#       sidecar holds now: `지금 시안`, `가릴 수 없음 — <reason>` (no bundle value
#       in the record, or no sidecar of this document) or `옛 시안 — <reason>`
#       (no URL in common and another bundle). Exits 0, and 1 for `옛 시안`.
#   drift-disposition <design doc> [--run-dir <dir> --ledger <file> --manifest <file>]
#       Print one line `<k><TAB><disposition><TAB><line>` per line of the
#       sidecar's `### 설계 문서 어긋남` block: `수정가능`,
#       `금지 절 — <section>`, `화면 없는 슬라이스 문면 — 슬라이스 <id>` (only
#       with the three run inputs) or `요구 결정 절` (see
#       `cmd_drift_disposition`). The publishing stage's approval question and
#       the reflection read the machine-judged dispositions here. An empty
#       block prints nothing. Exits 0; 1 with no sidecar or block; 2 on a
#       usage error or a missing document.
#   reuse <design doc> --record <interview record>
#       Decide whether a run may take the document's sidecar as its visual
#       stage's finished work. Conditions in order: the sidecar exists, its
#       header is `cc-visual v1` and `owner-doc` is this document; its state
#       is `검토 통과` or `발행됨`; the `**기록**` sha256 equals the record
#       file's (the path is not compared); `**설계 문서 구속 다이제스트**`
#       equals `binding`; `**디자인 시스템 sha256**` is `(없음)` when there
#       is no `system.md` and otherwise equals its normalized digest or its
#       whole-file hash (an older sidecar carries the latter); the
#       `**tokens.css sha256**` line of an existing `system.md` equals the
#       current `tokens.css` (a missing line or file is a mismatch); every
#       screen block's `**대상 경로**` file exists with the block's
#       `**sha256**`. Print `재사용 <상태>` and exit 0 when all hold, otherwise
#       `재사용 불가 — <reason>` for the first that fails and exit 1. Writes
#       nothing. A binding digest that differs still passes when the binding
#       copy's sha256 is the sidecar's digest and `transcript_verdict` reads
#       the change as blank lines only or as lines that carry the sidecar's
#       screen text; the line after `재사용 <상태>` is then
#       `다시 고정 구속 다이제스트 <hex> — 승인 화면 문면 옮김 <n>줄`. A failure of
#       the record, the binding digest or the design system digest is followed
#       by how the binding text changed: `바뀐 줄 없음`,
#       `바뀐 줄 옮겨 적기 <n>줄`, `바뀐 줄 +<a>줄 -<d>줄` and the lines
#       themselves, or `바뀐 줄 비교 기준 없음 — <사유>`.
#   pin <design doc>
#       Write the binding text to the binding copy
#       `<base>/docs/visual/binding/<slug>.txt` (a mktemp file renamed onto it)
#       and print its sha256, the value `binding` prints. Exit 2, with no
#       digest, when the document is missing, the base or slug cannot be
#       resolved, or the directory or file cannot be written.
#   since-approval <design doc>
#       Print one notice line: `해당 없음 — <reason>` without a sidecar or a
#       `**화면 승인**` or `**구현 승인**` line, `승인 뒤 문서 변경 없음` when the digest holds,
#       and otherwise the moved-document line for a transcription, another
#       edit or no comparison base. Exits 0; writes nothing.
#   stopped <design doc>
#       Print the screen ids of the sidecar's `### 자산 정지` block, each once,
#       one per line in the order they first appear, and exit 0. The block
#       runs from that heading to the next `### ` heading or the end of the
#       file; every non-blank line in it must be
#       `- <screen id> · <reason> · <place description> · <observation>` with
#       a `[a-z0-9-]+` screen id, a non-empty place description and a reason
#       of `도구 없음`, `로그인 실패`, `크레딧 소진`, `장애`, `상한 도달` or
#       `자산 거절`. No sidecar, a sidecar whose `owner-doc` is
#       not this document, or no such block prints nothing and exits 0. A
#       line of another form, a block with no line, two blocks, or a
#       document whose sidecar cannot be located prints
#       `정지 판독 실패 — <reason>` and exits 1.
#   scan-new <baseline scan file> <candidate scan file> <baseline dir> <candidate dir>
#       Print the findings of the candidate `scan` output that the baseline
#       `scan` output does not have, in the candidate's order. Lines starting
#       `# ` and blank lines are skipped. A finding's key is its rule id (up
#       to the first space), the base name of its file (what comes before the
#       first `:<digits>` followed by a space, cut after its last `/`) and the
#       rest of the line; the line number is no part of it. A line of no such
#       shape is its own key and belongs to no hunk. For every base name with
#       a candidate finding, `diff <baseline dir>/<name> <candidate dir>/<name>`
#       in its default form gives the hunks; a baseline finding belongs to a
#       hunk when its line is inside the old range, a candidate finding when
#       its line is inside the new range. Inside a hunk the candidate
#       findings are paired in order with the hunk's baseline findings of the
#       same rule id. The unpaired candidate findings and those outside every
#       hunk are then taken off a multiset of the keys of the baseline
#       findings outside every hunk and of those left unpaired in one; what
#       is left is printed. Exit 0, an empty output included.
#
# The sidecar is found the way every visual skill finds it: the document key is
# the document's path below `git rev-parse --show-toplevel`, the slug is the
# key without `.md` with `/` turned into `-`, and the base is the directory of
# the git common dir. Sidecar `<base>/docs/visual/<slug>.md`, screen
# `<base>/docs/visual/<slug>.<id>.html`, runtime `<base>/docs/visual/support.js`,
# tokens `<base>/docs/visual-system/tokens.css`.
#
# Exit codes:
#   0 — scan: no finding; approval: valid; reuse: reusable; system --owner:
#       this document's; system --form: `DC` or `일반`; other subcommands:
#       success
#   1 — scan: at least one finding; approval: none, void or held; drift: no
#       block, or a screen the sidecar does not hold; bundle: no sidecar or no
#       such screen; screen-states, next-batch: no sidecar with a screen of this
#       document; runtime-users: the list is unknown;
#       runtime-repin --record: ask again; approval-rescan: ask again;
#       reuse: not reusable; answer-current: an answer to an earlier design;
#       system --owner: not this document's; system
#       --form: `사이드카 없음` or `형식 어긋남 <screen file>`;
#       direction --chosen: no standing selection; stopped:
#       the block cannot be read
#   2 — usage error, an unreadable file, a malformed ban list or pattern,
#       --bans while the shipped `visual-bans.seed` cannot be read, a
#       --tokens file that is missing or contains `</style` (any case), a
#       `fonts.json` beside it that is there but cannot be read (scan), a
#       screen that ends inside a comment, a tag, a template string or an
#       unclosed <style>/<script>, or whose CSS or script block comment is
#       still open at its </style>/</script> or closing attribute quote
#       (scan, size and system --form); drift: a block line whose document side was not
#       found; pin: the copy could not be written; approval-migrate: nothing
#       was written; runtime-repin: a missing
#       document, --scan file or record, or a sidecar that cannot be located;
#       approval-rescan: a missing argument, screen, ban list or record, or a
#       `scan` that exits 2 (its first standard error line is carried, and
#       nothing goes to standard output);
#       scan-new: a scan file or a screen file to compare that cannot be
#       read, or a failed diff
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike; `grep -E` only.

set -euo pipefail

usage() {
  echo "사용법: visual-check.sh scan <화면>... [--bans <파일>] [--lifts <system.md>] [--tokens <tokens.css>] [--form DC|일반] | size <화면> | approval <설계 문서> [--screens <id>,<id>…] | screen-states <설계 문서> | next-batch <설계 문서> [--exclude <id>,<id>…] | approval-migrate <설계 문서> | drift <설계 문서> [--screens <id>,<id>…] | bundle <설계 문서> [--screen <id>] [--lines] | binding <설계 문서> | system <설계 문서> [--owner | --form] | confirm <설계 문서> | system-users <설계 문서> [--also <hex>] | runtime-users <설계 문서> | runtime-repin <설계 문서> --scan <파일> [--record <기록>] | approval-rescan <화면>... --bans <파일> --record <기록> [--lifts <system.md>] [--tokens <tokens.css>] [--form DC|일반] | run-state <설계 문서> --run-dir <런 디렉터리> --ledger <원장> --manifest <매니페스트> | direction <설계 문서> [--input <인터뷰 기록|방향 답 파일>] [--run-dir <런 디렉터리> --ledger <원장>] | direction <설계 문서> --chosen | approval-standing <설계 문서> --run-dir <런 디렉터리> --ledger <원장> --manifest <매니페스트> | answer-current <설계 문서> --record <중단 기록> | drift-disposition <설계 문서> [--run-dir <런 디렉터리> --ledger <원장> --manifest <매니페스트>] | reuse <설계 문서> --record <기록> | pin <설계 문서> | since-approval <설계 문서> | stopped <설계 문서> | scan-new <기준선 검사 파일> <후보 검사 파일> <기준선 디렉터리> <후보 디렉터리>" >&2
  exit 2
}

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

sha256_stdin() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | awk '{print $1}'
  else
    sha256sum | awk '{print $1}'
  fi
}

# scan_sha <scan output file> — the `기계 검사 sha256` value: the sha256 of the
# file with its trailing newlines folded to exactly one (an empty file stays
# empty). `scan` output always ends in exactly one newline, so for the output
# itself this is the sha256 of its bytes; a copy a stage wrote that lost or
# gained a final newline measures the same. Every other byte counts. Both
# `runtime-repin` and `approval-rescan` measure with this, so the record's
# piece and the re-run scan compare by one rule.
scan_sha() {
  local body
  body=$(cat "$1")
  if [ -n "$body" ]; then
    printf '%s\n' "$body" | sha256_stdin
  else
    printf '' | sha256_stdin
  fi
}

NAMED='aliceblue|antiquewhite|aqua|aquamarine|azure|beige|bisque|black|blanchedalmond|blue|blueviolet|brown|burlywood|cadetblue|chartreuse|chocolate|coral|cornflowerblue|cornsilk|crimson|cyan|darkblue|darkcyan|darkgoldenrod|darkgray|darkgreen|darkgrey|darkkhaki|darkmagenta|darkolivegreen|darkorange|darkorchid|darkred|darksalmon|darkseagreen|darkslateblue|darkslategray|darkslategrey|darkturquoise|darkviolet|deeppink|deepskyblue|dimgray|dimgrey|dodgerblue|firebrick|floralwhite|forestgreen|fuchsia|gainsboro|ghostwhite|gold|goldenrod|gray|green|greenyellow|grey|honeydew|hotpink|indianred|indigo|ivory|khaki|lavender|lavenderblush|lawngreen|lemonchiffon|lightblue|lightcoral|lightcyan|lightgoldenrodyellow|lightgray|lightgreen|lightgrey|lightpink|lightsalmon|lightseagreen|lightskyblue|lightslategray|lightslategrey|lightsteelblue|lightyellow|lime|limegreen|linen|magenta|maroon|mediumaquamarine|mediumblue|mediumorchid|mediumpurple|mediumseagreen|mediumslateblue|mediumspringgreen|mediumturquoise|mediumvioletred|midnightblue|mintcream|mistyrose|moccasin|navajowhite|navy|oldlace|olive|olivedrab|orange|orangered|orchid|palegoldenrod|palegreen|paleturquoise|palevioletred|papayawhip|peachpuff|peru|pink|plum|powderblue|purple|rebeccapurple|red|rosybrown|royalblue|saddlebrown|salmon|sandybrown|seagreen|seashell|sienna|silver|skyblue|slateblue|slategray|slategrey|snow|springgreen|steelblue|tan|teal|thistle|tomato|turquoise|violet|wheat|white|whitesmoke|yellow|yellowgreen'
HEX='#([0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})([^0-9A-Za-z_-]|$)'
SQ="'"
BT='`'
COLOR_FN='(rgba?|hsla?|hwb|lab|lch|oklab|oklch)\('

CSS_HEX="[:(, ]${HEX}"
CSS_SELECTOR='^[0-9]+:[[:space:]]*#[0-9a-fA-F]+[[:space:]]*[{,.:>+~[]'
CSS_FN="${COLOR_FN}[[:space:]]*[-0-9.]"
CSS_NAMED="(^|[^A-Za-z-])(color|background|background-color|border[a-z-]*|outline[a-z-]*|fill|stroke|box-shadow|text-shadow|caret-color|accent-color|text-decoration-color|column-rule[a-z-]*)[[:space:]]*:[^;{}]*[[:space:]:,(](${NAMED})([^A-Za-z0-9_-]|;|\$)"
CSS_SPACE='(^|[^A-Za-z-])(padding|margin|gap|row-gap|column-gap|inset|top|right|bottom|left)[a-z-]*[[:space:]]*:[^;{}]*[1-9][0-9]*(\.[0-9]+)?(px|rem|em)'
MK_ATTR_HEX="(fill|stroke|stop-color|flood-color|lighting-color|bgcolor|color)=[\"${SQ}]${HEX}"
MK_ATTR_NAMED="(fill|stroke|stop-color|flood-color|lighting-color|bgcolor|color)=[\"${SQ}](${NAMED})[\"${SQ}]"
JS_HEX="[:(, \"${SQ}${BT}=]${HEX}"
JS_FN="${COLOR_FN}[[:space:]]*([-0-9.\$]|[\"${SQ}${BT}])"
JS_NAMED="[\"${SQ}${BT}](${NAMED})[\"${SQ}${BT}]"
JS_URL="[\"${SQ}${BT}](https?:)?//[A-Za-z0-9[]"
REF_ATTR="(^|[^A-Za-z0-9_:-])(src|href|action|poster|data|srcset|xlink:href|background)[[:space:]]*=[[:space:]]*(\"[^\"]*\"|${SQ}[^${SQ}]*${SQ}|[^\"${SQ}[:space:]>]+)"
REF_URL="url\\([[:space:]]*(\"[^\"]*\"|${SQ}[^${SQ}]*${SQ}|[^)\"${SQ}[:space:]]*)"
REF_IMPORT="@import[[:space:]]+(\"[^\"]*\"|${SQ}[^${SQ}]*${SQ})"

# Split one file into the css / markup / script streams under $2, one output
# line per input line in each. Inside <style> and <script> the closing tag is
# looked for before anything else, as the HTML parser does, so a comment or a
# string can never carry past it; quoted strings, the `${…}` substitutions of a
# template string and script regex literals are tracked so a `/*` or `//`
# inside one stays text. A file that ends inside a comment, a tag, a template
# string or an unclosed <style>/<script> has lost its parse, and so has one whose
# block comment or template string is still open where its block or style
# attribute closes: the reason goes to stderr and the function fails with 2, so
# it is never read as "no finding".
# The parser walks bytes, so awk runs under the C locale: in a UTF-8 locale
# macOS awk aborts with `illegal byte sequence` on a substr that cuts a
# multi-byte character (Hangul in a string or comment) in half. A character's
# bytes always land in one stream, so the streams stay valid text.
# $3 is the screen name an error line shows when $1 is a font_view copy.
split_streams() {
  LC_ALL=C awk -v out="$2" -v file="${3:-$1}" '
    BEGIN { mode = "html"; hc = 0; cc = 0; jc = 0; intag = 0; q = ""; aeq = 0; aval = 0; sattr = 0; cq = ""; jq = ""; tk = 0; lost = "" }
    {
      line = $0; n = length(line); css = ""; mk = ""; js = ""; jline = 0; esc = 0; i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        if (hc) { if (substr(line, i, 3) == "-->") { hc = 0; i += 3 } else i++; continue }
        if (mode == "html") {
          if (intag) {
            if (q != "") {
              if (c == q) {
                if (sattr && cc && lost == "") lost = "style 속성의 CSS 주석이 닫히지 않았다 (" NR "행)"
                q = ""; sattr = 0; cc = 0; cq = ""; mk = mk c; tag = tag c; i++; continue
              }
              if (sattr) {
                if (cc) { if (substr(line, i, 2) == "*/") { cc = 0; i += 2 } else i++; continue }
                if (cq != "") { if (c == cq) cq = "" }
                else if (c == "\"" || c == "\047") cq = c
                else if (substr(line, i, 2) == "/*") { cc = 1; i += 2; continue }
                css = css c
              }
              mk = mk c; tag = tag c; i++; continue
            }
            # As in the HTML tokenizer, a quote opens a value only where a value
            # starts — after `=` and optional whitespace. A quote inside an
            # unquoted value or an attribute name is text, so an apostrophe in
            # `alt=Bob<apostrophe>s` does not pair with one further down the file.
            if ((c == "\"" || c == "\047") && aeq) {
              q = c; aeq = 0
              if (tolower(tag) ~ /[[:space:]]style[[:space:]]*=[[:space:]]*$/) sattr = 1
              mk = mk c; tag = tag c; i++; continue
            }
            if (c == ">") {
              intag = 0; aeq = 0; aval = 0; mk = mk c; i++
              if (!closing && tagname == "style") mode = "style"
              else if (!closing && tagname == "script") { mode = "script"; jp = ""; jw = "" }
              continue
            }
            # As in the HTML tokenizer, a tag name ends only at whitespace (a
            # line end included, below), `/` or `>`: `<script.x>` is not a
            # script, and `<script` with its attributes on the next line is.
            if (naming) { if (c ~ /[[:space:]]/ || c == "/") naming = 0; else tagname = tagname tolower(c) }
            if (c ~ /[[:space:]]/) aval = 0
            else if (c == "=" && !aval) aeq = 1
            else if (aeq) { aeq = 0; aval = 1 }
            mk = mk c; tag = tag c; i++; continue
          }
          if (substr(line, i, 4) == "<!--") { hc = 1; i += 4; continue }
          nx = substr(line, i + 1, 1)
          if (c == "<" && (nx ~ /[A-Za-z]/ || nx == "/")) {
            intag = 1; closing = 0; tagname = ""; naming = 1; aeq = 0; aval = 0
            if (nx == "/") { closing = 1; mk = mk "</"; tag = "</"; i += 2; continue }
            mk = mk c; tag = "<"; i++; continue
          }
          mk = mk c; i++; continue
        }
        if (mode == "style") {
          # A closing tag is its name followed by whitespace, a line end, `/`
          # or `>`; `</stylex>` is text.
          if (tolower(substr(line, i, 7)) == "</style" && substr(line, i + 7, 1) ~ /^([[:space:]]|\/|>)?$/) {
            if (cc && lost == "") lost = "CSS 주석이 </style> 앞에서 닫히지 않았다 (" NR "행)"
            mode = "html"; cc = 0; cq = ""; continue
          }
          if (cc) { if (substr(line, i, 2) == "*/") { cc = 0; i += 2 } else i++; continue }
          if (cq != "") {
            if (c == "\\") { t = substr(line, i, 2); css = css t; mk = mk t; esc = (i == n); i += 2; continue }
            if (c == cq) cq = ""
            css = css c; mk = mk c; i++; continue
          }
          if (c == "\"" || c == "\047") { cq = c; css = css c; mk = mk c; i++; continue }
          if (substr(line, i, 2) == "/*") { cc = 1; i += 2; continue }
          css = css c; mk = mk c; i++; continue
        }
        # A block comment still open at the closing tag swallowed the rest of
        # the block: either the script is broken or a `/*` was misread, and
        # both are a lost parse, not a clean block.
        if (tolower(substr(line, i, 8)) == "</script" && substr(line, i + 8, 1) ~ /^([[:space:]]|\/|>)?$/) {
          if (jc && lost == "") lost = "스크립트 주석이 </script> 앞에서 닫히지 않았다 (" NR "행)"
          if ((jq == "`" || tk > 0) && lost == "") lost = "스크립트 템플릿 문자열이 </script> 앞에서 닫히지 않았다 (" NR "행)"
          mode = "html"; jc = 0; jq = ""; tk = 0; jr = 0; jrc = 0; jline = 0; continue
        }
        if (jline) { i++; continue }
        if (jc) { if (substr(line, i, 2) == "*/") { jc = 0; i += 2 } else i++; continue }
        if (jq != "") {
          if (c == "\\") { js = js substr(line, i, 2); esc = (i == n); i += 2; continue }
          # A `${` in a template string opens a code substitution, which can
          # hold strings, comments and nested templates of its own; the
          # template text resumes only at the `}` that closes it (tb counts
          # the braces opened inside each of the tk open substitutions).
          if (jq == "`" && substr(line, i, 2) == "${") {
            tk++; tb[tk] = 0; jq = ""; jp = "{"; jw = ""; js = js "${"; i += 2; continue
          }
          if (c == jq) jq = ""
          js = js c; i++; continue
        }
        # Inside a regex literal a `/*` or a quote is text; the literal ends at
        # the first unescaped `/` outside a [...] class.
        if (jr) {
          if (c == "\\") { js = js substr(line, i, 2); i += 2; continue }
          if (jrc) { if (c == "]") jrc = 0 }
          else if (c == "[") jrc = 1
          else if (c == "/") { jr = 0; jp = "a"; jw = "" }
          js = js c; i++; continue
        }
        if (tk > 0 && c == "{") tb[tk]++
        else if (tk > 0 && c == "}") {
          if (tb[tk] == 0) { tk--; jq = "`"; js = js c; i++; continue }
          tb[tk]--
        }
        if (c == "\"" || c == "\047" || c == "`") { jq = c; jp = "a"; jw = ""; js = js c; i++; continue }
        if (substr(line, i, 2) == "/*") { jc = 1; i += 2; continue }
        # Strings and regex literals are consumed above, so a `//` that gets
        # here is a line comment whatever stands before it (`"a"// note`).
        if (substr(line, i, 2) == "//") { jline = 1; i += 2; continue }
        # A `/` where no operand can stand (script start, after an operator or
        # an opening bracket, or after a keyword such as `return`) opens a
        # regex literal; after a name, a number or a closing bracket it divides.
        if (c == "/" && (jp == "" || index("(,=:[!&|?{};+-*%<>~^", jp) > 0 || jw ~ /^(return|typeof|case|do|else|in|of|new|delete|void|throw|instanceof|yield|await)$/)) {
          jr = 1; jrc = 0; js = js c; i++; continue
        }
        if (c ~ /[A-Za-z0-9_$]/) { jw = (jp ~ /[A-Za-z0-9_$]/ && !jsp) ? jw c : c; jp = c; jsp = 0 }
        else if (c ~ /[[:space:]]/) jsp = 1
        else { jp = c; jw = ""; jsp = 0 }
        js = js c; i++
      }
      if (intag) { tag = tag " "; if (q == "") { naming = 0; aval = 0 } }
      # A quoted CSS or JS string ends at an unescaped line end; only a JS
      # template string carries on to the next line. A regex literal never
      # spans lines.
      if (!esc) { cq = ""; if (jq != "`") jq = "" }
      jr = 0; jrc = 0; jsp = 1
      print css > (out "/css"); print mk > (out "/markup"); print js > (out "/script")
    }
    END {
      why = ""
      if (lost != "") { print "visual-check.sh: " file " 파싱을 잃었다 — " lost > "/dev/stderr"; exit 2 }
      if (hc) why = "HTML 주석이 닫히지 않았다"
      else if (cc) why = "CSS 주석이 닫히지 않았다"
      else if (jc) why = "스크립트 주석이 닫히지 않았다"
      else if (jq == "`" || tk > 0) why = "스크립트 템플릿 문자열이 닫히지 않았다"
      else if (intag) why = "태그가 닫히지 않았다"
      else if (mode == "style") why = "<style> 이 닫히지 않았다"
      else if (mode == "script") why = "<script> 가 닫히지 않았다"
      if (why != "") { print "visual-check.sh: " file " 파싱을 잃었다 — " why " (파일 끝)" > "/dev/stderr"; exit 2 }
    }
  ' "$1"
}

# font_view <screen file> <tokens file or -> <copy path> <found file> — set
# FONT_VIEW to the file the other rules read: the screen itself when it holds
# no font block, else a copy with the same line numbers and no font bytes. One
# block whose content has the sha256 of the tokens file's fingerprint line (its
# last line) leaves empty lines; otherwise only the value after `base64,` is
# dropped, in every block. With a tokens file, the `font-block\t<line>` finding
# the block draws, if any, is appended to the found file.
font_view() {
  local mark='' n o c second same=0
  FONT_VIEW=$1
  if [ "$2" != - ]; then
    mark=$(LC_ALL=C awk '
      { sub(/\r$/, "") }
      $0 != "" { l = $0 }
      END {
        p = "/* cc-fonts sha256="; v = substr(l, length(p) + 1, 64)
        if (l == p v " */" && length(v) == 64 && v ~ /^[0-9a-f]+$/) print v
      }
    ' "$2")
  fi
  : > "$3.body"
  LC_ALL=C awk -v body="$3.body" '
    { s = "" }
    index($0, "<style data-cc-fonts>") || index($0, "</style>") { s = $0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", s) }
    !inb { if (s == "<style data-cc-fonts>") { inb = 1; at = FNR; bn = 0 }; next }
    s == "</style>" {
      inb = 0; k++
      if (k == 1) { o = at; c = FNR; for (i = 1; i <= bn; i++) print b[i] > body }
      else if (k == 2) second = at
      next
    }
    k == 0 { b[++bn] = $0 }
    END { print k + 0, o + 0, c + 0, second + 0 }
  ' "$1" > "$3.marks"
  read -r n o c second < "$3.marks"
  if [ "$n" = 1 ] && [ -n "$mark" ] && [ "$(sha256_of "$3.body")" = "$mark" ]; then same=1; fi
  if [ "$2" != - ]; then
    if [ "$n" = 0 ]; then
      [ -z "$mark" ] || printf 'font-block\t1\n' >> "$4"
    elif [ "$n" != 1 ]; then
      printf 'font-block\t%s\n' "$second" >> "$4"
    elif [ "$same" = 0 ]; then
      printf 'font-block\t%s\n' "$o" >> "$4"
    fi
  fi
  [ "$n" != 0 ] || return 0
  FONT_VIEW=$3
  if [ "$same" = 1 ]; then
    LC_ALL=C awk -v o="$o" -v c="$c" 'FNR > o + 0 && FNR < c + 0 { print ""; next } { print }' "$1" > "$3"
    return 0
  fi
  # The closing lines are read first, so an opening line with none is no block.
  LC_ALL=C awk '
    { s = "" }
    index($0, "<style data-cc-fonts>") || index($0, "</style>") { s = $0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", s) }
    NR == FNR {
      if (!inb) { if (s == "<style data-cc-fonts>") { inb = 1; at = FNR } }
      else if (s == "</style>") { inb = 0; end[at] = FNR }
      next
    }
    FNR < stop {
      out = ""; r = $0
      while ((p = index(r, "base64,")) > 0) {
        out = out substr(r, 1, p + 6); r = substr(r, p + 7)
        if (match(r, /^[^)"\047[:space:]]+/)) r = substr(r, RLENGTH + 1)
      }
      print out r; next
    }
    { if (FNR in end) stop = end[FNR]; print }
  ' "$1" "$1" > "$3"
}

# hits <rule> <stream file> <regex> [i] — append `<rule>\t<line>` per match.
hits() {
  local opt=-nE
  [ "${4:-}" = i ] && opt=-niE
  { grep "$opt" -- "$3" "$2" || true; } | cut -d: -f1 | awk -v r="$1" '{print r "\t" $1}' >> "$FOUND"
}

# font_hits <rule> <stream file> <regex> <families file> <generic name> —
# `hits` for a ban item on a kind of font the design system chose. In each
# `font`/`font-family` declaration whose value holds a chosen family, that
# family and the generic name are masked inside that value alone, and a line is
# a match only when it matches both as it stands and masked. A family is masked
# as a whole list item, so choosing `Georgia` masks no `Georgia Pro`.
font_hits() {
  { grep -nE -- "$3" "$2" || true; } | cut -d: -f1 > "$WORK/fhits"
  [ -s "$WORK/fhits" ] || return 0
  LC_ALL=C awk -v gen="$5" '
    # The length of a declaration value at the start of v. It ends at `;`, `}`,
    # `<`, `>`, the next declaration, or a quote that opens no family name (the
    # one closing a style attribute).
    function value_len(v,   i, n, c, j, t) {
      n = length(v)
      for (i = 1; i <= n; i++) {
        c = substr(v, i, 1)
        if (index(";}<>", c)) return i - 1
        if (c == "f" && substr(v, i, 40) ~ /^font(-family)?[[:space:]]*:/) return i - 1
        if (c == "\"" || c == "\047") {
          j = index(substr(v, i + 1), c); t = substr(v, i + 1, j - 1)
          if (!j || t ~ /[<>=;{}"\047]/ || (i > 1 && substr(v, i - 1, 1) !~ /[[:space:],(]/)) return i - 1
          i += j
        }
      }
      return n
    }
    function is_size(s) {
      sub(/^.*[[:space:]]/, "", s)
      return s ~ /^[.0-9]/ || s ~ /\)$/ || s ~ /^(xx?-small|small|medium|large|x?x?x-large|smaller|larger)$/
    }
    # 1 for a chosen family, 2 for the generic name, 0 for any other item; ms
    # and ml hold the place of the name in the item.
    function item(it, short,   s, e, c, p, low, nm, l) {
      sub(/[[:space:]]*![[:space:]]*[Ii][Mm][Pp][Oo][Rr][Tt][Aa][Nn][Tt][[:space:]]*$/, "", it)
      sub(/[[:space:])]+$/, "", it)
      s = 1; while (substr(it, s, 1) ~ /[[:space:]]/) s++
      e = length(it); c = substr(it, e, 1)
      if (c == "\"" || c == "\047") {
        for (p = e - 1; p >= s && substr(it, p, 1) != c; p--) ;
        if (p < s || (p > s && !short)) return 0
        ms = p + 1; ml = e - p - 1
        return (tolower(substr(it, ms, ml)) in fam) ? 1 : 0
      }
      low = tolower(substr(it, s)); ms = s; ml = length(low)
      if (low in fam) return 1
      if (low == gen) return 2
      if (!short) return 0
      for (nm in all) {
        l = length(nm)
        if (length(low) > l + 1 && substr(low, length(low) - l) == " " nm && is_size(substr(low, 1, length(low) - l - 1))) {
          ms = e - l + 1; ml = l
          return (nm in fam) ? 1 : 2
        }
      }
      return 0
    }
    function mask(v, short,   n, i, c, q, its, k, cls, at, len, any, out) {
      n = length(v); k = 1; its[1] = ""; q = ""
      for (i = 1; i <= n; i++) {
        c = substr(v, i, 1)
        if (q != "") { if (c == q) q = "" }
        else if (c == "\"" || c == "\047") q = c
        else if (c == ",") { its[++k] = ""; continue }
        its[k] = its[k] c
      }
      for (i = 1; i <= k; i++) { cls[i] = item(its[i], short); at[i] = ms; len[i] = ml; if (cls[i] == 1) any = 1 }
      if (!any) return v
      out = ""
      for (i = 1; i <= k; i++) {
        if (cls[i]) its[i] = substr(its[i], 1, at[i] - 1) " " substr(its[i], at[i] + len[i])
        out = out (i > 1 ? "," : "") its[i]
      }
      return out
    }
    FILENAME == ARGV[1] { fam[tolower($0)] = 1; all[tolower($0)] = 1; next }
    FILENAME == ARGV[2] { want[$1] = 1; next }
    FNR == 1 { all[gen] = 1 }
    !(FNR in want) { print ""; next }
    {
      out = ""; r = $0
      while (match(r, /font(-family)?[[:space:]]*:/)) {
        short = substr(r, RSTART, 5) != "font-"
        out = out substr(r, 1, RSTART + RLENGTH - 1); r = substr(r, RSTART + RLENGTH)
        l = value_len(r); out = out mask(substr(r, 1, l), short); r = substr(r, l + 1)
      }
      print out r
    }
  ' "$4" "$WORK/fhits" "$2" > "$WORK/masked"
  { grep -nE -- "$3" "$WORK/masked" || true; } | cut -d: -f1 \
    | awk -v r="$1" 'NR == FNR { h[$1] = 1; next } $1 in h { print r "\t" $1 }' "$WORK/fhits" - >> "$FOUND"
}

ext_refs() {
  {
    grep -noiE -- "$REF_ATTR" "$1" || true
    grep -noiE -- "$REF_URL" "$1" || true
    grep -noiE -- "$REF_IMPORT" "$1" || true
  } | LC_ALL=C awk '
    {
      ln = $0; sub(/:.*/, "", ln); m = substr($0, length(ln) + 2); v = m
      if (tolower(m) ~ /^@import/) sub(/^@[Ii][Mm][Pp][Oo][Rr][Tt][[:space:]]*/, "", v)
      else sub(/^[^=(]*[=(]/, "", v)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      if (v ~ /^["\047]/) { v = substr(v, 2); sub(/["\047]$/, "", v) }
      gsub(/^[[:space:]]+/, "", v); sub(/[[:space:]].*$/, "", v)
      lv = tolower(v)
      if (v == "" || v ~ /^#/ || v == "./support.js") next
      if (lv ~ /^(data|mailto|tel|javascript|about|blob):/) next
      print "external-ref\t" ln
    }
  ' >> "$FOUND"
}

# token_undefined <stream dir> — print `token-undefined\t<line>` for every
# custom property the css or script stream references with `var(` but the file
# never defines, on the line of its first reference.
token_undefined() {
  LC_ALL=C awk '
    function refs(line, ln,   r, nm) {
      r = line
      while (match(r, /var\([[:space:]]*--[A-Za-z0-9_-]+/)) {
        nm = substr(r, RSTART, RLENGTH); sub(/^var\([[:space:]]*/, "", nm)
        if (!(nm in first) || ln < first[nm]) first[nm] = ln
        r = substr(r, RSTART + RLENGTH)
      }
    }
    FILENAME == ARGV[1] {
      refs($0, FNR)
      r = $0
      while (match(r, /--[A-Za-z0-9_-]+[[:space:]]*:/)) {
        nm = substr(r, RSTART, RLENGTH); sub(/[[:space:]]*:$/, "", nm); def[nm] = 1
        r = substr(r, RSTART + RLENGTH)
      }
      r = $0
      while (match(r, /@property[[:space:]]+--[A-Za-z0-9_-]+/)) {
        nm = substr(r, RSTART, RLENGTH); sub(/^@property[[:space:]]+/, "", nm); def[nm] = 1
        r = substr(r, RSTART + RLENGTH)
      }
      next
    }
    {
      refs($0, FNR)
      r = $0
      while (match(r, /["\047`]--[A-Za-z0-9_-]+["\047`]/)) {
        def[substr(r, RSTART + 1, RLENGTH - 2)] = 1
        r = substr(r, RSTART + RLENGTH)
      }
    }
    END { for (nm in first) if (!(nm in def)) print "token-undefined\t" first[nm] }
  ' "$1/css" "$1/script"
}

# token_block <screen file> <tokens file> <range file> — print the
# `token-block\t<line>` finding, if any, for the screen's token block, and
# write `<opening line> <closing line>` to the range file when the block is
# there exactly once and equals the tokens file line by line.
token_block() {
  LC_ALL=C awk -v ex="$3" '
    FILENAME == ARGV[1] { t[++tn] = $0; next }
    {
      s = $0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
      if (!inb) { if (s == "<style data-cc-tokens>") { inb = 1; o = FNR; cn = 0; ok = 1 }; next }
      if (s == "</style>") {
        if (cn != tn) ok = 0
        k++
        if (k == 1) { bo = o; bc = FNR; bok = ok } else if (k == 2) second = o
        inb = 0; next
      }
      cn++
      if (cn > tn || $0 != t[cn]) ok = 0
    }
    END {
      if (k == 0) print "token-block\t1"
      else if (k >= 2) print "token-block\t" second
      else if (!bok) print "token-block\t" bo
      else print bo " " bc > ex
    }
  ' "$2" "$1"
}

# asset_marks <screen file> — one record per asset marker or region of the raw
# file, tab-separated: `marker <line> <id>`, `region <start> <end> <id>
# <sha256>` or `bad <line>`. visual-asset.sh reads the same three marker forms.
asset_marks() {
  LC_ALL=C awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    {
      t = trim($0)
      if (index(t, "<!-- cc-asset:") != 1) next
      rest = substr(t, length("<!-- cc-asset:") + 1)
      id = rest; sub(/[ ].*$/, "", id)
      tail = substr(rest, length(id) + 1)
      if (id !~ /^[a-z0-9-]+$/) { print "bad\t" FNR; next }
      if (tail == " -->") { if (open) print "bad\t" FNR; else print "marker\t" FNR "\t" id; next }
      if (tail == " 끝 -->") {
        if (!open) { print "bad\t" FNR; next }
        if (id != oid) { print "bad\t" FNR; print "bad\t" os; open = 0; next }
        print "region\t" os "\t" FNR "\t" oid "\t" osha; open = 0; next
      }
      if (index(tail, " 시작 sha256=") == 1 && substr(tail, length(tail) - 3) == " -->") {
        sha = substr(tail, length(" 시작 sha256=") + 1); sha = substr(sha, 1, length(sha) - 4)
        if (sha ~ /^[0-9a-f]+$/ && length(sha) == 64) {
          if (open) print "bad\t" os
          open = 1; os = FNR; oid = id; osha = sha; next
        }
      }
      print "bad\t" FNR
    }
    END { if (open) print "bad\t" os }
  ' "$1"
}

# asset_regions <screen file> <range file> — print an `asset-region\t<line>`
# finding for every marker or region that does not stand, and append
# `<start>\t<end>` to the range file for every region whose bytes equal its
# asset file's render.
asset_regions() {
  local f=$1 dir base kind a b id sha ext cand pre hit
  dir=$(dirname "$f"); base=$(basename "$f")
  asset_marks "$f" > "$WORK/marks"
  while IFS="$(printf '\t')" read -r kind a b id sha; do
    case "$kind" in
      marker|bad) printf 'asset-region\t%s\n' "$a" ;;
      region)
        hit=''
        for ext in svg webp png jpg; do
          for cand in "$dir"/*.asset-"$id"."$ext"; do
            [ -f "$cand" ] || continue
            pre=$(basename "$cand"); pre=${pre%.asset-"$id"."$ext"}
            case "$base" in "$pre".*) ;; *) continue ;; esac
            [ "$(sha256_of "$cand")" = "$sha" ] || continue
            hit=$cand; break 2
          done
        done
        if [ -z "$hit" ]; then printf 'asset-region\t%s\n' "$a"; continue; fi
        bash "$(dirname "${BASH_SOURCE[0]}")/visual-asset.sh" render "$hit" > "$WORK/awant" 2>/dev/null \
          || { printf 'asset-region\t%s\n' "$a"; continue; }
        if [ -s "$WORK/awant" ] && [ -n "$(tail -c 1 "$WORK/awant")" ]; then printf '\n' >> "$WORK/awant"; fi
        if [ "$b" -gt $((a + 1)) ]; then
          sed -n "$((a + 1)),$((b - 1))p" "$f" > "$WORK/ahave"
        else
          : > "$WORK/ahave"
        fi
        if cmp -s "$WORK/awant" "$WORK/ahave"; then
          printf '%s\t%s\n' "$a" "$b" >> "$2"
        else
          printf 'asset-region\t%s\n' "$a"
        fi ;;
    esac
  done < "$WORK/marks"
}

# The shipped ban seed: which ids are 표현, and which patterns it replaced.
BAN_SEED="$(dirname "${BASH_SOURCE[0]}")/visual-bans.seed"

# seed_line <prefix> — the first line of the shipped seed that starts with
# <prefix>, or nothing.
seed_line() {
  LC_ALL=C awk -v p="$1" 'index($0, p) == 1 { print; exit }' "$BAN_SEED"
}

# ban_nature <description> <has seed line: 1|0> <seed description> — 표현 or
# 결함. An id the seed holds takes the seed's mark and the read list's own mark
# is not looked at; any other id takes its own line's mark; no mark is 결함.
ban_nature() {
  local desc=$1
  [ "$2" = 0 ] || desc=$3
  case "$desc" in '[표현] '*) echo 표현 ;; *) echo 결함 ;; esac
}

# Parse a ban file into "<id>\t<kind>\t<nature>\t<pattern>" lines on stdout;
# exit 2 on a malformed line or a pattern grep -E cannot read. A line of a seed
# id whose pattern is, byte for byte, one the seed names on an `# 옛 패턴:`
# line runs with the seed's current pattern; any other pattern is a person's
# edit and is kept.
load_bans() {
  local line id kind rest desc pat sline sdesc has grc lno=0
  while IFS= read -r line || [ -n "$line" ]; do
    lno=$((lno + 1))
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *' | '*' | '*' | '*) ;; *)
      echo "visual-check.sh: 금지 목록 ${lno}번 줄이 '<id> | <종류> | <설명> | <패턴>' 꼴이 아니다" >&2; exit 2 ;;
    esac
    id=${line%%' | '*}; rest=${line#*' | '}
    kind=${rest%%' | '*}; rest=${rest#*' | '}
    desc=${rest%%' | '*}; pat=${rest#*' | '}
    printf '%s' "$id" | grep -qE '^[a-z0-9][a-z0-9-]*$' \
      || { echo "visual-check.sh: 금지 목록 ${lno}번 줄의 id '${id}' 가 [a-z0-9-] 꼴이 아니다" >&2; exit 2; }
    sline=$(seed_line "$id | "); has=0; sdesc=''
    if [ -n "$sline" ]; then
      has=1; rest=${sline#*' | '}; rest=${rest#*' | '}; sdesc=${rest%%' | '*}
    fi
    case "$kind" in
      판단) printf '%s\t%s\t%s\t-\n' "$id" "$kind" "$(ban_nature "$desc" "$has" "$sdesc")" ;;
      마크업|스크립트)
        if [ "$has" = 1 ] && LC_ALL=C grep -qxF -- "# 옛 패턴: ${id} | ${pat}" "$BAN_SEED"; then
          pat=${rest#*' | '}
        fi
        grc=0
        grep -E -- "$pat" </dev/null >/dev/null 2>&1 || grc=$?
        [ "$grc" != 2 ] || { echo "visual-check.sh: 금지 목록 ${lno}번 줄(${id})의 패턴이 grep -E 로 읽히지 않는다" >&2; exit 2; }
        printf '%s\t%s\t%s\t%s\n' "$id" "$kind" "$(ban_nature "$desc" "$has" "$sdesc")" "$pat"
        ;;
      *) echo "visual-check.sh: 금지 목록 ${lno}번 줄의 종류 '${kind}' 는 마크업·스크립트·판단 밖이다" >&2; exit 2 ;;
    esac
  done < "$1"
}

# read_intents <system.md> <parsed ban list> <lifted ids> — read every line
# that starts with `**의도 표현**` and set INTENT_SEEN (1 when there is one),
# INTENT_IDS (the ids that pass, space-separated), INTENT_PASS and INTENT_SKIP
# (the two header values, empty when nothing goes there). A line passes when it
# reads `**의도 표현**: <id> — <reason> — <source>`, the source `사람` or
# `저자 제안`, and its id is in the read list as 표현. The source is what
# follows the last ` — `, so a reason may hold one. An id has one line: a
# second one is a form error. An id that is lifted too is left to the lift.
read_intents() {
  local line rest id src why nature lno=0 seen=' '
  INTENT_SEEN=0; INTENT_IDS=''; INTENT_PASS=''; INTENT_SKIP=''
  while IFS= read -r line || [ -n "$line" ]; do
    lno=$((lno + 1))
    case "$line" in '**의도 표현**'*) ;; *) continue ;; esac
    INTENT_SEEN=1; id=''
    case "$line" in
      '**의도 표현**: '*' — '*' — '*)
        rest=${line#'**의도 표현**: '}
        id=${rest%%' — '*}; rest=${rest#*' — '}
        src=${rest##*' — '}; why=${rest%' — '*}
        case "$src" in 사람|'저자 제안') ;; *) id='' ;; esac
        [ -n "${why//[[:space:]]/}" ] || id=''
        printf '%s' "$id" | grep -qE '^[a-z0-9][a-z0-9-]*$' || id=''
        case "$seen" in *" $id "*) id='' ;; esac
        ;;
    esac
    if [ -z "$id" ]; then
      INTENT_SKIP="${INTENT_SKIP:+$INTENT_SKIP, }${lno}번 줄(꼴 오류)"
      continue
    fi
    seen="$seen$id "
    case " $3 " in *" $id "*) continue ;; esac
    nature=$(LC_ALL=C awk -F '\t' -v id="$id" '$1 == id { print $3; exit }' "$2")
    case "$nature" in
      표현)
        INTENT_IDS="${INTENT_IDS:+$INTENT_IDS }$id"
        INTENT_PASS="${INTENT_PASS:+$INTENT_PASS, }${id}(${src})" ;;
      결함) INTENT_SKIP="${INTENT_SKIP:+$INTENT_SKIP, }${id}(결함)" ;;
      *) INTENT_SKIP="${INTENT_SKIP:+$INTENT_SKIP, }${id}(목록에 없음)" ;;
    esac
  done < "$1"
}

# dc_skeleton <stream dir> — print a `dc-skeleton\t<line>` finding for each
# way the file departs from the Design Component skeleton (see the header).
dc_skeleton() {
  LC_ALL=C awk '
    function before(l1, p1, l2, p2) { return l1 < l2 || (l1 == l2 && p1 < p2) }
    function hit(ln) { print "dc-skeleton\t" ln }
    FILENAME == ARGV[1] { mk[FNR] = $0; nm = FNR; next }
    { js[FNR] = $0 }
    END {
      nt = 0; intag = 0
      for (ln = 1; ln <= nm; ln++) {
        s = mk[ln]; n = length(s); i = 1
        while (i <= n) {
          c = substr(s, i, 1)
          if (intag) {
            if (q != "") { if (c == q) q = ""; at[nt] = at[nt] c; i++; continue }
            if (c == ">") { intag = 0; i++; continue }
            if (naming) {
              if (c ~ /[[:space:]]/ || c == "/") naming = 0
              else { tn[nt] = tn[nt] tolower(c); i++; continue }
            }
            # an[] keeps the attribute names alone, space-separated: a quoted
            # or unquoted value adds nothing, and `=` or `/` ends a name.
            if ((c == "\"" || c == "\047") && aeq) { q = c; aeq = 0; at[nt] = at[nt] c; an[nt] = an[nt] " "; i++; continue }
            if (c ~ /[[:space:]]/) { av = 0; an[nt] = an[nt] " " }
            else if (!av && aeq) av = 1
            else if (!av) an[nt] = an[nt] ((c == "=" || c == "/") ? " " : c)
            if (c == "=" && !av) aeq = 1
            else if (c !~ /[[:space:]]/) aeq = 0
            at[nt] = at[nt] c; i++; continue
          }
          nx = substr(s, i + 1, 1)
          if (c == "<" && (nx ~ /[A-Za-z]/ || nx == "/")) {
            nt++; tl[nt] = ln; tp[nt] = i; tn[nt] = ""; at[nt] = ""; an[nt] = ""
            intag = 1; naming = 1; aeq = 0; av = 0; q = ""
            if (nx == "/") { tc[nt] = 1; i += 2 } else { tc[nt] = 0; i++ }
            continue
          }
          i++
        }
        # A line end inside a tag is whitespace: it ends the tag name.
        if (intag) { naming = 0; av = 0; at[nt] = at[nt] " "; an[nt] = an[nt] " " }
      }

      ns = 0; nb = 0; no = 0; nc = 0; h1 = 0
      for (k = 1; k <= nt; k++) {
        if (!tc[k] && tn[k] == "script") {
          a = " " at[k] " "
          if (a ~ /[[:space:]]src[[:space:]]*=[[:space:]]*("\.\/support\.js"|\047\.\/support\.js\047|\.\/support\.js[[:space:]\/])/) {
            ns++; if (ns == 1) s1 = k; else if (ns == 2) s2 = k
          }
          if (a ~ /[[:space:]]type[[:space:]]*=[[:space:]]*("text\/x-dc"|\047text\/x-dc\047)/ && a ~ /[[:space:]]data-dc-script([[:space:]]|=|\/)/) {
            nb++; if (nb == 1) b1 = k; else if (nb == 2) b2 = k
          }
        }
        if (tc[k] && tn[k] == "head" && !h1) h1 = k
        if (!tc[k] && tn[k] == "x-dc") { no++; if (no == 1) o1 = k; else if (no == 2) o2 = k }
        if (tc[k] && tn[k] == "x-dc") { nc++; if (nc == 1) c1 = k; else if (nc == 2) c2 = k }
      }

      if (ns == 0) hit(1)
      else if (ns >= 2) hit(tl[s2])
      else if (!h1) hit(1)
      else if (!before(tl[s1], tp[s1], tl[h1], tp[h1])) hit(tl[h1])

      if (no == 0 || nc == 0) hit(1)
      if (no >= 2) hit(tl[o2])
      if (nc >= 2) hit(tl[c2])
      if (no == 1 && nc == 1 && !before(tl[o1], tp[o1], tl[c1], tp[c1])) hit(tl[c1])

      if (nb == 0) hit(1)
      else if (nb >= 2) hit(tl[b2])
      else {
        if (nc == 1 && !before(tl[c1], tp[c1], tl[b1], tp[b1])) hit(tl[b1])
        e = 0
        for (k = b1 + 1; k <= nt; k++) if (tc[k] && tn[k] == "script") { e = k; break }
        last = e ? tl[e] : nm; body = ""
        for (ln = tl[b1]; ln <= last; ln++) body = body " " js[ln]
        if (body !~ /extends[[:space:]]+DCLogic/) hit(1)
      }

      if (no >= 1 && nc >= 1 && before(tl[o1], tp[o1], tl[c1], tp[c1])) {
        lo = tl[o1]; hi = tl[c1]
        # Inside the region a tag named `x-import`, or an opening tag with an
        # attribute named exactly `sc-for`, `sc-if` or `data-props`, is a
        # finding on the tag line; `{{` is a substring in either stream.
        for (k = 1; k <= nt; k++) {
          # The `<x-dc>` opening tag counts as inside, as its `{{` does.
          if (k != o1 && (!before(tl[o1], tp[o1], tl[k], tp[k]) || !before(tl[k], tp[k], tl[c1], tp[c1]))) continue
          if (tn[k] == "x-import" || (!tc[k] && (" " an[k] " ") ~ /[[:space:]](sc-for|sc-if|data-props)[[:space:]]/)) bad[tl[k]] = 1
        }
        for (ln = lo; ln <= hi; ln++) {
          m = mk[ln]
          st = (ln == lo) ? tp[o1] : 1
          en = (ln == hi) ? tp[c1] - 1 : length(m)
          m = substr(m, st, en - st + 1)
          j = js[ln]
          # On a boundary line the script stream belongs inside only when no
          # script outside the region shares the line.
          for (k = 1; k <= nt; k++) {
            if (tn[k] != "script" || tl[k] != ln) continue
            if (ln == hi && !tc[k] && tp[k] > tp[c1]) j = ""
            if (ln == lo && tc[k] && tp[k] < tp[o1]) j = ""
          }
          if (index(m, "{{") || index(j, "{{")) bad[ln] = 1
          if (bad[ln]) hit(ln)
        }
      }
    }
  ' "$1/markup" "$1/script"
}

cmd_scan() {
  local files='' bans='' lifts='' tokens='' form=일반 f
  local -a fl=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --bans) [ $# -ge 2 ] || usage; bans=$2; shift 2 ;;
      --lifts) [ $# -ge 2 ] || usage; lifts=$2; shift 2 ;;
      --tokens) [ $# -ge 2 ] || usage; tokens=$2; shift 2 ;;
      --form)
        [ $# -ge 2 ] || usage
        case "$2" in DC|일반) form=$2 ;; *) usage ;; esac
        shift 2 ;;
      --*) usage ;;
      *) fl+=("$1"); shift ;;
    esac
  done
  [ "${#fl[@]}" -gt 0 ] || usage
  for f in "${fl[@]}"; do
    [ -f "$f" ] || { echo "visual-check.sh scan: 화면 파일이 없다: $f" >&2; exit 2; }
  done
  [ -z "$bans" ] || [ -f "$bans" ] || { echo "visual-check.sh scan: 금지 목록 파일이 없다: $bans" >&2; exit 2; }
  [ -z "$bans" ] || { [ -f "$BAN_SEED" ] && [ -r "$BAN_SEED" ]; } || { echo "visual-check.sh scan: 금지 목록 씨앗을 읽을 수 없다: $BAN_SEED" >&2; exit 2; }
  [ -z "$lifts" ] || [ -f "$lifts" ] || { echo "visual-check.sh scan: system.md 가 없다: $lifts" >&2; exit 2; }
  if [ -n "$tokens" ]; then
    [ -f "$tokens" ] || { echo "visual-check.sh scan: 토큰 파일이 없다: $tokens" >&2; exit 2; }
    if LC_ALL=C grep -qiF '</style' "$tokens"; then
      echo "visual-check.sh scan: 토큰 파일이 </style 를 담아 화면의 토큰 블록에 넣을 수 없다: $tokens" >&2; exit 2
    fi
  fi

  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  local banlist="$WORK/bans" lifted=''
  : > "$banlist"
  [ -z "$bans" ] || load_bans "$bans" > "$banlist"
  if [ -n "$lifts" ]; then
    lifted=$(sed -nE 's/^\*\*금지 해제\*\*:[[:space:]]*([a-z0-9-]+)[[:space:]]+—.*$/\1/p' "$lifts" | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')
  fi
  INTENT_SEEN=0; INTENT_IDS=''
  if [ -n "$bans" ] && [ -n "$lifts" ]; then
    read_intents "$lifts" "$banlist" "$lifted"
  fi
  # The chosen fonts, `<kind>\t<family>` per line, come from the directory of
  # the tokens file; a screen's own place never names them.
  local fontdir fonts=''
  : > "$WORK/chosen"
  if [ -n "$tokens" ]; then
    fontdir=$(dirname "$tokens")
    if [ -e "$fontdir/fonts.json" ] || [ -L "$fontdir/fonts.json" ]; then
      python3 -I "$(dirname "${BASH_SOURCE[0]}")/visual-fonts.py" choices "$fontdir" > "$WORK/chosen" 2> "$WORK/chosen.err" \
        || { echo "visual-check.sh scan: 고른 글꼴을 읽을 수 없다: $(tail -n 1 "$WORK/chosen.err")" >&2; exit 2; }
      fonts=$(awk -F '\t' '!seen[tolower($2)]++ { printf "%s%s(%s)", (n++ ? ", " : ""), $2, $1 }' "$WORK/chosen")
    fi
  fi
  awk -F '\t' '$1 == "세리프" { print $2 }' "$WORK/chosen" > "$WORK/chosen.serif"
  awk -F '\t' '$1 == "고정폭" { print $2 }' "$WORK/chosen" > "$WORK/chosen.mono"

  echo "# 검사 밖: 계산된 색(스크립트가 실행 중에 값을 이어 만드는 색)은 이 검사가 보지 못한다"
  if [ -n "$lifted" ]; then
    echo "# 금지 해제: $(printf '%s' "$lifted" | sed 's/ /, /g')"
  else
    echo "# 금지 해제: 없음"
  fi
  if [ -n "$tokens" ]; then
    echo "# 토큰 블록: $tokens 와 대조"
  else
    echo "# 토큰 블록: 대조 안 함 (--tokens 없음)"
  fi
  if [ "$INTENT_SEEN" = 1 ]; then
    echo "# 의도 통과: ${INTENT_PASS:-없음}"
    echo "# 의도 무시: ${INTENT_SKIP:-없음}"
  fi
  [ -z "$fonts" ] || echo "# 글꼴: $fonts"

  local any=0 s id kind nature pat bo bc
  for f in "${fl[@]}"; do
    s="$WORK/s"
    rm -rf "$s"; mkdir "$s"
    FOUND="$WORK/found"
    : > "$FOUND"
    font_view "$f" "${tokens:--}" "$WORK/view" "$FOUND"
    split_streams "$FONT_VIEW" "$s" "$f" || exit 2

    { grep -nE -- "$CSS_HEX" "$s/css" || true; } | { grep -vE -- "$CSS_SELECTOR" || true; } \
      | cut -d: -f1 | awk '{print "token-color\t" $1}' >> "$FOUND"
    hits token-color "$s/css" "$CSS_FN" i
    hits token-color "$s/css" "$CSS_NAMED" i
    hits token-color "$s/markup" "$MK_ATTR_HEX" i
    hits token-color "$s/markup" "$MK_ATTR_NAMED" i
    hits token-color "$s/script" "$JS_HEX"
    hits token-color "$s/script" "$JS_FN" i
    hits token-color "$s/script" "$JS_NAMED" i
    hits token-space "$s/css" "$CSS_SPACE"
    ext_refs "$s/markup"
    hits external-ref "$s/script" "$JS_URL" i

    while IFS="$(printf '\t')" read -r id kind nature pat; do
      [ -n "$id" ] && [ "$kind" != 판단 ] || continue
      case " $lifted $INTENT_IDS " in *" $id "*) continue ;; esac
      if [ "$kind:$id" = 마크업:serif-display ] && [ -s "$WORK/chosen.serif" ]; then
        font_hits "$id" "$s/markup" "$pat" "$WORK/chosen.serif" serif
      elif [ "$kind:$id" = 마크업:mono-label ] && [ -s "$WORK/chosen.mono" ]; then
        font_hits "$id" "$s/markup" "$pat" "$WORK/chosen.mono" monospace
      elif [ "$kind" = 마크업 ]; then
        hits "$id" "$s/markup" "$pat"
      else
        hits "$id" "$s/script" "$pat"
      fi
    done < "$banlist"

    token_undefined "$s" >> "$FOUND"
    [ "$form" != DC ] || dc_skeleton "$s" >> "$FOUND"
    if [ -n "$tokens" ]; then
      rm -f "$WORK/range"
      token_block "$f" "$tokens" "$WORK/range" >> "$FOUND"
      if [ -s "$WORK/range" ]; then
        read -r bo bc < "$WORK/range"
        awk -F '\t' -v o="$bo" -v c="$bc" \
          '!(($1 == "token-color" || $1 == "token-space") && $2 + 0 > o + 0 && $2 + 0 < c + 0)' \
          "$FOUND" > "$WORK/kept"
        mv "$WORK/kept" "$FOUND"
      fi
    fi

    : > "$WORK/aranges"
    asset_regions "$f" "$WORK/aranges" >> "$FOUND"
    if [ -s "$WORK/aranges" ]; then
      awk -F '\t' '
        NR == FNR { o[++n] = $1; c[n] = $2; next }
        $1 == "token-color" || $1 == "token-space" {
          for (k = 1; k <= n; k++) if ($2 + 0 > o[k] + 0 && $2 + 0 < c[k] + 0) next
        }
        { print }
      ' "$WORK/aranges" "$FOUND" > "$WORK/kept"
      mv "$WORK/kept" "$FOUND"
    fi

    if [ -s "$FOUND" ]; then
      any=1
      LC_ALL=C sort -u "$FOUND" | LC_ALL=C sort -t "$(printf '\t')" -k2,2n -k1,1 \
        | awk -F '\t' -v file="$f" '
            NR == FNR { t = $0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", t); src[FNR] = t; next }
            { print $1 " " file ":" $2 " " src[$2] }
          ' "$FONT_VIEW" -
    fi
  done
  [ "$any" = 0 ] || exit 1
}

cmd_size() {
  [ $# -eq 1 ] || usage
  [ -f "$1" ] || { echo "visual-check.sh size: 화면 파일이 없다: $1" >&2; exit 2; }
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  font_view "$1" - "$WORK/view" /dev/null
  split_streams "$FONT_VIEW" "$WORK" "$1" || exit 2
  { grep -oE '<[A-Za-z]' "$WORK/markup" || true; } | wc -l | tr -d ' '
}

# scan-new <baseline scan file> <candidate scan file> <baseline dir> <candidate
# dir> — the candidate findings the baseline does not have. The hunks of every
# screen file a candidate finding names come from `diff` in its default form,
# one `<name>\t<old start>\t<old end>\t<new start>\t<new end>` line per hunk,
# an empty side written as start 1 and end 0. The awk program then pairs the
# findings inside each hunk by rule id and takes the rest off the multiset of
# the baseline keys, both in the candidate file's order.
cmd_scan_new() {
  [ $# -eq 4 ] || usage
  local bscan=$1 cscan=$2 bdir=$3 cdir=$4 f name rc
  for f in "$bscan" "$cscan"; do
    [ -f "$f" ] && [ -r "$f" ] || { echo "visual-check.sh scan-new: 검사 파일을 읽을 수 없다: $f" >&2; exit 2; }
  done
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  : > "$WORK/hunks"
  LC_ALL=C awk '
    /^# / || /^$/ { next }
    {
      sp = index($0, " "); if (!sp) next
      rest = substr($0, sp + 1)
      if (!match(rest, /:[0-9]+ /)) next
      f = substr(rest, 1, RSTART - 1); n = f; sub(/.*\//, "", n)
      if (sp > 1 && f != "" && n != "") print n
    }
  ' "$cscan" | LC_ALL=C sort -u > "$WORK/names"
  while IFS= read -r name; do
    for f in "$bdir/$name" "$cdir/$name"; do
      [ -f "$f" ] && [ -r "$f" ] || { echo "visual-check.sh scan-new: 비교할 화면 파일을 읽을 수 없다: $f" >&2; exit 2; }
    done
    rc=0
    diff "$bdir/$name" "$cdir/$name" > "$WORK/diff" || rc=$?
    [ "$rc" -le 1 ] || { echo "visual-check.sh scan-new: diff 실패: $name" >&2; exit 2; }
    LC_ALL=C awk -v name="$name" '
      /^[0-9]+(,[0-9]+)?[acd][0-9]+(,[0-9]+)?$/ {
        match($0, /[acd]/); op = substr($0, RSTART, 1)
        o = substr($0, 1, RSTART - 1); nw = substr($0, RSTART + 1)
        if (index(o, ",")) { o1 = substr(o, 1, index(o, ",") - 1); o2 = substr(o, index(o, ",") + 1) } else { o1 = o; o2 = o }
        if (index(nw, ",")) { n1 = substr(nw, 1, index(nw, ",") - 1); n2 = substr(nw, index(nw, ",") + 1) } else { n1 = nw; n2 = nw }
        if (op == "a") { o1 = 1; o2 = 0 }
        if (op == "d") { n1 = 1; n2 = 0 }
        print name "\t" o1 "\t" o2 "\t" n1 "\t" n2
      }
    ' "$WORK/diff" >> "$WORK/hunks"
  done < "$WORK/names"
  LC_ALL=C awk -v hf="$WORK/hunks" -v bf="$bscan" '
    function parse(l,   sp, rest, f) {
      P_ok = 0; P_key = "\001" l
      sp = index(l, " "); if (!sp) return
      P_rule = substr(l, 1, sp - 1); rest = substr(l, sp + 1)
      if (!match(rest, /:[0-9]+ /)) return
      f = substr(rest, 1, RSTART - 1)
      P_line = substr(rest, RSTART + 1, RLENGTH - 2) + 0
      P_text = substr(rest, RSTART + RLENGTH)
      P_name = f; sub(/.*\//, "", P_name)
      if (P_rule == "" || f == "" || P_name == "") return
      P_ok = 1; P_key = P_rule SUBSEP P_name SUBSEP P_text
    }
    function hunk_of(name, ln, side,   k, h) {
      for (k = 1; k <= hc[name]; k++) {
        h = hl[name, k]
        if (side == "o" && ln >= o1[h] && ln <= o2[h]) return h
        if (side == "n" && ln >= n1[h] && ln <= n2[h]) return h
      }
      return 0
    }
    FILENAME == hf {
      split($0, a, "\t"); nh++
      hl[a[1], ++hc[a[1]]] = nh
      o1[nh] = a[2] + 0; o2[nh] = a[3] + 0; n1[nh] = a[4] + 0; n2[nh] = a[5] + 0
      next
    }
    /^# / || /^$/ { next }
    FILENAME == bf {
      parse($0); h = 0
      if (P_ok) h = hunk_of(P_name, P_line, "o")
      if (h) {
        if (!((h, P_rule) in nb)) { np++; ph[np] = h; pr[np] = P_rule }
        bk[h, P_rule, ++nb[h, P_rule]] = P_key
      } else M[P_key]++
      next
    }
    {
      parse($0); nc++
      c[nc] = $0; ck[nc] = P_key; cr[nc] = P_rule; ch[nc] = 0
      if (P_ok) ch[nc] = hunk_of(P_name, P_line, "n")
    }
    END {
      for (i = 1; i <= nc; i++) {
        h = ch[i]
        if (h && used[h, cr[i]] < nb[h, cr[i]]) { used[h, cr[i]]++; skip[i] = 1 }
      }
      for (p = 1; p <= np; p++)
        for (j = used[ph[p], pr[p]] + 1; j <= nb[ph[p], pr[p]]; j++) M[bk[ph[p], pr[p], j]]++
      for (i = 1; i <= nc; i++) {
        if (skip[i]) continue
        if (M[ck[i]] > 0) { M[ck[i]]--; continue }
        print c[i]
      }
    }
  ' "$WORK/hunks" "$bscan" - < "$cscan"
}

# --- sidecar location ---------------------------------------------------------
# Sets DOC_KEY SLUG BASE SIDECAR, or prints the reason and returns 1.
locate_sidecar() {
  local doc=$1 dir top docp gcd
  [ -f "$doc" ] || { echo "설계 문서가 없다"; return 1; }
  dir=$(cd "$(dirname "$doc")" && pwd -P)
  top=$(cd "$dir" && git rev-parse --show-toplevel 2>/dev/null) || { echo "설계 문서가 git 트리 밖이다"; return 1; }
  top=$(cd "$top" && pwd -P)
  docp="$dir/$(basename "$doc")"
  DOC_KEY=${docp#"$top"/}
  SLUG=$(printf '%s' "${DOC_KEY%.md}" | tr '/' '-')
  gcd=$(cd "$dir" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { echo "베이스를 풀 수 없다"; return 1; }
  BASE=$(dirname "$gcd")
  SIDECAR="$BASE/docs/visual/${SLUG}.md"
}

# sidecar_owner — the `owner-doc` of the sidecar's `cc-visual v1` header, or
# nothing when there is no such header. The machine header is line 2 under the
# human H1, or line 1 of a sidecar written without one; nothing below line 2 is
# read as the header.
sidecar_owner() {
  sed -n '1,2p' "$SIDECAR" | { grep -E '^<!-- cc-visual v1;' || true; } | sed -n '1p' \
    | sed -nE 's/^.*owner-doc=([^;]*);.*$/\1/p' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

screen_ids() {
  sed -nE 's/^### 화면 ([^[:space:]]+)[[:space:]]*$/\1/p' "$SIDECAR" | LC_ALL=C sort -u
}

# doc_calls_runtime [<sidecar> <slug>] — the document calls the shared canvas
# runtime: at least one screen file its sidecar names, in screen-id order,
# exists and holds `support.js` anywhere in its bytes, in any case. A screen
# file that does not exist is left out of the judgment (the approval's
# screen-file check already voids such an approval). Without arguments it reads
# the located SIDECAR and SLUG; `runtime-users` passes another sidecar with
# that sidecar's own slug, so the screen paths are built from it.
doc_calls_runtime() {
  local SIDECAR=${1:-$SIDECAR} SLUG=${2:-$SLUG} id fp
  for id in $(screen_ids); do
    fp="$BASE/docs/visual/${SLUG}.${id}.html"
    [ -f "$fp" ] || continue
    if LC_ALL=C grep -qiF 'support.js' "$fp"; then return 0; fi
  done
  return 1
}

# screen_calls_runtime <id> [<slug>] — that one screen file calls the runtime, by
# the byte check `doc_calls_runtime` uses. A screen file that does not exist
# does not call it.
screen_calls_runtime() {
  local fp="$BASE/docs/visual/${2:-$SLUG}.$1.html"
  [ -f "$fp" ] && LC_ALL=C grep -qiF 'support.js' "$fp"
}

# in_list <word> <newline list> — the word is one whole line of the list.
in_list() {
  case $'\n'"$2"$'\n' in *$'\n'"$1"$'\n'*) return 0 ;; esac
  return 1
}

# parse_screens <value> — a comma list of screen ids, blanks around each id
# dropped, one per line in C-locale order without repeats. An empty value or an
# id outside `[a-z0-9-]+` is a usage error, so a caller takes the output with
# `|| exit 2`.
parse_screens() {
  local rest=$1 id out=''
  case "$rest" in ''|*$'\n'*) usage ;; esac
  while :; do
    id=$(printf '%s' "${rest%%,*}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    printf '%s\n' "$id" | LC_ALL=C grep -qE '^[a-z0-9-]+$' || usage
    out="${out}${id}"$'\n'
    case "$rest" in *,*) rest=${rest#*,} ;; *) break ;; esac
  done
  printf '%s' "$out" | LC_ALL=C sort -u
}

# unknown_screen <newline list> — the first id of the list that is not one of
# the sidecar's screens, or nothing.
unknown_screen() {
  local known id
  known=$(screen_ids)
  for id in $1; do
    in_list "$id" "$known" || { printf '%s\n' "$id"; return 0; }
  done
}

# has_screen_approval / has_approval_line [<sidecar>] — the sidecar carries a
# `**화면 승인**` line / that or an older document-level `**구현 승인**` line.
has_screen_approval() {
  grep -qE '^\*\*화면 승인\*\*:' "${1:-$SIDECAR}"
}

has_approval_line() {
  grep -qE '^\*\*(구현|화면) 승인\*\*:' "${1:-$SIDECAR}"
}

# screen_field_lines <id> <name> — the `**<name>**:` lines of the screen's block,
# from `### 화면 <id>` up to the next `### ` heading. A line of the document
# level or of another block is not the screen's.
screen_field_lines() {
  SF_HEAD="### 화면 $1" SF_KEY="**$2**:" LC_ALL=C awk '
    /^### / { h = $0; sub(/[ \t\r]+$/, "", h); on = (h == ENVIRON["SF_HEAD"]); next }
    on && index($0, ENVIRON["SF_KEY"]) == 1 { print }
  ' "$SIDECAR"
}

bundle_screen_lines() {
  local id fp
  for id in $(screen_ids); do
    fp="$BASE/docs/visual/${SLUG}.${id}.html"
    if [ -f "$fp" ]; then
      printf '%s %s\n' "$id" "$(sha256_of "$fp")"
    else
      printf '%s %s\n' "$id" '(없음)'
    fi
  done
}

bundle_tokens_line() {
  local fp="$BASE/docs/visual-system/tokens.css"
  if [ -f "$fp" ]; then printf 'tokens %s\n' "$(sha256_of "$fp")"; else printf 'tokens (없음)\n'; fi
}

# runtime_now — the current `support.js` sha256, or `(없음)` when it does not
# exist.
runtime_now() {
  local fp="$BASE/docs/visual/support.js"
  if [ -f "$fp" ]; then sha256_of "$fp"; else printf '(없음)\n'; fi
}

# bundle_text — the input bundle: the screen lines, the runtime line and the
# tokens line. The runtime line carries a value only for a document that calls
# the runtime (`runtime <sha256>`, or `runtime (없음)` when `support.js` does
# not exist); a document that does not call it carries the fixed
# `runtime (부르지 않음)`, so replacing `support.js` leaves its bundle as it
# was.
bundle_text() {
  bundle_screen_lines
  if doc_calls_runtime; then
    printf 'runtime %s\n' "$(runtime_now)"
  else
    printf 'runtime (부르지 않음)\n'
  fi
  bundle_tokens_line
}

# screen_input_text <id> — the input of one screen, which its `**화면 승인**` line
# is bound to: the screen line, the runtime line and the tokens line. The
# runtime line carries a value only when this very screen calls the runtime, so
# another screen starting to call it, or a replaced runtime this screen does not
# call, leaves the input as it was.
screen_input_text() {
  local fp="$BASE/docs/visual/${SLUG}.$1.html"
  if [ -f "$fp" ]; then printf '%s %s\n' "$1" "$(sha256_of "$fp")"; else printf '%s (없음)\n' "$1"; fi
  if screen_calls_runtime "$1"; then
    printf 'runtime %s\n' "$(runtime_now)"
  else
    printf 'runtime (부르지 않음)\n'
  fi
  bundle_tokens_line
}

# legacy_bundle_matches <want> — an approval line written under the older
# bundle definition still matches. That definition put the runtime line in
# every document's bundle: the same screen and tokens lines with
# `runtime <candidate>` between them (`runtime (없음)` for the candidate
# `(없음)`). The line matches when that text hashes to <want> for some
# candidate. The candidates, in order: `(없음)`, the current
# `support.js` sha256, and each line of `<base>/docs/visual/support.history`
# that is 64 lowercase hex digits (any other line is skipped; a history file
# that is missing or unreadable adds no candidate, so a wrong reading can only
# leave the approval void).
legacy_bundle_matches() {
  local want=$1 rt hist cands lines cand scr tok
  rt="$BASE/docs/visual/support.js"
  hist="$BASE/docs/visual/support.history"
  cands='(없음)'
  if [ -f "$rt" ]; then cands="${cands}
$(sha256_of "$rt")"; fi
  if [ -f "$hist" ] && [ -r "$hist" ]; then
    lines=$(LC_ALL=C grep -E '^[0-9a-f]{64}$' "$hist" 2>/dev/null || true)
    [ -z "$lines" ] || cands="${cands}
${lines}"
  fi
  scr=$(bundle_screen_lines)
  tok=$(bundle_tokens_line)
  while IFS= read -r cand; do
    [ -n "$cand" ] || continue
    if [ "$(printf '%s\nruntime %s\n%s\n' "$scr" "$cand" "$tok" | sha256_stdin)" = "$want" ]; then
      return 0
    fi
  done <<EOF
$cands
EOF
  return 1
}

cmd_bundle() {
  local doc='' lines=0 screen='' why
  while [ $# -gt 0 ]; do
    case "$1" in
      --lines) lines=1; shift ;;
      --screen) [ $# -ge 2 ] && [ -n "$2" ] || usage; screen=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  if ! why=$(locate_sidecar "$doc"); then
    echo "입력 묶음 없음 — ${why}"; exit 1
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "입력 묶음 없음 — 사이드카 없음 (${SIDECAR})"; exit 1; }
  if [ -n "$screen" ]; then
    in_list "$screen" "$(screen_ids)" || { echo "입력 묶음 없음 — 사이드카에 없는 화면 (${screen})"; exit 1; }
    if [ "$lines" = 1 ]; then
      screen_input_text "$screen"
    else
      screen_input_text "$screen" | sha256_stdin
    fi
    return 0
  fi
  if [ "$lines" = 1 ]; then
    bundle_text
  else
    bundle_text | sha256_stdin
  fi
}

# cmd_approval <design doc> [--screens <id>,<id>…] — the approval verdict of the
# named screens, or of every screen of the sidecar.
cmd_approval() {
  local doc='' screens='' why
  while [ $# -gt 0 ]; do
    case "$1" in
      --screens) [ $# -ge 2 ] || usage; screens=$(parse_screens "$2") || exit 2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  if ! why=$(locate_sidecar "$doc"); then
    echo "승인 없음 — ${why}"; exit 1
  fi
  locate_sidecar "$doc" >/dev/null
  approval_verdict "$screens" || exit 1
}

# approval_files_there — the sidecar names a screen and every screen file it
# names exists; otherwise print the verdict and return 1.
approval_files_there() {
  local id
  [ -n "$(screen_ids)" ] || { echo "승인 무효 — 사이드카에 화면이 없다"; return 1; }
  for id in $(screen_ids); do
    [ -f "$BASE/docs/visual/${SLUG}.${id}.html" ] || { echo "승인 무효 — 화면 파일 없음 (${id})"; return 1; }
  done
}

# approval_verdict <newline list of screens, or empty for every screen> — the one
# place the approval is judged. Prints the verdict and returns 0 when it is
# valid, 1 otherwise. A sidecar with an older document-level `**구현 승인**` line
# is read by `old_approval_verdict`, as the approval of every screen whichever
# screens are asked; the two forms together are void. Otherwise each asked
# screen's own lines are read in C-locale order and the first screen that fails
# gives the verdict. Needs locate_sidecar.
approval_verdict() {
  local screens=$1 owner state id entries='' srcs='' src
  [ -f "$SIDECAR" ] || { echo "승인 없음 — 사이드카 없음 (${SIDECAR})"; return 1; }
  owner=$(sidecar_owner)
  [ "$owner" = "$DOC_KEY" ] || { echo "승인 없음 — 사이드카의 owner-doc 이 이 문서가 아니다"; return 1; }
  state=$(sed -nE 's/^\*\*상태\*\*:[[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p' "$SIDECAR" | head -n 1)
  [ "$state" = 발행됨 ] || { echo "승인 없음 — 상태가 발행됨이 아니다 (${state:-없음})"; return 1; }
  id=$(unknown_screen "$screens")
  [ -z "$id" ] || { echo "승인 무효 — 사이드카에 없는 화면 (${id})"; return 1; }
  if grep -qE '^\*\*구현 승인\*\*:' "$SIDECAR"; then
    if has_screen_approval; then
      echo "승인 무효 — 옛 구현 승인 줄과 화면 승인 줄이 함께 있다"; return 1
    fi
    old_approval_verdict || return 1
    return 0
  fi
  approval_files_there || return 1
  [ -n "$screens" ] || screens=$(screen_ids)
  for id in $screens; do
    screen_approval_verdict "$id" || return 1
    entries="${entries}${id} ${SCREEN_WANT}"$'\n'
    if [ -n "$SCREEN_SRC" ] && ! in_list "$SCREEN_SRC" "$srcs"; then
      srcs="${srcs}${SCREEN_SRC}"$'\n'
    fi
  done
  src=$(printf '%s' "$entries" | sha256_stdin)
  echo "승인 유효 ${src:0:12}"
  for src in $srcs; do echo "출처 사람 답 ${src}"; done
}

# old_approval_verdict — the checks of the document-level `**구현 승인**` line.
old_approval_verdict() {
  local n line want now src
  n=$({ grep -E '^\*\*구현 승인\*\*:' "$SIDECAR" || true; } | grep -c . || true)
  [ "$n" = 1 ] || { echo "승인 무효 — 구현 승인 줄이 ${n}개다"; return 1; }
  line=$(grep -E '^\*\*구현 승인\*\*:' "$SIDECAR")
  printf '%s\n' "$line" | grep -qE '^\*\*구현 승인\*\*: [^[:space:]]+ — 입력 묶음 [0-9a-f]{64} — 금지 목록 [0-9a-f]{64} — 기계 검사 수용 (없음|[a-z0-9-]+(, [a-z0-9-]+)*)( — 사람 답 [A-Za-z0-9._#-]+\.md)?[[:space:]]*$' \
    || { echo "승인 무효 — 구현 승인 줄의 형식이 틀렸다"; return 1; }
  want=$(printf '%s\n' "$line" | sed -E 's/^.* — 입력 묶음 ([0-9a-f]{64}) — .*$/\1/')
  src=$(printf '%s\n' "$line" | sed -nE 's/^.* — 사람 답 ([A-Za-z0-9._#-]+\.md)[[:space:]]*$/\1/p')
  approval_files_there || return 1
  now=$(bundle_text | sha256_stdin)
  if [ "$now" != "$want" ]; then
    # Only a document that does not call the runtime is measured again under
    # the older definition; a document that calls it is void once the runtime
    # changed.
    if doc_calls_runtime || ! legacy_bundle_matches "$want"; then
      echo "승인 무효 — 입력 묶음이 달라졌다 (줄 ${want:0:12}, 지금 ${now:0:12})"; return 1
    fi
  fi
  reflection_verdict || return 1
  echo "승인 유효 ${want:0:12}"
  [ -z "$src" ] || echo "출처 사람 답 ${src}"
}

# screen_approval_verdict <id> — the checks of one screen's `**화면 승인**` and
# `**화면 반영**` lines. Passing prints nothing, returns 0 and sets SCREEN_WANT
# (the line's screen input) and SCREEN_SRC (its tail's file name, or empty);
# otherwise the verdict is printed and 1 returned. The older runtime definition
# is never measured here: no screen line was written under it.
screen_approval_verdict() {
  local id=$1 lines n now
  SCREEN_WANT=''; SCREEN_SRC=''
  lines=$(screen_field_lines "$id" '화면 승인')
  [ -n "$lines" ] || { echo "승인 없음 — 화면 ${id} 의 화면 승인 줄 없음"; return 1; }
  n=$(printf '%s\n' "$lines" | grep -c .)
  [ "$n" = 1 ] || { echo "승인 무효 — 화면 ${id} 의 화면 승인 줄이 ${n}개다"; return 1; }
  printf '%s\n' "$lines" | grep -qE '^\*\*화면 승인\*\*: [^[:space:]]+ — 화면 입력 [0-9a-f]{64} — 금지 목록 [0-9a-f]{64} — 기계 검사 수용 (없음|[a-z0-9-]+(, [a-z0-9-]+)*)( — 사람 답 [A-Za-z0-9._#-]+\.md)?[[:space:]]*$' \
    || { echo "승인 무효 — 화면 ${id} 의 화면 승인 줄의 형식이 틀렸다"; return 1; }
  SCREEN_WANT=$(printf '%s\n' "$lines" | sed -E 's/^.* — 화면 입력 ([0-9a-f]{64}) — .*$/\1/')
  SCREEN_SRC=$(printf '%s\n' "$lines" | sed -nE 's/^.* — 사람 답 ([A-Za-z0-9._#-]+\.md)[[:space:]]*$/\1/p')
  now=$(screen_input_text "$id" | sha256_stdin)
  [ "$now" = "$SCREEN_WANT" ] \
    || { echo "승인 무효 — 입력 묶음이 달라졌다 (화면 ${id}, 줄 ${SCREEN_WANT:0:12}, 지금 ${now:0:12})"; return 1; }
  screen_reflection_verdict "$id"
}

# screen_reflection_verdict <id> — the screen's `**화면 반영**` line, read by the
# value rules of `reflection_body_verdict`. No line passes; a second line, or
# one that is not directly under the screen's `**화면 승인**` line, is malformed.
screen_reflection_verdict() {
  local id=$1 bad="승인 무효 — 화면 $1 의 화면 반영 줄 형식 오류" lines prev value
  lines=$(screen_field_lines "$id" '화면 반영')
  [ -n "$lines" ] || return 0
  [ "$(printf '%s\n' "$lines" | grep -c .)" = 1 ] || { echo "$bad"; return 1; }
  prev=$(SF_HEAD="### 화면 $id" LC_ALL=C awk '
    /^### / { h = $0; sub(/[ \t\r]+$/, "", h); on = (h == ENVIRON["SF_HEAD"]); p = ""; next }
    on && index($0, "**화면 반영**:") == 1 { print p; exit }
    { p = $0 }
  ' "$SIDECAR")
  case "$prev" in '**화면 승인**:'*) ;; *) echo "$bad"; return 1 ;; esac
  value=$(printf '%s\n' "$lines" | sed -e 's/^\*\*화면 반영\*\*: //' -e 's/[[:space:]]*$//')
  reflection_body_verdict "$value" " (화면 ${id})" "$bad"
}

# reflection_verdict — read the sidecar's older document-level `**문서 반영**`
# line once the checks of the `**구현 승인**` line have passed. No line, `불요` or
# `완료 — 문서 sha256 <hex>`
# returns 0 and prints nothing (the `완료` hash is not compared: a later
# re-convergence may edit the document again, as the input bundle does not hold
# the document either). `대기 — 어긋남 <n>건` prints
# `승인 보류 — 설계 문서 반영 대기`, `실패 — <사유>` prints
# `승인 보류 — 설계 문서 반영 실패 — <사유>`; two or more lines, a line that is
# not directly under the `**구현 승인**` line, or any other value prints
# `승인 무효 — 문서 반영 줄 형식 오류`; all three return 1. Each value may end in
# the tail ` — 사람 답 <file name>`, read from the line's last ` — 사람 답 `; its
# file name is checked for shape only, never against the approval line's tail.
reflection_verdict() {
  local n prev value
  n=$({ grep -E '^\*\*문서 반영\*\*:' "$SIDECAR" || true; } | grep -c . || true)
  [ "$n" != 0 ] || return 0
  [ "$n" = 1 ] || { echo "승인 무효 — 문서 반영 줄 형식 오류"; return 1; }
  prev=$(LC_ALL=C awk 'index($0, "**문서 반영**:") == 1 { print p; exit } { p = $0 }' "$SIDECAR")
  case "$prev" in '**구현 승인**:'*) ;; *) echo "승인 무효 — 문서 반영 줄 형식 오류"; return 1 ;; esac
  value=$(grep -E '^\*\*문서 반영\*\*:' "$SIDECAR" | sed -e 's/^\*\*문서 반영\*\*: //' -e 's/[[:space:]]*$//')
  reflection_body_verdict "$value" '' "승인 무효 — 문서 반영 줄 형식 오류"
}

# reflection_body_verdict <value> <suffix> <malformed verdict> — the four values
# and the tail of a reflection line, document-level and per-screen alike. The
# suffix ends the held verdicts, so their beginnings stay what consumers match.
reflection_body_verdict() {
  local value=$1 suffix=$2 bad=$3 body=$1 tail
  case "$value" in
    *' — 사람 답 '*)
      body=${value%' — 사람 답 '*}
      tail=${value##*' — 사람 답 '}
      printf '%s\n' "$tail" | grep -qE '^[A-Za-z0-9._#-]+\.md$' \
        || { echo "$bad"; return 1; }
      ;;
  esac
  case "$body" in *' — 사람 답 '*) echo "$bad"; return 1 ;; esac
  if [ "$body" = 불요 ] || printf '%s\n' "$body" | grep -qE '^완료 — 문서 sha256 [0-9a-f]{64}$'; then
    return 0
  fi
  if printf '%s\n' "$body" | grep -qE '^대기 — 어긋남 [0-9]+건$'; then
    echo "승인 보류 — 설계 문서 반영 대기${suffix}"; return 1
  fi
  case "$body" in
    '실패 — '?*) echo "승인 보류 — 설계 문서 반영 실패 — ${body#'실패 — '}${suffix}"; return 1 ;;
  esac
  echo "$bad"
  return 1
}

# screens_or_exit <subcommand> <design doc> — locate the sidecar for a subcommand
# that lists its screens: no sidecar, another document's, or none with a screen
# gives the reason on stderr and exit 1.
screens_or_exit() {
  local why
  if ! why=$(locate_sidecar "$2"); then
    echo "visual-check.sh $1: ${why}" >&2; exit 1
  fi
  locate_sidecar "$2" >/dev/null
  [ -f "$SIDECAR" ] || { echo "visual-check.sh $1: 사이드카 없음 (${SIDECAR})" >&2; exit 1; }
  [ "$(sidecar_owner)" = "$DOC_KEY" ] \
    || { echo "visual-check.sh $1: 사이드카의 owner-doc 이 이 문서가 아니다" >&2; exit 1; }
  [ -n "$(screen_ids)" ] || { echo "visual-check.sh $1: 사이드카에 화면이 없다" >&2; exit 1; }
}

# screen_state <id> — the screen's approval verdict as one word group.
screen_state() {
  case "$(approval_verdict "$1" || true)" in
    '승인 유효'*) echo '승인' ;;
    '승인 없음'*) echo '승인 없음' ;;
    '승인 보류 — 설계 문서 반영 대기'*) echo '반영 대기' ;;
    '승인 보류 — 설계 문서 반영 실패'*) echo '반영 실패' ;;
    *) echo '승인 무효' ;;
  esac
}

# cmd_screen_states <design doc> — one line `<id> <state>` per screen, in
# C-locale order.
cmd_screen_states() {
  [ $# -eq 1 ] || usage
  local id
  screens_or_exit screen-states "$1"
  for id in $(screen_ids); do
    printf '%s %s\n' "$id" "$(screen_state "$id")"
  done
}

# slice_screen_order <doc> — the screen ids the `**화면**:` fields of the
# `### 슬라이스` blocks of `## 구현 슬라이싱` name, each once in the order they
# first appear. A field reading `없음` names none. An id the sidecar does not
# hold is the reader's to drop.
slice_screen_order() {
  LC_ALL=C awk '
    /^ *(```|~~~)/ { fence = !fence; next }
    fence { next }
    /^## / { insl = ($0 ~ /^## 구현 슬라이싱[ \t]*$/); on = 0; next }
    /^### / { on = (insl && index($0, "### 슬라이스 ") == 1); next }
    on && index($0, "**화면**:") == 1 {
      v = substr($0, length("**화면**:") + 1)
      if (v ~ /^[ \t]*없음/) next
      gsub(/[^a-z0-9-]+/, " ", v)
      n = split(v, f, " ")
      for (i = 1; i <= n; i++) if (!(f[i] in seen)) { seen[f[i]] = 1; print f[i] }
    }
  ' "$1"
}

# cmd_next_batch <design doc> [--exclude <id>,<id>…] — the screens to ask about
# next: at most three whose state is `승인 없음` or `승인 무효` and that are not
# excluded, in the slicing order, then the rest in C-locale order. An empty
# --exclude excludes none, because the caller's list may be empty.
cmd_next_batch() {
  local doc='' excl='' known order id n=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --exclude)
        [ $# -ge 2 ] || usage
        excl=''
        [ -z "$2" ] || excl=$(parse_screens "$2") || exit 2
        shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  screens_or_exit next-batch "$doc"
  known=$(screen_ids)
  order=$( { slice_screen_order "$doc"; printf '%s\n' "$known"; } | awk '!seen[$0]++')
  for id in $order; do
    in_list "$id" "$known" || continue
    ! in_list "$id" "$excl" || continue
    case "$(screen_state "$id")" in '승인 없음'|'승인 무효') ;; *) continue ;; esac
    printf '%s\n' "$id"
    n=$((n + 1))
    [ "$n" -lt 3 ] || break
  done
}

# norm_lines — the line-end normalization the binding digest uses: CR and
# trailing blanks removed, repeated blank lines collapsed to one, leading and
# trailing blank lines dropped.
norm_lines() {
  tr -d '\r' \
    | sed 's/[[:space:]]*$//' \
    | awk '{ if ($0 == "") { blank = 1; next } if (blank && seen) print ""; blank = 0; seen = 1; print }'
}

# drift_block — the body of the sidecar's first `### 설계 문서 어긋남` block:
# from the line after that heading up to the next `### ` heading, or the end of
# the file. Prints nothing and returns 1 when there is no such heading.
drift_block() {
  LC_ALL=C awk '
    on && /^### / { exit }
    on { print; next }
    /^### 설계 문서 어긋남[[:space:]]*$/ { on = 1; found = 1 }
    END { exit found ? 0 : 1 }
  ' "$SIDECAR"
}

# doc_heading_count <doc> / doc_section <doc> — headings are lines of one or
# more `#` and a space outside code fences, their title the rest of the line
# without trailing blanks, compared with $DRIFT_TITLE byte for byte. The
# section runs from the line after the heading to the next heading of the same
# or a higher level, fenced lines and lower headings' bodies included.
doc_heading_count() {
  LC_ALL=C awk '
    BEGIN { t = ENVIRON["DRIFT_TITLE"] }
    /^ *(```|~~~)/ { fence = !fence; next }
    fence { next }
    match($0, /^#+ /) { h = substr($0, RLENGTH + 1); sub(/[ \t]+$/, "", h); if (h == t) n++ }
    END { print n + 0 }
  ' "$1"
}

doc_section() {
  LC_ALL=C awk '
    BEGIN { t = ENVIRON["DRIFT_TITLE"] }
    /^ *(```|~~~)/ { fence = !fence; if (on) print; next }
    fence { if (on) print; next }
    match($0, /^#+ /) {
      lv = RLENGTH - 1
      if (on && lv <= onlv) exit
      h = substr($0, RLENGTH + 1); sub(/[ \t]+$/, "", h)
      if (!on && h == t) { on = 1; onlv = lv; next }
    }
    on { print }
  ' "$1"
}

# drift_line_screen <line> — the screen id a `- <id> · …` block line starts with,
# or nothing.
drift_line_screen() {
  case "$1" in '- '*' · '*) ;; *) return 0 ;; esac
  local id=${1#- }
  printf '%s\n' "${id%%' · '*}"
}

# drift_line_stands <doc> <line> — the line's section title is a heading of the
# document exactly once and its document text, unless `(없음)`, is inside that
# section verbatim.
drift_line_stands() {
  local doc=$1 rest after title t2 text
  rest=${2#- }
  case "$rest" in *' · '*) ;; *) return 1 ;; esac
  after=${rest#*' · '}
  case "$after" in *' · 「'*) ;; *) return 1 ;; esac
  title=${after%%' · 「'*}
  t2=${after#*' · 「'}
  case "$t2" in *'」 → '*) ;; *) return 1 ;; esac
  text=${t2%%'」 → '*}
  [ -n "$title" ] && [ "$(DRIFT_TITLE=$title doc_heading_count "$doc")" = 1 ] || return 1
  [ "$text" != '(없음)' ] || return 0
  DRIFT_TITLE=$title doc_section "$doc" | LC_ALL=C grep -qF -e "$text"
}

# cmd_drift <design doc> [--screens <id>,<id>…] — the count and digest of the
# sidecar's `### 설계 문서 어긋남` block, after checking that every line's
# document side is really in the document. With --screens, those screens' lines
# themselves, checked the same way, and no other line.
cmd_drift() {
  local doc='' screens='' why body n=0 bad='' l id sha out=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --screens) [ $# -ge 2 ] || usage; screens=$(parse_screens "$2") || exit 2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  [ -f "$doc" ] || { echo "visual-check.sh drift: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "어긋남 블록 없음 — ${why}"; exit 1
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "어긋남 블록 없음 — 사이드카 없음 (${SIDECAR})"; exit 1; }
  body=$(drift_block) || { echo "어긋남 블록 없음 — 사이드카에 ### 설계 문서 어긋남 이 없다"; exit 1; }
  id=$(unknown_screen "$screens")
  [ -z "$id" ] || { echo "어긋남 줄 없음 — 사이드카에 없는 화면 (${id})"; exit 1; }
  body=$(printf '%s\n' "$body" | norm_lines)
  if [ -n "$body" ]; then sha=$(printf '%s\n' "$body" | sha256_stdin); else sha=$(printf '' | sha256_stdin); fi
  if [ "$body" != 없음 ]; then
    while IFS= read -r l; do
      case "$l" in '- '*) ;; *) continue ;; esac
      if [ -n "$screens" ]; then
        id=$(drift_line_screen "$l")
        [ -n "$id" ] && in_list "$id" "$screens" || continue
        out="${out}${l}"$'\n'
      fi
      n=$((n + 1))
      drift_line_stands "$doc" "$l" || bad="${bad}${l}"$'\n'
    done <<EOF
$body
EOF
  fi
  if [ -n "$bad" ]; then
    printf '%s' "$bad"
    exit 2
  fi
  if [ -n "$screens" ]; then
    printf '%s' "$out"
    return 0
  fi
  echo "어긋남 ${n}건 · sha256 ${sha}"
}

# cmd_approval_migrate <design doc> — turn the older document-level approval
# into the per-screen lines, in one write. The older lines are the
# `**구현 승인**`, `**문서 반영**` and `**어긋남 예외**` lines above the first
# `### ` heading; an `**어긋남 예외**` line inside a screen block is the
# per-screen one and stays. A valid approval, or one that only waits for its
# reflection, is carried to every screen block, under the block's last field
# line: the same time, ban list, accepted rules and tail with the screen input
# measured now, a waiting reflection with that screen's own drift line count,
# and the block-wide exception numbers as numbers within the screen. Any other
# older approval holds nothing to carry, so its lines are only deleted.
cmd_approval_migrate() {
  [ $# -eq 1 ] || usage
  local doc=$1 why me='visual-check.sh approval-migrate' verdict line head rest refl='' rbody='' rtail=''
  local exc='' hasexc=0 wait=-1 body l id k n sum=0 nums lines_total=0 screens count=0 msg mode
  [ -f "$doc" ] || { echo "$me: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "$me: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "$me: 사이드카 없음 (${SIDECAR})" >&2; exit 2; }
  [ "$(sidecar_owner)" = "$DOC_KEY" ] \
    || { echo "$me: 사이드카의 owner-doc 이 이 문서가 아니다" >&2; exit 2; }
  line=$(doc_level_lines '구현 승인')
  [ -n "$line" ] || { echo '옮길 것 없음'; return 0; }
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  MIGRATE_TMP=''
  trap 'rm -rf "$WORK"; [ -z "$MIGRATE_TMP" ] || rm -f "$MIGRATE_TMP"' EXIT
  : > "$WORK/insert"
  verdict=$(approval_verdict '' || true)
  case "$verdict" in
    '승인 유효'*|'승인 보류'*) mode=옮김 ;;
    *) mode=지움; msg='지움 — 무효한 옛 승인' ;;
  esac
  if [ "$mode" = 옮김 ]; then
    screens=$(screen_ids)
    line=$(printf '%s\n' "$line" | sed 's/[[:space:]]*$//')
    head=${line%%' — 입력 묶음 '*}
    head=${head#'**구현 승인**: '}
    rest=${line#*' — 입력 묶음 '}
    rest=${rest#*' — '}
    refl=$(doc_level_lines '문서 반영' | sed -e 's/^\*\*문서 반영\*\*: //' -e 's/[[:space:]]*$//')
    rbody=$refl
    case "$refl" in *' — 사람 답 '*) rbody=${refl%' — 사람 답 '*}; rtail=" — 사람 답 ${refl##*' — 사람 답 '}" ;; esac
    case "$rbody" in '대기 — 어긋남 '*) wait=${rbody#'대기 — 어긋남 '}; wait=$((10#${wait%건})) ;; esac
    exc=$(doc_level_lines '어긋남 예외')
    if [ -n "$exc" ]; then
      hasexc=1
      printf '%s\n' "$exc" | sed 's/[[:space:]]*$//' > "$WORK/exc"
      if [ "$(grep -c . "$WORK/exc")" != 1 ] \
        || ! grep -qE '^\*\*어긋남 예외\*\*: (없음|줄 [1-9][0-9]*(, 줄 [1-9][0-9]*)*)$' "$WORK/exc"; then
        echo "$me: 어긋남 예외 줄의 형식이 틀렸다" >&2; exit 2
      fi
      exc=$(grep -oE '[0-9]+' "$WORK/exc" || true)
    fi
    # The block's lines as `<block number> <number within the screen> <id>`.
    body=$(drift_block || true)
    body=$(printf '%s\n' "$body" | norm_lines)
    while IFS= read -r l; do
      case "$l" in '- '*) ;; *) continue ;; esac
      lines_total=$((lines_total + 1))
      id=$(drift_line_screen "$l")
      if [ -n "$id" ] && in_list "$id" "$screens"; then printf '%s\n' "$id"; else printf -- '-\n'; fi
    done > "$WORK/owners" <<EOF
$body
EOF
    awk '{ print NR, ++c[$0], $0 }' "$WORK/owners" > "$WORK/numbers"
    for k in $exc; do
      if ! awk -v k="$k" '$1 == k && $3 != "-" { f = 1 } END { exit !f }' "$WORK/numbers"; then
        echo "$me: 어긋남 예외의 줄 ${k} 이 어긋남 블록에 없다" >&2; exit 2
      fi
    done
    for id in $screens; do
      count=$((count + 1))
      n=$(awk -v id="$id" '$3 == id { n++ } END { print n + 0 }' "$WORK/numbers")
      sum=$((sum + n))
      {
        printf '%s\t**화면 승인**: %s — 화면 입력 %s — %s\n' "$id" "$head" "$(screen_input_text "$id" | sha256_stdin)" "$rest"
        if [ "$wait" -ge 0 ]; then
          if [ "$n" -gt 0 ]; then
            printf '%s\t**화면 반영**: 대기 — 어긋남 %s건%s\n' "$id" "$n" "$rtail"
          else
            printf '%s\t**화면 반영**: 불요%s\n' "$id" "$rtail"
          fi
        elif [ -n "$refl" ]; then
          printf '%s\t**화면 반영**: %s\n' "$id" "$refl"
        fi
        if [ "$hasexc" = 1 ] && [ "$n" -gt 0 ]; then
          nums=$(while read -r k l rest_id; do
            [ "$rest_id" = "$id" ] && in_list "$k" "$exc" && printf '줄 %s\n' "$l" || true
          done < "$WORK/numbers")
          nums=$(printf '%s\n' "$nums" | paste -sd ',' - | sed 's/,/, /g')
          printf '%s\t**어긋남 예외**: %s\n' "$id" "${nums:-없음}"
        fi
      } >> "$WORK/insert"
    done
    if [ "$wait" -ge 0 ] && [ "$wait" != "$sum" ]; then
      echo "$me: 문서 반영의 어긋남 건수가 화면별 줄 수의 합과 다르다 (줄 ${wait}, 합 ${sum})" >&2; exit 2
    fi
    msg="옮김 ${count}화면"
  fi
  # The copy keeps the sidecar's mode; its content is then written whole.
  MIGRATE_TMP=$(mktemp "$(dirname "$SIDECAR")/.${SLUG}.XXXXXX" 2>/dev/null) \
    || { echo "$me: 임시 파일을 만들 수 없다: $(dirname "$SIDECAR")" >&2; exit 2; }
  if ! cp -p "$SIDECAR" "$MIGRATE_TMP" 2>/dev/null \
    || ! migrated_sidecar "$WORK/insert" > "$MIGRATE_TMP" 2>/dev/null; then
    echo "$me: 사이드카를 쓸 수 없다: $MIGRATE_TMP" >&2; exit 2
  fi
  mv -f "$MIGRATE_TMP" "$SIDECAR" 2>/dev/null \
    || { echo "$me: 사이드카를 바꿀 수 없다: $SIDECAR" >&2; exit 2; }
  MIGRATE_TMP=''
  echo "$msg"
}

# doc_level_lines <name> — the `**<name>**:` lines above the first `### ` heading.
doc_level_lines() {
  SF_KEY="**$1**:" LC_ALL=C awk '
    /^### / { exit }
    index($0, ENVIRON["SF_KEY"]) == 1 { print }
  ' "$SIDECAR"
}

# migrated_sidecar <insert file> — the sidecar without the three older lines
# above its first `### ` heading, and with the insert file's `<id><TAB><line>`
# lines under the last `**…**:` field line of that screen's first block (under
# the heading when the block has no field line).
migrated_sidecar() {
  INSERT=$1 LC_ALL=C awk '
    BEGIN {
      while ((getline l < ENVIRON["INSERT"]) > 0) {
        p = index(l, "\t"); id = substr(l, 1, p - 1)
        ins[id] = ins[id] substr(l, p + 1) "\n"
      }
    }
    NR == FNR {
      if ($0 ~ /^### /) {
        cur = ""
        if ($0 ~ /^### 화면 /) {
          cur = $0; sub(/^### 화면 /, "", cur); sub(/[ \t\r]+$/, "", cur)
          if (cur in last) cur = ""; else last[cur] = FNR
        }
      } else if (cur != "" && $0 ~ /^\*\*[^*]+\*\*:/) last[cur] = FNR
      next
    }
    FNR == 1 { for (id in last) at[last[id]] = id }
    /^### / { below = 1 }
    !below && (index($0, "**구현 승인**:") == 1 || index($0, "**문서 반영**:") == 1 || index($0, "**어긋남 예외**:") == 1) { next }
    { print }
    (FNR in at) { printf "%s", ins[at[FNR]] }
  ' "$SIDECAR" "$SIDECAR"
}

# binding_text <design doc> — the document the binding digest hashes: the
# driver's `binding_digest` filter (the grade and note lines inside
# `## 구현 시 검증 항목`, then CR, trailing blanks, repeated and leading blank
# lines) with the `## 시각 정합 기준` section dropped whole besides.
binding_text() {
  awk '
    /^## / {
      insec = ($0 ~ /^## 구현 시 검증 항목[[:space:]]*$/) ? 1 : 0
      invis = ($0 ~ /^## 시각 정합 기준[[:space:]]*$/) ? 1 : 0
    }
    invis { next }
    insec && /^(- )?(\*\*검증 등급\*\*|검증 등급): / { next }
    insec && /^(- )?(\*\*구현 시 검증 기록\*\*|구현 시 검증 기록): / { next }
    { print }
  ' "$1" | norm_lines
}

cmd_binding() {
  [ $# -eq 1 ] || usage
  [ -f "$1" ] || { echo "visual-check.sh binding: 설계 문서가 없다: $1" >&2; exit 2; }
  binding_text "$1" | sha256_stdin
}

# copy_path — the binding copy `pin` keeps beside the sidecar:
# `<base>/docs/visual/binding/<slug>.txt`. Needs locate_sidecar.
copy_path() {
  printf '%s\n' "$BASE/docs/visual/binding/${SLUG}.txt"
}

# cmd_pin <design doc> — write the binding text to the copy and print its
# sha256, which is the binding digest. The text goes straight into a mktemp
# file inside the copy's directory, never through a command substitution (that
# would drop the final newline and the copy would no longer be the digest's
# input), and the file is renamed onto the copy. A missing document, an
# unresolved base or slug, and a directory or write failure exit 2 with no
# digest printed.
cmd_pin() {
  [ $# -eq 1 ] || usage
  local doc=$1 why dir tmp sha
  [ -f "$doc" ] || { echo "visual-check.sh pin: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "visual-check.sh pin: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  dir="$BASE/docs/visual/binding"
  mkdir -p "$dir" 2>/dev/null || { echo "visual-check.sh pin: 사본 디렉터리를 만들 수 없다: $dir" >&2; exit 2; }
  tmp=$(mktemp "$dir/.${SLUG}.XXXXXX" 2>/dev/null) || { echo "visual-check.sh pin: 사본 임시 파일을 만들 수 없다: $dir" >&2; exit 2; }
  if ! binding_text "$doc" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"; echo "visual-check.sh pin: 사본을 쓸 수 없다: $tmp" >&2; exit 2
  fi
  sha=$(sha256_of "$tmp")
  if ! mv -f "$tmp" "$dir/${SLUG}.txt" 2>/dev/null; then
    rm -f "$tmp"; echo "visual-check.sh pin: 사본을 바꿀 수 없다: $dir/${SLUG}.txt" >&2; exit 2
  fi
  echo "$sha"
}

# drift_screen_texts — the screen side of every line of the sidecar's
# `### 설계 문서 어긋남` block, one per output line: the text inside
# `→ 「…」`, split at the line's first ` · 「` and first `」 → ` as `drift`
# splits it. A `→ (삭제)` line and an empty text give nothing.
drift_screen_texts() {
  local body l t2 s
  body=$(drift_block) || return 0
  while IFS= read -r l; do
    case "$l" in '- '*) ;; *) continue ;; esac
    case "$l" in *' · 「'*'」 → '*) ;; *) continue ;; esac
    t2=${l#*' · 「'}
    s=${t2#*'」 → '}
    s=$(printf '%s' "$s" | sed 's/[[:space:]]*$//')
    case "$s" in
      '「'*'」') s=${s#'「'}; s=${s%'」'} ;;
      *) continue ;;
    esac
    [ -z "$s" ] || printf '%s\n' "$s"
  done <<EOF
$body
EOF
}

# transcript_verdict <design doc> — compare the binding copy with the
# document's binding text now, blank lines left out of both. The first output
# line is the verdict:
#   비교 기준 없음 — <사유>   no copy, or a copy whose sha256 is not the
#                             sidecar's binding digest
#   같음                      the same lines
#   옮겨 적기 <n>             the copy's lines are an order-keeping subsequence
#                             of the lines now, and each of the n lines added
#                             holds at least one screen text of the drift block
#                             verbatim
#   다른 편집 <a> <d>         anything else; the lines that follow are the
#                             multiset difference, `+ <line>` for the a lines
#                             only now and `- <line>` for the d lines only in
#                             the copy, each side cut at 20 lines with
#                             `… 외 <n>줄`
# The subsequence is matched greedily from the front: whichever matching is
# chosen, the lines added are the multiset difference, so greedy is enough.
# Needs locate_sidecar and $WORK.
transcript_verdict() {
  local doc=$1 copy want csha
  copy=$(copy_path)
  [ -f "$copy" ] || { echo "비교 기준 없음 — 구속 문면 사본 없음 (${copy})"; return 0; }
  want=$(sidecar_field '설계 문서 구속 다이제스트')
  csha=$(sha256_of "$copy")
  [ "$csha" = "$want" ] \
    || { echo "비교 기준 없음 — 사본 sha256 이 사이드카 다이제스트와 다르다 (사본 ${csha:0:12}, 사이드카 ${want:0:12})"; return 0; }
  binding_text "$doc" > "$WORK/binding.now"
  drift_screen_texts > "$WORK/binding.screens"
  LC_ALL=C awk -v cf="$copy" -v sf="$WORK/binding.screens" '
    BEGIN {
      while ((getline l < cf) > 0) if (l != "") c[++nc] = l
      while ((getline l < sf) > 0) if (l != "") s[++ns] = l
    }
    $0 != "" { m[++nm] = $0 }
    END {
      i = 1; na = 0
      for (j = 1; j <= nm; j++) {
        if (i <= nc && m[j] == c[i]) { i++; continue }
        add[++na] = m[j]
      }
      ok = (i > nc)
      for (k = 1; ok && k <= na; k++) {
        hit = 0
        for (q = 1; q <= ns; q++) if (index(add[k], s[q]) > 0) { hit = 1; break }
        if (!hit) ok = 0
      }
      if (ok) {
        if (na == 0) print "같음"; else print "옮겨 적기 " na
        exit
      }
      for (k = 1; k <= nc; k++) cnt[c[k]]++
      np = 0
      for (j = 1; j <= nm; j++) { if (cnt[m[j]] > 0) cnt[m[j]]--; else plus[++np] = m[j] }
      nd = 0
      for (k = 1; k <= nc; k++) if (cnt[c[k]] > 0) { cnt[c[k]]--; minus[++nd] = c[k] }
      print "다른 편집 " np " " nd
      for (k = 1; k <= np && k <= 20; k++) print "+ " plus[k]
      if (np > 20) print "… 외 " (np - 20) "줄"
      for (k = 1; k <= nd && k <= 20; k++) print "- " minus[k]
      if (nd > 20) print "… 외 " (nd - 20) "줄"
    }
  ' "$WORK/binding.now"
}

# cmd_since_approval <design doc> — one line for the kickoff and re-kickoff
# notices: whether the document moved since the sidecar's implementation
# approval, and what the next visual stage does about it. Exits 0.
cmd_since_approval() {
  [ $# -eq 1 ] || usage
  local doc=$1 why want now verdict head
  [ -f "$doc" ] || { echo "visual-check.sh since-approval: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "해당 없음 — ${why}"; exit 0
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "해당 없음 — 사이드카 없음 (${SIDECAR})"; exit 0; }
  has_approval_line || { echo "해당 없음 — 구현 승인 줄 없음"; exit 0; }
  want=$(sidecar_field '설계 문서 구속 다이제스트')
  now=$(binding_text "$doc" | sha256_stdin)
  if [ "$want" = "$now" ]; then
    echo "승인 뒤 문서 변경 없음"; exit 0
  fi
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  verdict=$(transcript_verdict "$doc")
  head=${verdict%%$'\n'*}
  case "$head" in
    같음) echo "승인 뒤 문서 바뀜 — 승인 화면 문면만 옮김 0줄, 다음 시각 단계가 다이제스트를 다시 고정합니다" ;;
    '옮겨 적기 '*) echo "승인 뒤 문서 바뀜 — 승인 화면 문면만 옮김 ${head#'옮겨 적기 '}줄, 다음 시각 단계가 다이제스트를 다시 고정합니다" ;;
    '다른 편집 '*)
      set -- ${head#'다른 편집 '}
      echo "승인 뒤 문서 바뀜 — 다른 편집 있음 (+${1}줄 -${2}줄), 다음 시각 단계가 재사용과 다시 생성을 묻고 다시 생성을 고르면 승인한 화면을 잃습니다" ;;
    *) echo "승인 뒤 문서 바뀜 — 비교 기준 없음, 다음 시각 단계가 재사용과 다시 생성을 묻고 다시 생성을 고르면 승인한 화면을 잃습니다" ;;
  esac
}

# sidecar_field <name> — the value of the first `**<name>**:` line of the
# sidecar's document-level fields (above the first `### ` block).
sidecar_field() {
  awk -v k="**$1**:" '
    /^### / { exit }
    index($0, k) == 1 { v = substr($0, length(k) + 1); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); print v; exit }
  ' "$SIDECAR"
}

# system_norm_sha <system.md> — the sha256 of the file with every line that
# starts with `**아티팩트**: ` replaced by `**아티팩트**: (미발행)`, every line
# that starts with `**확인**: `, `**계정 캔버스**: `, `**특징**: ` or
# `**의도 표현**: ` removed, and every other byte kept. An account canvas line
# records which account's canvas was last brought to the current tokens, so
# writing or updating one never moves the digest a sidecar pins. The product
# feature and the intended looks change no token, so writing one leaves the
# screens of every other document on the same design system reusable. Lines are
# joined by the count of lines written, not the input line number, so a
# removed line leaves the same bytes as a file that never had it. The final
# newline is reproduced only when the file has one, so BSD and GNU hosts hash
# the same bytes; awk runs under the C locale so the Hangul prefixes are
# compared byte for byte.
system_norm_sha() {
  local nl=1
  [ -z "$(tail -c 1 "$1")" ] || nl=0
  LC_ALL=C awk -v nl="$nl" '
    index($0, "**확인**: ") == 1 { next }
    index($0, "**계정 캔버스**: ") == 1 { next }
    index($0, "**특징**: ") == 1 { next }
    index($0, "**의도 표현**: ") == 1 { next }
    index($0, "**아티팩트**: ") == 1 { $0 = "**아티팩트**: (미발행)" }
    { if (w > 0) printf "\n"; printf "%s", $0; w++ }
    END { if (w > 0 && nl) printf "\n" }
  ' "$1" | sha256_stdin
}

# confirm_state <system.md> — the confirmation state of the design system:
# `확인 없음` when the file is absent or carries no confirmation line,
# `확인 대기 — 문서 <key>` for one waiting line, `사람 승인 — 문서 <key>` for one
# approval line whose `tokens.css sha256` equals the sha256 of the
# `tokens.css` beside the file, `확인 대기 — 문서 <key>` for an approval line
# whose hash differs (or whose `tokens.css` is gone): the approval was given
# to other tokens, so it does not stand. `확인 형식 오류` for two or more
# confirmation lines or one that fits neither form. A confirmation line is
# any line whose key is `**확인**:`, a bullet or leading space before it or
# no space after the colon included, so a variant spelling surfaces as
# `확인 형식 오류` instead of passing as `확인 없음`. Every consumer reads
# `확인 형식 오류` as `확인 대기`.
confirm_state() {
  local lines n key want tf now
  [ -f "$1" ] || { echo '확인 없음'; return 0; }
  lines=$(LC_ALL=C grep -E '^[[:space:]]*(-[[:space:]]+)?\*\*확인\*\*:' "$1" || true)
  n=$(printf '%s' "$lines" | grep -c . || true)
  [ "$n" != 0 ] || { echo '확인 없음'; return 0; }
  [ "$n" = 1 ] || { echo '확인 형식 오류'; return 0; }
  if printf '%s\n' "$lines" | grep -qE '^\*\*확인\*\*: 대기 — 문서 [^[:space:]]+ — 런 [^[:space:]]+[[:space:]]*$'; then
    key=$(printf '%s\n' "$lines" | sed -E 's/^\*\*확인\*\*: 대기 — 문서 ([^[:space:]]+) — 런 .*$/\1/')
    echo "확인 대기 — 문서 ${key}"
  elif printf '%s\n' "$lines" | grep -qE '^\*\*확인\*\*: 사람 승인 — 문서 [^[:space:]]+ — tokens\.css sha256 [0-9a-f]{64} — 사람 답 [A-Za-z0-9._#-]+\.md — 런 [^[:space:]]+ — [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z[[:space:]]*$'; then
    key=$(printf '%s\n' "$lines" | sed -E 's/^\*\*확인\*\*: 사람 승인 — 문서 ([^[:space:]]+) — tokens\.css sha256 .*$/\1/')
    want=$(printf '%s\n' "$lines" | sed -E 's/^.* — tokens\.css sha256 ([0-9a-f]{64}) — .*$/\1/')
    tf="$(dirname "$1")/tokens.css"
    now=''
    [ ! -f "$tf" ] || now=$(sha256_of "$tf")
    if [ -n "$now" ] && [ "$now" = "$want" ]; then
      echo "사람 승인 — 문서 ${key}"
    else
      echo "확인 대기 — 문서 ${key}"
    fi
  else
    echo '확인 형식 오류'
  fi
}

# confirm_waiting <state> — succeed when the state stops screen work: a
# waiting line whatever document it names, or a malformed one.
confirm_waiting() {
  case "$1" in
    '확인 대기 — 문서 '*|'확인 형식 오류') return 0 ;;
  esac
  return 1
}

# system_tokens_line <system.md> — the value of its first
# `**tokens.css sha256**:` line, or nothing when there is none.
system_tokens_line() {
  sed -nE 's/^\*\*tokens\.css sha256\*\*:[[:space:]]*([^[:space:]]*)[[:space:]]*$/\1/p' "$1" | head -n 1
}

# system_tokens_match — succeed when the `**tokens.css sha256**` line of the
# base's system.md equals the sha256 of the base's tokens.css. A missing line
# or file is a mismatch. Sets TOK_LINE and TOK_FILE (`(없음)` when absent).
system_tokens_match() {
  local tf="$BASE/docs/visual-system/tokens.css"
  TOK_LINE=$(system_tokens_line "$BASE/docs/visual-system/system.md")
  [ -n "$TOK_LINE" ] || TOK_LINE='(없음)'
  if [ -f "$tf" ]; then TOK_FILE=$(sha256_of "$tf"); else TOK_FILE='(없음)'; fi
  [ "$TOK_LINE" != '(없음)' ] && [ "$TOK_FILE" != '(없음)' ] && [ "$TOK_LINE" = "$TOK_FILE" ]
}

# sidecar_form — the screen form the sidecar's `**화면 형식**` field gives:
# `DC` when exactly one line above the first `### ` block starts with the bytes
# `**화면 형식**:` and its value, with surrounding whitespace removed, is
# exactly `DC`; `일반` otherwise (no such line, two or more, another value).
# The scope and the trimming are `sidecar_field`'s; an indented or quoted line
# is not a field line and is neither counted nor read.
sidecar_form() {
  awk -v k="**화면 형식**:" '
    /^### / { exit }
    index($0, k) == 1 { n++; v = substr($0, length(k) + 1); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v) }
    END { print (n == 1 && v == "DC") ? "DC" : "일반" }
  ' "$SIDECAR"
}

# screen_has_dc_tag <screen file> <stream dir> — succeed when the screen's
# comment-stripped markup stream holds an `x-dc` opening tag, in any case,
# whose name ends at `>`, whitespace, `/` or the line end. Text inside an HTML
# comment or a script, and another tag name such as `<x-dcfoo`, is no such tag.
# Returns 2 when the screen cannot be parsed.
screen_has_dc_tag() {
  rm -rf "$2"; mkdir "$2"
  font_view "$1" - "$2/view" /dev/null
  split_streams "$FONT_VIEW" "$2" "$1" || return 2
  LC_ALL=C grep -qiE -e '<x-dc([[:space:]]|/|>)' -e '<x-dc$' "$2/markup"
}

# form_verdict — the `system --form` line for the located sidecar: the field's
# form, except that `일반` over a screen file holding an `x-dc` opening tag is
# `형식 어긋남 <that file>` (exit 1). Screen files that do not exist are left
# out, as the bundle's runtime line leaves them out.
form_verdict() {
  local form id fp rc
  [ -f "$SIDECAR" ] || { echo '사이드카 없음'; exit 1; }
  form=$(sidecar_form)
  if [ "$form" = 일반 ]; then
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
    trap 'rm -rf "$WORK"' EXIT
    for id in $(screen_ids); do
      fp="$BASE/docs/visual/${SLUG}.${id}.html"
      [ -f "$fp" ] || continue
      rc=0; screen_has_dc_tag "$fp" "$WORK/s" || rc=$?
      [ "$rc" != 2 ] || exit 2
      [ "$rc" != 0 ] || { echo "형식 어긋남 ${fp}"; exit 1; }
    done
  fi
  echo "$form"
}

# system_owner_verdict — the `system --owner` line for the located sidecar:
# whether the base's design system belongs to this document. Succeeds only when
# it does.
system_owner_verdict() {
  local sys="$BASE/docs/visual-system/system.md" want norm full owner
  [ -f "$sys" ] || { echo "이 문서의 디자인 시스템 아님 — system.md 없음"; return 1; }
  # A person's approval line that names this document makes the design system
  # this document's whatever its sidecar says; the tokens line is still
  # compared. A waiting line has no branch of its own and takes the sidecar
  # judgment below. The generation stage reaches this call over a waiting line
  # only on a resumed turn that chose to make screens on the unconfirmed
  # palette; the halt an exit 1 gives it there carries that earlier answer
  # forward, so the next turn does not ask the first question again.
  if [ "$(confirm_state "$sys")" = "사람 승인 — 문서 ${DOC_KEY}" ]; then
    system_tokens_match \
      || { echo "이 문서의 디자인 시스템 아님 — tokens.css sha256 줄이 실제 tokens.css 와 다르다"; return 1; }
    echo "이 문서의 디자인 시스템 — 사람 확인"
    return 0
  fi
  [ -f "$SIDECAR" ] || { echo "이 문서의 디자인 시스템 아님 — 사이드카 없음"; return 1; }
  owner=$(sidecar_owner)
  [ -n "$owner" ] || { echo "이 문서의 디자인 시스템 아님 — 사이드카 머리가 cc-visual v1 이 아니다"; return 1; }
  [ "$owner" = "$DOC_KEY" ] || { echo "이 문서의 디자인 시스템 아님 — 사이드카의 owner-doc 이 이 문서가 아니다"; return 1; }
  want=$(sidecar_field '디자인 시스템 sha256')
  norm=$(system_norm_sha "$sys")
  full=$(sha256_of "$sys")
  [ "$want" = "$norm" ] || [ "$want" = "$full" ] \
    || { echo "이 문서의 디자인 시스템 아님 — 디자인 시스템 다이제스트가 다르다"; return 1; }
  system_tokens_match \
    || { echo "이 문서의 디자인 시스템 아님 — tokens.css sha256 줄이 실제 tokens.css 와 다르다"; return 1; }
  echo "이 문서의 디자인 시스템"
}

cmd_system() {
  local doc='' owner_mode=0 form_mode=0 why sys
  while [ $# -gt 0 ]; do
    case "$1" in
      --owner) owner_mode=1; shift ;;
      --form) form_mode=1; shift ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  [ "$owner_mode" = 0 ] || [ "$form_mode" = 0 ] || usage
  [ -f "$doc" ] || { echo "visual-check.sh system: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "visual-check.sh system: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  if [ "$form_mode" = 1 ]; then form_verdict; return 0; fi
  if [ "$owner_mode" = 1 ]; then
    system_owner_verdict || exit 1
    return 0
  fi
  sys="$BASE/docs/visual-system/system.md"
  if [ -f "$sys" ]; then system_norm_sha "$sys"; else echo '(없음)'; fi
}

cmd_confirm() {
  [ $# -eq 1 ] || usage
  local why
  [ -f "$1" ] || { echo "visual-check.sh confirm: 설계 문서가 없다: $1" >&2; exit 2; }
  if ! why=$(locate_sidecar "$1"); then
    echo "visual-check.sh confirm: ${why}" >&2; exit 2
  fi
  locate_sidecar "$1" >/dev/null
  confirm_state "$BASE/docs/visual-system/system.md"
}

cmd_system_users() {
  local doc='' also='' why sys norm='' full='' f owner want state appr any=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --also) [ $# -ge 2 ] || usage; also=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  [ -z "$also" ] || printf '%s' "$also" | grep -qE '^[0-9a-f]{64}$' \
    || { echo "visual-check.sh system-users: --also 값이 64자리 16진수가 아니다: $also" >&2; exit 2; }
  [ -f "$doc" ] || { echo "visual-check.sh system-users: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "visual-check.sh system-users: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  sys="$BASE/docs/visual-system/system.md"
  if [ -f "$sys" ]; then norm=$(system_norm_sha "$sys"); full=$(sha256_of "$sys"); fi
  for f in "$BASE"/docs/visual/*.md; do
    [ -f "$f" ] || continue
    SIDECAR=$f
    owner=$(sidecar_owner)
    [ -n "$owner" ] && [ "$owner" != "$DOC_KEY" ] || continue
    want=$(sidecar_field '디자인 시스템 sha256')
    [ -n "$want" ] || continue
    { [ -n "$norm" ] && { [ "$want" = "$norm" ] || [ "$want" = "$full" ]; }; } \
      || { [ -n "$also" ] && [ "$want" = "$also" ]; } || continue
    state=$(sed -nE 's/^\*\*상태\*\*:[[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p' "$f" | head -n 1)
    if has_approval_line "$f"; then appr='구현 승인 있음'; else appr='구현 승인 없음'; fi
    printf '%s — 상태 %s — %s\n' "$owner" "${state:-없음}" "$appr"
    any=1
  done
  [ "$any" = 1 ] || echo '없음'
}

# grant_runs_waiting <document key> — the runs that lean on the document: every
# `## 인가 <run-id>` block of every `<base>/docs/pipeline-grant/*.md` whose
# `cc-pipeline-grant v1` header carries an `owner-doc=` byte-equal to the key,
# kept when `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/<run-id>/done`
# does not exist. Prints them joined with `, ` in C-locale order without
# repeats, or `없음`.
grant_runs_waiting() {
  local key=$1 g owner ids='' id state_home out=''
  state_home=${XDG_STATE_HOME:-$HOME/.local/state}
  for g in "$BASE"/docs/pipeline-grant/*.md; do
    [ -f "$g" ] || continue
    owner=$(sed -n '1,2p' "$g" | { grep -E '^<!-- cc-pipeline-grant v1;' || true; } | sed -n '1p' \
      | sed -nE 's/^.*owner-doc=([^;]*);.*$/\1/p')
    [ -n "$owner" ] && [ "$owner" = "$key" ] || continue
    ids="${ids}$(sed -nE 's/^## 인가 ([^[:space:]]+)[[:space:]]*$/\1/p' "$g")
"
  done
  for id in $(printf '%s' "$ids" | LC_ALL=C sort -u); do
    [ -e "$state_home/cc-cmds/run/$id/done" ] && continue
    out="${out:+${out}, }${id}"
  done
  printf '%s\n' "${out:-없음}"
}

# cmd_runtime_users — the documents a runtime replacement would void, and the
# runs that lean on each. Every other `cc-visual v1` sidecar under the same
# `docs/visual/` whose document calls the runtime (`doc_calls_runtime`, with the
# screen paths built from that sidecar's own slug) gives one line
# `<document key> — <first line of its approval verdict> — 기대는 런 <runs>`
# under the head line `런타임 사용 문서 <n>`. The verdict is taken from a
# separate `approval` process on `<base>/<document key>`, whatever its exit
# code, because `cmd_approval` exits and reads the located globals. A document
# approved screen by screen is asked only about its screens that call the
# runtime and stand approved or held: asked whole, one unapproved screen would
# hide the approvals the replacement voids. Without such a screen the whole
# document is asked. A reader
# splits a line at its first ` — ` (the key) and its last ` — 기대는 런 ` (the
# verdict), so a selected key holding ` — ` or `,` makes the list unknown:
# exit 1. No sidecar for this document prints `런타임 사용 문서 없음 — <사유>`
# and exits 1.
cmd_runtime_users() {
  [ $# -eq 1 ] || usage
  local doc=$1 why f owner keys='' key slug verdict n=0 body='' asked
  if ! why=$(locate_sidecar "$doc"); then
    echo "런타임 사용 문서 없음 — ${why}"; exit 1
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "런타임 사용 문서 없음 — 사이드카 없음 (${SIDECAR})"; exit 1; }
  for f in "$BASE"/docs/visual/*.md; do
    [ -f "$f" ] || continue
    owner=$(SIDECAR=$f sidecar_owner)
    [ -n "$owner" ] && [ "$owner" != "$DOC_KEY" ] || continue
    slug=$(printf '%s' "${owner%.md}" | tr '/' '-')
    doc_calls_runtime "$f" "$slug" || continue
    keys="${keys}${owner}
"
  done
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    case "$key" in
      *' — '*|*,*) echo "런타임 사용 문서 판독 불가 — 문서 키가 구분자를 담는다 (${key})"; exit 1 ;;
    esac
    slug=$(printf '%s' "${key%.md}" | tr '/' '-')
    f="$BASE/docs/visual/${slug}.md"
    asked=''
    if [ -f "$f" ] && has_screen_approval "$f" && ! grep -qE '^\*\*구현 승인\*\*:' "$f"; then
      asked=$(bash "${BASH_SOURCE[0]}" screen-states "$BASE/$key" 2>/dev/null \
        | while read -r id state; do
            case "$state" in (승인|'반영 대기'|'반영 실패') ;; (*) continue ;; esac
            if screen_calls_runtime "$id" "$slug"; then printf '%s\n' "$id"; fi
          done | paste -sd ',' - || true)
    fi
    if [ -n "$asked" ]; then
      verdict=$(bash "${BASH_SOURCE[0]}" approval "$BASE/$key" --screens "$asked" 2>/dev/null | sed -n '1p' || true)
    else
      verdict=$(bash "${BASH_SOURCE[0]}" approval "$BASE/$key" 2>/dev/null | sed -n '1p' || true)
    fi
    body="${body}${key} — ${verdict} — 기대는 런 $(grant_runs_waiting "$key")
"
    n=$((n + 1))
  done <<EOF
$(printf '%s' "$keys" | LC_ALL=C sort -u)
EOF
  echo "런타임 사용 문서 ${n}"
  printf '%s' "$body"
}

# record_detail <halt record> — the record's `**관측 상세**` field: the value on
# its own line and every line after it up to the next `**<name>**:` line.
record_detail() {
  awk '
    index($0, "**관측 상세**:") == 1 { inb = 1; print substr($0, length("**관측 상세**:") + 1); next }
    inb && /^\*\*[^*]+\*\*:/ { inb = 0 }
    inb { print }
  ' "$1"
}

# detail_hex <detail text> <key> — the 64 lowercase hex digits right after the
# first `<key>=` in the text, or nothing. The value's shape finds it, so the
# separator between pieces does not matter.
detail_hex() {
  printf '%s\n' "$1" | { LC_ALL=C grep -oE "$2=[0-9a-f]{64}" || true; } | sed -n '1p' | sed "s/^$2=//"
}

# cmd_runtime_repin <design doc> --scan <file> [--record <halt record>] — the
# two pieces a `시각-판정` record carries, or, with --record, whether an approval
# answer whose only difference is the runtime may go on without asking again.
# The screen bundle piece is the sha256 of the `bundle --lines` text without
# its `runtime ` line, so replacing the runtime leaves it as it was; the scan
# piece is `scan_sha` of the --scan file. With --record, the record's
# screen bundle piece, scan piece and `설계 문서 어긋남=<n>건 · sha256 <hex>`
# piece must equal the values measured now, and the `runtime-users` list built
# the way `런타임 무효 대상=` is built must be `없음`; the first that fails is
# printed as `다시 묻기 — <reason>`. Writes nothing.
cmd_runtime_repin() {
  local doc='' scan='' rec='' why screens scansha detail want out rc line key verdict keys=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --scan) [ $# -ge 2 ] || usage; scan=$2; shift 2 ;;
      --record) [ $# -ge 2 ] || usage; rec=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] && [ -n "$scan" ] || usage
  [ -f "$doc" ] || { echo "visual-check.sh runtime-repin: 설계 문서가 없다: $doc" >&2; exit 2; }
  [ -f "$scan" ] || { echo "visual-check.sh runtime-repin: scan 파일이 없다: $scan" >&2; exit 2; }
  if [ -n "$rec" ] && [ ! -f "$rec" ]; then
    echo "visual-check.sh runtime-repin: 기록 파일이 없다: $rec" >&2; exit 2
  fi
  if ! why=$(locate_sidecar "$doc"); then
    echo "visual-check.sh runtime-repin: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "visual-check.sh runtime-repin: 사이드카 없음 (${SIDECAR})" >&2; exit 2; }
  screens=$(screen_bundle_sha)
  scansha=$(scan_sha "$scan")
  if [ -z "$rec" ]; then
    echo "화면 묶음 sha256=${screens}"
    echo "기계 검사 sha256=${scansha}"
    return 0
  fi
  detail=$(record_detail "$rec")
  # 1 — the screens and tokens the person saw.
  want=$(detail_hex "$detail" '화면 묶음 sha256')
  [ -n "$want" ] || { echo "다시 묻기 — 기록에 화면 묶음 조각 없음"; exit 1; }
  [ "$want" = "$screens" ] || { echo "다시 묻기 — 화면이 다르다"; exit 1; }
  # 2 — the machine check result the person saw.
  want=$(detail_hex "$detail" '기계 검사 sha256')
  [ -n "$want" ] || { echo "다시 묻기 — 기록에 기계 검사 조각 없음"; exit 1; }
  [ "$want" = "$scansha" ] || { echo "다시 묻기 — 기계 검사 결과가 다르다"; exit 1; }
  # 3 — the design document drift list the person saw.
  rc=0
  out=$(bash "${BASH_SOURCE[0]}" drift "$doc" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    echo "다시 묻기 — 어긋남 목록이 다르다 — $(printf '%s\n' "$out" | sed -n '1p')"; exit 1
  fi
  want=$(printf '%s\n' "$detail" | { LC_ALL=C grep -oE '설계 문서 어긋남=[0-9]+건 · sha256 [0-9a-f]{64}' || true; } | sed -n '1p' | sed 's/^설계 문서 어긋남=//')
  [ -n "$want" ] && [ "어긋남 ${want}" = "$out" ] || { echo "다시 묻기 — 어긋남 목록이 다르다"; exit 1; }
  # 4 — no document's approval is voided by replacing the runtime now.
  rc=0
  out=$(bash "${BASH_SOURCE[0]}" runtime-users "$doc" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    echo "다시 묻기 — 런타임 무효 대상 판독 불가 — $(printf '%s\n' "$out" | sed -n '1p')"; exit 1
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    key=${line%%' — '*}
    verdict=${line#*' — '}
    verdict=${verdict%' — 기대는 런 '*}
    case "$verdict" in
      '승인 유효'*|'승인 보류'*) keys="${keys}${key}
" ;;
    esac
  done <<EOF
$(printf '%s\n' "$out" | sed '1d')
EOF
  if [ -n "$keys" ]; then
    echo "다시 묻기 — 런타임 무효 대상 $(printf '%s' "$keys" | LC_ALL=C sort | paste -sd ',' - | sed 's/,/, /g')"; exit 1
  fi
  echo "재고정 가능 — 런타임만 다르다"
}

# cmd_approval_rescan <screen>... --bans <file> --record <halt record>
# [--lifts <system.md>] [--tokens <tokens.css>] [--form DC|일반] — whether an approval answer
# still stands after the ban list may have changed under it. The ban list is
# read once, into a copy in this call's own temporary directory; its sha256
# and the `scan` run both come from that copy, so the two cannot disagree. The
# `scan` output header never names the ban list, so a run on the copy is
# byte-equal to a run on the host path. The verdict is the first that holds:
# the record carries no `기계 검사 sha256=` piece; the scan holds a finding of a
# rule the approval never takes (`external-ref`, `token-block`, `font-block`,
# `token-undefined`, `dc-skeleton`); the scan output's `scan_sha` differs from the piece; else the
# result is the one the person answered. Prints the verdict, then
# `금지 목록 sha256=<hex>`, then `기계 검사 sha256=<hex>`, then the scan output
# byte for byte. Exit 0 approvable, 1 ask again, 2 not runnable (no standard
# output). Writes nothing outside its temporary directory.
cmd_approval_rescan() {
  local bans='' rec='' f rc detail want bansha scansha blocked
  local -a fl=() extra=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --bans) [ $# -ge 2 ] || usage; bans=$2; shift 2 ;;
      --record) [ $# -ge 2 ] || usage; rec=$2; shift 2 ;;
      --lifts|--tokens|--form) [ $# -ge 2 ] || usage; extra+=("$1" "$2"); shift 2 ;;
      --*) usage ;;
      *) fl+=("$1"); shift ;;
    esac
  done
  [ "${#fl[@]}" -gt 0 ] && [ -n "$bans" ] && [ -n "$rec" ] || usage
  for f in "${fl[@]}"; do
    [ -f "$f" ] || { echo "visual-check.sh approval-rescan: 화면 파일이 없다: $f" >&2; exit 2; }
  done
  [ -f "$bans" ] || { echo "visual-check.sh approval-rescan: 금지 목록 파일이 없다: $bans" >&2; exit 2; }
  [ -f "$rec" ] || { echo "visual-check.sh approval-rescan: 기록 파일이 없다: $rec" >&2; exit 2; }

  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  cp "$bans" "$WORK/bans" || { echo "visual-check.sh approval-rescan: 금지 목록을 복사하지 못했다: $bans" >&2; exit 2; }
  bansha=$(sha256_of "$WORK/bans")
  rc=0
  bash "${BASH_SOURCE[0]}" scan "${fl[@]}" --bans "$WORK/bans" ${extra[@]+"${extra[@]}"} \
    > "$WORK/scan" 2> "$WORK/scan.err" || rc=$?
  if [ "$rc" != 0 ] && [ "$rc" != 1 ]; then
    echo "visual-check.sh approval-rescan: scan 실패 — $(sed -n '1p' "$WORK/scan.err")" >&2; exit 2
  fi
  scansha=$(scan_sha "$WORK/scan")

  detail=$(record_detail "$rec")
  want=$(detail_hex "$detail" '기계 검사 sha256')
  blocked=$(awk '
    /^# / || $0 == "" { next }
    $1 == "external-ref" || $1 == "token-block" || $1 == "font-block" || $1 == "token-undefined" || $1 == "dc-skeleton" {
      if (!seen[$1]++) out = out (out == "" ? "" : ", ") $1
    }
    END { printf "%s", out }
  ' "$WORK/scan")
  rc=0
  if [ -z "$want" ]; then
    echo "다시 묻기 — 기록에 기계 검사 조각 없음"; rc=1
  elif [ -n "$blocked" ]; then
    echo "다시 묻기 — 승인이 받지 않는 발견 ${blocked}"; rc=1
  elif [ "$want" != "$scansha" ]; then
    echo "다시 묻기 — 기계 검사 결과가 다르다"; rc=1
  else
    echo "승인 가능 — 기계 검사 결과가 기록과 같다"
  fi
  echo "금지 목록 sha256=${bansha}"
  echo "기계 검사 sha256=${scansha}"
  cat "$WORK/scan"
  exit "$rc"
}

# halt_step_has_prefix <halt record> <prefix> — the record's first `**스텝**`
# value is the prefix, or starts with `<prefix> — `. The driver's function of
# the same name reads the same field the same way.
halt_step_has_prefix() {
  local step
  [ -f "$1" ] || return 1
  step=$(sed -n 's/^\*\*스텝\*\*: //p' "$1" 2>/dev/null | sed -n 1p | sed 's/[[:space:]]*$//')
  [ "$step" = "$2" ] && return 0
  case "$step" in "$2 — "*) return 0 ;; esac
  return 1
}

# run_answer_rows <ledger> <run id> — this run's `중단 답` rows, scoped as the
# driver's `run_section_rows` scopes them: the block under `## 실행 <run id>`
# when the ledger carries such headings, the whole file when it carries none
# and is named `<run id>.md`, and nothing otherwise.
run_answer_rows() {
  local scope
  [ -f "$1" ] || return 0
  if grep -qE '^## 실행 ' "$1" 2>/dev/null; then
    scope=블록
  elif [ "$(basename "$1")" = "$2.md" ]; then
    scope=파일
  else
    return 0
  fi
  awk -v h="## 실행 $2" -v scope="$scope" '
    BEGIN { whole = (scope == "파일"); inblk = whole }
    !whole && $0 == h { inblk = 1; next }
    !whole && substr($0, 1, 3) == "## " { inblk = 0 }
    inblk && index($0, "- `중단 답`") == 1 { print }
  ' "$1"
}

# row_field <row> <key> — the last `<key>=` value of a ledger row.
row_field() {
  printf '%s' "$1" | tr '|' '\n' | sed -n "s/^ *$2=//p" | sed 's/[[:space:]]*$//' | tail -1
}

# person_answer <rows file> <halt record> — the option of the last row that
# answers the record (its `중단 기록` names the same file) and was given by a
# person; nothing when there is none. The driver's
# `visual_publish_person_answer` reads the same rows the same way.
person_answer() {
  local row f by opt=''
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    f=$(row_field "$row" '중단 기록')
    [ "${f##*/}" = "${2##*/}" ] || continue
    by=$(row_field "$row" '답한 주체')
    [ "$by" = 사람 ] || continue
    opt=$(row_field "$row" '선택지')
  done < "$1"
  printf '%s' "$opt"
}

# latest_record <halt dir> <prefix> — the `S2P#<n>.md` record under the halt
# directory whose step has the prefix and whose attempt number is largest.
latest_record() {
  local f b n best='' bestn=-1
  [ -d "$1" ] || return 0
  for f in "$1"/S2P#*.md; do
    [ -f "$f" ] || continue
    b=${f##*/}; n=${b#S2P#}; n=${n%.md}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    halt_step_has_prefix "$f" "$2" || continue
    if [ "$((10#$n))" -gt "$bestn" ]; then bestn=$((10#$n)); best=$f; fi
  done
  printf '%s' "$best"
}

# cmd_run_state <design doc> --run-dir <dir> --ledger <file> --manifest <file>
# — the design system phase state of one run, on seven fixed lines:
#   S2P 있음|없음
#   디자인-시스템-판정 기록 <file name>|없음
#   디자인-시스템-판정 사람 답 <option>|없음
#   시각-판정 기록 <file name>|없음
#   시각-판정 사람 답 <option>|없음
#   수정 횟수 <n>
#   확인 <the line `confirm` prints>
# `S2P` is the plan's step whose `skill` is `visual-publish`, read from the
# fenced JSON block under `## 실행 계획`. The two records are the latest of
# each site in the run's `halt/`, and an answer is a person's last `중단 답`
# row for that record. The revision count is the number of `S2P` records whose
# person's last answer is `수정 요청` (a `디자인-시스템-판정` record) or
# `디자인 시스템 다시 열기` (a `시각-판정` record), less those a
# `디자인-시스템-판정` record names with `입력 없음=<file name>`. The run id is
# the run directory's base name. Exits 0; 2 on a usage error or an unreadable
# document, like `confirm`.
cmd_run_state() {
  local doc='' rdir='' ledger='' manifest='' why rid halt rows s2p ds dsa vv vva f a n=0 skip
  while [ $# -gt 0 ]; do
    case "$1" in
      --run-dir) [ $# -ge 2 ] || usage; rdir=$2; shift 2 ;;
      --ledger) [ $# -ge 2 ] || usage; ledger=$2; shift 2 ;;
      --manifest) [ $# -ge 2 ] || usage; manifest=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] && [ -n "$rdir" ] && [ -n "$ledger" ] && [ -n "$manifest" ] || usage
  [ -f "$doc" ] || { echo "visual-check.sh run-state: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "visual-check.sh run-state: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  rid=$(basename "$rdir")
  halt="$rdir/halt"
  s2p=없음
  if [ -f "$manifest" ] && command -v jq >/dev/null 2>&1; then
    if [ "$(awk '
          $0 == "## 실행 계획" { inb=1; next }
          inb && /^## / { exit }
          inb && !fence && /^```json/ { fence=1; next }
          inb && fence && /^```/ { exit }
          inb && fence { print }
        ' "$manifest" \
        | jq -r '[.steps[]? | select(type == "object" and .skill == "visual-publish")] | length' 2>/dev/null \
        || true)" = 1 ]; then
      s2p=있음
    fi
  fi
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  rows="$WORK/rows"
  run_answer_rows "$ledger" "$rid" > "$rows"
  ds=$(latest_record "$halt" '디자인-시스템-판정')
  vv=$(latest_record "$halt" '시각-판정')
  dsa=''; vva=''
  [ -z "$ds" ] || dsa=$(person_answer "$rows" "$ds")
  [ -z "$vv" ] || vva=$(person_answer "$rows" "$vv")
  : > "$WORK/skip"
  for f in "$halt"/S2P#*.md; do
    [ -f "$f" ] || continue
    halt_step_has_prefix "$f" '디자인-시스템-판정' || continue
    { grep -oE '입력 없음=[A-Za-z0-9._#-]+\.md' "$f" || true; } | sed 's/^입력 없음=//' >> "$WORK/skip"
  done
  for f in "$halt"/S2P#*.md; do
    [ -f "$f" ] || continue
    skip=0
    grep -qxF -- "${f##*/}" "$WORK/skip" && skip=1
    [ "$skip" = 0 ] || continue
    a=$(person_answer "$rows" "$f")
    if halt_step_has_prefix "$f" '디자인-시스템-판정'; then
      [ "$a" != '수정 요청' ] || n=$((n + 1))
    elif halt_step_has_prefix "$f" '시각-판정'; then
      [ "$a" != '디자인 시스템 다시 열기' ] || n=$((n + 1))
    fi
  done
  [ -z "$ds" ] || ds=${ds##*/}
  [ -z "$vv" ] || vv=${vv##*/}
  echo "S2P ${s2p}"
  echo "디자인-시스템-판정 기록 ${ds:-없음}"
  echo "디자인-시스템-판정 사람 답 ${dsa:-없음}"
  echo "시각-판정 기록 ${vv:-없음}"
  echo "시각-판정 사람 답 ${vva:-없음}"
  echo "수정 횟수 ${n}"
  echo "확인 $(confirm_state "$BASE/docs/visual-system/system.md")"
}

# --- direction candidates -----------------------------------------------------
#
# The candidate record `<base>/docs/visual-direction/<slug>.md` holds the
# directions a person compares before any screen is made. Its grammar is §7 of
# `skills/visual/references/sidecar.md`, and the functions below are its only
# parser.

# file_is <path> <hex> — succeed when the file exists and has that sha256.
file_is() {
  [ -f "$1" ] && [ "$(sha256_of "$1")" = "$2" ]
}

# direction_owner <record> — the `owner-doc` of a `cc-visual-direction v1`
# header in the first two lines, or nothing.
direction_owner() {
  { head -n 2 "$1" | grep -E '^<!-- cc-visual-direction v1;' || true; } \
    | sed -nE 's/^.*[; ]owner-doc=([^;]*);.*$/\1/p' | head -n 1
}

# direction_blocks <record> — one line per `### 후보 <id>` block in file order,
# its columns separated by the byte 037: id, 구성, 밀도, 위계, 색 성격, 바탕,
# 화면 sha256, tokens.css sha256, tokens.md sha256. A missing field is empty.
direction_blocks() {
  LC_ALL=C awk '
    function trim(v) { sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); return v }
    function flush(  i) {
      if (!on) return
      printf "%s", id
      for (i = 1; i <= n; i++) printf "\037%s", V[i]
      printf "\n"
    }
    BEGIN { n = split("구성|밀도|위계|색 성격|바탕|화면 sha256|tokens.css sha256|tokens.md sha256", K, "|"); H = "### 후보 " }
    /^### / {
      flush(); on = 0
      for (i = 1; i <= n; i++) V[i] = ""
      if (index($0, H) == 1) { on = 1; id = trim(substr($0, length(H) + 1)) }
      next
    }
    on {
      for (i = 1; i <= n; i++) {
        k = "**" K[i] "**:"
        if (V[i] == "" && index($0, k) == 1) V[i] = trim(substr($0, length(k) + 1))
      }
    }
    END { flush() }
  ' "$1"
}

# direction_axis_fault <blocks file> <입력 디자인 시스템> — the first reason the
# direction texts break the grammar, or nothing: a candidate id that is not
# `<round>-<letter>` or stands twice, an empty axis, or, among the first three
# candidates of one round (`A`, `B`, `C`), two equal 구성 values or two
# candidates whose text differs in fewer than two axes. The axes are 구성, 밀도,
# 위계 and 색 성격; the current (largest) round leaves 색 성격 out when the
# record's design system is `기존`.
direction_axis_fault() {
  LC_ALL=C awk -F '\037' -v ds="$2" '
    function fail(m) { if (!bad) print m; bad = 1; exit }
    BEGIN { split("구성|밀도|위계|색 성격", A, "|") }
    {
      if ($1 !~ /^[1-9][0-9]*-[A-Z]$/) fail("후보 id 가 <회차>-<글자> 꼴이 아니다: " $1)
      if ($1 in seen) fail("후보 id 가 두 번 나온다: " $1)
      seen[$1] = 1
      for (i = 1; i <= 4; i++) if ($(i + 1) == "") fail("후보 " $1 " 의 방향 설명 축이 비었다: " A[i])
      split($1, p, "-")
      if (p[1] + 0 > max) max = p[1] + 0
      for (i = 1; i <= 4; i++) V[$1, i] = $(i + 1)
    }
    END {
      if (bad) exit
      split("A|B|C", L, "|")
      for (r = 1; r <= max; r++)
        for (x = 1; x <= 2; x++)
          for (y = x + 1; y <= 3; y++) {
            a = r "-" L[x]; b = r "-" L[y]
            if (!(a in seen) || !(b in seen)) continue
            if (V[a, 1] == V[b, 1]) fail("후보 " a " 와 " b " 의 구성이 같다")
            last = (r == max && ds == "기존") ? 3 : 4
            d = 0
            for (i = 1; i <= last; i++) if (V[a, i] != V[b, i]) d++
            if (d < 2) fail("후보 " a " 와 " b " 가 두 축 이상에서 다르지 않다")
          }
    }
  ' "$1"
}

# direction_files_stand <id> <화면 sha256> <tokens.css sha256> <tokens.md sha256>
# — succeed when the candidate's screen, and each token file the record gives a
# hash, exist and match. `없음` means the candidate has no such token file.
direction_files_stand() {
  local p="$BASE/docs/visual-direction/${SLUG}.$1"
  file_is "$p.html" "$2" || return 1
  [ "$3" = 없음 ] || file_is "$p.tokens.css" "$3" || return 1
  [ "$4" = 없음 ] || file_is "$p.tokens.md" "$4"
}

# direction_load <record> — read the record into DIR_STATE (`후보 상태` value),
# DIR_RUN, DIR_ROUND, DIR_DS, SEL_ID, SEL_SHA, SEL_CSS, SEL_MD, SEL_ANSWER and
# SEL_RUN, and its blocks into $WORK/cands. A record that does not stand sets
# DIR_STATE to `형식 오류 — <reason>` and leaves every other value `없음`. A
# record at `만드는 중` whose `**대표 화면**` is `(미정)` has opened a round and
# written none of its candidates: its round is the one after the largest block
# id, and the design system value it carries is not the blocks' own.
direction_load() {
  local rec=$1 owner state fault sels n id c1 c2 c3 c4 base sha css md opened=0 axis_ds
  local re='^\*\*선택\*\*: 후보 ([1-9][0-9]*-[A-Z]) — 화면 sha256 ([0-9a-f]{64}) — tokens\.css sha256 ([0-9a-f]{64}|없음) — 사람 답 ([A-Za-z0-9._#-]+\.md|대화형) — 런 ([^[:space:]]+) — [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z[[:space:]]*$'
  DIR_STATE=없음; DIR_RUN=없음; DIR_ROUND=없음; DIR_DS=없음
  SEL_ID=없음; SEL_SHA=없음; SEL_CSS=없음; SEL_MD=없음; SEL_ANSWER=없음; SEL_RUN=없음
  : > "$WORK/cands"
  [ -f "$rec" ] || return 0
  owner=$(direction_owner "$rec")
  [ -n "$owner" ] || { DIR_STATE='형식 오류 — 머리가 cc-visual-direction v1 이 아니다'; return 0; }
  [ "$owner" = "$DOC_KEY" ] || { DIR_STATE='형식 오류 — owner-doc 이 이 문서가 아니다'; return 0; }
  state=$(SIDECAR="$rec" sidecar_field '상태')
  case "$state" in
    '만드는 중'|대기|선택됨) ;;
    *) DIR_STATE="형식 오류 — 상태 값이 아니다: ${state:-(없음)}"; return 0 ;;
  esac
  DIR_DS=$(SIDECAR="$rec" sidecar_field '입력 디자인 시스템')
  axis_ds=$DIR_DS
  if [ "$state" = '만드는 중' ] && [ "$(SIDECAR="$rec" sidecar_field '대표 화면')" = '(미정)' ]; then
    opened=1; axis_ds=''
  fi
  direction_blocks "$rec" > "$WORK/blocks"
  fault=$(direction_axis_fault "$WORK/blocks" "$axis_ds")
  [ -z "$fault" ] || { DIR_STATE="형식 오류 — ${fault}"; DIR_DS=없음; return 0; }
  sels=$(LC_ALL=C grep -E '^\*\*선택\*\*:' "$rec" || true)
  n=$(printf '%s' "$sels" | grep -c . || true)
  if [ "$state" != 선택됨 ]; then
    [ "$n" = 0 ] || { DIR_STATE='형식 오류 — 선택됨이 아닌데 선택 줄이 있다'; DIR_DS=없음; return 0; }
  else
    [ "$n" = 1 ] || { DIR_STATE='형식 오류 — 선택됨인데 선택 줄이 하나가 아니다'; DIR_DS=없음; return 0; }
    printf '%s\n' "$sels" | grep -qE "$re" \
      || { DIR_STATE='형식 오류 — 선택 줄의 꼴이 틀리다'; DIR_DS=없음; return 0; }
    fault='선택한 후보의 블록이 없다'
    while IFS=$'\037' read -r id c1 c2 c3 c4 base sha css md; do
      [ "$id" = "$(printf '%s\n' "$sels" | sed -E "s/$re/\\1/")" ] || continue
      fault='선택한 후보의 파일이 없거나 sha256 이 다르다'
      [ "$sha" = "$(printf '%s\n' "$sels" | sed -E "s/$re/\\2/")" ] || break
      [ "$css" = "$(printf '%s\n' "$sels" | sed -E "s/$re/\\3/")" ] || break
      direction_files_stand "$id" "$sha" "$css" "$md" || break
      fault=''
      SEL_ID=$id; SEL_SHA=$sha; SEL_CSS=$css; SEL_MD=$md
      break
    done < "$WORK/blocks"
    [ -z "$fault" ] || { DIR_STATE="형식 오류 — ${fault}"; DIR_DS=없음; return 0; }
    SEL_ANSWER=$(printf '%s\n' "$sels" | sed -E "s/$re/\\4/")
    SEL_RUN=$(printf '%s\n' "$sels" | sed -E "s/$re/\\5/")
  fi
  DIR_STATE=$state
  DIR_RUN=$(SIDECAR="$rec" sidecar_field '런')
  cp "$WORK/blocks" "$WORK/cands"
  DIR_ROUND=$(awk -F- -v o="$opened" '$1 + 0 > m { m = $1 + 0 } END { m += o; print m ? m : "없음" }' "$WORK/cands")
}

# direction_shown — the candidates of the current round a person can be shown,
# joined by `, `: those whose files stand, less the base of a standing
# candidate taken from the canvas (`받아 옴 — 후보 <id>`).
direction_shown() {
  local id c1 c2 c3 c4 base sha css md
  : > "$WORK/stand"; : > "$WORK/replaced"
  while IFS=$'\037' read -r id c1 c2 c3 c4 base sha css md; do
    [ "${id%%-*}" = "$DIR_ROUND" ] || continue
    direction_files_stand "$id" "$sha" "$css" "$md" || continue
    echo "$id" >> "$WORK/stand"
    case "$base" in '받아 옴 — 후보 '*) echo "${base#받아 옴 — 후보 }" >> "$WORK/replaced" ;; esac
  done < "$WORK/cands"
  { grep -vxF -f "$WORK/replaced" "$WORK/stand" || true; } | join_lines
}

# direction_input_text <interview record> — the requirement text of its
# `## 시각 방향` section in the record's order, each line ended by a newline:
# the eight requirement lines above the first `### `, and for `### 의도한 표현`
# and `### 레퍼런스` the heading line and the lines inside the first fence after
# it. A line or block the record lacks is left out. A heading inside a fence is
# not a heading.
direction_input_text() {
  LC_ALL=C awk '
    BEGIN { n = split("브랜드|톤|특징|레퍼런스|대상 화면|플랫폼·뷰포트|테마|문구 언어", K, "|") }
    /^```/ {
      if (fence) { fence = 0; if (grab) { grab = 0; want = 0 } }
      else { fence = 1; grab = want }
      next
    }
    fence { if (grab) print; next }
    $0 == "## 시각 방향" { on = 1; next }
    /^## / { if (on) exit; next }
    !on { next }
    /^### / { sub_seen = 1; want = ($0 == "### 의도한 표현" || $0 == "### 레퍼런스"); if (want) print; next }
    !sub_seen { for (i = 1; i <= n; i++) if (index($0, "**" K[i] "**:") == 1) { print; break } }
  ' "$1"
}

# system_in_repo <system.md> — succeed when line 2 is a `cc-visual-system v1`
# head whose `owner-repo=` resolves to the same physical path as the base. A
# missing, empty or unresolvable value is another repository's file. The rule is
# `system_owner_ok` of visual-config.sh.
system_in_repo() {
  local head val phys basep
  head=$(sed -n 2p "$1")
  case "$head" in '<!-- cc-visual-system v1;'*owner-repo=*) ;; *) return 1 ;; esac
  val=${head#*owner-repo=}
  val=${val%%;*}
  val=${val%-->}
  val=$(printf '%s\n' "$val" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  [ -n "$val" ] || return 1
  phys=$(cd "$val" 2>/dev/null && pwd -P) || return 1
  basep=$(cd "$BASE" 2>/dev/null && pwd -P) || return 1
  [ "$phys" = "$basep" ]
}

# direction_prior_answer <record> <case> — the label of the last `system-mismatch`
# answer of that case on the record's `**앞선 정지 답**` line, or nothing.
direction_prior_answer() {
  SIDECAR="$1" sidecar_field '앞선 정지 답' \
    | LC_ALL=C awk -v p="system-mismatch · 경우=$2 · " -v q=' · 기록=' '
        {
          n = split($0, A, "; ")
          for (i = 1; i <= n; i++) {
            if (index(A[i], p) != 1) continue
            r = substr(A[i], length(p) + 1)
            if ((k = index(r, q)) > 1) v = substr(r, 1, k - 1)
          }
        }
        END { if (v != "") print v }
      '
}

# direction_system_value <record> <interview's 디자인 시스템 line> — this run's
# design system value, `신규` or `기존`; fails on a line that is neither. It is
# the generation stage's judgment with the person's earlier stop answers
# applied, and an answer counts only while the case it answered still holds:
# `새로 만들어 덮는다` while system.md is another repository's, `신규로 만든다`
# while the existing system the record names has no system.md, `있는 디자인
# 시스템을 쓴다` while system.md is this repository's and not this document's.
# With no such answer `신규` counts as `기존` when the `system --owner` judgment
# gives the design system to this document.
direction_system_value() {
  local rec=$1 line=$2 sys="$BASE/docs/visual-system/system.md" at=없음
  if [ -f "$sys" ]; then
    if system_in_repo "$sys"; then at=이레포; else at=다른레포; fi
  fi
  case "$line" in *기존|*신규) ;; *) return 1 ;; esac
  if [ "$at" = 다른레포 ] && [ "$(direction_prior_answer "$rec" 'owner-repo 불일치')" = '새로 만들어 덮는다' ]; then
    echo 신규; return 0
  fi
  case "$line" in
    *기존)
      if [ "$at" = 없음 ] && [ "$(direction_prior_answer "$rec" '기존·파일 없음')" = '신규로 만든다' ]; then
        echo 신규
      else
        echo 기존
      fi ;;
    *)
      if system_owner_verdict >/dev/null; then
        echo 기존
      elif [ "$at" = 이레포 ] && [ "$(direction_prior_answer "$rec" '신규·다른 문서')" = '있는 디자인 시스템을 쓴다' ]; then
        echo 기존
      else
        echo 신규
      fi ;;
  esac
}

# direction_input_state <record> <input> — `일치`, `다름` or `안 봄`. The
# document's direction answer file is compared whole. An interview record is not
# compared with a selection made in an attended call, whose input is a text of
# another shape. Otherwise it is compared by its requirement text and, apart
# from it, by its design system value (`direction_system_value`): a
# record made for an existing system does not fit a new one, and a record made
# for a new one fits an existing system only when that system is the one its
# own selection made — a person approved it for this document, or its
# `tokens.css` is the selected candidate's.
direction_input_state() {
  local want now ds
  want=$(SIDECAR="$1" sidecar_field '입력 sha256')
  if [ "${2##*/}" = "${SLUG}.input.md" ] || ! grep -qxF '## 시각 방향' "$2"; then
    if [ "$(sha256_of "$2")" = "$want" ]; then echo 일치; else echo 다름; fi
    return 0
  fi
  [ "$SEL_RUN" != 대화형 ] || { echo '안 봄'; return 0; }
  now=$(direction_input_text "$2" | sha256_stdin)
  [ "$now" = "$want" ] || { echo 다름; return 0; }
  ds=$(LC_ALL=C awk '
    $0 == "## 시각 방향" { on = 1; next }
    on && /^###? / { exit }
    on && index($0, "**디자인 시스템**:") == 1 { sub(/[[:space:]]+$/, ""); print; exit }
  ' "$2")
  ds=$(direction_system_value "$1" "$ds") || { echo 다름; return 0; }
  if [ "$ds" != "$DIR_DS" ]; then
    [ "$DIR_DS" = 신규 ] && [ "$SEL_ID" != 없음 ] || { echo 다름; return 0; }
    if [ "$(confirm_state "$BASE/docs/visual-system/system.md")" != "사람 승인 — 문서 ${DOC_KEY}" ]; then
      file_is "$BASE/docs/visual-system/tokens.css" "$SEL_CSS" || { echo 다름; return 0; }
    fi
  fi
  echo 일치
}

# carried_record <halt dir> <prefix> <rows file> — the copy
# `S2P#chained-<run>.md` of an earlier run's record whose step has the prefix
# and that a person's row answers; the last such row wins. The driver's
# `visual_publish_carried_record` reads the same rows the same way.
carried_record() {
  local row f best=''
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "$(row_field "$row" '답한 주체')" = 사람 ] || continue
    f=$(row_field "$row" '중단 기록'); f=${f##*/}
    case "$f" in S2P#chained-*.md) ;; *) continue ;; esac
    halt_step_has_prefix "$1/$f" "$2" || continue
    best="$1/$f"
  done < "$3"
  printf '%s' "$best"
}

# direction_run_lines <run dir> <ledger> — the four lines of this run's
# `방향-판정` records. The counts are the records whose person's last answer is
# that label, less those another such record names with `입력 없음=<file name>`
# or `후보 생성 실패=<file name>`. A record named with `고치기로 셈=<file name>`
# whose answer is `후보 <id>` is a revision too, unless it is left out. A copy
# from an earlier run names that run's files, so the names in it are not read.
direction_run_lines() {
  local halt="$1/halt" rows="$WORK/rows" rec ans='' f fix=0 fresh=0
  run_answer_rows "$2" "$(basename "$1")" > "$rows"
  rec=$(latest_record "$halt" '방향-판정')
  [ -n "$rec" ] || rec=$(carried_record "$halt" '방향-판정' "$rows")
  [ -z "$rec" ] || ans=$(person_answer "$rows" "$rec")
  : > "$WORK/skip"; : > "$WORK/revise"
  for f in "$halt"/S2P#*.md; do
    case "${f##*/}" in S2P#chained-*) continue ;; esac
    halt_step_has_prefix "$f" '방향-판정' || continue
    { grep -oE '(입력 없음|후보 생성 실패)=[A-Za-z0-9._#-]+\.md' "$f" || true; } | sed 's/^[^=]*=//' >> "$WORK/skip"
    { grep -oE '고치기로 셈=[A-Za-z0-9._#-]+\.md' "$f" || true; } | sed 's/^[^=]*=//' >> "$WORK/revise"
  done
  for f in "$halt"/S2P#*.md; do
    halt_step_has_prefix "$f" '방향-판정' || continue
    ! grep -qxF -- "${f##*/}" "$WORK/skip" || continue
    case "$(person_answer "$rows" "$f")" in
      '고치거나 섞기') fix=$((fix + 1)) ;;
      '새 후보') fresh=$((fresh + 1)) ;;
      '후보 '*) ! grep -qxF -- "${f##*/}" "$WORK/revise" || fix=$((fix + 1)) ;;
    esac
  done
  rec=${rec##*/}
  echo "방향-판정 기록 ${rec:-없음}"
  echo "방향-판정 사람 답 ${ans:-없음}"
  echo "고치기 횟수 ${fix}"
  echo "새 후보 횟수 ${fresh}"
}

# cmd_direction <design doc> [--input <file>] [--run-dir <dir> --ledger <file>]
# cmd_direction <design doc> --chosen
# — the direction candidates of the document, on ten fixed lines:
#   후보 상태 없음|만드는 중|대기|선택됨|형식 오류 — <reason>
#   런 <run id>|대화형|없음
#   입력 일치|다름|안 봄
#   회차 <n>|없음
#   후보 <id>, <id>, …|없음
#   선택 <id>|없음
#   선택 화면 <hex>|없음
#   선택 tokens.css <hex>|없음
#   선택 사람 답 <file name>|대화형|없음
#   선택 런 <run id>|대화형|없음
# and, with a run, four more:
#   방향-판정 기록 <file name>|없음
#   방향-판정 사람 답 <option>|없음
#   고치기 횟수 <n>
#   새 후보 횟수 <n>
# `입력` is `안 봄` without --input, without a record, for a malformed one, and
# for an interview record given beside a selection made in an attended call.
# Exits 0 whatever the state; 2 on a usage error or an unreadable file.
# `--chosen` prints the paths of the chosen candidate's screen and token files
# and nothing else; without a standing selection it exits 1.
cmd_direction() {
  local doc='' input='' rdir='' ledger='' chosen=0 why rec in_state shown p
  while [ $# -gt 0 ]; do
    case "$1" in
      --input) [ $# -ge 2 ] && [ -n "$2" ] || usage; input=$2; shift 2 ;;
      --run-dir) [ $# -ge 2 ] && [ -n "$2" ] || usage; rdir=$2; shift 2 ;;
      --ledger) [ $# -ge 2 ] && [ -n "$2" ] || usage; ledger=$2; shift 2 ;;
      --chosen) chosen=1; shift ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  [ -n "$rdir" ] && [ -n "$ledger" ] || [ -z "$rdir$ledger" ] || usage
  [ "$chosen" = 0 ] || [ -z "$input$rdir" ] || usage
  [ -f "$doc" ] || { echo "visual-check.sh direction: 설계 문서가 없다: $doc" >&2; exit 2; }
  [ -z "$input" ] || { [ -f "$input" ] && [ -r "$input" ]; } \
    || { echo "visual-check.sh direction: 입력 파일을 읽을 수 없다: $input" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "visual-check.sh direction: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  rec="$BASE/docs/visual-direction/${SLUG}.md"
  [ ! -e "$rec" ] || { [ -f "$rec" ] && [ -r "$rec" ]; } \
    || { echo "visual-check.sh direction: 후보 기록을 읽을 수 없다: $rec" >&2; exit 2; }
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  direction_load "$rec"
  if [ "$chosen" = 1 ]; then
    [ "$SEL_ID" != 없음 ] || { echo "visual-check.sh direction: 고른 후보가 없다 (${DIR_STATE})" >&2; exit 1; }
    p="$BASE/docs/visual-direction/${SLUG}.${SEL_ID}"
    echo "$p.html"
    [ "$SEL_CSS" = 없음 ] || echo "$p.tokens.css"
    [ "$SEL_MD" = 없음 ] || echo "$p.tokens.md"
    return 0
  fi
  in_state='안 봄'
  if [ -n "$input" ]; then
    case "$DIR_STATE" in 없음|'형식 오류'*) ;; *) in_state=$(direction_input_state "$rec" "$input") ;; esac
  fi
  shown=$(direction_shown)
  echo "후보 상태 ${DIR_STATE}"
  echo "런 ${DIR_RUN:-없음}"
  echo "입력 ${in_state}"
  echo "회차 ${DIR_ROUND}"
  echo "후보 ${shown:-없음}"
  echo "선택 ${SEL_ID}"
  echo "선택 화면 ${SEL_SHA}"
  echo "선택 tokens.css ${SEL_CSS}"
  echo "선택 사람 답 ${SEL_ANSWER}"
  echo "선택 런 ${SEL_RUN}"
  [ -z "$rdir" ] || direction_run_lines "$rdir" "$ledger"
}

# --- the answers of a chain of runs -------------------------------------------

# screen_bundle_sha — the `화면 묶음 sha256` value: the sha256 of the bundle text
# without its `runtime ` line, so replacing the runtime leaves it as it was.
screen_bundle_sha() {
  bundle_text | { grep -v '^runtime ' || true; } | sha256_stdin
}

# record_urls_meet <halt record> — the record names the canvas URL of at least one
# screen of the sidecar. A URL counts only whole: one that goes on in the
# record is another canvas. Screens that are all `(미발행)` meet nothing.
record_urls_meet() {
  local id u urls=''
  for id in $(screen_ids); do
    u=$(screen_field_lines "$id" '아티팩트' | sed -n '1p' | sed -e 's/^\*\*아티팩트\*\*:[[:space:]]*//' -e 's/[[:space:]]*$//')
    case "$u" in https://*|http://*) urls="${urls}${u}"$'\n' ;; esac
  done
  [ -n "$urls" ] || return 1
  RU_URLS=$urls LC_ALL=C awk '
    BEGIN { n = split(ENVIRON["RU_URLS"], u, "\n") }
    {
      for (i = 1; i <= n; i++) {
        if (u[i] == "") continue
        s = $0
        while ((p = index(s, u[i])) > 0) {
          s = substr(s, p + length(u[i]))
          if (s !~ /^[A-Za-z0-9_-]/) { hit = 1; exit }
        }
      }
    }
    END { exit (hit ? 0 : 1) }
  ' "$1"
}

# record_relation <halt record> <screen bundle now> — how the canvases the record
# showed stand to the sidecar's, as two words: `겹침` or `다름` for the canvas
# URLs, then `같음`, `다름` or `없음` for the record's screen bundle piece
# against the bundle now. Only `다름 다름` is a record of an earlier design.
record_relation() {
  local want url=다름 b
  if record_urls_meet "$1"; then url=겹침; fi
  want=$(detail_hex "$(record_detail "$1")" '화면 묶음 sha256')
  if [ -z "$want" ]; then b=없음; elif [ "$want" = "$2" ]; then b=같음; else b=다름; fi
  echo "$url $b"
}

# record_whole <run dir> <halt record> <answer row> — the record that row answered is
# still the record the person answered: a complete halt record under the run's
# `halt/` that lists the row's option verbatim and hashes to the row's
# `기록 다이제스트`. 1 with the reason in WHOLE_WHY otherwise. With
# attachment_whole this is the check the gate's `gate_carry_record_whole` makes
# before it brings an answer into another run.
record_whole() {
  local sdir=$1 rec=$2 row=$3 first='' opt dig
  WHOLE_WHY=''
  case "$rec" in
    */../*|*/./*) WHOLE_WHY="기록 경로에 상대 구간이 있다"; return 1 ;;
    "$sdir"/halt/*.md) ;;
    *) WHOLE_WHY="기록이 그 런의 halt 디렉터리 밖에 있다"; return 1 ;;
  esac
  opt=$(row_field "$row" '선택지')
  dig=$(row_field "$row" '기록 다이제스트')
  IFS= read -r first < "$rec" || true
  if [ "${first#<!-- cc-pipeline-halt v1;}" = "$first" ] \
     || ! grep -qxF '<!-- /cc-pipeline-halt v1 -->' "$rec" \
     || ! grep -qF -- "- \`$opt\`" "$rec"; then
    WHOLE_WHY="완결된 기록이 아니거나 그 선택지를 싣지 않는다"; return 1
  fi
  case "$dig" in ''|-) WHOLE_WHY="답 행에 기록 다이제스트가 없다"; return 1 ;; esac
  [ "$(sha256_of "$rec")" = "$dig" ] || { WHOLE_WHY="답한 뒤 기록이 바뀌었다"; return 1; }
}

# attachment_whole <run dir> <answer row> — the attachment that row names, when it
# names one, is still the one the person gave. 1 with the reason in WHOLE_WHY.
attachment_whole() {
  local sdir=$1 att
  WHOLE_WHY=''
  att=$(row_field "$2" '첨부')
  [ -n "$att" ] || return 0
  case "$att" in
    */../*|*/./*) WHOLE_WHY="첨부 경로에 상대 구간이 있다"; return 1 ;;
    "$sdir"/halt/*.md) ;;
    *) WHOLE_WHY="첨부가 그 런의 halt 디렉터리 밖에 있다"; return 1 ;;
  esac
  if [ ! -s "$att" ] || [ "$(sha256_of "$att")" != "$(row_field "$2" '첨부 다이제스트')" ]; then
    WHOLE_WHY="첨부가 없거나 비었거나 답한 뒤 바뀌었다"; return 1
  fi
  if grep -q '^<!-- cc-pipeline-halt v1' "$att"; then
    WHOLE_WHY="첨부가 중단 기록 머리를 싣고 있다"; return 1
  fi
}

# record_targets <halt record> — the screen ids of its `**대상 화면**` line, one per
# line, or every screen of the sidecar when it has none.
record_targets() {
  local v
  v=$(sed -n 's/^\*\*대상 화면\*\*:[[:space:]]*//p' "$1" | sed -n '1p' | tr ',' '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | { grep . || true; })
  if [ -n "$v" ]; then printf '%s\n' "$v"; else screen_ids; fi
}

# request_items <file> <form> <screen> <general> <named> — the request items of one
# screen in an attachment or an old-comment copy, each folded to one line. A
# line that starts with `- ` begins an item, and a blank line ends one. The form
# `화면별` takes the indented lines under `- 화면 <screen> — …` of
# `## 화면 판정`; `전체` takes the whole file; `일반` takes the file before
# `## 첨부 결정`, where a `화면 <id>: <request>` line whose id is in <named> (a
# blank-separated list) is that screen's item alone and every other line belongs
# to the screen when <general> is 1.
request_items() {
  RI_FORM=$2 RI_ID=$3 RI_GEN=$4 RI_NAMED=" $5 " LC_ALL=C awk '
    function flush() { if (buf != "") print buf; buf = "" }
    function take(s) {
      sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s)
      if (s == "") { flush(); return }
      if (substr(s, 1, 2) == "- ") { flush(); s = substr(s, 3); sub(/^[ \t]+/, "", s) }
      buf = (buf == "" ? s : buf " " s)
    }
    BEGIN { form = ENVIRON["RI_FORM"]; id = ENVIRON["RI_ID"]; gen = ENVIRON["RI_GEN"]; named = ENVIRON["RI_NAMED"] }
    { x = $0; sub(/[ \t\r]+$/, "", x) }
    form == "전체" { take(x); next }
    form == "화면별" {
      if (x ~ /^## /) { flush(); sec = (x == "## 화면 판정"); cur = ""; next }
      if (!sec) next
      if (x ~ /^- 화면 [a-z0-9-]+ — /) { flush(); cur = x; sub(/^- 화면 /, "", cur); sub(/ .*$/, "", cur); next }
      if (cur == id && (x == "" || x ~ /^[ \t]/)) take(x)
      next
    }
    x == "## 첨부 결정" { exit }
    x ~ /^[ \t]*(- )?화면 [a-z0-9-]+[ \t]*:/ {
      who = x; sub(/^[ \t]*(- )?화면 /, "", who); sub(/[ \t]*:.*$/, "", who)
      if (index(named, " " who " ") > 0) {
        flush()
        if (who == id) { s = x; sub(/^[^:]*:[ \t]*/, "", s); if (s != "") print s }
        next
      }
    }
    gen == 1 { take(x) }
    END { flush() }
  ' "$1"
}

# request_carried <screen> <run id> <record file> — the sidecar's `### 이어받은 수정 요청`
# block already holds a line of that screen from that record. The text is not
# compared: a line the block never takes would be named again at every call.
request_carried() {
  RC_HEAD="- $1 · 런 $2 · $3 · " LC_ALL=C awk '
    /^##/ { on = ($0 ~ /^### 이어받은 수정 요청[ \t\r]*$/); next }
    on && index($0, ENVIRON["RC_HEAD"]) == 1 { hit = 1; exit }
    END { exit (hit ? 0 : 1) }
  ' "$SIDECAR"
}

# The state of one approval-standing run. ST_SCREENS the sidecar's screens,
# ST_BUNDLE their bundle now, ST_DECIDED the screens whose answer is settled,
# ST_APPROVED, ST_UNKNOWN and ST_VOID one `<screen><TAB><source>` line each,
# ST_REQ the request lines, ST_WHY the reasons, one per line.

# st_why <reason> — keep a reason, each once.
st_why() {
  in_list "$1" "$ST_WHY" || ST_WHY="${ST_WHY}$1"$'\n'
}

# st_settle <kind> <screens> <source> — the first answer met for a screen settles it:
# `승인`, `모름`, `승인 무효`, or anything else for a screen that is not approved.
st_settle() {
  local id
  for id in $2; do
    in_list "$id" "$ST_SCREENS" || continue
    if in_list "$id" "$ST_DECIDED"; then continue; fi
    ST_DECIDED="${ST_DECIDED}${id}"$'\n'
    case "$1" in
      승인) ST_APPROVED="${ST_APPROVED}${id}"$'\t'"$3"$'\n' ;;
      모름) ST_UNKNOWN="${ST_UNKNOWN}${id}"$'\t'"$3"$'\n' ;;
      '승인 무효') ST_VOID="${ST_VOID}${id}"$'\t'"$3"$'\n' ;;
    esac
  done
}

# st_unread <screens> <reason> — something that could not be read: always a reason,
# and an unknown answer for those of the screens not settled yet.
st_unread() {
  st_why "$2"
  st_settle 모름 "$1" ''
}

# st_answer <run dir> <run id> <answer row> — read one person's answer: settle its
# screens and put its request lines before the ones gathered so far.
st_answer() {
  local sdir=$1 rid=$2 row=$3 rec file opt field src srcfile targets='' pairs='' p id v rel url b
  local asked='' att form gen items item block=''
  rec=$(row_field "$row" '중단 기록'); file=${rec##*/}
  opt=$(row_field "$row" '선택지')
  field=$(row_field "$row" '화면 판정')
  src=$(row_field "$row" '출처 런'); srcfile=$(row_field "$row" '출처 기록'); srcfile=${srcfile##*/}
  [ -n "$src" ] || src=$rid
  [ -n "$srcfile" ] || srcfile=$file
  if [ -f "$rec" ]; then
    halt_step_has_prefix "$rec" '시각-판정' || return 0
    targets=$(record_targets "$rec")
  else
    # Without the record the step is unknown, so only an answer that can only
    # be a screen verdict counts.
    if [ -z "$field" ]; then
      case "$opt" in 승인|'수정 요청'|거부|'화면별 판정'|'옛 코멘트 없이 수정') ;; *) return 0 ;; esac
    fi
    targets=$ST_SCREENS
  fi
  # <screen><TAB><verdict> lines.
  case "$opt" in '디자인 시스템 다시 열기') return 0 ;; esac
  if [ "$opt" = '옛 코멘트 없이 수정' ]; then
    for id in $targets; do pairs="${pairs}${id}"$'\t'"수정 요청"$'\n'; done
  fi
  if [ -n "$field" ]; then
    while IFS= read -r p; do
      case "$p" in *:*) ;; *) continue ;; esac
      id=$(printf '%s' "${p%%:*}" | tr -d '[:space:]')
      in_list "${id}"$'\t'"${p#*:}" "$pairs" || pairs="${pairs}${id}"$'\t'"${p#*:}"$'\n'
    done <<EOF
$(printf '%s\n' "$field" | tr ',' '\n')
EOF
  elif [ "$opt" != '옛 코멘트 없이 수정' ]; then
    case "$opt" in
      승인|'수정 요청'|거부) for id in $targets; do pairs="${pairs}${id}"$'\t'"${opt}"$'\n'; done ;;
      '화면별 판정')
        st_unread "$targets" "런 ${rid} 의 기록 ${file} 에 답한 행이 화면별 판정을 싣지 않는다"; return 0 ;;
      *) return 0 ;;
    esac
  fi
  p=$(printf '%s' "$pairs" | cut -f1)
  if [ ! -f "$rec" ]; then
    st_unread "$p" "런 ${rid} 의 중단 기록이 없다 (${file:-이름 없음})"; return 0
  fi
  if ! record_whole "$sdir" "$rec" "$row"; then
    st_unread "$p" "런 ${rid} 의 중단 기록 ${file} 을 믿을 수 없다 — ${WHOLE_WHY}"; return 0
  fi
  rel=$(record_relation "$rec" "$ST_BUNDLE"); url=${rel%% *}; b=${rel#* }
  if [ "$rel" = '다름 다름' ]; then
    # An answer to other canvases settles nothing, but a canvas move followed by
    # a screen change looks the same, so a revision request left out is named.
    while IFS=$'\t' read -r id v; do
      [ "$v" = '수정 요청' ] || continue
      request_carried "$id" "$src" "$srcfile" || asked="${asked}${asked:+, }${id}"
    done <<EOF
$pairs
EOF
    [ -z "$asked" ] || st_why "런 ${src} 의 기록 ${srcfile} 이 화면 ${asked} 에 남긴 수정 요청은 이어받지 못했다 — 기록의 캔버스 URL 과 화면 묶음 값이 지금 시안과 다르다"
    return 0
  fi
  if ! attachment_whole "$sdir" "$row"; then
    st_unread "$p" "런 ${rid} 의 기록 ${file} 에 딸린 첨부를 믿을 수 없다 — ${WHOLE_WHY}"; return 0
  fi
  while IFS=$'\t' read -r id v; do
    [ -n "$id" ] || continue
    case "$v" in
      승인)
        case "$b" in
          같음) st_settle 승인 "$id" "런 ${src} 기록 ${srcfile}" ;;
          다름) st_settle '승인 무효' "$id" "런 ${src} 기록 ${srcfile}" ;;
          *)
            in_list "$id" "$ST_DECIDED" || st_why "런 ${src} 의 기록 ${srcfile} 에 화면 묶음 값이 없어 지금 시안의 승인인지 가릴 수 없다"
            st_settle 모름 "$id" "런 ${src} 기록 ${srcfile}" ;;
        esac ;;
      거부|'수정 요청')
        if [ "$b" = 같음 ] || [ "$url" = 겹침 ]; then st_settle '승인 아님' "$id" ''; fi
        [ "$v" != '수정 요청' ] || asked="${asked}${id} " ;;
    esac
  done <<EOF
$pairs
EOF
  [ -n "$asked" ] || return 0
  att=$(row_field "$row" '첨부')
  for id in $asked; do
    items=''
    if [ -n "$att" ]; then
      form=일반; gen=0
      case "$opt" in
        '화면별 판정') form='화면별' ;;
        '수정 요청'|'옛 코멘트 없이 수정') if in_list "$id" "$targets"; then gen=1; fi ;;
      esac
      items=$(request_items "$att" "$form" "$id" "$gen" "$asked")
    fi
    while IFS= read -r item; do
      block="${block}요청 ${id} · 런 ${src} · ${srcfile} · ${item}"$'\n'
    done <<EOF
${items:-첨부 없음}
EOF
  done
  ST_REQ="${block}${ST_REQ}"
}

# st_run_answers <run dir> <run id> <ledger> — read one run's screen verdicts from its
# last answer row back. Of the rows that answer the same record only the last
# is read.
st_run_answers() {
  local row f i seen='' rows=()
  while IFS= read -r row; do
    [ "$(row_field "$row" '답한 주체')" = 사람 ] || continue
    rows+=("$row")
  done < <(run_answer_rows "$3" "$2" | { grep -F '답한 주체=사람' || true; })
  i=${#rows[@]}
  while [ "$i" -gt 0 ]; do
    i=$((i - 1))
    f=$(row_field "${rows[$i]}" '중단 기록'); f=${f##*/}
    if [ -n "$f" ] && in_list "$f" "$seen"; then continue; fi
    seen="${seen}${f}"$'\n'
    st_answer "$1" "$2" "${rows[$i]}"
  done
}

# manifest_doc <manifest> — the `**설계 문서**` value of its `## 요소` section.
manifest_doc() {
  awk '$0 == "## 요소" { inb = 1; next } inb && /^## / { exit }
    inb && sub(/^\*\*설계 문서\*\*: /, "") { print; exit }' "$1"
}

# manifest_source_run <manifest> — the run it follows: the id of the first `사전 인가`
# row whose first field is `이어받은 런=<id>`, or nothing.
manifest_source_run() {
  LC_ALL=C awk -F'|' 'index($0, "- `사전 인가`") == 1 {
      v = $2; gsub(/^[ \t]+|[ \t\r]+$/, "", v)
      if (index(v, "이어받은 런=") == 1) { print substr(v, length("이어받은 런=") + 1); exit }
    }' "$1"
}

# st_walk <run dir> <ledger> <manifest> — read the answers of that run and of every run
# before it, nearest first. A run whose manifest names another design document
# is passed over and the walk goes on. A file of the chain that is missing and
# a chain that comes back on itself are unread for every screen still open.
st_walk() {
  local rdir=${1%/} ledger=$2 man=$3 rid parent first doc prev seen=''
  rid=$(basename "$rdir"); parent=$(dirname "$rdir")
  first=''
  while :; do
    if in_list "$rid" "$seen"; then
      st_unread "$ST_SCREENS" "런 연쇄가 순환한다 (런 ${rid})"; return 0
    fi
    if [ ! -f "$man" ]; then
      st_unread "$ST_SCREENS" "런 ${rid} 의 매니페스트가 없다"; return 0
    fi
    doc=$(manifest_doc "$man")
    if [ -z "$doc" ]; then
      st_unread "$ST_SCREENS" "런 ${rid} 의 매니페스트에 설계 문서 값이 없다"
      [ -n "$seen" ] || return 0
    else
      [ -n "$seen" ] || first=$doc
      if [ "$doc" = "$first" ]; then
        if [ -f "$ledger" ]; then
          st_run_answers "$rdir" "$rid" "$ledger"
        else
          st_unread "$ST_SCREENS" "런 ${rid} 의 원장이 없다"
        fi
      fi
    fi
    seen="${seen}${rid}"$'\n'
    prev=$(manifest_source_run "$man")
    [ -n "$prev" ] || return 0
    case "$prev" in
      .|..|*/*) st_unread "$ST_SCREENS" "런 ${rid} 의 매니페스트가 가리키는 앞 런 이름이 틀렸다"; return 0 ;;
    esac
    rid=$prev; rdir="$parent/$rid"
    prev=''
    if [ -f "$rdir/ledger-path" ]; then IFS= read -r prev < "$rdir/ledger-path" || true; fi
    if [ "$(basename "${prev:-x}")" = "${rid}.md" ] && [ -f "$prev" ]; then
      ledger=$prev
    else
      ledger="$(dirname "$ledger")/${rid}.md"
    fi
    man="$(dirname "$ledger")/${rid}.plan.md"
  done
}

# st_old_comments — one request line per item of the comment copies a canvas move
# left for this document's screens, and one `읽지 못함` line per screen whose
# comments could not be read.
st_old_comments() {
  local id f item dir="$BASE/docs/visual-move"
  for id in $ST_SCREENS; do
    f="${SLUG}.코멘트.${id}.txt"
    if [ -f "$dir/$f" ]; then
      while IFS= read -r item; do
        [ -z "$item" ] || printf '요청 %s · 옛 코멘트 · %s · %s\n' "$id" "$f" "$item"
      done < <(request_items "$dir/$f" 전체 "$id" 1 '')
    fi
    f="${SLUG}.못읽음.${id}.txt"
    [ ! -f "$dir/$f" ] || printf '요청 %s · 옛 코멘트 · %s · 읽지 못함\n' "$id" "$f"
  done
}

# binding_change <design doc> — the binding text against the sidecar's digest: `같음`
# when the digest holds, whether or not the copy is there, and otherwise what
# `transcript_verdict` prints. Needs locate_sidecar and $WORK.
binding_change() {
  if [ "$(sidecar_field '설계 문서 구속 다이제스트')" = "$(binding_text "$1" | sha256_stdin)" ]; then
    echo 같음
  else
    transcript_verdict "$1"
  fi
}

# join_lines — the input lines on one line, `, ` between them.
join_lines() { awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }'; }

# cmd_approval_standing <design doc> --run-dir <dir> --ledger <file> --manifest <file>
# — whether a person's approval still stands on the canvases of the sidecar,
# in the sidecar itself or in the answers of the given run and of the runs it
# follows, and the revision requests that belong to those canvases. Writes
# nothing. Exits 0 with a verdict, 2 on a usage error or an unreadable
# document.
cmd_approval_standing() {
  local doc='' rdir='' ledger='' manifest='' why id s state head verdict='승인 없음' ids='' basis=없음 appr='' held='' void=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --run-dir) [ $# -ge 2 ] || usage; rdir=$2; shift 2 ;;
      --ledger) [ $# -ge 2 ] || usage; ledger=$2; shift 2 ;;
      --manifest) [ $# -ge 2 ] || usage; manifest=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] && [ -n "$rdir" ] && [ -n "$ledger" ] && [ -n "$manifest" ] || usage
  [ -f "$doc" ] && [ -r "$doc" ] || { echo "visual-check.sh approval-standing: 설계 문서를 읽을 수 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "visual-check.sh approval-standing: ${why}" >&2; exit 2
  fi
  locate_sidecar "$doc" >/dev/null
  ST_SCREENS=''; ST_BUNDLE=''; ST_DECIDED=''; ST_APPROVED=''; ST_UNKNOWN=''; ST_VOID=''; ST_REQ=''; ST_WHY=''
  if [ ! -f "$SIDECAR" ] || [ "$(sidecar_owner)" != "$DOC_KEY" ]; then
    echo "판정 승인 없음"; echo "화면 없음"; echo "근거 없음"
    if [ -f "$SIDECAR" ]; then why='사이드카의 owner-doc 이 이 문서가 아니다'; else why='사이드카 없음'; fi
    echo "까닭 ${why}"; echo "구속 문면 비교 기준 없음 — ${why}"
    return 0
  fi
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  state=$(sidecar_field '상태')
  if [ "$state" = 발행됨 ]; then
    ST_SCREENS=$(screen_ids)
    ST_BUNDLE=$(screen_bundle_sha)
    for id in $ST_SCREENS; do
      s=$(screen_state "$id")
      case "$s" in
        승인) appr="${appr}${id}"$'\n' ;;
        '반영 대기'|'반영 실패') held="${held}${id}"$'\n' ;;
        '승인 무효') void="${void}${id}"$'\n' ;;
      esac
    done
    st_walk "$rdir" "$ledger" "$manifest"
    ST_REQ="$(st_old_comments)"$'\n'"${ST_REQ}"
    if [ -n "$appr" ]; then
      verdict='승인 있음'; ids=$appr; basis=사이드카
    elif [ -n "$held" ]; then
      verdict='승인 보류'; ids=$held; basis=사이드카
    elif [ -n "$ST_APPROVED" ]; then
      verdict='이월 승인'; ids=$ST_APPROVED
    elif [ -n "$ST_UNKNOWN" ]; then
      verdict=모름; ids=$ST_UNKNOWN
    elif [ -n "$void" ]; then
      verdict='승인 무효'; ids=$void; basis=사이드카
    elif [ -n "$ST_VOID" ]; then
      verdict='승인 무효'; ids=$ST_VOID
    fi
    case "$ids" in
      *$'\t'*)
        basis=$(printf '%s' "$ids" | cut -f2 | awk 'NF && !seen[$0]++' | join_lines)
        ids=$(printf '%s' "$ids" | cut -f1 | LC_ALL=C sort) ;;
    esac
  fi
  head=$(binding_change "$doc")
  head=${head%%$'\n'*}
  case "$head" in
    '다른 편집 '*) set -- ${head#'다른 편집 '}; head="바뀜 +$1 -$2" ;;
  esac
  ids=$(printf '%s\n' "$ids" | join_lines)
  echo "판정 ${verdict}"
  echo "화면 ${ids:-없음}"
  echo "근거 ${basis:-없음}"
  [ -z "$ST_WHY" ] || echo "까닭 $(printf '%s' "$ST_WHY" | awk '{ printf "%s%s", (NR > 1 ? " / " : ""), $0 }')"
  echo "구속 문면 ${head}"
  printf '%s\n' "$ST_REQ" | awk 'NF && !seen[$0]++'
}

# cmd_answer_current <design doc> --record <halt record> — whether an answer to that
# record is about the canvases the sidecar holds now, by the comparison
# approval-standing makes: `지금 시안` or `가릴 수 없음 — <reason>` exits 0, and
# `옛 시안 — <reason>`, a record that shares no canvas URL and shows another
# screen bundle, exits 1. A usage error and a missing file exit 2. Writes
# nothing.
cmd_answer_current() {
  local doc='' rec='' why
  while [ $# -gt 0 ]; do
    case "$1" in
      --record) [ $# -ge 2 ] || usage; rec=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] && [ -n "$rec" ] || usage
  [ -f "$doc" ] || { echo "visual-check.sh answer-current: 설계 문서가 없다: $doc" >&2; exit 2; }
  [ -f "$rec" ] || { echo "visual-check.sh answer-current: 기록 파일이 없다: $rec" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "가릴 수 없음 — ${why}"; return 0
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "가릴 수 없음 — 사이드카 없음"; return 0; }
  [ "$(sidecar_owner)" = "$DOC_KEY" ] || { echo "가릴 수 없음 — 사이드카의 owner-doc 이 이 문서가 아니다"; return 0; }
  case "$(record_relation "$rec" "$(screen_bundle_sha)")" in
    *' 없음') echo "가릴 수 없음 — 기록에 화면 묶음 값이 없다" ;;
    '다름 다름') echo "옛 시안 — 기록의 캔버스 URL 과 화면 묶음 값이 지금 시안과 다르다"; exit 1 ;;
    *) echo "지금 시안" ;;
  esac
}

# run_scope_rows <ledger> <run id> — every line of this run's part of the
# ledger, scoped as `run_answer_rows` scopes it.
run_scope_rows() {
  local scope
  [ -f "$1" ] || return 0
  if grep -qE '^## 실행 ' "$1" 2>/dev/null; then
    scope=블록
  elif [ "$(basename "$1")" = "$2.md" ]; then
    scope=파일
  else
    return 0
  fi
  awk -v h="## 실행 $2" -v scope="$scope" '
    BEGIN { whole = (scope == "파일"); inblk = whole }
    !whole && $0 == h { inblk = 1; next }
    !whole && substr($0, 1, 3) == "## " { inblk = 0 }
    inblk { print }
  ' "$1"
}

# heading_top_section <doc> — for the heading whose title is $DRIFT_TITLE (the
# first one, headings read as `doc_heading_count` reads them), the title of
# the level-2 section it stands in: its own title when it is a `## ` heading.
# Prints nothing when there is no such heading.
heading_top_section() {
  LC_ALL=C awk '
    BEGIN { t = ENVIRON["DRIFT_TITLE"] }
    /^ *(```|~~~)/ { fence = !fence; next }
    fence { next }
    match($0, /^#+ /) {
      lv = RLENGTH - 1
      h = substr($0, RLENGTH + 1); sub(/[ \t]+$/, "", h)
      if (lv == 2) top = h
      if (h == t) { print (lv <= 2 ? h : top); exit }
    }
  ' "$1"
}

# screenless_slices <doc> — one line `<id>` for every `### 슬라이스 <id> — …`
# section of `## 구현 슬라이싱` whose `**화면**: ` field reads `없음`.
screenless_slices() {
  LC_ALL=C awk '
    /^ *(```|~~~)/ { fence = !fence; next }
    fence { next }
    /^## / { insl = ($0 ~ /^## 구현 슬라이싱[ \t]*$/); if (id != "" && none) print id; id = ""; next }
    insl && /^### 슬라이스 / {
      if (id != "" && none) print id
      id = $0; sub(/^### 슬라이스 /, "", id); sub(/ .*/, "", id); none = 0; next
    }
    insl && id != "" && /^\*\*화면\*\*: 없음[ \t]*$/ { none = 1 }
    END { if (id != "" && none) print id }
  ' "$1"
}

# slice_body <doc> <id> — the body of `### 슬라이스 <id>` inside
# `## 구현 슬라이싱`, up to the next heading of level 3 or higher.
slice_body() {
  LC_ALL=C awk -v want="$2" '
    /^ *(```|~~~)/ { fence = !fence; if (on) print; next }
    fence { if (on) print; next }
    /^## / { insl = ($0 ~ /^## 구현 슬라이싱[ \t]*$/); on = 0; next }
    /^### / {
      on = 0
      if (insl && index($0, "### 슬라이스 ") == 1) {
        id = $0; sub(/^### 슬라이스 /, "", id); sub(/ .*/, "", id)
        if (id == want) on = 1
      }
      next
    }
    on { print }
  ' "$1"
}

# cmd_drift_disposition <design doc> [--run-dir <dir> --ledger <file>
# --manifest <file>] — one line `<k><TAB><disposition><TAB><line>` for every
# line of the sidecar's `### 설계 문서 어긋남` block. `<k>` counts the block's
# `- ` lines from 1; `<line>` is the line without its leading `- ` and its
# trailing blanks (the line's verbatim text, the one every consumer compares).
# The disposition is the first that holds:
#   금지 절 — <section>       the line's heading is, or stands under, one of
#                             `## 구현 슬라이싱`, `## 구현 시 검증 항목`,
#                             `## 베이스 제약`, `## 시각 정합 기준`,
#                             `## 검증 기록`
#   화면 없는 슬라이스 문면 — 슬라이스 <id>
#                             with all three run inputs: the line's document
#                             wording stands verbatim in the section of a
#                             `**화면**: 없음` slice of `## 구현 슬라이싱`, and
#                             this run's ledger holds that segment's
#                             `plan_sha256` row or its `상태=머지됨` row
#   요구 결정 절              the heading is, or stands under,
#                             `## 팀이 정한 요구 결정`, or the document wording
#                             stands verbatim inside that section
#   수정가능                  anything else — a collision with another binding
#                             sentence is not judged here
# With no run inputs the screen-less slice check is skipped. An empty block
# (`없음`) prints nothing and exits 0; no sidecar or no block prints
# `어긋남 블록 없음 — <reason>` and exits 1; a usage error or a missing
# document exits 2. Reads only.
cmd_drift_disposition() {
  local doc='' rdir='' ledger='' manifest='' why body l k=0 v rest after title text top disp
  local rid rows sl id
  while [ $# -gt 0 ]; do
    case "$1" in
      --run-dir) [ $# -ge 2 ] || usage; rdir=$2; shift 2 ;;
      --ledger) [ $# -ge 2 ] || usage; ledger=$2; shift 2 ;;
      --manifest) [ $# -ge 2 ] || usage; manifest=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] || usage
  if [ -n "$rdir$ledger$manifest" ]; then
    [ -n "$rdir" ] && [ -n "$ledger" ] && [ -n "$manifest" ] || usage
  fi
  [ -f "$doc" ] || { echo "visual-check.sh drift-disposition: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "어긋남 블록 없음 — ${why}"; exit 1
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || { echo "어긋남 블록 없음 — 사이드카 없음 (${SIDECAR})"; exit 1; }
  body=$(drift_block) || { echo "어긋남 블록 없음 — 사이드카에 ### 설계 문서 어긋남 이 없다"; exit 1; }
  body=$(printf '%s\n' "$body" | norm_lines)
  [ -n "$body" ] && [ "$body" != 없음 ] || exit 0
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  rows="$WORK/rows"
  : > "$rows"
  : > "$WORK/planned"
  if [ -n "$rdir" ]; then
    rid=$(basename "$rdir")
    run_scope_rows "$ledger" "$rid" > "$rows"
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      if grep -E '^- `stage-result` ' "$rows" | grep -F "| 세그먼트=$id |" | grep -qE '\| plan_sha256=[0-9a-f]{64}( |$)' \
        || grep -E '^- `segment` ' "$rows" | grep -F "| id=$id |" | grep -qE '\| 상태=머지됨( |$)'; then
        printf '%s\n' "$id" >> "$WORK/planned"
      fi
    done <<EOF
$(screenless_slices "$doc")
EOF
  fi
  while IFS= read -r l; do
    case "$l" in '- '*) ;; *) continue ;; esac
    k=$((k + 1))
    v=$(printf '%s' "${l#- }" | sed 's/[[:space:]]*$//')
    disp=수정가능
    title=''; text=''
    rest=$v
    case "$rest" in
      *' · '*' · 「'*'」 → '*)
        after=${rest#*' · '}
        title=${after%%' · 「'*}
        text=${after#*' · 「'}
        text=${text%%'」 → '*}
        ;;
    esac
    top=''
    [ -z "$title" ] || top=$(DRIFT_TITLE=$title heading_top_section "$doc")
    case "$top" in
      '구현 슬라이싱'|'구현 시 검증 항목'|'베이스 제약'|'시각 정합 기준'|'검증 기록')
        disp="금지 절 — $top" ;;
    esac
    if [ "$disp" = 수정가능 ] && [ -s "$WORK/planned" ] && [ -n "$text" ] && [ "$text" != '(없음)' ]; then
      while IFS= read -r sl; do
        [ -n "$sl" ] || continue
        if slice_body "$doc" "$sl" | LC_ALL=C grep -qF -e "$text"; then
          disp="화면 없는 슬라이스 문면 — 슬라이스 $sl"; break
        fi
      done < "$WORK/planned"
    fi
    if [ "$disp" = 수정가능 ]; then
      if [ "$top" = '팀이 정한 요구 결정' ]; then
        disp='요구 결정 절'
      elif [ -n "$text" ] && [ "$text" != '(없음)' ] \
        && DRIFT_TITLE='팀이 정한 요구 결정' doc_section "$doc" | LC_ALL=C grep -qF -e "$text"; then
        disp='요구 결정 절'
      fi
    fi
    printf '%s\t%s\t%s\n' "$k" "$disp" "$v"
  done <<EOF
$body
EOF
}

# changed_lines <verdict> — the `바뀐 줄 …` lines of a `binding_change` verdict: the
# counts and the lines themselves for another edit, and one line otherwise.
changed_lines() {
  local head=${1%%$'\n'*}
  case "$head" in
    같음) echo "바뀐 줄 없음" ;;
    '옮겨 적기 '*) echo "바뀐 줄 ${head}줄" ;;
    '다른 편집 '*)
      set -- ${head#'다른 편집 '} "$1"
      echo "바뀐 줄 +${1}줄 -${2}줄"
      case "$3" in *$'\n'*) printf '%s\n' "${3#*$'\n'}" ;; esac ;;
    *) echo "바뀐 줄 비교 기준 없음 — ${head#'비교 기준 없음 — '}" ;;
  esac
}

cmd_reuse() {
  local doc='' rec='' why owner state recf recsha want now full sys blocks id path bsha fp bnow verdict head repin=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --record) [ $# -ge 2 ] || usage; rec=$2; shift 2 ;;
      --*) usage ;;
      *) [ -z "$doc" ] || usage; doc=$1; shift ;;
    esac
  done
  [ -n "$doc" ] && [ -n "$rec" ] || usage
  [ -f "$doc" ] || { echo "visual-check.sh reuse: 설계 문서가 없다: $doc" >&2; exit 2; }
  [ -f "$rec" ] || { echo "visual-check.sh reuse: 기록 파일이 없다: $rec" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "재사용 불가 — ${why}"; exit 1
  fi
  locate_sidecar "$doc" >/dev/null
  # 1 — the sidecar is there, its header is `cc-visual v1` and names this document.
  [ -f "$SIDECAR" ] || { echo "재사용 불가 — 사이드카 없음 (${SIDECAR})"; exit 1; }
  owner=$(sidecar_owner)
  [ -n "$owner" ] || { echo "재사용 불가 — 사이드카 머리가 cc-visual v1 이 아니다"; exit 1; }
  [ "$owner" = "$DOC_KEY" ] || { echo "재사용 불가 — 사이드카의 owner-doc 이 이 문서가 아니다"; exit 1; }
  # 2 — the state is one a visual stage may end on.
  state=$(sed -nE 's/^\*\*상태\*\*:[[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p' "$SIDECAR" | head -n 1)
  case "$state" in
    '검토 통과'|발행됨) ;;
    *) echo "재사용 불가 — 상태가 검토 통과·발행됨이 아니다 (${state:-없음})"; exit 1 ;;
  esac
  # The binding text against the sidecar's digest, which every failure a pin can
  # settle prints after its reason.
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-check.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  verdict=$(binding_change "$doc")
  # 3 — the record's hash; its path is not compared.
  recf=$(sidecar_field '기록')
  recsha=$(printf '%s\n' "$recf" | sed -nE 's/^.*\(sha256 ([0-9a-f]{64})\)$/\1/p')
  now=$(sha256_of "$rec")
  [ -n "$recsha" ] || { echo "재사용 불가 — 사이드카의 기록 필드에 sha256 이 없다 (${recf:-없음})"; changed_lines "$verdict"; exit 1; }
  [ "$recsha" = "$now" ] || { echo "재사용 불가 — 기록의 sha256 이 다르다 (사이드카 ${recsha:0:12}, 기록 ${now:0:12})"; changed_lines "$verdict"; exit 1; }
  # 4 — the design document's binding digest. A different digest still passes
  # when the binding copy, checked against the sidecar's digest, says the lines
  # are the same but for blank lines or the document took on only lines that
  # carry the sidecar's screen text; the run then pins the digest again from
  # the second output line.
  want=$(sidecar_field '설계 문서 구속 다이제스트')
  bnow=$(binding_text "$doc" | sha256_stdin)
  if [ "$want" != "$bnow" ]; then
    head=${verdict%%$'\n'*}
    case "$head" in
      같음) repin=0 ;;
      '옮겨 적기 '*) repin=${head#'옮겨 적기 '} ;;
      *)
        echo "재사용 불가 — 설계 문서 구속 다이제스트가 다르다 (사이드카 ${want:0:12}, 지금 ${bnow:0:12})"
        changed_lines "$verdict"
        exit 1 ;;
    esac
  fi
  # 5a — the design system file as it is now, with its artifact line put back
  # to unpublished; an older sidecar's whole-file hash is taken too.
  want=$(sidecar_field '디자인 시스템 sha256')
  sys="$BASE/docs/visual-system/system.md"
  if [ -f "$sys" ]; then
    now=$(system_norm_sha "$sys"); full=$(sha256_of "$sys")
  else
    now='(없음)'; full='(없음)'
  fi
  [ "$want" = "$now" ] || [ "$want" = "$full" ] \
    || { echo "재사용 불가 — 디자인 시스템 sha256 이 다르다 (사이드카 ${want:0:12}, 지금 ${now:0:12})"; changed_lines "$verdict"; exit 1; }
  # 5b — the tokens line of an existing system.md names the tokens file as it is.
  if [ -f "$sys" ] && ! system_tokens_match; then
    echo "재사용 불가 — tokens.css 가 system.md 의 tokens.css sha256 줄과 다르다 (줄 ${TOK_LINE:0:12}, 파일 ${TOK_FILE:0:12})"; exit 1
  fi
  # 6 — every screen block's file is there with the block's sha256.
  blocks=$(awk '
    /^### 화면 / { if (id != "") print id "\t" p "\t" s; id = $3; p = ""; s = ""; next }
    /^### / { if (id != "") print id "\t" p "\t" s; id = ""; next }
    id != "" && index($0, "**대상 경로**:") == 1 { p = substr($0, length("**대상 경로**:") + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", p) }
    id != "" && index($0, "**sha256**:") == 1 { s = substr($0, length("**sha256**:") + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", s) }
    END { if (id != "") print id "\t" p "\t" s }
  ' "$SIDECAR")
  [ -n "$blocks" ] || { echo "재사용 불가 — 사이드카에 화면이 없다"; exit 1; }
  while IFS="$(printf '\t')" read -r id path bsha; do
    [ -n "$id" ] || continue
    [ -n "$path" ] || { echo "재사용 불가 — 화면 ${id} 의 대상 경로가 없다"; exit 1; }
    fp="$BASE/$path"
    [ -f "$fp" ] || { echo "재사용 불가 — 화면 파일 없음 (${id})"; exit 1; }
    now=$(sha256_of "$fp")
    [ "$now" = "$bsha" ] || { echo "재사용 불가 — 화면 ${id} 의 sha256 이 다르다 (블록 ${bsha:0:12}, 파일 ${now:0:12})"; exit 1; }
  done <<EOF
$blocks
EOF
  echo "재사용 ${state}"
  [ -z "$repin" ] || echo "다시 고정 구속 다이제스트 ${bnow} — 승인 화면 문면 옮김 ${repin}줄"
}

# cmd_stopped <design doc> — the screens the sidecar's `### 자산 정지` block
# names, each once. Nothing is written.
cmd_stopped() {
  [ $# -eq 1 ] || usage
  local doc=$1 why out rc=0
  [ -f "$doc" ] || { echo "visual-check.sh stopped: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_sidecar "$doc"); then
    echo "정지 판독 실패 — ${why}"; exit 1
  fi
  locate_sidecar "$doc" >/dev/null
  [ -f "$SIDECAR" ] || return 0
  [ "$(sidecar_owner)" = "$DOC_KEY" ] || return 0
  out=$(LC_ALL=C awk '
    BEGIN { split("도구 없음|로그인 실패|크레딧 소진|장애|상한 도달|자산 거절", r, "|"); for (k in r) ok[r[k]] = 1 }
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    /^### / {
      if (trim($0) == "### 자산 정지") { blocks++; inb = 1; next }
      inb = 0; next
    }
    !inb { next }
    { t = trim($0) }
    t == "" { next }
    {
      lines++
      if (index(t, "- ") != 1) { bad = bad "\n" FNR "번 줄이 - 로 시작하지 않는다"; next }
      rest = substr(t, 3); n = 0
      while ((p = index(rest, " · ")) > 0 && n < 3) { fld[++n] = substr(rest, 1, p - 1); rest = substr(rest, p + length(" · ")) }
      if (n < 3 || rest == "") { bad = bad "\n" FNR "번 줄이 네 칸(화면 · 사유 · 자리 · 관측)이 아니다"; next }
      if (fld[1] !~ /^[a-z0-9-]+$/) { bad = bad "\n" FNR "번 줄의 화면 id 가 [a-z0-9-]+ 꼴이 아니다"; next }
      if (!(fld[2] in ok)) { bad = bad "\n" FNR "번 줄의 사유 " fld[2] " 는 정한 여섯 어휘 밖이다"; next }
      if (fld[3] == "") { bad = bad "\n" FNR "번 줄의 자리 설명이 비었다"; next }
      if (!(fld[1] in seen)) { seen[fld[1]] = 1; ids = ids fld[1] "\n" }
    }
    END {
      if (blocks == 0) exit 0
      if (blocks > 1) { print "정지 판독 실패 — ### 자산 정지 블록이 둘 이상이다"; exit 1 }
      if (bad != "") { print "정지 판독 실패 — " substr(bad, 2); exit 1 }
      if (lines == 0) { print "정지 판독 실패 — ### 자산 정지 블록에 줄이 없다"; exit 1 }
      printf "%s", ids
    }
  ' "$SIDECAR") || rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s\n' "$out" | sed -n '1p'; exit 1
  fi
  [ -z "$out" ] || printf '%s\n' "$out"
}

[ $# -ge 1 ] || usage
sub=$1
shift
case "$sub" in
  scan) cmd_scan "$@" ;;
  size) cmd_size "$@" ;;
  approval) cmd_approval "$@" ;;
  screen-states) cmd_screen_states "$@" ;;
  next-batch) cmd_next_batch "$@" ;;
  approval-migrate) cmd_approval_migrate "$@" ;;
  drift) cmd_drift "$@" ;;
  bundle) cmd_bundle "$@" ;;
  binding) cmd_binding "$@" ;;
  system) cmd_system "$@" ;;
  confirm) cmd_confirm "$@" ;;
  system-users) cmd_system_users "$@" ;;
  runtime-users) cmd_runtime_users "$@" ;;
  runtime-repin) cmd_runtime_repin "$@" ;;
  approval-rescan) cmd_approval_rescan "$@" ;;
  run-state) cmd_run_state "$@" ;;
  direction) cmd_direction "$@" ;;
  approval-standing) cmd_approval_standing "$@" ;;
  answer-current) cmd_answer_current "$@" ;;
  drift-disposition) cmd_drift_disposition "$@" ;;
  reuse) cmd_reuse "$@" ;;
  pin) cmd_pin "$@" ;;
  since-approval) cmd_since_approval "$@" ;;
  stopped) cmd_stopped "$@" ;;
  scan-new) cmd_scan_new "$@" ;;
  *) usage ;;
esac
