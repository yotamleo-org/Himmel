#!/usr/bin/env bash

tests_github_refusal() {
    local base=$1 mb=$2 tip=$3 dir rc=0
    dir=$(tmpdir) || { echo "no scratch directory"; return 1; }
    tests_github_match "$base" "$mb" "$tip" "$dir" || rc=$?
    rm -rf "$dir"
    return "$rc"
}

tests_github_match() {
    local base=$1 mb=$2 tip=$3 dir=$4 list rc
    git diff -z --name-only --no-renames "$mb" "$tip" > "$dir/changed" || { echo "the changed files cannot be listed"; return 1; }
    for list in ci-trust-paths.txt ci-trust-paths-core.txt core-paths.txt; do
        git show "$base:scripts/ci/$list" > "$dir/raw" || { echo "$list of main is unreadable"; return 1; }
        grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$dir/raw" > "$dir/ere" || { echo "$list of main is empty"; return 1; }
        rc=0
        grep --null-data -E -f "$dir/ere" "$dir/changed" > "$dir/hit" || rc=$?
        case "$rc" in
            0) echo "$(tr '\0' '\n' < "$dir/hit" | head -n 1) is on main's $list"; return 1 ;;
            1) ;;
            *) echo "a line of main's $list is rejected by grep"; return 1 ;;
        esac
    done
    if ! { git show "$base:scripts/qa/model-registry.json" > "$dir/raw" && jq -er '.models[].synced.blobs[].path' "$dir/raw" > "$dir/synced"; }; then
        echo "scripts/qa/model-registry.json of main is unreadable"
        return 1
    fi
    rc=0
    grep --null-data -F -x -f "$dir/synced" "$dir/changed" > "$dir/hit" || rc=$?
    case "$rc" in
        0) echo "$(tr '\0' '\n' < "$dir/hit" | head -n 1) is covered by the model replay of main's registry"; return 1 ;;
        1) return 0 ;;
        *) echo "the model registry's files cannot be matched"; return 1 ;;
    esac
}
