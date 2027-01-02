#!/usr/bin/env python3
"""Refuse a new line that pipes a text into a quiet grep in a script with pipefail.

Usage: check-quiet-grep-pipe.py --range BASE   (from the top of a checkout)
Judged are the lines that the change adds to .sh and .bash files, without comments, quoted program text and here-documents.
A fixed text in front of the pipe is fine: it is written before grep can answer.
Exit: 0 clean, 1 findings, 2 cannot evaluate.
"""

import re
import subprocess
import sys

PIPEFAIL = re.compile(r"^[^#\n]*\bset\b[^#\n]*pipefail", re.M)
PIPE = re.compile(r"(?<!\|)\|&?\s*(?:[A-Z_]+=\S* +)*(?:command +)?[efz]?grep((?:\s+--?[A-Za-z][\w=-]*(?:\s+\d+\b)?)+)")
START = re.compile(r"^\s*(?:[A-Z_]+=\S* +)*(?:command +)?[efz]?grep((?:\s+--?[A-Za-z][\w=-]*(?:\s+\d+\b)?)+)")
QUIET = re.compile(r"\s(?:-[A-Za-z]*q|-[A-Za-z]*m\s*1\b|--quiet|--silent|--max-count[= ]1\b)")
FIXED = re.compile(r"(?:^|[;&|({]|\b(?:if|elif|while|until|then|do|else)\b)\s*(?:!\s*)?(?:printf|echo)\b[^$`;&|]*$")
HEREDOC = re.compile(r"(?<!<)<<(-?)\s*(['\"\\]?)(\w+)\2(?!<)")


def git(*args):
    run = subprocess.run(["git", *args], capture_output=True)
    if run.returncode:
        print(f"check-quiet-grep-pipe: git {args[0]} failed: {run.stderr.decode('utf-8', 'replace').strip()}", file=sys.stderr)
        sys.exit(2)
    return run.stdout.decode("utf-8", "replace")


def added(diff):
    lines = set()
    for start, count in re.findall(r"^@@ -\S+ \+(\d+)(?:,(\d+))? @@", diff, re.M):
        lines.update(range(int(start), int(start) + int(count or 1)))
    return lines


def findings(text):
    """Yield (number, line) for each pipe into a quiet grep that can break."""
    if not PIPEFAIL.search(text):
        return
    ends, before = [], ""
    for number, line in enumerate(text.split("\n"), 1):
        if ends:
            tabs, word = ends[0]
            if (line.lstrip("\t") if tabs else line) == word:
                ends.pop(0)
            continue
        if line.lstrip().startswith("#"):
            continue
        ends = [(tabs, word) for tabs, _, word in HEREDOC.findall(re.sub(r"\(\(.*?\)\)", "", line))]
        found = next((m for m in PIPE.finditer(line) if QUIET.search(m[1])), None)
        writer = line[: found.start()] if found else ""
        if not found and re.search(r"(?<!\|)\|&?\s*\\?$", before):
            found, writer = START.search(line), before.rstrip("\\ ").rstrip("|&")
        elif found and not writer.strip():
            writer = before.rstrip("\\ ")
        before = line
        if found and QUIET.search(found[1]) and line[: found.start()].count("'") % 2 == 0 and not FIXED.search(writer):
            yield number, line.strip()


def main(argv):
    if len(argv) != 3 or argv[1] != "--range":
        print("usage: check-quiet-grep-pipe.py --range BASE", file=sys.stderr)
        return 2
    base = git("merge-base", argv[2], "HEAD").strip()
    red = 0
    fields = iter(git("diff", "--name-status", "-z", "-M", "--diff-filter=d", base, "HEAD", "--", "*.sh", "*.bash").split("\0")[:-1])
    for status in fields:
        names = [next(fields) for _ in range(2 if status[0] in "RC" else 1)]
        path = names[-1]
        new = added(git("diff", "-U0", "-M", base, "HEAD", "--", *names))
        for number, line in findings(git("show", f"HEAD:{path}")):
            if number in new:
                print(f"{path}:{number}: {line}")
                red = 1
    if red:
        print("grep -q stops at the first hit. The writer in front of the pipe then gets a broken pipe, and pipefail turns the hit into 'not found', by chance.")
        print('Write it without the pipe:  grep -q word <<< "$text"   or   grep -q word < <(program)')
    return red


if __name__ == "__main__":
    sys.exit(main(sys.argv))
