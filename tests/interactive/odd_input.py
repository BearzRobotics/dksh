#!/usr/bin/env python3
"""The line editor given input it was not designed for: it must stay alive and still run the next command.

Each case types something awkward at the prompt (a huge paste, a paste of several lines, a terminal four columns wide,
wide and combining characters, bytes that are not UTF-8, a storm of control keys, resizing while typing, a Tab storm, a
Ctrl-R search that finds nothing) and then a command whose output shows the shell is still there.

    python3 tests/interactive/odd_input.py ./zig-out/usr/bin/dksh
"""
import fcntl, os, random, re, select, signal, struct, sys, tempfile, termios, time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ptylib import Session

DKSH = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "zig-out/usr/bin/dksh")
HOME = os.path.realpath(tempfile.mkdtemp(prefix="dksh-odd-"))
ENV = {"PATH": "/usr/bin:/bin:/usr/local/bin", "HOME": HOME, "TERM": "xterm-256color", "LANG": "C.UTF-8",
       "XDG_STATE_HOME": HOME + "/state", "XDG_CONFIG_HOME": HOME + "/config", "NO_COLOR": "1"}
passed = failed = 0
rnd = random.Random(7)


def check(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
    else:
        failed += 1
        print("FAIL", name)
        if detail:
            print("    " + str(detail)[-600:].replace("\n", "\n    "))


def alive(s):
    try:
        pid, _ = os.waitpid(s.pid, os.WNOHANG)
    except ChildProcessError:
        return False
    return pid == 0


def case(name, steps, cols=100, rows=24):
    """Start the shell, run `steps(session)`, then ask it for a sum and wait for the answer."""
    print("case:", name, flush=True)
    s = Session([DKSH, "-i"], env=ENV, cwd=HOME, cols=cols)
    try:
        s.expect(">", 5)
        s.read(0.6)
        started = time.time()
        steps(s)
        print("     steps took %.1f s" % (time.time() - started), flush=True)
        s.send("\x03")           # Ctrl-C: whatever is half typed is dropped
        s.read(0.3)
        s.send("\x15")           # Ctrl-U
        s.send("print(\"alive${40 + 2}\\n\")\r")
        ok = s.expect("alive42", 60) and alive(s)  # the shell may still be working through a big paste
        check(name, ok, s.text()[-400:] if not ok else "")
    except TimeoutError as e:
        check(name, False, str(e))
    finally:
        s.close()


def paste(s, data, chunk=512, limit=150):
    """Send `data` a piece at a time, reading what the shell echoes: a pty has a small buffer (NetBSD's takes about
    a kilobyte), and a writer that never reads waits for ever once the echo has filled the other direction."""
    if isinstance(data, str):
        data = data.encode()
    t0 = time.time()
    for i in range(0, len(data), chunk):
        if time.time() - t0 > limit:  # a stalled shell is reported by name, not by the suite's timeout
            raise TimeoutError("the paste stopped after %d of %d bytes in %.0f s" % (i, len(data), time.time() - t0))
        s.send(data[i:i + chunk])
        s.read(0.01)


def resize(s, rows, cols):
    fcntl.ioctl(s.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    os.kill(s.pid, signal.SIGWINCH)


case("a paste of twenty thousand characters on one line", lambda s: (paste(s, "x" * 20000), s.read(1.5)))
case("a paste of one hundred thousand characters", lambda s: (paste(s, "y" * 100000), s.read(3)))
case("bracketed paste of three lines", lambda s: (s.send("\x1b[200~echo one\necho two\necho three\n\x1b[201~"), s.read(1)))
case("an unterminated bracketed paste", lambda s: (s.send("\x1b[200~echo never ends\n"), s.read(0.5)))
case("a long line in a terminal four columns wide", lambda s: (s.send("echo " + "abcdefghij" * 12), s.read(1)), cols=4)
case("a terminal one column wide", lambda s: (s.send("echo hello"), s.read(0.5)), cols=1)
case("wide, combining and zero-width characters, then backspaces",
     lambda s: (s.send("echo 日本語😀é​‍" * 5), s.send("\x7f" * 40), s.read(0.5)))
case("bytes that are not UTF-8", lambda s: (s.send(b"echo \xff\xfe\xc3(\xe2\x82 \x80"), s.read(0.5)))
case("a lone escape and half an escape sequence", lambda s: (s.send("\x1b"), s.send("\x1b[1;"), s.send("\x1b[999999999999A"), s.read(0.5)))


def storm(s):
    keys = ["\x01", "\x02", "\x05", "\x06", "\x0b", "\x0c", "\x0e", "\x10", "\x12", "\x14", "\x17", "\x19", "\x1b[A", "\x1b[B", "\x1b[C", "\x1b[D",
            "\x1b[H", "\x1b[F", "\x1b[3~", "\x1b[5~", "\x1b[6~", "\x1b[1;5C", "\x1b[1;5D", "\x1bb", "\x1bf", "\x1bd", "\x7f", "\t", "a", "b ", "é", "日", "'", "\"", "$(", "{", "|"]
    data = "".join(rnd.choice(keys) for _ in range(3000))
    for i in range(0, len(data), 200):
        paste(s, data[i:i + 200])
        s.read(0.05)


case("three thousand random keys", storm)


def resizing(s):
    s.send("echo " + "z" * 150)
    for rows, cols in [(24, 10), (24, 200), (3, 3), (50, 120), (24, 1), (24, 80)]:
        resize(s, rows, cols)
        s.read(0.15)


case("resizing while a long line is being edited", resizing)
case("a storm of Tab", lambda s: (s.send("ls /usr/" + "\t" * 25), s.read(1.5)))
case("a Ctrl-R search that finds nothing, then Escape", lambda s: (s.send("\x12qqqqzzzz\x1b"), s.read(0.5), s.send("\x12\x12\x12"), s.read(0.3)))


def history(s):
    for i in range(300):
        paste(s, "print(%d)\r" % i)
        if i % 50 == 0:
            s.read(0.2)
    s.read(1)
    paste(s, "\x1b[A" * 400, 64)
    s.read(0.5)
    paste(s, "\x1b[B" * 400, 64)
    s.read(0.3)


case("three hundred commands, then walking the history both ways", history)
case("a command line with a very long single word", lambda s: (paste(s, "echo " + "w" * 5000 + "\r"), s.read(1.5)))
case("an unmatched quote, brace and parenthesis, then Ctrl-C", lambda s: (s.send("echo \"abc\r{\r(\r"), s.read(0.5)))

# A big paste arrives in pieces. Drawing the whole line after each piece made what the shell wrote grow with the
# square of the length (ten million bytes for a hundred thousand), which a slow terminal or machine cannot take.
s = Session([DKSH, "-i"], env=ENV, cwd=HOME)
try:
    s.expect(">", 5)
    s.read(0.6)
    before = len(s.buf)
    n = 100000
    LINUX = sys.platform.startswith("linux")  # macOS's pty is slower, so more drawings fall in the time (about 1 MB measured)
    data = b"p" * n
    t0 = time.time()
    for i in range(0, n, 512):
        s.send(data[i:i + 512])
        # the next piece comes after 10 ms (a slow terminal or machine takes a paste in pieces); what is echoed is read
        if select.select([s.fd], [], [], 0.01)[0]:
            s.buf += os.read(s.fd, 1 << 20)
    s.send("\x03")
    s.send("\x15")
    s.send("print(\"alive${40 + 2}\\n\")\r")
    answered = s.expect("alive42", 60)
    took = time.time() - t0
    wrote = len(s.buf) - before
    print("paste of %d characters: %.1f s, the shell wrote %d bytes" % (n, took, wrote))
    check("a paste of one hundred thousand characters is taken in a few seconds", answered and took < (8 if LINUX else 60), "%.1f s" % took)
    check("and the shell does not redraw the whole line for every piece", wrote < (8 if LINUX else 20) * n, "%d bytes written for %d typed" % (wrote, n))
finally:
    s.close()

# Ctrl-D on an empty line leaves; with text on the line it does not
s = Session([DKSH, "-i"], env=ENV, cwd=HOME)
try:
    s.expect(">", 5)
    s.read(0.6)  # the editor is in raw mode once the prompt has settled; before that a Ctrl-D is the terminal's
    s.send("abc")
    s.send("\x04")
    s.read(0.4)
    check("Ctrl-D with text on the line does not end the shell", alive(s))
    s.send("\x15")
    s.read(0.4)
    s.send("\x04")
    t0 = time.time()
    while alive(s) and time.time() - t0 < 10:
        s.read(0.1)
    gone = not alive(s)
    print("exit took %.1f s" % (time.time() - t0))
    check("Ctrl-D on an empty line ends it", gone, "still running after 10 s; the screen: %r" % s.text()[-300:])
finally:
    s.close()

print("\n%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
