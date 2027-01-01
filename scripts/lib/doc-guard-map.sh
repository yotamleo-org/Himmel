#!/usr/bin/env bash
# scripts/lib/doc-guard-map.sh — shared 4-col doc-guard map loader.
dgm_rows() {
    local map="$1" want_strength="$2" want_trigger="${3:-}"
    local strength trigger re doc
    while IFS=$'\t' read -r strength trigger re doc; do
        case "$strength" in ''|\#*) continue;; esac
        if [ -z "$re" ] || [ -z "$doc" ]; then continue; fi
        [ "$strength" = "$want_strength" ] || continue
        if [ -n "$want_trigger" ] && [ "$trigger" != "$want_trigger" ]; then
            continue
        fi
        printf '%s\t%s\n' "$re" "$doc"
    done < "$map"
}
