#!/usr/bin/env bash
# session-transcript.sh — JSONL transcript parsing for end-session-wiki.
#
# Source this file, then call the functions below.  All functions set
# named globals directly (bash 3.2-safe; no mapfile / declare -A).
# shellcheck disable=SC2034  # globals (FIRST_TS, LAST_TS, LAST_ASSISTANT, etc.) are read by callers
#
# Functions:
#   parse_session_transcript <transcript_path>
#     Sets: FIRST_TS, LAST_TS, LAST_ASSISTANT, FINAL_TURN, EDITED_PATHS, TRANSCRIPT_FORMAT,
#           COMMANDS, TRANSCRIPT_READABLE, HAS_CONTENT (1 if any salvageable signal, 0 for a husk)
#
#   compute_duration <first_ts> <now_epoch>
#     Sets: DURATION_SECONDS, DURATION_MINUTES
#
#   filter_commands <commands_text>
#     Sets: KEPT_COMMANDS

# parse_session_transcript <transcript_path>
# Reads the JSONL transcript file and populates transcript-derived globals.
# On success: FIRST_TS (may be empty), LAST_TS (may be empty), LAST_ASSISTANT, COMMANDS set.
# TRANSCRIPT_READABLE is set to 1 on success, 0 if file unreadable.
parse_session_transcript() {
    local transcript_path="$1"
    local format timestamp_key=timestamp lib_dir

    FIRST_TS=""
    LAST_TS=""
    LAST_ASSISTANT=""
    FINAL_TURN=""
    EDITED_PATHS=""
    TRANSCRIPT_FORMAT=claude
    COMMANDS=""
    TRANSCRIPT_READABLE=1
    HAS_CONTENT=0

    if [ -n "$transcript_path" ] && [ -r "$transcript_path" ]; then
        format="$(jq -Rnrc '
            first(inputs | fromjson? | objects)
            | if .type == "session_meta" and (.payload | type) == "object" then "codex"
            elif (.step_index | type) == "number" and (.created_at | type) == "string" then "antigravity"
            else "claude" end
        ' "$transcript_path" 2>/dev/null)"
        [ "$format" != antigravity ] || timestamp_key=created_at
        [ -z "$format" ] || TRANSCRIPT_FORMAT="$format"
        FIRST_TS="$(jq -Rr --arg key "$timestamp_key" 'fromjson? | objects | .[$key] // empty' "$transcript_path" 2>/dev/null | head -n1)"
        LAST_TS="$(jq -Rr --arg key "$timestamp_key" 'fromjson? | objects | .[$key] // empty' "$transcript_path" 2>/dev/null | tail -n1)"

        case "$format" in
            codex)
                lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
                if ! LAST_ASSISTANT="$(set -o pipefail
                    python3 -B -c '
import sys
sys.path.insert(0, sys.argv[1])
from transcript_adapters import codex_rows
for _, record in codex_rows(sys.argv[2]):
    if record["type"] == "assistant":
        print(record["message"]["content"][0]["text"])
                    ' "$lib_dir" "$transcript_path" 2>/dev/null | tail -n 200)"; then
                    printf '%s\n' 'session-transcript: Codex assistant extraction failed' >&2
                fi
                FINAL_TURN="$(python3 -B -c '
import sys
sys.path.insert(0, sys.argv[1])
from transcript_adapters import codex_rows
last = ""
for _, record in codex_rows(sys.argv[2]):
    if record["type"] == "assistant":
        last = record["message"]["content"][0]["text"]
print(last)
                ' "$lib_dir" "$transcript_path" 2>/dev/null)"
                COMMANDS="$(jq -Rr '
                    def exec_input_commands:
                        "\"(?:[^\"\\\\]|\\\\.)*\"" as $double
                        | "\\x27(?:[^\\x27\\\\]|\\\\.)*\\x27" as $single
                        | ("(?:" + $double + "|" + $single + ")") as $quoted
                        | ("(?:(?:[A-Za-z_$][\\w$]*|" + $quoted + ")\\s*:\\s*(?:" + $quoted + "|[\\w.+-]+)\\s*,\\s*)*") as $properties
                        | .input | strings
                        | scan(
                            "\\btools\\s*\\.\\s*exec_command\\s*\\(\\s*\\{\\s*" + $properties
                            + "(?:cmd|\"cmd\"|\\x27cmd\\x27)\\s*:\\s*(" + $quoted + ")\\s*[,}]"
                            + "|" + $quoted
                            + "|\\x60(?:[^\\x60\\\\]|\\\\.)*\\x60|//[^\\n]*|/\\*(?s:.*?)\\*/"
                        )
                        | .[0] | strings | select(length > 0)
                        | if startswith("\"") then fromjson?
                          elif contains("\\") then empty else .[1:-1] end;
                    fromjson? | objects | select(.type == "response_item") | .payload
                    | if .type == "custom_tool_call" and .name == "exec" then
                        exec_input_commands
                      elif .type == "function_call" and (.name == "exec_command" or .name == "shell_command") then
                        (.arguments | fromjson?) | (.cmd // .command) | strings
                      else empty end
                ' "$transcript_path" 2> >(sed -n '1s/^/session-transcript: Codex command extraction: /p' >&2))"
                [ -z "$LAST_ASSISTANT$COMMANDS" ] || HAS_CONTENT=1
                return 0
                ;;
            antigravity)
                LAST_ASSISTANT="$(jq -Rr '
                    fromjson? | objects | select(.type == "PLANNER_RESPONSE" and .source == "MODEL" and .status == "DONE")
                    | .content | strings | select(length > 0)
                ' "$transcript_path" 2>/dev/null | tail -n 200)"
                FINAL_TURN="$(jq -Rn -r '
                    [inputs | fromjson? | objects
                     | select(.type == "PLANNER_RESPONSE" and .source == "MODEL" and .status == "DONE")
                     | .content | strings | select(length > 0)] | last // empty
                ' "$transcript_path" 2>/dev/null)"
                COMMANDS="$(jq -Rr '
                    fromjson? | objects | select(.type == "PLANNER_RESPONSE" and .source == "MODEL" and .status == "DONE")
                    | .tool_calls[]? | select(.name == "run_command") | .args.CommandLine | strings
                ' "$transcript_path" 2>/dev/null)"
                [ -z "$LAST_ASSISTANT$COMMANDS" ] || HAS_CONTENT=1
                return 0
                ;;
        esac

        LAST_ASSISTANT="$(
            jq -r '
                . as $line
                | (
                    (if .role then {role:.role, content:.content} else null end) //
                    (if .message and .message.role then {role:.message.role, content:.message.content} else null end)
                  )
                | select(. != null and .role == "assistant")
                | (if (.content|type) == "string"
                   then .content
                   else (.content // [] | map(select(.type=="text") | .text) | join("\n"))
                  end)
                | select(length > 0)
            ' "$transcript_path" 2>/dev/null | tail -n 200
        )"
        FINAL_TURN="$(
            jq -Rn -r '
                reduce (
                    inputs | fromjson? | objects
                    | (
                        (if .role then {role:.role, content:.content} else null end) //
                        (if .message and .message.role then {role:.message.role, content:.message.content} else null end)
                      )
                    | select(. != null and .role == "assistant")
                    | (if (.content|type) == "string"
                       then .content
                       else (.content // [] | map(select(.type=="text") | .text) | join("\n"))
                      end)
                    | select(length > 0)
                ) as $turn (""; $turn)
            ' "$transcript_path" 2>/dev/null
        )"
        EDITED_PATHS="$(
            jq -Rr '
                fromjson? | objects
                | (
                    (if .role then .content else null end) //
                    (if .message then .message.content else null end)
                )
                | select(. != null and (type == "array"))
                | .[]?
                | select(.type == "tool_use" and (.name | IN("Edit", "Write", "MultiEdit", "NotebookEdit")))
                | (.input.file_path // .input.notebook_path) | strings | select(length > 0)
            ' "$transcript_path" 2>/dev/null | awk '!seen[$0]++'
        )"
        COMMANDS="$(
            jq -r '
                . as $line
                | (
                    (if .role then .content else null end) //
                    (if .message then .message.content else null end)
                  )
                | select(. != null and (type == "array"))
                | .[]?
                | select(.type == "tool_use" and (.name == "Bash" or .name == "PowerShell"))
                | .input.command // empty
            ' "$transcript_path" 2>/dev/null
        )"
        if [ -n "$COMMANDS" ]; then
            HAS_CONTENT=1
        else
            local _sig
            _sig="$(
                jq -r '
                    . as $line
                    | (
                        (if .role then {role:.role, content:.content} else null end) //
                        (if .message and .message.role then {role:.message.role, content:.message.content} else null end)
                      )
                    | select(. != null and .role == "assistant")
                    | (if (.content|type) == "string"
                       then (if (.content|length) > 0 then "x" else empty end)
                       else (.content // [] | map(select(.type=="text" or .type=="thinking" or .type=="tool_use")) | if length > 0 then "x" else empty end)
                      end)
                ' "$transcript_path" 2>/dev/null | head -n1
            )"
            [ -n "$_sig" ] && HAS_CONTENT=1
        fi
    else
        TRANSCRIPT_READABLE=0
    fi
}

compute_duration() {
    local first_ts="$1" now_epoch="$2"

    DURATION_SECONDS=0
    DURATION_MINUTES=0

    if [ -n "$first_ts" ] && [ -n "$now_epoch" ]; then
        local start_epoch bsd_ts
        bsd_ts="${first_ts%%.*}"; bsd_ts="${bsd_ts%Z}"
        start_epoch="$(date -u -d "$first_ts" +%s 2>/dev/null \
            || date -u -j -f "%Y-%m-%dT%H:%M:%S" "$bsd_ts" +%s 2>/dev/null \
            || echo "")"
        if [ -n "$start_epoch" ] && [ "$start_epoch" -gt 0 ]; then
            local delta diff
            delta=$(( now_epoch - start_epoch ))
            [ "$delta" -lt 0 ] && delta=0
            DURATION_SECONDS="$delta"
            diff=$(( (delta + 30) / 60 ))
            [ "$diff" -lt 0 ] && diff=0
            DURATION_MINUTES="$diff"
        fi
    fi
}

filter_commands() {
    local commands_text="$1"

    KEPT_COMMANDS=""
    if [ -n "$commands_text" ]; then
        KEPT_COMMANDS="$(printf '%s\n' "$commands_text" \
            | grep -Ev '^(ls|cd|pwd|echo)( |$)' \
            | tail -n 20 || true)"
    fi
}
