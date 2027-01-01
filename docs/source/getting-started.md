# Getting started

## help
- kind: command
- usage: help [--text] [--no-color | --json | --example] [NAME... | CATEGORY | categories | search WORD...]
- summary: Show documentation for dksh.

help shows the manual built into dksh.

  help               every entry, by category
  help NAME          one entry, such as help cd or help math.round
  help GROUP         the members of a group, such as help path
  help categories    the categories
  help CATEGORY      one category: help files-and-paths
  help search WORD...   entries, error codes and how-tos holding every word
  help E0004         what an error code means
  help myFunction    the comment written above a function of yours

On a capable terminal, `help` and `help NAME` open a full screen; --text, pipes and scripts give plain text. --json prints every entry for other programs. --example NAME prints only the example code of that entry, plain, to copy or redirect into a file. In the full screen the mouse is used by the screen, so hold Shift while you drag to select text. Programs that are not part of dksh have their own manuals: man NAME.

Keys in the full screen: arrows choose, Enter reads, / searches, q or Esc quits.

More: man dksh(1).

In a script, a name with no entry stops the script with status 1.

### Example
```dksh
help cd
```

### Example: find an entry when you do not know its name
```dksh
help search input
```

## complete
- kind: group
- usage: complete.NAME(...)
- summary: Candidates for your own Tab completion functions.

Completion is what happens when you press Tab at the prompt: the shell offers ways to finish the word. You can write your own for a command with a function named complete_ plus the command name, usually in ~/.config/dksh/dkshrc.dksh.

It gets words (the words already typed, the command first) and word (the unfinished one). It returns a list of suggestions (those starting with word are offered), or null for file names.

    fn complete_deploy(words, word) {
        return ["staging", "production"]
    }

The complete group helps with this: complete.kind lists things such as user names or signals.

### Example
```dksh
fn complete_deploy(words, word) {
    return ["staging", "production"]
}

print("${complete_deploy(["deploy"], "")}\n")
```
```output
["staging", "production"]
```

### Example: offer things the shell already knows
```dksh
var signals = complete.kind("signal", "HU")
print("${signals}\n")
```
```output
["HUP"]
```

## complete.kind
- kind: function
- usage: complete.kind(kind, word = "")
- summary: What a kind of argument stands for that starts with word.

Lists things that start with what has been typed. Use it in your own Tab completion function (help complete).

### Arguments
    kind   what to list, see below
    word   what has been typed so far (default "": everything); for file and dir it may include folders, such as "photos/ca"

### Returns
    A list of text: each thing of that kind that starts with word, ready to offer as a completion.
    [] (an empty list) when nothing matches, and for "none".

The kinds:
    file, dir          files and folders, or folders (ending in /)
    user, group, host  accounts, groups, computer names
    signal, job, pid   signals, the shell's jobs, process numbers
    env                environment variable names
    device, mountpoint, filesystem, unit, branch, iface
    none               nothing

An unknown kind is an error.

### Example
```dksh
file.write("report.txt", "")
file.write("readme.md", "")
print("${complete.kind("file", "re")}\n")
```
```output
["readme.md", "report.txt"]
```

## commands
- kind: topic
- summary: Running programs.

A command is a line that starts with a name, like echo hello. The words after it are its arguments. The name may be your function, a builtin or a program found in PATH.

A variable holding "my file" stays one argument. $(cmd) gives output as text, @(cmd) as a list of lines, @name makes each item an argument.

Every command ends with an exit status, 0 meaning success. A failure stops the script, unless you test it: in if or while, before && or ||, after !, or in status() or capture().

More: man dksh-language.

### Example
```dksh
var file = "my notes"
echo $file
```
```output
my notes
```

### Example: use what a command prints
```dksh
var count = $(printf 'one\ntwo\n' | grep -c o)
print("${count} lines have an o\n")
```
```output
2 lines have an o
```

## modes
- kind: topic
- summary: Command mode, expression mode and | || |> & >.
- aliases: mode, |, ||, &&, &, >

dksh reads a line in one of two ways. In command mode you type commands, as in any shell. In expression mode you write code with values: numbers, text in quotes, comparisons.

Expression mode is inside ( ) of if, while, for and calls, after = and return, and inside ${ }, [ ] and { }. Everything else is a command.

A command test goes without parentheses, values go inside them:
    if grep -q x notes.txt {
        print("found it\n")
    }
To use a command inside code: $(cmd) is its output, @(cmd) its lines, status(cmd) its exit status (0 is success).

The same symbols differ:
  In a command:      | pipes, || and && run on failure or success, & background, > >> < redirect to or from files
  In an expression:  | & bits, || && true/false, > < compare, >> shifts
  In both:           |> gives the left side to a stage or function

Mistakes to know:
  `if n > 3 {`       writes to a file named 3; use (n > 3)
  `a || "x"`         for a default is `a orelse "x"`

More: man dksh-language.

### Example
```dksh
var n = 5
if (n > 3) {
    print("n is big\n")
}
```
```output
n is big
```

## variables
- kind: topic
- summary: var and const.
- aliases: var, const

A variable is a name that holds a value. You create one with var or const, and both need a value straight away.

    var    can be changed later
    const  cannot

After that, write the name to use the value, $name in a command and name or "${name}" in code. A name you never declared is an error, not empty text.

A variable made inside { } is gone after the closing brace. var [a, b] = list gives one name to each item of a list; the number of names and items must match, and _ skips an item.

const fixes the name, not what is inside: const l = [1] still allows list.push(l, 2). A second var of the same name in one scope is an error (E0005).

### Example
```dksh
var name = "Ann"
name = "Bob"
print("hello ${name}\n")
```
```output
hello Bob
```

### Example: a value that must not change
```dksh
const days = 7
print("a week has ${days} days\n")
```
```output
a week has 7 days
```

## env
- kind: topic
- summary: Environment variables.

Environment variables are settings handed to every program the shell starts, such as HOME (your home folder) and PATH (where programs are found).

They are in env: env.HOME or env["HOME"]. env.NAME = "text" sets one; null removes it. Your var variables are not handed on. A missing name is null, so env.EDITOR orelse "vi" gives a default.

For one command only: NAME=value cmd. See help environment.
More: man dksh-language.

Only text can be stored: env.N = 5 is an error; write env.N = str(5).

### Example
```dksh
env.GREETING = "hi"
sh -c 'echo $GREETING'
```
```output
hi
```

### Example: set it for one command only
```dksh
NAME=Ann sh -c 'echo hello $NAME'
```
```output
hello Ann
```

## environment
- kind: topic
- summary: The environment variables dksh reads and sets.

Environment variables are named settings that programs read. These are the ones the shell itself looks at, besides the ones of your own programs. You do not need to set any of them to use dksh.

Set one with `env.NAME = "value"` (see help env), or put that line in profile.dksh to have it every time. Left of each line below is the name, right of it what it does.

{{environment}}
The shell sets PWD and OLDPWD when cd changes the directory. EDITOR and LESS are set by the startup files that come with dksh, and only when they are not set already. See man dksh-config for the startup files.

### Example
```dksh
env.DKSH_TERM_LEVEL = "text"
print("${env.DKSH_TERM_LEVEL}\n")
```
```output
text
```

### Example: read a setting, with a fallback
```dksh
var editor = env.EDITOR orelse "vi"
print("editing with ${editor}\n")
```
```output
editing with vi
```

## args
- kind: topic
- summary: Script arguments.

Words typed after a script's name, as in `dksh greet.dksh Ann Bob`, are its arguments. args is the list of them as text.

args[0] is the first, len(args) how many there are. Asking for one that is not there is an error, so check first. @args hands them all on to a command.

Everything after the script's name is an argument, even a word that looks like an option: `dksh a.dksh -x --help -- foo` gives args as ["-x", "--help", "--", "foo"]. dksh's own options go before the script's name.

For options such as --times 3, use cli.parse (help cli.parse).

### Example
```dksh
print("${len(args)} arguments\n")
```
```output
0 arguments
```

### Example: run a script with two words after its name
```dksh
file.write("greet.dksh", """
for (name in args) {
    print("hello \${name}\\n")
}
""")
var dksh = sys.exe()
$dksh greet.dksh Ann Bob
```
```output
hello Ann
hello Bob
```

### Example: give a default when nothing was typed
```dksh
var name = "world"
if (len(args) > 0) {
    name = args[0]
}
print("hello ${name}\n")
```
```output
hello world
```

## coming
- kind: topic
- summary: Coming from bash, zsh, fish or nushell: where to start.
- aliases: migrating, switching

dksh reads more like a programming language than like sh, so a few rules differ:

  1. Declare variables: var x = 5 or const x = 5. An undeclared name is an error, not an empty string.
  2. A line starting with a name is a command; after = or inside parentheses it is a value (help modes).
  3. | passes text between programs. |> passes values (records, lists) to stages such as where and sortBy.
  4. A failed command stops a script. Handle it with ||, if, status(cmd) or try.
  5. A variable is never split on spaces or expanded by patterns such as *.txt: echo $x passes one word.

Then read the page of your shell:
  help bash      bash idioms and their dksh form
  help zsh       what differs for zsh users
  help fish      set, function, string and the rest
  help nushell   pipelines of records; also PowerShell (help pwsh)

At the prompt, ls, df and du print tables. command ls or a pipe gives text; dksh config set tables off turns them off.

### Example
```dksh
var x = 5
print("${x}\n")
```
```output
5
```

### Example: handle a command that fails
```dksh
if ! test -f settings.txt {
    print("no settings yet\n")
}
```
```output
no settings yet
```

## bash
- kind: topic
- summary: Coming from bash: each habit and its dksh form.

Left is bash, right is dksh.
  x=5  /  readonly x=5      var x = 5  /  const x = 5
  export X=1  /  unset X    env.X = "1"  /  env.X = null
  ${X:-default}             env.X orelse "default"
  $((a + b))                var s = a + b
  ${#arr[@]}  /  "${arr[@]}"  len(arr)  /  @arr
  arr+=(x)                  list.push(arr, x)
  [ -f x ]                  isFile("x")
  [[ $s =~ ^a ]]            s =~ '^a'
  x=$(cmd)                  var x = $(cmd)
  mapfile -t a < <(cmd)     var a = @(cmd)
  $?                        status, or status(cmd)
  read -p "Name? " n        var n = input("Name? ")
  echo -n text              print("text")
  echo foo >&2              printErr("foo")
  for f in *.txt            for (f in glob("*.txt")) { }
  f() { echo $1; }          fn f(a) { print(a) }
  ( cd /tmp; ls )           subshell { }
  alias ll='ls -l'          fn ll(...rest) { ls -l @rest }
There is no sh syntax, here-document, eval, alias or a{1,2}. Many more habits (shift, getopts, ${x%.txt}, until, pushd, "$HOME" in quotes, set -o pipefail) are in COMING FROM BASH in `man dksh`. A #! line still runs other scripts.

At the prompt ls, df and others print a table: type command ls for their own text, or dksh config set tables off.
More: man dksh-scripting.

### Example
```dksh
var files = ["a.txt", "b.log"]
for (f in files) {
    if (text.endsWith(f, ".txt")) {
        print("${f}\n")
    }
}
```
```output
a.txt
```

## zsh
- kind: topic
- summary: Coming from zsh: what differs from bash.

zsh on the left, dksh on the right (see also help bash):
  a[1] is first                 a[0] is first
  setopt                        no options
  print -r -- text              print("text\n")
  typeset x=5, local x=5        var x = 5
  typeset -A m; m[k]=v          var m = {k: v}
  ${(f)$(cmd)}                  @(cmd)
  ${(s:,:)s}                    text.split(s, ",")
  $path (an array)              text.split(env.PATH, ":")
  *(.) glob qualifiers          glob("*") with isFile(f)
  **/*.zig                      @(find . -name '*.zig')
  PROMPT, RPROMPT               fn prompt() in dkshrc.dksh
  compinit, highlighting        built in

Variables are never word-split.

Commands such as ls print tables at the prompt. For plain text: command ls. To turn tables off: dksh config set tables off.
More: man dksh-config.

### Example
```dksh
var fruit = ["apple", "pear"]
print("${fruit[0]}\n")
```
```output
apple
```

## fish
- kind: topic
- summary: Coming from fish: set, function and string, in dksh.

Like fish, dksh never splits a variable on spaces. fish on the left, dksh on the right:
  set x 5                  var x = 5
  set -x X 1               env.X = "1"
  set x (cmd)              var x = $(cmd)
  $argv, $status           args, status
  cmd1; and cmd2           cmd1 && cmd2
  cmd1; or cmd2            cmd1 || cmd2
  string upper $s          text.upper(s)
  math 1 + 2               1 + 2, in an expression

Blocks use braces, not end. An alias or abbr is a function (help fn).

At the prompt, ls, df and others print a table; `command ls` gives the program's own text, and dksh config set tables off turns tables off.

More: man dksh.

### Example
```dksh
fn greet(name) {
    print("hello ${name}\n")
}

greet("fish")
```
```output
hello fish
```

## nushell
- kind: topic
- summary: Coming from nushell or PowerShell: records and pipelines.
- aliases: nu, pwsh, powershell

Like nushell and PowerShell, dksh passes records (items with named parts) between stages. But a plain | is still bytes: values flow only after |>. A program gives records when it has a description file (help descriptions).

Left nushell or PowerShell, right dksh:
  ls | where size > 1mb                 ls |> where(.size > 1000000)
  get name                              get(.name)
  sort-by size | reverse                sortBy(.size) |> reverse
  length                                count
  each {|r| $r.name }                   map(r => r.name), or each
  group-by kind                         groupBy(.kind)
  open f.json                           json.load("f.json")
  let x = 5, let mut x = 5              const x = 5, var x = 5
  $env.HOME, $env:HOME                  env.HOME
  $"hello ($name)"                      "hello ${name}"
  Where-Object, Select-Object           where, select

if and fn take blocks on lines of their own. .field means a field of the current item. Strings have no methods: text.upper(s).

To get a program's own text at the prompt, not a table: command ls, or ls | cat (help tables).

More: man dksh-scripting.

### Example
```dksh
var rows = [{name: "apple", size: 3}, {name: "pear", size: 9}]
$rows |> where(.size > 5) |> select(.name)
```
```output
{"name":"pear"}
```

## config
- kind: topic
- summary: Settings: dksh config and its menu.

The interactive shell has a few settings of its own:

    dksh config list               settings, values and their source
    dksh config get NAME           one value
    dksh config set NAME VALUE     change one
    dksh config reset NAME         back to the default
    dksh config check [--fix]      check the start files; --fix renames what moved (keeping .bak), removes world-write permission
    dksh config tui                a menu (needs a terminal)

Settings:
    prompt          full (user@host and folder) or dir
    color           on or off
    tables          on or off: ls, df and the like as tables
    editor          the editor programs open
    error-style     short or full
    complete-help   on or off: may Tab run --help to learn options

They are in ~/.config/dksh/config.toml; a change shows in new shells. What dkshrc.dksh sets wins.

More: man dksh-config.

### Example
```dksh
env.XDG_CONFIG_HOME = cwd()
var dksh = sys.exe()
$dksh config set tables off
$dksh config get tables
```
```output
off
```
