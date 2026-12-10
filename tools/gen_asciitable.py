#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Writes src/asciitable.zig: the readable-ASCII replacements `toAscii` uses.

Run from the repository root:  python3 tools/gen_asciitable.py
The table is checked in; this script is how it is made and how it is changed.
Entries are code point -> replacement text (possibly empty: the character is
dropped), sorted by code point for a binary search.
"""
import html.entities
import sys
import unicodedata

t = {}


def put(cp, text):
    t[cp] = text


def ascii_only(s):
    return all(ord(c) < 128 for c in s)


def strip_marks(s):
    return "".join(c for c in s if not unicodedata.combining(c))


# ---- letters with accents, compatibility forms (ligatures, fullwidth, ...)
RANGES = [
    (0x00A0, 0x024F), (0x1E00, 0x1EFF), (0x2000, 0x2BFF), (0x3000, 0x303F),
    (0x2150, 0x218F), (0x24B6, 0x24EA), (0xFB00, 0xFB06), (0xFF00, 0xFFEF),
]
for lo, hi in RANGES:
    for cp in range(lo, hi + 1):
        c = chr(cp)
        d = strip_marks(unicodedata.normalize("NFKD", c))
        if d and ascii_only(d) and d != c and not unicodedata.category(c).startswith("C"):
            put(cp, d)

# ---- letters that do not decompose
for c, r in {
    "ß": "ss", "ẞ": "SS", "Æ": "AE", "æ": "ae", "Ø": "O", "ø": "o", "Đ": "D", "đ": "d",
    "Ð": "D", "ð": "d", "Ł": "L", "ł": "l", "Œ": "OE", "œ": "oe", "Þ": "TH", "þ": "th",
    "ı": "i", "Ĳ": "IJ", "ĳ": "ij", "ŉ": "'n", "ſ": "s", "Ŋ": "NG", "ŋ": "ng", "ƒ": "f",
    "Ħ": "H", "ħ": "h", "Ŧ": "T", "ŧ": "t", "ĸ": "k", "Ə": "E", "ə": "e", "Ɛ": "E",
    "ʼ": "'", "ʻ": "'", "ʹ": "'", "ʺ": '"', "Ǝ": "E", "ǝ": "e", "Ƶ": "Z", "ƶ": "z",
    "Ɵ": "O", "Ʉ": "U", "Ʌ": "V", "Ȥ": "Z", "ȥ": "z", "Ƀ": "B", "ƀ": "b",
    "Ɨ": "I", "ɨ": "i", "Ƚ": "L", "ƚ": "l", "Ɍ": "R", "ɍ": "r", "Ɏ": "Y", "ɏ": "y",
}.items():
    put(ord(c), r)

# ---- spaces, invisible characters, separators
for cp in [0x00A0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006,
           0x2007, 0x2008, 0x2009, 0x200A, 0x202F, 0x205F, 0x3000]:
    put(cp, " ")
for cp in [0x00AD, 0x034F, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x2060, 0x2061, 0x2062,
           0x2063, 0x2064, 0xFEFF, 0x061C, 0x180E, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
           0x2066, 0x2067, 0x2068, 0x2069]:
    put(cp, "")
put(0x2028, "\n")
put(0x2029, "\n")
put(0x0085, "\n")

# ---- punctuation
for c, r in {
    "‘": "'", "’": "'", "‚": ",", "‛": "'", "“": '"', "”": '"', "„": '"', "‟": '"',
    "′": "'", "″": '"', "‵": "'", "‶": '"', "‹": "<", "›": ">", "«": "<<", "»": ">>",
    "‐": "-", "‑": "-", "‒": "-", "–": "-", "—": "--", "―": "--", "⁃": "-", "−": "-",
    "﹣": "-", "•": "*", "‣": ">", "◦": "o", "∙": "*", "⋅": ".", "·": ".", "‧": ".",
    "…": "...", "‥": "..", "⁇": "??", "⁈": "?!", "⁉": "!?", "‼": "!!",
    "¡": "!", "¿": "?", "†": "+", "‡": "++", "‰": "o/oo", "‱": "o/ooo", "¶": "P", "§": "S",
    "※": "*", "⁂": "***", "⸺": "--", "⸻": "---", "¦": "|", "¬": "!", "‾": "-", "‗": "=",
    "‿": "_", "⁀": "_", "′": "'", "ˆ": "^", "˜": "~", "˝": '"', "¨": '"', "´": "'", "`": "`",
    "¸": ",", "¯": "-", "˙": ".", "˚": "o", "ˇ": "v", "˘": "u", "˛": ",", "ˉ": "-",
}.items():
    put(ord(c), r)

# ---- signs and symbols
for c, r in {
    "©": "(c)", "®": "(R)", "™": "TM", "℠": "SM", "℗": "(P)", "°": "deg", "′": "'",
    "µ": "u", "μ": "u", "ª": "a", "º": "o", "№": "No", "℅": "c/o", "℡": "TEL",
    "€": "EUR", "£": "GBP", "¥": "JPY", "¢": "c", "¤": "?", "₹": "INR", "₽": "RUB",
    "₩": "KRW", "₪": "ILS", "₫": "VND", "₱": "PHP", "₺": "TRY", "₴": "UAH", "₦": "NGN",
    "฿": "THB", "₡": "CRC", "₲": "PYG", "₵": "GHS", "₸": "KZT", "₼": "AZN", "₾": "GEL",
    "×": "x", "÷": "/", "±": "+/-", "∓": "-/+", "≤": "<=", "≥": ">=", "≠": "!=",
    "≈": "~=", "≃": "~=", "≅": "~=", "≡": "==", "≪": "<<", "≫": ">>", "∞": "inf",
    "√": "sqrt", "∑": "sum", "∏": "prod", "∫": "int", "∂": "d", "∆": "delta", "∇": "nabla",
    "∈": "in", "∉": "not in", "∩": "and", "∪": "or", "∧": "and", "∨": "or", "¬": "!",
    "∀": "forall", "∃": "exists", "∅": "{}", "∝": "~", "∴": "therefore", "∵": "because",
    "⊂": "subset", "⊃": "superset", "⊕": "(+)", "⊗": "(x)", "∕": "/", "⁄": "/", "∖": "\\",
    "∗": "*", "∘": "o", "∣": "|", "∥": "||", "∼": "~", "≔": ":=", "≕": "=:", "⌈": "[", "⌉": "]",
    "⌊": "[", "⌋": "]", "〈": "<", "〉": ">", "⟨": "<", "⟩": ">", "♠": "S", "♣": "C",
    "♥": "H", "♦": "D", "♪": "*", "♫": "**", "☐": "[ ]", "☑": "[x]", "☒": "[x]",
    "✓": "v", "✔": "v", "✗": "x", "✘": "x", "★": "*", "☆": "*", "✱": "*", "❤": "<3",
    "☺": ":)", "☹": ":(", "↩": "<-'", "⏎": "<-'", "⌘": "Cmd", "⌥": "Alt", "⇧": "Shift",
    "⌃": "Ctrl", "⎋": "Esc", "⌫": "Bksp", "⌦": "Del", "↹": "Tab", "␣": "_", "␊": "LF",
    "␍": "CR", "␀": "NUL", "␉": "TAB", "⏩": ">>", "⏪": "<<", "▶": ">", "◀": "<",
    "▲": "^", "▼": "v", "►": ">", "◄": "<", "◆": "*", "◇": "o", "○": "o", "●": "o",
    "■": "#", "□": "#", "▪": "#", "▫": "#", "◼": "#", "◻": "#", "◾": "#", "◽": "#",
    "⬛": "#", "⬜": "#", "…": "...",
}.items():
    put(ord(c), r)

# ---- fractions and numbers
for c, r in {
    "½": "1/2", "⅓": "1/3", "⅔": "2/3", "¼": "1/4", "¾": "3/4", "⅕": "1/5", "⅖": "2/5",
    "⅗": "3/5", "⅘": "4/5", "⅙": "1/6", "⅚": "5/6", "⅐": "1/7", "⅛": "1/8", "⅜": "3/8",
    "⅝": "5/8", "⅞": "7/8", "⅑": "1/9", "⅒": "1/10", "↉": "0/3",
}.items():
    put(ord(c), r)

# ---- arrows
for c, r in {
    "←": "<-", "→": "->", "↑": "^", "↓": "v", "↔": "<->", "↕": "^v", "⇐": "<=", "⇒": "=>",
    "⇔": "<=>", "⇑": "^", "⇓": "v", "↦": "|->", "↤": "<-|", "⟵": "<--", "⟶": "-->",
    "⟷": "<->", "⟸": "<==", "⟹": "==>", "⟺": "<=>", "↗": "/", "↘": "\\", "↙": "/",
    "↖": "\\", "↪": "->", "↩": "<-", "⇄": "<->", "⇆": "<->", "↺": "<-", "↻": "->",
    "➔": "->", "➜": "->", "➝": "->", "➞": "->", "➡": "->", "⬅": "<-", "⬆": "^", "⬇": "v",
    "↣": "->", "↢": "<-", "↠": "->>", "↞": "<<-", "⇨": "=>", "⇦": "<=",
}.items():
    put(ord(c), r)

# ---- box drawing and blocks
for cp in range(0x2500, 0x2580):
    name = unicodedata.name(chr(cp), "")
    toks = set(name.replace("BOX DRAWINGS ", "").split())
    if "DIAGONAL" in toks:
        if "CROSS" in name:
            put(cp, "X")
        elif "UPPER RIGHT TO LOWER LEFT" in name:
            put(cp, "/")
        else:
            put(cp, "\\")
        continue
    h = bool(toks & {"HORIZONTAL", "LEFT", "RIGHT"})
    v = bool(toks & {"VERTICAL", "UP", "DOWN"})
    put(cp, "+" if h and v else "-" if h else "|" if v else "+")
for cp in range(0x2580, 0x25A0):
    put(cp, "." if cp == 0x2591 else ":" if cp == 0x2592 else "#")

# ---- Greek and Cyrillic: basic romanisation, accents dropped
greek = {
    "α": "a", "β": "b", "γ": "g", "δ": "d", "ε": "e", "ζ": "z", "η": "e", "θ": "th",
    "ι": "i", "κ": "k", "λ": "l", "μ": "m", "ν": "n", "ξ": "x", "ο": "o", "π": "p",
    "ρ": "r", "σ": "s", "ς": "s", "τ": "t", "υ": "y", "φ": "f", "χ": "ch", "ψ": "ps",
    "ω": "o", "ϊ": "i", "ϋ": "y",
}
for c, r in list(greek.items()):
    greek[c.upper()] = r.capitalize() if len(r) > 1 else r.upper()
greek["ς".upper()] = "S"
for lo, hi in [(0x0370, 0x03FF), (0x1F00, 0x1FFF)]:
    for cp in range(lo, hi + 1):
        c = chr(cp)
        base = strip_marks(unicodedata.normalize("NFD", c))
        if len(base) == 1 and base in greek:
            put(cp, greek[base])
cyr = {
    "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo", "ж": "zh",
    "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o",
    "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "kh", "ц": "ts",
    "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu",
    "я": "ya", "і": "i", "ї": "yi", "є": "ye", "ґ": "g", "ў": "u", "ђ": "dj", "ј": "j",
    "љ": "lj", "њ": "nj", "ћ": "c", "џ": "dz", "ѣ": "e", "ѳ": "f", "ѵ": "i", "қ": "q",
    "ғ": "gh", "ҳ": "h", "ӣ": "i", "ү": "u", "ұ": "u", "ө": "o", "ә": "a", "ң": "ng",
    "ҕ": "gh", "ҫ": "s", "һ": "h", "ӏ": "i",
}
for c, r in cyr.items():
    put(ord(c), r)
    put(ord(c.upper()), r.capitalize() if len(r) > 1 else r.upper())

# ---- Latin-1 HTML entities are covered above; check a few must-haves
for cp, r in {0xE9: "e", 0xDF: "ss", 0xE6: "ae", 0x20AC: "EUR", 0xFB01: "fi", 0x2013: "-"}.items():
    assert t[cp] == r, (hex(cp), t.get(cp))

# ---- never map ASCII
t = {cp: r for cp, r in t.items() if cp >= 0x80}


def zig_string(s):
    out = []
    for ch in s:
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        else:
            assert 0x20 <= ord(ch) < 0x7F, repr(s)
            out.append(ch)
    return '"' + "".join(out) + '"'


lines = [
    "// SPDX-License-Identifier: GPL-2.0-or-later",
    "//! Generated by tools/gen_asciitable.py: do not edit by hand.",
    "//! The readable-ASCII replacement for a code point, for `toAscii`. Sorted by",
    "//! code point. An empty replacement drops the character.",
    "",
    "pub const Entry = struct { cp: u21, to: []const u8 };",
    "",
    "pub const table = [_]Entry{",
]
for cp in sorted(t):
    lines.append("    .{ .cp = 0x%x, .to = %s }," % (cp, zig_string(t[cp])))
lines.append("};")
lines.append("")

# Named HTML entities `fromAscii` reads (Latin-1 and the usual punctuation).
ents = {}
for name, cp in html.entities.name2codepoint.items():
    if cp >= 0xA0 or name in ("amp", "lt", "gt", "quot"):
        ents[name] = cp
ents["apos"] = 0x27
for name, cp in {"hellip": 0x2026, "mdash": 0x2014, "ndash": 0x2013}.items():
    ents[name] = cp
lines.append("pub const NamedEntity = struct { name: []const u8, cp: u21 };")
lines.append("")
lines.append("pub const entities = [_]NamedEntity{")
for name in sorted(ents):
    lines.append('    .{ .name = "%s", .cp = 0x%x },' % (name, ents[name]))
lines.append("};")
lines.append("")
open("src/asciitable.zig", "w").write("\n".join(lines))
print("%d replacements, %d entities" % (len(t), len(ents)), file=sys.stderr)
