#!/usr/bin/env bash
# shellcheck disable=SC2034
codex_unsafe_bypass_flag() {
    local a prev=""
    CAF_UNSAFE_FLAG=""
    for a in "$@"; do
        case "$prev" in
            --sandbox|-s)
                if [ "$a" = danger-full-access ]; then CAF_UNSAFE_FLAG="$prev $a"; return 0; fi ;;
        esac
        case "$a" in
            --dangerously-bypass-approvals-and-sandbox|--yolo|\
            --sandbox=danger-full-access|-s=danger-full-access|-sdanger-full-access|\
            --dangerously-bypass-hook-trust|--ignore-rules|\
            -c*|--config|--config=*|-p*|--profile|--profile=*|\
            --enable|--enable=*|--disable|--disable=*|--add-dir|--add-dir=*)
                CAF_UNSAFE_FLAG="$a"; return 0 ;;
        esac
        prev="$a"
    done
    return 1
}
