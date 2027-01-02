"""The far half of pr-check-lint-away.sh: <folder with the pack> <base> <commit> <repository>. Removes the folder; the last line "LINTED <rc>" means the lints ended."""

import fcntl
import os
import shutil
import subprocess
import sys
import time

PLACES = 3
CACHE = os.path.expanduser("~/.cache/himmel/lint")
REPO = os.path.join(CACHE, "repo.git")
for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX",
             "GIT_IMPLICIT_WORK_TREE", "GIT_GRAFT_FILE", "GIT_REPLACE_REF_BASE", "GIT_SHALLOW_FILE", "GIT_CONFIG", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT"):
    os.environ.pop(name, None)
os.environ["LC_ALL"] = "C"
os.environ["CI"] = "true"


def git(*args, **more):
    subprocess.run(["git", "-C", REPO, *args], check=True, stdout=subprocess.DEVNULL, **more)


def held(name, seconds):
    until = time.monotonic() + seconds
    lock = os.open(os.path.join(CACHE, name), os.O_CREAT | os.O_WRONLY, 0o600)
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return lock
        except BlockingIOError:
            if time.monotonic() >= until:
                os.close(lock)
                return None
            time.sleep(0.1)


def place():
    for _ in range(50):
        for n in range(PLACES):
            if held(f"place.{n}", 0) is not None:
                return
        time.sleep(0.1)
    sys.exit("all places are taken")


def fetch(base, address):
    lock = held("repo.lock", 60)
    if lock is None:
        sys.exit("the copy of the repository is busy")
    if not os.path.isdir(REPO):
        subprocess.run(["git", "init", "-q", "--bare", REPO], check=True)
    if subprocess.run(["git", "-C", REPO, "cat-file", "-e", base + "^{commit}"], stderr=subprocess.DEVNULL).returncode:
        git("fetch", "-q", "--depth=1", address, f"+{base}:refs/lint/base")
    os.close(lock)


def main():
    folder, base, commit, address = sys.argv[1:]
    folder = os.path.realpath(folder)
    tree = os.path.join(folder, "tree")
    os.makedirs(CACHE, exist_ok=True)
    try:
        place()
        fetch(base, address)
        with open(os.path.join(folder, "pack"), "rb") as pack:
            git("index-pack", "--stdin", "--fix-thin", stdin=pack)
        git("worktree", "add", "-q", "--detach", tree, commit)
        program = os.path.join(folder, "lint-changed.sh")
        with open(program, "wb") as out:
            subprocess.run(["git", "-C", REPO, "show", base + ":scripts/ci/lint-changed.sh"], check=True, stdout=out)
        ran = subprocess.run(
            ["bash", program, os.path.join(folder, "scratch"), "HEAD^1", "HEAD^1"],
            cwd=tree, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        sys.stdout.buffer.write(ran.stdout.replace(os.fsencode(tree + "/"), b""))
        print(f"LINTED {ran.returncode}", flush=True)
    finally:
        shutil.rmtree(folder, ignore_errors=True)
        subprocess.run(["git", "-C", REPO, "worktree", "prune"], stderr=subprocess.DEVNULL)


main()
