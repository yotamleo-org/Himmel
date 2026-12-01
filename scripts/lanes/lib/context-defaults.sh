#!/usr/bin/env bash
# Shared reader for the context defaults switch. An unresolved root disables the defaults.
context_defaults_enabled() (
    local paths root
    paths="$(dirname "${BASH_SOURCE[0]}")/../../lib/handover-path.sh"
    # shellcheck source=scripts/lib/handover-path.sh
    [ -r "$paths" ] && . "$paths" || return 1
    root="$(handover_root 2>/dev/null)" || return 1
    [ -n "$root" ] && [ -d "$root" ] &&
        [ ! -e "$root/.context-defaults-off" ] && [ ! -L "$root/.context-defaults-off" ]
)

context_compact_dir_ok() (
    local dir="$1" host_caps mode
    [[ $dir == /* ]] && [ -d "$dir" ] && [ ! -L "$dir" ] && [ -O "$dir" ] || return 1
    host_caps="$(dirname "${BASH_SOURCE[0]}")/../../lib/host-caps.sh"
    # shellcheck source=scripts/lib/host-caps.sh
    [ -r "$host_caps" ] && . "$host_caps" || return 1
    mode="$(host_mode_of "$dir")" || return 1
    [ "$mode" = 700 ]
)
