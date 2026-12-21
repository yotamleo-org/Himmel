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
import shutil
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


def acquire(lock):
    deadline = time.monotonic() + 30
    nopid = 0
    errs = 0
    while True:
        old = os.umask(0o077)
        try:
            os.mkdir(lock, 0o700)
            return
        except FileExistsError:
            pass
        except OSError:
            if not lstat(lock):
                errs += 1
                if errs > 5:
                    fail("cannot create lock %s" % lock)
        finally:
            os.umask(old)
        st = lstat(lock)
        if st and (stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode)):
            refuse(lock)
        if st:
            owner = ""
            try:
                with open(os.path.join(lock, "pid"), "r") as fh:
                    owner = fh.read().strip()
            except OSError:
                pass
            if not (owner.isascii() and owner.isdigit()):
                nopid += 1
                stale = nopid > 150
            else:
                stale = not alive(int(owner))
            if stale:
                dead = "%s.dead.%d" % (lock, os.getpid())
                broke = False
                try:
                    os.rename(lock, dead)
                    broke = True
                    shutil.rmtree(dead, ignore_errors=True)
                except OSError:
                    pass
                nopid = 0
                if broke:
                    continue
        if time.monotonic() >= deadline:
            fail("timed out on lock %s" % lock)
        time.sleep(0.02)


def main():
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
    acquire(lock)
    try:
        with open(os.path.join(lock, "pid"), "w") as fh:
            fh.write("%d\n" % os.getpid())
        for p in (file, rot):
            st = lstat(p)
            if st and (stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode)):
                refuse(p)
        cur = lstat(file)
        size = cur.st_size if cur else 0
        if max_bytes > 0 and size > 0 and size + len(body) > max_bytes:
            os.rename(file, rot)
        try:
            fd = os.open(file, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        except OSError as e:
            if e.errno == errno.ELOOP:
                refuse(file)
            fail("cannot open %s: %s" % (file, e))
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                refuse(file)
            off = 0
            while off < len(body):
                off += os.write(fd, body[off:])
        finally:
            os.close(fd)
    finally:
        shutil.rmtree(lock, ignore_errors=True)


if __name__ == "__main__":
    main()
