" Vim syntax file
" Language:   dksh (the shell and scripting language, https://github.com/BearzRobotics/dksh)
" Maintainer: the dksh project
" License:    GPL-2.0-or-later
"
" dksh has a command mode and an expression mode. Vim cannot parse that, so
" this is a lexer that approximates it: a word where a command can start (the
" start of a line, or after `|`, `&&`, `;`, `{`, `$(`, `if`, `while`, `!`) is a
" command, unless an assignment, a call, a label or a map key follows it.
"
" The word lists below are checked against src/helpdata.zig and src/parser.zig
" by tests/vim.py. Keep the BEGIN/END markers and one quoted word per entry.

if exists("b:current_syntax")
  finish
endif

let s:cpo_save = &cpo
set cpo&vim

syn case match

" --- the words ----------------------------------------------------------

" BEGIN keywords-storage
let s:kw_storage = ['var', 'const', 'pub']
" END keywords-storage

" BEGIN keywords-conditional
let s:kw_conditional = ['if', 'else', 'switch', 'orelse']
" END keywords-conditional

" BEGIN keywords-repeat
let s:kw_repeat = ['while', 'for', 'in']
" END keywords-repeat

" BEGIN keywords-flow
let s:kw_flow = ['return', 'break', 'continue', 'yield', 'defer']
" END keywords-flow

" BEGIN keywords-exception
let s:kw_exception = ['try', 'catch', 'finally']
" END keywords-exception

" BEGIN keywords-declaration
let s:kw_declaration = ['fn', 'class', 'struct', 'enum', 'extends', 'subshell']
" END keywords-declaration

" BEGIN keywords-include
let s:kw_include = ['import']
" END keywords-include

" BEGIN literals
let s:literals = ['true', 'false', 'null']
" END literals

" Built-in commands: only at the start of a command.
" BEGIN commands
let s:commands = ['cd', 'exit', 'source', 'set', 'jobs', 'fg', 'bg', 'wait',
      \ 'disown', 'kill', 'exec', 'history', 'which', 'command', 'umask',
      \ 'ulimit', 'help', 'pwd', 'hash', 'echo', 'status']
" END commands

" Built-in functions: only when called, `name(`.
" BEGIN functions
let s:functions = ['CommandError', 'Error', 'FileError', 'LockError', 'Pty', 'assert', 'bool',
      \ 'capture', 'cwd', 'error', 'exists', 'exit', 'float', 'glob',
      \ 'input', 'int', 'isDir', 'isFile', 'isInstance', 'isLink', 'kill',
      \ 'len', 'map', 'print', 'printErr', 'readStdin', 'regex', 'sleep',
      \ 'str', 'trap', 'type']
" END functions

" Library groups and their members: `path.base`, `json.parse`, ...
" BEGIN modules
let s:modules = {
      \ 'complete': ['kind'],
      \ 'text': ['split', 'join', 'trim', 'trimStart', 'trimEnd', 'trimPrefix', 'trimSuffix', 'cut', 'contains', 'indexOf', 'count', 'padLeft', 'padRight', 'center', 'title', 'reverse', 'lines', 'fit', 'encode', 'decode', 'regexEscape', 'slice', 'repeat', 'dos2unix', 'unix2dos', 'ord', 'chr', 'startsWith', 'endsWith', 'replace', 'upper', 'lower', 'shellQuote', 'chars', 'width', 'toAscii', 'fromAscii', 'isAscii', 'isUtf8', 'nonAscii'],
      \ 'list': ['push', 'pop', 'keys', 'values', 'collect', 'repeat', 'range', 'sum', 'any', 'merge', 'find', 'contains', 'sort', 'reverse', 'unique', 'shuffle', 'sample', 'flatten', 'zip', 'chunk', 'insert', 'remove', 'indexOf'],
      \ 'file': ['read', 'readAt', 'write', 'append', 'lines', 'mkdir', 'lock', 'copy', 'move', 'remove', 'list', 'walk', 'chmod', 'chown', 'symlink', 'readLink', 'touch', 'tempDir', 'tempFile'],
      \ 'debug': ['breakpoint', 'pipeStatus', 'gc', 'noLeak', 'gcStress'],
      \ 'flow': ['retry', 'waitFor', 'timeout'],
      \ 'path': ['base', 'dir', 'short', 'join', 'type', 'ext', 'stem', 'match', 'abs', 'clean', 'relative', 'expand', 'stat'],
      \ 'json': ['parse', 'stringify', 'load', 'save'],
      \ 'yaml': ['parse', 'stringify', 'load', 'save'],
      \ 'xml': ['parse', 'stringify', 'load', 'save'],
      \ 'plist': ['parse', 'load'],
      \ 'module': ['help'],
      \ 'ziggy': ['parse', 'stringify', 'load', 'save'],
      \ 'csv': ['parse', 'stringify', 'load', 'save'],
      \ 'tsv': ['parse', 'stringify', 'load', 'save'],
      \ 'zsv': ['parse', 'stringify', 'load', 'save', 'schema'],
      \ 'toml': ['parse', 'stringify', 'load', 'save'],
      \ 'time': ['now', 'at', 'parse', 'format', 'measure', 'duration', 'since', 'monotonic', 'add', 'truncate', 'when', 'fromFiletime', 'toFiletime', 'fromDos', 'toDos', 'formatDuration'],
      \ 'sys': ['hostName', 'pid', 'uuid', 'user', 'uid', 'isRoot', 'scriptDir', 'ppid', 'os', 'which', 'platform', 'exe', 'version', 'requires', 'arch', 'kernel', 'cpuCount', 'memory', 'uptime', 'loadavg', 'mounts', 'users', 'groups', 'services'],
      \ 'envfile': ['parse', 'stringify', 'load', 'save'],
      \ 'ini': ['parse', 'stringify', 'load', 'save'],
      \ 'table': ['parse'],
      \ 'bytes': ['len', 'random', 'slice', 'formatSize', 'get', 'toInts', 'fromInts', 'hex', 'fromHex', 'unpack', 'u8', 'u16', 'u32', 'u64', 'pack'],
      \ 'term': ['readPassword', 'expandPrompt', 'isTerminal', 'size', 'write', 'style', 'moveTo', 'bind', 'unbind', 'bindings', 'clear', 'cursor', 'screen', 'readKey', 'readBytes', 'writeRaw', 'level', 'info', 'hasGraphics', 'image', 'placeImage', 'deleteImage', 'deleteImages', 'placeholder', 'addFrame', 'animate', 'composeFrames', 'mouse'],
      \ 'ui': ['box', 'label', 'text', 'list', 'status', 'progress', 'hit', 'rowAt', 'clicks', 'drag', 'animation', 'advance', 'frameOf', 'spinner', 'menu', 'confirm', 'input', 'view', 'drawBox', 'drawLabel', 'drawText', 'drawList', 'drawStatus', 'drawProgress', 'plain', 'wrap', 'textLevel', 'active', 'caps', 'level', 'canvas', 'layer', 'dropLayer', 'clearLayer', 'put', 'fill', 'sprite', 'putSprite', 'flush', 'redraw', 'fit', 'lines', 'stats', 'frame', 'split', 'center', 'margin', 'run'],
      \ 'std': [],
      \ 'ffi': ['open', 'fn', 'alloc', 'free', 'read', 'write', 'errno', 'close'],
      \ 'math': ['min', 'max', 'abs', 'floor', 'ceil', 'round', 'random', 'hex', 'oct', 'bin', 'sqrt', 'pow', 'sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'atan2', 'hypot', 'exp', 'log', 'log2', 'log10', 'sign', 'clamp', 'gcd', 'divmod', 'trunc', 'isNaN', 'sum', 'avg', 'median', 'stddev', 'seed'],
      \ 'testing': ['passed', 'failed', 'section', 'eq', 'ne', 'throws', 'approx', 'matches', 'skip', 'env', 'snapshot', 'bench'],
      \ 'cli': ['parse'],
      \ 'log': ['debug', 'info', 'warn', 'error', 'fatal', 'setup', 'level'],
      \ 'hash': ['sha256', 'sha256File', 'hmac', 'sha1', 'sha1File', 'sha512', 'sha512File', 'md5', 'md5File', 'crc32', 'crc32File'],
      \ 'base64': ['encode', 'decode'],
      \ 'url': ['encode', 'decode'],
      \ 'gfx': ['buffer', 'free', 'size', 'clear', 'pixel', 'get', 'line', 'rect', 'mesh', 'loadObj', 'freeMesh', 'render', 'checksum', 'bytes', 'text', 'blocks', 'show'],
      \ 'pty': ['spawn', 'read', 'write', 'resize', 'wait', 'kill', 'close', 'ready'],
      \ }
" END modules

" Fields of a date value: `t.year`.
" BEGIN fields
let s:fields = ['pi', 'e', 'tau', 'year', 'month', 'day', 'hour', 'minute', 'second',
      \ 'nanosecond', 'offset', 'weekday', 'unix']
" END fields

" Methods of a regex value: `r.test(s)`.
" BEGIN methods
let s:methods = ['test', 'match', 'matchAll', 'replace', 'split']
" END methods

" Stages: the word after `|>`.
" BEGIN stages
let s:stages = ['where', 'first', 'select', 'sortBy', 'map', 'from', 'to',
      \ 'last', 'skip', 'uniq', 'any', 'all', 'compact', 'reject', 'get',
      \ 'columns', 'groupBy', 'reverse', 'each', 'insert', 'update', 'rename',
      \ 'default', 'flatten', 'enumerate', 'append', 'prepend', 'merge', 'zip',
      \ 'count', 'measure', 'reduce', 'schema', 'tap', 'lines', 'table', 'list',
      \ 'drop', 'takeWhile', 'skipWhile', 'chunks', 'window', 'upsert', 'transpose',
      \ 'join', 'items', 'find', 'union', 'intersect', 'except']
" END stages

" --- comments ------------------------------------------------------------

syn keyword dkshTodo contained TODO FIXME XXX NOTE
" A # starts a comment at the start of a word, never inside one (a#b).
syn match   dkshComment /\%(^\|\s\)\@<=#.*$/ contains=dkshTodo,@Spell
syn match   dkshShebang /\%^#!.*$/

" --- numbers and literals --------------------------------------------------

syn match dkshNumber /\<\d[0-9_]*\>/
syn match dkshNumber /\<0[xX]\x[0-9a-fA-F_]*\>/
syn match dkshNumber /\<0[oO][0-7][0-7_]*\>/
syn match dkshNumber /\<0[bB][01][01_]*\>/
syn match dkshFloat  /\<\d[0-9_]*\.\d[0-9_]*\%([eE][-+]\?\d\+\)\?\>/
syn match dkshFloat  /\<\d[0-9_]*[eE][-+]\?\d\+\>/

execute 'syn keyword dkshBoolean ' . join(filter(copy(s:literals), 'v:val !=# "null"'))
syn keyword dkshNull null

" --- keywords ------------------------------------------------------------

execute 'syn keyword dkshStorage '     . join(s:kw_storage)
execute 'syn keyword dkshConditional ' . join(s:kw_conditional)
execute 'syn keyword dkshRepeat '      . join(s:kw_repeat)
execute 'syn keyword dkshFlow '        . join(s:kw_flow)
execute 'syn keyword dkshException '   . join(s:kw_exception)
execute 'syn keyword dkshDeclaration ' . join(s:kw_declaration)
execute 'syn keyword dkshInclude '     . join(s:kw_include)
" `as` is a word like any other except after an import.
syn match dkshInclude /\%(^\s*import\s\+\%("[^"]*"\|'[^']*'\|\S\+\)\s\+\)\@<=as\>/
" --- calls, commands, definitions ---------------------------------------------
"
" Later items win over earlier ones that start at the same place, so the general
" patterns come first. A pattern that starts after text that another item has
" already taken (a keyword, a delimiter) looks back at that text with \@<=
" instead of using \zs, which would lose to the item that owns the text.

" A name followed at once by ( is a call; the built-in ones are listed below.
syn match dkshCall /\%(\.\)\@<!\<\h\w*\ze(/

" A word where a command can start. Not one followed by an assignment, a call,
" a label or a map key.
let s:word = '[A-Za-z_./~][-A-Za-z0-9_./+~]*'
let s:notword = '[-A-Za-z0-9_./+~]\@!'
let s:notuse = '\%(\s*\%([-+*/%&|^]\?=\%([=~]\)\@!\|<<=\|>>=\|++\|--\)\|(\|\[\|:\)\@!'
let s:after = '\%(\$(\|@(\|\%(\$\)\@<!{\|;\|&&\||\|\<if\s\+\|\<while\s\+\|!\s\+\)\@<=\s*'
let s:start = '\%(' . s:after . '\|^\s*\)\zs'
execute 'syn match dkshCommand /' . s:start . s:word . s:notword . s:notuse . '/'
" (A lookbehind and not \zs here: the longer pattern with s:notuse used too much memory.)
execute 'syn match dkshBuiltinCmd /\%(' . s:after . '\|^\s*\)\@<=\%(' . join(s:commands, '\|') . '\)\>' . s:notword . '(\@!/'

syn match dkshFuncDef /\%(\<fn\s\+\)\@<=\h\w*/
syn match dkshTypeDef /\%(\<\%(class\|struct\|enum\|extends\)\s\+\)\@<=\h\w*/
" outer: for (...)
syn match dkshLabel   /^\s*\zs\h\w*\ze:\s*\%(for\|while\)\>/

execute 'syn match dkshBuiltin /\%(\.\)\@<!\<\%(' . join(s:functions, '\|') . '\)\ze(/'
" status(cmd) and status() are calls of the command `status`, so it is not in the function list
syn match dkshBuiltin /\%(\.\)\@<!\<status\ze(/
for s:m in sort(keys(s:modules))
  execute 'syn match dkshBuiltin /\<' . s:m . '\.\%(' . join(s:modules[s:m], '\|') . '\)\>/'
endfor
execute 'syn match dkshField /\%(\.\)\@<=\%(' . join(s:fields, '\|') . '\)\>/'
execute 'syn match dkshMethod /\%(\.\)\@<=\%(' . join(s:methods, '\|') . '\)\ze(/'
" env.NAME, and the leading-dot accessor of where(.age > 30)
syn match dkshSpecialVar /\<env\>\ze\./
syn match dkshAccessor   /\%([(,]\s*\)\@<=\.\h\w*/
" the stage after |>: any name, and the known ones in their own group
syn match dkshStageUser /\%(|>\s*\)\@<=\h\w*/
execute 'syn match dkshStage /\%(|>\s*\)\@<=\%(' . join(s:stages, '\|') . '\)\>/'
" test "name" { ... }
syn match dkshDeclaration /\<test\>\ze\s\+["']/

" --- variables and substitution ---------------------------------------------

syn match dkshVariable /\$\h\w*/
syn match dkshSpread   /\%([ \t([,]\)\@<=@\h\w*/
syn match dkshSpread   /^@\h\w*/

" ${ expression } nests: braces inside it are blocks or maps.
syn region dkshBlock matchgroup=dkshDelimiter start=/{/ end=/}/ transparent contains=TOP
syn region dkshParen matchgroup=dkshDelimiter start=/(/ end=/)/ transparent contains=TOP
syn region dkshBrack matchgroup=dkshDelimiter start=/\[/ end=/\]/ transparent contains=TOP
syn region dkshInterp matchgroup=dkshInterpDelim start=/\${/ end=/}/ contains=TOP
syn region dkshCmdSub matchgroup=dkshInterpDelim start=/[$@](/ end=/)/ contains=TOP

" --- strings ---------------------------------------------------------------------

syn match dkshEscape /\\\%(u{\x\+}\|x\x\x\|0\o\{1,3}\|.\)/ contained
syn cluster dkshInString contains=dkshEscape,dkshInterp,dkshCmdSub,dkshVariable
syn region dkshString start=/'/ end=/'/
syn region dkshString start=/"/ skip=/\\./ end=/"/ contains=@dkshInString,@Spell
syn region dkshString start=/"""/ skip=/\\./ end=/"""/ contains=@dkshInString,@Spell

" --- operators ---------------------------------------------------------------------

" `..` is the range and slice operator after a value or a bracket; in command mode `..` is a path (cd ..)
syn match dkshOperator /\%(\w\|[)\]]\)\@<=\.\.\%(\.\)\@!/
syn match dkshOperator /\%([\[(,]\s*\)\@<=\.\.\%(\.\)\@!/
syn match dkshOperator /||\|&&\||>\|==\|!=\|=\~\|!\~\|<=\|>=\|=>\|\.\.\.\|++\|--\|<<<\|<<=\|>>=/
syn match dkshOperator /\s\zs\%([-+*/%&|^<>=~?]\|<<\|>>\|[-+*/%&|^]=\)\ze\s/
syn match dkshOperator /\%(^\|[^[:alnum:]_$]\)\zs!\ze[[:alpha:]_(]/
syn match dkshOperator /\s\zs&\ze\s*\%($\|;\|#\)/
" the : of a ternary, between spaces
syn match dkshOperator /\s\zs:\ze\s/
" redirections: 2> out, 2>&1, &> out
syn match dkshRedirect /\<\d>>\?\%(&\d\>\)\?/
syn match dkshRedirect /&>>\?/
" command options: -l, --color=auto
syn match dkshOption /\%(^\|\s\)\zs--\?\a[-[:alnum:]_]*/
" job specs: fg %1
syn match dkshJob /\s\zs%\d\+\>/
" ~ and ~user at the start of a word
syn match dkshTilde /\%(^\|\s\|=\)\zs\~\%(\h\w*\)\?\ze\%(\/\|\s\|$\)/
syn match dkshContinue /\\$/

" --- colors ------------------------------------------------------------------------

hi def link dkshComment       Comment
hi def link dkshShebang       PreProc
hi def link dkshTodo          Todo
hi def link dkshNumber        Number
hi def link dkshFloat         Float
hi def link dkshBoolean       Boolean
hi def link dkshNull          Constant
hi def link dkshStorage       StorageClass
hi def link dkshConditional   Conditional
hi def link dkshRepeat        Repeat
hi def link dkshFlow          Statement
hi def link dkshException     Exception
hi def link dkshDeclaration   Keyword
hi def link dkshInclude       Include
hi def link dkshFuncDef       Function
hi def link dkshTypeDef       Type
hi def link dkshLabel         Label
hi def link dkshCall          Function
hi def link dkshCommand       Identifier
hi def link dkshBuiltinCmd    Statement
hi def link dkshBuiltin       Function
hi def link dkshField         Identifier
hi def link dkshMethod        Function
hi def link dkshSpecialVar    Identifier
hi def link dkshAccessor      Identifier
hi def link dkshStageUser     Function
hi def link dkshStage         Special
hi def link dkshVariable      Identifier
hi def link dkshSpread        Identifier
hi def link dkshInterpDelim   Special
hi def link dkshDelimiter     Delimiter
hi def link dkshString        String
hi def link dkshEscape        SpecialChar
hi def link dkshOperator      Operator
hi def link dkshRedirect      Operator
hi def link dkshOption        PreProc
hi def link dkshJob           Special
hi def link dkshTilde         Special
hi def link dkshContinue      Special

let b:current_syntax = "dksh"

let &cpo = s:cpo_save
unlet s:cpo_save
