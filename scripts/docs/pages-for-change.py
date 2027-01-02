#!/usr/bin/env python3
"""Names the user pages to read for a change: python3 -I scripts/docs/pages-for-change.py <base>

A page is named when scripts/hooks/doc-guard-map.tsv lists it for a changed program, or when it
changed in at least a third of the earlier commits that changed the program, and at least twice.
It stops nothing. Exit: 0, or 2 when git cannot be read.
"""
import re
import subprocess
import sys
from collections import Counter

PAGE = re.compile(r"README\.md|docs/[^/]+\.(md|html)|docs/(setup|guide|luna)/.+\.(md|html)")
NO_PROGRAM = re.compile(r"docs/|README\.md$|(.*/)?test[-_]|.*\.test\.|.*(^|/)(tests?|fixtures)/|scripts/evidence/drivers/|scripts/ci/suite-")
COMMITS, MOST_FILES, TIMES, SHARE = 6000, 40, 2, 1 / 3


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True, errors="replace").stdout


def listed(programs):
    for line in open("scripts/hooks/doc-guard-map.tsv", encoding="utf-8"):
        row = line.rstrip("\n").split("\t")
        if len(row) == 4 and row[0] == "advise" and PAGE.fullmatch(row[3]):
            for program in programs:
                if re.search(row[2], program):
                    yield row[3], f"describes {program}"


def changed_together(base, programs):
    commits = git("log", f"-{COMMITS}", "--full-diff", "--name-only", "--format=%x40", base, "--", *programs)
    total, pairs = Counter(), Counter()
    for commit in commits.split("@\n")[1:]:
        files = set(commit.split("\n")) - {""}
        if len(files) > MOST_FILES:
            continue
        for program in files & programs:
            total[program] += 1
            pairs.update((program, page) for page in files if PAGE.fullmatch(page))
    for (program, page), times in pairs.most_common():
        if times >= TIMES and times >= SHARE * total[program]:
            yield page, f"changed together with {program} {times} of {total[program]} times"


def main(base):
    try:
        base = git("merge-base", base, "HEAD").strip()
        changed = set(git("diff", "--name-only", "--no-renames", base, "HEAD").split("\n")) - {""}
        programs = {f for f in changed if not NO_PROGRAM.match(f)}
        reasons = {}
        if programs:
            for page, why in [*listed(sorted(programs)), *changed_together(base, programs)]:
                if page not in changed:
                    reasons.setdefault(page, why)
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"pages-for-change: {error}", file=sys.stderr)
        return 2
    if reasons:
        print("NOTE pages: read these for your change, and repair in it what is no longer true:")
        for page, why in reasons.items():
            print(f"    {page}: {why}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
