#!/usr/bin/env bash
# guard-t3-route.sh — PreToolUse hook on the T3 launch tools (t3_thread_launch,
# create_threads and delegate_task, under the mcp__t3-code__, mcp__t3_code__ and
# mcp__t3_code_direct__ prefixes) and native subagent tools (Agent, spawn_agent):
# the T3 route and leaf non-delegation check ("Enforcement and record", item 3,
# of the router design). It sits beside guard-t3-thread-tools.sh and fails open
# when the check itself cannot run.
#
# Per thread the call starts, it resolves the target provider/instance (from
# instanceId/providerInstanceId, modelSelection.provider, target.driverKind,
# T3 settings providerInstances[id].driver, or authoritative caller inheritance),
# reads the first line of the thread's first message (`ROUTE: <kind>`), the
# model, and the provider-matched effort option. It refuses:
#   - any delegation (T3 launch or native Agent/spawn_agent) from a leaf caller
#     (Haiku, Luna, Hydrogen low, HIMMEL_SESSION_CLASS=leaf, or Hydrogen medium
#     whose opening session ROUTE names an unstepped leaf kind);
#   - conflicting instance vs provider/driver fields, non-Grok models on Grok
#     (Grok runs grok-* only), or Gemini/GPT/Claude models on a foreign provider
#     (Gemini 4 Carbon and gemini-* run on Antigravity only);
#   - a launch with no model, an Antigravity orchestrator pair, no ROUTE line,
#     an unknown kind, a missing effort option, a delegate_task role mismatch,
#     or a model/effort that fails `route.mjs verify --helper` (forwarding
#     trusted cwd, class, trust, ticket and leg).
#
# Bypass: ROUTE_GUARD_OK=1 in the launching shell allows and records --bypass.
# Bash 3.2-compatible. Exit codes: 0 allow; 2 deny.
set -uo pipefail

warn() { echo "guard-t3-route: $*" >&2; }

input=$(cat 2>/dev/null || true)  # swallow-ok: an unreadable stdin is an empty payload, which allows
command -v jq >/dev/null 2>&1 || exit 0
[ -n "$input" ] || exit 0

tool=$(printf '%s' "$input" | jq -r '.tool_name | strings' 2>/dev/null) || exit 0  # swallow-ok: an unreadable payload is not a launch the check can read, so it allows
native_subagent=0
case "$tool" in
    Agent | spawn_agent)
        native_subagent=1
        ;;
    mcp__t3-code__* | mcp__t3_code__* | mcp__t3_code_direct__*)
        case "${tool##*__}" in
            t3_thread_launch | create_threads | delegate_task) ;;
            *) exit 0 ;;
        esac
        ;;
    *) exit 0 ;;
esac

repo="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)"  # swallow-ok: a missing repo path makes the router missing, which allows with an unchecked row
route_js="$repo/scripts/lanes/route.mjs"
routing_table="$repo/scripts/lanes/routing-table.json"
t3_settings="${T3CODE_HOME:-${HOME:-/nonexistent}/.t3}/userdata/settings.json"

session_id="" tool_use_id="" payload_caller="" payload_effort="" transcript_path="" payload_cwd="" caller_hint=""
# shellcheck disable=SC2016
meta=$(printf '%s' "$input" | jq -r '
    def s: if type == "string" then gsub("[[:cntrl:]]"; "") else "" end;
    @sh "session_id=\(.session_id | s) tool_use_id=\(.tool_use_id | s) payload_caller=\((.caller_model // .model) | s) payload_effort=\((if (.effort | type) == "object" then .effort.level else .effort end) | s) transcript_path=\(.transcript_path | s) payload_cwd=\(.cwd | s) caller_hint=\((.caller_instance // .caller_harness // .himmel_lane) | s)"
' 2>/dev/null) && eval "$meta"  # swallow-ok: unreadable optional metadata degrades to empty fields

ledger_file() {
    if [ -n "${HIMMEL_ROUTE_LEDGER:-}" ]; then printf '%s' "$HIMMEL_ROUTE_LEDGER"
    elif [ -n "${HIMMEL_USAGE_STORE:-}" ]; then printf '%s' "$HIMMEL_USAGE_STORE/route-ledger.jsonl"
    else printf '%s' "${HOME:-}/.himmel/state/usage/route-ledger.jsonl"
    fi
}

launch_rows=""
record_launch() {
    local now row
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    row=$(jq -nc --arg t "$now" --arg h "${HOSTNAME:-}" --arg s "$session_id" --arg u "$tool_use_id" --arg key "$2" --arg tool "$tool" \
        --arg o "$1" --arg k "$3" --arg m "$4" --arg e "$5" --arg i "$6" --arg r "$7" --arg why "${8:-}" '
        {v:1, ts:$t, host:$h, source:"guard-t3-route", kind:"t3-launch", event:"t3-launch", time:$t, session:$s, tool_use_id:$u, key:$key,
         tool:$tool, outcome:$o, asked:({kind:$k, model:$m, effort:$e} | with_entries(select(.value != ""))), instance:$i, role:$r}
        + (if $why == "" then {} else {reason:$why} end)' 2>/dev/null) || return 0  # swallow-ok: the row is a trace, a failed build never changes the answer
    launch_rows="$launch_rows$row"$'\n'
}

flush_launches() {
    local path rows="$launch_rows"
    [ -n "$rows" ] || return 0
    if [ -n "$denials" ]; then
        rows=$(printf '%s' "$rows" | jq -c 'if .outcome == "allowed" or .outcome == "unchecked" then .outcome = "refused" | .reason = "another thread of the call was refused" else . end' 2>/dev/null) || return 0  # swallow-ok: the rows are a trace, a failed rewrite never changes the answer
    fi
    path=$(ledger_file)
    mkdir -p "$(dirname "$path")" 2>/dev/null || return 0  # swallow-ok: the rows are a trace, a failed append never changes the answer
    printf '%s\n' "${rows%$'\n'}" >>"$path" 2>/dev/null || return 0  # swallow-ok: the rows are a trace, a failed append never changes the answer
}

emit_deny_and_exit() {
    local msg reason_json
    msg="guard-t3-route: T3 launch DENIED ($tool):
${denials}Routes: node scripts/lanes/route.mjs routes. $over"
    reason_json=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) || reason_json='"guard-t3-route: T3 launch off its route DENIED (ROUTE_GUARD_OK=1 to override)"'  # swallow-ok: a failed encode falls back to the short message
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason_json"
    printf '%s\n' "$msg" >&2
    exit 2
}

tp_model="" tp_effort="" tp_route="" tp_loaded=0
load_transcript_facts() {
    [ "$tp_loaded" = 1 ] && return 0
    tp_loaded=1
    [ -n "$transcript_path" ] && [ -f "$transcript_path" ] && [ -r "$transcript_path" ] && [ ! -L "$transcript_path" ] || return 0
    local parsed full_tp=""
    case "$transcript_path" in
        */transcript.jsonl)
            full_tp="${transcript_path%transcript.jsonl}transcript_full.jsonl"
            [ -f "$full_tp" ] && [ -r "$full_tp" ] && [ ! -L "$full_tp" ] || full_tp=""
            ;;
    esac
    # shellcheck disable=SC2016
    parsed=$({
        # read-sink-ok: bounded read of Antigravity's sibling transcript_full.jsonl to recover USER_INPUT when compact transcript.jsonl middle-truncates it; never executed or sent anywhere
        [ -z "$full_tp" ] || { head -c 262144 "$full_tp"; printf '\n'; }
        # read-sink-ok: bounded read of the current session's hook-supplied transcript_path to classify caller model and opening ROUTE kind; never executed or sent anywhere
        head -c 65536 "$transcript_path"; printf '\n'; tail -c 65536 "$transcript_path"
    } 2>/dev/null | jq -Rnr '
        def strip_prompt:
            gsub("<t3_code_instructions>[\\s\\S]*?</t3_code_instructions>"; "")
            | if test("<user_request>\\s*") then sub("^[\\s\\S]*?<user_request>\\s*"; "")
              elif test("<USER_REQUEST>\\s*") then sub("^[\\s\\S]*?<USER_REQUEST>\\s*"; "")
              else . end
            | gsub("^(\\s*(\\[T3 Code:[^\\n]*\\]|Act as the [A-Za-z0-9_-]+ sub-agent for this task\\.))+\\s*"; "")
            | ltrimstr("\n") | ltrimstr("\r") | sub("^\\s+"; "")
            | (split("\n")[0] // "") | sub("\r$"; "");
        [inputs | fromjson? | objects] as $rows
        | (if ($rows | any(.type == "session_meta" and (.payload | type == "object"))) then
              {
                model: ([ $rows[] | select(.type == "turn_context") | .payload.model? | strings | select(length > 0) ] | last // ""),
                effort: ([ $rows[] | select(.type == "turn_context") | .payload.effort? | strings | select(length > 0) ] | last // ""),
                first_user: ([ $rows[] | select(.type == "response_item") | .payload | objects
                               | select(.type == "message" and .role == "user" and (.content | type == "array"))
                               | ([.content[] | objects | select(.type == "input_text") | .text | strings] | join("\n"))
                               | select((startswith("# AGENTS.md instructions") or startswith("<environment_context>")) | not)
                               | select(length > 0) ] | first // "")
              }
           elif ($rows | any((.step_index | type == "number") and (.created_at | type == "string"))) then
              ([ $rows[] | select(.type == "USER_INPUT" and (.content | type == "string") and (.content | length > 0)) ]) as $u
              | {
                  model: "",
                  effort: "",
                  first_user: (if ($u | length) == 0 then ""
                               else
                                 ($u | map(.step_index // 0) | min) as $s0
                                 | ([ $u[] | select((.step_index // 0) == $s0 and (((.truncated_fields // []) | index("content")) == null)) | .content ] | first)
                                   // ([ $u[] | select((.step_index // 0) == $s0) | .content ] | first)
                                   // ""
                               end)
                }
           else
              {
                model: ([ $rows[] | (if .role == "assistant" then .model elif (.message? | type == "object") and .message.role == "assistant" then (.message.model // .model) else null end) | strings | select(length > 0) ] | last // ""),
                effort: "",
                first_user: ([ $rows[] | (if .role == "user" then .content elif (.message? | type == "object") and .message.role == "user" then .message.content else null end)
                               | if type == "string" then . elif type == "array" then ([.[] | if type == "string" then . elif type == "object" and .type == "text" then (.text // "") else "" end] | join("\n")) else "" end
                               | select(length > 0) ] | first // "")
              }
           end)
        | @sh "tp_model=\(.model | gsub("[[:cntrl:]]"; "")) tp_effort=\(.effort | gsub("[[:cntrl:]]"; "")) tp_route=\(.first_user | strip_prompt | gsub("[[:cntrl:]]"; " "))"
    ' 2>/dev/null) || return 0  # swallow-ok: an unreadable transcript falls back to explicit session signals
    eval "$parsed"
}

is_leaf_kind() {
    local k="$1"
    [ -n "$k" ] || return 1
    if [ -f "$routing_table" ] && [ -r "$routing_table" ]; then
        jq -e --arg k "$k" '[.rows[] | select((.proposed.class // .today.class) == "leaf") | .kinds[]] | index($k) != null' "$routing_table" >/dev/null 2>&1
        return $?
    fi
    case "$k" in
        extract | edit-list | comment-review | ticket-audit | relay) return 0 ;;
    esac
    return 1
}

leaf_caller_label=""
is_leaf_caller() {
    local cm_raw cm ce rline rkind
    case "${HIMMEL_SESSION_CLASS:-}" in
        leaf) leaf_caller_label="${HIMMEL_SESSION_MODEL:-${payload_caller:-leaf}}"; return 0 ;;
    esac
    cm_raw="$payload_caller"
    ce="$payload_effort"
    if [ -z "$cm_raw" ]; then
        load_transcript_facts
        cm_raw="$tp_model"
        [ -n "$ce" ] || ce="$tp_effort"
    fi
    [ -n "$cm_raw" ] || cm_raw="${HIMMEL_SESSION_MODEL:-${CLAUDE_MODEL:-}}"
    [ -n "$ce" ] || ce="${HIMMEL_SESSION_EFFORT:-}"
    cm=$(printf '%s' "$cm_raw" | tr '[:upper:]' '[:lower:]')
    ce=$(printf '%s' "$ce" | tr '[:upper:]' '[:lower:]')
    case "$cm" in
        claude-haiku-* | haiku | haiku[!a-z0-9]* | *[!a-z0-9]haiku | *[!a-z0-9]haiku[!a-z0-9]* | gpt-6-luna* | gemini-4-hydrogen-low | gemini-4-hydrogen-tiered-low)
            leaf_caller_label="$cm_raw"
            return 0
            ;;
        gemini-4-hydrogen-high | gemini-4-hydrogen-tiered-high | gemini-4-hydrogen-xhigh | gemini-4-hydrogen-tiered-xhigh)
            return 1
            ;;
        gemini-4-hydrogen)
            if [ "$ce" = "low" ]; then
                leaf_caller_label="$cm_raw"
                return 0
            fi
            case "$ce" in high | xhigh) return 1 ;; esac
            ;;
        gemini-4-hydrogen-medium | gemini-4-hydrogen-tiered-medium) ;;
        *) return 1 ;;
    esac
    if [ -n "${HIMMEL_SESSION_KIND:-}" ]; then
        rline="ROUTE: $HIMMEL_SESSION_KIND"
    else
        load_transcript_facts
        rline="$tp_route"
    fi
    case "$rline" in
        'ROUTE:'*) ;;
        *) return 1 ;;
    esac
    case " ${rline#ROUTE:} " in
        *" +1 "*) return 1 ;;
    esac
    rkind=$(printf '%s' "${rline#ROUTE:}" | awk '{print $1}')
    if is_leaf_kind "$rkind"; then
        leaf_caller_label="${cm_raw:-gemini-4-hydrogen} ($rkind)"
        return 0
    fi
    return 1
}

denials="" n=0 over='Deliberate override: ROUTE_GUARD_OK=1 in the launching shell.'

creates_worktree() {
    printf '%s' "$input" | jq -e '(.tool_input // {}) | (((.workspaceStrategy | objects | .type) // "") == "worktree") or (.isolation == "worktree")' >/dev/null 2>&1
}

worktree_ceiling_denial() {
    local primary="${payload_cwd:-$PWD}" msg reason=worktree-ceiling
    creates_worktree || return 0
    if ! { [ -r "$repo/scripts/lib/git-clean.sh" ] && . "$repo/scripts/lib/git-clean.sh"; } 2>/dev/null; then
        msg="worktree ceiling cannot be checked: scripts/lib/git-clean.sh is missing from this checkout; restore it"
        reason=worktree-ceiling-unchecked
    else
        git_env_scrub
        git -C "$primary" rev-parse --git-common-dir >/dev/null 2>&1 || return 0  # swallow-ok: a launch from outside a repository has no worktree list to count
        msg=$(bash "$repo/scripts/lib/worktree-ceiling.sh" check --primary "$primary" --label guard-t3-route 2>&1 >/dev/null) && return 0
    fi
    denials="- ${msg#ERR }"$'\n'
    over='ROUTE_GUARD_OK does not lift the worktree ceiling; raise it in the himmel config.'
    record_launch refused "${tool_use_id:-none}:1" "" "" "" "" "" "$reason"
    flush_launches
    emit_deny_and_exit
}

if [ "$native_subagent" = 1 ]; then
    if [ "${ROUTE_GUARD_OK:-0}" != "1" ] && is_leaf_caller; then
        key="${tool_use_id:-none}:1"
        denials="- subagent call ($tool): leaf helpers never delegate (caller ${leaf_caller_label:-leaf}). Return the gap to the parent session."$'\n'
        record_launch refused "$key" "" "" "" "" "" leaf-caller
        flush_launches
        emit_deny_and_exit
    fi
    worktree_ceiling_denial
    exit 0
fi

if [ "${ROUTE_GUARD_OK:-0}" != "1" ] && is_leaf_caller; then
    key="${tool_use_id:-none}:1"
    denials="- thread 1: leaf helpers never delegate (caller ${leaf_caller_label:-leaf}). Return the gap to the parent session."$'\n'
    record_launch refused "$key" "" "" "" "" "" leaf-caller
    flush_launches
    emit_deny_and_exit
fi
worktree_ceiling_denial

drivers='{}'
if [ -f "$t3_settings" ] && [ -r "$t3_settings" ] && [ ! -L "$t3_settings" ]; then
    # read-sink-ok: reads only providerInstances[id].driver strings from T3 settings to map custom instance IDs to their driver; never executed or sent anywhere
    drivers=$(jq -c '(.providerInstances // {}) | if type == "object" then with_entries(.value |= (if type == "object" and (.driver | type == "string") then .driver else null end)) else {} end' "$t3_settings" 2>/dev/null) || drivers='{}'  # swallow-ok: unreadable optional settings file falls back to empty driver map
fi

inherited_raw="$caller_hint"
if [ -z "$inherited_raw" ] && [ -n "${WORKER_SESSION_LANE:-}" ]; then
    case "$WORKER_SESSION_LANE" in
        antigravity-t3*) inherited_raw="antigravity" ;;
        codex-t3 | claudex) inherited_raw="$WORKER_SESSION_LANE" ;;
    esac
fi
if [ -z "$inherited_raw" ]; then
    case "$transcript_path" in
        */.grok/*) inherited_raw="grok" ;;
        */.cursor/*) inherited_raw="cursor" ;;
    esac
fi
if [ -z "$inherited_raw" ]; then
    case "$payload_caller" in
        gpt-*) inherited_raw="codex" ;;
    esac
fi

launches=$(printf '%s' "$input" | jq -r --argjson drv "$drivers" --arg inh "$inherited_raw" '
    def clean: if type == "string" then gsub("[[:cntrl:]]"; " ") else "" end;
    def first_line: if type == "string" then (split("\n")[0] | sub("\r$"; "")) else "" end;
    def fam($x):
        ($x | ascii_downcase) as $v
        | if $v == "" then ""
          elif ($v == "agy" or ($v | startswith("agy_")) or ($v | startswith("agy-")) or $v == "antigravity" or ($v | startswith("antigravity_")) or ($v | startswith("antigravity-")) or $v == "google-antigravity" or $v == "google_antigravity") then "antigravity"
          elif ($v == "codex" or ($v | startswith("codex_")) or ($v | startswith("codex-")) or $v == "claudex" or ($v | startswith("claudex_")) or ($v | startswith("claudex-")) or $v == "openai-codex" or $v == "openai_codex" or $v == "openai") then "codex"
          elif ($v == "claude" or $v == "claudeagent" or ($v | startswith("claude_")) or ($v | startswith("claude-")) or ($v | startswith("claudeagent_")) or ($v | startswith("claudeagent-")) or $v == "anthropic" or $v == "native") then "claude"
          elif ($v == "grok" or ($v | startswith("grok_")) or ($v | startswith("grok-")) or $v == "xai" or $v == "x-ai" or ($v | startswith("xai_")) or ($v | startswith("xai-"))) then "grok"
          elif ($v == "cursor" or ($v | startswith("cursor_")) or ($v | startswith("cursor-"))) then "cursor"
          else $v end;
    def knob($model; $pfam):
        ($model | ascii_downcase) as $m
        | if $pfam == "antigravity" then "thought_level"
          elif $pfam == "codex" then "reasoningEffort"
          elif $pfam == "claude" then "effort"
          elif ($m | startswith("gemini-")) then "thought_level"
          elif ($m | startswith("gpt-")) then "reasoningEffort"
          elif ($m | test("^(claude-|sonnet|haiku|opus|fable)")) then "effort"
          else "" end;
    def effort_of($key):
        if type == "array" then
          (map(select(type == "object" and (if $key != "" then .id == $key else
             (.id == "effort" or .id == "reasoningEffort" or .id == "reasoning_effort" or .id == "thought_level") end)) | .value) | first // "")
        elif type == "object" then
          (if $key != "" then .[$key] else (.effort // .reasoningEffort // .reasoning_effort // .thought_level) end) // ""
        else "" end;
    def builtin_inst:
        ascii_downcase | test("^((codex|claudex|antigravity|agy|claude|claudeagent)([_-].+)?)$");
    def one($s_raw; $inst_key; $prov_key; $msg; $role_raw):
        (($s_raw // {}) | if type == "object" then . else {} end) as $s
        | ($s.model | clean) as $model
        | ($s[$inst_key] | clean) as $raw_inst
        | ($s[$prov_key] | clean) as $raw_prov
        | (($drv[$raw_inst] // "") | clean) as $cfg_drv
        | fam($cfg_drv) as $cfg_fam
        | fam($raw_inst) as $raw_ifam
        | (if $cfg_fam != "" then $cfg_fam elif ($raw_inst | builtin_inst) or $raw_ifam == "grok" or $raw_ifam == "cursor" then $raw_ifam else "" end) as $inst_fam
        | fam($raw_prov) as $prov_fam
        | (if ($inst_fam != "" and $prov_fam != "" and $inst_fam != $prov_fam) or ($cfg_fam != "" and $raw_ifam != "" and ($raw_inst | builtin_inst) and $cfg_fam != $raw_ifam) then "1" else "0" end) as $conflict
        | (if $inst_fam != "" then $inst_fam
           elif $prov_fam != "" then $prov_fam
           elif $raw_inst != "" then $raw_ifam
           else fam($inh) end) as $pfam
        | (if $raw_inst != "" and ($raw_inst | builtin_inst) and ($cfg_fam == "" or $cfg_fam == $raw_ifam) then $raw_inst
           elif $cfg_drv != "" then $cfg_drv
           elif $pfam == "antigravity" then (if ($inh | ascii_downcase | startswith("antigravity_")) and $raw_inst == "" and $raw_prov == "" then $inh else "antigravity" end)
           elif $pfam == "codex" then "codex"
           elif $pfam == "claude" then "claudeAgent"
           elif $raw_inst != "" then $raw_inst
           elif $raw_prov != "" then $raw_prov
           else $inh end) as $vinst
        | (if $raw_inst != "" then $raw_inst elif $raw_prov != "" then $raw_prov else $vinst end) as $shown_inst
        | knob($model; $pfam) as $key
        | [($msg | first_line | clean),
           $model, ($s.options | effort_of($key) | clean), $shown_inst, ($role_raw | clean), $key, $pfam, $vinst, $conflict, $raw_inst, $raw_prov] | join("\u001f");
    .tool_name as $t | .tool_input // {}
    | if ($t | endswith("__create_threads")) then (.threads // [] | .[] | select(type == "object") | one(.target; "providerInstanceId"; "driverKind"; .prompt; ""))
      elif ($t | endswith("__delegate_task")) then one(.target; "providerInstanceId"; "driverKind"; .task; .role)
      else one(.modelSelection; "instanceId"; "provider"; .message; "") end
' 2>/dev/null) || exit 0  # swallow-ok: malformed launch shapes fail open
[ -n "$launches" ] || exit 0

kind_known() {
    local err rc=0
    command -v node >/dev/null 2>&1 || return 2
    err=$(node "$route_js" explain "$1" 2>&1 >/dev/null </dev/null) || rc=$?  # swallow-ok: the exit code and the router's own words decide below
    [ "$rc" = 0 ] && return 0
    case "$rc:$err" in 1:"route: no row for "*) return 1 ;; esac
    return 2
}

run_router() {
    route_rc=0
    route_out=$(node "$route_js" "$@" </dev/null 2>/dev/null) || route_rc=$?  # swallow-ok: a failed router is read by its exit code and answer below
}

is_claude_model() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        claude-* | haiku | haiku[!a-z0-9]* | sonnet | sonnet[!a-z0-9]* | opus | opus[!a-z0-9]* | fable | fable[!a-z0-9]*) return 0 ;;
    esac
    return 1
}

is_routed_target() {
    local m pf
    m=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    pf="$2"
    case "$pf" in claude | codex | antigravity) return 0 ;; esac
    is_claude_model "$m" && return 0
    case "$m" in gpt-* | gemini-*) return 0 ;; esac
    return 1
}

roles_for_kind() {
    case "$1" in
        design | spec | audit | docs | docs-leg) printf 'design review' ;;
        build | ui-implement) printf 'implementation' ;;
    esac
}

while IFS=$'\037' read -r route_line model effort instance role knob pfam verify_inst conflict raw_inst raw_prov; do
    n=$((n + 1))
    key="${tool_use_id:-none}:$n"
    kind=""
    case "$route_line" in 'ROUTE:'*) kind=$(printf '%s' "${route_line#ROUTE:}" | awk '{print $1}') ;; *) route_line="" ;; esac
    label="thread $n${instance:+ on $instance}"

    if [ "${ROUTE_GUARD_OK:-0}" = "1" ]; then
        warn "ROUTE_GUARD_OK=1 — route check skipped by explicit session override ($label)"
        if command -v node >/dev/null 2>&1; then
            args=(record --bypass --route-line "$route_line" --caller guard-t3-route --tool-use-id "$key")
            [ -z "$session_id" ] || args+=(--session "$session_id")
            run_router "${args[@]}"
            [ "$route_rc" = "0" ] || warn "ROUTE_GUARD_OK=1 — the bypass row could not be recorded (router exit $route_rc)"
        fi
        record_launch bypass "$key" "$kind" "$model" "$effort" "$instance" "$role"
        continue
    fi

    if [ "$conflict" = "1" ]; then
        denials="$denials- $label names conflicting target instance '$raw_inst' and provider/driver '$raw_prov': name one consistent target provider and model."$'\n'
        record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" provider-mismatch
        continue
    fi
    if [ -z "$model" ]; then
        denials="$denials- $label names no model: a hook cannot see the model a thread would inherit. Name modelSelection.model (or target.model) and its effort option, as the route gives them (node scripts/lanes/route.mjs routes)."$'\n'
        record_launch refused "$key" "$kind" "" "$effort" "$instance" "$role" no-model
        continue
    fi
    model_lc=$(printf '%s' "$model" | tr '[:upper:]' '[:lower:]')
    case "$model_lc" in
        gemini-pro-orchestrator*)
            denials="$denials- $label names $model: Antigravity orchestrator pairs have fixed effort and are ineligible for routed roles. Name gemini-4-neon, gemini-4-carbon or gemini-4-hydrogen with its thought_level option."$'\n'
            record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" orchestrator-pair
            continue
            ;;
    esac
    if [ "$pfam" = "grok" ]; then
        case "$model_lc" in
            grok-*) ;;
            gemini-*)
                denials="$denials- $label selects $model on Grok: the Grok provider uses Grok models (grok-*) only, and $model belongs on Antigravity (instanceId \"antigravity\" with thought_level)."$'\n'
                record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" grok-foreign-model
                continue
                ;;
            *)
                denials="$denials- $label selects $model on Grok: the Grok provider uses Grok models (grok-*) only; catalog-exposed cross-family or generic model IDs may not route through Grok."$'\n'
                record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" grok-foreign-model
                continue
                ;;
        esac
    fi
    case "$model_lc" in
        gemini-*)
            if [ "$pfam" != "antigravity" ]; then
                denials="$denials- $label selects $model on ${instance:-a non-Antigravity target}: Gemini models ($model) run on Antigravity (instanceId \"antigravity\" with thought_level) only."$'\n'
                record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" provider-model-mismatch
                continue
            fi
            ;;
        gpt-*)
            if [ "$pfam" != "codex" ]; then
                denials="$denials- $label selects $model on ${instance:-a non-Codex target}: Codex GPT models ($model) run on Codex (instanceId \"codex\" with reasoningEffort) only."$'\n'
                record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" provider-model-mismatch
                continue
            fi
            ;;
    esac
    if is_claude_model "$model_lc" && [ -n "$pfam" ] && [ "$pfam" != "claude" ] && [ "$pfam" != "antigravity" ]; then
        denials="$denials- $label selects $model on ${instance:-$pfam}: Claude models run on Claude (instanceId \"claudeAgent\" with effort), not $pfam."$'\n'
        record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" provider-model-mismatch
        continue
    fi
    if [ -z "$route_line" ] || [ -z "$kind" ]; then
        denials="$denials- $label has no route: open the thread's first message with a line ROUTE: <kind> (node scripts/lanes/route.mjs routes lists the kinds)."$'\n'
        record_launch refused "$key" "" "$model" "$effort" "$instance" "$role" no-route
        continue
    fi
    roles=$(roles_for_kind "$kind")
    role_ok=1
    case " $roles " in *" $role "*) ;; *) role_ok=0 ;; esac
    if [ -n "$role" ] && [ -n "$roles" ] && [ "$role_ok" = 0 ]; then
        denials="$denials- $label states kind $kind with delegate_task role $role: kind $kind takes role $(printf '%s' "$roles" | sed 's/ / or /'). Fix the ROUTE line or the role."$'\n'
        record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" role-mismatch
        continue
    fi
    if ! is_routed_target "$model_lc" "$pfam"; then
        known=0
        kind_known "$kind" || known=$?
        case "$known" in
            0) record_launch allowed "$key" "$kind" "$model" "$effort" "$instance" "$role" unranked-harness ;;
            1)
                denials="$denials- $label states kind $kind, which the routing table does not have: open the first message with ROUTE: <kind> (node scripts/lanes/route.mjs routes lists the kinds)."$'\n'
                record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" unknown-kind ;;
            *)
                warn "route check could not tell whether kind $kind is known; allowed"
                record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "kind not checked" ;;
        esac
        continue
    fi
    if [ -z "$effort" ]; then
        denials="$denials- $label names model $model with no effort: name its effort option ({\"id\":\"$knob\",\"value\":\"<effort>\"}) as the route for kind $kind gives it (node scripts/lanes/route.mjs routes)."$'\n'
        record_launch refused "$key" "$kind" "$model" "" "$instance" "$role" no-effort
        continue
    fi
    if ! command -v node >/dev/null 2>&1 || [ ! -f "$route_js" ]; then
        warn "route check could not run (node or router missing); allowed"
        record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "router unavailable"
        continue
    fi
    args=(verify --helper --route-line "$route_line" --model "$model" --effort "$effort" --tool-use-id "$key")
    [ -z "$verify_inst" ] || args+=(--instance "$verify_inst")
    case "${tool##*__}" in t3_thread_launch | create_threads) args+=(--role t3) ;; esac
    [ -z "$session_id" ] || args+=(--session "$session_id")
    [ -z "${HIMMEL_ROUTE_TICKET:-}" ] || args+=(--ticket "$HIMMEL_ROUTE_TICKET")
    [ -z "${HIMMEL_ROUTE_LEG:-}" ] || args+=(--leg "$HIMMEL_ROUTE_LEG")
    [ -z "${HIMMEL_ROUTE_TRUST:-}" ] || args+=(--session-trust "$HIMMEL_ROUTE_TRUST")
    if [ -n "${HIMMEL_ROUTE_CLASS:-}" ]; then
        args+=(--class "$HIMMEL_ROUTE_CLASS")
    elif [ -n "$payload_cwd" ]; then
        args+=(--cwd "$payload_cwd")
    fi
    run_router "${args[@]}"
    if ! printf '%s' "$route_out" | jq -e 'type == "object"' >/dev/null 2>&1; then
        warn "route check could not run (the router exited $route_rc with no JSON answer); allowed"
        record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "router exit $route_rc"
        continue
    fi
    if [ "$route_rc" = 0 ]; then
        record_launch allowed "$key" "$kind" "$model" "$effort" "$instance" "$role"
        continue
    fi
    if [ "$route_rc" != 1 ] || ! printf '%s' "$route_out" | jq -e '.ok == false' >/dev/null 2>&1; then
        warn "route check could not run (the router exited $route_rc with no refusal); allowed"
        record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "router exit $route_rc"
        continue
    fi
    base=""
    if printf '%s' "$route_out" | jq -e '.route.refusal == "no-authority"' >/dev/null 2>&1; then
        verdict_out=$route_out
        ask_args=(ask --kind "$kind" --no-lanes)
        case "$pfam" in
            codex) ask_args+=(--lane codex-t3) ;;
            antigravity) ask_args+=(--lane antigravity-t3) ;;
        esac
        [ -z "${HIMMEL_ROUTE_TRUST:-}" ] || ask_args+=(--session-trust "$HIMMEL_ROUTE_TRUST")
        [ -z "${HIMMEL_ROUTE_CLASS:-}" ] || ask_args+=(--class "$HIMMEL_ROUTE_CLASS")
        run_router "${ask_args[@]}"
        [ "$route_rc" != 0 ] || base=$(printf '%s' "$route_out" | jq -r '"\(.model // .alias) and the effort option \(.effort)"' 2>/dev/null)  # swallow-ok: with no base route the refusal names the router's own next step only
        route_out=$verdict_out
    fi
    line=$(printf '%s' "$route_out" | jq -r --arg label "$label" --arg base "$base" '
        if .route.refusal then "- \($label): route refused (\(.route.refusal), rule \(.route.rule)): \(.route.next)."
            + (if $base == "" then "" else " Launch it on the route with modelSelection.model \($base)." end)
        else "- \($label) is off its route (rule \(.route.rule), kind \(.kind)): the route is model \(.route.model // .route.alias) at effort \(.route.effort); this launch has \([.differences[] | "\(.field) \(.given)"] | join(", ")). Launch it with modelSelection.model \(.route.model // .route.alias) and the effort option \(.route.effort)."
        end' 2>/dev/null)
    if [ -z "$line" ]; then
        warn "route check could not run (the router answer could not be read); allowed"
        record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "answer unreadable"
        continue
    fi
    denials="$denials$line"$'\n'
    record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" off-route
done <<EOF
$launches
EOF

flush_launches
[ -n "$denials" ] || exit 0
emit_deny_and_exit
