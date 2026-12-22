#!/usr/bin/env python3
# standalone-cli: operator — locked, size-bounded line append by hand; test-log-append-parity.sh holds it byte-identical with log-append.sh and log-append.mjs
"""Usage: log_append.py [--max-bytes N] [--] FILE LINE

Same contract as log-append.sh: append LINE + newline to FILE under the lock
directory FILE.lock; rotate FILE to FILE.1 (one generation) when the append
would pass N bytes (0 = never). Exit 0 ok, 2 refused (symlink / not regular),
64 usage, 1 other failure.
"""
import errno
import os
import signal
import stat
import sys
import time


def usage():
    sys.stderr.write("usage: log_append.py [--max-bytes N] [--] FILE LINE\n")
    sys.exit(64)


def refuse(p):
    sys.stderr.write("log-append: refusing %s (symlink or not a regular file)\n" % p)
    sys.exit(2)


def fail(m):
    sys.stderr.write("log-append: %s\n" % m)
    sys.exit(1)


def lstat(p):
    try:
        return os.lstat(p)
    except OSError:
        return None


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except PermissionError:
        return True
    except OSError:
        return False


def quietly(fn, *a):
    try:
        fn(*a)
        return True
    except OSError:
        return False


def make_dirs(d):
    if os.path.isdir(d):
        return
    parent = os.path.dirname(d)
    if parent and parent != d:
        make_dirs(parent)
    old = os.umask(0o077)
    try:
        os.mkdir(d, 0o700)
    except FileExistsError:
        pass
    finally:
        os.umask(old)


def parse(argv):
    args = argv[:]
    mx = "0"
    while args:
        a = args[0]
        if a == "--max-bytes":
            if len(args) < 2:
                usage()
            mx = args[1]
            args = args[2:]
        elif a.startswith("--max-bytes="):
            mx = a[12:]
            args = args[1:]
        elif a == "--":
            args = args[1:]
            break
        elif a.startswith("-") and len(a) > 1:
            usage()
        else:
            break
    if len(args) != 2:
        usage()
    file, line = args
    if not file or not (mx.isascii() and mx.isdigit()) or len(mx) > 15 or "\n" in line:
        usage()
    return file, line, int(mx)


def owner_files(lock):
    try:
        return [n for n in os.listdir(lock) if n.startswith("p.")]
    except OSError:
        return []


def claim(lock, mine_p):
    try:
        fd = os.open(mine_p, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except OSError:
        return False
    try:
        os.write(fd, b"%d\n" % os.getpid())
    except OSError:
        quietly(os.unlink, mine_p)
        return False
    finally:
        os.close(fd)
    return True


def acquire(lock):
    mine_p = os.path.join(lock, "p.%d" % os.getpid())
    deadline = time.monotonic() + 30
    nopid = 0
    stale = 0
    errs = 0
    while time.monotonic() < deadline:
        made = False
        old = os.umask(0o077)
        try:
            os.mkdir(lock, 0o700)
            made = True
        except FileExistsError:
            pass
        except OSError:
            if not lstat(lock):
                errs += 1
                if errs > 5:
                    fail("cannot create lock %s" % lock)
        finally:
            os.umask(old)
        if made:
            if claim(lock, mine_p):
                if len(owner_files(lock)) == 1:
                    return mine_p
                quietly(os.unlink, mine_p)
            else:
                quietly(os.rmdir, lock)
            time.sleep(0.02)
            continue
        st = lstat(lock)
        if st and (stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode)):
            refuse(lock)
        if st:
            owner = next((n[2:] for n in owner_files(lock) if n[2:].isascii() and n[2:].isdigit()), None)
            if owner is None:
                nopid += 1
                if nopid > 150:
                    nopid = 0
                    if not quietly(os.rmdir, lock) and not any(n[2:].isascii() and n[2:].isdigit() for n in owner_files(lock)):
                        stale += 1
                        quietly(os.rename, lock, "%s.stale.%d.%d" % (lock, os.getpid(), stale))
                    continue
            else:
                nopid = 0
                if not alive(int(owner)):
                    if quietly(os.unlink, os.path.join(lock, "p." + owner)):
                        quietly(os.rmdir, lock)
                    continue
        time.sleep(0.02)
    fail("timed out on lock %s" % lock)


NO_LINK = (errno.EPERM, errno.ENOTSUP, errno.EOPNOTSUPP, errno.EXDEV, errno.ENOSYS)


def place(src, dst):
    try:
        os.link(src, dst)
    except OSError as e:
        if e.errno not in NO_LINK or lstat(dst):
            raise
        os.rename(src, dst)


def write_all(fd, body):
    off = 0
    while off < len(body):
        off += os.write(fd, body[off:])


def main():
    for sig, code in ((signal.SIGHUP, 129), (signal.SIGINT, 130), (signal.SIGTERM, 143)):
        signal.signal(sig, lambda _s, _f, c=code: sys.exit(c))
    file, line, max_bytes = parse(sys.argv[1:])
    body = os.fsencode(line) + b"\n"

    d = os.path.dirname(file) or "."
    if not os.path.isdir(d):
        try:
            make_dirs(d)
        except OSError as e:
            if not os.path.isdir(d):
                fail("cannot create %s: %s" % (d, e))

    lock = file + ".lock"
    rot = file + ".1"
    tmp = "%s.new.%d" % (file, os.getpid())
    bak = "%s.bak.%d" % (file, os.getpid())
    mine_p = acquire(lock)
    try:
        if not lstat(mine_p):
            fail("lost lock %s" % lock)
        for p in (file, rot):
            st = lstat(p)
            if st and (stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode)):
                refuse(p)
        cur = lstat(file)
        size = cur.st_size if cur else 0
        if max_bytes > 0 and size > 0 and size + len(body) > max_bytes:
            quietly(os.unlink, tmp)
            try:
                tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
                try:
                    write_all(tfd, body)
                finally:
                    os.close(tfd)
            except OSError as e:
                fail("cannot stage %s: %s" % (tmp, e))
            if not lstat(mine_p):
                fail("lost lock %s" % lock)
            kept = lstat(rot) is not None
            if kept:
                try:
                    place(rot, bak)
                except OSError as e:
                    fail("cannot keep the archive %s: %s" % (rot, e))
            try:
                os.rename(file, rot)
            except OSError as e:
                if kept and not lstat(rot):
                    quietly(os.rename, bak, rot)
                quietly(os.unlink, bak)
                fail("cannot rotate %s: %s" % (file, e))
            try:
                place(tmp, file)
            except OSError as e:
                if quietly(place, rot, file):
                    if kept:
                        quietly(os.rename, bak, rot)
                    else:
                        quietly(os.unlink, rot)
                fail("cannot replace %s: %s" % (file, e))
            quietly(os.unlink, bak)
            return
        try:
            fd = os.open(file, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        except OSError as e:
            if e.errno in (errno.ELOOP, errno.ENXIO):
                refuse(file)
            fail("cannot open %s: %s" % (file, e))
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                refuse(file)
            try:
                write_all(fd, body)
            except OSError as e:
                fail("cannot append to %s: %s" % (file, e))
        finally:
            os.close(fd)
    finally:
        quietly(os.unlink, tmp)
        quietly(os.unlink, mine_p)
        quietly(os.rmdir, lock)


if __name__ == "__main__":
    main()
