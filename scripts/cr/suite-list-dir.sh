#!/usr/bin/env bash
# git-env-ok: sourced by pr-check-collect.sh and pr-check-finish.sh, which read the same repository with the caller's GIT_*
suite_list_dir() (
    unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
    export GIT_NO_REPLACE_OBJECTS=1
    anchor="$1" dir="$2" base="$3" head="$4"
    list_files=(
        ':(top)scripts/cr/impacted-suites.sh'
        ':(top)scripts/lib/review-default-base.sh'
    )
    mb=$(git merge-base "$base" "$head") || mb=""
    for f in "${list_files[@]}"; do
        f=${f#':(top)'}
        want=$(git rev-parse --verify -q "$base:$f") &&
            [ -f "$anchor/$f" ] &&
            got=$(git hash-object --no-filters -- "$anchor/$f") &&
            [ "$got" = "$want" ] || mb=""
    done
    [ -z "$mb" ] || ! git diff --quiet --no-ext-diff "$mb" "$head" -- "${list_files[@]}" || dir="$anchor"
    printf '%s/scripts/cr\n' "$dir"
)
