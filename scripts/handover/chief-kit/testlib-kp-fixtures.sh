#!/usr/bin/env bash
# scripts/handover/chief-kit/testlib-kp-fixtures.sh - sourced by suites: copy a fixture tree while
# filling the @@KP@@ (project key) and @@kp@@ (lower-case) placeholders in file names and contents.
kp_materialize() {
    local src="$1" dst="$2" kp="$3" lo f out
    lo="$(printf '%s' "$kp" | tr '[:upper:]' '[:lower:]')"
    mkdir -p "$dst"
    while IFS= read -r f; do
        out="$(printf '%s' "$f" | sed -e "s/@@KP@@/$kp/g" -e "s/@@kp@@/$lo/g")"
        mkdir -p "$dst/$(dirname "$out")"
        sed -e "s/@@KP@@/$kp/g" -e "s/@@kp@@/$lo/g" "$src/$f" > "$dst/$out"
    done < <(cd "$src" && find . -type f | sed 's#^\./##' | LC_ALL=C sort)
}
