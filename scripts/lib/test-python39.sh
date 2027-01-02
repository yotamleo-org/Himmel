#!/usr/bin/env bash
# Promise: Python 3.9, the version a Mac brings along and the lowest one the setup guide names, reads every Python file of ours and loads every program that can be loaded without starting it.
# Usage: bash scripts/lib/test-python39.sh [<python 3.9>]
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
py=${1:-}
for p in python3.9 /usr/bin/python3; do
    [ -z "$py" ] && "$p" -c 'import sys; sys.exit(sys.version_info[:2] != (3, 9))' 2> /dev/null && py=$p
done
if [ -z "$py" ]; then
    [ "$(uname -s)" != Darwin ] || { echo "FAIL no Python 3.9 on this Mac, /usr/bin/python3 should be one"; exit 1; }
    echo "SKIP: no Python 3.9 on this machine; a Mac has it as /usr/bin/python3"; exit 0
fi
"$py" -I -B - "$(git ls-files '*.py')" << 'PY'
import concurrent.futures
import re
import subprocess
import sys

if sys.version_info[:2] != (3, 9):
    sys.exit(f"FAIL this is Python {sys.version.split()[0]}, not 3.9")

LOAD = """
import os, runpy, sys
path = sys.argv[1]
sys.argv = [path]
sys.path[0] = os.path.dirname(os.path.abspath(path))
try:
    runpy.run_path(path, run_name="loaded")
except ModuleNotFoundError as e:
    sys.exit(3 if e.name.split(".")[0] in {names} else f"ModuleNotFoundError: {{e}}")
except FileNotFoundError as e:
    sys.exit(3 if os.path.basename(str(e.filename)) == "boot_id" else f"FileNotFoundError: {{e}}")
except SystemExit:
    sys.exit(3)
"""
OPTIONAL = {"yaml", "numpy", "playwright", "scrapling", "faster_whisper", "sentence_transformers", "torch", "tomllib", "mcp", "anyio", "httpx"}
TEST = re.compile(r"(^|/)(test[-_]?[^/]*|tests?/.*|fixtures/.*|testdata/.*|conftest\.py)$")


loaded = []
stopped = []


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
    if run.returncode not in (0, 3):
        return f"{path}: {(run.stderr.strip() or 'no message').splitlines()[-1]}"
    (stopped if run.returncode else loaded).append(path)
    return None


files = sys.argv[1].split("\n")
with concurrent.futures.ThreadPoolExecutor(6) as pool:
    bad = [b for b in pool.map(load, files) if b]
print("\n".join(f"FAIL {b}" for b in bad) or f"PASS Python {sys.version.split()[0]} loads {len(loaded)} programs, {len(stopped)} stop early (an extra package, the boot id of Linux or an argument is missing), and it reads {len(files) - len(loaded) - len(stopped)} other files")
sys.exit(bool(bad))
PY
