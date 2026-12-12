#!/usr/bin/env bash
# telemetry.sh — 0-cost live skill-usage telemetry seam.
#
# Sourced; records outcome-per-session signals to disk and prints nothing.

_telemetry_json_escape() {
    local s="$1"
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/ }
    s=${s//$'\r'/ }
    s=${s//$'\t'/ }
    local ctrl=$'\x01\x02\x03\x04\x05\x06\x07\x08\x0b\x0c\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f'
    local i c
    for ((i = 0; i < ${#ctrl}; i++)); do
        c=${ctrl:i:1}
        s=${s//$c/}
    done
    printf '%s' "$s"
}

telemetry_root() {
    printf '%s' "${SKILL_TELEMETRY_DIR:-$HOME/.claude/telemetry}"
}

telemetry_emit() {
    [ -n "${SKILL_TELEMETRY_DISABLE:-}" ] && return 0
    local skill="${1:-}" event="${2:-}"
    [ -n "$skill" ] && [ -n "$event" ] || return 0
    shift 2 || return 0

    local root ts session repo line kv key val
    root=$(telemetry_root)
    mkdir -p "$root" 2>/dev/null || return 0

    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || ts="-"
    session="${CLAUDE_SESSION_ID:--}"
    repo=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null)
    [ -n "$repo" ] || repo="-"

    line=$(printf '{"v":1,"ts":"%s","session_id":"%s","repo":"%s","skill":"%s","event":"%s"' \
        "$(_telemetry_json_escape "$ts")" \
        "$(_telemetry_json_escape "$session")" \
        "$(_telemetry_json_escape "$repo")" \
        "$(_telemetry_json_escape "$skill")" \
        "$(_telemetry_json_escape "$event")")
    for kv in "$@"; do
        case "$kv" in
            *=*) ;;
            *) continue ;;
        esac
        key="${kv%%=*}"
        val="${kv#*=}"
        [ -n "$key" ] || continue
        case "$key" in
            v|ts|session_id|repo|skill|event) continue ;;
        esac
        line="$line,\"$(_telemetry_json_escape "$key")\":\"$(_telemetry_json_escape "$val")\""
    done
    line="$line}"

    printf '%s\n' "$line" >> "$root/skill-usage.jsonl" 2>/dev/null || true
    return 0
}
