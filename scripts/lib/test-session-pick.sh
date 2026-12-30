#!/usr/bin/env bash
# Promise: without this suite a count could open a recorded session that worked in a private folder, or one in doubt.
set -uo pipefail
exec python3 -B "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-session-pick.py"
