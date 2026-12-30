#!/usr/bin/env bash
# guard-t3-route.sh — PreToolUse hook: T3 launch route check (worktree ceiling only on Agent/spawn_agent).
# A launch off its route or incomplete needs a REASON: line; KEEP, provider feasibility, the ceiling and a worktree in use never lift.
# Bypass: ROUTE_GUARD_OK=1 in the launching shell. Exit codes: 0 allow; 2 deny.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-t3-route.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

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
            t3_thread_launch | create_threads | delegate_task | tool_call) ;;
            *) exit 0 ;;
        esac
        ;;
    *) exit 0 ;;
esac

repo="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)"  # swallow-ok: a missing repo path makes the router missing, which allows with an unchecked row
route_js="$repo/scripts/lanes/route.mjs"
t3_settings="${T3CODE_HOME:-${HOME:-/nonexistent}/.t3}/userdata/settings.json"

session_id="" tool_use_id="" payload_caller="" transcript_path="" payload_cwd="" caller_hint=""
# shellcheck disable=SC2016
meta=$(printf '%s' "$input" | jq -r '
    def s: if type == "string" then gsub("[[:cntrl:]]"; "") else "" end;
    @sh "session_id=\(.session_id | s) tool_use_id=\(.tool_use_id | s) payload_caller=\((.caller_model // .model) | s) transcript_path=\(.transcript_path | s) payload_cwd=\(.cwd | s) caller_hint=\((.caller_instance // .caller_harness // .himmel_lane) | s)"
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

denials="" n=0 over='Deliberate override: ROUTE_GUARD_OK=1 in the launching shell.'

if [ "${tool##*__}" = tool_call ]; then
    over='ROUTE_GUARD_OK does not lift an unreadable tool_call wrapper.'
    if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/t3-tool-call.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/t3-tool-call.sh"; } 2>/dev/null; then
        denials="- the tool_call wrapper cannot be read: scripts/hooks/lib/t3-tool-call.sh is missing or unreadable."$'\n'; emit_deny_and_exit
    fi
    t3_tool_call_unwrap "${tool%tool_call}" || { denials="- the tool_call wrapper could not be read ($T3_UNWRAP_WHY)"$'\n'; emit_deny_and_exit; }
    case "${tool##*__}" in t3_thread_launch | create_threads | delegate_task) ;; *) exit 0 ;; esac
    jq -e '.tool_input._wrapper // {} | to_entries
        | map(select(.key != "toolSummary" or (.value | type) != "string"))
        | length == 0' <<<"$input" >/dev/null 2>&1 \
        || { denials="- a launch through tool_call carries keys beside name, arguments and toolSummary; put every launch field inside arguments."$'\n'; emit_deny_and_exit; }
    over='Deliberate override: ROUTE_GUARD_OK=1 in the launching shell.'
fi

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

run_bounded() {
    local limit="$1" outf errf pid dog
    shift
    bounded_out=""; bounded_err=""; bounded_rc=1
    outf=$(mktemp -t guard-t3-route.XXXXXX) || return 1
    errf=$(mktemp -t guard-t3-route.XXXXXX) || { rm -f "$outf"; return 1; }
    "$@" <&0 >"$outf" 2>"$errf" &
    pid=$!
    ( i=0; while [ "$i" -lt "$limit" ] && kill -0 "$pid" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &  # swallow-ok: the watchdog only stops a hung child
    dog=$!
    wait "$pid" 2>/dev/null; bounded_rc=$?
    kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null
    bounded_out=$(cat "$outf" 2>/dev/null); bounded_err=$(cat "$errf" 2>/dev/null); rm -f "$outf" "$errf"  # swallow-ok: an unreadable answer is read as no answer
    return 0
}

handover_dir() {
    (
        cd "$repo" || exit 1
        # shellcheck source=scripts/lib/load-dotenv.sh
        [ -n "${HANDOVER_DIR:-}" ] || { . "$repo/scripts/lib/load-dotenv.sh" && load_dotenv HANDOVER_DIR; }
        # shellcheck source=scripts/lib/handover-path.sh
        . "$repo/scripts/lib/handover-path.sh" && handover_root
    ) 2>/dev/null
}

worktree_note=""
worktree_in_use_denial() {
    local wt_path="" db root msg
    [ "${tool##*__}" = t3_thread_launch ] || return 0
    wt_path=$(printf '%s' "$input" | jq -r '.tool_input | objects | .workspaceStrategy | objects | select(.type == "existing_worktree") | .worktreePath | strings')
    [ -n "$wt_path" ] || return 0
    db="${T3CODE_HOME:-${HOME:-/nonexistent}/.t3}/userdata/statev2.sqlite"
    msg="worktree check: python3 is missing; install it"
    if command -v python3 >/dev/null 2>&1; then
        root=$(handover_dir) || root=""
        run_bounded 50 python3 -I "$repo/scripts/lib/t3-start-check.py" worktree --db "$db" --worktree "$wt_path" \
            --session "$session_id" --handover-root "$root" \
            < <(printf '%s' "$input" | jq -r '.tool_input | objects | .message | strings')
        case "$bounded_rc:$bounded_out" in
            0:*) worktree_note=$bounded_out; return 0 ;;
            1:?*)
                denials="- $bounded_out"$'\n'
                over='Neither a REASON line nor ROUTE_GUARD_OK lifts this.'
                record_launch refused "${tool_use_id:-none}:1" "" "" "" "" "" worktree-in-use
                flush_launches
                emit_deny_and_exit
                ;;
            3:?*) msg=$bounded_out ;;
            124:* | 137:* | 143:*) msg="worktree check: no answer within 5 s" ;;
            *) msg="worktree check: scripts/lib/t3-start-check.py gives no answer; restore it in this checkout" ;;
        esac
    fi
    warn "$msg; allowed"
    record_launch unchecked "${tool_use_id:-none}:1" "" "" "" "" "" worktree-in-use-unchecked
}

if [ "$native_subagent" = 1 ]; then
    worktree_ceiling_denial
    exit 0
fi
worktree_ceiling_denial
worktree_in_use_denial

drivers='{}'
if [ -f "$t3_settings" ] && [ -r "$t3_settings" ] && [ ! -L "$t3_settings" ]; then
    # read-sink-ok: reads only providerInstances[id].driver strings from T3 settings to map custom instance IDs to their driver; never executed or sent anywhere
    drivers=$(jq -c '(.providerInstances // {}) | if type == "object" then with_entries(.value |= (if type == "object" and (.driver | type == "string") then .driver else null end)) else {} end' "$t3_settings" 2>/dev/null) || drivers='{}'  # swallow-ok: unreadable optional settings file falls back to empty driver map
fi

inherited_raw="$caller_hint"
if [ -z "$inherited_raw" ] && [ -n "${WORKER_SESSION_LANE:-}" ]; then
    case "$WORKER_SESSION_LANE" in
        antigravity-t3*) inherited_raw="antigravity" ;;
        codex-t3) inherited_raw="$WORKER_SESSION_LANE" ;;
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
          elif ($v == "codex" or ($v | startswith("codex_")) or ($v | startswith("codex-")) or $v == "openai-codex" or $v == "openai_codex" or $v == "openai") then "codex"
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
    def reason_lines:
        if type == "string" then
          [split("\n")[] | select(test("^[ \\t]*(>[ \\t]*)*(```|~~~|REASON:|ESCALATION:|\\*\\*(Reason:|Tier:|Effort exception:)\\*\\*)")) | .[0:1000] | clean]
          | .[0:200] | join("\u001e")
        else "" end;
    def builtin_inst:
        ascii_downcase | test("^((codex|antigravity|agy|claude|claudeagent)([_-].+)?)$");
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
           $model, ($s.options | effort_of($key) | clean), $shown_inst, ($role_raw | clean), $key, $pfam, $vinst, $conflict, $raw_inst, $raw_prov, ($msg | reason_lines)] | join("\u001f");
    .tool_name as $t | .tool_input // {}
    | if ($t | endswith("__create_threads")) then (.threads // [] | .[] | select(type == "object") | one(.target; "providerInstanceId"; "driverKind"; .prompt; ""))
      elif ($t | endswith("__delegate_task")) then one(.target; "providerInstanceId"; "driverKind"; .task; .role)
      else one(.modelSelection; "instanceId"; "provider"; .message; "") end
' 2>/dev/null) || exit 0  # swallow-ok: malformed launch shapes fail open
[ -n "$launches" ] || exit 0

kind_known() {
    local rc
    command -v node >/dev/null 2>&1 || return 2
    run_bounded 100 node "$route_js" explain "$1" </dev/null || return 2
    rc=$bounded_rc
    [ "$rc" = 0 ] && return 0
    case "$rc:$bounded_err" in 1:"route: no row for "*) return 1 ;; esac
    case "$rc" in 124 | 137 | 143) return 3 ;; esac
    return 2
}

run_router() {
    route_out=""; route_rc=1
    run_bounded 100 node "$route_js" "$@" || return 1
    route_out=$bounded_out; route_rc=$bounded_rc
}

keep_unchecked() {
    local class verdict
    if [ "$pfam" != "claude" ]; then
        class=${HIMMEL_ROUTE_CLASS:-}
        if [ -z "$class" ] && [ -n "$payload_cwd" ]; then
            run_bounded 50 bash "$repo/scripts/guardrails/graphify-fence.sh" --classify-walkup "$payload_cwd" \
                && [ "$bounded_rc" = "0" ] && class=${bounded_out%%$'\n'*}
        fi
        verdict=$(jq -r --arg c "$class" 'first(.rules[] | select(.corpus == $c and .provider == "*" and (.purpose == "*" or .purpose == "inference"))) | .verdict' "$repo/scripts/guardrails/egress-matrix.json" 2>/dev/null)  # swallow-ok: an unreadable matrix is no allow, so the launch is denied
        case "$verdict" in
            allow|allow+log) ;;
            *)
                denials="$denials- $label: DENIED keep-unchecked ($1): the egress check could not run for class ${class:-<none>}, which is not open to every provider; a reason does not lift it. Retry when the router answers."$'\n'
                record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" keep-unchecked
                return 0
                ;;
        esac
    fi
    warn "route check could not run ($1); allowed"
    record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "$1"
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

profile_map=$(jq -c '{map: (.claude_instances // empty), kinds: [.rows[].kinds[]]}' "$repo/scripts/lanes/routing-table.json" 2>/dev/null) || profile_map=""  # swallow-ok: an unreadable map refuses the bare instance below

retired_map=$(jq -nr --slurpfile c "$repo/scripts/lanes/plugin-profiles.json" --slurpfile a "$repo/scripts/t3/antigravity-profiles.json" '({claudeAgent: $c[0], antigravity: $a[0]} | to_entries[]) | .key as $h | .value.profiles | to_entries[] | select(.value == null or ((.value | type) == "object" and .value.t3Entry == false)) | "\($h)_\(.key)=\(if .value.replacedBy then "\($h)_\(.value.replacedBy)" else "" end)"' 2>/dev/null) || retired_map=""  # swallow-ok: an unreadable registry names no retired entry, T3 itself refuses a launch on a removed one

check_retired() {
    local row
    retired_hard=""
    for row in $retired_map; do
        [ "${row%%=*}" = "${raw_inst%_relay}" ] || continue
        if [ -n "${row#*=}" ]; then
            retired_hard="names $raw_inst, which has no T3 entry any more. Set the instance to ${row#*=}."
        else
            retired_hard="names $raw_inst, which has no T3 entry any more and none replaces it: start that profile from a terminal."
        fi
    done
}

check_profile() {
    local named="${raw_inst%_relay}" bare=0 allowed need
    profile_hard="" profile_soft=""
    case "$pfam" in
        claude) ;;
        '') ;;
        *) return 0 ;;
    esac
    case "$(printf '%s' "$named" | tr '[:upper:]' '[:lower:]')" in '' | claudeagent | claude | anthropic | native) bare=1 ;; esac
    if [ -z "$profile_map" ]; then
        [ "$bare" = 0 ] || profile_hard="cannot be checked: claude_instances in scripts/lanes/routing-table.json cannot be read, so the bare or unnamed claudeAgent instance is refused."
        return 0
    fi
    allowed=$(printf '%s' "$profile_map" | jq -r --arg k "$kind" '.kinds as $all | if .map[$k] then .map[$k] | join(" ") elif ($all | index($k)) then "any" else "" end' 2>/dev/null)  # swallow-ok: no answer refuses the bare instance
    case "$allowed" in
        any) return 0 ;;
        '')
            [ "$bare" = 0 ] || profile_hard="names no kind the routing table has, so the bare or unnamed claudeAgent instance is refused: open the first message with ROUTE: <kind> and name that kind's worker profile."
            return 0
            ;;
    esac
    case " $allowed " in *" $named "*) return 0 ;; esac
    need="states kind $kind, which runs on the worker profile ${allowed// / or }, not on ${raw_inst:-an unnamed (inherited) instance}. Set modelSelection.instanceId (or target.providerInstanceId) to ${allowed%% *}."
    if [ "$bare" = 1 ]; then
        profile_hard="$need A REASON line does not lift this for the bare or unnamed claudeAgent instance."
    else
        profile_soft="$need"
    fi
}

while IFS=$'\037' read -r route_line model effort instance role knob pfam verify_inst conflict raw_inst raw_prov reason_text; do
    n=$((n + 1))
    key="${tool_use_id:-none}:$n"
    kind=""
    case "$route_line" in 'ROUTE:'*) kind=$(printf '%s' "${route_line#ROUTE:}" | awk '{print $1}') ;; *) route_line="" ;; esac
    label="thread $n${instance:+ on $instance}"
    reason_text=$(printf '%s' "$reason_text" | tr '\036' '\n')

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
    model_lc=$(printf '%s' "$model" | tr '[:upper:]' '[:lower:]')
    case "$model_lc" in
        gemini-pro-orchestrator*) warn "$label names $model: an Antigravity orchestrator pair has fixed effort and is unpriced" ;;
    esac
    if [ -n "$model" ] && [ "$pfam" = "grok" ]; then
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
    check_retired
    if [ -n "$retired_hard" ]; then
        denials="$denials- $label $retired_hard"$'\n'
        record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" wrong-profile
        continue
    fi
    check_profile
    if [ -n "$profile_hard" ]; then
        denials="$denials- $label $profile_hard"$'\n'
        record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" wrong-profile
        continue
    fi
    gap="" gap_code="" unranked=0 known=0
    routes_hint='node scripts/lanes/route.mjs routes'
    if [ -n "$model" ] && ! is_routed_target "$model_lc" "$pfam"; then unranked=1; fi
    roles=$(roles_for_kind "$kind")
    role_ok=1
    case " $roles " in *" $role "*) ;; *) role_ok=0 ;; esac
    if [ -z "$model" ]; then
        gap="names no model: a hook cannot see the model a thread would inherit. Name modelSelection.model (or target.model) and its effort option, as the route gives them ($routes_hint)."
        gap_code="no-model"
    elif [ -z "$route_line" ] || [ -z "$kind" ]; then
        gap="has no route: open the thread's first message with a line ROUTE: <kind> ($routes_hint lists the kinds)."
        gap_code="no-route"
    elif [ -n "$role" ] && [ -n "$roles" ] && [ "$role_ok" = 0 ]; then
        gap="states kind $kind with delegate_task role $role: kind $kind takes role $(printf '%s' "$roles" | sed 's/ / or /'). Fix the ROUTE line or the role."
        gap_code="role-mismatch"
    elif [ "$unranked" = 1 ]; then
        kind_known "$kind" || known=$?
        if [ "$known" = 3 ]; then
            keep_unchecked "the router did not answer within 10 s"
            continue
        fi
        if [ "$known" = 1 ]; then
            gap="states kind $kind, which the routing table does not have: open the first message with ROUTE: <kind> ($routes_hint lists the kinds)."
            gap_code="unknown-kind"
        fi
    elif [ -z "$effort" ]; then
        gap="names model $model with no effort: name its effort option ({\"id\":\"$knob\",\"value\":\"<effort>\"}) as the route for kind $kind gives it ($routes_hint)."
        gap_code="no-effort"
    fi

    if [ -z "$gap" ] && [ -n "$profile_soft" ]; then
        gap="$profile_soft"
        gap_code="wrong-profile"
    fi

    if ! command -v node >/dev/null 2>&1 || [ ! -f "$route_js" ]; then
        keep_unchecked "router unavailable"
        continue
    fi
    args=(verify --helper --keep-line --model "${model:-inherit}" --tool-use-id "$key")
    [ -z "$route_line" ] || args+=(--route-line "$route_line")
    if [ -n "$effort" ]; then
        args+=(--effort "$effort")
    elif [ -n "$model" ] && [ "$unranked" = 0 ]; then
        args+=(--need-effort)
    fi
    [ -z "$verify_inst" ] || args+=(--instance "$verify_inst")
    case "${tool##*__}" in t3_thread_launch | create_threads) args+=(--role t3) ;; esac
    [ -z "$session_id" ] || args+=(--session "$session_id")
    [ -z "${HIMMEL_ROUTE_TRUST:-}" ] || args+=(--session-trust "$HIMMEL_ROUTE_TRUST")
    if [ -n "${HIMMEL_ROUTE_CLASS:-}" ]; then
        args+=(--class "$HIMMEL_ROUTE_CLASS")
    elif [ -n "$payload_cwd" ]; then
        args+=(--cwd "$payload_cwd")
    fi
    [ -z "$reason_text" ] || args+=(--reason-stdin)
    run_router "${args[@]}" <<< $'.\n'"$reason_text"
    keep_line=""; json=$route_out
    case "$route_out" in
        'keep: '*)
            keep_line=${route_out%%$'\n'*}
            case "$route_out" in *$'\n'*) json=${route_out#*$'\n'} ;; *) json="" ;; esac ;;
    esac
    case "$keep_line:$route_rc" in
        'keep: refuse '*:*|*:3)
            detail=${keep_line#keep: refuse }
            [ -n "$detail" ] || detail=$(printf '%s' "$json" | jq -r '.route.refusal + " " + .route.next' 2>/dev/null)  # swallow-ok: the deny stands without its detail
            denials="$denials- $label: DENIED by a KEEP rule ($detail); a reason does not lift it (budget or egress block)."$'\n'
            record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" keep
            continue
            ;;
    esac
    case "$route_rc" in
        124|137|143) why="the router did not answer within 10 s" ;;
        *) why="the router exited $route_rc with no answer" ;;
    esac
    case "$keep_line" in
        'keep: pass' | 'keep: refuse '*) ;;
        *) keep_unchecked "$why"; continue ;;
    esac
    if [ -z "$json" ] || ! printf '%s' "$json" | jq -e 'type == "object"' >/dev/null 2>&1; then
        warn "route check could not run ($why); allowed"
        record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "router exit $route_rc"
        continue
    fi
    printf '%s\n' "$bounded_err" | grep '^route-deviation: ' >&2
    if [ "$unranked" = 1 ] && [ -z "$gap" ]; then
        if [ "$known" = 0 ]; then
            record_launch allowed "$key" "$kind" "$model" "$effort" "$instance" "$role" unranked-harness
        else
            warn "route check could not tell whether kind $kind is known; allowed"
            record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "kind not checked"
        fi
        continue
    fi
    case "$route_rc" in
        0)
            if [ -z "$gap" ] || printf '%s' "$json" | jq -e '(.reason // .deviation.reason) != null' >/dev/null 2>&1; then
                record_launch allowed "$key" "$kind" "$model" "$effort" "$instance" "$role"
                continue
            fi
            ;;
        1)
            if ! printf '%s' "$json" | jq -e '.ok == false' >/dev/null 2>&1; then
                warn "route check could not run (the router exited 1 with no refusal); allowed"
                record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "router exit 1"
                continue
            fi
            ;;
        *)
            warn "route check could not run (the router exited $route_rc); allowed"
            record_launch unchecked "$key" "$kind" "$model" "$effort" "$instance" "$role" "router exit $route_rc"
            continue
            ;;
    esac
    if [ -n "$gap" ]; then
        why=$(printf '%s' "$json" | jq -r 'if .reason_error then " The reason given was not counted (\(.reason_error))." else "" end' 2>/dev/null)  # swallow-ok: the deny stands without the detail
        denials="$denials- $label $gap$why To launch anyway add a line REASON: <why> to the first message."$'\n'
        record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" "$gap_code"
        continue
    fi
    line=$(printf '%s' "$json" | jq -r --arg label "$label" '
        ((if .reason_error then " The reason given was not counted (\(.reason_error))." else "" end)
         + " To launch anyway add a line REASON: <why> to the first message.") as $why
        | if .route.refusal then "- \($label): route refused (\(.route.refusal), rule \(.route.rule)): \(.route.next).\($why)"
        else "- \($label) is off its route (rule \(.route.rule), kind \(.kind)): the route is model \(.route.model // .route.alias) at effort \(.route.effort); this launch has \([.differences[] | "\(.field) \(.given)"] | join(", ")). Launch it with modelSelection.model \(.route.model // .route.alias) and the effort option \(.route.effort).\($why)"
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
[ -z "$denials" ] || emit_deny_and_exit
[ -z "$worktree_note" ] || jq -nc --arg note "$worktree_note" '{hookSpecificOutput: {hookEventName: "PreToolUse", additionalContext: $note}}'
exit 0
