#!/usr/bin/env python3
"""pty-record.py - runs one command on a pseudo-terminal and records it the way util-linux `script` does.

    python3 -I pty-record.py --log-out <raw> --log-timing <timing> [--size <cols>x<rows>] -- <command> [args...]

<raw> holds a one-line header, then every byte the command wrote to its terminal, then a one-line footer.
<timing> holds one `O <delay> <bytes>` line per chunk (the advanced timing format render.mjs parseTiming reads).
The exit status is the command's own; a command killed by a signal gives 128 plus the signal number.
"""
import errno
import fcntl
import os
import pty
import select
import signal
import struct
import sys
import termios
import time


def die(msg):
    sys.stderr.write('pty-record: %s\n' % msg)
    sys.exit(2)


USAGE = 'usage: pty-record.py --log-out <file> --log-timing <file> [--size <cols>x<rows>] -- <command> [args...]'


def parse(argv):
    opts = {}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == '--':
            return opts, argv[i + 1:]
        if a in ('--log-out', '--log-timing', '--size') and i + 1 < len(argv):
            opts[a] = argv[i + 1]
            i += 2
            continue
        die(USAGE)
    die(USAGE)


def status_code(status):
    if os.WIFEXITED(status):
        return os.WEXITSTATUS(status)
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return 1


def main():
    opts, cmd = parse(sys.argv[1:])
    raw_path, timing_path = opts.get('--log-out'), opts.get('--log-timing')
    if not raw_path or not timing_path or not cmd:
        die(USAGE)
    winsize = None
    if '--size' in opts:
        cols, sep, rows = opts['--size'].partition('x')
        if not (sep and cols.isdigit() and rows.isdigit()):
            die(USAGE)
        winsize = struct.pack('HHHH', int(rows), int(cols), 0, 0)
    raw = open(raw_path, 'wb', buffering=0)
    timing = open(timing_path, 'wb', buffering=0)
    stamp = time.strftime('%a %b %d %H:%M:%S %Y', time.gmtime())
    raw.write(('Script started on %s\n' % stamp).encode('ascii'))

    pid, master = pty.fork()
    if pid == 0:
        try:
            if winsize is not None:
                fcntl.ioctl(0, termios.TIOCSWINSZ, winsize)
            os.execvp(cmd[0], cmd)
        except OSError as e:
            sys.stderr.write('pty-record: %s: %s\n' % (cmd[0], e.strerror))
            os._exit(127)

    def stop(signum, _frame):
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(pid, sig)
            except OSError:
                pass
            if sig == signal.SIGTERM:
                time.sleep(0.2)
        os._exit(128 + signum)

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    signal.signal(signal.SIGINT, stop)

    last = time.monotonic()
    try:
        while True:  # t13b-ok: ends when the pty closes or the recorder is stopped
            ready, _, _ = select.select([master], [], [], 0.5)
            if not ready:
                continue
            try:
                data = os.read(master, 65536)
            except OSError as e:
                if e.errno == errno.EIO:
                    break
                raise
            if not data:
                break
            now = time.monotonic()
            if raw.write(data) != len(data):
                raise OSError(errno.EFBIG, 'short write')
            timing.write(('O %.6f %d\n' % (now - last, len(data))).encode('ascii'))
            last = now
    except OSError as e:
        if e.errno == errno.EFBIG:
            try:
                os.killpg(pid, signal.SIGKILL)
            except OSError:
                pass
            os._exit(153)
        raise

    _, status = os.waitpid(pid, 0)
    try:
        raw.write(('\nScript done on %s\n' % time.strftime('%a %b %d %H:%M:%S %Y', time.gmtime())).encode('ascii'))
        raw.close()
        timing.close()
    except OSError:
        pass
    sys.exit(status_code(status))


if __name__ == '__main__':
    main()
