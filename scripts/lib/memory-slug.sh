#!/usr/bin/env bash
# scripts/lib/memory-slug.sh — SOURCED. The ONE definition of where the
# per-project auto-memory lives, shared by scripts/memory/audit-memory-capture.sh
# and scripts/memory/memory-snapshot.sh.

memory_slug() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }

memory_resolve_memdir() {
    local gcd root
    gcd="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
    if [ -z "$gcd" ]; then
        gcd="$(git rev-parse --git-common-dir 2>/dev/null || true)"
        case "$gcd" in
            ""|/*|[A-Za-z]:/*|[A-Za-z]:\\*) : ;;
            *) gcd="$(cd "$gcd" 2>/dev/null && pwd -P)" ;;
        esac
    fi
    [ -n "$gcd" ] || {
        printf '%s\n' 'memory: not inside a git repo (git --git-common-dir returned nothing) — cannot derive MEMDIR; set MEMDIR explicitly or run from a repo' >&2
        return 1
    }
    root="$(dirname "$gcd")"
    printf '%s/projects/%s/memory\n' "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}" "$(memory_slug "$root")"
}
