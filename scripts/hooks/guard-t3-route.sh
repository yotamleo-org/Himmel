#!/usr/bin/env bash
# guard-t3-route.sh — PreToolUse hook on the T3 launch tools (t3_thread_launch,
# create_threads and delegate_task, under the mcp__t3-code__, mcp__t3_code__ and
# mcp__t3_code_direct__ prefixes): the T3 route check of the router design
# ("Enforcement and record", item 3, of the router design). It sits beside
# guard-t3-thread-tools.sh and not inside it: that guard is a fence that fails
# closed, and this check fails open.
#
# Per thread the call starts, it reads the first line of the thread's first
# message (t3_thread_launch .message, delegate_task .task, a create_threads
# entry's .message, .task or .prompt), which must be `ROUTE: <kind>` in the
# helper forms of scripts/lanes/route.mjs, the model (.modelSelection.model or
# .target.model) and the effort (an options entry with id effort,
# reasoningEffort or thought_level, as an array of {id, value} or an object).
# It refuses:
#   - a launch from a leaf helper session (leaf helpers never delegate);
#   - a launch that names no model, names an Antigravity orchestrator pair, or
#     names no ROUTE line;
#   - a Claude, Codex or Antigravity/Gemini model with no effort, or whose model
#     or effort fails `route.mjs verify --helper` for the ROUTE line;
#   - a delegate_task whose role does not match the stated kind: design, spec,
#     audit, docs and docs-leg take role design or review; build and ui-implement
#     take role implementation.
# A launch onto an unranked external harness (e.g. grok or cursor) still needs a
# kind the routing table has (route.mjs explain).
#
# It never rewrites a call. A refusal exits 2 with a JSON deny, names the exact
# replacement and the bypass. It allows the call when the check itself cannot
# run (no jq, an unreadable payload, no node, a router with no answer) and
# appends an unchecked row when it can. A router that hangs is stopped by the
# hook timeout in .claude/settings.json, and a timed-out hook lets the call run.
#
# Record: one `t3-launch` row per thread to the route ledger
# (HIMMEL_ROUTE_LEDGER, else $HIMMEL_USAGE_STORE/route-ledger.jsonl, else
# ~/.himmel/state/usage/route-ledger.jsonl): the stated kind, the model, the
# effort, the instance, the role, the launching session and the outcome
# (allowed, refused, bypass, unchecked). When any thread of a call is refused
# the whole call is, so every row of that call says refused. No prompt text.
#
# Bypass: ROUTE_GUARD_OK=1 in the launching shell allows and runs
# `route.mjs record --bypass` per thread.
#
# Bash 3.2-compatible. Exit codes: 0 allow; 2 deny.
set -uo pipefail

warn() { echo "guard-t3-route: $*" >&2; }

input=$(cat 2>/dev/null || true)  # swallow-ok: an unreadable stdin is an empty payload, which allows
command -v jq >/dev/null 2>&1 || exit 0
[ -n "$input" ] || exit 0

tool=$(printf '%s' "$input" | jq -r '.tool_name | strings' 2>/dev/null) || exit 0  # swallow-ok: an unreadable payload is not a T3 launch the check can read, so it allows
case "$tool" in
    mcp__t3-code__* | mcp__t3_code__* | mcp__t3_code_direct__*) ;;
    *) exit 0 ;;
esac
case "${tool##*__}" in
    t3_thread_launch | create_threads | delegate_task) ;;
    *) exit 0 ;;
esac

session_id=$(printf '%s' "$input" | jq -r '.session_id | strings' 2>/dev/null)  # swallow-ok: an unreadable id is an empty id; the row only loses a key
tool_use_id=$(printf '%s' "$input" | jq -r '.tool_use_id | strings' 2>/dev/null)  # swallow-ok: an unreadable id is an empty id; the row only loses a key
payload_caller=$(printf '%s' "$input" | jq -r '.caller_model | strings' 2>/dev/null)  # swallow-ok: absent on non-Antigravity callers

launches=$(printf '%s' "$input" | jq -r '
    def clean: if type == "string" then gsub("[[:cntrl:]]"; " ") else "" end;
    def first_line: if type == "string" then (split("\n")[0] | sub("\r$"; "")) else "" end;
    def knob($model; $instance):
        ($instance | ascii_downcase) as $i | ($model | ascii_downcase) as $m
        | if ($i | startswith("antigravity")) then "thought_level"
          elif $i == "codex" or $i == "claudex" then "reasoningEffort"
          elif ($m | startswith("gemini-")) then "thought_level"
          elif ($m | startswith("gpt-")) then "reasoningEffort"
          elif ($i | startswith("claude")) or ($m | test("^(claude-|sonnet|haiku|opus|fable)")) then "effort"
          else "" end;
    def effort_of($key):
        if type == "array" then
          (map(select(type == "object" and (if $key != "" then .id == $key else
             (.id == "effort" or .id == "reasoningEffort" or .id == "reasoning_effort" or .id == "thought_level") end)) | .value) | first // "")
        elif type == "object" then
          (if $key != "" then .[$key] else (.effort // .reasoningEffort // .reasoning_effort // .thought_level) end) // ""
        else "" end;
    def sel: (.modelSelection // .target // {}) | if type == "object" then . else {} end;
    def one($msg):
        sel as $s
        | ($s.model | clean) as $model
        | (($s.instanceId // $s.providerInstanceId) | clean) as $instance
        | knob($model; $instance) as $key
        | [($msg | first_line | clean),
           $model, ($s.options | effort_of($key) | clean), $instance, (.role | clean), $key] | join("\u001f");
    .tool_name as $t | .tool_input // {}
    | if ($t | endswith("__create_threads")) then (.threads // [] | .[] | select(type == "object") | one(.message // .task // .prompt))
      elif ($t | endswith("__delegate_task")) then one(.task)
      else one(.message) end
' 2>/dev/null) || exit 0
[ -n "$launches" ] || exit 0

repo="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)"  # swallow-ok: a missing repo path makes the router missing, which allows with an unchecked row
route_js="$repo/scripts/lanes/route.mjs"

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
    local m i
    m=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    i=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
    is_claude_model "$m" && return 0
    case "$m" in gpt-* | gemini-*) return 0 ;; esac
    case "$i" in claude* | codex | antigravity | antigravity_*) return 0 ;; esac
    return 1
}

is_leaf_caller() {
    local cm ce
    [ "${HIMMEL_SESSION_CLASS:-}" = "leaf" ] && return 0
    cm=$(printf '%s' "${payload_caller:-${HIMMEL_SESSION_MODEL:-${CLAUDE_MODEL:-}}}" | tr '[:upper:]' '[:lower:]')
    ce=$(printf '%s' "${HIMMEL_SESSION_EFFORT:-}" | tr '[:upper:]' '[:lower:]')
    case "$cm" in
        claude-haiku-* | haiku | haiku[!a-z0-9]* | gpt-6-luna* | gemini-4-hydrogen-low | gemini-4-hydrogen-tiered-low) return 0 ;;
        gemini-4-hydrogen) [ "$ce" = "low" ] && return 0 ;;
    esac
    return 1
}

roles_for_kind() {
    case "$1" in
        design | spec | audit | docs | docs-leg) printf 'design review' ;;
        build | ui-implement) printf 'implementation' ;;
    esac
}

denials="" n=0 over='Deliberate override: ROUTE_GUARD_OK=1 in the launching shell.'
while IFS=$'\037' read -r route_line model effort instance role knob; do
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

    if is_leaf_caller; then
        denials="$denials- $label: leaf helpers never delegate (caller ${payload_caller:-${HIMMEL_SESSION_MODEL:-${CLAUDE_MODEL:-leaf}}}). Return the gap to the parent session."$'\n'
        record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" leaf-caller
        continue
    fi
    if [ -z "$model" ]; then
        denials="$denials- $label names no model: a hook cannot see the model a thread would inherit. Name modelSelection.model (or target.model) and its effort option, as the route gives them (node scripts/lanes/route.mjs routes)."$'\n'
        record_launch refused "$key" "$kind" "" "$effort" "$instance" "$role" no-model
        continue
    fi
    case "$(printf '%s' "$model" | tr '[:upper:]' '[:lower:]')" in
        gemini-pro-orchestrator*)
            denials="$denials- $label names $model: Antigravity orchestrator pairs have fixed effort and are ineligible for routed roles. Name gemini-4-neon, gemini-4-carbon or gemini-4-hydrogen with its thought_level option."$'\n'
            record_launch refused "$key" "$kind" "$model" "$effort" "$instance" "$role" orchestrator-pair
            continue
            ;;
    esac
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
    if ! is_routed_target "$model" "$instance"; then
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
    [ -z "$instance" ] || args+=(--instance "$instance")
    case "${tool##*__}" in t3_thread_launch | create_threads) args+=(--role t3) ;; esac
    [ -z "$session_id" ] || args+=(--session "$session_id")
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
        case "$instance:$(printf '%s' "$model" | tr '[:upper:]' '[:lower:]')" in
            codex:* | *:gpt-*) ask_args+=(--lane codex-t3) ;;
            antigravity*:* | *:gemini-*) ask_args+=(--lane antigravity-t3) ;;
        esac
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
msg="guard-t3-route: T3 launch DENIED ($tool):
${denials}Routes: node scripts/lanes/route.mjs routes. $over"
reason_json=$(printf '%s' "$msg" | jq -Rs . 2>/dev/null) || reason_json='"guard-t3-route: T3 launch off its route DENIED (ROUTE_GUARD_OK=1 to override)"'  # swallow-ok: a failed encode falls back to the short message
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason_json"
printf '%s\n' "$msg" >&2
exit 2
