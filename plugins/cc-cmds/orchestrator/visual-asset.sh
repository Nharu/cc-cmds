#!/usr/bin/env bash
# Asset helper of the visual design skills: takes a generated Recraft asset
# into the document's visual directory, renders it for a screen, and expands
# and collapses the asset regions of a screen file.
#
# Subcommands:
#   fetch <design doc> <asset id> <URL>
#       Download the asset at <URL> and keep it as
#       `<base>/docs/visual/<slug>.asset-<asset id>.<svg|webp|png|jpg>`. The
#       asset id is `[a-z0-9-]+`. Only a URL that starts with
#       `https://img.recraft.ai/` is fetched — the host the vector and the
#       raster generations both answered with. curl runs with https only, no
#       redirect, at most 10 MiB and 60 seconds, into a temporary file in the
#       same directory, and the answer must be HTTP 200 with a content type of
#       `image/svg+xml`, `image/webp`, `image/png` or `image/jpeg` (parameters
#       after `;` ignored, any case). A raster above 1 MiB (1048576 bytes) is
#       refused, so an inlined `data:` URI does not swell the screen. An SVG is
#       refused, unchanged and unwritten, when the machine check
#       (`visual-check.sh scan`) finds an external reference in it or cannot
#       parse it, when it holds an executable element — `<script`,
#       `<foreignObject`, an attribute whose name starts with `on`, or a
#       `javascript:` value, in any case — or when it holds the asset marker
#       text `cc-asset:`. A file of the same asset id with another extension
#       already there is a refusal too. On success the temporary file is
#       renamed onto the asset path and one line is printed:
#       `자산 <asset id> <extension> <bytes> sha256 <hex>`. A refusal prints
#       `자산 거절 — <reason>`, one line, which a stop line's observation
#       field can carry as it is.
#   render <asset file>
#       Print the bytes a screen carries for the asset: an `.svg` file as it
#       is, a `.webp`/`.png`/`.jpg` file as the one line
#       `<img alt="" src="data:<type>;base64,<value>">` with no line break in
#       the value. The element the author wraps around it carries the label
#       and the size.
#   place <screen file> <design doc>
#       Expand every line whose trimmed text is exactly
#       `<!-- cc-asset:<asset id> -->` into three parts: the line
#       `<!-- cc-asset:<asset id> 시작 sha256=<asset sha256> -->`, the render
#       bytes (a missing final newline added), and the line
#       `<!-- cc-asset:<asset id> 끝 -->`, both marker lines keeping the
#       collapsed line's indentation. The asset is the one file
#       `<base>/docs/visual/<slug>.asset-<asset id>.<svg|webp|png|jpg>`. A
#       region already expanded stays as it is when its content equals the
#       render bytes of that file and its start line carries that file's
#       sha256. The file is written through a temporary file in the same
#       directory renamed onto it, and only when a marker was expanded.
#   collapse <screen file> <output>
#       Write to <output> a copy of the screen with every expanded region
#       turned back into its one collapsed marker line (the start line's
#       indentation kept), and with every font block (`<style data-cc-fonts>`
#       to the next `</style>`, each alone on its line) left as those two lines
#       with nothing between them. This copy is what an author or a reviewer
#       reads: no model receives the expanded asset bytes or the font bytes.
#
# A line whose trimmed text starts with `<!-- cc-asset:` and fits none of the
# three marker forms, a start line inside an open region, an end line with no
# open region or another id, a collapsed marker inside an open region and a
# region still open at the end of the file all make place and collapse refuse:
# `배치 실패 — <reason>` / `접기 실패 — <reason>`, exit 1, nothing written.
#
# The base and slug are found the way every visual helper finds them: the
# document key is the document's path below `git rev-parse --show-toplevel`,
# the slug is the key without `.md` with `/` turned into `-`, and the base is
# the directory of the git common dir.
#
# Exit codes:
#   0 — fetched, rendered, placed or collapsed
#   1 — fetch: refused; place: a marker or region that does not stand, a
#       missing or ambiguous asset file, or a region whose bytes differ;
#       collapse: a region that does not pair
#   2 — usage error, an unreadable file, an unknown asset extension, or a
#       document whose base or slug cannot be resolved
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike; `grep -E` only.

set -euo pipefail

script_dir=$(cd -P "$(dirname "$0")" && pwd -P)

readonly ASSET_HOST='https://img.recraft.ai/'
readonly MAX_BYTES=10485760
readonly MAX_RASTER_BYTES=1048576

usage() {
  echo "사용법: visual-asset.sh fetch <설계 문서> <자산 id> <URL> | render <자산 파일> | place <화면 파일> <설계 문서> | collapse <화면 파일> <출력>" >&2
  exit 2
}

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

bytes_of() {
  wc -c < "$1" | tr -d ' '
}

# --- base and slug -------------------------------------------------------------
# Sets BASE SLUG, or prints the reason and returns 1.
locate_base() {
  local doc=$1 dir top docp gcd key
  [ -f "$doc" ] || { echo "설계 문서가 없다"; return 1; }
  dir=$(cd "$(dirname "$doc")" && pwd -P)
  top=$(cd "$dir" && git rev-parse --show-toplevel 2>/dev/null) || { echo "설계 문서가 git 트리 밖이다"; return 1; }
  top=$(cd "$top" && pwd -P)
  docp="$dir/$(basename "$doc")"
  key=${docp#"$top"/}
  SLUG=$(printf '%s' "${key%.md}" | tr '/' '-')
  gcd=$(cd "$dir" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { echo "베이스를 풀 수 없다"; return 1; }
  BASE=$(dirname "$gcd")
}

valid_id() {
  printf '%s' "$1" | grep -qE '^[a-z0-9-]+$'
}

# asset_file <asset dir> <slug> <asset id> — the one asset file of that id, or
# a reason on stdout and return 1 (none, or more than one extension).
asset_file() {
  local ext found='' n=0
  for ext in svg webp png jpg; do
    if [ -f "$1/$2.asset-$3.$ext" ]; then
      found="$1/$2.asset-$3.$ext"; n=$((n + 1))
    fi
  done
  [ "$n" = 1 ] || { [ "$n" = 0 ] && echo "자산 파일 없음 ($3)" || echo "자산 파일이 둘 이상 ($3)"; return 1; }
  printf '%s\n' "$found"
}

# render_to <asset file> <out> — the render bytes with a final newline.
render_to() {
  do_render "$1" > "$2"
  if [ -s "$2" ] && [ -n "$(tail -c 1 "$2")" ]; then
    printf '\n' >> "$2"
  fi
}

do_render() {
  local f=$1 type
  case "$f" in
    *.svg) cat "$f"; return 0 ;;
    *.webp) type=image/webp ;;
    *.png) type=image/png ;;
    *.jpg) type=image/jpeg ;;
    *) echo "visual-asset.sh render: 자산 확장자가 svg·webp·png·jpg 가 아니다: $f" >&2; exit 2 ;;
  esac
  printf '<img alt="" src="data:%s;base64,' "$type"
  base64 < "$f" | tr -d '\n\r'
  printf '">\n'
}

# regions <screen file> — one record per marker or region, tab-separated:
#   marker <line> <id> <indent>
#   region <start line> <end line> <id> <sha256> <indent>
#   bad <line> <reason>
regions() {
  LC_ALL=C awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function indent(s) { match(s, /^[ \t]*/); return substr(s, 1, RLENGTH) }
    {
      t = trim($0)
      if (index(t, "<!-- cc-asset:") != 1) next
      rest = substr(t, length("<!-- cc-asset:") + 1)
      id = rest; sub(/[ ].*$/, "", id)
      tail = substr(rest, length(id) + 1)
      if (id !~ /^[a-z0-9-]+$/) { print "bad\t" FNR "\t자산 id 꼴이 아니다"; next }
      if (tail == " -->") {
        if (open) { print "bad\t" FNR "\t열린 영역 안의 접힌 표지"; next }
        print "marker\t" FNR "\t" id "\t" indent($0); next
      }
      if (tail == " 끝 -->") {
        if (!open) { print "bad\t" FNR "\t시작 없는 끝 표지"; next }
        if (id != oid) { print "bad\t" FNR "\t다른 id 의 끝 표지"; open = 0; next }
        print "region\t" os "\t" FNR "\t" oid "\t" osha "\t" oind; open = 0; next
      }
      if (index(tail, " 시작 sha256=") == 1 && substr(tail, length(tail) - 3) == " -->") {
        sha = substr(tail, length(" 시작 sha256=") + 1); sha = substr(sha, 1, length(sha) - 4)
        if (sha ~ /^[0-9a-f]+$/ && length(sha) == 64) {
          if (open) print "bad\t" os "\t끝 없는 시작 표지"
          open = 1; os = FNR; oid = id; osha = sha; oind = indent($0); next
        }
      }
      print "bad\t" FNR "\t표지 꼴이 아니다"
    }
    END { if (open) print "bad\t" os "\t끝 없는 시작 표지" }
  ' "$1"
}

refuse() {
  echo "자산 거절 — $1"
  exit 1
}

cmd_fetch() {
  [ $# -eq 3 ] || usage
  local doc=$1 id=$2 url=$3 why dir out rc code ctype size ext other='' refs
  [ -f "$doc" ] || { echo "visual-asset.sh fetch: 설계 문서가 없다: $doc" >&2; exit 2; }
  valid_id "$id" || { echo "visual-asset.sh fetch: 자산 id 가 [a-z0-9-]+ 꼴이 아니다: $id" >&2; exit 2; }
  if ! why=$(locate_base "$doc"); then
    echo "visual-asset.sh fetch: ${why}" >&2; exit 2
  fi
  locate_base "$doc" >/dev/null
  case "$url" in
    "$ASSET_HOST"*) ;;
    *) refuse "허용 호스트 밖의 URL (${ASSET_HOST} 로 시작하지 않는다)" ;;
  esac
  if printf '%s' "$url" | LC_ALL=C grep -qE '[[:space:][:cntrl:]]'; then
    refuse "URL 에 공백이나 제어 문자가 있다"
  fi
  dir="$BASE/docs/visual"
  mkdir -p "$dir" 2>/dev/null || { echo "visual-asset.sh fetch: 디렉터리를 만들 수 없다: $dir" >&2; exit 2; }
  for ext in svg webp png jpg; do
    if [ -f "$dir/${SLUG}.asset-${id}.${ext}" ]; then other=$ext; break; fi
  done
  TMPF=$(mktemp "$dir/${SLUG}.asset-${id}.part.XXXXXX" 2>/dev/null) || { echo "visual-asset.sh fetch: 임시 파일을 만들 수 없다: $dir" >&2; exit 2; }
  trap 'rm -f "$TMPF" "$TMPF.scan"' EXIT
  tmp=$TMPF
  rc=0
  out=$(curl -sS --proto '=https' --max-redirs 0 --max-time 60 --max-filesize "$MAX_BYTES" \
    -o "$tmp" -w '%{http_code}\t%{content_type}' "$url" 2>/dev/null) || rc=$?
  [ "$rc" = 0 ] || refuse "받기 실패 (curl 종료 ${rc})"
  code=${out%%$'\t'*}
  ctype=${out#*$'\t'}
  [ "$code" = 200 ] || refuse "HTTP ${code}"
  ctype=$(printf '%s' "${ctype%%;*}" | tr 'A-Z' 'a-z' | tr -d ' \t\r')
  size=$(bytes_of "$tmp")
  [ "$size" -le "$MAX_BYTES" ] || refuse "크기 ${size}바이트가 ${MAX_BYTES}바이트를 넘는다"
  case "$ctype" in
    image/svg+xml) ext=svg ;;
    image/webp) ext=webp ;;
    image/png) ext=png ;;
    image/jpeg) ext=jpg ;;
    *) refuse "내용 형식 ${ctype:-(없음)} 은 image/svg+xml·image/webp·image/png·image/jpeg 밖이다" ;;
  esac
  [ "$size" -gt 0 ] || refuse "빈 응답"
  if [ "$ext" = svg ]; then
    if LC_ALL=C grep -qiE '<script|<foreignobject|(^|[[:space:]"'"'"'/])on[a-z][a-z0-9_-]*[[:space:]]*=|javascript:' "$tmp"; then
      refuse "SVG 가 실행 요소(<script·<foreignObject·on 이벤트 속성·javascript: 값)를 담는다"
    fi
    if LC_ALL=C grep -qF 'cc-asset:' "$tmp"; then
      refuse "SVG 가 자산 표지 문자열 cc-asset: 을 담는다"
    fi
    rc=0
    bash "$script_dir/visual-check.sh" scan "$tmp" > "$tmp.scan" 2>/dev/null || rc=$?
    [ "$rc" != 2 ] || refuse "SVG 를 기계 검사가 읽지 못한다"
    refs=$({ grep -cE '^external-ref ' "$tmp.scan" || true; })
    [ "${refs:-0}" = 0 ] || refuse "SVG 가 외부 참조 ${refs}건을 담는다"
  else
    [ "$size" -le "$MAX_RASTER_BYTES" ] || refuse "래스터 ${size}바이트가 ${MAX_RASTER_BYTES}바이트를 넘는다"
  fi
  if [ -n "${other:-}" ] && [ "$other" != "$ext" ]; then
    refuse "같은 자산 id 의 다른 확장자 파일이 있다 (${SLUG}.asset-${id}.${other})"
  fi
  chmod 644 "$tmp"
  mv -f "$tmp" "$dir/${SLUG}.asset-${id}.${ext}" \
    || { echo "visual-asset.sh fetch: 자산 파일을 쓸 수 없다: $dir/${SLUG}.asset-${id}.${ext}" >&2; exit 2; }
  echo "자산 ${id} ${ext} ${size} sha256 $(sha256_of "$dir/${SLUG}.asset-${id}.${ext}")"
}

cmd_render() {
  [ $# -eq 1 ] || usage
  [ -f "$1" ] || { echo "visual-asset.sh render: 자산 파일이 없다: $1" >&2; exit 2; }
  do_render "$1"
}

cmd_place() {
  [ $# -eq 2 ] || usage
  local screen=$1 doc=$2 why dir recs kind a b id sha ind f want tmp n=0 work
  [ -f "$screen" ] || { echo "visual-asset.sh place: 화면 파일이 없다: $screen" >&2; exit 2; }
  [ -f "$doc" ] || { echo "visual-asset.sh place: 설계 문서가 없다: $doc" >&2; exit 2; }
  if ! why=$(locate_base "$doc"); then
    echo "visual-asset.sh place: ${why}" >&2; exit 2
  fi
  locate_base "$doc" >/dev/null
  dir="$BASE/docs/visual"
  recs=$(regions "$screen")
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/visual-asset.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  work=$WORK
  while IFS="$(printf '\t')" read -r kind a b id sha ind; do
    case "$kind" in
      bad) echo "배치 실패 — ${a}번 줄: ${b}"; exit 1 ;;
      marker)
        id=$b
        f=$(asset_file "$dir" "$SLUG" "$id") || { echo "배치 실패 — ${a}번 줄: ${f}"; exit 1; }
        render_to "$f" "$work/r.$id"
        sha256_of "$f" > "$work/s.$id"
        n=$((n + 1)) ;;
      region)
        f=$(asset_file "$dir" "$SLUG" "$id") || { echo "배치 실패 — ${a}번 줄: ${f}"; exit 1; }
        want=$(sha256_of "$f")
        [ "$want" = "$sha" ] || { echo "배치 실패 — ${a}번 줄: 시작 표지의 sha256 이 자산 파일과 다르다 (${id})"; exit 1; }
        render_to "$f" "$work/want"
        if [ "$b" -gt $((a + 1)) ]; then
          sed -n "$((a + 1)),$((b - 1))p" "$screen" > "$work/have"
        else
          : > "$work/have"
        fi
        cmp -s "$work/want" "$work/have" || { echo "배치 실패 — ${a}번 줄: 펼친 영역의 바이트가 자산과 다르다 (${id})"; exit 1; } ;;
      '') ;;
    esac
  done <<EOF
$recs
EOF
  [ "$n" -gt 0 ] || return 0
  tmp=$(mktemp "${screen}.XXXXXX") || { echo "visual-asset.sh place: 임시 파일을 만들 수 없다: $screen" >&2; exit 2; }
  if ! LC_ALL=C awk -v w="$work" '
      function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
      {
        t = trim($0)
        if (t ~ /^<!-- cc-asset:[a-z0-9-]+ -->$/) {
          id = t; sub(/^<!-- cc-asset:/, "", id); sub(/ -->$/, "", id)
          match($0, /^[ \t]*/); ind = substr($0, 1, RLENGTH)
          getline sha < (w "/s." id); close(w "/s." id)
          print ind "<!-- cc-asset:" id " 시작 sha256=" sha " -->"
          f = w "/r." id
          while ((getline l < f) > 0) print l
          close(f)
          print ind "<!-- cc-asset:" id " 끝 -->"
          next
        }
        print
      }
    ' "$screen" > "$tmp"; then
    rm -f "$tmp"; echo "visual-asset.sh place: 화면을 쓸 수 없다: $screen" >&2; exit 2
  fi
  chmod 644 "$tmp"
  mv -f "$tmp" "$screen" || { rm -f "$tmp"; echo "visual-asset.sh place: 화면을 바꿀 수 없다: $screen" >&2; exit 2; }
}

cmd_collapse() {
  [ $# -eq 2 ] || usage
  local screen=$1 out=$2 recs kind a b rest tmp spans=''
  [ -f "$screen" ] || { echo "visual-asset.sh collapse: 화면 파일이 없다: $screen" >&2; exit 2; }
  recs=$(regions "$screen")
  while IFS="$(printf '\t')" read -r kind a b rest; do
    case "$kind" in
      bad) echo "접기 실패 — ${a}번 줄: ${b}"; exit 1 ;;
    esac
  done <<EOF
$recs
EOF
  spans=$(printf '%s\n' "$recs" | awk -F '\t' '$1 == "region" { print $2 "\t" $3 "\t" $4 }')
  tmp=$(mktemp "${out}.XXXXXX" 2>/dev/null) || { echo "visual-asset.sh collapse: 출력 임시 파일을 만들 수 없다: $out" >&2; exit 2; }
  # The screen is read twice: a font block counts only when its closing line is
  # there, so the first reading finds the pairs and the second one prints.
  if ! printf '%s\n' "$spans" | LC_ALL=C awk -F '\t' '
      FNR == 1 { pass++ }
      pass == 1 { if ($1 != "") { s[$1] = $2; id[$1] = $3 }; next }
      pass == 2 {
        if (index($0, open ? "</style>" : "<style data-cc-fonts>") == 0) next
        t = $0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
        if (!open && t == "<style data-cc-fonts>") open = FNR
        else if (open && t == "</style>") { shut[open] = FNR; open = 0 }
        next
      }
      FNR < stop { next }
      FNR in shut { print; stop = shut[FNR]; next }
      skip { if (FNR == skip) skip = 0; next }
      FNR in s {
        match($0, /^[ \t]*/)
        print substr($0, 1, RLENGTH) "<!-- cc-asset:" id[FNR] " -->"
        skip = s[FNR]; next
      }
      { print }
    ' - "$screen" "$screen" > "$tmp"; then
    rm -f "$tmp"; echo "visual-asset.sh collapse: 출력을 쓸 수 없다: $out" >&2; exit 2
  fi
  mv -f "$tmp" "$out" || { rm -f "$tmp"; echo "visual-asset.sh collapse: 출력을 바꿀 수 없다: $out" >&2; exit 2; }
}

[ $# -ge 1 ] || usage
sub=$1
shift
case "$sub" in
  fetch) cmd_fetch "$@" ;;
  render) cmd_render "$@" ;;
  place) cmd_place "$@" ;;
  collapse) cmd_collapse "$@" ;;
  *) usage ;;
esac
