#!/usr/bin/env bash
# scripts/lib/portable-timeout.sh — SOURCED.

_portable_timeout_src="${BASH_SOURCE[0]}"
case "$_portable_timeout_src" in */*) ;; *) _portable_timeout_src="./$_portable_timeout_src" ;; esac
_portable_timeout_dir="$(cd "${_portable_timeout_src%/*}" && pwd)/shims"
_portable_timeout_have=0
if command -v timeout >/dev/null 2>&1 && timeout --version >/dev/null 2>&1; then
    _portable_timeout_have=1
fi
if [ "$_portable_timeout_have" = 0 ]; then
    case ":$PATH:" in
        *":$_portable_timeout_dir:"*) ;;
        *) PATH="$_portable_timeout_dir:$PATH"; export PATH ;;
    esac
fi
unset _portable_timeout_src _portable_timeout_dir _portable_timeout_have
