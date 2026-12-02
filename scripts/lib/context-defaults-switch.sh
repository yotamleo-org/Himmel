#!/usr/bin/env bash
# Source this file to check the shared context-defaults opt-out.
context_defaults_off() (
    local root="${HIMMEL_CONTEXT_DEFAULTS_ROOT:-}" lib
    if [ -z "$root" ]; then
        lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
        . "$lib/load-dotenv.sh"
        load_dotenv HANDOVER_DIR
        . "$lib/handover-path.sh"
        root="$(handover_root 2>/dev/null)" || return 0
    fi
    [ -n "$root" ] && [ -d "$root" ] &&
        [ ! -e "$root/.context-defaults-off" ] && [ ! -L "$root/.context-defaults-off" ] && return 1
    return 0
)
