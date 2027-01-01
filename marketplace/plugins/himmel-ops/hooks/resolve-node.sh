#!/usr/bin/env bash
# resolve-node.sh — locate an absolute `node` binary at RUNTIME, cross-platform.
#
# WHY: GUI-launched Claude Code starts hooks in a shell with a minimal PATH
# that often lacks node — so a SessionStart hook wired as a bare `node …` (or
# a setup-time absolute path moved by an nvm/homebrew upgrade) fails every
# session. Resolving at runtime, every call,
# survives node upgrades and a PATH-less launch. See `run-node.sh` (the wrapper
# hook commands route through) and `scripts/himmel-doctor.sh`.
#
# Source this file, then call `resolve_node`:
#   node="$(resolve_node)" || { echo "no node"; exit 1; }
# Prints the absolute path on stdout + returns 0 on success; returns 1 + empty
# stdout if no node is found. bash 3.2-safe (no mapfile / associative arrays).
# No `local`: run-node.sh sources this under whatever `sh` the hook shell has and
# ksh93 rejects it, so function-scope variables carry a `_rn_`
# prefix instead — they leak into a same-shell caller, but cannot collide.
#
# Test seams (used only by scripts/lib/test-resolve-node.sh):
#   RESOLVE_NODE_PROBE_DIRS  colon-separated dir list that REPLACES the built-in
#                            absolute-location candidates checked AFTER PATH
#                            (step 2). Set to "" to disable these fallbacks.
#   RESOLVE_NODE_NVM_ROOT    override the nvm versions root (default ~/.nvm/versions/node).

_rn_outside() {
    case "$1" in /*) ;; *) return 1 ;; esac
    _rn_root="${CLAUDE_PROJECT_DIR:-}"
    _rn_root="${_rn_root%/}"
    [ -n "$_rn_root" ] || return 0
    case "${HOME:-}/" in "$_rn_root"/*) return 0 ;; esac
    case "$1/" in "$_rn_root"/*) return 1 ;; esac
    return 0
}

resolve_node() {
    _rn_found="$(command -v node 2>/dev/null)" || _rn_found=''
    if [ -n "$_rn_found" ]; then
        if _rn_outside "${_rn_found%/*}"; then printf '%s\n' "$_rn_found"; return 0; fi
        _rn_save_ifs="$IFS"
        IFS=:
        for _rn_d in $PATH; do
            if _rn_outside "$_rn_d" && [ -f "$_rn_d/node" ] && [ -x "$_rn_d/node" ]; then
                printf '%s\n' "$_rn_d/node"; IFS="$_rn_save_ifs"; return 0
            fi
        done
        IFS="$_rn_save_ifs"
    fi

    if [ "${RESOLVE_NODE_PROBE_DIRS+set}" = set ]; then
        _rn_dirs="$RESOLVE_NODE_PROBE_DIRS"
    else
        _rn_dirs="/opt/homebrew/bin:/usr/local/bin:/usr/bin:${HOME:-}/.local/bin"
    fi
    _rn_save_ifs="$IFS"
    IFS=:
    for _rn_d in $_rn_dirs; do
        [ -n "$_rn_d" ] || continue
        if [ -x "$_rn_d/node" ]; then printf '%s\n' "$_rn_d/node"; IFS="$_rn_save_ifs"; return 0; fi
    done
    IFS="$_rn_save_ifs"

    _rn_nvm_root="${RESOLVE_NODE_NVM_ROOT:-${HOME:-}/.nvm/versions/node}"
    if [ -d "$_rn_nvm_root" ]; then
        _rn_newest="$(printf '%s\n' "$_rn_nvm_root"/*/bin/node | sort -V | tail -1)"
        if [ -n "$_rn_newest" ] && [ -x "$_rn_newest" ]; then printf '%s\n' "$_rn_newest"; return 0; fi
    fi

    _rn_fnm_root="${FNM_DIR:-${HOME:-}/.local/share/fnm}"
    if [ -d "$_rn_fnm_root/node-versions" ]; then
        _rn_fnm_newest="$(printf '%s\n' "$_rn_fnm_root"/node-versions/*/installation/bin/node | sort -V | tail -1)"
        if [ -n "$_rn_fnm_newest" ] && [ -x "$_rn_fnm_newest" ]; then printf '%s\n' "$_rn_fnm_newest"; return 0; fi
    fi

    for _rn_manager in volta asdf mise; do
        case "$_rn_manager" in
            volta) _rn_root="${VOLTA_HOME:-${HOME:-}/.volta}/tools/image/node" ;;
            asdf) _rn_root="${ASDF_DATA_DIR:-${HOME:-}/.asdf}/installs/nodejs" ;;
            mise) _rn_root="${MISE_DATA_DIR:-${HOME:-}/.local/share/mise}/installs/node" ;;
        esac
        [ -d "$_rn_root" ] || continue
        _rn_newest="$(printf '%s\n' "$_rn_root"/[0-9]*/bin/node | sort -V | tail -1)"
        { [ -f "$_rn_newest" ] && [ -x "$_rn_newest" ]; } || _rn_newest="$(printf '%s\n' "$_rn_root"/*/bin/node | sort -V | tail -1)"
        if [ -n "$_rn_newest" ] && [ -x "$_rn_newest" ]; then printf '%s\n' "$_rn_newest"; return 0; fi
    done

    [ -n "$_rn_found" ] || return 1
    printf '%s\n' "$_rn_found"
}
