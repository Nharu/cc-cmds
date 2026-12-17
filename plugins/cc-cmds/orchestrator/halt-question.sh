#!/usr/bin/env bash
# halt-question.sh — the seat's question for one halt record, rendered.
#
# WHAT THIS FILE IS. The seat asks a person a halt record's question in an
# `AskUserQuestion` dialog, whose question field shows one line of limited
# length. A long `**질문 문면**` (one measured record held 2,085 characters on
# one line) was cut there and shown as one unbroken block. This helper reads
# one record and prints what the seat shows instead: a question that fits the
# field, the record's whole question split into paragraphs as a message body
# shown right before the dialog, and the options with each one's risk.
#
#   bash halt-question.sh render --record <record path> [--approval <id>]
#
# prints one JSON object:
#   question — one line of at most HQ_QUESTION_MAX code points:
#              the folded question itself when it fits (`source` = `원문`),
#              else `[<record name>] <판정 요지>` (`source` = `요지`),
#              else `[<record name>] <fallback sentence>` (`source` = `대체`),
#              cut at a code point boundary and ended with HQ_MORE when over.
#              A canvas record (below) opens it with `<head> · `, the head
#              being its account line cut to HQ_HEAD_MAX code points, and the
#              three branches are chosen and cut against what the head leaves
#              of HQ_QUESTION_MAX; any other record's question has no head.
#   header   — the first 12 code points of the record name; with
#              `--approval <id>`, that id instead when it is at most 12 code
#              points, and the record name's cut otherwise. The seat passes
#              the id of the gate approval a record stands in for (a visual
#              approval asked through its `S2P` record), and the session ask
#              hook reads the header to find which approval's banner the
#              question replaces. Nothing else in the output changes.
#   body     — markdown, parts separated by blank lines: a canvas record's
#              account line, whole (below), the reason the gate
#              refused an automatic answer to this record, when the run's
#              ledger holds one (below), the 판정 요지 line, the 추천 and
#              추천 근거 lines, the question split into paragraphs, the
#              `**확인**: ` lines quoted after the question block, the
#              per-option risks, and `기록: <absolute path>`.
#   source   — `원문` | `요지` | `대체`.
#   options  — `{label, description, preview}` per option line, label and
#              description byte for byte but for the park consequence below;
#              `preview` is the risk sentence of that label's
#              `**선택지 리스크**` part, present only when the whole risk line
#              splits into parts that each head with an option label.
#
#   bash halt-question.sh form --record <record path> [--approval <id>]
#
# reads the record as `render` does, with the same checks and exit codes, and
# prints the input of one `mcp__cc-cmds__question_form` call instead: `title`
# `[<record name>] 승인 질문` cut at HQ_TITLE_MAX code points, and one
# question — `id` `answer`, `render`'s `header` and `question`, `kind`
# `single`, `render`'s options with `label` and `description` only, no
# `recommended`, `allowOther` false and `allowNote` true. The seat asks the
# `S2P` records only a person answers through it; the body stays the message
# shown right before the form, and the recommendation stays in that body. A
# record with `**어긋남 예외 후보**` lines adds a second question, `exceptions`
# (see `hq_form`); those lines are read on their own, never as part of the
# question block, which ends at their field line.
#
# THE ACCOUNT LINE. A canvas record — `**스킬**` `visual-publish-unattended`
# with a `**스텝**` of `시각-판정`, `디자인-시스템-판정` or `발행-실패`, alone
# or followed by ` — <free text>` — names the Claude Design account its
# canvases belong to, whatever its own question says. The design document is
# found from the record's path alone: the record's directory is the run's
# `halt/`, its parent the run directory, whose `ledger-path` names the ledger;
# the manifest is `<run directory name>.plan.md` beside the ledger; the base is
# the common git directory's parent of the manifest head's `origin-worktree=`
# (that worktree when it has none), and the `## 요소` section's `**설계 문서**`
# is `<base>/<value>` when that is a file, else `/<value>` — the rule
# `waiting-decisions.sh` resolves it by. The line is the first line of
# `visual-config.sh owner <document>` beside this file, called with
# `CC_PIPELINE_RUN_DIR` set to the run directory so the run-local migration
# record is read, when it begins `캔버스 계정: `. Otherwise it is `캔버스 계정:
# 확인 불가 — <reason>`, the reason naming the step that failed: `정지 기록이
# 런의 halt 디렉터리 밖에 있습니다`, `런 매니페스트를 찾지 못했습니다`,
# `매니페스트에 설계 문서가 없습니다`, `설계 문서를 찾지 못했습니다(<path>)`
# or `계정 도우미가 답하지 않았습니다(종료 코드 <n>)`. Any other record's output
# is what it was without this part, byte for byte.
#
# THE REFUSAL PART. When the gate refuses a seat's or a stage's automatic
# answer on the record's content it writes an `auto-refused` row. The run
# directory is the record's directory's parent (`halt/`) or grandparent
# (`halt/shift/`), its `ledger-path` names the ledger, and the last
# `auto-refused` row whose `중단 기록` ends in the record's tail from the run
# directory's name down puts one part at the head of the body:
# `좌석이 추천 `<label>` 을 고르지 않은 이유: <reason>` for the seat,
# `스테이지가 추천 `<label>` 을 스스로 답하지 못한 이유: <reason>` for a stage.
# No `ledger-path`, an unreadable ledger or no such row adds nothing, and the
# question, the header and the options never change.
#
# THE PARK CONSEQUENCE. A stage's record waiting for a person may have a
# `park 귀결` row the routing shift wrote: the termination clauses (`절`) a park
# answer settles `불가능`, and the one option label that parks (`park 라벨`).
# The last such row naming the record, found as the refusal row is, adds the
# gate's fixed sentence `이 답은 종료 절 <id>·<id> 을 이 답을 근거로 불가능으로
# 정산하는 데까지 동의한다 — 런은 무효화로 끝난다` at the end of that one
# option's description — after `. `, or after a space when the description
# ends in a period — when the row's `기록 다이제스트` is the record's sha256 now,
# measured with `shasum -a 256` as the gate measures it. No row, a digest that
# differs, a row with no `park 라벨`, no option of that label, or a `shasum`
# that is missing or fails adds nothing, and the output and the exit code are
# what they were. This is the one case the description is not the record's
# bytes; `form` takes render's options and carries the same sentence.
#
# READ ONLY, AND NOT THE GATE. This file never calls or sources the gate and
# writes nothing; it reads the ledger and the manifest the gate wrote, as
# files. The account line comes from calling `visual-config.sh owner` — that
# subcommand is read-only too. The question
# block is read and folded by the same rule as
# the gate's `gate_halt_record_question` — from the `**질문 문면**:` line to
# the next field line or the closing fence, every run of white space made one
# space — and the option lines by the same block rule as its option reader;
# the morning report's suite, which sources the gate, asserts the two agree.
#
# THE PARAGRAPHS CHANGE WHITE SPACE ONLY. Removing every white space from the
# body's question part gives the same string as removing every white space
# from the folded question. That equality is what an auditor checks.
#
# Code points are counted as the bytes that are not UTF-8 continuation bytes
# (0x80-0xBF), with no reliance on the locale.
#
# Exit codes: 0 printed; 2 usage error, the record unreadable or `jq` missing;
# 3 not a complete halt record — its last non-empty line is not the closing
# fence `<!-- /cc-pipeline-halt v1 -->`, or it has no `**질문 문면**` line;
# 4 (form only) the form would pass the question form's total length limit.
#
# Compatibility: bash 3.2.

# The dialog's question field holds one line of this many code points.
HQ_QUESTION_MAX=200
# The writers' limit for `**판정 요지**`; the 20 left to the field above are
# the `[<record name>] ` prefix of a stage key such as `S2P#5`.
HQ_GIST_MAX=180
# Appended to a question that was cut.
HQ_MORE='…(본문에 이어짐)'
# A question paragraph breaks after a sentence once it holds this many.
HQ_SPLIT_AT=160
HQ_FENCE='<!-- /cc-pipeline-halt v1 -->'
# The question form's title holds this many code points.
HQ_TITLE_MAX=40
# The question form's whole input holds this many characters (`TOTAL_MAX` of
# the form's spec); the JSON text is counted, which is never less.
HQ_FORM_TOTAL_MAX=90000
# The second question of a `시각-판정` record with exception candidates.
HQ_EXCEPTION_QUESTION='문서대로 둘 줄을 고르세요. 고르지 않은 줄은 화면 문면으로 설계 문서에 반영됩니다.'
HQ_EXCEPTION_NONE='고를 줄 없음'
HQ_EXCEPTION_NONE_DESC='예외 없이 모든 어긋남 줄을 화면 문면으로 설계 문서에 반영합니다'
# A canvas record's question opens with its account line cut to this many
# code points (the last one `…` when cut), then ` · `.
HQ_HEAD_MAX=120
HQ_ACCOUNT_PREFIX='캔버스 계정: '
HQ_ACCOUNT_UNKNOWN='캔버스 계정: 확인 불가 — '
HQ_SELF_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

hq_die() { printf 'halt-question: %s\n' "$1" >&2; exit "${2:-2}"; }

# ---------------------------------------------------------------------------
# Code points.
# ---------------------------------------------------------------------------
HQ_AWK_LIB='
function cplen(s,  t) { t = s; return length(s) - gsub(/[\200-\277]/, "", t) }
function cpcut(s, k,  i, n) {
  n = 0
  for (i = 1; i <= length(s); i++)
    if (substr(s, i, 1) !~ /[\200-\277]/ && ++n > k) return substr(s, 1, i - 1)
  return s
}'

hq_cplen() {
  # hq_cplen <text> — its code point count.
  HQ_S="$1" LC_ALL=C awk "$HQ_AWK_LIB"' BEGIN { print cplen(ENVIRON["HQ_S"]) }'
}

hq_cpcut() {
  # hq_cpcut <text> <k> — its first <k> code points.
  HQ_S="$1" LC_ALL=C awk -v k="$2" "$HQ_AWK_LIB"' BEGIN { printf "%s", cpcut(ENVIRON["HQ_S"], k) }'
}

hq_fit() {
  # hq_fit <text> [<limit>] — the text when it fits <limit> code points
  # (HQ_QUESTION_MAX by default), else its head cut so that HQ_MORE appended
  # still fits.
  local n max="${2:-$HQ_QUESTION_MAX}"
  if [ "$(hq_cplen "$1")" -le "$max" ]; then
    printf '%s' "$1"
  else
    n=$((max - $(hq_cplen "$HQ_MORE")))
    printf '%s%s' "$(hq_cpcut "$1" "$n")" "$HQ_MORE"
  fi
}

# ---------------------------------------------------------------------------
# Reading the record — one pass, one tagged line per value.
# ---------------------------------------------------------------------------
hq_parse() {
  # hq_parse <record> — tagged lines `<tag>\t<value>`:
  #   Q folded question · L one question block line, folded (blank ones left
  #   out) · G the first 판정 요지 line, whole · O an option line · R the 추천
  #   line · B the 추천 근거 line · K the 선택지 리스크 value · S 스킬 · T 스텝 ·
  #   F 금지 후보 · D the count of 「」 pairs in 미결 결정 항목 · C a `**확인**: `
  #   line after the question block and before the option block · X one
  #   `- 줄 <k> — <line>` item of `**어긋남 예외 후보**`, as `<k>\t<line>`.
  LC_ALL=C awk '
    function fold(x) { gsub(/[ \t\r]+/, " ", x); sub(/^ /, "", x); sub(/ $/, "", x); return x }
    function val(x, h) { x = substr(x, length(h) + 1); sub(/[ \t\r]+$/, "", x); return x }
    function chunk(x) { x = fold(x); if (x != "") L[++nl] = x }
    stop { next }
    $0 == "<!-- /cc-pipeline-halt v1 -->" { stop = 1 }
    !q && index($0, "**질문 문면**:") == 1 {
      q = 1; nl = 0; s = substr($0, length("**질문 문면**:") + 1); chunk(s)
      next
    }
    q && (/^\*\*[^*][^*]*\*\*:/ || index($0, "<!-- /cc-pipeline-halt") == 1) { q = 0; done = 1; after = 1 }
    q && !done { s = s " " $0; chunk($0); next }
    stop { next }
    !xc && index($0, "**어긋남 예외 후보**:") == 1 { xc = 1; inx = 1; next }
    inx && (/^\*\*/ || index($0, "<!--") == 1) { inx = 0 }
    inx {
      x = $0; sub(/[ \t\r]+$/, "", x)
      if (match(x, /^- 줄 [0-9]+ — /)) {
        xk = x; sub(/^- 줄 /, "", xk); sub(/ .*/, "", xk)
        X[++nx] = xk "\t" substr(x, RLENGTH + 1)
      }
      next
    }
    after && !opt && index($0, "**확인**: ") == 1 { C[++nc] = $0 }
    inb && /^\*\*/ { inb = 0 }
    /^\*\*선택지\*\*:[ \t]*$/ { inb = 1; opt = 1; next }
    inb && /^- `[^`]+`$/ { O[++no] = $0; next }
    inb && /^- `[^`]+` — / { O[++no] = $0; next }
    !g && index($0, "**판정 요지**:") == 1 { g = 1; G = $0 }
    !r && index($0, "**추천**: ") == 1 { r = 1; R = $0 }
    !b && index($0, "**추천 근거**: ") == 1 { b = 1; B = $0 }
    !k && index($0, "**선택지 리스크**: ") == 1 { k = 1; K = val($0, "**선택지 리스크**: ") }
    !sk && index($0, "**스킬**: ") == 1 { sk = 1; S = val($0, "**스킬**: ") }
    !st && index($0, "**스텝**: ") == 1 { st = 1; T = val($0, "**스텝**: ") }
    !fb && index($0, "**금지 후보**: ") == 1 { fb = 1; F = val($0, "**금지 후보**: ") }
    !dd && index($0, "**미결 결정 항목**:") == 1 {
      # By index, not a bracket expression: under LC_ALL=C a bracket holds
      # bytes, and the bytes of 」 recur inside Hangul syllables.
      dd = 1; x = $0
      while ((i = index(x, "「")) && (j = index(substr(x, i + 3), "」"))) { D++; x = substr(x, i + 3 + j + 2) }
    }
    END {
      gsub(/[ \t\r]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s)
      printf "Q\t%s\n", s
      for (i = 1; i <= nl; i++) printf "L\t%s\n", L[i]
      if (g) printf "G\t%s\n", G
      for (i = 1; i <= no; i++) printf "O\t%s\n", O[i]
      if (r) printf "R\t%s\n", R
      if (b) printf "B\t%s\n", B
      if (k) printf "K\t%s\n", K
      if (sk) printf "S\t%s\n", S
      if (st) printf "T\t%s\n", T
      if (fb) printf "F\t%s\n", F
      printf "D\t%d\n", D
      for (i = 1; i <= nc; i++) printf "C\t%s\n", C[i]
      for (i = 1; i <= nx; i++) printf "X\t%s\n", X[i]
    }' "$1"
}

hq_first_url() {
  # hq_first_url <text> — its first `https://` address: printable ASCII up to
  # a space, a non-ASCII byte or one of )]>"'` — with trailing .,;:!? dropped.
  HQ_S="$1" LC_ALL=C awk 'BEGIN {
    s = ENVIRON["HQ_S"]; i = index(s, "https://"); if (!i) exit
    s = substr(s, i); u = ""
    for (j = 1; j <= length(s); j++) {
      c = substr(s, j, 1)
      if (c < "!" || c > "~" || index(")]>\"\047`", c)) break
      u = u c
    }
    sub(/[.,;:!?]+$/, "", u); printf "%s", u
  }'
}

hq_fallback() {
  # hq_fallback <skill> <step> <ban candidate> <open decision count> — the
  # sentence saying what a record without a 판정 요지 asks to decide.
  local skill="$1" step="$2"
  case "$skill" in
    visual-publish-unattended)
      case "$step" in
        '시각-판정'|'시각-판정 — '*) printf '%s' '캔버스의 화면을 구현 기준으로 승인할지 판정합니다'; return ;;
        '디자인-시스템-판정'|'디자인-시스템-판정 — '*) printf '%s' '디자인 시스템(팔레트와 토큰)을 승인할지 판정합니다'; return ;;
        '발행-실패'|'발행-실패 — '*) printf '%s' '실패한 발행을 다시 할지 판정합니다'; return ;;
        '금지-후보'|'금지-후보 — '*) printf '금지 후보 %s 를 금지 목록에 넣을지 판정합니다' "${3:-미기재}"; return ;;
      esac ;;
    autopilot-router-shift)
      case "$step" in
        '결정 수거 — 구현 전 결정'*) printf '구현 전 결정 항목 %s개를 어떻게 닫을지 판정합니다' "$4"; return ;;
        '교대 정지 — '*) printf '%s 교대 정지를 어떻게 처리할지 판정합니다' "${step#'교대 정지 — '}"; return ;;
      esac ;;
  esac
  printf '%s 의 %s 정지에 답합니다' "${skill:-미기재}" "${step:-미기재}"
}

hq_account_target() {
  # hq_account_target <skill> <step> — 0 for a canvas record, whose question
  # carries the account line; the same step forms `hq_fallback` tells apart.
  [ "$1" = visual-publish-unattended ] || return 1
  case "$2" in
    '시각-판정'|'시각-판정 — '*|'디자인-시스템-판정'|'디자인-시스템-판정 — '*|'발행-실패'|'발행-실패 — '*) return 0 ;;
  esac
  return 1
}

hq_design_doc() {
  # hq_design_doc <absolute record path> — `<run directory>\t<design document>`
  # found from the record's path, exit 0; or the 확인 불가 reason of the step
  # that failed, exit 1.
  local rec="$1" dir rd ledger='' manifest hdr ow base='' gcd doc cand
  dir=$(dirname "$rec")
  case "$dir" in
    */halt) rd=$(dirname "$dir") ;;
    *) printf '%s' '정지 기록이 런의 halt 디렉터리 밖에 있습니다'; return 1 ;;
  esac
  if [ -f "$rd/ledger-path" ] && [ -r "$rd/ledger-path" ]; then
    IFS= read -r ledger < "$rd/ledger-path" || true
  fi
  manifest=''
  [ -z "$ledger" ] || manifest="$(dirname "$ledger")/${rd##*/}.plan.md"
  if [ -z "$manifest" ] || [ ! -f "$manifest" ] || [ ! -r "$manifest" ]; then
    printf '%s' '런 매니페스트를 찾지 못했습니다'; return 1
  fi
  # The base, as `waiting-decisions.sh` derives it from the manifest header.
  hdr=$(sed -n '2,8p' "$manifest" | tr '\n' ' ')
  ow=$(printf '%s' "$hdr" | sed -n 's/.*[; ]origin-worktree=\([^;]*\).*/\1/p' | sed -e 's/[[:space:]]*-->.*$//' -e 's/[[:space:]]*$//')
  if [ -n "$ow" ]; then
    if gcd=$(cd "$ow" 2>/dev/null && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
      base=$(dirname "$gcd")
    else
      base=$ow
    fi
  fi
  doc=$(LC_ALL=C awk '
    /^## / { on = ($0 == "## 요소"); next }
    on && index($0, "**설계 문서**:") == 1 {
      v = substr($0, length("**설계 문서**:") + 1); gsub(/^[ \t]+|[ \t\r]+$/, "", v); print v; exit
    }' "$manifest")
  case "$doc" in
    ''|'(없음)') printf '%s' '매니페스트에 설계 문서가 없습니다'; return 1 ;;
  esac
  if [ -n "$base" ] && [ -f "$base/$doc" ]; then
    cand="$base/$doc"
  elif [ -f "/$doc" ]; then
    cand="/$doc"
  else
    printf '설계 문서를 찾지 못했습니다(%s)' "${base:+$base/}$doc"; return 1
  fi
  printf '%s\t%s' "$rd" "$cand"
}

hq_account_line() {
  # hq_account_line <absolute record path> — the record's account line (THE
  # ACCOUNT LINE in the head comment); never empty.
  local found why rd doc out rc=0 tab=$'\t' nl=$'\n'
  if ! found=$(hq_design_doc "$1"); then
    printf '%s%s' "$HQ_ACCOUNT_UNKNOWN" "$found"; return 0
  fi
  rd=${found%%"$tab"*}; doc=${found#*"$tab"}
  out=$(CC_PIPELINE_RUN_DIR="$rd" bash "$HQ_SELF_DIR/visual-config.sh" owner "$doc" 2>/dev/null) || rc=$?
  out=${out%%"$nl"*}
  case "$out" in
    "$HQ_ACCOUNT_PREFIX"*) printf '%s' "$out" ;;
    *) why="계정 도우미가 답하지 않았습니다(종료 코드 $rc)"; printf '%s%s' "$HQ_ACCOUNT_UNKNOWN" "$why" ;;
  esac
}

hq_paragraphs() {
  # hq_paragraphs <folded block lines> — each line its own paragraph, and a
  # paragraph broken after `.`, `?` or `!` (not after a digit) once it holds
  # HQ_SPLIT_AT code points. Only white space changes.
  HQ_S="$1" LC_ALL=C awk -v at="$HQ_SPLIT_AT" "$HQ_AWK_LIB"'
    function emit(x) { out = out (out == "" ? "" : "\n\n") x }
    BEGIN {
      n = split(ENVIRON["HQ_S"], ch, "\n"); out = ""
      for (i = 1; i <= n; i++) {
        if (ch[i] == "") continue
        m = split(ch[i], w, " "); p = w[1]
        for (j = 2; j <= m; j++) {
          e = substr(p, length(p), 1)
          d = length(p) > 1 ? substr(p, length(p) - 1, 1) : ""
          if ((e == "." || e == "?" || e == "!") && d !~ /[0-9]/ && cplen(p) >= at + 0) { emit(p); p = w[j] }
          else p = p " " w[j]
        }
        emit(p)
      }
      printf "%s", out
    }'
}

hq_risk_parts() {
  # hq_risk_parts <risk value> <labels, one per line> — `<label>\t<risk>` per
  # part when every part heads with a distinct option label; nothing otherwise.
  HQ_S="$1" HQ_L="$2" LC_ALL=C awk 'BEGIN {
    nl = split(ENVIRON["HQ_L"], ls, "\n"); for (i = 1; i <= nl; i++) if (ls[i] != "") lab[ls[i]] = 1
    n = split(ENVIRON["HQ_S"], ps, " / ")
    for (i = 1; i <= n; i++) {
      if (ps[i] !~ /^`[^`]+` — /) exit
      l = substr(ps[i], 2); l = substr(l, 1, index(l, "`") - 1)
      if (!(l in lab) || (l in seen)) exit
      # `<label>` — : two backticks, two spaces and the three bytes of the dash.
      seen[l] = 1; L[i] = l; R[i] = substr(ps[i], length(l) + 8)
    }
    for (i = 1; i <= n; i++) printf "%s\t%s\n", L[i], R[i]
  }'
}

hq_ledger_tail() {
  # hq_ledger_tail <absolute record path> — `<ledger>\t<tail>`: the ledger the
  # record's run directory names in `ledger-path`, and the record's path from
  # the run directory's name down, which a row's `중단 기록` ends in. Nothing
  # when the record is not under a run's `halt/` or `halt/shift/` or the ledger
  # cannot be read.
  local rec="$1" dir rd lp ledger=''
  dir=$(dirname "$rec")
  case "$dir" in
    */halt) rd=$(dirname "$dir") ;;
    */halt/shift) rd=$(dirname "$(dirname "$dir")") ;;
    *) return 0 ;;
  esac
  lp="$rd/ledger-path"
  [ -f "$lp" ] && [ -r "$lp" ] || return 0
  IFS= read -r ledger < "$lp" || [ -n "$ledger" ] || return 0
  [ -n "$ledger" ] && [ -f "$ledger" ] && [ -r "$ledger" ] || return 0
  printf '%s\t%s' "$ledger" "/${rd##*/}/${rec#"$rd"/}"
}

hq_park_consequence() {
  # hq_park_consequence <absolute record path> — `<park 라벨>\t<절>` of the last
  # `park 귀결` row naming the record, found the way `hq_refusal` finds its
  # row, when the row carries both and its `기록 다이제스트` is the record's
  # sha256 now (`shasum -a 256`, as the gate measures it). Nothing otherwise —
  # no row, a digest that differs, no `park 라벨`, or no working `shasum`.
  local rec="$1" lt ledger tail row dig lab cl now tab=$'\t'
  lt=$(hq_ledger_tail "$rec")
  [ -n "$lt" ] || return 0
  ledger=${lt%%"$tab"*}; tail=${lt#*"$tab"}
  row=$(HQ_T="$tail" LC_ALL=C awk '
    function fld(k,   i, v) {
      for (i = 2; i <= nf; i++) if (index(f[i], k "=") == 1) {
        v = substr(f[i], length(k) + 2); sub(/[ \t\r]+$/, "", v); return v
      }
      return ""
    }
    BEGIN { t = ENVIRON["HQ_T"] }
    index($0, "- `park 귀결` | ") == 1 {
      nf = split($0, f, / \| /)
      v = fld("중단 기록")
      if (length(v) < length(t) || substr(v, length(v) - length(t) + 1) != t) next
      d = fld("기록 다이제스트"); l = fld("park 라벨"); c = fld("절"); hit = 1
    }
    END { if (hit) printf "%s\t%s\t%s", d, l, c }' "$ledger" 2>/dev/null) || return 0
  [ -n "$row" ] || return 0
  dig=${row%%"$tab"*}; row=${row#*"$tab"}
  lab=${row%%"$tab"*}; cl=${row#*"$tab"}
  [ -n "$dig" ] && [ -n "$lab" ] && [ -n "$cl" ] || return 0
  now=$(shasum -a 256 "$rec" 2>/dev/null) || return 0
  now=${now%% *}
  [ "$now" = "$dig" ] || return 0
  printf '%s\t%s' "$lab" "$cl"
}

hq_park_desc() {
  # hq_park_desc <설명> <절 목록> — the description with the gate's fixed
  # consequence sentence after it, joined as the gate joins it: `<설명>. <문장>`,
  # or `<설명> <문장>` when the description already ends in a period. The ids
  # are joined with `·`.
  local s
  s="이 답은 종료 절 $(printf '%s' "$2" | sed 's/,/·/g') 을 이 답을 근거로 불가능으로 정산하는 데까지 동의한다 — 런은 무효화로 끝난다"
  case "$1" in
    '') printf '%s' "$s" ;;
    *.) printf '%s %s' "$1" "$s" ;;
    *) printf '%s. %s' "$1" "$s" ;;
  esac
}

hq_refusal() {
  # hq_refusal <absolute record path> — the refusal part of the body, or
  # nothing. Rows are split on ` | ` as the gate's row readers split them.
  local rec="$1" lt ledger tail tab=$'\t'
  lt=$(hq_ledger_tail "$rec")
  [ -n "$lt" ] || return 0
  ledger=${lt%%"$tab"*}; tail=${lt#*"$tab"}
  HQ_T="$tail" LC_ALL=C awk '
    function fld(k,   i, v) {
      for (i = 2; i <= nf; i++) if (index(f[i], k "=") == 1) {
        v = substr(f[i], length(k) + 2); sub(/[ \t\r]+$/, "", v); return v
      }
      return ""
    }
    BEGIN { t = ENVIRON["HQ_T"] }
    index($0, "- `auto-refused` | ") == 1 {
      nf = split($0, f, / \| /)
      v = fld("중단 기록")
      if (length(v) < length(t) || substr(v, length(v) - length(t) + 1) != t) next
      by = fld("답한 주체"); lab = fld("추천"); why = fld("사유"); hit = 1
    }
    END {
      if (!hit) exit
      if (lab == "") lab = "(없음)"
      if (by == "좌석") printf "좌석이 추천 `%s` 을 고르지 않은 이유: %s", lab, why
      else if (by == "스테이지") printf "스테이지가 추천 `%s` 을 스스로 답하지 못한 이유: %s", lab, why
    }' "$ledger" 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Rendering.
# ---------------------------------------------------------------------------
hq_render() {
  # hq_render <record> [<approval id>]
  local rec="$1" appr="${2:-}" hdr abs name last tag v line nl=$'\n' tab=$'\t'
  local q='' chunks='' nchunks=0 gist_line='' gist='' opts='' rec_l='' basis='' risk='' skill='' step='' ban='' ndec=0 confirms=''
  local question source fb url body part labels parts ol lab desc pv json
  [ -f "$rec" ] && [ -r "$rec" ] || hq_die "기록을 읽지 못했습니다: $rec"
  command -v jq >/dev/null 2>&1 || hq_die 'jq 가 없어 출력을 만들지 못합니다'
  last=$(LC_ALL=C awk 'NF { l = $0 } END { print l }' "$rec")
  [ "$last" = "$HQ_FENCE" ] || hq_die "닫는 울타리가 마지막 줄이 아닙니다: $rec" 3
  LC_ALL=C grep -q '^\*\*질문 문면\*\*:' "$rec" || hq_die "질문 문면이 없습니다: $rec" 3
  abs="$(cd "$(dirname "$rec")" && pwd)/$(basename "$rec")"
  name=$(basename "$rec"); name=${name%.md}

  while IFS= read -r line; do
    tag=${line%%"$tab"*}; v=${line#*"$tab"}
    case "$tag" in
      Q) q=$v ;;
      L) chunks="$chunks$v$nl"; nchunks=$((nchunks + 1)) ;;
      G) gist_line=$v ;;
      O) opts="$opts$v$nl" ;;
      R) rec_l=$v ;;
      B) basis=$v ;;
      K) risk=$v ;;
      S) skill=$v ;;
      T) step=$v ;;
      F) ban=$v ;;
      D) ndec=$v ;;
      C) confirms="$confirms$v$nl" ;;
    esac
  done <<EOF
$(hq_parse "$rec")
EOF
  if [ -n "$gist_line" ]; then
    gist=${gist_line#'**판정 요지**:'}
    gist=$(printf '%s' "$gist" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  fi

  # A canvas record's account line, and the head it puts on the question.
  local acct='' head='' budget=$HQ_QUESTION_MAX
  if hq_account_target "$skill" "$step"; then
    acct=$(hq_account_line "$abs")
    head=$acct
    [ "$(hq_cplen "$head")" -le "$HQ_HEAD_MAX" ] || head="$(hq_cpcut "$head" $((HQ_HEAD_MAX - 1)))…"
    budget=$((HQ_QUESTION_MAX - $(hq_cplen "$head") - 3))
  fi

  # The question field.
  fb='' url=''
  if [ "$(hq_cplen "$q")" -le "$budget" ]; then
    question=$q; source='원문'
  elif [ -n "$gist" ]; then
    question=$(hq_fit "[$name] $gist" "$budget"); source='요지'
  else
    source='대체'
    fb=$(hq_fallback "$skill" "$step" "$ban" "$ndec")
    url=$(hq_first_url "$q")
    question="[$name] $fb"
    if [ "$(hq_cplen "$question")" -gt "$budget" ]; then
      question=$(hq_fit "$question" "$budget")
    elif [ -n "$url" ] && [ "$(hq_cplen "$question — 주소: $url")" -le "$budget" ]; then
      question="$question — 주소: $url"
      [ "$(hq_cplen "$question (원문은 위 본문)")" -gt "$budget" ] || question="$question (원문은 위 본문)"
    elif [ -z "$url" ] && [ "$(hq_cplen "$question (원문은 위 본문)")" -le "$budget" ]; then
      question="$question (원문은 위 본문)"
    fi
  fi
  [ -z "$head" ] || question="$head · $question"

  # The body, part by part.
  body=''
  hq_add() { [ -z "$1" ] || body="$body${body:+$nl$nl}$1"; }
  hq_add "$acct"
  hq_add "$(hq_refusal "$abs")"
  if [ -n "$gist" ]; then
    hq_add "$gist_line"
  elif [ "$source" = "대체" ]; then
    hq_add "**판정 요지**(기록에 없어 좌석 도우미가 만든 문장): $fb${url:+ — 주소: $url}"
  fi
  hq_add "$rec_l"
  hq_add "$basis"
  if [ "$source" != "원문" ] || [ "$nchunks" -ge 2 ]; then
    hq_add "**질문 원문**"
    hq_add "$(hq_paragraphs "$chunks")"
  fi
  if [ -n "$confirms" ]; then
    hq_add "**질문 뒤 인용 줄**"
    while IFS= read -r line; do hq_add "$line"; done <<EOF
$confirms
EOF
  fi
  labels=$(printf '%s' "$opts" | LC_ALL=C awk '{ l = substr($0, 4); sub(/`.*/, "", l); print l }')
  parts=''
  if [ -n "$risk" ]; then
    parts=$(hq_risk_parts "$risk" "$labels")
    if [ -n "$parts" ]; then
      part='**선택지 리스크**'
      while IFS= read -r line; do
        part="$part$nl- \`${line%%"$tab"*}\` — ${line#*"$tab"}"
      done <<EOF
$parts
EOF
      hq_add "$part"
    else
      hq_add "**선택지 리스크**: $risk"
    fi
  fi
  hq_add "기록: $abs"

  # The options, byte for byte, with each label's risk as its preview — but
  # for the park consequence's sentence at the end of the one label its row
  # names.
  local pcl pclab='' pclist=''
  pcl=$(hq_park_consequence "$abs")
  if [ -n "$pcl" ]; then pclab=${pcl%%"$tab"*}; pclist=${pcl#*"$tab"}; fi
  json='[]'
  while IFS= read -r ol; do
    [ -n "$ol" ] || continue
    lab=${ol#'- `'}; lab=${lab%%\`*}
    desc=''
    case "$ol" in *'` — '*) desc=${ol#*'` — '} ;; esac
    [ -z "$pclab" ] || [ "$lab" != "$pclab" ] || desc=$(hq_park_desc "$desc" "$pclist")
    pv=''
    [ -z "$parts" ] || pv=$(printf '%s\n' "$parts" | LC_ALL=C awk -F'\t' -v l="$lab" '$1 == l { print substr($0, length(l) + 2); exit }')
    json=$(printf '%s' "$json" | jq -c --arg l "$lab" --arg d "$desc" --arg p "$pv" \
      '. + [{label: $l, description: $d} + (if $p == "" then {} else {preview: $p} end)]') || hq_die '선택지를 JSON 으로 만들지 못했습니다'
  done <<EOF
$opts
EOF
  hdr=$(hq_cpcut "$name" 12)
  if [ -n "$appr" ] && [ "$(hq_cplen "$appr")" -le 12 ]; then hdr="$appr"; fi
  jq -n --arg question "$question" --arg header "$hdr" --arg body "$body" \
    --arg source "$source" --argjson options "$json" \
    '{question: $question, header: $header, body: $body, source: $source, options: $options}'
}

hq_form() {
  # hq_form <record> [<approval id>] — the question form input for the record:
  # render's question, header and options' label and description taken from
  # render's own output, so the two never differ by a byte.
  #
  # A record whose `**어긋남 예외 후보**` lists one line or more, asked with a
  # first question that offers `승인`, gets a second question shown only when
  # `승인` is chosen: id `exceptions`, kind `multi`, one option `줄 <k>` per
  # candidate in the record's order with the line, uncut, as its description,
  # and last `고를 줄 없음`; no recommendation, no other answer and no note. A
  # form over the question form's total length limit is not printed: exit 4,
  # and the seat asks by its fallback.
  local rec="$1" appr="${2:-}" out name title exj json
  out=$(hq_render "$rec" "$appr") || exit $?
  name=$(basename "$rec"); name=${name%.md}
  title=$(hq_cpcut "[$name] 승인 질문" "$HQ_TITLE_MAX")
  exj=$(hq_parse "$rec" | LC_ALL=C awk 'index($0, "X\t") == 1 { print substr($0, 3) }' \
    | jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t")
        | {label: ("줄 " + .[0]), description: (.[1:] | join("\t"))})') \
    || hq_die '예외 후보를 JSON 으로 만들지 못했습니다'
  json=$(printf '%s' "$out" | jq --arg title "$title" --argjson ex "$exj" \
    --arg exq "$HQ_EXCEPTION_QUESTION" --arg none "$HQ_EXCEPTION_NONE" --arg nonedesc "$HQ_EXCEPTION_NONE_DESC" '
    [.options[] | {label: .label, description: .description}] as $o
    | {
    title: $title,
    questions: ([{
      id: "answer",
      header: .header,
      question: .question,
      kind: "single",
      options: $o,
      allowOther: false,
      allowNote: true
    }] + (if ($ex | length) > 0 and any($o[]; .label == "승인") then [{
      id: "exceptions",
      header: "예외 줄",
      question: $exq,
      kind: "multi",
      options: ($ex + [{label: $none, description: $nonedesc}]),
      allowOther: false,
      allowNote: false,
      when: {id: "answer", selected: ["승인"]}
    }] else [] end))
  }') || hq_die '질문지 입력을 JSON 으로 만들지 못했습니다'
  [ "$(hq_cplen "$json")" -le "$HQ_FORM_TOTAL_MAX" ] \
    || hq_die "질문지가 명세의 글자 총량 상한(${HQ_FORM_TOTAL_MAX})을 넘습니다: $rec" 4
  printf '%s\n' "$json"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  if { [ "$#" -ne 3 ] && [ "$#" -ne 5 ]; } || { [ "$1" != "render" ] && [ "$1" != "form" ]; } \
     || [ "$2" != "--record" ] || { [ "$#" -eq 5 ] && [ "$4" != "--approval" ]; }; then
    printf 'usage: halt-question.sh render|form --record <record path> [--approval <id>]\n' >&2
    exit 2
  fi
  if [ "$1" = "form" ]; then hq_form "$3" "${5:-}"; else hq_render "$3" "${5:-}"; fi
fi
