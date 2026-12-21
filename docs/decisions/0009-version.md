# 0009: the version, for scripts and for the tree

Status: accepted (the maintainer, 2026-12-20).

## Problem

A script could not ask which dksh ran it. `dksh --version` printed the number, and nothing inside the language
could read it. The installed alpha.5 and a development build with new functions both said `0.16.0-alpha.5`, so a
program that needs a newer function (unixquest, for the `pty` group) could not tell them apart, and could only
fail halfway with "no such function".

## Decisions

1. **`sys.version()`** gives `{major, minor, patch, pre, text}`.
2. **`sys.requires(v)`** raises an `Error` ("this script needs dksh v or newer, this is dksh x") when dksh is
   older than `v`, and returns `null` otherwise. One way to ask; no comparison operators on versions, no list of
   all versions in the binary (`CHANGELOG.md` is that list).
3. **Order** is semantic versioning's: the numbers, then a pre-release before its release, then the pre-release
   parts one by one (numbers as numbers and before words). So `alpha.5 < alpha.10 < beta.1 < rc.1 < release`.
   A text that is not `MAJOR.MINOR.PATCH[-pre]` (a `v` prefix, a missing part, a leading zero, a build suffix) is
   an error that says what to write.
4. **Policy for the tree.** `build.zig.zon` holds the version of what is being built. When the first change after a
   release is made, the same change moves it to the next version: the next `alpha.N`, or `rc.1` when the maintainer
   says the alphas are over, or the next release number after the last rc. The `## Unreleased` section of
   `CHANGELOG.md` is that version's notes; the release turns its heading into the version and the date. Releasing
   adds no version change then, only the date. A build between two releases therefore never reports the number of a
   release that does not contain it, which is what `sys.requires` relies on.
5. A script that uses a function written after alpha.5 asks for the release that has it
   (`sys.requires("0.16.0-alpha.6")`); an older dksh has no `sys.requires` and says "unknown function", which is the
   truthful message for it.

## Tests

Unit tests in `src/version.zig` (the order of the specification's own example list, bad texts); the help examples
run both functions; the manual pages and `--version` take the number from `build.zig.zon`.
