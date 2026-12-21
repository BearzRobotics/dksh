"""Tiny pty driver for the interactive tests (SPEC 10)."""
import os, pty, select, time, signal, fcntl, termios, struct, re

class Session:
    def __init__(self, argv, env=None, cwd=None, cols=100):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            # A job started with & from a script has SIGINT and SIGQUIT ignored, and exec keeps that: Ctrl-C would do
            # nothing in the program under test, however the suite was started.
            signal.signal(signal.SIGINT, signal.SIG_DFL)
            signal.signal(signal.SIGQUIT, signal.SIG_DFL)
            signal.signal(signal.SIGHUP, signal.SIG_DFL)  # the same when the tests run under nohup
            if cwd:
                os.chdir(cwd)
            e = dict(os.environ)
            # Tests do not read the system's /etc/dksh, which a developer may have installed.
            e["DKSH_SYSCONFDIR"] = "/nonexistent-dksh-sysconfdir"
            e.update(env or {})
            # A test does not read the machine's own /etc/dksh (a developer may
            # have installed one): unless the test names a directory, there is none.
            e.setdefault("DKSH_SYSCONFDIR", "/nonexistent-dksh-sysconfdir")
            os.execve(argv[0], argv, e)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, cols, 0, 0))
        os.set_blocking(self.fd, False)
        self.buf = b""

    def send(self, data):
        if isinstance(data, str):
            data = data.encode()
        deadline = time.time() + 120
        try:
            while data:  # a long write may be taken in parts (NetBSD's and macOS's pty take about a kilobyte at a time);
                # what the shell echoes meanwhile is read, or both sides wait for the other for ever. The write must not
                # block either (macOS says "writable" and then waits for room for the whole piece), so it is not.
                if time.time() > deadline:
                    raise TimeoutError("the shell took no more input for 120 s (%d bytes left)" % len(data))
                r, w, _ = select.select([self.fd], [self.fd], [], 0.5)
                if r:
                    try:
                        self.buf += os.read(self.fd, 65536)
                    except (OSError, BlockingIOError):
                        pass
                if w:
                    try:
                        n = os.write(self.fd, data[:1024])
                        data = data[n:]
                    except BlockingIOError:
                        pass
        except OSError as e:  # the child has gone and closed its end: NetBSD says EIO, Linux accepts the bytes
            if e.errno != 5:
                raise

    def read(self, timeout=1.0):
        """Read whatever arrives until `timeout` seconds of silence."""
        out = b""
        end = time.time() + timeout
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.05)
            if r:
                try:
                    d = os.read(self.fd, 65536)
                except BlockingIOError:
                    continue
                except OSError:
                    break
                if not d:
                    break
                out += d
                end = time.time() + timeout
        self.buf += out
        return out.decode(errors="replace")

    def expect(self, text, timeout=3.0):
        end = time.time() + timeout
        while time.time() < end:
            if text.encode() in self.buf:
                return True
            self.read(0.2)
        return text.encode() in self.buf

    def clear(self):
        self.buf = b""

    def text(self):
        return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", self.buf.decode(errors="replace")).replace("\r", "")

    def close(self):
        try:
            os.kill(self.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            os.waitpid(self.pid, 0)
        except ChildProcessError:
            pass
        os.close(self.fd)
