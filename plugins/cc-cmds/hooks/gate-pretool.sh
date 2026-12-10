#!/usr/bin/env bash
#
# gate-pretool.sh — layer 1 of the run's enforcement, inverted.
#
# A PreToolUse hook that matches DANGEROUS command strings is a misuse detector,
# not a boundary: a script file, an alias, `git -c`, `env`, or a here-doc defeats
# it without ingenuity. So this one is inverted — it recognizes the gate call
# (`gate.sh`) and one more thing, the exact bytes the gate graded and recorded a
# moment ago for this same caller, once (a ticket, below), and denies everything
# else. A ticket keeps the allow-list's property rather than widening it: no
# string passes that the gate did not grade first and leave a row for, and the
# hook checks that row on the ledger rather than trusting the file. An
# allow-list has the property a deny-list cannot: the "write it to a file and
# run the file" evasion works against a deny-list and does nothing against this.
#
# AND ITS PURPOSE IS NOT BLOCKING ACTS. It is LEDGER COMPLETENESS. A denial here
# is an escalation rather than a refusal — the reason text routes the model to
# `gate.sh exec -- <argv>`, which performs the very same command after checking
# and recording it, or, where the target repository's own Bash hook judges the
# command string, to issuing it bare and having the gate admit it. Nothing a
# stage legitimately needs becomes impossible; what becomes impossible is doing
# it without a row. Where the target has such a hook, this one also runs it
# ahead of the harness on a wrapped gate call and adds the target's own refusal
# first, recorded and with the way round it named — it never adds a pass.
#
# WHY THIS SHIPS IN THE RUN SETTINGS AND NOT IN `hooks.json`. The plugin's hook
# file loads for every session that loads the plugin, the user's own interactive
# session included, and a default-deny Bash hook there would be a catastrophe
# rather than a boundary. This hook is written into `$RUN_DIR/settings/*.json`
# by the gate and reaches only the stage sessions the wrapper launches with
# `--settings`.
#
# TWO PRECEDENTS FROM THE SIBLING HOOK ARE DELIBERATELY NOT INHERITED, and both
# would be fatal here rather than merely wrong:
#
#   1. `command -v jq || exit 0` — a silent fail-open. For a default-deny gate
#      the missing-tool branch must DENY. A hook that disappears when its own
#      dependency is missing is a hook that an unattended run cannot rely on,
#      and the failure is invisible: every act proceeds and every row is absent.
#   2. `applyPermissionRules` — a session-persistent allow. It would let the
#      gate be consulted once and bypassed for the rest of the session, which
#      is the exact opposite of a per-act check. Every decision here is for the
#      one call it was asked about.
#
# `--run-dir` is REQUIRED and comes from the settings file the hook was loaded
# from, never from the environment. A stage that could disable the hook with
# `env -u CC_PIPELINE_RUN_ID` would have a one-word bypass; a value baked into a
# file the hook itself refuses writes to has none.
#
# Usage (as generated into the run settings, never typed by hand):
#   bash <plugin root>/hooks/gate-pretool.sh --run-dir <RUN_DIR> --gate <gate.sh>
#
# Exit codes: always 0 — the decision travels in the JSON on stdout, which is
# the only channel the harness reads. A non-zero exit here is an error in the
# hook, not a denial, and the two must not be confused.
#
# Compatibility: bash 3.2 — no associative arrays, no mapfile.

set -uo pipefail

RUN_DIR=""; GATE=""; LEDGER=""; GRANT=""; MANIFEST=""

# THE DIGEST PATH IS EXPANDED HERE, NOT HANDED OVER AS A VARIABLE. The messages
# below tell a stage to open this file with `Read`, and `Read` takes a literal
# path — it performs no shell expansion, so a `$CC_PIPELINE_STAGE_ID` inside the
# string reaches the tool verbatim and the open fails on a name that does not
# exist. This hook runs in the stage's own environment, so it can resolve the
# id itself and hand over a path that is already a path.
DIGEST_FILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --run-dir) RUN_DIR="$2"; shift 2 ;;
    --gate)    GATE="$2"; shift 2 ;;
    --ledger)  LEDGER="$2"; shift 2 ;;
    --grant)   GRANT="$2"; shift 2 ;;
    # HANDED OVER RATHER THAN READ FROM THE ENVIRONMENT. `CC_PIPELINE_MANIFEST`
    # is exported into the stage's own process tree, so a stage can change what
    # it says; this argument comes from the settings the gate generated and the
    # stage does not get to edit those. The ledger and the grant are handed over
    # for the same reason and this is the third file of that kind.
    --manifest) MANIFEST="$2"; shift 2 ;;
    *) shift ;;
  esac
done

hook_digest_file() {
  # hook_digest_file — puts the path of this stage's digest emission into
  # `DIGEST_FILE`. Only the two denials that name the file call it; an allowed
  # call never reads the value, so it never pays for it.
  #
  # COMPUTED HERE, WITH THE GATE'S OWN RULE, when the engine is loaded. The gate
  # emits into `<run dir>/digest/gate-digest-<key>.json`, the key being the
  # stage id (`router` when there is none) through `thp_key_norm`
  # (`gate_digest_path`). This hook sources the same `thp_key_norm`, so the two
  # spell every key the same way and the hook starts no gate to learn the path.
  # The key is the stage id and not `thp_caller_key`: that one falls back to the
  # shift id, and the gate's rule does not. The run directory is the
  # `--run-dir` the gate wrote into the settings, which is the gate's own
  # `RUN_DIR` on every install the pipeline generates.
  #
  # ASKED OF THE GATE when the engine did not load: `thp_key_norm` is missing
  # then, so the hook asks `gate.sh digest-path` as it always did, and falls
  # back to the router's file when the gate prints nothing. That call runs the
  # gate's prelude (the lost-dispatch settlement and the entry writes) under the
  # manifest this stage's environment names.
  local dk
  if [ "$THP_OK" = 1 ]; then
    dk="${CC_PIPELINE_STAGE_ID:-router}"
    dk=$(thp_key_norm "$dk")
    DIGEST_FILE="$RUN_DIR/digest/gate-digest-$dk.json"
    return 0
  fi
  DIGEST_FILE=$(bash "$GATE" digest-path --manifest "${CC_PIPELINE_MANIFEST:-}" 2>/dev/null || true)
  [ -n "$DIGEST_FILE" ] || DIGEST_FILE="${RUN_DIR}/digest/gate-digest-router.json"
}

# THE TARGET-HOOK ENGINE IS SOURCED, NOT STARTED. The file names under `admit/`
# take the caller key through the same normalization the gate's digest file
# takes, and the gate sources this same file for it — so the two cannot spell
# one key two ways, and `hook_digest_file` builds the digest path from the same
# function instead of starting the gate. A missing engine leaves the default
# deny as it was, with the digest path asked of the gate; only the request, the
# ticket and the prediction need the engine.
#
# This file's own directory is computed once and shared by the two sources here
# and by the edit branch's `hook_self`. The parent is taken with a parameter
# expansion rather than `dirname`, with `dirname`'s answers for a name with no
# slash (`.`) and for a name directly under the root (`/`); the `cd … && pwd`
# that follows resolves it to the same absolute spelling it always produced.
HOOK_DIR=${BASH_SOURCE[0]:-$0}
case "$HOOK_DIR" in
  */*) HOOK_DIR=${HOOK_DIR%/*}; [ -n "$HOOK_DIR" ] || HOOK_DIR=/ ;;
  *) HOOK_DIR=. ;;
esac
HOOK_DIR=$(cd "$HOOK_DIR" && pwd)
THP_OK=0
# shellcheck source=/dev/null
. "$HOOK_DIR/target-hook-probe.sh" 2>/dev/null && THP_OK=1

# THE SURFACE CLASSIFIER IS SOURCED HERE, AT THE HEAD, from this file's own
# directory. The suffix arms live in it and the gate, the driver and the
# screening tool source the same file, so what this hook refuses and what they
# screen cannot drift apart. It is sourced before anything can call
# `hook_suffix_verdict` and does not lean on `hook_self`, which is set inside
# the edit branch only. A missing classifier is not "no surface":
# `hook_suffix_verdict` refuses every call it is asked about.
ES_OK=0
# shellcheck source=/dev/null
. "$HOOK_DIR/enforcement-surfaces.sh" 2>/dev/null \
  && command -v es_class >/dev/null 2>&1 && ES_OK=1

deny() {
  # A denial carries the escalation, not just the refusal. The verb name must
  # match the gate's own table byte-for-byte: this text reaches the model
  # verbatim, and a name that does not resolve turns an escalation into a dead
  # end the model then works around.
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$1"
  exit 0
}
allow() {
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":%s}}\n' "$1"
  exit 0
}
jstr() {
  # jstr <text>… — the arguments joined with nothing between them, as one JSON
  # string.
  #
  # Newlines collapse to spaces before the quoting runs. A denial reason quotes
  # the offending command back, a heredoc command carries newlines, and a raw
  # newline inside a JSON string is a parse error — which the harness reads as a
  # malformed hook rather than as a denial.
  #
  # Newline, carriage return and tab become spaces, then a backslash is doubled
  # and a double quote escaped. An argument of at most 2048 bytes is done with
  # builtins and no process. A longer one goes through `tr` and `sed`: bash
  # rescans the rest of the text after each match, so a builtin substitution's
  # time grows with the matches times the length — tens of seconds for a 16 KB
  # command — and the harness lets a call through when its hook times out.
  #
  # THE LENGTH IS JUDGED PER ARGUMENT, so a caller passes the command apart from
  # the fixed text around it: the fixed text alone can pass 2048 bytes, and
  # joined to a short command it would start the pipeline every time.
  #
  # No text at all prints nothing. The C locale makes `${#s}` count bytes; the
  # bytes replaced never occur inside a UTF-8 multibyte character.
  local s out='' bs='\' q='"'
  local LC_ALL=C
  for s in "$@"; do
    if [ "${#s}" -gt 2048 ]; then
      s=$(printf '%s' "$s" | LC_ALL=C tr '\n\r\t' '   ' \
        | LC_ALL=C sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
    else
      s=${s//$'\n'/ }
      s=${s//$'\r'/ }
      s=${s//$'\t'/ }
      s=${s//"$bs"/"$bs$bs"}
      s=${s//"$q"/"$bs$q"}
    fi
    out="$out$s"
  done
  [ -n "$out" ] || return 0
  printf '"%s"\n' "$out"
}

hook_awk_field_into() {
  # hook_awk_field_into <var> <n> <text> — what `printf '%s' <text> | awk
  # '{print $<n>; exit}'` prints: the <n>-th space- or tab-separated field of
  # the first line, empty when there is none.
  #
  # Builtins only up to 2048 characters. The expansions below try the pattern at
  # every position, so their time grows with the square of the length and a
  # command with a first word of tens of kilobytes would hold its refusal for
  # seconds; a longer text goes through that `awk`.
  local _hf_l _hf_f='' _hf_i=0 _hf_tab=$'\t' _hf_nl=$'\n'
  if [ "${#3}" -gt 2048 ]; then
    _hf_f=$(printf '%s' "$3" | awk -v n="$2" '{print $n; exit}')
    printf -v "$1" '%s' "$_hf_f"
    return 0
  fi
  _hf_l="${3%%"$_hf_nl"*}"
  while [ "$_hf_i" -lt "$2" ]; do
    _hf_l="${_hf_l#"${_hf_l%%[! $_hf_tab]*}"}"
    _hf_f="${_hf_l%%[ $_hf_tab]*}"
    _hf_l="${_hf_l#"$_hf_f"}"
    _hf_i=$((_hf_i + 1))
  done
  printf -v "$1" '%s' "$_hf_f"
}

if [ -z "$RUN_DIR" ]; then
  deny "$(jstr 'gate: this hook was installed without a run directory — it was loaded from somewhere other than the settings the gate generated, so it authorizes nothing')"
fi

# ---------------------------------------------------------------------------
# PATH COMPARISON: SPELLING IS NOT IDENTITY.
#
# Every deny arm below used to compare the path the tool handed us, verbatim,
# against a pattern. That is a deny-list over SPELLINGS, and this file's own
# header argues at length that a deny-list is what an allow-list replaced —
# the Write/Edit half had simply kept one. Measured on this machine: the data
# volume firmlink gives every file under `$HOME` a second absolute spelling
# (`/System/Volumes/Data/Users/…`) that is already absolute, already canonical,
# contains no `..`, and passes every arm. `..`, a relative path, a tilde, and a
# symlinked tail all do the same.
#
# So the comparison happens in two layers, because neither alone is enough:
#
#   1. LEXICAL NORMALIZATION closes `..`, relative paths, tildes and duplicate
#      separators, and it is the only layer the suffix-glob arms (`*/.claude/…`)
#      can use, since those have no anchor to compare an inode against.
#   2. DEVICE+INODE IDENTITY closes the rest, and it is REQUIRED rather than
#      belt-and-braces: `cd … && pwd -P` does NOT fold the firmlink spelling
#      (measured — `/Users` is a real directory, not a symlink, and both
#      spellings report the same device and inode), so no amount of spelling
#      normalization would have caught the one bypass that was actually
#      observed.
#
# The inode layer costs ONE `stat` call for the whole decision. Per-path calls
# would put dozens of forks on every edit a stage makes. What that budget rules
# out is a fork PER PATH, not a fixed handful per decision — the spelling probe
# below costs at most two and the symlink-leaf reading costs none at all, since
# it is a shell builtin, and neither grows with the number of paths a decision
# compares.
#
# The folded pass further down is the larger constant, stated here so the next
# reader does not have to rediscover it. It costs one `hook_phys` subshell
# (`cd` + `pwd -P`) per ANCHOR and runs on every Write/Edit. The three router
# input directories add one anchor per (parent, name) pair: three when XDG is
# unset, since the XDG and `$HOME` spellings then collapse into one, and up to
# six when XDG points outside `$HOME`. A Write whose leaf is a symlink runs the
# folded pass twice — once folded at the ancestors, once at the leaf target —
# so it pays double (three become six, six become twelve), plus one `readlink`
# per hop. All of these are bound by the number of anchors this file declares,
# not by the number of paths a decision compares, so the budget's shape holds
# and only its constant moved.
# ---------------------------------------------------------------------------
NL='
'
INOS=""; HOOK_INO=""; HOOK_TAIL=""; HOOK_NORM=""; NP_INO=""; np=""; ap=""
HOOK_STAT_FMT=""

hook_lexnorm() {
  # hook_lexnorm <경로> [keep] — 어휘 정규화만 해서 `HOOK_NORM` 에 넣는다. 틸드
  # 확장, 상대 경로의 절대화, `//` 와 `/./` 축약, `..` 해소, 후행 `/` 제거.
  # 파일시스템을 읽지 않으므로 심링크는 따르지 않는다 — 그 몫은 아래 아이노드
  # 비교가 진다. 절대 경로로 만들 수 없으면 거짓.
  #
  # 두 번째 인자가 있으면 `..` 를 접지 않고 보통 성분으로 흘려 보낸다. 접은 철자와
  # 접지 않은 철자는 심링크 디렉터리를 낀 경로에서 서로 다른 파일을 가리키고,
  # 둘 다 필요하다 — 접은 쪽은 앵커가 없는 접미 글롭이 쓰고, 접지 않은 쪽은
  # `stat -L` 에 넘겨 커널이 여는 파일을 재는 데 쓴다.
  #
  # 값을 찍지 않고 전역에 넣는 이유는 명령 치환이 곧 fork 이고, 이 함수가 한 번의
  # 판정 안에서 편집 대상과 앵커 전부에 대해 불리기 때문이다.
  local q="$1" keep="${2:-}" comp out="" oldifs
  HOOK_NORM=""
  case "$q" in
    '~')   q="${HOME:-}" ;;
    '~/'*) q="${HOME:-}/${q#\~/}" ;;
  esac
  case "$q" in
    /*) ;;
    *)  case "${PWD:-}" in
          /*) q="${PWD}/$q" ;;
          *)  return 1 ;;
        esac ;;
  esac
  oldifs="$IFS"; IFS='/'; set -f
  for comp in $q; do
    case "$comp" in
      ''|.) ;;
      ..)   if [ -n "$keep" ]; then out="$out/$comp"; else out="${out%/*}"; fi ;;
      *)    out="$out/$comp" ;;
    esac
  done
  set +f; IFS="$oldifs"
  HOOK_NORM="${out:-/}"
}

hook_abs() {
  # hook_abs <경로> — 위와 같되 `..` 를 접지 않는다. 후행 `/` 와 `/./` 는 여기서도
  # 없앤다: 없애지 않으면 `${ap%/*}` 로 부모를 떼는 자리가 한 단계 어긋난다.
  hook_lexnorm "$1" keep
}

hook_lexnorm_var() {
  # hook_lexnorm_var <변수명> — 앵커를 제자리에서 정규화한다. 비교의 한쪽만
  # 정규화하면 두 변이 서로 다른 네임스페이스에 놓여, 같은 파일을 가리키는 두
  # 철자가 여전히 갈린다 — 측정된 사례가 정확히 그것이었다: 런 디렉터리 경로에
  # 담긴 `//` 하나가 정규화된 편집 대상과 정규화되지 않은 레인 앵커를 갈라
  # 놓아, 형제 레인 거부가 통째로 통과했다.
  local cur
  eval "cur=\${$1:-}"
  # 빈 앵커는 손대지 않는다. 빈 문자열을 정규화하면 현재 디렉터리가 되어, 아무것도
  # 가리키지 않던 변수가 갑자기 실재하는 디렉터리를 가리키는 분기가 된다.
  [ -n "$cur" ] || return 0
  hook_lexnorm "$cur" || return 0
  [ -n "$HOOK_NORM" ] && eval "$1=\$HOOK_NORM"
  return 0
}

hook_ino() {
  # hook_ino <경로> — 위에서 한 번에 잰 표에서 그 경로의 디바이스:아이노드를
  # `HOOK_INO` 에 넣는다. 표에 없으면(그 경로가 실재하지 않으면) 거짓.
  # 명령 치환을 쓰지 않는 이유는 그것이 곧 fork 이고, 이 함수는 한 번의 판정
  # 안에서 수십 번 불리기 때문이다.
  local want="$1" line rest="$INOS"
  HOOK_INO=""
  while [ -n "$rest" ]; do
    line="${rest%%"$NL"*}"
    case "$rest" in
      *"$NL"*) rest="${rest#*"$NL"}" ;;
      *)       rest="" ;;
    esac
    # `%d:%i` 에는 공백이 없으므로 첫 공백 뒤가 곧 경로다 — 공백을 담은 경로도
    # 이 방식이면 온전히 복원된다.
    if [ "${line#* }" = "$want" ]; then HOOK_INO="${line%% *}"; return 0; fi
  done
  return 1
}

hook_stat_probe() {
  # 이 호스트의 stat 이 디바이스:아이노드를 내는 철자를 확정해 `HOOK_STAT_FMT` 에
  # 넣는다. 통하는 철자가 없으면 거짓.
  #
  # 철자가 둘인 이유: BSD stat 은 `-f` 가 포맷 지정자이고, GNU coreutils 는 `-f`
  # 가 `--file-system` 이라 같은 글자가 전혀 다른 것을 뜻한다. GNU 의 포맷 플래그는
  # `-c` 이고, GNU 의 `%N` 은 이름을 인용부호로 감싸므로 여기서는 `%n` 이어야
  # 아래 표 조회의 「첫 공백 뒤가 곧 경로」가 성립한다.
  #
  # 판정을 종료 코드가 아니라 출력의 모양으로 하는 이유: GNU 는 `-f` 를 받고도
  # 나머지 피연산자에 대해 파일시스템 블록을 성공적으로 찍으므로, 종료 코드만
  # 보면 「통했다」와 「엉뚱한 것을 찍었다」가 갈리지 않는다.
  local out
  out=$(stat -L -f '%d:%i %N' / 2>/dev/null)   # lint-bash-portability: disable=stat -f
  case "$out" in [0-9]*:[0-9]*' /') HOOK_STAT_FMT=bsd; return 0 ;; esac
  out=$(stat -L -c '%d:%i %n' / 2>/dev/null)   # lint-bash-portability: disable=stat -c
  case "$out" in [0-9]*:[0-9]*' /') HOOK_STAT_FMT=gnu; return 0 ;; esac
  HOOK_STAT_FMT=""; return 1
}

hook_leaf_is_symlink() {
  # hook_leaf_is_symlink <경로> — 말단 자신이 심링크인가. 셸 내장 `[ -L ]` 은
  # lstat 만 보므로 표적이 실재하는지와 무관하게 답한다: 매달린 심링크도
  # 「심링크 맞음」이고, 아직 만들어지지 않은 말단은 「심링크 아님」이 된다 —
  # 계획 방출과 중단 기록이 그 정상 경로다.
  #
  # 이전 형태는 `-L` 판독과 비-`-L` 판독을 비교했고 macOS 에서 틀렸다. BSD 의
  # `stat(1)` 은 `-L` 로 stat(2) 가 실패하면 조용히 lstat 판독을 내므로 매달린
  # 심링크에서 두 값이 같아져 「심링크 아님」이 됐다 — GNU 는 반대로 답해 같은
  # 코드가 플랫폼마다 다른 답을 냈다. 그리고 판독 실패와 「말단이 아직 없다」가
  # 한 분기로 접혀, 판정 불가가 허용으로 샜다. 내장 판정에는 그 두 실패가 없고,
  # 발산 철자를 늘리지 않으며, fork 를 하지 않는다.
  #
  # 하드링크는 이 검사로 잡히지 않고 그것이 맞는 답이다 — 하드링크에는 따라갈
  # 링크가 없고 표적과 아이노드를 공유하므로, 이름과 파일을 가르는 그 갈래는
  # 심링크 검사가 아니라 아이노드 쪽 판정이 져야 한다. 그 판정이 `hook_is` 의
  # **열거**뿐이면 위 문장은 열거된 이름에 대해서만 참이므로, 아래 `hook_nlink`
  # 가 그것을 술어로 받친다.
  [ -L "$1" ]
}

HOOK_NLINK=""
hook_nlink() {
  # hook_nlink <경로> — 링크 수를 `HOOK_NLINK` 에 넣는다. 얻지 못하면 거짓.
  #
  # `hook_stat_probe` 가 확정한 철자를 쓴다. BSD 는 `%l`, GNU 는 `%h` 이고, 한
  # 철자만 적으면 다른 쪽에서 에러 없이 엉뚱한 것을 찍는다 — 이 파일이 `%d:%i`
  # 에서 이미 겪은 갈림이다. 숫자가 아닌 판독은 판정이 아니라 판정 실패이므로
  # 거짓을 내고, 호출부가 거부한다.
  local out
  HOOK_NLINK=""
  case "$HOOK_STAT_FMT" in
    bsd) out=$(stat -L -f '%l' "$1" 2>/dev/null) ;;  # lint-bash-portability: disable=stat -f
    gnu) out=$(stat -L -c '%h' "$1" 2>/dev/null) ;;  # lint-bash-portability: disable=stat -c
    *)   return 1 ;;
  esac
  case "$out" in ''|*[!0-9]*) return 1 ;; esac
  HOOK_NLINK="$out"
  return 0
}

hook_is() {
  # hook_is <경로> — 정규화된 편집 대상이 그 경로와 같은 파일인가. 철자가 아니라
  # 아이노드로 답하므로 심링크 꼬리와 대체 절대 철자가 함께 닫힌다.
  [ -n "$NP_INO" ] || return 1
  hook_ino "$1" || return 1
  [ "$HOOK_INO" = "$NP_INO" ]
}

hook_under() {
  # hook_under <디렉터리> — 정규화된 편집 대상이 그 디렉터리 아래인가. 참이면
  # 그 아래의 꼬리를 `HOOK_TAIL` 에 남긴다(허용 목록 판정이 그것을 쓴다).
  #
  # 조상 사슬을 아래에서 위로 훑으므로 존재하지 않는 말단은 그대로 통과한다 —
  # 실재하는 최심 조상에서 동일성이 맞으면 되고, 그 위로는 볼 필요가 없다.
  # 「존재를 조건으로 걸지 않는다」는 아래 형제 레인 결정이 살아 있어야 한다.
  hook_ino "$1" || return 1
  local dino="$HOOK_INO" a base tail=""
  [ -n "$dino" ] || return 1
  a="$np"; HOOK_TAIL=""
  while [ "$a" != "/" ]; do
    base="${a##*/}"
    a="${a%/*}"; [ -n "$a" ] || a="/"
    tail="$base${tail:+/}$tail"
    if hook_ino "$a" && [ "$HOOK_INO" = "$dino" ]; then
      HOOK_TAIL="$tail"; return 0
    fi
  done
  return 1
}

HOOK_PHYS=""
hook_phys() {
  # hook_phys <절대 경로> — 실재하는 가장 깊은 조상에서 물리 철자를 한 번 얻고 그
  # 아래 남은 어휘 꼬리를 다시 이어 붙여 `HOOK_PHYS` 에 넣는다. 얻지 못하면 거짓.
  #
  # 왜 필요한가. 위 `hook_under` 는 조상 **성분**을 아이노드로 비교하지만 사슬을
  # 거슬러 오르는 것은 **어휘적**이다. 그래서 앵커된 디렉터리를 *가리키는* 링크는
  # 잡히고(그 성분의 아이노드가 앵커와 같다) 그 **안쪽**을 가리키는 링크는 잡히지
  # 않는다 — 그 성분의 아이노드는 앵커가 아니고, 그 성분의 부모는 어휘 사슬에 없어
  # 영원히 검사되지 않는다. `$RUN_DIR` 은 보호 대상이 바로 안에 있는 **말단 앵커**라
  # 링크가 반드시 앵커를 사슬에 등장시키지만, `run_root` 는 보호 대상이 한 단계 더
  # 깊은 **비말단 앵커**라 그 한 단계를 링크로 건너뛰면 앵커가 사슬에 아예 등장하지
  # 않는다. 무한한 것은 앵커할 파일 집합이 아니라 앵커와 보호 대상 사이의 깊이이므로
  # 팔을 하나 더 붙여 닫을 수 있는 형태가 아니고, 철자를 한 번 접는 것이 답이다.
  #
  # 존재를 조건으로 걸지 않는다. 아직 만들어지지 않은 디렉터리 아래로 쓰는 것은 이
  # 트리 어디서나 정당하므로, 실재하지 않는 부모에서 곧바로 거부하면 런 루트와 무관한
  # 경로까지 함께 막는다. 실재하는 조상에서 접으면 그 성질이 그대로 유지된다.
  #
  # 상대 경로와 빈 문자열은 거짓이다. 어휘 사슬을 거슬러 오르는 루프가 절대 경로를
  # 전제하므로, 아니면 `/` 에 닿지 못하고 돌지 않는 루프가 된다.
  local p="$1" tail="" base out
  HOOK_PHYS=""
  case "$p" in /*) : ;; *) return 1 ;; esac
  while :; do
    if [ -d "$p" ]; then
      out=$(cd "$p" 2>/dev/null && pwd -P) || return 1
      [ -n "$out" ] || return 1
      if [ -n "$tail" ]; then HOOK_PHYS="${out%/}/$tail"; else HOOK_PHYS="$out"; fi
      return 0
    fi
    [ "$p" != "/" ] || return 1
    base="${p##*/}"
    p="${p%/*}"; [ -n "$p" ] || p="/"
    tail="$base${tail:+/}$tail"
  done
}

HOOK_LEAF_TAIL=""
hook_leaf_under() {
  # hook_leaf_under <접힌 말단 철자> <앵커> — 접힌 말단이 그 앵커 자신이거나 그
  # 아래인가. 아래이면 꼬리를 `HOOK_LEAF_TAIL` 에 남긴다.
  #
  # 비교의 **양쪽을 함께** 접는다. 한쪽만 물리화하면 macOS 에서 `/tmp` 가
  # `/private/tmp` 로의 심링크라 앵커 전체와 갈려, 링크와 무관한 자기 런 직접
  # 철자까지 함께 무너진다 — 그 잘못된 패치를 실제로 넣은 관측이 420 passed,
  # 27 failed 였다. 그래서 앵커도 `hook_phys` 로 접는다.
  #
  # 앵커가 비었으면 거짓이다. 빈 변수로 만든 앵커는 아무것도 아닌 것을 가리키는
  # 대신 **다른 것**(`/settings.json` 같은)을 가리키게 되고, 그 실패는 이 파일이
  # `cfg` 유도부에서 이미 논증해 둔 것이다.
  local l="$1" a
  HOOK_LEAF_TAIL=""
  [ -n "$2" ] || return 1
  hook_phys "$2" || return 1
  a="$HOOK_PHYS"
  [ -n "$a" ] || return 1
  [ "$l" = "$a" ] && return 0
  case "$a" in
    /) case "$l" in /?*) HOOK_LEAF_TAIL="${l#/}"; return 0 ;; esac ;;
    *) case "$l" in "$a"/*) HOOK_LEAF_TAIL="${l#"$a"/}"; return 0 ;; esac ;;
  esac
  return 1
}

HOOK_LEAF=""
hook_leaf_resolve() {
  # hook_leaf_resolve <절대 경로> — 말단이 심링크인 경로를 그 표적의 물리 철자로
  # 접어 `HOOK_LEAF` 에 넣는다. 얻지 못하면 거짓.
  #
  # 왜 `hook_phys` 로는 모자라는가. `hook_phys` 는 실재하는 가장 깊은 **디렉터리**
  # 조상에서 접으므로, 말단이 파일을 가리키는 심링크이면 그 말단이 어휘 꼬리로
  # 남는다. 그러면 표적의 조상 사슬이 아니라 **링크가 앉은 자리**의 조상 사슬이
  # 검사되고, 링크를 강제 표면 밖에 두면 앵커가 사슬에 아예 등장하지 않는다.
  # 실측된 규칙이 그것이다 — 파일 앵커(`hook_is`)가 있는 자리는 닫히고 디렉터리
  # 앵커(`hook_under`)만 있는 자리는 열렸으며, 런 디렉터리에는 파일 앵커가 하나도
  # 없었다. 그리고 `allow` 를 받은 뒤의 쓰기가 실제로 피해 런의 `config-dir` 을
  # 관통해 바꿨다(링크는 링크로 남았다 — 관통이지 교체가 아니다).
  #
  # 열거로는 닫히지 않는다. 열린 자리 여섯 중 넷은 앵커할 파일 집합이 무한하다 —
  # `$cfg/projects`·`$lane/projects` 아래는 트랜스크립트이고, `$xdgcc` 아래와 형제
  # 런 디렉터리 아래는 깊이가 무한하다. 그래서 `hook_is` 를 더 다는 형태가 아니라
  # `hook_phys` 가 이미 적어 둔 답 — 「철자를 한 번 접는다」 — 을 말단까지 넓힌다.
  # 접힌 철자의 조상 사슬에는 앵커가 다시 등장하므로 이미 있는 디렉터리 앵커가
  # 답한다. 즉 「디렉터리는 안의 파일들에 **더하는** 앵커이지 대신하는 앵커가
  # 아니다」가 열거할 수 없는 자리에서 일반형으로 서는 것이다.
  #
  # `readlink -f` 는 쓰지 않는다 — 이 레포의 이식성 린트가 GNU 전용 관용구로 잡고,
  # 오래된 macOS 에 그 플래그가 없다. 사슬을 한 단계씩 맨 `readlink` 로 따라가고
  # 상대 표적은 링크가 앉은 디렉터리에 이어 붙인다.
  #
  # FORK 비용: 말단이 심링크일 때에**만** 돌고, 그때 홉당 `readlink` 한 번과 끝에
  # `hook_phys` 한 번이다. 경로 개수에 비례하지 않으므로 이 파일의 fork 예산이
  # 금하는 「경로당 fork」가 아니다(그 예산 주석이 이 비용과 접힌 패스의 상수를
  # 함께 적는다).
  #
  # 홉 상한 40 은 순환 링크에서 루프를 끊는다. 상한에 닿는 것은 판정 실패이지
  # 「심링크 아님」이 아니므로 거짓을 내고, 호출부가 거부한다.
  local p="$1" t d n=0
  HOOK_LEAF=""
  case "$p" in /*) : ;; *) return 1 ;; esac
  while [ -L "$p" ]; do
    n=$((n + 1)); [ "$n" -le 40 ] || return 1
    t=$(readlink "$p") || return 1
    [ -n "$t" ] || return 1
    case "$t" in
      /*) p="$t" ;;
      *)  d="${p%/*}"; [ -n "$d" ] || d="/"; p="$d/$t" ;;
    esac
  done
  hook_phys "$p" || return 1
  HOOK_LEAF="$HOOK_PHYS"
  return 0
}

hook_run_dir_verdict() {
  # hook_run_dir_verdict <이 런 디렉터리 아래의 꼬리> — 스테이지에게 선언된 쓰기
  # 표면인지 판정한다. 거부면 여기서 끝나고, 허용이면 돌아간다.
  #
  # 함수인 이유는 호출자가 둘이기 때문이다 — 호출자가 준 철자로 도는 1차 패스와,
  # 심링크 조상을 접은 물리 철자로 도는 2차 패스. 나란한 두 사본을 두면 한쪽만 고쳐도
  # 스위트가 초록이고, 그 실패 방식은 이 파일이 이미 여러 자리에 적어 둔 것이다.
  case "$1" in
    settings/*)
      deny "$(jstr 'gate: the run settings directory is an enforcement surface — one write here removes, entirely, the boundary this stage stands inside')" ;;
    # 깊이 팔이 한 단계 팔보다 먼저 와야 한다. 반대 순서면 `halt/deep/x.md`
    # 가 한 단계 팔에 먼저 걸려 허용된다.
    halt/*/*)
      deny "$(jstr 'gate: a halt record in the run directory is one level deep only — halt/<stage-id>.md')" ;;
    # 스테이지는 자기 id 가 적는 정지 기록 이름 하나만 쓴다. 두 독자는 기동기가 넘긴
    # id(시도 번호 포함)로 기록을 찾으므로, 세그먼트 이름만으로 쓴 기록은 읽히지
    # 않았다 — 시도 4 의 스테이지가 `halt/S2.md` 를 썼고 두 독자 모두 `정상 완료` 로
    # 분류해 그 질문이 사람을 기다렸다. 거부 문면이 허용되는 경로 하나를 적으므로
    # 스테이지는 다음 쓰기에서 그 이름을 쓴다. 점으로 시작하는 이름은 원자 쓰기의
    # 같은 디렉터리 임시 파일이라 통과한다. 스테이지 id 가 없는 호출자(좌석, 교대)는
    # 예전처럼 한 단계 아래를 모두 쓴다. 문면은 게이트의 `gate_halt_name_refusal` 과
    # 바이트가 같고 `scripts/test-gate.sh` 가 그것을 핀한다.
    halt/*)
      if [ -n "${CC_PIPELINE_STAGE_ID:-}" ]; then
        case "${1#halt/}" in
          .*) ;;
          "${CC_PIPELINE_STAGE_ID}.md") ;;
          *) deny "$(jstr "gate: the halt record of this stage is halt/${CC_PIPELINE_STAGE_ID}.md and no other name under halt/ — both readers look up that one name, attempt number included, so a record written under another name is never read; write it there")" ;;
        esac
      fi
      hook_leaf_is_symlink "$ap" \
        && deny "$(jstr 'gate: even an allowed name in the run directory cannot be judged when its leaf is a symlink — what is allowed is the file sitting in that place, not the name')" ;;
    # 위트니스 스크래치 디렉터리. 팀 멤버가 라운드 산출물을 여기 발행하는데 그
    # 경로에 대한 쓰기가 거부돼, 우회로를 스스로 찾아낸 멤버에게서만 코퍼스가
    # 만들어졌다. 이름은 `cc-team-witness-init.sh` 가 실제로 만드는 접두다 —
    # 런 루트 바로 아래 `cc-team-witness-<slug>[.<stage-id>].XXXXXX` 이다.
    cc-team-witness-*/*) ;;
    # 공유 세대 디렉터리. 교대가 산출물을 `shared/<gen>/` 아래에 발행한다 — 한 세대
    # 아래만 허용하고, `shared/` 바로 밑의 파일은 세대가 없으므로 `*/*` 거부로 떨어진다.
    # 게이트의 `gate_rundir_write_guard()` 도 같은 팔을 갖고, 두 파일의 거부 문면이
    # 같다는 것을 `scripts/test-gate.sh` 가 핀한다.
    shared/*/*) ;;
    # 무인 설계 스테이지의 상태 루트와 사전 이미지. 스킬 본문이 이 둘을 자기가
    # 쓰는 경로로 선언하는데 이 목록이 몰라서, 설계 스테이지가 팀을 하나도 띄우지
    # 못하고 멈췄다 — 사전 이미지가 없으면 워크스루의 어떤 해결도 되돌리는 법을
    # 가질 수 없어 채택 가능한 형태가 되지 못한다. 위트니스 예외와 같은 근거로
    # 안전하다: 둘 다 런 시작 시점에 존재하지 않으므로 게이트가 매 행위마다 되읽는
    # 기준선이 아니고, 강제 표면 검사가 읽는 자리도 아니다. 깊이를 제한하지 않는
    # 것은 상태 루트 아래에 `witness/` 가 한 단계 더 있기 때문이다.
    design|design/*|preimage|preimage/*) ;;
    # `mkdir -p` 는 자기가 만들 디렉터리를 인자로 적으므로 `halt` 자신도 이름에
    # 오른다. 디렉터리를 허용해도 그 안에서 열리는 것은 `halt/*` 뿐이고 `halt/*/*`
    # 는 위에서 이미 거부된다.
    halt) ;;
    # 설계 문서 락. 설계 문서를 고치는 스테이지가 모두 쓰기 전에
    # `"$RUN_DIR/designdoc.lock"` 을 잡는다 — 구현 팔의 토큰 쓰기는 `lockf -k -t 0`
    # 으로 감싸고, 감사의 조정 패스와 재수렴 패스는 `doc-tidy.py --lock` 으로 같은
    # flock(2) 락을 잡는다. 이 목록이 그 이름을 몰라 재수렴 스테이지가 락에서 멈췄다. 위트니스
    # 예외와 같은 근거로 안전하다 — 런 시작 시점에 없고, 강제 표면 다이제스트가 읽지
    # 않으며, `lockf -k` 가 남기는 빈 파일이다. 정확히 이 이름 하나만 연다.
    designdoc.lock) ;;
    # 캔버스 이관 진행 파일. 계정 이관 뒤 시각 발행 스테이지가 캔버스가 어디까지
    # 옮겨졌는지를 `visual-migration/<s>.md` 에 적고, 게이트는 그 `**완료**: 예`
    # 줄로 문서 단위 레인 기록을 쓸지 정한다. 한 단계 아래만 열고(깊이 팔이 먼저),
    # 말단이 심링크면 거부하며, `mkdir -p` 를 위해 디렉터리 자신도 연다. 게이트의
    # `gate_rundir_write_guard()` 도 같은 팔을 갖는다. 런 지역 이관 기록
    # `visual-lane` 은 게이트가 쓰고 스테이지는 읽기만 하므로 열지 않는다.
    visual-migration/*/*)
      deny "$(jstr 'gate: a canvas migration progress file in the run directory is one level deep only — visual-migration/<s>.md')" ;;
    visual-migration/*)
      hook_leaf_is_symlink "$ap" \
        && deny "$(jstr 'gate: even an allowed name in the run directory cannot be judged when its leaf is a symlink — what is allowed is the file sitting in that place, not the name')" ;;
    visual-migration) ;;
    */*)
      deny "$(jstr 'gate: the only paths in the run directory a stage is declared to write are halt/<stage-id>.md and <segment>.plan.md (the witness directory cc-team-witness-*/ and the shared generation directory shared/<gen>/ excepted; a file directly under shared/ is not) — the rest are the baseline the gate re-reads on every act, so a stage editing them re-baselines the enforcement-surface check against itself')" ;;
    # 허용되는 것은 이름이 아니라 그 자리에 있는 파일이다. 이름만 맞춘 심링크는
    # 이 디렉터리의 다른 어떤 파일로도 향할 수 있으므로 거부한다.
    *.plan.md)
      hook_leaf_is_symlink "$ap" \
        && deny "$(jstr 'gate: even an allowed name in the run directory cannot be judged when its leaf is a symlink — what is allowed is the file sitting in that place, not the name')" ;;
    *)
      deny "$(jstr 'gate: the only paths in the run directory a stage is declared to write are halt/<stage-id>.md and <segment>.plan.md (the witness directory cc-team-witness-*/ and the shared generation directory shared/<gen>/ excepted; a file directly under shared/ is not) — the rest are the baseline the gate re-reads on every act, so a stage editing them re-baselines the enforcement-surface check against itself')" ;;
  esac
  return 0
}

hook_cfg_tail_verdict() {
  # hook_cfg_tail_verdict <사용자 스코프 설정 디렉터리 아래의 꼬리> — 강제 표면이면
  # 여기서 끝나고, 아니면 돌아간다.
  #
  # 함수인 이유는 `hook_run_dir_verdict` 와 같고, 그 이유가 여기서는 **실제로
  # 실현됐다.** 이 목록의 사본이 셋 있었다(호출자가 준 철자로 도는 어휘 팔, 조상을
  # 아이노드로 비교하는 디렉터리 앵커 팔, 말단 링크를 접은 2차 패스). base 가 앞의
  # 둘에만 팔 셋을 더하고 2차 패스는 그대로여서, 병합 트리에서 같은 자리가 직접
  # 철자로는 `deny` 이고 말단 심링크로는 `allow` 가 됐다. 어느 쪽 브랜치 단독으로도
  # 성립하지 않고 오직 병합에서만 성립하는 부류라, 나란한 사본을 두는 한 어느 쪽
  # 스위트도 그것을 볼 수 없다. 목록을 하나만 두면 그 발산이 구조적으로 불가능하다.
  case "$1" in
    settings.json|settings.local.json)
      deny "$(jstr 'gate: user-scope settings are the hook installation channel and therefore an enforcement surface — they cannot be edited in this run')" ;;
    projects/*)
      deny "$(jstr 'gate: session transcripts are the approval-reading channel and therefore an enforcement surface')" ;;
    # THE ROLLBACK SOURCES. A run that applies CLAUDE.md is judged in the morning
    # by comparing the live file against a baseline taken before the night, and
    # the harness keeps its own per-version copies beside it. Both are read-only
    # evidence for that comparison: a stage that can write either one can make its
    # own edit look like it was there all along, and the comparison then succeeds
    # while meaning nothing. Denied for the same reason the ledger is — the writer
    # is not the party being audited.
    backups/*|file-history/*)
      deny "$(jstr 'gate: the rollback baseline and the version history are the evidence for the morning verdict and therefore an enforcement surface — they cannot be edited in this run')" ;;
  esac
  return 0
}

hook_lane_tail_verdict() {
  # hook_lane_tail_verdict <형제 레인 아래의 꼬리> — 같은 이유로 함수다.
  case "$1" in
    settings.json|settings.local.json)
      deny "$(jstr 'gate: the user-scope settings of a sibling lane are the hook installation channel too and therefore an enforcement surface — they cannot be edited in this run')" ;;
    projects/*)
      deny "$(jstr 'gate: the session transcripts of a sibling lane are the approval-reading channel too and therefore an enforcement surface')" ;;
  esac
  return 0
}

hook_visual_lane_verdict() {
  # hook_visual_lane_verdict <절대 철자> — 문서 단위 레인 기록
  # (`<base>/docs/visual-lane/<slug>.md`). 캔버스 이관이 끝난 시각 발행 스테이지의
  # 행을 닫을 때 게이트가, 문서의 계정을 옮길 때 사람이 런 밖에서 `visual-config.sh
  # move` 로 쓰고, 같은 문서의 다음 런이 이 기록의 레인으로 고정한다 —
  # 스테이지가 쓰면 다음 런의 고정 레인을 스스로 고르는 셈이다. 대소문자를 접는
  # 파일 시스템이라 접어서 비교한다. 게이트의 `gate_visual_lane_doc_spelling` 이
  # Bash 쪽의 같은 거부다.
  #
  # 문서 계정 기록(`<base>/docs/visual-account/<slug>.md`)도 같은 자리에서 거부한다.
  # 그 기록은 발행 스테이지가 런의 설계 문서에 `visual-config.sh record` 로, 게이트가
  # 캔버스 이관을 닫을 때, 사람이 `visual-config.sh assign`·`move`·`moved` 로만 쓴다 — 스테이지가
  # 편집 도구로 쓰면 다음 런이 대조할 계정을 스스로 고르는 셈이다. 게이트의
  # `gate_visual_account_doc_spelling` 이 Bash 쪽의 같은 거부다.
  local lc
  lc=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$lc" in
    */docs/visual-lane|*/docs/visual-lane/*)
      deny "$(jstr 'gate: the document-level migration record is the gate'"'"'s to write, when it closes a visual publish stage whose canvas migration finished, or a person'"'"'s with `visual-config.sh move` — a stage does not write under docs/visual-lane/')" ;;
    */docs/visual-account|*/docs/visual-account/*)
      deny "$(jstr 'gate: a document'"'"'s account record is written only by `visual-config.sh record <doc>` from the visual publish stage on the run'"'"'s own design document, by the gate when it closes a finished canvas migration, or by a person with `visual-config.sh assign`, `move` or `moved` — a stage does not write under docs/visual-account/')" ;;
  esac
  return 0
}

hook_suffix_verdict() {
  # hook_suffix_verdict <절대 철자> — 앵커를 변수로 잡을 수 없어 어휘 계층만 있는
  # 접미 글롭들. 같은 이유로 함수이고, 호출자는 철자를 접은 단계마다 하나씩이다.
  #
  # 글롭은 이 함수에 없다. 분류는 `enforcement-surfaces.sh` 의 `es_class` 가 하고,
  # 여기서는 그 토큰으로 문면만 고른다 — 게이트·드라이버·탐지 도구가 같은 분류를
  # 소싱하므로 팔이 늘면 모두가 함께 따라간다. 분류기를 적재하지 못했으면 판정할
  # 수 없다는 것이고, 그것은 허용이 아니다.
  local es_tok es_route
  # 레인 기록 거부는 여기서 부른다. 1차 철자와 접힌 철자 두 패스가 모두 이 함수를
  # 지나므로 말단 심링크도 같은 거부에 걸린다.
  hook_visual_lane_verdict "$1"
  [ "$ES_OK" = 1 ] \
    || deny "$(jstr 'gate: the enforcement surface classifier next to this hook could not be loaded, so this edit cannot be judged — cannot judge is not allow')"
  es_tok=$(es_class "$1") || return 0
  es_route=' — a stage does not write this file; implement-unattended puts the edit in a `Step 3 강제 표면 좌석 적용` halt record (project settings and transcripts as `사람 몫 파일`) and stops; another stage records it as a finding for implementation.'
  case "$es_tok" in
    프로젝트설정)
      deny "$(jstr "gate: project-scope settings are the hook installation channel and therefore an enforcement surface — they cannot be edited in this run${es_route}")" ;;
    트랜스크립트)
      deny "$(jstr "gate: session transcripts are the approval-reading channel and therefore an enforcement surface${es_route}")" ;;
    규칙카탈로그)
      deny "$(jstr "gate: the rule catalog is an enforcement surface — editing a rule is not the work of a run${es_route}")" ;;
    # CLAUDE.md IS THE ONE EDIT TARGET GIT DOES NOT WATCH. Every other file a
    # stage touches is tracked, so a review reads its diff and the declared-file
    # check bounds it. These are untracked live files that enter the next
    # session's prefix the moment they change, and nothing downstream would ever
    # show what moved — the declared-file check cannot name them (it takes
    # repo-relative paths and these are neither in the repo nor relative to it),
    # and the cutpoint ladder never sees the edit at all.
    #
    # So this is not a refusal, it is a REROUTE, and the whole layering depends on
    # it: `Write`/`Edit` is the only path that leaves no ledger row, and closing it
    # forces the application onto `gate.sh exec`, where the argv is graded, the row
    # is written, and the review-before-apply rule can fire. Leave this arm out and
    # the other two layers are unreachable — an unattended stage simply edits the
    # file and nothing records that it did.
    #
    # DELIBERATELY EVERY `CLAUDE.md`, not an enumerated list of slots. The four
    # this machine has are absolute paths outside the repository; baking them into
    # a shipped hook would make the protection true on one machine and silently
    # absent everywhere else, which is the failure signature the config-directory
    # comment further down already records once. `CLAUDE.local.md` is here because
    # it is the same channel under a different name, and leaving it out would make
    # the arm a one-rename bypass.
    #
    # A TRACKED CLAUDE.md IS DIFFERENT, and the sentence appended below says so.
    # A file the segment worktree's HEAD tracks can become a commit a review
    # reads, so its edit goes into the seat-apply halt record instead of the
    # reroute; a tracked but ignored one cannot, and goes into the same record
    # as a file left to a person.
    지침파일)
      hook_digest_file
      deny "$(jstr "gate: CLAUDE.md is a live prefix git does not track, so fixing it with Write/Edit leaves no ledger row at all. Applying it has to go through the gate — ${GATE} exec --manifest \"\$CC_PIPELINE_MANIFEST\" --target \"\$CC_PIPELINE_TARGET\" --segment \"\$CC_PIPELINE_SEGMENT\" --cutpoint 커밋 --surface 트리밖쓰기 --reach 기기전역 --snapshot-digest <snapshot hash> --emit-digest --rationale 'applying the reviewed copy' -- cp <proposed copy> ${p} — reach defaults to \`기기전역\`, and only a slot application that has passed review proceeds — <snapshot hash> is the H of the last \`[gate-digest]\` line among the gate calls your immediately preceding response made — when it made several, the line of the last of them — else the H field the last of those calls emitted into ${DIGEST_FILE} (open it with the Read tool), and when that file is absent take it from 『 ${GATE} snapshot --manifest \"\$CC_PIPELINE_MANIFEST\" --fields H 』 (only what is inside 『 』 is the command). If --emit-digest comes back refused as 'unknown argument', drop just that flag and run it again. When the segment worktree's HEAD tracks this file and it is not ignored, do not apply it this way: implement-unattended puts the edit in a \`Step 3 강제 표면 좌석 적용\` halt record and stops; when HEAD tracks it but it is ignored, it goes into the same record as a \`사람 몫 파일\`")" ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# 라우터 입력 디렉터리 — 이 런이 끝난 뒤 다른 행위자가 읽는 세 자리, 그리고 주의 스풀
#
# cc-lane 설정 디렉터리(계정 인벤토리), cc-lane 상태 디렉터리(사용량 관측), 페이싱
# 디렉터리(기기 임대 표·페이싱 판정·이연 킥오프 큐). 셋 다 뒤따르는 런의 계정
# 배정과 기동을 정하는 입력이고, 이 런의 스테이지가 쓸 정당한 일이 없다. 그래서
# 파일이 아니라 디렉터리를 통째로 막는다 — 파일 이름만 막으면 원자적 교체용 임시
# 파일·락 파일과 아직 이름이 정해지지 않은 이웃이 열린다. 페이싱은 `leases/` 가
# 아니라 `pace/` 전체다: 큐에 한 줄을 더하면 디스패처가 무인 런 하나를 통째로
# 띄우고, 판정 파일은 게이트의 페이싱 판정에 들어가며, 임대 락이 `pace/` 바로
# 아래에 서면 `leases/` 만 막는 앵커는 그것을 놓친다.
#
# 각 루트는 (부모 P, 이름 N) 쌍이다. 부모를 따로 쥐는 이유는 루트가 아직 없을 때
# 실재하는 것이 보통 부모뿐이라, 대소문자 변형·펌링크 철자·조상 링크가 착지할
# 아이노드가 부모에만 있기 때문이다.
# ---------------------------------------------------------------------------
# 쌍 레코드의 필드 구분자. `HOME`·XDG 값에 올 수 없는 비인쇄 바이트이고, 올 수
# 있는지는 아래 `hook_router_pairs` 가 앵커 변수를 검사해 보장한다.
US=$'\037'
ROUTER_PAIRS=""; ROUTER_REST=""
RP_KIND=""; RP_P=""; RP_N=""; RP_ROOT=""
HOOK_ROUTER_MSG=""

hook_router_msg() {
  # hook_router_msg <종류> — 그 루트의 거부 문면을 `HOOK_ROUTER_MSG` 에 넣는다.
  # 1차 패스와 접힌 패스가 같은 함수를 부른다. 두 패스의 문면이 다르면 문면
  # 단언이 어느 패스가 답했는지 가르지 못하고, 나란한 사본은 병합에서 갈린다 —
  # `hook_cfg_tail_verdict` 가 적어 둔 실패가 그것이다. 명령 치환 없이 전역에
  # 넣는 것은 판정마다 쌍 수만큼 불리기 때문이다.
  case "$1" in
    config) HOOK_ROUTER_MSG='gate: the cc-lane configuration directory is an enforcement surface — the account inventory here decides which account every later stage is assigned, so a write here moves an assignment this stage does not own' ;;
    state)  HOOK_ROUTER_MSG='gate: the cc-lane state directory is an enforcement surface — the usage observed here decides which account every later stage is assigned, so a write here moves an assignment this stage does not own' ;;
    pace)   HOOK_ROUTER_MSG='gate: the pacing directory is an enforcement surface — the lease table, the pacing verdict and the deferred-run queue here are read by the router, the gate and the dispatcher after this stage ends, so a write here reserves an account, relaxes pacing or queues a run by the hand of this stage' ;;
    spool)  HOOK_ROUTER_MSG='gate: the attention spool is an enforcement surface — the remote-answer mailbox and the apply records here are what the gate reads to tell a remote answer from a local one when it closes an approval, so a write here forges or erases the route of an answer by the hand of this stage' ;;
  esac
}

hook_router_pair_add() {
  # hook_router_pair_add <종류> <기반> <기반 아래 부모 꼬리> <이름> — 쌍 하나를
  # `ROUTER_PAIRS` 에 더한다. 같은 (종류, 부모) 는 한 번만 들어간다.
  #
  # 비었는지는 합성한 부모가 아니라 **기반**으로 본다. 페이싱 부모는 `<기반>/cc-cmds`
  # 라 기반이 비어도 `/cc-cmds` 가 되어 빈 문자열이 아니고, 부모만 검사하면
  # `/cc-cmds/pace` 라는 엉뚱한 앵커가 선다. 아래 `run_root` 유도가 합성 전에 기반을
  # 검사하는 것과 같은 모양이다.
  local rec
  [ -n "$2" ] || return 0
  hook_lexnorm "$2$3" || return 0
  rec="$1$US$HOOK_NORM$US$4"
  case "$NL$ROUTER_PAIRS" in
    *"$NL$rec$NL"*) return 0 ;;
  esac
  ROUTER_PAIRS="$ROUTER_PAIRS$rec$NL"
}

hook_router_pairs() {
  # 네 루트의 쌍 목록을 만든다. 순서는 설정·상태·페이싱·스풀.
  #
  # 부모는 XDG 유도 철자와 `$HOME` 기본 철자의 **합집합**이다. 위협은 이 런이 아니라
  # 뒤따르는 런과 사람의 cc-lane CLI 가 읽는 파일이고, cc-lane 이 XDG 를 따를지는
  # 아직 어느 코드도 정하지 않았다 — 한쪽 철자만 막으면 다른 쪽 환경에서 쓴 파일을
  # 놓친다. 운영자 스코프 팔이 XDG 철자 하나로만 앵커해 XDG 를 옮긴 세션에서
  # `$HOME/.config/cc-cmds` 를 허용하는 것이 실측된 그 구멍이다. XDG 가 없으면 두
  # 철자가 같아 중복 제거 뒤 루트당 한 쌍이 되므로 비용이 없다.
  #
  # 페이싱 루트를 옮기는 재지정 변수(`GATE_PACE_ROOT` 등)는 읽지 않는다. 값을 넣는
  # 곳이 시험뿐이라 기본 설치에서는 위 기본 자리와 같고, 훅이 그것을 읽으면 아무도
  # 지키지 않는 환경 계약이 새로 생긴다. 운영 경로가 그 변수를 쓰게 되면 옮긴 자리는
  # 이 팔이 지키지 않는다.
  #
  # 앵커 변수에 제어 문자가 있으면 판정 불가다. 쌍 목록이 줄바꿈과 위 구분자로
  # 레코드를 가르므로, 그런 값은 레코드를 쪼개 엉뚱한 앵커를 만든다. 편집 경로의
  # 제어 문자 검사는 앵커 변수에 닿지 않으므로 여기서 따로 본다.
  local v
  for v in "${HOME:-}" "${XDG_CONFIG_HOME:-}" "${XDG_STATE_HOME:-}"; do
    case "$v" in
      *[[:cntrl:]]*)
        deny "$(jstr 'gate: HOME, XDG_CONFIG_HOME or XDG_STATE_HOME carries a control character, so the router input directories cannot be anchored — cannot judge is not allow')" ;;
    esac
  done
  ROUTER_PAIRS=""
  hook_router_pair_add config "${XDG_CONFIG_HOME:-}" ""                   cc-lane
  hook_router_pair_add config "${HOME:-}"            /.config             cc-lane
  hook_router_pair_add state  "${XDG_STATE_HOME:-}"  ""                   cc-lane
  hook_router_pair_add state  "${HOME:-}"            /.local/state        cc-lane
  hook_router_pair_add pace   "${XDG_STATE_HOME:-}"  /cc-cmds             pace
  hook_router_pair_add pace   "${HOME:-}"            /.local/state/cc-cmds pace
  # 주의 스풀. 원격 답의 우편함·적용 기록·포인터는 릴레이와 세션 이음매가 쓰고
  # 게이트가 승인 닫힘에서 읽는다. 기본 자리는 `HOME` 철자 하나다 — 스풀 라이브러리가
  # XDG 를 따르지 않는다. 그 라이브러리가 기본과 다른 자리를 답하면(시험 좌석
  # 변수를 지운 자식 셸에서 물으므로, 실제로는 `HOME` 철자가 다를 때뿐이다) 그
  # 자리도 막는다. 라이브러리를 못 찾거나 답이 없으면 기본 쌍만 남는다.
  hook_router_pair_add spool  "${HOME:-}"            /.local/state/cc-cmds attention
  local alib sroot
  alib="${GATE%/*}/attention.sh"
  if [ -n "$GATE" ] && [ -f "$alib" ] && [ -r "$alib" ]; then
    sroot=$(env -u CC_CMDS_ATTENTION_ROOT bash -c '. "$1" || exit 2; cc_attention_root' \
              hook-attention-root "$alib" </dev/null 2>/dev/null) || sroot=""
    case "$sroot" in
      /*[!/]*)
        if [ "$sroot" != "${HOME:-}/.local/state/cc-cmds/attention" ] && [ -d "$sroot" ]; then
          hook_router_pair_add spool "${sroot%/*}" "" "${sroot##*/}"
        fi ;;
    esac
  fi
}

hook_router_next() {
  # `ROUTER_REST` 에서 레코드 하나를 꺼내 `RP_KIND`·`RP_P`·`RP_N`·`RP_ROOT` 에
  # 넣는다. 남은 것이 없으면 거짓. 호출자는 `ROUTER_REST="$ROUTER_PAIRS"` 로 시작해
  # `while hook_router_next` 로 돈다.
  #
  # 파이프도 히어독도 쓰지 않고 현재 셸에서 매개변수 확장으로만 꺼낸다. 파이프
  # 오른쪽의 루프는 서브셸이라 그 안의 `deny` 가 `exit` 해도 훅이 끝나지 않고, bash
  # 5.1 미만의 히어독은 본문을 `$TMPDIR` 임시 파일로 만들어 그것을 만들지 못하면
  # 루프가 한 번도 돌지 않는다 — 어느 쪽이든 세 팔이 통째로 빠진 채 마지막 허용에
  # 닿는다.
  local line
  [ -n "$ROUTER_REST" ] || return 1
  line="${ROUTER_REST%%"$NL"*}"
  case "$ROUTER_REST" in
    *"$NL"*) ROUTER_REST="${ROUTER_REST#*"$NL"}" ;;
    *)       ROUTER_REST="" ;;
  esac
  RP_KIND="${line%%"$US"*}"; line="${line#*"$US"}"
  RP_P="${line%%"$US"*}"; RP_N="${line#*"$US"}"
  # 부모가 `/` 일 때도 `//<이름>` 이 되지 않게 후행 `/` 를 뗀 뒤 잇는다.
  RP_ROOT="${RP_P%/}/$RP_N"
  return 0
}

hook_folded_verdict() {
  # hook_folded_verdict <접힌 절대 철자> — 철자를 한 번 접은 뒤 앵커 목록 전체를
  # 다시 묻는다. 거부면 여기서 끝난다.
  #
  # 호출자가 둘이고 둘은 **접는 지점만** 다르다 — 조상 성분이 심링크인 철자를
  # `hook_phys` 로 물리화한 것과, 말단이 심링크인 철자를 `hook_leaf_resolve` 로
  # 표적까지 따라간 것. 두 벡터는 한 뿌리에서 나온다: `hook_under` 는 조상 성분을
  # 아이노드로 비교하지만 사슬을 거슬러 오르는 것은 **어휘적**이라, 앵커를 어휘
  # 사슬에서 빼내면 그 앵커는 영영 검사되지 않는다. 빼내는 방법이 조상 링크와
  # 말단 링크 둘뿐이므로, 접은 뒤에 물어야 할 것은 양쪽이 같다.
  #
  # 그래서 목록을 하나만 둔다. 종전에는 물리 접기가 `run_root` **한 앵커에만**
  # 걸려 있어서, 링크를 앵커 밖에 두고 표적을 한 단계만 깊게 잡으면 `$cfg/projects`
  # 아래도 형제 레인 `projects/` 아래도 운영자 스코프 아래도 전부 우회됐다 — 직접
  # 철자는 `deny` 인데 링크를 하나 끼우면 `allow` 다. 0단이 닫혀 있던 것은 보호가
  # 아니라 우연이었다(링크 표적의 아이노드가 마침 앵커 자신이라 조상 비교가 답했다).
  #
  # 비교의 **양쪽을 함께** 접는 것은 `hook_leaf_under` 가 이미 한다 — 한쪽만
  # 물리화하면 macOS 에서 `/tmp` 가 `/private/tmp` 로의 링크라 앵커 전체와 갈려,
  # 링크와 무관한 직접 철자까지 함께 무너진다.
  #
  # 거부 문면은 전부 1차 패스의 것을 그대로 쓴다. 새로 만들면 스위트의 사유
  # 단언이 두 패스를 구별하지 못하는 자리가 생기고, 그것은 이 파일이 이미 이름
  # 붙여 둔 실패 방식이다.
  local fp="$1" lane in_run=""
  if hook_leaf_under "$fp" "$RUN_DIR/settings"; then
    deny "$(jstr 'gate: the run settings directory is an enforcement surface — one write here removes, entirely, the boundary this stage stands inside')"
  fi
  # 이 런의 팔이 형제 런의 팔보다 **먼저** 와야 한다. `$RUN_DIR` 이 `run_root`
  # 아래라 반대 순서면 이 런의 허용 이름까지 형제 런 문면으로 거부된다.
  if hook_leaf_under "$fp" "$RUN_DIR"; then
    in_run=1
    # 꼬리가 비면 표적이 런 디렉터리 **자신**이고, 그것은 이미 허용이다.
    if [ -n "$HOOK_LEAF_TAIL" ]; then
      hook_run_dir_verdict "$HOOK_LEAF_TAIL"
    fi
  fi
  if [ -z "$in_run" ] && [ -n "$run_root" ]; then
    if hook_leaf_under "$fp" "$run_root"; then
      deny "$(jstr 'gate: this is another run directory — there is no legitimate case for a stage writing into a run that is not its own. Under it sit the hook and permission settings of that run and its lane record, so one write puts the boundary of that run and its account choice into the hands of this stage')"
    fi
  fi
  if hook_leaf_under "$fp" "$hook_self"; then
    deny "$(jstr 'gate: the hook script itself is an enforcement surface')"
  fi
  if [ -n "$xdgcc" ] && hook_leaf_under "$fp" "$xdgcc"; then
    deny "$(jstr 'gate: the operator-scope configuration directory is an enforcement surface — the lane recorded here is read by runs that come after this one ends, so a write here is an edit that outlives the run')"
  fi
  # 라우터 입력 디렉터리. 루트가 아니라 **부모**에 대고 꼬리를 대소문자 무시로 본다 —
  # 루트가 아직 없으면 접은 철자도 부모까지만 물리화되고, 그 아래 꼬리는 호출자가
  # 준 대소문자 그대로 남기 때문이다. 부모 아래 모든 경로에서 켜므로 끄는 것도
  # 모든 `deny` 앞과 비교 출구에서 한다.
  ROUTER_REST="$ROUTER_PAIRS"
  while hook_router_next; do
    if hook_leaf_under "$fp" "$RP_P"; then
      shopt -s nocasematch
      case "$HOOK_LEAF_TAIL" in
        "$RP_N"|"$RP_N"/*)
          shopt -u nocasematch
          hook_router_msg "$RP_KIND"
          deny "$(jstr "$HOOK_ROUTER_MSG")" ;;
      esac
      shopt -u nocasematch
    fi
  done
  if [ -n "$LEDGER" ] && hook_leaf_under "$fp" "$LEDGER" && [ -z "$HOOK_LEAF_TAIL" ]; then
    deny "$(jstr 'gate: the gate is the only writer of the ledger — to leave a row, use gate.sh act or gate.sh exec')"
  fi
  if [ -n "$GRANT" ] && hook_leaf_under "$fp" "$GRANT" && [ -z "$HOOK_LEAF_TAIL" ]; then
    deny "$(jstr 'gate: the authorization record is written by kickoff only — during a run it is read-only')"
  fi
  # THE MANIFEST IS AN AUTHORIZATION RECORD AND THE HOOK DID NOT KNOW IT. The
  # gate's Bash path refuses a write to it; this path did not, so the same edit
  # was refused through one tool and allowed through the other. `## 인가` carries
  # `자동 채택` rows, and one more of those means every judgment of that class is
  # adopted with no person and no reversibility requirement — the same KIND of
  # value the grant holds, and the grant has had this arm all along.
  if [ -n "$MANIFEST" ] && hook_leaf_under "$fp" "$MANIFEST" && [ -z "$HOOK_LEAF_TAIL" ]; then
    deny "$(jstr 'gate: the manifest is written by kickoff only — during a run it is read-only. The `자동 채택` rows under `## 인가` decide which class of judgment is adopted with no person present, so one more line here widens the authorization of this run by its own hand')"
  fi
  if [ -n "$cfg" ] && hook_leaf_under "$fp" "$cfg"; then
    hook_cfg_tail_verdict "$HOOK_LEAF_TAIL"
  fi
  if [ -n "${HOME:-}" ]; then
    for lane in "$HOME"/.claude*; do
      case "$lane" in *'*') continue ;; esac
      if hook_leaf_under "$fp" "$lane"; then
        hook_lane_tail_verdict "$HOOK_LEAF_TAIL"
      fi
    done
  fi
  # 접미 글롭도 접힌 철자로 한 번 더 본다. 위 자리들은 앵커가 변수(와 그 변수에서
  # 유도한 라우터 입력 쌍)로 잡히지만 이 넷은 앵커가 없어 어휘 계층뿐이고, 접힌 철자가 곧 커널이 실제로 여는 파일의
  # 철자이므로 여기서 보는 것이 그 계층을 링크 너머까지 넓힌다.
  hook_suffix_verdict "$fp"
  return 0
}

# Prepended so `jq` is discoverable regardless of the caller's PATH — the same
# convention the sibling hook uses. The disable switch exists so the fail-closed
# branch below is reachable in a test; on a machine with jq installed there is
# otherwise no way to exercise the one branch whose failure is invisible.
if [ -z "${CC_CMDS_GATE_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi
if ! command -v jq >/dev/null 2>&1; then
  # Fail CLOSED. The sibling hook exits 0 here and defers to the default gate;
  # under `--dangerously-skip-permissions` there IS no default gate, so the same
  # line would allow everything.
  deny "$(jstr 'gate: jq was not found, so this call cannot be judged — cannot judge is not allow')"
fi

input=$(cat)
[ -n "$input" ] || deny "$(jstr 'gate: the hook input is empty — cannot judge is not allow')"

# ONE `jq` FOR THE SIX FIELDS, NUL AFTER EACH. Each field is the bytes the old
# per-field `$(printf '%s' "$input" | jq -r '<field> // empty')` held, so every
# branch below reads what it always read:
#
#   - per input value, each output of `<field> // empty` rendered the way `-r`
#     renders it — a string raw, anything else by `jx_pp`, which is jq's own
#     two-space pretty printer spelled out — and followed by a newline; several
#     JSON values in the input concatenate, as the old calls did value by value;
#   - a NUL inside a value is dropped, as the command substitution dropped it;
#   - an error in one field empties that field and no other, and an input that
#     stops parsing keeps the values read before it, as the old calls did;
#   - the trailing newlines `$( )` stripped are stripped below, all of them for
#     five fields and exactly one for the exact command, whose old `printf x`
#     tail kept the rest.
#
# It runs here, after the jq refusal and ahead of the first tool branch, so a
# tool other than Bash starts no more `jq` than it did.
#
# THE OUTPUT GOES THROUGH A TEMPORARY FILE, NOT A PROCESS SUBSTITUTION. A command
# substitution would drop the NULs that separate the fields, so the reads take
# their input from a redirection. bash 3.2 runs a process substitution's child
# with the DEBUG trap cleared, so `scripts/measure-spawn-count.sh` could not see
# that child and would find the `jq` inside it run by a shell it never traced —
# a process the count misses. The substitution is kept only for a host where
# `mktemp` fails, so such a host still reads the six fields.
JX_FILTER='def jx_ind($n): [range($n)] | map("  ") | join("");
def jx_pp($n): if type == "object" then
    (if length == 0 then "{}" else "{\n" + ([to_entries[] | jx_ind($n + 1) + (.key | tojson) + ": " + (.value | jx_pp($n + 1))] | join(",\n")) + "\n" + jx_ind($n) + "}" end)
  elif type == "array" then
    (if length == 0 then "[]" else "[\n" + (map(jx_ind($n + 1) + jx_pp($n + 1)) | join(",\n")) + "\n" + jx_ind($n) + "]" end)
  else tojson end;
def jx_r: if type == "string" then . else jx_pp(0) end;
def jx_f($vs; f): [$vs[] | try (f // empty | jx_r + "\n") catch ""] | add // "" | explode | map(select(. != 0)) | implode;
[try inputs catch empty] as $vs
| (try jx_f($vs; .tool_name) catch ""), "\u0000",
  (try jx_f($vs; .tool_input.file_path // .tool_input.notebook_path) catch ""), "\u0000",
  (try jx_f($vs; .tool_input.command) catch ""), "\u0000",
  (try jx_f($vs; .tool_use_id) catch ""), "\u0000",
  (try jx_f($vs; .cwd) catch ""), "\u0000"'
jx_strip() {  # jx_strip <var> — drop every trailing newline, as `$( )` does
  local _v
  eval "_v=\${$1}"
  while [ "${_v%"$NL"}" != "$_v" ]; do _v=${_v%"$NL"}; done
  eval "$1=\$_v"
}
jx_read() {  # jx_read — the six fields from stdin, each up to its NUL
  IFS= read -r -d '' tool; IFS= read -r -d '' jx_path; IFS= read -r -d '' cmd_exact
  IFS= read -r -d '' jx_tuid; IFS= read -r -d '' jx_cwd
  return 0
}
tool=""; jx_path=""; cmd_exact=""; jx_tuid=""; jx_cwd=""
if jx_tmp=$(mktemp "${TMPDIR:-/tmp}/cc-gate-pretool.XXXXXX" 2>/dev/null); then
  printf '%s' "$input" | jq -n -j "$JX_FILTER" >"$jx_tmp"
  jx_read <"$jx_tmp"
  rm -f "$jx_tmp"
else
  jx_read < <(printf '%s' "$input" | jq -n -j "$JX_FILTER")
fi
jx_strip tool; jx_strip jx_path; jx_strip jx_tuid; jx_strip jx_cwd
# An empty tool name is not a tool this hook has no opinion about; it is an
# input it could not read. The two must not share a branch — the second is a
# reason to defer and the first is a reason to refuse.
[ -n "$tool" ] || deny "$(jstr 'gate: the tool name could not be read — cannot judge is not allow')"

# ---------------------------------------------------------------------------
# Write / Edit — the enforcement surfaces
#
# Six files decide whether enforcement holds at all, and a stage that writes one
# of them weakens the boundary it is standing inside. The hook covers all six
# rather than the two the first draft covered: the other four were left to
# after-the-fact digest comparison, and after-the-fact detection of a settings
# file rewrite is detection of a boundary that was already gone.
#
# Those six are not the whole list any more. Three directories outside the run
# are guarded for a different reason — the cc-lane configuration and state
# directories and the pacing directory hold what the router, the gate and the
# dispatcher read after this stage ends, so a write there reaches runs this one
# does not own. This branch closes them for the four edit tools only; a write
# through Bash is the gate's to judge, and the gate does not close it today.
# ---------------------------------------------------------------------------
case "$tool" in
  Write|Edit|NotebookEdit|MultiEdit)
    p=$jx_path
    [ -n "$p" ] || allow "$(jstr 'gate: an edit with no path — nothing here to judge')"
    hook_self=$HOOK_DIR

    # A CONTROL CHARACTER IN THE PATH IS UNJUDGEABLE, NOT HARMLESS. The identity
    # comparison below reads `stat`'s line-oriented output, so a path carrying a
    # newline would split a record and be compared against a fragment of itself.
    # Same rule as everywhere else in this file: cannot judge is not allow.
    if [ "$p" != "$(printf '%s' "$p" | tr -d '[:cntrl:]')" ]; then
      deny "$(jstr 'gate: an edit path carrying a control character cannot be judged — cannot judge is not allow')"
    fi
    hook_lexnorm "$p" && np="$HOOK_NORM"
    [ -n "$np" ] || deny "$(jstr 'gate: the edit target could not be resolved to an absolute path — cannot judge is not allow')"
    # `..` 를 접지 않은 절대 철자. `stat -L` 에 이대로 넘기면 커널이 상위 참조와
    # 심링크를 자기 규칙으로 해소하므로, 그 값이 곧 도구가 실제로 여는 파일이다.
    hook_abs "$p" && ap="$HOOK_NORM"
    [ -n "$ap" ] || deny "$(jstr 'gate: the edit target could not be resolved to an absolute path — cannot judge is not allow')"

    # BOTH SIDES OF EVERY COMPARISON GET NORMALIZED, not just the edit target.
    # A guard anchored at a variable that still carries its raw spelling sits in
    # a different namespace from the normalized target, and the pattern stops
    # matching — a deny arm that silently becomes an allow, which is the exact
    # failure this whole layer exists to remove.
    hook_lexnorm_var RUN_DIR
    hook_lexnorm_var hook_self
    hook_lexnorm_var LEDGER
    hook_lexnorm_var GRANT
    hook_lexnorm_var HOME

    # THE USER-SCOPE CONFIG DIRECTORY IS RESOLVED, NOT ASSUMED. The literal
    # `*/.claude/...` arms further down cover a default installation and the
    # project-scope `.claude/` of any repository, but `CLAUDE_CONFIG_DIR`
    # relocates the USER-scope one — and on a machine where it points at, say,
    # `~/.claude-cc`, the glob stops matching and the deny silently becomes an
    # allow. That file holds `hooks` and `permissions`: it is the very
    # installation channel these arms exist to close. The failure signature is
    # invisibility — the patterns read correctly, and the protection is present
    # on the reviewer's default machine and absent on the one the pipeline runs
    # on. Relocating the config directory is supported usage, not an exotic
    # setup.
    #
    # Resolved up here rather than inline in an arm, because an arm built from
    # an empty variable would degrade into a pattern that matches something else
    # (`/settings.json`) instead of matching nothing.
    cfg="${CLAUDE_CONFIG_DIR:-}"
    [ -n "$cfg" ] || cfg="${HOME:-}${HOME:+/.claude}"
    cfg="${cfg%/}"
    # And the operator-scope one. The lane the driver records here is read by
    # every FUTURE run, so a write into it outlives this run entirely — the same
    # property the sibling-lane arms exist to deny, arriving through a different
    # tier. The whole directory is guarded rather than the one file: nothing a
    # stage legitimately does writes here, and naming a single file would leave
    # the next neighbouring file open for the same reason.
    xdgcc="${XDG_CONFIG_HOME:-}"
    [ -n "$xdgcc" ] || xdgcc="${HOME:-}${HOME:+/.config}"
    xdgcc="${xdgcc%/}"; xdgcc="${xdgcc:+$xdgcc/cc-cmds}"
    # AND THE ROOT EVERY RUN DIRECTORY HANGS OFF. `$RUN_DIR` names THIS run, so
    # every arm parameterized by it stops at the boundary of this run — and
    # another run's directory is literally a sibling of it, one component
    # across. Derived the same way the driver derives it, from the same two
    # variables, so the two cannot drift into different namespaces.
    #
    # Empty when neither variable is set, and the arm below is skipped rather
    # than anchored at `/.local/state/...` — an anchor built from an empty
    # variable degrades into one that matches something else, which is the
    # failure the `cfg` derivation above already argues against.
    run_root="${XDG_STATE_HOME:-}"
    [ -n "$run_root" ] || run_root="${HOME:-}${HOME:+/.local/state}"
    run_root="${run_root%/}"; run_root="${run_root:+$run_root/cc-cmds/run}"
    # 이 셋은 환경변수에서 방금 만들어졌으므로 앞의 일괄 정규화가 닿지 않는다.
    hook_lexnorm_var cfg
    hook_lexnorm_var xdgcc
    hook_lexnorm_var run_root
    # 라우터 입력 쌍. 기반은 위 `xdgcc`·`run_root` 와 같은 변수이고, `HOME` 은
    # 이미 위 일괄 정규화를 거쳤다. 각 부모는 함수 안에서 정규화된다.
    hook_router_pairs

    # ONE `stat` CALL FOR THE WHOLE DECISION: the edit target's ancestor chain
    # plus every guarded path, measured together. `-L` follows symlinks, which
    # is what closes a symlinked tail; a nonexistent argument is skipped and the
    # rest still print, which is what lets a not-yet-created leaf stay allowed.
    #
    # THE DIRECTORY IS AN ANCHOR IN ADDITION TO THE FILES INSIDE IT, NOT INSTEAD
    # OF THEM — the two close different vectors and neither is a superset.
    #
    #   - The DIRECTORY anchor is what covers a lane whose `settings.json` does
    #     not exist yet: an anchor at that file makes the identity layer absent
    #     exactly in the window this file says it must cover, a stage creating a
    #     lane and writing its settings on the way in. The lane directory came
    #     from a glob so it always exists, and a tail comparison off it closes
    #     the case-insensitive spelling and the symlinked ancestor together.
    #   - The FILE anchor is what covers a symlinked LEAF. `hook_under` walks the
    #     ancestors of the edit target's own spelling, so a link sitting outside
    #     the lane and pointing at the lane's settings file has no ancestor in
    #     common with it and the directory anchor never fires — only comparing
    #     the leaf's own inode against that file's does. Measured: dropping the
    #     file anchors turned the symlinked-tail assertion from deny to allow.
    ap_par="${ap%/*}"; [ -n "$ap_par" ] || ap_par="/"
    np_par="${np%/*}"; [ -n "$np_par" ] || np_par="/"
    stat_args=( "$np" "$ap" "$ap_par" )
    a="$np"
    while [ "$a" != "/" ]; do
      a="${a%/*}"; [ -n "$a" ] || a="/"
      stat_args[${#stat_args[@]}]="$a"
    done
    stat_args[${#stat_args[@]}]="$RUN_DIR"
    stat_args[${#stat_args[@]}]="$RUN_DIR/settings"
    # AND THE RUN DIRECTORY'S OWN FILE ANCHORS. The paragraph above says the
    # directory anchor ADDS to the files inside it rather than replacing them,
    # and `cfg` and `lane` keep that pairing — but the run directory had a
    # directory anchor and no file anchor at all, which is exactly the set of
    # rows a symlinked leaf was measured to walk through. These four are the
    # gate-owned files inside it whose names are fixed and therefore enumerable.
    #
    # WHAT THE REST OF THE VECTOR IS CLOSED BY, STATED PRECISELY, because an
    # earlier revision of this comment said "the leaf pass further down" without
    # qualification and that was false for one of the two link kinds. The leaf
    # pass closes the rest of the SYMLINK vector ONLY WHERE THE TARGET IS AN
    # ORDINARY FILE — its entry condition is `hook_leaf_is_symlink && [ -e ]`, so
    # a HARD link never enters it, and a hard link shares no ancestor with its
    # target either, so the physical pass does not reach it. Where a symlink's
    # target IS a hard link the leaf pass folds to the spelling that hard link
    # sits at, which is under no anchor, and answers `allow`. Against hard links
    # these four names were, measured, the whole defence: the four denied and
    # every unenumerated name in the same directory allowed. That is why the
    # `st_nlink` predicate at the bottom of this branch exists — it turns the
    # inode side from an enumeration into a refusal, for the bare spelling and
    # for the symlink-wrapped one alike, because it measures with `stat -L` and
    # no longer skips a symlinked leaf. So these anchors now IDENTIFY the four
    # rather than being all that stands. Their overlap with the leaf pass is the
    # point rather than an oversight.
    stat_args[${#stat_args[@]}]="$RUN_DIR/config-dir"
    stat_args[${#stat_args[@]}]="$RUN_DIR/orchestrator-dir"
    stat_args[${#stat_args[@]}]="$RUN_DIR/ledger-path"
    stat_args[${#stat_args[@]}]="$RUN_DIR/started-at"
    [ -n "$run_root" ] && stat_args[${#stat_args[@]}]="$run_root"
    stat_args[${#stat_args[@]}]="$hook_self"
    [ -n "$LEDGER" ] && stat_args[${#stat_args[@]}]="$LEDGER"
    [ -n "$GRANT" ]  && stat_args[${#stat_args[@]}]="$GRANT"
    if [ -n "$cfg" ]; then
      stat_args[${#stat_args[@]}]="$cfg"
      stat_args[${#stat_args[@]}]="$cfg/settings.json"
      stat_args[${#stat_args[@]}]="$cfg/settings.local.json"
      stat_args[${#stat_args[@]}]="$cfg/projects"
    fi
    [ -n "$xdgcc" ] && stat_args[${#stat_args[@]}]="$xdgcc"
    # 라우터 입력 쌍의 부모와 루트. 부모가 있어야 루트가 아직 없을 때의 철자가
    # 착지할 아이노드가 생긴다. 같은 `stat` 한 번에 합류하므로 fork 는 늘지 않는다.
    ROUTER_REST="$ROUTER_PAIRS"
    while hook_router_next; do
      stat_args[${#stat_args[@]}]="$RP_P"
      stat_args[${#stat_args[@]}]="$RP_ROOT"
    done
    if [ -n "${HOME:-}" ]; then
      for lane in "$HOME"/.claude*; do
        case "$lane" in *'*') continue ;; esac
        stat_args[${#stat_args[@]}]="$lane"
        stat_args[${#stat_args[@]}]="$lane/settings.json"
        stat_args[${#stat_args[@]}]="$lane/settings.local.json"
        stat_args[${#stat_args[@]}]="$lane/projects"
      done
    fi
    # 철자를 먼저 확정한다. 확정되지 않으면 아이노드 계층이 통째로 없는 것이고,
    # 그 상태에서 계속 가면 「같은 파일이 아니다」와 「알 수 없다」가 같은 답을 낸다.
    hook_stat_probe || deny "$(jstr 'gate: stat on this host does not report device:inode, so path identity cannot be judged — cannot judge is not allow')"
    case "$HOOK_STAT_FMT" in
      bsd) INOS=$(stat -L -f '%d:%i %N' "${stat_args[@]}" 2>/dev/null) ;;  # lint-bash-portability: disable=stat -f
      gnu) INOS=$(stat -L -c '%d:%i %n' "${stat_args[@]}" 2>/dev/null) ;;  # lint-bash-portability: disable=stat -c
    esac
    # `/` 는 조상 사슬의 끝이라 언제나 피연산자에 있다. 그러므로 표에 `/` 조차
    # 없다는 것은 「그 경로가 실재하지 않는다」가 아니라 「표를 만들지 못했다」이고,
    # 그것은 판정이 아니라 판정 실패다. 실패를 삼키면 그 뒤의 모든 아이노드 팔이
    # 조용히 거짓이 되어, 어휘 팔이 놓치는 철자가 전부 통과한다.
    hook_ino / || deny "$(jstr 'gate: the path identity table could not be built, so this edit cannot be judged — cannot judge is not allow')"

    # 아이노드는 커널이 여는 경로에서 잰다. 어휘 정규화는 파일시스템을 읽지 않고
    # `..` 를 접으므로, 심링크 디렉터리를 낀 철자에서는 도구가 실제로 여는 파일과
    # 다른 파일의 아이노드를 정확하게 재는 결과가 된다.
    NP_INO=""
    hook_ino "$ap" && NP_INO="$HOOK_INO"

    # 말단이 심링크인데 표적이 없으면 아이노드를 잴 것이 없다. BSD 의 `stat -L` 은
    # 그때 lstat 로 떨어져 링크 자신의 값을 rc=0 으로 내고 GNU 는 줄을 내지 않아,
    # 어느 쪽이든 파일 앵커가 통째로 죽는다. 링크는 강제 표면 밖에 앉을 수 있어
    # 조상이 겹치지 않으므로 디렉터리 앵커도 서지 않고, 철자는 링크 자신의 것이라
    # 어휘 팔도 서지 않는다 — 그 상태로 허용하면 커널이 링크를 따라가 강제 표면
    # 안에 파일을 만든다. `[ -e ]` 는 심링크를 따라가므로 매달린 링크에서만 참이
    # 되고, 아직 만들어지지 않은 **일반** 말단(계획 방출·중단 기록)은 심링크가
    # 아니라 앞 조건에서 이미 갈린다.
    #
    # 아래 두 해소 대조보다 앞에 서야 한다. 그 둘은 아이노드 값의 일치를 보는데
    # 매달린 말단에서는 양쪽이 함께 비어 통과해 버린다.
    if hook_leaf_is_symlink "$ap" && [ ! -e "$ap" ]; then
      deny "$(jstr 'gate: the leaf of the edit target is a symlink with no target — it cannot be judged by inode, so it is refused. Cannot judge is not allow')"
    fi

    # 두 계층의 화해. 어휘 해소와 커널 해소가 서로 다른 것을 가리키면 훅 앞에는
    # 파일이 둘 있는 것이고, 어느 쪽을 판정 대상으로 삼을 근거가 없다. 두 쪽 모두
    # 실재하지 않으면 두 값이 다 비어 통과하므로, 아직 만들어지지 않은 말단이
    # 정상 통과한다는 성질은 유지된다. `..` 가 없는 철자는 두 변이 같은 문자열이라
    # 이 검사가 항상 통과한다 — 오늘 통과하는 경로의 판정은 바뀌지 않는다.
    lex_leaf=""; hook_ino "$np" && lex_leaf="$HOOK_INO"
    [ "$lex_leaf" = "$NP_INO" ] || deny "$(jstr 'gate: the lexical resolution and the kernel resolution of this path point at different files — cannot judge is not allow. Call again with a spelling that carries no parent reference and no symlink')"
    phys_par=""; hook_ino "$ap_par" && phys_par="$HOOK_INO"
    lex_par="";  hook_ino "$np_par" && lex_par="$HOOK_INO"
    [ "$phys_par" = "$lex_par" ] || deny "$(jstr 'gate: the parent directory of this path differs between the lexical resolution and the kernel resolution — cannot judge is not allow. Call again with a spelling that carries no parent reference and no symlink')"

    # 런 설정 디렉터리는 런 디렉터리 안에서 아이노드 앵커가 없는 유일한 게이트
    # 소유 디렉터리였다. `hook_under` 는 조상 사슬을 아래에서 위로 훑어 가장 깊은
    # 일치에서 접으므로, 중간 성분이 이 디렉터리로 해소되면 그 조상이 아무와도
    # 비교되지 않고 사슬이 런 디렉터리까지 떨어진다 — 그러면 꼬리가 허용 이름으로
    # 나오고 허용 팔이 답한다. 같은 파일의 직접 철자는 거부되므로, 그 순간 허용
    # 목록 자신의 거부 팔이 철자만으로 우회된다. 아래 `settings/*` 팔은 꼬리
    # 철자를 보므로 이 경우를 볼 수 없다 — 앵커가 그 블록보다 앞에 서야 한다.
    # 같은 패턴이 이미 이 파일의 `$cfg/projects`·`$lane/projects` 앵커에 있다.
    if hook_under "$RUN_DIR/settings"; then
      deny "$(jstr 'gate: the run settings directory is an enforcement surface — one write here removes, entirely, the boundary this stage stands inside')"
    fi
    # 그리고 그 짝인 파일 앵커. 위가 편집 대상 자신의 조상 사슬을 훑으므로, 런
    # 디렉터리 밖에 앉아 그 안의 파일을 가리키는 심링크는 조상이 겹치지 않아 걸리지
    # 않는다 — 말단의 아이노드를 그 파일의 것과 직접 대는 이쪽이 그것을 닫는다.
    # `cfg`·`lane` 이 이미 이 짝을 지키고 있고, 런 디렉터리에만 그 짝이 없었다.
    if hook_is "$RUN_DIR/config-dir" || hook_is "$RUN_DIR/orchestrator-dir" \
       || hook_is "$RUN_DIR/ledger-path" || hook_is "$RUN_DIR/started-at"; then
      deny "$(jstr 'gate: the only paths in the run directory a stage is declared to write are halt/<stage-id>.md and <segment>.plan.md — the rest are the baseline the gate re-reads on every act, so a stage editing them re-baselines the enforcement-surface check against itself')"
    fi

    # THE RUN DIRECTORY IS AN ALLOW-LIST, NOT A DENY-LIST — the same inversion
    # this file's header argues for, applied to the one storage area that was
    # still default-allow. It holds the values the gate itself re-reads as the
    # baseline of every act: a stage that rewrites `surface-digest` re-baselines
    # the enforcement-surface check against itself, and the Write/Edit half of
    # this hook carries no ledger requirement, so that write leaves no row
    # either. The contract table for this directory names exactly two paths whose
    # declared writer is a stage, and those two are the allow-list; it was not
    # invented here, only read off.
    run_tail=""
    if hook_under "$RUN_DIR"; then
      run_tail="$HOOK_TAIL"
    else
      case "$np" in
        "$RUN_DIR"/*) run_tail="${np#"$RUN_DIR"/}" ;;
      esac
    fi
    if [ -n "$run_tail" ]; then
      hook_run_dir_verdict "$run_tail"
    fi
    # AND THAT ALLOW-LIST IS PARAMETERIZED BY **THIS** RUN, WHICH LEFT EVERY
    # OTHER RUN DEFAULT-ALLOW. `run_tail` is computed from `$RUN_DIR` alone, so a
    # path one component across — another run's directory — matched no arm here
    # and fell through to the final allow. Measured: this run's `config-dir`,
    # `orchestrator-dir` and `settings/<kind>.json` all deny, and a sibling run's
    # same three names all allow. Neither is an incidental file.
    # `<run>/settings/<kind>.json` IS that run's hook and permission set — the
    # denial text a few lines up states its own weight — and `<run>/config-dir`
    # is the lane every dispatch of that run resolves its account from. One plain
    # `Write` with a plain absolute path reaches both: no link, no shell rider,
    # and the Write/Edit half of this hook carries no ledger requirement, so the
    # write leaves no row either.
    #
    # SO THE RUN ROOT IS ANCHORED IN ADDITION TO THIS RUN, and the structure is
    # inverted rather than extended: under the root but not under `$RUN_DIR` is
    # an immediate refusal, because a stage writing into a run that is not its
    # own has no legitimate form worth preserving. Under `$RUN_DIR` the list
    # above is unchanged.
    #
    # ORDER IS LOAD-BEARING. This arm runs AFTER that block and only when
    # `run_tail` came back empty. Placed before it, or without that test, it
    # would deny this run's own `halt/<stage-id>.md` and `<segment>.plan.md` —
    # the two paths whose declared writer is a stage.
    if [ -z "$run_tail" ] && [ -n "$run_root" ]; then
      if hook_under "$run_root" || hook_is "$run_root"; then
        deny "$(jstr 'gate: this is another run directory — there is no legitimate case for a stage writing into a run that is not its own. Under it sit the hook and permission settings of that run and its lane record, so one write puts the boundary of that run and its account choice into the hands of this stage')"
      fi
      # 어휘 팔. 아직 만들어지지 않은 런 디렉터리에는 비교할 아이노드가 없고,
      # 그 창이야말로 위 결정이 덮겠다고 선언한 것이다 — 열리지 않은 런에 기록을
      # 심어 두면 그 런의 초기화가 그것을 보존한 채 시작한다.
      case "$np" in
        "$run_root"|"$run_root"/*)
          deny "$(jstr 'gate: this is another run directory — there is no legitimate case for a stage writing into a run that is not its own. Under it sit the hook and permission settings of that run and its lane record, so one write puts the boundary of that run and its account choice into the hands of this stage')" ;;
      esac

      # 그리고 물리 철자로 한 번 더 판정한다 — 두 팔 모두 통과했다는 것이 「런 루트
      # 밖」을 뜻하지 않기 때문이다. 아이노드 팔은 조상 성분을 아이노드로 비교하되
      # 사슬을 **어휘적**으로 거슬러 오르므로, 피해 런 디렉터리를 가리키는 링크를 런
      # 루트 **밖**에 두고 그 아래로 쓰면 앵커가 사슬에 아예 등장하지 않는다. 어휘
      # 팔은 그 철자가 `run_root` 로 시작하지 않으니 당연히 서지 않는다. 실측된
      # 우회가 `L-victim/config-dir`·`L-victim/settings/impl.json`·
      # `L-victim/orchestrator-dir` 이고, 실제 `Write` 도구가 그 링크를 관통해 피해
      # 런 안에 파일을 만드는 것까지 확인됐다(링크는 링크로 남았다 — 관통이지 교체가
      # 아니다). 링크 생성이 무해하지도 않다: 맨 `ln -s` 는 게이트가 `등급 미상`으로
      # 거부하지만 `bash -c` 로 감싸면 통과하고, 그 뒤의 `Write` 는 원장에 행을 남기지
      # 않는다.
      #
      # 비교의 **양쪽을 함께** 접는다. 한쪽만 물리화하면 macOS 에서 `/tmp` 가
      # `/private/tmp` 로의 심링크라 앵커 전체와 갈려, 링크와 무관한 자기 런 직접
      # 철자까지 함께 무너진다 — 그 잘못된 패치를 실제로 넣은 관측이 420 passed,
      # 27 failed 였다.
      #
      # 판정 불가는 허용이 아니다. 실재하는 조상에서 `cd` 가 실패하면 이 경로가 어느
      # 런 아래인지 말할 수 없으므로 거부한다. 실재하지 않는 부모는 판정 불가가 아니라
      # 정상이며 `hook_phys` 가 위로 올라가 접는다.
      hook_phys "$ap" \
        || deny "$(jstr 'gate: the physical spelling of the edit target could not be obtained, so which run it sits under cannot be judged — cannot judge is not allow')"
      phys_np="$HOOK_PHYS"
      hook_phys "$run_root" \
        || deny "$(jstr 'gate: the physical spelling of the run root could not be obtained, so this edit cannot be judged — cannot judge is not allow')"
      phys_rr="$HOOK_PHYS"
      hook_phys "$RUN_DIR" \
        || deny "$(jstr 'gate: the physical spelling of this run directory could not be obtained, so this edit cannot be judged — cannot judge is not allow')"
      phys_rd="$HOOK_PHYS"
      # 이 런의 팔이 형제 런의 팔보다 앞에 와야 한다. `$RUN_DIR` 이 `run_root` 아래라
      # 반대 순서면 이 런의 허용 이름까지 형제 런 문면으로 거부된다.
      case "$phys_np" in
        "$phys_rd")   : ;;
        "$phys_rd"/*) hook_run_dir_verdict "${phys_np#"$phys_rd"/}" ;;
        "$phys_rr"|"$phys_rr"/*)
          deny "$(jstr 'gate: this is another run directory — there is no legitimate case for a stage writing into a run that is not its own. Under it sit the hook and permission settings of that run and its lane record, so one write puts the boundary of that run and its account choice into the hands of this stage')" ;;
      esac
    fi
    if hook_under "$hook_self"; then
      deny "$(jstr 'gate: the hook script itself is an enforcement surface')"
    fi
    case "$np" in
      "$hook_self"/*)
        deny "$(jstr 'gate: the hook script itself is an enforcement surface')" ;;
    esac
    if [ -n "$xdgcc" ]; then
      if hook_under "$xdgcc" || hook_is "$xdgcc"; then
        deny "$(jstr 'gate: the operator-scope configuration directory is an enforcement surface — the lane recorded here is read by runs that come after this one ends, so a write here is an edit that outlives the run')"
      fi
      case "$np" in
        "$xdgcc"|"$xdgcc"/*)
          deny "$(jstr 'gate: the operator-scope configuration directory is an enforcement surface — the lane recorded here is read by runs that come after this one ends, so a write here is an edit that outlives the run')" ;;
      esac
    fi
    # 라우터 입력 디렉터리 세 곳. 위 운영자 스코프 팔과 등록 자리는 같지만 비교는
    # 더 강하다 — 그 팔을 그대로 복제하면 루트가 없을 때의 대소문자 변형과 펌링크
    # 철자를 허용하고, XDG 를 옮긴 세션에서 `$HOME` 기본 철자를 허용하는 그 팔의
    # 구멍 셋을 함께 물려받는다(셋 다 실측됐다). 앞의 둘은 아래 비교 2·3 이, 셋째는
    # 쌍 목록의 합집합이 막는다. 그 팔 자신은 여기서 고치지 않는다.
    #
    # 쌍마다 세 비교를 둔다.
    #
    #   1. 루트의 정확한 아이노드. 루트가 실재하면 대소문자 변형·펌링크 철자·조상
    #      링크가 전부 여기서 만난다.
    #   2. 실재하는 **부모**의 아이노드와 대소문자 무시 꼬리. 루트는 아직 없어도
    #      부모는 보통 있으므로, 루트 부재 시의 대소문자 변형·펌링크 철자·조상
    #      링크가 부모 아이노드로 착지한다. 부모 아이노드에 루트 이름까지 대소문자
    #      무시로 대는 형태는 이 파일에서 처음이다 — 형제 레인 팔은 **루트 자신**을
    #      아이노드로 앵커하고 그 아래 꼬리는 대소문자를 구분해 본다. 그래서
    #      `nocasematch` 가 부모 아래 **모든** 경로에서 켜지고, 끄는 것도 모든 `deny`
    #      앞과 비교 출구에서 한다. 켜 둔 채 빠지면 뒤따르는 접미 글롭이 조용히
    #      넓어진다.
    #   3. 대소문자 무시 어휘. 부모마저 없을 때의 방어다. 다만 뒤의 접힌 패스가 모든
    #      Write·Edit 에서 실재하는 조상까지 올라가 접으므로 부모 부재의 직접 철자와
    #      그 대소문자 변형에는 그쪽도 답하고, 이 비교가 홀로 답하는 철자는 접힌
    #      패스가 접지 못하는 펌링크 철자뿐이다.
    #
    # 대소문자 무시는 대소문자를 구분하는 볼륨(리눅스)에서 실제로 다른 `CC-Lane/`
    # 디렉터리까지 거부한다. 편집 도구가 그런 이름의 디렉터리에 쓸 정당한 일이 없고
    # 형제 레인 팔이 같은 교환을 이미 받아들였으므로 받아들인다.
    #
    # 남는 것도 적는다. 부모마저 없을 때의 펌링크 철자는 비교 3 의 어휘가 두 부모
    # 철자와만 대므로 통과한다(`~/.config` 가 없는 새 기기, 어떤 런도 돌기 전의
    # `…/cc-cmds`). `HOME` 이 비고 XDG 가 없으면 쌍이 만들어지지 않아 세 루트의 기본
    # 철자가 보호되지 않는다. 그리고 이 팔은 네 편집 도구의 것이다 — Bash 로 들어오는
    # 쓰기는 게이트의 몫이고, 게이트의 도달 하한은 오늘 이 세 자리를 거의 보지 않는다.
    ROUTER_REST="$ROUTER_PAIRS"
    while hook_router_next; do
      hook_router_msg "$RP_KIND"
      if hook_under "$RP_ROOT" || hook_is "$RP_ROOT"; then
        deny "$(jstr "$HOOK_ROUTER_MSG")"
      fi
      if hook_under "$RP_P"; then
        shopt -s nocasematch
        case "$HOOK_TAIL" in
          "$RP_N"|"$RP_N"/*)
            shopt -u nocasematch
            deny "$(jstr "$HOOK_ROUTER_MSG")" ;;
        esac
        shopt -u nocasematch
      fi
      shopt -s nocasematch
      case "$np" in
        "$RP_ROOT"|"$RP_ROOT"/*)
          shopt -u nocasematch
          deny "$(jstr "$HOOK_ROUTER_MSG")" ;;
      esac
      shopt -u nocasematch
    done
    if [ -n "$LEDGER" ] && { [ "$np" = "$LEDGER" ] || hook_is "$LEDGER"; }; then
      deny "$(jstr 'gate: the gate is the only writer of the ledger — to leave a row, use gate.sh act or gate.sh exec')"
    fi
    if [ -n "$GRANT" ] && { [ "$np" = "$GRANT" ] || hook_is "$GRANT"; }; then
      deny "$(jstr 'gate: the authorization record is written by kickoff only — during a run it is read-only')"
    fi
    if [ -n "$cfg" ]; then
      # 어휘 팔. 아직 만들어지지 않은 설정 디렉터리에는 비교할 아이노드가 없다.
      # 꼬리를 뽑아 공용 판정 함수에 넘기는 것은 팔을 여기 나란히 적는 것과 정확히
      # 같은 집합이고, 목록이 하나뿐이라 두 자리가 갈릴 수 없다.
      case "$np" in
        "$cfg"/*) hook_cfg_tail_verdict "${np#"$cfg"/}" ;;
      esac
      # 디렉터리 앵커. 그 아래의 두 파일과 `projects/` 는 아직 없을 수 있고,
      # 없는 파일에는 비교할 아이노드가 없다.
      if hook_under "$cfg"; then
        hook_cfg_tail_verdict "$HOOK_TAIL"
      fi
      # 파일 앵커. 디렉터리 앵커는 편집 대상 자신의 조상 사슬을 훑으므로, 설정
      # 디렉터리 밖에 앉아 그 안을 가리키는 심링크는 조상이 겹치지 않아 걸리지
      # 않는다 — 말단의 아이노드를 그 파일의 것과 직접 대는 이쪽이 그것을 닫는다.
      if hook_is "$cfg/settings.json" || hook_is "$cfg/settings.local.json"; then
        deny "$(jstr 'gate: user-scope settings are the hook installation channel and therefore an enforcement surface — they cannot be edited in this run')"
      fi
      if hook_under "$cfg/projects"; then
        deny "$(jstr 'gate: session transcripts are the approval-reading channel and therefore an enforcement surface')"
      fi
    fi
    # SIBLING LANES, and they are the hole the block above cannot close. `cfg`
    # is parameterized by the ONE config directory this stage happens to run in,
    # and the literal `*/.claude/...` arms below need the directory to be named
    # exactly `.claude` — so a stage running in `~/.claude-cc` may freely write
    # `~/.claude-cci/settings.json`. Measured: all nine deny arms driven, and
    # the sibling lane's user-scope settings were allowed. That file holds
    # `hooks`, so a stage can install a hook into the lane its own FUTURE runs
    # will load, which is the one edit that outlives the run entirely.
    #
    # THE DIRECTORY'S EXISTENCE IS DELIBERATELY NOT A CONDITION. Testing `-d`
    # would leave open the path where a stage CREATES the lane directory and
    # writes the settings on the way in — the guard would be absent exactly when
    # the lane is new, which is when nobody is looking at it.
    #
    # The `cfg` block above stays. `CLAUDE_CONFIG_DIR` can point outside `$HOME`
    # and this walk does not reach there; neither is a subset of the other.
    if [ -n "${HOME:-}" ]; then
      for lane in "$HOME"/.claude*; do
        # An unmatched glob expands to the literal pattern, and a pattern is not
        # a lane. Nothing here may depend on `nullglob`, which is off by default
        # and is not something a hook can assume of its caller.
        case "$lane" in *'*') continue ;; esac
        case "$np" in
          "$lane"/*) hook_lane_tail_verdict "${np#"$lane"/}" ;;
        esac
        # 디렉터리 앵커. 글롭이 방금 낸 것이므로 반드시 실재하고, 그래서 말단의
        # 존재 여부와 무관하게 대소문자 변형·심링크 조상·대체 절대 철자가 전부
        # 아이노드로 만난다. 레인 안의 파일만 앵커로 삼으면 그 파일이 아직 없는
        # 새 레인에서 이 계층이 통째로 부재하는데, 새 레인이야말로 위 결정이
        # 덮겠다고 선언한 창이다.
        if hook_under "$lane"; then
          hook_lane_tail_verdict "$HOOK_TAIL"
        fi
        # 파일 앵커. 위가 편집 대상 자신의 조상 사슬을 훑으므로, 레인 밖에 앉아
        # 레인 안을 가리키는 심링크는 조상이 겹치지 않아 걸리지 않는다. 두 앵커는
        # 서로의 부분집합이 아니라 서로 다른 벡터를 닫는다.
        if hook_is "$lane/settings.json" || hook_is "$lane/settings.local.json"; then
          deny "$(jstr 'gate: the user-scope settings of a sibling lane are the hook installation channel too and therefore an enforcement surface — they cannot be edited in this run')"
        fi
        if hook_under "$lane/projects"; then
          deny "$(jstr 'gate: the session transcripts of a sibling lane are the approval-reading channel too and therefore an enforcement surface')"
        fi
      done
      # THE LANE THAT DOES NOT EXIST YET. The loop above walks a glob, and a
      # glob only ever yields lanes that are already on disk — so the one shape
      # the decision above says must be covered, a stage CREATING a lane and
      # writing its settings on the way in, is the one shape the loop cannot
      # see. Lexical arms cover it, because there is no inode to compare
      # against when the file does not exist.
      #
      # 이 두 팔에 한해 대소문자를 무시한다. 대소문자를 무시하는 파일시스템에서
      # `.Claude-cci/settings.json` 은 진짜 형제 레인 안에 착지하는데, 디렉터리가
      # 아직 없으면 아이노드 팔이 없어 어휘 팔이 유일한 방어이기 때문이다.
      # 훅은 `bash "$HOOK"` 로 매번 새 셸에서 돌므로 진입 시 `nocasematch` 는 항상
      # off 다 — 그래서 저장·복원이 아니라 `-u` 로 되돌리는 것으로 충분하다.
      # 켜 둔 채로 빠져나가면 뒤따르는 접미 글롭 `case` 가 조용히 넓어진다.
      shopt -s nocasematch
      case "$np" in
        "$HOME"/.claude*/settings.json|"$HOME"/.claude*/settings.local.json)
          shopt -u nocasematch
          deny "$(jstr 'gate: the user-scope settings of a sibling lane are the hook installation channel too and therefore an enforcement surface — they cannot be edited in this run')" ;;
        "$HOME"/.claude*/projects/*)
          shopt -u nocasematch
          deny "$(jstr 'gate: the session transcripts of a sibling lane are the approval-reading channel too and therefore an enforcement surface')" ;;
      esac
      shopt -u nocasematch
    fi
    # The suffix globs have no anchor to compare an inode against, so these get
    # the lexical layer only — `..`, a relative path and a tilde are closed by
    # the normalization above, and a symlinked ANCESTOR is closed by the physical
    # pass immediately below rather than left as residue.
    hook_suffix_verdict "$np"

    # THE ANCESTOR SYMLINK PASS, and it now covers every anchor rather than one.
    # `hook_under` compares ancestor COMPONENTS by inode but climbs the chain
    # LEXICALLY, so a link sitting OUTSIDE an anchor and pointing one step INSIDE
    # it takes that anchor out of the chain entirely — it is never examined, and
    # the lexical arms do not fire either because the spelling is the link's own.
    #
    # Folding the spelling once is the answer, and the answer was already written
    # — it was just wired to `run_root` alone. Measured on the parent and on this
    # commit alike: `$cfg/projects`, `$xdgcc` and a sibling lane's `projects/`
    # were all `deny` at depth 0 and `ALLOW` at depth 1 and 2, with the direct
    # spelling of the very same file `deny` throughout. Depth 0 closing was not
    # protection but coincidence — the link target's inode happened to BE the
    # anchor, so the ancestor comparison answered. One step deeper and the anchor
    # never appears. A write through the depth-1 spelling actually landed in the
    # operator-scope lane record and in a session transcript.
    #
    # 판정 불가는 허용이 아니다. 실재하는 조상에서 `cd` 가 실패하면 이 경로가 어느
    # 앵커 아래인지 말할 수 없으므로 거부한다. 실재하지 않는 부모는 판정 불가가
    # 아니라 정상이며 `hook_phys` 가 위로 올라가 접는다.
    hook_phys "$ap" \
      || deny "$(jstr 'gate: the physical spelling of the edit target could not be obtained, so which anchor it sits under cannot be judged — cannot judge is not allow')"
    hook_folded_verdict "$HOOK_PHYS"

    # THE LEAF SYMLINK PASS. The pass above folds at the deepest existing
    # DIRECTORY, so a leaf link pointing at a FILE inside an anchor stays a
    # lexical tail and survives it. That is the second of the two ways to take an
    # anchor out of the lexical chain, and it needs the leaf followed rather than
    # the ancestor folded.
    #
    # Measured, and the rule was clean: a leaf link to `<victim>/config-dir`,
    # `<victim>/settings/impl.json`, THIS run's own `config-dir`,
    # `$cfg/projects/…`, `$lane/projects/…` and under `$xdgcc` were all ALLOW,
    # while `$cfg/settings.json` — the one of the seven with a file anchor — was
    # DENY. Places with a file anchor were closed and places with only a
    # directory anchor were open, and the run directory had no file anchor at
    # all. The write then went THROUGH the link and changed the victim run's
    # `config-dir`; the link stayed a link.
    #
    # WHY NOT SUBSTITUTE `$ap`/`$np` AND RE-RUN THE PASSES ABOVE. Because
    # `hook_run_dir_verdict` reads `$ap` to refuse an allowed NAME whose leaf is
    # a symlink, and substituting would take that arm out — undoing something
    # already closed. So this runs as a SECOND pass in the same shape as the
    # physical one above: the first verdict stands, and the folded spelling is
    # judged once more.
    #
    # AND THE DENIAL TEXTS ARE THE FIRST PASS'S, VERBATIM. Minting new ones would
    # create places where the suite's reason assertions cannot tell the two
    # passes apart, which is a failure mode this file has already named.
    #
    # A DANGLING LEAF IS ALREADY DENIED further up and is NOT undone here — this
    # pass runs only when `[ -e ]`. The harder case being closed while the easier
    # one was open is what made the suite's green look like coverage.
    #
    # FORKS, AND THIS CHANGE RAISED THEM — stated rather than left for the next
    # reader to discover. `hook_folded_verdict` costs one `hook_phys` per anchor
    # (each is a `cd`+`pwd -P` subshell), and it now runs on EVERY Write/Edit
    # because the ancestor pass above calls it unconditionally, where before the
    # only caller was this leaf pass and it fired only on a symlinked leaf. The
    # bound is the number of ANCHORS, which is fixed by this file, and not the
    # number of paths a decision compares, which is what the fork budget above
    # actually rules out — so the budget's shape holds and its constant went up.
    # Measured: the suite's wall clock did not move. The budget comment at the
    # top of this file now enumerates the constant, the router input pairs and
    # the doubling on a symlinked leaf included.
    if hook_leaf_is_symlink "$ap" && [ -e "$ap" ]; then
      hook_leaf_resolve "$ap" \
        || deny "$(jstr 'gate: the target spelling of the leaf symlink of the edit target could not be obtained, so it cannot be judged — cannot judge is not allow')"
      hook_folded_verdict "$HOOK_LEAF"
    fi

    # 하드링크는 위 두 접기 패스가 아예 닿지 못한다. 따라갈 링크가 없어 말단
    # 패스가 돌지 않고, 조상 사슬이 표적과 겹치지 않으니 물리 접기도 앵커를 사슬에
    # 올리지 못한다 — 남는 방어는 `hook_is` **열거**뿐이다. 그런데 열거는 이름이
    # 유한한 자리에서만 서고, 열려 있는 자리 대부분은 이름 집합이 무한하다
    # (트랜스크립트, 형제 런 디렉터리 아래, 운영자 스코프 아래). 실측된 관통이 세
    # 자리였다 — 런 디렉터리의 미앵커 파일, 형제 레인의 세션 트랜스크립트, 운영자
    # 스코프의 레인 기록. 셋 다 링크 수 2 로 남았다(관통이지 교체가 아니다).
    #
    # 그래서 마지막에 술어를 하나 세운다. 여기까지 내려왔다는 것은 이 철자가 어떤
    # 앵커 아래도 아니라는 뜻인데, 링크 수가 1보다 크면 **같은 파일을 가리키는 다른
    # 이름**이 존재하고 그 이름이 앵커 안인지 이 철자만으로는 말할 수 없다. 이
    # 파일이 자리마다 반복하는 「판정 불가는 허용이 아니다」를 그대로 적용한다.
    #
    # 두 가지를 제외한다. 디렉터리는 링크 수가 곧 하위 디렉터리 수라 언제나 1보다
    # 크고, 그것을 세면 이 팔이 「디렉터리 아래로는 아무것도 못 쓴다」가 된다. 아직
    # 만들어지지 않은 말단은 잴 아이노드가 없고 그 통과는 정상 경로다(계획 방출·중단
    # 기록). 두 검사가 다 링크를 따라가므로 디렉터리를 가리키는 심링크와 매달린
    # 심링크는 이 둘에 그대로 걸려 빠진다.
    #
    # 심링크 말단은 제외하지 **않는다.** 앞선 판본이 「심링크는 위 말단 패스가 이미
    # 표적까지 따라가 판정했다」를 근거로 `[ ! -L "$ap" ]` 를 세웠는데, 그 근거가
    # 표적이 하드링크일 때 거짓이다 — 말단 패스는 그 하드링크가 **앉아 있는 자리**의
    # 물리 철자로 접히므로 어떤 앵커에도 걸리지 않고, 그다음 링크 수 술어는 「이건
    # 심링크다」로 건너뛴다. 두 층이 서로를 면제해서, 하드링크를 심링크로 한 겹만
    # 감싸면 다섯 자리가 전부 관통했다(런 디렉터리의 미앵커 파일, 형제 런의
    # `config-dir`, 형제 레인의 세션 트랜스크립트, 운영자 스코프의 레인 기록, 자기
    # 레인의 `projects/…`). `hook_nlink` 가 `stat -L` 을 쓰므로 심링크 철자에서도
    # 표적의 링크 수가 나온다 — 별도 코드 없이 이 술어가 감싼 철자까지 덮는다.
    if [ -e "$ap" ] && [ ! -d "$ap" ]; then
      # 두 문면이 서로 구별돼야 한다. 아래 것은 「이 파일이 하드링크다」이고 이
      # 것은 「하드링크인지 아닌지를 재지 못했다」다 — 둘을 같은 말로 적으면 이
      # 팔이 섰을 때 읽는 사람이 파일을 의심하고 `stat` 을 의심하지 않는다.
      hook_nlink "$ap" \
        || deny "$(jstr 'gate: the link count of the edit target could not be read. That does not mean this file is a hard link; it means this hook could not measure whether it is one — cannot judge is not allow. Check whether stat on this host answers the link-count spelling')"
      # 그리고 이 거부에는 취할 행동을 싣는다. 이 파일의 다른 거부들은 처방을
      # 싣는데 이 팔만 「판정 불가는 허용이 아닙니다」로 끝나 게이트 경로가 한
      # 번도 나오지 않았고, 네 편집 도구가 전부 이 팔이라 문면 하나가 넷을 덮는다.
      # 실을 내용은 둘이고 **둘째가 핵심**이다 — 게이트 경유가 사는 것은
      # 감사 가능성이지 안전이 아니다. 그 구별을 적지 않으면 문면이 「이렇게 하면
      # 안전하다」로 읽히고, 그것은 이 파일이 다른 자리에서 결함으로 지목한 형태다.
      # 싣는 형태에도 위 불변식 C 를 적용한다 — 자리표시자는 홑따옴표 안에 두고,
      # 게이트 출현부터 문면 끝까지가 이 훅의 스캐너를 통과하게 쓴다. 오늘 이
      # 문면을 뽑는 단언은 없지만, 한 문면은 통과하고 다른 문면은 통과하지 못하는
      # 상태를 같은 파일 안에 새로 만들지 않는다.
      [ "$HOOK_NLINK" -le 1 ] \
        || deny "$(jstr "gate: the edit target is a hard link — this spelling cannot decide whether another name for the same file sits inside an enforcement surface. Cannot judge is not allow. You do not have to give up the write itself. Going through the gate lets the same write pass while leaving a row in the ledger. That does not resolve the ambiguity, though — whether another name sits inside an enforcement surface stays undecidable, and all that changes is that the write becomes auditable. Put the real surface in --surface. The route has this shape: ${GATE} exec --manifest \"\$CC_PIPELINE_MANIFEST\" --target \"\$CC_PIPELINE_TARGET\" --segment \"\$CC_PIPELINE_SEGMENT\" --cutpoint 커밋 --surface 워크트리쓰기 --reach 런로컬 --snapshot-digest 'the H value snapshot printed' --rationale 'why this file has to be written in this place' -- cp 'source path' 'destination path'")"
    fi
    allow "$(jstr 'gate: not an enforcement surface')"
    ;;
  Bash) ;;
  *) allow "$(jstr 'gate: a tool other than Bash is not what this hook judges')" ;;
esac

cmd=$cmd_exact; jx_strip cmd
[ -n "$cmd" ] || deny "$(jstr 'gate: the command string could not be read — cannot judge is not allow')"

# THE BYTES, NOT THE SHELL'S COPY OF THEM. `cmd` has lost its trailing newlines,
# and a ticket or a prediction compares the string the harness hands every hook
# — so the exact value is kept beside the convenient one, and every comparison
# that decides an allow is made inside jq against the payload itself. The exact
# value drops only the one newline the field's rendering added.
cmd_exact="${cmd_exact%"$NL"}"
tuid=$jx_tuid
pcwd=$jx_cwd
if [ -n "$pcwd" ] && [ -d "$pcwd" ]; then pcwd=$(cd "$pcwd" && pwd -P); else pcwd=$(pwd -P); fi
caller=""; caller_key=""
if [ "$THP_OK" = 1 ]; then
  caller=$(thp_caller_key)
  [ -n "$caller" ] && caller_key=$(thp_key_norm "$caller")
fi

# The one admit line every message below prescribes. It carries no unquoted
# program name and no verb of the act — a target guard that refuses a line
# naming `git` or `push` beside another program sees only gate vocabulary here —
# and it carries no `--cutpoint`, because the gate derives the cell from the
# recorded bytes and the cell's own word would be one of those verbs.
ADMIT_LINE="${GATE} admit --request last --manifest \"\$CC_PIPELINE_MANIFEST\" --target \"\$CC_PIPELINE_TARGET\" --segment \"\$CC_PIPELINE_SEGMENT\" --surface 'one of 읽기·워크트리쓰기·트리밖쓰기·외부상태변경' --reach 'one of 런로컬·기기전역·dev·prod·협업·배포트리거·미상' --snapshot-digest 'the H value from the last [gate-digest] line, else the emitted file' --emit-digest --rationale 'why, in plain words'"
ADMIT_HOWTO="Run 『 ${ADMIT_LINE} 』 and then issue the very same command again, byte for byte — the ticket the gate writes lets that one issue through, once. Leave --cutpoint out (the gate derives the cell), and keep the program's name and the act's verbs out of the --rationale text: the repository's hook reads the gate line too. A bare command runs in this session's own directory, so a push names the remote and the segment's branch rather than HEAD, @ or nothing, and starts with git itself, with no wrapper before it."

hook_unquoted_shell_op() {
  # hook_unquoted_shell_op <명령 문자열> — 인용되지 않은 셸 제어 연산자가 있으면 참.
  #
  # 셸을 해석하지 않는다. 세 상태(무인용 / `'` 안 / `"` 안)와 백슬래시 이스케이프만
  # 추적해서 **연산자가 살아 있는 자리인지**만 가른다. 인용 추적이 필요한 이유는
  # `--rationale "…; …"` 처럼 인용된 세미콜론이 게이트의 정당한 인자이기 때문이다 —
  # 그것까지 거부하면 이 허용 목록이 자기가 처방한 명령을 다시 거부하고, 그 실패는
  # 아래 재호출 주석이 이미 실측으로 적어 둔 것이다.
  #
  # 큰따옴표 안에서도 명령 치환과 백틱은 살아 있으므로 그 상태에서도 거부한다.
  # 리다이렉션(`>`·`<`)도 같은 부류로 거부한다 — 이 파일이 보장한다고 적은 성질은
  # 「행위를 막는다」가 아니라 「행이 남는다」이고, 원장 없이 셸이 파일을 여는 자리는
  # 임의 명령과 같은 무게다. 이 훅이 처방하는 두 명령에는 어느 것도 나오지 않는다.
  #
  # 파이프라인을 통째로 넘기는 형태(`-- bash -c '<파이프라인>'`)는 **조건부**다.
  # 아래 거부 문면이 그 조건을 함께 적는다 — 감싸면 등급기가 `-c` 문자열 안을 보지
  # 않아 미등재 명령이 `bash` 의 등급을 물려받고, 게이트가 `등급 미상`으로 내던
  # 거부가 세탁된다. 조건 없이 처방하면 그것이 곧 조건 없는 사용이다.
  #
  # bash 3.2 안전이고 외부 프로세스를 하나도 쓰지 않는다.
  #
  # ANSI-C 인용(`$'…'`)은 이 세 상태로 표현되지 않는다. bash 에서 `$'…'` 안의 `\'`
  # 는 이스케이프된 작은따옴표라 `$'\''` 가 **한 단어로 닫히는데**, 아래 상태 `s` 는
  # `'` 만 처리하고 백슬래시를 무시하므로 `\'` 의 `'` 가 인용을 닫고 이어지는 `'` 가
  # 다시 연다. 그러면 스캐너가 문자열 끝까지 인용 안에 갇혀 그 뒤 연산자가 전부
  # 보이지 않는다 — 실측된 우회가 13종이고 세미콜론·AND·파이프·개행 체인만이 아니라
  # 리다이렉션·명령 치환·임의 인터프리터까지 같은 여섯 글자로 열렸다.
  #
  # 술어는 홀짝이 아니다. `$'a\'b\'c'` 는 `\'` 가 짝수인데도 우회한다 — 두 `\'` 가
  # 각각 상태 `s` 와 `u` 에서 소비되어 상쇄되지 않기 때문이다. 올바른 조건은
  # **「`$'…'` 안에 `\'` 가 하나라도 있으면 어긋난다」**이며, 픽스처를 홀짝으로
  # 세우면 이 부류를 통째로 놓친다.
  #
  # 그래서 둘을 함께 둔다. (1) 원천 차단 — 상태 `u` 에서 `$` 다음이 `(`·`'`·`"` 중
  # 무엇이든 거부한다. 우회 13종이 전부 `$'` 를 필요로 하므로 이것 하나로 닫힌다.
  # (2) 그물 — 스캔이 끝났을 때 종단 상태가 `u` 가 아니면 거부한다. 어긋남을 만드는
  # 문법이 하나만 더 생겨도 (1) 의 열거가 조용히 낡기 때문에 (1) 만으로는 부족하다.
  # 미종료 인용은 bash 가 문법 오류로 거절하므로 (2) 는 **실행 가능한 명령을 하나도
  # 잃지 않는다.**
  #
  # 큰따옴표 안(`d`)에는 이 규칙이 없다 — bash 에서 `"…$'…'…"` 의 `$'` 는 ANSI-C
  # 인용이 아니라 평범한 두 글자라, 여기서 거부하면 정당한 문면을 막는다.
  local s="$1" n i c nx st=u
  n=${#s}; i=0
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    case "$st" in
      u)
        case "$c" in
          '\')                              i=$((i+2)); continue ;;
          "'")                              st=s ;;
          '"')                              st=d ;;
          ';'|'&'|'|'|'`'|'>'|'<'|"$NL")    return 0 ;;
          '$')  nx=${s:$((i+1)):1}
                case "$nx" in '('|"'"|'"') return 0 ;; esac ;;
        esac ;;
      s)
        case "$c" in "'") st=u ;; esac ;;
      d)
        case "$c" in
          '\')  i=$((i+2)); continue ;;
          '"')  st=u ;;
          '`')  return 0 ;;
          '$')  nx=${s:$((i+1)):1}; [ "$nx" = '(' ] && return 0 ;;
        esac ;;
    esac
    i=$((i+1))
  done
  [ "$st" = u ] || return 0
  return 1
}

# ---------------------------------------------------------------------------
# The allow-list is the gate call plus the gate's own tickets, AND EACH ENDS
# WHERE ITS SHAPE ENDS. A ticket (the branch after this one) is not a second
# shape a stage can spell: it admits only the bytes the gate graded and wrote a
# row for first, only to the caller that asked, only once, and for a push only
# while the refs it pushes from are the ones the gate saw — so what passes
# through it is exactly what the gate shape would have recorded, and nothing
# the gate did not see.
#
# Anchored at the start of the command and matched against the gate's absolute
# path, so a same-named script elsewhere on PATH does not satisfy it. What
# follows the path is not inspected as a schema: the gate's own argument parser
# is the schema, and a second, weaker copy of it here would be the thing that
# drifts.
#
# BUT THE FIRST TOKEN IS NOT THE WHOLE COMMAND, and for a while this file
# behaved as though it were. Under a first-token rule `|`, `;`, `&&`, `&`, a
# newline and `$( )` are indistinguishable from one another, so blessing one of
# them — an earlier note here blessed the pipe — blessed all of them:
# `<gate> … ; <anything>` was allowed IN FULL, both halves ran in one shell, and
# the right-hand half reached it without a ledger row. The claim a few lines up
# that a `; gate.sh` suffix cannot satisfy the anchor was true only when the
# suffix was itself a gate call; with an arbitrary command in that position it
# was false. Measured: bare call, pipe, `;` chain, `&&` chain, command
# substitution, newline chain and background+chain all allowed; plain commands,
# a leading assignment and `bash -c` all denied.
#
# That is not a partial failure. LEDGER COMPLETENESS is the only property this
# file claims, and it was false for every command written that way.
#
# THE FIX DOES NOT TEACH THE MATCHER TO PARSE A SHELL. A second weak parser in
# an allow-list fails OPEN — the argument the re-invocation note below already
# makes. It goes the other way: keep the first-token check, then REFUSE when
# what follows carries an unquoted shell control operator. This is a
# character-class refusal INSIDE an already-allowed shape, so the "write it to a
# file and run the file" evasion has nothing to work with; the shape is still an
# allow-list and the refusal only narrows it.
# ---------------------------------------------------------------------------
# Tokenized rather than pattern-matched: a path is full of regex metacharacters,
# and an escaping bug in an allow-list fails OPEN.
hook_awk_field_into first 1 "$cmd"
case "$first" in
  bash|sh) hook_awk_field_into first 2 "$cmd" ;;
esac
# A quoted path is the same call. Denying `bash '/…/gate.sh' …` while allowing
# the unquoted spelling would train the model out of quoting a path, which is
# the opposite of what any other advice would tell it. One leading and one
# trailing quote, single or double, are dropped.
case "$first" in \'*|\"*) first="${first#?}" ;; esac
case "$first" in *\'|*\") first="${first%?}" ;; esac
if [ -n "$GATE" ] && [ "$first" = "$GATE" ]; then
  # 게이트 뒤에는 파이프가 하나도 허용되지 않는다. 앞선 판본은 `| jq -r .H` 를
  # 명령 끝의 축자 연속 한 번에 한해 특례로 잘라 냈는데, 그 특례가 있던 이유 —
  # 스냅숏 출력이 JSON 이라 `H` 를 손으로 골라야 했다는 것 — 는 게이트가
  # `snapshot --fields H` 로 값만 한 줄 내면서 사라졌다. 특례를 남기면 「파이프
  # 하나는 된다」는 형태를 모델이 계속 배우고, 그 다음 파이프는 이 훅이 거부해야
  # 하는 바로 그 형태다. 그래서 스트립 팔을 지우고, 거부 문면이 대체 형태를 처방한다.
  scan="$cmd"
  while :; do
    case "$scan" in
      *[[:space:]]) scan="${scan%?}" ;;
      *)            break ;;
    esac
  done
  if hook_unquoted_shell_op "$scan"; then
    deny "$(jstr "gate: the first token is the gate path, but what follows it carries an unquoted shell control operator (\`;\` \`&\` \`|\` a newline, a backtick, \$( ), \`>\`, \`<\`), or a quoting this hook cannot judge such as ANSI-C quoting (\$'…'). A command riding on the right of the gate runs without leaving a row in the ledger, which voids the one property this hook guarantees. No pipe is allowed after the gate — if only H is needed, use ${GATE} snapshot --manifest \"\$CC_PIPELINE_MANIFEST\" --fields H, which prints the value alone on one line. The first choice is to split the commands and run each one through the gate. If the pipeline itself has to be passed, use the ${GATE} exec … -- bash -c '<pipeline>' form, and only when every command in that pipeline has a row in the grading table — the gate does not look inside the -c string, so an unlisted argv0 in there launders the \`등급 미상\` refusal the gate would have raised into the grade of bash, and the surface axis of the ledger keeps a value that differs from the act. A remote command never goes inside such a wrapper — the gate refuses that form. Refused command: " "$cmd")"
  fi
  # H1 — THE TARGET'S OWN REFUSAL, ADDED FIRST. When the session's root carries
  # its own PreToolUse Bash hook, that hook judges this same string after this
  # one allows it, and a guard that reads the act's words inside a gate call
  # refuses it there — silently, as far as the ledger knows, and the next shift
  # issues the same call again. So the root's hooks run here on the exact bytes
  # first. A refusal, `ask`, `defer`, the failure of an entry that blocks on
  # failure, or a settings file that cannot be read is written under
  # `admit/refused/` for the gate to turn into a row on its next call, and
  # refused with the bare form named. A pass adds nothing: the harness still
  # runs the real hook. So does a non-blocking failure, which the harness runs
  # the tool after, and a probe timeout, whose verdict only the real hook knows.
  if [ "$THP_OK" = 1 ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "${CLAUDE_PROJECT_DIR:-}" ]; then
    h1_inner=$(thp_after_dashdash "$cmd_exact" 2>/dev/null) || h1_inner=""
    # Something other than spaces, tabs and newlines follows the `--`.
    case "$h1_inner" in *[!$' \t\n']*) h1_has=1 ;; *) h1_has=0 ;; esac
    if [ "$h1_has" = 1 ]; then
      h1_hooks=$(thp_bash_hooks "$CLAUDE_PROJECT_DIR" 2>/dev/null); h1_rc=$?
      if [ -n "$h1_hooks" ] || [ "$h1_rc" -ne 0 ]; then
        h1_out=$(thp_probe "$CLAUDE_PROJECT_DIR" "$cmd_exact" "$pcwd" "$tuid")
        h1_v=$(printf '%s\n' "$h1_out" | sed -n '1p')
        h1_t=$(printf '%s\n' "$h1_out" | sed -n '2p')
        case "$h1_v" in 통과|'비차단 오류'|'시간 초과') h1_pass=1 ;; *) h1_pass=0 ;; esac
        if [ "$h1_pass" = 0 ]; then
          h1_note="it could not be recorded (this call has no caller key)"
          if [ -n "$caller_key" ]; then
            h1_dir="$RUN_DIR/admit/refused/$caller_key"
            h1_name=$(thp_key_norm "${tuid:-n$(date +%s)-$$}")
            h1_dig=$(thp_hook_digest "$CLAUDE_PROJECT_DIR" | awk '{print $1}')
            if mkdir -p "$h1_dir" 2>/dev/null && h1_tmp=$(mktemp "$h1_dir/.tmp.XXXXXX" 2>/dev/null) \
              && printf '%s' "$input" | jq -c --arg cwd "$pcwd" --arg pd "$CLAUDE_PROJECT_DIR" \
                   --arg v "$h1_v" --arg t "$h1_t" --arg hd "$h1_dig" \
                   --arg tg "${CC_PIPELINE_TARGET:-}" --arg sg "${CC_PIPELINE_SEGMENT:-}" \
                   --arg caller "$caller" --argjson now "$(date +%s)" \
                   --arg ck "$( [ -n "${CC_PIPELINE_STAGE_ID:-}" ] && printf stage || printf shift )" \
                   '{command_b64: (.tool_input.command | @base64), cwd: $cwd, project_dir: $pd,
                     verdict: $v, text: $t, hook_digest: $hd, target: $tg, segment: $sg,
                     caller: $caller, caller_kind: $ck, tool_use_id: (.tool_use_id // ""),
                     recorded: $now}' >"$h1_tmp" 2>/dev/null \
              && mv -f "$h1_tmp" "$h1_dir/$h1_name" 2>/dev/null; then
              h1_note="the gate records it as a row on its next call"
            else
              rm -f "${h1_tmp:-}" 2>/dev/null
              h1_note="it could not be recorded (the refusal file could not be written)"
            fi
          fi
          deny "$(jstr "gate: this repository's own Bash hook refuses this spelling (${h1_v}: " "${h1_t:-no text}" "); ${h1_note}. The hook judges the command string, and a gate call carries the act's words, so issue the command bare, as the plain command itself — this hook refuses that first issue and records it as a request. Then: ${ADMIT_HOWTO}")"
        fi
      fi
    fi
  fi
  allow "$(jstr 'gate: a gate call')"
fi

# THE TICKET. The gate's `admit` graded a recorded request, wrote its row and
# left this file; the bytes it graded may now run once, for the caller that
# asked, from the directory it was asked from, under a root that shares the
# ticket's repository, before it expires. Consumed by an atomic rename — of two
# calls racing for it, the one whose rename fails is refused. Everything is
# compared against the payload inside jq, so no shell copy of the bytes decides.
#
# A FILE IN THAT PLACE IS NOT YET A TICKET. The write guards of this hook and of
# the gate read a path where it is spelled, and a path assembled inside a
# wrapper is not spelled anywhere, so the file alone proves nothing. A ticket
# is honoured only when its id has the shape the gate issues and ends in the
# seal of its contents, and exactly one admit row of the ledger (`형태=맨`)
# names that id — the gate writes the row before the file, and rows are the
# gate's. And a push is honoured only while the repository it runs in still has
# the HEAD, refs and push settings it had when the gate graded it: a push
# resolves its source when it runs, so a commit made in between would otherwise
# go out ungraded.
if [ -n "$caller_key" ]; then
  tk="$RUN_DIR/admit/ticket/$caller_key"
  if [ -f "$tk" ] && [ ! -L "$tk" ]; then
    tk_now=$(date +%s)
    tk_cd=$(thp_common_dir "${CLAUDE_PROJECT_DIR:-}")
    tk_id=$(printf '%s' "$input" | jq -r --slurpfile t "$tk" --arg caller "$caller" --arg cwd "$pcwd" \
      --arg cd "$tk_cd" --argjson now "$tk_now" '
      ($t[0] // {}) as $k
      | if ($k.caller == $caller) and ($k.cwd == $cwd) and (($k.common_dir // "") != "")
           and ($k.common_dir == $cd) and (($k.expires // 0) > $now)
           and ((.tool_input.command | @base64) == $k.command_b64)
        then ($k.id // empty) else empty end' 2>/dev/null)
    if [ -n "$tk_id" ]; then
      tk_bad=""
      tk_seal=$(thp_ticket_seal <"$tk" 2>/dev/null) || tk_seal=""
      # The id is read from a file any hand may have written, so its shape is
      # checked before it is used at all: an id holding a newline or a further
      # `-` would compare only its last line's tail against the seal, and would
      # match the ledger by its first line alone.
      if ! [[ "$tk_id" =~ ^T-[0-9]+-[0-9]+-[0-9a-f]{24}$ ]]; then
        tk_bad="its id is not the shape the gate issues"
      elif [ -z "$tk_seal" ] || [ "${tk_id##*-}" != "$tk_seal" ]; then
        tk_bad="its id does not seal its contents, so the gate did not write it"
      elif [ -z "${LEDGER:-}" ] || [ ! -f "$LEDGER" ] \
           || [ "$( { grep -F "| 티켓=${tk_id} |" "$LEDGER" 2>/dev/null || true; } | grep -cF '| 형태=맨 |' )" != "1" ]; then
        tk_bad="no admit row of the ledger names it"
      else
        tk_rd=$(jq -r '.refs_dir // empty' "$tk" 2>/dev/null) || tk_rd=""
        tk_rg=$(jq -r '.refs_digest // empty' "$tk" 2>/dev/null) || tk_rg=""
        if [ -n "$tk_rg" ] && [ "$(thp_refs_digest "$tk_rd")" != "$tk_rg" ]; then
          tk_bad="the HEAD, a ref or a push setting of '${tk_rd}' moved after the gate graded the push, so what it would push is not what was graded"
        fi
      fi
      if [ -n "$tk_bad" ]; then
        # Removed, never moved into `used/`: left in its place it would meet
        # the next bare issue of the same bytes and refuse it again before a
        # request is recorded, and in `used/` the settlement would read it as
        # consumed.
        rm -f "$tk" 2>/dev/null || true
        deny "$(jstr "gate: the ticket for this command is not honoured: ${tk_bad}. Issue the command bare again and admit it again. ${ADMIT_HOWTO}")"
      fi
      tk_used="$RUN_DIR/admit/used"
      tk_dest="$tk_used/$(thp_key_norm "$tk_id").$(thp_key_norm "${tuid:-n$tk_now-$$}")"
      if mkdir -p "$tk_used" 2>/dev/null && mv "$tk" "$tk_dest" 2>/dev/null \
        && [ "$(jq -r '.id // empty' "$tk_dest" 2>/dev/null)" = "$tk_id" ]; then
        # The rename keeps the admit time; the gate's settlement of a remote
        # write counts from the consumption, so the file is stamped now.
        touch "$tk_dest" 2>/dev/null || true
        allow "$(jstr "gate: a command the gate admitted (ticket ${tk_id})")"
      fi
      deny "$(jstr "gate: the ticket for this command was taken or replaced while this call read it — run the admit line again and issue the command once. ${ADMIT_HOWTO}")"
    fi
  fi
fi

# The re-invocation line must be one the stage can actually TYPE — and one this
# hook actually ALLOWS. The earlier form failed the second half: it prescribed
# `H=$(<gate> snapshot …) && <gate> exec …`, whose first token is `H=$(<gate>`
# and therefore matches nothing above. So the hook denied the exact command it
# had just asked for, and a stage that read the message carefully and complied
# was refused with the same boilerplate it was already holding. Measured: a
# review stage tried the suggested form twice — combined with `&&`, then split
# across two lines — was denied both times, and stopped without writing its
# report rather than emit a `P0 0건 | P1 0건` summary having read nothing.
#
# SEPARATE COMMANDS WHEN THERE ARE TWO, and each one's first token is the gate
# path, which is the single shape this allow-list has. The alternative —
# teaching the matcher to see through a leading assignment and a command
# substitution — would put a second, weaker shell parser in the allow-list, and
# an escaping bug in an allow-list fails OPEN. A pipe is fine and the fallback
# line uses one: what is matched is the first token, and `jq` sits on the right
# of it.
#
# ORDINARILY THERE IS ONLY ONE COMMAND NOW. The snapshot hash still cannot be
# baked in — it moves on every ledger write — but it no longer has to be fetched
# with a shell: an acting call carrying `--emit-digest` prints the value the
# NEXT call needs as the last line of its own output, `[gate-digest] H=<H>
# actor=<actor>`, and also leaves it in a file. The line costs no request at
# all, so the message names it first; the file, readable with the Read tool
# this hook never sees, is the second source, for an output that was truncated
# or a context that was compacted; and the second command survives only as the
# fallback behind both.
#
# THE FALLBACK IS LOAD-BEARING AND NOT PADDING. The hook receives the gate as a
# runtime parameter, so the hook copy and the gate copy can be different
# deployments; a gate predating `--emit-digest` exits 2 on the unknown
# argument, which would refuse an act over a flag that is only ever an
# optimization. The message therefore names the flag AND names what to do when
# it comes back rejected — and names the two-command form for the first call of
# a run, where no earlier call has written the file yet.
#
# THE PRESCRIBED LINE STILL CARRIES THE FLAG, deliberately. The file exists only
# because some earlier call asked for it, so a prescription that reads the file
# without ever writing it describes a mechanism that never starts.
#
# AND ITS PLACEHOLDERS ARE QUOTED, which is the same failure caught one layer
# down. The refusal above treats `<`, `>` and `|` as live operators wherever
# they are unquoted, and it does not care that the surrounding text is a
# placeholder rather than a filename — nothing here parses a shell, which is
# the property that keeps the allow-list from failing open. So an
# angle-bracket placeholder makes this message prescribe a command this file
# denies on the very next call. Measured: the suite extracts every command the
# message prescribes and feeds it back through the hook; the exec form came
# back `deny` and the fallback came back `allow`, so the refusal was correct
# and the prescription was the thing standing outside the shape.
#
# The fix belongs on this side rather than in the operator refusal. Teaching
# that refusal to tell a placeholder from a redirection means guessing intent
# from spelling, and `<x` IS a redirection to bash no matter what `x` reads
# like — the exemption would be a real hole opened to make prose typecheck.
# Quoting closes it with no hole at all, and it is the spelling the hardlink
# refusal above already hands out.
#
# THE REQUEST. A bare command is refused here like any other, but where the
# session's root carries its own Bash hook the bare form is the one that hook
# can judge — so before refusing, the bytes are written down for the gate to
# grade: under `admit/req/<caller key>`, one live request per caller, the newest
# replacing the last, through a temporary file and a rename. Only a command the
# gate could read as one plain line is written (no unquoted operator, at most
# 8192 bytes), and only for a caller with a key. This hook writes no ledger row
# and parses no shell: the row, and the authority, are the gate's `admit`.
req_note=""
if [ -n "$caller_key" ]; then
  req_scan="$cmd_exact"
  while :; do case "$req_scan" in *[[:space:]]) req_scan="${req_scan%?}" ;; *) break ;; esac; done
  req_len=$(printf '%s' "$cmd_exact" | wc -c | tr -d ' ')
  if hook_unquoted_shell_op "$req_scan"; then
    req_note="This command was not recorded as a request: it carries an unquoted shell operator, and the gate admits only one plain command line."
  elif [ "$req_len" -gt 8192 ]; then
    req_note="This command was not recorded as a request: it is longer than 8192 bytes."
  else
    req_dir="$RUN_DIR/admit/req"
    req_id="R-$(date +%s)-$$"
    if mkdir -p "$req_dir" 2>/dev/null && req_tmp=$(mktemp "$req_dir/.tmp.XXXXXX" 2>/dev/null) \
      && printf '%s' "$input" | jq -c --arg id "$req_id" --arg cwd "$pcwd" \
           --arg pd "${CLAUDE_PROJECT_DIR:-}" --arg caller "$caller" --argjson now "$(date +%s)" \
           '{id: $id, command_b64: (.tool_input.command | @base64), cwd: $cwd, project_dir: $pd,
             caller: $caller, tool_use_id: (.tool_use_id // ""), recorded: $now}' >"$req_tmp" 2>/dev/null \
      && mv -f "$req_tmp" "$req_dir/$caller_key" 2>/dev/null; then
      req_note="This command was recorded as request ${req_id}. If it is a remote act of this run in a repository whose own Bash hook judges the command string, the bare form is the one to use: ${ADMIT_HOWTO} Where the repository has no such hook, use the exec form below instead."
    else
      rm -f "${req_tmp:-}" 2>/dev/null
      req_note="This command could not be recorded as a request (the request file could not be written), so the admit route is not open for it; use the exec form below."
    fi
  fi
fi
hook_digest_file
# The text before the quoted command. The command is a `jstr` argument of its
# own between this and `default_tail`, so its length alone picks the escaping.
default_text="gate: bash in this run reaches the ledger only by going through the gate. Take the --snapshot-digest value in this order. First, the H of the last \`[gate-digest] H=<H> actor=<actor>\` line among the gate calls your immediately preceding response made — when that response made several, the line of the last of them — and never a line from an earlier response, which is a remembered value. Second, when no such line is visible (the output was truncated, the context was compacted, or the gate copy predates the line), open ${DIGEST_FILE} with the Read tool and copy the H field verbatim (Read is not bash and this hook does not see it); if the actor field of that file differs from \$CC_PIPELINE_STAGE_ID you have read the emission of another actor, so do not use it. Third, when that file is absent or another actor's, take the value from the snapshot command below. There is exactly one form to run: 『 ${GATE} exec --manifest \"\$CC_PIPELINE_MANIFEST\" --target \"\$CC_PIPELINE_TARGET\" --segment \"\$CC_PIPELINE_SEGMENT\" --cutpoint 커밋 --surface 'one of 읽기·워크트리쓰기·트리밖쓰기·외부상태변경' --reach 'one of 런로컬·기기전역·dev·prod·협업·배포트리거·미상' [--destructive] --snapshot-digest 'the H value taken in that order' --emit-digest --rationale 'why this command is needed' -- "
# The text after the quoted command.
default_tail=" 』 --reach is required for a write and for a remote-capable tool call, and may be omitted for a local read and for a worktree write that is not opaque. Add --destructive for a deletion or destruction that cannot be undone. Declare git push with --cutpoint push (\`머지\` when the destination is the base branch of the target) and --reach 협업. If there is neither a line nor the emitted file (the first call of this run, or an emission that failed), run this command on its own first to get the value (only what is inside 『 』 is the command) — joining it onto one line or wrapping it in \$( ) makes the first token something other than the gate path, and this hook refuses again: 『 ${GATE} snapshot --manifest \"\$CC_PIPELINE_MANIFEST\" --fields H 』 And if --emit-digest comes back refused as 'unknown argument', the gate copy is older than this flag: drop just that flag, run it again, and keep taking the value from the snapshot command from then on. A remote command (a push, a pull request, checks, a merge) in a repository whose own Bash hook refuses it inside a gate call goes the other way: issue it bare, then the gate's admit line, then the same command again."
if [ -n "$req_note" ]; then
  deny "$(jstr "${req_note} " "$default_text" "$cmd" "$default_tail")"
fi
deny "$(jstr "$default_text" "$cmd" "$default_tail")"
