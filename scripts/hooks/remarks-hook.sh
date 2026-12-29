#!/usr/bin/env bash
# SessionStart: a chief session is shown what was typed to it and is not handled yet.
# The work is scripts/handover/chief-kit/remarks.py; this file is its wired entry.
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../handover/chief-kit" && pwd)"
[ -r "$kit/remarks.py" ] || { echo "remarks-hook: cannot read $kit/remarks.py" >&2; exit 0; }
python3 -I "$kit/remarks.py" hook
exit 0
