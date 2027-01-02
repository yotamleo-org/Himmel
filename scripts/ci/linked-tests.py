#!/usr/bin/env python3
"""Prints the tests that read or copy a changed file without naming it by its path from the root.

Usage: linked-tests.py <base or ""> <tree or ""> < changed paths   (in the repository; without <tree>: the index)
       linked-tests.py --unclear <tree or "">   the places where a test names a file behind a variable that
                                                this program cannot follow, so a change to it would not start the test
One line per test: the test, the reason, and its seconds when it is left to the full run. That is a test
longer than LONGEST that does not name the changed file. A test counts when it, a library it loads or a
test it starts

- loads the file, names it by a path relative to its own folder, or copies it; a library also by a path from the root,
- names it behind a variable that holds a folder of the repository ("$DOCS/page.md"), or names such a folder and the file;
  the folder may also be written out from the root ("scripts/lib", then "tool.py"),
  or takes all files of one kind there ("$DOCS/*.md"), when they are not more than FEW,
- copies the folder of the file; a folder that MANY tests copy counts only for a file that a program
  the test names loads, directly or through others,
- names a program that reads a file which the range from <base> deletes or moves.

A JavaScript or TypeScript test outside a package counts when it, or a module it reaches by relative imports, imports the
file or names it beside itself or from the root; a file that more than MANY tests reach so counts for none of them.
"""
import fnmatch
import posixpath
import re
import subprocess
import sys
from collections import Counter, defaultdict

MANY = 20
FEW = 30
LONGEST = 300
TEST = re.compile(r"(^|/)test[-_][^/]*\.sh$")
ASIDE = re.compile(r"(^|/)(fixtures|evidence)/")
ANY_TEST = re.compile(r"(^|/)test[-_][^/]*$|\.(test|spec)\.[a-z]+$")
WORD = re.compile(r'(?:\$\{?\w+\}?"?/|\.{1,2}/)?[\w.-]+(?:/[\w.-]+)*')
ROOTED = re.compile(r'^\$\{?\w+\}?"?/')
FROM_ROOT = re.compile(r'^(?!\s*#).*?\$\{?\w+\}?"?/[\w.-]+/', re.M)
IN_ROOT = re.compile(r'\$\{?\w+\}?"?/([\w.-]+(?:/[\w.-]+)+)')
LOADS = re.compile(r"shellcheck +source=|(^|[\s;&|{(])(\.|source)\s+\S*\.sh")
LOADS_BESIDE = re.compile(r"(^|[\s;&|{(])(\.|source)\s+\"?\$\(dirname \S+\)\S*\.sh")
ASSIGNED = re.compile(r"^[ \t]*(?:local |export |readonly )?([A-Za-z_]\w*)=([^\s;][^;\n]*)", re.M)
DEFAULT = re.compile(r'^"?\$\{\w+:?-(.*?)\}"?(?:\s|;|$)')
OWN_FOLDER = re.compile(r'dirname[^)]*(?:\$0|BASH_SOURCE|\$\{0)[^)]*\)+"?((?:/[\w.-]+)*)')
FOLDER_OF = re.compile(r'dirname (?:-- )?"?\$\{?(\w+)\}?((?:/[\w.@-]+)*)"?\)"?((?:/[\w.-]+)*)')
OTHER_FOLDER = re.compile(r'^"?(?:\$\(cd (?:-P |-- |-P -- )?"?)?\$\{?(\w+)\}?"?((?:/[\w.@-]+)*)"?'
                          r'(?:(?: >/dev/null(?: 2>&1)?)? && pwd(?: -P)?\)"?)?(?:\s*(?:\|\||&&|;|#).*)?$')
AFTER = re.compile(r'pwd(?: -P)?\)"?((?:/[\w.@-]+)+)')
PLAIN = re.compile(r"""^["']?([\w.@-]+(?:/[\w.@-]+)+)["']?(?:\s|;|$)""")
BEHIND = re.compile(r'\$\{?([A-Za-z_]\w*)\}?"?((?:"?/"?[\w.@*?-]+)+)')
WRITTEN_OUT = re.compile(r"(?<![\w./@-])[\w.@-]+(?:/[\w.@-]+)+")
FILE_NAME = re.compile(r"[\w.@-]+")
FIRST_WORD = re.compile(r'(?:"[^"]*"|[^\s"])*')
SCRATCH = re.compile(r"mktemp|tmp_mkdir|tmpdir")
VARIABLE = re.compile(r"\$\{?([A-Za-z_]\w*)")
SCRIPT = re.compile(r"\.(mjs|cjs|js|ts|tsx)$")
SCRIPT_TEST = re.compile(r"(^|/)test[-_][^/]*\.(mjs|js)$|\.(test|spec)\.(mjs|js|ts|tsx)$")
NEXT_TO = re.compile(r"""['"](\.{1,2}/[^'"\n]+)['"]""")
IMPORT = re.compile(r"(?:from|import|require)\s*\(?\s*$")
NAMES = re.compile(r"""['"]((?:\.{1,2}/)*[\w.@-]+(?:/[\w.@-]+)*\.\w+)['"]""")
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
unclear = base == "--unclear"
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


def contents(paths):
    raw = git("cat-file", "--batch", send="".join(blobs[p] + "\n" for p in paths).encode())
    found, at = {}, 0
    for path in paths:
        end = raw.index(b"\n", at)
        size = int(raw[at:end].split()[2])
        found[path] = raw[end + 1:end + 1 + size].decode(errors="replace")
        at = end + 2 + size
    return found


text = contents(shell)
same_name = defaultdict(list)
for path in blobs:
    same_name[posixpath.basename(path)].append(path)
loads, beside, starts, reads, copies = (defaultdict(set) for _ in range(5))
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
                elif target.endswith(".sh") and LOADS_BESIDE.search(line):
                    beside[path].add(target)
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


def joined(folder, rest):
    path = posixpath.normpath(posixpath.join(folder, rest.lstrip("/")))
    return "" if path == "." else path


def assignments(path):
    """Each variable a script sets: its name, the variable it is built from, the part below that whose folder is meant, and what follows."""
    for name, value in ASSIGNED.findall(text[path]):
        default = DEFAULT.match(value)
        value = default.group(1) if default else value
        after = AFTER.search(value)
        value, rest = (value[:after.start(1)] + value[after.end(1):], after.group(1)) if after else (value, "")
        own, folder_of, behind, plain = (form.search(value) for form in (OWN_FOLDER, FOLDER_OF, OTHER_FOLDER, PLAIN))
        if "show-toplevel" in value:
            yield name, None, None, ""
        elif own:
            yield name, None, None, joined(posixpath.dirname(path), own.group(1) + rest)
        elif folder_of:
            yield name, folder_of.group(1), folder_of.group(2), folder_of.group(3) + rest
        elif behind:
            yield name, behind.group(1), None, behind.group(2) + rest
        elif plain and (plain.group(1) in folders or plain.group(1) in blobs):
            yield name, None, None, plain.group(1)
        elif unclear:
            yield name, value if "$(" in value.split(" ")[0] else FIRST_WORD.match(value).group(), None, None


assigned = {}


def variables(path):
    """The paths in the repository that each variable of a script holds, and the variables built from them in a way not followed.

    Two rounds: a loaded file may use what the script set, and the script what the file set. A name that the script
    sets itself is not lost because a loaded file uses the same name for something else."""
    known, lost = defaultdict(set), set()
    if path not in assigned:
        assigned[path] = list(assignments(path))
    own = {name for name, *_ in assigned[path]}
    for part in 2 * (sorted(closure([path], loads, beside) - {path}) + [path]):
        if part not in assigned:
            assigned[part] = list(assignments(part)) if part in text else []
        for name, source, below, rest in assigned[part]:
            others = part != path and name in own
            if rest is not None and source in lost and not known.get(source):
                lost |= set() if others else {name}
            elif rest is not None:
                for start in list(known.get(source, ())) if source else [""]:
                    found = joined(start if below is None else posixpath.dirname(joined(start, below)), rest)
                    if not found.startswith(".."):
                        known[name].add(found)
            elif SCRATCH.search(source):
                continue
            elif "$0" in source or "BASH_SOURCE" in source or any(known.get(v) or v in lost for v in VARIABLE.findall(source)):
                lost |= set() if others else {name}
    return known, {name for name in lost if not known.get(name)}


changed_any = set() if unclear else {p for p in sys.stdin.read().splitlines() if p and not ASIDE.search(p)}
changed = {p for p in changed_any if not ANY_TEST.search(p)}
readers = {}
if base and not unclear:
    gone = [p for p in lines("diff", "--name-only", "--no-renames", "--diff-filter=D", base, *([tree] if tree else ["--cached"]))
            if not ANY_TEST.search(p) and not ASIDE.search(p) and not p.endswith(".md")]
    before = Counter(posixpath.basename(p) for p in lines("ls-tree", "-r", "--full-tree", "--name-only", base)) if gone else {}
    for path in gone:
        name = posixpath.basename(path)
        exact = re.compile(r"(?<![\w.-])" + re.escape(name if before[name] == 1 else path) + r"(?![\w.-])")
        for program in text:
            if not TEST.search(program) and exact.search(text[program]):
                readers[program] = path

ends = defaultdict(set)
for path in blobs if unclear else ():
    for at in range(0 if "/" not in path else 1, path.count("/") + 1):
        ends[path.split("/", at)[-1]].add(path)
names_in = defaultdict(set)
for path in blobs.keys() | changed:
    names_in[posixpath.dirname(path)].add(posixpath.basename(path))
doubts, wanted = [], {posixpath.basename(path) for path in changed | set(readers)}
for path, content in text.items():
    behind = {(name, rest.replace('"', "")) for name, rest in BEHIND.findall(content)}
    if not unclear and not any("*" in rest for _, rest in behind) and not any(name in content for name in wanted):
        continue
    known, lost = variables(path)
    places = {joined(p, rest) for name, rest in behind for p in known.get(name, ())}
    for folder, pattern in {posixpath.split(place) for place in places if "*" in place}:
        several = fnmatch.filter(names_in.get(folder, ()), pattern)
        places |= {joined(folder, name) for name in several if len(several) <= FEW}
    named_folders = places.union(*known.values(), WRITTEN_OUT.findall(content)) & folders
    words = set(FILE_NAME.findall(content)) if named_folders else ()
    for folder in named_folders:
        places |= {folder + "/" + name for name in names_in[folder].intersection(words)}
    reads[path] |= {p for p in places if p != path and (p in blobs or p in changed)}
    for name, rest in sorted(behind) if unclear and TEST.search(path) else ():
        end = ends[rest[1:]] if rest.split("/")[1] not in folders else ()
        if name in lost and len(end) == 1 and not ASIDE.search(min(end)) and min(end) not in reads[path] and ("/" not in min(end) or min(end) not in content):
            doubts.append((path, "$" + name + rest, min(end)))
if unclear:
    for doubt in doubts:
        print(*doubt, sep="\t")
    sys.exit()


def programs_named(path):
    for name in set(re.findall(r"[\w.-]+\.sh", text.get(path, ""))):
        known = [p for p in same_name[name] if p in text and not TEST.search(p)]
        near = [p for p in known if posixpath.dirname(p) == posixpath.dirname(path)]
        yield from near or (known if len(known) == 1 else [])


LISTED = "scripts/ci/non-test-files.txt"
no_test = {row.split("\t")[0] for row in git("cat-file", "blob", blobs[LISTED]).decode().splitlines()} if LISTED in blobs else set()
tests = [p for p in shell if TEST.search(p) and p not in no_test]
parts = {t: closure([t], loads, beside, starts) for t in tests}
copied = {t: {folder for p in parts[t] for folder in copies[p]} for t in tests}
popular = Counter(folder for t in tests for folder in {f for p in closure([t], loads, starts) for f in copies[p]})
named = {}


def programs(test):
    if test not in named:
        named[test] = {p for part in parts[test] for p in programs_named(part)}
    return named[test]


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

PICKS = "scripts/ci/pick-tests.tsv"
rows = [row.split("\t") for row in git("cat-file", "blob", blobs[PICKS]).decode().splitlines()] if PICKS in blobs else []
no_command = [re.compile(row[0]) for row in rows if row[1:2] == ["no-test-command"]]
folders_of_packages = {posixpath.dirname(p) for p in blobs if posixpath.basename(p) == "package.json"} - {""}
folders_of_packages = {f for f in folders_of_packages if not any(row.search(f) for row in no_command)}
names_changed = {posixpath.basename(p) for p in changed_any}
scripts = contents([p for p in blobs if SCRIPT.search(p) and not ASIDE.search(p) and "/dist/" not in p]) if changed_any else {}
imports, beside_it = defaultdict(set), defaultdict(set)
for path, content in scripts.items():
    here = posixpath.dirname(path)
    for name in (m.group(1) for m in NEXT_TO.finditer(content) if IMPORT.search(content, max(0, m.start() - 12), m.start())):
        target = posixpath.normpath(posixpath.join(here, name))
        imports[path] |= {p for p in (target, target + ".ts", target + ".js", target + ".mjs", re.sub(r"\.js$", ".ts", target)) if p in blobs or p in changed_any}
    for name in NAMES.findall(content) if any(name in content for name in names_changed) else ():
        beside_it[path] |= {p for p in (posixpath.normpath(posixpath.join(here, name)), name) if p in changed_any and p != path}
reached = {t: {p for part in closure([t], imports) for p in {part} | beside_it[part]} & changed_any - {t} for t in scripts
           if SCRIPT_TEST.search(t) and t not in no_test and not any(t.startswith(f + "/") for f in folders_of_packages)}
reached_by = Counter(path for paths in reached.values() for path in paths)
for test, paths in reached.items():
    for path in sorted(p for p in paths if reached_by[p] <= MANY)[:1]:
        why[test] = "reaches " + path + " through its imports"

seconds = {}
for line in git("cat-file", "blob", blobs["scripts/ci/suite-durations.tsv"]).decode().splitlines() if "scripts/ci/suite-durations.tsv" in blobs else []:
    test, _, value = line.partition("\t")
    if value.isdigit():
        seconds[test] = int(value)
for test in sorted(why):
    print(test, why[test], seconds[test] if seconds.get(test, 0) > LONGEST and test not in by_name else "", sep="\t")
