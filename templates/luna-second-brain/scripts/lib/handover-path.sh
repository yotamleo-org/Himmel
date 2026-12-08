#!/usr/bin/env bash
# Resolver for the project's handover directory: source it, call `handover_root` (pure) or `handover_root_ensure` (creates the inline dir).
# Order: $HANDOVER_DIR (must be an existing dir, else rc=2, never a silent fallback), then <repo-root>/handovers (rc=2 if missing; use _ensure).
# Mode A = inline default, Mode B = external via HANDOVER_DIR; rc=0 prints an absolute path.

# handover_root — PURE resolver.
# Mode B: validates $HANDOVER_DIR exists, prints it.
# Mode A: prints <repo>/handovers ONLY if the dir already exists. Returns
# rc=2 + diagnostic if missing — caller must use handover_root_ensure to
# create. Pure reads (status/doctor) never mutate the filesystem.
handover_root() {
    if [ -n "${HANDOVER_DIR:-}" ]; then
        if [ -d "$HANDOVER_DIR" ]; then
            ( cd "$HANDOVER_DIR" && pwd )
            return 0
        fi
        echo "handover-path: HANDOVER_DIR is set but is not a directory" >&2
        return 2
    fi

    local repo_root
    if ! repo_root=$(git rev-parse --show-toplevel 2>/dev/null); then
        echo "handover-path: not inside a git repository and HANDOVER_DIR is unset" >&2
        return 2
    fi

    local inline="$repo_root/handovers"
    if [ ! -d "$inline" ]; then
        echo "handover-path: inline default '$inline' does not exist (call handover_root_ensure to create)" >&2
        return 2
    fi
    ( cd "$inline" && pwd )
}

handover_root_ensure() {
    if [ -z "${HANDOVER_DIR:-}" ]; then
        local repo_root
        if ! repo_root=$(git rev-parse --show-toplevel 2>/dev/null); then
            echo "handover-path: not inside a git repository and HANDOVER_DIR is unset" >&2
            return 2
        fi
        mkdir -p "$repo_root/handovers"
    fi
    handover_root
}

handover_mode() {
    if [ -n "${HANDOVER_DIR:-}" ]; then
        echo "B"
    else
        echo "A"
    fi
}
