#!/usr/bin/env bash
# Host settings of the visual design skills: the Claude Design account each
# design document's canvases belong to, the per-phase model table, and the ban
# list the reviewers and the machine check read.
#
# Three host files live in the host settings directory, all mode 644 and none
# named `*.env`:
#
#   claude-design   `allow = <address>` (zero or more lines), `account =
#                   <address>` and `lane = <lane id>` — written by a person, never seeded, never copied into a run.
#                   The allow list is every `allow` value together with the
#                   last `account` value, compared case-insensitively; a file
#                   with one `account` line alone allows that one account
#   visual-models   `key = value` lines overriding the skill defaults
#   visual-bans     `<id> | <kind> | <description> | <pattern or ->` lines,
#                   seeded from visual-bans.seed beside this script
#
# The directory is `${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds` and nothing else:
# there is deliberately no environment variable that points this script at a
# different file, because a path a run could re-point is the very risk the
# account pin exists to close. Tests move XDG_CONFIG_HOME instead.
#
# Each design document has one account record,
# `<base>/docs/visual-account/<slug>.md` — `<base>` and `<slug>` derived as the
# sidecar's are. Its head is `<!-- cc-visual-account v1; writer=…; reader=…;
# owner-doc=<document key> -->` and its lines are `**계정**` and `**출처**`
# (`발행 · <UTC ISO>`, `지정 · <UTC ISO>`, `이관 · <run id> · 이관 <s> · <UTC
# ISO>`, `이동 · <UTC ISO>` or `이동 · <run id> · 이관 <s> · <UTC ISO>`), and
# while a move waits to be carried out, `**이동**: 대기 · 이전 <address>` — the
# account whose canvases the document still has. A record with more than one
# `**이동**` line, or one outside that form, does not parse. Only `record`,
# `assign`, `move`, `moved` and the gate write it.
#
# The expected account of a document comes from one rule, `doc_expected`, and
# the first row that applies answers:
#   1. the run-local migration record `${CC_PIPELINE_RUN_DIR}/visual-lane`
#      exists → its `**계정**` (기록, 런이관), or 손상 when it does not parse;
#   2. the account record exists → its `**계정**` (기록, 문서기록), or 손상
#      when its head is not v1, its `owner-doc` is not this document, its
#      `**계정**` is empty, or the document-level migration record also parses
#      and names a different account. A 손상 here never falls to row 3;
#   3. the document-level migration record `<base>/docs/visual-lane/<slug>.md`
#      parses as `cc-visual-lane-doc v1` → its `**계정**` (기록, 문서이관);
#      a file that does not parse counts as absent;
#   4. this document's sidecar (same `owner-doc`) holds an `**아티팩트**`
#      value other than `(미발행)` → 미지정: published, no record, no guess;
#   5. otherwise (a new document) → 허용 with the allow list, or 미설정 when
#      the list is empty.
# `account`, `expect` and `record` all read it, so the stage's K0, the gate's
# pre-launch check and the interactive seat cannot expect different accounts.
# A document argument that is not a file or sits outside git is a usage error
# (exit 2) for all four document subcommands, which then write nothing.
#
# Subcommands:
#   account <doc>      read `command claude auth status --json` in THIS
#                      process's own config directory, compare its `email`
#                      with the document's expected account, append one line
#                      to the host log, print the verdict: 일치, 불일치,
#                      미지정, 미설정 or 판독실패 (손상 and an unreadable login).
#                      The first line is `계정 판정: <verdict> (판독 <local
#                      part>, 기대 <local part|허용 목록|->)`, the second
#                      `기준: <런 이관 기록|문서 계정 기록|문서 이관 기록|허용
#                      목록> <path>` when one of those decided. Between the
#                      two, `이동 대기: 이전 <local part>` when the account
#                      record waits for a move (whatever the verdict), and on
#                      불일치 `이동 가능: 예|아니오` — 예 when the document is
#                      published, its expected account comes from its account
#                      record, the full login address is in the allow list, no
#                      other allowed address shares its local part, and the
#                      cc-lane inventory is absent or names a lane logged in as
#                      that login (the lane rule of `move`). 일치 exits 0,
#                      every other verdict 1. Refused inside a run, except in
#                      the visual publish stage (below).
#   expect <doc>       print the document's expected account kind and value on
#                      one line and exit 0: `기록 <address> <런이관|문서기록|
#                      문서이관>`, `허용 <address> <address>…`, `미지정
#                      <sidecar path>`, `미설정` or `손상 <path>`. With
#                      `--move` it prints the account record's move line
#                      instead, ignoring the run-local record: `대기 <account>
#                      <earlier address>`, `없음` (no record, or no `**이동**`
#                      line) or `손상 <path>` (a record that does not parse) —
#                      the reading the gate's move commit takes. Read-only,
#                      and allowed inside a run: the gate calls its own copy
#                      before it launches a visual publish stage in a run with
#                      routing off and compares the login itself. The gate's
#                      grading table has no row for it, so a stage that calls
#                      it is refused there.
#   record <doc>       the first publish's account record, written right after
#                      K2 passes. The value is this process's login, never an
#                      argument. A run-local migration record → nothing
#                      written, exit 0 (the gate writes the record when it
#                      closes a migrating stage). A 문서기록 or 문서이관 record →
#                      exit 0 when the login equals it, else 1. 허용 → written
#                      (`출처: 발행`) only when the login is in the list, else 1.
#                      미지정, 미설정, 손상 and an unreadable login → 1. The
#                      write links a temporary file onto the record name, so it
#                      never replaces an existing record; losing that race
#                      reads the winner and exits 0 only when it equals the
#                      login. Refused inside a run, except in the visual
#                      publish stage (below).
#   assign <doc> <address> [--replace]
#                      a person's assignment (`출처: 지정`). Only an address in
#                      the allow list; an equal existing record writes nothing
#                      and succeeds; a different (or 손상) record is replaced
#                      only with `--replace`; an address other than the
#                      document-level migration record's is refused even with
#                      `--replace`. Refused inside every run. When the
#                      document is published and its account record names
#                      another account, the answer also points at `move`.
#   move <doc> <address|--login>
#                      a person's move of a published document to another
#                      account: the canvases are published again by that
#                      account on the next visual session or publish stage.
#                      `--login` takes the full address this process's own
#                      config directory is logged in as. Only a published
#                      document whose expected account comes from its account
#                      record (`expect` prints `기록 … 문서기록`), only an
#                      address in the allow list, and only one other than the
#                      expected account — except that a record already waiting
#                      for a move to that address only gets its lane pin
#                      written again. Writes, in order: finds the lane of the
#                      cc-lane inventory logged in as that address — with no
#                      inventory file it goes on with no lane (a host with no
#                      routed run to read a pin); an inventory that does not
#                      read, or no lane logged in so → nothing written, exit 1;
#                      removes a document-level migration record naming another
#                      account; reads the account record again and, when its
#                      bytes are what the first read saw, rewrites it as
#                      `**계정**: <address>`, `**출처**: 이동 · <UTC ISO>`,
#                      `**이동**: 대기 · 이전 <earlier address>` (a record
#                      already waiting keeps its `이전`); then, when it found a
#                      lane, writes the document-level migration record with
#                      that lane and address. A record already waiting for the
#                      address on a host with no inventory has nothing to write:
#                      it says so and exits 0. Refused inside every run.
#   moved <doc>        a person's close of an interactive move: copies the
#                      `코멘트 못 읽음` and `코멘트 보낸 것 없음` lines of the
#                      move progress file
#                      `<base>/docs/visual-move/<slug>.md` to marker files
#                      `<base>/docs/visual-move/<slug>.못읽음.<screen id>.txt`,
#                      removes the progress file, and rewrites the account
#                      record as `**출처**: 이동 · <UTC ISO>` with no `**이동**`
#                      line — after reading it again, refusing when its bytes
#                      changed. Comment copies and markers stay. A record with
#                      no `**이동**` line writes nothing and exits 0. Refused
#                      inside every run.
#   allowed           print the allow list, one address per line; an empty
#                      list exits 1. Read-only, and allowed inside a run.
#   lane             print the lane id the gate pins a visual publish stage
#                      to: the record's `**레인**` when the record exists, else
#                      the `lane` value of claude-design. No value (no file, no
#                      line, an empty value) or a record that does not parse
#                      prints nothing and exits 1, and so does a record whose
#                      `**레인**` is `-` (a move with no lane: the record
#                      decides, and the host `lane` is not read). Read-only, and allowed
#                      inside a run.
#   models            print the resolved model table, `<key> = <value> |
#                      <기본값|호스트 설정>`, one line per key in a fixed order.
#                      An unknown key or a value outside the vocabulary keeps
#                      that key at its default and is reported on stderr.
#   bans               print the host ban list verbatim; when the host file is
#                      absent print the plugin seed instead, read-only, under
#                      the header line `# 호스트 파일 없음 — 씨앗 사용`.
#                      Writes nothing.
#   seed               copy the plugin seed to the host file only when the host
#                      file is absent (file 644, a new directory 700). Refused
#                      inside a run.
#   append [--from <doc>] <line>
#                      append one approved ban line after checking its form.
#                      Takes the ban line itself or a sidecar candidate line
#                      (`- \`<id>\` | ... — <n>회 <screen id>`), whole or with
#                      the `- `, the backticks or the source tail already
#                      gone. With --from the design document's sidecar then
#                      loses that id's lines under `### 금지 후보`, and the
#                      heading when none is left; a list that already holds the
#                      very same line is not changed and only the sidecar is.
#                      Another line of the same id is refused either way. When
#                      the sidecar cannot be changed the added line stays and
#                      the exit code is 3. Refused inside a run, except in the
#                      visual publish stage (below).
#   snapshot [--part models|bans|refs]
#                      the unattended copy: find the run's interview record by
#                      path convention, check it against the manifest's
#                      `사전 인가` row (same file AND same sha256), then print
#                      the model and ban sub-blocks of its `## 시각 방향`. Any
#                      mismatch exits 1 with the reason.
#                      `--part refs` prints the `### 레퍼런스` sub-block instead,
#                      three lines per item: `- <n> | <종류> | <상태> | <absolute
#                      path or -> | <원본>` and the two point lines. The state is
#                      `사용`, `글로만(이미지 없음)`, `글로만(파일 없음)` or
#                      `글로만(sha256 다름)`; none of them is a failure. A record
#                      without the block prints `없음`, a block outside the form
#                      is a mismatch. The form with no part never prints it.
#   refs-check <record> --base <dir>
#                      the kickoff's check before it freezes the record: when
#                      the `**레퍼런스**` value of `## 시각 방향` does not begin
#                      with `없음`, the `### 레퍼런스` sub-block must exist in its
#                      form, every image and source file must exist under <dir>
#                      and every image must have the recorded sha256. One reason
#                      per line on stderr and exit 1; nothing is printed on
#                      success. Reads no manifest.
#   canvas <doc>       this login's Design System canvas, read from the
#                      `**계정 캔버스**: <address> · <URL> · tokens.css sha256
#                      <hex>` lines of `<base>/docs/visual-system/system.md`
#                      (one line per account compared case-insensitively, one
#                      line per URL). Prints one line and exits 0:
#                      `캔버스 <URL> 일치` (this account's line whose sha256
#                      equals the `tokens.css` beside it), `캔버스 <URL> 뒤처짐`
#                      (it differs, or `tokens.css` is gone), `캔버스 없음 —
#                      첫 캔버스 <URL>` (no line for this account, the
#                      `**아티팩트**` value is a URL no account line names, and
#                      no other account has a line), `캔버스 없음 — 첫 캔버스
#                      <URL> 뒤처짐` (the same, but another account has a
#                      line; the other account's address and URL are not
#                      printed) or
#                      `캔버스 없음`. No `system.md`, a head whose `owner-repo=`
#                      is not this repository, an unreadable login or a
#                      malformed account canvas line (two for one account, two
#                      for one URL, a line outside the form) prints
#                      `캔버스 판독 실패 — <reason>` and exits 1. Writes
#                      nothing and logs nothing, so it runs inside a run too.
#   canvas <doc> --pin <URL>
#                      write this login's line with the current `tokens.css`
#                      sha256: add it when the account has none, update the
#                      sha256 when it names the same URL. A line of this
#                      account naming another URL prints `캔버스 이미 있음
#                      <URL>` and exits 1; another account's line naming the
#                      same URL exits 1. The account is this process's login,
#                      never an argument. A new line goes after the last
#                      account canvas line, else after `**tokens.css sha256**`,
#                      else before `**금지 해제**`, else at the end. The write
#                      goes through a temporary file in the same directory and
#                      a rename, and the file is read again right before the
#                      rename: when another writer changed it meanwhile, the
#                      decision is taken again on the new bytes so that
#                      writer's line survives. Prints `캔버스 <URL> 일치` on
#                      success. Refused inside a run, except in the visual
#                      publish stage (below). No output of either form carries
#                      an address.
#
# Inside a run, `account`, `append`, `record` and `canvas --pin` run only when
# the gate launched this process as a visual publish stage, which it marks with
# `CC_PIPELINE_VISUAL_PUBLISH=1` and sets for that kind alone, and only from
# the copy of this script beside that gate (`CC_PIPELINE_GATE`). The gate grades
# all four per act besides (`account`, `record` and `canvas --pin` only on the
# run's own design document, `append` only against a person's approval of that
# very candidate). `seed`, `assign`, `move` and `moved` are refused inside every
# run, that stage included.
#
# The log `${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/claude-design-account.log`
# gets one line per account read: time, verdict, the local part read and the
# local part expected. Never the domain, and nothing reads it for control.
#
# Exit codes:
#   0 — success (account: 일치)
#   1 — a verdict other than 일치, a refused record, assign or append, an empty
#       allow list, a snapshot mismatch, a refs-check violation, a canvas read
#       failure or a refused canvas pin
#   2 — usage error (a document argument that does not resolve included), or a
#       subcommand refused because it runs inside a run
#   3 — append --from: the line is on the host ban list, the sidecar line could
#       not be removed
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike; `grep -E` only.

set -euo pipefail

script_dir=$(cd -P "$(dirname "$0")" && pwd -P)
SEED="$script_dir/visual-bans.seed"
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds"
ACCOUNT_FILE="$CONF_DIR/claude-design"
MODELS_FILE="$CONF_DIR/visual-models"
BANS_FILE="$CONF_DIR/visual-bans"
ACCOUNT_LOG="$STATE_DIR/claude-design-account.log"

MODEL_KEYS='ds-generate screen-generate polish implement-large implement-large-threshold'
MODEL_VOCAB='opus sonnet haiku fable'

usage() {
  echo "사용법: visual-config.sh account <문서> | expect <문서> [--move] | record <문서> | assign <문서> <주소> [--replace] | move <문서> <주소|--login> | moved <문서> | canvas <문서> [--pin <URL>] | allowed | lane | models | bans | seed | append [--from <문서>] <줄> | snapshot [--part models|bans|refs] | refs-check <기록> --base <디렉터리>" >&2
  exit 2
}

refuse_in_run() {
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    echo "visual-config.sh $1: 런 안에서는 거절한다 — 사람 좌석에서만 돈다 (CC_PIPELINE_RUN_ID 가 있다)" >&2
    exit 2
  fi
}

refuse_in_run_unless_publish() {
  # The visual publish stage's marker lifts the refusal for `account`,
  # `append`, `record` and `canvas --pin` alone, and only for the copy beside the gate the stage was
  # launched with (`CC_PIPELINE_GATE`): that is the copy the gate grades
  # against a person's answer. Any other copy — the run's source checkout, a
  # worktree — would otherwise write the host files on the marker alone, with
  # no gate check behind it. Every other caller inside a run is refused as
  # before.
  if [ "${CC_PIPELINE_VISUAL_PUBLISH:-}" = "1" ] && [ -n "${CC_PIPELINE_GATE:-}" ]; then
    local gate_dir
    gate_dir=$(cd -P "$(dirname "$CC_PIPELINE_GATE")" 2>/dev/null && pwd -P) || gate_dir=''
    [ -n "$gate_dir" ] && [ "$gate_dir" = "$script_dir" ] && return 0
  fi
  refuse_in_run "$1"
}

trim() {
  printf '%s' "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

local_part() {
  case "$1" in
    '') printf '%s' '-' ;;
    *@*) printf '%s' "${1%%@*}" ;;
    *) printf '%s' "$1" ;;
  esac
}

model_default() {
  case "$1" in
    ds-generate) echo fable ;;
    screen-generate) echo opus ;;
    polish) echo fable ;;
    implement-large) echo fable ;;
    implement-large-threshold) echo 300 ;;
  esac
}

model_value_ok() {
  local key=$1 val=$2 v
  if [ "$key" = implement-large-threshold ]; then
    printf '%s' "$val" | grep -qE '^[1-9][0-9]*$'
    return
  fi
  for v in $MODEL_VOCAB; do
    [ "$v" = "$val" ] && return 0
  done
  return 1
}

is_model_key() {
  local k
  for k in $MODEL_KEYS; do
    [ "$k" = "$1" ] && return 0
  done
  return 1
}

# --- run-local migration record -----------------------------------------------
# `${CC_PIPELINE_RUN_DIR}/visual-lane` is written by the gate alone when the
# router migrates (or a next run inherits) the publish pin. When it exists it
# replaces the host file's `lane` and `account`. A record that exists but does
# not parse never falls back to the host file: `rec_state` is `없음`, `정상` or
# `손상`, and `rec_lane`/`rec_account` hold the values of a `정상` record. The
# `**이관**` and `**승계**` lines are not read here.
RUN_LANE_RECORD=''
rec_state=없음
rec_lane=''
rec_account=''

run_record_read() {
  [ -n "${CC_PIPELINE_RUN_DIR:-}" ] || return 0
  RUN_LANE_RECORD="${CC_PIPELINE_RUN_DIR}/visual-lane"
  [ -e "$RUN_LANE_RECORD" ] || return 0
  rec_state=손상
  [ -f "$RUN_LANE_RECORD" ] || return 0
  local head line
  head=$(head -n 1 "$RUN_LANE_RECORD" 2>/dev/null || true)
  case "$head" in '<!-- cc-visual-lane v1;'*) ;; *) return 0 ;; esac
  line=$(grep -E '^\*\*레인\*\*: ' "$RUN_LANE_RECORD" | tail -n 1 || true)
  rec_lane=$(trim "${line#\*\*레인\*\*: }")
  line=$(grep -E '^\*\*계정\*\*: ' "$RUN_LANE_RECORD" | tail -n 1 || true)
  rec_account=$(trim "${line#\*\*계정\*\*: }")
  if [ -z "$rec_lane" ] || [ -z "$rec_account" ]; then
    rec_lane=''
    rec_account=''
    return 0
  fi
  rec_state=정상
}

# --- document paths -----------------------------------------------------------
# The same derivation `visual-check.sh` (`locate_sidecar`) and `run.sh`
# (`visual_sidecar_path`) use: the document key is the path below the
# document's repository top, the slug is that key without `.md` with `/`
# spelled `-`, and the base is the repository's common git directory's parent,
# so a segment worktree and the main checkout name one file. Sets DOC_KEY
# SIDECAR ACCT_RECORD DOC_LANE_RECORD, or prints the reason on stderr and
# returns 1.
DOC_KEY=''
DOC_BASE=''
DOC_SLUG=''
SIDECAR=''
ACCT_RECORD=''
DOC_LANE_RECORD=''

doc_locate() {
  local doc=$1 dir top docp gcd base slug
  [ -n "$doc" ] && [ -f "$doc" ] || { echo "visual-config.sh: 설계 문서가 파일이 아니다: ${doc}" >&2; return 1; }
  dir=$(cd "$(dirname "$doc")" 2>/dev/null && pwd -P) || { echo "visual-config.sh: 설계 문서 디렉터리를 풀 수 없다: ${doc}" >&2; return 1; }
  top=$(cd "$dir" && git rev-parse --show-toplevel 2>/dev/null) || { echo "visual-config.sh: 설계 문서가 git 트리 밖이다: ${doc}" >&2; return 1; }
  top=$(cd "$top" && pwd -P) || return 1
  docp="$dir/$(basename "$doc")"
  DOC_KEY=${docp#"$top"/}
  slug=$(printf '%s' "${DOC_KEY%.md}" | tr '/' '-')
  gcd=$(cd "$dir" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { echo "visual-config.sh: 베이스를 풀 수 없다: ${doc}" >&2; return 1; }
  base=$(dirname "$gcd")
  DOC_BASE=$base
  DOC_SLUG=$slug
  SIDECAR="$base/docs/visual/${slug}.md"
  ACCT_RECORD="$base/docs/visual-account/${slug}.md"
  DOC_LANE_RECORD="$base/docs/visual-lane/${slug}.md"
}

lower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

# The `**계정**` of the document-level migration record, or nothing when the
# file is absent, its head is not `cc-visual-lane-doc v1`, or the line is
# missing or empty (the same reading as `run.sh`'s `visual_lane_doc_field`).
doc_lane_account() {
  local line
  [ -f "$DOC_LANE_RECORD" ] || return 0
  case "$(head -n 1 "$DOC_LANE_RECORD" 2>/dev/null || true)" in '<!-- cc-visual-lane-doc v1;'*) ;; *) return 0 ;; esac
  line=$(grep -E '^\*\*계정\*\*: ' "$DOC_LANE_RECORD" 2>/dev/null | tail -n 1 || true)
  trim "${line#\*\*계정\*\*: }"
}

# The `**계정**` of the account record when its head is `cc-visual-account v1`
# with this document's `owner-doc` and its `**이동**` lines parse (none, or
# exactly one `**이동**: 대기 · 이전 <address>`); nothing otherwise (absent,
# wrong head, another document's, empty account line, a broken move line).
acct_record_account() {
  local head owner line n
  [ -f "$ACCT_RECORD" ] || return 0
  head=$(head -n 1 "$ACCT_RECORD" 2>/dev/null || true)
  case "$head" in '<!-- cc-visual-account v1;'*) ;; *) return 0 ;; esac
  owner=$(printf '%s' "$head" | sed -nE 's/^.*owner-doc=([^;]*)-->.*$/\1/p')
  owner=$(trim "$owner")
  [ -n "$owner" ] && [ "$owner" = "$DOC_KEY" ] || return 0
  n=$(grep -cE '^\*\*이동\*\*:' "$ACCT_RECORD" 2>/dev/null || true)
  case "$n" in ''|0) ;; 1)
    grep -qE '^\*\*이동\*\*: 대기 · 이전 [^[:space:]]+[[:space:]]*$' "$ACCT_RECORD" 2>/dev/null || return 0 ;;
    *) return 0 ;;
  esac
  line=$(grep -E '^\*\*계정\*\*: ' "$ACCT_RECORD" 2>/dev/null | tail -n 1 || true)
  trim "${line#\*\*계정\*\*: }"
}

# The earlier address of the account record's `**이동**: 대기 · 이전 <address>`
# line, or nothing when the record does not parse (acct_record_account) or has
# no move line. The gate reads the same through `expect --move`.
acct_record_move_from() {
  local line
  [ -n "$(acct_record_account)" ] || return 0
  line=$(grep -E '^\*\*이동\*\*: 대기 · 이전 ' "$ACCT_RECORD" 2>/dev/null | tail -n 1 || true)
  [ -n "$line" ] || return 0
  trim "${line#\*\*이동\*\*: 대기 · 이전 }"
}

# 0 when this document's sidecar (same `owner-doc`) pins an `**아티팩트**`
# value other than `(미발행)`: some account's canvas already exists.
doc_published() {
  local owner
  [ -f "$SIDECAR" ] || return 1
  owner=$(sed -n '1,2p' "$SIDECAR" | { grep -E '^<!-- cc-visual v1;' || true; } | sed -n '1p' \
    | sed -nE 's/^.*owner-doc=([^;]*);.*$/\1/p')
  owner=$(trim "$owner")
  [ "$owner" = "$DOC_KEY" ] || return 1
  local vals
  vals=$(grep -E '^\*\*아티팩트\*\*: ' "$SIDECAR" 2>/dev/null \
    | sed -E 's/^\*\*아티팩트\*\*: //' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
    | grep -vE '^(\(미발행\))?$' || true)
  [ -n "$vals" ]
}

# --- allow list ---------------------------------------------------------------
# Every `allow` value and the last `account` value of claude-design, in file
# order. A value is one word with its surrounding blanks trimmed; an empty value
# or one holding a blank or a comma is left out, and of addresses that differ
# only in case the first spelling stays. Prints one address per line.
allowed_list() {
  [ -f "$ACCOUNT_FILE" ] || return 0
  local last_acct line n=0 key val seen=' ' lv
  last_acct=$(grep -nE '^[[:space:]]*account[[:space:]]*=' "$ACCOUNT_FILE" | tail -n 1 | cut -d: -f1 || true)
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in *=*) ;; *) continue ;; esac
    key=$(trim "${line%%=*}")
    case "$key" in
      allow) ;;
      account) [ "$n" = "${last_acct:-0}" ] || continue ;;
      *) continue ;;
    esac
    val=$(trim "${line#*=}")
    [ -n "$val" ] || continue
    case "$val" in *[[:space:],]*) continue ;; esac
    lv=$(lower "$val")
    case "$seen" in *" $lv "*) continue ;; esac
    seen="$seen$lv "
    printf '%s\n' "$val"
  done < "$ACCOUNT_FILE"
}

in_allowed() {
  local want a
  want=$(lower "$1")
  [ -n "$want" ] || return 1
  while IFS= read -r a; do
    [ -n "$a" ] || continue
    [ "$(lower "$a")" = "$want" ] && return 0
  done <<EOF
$(allowed_list)
EOF
  return 1
}

# --- expected account ---------------------------------------------------------
# doc_expected — the one rule (rows 1-5 in the head comment). Needs doc_locate
# first. Sets EXP_KIND (기록 허용 미지정 미설정 손상), EXP_ACCOUNT (기록),
# EXP_SRC (런이관 문서기록 문서이관, 기록 and 손상) and EXP_PATH (the record
# that decided, the sidecar for 미지정, the host file for 허용 and 미설정).
EXP_KIND=''
EXP_ACCOUNT=''
EXP_SRC=''
EXP_PATH=''

doc_expected() {
  local acct lane_acct
  EXP_KIND='' EXP_ACCOUNT='' EXP_SRC='' EXP_PATH=''
  run_record_read
  case "$rec_state" in
    정상) EXP_KIND=기록; EXP_ACCOUNT=$rec_account; EXP_SRC=런이관; EXP_PATH=$RUN_LANE_RECORD; return 0 ;;
    손상) EXP_KIND=손상; EXP_SRC=런이관; EXP_PATH=$RUN_LANE_RECORD; return 0 ;;
  esac
  lane_acct=$(doc_lane_account)
  if [ -e "$ACCT_RECORD" ]; then
    acct=$(acct_record_account)
    EXP_SRC=문서기록
    EXP_PATH=$ACCT_RECORD
    if [ -z "$acct" ] || { [ -n "$lane_acct" ] && [ "$(lower "$lane_acct")" != "$(lower "$acct")" ]; }; then
      EXP_KIND=손상
    else
      EXP_KIND=기록
      EXP_ACCOUNT=$acct
    fi
    return 0
  fi
  if [ -n "$lane_acct" ]; then
    EXP_KIND=기록; EXP_ACCOUNT=$lane_acct; EXP_SRC=문서이관; EXP_PATH=$DOC_LANE_RECORD
    return 0
  fi
  if doc_published; then
    EXP_KIND=미지정; EXP_PATH=$SIDECAR
    return 0
  fi
  EXP_PATH=$ACCOUNT_FILE
  if [ -n "$(allowed_list)" ]; then EXP_KIND=허용; else EXP_KIND=미설정; fi
}

src_label() {
  case "$1" in
    런이관) printf '%s' '런 이관 기록' ;;
    문서기록) printf '%s' '문서 계정 기록' ;;
    문서이관) printf '%s' '문서 이관 기록' ;;
  esac
}

# The `email` of `command claude auth status --json` in this process's own
# config directory — or in <config dir> when one is given — or nothing when
# the CLI fails or prints no email.
read_login() {
  local out rc=0 body
  if [ -n "${1:-}" ]; then
    out=$(CLAUDE_CONFIG_DIR="$1" command claude auth status --json 2>/dev/null) || rc=$?
  else
    out=$(command claude auth status --json 2>/dev/null) || rc=$?
  fi
  [ "$rc" = 0 ] || return 0
  body=$(printf '%s' "$out" | tr -d '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  case "$body" in
    '{'*'}')
      printf '%s' "$body" \
        | grep -oE '"email"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 \
        | sed -E 's/^"email"[[:space:]]*:[[:space:]]*"([^"]*)"$/\1/' || true
      ;;
  esac
}

log_line() {
  mkdir -p "$STATE_DIR"
  printf '%s %s 판독=%s 기대=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$3" >> "$ACCOUNT_LOG"
}

# --- expect -------------------------------------------------------------------
cmd_expect() {
  doc_locate "$1" || exit 2
  if [ "${2:-}" = --move ]; then
    local acct from
    if [ ! -e "$ACCT_RECORD" ]; then printf '없음\n'; return 0; fi
    acct=$(acct_record_account)
    if [ -z "$acct" ]; then printf '손상 %s\n' "$ACCT_RECORD"; return 0; fi
    from=$(acct_record_move_from)
    if [ -n "$from" ]; then printf '대기 %s %s\n' "$acct" "$from"; else printf '없음\n'; fi
    return 0
  fi
  doc_expected
  case "$EXP_KIND" in
    기록) printf '기록 %s %s\n' "$EXP_ACCOUNT" "$EXP_SRC" ;;
    허용) printf '허용 %s\n' "$(allowed_list | tr '\n' ' ' | sed -e 's/[[:space:]]*$//')" ;;
    미지정) printf '미지정 %s\n' "$EXP_PATH" ;;
    미설정) printf '미설정\n' ;;
    손상) printf '손상 %s\n' "$EXP_PATH" ;;
  esac
}

# --- allowed ------------------------------------------------------------------
cmd_allowed() {
  local list
  list=$(allowed_list)
  [ -n "$list" ] || exit 1
  printf '%s\n' "$list"
}

# --- account ------------------------------------------------------------------
# `이동 대기: 이전 <local part>` while the account record waits for a move. It
# stays until the move is closed, even after the gate has carried it into the
# run-local record.
move_wait_line() {
  local from
  from=$(acct_record_move_from)
  [ -z "$from" ] || echo "이동 대기: 이전 $(local_part "$from")"
}

# move_possible <login> — 0 when a 불일치 can be answered by moving the
# document to <login>: the document is published, its expected account comes
# from its account record, the full login is in the allow list, no other
# allowed address shares the login's local part (the unattended answer carries
# the local part alone, so it must name one address), and the cc-lane inventory
# is absent or names a lane logged in as the login. The fifth is `move`'s own
# lane rule, read the same way, so a move offered here is not refused there.
move_possible() {
  local login=$1 lp a
  [ "$EXP_KIND" = 기록 ] && [ "$EXP_SRC" = 문서기록 ] || return 1
  doc_published || return 1
  [ -n "$login" ] && in_allowed "$login" || return 1
  lp=$(lower "$(local_part "$login")")
  while IFS= read -r a; do
    [ -n "$a" ] || continue
    [ "$(lower "$a")" != "$(lower "$login")" ] || continue
    [ "$(lower "$(local_part "$a")")" != "$lp" ] || return 1
  done <<EOF
$(allowed_list)
EOF
  lane_inventory_read
  case "$LANE_INV_STATE" in
    없음) return 0 ;;
    읽음) [ -n "$(lane_for_login "$login")" ] ;;
    *) return 1 ;;
  esac
}

cmd_account() {
  refuse_in_run_unless_publish account
  local doc=$1 read_email verdict lr le shown
  doc_locate "$doc" || exit 2
  doc_expected

  if [ "$EXP_KIND" = 손상 ]; then
    log_line 판독실패 - -
    echo "계정 판정: 판독실패 (판독 -, 기대 -)"
    move_wait_line
    echo "기준: $(src_label "$EXP_SRC") ${EXP_PATH}"
    if [ "$EXP_SRC" = 런이관 ]; then
      echo "멈춤 — 이관 기록 ${EXP_PATH} 을 읽지 못했다 (머리가 cc-visual-lane v1 이 아니거나 **레인**·**계정** 줄이 없거나 비었다)"
      echo "로그: ${ACCOUNT_LOG}"
      echo "고칠 길: 게이트가 쓴 이관 기록을 확인하고 같은 국면을 다시 실행한다"
    else
      echo "멈춤 — 계정 기록 ${EXP_PATH} 을 읽지 못했다 (머리가 cc-visual-account v1 이 아니거나 owner-doc 이 이 문서가 아니거나 **계정** 줄이 비었거나, 문서 이관 기록 ${DOC_LANE_RECORD} 의 계정과 다르다)"
      echo "로그: ${ACCOUNT_LOG}"
      echo "고칠 길: 문서 이관 기록이 있으면 그 계정으로 'visual-config.sh assign ${doc} <주소> --replace' 해 맞춘 뒤 다시 실행한다"
    fi
    exit 1
  fi

  read_email=$(read_login)
  lr=$(local_part "$read_email")
  le=-
  shown=-
  case "$EXP_KIND" in
    기록)
      le=$(local_part "$EXP_ACCOUNT"); shown=$le
      if [ -z "$read_email" ]; then verdict=판독실패
      elif [ "$(lower "$read_email")" = "$(lower "$EXP_ACCOUNT")" ]; then verdict=일치
      else verdict=불일치
      fi
      ;;
    허용)
      shown='허용 목록'; le=허용목록
      if [ -z "$read_email" ]; then verdict=판독실패
      elif in_allowed "$read_email"; then verdict=일치
      else verdict=불일치
      fi
      ;;
    미지정) verdict=미지정 ;;
    *) verdict=미설정 ;;
  esac

  log_line "$verdict" "$lr" "$le"
  echo "계정 판정: ${verdict} (판독 ${lr}, 기대 ${shown})"
  move_wait_line
  if [ "$verdict" = 불일치 ]; then
    if move_possible "$read_email"; then echo "이동 가능: 예"; else echo "이동 가능: 아니오"; fi
  fi
  case "$EXP_KIND" in
    기록) echo "기준: $(src_label "$EXP_SRC") ${EXP_PATH}" ;;
    허용|미설정) echo "기준: 허용 목록 ${EXP_PATH}" ;;
  esac
  [ "$verdict" != 일치 ] || return 0
  case "$verdict" in
    미설정)
      echo "멈춤 — ${ACCOUNT_FILE} 에 'allow = <주소>' 나 'account = <주소>' 줄이 없다"
      echo "로그: ${ACCOUNT_LOG}"
      echo "고칠 길: 호스트 파일에 'allow = <주소>' 줄을 더한 뒤 같은 국면을 다시 실행한다"
      ;;
    미지정)
      echo "멈춤 — 발행됐지만 계정 기록이 없다 — 'visual-config.sh assign ${doc} <주소>' 로 지정한 뒤 다시 실행한다. 그 주소가 허용 목록에 없으면 호스트 파일에 'allow' 줄을 먼저 더한다(런 안이면 런 밖의 사람이) (사이드카 ${EXP_PATH})"
      echo "로그: ${ACCOUNT_LOG}"
      echo "고칠 길: 런 밖에서 'visual-config.sh assign ${doc} <주소>' 로 이 문서의 계정을 지정한다"
      ;;
    판독실패)
      echo "멈춤 — 'command claude auth status --json' 에서 email 을 읽지 못했다"
      echo "로그: ${ACCOUNT_LOG}"
      echo "고칠 길: 이 설정 디렉터리에서 로그인한 뒤 같은 국면을 다시 실행한다"
      ;;
    불일치)
      if [ "$EXP_KIND" = 기록 ]; then
        echo "멈춤 — 이 문서는 ${le} 의 캔버스다 (기록 ${EXP_PATH}) — 그 계정으로 로그인해 다시 실행한다"
        echo "로그: ${ACCOUNT_LOG}"
        echo "고칠 길: ${le} 계정으로 로그인한 좌석에서 같은 국면을 다시 실행한다"
      else
        echo "멈춤 — 로그인 계정이 허용 목록에 없다 — 'allow' 줄을 더하거나 허용 계정으로 로그인한다 (호스트 파일 ${ACCOUNT_FILE})"
        echo "로그: ${ACCOUNT_LOG}"
        echo "고칠 길: 허용 목록의 계정으로 로그인한 좌석에서 같은 국면을 다시 실행한다"
      fi
      ;;
  esac
  exit 1
}

# --- account record writing ---------------------------------------------------
acct_record_head() {
  printf '<!-- cc-visual-account v1; writer=visual-config.sh|gate; reader=visual-config.sh,gate.sh,visual,visual-publish-unattended; owner-doc=%s -->\n' "$DOC_KEY"
}

# acct_record_tmp <address> <source> — a temporary file beside the record
# holding the whole record; prints its path.
acct_record_tmp() {
  local dir t
  dir=$(dirname "$ACCT_RECORD")
  mkdir -p "$dir"
  t=$(mktemp "$dir/.visual-account.XXXXXX")
  {
    acct_record_head
    printf '**계정**: %s\n' "$1"
    printf '**출처**: %s\n' "$2"
  } > "$t"
  chmod 644 "$t"
  printf '%s\n' "$t"
}

# --- record -------------------------------------------------------------------
cmd_record() {
  refuse_in_run_unless_publish record
  local doc=$1 read_email lr t winner
  doc_locate "$doc" || exit 2
  doc_expected

  if [ "$EXP_KIND" = 기록 ] && [ "$EXP_SRC" = 런이관 ]; then
    echo "계정 기록: 쓰지 않음 — 런 이관 기록 ${EXP_PATH} 이 이 런의 기대 계정이다 (계정 기록은 게이트가 이관 스테이지를 닫을 때 쓴다)"
    return 0
  fi
  case "$EXP_KIND" in
    미지정|미설정|손상)
      echo "계정 기록: 쓰지 않음 — 판정 ${EXP_KIND} (${EXP_PATH}) — 이미 발행된 문서의 계정은 'visual-config.sh assign' 만 정한다" >&2
      exit 1
      ;;
  esac

  read_email=$(read_login)
  lr=$(local_part "$read_email")
  if [ -z "$read_email" ]; then
    log_line 기록 - -
    echo "계정 기록: 쓰지 않음 — 'command claude auth status --json' 에서 email 을 읽지 못했다" >&2
    exit 1
  fi

  if [ "$EXP_KIND" = 기록 ]; then
    log_line 기록 "$lr" "$(local_part "$EXP_ACCOUNT")"
    if [ "$(lower "$read_email")" = "$(lower "$EXP_ACCOUNT")" ]; then
      echo "계정 기록: 이미 있음 — $(src_label "$EXP_SRC") ${EXP_PATH} 이 로그인 계정 ${lr} 와 같다"
      return 0
    fi
    echo "계정 기록: 쓰지 않음 — 로그인 계정 ${lr} 가 $(src_label "$EXP_SRC") ${EXP_PATH} 의 계정 $(local_part "$EXP_ACCOUNT") 가 아니다" >&2
    exit 1
  fi

  # 허용: a new document.
  log_line 기록 "$lr" 허용목록
  if ! in_allowed "$read_email"; then
    echo "계정 기록: 쓰지 않음 — 로그인 계정 ${lr} 가 허용 목록에 없다 (호스트 파일 ${ACCOUNT_FILE})" >&2
    exit 1
  fi
  t=$(acct_record_tmp "$read_email" "발행 · $(date -u +%Y-%m-%dT%H:%M:%SZ)")
  if ln "$t" "$ACCT_RECORD" 2>/dev/null; then
    rm -f "$t"
    echo "계정 기록: 썼다 — ${ACCT_RECORD} (${lr})"
    return 0
  fi
  rm -f "$t"
  winner=$(acct_record_account)
  if [ -n "$winner" ] && [ "$(lower "$winner")" = "$(lower "$read_email")" ]; then
    echo "계정 기록: 이미 있음 — ${ACCT_RECORD} 이 로그인 계정 ${lr} 와 같다"
    return 0
  fi
  echo "계정 기록: 쓰지 않음 — ${ACCT_RECORD} 이 먼저 쓰였고 로그인 계정 ${lr} 와 다르다" >&2
  exit 1
}

# --- assign -------------------------------------------------------------------
cmd_assign() {
  refuse_in_run assign
  local doc=$1 addr replace=$3 cur='' lane_acct t move_hint=''
  addr=$(trim "$2")
  doc_locate "$doc" || exit 2
  case "$addr" in ''|*[[:space:],]*)
    echo "지정하지 않았다 — 주소 '${addr}' 가 한 낱말이 아니다" >&2; exit 1 ;;
  esac
  if ! in_allowed "$addr"; then
    echo "지정하지 않았다 — '${addr}' 는 허용 목록에 없다 (호스트 파일 ${ACCOUNT_FILE} 에 'allow = <주소>' 줄을 먼저 더한다)" >&2
    exit 1
  fi
  # Changing the account of a published document that has an account record
  # is what `move` is for; every answer below then says so.
  if [ -e "$ACCT_RECORD" ]; then
    cur=$(acct_record_account)
    if [ -n "$cur" ] && [ "$(lower "$cur")" != "$(lower "$addr")" ] && doc_published; then
      move_hint="발행된 문서의 계정을 옮겨 캔버스를 새 계정으로 다시 발행하려면 'visual-config.sh move ${doc} ${addr}' 를 쓴다"
    fi
  fi
  lane_acct=$(doc_lane_account)
  if [ -n "$lane_acct" ] && [ "$(lower "$lane_acct")" != "$(lower "$addr")" ]; then
    echo "지정하지 않았다 — 문서 이관 기록 ${DOC_LANE_RECORD} 의 계정 $(local_part "$lane_acct") 와 다르다 (--replace 로도 덮지 않는다 — 그 이관 기록을 사람이 지운 뒤 지정한다)" >&2
    [ -z "$move_hint" ] || echo "$move_hint" >&2
    exit 1
  fi
  if [ -e "$ACCT_RECORD" ]; then
    if [ -n "$cur" ] && [ "$(lower "$cur")" = "$(lower "$addr")" ]; then
      echo "지정할 것 없음 — ${ACCT_RECORD} 이 이미 $(local_part "$cur") 이다"
      return 0
    fi
    if [ "$replace" != --replace ]; then
      [ -z "$move_hint" ] || echo "$move_hint" >&2
      if [ -n "$cur" ]; then
        echo "지정하지 않았다 — ${ACCT_RECORD} 이 이미 $(local_part "$cur") 이다 (바꾸려면 --replace)" >&2
      else
        echo "지정하지 않았다 — ${ACCT_RECORD} 을 읽지 못했다 (덮으려면 --replace)" >&2
      fi
      exit 1
    fi
  fi
  t=$(acct_record_tmp "$addr" "지정 · $(date -u +%Y-%m-%dT%H:%M:%SZ)")
  mv "$t" "$ACCT_RECORD"
  echo "지정했다 — ${ACCT_RECORD} ($(local_part "$addr"))"
  [ -z "$move_hint" ] || echo "$move_hint"
}

# --- move / moved -------------------------------------------------------------
# The lane inventory every routed run reads, `cc-lane-accounts v1`.
LANE_INVENTORY="${XDG_CONFIG_HOME:-$HOME/.config}/cc-lane/accounts.json"

# lane_inventory_read — sets LANE_INV_STATE to `없음` (no inventory file),
# `판독불가` (a file jq cannot read as `cc-lane-accounts v1`, no jq, or an
# absence that cannot be told) or `읽음`, and LANE_INV_WHY to the reason of
# `판독불가`. `move` and `move_possible` read the inventory through it, so the
# two take one rule.
#
# `없음` is a POSITIVE absence only, the rule the driver applies to the same
# file: a config root that is not absolute, a dangling link at the file or an
# ancestor, and an ancestor directory that cannot be searched all make `[ -e ]`
# false while an inventory may well be there, so each is `판독불가`, never
# `없음` — a broken inventory read as none would let `move` pin no lane.
LANE_INV_STATE=''
LANE_INV_WHY=''
lane_inventory_read() {
  local root d
  LANE_INV_WHY=''
  LANE_INV_STATE=판독불가
  if [ -n "${XDG_CONFIG_HOME:-}" ]; then root=$XDG_CONFIG_HOME; else root=${HOME:-}; fi
  case "$root" in
    /*) ;;
    *) LANE_INV_WHY="설정 루트가 절대 경로가 아니다 (「${root}」)"; return 0 ;;
  esac
  if [ ! -e "$LANE_INVENTORY" ]; then
    if [ -L "$LANE_INVENTORY" ]; then
      LANE_INV_WHY='끊어진 링크다'
      return 0
    fi
    d=$LANE_INVENTORY
    while :; do
      d=${d%/*}
      [ -n "$d" ] || d=/
      if [ -L "$d" ] && [ ! -e "$d" ]; then
        LANE_INV_WHY="상위 경로 ${d} 가 끊어진 링크다"
        return 0
      fi
      if [ -e "$d" ]; then
        if [ -d "$d" ] && [ ! -x "$d" ]; then
          LANE_INV_WHY="상위 디렉터리 ${d} 에 들어갈 수 없다"
          return 0
        fi
        break
      fi
      [ "$d" != / ] || break
    done
    LANE_INV_STATE=없음
    return 0
  fi
  if ! command -v jq >/dev/null 2>&1; then
    LANE_INV_WHY='jq 가 없다'
    return 0
  fi
  if ! jq -e '(type == "object") and (.schema == "cc-lane-accounts v1") and ((.accounts | type) == "array")' \
       "$LANE_INVENTORY" >/dev/null 2>&1; then
    LANE_INV_WHY='cc-lane-accounts v1 로 읽히지 않는다'
    return 0
  fi
  LANE_INV_STATE=읽음
}

# lane_for_login <address> — the id of the first inventory lane (in id order)
# whose config directory `claude auth status --json` reports as <address>,
# compared case-insensitively. Nothing when there is no inventory, it does not
# parse as `cc-lane-accounts v1`, jq is missing, or no lane is logged in so.
lane_for_login() {
  local want rows id cfg email
  want=$(lower "$1")
  [ -f "$LANE_INVENTORY" ] && command -v jq >/dev/null 2>&1 || return 0
  rows=$(jq -r 'if (type == "object") and (.schema == "cc-lane-accounts v1") and ((.accounts | type) == "array")
                then [.accounts[] | select((.id | type) == "string" and (.config_dir | type) == "string")
                      | select((.id | test("^[A-Za-z0-9._-]+$")) and (.config_dir | startswith("/"))
                               and (.config_dir | test("[[:cntrl:]]") | not))]
                     | sort_by(.id) | .[] | "\(.id)\t\(.config_dir)"
                else empty end' "$LANE_INVENTORY" 2>/dev/null) || return 0
  while IFS="$(printf '\t')" read -r id cfg; do
    [ -n "$id" ] && [ -n "$cfg" ] || continue
    email=$(read_login "$cfg")
    if [ -n "$email" ] && [ "$(lower "$email")" = "$want" ]; then
      printf '%s' "$id"
      return 0
    fi
  done <<EOF
$rows
EOF
}

now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# The document-level migration record with <lane> and <address>, through a
# temporary file beside it and a rename.
doc_lane_write() {
  local dir t
  dir=$(dirname "$DOC_LANE_RECORD")
  mkdir -p "$dir"
  t=$(mktemp "$dir/.visual-lane.XXXXXX")
  {
    printf '%s\n' '<!-- cc-visual-lane-doc v1; writer=gate|visual-config.sh; reader=run.sh,gate.sh,visual,visual-publish-unattended -->'
    printf '**레인**: %s\n**계정**: %s\n**출처**: 이동 · %s\n' "$1" "$2" "$(now_iso)"
  } > "$t"
  chmod 644 "$t"
  mv -f "$t" "$DOC_LANE_RECORD"
}

move_refuse() {
  echo "옮기지 않았다 — $1" >&2
  exit 1
}

cmd_move() {
  refuse_in_run move
  local doc=$1 arg=$2 addr from lane_id lane_acct sum0 t only_pin=0
  doc_locate "$doc" || exit 2
  if [ "$arg" = --login ]; then
    addr=$(read_login)
    [ -n "$addr" ] || move_refuse "'command claude auth status --json' 에서 이 좌석의 email 을 읽지 못했다 — 로그인한 뒤 다시 실행한다"
  else
    addr=$(trim "$arg")
  fi
  case "$addr" in ''|*[[:space:],]*) move_refuse "주소 '${addr}' 가 한 낱말이 아니다" ;; esac
  doc_expected
  case "$EXP_KIND" in
    손상)
      move_refuse "계정 기록 ${EXP_PATH} 을 읽지 못했다 (머리가 cc-visual-account v1 이 아니거나 owner-doc 이 이 문서가 아니거나 **계정** 줄이 비었거나 **이동** 줄이 꼴에 맞지 않거나, 문서 이관 기록 ${DOC_LANE_RECORD} 의 계정과 다르다) — 'visual-config.sh assign ${doc} <주소> --replace' 로 맞춘 뒤 다시 실행한다" ;;
    미지정|허용|미설정)
      move_refuse "이 문서는 계정 기록이 없다 (판정 ${EXP_KIND}) — 계정은 'visual-config.sh assign ${doc} <주소>' 로 정한다" ;;
  esac
  if ! doc_published; then
    move_refuse "발행되지 않은 문서다 (사이드카 ${SIDECAR}) — 발행 전 문서의 계정은 'visual-config.sh assign ${doc} <주소>' 로 정한다"
  fi
  case "$EXP_SRC" in
    문서기록) ;;
    문서이관)
      move_refuse "이 문서의 계정은 문서 이관 기록 ${DOC_LANE_RECORD} 에서 왔고 계정 기록이 없다 — 먼저 'visual-config.sh assign ${doc} ${EXP_ACCOUNT}' 로 계정 기록을 만든 뒤 move 를 다시 실행한다" ;;
    *)
      move_refuse "기대 계정이 문서 계정 기록에서 오지 않았다 ($(src_label "$EXP_SRC") ${EXP_PATH})" ;;
  esac
  in_allowed "$addr" || move_refuse "'$(local_part "$addr")' 는 허용 목록에 없다 (호스트 파일 ${ACCOUNT_FILE} 에 'allow = <주소>' 줄을 먼저 더한다)"
  sum0=$(sha256_of "$ACCT_RECORD")
  from=$(acct_record_move_from)
  if [ "$(lower "$addr")" = "$(lower "$EXP_ACCOUNT")" ]; then
    [ -n "$from" ] || move_refuse "이 문서의 계정이 이미 $(local_part "$EXP_ACCOUNT") 이다 (기록 ${ACCT_RECORD})"
    only_pin=1
  fi

  # (1) a lane logged in as the address, before anything is written. A host
  # with no inventory file has no routed run to read a pin, so it goes on with
  # no lane; an inventory that does not read is refused, never taken as none.
  lane_id=''
  lane_inventory_read
  case "$LANE_INV_STATE" in
    없음) ;;
    판독불가)
      echo "옮기지 않았다 — 레인 목록 ${LANE_INVENTORY} 을 읽지 못했다 (${LANE_INV_WHY})" >&2
      echo "고칠 길: 레인 목록을 고치고 레인 하나를 그 계정으로 로그인한 뒤 같은 'visual-config.sh move ${doc} ${arg}' 를 다시 실행한다" >&2
      exit 1 ;;
    *)
      lane_id=$(lane_for_login "$addr")
      if [ -z "$lane_id" ]; then
        echo "옮기지 않았다 — $(local_part "$addr") 로 로그인된 레인이 없다 (레인 목록 ${LANE_INVENTORY})" >&2
        echo "고칠 길: 레인 하나를 그 계정으로 로그인한 뒤 같은 'visual-config.sh move ${doc} ${arg}' 를 다시 실행한다" >&2
        exit 1
      fi ;;
  esac
  if [ "$only_pin" = 1 ] && [ -z "$lane_id" ]; then
    echo "옮길 것이 없다 — 이미 기록된 이동 ($(local_part "$from") → $(local_part "$addr")) 이 있고, 레인 목록 ${LANE_INVENTORY} 이 없는 호스트라 고정할 레인이 없다"
    exit 0
  fi

  # (2) a document-level migration record naming another account goes.
  lane_acct=$(doc_lane_account)
  if [ -n "$lane_acct" ] && [ "$(lower "$lane_acct")" != "$(lower "$addr")" ]; then
    rm -f "$DOC_LANE_RECORD"
  fi

  # (3) the account record, read again right before the write.
  if [ "$only_pin" = 0 ]; then
    [ -n "$from" ] || from=$EXP_ACCOUNT
    t=$(acct_record_tmp "$addr" "이동 · $(now_iso)")
    printf '**이동**: 대기 · 이전 %s\n' "$from" >> "$t"
    if [ "$(sha256_of "$ACCT_RECORD")" != "$sum0" ]; then
      rm -f "$t"
      move_refuse "계정 기록 ${ACCT_RECORD} 이 읽은 뒤 바뀌었다 (다른 작성자가 썼다) — 같은 명령을 다시 실행한다"
    fi
    mv "$t" "$ACCT_RECORD"
  fi

  # (4) the lane pin, when a lane was found.
  [ -z "$lane_id" ] || doc_lane_write "$lane_id" "$addr"

  if [ "$only_pin" = 1 ]; then
    echo "옮겼다 — 이미 기록된 이동 ($(local_part "$from") → $(local_part "$addr")) 의 레인 고정만 썼다 (레인 ${lane_id})"
  elif [ -n "$lane_id" ]; then
    echo "옮겼다 — ${ACCT_RECORD} ($(local_part "$from") → $(local_part "$addr"), 레인 ${lane_id})"
  else
    echo "옮겼다 — ${ACCT_RECORD} ($(local_part "$from") → $(local_part "$addr"), 레인 고정 없음 — 레인 목록 ${LANE_INVENTORY} 이 없는 호스트)"
  fi
  echo "다음 할 일:"
  echo "- $(local_part "$addr") 계정으로 로그인한 좌석에서 /cc-cmds:visual 을 다시 열면 캔버스를 새 계정으로 다시 발행한다"
  echo "- 무인 런이 발행-실패 로 멈춰 있으면 '다시 발행' 으로 답한다"
  echo "- 무인 런이 좌석 계정 불일치로 park 돼 있으면 그 스테이지를 다시 파견한다"
}

cmd_moved() {
  refuse_in_run moved
  local doc=$1 acct from sum0 t prog dir line id m mt
  doc_locate "$doc" || exit 2
  if [ ! -e "$ACCT_RECORD" ]; then
    echo "마감할 이동 없음 — 계정 기록 ${ACCT_RECORD} 이 없다"
    return 0
  fi
  acct=$(acct_record_account)
  if [ -z "$acct" ]; then
    echo "마감하지 않았다 — 계정 기록 ${ACCT_RECORD} 을 읽지 못했다" >&2
    exit 1
  fi
  sum0=$(sha256_of "$ACCT_RECORD")
  from=$(acct_record_move_from)
  if [ -z "$from" ]; then
    echo "마감할 이동 없음 — 계정 기록 ${ACCT_RECORD} 에 **이동** 줄이 없다"
    return 0
  fi
  dir="$DOC_BASE/docs/visual-move"
  prog="$dir/${DOC_SLUG}.md"
  # The `코멘트 못 읽음` and `코멘트 보낸 것 없음` tails outlive the progress
  # file: one marker per screen beside the comment copies, holding the progress
  # line, whose value tells the two apart. `코멘트 없음` means every thread was
  # read, so it leaves no marker.
  if [ -f "$prog" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in '- '*'· 코멘트 못 읽음'*|'- '*'· 코멘트 보낸 것 없음'*) ;; *) continue ;; esac
      id=${line#- }
      id=${id%% · *}
      case "$id" in ''|system|*/*|*[[:space:]]*) continue ;; esac
      m="$dir/${DOC_SLUG}.못읽음.${id}.txt"
      mt=$(mktemp "$dir/.visual-move.XXXXXX")
      printf '%s\n' "$line" > "$mt"
      chmod 644 "$mt"
      mv -f "$mt" "$m"
    done < "$prog"
  fi
  t=$(acct_record_tmp "$acct" "이동 · $(now_iso)")
  if [ "$(sha256_of "$ACCT_RECORD")" != "$sum0" ]; then
    rm -f "$t"
    echo "마감하지 않았다 — 계정 기록 ${ACCT_RECORD} 이 읽은 뒤 바뀌었다 (다른 작성자가 썼다) — 같은 명령을 다시 실행한다" >&2
    exit 1
  fi
  rm -f "$prog"
  mv "$t" "$ACCT_RECORD"
  echo "마감했다 — ${ACCT_RECORD} ($(local_part "$from") → $(local_part "$acct")), 진행 파일을 지웠다 (코멘트 사본과, 못 읽었거나 보낸 것이 없던 화면의 표지는 남는다)"
}

# --- canvas -------------------------------------------------------------------
# The repository's design system file and the account canvas lines in it
# (head comment, `canvas`). Every output names a URL, never an address.
CANVAS_RE='^\*\*계정 캔버스\*\*: ([^[:space:]]+) · ([^[:space:]]+) · tokens\.css sha256 ([0-9a-f]{64})$'
CANVAS_ANY_RE='^[[:space:]]*(-[[:space:]]+)?\*\*계정 캔버스\*\*:'

canvas_fail() {
  echo "캔버스 판독 실패 — $1"
  exit 1
}

# system_owner_ok <system.md> — 0 when line 2 is a `cc-visual-system v1` head
# whose `owner-repo=` resolves to the same physical path as the document's
# base (the absence rule of the shared sidecar contract: a missing, empty or
# unresolvable value is another repository's file).
system_owner_ok() {
  local head val phys basep
  head=$(sed -n 2p "$1")
  case "$head" in '<!-- cc-visual-system v1;'*) ;; *) return 1 ;; esac
  case "$head" in *owner-repo=*) ;; *) return 1 ;; esac
  val=${head#*owner-repo=}
  val=${val%%;*}
  val=${val%-->}
  val=$(trim "$val")
  [ -n "$val" ] || return 1
  phys=$(cd "$val" 2>/dev/null && pwd -P) || return 1
  basep=$(cd "$DOC_BASE" 2>/dev/null && pwd -P) || return 1
  [ "$phys" = "$basep" ]
}

# canvas_lines <system.md> — print `<lineno>\t<address>\t<URL>\t<sha256>` for
# every account canvas line, or print the reason and return 1 when one is
# outside the form or two share an account (case-insensitively) or a URL.
canvas_lines() {
  local f=$1 rows n line body addr url sha la seen_a=' ' seen_u=' ' out=''
  rows=$(LC_ALL=C grep -nE "$CANVAS_ANY_RE" "$f" || true)
  [ -n "$rows" ] || return 0
  while IFS= read -r line; do
    n=${line%%:*}
    body=${line#*:}
    printf '%s\n' "$body" | LC_ALL=C grep -qE "$CANVAS_RE" \
      || { echo "계정 캔버스 줄이 꼴 밖이다 (${n}행)"; return 1; }
    addr=$(printf '%s\n' "$body" | LC_ALL=C sed -E "s/${CANVAS_RE}/\\1/")
    url=$(printf '%s\n' "$body" | LC_ALL=C sed -E "s/${CANVAS_RE}/\\2/")
    sha=$(printf '%s\n' "$body" | LC_ALL=C sed -E "s/${CANVAS_RE}/\\3/")
    la=$(lower "$addr")
    case "$seen_a" in *" $la "*) echo "한 계정의 계정 캔버스 줄이 둘이다 (${n}행)"; return 1 ;; esac
    case "$seen_u" in *" $url "*) echo "한 URL 의 계정 캔버스 줄이 둘이다 (${n}행)"; return 1 ;; esac
    seen_a="${seen_a}${la} "
    seen_u="${seen_u}${url} "
    out="${out}${n}	${addr}	${url}	${sha}
"
  done <<EOF
$rows
EOF
  printf '%s' "$out"
}

# system_artifact <system.md> — the trimmed value of the first `**아티팩트**:`
# line, or nothing.
system_artifact() {
  local line
  line=$(grep -E '^\*\*아티팩트\*\*:' "$1" | head -n 1 || true)
  trim "${line#\*\*아티팩트\*\*:}"
}

cmd_canvas() {
  local doc=$1 pin=${2-} sys tf login lines mine_n='' mine_url='' mine_sha='' now='' art
  local n a u s other_n='' snap='' tmp='' tries=0 nl at where newline
  [ -z "$pin" ] || refuse_in_run_unless_publish canvas
  case "$pin" in *[[:space:]]*|*'·'*) usage ;; esac
  doc_locate "$doc" || exit 2
  sys="$DOC_BASE/docs/visual-system/system.md"
  tf="$DOC_BASE/docs/visual-system/tokens.css"
  [ -f "$sys" ] || canvas_fail "system.md 가 없다"
  login=$(read_login)
  [ -n "$login" ] || canvas_fail "'command claude auth status --json' 에서 email 을 읽지 못했다"

  if [ -z "$pin" ]; then
    system_owner_ok "$sys" || canvas_fail "system.md 의 owner-repo= 가 이 레포가 아니다"
    lines=$(canvas_lines "$sys") || canvas_fail "$lines"
    while IFS='	' read -r n a u s; do
      [ -n "$n" ] || continue
      if [ "$(lower "$a")" = "$(lower "$login")" ]; then mine_url=$u; mine_sha=$s; fi
    done <<EOF
$lines
EOF
    if [ -n "$mine_url" ]; then
      [ ! -f "$tf" ] || now=$(sha256_of "$tf")
      if [ -n "$now" ] && [ "$now" = "$mine_sha" ]; then
        echo "캔버스 ${mine_url} 일치"
      else
        echo "캔버스 ${mine_url} 뒤처짐"
      fi
      return 0
    fi
    art=$(system_artifact "$sys")
    if [ -n "$art" ] && [ "$art" != '(미발행)' ] \
      && ! printf '%s\n' "$lines" | awk -F '\t' -v u="$art" '$3 == u { f = 1 } END { exit !f }'; then
      if printf '%s\n' "$lines" | grep -q .; then
        echo "캔버스 없음 — 첫 캔버스 ${art} 뒤처짐"
      else
        echo "캔버스 없음 — 첫 캔버스 ${art}"
      fi
    else
      echo "캔버스 없음"
    fi
    return 0
  fi

  [ -f "$tf" ] || canvas_fail "tokens.css 가 없다"
  now=$(sha256_of "$tf")
  newline="**계정 캔버스**: ${login} · ${pin} · tokens.css sha256 ${now}"
  trap 'rm -f "${snap:-}" "${tmp:-}"' EXIT
  while :; do
    tries=$((tries + 1))
    [ "$tries" -le 5 ] || canvas_fail "system.md 가 쓰는 사이 계속 바뀌었다"
    snap=$(mktemp "$(dirname "$sys")/.system.XXXXXX")
    cp -p "$sys" "$snap"
    system_owner_ok "$snap" || canvas_fail "system.md 의 owner-repo= 가 이 레포가 아니다"
    lines=$(canvas_lines "$snap") || canvas_fail "$lines"
    mine_n='' mine_url='' mine_sha='' other_n=''
    while IFS='	' read -r n a u s; do
      [ -n "$n" ] || continue
      if [ "$(lower "$a")" = "$(lower "$login")" ]; then
        mine_n=$n; mine_url=$u; mine_sha=$s
      elif [ "$u" = "$pin" ]; then
        other_n=$n
      fi
    done <<EOF
$lines
EOF
    if [ -n "$mine_url" ] && [ "$mine_url" != "$pin" ]; then
      echo "캔버스 이미 있음 ${mine_url}"
      exit 1
    fi
    [ -z "$other_n" ] || canvas_fail "다른 계정의 계정 캔버스 줄이 ${pin} 을 적었다 (${other_n}행)"
    if [ -n "$mine_n" ] && [ "$mine_sha" = "$now" ]; then
      rm -f "$snap"
      echo "캔버스 ${pin} 일치"
      return 0
    fi
    nl=1
    [ -z "$(tail -c 1 "$snap")" ] || nl=0
    if [ -n "$mine_n" ]; then
      where=replace; at=$mine_n
    else
      at=$(printf '%s\n' "$lines" | awk -F '\t' 'NF { n = $1 } END { print n + 0 }')
      where=after
      if [ "$at" = 0 ]; then
        at=$(grep -nE '^\*\*tokens\.css sha256\*\*:' "$snap" | head -n 1 | cut -d: -f1 || true)
        if [ -z "$at" ]; then
          at=$(grep -nE '^\*\*금지 해제\*\*:' "$snap" | head -n 1 | cut -d: -f1 || true)
          where=before
          [ -n "$at" ] || { at=0; where=end; }
        fi
      fi
    fi
    tmp=$(mktemp "$(dirname "$sys")/.system.XXXXXX")
    cp -p "$snap" "$tmp"
    LC_ALL=C awk -v where="$where" -v at="$at" -v line="$newline" -v nl="$nl" '
      function out(s) { if (w > 0) printf "\n"; printf "%s", s; w++ }
      {
        if (where == "before" && NR == at) out(line)
        if (where == "replace" && NR == at) out(line); else out($0)
        if (where == "after" && NR == at) out(line)
      }
      END { if (where == "end") out(line); if (w > 0 && nl) printf "\n" }
    ' "$snap" > "$tmp"
    if cmp -s "$sys" "$snap"; then
      mv "$tmp" "$sys"
      rm -f "$snap"
      echo "캔버스 ${pin} 일치"
      return 0
    fi
    rm -f "$snap" "$tmp"
  done
}

# --- lane ---------------------------------------------------------------------
cmd_lane() {
  local line val=''
  run_record_read
  case "$rec_state" in
    정상)
      # `-` is a move the gate wrote with no lane: the record decides, and
      # there is no lane to pin.
      [ "$rec_lane" != - ] || exit 1
      printf '%s\n' "$rec_lane"; return 0 ;;
    손상) exit 1 ;;
  esac
  if [ -f "$ACCOUNT_FILE" ]; then
    line=$(grep -E '^[[:space:]]*lane[[:space:]]*=' "$ACCOUNT_FILE" | tail -n 1 || true)
    [ -z "$line" ] || val=$(trim "${line#*=}")
  fi
  [ -n "$val" ] || exit 1
  printf '%s\n' "$val"
}

# --- models -------------------------------------------------------------------
cmd_models() {
  local key val src line k v found
  for key in $MODEL_KEYS; do
    val=$(model_default "$key")
    src=기본값
    if [ -f "$MODELS_FILE" ]; then
      found=''
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        case "$line" in *=*) ;; *) continue ;; esac
        k=$(trim "${line%%=*}")
        v=$(trim "${line#*=}")
        [ "$k" = "$key" ] && found=$v
      done < "$MODELS_FILE"
      if [ -n "$found" ]; then
        if model_value_ok "$key" "$found"; then
          val=$found
          src='호스트 설정'
        else
          echo "보고: ${key} 의 값 '${found}' 는 어휘 밖이다 — 기본값 ${val} 을 쓴다" >&2
        fi
      fi
    fi
    printf '%s = %s | %s\n' "$key" "$val" "$src"
  done
  if [ -f "$MODELS_FILE" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in ''|'#'*) continue ;; esac
      case "$line" in
        *=*)
          k=$(trim "${line%%=*}")
          is_model_key "$k" || echo "보고: 모르는 키 '${k}' — 무시한다" >&2
          ;;
        *) echo "보고: 'key = value' 꼴이 아닌 줄 '$(trim "$line")' — 무시한다" >&2 ;;
      esac
    done < "$MODELS_FILE"
  fi
}

# --- bans ---------------------------------------------------------------------
cmd_bans() {
  if [ -f "$BANS_FILE" ]; then
    echo "# 출처: 호스트 파일"
    cat "$BANS_FILE"
  else
    [ -f "$SEED" ] || { echo "visual-config.sh bans: 플러그인 씨앗이 없다: $SEED" >&2; exit 2; }
    echo "# 호스트 파일 없음 — 씨앗 사용"
    cat "$SEED"
  fi
}

# --- seed ---------------------------------------------------------------------
cmd_seed() {
  refuse_in_run seed
  if [ -e "$BANS_FILE" ]; then
    echo "씨앗을 심지 않았다 — 호스트 파일이 이미 있다: ${BANS_FILE}"
    return 0
  fi
  [ -f "$SEED" ] || { echo "visual-config.sh seed: 플러그인 씨앗이 없다: $SEED" >&2; exit 2; }
  if [ ! -d "$CONF_DIR" ]; then
    mkdir -p "$(dirname "$CONF_DIR")"
    mkdir -m 700 "$CONF_DIR"
  fi
  local t
  t=$(mktemp "$CONF_DIR/.visual-bans.XXXXXX")
  cp "$SEED" "$t"
  chmod 644 "$t"
  mv "$t" "$BANS_FILE"
  echo "씨앗을 심었다 — ${BANS_FILE}"
}

# --- append -------------------------------------------------------------------
# A ban line: `<id> | <kind> | <description> | <pattern or ->`. The separator
# is ` | ` and everything after the third one is the pattern.
ban_line_check() {
  local line=$1 id kind desc pat rest
  case "$line" in *' | '*' | '*' | '*) ;; *) echo "구분자 ' | ' 셋이 없다"; return 1 ;; esac
  id=${line%%' | '*}; rest=${line#*' | '}
  kind=${rest%%' | '*}; rest=${rest#*' | '}
  desc=${rest%%' | '*}; pat=${rest#*' | '}
  printf '%s' "$id" | grep -qE '^[a-z0-9][a-z0-9-]*$' || { echo "id '${id}' 가 [a-z0-9-] 꼴이 아니다"; return 1; }
  [ -n "$(trim "$desc")" ] || { echo "설명이 비었다"; return 1; }
  case "$kind" in
    판단) [ "$pat" = - ] || { echo "판단 항목의 패턴은 - 여야 한다"; return 1; } ;;
    마크업|스크립트)
      [ -n "$pat" ] && [ "$pat" != - ] || { echo "${kind} 항목에는 패턴이 있어야 한다"; return 1; }
      local grc=0
      grep -E -- "$pat" </dev/null >/dev/null 2>&1 || grc=$?
      [ "$grc" != 2 ] || { echo "패턴이 grep -E 로 읽히지 않는다"; return 1; }
      ;;
    *) echo "종류 '${kind}' 는 마크업·스크립트·판단 밖이다"; return 1 ;;
  esac
  printf '%s\n' "$id"
}

# Print <line> as a ban line. A sidecar candidate line is
# ``- `<id>` | ... — <n>회 <screen id>``, and a caller may hand it over with part
# of that decoration already gone, so each of the three steps applies whatever
# the others found: the leading `- `, the one pair of backticks around a leading
# id, and the source tail. A backtick in the description or the pattern stays.
# The gate reads the id by the same steps (`gate_ban_line_id`).
ban_line_normalize() {
  local line=$1 rest
  line=${line#'- '}
  case "$line" in
    \`*\`*) rest=${line#\`}; line=${rest%%\`*}${rest#*\`} ;;
  esac
  printf '%s' "$line" | sed -E 's/ — [0-9]+회 [a-z0-9-]+$//'
}

# sidecar_ban_drop <id> — remove this id's lines from the `### 금지 후보` block
# of the sidecar `doc_locate` found, and the heading too when only blank lines
# are left under it. Every other byte stays, the missing final newline
# included. No sidecar or no such line is a success that writes nothing. Returns
# 1 with the reason on stderr when the sidecar is another document's or the
# write fails.
sidecar_ban_drop() {
  local id=$1 line norm n=0 head=0 left=0 hit=0 del=' ' owner nl=1 tmp
  [ -f "$SIDECAR" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in
      '## '*|'### '*)
        [ "$hit" = 0 ] || [ "$left" != 0 ] || del="$del$head "
        head=0; left=0; hit=0
        [ "$(trim "$line")" != '### 금지 후보' ] || head=$n
        continue
        ;;
    esac
    [ "$head" != 0 ] && [ -n "$(trim "$line")" ] || continue
    norm=$(ban_line_normalize "$line")
    norm=${norm%%' | '*}
    if [ "$norm" = "$id" ]; then
      del="$del$n "; hit=1
    else
      left=$((left + 1))
    fi
  done < "$SIDECAR"
  [ "$hit" = 0 ] || [ "$left" != 0 ] || del="$del$head "
  [ "$del" != ' ' ] || return 0
  owner=$(sed -n '1,2p' "$SIDECAR" | { grep -E '^<!-- cc-visual v1;' || true; } | sed -n '1p' \
    | sed -nE 's/^.*owner-doc=([^;]*);.*$/\1/p')
  owner=$(trim "$owner")
  if [ "$owner" != "$DOC_KEY" ]; then
    echo "사이드카에서 지우지 못했다 — 사이드카의 owner-doc '${owner}' 이 이 문서 '${DOC_KEY}' 가 아니다: ${SIDECAR}" >&2
    return 1
  fi
  [ -z "$(tail -c 1 "$SIDECAR")" ] || nl=0
  tmp=$(mktemp "$(dirname "$SIDECAR")/.visual.XXXXXX") || {
    echo "사이드카에서 지우지 못했다 — 같은 디렉터리에 임시 파일을 만들 수 없다: ${SIDECAR}" >&2
    return 1
  }
  if ! cp -p "$SIDECAR" "$tmp" || ! LC_ALL=C awk -v del="$del" -v nl="$nl" '
      index(del, " " NR " ") { next }
      { if (w > 0) printf "\n"; printf "%s", $0; w++ }
      END { if (w > 0 && nl) printf "\n" }
    ' "$SIDECAR" > "$tmp" || ! mv "$tmp" "$SIDECAR"; then
    rm -f "$tmp"
    echo "사이드카에서 지우지 못했다 — 파일을 바꿔 쓸 수 없다: ${SIDECAR}" >&2
    return 1
  fi
  echo "사이드카에서 지웠다 — ${id}"
}

cmd_append() {
  refuse_in_run_unless_publish append
  local line doc='' id why t
  case $# in
    1) [ "$1" != --from ] || usage; line=$1 ;;
    3) [ "$1" = --from ] || usage; doc=$2; line=$3; doc_locate "$doc" || exit 2 ;;
    *) usage ;;
  esac
  line=$(ban_line_normalize "$line")
  if ! why=$(ban_line_check "$line"); then
    echo "덧붙이지 않았다 — ${why}" >&2
    exit 1
  fi
  id=$why
  if [ ! -f "$BANS_FILE" ]; then
    echo "덧붙이지 않았다 — 호스트 파일이 없다 (먼저 visual-config.sh seed)" >&2
    exit 1
  fi
  if [ -n "$doc" ] && grep -qxF -- "$line" "$BANS_FILE"; then
    # The same line is already there: an earlier call added it and could not
    # drop the candidate, so only the sidecar is left to do.
    echo "같은 줄이 이미 있다 — ${id}"
    sidecar_ban_drop "$id" || exit 3
    return 0
  fi
  if grep -qE "^${id} \\| " "$BANS_FILE"; then
    echo "덧붙이지 않았다 — id '${id}' 가 이미 있다" >&2
    exit 1
  fi
  t=$(mktemp "$CONF_DIR/.visual-bans.XXXXXX")
  cat "$BANS_FILE" > "$t"
  if [ -s "$t" ] && [ -n "$(tail -c 1 "$t")" ]; then
    printf '\n' >> "$t"
  fi
  printf '%s\n' "$line" >> "$t"
  chmod 644 "$t"
  mv "$t" "$BANS_FILE"
  echo "덧붙였다 — ${id}"
  [ -z "$doc" ] || sidecar_ban_drop "$id" || exit 3
}

# --- snapshot -----------------------------------------------------------------
mismatch() {
  echo "시각 설정 사본 불일치 — $1"
  exit 1
}

phys_path() {
  local d
  d=$(cd "$(dirname "$1")" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s\n' "$d" "$(basename "$1")"
}

# Print the body of the first fenced block under `### <name>` inside
# `## 시각 방향`. A heading inside a fence is not a heading.
sub_block() {
  awk -v want="### $2" '
    /^```/ { if (infence) { infence = 0; if (grab) { done = 1; exit } ; next }
             infence = 1; if (sub_ok && !grab) { grab = 1; next } ; next }
    infence { if (grab) print; next }
    /^## / { insec = ($0 == "## 시각 방향"); sub_ok = 0; next }
    /^### / { sub_ok = (insec && $0 == want); next }
    END { if (!done) exit 3 }
  ' "$1"
}

# read_refs <record> — the one reader of the `### 레퍼런스` sub-block.
#   returns 0 with REFS holding seven lines per item: number, kind, path, sha256
#             value, origin, point to take, point to leave out
#   returns 1 with REFS holding the reason the block is outside its form
#   returns 3 when the record has no such sub-block
REFS=''
read_refs() {
  local n block
  REFS=''
  n=$(awk '
    /^```/ { infence = !infence; next }
    infence { next }
    /^## / { insec = ($0 == "## 시각 방향"); next }
    insec && $0 == "### 레퍼런스" { n++ }
    END { print n + 0 }
  ' "$1")
  [ "$n" != 0 ] || return 3
  [ "$n" = 1 ] || { REFS="### 레퍼런스 하위 블록이 ${n}개다"; return 1; }
  block=$(sub_block "$1" 레퍼런스) || { REFS="### 레퍼런스 에 닫힌 펜스 블록이 없다"; return 1; }
  REFS=$(printf '%s\n' "$block" | awk '
    function bad(m) { print "### 레퍼런스 " m; failed = 1; exit 1 }
    function point(key, v) {
      if (index($0, key) != 1) bad("항목 " num " 에 「" key "」 줄이 제자리에 없다")
      v = substr($0, length(key) + 1)
      if (v ~ /^[ \t]*$/) bad("항목 " num " 의 「" key "」 값이 비었다")
      out = out v "\n"
    }
    NR == 1 && /^[ \t]*$/ { bad("블록이 비었다") }
    NR % 3 == 1 {
      if (index($0, "- ") != 1) bad("의 " NR "번째 줄이 항목의 첫 줄이 아니다")
      rest = substr($0, 3)
      for (i = 1; i <= 4; i++) {
        p = index(rest, " | ")
        if (p == 0) bad("의 " NR "번째 줄에 칸이 모자란다")
        f[i] = substr(rest, 1, p - 1)
        rest = substr(rest, p + 3)
      }
      num = f[1]; kind = f[2]; path = f[3]; sha = f[4]
      if (num !~ /^[1-9][0-9]*$/) bad("항목 번호가 양의 정수가 아니다: " num)
      if (num in seen) bad("항목 번호 " num " 이 겹친다")
      seen[num] = 1
      if (rest ~ /^[ \t]*$/) bad("항목 " num " 의 원본이 비었다")
      if (index(sha, "sha256=") != 1) bad("항목 " num " 에 sha256= 칸이 없다")
      sha = substr(sha, 8)
      if (kind == "이미지") {
        if (path !~ ("^docs/visual/.+\\.ref-" num "\\.(png|jpg|jpeg|webp)$"))
          bad("항목 " num " 의 경로가 docs/visual/<slug>.ref-" num ".<png|jpg|jpeg|webp> 꼴이 아니다: " path)
        if (length(sha) != 64 || sha ~ /[^0-9a-f]/) bad("항목 " num " 의 sha256 이 64자 16진수가 아니다")
      } else if (kind == "소스") {
        if (path == "" || path == "-") bad("항목 " num " 의 소스 경로가 없다")
        if (sha != "-") bad("항목 " num " 은 소스인데 sha256 이 - 가 아니다")
      } else if (kind == "이미지 없음") {
        if (path != "-" || sha != "-") bad("항목 " num " 은 이미지 없음인데 경로나 sha256 이 - 가 아니다")
      } else bad("항목 " num " 의 종류를 모른다: " kind)
      if (path ~ /^\// || path ~ /(^|\/)\.\.(\/|$)/) bad("항목 " num " 의 경로가 상대 경로가 아니거나 .. 를 담는다: " path)
      out = out num "\n" kind "\n" path "\n" sha "\n" rest "\n"
      next
    }
    NR % 3 == 2 { point("  가져올 점: "); next }
    { point("  제외할 점: ") }
    END {
      if (failed) exit 1
      if (NR % 3 != 0) { print "### 레퍼런스 항목 " num " 의 줄이 모자란다"; exit 1 }
      printf "%s", out
    }
  ') || return 1
}

# ref_state <base> <kind> <path> <sha256 value> — how one item can be used.
ref_state() {
  local got
  if [ "$2" = '이미지 없음' ]; then
    echo '글로만(이미지 없음)'
  elif [ ! -f "$1/$3" ] || [ ! -r "$1/$3" ]; then
    echo '글로만(파일 없음)'
  elif [ "$2" = '이미지' ]; then
    got=$(sha256_of "$1/$3") || got=''
    if [ "$got" = "$4" ]; then echo '사용'; else echo '글로만(sha256 다름)'; fi
  else
    echo '사용'
  fi
}

# print_refs <base> <record> — the body of `snapshot --part refs`.
print_refs() {
  local rc=0 num kind path sha origin take leave where
  read_refs "$2" || rc=$?
  case "$rc" in
    0) ;;
    3) echo '없음'; return 0 ;;
    *) mismatch "$REFS" ;;
  esac
  while IFS= read -r num; do
    IFS= read -r kind; IFS= read -r path; IFS= read -r sha
    IFS= read -r origin; IFS= read -r take; IFS= read -r leave
    where='-'
    [ "$kind" = '이미지 없음' ] || where="$1/$path"
    printf '%s\n' "- ${num} | ${kind} | $(ref_state "$1" "$kind" "$path" "$sha") | ${where} | ${origin}" \
      "  가져올 점: ${take}" "  제외할 점: ${leave}"
  done <<< "$REFS"
}

cmd_refs_check() {
  [ $# -eq 3 ] && [ "$2" = --base ] || usage
  local record=$1 base=$3 value rc=0 bad=0 num kind path sha origin take leave state
  [ -f "$record" ] && [ -r "$record" ] || { echo "visual-config.sh refs-check: 기록을 읽을 수 없다 — $record" >&2; exit 2; }
  [ -d "$base" ] || { echo "visual-config.sh refs-check: --base 디렉터리가 없다 — $base" >&2; exit 2; }
  base=$(cd "$base" && pwd -P)
  value=$(awk -v K='**레퍼런스**:' '
    /^```/ { infence = !infence; next }
    infence { next }
    /^## / { insec = ($0 == "## 시각 방향"); next }
    insec && index($0, K) == 1 { v = substr($0, length(K) + 1); sub(/^[ \t]+/, "", v); print v; exit }
  ' "$record")
  case "$value" in ''|없음*) return 0 ;; esac
  read_refs "$record" || rc=$?
  case "$rc" in
    0) ;;
    3) echo "## 시각 방향 의 **레퍼런스** 가 없음이 아닌데 ### 레퍼런스 하위 블록이 없다" >&2; exit 1 ;;
    *) printf '%s\n' "$REFS" >&2; exit 1 ;;
  esac
  while IFS= read -r num; do
    IFS= read -r kind; IFS= read -r path; IFS= read -r sha
    IFS= read -r origin; IFS= read -r take; IFS= read -r leave
    state=$(ref_state "$base" "$kind" "$path" "$sha")
    case "$state" in
      '글로만(파일 없음)') echo "### 레퍼런스 항목 ${num}: ${kind} 파일이 없다 — ${base}/${path}" >&2; bad=1 ;;
      '글로만(sha256 다름)') echo "### 레퍼런스 항목 ${num}: 이미지의 sha256 이 기록과 다르다 — ${base}/${path}" >&2; bad=1 ;;
    esac
  done <<< "$REFS"
  [ "$bad" = 0 ] || exit 1
}

cmd_snapshot() {
  local part=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --part) [ $# -ge 2 ] || usage; part=$2; shift 2 ;;
      *) usage ;;
    esac
  done
  case "$part" in ''|models|bans|refs) ;; *) usage ;; esac
  [ -n "${CC_PIPELINE_MANIFEST:-}" ] && [ -n "${CC_PIPELINE_RUN_ID:-}" ] || {
    echo "visual-config.sh snapshot: CC_PIPELINE_MANIFEST 와 CC_PIPELINE_RUN_ID 가 있어야 한다" >&2
    exit 2
  }
  local manifest=$CC_PIPELINE_MANIFEST
  [ -f "$manifest" ] || mismatch "매니페스트가 없다"
  local mdir record
  mdir=$(cd "$(dirname "$manifest")" && pwd -P)
  record="$mdir/${CC_PIPELINE_RUN_ID}.interview.md"
  [ -f "$record" ] || mismatch "경로 관례의 기록이 없다 (${record})"

  local rows n row rel want
  rows=$(grep -E '^- `사전 인가` \| 인터뷰 기록=' "$manifest" || true)
  n=$(printf '%s' "$rows" | grep -c . || true)
  [ "$n" != 0 ] || mismatch "매니페스트에 인터뷰 기록의 사전 인가 행이 없다"
  [ "$n" = 1 ] || mismatch "매니페스트에 인터뷰 기록의 사전 인가 행이 ${n}개다"
  row=$rows
  rel=$(printf '%s' "$row" | sed -E 's/^.*인터뷰 기록=([^|]*[^| ]).*$/\1/')
  want=$(printf '%s' "$row" | sed -nE 's/^.* sha256=([0-9a-f]{64})([[:space:]].*)?$/\1/p')
  [ -n "$want" ] || mismatch "사전 인가 행에 sha256= 값이 없다"

  local base gcd row_path row_phys rec_phys
  gcd=$(cd "$mdir" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    || mismatch "매니페스트 자리에서 베이스를 풀 수 없다"
  base=$(dirname "$gcd")
  case "$rel" in
    /*) row_path=$rel ;;
    *) row_path="$base/$rel" ;;
  esac
  row_phys=$(phys_path "$row_path") || mismatch "행의 인터뷰 기록= 이 가리키는 자리가 없다 (${rel})"
  rec_phys=$(phys_path "$record")
  [ "$row_phys" = "$rec_phys" ] \
    || mismatch "행의 인터뷰 기록= 이 경로 관례의 기록과 다른 파일을 가리킨다 (${rel})"
  [ "$(sha256_of "$record")" = "$want" ] || mismatch "기록의 sha256 이 사전 인가 행과 다르다"

  grep -qxF '## 시각 방향' "$record" || mismatch "기록에 ## 시각 방향 절이 없다"
  local models bans
  models=$(sub_block "$record" 모델값) || mismatch "## 시각 방향 에 ### 모델값 하위 블록이 없다"
  bans=$(sub_block "$record" '금지 목록') || mismatch "## 시각 방향 에 ### 금지 목록 하위 블록이 없다"

  case "$part" in
    models) printf '%s\n' "$models" ;;
    bans) printf '%s\n' "$bans" ;;
    refs) print_refs "$base" "$record" ;;
    *)
      echo "### 모델값"
      printf '%s\n' "$models"
      echo "### 금지 목록"
      printf '%s\n' "$bans"
      ;;
  esac
}

[ $# -ge 1 ] || usage
sub=$1
shift
case "$sub" in
  account) [ $# -eq 1 ] || usage; cmd_account "$1" ;;
  expect)
    case $# in
      1) cmd_expect "$1" ;;
      2) [ "$2" = --move ] || usage; cmd_expect "$1" "$2" ;;
      *) usage ;;
    esac
    ;;
  move) [ $# -eq 2 ] || usage; cmd_move "$1" "$2" ;;
  moved) [ $# -eq 1 ] || usage; cmd_moved "$1" ;;
  record) [ $# -eq 1 ] || usage; cmd_record "$1" ;;
  assign)
    case $# in
      2) cmd_assign "$1" "$2" '' ;;
      3) [ "$3" = --replace ] || usage; cmd_assign "$1" "$2" "$3" ;;
      *) usage ;;
    esac
    ;;
  canvas)
    case $# in
      1) cmd_canvas "$1" ;;
      3) [ "$2" = --pin ] && [ -n "$3" ] || usage; cmd_canvas "$1" "$3" ;;
      *) usage ;;
    esac
    ;;
  allowed) [ $# -eq 0 ] || usage; cmd_allowed ;;
  lane) [ $# -eq 0 ] || usage; cmd_lane ;;
  models) [ $# -eq 0 ] || usage; cmd_models ;;
  bans) [ $# -eq 0 ] || usage; cmd_bans ;;
  seed) [ $# -eq 0 ] || usage; cmd_seed ;;
  append) cmd_append "$@" ;;
  snapshot) cmd_snapshot "$@" ;;
  refs-check) cmd_refs_check "$@" ;;
  *) usage ;;
esac
