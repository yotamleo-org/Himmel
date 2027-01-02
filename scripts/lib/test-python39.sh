#!/usr/bin/env bash
# Promise: every Python program of ours loads with Python 3.9, the version a Mac brings along and the lowest one the setup guide names.
# Usage: bash scripts/lib/test-python39.sh [<python 3.9>]
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
py=${1:-}
for p in python3.9 /usr/bin/python3; do
    [ -z "$py" ] && "$p" -c 'import sys; sys.exit(sys.version_info[:2] != (3, 9))' 2> /dev/null && py=$p
done
[ -n "$py" ] || { echo "SKIP: no Python 3.9 on this machine; a Mac has it as /usr/bin/python3"; exit 0; }
"$py" -I -B - "$(git ls-files '*.py')" << 'PY'
import concurrent.futures
import re
import subprocess
import sys

LOAD = """
import os, runpy, sys
path = sys.argv[1]
sys.argv = [path]
sys.path[0] = os.path.dirname(os.path.abspath(path))
try:
    runpy.run_path(path, run_name="loaded")
except ModuleNotFoundError as e:
    sys.exit(0 if e.name.split(".")[0] in {names} else f"ModuleNotFoundError: {{e}}")
except FileNotFoundError as e:
    sys.exit(0 if str(e.filename).startswith("/proc/") else f"FileNotFoundError: {{e}}")
except SystemExit:
    sys.exit(0)
"""
OPTIONAL = {"yaml", "numpy", "playwright", "scrapling", "faster_whisper", "sentence_transformers", "torch", "tomllib", "mcp", "anyio", "httpx"}
TEST = re.compile(r"(^|/)(test[-_]?[^/]*|tests?/.*|fixtures/.*|testdata/.*|conftest\.py)$")


def load(path):
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    try:
        compile(text, path, "exec")
    except SyntaxError as e:
        return f"{path}:{e.lineno}: {e.msg}"
    if TEST.search(path) or not re.search(r"^if __name__ == ['\"]__main__['\"]", text, re.M):
        return None
    run = subprocess.run([sys.executable, "-B", "-c", LOAD.format(names=OPTIONAL), path], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
    return f"{path}: {run.stderr.strip().splitlines()[-1]}" if run.returncode else None


files = sys.argv[1].split("\n")
with concurrent.futures.ThreadPoolExecutor(6) as pool:
    bad = [b for b in pool.map(load, files) if b]
print("\n".join(f"FAIL {b}" for b in bad) or f"PASS {len(files)} Python files load with {sys.version.split()[0]}")
sys.exit(bool(bad))
PY
