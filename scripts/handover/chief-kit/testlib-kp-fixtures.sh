#!/usr/bin/env bash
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
