#!/usr/bin/env python3
# standalone-cli: operator — locked, size-bounded line append by hand; log-append.sh runs it, and test-log-append-parity.sh holds it byte-identical with log-append.mjs
"""Usage: log_append.py [--max-bytes N] [--] FILE LINE

Append LINE + newline to FILE under the lock directory FILE.lock; rotate
FILE to FILE.1 (one generation) when the append would pass N bytes
(0 = never). Every open, link, rename and unlink of FILE and its siblings
goes through one descriptor on FILE's directory and never follows a
symlink. Exit 0 ok, 2 refused (symlink / not regular), 64 usage, 1 other
failure.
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


def lstat(p, dfd=None):
    try:
        return os.stat(p, dir_fd=dfd, follow_symlinks=False)
    except OSError:
        return None


def same(a, b):
    return a is not None and b is not None and (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except PermissionError:
        return True
    except OSError:
        return False


def quietly(fn, *a, **k):
    try:
        fn(*a, **k)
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


def has_owner(lock):
    return any(n[2:].isascii() and n[2:].isdigit() for n in owner_files(lock))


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


def sweep(lock, aside):
    if quietly(os.rmdir, lock) or has_owner(lock):
        return
    if not quietly(os.rename, lock, aside):
        return
    st = lstat(aside)
    if st and stat.S_ISDIR(st.st_mode) and has_owner(aside):
        quietly(os.rename, aside, lock)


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
                    stale += 1
                    sweep(lock, "%s.stale.%d.%d" % (lock, os.getpid(), stale))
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
NO_EXCL_RENAME = (errno.EINVAL, errno.ENOSYS, errno.ENOTSUP, errno.EOPNOTSUPP)


def write_all(fd, body):
    off = 0
    while off < len(body):
        off += os.write(fd, body[off:])


def copy_new(src, dst, dfd):
    sfd = os.open(src, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dfd)
    try:
        if not stat.S_ISREG(os.fstat(sfd).st_mode):
            raise OSError(errno.EINVAL, "not a regular file", src)
        tfd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
        try:
            for chunk in iter(lambda: os.read(sfd, 65536), b""):
                write_all(tfd, chunk)
        except OSError:
            made = os.fstat(tfd)
            os.close(tfd)
            if same(made, lstat(dst, dfd)):
                quietly(os.unlink, dst, dir_fd=dfd)
            raise
        os.close(tfd)
    finally:
        os.close(sfd)
    quietly(os.unlink, src, dir_fd=dfd)


def rename_new(src, dst, dfd):
    try:
        import ctypes
        libc = ctypes.CDLL(None, use_errno=True)
        if sys.platform == "darwin":
            fn, flag = libc.renameatx_np, 0x4
        else:
            fn, flag = libc.renameat2, 0x1
    except (ImportError, OSError, AttributeError):
        copy_new(src, dst, dfd)
        return
    if fn(dfd, os.fsencode(src), dfd, os.fsencode(dst), flag) == 0:
        return
    e = ctypes.get_errno()
    if e in NO_EXCL_RENAME:
        copy_new(src, dst, dfd)
        return
    raise OSError(e, os.strerror(e), dst)


def place(src, dst, dfd):
    try:
        os.link(src, dst, src_dir_fd=dfd, dst_dir_fd=dfd, follow_symlinks=False)
    except OSError as e:
        if e.errno not in NO_LINK:
            raise
        rename_new(src, dst, dfd)


def drop_backup(bak, rot, dfd):
    b = lstat(bak, dfd)
    return b is None or (same(b, lstat(rot, dfd)) and quietly(os.unlink, bak, dir_fd=dfd))


def main():
    for sig, code in ((signal.SIGHUP, 129), (signal.SIGINT, 130), (signal.SIGTERM, 143)):
        signal.signal(sig, lambda _s, _f, c=code: sys.exit(c))
    file, line, max_bytes = parse(sys.argv[1:])
    body = os.fsencode(line) + b"\n"

    d = os.path.dirname(file) or "."
    name = os.path.basename(file)
    if not name:
        refuse(file)
    if not os.path.isdir(d):
        try:
            make_dirs(d)
        except OSError as e:
            if not os.path.isdir(d):
                fail("cannot create %s: %s" % (d, e))

    lock = file + ".lock"
    rot = file + ".1"
    rot_n = name + ".1"
    tmp_n = "%s.new.%d" % (name, os.getpid())
    bak_n = "%s.bak.%d" % (name, os.getpid())
    mine_p = acquire(lock)
    dfd = None
    try:
        try:
            dfd = os.open(d, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
        except OSError as e:
            fail("cannot open %s: %s" % (d, e))
        if not lstat(mine_p):
            fail("lost lock %s" % lock)
        for p, n in ((file, name), (rot, rot_n)):
            st = lstat(n, dfd)
            if st and (stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode)):
                refuse(p)
        cur = lstat(name, dfd)
        size = cur.st_size if cur else 0
        if max_bytes > 0 and size > 0 and size + len(body) > max_bytes:
            quietly(os.unlink, tmp_n, dir_fd=dfd)
            try:
                tfd = os.open(tmp_n, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
                try:
                    write_all(tfd, body)
                finally:
                    os.close(tfd)
            except OSError as e:
                fail("cannot stage %s.new.%d: %s" % (file, os.getpid(), e))
            if not lstat(mine_p):
                fail("lost lock %s" % lock)
            kept = lstat(rot_n, dfd) is not None
            if kept:
                try:
                    place(rot_n, bak_n, dfd)
                except OSError as e:
                    fail("cannot keep the archive %s: %s" % (rot, e))
            try:
                os.rename(name, rot_n, src_dir_fd=dfd, dst_dir_fd=dfd)
            except OSError as e:
                if kept and not lstat(rot_n, dfd):
                    quietly(os.rename, bak_n, rot_n, src_dir_fd=dfd, dst_dir_fd=dfd)
                if not drop_backup(bak_n, rot_n, dfd):
                    fail("cannot rotate %s: %s; the archive is kept as %s.bak.%d" % (file, e, file, os.getpid()))
                fail("cannot rotate %s: %s" % (file, e))
            try:
                place(tmp_n, name, dfd)
            except OSError as e:
                if quietly(place, rot_n, name, dfd):
                    if kept:
                        quietly(os.rename, bak_n, rot_n, src_dir_fd=dfd, dst_dir_fd=dfd)
                    else:
                        quietly(os.unlink, rot_n, dir_fd=dfd)
                fail("cannot replace %s: %s" % (file, e))
            quietly(os.unlink, bak_n, dir_fd=dfd)
            return
        try:
            fd = os.open(name, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=dfd)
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
        if dfd is not None:
            quietly(os.unlink, tmp_n, dir_fd=dfd)
            os.close(dfd)
        quietly(os.unlink, mine_p)
        quietly(os.rmdir, lock)


if __name__ == "__main__":
    main()
