import os
from pathlib import Path
import subprocess
import sys


def snapshot(destination, paths):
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
                if actual != oid or kind != b"blob":
                    raise ValueError("cannot read staged blob")
                content = git.stdout.read(int(size))
                if len(content) != int(size) or git.stdout.read(1) != b"\n":
                    raise ValueError("truncated staged blob")
                file = destination / os.fsdecode(path)
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_bytes(content)
        finally:
            git.stdin.close()
        if git.wait():
            raise RuntimeError("git cat-file failed")


if __name__ == "__main__":
    snapshot(Path(sys.argv[1]), set(filter(None, sys.stdin.buffer.read().split(b"\0"))))
