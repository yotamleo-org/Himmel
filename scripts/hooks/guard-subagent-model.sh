#!/usr/bin/env bash
# guard-subagent-model.sh — PreToolUse hook (matcher "Agent"): structural
# enforcement of root CLAUDE.md's "Every dispatch names an explicit model" rule
# and of the helper route check: scripts/lanes/route.mjs recommends a model (and
# an effort where the Agent tool offers one) from the call's ROUTE line or agent
# type, and a call off that recommendation passes only with a one-line reason
# (`REASON: <why>`, or a legacy spelling such as `ESCALATION:`; decision 2074).
# The router reads and validates the reason; this hook only picks the lines out.
#
# WHY NOW: a 24h/4.40e9-token measurement found subagents at 50.06% of raw
# spend, with subagent_type "general-purpose" alone at 49.85% — the dominant
# shape is the unnamed-model, generic-worker dispatch this hook targets.
#
# OWNERSHIP: this hook owns "a model must be named" and the route check;
# guard-agent-model.sh owns the judge and closure pins. Neither repeats the
# other's check.
#
# UNNAMED MODEL: tool_input.model is absent, null, empty or whitespace-only,
# tool_input.subagent_type is not "fork" (a fork inherits the parent model) and
# not a named agent whose own file pins sonnet or haiku, and the prompt carries
# no valid reason: DENIED. With a reason the call inherits the caller's Claude
# model (`verify --inherit-claude`).
#
# KEEP (never lifted by a reason): the router's `keep: refuse` line or exit 3 (a
# spent bank, an egress deny) is a deny. A router that is missing, crashes or
# hangs before its `keep:` line also denies (`keep-unchecked`) a model that is
# not Claude's in a session whose class the egress matrix does not open to every
# provider. A Claude model falls open there.
#
# A model that is not Claude's cannot run in process, so it is denied
# `unrunnable-in-process` with or without a reason (use a T3 thread).
#
# Escape hatches (set in the shell that LAUNCHED Claude Code; session-sticky):
#   SUBAGENT_MODEL_OK=1  lets the unnamed-model deny through; the route check runs.
#   ROUTE_GUARD_OK=1     skips the whole route check, KEEP included.
#
# FAIL-OPEN ON EVERYTHING ELSE: unreadable/unparseable stdin, a non-Agent tool,
# missing tool_input, a wrong-typed model/subagent_type, any jq failure — all
# exit 0 silently. This is a workflow nudge (scripts/hooks/CLAUDE.md's
# fail-open-vs-closed rule), not a security fence, KEEP excepted.
#
# Bash 3.2-compatible. Exit codes: 0 allow; 2 deny.
set -uo pipefail

warn() { echo "guard-subagent-model: $*" >&2; }

agent_pins_cheap_model() {
    local root f m
    case "$1" in ''|*[!a-z0-9-]*|general-purpose|claude|explore|fork) return 1 ;; esac
    for root in "${CLAUDE_PROJECT_DIR:-}" "${HOME:-}"; do
        f="$root/.claude/agents/$1.md"
        [ -n "$root" ] && [ -f "$f" ] || continue
        m=$(awk 'NR == 1 { if ($0 !~ /^---[[:space:]]*$/) exit; next } /^---[[:space:]]*$/ { exit } /^model:/ { v = $0; sub(/^model:/, "", v); sub(/[[:space:]]+#.*$/, "", v); gsub(/["\047[:space:]]/, "", v); print tolower(v); exit }' "$f")
        case "$m" in
            sonnet|haiku) return 0 ;;
        esac
        return 1
    done
    return 1
}

emit_deny() {
    local reason_json
    reason_json=$(printf '%s' "$1" | jq -Rs . 2>/dev/null) || reason_json="\"$2\""  # swallow-ok: a failed encode falls back to the short message
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":%s}}\n' "$reason_json"
    printf '%s\n' "$1" >&2
    exit 2
}

ledger_file() {
    if [ -n "${HIMMEL_ROUTE_LEDGER:-}" ]; then printf '%s' "$HIMMEL_ROUTE_LEDGER"
    elif [ -n "${HIMMEL_USAGE_STORE:-}" ]; then printf '%s' "$HIMMEL_USAGE_STORE/route-ledger.jsonl"
    else printf '%s' "${HOME:-}/.himmel/state/usage/route-ledger.jsonl"
    fi
}

note_unchecked() {
    local path now
    warn "route check could not run ($1); allowed"
    path=$(ledger_file)
    mkdir -p "$(dirname "$path")" 2>/dev/null || return 0  # swallow-ok: the row is a trace, a failed append never changes the answer
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    jq -nc --arg t "$now" --arg s "$session_id" --arg u "$tool_use_id" --arg r "$1" --arg h "${HOSTNAME:-}" \
        '{v:1,ts:$t,host:$h,source:"guard-subagent-model",kind:"unchecked",event:"unchecked",time:$t,session:$s,tool_use_id:$u,key:$u,reason:$r}' >> "$path" 2>/dev/null || return 0  # swallow-ok: the row is a trace, a failed append never changes the answer
}

is_claude_model() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        ''|inherit|claude-*|anthropic/claude*|haiku|haiku[!a-z0-9]*|sonnet|sonnet[!a-z0-9]*|opus|opus[!a-z0-9]*|fable|fable[!a-z0-9]*) return 0 ;;
    esac
    return 1
}

run_bounded() {
    local limit="$1" outf errf pid dog
    shift
    bounded_out=""; bounded_err=""; bounded_rc=1
    outf=$(mktemp -t guard-subagent-route.XXXXXX) || return 1
    errf=$(mktemp -t guard-subagent-route.XXXXXX) || { rm -f "$outf"; return 1; }
    "$@" >"$outf" 2>"$errf" &
    pid=$!
    ( n=0; while [ "$n" -lt "$limit" ] && kill -0 "$pid" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &  # swallow-ok: the watchdog only stops a hung child
    dog=$!
    wait "$pid" 2>/dev/null; bounded_rc=$?
    kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null
    bounded_out=$(cat "$outf" 2>/dev/null); bounded_err=$(cat "$errf" 2>/dev/null); rm -f "$outf" "$errf"  # swallow-ok: an unreadable answer is read as no answer
    return 0
}

run_router() {
    route_out=""; route_rc=1
    run_bounded 100 node "$route_js" "$@" || return 1
    route_out=$bounded_out; route_rc=$bounded_rc
}

keep_unchecked() {
    local class verdict
    if is_claude_model "$model_trimmed"; then note_unchecked "$1"; return 0; fi
    class=${HIMMEL_ROUTE_CLASS:-}
    if [ -z "$class" ] && [ -n "$cwd" ]; then
        run_bounded 50 bash "$repo/scripts/guardrails/graphify-fence.sh" --classify-walkup "$cwd" \
            && [ "$bounded_rc" = "0" ] && class=${bounded_out%%$'\n'*}
    fi
    verdict=$(jq -r --arg c "$class" 'first(.rules[] | select(.corpus == $c and .provider == "*" and (.purpose == "*" or .purpose == "inference"))) | .verdict' "$repo/scripts/guardrails/egress-matrix.json" 2>/dev/null)  # swallow-ok: an unreadable matrix is no allow, so the call is denied
    case "$verdict" in
        allow|allow+log) note_unchecked "$1"; return 0 ;;
    esac
    emit_deny "guard-subagent-model: helper call DENIED keep-unchecked ($1): the egress check could not run for model $model_trimmed in class ${class:-<none>}, and that class is not open to every provider. A reason does not lift it; retry when the router answers." \
        "guard-subagent-model: helper call DENIED keep-unchecked"
}

unnamed_deny() {
    local shape="${subagent_type:-<no-subagent_type>}/<no-model>"
    emit_deny "guard-subagent-model: unnamed-model Agent dispatch DENIED ($shape) — an Agent dispatch with no model silently inherits the PARENT session's model, billing the scarcer parent tier for work that may not need it (root CLAUDE.md: \"Every dispatch names an explicit model\"). Pass an explicit model on this dispatch, or add a line REASON: <why>; /lanes lists the live tiers/lanes available on this machine. subagent_type \"fork\" is exempt (it inherits the parent model). Deliberate override: relaunch with SUBAGENT_MODEL_OK=1 in the launching shell." \
        "guard-subagent-model: unnamed-model Agent dispatch DENIED — pass an explicit model (SUBAGENT_MODEL_OK=1 to override)"
}

route_check() {
    local prompt first_line route_line delta effort mark why keep_line json detail
    local -a args
    route_js="$repo/scripts/lanes/route.mjs"
    session_id=$(printf '%s' "$input" | jq -r '.session_id | strings' 2>/dev/null)  # swallow-ok: an unreadable id is an empty id; the row only loses a key
    tool_use_id=$(printf '%s' "$input" | jq -r '.tool_use_id | strings' 2>/dev/null)  # swallow-ok: an unreadable id is an empty id; the row only loses a key
    cwd=$(printf '%s' "$input" | jq -r '.cwd | strings' 2>/dev/null)  # swallow-ok: an unreadable cwd is no cwd, so no walk-up class is asked for
    prompt=$(printf '%s' "$input" | jq -r '.tool_input.prompt | strings' 2>/dev/null)  # swallow-ok: an unreadable prompt is no ROUTE line, which the router refuses or allows by its own rule
    first_line=${prompt%%$'\n'*}
    first_line=${first_line%$'\r'}
    route_line=""
    case "$first_line" in 'ROUTE: '*) route_line=$first_line ;; esac

    if [ "${ROUTE_GUARD_OK:-0}" != "1" ] && ! command -v node >/dev/null 2>&1; then
        keep_unchecked "node is not on PATH"
        return 0
    fi

    if [ "${ROUTE_GUARD_OK:-0}" = "1" ]; then
        warn "ROUTE_GUARD_OK=1 — route check skipped by explicit session override"
        args=(record --bypass --route-line "$route_line")
        [ -z "$session_id" ] || args+=(--session "$session_id")
        [ -z "$tool_use_id" ] || args+=(--tool-use-id "$tool_use_id")
        run_router "${args[@]}"
        [ "$route_rc" = "0" ] || warn "ROUTE_GUARD_OK=1 — the bypass row could not be recorded (router exit $route_rc)"
        return 0
    fi

    args=(verify --helper --keep-line)
    [ -z "$subagent_type" ] || args+=(--agent-type "$subagent_type")
    [ -z "$route_line" ] || args+=(--route-line "$route_line")
    if [ -n "$model_trimmed" ]; then args+=(--model "$model_trimmed"); else args+=(--inherit-claude); fi
    effort=$(printf '%s' "$input" | jq -r '.tool_input.effort | strings' 2>/dev/null)  # swallow-ok: an unreadable effort is no effort; the router decides whether that is allowed
    [ -z "$effort" ] || args+=(--effort "$effort")
    if [ "${HIMMEL_ROUTE_EFFORT_FIELD:-}" = "1" ] && [ -z "${CLAUDE_CODE_EFFORT_LEVEL:-}" ]; then args+=(--need-effort); fi
    [ -z "$session_id" ] || args+=(--session "$session_id")
    [ -z "$tool_use_id" ] || args+=(--tool-use-id "$tool_use_id")
    [ -z "${HIMMEL_ROUTE_TRUST:-}" ] || args+=(--session-trust "$HIMMEL_ROUTE_TRUST")
    if [ -n "${HIMMEL_ROUTE_CLASS:-}" ]; then
        args+=(--class "$HIMMEL_ROUTE_CLASS")
    elif [ -n "$cwd" ]; then
        args+=(--cwd "$cwd")
    fi
    [ -z "$reason_text" ] || args+=("--reason=
$reason_text")
    if [ -z "$route_line" ]; then
        delta=$(printf '%s' "$input" | jq -r '.tool_input.prompt | strings | split("\n")[] | capture("^[ \\t]*DELTA-JUDGE:[ \\t]*(?<r>[0-9a-f]{7,40})[ \\t]*$").r' 2>/dev/null | head -n 1)  # swallow-ok: an unreadable marker is no marker, so a judge call is routed as a typed judge
        [ -z "$delta" ] || args+=(--delta-judge "$delta")
    fi

    run_router "${args[@]}"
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
            emit_deny "guard-subagent-model: helper call DENIED by a KEEP rule ($detail). A reason does not lift a budget or egress block." \
                "guard-subagent-model: helper call DENIED by a budget or egress rule" ;;
    esac
    case "$route_rc" in
        143|137) why="the router did not answer within 10 s" ;;
        *) why="the router exited $route_rc with no answer" ;;
    esac
    if ! printf '%s' "$json" | jq -e 'type == "object"' >/dev/null 2>&1; then
        if [ -n "$keep_line" ]; then note_unchecked "$why"; else keep_unchecked "$why"; fi
        return 0
    fi
    printf '%s\n' "$bounded_err" | grep '^route-deviation: ' >&2
    case "$route_rc" in
        0)
            if [ "$need_reason" = 1 ] && ! printf '%s' "$json" | jq -e '(.reason // .deviation.reason) != null' >/dev/null 2>&1; then
                unnamed_deny
            fi
            return 0 ;;
        1) printf '%s' "$json" | jq -e '.ok == false' >/dev/null 2>&1 || { note_unchecked "the router exited 1 with no refusal"; return 0; } ;;
        *) note_unchecked "the router exited $route_rc"; return 0 ;;
    esac

    is_claude_model "$model_trimmed" || return 0
    mark='Deliberate override: ROUTE_GUARD_OK=1 in the launching shell.'
    deny_msg=$(printf '%s' "$json" | jq -r --arg type "${subagent_type:-<no-subagent_type>}" --arg model "${model_trimmed:-<no-model>}" --arg over "$mark" '
        "Routes: node scripts/lanes/route.mjs routes." as $routes
        | ((if .reason_error then "The reason given was not counted (\(.reason_error)). " else "" end)
           + "To dispatch anyway add a line REASON: <why> to the prompt.") as $why
        | if .route.refusal then
            "guard-subagent-model: helper route refused (\(.route.refusal), rule \(.route.rule), \($type)/\($model)): \(.route.next). \($why) \($routes) \($over)"
          else
            "guard-subagent-model: off-route helper call DENIED (rule \(.route.rule), kind \(.kind)): the route is model \(.route.alias) at effort \(.route.effort); this call has \([.differences[] | "\(.field) \(.given)"] | join(", ")). Re-dispatch with model: \(.route.alias) and effort: \(.route.effort). \($why) "
            + (if .next_rung != null and .kind != "judge" and .kind != "hard-call"
               then "A step up of one rung (to \(.next_rung)) opens the prompt with ROUTE: \(.kind) +1 evidence:<absolute path of a failed check or of this ticket'"'"'s previous leg document>. "
               else "" end)
            + (if .route.class == "leaf"
               then "On a trust-path, vault or PHI diff keep the type and open the prompt with ROUTE: research, model: sonnet, effort: medium. "
               else "" end)
            + "\($routes) \($over)"
          end' 2>/dev/null)
    [ -n "$deny_msg" ] || { note_unchecked "the router answer could not be read"; return 0; }
    emit_deny "$deny_msg" "guard-subagent-model: helper call differs from its route DENIED (add a line REASON: <why>)"
}

input=$(cat 2>/dev/null || true)

command -v jq >/dev/null 2>&1 || exit 0
[ -n "$input" ] || exit 0

if ! tool=$(printf '%s' "$input" | jq -r '.tool_name | select(type == "string") // empty' 2>/dev/null); then
    exit 0
fi
[ "$tool" = "Agent" ] || exit 0

tool_input_type=$(printf '%s' "$input" | jq -r '.tool_input | type' 2>/dev/null) || exit 0
[ "$tool_input_type" = "object" ] || exit 0

model_type=$(printf '%s' "$input" | jq -r '.tool_input.model | type' 2>/dev/null) || exit 0
case "$model_type" in
    null|string) ;;
    *) exit 0 ;;
esac
model=$(printf '%s' "$input" | jq -r '.tool_input.model // empty' 2>/dev/null) || exit 0

subagent_type_type=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type | type' 2>/dev/null) || exit 0
case "$subagent_type_type" in
    null|string) ;;
    *) exit 0 ;;
esac
subagent_type=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // empty' 2>/dev/null) || exit 0

model_trimmed=$(printf '%s' "$model" | tr -d '[:space:]')

repo="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)"  # swallow-ok: a missing repo path makes the router missing, which keep_unchecked judges
reason_text=$(printf '%s' "$input" | jq -r '[.tool_input.prompt | strings | split("\n")[] | select(test("^[ \\t]*(>[ \\t]*)*(```|~~~|REASON:|ESCALATION:|\\*\\*(Reason:|Tier:|Effort exception:)\\*\\*)")) | .[0:1000]] | .[0:200][]' 2>/dev/null)  # swallow-ok: unreadable lines are no reason, which only ever tightens
need_reason=0
if [ -z "$model_trimmed" ] && [ "$subagent_type" != "fork" ] && ! agent_pins_cheap_model "$subagent_type"; then
    if [ "${SUBAGENT_MODEL_OK:-0}" = "1" ]; then
        warn "SUBAGENT_MODEL_OK=1 — the model deny skipped by explicit session override"
    elif printf '%s\n' "$reason_text" | grep -qE 'REASON:|ESCALATION:|\*\*(Reason|Tier|Effort exception):\*\*'; then
        need_reason=1
    else
        unnamed_deny
    fi
fi

[ "$subagent_type" != "fork" ] || exit 0
route_check
if [ "${ROUTE_GUARD_OK:-0}" != "1" ] && ! is_claude_model "$model_trimmed"; then
    emit_deny "guard-subagent-model: helper call DENIED unrunnable-in-process: the in-process Agent tool cannot run model $model_trimmed. Launch it as a T3 thread instead." \
        "guard-subagent-model: helper call DENIED unrunnable-in-process"
fi
exit 0
