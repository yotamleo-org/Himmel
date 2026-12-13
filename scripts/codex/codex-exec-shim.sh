#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# billed-exempt: PATH shim that filters codex flags and forwards to the real codex binary; callers carry the opt-in
set -u
set -f

_self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 127

_is_exec=0
for _a in "$@"; do
    case "$_a" in
        exec|e) _is_exec=1; break ;;
    esac
done

if [ "$_is_exec" = 1 ] && [ "${HIMMEL_CODEX_DISPATCH:-}" != 1 ]; then
    _src="${BASH_SOURCE[0]}"
    _hops=0
    while [ -L "$_src" ] && [ "$_hops" -lt 40 ]; do
        _hops=$((_hops + 1))
        _t="$(command -p readlink "$_src")" || break
        case "$_t" in
            /*) _src="$_t" ;;
            *) _src="$(dirname "$_src")/$_t" ;;
        esac
    done
    _lib_dir="$(cd "$(dirname "$_src")" && pwd -P)" || _lib_dir=""

    # shellcheck source=codex-arg-filter.sh
    if ! { [ -r "$_lib_dir/codex-arg-filter.sh" ] && . "$_lib_dir/codex-arg-filter.sh" && command -v codex_unsafe_bypass_flag >/dev/null; }; then
        echo "codex shim: cannot load codex-arg-filter.sh - refusing raw 'codex exec'" >&2
        exit 2
    fi
    if codex_unsafe_bypass_flag "$@"; then
        echo "codex shim: raw 'codex exec' with sandbox/trust-widening flag '$CAF_UNSAFE_FLAG' refused - run codex exec sandboxed without it (CODEX_EXEC_RAW_OK=1 does not waive this)." >&2
        exit 2
    fi

    _wg_chokepoint=1
    if [ -r "$_lib_dir/../lib/workflow-guards.sh" ]; then
        # shellcheck source=../lib/workflow-guards.sh
        . "$_lib_dir/../lib/workflow-guards.sh"
        if command -v workflow_guard_enabled >/dev/null 2>&1 && ! workflow_guard_enabled rogue_codex_exec; then
            _wg_chokepoint=0
        fi
    fi
    if [ "$_wg_chokepoint" = 1 ] && [ "${CODEX_EXEC_RAW_OK:-0}" != 1 ]; then
        echo "codex shim: raw 'codex exec' refused - dispatch through the chokepoint: bash scripts/codex/dispatch-codex-exec.sh --worktree <path> [--shared-branch <branch>] [args...] (ACL preflight, model/sandbox pins, job registry, watchdog timebox + flow-run-ledger rows). Bypass for a deliberate one-off: CODEX_EXEC_RAW_OK=1 in the launching shell." >&2
        exit 2
    fi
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
