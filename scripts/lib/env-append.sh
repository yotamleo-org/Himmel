#!/usr/bin/env bash
# env-append.sh — newline-safe append of one line to a .env file.

env_append_line() {
    local file="$1" line="$2"
    if [ -s "$file" ] && [ -n "$(tail -c1 "$file")" ]; then
        printf '\n' >> "$file"
    fi
    printf '%s\n' "$line" >> "$file"
}
