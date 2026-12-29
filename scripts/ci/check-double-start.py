#!/usr/bin/env python3
"""Fail when one CI run of ci.yml would start an unlisted test file twice.

A starter is a job of ci.yml that runs the file itself, a shell test the shard
jobs run that starts a JS test file, or the shard jobs for a shell test that a
job also starts by name. Two steps of one job count as two starts when they
share their if: line or one has none. Not counted: a shell test listed in
scripts/ci/run-by-js-job.txt (the shards skip it) and a line that names
HIMMEL_JS_JOBS_RUN (the shell test leaves that start out on GitHub). A wanted
second start is a row of scripts/ci/double-start-allow.txt:
test file <TAB> job or shell test <TAB> reason.

Usage: check-double-start.py [repo root]. Exit 0 clean, 1 findings, 2 cannot read.
"""
import fnmatch
import json
import os
import re
import subprocess
import sys

WORKFLOW = ".github/workflows/ci.yml"
SKIPPED = "scripts/ci/run-by-js-job.txt"
ALLOW = "scripts/ci/double-start-allow.txt"
HOOK_LIB = "scripts/hooks/check-hook-lib-suites.sh"
RUNNER = "scripts/ci/run-shell-tests.sh"
SHARDS = "the shell shards"
FLAG = "HIMMEL_JS_JOBS_RUN"
TEST_FILE = re.compile(r"\.(test|spec)\.(mjs|cjs|js|ts|tsx)$")
TOKEN = re.compile(r"[A-Za-z0-9_.\[\]!*/-]+\.(?:test|spec)\.(?:mjs|cjs|js|ts|tsx)\b")
VARIABLE = re.compile(r"\$\([^()]*(?:\([^()]*\))?[^()]*\)/|\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/")
JOB_RUNNER = re.compile(r"\bnode\b.*\s--test(?![\w-])|\bbun test\b")
COMMAND = (r"""^\s*(?:(?:if|then|else|elif|exec|env|!)\s+|[A-Za-z_]\w*="?\$\(\s*"""
           r"""|[A-Za-z_]\w*=(?:"[^"]*"|'[^']*'|[^\s"'$]*)\s+|\(\s*|cd\s+[^&;]*&&\s*)*""")
SHELL_RUNNER = re.compile(r"(?:" + COMMAND + r"""|\s--\s+)(?:node\b[^|;&]*\s--test\b|bun\s+test\b|node\s+["']?\S*\.test\.(?:mjs|cjs|js)\b)""")
SHELL_START = re.compile(r"""(?:^|[\s;&|(])(?:bash|sh)\s+"?(?:\$\{?GITHUB_WORKSPACE\}?/)?((?:[A-Za-z0-9_.-]+/)*test[-_][A-Za-z0-9_.-]*\.sh)\b""")


def read(root, path):
    with open(os.path.join(root, path), encoding="utf-8", errors="replace") as handle:
        return handle.read()


def rows(root, path):
    if not os.path.exists(os.path.join(root, path)):
        return []
    return [line for line in read(root, path).splitlines() if line.strip() and not line.startswith("#")]


def glob_re(pattern):
    out, i = "", 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out, i = out + "(?:.*/)?", i + 3
            continue
        char = pattern[i]
        if char == "*":
            out += "[^/]*"
        elif char == "[" and "]" in pattern[i:]:
            end = pattern.index("]", i)
            out, i = out + "[" + pattern[i + 1:end].replace("!", "^", 1) + "]", end
        else:
            out += re.escape(char)
        i += 1
    return re.compile(out + r"\Z")


def join(base, path):
    return os.path.normpath(os.path.join(base, path)) if base else os.path.normpath(path)


def job_blocks(text):
    name, block, inside = None, [], False
    for line in text.splitlines():
        if line == "jobs:":
            inside = True
            continue
        if not inside or line.lstrip().startswith("#"):
            continue
        head = re.match(r"  ([A-Za-z0-9_-]+):\s*$", line)
        if head:
            if name:
                yield name, block
            name, block = head.group(1), []
        else:
            block.append(line)
    if name:
        yield name, block


def package_dirs(block):
    dirs = []
    for line in block:
        names = re.match(r"\s+pkg: \[(.*)\]", line)
        if names:
            dirs += ["scripts/" + n.strip() for n in names.group(1).split(",")]
        own = re.match(r"\s+dir: (\S+)", line)
        if own:
            dirs.append(own.group(1))
    return dirs


def shell_starts(text, cwd, files):
    return {join(cwd, token) for token in SHELL_START.findall(text)} & files


def package_starts(root, base, files):
    manifest = join(base, "package.json")
    script = json.loads(read(root, manifest)).get("scripts", {}).get("test", "") if manifest in files else ""
    under = {f for f in files if f.startswith(base + "/") and TEST_FILE.search(f)}
    named = [glob_re(join(base, token)) for token in TOKEN.findall(script)]
    narrowed = {f for f in under if any(p.match(f) for p in named)}
    return (narrowed or under) | shell_starts(script, base, files)


def job_files(root, block, files):
    found, cwd = set(), ""
    for line in block:
        if re.match(r"      - ", line):
            cwd = ""
        moved = re.match(r"\s+(?:- )?working-directory: (\S+)\s*$", line)
        if moved:
            cwd = "" if "${{" in line else moved.group(1)
            continue
        if re.search(r"(?:\brun: |-- |&& |^\s+)npm test\b", line):
            for base in package_dirs(block):
                found.update(package_starts(root, base, files))
        found.update(shell_starts(line, cwd, files))
        if "check-hook-lib-suites.sh" in line:
            for pattern in re.findall(r"'([^'\s]*\*\.test\.mjs)'", read(root, HOOK_LIB)):
                found.update(f for f in files if glob_re(pattern).match(f))
        bun = re.search(r"run-bun-tests\.sh ([A-Za-z0-9_./-]+)", line)
        if bun:
            ignored = re.findall(r"--path-ignore-patterns='([^']*)'", line)
            found.update(f for f in files if f.startswith(bun.group(1).rstrip("/") + "/")
                         and TEST_FILE.search(f) and not any(fnmatch.fnmatchcase(f, p) for p in ignored))
        runner = JOB_RUNNER.search(line)
        if runner:
            tokens = TOKEN.findall(line[runner.start():].replace("$GITHUB_WORKSPACE/", ""))
            for token in tokens:
                pattern = glob_re(join(cwd, token))
                found.update(f for f in files if pattern.match(f))
            rest = re.split(r"&&|\|\||[;|]", line[runner.end():])[0].split()
            if not tokens and all(w.startswith("-") for w in rest) and not re.match(r"\s*(?:- )?name:", line):
                found.update(f for f in files if TEST_FILE.search(f) and f.startswith(cwd + "/" if cwd else ""))
    return found


def job_steps(block):
    cuts = [i for i, line in enumerate(block) if line.startswith("      - ")] or [0]
    for start, end in zip(cuts, cuts[1:] + [len(block)]):
        yield block[:cuts[0]] + block[start:end]


def command_lines(root, path):
    return [x for x in read(root, path).splitlines() if not x.lstrip().startswith(("#", "- "))]


def named_files(lines, path, files):
    found = set()
    for line in lines:
        for token in TOKEN.findall(VARIABLE.sub("", line)):
            for candidate in (join("", token.lstrip("/")), join(os.path.dirname(path), token.lstrip("/"))):
                if candidate in files:
                    found.add(candidate)
                    break
    return found


def shell_files(root, path, files):
    lines = [x for x in command_lines(root, path) if FLAG not in x]
    if not any(SHELL_RUNNER.search(x) for x in lines):
        return set()
    return named_files(lines, path, files)


def main(argv):
    root = argv[1] if len(argv) > 1 else "."
    try:
        listed = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                                stdout=subprocess.PIPE, check=True).stdout.decode()
        files = set(filter(None, listed.split("\0")))
        workflow = read(root, WORKFLOW)
        skipped = rows(root, SKIPPED)
        for row in skipped:
            if row.split() != [row]:
                print("FAIL: %s: a row is one path with no space around it: %s" % (SKIPPED, json.dumps(row)))
                return 1
        allowed = set()
        for row in rows(root, ALLOW):
            fields = row.split("\t")
            if len(fields) != 3 or not all(f.strip() for f in fields):
                print("FAIL: %s: a row needs test file, starter and reason, tab-separated: %s" % (ALLOW, json.dumps(row)))
                return 1
            allowed.add((fields[0], fields[1]))
        starters, by_job, covered = {}, set(), set()
        for job, block in job_blocks(workflow):
            conditions = {}
            for step in job_steps(block):
                own = [m.group(1) for m in (re.match(r"(?:      - |        )if: (.*)", x) for x in step) if m]
                only_some_events = re.search(r"(?m)^(?:    |      - |        )if:.*github\.event(?:_name\b|\.schedule\b)", "\n".join(step))
                for test in job_files(root, step, files):
                    conditions.setdefault(test, []).append(own[0] if own else "")
                    if not only_some_events:
                        covered.add(test)
            for test, seen in conditions.items():
                again = len(seen) > 1 and ("" in seen or len(set(seen)) < len(seen))
                starters.setdefault(test, []).extend([job, job] if again else [job])
                by_job.add(test)
        never = set(skipped)
        if RUNNER in files:
            block = re.search(r'(?m)^SKIP_LIST="\n(.*?)^"$', read(root, RUNNER), re.S)
            never.update(block.group(1).split() if block else [])
        for test in by_job:
            if test.endswith(".sh") and test not in never:
                starters[test].append(SHARDS)
        if not by_job:
            print("check-double-start: %s names no test file the jobs run; nothing was checked" % WORKFLOW, file=sys.stderr)
            return 2
        bad = 0
        for path in sorted(files):
            if not re.search(r"(^|/)test[-_][^/]*\.sh$", path) or not os.path.isfile(os.path.join(root, path)):
                continue
            guarded = named_files([x for x in command_lines(root, path) if FLAG in x], path, files)
            for test in sorted(guarded - covered):
                bad += 1
                print("FAIL: %s leaves %s out under %s, but no job runs it on every event" % (path, test, FLAG))
            if path not in skipped and path not in never:
                for test in shell_files(root, path, files):
                    starters.setdefault(test, []).append(path)
        for path in skipped:
            started = shell_files(root, path, files) if path in files else set()
            lost = sorted(started - covered)
            if not started or lost:
                bad += 1
                print("FAIL: %s is listed in %s, but %s" % (
                    path, SKIPPED, "no job runs " + ", ".join(lost) if lost else "it starts no JS test file here"))
        for test in sorted(starters):
            left = [s for s in starters[test] if (test, s) not in allowed]
            if len(left) > 1:
                bad += 1
                print("FAIL: %s is started twice in one CI run, by %s" % (test, " and ".join(sorted(left))))
    except (OSError, subprocess.CalledProcessError) as error:
        print("check-double-start: cannot read the tree: %s" % error, file=sys.stderr)
        return 2
    if bad:
        return 1
    print("check-double-start: %d test files, no unwanted second start" % len(starters))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
