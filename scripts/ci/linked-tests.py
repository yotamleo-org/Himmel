#!/usr/bin/env python3
"""Prints the shell tests that read or copy a changed file without naming it by its path from the root.

Usage: linked-tests.py <base or ""> <tree or ""> < changed paths   (in the repository; without <tree>: the index)
One line per test: the test, the reason, and its seconds when it is left to the full run. That is a test
longer than LONGEST that does not name the changed file. A test counts when it, a library it loads or a
test it starts

- loads the file, names it by a path relative to its own folder, or copies it; a library also by a path from the root,
- copies the folder of the file; a folder that MANY tests copy counts only for a file that a program
  the test names loads, directly or through others,
- names a program that reads a file which the range from <base> deletes or moves.
"""
import posixpath
import re
import subprocess
import sys
from collections import Counter, defaultdict

MANY = 20
LONGEST = 300
TEST = re.compile(r"(^|/)test[-_][^/]*\.sh$")
ASIDE = re.compile(r"(^|/)(fixtures|evidence)/")
ANY_TEST = re.compile(r"(^|/)test[-_][^/]*$|\.(test|spec)\.[a-z]+$")
WORD = re.compile(r'(?:\$\{?\w+\}?"?/|\.{1,2}/)?[\w.-]+(?:/[\w.-]+)*')
ROOTED = re.compile(r'^\$\{?\w+\}?"?/')
FROM_ROOT = re.compile(r'^(?!\s*#).*?\$\{?\w+\}?"?/[\w.-]+/', re.M)
IN_ROOT = re.compile(r'\$\{?\w+\}?"?/([\w.-]+(?:/[\w.-]+)+)')
LOADS = re.compile(r"shellcheck +source=|(^|[\s;&|{(])(\.|source)\s+\S*\.sh")
COPIES = re.compile(r"(^|[\s;&|{(])cp\s")
COPIES_FOLDER = re.compile(r"(^|[\s;&|{(])cp\s+-[a-zA-Z]*[rRa]")


def git(*args, send=None, ok=(0,)):
    done = subprocess.run(["git", "-c", "core.quotePath=false", *args], input=send, stdout=subprocess.PIPE)
    if done.returncode not in ok:
        sys.exit("linked-tests: git " + args[0] + " failed")
    return done.stdout


def lines(*args, **more):
    return [line for line in git(*args, **more).decode(errors="replace").splitlines() if line]


base, tree = sys.argv[1:]
blobs = {}
for line in lines("ls-tree", "-r", "--full-tree", tree) if tree else lines("ls-files", "-s", "--full-name", "--", ":/"):
    meta, path = line.split("\t", 1)
    blobs[path] = meta.split()[2 if tree else 1]
folders = set()
for path in blobs:
    while "/" in path:
        path = path.rsplit("/", 1)[0]
        folders.add(path)

shell = [p for p in blobs if p.endswith(".sh") and not ASIDE.search(p)]
text = {}
raw = git("cat-file", "--batch", send="".join(blobs[p] + "\n" for p in shell).encode())
at = 0
for path in shell:
    end = raw.index(b"\n", at)
    size = int(raw[at:end].split()[2])
    text[path] = raw[end + 1:end + 1 + size].decode(errors="replace")
    at = end + 2 + size

same_name = defaultdict(list)
for path in blobs:
    same_name[posixpath.basename(path)].append(path)
loads, starts, reads, copies = (defaultdict(set) for _ in range(4))
for path, content in text.items():
    here = posixpath.dirname(path)
    for line in content.split("\n"):
        if not (".sh" in line or "../" in line or "cp " in line) or (line.lstrip().startswith("#") and "shellcheck source=" not in line):
            continue
        load, copy, whole = LOADS.search(line), COPIES.search(line), COPIES_FOLDER.search(line)
        for word in WORD.findall(line):
            plain = ROOTED.sub("", word)
            found = {plain} if plain in blobs or plain in folders else set()
            if plain != word or plain.startswith(".") or ("/" not in plain and plain.endswith(".sh")):
                found.add(posixpath.normpath(posixpath.join(here, plain)))
            found = {p for p in found if p != path and (p in blobs or p in folders)}
            if load and not found and len(same_name[posixpath.basename(plain)]) == 1:
                found = set(same_name[posixpath.basename(plain)]) - {path}
            for target in found:
                if target in folders:
                    if whole and "/" in target:
                        copies[path].add(target)
                elif load and target.endswith(".sh"):
                    loads[path].add(target)
                elif TEST.search(target):
                    if TEST.search(path) and re.search(r"(^|[\s;&|(])(exec|bash)\s[^#]*" + re.escape(posixpath.basename(target)), line):
                        starts[path].add(target)
                elif copy or "../" in word:
                    reads[path].add(target)


for path, content in text.items():
    if not TEST.search(path):
        for line in FROM_ROOT.finditer(content):
            end = content.find("\n", line.end())
            for plain in IN_ROOT.findall(content[line.start():end if end > 0 else None]):
                if plain in blobs and plain != path and plain not in loads[path] and not TEST.search(plain):
                    reads[path].add(plain)


def closure(first, *edges):
    seen, todo = set(first), list(first)
    while todo:
        path = todo.pop()
        for edge in edges:
            for target in edge[path] - seen:
                seen.add(target)
                todo.append(target)
    return seen


def programs_named(path):
    for name in set(re.findall(r"[\w.-]+\.sh", text.get(path, ""))):
        known = [p for p in same_name[name] if p in text and not TEST.search(p)]
        near = [p for p in known if posixpath.dirname(p) == posixpath.dirname(path)]
        yield from near or (known if len(known) == 1 else [])


LISTED = "scripts/ci/non-test-files.txt"
no_test = {row.split("\t")[0] for row in git("cat-file", "blob", blobs[LISTED]).decode().splitlines()} if LISTED in blobs else set()
tests = [p for p in shell if TEST.search(p) and p not in no_test]
parts = {t: closure([t], loads, starts) for t in tests}
copied = {t: {folder for p in parts[t] for folder in copies[p]} for t in tests}
popular = Counter(folder for t in tests for folder in copied[t])
named = {}


def programs(test):
    if test not in named:
        named[test] = {p for part in parts[test] for p in programs_named(part)}
    return named[test]


changed = {p for p in sys.stdin.read().splitlines() if p and not ANY_TEST.search(p) and not ASIDE.search(p)}
readers = {}
if base:
    gone = [p for p in lines("diff", "--name-only", "--no-renames", "--diff-filter=D", base, *([tree] if tree else ["--cached"]))
            if not ANY_TEST.search(p) and not ASIDE.search(p) and not p.endswith(".md")]
    before = Counter(posixpath.basename(p) for p in lines("ls-tree", "-r", "--full-tree", "--name-only", base)) if gone else {}
    for path in gone:
        name = posixpath.basename(path)
        exact = re.compile(r"(?<![\w.-])" + re.escape(name if before[name] == 1 else path) + r"(?![\w.-])")
        for program in text:
            if not TEST.search(program) and exact.search(text[program]):
                readers[program] = path

why, by_name = {}, set()
for test in tests:
    for path in sorted(changed | set(readers)):
        over = {f for f in copied[test] if path.startswith(f + "/")}
        if path in parts[test]:
            reason, close = "loads " + path, path in changed
        elif any(path in reads[p] for p in parts[test]):
            reason, close = "reads or copies " + path, path in changed
        elif over and (min(popular[f] for f in over) <= MANY or path in closure(programs(test), loads)):
            reason = "copies the folder of " + path
            word = re.compile(r"(?<![\w.-])" + re.escape(posixpath.basename(path)) + r"(?![\w.-])")
            close = path in changed and any(word.search(text[p]) for p in parts[test])
        elif path in readers and path in programs(test):
            reason, close = "names " + path, False
        else:
            continue
        if path not in changed:
            reason += ", which reads the moved " + readers[path]
        if close or test not in why:
            why[test] = reason
        if close:
            by_name.add(test)
            break

seconds = {}
for line in git("cat-file", "blob", blobs["scripts/ci/suite-durations.tsv"]).decode().splitlines() if "scripts/ci/suite-durations.tsv" in blobs else []:
    test, _, value = line.partition("\t")
    if value.isdigit():
        seconds[test] = int(value)
for test in sorted(why):
    print(test, why[test], seconds[test] if seconds.get(test, 0) > LONGEST and test not in by_name else "", sep="\t")
