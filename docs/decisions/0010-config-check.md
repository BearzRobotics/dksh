# 0010: dksh config check

Status: accepted (the maintainer asked for it and for `--fix`, 2026-12-20).

## Problem

A file dksh loads at start can be wrong in ways that show only when a shell starts: a startup file written for an
older dksh (`split`, which is now `text.split`) printed errors at every new shell on a test machine, and nothing
told its owner which file, or that a one-word rename mends it. The system files are not changed by a package
update (a package leaves `NAME.new`), so they age.

## Decisions

1. **One command, in the group that already owns the settings**: `dksh config check`. No new top-level command.
2. **It runs nothing.** The files are parsed and resolved as `dksh -n` does; a startup file's commands never run.
3. **Which files**: the ones `repl.zig` reads, in its order, and the `*.dksh` files of `profile.d` and `dkshrc.d`
   beside the system and user files, labeled as read only if a startup file sources them (dksh does not read them
   by itself). A file that is not there is a note, not a problem.
4. **What is a problem**: it does not read or parse (an error); the resolver's errors (an error) and warnings (a
   warning); `config.toml` that `dksh config` refuses (an error); a file that everybody can write, or that
   belongs to a user other than the caller or root (a warning, because it runs with the caller's rights); a file
   writable by its group is said too, since on a shared system that may be wanted.
5. **Exit status** 1 when a file has an error, otherwise 0.
6. **`--fix` does only what is mechanical and reversible.** It renames moved functions by calling the same
   migration as `dksh fmt --migrate` (one way to do a thing), after saving the old text to `NAME.bak`; it never
   overwrites an existing `.bak` and says so. It removes the world-write bit of a file the caller owns. It does not
   rewrite a file from a template, change a setting, or touch what does not parse.

## Not done

Following `source` calls to files outside those folders (a path built at run time cannot be known without running
the file). Updating a system file from the packaged `NAME.new`.

## Tests

`tests/spec/config_check.dksh`: nothing present, a startup file with a moved function, a setting that is not
allowed, a file that does not parse, that nothing is run, `--fix` and its backup, a second `--fix`, a
world-writable file, and a flag that does not exist.
