// 질문지 서브 mod. 모델이 mcp__cc-cmds__question_form 으로 여러 질문을 한 장의 패널로
// 묻고, 사람이 제출하면 답 묶음을 플러그인 출처의 새 프롬프트로 보내고 패널을 닫는다.
// 훅 안에서 사람을 기다리지 않는다 — 도구는 열기만 하고 턴을 끝내게 하며, 답은 누름
// 처리기가 낸다. `$` 는 import 너머로 넘어가지 않으므로 `$` 를 쓰는 함수는 모두 이 파일에 둔다.
import { atom, read, update } from 'claude-code'
import type { Hook, Register } from 'claude-code'

import { anyMarked } from '../pipeline-marks'
import { bannerCall, returnCall } from './banner'
import { bundleText, counts, draftOf, mimicsHeader, mintFormId } from './bundle'
import type { FormStatus } from './bundle'
import { SUBMIT_KEY, arrowTarget, landingKey, layoutRows, openEditorKey, paneSize, revealKeys } from './layout'
import { drawForm } from './render'
import type { FormHandlers } from './render'
import {
  INPUT_SCHEMA,
  NO_FORM_TOAST,
  PANE_ID,
  STAMP,
  TOOL_DESCRIPTION,
  TOOL_NAME,
  busyResult,
  contextLine,
  formTitle,
  openResult,
  sentToast,
  statusLine,
  unavailableResult,
} from './spec'
import type { FormInput } from './spec'
import {
  advance,
  cancel,
  carryDrafts,
  choose,
  closeEditor,
  commitText,
  decideCall,
  expired,
  isOpen,
  jump,
  openEditor,
  openRecord,
  personClose,
  placed,
  reopen,
  restorable,
  retreat,
  submit,
  typeText,
} from './transitions'
import type { FormEditor, FormRecord, Move } from './transitions'
import { normalizeForm, repairForm, validateForm } from './validate'

type Dollar = Parameters<Hook<'session.start'>>[0]

const recordAtom = atom({ plugin: 'cc-cmds', key: 'questionForm.record' } as const, null as FormRecord | null)
const lastOriginAtom = atom({ plugin: 'cc-cmds', key: 'questionForm.lastPersonOrigin' } as const, null as string | null)
const focusedAtom = atom({ plugin: 'cc-cmds', key: 'questionForm.focusedElement' } as const, null as string | null)

const STORE_PREFIX = 'questionForm.open.'

// 마지막으로 그린 패널 본문의 칸 수. 크기를 잴 때 줄이 감기는 폭으로 쓴다. 그리는 중에는
// 상태를 쓸 수 없으므로 모듈 변수에 둔다 — 틀려도 크기 요청이 조금 어긋날 뿐이다.
let lastBodyColumns = 80

// 머리줄을 흉내 낸 프롬프트 가운데 이 플러그인의 제출이 아닌 것에 도장을 단다.
const needsStamp = (e: { text: string; origin: { kind: string; name?: unknown } }) =>
  mimicsHeader(e.text) && !(e.origin.kind === 'plugin' && e.origin.name === 'cc-cmds')

// 도구 호출이 상태를 쓰기 전의 기록. .catch 가 이 호출이 만든 것을 되돌릴 때 읽는다.
const before = new Map<string, FormRecord | null>()

// 표지 다섯을 리터럴로 읽는다. 셸 쪽 라우터 술어(넷)의 엄격한 상위 집합이다.
async function pipelineMarked($: Dollar): Promise<boolean> {
  return anyMarked([
    await $.env.get('CC_PIPELINE_SEGMENT'),
    await $.env.get('CC_PIPELINE_STAGE_ID'),
    await $.env.get('CC_PIPELINE_SHIFT_ID'),
    await $.env.get('CC_PIPELINE_RUN_ID'),
    await $.env.get('CC_PIPELINE_REENTRY'),
  ])
}

// 프로세스를 넘는 보관: 열린 기록만 세션 id 아래에 두고, 아니면 지운다. 키는 기록을 연
// 세션의 것이고, 기록이 없으면 sessionId 를, 그것도 없으면 지금 세션을 쓴다. 보관 실패는
// 질문지 자체를 막지 않는다.
async function mirror($: Dollar, rec: FormRecord | null, sessionId?: string) {
  try {
    const key = STORE_PREFIX + (rec?.sessionId ?? sessionId ?? (await $.session.id()))
    if (isOpen(rec ?? undefined)) await $.store.set(key, rec)
    else await $.store.delete(key)
  } catch {
    // 보관은 덤이다.
  }
}

async function writeRecord($: Dollar, rec: FormRecord | null) {
  await update($, recordAtom, () => rec)
  await mirror($, rec)
}

// 열린 기록이 바뀌는 자리에서 포커스 값을 그 기록의 착지 key 로 맞추고, 열린 기록이 없으면
// 비운다. 앞 질문지의 key 가 남아 ↑/↓ 가 엉뚱한 자리부터 세지 않게 한다.
async function landFocus($: Dollar, rec: FormRecord | null) {
  try {
    await update($, focusedAtom, () => (rec && isOpen(rec) ? landingKey(rec) : null))
  } catch {
    // 미리보기와 ↑/↓ 의 출발점만 어긋난다.
  }
}

// 포커스가 key 로 옮겨진 뒤: key 를 적고, 그 key 로 다시 그린 줄 모형에서 그 항목을
// 보이게 한다. 적은 뒤에 부르는 것은 미리보기 줄이 생기거나 사라진 트리에서 찾게 하려는 것이다.
async function follow($: Dollar, key: string) {
  await update($, focusedAtom, () => key)
  const rec = await read($, recordAtom)
  if (!rec || !isOpen(rec)) return
  for (const target of revealKeys(layoutRows(rec, key), key)) {
    try {
      await $.ui.scroll({ to: { key: target }, in: PANE_ID, block: 'nearest' })
    } catch {
      // 보이게 하기는 덤이다.
    }
  }
}

// 사람이 포커스를 열린 입력칸이 아닌 곳으로 옮겼으면 그 칸을 닫는다. 친 글은 이미 답에
// 적혀 있으므로, 칸이 내려간 자리에서 위 줄이 전체 글을 한 번만 보인다(엔진은 포커스 없는
// Input 을 한 줄로 잘라 그려 같은 글이 두 번 보였다). 다시 열면 그 글이 씨앗이다.
// 직전 포커스 값과 견주지 않는다 — 그 값이 실제 고리와 어긋나도 칸은 닫혀야 한다.
async function leaveEditor($: Dollar, element: string | undefined) {
  const rec = await read($, recordAtom)
  const open = rec && isOpen(rec) ? openEditorKey(rec) : undefined
  if (open === undefined || open === element) return
  await change($, r => ({ record: openEditorKey(r) === open ? closeEditor(r) : r }))
}

// 패널을 열 때 함께 주는 제목과 크기. 크기는 지금 보이는 줄에서 잰다.
type Frame = { title: string; rows: number; columns: number }

function frameOf(rec: FormRecord): Frame {
  const { answered, total } = counts(rec.form, rec.drafts)
  return { title: formTitle(rec.form.title, answered, total), ...paneSize(rec, lastBodyColumns) }
}

const sameFrame = (a: Frame, b: Frame) => a.title === b.title && a.rows === b.rows && a.columns === b.columns

const openPane = ($: Dollar, rec: FormRecord, focus?: true) =>
  $.ui.open({ id: PANE_ID, ...frameOf(rec), ...(focus ? { focus } : {}) })

const statusOf = (rec: FormRecord) => {
  const { answered, total } = counts(rec.form, rec.drafts)
  return statusLine(answered, total)
}

// 새로 연 질문지의 배너. 실패는 삼킨다 — 배너가 실패해도 질문지는 열린다.
async function banner($: Dollar, form: FormInput, formId: string) {
  try {
    const call = bannerCall($.plugin.root, await $.session.id(), form, formId)
    await $.process.run(call.argv, { stdin: call.stdin, env: call.env, timeoutMs: call.timeoutMs })
  } catch {
    // 배너 없이 연다.
  }
}

// 답이 배달된 질문지의 돌아옴: 이 질문지가 바꿔 쓴 런의 승인 배너를 닫는다. 승인 칸에
// 이어지는 질문지는 질문이 하나인 것뿐이라(훅의 승인 연결 조건) 질문이 둘 이상이면 훅을
// 부르지 않는다 — 불러도 닫을 칸이 없다. 실패는 삼킨다 — 돌아옴이 실패해도 배달 결과는
// 그대로다.
async function returned($: Dollar, form: FormInput, formId: string, sessionId: string) {
  if (form.questions.length !== 1) return
  try {
    const call = returnCall($.plugin.root, sessionId, form, formId)
    await $.process.run(call.argv, { stdin: call.stdin, env: call.env, timeoutMs: call.timeoutMs })
  } catch {
    // 승인 배너는 게이트가 승인을 닫을 때 닫힌다.
  }
}

// 다시 불러온 뒤나 프로세스를 넘어 되살린 질문지를 요청 없이 다시 연다. 배치 문턱에
// 못 미치면 그려지지 않으므로 상태 줄을 띄운다.
async function reshow($: Dollar, rec: FormRecord) {
  const opened = await openPane($, rec)
  const next = placed(rec, opened.isPlaced)
  await writeRecord($, next)
  await landFocus($, next)
  await $.ui.status(next.hidden ? statusOf(next) : undefined)
}

// 이 세션이 연 기록만 되살린다. 다른 세션의 기록은 상태에서 내리고, 그 보관 키는 그
// 세션으로 돌아올 때를 위해 남긴다. 7일이 지난 보관은 이 세션의 것이어도 지운다.
async function restore($: Dollar) {
  const sid = await $.session.id()
  const now = await $.clock.now()
  const held = restorable((await read($, recordAtom)) ?? undefined, sid)
  if (!held) {
    await update($, recordAtom, r => (isOpen(r ?? undefined) ? null : r))
    await landFocus($, null)
  }
  let show = held
  for (const key of await $.store.keys()) {
    if (!key.startsWith(STORE_PREFIX)) continue
    const stored = (await $.store.get(key)) as FormRecord | undefined
    if (key === STORE_PREFIX + sid) {
      if (held) continue
      show = restorable(stored, sid, now)
      if (!show) await $.store.delete(key)
    } else if (!stored || expired(stored, now)) {
      await $.store.delete(key)
    }
  }
  if (show) await reshow($, show)
}

// 프로세스 안 /resume 으로 앞 대화에 돌아오면 session.start 가 오지 않아 restore 가 돌지
// 않는다. 그래서 사람이 그 대화에서 프롬프트나 /question-form 을 칠 때, 메모리에 기록이
// 없으면 지금 세션의 보관을 되살린다. 7일이 지난 보관은 되살리지 않고 지운다.
async function rejoin($: Dollar) {
  if ((await read($, recordAtom)) !== null) return
  const sid = await $.session.id()
  const key = STORE_PREFIX + sid
  const stored = (await $.store.get(key)) as FormRecord | undefined
  if (!stored) return
  const alive = restorable(stored, sid, await $.clock.now())
  if (alive) await reshow($, alive)
  else await $.store.delete(key)
}

// 묶음을 내는 결과: 기록을 소비했는지와, 소비했으면 낸 텍스트. 엔진이 제출을 받지 않았으면
// (훅의 거부, 서 있는 Stop, 호스트 한도) dropped 에 그 사유가 있다 — 묶음은 대화에 들어가지
// 않았고, 소비한 기록은 비어 있는 자리에 한해 소비 전의 열린 기록으로 되돌려 두었다.
export type Delivery = { consumed: true; text: string; dropped?: string } | { consumed: false }

// 묶음을 내는 공통 경로: CAS 로 기록을 소비한 쪽만 제출한다. 엔진이 묶음을 받았으면 패널을
// 닫고 기록을 버린 뒤(답은 묶음이 들고 가고, 다음 질문지는 새로 열린다) 질문이 하나인
// 질문지면 돌아옴 훅을 한 번 불러 이 질문지가 바꿔 쓴 승인 배너를 닫는다 — 제출과 취소
// 모두다. 엔진이 드롭했으면
// 패널과 상태 줄을 그대로 두고 보냈다는 토스트도 띄우지 않으며, 그 사이 새 기록이 들어서지
// 않았을 때만 소비 전의 열린 기록과 그 보관을 되살린다 — 사람이 같은 질문지에 손으로 답할 수
// 있고, 원격 답은 다음 틱에 같은 질문지를 다시 겨눌 수 있다. 소비 전에 거울을 지우는 것은
// 제출이 지나는 프롬프트 훅의 rejoin 이 지워질 보관을 되살리지 않게 하려는 것이다. take 는
// 열린 기록을 받아 소비한 기록(제출이나 취소 단계)을 돌려주거나, 소비하지 않으면 undefined 다.
// tail 은 묶음 뒤에 그대로 붙여 함께 제출하는 꼬리다(원격 텍스트 답의 표지 줄).
async function deliver(
  $: Dollar,
  status: FormStatus,
  take: (r: FormRecord | undefined) => FormRecord | undefined,
  tail?: string,
): Promise<Delivery> {
  let held: FormRecord | undefined
  let taken: FormRecord | undefined
  await update($, recordAtom, r => {
    held = r ?? undefined
    taken = take(held)
    return taken ? null : r
  })
  if (!taken || !held) return { consumed: false }
  const done = taken
  const text = bundleText(done.id, status, done.form, done.drafts) + (tail ?? '')
  await landFocus($, null)
  await mirror($, null, done.sessionId)
  const sent = await $.prompt.submit({ text })
  const dropped = sent?.drop
  if (dropped !== undefined) {
    await putBack($, held)

    return { consumed: true, text, dropped }
  }
  await $.ui.status(undefined)
  await $.ui.close({ id: PANE_ID })
  if (status === '제출') {
    const { answered, total } = counts(done.form, done.drafts)
    await $.ui.toast(sentToast(answered, total))
  }
  await returned($, done.form, done.id, done.sessionId)

  return { consumed: true, text }
}

// 드롭된 제출 뒤: 기록 자리가 비어 있을 때만 소비 전의 열린 기록을 다시 넣는다. 그 사이 다른
// 기록이 들어섰으면(새 질문지 호출) 그것을 덮지 않는다. 되살렸으면 보관과 포커스도 맞춘다.
async function putBack($: Dollar, rec: FormRecord) {
  let restored = false
  await update($, recordAtom, r => {
    if (r !== null) return r
    restored = true
    return rec
  })
  if (!restored) return
  await mirror($, rec)
  await landFocus($, rec)
}

const finish = ($: Dollar, status: FormStatus) =>
  deliver($, status, r => (status === '제출' ? submit(r) : cancel(r)))

// 질문지에 사람이 남긴 것이 하나라도 있는가: 어느 질문이든 고른 선택지, 자유 입력, 메모.
const hasDraft = (rec: FormRecord) =>
  rec.form.questions.some(q => {
    const d = draftOf(rec.drafts, q.id)
    return d.selected.length > 0 || d.other !== '' || d.note !== ''
  })

// 원격 답이 대상으로 삼는 열린 질문지. 이 세션이 연 열린 기록만 내놓는다 — 다른 세션의
// 기록이나 닫힌 기록이면 null 이다. 질문마다 종류와 기타 입력 허용 여부를 배너 인자와 같은
// 계산으로 싣는다 — 이음매가 봉투 대상(배너가 만든 사건의 답 대상)과 바이트로 대조한다.
export type FormTarget = {
  form_id: string
  session_id: string
  questions: { id: string; question: string; options: { label: string }[]; kind: string; allow_other: boolean }[]
  hasDraft: boolean
}

// 원격 답 하나: 선택지 봉투는 라벨, 텍스트 봉투는 라벨이나 텍스트.
export type RemotePick = { id: string; label: string } | { id: string; text: string }

// 원격 텍스트 답을 담은 제출의 끝에 다는 표지 줄.
export const remoteMarkLine = (sender: string) => `[cc-cmds 원격 입력] 발신=${sender}`

export async function openFormTarget($: Dollar): Promise<FormTarget | null> {
  const rec = await read($, recordAtom)
  if (!rec || !isOpen(rec)) return null
  if (rec.sessionId !== (await $.session.id())) return null

  return {
    form_id: rec.id,
    session_id: rec.sessionId,
    questions: rec.form.questions.map(q => ({
      id: q.id,
      question: q.question,
      options: (q.options ?? []).map(o => ({ label: o.label })),
      kind: q.kind,
      allow_other: q.allowOther !== false,
    })),
    hasDraft: hasDraft(rec),
  }
}

// 원격 답 적용: 한 번의 기록 갱신 안에서 열림·id 일치·초안 없음을 보고, 질문마다 라벨은
// choose 를, 텍스트는 기타 칸 입력과 같은 typeText 를, 이어서 submit 을 적용한다. 그 사이에
// 사람의 누름이 끼어들 창이 없다. 소비했으면 버튼의 제출과 같은 나머지 일을 하고 제출
// 텍스트를 돌려준다. sender 가 있으면(텍스트 봉투) 묶음 뒤에 원격 표지 줄을 단다.
export function applyRemote($: Dollar, formId: string, picks: readonly RemotePick[], sender?: string): Promise<Delivery> {
  const tail = sender === undefined ? undefined : `\n${remoteMarkLine(sender)}`
  return deliver(
    $,
    '제출',
    r => {
      if (!isOpen(r) || r.id !== formId || hasDraft(r)) return undefined
      let rec: FormRecord = r
      for (const pick of picks) rec = 'text' in pick ? typeText(rec, pick.id, 'other', pick.text) : choose(rec, pick.id, pick.label).record
      return submit(rec)
    },
    tail,
  )
}

// 열린 기록을 순수 전이로 바꾼다. 제목이나 바라는 크기가 바뀌었으면 패널을 다시 열고,
// 전이가 포커스 자리를 정했으면 그리로 옮긴다(옮기지 못해도 답은 그대로다). 옮겼으면 그
// 자리를 적고 보이게 하는 일도 여기서 한다 — 자기 $.ui.focus 가 자기 ui.focus 훅을
// 지나는지에 기대지 않는다.
async function change($: Dollar, fn: (rec: FormRecord) => { record: FormRecord; focus?: string }) {
  let after: { record: FormRecord; focus?: string } | undefined
  let was: Frame | undefined
  await update($, recordAtom, r => {
    if (!isOpen(r ?? undefined)) return r
    const rec = r as FormRecord
    was = frameOf(rec)
    after = fn(rec)
    return after.record
  })
  if (!after || !was) return
  await mirror($, after.record)
  if (!sameFrame(frameOf(after.record), was)) await openPane($, after.record)
  if (after.focus) {
    try {
      const r = await $.ui.focus({ requestId: PANE_ID, key: after.focus })
      if (!r.deny) await follow($, after.focus)
    } catch {
      // 포커스는 덤이다.
    }
  }
}

// 전이가 말한 이동을 포커스 자리로: 다음 질문의 첫 조작부, 질문이 끝나면 [제출].
const focusOf = (rec: FormRecord, move: Move) => (move === 'next' ? landingKey(rec) : move === 'end' ? SUBMIT_KEY : undefined)

function handlers($: Dollar): FormHandlers {
  const run = (fn: (rec: FormRecord) => { record: FormRecord; focus?: string }) => void change($, fn).catch(() => undefined)
  const moved = (r: { record: FormRecord; move: Move }) => ({ record: r.record, focus: focusOf(r.record, r.move) })
  const step = (go: (rec: FormRecord) => FormRecord | undefined) => (rec: FormRecord) => {
    const next = go(rec)
    return next ? { record: next, focus: landingKey(next) } : { record: rec, focus: SUBMIT_KEY }
  }
  return {
    choose: (qid, label) => run(rec => moved(choose(rec, qid, label))),
    jump: qid => run(rec => {
      const next = jump(rec, qid)
      return { record: next, focus: landingKey(next) }
    }),
    openEditor: (qid: string, field: FormEditor['field']) => run(rec => {
      const next = openEditor(rec, qid, field)
      return { record: next, focus: landingKey(next) }
    }),
    typeText: (qid, field, value) => run(rec => ({ record: typeText(rec, qid, field, value) })),
    commitText: (qid, field, value) => run(rec => moved(commitText(rec, qid, field, value))),
    next: () => run(step(advance)),
    prev: () => run(rec => {
      const back = retreat(rec)
      return back ? { record: back, focus: landingKey(back) } : { record: rec }
    }),
    submit: () => void finish($, '제출').catch(() => undefined),
    cancel: () => void finish($, '취소').catch(() => undefined),
  }
}

export const register: Register = on => {
  // 대화형 세션에서만, 파이프라인 표지가 없을 때만 도구와 명령을 등록한다.
  on('session.start', { isInteractive: true }, async ($, e, next) => {
    // 등록이나 되살리기가 실패해도 세션과 같은 플러그인의 다른 시작 훅은 그대로 간다.
    // 도구가 등록되지 않으면 스킬은 ToolSearch 결과로 그것을 알고 AskUserQuestion 으로 묻는다.
    try {
      if (!(await pipelineMarked($))) {
        await $.tool.register({ name: TOOL_NAME, description: TOOL_DESCRIPTION, inputSchema: INPUT_SCHEMA })
        await $.command.register({ name: 'question-form', description: '열린 질문지 패널을 다시 연다', immediate: true })
        await restore($)
      }
    } catch {
      // 위 주석과 같다.
    }

    return next(e)
  })

  // 매처는 validate 가 소스에서 읽으므로 상수가 아니라 리터럴로 적는다.
  on('tool.call', { tool: 'mcp__cc-cmds__question_form' }, async ($, e) => {
    if (e.agentId) return { deny: unavailableResult('subagent') }
    if (await pipelineMarked($)) return { deny: unavailableResult('pipeline') }
    if (!(await $.session.surfaces()).includes('terminal')) return { deny: unavailableResult('surface') }
    if ((await read($, lastOriginAtom)) === 'bridge') return { deny: unavailableResult('remote') }

    const args = e as unknown as Record<string, unknown>
    // 뜻이 분명한 위반을 먼저 고치고, 고친 입력에 남은 위반이 있으면 전부를 한 번에 거절한다.
    // 거절하면 고친 결과는 버린다.
    const repaired = repairForm({ title: args.title, intro: args.intro, replaces: args.replaces, questions: args.questions })
    const input = repaired.input as Record<string, unknown>
    const current = (await read($, recordAtom)) ?? undefined
    const invalid = validateForm(input, isOpen(current) ? current.id : undefined)
    if (invalid) return { deny: invalid }
    const decision = decideCall(current, input.replaces as string | undefined)
    if (decision.kind === 'busy') return { deny: busyResult(decision.id) }

    const form = normalizeForm(input as FormInput)
    const id = mintFormId()
    const drafts = decision.kind === 'replace' && current ? carryDrafts(current.form, current.drafts, form) : {}
    let rec = openRecord({ id, toolUseId: e.tool_use_id, form, drafts, sessionId: await $.session.id(), now: await $.clock.now() })
    before.set(e.tool_use_id, current ?? null)
    await writeRecord($, rec)
    await landFocus($, rec)
    const opened = await openPane($, rec, true)
    if (!opened.isPlaced) {
      rec = placed(rec, false)
      await writeRecord($, rec)
    }
    await $.ui.status(rec.hidden ? statusOf(rec) : undefined)
    before.delete(e.tool_use_id)
    if (decision.kind === 'new') await banner($, form, id)

    return { result: openResult(id, form.questions.length, opened.isPlaced, repaired.fixes) }
  }).catch(async ($, e) => {
    // 이 호출이 만든 기록과 패널을 지우고 거절한다.
    if (before.has(e.tool_use_id)) {
      const prev = before.get(e.tool_use_id) ?? null
      before.delete(e.tool_use_id)
      try {
        await writeRecord($, prev)
        await landFocus($, prev)
        if (!prev) await $.ui.close({ id: PANE_ID })
        await $.ui.status(undefined)
      } catch {
        // 되돌리기도 실패하면 거절만 한다.
      }
    }

    return { deny: unavailableResult('error') }
  })

  // 사람의 프롬프트: 머리줄을 흉내 낸 사본에 도장, 출처 기록, 돌아온 대화의 보관
  // 되살리기, 열린 질문지가 있으면 맥락 줄. 이 mod 자신의 제출은 이 훅을 지나지 않는다.
  on('prompt.submit', async ($, e, next) => {
    const context = [...(e.context ?? [])]
    const origin = e.origin
    if (needsStamp(e)) context.push(STAMP)
    if (origin.kind === 'composer' || origin.kind === 'bridge') {
      await update($, lastOriginAtom, () => origin.kind)
      try {
        await rejoin($)
      } catch {
        // 되살리지 못해도 맥락 줄과 출처 기록은 그대로 간다.
      }
      const rec = await read($, recordAtom)
      if (isOpen(rec ?? undefined)) context.push(contextLine((rec as FormRecord).id))
    }

    return next(context.length === (e.context ?? []).length ? e : { ...e, context })
  }).catch(($, e, next) => {
    // 출처 기록이나 맥락 줄이 실패해도 도장은 빠지지 않는다.
    if (!needsStamp(e)) return next(e)

    return next({ ...e, context: [...(e.context ?? []), STAMP] })
  })

  // 사람의 닫기 표시만 다룬다: 숨기고 상태 줄을 띄운다. 이 mod 자신의 닫기는 지나지 않는다.
  on('ui.close', { id: 'cc-cmds-question-form' }, async ($, e, next) => {
    if (e.origin.kind === 'person') {
      const { record, showStatus } = personClose((await read($, recordAtom)) ?? undefined)
      await writeRecord($, record ?? null)
      if (showStatus && record) await $.ui.status(statusOf(record))
    }

    return next(e)
  }).catch(($, e, next) => next(e))

  on('ui.render', { component: 'Pane', requestId: 'cc-cmds-question-form' }, async ($, e) => {
    const el = $.ui.resolve(e)
    lastBodyColumns = e.props.bodyColumns
    const rec = await read($, recordAtom)
    const focused = await read($, focusedAtom)
    if (rec && isOpen(rec)) {
      return drawForm(el, layoutRows(rec, focused), rec.form.questions.map(q => q.id), handlers($))
    }
    const { Text } = el

    return <Text dimColor>{NO_FORM_TOAST}</Text>
  })

  // 포커스 이동은 막지 않는다. 옮겨진 뒤에만 포커스를 받은 요소를 적고 보이게 한다.
  // 맡는 것은 사람·엔진이 일으킨 이동(Tab, 클릭, autoFocus 착지)이며 출처를 가리지 않는다.
  // 요소가 없으면(엔진 자신의 정지점) 비우기만 한다. 사람이 옮긴 것이면 열린 입력칸을 떠났는지 본다.
  on('ui.focus', { component: 'Pane', requestId: 'cc-cmds-question-form' }, async ($, e, next) => {
    const r = await next(e)
    if (!r.deny) {
      try {
        if (e.origin?.kind === 'person') await leaveEditor($, e.element)
        if (e.element) await follow($, e.element)
        else await update($, focusedAtom, () => null)
      } catch {
        // 미리보기가 늦거나 입력칸이 열린 채 남을 뿐 답은 그대로다.
      }
    }

    return r
  }).catch(($, e, next) => next(e))

  // 긴 질문지에서 엔진은 ↑/↓ 를 한 줄 스크롤로 보낸다. 사람의 키보드 줄 이동이면 창을
  // 움직이지 않고 포커스를 다음·이전 정지점으로 옮긴다. 무엇을 가로챌지와 어디로 옮길지는
  // arrowTarget 이 정하고, 이 훅은 그 결과를 옮기기만 한다 — 시험 키트는 이 mod 자신의
  // $.ui.focus 를 돌리지 못하므로 판단은 훅 밖에서 시험한다.
  // 이 훅의 프레임 아래에서 일어난 스크롤(보이게 하기)에는 처리기가 대신 답하므로, 처리기는
  // 넘기기만 한다 — {} 를 돌려주면 안쪽의 보이게 하기가 막힌다.
  on('ui.scroll', { component: 'Pane', requestId: 'cc-cmds-question-form' }, async ($, e, next) => {
    const rec = await read($, recordAtom)
    if (!rec || !isOpen(rec)) return next(e)
    const focused = await read($, focusedAtom)
    const target = arrowTarget(layoutRows(rec, focused), focused, e)
    if (target === null) return next(e)
    try {
      const r = await $.ui.focus({ requestId: PANE_ID, key: target })
      if (r.deny) return next(e)
    } catch {
      return next(e)
    }
    try {
      await leaveEditor($, target)
      await follow($, target)
    } catch {
      // 포커스는 이미 옮겨졌다.
    }

    return {}
  }).catch(($, e, next) => next(e))

  // 사람이 친 명령이므로 폭과 무관하게 패널이 놓인다.
  on('command.run', { command: 'question-form' }, async $ => {
    try {
      await rejoin($)
    } catch {
      // 되살리지 못하면 메모리의 기록만 본다.
    }
    const rec = reopen((await read($, recordAtom)) ?? undefined)
    if (!rec) {
      await $.ui.toast(NO_FORM_TOAST)

      return {}
    }
    await writeRecord($, rec)
    await landFocus($, rec)
    await openPane($, rec, true)
    await $.ui.status(undefined)

    return {}
  })

  // 프로세스가 다른 세션으로 이어지는 두 끝(/clear, 프로세스 안 /resume)에서는 끝나는
  // 대화의 질문지를 다음 대화에 남기지 않는다. 그 대화를 버리는 /clear 는 보관도 지우고,
  // /resume 은 보관을 남긴다. 같은 프로세스에서 그 대화로 돌아오면 첫 프롬프트나
  // /question-form 에서 rejoin 이, 새 프로세스로 다시 열면 session.start 의 restore 가
  // 되살린다.
  on('session.end', async ($, e, next) => {
    if (e.reason === 'clear' || e.reason === 'resume') {
      await update($, recordAtom, () => null)
      await landFocus($, null)
      try {
        if (e.reason === 'clear') await $.store.delete(STORE_PREFIX + e.sessionId)
        await $.ui.close({ id: PANE_ID })
      } catch {
        // 보관은 덤이다.
      }
      await $.ui.status(undefined)
    }

    return next(e)
  })
}
