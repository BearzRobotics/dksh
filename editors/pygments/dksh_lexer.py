# SPDX-License-Identifier: GPL-2.0-or-later
"""A Pygments lexer for dksh, the shell and scripting language.

Use it without installing anything:

    pygmentize -l editors/pygments/dksh_lexer.py:DkshLexer -x -f html script.dksh

or from Python:

    from dksh_lexer import DkshLexer

dksh has a command mode and an expression mode that a regular-expression lexer
cannot tell apart exactly. This one follows the rules of the prompt's own
colors (src/repl.zig) and of editors/vim/syntax/dksh.vim: a word where a
command can start (a line start, or after `;`, `&&`, `||`, `|`, `{`, `$(`,
`if`, `while`) is a command unless an assignment, a call, an index or a label
follows it; after `var`, `const`, `return`, `yield` and `=` the rest of the
line is an expression.

Needs Pygments 2.19 or later and nothing else. The word lists between the BEGIN
and END markers are written by gen.py from src/helpdata.zig and src/parser.zig;
tests/pygments.py fails when they are stale, and when any script of the
repository, any example or any dksh block of the documents produces an Error
token.

Token types (the same names as the other tools' highlights):

    Keyword, Keyword.Declaration, Keyword.Namespace   var const fn class ..., import as
    Keyword.Constant                                  true false null
    Name.Builtin                                      built-in functions, library functions
                                                      (text.split), stages after |> and
                                                      built-in commands (cd, echo, ...)
    Name.Builtin.Pseudo                               env, self, args
    Name.Function                                     a function being defined or called,
                                                      a command word, a user stage
    Name.Class                                        a class, struct or enum name
    Name.Variable                                     $name, @name, a declared name, env.NAME
    Name.Property                                     a member after a dot
    Name.Attribute                                    a command option (-l, --color=auto)
    Operator, Punctuation                             |>, =>, .., redirections, ...
    String.Single, String.Double, String.Escape       'raw', "text", \\n
    String.Interpol                                   ${ }, $( ) and $name inside a string
    String.Regex                                      regex('...'), the right side of =~ and !~
    Number.Integer, Number.Hex, Number.Oct, Number.Bin, Number.Float
    Comment.Single, Comment.Hashbang
"""
import re

from pygments.lexer import RegexLexer, bygroups, default, include
from pygments.token import (Comment, Keyword, Name, Number, Operator, Punctuation,
                            String, Text, Whitespace)

__all__ = ["DkshLexer"]

# ---------------------------------------------------------------- word lists
# Written by gen.py from the compiler's own tables. Keep the markers.

# BEGIN keywords
KEYWORDS = [
    'var', 'const', 'if', 'while', 'for', 'fn', 'class', 'return', 'break', 'continue', 'try',
    'import', 'subshell', 'yield', 'enum', 'switch', 'defer', 'struct',
]
# END keywords

# BEGIN commands
COMMANDS = [
    'cd', 'pwd', 'exit', 'echo', 'source', 'set', 'jobs', 'fg', 'bg', 'wait', 'disown', 'kill',
    'exec', 'history', 'hash', 'which', 'command', 'umask', 'ulimit', 'help', 'status',
]
# END commands

# BEGIN functions
FUNCTIONS = [
    'CommandError', 'Error', 'FileError', 'LockError', 'Pty', 'assert', 'bool', 'capture',
    'cwd', 'error', 'exists', 'exit', 'float', 'glob', 'input', 'int', 'isDir', 'isFile',
    'isInstance', 'isLink', 'kill', 'len', 'map', 'print', 'printErr', 'readStdin', 'regex',
    'sleep', 'str', 'trap', 'type',
]
# END functions

# BEGIN stages
STAGES = [
    'where', 'first', 'select', 'sortBy', 'map', 'from', 'to', 'last', 'skip', 'drop',
    'takeWhile', 'skipWhile', 'chunks', 'window', 'upsert', 'transpose', 'join', 'items',
    'find', 'union', 'intersect', 'except', 'uniq', 'any', 'all', 'compact', 'reject', 'get',
    'columns', 'groupBy', 'reverse', 'each', 'insert', 'update', 'rename', 'default', 'flatten',
    'enumerate', 'append', 'prepend', 'merge', 'zip', 'count', 'measure', 'reduce', 'schema',
    'tap', 'lines', 'table', 'list',
]
# END stages

# BEGIN fields
FIELDS = [
    'pi', 'e', 'tau', 'year', 'month', 'day', 'hour', 'minute', 'second', 'nanosecond',
    'offset', 'weekday', 'unix',
]
# END fields

# BEGIN methods
METHODS = [
    'test', 'match', 'matchAll', 'replace', 'split',
]
# END methods

# BEGIN modules
MODULES = {
    'complete': ['kind'],
    'text': ['split', 'join', 'trim', 'trimStart', 'trimEnd', 'trimPrefix', 'trimSuffix', 'cut', 'contains', 'indexOf', 'count', 'padLeft', 'padRight', 'center', 'title', 'reverse', 'lines', 'fit', 'encode', 'decode', 'regexEscape', 'slice', 'repeat', 'dos2unix', 'unix2dos', 'ord', 'chr', 'startsWith', 'endsWith', 'replace', 'upper', 'lower', 'shellQuote', 'chars', 'width', 'toAscii', 'fromAscii', 'isAscii', 'isUtf8', 'nonAscii'],
    'list': ['push', 'pop', 'keys', 'values', 'collect', 'repeat', 'range', 'sum', 'any', 'merge', 'find', 'contains', 'sort', 'reverse', 'unique', 'shuffle', 'sample', 'flatten', 'zip', 'chunk', 'insert', 'remove', 'indexOf'],
    'file': ['read', 'readAt', 'write', 'append', 'lines', 'mkdir', 'lock', 'copy', 'move', 'remove', 'list', 'walk', 'chmod', 'chown', 'symlink', 'readLink', 'touch', 'tempDir', 'tempFile'],
    'debug': ['breakpoint', 'pipeStatus', 'gc', 'noLeak', 'gcStress'],
    'flow': ['retry', 'waitFor', 'timeout'],
    'path': ['base', 'dir', 'short', 'join', 'type', 'ext', 'stem', 'match', 'abs', 'clean', 'relative', 'expand', 'stat'],
    'json': ['parse', 'stringify', 'load', 'save'],
    'yaml': ['parse', 'stringify', 'load', 'save'],
    'xml': ['parse', 'stringify', 'load', 'save'],
    'plist': ['parse', 'load'],
    'module': ['help'],
    'ziggy': ['parse', 'stringify', 'load', 'save'],
    'csv': ['parse', 'stringify', 'load', 'save'],
    'tsv': ['parse', 'stringify', 'load', 'save'],
    'zsv': ['parse', 'stringify', 'load', 'save', 'schema'],
    'toml': ['parse', 'stringify', 'load', 'save'],
    'time': ['now', 'at', 'parse', 'format', 'measure', 'duration', 'since', 'monotonic', 'add', 'truncate', 'when', 'fromFiletime', 'toFiletime', 'fromDos', 'toDos', 'formatDuration'],
    'sys': ['hostName', 'pid', 'uuid', 'user', 'uid', 'isRoot', 'scriptDir', 'ppid', 'os', 'which', 'platform', 'exe', 'version', 'requires', 'arch', 'kernel', 'cpuCount', 'memory', 'uptime', 'loadavg', 'mounts', 'users', 'groups', 'services'],
    'envfile': ['parse', 'stringify', 'load', 'save'],
    'ini': ['parse', 'stringify', 'load', 'save'],
    'table': ['parse'],
    'bytes': ['len', 'random', 'slice', 'formatSize', 'get', 'toInts', 'fromInts', 'hex', 'fromHex', 'unpack', 'u8', 'u16', 'u32', 'u64', 'pack'],
    'term': ['readPassword', 'expandPrompt', 'isTerminal', 'size', 'write', 'style', 'moveTo', 'bind', 'unbind', 'bindings', 'clear', 'cursor', 'screen', 'readKey', 'readBytes', 'writeRaw', 'level', 'info', 'hasGraphics', 'image', 'placeImage', 'deleteImage', 'deleteImages', 'placeholder', 'addFrame', 'animate', 'composeFrames', 'mouse'],
    'ui': ['box', 'label', 'text', 'list', 'status', 'progress', 'hit', 'rowAt', 'clicks', 'drag', 'animation', 'advance', 'frameOf', 'spinner', 'menu', 'confirm', 'input', 'view', 'drawBox', 'drawLabel', 'drawText', 'drawList', 'drawStatus', 'drawProgress', 'plain', 'wrap', 'textLevel', 'active', 'caps', 'level', 'canvas', 'layer', 'dropLayer', 'clearLayer', 'put', 'fill', 'sprite', 'putSprite', 'flush', 'redraw', 'fit', 'lines', 'stats', 'frame', 'split', 'center', 'margin', 'run'],
    'std': [],
    'ffi': ['open', 'fn', 'alloc', 'free', 'read', 'write', 'errno', 'close'],
    'math': ['min', 'max', 'abs', 'floor', 'ceil', 'round', 'random', 'hex', 'oct', 'bin', 'sqrt', 'pow', 'sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'atan2', 'hypot', 'exp', 'log', 'log2', 'log10', 'sign', 'clamp', 'gcd', 'divmod', 'trunc', 'isNaN', 'sum', 'avg', 'median', 'stddev', 'seed'],
    'testing': ['passed', 'failed', 'section', 'eq', 'ne', 'throws', 'approx', 'matches', 'skip', 'env', 'snapshot', 'bench'],
    'cli': ['parse'],
    'log': ['debug', 'info', 'warn', 'error', 'fatal', 'setup', 'level'],
    'hash': ['sha256', 'sha256File', 'hmac', 'sha1', 'sha1File', 'sha512', 'sha512File', 'md5', 'md5File', 'crc32', 'crc32File'],
    'base64': ['encode', 'decode'],
    'url': ['encode', 'decode'],
    'gfx': ['buffer', 'free', 'size', 'clear', 'pixel', 'get', 'line', 'rect', 'mesh', 'loadObj', 'freeMesh', 'render', 'checksum', 'bytes', 'text', 'blocks', 'show'],
    'pty': ['spawn', 'read', 'write', 'resize', 'wait', 'kill', 'close', 'ready'],
}
# END modules

# ---------------------------------------------------------------- kept by hand
# Words the grammar reads only where it expects them (docs/language.md, "Source
# text"); they may also be names, so a word of a command's arguments can look
# like one of these. tests/pygments.py checks that every one is lexed as a keyword.
SPECIAL = ["else", "in", "extends", "catch", "finally", "as", "pub", "orelse", "test"]
LITERALS = ["true", "false", "null"]
# Which keyword is which token; every other keyword is a plain Keyword.
DECLARATION = ["var", "const", "fn", "class", "struct", "enum", "subshell", "extends", "pub", "test"]
NAMESPACE = ["import", "as"]
# Where the value of a variable that is not a function is spelled as a word.
PSEUDO = ["env", "self", "args"]

_PLAIN_KEYWORDS = [k for k in KEYWORDS + SPECIAL if k not in DECLARATION and k not in NAMESPACE]

# ---------------------------------------------------------------- patterns
def words(names):
    """An alternation of literal words, longest first so a prefix never wins."""
    return "(?:" + "|".join(sorted(map(re.escape, names), key=lambda w: -len(w))) + ")"


NAME = r"[A-Za-z_]\w*"
# Not the middle of a word, a path, an option or a member.
BEFORE = r"(?<![\w.$@/~-])"
AFTER = r"(?![\w/~-]|\.\w)"
# What may follow a command word without making it something else: an
# assignment, an index, a call, a label or a map key, an increment.
NOTUSE = r"(?!\s*(?:[-+*/%&|^]?=(?![=~])|<<=|>>=|\+\+|--|\(|\[|:))"
CMDWORD = r"[A-Za-z_./~][-\w./+~]*"
KEYWORD_NOT_COMMAND = r"(?!(?:%s)(?![\w./~+-]))" % "|".join(sorted(KEYWORDS + SPECIAL + LITERALS, key=lambda w: -len(w)))
STRING_ARG = r"""'[^']*'|"(?:[^"\\]|\\.)*\""""
REDIRECT = r"(?<![\w$])(?:\d|&)?>>?(?:&\d)?"

_NUMBERS = [
    (BEFORE + r"0[xX][0-9a-fA-F_]+" + AFTER, Number.Hex),
    (BEFORE + r"0[oO][0-7_]+" + AFTER, Number.Oct),
    (BEFORE + r"0[bB][01_]+" + AFTER, Number.Bin),
    (BEFORE + r"\d[\d_]*\.\d[\d_]*(?:[eE][-+]?\d+)?" + AFTER, Number.Float),
    (BEFORE + r"\d[\d_]*[eE][-+]?\d+" + AFTER, Number.Float),
    (BEFORE + r"\d[\d_]*" + AFTER, Number.Integer),
]

_MEMBERS = [
    (BEFORE + r"(" + re.escape(g) + r")(\.)(" + "|".join(sorted(map(re.escape, ms), key=lambda w: -len(w))) + r")(?![\w])",
     bygroups(Name.Builtin, Punctuation, Name.Builtin))
    for g, ms in sorted(MODULES.items()) if ms
]


def _escaped():
    """The parts of a double-quoted string that are not text."""
    return [
        (r"\\(?:u\{[0-9a-fA-F]+\}|0[0-7]{1,3}|.|\n)", String.Escape),
        (r"\$\{", String.Interpol, "interp"),
        (r"\$\(", String.Interpol, ("cparen", "cmdstart")),
        (r"\$" + NAME, String.Interpol),
        (r"\$", String.Double),
    ]


class DkshLexer(RegexLexer):
    name = "dksh"
    aliases = ["dksh"]
    filenames = ["*.dksh"]
    mimetypes = ["text/x-dksh"]
    url = "https://github.com/BearzRobotics/dksh"

    tokens = {
        # ---- the start of a statement: a command word may stand here
        "cmdstart": [
            (r"[ \t]+", Whitespace),
            (r"\\\n", Whitespace),
            (r"(?:if|while|else)\b(?![\w./~-])", Keyword),
            (r"!(?=\s)", Operator),
            # an assignment: the rest of the line is an expression
            (r"(" + NAME + r"(?:\.\w+|\[[^\]\n]*\])*)([ \t]*)([-+*/%&|^]?=)(?![=~])",
             bygroups(Name.Variable, Whitespace, Operator), ("#pop", "exprline")),
            (r"(?:" + "|".join(sorted(map(re.escape, COMMANDS), key=lambda w: -len(w))) + r")(?![-\w./~+])" + NOTUSE,
             Name.Builtin, "#pop"),
            (KEYWORD_NOT_COMMAND + CMDWORD + r"(?![-\w./+~])" + NOTUSE, Name.Function, "#pop"),
            default("#pop"),
        ],

        # ---- everything every state knows
        "common": [
            (r"[ \t]+", Whitespace),
            (r"\\\n", Whitespace),
            (r"(?<![^\s;|&(){}\[,])#.*", Comment.Single),
            # strings
            (r'"""', String.Double, "triple"),
            (r'"', String.Double, "double"),
            (r"'[^']*'", String.Single),
            # regular expressions: the string of regex(...) and the right side of =~ and !~
            (r"(regex)(\()(\s*)(" + STRING_ARG + r")", bygroups(Name.Builtin, Punctuation, Whitespace, String.Regex), "paren"),
            (r"(=~|!~)(\s*)(" + STRING_ARG + r")", bygroups(Operator, Whitespace, String.Regex)),
            # declarations
            (BEFORE + r"(fn)(\s+)(" + NAME + r")", bygroups(Keyword.Declaration, Whitespace, Name.Function)),
            (BEFORE + r"(class|struct|enum|extends)(\s+)(" + NAME + r")", bygroups(Keyword.Declaration, Whitespace, Name.Class)),
            (BEFORE + r"(var|const)(\s+)(" + NAME + r")", bygroups(Keyword.Declaration, Whitespace, Name.Variable), "exprline"),
            (BEFORE + r"(?:return|yield)" + AFTER, Keyword, "exprline"),
            (BEFORE + r"test(?=\s+[\"'])", Keyword.Declaration),
            (BEFORE + words(LITERALS) + AFTER, Keyword.Constant),
            (BEFORE + words(DECLARATION) + AFTER, Keyword.Declaration),
            (BEFORE + words(NAMESPACE) + AFTER, Keyword.Namespace),
            (BEFORE + words([k for k in _PLAIN_KEYWORDS if k not in ("return", "yield")]) + AFTER, Keyword),
            # names of the language
            (BEFORE + r"(env)(\.)(" + NAME + r")", bygroups(Name.Builtin.Pseudo, Punctuation, Name.Variable)),
            (BEFORE + words(PSEUDO) + r"(?![\w/~-])", Name.Builtin.Pseudo),
            (r"(?:(?<=\()|(?<=[=<>!&|,] )|(?<=\[))status" + AFTER, Name.Builtin.Pseudo),
        ] + _MEMBERS + [
            # the structured pipe and the stage after it
            (r"(\|>)(\s*)(" + "|".join(sorted(map(re.escape, STAGES), key=lambda w: -len(w))) + r")(?![\w])",
             bygroups(Operator, Whitespace, Name.Builtin)),
            (r"(\|>)(\s*)(" + NAME + r")", bygroups(Operator, Whitespace, Name.Function)),
            (r"\|>", Operator),
            # calls
            (BEFORE + r"(status|capture)(\()", bygroups(Name.Builtin, Punctuation), ("cparen", "cmdstart")),
            (BEFORE + words(FUNCTIONS) + r"(?=\()", Name.Builtin),
            (r"(?<![\w$@/~-])" + NAME + r"(?=\()", Name.Function),
            # variables
            (r"\$\{", String.Interpol, "interp"),
            (r"[$@]\(", Punctuation, ("cparen", "cmdstart")),
            (r"\$" + NAME + r"(?:\.\w+)*", Name.Variable),
            (r"\$[?#@*!$0-9-]", Name.Variable.Magic),
            (r"(?<![\w$])@" + NAME + r"(?:\.\w+)*", Name.Variable),
            (r"~(?:" + NAME + r")?(?=/|\s|$)", Name.Variable.Magic),
        ] + _NUMBERS + [
            (r"\\.", String.Escape),
        ],

        # ---- expression-mode details
        "operators": [
            (r"\.\.\.|\.\.|=>|&&|\|\||==|!=|=~|!~|<=|>=|\+\+|--|<<<|<<=|>>=|<<|>>|[-+*/%&|^<>=!~?]=?", Operator),
            (r"[,.:]", Punctuation),
        ],
        "names": [
            (r"(?<![\w$@/~)\].-])(\.)(" + NAME + r")", bygroups(Punctuation, Name.Property)),
            (r"(?<=[\w)\]]\.)" + NAME + r"(?![\w(])", Name.Property),
            (r"(?<![\w$@/~-])\.(?=[A-Za-z_])", Punctuation),
            (NAME, Name),
        ],

        # ---- command-mode details
        "cmdops": [
            (r"(?<=\s)--?[A-Za-z][-\w]*", Name.Attribute),
            (r"\.\.\.|&&|\|\||==|!=|=~|!~|<=|>=|=>|\+\+|--|<<<", Operator),
            (r"(?<=\s)[-+*/%&|^<>=?~!]+(?=\s)", Operator),
        ],

        # ---- command-mode body: the root, `{ }` blocks and `$( )`
        "cmdbody": [
            (REDIRECT, Operator),
            include("common"),
            (r"&&|\|\||\|(?!>)|;|&(?![>&])", Operator, "cmdstart"),
            include("cmdops"),
            (r"\(", Punctuation, "paren"),
            (r"\[", Punctuation, "bracket"),
            (r"\{", Punctuation, ("brace", "cmdstart")),
            (r"[)\]}]", Punctuation),
            (r"<", Operator),
            (r"[^\s\"'(){}\[\];|&<>\\`]+", Text),
        ],
        # ---- expression-mode body: `( )`, `[ ]`, `${ }` and the rest of a `var` line
        "exprbody": [
            include("common"),
            include("operators"),
            include("names"),
            (r";", Punctuation),
            (r"\(", Punctuation, "paren"),
            (r"\[", Punctuation, "bracket"),
            (r"\{", Punctuation, ("brace", "cmdstart")),
            (r"[)\]}]", Punctuation),
            (r"[^\s\"'(){}\[\];|&<>\\`]+", Text),
        ],

        "root": [
            (r"\A#!.*", Comment.Hashbang),
            (r"\n", Whitespace, "cmdstart"),
            include("cmdbody"),
        ],
        "brace": [
            (r"\}", Punctuation, "#pop"),
            (r"\n", Whitespace, "cmdstart"),
            include("cmdbody"),
        ],
        "cparen": [
            (r"\)", Punctuation, "#pop"),
            (r"\n", Whitespace, "cmdstart"),
            include("cmdbody"),
        ],
        "paren": [
            (r"\)", Punctuation, "#pop"),
            (r"\s+", Whitespace),
            include("exprbody"),
        ],
        "bracket": [
            (r"\]", Punctuation, "#pop"),
            (r"\s+", Whitespace),
            include("exprbody"),
        ],
        "interp": [
            (r"\}", String.Interpol, "#pop"),
            (r"(:)([-+ #0]*\d*(?:\.\d+)?[a-zA-Z]?)(?=\})", bygroups(String.Interpol, String.Interpol)),
            (r"\s+", Whitespace),
            include("exprbody"),
        ],
        # the rest of the line after var, const, return, yield or an assignment
        "exprline": [
            (r"\n", Whitespace, ("#pop", "cmdstart")),
            # also the `;` of `for (var i = 0; i < n; i++)`: no command starts after it
            (r";", Punctuation, "#pop"),
            (r"[)\]}]", Punctuation, "#pop:2"),
            include("exprbody"),
        ],

        # ---- strings
        "double": [
            (r'"', String.Double, "#pop"),
            *_escaped(),
            (r'[^"\\$]+', String.Double),
        ],
        "triple": [
            (r'"""', String.Double, "#pop"),
            (r'"(?!"")', String.Double),
            *_escaped(),
            (r'[^"\\$]+', String.Double),
        ],
    }

    def get_tokens_unprocessed(self, text, stack=("root", "cmdstart")):
        # a script starts at a statement
        return RegexLexer.get_tokens_unprocessed(self, text, stack)
