# NAME

dksh - a Unix shell with a C-style scripting language

# SYNOPSIS

    dksh [options] [script [args...]]
    dksh [options] -c source [args...]
    dksh fmt [--indent=N] [--check | --diff] file...
    dksh fmt -

# DESCRIPTION

dksh is two things. It is a *shell*, the program that reads the commands you type and runs them: it has pipelines, redirection, job control, tab completion, history and a programmable prompt. It is also a *scripting language*, for keeping commands and logic in a file. That language reads like C instead of `sh` (the older shell language that bash follows): declared variables, real types, braces, functions, classes, regular expressions, and errors that stop the script instead of being ignored.

It is one static binary (a single file) with no runtime dependencies: it needs nothing else installed. It does not run sh or bash syntax. A script whose first line names another interpreter (for example `#!/usr/bin/bash`) is handed to that interpreter.

This page is the short reference. The language is in **dksh-language**(7), a
guide with common tasks is in **dksh-scripting**(7), startup files and the
prompt are in **dksh-config**(5). The full guides are `docs/language.md`,
`docs/advanced-scripting.md` and `docs/shell.md` in the source. Inside the
shell, `help NAME` explains one thing, `help categories` lists the groups of
the topic list (`help CATEGORY` shows one) and `help search WORD` finds it.

# FIRST STEPS

A *shell* is the program that reads what you type and runs it. A *script* is a file of the same kind of lines, so that you can run them again. You never need to have written one before.

Start dksh by typing `dksh`. It shows a *prompt* and waits. Type commands and press Enter after each:

    ls -l                    # list the files here
    cd /tmp                  # go to the folder /tmp
    grep hello notes.txt     # show the lines of a file that hold hello

A *variable* is a name that holds a value. Make one with `var`. To put its value into a piece of text, write `${name}`. `\n` means "start a new line":

    var name = "world"
    print("hello ${name}\n")

That prints `hello world`.

To make a script, put those two lines in a file called `hello.dksh` and run it:

    dksh hello.dksh

Words you type after the file name are the script's *arguments*. Inside the script they are the list `args`, so `dksh hello.dksh a b` gives `args` the value `["a", "b"]`.

Check a script for mistakes without running it. No output means none were found:

    dksh -n hello.dksh

When something is unclear, type `help` (a full-screen guide), `help NAME` for one thing, or `help search WORD`. Code written for bash, the shell most Linux systems use, will not run unchanged; the BUGS section lists what dksh leaves out on purpose.

# OPTIONS

An *option* is a word that starts with a dash and changes how dksh behaves. Options come before the script name; everything after the name goes to the script, in the `args` list. Short options may be combined: `-nx` is `-n` and `-x`. A leading `+` turns an option off, as in `+e`.

The ones used most are `-c` (run one line), `-n` (check a script) and `-x` (show what runs).

-c source
: Run the text `source` as a program, without making a file:

      dksh -c 'print("${1 + 2}\n")'     # prints 3

  `source` is the first word after `-c` that is not an option (`-c -- cmd`, `-c -e cmd`). Words after it become `args`. When the text is only one program with its arguments, dksh turns into that program (as `bash -c` does) instead of waiting for it.

-s
: Read the program from *standard input* (what is typed or piped in), all of it before it runs. Words after `-s` become `args`.

--profile-d-group-write
: With `-l`, let the login profile load `profile.d` files that any group of users can write (see **dksh-config**(5)).

-l
: Act as a *login shell*, the kind you get when you log in: read the login profile (a settings file) first. This is implied when the name dksh was started under (argv[0]) starts with a dash.

-i
: Be *interactive* (show a prompt, take typed commands) even if standard input is not a terminal.

-n
: Check, do not run. dksh reads the script and looks up its names ("parse and resolve"), then reports errors and warnings. Nothing runs, also when the script comes from standard input.

  You can name several files. The status is the worst of them (127 when a file cannot be read), so one call checks a whole folder:

      dksh -n examples/*.dksh

-x
: Trace: before each command runs, print it to *standard error* (the stream for messages) as `+ file:line function: cmd`, with variables already filled in:

      $ dksh -x -c 'echo hi'
      + -c:1: echo hi
      hi

--trace=format
: Trace in another form than `-x`. `format` is one of:

  - `text`: the same as `-x`.
  - `calls`: `-x`, plus a line when a function is called (`> file:line name(args)`) and when it returns (`< name returned value (time)`).
  - `json`: one JSON object a line, for programs to read: each command when it has finished (`file`, `line`, `function`, `command` with variables filled in, `env`, `kind`, `time`, `duration`, `status`), and each call and return of a function with its arguments and value.

  The trace goes to standard error, or to the file that the variable `DKSH_TRACE_FILE` names.

--coverage[=file]
: Run the script, then report which lines ran, in the script and in the files it imports: a summary on standard error, or JSON in `file`. A line counts if a statement starts on it. With `--test`, the tests are run, so the lines that did not run are what the tests leave untested.

--profile[=file]
: Run the script, then report where the time went: for each function, the number of calls, the total time and its own time (without the functions it called), and the same for each program it ran. A table on standard error, or JSON in `file`.

-e, +e
: `-e`: a command that fails stops the script (this is the default). `+e`: go on.

--dump-ast
: Instead of running, print how dksh read the script (the *syntax tree*) as nested parentheses (S-expressions) with line:column.

--tree
: Like `--dump-ast`, but drawn as a tree of ASCII characters.

--flowchart[=format]
: Instead of running, draw the order things can happen in: one chart for the top level and one for each function, method and test block. `format` is:

  - `ascii` (the default): drawn with text characters.
  - `svg`: one picture, on standard output. It also draws a line from every call to the start of the function it calls.
  - `edges`: the same graph as text, for programs.

  In the `ascii` drawing, `[ ]` is a step, `< >` a choice, `( )` a start or end, and `{ }` a boundary such as `try`. A `|` leads on to the next box. A line on the right is a jump to the `v<` where it arrives, and `^` marks one that goes back up.

--function=name
: With `--flowchart`, draw only that function or `Class.method`.

--ratio=W:H
: With `--flowchart=svg`, arrange the functions in columns so that the picture has this shape: `16:9`, `4:3`, `1:1`, a decimal such as `1.6:1`, `slide` (16:9) or `paper` (A4 across). Without it the functions are in one column.

--columns=N
: With `--flowchart=svg`, put the functions in at most N columns instead.

--calls=on|off|numbers
: With `--flowchart=svg` or `edges`, show which function calls which. `on` (the default) draws a line from each call to the start of the function called; `off` draws none; `numbers` numbers the lines in the order a run first meets them.

--lsp
: Help a text editor while you write. dksh then speaks the Language Server Protocol, the common language editors use for this. You do not run it yourself: you tell your editor to start `dksh --lsp` (setup files are in `editors/` in the source). Nothing in your file is run; the files it imports are only read.

  The editor can then show errors and warnings as you type (those of `-n`, up to 20 syntax errors, and checks of imports and of the number of arguments of calls), help on hover, go to a definition, references and highlights, a list of symbols, completion, help on the arguments of functions and methods, formatting and quick fixes.

  The quick fixes rewrite names dksh does not have: `$?` to `status`, `filter` to `where`, `contains` to the operator `in`, and `substr` to a slice (`s[1..3]`). Formatting is that of `dksh fmt`.

  If the server does not start, check that `dksh` is on the editor's `PATH` (the folders it searches for programs), which can differ from your shell's. The editor's language server log shows the reason. `dksh --lsp` run by hand waits silently for input; Ctrl-D ends it.

  For editor authors: JSON-RPC with `Content-Length` framing on standard input and output; no other option or file is allowed. A file with a syntax error is repaired in memory so the features keep working. An unclosed bracket is reported where it opens. At most 1024 documents of at most 4 MiB each are followed; beyond that the user gets a warning, once on screen and in the document's diagnostics. A request before `initialize` gets error -32002; a second `initialize` or a request after `shutdown` gets -32600. Exit status 0 after `shutdown` and `exit`, 1 when the input ends or `exit` comes without `shutdown`. See the Editors section of the guide (`docs/shell.md`).

--test
: Run the script's `test` blocks (see the guide). The status is 1 if any failed. A test that calls `testing.skip` is reported as skipped, which is not a failure.

--filter=text
: With `--test`, run only the tests whose name holds *text*.

--times
: With `--test`, add the time each test took to its line.

--memory
: With `--test`, add the change in live memory of each test to its line.

--gc-stress=n
: With `--test`, free unused memory ("collect garbage") every *n* allocations while the tests run. This finds faults in dksh itself.

--debug
: Run the script, or the `-c` text, under the *debugger*, which stops it so that you can look at its variables and run it line by line:

      dksh --debug script.dksh

--ex command
: With `--debug` or `--postmortem`, a debugger command to run. Repeat the option for more:

      dksh --debug --ex c --ex bt script.dksh

  No terminal is needed: the debugger talks on standard error. The commands are used one at a time over all the stops. When they run out while the script is stopped, the script ends as the command `q` ends it (status 1).

--json
: With `--debug` or `--postmortem`, the debugger writes one JSON object on each line, for programs to read. Each has an `event`: `start`, `stop`, `frame`, `backtrace`, `locals`, `value`, `breakpoint`, `watchpoint`, `breakpoints`, `trace`, `output`, `note`, `prompt` or `exit`.

  With `--test`, the results are one JSON document: `{tests: [{name, status, seconds, error?, reason?}], passed, failed, skipped}`. The tests' own output then goes to standard error.

--dap
: Let an editor run the debugger, with the Debug Adapter Protocol on standard input and output. You do not run it yourself: the editor starts it, and you set breakpoints by clicking in the editor. It takes no script: the editor's launch request names it, with its arguments, directory and environment. Setup is in `editors/README.md`, and the details are in the debugger section of `docs/shell.md`.

  - The script runs in its own folder unless the request gives `cwd`. `args` must be a list and `stopOnEntry` true or false, or the launch is refused.
  - The script's standard input is empty (`input()` gives null, `$(cat)` an empty string), so use the editor's Run command for a script that reads input. Its output reaches the editor as output events.
  - `disconnect`, `terminate`, the editor closing standard input, and the signals SIGTERM, SIGINT or SIGHUP end the script's programs (SIGTERM, then SIGKILL), even while it waits in `sleep` or a program. `pause` there is answered and takes effect at the next statement.
  - Hit-count breakpoints are not supported. A breakpoint may be shown as verified before its file is loaded; a later `breakpoint` event corrects it.
  - A `$( )`, a pipeline step, a `subshell` or a `&` job that reaches a breakpoint or a step gets a debug session of its own when the editor can start sessions (`supportsStartDebuggingRequest`). The launch setting `"followChildren": false` turns that off, and the child then runs on without stopping.
  - It starts a script; it cannot attach to one that is already running.

--dump-on-error=file
: When an error that nothing catches ends the script, write the error, the calls with their variables, and the source files to `file` as JSON. This is a *crash dump*, to look at later.

--postmortem file
: Look at a crash dump with the debugger's commands (`bt`, `frame`, `up`, `down`, `p`, `info locals`, `list`). Nothing runs:

      dksh --dump-on-error=crash.json deploy.dksh
      dksh --postmortem crash.json

  `--ex` and `--json` work as with `--debug`. `step`, `next`, `finish`, `shell` and changing a variable are refused, a function held in a variable comes back as its text, and `c` or `q` leaves. The dump holds the values of variables, so it may hold secrets.

--explain code [--no-color]
: Explain an error code such as E0001: the cause, an example that fails and the fixed one:

      dksh --explain E0001

  The code in it is colored like the prompt when the output is a terminal. `--no-color`, a non-empty `NO_COLOR`, `TERM=dumb` and a pipe turn that off.

--welcome
: Print the welcome a new user gets: where to start reading (`help`, `help coming`, `man dksh`, `dksh config tui`), then how `|>` and `|` work together and how to turn a program's records off and on.

-v, --version
: Print the version.

-h, --help
: Print usage.

--
: End of options.

# COMING FROM BASH

dksh reads like C, not like sh: variables are declared, blocks use braces, and a variable never splits into words. Typing a bash habit at the prompt gets an error that names the dksh way. Left is bash, right is dksh; the same tables are in `docs/shell.md` and, for one habit at a time, `help bash` in the shell.

`x=5`
: var x = 5

`readonly x=5`
: const x = 5

`echo "$x"`
: echo $x (never splits, so no quotes are needed) or print(x)

`export X=1`
: env.X = "1"

`unset X`
: env.X = null

`LANG=C sort f`
: LANG=C sort f

`case $x in ... esac`
: switch (x) { ... }

`${PIPESTATUS[@]}`
: debug.pipeStatus()

`${X:-default}`
: env.X orelse "default" (only when unset, not when empty)

`$((a + b))`
: a + b in expression mode: var s = a + b

`${#arr[@]}`
: len(arr)

`"${arr[@]}"`
: @arr

`arr+=(x)`
: list.push(arr, x)

`for f in *.txt; do ...; done`
: for (f in glob("*.txt")) { ... } or for (f in @(ls *.txt)) { ... }

`if [ -f x ]; then ...; fi`
: if (isFile("x")) { ... }

`if [ "$a" = "b" ]`
: if (a == "b")

`[[ $s =~ ^a ]]`
: if (s =~ '^a') { ... }

`[[ $s == *abc* ]] (does s contain abc)`
: if ("abc" in s) { ... } (text.contains(s, "abc") is the same test)

`x=$(cmd)`
: var x = $(cmd)

`mapfile -t a < <(cmd)`
: var a = @(cmd)

`cmd; echo $?`
: cmd then status (a number), or var rc = status(cmd)

`set -e, set +e, set -x, set -h`
: the same; -e is the default for scripts; -h remembers where programs were found. Other set options do not exist

`cmd || true`
: cmd || true (a failed command is handled by ||, if, !, status(cmd))

`read -p "Name? " n`
: var n = input("Name? ")

`printf '%.2f\n' $x`
: print("${x:.2f}")

`echo -n text`
: print("text") (it adds no newline)

`source ~/.bashrc`
: source ~/.config/dksh/dkshrc.dksh; it reloads, and bash files cannot be read

`if ! cmd; then`
: if ! cmd { ... }

`f() { echo $1; }`
: fn f(a) { print(a) }

`trap 'rm $f' EXIT`
: trap("EXIT", fn(s) { rm -f $f })

`(cd /tmp; ls)`
: subshell { cd /tmp; ls }

`alias ll='ls -l'`
: fn ll(...rest) { ls -l @rest }

`cat <<EOF ... EOF`
: cat <<< "..." with a multi-line string (a here-document is an error, E0107)

`a{1,2}.txt`
: not supported; build the list: ["a1.txt", "a2.txt"]

`eval "$s"`
: not supported

`source f`
: source f (runs in the global scope)

`$RANDOM, $$, $?`
: math.random(n), sys.pid(), status or status(cmd)

`"$HOME", "$USER" in double quotes`
: "${env.HOME}". A bare $HOME word still works, as in cd $HOME; inside quotes only your own variables are read with $name

`$1, $@, $#`
: args[0], @args (as arguments to a command), len(args). args is a constant list

`shift`
: var rest = args[1..]

`getopts`
: cli.parse(options), which also makes --help

`while read line; do ...; done < f`
: for (line in file.lines("f")) { ... }

`for i in {1..3}`
: for (i in 1..4) { ... } (the end is not included)

`for ((i=0; i<3; i++))`
: for (var i = 0; i < 3; i++) { ... }

`until cmd; do ... done`
: while (!cond) { ... }; for a command, while (status(cmd) != 0) { ... }

`((x = x + 1)), let x+=1, x=$((x+1))`
: x += 1 (declare it first with var)

`declare -A m, declare -a a, local v`
: var m = {}, var a = [], var v = 0; a var in a function is local

`${x%.txt}, ${x#pre}`
: text.trimSuffix(x, ".txt"), text.trimPrefix(x, "pre") (the text itself, not a pattern)

`${x//a/b}, ${x^^}`
: text.replace(x, "a", "b"), text.upper(x)

`${#x}`
: len(x) (characters; bytes.len(x) for bytes)

`${!name} (the variable named by another)`
: env[name] for an environment variable

`7 / 2, $((7 % 2))`
: 7 / 2 is 3 (whole numbers divide to a whole number), 7 % 2 is 1; 7.0 / 2 is 3.5

`$((2 ** 3))`
: math.pow(2, 3); there is no **

`IFS=, read a b <<< "1,2"`
: var [a, b] = text.split("1,2", ",")

`read -a arr`
: var arr = text.split(line, " ")

`$'a\tb'`
: "a\tb" (a double-quoted string reads \n, \t and \u{...})

`cmd1 |& cmd2`
: cmd1 2>&1 | cmd2

`cmd &> file`
: cmd > file 2>&1 (&> also works)

`exec 3< f, >&3`
: not supported: only <, >, 2> and 2>&1 redirect

`cmd > >(other), diff <(a) <(b)`
: no process substitution: use a pipe, or var x = $(a) and give it to the other command in a here-string

`time cmd`
: time.measure(fn() { cmd }): the seconds it took

`type ls, command -v ls`
: which ls, or sys.which("ls") for the path in a script

`$SECONDS, $LINENO, $BASHPID, $PPID, $HOSTNAME, $UID`
: time.measure, none, sys.pid(), sys.ppid(), sys.hostName(), sys.uid()

`set -o pipefail`
: the default: a pipeline fails when any stage fails (debug.pipeStatus() has each)

`set -u`
: the default: an undeclared variable is an error

`set -o noclobber, shopt`
: none: dksh has one behavior

`shopt -s globstar, **/*.c`
: file.walk(".", {type: "file"})

`. file`
: source file

` cmd `
: $(cmd)

`~+`
: cwd() or pwd

`!!, !$, fc`
: Up, Alt-. (the last word of the line before), Ctrl-R; history lists them. !! stays text

`pushd, popd, dirs`
: none: cd - goes back one. A script keeps a list, or uses subshell { cd dir; ... }

`select x in a b`
: ui.menu(items)

`complete, compgen, bind`
: completion is built in; bind is term.bind(key, as) (Changing a key)

`coproc`
: none

`wait -n, disown, nohup, umask, ulimit, hash`
: the same

Not supported, and not planned: sh and bash syntax of any kind, here-documents, eval, aliases, brace expansion, process substitution, and descriptors other than 0, 1 and 2.

# SETTINGS

```
dksh config list [--json] | get NAME | set NAME VALUE | reset NAME | check [--fix] | tui
```

These are the settings most people change. The menu is the easiest way:

```
dksh config tui                  # a menu; needs a terminal
dksh config list                 # each value, and where it is from
dksh config set tables off       # change one
dksh config reset tables         # back to the default
```

The settings are `prompt` (full, dir), `color`, `tables`, `editor`, `error-style` (short, full) and `complete-help`. They are kept in `$XDG_CONFIG_HOME/dksh/config.toml`, which a new interactive shell reads before the user's dkshrc.dksh, so what is set there wins. Setting a value that is already in effect writes nothing, and a file that is not valid TOML is left as it is.

`check` reads the files a new shell loads (the system's and the user's profile.dksh, config.toml, the system's and the user's dkshrc.dksh, and the files in the profile.d and dkshrc.d folders beside them) and runs none of them. It reports files that do not parse, errors and warnings as `dksh -n` gives them, a setting that is not allowed, and a file that others can change. It exits 1 when a file has an error. `--fix` renames functions that moved into groups, keeps the old file as NAME.bak, and takes the write permission from everybody; nothing else is changed.

# FORMATTING SCRIPTS

*Formatting* a script means tidying its layout so that it is easy to read:

    dksh fmt deploy.dksh

The file is rewritten with:

- one tab for each level of `{ }`;
- the opening brace on the line of what opens it;
- one space around operators such as `==` and `+`;
- no spaces at the ends of lines;
- at most one blank line in a row.

It changes layout only. Commands (their words, pipes, redirections, quoting and spacing), strings and comments are left as written, and so are your line breaks.

fmt file...
: Rewrite each file in place. Prints nothing.

fmt -
: Read standard input and write the result to standard output.

--indent=N
: With `fmt`, indent with N spaces per level (1 to 8) instead of one tab. Without it `fmt` reads the file's `.editorconfig` (`indent_style`, `indent_size`, `tab_width`), the file that also tells editors how to indent.

--check
: With `fmt`, change nothing. Print the name of each file that would change, and exit 1 if there is one.

--diff
: With `fmt`, change nothing. Print what would change, old lines marked `-` and new ones `+` (a unified diff).

Status 2 is a syntax error (reported as `-n` reports it; the file is not changed) or a file that cannot be read or written. Status 3 means the result would not have the same meaning, which is a bug in `dksh fmt`; the file is not changed. A script that is itself named `fmt` is run as `dksh ./fmt`. The style is described in `docs/style.md`; **dksh --lsp** also formats a document.

# SHEBANG

You can run a script like a program. Its first line, often called the `shebang`, says which program reads it. The system reads that line and starts dksh; dksh treats the line as a comment. Put this in a file called hello:

```
#!/usr/bin/dksh
print("hello from ${args}\n")
```

Then mark the file as runnable, once, and run it (./ means "in this folder"):

```
chmod +x hello
./hello
```

`#!/usr/bin/env dksh` also works. One group of options may follow on the line (`#!/usr/bin/dksh -x`), because Linux passes everything after the interpreter as a single argument.

If the interpreter on the first line is not dksh, then "dksh file" runs that interpreter on the file with the same arguments instead of trying to parse it. This is how bash, sh and python scripts keep working. With -n, --dump-ast, --tree or --flowchart such a file is refused with status 2 and never run. A missing interpreter gives status 127.

```
$ cat backup.sh
#!/usr/bin/bash
files=(a b c); echo "${#files[@]} files"
$ dksh backup.sh
3 files
```

Executing a script as a command (./backup.sh, or by name from PATH) is the same: dksh asks the kernel to run it, so #!/usr/bin/bash scripts always run under bash.

# BUILTIN COMMANDS

A *builtin* is a command that dksh runs itself, inside the shell, instead of starting a program, because it changes the shell's own state (which folder you are in, for example). The first word of a command is looked up as a function of yours, then a builtin, then a program in `PATH` (the list of folders that hold programs), or at the path given if it contains a slash.

Every builtin takes `--help` (and a lone `-h` where `-h` is not an option): it prints what `help NAME` prints and runs nothing:

    cd --help

An option a builtin does not have gives `NAME: -x: invalid option`, its usage line and a hint, with status 2; the wrong number of words is reported the same way. `--` ends the options of a builtin that takes words. In the forms below, `[ ]` means a part you may leave out, `|` means "or", and `...` means more may follow.

echo [-neE] [word...]
: Print the words with one space between them, then start a new line:

      echo hello world

  - `-n`: do not start a new line.
  - `-e`: read backslash escapes in the words (`\n \t \e \xHH \uHHHH \0NNN`, and `\c` to stop).
  - `-E` (the default): print backslashes as they are.

  Quoting is done before echo sees the words. `--` is printed like any word. `print(...)` is the dksh way to print values.

cd [-L|-P [-e]] [dir]
: Change the folder you are in (the *working directory*):

      cd /tmp       # go to /tmp
      cd            # go to your home folder
      cd -          # go back to the previous folder

  It sets `env.PWD` and `env.OLDPWD`. A missing folder, or a file, is an error that offers a similar name if there is one. `--` ends the options, for a name that starts with a dash (`cd -- -name`, or `cd ./-name`).

  A *symbolic link* is a file that points to another folder. `-L` (the default) keeps the link's name: after `cd link`, `cwd()` and the prompt say `link`, and `cd ..` goes back to where the link is. `-P` follows the link first, so `cd ..` goes to the real parent. With `-e` as well, `cd` fails when the real folder cannot be read. The last of `-L` and `-P` wins.

  `CDPATH` is a list of folders separated by colons. A name that does not start with `/`, `./` or `../` (and is not `.` or `..`) is looked up in each of them; an empty entry is the current folder. `cd` prints the folder when `CDPATH` is what found it.

pwd [-L|-P]
: Print the folder you are in: with links kept (the default, `-L`) or resolved (`-P`). It takes nothing else. In a script, `cwd()` gives the same text as a value.

exit [n]
: Leave the shell, or end the script, with *status* n (a number that says how it went; 0 means success). Without n it is the status of the last command. Background jobs keep running.

set -e, set +e, set -x, set +x, set -h, set +h
: Switch a behavior of the shell on (`-`) or off (`+`):

  - `-e` (the default): stop at a failed command; `+e`: go on.
  - `-x`: print each command to standard error before it runs; `+x`: stop.
  - `-h` (the default): remember where programs were found on `PATH`; `+h`: look every time.

  It holds for the whole shell from that point, including the parts that run as separate processes. `error()` and mistakes in the code still stop a script after `set +e`. `set` does not make variables; use `var x = 5`.

source file
: Run a file inside the current shell (the *global scope*), so that its functions, variables and classes can be used afterwards. `. file` is the same. The check made before a script runs cannot see them, so after a `source`, and in the functions of a script that has one, an undeclared name is reported only when it runs.

jobs [-lp], fg [%n], bg [%n], wait [-n | %n | pid], disown [%n]
: *Job control*. A *job* is a command line you started. End a line with `&` to run it in the background, so you get the prompt back at once. `%n` means job number n.

      sleep 100 &      # start a job
      jobs             # list the jobs
      fg %1            # wait for job 1 in the foreground

  - `jobs`: list the jobs; `-l` adds process ids (the system's numbers for running programs), `-p` prints only those.
  - `fg`, `bg`: resume a job in the foreground or the background.
  - `wait`: wait for every job; its status is 0 however they ended. `wait %n` waits for one and gives its status, so a failed job stops a script unless you write `status(wait %1)`. `wait pid` takes a process id as `jobs -p` prints it (127 when it is no job of this shell), and `%+` names the newest job.
  - `wait -n`: wait for whichever job ends first, and give its status (127 when there is none).
  - `disown`: make the shell forget a job.

  Ctrl-Z pauses (stops) the foreground job. When it ran inside a loop, a function or a list of commands (`f()`, `a; b`), the whole line stops with it and is listed as one job; `fg` goes on where it stopped, `kill %n` ends it as Ctrl-C would (its `defer` blocks, code set to run on the way out, still run), and `bg` refuses it with an error, because the rest of the line would wait for the program. The same holds for a `|>` chain whose source or program is an external command (`sleep 60 |> count`): the programs stop and the statement waits with them as one job. Ctrl-C ends the whole chain (status 130), and no program that was still to start is started. A stage that is only dksh (`seq 1 3 |> each(f)`) has no process to stop, so Ctrl-Z does nothing to it.

  A finished job is reported as `Done`, `Exit n`, or the signal that ended it. In a script or `-c` string, background jobs ignore the INT and QUIT signals. INT and QUIT that were ignored when dksh started stay ignored in the programs it runs; PIPE is always at its default in them. `bg` and `disown` with no job, or a job number that does not exist, are errors.

kill [-s sig | -sig] pid|%n..., kill -l [n]
: Send a *signal* (a short message such as "end now") to processes or jobs. The signal is TERM, a request to end, unless you give another. `%%` is the current job.

      kill %1          # ask job 1 to end
      kill -9 4021     # force process 4021 to end

  `-0` only asks whether the process is there, and `-l` lists the signal names.

exec cmd [arg...]
: Replace the shell with the program `cmd`. When that program ends, there is no shell to come back to.

history [-n] [-c] [--pick] [range] [word...]
: Print the commands you have run, or only the lines holding every word. A *range* picks part of the list, by the numbers the list shows:

      history 15                       # the last 15
      history 20..30                   # entries 20 to 30
      history 100..                    # from 100 to the end
      history ..10                     # the first ten
      history -n 20..30 > cmd.txt      # no numbers, saved in a file
      history git push                 # lines holding both words

  Words may match in any order, and a word in lower case also matches capital letters. `-n` (`--no-numbers`) drops the numbers. Put `--` before a word that starts with a dash. `-c` forgets the history this shell holds; the file stays, and a new shell reads it again. A script has no typed commands, so `history` prints nothing there. Each command is saved with its time, folder and exit status.

  `--pick`, or Alt-R at the prompt, opens a full-screen list with search as you type: Ctrl-D keeps only the commands run in this folder, Ctrl-O only those that succeeded, and Enter puts the command on the prompt without running it.

  Ctrl-R at the prompt is a smaller list: Enter runs the line, Tab puts it on the prompt to edit, Ctrl-D is this folder, Ctrl-S this session, Ctrl-O only successes, and Esc cancels.

hash [-r | -d name... | name...]
: dksh remembers where it found each program on `PATH`, to be quick. `hash` shows that list, with how often each ran. `-r` forgets all, a name looks it up now, and `-d` forgets one. The list is cleared the next time a program is looked up after `PATH` changes, and `set +h` turns it off. `hash NAME` fails when there is no such program, and `hash -d NAME` when it was not remembered.

which [-a] name...
: Say where a name comes from: a function, a builtin or a program:

      which ls

  Without `-a` the first match is shown; `-a` lists every match (function, builtin, then every program on `PATH`). The status is 0 only when every name was found. Before `|>` it gives records (rows with named parts). `type(x)` is the kind of a value.

command name args... | command -v|-V name
: Run the builtin or program `name`, skipping your functions of that name. `-v` prints what would run and fails if nothing would; `-V` describes it.

status | status() | status(command)
: The status of the last command (0 means it worked). Type `status` alone to see it; write `status()` inside an expression. With a command, run it and give its status, without an error when it fails:

      var rc = status(grep hello notes.txt)

umask [-S] [mode]
: Show or set the *file creation mask*: the permissions that new files do not get. It is written in octal (digits 0 to 7); `-S` shows it as `u=rwx,g=rx,o=rx`. A new mask is given in octal only (`u=rwx` is not accepted). It applies to the programs the shell starts too.

ulimit [-HS] [-a] [-cdflmnstuv] [n|unlimited]
: Show or set *resource limits*, the most a process may use of something. `-a` lists all, and `unlimited` removes a limit. The letters:

  - `-c`: core dump size (blocks of 512 bytes); `-d`: data (kB);
  - `-f`: size of a file written (blocks of 512 bytes; this is the default);
  - `-l`: locked memory (kB); `-m`: resident memory (kB);
  - `-n`: open files; `-s`: stack (kB); `-t`: CPU seconds;
  - `-u`: processes; `-v`: virtual memory (kB).

  The *soft* limit (`-S`) is the one enforced; the *hard* limit (`-H`) is its ceiling. With neither `-H` nor `-S`, both are set, and showing gives the soft one. Only root (the administrator) can raise a hard limit, and asking for more than is allowed is an error.

help [--text] [--no-color | --json | --example] [name... | category | categories | search word...]
: Show the documentation of builtins, functions, methods and language topics:

      help                     # browse everything
      help cd                  # one thing
      help categories          # the groups of topics
      help files-and-paths     # one group
      help search symlink      # everything that mentions a word
      help E0004               # explain an error code

  On a terminal that can place the cursor (the graphics and screen levels), `help` and `help NAME` open a full screen: arrows choose, Enter reads, `/` searches the topics, `q` or Esc quits, and `[` and `]` go to the previous and the next category. In a page, the keys of the pager `less` scroll it (`j k space b d u g G`), `/` and `?` search it, and `n` and `N` go to the next and the previous match. In a search line every character is text; Enter searches, Esc, Ctrl-G or Ctrl-C cancel it.

  With `--text`, at the text level (`TERM=dumb`, `DKSH_TERM_LEVEL=text`) and when output is not a terminal, `help` prints plain text, in color only on a terminal, through `less -R` when it is long and `less` is installed. `NO_COLOR`, `TERM=dumb` and `--no-color` turn colors off.

  `help CATEGORY` ignores case, a dash stands for a space, and a unique start of three letters is enough; an entry of the same name wins. `help --json` prints every entry as JSON lines, each with its category. `help --example name` prints only the example code of each entry named, in plain text with no heading, colors or pager, so it can be copied or redirected to a file (`help --example cli.parse > try.dksh`); it exits 1 for a name with no entry or no example. `help myFunction` shows the comment written above a function of yours. In the full screen the terminal sends the mouse to dksh (the wheel scrolls, a click picks a topic), so a plain drag does not select text: press `c` in a page for a copy view with only the page and no mouse capture, or hold Shift (some terminals use Alt or Option) while you drag, or use `help --text` or `help --example`.

# INTERACTIVE USE

Run dksh on a terminal. The line editor, history and completion are built in.

## Editing keys

`Ctrl-A, Ctrl-E, Home, End`
: Start or end of line. At the end of the line they accept the history suggestion.

`Ctrl-B, Ctrl-F, Left, Right`
: One character. Right at the end accepts the suggestion.

`Alt-B, Alt-F, Ctrl-Left, Ctrl-Right, Alt-Left, Alt-Right`
: One word.

`Ctrl-D`
: Delete the character under the cursor; exit on an empty line.

`Backspace, Ctrl-H, Delete`
: Delete backwards or forwards.

`Ctrl-K, Ctrl-U`
: Kill to end or start of line.

`Ctrl-W, Alt-Backspace, Alt-D`
: Kill the previous or next word.

`Ctrl-Y, Ctrl-T`
: Bring back the last killed or copied text (kept for the whole session); swap the characters around the cursor.

`Ctrl-L, Ctrl-C`
: Clear the screen; cancel the line.

`Up, Down, Ctrl-P, Ctrl-N`
: In a command of several lines, the line above or below; from its first or last line (or in one line), the previous or next history entry, each command once. With text already typed, only entries that start with it.

`Ctrl-R`
: List matching history, newest first, each command once. Words match in any order, also as scattered letters. Up, Down and Ctrl-R choose; Enter runs; Tab edits; Ctrl-D, Ctrl-S and Ctrl-O keep this folder, this session or what succeeded; Esc or Ctrl-G cancels.

`Tab`
: Complete; press again to choose from a list.

`Enter`
: Run the line. If a brace, quote or parenthesis is unclosed, continue on the next line.

`Alt-Enter`
: A new line at the cursor, even when the command is whole: type a command of several lines, or split one recalled from the history.

`Ctrl-_, Ctrl-X Ctrl-U`
: Undo, back to the line as it was before the last change (Ctrl-/ sends Ctrl-_ on most terminals). A run of typing is one step.

`Alt-Y`
: Right after Ctrl-Y: replace what it brought back with the kill before it.

`Alt-.`
: The last word of the previous command; again, of the one before.

`Alt-U, Alt-L, Alt-C`
: Upper case, lower case or capitalize the word at the cursor, and move past it.

`Ctrl-V, Ctrl-Q`
: Then Tab: put in a Tab instead of completing.

`Ctrl-X Ctrl-E`
: Edit the line in $VISUAL or $EDITOR; what you save comes back to the prompt and is not run.

## Changing a key

A key can be made to do what another key does: a `[keys]` table in `config.toml` (`"ctrl-o" = "ctrl-k"`), or `term.bind("ctrl-o", "ctrl-k")` in `dkshrc.dksh`. `term.unbind(key)` undoes it and `term.bindings()` lists them. The right side is the key that does the work now; `none` makes a key do nothing. Enter, Ctrl-C, Ctrl-D, Ctrl-Z and Ctrl-J cannot be moved. There is no vi mode; it would be welcome from someone who uses it and can test it.

## Completion

At the start of a command: keywords, builtins, functions, variables, library functions and executables in PATH. In arguments: files and directories, quoted correctly when they contain spaces. After $ or ${: variable names. After a dot on a variable: fields and methods. For a command named deploy, a user function complete_deploy(words, word) may return an array of candidate strings (words are the command's words so far, word the one being completed); returning null falls back to file names.

mount, umount, systemctl, kill, ssh and git also complete their own arguments, and other programs their options and subcommands from --help. For that the program is run, so only a compiled program in a system folder that root alone can change is asked (and pip and npm), with no input or terminal, for a second. DKSH_COMPLETE_HELP=off turns it off. In the list a second Tab opens, Tab and the arrows move, Enter takes the marked choice and Esc leaves the line.

```
fn complete_deploy(words, word) {
    if (len(words) == 1) {
        return ["staging", "production"]
    }
    return null
}
```

## Suggestions and colors

A grey suggestion from history follows the cursor. Command words are green when they resolve to a function, builtin or executable and red when they do not; stages after |> are magenta; keywords are bright blue, quoted text yellow, $variables cyan and comments grey. Both are off when NO_COLOR is set or TERM is dumb. DKSH_COLORS changes the colors; a value that starts with + changes or adds only the entries named.

## The prompt

There are two ways to set the prompt, and they can be mixed. Whichever of a function named `prompt` and `PS1` was set last wins, so a system file sets a baseline and the user's own file overrides it; if neither is set otherwise the default is user@host dir > (# instead of > for root).

`PS1` and `PS2` are read from a global variable or from env, so a PS1 exported by a parent shell is honored. PS2 is the continuation prompt shown while a brace, quote or parenthesis is open (default "... "). Use single quotes so backslashes and $ reach the prompt code unchanged. Backslash escapes are expanded first, as in bash:

`\u`
: user name

`\h, \H`
: host name up to the first dot; the full host name

`\w, \W`
: working directory with the home directory as ~ (trimmed by `PROMPT_DIRTRIM`); its basename

`\$`
: # for root, $ otherwise

`\t, \T, \@, \A`
: time as HH:MM:SS (24 hour), HH:MM:SS (12 hour), HH:MM AM/PM, HH:MM

`\d, \D{format}`
: date like "Sat Oct 31"; time with any time.format() format (empty braces: %H:%M:%S)

`\j, \!, \#`
: number of jobs; history number; command number in this session

`\?`
: (dksh extension) exit status of the previous command

`\s, \v, \V, \l`
: "dksh"; the version as major.minor; the full version; terminal device name

`\n, \r, \a, \e, \nnn, \\`
: newline, carriage return, bell, escape, the character with octal code nnn, a backslash

`\[, \]`
: begin and end a run of non-printing characters (colors); they take no width on the line

Then dksh string interpolation runs on the result: ${expression}, $name and $(command) work as in any double-quoted string. If the template cannot be evaluated, one error is printed and the template is shown as it is.

```
env.PS1 = '\[\e[32m\]\u@\h\[\e[0m\]:\w\$ '
env.PS2 = '> '
env.PROMPT_DIRTRIM = "3"
env.PS1 = '[\?] ${env.USER}@\h $(git branch --show-current 2>/dev/null) > '
```

`term.expandPrompt(template)` returns what PS1 would show for a template; use it inside a prompt function or to preview a prompt. A function named `precmd`, if defined, runs before every prompt, like bash's PROMPT_COMMAND; so do all functions named precmd_... in name order (precmd_10_title, precmd_50_timer), which lets a system file and the user each have one. A function with the same name replaces the earlier one. preexec_... likewise. A function named `preexec`(cmd), if defined, runs right after Enter and before the command starts, with the exact line typed (a multi-line command is one string); it does not run for empty lines or for commands run inside scripts or functions, and an error in it is reported without stopping the command. Together they can time commands:

```
fn prompt() {
    var branch = $(git branch --show-current 2>/dev/null)
    var tag = ""
    if (branch != "") {
        tag = " (${branch})"
    }
    return term.expandPrompt('\[\e[36m\]\w\[\e[0m\]') + tag + " > "
}

# set the window title before each prompt
fn precmd() {
    print("\e]0;${path.short(cwd())}\e\\")
}
```

```
var started = null
fn preexec(cmd) {
    started = time.now()
}

fn precmd() {
    if (started != null) {
        var secs = time.now() - started
        if (secs > 2.0) {
            printErr("took ${secs:.1f}s\n")
        }
        started = null
    }
}
```

## Startup files

`/etc/dksh/profile.dksh, $XDG_CONFIG_HOME/dksh/profile.dksh`
: Read by login shells.

`/etc/dksh/dkshrc.dksh, $XDG_CONFIG_HOME/dksh/dkshrc.dksh`
: Read by interactive shells.

The order is the system's profile and the user's profile (login shells), then /etc/dksh/dkshrc.dksh, every *.dksh file in /etc/dksh/dkshrc.d/ in name order (a file with a mistake is reported and skipped), and the user's dkshrc.dksh, so the user's settings win. DKSH_SYSCONFDIR names another directory in place of /etc/dksh. Scripts read none of these. dksh never reads /etc/profile, which is sh syntax. XDG_CONFIG_HOME defaults to ~/.config. There are no aliases; define functions instead:

```
fn ll(dir = ".") {
    ls -la $dir
}
```

# JOB CONTROL

Every pipeline runs in its own process group and the foreground job owns the terminal. Ctrl-C ends the command typed at the prompt, with any loop or function around the running program, not the shell; defer and finally run, catch does not take it, and a trap on INT takes it instead. Ctrl-Z stops the foreground job; inside a loop, a function or a list of commands the whole line stops with it as one job, which fg continues and bg refuses. jobs lists jobs, fg and bg resume one (the most recent, or %n), wait waits, disown forgets one, and kill %n signals one. When a background job finishes the shell reports it before the next prompt. A `|>` chain whose source or program is an external command runs those programs in a group of their own: Ctrl-C ends the whole statement (status 130), and Ctrl-Z stops it as one job that fg continues (bg refuses it). A stage that is only dksh has no process to stop. In scripts job control is off: Ctrl-C ends the script, and & just runs in the background.

```
> sleep 100
^Z
[1]+  Stopped    sleep 100
> bg
[1]+  Running    sleep 100
> fg
sleep 100
```

# DEBUGGER

`dksh --debug script.dksh` starts the debugger. It stops before the first statement, so that you can look at the variables and go on line by line. A place where it stops is a `breakpoint`; a call to `debug.breakpoint()` in a script stops at its line. The commands are those of the debuggers gdb and lldb. An empty line repeats the last one. A first session is usually: b NAME to stop in a function, c to run to it, p EXPR to look at a value, n to run one line.

`s, step [N]`
: Run to the next line, going into calls.

`n, next [N]`
: Run to the next line, stepping over calls.

`until [LINE]`
: Like next, but a loop that turns back is not run again; with a line, run to it or until the call returns.

`finish`
: Run until the current function has returned.

`c, continue`
: Run until a breakpoint.

`b, break LINE | FILE:LINE | NAME | Class.method` [`if` `COND`] [`do` `EXPR`]
: Set a breakpoint. With if it stops only when COND is true; a condition that raises an error stops there and says why. With do it is a trace point: it shows EXPR and goes on.

`tbreak WHERE`
: A breakpoint that is deleted when it is hit.

`watch NAME`
: Stop when the variable NAME of the chosen call changes, showing the old and the new value. It stops at the statement after the change and ends with the call.

`d, delete [N]`; `info breakpoints`
: Delete or list breakpoints and watches.

`display EXPR`; `undisplay [N]`; `info display`
: Show EXPR at every stop; stop showing it; list the displays.

`set follow-fork child|parent`
: Stop in the processes that $( ), the steps of a | pipeline, subshell and & start (child), or not (parent, the default).

`bt, backtrace`; `f, frame N`; `up`; `down`
: Show the calls that led here, and choose one.

`p, print EXPR`
: Show a value in the chosen call. An assignment changes the variable. An array of records is shown as a table.

`info locals` (or `frame variable`); `l, list [LINE | NAME]`
: Variables and source.

`shell CMD`
: Run a command.

`h, help`
: List the commands.

`q, quit`
: End the script at once: no defer, finally or trap runs. At the shell prompt, abandon the command only.

Under --debug an error that nothing catches stops before dksh exits, with its variables still readable. Ctrl-C stops a running script. The debugger uses the terminal, not the script's input and output; without a terminal --debug is an error unless it is given its commands with --ex, and debug.breakpoint() does nothing.

$( ), the steps of a | pipeline, subshell and & run in separate processes, where the debugger does not stop unless set follow-fork child; the prompt then names the process, and processes that stop together take turns at the terminal.

Without a terminal, --ex gives the commands, one for each option:

```
dksh --debug --ex 'b total' --ex c --ex 'p numbers' average.dksh
```

They are used over all the stops in order, and shown after the prompt on standard error, so standard output stays the script's. When they are used up while the script is stopped, the script is ended as q ends it (status 1). Finish with c to let the script run to its end. (-ex is not the spelling: -e and -x are options of their own.)

With --json every line the debugger writes is one JSON object with an event: start, stop (with reason, file, line, function, source, frames, locals and displays), frame, backtrace, locals, value, breakpoint, watchpoint, breakpoints, trace, output, note, prompt and exit. The reason of a stop is step, breakpoint, call, interrupt, watch or error. A value is JSON; an object is a map with its class and fields, and what JSON cannot hold, such as a function, is its text. The full list is in docs/shell.md.

--dump-on-error=FILE writes, when an uncaught error ends the script, a JSON file with the error, the calls with their variables and the text of the source files. --postmortem FILE opens it: bt, frame, up, down, p, info locals and list work. Nothing runs, so step, next, finish, shell and assignments are refused. --ex and --json work as with --debug, a function held in a variable comes back as its text, and c or q leaves. The dump holds the values of variables, so it may hold secrets.

--dap makes the debugger a server for editors (the Debug Adapter Protocol). The editor starts it and you use its buttons; see the --dap option above and the debugger section of docs/shell.md.

# LOGIN SHELL

dksh can be a login shell: add it to /etc/shells and use chsh(1). It is a login shell when started with `-l` or when argv[0] starts with a dash, which is what login(1), su - and sudo -i do. A `login shell` is the one you get when you log in. It reads the profile files first, then runs whatever it was asked to run: the prompt, a command (`-c`, as in "su - user -c cmd") or a script. A plain "`dksh -c` cmd", as used by ssh for remote commands, scp, rsync and sftp, reads no startup file. dksh never reads /etc/profile or ~/.profile, because they are sh syntax; put PATH, umask, ulimit and similar settings in /etc/dksh/profile.dksh or $XDG_CONFIG_HOME/dksh/profile.dksh. Checks (`-n`, `--tree`, `--flowchart`) never execute a profile.

When the terminal hangs up, dksh sends SIGHUP to its jobs and exits with status 129.

Test with a throwaway user before changing your own shell, and keep a second root session open:

```
sudo install -m 755 dksh /usr/bin/dksh
echo /usr/bin/dksh | sudo tee -a /etc/shells
sudo useradd -m -s /usr/bin/dksh dkshtest
sudo su - dkshtest -c 'echo $PATH'
```

Tools that send POSIX shell syntax to $SHELL -c will fail on the parts that are not dksh syntax: export, >&2, $((...)), ${var:-default}, [[ ]], and the if/fi and for/done forms. Plain commands, &&, ;, |, $(...), 2>&1, ~, $HOME, NAME=value cmd and [ ] work. Scripts starting with #!/usr/bin/bash always run under bash.

# COMING FROM FISH

Like fish, dksh never splits a variable on spaces, and has syntax highlighting
and suggestions from history built in. The habits:

| fish | dksh |
|---|---|
| `set x 5` | `var x = 5` |
| `set -x X 1` | `env.X = "1"` |
| `set -e X` | `env.X = null` |
| `set x (cmd)` | `var x = $(cmd)` |
| `$argv` | `args` |
| `$status` | `status` (`status()` in an expression) |
| `function f; ...; end` | `fn f(a) { ... }` |
| `alias ll 'ls -l'` | `fn ll(...rest) { ls -l @rest }` |
| `abbr -a gco 'git checkout'` | `fn gco(...rest) { git checkout @rest }` |
| `if test -f x; ...; end` | `if (isFile("x")) { ... }` |
| `cmd1; and cmd2` | `cmd1 && cmd2` |
| `cmd1; or cmd2` | `cmd1 \|\| cmd2` |
| `for i in (seq 3)` | `for (i in 1..4) { ... }` (the end is not included) |
| `string upper $s` | `text.upper(s)` |
| `string split , $s` | `text.split(s, ",")` |
| `string match -r '^a' $s` | `s =~ '^a'` |
| `math 1 + 2` | `1 + 2`, in an expression |
| `$PATH` (a list) | `env.PATH` is one string: `text.split(env.PATH, ":")` |
| `set -U` (universal variables) | none: put the setting in `dkshrc.dksh`, or in `dksh config` |
| `fish_prompt` | `fn prompt()` |

The syntax is not fish's: an expression is in parentheses and blocks use braces, not `end`.

At the prompt `ls`, `df` and other programs with a description file print a
table. `command ls` gives the program's own text. To turn tables off, run
`dksh config set tables off`, or write `env.DKSH_TABLES = "off"`.

For bash and Python see **dksh-scripting**(7), for zsh **dksh-config**(5).

# EXIT STATUS

A command ends with a number, its *status*: 0 means it worked, and anything else
says how it failed. Type `status` to see the last one.

| Status | Meaning |
|---|---|
| 0 | Success. |
| 1 | A runtime error other than a failed command. |
| 2 | A syntax or name error, a bad option, or a non-dksh script given to `-n`. |
| 126, 127 | A file could not be executed; a command or script interpreter was not found. |
| 130 | Ended by Ctrl-C. |

`exit(n)` ends a script with status `n`. An uncaught failed command ends it
with that command's status. A command killed by a signal has status 128 plus
the signal number.

# ENVIRONMENT

The variables the shell itself reads or sets (inside the shell, `help
environment` lists them from the same table):

HOME, PATH, PWD, OLDPWD, USER, TZ, CDPATH
: Used as usual. `cd` sets PWD and OLDPWD; CDPATH is searched by `cd`; TZ is the
  time zone of local times.

XDG_CONFIG_HOME, XDG_STATE_HOME, XDG_DATA_HOME, XDG_DATA_DIRS
: Locations of the files below.

PS1, PS2, PROMPT_DIRTRIM
: The prompt templates. See **dksh-config**(5).

NO_COLOR, TERM, COLORTERM
: Colors are off if NO_COLOR is set and not empty, or TERM is `dumb`.
  COLORTERM `truecolor` or `24bit` says the terminal has 24-bit color.

COLUMNS, LINES
: The size, when there is no terminal to ask.

LANG, LC_ALL, LC_CTYPE
: Whether the terminal speaks UTF-8, for the width of characters.

TERMINFO, TERMINFO_DIRS, TMUX
: Where terminfo entries are; set inside tmux, so pictures pass through it.

DKSH_COLORS
: Colors of the prompt line and messages. See **dksh-config**(5).

DKSH_PROFILE_D_GROUP_WRITE
: `1`: the login profile loads `profile.d` files and directories that any group
  can write, not only group root. See **dksh-config**(5).

DKSH_SYSCONFDIR
: The directory of the system startup files, instead of `/etc/dksh`.

DKSH_TRACE_FILE
: Where `-x` and `--trace` write, instead of standard error. Lines are appended.

DKSH_TERM_LEVEL
: `graphics`, `screen` or `text`: do no more than that with the terminal.

DKSH_ERROR_STYLE
: `full`: a failed command at the prompt prints the full report with the source
  box. The default is one line.

DKSH_TABLES
: `off`: a program with a description file prints its own text, not a table.

DKSH_DESCRIPTIONS
: `off`: no program has a description. `|>` gets the program's own text, and nothing is shown as a table. `DKSH_TABLES=off` is narrower: it stops the tables at the prompt only, and records for `|>` stay.

DKSH_COMPLETE_HELP
: `off`: Tab never runs a program's `--help` to complete its options.

DKSH_FFI
: The path of the `dksh-ffi` helper (the `ffi` group), when it is not beside `dksh`.

DKSH_HISTORY_WARNING, DKSH_JOB_WARNING
: `off`: no one-time warning when the history file cannot be written, or when
  the system refuses `setpgid` and job control is limited.

DKSH_LOG_LEVEL
: `debug`, `info`, `warn`, `error` or `off`: the level of a script's `log` lines
  until it sets another (default `info`).

DKSH_GC_STRESS, DKSH_FMT_UNCHECKED
: For testing: run the garbage collector every N allocations; make `dksh fmt`
  skip its own check of the result.

DKSH_UPDATE
: For testing: when not empty, `testing.snapshot` replaces a snapshot whose
  text differs, instead of failing.

EDITOR, LESS
: Set by the startup files that come with dksh (`vi`, and `-R` so that `less`
  shows colors), and only when they are not set already.

# ERRORS

An error stops a script and shows the file, line, column and source line, then
the calls that led there.

At the prompt a failure never ends the shell. With `set -e` at the prompt, a
failed command is reported in one line:

    status 1: cat nosuchfile

The line also says what the status usually means for 126, 127, 130, 134, 137,
139, 141 and 143. Scripts, `-c` strings and sourced files keep the full report,
and `DKSH_ERROR_STYLE=full` gives it at the prompt too.

Common mistakes carry a code, shown as `error[E0004]`: `dksh --explain E0004`
(or `help E0004`) gives the cause and a failing example with the fix. Codes run
from E0001 to E0129. E0001 to E0023, E0126 and E0127 are mistakes in the code or
the files it uses; E0101 to E0125, E0128 and E0129 are habits from other shells. A code never
changes its meaning.

# FILES

/etc/dksh/profile.dksh, $XDG_CONFIG_HOME/dksh/profile.dksh
: Login startup files.

/etc/dksh/dkshrc.dksh, $XDG_CONFIG_HOME/dksh/dkshrc.dksh
: Interactive startup files. The user's file is read after the system's.

/etc/dksh/dkshrc.d/*.dksh
: Run in name order by `/etc/dksh/dkshrc.dksh`, before the user's own file.

$XDG_STATE_HOME/dksh/history
: Command history (default `~/.local/state/dksh/history`).

$XDG_DATA_HOME/dksh/lib, /usr/local/share/dksh/lib, /usr/share/dksh/lib
: Module search path for bare import names.

$XDG_DATA_HOME/structured, $XDG_DATA_DIRS/structured
: Description files for the value pipe. See **dksh-descriptions**(5).

# EXAMPLES

Run a script and give it arguments (inside the script, `args` is `["a", "b"]`):

    dksh script.dksh a b

Run one line of dksh and print the result:

    $ dksh -c 'print("${1 + 2}\n")'
    3

Check a script without running it. Nothing is printed when it is fine (status 0). A mistake is shown with its place, and the status is 2:

    $ dksh -n deploy.dksh
    $ printf 'if (true {\n' > bad.dksh
    $ dksh -n bad.dksh
    error: expected ')'
     --> bad.dksh:1:10
      |
    1 | if (true {
      |          ^

Record what a script ran. `-x` prints each command, with its file and line, to standard error before it runs; function calls are shown by `--trace=calls`:

    $ dksh -x -c 'echo hi'
    + -c:1: echo hi
    hi

Explain an error code from a message (`error[E0003]`):

    dksh --explain E0003

Format a script in place, or only list the files that would change:

    dksh fmt deploy.dksh
    dksh fmt --check src/*.dksh

# SECURITY CONSIDERATIONS

A script is a program: it runs with the permissions of whoever runs it, and a command in it is as dangerous as the same command typed at the prompt. Read a script you did not write before you run it, and do not run one as root to "see what it does".

The history file (see FILES) keeps **every command line you type at the prompt**, with the time, the directory and the status it ended with. Anything typed on a command line, a password or a token included, is in it as typed. dksh creates the file readable and writable by its owner only (mode 0600); a file that already exists keeps the mode it has. To drop a line you do not want to keep, edit the file or delete it.

dksh does not read `sh` or bash syntax, so a script written for them cannot run by accident. A script whose first line names another interpreter (`#!/bin/bash`, `#!/usr/bin/python3`) is handed to that interpreter, with its rules and not dksh's.

# PRIVACY

dksh sends nothing anywhere. It collects no statistics, reports no crashes and checks for no updates; its own code contains no network connection. What it writes to disk is the history file, the files under `~/.config/dksh/` that you or `dksh config` create, and any file a script you run writes. A program a script starts, and a library it loads with `ffi`, are not dksh and may do what they like.

# SIGNALS

A *signal* is a short message the system sends a process, such as "stop" or "hang up".

At the prompt, Ctrl-C ends the command you are running and not the shell (status 130), and Ctrl-Z stops it so that `bg` or `fg` can go on with it. `exit` or Ctrl-D with a stopped job says so and stays; the next one leaves, and ends the job. A job started with `&` goes on after the shell has gone. When the terminal itself hangs up (a dropped ssh connection), dksh sends SIGHUP to every job and exits.

In a script, job control is off and Ctrl-C ends the script. A script that ends because of SIGTERM (a `kill`, a `timeout`, a service stop) takes the programs it is running with it, so a pipeline is not left behind; a background job started with `&` goes on. This is checked on Linux only; on FreeBSD, NetBSD and OpenBSD a killed script still leaves its programs behind. A script can catch a signal with `trap("TERM", fn(sig) { ... })`. A trap runs between statements, so a long foreground command finishes first. `trap("EXIT", fn)` runs when the script ends, but not when a signal with no trap of its own ends it: to clean up then, trap that signal and call `exit` in the handler. `KILL` and `STOP` cannot be trapped. See `dksh-language(7)`.

A command that is killed by a signal ends with status 128 plus the signal number (143 for TERM, 137 for KILL).

Run as process 1 (`init=/usr/bin/dksh`), dksh is only a shell and does nothing init does: the script must mount what it needs, never exit, and trap the signals it wants to handle, because the kernel gives process 1 no default action for them. dksh does collect orphaned processes there, so none is left as a zombie.

# TROUBLESHOOTING

`error[E0003]: `x` is not declared; use `var x = 5``
: You wrote `x=5` as in bash. Declare it: `var x = 5`. Other bash habits have codes E0101 to E0125, E0128 and E0129; `dksh --explain CODE` shows the dksh way.

`error: expected '('` after `for x in 1 2; do ...`
: dksh has no `do ... done`. Write `for (x in [1, 2]) { ... }`.

`error: command failed with status 1: cat nosuchfile`
: A program failed and a script stops at a failed command (the default). The program's own message is printed just above. Put `set +e` before the command, or run it as `status(cat nosuchfile)` to get the status and go on.

`error[E0004]: command not found: NAME`
: The first word is not a function, a builtin or a program in `PATH`. Check the spelling; `which NAME` says where a name comes from; `echo $PATH` shows where programs are looked for. For a program in the current folder write `./NAME`.

A script ends with status 2
: A syntax error. Run `dksh -n script.dksh` to see the line and column.

A script from bash does nothing useful
: dksh does not read sh or bash syntax. A script whose first line is `#!/usr/bin/bash` is handed to bash; one without it is read as dksh and fails with a syntax error.

# SEE ALSO

**dksh-language**(7), **dksh-scripting**(7), **dksh-config**(5),
**dksh-terminal**(7), **dksh-descriptions**(5), **dksh-modules**(7), `docs/README.md` in the source.

# BUGS

This project was written by an AI under human direction and has had little
real-world use. Expect bugs, in particular in the garbage collector and the
line editor. There are no aliases, here-documents, eval, brace expansion or
process substitution.
