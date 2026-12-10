#!/usr/bin/env bash

# shellcheck source=canon-path.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/canon-path.sh"

frg_check() {
    local root="${1-}" target="${2-}" rroot rt common home
    case "$target" in
        '') echo "fixture-root-guard: empty target" >&2; return 1 ;;
        *$'\n'*) echo "fixture-root-guard: target is not one line" >&2; return 1 ;;
        /*) ;;
        *) echo "fixture-root-guard: target is not absolute: $target" >&2; return 1 ;;
    esac
    rroot=$(canon_path "$root" 2>/dev/null) || { echo "fixture-root-guard: root unresolvable: $root" >&2; return 1; }
    rt=$(canon_path "$target" 2>/dev/null) || { echo "fixture-root-guard: target does not exist: $target" >&2; return 1; }
    case "$rt" in
        "$rroot"/*) ;;
        *) echo "fixture-root-guard: target $rt is outside $rroot" >&2; return 1 ;;
    esac
    common=$(git -C "$rt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
        echo "fixture-root-guard: no git repo at $rt" >&2; return 1; }
    case "$common" in *$'\n'*|'') echo "fixture-root-guard: common dir is not one line" >&2; return 1 ;; esac
    common=$(canon_path "$common" 2>/dev/null) || { echo "fixture-root-guard: common dir unresolvable" >&2; return 1; }
    case "$common" in
        "$rroot"/*) ;;
        *) echo "fixture-root-guard: git common dir $common is outside $rroot" >&2; return 1 ;;
    esac
    if [ "${FRG_CHECK_HOME:-0}" = 1 ]; then
        home=$(canon_path "${HOME-}" 2>/dev/null) || { echo "fixture-root-guard: HOME unresolvable" >&2; return 1; }
        case "$home" in
            "$rroot"/*) ;;
            *) echo "fixture-root-guard: HOME $home is outside $rroot" >&2; return 1 ;;
        esac
    fi
    return 0
}

frg_check_new() {
    local root="${1-}" target="${2-}" rroot parent
    case "$target" in
        '') echo "fixture-root-guard: empty target" >&2; return 1 ;;
        *$'\n'*) echo "fixture-root-guard: target is not one line" >&2; return 1 ;;
        /*) ;;
        *) echo "fixture-root-guard: target is not absolute: $target" >&2; return 1 ;;
    esac
    case "$target/" in */../*|*/./*) echo "fixture-root-guard: target has a dot segment: $target" >&2; return 1 ;; esac
    rroot=$(canon_path "$root" 2>/dev/null) || { echo "fixture-root-guard: root unresolvable: $root" >&2; return 1; }
    parent=$(canon_path "$(dirname "$target")" 2>/dev/null) || { echo "fixture-root-guard: parent of $target does not exist" >&2; return 1; }
    case "$parent/" in
        "$rroot"/*) ;;
        *) echo "fixture-root-guard: target $target is outside $rroot" >&2; return 1 ;;
    esac
    if [ -e "$target" ] || [ -L "$target" ]; then echo "fixture-root-guard: $target already exists" >&2; return 1; fi
    return 0
}

frg_make_repo() {
    local root="${1-}" name="${2-}" repo
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
    case "$name" in ''|*/*|*$'\n'*) echo "fixture-root-guard: bad fixture name" >&2; return 1 ;; esac
    repo="$root/$name"
    frg_check_new "$root" "$repo" || return 1
    {
        git init -q --initial-branch=main "$repo" >/dev/null 2>&1 || {
            git init -q "$repo" >/dev/null && git -C "$repo" symbolic-ref HEAD refs/heads/main; }
    } || { echo "fixture-root-guard: git init failed for $repo" >&2; return 1; }
    if ! { git -C "$repo" config user.email t@test.com >/dev/null \
        && git -C "$repo" config user.name t >/dev/null \
        && git -C "$repo" config maintenance.auto false >/dev/null \
        && printf 'base\n' > "$repo/README" \
        && git -C "$repo" add README >/dev/null \
        && git -C "$repo" commit -q -m base >/dev/null; }; then
        echo "fixture-root-guard: fixture setup failed for $repo" >&2
        return 1
    fi
    git -C "$repo" branch -m main >/dev/null 2>&1 || true
    frg_check "$root" "$repo" || return 1
    printf '%s\n' "$repo"
}
