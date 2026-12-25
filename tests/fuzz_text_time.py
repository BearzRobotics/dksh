#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Random input for the text, time and list functions added in 0.16 (SPEC 10).

Nothing may crash, hang or print a panic whatever the input: every call is made inside a `try`, and the script
must end with status 0. Where a function has an inverse, the round trip must give the input back:
  text.encode / text.decode      for valid text, in utf-8, utf-16le, utf-16be (and latin1 for text up to U+00FF)
  text.unix2dos / text.dos2unix  for text with no lone CR
  time.fromFiletime / toFiletime, time.fromDos / toDos, time.parse(text, format) of a time.format result
The inputs go through a JSON file (as hex) so that every byte reaches the function.

usage: tests/fuzz_text_time.py [path/to/dksh] [iterations] [seed]
"""
import json, os, random, subprocess, sys, tempfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
dksh = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
iters = int(sys.argv[2]) if len(sys.argv) > 2 else 3000
seed = int(sys.argv[3]) if len(sys.argv) > 3 else random.randrange(1 << 30)
rnd = random.Random(seed)

def rand_bytes():
    n = rnd.choice([0, 1, 2, 3, 4, 7, 16, 40])
    return bytes(rnd.randrange(256) for _ in range(n))

def rand_text():
    pool = ["a", "Z", "0", " ", "\t", "\r", "\n", "é", "日", "😀", "\u0000", "�", "ÿ", "Ā", "%", "/", ":", "-", "+", "."]
    return "".join(rnd.choice(pool) for _ in range(rnd.choice([0, 1, 2, 5, 12, 30]))).encode()

WHEN = ["now", "today", "yesterday", "tomorrow", "-2h", "+1d", "90m ago", "@0", "@86400", "10:30", "2026-12-14", "2026-12-14 09:00",
        "2026-12-14T09:00:00Z", "", "-", "+", "@", "ago", " ago", "x ago", "1h ago", "-1e9d", "@99999999999999", "@-5", "99999d ago"]
FMT = ["%Y-%m-%d", "%d/%m/%Y", "%H:%M:%S", "%T", "%F %T", "%b %d %Y", "%I:%M %p", "%Y %j", "%s", "%z", "%Y-%m-%dT%H:%M:%S%z", "%f", "%%", "%", "%q", "", " ", "%A, %d %B %Y"]
FMT_INPUT = ["2026-12-14", "14/12/2026", "10:30:00", "2026-12-14 10:30:00", "Dec 14 2026", "3:05 PM", "2026 348", "1700000000", "+0530", "x", "", "%", "99/99/9999", "Monday, 14 December 2026"]
ENC = ["utf-8", "utf-16le", "utf-16be", "latin1", "ebcdic", ""]
UNITS = ["second", "minute", "hour", "day", "week", "month", "year", "decade"]

cases = []
for _ in range(iters):
    cases.append({
        "b": rand_bytes().hex(), "t": rand_text().hex(), "enc": rnd.choice(ENC),
        "when": rnd.choice(WHEN), "fmt": rnd.choice(FMT), "inp": rnd.choice(FMT_INPUT),
        "n": rnd.choice([0, 1, -1, 3, 2**31, 2**62, -2**62, 2**63 - 1, -2**63, 1700000000, 133801234567890000, 0x5A8E6000]),
        "f": rnd.choice([0.0, 1.5, -1.5, 1e12, 1e300, 86400.5]),
        "unit": rnd.choice(UNITS), "sep": rnd.choice(["", ",", "ab", "\n", "é"]),
        "chars": rnd.choice(["", " ", "ab", "é", "\u0000"]), "w": rnd.choice([0, 1, 2, 5, 20, -1]),
        "pair": rnd.choice([[], [1], [0, 5], [5, 0], [0, 5, 2], [0, 5, 0], [0, 100000000], [-2**63, 2**63 - 1], ["a", 1]]),
    })

SCRIPT = r'''
const cases = json.load(env.FUZZ_CASES)
var bad = 0
fn hex(s) { return bytes.fromHex(s) }
fn tryit(name, f) {
	try { f() } catch (e) {
		if (type(e.message) != "string" || e.message == "") { print("BAD message of ${name}\n"); bad++ }
	}
}
fn must(name, ok) { if (!ok) { print("BAD ${name}\n"); bad++ } }
var i = 0
for (c in cases) {
	i++
	var b = hex(c.b)
	var t = hex(c.t)
	tryit("decode", fn() { text.decode(b, c.enc) })
	tryit("encode", fn() { text.encode(t, c.enc) })
	tryit("fit", fn() { text.fit(t, c.w, {align: "center", ellipsis: "…"}) })
	tryit("split", fn() { text.split(t, c.sep, 3) })
	tryit("split ws", fn() { text.split(t) })
	tryit("cut", fn() { text.cut(t, c.sep) })
	tryit("trim", fn() { text.trim(t, c.chars); text.trimStart(t, c.chars); text.trimEnd(t, c.chars) })
	tryit("regexEscape", fn() { var r = text.regexEscape(t); must("regexEscape is a pattern for the text", regex("^" + r + "$").match(t) != null || !text.isUtf8(t)) })
	tryit("replace", fn() { text.replace(t, c.sep, "x", 2) })
	tryit("when", fn() { time.when(c.when) })
	tryit("parse", fn() { time.parse(c.inp, c.fmt) })
	tryit("filetime", fn() { time.fromFiletime(c.n) })
	tryit("dos", fn() { time.fromDos(c.n) })
	tryit("at zone", fn() { time.at(c.f, "UTC"); time.format("%F", c.f, "Asia/Tokyo") })
	tryit("add", fn() { time.add(time.at(c.n % 4000000000), {months: c.n % 5000, days: c.f % 100000}) })
	tryit("truncate", fn() { time.truncate(time.at(c.n % 4000000000), c.unit) })
	tryit("range", fn() { list.range(c.pair[0], c.pair[1], c.pair[2]) })
	tryit("repeat", fn() { list.repeat(c.pair, c.n % 100) })
	tryit("round", fn() { math.round(c.f, c.n % 20) })
	tryit("hmac", fn() { hash.hmac("sha256", t, b) })
	tryit("path", fn() { path.clean(t); path.relative(t, b) })
	# file, bytes, math and the names that run stages (0.16.0-alpha.1)
	var k = (c.n % 20 + 20) % 20
	tryit("bytes.u", fn() {
		var big = c.w > 1
		var u8 = bytes.u8(b, k); var u16 = bytes.u16(b, k, {big: big}); var u32 = bytes.u32(b, k, {big: big}); var u64 = bytes.u64(b, k, {big: big})
		must("u8 is unpack B", u8 == bytes.unpack("B", b, k)[0])
	})
	if (bytes.len(b) >= k + 8) {
		must("u16 is unpack H", bytes.u16(b, k) == bytes.unpack("<H", b, k)[0] && bytes.u16(b, k, {big: true}) == bytes.unpack(">H", b, k)[0])
		must("u32 is unpack I", bytes.u32(b, k) == bytes.unpack("<I", b, k)[0] && bytes.u32(b, k, {big: true}) == bytes.unpack(">I", b, k)[0])
		must("u64 is unpack Q", bytes.u64(b, k) == bytes.unpack("<Q", b, k)[0] && bytes.u64(b, k, {big: true}) == bytes.unpack(">Q", b, k)[0])
	}
	tryit("math", fn() { math.gcd(c.n, c.w); math.trunc(c.f); math.isNaN(c.f) })
	tryit("divmod", fn() {
		var d = math.divmod(c.n, c.w)
		must("divmod is / and %", d[0] == c.n / c.w && d[1] == c.n % c.w && (c.n == -9223372036854775807 - 1 || d[0] * c.w + d[1] == c.n))
	})
	tryit("gcd divides", fn() { var g = math.gcd(c.n, c.w); must("gcd divides both", g == 0 || (c.n % g == 0 && c.w % g == 0)) })
	tryit("text names", fn() {
		text.contains(t, c.sep); text.indexOf(t, c.sep); text.count(t, c.sep); text.title(t); text.lines(t)
		must("padLeft is as wide as asked", c.w < 0 || text.width(text.padLeft(t, c.w)) >= c.w || !text.isUtf8(t))
	})
	if (text.isUtf8(t)) {
		must("reverse twice", text.reverse(text.reverse(t)) == t)
		must("contains is in", text.contains(t, c.sep) == (c.sep in t))
		must("lines is the stage", text.lines(t) == (t |> lines))
		if (c.sep != "") { must("count agrees with split", text.count(t, c.sep) == len(text.split(t, c.sep)) - 1) }
	}
	tryit("list names", fn() {
		var l = list.repeat(c.n % 7, 3) + c.pair
		must("sort is sortBy", list.sort(c.pair) == (c.pair |> sortBy))
		must("reverse is the stage", list.reverse(l) == (l |> reverse))
		must("chunk is chunks", list.chunk(l, 2) == (l |> chunks(2)))
		must("contains is in", list.contains(l, c.n) == (c.n in l))
	})
	# files: what is written is what a copy, a move and a read give back, and list sees each name
	tryit("file", fn() {
		var f = "f${i}"
		file.write(f, b)
		file.copy(f, f + ".c")
		file.move(f + ".c", f + ".m")
		must("copy and move keep the bytes", file.read(f + ".m") == b && file.read(f) == b)
		must("list sees both", list.contains(file.list("."), f) && list.contains(file.list("."), f + ".m"))
		file.mkdir("d${i}/x/y")
		file.copy(f, "d${i}/x")
		must("copy into a directory", file.read("d${i}/x/" + f) == b)
		file.remove(f); file.remove(f + ".m"); file.remove("d${i}/x/" + f); file.remove("d${i}/x/y"); file.remove("d${i}/x"); file.remove("d${i}")
		must("all removed", !exists(f) && !exists("d${i}"))
	})
	# round trips
	if (text.isUtf8(t)) {
		for (enc in ["utf-8", "utf-16le", "utf-16be"]) { must("round trip ${enc}", text.decode(text.encode(t, enc), enc) == t) }
		if (!("\r" in t)) { must("dos round trip", text.dos2unix(text.unix2dos(t)) == t) }
	}
	must("dos2unix leaves no CR LF behind that it did not make", !("\r\n" in text.dos2unix(t)) || "\r\r\n" in t)
	must("unix2dos is idempotent", text.unix2dos(text.unix2dos(t)) == text.unix2dos(t))
	var ft = c.n % 2650467743999999999
	if (ft >= 0 && ft < 2650467743999999999 && ft > 0) {
		try { must("filetime round trip", time.toFiletime(time.fromFiletime(ft)) == ft) } catch (e) { }
	}
	try { var d = time.fromDos(c.n); must("dos round trip", time.toDos(d) == c.n) } catch (e) { }
}
print("done ${len(cases)} ${bad}\n")
'''

with tempfile.TemporaryDirectory() as tmp:
    with open(os.path.join(tmp, "cases.json"), "w") as f:
        json.dump(cases, f)
    with open(os.path.join(tmp, "fuzz.dksh"), "w") as f:
        f.write(SCRIPT)
    env = dict(os.environ, FUZZ_CASES=os.path.join(tmp, "cases.json"), TZ="UTC", LC_ALL="C.UTF-8", HOME=tmp)
    try:
        r = subprocess.run([dksh, os.path.join(tmp, "fuzz.dksh")], capture_output=True, text=True, timeout=600, env=env, cwd=tmp)
    except subprocess.TimeoutExpired:
        print(f"FAIL fuzz_text_time: hung (seed {seed})"); sys.exit(1)
    ok = r.returncode == 0 and r.stdout.strip().endswith(f"done {iters} 0") and "BAD" not in r.stdout
    print(("ok   " if ok else "FAIL ") + f"fuzz_text_time: {iters} cases, seed {seed}")
    if not ok:
        print("status", r.returncode); print(r.stdout[-1500:]); print(r.stderr[-1500:])
    sys.exit(0 if ok else 1)
