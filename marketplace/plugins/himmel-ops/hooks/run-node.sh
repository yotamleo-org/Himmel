#!/usr/bin/env bash
# shellcheck shell=sh
# run-node.sh — runtime node launcher for hook commands. Resolves node every
# call (surviving PATH-less GUI launches + node upgrades) and execs it.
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

if [ "$#" -eq 0 ]; then
    # shellcheck disable=SC2016  # backticks in the message are literal, not expansion
    printf '%s\n' 'run-node.sh: refusing — no script argument. A `. run-node.sh <args>` wiring drops its operands under dash (POSIX-unspecified); wire hooks with `command -p sh run-node.sh <args>`.' >&2
    exit 2
fi

if [ "${2-} ${4-}" = '--chain --each' ]; then
    trap '' PIPE
    trap 'printf "%s\n" "run-node.sh: stopped before the guards ran; the call was not run. Try it once more, then tell the chief" >&2; exit 2' TERM INT HUP QUIT ABRT ALRM USR1 USR2 XCPU VTALRM
fi

_script_dir=''
case "$0" in
    */run-node.sh|run-node.sh)
        case "$0" in
            */*) _cand="${0%/*}" ;;
            *)   _cand="." ;;
        esac
        if [ -r "$_cand/resolve-node.sh" ]; then _script_dir="$_cand"; fi
        ;;
esac
if [ -z "$_script_dir" ]; then
    if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then
        if [ -r "${CLAUDE_PLUGIN_ROOT}/hooks/resolve-node.sh" ]; then
            _script_dir="${CLAUDE_PLUGIN_ROOT}/hooks"
        fi
    elif [ -r "${CLAUDE_PROJECT_DIR:-}/scripts/lib/resolve-node.sh" ]; then
        _script_dir="${CLAUDE_PROJECT_DIR}/scripts/lib"
    fi
fi

_node=''
if [ -n "$_script_dir" ]; then
    # shellcheck source=/dev/null
    . "$_script_dir/resolve-node.sh"
    _node="$(resolve_node)" || _node=''
fi
if [ -n "$_node" ]; then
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
    if [ "${2-} ${4-}" = '--chain --each' ]; then
        exec 3<&0
        _pid=''
        _again=0
        trap '_again=1; [ -z "$_pid" ] || kill -TERM "$_pid" 2>/dev/null' TERM INT HUP QUIT ABRT ALRM USR1 USR2 XCPU VTALRM
        RUN_NODE_VERDICT=1 "$_node" "$@" <&3 3<&- &
        _pid=$!
        [ "$_again" = 0 ] || kill -TERM "$_pid" 2>/dev/null
        _again=1
        while [ "$_again" = 1 ]; do
            _again=0
            _rc=0
            wait "$_pid" || _rc=$?
        done
        case "$_rc" in 90) exit 0 ;; 92) exit 2 ;; esac
        printf '%s\n' "run-node.sh: the guard chain ended without a verdict (exit $_rc); the call was not run. Try it once more, then tell the chief" >&2
        exit 2
    fi
    exec "$_node" "$@"
fi

_log_dir="${CLAUDE_DIR:-${HOME:-.}/.claude}"
mkdir -p "$_log_dir" 2>/dev/null || true
printf '%s node not found; skipped: %s\n' "$(date '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || echo '?')" "$*" \
    >> "$_log_dir/himmel-node.log" 2>/dev/null || true
_closed=0
_prev=''
_n=0
for _a in "$@"; do
    _n=$((_n + 1))
    [ "$_n" -gt 1 ] || continue
    if [ "$_prev" = --fail-closed-when ] && [ "$_a" = HIMMEL_READINESS=1 ]; then _closed=1; fi
    case "$_a" in
        --*) ;;
        *) [ "$_prev" = --fail-closed-when ] || break ;;
    esac
    _prev="$_a"
done
if [ "$_closed" = 1 ] && [ "${HIMMEL_READINESS-}" = 1 ]; then
    printf '%s\n' 'run-node.sh: no usable node while HIMMEL_READINESS=1 - failing closed' >&2
    exit 2
fi
if [ "${2-} ${4-}" = '--chain --each' ]; then
    printf '%s\n' "run-node.sh: node was not found, so no guard ran and the call was not run. An agent cannot run any shell command until node is back. A person repairs this by hand in a terminal. This check prints the node that is found: sh -c '. \"${0%/*}/resolve-node.sh\"; resolve_node'" >&2
    exit 2
fi
exit 0
