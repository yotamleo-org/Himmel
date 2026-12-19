#!/usr/bin/env bash
# Shared guards for shell-test fixtures that create and enter temporary git repos.

fixture_mktemp_dir() {
    local dir
    # prim-ok: this guard is a defence against a broken or shadowed mktemp, so it keeps the direct call and checks the result itself; the himmel-fixture. prefix is a scripts/tmp-reap.sh FAMILIES entry that tmpdir's prim. prefix would leave unreaped
    dir=$(mktemp -d "${TMPDIR:-/tmp}/himmel-fixture.XXXXXX") || {
        echo "FAIL: fixture mktemp -d failed" >&2
        return 1
    }
    if [ -z "$dir" ] || [ ! -d "$dir" ]; then
        echo "FAIL: fixture mktemp -d returned no directory" >&2
        return 1
    fi
    if [ -n "$(ls -A "$dir" 2>/dev/null)" ]; then
        echo "FAIL: fixture temp directory is not empty" >&2
        return 1
    fi
    if (cd "$dir" && git rev-parse --git-dir >/dev/null 2>&1); then
        echo "FAIL: fixture temp directory is inside an existing git repository" >&2
        return 1
    fi
    (cd "$dir" && pwd -P)
}

fixture_nonprimary_tree() {
    local d url common name
    common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir) || return 1
    name=$(basename "$(dirname "$common")")
    mkdir -p "$2/scripts" "$2.git/$name" || return 1
    for d in lib cr guardrails lint handover; do
        cp -R "$1/scripts/$d" "$2/scripts/$d" || return 1
    done
    cp "$1/scripts/chokepoints.json" "$2/scripts/chokepoints.json" || return 1
    git -c init.defaultBranch=main init -q --separate-git-dir="$2.git/$name/gitdir" "$2" || return 1
    url=$(git -C "$1" config --get remote.origin.url) || return 0
    git -C "$2" remote add origin "$url"
}

fixture_enter_git_init_dir() {
    local dir="${1-}" existing_root
    if [ -z "$dir" ] || [ ! -d "$dir" ]; then
        echo "FAIL: fixture temp directory is empty or missing; refusing to run in cwd" >&2
        return 1
    fi
    cd "$dir" || {
        echo "FAIL: cannot enter fixture temp directory: $dir" >&2
        return 1
    }
    if [ -n "$(ls -A . 2>/dev/null)" ]; then
        echo "FAIL: fixture temp directory is not empty: $dir" >&2
        return 1
    fi
    if existing_root=$(git rev-parse --git-dir 2>/dev/null); then
        echo "FAIL: fixture temp directory is inside an existing git repository: $existing_root" >&2
        return 1
    fi
}
