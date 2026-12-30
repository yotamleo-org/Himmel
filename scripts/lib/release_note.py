#!/usr/bin/env python3
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from pr_user_summary import live_lines  # noqa: E402

SECTIONS = (
    ("new", "What you can now do"),
    ("changed", "What changed that you will notice"),
    ("update", "What you must do on update"),
    ("known", "Known issues"),
)
HEADING = re.compile(r"##\s+release note\s*$", re.I)
ITEM = re.compile(r"-\s+(new|changed|update|known):\s*(\S.*)", re.I)
OTHER_KIND = re.compile(r"-\s+([a-z]+):(?!//)", re.I)
NONE = re.compile(r"(?:-\s+)?none,\s*internal\b[\s:,;.()\-–—]*(.*)", re.I)
NOT_PLAIN = (
    re.compile(r"(?:\bscripts/\S*[\w-]|(?<![\w./-])(?!(?-i:[A-Z][a-z]+\.js)(?!\w))[\w./-]*[\w-]\.(?:sh|mjs|cjs|js|ts|py|ps1)\b)", re.I),
    re.compile(r"(?<![\w-])--[A-Za-z][\w-]*"),
    re.compile(r"\b(?:himmel|luna|salus)-[0-9]+", re.I),
    re.compile(r"#[0-9]+"),
    re.compile(r"\b(?:hooks?|guards?|gates?|lanes?|chiefs?)\b", re.I),
)


def block(body):
    items, none_reason, unknown, inside, open_item = [], None, [], False, False
    for line in live_lines(body.replace("\r\n", "\n")):
        line = line.rstrip()
        if line.startswith("#"):
            inside, open_item = bool(HEADING.match(line)), False
            continue
        if not inside:
            continue
        item, none = ITEM.match(line), NONE.match(line)
        if item:
            items.append([item[1].lower(), item[2]])
            open_item = True
        elif none:
            none_reason, open_item = none[1], False
        elif open_item and line and not line.startswith(("-", "*", "<")):
            items[-1][1] += " " + line
        else:
            open_item = False
            other = OTHER_KIND.match(line)
            if other:
                unknown.append((other[1], line))
    return items, none_reason, unknown


def not_plain(text):
    return [m[0] for pattern in NOT_PLAIN for m in pattern.finditer(text)]


def render(log, audience=None):
    found = {kind: [] for kind, _ in SECTIONS}
    silent = 0
    for entry in log.split("\x1e")[1:]:
        body, _, paths = entry.partition("\x1f")
        listed = False
        seen = audience is None or any(noticeable(p, audience) for p in paths.splitlines() if p)
        for kind, text in block(body)[0] if seen else []:
            words = not_plain(text)
            if words:
                print(f"release-note: left out, '{words[0]}' in: {text}", file=sys.stderr)
                continue
            found[kind].append(f"- {text}")
            listed = True
        silent += not listed
    for kind, title in SECTIONS:
        if found[kind]:
            print(f"\n### {title}\n")
            print("\n".join(found[kind]))
    if silent:
        noun = "change" if silent == 1 else "changes"
        verb = "is" if silent == 1 else "are"
        kind = "without a release note" if audience is None else "that you will not notice"
        print(f"\n{silent} merged {noun} {kind} {verb} not listed here.")


def matches(glob, path):
    wild = {"**/": "(?:.*/)?", "**": ".*", "*": "[^/]*"}
    parts = re.split(r"(\*\*/|\*\*|\*)", glob)
    return re.fullmatch("".join(wild.get(p, re.escape(p)) for p in parts), path) is not None


def noticeable(path, audience):
    if re.search(r"(^|/)(tests?|fixtures|evidence)(/|[-_.])|\.test\.", path):
        return False
    verdict = audience["default"]
    for row in audience["rows"]:
        if matches(row["glob"], path):
            verdict = row["audience"]
    return verdict == "adopter"


def check(body, paths, audience):
    items, none_reason, unknown = block(body)
    bad = [
        f"'{word}' is not plain words, in the line: - {kind}: {text}"
        for kind, text in items
        for word in not_plain(text)
    ]
    kinds = dict(SECTIONS)
    bad += [
        f"'- {kind}:' has no words after it, in the line: {line}"
        if kind.lower() in kinds
        else f"'{kind}' is not new, changed, update or known, in the line: {line}"
        for kind, line in unknown
    ]
    if bad:
        return bad
    if items or not any(noticeable(p, audience) for p in paths):
        return []
    if none_reason is not None and len(none_reason.split()) >= 3:
        return []
    return [
        "this change touches what a user can notice: add a '## Release note' block with "
        "'- new:', '- changed:', '- update:' or '- known:' lines, or 'none, internal: <why, three words or more>' "
        "(docs/release/changelog-shape.md)"
    ]


def main(argv):
    if argv[1:2] == ["render"] and len(argv) <= 3:
        audience = json.loads(Path(argv[2]).read_text(encoding="utf-8")) if len(argv) == 3 else None
        render(sys.stdin.buffer.read().decode("utf-8", "replace"), audience)
        return 0
    if len(argv) == 5 and argv[1] == "check":
        body, paths, audience = (Path(a).read_text(encoding="utf-8") for a in argv[2:])
        reasons = check(body, paths.splitlines(), json.loads(audience))
        for reason in reasons:
            print(f"release-note: {reason}")
        return 1 if reasons else 0
    print("Usage: release_note.py render [<audience.json>] < log | check <body> <changed-files> <audience.json>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
