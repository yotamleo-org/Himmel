#!/usr/bin/env python3
"""pty-run.py <seconds> <cmd>...: run <cmd> on a terminal, pass on its output and exit code, exit 124 on timeout.

pty.spawn never returns on macOS's own python3 3.9 once the output ends. PTY_INPUT is typed into the terminal first.
"""
import os
import pty
import signal
import sys

limit = int(sys.argv[1])
cmd = sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
os.write(fd, os.environ.get("PTY_INPUT", "").encode())


def expired(*_):
    os.killpg(pid, signal.SIGKILL)
    os.write(1, ("pty-run: timed out after %ss\n" % limit).encode())
    os._exit(124)


signal.signal(signal.SIGALRM, expired)
signal.alarm(limit)
while True:  # t13b-ok: ends with the command's output, and the alarm above kills it after <seconds>
    try:
        data = os.read(fd, 65536)
    except OSError:
        break
    if not data:
        break
    os.write(1, data)
code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
sys.exit(code if code >= 0 else 128 - code)
