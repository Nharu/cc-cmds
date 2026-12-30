#!/bin/sh
''':'
# The first lines are read by sh, so a host without python3 gets the declared
# downgrade line instead of an interpreter error. Python reads them as a string.
if ! command -v python3 >/dev/null 2>&1; then
  case "${1:-}" in
    frames|compare) echo "비교 안 함 — python3 없음"; exit 1 ;;
    *) echo "visual-motion: python3 이 없다" >&2; exit 2 ;;
  esac
fi
exec python3 -I "$0" "$@"
'''
# Check, tabulate, play and compare the motion spec a visual screen carries.
#
#   visual-motion.py check   SCREEN... --tokens TOKENS_CSS [--require]
#   visual-motion.py system  TOKENS_CSS TOKENS_MD [--require]
#   visual-motion.py table   SCREEN...
#   visual-motion.py frames  SCREEN --out DIR [--size WxH] [--runtime SUPPORT_JS]
#   visual-motion.py compare SCREEN --root BUILD --map JSON --out DIR [--size WxH]
#
# The spec is the one `<script type="application/json" data-cc-motion>` block in
# the screen's head; moving elements carry `data-motion="<id> ..."` and the
# elements that start a motion `data-motion-trigger="<id> ..."`.
#
# `check` and `system` print one finding per line as
# `<rule id> <file>:<line> <text>`, the form `visual-check.sh scan` prints, so
# `visual-check.sh scan-new` can compare two outputs. No text holds a line
# number, so a finding that only moved keeps its text.
#   motion-spec     no block (only with --require), two or more, a malformed
#                   one, a mark without an item or an item without its mark, a
#                   transition or animation of an element without data-motion
#   motion-reduced  no disposition, `유지` on a large move, a zoom, a rotation,
#                   a scroll-linked motion or a 연출, or no
#                   `@media (prefers-reduced-motion: reduce)` rule for the element
#   motion-token    a value where the design system has motion tokens, a token
#                   name that does not exist, a colour that is not a token
#   motion-code     behaviour code or a hole outside the allowed form
#   motion-system   (`system`) no duration or easing token, a missing
#                   `### 모션` or `### 동작 줄이기` section, a token and its
#                   section line that disagree, a reduced-motion wrapper in
#                   tokens.css
# A screen without a block has no finding unless --require is given. `system`
# reports what is absent only with --require, so a design system made before
# motion tokens existed stays clean.
#
# `table` prints the spec as Markdown, or `모션 명세 없음` for a screen without
# a block.
#
# `frames` copies the screen, the assets it calls by relative path and the
# --runtime file (as ./support.js) into a temporary directory and plays each
# motion there; `compare` plays the build under --root, served on a loopback
# port, at the paths and selectors of --map. Both open the page with the
# animation clock at rate 0, start the motion with real input (or, when the
# trigger has `set`, by writing that attribute), read the animations and put
# them at the start, the middle and the end. They print
#   대조\t<screen id>\t<motion id>\t<일치|어긋남|확인 못함>\t<reason>
#   장면\t<png path>
# with scenes named `<screen id>.<motion id>.<1-시작|2-중간|3-끝|4-줄이기>.png`.
# Time, delay, repeat and direction must be equal, easing is compared by value,
# a length may differ by 1px, a ratio by 0.02 and an angle by 1 degree. A
# property of CARRIERS that moves by more than that without being in the spec is
# a 어긋남, unless another motion of the same element that the same act starts
# names it.
#
# Chrome is looked up and isolated as in visual-capture.sh.
#
# Exit codes: check/system 0 no finding, 1 findings; table 0, 1 when a block
# cannot be read; frames/compare 0 played (a 어긋남 included), 1 not compared
# (`비교 안 함 — <reason>`); every subcommand 2 on a usage or input error.

import argparse
import base64
import functools
import html
import html.parser
import http.server
import json
import math
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

CHROME_NAMES = ("google-chrome", "chromium", "chromium-browser", "chrome")
MAC_CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
CHROME_ARGS = ("--headless=new", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
               "--proxy-server=127.0.0.1:9", "--no-first-run", "--disable-background-networking",
               "--disable-component-update", "--disable-sync")

KINDS = ("상태 변화", "등장", "퇴장", "진행 표시", "화면 전환", "스크롤 연동", "연출")
TRIGGERS = ("hover", "press", "focus", "click", "change", "enter", "loop", "scroll", "navigate")
INPUTS = ("hover", "press", "focus", "click", "change", "navigate")
BEFORE = ("hover", "press", "focus", "click", "change")
REDUCED = ("없앰", "짧은 페이드", "즉시", "유지")
DIRECTIONS = ("normal", "reverse", "alternate", "alternate-reverse")
AXES = ("block", "inline", "x", "y")
ITEM_KEYS = {"id", "kind", "element", "trigger", "frames", "duration", "easing", "delay", "stagger",
             "repeat", "direction", "reduced", "why", "scroll", "to_screen"}
MOTION_PREFIXES = ("duration-", "delay-", "easing-", "ease-", "motion-")
COLOR_PROPS = ("color", "background")
LENGTH_PROPS = ("translateX", "translateY", "width", "height")
RATIO_PROPS = ("opacity", "scale", "scaleX", "scaleY")
# property in the spec -> the animated CSS properties that carry it
CARRIERS = {"opacity": ("opacity",), "translateX": ("transform", "translate"), "translateY": ("transform", "translate"),
            "scale": ("transform", "scale"), "scaleX": ("transform", "scale"), "scaleY": ("transform", "scale"),
            "rotate": ("transform", "rotate"), "color": ("color",), "background": ("backgroundColor",),
            "width": ("width",), "height": ("height",)}
COMPARED = {c for carried in CARRIERS.values() for c in carried}
# Real input of the first kind also starts what the others name: a press gives
# focus, and the release that ends a click ends the press.
STARTS_TOO = {"press": ("focus",), "click": ("press",), "change": ("press", "click"), "navigate": ("press", "click")}
# A move over this many px, and a size change over this ratio, is large.
LARGE_MOVE, LARGE_SCALE = 16.0, 0.1

ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
TIME_RE = re.compile(r"^([+-]?(?:\d+\.?\d*|\.\d+))(ms|s)$")
NUM = r"[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?"
LENGTH_RE = re.compile(r"^(" + NUM + r")(px|%|rem|em|vw|vh)?$")
ANGLE_RE = re.compile(r"^(" + NUM + r")(deg|turn|rad)?$")
# One stop of linear(): an output with up to two positions before or after it.
STOP_RE = re.compile(r"^((?:" + NUM + r"%\s+){1,2})?(" + NUM + r")(?(1)|((?:\s+" + NUM + r"%){0,2}))$")
HOLE_RE = re.compile(r"^\{\{[A-Za-z_$][A-Za-z0-9_$]*\}\}$")
VAR_RE = re.compile(r"var\(\s*--([A-Za-z0-9_-]+)\s*(?:,([^()]*(?:\([^()]*\)[^()]*)*))?\)")
EASE = {"linear": (0, 0, 1, 1), "ease": (.25, .1, .25, 1), "ease-in": (.42, 0, 1, 1),
        "ease-out": (0, 0, .58, 1), "ease-in-out": (.42, 0, .58, 1)}
VOID = set("area base br col embed hr img input link meta source track wbr".split())


class InputError(Exception):
    """A usage or input error: exit 2."""


class NotCompared(Exception):
    """The declared downgrade: `비교 안 함 — <reason>`, exit 1."""


class Unsure(Exception):
    """One motion that could not be judged."""


def read_text(path):
    try:
        with open(path, encoding="utf-8", newline="") as f:
            return f.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise InputError(f"{path}: 읽을 수 없음 ({exc.__class__.__name__})")


# --- CSS -------------------------------------------------------------------

def mask_css(text):
    """Comments blanked, newlines kept, strings respected."""
    def blank(m):
        s = m.group(0)
        return re.sub(r"[^\n]", " ", s) if s.startswith("/*") else s
    return re.sub(r"/\*.*?(?:\*/|\Z)|\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'", blank, text, flags=re.S)


class Rule:
    def __init__(self, selectors, at, decls):
        self.selectors, self.at, self.decls = selectors, at, decls

    def reduced(self):
        return any(re.search(r"prefers-reduced-motion\s*(?::\s*reduce\b|\))", a) for a in self.at)


def split_top(text, sep):
    out, depth, quote, cur = [], 0, None, ""
    for c in text:
        if quote:
            quote = None if c == quote else quote
        elif c in "\"'":
            quote = c
        elif c in "([":
            depth += 1
        elif c in ")]":
            depth -= 1
        elif c == sep and depth <= 0:
            out.append(cur)
            cur = ""
            continue
        cur += c
    return out + [cur]


def parse_css(text, first_line=1):
    """Every style rule as a Rule whose decls are (name, value, line)."""
    text, rules = mask_css(text), []

    def line_of(i):
        return first_line + text.count("\n", 0, i)

    def block(i, at, parent, decls):
        """Read from i to the closing brace of this block; the index after it."""
        start, depth, quote, n = i, 0, None, len(text)
        while i < n:
            c = text[i]
            if quote:
                if c == "\\":
                    i += 1
                elif c == quote:
                    quote = None
            elif c in "\"'":
                quote = c
            elif c == "(":
                depth += 1
            elif c == ")":
                depth = max(0, depth - 1)
            elif depth == 0 and c in ";}":
                declare(start, i, decls)
                if c == "}":
                    return i + 1
                start = i + 1
            elif depth == 0 and c == "{":
                prelude = " ".join(text[start:i].split())
                if re.match(r"@(-\w+-)?keyframes\b", prelude):
                    i = skip(i)
                elif prelude.startswith("@"):
                    inner = []
                    i = block(i + 1, at + (prelude,), parent, inner)
                    if inner and parent:
                        rules.append(Rule(parent, at + (prelude,), inner))
                else:
                    own = [s.strip() for s in split_top(prelude, ",") if s.strip()]
                    if parent:
                        own = [c2.replace("&", p) if "&" in c2 else p + " " + c2 for p in parent for c2 in own]
                    inner = []
                    slot = len(rules)
                    i = block(i + 1, at, own, inner)
                    rules.insert(slot, Rule(own, at, inner))
                start = i
                continue
            i += 1
        declare(start, n, decls)
        return n

    def skip(i):
        depth = 0
        while i < len(text):
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
        return i

    def declare(s, e, decls):
        name, colon, value = text[s:e].partition(":")
        if colon and re.match(r"^[\w-]+$", name.strip()):
            lead = len(name) - len(name.lstrip())
            decls.append((name.strip().lower() if not name.strip().startswith("--") else name.strip(),
                          " ".join(value.split()), line_of(s + lead)))

    i = 0
    while i < len(text):
        i = block(i, (), None, [])
    return rules


def tokens_of(rules):
    """name -> default value: `:root` outside every at-rule first."""
    out = {}
    for plain in (True, False):
        for r in rules:
            if (not r.at and ":root" in r.selectors) != plain:
                continue
            for name, value, _ in r.decls:
                if name.startswith("--"):
                    out.setdefault(name[2:], value)
    return out


def resolve(value, tokens, seen=()):
    """The value with every var() replaced, or None."""
    def sub(m):
        name = m.group(1)
        if name in tokens and name not in seen:
            got = resolve(tokens[name], tokens, seen + (name,))
            if got is not None:
                return got
        elif m.group(2) is not None and name not in tokens:
            return m.group(2).strip()
        raise KeyError(name)
    try:
        for _ in range(20):
            if "var(" not in value:
                return value.strip()
            new = VAR_RE.sub(sub, value)
            if new == value:
                return None
            value = new
    except KeyError:
        pass
    return None


def to_ms(value):
    m = TIME_RE.match(str(value).strip()) if value is not None else None
    if not m:
        return 0.0 if value is not None and str(value).strip() == "0" else None
    return float(m.group(1)) * (1000 if m.group(2) == "s" else 1)


def to_ease(value):
    """A comparable easing: 4 bezier numbers, ('steps', text) or ('linear()', stops)."""
    if value is None:
        return None
    v = " ".join(str(value).split()).lower()
    if v in EASE:
        return tuple(float(x) for x in EASE[v])
    m = re.match(r"^cubic-bezier\(([^()]*)\)$", v)
    if m:
        try:
            nums = tuple(float(x) for x in m.group(1).split(","))
        except ValueError:
            return None
        return nums if len(nums) == 4 and 0 <= nums[0] <= 1 and 0 <= nums[2] <= 1 else None
    v = {"step-start": "steps(1, start)", "step-end": "steps(1)"}.get(v, v)
    m = re.match(r"^steps\(\s*(\d+)\s*(?:,\s*([a-z-]+)\s*)?\)$", v)
    if m:
        pos = {None: "end", "jump-end": "end", "jump-start": "start"}.get(m.group(2), m.group(2))
        return ("steps", f"{m.group(1)} {pos}")
    m = re.match(r"^linear\((.*)\)$", v)
    stops = linear_stops(m.group(1)) if m else None
    return ("linear()", stops) if stops else None


def linear_stops(text):
    """((output, position), ...) of a linear() with the positions left out
    filled in as CSS does, or None."""
    stops = []
    for part in text.split(","):
        m = STOP_RE.match(part.strip())
        if not m:
            return None
        at = [float(p) / 100 for p in re.findall("(" + NUM + ")%", m.group(1) or m.group(3) or "")]
        stops += [[float(m.group(2)), p] for p in at or [None]]
    if stops[0][1] is None:
        stops[0][1] = 0.0
    if stops[-1][1] is None:
        stops[-1][1] = 1.0
    # A position never goes back; a run without one is spread evenly.
    last = 0
    for i, (_, at) in enumerate(stops):
        if at is None:
            continue
        stops[i][1] = max(at, stops[last][1])
        for k in range(last + 1, i):
            stops[k][1] = stops[last][1] + (stops[i][1] - stops[last][1]) * (k - last) / (i - last)
        last = i
    return tuple(tuple(s) for s in stops)


def linear_at(stops, x):
    if len(stops) == 1:
        return stops[0][0]
    i = min(max((k for k, s in enumerate(stops) if s[1] <= x), default=0), len(stops) - 2)
    (a, lo), (b, hi) = stops[i], stops[i + 1]
    return b if lo == hi else a + (b - a) * (x - lo) / (hi - lo)


def same_ease(a, b):
    if a is None or b is None:
        return False
    # Every curve with its handles on the diagonal is the straight line.
    straight = [not isinstance(e[0], str) and abs(e[0] - e[1]) < 1e-3 and abs(e[2] - e[3]) < 1e-3 for e in (a, b)]
    if "linear()" in (a[0], b[0]):
        a, b = (((0.0, 0.0), (1.0, 1.0)) if s else e[1] if e[0] == "linear()" else None for s, e in zip(straight, (a, b)))
        if a is None or b is None:
            return False
        # Between two neighbouring stops of either both are straight, so two
        # points there settle it. A sliver is the browser's rounding of one stop.
        spots = sorted({0.0, 1.0} | {p for _, p in a + b if 0 < p < 1})
        return all(abs(linear_at(a, x) - linear_at(b, x)) < 1e-3 for lo, hi in zip(spots, spots[1:]) if hi - lo > 1e-3
                   for x in (lo + (hi - lo) / 3, hi - (hi - lo) / 3))
    if isinstance(a[0], str) or isinstance(b[0], str):
        return a == b
    return all(straight) or all(abs(x - y) < 1e-3 for x, y in zip(a, b))


def ease_at(e, x):
    if e is not None and e[0] == "linear()":
        return linear_at(e[1], min(1.0, max(0.0, x)))
    if x <= 0 or x >= 1:
        return min(1.0, max(0.0, x))
    if e is None or isinstance(e[0], str):
        return None
    def axis(p, q, t):
        return 3 * p * t * (1 - t) ** 2 + 3 * q * t * t * (1 - t) + t ** 3
    lo, hi = 0.0, 1.0
    for _ in range(40):
        mid = (lo + hi) / 2
        lo, hi = (mid, hi) if axis(e[0], e[2], mid) < x else (lo, mid)
    return axis(e[1], e[3], lo)


# --- screen ----------------------------------------------------------------

ATTR_RE = re.compile(r"([^\s/>=\"']+)(?:\s*=\s*(\"[^\"]*\"|'[^']*'|[^\s>]+))?")


class Element:
    def __init__(self, tag, attrs, line, parent):
        self.tag, self.attrs, self.line, self.parent = tag, attrs, line, parent
        self.children, self.text, self.text_line = [], "", None
        if parent:
            parent.children.append(self)

    def get(self, name):
        for n, v, _ in self.attrs:
            if n.lower() == name:
                return v
        return None

    def ids(self, name):
        return (self.get(name) or "").split()

    def inside(self, tag):
        e = self
        while e:
            if e.tag == tag:
                return True
            e = e.parent
        return False


class Reader(html.parser.HTMLParser):
    def __init__(self, text):
        super().__init__(convert_charrefs=True)
        self.root = Element("#document", [], 1, None)
        self.cur, self.all, self.texts = self.root, [], []
        self.feed(text)
        self.close()

    def handle_starttag(self, tag, attrs):
        raw, line = self.get_starttag_text(), self.getpos()[0]
        got, body = [], len(tag) + 1
        for m in ATTR_RE.finditer(raw, body):
            v = m.group(2)
            if v is not None and v[:1] in "\"'":
                v = v[1:-1]
            got.append((m.group(1), html.unescape(v) if v is not None else "", line + raw.count("\n", 0, m.start())))
        el = Element(tag, got, line, self.cur)
        self.all.append(el)
        if tag not in VOID and not raw.endswith("/>"):
            self.cur = el

    def handle_endtag(self, tag):
        e = self.cur
        while e.parent and e.tag != tag:
            e = e.parent
        if e.parent:
            self.cur = e.parent

    def handle_data(self, data):
        line = self.getpos()[0]
        if self.cur.tag in ("script", "style"):
            if self.cur.text_line is None:
                self.cur.text_line = line
            self.cur.text += data
        else:
            self.texts.append((self.cur, data, line))


def screen_id(path):
    name = os.path.basename(path)
    name = name[:-5] if name.lower().endswith(".html") else name
    return name.rsplit(".", 1)[-1]


class Screen:
    def __init__(self, path):
        self.path, self.id = path, screen_id(path)
        self.source = read_text(path)
        doc = Reader(self.source)
        self.elements, self.texts = doc.all, doc.texts
        self.dc = any(e.tag == "x-dc" for e in self.elements)
        self.blocks = [e for e in self.elements if e.tag == "script" and e.get("data-cc-motion") is not None]
        self.styles = [e for e in self.elements if e.tag == "style"]
        self.rules, self.token_rules = [], []
        for st in self.styles:
            got = parse_css(st.text, st.text_line or st.line)
            if st.get("data-cc-tokens") is not None:
                self.token_rules += got
            else:
                self.rules += got
        self.spec, self.spec_error = None, None
        if len(self.blocks) == 1:
            try:
                self.spec = json.loads(self.blocks[0].text)
            except ValueError as exc:
                self.spec_error = f"JSON 으로 읽히지 않음 ({getattr(exc, 'msg', exc)})"
            if self.spec is not None and not isinstance(self.spec, dict):
                self.spec, self.spec_error = None, "최상위가 객체가 아님"

    def items(self):
        got = self.spec.get("items") if self.spec else None
        return [i for i in got if isinstance(i, dict)] if isinstance(got, list) else []

    def item_line(self, ident):
        b = self.blocks[0]
        m = re.search(r'"id"\s*:\s*' + re.escape(json.dumps(ident, ensure_ascii=False)), b.text)
        return (b.text_line or b.line) + b.text.count("\n", 0, m.start()) if m else b.line

    def marked(self, name, ident):
        return [e for e in self.elements if ident in e.ids(name)]


# --- selectors -------------------------------------------------------------

SEL_RE = re.compile(r"""(?P<comb>\s*[>+~]\s*|\s+)|(?P<tag>\*|[A-Za-z][\w-]*)|\#(?P<id>[\w-]+)|\.(?P<cls>[\w-]+)
  |\[\s*(?P<attr>[\w-]+)\s*(?:(?P<op>[~|^$*]?=)\s*(?P<val>"[^"]*"|'[^']*'|[^\]\s]+)\s*[iIsS]?\s*)?\]
  |(?P<pseudo>::?[\w-]+(?:\((?:[^()]|\([^()]*\))*\))?)""", re.X)
STATIC_ATTRS = ("data-motion", "data-motion-trigger", "data-cc-transition-to")


def parse_selector(text):
    """[(combinator, [test, ...])], or None when it is not understood."""
    out, tests, comb, i, text = [], [], "", 0, text.strip()
    while i < len(text):
        m = SEL_RE.match(text, i)
        if not m:
            return None
        i = m.end()
        if m.group("comb") is not None:
            out.append((comb, tests))
            comb, tests = m.group("comb").strip() or " ", []
        elif m.group("tag"):
            if m.group("tag") != "*":
                tests.append(("tag", m.group("tag").lower()))
        elif m.group("id"):
            tests.append(("id", m.group("id")))
        elif m.group("cls"):
            tests.append(("cls", m.group("cls")))
        elif m.group("attr"):
            tests.append(("attr", m.group("attr").lower(), m.group("op"), (m.group("val") or "").strip("\"'")))
        elif m.group("pseudo") == ":root":
            tests.append(("tag", "html"))
    return out + [(comb, tests)]


def element_passes(el, tests):
    """State is left open: a pseudo-class and a data-/aria- attribute, which a
    motion changes, always pass."""
    for t in tests:
        if t[0] == "tag" and el.tag != t[1]:
            return False
        if t[0] == "id" and el.get("id") != t[1]:
            return False
        if t[0] == "cls" and t[1] not in el.ids("class"):
            return False
        if t[0] == "attr":
            _, name, op, want = t
            if name.startswith(("data-", "aria-")) and name not in STATIC_ATTRS:
                continue
            have = el.get(name)
            if have is None:
                return False
            if op and not {"=": have == want, "~=": want in have.split(), "^=": have.startswith(want),
                           "$=": have.endswith(want), "*=": want in have,
                           "|=": have == want or have.startswith(want + "-")}[op]:
                return False
    return True


def selects(parts, el, k=None):
    k = len(parts) - 1 if k is None else k
    comb, tests = parts[k]
    if not element_passes(el, tests):
        return False
    if k == 0:
        return True
    if comb in (" ", ">"):
        up = el.parent
        while up and up.tag != "#document":
            if selects(parts, up, k - 1):
                return True
            if comb == ">":
                return False
            up = up.parent
        return False
    before = el.parent.children[:el.parent.children.index(el)]
    return any(selects(parts, b, k - 1) for b in (before[-1:] if comb == "+" else before))


def matching(screen, selector):
    parts = parse_selector(selector)
    return None if parts is None else [e for e in screen.elements if selects(parts, e)]


# --- check -----------------------------------------------------------------

def is_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def is_text(v):
    return isinstance(v, str) and bool(v.strip())


def number_of(v, pattern):
    m = pattern.match(str(v).strip())
    return (float(m.group(1)), m.group(2)) if m else None


def large_motion(item):
    """Why `유지` is not allowed for the item, or None."""
    if item.get("kind") in ("스크롤 연동", "연출"):
        return item["kind"]
    if "scroll" in item:
        return "스크롤 연동"
    frames = item["frames"]
    for prop, why in (("rotate", "회전"), ("scale", "확대"), ("scaleX", "확대"), ("scaleY", "확대"),
                      ("translateX", "큰 이동"), ("translateY", "큰 이동")):
        got = [number_of(f[prop], ANGLE_RE if prop == "rotate" else LENGTH_RE) for f in frames if prop in f]
        if any(g is None for g in got):
            return why
        nums = [g[0] for g in got]
        if not nums or max(nums) == min(nums):
            continue
        if prop == "rotate":
            return why
        if prop.startswith("scale"):
            if max(nums) - min(nums) > LARGE_SCALE:
                return why
        elif any(g[1] not in (None, "px") and g[0] != 0 for g in got) or max(nums) - min(nums) > LARGE_MOVE:
            return why
    return None


def spec_findings(screen, tokens):
    """[(rule, line, text, item id or None)] of the block's own content."""
    out, spec, top = [], screen.spec, screen.blocks[0].line

    def add(rule, text, ident=None):
        out.append((rule, screen.item_line(ident) if ident else top, text, ident))

    if spec.get("v") != 1:
        add("motion-spec", "v 가 1 이 아님")
    for key in spec:
        if key not in ("v", "items", "none"):
            add("motion-spec", f"모르는 키 {key}")
    items, none = spec.get("items"), spec.get("none", [])
    if not isinstance(items, list) or not all(isinstance(i, dict) for i in items):
        add("motion-spec", "items 가 객체의 목록이 아님")
        items = screen.items()
    if not isinstance(none, list) or not all(
            isinstance(n, dict) and is_text(n.get("where")) and is_text(n.get("why")) for n in none):
        add("motion-spec", "none 의 항목에 where 와 why 가 없음")
    elif not items and not none:
        add("motion-spec", "모션이 없는데 none 에 이유가 없음")

    known = [i.get("id") for i in items]
    has_motion = any(t.startswith(MOTION_PREFIXES) for t in tokens)
    for n, item in enumerate(items):
        ident = item.get("id")
        if not isinstance(ident, str) or not ID_RE.match(ident):
            add("motion-spec", f"{n + 1}번째 항목의 id 가 [a-z0-9-] 꼴이 아님")
            continue
        if known.index(ident) != n:
            add("motion-spec", f"{ident}: id 가 둘 이상", ident)
            continue

        def bad(text, rule="motion-spec"):
            add(rule, f"{ident}: {text}", ident)

        for key in item:
            if key not in ITEM_KEYS:
                bad(f"모르는 키 {key}")
        for key in ("element", "why"):
            if not is_text(item.get(key)):
                bad(f"{key} 가 비어 있음")
        if item.get("kind") not in KINDS:
            bad("kind 가 정한 값이 아님")

        trig = item.get("trigger")
        on = trig.get("on") if isinstance(trig, dict) else None
        if not isinstance(trig, dict) or on not in TRIGGERS:
            bad("trigger.on 이 정한 값이 아님")
            trig, on = {}, None
        for key in trig:
            if key not in ("on", "by", "after", "set"):
                bad(f"trigger 의 모르는 키 {key}")
        if "by" in trig and not is_text(trig["by"]):
            bad("trigger.by 가 비어 있음")
        if "after" in trig:
            seen, cur = [ident], trig["after"]
            while cur is not None:
                if cur in seen or cur not in known:
                    bad("trigger.after 가 다른 모션의 id 가 아니거나 돌고 돎")
                    break
                seen.append(cur)
                nxt = items[known.index(cur)].get("trigger")
                cur = nxt.get("after") if isinstance(nxt, dict) else None
        if "set" in trig:
            st = trig["set"]
            if screen.dc:
                bad("DC 화면의 계기에 set 이 있음")
            elif not isinstance(st, dict) or set(st) != {"target", "attr", "value"} \
                    or not all(isinstance(v, str) for v in st.values()) \
                    or not re.match(r"^(data|aria)-[a-z0-9-]+$", st["attr"]):
                bad("trigger.set 이 {target, attr(data-*·aria-*), value} 꼴이 아님")
            elif matching(screen, st["target"]) == []:
                bad("trigger.set 의 target 에 맞는 요소가 없음")
        elif not screen.dc and on in ("click", "navigate"):
            bad(f"일반 형식 화면의 {on} 계기에 set 이 없음")

        frames, frames_ok = item.get("frames"), True
        if not isinstance(frames, list) or len(frames) < 2 or not all(
                isinstance(f, dict) and is_number(f.get("at")) and len(f) > 1
                and all(is_number(v) or is_text(v) for v in f.values()) for f in frames):
            bad("frames 가 at 과 속성을 가진 객체 둘 이상이 아님")
            frames_ok = False
        elif [f["at"] for f in frames] != sorted({f["at"] for f in frames}) \
                or frames[0]["at"] != 0 or frames[-1]["at"] != 100:
            bad("frames 의 at 이 0 에서 100 까지 커지지 않음")

        times = []
        if "scroll" in item:
            sc = item["scroll"]
            if not isinstance(sc, dict) or sc.get("axis") not in AXES or set(sc) != {"axis", "from", "to"} \
                    or not all(is_number(sc[k]) or is_text(sc[k]) for k in ("from", "to")):
                bad("scroll 이 {axis, from, to} 꼴이 아님")
            if "duration" in item:
                bad("scroll 과 duration 이 함께 있음")
            if on is not None and on != "scroll":
                bad("scroll 이 있는데 trigger.on 이 scroll 이 아님")
        else:
            if item.get("kind") == "스크롤 연동":
                bad("스크롤 연동에 scroll 이 없음")
            times.append(("duration", item.get("duration")))
        times += [(k, item[k]) for k in ("delay", "stagger") if k in item]
        rep = item.get("repeat", 1)
        if rep != "infinite" and not (is_number(rep) and rep > 0):
            bad("repeat 가 양수나 infinite 가 아님")
        if item.get("direction", "normal") not in DIRECTIONS:
            bad("direction 이 정한 값이 아님")
        if item.get("kind") == "화면 전환" or on == "navigate" or "to_screen" in item:
            to = item.get("to_screen")
            if not isinstance(to, str) or not ID_RE.match(to):
                bad("화면 전환에 to_screen 이 없음")
            elif not any(e.get("data-cc-transition-to") == to for e in screen.elements):
                bad(f"data-cc-transition-to=\"{to}\" 영역이 없음")

        if not screen.marked("data-motion", ident):
            bad("data-motion 표지가 붙은 요소가 없음")
        if on in INPUTS and not screen.marked("data-motion-trigger", ident):
            bad("data-motion-trigger 표지가 붙은 요소가 없음")

        red = item.get("reduced")
        if not isinstance(red, dict) or red.get("do") not in REDUCED:
            bad("동작 줄이기 처분이 없거나 정한 값이 아님", "motion-reduced")
        else:
            for key in red:
                if key not in ("do", "duration", "easing"):
                    bad(f"reduced 의 모르는 키 {key}")
            if red["do"] == "짧은 페이드":
                times.append(("reduced.duration", red.get("duration")))
            elif "duration" in red:
                times.append(("reduced.duration", red["duration"]))
            why = large_motion(item) if red["do"] == "유지" and frames_ok else None
            if why:
                bad(f"{why}에 유지를 씀", "motion-reduced")
            # Without a marked element there is nothing to look a style up for,
            # and the missing mark is already reported.
            if red["do"] != "유지" and screen.marked("data-motion", ident) \
                    and not reduced_rule(screen, ident):
                bad("@media (prefers-reduced-motion: reduce) 안에 이 요소의 스타일이 없음", "motion-reduced")

        eases = [("easing", item.get("easing"))] if "easing" in item or "scroll" not in item else []
        if isinstance(red, dict) and "easing" in red:
            eases.append(("reduced.easing", red["easing"]))
        for group, reader, noun in ((times, to_ms, "시간"), (eases, to_ease, "이징")):
            for key, value in group:
                if not is_text(value):
                    bad(f"{key} 가 없음")
                elif value in tokens:
                    if reader(resolve(tokens[value], tokens)) is None:
                        bad(f"{key} 의 토큰 {value} 가 {noun} 값이 아님", "motion-token")
                elif reader(value) is None:
                    bad(f"{key} 의 {value} 는 없는 토큰 이름", "motion-token")
                elif has_motion and not (key in ("delay", "stagger") and to_ms(value) == 0):
                    bad(f"{key} 를 토큰 이름 대신 값 {value} 로 적음", "motion-token")
        if frames_ok:
            for prop in COLOR_PROPS:
                for value in {f[prop] for f in frames if prop in f}:
                    if value not in tokens:
                        bad(f"{prop} 의 {value} 는 없는 토큰 이름", "motion-token")
    for el in screen.elements:
        for name in ("data-motion", "data-motion-trigger"):
            for ident in el.ids(name):
                if ident not in known:
                    out.append(("motion-spec", el.line, f"{name} 의 {ident} 가 명세에 없음", None))
        to = el.get("data-cc-transition-to")
        if to is not None and to not in [i.get("to_screen") for i in items]:
            out.append(("motion-spec", el.line, f"data-cc-transition-to 의 {to} 로 가는 전환이 명세에 없음", None))
    return out


def reduced_rule(screen, ident):
    moving = screen.marked("data-motion", ident)
    for r in screen.rules:
        if not r.reduced() or not any(n.startswith(("animation", "transition")) for n, _, _ in r.decls):
            continue
        for sel in r.selectors:
            got = matching(screen, sel)
            if got is None or any(e in moving for e in got):
                return True
    return False


def starts_motion(name, value):
    """Whether a declaration makes something move."""
    v = value.replace("!important", "").strip().lower()
    if name in ("animation", "animation-name"):
        return v not in ("none", "initial", "unset", "inherit", "revert", "revert-layer")
    if name in ("transition", "transition-duration"):
        return "var(" in v or any(float(m.group(1)) != 0 for m in
                                  re.finditer(r"(?<![\w.-])((?:\d+\.?\d*|\.\d+))m?s\b", v))
    return False


def style_findings(screen, tokens):
    out = []
    has_motion = any(t.startswith(MOTION_PREFIXES) for t in tokens)

    def value_check(name, value, line):
        if has_motion and re.match(r"(animation|transition)(-duration|-delay)?$", name):
            for m in re.finditer(r"(?<![\w.-])((?:\d+\.?\d*|\.\d+))m?s\b", value):
                if float(m.group(1)) != 0:
                    out.append(("motion-token", line, f"{name} 에 시간을 토큰 대신 값 {m.group(0)} 로 적음"))

    for r in screen.rules:
        for name, value, line in r.decls:
            value_check(name, value, line)
            if not starts_motion(name, value):
                continue
            for sel in r.selectors:
                if any(not e.ids("data-motion") for e in matching(screen, sel) or []):
                    out.append(("motion-spec", line, f"명세 없는 움직임 — {sel} 의 {name}"))
    for el in screen.elements:
        for attr, value, line in el.attrs:
            if attr.lower() != "style":
                continue
            for r in parse_css("x{" + value + "}"):
                for name, val, _ in r.decls:
                    value_check(name, val, line)
                    if starts_motion(name, val) and not el.ids("data-motion"):
                        out.append(("motion-spec", line, f"명세 없는 움직임 — style 속성의 {name}"))
    return out


# --- behaviour code --------------------------------------------------------

JS_RE = re.compile(r"""(?P<ws>\s+)|(?P<com>//[^\n]*|/\*.*?\*/)
  |(?P<str>"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')|(?P<tpl>`(?:\\.|[^`\\])*`)
  |(?P<num>0[xX][0-9a-fA-F]+|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)
  |(?P<id>[A-Za-z_$\u0080-\uffff][\w$\u0080-\uffff]*)
  |(?P<op>=>|\?\.|\.\.\.|[{}()\[\];,.:?=+\-*/%<>!&|^~])|(?P<bad>.)""", re.X | re.S)
FIXED = set("class Component extends DCLogic state setState renderVals this return true false null".split())
# Names that lead from any object to code made from a string.
NEVER = {"constructor", "prototype", "__proto__"}
OPENERS = {"(": ")", "[": "]", "{": "}"}


def code_findings(text, first_line):
    """[(line, text)] of what the component class may not hold."""
    toks, out, line = [], [], first_line
    for m in JS_RE.finditer(text):
        if m.lastgroup == "bad":
            out.append((line, f"읽을 수 없는 문자 {m.group(0)}"))
        elif m.lastgroup == "tpl" and re.search(r"(?<!\\)\$\{", m.group(0)):
            out.append((line, "템플릿 문자열의 ${}"))
        if m.lastgroup not in ("ws", "com", "bad"):
            toks.append((m.lastgroup, m.group(0), line))
        line += m.group(0).count("\n")

    pair, stack = {}, []
    for i, (kind, s, _) in enumerate(toks):
        if kind == "op" and s in OPENERS:
            stack.append(i)
        elif kind == "op" and s in ")]}":
            if not stack or OPENERS[toks[stack[-1]][1]] != s:
                return out + [(toks[i][2], "짝이 맞지 않는 괄호")]
            pair[stack.pop()] = i
    if stack:
        return out + [(toks[stack[-1]][2], "짝이 맞지 않는 괄호")]
    back = {v: k for k, v in pair.items()}

    def at(i):
        return toks[i][1] if 0 <= i < len(toks) and toks[i][0] in ("op", "id") else None

    def params(lo, hi):
        """Names between two parentheses that are bound, not read."""
        got, i, fresh = set(), lo + 1, True
        while i < hi:
            if at(i) in OPENERS:
                i, fresh = pair[i], False
            elif at(i) == ",":
                fresh = True
            elif at(i) != "...":
                if fresh and toks[i][0] == "id":
                    got.add(at(i))
                fresh = False
            i += 1
        return got

    # Where a parameter name may be read: its own function, no further.
    scopes = []
    for i in range(len(toks)):
        if at(i) == "=>":
            if at(i - 1) == ")":
                lo = back[i - 1]
                names = params(lo, i - 1)
            else:
                lo, names = i - 1, {at(i - 1)}
            hi = i + 1
            if at(hi) == "{":
                hi = pair[hi]
            else:
                while hi < len(toks) and at(hi) not in (",", ";", ")", "]", "}"):
                    hi = pair[hi] + 1 if at(hi) in OPENERS else hi + 1
            scopes.append((lo, hi, names))
        elif toks[i][0] == "id" and at(i + 1) == "(" and at(pair[i + 1] + 1) == "{":
            end = pair[i + 1]
            scopes.append((i + 1, pair[end + 1], params(i + 1, end)))

    # The role of every name: declared here, read as a member, or read bare.
    nest, in_class, declared, uses = [], False, set(), []
    for i, (kind, s, ln) in enumerate(toks):
        prev, top = at(i - 1), nest[-1] if nest else None
        if kind == "op":
            if s == "{":
                if in_class:
                    nest.append("class")
                    in_class = False
                elif prev in (")", "=>", ";", "}") or (prev == "{" and top != "object") or i == 0:
                    nest.append("block")
                else:
                    nest.append("object")
            elif s in "([":
                if s == "[" and i and (toks[i - 1][0] in ("str", "tpl", "num") or prev in (")", "]", "}", "?.")
                                       or (toks[i - 1][0] == "id" and prev != "return")):
                    out.append((ln, "대괄호 멤버 접근"))
                nest.append(s)
            elif s in ")]}":
                nest.pop()
            continue
        if kind == "str" and top == "object" and prev in ("{", ",") and at(i + 1) == ":":
            uses.append(("key", s[1:-1], ln, i))
            declared.add(s[1:-1])
        if kind != "id":
            continue
        if s == "class":
            in_class = True
        if prev in (".", "?."):
            uses.append(("member", s, ln, i))
        elif top == "object" and prev in ("{", ",") and at(i + 1) in (":", "("):
            uses.append(("key", s, ln, i))
            declared.add(s)
        elif top == "class" and at(i + 1) in ("(", "=", ";", "}") and (
                prev in ("{", "}", ";") or (toks[i - 1][2] < ln and (toks[i - 1][0] != "op" or prev in (")", "]")))):
            uses.append(("key", s, ln, i))
            declared.add(s)
            if s == "state" and at(i + 1) == "=":
                out += state_findings(toks, i + 2, pair, at)
        else:
            uses.append(("bare", s, ln, i))
    for role, s, ln, i in uses:
        if s in NEVER:
            ok = False
        elif role == "key":
            ok = True
        elif role == "member":
            ok = s in FIXED or s in declared
        else:
            ok = s in FIXED or any(lo <= i <= hi and s in names for lo, hi, names in scopes)
        if not ok:
            out.append((ln, f"허용 목록 밖의 식별자 {s}"))
    return out


def state_findings(toks, i, pair, at):
    """The initial state holds literals only."""
    end = pair[i] if at(i) in OPENERS else i
    for k in range(i, end + 1):
        kind, s, ln = toks[k] if k < len(toks) else ("op", ";", toks[-1][2])
        is_key = at(k + 1) == ":" and at(k - 1) in ("{", ",")
        if s in ("(", "=>") or (kind == "id" and not is_key and s not in ("true", "false", "null")):
            return [(ln, "state 의 초기값이 리터럴이 아님")]
    return []


def behaviour_findings(screen):
    out = []
    for el in screen.elements:
        src = el.get("src")
        if el.tag == "script" and el.get("data-cc-motion") is None:
            kind = (el.get("type") or "").strip().lower()
            if screen.dc and kind == "text/x-dc" and el.get("data-dc-script") is not None:
                for line, text in code_findings(el.text, el.text_line or el.line):
                    out.append(("motion-code", line, text))
            elif not (src == "./support.js" and not el.text.strip()) and kind not in ("application/json", "application/ld+json"):
                out.append(("motion-code", el.line, "허용하지 않는 스크립트"))
        within = screen.dc and el.inside("x-dc")
        for name, value, line in el.attrs:
            event = re.match(r"^on[a-z]", name, re.I)
            if "{{" in value and within:
                if not HOLE_RE.match(value) or not re.match(r"^(on[A-Z]|data-|aria-)", name) \
                        or name.lower() == "data-props":
                    out.append(("motion-code", line, f"{name} 속성에 허용하지 않는 구멍"))
            elif event:
                out.append(("motion-code", line, f"{name} 속성에 허용하지 않는 동작 코드"))
    for el, text, line in screen.texts:
        if screen.dc and el.inside("x-dc"):
            for m in re.finditer(r"\{\{", text):
                out.append(("motion-code", line + text.count("\n", 0, m.start()), "글자 자리의 구멍"))
    return out


def check_screen(screen, tokens, require):
    if not screen.blocks:
        return [("motion-spec", 1, "모션 명세 블록이 없음")] if require else []
    out = []
    block = screen.blocks[0]
    if len(screen.blocks) > 1:
        out.append(("motion-spec", screen.blocks[1].line, "모션 명세 블록이 둘 이상"))
    if (block.get("type") or "").strip().lower() != "application/json":
        out.append(("motion-spec", block.line, "모션 명세 블록의 type 이 application/json 이 아님"))
    first = next((s for s in screen.styles if s.get("data-cc-tokens") is None), None)
    order = screen.elements.index
    if not block.inside("head") or (first and order(first) < order(block)):
        out.append(("motion-spec", block.line, "모션 명세 블록이 <head> 의 화면 스타일 앞에 있지 않음"))
    if screen.spec_error:
        out.append(("motion-spec", block.line, f"모션 명세 블록이 {screen.spec_error}"))
    elif screen.spec is not None:
        out += [f[:3] for f in spec_findings(screen, tokens)]
        out += style_findings(screen, tokens)
    return out + behaviour_findings(screen)


def print_findings(path, found):
    for rule, line, text in sorted(set(found), key=lambda f: (f[1], f[0], f[2])):
        print(f"{rule} {path}:{line} {' '.join(text.split())}")


def cmd_check(args):
    tokens = tokens_of(parse_css(read_text(args.tokens)))
    status = 0
    for path in args.screens:
        found = check_screen(Screen(path), tokens, args.require)
        print_findings(path, found)
        status = 1 if found else status
    return status


# --- system ----------------------------------------------------------------

MD_TOKEN_RE = re.compile(r"^\s*-\s+`--([A-Za-z0-9_-]+)`(.*)$")


def md_section(lines, title):
    """(heading line number, [(line number, text)]) or (None, [])."""
    at, body = None, []
    for n, line in enumerate(lines, 1):
        if at is None:
            at = n if line.strip() == title else None
        elif re.match(r"^#{1,3}\s", line):
            break
        else:
            body.append((n, line))
    return at, body


def cmd_system(args):
    css, md = read_text(args.css), read_text(args.md)
    rules = parse_css(css)
    tokens = tokens_of(rules)
    where = {}
    for r in rules:
        for name, _, line in r.decls:
            where.setdefault(name[2:] if name.startswith("--") else None, line)
    motion = [t for t in tokens if t.startswith(MOTION_PREFIXES)]
    found_css, found_md = [], []

    def value(name):
        return resolve(tokens[name], tokens)

    durations = [t for t in motion if not t.startswith("delay-") and to_ms(value(t)) is not None]
    easings = [t for t in motion if to_ms(value(t)) is None and to_ease(value(t)) is not None]
    if args.require:
        if not durations:
            found_css.append(("motion-system", 1, "지속 시간 토큰이 없음"))
        if not easings:
            found_css.append(("motion-system", 1, "이징 토큰이 없음"))
    for t in motion:
        time_name = t.startswith(("duration-", "delay-"))
        if (time_name and to_ms(value(t)) is None) or (
                t.startswith(("easing-", "ease-")) and to_ease(value(t)) is None):
            found_css.append(("motion-system", where[t], f"--{t} 의 값이 {'시간' if time_name else '이징'}이 아님"))
    m = re.search(r"prefers-reduced-motion", mask_css(css))
    if m:
        found_css.append(("motion-system", css.count("\n", 0, m.start()) + 1, "tokens.css 에 동작 줄이기 래퍼가 있음"))

    lines = md.splitlines()
    at, body = md_section(lines, "### 모션")
    if at is None:
        if args.require:
            found_md.append(("motion-system", 1, "### 모션 섹션이 없음"))
    else:
        listed = {}
        for n, line in body:
            hit = MD_TOKEN_RE.match(line)
            if hit:
                listed.setdefault(hit.group(1), (n, [p.strip().strip("`").strip() for p in hit.group(2).split("→")[1:]]))
        for t in motion:
            if t not in listed:
                found_md.append(("motion-system", at, f"--{t} 가 ### 모션 에 없음"))
        for t, (n, cells) in listed.items():
            if t not in motion:
                found_md.append(("motion-system", n, f"--{t} 가 tokens.css 의 모션 토큰이 아님"))
            elif len(cells) < 2 or not cells[1]:
                found_md.append(("motion-system", n, f"--{t} 줄이 이름 → 값 → 쓰임 꼴이 아님"))
            elif re.sub(r"\s", "", cells[0]) not in [re.sub(r"\s", "", v or "") for v in (tokens[t], value(t))]:
                found_md.append(("motion-system", n, f"--{t} 의 값이 tokens.css 와 다름"))
    at, body = md_section(lines, "### 동작 줄이기")
    if at is None:
        if args.require:
            found_md.append(("motion-system", 1, "### 동작 줄이기 섹션이 없음"))
    elif not any(re.match(r"^\s*[-|*]\s*\S", line) for _, line in body):
        found_md.append(("motion-system", at, "### 동작 줄이기 에 처분이 없음"))
    print_findings(args.css, found_css)
    print_findings(args.md, found_md)
    return 1 if found_css or found_md else 0


# --- table -----------------------------------------------------------------

def cell(value):
    return " ".join(str(value).split()).replace("|", "\\|")


def table_row(item):
    trig = item.get("trigger") if isinstance(item.get("trigger"), dict) else {}
    start = " · ".join(str(p) for p in (trig.get("on"), trig.get("by"),
                                        f"{trig['after']} 뒤" if trig.get("after") else None) if p)
    frames = [f for f in item.get("frames") or [] if isinstance(f, dict)]
    props = []
    for f in frames:
        props += [p for p in f if p != "at" and p not in props]
    change = ", ".join(p + " " + " → ".join(str(f[p]) for f in frames if p in f) for p in props)
    if item.get("to_screen"):
        change += f" (→ {item['to_screen']})"
    sc = item.get("scroll")
    span = f"스크롤 {sc.get('axis')} {sc.get('from')}~{sc.get('to')}" if isinstance(sc, dict) else item.get("duration", "")
    wait = item.get("delay", "0ms")
    if to_ms(item.get("stagger", "0ms")) != 0:
        wait = f"{wait}, 간격 {item['stagger']}"
    rep = item.get("repeat", 1)
    rep = "무한" if rep == "infinite" else f"{rep}회"
    if item.get("direction", "normal") != "normal":
        rep += f" {item['direction']}"
    red = item.get("reduced") if isinstance(item.get("reduced"), dict) else {}
    less = " ".join(str(v) for v in (red.get("do"), red.get("duration")) if v)
    return [item.get("id", ""), item.get("kind", ""), item.get("element", ""), start, change, span,
            item.get("easing", ""), wait, rep, less, item.get("why", "")]


def cmd_table(args):
    status = 0
    head = ["모션", "종류", "요소", "계기", "변화", "시간", "이징", "지연", "반복", "동작 줄이기", "이유"]
    for n, path in enumerate(args.screens):
        screen = Screen(path)
        print(("\n" if n else "") + f"#### {screen.id}\n")
        if not screen.blocks:
            print("모션 명세 없음")
            continue
        if screen.spec is None:
            print("모션 명세 판독 실패 — " + (screen.spec_error or "블록이 둘 이상"))
            status = 1
            continue
        if screen.items():
            print("| " + " | ".join(head) + " |")
            print("|" + " --- |" * len(head))
            for item in screen.items():
                print("| " + " | ".join(cell(c) for c in table_row(item)) + " |")
        else:
            print("움직이는 요소 없음")
        none = screen.spec.get("none")
        none = [x for x in none if isinstance(x, dict)] if isinstance(none, list) else []
        if none:
            print("\n넣지 않은 곳:\n")
            for x in none:
                print(f"- {cell(x.get('where', ''))} — {cell(x.get('why', ''))}")
    return status


# --- browser ---------------------------------------------------------------

# Runs in the page before its own scripts. `watch` is the selector of the moving
# element: every frame its style is noted, which is how a library that draws
# each frame from script (and so has no animation object) is told from a page
# where nothing moves.
LIBRARY = r"""(() => {
  const M = {here: false}, seen = new WeakSet(), drawn = new Map(), ids = new WeakMap(), watch = WATCH;
  let last = 0;
  const id = a => { if (!ids.has(a)) ids.set(a, ++last); return ids.get(a); };
  const all = s => { try { return [...document.querySelectorAll(s)]; } catch (e) { return []; } };
  const style = (el, p) => getComputedStyle(el, p || null);
  const note = () => {
    for (const el of all(watch)) {
      const s = style(el);
      const v = [s.opacity, s.transform, s.translate, s.scale, s.rotate, s.color, s.backgroundColor, s.width, s.height].join();
      const d = drawn.get(el);
      if (!d) drawn.set(el, {v, n: 1}); else if (d.v !== v) { d.v = v; d.n++; }
    }
    requestAnimationFrame(note);
  };
  requestAnimationFrame(note);
  const scrolled = a => !!a.timeline && !(a.timeline instanceof DocumentTimeline);
  const fresh = el => document.getAnimations().filter(a => a.effect && a.effect.target === el && !seen.has(a));
  const time = a => { const t = a.effect.getComputedTiming(); return {delay: +t.delay || 0, dur: +t.duration || 0}; };
  const put = (a, ms) => { if (scrolled(a)) return; try { a.pause(); a.currentTime = ms; } catch (e) {} };
  // How far before its end an animation is put, in ms. Chrome takes one within
  // 0.001 of the end as over, and an ended one is no longer listed.
  const EPS = 0.01;
  const rgba = v => {
    const c = document.createElement("canvas"); c.width = c.height = 1;
    const x = c.getContext("2d"); x.fillStyle = "#000"; x.fillStyle = v; x.fillRect(0, 0, 1, 1);
    return [...x.getImageData(0, 0, 1, 1).data];
  };
  const pseudo = el => { const l = fresh(el); return l.length && l.every(a => a.effect.pseudoElement) ? l[0].effect.pseudoElement : null; };
  const read = el => {
    const p = pseudo(el), s = style(el, p), box = el.getBoundingClientRect();
    const w = parseFloat(s.width), h = parseFloat(s.height);
    return {opacity: +s.opacity, transform: s.transform, translate: s.translate, scale: s.scale, rotate: s.rotate,
      color: rgba(s.color), background: rgba(s.backgroundColor),
      width: isNaN(w) ? box.width : w, height: isNaN(h) ? box.height : h,
      ow: p ? w : (el.offsetWidth ?? box.width), oh: p ? h : (el.offsetHeight ?? box.height),
      em: parseFloat(s.fontSize), rem: parseFloat(style(document.documentElement).fontSize), vw: innerWidth, vh: innerHeight};
  };
  M.ready = holes => {
    if (document.readyState !== "complete" || !document.body) return false;
    if (holes) for (const el of document.body.querySelectorAll("*"))
      for (const a of el.attributes) if (a.value.startsWith("{{")) return false;
    M.here = true;
    return true;
  };
  M.stayed = () => M.here;
  const moved = a => [...new Set(a.effect.getKeyframes().flatMap(f => Object.keys(f)))]
    .filter(p => !["offset", "computedOffset", "easing", "composite"].includes(p));
  // Ends every animation but those of `keep`, or of these only the ones in `only`.
  // On a kept element, an endless one has no end to go to and is taken off, and
  // one that would hold its last value over a kept one (the list is in the order
  // they apply) lets go of it.
  M.settle = (keep, only) => {
    const kept = keep ? all(keep) : [], live = document.getAnimations();
    const on = a => !!a.effect && kept.includes(a.effect.target), stays = a => on(a) && (!only || only.includes(id(a)));
    live.forEach((a, i) => {
      if (stays(a)) return;
      seen.add(a);
      if (scrolled(a)) return;
      const over = on(a) && live.slice(0, i).some(b => stays(b) && b.effect.target === a.effect.target && moved(b).some(p => moved(a).includes(p)));
      try { if (over) a.effect.updateTiming({fill: "none"}); a.finish(); } catch (e) { if (on(a)) a.cancel(); }
    });
    return true;
  };
  M.meet = (one, other) => { const l = all(other); return all(one).some(el => l.includes(el)); };
  M.motions = sel => all(sel).map(el => ({drawn: (drawn.get(el) || {n: 0}).n, anims: fresh(el).map(a => {
    const t = a.effect.getComputedTiming(), k = a.effect.getKeyframes();
    // A property written with one value from the first keyframe to the last does not move.
    const still = p => p in k[0] && p in k[k.length - 1] && k.length > 1 && new Set(k.filter(f => p in f).map(f => f[p])).size === 1;
    const props = moved(a).filter(p => !still(p));
    return {id: id(a), kind: a.constructor.name, props, scroll: scrolled(a), duration: +t.duration || 0, delay: +t.delay || 0,
      repeat: t.iterations === Infinity ? "infinite" : t.iterations, direction: t.direction, easing: t.easing,
      frames: k.map(f => ({at: f.computedOffset, easing: f.easing, transform: f.transform || "", rotate: f.rotate || ""}))};
  })}));
  M.measure = (sel, p) => all(sel).map(el => {
    for (const a of fresh(el)) { const t = time(a); put(a, t.delay + t.dur * p - (p === 1 ? EPS : 0)); }
    return read(el);
  });
  M.scene = (sel, p) => {
    const list = all(sel).flatMap(fresh), ends = list.map(a => time(a)).map(t => t.delay + t.dur), end = Math.max(0, ...ends);
    list.forEach((a, i) => put(a, Math.min(end * p, ends[i] - EPS)));
    return true;
  };
  M.color = v => rgba(v);
  M.point = sel => {
    const el = all(sel)[0];
    if (!el) return null;
    el.scrollIntoView({block: "center", inline: "center", behavior: "instant"});
    const r = el.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2, hit = document.elementFromPoint(x, y);
    return {x, y, tag: el.tagName.toLowerCase(), type: (el.type || "").toLowerCase(), hit: !!hit && (el.contains(hit) || !!hit.closest("label")?.contains(el))};
  };
  M.focus = sel => { const el = all(sel)[0]; if (!el) return false; el.focus({focusVisible: true}); return document.activeElement === el; };
  M.set = (sel, attr, value) => { const l = all(sel); l.forEach(el => el.setAttribute(attr, value)); return l.length > 0; };
  M.choose = sel => {
    const el = all(sel)[0];
    if (el.tagName === "SELECT") el.selectedIndex = (el.selectedIndex + 1) % Math.max(1, el.options.length);
    else el.value = el.type === "range" || el.type === "number" ? String((+el.value || 0) + 1) : el.value + "1";
    for (const n of ["input", "change"]) el.dispatchEvent(new Event(n, {bubbles: true}));
    return true;
  };
  M.scroll = (sel, scroller, across, p) => {
    const el = all(sel)[0], size = e => across ? e.scrollWidth - e.clientWidth : e.scrollHeight - e.clientHeight;
    let box = scroller ? all(scroller)[0] : null;
    if (scroller && !box) return null;
    if (!box) { const a = document.getAnimations().find(a => a.effect && a.effect.target === el && scrolled(a)); box = a && a.timeline.source; }
    for (let e = el.parentElement; !box && e; e = e.parentElement)
      if (e !== document.body && size(e) > 0 && /auto|scroll/.test(across ? style(e).overflowX : style(e).overflowY)) box = e;
    box = box || document.scrollingElement;
    box.scrollTo({[across ? "left" : "top"]: size(box) * p, behavior: "instant"});
    return size(box);
  };
  M.read = sel => all(sel).map(read);
  window.__ccMotion = M;
})();"""


def find_chrome():
    for name in CHROME_NAMES:
        path = shutil.which(name)
        if path:
            return path
    return MAC_CHROME if os.access(MAC_CHROME, os.X_OK) else None


class BrowserGone(Exception):
    pass


class PageError(Exception):
    pass


class Browser:
    """One headless Chrome spoken to over its debugging pipe."""

    def __init__(self, chrome, profile, size):
        self.size, self.seq, self.buf = size, 0, b""
        child_in, self.w = os.pipe()
        self.r, child_out = os.pipe()

        def wire():
            a, b = os.dup(child_in), os.dup(child_out)
            os.dup2(a, 3)
            os.dup2(b, 4)
        try:
            self.proc = subprocess.Popen(
                [chrome, *CHROME_ARGS, f"--window-size={size[0]},{size[1]}", "--remote-debugging-pipe",
                 f"--user-data-dir={profile}", "about:blank"],
                preexec_fn=wire, close_fds=False, start_new_session=True,
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError as exc:
            raise NotCompared(f"Chrome 을 띄울 수 없다 ({exc.__class__.__name__})")
        finally:
            os.close(child_in)
            os.close(child_out)

    def call(self, method, params=None, session=None, limit=20.0):
        self.seq += 1
        msg = {"id": self.seq, "method": method, "params": params or {}}
        if session:
            msg["sessionId"] = session
        until = time.monotonic() + limit
        try:
            data = json.dumps(msg).encode() + b"\0"
            while data:
                data = data[os.write(self.w, data):]
        except OSError:
            raise BrowserGone("브라우저가 끝났다")
        while True:
            while b"\0" not in self.buf:
                left = until - time.monotonic()
                if left <= 0 or not select.select([self.r], [], [], left)[0]:
                    raise PageError("브라우저 응답 없음")
                got = os.read(self.r, 1 << 16)
                if not got:
                    raise BrowserGone("브라우저가 끝났다")
                self.buf += got
            one, self.buf = self.buf.split(b"\0", 1)
            got = json.loads(one)
            if got.get("id") == self.seq:
                if "error" in got:
                    raise PageError(got["error"].get("message", method))
                return got.get("result", {})

    def close(self):
        # The browser was started as its own session, so this group holds the
        # processes it started and nothing else.
        try:
            os.killpg(self.proc.pid, signal.SIGKILL)
        except (OSError, PermissionError):
            self.proc.kill()
        self.proc.wait()
        for fd in (self.w, self.r):
            os.close(fd)


class Page:
    def __init__(self, browser, url, watch, holes, reduce=False, rate=0):
        self.b = browser
        self.target = browser.call("Target.createTarget", {"url": "about:blank"}).get("targetId")
        try:
            self.sid = browser.call("Target.attachToTarget", {"targetId": self.target, "flatten": True}).get("sessionId")
            self.cmd("Page.enable")
            self.cmd("Animation.enable")
            self.cmd("Animation.setPlaybackRate", {"playbackRate": rate})
            self.cmd("Emulation.setDeviceMetricsOverride", {"width": browser.size[0], "height": browser.size[1],
                                                            "deviceScaleFactor": 1, "mobile": False})
            self.cmd("Emulation.setEmulatedMedia", {"features": [
                {"name": "prefers-reduced-motion", "value": "reduce" if reduce else "no-preference"},
                {"name": "prefers-color-scheme", "value": "light"}]})
            self.cmd("Page.addScriptToEvaluateOnNewDocument",
                     {"source": LIBRARY.replace("WATCH", json.dumps(watch), 1)})
            failed = self.cmd("Page.navigate", {"url": url}).get("errorText")
            if failed:
                raise Unsure(f"페이지를 열지 못함 ({failed})")
            until = time.monotonic() + 10
            while True:
                try:
                    if self.js("ready", holes):
                        break
                except PageError:
                    pass
                if time.monotonic() > until:
                    raise Unsure("페이지가 10초 안에 그려지지 않음")
                time.sleep(0.05)
            time.sleep(0.2)
        except BaseException:
            self.close()
            raise

    def cmd(self, method, params=None):
        return self.b.call(method, params, self.sid)

    def js(self, name, *args):
        expr = f"__ccMotion.{name}({', '.join(json.dumps(a) for a in args)})"
        got = self.cmd("Runtime.evaluate", {"expression": expr, "returnByValue": True, "awaitPromise": True})
        if "exceptionDetails" in got:
            raise PageError(f"{name} 실행 실패")
        return got.get("result", {}).get("value")

    def mouse(self, kind, x, y):
        extra = {} if kind == "mouseMoved" else {"button": "left", "clickCount": 1}
        self.cmd("Input.dispatchMouseEvent", {"type": kind, "x": x, "y": y, **extra})

    def shot(self, path):
        data = self.cmd("Page.captureScreenshot", {"format": "png"}).get("data", "")
        with open(path, "wb") as f:
            f.write(base64.b64decode(data))
        print(f"장면\t{path}")

    def close(self):
        try:
            self.b.call("Target.closeTarget", {"targetId": self.target}, limit=5)
        except (PageError, BrowserGone):
            pass


class Step:
    """One thing that starts a motion: real input, or an attribute to write."""

    def __init__(self, on, selector, setter=None):
        self.on, self.selector, self.setter = on, selector, setter
        self.acts = bool(setter) or on in INPUTS

    def run(self, page):
        if self.setter:
            if not page.js("set", self.setter["target"], self.setter["attr"], self.setter["value"]):
                raise Unsure("set 의 대상 요소를 찾지 못함")
            return
        spot = page.js("point", self.selector)
        if not spot:
            raise Unsure("계기 요소를 찾지 못함")
        if self.on == "focus":
            if not page.js("focus", self.selector):
                raise Unsure("계기 요소에 포커스를 줄 수 없음")
            return
        if not spot["hit"]:
            raise Unsure("계기 요소가 가려져 누를 수 없음")
        page.mouse("mouseMoved", spot["x"], spot["y"])
        if self.on == "hover":
            return
        # What the pointer itself moves (hover, then press) is ended before the
        # next input, so only the motion under test is left as new.
        time.sleep(0.05)
        page.js("settle", None)
        if self.on == "change" and (spot["tag"] in ("select", "textarea") or (
                spot["tag"] == "input" and spot["type"] not in ("checkbox", "radio"))):
            page.js("choose", self.selector)
            return
        page.mouse("mousePressed", spot["x"], spot["y"])
        if self.on == "press":
            return
        time.sleep(0.05)
        page.js("settle", None)
        page.mouse("mouseReleased", spot["x"], spot["y"])


class Job:
    """`shares(other item)` tells whether that motion moves the same element. A
    selector instead of a yes or no is looked up in the page."""

    def __init__(self, item, url, target, steps, shares, holes=False, scroller=None, note=""):
        self.item, self.url, self.target, self.steps = item, url, target, steps
        self.shares, self.holes, self.scroller, self.note = shares, holes, scroller, note
        self.beside = []
        # Started by no act of its own, but by what an earlier motion does.
        self.waits = not steps[-1].acts and bool(item["trigger"].get("after"))


def act_of(item, by_id):
    """The act that starts the item: its own, or that of the motion it waits for."""
    while item["trigger"]["on"] not in INPUTS and "set" not in item["trigger"]:
        item = by_id.get(item["trigger"].get("after"))
        if item is None:
            return ("load", None, None)
    return tuple(item["trigger"].get(k) for k in ("on", "by", "after"))


def beside(item, items, shares):
    """The other motions of the same element that the act starting `item` starts."""
    by_id = {i["id"]: i for i in items}
    act = act_of(item, by_id)
    return [i for i in items if i["id"] != item["id"] and shares(i)
            and (act_of(i, by_id) == act or act_of(i, by_id)[0] in STARTS_TOO.get(act[0], ()))]


def start(page, job):
    """Run every step that acts. When the last one, the motion's own trigger,
    does not, the motion begins with the act before it, so what that act began
    on the target is left for `own_motions` to sort."""
    acts = [s for s in job.steps if s.acts]
    if acts or job.waits:
        page.js("settle", None if acts else job.target)
    for step in acts:
        step.run(page)
        if step is not job.steps[-1]:
            time.sleep(0.15)
            stayed(page)
            page.js("settle", job.target if step is acts[-1] else None)


def stayed(page):
    try:
        if page.js("stayed"):
            return
    except PageError:
        pass
    raise Unsure("문서 이동")


def collect(page, job, wait, tokens, reduce=False):
    """The new motions of the target, after they had `wait` seconds to begin."""
    until = time.monotonic() + wait
    while True:
        time.sleep(0.05)
        stayed(page)
        got = own_motions(page, job, tokens, reduce)
        if any(e["anims"] for e in got):
            time.sleep(0.05)
            return own_motions(page, job, tokens, reduce)
        if time.monotonic() > until:
            return got


def own_motions(page, job, tokens, reduce=False):
    """The new motions of the target without those that belong to a motion
    beside this one. Those are ended, which also lets a motion begin that waits
    for the end of an earlier one."""
    got, drop = page.js("motions", job.target) or [], set()
    for n, el in enumerate([e for e in got if e["anims"]]):
        others = [[i for i in job.beside if carried(i, reduce) & set(a["props"])] for a in el["anims"]]
        both = []
        for a, near in zip(el["anims"], others):
            if near and carried(job.item, reduce) & set(a["props"]):
                both.append((a, near))
            elif near and job.waits:
                drop.add(a["id"])
        # An animation of a property both motions name goes by its clock.
        ours = [a["id"] for a, _ in both if fits(job.item, a, n, tokens, reduce)] \
            or [a["id"] for a, near in both if not any(fits(i, a, n, tokens, reduce) for i in near)]
        if ours or job.waits:
            drop |= {a["id"] for a, _ in both} - set(ours)
    if drop:
        page.js("settle", job.target, [a["id"] for e in got for a in e["anims"] if a["id"] not in drop])
        for e in got:
            e["anims"] = [a for a in e["anims"] if a["id"] not in drop]
    return got


def spec_props(item):
    out = []
    for f in item["frames"]:
        out += [p for p in f if p != "at" and p not in out]
    return out


def carried(item, reduce=False):
    """The animated CSS properties that carry the item's motion."""
    out = {c for p in spec_props(item) for c in CARRIERS.get(p, (camel(p),))}
    return out | {"opacity"} if reduce and item["reduced"]["do"] == "짧은 페이드" else out


def clock_of(item, tokens):
    """Duration, delay and stagger in ms, None for one that has no value."""
    return tuple(spec_value(v, tokens, to_ms) for v in (item["duration"], item.get("delay", "0ms"), item.get("stagger", "0ms")))


def fits(item, anim, n, tokens, reduce):
    """Whether the animation of the n-th moving element runs on the item's clock."""
    if "scroll" in item or anim["scroll"]:
        return "scroll" in item and anim["scroll"]
    if reduce and item["reduced"]["do"] == "짧은 페이드":
        length = spec_value(item["reduced"]["duration"], tokens, to_ms)
        return length is not None and abs(anim["duration"] - length) <= 0.5
    length, delay, gap = clock_of(item, tokens)
    return None not in (length, delay, gap) and abs(anim["duration"] - length) <= 0.5 \
        and abs(anim["delay"] - (delay + n * gap)) <= 0.5 and anim["repeat"] == item.get("repeat", 1)


def camel(name):
    return re.sub(r"-([a-z])", lambda m: m.group(1).upper(), name)


def matrix_parts(m):
    """translate, scale, rotation (degrees) of a computed style's transforms."""
    nums = [float(x) for x in re.findall(NUM, (m["transform"] or "").partition("(")[2])]
    if len(nums) == 16:
        nums = [nums[0], nums[1], nums[4], nums[5], nums[12], nums[13]]
    a, b, c, d, x, y = nums if len(nums) == 6 else (1, 0, 0, 1, 0, 0)
    sx = math.hypot(a, b)
    sy = (a * d - b * c) / sx if sx else math.hypot(c, d)
    turn = math.degrees(math.atan2(b, a)) if sx else 0.0
    def own(name):
        v = m.get(name) or "none"
        return [] if v == "none" else v.split()
    move = [number_of(v, LENGTH_RE) for v in own("translate")]
    for k, got in enumerate(move[:2]):
        px = 0 if got is None else got[0] * ((m["ow"], m["oh"])[k] / 100 if got[1] == "%" else 1)
        x, y = (x + px, y) if k == 0 else (x, y + px)
    grow = [float(v) for v in own("scale") if re.match("^" + NUM + "$", v)]
    if grow:
        sx, sy = sx * grow[0], sy * (grow[1] if len(grow) > 1 else grow[0])
    for v in own("rotate"):
        turn += degrees(v) or 0
    return {"translateX": x, "translateY": y, "scaleX": sx, "scaleY": sy, "rotate": turn}


def degrees(v):
    got = number_of(v, ANGLE_RE)
    return None if got is None else got[0] * {None: 1, "deg": 1, "turn": 360, "rad": 180 / math.pi}[got[1]]


def wanted(prop, value, m, page, tokens):
    """The spec's value in the unit it is measured in, or None."""
    if prop in RATIO_PROPS:
        got = number_of(value, LENGTH_RE)
        return None if got is None or got[1] not in (None, "%") else got[0] / (100 if got[1] else 1)
    if prop == "rotate":
        return degrees(value)
    if prop in COLOR_PROPS:
        v = resolve(tokens[value], tokens) if value in tokens else None
        return page.js("color", v) if v else None
    got = number_of(value, LENGTH_RE)
    if got is None or (got[1] is None and got[0] != 0) or (got[1] == "%" and prop in ("width", "height")):
        return None
    own = m["ow"] if prop == "translateX" else m["oh"]
    return got[0] * {None: 1, "px": 1, "%": own / 100, "rem": m["rem"], "em": m["em"],
                     "vw": m["vw"] / 100, "vh": m["vh"] / 100}[got[1]]


def measured(prop, m):
    if prop in ("opacity", "width", "height") or prop in COLOR_PROPS:
        return m[prop]
    parts = matrix_parts(m)
    return [parts["scaleX"], parts["scaleY"]] if prop == "scale" else parts[prop]


def differs(prop, want, have):
    if prop in COLOR_PROPS:
        return any(abs(a - b) > 0.02 * 255 for a, b in zip(want, have))
    if prop == "scale":
        return any(abs(want - h) > 0.02 for h in have)
    if prop == "rotate":
        return abs((want - have + 180) % 360 - 180) > 1
    return abs(want - have) > (1 if prop in LENGTH_PROPS else 0.02) + 1e-9


def show(v):
    if isinstance(v, (list, tuple)):
        return "(" + ", ".join(show(x) for x in v) + ")"
    return f"{v:.2f}".rstrip("0").rstrip(".") if is_number(v) else str(v)


def spec_value(value, tokens, reader):
    return reader(resolve(tokens[value], tokens) if value in tokens else value)


def anim_easing(anim):
    """A transition keeps its curve on the effect, a CSS animation on its
    keyframes; a script animation may use either."""
    effect = to_ease(anim["easing"])
    frame = to_ease(anim["frames"][0]["easing"]) if anim["frames"] else None
    if anim["kind"] == "CSSTransition":
        return effect
    if anim["kind"] == "CSSAnimation":
        return frame
    return frame if same_ease(effect, to_ease("linear")) else effect


def judge_timing(item, moving, tokens, bad, dim):
    """The clock of every animation that carries a property of the spec."""
    length, delay, gap = clock_of(item, tokens)
    curve = spec_value(item["easing"], tokens, to_ease)
    if None in (length, delay, gap):
        dim.append("명세의 시간을 값으로 풀지 못함")
        return
    if curve is None:
        dim.append("명세의 이징을 값으로 풀지 못함")
    for n, el in enumerate(moving):
        for a in el["anims"]:
            if not carried(item) & set(a["props"]):
                continue
            if a["scroll"]:
                bad.append("시간이 아니라 스크롤로 움직임")
                continue
            if abs(a["duration"] - length) > 0.5:
                bad.append(f"시간 {show(a['duration'])}ms (명세 {show(length)}ms)")
            if abs(a["delay"] - (delay + n * gap)) > 0.5:
                bad.append(f"지연 {show(a['delay'])}ms (명세 {show(delay + n * gap)}ms)")
            if a["repeat"] != item.get("repeat", 1):
                bad.append(f"반복 {a['repeat']} (명세 {item.get('repeat', 1)})")
            if a["direction"] != item.get("direction", "normal"):
                bad.append(f"방향 {a['direction']} (명세 {item.get('direction', 'normal')})")
            if curve is not None and not same_ease(anim_easing(a), curve):
                bad.append(f"이징 {a['easing'] if a['kind'] == 'CSSTransition' or not a['frames'] else a['frames'][0]['easing']}"
                           f" (명세 {item['easing']})")


def keyframe_turn(el, p):
    """The angle written in the keyframe at p: a full turn reads as 0 once
    computed, so the written one is what tells it from no turn."""
    for a in el["anims"]:
        for f in a["frames"]:
            if abs(f["at"] - p) < 1e-6:
                m = re.search(r"rotateZ?\(([^()]*)\)", f["transform"])
                got = degrees(m.group(1)) if m else degrees(f["rotate"]) if f["rotate"] else None
                if got is not None:
                    return got
    return None


def judge_values(item, page, where, elements, bad, dim, tokens, want_at=None, keep=None):
    """Compare the measured style of each moving element with the frame values.
    `elements` is [(measured style, motions entry)]."""
    for prop in spec_props(item):
        if prop not in CARRIERS:
            dim.append(f"대조하지 않는 속성 {prop}")
            continue
        for m, el in elements:
            want = want_at(prop, m) if want_at else wanted(prop, keep[prop], m, page, tokens) if prop in keep else ()
            if want == ():
                continue
            if want is None:
                dim.append(f"{prop} 의 명세 값을 풀지 못함")
                continue
            turn = keyframe_turn(el, where) if prop == "rotate" and el else None
            have = measured(prop, m)
            off = abs(turn - want) > 1 if turn is not None else differs(prop, want, have)
            if off:
                bad.append(f"{round(where * 100)}% 의 {prop} {show(turn if turn is not None else have)} (명세 {show(want)})")


def follows_size(prop, looks):
    """Whether a move is one unchanged percentage of a size that changes."""
    side = {"translateX": "ow", "translateY": "oh"}.get(prop)
    if side is None:
        return False
    full = max(looks, key=lambda m: m[side])
    return full[side] > 0 and not any(
        differs(prop, measured(prop, full) / full[side] * m[side], measured(prop, m)) for m in looks)


def judge_unnamed(job, css, looks, bad):
    """What the animated properties `css` of one element really move, over its
    measured styles `looks`, without this motion or one beside it naming it."""
    named = {p for i in [job.item] + job.beside for p in spec_props(i)}
    if "scale" in named:
        named |= {"scaleX", "scaleY"}
    extra = []
    for prop, by in CARRIERS.items():
        if prop == "scale" or prop in named or not css & set(by):
            continue
        # A size of 0 has no angle.
        seen = [measured(prop, m) for m in looks if prop != "rotate" or matrix_parts(m)["scaleX"] > 0.01]
        if any(differs(prop, seen[0], v) for v in seen[1:]) and not follows_size(prop, looks):
            extra.append(prop)
    if extra:
        bad.append(f"명세에 없는 움직임 {', '.join(extra)}")


def judge_reduced(job, got, tokens, bad):
    """What still moves with reduced motion on."""
    item = job.item
    todo = item["reduced"]["do"]
    live = [a for e in got for a in e["anims"] if a["scroll"] or a["duration"] > 1]
    carriers = carried(item) | COMPARED - {c for i in job.beside for c in carried(i, True)}
    if todo in ("없앰", "즉시"):
        moving = sorted({p for a in live for p in a["props"] if p in carriers})
        if moving:
            bad.append(f"동작 줄이기에서 {', '.join(moving)} 가 움직임 (명세 {todo})")
    elif todo == "짧은 페이드":
        length = spec_value(item["reduced"]["duration"], tokens, to_ms)
        fades = [a for a in live if "opacity" in a["props"]]
        other = sorted({p for a in live for p in a["props"] if p in carriers and p != "opacity"})
        if other:
            bad.append(f"동작 줄이기에서 {', '.join(other)} 가 움직임 (명세 짧은 페이드)")
        if not fades:
            bad.append("동작 줄이기에서 짧은 페이드가 없음")
        elif length is not None and any(abs(a["duration"] - length) > 0.5 for a in fades):
            bad.append(f"동작 줄이기의 페이드 {show(fades[0]['duration'])}ms (명세 {show(length)}ms)")
    elif not live:
        bad.append("동작 줄이기에서 멈춤 (명세 유지)")


def percent(v, size):
    got = (float(v), None) if is_number(v) else number_of(v, LENGTH_RE)
    if got is None or (got[1] not in ("%", "px") and got[0] != 0):
        return None
    return got[0] / size if got[1] == "px" else got[0] / 100


def play_scroll(page, job, tokens, bad, dim, scene):
    item = job.item
    across = item["scroll"]["axis"] in ("inline", "x")
    curve = spec_value(item.get("easing", "linear"), tokens, to_ease)
    anims, looks = [a for e in own_motions(page, job, tokens)[:1] for a in e["anims"]], []
    for p, name in ((0, "1-시작"), (0.5, "2-중간"), (1, "3-끝")):
        size = page.js("scroll", job.target, job.scroller, across, p)
        if size is None:
            raise Unsure("스크롤되는 요소를 찾지 못함")
        if size <= 0:
            raise Unsure("스크롤할 거리가 없음")
        time.sleep(0.2)
        now = page.js("read", job.target) or []
        looks += now[:1]
        page.shot(scene(name))
        lo, hi = percent(item["scroll"]["from"], size), percent(item["scroll"]["to"], size)
        if lo is None or hi is None or hi <= lo:
            dim.append("스크롤 구간을 값으로 풀지 못함")
            continue
        q = min(1.0, max(0.0, (p - lo) / (hi - lo)))

        def want_at(prop, m):
            marks = [(f["at"] / 100, f[prop]) for f in item["frames"] if prop in f]
            left = max((k for k in marks if k[0] <= q), default=marks[0])
            right = min((k for k in marks if k[0] >= q), default=marks[-1])
            a, b = (wanted(prop, k[1], m, page, tokens) for k in (left, right))
            t = 0.0 if left[0] == right[0] else ease_at(curve, (q - left[0]) / (right[0] - left[0]))
            if a is None or b is None or t is None:
                return None
            return [x + (y - x) * t for x, y in zip(a, b)] if isinstance(a, list) else a + (b - a) * t
        judge_values(item, page, p, [(m, None) for m in now[:1]], bad, dim, tokens, want_at=want_at)
    # A page that follows the scroll from script has no animation to name its
    # properties; what runs on the clock meanwhile is not the scroll's.
    linked = {c for a in anims if a["scroll"] for c in a["props"]}
    judge_unnamed(job, linked or COMPARED - {c for a in anims for c in a["props"]}, looks, bad)


def play_timed(page, job, tokens, bad, dim, scene):
    item, got = job.item, collect(page, job, 0.6, tokens)
    moving = [e for e in got if e["anims"]]
    if not moving:
        if any(e["drawn"] >= 4 for e in got):
            raise Unsure("스크립트가 프레임마다 직접 그림")
        bad.append("움직임이 일어나지 않음")
        return
    page.js("settle", job.target)
    judge_timing(item, moving, tokens, bad, dim)
    for prop in spec_props(item):
        values = {str(f[prop]) for f in item["frames"] if prop in f}
        carried = CARRIERS.get(prop, (camel(prop),))
        if len(values) > 1 and not any(set(carried) & set(a["props"]) for e in moving for a in e["anims"]):
            bad.append(f"{prop} 가 움직이지 않음")
    # A full turn looks the same at its ends and its middle, not at a quarter.
    looks = [page.js("measure", job.target, p) for p in (0, 0.25, 0.5, 0.75, 1)]
    for n, el in enumerate(got):
        judge_unnamed(job, {c for a in el["anims"] for c in a["props"]}, [now[n] for now in looks if n < len(now)], bad)
    # A curve over the whole effect bends the time between keyframes, so only
    # the two ends of such an animation can be read by offset.
    whole = any(a["kind"] != "CSSAnimation" and not same_ease(to_ease(a["easing"]), to_ease("linear"))
                for e in moving for a in e["anims"])
    backward = item.get("direction", "normal") in ("reverse", "alternate-reverse")
    for f in item["frames"]:
        p = f["at"] / 100
        if whole and 0 < p < 1:
            dim.append(f"{f['at']}% 의 값을 따로 읽지 못함")
            continue
        now = page.js("measure", job.target, 1 - p if backward else p)
        pairs = [(m, e) for m, e in zip(now, got) if e["anims"]]
        judge_values(item, page, p, pairs, bad, dim, tokens, keep=f)
    for p, name in ((0, "1-시작"), (0.5, "2-중간"), (1, "3-끝")):
        page.js("scene", job.target, p)
        page.shot(scene(name))


def play(browser, job, tokens, scene):
    """(result, reason) of one motion."""
    bad, dim, item = [], [], job.item
    scrolls = "scroll" in item
    page = None
    try:
        # A scroll-linked motion follows the scroll position, not the clock, so
        # its page runs at the normal rate.
        page = Page(browser, job.url, job.target, job.holes, rate=1 if scrolls else 0)
        start(page, job)
        stayed(page)
        if not page.js("motions", job.target):
            time.sleep(0.3)
            if not page.js("motions", job.target):
                raise Unsure("움직이는 요소를 찾지 못함")
        near = [(i, job.shares(i)) for i in job.beside]
        job.beside = [i for i, where in near if not isinstance(where, str) or page.js("meet", job.target, where)]
        (play_scroll if scrolls else play_timed)(page, job, tokens, bad, dim, scene)
        page.close()
        page = None
        page = Page(browser, job.url, job.target, job.holes, reduce=True)
        start(page, job)
        judge_reduced(job, collect(page, job, 0.3, tokens, reduce=True), tokens, bad)
        page.js("settle", None)
        page.shot(scene("4-줄이기"))
    except Unsure as exc:
        dim.append(str(exc))
    except PageError as exc:
        dim.append(str(exc))
    finally:
        if page:
            page.close()
    verdict = "어긋남" if bad else "확인 못함" if dim else "일치"
    reasons = list(dict.fromkeys(bad + dim)) or ["명세와 같음"]
    return verdict, " · ".join(reasons + ([job.note] if job.note else []))


# --- frames and compare ----------------------------------------------------

def parse_size(text):
    m = re.match(r"^([1-9]\d*)x([1-9]\d*)$", text)
    if not m:
        raise InputError(f"--size 는 WxH 꼴이어야 한다: {text}")
    return int(m.group(1)), int(m.group(2))


def check_out(path):
    if not os.path.isdir(path):
        raise InputError(f"--out 디렉터리가 없다: {path}")
    try:
        inside = subprocess.run(["git", "rev-parse", "--git-dir"], cwd=path, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        inside = False
    if inside:
        raise InputError(f"--out 은 git 트리 밖이어야 한다: {path}")
    return os.path.realpath(path)


def playable(args):
    """The screen whose spec can be played, or the exit status to end with."""
    screen = Screen(args.screen)
    if not screen.blocks:
        print("대조 없음 — 모션 명세 없음")
        return None
    if screen.spec is None:
        raise NotCompared("모션 명세를 읽을 수 없다 — " + (screen.spec_error or "블록이 둘 이상"))
    if not screen.items():
        print("대조 없음 — 움직이는 모션 없음")
        return None
    return screen


def run_jobs(screen, args, make_job, serve=None):
    """Play every item. make_job(item) returns a Job or raises Unsure."""
    out, size = check_out(args.out), parse_size(args.size)
    tokens = tokens_of(screen.token_rules + screen.rules)
    broken = {f[3] for f in spec_findings(screen, tokens) if f[0] in ("motion-spec", "motion-reduced") and f[3]
              and "안에 이 요소의 스타일이 없음" not in f[2]}
    sound = [i for i in screen.items() if isinstance(i.get("id"), str) and ID_RE.match(i["id"]) and i["id"] not in broken]
    chrome = find_chrome()
    if not chrome:
        raise NotCompared("Chrome 없음")
    work = tempfile.mkdtemp(prefix="visual-motion.")
    browser = None
    try:
        base = serve(work)
        browser = Browser(chrome, os.path.join(work, "profile"), size)
        try:
            browser.call("Browser.getVersion", limit=60)
        except (PageError, BrowserGone) as exc:
            raise NotCompared(f"Chrome 이 답하지 않는다 ({exc})")
        gone = None
        for item in screen.items():
            ident = item.get("id")
            if not isinstance(ident, str) or not ID_RE.match(ident):
                print(f"대조\t{screen.id}\t-\t확인 못함\t명세 형식 오류")
                continue
            try:
                if ident in broken:
                    raise Unsure("명세 형식 오류")
                if gone:
                    raise Unsure(gone)
                job = make_job(item, base)
                job.beside = beside(item, sound, job.shares)
                verdict, reason = play(browser, job, tokens,
                                       lambda name: os.path.join(out, f"{screen.id}.{ident}.{name}.png"))
            except Unsure as exc:
                verdict, reason = "확인 못함", str(exc)
            except BrowserGone as exc:
                gone = str(exc)
                verdict, reason = "확인 못함", gone
            print(f"대조\t{screen.id}\t{ident}\t{verdict}\t{reason}", flush=True)
    finally:
        if browser:
            browser.close()
        shutil.rmtree(work, ignore_errors=True)
    return 0


def mark(name, ident):
    return f'[{name}~="{ident}"]'


def one_element(screen, item, other):
    """Whether the screen marks some element as moved by both."""
    moved = screen.marked("data-motion", item["id"])
    return any(e in moved for e in screen.marked("data-motion", other["id"]))


def chain_of(screen, item):
    """The items to start before this one, first first."""
    by_id, out = {i.get("id"): i for i in screen.items()}, []
    cur = item["trigger"].get("after")
    while cur:
        out.insert(0, by_id[cur])
        cur = by_id[cur]["trigger"].get("after")
    return out


def relative_refs(screen):
    """Relative paths the screen calls, without the runtime."""
    refs = []
    for el in screen.elements:
        for name in ("src", "href", "poster", "data", "xlink:href"):
            if el.get(name):
                refs.append(el.get(name))
        refs += [part.split()[0] for part in (el.get("srcset") or "").split(",") if part.split()]
    refs += [m.group(2) for m in re.finditer(r"url\(\s*([\"']?)(.*?)\1\s*\)", screen.source)]
    out = []
    for ref in refs:
        ref = urllib.parse.unquote(ref.strip().split("#")[0].split("?")[0])
        if ref and not re.match(r"^([A-Za-z][A-Za-z0-9+.-]*:|/)", ref) and os.path.normpath(ref) != "support.js":
            out.append(os.path.normpath(ref))
    return sorted(set(out))


def cmd_frames(args):
    if args.runtime and not os.path.isfile(args.runtime):
        raise InputError(f"--runtime 파일이 없다: {args.runtime}")
    check_out(args.out)
    parse_size(args.size)
    screen = playable(args)
    if screen is None:
        return 0

    def stage(work):
        # The screen sits some levels down so that a `../` reference still lands
        # inside the temporary directory.
        levels = 6
        here = os.path.join(work, "page", *["d"] * levels)
        os.makedirs(here)
        shutil.copyfile(screen.path, os.path.join(here, "screen.html"))
        for ref in relative_refs(screen):
            src = os.path.join(os.path.dirname(os.path.abspath(screen.path)), ref)
            if ref.count("..") <= levels and os.path.isfile(src):
                dst = os.path.normpath(os.path.join(here, ref))
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copyfile(src, dst)
        if args.runtime:
            shutil.copyfile(args.runtime, os.path.join(here, "support.js"))
        return "file://" + urllib.parse.quote(os.path.join(here, "screen.html"))

    def make_job(item, base):
        steps = chain_of(screen, item) + [item]
        if screen.dc and not args.runtime and any(i["trigger"]["on"] in ("click", "change", "navigate") for i in steps):
            raise Unsure("런타임 없음")
        note = "상태를 직접 바꿔 재생" if item["trigger"].get("set") else ""
        return Job(item, base, mark("data-motion", item["id"]),
                   [Step(i["trigger"]["on"], mark("data-motion-trigger", i["id"]), i["trigger"].get("set")) for i in steps],
                   functools.partial(one_element, screen, item), holes=screen.dc and bool(args.runtime), note=note)
    return run_jobs(screen, args, make_job, serve=stage)


def read_map(path):
    def wrong(why):
        raise InputError(f"--map 문법 오류: {why}")
    try:
        got = json.loads(read_text(path))
    except ValueError:
        wrong("JSON 이 아님")
    if not isinstance(got, dict) or set(got) != {"v", "items"} or got["v"] != 1 or isinstance(got["v"], bool) \
            or not isinstance(got["items"], dict):
        wrong('{"v": 1, "items": {…}} 꼴이 아님')
    for ident, e in got["items"].items():
        if not ID_RE.match(ident) or not isinstance(e, dict):
            wrong(f"{ident} 가 모션 id 와 객체의 짝이 아님")
        if not set(e) <= {"path", "target", "trigger", "before", "scroller"}:
            wrong(f"{ident} 에 모르는 키가 있음")
        if not is_text(e.get("path")) or not e["path"].startswith("/") or not is_text(e.get("target")):
            wrong(f"{ident} 에 / 로 시작하는 path 와 target 이 없음")
        if any(k in e and not is_text(e[k]) for k in ("trigger", "scroller")):
            wrong(f"{ident} 의 trigger 나 scroller 가 선택자가 아님")
        before = e.get("before", [])
        if not isinstance(before, list) or not all(
                isinstance(b, dict) and set(b) == {"on", "selector"} and b["on"] in BEFORE and is_text(b["selector"])
                for b in before):
            wrong(f"{ident} 의 before 가 {{on, selector}} 의 목록이 아님")
    return got["items"]


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def cmd_compare(args):
    places = read_map(args.map)
    if not os.path.isdir(args.root):
        raise InputError(f"--root 디렉터리가 없다: {args.root}")
    check_out(args.out)
    parse_size(args.size)
    if not os.path.isfile(os.path.join(args.root, "index.html")):
        raise NotCompared("--root 에 index.html 이 없다")
    screen = playable(args)
    if screen is None:
        return 0
    root = os.path.realpath(args.root)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(QuietHandler, directory=root))
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def make_job(item, base):
        place = places.get(item["id"])
        if place is None:
            raise Unsure("맵에 없는 id")
        file = urllib.parse.unquote(place["path"].split("#")[0].split("?")[0]).lstrip("/")
        found = os.path.realpath(os.path.join(root, file))
        if found != root and not found.startswith(root + os.sep) or not (
                os.path.isfile(found) or os.path.isfile(os.path.join(found, "index.html"))):
            raise Unsure(f"빌드에 {place['path']} 가 없음")
        steps = [Step(b["on"], b["selector"]) for b in place.get("before", [])]
        if not steps:
            for i in chain_of(screen, item):
                if i["trigger"]["on"] in INPUTS:
                    if i["id"] not in places:
                        raise Unsure("앞선 모션이 맵에 없음")
                    p = places[i["id"]]
                    steps.append(Step(i["trigger"]["on"], p.get("trigger", p["target"])))
        steps.append(Step(item["trigger"]["on"], place.get("trigger", place["target"])))

        def shares(other):
            there = places.get(other["id"])
            if there is None:
                return one_element(screen, item, other)
            return there["path"] == place["path"] and (there["target"] == place["target"] or there["target"])
        return Job(item, base + urllib.parse.quote(place["path"], safe="/?#=&%"), place["target"], steps, shares,
                   scroller=place.get("scroller"))
    try:
        return run_jobs(screen, args, make_job, serve=lambda work: f"http://127.0.0.1:{server.server_address[1]}")
    finally:
        server.shutdown()
        server.server_close()


def main(argv):
    p = argparse.ArgumentParser(prog="visual-motion.py", allow_abbrev=False,
                                description="Check, tabulate, play and compare a visual screen's motion spec.")
    sub = p.add_subparsers(dest="cmd", required=True)
    commands = {"check": cmd_check, "system": cmd_system, "table": cmd_table,
                "frames": cmd_frames, "compare": cmd_compare}
    for name in commands:
        sp = sub.add_parser(name, allow_abbrev=False)
        if name in ("check", "table"):
            sp.add_argument("screens", nargs="+")
        elif name == "system":
            sp.add_argument("css")
            sp.add_argument("md")
        else:
            sp.add_argument("screen")
            sp.add_argument("--out", required=True)
            sp.add_argument("--size", default="1440x900")
        if name == "check":
            sp.add_argument("--tokens", required=True)
        if name in ("check", "system"):
            sp.add_argument("--require", action="store_true")
        if name == "frames":
            sp.add_argument("--runtime")
        if name == "compare":
            sp.add_argument("--root", required=True)
            sp.add_argument("--map", required=True)
    args = p.parse_args(argv)
    # Ending on a signal still runs the clean-up of the browser and its profile.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        return commands[args.cmd](args)
    except InputError as exc:
        print(f"visual-motion: {exc}", file=sys.stderr)
        return 2
    except NotCompared as exc:
        print(f"비교 안 함 — {exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
