#!/usr/bin/env python3
"""replay-record.py --records DIR [...] - the recorded list beside today's list.

DIR holds one night's records-*.jsonl (record-reads.py) and manifest-*.txt
(the shell runner's SUITE_MANIFEST). For each first-parent commit of
--merges A..B, and each row "<range-or-commit><TAB><test> [<test>...]" of
--reds FILE, it prints what the record would have chosen and what
scripts/cr/impacted-suites.sh chooses. It runs no test and chooses nothing.

A test is chosen when: it changed; a changed file is one it opened; a removed
file is one it saw; a new file is one it looked for or appears in a folder it
listed; it read the repository through git or opened most of it; it is in the
fixed set (--fixed, default the tree-check list); it has no usable record (none,
two runs, red, or cut off); or the change needs the full run.
"""
import argparse
import glob
import json
import os
import re
import statistics
import subprocess
import sys

EMPTY_BLOB = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
SUITE = re.compile(r"^(scripts|templates|marketplace|packaging)/(.*/)?test-[^/]*\.sh$")
FULL_RUN = re.compile(
    r"^(\.github/|\.bun-version$|\.pre-commit-config\.yaml$"
    r"|scripts/ci/(run-shell-tests|home-canary|live-witness|suite-ledger|impacted-selection)\.sh$"
    r"|scripts/ci/suite-tiers\.tsv$"
    r"|scripts/lib/(prim|cgroup-run|flake-repo-id|git-test-env|himmel-tmp|override-env|portable-timeout"
    r"|proc-tree|pr-poll-own-comment|runtime-preflight|suite-bwrap|suite-semaphore)\.sh$"
    r"|scripts/cr/impacted-suites\.sh$)"
    r"|(^|/)(package-lock\.json|bun\.lock|uv\.lock|go\.sum|requirements[^/]*\.txt)$")


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True,
                          text=True, env=clean_env()).stdout.splitlines()


def git_z(repo, *args):
    out = subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, env=clean_env()).stdout
    return [part.decode("utf-8", "replace") for part in out.split(b"\0") if part]


def tree_of(repo, commit):
    return git_z(repo, "ls-tree", "-r", "-z", "--name-only", commit)


def load(records_dir):
    status = {}
    for path in glob.glob(os.path.join(records_dir, "**", "manifest-*"), recursive=True):
        for line in open(path, encoding="utf-8"):
            words = line.split()
            if len(words) == 3 and words[0] == "ran":
                status[os.path.normpath(words[2])] = words[1]
    rows = {}
    for path in glob.glob(os.path.join(records_dir, "**", "records-*.jsonl"), recursive=True):
        for line in open(path, encoding="utf-8"):
            row = json.loads(line)
            rows.setdefault(row["suite"], []).append(row)
    if not rows:
        sys.exit("replay-record: no record under %s" % records_dir)
    skipped = set()
    for path in glob.glob(os.path.join(records_dir, "**", "skips-*"), recursive=True):
        skipped.update(os.path.normpath(line.strip()) for line in open(path, encoding="utf-8") if line.strip())
    usable = {}
    for suite, runs in rows.items():
        row = runs[0]
        if (len(runs) == 1 and not row["retried"] and not row["overflow"] and status.get(suite) == "0"
                and suite not in skipped):
            usable[suite] = {key: set(value) if isinstance(value, list) else value
                             for key, value in row.items()}
    return usable


def parents(path):
    while "/" in path:
        path = path.rsplit("/", 1)[0]
        yield path
    yield "."


def dirs_of(tree):
    return {"."} | {d for p in tree for d in parents(p)}


def reads(row, change, old_dirs, new_dirs):
    status, path, stat_changed = change
    if path in row["opened"]:
        return True
    if status == "D":
        return (path in row["seen"] or next(parents(path)) in row["listed"]
                or next(p for p in parents(path) if p in new_dirs) in row["listed"])
    if status == "A":
        if path in row["absent"] or any(p in row["absent"] for p in parents(path) if p != "."):
            return True
        return next(p for p in parents(path) if p in old_dirs) in row["listed"]
    return stat_changed and path in row["seen"]


def changes(repo, old, new):
    parts = git_z(repo, "diff", "--raw", "--abbrev=40", "-z", "--no-renames", old, new)
    out = []
    for meta, path in zip(parts[::2], parts[1::2]):
        fields = meta.lstrip(":").split()
        stat_changed = fields[0] != fields[1] or EMPTY_BLOB in fields[2:4]
        out.append((fields[4][0], path, stat_changed))
    return out


def select(repo, commit, records, fixed):
    changed = changes(repo, commit + "^", commit)
    new_tree = tree_of(repo, commit)
    suites = {p for p in new_tree if SUITE.match(p)}
    if any(FULL_RUN.search(path) for _, path, _ in changed):
        return suites, changed, True
    tree = tree_of(repo, commit + "^")
    old_dirs, new_dirs = dirs_of(tree), dirs_of(new_tree)
    chosen = set()
    for suite in suites:
        row = records.get(suite)
        if (row is None or suite in fixed or row["git"] or len(row["opened"]) * 2 > len(tree)
                or any(c[1] == suite or reads(row, c, old_dirs, new_dirs) for c in changed)):
            chosen.add(suite)
    return chosen, changed, False


def primary_repo(repo):
    try:
        common = git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir")[0]
        if os.path.basename(common) == ".git":
            return os.path.dirname(common)
    except (subprocess.CalledProcessError, IndexError):
        pass
    return os.path.abspath(repo)


def today(repo, commit):
    run = subprocess.run(
        ["bash", "scripts/cr/impacted-suites.sh", "%s^..%s" % (commit, commit), "--shell"],
        cwd=repo, capture_output=True, text=True,
        env={**clean_env(), "HIMMEL_REPO": os.environ.get("HIMMEL_REPO") or primary_repo(repo)})
    if run.returncode != 0:
        sys.stderr.write("replay-record: impacted-suites.sh failed on %s (rc %d): %s\n"
                         % (commit, run.returncode, run.stderr.strip()[-300:]))
        return None
    return {line.strip() for line in run.stdout.splitlines() if SUITE.match(line.strip())}


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--records", required=True)
    ap.add_argument("--repo", default=".")
    ap.add_argument("--merges")
    ap.add_argument("--reds")
    ap.add_argument("--fixed", action="append")
    ap.add_argument("--no-today", action="store_true")
    args = ap.parse_args()
    records = load(args.records)
    fixed = set()
    for path in args.fixed or [os.path.join(args.repo, "scripts/ci/tree-invariant-suites.txt")]:
        for line in open(path, encoding="utf-8"):
            if line.strip() and not line.startswith("#"):
                fixed.add(line.split()[0])
    cache = {}

    def lists(commit):
        if commit not in cache:
            chosen, changed, full = select(args.repo, commit, records, fixed)
            old = None if args.no_today else today(args.repo, commit)
            cache[commit] = (chosen, old, changed, full)
        return cache[commit]

    sizes, old_sizes = [], []
    if args.merges:
        print("merge\tchanged\trecord\ttoday\tfull")
        for commit in git(args.repo, "rev-list", "--first-parent", "--reverse", args.merges):
            chosen, old, changed, full = lists(commit)
            sizes.append(len(chosen))
            if old is not None:
                old_sizes.append(len(old))
            print("%s\t%d\t%d\t%s\t%s" % (commit[:10], len(changed), len(chosen),
                                          "-" if old is None else len(old), "full" if full else ""))
    if args.reds:
        print("red\ttest\trecord\ttoday")
        for line in open(args.reds, encoding="utf-8"):
            if not line.strip() or line.startswith("#"):
                continue
            where, tests = line.rstrip("\n").split("\t")
            commits = git(args.repo, "rev-list", "--first-parent", where) if ".." in where \
                else git(args.repo, "rev-parse", where)
            chosen, old = set(), set()
            for commit in commits:
                got = lists(commit)
                chosen |= got[0]
                old = None if old is None or got[1] is None else old | got[1]
            for test in tests.split():
                print("%s\t%s\t%s\t%s" % (where, test, "chosen" if test in chosen else "MISSED",
                                          "-" if old is None else "chosen" if test in old else "MISSED"))
    last = git(args.repo, "rev-parse", args.merges.split("..")[-1] if args.merges else "HEAD")[0]
    suites = [p for p in tree_of(args.repo, last) if SUITE.match(p)]
    unusable = sorted(p for p in suites if p not in records)
    print("# tests %d, without a usable record %d" % (len(suites), len(unusable)))
    sys.stdout.write("".join("# no usable record: %s\n" % suite for suite in unusable))
    if sizes:
        print("# middle list: record %d, today %s" % (
            statistics.median(sizes), int(statistics.median(old_sizes)) if old_sizes else "-"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
