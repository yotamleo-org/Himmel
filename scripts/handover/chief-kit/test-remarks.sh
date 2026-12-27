#!/usr/bin/env bash
# Promise: what is typed to a chief is stored once and word for word, and is never done without a place to look.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
python3 "$HERE/test-remarks.py"
