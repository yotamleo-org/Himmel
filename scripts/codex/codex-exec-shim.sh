#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
set -u
set -f

_self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 127

_is_exec=0
for _a in "$@"; do
    case "$_a" in
        exec|e) _is_exec=1; break ;;
    esac
done

if [ "$_is_exec" = 1 ] && [ "${HIMMEL_CODEX_DISPATCH:-}" != 1 ] && [ "${CODEX_EXEC_RAW_OK:-0}" != 1 ]; then
    echo "codex shim: raw 'codex exec' refused - dispatch through the chokepoint: bash scripts/codex/dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [args...] (ACL preflight, model/sandbox pins, job registry, watchdog timebox + flow-run-ledger rows). Bypass for a deliberate one-off: CODEX_EXEC_RAW_OK=1 in the launching shell." >&2
    exit 2
fi

if [ "$_is_exec" = 1 ] && [ "${HIMMEL_CODEX_DISPATCH:-}" = 1 ]; then
    case "${CODEX_BIN:-}" in
        */*)
            if [ "$CODEX_BIN" -ef "${BASH_SOURCE[0]}" ]; then
                echo "codex shim: refusing a dispatched run whose CODEX_BIN '$CODEX_BIN' is the shim itself - the dispatcher checked the shim, not the codex it would run. Unset CODEX_BIN or point it at the real codex." >&2
                exit 2
            fi ;;
    esac
fi

_real=""
_old_ifs="$IFS"
IFS=:
for _d in $PATH; do
    case "$_d" in /*) ;; *) continue ;; esac
    _p="$(cd "$_d" 2>/dev/null && pwd -P)" || continue
    [ "$_p" != "$_self_dir" ] || continue
    [ -f "$_p/codex" ] && [ -x "$_p/codex" ] || continue
    if [ -L "$_p/codex" ]; then
        _link="$(readlink "$_p/codex")" || continue
        [ "${_link##*/}" != "codex-exec-shim.sh" ] || continue
    fi
    _real="$_p/codex"
    break
done
IFS="$_old_ifs"

if [ -z "$_real" ]; then
    echo "codex shim: no codex on PATH beyond the shim" >&2
    exit 127
fi
unset HIMMEL_CODEX_DISPATCH
exec "$_real" "$@"
