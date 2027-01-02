#!/usr/bin/env bash
# step.sh <folder> <queue-lock.sh> <verb> [args]: runs the real program and waits before each command that <folder>/stops names.
# A line of stops: name, function, start of the command. It writes at.<n> with the name and goes on when go.<n> is there.
set -T
_step_dir=$1 _step_lock=$2 _step_n=0 _step_funcs=' ' _step_list=()
shift 2
while IFS= read -r _step_line; do
    _step_list+=("$_step_line")
    _step_line=${_step_line#*$'\t'}
    _step_funcs+="${_step_line%%$'\t'*} "
done < "$_step_dir/stops"
# shellcheck source=../queue-lock.sh
. "$_step_lock"

_step_wait() {
    case "$_step_funcs" in *" ${FUNCNAME[1]:-} "*) ;; *) return 0 ;; esac
    local _step_line _step_rest
    for _step_line in "${_step_list[@]}"; do
        _step_rest=${_step_line#*$'\t'}
        [ "${_step_rest%%$'\t'*}" = "${FUNCNAME[1]}" ] && [[ "$1" == "${_step_rest#*$'\t'}"* ]] || continue
        _step_n=$((_step_n + 1))
        printf '%s' "${_step_line%%$'\t'*}" > "$_step_dir/at.tmp"
        mv "$_step_dir/at.tmp" "$_step_dir/at.$_step_n"
        while [ ! -e "$_step_dir/go.$_step_n" ]; do sleep 0.02; done
        return 0
    done
}
trap '_step_wait "$BASH_COMMAND"' DEBUG
_ql_main "$@"
