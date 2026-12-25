# NAME

dksh-descriptions - the files that tell dksh how to get records from a program

# SYNOPSIS

    $XDG_DATA_HOME/structured/NAME.json
    $XDG_DATA_DIRS/structured/NAME.json

# DESCRIPTION

Many programs print text meant for people to read. Some can also print **JSON**,
a plain-text format that names each value, which programs can read. A
**record** is one such set of named values, like one row of a table. The
`|>` sign (a **pipe**) hands what a program printed to the next step of the line.

In one sentence: a description tells dksh "this program can print JSON if you pass it `--json`", so that `program |> ...` gives you records you can sort and filter instead of text you have to cut apart.

The smallest case. A program `fruit` prints `apple 1.5`, or `{"name":"apple","kg":1.5}` with `--json`. With this file saved as `~/.local/share/structured/fruit.json`:

    {"version": 1, "command": "fruit", "json_args": ["--json"]}

The three keys are: `version`, the number of this file format; `command`, the
program's name; and `json_args`, the words to add so that the program prints
JSON.

dksh runs `fruit --json` for you and the pipe sees a record. In the line below,
`map(r => r.name)` takes each record, calls it `r`, and keeps only its `name`:

    $ fruit |> map(r => r.name)
    apple

Without the file the same line fails, because the pipe would get the text line `apple 1.5`, and a line of text has no `name`:

    error[E0012]: string has no members

A description is a small JSON file named after a program. It says which
options make the program print JSON. When a command line is followed by `|>`,
dksh looks for a description of the program, runs the program with those
options, and passes the result on as records. Without a description, `|>` gets
the program's text, one line per item.

A description can also name the fields to show, so that the shell prints a
table when you type the program at the prompt and nothing follows.

Descriptions are written by the people who write the program or its
package, or by you. The same files are read by util-core, util-unix and any
other program that adopts the format.

This page describes format version 1. It does not describe how to get records
from a program that has no JSON output: such a program has no description.

# CONVENTIONS

Bold represents literal keys and values; names in capitals stand for values
you supply.

A key marked required must be present. Keys that are not listed are ignored,
so a later version can add keys without breaking this one.

Paths are searched in the order given under FILES. Relative directories in
`XDG_DATA_DIRS` are skipped, so a description in the current directory is never
used.

# FILES

`$XDG_DATA_HOME/structured/NAME.json`
: Your own. `XDG_DATA_HOME` defaults to `~/.local/share`. Searched first.

`$XDG_DATA_DIRS/structured/NAME.json`
: The system's, one per directory of `XDG_DATA_DIRS` in order. The default is
`/usr/local/share:/usr/share`.

dksh's own descriptions
: Built into the binary, used only when no file is found.

`NAME` is the program's name as typed, without a path. The file's `command`
must equal it.

# OPTIONS

Required keys: `version` (always `1`), `command`, and at least one of
`json_args`, `json_in_args` or `subcommands`. `identify` is optional. A file that
gives none of those three turns description off for the program.

| Key | Meaning |
|---|---|
| `version` | must be `1` |
| `command` | the program's name, as in the file name |
| `identify` | optional: text that `NAME --help` must contain, so that another program of the same name is not given options it does not know. Without it nothing is checked |
| `json_args` | the arguments that turn JSON on |
| `json_in_args` | the arguments that make it take records on standard input |
| `json_in_needs` | options that must then be given, such as `-t` for `cp` |
| `path_key` | the field of its records that names the file (default `path`) |
| `shape` | `"map"` when its whole output is one record |
| `json_args_at` | `"end"` to add them after your arguments instead of before |
| `columns` | which fields to show, and in what order, on a terminal; needed for a table at the prompt, unless `shape` is `"map"` |
| `types` | fields that are `"bytes"`, `"epoch_seconds"` or `"percent"`, for display |
| `table_options` | options that still give a table at the prompt: `"-a"`; `"-x="` or `"--name="` when it takes a value |
| `table_drop_options` | options that also keep the table but are left off the command line, such as `"-h"`, written the same way |
| `table_operands` | `true` when naming things still gives a table (`systemctl list-units 'ssh*'`) |
| `prompt` | `false` to give records to `\|>` but never replace the program's own output at the prompt |
| `records_key` | the output is an object and the list is under this key, as in `lsblk`'s `{"blockdevices": [...]}`; a path such as `"report.0.lv"`; or `"*"` for the only list in the object |
| `subcommands` | an object of entries named by subcommand words, `"list-units"` or `"volume ls"`; `""` is for none. An entry may have `json_args`, `json_args_at`, `records_key`, `path_key`, `shape`, `columns`, `types`, `table_options`, `table_drop_options`, `table_operands` and `prompt`, each in place of the outer one |
| `value_options` | options whose value is the next word, so that it is not taken for a subcommand: `"-H"`, `"--host"` |
| `no_json_options` | with one of these the program is left alone and `\|>` gets its lines: `"--format"`, `"--help"` |
| `only_options` | JSON is asked for only when every option given is in this list (`[]` for none at all). For a program whose other options act, or take no JSON |

util-core (0.6.0 and later) and util-unix (0.8.0 and later) write their files
in this format and install them to `share/structured`. dksh reads them as they
are and does not carry copies. A command of theirs that takes file names has
`--json-in`: given records, dksh runs it with `json_in_args` and sends them on
standard input, one JSON object per line, instead of putting names on the
command line. If `json_in_needs` lists options (`-t` for `cp`), dksh stops with
an error before running anything when they are missing.

The longest entry of `subcommands` that the words begin with applies. When none
does, the outer keys apply; without outer `json_args` the program is not
described.

# INPUT

dksh runs the program with `json_args` added (before your arguments, or after
them with `json_args_at: "end"`). The program must write one JSON object per
line, one array, or an object holding the array (`records_key`).

When the file has `identify`, it is checked first. dksh runs `NAME --help` and
looks for each text in its output, so that a program of the same name that is
not the one described is never given options it does not know. Without
`identify` the file is taken to fit, so a file of your own for a program you know
needs none; the files that come with dksh and with packages should have it.

# OUTPUT

Records are maps, in the order the program wrote them. At the prompt, a program
with `columns` and nothing after it is shown as a table of those fields.
`types` say how to show them: `bytes` as a size, `epoch_seconds` as a date and
time, `percent` as a percentage.

# EXIT STATUS

The program's own.

# ENVIRONMENT

XDG_DATA_HOME, XDG_DATA_DIRS
: Where to look.

DKSH_TABLES
: `off` turns the tables at the prompt off. Records for `|>` are not affected.

DKSH_DESCRIPTIONS
: `off` turns every description off, dksh's own and the files on disk: `|>` gets the program's own text and nothing is shown as a table. Set it in a script or test that must give the same result on a system with different description files installed (`env.DKSH_DESCRIPTIONS = "off"`). `0`, `no` and `false` mean the same.

# EXAMPLES

A program that prints text, and JSON when given `--json`:

    #!/bin/sh
    case "$1" in
    --help) echo "usage: fruit [--json]" ;;
    --json) echo '{"name":"apple","kg":1.5}' ;;
    *) echo "apple 1.5" ;;
    esac

Its description, saved as `~/.local/share/structured/fruit.json`:

```json
{
  "version": 1,
  "command": "fruit",
  "identify": ["--json"],
  "json_args": ["--json"],
  "columns": ["name", "kg"]
}
```

`columns` makes a table when you type `fruit` alone at the prompt. To show a number as a size, a date or a percentage, add for example `"types": {"size": "bytes"}`.

A **subcommand** is a word after the program's name that picks what it does, as
in `tool list`. A program with subcommands, where only some give a list. Here
`value_options` says that the word after `--host` belongs to it and is not a
subcommand, and `shape` `"map"` says that `tool show` prints one record, not a
list:

```json
{
  "version": 1,
  "command": "tool",
  "identify": ["tool [OPTIONS]"],
  "value_options": ["--host"],
  "subcommands": {
    "list": {"json_args": ["--json"], "columns": ["id", "name"]},
    "show": {"json_args": ["--json"], "shape": "map"}
  }
}
```

A program whose list is inside an object:

```json
{
  "version": 1,
  "command": "lsx",
  "identify": ["--json"],
  "json_args": ["--json"],
  "records_key": "items"
}
```

# DIAGNOSTICS

dksh: ignoring FILE: MESSAGE
: The file is not valid, so it is skipped. The message says which key is wrong. Example: `dksh: ignoring .../fruit.json: "version" must be the number 1 (the only format this dksh reads)`. Fix the key and run the command again; nothing else is affected.

`error[E0012]: string has no members` after `program |> ...`
: The program has no usable description, so `|>` got plain text. Check, in order: `DKSH_DESCRIPTIONS` is not `off`; the file is named `NAME.json` and sits in `$XDG_DATA_HOME/structured/` (default `~/.local/share/structured/`); its `command` is the program's name; `identify` texts really occur in the output of `NAME --help`; no `no_json_options` option is on your command line. Dksh prints the "ignoring" line above when the file itself is wrong.

`error: a record has no `path` to say which file it is; nothing was run`
: The records were handed to something that works on files, and they have no field naming the file (`path`, or the field `path_key` names). Nothing ran. Give it records that come from a listing, such as `ls`.

No table appears when you type the program
: A table needs `columns` (or `shape` `"map"`), an interactive terminal, nothing after the command, and `DKSH_TABLES` not set to `off`.

# SECURITY CONSIDERATIONS

A description decides which options a program is run with. Treat the
directories like `PATH`: anyone who can write in one can change what runs when
you type a program name followed by `|>`. A relative directory is never
searched, so the current directory is safe.

# COMPATIBILITY

Standards
: JSON as in RFC 8259; XDG Base Directory Specification.

Stability guarantees
: Format version 1 keeps its meaning. New optional keys may be added without
a new version; programs must ignore keys they do not know. A change of meaning
gets version 2.

# SEE ALSO

dksh(1), dksh-terminal(7)

The shell guide, [Structured data at the prompt](../shell.md#structured-data-at-the-prompt),
and the language reference, [Descriptions that come with dksh](../language.md#descriptions-that-come-with-dksh).

# AUTHOR

Project contributors.

# COPYRIGHT

Copyright 2026 Dakota James Owen Keeler. SPDX-License-Identifier: GPL-2.0-or-later.

# AVAILABILITY

Source code: https://github.com/BearzRobotics/dksh

# VERSION

This manual describes dksh 0.16.0-alpha.7 and description format version 1.
