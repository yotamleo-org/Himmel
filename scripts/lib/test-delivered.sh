#!/usr/bin/env bash
# Runs the hermetic Python rows of scripts/lib/delivered.py under the shell-suite runner.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 "$HERE/test-delivered.py"
