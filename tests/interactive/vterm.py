"""A very small terminal for the tests: it keeps a screen of cells, answers (or
ignores) the Kitty graphics question, and records the modes asked of it."""
import fcntl, os, pty, re, select, signal, struct, termios, time, unicodedata

QUERY = b"\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\"
ATTRIBUTES = b"\x1b[c"
SEQUENCE = re.compile(
    rb"\x1bPtmux;(?:\x1b\x1b|[^\x1b])*\x1b\\|"
    rb"\x1b\[([?0-9;]*)([@-~])|\x1b[_P\]](.*?)(?:\x1b\\|\x07)|\x1b[78=>]|\x1b\([B0]", re.S)


COMMAND = re.compile(rb"\x1b_G([^;\x1b]*)(?:;[^\x1b]*)?\x1b\\")
TMUX = re.compile(rb"\x1bPtmux;((?:\x1b\x1b|[^\x1b])*)\x1b\\")


class Screen:
    def __init__(self, rows, cols):
        self.rows, self.cols = rows, cols
        self.main = self.blank()
        self.alt = None
        self.x = self.y = 0
        self.saved = (0, 0)
        self.cursor = True
        self.pictures = []  # bodies of graphics commands
        self.pen = frozenset()  # the styles in force: "bold", "reverse", ("fg", 32)...
        self.main_pens = self.blank_pens()
        self.alt_pens = None
        self.private = {}  # private modes (CSI ? n h / l) and whether each is on

    def blank(self):
        return [[" "] * self.cols for _ in range(self.rows)]

    def blank_pens(self):
        return [[frozenset()] * self.cols for _ in range(self.rows)]

    @property
    def pens(self):
        return self.alt_pens if self.alt is not None else self.main_pens

    def pen_of(self, text):
        """The styles of the first cell of `text` where it is on screen (None if absent)."""
        for y, row in enumerate(self.cells):
            line = "".join(row)
            x = line.find(text)
            if x >= 0:
                return self.pens[y][x]
        return None

    def styles(self, params):
        codes = [int(p) if p.isdigit() else 0 for p in params.split(";")] if params else [0]
        i = 0
        while i < len(codes):
            c = codes[i]
            if c == 0:
                self.pen = frozenset()
            elif c == 1:
                self.pen = self.pen | {"bold"}
            elif c == 2:
                self.pen = self.pen | {"dim"}
            elif c == 7:
                self.pen = self.pen | {"reverse"}
            elif c in (22, 27):
                self.pen = self.pen - ({"bold", "dim"} if c == 22 else {"reverse"})
            elif 30 <= c <= 37 or 90 <= c <= 97:
                self.pen = frozenset(x for x in self.pen if not (isinstance(x, tuple) and x[0] == "fg")) | {("fg", c)}
            elif c == 38 and i + 2 < len(codes) and codes[i + 1] == 5:
                self.pen = frozenset(x for x in self.pen if not (isinstance(x, tuple) and x[0] == "fg")) | {("fg", 38, codes[i + 2])}
                i += 2
            elif c == 39:
                self.pen = frozenset(x for x in self.pen if not (isinstance(x, tuple) and x[0] == "fg"))
            i += 1

    @property
    def cells(self):
        return self.alt if self.alt is not None else self.main

    def put(self, ch):
        if ch == "\r":
            self.x = 0
        elif ch == "\n":
            self.y += 1
            if self.y >= self.rows:
                self.y = self.rows - 1
                self.cells.pop(0)
                self.cells.append([" "] * self.cols)
                self.pens.pop(0)
                self.pens.append([frozenset()] * self.cols)
        elif ch == "\b":
            self.x = max(0, self.x - 1)
        elif ch >= " " and not unicodedata.combining(ch):
            w = 2 if unicodedata.east_asian_width(ch) in "WF" else 1
            if self.x + w > self.cols:
                self.x = 0
                self.put("\n")
            self.cells[self.y][self.x] = ch
            self.pens[self.y][self.x] = self.pen
            if w == 2:
                self.cells[self.y][self.x + 1] = ""
                self.pens[self.y][self.x + 1] = self.pen
            self.x += w

    def control(self, params, final):
        nums = [int(p) if p.isdigit() else 0 for p in params.lstrip("?").split(";")] if params else []
        n = nums[0] if nums else 0
        if params.startswith("?"):
            if final in "hl":
                for mode in nums:
                    self.private[mode] = final == "h"
            if n == 1049:
                if final == "h":
                    self.saved = (self.x, self.y)
                    self.alt = self.blank()
                    self.alt_pens = self.blank_pens()
                else:
                    self.alt = None
                    self.alt_pens = None
                    self.x, self.y = self.saved
            elif n == 25:
                self.cursor = final == "h"
        elif final == "H":
            self.y = min(self.rows - 1, (n or 1) - 1)
            self.x = min(self.cols - 1, (nums[1] if len(nums) > 1 and nums[1] else 1) - 1)
        elif final == "J":
            if n == 2:
                for row in self.cells:
                    row[:] = [" "] * self.cols
                for row in self.pens:
                    row[:] = [frozenset()] * self.cols
            else:
                self.cells[self.y][self.x:] = [" "] * (self.cols - self.x)
                self.pens[self.y][self.x:] = [frozenset()] * (self.cols - self.x)
                for row in self.cells[self.y + 1:]:
                    row[:] = [" "] * self.cols
                for row in self.pens[self.y + 1:]:
                    row[:] = [frozenset()] * self.cols
        elif final == "K":
            self.cells[self.y][self.x:] = [" "] * (self.cols - self.x)
            self.pens[self.y][self.x:] = [frozenset()] * (self.cols - self.x)
        elif final == "m":
            self.styles(params)
        elif final == "A":
            self.y = max(0, self.y - (n or 1))
        elif final == "B":
            self.y = min(self.rows - 1, self.y + (n or 1))
        elif final == "C":
            self.x = min(self.cols - 1, self.x + (n or 1))
        elif final == "D":
            self.x = max(0, self.x - (n or 1))

    def text(self):
        return "\n".join("".join(row).rstrip() for row in self.cells).rstrip("\n")


class Terminal:
    """`graphics`: "yes", "no" (answers, without graphics) or "silent"."""

    def __init__(self, argv, env=None, cwd=None, rows=24, cols=80, graphics="yes"):
        self.graphics = graphics
        self.screen = Screen(rows, cols)
        self.raw = b""
        self.answered = 0
        self.pending = b""
        self.status = None
        self.extra_before_answer = b""
        self.plain = b""
        self.seen = 0
        self.owed = b""
        self.refuse = None
        self.pending_command = None
        # A test does not read the machine's own /etc/dksh (a developer may have
        # installed one there): unless the test names a directory, there is none.
        env = dict(env or os.environ)
        env.setdefault("DKSH_SYSCONFDIR", "/nonexistent-dksh-sysconfdir")
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            # A job started with & from a script has SIGINT and SIGQUIT ignored, and exec keeps that: Ctrl-C would do
            # nothing in the program under test, however the suite was started.
            signal.signal(signal.SIGINT, signal.SIG_DFL)
            signal.signal(signal.SIGQUIT, signal.SIG_DFL)
            if cwd:
                os.chdir(cwd)
            os.execve(argv[0], argv, env)
        self.resize(rows, cols, signal_child=False)

    def resize(self, rows, cols, signal_child=True):
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, cols * 8, rows * 16))
        if (rows, cols) != (self.screen.rows, self.screen.cols):
            old = self.screen
            self.screen = Screen(rows, cols)
            self.screen.private = old.private
            if old.alt is not None:
                self.screen.alt = self.screen.blank()
                self.screen.alt_pens = self.screen.blank_pens()
        if signal_child:
            try:
                os.killpg(self.group(), signal.SIGWINCH)
            except ProcessLookupError:
                pass

    def group(self):
        """The child's process group. The child leads its own session, so the group is its pid; OpenBSD refuses
        getpgid() for a process in another session."""
        try:
            return os.getpgid(self.pid)
        except PermissionError:
            return self.pid

    def send(self, data):
        try:
            data = data.encode() if isinstance(data, str) else data
            while data:  # a long write may be taken in parts (NetBSD's pty takes about a kilobyte at a time)
                data = data[os.write(self.fd, data):]
        except OSError as e:  # the child has gone and closed its end: NetBSD says EIO, Linux accepts the bytes
            if e.errno != 5:
                raise

    def graphics_answers(self):
        """Answer graphics commands that did not ask for silence, when the
        query that follows them arrives. `refuse` is the message given instead
        of OK."""
        for m in COMMAND.finditer(self.plain, self.seen):
            self.seen = m.end()
            keys = dict(k.split(b"=", 1) for k in m.group(1).split(b",") if b"=" in k)
            if keys.get(b"a") == b"q":
                if keys.get(b"i") != b"31":  # the one that ends a wait
                    self.send(self.owed + b"\x1b_Gi=" + keys[b"i"] + b";OK\x1b\\")
                    self.owed = b""
                continue
            if b"i" in keys or b"I" in keys:
                self.pending_command = keys
            first = self.pending_command
            if keys.get(b"m") == b"1" or keys.get(b"q") == b"2" or keys.get(b"a") == b"d" or first is None:
                continue
            self.pending_command = None
            if b"I" in first:
                head = b"i=%d,I=%s" % (900 + int(first[b"I"]), first[b"I"])
            else:
                head = b"i=" + first[b"i"]
            self.owed += b"\x1b_G" + head + b";" + (self.refuse or b"OK") + b"\x1b\\"

    def feed(self, data):
        self.raw += data
        self.plain = TMUX.sub(lambda m: m.group(1).replace(b"\x1b\x1b", b"\x1b"), self.raw)
        while self.plain.count(QUERY) > self.answered:
            self.answered += 1
            with_attributes = self.plain[self.plain.rindex(QUERY) + len(QUERY):].startswith(ATTRIBUTES)
            answer = b"" if self.graphics == "silent" or not with_attributes else b"\x1b[?62;4c"
            if self.graphics == "yes":
                answer = b"\x1b_Gi=31;OK\x1b\\" + answer
            if self.extra_before_answer or answer:
                self.send(self.extra_before_answer + answer)
        if self.graphics == "yes":
            self.graphics_answers()
        data = self.pending + data
        self.pending = b""
        i = 0
        while i < len(data):
            if data[i] == 0x1b:
                m = SEQUENCE.match(data, i)
                if not m:
                    if len(data) - i < 8192:
                        self.pending = data[i:]
                        return
                    i += 1
                    continue
                if m.group(2) is not None:
                    self.screen.control(m.group(1).decode(), m.group(2).decode())
                elif m.group(3) is not None and m.group(3).startswith(b"G"):
                    self.screen.pictures.append(m.group(3))
                i = m.end()
                continue
            j = data.find(b"\x1b", i)
            j = len(data) if j < 0 else j
            chunk = data[i:j]
            try:
                text = chunk.decode()
            except UnicodeDecodeError as e:
                if j == len(data) and e.start > len(chunk) - 4:
                    self.pending = chunk[e.start:]
                    chunk = chunk[:e.start]
                text = chunk.decode(errors="replace")
            for ch in text:
                self.screen.put(ch)
            i = j

    def pump(self, seconds):
        r, _, _ = select.select([self.fd], [], [], seconds)
        if not r:
            return False
        try:
            data = os.read(self.fd, 65536)
        except OSError:
            data = b""
        if not data:
            time.sleep(0.02)
            return False
        self.feed(data)
        return True

    def settle(self, quiet=0.3, limit=8.0):
        end = time.time() + limit
        last = time.time()
        while time.time() < end:
            if self.pump(0.05):
                last = time.time()
            elif time.time() - last >= quiet:
                break

    def expect(self, text, limit=6.0, where="screen"):
        end = time.time() + limit
        while True:
            have = self.screen.text() if where == "screen" else self.raw.decode(errors="replace")
            if text in have:
                return True
            if time.time() > end:
                return False
            self.pump(0.05)

    def mouse_modes(self):
        """The mouse reporting modes the program has on: 1000, 1002, 1003, 1006."""
        return [m for m in (1000, 1002, 1003, 1006) if self.screen.private.get(m)]

    def find(self, text, columns=None):
        """(column, row) of `text` on the screen, counted from 0; None if absent.
        With `columns`, only the first so many columns are searched."""
        for y, row in enumerate(self.screen.cells):
            x = "".join(row[:columns]).find(text)
            if x >= 0:
                return x, y
        return None

    def modes(self):
        """(canonical, echo) of the pty as the program left it."""
        lflag = termios.tcgetattr(self.fd)[3]
        return bool(lflag & termios.ICANON), bool(lflag & termios.ECHO)

    def wait(self, limit=6.0):
        end = time.time() + limit
        while time.time() < end:
            self.pump(0.05)
            pid, status = os.waitpid(self.pid, os.WNOHANG | os.WUNTRACED)
            if pid:
                if os.WIFSTOPPED(status):
                    return "stopped"
                self.status = os.waitstatus_to_exitcode(status)
                self.settle(0.1, 1)
                return self.status
        return None

    def close(self):
        if self.status is None:
            try:
                os.kill(self.pid, signal.SIGKILL)
                os.waitpid(self.pid, 0)
            except (ProcessLookupError, ChildProcessError):
                pass
        try:
            os.close(self.fd)
        except OSError:
            pass
