import collections
import concurrent.futures
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


HERE = Path(__file__).parent


def parse_file(path):
    with path.open("rb") as stream:
        needs_quote_check = re.search(rb"\b(?:awk|sed|perl)(?:\s|$)", stream.read())
    command = ["bash", HERE / "hook-parse-check.sh", path] if needs_quote_check else ["bash", "-n", path]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode == 0:
        return []
    message = os.fsdecode(result.stdout).strip()
    if needs_quote_check and result.returncode == 1:
        matches = re.findall(r"^  \[(parse|quote-break)\] (.*)$", os.fsdecode(result.stdout), re.M)
        if matches:
            return matches
    return [("parse", message or "shell syntax check failed")]


def scan(batch, shellcheck, shellcheck_dir):
    findings = collections.defaultdict(list)
    files = list(batch)
    result = subprocess.check_output(["awk", "-f", HERE / "shell-lint-batch.awk", *files])
    for row in os.fsdecode(result).split("\n"):
        if row:
            index, tag, number, line = row.split("\t", 3)
            findings[files[int(index)]].append((tag, f"line {number}: {line}"))
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        for path, issues in zip(files, pool.map(parse_file, files)):
            findings[path].extend(issues)
    if shellcheck:
        result = subprocess.run(["shellcheck", "--format=json", "--", *files], cwd=shellcheck_dir, stdout=subprocess.PIPE)
        if result.returncode:
            if result.returncode != 1:
                raise RuntimeError(f"shellcheck exited {result.returncode}")
            diagnostics = collections.defaultdict(list)
            for row in json.loads(result.stdout):
                diagnostics[Path(row["file"])].append(f'line {row["line"]}: SC{row["code"]} {row["message"]}')
            if not diagnostics or set(diagnostics) - set(files):
                raise RuntimeError("unattributed shellcheck failure")
            for path, messages in diagnostics.items():
                findings[path].append(("shellcheck", "\n    ".join(messages)))
    return findings


def lines(fd):
    return [os.fsdecode(s) for s in fd.read().split(b"\n") if s]


def snapshot(root, destination, names):
    subprocess.run([sys.executable, HERE.parent / "lib" / "staged-index-files.py", destination],
                   input=names, cwd=root, check=True)


def shellcheck_reads_sources(scratch, configs):
    if os.environ.get("SHELLCHECK_OPTS"):
        return True
    home = Path.home()
    candidates = [scratch / os.fsdecode(name) for name in configs]
    candidates.extend([home / ".shellcheckrc",
                       Path(os.environ.get("XDG_CONFIG_HOME") or home / ".config") / "shellcheckrc"])
    if os.environ.get("APPDATA"):
        candidates.append(Path(os.environ["APPDATA"]) / "shellcheckrc")
    enabled = re.compile(rb"""^[ \t]*external-sources[ \t]*=[ \t]*["']?true["']?(?:[ \t#\r]|$)""", re.M | re.I)
    return any(rc.is_file() and enabled.search(rc.read_bytes()) for rc in candidates)


def lint(scratch):
    root, baseline, write, shellcheck, explicit = sys.argv[1:]
    limits = {}
    with os.fdopen(3, "rb") as source:
        for row in lines(source):
            fields = row.split("\t")
            if len(fields) >= 3:
                limits[tuple(fields[:2])] = int(fields[2])
    paths = {Path(p).absolute(): p for p in lines(sys.stdin.buffer)}
    with os.fdopen(4, "rb") as source:
        staged = lines(source)
    if staged:
        names = b"".join(os.fsencode(p) + b"\0" for p in staged)
        configs = []
        if shellcheck == "1":
            tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=root)
            configs = [p for p in tracked.split(b"\0") if os.path.basename(p) in (b".shellcheckrc", b"shellcheckrc")]
            names += b"".join(p + b"\0" for p in configs)
        snapshot(root, scratch, names)
        if shellcheck == "1" and shellcheck_reads_sources(scratch, configs):
            snapshot(root, scratch, tracked)
        for rel in staged:
            path = scratch / rel
            if path.is_file():
                paths[path] = str(Path(root) / rel)
    checked = missing = failures = 0
    shell_files = {}
    rows = []
    for path, name in paths.items():
        if "scripts/statusline/" in name:
            continue
        if not path.is_file():
            print(f"shell-lint: skipping missing file: {name}", file=sys.stderr)
            missing += 1
            continue
        with path.open("rb") as source:
            shell = path.suffix == ".sh" or re.match(rb"^#![^\n]*sh", source.readline(8192))
        if shell:
            shell_files[path] = name
        if shell or scratch not in path.parents:
            checked += 1
    files = list(shell_files)
    for start in range(0, len(files), 128):
        issues = scan(files[start:start + 128], shellcheck == "1", scratch if staged else None)
        for path, findings in issues.items():
            name = shell_files[path]
            key = name
            if root and name.startswith(root + os.sep):
                key = name[len(root) + 1:]
            if key.startswith("./"):
                key = key[2:]
            counts = collections.Counter(tag for tag, _ in findings)
            rows.extend(f"{key}\t{tag}\t{n}\n" for tag, n in counts.items() if tag != "parse")
            report = [(tag, msg) for tag, msg in findings if tag == "parse" or
                      (write != "1" and counts[tag] > limits.get((key, tag), 0))]
            if report:
                failures += 1
                print(f"{name}:")
                for tag, msg in report:
                    print(f"  [{tag}] {msg}")
    if explicit == "1" and not checked and missing:
        print("shell-lint: none of the named files exist", file=sys.stderr)
        return 2
    if write == "1":
        Path(baseline).write_bytes(os.fsencode("".join(sorted(rows))))
        print(f"shell-lint: wrote {len(rows)} baseline row(s) to {baseline}")
    if failures:
        print(f"shell-lint: {failures} file(s) with issues")
        return 1
    print(f"shell-lint: clean ({checked} file(s) checked)")
    return 0


if __name__ == "__main__":
    try:
        with tempfile.TemporaryDirectory() as directory:
            sys.exit(lint(Path(directory)))
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"shell-lint: {error}", file=sys.stderr)
        sys.exit(2)
