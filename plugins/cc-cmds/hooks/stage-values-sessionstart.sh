#!/usr/bin/env bash
#
# stage-values-sessionstart.sh — hand an unattended stage its pipeline values
# at session start, so the lead does not spend a request per value reading
# them back through the gate.
#
# WHAT IT IS FOR. Every Bash call of an unattended stage goes through
# `gate.sh exec`, and a value read with `printenv CC_PIPELINE_<NAME>` costs one
# model request and one ledger row each. The values are fixed for the life of
# a stage attempt, so this `SessionStart` hook prints them once as
# `additionalContext`, and the stage policy tells the lead to take them from
# the last such block before falling back to `printenv`.
#
# THE CONTRACT THIS FILE IMPLEMENTS IS WRITTEN DOWN NEXT DOOR, in README.md.
#
# OUTSIDE A PIPELINE IT IS SILENT. With `CC_PIPELINE_RUN_ID` unset or empty it
# writes nothing and exits 0: a general session has no pipeline values.
#
# THE NAMES ARE A FIXED ALLOW-LIST, NEVER A SCAN OF THE ENVIRONMENT. The stage
# environment also holds the pipeline token and the grant path, and a block
# that walked the environment would copy them into the model's context. Only
# the twelve names below and the three values derived from them are printed;
# `CC_PIPELINE_GRANT`, the token and every other variable never are.
#
# IT IS REGISTERED FOR `startup|resume|compact`. A resume starts the session
# again with a new attempt's environment, so the stage id changes; a compaction
# drops the earlier block from the context. The block therefore says the last
# one is the current one.
#
# A DISCUSS OR REVIEW LEAD'S BUNDLE ADDS A `[cc-lead-read]` BLOCK. When the
# stage key's bundle directory `${CC_PIPELINE_RUN_DIR}/lead-read/<stage key>/`
# holds pieces whose `cc-lead-read v2` header names `design-discuss-unattended`
# or `review-unattended`, a second block follows the stage values: one line per
# phase listing its piece paths in `part` order (phases in `LC_ALL=C` byte
# order, `근거.md` and the sibling `<stage key>.boundary/` left out), one line
# giving the line range of every `### Step` section of that lead's SKILL.md
# (for the review lead also its fix record, lead-fix and re-check sections, and
# the `#### ` part of Step 4 by itself, which Step 4's own range stops before),
# and the recovery rule the lead's compaction sentence follows (for the review
# lead also what a dispatch that spawns no review team reads). A stage has one
# lead; should pieces of both be there, the lead of the first piece in name
# order is the one the block describes. A broken or unreadable piece
# header, a SKILL.md this hook cannot read, or a bundle of another lead adds
# no block, so the output is the stage values alone. When the two blocks
# together pass 9,000 bytes counted in `LC_ALL=C`, the second one becomes the
# single line `[cc-lead-read] 생략 — 출력 상한`.
#
# STDOUT IS THE CONTEXT CHANNEL, AND ONLY FOR THE ONE JSON OBJECT. Nothing
# reaches stderr, and every path exits 0 — a hook that failed a session start
# would cost the stage more than the requests it saves.
set -uo pipefail

[ -n "${CC_PIPELINE_RUN_ID:-}" ] || exit 0

# Prepend the Homebrew paths so `jq` is discoverable whatever PATH the harness
# hands down, spelled as the sibling hooks spell it so a test can shadow it.
if [ -z "${CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND:-}" ]; then
  PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
fi
command -v jq >/dev/null 2>&1 || exit 0

# The event payload carries nothing this hook needs; it is read and dropped so
# the harness never sees a closed pipe.
cat >/dev/null 2>&1 || true

none='(없음)'
names="CC_PIPELINE_RUN_ID CC_PIPELINE_RUN_DIR CC_PIPELINE_MANIFEST CC_PIPELINE_LEDGER CC_PIPELINE_GATE CC_PIPELINE_TARGET CC_PIPELINE_SEGMENT CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID CC_PIPELINE_HALT_ANSWER CC_PIPELINE_REENTRY_CARD CC_PIPELINE_AUDIT_PASS"

stage_id="${CC_PIPELINE_STAGE_ID:-}"
who="$stage_id"
[ -n "$who" ] || who="${CC_PIPELINE_SHIFT_ID:-}"
[ -n "$who" ] || who="$none"

# The working-copy prefix is spelled the way the gate's run-local proof
# accepts it: the temporary directory with its trailing slashes taken off,
# then `cc-proto-<run id>-<stage key>.`. A routing shift has no stage id and
# makes no working copy, so both derived values read `(없음)` there.
plugin_root="${CLAUDE_PLUGIN_ROOT:-}"
[ -n "$plugin_root" ] || plugin_root="$none"
stage_key="$none"
proto_prefix="$none"
if [ -n "$stage_id" ]; then
  stage_key="${stage_id//#/-}"
  tdir="${TMPDIR:-/tmp}"
  while [ "${tdir%/}" != "$tdir" ]; do
    tdir="${tdir%/}"
  done
  proto_prefix="$tdir/cc-proto-$CC_PIPELINE_RUN_ID-$stage_key."
fi

block="[cc-stage-values] 파이프라인 값($who, 세션 시작 시점) — 이 값을 printenv 대신 쓴다. 블록이 여럿이면 마지막 블록을 쓴다"
for n in $names; do
  v="${!n:-}"
  [ -n "$v" ] || v="$none"
  block="$block
$n=$v"
done
block="$block
CLAUDE_PLUGIN_ROOT=$plugin_root
stage key=$stage_key
working-copy prefix=$proto_prefix"

# lead_read_block <bundle dir> — print the `[cc-lead-read]` block for a
# discuss or review lead's bundle, or return non-zero when no block belongs
# here: no piece names either lead, a piece's header is broken or unreadable,
# or that lead's SKILL.md cannot be read for its section ranges.
lead_read_block() {
  local dir="$1" f name first lead="" skill who rule rows="" lines ranges tab=$'\t'
  local re='^<!-- cc-lead-read v2; lead=([^;]+); dispatch=[^;]+; stage=([^;]+); part=([0-9]+)/[0-9]+ -->$'
  [ -d "$dir" ] || return 1
  for f in "$dir"/*.md; do
    [ -f "$f" ] || continue
    name="${f##*/}"
    [ "$name" != "근거.md" ] || continue
    first=$(head -n 1 "$f" 2>/dev/null) || return 1
    [[ "$first" =~ $re ]] || return 1
    case "${BASH_REMATCH[1]}" in
      design-discuss-unattended|review-unattended) ;;
      *) continue ;;
    esac
    [ -n "$lead" ] || lead="${BASH_REMATCH[1]}"
    [ "${BASH_REMATCH[1]}" = "$lead" ] || continue
    rows="$rows${BASH_REMATCH[2]}$tab${BASH_REMATCH[3]}$tab$f
"
  done
  [ -n "$rows" ] || return 1
  lines=$(printf '%s' "$rows" | LC_ALL=C sort -t "$tab" -k1,1 -k2,2n | LC_ALL=C awk -F '\t' '
    $1 != cur { if (cur != "") print line; cur = $1; line = $1 ": " $3; next }
    { line = line ", " $3 }
    END { if (cur != "") print line }') || return 1
  skill="$hook_dir/../skills/$lead/SKILL.md"
  [ -r "$skill" ] || return 1
  ranges=$(LC_ALL=C awk -v lead="$lead" '
    /^(```|~~~)/ { fence = !fence; next }
    fence { next }
    { sub4 = (lead == "review-unattended" && instep4 && /^#### /) }
    /^(## |### )/ || sub4 { if (open) { out = out sep head "=" start "-" (NR - 1); sep = "; "; open = 0 } }
    /^(## |### )/ { instep4 = /^### Step 4: / }
    /^### Step/ || sub4 || (lead == "review-unattended" && /^## (The fix record and its path|Lead-fix mode|Re-check of the cap cycle)/) { head = $0; start = NR; open = 1 }
    END { if (open) out = out sep head "=" start "-" NR; if (out == "") exit 1; print out }' "$skill") || return 1
  case "$lead" in
    review-unattended)
      who="리뷰"
      rule="After any compaction, no piece you Read before it counts as Read, whatever your summary says. Before you act in a phase — the one you are in, one you go back to, or the next one — Read in one response that phase's pieces as the last \`[cc-lead-read]\` block lists them, once per compaction: before round 1 is dispatched, \`파견전\`; while the witnesses of a dispatched round are still coming in, \`재진입\`; when you judge witness bodies, dispatch a later round or judge convergence, \`라운드2+\`, and then the parts Step 4's **After a compaction, Read the round rules again** bullet lists; before you dispatch or resume a reviewer once round 1 is out, \`트리거:재파견\`; from synthesis until \`report-check\` ends, \`합성\`, and \`재진입\` as well while a member you spawned has not returned its witness; at clean-up, \`트리거:정리\`; at any point, the pieces of a trigger that has fired and is still in use. Read with them the review-unattended SKILL.md's section for the step you are in, by the line range that block gives — the range of Step 4's \`#### \` heading only when there is a P0 candidate — and no other part of this skill's own files; the \`구성원공용\` piece is for members and you do not Read it. **A dispatch that spawns no review team has no round 1, so it never Reads the \`파견전\` pieces, on entry or after a compaction.** Under \`--lead-fix\`, after a compaction Read the \`트리거:리드수정\` pieces with the sections \`## Lead-fix mode\` and \`## The fix record and its path\`. Under \`--recover\`, Read the \`재진입\` and \`트리거:무응답\` pieces on entry; after a compaction Read the \`트리거:복구\` pieces, the \`재진입\` and \`트리거:무응답\` pieces until every role is resolved, the \`합성\` pieces once synthesis has begun, and the part of \`references/recovery-arm.md\` you are following. In every dispatch, the section of the mode you are in, and the parts of this skill's own files that your section names, count as the section for the step you are in." ;;
    *)
      who="토론"
      rule="After any compaction, Read in one response every piece of the phase you are in as the last \`[cc-lead-read]\` block lists them, together with the design-discuss-unattended SKILL.md's section for the step you are in, read by the line range that block gives for that step's heading, and the \`재진입\` pieces as well while a member you spawned has not returned its witness." ;;
  esac
  printf '%s\n%s\n%s\n%s' \
    "[cc-lead-read] $who 리드 번들 조각(단계별, part 순서) — 압축 뒤 복구에 쓴다. 블록이 여럿이면 마지막 블록을 쓴다" \
    "$lines" \
    "SKILL.md 섹션 줄 범위: $ranges" \
    "복구 규칙: $rule"
}

# The `[cc-lead-read]` block rides after the stage values, never in place of
# them: when the two together pass 9,000 bytes counted in `LC_ALL=C`, the
# block shrinks to one line and the stage values stay whole.
hook_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd) || hook_dir=""
if [ -n "$stage_id" ] && [ -n "${CC_PIPELINE_RUN_DIR:-}" ] && [ -n "$hook_dir" ]; then
  if lead_block=$(lead_read_block "$CC_PIPELINE_RUN_DIR/lead-read/$stage_key" 2>/dev/null); then
    bytes=$(printf '%s\n%s' "$block" "$lead_block" | LC_ALL=C wc -c | tr -d ' ')
    if [ "${bytes:-0}" -gt 9000 ] 2>/dev/null; then
      lead_block="[cc-lead-read] 생략 — 출력 상한"
    fi
    block="$block
$lead_block"
  fi
fi

jq -cn --arg c "$block" \
  '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $c}}' 2>/dev/null
exit 0
