#!/usr/bin/env bash
# resolve-hermes-py.sh — locate the hermes venv python at RUNTIME, cross-platform.
#
# HERMES_PY is honoured only while it points at an executable; a stale value never blocks re-resolving the venv.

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
