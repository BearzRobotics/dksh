# Philosophy: a shell for the people who run systems

dksh is written for system administrators first, and for the scripts they leave
behind. That sets what it does, and what it refuses to do. This page says why;
the other documents say how.

If you only have a minute: dksh stops when something goes wrong, treats
the files you read as data, and uses the programs you already have. The table
at the end sums it up. Each section below says what you will notice as a user.

## It must work when the system does not

An administrator reaches for the shell hardest when something is broken: a
library has been removed, a package upgrade stopped halfway, the disk is read
only. A shell that needs the system's libraries cannot be trusted at that
moment.

- **One static binary, no libc on Linux.** dksh makes its system calls itself
  (through Zig's standard library) and loads nothing at run time. A damaged
  `/usr/lib` does not touch it. Linux keeps its system call interface stable,
  so this costs nothing in compatibility.
- **Other systems use theirs.** macOS and the BSDs want programs to go through
  the system library, and dksh will, where it is ported to them. The rule is
  "the platform's supported way", not "never a libc".
- **Things that need a libc stay outside.** Calling into a C library
  (`ffi`) needs `dlopen`, which a program without a libc cannot do. So it is
  done by a separate helper program, `dksh-ffi`, and dksh stays whole without it.
  A fault in a C library then ends the helper, not the shell you are repairing
  the machine with.

## Failure is loud

A script that ignores an error and carries on can do more damage than one that
stops. So in dksh:

- a command that fails stops the script, unless the script says what to do
  about it (`||`, `if`, `status(cmd)`, `try`);
- a variable that was never declared is an error, not an empty string;
- a variable is never split on spaces or expanded as a pattern behind your back.

What it looks like: a command that fails ends the script, and the message
points at the line.

```text
$ dksh -c 'false
print("not reached\n")'
error: command failed with status 1: false
 --> -c:1:1
  |
1 | false
  | ^^^^^
```

To go on after a failure on purpose, say so: `false || print("handled\n")`.
A name that was never declared is the same kind of stop
(`error[E0001]: undefined variable`, and `dksh --explain E0001` tells more).
A variable holding `"a b"` stays one argument when you pass it to a command.

The cost is a few more words in a script. The gain is that a script that
finishes did what it says.

## Files that administrators read are data

Most of an administrator's reading is not JSON: `/etc/fstab`, `/proc/mounts`,
`.ini` and `.env` files, the output of `ps` and `df`. dksh reads them as values
(`ini`, `envfile`, `table`, and the programs that describe their own output),
so a script says what it wants instead of cutting text with `awk` and hoping
the layout never changes. `|>` passes those values between stages (`where`,
`sortBy`, `select`), and a plain `|` still passes bytes, as in every shell.

```dksh
var cfg = ini.load("settings.ini")      # [db] host=localhost  becomes a value
print("${cfg.db.host}\n")                # localhost
```

## One way to do it

A script is read more often than it is written, usually by someone in a hurry.
When every task has several spellings, the reader has to know them all. dksh
keeps one native form per task and labels the others as migration aids; see
[design.md](design.md). New features are measured against that rule before they
are added, and a feature that overlaps an old one has to say why.

## Use the system's tools; fill only the gaps

The shell is not the place to reimplement `tar`, `curl` or `gzip`. They exist,
they are tested, and the administrator already knows them. dksh runs them well
(pipelines, redirection, jobs, exit statuses that mean something) and adds to
the language only what no command can do: values, types, errors, structure.
When a function would only wrap a program that is always there, the program
is the answer, and the documentation says so (compression, for one).

## Small enough to read, honest about its age

The language is meant to be learned from a page or two of examples, by someone
who may know little bash. The documents list known problems
([ROADMAP.md](ROADMAP.md)). dksh is early software with little real-world use;
do not make it the login shell of a machine you cannot recover.

## In short

| If a choice is between | dksh picks |
|---|---|
| working on a broken system, or being convenient | working on a broken system |
| stopping on an error, or going on quietly | stopping |
| reading a file as text, or as data | as data |
| two spellings of a task, or one | one |
| reimplementing a program, or running it | running it |
