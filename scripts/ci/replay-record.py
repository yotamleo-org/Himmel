#!/usr/bin/env python3
"""replay-record.py --records DIR [...] - the recorded list beside today's list.

DIR holds one night's records-*.jsonl (record-reads.py), manifest-*.txt (the
shell runner's SUITE_MANIFEST) and left-out-*.txt (the runner's [SKIP] lines).
For each first-parent commit of --merges A..B, and each row
"<range-or-commit><TAB><test> [<test>...]" of --reds FILE, it prints what the
record would have chosen and what CI chooses today: the summary, then one row
"test<TAB><commit-or-range><TAB><test><TAB>record<TAB>today" for each test of
either list, with "-" for a list that leaves it out and "?" when today's list
is unknown. "full" names the list, record or today, that is the full run. Each
test without a usable record is named with the reason. It runs no test and
chooses nothing.

Today's list is scripts/ci/impacted-selection.sh asked as a pull request asks it,
with the tiers of scripts/ci/suite-tiers.tsv applied as run-shell-tests.sh does,
without those the JS jobs run (scripts/ci/run-by-js-job.txt)
and without the tests that every recorded part left out. That is the recorded night's
list of left-out tests, also for an older commit.

A test is chosen when: it changed; a changed file is one it opened; a removed
file is one it saw, or was the last one in a folder it saw; a new file is one it
looked for or appears in a folder it listed; it read the repository through git
or opened most of it; it is in the fixed set (--fixed, default the tree-check
list); it has no usable record (none, two runs, red, or cut off); or the change
needs the full run.
"""
import argparse
import glob
import json
import os
import re
import statistics
import subprocess
import sys

TIERS = "scripts/ci/suite-tiers.tsv"
BY_JS_JOB = "scripts/ci/run-by-js-job.txt"
EMPTY_BLOB = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
LINK = "120000"
LEFT_OUT = re.compile(r"^\[SKIP\] (.+?) \u2014 (.*)$", re.M)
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
    left = glob.glob(os.path.join(records_dir, "**", "left-out-*"), recursive=True)
    if not rows and not left:
        sys.exit("replay-record: no record under %s" % records_dir)
    skipped = set()
    for path in glob.glob(os.path.join(records_dir, "**", "skips-*"), recursive=True):
        skipped.update(os.path.normpath(line.strip()) for line in open(path, encoding="utf-8") if line.strip())
    parts = []
    for path in left:
        found = LEFT_OUT.findall(open(path, encoding="utf-8").read())
        parts.append({os.path.normpath(suite): reason for suite, reason in found})
    left_out = set.intersection(*map(set, parts)) if parts else set()

    def why_unusable(suite):
        runs = rows.get(suite, [])
        if status.get(suite, "0") != "0":
            return "its run ended with %s" % status[suite]
        if suite in skipped:
            return "its run printed a skip"
        if len(runs) > 1 or any(row["retried"] for row in runs):
            return "it ran more than once"
        if any(row["overflow"] for row in runs):
            return "its run was cut off"
        if runs and suite in status:
            return None
        if suite in left_out:
            return "left out by the runner: " + "; ".join(sorted({part[suite] for part in parts}))
        return "no record of a finished run"

    usable = {suite: {key: set(value) if isinstance(value, list) else value for key, value in runs[0].items()}
              for suite, runs in rows.items() if why_unusable(suite) is None}
    return usable, why_unusable, left_out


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
                or any(p in row["seen"] for p in parents(path) if p not in new_dirs)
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
        stat_changed = fields[0] != fields[1] or fields[1] == LINK or EMPTY_BLOB in fields[2:4]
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


def today(repo, commit, left_out):
    """The tests the shell shards of a pull request run, and whether that is the full run."""
    run = subprocess.run(
        ["bash", "scripts/ci/impacted-selection.sh", commit + "^", commit],
        cwd=repo, capture_output=True, text=True,
        env={**clean_env(), "SUITE_TIER_MODE": "impacted", "IMPSEL_DEFAULT_REF": commit})
    lines = run.stdout.splitlines()
    if run.returncode != 0 or not lines:
        sys.stderr.write("replay-record: impacted-selection.sh failed on %s (rc %d): %s\n"
                         % (commit, run.returncode, run.stderr.strip()[-300:]))
        return None, False
    tree = tree_of(repo, commit)
    rows = git(repo, "show", "%s:%s" % (commit, TIERS)) if TIERS in tree else []
    tiers = dict(row.split("\t")[:2] for row in rows if "\t" in row and not row.startswith("#"))
    by_js = git(repo, "show", "%s:%s" % (commit, BY_JS_JOB)) if BY_JS_JOB in tree else []
    suites = {p for p in tree if SUITE.match(p) and tiers.get(p) != "daily"} - left_out - {row.split()[0] for row in by_js if row.strip()}
    if lines[0] == "mode full":
        sys.stderr.write("replay-record: today is the full run on %s: %s\n" % (commit, lines[1]))
        return suites, True
    chosen = {line[len("suite "):] for line in lines if line.startswith("suite ")}
    if "tier pr" in lines:
        chosen |= {p for p in suites if tiers.get(p) not in ("local", "quarantine")}
    return chosen & suites, False


def side_by_side(where, chosen, old):
    for test in sorted(chosen | (old or set())):
        print("test\t%s\t%s\t%s\t%s" % (where, test, "record" if test in chosen else "-",
                                        "?" if old is None else "today" if test in old else "-"))


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--records", required=True)
    ap.add_argument("--repo", default=".")
    ap.add_argument("--merges")
    ap.add_argument("--reds")
    ap.add_argument("--fixed", action="append")
    ap.add_argument("--no-today", action="store_true")
    args = ap.parse_args()
    records, why_unusable, left_out = load(args.records)
    fixed = set()
    for path in args.fixed or [os.path.join(args.repo, "scripts/ci/tree-invariant-suites.txt")]:
        for line in open(path, encoding="utf-8"):
            if line.strip() and not line.startswith("#"):
                fixed.add(line.split()[0])
    cache = {}

    def lists(commit):
        if commit not in cache:
            chosen, changed, full = select(args.repo, commit, records, fixed)
            old, old_full = (None, False) if args.no_today else today(args.repo, commit, left_out)
            marks = {name for name, is_full in (("record", full), ("today", old_full)) if is_full}
            cache[commit] = (chosen, old, changed, marks)
        return cache[commit]

    sizes, old_sizes = [], []
    if args.merges:
        print("merge\tchanged\trecord\ttoday\tfull")
        for commit in git(args.repo, "rev-list", "--first-parent", "--reverse", args.merges):
            chosen, old, changed, marks = lists(commit)
            sizes.append(len(chosen))
            if old is not None:
                old_sizes.append(len(old))
            print("%s\t%d\t%d\t%s\t%s" % (commit[:10], len(changed), len(chosen),
                                          "-" if old is None else len(old), ",".join(sorted(marks))))
            side_by_side(commit[:10], chosen, old)
    if args.reds:
        print("red\ttest\trecord\ttoday\tfull")
        for line in open(args.reds, encoding="utf-8"):
            if not line.strip() or line.startswith("#"):
                continue
            where, tests = line.rstrip("\n").split("\t")
            commits = git(args.repo, "rev-list", "--first-parent", where) if ".." in where \
                else git(args.repo, "rev-parse", where)
            chosen, old, marks = set(), set(), set()
            for commit in commits:
                got = lists(commit)
                chosen |= got[0]
                marks |= got[3]
                old = None if old is None or got[1] is None else old | got[1]
            for test in tests.split():
                print("%s\t%s\t%s\t%s\t%s" % (where, test, "chosen" if test in chosen else "MISSED",
                                              "-" if old is None else "chosen" if test in old else "MISSED",
                                              ",".join(sorted(marks))))
            side_by_side(where, chosen, old)
    last = git(args.repo, "rev-parse", args.merges.split("..")[-1] if args.merges else "HEAD")[0]
    suites = [p for p in tree_of(args.repo, last) if SUITE.match(p)]
    unusable = sorted(p for p in suites if p not in records)
    print("# tests %d, without a usable record %d" % (len(suites), len(unusable)))
    for suite in unusable:
        print("# no usable record: %s" % suite)
        print("#   why: %s" % why_unusable(suite))
    if sizes:
        print("# middle list: record %d, today %s" % (
            statistics.median(sizes), int(statistics.median(old_sizes)) if old_sizes else "-"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
