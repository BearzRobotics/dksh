# Calling C libraries: `ffi`

`ffi` calls functions of C shared libraries from a script.

```dksh
var m = ffi.open("libm.so.6")
var pow = ffi.fn(m, "pow", "f64", ["f64", "f64"])
print("${pow(2, 10)}\n")
```

```output
1024.0
```

## Why this runs in a separate program

dksh is a single static program with no C library in it (see
[philosophy.md](philosophy.md)). That is what lets it start on a system with no
libraries, and it is also why dksh cannot load a shared library itself: loading
one needs the C library's dynamic loader, and a static program has none. (A
static musl program has a stub that answers "Dynamic loading not supported".)

So the calls are made by a second program, `dksh-ffi`, which is linked to the C
library and to libffi. dksh starts it the first time a script uses `ffi` and
talks to it over a socket pair. There are three reasons to keep it apart, beyond
the first:

- **A crash stays in the helper.** A C library that crashes, or a pointer that
  is wrong, kills `dksh-ffi` and nothing else. dksh reports the signal, and the
  next call starts a fresh helper. A script that calls C code in its own process
  would take the shell with it.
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
| `ffi.open(path)` | a library; `""` is the C library the helper has already |
| `ffi.fn(lib, "name", ret, args, options)` | a function of that library, called like any function |
| `ffi.alloc(n)`, `ffi.free(ptr)` | `n` zeroed bytes in the helper, and their address |
| `ffi.read(ptr, n)`, `ffi.write(ptr, bytes)` | bytes at an address |
| `ffi.errno()` | C `errno` after the last call |
| `ffi.close()` | stop the helper |

**Types** are names: `void` (a result only), `i8 u8 i16 u16 i32 u32 i64 u64`,
`f32 f64`, `ptr` (an address, an int), and `cstr` (a string: passed as a C string,
or, as a result, copied out; `null` is a null pointer). A call with the wrong number of
arguments, or a value that does not fit its type, is an error before anything
is called. A function that takes a variable number of arguments, such as
`snprintf`, is declared with all the types it is called with and
`{fixed: n}`, the number of named arguments.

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
wrong number of arguments or a wrong type are errors you can catch. A library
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

**Structures.** C structures are bytes in memory: lay them out with `bytes.pack`,
or a `struct` and its `pack` and `unpack`, write them with `ffi.write`, pass the
address, and read the result back with `ffi.read`.

A `struct` makes the layout readable. Here C copies 8 bytes with `memcpy`, and
the result is read back as the struct it was:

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

## Installing the helper

`zig build` builds `dksh-ffi` beside `dksh` (`zig build -Dffi=false` leaves it
out). It builds libffi from source, so the first build fetches that source. dksh
looks for the helper beside itself, then in `/usr/libexec/dksh`,
`/usr/lib/dksh`, `/usr/local/libexec/dksh`, `/usr/bin` and `/usr/local/bin`; the
variable `DKSH_FFI` names it directly. Without it, `ffi` says so and nothing
else is affected.

The helper is always a **dynamic** program, because a static one cannot
`dlopen`, and it must be built for the C library of the system it runs on. A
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
