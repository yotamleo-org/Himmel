#!/usr/bin/env bash
# Promise: hooks that himmel's old installer wrote into a user's own profile keep working, because the files they call stay where they are.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
fail=0
for f in scripts/hooks/run-hook-with-bash.js \
    scripts/hooks/refresh-where-are-we-on-end.sh \
    scripts/hooks/telegram-session-end.sh; do
    if [ -f "$f" ]; then
        echo "PASS: $f"
    else
        echo "FAIL: $f is missing. himmel's old installer wrote its path into the user's hermes himmel_agent profile, which still calls it, and himmel does not edit that profile. Keep the file at this path."
        fail=1
    fi
done
exit "$fail"
