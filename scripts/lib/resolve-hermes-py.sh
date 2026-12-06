#!/usr/bin/env bash
# resolve-hermes-py.sh — locate the hermes venv python at RUNTIME, cross-platform.
#
# WHY: himmel persists NO absolute hermes python — consumers resolve it on every
# call so a moved/rebuilt venv (or a stale HERMES_PY left over from an old
# install) re-resolves instead of breaking. Same upgrade-moves-the-path class
# already fixed for `node` (resolve-node.sh) — The sharp edge this
# centralises: HERMES_PY must be honoured ONLY when it still points at an
# executable; a stale value (venv relocated/rebuilt) must NOT shadow a fresh
# probe of the venv. Two consumers got this wrong inline (scripts/himmel-update.sh
# update_hermes, scripts/hermes/invoke.sh) — they took HERMES_PY unconditionally.
#
# Source this file, then call `resolve_hermes_py [CHECKOUT_DIR]`:
#   py="$(resolve_hermes_py "$src")" || { echo "no hermes py"; exit 1; }
# CHECKOUT_DIR is the hermes-agent checkout that owns venv/ (optional). When
# omitted it is derived from HERMES_HOME, else $HOME/.hermes, tolerating
# HERMES_HOME pointing
# straight at the checkout (venv/ or .hermes/bin/ at the root). A
# PM-managed install (.hermes/bin/hermes, Python 3.14 dependency generations)
# resolves through the launcher's `--print-runtime-command`; the legacy venv is
# the fallback. Prints the absolute path on stdout + returns 0 on success; returns
# 1 + empty stdout when no executable interpreter is found. bash 3.2-safe.

resolve_hermes_py() {
    if [ -n "${HERMES_PY:-}" ] && [ -x "${HERMES_PY}" ]; then
        printf '%s\n' "$HERMES_PY"
        return 0
    fi

    local src
    src="$(_hermes_src_dir "${1:-}")"

    local launcher rt out
    if launcher="$(hermes_pm_launcher "$src")"; then
        if command -v timeout >/dev/null 2>&1; then
            out="$(timeout 5 "$launcher" --print-runtime-command 2>/dev/null)" || out=""
        else
            out="$("$launcher" --print-runtime-command 2>/dev/null)" || out=""
        fi
        rt="$(printf '%s\n' "$out" | sed -n -E '1s/^\["(([^"\\]|\\.)*)".*/\1/p' | sed 's/\\\\/\\/g')"
        if [ -n "$rt" ] && [ -x "$rt" ]; then printf '%s\n' "$rt"; return 0; fi
    fi

    if [ -x "$src/venv/bin/python" ]; then printf '%s\n' "$src/venv/bin/python"; return 0; fi
    return 1
}

hermes_pm_launcher() {
    local src
    src="$(_hermes_src_dir "${1:-}")"
    if [ -x "$src/.hermes/bin/hermes" ]; then printf '%s\n' "$src/.hermes/bin/hermes"; return 0; fi
    return 1
}

_hermes_src_dir() {
    local src="${1:-}"
    if [ -z "$src" ]; then
        local root="${HERMES_HOME:-}"
        [ -n "$root" ] || root="$HOME/.hermes"
        src="$root/hermes-agent"
        [ -d "$src/venv" ] || [ -x "$src/.hermes/bin/hermes" ] \
            || { { [ -d "$root/venv" ] || [ -x "$root/.hermes/bin/hermes" ]; } && src="$root"; }
    fi
    printf '%s\n' "$src"
}
