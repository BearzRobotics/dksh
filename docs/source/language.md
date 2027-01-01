# Language

## type
- kind: function
- usage: type(v)
- summary: The name of the type of v.

Common answers:
    int       a whole number          float     a number with a fraction
    string    text                    bool      true or false
    null      no value                array     a list, [1, 2, 3]
    map       {name: "Ann"}           fn        a function

### Arguments
    v   the value to ask about

### Returns
    The type's name, as text, such as "int", "string" or "null".
    An object of a class or struct gives its name, and an enum value the enum's name. Others include "regex", "module" and "group".

To ask where a command comes from, use `which`.

Other kinds you will meet: sequence (from a function that yields), datetime, class and enum.

### Example
```dksh
print("${type(1)} ${type("a")} ${type([])}\n")
```
```output
int string array
```

### Example: act on the kind of value you were given
```dksh
var price = "12"
if (type(price) == "string") {
    price = int(price)
}
print("${price + 1}\n")
```
```output
13
```

## int
- kind: function
- usage: int(v) | int(text, base)
- summary: Convert to an int.

Turn a value into a whole number, for example text a person typed, before doing arithmetic.

### Arguments
    v      text, float or bool to turn into a whole number; a whole number stays as it is
    text   with base: digits written in that base, without 0x, as text
    base   the base of those digits, 2 to 36

### Returns
    A whole number (int). What cannot be converted raises an error.

What v may be:
    text      "42", with optional - sign, spaces around it and _ between digits; 0x1f, 0o17 and 0b101 are base 16, 8 and 2
    float     the fraction is dropped: int(-3.9) is -3
    bool      true is 1 and false is 0
int("af", 16) is 175.

Text that is not a whole number stops the script with "cannot convert ... to int". This includes "3.5": use int(float("3.5")).

A float too big for 64 bits, nan and inf are errors. "1e3" is not an int: write int(float("1e3")).

### Example
```dksh
print("${int("41") + 1} ${int("0x1f")} ${int("af", 16)}\n")
```
```output
42 31 175
```

## float
- kind: function
- usage: float(v)
- summary: Convert to a float.

float turns a value into a number that can have a fraction (a floating-point number). Use it on text such as "2.5" before you do arithmetic, or to make a division keep its fraction.

### Arguments
    v   text holding a number ("2.5", or "1e3" for 1000), a whole number or a float

### Returns
    A float (a number that can have a fraction). What cannot be converted raises an error.

Spaces around the text are ignored. Anything else, such as true or "abc", stops the script with "cannot convert ... to float".

A float with nothing after the point still shows .0, such as 3.0.

### Example
```dksh
print("${float("2.5") + 1}\n")
```
```output
3.5
```

### Example: keep the fraction when dividing
```dksh
var total = 7
var people = 2
print("${total / people} ${float(total) / people}\n")
```
```output
3 3.5
```

## str
- kind: function
- usage: str(v)
- summary: The text form of v; calls toString() on an object.

str turns any value into text. Use it to join a number to other text with +, which does not mix text and numbers on its own.

### Arguments
    v   the value to turn into text

### Returns
    The text (a string).

Text stays as it is, a list looks like [1, 2], and no value looks like null. For an object of a class with a toString() method, str uses what that returns; otherwise you get <Name object>.
Inside a string, "${count} files" needs no str.

### Example
```dksh
var count = 5
print(str(count) + " files\n")
```
```output
5 files
```

## bool
- kind: function
- usage: bool(v)
- summary: false for null, false, 0, 0.0, "", [] and {}; otherwise true.

bool turns a value into true or false. Use it where a condition is needed: `if` accepts only a real true or false, so if (name) is an error while if (bool(name)) is not.

### Arguments
    v   the value to turn into true or false

### Returns
    true or false.

These give false:
    null, false, 0, 0.0, "" (empty text), [] (empty list), {} (empty map)
Everything else gives true, including the text "false" and "0".

### Example
```dksh
print("${bool("")} ${bool("x")}\n")
```
```output
false true
```

### Example: check that a list has something in it
```dksh
var files = []
if (bool(files)) {
    print("there is work to do\n")
} else {
    print("nothing to do\n")
}
```
```output
nothing to do
```

## isInstance
- kind: function
- usage: isInstance(obj, Class)
- summary: Is obj an instance of Class or of a subclass?

A class describes a kind of thing; an instance is one made from it. isInstance(obj, Class) is true when obj was made from Class or from a subclass (a class that extends it).

### Arguments
    obj     the value to ask about
    Class   the class, written without ()

### Returns
    true when obj was made from Class or from a class that extends it; otherwise false.

A value that is not an object gives false; a second argument that is not a class stops the script.
More: man dksh-language.

### Example
```dksh
class Animal {
}

class Dog extends Animal {
}

var rex = Dog()
var plain = Animal()
print("${isInstance(rex, Animal)} ${isInstance(plain, Dog)}\n")
```
```output
true false
```

## capture
- kind: form
- usage: capture(COMMAND)
- summary: Run a command and give out, err and status.

capture runs a command and keeps what it says, so your script can look at it. A failing command does not stop the script here.

### Arguments
    COMMAND   the command, typed as usual, without quotes around it

### Returns
    A map (a set of named values), here called r:
    r.out       what the command printed (standard output), as text, without its last newline
    r.err       its messages (standard error), as text, without its last newline
    r.status    its exit status, a whole number: 0 is success, 127 a command that was not found

The command may use |, && or ||.
Some programs answer with status 1 (grep found nothing); capture lets you read it. For only the output use $(cmd), for only the status status(cmd).

For a missing command, err holds the shell's own error message, which has several lines.

### Example
```dksh
var result = capture(ls no-such-folder)
if (result.status != 0) {
    print("could not list the folder\n")
}
```
```output
could not list the folder
```

## std
- kind: group
- usage: std.GROUP.NAME(...)
- summary: Every built-in group under one name: the way back to one a script hid.

Built-in functions come in groups, such as path, text and json: you write path.join(...). Those group names are not reserved, so a script may create a variable called path. From then on, path means your variable, and the group is hidden.

std holds every group under one name, so you can still reach a hidden one: std.path.join(a, b). Normally write just path.join; std. is only for when you have used the name yourself.

A variable that hides a group at the top of a file causes a warning; inside a function only `dksh -n` (check without running) mentions it.

### Example
```dksh
print("${std.path.join("home", "ann")}\n")
```
```output
home/ann
```

### Example: use a group after a variable took its name
```dksh
fn show() {
    var path = "/tmp"
    print("${std.path.join(path, "notes")}\n")
}

show()
```
```output
/tmp/notes
```

## ffi
- kind: group
- usage: ffi.NAME(...)
- summary: Call C libraries, through the helper program dksh-ffi.

A shared library is a file of ready-made code, mostly written in C, that programs can borrow functions from (libm.so.6 holds mathematics). ffi lets a script call those functions. Most scripts never need it: look for a built-in function or a program first.

The steps are: ffi.open to load a library, ffi.fn to say which function you want and what it takes and returns, then call it like any function. ffi.alloc, ffi.read, ffi.write and ffi.free work with memory, for functions that need it. See help ffi.NAME for each.

dksh has no C library and cannot load one, so a separate helper program, dksh-ffi, does the calls. If a C library crashes, only the helper stops; call ffi.close() and start again. See docs/ffi.md.

### Example
```dksh
var c = ffi.open("")
var strlen = ffi.fn(c, "strlen", "u64", ["cstr"])
print("${strlen("hello")}\n")
```
```output
5
```

## ffi.open
- kind: function
- usage: ffi.open(path)
- summary: Load a shared library.

Loads a shared library so that ffi.fn can take functions from it.

### Arguments
    path   the library's file name or full path; "" is the C library

### Returns
    An ffi.Library, to give to ffi.fn; its fields are path (the text you gave), handle and generation (which run of the helper).

path is the library's file name as the system knows it (libm.so.6, not just libm) or a full path. "" means the C library the helper already has, where common functions such as strlen live.

The library stays good until the helper stops or ffi.close() is called; after that, open it again. A library that cannot be found stops the script with the system's message, which you can catch with try.

### Example
```dksh
var m = ffi.open("libm.so.6")
print("${type(m)}\n")
```
```output
Library
```

### Example: handle a library that is not there
```dksh
try {
    ffi.open("libnothing.so")
} catch (e) {
    print("that library is not installed\n")
}
```
```output
that library is not installed
```

## ffi.fn
- kind: function
- usage: ffi.fn(lib, "name", ret, args = [], options = {})
- summary: A function of a library, to call like any function.

Make a library function usable from your script. C does not say what a function expects, so you must, and a wrong description can crash the helper.

### Arguments
    lib       from ffi.open
    "name"    the function's name, as text
    ret       the type it gives back, as text
    args      list of the types it takes (default [], none)
    options   a map of the setting below (default: none)

### Settings
    fixed     for a function taking a variable number of arguments: how many are the named ones; args then lists every type you will pass

Types, as text:
    void                nothing (only for ret)
    i8 i16 i32 i64      whole numbers with a sign
    u8 u16 u32 u64      without a sign
    f32 f64             numbers with a fraction
    cstr                text
    ptr                 a memory address (ffi.Pointer), or null
A wrong number or kind of arguments, or a missing function, is an error.

### Returns
    A function (type "fn"). Calling it takes one value for each type in args and gives what ret says:
    a whole number for i8 to u64, a float for f32 and f64, text for cstr (null for no text), an ffi.Pointer for ptr (null for the address 0), null for void.

### Example
```dksh
var m = ffi.open("libm.so.6")
var pow = ffi.fn(m, "pow", "f64", ["f64", "f64"])
print("${pow(2, 10)}\n")
```
```output
1024.0
```

## ffi.alloc
- kind: function
- usage: ffi.alloc(n)
- summary: n zeroed bytes in the helper; an ffi.Pointer to them.

Some C functions want a place in memory to put their answer. ffi.alloc reserves one.

### Arguments
    n   how many bytes to reserve, up to 1 GiB

### Returns
    An ffi.Pointer to the bytes, with fields address and generation (which run of the helper). null if the helper gives no address.

They start as zero. The memory is in the helper program, not in your script.

An ffi.Pointer has methods: with var pointer = ffi.alloc(8), the word before the dot is your variable.
    pointer.offset(n)      points n bytes further on
    pointer.read(n)        the same as ffi.read
    pointer.write(bytes)   the same as ffi.write

Free it with ffi.free. A pointer from a helper that has stopped or been closed is refused.

### Example
```dksh
var pointer = ffi.alloc(4)
pointer.write("hi")
print("${pointer.read(2)}\n")
ffi.free(pointer)
```
```output
hi
```

## ffi.free
- kind: function
- usage: ffi.free(ptr)
- summary: Free memory from ffi.alloc (null is allowed).

Gives back memory that ffi.alloc reserved. Anything that is not an ffi.Pointer or null is an error.

### Arguments
    ptr   the ffi.Pointer to give back; null does nothing

### Returns
    Nothing (null).

Free each pointer once and do not use it afterwards: dksh does not check this, and C code may crash the helper.
More: man dksh-language.

### Example
```dksh
var p = ffi.alloc(8)
ffi.free(p)
print("freed\n")
```
```output
freed
```

### Example: free the memory even if something goes wrong
```dksh
fn measure() {
    var p = ffi.alloc(16)
    defer ffi.free(p)
    p.write("hello")
    return ffi.read(p, 5)
}

print("${measure()}\n")
```
```output
hello
```

## ffi.read
- kind: function
- usage: ffi.read(ptr, n)
- summary: n bytes at an address, as a byte string.

Copies bytes out of the helper's memory so your script can use them.

### Arguments
    ptr   where to start: an ffi.Pointer
    n     how many bytes, up to 64 MiB

### Returns
    Text (a byte string) holding exactly those n bytes, zeros included.

dksh does not know how big the memory is, so do not read more than was allocated: that gives garbage or crashes the helper.

### Example
```dksh
var p = ffi.alloc(4)
ffi.write(p, "abcd")
print("${ffi.read(p, 4)}\n")
ffi.free(p)
```
```output
abcd
```

### Example: read a number that was stored as bytes
```dksh
var p = ffi.alloc(4)
ffi.write(p, bytes.pack("<i", [1000]))
var numbers = bytes.unpack("<i", ffi.read(p, 4))
print("${numbers}\n")
ffi.free(p)
```
```output
[1000]
```

## ffi.write
- kind: function
- usage: ffi.write(ptr, bytes)
- summary: Bytes at an address.

Copies bytes into the helper's memory, so that a C function can read them.

### Arguments
    ptr     the ffi.Pointer to start at
    bytes   the bytes to copy there

### Returns
    Nothing (null).

bytes is the text (or byte string); nothing is added after it, not even the zero byte that marks the end of a C string. (Memory from ffi.alloc is already zero.) To write numbers, make the bytes with bytes.pack.

Do not write more than was allocated: dksh does not check, and it may crash the helper.

### Example
```dksh
var p = ffi.alloc(2)
ffi.write(p, "hi")
print("${ffi.read(p, 2)}\n")
ffi.free(p)
```
```output
hi
```

## ffi.errno
- kind: function
- usage: ffi.errno()
- summary: C errno after the last call.

When a C function fails, it usually returns -1 or null and records why as a number called errno. ffi.errno() asks for that number, for the last call of a function made with ffi.fn. Look up what it means in `man errno`.

Only look at it right after a call that reported failure: a call that worked may leave any value there.

### Returns
    The number, a whole number; 0 before any call.

### Example
```dksh
var c = ffi.open("")
var close = ffi.fn(c, "close", "i32", ["i32"])
var result = close(999)
print("${result} ${ffi.errno() > 0}\n")
```
```output
-1 true
```

## ffi.close
- kind: function
- usage: ffi.close()
- summary: Stop the helper program; its libraries, functions and pointers go. Also what to call after a crash.

Stop the helper program that does the C calls. All its libraries, functions and pointers are gone; open and declare them again if needed.

Call it when you are done, or after a crash: dksh does not restart the helper by itself, and every other ffi call fails until you close. Calling it when nothing runs does no harm.

### Returns
    Nothing (null).

### Example
```dksh
ffi.close()
print("ok\n")
```
```output
ok
```

## math
- kind: group
- usage: math.NAME(...)
- summary: Functions for working with numbers.

The math group holds functions that work with numbers: rounding, the smallest and largest, random numbers, roots and powers, angles, statistics over a list, and constants such as math.pi.

You write math. and then the name, such as math.max(3, 9). For plain arithmetic you do not need it: use + - * / and % (the remainder). See help math.NAME for one function.

### Example
```dksh
var scores = [70, 95, 82]
print("${math.max(scores)} ${math.sum(scores)}\n")
```
```output
95 247
```

## math.min
- kind: function
- usage: math.min(a, b, ...) | math.min(array)
- summary: The smallest of several values.

Finds the smallest of several values. Give the numbers one by one, math.min(a, b, ...), or give one list, math.min(prices). Text works too and is compared character by character. Do not mix a list with single values, or text with numbers. An empty list is an error. If any value is nan ("not a number"), so is
the answer.

### Arguments
    a       the first value
    b       the second value; more may follow
    array   or, instead of a and b, one list of values

### Returns
    The smallest value itself, unchanged (a whole number stays whole). With a nan among them, nan.

The values are numbers, text or dates and times, not mixed. true, false, null and lists are errors.

### Example
```dksh
print("${math.min(3, 1, 2)}\n")
```
```output
1
```

### Example: the smallest item of a list
```dksh
var prices = [8.5, 3, 12]
print("${math.min(prices)}\n")
```
```output
3
```

## math.max
- kind: function
- usage: math.max(a, b, ...) | math.max(array)
- summary: The largest of several values.

Finds the largest of several values. Give the numbers one by one, math.max(a, b, ...), or give one list, math.max(scores). Text works too and is compared character by character. Do not mix a list with single values, or text with numbers. An empty list is an error. If any value is nan ("not a number"), so is
the answer.

### Arguments
    a       the first value
    b       the second value; more may follow
    array   or, instead of a and b, one list of values

### Returns
    The largest value itself, unchanged (a whole number stays whole). With a nan among them, nan.

### Example
```dksh
print("${math.max([3, 9, 2])}\n")
```
```output
9
```

### Example: never go below zero
```dksh
var left = 5 - 8
print("${math.max(left, 0)}\n")
```
```output
0
```

## math.abs
- kind: function
- usage: math.abs(n)
- summary: Absolute value.

The absolute value is n without its minus sign, so how far it is from zero. Handy for the difference between two numbers when you do not care which is bigger.

### Arguments
    n   a whole number or float

### Returns
    The number without its minus sign: a whole number for a whole number, a float for a float.

### Example
```dksh
print("${math.abs(-4)}\n")
```
```output
4
```

### Example: how far apart two numbers are
```dksh
var expected = 10
var actual = 13
print("off by ${math.abs(expected - actual)}\n")
```
```output
off by 3
```

## math.floor
- kind: function
- usage: math.floor(x)
- summary: Round down to an int.

Rounds down to a whole number: toward the smaller number, so 2.7 gives 2 and -2.5 gives -3. A whole number stays as it is. To just cut off the fraction use math.trunc.

### Arguments
    x   the number to round down

### Returns
    A whole number (int).

A float too big for 64 bits, nan and inf are errors.

### Example
```dksh
print("${math.floor(2.7)}\n")
```
```output
2
```

### Example: negative numbers round downwards
```dksh
print("${math.floor(-2.5)}\n")
```
```output
-3
```

## math.ceil
- kind: function
- usage: math.ceil(x)
- summary: Round up to an int.

Rounds up to a whole number: toward the larger number, so 2.2 gives 3 and -2.5 gives -2. A whole number stays as it is. Use it to ask how many boxes are needed.

### Arguments
    x   the number to round up

### Returns
    A whole number (int).

A float too big for 64 bits, nan and inf are errors.

### Example
```dksh
print("${math.ceil(2.2)}\n")
```
```output
3
```

### Example: how many pages are needed
```dksh
var items = 25
var perPage = 10
print("${math.ceil(float(items) / perPage)} pages\n")
```
```output
3 pages
```

## math.round
- kind: function
- usage: math.round(x, digits = 0)
- summary: Round to the nearest whole number or digit.

Rounds to the nearest number. A half goes away from zero: 2.5 gives 3 and -2.5 gives -3.

### Arguments
    x        the number to round
    digits   decimals to keep, -15 to 15 (default 0); below 0 rounds to tens, hundreds and so on

### Returns
    With digits 0: the nearest whole number (int).
    With digits above 0: a float rounded to that many decimals, math.round(3.14159, 2) is 3.14; a whole number x stays as it is.
    With digits below 0: a whole number rounded to that power of ten, math.round(1234, -2) is 1200.

A float too big for 64 bits, nan and inf are errors.

### Example
```dksh
print("${math.round(2.5)}\n")
```
```output
3
```

### Example: choose how many digits to keep
```dksh
print("${math.round(3.14159, 2)} ${math.round(1234, -2)}\n")
```
```output
3.14 1200
```

## math.random
- kind: function
- usage: math.random() | math.random(n) | math.random(a, b)
- summary: A random float below 1, or an int below n or b.

Picks a random number: unpredictable, different each time.

### Arguments
    n   numbers are from 0 up to, not including, n; above 0. With no argument at all, a float below 1 is picked
    a   the lowest number that can come
    b   the number to stay below; above a

### Returns
    math.random(): a float from 0 up to, but not including, 1.
    math.random(n): a whole number from 0 up to, but not including, n.
    math.random(a, b): a whole number from a up to, but not including, b.

So a six-sided die is math.random(1, 7). To get the same numbers again, see math.seed.

### Example
```dksh
var die = math.random(1, 7)
print("${die >= 1 && die <= 6}\n")
```
```output
true
```

### Example: pick one item of a list
```dksh
var names = ["Ann", "Bob", "Cy"]
var winner = names[math.random(len(names))]
print("${winner in names}\n")
```
```output
true
```

## math.hex
- kind: function
- usage: math.hex(n, bits = null)
- summary: A whole number written in hexadecimal.

Writes a whole number in hexadecimal (base 16, digits 0-9 and a-f).

### Arguments
    n      the whole number to write
    bits   width, 1 to 64 (default null: none): pads with zeros and shows a negative number as the computer stores it (two's complement)

### Returns
    Text starting with 0x, such as "0xaf".

Without bits, a negative number just gets a minus sign. A number that does not fit in bits is an error.

To go the other way, use int("0xff").

### Example
```dksh
print("${math.hex(175)}\n")
```
```output
0xaf
```

### Example: a fixed width, and a negative number
```dksh
print("${math.hex(255, 16)} ${math.hex(-1, 8)}\n")
```
```output
0x00ff 0xff
```

## math.oct
- kind: function
- usage: math.oct(n, bits = null)
- summary: A whole number written in octal.

Writes a whole number in octal (base 8, digits 0-7). File permissions are often written this way.

### Arguments
    n      the whole number to write
    bits   width, 1 to 64 (default null: none): pads to it and shows a negative number as the computer stores it (two's complement)

### Returns
    Text starting with 0o, such as "0o755".

A number that does not fit is an error.

### Example
```dksh
print("${math.oct(175)}\n")
```
```output
0o257
```

### Example: file permissions
```dksh
print("${math.oct(493)}\n")
```
```output
0o755
```

## math.bin
- kind: function
- usage: math.bin(n, bits = null)
- summary: A whole number written in binary.

Writes a whole number in binary (only 0 and 1). Useful for looking at the individual bits.

### Arguments
    n      the whole number to write
    bits   width, 1 to 64 (default null: none): pads to it and shows a negative number as the computer stores it (two's complement)

### Returns
    Text starting with 0b, such as "0b101".

A number that does not fit is an error.

### Example
```dksh
print("${math.bin(5)}\n")
```
```output
0b101
```

### Example: show all eight bits
```dksh
print("${math.bin(5, 8)} ${math.bin(-1, 8)}\n")
```
```output
0b00000101 0b11111111
```

## math.sqrt
- kind: function
- usage: math.sqrt(x)
- summary: The square root, as a float.

The square root: the number that multiplied by itself gives x. A negative x stops the script with an error (not NaN, "not a number").

### Arguments
    x   a number, 0 or more

### Returns
    A float.

### Example
```dksh
print("${math.sqrt(16)}\n")
```
```output
4.0
```

## math.pow
- kind: function
- usage: math.pow(base, exponent)
- summary: base to the power exponent.

base multiplied by itself exponent times: math.pow(2, 3) is 2 * 2 * 2. dksh has no ** operator, so use this.

### Arguments
    base       the number to multiply
    exponent   how many times

### Returns
    A whole number when both are whole numbers and exponent is 0 or more (one too large for 64 bits is an error).
    A float otherwise, such as with a negative exponent or a fraction.


A negative base with a fraction as exponent, 0 with a negative exponent, and a result too big for a float are errors.

### Example
```dksh
print("${math.pow(2, 10)}\n")
```
```output
1024
```

### Example: negative and fraction exponents give a float
```dksh
print("${math.pow(2, -1)} ${math.pow(9, 0.5)}\n")
```
```output
0.5 3.0
```

## math.sin
- kind: function
- usage: math.sin(x)
- summary: The sine of an angle in radians.

The sine of angle x, a ratio used with triangles and waves. x is in radians, not degrees: a full turn is math.tau radians. To convert degrees, multiply by math.pi / 180.

### Arguments
    x   an angle in radians

### Returns
    A float from -1 to 1.

### Example
```dksh
print("${math.sin(0)}\n")
```
```output
0.0
```

### Example: an angle given in degrees
```dksh
var degrees = 90
print("${math.sin(degrees * math.pi / 180)}\n")
```
```output
1.0
```

## math.cos
- kind: function
- usage: math.cos(x)
- summary: The cosine of an angle in radians.

The cosine of angle x, a ratio used with triangles and circles. x is in radians, not degrees: a full turn is math.tau radians. To convert degrees, multiply by math.pi / 180.

### Arguments
    x   an angle in radians

### Returns
    A float from -1 to 1.

### Example
```dksh
print("${math.cos(0)}\n")
```
```output
1.0
```

### Example: an angle given in degrees
```dksh
var degrees = 180
print("${math.cos(degrees * math.pi / 180)}\n")
```
```output
-1.0
```

## math.tan
- kind: function
- usage: math.tan(x)
- summary: The tangent of an angle in radians.

The tangent of angle x: the slope of a line at that angle. x is in radians, not degrees: a full turn is math.tau radians. To convert degrees, multiply by math.pi / 180. Because floats are not exact, 45 degrees may give 0.999... rather than 1; use math.round to tidy it.

### Arguments
    x   an angle in radians

### Returns
    A float.

### Example
```dksh
print("${math.tan(0)}\n")
```
```output
0.0
```

### Example: an angle given in degrees, rounded
```dksh
var slope = math.tan(45 * math.pi / 180)
print("${math.round(slope, 6)}\n")
```
```output
1.0
```

## math.asin
- kind: function
- usage: math.asin(x)
- summary: The angle in radians whose sine is x (x from -1 to 1).

The reverse of math.sin: the angle whose sine is x. Multiply by 180 / math.pi to get degrees.

### Arguments
    x   a number from -1 to 1; anything else is an error

### Returns
    A float: the angle in radians, from -pi / 2 to pi / 2.

### Example
```dksh
print("${math.asin(1) == math.pi / 2}\n")
```
```output
true
```

### Example: get the answer in degrees
```dksh
var degrees = math.asin(0.5) * 180 / math.pi
print("${math.round(degrees)}\n")
```
```output
30
```

## math.acos
- kind: function
- usage: math.acos(x)
- summary: The angle in radians whose cosine is x (x from -1 to 1).

The reverse of math.cos: the angle whose cosine is x. Multiply by 180 / math.pi to get degrees.

### Arguments
    x   a number from -1 to 1; anything else is an error

### Returns
    A float: the angle in radians, from 0 to pi.

### Example
```dksh
print("${math.acos(1)}\n")
```
```output
0.0
```

### Example: get the answer in degrees
```dksh
var degrees = math.acos(0.5) * 180 / math.pi
print("${math.round(degrees)}\n")
```
```output
60
```

## math.atan
- kind: function
- usage: math.atan(x)
- summary: The angle in radians whose tangent is x.

The reverse of math.tan: the angle whose tangent is x (the angle of a slope). Multiply by 180 / math.pi to get degrees. If you have the two sides (y and x), math.atan2 is better.

### Arguments
    x   the tangent of the angle wanted

### Returns
    A float: the angle in radians, between -pi / 2 and pi / 2.

### Example
```dksh
print("${math.atan(1) == math.pi / 4}\n")
```
```output
true
```

### Example: the angle of a slope in degrees
```dksh
var degrees = math.atan(1) * 180 / math.pi
print("${degrees}\n")
```
```output
45.0
```

## math.atan2
- kind: function
- usage: math.atan2(y, x)
- summary: The angle of the point (x, y), from -pi to pi.

The direction from the point (0, 0) to the point (x, y), as an angle. Note the order: y comes first. It works in all four directions, where math.atan(y / x) cannot tell opposite ones apart and fails when x is 0.

### Arguments
    y   the up distance; it comes first
    x   the across distance

### Returns
    A float: the angle in radians, from -pi to pi.

### Example
```dksh
print("${math.atan2(1, 1) == math.pi / 4}\n")
```
```output
true
```

### Example: a direction up and to the left, in degrees
```dksh
var degrees = math.atan2(1, -1) * 180 / math.pi
print("${degrees}\n")
```
```output
135.0
```

## math.hypot
- kind: function
- usage: math.hypot(a, b)
- summary: The length of the hypotenuse: sqrt(a*a + b*b).

The length of the longest side of a right-angled triangle whose other sides are a and b, sqrt(a*a + b*b). It is also the straight-line distance for moving a across and b up.

### Arguments
    a   one short side
    b   the other short side

### Returns
    The length, a float.

### Example
```dksh
print("${math.hypot(3, 4)}\n")
```
```output
5.0
```

### Example: the distance between two points
```dksh
var start = {x: 1, y: 1}
var finish = {x: 7, y: 9}
print("${math.hypot(finish.x - start.x, finish.y - start.y)}\n")
```
```output
10.0
```

## math.exp
- kind: function
- usage: math.exp(x)
- summary: e to the power x.

The number e (about 2.718, see math.e) raised to the power x. It appears in growth and decay calculations. The reverse is math.log.

### Arguments
    x   the power to raise e to

### Returns
    A float. A result too large for a float is an error.

### Example
```dksh
print("${math.exp(0)}\n")
```
```output
1.0
```

## math.log
- kind: function
- usage: math.log(x, base = e)
- summary: The logarithm of x: natural, or in the base given.

The logarithm: the power you must raise the base to in order to get x. math.log(8, 2) is 3, because 2 * 2 * 2 is 8.

### Arguments
    x      a number above 0
    base   above 0 and not 1 (default e)

### Returns
    A float.

An x or a base outside these limits is an error.

The result can be off in the last digit: math.log(1000, 10) is 2.9999999999999996. For base 10 or 2 use math.log10 or math.log2.

### Example
```dksh
print("${math.log(8, 2)}\n")
```
```output
3.0
```

### Example: the natural logarithm
```dksh
print("${math.log(math.e)}\n")
```
```output
1.0
```

## math.log2
- kind: function
- usage: math.log2(x)
- summary: The base 2 logarithm.

The base 2 logarithm: how many times 2 must be multiplied by itself to get x. For 1024 that is 10.

### Arguments
    x   a number above 0

### Returns
    A float. An x of 0 or below is an error.

### Example
```dksh
print("${math.log2(8)}\n")
```
```output
3.0
```

### Example: how many bits are needed for 1000 values
```dksh
print("${math.ceil(math.log2(1000))}\n")
```
```output
10
```

## math.log10
- kind: function
- usage: math.log10(x)
- summary: The base 10 logarithm.

The base 10 logarithm: how many times 10 must be multiplied by itself to get x. For 1000 that is 3.

### Arguments
    x   a number above 0

### Returns
    A float. An x of 0 or below is an error.

### Example
```dksh
print("${math.log10(1000)}\n")
```
```output
3.0
```

## math.sign
- kind: function
- usage: math.sign(x)
- summary: -1, 0 or 1: is the number negative, zero or positive?

Tells which side of zero a number is on.

### Arguments
    x   the number to look at

### Returns
    The whole number -1 if x is negative, 0 if it is zero, 1 if it is positive. For nan ("not a number"), nan.

### Example
```dksh
print("${math.sign(-3)} ${math.sign(0)} ${math.sign(2.5)}\n")
```
```output
-1 0 1
```

## math.clamp
- kind: function
- usage: math.clamp(x, low, high)
- summary: x held between low and high.

Keeps a number inside a range.

### Arguments
    x      the number to keep in range
    low    the smallest allowed; above high is an error
    high   the largest allowed

### Returns
    low if x is below low, high if x is above high, otherwise x.
    A whole number when all three are whole numbers, otherwise a float. nan ("not a number") when any of the three is nan.

### Example
```dksh
print("${math.clamp(15, 0, 10)}\n")
```
```output
10
```

### Example: keep a volume setting valid
```dksh
var volume = math.clamp(-1.5, 0, 1)
print("${volume}\n")
```
```output
0.0
```

## math.gcd
- kind: function
- usage: math.gcd(a, b)
- summary: The greatest common divisor of two whole numbers.

The greatest common divisor: the largest whole number that divides both a and b exactly. Use it to simplify a fraction.

### Arguments
    a   a whole number
    b   a whole number

### Returns
    A whole number, 0 or more.

Signs are ignored, so the answer is 0 or more, and math.gcd(0, 0) is 0.

### Example
```dksh
print("${math.gcd(12, 18)}\n")
```
```output
6
```

### Example: simplify a fraction
```dksh
var top = 12
var bottom = 18
var d = math.gcd(top, bottom)
print("${top / d}/${bottom / d}\n")
```
```output
2/3
```

## math.divmod
- kind: function
- usage: math.divmod(a, b)
- summary: [quotient, remainder] of two whole numbers.

Divides two whole numbers and finds both answers at once. It is the same as [a / b, a % b].

### Arguments
    a   the whole number to divide
    b   the whole number to divide by, not 0

### Returns
    A list of two whole numbers: [quotient, remainder].

The quotient is cut toward zero and the remainder has the sign of a, so a == quotient * b + remainder. So -7 by 2 gives [-3, -1].

b = 0 is the "division by zero" error. Floats are an error.

### Example
```dksh
print("${math.divmod(7, 2)}\n")
```
```output
[3, 1]
```

### Example: turn seconds into minutes and seconds
```dksh
var parts = math.divmod(125, 60)
print("${parts[0]} minutes ${parts[1]} seconds\n")
```
```output
2 minutes 5 seconds
```

## math.trunc
- kind: function
- usage: math.trunc(x)
- summary: The whole part of x as an int, toward zero.

Cuts off the fraction, always toward zero: for -2.7 that is -2. (math.floor rounds down, giving -3, and math.round goes to the nearest.)

### Arguments
    x   the number to cut

### Returns
    A whole number (int); a whole number x comes back as it is.

NaN (not a number), infinity, numbers too big for 64 bits, and things that are not numbers are errors.

### Example
```dksh
print("${math.trunc(2.7)}\n")
```
```output
2
```

### Example: compare with floor on a negative number
```dksh
print("${math.trunc(-2.7)} ${math.floor(-2.7)}\n")
```
```output
-2 -3
```

## math.isNaN
- kind: function
- usage: math.isNaN(x)
- summary: Is x the special float that is not a number?

NaN means "not a number": a special float that comes from sums with no answer, such as 0.0 / 0.0, or from data read with bytes.unpack("d", ...). NaN is never equal to anything, not even itself, so x == x cannot test for it; math.isNaN(x) can.

### Arguments
    x   the number to test

### Returns
    true when x is NaN, otherwise false.

A whole number is never NaN. A value that is not a number at all, such as text, is an error.

### Example
```dksh
var x = 0.0 / 0.0
print("${math.isNaN(x)}\n")
```
```output
true
```

### Example: why == does not work
```dksh
var x = 0.0 / 0.0
print("${x == x} ${math.isNaN(1.5)}\n")
```
```output
false false
```

## math.sum
- kind: function
- usage: math.sum(list)
- summary: The total of a list of numbers.

Adds up all the numbers in a list. 

### Arguments
    list   a list of numbers

### Returns
    A whole number when every item is whole, otherwise a float. 0 for an empty list.

### Example
```dksh
print("${math.sum([1, 2, 3])}\n")
```
```output
6
```

### Example: with a fraction in the list
```dksh
var prices = [1, 2.5]
print("${math.sum(prices)}\n")
```
```output
3.5
```

## math.avg
- kind: function
- usage: math.avg(list)
- summary: The average of a list of numbers, as a float.

The average (mean): the total of the numbers divided by how many there are. An empty list is an error.

### Arguments
    list   a list of numbers, not empty

### Returns
    A float.

### Example
```dksh
var scores = [1, 2, 6]
print("${math.avg(scores)}\n")
```
```output
3.0
```

## math.median
- kind: function
- usage: math.median(list)
- summary: The middle of a list of numbers.

The middle value once the numbers are sorted; unlike the average it is not pulled by one very large value. With an even count it is the average of the two middle ones. An empty list is an error.

### Arguments
    list   a list of numbers, not empty

### Returns
    A float.

### Example
```dksh
print("${math.median([5, 1, 3])}\n")
```
```output
3.0
```

### Example: an even number of items
```dksh
print("${math.median([1, 2, 3, 4])}\n")
```
```output
2.5
```

## math.stddev
- kind: function
- usage: math.stddev(list)
- summary: How spread out the numbers in a list are.

The standard deviation: how spread out the numbers are around their average. 0 means they are all the same.

### Arguments
    list   a list of numbers, not empty; an empty one is an error

### Returns
    A float, 0 or more.

It treats the list as the whole set of values (it divides by n, the count, not n - 1).

### Example
```dksh
var values = [2, 4, 4, 4, 5, 5, 7, 9]
print("${math.stddev(values)}\n")
```
```output
2.0
```

## math.seed
- kind: function
- usage: math.seed(n) | math.seed()
- summary: Make math.random repeatable.

### Arguments
    n   a whole number that fixes the sequence; leave it out to be random again

### Returns
    Nothing (null).

Normally math.random gives different numbers on every run. math.seed(n) makes the sequence repeatable: the same whole number n always gives the same numbers, so a test or a game can run the same way twice. math.seed() or math.seed(null) goes back to the system's random numbers.

### Example
```dksh
math.seed(7)
var first = math.random(1000)
math.seed(7)
var again = math.random(1000)
print("${first == again}\n")
```
```output
true
```

## math.pi
- kind: field
- usage: math.pi
- summary: The ratio of a circle's circumference to its diameter.

The number pi, 3.14159...: the distance around a circle divided by the distance across it. It is a value, not a function, so write it without ().

### Example
```dksh
print("${math.pi}\n")
```
```output
3.141592653589793
```

### Example: the area of a circle
```dksh
var radius = 2
print("${math.round(math.pi * radius * radius, 2)}\n")
```
```output
12.57
```

## math.e
- kind: field
- usage: math.e
- summary: Euler's number, the base of the natural logarithm.

Euler's number, 2.71828...: the base of the natural logarithm (math.log) and of math.exp. It is a value, not a function, so write it without ().

### Example
```dksh
print("${math.e}\n")
```
```output
2.718281828459045
```

## math.tau
- kind: field
- usage: math.tau
- summary: 2 pi: the angle of a full turn in radians.

Two times pi, 6.28318...: a full turn measured in radians, the unit math.sin and the other angle functions use. It is a value, not a function, so write it without ().

### Example
```dksh
print("${math.tau}\n")
```
```output
6.283185307179586
```

### Example: a quarter turn
```dksh
var quarter = math.tau / 4
print("${math.sin(quarter)}\n")
```
```output
1.0
```

## numbers
- kind: topic
- summary: Integers and floats.

dksh has two kinds of number. A whole number (int) such as 42, and a number with a fraction (float) such as 3.14. Both are 64-bit.

You can write them in these forms:
    42 and 1_000       ordinary; _ is only to make it easier to read
    0xaf 0o257 0b1010  base 16, 8 and 2
    3.14 1e-3          fractions; 1e-3 is 0.001

Dividing two whole numbers gives a whole number (7 / 2 is 3); use a float to keep the fraction (7.0 / 2 is 3.5). The fraction is cut off toward zero, so -7 / 2 is -3 and int(-3.9) is -3; % takes the sign of the left number (-7 % 2 is -1). Dividing a whole number by zero is an error; a float gives inf.

A whole number too big for 64 bits is an error, not a wrong answer, whether you write it or an addition or multiplication reaches it. Text is not a number: int("5") converts it. There is no ** operator: use math.pow(2, 10). See help math.

A float is always written in full, never as 1e22: print(1e22) shows 10000000000000000000000.0. 1.0 % 0 is nan.

### Example
```dksh
print("${0xaf} ${0b1010} ${1_000}\n")
```
```output
175 10 1000
```

### Example: whole and fraction division
```dksh
print("${7 / 2} ${7.0 / 2} ${7 % 2}\n")
```
```output
3 3.5 1
```

## operators
- kind: topic
- summary: Operators in expressions.
- aliases: orelse, in

Operators are symbols that work on values, in expressions (help modes). Tightest first, so 2 + 3 * 4 is 14:
  ! ~ -x            not, flip bits, negative
  * / %             multiply, divide, remainder
  + -               add (also joins text and lists), subtract
  << >>             shift bits
  & ^ | orelse      bit and, xor, or; default for null
  < <= > >= in      compare; in: is it in a list, map or text
  == != =~ !~       equal, not; matches a pattern, or not
  &&                both true
  ||                either true
  ?:                choose: test ? yes : no

& ^ | and orelse share a level, taken left to right: use parentheses when mixing. x |> f(a) calls f(x, a).
More: man dksh-language.

&&, || and ! need true or false: 1 && true is an error. Comparing different types with < is an error, while == between them is just false. A shift count is 0 to 63. % works on floats: 7.5 % 2 is 1.5.

### Example
```dksh
var port = null
print("${2 + 3 * 4} ${port orelse 80}\n")
```
```output
14 80
```

## if
- kind: topic
- summary: if and else.
- aliases: else

if runs the block between { and } only when something is true. else gives what to do otherwise; else if tests more.

The condition is ( something true or false ), or a command without parentheses:

    if grep -q milk list.txt {
        print("buy milk\n")
    }

A command is true when it succeeds, and its failure does not stop the script here. To reverse a command, write ! and a space before it: if ! grep -q eggs list.txt { ... }.

In parentheses the condition must be true or false. An int, text or null is an error: if (count) fails, so write if (count > 0). Put ! inside the parentheses: if (!done), if (!(n > 3)). Without parentheses, if !done is read as a command called !done and fails, and if !(n > 3) is a syntax error.
More: man dksh-language.

### Example
```dksh
var score = 72
if (score >= 90) {
    print("great\n")
} else if (score >= 60) {
    print("passed\n")
} else {
    print("try again\n")
}
```
```output
passed
```

### Example: reverse a condition, in parentheses and for a command
```dksh
var done = false
if (!done) {
    print("not done\n")
}
file.write("list.txt", "milk\n")
if ! grep -q eggs list.txt {
    print("no eggs\n")
}
```
```output
not done
no eggs
```

## for
- kind: topic
- summary: Loops.
- aliases: while, break, continue, labels

    for (x in items)              each item of a list (or key of a map)
    for (i in a..b)               from a up to, not including, b
    for (var i = 0; i < n; i++)   start, test and step, as in C
    while (condition)             as long as the condition is true

The loop variable exists only inside the block. break leaves the loop, continue goes to the next round. For an outer loop, label it (a name with a colon) and write: continue :outer.

for goes through a list, a map (its keys, in the order they were added), a range or a sequence. Text is not one of them: for (c in "abc") is an error. To visit the letters, write for (c in text.chars(s)); for the lines of a file, file.lines(path). A range needs ints at both ends, and one that does not go up (3..1) does not run at all.

There is no (key, value) form: loop over the keys of a map and read m[key]. Do not change a list while you loop over it: items added to it are visited too.

### Example
```dksh
for (name in ["Ann", "Bob"]) {
    print("hello ${name}\n")
}
```
```output
hello Ann
hello Bob
```

### Example: go through the letters of a text and the keys of a map
```dksh
for (c in text.chars("héy")) {
    print("[${c}]")
}
print("\n")
for (key in {b: 1, a: 2}) {
    print("${key} ")
}
print("\n")
```
```output
[h][é][y]
b a 
```

## fn
- kind: topic
- summary: Functions.
- aliases: functions, return

A function is a named group of lines you can use again. You give it values (arguments); return gives one back.

    fn name(a, b = 2, ...rest) {
        return a
    }

a is required. b = 2 is a default. ...rest collects further arguments into a list. Without return you get null. Too few or too many arguments is an error.

Call it with no space before the parenthesis: name(1). It can also be run as a command, name one two, and then arguments are text.

A short form, the arrow, is for small functions given to others: x => x * 2 or (a, b) => a + b.

A function can call itself, but not more than 600 deep. Arguments can be named: f(b: 1, a: 2).

### Example
```dksh
fn greet(name, greeting = "hello") {
    return "${greeting} ${name}"
}

print("${greet("Ann")}\n")
```
```output
hello Ann
```

### Example: an arrow function given to map
```dksh
var doubled = map([1, 2, 3], x => x * 2)
print("${doubled}\n")
```
```output
[2, 4, 6]
```

## struct
- kind: topic
- summary: Structs.

A struct is your own kind of record: a few named values that belong together. Each has a type (string, int, float, bool, struct or enum).

    struct Point {
        x: int = 0
        y: int = 0
    }

Put each field on its own line, with no comma after it. A field with no default must be given: Point(1, 2) in order, or Point(y: 5) by name. A wrong type is an error.

Storing a struct in a variable, list or parameter makes a copy. == compares the fields. A method is a fn inside the struct; it changes the struct it was called on, through self. There is no extends; use a class.

For binary data there are unpack, pack and at (see docs/ffi.md).

More: man dksh-language.

### Example
```dksh
struct Point {
    x: int = 0
    y: int = 0

    fn move(dx, dy) {
        self.x += dx
        self.y += dy
    }
}

var here = Point(1, 2)
var there = here
there.move(10, 10)
print("${here.x} ${here.y} ${there.x} ${there.y}\n")
```
```output
1 2 11 12
```

## class
- kind: topic
- summary: Classes.
- aliases: classes, extends, super, inheritance

A class describes a kind of thing with data (var fields) and actions (methods). Making one, as in Person("Ann"), gives an object. init runs then; self is the object itself.

You cannot add undeclared fields. Assigning an object shares it, not a copy (see struct).

Inheritance: class Dog extends Animal makes Dog a child of Animal. It has every field and method of its parent and may add more. A class has at most one parent, and the chain can be as long as you like.

- A method with the same name as the parent's replaces it. super.name(...) calls the parent's version.
- A child with no init uses the parent's. A child with its own init must call super.init(...) if the parent has one; leaving it out is an error when the file is read.
- A child cannot declare a field its parent already has.
- isInstance(obj, Class) is true for the class and for every class that extends it.
More: man dksh-language.

### Example
```dksh
class Animal {
    var name = ""

    fn init(name) {
        self.name = name
    }

    fn describe() {
        return self.name
    }
}

class Dog extends Animal {
    fn describe() {
        return super.describe() + " the dog"
    }
}

print("${Dog("Rex").describe()}\n")
```
```output
Rex the dog
```

### Example: give a child its own init
```dksh
class Animal {
    var name = ""

    fn init(name) {
        self.name = name
    }
}

class Dog extends Animal {
    var tricks = 0

    fn init(name, tricks) {
        super.init(name)
        self.tricks = tricks
    }
}

var rex = Dog("Rex", 3)
print("${rex.name} ${rex.tricks} ${isInstance(rex, Animal)}\n")
```
```output
Rex 3 true
```

## enum
- kind: topic
- summary: Enumerations.

An enum is a fixed list of names for the choices a value may have, so a misspelled choice is caught as an error.

    enum State {
        up,
        down,
    }

Write a choice as State.up. It prints as State.up, and .name gives the text "up". Two values are equal only when they are the same choice. A for loop can visit them all in order. Use switch to act on each one.

A switch on an enum must name every choice or have else, so a choice added later is not forgotten: the script stops and names the one that is missing.

An enum is not a number. State.up == 0 is false, int(State.up) and State.up < State.down are errors, and a choice cannot be a map key (use its .name). When a choice must go to a file or another program, write its .name.

### Example
```dksh
enum State {
    up,
    down,
}

print("${State.up} ${State.down.name}\n")
```
```output
State.up down
```

### Example: act on every choice with switch
```dksh
enum State {
    up,
    down,
    failed,
}

fn label(s) {
    return switch (s) {
        .up => "ok",
        .down, .failed => "bad",
    }
}

for (s in State) {
    print("${s}: ${label(s)}\n")
}
```
```output
State.up: ok
State.down: bad
State.failed: bad
```

## switch
- kind: topic
- summary: Choosing by value.

switch picks what to do from a value, instead of a long chain of if and else if. Each arm is a pattern, => and what to do.

    switch (value) {
        pattern, pattern => expression,
        pattern => {
            several lines
        }
        else => expression,
    }

A pattern is a value (compared with ==), a range of numbers such as 0..3 (3 not included), or .name for a choice of an enum. Only the first matching arm runs.
On an enum you must cover every choice or give else; other values need else. A switch also gives back a value.

### Example
```dksh
var day = "sat"
var kind = switch (day) {
    "sat", "sun" => "weekend",
    else => "weekday",
}
print("${kind}\n")
```
```output
weekend
```

### Example: choose by ranges of numbers
```dksh
var n = 5
var size = switch (n) {
    0..3 => "low",
    else => "high",
}
print("${size}\n")
```
```output
high
```

## defer
- kind: topic
- summary: Cleanup at the end of a block.

defer puts work off until the block it is in is left: at its end, by return, break, exit or an error. Use it to tidy up right after setting something up.

    defer statement
    defer {
        several statements
    }

Several defers run last first. A defer cannot return, yield or break.

It runs when its own block ends, which is the nearest { }, not the whole function: a defer inside an if runs at the end of the if, and one in a loop runs at the end of every round. It sees the variables as they are then, not as they were when the defer line ran. An error raised inside a defer is raised to the caller as any other.
More: man dksh-language.

### Example
```dksh
fn work() {
    defer print("cleanup\n")
    error("something went wrong")
}

try {
    work()
} catch (e) {
    print("${e.message}\n")
}
```
```output
cleanup
something went wrong
```

### Example: a defer in a loop runs every round
```dksh
for (i in 0..2) {
    defer print("end of round ${i}\n")
    print("round ${i}\n")
}
```
```output
round 0
end of round 0
round 1
end of round 1
```

## yield
- kind: topic
- summary: Functions that produce items.
- aliases: producers, sequences

A function that uses yield hands out items one at a time instead of building a whole list. It pauses until the next item is asked for.

Calling it gives a sequence: read it with a for loop, list.collect() or |> stages. A sequence can be read only once: reading it a second time is an error, so call the function again for a fresh one. A bare return ends it; return with a value is an error.

Because the function pauses between items, it can go on forever, and the reader decides when to stop: numbers() |> first(3) takes three and no more.

More: man dksh-language.

### Example
```dksh
fn numbers() {
    yield 1
    yield 2
}

for (n in numbers()) {
    print("${n}\n")
}
```
```output
1
2
```

### Example: a sequence that never ends, cut short by first
```dksh
fn counting() {
    var i = 0
    while (true) {
        yield i
        i += 1
    }
}

print("${counting() |> first(3) |> list.collect}\n")
```
```output
[0, 1, 2]
```
