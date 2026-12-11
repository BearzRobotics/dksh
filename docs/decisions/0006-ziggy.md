# 0006: Ziggy as dksh values

2026-12-10.

[Ziggy](https://ziggy-lang.io) (version 0.1.0 of the language, still alpha: its own
site says the syntax is not fully defined) is a data format with structs,
dictionaries, arrays, text, numbers, enums and unions. The reader is in dksh
(`src/ziggy.zig`) and follows the railroad diagrams of the site.

Reading:

| Ziggy | dksh |
|---|---|
| `.{ .k = v }` (struct) and `{ "k": v }` (dictionary) | a map, key order kept |
| `[a, b]` | an array |
| `"text"`, `\\` multiline text | a string; bytes are kept as they are, even when not UTF-8 |
| integer (`1_000`, `0xff`, `0o7`, `0b1`) | an int; above 64 bits is an error |
| float (`1.5e3`, `nan`, `inf`, `-inf`) | a float |
| `true`, `false`, `null` | the same |
| enum `.name` | the string `"name"` |
| union `.name(v)` | the map `{name: v}` |

The document may be one value or `.key = value,` fields without braces. An
empty document and a key written twice are errors. Comments are `//`.

Why enums and unions are plain strings and maps: Ziggy's tags mean something to
a schema, and dksh has no schema. `pkg.license.spdx` and `step.do == "clear_chat"`
read naturally, and nothing is invented that a script would have to know about.

What does not survive reading and writing again:

- Struct and dictionary are the same in dksh. `ziggy.stringify` writes
  dictionaries by default, and structs with `{structs: true}` when every key is a
  name. It never has to guess: the choice is the caller's.
- An enum read as `"name"` is written back as text `"name"`, and a union as a
  one-key dictionary. A dksh `enum` value is written as `.name`. A file that a
  schema checks, with enums and unions in it, should not be rewritten by
  `ziggy.save`; it replaces the whole file and drops the comments.
- Comments are lost on writing, as with JSON.
- The multiline form is read, never written.

Limits: 200 levels of nesting (also for a value that contains itself).
