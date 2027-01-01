# Shell builtins

## cd
- kind: command
- usage: cd [-L|-P [-e]] [DIR]
- summary: Change the working directory.

cd moves you into another folder (directory), where later commands look for files.

DIR is the folder to go to: photos is a folder inside this one, .. is the folder above, and a name starting with / starts at the top. Quote a name with spaces: cd "My Files".

With no DIR, cd goes to your home folder ($HOME). `cd -` goes back to the folder you were in before and prints its name.

  -L   (the default) keep a link (a name pointing elsewhere) in the path
  -P   follow the link to the real folder
  -e   with -P, fail if the real folder's name cannot be read
  --   end of options: cd -- -name
A missing folder is an error. CDPATH can list more places to look.
See also `pwd`. More: man dksh.

### Example
```dksh
cd /
print("${cwd()}\n")
```
```output
/
```

## pwd
- kind: command
- usage: pwd [-L|-P]
- summary: Print the working directory.

pwd (print working directory) shows the full name of the folder you are in now.

Options, which only matter when you got here through a link (a name that points to another folder):
  -L   (the default) keeps the link in the name, as `cd` left it
  -P   prints the real folder the link points to

In a script, `cwd()` gives the same text as a value.

If the folder you are in has been deleted, pwd fails.
More: man dksh(1).

### Example
```dksh
cd /
pwd
```
```output
/
```

### Example: a link and the folder it points to
```dksh
mkdir real
ln -s real shortcut
cd shortcut
var shown = $(pwd)
var actual = $(pwd -P)
print("${path.base(shown)} points to ${path.base(actual)}\n")
```
```output
shortcut points to real
```

## source
- kind: command
- usage: source FILE
- summary: Run a file in the global scope of this shell.

source reads a file of dksh code and runs it as if you had typed its lines here. Use it to share functions and settings between scripts.

FILE is the file to run. Its functions, variables and classes stay, and so does a cd or an env change. (`dksh lib.dksh` starts a separate shell instead, and all it defines is gone when it ends.)

A file that cannot be read is an error. Bash files such as .bashrc are refused. An `exit` in the file ends the whole shell.

Names from a sourced file are not checked before the script runs; `import` keeps them apart and checked.

More: man dksh-language.

### Example
```dksh
file.write("lib.dksh", """
fn greet() {
    echo hi
}
""")
source lib.dksh
greet
```
```output
hi
```

## set
- kind: command
- usage: set -e|+e|-x|+x|-h|+h
- summary: Change how the shell treats failures and traces.

A script normally stops at the first command that fails. set changes that, and can show each command as it runs. A minus turns a thing on, a plus turns it off:
  set +e   go on after a failed command
  set -e   stop there (the default)
  set -x   print each command before running it, on standard error; set +x stops
  set -h   remember where programs were found (the default); set +h stops (see hash)
It does not create variables: use var x = 5.
More: man dksh(1).

### Example
```dksh
set +e
false
print("went on\n")
set -e
```
```output
went on
```

### Example: see what a script is doing
```dksh
var name = "Ann"
set -x
echo hello $name
set +x
```
```output
hello Ann
```

## history
- kind: command
- usage: history [-n] [-c] [--pick] [RANGE] [WORD...]
- summary: Print the command history, a range of it, or the lines holding every WORD.

Lists the commands you typed at the prompt, each with a number. Words after it show only lines holding all of them. A script has no history.

RANGE:  N (the last N), A..B, A.. or ..B, by the listed numbers.
  -n       no numbers
  -c       forget this shell's history (the saved file stays)
  --pick   full-screen search, also Alt-R; Enter does not run the line

Ctrl-R at the prompt searches as you type.
More: man dksh(1).

### Example
```dksh
history 10
```

### Example: save some commands to a file
```dksh
history -n 20..30 > cmd.txt
```

## hash
- kind: command
- usage: hash [-r | -d NAME... | NAME...]
- summary: Show, add or forget where programs were found.

When you run a program, the shell searches the folders listed in PATH and remembers where it found it. hash shows and changes that memory. You rarely need it.

  hash              list the remembered programs, with how often each ran (hits)
  hash NAME         look NAME up now and remember it
  hash -d NAME      forget one
  hash -r           forget all (when an older copy still runs)

`set +h` turns remembering off (hash then says so) and `set -h` turns it on again.

A NAME that is not found, or that `hash -d` finds not remembered, is a failed command: its status is 1, which stops a script. `status(hash NAME)` looks at the number instead.

More: man dksh.

### Example
```dksh
hash -r
hash
```
```output
hash: nothing is remembered yet
```

## which
- kind: command
- usage: which [-a] NAME...
- summary: Say where each name comes from: a function, a builtin or a program.

which tells you what would run when you type a name: a function of yours, a builtin (a command that is part of the shell) or a program found in PATH (the list of folders searched for programs).

You can give several names. Only the first match is shown, which is the one that runs. -a lists them all: the function, the builtin, and every program in PATH in the order PATH searches.

The exit status (0 for success) is 0 only when every name was found. A name that is not found is reported on standard error, and in a script it is a failed command, so the script stops; use it as the condition of an `if`, or write `status(which NAME)`.

For the kind of a value in a script, use `type(x)` instead.

### Example
```dksh
which cd
```
```output
cd is a builtin
```

### Example: check for a program that may be missing
```dksh
if which some-missing-tool 2>/dev/null {
    print("it is installed\n")
} else {
    print("please install it first\n")
}
```
```output
please install it first
```

## command
- kind: command
- usage: command CMD [ARG...] | command -v|-V NAME
- summary: Run a builtin or program, skipping functions of that name.

command runs a builtin or program, ignoring any function of yours with that name. So your function can add to a command and still call the real one.

Two options ask instead of running:
  command -v NAME   print what would run: a path or a name
  command -V NAME   the same as a sentence
The status is 1 if nothing is found, so -v tests "is it installed?".

### Example
```dksh
fn echo(...words) {
    command echo wrapped @words
}

echo hi
```
```output
wrapped hi
```

### Example: use a program only if it is installed
```dksh
if command -v some-missing-tool >/dev/null {
    some-missing-tool
} else {
    print("some-missing-tool is not installed\n")
}
```
```output
some-missing-tool is not installed
```
