# shellcheck shell=bash
# scripts/lib/dedupe-path.sh

dedupe_path() {
    local rest="${1-}" entry out="" any=0 is_dup s
    local -a seen=()

    while :; do
        entry="${rest%%:*}"
        is_dup=0
        if [ "${#seen[@]}" -gt 0 ]; then
            for s in "${seen[@]}"; do
                if [ "$s" = "$entry" ]; then
                    is_dup=1
                    break
                fi
            done
        fi
        if [ "$is_dup" -eq 0 ]; then
            seen+=("$entry")
            if [ "$any" -eq 1 ]; then
                out="$out:$entry"
            else
                out="$entry"
                any=1
            fi
        fi
        [ "$entry" = "$rest" ] && break
        rest="${rest#*:}"
    done

    printf '%s' "$out"
}
