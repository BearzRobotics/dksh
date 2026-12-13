; Highlights for dksh. Capture names are the standard set of nvim-treesitter.
; The word lists between BEGIN and END are written by gen.py from
; src/helpdata.zig and src/parser.zig; run `python3 gen.py` after the language
; changes (tests/toolsync.py fails when they are stale).

(comment) @comment

; ---- keywords
[
  "var" "const" "pub" "class" "extends" "enum" "test" "subshell" "defer"
] @keyword

"fn" @keyword.function

"return" @keyword.return
"yield" @keyword.return

[ "if" "else" "switch" ] @keyword.conditional

[ "while" "for" "break" "continue" ] @keyword.repeat

[ "try" "catch" "finally" ] @keyword.exception

[ "import" "as" ] @keyword.import

[ "in" "orelse" ] @keyword.operator

; ---- literals
(boolean) @boolean
(null) @constant.builtin
(number) @number
(string) @string
(string_content) @string
(string_content_single) @string
(string_content_triple) @string
(escape_sequence) @string.escape
(format) @string.special

; ---- names
(identifier) @variable
(parameter (identifier) @variable.parameter)
(rest_parameter (identifier) @variable.parameter)
(catch_clause (identifier) @variable.parameter)
(arrow_function (identifier) @variable.parameter)
(variable_expansion (identifier) @variable)
(line_splice (identifier) @variable)
(member_expression property: (property) @property)
(lvalue (identifier) @variable)
(map_entry key: (identifier) @property)

(function_declaration name: (identifier) @function)
(call_expression function: (identifier) @function.call)
(call_expression function: (member_expression property: (property) @function.method.call))
(type_identifier (identifier) @type)
(enum_member (identifier) @constant)
(loop_label (identifier) @label)
(break_statement (identifier) @label)
(continue_statement (identifier) @label)
(import_statement (identifier) @module)

(status_expression ["status" "capture"] @function.builtin)
(stage_name) @function.builtin

; ---- commands (command mode)
(command_name (identifier) @function.call)
(command_name (bare_text) @function.call)
(assign_name) @variable
(bare_text) @string.special.path

; ---- the standard library
; BEGIN functions
(call_expression function: (identifier) @function.builtin
  (#any-of? @function.builtin
    "CommandError" "Error" "FileError" "appendFile" "assert" "bool" "breakpoint" "capture"
    "chars" "chr" "collect" "cwd" "endsWith" "error" "exists" "exit" "float" "fromAscii" "glob"
    "indexOf" "input" "insert" "int" "isAscii" "isDir" "isFile" "isInstance" "isLink" "isUtf8"
    "join" "keys" "kill" "len" "lower" "map" "nonAscii" "ord" "pipeStatus" "pop" "print"
    "printErr" "push" "readFile" "readLines" "readStdin" "regex" "remove" "repeat" "replace"
    "retry" "shellQuote" "sleep" "slice" "split" "startsWith" "str" "timeout" "toAscii" "trap"
    "trim" "type" "upper" "values" "waitFor" "width" "writeFile"))
; END functions

; BEGIN commands
(command_name (identifier) @function.builtin
  (#any-of? @function.builtin
    "bg" "cd" "command" "disown" "echo" "exec" "exit" "fg" "hash" "help" "history" "jobs" "kill"
    "pwd" "set" "source" "status" "ulimit" "umask" "wait" "which"))
; END commands

; BEGIN groups
(member_expression object: (identifier) @module.builtin
  (#any-of? @module.builtin
    "base64" "bytes" "cli" "csv" "envfile" "ffi" "gfx" "hash" "ini" "json" "log" "math" "path"
    "std" "sys" "table" "term" "testing" "time" "toml" "tsv" "ui" "url" "xml" "yaml" "ziggy"
    "zsv"))
; END groups

; ---- operators and punctuation
[
  "+" "-" "*" "/" "%" "&" "|" "^" "~" "!" "<<" ">>" "<" "<=" ">" ">=" "==" "!="
  "=~" "!~" "&&" "||" "?" "=>" "|>" ".." "..." "@" "$" "&>" "2>" "2>>" "2>&1" "<<<"
  (assignment_operator)
] @operator

[ "(" ")" "[" "]" "{" "}" "${" "$(" "@(" ] @punctuation.bracket
[ "," ";" ":" "." ] @punctuation.delimiter
