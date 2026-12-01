#!/usr/bin/env bash
# guard-subagent-model.sh — PreToolUse hook (matcher "Agent"): structural
# enforcement of root CLAUDE.md's "Every dispatch names an explicit model" rule
# and, after the two denies below, of the helper route check: the call's model
# (and its effort where the Agent tool offers one) must equal the route that
# scripts/lanes/route.mjs gives its ROUTE line or agent type.
#
# WHY NOW: a 24h/4.40e9-token measurement found subagents at 50.06% of raw
# spend, with subagent_type "general-purpose" alone at 49.85% — the dominant
# shape is the unnamed-model, generic-worker dispatch this hook targets.
#
# OWNERSHIP: this hook owns "a model must be named", "a Haiku child is a leaf"
# and the route check; guard-agent-model.sh owns "the named model must not be a
# blocked one" and the judge and closure pins. Neither repeats the other's check.
#
# DENY 1, unnamed model: tool_input.model is absent, null, empty or
# whitespace-only, and tool_input.subagent_type is not "fork" (a fork inherits
# the parent model) and not a named agent whose own file pins sonnet, or haiku
# with Agent disallowed.
#
# DENY 2, Haiku is a leaf: tool_input.model names Haiku (the word haiku, bounded
# by a non-alphanumeric or an end of the value, any case) and subagent_type
# keeps the Agent tool, so the Haiku child could spawn: it is absent, null,
# empty, "general-purpose" or "claude", or it names an agent definition, a *.md
# anywhere under $CLAUDE_PROJECT_DIR/.claude/agents/ first, then
# $HOME/.claude/agents/ (subfolders included), whose frontmatter `name:` (the
# file name when it has none) is the type and leaves Agent available: no
# `tools:` key, or one listing Agent, the old name Task or the `*` wildcard, and
# no `disallowedTools:` naming it. A `#` inside quotes is not a comment. A key's
# value is its own line plus every indented or `- ` continuation line up to the
# next top-level key. The deny names haiku-worker (Agent disallowed). A type
# whose definition omits Agent (edit-runner, haiku-worker), and a type with no
# readable definition file (built-ins such as Explore, plugin agents, a name
# outside [A-Za-z0-9_-]), passes. A hook cannot see the CALLER's model, so a
# Haiku main session is the launcher's half: scripts/lib/subagent-caps.sh.
#
# ROUTE CHECK (after the denies; a fork is exempt): the ROUTE line is the
# prompt's first line, when it starts with `ROUTE: `. With none, a whole-line
# `DELTA-JUDGE: <sha>` or `ESCALATION: <reason>` is passed on in the grammar of
# guard-agent-model.sh. The hook runs `route.mjs verify --helper` under a 10 s
# watchdog: exit 0 allows, exit 1 with a JSON answer that says ok false denies
# naming the replacement and ROUTE_GUARD_OK, anything else allows with one stderr
# line and one `unchecked` ledger row. It never rewrites a call.
#
# Escape hatches (set in the shell that LAUNCHED Claude Code; session-sticky):
#   SUBAGENT_MODEL_OK=1  lets the two model denies through; the route check runs.
#   ROUTE_GUARD_OK=1     skips the route check and records one bypass row.
#
# FAIL-OPEN ON EVERYTHING ELSE: unreadable/unparseable stdin, a non-Agent tool,
# missing tool_input, a wrong-typed model/subagent_type, any jq failure — all
# exit 0 silently. This is a workflow nudge (scripts/hooks/CLAUDE.md's
# fail-open-vs-closed rule), not a security fence.
#
# Bash 3.2-compatible. Exit codes: 0 allow; 2 deny.
set -uo pipefail

warn() { echo "guard-subagent-model: $*" >&2; }

agent_def_keeps_agent() {
    local root f rc
    case "$1" in *[!A-Za-z0-9_-]*) return 1 ;; esac
    for root in "${CLAUDE_PROJECT_DIR:-}" "${HOME:-}"; do
        [ -n "$root" ] && [ -d "$root/.claude/agents" ] || continue
        while IFS= read -r f; do
            [ -f "$f" ] || continue  # fail-open-ok: a workflow nudge (header FAIL-OPEN); an unreadable definition is skipped like a missing one
            rc=0
            awk -v want="$1" -v stem="$(basename "$f" .md)" '
                function uncomment(v,   i, c, q, p) {
                    q = ""; p = " "
                    for (i = 1; i <= length(v); i++) {
                        c = substr(v, i, 1)
                        if (q != "") { if (c == q) q = "" }
                        else if ((c == "\"" || c == "\047") && p ~ /[[:space:],[{(:]/) q = c
                        else if (c == "#" && p ~ /[[:space:]]/) return substr(v, 1, i - 1)
                        p = c
                    }
                    return v
                }
                function has_agent(v, k,   n, a, i, t) {
                    gsub(/\([^)]*\)/, "", v)
                    gsub(/["'\''\[\]{}>|]/, " ", v)
                    n = split(v, a, /[[:space:],]+/)
                    for (i = 1; i <= n; i++) { t = a[i]; sub(/\(.*$/, "", t); if (t == "Agent" || t == "Task" || (t == "*" && k == "tools")) return 1 }
                    return 0
                }
                function take(v) {
                    if (key == "tools") tval = tval " " uncomment(v)
                    if (key == "drop") dval = dval " " uncomment(v)
                }
                NR == 1 { if ($0 !~ /^---[[:space:]]*$/) exit; next }
                /^---[[:space:]]*$/ { done = 1; exit }
                /^[[:space:]]*(#|$)/ { next }
                /^[[:space:]]/ || /^-([[:space:]]|$)/ { take($0); next }
                { key = "" }
                /^name:/ { v = $0; sub(/^name:/, "", v); sub(/[[:space:]]+#.*$/, "", v); gsub(/["'\''[:space:]]/, "", v); name = v }
                /^tools:/ { tools = 1; key = "tools"; v = $0; sub(/^tools:/, "", v); take(v); next }
                /^disallowedTools:/ { key = "drop"; v = $0; sub(/^disallowedTools:/, "", v); take(v); next }
                END {
                    if (!done || (name == "" ? stem : name) != want) exit 2
                    exit (has_agent(dval, "drop") || (tools && !has_agent(tval, "tools"))) ? 1 : 0
                }
            ' "$f" || rc=$?
            case "$rc" in
                0) return 0 ;;
                1) return 1 ;;
            esac
        done < <(find -L "$root/.claude/agents" -type f -name '*.md')
    done
    return 1
}

agent_pins_cheap_model() {
    local root f m
    case "$1" in ''|*[!a-z0-9-]*|general-purpose|claude|explore|fork) return 1 ;; esac
    for root in "${CLAUDE_PROJECT_DIR:-}" "${HOME:-}"; do
        f="$root/.claude/agents/$1.md"
        [ -n "$root" ] && [ -f "$f" ] || continue
        m=$(awk 'NR == 1 { if ($0 !~ /^---[[:space:]]*$/) exit; next } /^---[[:space:]]*$/ { exit } /^model:/ { v = $0; sub(/^model:/, "", v); sub(/[[:space:]]+#.*$/, "", v); gsub(/["\047[:space:]]/, "", v); print tolower(v); exit }' "$f")
        case "$m" in
            sonnet) return 0 ;;
            haiku) agent_def_keeps_agent "$1" && return 1; return 0 ;;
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
    jq -nc --arg t "$now" --arg s "$session_id" --arg u "$tool_use_id" --arg r "$1" \
        '{event:"unchecked",time:$t,session:$s,tool_use_id:$u,key:$u,reason:$r}' >> "$path" 2>/dev/null || return 0  # swallow-ok: the row is a trace, a failed append never changes the answer
}

run_router() {
    local outf pid dog
    route_out=""; route_rc=1
    outf=$(mktemp "${TMPDIR:-/tmp}/guard-subagent-route.XXXXXX") || return 1
    node "$route_js" "$@" >"$outf" 2>/dev/null &
    pid=$!
    ( n=0; while [ "$n" -lt 100 ] && kill -0 "$pid" 2>/dev/null; do sleep 0.1; n=$((n + 1)); done; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &  # swallow-ok: the watchdog only stops a hung router
    dog=$!
    wait "$pid" 2>/dev/null; route_rc=$?
    kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null
    route_out=$(cat "$outf" 2>/dev/null); rm -f "$outf"  # swallow-ok: an unreadable answer is read as no JSON, which allows with an unchecked row
    return 0
}

route_check() {
    local repo prompt first_line route_line markers delta escalation effort cwd mark step why
    local -a args
    repo="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)"  # swallow-ok: a missing repo path makes the router missing, which allows with an unchecked row
    route_js="$repo/scripts/lanes/route.mjs"
    session_id=$(printf '%s' "$input" | jq -r '.session_id | strings' 2>/dev/null)  # swallow-ok: an unreadable id is an empty id; the row only loses a key
    tool_use_id=$(printf '%s' "$input" | jq -r '.tool_use_id | strings' 2>/dev/null)  # swallow-ok: an unreadable id is an empty id; the row only loses a key
    prompt=$(printf '%s' "$input" | jq -r '.tool_input.prompt | strings' 2>/dev/null)  # swallow-ok: an unreadable prompt is no ROUTE line, which the router refuses or allows by its own rule
    first_line=${prompt%%$'\n'*}
    first_line=${first_line%$'\r'}
    route_line=""
    case "$first_line" in 'ROUTE: '*) route_line=$first_line ;; esac

    if ! command -v node >/dev/null 2>&1; then
        [ "${ROUTE_GUARD_OK:-0}" = "1" ] || { note_unchecked "node is not on PATH"; return 0; }
    fi

    if [ "${ROUTE_GUARD_OK:-0}" = "1" ]; then
        warn "ROUTE_GUARD_OK=1 — route check skipped by explicit session override"
        args=(record --bypass --route-line "$route_line")
        [ -z "$session_id" ] || args+=(--session "$session_id")
        [ -z "$tool_use_id" ] || args+=(--tool-use-id "$tool_use_id")
        run_router "${args[@]}"
        return 0
    fi

    args=(verify --helper)
    [ -z "$subagent_type" ] || args+=(--agent-type "$subagent_type")
    [ -z "$route_line" ] || args+=(--route-line "$route_line")
    [ -z "$model_trimmed" ] || args+=(--model "$model_trimmed")
    effort=$(printf '%s' "$input" | jq -r '.tool_input.effort | strings' 2>/dev/null)  # swallow-ok: an unreadable effort is no effort; the router decides whether that is allowed
    [ -z "$effort" ] || args+=(--effort "$effort")
    if [ "${HIMMEL_ROUTE_EFFORT_FIELD:-}" = "1" ] && [ -z "${CLAUDE_CODE_EFFORT_LEVEL:-}" ]; then args+=(--need-effort); fi
    [ -z "$session_id" ] || args+=(--session "$session_id")
    [ -z "$tool_use_id" ] || args+=(--tool-use-id "$tool_use_id")
    [ -z "${HIMMEL_ROUTE_TICKET:-}" ] || args+=(--ticket "$HIMMEL_ROUTE_TICKET")
    [ -z "${HIMMEL_ROUTE_LEG:-}" ] || args+=(--leg "$HIMMEL_ROUTE_LEG")
    [ -z "${HIMMEL_ROUTE_TRUST:-}" ] || args+=(--session-trust "$HIMMEL_ROUTE_TRUST")
    if [ -n "${HIMMEL_ROUTE_CLASS:-}" ]; then
        args+=(--class "$HIMMEL_ROUTE_CLASS")
    else
        cwd=$(printf '%s' "$input" | jq -r '.cwd | strings' 2>/dev/null)  # swallow-ok: an unreadable cwd is no cwd, so no walk-up class is asked for
        [ -z "$cwd" ] || args+=(--cwd "$cwd")
    fi
    if [ -z "$route_line" ]; then
        markers=$(printf '%s' "$input" | jq -r '.tool_input.prompt | strings | split("\n")[] | if test("^[ \\t]*ESCALATION:") then "E" elif test("^[ \\t]*DELTA-JUDGE:[ \\t]*[0-9a-f]{7,40}[ \\t]*$") then "D " + capture("(?<r>[0-9a-f]{7,40})[ \\t]*$").r else empty end' 2>/dev/null)  # swallow-ok: unreadable markers are no markers, so a judge call is routed as a typed judge
        delta=$(printf '%s\n' "$markers" | sed -n 's/^D //p' | head -n 1)
        escalation=$(printf '%s\n' "$markers" | grep -c '^E$')
        [ -z "$delta" ] || args+=(--delta-judge "$delta")
        [ "$escalation" = "0" ] || args+=(--escalation)
    fi

    run_router "${args[@]}"
    if ! printf '%s' "$route_out" | jq -e 'type == "object"' >/dev/null 2>&1; then
        case "$route_rc" in
            143|137) why="the router did not answer within 10 s" ;;
            *) why="the router exited $route_rc with no JSON answer" ;;
        esac
        note_unchecked "$why"
        return 0
    fi
    case "$route_rc" in
        0) return 0 ;;
        1) printf '%s' "$route_out" | jq -e '.ok == false' >/dev/null 2>&1 || { note_unchecked "the router exited 1 with no refusal"; return 0; } ;;
        *) note_unchecked "the router exited $route_rc"; return 0 ;;
    esac

    step=0
    [ -z "${HIMMEL_ROUTE_TICKET:-}" ] || [ -z "${HIMMEL_ROUTE_LEG:-}" ] || step=1
    mark='Deliberate override: ROUTE_GUARD_OK=1 in the launching shell.'
    deny_msg=$(printf '%s' "$route_out" | jq -r --arg type "${subagent_type:-<no-subagent_type>}" --arg model "${model_trimmed:-<no-model>}" --argjson step "$step" --arg over "$mark" '
        "Routes: node scripts/lanes/route.mjs routes." as $routes
        | if .route.refusal == "no-route" then
            "guard-subagent-model: helper call with no route DENIED (\($type)/\($model)): \(.route.next). \($routes) \($over)"
          elif .route.refusal == "no-effort" then
            "guard-subagent-model: helper call with no effort DENIED (rule \(.route.rule)): \(.route.next). \($over)"
          elif .route.refusal then
            "guard-subagent-model: helper route refused (\(.route.refusal), rule \(.route.rule)): \(.route.next). \($over)"
          else
            "guard-subagent-model: off-route helper call DENIED (rule \(.route.rule), kind \(.kind)): the route is model \(.route.alias) at effort \(.route.effort); this call has \([.differences[] | "\(.field) \(.given)"] | join(", ")). Re-dispatch with model: \(.route.alias) and effort: \(.route.effort). "
            + (if $step == 1 and .next_rung != null and .kind != "judge" and .kind != "hard-call"
               then "A step up of one rung (to \(.next_rung)) opens the prompt with ROUTE: \(.kind) +1 evidence:<absolute path of a failed check or of this ticket'"'"'s previous leg document>. "
               else "" end)
            + "\($routes) \($over)"
          end' 2>/dev/null)
    [ -n "$deny_msg" ] || { note_unchecked "the router answer could not be read"; return 0; }
    emit_deny "$deny_msg" "guard-subagent-model: helper call differs from its route DENIED (ROUTE_GUARD_OK=1 to override)"
}

input=$(cat 2>/dev/null || true)

command -v jq >/dev/null 2>&1 || exit 0
[ -n "$input" ] || exit 0

if ! tool=$(printf '%s' "$input" | jq -r '.tool_name | select(type == "string") // empty' 2>/dev/null); then
    exit 0
fi
[ "$tool" = "Agent" ] || exit 0

# A missing or non-object tool_input, or a model/subagent_type present with a
# non-null, non-string type, fails open like any unparseable payload; an explicit
# JSON null means "names no model" and trips exactly like an absent field.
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

deny_msg=""; short_msg=""
if [ -n "$model_trimmed" ]; then
    model_lc=$(printf '%s' "$model_trimmed" | tr '[:upper:]' '[:lower:]')
    case "$model_lc" in
        haiku|haiku[!a-z0-9]*|*[!a-z0-9]haiku|*[!a-z0-9]haiku[!a-z0-9]*)
            keeps=1
            case "$subagent_type" in
                ''|general-purpose|claude) ;;
                *) agent_def_keeps_agent "$subagent_type" || keeps=0 ;;
            esac
            if [ "$keeps" = 1 ]; then
                shape="${subagent_type:-<no-subagent_type>}/$model_trimmed"
                deny_msg="guard-subagent-model: Haiku child on a spawning type DENIED ($shape) — a Haiku child is a leaf and never spawns (root CLAUDE.md Subagent policy), but subagent_type \"${subagent_type:-<none>}\" keeps the Agent tool, and a built-in Explore it calls runs on the MAIN session's model, a tier up. Use subagent_type \"haiku-worker\" (model haiku, Agent disallowed), or a typed agent with no Agent tool such as edit-runner. Deliberate override: relaunch with SUBAGENT_MODEL_OK=1 in the launching shell."
                short_msg="guard-subagent-model: Haiku child on a spawning type DENIED — use subagent_type haiku-worker (SUBAGENT_MODEL_OK=1 to override)"
            fi ;;
    esac
else
    if [ "$subagent_type" != "fork" ] && ! agent_pins_cheap_model "$subagent_type"; then
        shape="${subagent_type:-<no-subagent_type>}/<no-model>"
        deny_msg="guard-subagent-model: unnamed-model Agent dispatch DENIED ($shape) — an Agent dispatch with no model silently inherits the PARENT session's model, billing the scarcer parent tier for work that may not need it (root CLAUDE.md: \"Every dispatch names an explicit model\"). Pass an explicit model on this dispatch; /lanes lists the live tiers/lanes available on this machine. subagent_type \"fork\" is exempt (it inherits the parent model). Deliberate override: relaunch with SUBAGENT_MODEL_OK=1 in the launching shell."
        short_msg="guard-subagent-model: unnamed-model Agent dispatch DENIED — pass an explicit model (SUBAGENT_MODEL_OK=1 to override)"
    fi
fi

if [ -n "$deny_msg" ]; then
    if [ "${SUBAGENT_MODEL_OK:-0}" = "1" ]; then
        warn "SUBAGENT_MODEL_OK=1 — the model deny skipped by explicit session override"
    else
        emit_deny "$deny_msg" "$short_msg"
    fi
fi

[ "$subagent_type" != "fork" ] || exit 0
route_check
exit 0
