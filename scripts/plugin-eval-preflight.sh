#!/usr/bin/env bash
# Preflight for `/plugin-eval` (bank check + version floor): exit 0 prints PROCEED, exit 1 the reason on stderr.
# Platform guard: POSIX bash 3.2+ and coreutils (grep, sort -V).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MIN_VERSION="2.1.269"

bank="$(env -u CADENCE_USAGE_LAUNCH CADENCE_USAGE_WORKER=plugin-eval bash "$SCRIPT_DIR/lib/usage-preflight.sh" 2>/dev/null)"
bank_rc=$?
if [ "$bank_rc" -ne 0 ]; then
    echo "plugin-eval-preflight: refused — usage-preflight.sh exited $bank_rc (contract is always-0; treat as a failed bank check)" >&2
    exit 1
fi
case "$bank" in
    PROCEED) ;;
    *) echo "plugin-eval-preflight: refused — the usage is used up or cannot be read: bank preflight returned ${bank:-nothing}" >&2
       exit 1 ;;
esac

version_line="$(claude --version 2>/dev/null)" || {
    echo "plugin-eval-preflight: refused — claude --version failed" >&2
    exit 1
}
version="$(printf '%s' "$version_line" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
if [ -z "$version" ]; then
    echo "plugin-eval-preflight: refused — could not parse a version from '$version_line'" >&2
    exit 1
fi

if ! printf '%s\n%s\n' "$MIN_VERSION" "$version" | sort -C -V 2>/dev/null; then
    echo "plugin-eval-preflight: refused — claude $version is below the $MIN_VERSION floor claude plugin eval needs" >&2
    exit 1
fi

echo "PROCEED"
