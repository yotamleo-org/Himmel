#!/usr/bin/env bash
# shellcheck shell=sh
# run-node.sh — runtime node launcher for hook commands. Resolves node every
# call (surviving PATH-less GUI launches + node upgrades), starts it and waits.
#
#   command -p sh run-node.sh <script.js> [args...]  # how every hook is wired
#   sh run-node.sh <script.js> [args...]             # equivalent, PATH permitting
#   bash run-node.sh <script.js> [args...]           # direct execution also works
#
# `command -p` (POSIX: search the standard utilities PATH) rather than a bare
# `sh`, because a hook shell may carry a pinned minimal PATH on which `sh` does
# not resolve — that killed the whole chain at rc=127 where the old `.` form,
# needing no lookup, still worked.
#
# NOT `. run-node.sh <script.js> [args...]` (dot-source): POSIX leaves `.`
# with operands beyond the filename UNSPECIFIED, and dash — /bin/sh on
# Debian/Ubuntu — DROPS them, so a dot-wired hook silently ran a BARE node
# with an empty argv (reads empty stdin, exits 0) instead of the intended
# script — every guardrail wired that way was silently off. See
# the empty-"$@" guard just below `set -u`.
#
# Hook commands route through this instead of a
# bare `node` or a setup-time-frozen absolute path (see resolve-node.sh WHY).
#
# POSIX sh ONLY — the `shell=sh` directive above is load-bearing, not cosmetic.
# Claude Code runs hook commands through /bin/sh, which is dash on Debian and
# Ubuntu, so the bash shebang never applies on the sourced path. In particular
# NO ${BASH_SOURCE[0]}: dash rejects the array subscript as "Bad substitution",
# which left the script dir empty, made the `.` below fail, and exited 2 — a
# PreToolUse DENY on EVERY tool call, on every Debian/Ubuntu box.
set -u
trap '' PIPE

if [ "$#" -eq 0 ]; then
    # shellcheck disable=SC2016  # backticks in the message are literal, not expansion
    printf '%s\n' 'run-node.sh: refusing — no script argument. A `. run-node.sh <args>` wiring drops its operands under dash (POSIX-unspecified); wire hooks with `command -p sh run-node.sh <args>`.' >&2
    exit 2
fi

_pid=''
_again=0
trap '_again=1; [ -z "$_pid" ] || kill -TERM "$_pid" 2>/dev/null' TERM INT HUP QUIT ABRT ALRM USR1 USR2 XCPU VTALRM

_args="$*"
_runner=0
case "$1" in *run-hook-with-bash.js) _runner=1 ;; esac
_lifecycle=0
_n=0
for _a in "$@"; do
    _n=$((_n + 1))
    [ "$_n" -gt 1 ] || continue
    case "$_a" in
        --lifecycle) _lifecycle=1 ;;
        --*) ;;
        *) break ;;
    esac
done

_have=0
_input=''
_read_input() {
    _have=1
    if [ -t 0 ]; then return 0; fi
    _lc_set="${LC_ALL+set}"
    _lc="${LC_ALL-}"
    { LC_ALL=C; } 2>/dev/null
    { _input="$(command -p cat && echo x)"; } 2>/dev/null
    _read_rc=1
    case "$_input" in
        *x) _input="${_input%x}"; _read_rc=0 ;;
        *) _input='' ;;
    esac
    if [ "$_lc_set" = set ]; then { LC_ALL="$_lc"; } 2>/dev/null; else unset LC_ALL; fi
    return "$_read_rc"
}

_end() {
    trap '' TERM INT HUP QUIT ABRT ALRM USR1 USR2 XCPU VTALRM
    [ "$_have" = 1 ] || _read_input || :
    _why="$1"
    _detail="${2-}"
    { LC_ALL=C; } 2>/dev/null
    set -f
    IFS=" $(printf '\t\r')
"
    # shellcheck disable=SC2086  # the split is what takes the white space out
    set -- $_input
    IFS=''
    _flat="$*"
    unset IFS
    _code=2
    case "$_flat" in
        *'"hook_event_name":"PreToolUse"'* | *'"hook_event_name":"preToolUse"'*) ;;
        *'"hook_event_name":"'[!'"']*) _code=1 ;;
        *) if [ "$_lifecycle" = 1 ]; then _code=1; fi ;;
    esac
    if [ "$_code" = 2 ]; then
        _not_run='this call was not run'
        _no_checks="the checks could not run and $_not_run"
    else
        _not_run='this hook did not run'
        _no_checks="$_not_run"
    fi
    case "$_why" in
        node) _msg="himmel: Node was not found, so $_no_checks. If Node is being updated right now, wait a minute and try again. Otherwise a person installs or repairs Node in a terminal." ;;
        file) _msg="himmel: A file of himmel is missing or can't be read ($_detail), so $_no_checks. A person restores that file in a terminal; Node is not the cause." ;;
        *) _msg="himmel: The checks ended without an answer (code $_detail), so $_not_run. Wait a minute and try once more, then tell the chief. A person sees with \`node --version\` in a terminal whether Node starts." ;;
    esac
    _log_dir="${CLAUDE_DIR:-${HOME:-.}/.claude}"
    command -p mkdir -p "$_log_dir" 2>/dev/null || true
    printf '%s %s [%s]\n' "$(command -p date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || echo '?')" "$_msg" "$_args" \
        2>/dev/null >> "$_log_dir/himmel-node.log" || true
    printf '%s\n' "$_msg" >&2
    exit "$_code"
}

_script_dir=''
_want=''
case "$0" in
    */run-node.sh|run-node.sh)
        case "$0" in
            */*) _cand="${0%/*}" ;;
            *)   _cand="." ;;
        esac
        _want="$_cand/resolve-node.sh"
        if [ -r "$_want" ]; then _script_dir="$_cand"; fi
        ;;
esac
if [ -z "$_script_dir" ]; then
    if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then
        _want="${_want:-${CLAUDE_PLUGIN_ROOT}/hooks/resolve-node.sh}"
        if [ -r "${CLAUDE_PLUGIN_ROOT}/hooks/resolve-node.sh" ]; then _script_dir="${CLAUDE_PLUGIN_ROOT}/hooks"; fi
    else
        _want="${_want:-${CLAUDE_PROJECT_DIR:-}/scripts/lib/resolve-node.sh}"
        if [ -r "${CLAUDE_PROJECT_DIR:-}/scripts/lib/resolve-node.sh" ]; then _script_dir="${CLAUDE_PROJECT_DIR:-}/scripts/lib"; fi
    fi
fi
[ -n "$_script_dir" ] || _end file "$_want"

# shellcheck source=/dev/null
. "$_script_dir/resolve-node.sh"
_node="$(resolve_node)" || _node=''
[ "$_again" = 0 ] || _end code 143
[ -n "$_node" ] || _end node
if [ "$_runner" = 1 ] && [ ! -r "$1" ]; then _end file "$1"; fi

_node_dir="${_node%/*}"
_extra_dirs="${RUN_NODE_EXTRA_PATH_DIRS-/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${HOME:-}/.local/bin:${HOME:-}/.bun/bin}"
_old_ifs="$IFS"
IFS=:
set -f
for _d in "$_node_dir" $_extra_dirs; do
    [ -n "$_d" ] || continue
    case ":$PATH:" in
        *":$_d:"*) ;;
        *) PATH="${PATH:+$PATH:}$_d" ;;
    esac
done
set +f
IFS="$_old_ifs"
export PATH

_feed=0
if [ "$_runner" = 1 ] && [ ! -t 0 ]; then
    _read_input || _end code 126
    _feed=1
fi
[ "$_again" = 0 ] || _end code 143

exec 3<&0
if [ "$_feed" = 1 ]; then
    printf '%s' "$_input" 2>/dev/null | RUN_NODE_VERDICT=1 "$_node" "$@" 3<&- &
elif [ "$_runner" = 1 ]; then
    RUN_NODE_VERDICT=1 "$_node" "$@" <&3 3<&- &
else
    "$_node" "$@" <&3 3<&- &
fi
        _pid=$!
[ "$_again" = 0 ] || kill -TERM "$_pid" 2>/dev/null
_again=1
while [ "$_again" = 1 ]; do
    _again=0
    _rc=0
    wait "$_pid" 2>/dev/null || _rc=$?
done

if [ "$_runner" = 1 ]; then
    case "${RUN_NODE_ASKED_BY-}" in
        "$$"|"$PPID") case "$_rc" in 90|91|92) exit "$_rc" ;; esac ;;
    esac
    case "$_rc" in 90) exit 0 ;; 91) exit 1 ;; 92) exit 2 ;; esac
    _end code "$_rc"
fi
if [ "$_rc" = 126 ] || [ "$_rc" = 127 ] || [ "$_rc" -gt 128 ]; then _end code "$_rc"; fi
exit "$_rc"
