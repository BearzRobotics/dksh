#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Write syntaxes/dksh.tmLanguage.json from the compiler's own word lists.

    python3 gen.py          rewrite the grammar
    python3 gen.py --check  exit 1 if it is stale (tests/toolsync.py does this)

The grammar is a TextMate grammar: plain JSON, read by VS Code, VSCodium,
Eclipse Theia, Sublime Text, Zed and anything else that reads .tmLanguage.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
OUT = os.path.join(HERE, "syntaxes", "dksh.tmLanguage.json")


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


H = {}
for n, k in re.findall(r'\.\{ \.name = "((?:[^"\\]|\\.)*)", \.kind = \.(\w+)', read("src/helpdata.zig")):
    H.setdefault(k, []).append(n)
KEYWORDS = re.findall(r'"(\w+)"', re.search(r"pub const keywords = \[_\]\[\]const u8\{(.*?)\};", read("src/parser.zig"), re.S).group(1))
SPECIAL = ["else", "in", "extends", "catch", "finally", "as", "pub", "orelse"]
LITERALS = ["true", "false", "null"]
STORAGE = {"var", "const", "pub"}
CONTROL = {"if", "else", "switch", "orelse", "while", "for", "in", "return", "break", "continue", "yield",
           "defer", "try", "catch", "finally"}
words = sorted(set(KEYWORDS + SPECIAL) - set(LITERALS))
storage = [w for w in words if w in STORAGE]
control = [w for w in words if w in CONTROL]
other = [w for w in words if w not in STORAGE and w not in CONTROL]
commands = sorted(H.get("command", []))
functions = sorted({f for f in H.get("function", []) if "." not in f} | set(H.get("form", [])) | {"status"})
members = {}
for f in H.get("function", []):
    if "." in f:
        g, m = f.split(".", 1)
        members.setdefault(g, []).append(m)
stages = sorted(H.get("stage", []))


def alt(ws):
    return "|".join(re.escape(w) for w in sorted(ws, key=lambda w: (-len(w), w)))


def rule(name, match, **kw):
    r = {"name": name, "match": match}
    r.update(kw)
    return r


# Braces and parentheses nest inside "${ }" and "$( )": a map, a lambda body or a call
# in there must not end the interpolation at its own closing character.
NEST = [{"include": "#braces"}, {"include": "#parens"}, {"include": "$self"}]
interp = {"begin": r"\$\{", "end": r"\}", "name": "meta.interpolation.dksh",
          "beginCaptures": {"0": {"name": "punctuation.section.interpolation.begin.dksh"}},
          "endCaptures": {"0": {"name": "punctuation.section.interpolation.end.dksh"}},
          "patterns": NEST}
cmdsub = {"begin": r"[$@]\(", "end": r"\)", "name": "meta.substitution.dksh",
          "beginCaptures": {"0": {"name": "punctuation.section.substitution.begin.dksh"}},
          "endCaptures": {"0": {"name": "punctuation.section.substitution.end.dksh"}},
          "patterns": NEST}
inside = [rule("constant.character.escape.dksh", r"\\(u\{[0-9a-fA-F]+\}|x[0-9a-fA-F]{2}|0[0-7]{1,3}|.)"), interp, cmdsub,
          rule("variable.other.dksh", r"\$[A-Za-z_]\w*")]

grammar = {
    "$schema": "https://raw.githubusercontent.com/martinring/tmlanguage/master/tmlanguage.json",
    "name": "dksh",
    "scopeName": "source.dksh",
    "patterns": [{"include": "#comment"}, {"include": "#string"}, {"include": "#redirect"}, {"include": "#number"},
                 {"include": "#definition"}, {"include": "#keyword"}, {"include": "#builtin"},
                 {"include": "#variable"}, {"include": "#operator"}, {"include": "#command"}],
    "repository": {
        "braces": {"begin": r"\{", "end": r"\}", "patterns": NEST},
        "parens": {"begin": r"\(", "end": r"\)", "patterns": NEST},
        "comment": {"patterns": [
            rule("comment.line.shebang.dksh", r"\A#!.*$"),
            rule("comment.line.number-sign.dksh", r"(?:^|(?<=\s))#.*$")]},
        "string": {"patterns": [
            {"name": "string.quoted.triple.dksh", "begin": '"""', "end": '"""', "patterns": inside},
            {"name": "string.quoted.double.dksh", "begin": '"', "end": '"', "patterns": inside},
            {"name": "string.quoted.single.dksh", "begin": "'", "end": "'"}]},
        "number": {"patterns": [
            rule("constant.numeric.float.dksh", r"\b\d[\d_]*\.\d[\d_]*(?:[eE][-+]?\d+)?\b|\b\d[\d_]*[eE][-+]?\d+\b"),
            rule("constant.numeric.hex.dksh", r"\b0[xX][0-9a-fA-F_]+\b"),
            rule("constant.numeric.octal.dksh", r"\b0[oO][0-7_]+\b"),
            rule("constant.numeric.binary.dksh", r"\b0[bB][01_]+\b"),
            rule("constant.numeric.integer.dksh", r"\b\d[\d_]*\b")]},
        "keyword": {"patterns": [
            rule("constant.language.dksh", r"\b(%s)\b" % alt(LITERALS)),
            rule("variable.language.self.dksh", r"\b(self|super)\b"),
            rule("storage.modifier.dksh", r"\b(%s)\b" % alt(storage)),
            rule("keyword.control.dksh", r"\b(%s)\b" % alt(control)),
            rule("keyword.declaration.dksh", r"\b(%s)\b" % alt(other)),
            rule("keyword.declaration.dksh", r"\btest\b(?=\s+[\"'])")]},
        "definition": {"patterns": [
            {"match": r"\b(fn)\s+(init)\b", "captures": {"1": {"name": "keyword.declaration.dksh"}, "2": {"name": "entity.name.function.constructor.dksh"}}},
            {"match": r"\b(fn)\s+([A-Za-z_]\w*)", "captures": {"1": {"name": "keyword.declaration.dksh"}, "2": {"name": "entity.name.function.dksh"}}},
            {"match": r"\b(fn)\s+(\"[^\"\n]*\")", "captures": {"1": {"name": "keyword.declaration.dksh"}, "2": {"name": "entity.name.function.command.dksh"}}},
            {"match": r"\b(class)\s+([A-Za-z_]\w*)", "captures": {"1": {"name": "keyword.declaration.dksh"}, "2": {"name": "entity.name.type.class.dksh"}}},
            {"match": r"\b(struct)\s+([A-Za-z_]\w*)", "captures": {"1": {"name": "keyword.declaration.dksh"}, "2": {"name": "entity.name.type.struct.dksh"}}},
            {"match": r"\b(enum)\s+([A-Za-z_]\w*)", "captures": {"1": {"name": "keyword.declaration.dksh"}, "2": {"name": "entity.name.type.enum.dksh"}}},
            {"match": r"\b(extends)\s+([A-Za-z_]\w*)", "captures": {"1": {"name": "keyword.declaration.dksh"}, "2": {"name": "entity.other.inherited-class.dksh"}}},
            {"match": r"\b(catch)\s*\(\s*([A-Za-z_]\w*)(?:\s*(:)\s*([A-Za-z_][\w.]*))?", "captures": {"1": {"name": "keyword.control.dksh"}, "2": {"name": "variable.parameter.dksh"}, "3": {"name": "punctuation.separator.type.dksh"}, "4": {"name": "entity.name.type.dksh"}}},
            {"match": r"(:)\s*\b(string|int|float|bool)\b(?!\s*\()", "captures": {"1": {"name": "punctuation.separator.type.dksh"}, "2": {"name": "storage.type.dksh"}}}]},
        "redirect": {"patterns": [
            rule("keyword.operator.redirect.dksh", r"(?<=^|\s)[12]>&[12](?=\s|$)|(?<=^|\s)[12]>>?(?![=>])|&>>?|<<<|(?<=\s)>>(?=\s)")]},
        "builtin": {"patterns": [
            rule("support.function.library.dksh", r"\b(%s)\.(?:%s)\b" % (alt(members), alt({m for ms in members.values() for m in ms}))),
            rule("support.function.stage.dksh", r"(?<=\|>)\s*\b(%s)\b" % alt(stages)),
            rule("entity.name.function.stage.dksh", r"(?<=\|>)\s*[A-Za-z_]\w*"),
            rule("support.function.builtin.dksh", r"(?<![.\w])(%s)(?=\()" % alt(functions)),
            rule("entity.name.function.method.dksh", r"(?<=\.)[A-Za-z_]\w*(?=\()"),
            rule("variable.other.property.dksh", r"(?<=[(,]|[(,]\s|=>\s)\.[A-Za-z_]\w*"),
            rule("entity.name.function.call.dksh", r"(?<![.\w])[A-Za-z_]\w*(?=\()"),
            rule("variable.language.dksh", r"\benv(?=\.)")]},
        "variable": {"patterns": [
            rule("variable.other.dksh", r"\$[A-Za-z_]\w*"),
            rule("variable.other.spread.dksh", r"(?<=^|[\s(\[,])@[A-Za-z_]\w*"),
            cmdsub, interp]},
        "operator": {"patterns": [
            rule("keyword.operator.pipe.dksh", r"\|>"),
            rule("keyword.operator.dksh", r"\|\||&&|==|!=|=~|!~|<=|>=|=>|\.\.\.?|\+\+|--|<<=|>>=|[-+*/%&|^]=|(?<=\s)[-+*/%&|^<>=~?:!](?=\s)"),
            rule("variable.parameter.option.dksh", r"(?<=^|\s)--?[A-Za-z][-\w]*"),
            rule("constant.other.job.dksh", r"(?<=\s)%\d+\b")]},
        "command": {"patterns": [
            rule("support.function.builtin.command.dksh", r"(?:^\s*|(?<=[;|&{(])\s*)\b(%s)\b(?![-\w.]*\s*[(=])" % alt(commands)),
            rule("entity.name.command.dksh", r"^\s*(?!(?:" + alt(words + LITERALS) + r"|test)\b)[A-Za-z_./~][-\w./+~]*(?=\s|$)(?!\s*(?:[-+*/%&|^]?=[^=~]|\(|:))")]},
    },
}


def render():
    return json.dumps(grammar, indent=2) + "\n"


if __name__ == "__main__":
    text = render()
    if "--check" in sys.argv:
        old = open(OUT, encoding="utf-8").read() if os.path.exists(OUT) else ""
        sys.exit(0 if old == text else 1)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(text)
