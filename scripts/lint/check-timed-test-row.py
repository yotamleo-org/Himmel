#!/usr/bin/env python3
"""Refuse a new test row that holds measured time against a small limit, or that starts JavaScript tests in a shell test without asking for their end.

Usage: check-timed-test-row.py --range BASE   (from the top of a checkout)
Judged are the lines that the change adds to test-*.sh and *.test.ts, .js, .mjs, .cjs and .tsx.
Not judged: a limit of two minutes or more, a limit around a wait (while, until), a lower limit, a here-document,
and a test with the tier `daily` in scripts/ci/suite-tiers.tsv, which runs in the timing pipeline.
Not judged for the end of JavaScript tests: the files in OWN_START, each with its reason.
Exit: 0 clean, 1 findings, 2 cannot evaluate.
"""

import re
import subprocess
import sys

TIERS = "scripts/ci/suite-tiers.tsv"
TEST = re.compile(r"(?:^|/)(?:test-[^/]*\.sh|[^/]*\.test\.(?:ts|tsx|js|mjs|cjs))$")
CLOCK = r"(?:\$?\bSECONDS\b|\$?\bEPOCHSECONDS\b|\$\(\s*date \+%s\w*%?\w*\s*\)|\b(?:Date|performance)\.now\(\))"
SET = re.compile(r"(?:^|[\s;({])(?:local |const |let |var )?(\w+)(?:: number)?\s*=\s*(?=(.+))")
WAIT = re.compile(r"(?:^|[;&|{(]|\b(?:do|then|else)\b)\s*(?:while|until)\b.*?(?:;\s*do\b|$)|\bsleep \"?\$\(\(.*?\)\)")
LOOP = re.compile(r"^\s*(?:while|until|for|select)\b(?!.*\bdone\b)")
ONE_LINE = re.compile(r"(?:^|[;&{(]|\b(?:do|then|else)\b)\s*(?:while|until|for|select)\b.*;\s*done\b")
RED = r"(?:(?:fail|bad|no|die|throw|process\.exit|(?:exit|return) [1-9])\b|(?:echo|printf)\b[^;]*?[\"']\s*FAIL)"
HEREDOC = re.compile(r"(?<!<)<<(-?)\s*(['\"\\]?)([A-Za-z_]\w*)\2(?!<)")
ROOM = 120
TAKES_VALUE = {
    "env": {"-u", "--unset", "-C", "--chdir"},
    "timeout": {"-k", "--kill-after", "-s", "--signal"},
    "nice": {"-n"},
    "time": {"-f", "-o"},
    "node": {"-r", "--require", "--import", "--loader", "--env-file", "-C", "--conditions", "--test-reporter", "--test-reporter-destination", "--test-name-pattern"},
    "bun": {"--cwd", "-c", "--config", "--env-file", "-r", "--preload"},
}
SHELLS = ("bash", "sh", "zsh")
BEFORE = {"if", "then", "elif", "else", "while", "until", "do", "!", "{", "exec", "command", "nohup"}
OWN_START = {
    "scripts/ci/test-bun-subfolder-home.sh": "tests what a plain bun test does to the home folder",
    "scripts/ci/test-js-suite-manifest.sh": "tests the program that reads the end of each file",
    "scripts/ci/test-root-vitest-sandbox.sh": "tests what a plain bun test does to the home folder",
    "scripts/ci/test-run-bun-tests-flake.sh": "counts the result of a plain bun test itself",
    "scripts/lib/test-js-tests-end.sh": "tests the program that asks for the end",
    "scripts/test-keyring-isolation.sh": "counts what a plain bun test wrote",
}


def git(*args):
    run = subprocess.run(["git", *args], capture_output=True)
    if run.returncode:
        print(f"check-timed-test-row: git {args[0]} failed: {run.stderr.decode('utf-8', 'replace').strip()}", file=sys.stderr)
        sys.exit(2)
    return run.stdout.decode("utf-8", "replace")


def added(diff):
    lines = set()
    for start, count in re.findall(r"^@@ -\S+ \+(\d+)(?:,(\d+))? @@", diff, re.M):
        lines.update(range(int(start), int(start) + int(count or 1)))
    return lines


def own(text):
    """The lines of a shell script, with the text of here-documents left empty."""
    lines, ends = [], []
    for line in text.split("\n"):
        if ends:
            tabs, word = ends[0]
            if (line.lstrip("\t") if tabs else line) == word:
                ends.pop(0)
            lines.append("")
            continue
        ends = [(tabs, word) for tabs, _, word in HEREDOC.findall(re.sub(r"\(\(.*?\)\)", "", line))]
        lines.append(line)
    return lines


def one_of(names):
    return r"(?:" + "|".join(sorted(map(re.escape, names))) + r")" if names else r"(?!)"


def clocks(lines):
    """Names that hold a time of day, names that hold a span of time, and names that hold a plain number."""
    stamps, spans, numbers = set(), set(), {}
    sets = [(m[1], m[2]) for line in lines for m in SET.finditer(line)]
    restarted = any(name == "SECONDS" for name, _ in sets)
    for name, value in sets:
        if restarted and re.match(r"\"?\$\{?SECONDS\b", value):
            spans.add(name)
        elif re.match(rf"\"?{CLOCK}\"?\s*(?:[;,)]|$|&&|#)", value):
            stamps.add(name)
        elif plain := re.match(r"\"?(\d[\d_]*)\"?\s*(?:;|$|#)", value):
            numbers[name] = int(plain[1].replace("_", ""))
    span = rf"(?:{CLOCK}|\$?\b{one_of(stamps)}\b)\s*-\s*(?:{CLOCK}|\$?\{{?\b\w+\b)"
    for name, value in sets:
        if name not in stamps and re.match(rf"[\"$(\s]*{span}", value):
            spans.add(name)
    if restarted:
        spans.add("SECONDS")
    return rf"(?:{span}|\$?\{{?\b{one_of(spans)}\b\}}?)", numbers


def waits(lines):
    """For each line, whether it stands in the body of a loop that waits."""
    loops = []
    for line in lines:
        opens = LOOP.match(line)
        if not opens and loops and re.search(r"(?:^|;)\s*done\b", line) and not ONE_LINE.search(line):
            loops.pop()
        yield any(loops)
        if opens:
            loops.append(not re.match(r"\s*(?:for|select)\b", line))


def size(limit, numbers):
    """The value of a number, a name or a product of them; a name that the file does not set counts as 0."""
    value = 1
    for word in re.findall(r"\w+", limit):
        digits = re.match(r"\d[\d_]*", word)
        value *= int(digits[0].replace("_", "")) if digits else numbers.get(word, 0)
    return value


def findings(text, shell=True):
    """Yield (number, line) for each row that fails when the computer is slow."""
    lines = own(text) if shell else text.split("\n")
    if not re.search(CLOCK, text):
        return
    span, numbers = clocks(lines)
    span += r"(?:[\s)]*/ *1000000\b)?"
    limit = r"[\"$({\s]*(\w+(?:\s*\*\s*\$?\w+)*)"
    under = re.compile(
        rf"{span}[\s)\"}}]*(?:-l[te]|<=?)\s*{limit}"
        rf"|expect\(\s*(?:Math\.\w+\()?{span}[\s)]*\.toBeLessThan(?:OrEqual)?\({limit}"
        rf"|{span}[\s)\"}}]*(?:-g[te]|>=?)\s*{limit}(?P<red>(?:(?!\|\||\belse\b).)*?(?:&&|\bthen\b|[;{{)])\s*{RED})?"
    )
    room = ROOM * 1000 if re.search(r"%3N|/ *1000000\b" if shell else r"%3N|\.now\(\)", text) else ROOM
    waiting = list(waits(lines)) if shell else [False] * len(lines)
    for number, line in enumerate(lines, 1):
        if line.lstrip().startswith(("#", "//")):
            continue
        row = WAIT.sub(" ", line)
        own_end = len(row)
        if re.search(r"(?:\bthen|\{)\s*$", row) and number < len(lines):
            row += " " + lines[number].strip()
        for found in under.finditer(row):
            if found.start() >= own_end:
                break
            upper = found[3] is not None
            if upper and (waiting[number - 1] or not found["red"]):
                continue
            if size(next(g for g in found.groups() if g), numbers) < room:
                yield number, line.strip()
                break


def commands(text, at=0, end="", found=None):
    """The simple commands of a shell text from `at` up to `end`, each as (place, words), and the place after it."""
    found = [] if found is None else found
    words, word, start = [], None, at

    def inner(i, close):
        return commands(text, i, close, found)[1]

    def braces(i):
        depth = 0
        for part in re.compile(r"\\.|'}'|\$\{|}", re.S).finditer(text, i):
            depth += {"${": 1, "}": -1}.get(part[0], 0)
            if not depth:
                return part.end()
        return len(text)

    while at < len(text):
        c, two = text[at], text[at:at + 2]
        if c == end:
            at += 1
            break
        if c == "#" and word is None:
            at = (text + "\n").index("\n", at)
        elif c in " \t\n;&|()<>":
            if word is not None:
                words.append(word)
            word = None
            if c in "<>":
                at += len(re.match(r"[<>]+&?", text[at:at + 4])[0])
                continue
            if c not in " \t":
                found.append((start, words))
                words = []
            at = inner(at + 1, ")") if c == "(" else at + 1
        else:
            if not words and word is None:
                start = at
            if two == "\\\n":
                at += 2
                continue
            word = word or ""
            if c == "\\":
                word += text[at + 1:at + 2]
                at += 2
            elif c == "'":
                close = (text + "'").index("'", at + 1)
                word += text[at + 1:close]
                at = close + 1
            elif c == '"':
                at += 1
                while at < len(text) and text[at] != '"':
                    if text[at] == "\\":
                        word += text[at + 1:at + 2].strip("\n")
                        at += 2
                    elif text[at:at + 2] == "$(":
                        at = inner(at + 2, ")")
                    elif text[at] == "`":
                        at = inner(at + 1, "`")
                    else:
                        close = braces(at) if text[at:at + 2] == "${" else at + 1
                        word += text[at:close]
                        at = close
                at += 1
            elif two == "$(":
                at = inner(at + 2, ")")
            elif two == "${":
                close = braces(at)
                word += text[at:close]
                at = close
            elif c == "`":
                at = inner(at + 1, "`")
            else:
                word += c
                at += 1
    if word is not None:
        words.append(word)
    found.append((start, words))
    return found, at


def after_options(name, words):
    """The words after the options of a program."""
    while words and words[0][:1] in ("-", "+"):
        takes = re.fullmatch(r"[-+]\w*[oO]", words[0]) if name in SHELLS else words[0] in TAKES_VALUE[name]
        words = words[2 if takes else 1:]
    return words


def starts_js_tests(words):
    name = ""
    while words and (not name or name in BEFORE or name in ("env", "timeout", "nice", "time")):
        name, words = "" if re.match(r"\w+=", words[0]) else words[0].rsplit("/", 1)[-1], words[1:]
        if name in ("env", "timeout", "nice", "time"):
            words = after_options(name, words)[name == "timeout":]
    if name in SHELLS:
        rest = after_options(name, words)
        asked = any(re.fullmatch(r"-\w*c\w*", word) for word in words[:len(words) - len(rest)])
        return asked and any(starts_js_tests(inner) for _, inner in commands("".join(rest[:1]))[0])
    named = re.match(r"\$\{?\w*?(node|bun)(?![a-z])", name, re.I)
    name = named[1].lower() if named else name
    if name == "bun":
        return after_options(name, words)[:1] == ["test"]
    return name == "node" and "--test" in words[:len(words) - len(after_options(name, words))]


def bare_starts(text):
    """Yield (number, line) for each start of node --test or bun test that nobody asks for its end."""
    lines = own(text)
    text = "\n".join(lines)
    for number in sorted({text.count("\n", 0, at) for at, words in commands(text)[0] if starts_js_tests(words)}):
        yield number + 1, lines[number].strip()


def main(argv):
    if len(argv) != 3 or argv[1] != "--range":
        print("usage: check-timed-test-row.py --range BASE", file=sys.stderr)
        return 2
    base = git("merge-base", argv[2], "HEAD").strip()
    daily = {row.split("\t")[0] for row in git("show", f"HEAD:{TIERS}").split("\n") if row.split("\t")[1:2] == ["daily"]}
    slow = bare = 0
    fields = iter(git("diff", "--name-status", "-z", "-M", "--diff-filter=d", base, "HEAD").split("\0")[:-1])
    for status in fields:
        names = [next(fields) for _ in range(2 if status[0] in "RC" else 1)]
        path = names[-1]
        shell = path.endswith(".sh")
        timed, starts = path not in daily, shell and path not in OWN_START
        if not TEST.search(path) or not (timed or starts):
            continue
        new = added(git("diff", "-U0", "-M", base, "HEAD", "--", *names))
        text = git("show", f"HEAD:{path}")
        for number, line in findings(text, shell) if timed else ():
            if number in new:
                print(f"{path}:{number}: {line[:300]}")
                slow = 1
        for number, line in bare_starts(text) if starts else ():
            if number in new:
                print(f"{path}:{number}: {line[:300]}")
                bare = 1
    if bare:
        print("A JavaScript test file that stops halfway with exit code 0 stays green here. Put `bash scripts/lib/js-tests-end.sh --` in front of `node --test` or `bun test`.")
    if slow:
        print("This row turns red when the computer is slow, on any change. Choose what fits:")
        print("- Wait for the event: a file, a line of output, the end of the process. Then check what it says.")
        print("- Something must be cut off: let it hang for ten minutes and allow five, or check which limit the program passed on.")
        print(f"- Speed is the subject: put the row into a shell test of its own with the tier `daily` in {TIERS}.")
    return slow or bare


if __name__ == "__main__":
    sys.exit(main(sys.argv))
