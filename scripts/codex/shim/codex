#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
set -u

_self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 127

_is_exec=0
_seen_word=0
for _a in "$@"; do
    case "$_a" in
        exec) _is_exec=1; break ;;
        -*) ;;
        *)
            if [ "$_seen_word" = 0 ] && [ "$_a" = e ]; then _is_exec=1; break; fi
            _seen_word=1 ;;
    esac
done

if [ "$_is_exec" = 1 ] && [ "${HIMMEL_CODEX_DISPATCH:-}" != 1 ] && [ "${CODEX_EXEC_RAW_OK:-0}" != 1 ]; then
    echo "codex shim: raw 'codex exec' refused - dispatch through the chokepoint: bash scripts/codex/dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [args...] (ACL preflight, model/sandbox pins, job registry, watchdog timebox + flow-run-ledger rows). Bypass for a deliberate one-off: CODEX_EXEC_RAW_OK=1 in the launching shell." >&2
    exit 2
fi

_real=""
_old_ifs="$IFS"
IFS=:
for _d in $PATH; do
    [ -n "$_d" ] || _d=.
    _p="$(cd "$_d" 2>/dev/null && pwd -P)" || continue
    [ "$_p" != "$_self_dir" ] || continue
    if [ -f "$_p/codex" ] && [ -x "$_p/codex" ]; then
        _real="$_p/codex"
        break
    fi
done
IFS="$_old_ifs"

if [ -z "$_real" ]; then
    echo "codex shim: no codex on PATH beyond the shim" >&2
    exit 127
fi
exec "$_real" "$@"
