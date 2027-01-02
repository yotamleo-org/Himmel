#!/usr/bin/env python3
"""testproof.py: do the new and changed tests of a change show anything, and did an older test get weaker?

Usage: testproof.py run   --base <commit> --head <commit> --test '<command>' [--setup '<command>'] [--seconds <n>] [--jobs <n>] [--json <file>]
       testproof.py lines --base <commit> --head <commit> [--refuse] [--json <file>]

run    Each new or changed test must be green on the new code and red on the code from before. The older version of each
       changed or removed test runs on the new code. In <command>, {files} stands for one test file and {base} for the
       base commit; without {files} the command runs once for all tests together. --setup runs first in each copy.
lines  Starts nothing. Names each new unit test and each weaker test without a reason, and lists the checks that went out
       of older tests. Run it before the reviews; run prints the same at its end. With --refuse it ends with 1 when a
       reason is missing.

A new unit test is a new case in a test file that loads the project's code and nowhere starts a program or a server, asks
an address or opens a page. It needs a line "Unit test, because <reason>" in a commit message of the change, and the
approval of the chief, or of the user where there is no chief. Not seen: a unit case in a file that also has real tests;
a shell test; a language other than JavaScript, TypeScript, Python and Go.

A test got weaker when the tests of the change have fewer lines with a check than before, or an older test is now skipped.
It needs a line "Weaker test, because <reason>". Checks that went need none when the change also removes a program file; a
skipped test always does. Not seen: a check that is only looser; a check that went while another one came, or while a
program file was removed; a shell test that skips itself.

It never says "good": a test is "shown" or "not shown" with the reason.
Exit: 0 it could look, whatever it found; 1 only with --refuse, a reason is missing; 2 it could not look.
"""
import argparse
import difflib
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Lock

for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
             "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX", "GIT_CONFIG", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT"):
    os.environ.pop(name, None)

TEST = re.compile(r"(^|/)(test[-_][^/]*|[^/]*([-_.](test|spec|e2e)|Tests?|Spec))\.(?!json$|md$|txt$|tsv$|csv$|snap$|ya?ml$|toml$|lock$|log$)[A-Za-z]+$")
TEST_SIDE = re.compile(r"(^|/)(tests?|__tests__|specs?|testdata|[^/]*fixtures?|__fixtures__|__snapshots__)/")
NOT_OURS = re.compile(r"(^|/)(node_modules|vendor|testdata|[^/]*fixtures?|__fixtures__)/")
CHECK = re.compile(r"(?i)(^|[^a-z])(assert|expect|should|must|require|verify|check|contains|equals?|refuse[sd]?|fail|t\.(error|fatal)|has|hasnt|ok|bad)[a-z_]*\b")
TEXT = re.compile(r"\.(md|mdx|txt|rst|adoc|html|svg|png|jpe?g|gif|webp|json|jsonl|ya?ml|toml|tsv|csv|lock|log)$", re.I)
COMMENT = re.compile(r"\s*(#|//|/\*|\*|--|<!--)")
SHOW = 30
SCRIPT = (r"(?<![.\w])(exec|fork)\s*\(|\b(spawn|spawnSync|execSync|execFile|execFileSync)\s*\(|child_process|Bun\.(spawn|\$)|\$`|\bfetch\(|https?\.(get|request)\b|\bpage\.|playwright|startServer|createServer|\.listen\(|supertest",
          r"^\s*(test|it)(\.\w+)*\s*\(", r"(from|require\(|import\(?)\s*[\"']\.")
PYTHON = (r"\bsubprocess\b|os\.system|Popen|urlopen|http\.client|requests\.|\bmain\(|TestClient|test_client|runpy|playwright", r"^\s*(async )?def test", r"^\s*(import|from)\s")
GO = (r"exec\.Command|httptest\.|http\.(Get|Post)\b|\bmain\(\)|\brun\(", r"^func Test", r"^package ")
UNIT = {end: [re.compile(x, re.M) for x in rules] for ends, rules in (("js mjs cjs jsx ts mts cts tsx", SCRIPT), ("py", PYTHON), ("go", GO)) for end in ends.split()}
SKIP = re.compile(r"\b(it|test|describe|suite|t)\.(skip|todo|only|skipIf)\b|\bx(it|test|describe)\(|[{,]\s*(skip|todo|only)\s*(:(?!\s*false)|[,}])"
                  r"|mark\.(skip|xfail)|pytest\.(skip|xfail)\(|unittest\.skip|\bskipTest\(|\bSkipTest\b|\bt\.Skip(f|Now)?\(")


def stop(why):
    print(f"testproof: {why}", file=sys.stderr)
    sys.exit(2)


def git(*args, cwd=None, feed=None):
    done = subprocess.run(["git", "-c", "core.quotePath=false", *args], cwd=cwd, input=feed, capture_output=True, text=True, errors="replace", check=False)
    if done.returncode:
        stop(f"git {args[0]} failed: {done.stderr.strip()[-300:]}")
    return done.stdout


def is_test(path):
    return bool(TEST.search(path)) and not NOT_OURS.search(path)


def test_side(path):
    return bool(TEST.search(path) or TEST_SIDE.search(path))


class Change:
    """The files of a change, sorted into product and tests."""

    def __init__(self, base, head):
        self.head = git("rev-parse", "--verify", f"{head}^{{commit}}").strip()
        self.base = git("merge-base", base, self.head).strip()
        words = git("diff", "--name-status", "-z", "-M", self.base, self.head).split("\0")
        self.added, self.before, self.pairs = [], [], {}
        at = 0
        while at < len(words) - 1:
            kind, old = words[at][0], words[at + 1]
            new = words[at + 2] if kind in "RC" else old
            at += 3 if kind in "RC" else 2
            if kind in "AC":
                self.added.append(new)
                continue
            self.before.append(old)
            if kind == "R":
                self.added.append(new)
            self.pairs[old] = None if kind == "D" else new

    def product(self):
        return [p for p in self.before if not test_side(p)], [p for p in self.added if not test_side(p)]

    def new_tests(self):
        return sorted({p for p in [*self.added, *filter(None, self.pairs.values())] if is_test(p)})

    def old_tests(self):
        return sorted(p for p in self.before if is_test(p))


def bare(line):
    return re.sub(r"\s+", "", line)


def blocks_of(change):
    """The changed places of the whole change, and how often each new line stands in them."""
    blocks, added = [], Counter()
    path, number, block = "", 0, None
    for line in git("diff", "-U0", "-M", "--no-color", "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/", change.base, change.head).split("\n"):
        if line.startswith("diff --git "):
            path, block = "", None
        elif block is None and line.startswith("--- "):
            path = line[6:].rstrip("\t") if line.startswith("--- a/") else ""
        elif line.startswith("@@ "):
            number = int(re.match(r"@@ -(\d+)", line).group(1))
            block = {"file": path, "old": [], "new": []}
            blocks.append(block)
        elif block is not None and line.startswith("-"):
            block["old"].append((number, line[1:]))
            number += 1
        elif block is not None and line.startswith("+"):
            block["new"].append(line[1:])
            added[bare(line[1:])] += 1
    return blocks, added


def gone_lines(change):
    """The checks of older tests that stand nowhere in the change's new lines, each with the line that took its place."""
    blocks, added = blocks_of(change)
    out = []
    knows = {p: any(CHECK.search(x) for x in git("show", f"{change.base}:{p}").split("\n")) for p in {b["file"] for b in blocks} & set(change.old_tests())}
    for block in blocks:
        if block["file"] not in knows:
            continue
        fresh = [x.strip()[:300] for x in block["new"] if bare(x)]
        for line, text in block["old"]:
            key = bare(text)
            if len(key) < 4 or COMMENT.match(text):
                continue
            if added[key]:
                added[key] -= 1
                continue
            if knows[block["file"]] and not CHECK.search(text):
                continue
            near = difflib.get_close_matches(text.strip()[:300], fresh[:200], 1, 0.6)
            if near:
                fresh.remove(near[0])
            out.append({"file": block["file"], "line": line, "text": text.strip()[:300], "now": near[0] if near else None})
    return out


def has_reason(change, what):
    told = git("log", "--format=%B", f"{change.base}..{change.head}")
    return bool(re.search(rf"^[ \t]*{what}, because[ \t]+[^\s<]", told, re.M))


def is_check(line):
    return len(bare(line)) > 3 and bool(CHECK.search(line)) and not COMMENT.match(line)


def is_skip(line):
    return bool(SKIP.search(line)) and not COMMENT.match(line)


def older_skips(block, case, before):
    """The skips among the new lines that do not stand in a test that is new: one whose name the older file does not have."""
    lines = block["new"]
    cases = [n for n, x in enumerate(lines) if case.search(x)]
    older = [x.strip() for _, x in block["old"] if case.search(x)]
    out = []
    for n, line in enumerate(lines):
        if not is_skip(line):
            continue
        if line.strip().startswith("@"):
            owner = next((c for c in cases if c > n), None)
        else:
            owner = max((c for c in cases if c <= n), default=None)
        head = "" if owner is None else lines[owner]
        names = [a or b for a, b in re.findall(r"""(?:def|func)\s+(\w+)|(["'`].+?["'`])""", head)]
        if owner is None or any(re.search(rf"(?<!\w){re.escape(x)}(?!\w)", before) for x in names) or difflib.get_close_matches(head.strip(), older, 1, 0.6):
            out.append(line)
    return out


def weaker_tests(change):
    """Fewer checks in the tests of the change, or an older test that is now skipped; nothing when a reason is given."""
    if has_reason(change, "Weaker test"):
        return []
    older, count, skips = set(change.old_tests()), {}, {}
    for block in blocks_of(change)[0]:
        if block["file"] not in older:
            continue
        was = [text for _, text in block["old"]]
        case = UNIT.get(block["file"].rsplit(".", 1)[-1], (None, None))[1]
        if case:
            out, into = skips.setdefault(block["file"], ([], []))
            out += [bare(x) for x in was if is_skip(x)]
            into += older_skips(block, case, git("show", f"{change.base}:{block['file']}"))
        both = count.setdefault(block["file"], [0, 0])
        both[0] += sum(map(is_check, was))
        both[1] += sum(map(is_check, block["new"]))
    skipped = []
    for p, (out, into) in skips.items():
        if len(into) > len(out):
            for x in into:
                if bare(x) in out:
                    out.remove(bare(x))
                else:
                    skipped.append({"file": p, "why": f"now skipped: {x.strip()[:200]}"})
    if any(new is None and not test_side(old) and not TEXT.search(old) for old, new in change.pairs.items()):
        return skipped
    moved = set(change.pairs.values())
    came = sum(is_check(x) for p in change.new_tests() if p not in moved for x in git("show", f"{change.head}:{p}").split("\n"))
    if sum(a for a, _ in count.values()) <= sum(b for _, b in count.values()) + came:
        return skipped
    return skipped + [{"file": p, "why": f"{a} lines with a check went, {b} came"} for p, (a, b) in sorted(count.items()) if a > b]


def unit_tests(change):
    """The new cases of test files that only call the project's own functions; none when a commit message gives a reason."""
    if has_reason(change, "Unit test"):
        return []
    gone = {bare(text) for block in blocks_of(change)[0] for _, text in block["old"]}
    was = {new: old for old, new in change.pairs.items() if new}
    out = []
    for path in change.new_tests():
        real, case, loads = UNIT.get(path.rsplit(".", 1)[-1], (None, None, None))
        text = git("show", f"{change.head}:{path}") if real else ""
        if not real or real.search(text) or not loads.search(text):
            continue
        old = git("show", f"{change.base}:{was[path]}").split("\n") if path in was else []
        before = {bare(x) for x in old}
        kept = {bare(x) for x in text.split("\n")}
        renamed = sum(bool(case.search(x)) and bare(x) not in kept for x in old)
        cases = [n for n, x in enumerate(text.split("\n"), 1) if case.search(x) and bare(x) not in before | gone]
        if len(cases) > renamed:
            out.append({"file": path, "line": cases[0], "cases": len(cases) - renamed})
    return out


class Runs:
    """Copies of the project, and the tests in them."""

    def __init__(self, change, command, setup, seconds, jobs):
        self.change, self.command, self.setup = change, command, setup
        self.end = time.monotonic() + seconds
        self.room = Path(tempfile.mkdtemp(prefix="testproof-")).resolve()
        self.trees, self.running, self.jobs, self.making = [], set(), jobs, Lock()

    def tree(self, name, commit, back=(), away=()):
        """A copy at <commit>, with the files <back> as they were at the base and the files <away> taken out."""
        where = self.room / name
        self.trees.append(where)
        with self.making:
            git("worktree", "add", "-q", "--detach", str(where), commit)
        listed = ("--pathspec-from-file=-", "--pathspec-file-nul")
        if away:
            git("--literal-pathspecs", "rm", "-q", "-f", *listed, cwd=where, feed="\0".join(away))
        if back:
            git("--literal-pathspecs", "restore", f"--source={self.change.base}", "--staged", "--worktree", *listed, cwd=where, feed="\0".join(back))
        return where

    def shell(self, command, where, log):
        left = self.end - time.monotonic()
        if left < 1:
            return None
        with log.open("wb") as out:
            run = subprocess.Popen(["bash", "-c", command], cwd=where, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
        self.running.add(run.pid)
        try:
            return run.wait(timeout=left)
        except subprocess.TimeoutExpired:
            return None
        finally:
            self.kill(run.pid)
            run.wait()

    def kill(self, pid):
        try:
            os.killpg(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        self.running.discard(pid)

    def tests(self, where, files):
        """Per file: (exit code, or None when the time ran out; the end of the output). The small files first."""
        files = sorted(files, key=lambda f: (where / f).stat().st_size)
        log = where.parent / f"{where.name}.log"
        if self.setup:
            code = self.shell(self.setup, where, log)
            if code != 0:
                return {f: (None if code is None else 127, f"the set-up failed: {tail(log)}") for f in files}
        command = self.command.replace("{base}", self.change.base)
        if "{files}" not in command:
            return dict.fromkeys(files, (self.shell(command, where, log), tail(log)))

        def one(numbered):
            number, f = numbered
            own = log.with_suffix(f".{number}.log")
            return f, (self.shell(command.replace("{files}", shlex.quote(f)), where, own), tail(own))

        with ThreadPoolExecutor(self.jobs) as pool:
            return dict(pool.map(one, enumerate(files)))

    def close(self):
        self.end = 0
        for pid in list(self.running):
            self.kill(pid)
        for where in self.trees:
            subprocess.run(["git", "worktree", "remove", "--force", str(where)], capture_output=True, check=False)
        shutil.rmtree(self.room, ignore_errors=True)


def tail(log):
    try:
        text = log.read_bytes()[-4000:].decode("utf-8", "replace")
    except OSError:
        return ""
    lines = [re.sub(r"\x1b\[[0-9;]*m", "", x).strip() for x in text.split("\n")]
    told = [x for x in lines if re.search(r"(?i)\b(fail|error|not ok|expected|refus|missing)", x)] or [x for x in lines if x]
    return " | ".join(told[-2:])[:300]


def on_new_code(runs, files):
    return runs.tests(runs.tree("new", runs.change.head), files) if files else {}


def on_old_code(runs, files):
    """First only the changed files go back; where that is still green, the new files go too."""
    change = runs.change
    back, away = change.product()
    if not files or not (back or away):
        return dict.fromkeys(files, ("none", ""))
    found = {}
    if back:
        for f, (code, end) in runs.tests(runs.tree("old", change.head, back=back), files).items():
            if code != 0:
                found[f] = ("time" if code is None else "norun" if code in (126, 127) else "red", end)
    rest = [f for f in files if f not in found]
    later = runs.tests(runs.tree("old-without-new", change.head, back=back, away=away), rest) if away and rest else {}
    for f in rest:
        code, end = later.get(f, (0, ""))
        found[f] = ("green", "") if code == 0 else ("time", end) if code is None else ("newfiles", end)
    return found


def old_on_new(runs, files):
    """The older version of each test on the new code, and, where that is red, on its own code."""
    change = runs.change
    if not files:
        return {}, {}
    found = runs.tests(runs.tree("old-tests", change.head, back=[p for p in change.before if test_side(p)]), files)
    red = [f for f, (code, _) in found.items() if code not in (0, None, 126, 127)]
    return found, runs.tests(runs.tree("base", change.base), red) if red else {}


def answer(new, old):
    code, end = new
    if code is None:
        return "not shown", "the time ran out on the new code"
    if code in (126, 127):
        return "not shown", f"the command could not run it: {end}"
    if code:
        return "not shown", f"it is red on the new code: {end}"
    state, end = old
    return {
        "red": ("shown", f"red before, green after; before it said: {end}"),
        "green": ("not shown", "it also passes on the code from before"),
        "newfiles": ("not shown", "it is red before only when the files that the change adds are missing"),
        "time": ("not shown", "the time ran out on the code from before"),
        "norun": ("not shown", f"the command could not run it on the code from before: {end}"),
        "none": ("not shown", "the change touches only tests, so there is no code from before"),
    }[state]


def answer_old(now, before, gone, removed):
    code, end = now
    if code is None:
        return "not shown", "the time ran out"
    if code in (126, 127):
        return "not shown", f"the command could not run it: {end}"
    if code and before == 0:
        return "changed", f"the version from before is red on the new code: {end}"
    if code:
        return "not shown", "the version from before was not green on its own code either"
    if gone:
        what = "it was removed" if removed else f"{gone} of its checks went or changed"
        return "weaker?", f"{what}, and the version from before still passes on the new code"
    return "same", "the version from before still passes, and no check went"


def run(change, args):
    fresh, older, gone = change.new_tests(), change.old_tests(), gone_lines(change)
    began = time.monotonic()
    runs = Runs(change, args.test, args.setup, args.seconds, args.jobs)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(2))
    try:
        with ThreadPoolExecutor(3) as pool:
            jobs = [pool.submit(on_new_code, runs, fresh), pool.submit(on_old_code, runs, fresh), pool.submit(old_on_new, runs, older)]
            try:
                new, old, (now, before) = [j.result() for j in jobs]
            except BaseException:
                runs.close()
                raise
    finally:
        runs.close()
    went = Counter(g["file"] for g in gone)
    rows = [(f, *answer(new[f], old[f])) for f in fresh]
    old_rows = [(f, *answer_old(now[f], before.get(f, (None,))[0], went[f], change.pairs[f] is None)) for f in older]
    named = [[dict(zip(("file", "answer", "why"), row)) for row in some] for some in (rows, old_rows)]
    return {"tests": named[0], "old": named[1], "gone": gone, "unit": unit_tests(change), "weaker": weaker_tests(change), "seconds": round(time.monotonic() - began, 1)}


def say(found):
    for t in [*found.get("tests", []), *found.get("old", [])]:
        if t["answer"] != "same":
            print(f"{t['answer']}: {t['file']}: {t['why']}")
    for u in found["unit"]:
        print(f"new unit test, no reason given: {u['file']}:{u['line']} ({u['cases']} new cases)")
    if found["unit"]:
        print("  Show the thing with the real command, hook or page instead. Where nothing else can show it, add this line to a commit\n"
              "  message of the change (git commit --amend) and ask for approval: the chief approves, or the user where there is no chief.\n"
              "Unit test, because <reason>")
    for w in found["weaker"]:
        print(f"weaker test, no reason given: {w['file']}: {w['why']}")
    if found["weaker"]:
        print("  Put the checks back. Where they had to go, add this line to a commit message of the change (git commit --amend):\n"
              "Weaker test, because <reason>")
    by_file = {}
    for g in found["gone"]:
        by_file.setdefault(g["file"], []).append(g)
    for path, rows in by_file.items():
        print(f"\nChecks that went out of {path} or changed there ({len(rows)}):")
        for g in sorted(rows, key=lambda g: g["now"] is not None)[:SHOW]:
            print(f"  {path}:{g['line']}: {g['text']}" + (f"\n      now: {g['now']}" if g["now"] else ""))
        if len(rows) > SHOW:
            print(f"  and {len(rows) - SHOW} more; --json <file> keeps them all")
    end = f"{len(found['gone'])} checks of older tests went or changed; {len(found['unit'])} files with a new unit test and no reason"
    if "tests" in found:
        shown = sum(t["answer"] == "shown" for t in found["tests"])
        end = f"{shown} of {len(found['tests'])} new or changed tests shown; {end}; {found['seconds']} s"
    print(f"\ntestproof: {end}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("what", choices=["run", "lines"])
    parser.add_argument("--base", required=True)
    parser.add_argument("--head", required=True)
    parser.add_argument("--test")
    parser.add_argument("--setup")
    parser.add_argument("--json")
    parser.add_argument("--refuse", action="store_true", help="lines only: end with 1 when a reason is missing")
    parser.add_argument("--seconds", type=int, default=170)
    parser.add_argument("--jobs", type=int, default=1, help="tests at once in each copy")
    args = parser.parse_args()
    if args.what == "run" and not args.test:
        stop("run needs --test with the command that runs the tests")
    kept = Path(args.json).absolute() if args.json else None
    os.chdir(git("rev-parse", "--show-toplevel").strip())
    change = Change(args.base, args.head)
    found = run(change, args) if args.what == "run" else {"gone": gone_lines(change), "unit": unit_tests(change), "weaker": weaker_tests(change)}
    if kept:
        kept.write_text(json.dumps(found, indent=1) + "\n", encoding="utf-8")
    say(found)
    if args.what == "lines" and args.refuse and (found["unit"] or found["weaker"]):
        sys.exit(1)


main()
