#!/usr/bin/env python3
"""opened-trace.py <dir> <out-file> <recorder-pid> - which files under <dir> were opened (Linux inotify).

Prints READY once every directory under <dir> is watched. On SIGTERM it writes
<out-file>: sorted, unique, <dir>-relative paths of the regular files opened (an
exec is an open; a stat is not). A queue overflow or a failed watch exits 2 and
writes no file, so a partial list never exists. It exits 2 unless its parent is
<recorder-pid>; the kernel kills it when that parent exits, so it never outlives
the recorder. OPENED_TRACE_TEST_OVERFLOW=1
takes the overflow path on the first event; the kernel queue cap is a root-only
sysctl.
"""
import ctypes
import errno
import os
import select
import signal
import stat
import struct
import sys

IN_OPEN = 0x20
IN_MOVED_TO = 0x80
IN_CREATE = 0x100
IN_Q_OVERFLOW = 0x4000
IN_ONLYDIR = 0x01000000
IN_DONT_FOLLOW = 0x02000000
IN_ISDIR = 0x40000000
PR_SET_PDEATHSIG = 1
MASK = IN_OPEN | IN_CREATE | IN_MOVED_TO | IN_ONLYDIR | IN_DONT_FOLLOW


def die(msg):
    sys.stderr.write("opened-trace: %s\n" % msg)
    sys.exit(2)


def is_regular(path):
    try:
        return stat.S_ISREG(os.lstat(path).st_mode)
    except OSError:
        return False


def walk_error(exc):
    if exc.errno != errno.ENOENT:
        die("walk failed, errno %d" % exc.errno)


class Trace:
    def __init__(self, root, recorder):
        self.root = root
        self.real_root = os.path.realpath(root)
        self.wds = {}
        self.opened = set()
        self.test_overflow = os.environ.get("OPENED_TRACE_TEST_OVERFLOW") == "1"
        self.libc = ctypes.CDLL(None, use_errno=True)
        if self.libc.prctl(PR_SET_PDEATHSIG, signal.SIGKILL) != 0 or os.getppid() != recorder:
            die("cannot bind the tracer to its recorder")
        self.libc.inotify_add_watch.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32]
        self.fd = self.libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
        if self.fd < 0:
            die("inotify_init1 failed, errno %d" % ctypes.get_errno())

    def path(self, rel):
        return os.path.join(self.root, rel) if rel else self.root

    def contained(self, rel):
        real = os.path.realpath(self.path(rel))
        return real == self.real_root or real.startswith(self.real_root + b"/")

    def scan(self, top):
        """Return the directories and the files at and under <dir>/<top>."""
        dirs, files = [], []
        for here, _, names in os.walk(self.path(top), onerror=walk_error):
            rel = b"" if here == self.root else os.path.relpath(here, self.root)
            dirs.append(rel)
            files.extend(os.path.join(rel, n) for n in names)
        return dirs, files

    def watch(self, rel):
        wd = self.libc.inotify_add_watch(self.fd, self.path(rel), MASK)
        if wd < 0:
            if rel and ctypes.get_errno() == errno.ENOENT:
                return
            die("watch failed, errno %d" % ctypes.get_errno())
        self.wds.setdefault(wd, rel)

    def read_events(self):
        try:
            return os.read(self.fd, 65536)
        except BlockingIOError:
            return b""

    def drain(self):
        for buf in iter(self.read_events, b""):
            i = 0
            while i < len(buf):
                wd, mask, _, length = struct.unpack_from("iIII", buf, i)
                name = buf[i + 16:i + 16 + length].split(b"\0", 1)[0]
                i += 16 + length
                if mask & IN_Q_OVERFLOW or self.test_overflow:
                    die("queue overflow")
                if wd not in self.wds or not name:
                    continue
                rel = os.path.join(self.wds[wd], name)
                if mask & IN_ISDIR:
                    if mask & (IN_CREATE | IN_MOVED_TO) and self.contained(rel):
                        for d in self.scan(rel)[0]:
                            self.watch(d)
                elif mask & IN_OPEN:
                    self.opened.add(rel)


def main():
    if len(sys.argv) != 4 or not sys.argv[3].isdigit():
        die("usage: opened-trace.py <dir> <out-file> <recorder-pid>")
    out = sys.argv[2]
    trace = Trace(os.fsencode(os.path.abspath(sys.argv[1])), int(sys.argv[3]))

    dirs, files = trace.scan(b"")
    tree = {f for f in files if is_regular(trace.path(f))}
    for d in dirs:
        trace.watch(d)

    stop = []
    wake_r, wake_w = os.pipe()
    os.set_blocking(wake_w, False)
    signal.set_wakeup_fd(wake_w)
    signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
    print("READY", flush=True)

    stopping = False
    while not stopping:
        stopping = bool(stop)
        trace.drain()
        if stopping:
            continue
        if wake_r in select.select([trace.fd, wake_r], [], [])[0]:
            os.read(wake_r, 64)

    kept = sorted(p for p in trace.opened
                  if b"\n" not in p and (p in tree or (trace.contained(p) and is_regular(trace.path(p)))))
    with open(out + ".part", "wb") as fh:
        fh.write(b"".join(p + b"\n" for p in kept))
    os.replace(out + ".part", out)


if __name__ == "__main__":
    main()
