#!/usr/bin/env bash
# standalone-cli: operator — locked, size-bounded line append by hand; runs log_append.py (else log-append.mjs), which test-log-append-parity.sh holds byte-identical
set -u
unset CDPATH
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || { echo "log-append: cannot find its own directory" >&2; exit 1; }
if command -v python3 >/dev/null 2>&1; then
    exec python3 -I "$here/log_append.py" "$@"
fi
if command -v node >/dev/null 2>&1; then
    exec node "$here/log-append.mjs" "$@"
fi
echo "log-append: refusing to append without python3 or node (a shell open would follow a swapped-in symlink)" >&2
exit 1
