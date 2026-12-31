#!/usr/bin/env python3
"""record-reads.py --root DIR --out FILE -- CMD... - what each shell test reads.

Runs CMD under strace and follows every process of every test file it starts.
FILE gets one JSON line per test run: the paths under DIR that it opened or
started ("opened"), only saw ("seen"), looked for and did not find ("absent"),
the folders it listed ("listed"), and whether it read the repository through
git ("git"). Paths only, no file content. It chooses nothing.

A test run is the first `bash .../test-*.sh` in a chain of processes; anything
that test starts, another test file included, belongs to it. A run still going
when the trace ends is marked "overflow". The trace ends when every process has
ended, or GRACE seconds after CMD itself did: what a test left in the background
does not hold the recording. The exit code is CMD's. Linux with strace 5.9 or
newer.
"""
import json
import os
import re
import select
import signal
import subprocess
import sys
import time

CAP = 100000
GRACE = 10
OUT_FD = 200
KINDS = ("opened", "seen", "absent", "listed")
OPENS = ("open", "openat", "openat2", "creat", "execve", "execveat")
MOVES = ("rename", "renameat", "renameat2", "link", "linkat")
CLONES = ("clone", "clone3", "fork", "vfork")
STRING = r'"((?:[^"\\]|\\.)*)"'
FD_NOTE = r"<((?:[^>\\]|\\.)*)>"
PATH_ARG = re.compile(r"(?:\b(?:AT_FDCWD|\d+)" + FD_NOTE + r"(?:\(deleted\))?, )?" + STRING)
LINE = re.compile(r"^\s*(\d+)\s+(.*)$")
CALL = re.compile(r"^(\w+)\((.*)\)\s+= (-?\d+|\?)(.*)$")
NS_PID = re.compile(r"/\* (\d+) in strace's PID NS \*/")


def unescape(text):
    if "\\" not in text:
        return text
    raw = text.encode("utf-8", "surrogateescape").decode("unicode_escape")
    return raw.encode("latin-1", "replace").decode("utf-8", "replace")


def git_dirs(root):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    found = subprocess.run(["git", "-C", root, "rev-parse", "--git-dir", "--git-common-dir"],
                           capture_output=True, text=True, env=env, check=True).stdout.splitlines()
    return {os.path.realpath(os.path.join(root, d)) for d in found}


class Run:
    def __init__(self, suite):
        self.suite = suite
        self.pids = set()
        self.sets = {kind: set() for kind in KINDS}
        self.git = False
        self.overflow = False

    def add(self, kind, path):
        if len(self.sets[kind]) >= CAP and path not in self.sets[kind]:
            self.overflow = True
        else:
            self.sets[kind].add(path)


class Trace:
    def __init__(self, root, out, cwd):
        self.root = os.path.realpath(root)
        self.git_dirs = git_dirs(self.root)
        self.out = out
        self.procs = {}
        self.early = {}
        self.unfinished = {}
        self.runs = set()
        self.seen_suites = set()
        self.first_cwd = cwd
        self.first = None
        self.ended = None

    def rel(self, path):
        if path == self.root:
            return "."
        if not path.startswith(self.root + "/"):
            return None
        return path[len(self.root) + 1:]

    def note(self, run, kind, path):
        inside = [path[len(d) + 1:] for d in self.git_dirs if path.startswith(d + "/")]
        if inside and kind in ("opened", "listed"):
            if any(t in ("index", "packed-refs") or t.split("/")[0] in ("objects", "refs") for t in inside):
                run.git = True
        rel = self.rel(path)
        if rel is None or "node_modules" in rel.split("/") or rel == ".git" or rel.startswith(".git/"):
            return
        run.add(kind, rel)

    def feed(self, line):
        m = LINE.match(line.rstrip("\n"))
        if not m:
            return
        pid, body = int(m.group(1)), m.group(2)
        if not self.procs and not self.seen_suites:
            self.procs[pid] = [[self.first_cwd], None]
            self.first = pid
        if pid not in self.procs:
            self.early.setdefault(pid, []).append(line)
            return
        if body.startswith("+++ superseded by execve in pid "):
            other = int(body.split()[-2])
            if other in self.unfinished:
                self.unfinished[pid] = self.unfinished.pop(other)
            self.gone(other)
        elif body.startswith("+++"):
            if pid == self.first and self.ended is None:
                how = body.split()[3]
                self.ended = int(how) if how.isdigit() else 128 + getattr(signal, how, 0)
            self.gone(pid)
        elif body.endswith("<unfinished ...>"):
            self.unfinished[pid] = body[:-len("<unfinished ...>")].rstrip()
        elif body.startswith("<... "):
            head = self.unfinished.pop(pid, None)
            if head is not None:
                self.call(pid, head + body.split(" resumed>", 1)[-1])
        else:
            self.call(pid, body)

    def gone(self, pid):
        entry = self.procs.pop(pid, None)
        self.unfinished.pop(pid, None)
        if entry and entry[1]:
            entry[1].pids.discard(pid)
            if not entry[1].pids:
                self.write(entry[1])

    def write(self, run):
        self.runs.discard(run)
        row = {"suite": run.suite, "git": run.git, "overflow": run.overflow,
               "retried": run.suite in self.seen_suites}
        row.update({kind: sorted(run.sets[kind]) for kind in KINDS})
        self.seen_suites.add(run.suite)
        self.out.write(json.dumps(row) + "\n")
        self.out.flush()

    def call(self, pid, text):
        m = CALL.match(text)
        if not m:
            return
        name, args, ret, tail = m.groups()
        cwd, run = self.procs[pid]
        ok = ret != "?" and not ret.startswith("-")
        if name in CLONES:
            if ok and ret != "0":
                ns = NS_PID.search(tail)
                self.born(int(ns.group(1)) if ns else int(ret), cwd if "CLONE_FS" in args else [cwd[0]], run)
            return
        if name == "getcwd":
            return
        if name in ("fchdir", "getdents", "getdents64"):
            fd = re.match(r"^\d+" + FD_NOTE, args)
            if fd and ok:
                if name == "fchdir":
                    cwd[0] = unescape(fd.group(1))
                elif run:
                    self.note(run, "listed", unescape(fd.group(1)))
            return
        here = re.search(r"AT_FDCWD" + FD_NOTE, args)
        if here:
            cwd[0] = unescape(here.group(1))
        found = PATH_ARG.findall(args)
        if name in ("symlink", "symlinkat"):
            found = found[1:]
        elif name not in MOVES:
            found = found[:1]
        paths = []
        for base, path in found:
            path = unescape(path)
            if path:
                paths.append(os.path.normpath(os.path.join(unescape(base) if base else cwd[0], path)))
        if not paths:
            return
        if name == "chdir" and ok:
            cwd[0] = paths[0]
        if name == "execve" and ok and run is None:
            run = self.start(pid, cwd[0], args)
        if run is None:
            return
        if not ok:
            kind = "absent" if "ENOENT" in tail or "ENOTDIR" in tail else "seen"
            for path in paths:
                self.note(run, kind, path)
            return
        if name in OPENS or name in MOVES:
            if "O_DIRECTORY" in args:
                self.note(run, "seen", paths[0])
                return
            self.note(run, "opened", paths[0])
            link_target = re.match(r"^" + FD_NOTE, tail)
            if link_target:
                self.note(run, "opened", unescape(link_target.group(1)))
            for path in paths[1:]:
                self.note(run, "seen", path)
        else:
            for path in paths:
                self.note(run, "seen", path)

    def start(self, pid, cwd, args):
        argv = re.search(r"\[(.*?)\](?:, |\.\.\.)", args)
        words = [unescape(w) for w in re.findall(STRING, argv.group(1))] if argv else []
        if len(words) < 2 or os.path.basename(words[0]) != "bash":
            return None
        rest = words[1:]
        while rest[:1] and rest[0].startswith("-") and (rest[0].startswith("--") or "c" not in rest[0]):
            rest = rest[1:]
        if not rest or rest[0].startswith("-"):
            return None
        script = os.path.normpath(os.path.join(cwd, rest[0]))
        base = os.path.basename(script)
        rel = self.rel(script)
        if rel is None or not (base.startswith("test-") and base.endswith(".sh")):
            return None
        run = Run(rel)
        run.pids.add(pid)
        run.add("opened", rel)
        self.runs.add(run)
        self.procs[pid][1] = run
        return run

    def born(self, pid, cwd, run):
        self.procs[pid] = [cwd, run]
        if run:
            run.pids.add(pid)
        for line in self.early.pop(pid, []):
            self.feed(line)

    def close(self):
        for run in list(self.runs):
            sys.stderr.write("record-reads: %s: no exit seen for %d processes\n" % (run.suite, len(run.pids)))
            run.overflow = True
            self.write(run)


def follow(trace, read_end):
    """Feeds the trace until it ends (True) or CMD ended GRACE seconds ago (False)."""
    rest, deadline = b"", None
    while deadline is None or time.monotonic() < deadline:
        wait = None if deadline is None else max(0, deadline - time.monotonic())
        if not select.select([read_end], [], [], wait)[0]:
            break
        chunk = os.read(read_end, 1 << 16)
        if not chunk:
            return True
        *lines, rest = (rest + chunk).split(b"\n")
        for line in lines:
            trace.feed(line.decode("utf-8", "replace"))
        if deadline is None and trace.ended is not None:
            deadline = time.monotonic() + GRACE
    return False


def main(argv):
    if len(argv) < 6 or argv[0] != "--root" or argv[2] != "--out" or argv[4] != "--":
        sys.stderr.write("usage: record-reads.py --root DIR --out FILE -- CMD...\n")
        return 2
    root, out_path, cmd = argv[1], argv[3], argv[5:]
    read_end, write_end = os.pipe()
    os.dup2(write_end, OUT_FD)
    os.close(write_end)
    with open(out_path, "w", encoding="utf-8") as out:
        strace = subprocess.Popen(
            ["strace", "-f", "-y", "-q", "--seccomp-bpf", "--pidns-translation", "-s", "4096",
             "-e", "trace=%file,getdents,getdents64,fchdir,clone,clone3,fork,vfork",
             "-o", "/dev/fd/%d" % OUT_FD, "--"] + cmd,
            pass_fds=(OUT_FD,))
        os.close(OUT_FD)
        trace = Trace(root, out, os.getcwd())
        if follow(trace, read_end):
            rc = strace.wait()
        else:
            sys.stderr.write("record-reads: the command ended, a process it left behind did not; stopped waiting\n")
            strace.kill()
            strace.wait()
            rc = trace.ended
        trace.close()
    if trace.early:
        sys.stderr.write("record-reads: %d processes had no known parent\n" % len(trace.early))
    sys.stderr.write("record-reads: %d test files recorded\n" % len(trace.seen_suites))
    return rc if rc >= 0 else 128 - rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
