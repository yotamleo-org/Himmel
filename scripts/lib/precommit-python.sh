#!/usr/bin/env bash
# Promise: every -E probe and stdin consumer of the resolved Python drops the empty/cwd sys.path entry (via builtin sys only) before any non-builtin import, so a planted yaml.py, json.py or datetime.py in cwd never runs.
# shellcheck disable=SC2034
PRECOMMIT_PY_CMD=()

_ppy_ok() {
    local py="$1"; shift
    [ -n "$py" ] && [ -x "$py" ] || return 1
    "$py" "$@" -c 'import sys; sys.path = [p for p in sys.path if p not in ("", ".")]; import yaml' >/dev/null 2>&1
}

_ppy_try() {
    if _ppy_ok "$@"; then PRECOMMIT_PY_CMD=("$@"); return 0; fi
    return 1
}

_ppy_from_hook() {
    local hook line py
    hook="${PRECOMMIT_PYTHON_HOOK_FILE:-$(git rev-parse --git-path hooks/pre-commit 2>/dev/null)}"
    [ -n "$hook" ] && [ -r "$hook" ] || return 1
    line="$(sed -n 's/^INSTALL_PYTHON=//p' "$hook" 2>/dev/null | head -n 1)"
    py="${line%\"}"; py="${py#\"}"; py="${py%\'}"; py="${py#\'}"
    _ppy_try "$py" -I
}

_ppy_from_shebang() {
    local pc sb rest w py noglob=0
    pc="$(command -v pre-commit 2>/dev/null)" || return 1
    [ -n "$pc" ] && [ -r "$pc" ] || return 1
    IFS= read -r sb < "$pc" 2>/dev/null || return 1
    case "$sb" in '#!'*) ;; *) return 1 ;; esac
    rest="${sb#\#!}"
    rest="${rest#"${rest%%[![:space:]]*}"}"
    rest="${rest%"${rest##*[![:space:]]}"}"
    case "${rest##*/}" in python*) [ -x "$rest" ] && { _ppy_try "$rest" -I; return; } ;; esac
    py=""
    case "$-" in *f*) noglob=1 ;; esac
    set -f
    # shellcheck disable=SC2086
    set -- $rest
    [ "$noglob" = 1 ] || set +f
    case "${1##*/}" in
        env) shift
            for w in "$@"; do
                case "$w" in -*|*=*) continue ;; esac
                py="$w"; break
            done ;;
        *) py="${1:-}" ;;
    esac
    case "${py##*/}" in python*) ;; *) return 1 ;; esac
    case "$py" in /*) ;; *) py="$(command -v "$py" 2>/dev/null)" || return 1 ;; esac
    _ppy_try "$py" -I
}

precommit_python_resolve() {
    local py
    PRECOMMIT_PY_CMD=()
    _ppy_from_hook && return 0
    _ppy_from_shebang && return 0
    for py in \
        "${UV_TOOL_DIR:-$HOME/.local/share/uv/tools}/pre-commit/bin/python" \
        "${PIPX_LOCAL_VENVS:-$HOME/.local/pipx/venvs}/pre-commit/bin/python" \
        "${PRECOMMIT_PYTHON_BREW_BIN-/opt/homebrew/bin/python3}"; do
        _ppy_try "$py" -I && return 0
    done
    py="$(command -v python3 2>/dev/null)" || py=""
    if [ -n "$py" ]; then
        _ppy_try "$py" -I && return 0
        _ppy_try "$py" -P -E && return 0
        _ppy_try "$py" -E && return 0
    fi
    echo "precommit-python: no Python with PyYAML found; run: pip install --user pyyaml  (or: uv tool install pre-commit)" >&2
    return 1
}
