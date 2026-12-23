#!/usr/bin/env python3
import re
import sys

TEMPLATE = (
    "## User summary",
    "<who notices this change and what is different for them, in plain words; no file paths>",
)
MIN_WORDS = 5
EDGE = "([{\"'“”‘’*_.,;:!?)]}"
WORD = re.compile(r"[A-Za-z][A-Za-z'’-]*")
NUMBER = re.compile(r"[0-9]+(?:[.,][0-9]+)*%?")
INNER_CAPITAL = re.compile(r"[a-z][A-Z]")
FILLER = {"n/a", "none", "-", "...", "…"}


def live_lines(text):
    text = re.sub(r"<!--.*?(?:-->|\Z)", "", text, flags=re.S)
    fence = ""
    for raw in text.split("\n"):
        stripped = raw.strip()
        if fence:
            if len(stripped) >= len(fence) and set(stripped) == {fence[0]}:
                fence = ""
            continue
        if raw.expandtabs(4).startswith("    "):
            continue
        opener = re.match(r"(`{3,}|~{3,})", stripped)
        if opener:
            fence = opener[1]
            continue
        yield raw.lstrip(" ")


def heading_of(line):
    match = re.match(r"(#{1,6})\s+(\S.*)", line)
    if not match:
        return None
    label = re.sub(r"\s+#+\s*$", "", match[2].rstrip())
    return len(match[1]), " ".join(label.split()).casefold()


def is_user_summary(heading):
    return heading is not None and heading == (2, "user summary")


def placeholder(section):
    if re.search(r"\{\{[^{}\n]*\}\}", section):
        return True
    for hint in re.finditer(r"<[A-Za-z][^<>=/\n]{0,200}>", section):
        if re.search(r"\s", hint[0][1:-1]):
            return True
    if re.search(r"\b(?:TODO|TBD|TBC)\b", section, re.I):
        return True
    return section.strip().casefold() in FILLER


def count_words(lines):
    total = 0
    for line in lines:
        line = re.sub(r"^\s*(?:[-*+]\s+|\d+[.)]\s+|>\s*)", "", line)
        line = re.sub(r"`[^`\n]*`", " ", line)
        line = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", line)
        line = re.sub(r"https?://\S+", "", line)
        for token in line.split():
            token = token.strip(EDGE)
            if WORD.fullmatch(token) and not INNER_CAPITAL.search(token):
                total += 1
            elif NUMBER.fullmatch(token):
                total += 1
    return total


def verdict(text):
    lines = list(live_lines(text))
    headings = [(i, heading_of(line)) for i, line in enumerate(lines)]
    headings = [(i, h) for i, h in headings if h is not None]
    if not headings or not is_user_summary(headings[0][1]):
        if any(is_user_summary(h) for _, h in headings[1:]):
            return "'## User summary' must be the first heading of the body"
        return "no '## User summary' section"
    start = headings[0][0] + 1
    end = headings[1][0] if len(headings) > 1 else len(lines)
    section = lines[start:end]
    if placeholder("\n".join(section)):
        return "the user summary is still a placeholder"
    if count_words(section) < MIN_WORDS:
        return (
            f"the user summary needs at least {MIN_WORDS} plain words "
            "(paths, code, SHAs, ticket keys and identifiers do not count)"
        )
    return None


def main(argv):
    if len(argv) != 2:
        print("Usage: pr_user_summary.py <body-file|->", file=sys.stderr)
        return 2
    try:
        if argv[1] == "-":
            data = sys.stdin.buffer.read()
        else:
            with open(argv[1], "rb") as handle:
                data = handle.read()
        text = data.decode("utf-8")
    except (OSError, UnicodeDecodeError) as err:
        print(f"pr_user_summary.py: cannot read the body: {err}", file=sys.stderr)
        return 2
    reason = verdict(text.replace("\r\n", "\n"))
    if reason is None:
        return 0
    print(f"user-summary: {reason}")
    for line in TEMPLATE:
        print(f"  {line}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
