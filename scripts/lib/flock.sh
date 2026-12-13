#!/usr/bin/env bash
HIMMEL_FLOCK_BIN=""
if [ -n "$(type -P flock)" ]; then
    HIMMEL_FLOCK_BIN=flock
elif command -v perl >/dev/null 2>&1; then
    HIMMEL_FLOCK_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/flock-fallback/flock"
fi
if [ -n "$HIMMEL_FLOCK_BIN" ]; then
    himmel_flock() { "$HIMMEL_FLOCK_BIN" "$@"; }
fi
