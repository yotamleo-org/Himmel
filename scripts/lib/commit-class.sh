#!/usr/bin/env bash
# scripts/lib/commit-class.sh — conventional-commit subject classifier.
# Factored from scripts/gen-changelog.sh so the changelog generator and the
# doc-freshness detector classify commit subjects identically.
# cc_classify <subject> → echoes one of: feat | fix | changed | other
cc_classify() {
    case "$1" in
        feat:*|feat\(*) printf 'feat' ;;
        fix:*|fix\(*)   printf 'fix' ;;
        chore:*|chore\(*|refactor:*|refactor\(*|docs:*|docs\(*|test:*|test\(*)
                        printf 'changed' ;;
        *)              printf 'other' ;;
    esac
}

# shellcheck disable=SC2034  # read by the scripts that source this file
CC_KEY_RE='(HIMMEL|LUNA|SALUS)-[0-9]+(/[0-9]+)*'
CC_KEY_RE_SED='([Hh][Ii][Mm][Mm][Ee][Ll]|[Ll][Uu][Nn][Aa]|[Ss][Aa][Ll][Uu][Ss])-[0-9]+(/[0-9]+)*'

cc_strip_keys() {
    local k="$CC_KEY_RE_SED"
    sed -E \
        -e "s~ *\\[ *$k( *[,;] *$k)* *\\]~~g" \
        -e "s~ *\\( *$k( *[,;] *$k)* *\\)~~g" \
        -e "s~ *$k~~g" \
        -e 's/( *\(#[0-9]+\))+ *$//' \
        -e 's/([^ ]) {2,}/\1 /g' \
        -e 's/ +$//'
}
