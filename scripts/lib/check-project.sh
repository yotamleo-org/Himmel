# shellcheck shell=bash
# Sourced: CHECK_PROJECT is the project's folder when this file lies in a copy under ~/.himmel/phase/copies, else empty.

_check_project_tool() {
    local d
    for d in /usr/bin /bin /usr/local/bin; do
        if [ -x "$d/$1" ]; then printf '%s' "$d/$1"; return 0; fi
    done
    return 1
}

_check_project_in_copy() {
    local f=$1 dir tool name home="" copies rest key hex='/[0123456789abcdef]{64}/'
    case "$f" in */*) ;; *) f=./$f ;; esac
    if [ -L "$f" ]; then
        tool=$(_check_project_tool readlink) || return 1
        f=$("$tool" -f "$f" 2>/dev/null) || return 1
    fi
    dir=$(CDPATH='' builtin cd -P -- "${f%/*}" 2>/dev/null && builtin pwd -P) || return 1
    f=$dir/${f##*/}
    [[ $f =~ $hex ]] || return 1
    tool=$(_check_project_tool id) || return 1
    name=$("$tool" -un 2>/dev/null) || return 1
    case "$name" in '' | -* | *[!A-Za-z0-9._-]*) return 1 ;; esac
    eval "home=~$name"
    copies=$(CDPATH='' builtin cd -P -- "$home/.himmel/phase/copies" 2>/dev/null && builtin pwd -P) || return 1
    case "$f" in "$copies"/*/*) ;; *) return 1 ;; esac
    rest=${f#"$copies"/}
    key=${rest%%/*}
    [ "${#key}" = 64 ] || return 1
    case "$key" in *[!0123456789abcdef]*) return 1 ;; esac
    _check_project_copy=$copies/$key
    return 0
}

_check_project_matches() {
    local git env copy_dir project_dir
    [ -f "$_check_project_copy/.git" ] && [ -e "$1/.git" ] || return 1
    [ ! "$1/.." -ef "${_check_project_copy%/*}" ] || return 1
    git=$(_check_project_tool git) && env=$(_check_project_tool env) || return 1
    copy_dir=$("$env" -i "$git" -C "$_check_project_copy" rev-parse --absolute-git-dir 2>/dev/null) || return 1
    project_dir=$("$env" -i "$git" -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 1
    [ "$copy_dir" -ef "$project_dir" ]
}

CHECK_PROJECT=""
if _check_project_in_copy "${BASH_SOURCE[0]}"; then
    CHECK_PROJECT=${HIMMEL_CHECK_PROJECT:-}
    if [ -z "$CHECK_PROJECT" ]; then
        echo "${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}: runs from a copy without HIMMEL_CHECK_PROJECT - refusing" >&2
        exit 2
    fi
    if ! _check_project_matches "$CHECK_PROJECT"; then
        echo "${BASH_SOURCE[1]:-${BASH_SOURCE[0]}}: HIMMEL_CHECK_PROJECT does not match the copy's Git directory - refusing" >&2
        exit 2
    fi
fi
