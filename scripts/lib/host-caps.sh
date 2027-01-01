#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+ (macOS, Linux).
# Sourced by shell-test fixtures: capability probes for what a
# fixture is about to ASSERT, so a host that cannot express the case SKIPs it

host_mode_of() {
    [ -n "${1-}" ] || return 1
    stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null
}

_host_caps_scratch() {
    # prim-ok: sourced by suites that stub PATH (chmod, ln) to model a lesser host, so it must not source a lib; the host-caps. prefix names the leak
    mktemp -d "${TMPDIR:-/tmp}/host-caps.XXXXXX" 2>/dev/null
}

host_modes_stick() {
    local d m rc=0
    d=$(_host_caps_scratch) || return 1
    : > "$d/f" || { rm -rf "$d"; return 1; }
    for m in 600 400 700; do
        chmod "$m" "$d/f" 2>/dev/null || :
        [ "$(host_mode_of "$d/f")" = "$m" ] || { rc=1; break; }
    done
    chmod 700 "$d/f" 2>/dev/null || :
    # shellcheck disable=SC2174 # "$d/dir" is the deepest (only) component
    mkdir -m 700 -p "$d/dir" 2>/dev/null && mkdir -m 700 -p "$d/dir" 2>/dev/null \
        && [ "$(host_mode_of "$d/dir")" = 700 ] || rc=1
    rm -rf "$d"
    return $rc
}

host_can_deny_read() {
    local d rc=0
    d=$(_host_caps_scratch) || return 1
    printf 'x' > "$d/f" || { rm -rf "$d"; return 1; }
    chmod 000 "$d/f" 2>/dev/null || :
    if [ -r "$d/f" ] || cat "$d/f" >/dev/null 2>&1; then rc=1; fi
    chmod 600 "$d/f" 2>/dev/null || :
    rm -rf "$d"
    return $rc
}

host_can_deny_write() {
    local d rc=0
    d=$(_host_caps_scratch) || return 1
    mkdir "$d/ro" || { rm -rf "$d"; return 1; }
    chmod 555 "$d/ro" 2>/dev/null || :
    if [ -w "$d/ro" ] || { : > "$d/ro/f"; } 2>/dev/null; then rc=1; fi
    chmod 700 "$d/ro" 2>/dev/null || :
    rm -rf "$d"
    return $rc
}

host_symlinks_real() {
    local d rc=0
    d=$(_host_caps_scratch) || return 1
    : > "$d/target" || { rm -rf "$d"; return 1; }
    ln -s "$d/target" "$d/link" 2>/dev/null || rc=1
    [ "$rc" -eq 0 ] && [ -L "$d/link" ] || rc=1
    rm -rf "$d"
    return $rc
}

host_newline_paths() {
    local d rc=0
    d=$(_host_caps_scratch) || return 1
    mkdir "$d"/$'a\nb' 2>/dev/null && [ -d "$d"/$'a\nb' ] || rc=1
    rm -rf "$d"
    return $rc
}

host_isolated_bash_boots() {
    local d b rc=0
    d=$(_host_caps_scratch) || return 1
    b=$(command -v bash) || { rm -rf "$d"; return 1; }
    ln -s "$b" "$d/bash" 2>/dev/null || cp "$b" "$d/bash" 2>/dev/null || rc=1
    [ "$rc" -eq 0 ] && { env PATH="$d" "$d/bash" -c ':' >/dev/null 2>&1 || rc=1; }
    rm -rf "$d"
    return $rc
}

host_skip() {
    printf 'SKIP %s\n' "$*"
}
