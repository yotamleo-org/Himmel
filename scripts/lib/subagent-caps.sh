#!/usr/bin/env bash
# subagent-caps.sh - the subagent caps every claude session himmel launches
# starts with, and the Agent-tool withdrawal for a Haiku session. Sourced by
# each launcher; one copy of the values, never one per launcher.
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
#   subagent_caps_is_haiku <model> 0 if <model> names a Haiku model: the
#                                  word haiku, bounded by a non-alphanumeric
#                                  or an end of the value (claude-haiku-5-5,
#                                  claude-3-5-haiku-20241022, haiku[1m]),
#                                  any case; the guard's match
#   subagent_caps_haiku_args <argv...>
#                                  set SUBAGENT_CAPS_HAIKU_ARGS to
#                                  (--disallowedTools Agent) when the argv's
#                                  --model names Haiku, else to ()
#
# Platform guard: any POSIX bash 3.2+ (macOS ships 3.2); no external commands
# beyond tr, mkdir and mktemp.

SUBAGENT_CAPS_ENV=(
    "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=2"
    "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=20"
    "CLAUDE_CODE_SUBAGENT_MODEL=sonnet"
    "CLAUDE_CODE_SUBAGENT_EFFORT=medium"
)
_sc_tmp=""
case "${BASH_SOURCE[0]}" in */*) _sc_dir="${BASH_SOURCE[0]%/*}" ;; *) _sc_dir=. ;; esac
# shellcheck source=himmel-tmp.sh
# shellcheck disable=SC1091
if [ -r "$_sc_dir/himmel-tmp.sh" ] && . "$_sc_dir/himmel-tmp.sh" && _sc_root="$(himmel_tmp_root)"; then
    case "${TMPDIR:-}" in
        "$_sc_root"/session.*) [ -d "$TMPDIR" ] && _sc_tmp="$TMPDIR" ;;
    esac
    if [ -n "$_sc_tmp" ] || _sc_tmp="$(himmel_tmp_mkdir session)"; then
        SUBAGENT_CAPS_ENV+=("TMPDIR=$_sc_tmp" "CLAUDE_CODE_TMPDIR=/tmp")
    fi
fi
unset _sc_dir _sc_root _sc_tmp

subagent_caps_export() {
    local pair
    for pair in "${SUBAGENT_CAPS_ENV[@]}"; do
        export "${pair?}"
    done
}

subagent_caps_is_haiku() {
    local m
    m=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
    case "$m" in
        haiku|haiku[!a-z0-9]*|*[!a-z0-9]haiku|*[!a-z0-9]haiku[!a-z0-9]*) return 0 ;;
    esac
    return 1
}

subagent_caps_haiku_args() {
    SUBAGENT_CAPS_HAIKU_ARGS=()
    local model="" expect=0 a
    for a in "$@"; do
        if [ "$expect" = 1 ]; then
            model="$a"
            expect=0
            continue
        fi
        case "$a" in
            --model) expect=1 ;;
            --model=*) model="${a#--model=}" ;;
        esac
    done
    if subagent_caps_is_haiku "$model"; then
        # shellcheck disable=SC2034  # read by the launcher that sourced this file
        SUBAGENT_CAPS_HAIKU_ARGS=(--disallowedTools Agent)
    fi
    return 0
}
