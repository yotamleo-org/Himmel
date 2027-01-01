#!/usr/bin/env bash
# Hook I/O: the tool-call JSON on stdin. Exit 0 allows; exit 2 refuses and stderr is shown to Claude.
# Bash 3.2-compatible.
set -uo pipefail

[ "${T3_STEER_BYPASS:-0}" = "1" ] && exit 0
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "steer-t3-tool-calls.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat 2>/dev/null) || exit 0
tool=$(printf '%s' "$input" | jq -r '.tool_name // "" | if type == "string" then . else "" end' 2>/dev/null) || exit 0

deny() {
    printf 'BLOCKED: steer-t3-tool-calls: %s\nRules: docs/internals/t3-tool-call-rules.md. Bypass (operator only): relaunch from a shell with T3_STEER_BYPASS=1.\n' "$1" >&2
    exit 2
}

case "$tool" in
    mcp__t3-code__t3_background_wait)
        bad=$(printf '%s' "$input" | jq -r '
            (.tool_input // {}) | if type == "object" then .taskIds else null end
            | if type == "array" then .[] else empty end
            | select(type != "string" or test("\\A\\s*\\z") or test("placeholder"; "i") or test("\\Aa[0-9a-f]{16,}\\s*\\z")) | tojson' 2>/dev/null) || exit 0
        [ -n "$bad" ] || exit 0
        list=$(printf '%s' "$bad" | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')
        deny "t3_background_wait takes the id of a running background Bash command or Monitor (it starts with b, e.g. b001oqmbs), and these are not: ${list}. An Agent id (starts with a, then hex), a placeholder, a blank or a non-string never works here. To wait on a subagent, end your turn and its result arrives as a message; to wait on a command, start it with Bash run_in_background (or Monitor) and pass the id that call printed."
        ;;
esac
exit 0
