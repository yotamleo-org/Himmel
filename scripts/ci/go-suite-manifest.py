"""Join go test -json events to go list -json from the same build configuration.

Go reports results by package. Each row names one build-selected test file
in a package that actually started tests, with the package's outcome.
"""

import argparse
import json
import subprocess
from pathlib import Path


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
    started = set()
    passed = set()
    outcomes = {}
    partial = False
    with report.open(encoding="utf-8") as events:
        for line in events:
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                partial = True
                continue
            name, action = event.get("Package"), event["Action"]
            if event.get("Test"):
                if action == "run":
                    started.add(name)
                elif action == "pass":
                    passed.add(name)
            elif name in started:
                if action == "fail":
                    outcomes[name] = "ran 1"
                elif action in ("pass", "skip"):
                    outcomes[name] = "ran 0" if name in passed else "skip"
    return outcomes, partial or bool(started - outcomes.keys())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("--packages", "--report", "--out"):
        parser.add_argument(arg, required=True, type=Path)
    args = parser.parse_args()
    root = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())
    tracked = set(subprocess.check_output(["git", "-C", root, "ls-files", "-z"], text=True).split("\0"))
    outcomes, partial = results(args.report)
    rows = {}
    for package in packages(args.packages):
        outcome = outcomes.pop(package["ImportPath"], None)
        if outcome is None:
            continue
        directory = Path(package["Dir"]).resolve().relative_to(root)
        for name in package.get("TestGoFiles", []) + package.get("XTestGoFiles", []):
            path = (directory / name).as_posix()
            if path in tracked:
                rows[path] = outcome
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("w", encoding="utf-8") as output:
        for path, outcome in sorted(rows.items()):
            print(outcome, path, file=output)
        if partial or outcomes:
            print("partial", file=output)


if __name__ == "__main__":
    main()
