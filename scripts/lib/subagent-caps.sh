#!/usr/bin/env bash
# subagent-caps.sh - the subagent caps every claude session himmel launches
# starts with. Sourced by each launcher; one copy of the values, never one per
# launcher.
#
# On source it sets:
#   SUBAGENT_CAPS_ENV              the NAME=VALUE pairs, an array, for an
#                                  `env NAME=VALUE ... claude` launch line: the
#                                  four caps, then TMPDIR=<a new session dir
#                                  under the disk temp root> (lib/himmel-tmp.sh)
#                                  and CLAUDE_CODE_TMPDIR=/tmp, which keeps
#                                  claude's own scratch where the guards allow
#                                  it while every child it runs gets the disk
#                                  TMPDIR. No usable root adds neither pair.
# Functions:
#   subagent_caps_export           export every pair into the current shell
#
# Platform guard: any POSIX bash 3.2+ (macOS ships 3.2); no external commands
# beyond mkdir and mktemp.

SUBAGENT_CAPS_ENV=(
    "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=2"
    "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=20"
    "CLAUDE_CODE_SUBAGENT_MODEL=sonnet"
    "CLAUDE_CODE_SUBAGENT_EFFORT=medium"
)
SUBAGENT_CAPS_PLANNED=""
case "${BASH_SOURCE[0]}" in */*) _sc_lib_dir="${BASH_SOURCE[0]%/*}" ;; *) _sc_lib_dir=. ;; esac
subagent_caps_prepare_launch() {
    local root tmp="" p
    if [ -n "$SUBAGENT_CAPS_PLANNED" ]; then
        if ( umask 077 && mkdir -p "${SUBAGENT_CAPS_PLANNED%/*}" && mkdir "$SUBAGENT_CAPS_PLANNED" ); then
            SUBAGENT_CAPS_PLANNED=""
            return 0
        fi
        SUBAGENT_CAPS_PLANNED=""
        set -- "${SUBAGENT_CAPS_ENV[@]}"
        SUBAGENT_CAPS_ENV=()
        for p in "$@"; do
            case "$p" in TMPDIR=*|CLAUDE_CODE_TMPDIR=*) ;; *) SUBAGENT_CAPS_ENV+=("$p") ;; esac
        done
        return 1
    fi
    for p in "${SUBAGENT_CAPS_ENV[@]}"; do
        case "$p" in TMPDIR=*) return 0 ;; esac
    done
    # shellcheck source=himmel-tmp.sh
    # shellcheck disable=SC1091
    if [ -r "$_sc_lib_dir/himmel-tmp.sh" ] && . "$_sc_lib_dir/himmel-tmp.sh" && root="$(himmel_tmp_root)"; then
        case "${TMPDIR:-}" in
            "$root"/session.*) [ -d "$TMPDIR" ] && tmp="$TMPDIR" ;;
        esac
        if [ -z "$tmp" ] && [ "${SUBAGENT_CAPS_LAZY:-}" = 1 ]; then
            tmp="$(mktemp -u "$root/session.XXXXXX" 2>/dev/null)" || tmp="$root/session.p$$x$RANDOM"
            SUBAGENT_CAPS_PLANNED="$tmp"
        fi
        if [ -n "$tmp" ] || tmp="$(himmel_tmp_mkdir session tree)"; then
            SUBAGENT_CAPS_ENV+=("TMPDIR=$tmp" "CLAUDE_CODE_TMPDIR=/tmp")
        fi
    fi
    return 0
}
subagent_caps_prepare_launch

subagent_caps_export() {
    local pair
    [ -z "$SUBAGENT_CAPS_PLANNED" ] || subagent_caps_prepare_launch
    for pair in "${SUBAGENT_CAPS_ENV[@]}"; do
        export "${pair?}"
    done
}
