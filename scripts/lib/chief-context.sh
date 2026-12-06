#!/usr/bin/env bash
# Shared arming-time context-window (1m|standard) decision primitives
# (re-pinned by T6).
#
# WHY: the same decisions -- is a model Fable-family (the CLI silently
# strips a [1m] suffix there), what autocompact value a mode maps to, and
# what the DEFAULT mode is when nothing explicit was given -- used to be
# duplicated across scripts/handover/arm-resume.sh, headed-arm.sh and
# chief.sh's print-only mirror. chief.sh's own header called that
# duplication "deliberate ... mirrored here (not shared -- a different
# script)"; this file is what makes it genuinely shared instead, so the
# printed launch line and the actually-launched value cannot drift apart.
#
# Bash 3.2-compatible: no `local -n` namerefs (unavailable pre-4.3). Each
# function that needs to hand back more than an exit code sets a bare
# CHIEF_CONTEXT_* global instead. Callers keep their own prose/wording --
# this file only owns the DECISION, not the human-readable reason string
# each caller logs (those strings are pinned by each caller's own test
# suite and legitimately differ between scripts) -- except the source word
# after the mode (`context=1m (explicit)`) and the durable launch-context row,
# which a reader keys on and so come from chief_context_source_label /
# chief_context_write_record below.
#
# Functions:
#   chief_context_valid <value>            -- rc 0 iff value is 1m|standard
#   chief_context_is_chief                 -- rc 0 iff the calling shell holds the chief
#                                                marker and no worker marker
#   chief_context_model_is_fable <model>   -- rc 0 iff model is Fable-family
#   chief_context_model_takes_1m_suffix <model>
#                                             -- rc 0 iff the model needs [1m] to
#                                                run 1M (opus-4-6 / sonnet-4-6)
#   chief_context_has_1m_suffix <model>    -- rc 0 iff model ends in [1m]
#   chief_context_strip_1m_suffix <model>  -- prints model with [1m] stripped
#   chief_context_autocompact <mode>       -- prints the autocompact value
#                                                for a resolved mode
#   chief_context_default <is_chief> <chief_context_env>
#                                             -- sets CHIEF_CONTEXT_RESOLVED_MODE
#                                                and CHIEF_CONTEXT_RESOLVED_SOURCE
#                                                for when no explicit value
#                                                was given
#   chief_context_source_label <explicit 0|1>
#                                             -- prints explicit|default, the
#                                                source word both arms log and record
#   chief_context_write_record <session> <mode> <source> <autocompact>
#                                             -- appends the durable launch-context
# row, rc 0 iff written
#   chief_context_worker_env_unset_names      -- prints, one per line, every var a
#                                                worker sets on itself that must never
# reach a chief it arms
#   chief_context_launch_seam_env_names    -- prints the subset of that list that
# only shapes a launch

chief_context_valid() {
    case "$1" in
        1m|standard) return 0 ;;
        *) return 1 ;;
    esac
}

chief_context_is_chief() {
    local _cc_lib="${BASH_SOURCE[0]%/*}/go-gate.sh"
    case "${BASH_SOURCE[0]}" in */*) ;; *) _cc_lib=./go-gate.sh ;; esac
    unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok 2>/dev/null || true
    # shellcheck disable=SC1090
    { [ -r "$_cc_lib" ] && . "$_cc_lib"; } 2>/dev/null || return 1
    declare -F agy_lane_role >/dev/null 2>&1 || return 1
    [ "$(agy_lane_role)" != worker ] || return 1
    [ "${HIMMEL_CONSOLE:-}" = "1" ] && [ -z "${HIMMEL_CONSOLE_LEG:-}" ]
}

chief_context_model_is_fable() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        *fable*) return 0 ;;
        *) return 1 ;;
    esac
}

chief_context_model_takes_1m_suffix() {
    case "$1" in */*) return 1 ;; esac
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        claude-opus-4-6*|claude-sonnet-4-6*|opus-4-6*|sonnet-4-6*) return 0 ;;
        *) return 1 ;;
    esac
}

chief_context_has_1m_suffix() {
    case "$1" in
        *\[1m\]) return 0 ;;
        *) return 1 ;;
    esac
}

chief_context_strip_1m_suffix() {
    case "$1" in
        *\[1m\]) printf '%s' "${1%\[1m\]}" ;;
        *) printf '%s' "$1" ;;
    esac
}

chief_context_autocompact() {
    case "$1" in
        1m) printf '%s' 'auto' ;;
        standard) printf '%s' '200000' ;;
        *k)
            _cc_n="${1%k}"
            case "$_cc_n" in
                ''|*[!0-9]*) return 1 ;;
            esac
            printf '%s000' "$_cc_n"
            ;;
        *) return 1 ;;
    esac
}

# shellcheck disable=SC2034  # output-contract globals, read by sourcing callers (arm-resume.sh, headed-arm.sh, chief.sh)
chief_context_default() {
    CHIEF_CONTEXT_RESOLVED_MODE="standard"
    CHIEF_CONTEXT_RESOLVED_SOURCE="default"
    if [ "$1" -eq 1 ]; then
        CHIEF_CONTEXT_RESOLVED_MODE="1m"
        if chief_context_valid "$2"; then
            CHIEF_CONTEXT_RESOLVED_MODE="$2"
            CHIEF_CONTEXT_RESOLVED_SOURCE="chief-context-env"
        fi
    fi
}

chief_context_source_label() {
    if [ "$1" -eq 1 ] || [ "${CHIEF_CONTEXT_RESOLVED_SOURCE:-}" = "chief-context-env" ]; then
        printf '%s' explicit
    else
        printf '%s' default
    fi
}

# shellcheck disable=SC2034  # output-contract global, read by sourcing callers
chief_context_write_record() {
    CHIEF_CONTEXT_RECORD_DIR="${HIMMELCTL_CACHE_DIR:-}"
    [ -z "$CHIEF_CONTEXT_RECORD_DIR" ] && [ -n "${HOME:-}" ] && CHIEF_CONTEXT_RECORD_DIR="$HOME/.claude/himmel"
    [ -n "$CHIEF_CONTEXT_RECORD_DIR" ] && CHIEF_CONTEXT_RECORD_DIR="$CHIEF_CONTEXT_RECORD_DIR/launch-logs"
    case "$1" in ""|*/*) return 1 ;; esac
    [ -n "$CHIEF_CONTEXT_RECORD_DIR" ] || return 1
    ( umask 077 && mkdir -p "$CHIEF_CONTEXT_RECORD_DIR" && \
        printf 'headed-arm: role=chief session=%s context=%s source=%s autocompact=%s launched=%s lane=native\n' \
            "$1" "$2" "$3" "$4" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
            >> "$CHIEF_CONTEXT_RECORD_DIR/$1.log" ) 2>/dev/null
}

chief_context_worker_env_unset_names() {
    printf '%s\n' \
        HANDOVER_DIR \
        CR_TRIGGER_SUPPRESS \
        HIMMEL_API_LANE \
        HIMMEL_API_ACCOUNT \
        WORKER_SESSION_API_LANE \
        WORKER_SESSION_API_ACCOUNT \
        IMPL_GUARD_OK \
        INLINE_IMPL_OK \
        HIMMEL_CONSOLE_LEG \
        HIMMEL_CONSOLE_NAME \
        HIMMEL_BUS_NAME \
        HIMMEL_READ_CLAMP_LINES \
        HIMMEL_CONSOLE_RELAY \
        HIMMEL_CONSOLE_JUDGE \
        HIMMEL_CONSOLE_JUDGE_DOC \
        HIMMEL_CONSOLE_JUDGE_QID \
        HIMMEL_RELEASE_MANAGER \
        HIMMEL_RM_DOC \
        HIMMEL_RM_RELEASE \
        HIMMEL_HOLD_KEY \
        HIMMEL_HOLD_DOC \
        HIMMEL_HOLD_LABEL \
        WRITE_HOLD_OK \
        HIMMEL_JIRA_LIVE_TEST \
        HIMMEL_WORKER_SESSION_CONTEXT_MODE \
        HIMMEL_WORKER_SESSION_AUTOCOMPACT \
        HIMMEL_WORKER_SESSION_CONTEXT_SHARE \
        CLAUDE_CODE_EFFORT_LEVEL \
        WORKER_SESSION_EFFORT_FLAG \
        HIMMEL_ROUTE_EFFORT_FIELD \
        HIMMEL_ROUTE_TRUST \
        HIMMEL_ROUTE_CLASS \
        HIMMEL_ROUTE_TICKET \
        HIMMEL_ROUTE_LEG \
        HIMMEL_VERDICT_EFFORT \
        CLAUDEX_LANE_OK \
        WORKER_SESSION_LANE \
        CADENCE_USAGE_LANE \
        OPENROUTER_MODEL \
        CODEX_MODEL \
        WORKER_SESSION_PROFILE_SETTINGS \
        WORKER_SESSION_PROFILE_PREFACE \
        WORKER_SESSION_PROFILE_MCP_CONFIG \
        WORKER_SESSION_PROFILE_NO_SETTING_SOURCES \
        WORKER_SESSION_ID \
        WORKER_SESSION_REMOTE_CONTROL \
        WORKER_SESSION_CODE_MODE \
        WORKER_SESSION_DOC \
        WORKER_SESSION_PROFILE_READINESS \
        HIMMEL_READINESS \
        HIMMEL_WORKER_SESSION_PROFILE \
        WORKER_SESSION_CLAUDE_BIN \
        HIMMEL_LEAN_WORKER_SESSION \
        HIMMEL_WORKER_CONTRACT \
        HIMMEL_WORKER_CONTRACT_SHA256 \
        HIMMEL_WORKER_RESTORE_DIR \
        HIMMEL_WORKER_RESTORE_GATE \
        HIMMEL_WORKER_COMPACT_DIR \
        HIMMEL_HOOK_INTEGRITY_BYPASS_OK \
        HIMMEL_MAINTAINER_ACTION \
        WORKER_SESSION_EFFORT \
        HEADED_ARM_UNAME \
        HEADED_ARM_REQUIRED_AUTOCOMPACT \
        HEADED_ARM_LAUNCHER \
        HEADED_ARM_RECORDER \
        HEADED_ARM_LAUNCHER_ENV \
        HEADED_ARM_LAUNCHER_ENV_LINES
}

chief_context_launch_seam_env_names() {
    printf '%s\n' \
        WORKER_SESSION_PROFILE_SETTINGS \
        WORKER_SESSION_PROFILE_PREFACE \
        WORKER_SESSION_PROFILE_MCP_CONFIG \
        WORKER_SESSION_PROFILE_NO_SETTING_SOURCES \
        WORKER_SESSION_ID \
        WORKER_SESSION_REMOTE_CONTROL \
        WORKER_SESSION_CODE_MODE \
        WORKER_SESSION_CLAUDE_BIN \
        HEADED_ARM_LAUNCHER \
        HEADED_ARM_LAUNCHER_ENV \
        HEADED_ARM_LAUNCHER_ENV_LINES
}
