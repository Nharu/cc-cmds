---
name: visual
description: 설계 문서의 화면을 로컬에서 생성·검토하고, Claude Design 에 발행·동기하며, 구현 승인을 사이드카에 쓴다 (대화형, 고정 계정 좌석)
when_to_use: 무인 런이 `검토 통과` 로 남긴 화면을 아침에 발행·캔버스 편집·동기한 뒤 구현을 승인할 때, 또는 사이드카 없는 설계 문서의 화면을 대화형으로 처음 만들 때. 무인 파이프라인 스테이지는 생성에 `/cc-cmds:visual-unattended`, 계획에 `S2P` 단계가 있는 런의 발행·승인에 `/cc-cmds:visual-publish-unattended` 를 쓴다
disable-model-invocation: true
usage: "/cc-cmds:visual <design-doc-path>"
options:
    - name: "<design-doc-path>"
      kind: positional
      required: true
      summary: "대상 설계 문서 경로 (`.md`). 사이드카 `<base>/docs/visual/<slug>.md` 의 상태가 이번 국면을 정한다."
notes: "국면은 사이드카 상태로 정해진다 — 없음은 생성, `로컬 초안` 은 생성 이어 하기, `검토 통과` 는 발행, `발행됨` 은 동기·발행 묶음 다시 생성·구현 승인·금지 후보 승인. Claude Design 에 닿는 모든 국면은 고정 계정 판독이 `일치` 여야 진행한다."
---

Generate, review, publish and approve the screens of a design document, in an attended session on the pinned Claude Design account. User-facing text is Korean; this control prose is English.

**The Design and Design System artifacts are the user's explicit request.** Invoking `/cc-cmds:visual` on a document whose sidecar is `검토 통과` or `발행됨` is the person asking for those artifacts to be created, read and re-versioned. That is the explicit-request exception the Artifact tools require, and it covers only the artifacts this skill's phases name — nothing else is published from here. Inside a run, the `S2P` step of the plan frozen at kickoff is that request, and `visual-publish-unattended` carries it out under the same phase definitions.

The shared contract lives in `${CLAUDE_SKILL_DIR}/references/`: `contract.md` (generation rules, review rubric, models and author envelopes, polish downgrade) and `sidecar.md` (the two link files, the binding digest, the input bundle and the approval predicate). `visual-unattended` reads the same two files. Helpers are `${CLAUDE_SKILL_DIR}/../../orchestrator/visual-config.sh`, `visual-check.sh` and `visual-capture.sh`.

## Control-Flow Invariants

These rules decide what a phase may do and where it stops. They stay near the top of this file so that compaction cannot drop them.

**CFI-1 — The sidecar's state is the phase.** No sidecar → 생성. `로컬 초안` → 생성 이어 하기. `검토 통과` → 발행. `발행됨` → one of 동기 / 발행 묶음 다시 생성 / 구현 승인 / 금지 후보 승인. The person confirms the phase once; the confirmation is `등급 0` because the state already decided it. In this attended skill no phase reads or writes run state — not the run ledger, not a manifest, not a halt record, not a pipeline sidecar. This seat holds no run id. The publish stage that follows these phases inside a run (`visual-publish-unattended`) reads halt records and writes its own under its own rules.

**CFI-2 — Account pinning stops, it never routes around.** Every phase that reaches Claude Design reads the account with `visual-config.sh account <document>` at four points: K0 at phase start (the `구현 승인` phase included), K1 immediately before every `Artifact`, `ArtifactComments` or `ArtifactData` call, K2 immediately after a publish (the account again, plus reading the returned URL back as its author), K3 every time a URL pinned in a link file is read (it must read as this account's artifact). The account it expects is this document's own: the helper reads the document's account record `<base>/docs/visual-account/{slug}.md` (and the migration records ahead of it), and a document no record names yet takes any account of the host allow list (`allow` lines and the `account` line of the host file). A verdict other than `일치`, or a K2/K3 author read that fails, stops the phase where it stands and tells the person the verdict, the log path the helper printed and the fix it printed — for a mismatch, run the same phase again in a seat logged in as the account it names. Never publish again under a new URL, never move to another seat, never write a field that records the attempt. The model the person uses on the canvas is not chosen, suggested or recorded here.

- `등급 2` K0's verdict `미지정` — a published document no account record names — is the one verdict this skill asks about. Run `visual-config.sh allowed`. With one to three addresses, AskUserQuestion with 옵션 one per address (its description: that this document's canvases are then expected under that account, and that the choice is the document's account record) / `중단`; on an address run `visual-config.sh assign <document> <address>`, report its output, and run K0 again. With none, or four or more, show the stop text the helper printed and stop.
- `등급 2` K0's verdict `불일치` whose output carries the line `이동 가능: 예` — a published document whose account record names another account than this seat's login, the login on the allow list, and on a host with a cc-lane inventory a lane logged in as the login — is the one mismatch this skill asks about, because moving the document to this login changes its canvas URLs and only the person decides that. AskUserQuestion with 옵션 `<the login's local part> 으로 이동` (its description: this document's canvases are published again under this login and their URLs change, the earlier canvases' open comments are carried into the next regeneration when this login can read them, and to have them read the person shares the earlier canvases from the earlier account first) / `중단`. On the move, run `visual-config.sh move <document> --login` and report its output. When it exits 0, go to **이동 국면** (Step 5) before the phase that was started. When it exits non-zero it did not write the account record — the `이동 가능` line already checked the lane, so the cause is one that came after it, such as the inventory or the record changing in between — so show its output, with the fix it printed, and stop as above: do not enter **이동 국면** and do not run it again in this invocation. `중단`, a `이동 가능: 아니오` line or no such line is the stop above. A K2 or K3 author read that fails is never asked about and stops as above.
- K0's verdict `일치` whose output carries the line `이동 대기: 이전 <local part>` — a move recorded outside a run or by an earlier invocation, not yet finished — goes to **이동 국면** right after K0 and before any K3, and does not run `move` again.
- **The move phase is the one exception to 「Never publish again under a new URL, never move to another seat」**: inside **이동 국면** alone this seat's login publishes each canvas under a new URL, and reads an earlier canvas's URL with `ArtifactComments` and `ArtifactData` read-only — K1 first, nothing published on it — and a K3 that reads a pinned URL as another account's artifact is the signal to publish its new canvas there, not a stop.

**CFI-3 — Only publish and sync move the comparison baseline.** The screen files, `support.js` and their pinned `**sha256**`·`**버전**`·`**동기 시각**`·`**런타임**` change only in 발행, 동기 and the publish step of 발행 묶음 다시 생성. Before overwriting, compare the current files against the pinned values and show any unrecorded move to the person. Sync and republish delete the `**구현 승인**` line in the same write, together with the `**문서 반영**` and `**어긋남 예외**` lines and the `### 설계 문서 어긋남` block.

**CFI-4 — `**구현 승인**` is written by the 구현 승인 phase and nothing else.** It is written only after K0 and K1 + K3 for every pinned URL succeeded in the same invocation, only on `발행됨`, never when `**스냅숏 형태**` is `초안`, never while an `external-ref`, `token-block` or `token-undefined` finding stands, and its input bundle is measured by `visual-check.sh bundle` — never computed here. The same write puts `**문서 반영**` right under it, after the drift block was shown and the person answered `승인`.

**CFI-5 — The review loop is capped at three rounds with a fresh reviewer each.** A round that yields no verdict counts as a failed round. After the third failed round the phase stops and asks (`contract.md` §3 and Step 3 below). Authors and reviewers are read-only subagents; the parent writes every file, and rejects an edit pair whose id is not on that round's fix list.

**CFI-6 — Host files are written by `seed` and `append` only.** The ban list grows only by a candidate the person approved item by item, passed verbatim to `visual-config.sh append`. Nothing in this skill edits a host file with the file-edit tools.

## Step 0: Tool loading

- `ToolSearch("select:AskUserQuestion,mcp__cc-cmds__question_form")` — before Step 1. **Before calling AskUserQuestion, Read `${CLAUDE_SKILL_DIR}/../_common/askuserquestion.md`** and apply its hard constraints to every question this skill asks.
- `ToolSearch("select:Artifact,ArtifactComments,ArtifactData")` — at the start of 발행, 동기, 발행 묶음 다시 생성 and 구현 승인. A missing schema is the publish contract's preflight failure (Step 4).
- `Agent` is built-in. Authors and reviewers are spawned with it, read-only, with the `model` from Step 1's model table.

The question points below carry their judgment grade (`${CLAUDE_SKILL_DIR}/../_common/judgment-grade.md`).

## Step 1: Resolve

1. The first `.md` token of `$ARGUMENTS` is the design document. Derive the document key, `{slug}` and `<base>` per `${CLAUDE_SKILL_DIR}/references/sidecar.md` §1, from the document's own directory.
2. Read the sidecar `<base>/docs/visual/{slug}.md` if it exists. Its machine header must be `cc-visual v1` and its `owner-doc=` must equal the document key; otherwise stop and say which — it belongs to another document whose slug folds to the same name, and this skill does not write over it.
3. Read `<base>/docs/visual-system/system.md` if it exists and check `owner-repo=` per `sidecar.md` §3. A mismatch or an absent field means the repository has no design system this skill may use; say so.
4. Run `visual-config.sh models` and keep the table it prints (`contract.md` §6). Report any line it wrote to stderr.
5. If the host ban list `${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/visual-bans` does not exist, run `visual-config.sh seed` once and report it — this is the first use. Then run `visual-config.sh bans` into a temporary file outside the tree; that file is this invocation's ban list.

## Step 2: Choose and announce the phase

- `등급 0` Confirm the phase CFI-1 picked with one AskUserQuestion, 옵션 `<국면> 진행 ← 추천` / `중단`. When the sidecar is `발행됨`, this is instead the choice below.
- `등급 2` On `발행됨`, AskUserQuestion with 옵션 `동기` / `발행 묶음 다시 생성` / `구현 승인` / `금지 후보 승인` (the last only when the sidecar has a `### 금지 후보` line) / `중단`. Each option's description says what it moves: sync and republish move the baseline and delete `**구현 승인**` with its `**문서 반영**` and `**어긋남 예외**` lines and drift block; 구현 승인 writes that line and reflects the approved wording into the design document; candidate approval writes the host ban list.

At the start of every phase that generates or polishes locally, tell the person that the local authors run on this seat's account and use its usage.

## Step 3: 생성 / 생성 이어 하기

**Direction.**

- 생성 (no sidecar): there is no run to inherit, so no record is looked up. `등급 2` Ask the direction with AskUserQuestion — 옵션 `방향을 적는다` / `레포 디자인 시스템만 따른다` / `중단` — and ask for the screen list when the document does not enumerate its screens. The answers are this invocation's direction.
- 이어 하기 (`로컬 초안`): read the record the sidecar's `**기록**` names. Use its `## 시각 방향` only when the file's sha256 equals the field and its version token is `cc-run-interview v3`; otherwise do not use it and ask the direction as above. Carry over the earlier rounds' screens and the `**검토**` count.

**Design system.** With a usable `system.md` (Step 1.3) read `tokens.css`·`tokens.md` and its `**금지 해제**` lines. Without one, generate it: spawn a `ds-generate` author (`contract.md` §6, file-block envelope) for `tokens.css`, `tokens.md` and `system.html`, and write `system.md` with `**출처**: 신규` and `**아티팩트**: (미발행)`.

**Screens.** Spawn a `screen-generate` author per screen with the document, the direction, the tokens and `contract.md` §2; fill each returned screen's token block with the bytes of `tokens.css` (`contract.md` §7, 토큰 블록 채우기) before writing the file block to `docs/visual/{slug}.<id>.html` atomically. Write the sidecar as `로컬 초안` with the fields of `sidecar.md` §2, its `**설계 문서 구속 다이제스트**` the value `visual-check.sh pin <document>` prints: `pin` writes the binding copy `<base>/docs/visual/binding/{slug}.txt` and prints that copy's digest. When `pin` exits 2 it prints no digest; write no sidecar and show the person its error line.

**Review loop** (CFI-5), per round:

1. Render each screen with `visual-capture.sh ref <screen> --out <mktemp -d outside the tree>`. Where it reports `비교 안 함`, review from the HTML and set `**검토 렌더**: 불가(환경)`.
2. Run `visual-check.sh scan <screens> --bans <Step 1.5 list> [--lifts <system.md>] --tokens <base>/docs/visual-system/tokens.css`.
3. Spawn a fresh reviewer with `contract.md` §3, the screens, the renders, the scan output and the ban list's `판단` items. The verdict is the structural rule of §3, never the reviewer's opinion.
4. Record each reviewer candidate under `### 금지 후보`.
5. `ACCEPT` → set `**상태**: 검토 통과`, update `**검토**`, remove the render directory and go to Step 4 only if the person asks; otherwise end with the next-step line `/cc-cmds:visual <문서>` (발행).
6. `REJECT` → build the fix list and polish it per `contract.md` §7, write the `**다듬기**` line, next round.

- `등급 2` After the third failed round, AskUserQuestion with 옵션 `방향을 바꿔 다시 생성` / `로컬 초안으로 둔다` / `중단`, showing the last round's findings. The sidecar stays `로컬 초안` unless the person chooses otherwise.

## Step 4: 발행 (`검토 통과`)

The publish contract has five parts.

- **(a) Preflight.** The Artifact tools loaded (Step 0) and a claude.ai login present. Either missing → stop with an explicit message naming which. Then K0.
- **(b) Success is a returned URL.** K1, then create the Design artifact from the screen files (one artboard per screen, each file as written). A call that returns no URL is a failure; say so and stop. K2 on the returned URL. If K2 fails, the publish has already happened: write nothing locally, leave the sidecar `검토 통과`, and show the orphan URL with the two local parts the helper printed. Do not delete the orphan and do not reuse it — the next run in the pinned seat is a new first publish. On a first publish only, after K2 succeeds and before (c), run `visual-config.sh record <document>`: it writes the document's account record with the logged-in account, or says it already stands. A `record` that fails is a K2 failure — the sidecar stays `검토 통과` and the orphan URL is reported the same way. A republish of an already published document does not run `record`.
- **(c) Pull back and pin.** K1, then read each screen back through its URL and overwrite the local screen file with that source; pin `**아티팩트**`·`**버전**`·`**sha256**`·`**동기 시각**` and `**스냅숏 형태**`. In the same read take the canvas type file `artifact-type/dc-runtime.js` and place it as `docs/visual/support.js`, pinning `**런타임**`.
    - `등급 2` If the received bytes differ from an existing `support.js`, AskUserQuestion before overwriting — 옵션 `덮고 재고정` / `덮지 않는다` / `중단` — showing every other sidecar that pins `**런타임**` and the two type releases, then the output of `visual-check.sh runtime-users <design document>` verbatim — the documents whose screens call the runtime, each with its approval verdict and the runs that lean on it; those whose verdict starts with `승인 유효` or `승인 보류` become void by this overwrite — and the sha256 of the existing `support.js`, the value being replaced. This moves other documents' baselines, so it is a risk acceptance. `덮고 재고정` re-pins those sidecars' `**런타임**` in the same write and reports the list.
    - **Append the replaced value to the history before overwriting.** Only when an existing `support.js` is there and the received bytes differ (a first placement writes no history), `덮고 재고정` first appends the existing `support.js`'s sha256 as one line to `<base>/docs/visual/support.history` — the same-directory temp file → rename, re-reading the history just before the rename and writing the union of its lines and the new one. `<base>` is the one `visual-check.sh` reads it from (§1 of `references/sidecar.md`). Overwrite `support.js` only after that rename has landed; when the history write fails, do not overwrite, and report the failure to the person with this document's `**스냅숏 형태**` left at `초안`. A write that lands between the re-read and the rename can still drop a line — a known limit, like this skill's reflection step taking no `lockf`. `덮지 않는다` leaves this document's `**스냅숏 형태**` at `초안` and emits no paste block.
- **(d) Baseline.** Only publish and sync move it (CFI-3) — including a shared-runtime change another document's publish makes, which that seat re-pins under (c).
- **(e) One unattended twin.** Outside a run, publishing and syncing are never done by a stage. Inside a run whose plan carries an `S2P` step, `visual-publish-unattended` Reads these phase definitions and runs them, putting every question of this file to a person through its halt records.

When `system.md` is `**출처**: 신규` and `**아티팩트**: (미발행)`, the publish phase also creates the Design System artifact from the token list of `contract.md` §1 (`project/tokens.json`) and pins its URL in `system.md`; the canvas carries the same list as `project/ds/<folder>/tokens.json`. Inside a run whose plan carries an `S2P` step, a design system the unattended generation stage made new goes before a person before any screen is made on it, so the publish stage creates that artifact by itself, without screens, and takes the person's confirmation through its own halt records; this attended phase does not read or write the `**확인**` line of `system.md` and behaves as written here whatever that line says. DesignSync is not driven from here — its tool limits it to a user-started `/design-sync`; for a React design system, suggest `/design-sync` and stop there.

Set `**상태**: 발행됨` and emit the paste block (Step 6).

## Step 5: `발행됨`

**동기.** K0, then for each pinned URL K1 + K3. Read the artifact's open comments with `ArtifactComments` and show them, then pull each screen back as in Step 4 (c), comparing first against the pinned values (CFI-3). Delete `**구현 승인**`, the `**문서 반영**` and `**어긋남 예외**` lines and the `### 설계 문서 어긋남` block in the same write and say so.

**발행 묶음 다시 생성.** Run Step 3's generation and review in a temporary directory outside the tree; the screen files are not touched. On `ACCEPT`, publish as a new version of the same artifact (K1, K2 on the same URL) and pull back as in Step 4 (c); the sidecar stays `발행됨` and `**구현 승인**` is deleted with the `**문서 반영**` and `**어긋남 예외**` lines and the `### 설계 문서 어긋남` block. On failure the screen files and the sidecar stay as they were. **Old comments from a move are input once.** Before generating, look in `<base>/docs/visual-move/` for each screen's comment copy `{slug}.코멘트.<화면 id>.txt` and marker `{slug}.못읽음.<화면 id>.txt`. A marker → retry the read its line names (K1, `ArtifactComments` on its `이전` URL, read-only); read → write the copy when there is a comment and remove the marker; still not read → `등급 2` AskUserQuestion with 옵션 `공유 뒤 다시 읽기` (share the earlier canvas from the earlier account with this login, then this read is tried again) / `옛 코멘트 없이 수정` (regenerate without those comments) / `중단`, and on `옛 코멘트 없이 수정` the marker is removed once the regenerated screen is published. A copy → generation input beside the person's request, removed with `rm` once the new version is published and pulled back. A failed round leaves both in place.

**이동 국면.** The phase a move runs — chosen at K0 (CFI-2) or found pending by `이동 대기`. It follows the Migration branch of `${CLAUDE_SKILL_DIR}/../visual-publish-unattended/SKILL.md` (heading `## Migration branch`) for its per-canvas steps under the cause `이동` — the order of canvases, securing the design system canvas, the K3 probe of each pinned screen URL, the publish and pins of its sub-steps 2 and 3, the read of each earlier canvas with the comment copy and `못읽음` marker of its sub-step 5, and the migration notice — with these differences:

- The progress file is `<base>/docs/visual-move/{slug}.md`, beside the account record's base, in that branch's line form; the comment copies and markers sit beside it. It has no serial and no header line beyond the branch's own. At the phase's start, when no progress file exists, remove every comment copy and marker of this document left there: an earlier move's copies that no regeneration consumed belong to canvases this move replaces.
- Where that branch halts, this phase tells the person and asks (`등급 2`) or stops as this file's CFI-2 says; nothing is written to a run directory, and no gate writes a migration record here.
- Re-entry: when `account` prints `이동 대기` and the progress file exists, continue with its unfinished canvases. A screen line whose tail reads `· 코멘트 못 읽음` is not finished here, though that branch counts it done: read its earlier canvas again as sub-step 5 does (K1, then `ArtifactComments` and `ArtifactData` on its `이전` URL, read-only), and in one rewrite of the progress file replace the line's `· 코멘트 …` and `· 직접 편집 …` pieces with what this read gives. When the comments are read, write the comment copy when there is at least one and remove that screen's `못읽음` marker; when they still are not, rewrite the marker with the new line. This is how `공유 뒤 다시 읽기` below is carried out.
- When every line is complete: a screen whose comments read `못 읽음` → do not run `moved` and regenerate nothing; `등급 2` AskUserQuestion with 옵션 `공유 뒤 다시 읽기` (share the earlier canvas from the earlier account with this login; the progress file and `**이동**: 대기` stay, and the next invocation reads that screen again) / `옛 코멘트 없이 수정` (the move is finished without those comments; the notice names the screens) / `중단`. Otherwise, or on `옛 코멘트 없이 수정`, run `visual-config.sh moved <document>`, report its output — it removes the progress file and keeps the copies and markers for the next 발행 묶음 다시 생성 — and show the migration notice. Then go on with the phase the person started.

**구현 승인.** In this order, in one invocation:

1. K0.
2. K1 + K3 for every pinned URL. If the bytes read differ from the screen file, show the move as sync does and pull it back first.
3. `**스냅숏 형태**` is `초안` → refuse, and say that the runtime question of Step 4 (c) left it there.
4. `visual-check.sh scan <screens> --bans <Step 1.5 list> --lifts <system.md> --tokens <base>/docs/visual-system/tokens.css`. Any `external-ref`, `token-block` or `token-undefined` finding → refuse. Show the remaining findings grouped by rule id.
    - `등급 2` AskUserQuestion for the acceptance set — 옵션 one per rule id found (multi-select) / `수용하지 않는다` / `중단` — saying that an accepted id lets the implementation take those findings as they are. With findings left that the person does not accept, do not write the line; say what to fix and that this phase can be run again.
5. **The drift block.** Compare each screen's wording and structure with the design document's binding sections and write the sidecar's `### 설계 문서 어긋남` block (`sidecar.md` §2): one line per difference, `- <화면 id> · <문서 절 제목 축자> · 「<문서 문면 축자>」 → 「<화면 문면>」`, `→ (삭제)` or `「(없음)」 → …` as the grammar gives, or the one line `없음`. Sample data is not wording. Run `visual-check.sh drift <document>`; on exit 2 correct the printed lines and measure again. Show the block's lines to the person. Then run `visual-check.sh drift-disposition <document>` — without the run arguments, so it does not judge a screen-less slice's wording — and show, after the block, one line for each drift line it does not print as `수정가능`: `줄 <k> — <화면 id> · <문서 절 제목 축자> — 문서대로 구현됩니다 — <사유>` for `금지 절 — …` and `화면 없는 슬라이스 문면 — …` (the reason the disposition's text after its first ` — `, as the unattended record shows it), and `줄 <k> — <화면 id> · <문서 절 제목 축자> — 요구 결정 절에 반영되며 대체된 문장이 남습니다` for `요구 결정 절`. The lines it prints as `수정가능` or `요구 결정 절` are the exception candidates of 6. When it exits non-zero, show its first output line, mark no line, and take every line as a candidate.
6. `등급 2` AskUserQuestion — 옵션 `승인` / `중단` — saying that `승인` writes the approval and, when the block lists a difference, decides every line in one answer and brings the lines into the design document in this same call under `${CLAUDE_SKILL_DIR}/../_common/approval-reflection.md`: each line is written as the screen has it, except the lines marked 「문서대로 구현됩니다」 and the lines the person keeps next, which are built as the document has them; a line marked for the requirement-decision section goes in with the sentence it replaces kept beside it. To have a marked line follow the screen, answer `중단`, fix the screens and publish again.
    - `등급 2` On `승인` with one candidate or more, ask which lines stay as the document has them before writing anything. With three candidates or fewer, AskUserQuestion (multiSelect) — 옵션 one `줄 <k>` per candidate, its description the drift line, and last `고를 줄 없음`; with more, show the candidates as `줄 <k> — <drift line>` lines and then ask for the numbers as plain input, 「문서대로 둘 줄 번호(쉼표로, 없으면 없음)」. Read the answer by `${CLAUDE_SKILL_DIR}/../_common/approval-reflection.md` 's rule for kept-line answers, the one rule every surface that takes kept lines shares: an empty, mixed or unreadable answer is asked again, saying why, and only `고를 줄 없음` alone, or `없음`, means no exception.

    On `승인`, once the kept lines read cleanly, measure `visual-check.sh bundle <document>` and the sha256 of the host ban list file, then write in one write `**구현 승인**: <now, ISO8601 UTC> — 입력 묶음 <bundle> — 금지 목록 <sha256> — 기계 검사 수용 <ids | 없음>` and right under it `**문서 반영**: 대기 — 어긋남 <n>건` when the block lists differences, or `**문서 반영**: 불요` when it reads `없음` — no tail on either (`sidecar.md` §2) — and, when there was a candidate, right under `**문서 반영**` the line `**어긋남 예외**: 줄 <k>, 줄 <k>` naming the kept lines in block order, or `**어긋남 예외**: 없음`. On `불요` skip 7 and 8.
7. **Reflect.** Read `${CLAUDE_SKILL_DIR}/../_common/approval-reflection.md` and edit the design document by it, in this call: the sections it may change, its order of a line's disposition with the `**어긋남 예외**` line as the exception list, one working copy, the document's `shasum -a 256` compared before taking the copy and again right before publishing — a difference stops the reflection with the sidecar as it is and writes no `실패`. A line the reflection cannot write — a forbidden section, a line that cannot be applied, a colliding sentence in a forbidden section — is kept as the document has it and named in the reflection record, so this step asks nothing more and writes no `실패`. Do not reflect while an unattended run is alive on this document — that run's re-convergence is this document's reflection; say so, name the run id, and stop before this step edits anything, with the sidecar as step 6 left it. Alive is one signal: among the authorization records under `<base>/docs/pipeline-grant/` whose header `owner-doc=` is this document's key, the latest `## 인가 <run-id>` block names the run, and that run is alive while its run directory `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/<run-id>` holds no `done` file yet. An abandoned run with no `done` reads as alive too; whether to end it is the person's call. This phase takes no `lockf` of the unattended side — a known limit. The sidecar's ` — 사람 답` tail is not this test: an ended run leaves it standing, and this phase writes none. A tail from a run that has ended does not stop this step. Write the reflection record `<base>/docs/visual/reflection/{slug}.md` as that file's `## 반영 기록` gives it.
8. On success rewrite `**문서 반영**` to `완료 — 문서 sha256 <사후 64 hex>` and `**설계 문서 구속 다이제스트**` to what `visual-check.sh pin <document>` prints over the published document — `pin` writes the binding copy beside the digest — in one sidecar write. When `pin` exits 2 it prints no digest: write no sidecar, show the person its error line, and say that the reflection was published and this phase can be run again to write the sidecar. When every line is kept, nothing is published and the line reads `완료` with the document's hash as it stands. Report the kept lines with their reasons. This phase writes no `실패` line: a sidecar reading `실패` is one an earlier reflection left, and calling this phase again reflects it from 7.
9. Confirm with `visual-check.sh approval <document>` — after 8, or after 6 on `불요` — and report its line: `승인 유효` after `완료` or `불요`; `승인 보류 — 설계 문서 반영 실패 — <사유>` reads a `실패` an earlier reflection left.

**Called again on a `대기` or `실패` sidecar.** After K0, run `visual-check.sh approval <document>`. Only when it prints a `승인 보류` line, skip 2–6 and go on from 7: the approval and the block already stand, and the predicate's own checks already saw that the input bundle is the same. Right before 7, run `visual-check.sh drift <document>` again; exit 2 prints the lines `approval-reflection.md` calls lines that cannot be applied, which 7 keeps as the document has them. `**구현 승인**` and `**어긋남 예외**` are not written again; a sidecar with no `**어긋남 예외**` line keeps no line.

After writing, tell the person: if an autopilot run is waiting on these screens, answer its seat question with `승인` (or tell it to continue). A run whose plan carries an `S2P` step for this document does not adopt a line written by this phase: its approval comes through that step's `시각-판정` halt record, answered `승인` by a person, and the run adopts only a line whose ` — 사람 답 <파일>` tail names that record. While that run's design system still waits on a person's confirmation, the run's own checks read the approval as void; `visual-check.sh approval` here does not, and this seat's approval stands as written.

**금지 후보 승인.** For each line under `### 금지 후보`, show the id, kind, description, pattern and source screen.

- `등급 2` AskUserQuestion per candidate — 옵션 `승인` / `거절` / `나중에` — and for `승인` pass the line verbatim to `visual-config.sh append` and report its output. Remove approved and rejected lines from the sidecar; keep `나중에`.

## Step 6: The paste block

Only on `발행됨`, and never when `**스냅숏 형태**` is `초안`, emit a `## 시각 정합 기준` block for the person to paste into the design document — this skill never writes it there:

```
## 시각 정합 기준

- 프로토타입 SOT: docs/visual/{slug}.<id>.html (support.js 와 함께 렌더)
- 렌더 힌트: <선언된 뷰포트, 테마>
- 대상 화면:
  - <화면 id> → docs/visual/{slug}.<id>.html
```

**Warn with the block.** Once pasted, an unattended implementation of this document stops at the marker. If the sidecar's `**기록**` names a run, tell the person to paste the block only after that run's unattended screen slices are done, and name the run id from the record path.

## Constraints

- Writes are limited to `<base>/docs/visual/` (this document's sidecar, its screen files, `support.js`, the runtime history `support.history` Step 4 (c) appends to, the other sidecars Step 4 (c) re-pins and the binding copy `<base>/docs/visual/binding/{slug}.txt` that `visual-check.sh pin` writes), `<base>/docs/visual-system/`, the reflection record `<base>/docs/visual/reflection/{slug}.md` and the design document in the 구현 승인 phase's reflection alone, temporary directories outside the tree, the host ban list through `visual-config.sh`, and the document's account record `<base>/docs/visual-account/{slug}.md` through `visual-config.sh record`, `visual-config.sh assign`, `visual-config.sh move` and `visual-config.sh moved` alone, and the move phase's `<base>/docs/visual-move/` — its progress file `{slug}.md`, the comment copies `{slug}.코멘트.<화면 id>.txt` and the markers `{slug}.못읽음.<화면 id>.txt` — which 이동 국면 and 발행 묶음 다시 생성 write and remove. Every link-file and extract write is the same-directory temp file → rename of `../_common/sidecar.md`. Nothing here is staged or committed.
- Token values are never normalized; theme wrappers are kept verbatim (`contract.md` §1).
- Never write the design document, except the 구현 승인 phase's reflection of the approved wording under `../_common/approval-reflection.md`. The paste block is emitted, not written.
- Never reach a notification surface: no `PushNotification`, no `notify.sh`, no `terminal-notifier`.
- **Deferred tool loading**: AskUserQuestion and the Artifact tools are deferred and must be loaded by Step 0 before use.

Document: $ARGUMENTS
