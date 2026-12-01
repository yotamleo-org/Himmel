#!/usr/bin/env bash
# scripts/t3/harness-setup.sh - sourced helper: whether a T3 harness is set up on this host.
# Usage (after sourcing): harness_setup <harness-id> [<expanded-home>]
#   antigravity: true when T3's Antigravity provider folder, ~/.gemini, or agy on PATH exists.
#   other harnesses: true when their home folder exists.
# Platform: POSIX bash 3.2+; changes no shell options.

harness_setup() {
    local id="${1:-}" home_dir="${2:-}" t3_home="${T3CODE_HOME:-${HOME:-}/.t3}"
    case "$id" in
        antigravity)
            [ -d "$t3_home/userdata/providers/antigravity" ] \
                || [ -L "$t3_home/userdata/providers/antigravity" ] \
                || [ -d "${HOME:-}/.gemini" ] \
                || [ -L "${HOME:-}/.gemini" ] \
                || command -v agy >/dev/null 2>&1
            ;;
        *)
            if [ -z "$home_dir" ]; then
                case "$id" in
                    claude) home_dir="${HOME:-}/.claude" ;;
                    codex) home_dir="${HOME:-}/.codex" ;;
                    grok-build) home_dir="${HOME:-}/.cursor" ;;
                    grok) home_dir="${HOME:-}/.grok" ;;
                    *) return 1 ;;
                esac
            fi
            [ -d "$home_dir" ] || [ -L "$home_dir" ] || [ -e "$home_dir" ]
            ;;
    esac
}
