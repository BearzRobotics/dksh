# Calling C libraries: `ffi`

A **shared library** is a file of ready-made code, mostly written in the
language C, that programs borrow functions from. `libm.so.6`, for example,
holds mathematics. `ffi` (short for "foreign function interface") lets a script
call those functions. Most scripts never need it: look for a built-in function
or a program first.

There are three steps: open a library, say which function you want and what it
takes and gives back, then call it like any function.

```dksh
var m = ffi.open("libm.so.6")
var pow = ffi.fn(m, "pow", "f64", ["f64", "f64"])
print("${pow(2, 10)}\n")
```

```output
1024.0
```

Reading it line by line:

- `ffi.open("libm.so.6")` loads the library. The result, `m`, stands for it.
- `ffi.fn(...)` picks one function out of the library. Its arguments are:
  - `m`, the library to look in;
  - `"pow"`, the function's name in that library;
  - `"f64"`, the type of what it gives back (a number with a fraction);
  - `["f64", "f64"]`, the types of what it takes, here two such numbers.
- `pow(2, 10)` calls it: 2 to the power of 10.

C does not record what a function takes, so you have to say it, from the
library's documentation. A wrong description can crash the helper program that
does the calls (described next).

## Why this runs in a separate program

dksh is a single **static** program: everything it needs is inside the one
file, and it contains no C library (see [philosophy.md](philosophy.md)). That is what lets it start on a system with no
libraries, and it is also why dksh cannot load a shared library itself: loading
one needs the C library's dynamic loader, and a static program has none. (A
static musl program has a stub that answers "Dynamic loading not supported".)

So the calls are made by a second program, `dksh-ffi`, which is linked to the C
library and to libffi (a library for calling functions whose types are only
known while the program runs). This second program is the **helper**. dksh
starts it the first time a script uses `ffi` and talks to it over a socket pair
(a private two-way connection between two programs). There are three reasons to keep it apart, beyond
the first:

- **A crash stays in the helper.** A C library that crashes, or a pointer that
  is wrong, kills `dksh-ffi` and nothing else. dksh reports the signal and asks
  you to call `ffi.close()` before anything else (see [When the helper stops](#when-the-helper-stops-and-which-helper-it-is)).
  A script that calls C code in its own process would take the shell with it.
- **The shell stays small and static.** A system that never uses `ffi` loses
  nothing: no helper runs, and the library is not loaded.
- **The same on every system.** The functions below are the same on Linux, and
  on the BSDs and macOS, where dksh may later call the system library directly:
  a script does not change.

The cost: each call is a message to another process, so a call takes tens of
microseconds, not nanoseconds. `ffi` is for calling a library, not for a loop of
a million calls. The helper and its libraries are gone when `ffi.close()` is
called, or when dksh exits.

## The functions

| Call | Result |
|---|---|
| `ffi.open(path)` | an `ffi.Library`; `""` is the C library the helper has already |
| `ffi.fn(lib, "name", ret, args, options)` | a function of that library, called like any function |
| `ffi.alloc(n)`, `ffi.free(p)` | `n` zeroed bytes in the helper, and an `ffi.Pointer` to them |
| `ffi.read(p, n)`, `ffi.write(p, bytes)` | bytes at a pointer |
| `ffi.errno()` | C `errno` after the last call |
| `ffi.close()` | stop the helper; also what to call after it crashed |
| `Struct.at(p, layout)` | a struct whose fields stay in C memory (see [Views](#views-a-struct-that-stays-in-c-memory)) |

A **pointer** is the address of a place in memory. C functions often take one,
to read data from or to write an answer into.

**Types** are written as text:

| Type | Means |
|---|---|
| `void` | nothing; only as the result, which is then `null` |
| `i8` `i16` `i32` `i64` | a whole number that may be negative, in 8, 16, 32 or 64 bits |
| `u8` `u16` `u32` `u64` | a whole number that is never negative, in that many bits |
| `f32` `f64` | a number with a fraction |
| `cstr` | text. A string you pass becomes a C string; a result is copied into a dksh string. `null` is a null pointer |
| `ptr` | an `ffi.Pointer`, or `null` for C's `NULL` ("points nowhere") |

A call with the wrong number of arguments, or a value that does not fit its
type, is an error before anything is called. (A whole number fits when no bits
are lost, read either as signed or as unsigned: a `u32` takes -1, and an `i32`
takes `0xFFFFFFFF`.)

Some C functions take a variable number of arguments, such as `snprintf`, which
fills a buffer with formatted text. Declare such a function with all the types
you are going to pass, and add the option `{fixed: n}`: `n` is how many of them
are the function's named, always present, arguments. For `snprintf` those are
three: the buffer, its size and the format.

```dksh
var c = ffi.open("libc.so.6")
var snprintf = ffi.fn(c, "snprintf", "i32", ["ptr", "u64", "cstr", "i32", "f64"], {fixed: 3})
var buf = ffi.alloc(32)
snprintf(buf, 32, "%d-%.1f", 42, 2.5)
print("${ffi.read(buf, 6)}\n")
ffi.free(buf)
```

```output
42-2.5
```

In that example `ffi.alloc(32)` reserves 32 bytes of memory (they start as
zero) and gives a pointer to them, `snprintf` writes into them,
`ffi.read(buf, 6)` copies 6 bytes back into a string, and `ffi.free(buf)` gives
the memory back.

**Text and numbers.** A `cstr` argument is a string; `strlen` counts bytes, so
`"héllo"` is 6. A result of `f64` or `f32` is a float even when it is whole.

```dksh
var c = ffi.open("libc.so.6")
var strlen = ffi.fn(c, "strlen", "u64", ["cstr"])
var abs = ffi.fn(c, "abs", "i32", ["i32"])
print("${strlen("héllo")} ${abs(-5)}\n")
```

```output
6 5
```

**Errors.** A library that cannot be opened, a function that is not there, the
wrong number of arguments or a wrong type are errors you can catch with `try`. A library
that crashes stops only the helper:

```dksh
var c = ffi.open("libc.so.6")
try {
	ffi.open("libnothing.so")
} catch (e) {
	print("no library\n")
}
var abort = ffi.fn(c, "abort", "void")
try {
	abort()
} catch (e) {
	print("the helper crashed, dksh did not\n")
}
ffi.close()
```

```output
no library
the helper crashed, dksh did not
```

**Structures.** A C structure is several values side by side in memory. To give
one to a function: turn your values into bytes (with `bytes.pack`, or a
`struct` and its `pack`), write them with `ffi.write`, pass the pointer, and read
the result back with `ffi.read` (and `unpack`).

The text `"<ii"` below is the **layout**: it says how the bytes are arranged.
`<` means the smallest byte comes first, and each `i` is one 32-bit whole
number. See `help bytes.pack` for all the codes.

A `struct` makes the layout readable. Here C copies 8 bytes with `memcpy`, and
the result is read back as the struct it was (to work on a struct in place, see
[Views](#views-a-struct-that-stays-in-c-memory)):

```dksh
struct Pair {
	a: int
	b: int
}

var c = ffi.open("libc.so.6")
var memcpy = ffi.fn(c, "memcpy", "ptr", ["ptr", "ptr", "u64"])
var from = ffi.alloc(8)
var to = ffi.alloc(8)
ffi.write(from, Pair(7, 9).pack("<ii"))
memcpy(to, from, 8)
print("${Pair.unpack("<ii", ffi.read(to, 8))}\n")
ffi.free(from)
ffi.free(to)
```

```output
Pair {a: 7, b: 9}
```

## Pointers, and what outlives the helper

Two different problems, two different answers. This section is the first.

**The problem: a stale handle.** Everything C gives you lives in the helper
program: a library you opened, a function you made, memory you allocated. The
helper can stop (you call `ffi.close()`, or a library crashes it) and a new one
can start. The new helper holds none of it, but a number that meant "library 0"
or "address 0x5581..." in the old one would mean something else, or nothing, in
the new one. Using it could read or write the wrong memory.

**The answer: values that remember their helper.** `ffi.open` gives an
`ffi.Library`, `ffi.fn` a function, `ffi.alloc` (and any C function that returns
`ptr`) an `ffi.Pointer`. Each remembers which run of the helper it came from (its
`generation`). Using one after that helper has stopped is an error that says so,
and nothing is touched:

```dksh
var c = ffi.open("libc.so.6")
var p = ffi.alloc(4)
ffi.close()
var c2 = ffi.open("libc.so.6")
try {
	ffi.read(p, 4)
} catch (e) {
	print("${e.message}\n")
}
ffi.close()
```

```output
ffi: this pointer is from an earlier session of the helper program
```

An `ffi.Pointer` is a `struct` with the fields `address` and `generation`, and
these methods:

| | |
|---|---|
| `p.offset(n)` | the pointer `n` bytes further (there is no `p + n`) |
| `p.read(n)`, `p.write(bytes)` | the same as `ffi.read(p, n)` and `ffi.write(p, bytes)` |
| `p == q` | the same address in the same session |

A `Pointer` is not a number, so an address is never taken for one by accident,
and there is no limit on how wide an address may be. C's `NULL` is `null`: a
function that returns `NULL` gives `null`, and `null` given to a `ptr` argument
is `NULL`. A number given to a `ptr` argument is an error. `ffi.free(null)` is
allowed, as `free(NULL)` is in C.

## When the helper stops, and which helper it is

This section is the second problem: the helper itself.

**A crash is reported, and never hidden.** A C library can crash (`abort`, a bad
pointer). Only the helper dies; dksh says so, with the signal if there was one:

```
ffi: the helper program stopped (status 134, a signal: the C library crashed); its
libraries, functions and memory are gone
```

The helper is **not started again by itself**. Every later `ffi` call, except
`ffi.close()`, is an error until you call `ffi.close()`, because a silent restart
would hide that your libraries and memory were lost. A call that was running when
the helper died is never repeated for you: it may have done part of its work. After
`ffi.close()` you open the libraries again, make the functions again and allocate
again. `ffi.close()` may be called any number of times, with or without a helper.

**The helper must be the right one.** dksh and `dksh-ffi` agree on a *protocol
number* before the first call; it changes only when a message between them
changes, not with a release of either. If they differ, or the program is not a
`dksh-ffi` at all, the call fails before anything else is done, and says which
file and which numbers:

```
ffi: /usr/libexec/dksh/dksh-ffi speaks protocol 2, and this dksh needs protocol 1
```

A helper that answers with something that is not a message, or stops in the middle
of one, is reported the same way; dksh never waits for it forever.

Where these are tested: `tests/ffi_safety.sh` (with the real helper, and with a
small stand-in program that misbehaves on purpose).

## Views: a struct that stays in C memory

Copying a struct (`unpack`, then `pack` and `write` back) is simple, and a round
trip to the helper costs the same for 4 bytes or 4 000. But when the struct is big
and you want a few of its fields, you do not want to copy all of it.
`Struct.at(pointer, layout)` is a **view**: a struct whose fields are read and
written where they lie, one field at a time. It takes the same layout as `unpack`
and `pack` (a layout with only the codes that give one value each):

```dksh
struct Rect {
	x: int
	y: int
	w: int
	h: int
}

var p = ffi.alloc(16)
ffi.write(p, bytes.pack("<4i", [10, 20, 30, 40]))
var r = Rect.at(p, "<4i")
print("${r.w}\n")        # reads 4 bytes, at offset 8
r.w = 300                 # writes 4 bytes there
print("${bytes.unpack("<4i", p.read(16))}\n")
var copy = r.read()       # all of it, as a plain Rect, in one message
copy.h = 99
r.write(copy)             # and all of it back
print("${r.h} ${r.pointer() == p}\n")
ffi.free(p)
```

```output
30
[10, 20, 300, 40]
99 true
```

| | |
|---|---|
| `r.field`, `r.field = v` | one field, read or written in C memory: one message each |
| `r.read()` | all of the fields, copied into a plain struct: one message |
| `r.write(s)` | all of the fields from a plain struct of the same kind: one message |
| `r.pointer()` | where the view lies |

**Copy or view?** Measured on a loaded machine, one message to the helper takes
about 55 microseconds, and moving the bytes costs about 0.2 microseconds each: a
copy of 64 bytes takes about 100 microseconds, of 512 bytes about 275, of 4 KB
about 1 millisecond. So a view (one message per field) is cheaper than a copy when
you want fewer than about 5 fields of a 512-byte struct, or fewer than about 18 of
a 4 KB one; for a small struct, or when you want most of the fields, copy it with
`r.read()` or `unpack`.

A view checks its pointer on every access, so a view of memory from a helper that
has stopped is an error, like a stale pointer. What a view does not do: it has no
fields to list (`r.read()` gives a struct that has), a table or a stage sees
nothing in it, and it cannot hold another struct (like `pack`, a layout is a flat
list of numbers and strings). Two views are equal when they have the same address
and layout.

## If it does not work

The messages you meet first, and what to do. Each is an error you can catch with `try`.

| Message | Cause and fix |
|---|---|
| `ffi: libnothing.so: cannot open shared object file: No such file or directory` | The library name is wrong or not installed. Give the name the loader knows (`libm.so.6`, not `libm`), or a full path. `ffi.open("")` is the C library. |
| `ffi: no function `nosuchfn` in that library` | The name is spelled differently in the library. List it with `nm -D /path/to/lib.so`. |
| `error[E0018]: pow() takes 2 argument(s), got 1` | The call has the wrong number of arguments for the types given to `ffi.fn`. |
| `ffi: the helper program stopped (status 134, ...)` | The C code crashed. Call `ffi.close()`, then open and declare everything again. |
| `ffi: ... speaks protocol 2, and this dksh needs protocol 1` | A `dksh-ffi` of another version was found. Install the one built with this dksh, or set `DKSH_FFI` to it. |
| the helper "could not be run" | Built for the wrong C library (glibc against musl); see Installing the helper. |

Run `dksh --version` and `ls $(dirname $(which dksh))` to see whether `dksh-ffi` is beside `dksh`.

## Installing the helper

Zig is the tool that builds dksh. `zig build` builds `dksh-ffi` beside `dksh` (`zig build -Dffi=false` leaves it
out). It builds libffi from source, so the first build fetches that source. dksh
looks for the helper beside itself, then in `/usr/libexec/dksh`,
`/usr/lib/dksh`, `/usr/local/libexec/dksh`, `/usr/bin` and `/usr/local/bin`. The
variable `DKSH_FFI` is tried first: `DKSH_FFI=/opt/x/dksh-ffi dksh script.dksh`
uses that file. If it names no file (a typo, a path that is gone), dksh says
nothing and goes on to the places above, so a wrong `DKSH_FFI` does not
stop `ffi` while a helper is installed in one of them. If no helper is found
anywhere, `ffi` says so (`ffi needs the helper program dksh-ffi, and it is not
installed`) and nothing else is affected.

The helper is always a **dynamic** program (one that loads libraries when it
starts), because a static one cannot `dlopen` (load a library while running), and it must be built for the C library of the system it runs on. A
helper built for glibc does not start on a musl system (the loader it names,
`/lib64/ld-linux-x86-64.so.2`, is not there), and the other way round. dksh
itself has no C library and runs anywhere, so only the helper has to match.
`zig build` uses the machine it runs on; to build for another, name the target
(it is dynamic musl, not static musl, and there is no static variant of the
helper):

```
zig build -Dffi-target=x86_64-linux-musl     # for a musl system such as FenrirOS
zig build -Dffi-target=x86_64-linux-gnu      # for a glibc system
```

A system that ships both static and dynamic musl needs the dynamic one: the
helper's loader is `/lib/ld-musl-x86_64.so.1`. If dksh reports that the helper
"could not be run", it was built for the wrong C library.

## The protocol

For anyone writing another helper: each message is a 4-byte little-endian length
and a JSON object, on file descriptor 3. The requests are `hello`, `open`,
`sym`, `call`, `alloc`, `free`, `read` and `write`; each gets one reply,
`{"ok": true, ...}` or `{"ok": false, "error": "..."}`. See `src/ffi/helper.zig`.

The first message, `hello`, is answered with
`{"ok": true, "implementation": "dksh-ffi", "protocol": 1, "version": "..."}`. dksh
needs `protocol` to be exactly the number it knows, and `version` is only for people.
