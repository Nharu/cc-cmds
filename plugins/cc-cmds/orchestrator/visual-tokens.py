#!/usr/bin/env python3
"""Build, check and take back the token list a Design System canvas reads.

    visual-tokens.py build    TOKENS_CSS TOKENS_MD
    visual-tokens.py report   TOKENS_CSS TOKENS_MD
    visual-tokens.py verify   TOKENS_CSS TOKENS_MD --json READBACK [--fonts DIR]
    visual-tokens.py takeback TOKENS_CSS TOKENS_MD --json CANVAS --out DIR

`build` prints the `tokens.json` a Design System artifact carries as
`project/tokens.json` (and a screen canvas as `project/ds/<folder>/tokens.json`):
one key per kind the canvas draws — `color.tokens` and `color.themes`,
`type.fonts`, `type.families` and `type.groups[].styles`, `spacing.tokens`,
`radius.tokens` and `shadow.tokens`. The same input always gives the same
bytes: items in the declaration order of `tokens.css`, `ensure_ascii=False`,
indent 2 and one final newline. Every kind is written even when empty.
`type.fonts` lists the font files the `fonts.json` beside `tokens.css` carries
(`family`, `file`, `weight`, and `style` for an italic), and is empty without
one. Every subcommand exits 2 when `fonts.json`, the files of `fonts/` and the
font fingerprint line of `tokens.css` do not agree.

`report` prints one `수\t<kind>\t<n>` line per kind and one
`빠짐\t<name>\t<reason>` line per token the list does not carry.

`verify` prints the `report` lines of the local files, then `판정\t일치` (exit 0)
or one `판정\t불일치\t<reason>` line per mismatch (exit 1): the read-back file
is not JSON, it is the older top-level `tokens` shape (`옛 꼴`), it does not
fit the shape table, or it differs from the local `build` (a kind whose count
differs is named with both counts). Dropped tokens alone are no mismatch. When
fonts are carried, DIR holds the read-back font files and license texts, and a
missing `--fonts`, a missing file or other bytes is a mismatch too.

`takeback` compares the canvas file with the local `build` and writes candidate
`tokens.css` and `tokens.md` into DIR. It changes only the value bytes of
declarations that already exist: a colour in the theme it was edited in (every
declaration of that name in that theme), `{x}` written as `var(--x)`; another
kind as a literal (`별칭 풀림` on its line when the declaration was a `var()`);
a style field on the token the style points at. A token whose base value moved
also has the value cell of its `tokens.md` line changed. Values are compared
with surrounding blanks removed, inner blanks collapsed and hex colours lower
case, so a spelling difference is no edit. Names added or removed, and one
token edited to two values through two styles, are not taken. Neither is a
changed `type.fonts`, nor, when there is a `fonts.json`, a font family list
whose first family changed to one its `choices` do not name. `fonts.md`,
`fonts.json` and the files of `fonts/` are copied into DIR with the candidates.
It prints
`바뀜\t<name>\t<theme>\t<before>\t<after>[\t별칭 풀림]` and
`안받음\t<name>\t<reason>` lines, or `변경 없음`. A canvas file the shape table
cannot read prints `회수 판독 실패` and exits 1 with nothing written. No
subcommand writes a repository file; the caller moves the candidates.

Exit codes: 0 success, 1 mismatch (`verify`) or unreadable canvas file
(`takeback`), 2 usage or input error with nothing written.

THE SHAPE TABLE BELOW IS THE ONE PLACE THE OUTPUT SPELLING LIVES. `build`
writes with it and `verify` and `takeback` read with it, so when the canvas is
found to read another spelling, the table and its tests are what change.
"""

import argparse
import importlib.util
import json
import os
import re
import sys

# The record of the carried fonts is read by the helper that writes it. No
# bytecode is written: the plugin tree is not a place to leave files in.
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    "visual_fonts", os.path.join(os.path.dirname(os.path.abspath(__file__)), "visual-fonts.py"))
visual_fonts = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(visual_fonts)

# --- shape table -----------------------------------------------------------
# kind label -> (top key, list key). `color` additionally carries `themes`,
# and `type` carries `fonts`, `families` and `groups`.
LIST_KINDS = (
    ("color.tokens", "color", "tokens"),
    ("type.families", "type", "families"),
    ("spacing.tokens", "spacing", "tokens"),
    ("radius.tokens", "radius", "tokens"),
    ("shadow.tokens", "shadow", "tokens"),
)
TOP_KEYS = ("color", "type", "spacing", "radius", "shadow")
THEMES_KEY = "themes"
FONTS_KEY = "fonts"
GROUPS_KEY = "groups"
STYLES_KEY = "styles"
ITEM_NAME, ITEM_VALUE, ITEM_USAGE = "name", "value", "usage"
STYLE_NAME = "name"
STYLE_FAMILY, STYLE_SIZE, STYLE_LINE, STYLE_WEIGHT = "fontFamily", "fontSize", "lineHeight", "fontWeight"
STYLE_FIELDS = (STYLE_FAMILY, STYLE_SIZE, STYLE_LINE, STYLE_WEIGHT)
GROUP_NAME = "기본"
DEFAULT_THEME = "Light"
COUNT_KINDS = ("color.tokens", "color.themes", "type.fonts", "type.families",
               "type.groups.styles", "spacing.tokens", "radius.tokens", "shadow.tokens")

# --- reasons ---------------------------------------------------------------
R_COLOR_UNREADABLE = "캔버스가 읽지 못하는 색 값"
R_NO_KIND = "캔버스에 그 종류가 없음"
R_UNRESOLVED = "풀 수 없는 참조"
R_THEME_OVERLAP = "같은 테마의 겹친 값"
R_UNKNOWN_SELECTOR = "알 수 없는 선택자"
R_NO_BASE = "기본 테마 선언 없음"
R_THEME_COLOR_ONLY = "테마별 값은 색만 실음"
R_STYLE_LINE = "글자 스타일 줄 오류"
R_STYLE_UNUSED = "글자 스타일 묶음에 들지 않음"
R_NAMES_MOVED = "이름이 늘거나 줆"
R_STYLE_CONFLICT = "스타일 공유 토큰 충돌"
R_STYLE_FAMILY = "스타일 글꼴 참조 변경"
R_FONTS = "글꼴 파일 목록은 캔버스에서 받지 않음"
R_FIRST_FAMILY = "맨 앞 글꼴을 바꾸려면 수정 요청 으로 적어야 함"

COLOR_FUNCS = ("rgb(", "rgba(", "hsl(", "hsla(", "hwb(", "lab(", "lch(",
               "oklab(", "oklch(", "color(")
HEX_RE = re.compile(r"^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$")
SINGLE_VAR_RE = re.compile(r"^var\(\s*--([A-Za-z0-9_-]+)\s*(?:,.*)?\)$", re.S)
VAR_RE = re.compile(r"var\(\s*--([A-Za-z0-9_-]+)\s*(?:,[^()]*(?:\([^()]*\)[^()]*)*)?\)")
LENGTH_RE = re.compile(r"^-?(?:\d+\.?\d*|\.\d+)(?:px|rem|em|%|pt|vw|vh|vmin|vmax|ch|ex|lh)?$")
DATA_THEME_RE = re.compile(r"\[\s*data-theme\s*=\s*[\"']?([A-Za-z0-9_-]+)[\"']?\s*\]")
SCHEME_RE = re.compile(r"prefers-color-scheme\s*:\s*([A-Za-z-]+)")
GENERIC_FAMILIES = ("sans-serif", "serif", "monospace", "system-ui")
NAMED_COLORS = set("""
transparent currentcolor aliceblue antiquewhite aqua aquamarine azure beige bisque
black blanchedalmond blue blueviolet brown burlywood cadetblue chartreuse chocolate
coral cornflowerblue cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray
darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred
darksalmon darkseagreen darkslateblue darkslategray darkslategrey darkturquoise
darkviolet deeppink deepskyblue dimgray dimgrey dodgerblue firebrick floralwhite
forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green greenyellow grey
honeydew hotpink indianred indigo ivory khaki lavender lavenderblush lawngreen
lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen
lightgrey lightpink lightsalmon lightseagreen lightskyblue lightslategray
lightslategrey lightsteelblue lightyellow lime limegreen linen magenta maroon
mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen mediumslateblue
mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream mistyrose
moccasin navajowhite navy oldlace olive olivedrab orange orangered orchid
palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink
plum powderblue purple rebeccapurple red rosybrown royalblue saddlebrown salmon
sandybrown seagreen seashell sienna silver skyblue slateblue slategray slategrey snow
springgreen steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke
yellow yellowgreen
""".split())

COLOR_KINDS = ("color", "alias")


class InputError(Exception):
    pass


class Unresolved(Exception):
    pass


class ShapeError(Exception):
    pass


# --- CSS reading -----------------------------------------------------------

def mask_comments(text):
    """The text with every comment replaced by blanks (newlines kept), so that
    offsets into it are offsets into the original."""
    out = list(text)
    i, n, quote = 0, len(text), None
    while i < n:
        c = text[i]
        if quote:
            if c == "\\":
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            if end < 0:
                raise InputError("tokens.css: 닫히지 않은 주석")
            for j in range(i, end + 2):
                if out[j] != "\n":
                    out[j] = " "
            i = end + 2
            continue
        i += 1
    return "".join(out)


def scan_to(text, i, stops):
    """Index of the first character in `stops` at depth 0 from i (outside
    strings and parentheses), or len(text)."""
    depth, quote, n = 0, None, len(text)
    while i < n:
        c = text[i]
        if quote:
            if c == "\\":
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth = max(0, depth - 1)
        elif depth == 0 and c in stops:
            return i
        i += 1
    return n


def matching_brace(text, i):
    depth, quote, n = 0, None, len(text)
    while i < n:
        c = text[i]
        if quote:
            if c == "\\":
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c
        elif c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise InputError("tokens.css: 닫히지 않은 블록")


def parse_decls(text, start, end):
    decls = []
    i = start
    while i < end:
        j = min(scan_to(text, i, ";"), end)
        seg = text[i:j]
        if "{" not in seg:
            colon = scan_to(text, i, ":")
            if colon < j:
                name = text[i:colon].strip()
                if name.startswith("--"):
                    vs, ve = colon + 1, j
                    while vs < ve and text[vs].isspace():
                        vs += 1
                    while ve > vs and text[ve - 1].isspace():
                        ve -= 1
                    decls.append((name[2:], text[vs:ve], vs, ve))
        i = j + 1
    return decls


def parse_rules(text, start, end, media):
    rules = []
    i = start
    while i < end:
        while i < end and text[i].isspace():
            i += 1
        if i >= end:
            break
        j = scan_to(text, i, "{;}")
        if j >= end or text[j] != "{":
            if j < end and text[j] == "}":
                raise InputError("tokens.css: 짝이 없는 닫는 괄호")
            i = j + 1
            continue
        prelude = " ".join(text[i:j].split())
        close = matching_brace(text, j)
        if close > end:
            raise InputError("tokens.css: 닫히지 않은 블록")
        if prelude.startswith("@"):
            rules.extend(parse_rules(text, j + 1, close, prelude))
        else:
            rules.append((prelude, media, parse_decls(text, j + 1, close)))
        i = close + 1
    return rules


def theme_of(selector, media):
    """None for the default theme, a theme key, or '' for an unknown selector."""
    m = DATA_THEME_RE.search(selector)
    if m:
        return m.group(1).lower()
    if media is not None:
        s = SCHEME_RE.search(media)
        if s and media.startswith("@media") and selector.startswith(":root"):
            return s.group(1).lower()
        return ""
    return None if selector == ":root" else ""


def display_theme(key):
    return key[:1].upper() + key[1:]


# --- model -----------------------------------------------------------------

class Model:
    def __init__(self, css, md):
        self.css, self.md = css, md
        self.dropped = []
        self.usage = read_usage(md)
        masked = mask_comments(css)
        rules = parse_rules(masked, 0, len(masked), None)
        # theme key (None = :root) -> {name: [(value, start, end), ...]}
        self.decls = {}
        self.order = {}
        self.theme_order = []
        pos = 0
        for selector, media, decls in rules:
            key = theme_of(selector, media)
            for name, value, s, e in decls:
                pos += 1
                if key == "":
                    self.drop(name, R_UNKNOWN_SELECTOR)
                    continue
                if key is not None and key not in self.theme_order:
                    self.theme_order.append(key)
                bucket = self.decls.setdefault(key, {})
                prior = bucket.get(name)
                if prior and norm(prior[-1][0]) != norm(value):
                    self.drop(name, R_THEME_OVERLAP)
                bucket.setdefault(name, []).append((value, s, e))
                self.order.setdefault((key, name), pos)
        light = "light" if "light" in self.decls else None
        self.base_key = {}
        root = self.decls.get(None, {})
        for name in root:
            self.base_key[name] = None
        if light:
            for name in self.decls[light]:
                self.base_key[name] = light
        # A name's place is its first declaration in `:root` or the light wrapper.
        self.names = sorted(self.base_key, key=lambda n: min(
            self.order.get((None, n), 1 << 30), self.order.get((light, n), 1 << 30)))
        self.kinds = {}
        for name in self.names:
            self.classify(name, ())
        self.build_lists()
        self.build_themes(light)
        self.build_styles()

    def drop(self, name, reason):
        line = (name, reason)
        if line not in self.dropped:
            self.dropped.append(line)

    def base_raw(self, name):
        return self.decls[self.base_key[name]][name][-1][0]

    def base_decls(self, name):
        return self.decls[self.base_key[name]][name]

    def resolve(self, value, seen):
        def sub(m):
            target = m.group(1)
            if target not in self.base_key or target in seen:
                raise Unresolved(target)
            return self.resolve(self.base_raw(target), seen + (target,))
        out, prev = value, None
        while out != prev and "var(" in out:
            prev = out
            out = VAR_RE.sub(sub, out)
        if "var(" in out:
            raise Unresolved(value)
        return out

    def classify(self, name, seen):
        if name in self.kinds:
            return self.kinds[name]
        if name in seen:
            raise Unresolved(name)
        raw = self.base_raw(name).strip()
        try:
            kind = self.classify_value(name, raw, seen + (name,))
        except Unresolved:
            kind = ("drop", R_UNRESOLVED)
        self.kinds[name] = kind
        return kind

    def classify_value(self, name, raw, seen):
        if is_color_literal(raw):
            return ("color", raw)
        resolved = raw
        if "var(" in raw:
            resolved = self.resolve(raw, seen)
        m = SINGLE_VAR_RE.match(raw)
        if m:
            target = m.group(1)
            if self.classify(target, seen)[0] in COLOR_KINDS:
                return ("alias", "{" + target + "}")
        low = raw.lower()
        if name.startswith("color-") or "color-mix(" in low or "light-dark(" in low \
                or low in NAMED_COLORS or resolved.lower() in NAMED_COLORS:
            return ("drop", R_COLOR_UNREADABLE)
        if name.startswith("font-size-"):
            return ("size", resolved)
        if name.startswith("font-weight-"):
            return ("weight", resolved)
        if name in ("font-family", "font-sans", "font-serif", "font-mono") \
                or name.startswith("font-family-") \
                or (name.startswith("font-") and is_font_list(resolved)):
            return ("family", resolved)
        if name.startswith("text-"):
            return ("size", resolved) if is_length(resolved) else ("drop", R_NO_KIND)
        if name.startswith(("line-height-", "leading-", "line-")):
            return ("line", resolved)
        if name.startswith(("space-", "spacing-", "gap-")):
            return ("spacing", resolved)
        if name.startswith(("radius-", "rounded-")):
            return ("radius", resolved)
        if name.startswith(("shadow-", "elevation-")):
            return ("shadow", resolved)
        return ("drop", R_NO_KIND)

    def build_lists(self):
        self.lists = {label: [] for label, _, _ in LIST_KINDS}
        target = {"color": "color.tokens", "alias": "color.tokens", "family": "type.families",
                  "spacing": "spacing.tokens", "radius": "radius.tokens", "shadow": "shadow.tokens"}
        self.type_tokens = {"size": [], "line": [], "weight": [], "family": []}
        for name in self.names:
            kind, value = self.kinds[name]
            if kind == "drop":
                self.drop(name, value)
                continue
            if kind in self.type_tokens:
                self.type_tokens[kind].append(name)
            if kind in target:
                self.lists[target[kind]].append(name)

    def build_themes(self, light):
        self.themes = []  # (display, key, [(name, value)])
        for key in self.theme_order:
            if key == light:
                continue
            entries = []
            for name, decls in sorted(self.decls[key].items(), key=lambda kv: self.order[(key, kv[0])]):
                if name not in self.base_key:
                    self.drop(name, R_NO_BASE)
                    continue
                if self.kinds[name][0] not in COLOR_KINDS:
                    self.drop(name, R_THEME_COLOR_ONLY)
                    continue
                raw = decls[-1][0].strip()
                if is_color_literal(raw):
                    entries.append((name, raw))
                    continue
                try:
                    if "var(" in raw:
                        self.resolve(raw, ())
                except Unresolved:
                    self.drop(name, R_UNRESOLVED)
                    continue
                m = SINGLE_VAR_RE.match(raw)
                if m and m.group(1) in self.kinds and self.kinds[m.group(1)][0] in COLOR_KINDS:
                    entries.append((name, "{" + m.group(1) + "}"))
                else:
                    self.drop(name, R_COLOR_UNREADABLE)
            if entries:
                self.themes.append((display_theme(key), key, entries))

    def build_styles(self):
        # each style: (name, {field: token name})
        self.styles = []
        used = set()
        section = read_style_section(self.md)
        families = self.type_tokens["family"]
        if section is not None:
            fieldof = {"size": STYLE_SIZE, "line": STYLE_LINE, "weight": STYLE_WEIGHT, "family": STYLE_FAMILY}
            for style, tokens in section:
                fields, ok = {}, bool(tokens)
                for tok in tokens:
                    kind = self.kinds.get(tok, ("drop", ""))[0] if tok in self.base_key else "missing"
                    if kind not in fieldof or fieldof[kind] in fields:
                        ok = False
                        break
                    fields[fieldof[kind]] = tok
                if not ok or STYLE_SIZE not in fields:
                    self.drop(style, R_STYLE_LINE)
                    continue
                self.styles.append((style, fields))
                used.update(fields.values())
            for name in self.type_tokens["size"]:
                if name not in used:
                    self.drop(name, R_STYLE_UNUSED)
        else:
            lines = {}
            for name in self.type_tokens["line"]:
                lines.setdefault(strip_prefix(name, ("line-height-", "leading-", "line-")), name)
            weights = {}
            for name in self.type_tokens["weight"]:
                weights.setdefault(strip_prefix(name, ("font-weight-",)), name)
            for name in self.type_tokens["size"]:
                suffix = strip_prefix(name, ("font-size-", "text-"))
                fields = {STYLE_SIZE: name}
                if families:
                    fields[STYLE_FAMILY] = families[0]
                if suffix in lines:
                    fields[STYLE_LINE] = lines[suffix]
                if suffix in weights:
                    fields[STYLE_WEIGHT] = weights[suffix]
                self.styles.append((suffix, fields))
                used.update(fields.values())
        for name in self.type_tokens["line"] + self.type_tokens["weight"]:
            if name not in used:
                self.drop(name, R_STYLE_UNUSED)

    def value_of(self, name):
        return self.kinds[name][1]

    def item(self, name):
        return {ITEM_NAME: name, ITEM_VALUE: self.value_of(name), ITEM_USAGE: self.usage.get(name, "")}

    def style_obj(self, style, fields):
        obj = {STYLE_NAME: style}
        for f in STYLE_FIELDS:
            if f in fields:
                tok = fields[f]
                obj[f] = "{" + tok + "}" if f == STYLE_FAMILY else self.value_of(tok)
        return obj

    def to_json(self):
        def items(label):
            return [self.item(n) for n in self.lists[label]]
        styles = [self.style_obj(s, f) for s, f in self.styles]
        return {
            "color": {"tokens": items("color.tokens"),
                      THEMES_KEY: {d: {n: v for n, v in entries} for d, _, entries in self.themes}},
            "type": {FONTS_KEY: [font_obj(f) for f in self.fonts], "families": items("type.families"),
                     GROUPS_KEY: [{"name": GROUP_NAME, STYLES_KEY: styles}] if styles else []},
            "spacing": {"tokens": items("spacing.tokens")},
            "radius": {"tokens": items("radius.tokens")},
            "shadow": {"tokens": items("shadow.tokens")},
        }


def font_obj(font):
    obj = {k: font[k] for k in ("family", "file", "weight")}
    if font["style"] != "normal":
        obj["style"] = font["style"]
    return obj


def first_family(v):
    m = re.match(r"""\s*(["'])(.*?)\1""", v, re.S)
    return " ".join((m.group(2) if m else v.split(",")[0]).split()).lower()


def strip_prefix(name, prefixes):
    for p in prefixes:
        if name.startswith(p):
            return name[len(p):]
    return name


def is_color_literal(v):
    if "var(" in v:
        return False
    if HEX_RE.match(v):
        return True
    low = v.lower()
    return low.startswith(COLOR_FUNCS) and low.endswith(")")


def is_length(v):
    v = v.strip()
    return bool(LENGTH_RE.match(v)) or v.lower().startswith(("calc(", "clamp(", "min(", "max("))


def is_font_list(v):
    v = v.strip().lower()
    return "," in v or v.endswith(GENERIC_FAMILIES)


def norm(v):
    v = " ".join(v.split())
    return re.sub(r"#[0-9a-fA-F]+\b", lambda m: m.group(0).lower(), v)


# --- tokens.md reading -----------------------------------------------------

MD_TOKEN_RE = re.compile(r"^\s*-\s+`--([A-Za-z0-9_-]+)`(.*)$")
MD_STYLE_RE = re.compile(r"^\s*-\s+`([^`]+)`\s*→\s*(.+?)\s*$")
ARROW = " → "


def read_usage(md):
    usage = {}
    for line in md.splitlines():
        m = MD_TOKEN_RE.match(line)
        if not m:
            continue
        parts = m.group(2).split(ARROW)
        # parts[0] is what sits between the name and the first arrow (empty)
        if len(parts) >= 3:
            usage.setdefault(m.group(1), ARROW.join(parts[2:]).strip())
        else:
            usage.setdefault(m.group(1), "")
    return usage


def read_style_section(md):
    lines = md.splitlines()
    out, inside, found = [], False, False
    for line in lines:
        if line.strip() == "### 글자 스타일":
            inside, found = True, True
            continue
        if inside and line.startswith("#"):
            inside = False
        if not inside:
            continue
        m = MD_STYLE_RE.match(line)
        if not m or m.group(1).startswith("--"):
            continue
        tokens = []
        for t in m.group(2).split("/"):
            t = t.strip().strip("`").strip()
            tokens.append(t[2:] if t.startswith("--") else "\0" + t)
        out.append((m.group(1), tokens))
    return out if found else None


# --- shape reading ---------------------------------------------------------

def read_shape(obj):
    """The canvas file read through the shape table:
    {label: {name: value}}, {theme: {name: value}}, {style: {field: value}}."""
    if not isinstance(obj, dict):
        raise ShapeError("최상위가 객체가 아님")
    if "tokens" in obj and not any(k in obj for k in TOP_KEYS):
        raise ShapeError("옛 꼴")
    lists = {}
    for label, top, key in LIST_KINDS:
        section = obj.get(top, {})
        if not isinstance(section, dict):
            raise ShapeError(top)
        items = section.get(key, [])
        if not isinstance(items, list):
            raise ShapeError(label)
        got = {}
        for it in items:
            if not isinstance(it, dict) or not isinstance(it.get(ITEM_NAME), str) \
                    or not isinstance(it.get(ITEM_VALUE), str) \
                    or not isinstance(it.get(ITEM_USAGE, ""), str) or it[ITEM_NAME] in got:
                raise ShapeError(label)
            got[it[ITEM_NAME]] = it[ITEM_VALUE]
        lists[label] = got
    themes = obj.get("color", {}).get(THEMES_KEY, {})
    if not isinstance(themes, dict):
        raise ShapeError("color.themes")
    for theme, entries in themes.items():
        if not isinstance(entries, dict) or not all(isinstance(v, str) for v in entries.values()):
            raise ShapeError("color.themes")
    typ = obj.get("type", {})
    if not isinstance(typ.get(FONTS_KEY, []), list):
        raise ShapeError("type.fonts")
    groups = typ.get(GROUPS_KEY, [])
    if not isinstance(groups, list):
        raise ShapeError("type.groups")
    styles = {}
    for g in groups:
        if not isinstance(g, dict) or not isinstance(g.get(STYLES_KEY, []), list):
            raise ShapeError("type.groups")
        for st in g.get(STYLES_KEY, []):
            if not isinstance(st, dict) or not isinstance(st.get(STYLE_NAME), str) \
                    or st[STYLE_NAME] in styles:
                raise ShapeError("type.groups.styles")
            fields = {}
            for f in STYLE_FIELDS:
                if f in st:
                    if not isinstance(st[f], str):
                        raise ShapeError("type.groups.styles")
                    fields[f] = st[f]
            styles[st[STYLE_NAME]] = fields
    return lists, themes, styles


def counts(obj):
    c = {}
    for label, top, key in LIST_KINDS:
        c[label] = len(obj.get(top, {}).get(key, []))
    c["color.themes"] = sum(len(v) for v in obj.get("color", {}).get(THEMES_KEY, {}).values())
    c["type.fonts"] = len(obj.get("type", {}).get(FONTS_KEY, []))
    c["type.groups.styles"] = sum(len(g.get(STYLES_KEY, [])) for g in obj.get("type", {}).get(GROUPS_KEY, []))
    return c


# --- subcommands -----------------------------------------------------------

def read_text(path):
    try:
        with open(path, encoding="utf-8", newline="") as f:
            return f.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise InputError(f"{path}: 읽을 수 없음 ({exc.__class__.__name__})")


def load(args):
    model = Model(read_text(args.css), read_text(args.md))
    try:
        model.font_record = visual_fonts.checked_record(
            os.path.dirname(args.css) or ".", model.css.encode("utf-8"))
    except visual_fonts.InputError as exc:
        raise InputError(str(exc))
    model.fonts = model.font_record["fonts"] if model.font_record else []
    return model


def font_verdicts(fonts, directory):
    """One reason per font file or license text the read-back lacks or differs in."""
    if not fonts:
        return []
    if directory is None:
        return ["실은 글꼴이 있는데 --fonts 가 없음"]
    want = {}
    for f in fonts:
        want[f["file"]] = f["sha256"]
        if "licenseFile" in f:
            want[f["licenseFile"]] = f["licenseSha256"]
    out = []
    for name, digest in want.items():
        try:
            with open(os.path.join(directory, os.path.basename(name)), "rb") as f:
                if visual_fonts.sha256(f.read()) != digest:
                    out.append(f"글꼴 파일 다름 — {name}")
        except OSError:
            out.append(f"글꼴 파일 없음 — {name}")
    return out


def font_files(directory):
    """{relative path: bytes} of what the font helper keeps beside tokens.css."""
    names = [n for n in ("fonts.md", "fonts.json") if os.path.isfile(os.path.join(directory, n))]
    folder = os.path.join(directory, "fonts")
    if os.path.isdir(folder):
        names += [f"fonts/{n}" for n in sorted(os.listdir(folder)) if os.path.isfile(os.path.join(folder, n))]
    try:
        return {n: visual_fonts.read_bytes(os.path.join(directory, n)) for n in names}
    except visual_fonts.InputError as exc:
        raise InputError(str(exc))


def dumps(obj):
    return json.dumps(obj, ensure_ascii=False, indent=2) + "\n"


def report_lines(model):
    c = counts(model.to_json())
    out = [f"수\t{k}\t{c[k]}" for k in COUNT_KINDS]
    out += [f"빠짐\t{n}\t{r}" for n, r in model.dropped]
    return out


def cmd_build(args):
    sys.stdout.write(dumps(load(args).to_json()))
    return 0


def cmd_report(args):
    sys.stdout.write("".join(l + "\n" for l in report_lines(load(args))))
    return 0


def cmd_verify(args):
    model = load(args)
    lines = report_lines(model)
    local = model.to_json()
    verdicts = []
    try:
        got = json.loads(read_text(args.json))
    except ValueError:
        got, verdicts = None, ["JSON 아님"]
    if got is not None:
        try:
            read_shape(got)
            for top in TOP_KEYS:
                if not isinstance(got.get(top), dict):
                    raise ShapeError(top)
        except ShapeError as exc:
            reason = str(exc)
            verdicts = ["옛 꼴" if reason == "옛 꼴" else f"꼴 표에 맞지 않는 구조 — {reason}"]
    if got is not None and not verdicts and got != local:
        lc, gc = counts(local), counts(got)
        for k in COUNT_KINDS:
            if lc[k] != gc[k]:
                verdicts.append(f"수 다름 — {k} 로컬 {lc[k]} 되읽음 {gc[k]}")
        if not verdicts:
            verdicts.append("로컬 build 결과와 다름")
    verdicts += font_verdicts(model.fonts, args.fonts)
    lines += [f"판정\t불일치\t{v}" for v in verdicts] or ["판정\t일치"]
    sys.stdout.write("".join(l + "\n" for l in lines))
    return 1 if verdicts else 0


def cmd_takeback(args):
    model = load(args)
    try:
        canvas = json.loads(read_text(args.json))
        clists, cthemes, cstyles = read_shape(canvas)
    except (ValueError, ShapeError, InputError):
        sys.stdout.write("회수 판독 실패\n")
        return 1
    if os.path.exists(args.out) and not os.path.isdir(args.out):
        raise InputError(f"{args.out}: 디렉터리가 아님")
    out_lines, refused = [], []
    css_edits = {}   # (start, end) -> new text
    md_edits = {}    # name -> new base value

    def refuse(name, reason):
        if (name, reason) not in refused:
            refused.append((name, reason))

    def write_decls(decls, new):
        for _, s, e in decls:
            css_edits[(s, e)] = new

    def names_diff(local_names, canvas_names):
        for n in local_names:
            if n not in canvas_names:
                refuse(n, R_NAMES_MOVED)
        for n in canvas_names:
            if n not in local_names:
                refuse(n, R_NAMES_MOVED)

    def color_target(new):
        m = re.match(r"^\{([A-Za-z0-9_-]+)\}$", new.strip())
        if not m:
            return new.strip()
        t = m.group(1)
        if t in model.kinds and model.kinds[t][0] in COLOR_KINDS:
            return f"var(--{t})"
        return None

    # lists
    for label, _, _ in LIST_KINDS:
        local = model.lists[label]
        got = clists[label]
        names_diff(local, got)
        for name in local:
            if name not in got:
                continue
            old, new = model.value_of(name), got[name]
            if norm(old) == norm(new):
                continue
            if label == "color.tokens":
                text = color_target(new)
                if text is None:
                    refuse(name, R_UNRESOLVED)
                    continue
                write_decls(model.base_decls(name), text)
                md_edits[name] = text
                out_lines.append(f"바뀜\t{name}\t{DEFAULT_THEME}\t{old}\t{new}")
            else:
                if label == "type.families" and model.font_record is not None \
                        and first_family(old) != first_family(new) \
                        and first_family(new) not in {" ".join(c["family"].split()).lower()
                                                      for c in model.font_record["choices"]}:
                    refuse(name, R_FIRST_FAMILY)
                    continue
                text = new.strip()
                write_decls(model.base_decls(name), text)
                md_edits[name] = text
                tail = "\t별칭 풀림" if "var(" in model.base_raw(name) else ""
                out_lines.append(f"바뀜\t{name}\t{DEFAULT_THEME}\t{old}\t{new}{tail}")
    if canvas.get("type", {}).get(FONTS_KEY, []) != [font_obj(f) for f in model.fonts]:
        refuse("type.fonts", R_FONTS)
    # themes
    local_themes = {d: (k, dict(entries)) for d, k, entries in model.themes}
    for d in list(local_themes) + [t for t in cthemes if t not in local_themes]:
        key, local = local_themes.get(d, (None, {}))
        got = cthemes.get(d, {})
        names_diff(list(local), list(got))
        for name, old in local.items():
            if name not in got or norm(old) == norm(got[name]):
                continue
            text = color_target(got[name])
            if text is None:
                refuse(name, R_UNRESOLVED)
                continue
            write_decls(model.decls[key][name], text)
            out_lines.append(f"바뀜\t{name}\t{d}\t{old}\t{got[name]}")
    # styles
    local_styles = {s: f for s, f in model.styles}
    names_diff(list(local_styles), list(cstyles))
    proposed = {}
    order = []
    for style, fields in model.styles:
        if style not in cstyles:
            continue
        got = cstyles[style]
        obj = model.style_obj(style, fields)
        for f in STYLE_FIELDS:
            if (f in obj) != (f in got):
                refuse(style, R_NAMES_MOVED)
                continue
            if f not in obj or norm(obj[f]) == norm(got[f]):
                continue
            if f == STYLE_FAMILY:
                refuse(style, R_STYLE_FAMILY)
                continue
            tok = fields[f]
            if tok not in proposed:
                order.append(tok)
            proposed.setdefault(tok, []).append(got[f])
    for tok in order:
        values = proposed[tok]
        if len({norm(v) for v in values}) > 1:
            refuse(tok, R_STYLE_CONFLICT)
            continue
        text = values[0].strip()
        write_decls(model.base_decls(tok), text)
        md_edits[tok] = text
        tail = "\t별칭 풀림" if "var(" in model.base_raw(tok) else ""
        out_lines.append(f"바뀜\t{tok}\t{DEFAULT_THEME}\t{model.value_of(tok)}\t{values[0]}{tail}")

    css = model.css
    for (s, e) in sorted(css_edits, reverse=True):
        css = css[:s] + css_edits[(s, e)] + css[e:]
    md = edit_md(model.md, md_edits)
    carried = font_files(os.path.dirname(args.css) or ".")
    os.makedirs(args.out, exist_ok=True)
    for fname, data in carried.items():
        path = os.path.join(args.out, fname)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
    for fname, body in (("tokens.css", css), ("tokens.md", md)):
        with open(os.path.join(args.out, fname), "w", encoding="utf-8", newline="") as f:
            f.write(body)
    lines = out_lines + [f"안받음\t{n}\t{r}" for n, r in refused]
    sys.stdout.write("".join(l + "\n" for l in lines) if lines else "변경 없음\n")
    return 0


def edit_md(md, edits):
    if not edits:
        return md
    out = []
    for line in md.splitlines(keepends=True):
        m = MD_TOKEN_RE.match(line)
        if m and m.group(1) in edits:
            body = line.rstrip("\r\n")
            ending = line[len(body):]
            first = body.find(ARROW)
            second = body.find(ARROW, first + len(ARROW)) if first >= 0 else -1
            if first >= 0:
                end = second if second >= 0 else len(body)
                cell = body[first + len(ARROW):end]
                new = edits[m.group(1)]
                inner = cell.strip()
                if len(inner) >= 2 and inner.startswith("`") and inner.endswith("`"):
                    new = "`" + new + "`"
                lead = cell[:len(cell) - len(cell.lstrip())]
                trail = cell[len(cell.rstrip()):]
                body = body[:first + len(ARROW)] + lead + new + trail + body[end:]
            line = body + ending
        out.append(line)
    return "".join(out)


def main(argv):
    p = argparse.ArgumentParser(prog="visual-tokens.py", description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    for name in ("build", "report", "verify", "takeback"):
        sp = sub.add_parser(name)
        sp.add_argument("css")
        sp.add_argument("md")
        if name in ("verify", "takeback"):
            sp.add_argument("--json", required=True)
        if name == "verify":
            sp.add_argument("--fonts")
        if name == "takeback":
            sp.add_argument("--out", required=True)
    args = p.parse_args(argv)
    try:
        return {"build": cmd_build, "report": cmd_report,
                "verify": cmd_verify, "takeback": cmd_takeback}[args.cmd](args)
    except InputError as exc:
        print(f"visual-tokens: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
