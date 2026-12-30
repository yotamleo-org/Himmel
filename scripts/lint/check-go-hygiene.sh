#!/usr/bin/env bash
# check-go-hygiene.sh <file.go|dir>... | --staged | --range <base> [--tip <ref>] — refuse a Go comment that is not a doc comment, directive, nolint with a reason or rationale header.
# Exit: 0 clean · 1 findings (file:line: reason) · 2 cannot evaluate (usage, git failure, missing path, invalid Go, no toolchain).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
usage() { echo "usage: check-go-hygiene.sh <file.go|dir>... | --staged | --range <base> [--tip <ref>]" >&2; exit 2; }
die() { echo "check-go-hygiene: $1, cannot evaluate" >&2; exit 2; }

mode=paths base="" tip=""
case "${1-}" in
    "") usage ;;
    --staged) [ "$#" -eq 1 ] || usage; mode=staged ;;
    --range)
        mode=range
        case "$#" in
            2) base="$2" tip=HEAD ;;
            4) [ "$3" = --tip ] || usage; base="$2" tip="$4" ;;
            *) usage ;;
        esac ;;
esac

W=""
trap '[ -z "$W" ] || rm -rf "$W"' EXIT
scratch() {
    . "$SELF_DIR/../lib/prim.sh" || die "cannot load scripts/lib/prim.sh"
    W="$(tmpdir)" || die "no scratch directory"
}
build() {
    command -v go >/dev/null 2>&1 || die "no go toolchain"
    (cd "$SELF_DIR/gohygiene" && GOWORK=off go build -buildvcs=false -o "$W/gohygiene" .) || die "build failed"
}

if [ "$mode" = paths ]; then
    command -v go >/dev/null 2>&1 || die "no go toolchain"
    scratch
    build
    "$W/gohygiene" "$@"
    exit "$?"
fi

judged() {
    case "/$1" in
        */vendor/*|*/testdata/*|*/node_modules/*) return 1 ;;
        *.go) return 0 ;;
    esac
    return 1
}

source_in() {
    local st old new
    while IFS= read -r -d '' st && IFS= read -r -d '' old; do
        new="$old"
        case "$st" in R*|C*) IFS= read -r -d '' new || die "truncated git status" ;; esac
        if [ "$new" = "$2" ]; then STATUS="$st" SRC="$old"; return 0; fi
    done < "$1"  # read-sink-ok: the status list this gate wrote under its own scratch directory
    return 1
}

top="$(git rev-parse --show-toplevel)" || die "not in a git work tree"
cd "$top" || die "cannot enter $top"
scratch

parents=()
if [ "$mode" = staged ]; then
    if ! head="$(git rev-parse -q --verify 'HEAD^{commit}')"; then
        ref="$(git symbolic-ref -q HEAD)" || die "cannot read HEAD"
        if [ -e "$(git rev-parse --git-path "$ref")" ] || git show-ref -q --verify "$ref"; then die "cannot read HEAD"; fi
        head="$(git hash-object -t tree --stdin </dev/null)" || die "cannot name the empty tree"
    fi
    parents=("$head")
    merge_file="$(git rev-parse --git-path MERGE_HEAD)" || die "cannot locate MERGE_HEAD"
    if [ -f "$merge_file" ]; then
        while IFS= read -r p || [ -n "$p" ]; do parents+=("$p"); done < "$merge_file"  # read-sink-ok: git's own MERGE_HEAD
    fi
else
    base="$(git rev-parse -q --verify "$base^{commit}")" || die "cannot read the base"
    tip="$(git rev-parse -q --verify "$tip^{commit}")" || die "cannot read the tip"
    parents=("$base")
fi

i=0
for parent in "${parents[@]}"; do
    if [ "$mode" = staged ]; then
        git diff --cached --name-status -z --find-renames -l0 --diff-filter=ACMRT "$parent" -- > "$W/status.$i" || die "git diff failed"
    else
        git diff --name-status -z --find-renames -l0 --diff-filter=ACMRT "$parent" "$tip" -- > "$W/status.$i" || die "git diff failed"
    fi
    i=$((i + 1))
done

touched=()
while IFS= read -r -d '' st && IFS= read -r -d '' path; do
    case "$st" in R*|C*) IFS= read -r -d '' path || die "truncated git status" ;; esac
    if judged "$path"; then touched+=("$path"); fi
done < "$W/status.0"

: > "$W/manifest"
n=0 count=0
for path in ${touched[@]+"${touched[@]}"}; do
    bases=() i=0 changed=1
    for parent in "${parents[@]}"; do
        if ! source_in "$W/status.$i" "$path"; then changed=0; break; fi
        i=$((i + 1))
        case "$STATUS" in A*) continue ;; esac
        judged "$SRC" || continue
        n=$((n + 1))
        git cat-file blob "$parent:$SRC" > "$W/blob.$n" || die "cannot read $SRC at the base"
        bases+=("$W/blob.$n")
    done
    [ "$changed" -eq 1 ] || continue
    n=$((n + 1))
    git cat-file blob "$tip:$path" > "$W/blob.$n" || die "cannot read $path"
    printf '%s\0' "$path" "$W/blob.$n" ${bases[@]+"${bases[@]}"} "" >> "$W/manifest" || die "cannot write the manifest"
    count=$((count + 1))
done

if [ "$count" -eq 0 ]; then
    echo "check-go-hygiene: no Go file changed"
    exit 0
fi
build
"$W/gohygiene" -diff "$W/manifest"
exit "$?"
