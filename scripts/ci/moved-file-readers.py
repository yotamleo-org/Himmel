#!/usr/bin/env python3
"""Prints the programs that name a file a range deletes or moves, and the shell programs that load those.

Usage: moved-file-readers.py <base> <tree>   (run in the repository)
"""
import re
import subprocess
import sys
from collections import Counter, defaultdict

base, tree = sys.argv[1:]
PROGRAM = re.compile(r"\.(sh|bash|py|mjs|cjs|js|ts)$")
ASIDE = re.compile(r"(^|/)(fixtures|evidence|tests?)/|(^|/)test[-_][^/]*$|\.(test|spec)\.[a-z]+$")
LOADS = r"^[[:space:]]*# *shellcheck +source=|(^|[[:space:];&|{(])(\.|source)[[:space:]]+[^ ]*\.sh"


def git(*args, missing_ok=False):
    done = subprocess.run(["git", "-c", "core.quotePath=false", *args], stdout=subprocess.PIPE, text=True, errors="replace")
    if done.returncode > (1 if missing_ok else 0):
        sys.exit(done.returncode)
    return [line for line in done.stdout.splitlines() if line]


def grep(*args):
    found = git("grep", "--full-name", "--no-color", *args[:-1], args[-1], tree, "--", ":/", missing_ok=True)
    return [line[len(tree) + 1:] for line in found]


def name(path):
    return path.rsplit("/", 1)[-1]


gone = [p for p in git("diff", "--name-only", "--no-renames", "--diff-filter=D", base, tree)
        if not ASIDE.search(p) and not p.endswith(".md")]
if not gone:
    sys.exit(0)

times = Counter(name(p) for p in git("ls-tree", "-r", "--full-tree", "--name-only", base))
readers = set()
for path in gone:
    word = name(path) if times[name(path)] == 1 else path
    exact = r"(^|[^[:alnum:]_.-])" + re.escape(word).replace(r"\-", "-") + r"([^[:alnum:]_.-]|$)"
    readers.update(p for p in grep("-lE", "-e", exact) if PROGRAM.search(p) and not ASIDE.search(p))

shell = {p for p in git("ls-tree", "-r", "--full-tree", "--name-only", tree) if p.endswith(".sh")}
by_name = defaultdict(list)
for path in shell:
    by_name[name(path)].append(path)
loaders = defaultdict(set)
for line in grep("-E", "-e", LOADS):
    loader, _, text = line.partition(":")
    if loader not in shell or ASIDE.search(loader):
        continue
    for word in re.findall(r"[\w.-]+(?:/[\w.-]+)*\.sh", text):
        same = by_name[name(word)]
        target = word if word in shell else same[0] if len(same) == 1 else ""
        if target:
            loaders[target].add(loader)

todo = list(readers)
while todo:
    for loader in loaders[todo.pop()] - readers:
        readers.add(loader)
        todo.append(loader)
print("\n".join(sorted(readers)))
