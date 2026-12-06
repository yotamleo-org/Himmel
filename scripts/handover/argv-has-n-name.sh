# shellcheck shell=bash
# argv-has-n-name.sh — sourced, never executed. the exact-argv
# session-name check, factored out of headed-arm.sh so arm-resume's bus rebind
# helper uses the SAME decision rather than a looser copy of it.
#
# Reads two globals the caller sets: PROC (the /proc root, injectable) and NAME.

_argv_has_n_name() {
    local pid="$1" prev="" cur
    [ -r "$PROC/$pid/cmdline" ] || return 1
    while IFS= read -r -d '' cur; do
        [ "$prev" = "-n" ] && [ "$cur" = "$NAME" ] && return 0
        prev="$cur"
    done < "$PROC/$pid/cmdline"
    return 1
}
