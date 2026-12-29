#!/usr/bin/env bash
# hook_resolve_m prints one resolved line per path. Discard partial output on failure.
# Paths may have missing tails. A system without readlink -m needs the component walk.

_hrp_walk() {
    local rest="$1" cur="/" comp cand tgt hops=0
    case "$rest" in
        /*) ;;
        *) rest="$PWD/$rest" ;;
    esac
    while :; do
        rest="${rest#"${rest%%[!/]*}"}"
        [ -n "$rest" ] || break
        comp="${rest%%/*}"
        case "$rest" in
            */*) rest="${rest#*/}" ;;
            *) rest="" ;;
        esac
        case "$comp" in
            .) continue ;;
            ..)
                cur="${cur%/*}"
                [ -n "$cur" ] || cur="/"
                continue
                ;;
        esac
        if [ "$cur" = "/" ]; then cand="/$comp"; else cand="$cur/$comp"; fi
        if [ -L "$cand" ]; then
            hops=$((hops + 1))
            [ "$hops" -le 40 ] || return 1
            tgt="$(readlink -- "$cand" 2>/dev/null)" || return 1 # swallow-ok: a failed readlink returns rc 1 and the caller denies
            [ -n "$tgt" ] || return 1
            case "$tgt" in
                /*) cur="/" ;;
            esac
            rest="$tgt/$rest"
        else
            cur="$cand"
        fi
    done
    printf '%s\n' "$cur"
}

_hrp_supports_m() {
    local root
    root="$(readlink -m -- / 2>/dev/null)" && [ "$root" = / ] # swallow-ok: a failed probe selects the component walk
}

if _hrp_supports_m; then
    hook_resolve_m() {
        [ "$#" -gt 0 ] || return 1
        readlink -m -- "$@"
    }
else
    hook_resolve_m() {
        local p
        [ "$#" -gt 0 ] || return 1
        for p in "$@"; do
            [ -n "$p" ] || return 1
        done
        for p in "$@"; do
            _hrp_walk "$p" || return 1
        done
    }
fi
unset -f _hrp_supports_m
