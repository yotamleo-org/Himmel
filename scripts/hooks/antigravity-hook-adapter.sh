#!/usr/bin/env bash
# Clean PreToolUse pass MUST emit zero bytes on stdout + exit 0 (emitting `{}`
# fails closed as a deny in Antigravity's Go hook runner).
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -u

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE \
    GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG \
    GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

unset HIMMEL_ANTIGRAVITY_FOREIGN

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "antigravity-hook-adapter.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
HS_LOADED=1
if ! { [ -r "${BASH_SOURCE[0]%/*}/../lib/himmel-scope.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/himmel-scope.sh"; } 2>/dev/null; then HS_LOADED=0; fi
WG_LOADED=0
if [ -r "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh" ]; then
    # shellcheck source=../lib/workflow-guards.sh
    . "${BASH_SOURCE[0]%/*}/../lib/workflow-guards.sh"
    command -v workflow_guard_enabled >/dev/null 2>&1 && WG_LOADED=1
fi
agy_orch_on() {
    [ "$IS_HIMMEL_WORKSPACE" = 1 ] || return 1
    [ "$WG_LOADED" = 1 ] || return 0
    workflow_guard_enabled antigravity_orchestration
}
emit_deny() {
    local r="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -cn --arg r "$r" '{decision:"deny",reason:$r}'
    else
        printf '{"decision":"deny","reason":"antigravity-hook-adapter: blocked fail-closed (jq unavailable)"}\n'
    fi
    exit 0
}

lower_str() {
    printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

LOW=""
lower_to_low() {
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
        local LC_ALL=C
        LOW="${1,,}"
        while [ "${LOW%$'\n'}" != "$LOW" ]; do LOW="${LOW%$'\n'}"; done
    else
        LOW="$(lower_str "$1")"
    fi
}

gnu_canon() {
    # prim-ok: fail-closed adapter canonicalizer must not source external libs
    realpath -m "$@" 2>/dev/null || return 1
}

canon_path() {
    local p="$1" out=""
    [ -n "$p" ] || return 1
    if out=$(gnu_canon -- "$p") && [ -n "$out" ]; then # swallow-ok: falls back to python3 below
        printf '%s' "${out%/}"
        return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        out=$(python3 -I -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False).as_posix())' "$p" 2>/dev/null) && [ -n "$out" ] && { # swallow-ok: canon_path returns 1 on failure and callers fail closed
            printf '%s' "${out%/}"
            return 0
        }
    fi
    return 1
}

EVENT_ARG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --event)
            [ $# -ge 2 ] || emit_deny "antigravity-hook-adapter: --event requires a value"
            EVENT_ARG="$2"
            shift 2
            ;;
        *)
            emit_deny "antigravity-hook-adapter: unknown argument '$1' — fail closed"
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

resolve_primary_root() {
    local base="$1" common="" root=""
    if [ -n "${HIMMEL_ANTIGRAVITY_PROJECT_DIR:-}" ] && [ -d "${HIMMEL_ANTIGRAVITY_PROJECT_DIR}" ]; then
        (cd -P "$HIMMEL_ANTIGRAVITY_PROJECT_DIR" 2>/dev/null && pwd -P)
        return 0
    fi
    if command -v git >/dev/null 2>&1; then
        common="$(git -C "$base" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common="" # swallow-ok: non-git fallback resolves relative to script dir below
        if [ -n "$common" ] && [ -d "$common" ]; then
            root="$(dirname "$common")"
            if [ -f "$root/scripts/hooks/antigravity-hook-adapter.sh" ]; then
                printf '%s' "$root"
                return 0
            fi
        fi
    fi
    (cd -P "$base/../.." 2>/dev/null && pwd -P)
}

PRIMARY_ROOT="$(resolve_primary_root "$SCRIPT_DIR")"
[ -n "$PRIMARY_ROOT" ] && [ -d "$PRIMARY_ROOT/scripts/hooks" ] || {
    if [ "$EVENT_ARG" = "SessionStart" ] || [ "$EVENT_ARG" = "PostToolUse" ] || [ "$EVENT_ARG" = "Stop" ]; then
        exit 0
    fi
    emit_deny "antigravity-hook-adapter: cannot resolve primary checkout scripts/hooks — fail closed"
}
export CLAUDE_PROJECT_DIR="$PRIMARY_ROOT"

INPUT="$(cat)"

if ! command -v jq >/dev/null 2>&1; then
    case "$EVENT_ARG" in
        SessionStart|PostToolUse|Stop) exit 0 ;;
        *) emit_deny "antigravity-hook-adapter: jq not on PATH — fail closed" ;;
    esac
fi

# shellcheck disable=SC2016
FIELDS="$(printf '%s' "$INPUT" | jq -r '
    def str: if type == "string" then (explode | map(select(. != 0)) | implode | sub("\\n+\\z"; "")) else "" end;
    def any: if . == null or . == false then "" elif type == "string" then str else tojson end;
    if type != "object" then error("shape") else . end
    | (.toolCall | if type == "object" then . else {} end) as $tc
    | (($tc.name | type == "string" and length > 0)
       and ([.cwd, .artifactDirectoryPath] | all(. == null or type == "string"))) as $ok
    | @sh "P_EVENT=\(.hookEventName | any) P_SID=\(.conversationId | str) P_TID=\($tc.id | str) P_TR=\(.transcriptPath | str) P_ART=\(.artifactDirectoryPath | str) P_CWD=\(.cwd | str)",
      @sh "P_STEP=\(.stepIdx | if type == "number" and . >= 0 and . == floor then tostring else "" end) P_TOOL=\($tc.name | any) P_META=\(if $ok then 1 else 0 end)",
      @sh "AGENT_CWD=\(.cwd | if type == "string" then . else "" end) ARTIFACT_DIR=\(.artifactDirectoryPath | if type == "string" then . else "" end) RAW_TOOL=\($tc.name | if type == "string" then . else "" end)"
' 2>/dev/null)" || FIELDS=""
if [ -z "$FIELDS" ]; then
    case "$EVENT_ARG" in
        SessionStart|PostToolUse|Stop) exit 0 ;;
        *) emit_deny "antigravity-hook-adapter: malformed hook stdin JSON — fail closed" ;;
    esac
fi

P_EVENT="" P_SID="" P_TID="" P_TR="" P_ART="" P_CWD="" P_STEP="" P_TOOL="" P_META=0
AGENT_CWD="" ARTIFACT_DIR="" RAW_TOOL=""
eval "$FIELDS"

HOOK_EVENT="${EVENT_ARG:-$P_EVENT}"
[ -n "$HOOK_EVENT" ] || emit_deny "antigravity-hook-adapter: missing hookEventName — fail closed"

_dd_dir="${HOME:-}/.himmel/state/agy-call-dedupe"
if [ "$HOOK_EVENT" = "PostToolUse" ]; then
    case "$P_SID.$P_TID" in
        .* | *. | *[!A-Za-z0-9._-]*) ;;
        *)
            if { [ -d "$_dd_dir" ] || { mkdir -p "$_dd_dir" && chmod 700 "$_dd_dir"; }; } 2>/dev/null; then
                mkdir "$_dd_dir/$P_SID.$P_TID" 2>/dev/null || { [ -d "$_dd_dir/$P_SID.$P_TID" ] && { printf '{}\n'; exit 0; }; }
            fi
            ;;
    esac
fi

run_node_launcher() {
    local launcher="$PRIMARY_ROOT/scripts/hooks/run-hook-with-bash.js"
    local run_node="$PRIMARY_ROOT/scripts/lib/run-node.sh"
    [ -f "$launcher" ] && [ -r "$launcher" ] || return 127
    if [ -f "$run_node" ] && [ -r "$run_node" ]; then
        local std_sh
        std_sh="$(unset -f sh; command -p -v sh)" || std_sh=/bin/sh
        "$std_sh" "$run_node" "$launcher" "$@"
        return $?
    fi
    command -v node >/dev/null 2>&1 || return 127
    node "$launcher" "$@"
}

program_entry() {
    local g="" list="" f="" pin=""
    PROGRAM_ENTRY=""
    [ -e "${HOME:-}/.himmel/phase/himmel" ] && [ -f "$PRIMARY_ROOT/scripts/himmel/phase-entry.sh" ] || return 1
    { pin="$(<"$PRIMARY_ROOT/scripts/hooks/lib/phase-pin.sh")"; } 2>/dev/null || return 1
    for g in "$@"; do list="$list${list:+$'\n'}$g"; done
    for f in "$PRIMARY_ROOT"/scripts/himmel/phase/agy-*.checks; do
        [ -f "$f" ] && [ "$(<"$f")" = "$list" ] || continue
        f="${f##*/}"
        PROGRAM_ENTRY="${f%.checks}"
        [[ "$pin" == *"export PHASE_PIN_ENTRY='$PROGRAM_ENTRY "* ]]
        return
    done
    return 1
}

program_silent() {
    local payload="$1" said=""
    shift
    program_entry "$@" || return 1
    said="$(printf '%s' "$payload" | HIMMEL_ENTRY_VERDICT=1 bash -p "$PRIMARY_ROOT/scripts/himmel/phase-entry.sh" PostToolUse "$PROGRAM_ENTRY" 30 'exit 75' 2>&1)"
    [ "$?" = 90 ] && [ -z "$said" ]
}

run_chain_with_payload() {
    local mode="$1" payload="$2"
    shift 2
    local g abs=""
    local -a paths=()
    for g in "$@"; do
        abs="$PRIMARY_ROOT/scripts/hooks/$g"
        if [ ! -f "$abs" ]; then
            if [ "$mode" = "gate" ]; then
                emit_deny "antigravity-hook-adapter: guardrail '$g' missing at $abs — fail closed"
            fi
            return 0
        fi
        paths+=("$abs")
    done
    [ "${#paths[@]}" -gt 0 ] || {
        [ "$mode" = "gate" ] && emit_deny "antigravity-hook-adapter: empty guardrail chain — fail closed"
        return 0
    }

    if [ "${IS_HIMMEL_WORKSPACE:-1}" = 0 ]; then
        export HIMMEL_ANTIGRAVITY_FOREIGN=1
    else
        unset HIMMEL_ANTIGRAVITY_FOREIGN
    fi

    local captured="" code="" out=""
    if [ "$mode" = "lifecycle" ]; then
        captured="$( { printf '%s' "$payload" | run_node_launcher --chain --lifecycle "${paths[@]}" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
        out="${captured%EXIT:*}"
        [ -n "$out" ] && printf '%s\n' "$out" >&2
        return 0
    fi
    if [ "$mode" = "note" ]; then
        out="$(printf '%s' "$payload" | run_node_launcher --chain --lifecycle "${paths[@]}")"
        [ -z "$out" ] || jq -cn --arg n "$out" '{injectSteps: [{systemMessage: {systemMessage: $n}}]}'
        return 0
    fi

    if [ "$mode" = gate ] && program_entry "$@"; then
        # shellcheck disable=SC2016
        local today='command -p sh "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" "$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js" --chain'
        for g in "$@"; do today="$today \"\$CLAUDE_PROJECT_DIR/scripts/hooks/$g\""; done
        captured="$( { printf '%s' "$payload" | HIMMEL_ENTRY_VERDICT=1 bash -p "$PRIMARY_ROOT/scripts/himmel/phase-entry.sh" PreToolUse "$PROGRAM_ENTRY" 60 "$today" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
        case "${captured##*EXIT:}" in
            90) code=0 ;;
            2) code=2 ;;
        esac
    fi
    if [ -z "$code" ]; then
        captured="$( { printf '%s' "$payload" | run_node_launcher --chain "${paths[@]}" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
        code="${captured##*EXIT:}"
    fi
    out="${captured%EXIT:*}"
    out="${out%$'\n'}"; out="${out%$'\r'}"

    if [ "$mode" = "post" ]; then
        [ -n "$out" ] && printf '%s\n' "$out" >&2
        return 0
    fi

    local is_deny=0
    if [ "$code" != "0" ]; then
        is_deny=1
    elif printf '%s' "$out" | grep -Eq '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"|"decision"[[:space:]]*:[[:space:]]*"block"'; then
        is_deny=1
    fi

    if [ "$is_deny" -eq 1 ]; then
        [ -n "$out" ] || out="antigravity-hook-adapter: guardrail chain failed closed (rc=$code)"
        case "$out" in
            *"Write tool"* | *"Edit tool"* | *"Read tool"* | *"Retry: Read"*)
                out="$out"$'\n'"Your names for these tools: Write is write_file, Edit is edit_file, Read is read_file." ;;
        esac
        emit_deny "$out"
    fi

    [ -n "$out" ] && printf '%s\n' "$out" >&2
    return 0
}

assume_peer_taint() {
    local sid="$1" why="$2" step="${3:-}" tool="${4:-}" s="${HOME:-}/.himmel/peer-bridge" mark="" until=""
    [ -d "$s" ] && [ -f "${HOME:-}/.config/himmel/peer-bridge/hmac.key" ] || return 0
    case "$sid" in '' | *[!A-Za-z0-9-]*) printf 'antigravity-hook-adapter: %s; cannot mark invalid session id\n' "$why" >&2; return 0 ;; esac
    [ "${#sid}" -le 64 ] || { printf 'antigravity-hook-adapter: %s; cannot mark invalid session id\n' "$why" >&2; return 0; }
    mark="$sid"
    case "$step" in '' | *[!0-9]*) ;; *) mark="$sid.pending.agy-$step"; until=" until the record is read" ;; esac
    { [ -d "$s/taint" ] || mkdir -m 700 "$s/taint"; } 2>/dev/null
    if printf '%s' "$tool" > "$s/taint/$mark" 2>/dev/null; then
        printf 'antigravity-hook-adapter: %s; peer taint assumed for session %s%s\n' "$why" "$sid" "$until" >&2
    else
        printf 'antigravity-hook-adapter: %s; cannot write the peer taint mark for session %s\n' "$why" "$sid" >&2
    fi
}

STEP_NONCE="agy$$x${RANDOM}${RANDOM}"

step_lines() {
    local tr="$1" step="$2" art="$3" nok="$4" tailed="" f=""
    # read-sink-ok: the transcript path is the Antigravity hook payload's own transcriptPath, the file this hook has always tailed
    tailed="$(tail -c 524288 -- "$tr" 2>/dev/null)" || tailed="" # swallow-ok: both callers tested the file readable; an empty tail finds no record and the step stays held
    printf '%s\n' "$tailed"
    # shellcheck disable=SC2016
    if ! printf '%s\n' "$tailed" | jq -Rne --argjson s "$step" --argjson nok "$nok" '[inputs | fromjson? | select(type == "object" and .step_index == $s and (.status == "DONE" or .status == "ERROR") and has("content") and (.content != null or $nok))] | length > 0' >/dev/null 2>&1; then
        # shellcheck disable=SC2016
        jq -Rc --argjson s "$step" 'fromjson? | select(type == "object" and .step_index == $s)' < "$tr" 2>/dev/null
    fi
    case "$art" in
        /*)
            for f in "$art/.system_generated/tasks/task-$step.log" "$art/.system_generated/steps/$step/output.txt"; do
                [ -e "$f" ] || continue
                if [ -f "$f" ] && [ -r "$f" ] && jq -Rsc --arg k "$STEP_NONCE" '{($k): .}' < "$f" 2>/dev/null; then :; else printf '{"%s-unread":true}\n' "$STEP_NONCE"; fi
            done
            ;;
    esac
    return 0
}

# shellcheck disable=SC2016
STEP_JQ='def txt: if . == null then "" elif type == "string" then . else tojson end;
def collect($s; $nok; $k):
    [inputs | fromjson? | select(type == "object")] as $o
    | [$o[] | select(.step_index == $s and (.status == "DONE" or .status == "ERROR") and has("content") and (.content != null or $nok))] as $fin
    | [$o[] | select(.step_index == $s and .status == "RUNNING")] as $run
    | [$o[] | select(keys == [$k]) | .[$k] | select(type == "string")] as $files
    | any($o[]; keys == [$k + "-unread"]) as $unread
    | if $s == null or $unread then {found: false}
      elif ($fin | length) > 0 then {found: true, text: ([$fin[] | .content | txt] + [$run[] | .content | txt] + $files | join("\n"))}
      elif ($run | length) > 0 and ($files | length) > 0 then {found: true, text: ([$run[] | .content | txt] + $files | join("\n"))}
      else {found: false} end;
'

resolve_deferred_taint() {
    local s="${HOME:-}/.himmel/peer-bridge" sid="$P_SID" tr="$P_TR" f="" step="" payload="" captured="" art="$P_ART" nok=false
    [ -d "$s/taint" ] || return 0
    case "$sid" in '' | *[!A-Za-z0-9-]*) return 0 ;; esac
    [ "${#sid}" -le 64 ] || return 0
    [ -f "$tr" ] && [ -r "$tr" ] || return 0 # fail-open-ok: an unreadable transcript leaves the pending mark in place, so the session stays held
    for f in "$s/taint/$sid".pending.agy-*; do
        [ -e "$f" ] || continue
        step="${f##*.pending.agy-}"
        case "$step" in '' | *[!0-9]*) continue ;; esac
        nok=false
        case "$(cat -- "$f" 2>/dev/null)" in update_steps | exit_plan_mode | ask_question | send_message) nok=true ;; esac # swallow-ok: an unreadable mark reads as no tool, which keeps the null-content hold
        # shellcheck disable=SC2016
        payload="$(step_lines "$tr" "$step" "$art" "$nok" | jq -nRc --argjson s "$step" --arg sid "$sid" --arg k "$STEP_NONCE" --argjson nok "$nok" "$STEP_JQ"'
            collect($s; $nok; $k) | select(.found)
            | {session_id: $sid, hook_event_name: "PostToolUse", tool_name: "transcript", tool_input: {},
               tool_response: {stdout: .text, error: ""}}')" || continue
        [ -n "$payload" ] || continue
        [ -f "$PRIMARY_ROOT/scripts/hooks/peer-taint-mark.sh" ] || continue
        if program_silent "$payload" peer-taint-mark.sh detect-token-in-output.sh; then
            rm -f -- "$f"
            continue
        fi
        captured="$( { printf '%s' "$payload" | run_node_launcher --chain "$PRIMARY_ROOT/scripts/hooks/peer-taint-mark.sh" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
        if [ -n "${captured%EXIT:*}" ]; then printf '%s\n' "${captured%EXIT:*}" >&2; fi
        [ "${captured##*EXIT:}" = 0 ] && rm -f -- "$f"
        run_chain_with_payload post "$payload" detect-token-in-output.sh
    done
    return 0
}

sweep_new_rows() {
    local LC_ALL=C
    local s="${HOME:-}/.himmel/peer-bridge" sid="$P_SID" tr="$P_TR" st="" cur="" off=0 size=0 len=0 chunk="" complete="" used=0 payload="" captured="" saved=0
    [ -d "$s" ] && [ -f "${HOME:-}/.config/himmel/peer-bridge/hmac.key" ] || return 0
    case "$sid" in '' | *[!A-Za-z0-9-]*) return 0 ;; esac
    [ "${#sid}" -le 64 ] || return 0
    [ -n "$tr" ] || return 0
    [ -e "$tr" ] || return 0 # fail-open-ok: a transcript not yet written holds no rows, and the step's own mark covers its record
    if ! { [ -f "$tr" ] && [ -r "$tr" ]; }; then
        assume_peer_taint "$sid" "the transcript '$tr' exists but cannot be read for a scan" ""
        return 0
    fi
    st="$s/scanned/$sid"
    if [ -f "$st" ]; then cur="$(cat -- "$st")" || cur=""; fi # fail-open-ok: an unreadable position restarts the sweep at the file head, the scanning side
    off=0
    if [ "${cur#* }" = "$tr" ]; then off="${cur%% *}"; fi
    case "$off" in '' | *[!0-9]*) off=0 ;; esac
    # read-sink-ok: the payload's own transcriptPath, sized only after the readable-file test above
    size="$(wc -c < "$tr")" || { assume_peer_taint "$sid" "the size of the transcript '$tr' could not be read for a scan" ""; return 0; }
    size="${size//[!0-9]/}"
    [ -n "$size" ] || return 0
    [ "$off" -le "$size" ] || off=0
    saved="$off"
    while [ "$off" -lt "$size" ]; do
        len=$((size - off))
        if [ "$len" -gt 8388608 ]; then len=8388608; fi
        # read-sink-ok: the payload's own transcriptPath, read only after the readable-file test above
        chunk="$(tail -c +$((off + 1)) -- "$tr" | head -c "$len"; printf x)"
        chunk="${chunk%x}"
        case "$chunk" in
            *$'\n'*) ;;
            *)
                if [ "$len" -lt $((size - off)) ]; then
                    # read-sink-ok: the payload's own transcriptPath, read only after the readable-file test above
                    chunk="$(tail -c +$((off + 1)) -- "$tr" | head -c $((size - off)); printf x)"
                    chunk="${chunk%x}"
                fi
                ;;
        esac
        case "$chunk" in *$'\n'*) ;; *) break ;; esac
        complete="${chunk%$'\n'*}"
        used=$((${#complete} + 1))
        # shellcheck disable=SC2016
        payload="$(printf '%s\n' "$complete" | jq -nRc --arg sid "$sid" '
            [inputs | fromjson? | select(type == "object" and .content != null and .type != "USER_INPUT" and .type != "PLANNER_RESPONSE")
             | .content | if type == "string" then . else tojson end] as $t
            | if ($t | length) > 0 then
                {session_id: $sid, hook_event_name: "PostToolUse", tool_name: "transcript", tool_input: {},
                 tool_response: {stdout: ($t | join("\n")), error: ""}}
              else empty end')" || { assume_peer_taint "$sid" "the transcript rows after byte $off could not be read for a scan" ""; return 0; }
        if [ -n "$payload" ]; then
            [ -f "$PRIMARY_ROOT/scripts/hooks/peer-taint-mark.sh" ] || return 0
            if program_silent "$payload" peer-taint-mark.sh detect-token-in-output.sh; then
                off=$((off + used))
                continue
            fi
            captured="$( { printf '%s' "$payload" | run_node_launcher --chain "$PRIMARY_ROOT/scripts/hooks/peer-taint-mark.sh" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
            if [ -n "${captured%EXIT:*}" ]; then printf '%s\n' "${captured%EXIT:*}" >&2; fi
            if [ "${captured##*EXIT:}" != 0 ]; then
                assume_peer_taint "$sid" "the peer-text marker failed on the transcript rows after byte $off" ""
                return 0
            fi
            run_chain_with_payload post "$payload" detect-token-in-output.sh
        fi
        off=$((off + used))
    done
    [ "$off" -gt "$saved" ] || return 0
    { [ -d "$s/scanned" ] || mkdir -m 700 "$s/scanned"; } 2>/dev/null
    cur=""
    saved=0
    if [ -f "$st" ]; then cur="$(cat -- "$st")" || cur=""; fi # fail-open-ok: an unreadable position is overwritten by the newer one
    if [ "${cur#* }" = "$tr" ]; then saved="${cur%% *}"; fi
    case "$saved" in '' | *[!0-9]*) saved=0 ;; esac
    if [ "$off" -gt "$saved" ]; then
        printf '%s %s' "$off" "$tr" > "$st.$$" 2>/dev/null && mv -f -- "$st.$$" "$st" 2>/dev/null || printf 'antigravity-hook-adapter: could not record the sweep position for session %s\n' "$sid" >&2
    fi
    return 0
}

run_post_markers() {
    local tool="$1" mapped="" why="" payload="" built="" found="" compact="" sid="$P_SID" tr="$P_TR" step="$P_STEP" art="$P_ART" nok=false
    mapped="$tool"
    case "$tool" in update_steps | exit_plan_mode | ask_question | send_message) nok=true ;; esac
    [ "$tool" != "run_command" ] || mapped=Bash
    [ "$tool" != "read_file" ] || mapped=Read
    compact="$(printf '%s' "$INPUT" | jq -c .)" || return 0
    # shellcheck disable=SC2016
    built="$({ printf '%s\n' "$compact"; if [ -n "$step" ] && [ -f "$tr" ] && [ -r "$tr" ]; then step_lines "$tr" "$step" "$art" "$nok"; fi; } | jq -Rc --arg mt "$mapped" --arg k "$STEP_NONCE" --argjson nok "$nok" "$STEP_JQ"'
        fromjson as $in
        | ($in.stepIdx | if type == "number" then . else null end) as $s
        | collect($s; $nok; $k) as $c
        | ($in.toolCall.args // {}) as $a
        | (if $mt == "Bash" then {command: ($a.CommandLine // "")}
           elif $mt == "Read" then {file_path: ($a.Path // "")}
           else $a end) as $ti
        | $c.found, {
            session_id: ($in.conversationId // ""),
            hook_event_name: "PostToolUse",
            tool_use_id: ($in.toolCall.id // ""),
            tool_name: $mt,
            tool_input: $ti,
            tool_response: {stdout: ($c.text // ""), error: ($in.error // "")},
            cwd: ($in.cwd // ""),
            transcript_path: ($in.transcriptPath // "")
          }')" || { printf 'antigravity-hook-adapter: failed to translate the PostToolUse payload\n' >&2; return 0; }
    found="${built%%$'\n'*}"
    payload="${built#*$'\n'}"
    if [ "$found" != "true" ]; then
        why="no finished transcript record for this step in '$tr' (file missing or unreadable, no record, or the record is still running with no task log or output file to read)"
    fi
    case "$tool" in
        edit_file | write_file) ;;
        *) if [ -z "$why" ] && program_silent "$payload" phi-read-mark.sh peer-taint-mark.sh detect-token-in-output.sh; then return 0; fi ;;
    esac
    run_chain_with_payload post "$payload" phi-read-mark.sh
    case "$tool" in
        edit_file | write_file) return 0 ;;
    esac
    if [ -n "$why" ]; then
        assume_peer_taint "$sid" "$why" "$step" "$tool"
        printf 'antigravity-hook-adapter: %s; the token-in-output scan did not run\n' "$why" >&2
        return 0
    fi
    run_chain_with_payload post "$payload" peer-taint-mark.sh
    run_chain_with_payload post "$payload" detect-token-in-output.sh
}

HOME_REAL=""
if [ -n "${HOME:-}" ]; then
    HOME_REAL="$(canon_path "$HOME")" || HOME_REAL=""
fi
T3_HOME_1=""
[ -n "$HOME_REAL" ] && { T3_HOME_1="$(canon_path "$HOME_REAL/.t3")" || T3_HOME_1=""; }
T3_HOME_2=""
if [ -n "${T3CODE_HOME:-}" ]; then
    T3_HOME_2="$(canon_path "$T3CODE_HOME")" || T3_HOME_2=""
fi

place_artifact() {
    ARTIFACT_REAL="" ARTIFACT_HEX="" OWN_WORKTREES_REAL=""
    local raw="${ARTIFACT_DIR%/}" mark="/userdata/providers/antigravity/"
    local pfx="" rest="" hex="" tail="" pfx_real="" home_real="" t3h="" matched="" p="" real=""
    case "$raw" in
        /*) ;;
        *) return 0 ;;
    esac
    case "$raw/" in
        *//*|*/./*|*/../*) return 0 ;;
    esac
    case "$raw" in
        *"$mark"*) ;;
        *) return 0 ;;
    esac
    rest="${raw##*"$mark"}"
    pfx="${raw%"$mark"*}${mark%/}"
    hex="${rest%%/*}"
    tail="${rest#"$hex"}"
    case "$hex" in
        *[!0-9a-f]*) return 0 ;;
    esac
    [ "${#hex}" -eq 64 ] || return 0
    case "$tail" in
        /antigravity-acp/brain/?*) ;;
        *) return 0 ;;
    esac
    pfx_real="$(canon_path "$pfx")" || return 0
    for t3h in "$T3_HOME_1" "$T3_HOME_2"; do
        [ -n "$t3h" ] || continue
        home_real="$(canon_path "$t3h/userdata/providers/antigravity")" || continue
        [ "$pfx_real" != "$home_real" ] || matched=1
    done
    [ -n "$matched" ] || return 0
    p="$raw"
    while [ "$p" != "$pfx" ]; do
        [ ! -L "$p" ] || return 0
        p="${p%/*}"
    done
    real="$(canon_path "$raw")" || return 0
    case "$real" in
        "$pfx_real/$hex/antigravity-acp/brain/"*)
            ARTIFACT_REAL="$real"
            ARTIFACT_HEX="$hex"
            OWN_WORKTREES_REAL="$pfx_real/$hex/antigravity-acp/worktrees"
            ;;
    esac
    return 0
}
is_wt_cid() {
    local re='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    [[ "$1" =~ $re ]]
}
in_own_worktree() {
    local real_lc="$1" raw="${2:-}" own_lc="" cid=""
    [ -n "$OWN_WORKTREES_REAL" ] || return 1
    case "$raw/" in */../*) return 1 ;; esac
    own_lc="$(lower_str "$OWN_WORKTREES_REAL")"
    case "$real_lc" in
        "$own_lc"/*) ;;
        *) return 1 ;;
    esac
    cid="${real_lc#"$own_lc"/}"
    cid="${cid%%/*}"
    is_wt_cid "$cid"
}
STRIPPED=""
strip_own_worktrees() {
    local rest="$1" out="" pfx="" cid="" nxt="" tok=""
    STRIPPED="$rest"
    [ -n "$OWN_WORKTREES_REAL" ] || return 0
    pfx="$(lower_str "$OWN_WORKTREES_REAL")/"
    while :; do
        case "$rest" in *"$pfx"*) ;; *) break ;; esac
        out="$out${rest%%"$pfx"*}"
        rest="${rest#*"$pfx"}"
        cid="${rest:0:36}"
        nxt="${rest:36:1}"
        if is_wt_cid "$cid"; then
            tok="${rest:36}"
            tok="${tok%%[[:space:];|&<>()]*}"
            case "$tok/" in
                */../*) ;;
                *)
                    case "$nxt" in
                        ''|/|' '|$'\t'|';'|'|'|'&'|'<'|'>'|'('|')')
                            out="${out}__own_worktree__"
                            rest="${rest:36}"
                            continue
                            ;;
                    esac
                    ;;
            esac
        fi
        out="$out$pfx"
    done
    STRIPPED="$out$rest"
}
is_under_dir() {
    local target="$1" root="$2"
    [ -n "$root" ] || return 1
    case "$target" in
        "$root"|"$root"/*) return 0 ;;
        *) return 1 ;;
    esac
}

IS_HIMMEL_WORKSPACE=1
AGY_PROFILE=""
artifact_profile() {
    local p="" sum=""
    AGY_PROFILE=""
    [ -n "$ARTIFACT_HEX" ] || return 0
    for p in chief worker; do
        if command -v sha256sum >/dev/null 2>&1; then
            sum="$(printf '%s' "antigravity_$p" | sha256sum)"
        elif command -v shasum >/dev/null 2>&1; then
            sum="$(printf '%s' "antigravity_$p" | shasum -a 256)"
        else
            return 1
        fi
        if [ "${sum%% *}" = "$ARTIFACT_HEX" ]; then
            AGY_PROFILE="$p"
            return 0
        fi
    done
    return 0
}

himmel_dir() {
    local d="$1" root=""
    for root in "$WS_PRIMARY_REAL" "$WS_LUNA_1" "$WS_LUNA_2"; do
        is_under_dir "$d" "$root" && return 0
    done
    [ "$HS_LOADED" = 1 ] || return 0
    [ "$(himmel_scope "$d" "$PRIMARY_ROOT")" != out ]
}

detect_workspace() {
    local wsp="" d="" real="" h=""
    IS_HIMMEL_WORKSPACE=1
    artifact_profile || return 0
    case "$AGY_PROFILE" in chief | worker) return 0 ;; esac
    [ "${HIMMEL_CONSOLE:-}" != 1 ] || return 0
    [ -z "${HIMMEL_SESSION_CLASS:-}" ] || return 0
    command -v git >/dev/null 2>&1 || return 0
    case "$AGENT_CWD" in /*) ;; *) return 0 ;; esac
    case "$AGENT_CWD" in *[[:cntrl:]]*) return 0 ;; esac
    # shellcheck disable=SC2016
    wsp="$(printf '%s' "$INPUT" | jq -r 'if has("workspacePaths") and .workspacePaths != null then (.workspacePaths | if type == "array" and all(.[]; type == "string" and length > 0 and (explode | any(. < 32) | not)) then .[] else error("shape") end) else empty end')" || return 0
    WS_PRIMARY_REAL="$(canon_path "$PRIMARY_ROOT")" || return 0
    WS_LUNA_1="" WS_LUNA_2=""
    if [ -n "${HANDOVER_DIR:-}" ]; then
        h="$(canon_path "$HANDOVER_DIR")" || return 0
        [ "${h##*/}" != handovers ] || h="${h%/*}"
        WS_LUNA_1="${h:-/}"
    fi
    if [ -n "$HOME_REAL" ] && [ -d "$HOME_REAL/Documents/luna/handovers" ]; then
        WS_LUNA_2="$(canon_path "$HOME_REAL/Documents/luna")" || return 0
    fi
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        case "$d" in /*) ;; *) return 0 ;; esac
        real="$(canon_path "$d")" || return 0
        himmel_dir "${real:-/}" && return 0
    done <<EOF
$AGENT_CWD
$wsp
EOF
    IS_HIMMEL_WORKSPACE=0
}

himmel_target() {
    local raw="$1" full="" p=""
    case "$raw" in
        /*) full="$raw" ;;
        \~/*) full="${HOME:-}/${raw#\~/}" ;;
        *) full="$AGENT_CWD/$raw" ;;
    esac
    p="$(canon_path "$full")" || return 0
    while [ -n "$p" ] && [ ! -d "$p" ]; do p="${p%/*}"; done
    himmel_dir "${p:-/}"
}

cmd_targets_himmel() {
    local c="${1//[\"\'\\]/}" tk="" seen=$'\n' prev="" cand="" b="" moved=""
    local -a bases=("$AGENT_CWD") cands=()
    c="${c//[;&|<>=()]/ }"
    c="${c//\`/ }"
    set -f
    for tk in $c; do
        case "$tk" in -[A-Za-z]/* | -[A-Za-z].* | -[A-Za-z]\~*) tk="${tk:2}" ;; esac
        case "$tk" in
            \$HOME/*) tk="${HOME:-}/${tk#\$HOME/}" ;;
            \$\{HOME\}/*) tk="${HOME:-}/${tk#\$\{HOME\}/}" ;;
        esac
        case "$tk" in
            /* | \~*) cands=("$tk") ;;
            *)
                cands=()
                for b in "${bases[@]}"; do cands+=("$b/$tk"); done
                ;;
        esac
        moved=""
        case "$tk" in */* | ..) moved=1 ;; esac
        for cand in "${cands[@]}"; do
            if [ -d "$cand" ] || [ -L "$cand" ]; then moved=1; fi
        done
        if [ -z "$moved" ]; then
            prev="$tk"
            continue
        fi
        case "$prev" in
            cd | pushd | -C)
                for cand in "${cands[@]}"; do
                    while [ "${cand%/.}" != "$cand" ]; do cand="${cand%/.}"; done
                    for b in "${bases[@]}"; do [ "$b" != "$cand" ] || continue 2; done
                    bases+=("$cand")
                done
                ;;
        esac
        [ "${#bases[@]}" -le 16 ] || { set +f; return 0; }
        prev=""
        for cand in "${cands[@]}"; do
            case "$seen" in *$'\n'"$cand"$'\n'*) continue ;; esac
            seen="$seen$cand"$'\n'
            if himmel_target "$cand"; then
                set +f
                return 0
            fi
        done
    done
    set +f
    return 1
}

in_user_agent_dirs() {
    local home_lc
    [ -n "$HOME_REAL" ] || return 0
    home_lc="$(lower_str "$HOME_REAL")"
    is_under_dir "$1" "$home_lc/.agents" || is_under_dir "$1" "$home_lc/.gemini"
}

AGY_PATH_WORDS='
import shlex, sys
lex = shlex.shlex(sys.argv[1], posix=True, punctuation_chars=True)
lex.whitespace_split = True
lex.commenters = ""
for word in lex:
    low = word.lower()
    if low in ("cd", "pushd", "eval", "source"):
        sys.exit(1)
    named = ".agents" in low or ".gemini" in low
    if any(c.isspace() for c in word):
        if named or "/" in word:
            sys.exit(1)
    elif named:
        print(word)
        if "=" in word:
            print(word.split("=", 1)[1])
        if word.startswith("-"):
            print(word[2:])
'
project_agent_refs_only() {
    local cmd="$1" c="" top="" top_lc="" home_lc="" tk="" real="" real_lc="" words=""
    [ "$IS_HIMMEL_WORKSPACE" = 0 ] && [ -n "$HOME_REAL" ] || return 1
    case "$cmd" in *[\$\`\~*?[\{\\]*) return 1 ;; esac
    c="$(lower_str "${cmd//[\"\']/}")"
    case "$c" in *expanduser* | *homedir* | *.home\(* | *environ* | *getenv*) return 1 ;; esac
    top="$(git -C "$AGENT_CWD" rev-parse --show-toplevel 2>/dev/null)" || return 1
    top="$(canon_path "$top")" || return 1
    [ -n "$top" ] || return 1
    top_lc="$(lower_str "$top")"
    home_lc="$(lower_str "$HOME_REAL")"
    ! is_under_dir "$home_lc" "$top_lc" && ! in_user_agent_dirs "$top_lc" || return 1
    words="$(python3 -I -c "$AGY_PATH_WORDS" "$cmd" 2>/dev/null)" || return 1
    while IFS= read -r tk; do
        [ -n "$tk" ] || continue
        case "$tk" in /*) real="$tk" ;; *) real="$AGENT_CWD/$tk" ;; esac
        real="$(canon_path "$real")" || return 1
        real_lc="$(lower_str "$real")"
        is_under_dir "$real_lc" "$top_lc" || return 1
    done <<<"$words"
    return 0
}

lifecycle_scope() {
    AGENT_CWD="$P_CWD" ARTIFACT_DIR="$P_ART"
    place_artifact
    detect_workspace
}

case "$HOOK_EVENT" in
    Stop)
        # shellcheck disable=SC2016
        STOP_PAYLOAD="$(printf '%s' "$INPUT" | jq -cn '
            input as $in | {
                hook_event_name: "Stop",
                session_id: ($in.conversationId // ""),
                cwd: ($in.cwd // ""),
                transcript_path: ($in.transcriptPath // "")
            }')" || exit 0
        STOP_TR="$(printf '%s' "$STOP_PAYLOAD" | jq -r '.transcript_path | strings')" || STOP_TR=""
        if [ -f "$STOP_TR" ] && [ -r "$STOP_TR" ]; then
            # shellcheck disable=SC2016
            STOP_REPLY="$(tail -c 1048576 "$STOP_TR" | jq -Rn '
                reduce (inputs | fromjson? | objects) as $r (""; if $r.type == "USER_INPUT" then ""
                    elif $r.type == "PLANNER_RESPONSE" and ($r.content | type) == "string" and $r.content != "" then $r.content else . end)')" || STOP_REPLY='""'
            ASK_PAYLOAD="$(printf '%s' "$STOP_PAYLOAD" | jq -c --argjson m "$STOP_REPLY" '.last_assistant_message = $m')" \
                && run_chain_with_payload lifecycle "$ASK_PAYLOAD" stop-chief-ask-mirror.sh
        fi
        run_chain_with_payload lifecycle "$STOP_PAYLOAD" end-session-wiki.sh
        exit 0
        ;;
    SessionStart)
        find "$_dd_dir" -mindepth 1 -maxdepth 1 -mmin +1440 -exec rmdir {} + 2>/dev/null
        # shellcheck disable=SC2016
        SS_PAYLOAD="$(printf '%s' "$INPUT" | jq -cn '
            input as $in | {
                hook_event_name: "SessionStart",
                session_id: ($in.conversationId // ""),
                cwd: ($in.cwd // ""),
                transcript_path: ($in.transcriptPath // ""),
                source: "startup"
            }')" || exit 0
        lifecycle_scope
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ]; then
            run_chain_with_payload lifecycle "$SS_PAYLOAD" \
                record-hook-integrity.sh \
                record-primary-baseline.sh \
                peer-taint-resume.sh
            exit 0
        fi
        run_chain_with_payload lifecycle "$SS_PAYLOAD" \
            record-hook-integrity.sh \
            record-primary-baseline.sh \
            peer-taint-resume.sh
        run_chain_with_payload note "$SS_PAYLOAD" \
            check-update-available.sh \
            inject-initiative.sh \
            qmd-staleness-notice.sh
        exit 0
        ;;
    PostToolUse)
        resolve_deferred_taint
        [ -z "$P_TOOL" ] || run_post_markers "$P_TOOL"
        printf '{}\n'
        exit 0
        ;;
    PreToolUse)
        resolve_deferred_taint
        sweep_new_rows
        ;;
    *)
        emit_deny "antigravity-hook-adapter: unsupported hookEventName '$HOOK_EVENT' — fail closed"
        ;;
esac

[ "$P_META" = 1 ] || emit_deny "antigravity-hook-adapter: missing or malformed toolCall metadata — fail closed"

place_artifact
export HIMMEL_ANTIGRAVITY_ARTIFACT_DIR="$ARTIFACT_REAL"
detect_workspace


SCOPE_GUARD_READY=0 SCOPE_GUARD_FILES="" SCOPE_GUARD_DIRS=""
scope_guard_paths() {
    [ "$SCOPE_GUARD_READY" = 1 ] && return 0
    SCOPE_GUARD_READY=1
    local nl=$'\n' h="${HOME:-}" d="" canonical="" c="" n="" f="" p="" top="" dirs=""
    [ -n "$h" ] && dirs="$h/.config/claude-codex$nl$h/.config/claude-glm$nl"
    [ -n "${CLAUDE_GLM_CONFIG_DIR:-}" ] && dirs="$dirs$CLAUDE_GLM_CONFIG_DIR$nl"
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        if canonical="$(canon_path "$d")"; then canonical="${canonical:-/}"; fi
        for c in "${d%/}" "$canonical"; do
            [ -n "$c" ] || continue
            SCOPE_GUARD_DIRS="$SCOPE_GUARD_DIRS$c$nl"
            for n in phi-roots egress-denylist; do
                SCOPE_GUARD_FILES="$SCOPE_GUARD_FILES${c%/}/$n$nl"
                f="$(canon_path "${c%/}/$n")" && SCOPE_GUARD_FILES="$SCOPE_GUARD_FILES${f:-/}$nl"
            done
            for top in "${h%/}" "$HOME_REAL"; do
                [ -n "$top" ] || continue
                p="$c"
                while p="${p%/*}"; [ -n "$p" ] && [ "$p" != "$top" ] && is_under_dir "$p" "$top"; do
                    SCOPE_GUARD_DIRS="$SCOPE_GUARD_DIRS$p$nl"
                done
            done
        done
    done <<<"$dirs"
    lower_to_low "$SCOPE_GUARD_FILES"; SCOPE_GUARD_FILES="$nl$LOW$nl"
    lower_to_low "$SCOPE_GUARD_DIRS"; SCOPE_GUARD_DIRS="$nl$LOW$nl"
}

check_self_protect_scope() {
    local full="$1" real="$2" real_lc="$3" full_lc="$3" nl=$'\n' cand=""
    [ "$full" = "$real" ] || { lower_to_low "${full%/}"; full_lc="$LOW"; }
    for cand in "$real_lc" "$full_lc"; do
        case "${cand##*/}" in
            .salus|.salus-profile)
                emit_deny "antigravity-hook-adapter: self-protect denies modifying a salus scope marker (${real:-$full}; use read_file to inspect)"
                ;;
        esac
    done
    scope_guard_paths
    for cand in "${real_lc:-/}" "$full_lc"; do
        [ -n "$cand" ] || continue
        case "$SCOPE_GUARD_FILES$SCOPE_GUARD_DIRS" in
            *"$nl$cand$nl"*)
                emit_deny "antigravity-hook-adapter: self-protect denies modifying a PHI root list or its directory (${real:-$full}; use read_file to inspect)"
                ;;
        esac
    done
    return 0
}

check_self_protect_path() {
    local raw="$1" full="$1" real="" real_lc=""
    [ -n "$raw" ] || emit_deny "antigravity-hook-adapter: empty file path — fail closed"
    case "$raw" in
        /*) full="$raw" ;;
        \~/*) full="${HOME:-}/""${raw#\~/}" ;;
        *)
            [ -n "$AGENT_CWD" ] || emit_deny "antigravity-hook-adapter: relative path '$raw' with empty cwd — fail closed"
            full="$AGENT_CWD/$raw"
            ;;
    esac
    if [ $# -ge 2 ]; then
        real="$2"
    else
        real="$(canon_path "$full")" || emit_deny "antigravity-hook-adapter: cannot canonicalize path '$raw' — fail closed"
    fi
    lower_to_low "$real"; real_lc="$LOW"
    check_self_protect_scope "$full" "$real" "$real_lc"

    case "$real_lc" in
        */.agents|*/.agents/*)
            if [ "$IS_HIMMEL_WORKSPACE" != 0 ] || in_user_agent_dirs "$real_lc" || himmel_target "$real"; then
                emit_deny "antigravity-hook-adapter: self-protect denies modifying .agents/** ($real)"
            fi
            ;;
    esac

    if [ -n "$HOME_REAL" ]; then
        local home_lc
        lower_to_low "$HOME_REAL"; home_lc="$LOW"
        if is_under_dir "$real_lc" "$home_lc/.gemini/config" || [ "$real_lc" = "$home_lc/.gemini/settings.json" ]; then
            emit_deny "antigravity-hook-adapter: self-protect denies modifying ~/.gemini/config ($real)"
        fi
    fi

    local t3h t3_lc art_lc=""
    [ -n "$ARTIFACT_REAL" ] && { lower_to_low "$ARTIFACT_REAL"; art_lc="$LOW"; }
    for t3h in "$T3_HOME_1" "$T3_HOME_2"; do
        [ -n "$t3h" ] || continue
        lower_to_low "$t3h"; t3_lc="$LOW/userdata/providers/antigravity"
        if is_under_dir "$real_lc" "$t3_lc"; then
            if [ -n "$art_lc" ] && is_under_dir "$real_lc" "$art_lc"; then
                return 0
            fi
            in_own_worktree "$real_lc" "$full" && return 0
            emit_deny "antigravity-hook-adapter: self-protect denies modifying T3 Antigravity provider home outside artifactDirectoryPath ($real)"
        fi
    done
    return 0
}

CANON_MANY_PY='
import os, pathlib, sys
for path in sys.argv[1:]:
    sys.stdout.buffer.write(os.fsencode(pathlib.Path(path).resolve(strict=False).as_posix()) + b"\0")
'
canon_part() {
    if gnu_canon -z -- "$@"; then printf 'whole\0'; return 0; fi
    if gnu_canon -- / >/dev/null; then return 1; fi
    printf 'again\0'
    python3 -I -c "$CANON_MANY_PY" "$@" 2>/dev/null && printf 'whole\0'
}

CANON_REALS=()
canon_many() {
    local one="" i=0
    local -a part=() got=()
    CANON_REALS=()
    while [ "$i" -lt "$#" ]; do
        part=("${@:$((i + 1)):2000}")
        i=$((i + 2000))
        got=()
        while IFS= read -r -d '' one; do
            case "$one" in
                again) got=() ;;
                *)
                    while [ "${one%$'\n'}" != "$one" ]; do one="${one%$'\n'}"; done
                    got+=("$one")
                    ;;
            esac
        done < <(canon_part "${part[@]}")
        [ "${#got[@]}" -eq $((${#part[@]} + 1)) ] && [ "${got[${#part[@]}]}" = whole ] || return 1
        unset "got[${#part[@]}]"
        for one in "${got[@]}"; do
            [ -n "$one" ] || return 1
            CANON_REALS+=("${one%/}")
        done
    done
}

check_self_protect_cmd() {
    local cmd="$1" c="" raw_c=""
    raw_c="${cmd//[\"\'\\]/}"
    c="$(lower_str "$raw_c")"

    case "$c" in
        *antigravity-oauth-token*)
            emit_deny "antigravity-hook-adapter: self-protect denies accessing antigravity-oauth-token"
            ;;
    esac

    local protected_ref=""
    case "$c" in
        *.agents*) project_agent_refs_only "$cmd" || protected_ref='.agents' ;;
        *.gemini*) project_agent_refs_only "$cmd" || protected_ref='.gemini' ;;
    esac
    case "${protected_ref:-none}:$c" in
        none:*userdata/providers/antigravity*)
            if [ -n "$ARTIFACT_REAL" ]; then
                local art_lc stripped
                art_lc="$(lower_str "$ARTIFACT_REAL")"
                stripped="${c//"$art_lc"/__artifact_dir__}"
                strip_own_worktrees "$stripped"
                stripped="$STRIPPED"
                case "$stripped" in
                    *userdata/providers/antigravity*) protected_ref='userdata/providers/antigravity' ;;
                esac
            else
                protected_ref='userdata/providers/antigravity'
            fi
            ;;
    esac

    if [ -n "$protected_ref" ]; then
        emit_deny "antigravity-hook-adapter: self-protect denies run_command referencing $protected_ref (use read_file to inspect)"
    fi

    local toks tk full seen=$'\n' i=0
    local -a words=() fulls=()
    toks="${raw_c//[;&|<>=()]/ }"
    toks="${toks//\`/ }"
    set -f
    for tk in $toks; do
        case "$tk" in
            \~|\$HOME|\$\{HOME\}) continue ;;
            \$HOME/*) tk="${HOME:-}/${tk#\$HOME/}" ;;
            \$\{HOME\}/*) tk="${HOME:-}/${tk#\$\{HOME\}/}" ;;
            \~/*|/*) ;;
            *) [ -n "$AGENT_CWD" ] || continue ;;
        esac
        case "$seen" in *$'\n'"$tk"$'\n'*) continue ;; esac
        seen="$seen$tk"$'\n'
        case "$tk" in
            /*) full="$tk" ;;
            \~/*) full="${HOME:-}/${tk#\~/}" ;;
            *) full="$AGENT_CWD/$tk" ;;
        esac
        words+=("$tk")
        fulls+=("$full")
    done
    set +f
    [ "${#words[@]}" -gt 0 ] || return 0
    if canon_many "${fulls[@]}"; then
        for tk in "${words[@]}"; do
            check_self_protect_path "$tk" "${CANON_REALS[$i]}"
            i=$((i + 1))
        done
    else
        for tk in "${words[@]}"; do check_self_protect_path "$tk"; done
    fi
    return 0
}

build_claude_payload() {
    local mapped_tool="$1" mode="$2" cinst="antigravity"
    [ -z "${SESSION_PROFILE:-}" ] || cinst="antigravity_$SESSION_PROFILE"
    # shellcheck disable=SC2016
    printf '%s' "$INPUT" | jq -cn --arg mt "$mapped_tool" --arg mode "$mode" --arg ci "$cinst" '
        input as $in
        | ($in.toolCall.args // {}) as $a
        | (if $mode == "bash" then {command: ($a.CommandLine // "")}
           elif $mode == "file" then
             ([$a.StartLine, $a.EndLine] | map(if type == "number" and . >= 1 and . == floor then floor else null end)) as [$first, $last]
             | {file_path: ($a.Path // "")}
             + (if $mt == "Read" and $first != null then {offset: $first} else {} end)
             + (if $mt == "Read" and $last != null and $last >= ($first // 1) then {limit: ($last - ($first // 1) + 1)} else {} end)
           elif $mode == "lazy" then ($a.Arguments // {})
           else $a end) as $ti
        | {
            session_id: ($in.conversationId // ""),
            hook_event_name: "PreToolUse",
            tool_use_id: ($in.toolCall.id // ""),
            tool_name: $mt,
            tool_input: $ti,
            cwd: ($in.cwd // ""),
            caller_model: ($in.modelName // ""),
            caller_harness: "antigravity",
            caller_instance: $ci,
            workspace_paths: (if $in | has("workspacePaths") then $in.workspacePaths else [] end),
            transcript_path: ($in.transcriptPath // "")
          }'
}

mcp_allowed_set() {
    LANE_SET="" DECLARED_SET="" SESSION_PROFILE=""
    local doc="" lane="" declared="" profiles="" prof="" p="" sum=""
    doc="$(cat "$PRIMARY_ROOT/scripts/t3/antigravity-profiles.json")" || return 1
    printf '%s' "$doc" | jq -se '
        def server_name: type == "string" and test("\\A[A-Za-z0-9.-]+\\z");
        length == 1 and (.[0]
            | (.profiles | type == "object")
              and (.laneMcpServers | type == "array" and all(.[]; server_name))
              and all(.profiles | to_entries[];
                  (.key | test("\\A[A-Za-z0-9._-]+\\z"))
                  and (.value
                      | (if has("mcpServers") then (.mcpServers | type == "object" and all(.[]; type == "object")) else true end)
                        and (if has("optionalMcpServers") then (.optionalMcpServers | type == "array" and all(.[]; type == "string")) else true end)
                        and (if has("catalogMcpServers") then (.catalogMcpServers | type == "array" and all(.[]; server_name)) else true end))))
    ' >/dev/null 2>&1 || return 1
    lane="$(printf '%s' "$doc" | jq -r '.laneMcpServers | join(" ")')" || return 1
    if [ -n "$ARTIFACT_HEX" ]; then
        profiles="$(printf '%s' "$doc" | jq -r '.profiles | keys[]')" || return 1
        for p in $profiles; do
            sum=""
            if command -v sha256sum >/dev/null 2>&1; then
                sum="$(printf '%s' "antigravity_$p" | sha256sum)"
            elif command -v shasum >/dev/null 2>&1; then
                sum="$(printf '%s' "antigravity_$p" | shasum -a 256)"
            fi
            if [ "${sum%% *}" = "$ARTIFACT_HEX" ]; then
                prof="$p"
                break
            fi
        done
    fi
    if [ -n "$prof" ]; then
        declared="$(printf '%s' "$doc" | jq -r --arg p "$prof" '
            .profiles[$p]
            | [((.mcpServers // {}) | keys[]), ((.optionalMcpServers // [])[]), ((.catalogMcpServers // [])[])]
            | map(select(test("\\A[A-Za-z0-9.-]+\\z"))) | join(" ")')" || return 1
    fi
    LANE_SET="$lane" DECLARED_SET="$declared" SESSION_PROFILE="$prof"
}

run_mcp_gate() {
    local srv="$1" tool="$2" mode="$3" payload=""
    local -a chain=(block-agy-salus-egress.sh mcp-policy.sh)
    [ "$IS_HIMMEL_WORKSPACE" = 1 ] || chain=("${chain[0]}")
    [ -n "$srv" ] && [ -n "$tool" ] || emit_deny "antigravity-hook-adapter: malformed MCP tool name '$RAW_TOOL' — fail closed"
    case "$srv" in
        *[!A-Za-z0-9.-]*)
            emit_deny "antigravity-hook-adapter: invalid MCP server key '$srv' — fail closed"
            ;;
    esac
    case "$tool" in
        *[!A-Za-z0-9_.-]*)
            emit_deny "antigravity-hook-adapter: invalid MCP tool name '$tool' — fail closed"
            ;;
    esac
    if [ "$IS_HIMMEL_WORKSPACE" = 1 ]; then
        mcp_allowed_set || emit_deny "antigravity-hook-adapter: cannot read laneMcpServers and profiles from $PRIMARY_ROOT/scripts/t3/antigravity-profiles.json — fail closed"
        case " $LANE_SET " in
            *" $srv "*) ;;
            *)
                case " $DECLARED_SET " in
                    *" $srv "*) ;;
                    *)
                        emit_deny "antigravity-hook-adapter: MCP server '$srv' is not allowlisted on the Antigravity lane: it is not in laneMcpServers and profile '${SESSION_PROFILE:-none}' does not declare it in scripts/t3/antigravity-profiles.json"
                        ;;
                esac
                local class=""
                class="$(jq -r --arg s "$srv" --arg t "$tool" \
                    '.servers[$s] | select(type == "object" and .verdict == "allow") | .tools[$t] // empty' \
                    "$PRIMARY_ROOT/scripts/guardrails/mcp-policy.json")" || class=""
                case "$class" in
                    read|write) ;;
                    *)
                        emit_deny "antigravity-hook-adapter: $srv '$tool' is not a read or write tool in mcp-policy.json and is denied on the Antigravity lane"
                        ;;
                esac
                ;;
        esac
    fi
    payload="$(build_claude_payload "mcp__${srv}__${tool}" "$mode")" || emit_deny "antigravity-hook-adapter: failed to translate MCP payload"
    run_chain_with_payload gate "$payload" "${chain[@]}" peer-taint-gate.sh
}

case "$RAW_TOOL" in
    schedule)
        if agy_orch_on; then
            emit_deny "antigravity-hook-adapter: 'schedule' is denied on the Antigravity lane (unattended scheduling is disallowed)"
        fi
        PAYLOAD="$(build_claude_payload "$RAW_TOOL" raw)" || emit_deny "antigravity-hook-adapter: failed to translate $RAW_TOOL payload"
        run_chain_with_payload gate "$PAYLOAD" block-agy-salus-egress.sh peer-taint-gate.sh
        exit 0
        ;;
    swarm|run_workflow)
        if agy_orch_on; then
            emit_deny "antigravity-hook-adapter: '$RAW_TOOL' is denied on the Antigravity lane (parallel writers violate single-writer invariant)"
        fi
        PAYLOAD="$(build_claude_payload "$RAW_TOOL" raw)" || emit_deny "antigravity-hook-adapter: failed to translate $RAW_TOOL payload"
        run_chain_with_payload gate "$PAYLOAD" block-agy-salus-egress.sh peer-taint-gate.sh
        exit 0
        ;;
    define_subagent|manage_subagents)
        if agy_orch_on; then
            emit_deny "antigravity-hook-adapter: '$RAW_TOOL' is denied on the Antigravity lane (mutating the subagent registry is disallowed)"
        fi
        PAYLOAD="$(build_claude_payload "$RAW_TOOL" raw)" || emit_deny "antigravity-hook-adapter: failed to translate $RAW_TOOL payload"
        run_chain_with_payload gate "$PAYLOAD" block-agy-salus-egress.sh peer-taint-gate.sh
        exit 0
        ;;
    manage_task)
        if agy_orch_on; then
            MT_ACTION="$(printf '%s' "$INPUT" | jq -r '.toolCall.args | if type == "object" and (.Action | type == "string") and (.Action | IN("list", "status", "kill")) then .Action else "other" end')" || emit_deny "antigravity-hook-adapter: failed to parse manage_task Action — fail closed"
            case "$MT_ACTION" in
                list|status|kill) ;;
                *)
                    emit_deny "antigravity-hook-adapter: manage_task Action must be exactly list, status or kill; any other Action is denied on the Antigravity lane"
                    ;;
            esac
        fi
        PAYLOAD="$(build_claude_payload manage_task raw)" || emit_deny "antigravity-hook-adapter: failed to translate manage_task payload"
        run_chain_with_payload gate "$PAYLOAD" block-agy-salus-egress.sh peer-taint-gate.sh
        exit 0
        ;;
    run_command)
        CMD_LINE="$(printf '%s' "$INPUT" | jq -r '.toolCall.args.CommandLine // empty')" || emit_deny "antigravity-hook-adapter: failed to parse CommandLine — fail closed"
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ] && cmd_targets_himmel "$CMD_LINE"; then IS_HIMMEL_WORKSPACE=1; fi
        check_self_protect_cmd "$CMD_LINE"
        PAYLOAD="$(build_claude_payload Bash bash)" || emit_deny "antigravity-hook-adapter: failed to translate run_command payload"
        if printf '%s' "$INPUT" | jq -e '.toolCall.args | type == "object" and (keys - ["CommandLine", "WaitMsBeforeAsync", "NotificationTimeoutSeconds", "IsDaemon", "toolSummary"] == []) and (.IsDaemon == null or .IsDaemon == false)' >/dev/null 2>&1; then # t13b-ok: reads the tool flag to accept foreground calls only
            PAYLOAD="$(printf '%s' "$PAYLOAD" | jq -c '. + {himmel_lane: "antigravity"}')" && [ -n "$PAYLOAD" ] || emit_deny "antigravity-hook-adapter: failed to name the lane on the run_command payload — fail closed"
        fi
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ]; then
            run_chain_with_payload gate "$PAYLOAD" \
                block-antigravity-read-fence.sh \
                block-read-secrets.sh \
                block-agy-salus-egress.sh \
                block-destructive-commands.sh \
                block-docker-privesc.sh \
                block-infra-destroy.sh \
                peer-taint-gate.sh
            exit 0
        fi
        run_chain_with_payload gate "$PAYLOAD" \
            block-antigravity-read-fence.sh \
            block-read-secrets.sh \
            block-graphify-egress.sh \
            block-agy-salus-egress.sh \
            block-destructive-commands.sh \
            block-git-stash.sh \
            block-whole-disk-search.sh \
            block-docker-privesc.sh \
            block-infra-destroy.sh \
            peer-taint-gate.sh
        exit 0
        ;;
    read_file)
        READ_PATH="$(printf '%s' "$INPUT" | jq -r '.toolCall.args.Path // empty')" || emit_deny "antigravity-hook-adapter: failed to parse read_file Path — fail closed"
        [ -n "$READ_PATH" ] || emit_deny "antigravity-hook-adapter: empty read_file Path — fail closed"
        case "$(lower_str "$READ_PATH")" in
            *antigravity-oauth-token*)
                emit_deny "antigravity-hook-adapter: self-protect denies reading antigravity-oauth-token"
                ;;
        esac
        PAYLOAD="$(build_claude_payload Read file)" || emit_deny "antigravity-hook-adapter: failed to translate read_file payload"
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ]; then
            run_chain_with_payload gate "$PAYLOAD" \
                block-antigravity-read-fence.sh \
                block-read-secrets.sh \
                peer-taint-gate.sh
            exit 0
        fi
        run_chain_with_payload gate "$PAYLOAD" \
            block-antigravity-read-fence.sh \
            block-read-secrets.sh \
            peer-taint-gate.sh
        exit 0
        ;;
    edit_file)
        EDIT_PATH="$(printf '%s' "$INPUT" | jq -r '.toolCall.args.Path // empty')" || emit_deny "antigravity-hook-adapter: failed to parse edit_file Path — fail closed"
        check_self_protect_path "$EDIT_PATH"
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ] && himmel_target "$EDIT_PATH"; then IS_HIMMEL_WORKSPACE=1; fi
        PAYLOAD="$(build_claude_payload Edit file)" || emit_deny "antigravity-hook-adapter: failed to translate edit_file payload"
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ]; then
            run_chain_with_payload gate "$PAYLOAD" \
                peer-taint-gate.sh
            exit 0
        fi
        run_chain_with_payload gate "$PAYLOAD" \
            peer-taint-gate.sh
        exit 0
        ;;
    write_file)
        WRITE_PATH="$(printf '%s' "$INPUT" | jq -r '.toolCall.args.Path // empty')" || emit_deny "antigravity-hook-adapter: failed to parse write_file Path — fail closed"
        check_self_protect_path "$WRITE_PATH"
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ] && himmel_target "$WRITE_PATH"; then IS_HIMMEL_WORKSPACE=1; fi
        PAYLOAD="$(build_claude_payload Write file)" || emit_deny "antigravity-hook-adapter: failed to translate write_file payload"
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ]; then
            run_chain_with_payload gate "$PAYLOAD" \
                peer-taint-gate.sh
            exit 0
        fi
        run_chain_with_payload gate "$PAYLOAD" \
            peer-taint-gate.sh
        exit 0
        ;;
    invoke_subagent)
        # shellcheck disable=SC2016
        SUB_META="$(printf '%s' "$INPUT" | jq -r '
            .toolCall.args as $a
            | if ($a | type) != "object" then error("shape") else . end
            | ($a.TypeName | if . == "research" or . == "image-generator" then . else "other" end) as $t
            | ($a.Workspace | if . == null or . == "" then "default" elif type == "string" and IN("share", "branch", "inherit") then . else "unknown" end) as $w
            | @sh "SUB_TYPE=\($t) SUB_WS=\($w)"
        ' 2>/dev/null)" || emit_deny "antigravity-hook-adapter: malformed invoke_subagent args (want an object) — fail closed"
        SUB_TYPE="" SUB_WS=""
        eval "$SUB_META"
        if [ "$IS_HIMMEL_WORKSPACE" = 0 ]; then
            PAYLOAD="$(build_claude_payload Agent raw)" || emit_deny "antigravity-hook-adapter: failed to translate invoke_subagent payload"
            run_chain_with_payload gate "$PAYLOAD" block-agy-salus-egress.sh peer-taint-gate.sh
            exit 0
        fi
        PAYLOAD="$(build_claude_payload Agent raw)" || emit_deny "antigravity-hook-adapter: failed to translate invoke_subagent payload"
        if [ "$SUB_WS" = branch ]; then
            case "$AGENT_CWD" in
                /*) ;;
                *) emit_deny "antigravity-hook-adapter: invoke_subagent Workspace branch needs an absolute session folder to stay inside the guarded tree" ;;
            esac
            SUB_TOP="$(git -C "$AGENT_CWD" rev-parse --show-toplevel 2>/dev/null)" || SUB_TOP="" # swallow-ok: a non-git session folder is refused just below
            [ -n "$SUB_TOP" ] || emit_deny "antigravity-hook-adapter: invoke_subagent Workspace branch is refused: the session folder is not a git checkout, so its copy is outside the guarded tree"
            SUB_TOP="$(canon_path "$SUB_TOP")" || emit_deny "antigravity-hook-adapter: cannot canonicalize the session checkout — fail closed"
            # shellcheck disable=SC2016
            SUB_WSP="$(printf '%s' "$INPUT" | jq -r 'if has("workspacePaths") and .workspacePaths != null then (.workspacePaths | if type == "array" and all(.[]; type == "string" and length > 0 and (explode | any(. < 32) | not)) then .[] else error("shape") end) else empty end')" || emit_deny "antigravity-hook-adapter: malformed workspacePaths — fail closed"
            while IFS= read -r SUB_P; do
                [ -n "$SUB_P" ] || continue
                case "$SUB_P" in
                    /*) ;;
                    *) emit_deny "antigravity-hook-adapter: invoke_subagent Workspace branch is refused: relative workspace path '$SUB_P' is outside the guarded tree" ;;
                esac
                SUB_P="$(canon_path "$SUB_P")" || emit_deny "antigravity-hook-adapter: cannot canonicalize a workspace path — fail closed"
                is_under_dir "$SUB_P" "$SUB_TOP" || emit_deny "antigravity-hook-adapter: invoke_subagent Workspace branch is refused: workspace path $SUB_P is outside the guarded tree $SUB_TOP"
            done <<<"$SUB_WSP"
        fi
        if agy_orch_on; then
            [ "$SUB_WS" != unknown ] || emit_deny "antigravity-hook-adapter: invoke_subagent Workspace must be exactly share, branch or inherit when given"
            case "$SUB_TYPE:$SUB_WS" in
                research:*|image-generator:*|other:branch) ;;
                *)
                    emit_deny "antigravity-hook-adapter: invoke_subagent TypeName must be research or image-generator unless Workspace is branch: any other type may write, and without Workspace branch the subagent works in the parent's folder, so it would break one writer per checkout. Use a research subagent, Workspace branch (its own copy of the checkout), or start the writer as its own worker in its own worktree"
                    ;;
            esac
        fi
        run_chain_with_payload gate "$PAYLOAD" block-agy-salus-egress.sh peer-taint-gate.sh
        exit 0
        ;;
    list_resources|read_resource)
        PAYLOAD="$(build_claude_payload "$RAW_TOOL" raw)" || emit_deny "antigravity-hook-adapter: failed to translate $RAW_TOOL payload"
        run_chain_with_payload gate "$PAYLOAD" \
            block-agy-salus-egress.sh \
            block-antigravity-read-fence.sh \
            peer-taint-gate.sh
        exit 0
        ;;
    search_web|send_message|ask_question)
        PAYLOAD="$(build_claude_payload "$RAW_TOOL" raw)" || emit_deny "antigravity-hook-adapter: failed to translate $RAW_TOOL payload"
        if [ "$RAW_TOOL" != search_web ]; then
            run_chain_with_payload gate "$PAYLOAD" \
                block-agy-salus-egress.sh \
                peer-taint-gate.sh
        else
            run_chain_with_payload gate "$PAYLOAD" \
                block-agy-salus-egress.sh \
                block-token-shaped-web-query.sh \
                peer-taint-gate.sh
        fi
        exit 0
        ;;
    exit_plan_mode|update_steps)
        PAYLOAD="$(build_claude_payload "$RAW_TOOL" raw)" || emit_deny "antigravity-hook-adapter: failed to translate $RAW_TOOL payload"
        run_chain_with_payload gate "$PAYLOAD" peer-taint-gate.sh
        exit 0
        ;;
    mcp_*)
        REST="${RAW_TOOL#mcp_}"
        case "$REST" in
            *_*) run_mcp_gate "${REST%%_*}" "${REST#*_}" raw ;;
            *)
                emit_deny "antigravity-hook-adapter: malformed MCP tool name '$RAW_TOOL' — fail closed"
                ;;
        esac
        exit 0
        ;;
    call_mcp_tool)
        # shellcheck disable=SC2016
        LAZY_META="$(printf '%s' "$INPUT" | jq -r '
            .toolCall.args as $a
            | if ($a | type) == "object"
                and ($a | keys - ["ServerName", "ToolName", "Arguments", "toolSummary"] == [])
                and (($a | has("toolSummary") | not) or ($a.toolSummary | type == "string"))
                and ($a.ServerName | type == "string" and test("\\A[ -~]+\\z"))
                and ($a.ToolName | type == "string" and test("\\A[A-Za-z0-9_.-]+\\z") and (contains("__") | not))
                and ($a.Arguments | type == "object" or type == "null")
              then @sh "LAZY_SRV=\($a.ServerName) LAZY_TOOL=\($a.ToolName)"
              else error("shape") end
        ' 2>/dev/null)" || emit_deny "antigravity-hook-adapter: malformed call_mcp_tool args (want string ServerName and ToolName, object Arguments) — fail closed"
        LAZY_SRV="" LAZY_TOOL=""
        eval "$LAZY_META"
        run_mcp_gate "$LAZY_SRV" "$LAZY_TOOL" lazy
        exit 0
        ;;
    *)
        emit_deny "antigravity-hook-adapter: unrecognized tool '$RAW_TOOL' — fail closed"
        ;;
esac
