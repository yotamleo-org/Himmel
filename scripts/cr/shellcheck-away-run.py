import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time

TREE = {}
WORD = re.compile(r"[\w./+@-]+")
LOAD = re.compile(r"source=|(?:^|[\s;&|({!])(?:\.|source)\s")
CACHE = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"), "himmel")


def loaded(path):
    with open(path, encoding="utf-8", errors="surrogateescape") as stream:
        text = stream.read().replace("\\\n", " ")
    for line in filter(LOAD.search, text.split("\n")):
        for word in WORD.findall(line):
            yield from TREE.get(os.path.basename(word).lower(), ())


def stored(run, options, path):
    files, queue = {path}, [path]
    while queue:
        new = set(loaded(queue.pop())) - files
        files |= new
        queue.extend(new)
    while path:
        path = os.path.dirname(path)
        files.update(rc for rc in (os.path.join(path, ".shellcheckrc"), os.path.join(path, "shellcheckrc")) if os.path.isfile(rc))
    digest = hashlib.sha256(json.dumps([run, options]).encode())
    for name in sorted(files):
        with open(name, "rb") as stream:
            digest.update(f"\n{name!a} {hashlib.sha256(stream.read()).hexdigest()}".encode())
    return os.path.join(CACHE, "shellcheck-clean", digest.hexdigest())


def room():
    if shutil.which("vm_stat"):
        said = subprocess.check_output(["vm_stat"], text=True)
        pages = sum(int(n) for n in re.findall(r"^Pages (?:free|inactive|speculative|purgeable): +(\d+)", said, re.M))
        return pages * int(re.search(r"page size of (\d+)", said)[1]) >= 8 << 30
    return not shutil.which("free") or int(subprocess.check_output(["free", "-g"]).split()[12]) >= 4


def place(places, until):
    start = told = time.monotonic()
    while time.monotonic() < until:
        for n in range(places):
            slot = os.open(os.path.join(CACHE, f"shellcheck-slot.{n}"), os.O_CREAT | os.O_WRONLY, 0o600)
            try:
                fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                os.close(slot)
                continue
            if n == 0 or room():
                return slot
            os.close(slot)
        if time.monotonic() > told + 30:
            told = time.monotonic()
            print(f"ShellCheck waits for a free place, {told - start:.0f} s so far", file=sys.stderr, flush=True)
        time.sleep(0.5 if time.monotonic() < start + 30 else 0.05)
    sys.exit(75)


def main():
    places, seconds, run, *given = sys.argv[1:]
    until = time.monotonic() + int(seconds)
    options, files = given[:given.index("--") + 1], given[given.index("--") + 1:]
    os.makedirs(os.path.join(CACHE, "shellcheck-clean"), exist_ok=True)
    found = []
    for folder, _, names in os.walk("."):
        for name in names:
            path = os.path.normpath(os.path.join(folder, name))
            if os.path.isfile(path):
                TREE.setdefault((WORD.findall(name.lower()) or [name])[-1], []).append(path)
    for path in files:
        clean = stored(run, options, path)
        if os.path.exists(clean):
            os.utime(clean)
            continue
        slot = place(int(places), until)
        said = subprocess.run([run, *options, path], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, pass_fds=[slot])
        os.close(slot)
        if said.returncode not in (0, 1):
            return max(said.returncode, 2)
        rows = json.loads(said.stdout or "null")
        if not isinstance(rows, list) or bool(rows) != (said.returncode == 1):
            return 2
        if not rows:
            with open(clean, "w"):
                pass
        found += rows
    print(json.dumps(found))
    return 1 if found else 0


sys.exit(main())
