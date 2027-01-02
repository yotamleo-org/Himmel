# shellcheck shell=bash
# plugin-cache-drift.sh — the one place that decides whether an installed
# plugin cache differs from the checkout's plugin tree at the same version.
# Sourced by himmel-update.sh and himmel-doctor.sh. Bash 3.2 and BSD tools safe.

_pcd_walk() {
    local nl='
' odd
    local also="${3:-f}"
    ( cd "$1" && find . -type d \( -name node_modules -o -name __pycache__ -o -name .git -o -name .in_use \) -prune \
        -o \( -type f -o -type "$also" \) ! -name .orphaned_at -print ) > "$2.raw" 2>/dev/null || return 1
    odd="$( cd "$1" && find . -type d \( -name node_modules -o -name __pycache__ -o -name .git -o -name .in_use \) -prune \
        -o -name "*$nl*" -print 2>/dev/null )" || return 1
    [ -z "$odd" ] || return 1
    sed 's|^\./||' "$2.raw" > "$2.cut" || return 1
    sort -u "$2.cut" > "$2"
}

plugin_cache_drift() (
    export LC_ALL=C
    tree="$1" cache="$2"
    [ -d "$tree" ] && [ -d "$cache" ] || exit 1
    work="$(mktemp -d "${TMPDIR:-/tmp}/plugin-drift.XXXXXX")" || exit 1
    trap 'rm -rf "$work"' EXIT
    _pcd_walk "$tree" "$work/tree" l || exit 1
    _pcd_walk "$cache" "$work/cache" || exit 1
    in_git=0
    dir="$(cd "$tree" && pwd -P)" || exit 1
    while [ -n "$dir" ]; do
        if [ -e "$dir/.git" ] || [ -L "$dir/.git" ]; then in_git=1; break; fi
        dir="${dir%/*}"
    done
    if [ "$in_git" -eq 1 ]; then
        [ "$(git -C "$tree" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || exit 1
        git -C "$tree" -c core.quotePath=false ls-files --cached --others --exclude-standard -- . > "$work/ls" 2>/dev/null || exit 1
        ! grep -q '^"' "$work/ls" || exit 1
        sort -u "$work/ls" > "$work/ls.sorted" || exit 1
        comm -12 "$work/tree" "$work/ls.sorted" > "$work/shipped" || exit 1
    else
        cp "$work/tree" "$work/shipped" || exit 1
    fi
    here="$(cd "$tree" && { pwd -W 2>/dev/null || pwd -P; })" && there="$(cd "$cache" && { pwd -W 2>/dev/null || pwd -P; })" || exit 1
    while IFS= read -r f; do
        if [ -f "$cache/$f" ]; then printf '%s\n' "$here/$f"; printf '%s\n' "$there/$f" >&3; fi
    done < "$work/shipped" > "$work/tree.both" 3> "$work/cache.both" || exit 1
    git hash-object --no-filters --stdin-paths < "$work/tree.both" > "$work/tree.sum" 2>/dev/null || exit 1
    git hash-object --no-filters --stdin-paths < "$work/cache.both" > "$work/cache.sum" 2>/dev/null || exit 1
    : > "$work/out" || exit 1
    while IFS= read -r f; do
        if [ ! -f "$cache/$f" ]; then
            printf 'M %s\n' "$f" >> "$work/out" || exit 1
            continue
        fi
        IFS= read -r a <&3 && IFS= read -r b <&4 || exit 1
        if [ "$a" != "$b" ] || { [ -x "$tree/$f" ] && [ ! -x "$cache/$f" ]; }; then
            printf 'D %s\n' "$f" >> "$work/out" || exit 1
        fi
    done < "$work/shipped" 3< "$work/tree.sum" 4< "$work/cache.sum"
    comm -13 "$work/shipped" "$work/cache" > "$work/extra" || exit 1
    while IFS= read -r f; do
        if [ "$in_git" -eq 1 ]; then
            git -C "$tree" check-ignore -q -- "$f" 2>/dev/null
            case $? in
                0) continue ;;
                1) ;;
                *) exit 1 ;;
            esac
        fi
        printf 'X %s\n' "$f" >> "$work/out" || exit 1
    done < "$work/extra"
    cat "$work/out"
)
