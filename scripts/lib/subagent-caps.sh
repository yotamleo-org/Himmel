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
