#!/usr/bin/env python3
"""Fetch, subset, place and hand over the web fonts of a design system.

    visual-fonts.py fetch    DIR [--repo ROOT] [--from PRIOR_DIR]
    visual-fonts.py place    SCREEN DIR
    visual-fonts.py css      DIR
    visual-fonts.py choices  DIR
    visual-fonts.py report   DIR
    visual-fonts.py original DIR --out OUT_DIR [--repo ROOT]

DIR is the design system directory: the author's `tokens.css` and `fonts.md`,
and what `fetch` writes beside them — `fonts.json`, `fonts/` and the
fingerprint line, the last line of `tokens.css`:

    /* cc-fonts sha256=<sha256 of the font block body> */

`fonts.md` holds one line per font file (one weight of one family):

    - <family> | <세리프|산세리프|고정폭|기타> | <100~900> | <보통|기울임> | <source> | <저자 선택|사람 지정>: <reason>

The source is `google`, `pretendard`, `레포:<path below the repository root>`,
`기기` (a device font, no file) or `없음` (a font a person named that no allowed
source has). Blank lines, lines that start with `#` and code fence lines are
skipped. A line of any other shape, or with no reason, is no choice and is
recorded in `missing`. A file with no choice line means no font was chosen.
Lines other than `기기` are at most four; a further one stays a choice and is
recorded in `missing`.

`fetch` never takes a URL from the author: it builds every URL itself and calls
curl only for one below the ALLOWED prefixes, with https only, no redirect, at
most 60 seconds and a size limit, and takes HTTP 200 alone. A google font is
taken when its license is found in the font repository, and is subset to the
KS X 1001 Hangul, printable ASCII and a fixed list of signs. A pretendard font is
the subset its publisher ships. A repository font is read only when its real
path is below ROOT, and is used with the license `확인 안 됨` when none is found.
Whether a subsetting tool works is decided by the subsetting call itself:
`pyftsubset`, then `python3 -m fontTools.subset`. When both fail, a repository
woff2 of at most 1 MiB is used as it is. Every other failure of one font is
recorded in `missing` with its reason, and the exit code stays 0. With `--from`,
a font whose choice is unchanged and whose files still have the recorded sha256
is copied from PRIOR_DIR (DIR itself is allowed) with no download. The
fingerprint line is written only when at least one font file is carried; a
fingerprint line the author wrote is always removed.

`place` puts the font block into SCREEN, replaces its content, or removes it
when no font file is carried:

    <style data-cc-fonts>
    @font-face{…}
    </style>

It goes after the `./support.js` script line of a Design Component screen, else
after the token block, else after the `<head>` line. A screen with no such
place prints `배치 실패 — <reason>` and exits 1 unwritten.

`css` prints the block body, `choices` one `<kind>\\t<family>` line per chosen
family (nothing when there is no `fonts.json`), and `report` the lines a person
has to see: `라이선스 확인 안 됨`, `예약 글꼴 이름`, `받지 못함` and `설치 안내`.

`original` puts the unsubset fonts and their license texts into OUT_DIR for an
app to carry. A font whose original cannot be had leaves no file there and
prints `원본 받지 못함\\t<family> <weight>\\t<reason>`; the subset file never
stands in for it. A google or repository font whose bytes are not the recorded
original is such a font, and so is every font when the record, the files of
`fonts/` and the fingerprint line of `tokens.css` do not agree.

Exit codes: 0 success (failures of single fonts included), 1 no place for the
block (`place`), 2 usage or input error.
"""

import argparse
import base64
import hashlib
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import urllib.parse
import zlib
from concurrent.futures import ThreadPoolExecutor

CSS2 = "https://fonts.googleapis.com/css2?"
GSTATIC = "https://fonts.gstatic.com/"
FONT_REPO = "https://raw.githubusercontent.com/google/fonts/"
PRETENDARD = "https://cdn.jsdelivr.net/gh/orioncactus/pretendard@v1.3.9/"
ALLOWED = (CSS2, GSTATIC, FONT_REPO, PRETENDARD)
URL_RE = re.compile(r"^[A-Za-z0-9:/?&=@;,+%._~-]+$")

MAX_SOURCE_BYTES = 32 * 1024 * 1024
MAX_FONT_BYTES = 1024 * 1024
MAX_TEXT_BYTES = 1024 * 1024
MAX_SECONDS = 60
SUBSET_SECONDS = 180
MAX_FILES = 4

KINDS = ("세리프", "산세리프", "고정폭", "기타")
STYLES = {"보통": "normal", "기울임": "italic"}
BY = ("저자 선택", "사람 지정")
REPO_PREFIX = "레포:"
WEIGHT_NAMES = {"100": "Thin", "200": "ExtraLight", "300": "Light", "400": "Regular",
                "500": "Medium", "600": "SemiBold", "700": "Bold", "800": "ExtraBold",
                "900": "Black"}
FAMILY_RE = re.compile(r"^(?=.*[A-Za-z0-9가-힣])[A-Za-z0-9가-힣 ._-]{1,64}$")
FONT_EXTS = (".ttf", ".otf", ".woff", ".woff2")
# The license directories of the font repository, in the order they are tried.
LICENSE_DIRS = (("ofl", "OFL.txt"), ("apache", "LICENSE.txt"), ("ufl", "UFL.txt"))
LICENSE_PREFIXES = ("OFL", "LICENSE", "COPYING", "UFL")
UNCONFIRMED = "확인 안 됨"

SUBSET_OURS, SUBSET_SHIPPED, SUBSET_NONE = "상용 한글", "배포된 서브셋", "원본 그대로"
R_TOOL = "줄이는 도구를 쓸 수 없음"
INSTALL = "pip install fonttools brotli"

BLOCK_OPEN = b"<style data-cc-fonts>"
TOKENS_OPEN = b"<style data-cc-tokens>"
BLOCK_CLOSE = b"</style>"
FINGERPRINT_RE = re.compile(rb"^/\* cc-fonts sha256=([0-9a-f]{64}) \*/$")
FINGERPRINT_LINE_RE = re.compile(rb"^/\*\s*cc-fonts\b[^*]*\*/$")
SHA_RE = re.compile(r"^[0-9a-f]{64}$")
FILE_RE = re.compile(r"^fonts/[^/\\.\x00-\x1f][^/\\\x00-\x1f]*$")
OWN_FILE_RE = re.compile(r"^.+-(?:[1-9]00(?:-italic)?-[0-9a-f]{12}\.woff2|LICENSE-[0-9a-f]{12}\.txt)$")

HANGUL = bytes(b for hi in range(0xB0, 0xC9) for lo in range(0xA1, 0xFF)
               for b in (hi, lo)).decode("euc_kr")
SIGNS = "\u00a0·…–—“”‘’「」『』〈〉《》₩€×÷→←↑↓•※°±©®™"
CHARACTERS = "".join(chr(c) for c in range(0x20, 0x7F)) + SIGNS + HANGUL


class InputError(Exception):
    pass


class FontError(Exception):
    """One font cannot be had; the message is the recorded reason."""


class PlaceError(Exception):
    pass


def clean(text):
    return " ".join(str(text).split())


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def read_bytes(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError as exc:
        raise InputError(f"{path}: 읽을 수 없음 ({exc.__class__.__name__})")


def write_atomic(path, data):
    """Write through a temporary file of the same directory; the mode of a file
    already there is kept, and equal bytes are not written again."""
    mode = 0o644
    try:
        if os.path.isfile(path):
            with open(path, "rb") as f:
                if f.read() == data:
                    return
            mode = os.stat(path).st_mode & 0o7777
        fd, tmp = tempfile.mkstemp(prefix=".cc-fonts.", dir=os.path.dirname(path) or ".")
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(data)
            os.chmod(tmp, mode)
            os.replace(tmp, path)
        except BaseException:
            os.unlink(tmp)
            raise
    except OSError as exc:
        raise InputError(f"{path}: 쓸 수 없음 ({exc.__class__.__name__})")


def need_dir(path):
    if not os.path.isdir(path):
        raise InputError(f"{path}: 디렉터리가 없음")
    return path


# --- choices ---------------------------------------------------------------

def parse_choices(text):
    """(choices, wanted, missing): every valid choice, the ones to fetch, and
    the records of the lines that are no choice or fetch nothing."""
    choices, wanted, missing, seen, files = [], [], [], set(), 0

    def miss(family, weight, style, source, reason):
        missing.append({"family": clean(family)[:64], "weight": clean(weight)[:16], "style": style,
                        "source": clean(source), "reason": clean(reason)})

    for line in text.splitlines():
        if not line.strip() or line.startswith(("#", "```", "~~~")):
            continue
        if not line.startswith("- "):
            miss(line, "", "normal", "", "줄 형식이 틀림 — 목록 줄이 아님")
            continue
        cells = [c.strip() for c in line[2:].split("|", 5)]
        if len(cells) != 6:
            miss(cells[0], "", "normal", "", "줄 형식이 틀림 — 칸이 여섯이 아님")
            continue
        family, kind, weight, style, source, why = cells
        by, colon, reason = why.partition(":")
        by, reason = by.strip(), reason.strip()
        problem = None
        if not FAMILY_RE.match(family):
            problem = "줄 형식이 틀림 — 계열 이름"
        elif kind not in KINDS:
            problem = "줄 형식이 틀림 — 종류"
        elif weight not in WEIGHT_NAMES:
            problem = "줄 형식이 틀림 — 굵기"
        elif style not in STYLES:
            problem = "줄 형식이 틀림 — 기울기"
        elif source not in ("google", "pretendard", "기기", "없음") \
                and not (source.startswith(REPO_PREFIX) and source[len(REPO_PREFIX):].strip()):
            problem = f"허용하지 않은 출처 — {source}"
        elif by not in BY or not colon:
            problem = "줄 형식이 틀림 — 고른 쪽"
        elif not reason:
            problem = "근거가 없음"
        css_style = STYLES.get(style, "normal")
        key = (family.lower(), weight, css_style)
        if problem is None and key in seen:
            problem = "같은 글꼴이 이미 있음"
        if problem:
            miss(family, weight, css_style, source, problem)
            continue
        seen.add(key)
        choice = {"family": family, "kind": kind, "weight": weight, "style": css_style,
                  "source": source, "by": by, "reason": clean(reason)}
        choices.append(choice)
        if source == "기기":
            continue
        files += 1
        if files > MAX_FILES:
            miss(family, weight, css_style, source, f"파일 {MAX_FILES}개를 넘음")
        elif source == "없음":
            miss(family, weight, css_style, source, "허용한 출처에 없음")
        else:
            wanted.append(choice)
    return choices, wanted, missing


# --- record ----------------------------------------------------------------

def load_record(directory):
    """The checked `fonts.json` of a directory, or None when there is none."""
    path = os.path.join(directory, "fonts.json")
    if not os.path.lexists(path):
        return None
    try:
        record = json.loads(read_bytes(path).decode("utf-8"))
    except (ValueError, RecursionError):
        raise InputError(f"{path}: JSON 이 아님")

    def bad(what):
        raise InputError(f"{path}: 형식이 틀림 — {what}")

    def strings(item, keys):
        return isinstance(item, dict) and all(isinstance(item.get(k), str) for k in keys)

    if not isinstance(record, dict) or record.get("version") != 1:
        bad("version")
    for part in ("choices", "fonts", "missing"):
        if not isinstance(record.get(part), list):
            bad(part)
    for c in record["choices"]:
        if not strings(c, ("family", "kind", "weight", "style", "source")) \
                or not FAMILY_RE.match(c["family"]) or c["kind"] not in KINDS:
            bad("choices")
    for f in record["fonts"]:
        if not strings(f, ("family", "weight", "style", "file", "sha256", "source", "license")) \
                or not FAMILY_RE.match(f["family"]) or f["weight"] not in WEIGHT_NAMES \
                or f["style"] not in STYLES.values() or not FILE_RE.match(f["file"]) \
                or not SHA_RE.match(f["sha256"]):
            bad("fonts")
        if ("licenseFile" in f or "licenseSha256" in f) \
                and not (strings(f, ("licenseFile", "licenseSha256")) and FILE_RE.match(f["licenseFile"])
                         and SHA_RE.match(f["licenseSha256"])):
            bad("fonts")
    for m in record["missing"]:
        if not strings(m, ("family", "weight", "reason")):
            bad("missing")
    return record


def recorded_bytes(directory, name, digest):
    data = read_bytes(os.path.join(directory, name))
    if sha256(data) != digest:
        raise InputError(f"{os.path.join(directory, name)}: sha256 이 fonts.json 의 기록과 다름")
    return data


def block_body(directory, record=None):
    """The bytes between the opening and closing line of the font block."""
    if record is None:
        record = load_record(directory)
    out = []
    for f in record["fonts"] if record else ():
        data = base64.b64encode(recorded_bytes(directory, f["file"], f["sha256"])).decode("ascii")
        out.append(f'@font-face{{font-family:"{f["family"]}";font-weight:{f["weight"]};'
                   f'font-style:{f["style"]};font-display:block;'
                   f'src:url(data:font/woff2;base64,{data}) format("woff2")}}\n')
    return "".join(out).encode("utf-8")


def fingerprint_of(css):
    """The sha256 the last line of tokens.css carries, or None."""
    lines = css.rstrip(b"\r\n").split(b"\n")
    m = FINGERPRINT_RE.match(lines[-1].rstrip(b"\r"))
    return m.group(1).decode("ascii") if m else None


def checked_record(directory, css):
    """The record of a directory whose font files, license texts and tokens.css
    fingerprint line agree; None when it carries no record and no line."""
    record = load_record(directory)
    mark = fingerprint_of(css)
    if record is None:
        if mark:
            raise InputError("tokens.css 에 글꼴 지문 줄이 있는데 fonts.json 이 없음")
        return None
    body = block_body(directory, record)
    for f in record["fonts"]:
        if "licenseFile" in f:
            recorded_bytes(directory, f["licenseFile"], f["licenseSha256"])
    if mark != (sha256(body) if record["fonts"] else None):
        raise InputError("tokens.css 의 글꼴 지문 줄이 글꼴 파일과 맞지 않음")
    return record


# --- download --------------------------------------------------------------

def download(url, limit):
    if not url.startswith(ALLOWED) or not URL_RE.match(url) \
            or re.search(r"/\.{1,2}(?:/|$|\?)|%2e", url, re.I):
        raise FontError("허용하지 않은 주소")
    with tempfile.TemporaryDirectory(prefix="visual-fonts.") as work:
        out = os.path.join(work, "body")
        try:
            run = subprocess.run(
                ["curl", "-sS", "--proto", "=https", "--max-redirs", "0",
                 "--max-time", str(MAX_SECONDS), "--max-filesize", str(limit),
                 "-o", out, "-w", "%{http_code}", url],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                timeout=MAX_SECONDS + 30)
        except subprocess.TimeoutExpired:
            raise FontError(f"시간 초과 ({MAX_SECONDS}초)")
        except OSError:
            raise FontError("curl 을 실행할 수 없음")
        if run.returncode == 28:
            raise FontError(f"시간 초과 ({MAX_SECONDS}초)")
        if run.returncode == 63:
            raise FontError(f"크기가 {limit}바이트를 넘음")
        if run.returncode != 0:
            raise FontError(f"받기 실패 (curl 종료 {run.returncode})")
        code = run.stdout.decode("ascii", "replace").strip()
        if code != "200":
            raise FontError(f"HTTP {code}")
        try:
            size = os.path.getsize(out)
            if size > limit:
                raise FontError(f"크기가 {limit}바이트를 넘음")
            with open(out, "rb") as f:
                data = f.read()
        except OSError:
            data = b""
    if not data:
        raise FontError("빈 응답")
    return data


# --- license reading -------------------------------------------------------

def license_head(text):
    """The copyright paragraph a license text opens with. An OFL text names its
    reserved names there, before `This Font Software is licensed under`; its
    body only defines the term. A text without that sentence gives the one of
    its first three paragraphs that starts with a copyright mark."""
    text = text.replace("\r\n", "\n").replace("\r", "\n").lstrip("\ufeff\n \t")
    m = re.search(r"This\s+Font\s+Software\s+is\s+licensed\s+under", text, re.I)
    if m:
        return text[:m.start()]
    for paragraph in re.split(r"\n[ \t]*\n", text, maxsplit=3)[:3]:
        if re.match(r"\s*(?:copyright|©|\(c\))", paragraph, re.I):
            return paragraph
    return ""


def copyright_of(head):
    lines = [l.strip() for l in head.split("\n") if l.strip()]
    return clean(" ".join(lines))


def reserved_names(*texts):
    names = []
    for text in texts:
        for m in re.finditer(r"Reserved\s+Font\s+Names?\s*:?\s+([^\n]+?)(?=[\s,]*(?:Copyright\b|\n|$))", text, re.I):
            rest = m.group(1)
            quoted = re.findall(r"[\"“'‘]([^\"”'’\n]+)[\"”'’]", rest)
            found = quoted or [re.split(r"\.(?:\s|$)|[;(]", rest, maxsplit=1)[0]]
            for name in found:
                name = clean(name).strip(" .,;:\"'“”‘’")
                if name and name not in names:
                    names.append(name)
    return ", ".join(names)


def license_kind(text):
    low = text.lower()
    if "sil open font license" in low or "scripts.sil.org/ofl" in low or "openfontlicense.org" in low:
        return "OFL"
    if "apache license" in low or "apache.org/licenses/license-2.0" in low:
        return "APACHE2"
    if "ubuntu font licence" in low or "ubuntu font license" in low:
        return "UFL"
    if "permission is hereby granted, free of charge" in low or "mit license" in low:
        return "MIT"
    return ""


def pb_strings(text, key):
    """The values of a string field of a text-format protocol buffer."""
    def unescape(m):
        if m.group(1):
            return bytes([int(m.group(1), 8) & 255])
        return {b"n": b"\n", b"t": b"\t"}.get(m.group(2), m.group(2))

    return [re.sub(rb"\\(?:([0-7]{1,3})|(.))", unescape, raw.encode("utf-8")).decode("utf-8", "replace")
            for raw in re.findall(r"^\s*" + key + r":\s*\"((?:[^\"\\]|\\.)*)\"", text, re.M)]


def name_table(data):
    """{name id: text} of a ttf, otf or woff file; empty when it cannot be read."""
    try:
        table = None
        if data[:4] == b"wOFF":
            for i in range(struct.unpack(">H", data[12:14])[0]):
                tag, off, comp, orig = struct.unpack(">4sLLL", data[44 + i * 20:60 + i * 20])
                if tag == b"name" and orig <= MAX_TEXT_BYTES:
                    table = data[off:off + comp]
                    if comp < orig:
                        table = zlib.decompressobj().decompress(table, orig)
        else:
            for i in range(struct.unpack(">H", data[4:6])[0]):
                tag, _, off, length = struct.unpack(">4sLLL", data[12 + i * 16:28 + i * 16])
                if tag == b"name":
                    table = data[off:off + length]
        if not table:
            return {}
        _, count, start = struct.unpack(">HHH", table[:6])
        names = {}
        for i in range(count):
            platform, _, lang, name_id, length, off = struct.unpack(">6H", table[6 + i * 12:18 + i * 12])
            raw = table[start + off:start + off + length]
            text = raw.decode("mac_roman" if platform == 1 else "utf-16-be", "replace")
            rank = 0 if platform == 3 and lang == 0x409 else 1 if platform != 1 else 2
            if text.strip() and (name_id not in names or rank < names[name_id][0]):
                names[name_id] = (rank, text)
        return {k: v[1] for k, v in names.items()}
    except (struct.error, zlib.error, ValueError, IndexError):
        return {}


# --- subsetting ------------------------------------------------------------

def check_woff2(data):
    if data[:4] != b"wOF2":
        raise FontError("결과가 woff2 가 아님")
    if len(data) > MAX_FONT_BYTES:
        raise FontError(f"화면에 넣는 파일이 {MAX_FONT_BYTES}바이트를 넘음")
    return data


def subset(source, ext):
    """The source font subset to CHARACTERS as woff2 bytes. The tools run in an
    empty directory of their own, so `python3 -m` imports nothing beside the
    font it was given."""
    last = "실행하지 못함"
    with tempfile.TemporaryDirectory(prefix="visual-fonts.") as work:
        given, empty = os.path.join(work, "in"), os.path.join(work, "cwd")
        os.mkdir(given)
        os.mkdir(empty)
        font, chars, out = (os.path.join(given, "font" + ext), os.path.join(given, "unicodes.txt"),
                            os.path.join(given, "out.woff2"))
        with open(font, "wb") as f:
            f.write(source)
        with open(chars, "w", encoding="ascii") as f:
            f.write("".join(f"U+{ord(c):04X}\n" for c in CHARACTERS))
        for tool in (["pyftsubset"], ["python3", "-m", "fontTools.subset"]):
            if os.path.exists(out):
                os.unlink(out)
            try:
                run = subprocess.run(
                    tool + [font, f"--unicodes-file={chars}", "--flavor=woff2", f"--output-file={out}"],
                    cwd=empty, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                    stderr=subprocess.PIPE, timeout=SUBSET_SECONDS)
            except subprocess.TimeoutExpired:
                last = f"{tool[0]}: 시간 초과 ({SUBSET_SECONDS}초)"
                continue
            except OSError as exc:
                last = f"{tool[0]}: {exc.strerror or exc.__class__.__name__}"
                continue
            data = b""
            if run.returncode == 0 and os.path.isfile(out):
                with open(out, "rb") as f:
                    data = f.read()
            if data[:4] == b"wOF2":
                return data
            errors = [l for l in run.stderr.decode("utf-8", "replace").splitlines() if l.strip()]
            last = clean(errors[-1])[:300] if errors else f"{tool[0]}: 종료 {run.returncode}"
    raise FontError(f"{R_TOOL} — {last}")


# --- sources ---------------------------------------------------------------

def file_slug(family):
    return family.lower().replace(" ", "-").lstrip(".-")


def file_stem(font):
    return f"{file_slug(font['family'])}-{font['weight']}" + ("-italic" if font["style"] == "italic" else "")


def finish(choice, data, source, how, license_, text, copyright_, where):
    """(record, {file name: bytes}) of one carried font."""
    check_woff2(data)
    digest = sha256(data)
    record = {"family": choice["family"], "weight": choice["weight"], "style": choice["style"],
              "file": f"fonts/{file_stem(choice)}-{digest[:12]}.woff2", "sha256": digest,
              "bytes": len(data), "source": choice["source"]}
    record.update({k: v for k, v in where.items() if k != "licenseUrl"})
    record["sourceSha256"] = sha256(source)
    record["license"] = license_
    files = {record["file"]: data}
    head = ""
    if text is not None:
        head = license_head(text.decode("utf-8", "replace"))
        if "licenseUrl" in where:
            record["licenseUrl"] = where["licenseUrl"]
        record["licenseSha256"] = sha256(text)
        record["licenseFile"] = f"fonts/{file_slug(choice['family'])}-LICENSE-{record['licenseSha256'][:12]}.txt"
        files[record["licenseFile"]] = text
    record["copyright"] = clean(copyright_) or copyright_of(head)
    record["reservedName"] = reserved_names(copyright_, head)
    record["subset"] = how
    return record, files


def fetch_google(choice):
    family, weight, italic = choice["family"], choice["weight"], choice["style"] == "italic"
    font_id = re.sub(r"[^a-z0-9]", "", family.lower())
    if not font_id or re.search(r"[가-힣]", family):
        raise FontError("google 의 계열 이름은 영문이어야 함")
    failure = None
    for directory, text_name in LICENSE_DIRS:
        base = f"{FONT_REPO}main/{directory}/{font_id}/"
        try:
            meta = download(base + "METADATA.pb", MAX_TEXT_BYTES).decode("utf-8", "replace")
            break
        except FontError as exc:
            if str(exc) != "HTTP 404":
                failure = str(exc)
    else:
        raise FontError(f"라이선스를 확인하지 못함 — {failure or 'HTTP 404'}")
    kinds = pb_strings(meta, "license")
    if not kinds or not kinds[0].strip():
        raise FontError("라이선스를 확인하지 못함 — METADATA.pb 에 license 가 없음")
    copyright_ = ""
    for block in re.findall(r"^fonts\s*\{(.*?)^\}", meta, re.M | re.S):
        found = pb_strings(block, "copyright")
        exact = re.search(r"^\s*weight:\s*" + weight + r"\s*$", block, re.M) \
            and (pb_strings(block, "style") or ["normal"])[0] == choice["style"]
        if found and (exact or not copyright_):
            copyright_ = found[0]
            if exact:
                break
    try:
        text = download(base + text_name, MAX_TEXT_BYTES)
    except FontError as exc:
        raise FontError(f"라이선스 전문을 받지 못함 — {exc}")
    axis = f":ital,wght@1,{weight}" if italic else f":wght@{weight}"
    css = download(CSS2 + "family=" + urllib.parse.quote_plus(family) + axis, MAX_TEXT_BYTES)
    urls = re.findall(r"url\(\s*[\"']?([^\"')\s]+)", css.decode("utf-8", "replace"))
    if len(urls) != 1 or not urls[0].startswith(GSTATIC):
        raise FontError("css2 응답이 글꼴 주소 하나를 주지 않음")
    source = download(urls[0], MAX_SOURCE_BYTES)
    return finish(choice, subset(source, url_ext(urls[0])), source, SUBSET_OURS, clean(kinds[0]), text,
                  copyright_, {"url": urls[0], "licenseUrl": base + text_name})


def url_ext(url):
    ext = os.path.splitext(urllib.parse.urlsplit(url).path)[1].lower()
    return ext if ext in FONT_EXTS else ".ttf"


def fetch_pretendard(choice):
    if choice["family"].lower() != "pretendard":
        raise FontError("pretendard 출처의 계열은 Pretendard 하나임")
    if choice["style"] == "italic":
        raise FontError("pretendard 에는 기울임 파일이 없음")
    url = (f"{PRETENDARD}packages/pretendard/dist/web/static/woff2-subset/"
           f"Pretendard-{WEIGHT_NAMES[choice['weight']]}.subset.woff2")
    try:
        text = download(PRETENDARD + "LICENSE", MAX_TEXT_BYTES)
    except FontError as exc:
        raise FontError(f"라이선스 전문을 받지 못함 — {exc}")
    data = download(url, MAX_FONT_BYTES)
    return finish(choice, data, data, SUBSET_SHIPPED, "OFL", text, "",
                  {"url": url, "licenseUrl": PRETENDARD + "LICENSE"})


def repo_font(root, path):
    """(real path, bytes) of a font file below the repository root."""
    if not root:
        raise FontError("레포 루트 없음")
    root = os.path.realpath(root)
    real = os.path.realpath(os.path.join(root, path))
    if not real.startswith(root.rstrip(os.sep) + os.sep):
        raise FontError("레포 밖을 가리키는 경로")
    if not real.lower().endswith(FONT_EXTS):
        raise FontError("ttf·otf·woff·woff2 가 아님")
    try:
        if not os.path.isfile(real):
            raise FontError("레포에 그 파일이 없음")
        if os.path.getsize(real) > MAX_SOURCE_BYTES:
            raise FontError(f"크기가 {MAX_SOURCE_BYTES}바이트를 넘음")
        with open(real, "rb") as f:
            return real, f.read()
    except OSError as exc:
        raise FontError(f"읽을 수 없음 ({exc.__class__.__name__})")


def repo_license(root, real):
    """(file name, bytes) of the license file beside the font or one directory
    up. The repository root is left out: its license is the project's own."""
    root = os.path.realpath(root)
    here = os.path.dirname(real)
    for directory in (here, os.path.dirname(here)):
        if not directory.startswith(root.rstrip(os.sep) + os.sep):
            break
        try:
            names = sorted(os.listdir(directory))
        except OSError:
            continue
        for prefix in LICENSE_PREFIXES:
            for name in names:
                path = os.path.realpath(os.path.join(directory, name))
                if not name.upper().startswith(prefix) or name.lower().endswith(FONT_EXTS) \
                        or not path.startswith(root.rstrip(os.sep) + os.sep) or not os.path.isfile(path):
                    continue
                try:
                    with open(path, "rb") as f:
                        data = f.read(MAX_TEXT_BYTES + 1)
                except OSError:
                    continue
                if data.strip() and len(data) <= MAX_TEXT_BYTES:
                    return name, data
    return None


def fetch_repo(choice, root):
    path = choice["source"][len(REPO_PREFIX):].strip()
    real, source = repo_font(root, path)
    ext = os.path.splitext(real)[1].lower()
    names = {} if ext == ".woff2" else name_table(source)
    found = repo_license(root, real)
    if found:
        license_ = license_kind(found[1].decode("utf-8", "replace")) or clean(found[0])
    else:
        described = clean(names.get(13, "") + " " + names.get(14, ""))
        license_ = license_kind(described) or described[:200] or UNCONFIRMED
    try:
        data, how = subset(source, ext), SUBSET_OURS
    except FontError:
        if ext != ".woff2" or len(source) > MAX_FONT_BYTES or source[:4] != b"wOF2":
            raise
        data, how = source, SUBSET_NONE
    return finish(choice, data, source, how, license_, found[1] if found else None,
                  names.get(0, ""), {"path": path})


def prior_fonts(directory):
    """{choice key: (record, files)} of the fonts whose files are intact."""
    try:
        record = load_record(directory)
    except InputError:
        return {}
    out = {}
    for f in record["fonts"] if record else ():
        try:
            files = {f["file"]: recorded_bytes(directory, f["file"], f["sha256"])}
            if "licenseFile" in f:
                files[f["licenseFile"]] = recorded_bytes(directory, f["licenseFile"], f["licenseSha256"])
            check_woff2(files[f["file"]])
        except (InputError, FontError):
            continue
        out[(f["family"], f["weight"], f["style"], f["source"])] = (f, files)
    return out


# --- subcommands -----------------------------------------------------------

def cmd_fetch(args):
    need_dir(args.dir)
    css_path, md_path = os.path.join(args.dir, "tokens.css"), os.path.join(args.dir, "fonts.md")
    for path in (css_path, md_path):
        if not os.path.isfile(path):
            raise InputError(f"{path}: 파일이 없음")
    for given in (args.repo, args.prior):
        if given is not None:
            need_dir(given)
    css = read_bytes(css_path)
    try:
        text = read_bytes(md_path).decode("utf-8-sig")
    except UnicodeDecodeError:
        raise InputError(f"{md_path}: UTF-8 이 아님")
    prior = prior_fonts(args.prior) if args.prior else {}
    choices, wanted, missing = parse_choices(text)

    def one(choice):
        kept = prior.get((choice["family"], choice["weight"], choice["style"], choice["source"]))
        if kept:
            return kept
        try:
            if choice["source"] == "google":
                return fetch_google(choice)
            if choice["source"] == "pretendard":
                return fetch_pretendard(choice)
            return fetch_repo(choice, args.repo)
        except FontError as exc:
            return {k: choice[k] for k in ("family", "weight", "style", "source")}, str(exc)

    fonts, files = [], {}
    with ThreadPoolExecutor(MAX_FILES) as pool:
        for record, got in pool.map(one, wanted):
            if isinstance(got, dict):
                fonts.append(record)
                files.update(got)
            else:
                missing.append(dict(record, reason=clean(got)))

    if files:
        try:
            os.makedirs(os.path.join(args.dir, "fonts"), exist_ok=True)
        except OSError as exc:
            raise InputError(f"{args.dir}/fonts: 만들 수 없음 ({exc.__class__.__name__})")
    for name, data in files.items():
        write_atomic(os.path.join(args.dir, name), data)
    record = {"version": 1, "choices": choices, "fonts": fonts, "missing": missing}
    write_atomic(os.path.join(args.dir, "fonts.json"),
                 (json.dumps(record, ensure_ascii=False, indent=2) + "\n").encode("utf-8"))
    css = b"".join(l for l in css.splitlines(keepends=True) if not FINGERPRINT_LINE_RE.match(l.strip()))
    if fonts:
        if css and not css.endswith(b"\n"):
            css += b"\n"
        css += b"/* cc-fonts sha256=" + sha256(block_body(args.dir, record)).encode("ascii") + b" */\n"
    write_atomic(css_path, css)

    folder = os.path.join(args.dir, "fonts")
    if os.path.isdir(folder):
        for name in os.listdir(folder):
            if OWN_FILE_RE.match(name) and f"fonts/{name}" not in files:
                try:
                    os.unlink(os.path.join(folder, name))
                except OSError as exc:
                    raise InputError(f"{folder}/{name}: 지울 수 없음 ({exc.__class__.__name__})")
    return 0


def blocks(lines, opening):
    """([(open index, close index)], index of an opening line never closed)."""
    found, start = [], None
    for i, line in enumerate(lines):
        text = line.strip()
        if start is None:
            if text == opening:
                start = i
        elif text == BLOCK_CLOSE:
            found.append((start, i))
            start = None
    return found, start


def block_place(lines):
    """The index a new font block goes to."""
    if any(re.search(rb"<x-dc(?:[\s/>]|$)", l, re.I) for l in lines):
        for i, line in enumerate(lines):
            if re.search(rb"<script\b[^>]*\ssrc\s*=\s*[\"']?\./support\.js", line, re.I):
                for j in range(i, len(lines)):
                    if re.search(rb"</script\s*>\s*$", lines[j], re.I):
                        return j + 1
                break
    found, _ = blocks(lines, TOKENS_OPEN)
    if found:
        return found[0][1] + 1
    for i, line in enumerate(lines):
        if re.search(rb"<head(?:\s[^>]*)?>\s*$", line, re.I):
            return i + 1
    raise PlaceError("글꼴 블록을 넣을 자리가 없음 (토큰 블록도 <head> 줄도 없다)")


def cmd_place(args):
    if not os.path.isfile(args.screen):
        raise InputError(f"{args.screen}: 화면 파일이 없음")
    need_dir(args.dir)
    body = block_body(args.dir)
    screen = read_bytes(args.screen)
    lines = re.findall(rb"[^\n]*\n|[^\n]+", screen)
    found, unclosed = blocks(lines, BLOCK_OPEN)
    try:
        if body and unclosed is not None:
            raise PlaceError(f"{unclosed + 1}번 줄: 글꼴 블록의 닫는 줄이 없음")
        for n, (start, end) in reversed(list(enumerate(found))):
            if body and n == 0:
                lines[start + 1:end] = [body]
            else:
                del lines[start:end + 1]
        if body and not found:
            at = block_place(lines)
            if not lines[at - 1].endswith(b"\n"):
                lines[at - 1] += b"\n"
            lines[at:at] = [BLOCK_OPEN + b"\n", body, BLOCK_CLOSE + b"\n"]
    except PlaceError as exc:
        print(f"배치 실패 — {exc}")
        return 1
    write_atomic(args.screen, b"".join(lines))
    return 0


def cmd_css(args):
    sys.stdout.write(block_body(need_dir(args.dir)).decode("utf-8"))
    return 0


def cmd_choices(args):
    record = load_record(need_dir(args.dir))
    seen = []
    for c in record["choices"] if record else ():
        line = f"{c['kind']}\t{c['family']}"
        if line not in seen:
            seen.append(line)
            print(line)
    return 0


def cmd_report(args):
    record = load_record(need_dir(args.dir)) or {"fonts": [], "missing": []}
    for f in record["fonts"]:
        if f["license"] == UNCONFIRMED:
            print(f"라이선스 확인 안 됨\t{f['family']} {f['weight']}\t{clean(f.get('path', f['file']))}")
    for f in record["fonts"]:
        if clean(f.get("reservedName", "")):
            print(f"예약 글꼴 이름\t{f['family']} {f['weight']}\t{clean(f['reservedName'])}")
    for m in record["missing"]:
        print(f"받지 못함\t{clean(m['family'] + ' ' + m['weight'])}\t{clean(m['reason'])}")
    if any(m["reason"].startswith(R_TOOL) for m in record["missing"]):
        print(f"설치 안내\t{INSTALL}")
    return 0


def original_of(font, root):
    """(extension, bytes) of the unsubset font."""
    if font["source"] == "google":
        url = font.get("url")
        if not isinstance(url, str) or not url.startswith(GSTATIC):
            raise FontError("허용하지 않은 주소")
        data = download(url, MAX_SOURCE_BYTES)
        if sha256(data) != font.get("sourceSha256"):
            raise FontError("받은 파일이 기록한 원본과 다름")
        return url_ext(url), data
    if font["source"] == "pretendard":
        data = download(f"{PRETENDARD}packages/pretendard/dist/web/static/woff2/"
                        f"Pretendard-{WEIGHT_NAMES[font['weight']]}.woff2", MAX_SOURCE_BYTES)
        if data[:4] != b"wOF2":
            raise FontError("받은 파일이 woff2 가 아님")
        return ".woff2", data
    path = font.get("path")
    if not isinstance(path, str) or not path:
        raise FontError("기록에 레포 경로가 없음")
    real, data = repo_font(root, path)
    if sha256(data) != font.get("sourceSha256"):
        raise FontError("레포의 파일이 기록한 원본과 다름")
    return os.path.splitext(real)[1].lower(), data


def cmd_original(args):
    record = load_record(need_dir(args.dir))
    if args.repo is not None:
        need_dir(args.repo)
    if os.path.lexists(args.out) and not os.path.isdir(args.out):
        raise InputError(f"{args.out}: 디렉터리가 아님")
    fonts = record["fonts"] if record else []
    if fonts:
        css = read_bytes(os.path.join(args.dir, "tokens.css"))
        try:
            matches = fingerprint_of(css) == sha256(block_body(args.dir, record))
        except InputError:
            matches = False
        if not matches:
            for font in fonts:
                print(f"원본 받지 못함\t{font['family']} {font['weight']}\t글꼴 기록이 tokens.css 의 지문과 맞지 않음")
            return 0

    def one(font):
        try:
            ext, data = original_of(font, args.repo)
            files = {file_stem(font) + ext: data}
            if "licenseFile" in font:
                try:
                    files[os.path.basename(font["licenseFile"])] = \
                        recorded_bytes(args.dir, font["licenseFile"], font["licenseSha256"])
                except InputError:
                    raise FontError("라이선스 전문 파일이 없거나 기록과 다름")
            return font, files
        except FontError as exc:
            return font, str(exc)

    with ThreadPoolExecutor(MAX_FILES) as pool:
        results = list(pool.map(one, fonts))
    for font, got in results:
        if isinstance(got, str):
            print(f"원본 받지 못함\t{font['family']} {font['weight']}\t{clean(got)}")
            continue
        try:
            os.makedirs(args.out, exist_ok=True)
        except OSError as exc:
            raise InputError(f"{args.out}: 만들 수 없음 ({exc.__class__.__name__})")
        for name, data in got.items():
            write_atomic(os.path.join(args.out, name), data)
    return 0


def main(argv):
    p = argparse.ArgumentParser(prog="visual-fonts.py", description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    for name in ("fetch", "place", "css", "choices", "report", "original"):
        sp = sub.add_parser(name)
        if name == "place":
            sp.add_argument("screen")
        sp.add_argument("dir")
        if name in ("fetch", "original"):
            sp.add_argument("--repo")
        if name == "fetch":
            sp.add_argument("--from", dest="prior")
        if name == "original":
            sp.add_argument("--out", required=True)
    args = p.parse_args(argv)
    # The output is UTF-8 whatever the locale: a stage may run with LC_ALL=C.
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8", errors="backslashreplace")
    try:
        return {"fetch": cmd_fetch, "place": cmd_place, "css": cmd_css, "choices": cmd_choices,
                "report": cmd_report, "original": cmd_original}[args.cmd](args)
    except InputError as exc:
        print(f"visual-fonts: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
