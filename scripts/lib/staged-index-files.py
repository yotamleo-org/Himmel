import os
from pathlib import Path
import re
import subprocess
import sys


def stream_blob(source, size, target, prefix=b""):
    remaining = size
    if target is None:
        while remaining:
            chunk = source.read(min(65536, remaining))
            if not chunk:
                raise ValueError("truncated staged blob")
            remaining -= len(chunk)
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    with target.open("wb") as handle:
        if prefix:
            handle.write(prefix)
        while remaining:
            chunk = source.read(min(65536, remaining))
            if not chunk:
                raise ValueError("truncated staged blob")
            handle.write(chunk)
            remaining -= len(chunk)


def snapshot(destination, paths, shell_only=False):
    entries = subprocess.check_output(["git", "ls-files", "-s", "-z"]).split(b"\0")
    objects = {}
    for entry in filter(None, entries):
        header, path = entry.split(b"\t", 1)
        if path in paths:
            mode, oid, stage = header.split()
            if stage != b"0":
                raise ValueError("unresolved index entry")
            objects[path] = mode, oid
    if objects.keys() != paths:
        raise ValueError("path missing from index")
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as git:
        try:
            for path, (mode, oid) in objects.items():
                if mode == b"160000":
                    continue
                git.stdin.write(oid + b"\n")
                git.stdin.flush()
                actual, kind, size = git.stdout.readline().split()
                total = int(size)
                if actual != oid or kind != b"blob":
                    raise ValueError("cannot read staged blob")
                file = destination / os.fsdecode(path)
                base = os.path.basename(path)
                if not shell_only or path.endswith((b".sh", b".bash")) or base in (b".shellcheckrc", b"shellcheckrc"):
                    stream_blob(git.stdout, total, file)
                else:
                    head_len = min(total, 8192)
                    head = git.stdout.read(head_len)
                    if len(head) != head_len:
                        raise ValueError("truncated staged blob")
                    target = file if re.match(rb"^#![^\n]*sh", head) else None
                    stream_blob(git.stdout, total - head_len, target, head)
                if git.stdout.read(1) != b"\n":
                    raise ValueError("truncated staged blob")
        finally:
            git.stdin.close()
        if git.wait():
            raise RuntimeError("git cat-file failed")


if __name__ == "__main__":
    args = sys.argv[1:]
    only_shell = False
    if args and args[0] == "--shell-only":
        only_shell = True
        args = args[1:]
    snapshot(Path(args[0]), set(filter(None, sys.stdin.buffer.read().split(b"\0"))), only_shell)
