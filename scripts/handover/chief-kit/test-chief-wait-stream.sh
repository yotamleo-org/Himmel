#!/usr/bin/env bash
# Offline process tests: no provider, bridge or remote transport.
set -uo pipefail

run_stream_tests() {
    if [ "$#" -gt 1 ]; then
        exec python3 -I "$@"
    fi
    exec python3 -I - "$1" <<'PY'
import importlib.util
import subprocess
import sys
import unittest

path = sys.argv[1]
spec = importlib.util.spec_from_file_location('stream_suite', path)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
suite = unittest.defaultTestLoader.loadTestsFromModule(module)
names = [case.id().split('.', 1)[1] for group in suite for case in group]
workers = [subprocess.Popen([sys.executable, '-I', path, *names[i::2]])
           for i in range(2) if names[i::2]]
statuses = [worker.wait() for worker in workers]
sys.exit(1 if not statuses or any(statuses) else 0)
PY
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    HERE="$(cd "$(dirname "$0")" && pwd)"
    run_stream_tests "$HERE/test-chief-wait-stream.py" "$@"
fi
