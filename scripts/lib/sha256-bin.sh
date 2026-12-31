#!/usr/bin/env bash
# scripts/lib/sha256-bin.sh — SOURCED.

_sha256_bin_resolve() {
    if command -v sha256sum >/dev/null 2>&1; then
        _SHA256_CMD="sha256sum"
    elif command -v shasum >/dev/null 2>&1; then
        _SHA256_CMD="shasum -a 256"
    else
        _SHA256_CMD=""
        echo "sha256-bin: no 'sha256sum'/'shasum' on PATH -- sha256_hex fails closed" >&2
        return 1
    fi
}
_sha256_bin_resolve || true

sha256_hex() {
    [ -n "$_SHA256_CMD" ] || return 1
    local out
    if [ $# -gt 0 ]; then
        out=$($_SHA256_CMD -- "$@") || return 1
    else
        out=$($_SHA256_CMD) || return 1
    fi
    local hex
    hex=$(printf '%s\n' "$out" | awk '{print $1}')
    printf '%s\n' "${hex#\\}"
}
