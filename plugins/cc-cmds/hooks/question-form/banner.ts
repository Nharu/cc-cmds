// 새로 연 질문지의 배너와 답이 배달된 질문지의 돌아옴: 셸 훅 session-ask-notify.sh 와
// session-return-dismiss.sh 를 AskUserQuestion 과 같은 PreToolUse·PostToolUse stdin
// 모양으로 부르기 위한 인자를 만든다. `$` 를 쓰지 않으며 실제 실행은 index.tsx 가 한다.
// agent_id 는 넣지 않는다(주 세션의 질문지다).
//
// stdin 은 로컬 배너의 입력이라 질문 머리말과 질문만 싣는다. 원격 사건에만 쓰이는
// 질문지 id·질문 id·종류·조건 여부·기타 입력 허용 여부(allow_other)·선택지 라벨은
// argv 셋째 원소의 JSON 하나로 넘기고,
// 훅이 그것으로 깔때기 첨부를 만든다.

import { TOOL_FULL_NAME } from './spec'
import type { FormInput } from './spec'

export const BANNER_TIMEOUT_MS = 5000

export function bannerCall(root: string, sessionId: string, form: FormInput, formId: string) {
  const stdin = JSON.stringify({
    hook_event_name: 'PreToolUse',
    session_id: sessionId,
    tool_name: TOOL_FULL_NAME,
    tool_input: { questions: form.questions.map(q => ({ header: q.header, question: q.question })) },
  })
  const detail = JSON.stringify({
    form_id: formId,
    questions: form.questions.map(q => ({
      id: q.id,
      header: q.header,
      question: q.question,
      kind: q.kind,
      conditional: q.when !== undefined,
      allow_other: q.allowOther !== false,
      options: (q.options ?? []).map(o => ({ label: o.label })),
    })),
  })
  return {
    argv: ['/bin/bash', `${root}/hooks/session-ask-notify.sh`, detail],
    stdin,
    env: { CLAUDE_PLUGIN_ROOT: root },
    timeoutMs: BANNER_TIMEOUT_MS,
  }
}

// 답이 배달된 질문지의 돌아옴: 셸 훅 session-return-dismiss.sh 를 AskUserQuestion 의
// 돌아옴과 같은 PostToolUse stdin 모양으로 부르기 위한 인자를 만든다. 훅은 이 도구 이름에서
// 런의 대기 목록만 다룬다 — 질문지의 질문들이 한 런의 대기 건(승인·교대 정지 기록)에
// 이어지면 질문 수와 상관없이 그 건들을 목록에서 내리고, 남은 대기 건이 있으면 런 칸에 런
// 배너가 다시 오른다. 세션 칸 배너는 답 메시지의 프롬프트 돌아옴이 닫는다. formId 는 받기만
// 하고 싣지 않는다(훅이 읽는 것은 질문들의 머리와 문면뿐이다).
export function returnCall(root: string, sessionId: string, form: FormInput, _formId: string) {
  const stdin = JSON.stringify({
    hook_event_name: 'PostToolUse',
    session_id: sessionId,
    tool_name: TOOL_FULL_NAME,
    tool_input: { questions: form.questions.map(q => ({ header: q.header, question: q.question })) },
  })
  return {
    argv: ['/bin/bash', `${root}/hooks/session-return-dismiss.sh`],
    stdin,
    env: { CLAUDE_PLUGIN_ROOT: root },
    timeoutMs: BANNER_TIMEOUT_MS,
  }
}
