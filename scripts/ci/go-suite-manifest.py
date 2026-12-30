"""Join go test -json events to go list -json from the same build configuration.

One row per build-selected test file of each package that started tests. Go
reports no file, so a file's outcome comes from the tests it declares.
"""

import argparse
import json
import re
import subprocess
from pathlib import Path

DECLARED = re.compile(r"^func ((?:Test|Fuzz|Example|Benchmark)\w*)\(", re.MULTILINE)


def packages(path):
    decoder = json.JSONDecoder()
    text = path.read_text(encoding="utf-8")
    offset = 0
    while offset < len(text):
        if text[offset].isspace():
            offset += 1
            continue
        package, offset = decoder.raw_decode(text, offset)
        yield package


def results(report):
    """Return (tests per package, package verdicts, whether a line was unreadable)."""
    tests, verdicts, damaged = {}, {}, False
    with report.open(encoding="utf-8") as events:
        for line in events:
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                damaged = True
                continue
            if not isinstance(event, dict) or "Action" not in event:
                damaged = True
                continue
            name, action, test = event.get("Package"), event["Action"], event.get("Test")
            if test:
                top = test.split("/")[0]
                seen = tests.setdefault(name, {})
                if action == "run":
                    seen.setdefault(top, None)
                elif action == "fail":
                    seen[top] = "fail"
                elif action in ("pass", "skip") and test == top and seen.get(top) != "fail":
                    seen[top] = action
            elif action in ("pass", "fail", "skip"):
                verdicts[name] = action
    return tests, verdicts, damaged


def outcome(declared, seen, verdict):
    mine = [seen[name] for name in declared if name in seen]
    broke_elsewhere = verdict == "fail" and "fail" not in seen.values()
    if "fail" in mine or None in mine or broke_elsewhere:
        return "ran 1"
    if declared:
        return "ran 0" if "pass" in mine else "skip"
    return "ran 0" if "pass" in seen.values() else "skip"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("--packages", "--report", "--out"):
        parser.add_argument(arg, required=True, type=Path)
    args = parser.parse_args()
    root = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())
    tracked = set(subprocess.check_output(["git", "-C", root, "ls-files", "-z"], text=True).split("\0"))
    tests, verdicts, partial = results(args.report)
    rows = {}
    for package in packages(args.packages):
        files = package.get("TestGoFiles", []) + package.get("XTestGoFiles", [])
        name = package["ImportPath"]
        cut_short = verdicts.get(name) == "fail" and (name not in tests or None in tests[name].values())
        if files and (name not in verdicts or cut_short):
            partial = True
        if name not in verdicts or name not in tests:
            continue
        directory = Path(package["Dir"]).resolve()
        for file in files:
            path = (directory / file).relative_to(root).as_posix()
            if path in tracked:
                declared = set(DECLARED.findall((directory / file).read_text(encoding="utf-8"))) - {"TestMain"}
                rows[path] = outcome(declared, tests[name], verdicts[name])
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("w", encoding="utf-8") as output:
        for path, result in sorted(rows.items()):
            print(result, path, file=output)
        if partial:
            print("partial", file=output)


if __name__ == "__main__":
    main()
